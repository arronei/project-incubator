#!/usr/bin/env bash
# Creates the build VM. Run once, by hand, in Cloud Shell or anywhere gcloud is signed in as the project owner. This is the step that
# creates paid resources. Afterwards: cloud/setup-vm.sh on the VM, then cloud/setup-keeper.sh for the nightly run.
#   cloud/create-vm.sh <gcp-project-id>
# Always a Spot machine: if Google has none, it stops here. It never falls back to the regular price.
set -euo pipefail
PROJECT=${1:?usage: $0 <gcp-project-id>}
ZONE=${GCP_ZONE:-us-central1-a}
VM=${VM_NAME:-chromium-builder}
MACHINE_TYPE=${MACHINE_TYPE:-c3d-highcpu-90}
DISK_SIZE=${DISK_SIZE:-300GB}
MAX_RUN=${MAX_RUN:-4h}

gcloud config set project "$PROJECT"
gcloud services enable compute.googleapis.com

# It stops instead of being deleted when Google takes it back, so the disk keeps the checkout. The boot disk is the work disk:
# Hyperdisk Balanced at the free baseline (3,000 IOPS, 140 MB/s). Whatever happens, it stops $MAX_RUN after each start.
if gcloud compute instances describe "$VM" --zone="$ZONE" >/dev/null 2>&1; then
  echo "$VM already exists; leaving it as it is."
else
  gcloud compute instances create "$VM" \
    --zone="$ZONE" \
    --machine-type="$MACHINE_TYPE" \
    --provisioning-model=SPOT \
    --instance-termination-action=STOP \
    --max-run-duration="$MAX_RUN" \
    --image-family=ubuntu-2404-lts-amd64 \
    --image-project=ubuntu-os-cloud \
    --boot-disk-size="$DISK_SIZE" \
    --boot-disk-type=hyperdisk-balanced
fi
echo "Next: gcloud compute ssh $VM --zone=$ZONE, and there cloud/setup-vm.sh"
