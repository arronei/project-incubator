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
mkdir -p "$d/nightly/wpi/cloud" "$d/nightly/wpi/tools"; cp "$here/cloud/cores.py" "$d/nightly/wpi/cloud"; echo 'import sys; print("sent", sys.argv[2])' > "$d/nightly/wpi/tools/send-results.py"
printf '#!/bin/bash\necho x >> "%s/ran"; sleep "${RUN:-0}"; n=$(wc -l < "%s/ran"); sed -n "${n}p" "%s/says"\n' "$d" "$d" "$d" > "$d/bin/pwsh"; printf '#!/bin/bash\necho 90\n' > "$d/bin/nproc"; chmod +x "$d/bin/pwsh" "$d/bin/nproc"; export PATH="$d/bin:$PATH"
marker() { mkdir -p "$d/job/runs"; echo "$1" > "$d/job/runs/linux-2.json"; git -C "$d/job" add -A; git -C "$d/job" commit -qm x; git -C "$d/job" push -q origin HEAD:main; }
night() { rm -f "$d/ran" "$d/off"; echo '{"send": "trial"}' > "$d/nightly/wpi/daily/nightly.local.json"; printf "$1" > "$d/says"; bash "$here/cloud/night.sh" > /dev/null 2>&1; got="$(cat "$d/ran" 2>/dev/null | wc -l) $([[ -e $d/off ]] && echo off || echo on)"; }
now() { date -u -d "$1" +%FT%TZ; }
night ''; check 'nothing written yet' "$got" '0 on'
marker "{\"time\": \"$(now -1min)\", \"starts\": 1, \"started\": true, \"mode\": \"on\"}"
night 'Ended: finished.\n'; check 'runs, then off' "$got" '1 off'
check 'where the results go' "$(cat "$d/nightly/wpi/daily/nightly.local.json" | tr -d ' \n')" '{"send":"results","asan_jobs":60}'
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
echo "$((count - bad)) of $count checks passed"; exit $((bad > 0))
