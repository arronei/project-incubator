#!/usr/bin/env bash
# One-off build on the VM: put Chromium at one commit, apply one or more patches, build, then stop the VM.
# Run it inside tmux, so closing the SSH window doesn't stop it:
#   tmux new -s build
#   ~/GitHub/project-incubator/cloud/build-one.sh <chromium-commit> <patch> [<patch> ...]
# A patch is a file path or an https URL. The commit can be a short hash from the last 60 days of main.
# If Spot reclaims the VM part way, start it again and run the same command: ninja carries on where it stopped.
# The VM shuts down 2 minutes after the build ends, pass or fail. KEEP_RUNNING=1 leaves it on.
# TARGETS (default: chrome) picks what to build.
set -uo pipefail
source "$HOME/.incubator.env"
commit=${1:?usage: $0 <chromium-commit> <patch> [<patch> ...]}
shift
[[ $# -gt 0 ]] || { echo "usage: $0 <chromium-commit> <patch> [<patch> ...]" >&2; exit 2; }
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
git checkout -q --detach "$sha"
echo "Chromium at $sha"
gclient sync -D --no-history --force

export GIT_AUTHOR_NAME="Project Incubator" GIT_AUTHOR_EMAIL="incubator@localhost"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
python3 "$INCUBATOR_HOME/tools/apply-patches.py" "${patches[@]}"
gclient runhooks

gn gen out/Default
start=$(date +%s)
autoninja -C out/Default $targets
status=0
echo "Built $targets in $(( ($(date +%s) - start) / 60 )) minutes."
