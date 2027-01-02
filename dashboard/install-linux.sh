#!/usr/bin/env bash
# Install the status reporter as a systemd service, so that it starts with the computer. Uses sudo for the services only.
#   ./install-linux.sh report.local.json                         a computer that only reports
#   ./install-linux.sh report.local.json computers.local.json    the computer that also hosts the page
# Everything is copied to ~/dashboard. Run it again to update. README.md says how to remove it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
report=$(realpath "${1:?usage: $0 <report settings> [<computers settings>]}")
computers=${2:+$(realpath "$2")}
dir=$HOME/dashboard
python=$(command -v python3)
for f in "$report" ${computers:+"$computers"}; do "$python" -m json.tool "$f" >/dev/null; done   # stop here if one isn't valid

"$python" "$here/tested.py"   # stop here if this version hasn't passed its tests

mkdir -p "$dir"
cp "$here"/{check.py,steps.py,report.py} "$dir/"
cp "$report" "$dir/report.local.json"
if [[ -n $computers ]]; then
  cp "$here"/{server.py,alerts.py,page.html} "$dir/"
  cp "$here/../design/logo/logo-on-teal.svg" "$dir/logo.svg"
  cp "$computers" "$dir/computers.local.json"
fi

unit() {   # name, description, command
  sudo tee "/etc/systemd/system/$1.service" >/dev/null <<UNIT
[Unit]
Description=$2
# Stops before the private network does, so the last message ("turned off") still gets out.
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
User=$(id -un)
WorkingDirectory=$dir
ExecStart=$3
Restart=always
RestartSec=10
TimeoutStopSec=10
Nice=15

[Install]
WantedBy=multi-user.target
UNIT
}

services=(incubator-report)
if [[ -n $computers ]]; then
  unit incubator-dashboard "WPI status dashboard" "$python $dir/server.py $dir/computers.local.json"
  services=(incubator-dashboard incubator-report)
fi
unit incubator-report "WPI status reporter" "$python $dir/report.py $dir/report.local.json"
sudo systemctl daemon-reload
sudo systemctl enable "${services[@]}"
sudo systemctl restart "${services[@]}"
sleep 3
systemctl --no-pager --lines=5 status "${services[@]}"
