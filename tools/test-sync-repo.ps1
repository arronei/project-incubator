# Tests daily/sync-repo.ps1 and daily/merge-results.ps1 on toy repos in a temporary folder: two computers publish results for
# the same patch, one of them from a worktree. Needs only git; it pushes nothing outside that folder.
$ErrorActionPreference = 'Stop'
$inc = Split-Path $PSScriptRoot
$d = Join-Path ([IO.Path]::GetTempPath()) "test-sync-$([guid]::NewGuid())"; New-Item -ItemType Directory $d | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main
$old = 'a' * 40; $new = 'b' * 40; $dates = @{ $old = [datetime]'2026-01-01'; $new = [datetime]'2026-02-01' }
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }
. "$inc/daily/flaky.ps1"
function Patch($line, $from = 'x') { "From $from`n---`ndiff --git a/a.cc b/a.cc`n--- a/a.cc`n+++ b/a.cc`n@@ -1 +1 @@`n+$line`n-- `n2.0`n" }
function Read($path) { Get-Content $path -Raw | ConvertFrom-Json -AsHashtable }
function Save($path, $value) { [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 8).Replace("`r`n", "`n") + "`n") }
$v = @{}; foreach ($n in 'first', 'second', 'third') { [IO.File]::WriteAllText("$d/$n", (Patch $n)); $v[$n] = Get-PatchVersion "$d/$n" }

git init -q --bare "$d/origin.git"; git clone -q "$d/origin.git" "$d/CSS-Additions" 2>$null; $there = "$d/CSS-Additions"
New-Item -ItemType Directory "$there/one/spec", "$there/one/tests", "$there/one/patch", "$there/two/spec", "$there/two/patch" | Out-Null
Set-Content "$there/.gitattributes" '* text=auto eol=lf'
Set-Content "$there/one/spec/index.html", "$there/two/spec/index.html" spec; Set-Content "$there/one/tests/t.html" t
Set-Content "$there/README.md" "# Repo`n`n| Proposal | What it adds | Details |`n| --- | --- | --- |`n| [one](one/) | One | [Spec](one/spec/) |`n| [two](two/) | Two | [Spec](two/spec/) |"
foreach ($n in 'one', 'two') {
  Set-Content "$there/$n/README.md" "# $n"; [IO.File]::WriteAllText("$there/$n/patch/$n.patch", (Patch first))
  $gates = [ordered]@{}; $full = [ordered]@{}
  foreach ($k in 'works', 'memory', 'regressions', 'performance') {
    $gates[$k] = [ordered]@{ ok = $true; detail = 'start'; minutes = 1 }
    $full[$k] = [ordered]@{ ok = $true; detail = 'start'; minutes = 1; patch_version = $v.first; ran = '2026-03-01T00:00:00Z'; chromium_revision = $old; items = @() }
  }
  Save "$there/$n/patch/patch.json" ([ordered]@{ flag = 'F'; summary = 's'; gaps = 'g'; changes = 'c'; written = '2026-02-20T00:00:00Z'; regression_tests = @('a', 'b'); chromium_revision = $old; verified = '2026-03-01T00:00:00Z'; tests = @{ passed = 1; total = 1 }; gates = $gates })
  Save "$there/$n/patch/results.json" ([ordered]@{ gates = $full })
}
git -C $there add -A; git -C $there commit -q -m start; git -C $there push -q -u origin HEAD:main
# The other one is a worktree in a folder with the same name, as on the computer where this went wrong.
git clone -q "$d/origin.git" "$d/main"; git -C "$d/main" switch -q --detach; New-Item -ItemType Directory "$d/pub" | Out-Null
git -C "$d/main" worktree add -q "$d/pub/CSS-Additions" main; $here = "$d/pub/CSS-Additions"
Check 'the second copy is a worktree' (Test-Path "$here/.git" -PathType Leaf) $true
$start = git -C $there rev-parse HEAD

function Reset-Both { git -C $there reset -q --hard $start; git -C $there push -q -f origin HEAD:main; git -C $here fetch -q; git -C $here reset -q --hard $start }
# One check's result: -Ok null, $true or $false.
function Set-Result($repo, $check, $ok, $ran, $detail, $version = $v.first, $revision = $old, $name = 'one', $platform = $null) {
  $p = "$repo/$name/patch"; $m = Read "$p/patch.json"; $r = Read "$p/results.json"
  $m.gates[$check] = [ordered]@{ ok = $ok; detail = $detail; minutes = 2 }
  $r.gates[$check] = [ordered]@{ ok = $ok; detail = $detail; minutes = 2; patch_version = $version; ran = $ran; chromium_revision = $revision; items = @(@{ test = "$check-$detail.html"; status = $(if ($ok) { 'passed' } else { 'failed' }) }) }
  if ($platform) { $r.gates[$check].platform = $platform; $m.gates[$check].platform = $platform }
  if ($check -eq 'works') { $m.chromium_revision = $revision; if ($ok) { $m.verified = $ran; $m.tests = @{ passed = 5; total = 5 } } }
  Save "$p/patch.json" $m; Save "$p/results.json" $r
}
function Edit($repo, $file, [scriptblock]$change) { $x = Read "$repo/one/patch/$file.json"; . $change; Save "$repo/one/patch/$file.json" $x }
function Publish-There { git -C $there add -A; git -C $there commit -q -m there; git -C $there push -q origin HEAD:main }
function Sync([string]$what, [string[]]$names = 'one') {
  git -C $here add -A; git -C $here diff --cached --quiet; if ($LASTEXITCODE) { git -C $here commit -q -m here }
  $script:said = ''; try { $script:said = (& "$inc/daily/sync-repo.ps1" -Repo $here -Proposal $names -ChromiumDates $dates *>&1) -join "`n" } catch { $script:said = "STOPPED: $_" }
  git -C $there fetch -q; git -C $there reset -q --hard origin/main
  $script:m = Read "$there/one/patch/patch.json"; $script:r = Read "$there/one/patch/results.json"
  Check "${what}: nothing left behind" "$(git -C $here status --porcelain)|$(git -C $here status | Select-String rebas)|$(git -C $there grep -l -e '^<<<<<<<' -e '^>>>>>>>')" '||'
}
function Said($check) { "$($r.gates[$check].detail) $($r.gates[$check].ok)/$($m.gates[$check].detail) $($m.gates[$check].ok)" }

Reset-Both
Set-Result $there works $true '2026-03-02T00:00:00Z' there; Set-Result $there memory $false '2026-03-02T00:00:00Z' there; Publish-There
Set-Result $here works $true '2026-03-01T12:00:00Z' here; Set-Result $here memory $true '2026-03-01T12:00:00Z' here
Set-Result $here regressions $false '2026-03-01T12:00:00Z' here; Sync 'both tested'
Check 'both tested: the newer run counts' (Said works) 'there True/there True'
Check 'both tested: a newer failure stays' (Said memory) 'there False/there False'
Check 'both tested: a check that only one ran stays' (Said regressions) 'here False/here False'
Check 'both tested: an untouched check stays' (Said performance) 'start True/start True'
Check 'both tested: the run''s facts' "$($m.verified.ToString('yyyy-MM-dd')) $($m.tests.passed)" '2026-03-02 5'
Check 'both tested: the pages show it' "$([bool](Select-String -Path "$there/one/patch/RESULTS.md" -Pattern 'memory-there' -SimpleMatch)) $([bool](Select-String -Path "$there/one/patch/RESULTS.md" -Pattern 'regressions-here' -SimpleMatch)) $([bool](Select-String -Path "$there/one/patch/RESULTS.md" -Pattern 'memory-here' -SimpleMatch))" 'True True False'

Reset-Both
Set-Result $there memory $true '2026-03-09T00:00:00Z' there; Publish-There
Set-Result $here memory $false '2026-03-02T00:00:00Z' here $v.first $new; Sync 'newer Chromium'
Check 'a run on a newer Chromium counts, also when it was earlier' (Said memory) 'here False/here False'

Reset-Both
Set-Result $there memory $false '2026-03-02T00:00:00Z' there; Publish-There
Set-Result $here memory $null '2026-03-03T00:00:00Z' here; Sync 'pending'
Check 'a check that couldn''t run replaces nothing' (Said memory) 'there False/there False'

Reset-Both
Set-Result $there memory $false '2026-03-01T00:00:00Z' there; Publish-There
Set-Result $here memory $true '2026-03-01T00:00:00Z' here; Sync 'same run'
Check 'the same run judged twice: not passed counts' (Said memory) 'there False/there False'

# The same failed run, whose unsteady tests two computers repeated.
function Set-Judged($repo, $ok, $x, $y, $judged) {
  foreach ($file in 'patch', 'results') {
    $p = "$repo/one/patch/$file.json"; $j = Read $p; $j.gates.memory.ok = $ok
    if ($file -eq 'results') { $g = $j.gates.memory; $g.summary = '2 tests ran.'; $g.ran = '2026-03-02T00:00:00Z'; if ($judged) { $g.judged = $judged }; $g.items = @(@{ test = 'x'; status = $x; reason = "$x $(if ($x -ne 'failed') { $judged })" }, @{ test = 'y'; status = $y; reason = "$y $(if ($y -ne 'failed') { $judged })" }) }
    Save $p $j
  }
}
function Judged { "$((@($r.gates.memory.items) | ForEach-Object { "$($_.test)=$($_.status)" }) -join ', ') $($r.gates.memory.ok) $($m.gates.memory.ok) $($r.gates.memory.detail -ceq $m.gates.memory.detail)" }
foreach ($known in $true, $false) {   # whether the run was published before
  foreach ($c in @('less steady', 'flaky in Chromium', 'flaky in Chromium', 'unsteady', 'x=less steady, y=flaky in Chromium False False True'),
      @('flaky in Chromium', 'unsteady', 'unsteady', 'flaky in Chromium', 'x=flaky in Chromium, y=flaky in Chromium True True True'),
      @('known failure', 'less steady', 'less steady', 'known failure', 'x=less steady, y=less steady False False True')) {
    Reset-Both; $first = $start
    if ($known) { Set-Judged $there $false 'unsteady' 'unsteady'; Publish-There; $start = git -C $there rev-parse HEAD; Reset-Both }
    Set-Judged $there $false $c[2] $c[3] '2026-03-02T05:00:00Z'; Publish-There; Set-Judged $here $false $c[0] $c[1] '2026-03-02T06:00:00Z'; Sync 'repeated twice'; $start = $first
    Check "one run repeated on two computers: $($c[0]), $($c[1]) / $($c[2]), $($c[3])" (Judged) $c[4]
  }
}
Reset-Both; $first = $start; Set-Judged $there $false failed failed; Publish-There; $start = git -C $there rev-parse HEAD; Reset-Both
Set-Judged $there $false 'known failure' failed '2026-03-02T05:00:00Z'; Publish-There; Set-Judged $here $false failed 'known failure' '2026-03-02T06:00:00Z'; Sync 'repeated apart'; $start = $first
Check 'each repeated another test: both settled' (Judged) 'x=known failure, y=known failure True True True'

# Windows and Linux.
function Systems($check = 'memory') { $g = $r.gates[$check]; "$($g.detail) $($g.ok)/$($m.gates[$check].ok) $($g.platform) failed: $($g.failed_on.Keys) passed: $($g.passed_on.Keys)" }
foreach ($turn in $false, $true) {
  $one, $two = $(if ($turn) { $there, $here } else { $here, $there })
  $set = { param($repo, $ok, $at, $what, $on) Set-Result $repo memory $ok "2026-03-0${at}T00:00:00Z" $what $v.first $old one $on }
  Reset-Both; & $set $one $false 2 win windows; & $set $two $true 3 lin linux; Publish-There; Sync 'two systems'
  Check "a failure on Windows stays when Linux passes later ($turn)" (Systems) 'win False/False windows failed:  passed: linux'
  Reset-Both; & $set $one $true 3 win windows; & $set $two $false 2 lin linux; Publish-There; Sync 'two systems'
  Check "and the other way around ($turn)" (Systems) 'lin False/False linux failed:  passed: windows'
  Reset-Both; & $set $one $false 2 win windows; & $set $two $false 3 lin linux; Publish-There; Sync 'two systems'
  Check "both failed: the later one shows, and both count ($turn)" (Systems) 'lin False/False linux failed: windows passed: '
  Reset-Both; & $set $one $false 2 lin linux; & $set $two $true 3 lin2 linux; Publish-There; Sync 'one system'
  Check "a pass on the same system replaces it ($turn)" (Systems) 'lin2 True/True linux failed:  passed: '
}
# From then on, with results saved where nobody else published.
Reset-Both; $w = "$here/one/patch"
function Run($ok, $at, $on, $version = $v.first) { & "$inc/daily/save-results.ps1" -PatchDir $w -Revision $old -Ran "2026-03-${at}T00:00:00Z" -Gates @{ memory = @{ ok = $ok; detail = "$on $at"; minutes = 1; platform = $on; patch_version = $version; items = @() } }
  $script:r = Read "$w/results.json"; $script:m = Read "$w/patch.json" }
Run $false '10' windows; Run $false '11' linux; Run $true '12' linux
Check 'passed on Linux, still failing on Windows' (Systems) 'linux 11 False/False linux failed: windows passed: linux'
& "$inc/daily/fill-readme.ps1" -PatchDir $w -Proposal one -Family CSS | Out-Null
Check 'the page says so' ([bool](Select-String -Path "$w/RESULTS.md" -Pattern 'Passed on Linux. Still counts until it passes on Windows.' -SimpleMatch)) $true
Run $null '13' windows; Check 'couldn''t run on Windows: nothing changes' (Systems) 'linux 11 False/False linux failed: windows passed: linux'
Run $true '14' windows; Check 'passed on Windows too: settled' (Systems) 'windows 14 True/True windows failed:  passed: linux'
Run $false '15' linux $v.second; Run $true '16' windows $v.third; Check 'another version of the patch starts anew' (Systems) 'windows 16 True/True windows failed:  passed: '

Reset-Both
Edit $there results { $x.gates.memory.Remove('patch_version'); $x.gates.memory.ok = $false }; Edit $there patch { $x.gates.memory.ok = $false; $x.gaps = 'there' }; Publish-There
Set-Result $here memory $null '2026-03-05T00:00:00Z' here; Sync 'no version'
Check 'a check that couldn''t run never replaces a failure without a version' "$($r.gates.memory.ok) $($m.gates.memory.ok)" 'False False'

# A new version failed on Windows, and passed and was published on Linux.
Reset-Both
Edit $here results { $x.attempt = [ordered]@{ ran = '2026-03-03T00:00:00Z'; chromium_revision = $old; gates = [ordered]@{ works = [ordered]@{ ok = $false; detail = 'win'; patch_version = $v.second; platform = 'windows'; ran = '2026-03-03T00:00:00Z'; chromium_revision = $old; items = @() } } } }
[IO.File]::WriteAllText("$there/one/patch/one.patch", (Patch second)); Set-Result $there works $true '2026-03-04T00:00:00Z' lin $v.second $old one linux; Publish-There; Sync 'failed version published'
Check 'a new version that failed on Windows and is published from Linux shows the failure' "$(Systems works) $($null -eq $r.attempt) $($null -eq $m.verified)" 'win False/False windows failed:  passed: linux True True'

Reset-Both
Set-Result $there works $true '2026-03-09T00:00:00Z' there; Set-Result $there memory $true '2026-03-09T00:00:00Z' there; Publish-There
Set-Result $here works $true '2026-03-02T00:00:00Z' here; git -C $here commit -q -a -m first; Set-Result $here memory $false '2026-03-02T00:00:00Z' here; Sync 'several commits'
Check 'several commits, all older: the newer results stay' "$(Said works) $(Said memory)" 'there True/there True there True/there True'

Reset-Both
[IO.File]::WriteAllText("$there/one/patch/one.patch", (Patch second)); Set-Result $there works $true '2026-03-02T00:00:00Z' there $v.second
Edit $there patch { $x.written = '2026-03-02T00:00:00Z'; $x.summary = 'new'; $x.regression_tests = @('a', 'b', 'c') }; Publish-There
Set-Result $here works $true '2026-03-05T00:00:00Z' here; Set-Result $here memory $true '2026-03-05T00:00:00Z' here; Edit $here patch { $x.regression_tests = @('a', 'b', 'd') }; Sync 'other version'
Check 'results for the old version are left out' "$(Said works) $(Said memory) $($m.verified.ToString('yyyy-MM-dd'))" 'there True/there True start True/start True 2026-03-02'
Check 'the new version''s text and every regression test stay' "$($m.summary) $($m.regression_tests | Sort-Object)" 'new a b c d'
Check 'and its patch' (Get-PatchVersion "$there/one/patch/one.patch") $v.second

Reset-Both
Set-Result $there memory $true '2026-03-05T00:00:00Z' there; Publish-There
[IO.File]::WriteAllText("$here/one/patch/one.patch", (Patch second)); Set-Result $here works $true '2026-03-02T00:00:00Z' here $v.second; Sync 'new version here'
Check 'a new version here: its results count, the old one''s don''t' "$(Said works) $(Said memory) $((Get-PatchVersion "$there/one/patch/one.patch") -eq $v.second)" 'here True/here True start True/start True True'

Reset-Both
[IO.File]::WriteAllText("$there/one/patch/one.patch", (Patch second)); Publish-There; $before = git -C $there rev-parse HEAD
[IO.File]::WriteAllText("$here/one/patch/one.patch", (Patch third)); Set-Result $here works $true '2026-03-02T00:00:00Z' here $v.third; Sync 'two new versions'
Check 'two new versions: a person decides, and nothing is pushed' "$($said -match '^STOPPED.*both sides changed the patch') $((git -C $there rev-parse HEAD) -eq $before) $(git -C $here log -1 --format=%s)" 'True True here'

Reset-Both
[IO.File]::WriteAllText("$there/one/patch/one.patch", (Patch first y)); Set-Result $there works $true '2026-03-02T00:00:00Z' there; Publish-There
[IO.File]::WriteAllText("$here/one/patch/one.patch", (Patch first z)); Set-Result $here works $true '2026-03-03T00:00:00Z' here; Sync 'exported twice'
Check 'the same version exported twice: the one that was tested' "$(Said works) $(Get-Content "$there/one/patch/one.patch" -TotalCount 1)" 'here True/here True From z'

Reset-Both
$failed = { param($ran, $detail, $check) [ordered]@{ ran = $ran; chromium_revision = $old; gates = [ordered]@{ $check = [ordered]@{ ok = $false; detail = $detail; patch_version = $v.second; ran = $ran; chromium_revision = $old; items = @() } } } }
Edit $there results { $x.attempt = & $failed '2026-03-03T00:00:00Z' there works }; Publish-There
Edit $here results { $x.attempt = & $failed '2026-03-02T00:00:00Z' here memory }; Sync 'two failed runs'
Check 'two failed runs: the newer one, with the other one''s checks' "$($r.attempt.gates.works.detail) $($r.attempt.gates.memory.detail) $($r.attempt.ran.ToString('yyyy-MM-dd'))" 'there here 2026-03-03'
$start2 = $start; $start = git -C $there rev-parse HEAD
Edit $there results { $x.Remove('attempt') }; Set-Result $there works $true '2026-03-04T00:00:00Z' there; Publish-There
git -C $here fetch -q; git -C $here reset -q --hard $start
Edit $here results { $x.attempt = & $failed '2026-03-05T00:00:00Z' later works }; Sync 'failed later'
Check 'a failed run that''s newer than the published one stays' "$($r.attempt.gates.works.detail) $(Said works)" 'later there True/there True'
Reset-Both
Edit $there results { $x.Remove('attempt') }; Set-Result $there works $true '2026-03-09T00:00:00Z' there; Publish-There
Edit $here results { $x.attempt = & $failed '2026-03-05T00:00:00Z' earlier works }; Sync 'failed earlier'
Check 'a failed run that''s older than it goes' "$($null -eq $r.attempt) $(Said works)" 'True there True/there True'
$start = $start2

Reset-Both
Edit $there patch { $x.kinds = 'there' }; Publish-There; $before = git -C $there rev-parse HEAD
Edit $here patch { $x.kinds = 'here' }; Sync 'unknown value'
Check 'a value that nothing decides stops it' "$($said -match '^STOPPED.*both sides changed kinds') $((git -C $there rev-parse HEAD) -eq $before)" 'True True'

Reset-Both
Set-Content "$there/one/README.md" "# one`nthere"; Publish-There; $before = git -C $there rev-parse HEAD
Set-Content "$here/one/README.md" "# one`nhere"; Sync 'other file'
Check 'a conflict in a page that someone wrote stops it' "$($said -match '^STOPPED.*conflicts in one/README.md') $((git -C $there rev-parse HEAD) -eq $before)" 'True True'

Reset-Both
Set-Result $there memory $true '2026-03-02T00:00:00Z' there; Set-Content "$there/README.md" "# Repo, edited`n`n| Proposal | What it adds | Details |`n| --- | --- | --- |`n| [one](one/) | One | [Spec](one/spec/) |`n| [two](two/) | Two | [Spec](two/spec/) |"; Publish-There
Set-Result $here memory $false '2026-03-03T00:00:00Z' two $v.first $old two; Set-Content "$here/README.md" "# Repo, other`n`n| Proposal | What it adds | Details |"
Sync 'other patch' two
Check 'another patch: both stay, and the written page is GitHub''s' "$(Said memory) $((Read "$there/two/patch/results.json").gates.memory.detail) $(Get-Content "$there/README.md" -TotalCount 1)" 'there True/there True two # Repo, edited'

Reset-Both
Set-Result $here works $true '2026-03-02T00:00:00Z' here
git -C $here commit -q -a -m here; Set-Content "$here/two/README.md" 'not committed'
& "$inc/daily/sync-repo.ps1" -Repo $here -Proposal one -ChromiumDates $dates | Out-Null
Check 'someone''s other changes stay, uncommitted' "$(git -C $here status --porcelain) $(git -C $here rev-list --count '@{u}..HEAD')" ' M two/README.md 0'; git -C $here checkout -q -- .

Reset-Both
Set-Result $there memory $true '2026-03-02T00:00:00Z' there; Publish-There
Set-Result $here memory $false '2026-03-03T00:00:00Z' here; git -C $here commit -q -a -m here; $tip = git -C $here rev-parse HEAD
git -C $there rm -q -r one/spec; git -C $there commit -q -m 'no spec'; git -C $there push -q origin HEAD:main; Sync 'a page can''t be made'
Check 'when a page can''t be made, this computer''s commits are as before' "$($said -match '^STOPPED.*no spec') $((git -C $here rev-parse HEAD) -eq $tip)" 'True True'

# Someone pushes between the fetch and the push: the first push is refused, and it starts again.
Reset-Both
Set-Result $there memory $false '2026-03-04T00:00:00Z' there; git -C $there commit -q -a -m there
$hooks = (git -C $here rev-parse --path-format=absolute --git-path hooks); New-Item -ItemType Directory -Force $hooks | Out-Null
[IO.File]::WriteAllText("$hooks/pre-push", "#!/bin/sh`nunset GIT_DIR GIT_WORK_TREE`n[ -e '$("$d/once".Replace('\', '/'))' ] || { touch '$("$d/once".Replace('\', '/'))'; git -C '$($there.Replace('\', '/'))' push -q origin HEAD:main; }`n"); if (-not $IsWindows) { chmod +x "$hooks/pre-push" }
Set-Result $here memory $true '2026-03-03T00:00:00Z' here; Set-Result $here works $true '2026-03-03T00:00:00Z' here; Sync 'refused push'
Check 'a refused push starts again and puts both together' "$($said -match 'refused') $(Said memory) $(Said works)" 'True there False/there False here True/here True'

if ($bad) { "$bad failed; files in $d"; exit 1 }
Remove-Item $d -Recurse -Force; 'All passed'
