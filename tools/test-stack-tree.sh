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

before=$(git rev-parse HEAD)
if python3 "$tool" make --base clash "$a" "$b" >/dev/null 2>&1; then echo "FAIL: real conflict was not stopped"; exit 1; fi
[ "$(git rev-parse HEAD)" = "$before" ]; [ -z "$(git status --porcelain)" ]
echo edit >> other.cc
if python3 "$tool" switch main >/dev/null 2>&1; then echo "FAIL: moved over an uncommitted change"; exit 1; fi
grep -q edit other.cc
rm -rf "$d" "$a" "$b" "$c"
echo PASS
