#!/usr/bin/env bash
# One-time setup on the build VM (Ubuntu 24.04), as your own user, not root. Safe to re-run.
# Gets the tools, the Chromium checkout (a few hours), both build folders, and the repos the daily run uses.
# Afterwards: cloud/setup-keeper.sh in Cloud Shell, for the nightly run (see cloud/README.md).
# BUILD_DIRS picks the build folders; the small one-off VM only needs Default:  BUILD_DIRS=Default cloud/setup-vm.sh
set -euo pipefail
BUILD_DIRS=${BUILD_DIRS:-Default Asan}
WORK=$HOME
CHROMIUM_DIR=$WORK/chromium
GITHUB_DIR=$WORK/GitHub

sudo apt-get update
sudo apt-get install -y git python3 curl wget ca-certificates sysstat tmux
# PowerShell 7 runs the daily scripts; Node.js runs the proposal test runner.
source /etc/os-release
wget -q "https://packages.microsoft.com/config/ubuntu/$VERSION_ID/packages-microsoft-prod.deb" -O /tmp/packages-microsoft-prod.deb
sudo dpkg -i /tmp/packages-microsoft-prod.deb
sudo apt-get update
sudo apt-get install -y powershell
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt-get install -y nodejs

[[ -d $WORK/depot_tools ]] || git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git "$WORK/depot_tools"
export PATH="$WORK/depot_tools:$PATH"

mkdir -p "$GITHUB_DIR"
[[ -d $GITHUB_DIR/wpi ]] || git clone https://github.com/arronei/web-platform-incubator.git "$GITHUB_DIR/wpi"
for repo in HTML-Additions CSS-Additions JavaScript-Additions; do
  [[ -d $GITHUB_DIR/$repo ]] || git clone "https://github.com/arronei/$repo.git" "$GITHUB_DIR/$repo"
done
INCUBATOR=$GITHUB_DIR/wpi

mkdir -p "$CHROMIUM_DIR"
cd "$CHROMIUM_DIR"
[[ -d src ]] || fetch --nohooks --no-history chromium
cd src
./build/install-build-deps.sh --no-prompt
gclient runhooks
cp "$INCUBATOR/CLAUDE.md" .
grep -qx CLAUDE.md .git/info/exclude || echo CLAUDE.md >> .git/info/exclude

# The same args as the Windows build.
for dir in $BUILD_DIRS; do
  mkdir -p "out/$dir"
  src_args=$INCUBATOR/config/args.gn; [[ $dir == Asan ]] && src_args=$INCUBATOR/config/args-asan.gn
  cp "$src_args" "out/$dir/args.gn"
  gn gen "out/$dir"
done

cat > "$WORK/.incubator.env" <<ENV
export PATH="$WORK/depot_tools:\$PATH"
export INCUBATOR_CHROMIUM="$CHROMIUM_DIR/src"
export INCUBATOR_REPOS="$GITHUB_DIR/HTML-Additions;$GITHUB_DIR/CSS-Additions;$GITHUB_DIR/JavaScript-Additions"
export INCUBATOR_HOME="$INCUBATOR"
ENV
echo "Setup done. Next: cloud/setup-keeper.sh in Cloud Shell (cloud/README.md)."
