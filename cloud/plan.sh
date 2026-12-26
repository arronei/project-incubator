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
# Nothing here moves the checkout: run.ps1 moves main itself on the weekly run and moves the checkout straight from the
# last stack to the new one, so only files that differ compile again. Going to main here would write every patched file.
weekly=false; if [[ ${WEEKLY:-} == true || $(date -u +%u) == 7 ]]; then weekly=true; fi
if [[ $weekly == true ]]; then git fetch -q origin main || echo "::warning::Couldn't fetch Chromium's main; counting on the checkout as it stands."; fi
if [[ $weekly == true && $(git rev-parse main) != $(git rev-parse origin/main) ]]; then
  # A new Chromium: most of the build runs again (a week of upstream changes).
  steps=$((threshold + 1))
elif ! git merge-base --is-ancestor main HEAD; then
  # The checkout isn't on main yet (a weekly run that moved main stopped early): the same.
  steps=$((threshold + 1))
else
  # A dry run on the checkout as it stands: what's still to build (after a failed run, say). A changed patch adds its
  # own files on top, which is rarely much.
  steps=$(autoninja -C out/Default -n chrome blink_tests 2>&1 | grep -oE '[0-9,]+/[0-9,]+' | tail -1 | cut -d/ -f2 | tr -d , || true)
fi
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
