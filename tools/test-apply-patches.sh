#!/bin/sh
# Check apply-patches.py on a toy repo: two patches that share identical switch lines and insert their own entries
# at the same spot must stack, and a real conflict must stop. Run: sh tools/test-apply-patches.sh
set -e
script="$(cd "$(dirname "$0")" && pwd)/apply-patches.py"
d=$(mktemp -d); cd "$d"
git init -q -b main; git config user.email t@t; git config user.name t
printf '{\n  name: "Alpha",\n},\n{\n  name: "Zeta",\n},\n' > f.json5; echo base > flags.cc
git add .; git commit -qm base

mk() { # branch, feature name
  git checkout -qb "$1" main
  printf '{\n  name: "Alpha",\n},\n{\n  name: "%s",\n  implied_by: ["HTMLAdditions"],\n},\n{\n  name: "Zeta",\n},\n' "$2" > f.json5
  printf 'base\nHTMLAdditions switch\n' > flags.cc
  git commit -qam "add $2"; git format-patch -1 -q -o "p$1"
}
mk a HighlightAttribute; mk b HiddenVisually

git checkout -qb both main
python3 "$script" pa/*.patch pb/*.patch
grep -c 'name: "Hi' f.json5 | grep -qx 2
grep -qx '  implied_by: \["HTMLAdditions"\],' f.json5
[ "$(grep -c HTMLAdditions flags.cc)" = 1 ]
! grep -q '^[<=>|]\{7\}' f.json5

git checkout -qb clash main; echo different > flags.cc; git commit -qam clash
if python3 "$script" pa/*.patch; then echo "FAIL: real conflict was not stopped"; exit 1; fi
git am --abort
echo PASS
