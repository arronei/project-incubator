#!/usr/bin/env bash
# Estimates this month's cloud spend in USD from the daily workflow's own job times, so no billing access is needed.
# VM time = every "plan (N)" and "build (N)" job this month, plus 5 minutes each for boot and shutdown, at Spot rates.
# Add the disk and small charges as a fixed amount. Check it against the GCP billing page now and then, and raise the
# rates if Spot prices rise.
set -euo pipefail
: "${GITHUB_REPOSITORY:?}"
rate60=${RATE_60:-0.40}      # c3d-highcpu-60 Spot, us-central1, USD/hour (Dec 2026: 0.39)
rate180=${RATE_180:-1.20}    # c3d-highcpu-180 Spot (Dec 2026: 1.18)
fixed=${FIXED_MONTHLY:-45}   # 500 GB Hyperdisk Balanced (40) + egress, snapshots, IP (5)
month=$(date -u +%Y-%m-01)

runs=$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/daily.yml/runs?created=%3E%3D$month&per_page=100" \
  --jq '.workflow_runs[].id')
for id in $runs; do
  gh api "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs?per_page=100" --jq '
    .jobs[] | select(.started_at != null and .completed_at != null)
    | select(.name | test("^(plan|build) \\((60|180)\\)$"))
    | [(.name | capture("\\((?<n>[0-9]+)\\)").n), ((.completed_at | fromdate) - (.started_at | fromdate))] | @tsv'
done | awk -F'\t' -v r60="$rate60" -v r180="$rate180" -v fixed="$fixed" '
  { secs[$1] += $2 + 300 }
  END { printf "%.2f\n", fixed + secs[60] / 3600 * r60 + secs[180] / 3600 * r180 }'
