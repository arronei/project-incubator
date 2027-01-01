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

# The sorted lists in css_selector.cc too, but nothing else there: code keeps the order of the patches.
c=css/css_selector.cc; git checkout -qb pseudos main; mkdir -p css; printf '    {"link", CSSSelector::kPseudoLink},\n    {"muted", CSSSelector::kPseudoMuted},\n};\nstart\nend\n' > $c; git add css; git commit -qm pseudos
pseudo() { git checkout -qb "s$1" pseudos; printf '    {"link", CSSSelector::kPseudoLink},\n    {"%s",%b CSSSelector::%s},\n    {"muted", CSSSelector::kPseudoMuted},\n};\nstart\n%s();\nend\n' "$2" "$3" "$4" "$5" > $c; git commit -qam "add $1"; git format-patch -1 -q -o "ps$1"; }
pseudo marked marked-line '\n    ' kPseudoMarkedLine zzz; pseudo loading loading '' kPseudoLoading aaa; pseudo other marked-line '' kPseudoOther bbb
for order in "marked loading" "loading marked"; do
  git checkout -qB s pseudos; for n in $order; do python3 "$script" ps$n/*.patch; done
  [ "$(grep -o '{"[a-z-]*' $c | tr -d '\n')" = '{"link{"loading{"marked-line{"muted' ]
  [ "$(sed -n '/start/,$p' $c | tr '\n' ' ')" = "start $([ "$order" = "marked loading" ] && echo 'zzz(); aaa();' || echo 'aaa(); zzz();') end " ]
done
git checkout -qB s pseudos; python3 "$script" psmarked/*.patch
if python3 "$script" psother/*.patch; then echo "FAIL: one pseudo-class for two things was not stopped"; exit 1; fi
git am --abort

# A patch with the project's old name stacks with one that has the new name, and shared lines are kept once.
for n in old new; do
  [ $n = old ] && x='Project Incubator' y='Project' || { x='WPI'; y='Web Platform'; }
  git checkout -qb name$n main; printf 'base\n// %s: the switch\n// by %s\n// Incubator\nHTMLAdditions switch\n' "$x" "$y" > flags.cc; echo $n > $n.txt
  git add flags.cc $n.txt; git commit -qm "[Project Incubator] $n"; git format-patch -1 -q -o "pname$n"; done
for order in "old new" "new old"; do
  git checkout -qB names main; for n in $order; do python3 "$script" pname$n/*.patch; done
  [ "$(tr '\n' '|' < flags.cc)" = "base|// WPI: the switch|// by Web Platform|// Incubator|HTMLAdditions switch|" ]
  [ "$(git log -2 --format=%s | sort | tr '\n' '|')" = "new|old|" ]   # git am drops the [name]
done

# So does an old patch that builds on another old one, when it needs a merge.
git checkout -qb parent main; printf '// Project Incubator: one\n1\n2\n3\n4\n5\n6\n' > code.cc; git add code.cc; git commit -qm parent; git format-patch -1 -q -o pparent
git checkout -qb child parent; printf '// Project Incubator: one\n1\n2 child\n3\n4\n5\n6\n' > code.cc; git commit -qam child; git format-patch -1 -q -o pchild
git checkout -qb between parent; printf '// Project Incubator: one\n1\n2\n3\n4\n5 between\n6\n' > code.cc; git commit -qam between; git format-patch -1 -q -o pbetween
git checkout -q -b family main; python3 "$script" pparent/*.patch pbetween/*.patch pchild/*.patch
[ "$(tr '\n' '|' < code.cc)" = "// WPI: one|1|2 child|3|4|5 between|6|" ]
if python3 "$script" missing.patch > missing.log; then exit 1; fi; grep -q '^missing.patch: conflict needs a person' missing.log

# A hash that stands for two files in this repository, after another patch changed the same file: git alone stops there.
git checkout -qb short main; printf '1\n2\n3\n4\n5\n6\n7\n8\n9\n' > s.txt; git add s.txt; git commit -qm short; h=$(git rev-parse short:s.txt | cut -c1-4)
python3 - "$h" <<'PY'
import hashlib, subprocess, sys
i = 0
while not hashlib.sha1(b"blob %d\0%d" % (len(str(i)), i)).hexdigest().startswith(sys.argv[1]): i += 1
subprocess.run(["git", "hash-object", "-w", "--stdin"], input=b"%d" % i, check=True, stdout=subprocess.DEVNULL)
PY
for x in "first 2 two" "second 4 four"; do set -- $x; git checkout -qb $1 short; sed "s/^$2\$/$3/" s.txt > t; mv t s.txt; git commit -qam $1; git format-patch -1 -q --full-index -o p$1; done
sed "s/^index $h[0-9a-f]*/index $h/" psecond/*.patch > second.patch; grep -q "^index $h\\.\\." second.patch
git checkout -qB git1 first; if git am -3 second.patch > am.log 2>&1; then echo "FAIL: git took the short hash, so this tests nothing"; exit 1; fi; git am --abort
git checkout -qB ours short; python3 "$script" pfirst/*.patch second.patch; [ "$(tr -d '\n' < s.txt)" = 1two3four56789 ]

git checkout -qb clash main; echo different > flags.cc; git commit -qam clash
if python3 "$script" pa/*.patch; then echo "FAIL: real conflict was not stopped"; exit 1; fi
git am --abort
echo PASS
