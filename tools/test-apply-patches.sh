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

# Lists of exposed names stay sorted, whichever patch goes first.
l=web_tests/webexposed/listing-expected.txt; git checkout -qb lists main; mkdir -p web_tests/webexposed; printf 'getter a\ngetter z\n' > $l
git add web_tests; git commit -qm lists
for n in m k; do git checkout -qb "l$n" lists; printf 'getter a\ngetter %s\ngetter z\n' $n > $l; git commit -qam "add $n"; git format-patch -1 -q -o "pl$n"; done
git checkout -q lists; python3 "$script" plm/*.patch plk/*.patch
[ "$(tr -d '\n' < $l)" = "getter agetter kgetter mgetter z" ]
# Whole new entries stay whole, and are sorted too. The same new entry with other lines needs a person.
git checkout -qb entries main; mkdir -p web_tests/webexposed; printf 'interface A\n    getter a\ninterface Z\n    getter z\n' > $l
git add web_tests; git commit -qm entries
entry() { git checkout -qb "e$1" entries; printf 'interface A\n    getter a\ninterface %s\n    getter %s\n    method b\ninterface Z\n    getter z\n' $2 $3 > $l; git commit -qam "add $1"; git format-patch -1 -q -o "pe$1"; }
entry M M 1; entry K K 2; entry other M 3
git checkout -q entries; python3 "$script" peM/*.patch peK/*.patch
[ "$(tr -d '\n' < $l | tr -s ' ')" = "interface A getter ainterface K getter 2 method binterface M getter 1 method binterface Z getter z" ]
if python3 "$script" peother/*.patch; then echo "FAIL: two versions of an entry were not stopped"; exit 1; fi
git am --abort

git checkout -qb clash main; echo different > flags.cc; git commit -qam clash
if python3 "$script" pa/*.patch; then echo "FAIL: real conflict was not stopped"; exit 1; fi
git am --abort
echo PASS
