#!/bin/sh
# Check stack-tree.py on a toy repo: moving between stacks writes only the files that differ, a left-out patch keeps its
# names, and a conflict or an uncommitted change leaves the checkout alone. Run: sh tools/test-stack-tree.sh
set -e
tool="$(cd "$(dirname "$0")" && pwd)/stack-tree.py"
d=$(mktemp -d); cd "$d"
git init -q -b main; git config user.email t@t; git config user.name t
names=third_party/blink/renderer/platform/runtime_enabled_features.json5; core=third_party/blink/renderer/core/dom
mkdir -p "$(dirname $names)" $core
printf '{\n  name: "Alpha",\n},\n{\n  name: "Zeta",\n},\n' > $names
echo 'int element;' > $core/element.h; echo '#include "third_party/blink/renderer/core/dom/element.h"' > $core/element.cc; echo base > flags.cc; echo mine > other.cc
git add .; git commit -qm base

mk() { # branch, feature name, file to add a line to
  git checkout -qb "$1" main
  printf '{\n  name: "Alpha",\n},\n{\n  name: "%s",\n},\n{\n  name: "Zeta",\n},\n' "$2" > $names
  echo "int $1;" >> "$3"
  git commit -qam "add $2"; git format-patch -1 -q --output="$d.$1.patch" HEAD
}
mk a FeatureA $core/element.h; mk b FeatureB flags.cc; mk c FeatureC other.cc
git checkout -q main; echo clash > flags.cc; git commit -qam clash; git branch clash; git reset -q --hard HEAD~1
a="$d.a.patch"; b="$d.b.patch"; c="$d.c.patch"
name() { basename "$1" .patch; }
stamp() { stat -c %y "$1" 2>/dev/null || stat -f %Fm "$1"; }

one=$(python3 "$tool" make "$a" "$b" "$c" 2>/dev/null)
[ "$(git rev-parse HEAD)" = "$(git rev-parse main)" ]          # make leaves the checkout alone
python3 "$tool" switch; [ "$(git rev-parse HEAD)" = "$one" ]
grep -c 'name: "Feature' $names | grep -qx 3
python3 "$tool" built "$a" "$b" "$c"

# Dropping b must not write the shared list or element.h.
list=$(stamp $names); element=$(stamp $core/element.h); sleep 1
python3 "$tool" make --absent "$(name "$b")" "$a" "$b" "$c" >/dev/null 2>&1
python3 "$tool" cost | grep -q 'About 1 C++'
python3 "$tool" switch
[ "$(stamp $names)" = "$list" ]; [ "$(stamp $core/element.h)" = "$element" ]
[ "$(cat flags.cc)" = base ]; grep -q FeatureB $names; grep -q 'int a;' $core/element.h

# A compile error's line leads to its patch, and the version that built is kept until Chromium moves.
[ "$(python3 "$tool" who $core/element.h:2)" = "$(name "$a")" ]; [ -z "$(python3 "$tool" who $core/element.h:1)" ]
cmp "$(python3 "$tool" last-built "$(name "$a")")" "$a"
if python3 "$tool" last-built --base clash "$(name "$a")" 2>/dev/null; then echo "FAIL: built on another Chromium"; exit 1; fi

# A moved patch keeps its message and author, on the new base.
moved=$(python3 "$tool" rebase --base clash "$a" 2>/dev/null)
[ "$(git rev-parse "$moved~1")" = "$(git rev-parse clash)" ]; [ "$(git log -1 --format='%an %s' "$moved")" = 't add FeatureA' ]

# An older patch's chrome://flags switch gets its never-expire entry, once, when the patch moves.
git checkout -q main; mkdir -p chrome/browser
printf '[\n  "enable-gpu",\n  "enable-input"\n]\n' > chrome/browser/flag-never-expire-list.json
printf '[\n  {\n    "name": "enable-input"\n  }\n]\n' > chrome/browser/flag-metadata.json
git add .; git commit -qm flags; git branch flags; git reset -q --hard HEAD~1
git checkout -qb old flags
printf '[\n  {\n    "name": "enable-html-additions"\n  },\n  {\n    "name": "enable-input"\n  }\n]\n' > chrome/browser/flag-metadata.json
git commit -qam switch; git format-patch -1 -q --output="$d.old.patch" HEAD
moved=$(python3 "$tool" rebase --base flags "$d.old.patch" 2>/dev/null)
git show "$moved:chrome/browser/flag-never-expire-list.json" | tr -d '\n ' | grep -qxF '["enable-gpu","enable-html-additions","enable-input"]'
git format-patch -1 -q --output="$d.old.patch" "$moved"
[ "$(git rev-parse "$(python3 "$tool" rebase --base flags "$d.old.patch" 2>/dev/null)^{tree}")" = "$(git rev-parse "$moved^{tree}")" ]
git checkout -q "$one"

# Corrected Chromium tests go in after the patches. One that doesn't apply is left out and named; one that changes code stops it.
cp -r "$(dirname "$tool")" "$d/tools"; mkdir -p "$d/config/test-tree"; fixed="$d/tools/stack-tree.py"; printf '/tools/\n/config/\n' >> .git/info/exclude
git checkout -q main; mkdir -p third_party/blink/web_tests; echo old > third_party/blink/web_tests/t.html; git add third_party; git commit -qm test; git branch tests; git reset -q --hard HEAD~1
git checkout -q tests; echo new > third_party/blink/web_tests/t.html; echo second > third_party/blink/web_tests/t2.html; git add -N third_party; git diff > config/test-tree/fix.diff; git reset -q --hard; rm -f third_party/blink/web_tests/t2.html
with=$(python3 "$fixed" make --base tests "$a" 2>/dev/null)
[ "$(git show "$with:third_party/blink/web_tests/t.html") $(git show "$with:third_party/blink/web_tests/t2.html")" = 'new second' ]; git show "$with:$core/element.h" | grep -q 'int a;'
without=$(python3 "$fixed" make --base main "$a" 2>"$d.said"); grep -q 'left out, it does not apply: fix.diff' "$d.said"
[ "$(git rev-parse "$without^{tree}")" = "$(git rev-parse "$(python3 "$tool" make --base main "$a" 2>/dev/null)^{tree}")" ]
printf 'diff --git a/flags.cc b/flags.cc\n--- a/flags.cc\n+++ b/flags.cc\n@@ -1 +1 @@\n-base\n+x\n' > config/test-tree/fix.diff
if python3 "$fixed" make --base main "$a" >/dev/null 2>&1; then echo "FAIL: a test correction changed code"; exit 1; fi
rm config/test-tree/fix.diff

# Fixes for Chromium's own bugs go in too, code and all, and the commit names them as flaky.ps1 does. One that doesn't apply is left out.
mkdir config/chromium-fixes; printf 'diff --git a/flags.cc b/flags.cc\n--- a/flags.cc\n+++ b/flags.cc\n@@ -1 +1 @@\n-base\n+fixed\n' > config/chromium-fixes/good.diff
printf 'diff --git a/other.cc b/other.cc\n--- a/other.cc\n+++ b/other.cc\n@@ -1 +1 @@\n-theirs\n+fixed\n' > config/chromium-fixes/old.diff
with=$(python3 "$fixed" make --base main "$a" 2>"$d.said"); grep -q 'Chromium fix left out, it does not apply: old.diff' "$d.said"
[ "$(git show "$with:flags.cc") $(git show "$with:other.cc")" = 'fixed mine' ]; git show "$with:$core/element.h" | grep -q 'int a;'
[ "$(git log -1 --format=%B "$with" | grep '^Chromium fixes: ')" = "Chromium fixes: good@$(sha256sum config/chromium-fixes/good.diff | cut -c1-12)" ]
without=$(python3 "$fixed" make --base main --no-fixes "$a" 2>/dev/null); [ "$(git show "$without:flags.cc")" = base ]
if git log -1 --format=%B "$without" | grep -q '^Chromium fixes'; then echo "FAIL: a build without the fixes names them"; exit 1; fi
git checkout -q "$one"; rm -rf "$d.said" config tools

before=$(git rev-parse HEAD)
if python3 "$tool" make --base clash "$a" "$b" >/dev/null 2>&1; then echo "FAIL: real conflict was not stopped"; exit 1; fi
[ "$(git rev-parse HEAD)" = "$before" ]; [ -z "$(git status --porcelain)" ]
# A computer without a git name can stack too, and git's own message is shown when it stops for something else.
git config --unset user.name; git config --unset user.email; git config user.useConfigOnly true
if GIT_CONFIG_GLOBAL=/dev/null python3 "$tool" make --base clash "$a" "$b" >/dev/null 2>&1; then echo "FAIL: real conflict was not stopped"; exit 1; fi
tree="$(git rev-parse --git-common-dir)/incubator/tree"
if [ -e "$(git -C "$tree" rev-parse --git-path rebase-apply)" ]; then echo "FAIL: a stopped git am was left behind"; exit 1; fi
[ "$(git rev-parse "$(GIT_CONFIG_GLOBAL=/dev/null python3 "$tool" make "$a" "$b" "$c" 2>/dev/null)^{tree}")" = "$(git rev-parse "$one^{tree}")" ]
GIT_CONFIG_GLOBAL=/dev/null python3 "$(dirname "$tool")/apply-patches.py" "$a" 2>&1 | grep -q 'user.useConfigOnly\|no email was given'
git am --abort 2>/dev/null || true
echo edit >> other.cc
if python3 "$tool" switch main >/dev/null 2>&1; then echo "FAIL: moved over an uncommitted change"; exit 1; fi
grep -q edit other.cc
rm -rf "$d" "$a" "$b" "$c" "$d.old.patch"
echo PASS
