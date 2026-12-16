#!/usr/bin/env bash
# Starts, resizes and stops the build VM. Runs in a GitHub-hosted job, after google-github-actions/auth.
#   cloud/vm.sh start 60|180   Start the VM at that size. If 180 has no Spot capacity, falls back to 60.
#                              Writes size=<the size it started at> to $GITHUB_OUTPUT.
#   cloud/vm.sh resize 180     Wait for the VM to stop (the plan job shuts it down), then start it at 180.
#   cloud/vm.sh reset          Wait for the VM to stop, then set it back to 60 for the next run.
#   cloud/vm.sh stop           Stop it now.
set -euo pipefail
: "${GCP_PROJECT:?set the GCP_PROJECT repository variable}"
ZONE=${GCP_ZONE:-us-central1-a}
VM=${VM_NAME:-chromium-builder}
out=${GITHUB_OUTPUT:-/dev/stdout}

vm() { gcloud compute instances "$1" "$VM" --project="$GCP_PROJECT" --zone="$ZONE" --quiet "${@:2}"; }
status() { vm describe --format='value(status)'; }
machine() { vm describe --format='value(machineType.basename())'; }

wait_stopped() {
  # The VM stops itself at the end of a job. Give it 15 minutes, then stop it.
  for _ in $(seq 90); do
    [[ $(status) == TERMINATED ]] && return 0
    sleep 10
  done
  echo "::warning::$VM didn't stop by itself; stopping it."
  vm stop
}

set_size() {
  local want="c3d-highcpu-$1"
  [[ $(machine) == "$want" ]] && return 0
  wait_stopped
  vm set-machine-type --machine-type="$want"
}

start_at() {
  local size=$1
  if [[ $(status) == RUNNING && $(machine) == "c3d-highcpu-$size" ]]; then
    echo "size=$size" >> "$out"; return 0
  fi
  set_size "$size"
  if vm start; then echo "size=$size" >> "$out"; return 0; fi
  if [[ $size == 180 ]]; then
    echo "::warning::No Spot capacity for c3d-highcpu-180 in $ZONE; running at 60 instead."
    set_size 60
    vm start
    echo "size=60" >> "$out"; return 0
  fi
  return 1
}

case ${1:-} in
  start)  start_at "${2:-60}" ;;
  resize) wait_stopped; start_at "${2:-180}" ;;
  reset)  wait_stopped; set_size 60 ;;
  stop)   vm stop ;;
  *)      echo "usage: $0 start 60|180 | resize 180 | reset | stop" >&2; exit 2 ;;
esac
