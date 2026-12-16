#!/usr/bin/env bash
# On the VM, before the daily run: update Chromium and count the build steps the run will need.
# Writes size=60 or size=180 to $GITHUB_OUTPUT. When the VM is at 60 and the build is big, it also shuts the VM down
# so a hosted job can restart it at 180. Everything it does is on the persistent disk, so nothing is lost.
set -euo pipefail
source "$HOME/.incubator.env"
threshold=${BIG_BUILD_STEPS:-20000}
out=${GITHUB_OUTPUT:-/dev/stdout}
size=$(curl -fs -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/machine-type | sed 's/.*-//')

cd "$INCUBATOR_CHROMIUM"
git checkout -q main
git pull -q --rebase origin main
gclient sync -D --no-history

# A dry run lists every step the build would run. Counted on main: the patches touch the same files every day, so
# their share of the work is close to constant.
steps=$(autoninja -C out/Default -n chrome blink_tests 2>&1 | grep -oE '[0-9,]+/[0-9,]+' | tail -1 | cut -d/ -f2 | tr -d , || true)
if [[ -z $steps ]]; then
  echo "::warning::Couldn't read a step count from the dry run; staying at $size."
  echo "size=$size" >> "$out"; exit 0
fi
echo "::notice::$steps build steps pending (switch to 180 above $threshold)."

if [[ $size == 60 && $steps -gt $threshold ]]; then
  echo "size=180" >> "$out"
  sudo shutdown -h +1   # after this job reports back; the hosted resize job restarts the VM at 180
else
  echo "size=$size" >> "$out"
fi
