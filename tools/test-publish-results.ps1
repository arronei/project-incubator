# Tests tools/send-results.py and daily/publish-results.ps1 on toy repos in a temporary folder. Needs git and python3; no
# Chromium, no network, and it pushes nothing outside that folder.
$ErrorActionPreference = 'Stop'
$inc = Split-Path $PSScriptRoot
$d = Join-Path ([IO.Path]::GetTempPath()) "test-publish-$([guid]::NewGuid())"; New-Item -ItemType Directory $d | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main
[Console]::OutputEncoding = [Text.Encoding]::Latin1   # as on Windows, where git's output isn't read as UTF-8
Set-Content "$d/private.json" '{ "private": ["test-box", "100.64.0.9", "/data/builds"] }'; $env:INCUBATOR_PRIVATE = "$d/private.json"
$old = 'a' * 40; $new = 'b' * 40
$dates = @{ $old = [datetime]'2026-01-01'; $new = [datetime]'2026-02-01' }
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }
function Patch($line, $test = 't') { "From x`n---`ndiff --git a/a.cc b/a.cc`n--- a/a.cc`n+++ b/a.cc`n@@ -1 +1 @@`n+$line`ndiff --git a/third_party/blink/web_tests/wpt_internal/one/t.html b/third_party/blink/web_tests/wpt_internal/one/t.html`n--- /dev/null`n+++ b/t.html`n@@ -0,0 +1 @@`n+$test`n-- `n2.0`n" }
function At([int]$minutes) { [datetime]::UtcNow.AddHours(-10).AddMinutes($minutes).ToString('yyyy-MM-ddTHH:mm:ssZ') }

git init -q --bare "$d/origin.git"; git init -q --bare "$d/results.git"
git clone -q "$d/origin.git" "$d/work" 2>$null; $w = "$d/work"
foreach ($n in 'one', 'two') {
  New-Item -ItemType Directory "$w/$n/spec", "$w/$n/tests", "$w/$n/patch" | Out-Null
  Set-Content "$w/$n/README.md" "# $n"; Set-Content "$w/$n/spec/index.html" spec; Set-Content "$w/$n/tests/t.html" t
  [IO.File]::WriteAllText("$w/$n/patch/$n.patch", (Patch 'first'))
}
Set-Content "$w/README.md" "# Repo`n`n| Proposal | What it adds | Details |`n| --- | --- | --- |`n| [one](one/) | One | [Spec](one/spec/) |`n| [two](two/) | Two | [Spec](two/spec/) |"
git -C $w add -A; git -C $w commit -q -m specs; $spec = git -C $w rev-parse HEAD
foreach ($n in 'one', 'two') {
  @{ flag = 'F'; summary = 's'; gaps = 'g'; changes = 'c'; proposal_commit = $spec; written = (At -100); chromium_revision = $old; security_review = @{ ok = $true; notes = 'fine' } } |
    ConvertTo-Json -Depth 5 | Set-Content "$w/$n/patch/patch.json"
}
git -C $w add -A; git -C $w commit -q -m patches; git -C $w push -q origin HEAD:main HEAD:next-build
git clone -q "$d/results.git" "$d/pcA" 2>$null; Set-Content "$d/pcA/README.md" results; git -C "$d/pcA" add -A; git -C "$d/pcA" commit -q -m start; git -C "$d/pcA" push -q origin HEAD:main 2>$null
git clone -q "$d/results.git" "$d/pcB"; git clone -q "$d/results.git" "$d/inbox"
git clone -q "$d/origin.git" "$d/HTML-Additions"; $r = "$d/HTML-Additions"

$extra = @()
function Send($pc, $builtOn, $proposal, $patch, $chromium, $ran, $gates) {
  [IO.File]::WriteAllText("$d/p.patch", $patch); $gates | ConvertTo-Json -Depth 8 | Set-Content "$d/g.json"
  $env:INCUBATOR_RESULTS = "$d/$pc"
  python3 "$inc/tools/send-results.py" --family HTML --proposal $proposal --gates "$d/g.json" --patch "$d/p.patch" --tested (git -C $w rev-parse HEAD) --chromium $chromium --built-on $builtOn --ran $ran @extra 2>&1 | Out-String
}
function Works($passed, $total) {
  @{ ok = ($passed -eq $total); detail = "$passed/$total"; passed = $passed; total = $total
     items = @(@{ test = 'one/tests/t.html'; status = $(if ($passed -eq $total) { 'passed' } else { 'failed' }); actual = "$passed/$total subtests" }) }
}
function Memory([bool]$ok) { @{ ok = $ok; detail = "memory $ok"; items = @(@{ test = 'x/m.html'; status = $(if ($ok) { 'passed' } else { 'failed' }) }) } }
function Publish { git -C "$d/inbox" pull -q; & "$inc/daily/publish-results.ps1" -Repo $r -Inbox "$d/inbox" -ChromiumDates $dates -Push *>&1 | Out-String }
function Json($proposal, $file) { git -C $r fetch -q; (git -C $r show "origin/main:$proposal/patch/$file") -join "`n" | ConvertFrom-Json }
function Head { git -C "$d/origin.git" rev-parse main }

try {
  # Two computers, one after the other without pulling: the second's push needs the first's commit.
  Send pcA linux-2 one (Patch 'first') $new (At 0) @{ works = ((Works 3 3) + @{ chromium_fixes = @('one-fix') }); memory = (Memory $true); performance = @{ ok = $true; detail = 'fine'
    suites = @([ordered]@{ suite = 'blink_perf.dom'; percent = -0.2; story = 'a_html_1'; story_percent = 23.0; extra = '<b>' })
    items = @(@{ test = 'blink_perf.dom/a_html_1 (a)'; status = 'slower'; actual = '23%' }) } } | Out-Null   # one slower story doesn't fail the check
  $out = Send pcB linux-1 two (Patch 'first') $new (At 1) @{ works = (Works 2 3) }
  Check 'second computer''s push goes through' ($out -match 'sent') $true
  $out = Publish
  Check 'passing result published' "$((Json one patch.json).tests.passed) $((Json one patch.json).built_on) $((Json one results.json).gates.memory.ok)" '3 linux-2 True'
  Check 'the speed check''s numbers stay, always as a list' "$((Json one patch.json).gates.performance.suites | ConvertTo-Json -Compress -AsArray) $((Json one results.json).gates.performance.suites -is [array])" '[{"suite":"blink_perf.dom","percent":-0.2,"story":"a_html_1","story_percent":23.0}] True'
  Check 'which fixes for Chromium''s bugs the build had, always as a list' "$((Json one results.json).gates.works.chromium_fixes | ConvertTo-Json -Compress -AsArray) $('chromium_fixes' -in (Json one results.json).gates.memory.PSObject.Properties.Name)" '["one-fix"] False'
  # Without verified, or a failed works gate and builds, the health page says "Not built or tested yet" (run.ps1).
  Check 'a pass is marked verified when its tests ended' "$(([datetime](Json one patch.json).verified).ToUniversalTime().ToString('s'))" ([datetime](Json one results.json).gates.works.ran).ToUniversalTime().ToString('s')
  Check 'its page is written' ((git -C $r show origin/main:one/patch/README.md) -join "`n" -match 'passed 3 of 3 tests') $true
  $m = Json two patch.json
  Check 'failure published as it is' "$($m.gates.works.ok) $($m.tests.passed)/$($m.tests.total) $($null -eq $m.verified) $($out -match 'two, linux-1.*NOT PASSED')" 'False 2/3 True True'
  Check 'a failure counts as built' "$($m.builds) $($m.gates.works.ok)" 'True False'
  Check 'author' (git -C "$d/origin.git" log -1 --format='%an|%b' main) 'Tester|'
  $h = Head; $out = Publish
  Check 'running again changes nothing' "$(Head) $($out -match 'Nothing new')" "$h True"

  Send pcA linux-2 one (Patch 'first') $new (At -30) @{ works = (Works 1 3) } | Out-Null
  Send pcA linux-2 one (Patch 'first') $old (At 30) @{ works = (Works 1 3) } | Out-Null
  Send pcA linux-2 one (Patch 'never pushed') $new (At 31) @{ works = (Works 3 3) } | Out-Null
  $out = Publish
  Check 'older run, older Chromium and unknown patch are left out' "$(Head) $(([regex]::Matches($out, 'one, linux-2.*left out')).Count)" "$h 4"

  $at40 = At 40
  Send pcB linux-1 one (Patch 'first') $new $at40 @{ memory = (Memory $false) } | Out-Null
  Publish | Out-Null
  $m = Json one patch.json
  Check 'a memory check alone changes only memory' "$($m.gates.memory.ok) $($m.tests.passed) $($m.built_on) $((Json one results.json).gates.works.ok)" 'False 3 linux-2 True'

  # A correction takes the place of the result of the same time, says so on the page, and only does it once.
  $fix = { param($at, $why, $gates) $script:extra = '--corrects', $why; Send pcB linux-1 one (Patch 'first') $new $at $gates; $script:extra = @() }
  & $fix (At 39) 'Too early.' @{ memory = (Memory $true) } | Out-Null; Publish | Out-Null
  Check 'a correction for another time is left out' "$((Json one results.json).gates.memory.ok) $($null -eq (Json one results.json).gates.memory.corrected)" 'False True'
  & $fix $at40 'A browser couldn''t start, which said nothing about the <b>patch</b>.' @{ memory = (Memory $true) } | Out-Null; Publish | Out-Null
  $g = (Json one results.json).gates.memory
  Check 'a correction is published' "$($g.ok) $($g.corrected) $((Json one patch.json).gates.memory.ok) $(([datetime]$g.ran).ToUniversalTime().ToString('s'))Z" "True A browser couldn't start, which said nothing about the <b>patch</b>. True $at40"
  $page = (git -C $r show origin/main:one/patch/RESULTS.md) -join "`n"
  Check 'and the page says why' "$($page -match 'Corrected afterwards: A browser') $(([regex]::Match($page, 'Corrected afterwards.*').Value))" 'True Corrected afterwards: A browser couldn''t start, which said nothing about the `<b>patch``</b>`.'
  $h = Head; Publish | Out-Null; Check 'and running again changes nothing' (Head) $h
  Check 'a correction needs the time' ((& { $script:extra = '--corrects', ' '; Send pcB linux-1 one (Patch 'first') $new $at40 @{ memory = (Memory $true) }; $script:extra = @() }) -match 'needs a reason') $true

  # Repeating a run's unsteady tests is no new run, and a failure on Windows isn't settled by a pass on Linux, whichever is sent first.
  $state = { $g = (Json one results.json).gates.regressions; "$($g.ok) $($g.platform) $($g.items.status) $($g.failed_on.PSObject.Properties.Name)/$($g.passed_on.PSObject.Properties.Name) $((Json one patch.json).gates.regressions.ok)" }
  $regs = { param($status) @{ regressions = @{ ok = ($status -in 'passed', 'flaky in Chromium'); detail = $status; summary = 'All ran.'; items = @(@{ test = 'x/u.html'; status = $status }) } } }
  $at41 = At 41; Send pcB linux-1 one (Patch 'first') $new $at41 (& $regs unsteady) | Out-Null; Publish | Out-Null
  $extra = '--repeated', (At 44); Send pcB linux-1 one (Patch 'first') $new $at41 (& $regs 'flaky in Chromium') | Out-Null; $extra = @(); Publish | Out-Null
  Check 'the repeats of a run take its place, with its time' "$(& $state) $(([datetime](Json one results.json).gates.regressions.ran).ToUniversalTime().ToString('s'))Z" "True linux flaky in Chromium / True $at41"
  $h = Head; Publish | Out-Null; Check 'and running again changes nothing' (Head) $h
  Send pcA linux-2 one (Patch 'first') $new (At 42) (& $regs failed) | Out-Null
  $extra = '--repeated', (At 46); Send pcB linux-1 one (Patch 'first') $new $at41 (& $regs 'flaky in Chromium') | Out-Null; $extra = @(); Publish | Out-Null
  Check 'the repeats of an older run don''t hide a newer failure' (& $state) 'False linux failed / False'
  function Windows($ok, $at) {
    git -C $w pull -q origin main
    & "$inc/daily/save-results.ps1" -PatchDir "$w/one/patch" -Revision $new -Ran (At $at) -Gates @{ regressions = @{ ok = $ok; detail = 'w'; platform = 'windows'; patch_version = (Json one results.json).gates.works.patch_version; items = @(@{ test = 'x/u.html'; status = $(if ($ok) { 'passed' } else { 'failed' }) }) } }
    git -C $w commit -qam windows; git -C $w push -q origin HEAD:main
  }
  Windows $true 43; Check 'a pass on Windows doesn''t settle Linux''s failure' (& $state) 'False linux failed /windows False'
  Send pcA linux-2 one (Patch 'first') $new (At 44) (& $regs passed) | Out-Null; Publish | Out-Null
  Check 'Linux''s own pass does' (& $state) 'True linux passed /windows True'
  Windows $false 45; Send pcA linux-2 one (Patch 'first') $new (At 47) (& $regs passed) | Out-Null; $out = Publish
  Check 'a pass on Linux doesn''t settle Windows'' failure' (& $state) 'False windows failed /linux False'
  $h = Head; Publish | Out-Null; Check 'and running again changes nothing' (Head) $h
  Windows $true 49; Send pcB linux-1 one (Patch 'first') $new (At 48) (& $regs failed) | Out-Null; Publish | Out-Null
  Check 'a failure on Linux that''s sent after a later pass on Windows counts' (& $state) 'False linux failed /windows False'

  # next-build's patch.json is older than main's, and the patch is the same: main's facts stay.
  git -C $w pull -q origin main; $m = Get-Content "$w/one/patch/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  $m.gaps = 'newer gaps'; $m.changes = 'newer changes'; $m.test_changes = @(@{ file = 'f' }); $m.written = (At -10); $m | ConvertTo-Json -Depth 8 | Set-Content "$w/one/patch/patch.json"
  git -C $w commit -qam facts; git -C $w push -q origin HEAD:main
  $gate = Works 3 3; $gate.items += @{ test = 'webexposed/l.html'; status = 'known failure'; features = @('Foo', 'Bar') }
  Send pcA linux-2 one (Patch 'first') $new (At 45) @{ works = $gate } | Out-Null
  Publish | Out-Null
  $m = Json one patch.json
  Check 'newer facts on main stay' "$($m.gaps), $($m.changes), $(@($m.test_changes).Count), $(@((Json one results.json).gates.works.items).Count)" 'newer gaps, newer changes, 1, 2'
  Check 'the features of a rerun come along' "$((Json one results.json).gates.works.items[1].features) $($null -eq (Json one results.json).gates.works.items[0].features)" 'Foo Bar True'

  # A new version on next-build.
  $clone = "$d/nb"; git clone -q -b next-build "$d/origin.git" $clone
  function Next($n, $text) { [IO.File]::WriteAllText("$clone/$n/patch/$n.patch", $text); git -C $clone commit -qam "$n $([guid]::NewGuid())"; git -C $clone push -q }
  Set-Content "$w/one/spec/index.html" 'newer spec'; git -C $w commit -qam spec; git -C $w pull -q --no-rebase origin main; git -C $w push -q origin HEAD:main; $spec2 = git -C $w log -1 --format=%H --no-merges -- one/spec; Start-Sleep 1
  Next one (Patch 'second – “é”'); Next two (Patch 'second – “é”')
  Send pcA linux-2 one (Patch 'second – “é”') $old (At 50) @{ works = (Works 4 5) } | Out-Null
  Publish | Out-Null
  Check 'a candidate that fails leaves the patch alone, and shows' "$((git -C $r show origin/main:one/patch/one.patch) -contains '+first') $((Json one results.json).attempt.gates.works.passed)$((Json one results.json).attempt.gates.works.detail) $((Json one patch.json).tests.passed)" 'True 4/5 3'
  # The same version failed on Windows: a pass on Linux, also on a newer Chromium, doesn't settle that.
  $onLinux = git -C $r show origin/main:one/patch/results.json
  git -C $w pull -q --no-rebase origin main; $x = Get-Content "$w/one/patch/results.json" -Raw | ConvertFrom-Json -AsHashtable; $x.attempt.gates.works.platform = 'windows'
  $x | ConvertTo-Json -Depth 8 | Set-Content "$w/one/patch/results.json"; git -C $w commit -qam 'failed on Windows'; git -C $w push -q origin HEAD:main
  Send pcA linux-2 one (Patch 'second – “é”') $new (At 55) @{ works = (Works 5 5) } | Out-Null
  $out = Publish; $x = Json one results.json
  Check 'a candidate that failed on Windows waits for a pass there' "$((git -C $r show origin/main:one/patch/one.patch) -contains '+first') $($x.attempt.gates.works.ok) $($x.attempt.gates.works.platform) $($null -ne $x.attempt.gates.works.passed_on.linux) $((Json one patch.json).tests.passed) $($out -match 'another system')" 'True False windows True 3 True'
  $h = Head; Publish | Out-Null; Check 'and once is enough' (Head) $h
  git -C $w pull -q --no-rebase origin main; $x = $onLinux | ConvertFrom-Json -AsHashtable; $x.gates.works.ok = $false; $x.gates.works.platform = 'windows'; $x.gates.works.Remove('patch_version')   # the old version failed, before results named their version
  $x | ConvertTo-Json -Depth 8 | Set-Content "$w/one/patch/results.json"; git -C $w commit -qam 'only on Linux'; git -C $w push -q origin HEAD:main
  Send pcA linux-2 one (Patch 'second – “é”') $new (At 60) @{ works = (Works 5 5) } | Out-Null
  Publish | Out-Null
  $m = Json one patch.json; $res = Json one results.json
  Check 'and counts as verified' ($null -ne $m.verified) $true
  Check 'and matches the spec it was updated after' $m.proposal_commit $spec2
  Check 'a candidate that passes is published with its patch' "$([bool]((git -C $r show origin/main:one/patch/one.patch) -match '^\+second')) $($m.tests.total) $($null -eq $res.attempt)" 'True 5 True'
  Check 'a failure of the old code says nothing about it' "$($m.gates.works.ok) $($res.gates.works.ok) $($res.gates.works.platform) $($null -eq $res.gates.works.failed_on)" 'True True linux True'
  Check 'checks of the old code are pending again' "$($null -eq $m.gates.memory) $($null -eq $res.gates.memory) $($m.gates.review.ok)" 'True True True'
  $h = Head; Publish | Out-Null; Check 'and running again changes nothing' (Head) $h

  # The published patch is newer than next-build's copy.
  git -C $w pull -q origin main; [IO.File]::WriteAllText("$w/two/patch/two.patch", (Patch 'third – “é”')); git -C $w commit -qam third; git -C $w push -q origin HEAD:main; $h = Head
  Send pcA linux-2 two (Patch 'second – “é”') $new (At 70) @{ works = (Works 3 3) } | Out-Null
  $out = Publish
  Check 'an older next-build copy never replaces a newer patch' "$(Head) $($out -match 'can''t tell')" "$h True"

  # Damaged or hostile files don't stop the others.
  $x = "$d/pcA/results/HTML/two"; New-Item -ItemType Directory -Force $x, "$d/pcA/results/HTML/evil" | Out-Null
  Set-Content "$x/broken.json" '{ not json'
  $good = Get-ChildItem $x -Filter *Z-linux-2-works.json | Select-Object -Last 1 | Get-Content -Raw | ConvertFrom-Json -AsHashtable
  $evil = $good.Clone(); $evil.proposal = '../../one'; $evil | ConvertTo-Json -Depth 8 | Set-Content "$d/pcA/results/HTML/evil/a.json"
  $lie = $good.Clone(); $lie.gates = @{ works = @{ ok = $true; passed = 1; total = 3; items = @() } }; $lie | ConvertTo-Json -Depth 8 | Set-Content "$x/lie.json"
  $n = 0; foreach ($s in @{ suite = 'blink_perf.dom<b>'; percent = 1; story = 'a'; story_percent = 1 }, @{ suite = 'blink_perf.dom'; percent = '1<b>'; story = 'a'; story_percent = 1 }, @{ suite = 'blink_perf.dom'; percent = 1; story = 'a b'; story_percent = 1 }, @{ suite = 'blink_perf.dom'; percent = 11; story = 'a'; story_percent = 11 }) {
    $bad1 = $good.Clone(); $bad1.gates = @{ performance = @{ ok = $true; suites = @($s) } }; $bad1 | ConvertTo-Json -Depth 8 | Set-Content "$x/suite-$([char](97 + $n++)).json"
  }
  $odd = $good.Clone(); $odd.gates = @{ works = @{ ok = $true; passed = 3; total = 3; items = @(); chromium_fixes = @('<b>') } }; $odd | ConvertTo-Json -Depth 8 | Set-Content "$x/odd.json"
  $slow = $good.Clone(); $slow.gates = @{ memory = @{ ok = $true; items = @(@{ test = 'x/m.html'; status = 'slower' }) } }; $slow | ConvertTo-Json -Depth 8 | Set-Content "$x/slow.json"
  git -C "$d/pcA" add -A; git -C "$d/pcA" commit -q -m bad
  Send pcA linux-2 two (Patch 'third – “é”') $new (At 80) @{ works = (Works 3 3) } | Out-Null
  $out = Publish
  Check 'bad files are named and the good one is published' "$(([regex]::Matches($out, 'can''t be used')).Count) $((Json two patch.json).tests.passed) $($null -eq (Json two results.json).attempt)" '9 3 True'

  # Private names never reach the results repo.
  $sent = git -C "$d/results.git" rev-parse main
  foreach ($t in 'on TEST-BOX', "a`ntest-box:1", "$([char]27)[31mtest-box", 'at 100.64.0.9:80', '/data/builds/out') {
    $out = Send pcA linux-2 one (Patch 'first') $new (At 80) @{ works = @{ ok = $true; detail = 'd'; items = @(@{ test = 'x/a.html'; status = 'passed'; log = $t }) } }
    Check "private text is refused: $($t -replace '[^ -~]', '.')" "$($out -match 'must stay private') $(git -C "$d/pcA" status --short)" 'True '
  }
  # Folders of a Windows computer, whose backslashes JSON doubles.
  Set-Content "$d/private.json" '{ "private": ["d:\\secret\\runs"] }'
  foreach ($t in 'D:\secret\runs\x', 'D:/secret/runs', 'a\\d:\\secret\\runs') {
    $out = Send pcA linux-2 one (Patch 'first') $new (At 80) @{ works = @{ ok = $true; detail = 'd'; items = @(@{ test = 'x/a.html'; status = 'passed'; log = $t }) } }
    Check "a private Windows folder is refused: $t" "$($out -match 'must stay private') $(git -C "$d/pcA" status --short)" 'True '
  }
  Set-Content "$d/private.json" '{ "private": ["test-box", "100.64.0.9", "/data/builds"] }'
  $out = Send pcA linux-2 test-box (Patch 'first') $new (At 80) @{ works = (Works 3 3) }
  Check 'also in the file''s name' ($out -match 'must stay private') $true
  $env:INCUBATOR_PRIVATE = "$d/none.json"
  $out = Send pcA linux-2 one (Patch 'first') $new (At 80) @{ works = (Works 3 3) }
  Check 'nothing is sent without the list' ($out -match 'Nothing sent') $true
  $env:INCUBATOR_PRIVATE = "$d/private.json"
  foreach ($c in @(@('-m', 'from test-box'), @('-m', 'x', '--author', 'me <me@test-box>'))) {
    git -C "$d/pcA" commit -q --allow-empty @c
    $out = python3 "$inc/tools/send-results.py" --push 2>&1 | Out-String
    Check "a waiting commit with a private name is refused: $($c[-1])" ($out -match 'must stay private') $true
    git -C "$d/pcA" fetch -q; git -C "$d/pcA" reset -q --hard origin/main
  }
  # A computer named like the public address in every commit: only the author lines with exactly that identity don't count.
  Set-Content "$d/private.json" '{ "private": ["arronei"] }'
  $us = 'Arron Eicholz', '4141737+arronei@users.noreply.github.com'
  foreach ($c in @(@('-m', "see $($us[1])"), @('-m', 'x', '--author', "Someone <$($us[1])>"), @('-m', 'x', '--author', "$($us[0]) <arronei@box>"))) {
    git -C "$d/pcA" -c "user.name=$($us[0])" -c "user.email=$($us[1])" commit -q --allow-empty @c
    $out = python3 "$inc/tools/send-results.py" --push 2>&1 | Out-String
    Check "named like the public address, still refused: $($c[-1])" ($out -match 'must stay private') $true
    git -C "$d/pcA" fetch -q; git -C "$d/pcA" reset -q --hard origin/main
  }
  Check 'none of it was pushed' (git -C "$d/results.git" rev-parse main) $sent
  git -C "$d/pcA" -c "user.name=$($us[0])" -c "user.email=$($us[1])" commit -q --allow-empty -m 'x'
  $out = python3 "$inc/tools/send-results.py" --push 2>&1 | Out-String
  Check 'named like the public address: our own commits go out' "$($out.Trim()) $((git -C "$d/results.git" rev-parse main) -eq (git -C "$d/pcA" rev-parse HEAD))" 'sent True'
  Set-Content "$d/private.json" '{ "private": ["test-box", "100.64.0.9", "/data/builds"] }'
  $home1 = @{ works = @{ ok = $true; detail = "$HOME/x"; passed = 3; total = 3 } }
  Send pcA linux-2 one (Patch 'first') $old (At 81) $home1 | Out-Null
  Check 'home folder is cut, identity is fixed' "$((git -C "$d/results.git" show main) -join '' -match '"detail": "~/x"') $(git -C "$d/results.git" log -1 --format='%an %ae %cn %ce' main)" 'True Arron Eicholz 4141737+arronei@users.noreply.github.com Arron Eicholz 4141737+arronei@users.noreply.github.com'
  if (-not $IsWindows) {   # there, the real home folder is one like this
    $was = $env:HOME; $env:HOME = 'C:\Users\Some One'; $windows = @{ works = @{ ok = $true; detail = 'c:\users\Some One\x and C:/Users/Some One/y'; passed = 3; total = 3 } }
    Send pcA linux-2 one (Patch 'first') $old (At 82) $windows | Out-Null; $env:HOME = $was
    Check 'a Windows home folder is cut too' ((git -C "$d/results.git" show main) -join '' -match '"detail": "~\\\\x and ~/y"') $true
  }

  # Text that tries to get something onto a page, and a link to a file outside.
  $x = '<script>alert(1)</script>'
  $text = "a ``b`n`n$x`n`nc`` \``$x`` \$x [l](javascript:alert(1)) ![i](https://example.com/i.png) *e*{: onclick=`"alert(1)`"} {{ site.x }} {% include x %}"
  Send pcA linux-2 two (Patch 'third – “é”') $new (At 85) @{ works = @{ ok = $false; detail = $text; passed = 1; total = 2; extra = $x
    items = @(@{ test = 'x/a.html'; status = 'failed'; reason = $text; log = "</pre>$x{{ x }}"; actual = '1/2'; extra = $x }) } } | Out-Null
  Publish | Out-Null
  $pages = 'README.md', 'RESULTS.md' | ForEach-Object { (git -C "$d/origin.git" show "main:two/patch/$_") -join "`n" }
  if ($env:KEEP_PAGES) { Set-Content "$env:KEEP_PAGES/README.md" $pages[0]; Set-Content "$env:KEEP_PAGES/RESULTS.md" $pages[1] }
  $outside = $pages -replace '(?<![\\`])`[^`\n]+`'   # what's left once well-formed code is taken out
  Check 'hostile text: published' ((Json two patch.json).tests.passed) 1
  $found = @($outside | Select-String '<script|\]\(javascript|!\[i\]\(|\{:' -AllMatches).Count + @($pages | Select-String '\{\{|\{%' -AllMatches).Count
  Check 'hostile text: no tags, links, pictures, attributes or Liquid' $found 0
  Check 'hostile text: unknown fields are dropped' ([bool]((git -C "$d/origin.git" show main:two/patch/results.json) -match '"extra"')) $false
  Set-Content "$d/secret.json" '{ "secret": 1 }'
  New-Item -ItemType SymbolicLink "$d/pcA/results/HTML/two/link.json" -Target "$d/secret.json" | Out-Null
  git -C "$d/pcA" add -A; git -C "$d/pcA" commit -q -m link; git -C "$d/pcA" push -q origin HEAD:main
  Check 'a link in the results repo is never read' ((Publish) -match 'link.json|secret') $false

  # A trial build on a commit that only the testing computer has.
  function global:Invoke-RestMethod { throw 'not found' }
  $h = Head; Send pcA linux-2 two (Patch 'third – “é”') ('c' * 40) (At 86) @{ memory = (Memory $true) } | Out-Null
  $out = Publish
  Check 'an unknown Chromium commit is not published' "$(Head) $($out -match 'two.*not published')" "$h True"
  Remove-Item function:global:Invoke-RestMethod

  # The page says on which system the tests ran.
  Check 'the system is on the page' "$((Json two results.json).gates.works.platform) $((Json two patch.json).gates.works.platform) $((git -C $r show origin/main:two/patch/RESULTS.md) -join '' -match ', on Linux\.')" 'linux linux True'

  # Files that daily/send.ps1 writes: tests to add to a patch, and the run's status.
  $env:INCUBATOR_RESULTS = "$d/pcA"
  function Write-Sent($path, $value) { New-Item -ItemType Directory -Force (Split-Path "$d/pcA/$path") | Out-Null; [IO.File]::WriteAllText("$d/pcA/$path", $(if ($value -is [string]) { $value } else { $value | ConvertTo-Json -Depth 9 })) }
  function Add-Sent([string[]]$paths) { python3 "$inc/tools/send-results.py" --add @paths --message sent 2>&1 | Out-String }
  $tests = { param($t, $n = 'two') @{ format = 1; built_on = 'linux-2'; ran = (At 100); tests = @{ $n = @($t) } } }
  Write-Sent 'regressions/HTML/1.json' (& $tests 'fast/x.html', 'external/wpt/y'); Write-Sent 'regressions/HTML/2.json' (& $tests '--driver=/bin/x'); Write-Sent 'regressions/HTML/3.json' (& $tests '../../x')
  Write-Sent 'regressions/HTML/4.json' (& $tests 'a' '../one'); Write-Sent 'regressions/HTML/5.json' (& $tests 'fast/x.html' 'gone')
  Add-Sent 'regressions/HTML' | Out-Null; $out = Publish
  Check 'regression tests: added, and bad ones refused' "$((Json two patch.json).regression_tests) $(([regex]::Matches($out, '\d\.json can''t be used')).Count)" 'fast/x.html external/wpt/y 3'
  $h = Head; Publish | Out-Null; Check 'regression tests: once' (Head) $h
  $env:INCUBATOR_SEND = 'trial'; Send pcA linux-2 two (Patch 'third – “é”') $new (At 101) @{ works = (Works 3 3) } | Out-Null; $env:INCUBATOR_SEND = $null
  Publish | Out-Null; Check 'a trial''s results are sent, and never published' "$(@(git -C "$d/results.git" ls-tree -r --name-only main trial/results).Count) $(Head)" "1 $h"

  $env:INCUBATOR_RESULTS = "$d/pcA"
  Write-Sent 'attempts/linux-2/2026-01-01/a.jsonl' "{ `"at`": `"$HOME/x`" }`n"; Write-Sent 'attempts/linux-2/2026-01-01/b.jsonl' 'on test-box'; Write-Sent 'other/x.json' 'x'
  $said1 = Add-Sent 'attempts/linux-2', 'confirmed/linux-2.json'; $files = { @(git -C "$d/results.git" ls-tree -r --name-only main attempts other) -join ' ' }
  Check 'other files: home folder cut, private ones left out, the rest sent' "$((git -C "$d/results.git" show main:attempts/linux-2/2026-01-01/a.jsonl)) $($said1 -match 'left out: \S+b\.jsonl') $(& $files)" '{ "at": "~/x" } True attempts/linux-2/2026-01-01/a.jsonl'
  Remove-Item -Recurse "$d/pcA/attempts/linux-2/2026-01-01"; Add-Sent 'attempts/linux-2' | Out-Null
  Check 'other files: deleted ones go' (& $files) ''
  Check 'other files: only in their folders' "$((Add-Sent 'results/HTML') -match 'Nothing sent') $((Add-Sent 'status/../results') -match 'Nothing sent')" 'True True'
  Move-Item "$d/results.git" "$d/away.git"; Write-Sent 'status/linux-2.json' '{}'
  $slow = "$d/no-wait.py"; Set-Content $slow "import sys, time, runpy`ntime.sleep = lambda s: None`nsys.argv = sys.argv[1:]`nrunpy.run_path(sys.argv[0], run_name='__main__')"
  python3 $slow "$inc/tools/send-results.py" --add status --message x *> $null; $code = $LASTEXITCODE; Move-Item "$d/away.git" "$d/results.git"
  Check 'other files: without GitHub, kept for the next time' "$code $((Add-Sent 'status') -match 'sent') $(git -C "$d/results.git" show main:status/linux-2.json)" '3 True {}'

  . "$inc/daily/chromium-date.ps1"; . "$inc/daily/received.ps1"; $ChromiumDates[$new] = $dates[$new]
  $status = { @{ format = 1; built_on = 'linux-2'; time = (At 110); night = '2026-01-01'; build = @{ state = 'ok'; finished = (At 109); minutes = 61; revision = $new; note = '<b>[x](javascript:1)'; problems = @('one'); extra = 'x' }
    chromium = @{ revision = $new; date = '1999-01-01' }; stack = @{ state = 'conflicts'; conflicts = @('two'); note = 'n' } } }
  $page = { param($sent, $there) Write-Sent 'status/linux-2.json' $sent; Add-Sent 'status' | Out-Null; git -C "$d/inbox" pull -q; $s = @{ build = $there; proposals = 'kept' }; $did = Set-ReceivedStatus $s "$d/inbox" 3>$null 6>$null; "$did $($s.build.state) $($s.chromium.date) $($s.stack.conflicts) $($s.proposals) $($s.build.extra)" }
  Check 'status: a newer one is taken, with Chromium''s own date' (& $page (& $status) @{ state = 'running'; time = (At 100) }) 'True ok 2026-02-01T00:00:00Z two kept '
  Check 'status: not over a newer one' (& $page (& $status) @{ state = 'running'; time = (At 111) }) 'False running   kept '
  Check 'status: nor over one from before they said when' (& $page (& $status) @{ state = 'running'; last = (At 111) }) 'False running   kept '
  foreach ($bad1 in @{ state = '<b>' }, @{ state = 'ok'; revision = 'x' }, @{ state = 'ok'; minutes = 'x' }, @{ state = 'ok'; finished = '2999-01-01' }, 'x') {
    $s = & $status; $s.build = $bad1; Check "status: refused, $($bad1 | ConvertTo-Json -Compress)" (& $page $s @{ state = 'running'; time = (At 100) }) 'False running   kept '
  }

  # Someone else pushes to main in the middle: the first push is refused, and nothing of theirs is lost.
  $hook = "$d/origin.git/hooks/pre-receive"
  $dir, $clone = $d, $w -replace '\\', '/'   # for sh, also on Windows
  Set-Content $hook "#!/bin/sh`n[ -e $dir/raced ] && exit 0`ntouch $dir/raced`nunset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_DIR`ncd $clone && git pull -q origin main && echo theirs > theirs.txt && git add -A && git commit -q -m theirs && git push -q origin HEAD:main`nexit 1"
  if (-not $IsWindows) { chmod +x $hook }
  Send pcA linux-2 one (Patch 'second – “é”') $new (At 90) @{ memory = (Memory $true) } | Out-Null
  $out = Publish
  git -C $w pull -q origin main; New-Item -ItemType Directory "$w/_data" | Out-Null; Set-Content "$w/_data/archived.json" '[{ "folder": "one", "archived": "2026-01-02" }]'
  git -C $w add -A; git -C $w commit -q -m archive; git -C $w push -q origin HEAD:main; $h = Head
  Send pcA linux-2 one (Patch 'second – “é”') $new (At 95) @{ memory = (Memory $false) } | Out-Null
  $archivedOut = Publish
  Check 'nothing is published for an archived proposal' "$(Head) $($archivedOut -match 'one.*the proposal is archived')" "$h True"
  Check 'a push race starts again and keeps both' "$($out -match 'starting again') $((git -C "$d/origin.git" show main:theirs.txt)) $((Json one patch.json).gates.memory.ok)" 'True theirs True'
} finally { Remove-Item -Recurse -Force $d }
if ($script:bad) { "$($script:bad) failed"; exit 1 } else { 'All passed.' }
