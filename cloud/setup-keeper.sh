#!/usr/bin/env bash
# The one sitting that the nightly run on the build machine needs. Run it in Google's Cloud Shell, signed in as the project's owner.
# It asks for a GitHub sign-in once. Safe to run again: it only adds what's missing. It turns the machine on for some minutes at the end.
#   LIMIT=<USD a month> DISK=<USD a month> PRICES='{"60": <USD an hour>, "90": <USD an hour>}' cloud/setup-keeper.sh <gcp-project-id>
#
# - Google: the machine is a Spot machine that turns itself off 4 hours after each start.
# - Google: GitHub's job (keeper.yml on main, called from the results repo, and nothing else) may start, stop and resize this one
#   machine and read how long it was on. The older, wider access is turned off.
# - Google: at the limit, its own budget stops the machine too (budget-stop.yaml).
# - GitHub: the job's settings, with the nightly run still off, and a read-only key for the health page's job.
# - The machine: a key for the private results repo and no other, and the timer (setup-night.sh), which waits for the job.
set -euo pipefail
PROJECT=${1:?usage: LIMIT=.. DISK=.. PRICES=.. $0 <gcp-project-id>}; : "${LIMIT:?}" "${DISK:?}" "${PRICES:?}"
ZONE=${GCP_ZONE:-us-central1-a}; REGION=${ZONE%-*}; VM=${VM_NAME:-chromium-builder}
RESULTS=arronei/incubator-results; RESULTS_ID=1512783501; WPI=arronei/web-platform-incubator
KEEPER=incubator-keeper@$PROJECT.iam.gserviceaccount.com; STOPPER=incubator-budget-stop@$PROJECT.iam.gserviceaccount.com
here=$(cd "$(dirname "$0")" && pwd)
export CLOUDSDK_CORE_PROJECT=$PROJECT CLOUDSDK_CORE_DISABLE_PROMPTS=1
step() { printf '\n== %s\n' "$*"; }
state() { gcloud compute instances describe "$VM" --zone="$ZONE" --format='value(status)'; }
again() { local n; for n in 1 2 3 4 5 6; do "$@" && return; echo "   not ready yet, trying again in 30 s"; sleep 30; done; echo "Stopped: this didn't work: $*"; exit 1; }
SETTINGS=$(python3 -I - "$here" "$LIMIT" "$DISK" "$PRICES" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1]); import keeper
text = json.dumps({'mode': 'off', 'limit': float(sys.argv[2]), 'disk': float(sys.argv[3]), 'prices': json.loads(sys.argv[4])})
keeper.read_settings(text); print(text)
PY
)

step 'GitHub sign-in'
command -v gh > /dev/null || sudo apt-get install -y -q gh > /dev/null
gh auth status > /dev/null 2>&1 || gh auth login --hostname github.com --git-protocol https --web
[[ $(gh api user --jq .login) == arronei && $(gh api "repos/$RESULTS" --jq '"\(.id) \(.private)"') == "$RESULTS_ID true" ]] || { echo "Stopped: the sign-in isn't arronei's, or $RESULTS isn't the private results repo"; exit 1; }

step 'The machine: Spot, and off 4 hours after each start'
if [[ $(state) != TERMINATED ]]; then
  read -r -p "The machine is on. Turn it off now? Whatever runs on it stops. [y/N] " yes
  [[ $yes == [yY]* ]] || { echo 'Stopped. Run this again when it is off.'; exit 1; }
  gcloud compute instances stop "$VM" --zone="$ZONE"
fi
gcloud compute instances set-scheduling "$VM" --zone="$ZONE" --provisioning-model=SPOT --instance-termination-action=STOP --max-run-duration=4h

step 'Google services (a minute or two)'
gcloud services enable compute.googleapis.com iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com monitoring.googleapis.com cloudbilling.googleapis.com \
  workflows.googleapis.com workflowexecutions.googleapis.com eventarc.googleapis.com pubsub.googleapis.com billingbudgets.googleapis.com

step "GitHub's access to this one machine"
role() { gcloud iam roles describe "$1" --project="$PROJECT" > /dev/null 2>&1 && gcloud iam roles update "$1" --project="$PROJECT" --permissions="$3" > /dev/null || gcloud iam roles create "$1" --project="$PROJECT" --title="$2" --permissions="$3" > /dev/null; }
role incubatorKeeperMachine 'Keeper: the build machine' compute.instances.get,compute.instances.start,compute.instances.stop,compute.instances.setMachineType,compute.instances.setLabels
role incubatorKeeperProject 'Keeper: how long it was on' compute.zoneOperations.get,monitoring.timeSeries.list
role incubatorBudgetStop 'Budget stop: the build machine' compute.instances.get,compute.instances.stop
role incubatorOperations 'Budget stop: wait for the end' compute.zoneOperations.get
for name in incubator-keeper incubator-budget-stop; do gcloud iam service-accounts describe "$name@$PROJECT.iam.gserviceaccount.com" > /dev/null 2>&1 || gcloud iam service-accounts create "$name"; done
machine() { gcloud compute instances add-iam-policy-binding "$VM" --zone="$ZONE" --member="serviceAccount:$1" --role="projects/$PROJECT/roles/$2" > /dev/null; }
project() { gcloud projects add-iam-policy-binding "$PROJECT" --member="serviceAccount:$1" --role="$2" --condition=None > /dev/null; }
again machine "$KEEPER" incubatorKeeperMachine; again project "$KEEPER" "projects/$PROJECT/roles/incubatorKeeperProject"
again machine "$STOPPER" incubatorBudgetStop; again project "$STOPPER" "projects/$PROJECT/roles/incubatorOperations"; again project "$STOPPER" roles/workflows.invoker
NUMBER=$(gcloud projects describe "$PROJECT" --format='value(projectNumber)'); POOL=projects/$NUMBER/locations/global/workloadIdentityPools/keeper
gcloud iam workload-identity-pools describe keeper --location=global > /dev/null 2>&1 || gcloud iam workload-identity-pools create keeper --location=global --display-name=Keeper
gcloud iam workload-identity-pools providers describe github --workload-identity-pool=keeper --location=global > /dev/null 2>&1 ||
  again gcloud iam workload-identity-pools providers create-oidc github --location=global --workload-identity-pool=keeper --issuer-uri=https://token.actions.githubusercontent.com \
    --attribute-mapping=google.subject=assertion.sub,attribute.repository_id=assertion.repository_id \
    --attribute-condition="assertion.repository_id == '$RESULTS_ID' && assertion.job_workflow_ref == '$WPI/.github/workflows/keeper.yml@refs/heads/main'"
again gcloud iam service-accounts add-iam-policy-binding "$KEEPER" --role=roles/iam.workloadIdentityUser --member="principalSet://iam.googleapis.com/$POOL/attribute.repository_id/$RESULTS_ID" > /dev/null
# The first setup's identity could change every machine in the project, from a public repo's jobs. Turned off, not deleted.
if gcloud iam service-accounts describe "incubator-actions@$PROJECT.iam.gserviceaccount.com" > /dev/null 2>&1; then
  gcloud projects remove-iam-policy-binding "$PROJECT" --member="serviceAccount:incubator-actions@$PROJECT.iam.gserviceaccount.com" --role=roles/compute.instanceAdmin.v1 --condition=None > /dev/null 2>&1 || true
  gcloud iam service-accounts disable "incubator-actions@$PROJECT.iam.gserviceaccount.com"
fi

step "The stop in Google's own budget"
gcloud pubsub topics describe incubator-budget > /dev/null 2>&1 || gcloud pubsub topics create incubator-budget
gcloud workflows deploy incubator-budget-stop --location="$REGION" --source="$here/budget-stop.yaml" --service-account="$STOPPER" --set-env-vars="ZONE=$ZONE,VM=$VM"
gcloud eventarc triggers describe incubator-budget-stop --location="$REGION" > /dev/null 2>&1 ||
  again gcloud eventarc triggers create incubator-budget-stop --location="$REGION" --destination-workflow=incubator-budget-stop --destination-workflow-location="$REGION" \
    --event-filters=type=google.cloud.pubsub.topic.v1.messagePublished --transport-topic="projects/$PROJECT/topics/incubator-budget" --service-account="$STOPPER"
BILLING=$(gcloud billing projects describe "$PROJECT" --format='value(billingAccountName.basename())')
BUDGET=$(gcloud billing budgets list --billing-account="$BILLING" --filter='displayName="Incubator stop"' --format='value(name)')
if [[ $BUDGET ]]; then gcloud billing budgets update "$BUDGET" --budget-amount="$LIMIT" > /dev/null
else gcloud billing budgets create --billing-account="$BILLING" --display-name='Incubator stop' --budget-amount="$LIMIT" --calendar-period=month --filter-projects="projects/$PROJECT" \
  --credit-types-treatment=exclude-all-credits --threshold-rule=percent=0.8 --threshold-rule=percent=1.0 --notifications-rule-pubsub-topic="projects/$PROJECT/topics/incubator-budget" > /dev/null; fi

step "The job's settings and keys on GitHub"
set_variable() { gh variable set "$1" --repo "$RESULTS" --body "$2"; }
set_variable CLOUD_PROJECT "$PROJECT"; set_variable CLOUD_ZONE "$ZONE"; set_variable CLOUD_VM "$VM"
set_variable CLOUD_PROVIDER "$POOL/providers/github"; set_variable CLOUD_ACCOUNT "$KEEPER"; set_variable CLOUD_SETTINGS "$SETTINGS"
if ! gh secret list --repo "$WPI" | grep -q '^RESULTS_READ_KEY'; then
  keys=$(mktemp -d); ssh-keygen -q -t ed25519 -N '' -C health-page -f "$keys/key"
  gh repo deploy-key add "$keys/key.pub" --repo "$RESULTS" --title 'health page (read only)'
  gh secret set RESULTS_READ_KEY --repo "$WPI" < "$keys/key"; rm -rf "$keys"
fi

step 'The machine itself: on for some minutes'
gcloud compute instances start "$VM" --zone="$ZONE"
on_it() { gcloud compute ssh "$VM" --zone="$ZONE" --quiet --command="$1"; }
again on_it true
on_it 'mkdir -p ~/nightly && { [[ -d ~/nightly/wpi ]] || git clone -q https://github.com/arronei/web-platform-incubator.git ~/nightly/wpi; } && git -C ~/nightly/wpi pull -q'
new=$(on_it 'bash ~/nightly/wpi/cloud/setup-night.sh key' | grep '^ssh-ed25519 ')
if ! gh api "repos/$RESULTS/keys" --jq '.[].key' | grep -qF "$(cut -d' ' -f1,2 <<< "$new")"; then
  file=$(mktemp); echo "$new" > "$file"; gh repo deploy-key add "$file" --repo "$RESULTS" --title linux-2 --allow-write; rm "$file"
fi
on_it "PROJECT=$PROJECT bash ~/nightly/wpi/cloud/setup-night.sh install"

step 'The last check: a made-up bill over the limit turns the machine off'
MONTH=$(TZ=America/Los_Angeles date +%Y-%m-01T08:00:00Z)
say_cost() { gcloud pubsub topics publish incubator-budget --message="{\"budgetDisplayName\": \"test\", \"costAmount\": $1, \"costIntervalStart\": \"$MONTH\", \"budgetAmount\": $LIMIT, \"budgetAmountType\": \"SPECIFIED_AMOUNT\", \"currencyCode\": \"USD\"}" > /dev/null; }
say_cost 0.01; sleep 60
[[ $(state) == RUNNING ]] || { echo 'Stopped: a small bill turned the machine off too'; exit 1; }
for try in $(seq 40); do
  (( try % 12 == 1 )) && say_cost 9999   # a new trigger can take some minutes before it works
  [[ $(state) == TERMINATED ]] && { printf '\nDone. Everything works, the machine is off, and the nightly run is still turned off.\n'; exit 0; }
  sleep 15
done
gcloud compute instances stop "$VM" --zone="$ZONE"
echo "The budget stop didn't turn the machine off, so this script did. Everything else is set up. Please paste the lines from here:"
gcloud workflows executions list incubator-budget-stop --location="$REGION" --limit=3 --format='value(state,error.context)'
exit 1
