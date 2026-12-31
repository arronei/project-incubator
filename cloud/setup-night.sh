#!/usr/bin/env bash
# On the build machine, as its own user: what the nightly run needs there. cloud/setup-keeper.sh runs it; safe to run again.
#   setup-night.sh key                 makes the key for the results repo, if there's none, and prints its public half
#   setup-night.sh install             the folders, the settings and the timer. Nothing runs until cloud/keeper.py says so
# Everything is in ~/nightly, apart from the checkouts that are used by hand. Chromium's checkout is shared.
set -euo pipefail
root=$HOME/nightly; key=$HOME/.ssh/incubator-results; results=$HOME/incubator-results; label=linux-2
if [[ ${1:-} == key ]]; then
  mkdir -p ~/.ssh; chmod 700 ~/.ssh
  [[ -f $key ]] || ssh-keygen -q -t ed25519 -N '' -C "$label" -f "$key"
  cat "$key.pub"; exit
fi
[[ ${1:-} == install ]] || { sed -n 2,6p "$0"; exit 2; }
src=$HOME/chromium/src
[[ -d $src/.git ]] || { echo "There's no Chromium checkout in $src: run cloud/setup-vm.sh first"; exit 1; }
name=(-c user.name='Arron Eicholz' -c user.email='4141737+arronei@users.noreply.github.com')

mkdir -p "$root/.tmp" "$root/pub"
[[ -e $root/chromium ]] || ln -s "$HOME/chromium" "$root/chromium"
[[ -d $root/wpi ]] || git clone -q "${name[@]}" https://github.com/arronei/web-platform-incubator.git "$root/wpi"
for repo in HTML CSS JavaScript; do
  [[ -d $root/pub/$repo-Additions ]] || git clone -q "${name[@]}" "https://github.com/arronei/$repo-Additions.git" "$root/pub/$repo-Additions"
  [[ -d $root/.tmp/nb-$repo-Additions ]] || git clone -q -b next-build "https://github.com/arronei/$repo-Additions.git" "$root/.tmp/nb-$repo-Additions"
done
curl -fsSL https://api.github.com/meta | python3 -I -c 'import json, sys
for k in json.load(sys.stdin)["ssh_keys"]: print("github.com", k)' > ~/.ssh/known_hosts.github
[[ -d $results ]] || git clone -q "${name[@]}" -c core.sshCommand="ssh -i $key -o IdentitiesOnly=yes -o IdentityAgent=none -o UserKnownHostsFile=$HOME/.ssh/known_hosts.github -o StrictHostKeyChecking=yes" \
  git@github.com:arronei/incubator-results.git "$results"

cat > "$root/wpi/daily/nightly.local.json" <<JSON
{ "root": "$root", "start": "18:00", "window_hours": 14, "busy_hours": "off", "chromium": "published",
  "repeat_unsteady": true, "repeat_minutes": 60, "repeat_until": "08:00",
  "send": "trial", "built_on": "$label", "results": "$results" }
JSON
# What must never be in a result: this machine's names and addresses, and the project it's in.
python3 -I - "$root/wpi/tools/send-results.local.json" "$(hostname)" "$(hostname -f)" $(hostname -I) "${PROJECT:-}" <<'PY'
import json, sys
json.dump({'private': sorted({n for n in sys.argv[2:] if len(n) > 3})}, open(sys.argv[1], 'w'), indent=2)
PY
export PATH="$HOME/depot_tools:$PATH"
for dir in Default Asan; do
  if [[ ! -f $src/out/$dir/args.gn ]]; then
    mkdir -p "$src/out/$dir"; args=args.gn; [[ $dir == Asan ]] && args=args-asan.gn
    cp "$root/wpi/config/$args" "$src/out/$dir/args.gn"
  fi
done

sudo tee /etc/systemd/system/incubator-night.service > /dev/null <<UNIT
[Unit]
Description=The nightly run, when it may start
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
User=$USER
WorkingDirectory=$HOME
ExecStart=$root/wpi/cloud/night.sh
TimeoutStartSec=infinity
UNIT
sudo tee /etc/systemd/system/incubator-night.timer > /dev/null <<UNIT
[Unit]
Description=Looks every 5 minutes whether the nightly run may start
[Timer]
OnBootSec=1min
OnUnitInactiveSec=5min
[Install]
WantedBy=timers.target
UNIT
sudo systemctl daemon-reload; sudo systemctl enable -q --now incubator-night.timer
echo "The nightly run is set up here. It waits for the job's word. What it would do then:"
TZ=America/Los_Angeles pwsh -NoProfile -File "$root/wpi/daily/nightly.ps1" -Plan
