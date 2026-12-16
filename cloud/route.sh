#!/usr/bin/env bash
# Decides where today's run goes. Runs in a GitHub-hosted job.
# Writes builder=cloud|local|off and size=60|180 to $GITHUB_OUTPUT.
#   BUILDER       cloud (default), local or off. The repository variable, or the manual run's input.
#   MONTHLY_CAP   USD. When this month's estimated cloud spend reaches it, cloud runs go to CAP_FALLBACK.
#   CAP_FALLBACK  local (default) or off.
#   FORCE_SIZE    60 or 180, from a manual run. Otherwise Sundays start at 180 (the weekly ASan pass), other days at 60.
set -euo pipefail
builder=${BUILDER:-cloud}
cap=${MONTHLY_CAP:-90}
out=${GITHUB_OUTPUT:-/dev/stdout}

size=${FORCE_SIZE:-}
if [[ -z $size ]]; then
  if [[ $(date -u +%u) == 7 ]]; then size=180; else size=60; fi
fi

spend=$("$(dirname "$0")/spend.sh")
if [[ $builder == cloud ]] && awk -v s="$spend" -v c="$cap" 'BEGIN { exit !(s >= c) }'; then
  builder=${CAP_FALLBACK:-local}
  echo "::warning::Estimated cloud spend this month is \$$spend, at or over the \$$cap cap. Today's run goes to: $builder."
fi

echo "::notice::Builder: $builder. VM size if cloud: $size. Estimated cloud spend this month: \$$spend of \$$cap."
{ echo "builder=$builder"; echo "size=$size"; echo "spend=$spend"; } >> "$out"
