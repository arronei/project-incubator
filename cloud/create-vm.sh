#!/usr/bin/env bash
# Creates the build VM and the GitHub Actions identity that starts and stops it. Run once, by hand, in Cloud Shell or
# anywhere gcloud is signed in as the project owner. This is the step that creates paid resources.
#   cloud/create-vm.sh <gcp-project-id>
# The size, disk and hard stop can be overridden. The small VM for one-off builds while quota is low:
#   MACHINE_TYPE=c3d-standard-8 DISK_SIZE=300GB MAX_RUN=20h cloud/create-vm.sh <gcp-project-id>
set -euo pipefail
PROJECT=${1:?usage: $0 <gcp-project-id>}
ZONE=${GCP_ZONE:-us-central1-a}
VM=${VM_NAME:-chromium-builder}
MACHINE_TYPE=${MACHINE_TYPE:-c3d-highcpu-60}
DISK_SIZE=${DISK_SIZE:-500GB}
MAX_RUN=${MAX_RUN:-8h}
REPO=arronei/project-incubator
SA=incubator-actions

gcloud config set project "$PROJECT"
gcloud services enable compute.googleapis.com iamcredentials.googleapis.com sts.googleapis.com

# The VM. Spot; stops instead of being deleted when Spot reclaims it, so the disk keeps the checkout. The boot disk
# is the work disk: Hyperdisk Balanced at the free baseline (3,000 IOPS, 140 MB/s).
# --max-run-duration is the hard stop: whatever happens, the VM stops $MAX_RUN after each start.
# Spot normally uses the standard CPU quota. If Google refuses Spot for quota, the VM is created on demand instead
# (about 4 times the hourly price); the hard stop applies either way.
create() {
  gcloud compute instances create "$VM" \
    --zone="$ZONE" \
    --machine-type="$MACHINE_TYPE" \
    --provisioning-model="$1" \
    --instance-termination-action=STOP \
    --max-run-duration="$MAX_RUN" \
    --image-family=ubuntu-2404-lts-amd64 \
    --image-project=ubuntu-os-cloud \
    --boot-disk-size="$DISK_SIZE" \
    --boot-disk-type=hyperdisk-balanced
}
if gcloud compute instances describe "$VM" --zone="$ZONE" >/dev/null 2>&1; then
  echo "$VM already exists; leaving it as it is."
elif ! create SPOT 2> >(tee /tmp/create-vm.err >&2); then
  if grep -qi quota /tmp/create-vm.err; then
    echo "Spot was refused for quota. Creating $VM on demand instead."
    create STANDARD
  else
    exit 1
  fi
fi

# A service account that can only start, stop and resize VMs in this project.
gcloud iam service-accounts create "$SA" --display-name="Project Incubator GitHub Actions"
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:$SA@$PROJECT.iam.gserviceaccount.com" \
  --role=roles/compute.instanceAdmin.v1 --condition=None

# Workload Identity Federation: GitHub Actions in this one repository can act as that account. No keys to store.
gcloud iam workload-identity-pools create github --location=global --display-name=GitHub
gcloud iam workload-identity-pools providers create-oidc project-incubator \
  --location=global --workload-identity-pool=github \
  --issuer-uri=https://token.actions.githubusercontent.com \
  --attribute-mapping=google.subject=assertion.sub,attribute.repository=assertion.repository \
  --attribute-condition="assertion.repository == '$REPO'"
NUMBER=$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')
gcloud iam service-accounts add-iam-policy-binding "$SA@$PROJECT.iam.gserviceaccount.com" \
  --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/github/attribute.repository/$REPO"

cat <<DONE

Done. Set these repository variables (Settings > Secrets and variables > Actions > Variables), or with gh:
  GCP_PROJECT       $PROJECT
  GCP_ZONE          $ZONE
  GCP_WIF_PROVIDER  projects/$NUMBER/locations/global/workloadIdentityPools/github/providers/project-incubator
  GCP_SA            $SA@$PROJECT.iam.gserviceaccount.com
  BUILDER           local   (keep local while the VM is the small one-off builder)
  MONTHLY_CAP       90
Then SSH in and run cloud/setup-vm.sh:
  gcloud compute ssh $VM --zone=$ZONE
DONE
