#!/usr/bin/env bash
# On the build machine, every 5 minutes while it's on (cloud/setup-night.sh). When cloud/keeper.py has just written that tonight's run
# can start, it runs daily/nightly.ps1, and turns the machine off afterwards if the job was what turned it on. Otherwise it does nothing,
# so a machine that someone started by hand stays theirs.
# It never turns the machine off while a result waits to be sent: it tries again until GitHub has it, or Google's time limit ends that. The
# disk stays, so what waits then goes out first at the next start.
set -uo pipefail
root=${INCUBATOR_ROOT:-$HOME/nightly}; results=${INCUBATOR_RESULTS:-$HOME/incubator-results}; label=${INCUBATOR_LABEL:-linux-2}
export TZ=America/Los_Angeles PATH="$HOME/depot_tools:$PATH"
log=$root/.tmp/nightly.log; seen=$root/.tmp/night-seen
say() { echo "$(date +%FT%T) $*" >> "$log"; }
exec 9> "$root/.tmp/night.lock"; flock -n 9 || exit 0

git -C "$results" fetch -q origin main || exit 0
# Data from a repo that other computers write to: only three values of a known form are used.
read -r at started send < <(git -C "$results" show "origin/main:runs/$label.json" 2>/dev/null | python3 -I -c '
import json, re, sys
r = json.load(sys.stdin)
send = {"trial": "trial", "on": "results"}.get(r.get("mode"))
if re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", str(r.get("time"))) and r.get("starts") and send: print(r["time"], "yes" if r.get("started") is True else "no", send)' 2>/dev/null)
[[ -n ${at:-} && $at != "$(cat "$seen" 2>/dev/null)" ]] || exit 0
send_waiting() { [[ $(git -C "$results" rev-list --count origin/main..HEAD 2>/dev/null) == 0 ]] || INCUBATOR_RESULTS=$results timeout 600 python3 "$root/wpi/tools/send-results.py" --push >> "$log" 2>&1; }
age=$(( $(date +%s) - $(date -d "$at" +%s) )); (( age > -300 && age < 2700 )) || exit 0
echo "$at" > "$seen"; say "Tonight's run may start ($at)"

# The scripts themselves first, so that a fix on GitHub counts tonight.
git -C "$root/wpi" pull -q --rebase --autostash || git -C "$root/wpi" rebase --abort 2>/dev/null
send_waiting || say "Results from an earlier night still can't be sent"
# Google turns a machine that the job started off 4 hours after its start. The repeats save and send what they found at their end, so they end before that.
until=08:00; grace=60
if [[ $started == yes ]]; then
  cut=$(( $(date +%s) - ${NIGHT_UPTIME:-$(cut -d. -f1 /proc/uptime)} + 3 * 3600 + 25 * 60 ))
  (( cut < $(date -d "$(date -d '12 hours ago' +%F) 1 day 08:00" +%s) )) && { until=$(date -d "@$cut" +%H:%M); grace=15; }
fi
# The trial and the real thing differ only in where the results go. Memory checks: 60 at once worked on 90 cores (2026-12-31).
python3 -I -c 'import json, sys
s = json.load(open(sys.argv[1])); s["send"] = sys.argv[2]; s["asan_jobs"] = max(4, int(sys.argv[3]) * 2 // 3); s["repeat_until"] = sys.argv[4]; s["repeat_grace_minutes"] = int(sys.argv[5]); json.dump(s, open(sys.argv[1], "w"), indent=2)' "$root/wpi/daily/nightly.local.json" "$send" "$(nproc)" "$until" "$grace"
state() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("outcome"))' "$root/.tmp/nightly.json" 2>/dev/null; }
# How busy the cores are in each step, for the choice of machine (cloud/cores.py). Nothing depends on it.
busy=$root/.tmp/cores-$(date +%Y%m%d-%H%M%S).log
python3 -I "$root/wpi/cloud/cores.py" watch "$root/.tmp" "$busy" 9>&- 2>/dev/null & watcher=$!
trap 'kill "$watcher" 2>/dev/null' EXIT
# A failed run has a second try, and one that can't begin (GitHub can't be reached, someone is building) looks again every 5 minutes for an hour.
for try in $(seq 12); do
  begun=$SECONDS
  pwsh -NoProfile -File "$root/wpi/daily/nightly.ps1" >> "$log" 2>&1
  tail -n 3 "$log" | grep -q "Tonight's run: \|Ended: finished" && break
  (( SECONDS - begun > 300 )) || sleep "${NIGHT_WAIT:-300}"
done
say "The run: $(state)"
kill "$watcher" 2>/dev/null
if [[ -s $busy ]]; then
  mkdir -p "$results/cores/$label"; name=cores/$label/$(basename "$busy" .log | cut -c7-).json
  python3 -I "$root/wpi/cloud/cores.py" sum "$busy" > "$results/$name" && INCUBATOR_RESULTS=$results timeout 300 python3 "$root/wpi/tools/send-results.py" --add "$name" --message 'Cores' >> "$log" 2>&1
fi
# 3: GitHub can't be reached. Anything else, such as a private name in a result, needs a person, and waiting doesn't help.
while true; do
  send_waiting; code=$?; (( code )) || break
  (( code == 3 || code == 124 )) || { say "Results are left on the disk, because they can't be sent as they are (see above)"; break; }
  say "Results still wait to be sent, so the machine stays on"; sleep "${NIGHT_WAIT:-300}"
done
if [[ $started == yes && ! -e $HOME/keep-on ]]; then say 'Turning the machine off'; ${NIGHT_OFF:-sudo shutdown -h now}; fi
