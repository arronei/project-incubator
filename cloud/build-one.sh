#!/usr/bin/env bash
# One-off build on the VM: put Chromium at one commit, apply patches (or none, for a plain build), build, run a
# proposal's tests, then stop the VM. Run it inside tmux, so closing the SSH window doesn't stop it:
#   tmux new -s build
#   TESTS=tabs-element ~/GitHub/project-incubator/cloud/build-one.sh <chromium-commit> [<patch> ...]
# A patch is a file path or an https URL. The commit can be a short hash from the last 60 days of main.
# TESTS names proposals in HTML-Additions or CSS-Additions (exact folder names: tabs-element does not include tabs-element-v2). With patches, their tests run with the features on; with
# no patches, they run as --baseline, which lists the tests that pass on plain Chromium and so prove nothing.
# If Spot reclaims the VM part way, start it again and run the same command: ninja carries on where it stopped.
# The VM shuts down 2 minutes after the build ends, pass or fail. KEEP_RUNNING=1 leaves it on.
# TARGETS (default: chrome) picks what to build.
set -uo pipefail
source "$HOME/.incubator.env"
commit=${1:?usage: $0 <chromium-commit> [<patch> ...]}
shift
targets=${TARGETS:-chrome}
log=$HOME/build-one.log
work=$HOME/patches
status=1

finish() {
  echo "Build-one finished with status $status at $(date -u +%FT%TZ). Log: $log"
  if [[ ${KEEP_RUNNING:-0} != 1 ]]; then
    echo "Stopping the VM in 2 minutes (cancel with: sudo shutdown -c)."
    sudo shutdown -h +2
  fi
}
trap finish EXIT
exec > >(tee -a "$log") 2>&1
set -e
echo "== $(date -u +%FT%TZ) build-one $commit $*"

# Get the patches first, so a bad path fails before the long sync.
rm -rf "$work"; mkdir -p "$work"
patches=()
for p in "$@"; do
  if [[ $p == https://* ]]; then
    dest=$work/$(basename "${p%%\?*}")
    curl -fsSL "$p" -o "$dest"
  else
    dest=$(realpath "$p")
  fi
  patches+=("$dest")
done

cd "$INCUBATOR_CHROMIUM"
git am --abort 2>/dev/null || true
git reset -q --hard
# The checkout has no history, so fetch the commit. A full hash can be fetched directly; a short one needs recent main.
if ! git rev-parse -q --verify "$commit^{commit}" >/dev/null; then
  git fetch -q --depth=1 origin "$commit" 2>/dev/null || git fetch -q origin main --shallow-since=60.days.ago
fi
sha=$(git rev-parse --verify "$commit^{commit}")
export GIT_AUTHOR_NAME="Project Incubator" GIT_AUTHOR_EMAIL="incubator@localhost"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
# Straight from the last build's tree to this one: checking out plain Chromium in between would write every patched
# file again, and everything that includes one would compile again.
[[ ${#patches[@]} -gt 0 ]] || echo "No patches: plain Chromium build."
python3 "$INCUBATOR_HOME/tools/stack-tree.py" make --base "$sha" "${patches[@]}"
python3 "$INCUBATOR_HOME/tools/stack-tree.py" switch
echo "Chromium at $sha"
gclient sync -D --no-history --force

gn gen out/Default
start=$(date +%s)
autoninja -C out/Default $targets
echo "Built $targets in $(( ($(date +%s) - start) / 60 )) minutes."

# The proposal tests, in the build just made. --no-sandbox because Ubuntu 24.04 blocks the user namespaces Chrome's
# sandbox needs for a locally built browser. The test harness loads from wpt.live.
test_status=0
for proposal in ${TESTS:-}; do
  repo=
  for r in ${INCUBATOR_REPOS//;/ }; do
    git -C "$r" pull -q --ff-only || true
    [[ -d $r/$proposal/tests ]] && repo=$r
  done
  if [[ -z $repo ]]; then echo "No tests found for $proposal."; test_status=1; continue; fi
  mode=(); [[ ${#patches[@]} -eq 0 ]] && mode=(--baseline)
  echo "== Tests: $proposal ${mode[*]}"
  (cd "$repo" && CHROME="$INCUBATOR_CHROMIUM/out/Default/chrome" \
    CHROME_ARGS="--no-sandbox --enable-experimental-web-platform-features --enable-blink-features=HTMLAdditions,CSSAdditions" \
    node tools/run-tests.mjs "${mode[@]}" "${proposal%/}/") || test_status=1
done
status=$test_status
