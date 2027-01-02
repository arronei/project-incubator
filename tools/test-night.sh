#!/usr/bin/env bash
# Tests cloud/night.sh with stand-ins for the nightly script and for turning the machine off.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; bad=0; count=0
export HOME=$d INCUBATOR_ROOT=$d/nightly INCUBATOR_RESULTS=$d/results NIGHT_WAIT=0 NIGHT_OFF="touch $d/off" GIT_CONFIG_GLOBAL=$d/gitconfig
git config --global user.name T; git config --global user.email t@example.com; git config --global init.defaultBranch main
check() { count=$((count + 1)); [[ "$2" == "$3" ]] || { bad=$((bad + 1)); printf 'FAIL %s\n     got  %s\n     want %s\n' "$1" "$2" "$3"; }; }
mkdir -p "$d/nightly/.tmp" "$d/bin"; git init -q --bare "$d/hub.git"; git clone -q "$d/hub.git" "$d/results" 2>/dev/null; git clone -q "$d/hub.git" "$d/job" 2>/dev/null
git init -q "$d/nightly/wpi"; mkdir "$d/nightly/wpi/daily"
# The stand-in says the next line of $d/says each time, and counts.
mkdir -p "$d/nightly/wpi/cloud" "$d/nightly/wpi/tools"; cp "$here/cloud/cores.py" "$d/nightly/wpi/cloud"; cat > "$d/nightly/wpi/tools/send-results.py" <<PY
import os, subprocess, sys
# It says why it can't send, one number of refuse for each try. Then it really pushes.
if sys.argv[1] == '--push':
    open('$d/pushes', 'a').write('x\\n'); f = '$d/refuse'; lines = open(f).read().split() if os.path.exists(f) else []
    if lines: open(f, 'w').write(' '.join(lines[1:])); sys.exit(int(lines[0]))
    sys.exit(subprocess.run(['git', '-C', os.environ['INCUBATOR_RESULTS'], 'push', '-q', 'origin', 'HEAD:main']).returncode)
print('sent', sys.argv[2])
PY
printf '#!/bin/bash\necho x >> "%s/ran"; sleep "${RUN:-0}"; n=$(wc -l < "%s/ran"); sed -n "${n}p" "%s/says"\n' "$d" "$d" "$d" > "$d/bin/pwsh"; printf '#!/bin/bash\necho 90\n' > "$d/bin/nproc"; chmod +x "$d/bin/pwsh" "$d/bin/nproc"; export PATH="$d/bin:$PATH"
marker() { mkdir -p "$d/job/runs"; git -C "$d/job" pull -q --rebase origin main 2>/dev/null; echo "$1" > "$d/job/runs/linux-2.json"; git -C "$d/job" add -A; git -C "$d/job" commit -qm x; git -C "$d/job" push -q origin HEAD:main; }
night() { rm -f "$d/ran" "$d/off"; echo '{"send": "trial"}' > "$d/nightly/wpi/daily/nightly.local.json"; printf "$1" > "$d/says"; bash "$here/cloud/night.sh" > /dev/null 2>&1; got="$(cat "$d/ran" 2>/dev/null | wc -l) $([[ -e $d/off ]] && echo off || echo on)"; }
now() { date -u -d "$1" +%FT%TZ; }
night ''; check 'nothing written yet' "$got" '0 on'
marker "{\"time\": \"$(now -1min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
night 'Ended: finished.\n'; check 'runs, then off' "$got" '1 off'
check 'where the results go' "$(sed -n 2,3p "$d/nightly/wpi/daily/nightly.local.json" | tr -d ' \n')" '"send":"results","asan_jobs":60,'
# How busy the cores were: a step for each log line of a known form, and the watcher ends with the run.
printf '=== sync 2026\n=== build Asan 2026-01-01T19:00:00\n=== problem: x\n' > "$d/nightly/.tmp/full-1.log"
marker "{\"time\": \"$(now -90sec)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
export CORES_EVERY=0.3 RUN=1; night 'Ended: finished.\n'; unset CORES_EVERY RUN
check 'cores: by step' "$(python3 -c 'import json, sys; r = json.load(open(sys.argv[1])); s = r["steps"]; print(len(s), s[0]["step"], s[0]["minutes"] == r["minutes"] > 1, 0 <= r["busy"] <= 100)' "$d"/results/cores/linux-2/*.json)" '1 build Asan True True'
check 'cores: sent, and nothing left running' "$(grep -c 'sent cores/linux-2/' "$d/nightly/.tmp/nightly.log") $(pgrep -fc "cores.py watch $d")" '1 0'
night 'Ended: finished.\n'; check 'once for each word' "$got" '0 on'
marker "{\"time\": \"$(now -2min)\", \"starts\": 2, \"started\": true, \"mode\": \"trial\"}"
night "Waiting: a build\nEnded: failed.\nEnded: failed.\nTonight's run: failed.\n"; check 'waits and tries again' "$got" '4 off'
marker "{\"time\": \"$(now -3min)\", \"starts\": 1, \"started\": false, \"mode\": \"trial\"}"
night 'Ended: finished.\n'; check "someone's machine stays on" "$got" '1 on'
marker "{\"time\": \"$(now -4min)\", \"starts\": 1, \"started\": true, \"mode\": \"trial\"}"; touch "$d/keep-on"
night 'Ended: finished.\n'; check 'keep-on' "$got" '1 on'; rm "$d/keep-on"
marker "{\"time\": \"$(now -2hours)\", \"starts\": 1, \"started\": true, \"mode\": \"trial\"}"; night ''; check 'an old word' "$got" '0 on'
marker "{\"time\": \"$(now -1min)\", \"starts\": 0, \"started\": false, \"mode\": \"trial\"}"; night ''; check 'nothing was started' "$got" '0 on'
marker "{\"time\": \"\$(touch $d/off)\", \"starts\": 1, \"started\": true, \"mode\": \"trial\"}"; night ''; check 'nothing in the file is run' "$got" '0 on'
marker 'not json'; night ''; check 'not a file of ours' "$got" '0 on'
# Results that wait: the machine stays on until they're sent, and what an earlier night left goes out first.
wait_result() { git -C "$d/results" pull -q --rebase origin main; echo "$RANDOM $RANDOM" > "$d/results/r"; git -C "$d/results" add r; git -C "$d/results" commit -qm r; rm -f "$d/pushes"; printf "$1" > "$d/refuse"; }
waits() { git -C "$d/results" rev-list --count origin/main..HEAD; }
marker "{\"time\": \"$(now -5min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
wait_result ''; night 'Ended: finished.\n'; check 'left by an earlier night: sent first' "$got $(wc -l < "$d/pushes") $(waits)" '1 off 1 0'
marker "{\"time\": \"$(now -6min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
wait_result '3 3 3'; night 'Ended: finished.\n'; check "can't be sent: tries on, and only then off" "$got $(wc -l < "$d/pushes") $(waits) $(grep -c 'so the machine stays on' "$d/nightly/.tmp/nightly.log")" '1 off 4 0 2'
marker "{\"time\": \"$(now -7min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
: > "$d/nightly/.tmp/nightly.log"; wait_result '1 1'; night 'Ended: finished.\n'; check 'refused: kept on the disk, and said' "$got $(waits) $(grep -c 'left on the disk' "$d/nightly/.tmp/nightly.log")" '1 off 1 1'
# The repeats end before Google's time limit, 4 hours after the start, but not later than 8 AM.
ends() { python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); print(s["repeat_until"], s["repeat_grace_minutes"])' "$d/nightly/wpi/daily/nightly.local.json"; }
marker "{\"time\": \"$(now -8min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
NIGHT_UPTIME=12000 night 'Ended: finished.\n'; check 'repeats: before the time limit' "$(ends | cut -d' ' -f2) $(( ($(date -d "$(ends | cut -d' ' -f1)" +%s) - $(date -d "$(TZ=America/Los_Angeles date +%H:%M)" +%s) + 86400) % 86400 / 60 < 7 ))" '15 1'
marker "{\"time\": \"$(now -9min)\", \"starts\": 1, \"started\": false, \"mode\": \"on\"}"
night 'Ended: finished.\n'; check "repeats: someone's machine has no such limit" "$(ends)" '08:00 60'
echo "$((count - bad)) of $count checks passed"; exit $((bad > 0))
