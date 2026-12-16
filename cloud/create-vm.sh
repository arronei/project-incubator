#!/usr/bin/env bash
# Creates the build VM and the GitHub Actions identity that starts and stops it. Run once, by hand, in Cloud Shell or
# anywhere gcloud is signed in as the project owner. This is the step that creates paid resources.
#   cloud/create-vm.sh <gcp-project-id>
set -euo pipefail
PROJECT=${1:?usage: $0 <gcp-project-id>}
ZONE=${GCP_ZONE:-us-central1-a}
VM=${VM_NAME:-chromium-builder}
REPO=arronei/project-incubator
SA=incubator-actions

gcloud config set project "$PROJECT"
gcloud services enable compute.googleapis.com iamcredentials.googleapis.com sts.googleapis.com

# The VM. Spot; stops instead of being deleted when Spot reclaims it, so the disk keeps the checkout. The boot disk
# is the work disk: 500 GB Hyperdisk Balanced at the free baseline (3,000 IOPS, 140 MB/s).
# --max-run-duration is the hard stop: whatever happens, the VM stops 8 hours after each start.
gcloud compute instances create "$VM" \
  --zone="$ZONE" \
  --machine-type=c3d-highcpu-60 \
  --provisioning-model=SPOT \
  --instance-termination-action=STOP \
  --max-run-duration=8h \
  --image-family=ubuntu-2404-lts-amd64 \
  --image-project=ubuntu-os-cloud \
  --boot-disk-size=500GB \
  --boot-disk-type=hyperdisk-balanced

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
  BUILDER           local   (switch to cloud once the VM is set up)
  MONTHLY_CAP       90
Then SSH in and run cloud/setup-vm.sh:
  gcloud compute ssh $VM --zone=$ZONE
DONE
