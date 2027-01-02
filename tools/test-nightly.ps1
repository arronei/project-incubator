# Tests daily/nightly.ps1 and daily/run-full3.ps1 on Linux, on toy repos with stand-ins for Chromium's build tool and for
# fast-pass.ps1 (tools/test-flaky.ps1 tests that one). Needs git and python3; no Chromium and no network. It takes a minute.
# Not beside another test here: the nightly run waits while one is going, and so would this.
# -Send       only the part for a computer that sends its results instead of publishing them; without it, everything else.
param([switch]$Send)
$ErrorActionPreference = 'Stop'
# On Windows the stand-ins wouldn't be found, and the real tools would run in their place.
if ($IsWindows) { throw 'This test runs on Linux only' }
$here = Split-Path $PSScriptRoot
$d = Join-Path ([IO.Path]::GetTempPath()) "test-nightly-$([guid]::NewGuid())"; New-Item -ItemType Directory "$d/bin", "$d/.tmp", "$d/pub", "$d/chromium" | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"; $env:INCUBATOR_ROOT = $d; $env:INCUBATOR_WAIT = '0'; $env:PATH = "$d/bin:$env:PATH"
$env:INCUBATOR_HOME = $null; $inc = "$d/wpi"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main; git config --global advice.detachedHead false
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }
function Text($file, $text) { New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null; [IO.File]::WriteAllText($file, $text.Replace("`r", '')) }
function Tool($name, $text) { Text "$d/bin/$name" $text; chmod +x "$d/bin/$name" }

# The build: a changed file with BAD in it doesn't compile; a header with LATE in it only breaks the full build. asan-broken breaks that one.
Tool autoninja @'
#!/usr/bin/env python3
import os, sys
d = os.environ['INCUBATOR_ROOT']; out = sys.argv[2]
files = [a[4:-2] + '.cc' for a in sys.argv if a.startswith('obj/')]
plain = 'content_shell' in sys.argv
open(d + '/builds.txt', 'a').write(('quick' if files else 'plain' if plain else os.path.basename(out)) + '\n')
if plain and os.path.exists(d + '/plain-hangs'): import time; time.sleep(986)
if plain and os.path.exists(d + '/plain-broken'): print('error'); sys.exit(1)
if 'Asan' in out:   # what it's made from, written over the old file as a linker does
    open(out + '/content_shell', 'w').write(open('one.cc').read() + open('ui/mouse.cc').read())
    os.makedirs(out + '/locales', exist_ok=True); open(out + '/locales/en.pak', 'w').write('en' if plain else 'EN'); open(out + '/locales/de.pak', 'w').write('de')
    if not plain: open(out + '/image_diff', 'w').write('diff')
if os.path.exists(d + '/kill'): os.remove(d + '/kill'); import subprocess; subprocess.run(['pkill', '-9', '-f', d + '/wpi/daily/'])
bad = False
for f in files:
    o = f'{out}/obj/{f[:-3]}.o'; os.makedirs(os.path.dirname(o), exist_ok=True); open(o, 'w').close()
    for n, line in enumerate(open(f), 1):
        if 'BAD' in line: print(f'../../{f}({n},3): error: bad code'); bad = True
if not files and 'LATE' in open('late.h').read(): print('../../late.h(1,3): error: late'); bad = True
if 'Asan' in out and os.path.exists(d + '/asan-broken'): print('error'); bad = True
sys.exit(bad)
'@
# gn names each file's object.
Tool gn @'
#!/usr/bin/env python3
import sys
if 'runtime_deps' in sys.argv: print('./content_shell\nlocales/en.pak\ngen/x.js\n../../one.cc'); sys.exit()
for a in sys.argv[3:]: print('obj/' + a[2:-3] + '.o')
'@
Tool gclient "#!/bin/sh`necho gclient >> '$d/builds.txt'`n"

# Chromium, with a server it's fetched from.
$c = "$d/chromium/src"; $names = 'third_party/blink/renderer/platform/runtime_enabled_features.json5'
git init -q $c; New-Item -ItemType Directory "$c/out/Default", "$c/out/Asan" | Out-Null
Text "$c/$names" "{`n  name: `"HTMLAdditions`",`n},`n"; Text "$c/third_party/blink/web_tests/VirtualTestSuites" "[]`n"; Text "$c/third_party/blink/tools/blinkpy/web_tests/models/test_failures.py" "x`n"; Text "$c/ui/mouse.cc" "a`nb`n"; Text "$c/.gitignore" "out/`n"
Text "$c/style.cc" "int size;`nint a;`nint b;`nint c;`nint end;`n"; Text "$c/late.h" "x`n1`n2`n3`n4`n5`n6`ny`n"; foreach ($n in 'one', 'two', 'three', 'four', 'five') { Text "$c/$n.cc" "base`n" }
git -C $c add -A; git -C $c commit -q -m base; $base = git -C $c rev-parse HEAD
git clone -q --bare $c "$d/chromium.git"; git -C $c remote add origin "$d/chromium.git"; git -C $c checkout -q --detach
git clone -q "$d/chromium.git" "$d/upstream"
function New-Chromium { Text "$d/upstream/news.txt" "$([guid]::NewGuid())`n"; git -C "$d/upstream" add -A; git -C "$d/upstream" commit -q -m news; git -C "$d/upstream" push -q }
git clone -q "$d/chromium.git" "$d/scratch"
function Patch($n, [scriptblock]$change) {
  git -C "$d/scratch" checkout -q --detach $base; Push-Location "$d/scratch"; & $change; Pop-Location
  git -C "$d/scratch" add -A; git -C "$d/scratch" commit -q -m $n; $text = (git -C "$d/scratch" format-patch -1 --stdout) -join "`n"; "$text`n"
}
function Code($n, $code) { Patch $n { Set-Content "$n.cc" $code } }

# The proposal repos, their next-build branches, and this repository with a stand-in for the test pass.
$families = 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions'
$home1 = @{ one = $families[0]; two = $families[0]; three = $families[1]; four = $families[2] }
foreach ($r in $families) {
  git init -q --bare "$d/$r.git"; git clone -q "$d/$r.git" "$d/pub/$r" 2>$null
  foreach ($n in $home1.Keys | Where-Object { $home1[$_] -eq $r }) { Text "$d/pub/$r/$n/patch/$n.patch" (Code $n 'v1'); Text "$d/pub/$r/$n/patch/patch.json" '{ "regression_tests": ["old"], "written": "2026-12-01" }'; Text "$d/pub/$r/$n/tests/t.html" t }
  git -C "$d/pub/$r" add -A; git -C "$d/pub/$r" commit -q -m start; git -C "$d/pub/$r" push -q origin HEAD:main HEAD:next-build 2>$null
  git clone -q "$d/$r.git" "$d/person-$r"; git clone -q -b next-build "$d/$r.git" "$d/.tmp/nb-$r"
}
# Someone pushes a version of a patch to main or next-build.
function Push-Patch($n, $text, $branch = 'main', $repo = $home1[$n]) {
  $p = "$d/person-$repo"; git -C $p fetch -q; git -C $p checkout -q -B $branch "origin/$branch"
  Text "$p/$n/patch/$n.patch" $text; if (-not (Test-Path "$p/$n/patch/patch.json")) { Text "$p/$n/patch/patch.json" '{ "written": "2026-12-02" }' }
  git -C $p add -A; git -C $p commit -q -m "$n"; git -C $p push -q origin $branch
}
New-Item -ItemType Directory $inc | Out-Null
foreach ($f in 'daily', 'tools', 'config') { Copy-Item -Recurse "$here/$f" $inc }
Remove-Item -Recurse "$inc/config/chromium-fixes"; Text "$inc/config/order.txt" "one`ntwo`nthree`nfour`nfive`n"; Text "$inc/config/separate-builds.txt" ''
Text "$inc/config/local-tree/no-cursor-warp.diff" "diff --git a/ui/mouse.cc b/ui/mouse.cc`n--- a/ui/mouse.cc`n+++ b/ui/mouse.cc`n@@ -1,2 +1,2 @@`n a`n-b`n+c`n"
foreach ($day1 in 31, 29) { Text "$inc/data/attempts/$([datetime]::UtcNow.AddDays(-$day1).ToString('yyyy-MM-dd'))/x.jsonl" "$day1`n" }; Text "$inc/data/attempts/notes/x.txt" "kept`n"
Text "$inc/daily/run.ps1" 'param([switch]$DetectOnly, [switch]$NoClaude)'
Text "$inc/status.json" (@{ updated = 'x'; proposals = @(); attention = @(); chromium = @{ revision = $base }; stack = @{ state = 'ok' }
  build = @{ state = 'ok'; finished = [datetime]::UtcNow.AddDays(-1).ToString('o'); minutes = 60; note = '' } } | ConvertTo-Json -Depth 5)
# Saves each check's result as fast-pass.ps1 does. <name>.fails: that patch's batch ends with an error, as many times as the file says.
Text "$inc/daily/fast-pass.ps1" @'
param([string]$Names, [string]$OutRoot, [string]$Total, [int]$Offset, [switch]$OwnOnly, [switch]$NoAsan)
$d = $env:INCUBATOR_ROOT; . "$PSScriptRoot/run-state.ps1"
Add-Content "$d/runs.txt" "$env:INCUBATOR_RUN"; Add-Content "$d/tests.txt" "$Names$(if ($OwnOnly) { ' own' })$(if ($NoAsan) { ' no-asan' }) $Offset/$Total next=$env:INCUBATOR_NEXT"
if (Test-Path "$d/power-cut") { Remove-Item "$d/power-cut"; pkill -9 -f "$d/wpi/daily/" }
if (Test-Path "$d/slow") { Start-Sleep 12 }
$stack = Get-Content $env:INCUBATOR_STACK -Raw | ConvertFrom-Json -AsHashtable
if ($env:INCUBATOR_SEND) { . "$PSScriptRoot/flaky.ps1"; . "$PSScriptRoot/send.ps1"; $OutputSince = Get-Date }
foreach ($n in $Names -split ',') {
  if (Test-Path "$d/$n.fails") { $left = [int](Get-Content "$d/$n.fails") - 1; if ($left) { Set-Content "$d/$n.fails" $left } else { Remove-Item "$d/$n.fails" }; exit 1 }
  $dir = (Get-ChildItem "$d/pub/*/$n/patch" -Directory | Select-Object -First 1).FullName; if (-not $dir) { continue }
  if ($env:INCUBATOR_SEND) {
    $g = [ordered]@{ works = @{ ok = $true; detail = 'd'; passed = 1; total = 1; items = @() } }
    foreach ($k in 'memory', 'regressions') { if (-not $OwnOnly) { $g[$k] = @{ ok = $true; detail = 'd'; items = @() } } }
    New-Item -ItemType Directory -Force $OutRoot | Out-Null; Save-State "$OutRoot/$n.json" $g
    $next = Get-ChildItem "$d/.tmp/nb-*/$n/patch/$n.patch"
    Send-Tested ([pscustomobject]@{ name = $n; repo = (Split-Path (Split-Path $dir)); family = (Split-Path (Split-Path (Split-Path $dir)) -Leaf) -replace '-Additions$'; dir = $dir; meta = @{ flag = 'F' }; cand = $(if ($n -in ($env:INCUBATOR_NEXT -split ',')) { $next.FullName }); version = $stack[$n].built; tested = $null }) $g $env:INCUBATOR_BASE ([datetime]::UtcNow.ToString('o'))
    continue
  }
  if (Test-Path "$d/$n.unsteady") { New-Item -ItemType Directory -Force $OutRoot | Out-Null; Set-Content "$OutRoot/$n.json" '{ "memory": { "items": [{ "test": "a", "status": "unsteady", "actual": "TIMEOUT PASS" }] } }' }
  $r = Read-State "$dir/results.json"; if (-not $r.gates) { $r.gates = @{} }
  $kinds = @('works'; if (-not $OwnOnly) { 'regressions'; if (-not $NoAsan) { 'memory' } })
  foreach ($k in $kinds) { $r.gates[$k] = @{ ok = $true; patch_version = $stack[$n].built; chromium_revision = $env:INCUBATOR_BASE } }
  if ($n -in ($env:INCUBATOR_NEXT -split ',')) { Copy-Item (Get-ChildItem "$d/.tmp/nb-*/$n/patch/$n.patch")[0] "$dir/$n.patch" }
  Save-State "$dir/results.json" $r
  git -C $dir add -A .; git -C $dir commit -q -m "tests $n"; git -C $dir push -q
}
exit 0
'@
Text "$inc/.gitignore" "*.local.*`n"
git init -q --bare "$d/inc.git"; git -C $inc init -q; git -C $inc add -A; git -C $inc commit -q -m start; git -C $inc remote add origin "$d/inc.git"; git -C $inc push -q -u origin main

$day = (Get-Date).Date
function Night([int]$n, [string]$time = '18:00', [string[]]$more = @()) {
  Remove-Item "$d/builds.txt", "$d/tests.txt" -ErrorAction SilentlyContinue
  $script:out = pwsh -NoProfile -File "$inc/daily/nightly.ps1" -At "$($day.AddDays($n).ToString('yyyy-MM-dd'))T$time" @more 2>&1 | Out-String
  $script:said = ($out.Trim() -split "`n")[-1] -replace '^\d{4}-\S+ '
  $script:builds = @(Get-Content "$d/builds.txt" -ErrorAction SilentlyContinue) -join ' '; $script:tests = @(Get-Content "$d/tests.txt" -ErrorAction SilentlyContinue) -join '; '
  $script:b = (git -C "$d/inc.git" show main:status.json | Out-String | ConvertFrom-Json).build
  $log = Get-ChildItem "$d/.tmp/full-*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1; $script:log = if ($log) { Get-Content $log -Raw }
  if ($out -match 'Exception|ParserError') { $script:bad++; "FAIL  an error in nightly.ps1: $out" }
}
function Read-Night { Get-Content "$d/.tmp/nightly.json" -Raw | ConvertFrom-Json }
# As if the last weekly run was that night: a run writes down the real time.
function Set-Full([int]$n) {
  $l = Get-Content "$d/.tmp/last-runs.json" -Raw | ConvertFrom-Json -AsHashtable
  $l.full.started = $day.AddDays($n).AddHours(19).ToUniversalTime().ToString('o'); $l | ConvertTo-Json -Depth 9 | Set-Content "$d/.tmp/last-runs.json"
}
if ($Send) { try {
  $res = "$d/results"; git init -q --bare "$res.git"; git clone -q "$res.git" $res 2>$null; git -C $res commit -q --allow-empty -m start; git -C $res push -q origin HEAD:main
  Text "$d/private.json" '{ "private": ["a-private-name"] }'; $env:INCUBATOR_PRIVATE = "$d/private.json"
  Text "$inc/tools/get-plain-shell.py" "import sys`nsys.exit('--own' in sys.argv)`n"
  Text "$inc/daily/repeat-flaky.ps1" "param(`$Chromium, `$Base, [datetime]`$Until, `$PlainTarget, `$PlainAsanTarget, [switch]`$ResultsOnly, `$ConfirmedList) `"`$(`$Until.ToString('HH:mm')) `$ResultsOnly `$ConfirmedList `$env:INCUBATOR_REPOS`" | Set-Content '$d/repeat.txt'; `$f = '$d/.tmp/sent/HTML-Additions/one/patch/results.json'; `$r = Get-Content `$f -Raw | ConvertFrom-Json -AsHashtable; `$r.attempt.gates.memory.detail = 'repeated'; `$r | ConvertTo-Json -Depth 9 | Set-Content `$f; Set-Content `$ConfirmedList '{}'`n"
  git -C $inc add -A; git -C $inc commit -q -m stand-ins; git -C $inc push -q
  $set = { Text "$inc/daily/nightly.local.json" (@{ send = 'results'; built_on = 'linux-2'; results = $res; repeat_unsteady = $true; repeat_minutes = 60; asan_jobs = 40 } + $args[0] | ConvertTo-Json) }
  $sent = { @(git -C "$res.git" ls-tree -r --name-only main $args[0]) }; $status = { (git -C "$res.git" show "main:$($args[0])status/linux-2.json") -join "`n" | ConvertFrom-Json }
  $heads = { @(foreach ($r in "$d/inc.git", "$d/HTML-Additions.git", "$d/CSS-Additions.git", "$d/JavaScript-Additions.git") { git -C $r rev-parse main }) -join ' ' }; $before = & $heads

  Text "$inc/daily/nightly.local.json" '{ "send": "x" }'; $said1 = pwsh -NoProfile -File "$inc/daily/nightly.ps1" -Plan 2>&1 | Out-String
  Check 'send: a wrong setting stops it' ($said1 -match '"send" is off, results or trial') True
  & $set @{}; Night 0
  $s = & $status ''
  Check 'send: first night, every check, nothing pushed to the other repos' "$($out -match 'Ended: finished')|$builds|$tests|$((& $heads) -eq $before)" 'True|gclient quick Default Asan|one,two,three,four 0/4 next=|True'
  Check 'send: the status' "$($s.night) $($s.outcome) $($s.build.state) $($s.build.revision -eq $base) $($s.chromium.revision -eq $base)" "$($day.ToString('yyyy-MM-dd')) finished ok True True"
  Check 'send: the results, and what the repeats changed' "$((& $sent results | ForEach-Object { $_ -replace '\d{8}T\d{6}Z', 'T' } | Sort-Object) -join ' ')" 'results/CSS/three/T-linux-2-works-memory-regressions.json results/HTML/one/T-linux-2-memory-repeated-T.json results/HTML/one/T-linux-2-works-memory-regressions.json results/HTML/two/T-linux-2-works-memory-regressions.json results/JavaScript/four/T-linux-2-works-memory-regressions.json'
  Check 'send: the repeats run on the copies, for an hour at most' (Get-Content "$d/repeat.txt") "$(if ((Get-Content "$d/repeat.txt") -match '^(19:0[01])') { $Matches[1] }) True $res/confirmed/linux-2.json $(@($families | ForEach-Object { "$d/.tmp/sent/$_" }) -join ';')"
  Check 'send: once a night' "$(Night 0 '18:30'; $said)" "Tonight's run: finished."
  Set-Full 0; Night 1; Check 'send: nothing changed, though the published results are still missing' "$builds|$((& $status '').build.state)|$((& $status '').night)" "|skipped|$($day.AddDays(1).ToString('yyyy-MM-dd'))"
  # Another Linux computer finds a failure after this one's checks: they run again, once. One on Windows, or an older one, changes nothing.
  $fail = { param($on, $minutes)
    $p = "$d/person-HTML-Additions"; git -C $p fetch -q; git -C $p checkout -q -B main origin/main
    $v = & { . "$inc/daily/flaky.ps1"; Get-PatchVersion "$p/one/patch/one.patch" }
    Text "$p/one/patch/results.json" (@{ gates = @{ memory = @{ ok = $false; platform = $on; patch_version = $v; chromium_revision = $base; ran = [datetime]::UtcNow.AddMinutes($minutes).ToString('o'); items = @() } } } | ConvertTo-Json -Depth 6)
    git -C $p add -A; git -C $p commit -q -m failed; git -C $p push -q origin main }
  foreach ($case in @('windows', 5, ''), @('linux', -60, ''), @('linux', 0, 'one 0/4 next=; two,three,four own 1/4 next='), @('', 0, '')) {
    if ($case[0]) { & $fail $case[0] $case[1] }; Remove-Item "$d/.tmp/nightly.json" -ErrorAction Ignore; Night 1
    Check "send: a failure from $($case[0] ? $case[0] : 'the same run, the next night'), $($case[1]) minutes" $tests $case[2]
  }
  Push-Patch two (Code two v2) next-build; $before = & $heads; Night 2
  Check 'send: a new version, and the others'' own tests' "$tests|$((& $heads) -eq $before)" 'two 0/4 next=two; one,three,four own 1/4 next=two|True'
  Set-Content "$d/one.fails" 9; Set-Content "$d/two.fails" 9; Set-Content "$d/three.fails" 9; Push-Patch one (Code one v3); $before = & $heads; Night 3
  Check 'send: failed once, tried again' "$((& $status '').outcome) $((Read-Night).outcome)" 'running failed'
  Remove-Item "$d/*.fails"; $script:now = [int]((Get-Date).Date - $day).TotalDays; Night $now (Get-Date).ToString('HH:mm')
  Check 'send: twice, and then the job that starts it can stop trying' "$((& $status '').outcome) $((& $status '').build.state)" 'failed failed'

  # A trial, on the Chromium that the health page names.
  New-Chromium; Remove-Item "$d/.tmp/nightly.json"; $count = @(& $sent results).Count
  & $set @{ chromium = 'published' }; $j = Get-Content "$inc/daily/nightly.local.json" -Raw | ConvertFrom-Json -AsHashtable; $j.send = 'trial'; Text "$inc/daily/nightly.local.json" ($j | ConvertTo-Json)
  Set-Full -9; Night 4; $s = & $status 'trial/'
  Check 'trial: every check again, on the published Chromium' "$builds|$tests|$($s.chromium.revision -eq $base) $($s.outcome)" 'quick Default Asan|one,two,three,four 0/4 next=two|True finished'
  Check 'trial: only in its folder' "$(@(& $sent results).Count - $count) $(@(& $sent trial/results).Count) $((& $status '').night -eq $s.night) $((& $heads) -eq $before)" '0 5 False True'
  $new = git -C "$d/chromium.git" rev-parse main; New-Chromium; $t = Get-Content "$inc/status.json" -Raw | ConvertFrom-Json -AsHashtable; $t.chromium.revision = $new; Text "$inc/status.json" ($t | ConvertTo-Json -Depth 9); git -C $inc commit -qam page; git -C $inc push -q
  Night 5; Check 'trial: a new one there is taken, not the newest' "$builds|$tests|$((& $status 'trial/').chromium.revision -eq $new)|$((git -C $c rev-parse main) -eq $new)" 'gclient plain quick Default Asan|one,two,three,four 0/4 next=two|True|True'
} finally {
  if ($script:bad) { $out; ($script:log -split "`n" | Select-Object -Last 40) -join "`n" }
  Remove-Item -Recurse -Force $d
}
  if ($script:bad) { "$($script:bad) failed."; exit 1 }
  'All passed.'; exit 0
}
try {
  Night 0 '17:30' '-Plan'
  Check 'plan: starts nothing' "$said|$(Test-Path "$d/.tmp/nightly.json")" "Not time yet; the next start is at 18:00.|False"
  Text "$inc/daily/nightly.local.json" '{ "paused": true }'; Night 0
  Check 'paused' "$said $tests" 'Paused in nightly.local.json. '
  Remove-Item "$inc/daily/nightly.local.json"

  Night 0
  Check 'first night: every check for all, no new Chromium' "$said|$builds|$tests" 'Ended: finished.|gclient quick Default Asan|one,two,three,four 0/4 next='
  Check 'the quick compile did compile' ($log -match 'All changed files compile') True
  Check 'the health page' "$($b.state) [$($b.problems)] $($null -ne $b.last) $($null -eq $b.started) $($b.revision -eq $base)" 'ok [] True True True'
  Check 'attempts older than 30 days are deleted' ((git -C $inc ls-tree -r --name-only '@{u}' data | ForEach-Object { git -C $inc show "@{u}:$_" }) -join ' ') '29 kept'
  Set-Full 0; Night 0 '18:30'
  Check 'once a night' "$said|$builds" "Tonight's run: finished.|"
  Night 1
  Check 'nothing changed: nothing built' "$said|$builds|$tests|$($b.state)|$($b.note)" 'Ended: finished.|||skipped|Nothing to build: no patch or test changed since the last run'

  # The unsteady tests after a run that finished, with stand-ins for the download and the repeats.
  Text "$inc/daily/nightly.local.json" '{ "repeat_unsteady": true }'
  Text "$inc/tools/get-plain-shell.py" "import os, sys`nprint(*sys.argv[1:], file=open('$d/plain.txt', 'a')); sys.exit('--own' in sys.argv and not os.path.exists('$d/own') or '--asan' in sys.argv and os.path.exists('$d/no-asan'))`n"
  Text "$inc/daily/repeat-flaky.ps1" "param(`$Chromium, `$Base, [datetime]`$Until, `$PlainTarget, `$PlainAsanTarget) `"`$(`$Until.ToString('s')) `$PlainTarget `$PlainAsanTarget`" | Set-Content '$d/repeat.txt'; `$env:TEMP + ' ' + `$env:VPYTHON_VIRTUALENV_ROOT | Set-Content '$d/repeat-env.txt'; if (Test-Path '$d/hang') { Set-Content `"`$Chromium/third_party/blink/web_tests/VirtualTestSuites`" ours; Set-Content `"`$Chromium/third_party/blink/tools/blinkpy/web_tests/models/test_failures.py`" ours; sleep 987 }; if (Test-Path '$d/no-repeat') { throw 'x' }`n"
  git -C $inc add -A; git -C $inc commit -q -m stand-ins; git -C $inc push -q; Night 1 '18:30'
  Check 'repeats: not without a run' "$said $(Test-Path "$d/repeat.txt")" "Tonight's run: finished. False"
  foreach ($case in @('', 'The repeats ended.', 'Plain PlainAsan'), @('no-asan', 'The repeats ended.', 'Plain '), @('own', 'The repeats ended.', 'Plain PlainAsanOwn'), @('no-repeat', 'The repeats stopped with an error', 'Plain PlainAsan')) {
    if ($case[0]) { Set-Content "$d/$($case[0])" 1 }
    Remove-Item "$d/.tmp/nightly.json"; Night 1
    Check "repeats: $($case[0] ? $case[0] : 'both plain builds')" "$($said -replace ': see .*')|$((Get-Content "$d/repeat.txt") -join '')|$((Read-Night).outcome)" "$($case[1])|$($day.AddDays(2).ToString('yyyy-MM-dd'))T08:00:00 $($case[2])|finished"
    if ($case[0]) { Remove-Item "$d/$($case[0])" }
  }
  Check 'repeats: fetched only when needed' "$(@(Get-Content "$d/plain.txt" | Where-Object { $_ -match "--base $base --keep --name Plain(Asan --asan)?`$" }).Count)" 7
  Check 'repeats: the same folders for temporary files as the run' (Get-Content "$d/repeat-env.txt") "$d/.tmp $d/.vpython-root"
  # A hung test run, and a run that went on the next day.
  Set-Content "$d/hang" 1; Text "$inc/daily/nightly.local.json" '{ "repeat_unsteady": true, "repeat_until": "18:30:20", "repeat_grace_minutes": 0 }'
  Remove-Item "$d/.tmp/nightly.json"; Night 1 '18:30'; Remove-Item "$d/hang"
  Check 'repeats: stopped when they hang, with what they started' "$said|$(@(Get-Process sleep -ErrorAction Ignore | Where-Object CommandLine -match 987).Count)|$(git -C $c status --porcelain -- third_party)|$((Read-Night).outcome)" 'The repeats were still going at 18:30, so they were stopped.|0||finished'
  Text "$inc/daily/nightly.local.json" '{ "repeat_unsteady": true }'; Remove-Item "$d/repeat.txt"
  foreach ($time in '07:00', '11:00') {
    Text "$d/.tmp/nightly.json" "{ `"night`": `"$($day.AddDays(1).ToString('yyyy-MM-dd'))`", `"started`": `"$($day.AddDays(1).AddHours(18).ToUniversalTime().ToString('o'))`", `"daily`": true, `"starts`": 1, `"failures`": 0, `"outcome`": `"running`" }"
    Night 2 $time
    Check "repeats: a run that went on until $time the next day" "$said|$(if (Test-Path "$d/repeat.txt") { Get-Content "$d/repeat.txt"; Remove-Item "$d/repeat.txt" })" $(
      if ($time -eq '07:00') { "The repeats ended.|$($day.AddDays(2).ToString('yyyy-MM-dd'))T08:00:00 Plain PlainAsan" } else { "No time left to repeat the unsteady tests: that ends at $($day.AddDays(2).ToString('yyyy-MM-dd')) 08:00.|" })
  }
  Text "$inc/config/flaky-confirmed.json" "{ `"entries`": [] }`n"; git -C $inc add config; git -C $inc commit -q -m 'Flaky tests: results of the repeat runs'; Remove-Item "$d/.tmp/nightly.json"; Night 1
  Check "repeats: their results that couldn't be pushed don't hold up the next run" "$((Read-Night).outcome) $(git -C $inc rev-list --count '@{u}..HEAD')" 'finished 0'
  Remove-Item "$inc/daily/nightly.local.json"

  Push-Patch two (Code two v2) next-build
  Night 2 '22:00'
  Check 'a new version on next-build is taken; the others run their own tests' "$builds|$tests" 'quick Default Asan|two 0/4 next=two; one,three,four own 1/4 next=two'
  git -C "$d/person-CSS-Additions" pull -q; Text "$d/person-CSS-Additions/three/tests/t.html" changed; $p = "$d/person-CSS-Additions"; git -C $p add -A; git -C $p commit -q -m tests; git -C $p push -q origin HEAD:main
  Night 3
  Check 'only a test changed: own tests, main has the published version now' "$tests" 'one,two,three,four own 0/4 next='

  # A broken new version: main's is built instead, and isn't tried again the next night.
  Push-Patch three (Code three BAD) next-build
  Night 4
  Check 'broken on next-build: the published one goes in' "$builds|$($b.state)|$($b.problems)" "quick|skipped|three: its new version doesn't compile, so the published one was built"
  Night 5
  Check 'the broken version isn''t built again, and the page still says so' "$builds|$($b.state)|$($b.problems)" "|skipped|three: its new version doesn't compile, so the published one was built"
  # A broken one on main: left out, the rest goes on.
  Push-Patch one (Code one BAD)
  Night 6
  Check 'broken on main: left out' "$builds|$tests|$(@($b.problems)[1])|$(@($b.problems).Count)" "quick quick Default Asan|two,three,four own 0/3 next=|one: left out, because it doesn't compile|2"
  $stack = (git -C "$d/inc.git" show main:status.json | Out-String | ConvertFrom-Json).stack
  Check 'the tile names it' "$($stack.state) $($stack.conflicts)" 'conflicts one'

  # A week later: new Chromium, every check, the broken ones get another chance.
  New-Chromium; Push-Patch one (Code one v3); Push-Patch three (Code three v3) next-build
  $pick = git -C "$d/chromium.git" rev-parse main; Text "$inc/config/weekly-chromium.txt" "# picked`n$pick`n"; git -C $inc add config; New-Chromium
  Copy-Item "$here/tools/get-plain-shell.py" "$inc/tools"; git -C $inc commit -qam "The real one again"; git -C $inc push -q
  Night 7 '17:00' '-Plan'; Check 'not before the time' "$said" "Tonight's run: finished."
  Night 7
  $rev = git -C $c rev-parse main
  Check 'weekly: the picked one, not the newest' "$($rev -eq $pick) $($rev -ne (git -C "$d/chromium.git" rev-parse main))" 'True True'
  Check 'weekly: new Chromium, every check' "$($rev -ne $base)|$builds|$tests|$($b.revision -eq $rev)|[$($b.problems)]" 'True|gclient plain quick Default Asan|one,two,three,four 0/4 next=three|True|[]'
  $own = "$c/out/PlainAsanOwn"; $words = { (Get-Content $args[0] -ErrorAction Ignore) -join ' ' }
  Check 'without patches: a copy of the plain build, with the mouse fix; out/Asan has the patches' "$(& $words "$own.built/content_shell")|$(& $words "$c/out/Asan/content_shell")|$(Test-Path "$own.built/gen")" 'base a c|v3 a c|False'
  $get = { python3 "$here/tools/get-plain-shell.py" --chromium $c --name PlainAsanOwn @args 2>&1 | Out-String }
  Check 'without patches: made once' "$((& $get --own --keep --base $rev) -match 'our own build')|$((& $get --own --keep --base $rev) -match 'already')" 'True|True'
  Check 'without patches: the folder has the rest of out/Asan' "$(& $words "$own/content_shell") $(& $words "$own/locales/en.pak") $(& $words "$own/locales/de.pak") $(& $words "$own/image_diff") $(Test-Path "$own.built")" 'base a c en de diff False'
  $said1 = & $get --own --keep --base $base
  Check 'without patches: none for this Chromium' "$($LASTEXITCODE -ne 0) $($said1 -match 'has no build of') $(& $words "$own/content_shell")" 'True True base a c'
  Set-Full 7; Night 8
  Check 'the night after: nothing new' "$builds|$($b.state)" '|skipped'

  # An error in Chromium's own line: only the patch that changed since the last good build is left out.
  Push-Patch two (Patch two { (Get-Content late.h) -replace 'y', 'two' | Set-Content late.h; Set-Content two.cc v4 }); Night 9
  Push-Patch four (Patch four { (Get-Content late.h) -replace 'x', 'LATE' | Set-Content late.h; Set-Content four.cc v4 }); Night 10
  Check 'breaks the full build: the patch that changed' "$(($b.problems) -join '; ')|$tests" "four: left out, because it breaks the build|one,two,three own 0/3 next="
  Push-Patch four (Code four v5)

  # The memory build fails: never tested on the old one, and those checks run the next night.
  Set-Content "$d/asan-broken" 1; Night 11
  Check 'no memory build: said, and not tested on an old one' "$builds|$tests|$($b.problems)" "quick Default Asan Asan|four no-asan 0/4 next=; one,two,three own no-asan 1/4 next=|The build for the memory checks failed, so they weren't run"
  Remove-Item "$d/asan-broken"; Night 12
  Check 'the memory check runs the next night' "$tests|[$($b.problems)]" 'four 0/4 next=; one,two,three own 1/4 next=|[]'

  # A patch that needs another one: built, but not tested without it, and tested again once it's back.
  function Needs($n, $what) { $p = "$d/person-$($home1[$n])"; git -C $p fetch -q; git -C $p checkout -q -B main origin/main; Text "$p/$n/patch/patch.json" (@{ regression_tests = @('old'); written = '2026-12-01'; depends_on = @($what) } | ConvertTo-Json); git -C $p commit -qam needs; git -C $p push -q origin main }
  Needs two one; Needs three two; Push-Patch one (Code one BAD); Push-Patch two (Code two v5); Night 12 '18:30' '-Now'
  Check 'without a patch they need: built, not tested, and said' "$(($b.problems) -join '; ')|$tests" "one: left out, because it doesn't compile; two: not tested, because it needs one, which isn't in this build; three: not tested, because it needs one, which isn't in this build|four own 0/1 next="
  Night 12 '19:00' '-Now'
  Check 'the next night: nothing to do for them alone' "$builds|$($b.state)" '|skipped'
  Push-Patch one (Code one v5); Night 12 '19:30' '-Now'
  Check 'with it: tested' "[$(($b.problems) -join '; ')]|$tests" '[]|one,two 0/4 next=; three,four own 2/4 next='
  Needs two @(); Needs three @()

  # A new Chromium that doesn't build without patches, or never ends: said, and the run goes on as before. Not tried again once a stack is built.
  foreach ($why in 'plain-broken', 'plain-hangs') {
    New-Chromium; Set-Content "$d/$why" 1; $env:INCUBATOR_PLAIN_MINUTES = $(if ($why -eq 'plain-hangs') { '0.1' }); Set-Full 0
    Night 12 '20:00' '-Now'; Remove-Item "$d/$why"; $env:INCUBATOR_PLAIN_MINUTES = $null
    Check "without patches: $why" "$said|$builds|$tests|$($b.state)|$($b.problems)|$(@(Get-Process sleep, python3 -ErrorAction Ignore | Where-Object CommandLine -match 'out/Asan content_shell').Count)" "Ended: finished.|gclient plain quick Default Asan|one,two,three,four 0/4 next=|ok|Chromium without patches couldn't be built for the memory checks, so Google's build of it is used|0"
  }
  Set-Full 0; Night 12 '20:30' '-Now'; Check 'without patches: not once a stack is built' "$builds" 'quick Default Asan'
  Set-Full 7

  # Batches that fail: a second try after the others, then the page says so.
  Set-Content "$d/one.fails" 1; Push-Patch one (Code one v6); Night 13
  Check 'a batch that failed gets a second try' "$tests|[$($b.problems)]" 'one 0/4 next=; two,three,four own 1/4 next=; one 0/4 next=|[]'
  $ids = @(Get-Content "$d/runs.txt" -Tail 4)   # fast-pass.ps1 knows by it that the second try is the same run, and the night before another
  Check 'and is told that it''s the same run' "$(@($ids[1..3] | Select-Object -Unique).Count) $($ids[0] -eq $ids[1]) $($ids[1] -match '^\d{4}-\S+Z [0-9a-f]{40}$')" '1 False True'
  Set-Content "$d/one.fails" 2; Push-Patch one (Code one v7); Night 14 '18:00' '-Plan'
  Check 'a week after the last new Chromium' $said 'Starting the weekly run, on a new Chromium.'
  Set-Full 14
  Night 14
  Check 'after two tries: said, and the rest counts' "$($b.state)|$($b.problems)" "ok|The checks didn't finish for one"

  # The computer stops during the tests, then during the build.
  Push-Patch one (Code one v8); Set-Content "$d/power-cut" 1; Night 15
  Check 'cut off' "$((Get-Content "$d/.tmp/nightly.json" -Raw | ConvertFrom-Json).outcome) $($b.state)" 'running running'
  # Its start is written with the real time, so 'now' has to be near it.
  $script:now = [int]((Get-Date).Date - $day).TotalDays; $time = (Get-Date).ToString('HH:mm')
  Night $now $time
  Check 'goes on with the tests, builds nothing' "$said|$builds|$tests|$($b.state)" 'Ended: finished.||one 0/4 next=; two,three,four own 1/4 next=|ok'
  Push-Patch one (Code one v9); Set-Content "$d/kill" 1; Night 16
  Night $now $time
  Check 'cut off while building: the build starts again' "$said|$builds|$tests" 'Ended: finished.|quick Default Asan|one 0/4 next=; two,three,four own 1/4 next='
  New-Chromium; Set-Content "$d/kill" 1; Set-Full 0; Night 16 '20:00' '-Now'; $first = $builds
  Night $now (Get-Date).ToString('HH:mm')
  Check 'without patches: cut off, then built by the next start' "$first|$said|$builds|$($b.problems)" 'gclient plain|Ended: finished.|plain quick Default Asan|'
  Set-Full 14

  # Two failures, then it waits for the next night.
  Set-Content "$c/one.cc" 'someone''s work'; Push-Patch one (Code one v10); Night 17
  Check 'someone''s changes in the checkout stop it' "$said|$($b.state)|$($b.note)" "Ended: failed.|failed|The Chromium checkout has uncommitted changes; the build didn't start"
  Night $now $time; Check 'a second try' $said 'Ended: failed.'
  Night 17 '19:00'; Check 'and no third' "$said|$builds" "Tonight's run: failed.|"
  Check 'nothing of theirs is lost' (Get-Content "$c/one.cc") "someone's work"; git -C $c checkout -q -- one.cc
  Night 18; Check 'the next night starts again' "$said|$($b.state)" 'Ended: finished.|ok'

  # GitHub can't be reached: not a try.
  Rename-Item "$d/CSS-Additions.git" away; Night 19; Rename-Item "$d/away" CSS-Additions.git
  Check 'no network: tries again later' "$said|$builds" "GitHub or Chromium's server can't be reached; trying again later.|"
  Night 19 '18:30'; Check 'and does' $said 'Ended: finished.'

  # Still going at 7 AM: the other batches wait for the evening, then that night's own run, then the repeats.
  Text "$inc/daily/nightly.local.json" '{ "repeat_unsteady": true, "pause_at": "07:00" }'
  Push-Patch one (Code one v11); Set-Content "$d/slow" 1; Set-Full 14; Remove-Item "$d/repeat.txt" -ErrorAction Ignore
  Night 20 '06:59:50' '-Now'; $s = Read-Night; $goes = $day.AddDays(20).AddHours(18)
  Check 'pause: after the batch that was going' "$said|$tests|$($s.outcome) $($s.failures)|$($b.state)|$($b.note)|$($log -match '=== paused: 3 of 4 patches are left \d')|$(Test-Path "$d/repeat.txt")" "Stopped for the day; the run goes on at 18:00.|one 0/4 next=|paused 0|paused|3 of 4 patches are still to be tested on Chromium $($b.note -replace '.*Chromium (\S+)\. .*', '$1'). It goes on at $($goes.ToUniversalTime().ToString('u'))|True|False"
  Night 20 '07:30'; Check 'pause: nothing in the daytime' "$said|$builds|$tests" 'Stopped for the day; the run goes on at 18:00.||'
  Night 20 '18:00'; Check 'pause: goes on in the evening, builds nothing' "$($out -match "Tonight's own run comes first")|$((Read-Night).outcome)|$builds|$tests|$($b.state) $($b.minutes -lt 5)" 'True|finished||two,three,four own 1/4 next=|ok True'
  Push-Patch one (Code one v12); Night 20 '18:30'
  Check 'pause: then that night''s own run and the repeats' "$said|$tests|$((Get-Content "$d/repeat.txt") -replace ' .*')" "The repeats ended.|one 0/4 next=; two,three,four own 1/4 next=|$($day.AddDays(21).ToString('yyyy-MM-dd'))T08:00:00"
  $cut = { Text "$d/.tmp/nightly.json" "{ `"night`": `"$($day.AddDays(19).ToString('yyyy-MM-dd'))`", `"started`": `"$($day.AddDays(19).AddHours($args[0]).ToUniversalTime().ToString('o'))`", `"daily`": true, `"starts`": 1, `"failures`": 0, `"outcome`": `"running`" }" }
  & $cut 18; Night 20 '08:00' '-Plan'; Check 'pause: -Plan changes nothing' "$said|$((Read-Night).outcome)" 'Stopped for the day; the run goes on at 18:00.|running'
  Night 20 '08:00'; Check 'pause: cut off, and it''s daytime' "$said|$((Read-Night).outcome)|$($b.state)" 'Stopped for the day; the run goes on at 18:00.|paused|paused'
  Night 20 '08:30' '-Now'; Check 'pause: -Now goes on at once' "$($out -match 'Going on with')|$((Read-Night).outcome)" 'True|finished'
  & $cut 32; Night 20 '09:00' '-Plan'; Check 'pause: a run started in the daytime goes on in the daytime' $said 'Going on with the run that didn''t finish.'
  & $cut 18; Night 20 '05:00' '-Plan'; Check 'pause: before that time it goes on' $said 'Going on with the run that didn''t finish.'
  Remove-Item "$d/slow", "$d/.tmp/nightly.json", "$inc/daily/nightly.local.json"; Set-Full 14

  # In the hours that someone uses the computer: a patch with a failure that this can cause gets every check again the next night, once.
  Text "$inc/daily/nightly.local.json" '{ "busy_hours": "00:00-24:00" }'.Replace('24:00', '23:59'); Push-Patch two (Code two v21); Set-Content "$d/two.unsteady" 1; Night 20
  Check 'busy: said on the page' "$tests|$($b.problems)" 'two 0/4 next=; one,three,four own 1/4 next=|two: a test failed or timed out while the computer was also in use, so all its checks run again the next night'
  Text "$inc/daily/nightly.local.json" '{ "busy_hours": "off" }'; Set-Full 15; Remove-Item "$d/two.unsteady"; Night 21
  Check 'busy: every check again the next night, though nothing changed' "$tests|[$($b.problems)]" 'two 0/4 next=; one,three,four own 1/4 next=|[]'
  Set-Full 16; Night 22; Check 'busy: once' "$tests|$($b.state)" '|skipped'
  # A new corrected Chromium test has to get into the build, also when no patch changed. Once, and a note about it changes nothing.
  $push = { git -C $inc add -A config/test-tree; git -C $inc commit -q -m fix; git -C $inc push -q origin main }
  Text "$inc/config/test-tree/new.diff" "diff --git a/third_party/blink/web_tests/new.html b/third_party/blink/web_tests/new.html`nnew file mode 100644`n--- /dev/null`n+++ b/third_party/blink/web_tests/new.html`n@@ -0,0 +1 @@`n+x`n"; & $push
  Set-Full 16; Night 22 '19:00' '-Now'; Check 'corrected test: built, though no patch changed' "$($b.state)|$($builds -match 'Default')|$(Test-Path "$c/third_party/blink/web_tests/new.html")" 'ok|True|True'
  Text "$inc/config/test-tree/README.md" x; & $push
  Set-Full 16; Night 22 '19:30' '-Now'; Check 'corrected test: once' "$builds|$($b.state)" '|skipped'
  . "$here/daily/run-state.ps1"; $busy = { Test-Busy ([datetime]$args[0]) ([datetime]$args[1]) '08:00-18:00' }
  Check 'busy: the hours' "$(& $busy '2026-03-01 06:00' '2026-03-01 07:59') $(& $busy '2026-03-01 07:00' '2026-03-01 08:30') $(& $busy '2026-03-01 18:00' '2026-03-02 07:00') $(& $busy '2026-03-01 17:00' '2026-03-01 19:00') $(& $busy '2026-03-01 19:00' '2026-03-02 09:00') $(Test-Busy '2026-03-01 09:00' '2026-03-01 10:00' 'off')" 'False True False True True False'
  $one = { Test-MaybeBusy @{ works = @{ items = @(@{ status = 'passed'; actual = 'PASS' }) }; memory = @{ items = @(@{ status = $args[0]; actual = $args[1]; signatures = @($args[2]) }) } } }
  Check 'busy: which failures' "$(& $one unsteady 'FAIL PASS') $(& $one failed 'TIMEOUT TIMEOUT') $(& $one failed '3/4 subtests') $(& $one failed 'FAIL FAIL') $(& $one failed 'CRASH TIMEOUT') $(& $one unsteady 'FAIL PASS' 'LEAK x') $(& $one 'known failure' 'TIMEOUT')" 'True True True False False False False'
  # A patch that doesn't apply: git's whole message is in the log.
  Push-Patch one (Code one v21) next-build; Set-Full 16; Night 22 '19:00' '-Now'
  Check 'changes on both sides: main''s is built, and the page says so' "$said|$($b.problems)" "Ended: finished.|one: next-build and the published patch each have changes that the other doesn't, so the published one was built"
  Push-Patch one (Get-Content "$d/pub/HTML-Additions/one/patch/one.patch" -Raw) next-build
  Push-Patch one ((Code one v22) -replace '(?m)^-.*$', '-other' -replace '(?m)^index \w+', 'index 1234567') next-build; Set-Full 17; Night 23
  Check 'doesn''t apply: main''s is built, and the log says why' "$said|$($b.problems)|$($log -match "patch one doesn't apply: .*\n    error: (.*\n    )+Applying: one")" "Ended: finished.|one: its new version doesn't fit this Chromium together with the other patches, so the published one was built|True"
  Push-Patch one (Get-Content "$d/pub/HTML-Additions/one/patch/one.patch" -Raw) next-build
  Set-Full 14; Remove-Item "$inc/daily/nightly.local.json", "$d/.tmp/nightly.json"

  # Another build or a nightly run is going.
  Text "$d/gates.ps1" 'Start-Sleep 60'; $p = Start-Process pwsh "-NoProfile -File $d/gates.ps1" -PassThru; Start-Sleep 1
  Night 20; Stop-Process $p; Check 'waits for a build or test by hand' "$said|$builds" "Waiting: a build or test is running (pwsh $($p.Id)).|"
  $lock = [IO.File]::Open("$d/.tmp/nightly.lock", 'OpenOrCreate', 'ReadWrite', 'None'); Night 20; $lock.Dispose()
  Check 'never two at once' "$said|$builds" 'The nightly run is going.|'

  # Someone's own work in this clone: a commit would go to GitHub with the run's status.
  $before = git -C "$d/inc.git" rev-parse main
  Text "$inc/mine.txt" mine; git -C $inc add mine.txt; git -C $inc commit -q -m mine; Night 21
  Check 'a commit that isn''t pushed holds the run, and the page says why' "$said|$builds|$($b.state)|$($b.note)" "Not started: this computer's copy of web-platform-incubator has commits that aren't on GitHub.||failed|The nightly run didn't start: this computer's copy of web-platform-incubator has commits that aren't on GitHub"
  Check 'the commit stays here only' "$(git -C "$d/inc.git" ls-tree --name-only main mine.txt)|$(git -C $inc log -1 --format=%s)|$(git -C "$d/inc.git" rev-list --count "$before..main")" '|mine|1'
  Night 21 '18:30'; Check 'said once' "$said|$(git -C "$d/inc.git" rev-list --count "$before..main")" "Not started: this computer's copy of web-platform-incubator has commits that aren't on GitHub.|1"
  # A merge of its own counts too: git lists no files for one unless it's asked for each side.
  $was = git -C $inc rev-parse HEAD
  $merge = git -C $inc commit-tree "$was^{tree}" -p "$was~1" -p (git -C $inc commit-tree "$was~1^{tree}" -p "$was~1" -m side) -m merge; git -C $inc reset -q --hard $merge; Night 21 '19:00'
  Check 'a merge that isn''t pushed holds the run too' $said "Not started: this computer's copy of web-platform-incubator has commits that aren't on GitHub."
  git -C $inc reset -q --hard $was
  git -C $inc reset -q --soft HEAD~1; git -C $inc checkout -q -b idea; Night 21 '19:00'
  Check 'another branch holds it too' $b.note "The nightly run didn't start: this computer's copy of web-platform-incubator isn't on its main branch"
  # Everything uncommitted stays as it is and isn't published: a file that was added, an edited one, and one git doesn't know.
  git -C $inc checkout -q main; Add-Content "$inc/config/separate-builds.txt" '# mine'; Text "$inc/ideas/plan.md" plan; Night 21 '19:30'
  Check 'uncommitted work doesn''t hold it' "$said|$($b.state)" 'Ended: finished.|ok'
  Check 'and stays, unpublished' "$((git -C $inc status --porcelain) -join ',')|$(git -C "$d/inc.git" ls-tree -r --name-only main mine.txt ideas)|$((git -C "$d/inc.git" show main:config/separate-builds.txt) -match 'mine')|$(git -C $inc stash list)" ' M config/separate-builds.txt,A  mine.txt,?? ideas/|||'
  git -C $inc rm -q -f --cached mine.txt; Remove-Item -Recurse "$inc/mine.txt", "$inc/ideas"; git -C $inc checkout -q -- config
  Text "$inc/status.json" ((Get-Content "$inc/status.json" -Raw) + "`n"); git -C $inc commit -qam 'a status that wasn''t pushed'; Night 22
  Check 'the run''s own commit doesn''t hold it' $said 'Ended: finished.'

  # The status page's reporter: a stand-in for Explorer starts a stand-in for pythonw.
  Tool pythonw "#!/bin/sh`nsleep 60`n"; Tool open-it "#!/bin/sh`necho `"`$1`" >> '$d/opened.txt'`nsetsid pythonw '$d/dashboard/report.py' > /dev/null 2>&1 &`n"; Text "$d/status.lnk" ''
  function Keep([string[]]$more = @()) { pwsh -NoProfile -File "$inc/daily/keep-reporter.ps1" -Shortcut "$d/status.lnk" -Opener open-it @more | Out-String | ForEach-Object Trim; Start-Sleep 1 }
  Check 'reporter: -Plan only says it' "$(Keep '-Plan')|$(Test-Path "$d/opened.txt")" "The status page's reporter isn't running; it would be started.|False"
  Check 'reporter: started when it''s off, never twice' "$(Keep)|$(Keep)|$(@(Get-Content "$d/opened.txt").Count)" "The status page's reporter wasn't running; started it.||1"
  Get-Process pythonw -ErrorAction Ignore | Where-Object { $_.CommandLine -like "*$d*" } | Stop-Process
  Check 'reporter: not installed, nothing to do' "$(pwsh -NoProfile -File "$inc/daily/keep-reporter.ps1" -Shortcut "$d/none.lnk" -Opener open-it)|$(@(Get-Content "$d/opened.txt").Count)" '|1'
  Rename-Item "$inc/daily/keep-reporter.ps1" kept; Night 23 '09:00'; Rename-Item "$inc/daily/kept" keep-reporter.ps1
  Check 'reporter: a problem there doesn''t stop the rest' "$($out -match 'reporter couldn.t be checked')|$said" "True|Tonight's run: finished."

  # Our fix for a bug of Chromium's own: a new one is built, named in the stack and in the log. One that doesn't compile costs no patch.
  $fix = { param($to) "diff --git a/style.cc b/style.cc`n--- a/style.cc`n+++ b/style.cc`n@@ -1,2 +1,2 @@`n-int size;`n+$to`n int a;`n" }
  $named = { (git -C $c log -1 --format=%B) -join "`n" -match '(?m)^Chromium fixes: (\S+)@[0-9a-f]{12}$' ? $Matches[1] : 'none' }
  Text "$inc/config/chromium-fixes/bug.diff" (& $fix 'long size;'); git -C $inc add config; git -C $inc commit -qm fix; git -C $inc push -q; Set-Full 23; Night 24
  Check 'a fix for Chromium''s own bug: built, with everything else' "$builds|$tests|$(& $named)|$(@($b.problems).Count)" 'quick Default Asan|one,two,three,four own 0/4 next=|bug|0'
  Text "$inc/config/chromium-fixes/bug.diff" (& $fix 'BAD;'); git -C $inc commit -qam fix; git -C $inc push -q; Set-Full 24; Night 25
  Check 'a fix that doesn''t compile: left out, and said' "$builds|$tests|$(& $named)|$(@($b.problems) -match 'without our fixes')" "quick quick Default Asan|one,two,three,four own 0/4 next=|none|Built without our fixes for Chromium's own bugs (bug): something they change didn't compile, or no patch explains the error"
  git -C $inc rm -q config/chromium-fixes/bug.diff; git -C $inc commit -qm 'no fix'; git -C $inc push -q

  # Which version of a patch: never an older one over a newer one.
  . "$here/daily/flaky.ps1"; . "$here/daily/run-state.ps1"
  function Pick($n) { $r = "$d/person-$($home1[$n])"; git -C $r fetch -q; Select-Version $r $n }
  Check 'an old copy on next-build' (Pick one) main
  Push-Patch four (Code four v20) next-build; Check 'neither has the other''s version' (Pick four) unclear
  $home1.five = $families[0]; Push-Patch five (Code five v1) next-build; Check 'only on next-build' (Pick five) next

  # The page's part: other keys stay, and a push that's refused starts again.
  $other = "$d/other"; git clone -q "$d/inc.git" $other; Text "$other/x.txt" x; git -C $other add -A; git -C $other commit -q -m x; git -C $other push -q
  $kinds = { $j = [Text.Json.JsonDocument]::Parse((git -C "$d/inc.git" show main:status.json | Out-String)).RootElement.GetProperty('build').GetProperty('problems'); "$($j.ValueKind) $($j.ToString() -replace '\s')" }
  Set-BuildStatus $inc @{ problems = @('one') } -Message m; $kind = & $kinds; Set-BuildStatus $inc @{ note = 'x' } -Message m; $kind += ', ' + (& $kinds)
  $t = Get-Content "$inc/status.json" -Raw | ConvertFrom-Json -AsHashtable; $t.build.problems = 'old'; Text "$inc/status.json" ($t | ConvertTo-Json -Depth 9); git -C $inc commit -qam old; git -C $inc push -q
  Set-BuildStatus $inc @{ note = 'y' } -Message m; $kind += ', ' + (& $kinds); Set-BuildStatus $inc @{ problems = @() } -Message m; $kind += ', ' + (& $kinds)
  Check 'one problem is still a list' $kind 'Array ["one"], Array ["one"], Array ["old"], Array []'
  Set-BuildStatus $inc @{ note = 'n'; revision = $null } -Message m
  $s = git -C "$d/inc.git" show main:status.json | Out-String | ConvertFrom-Json
  Check 'keeps the rest of the build''s facts' "$($s.build.note) $($null -ne $s.build.last) $($s.build.PSObject.Properties.Name -contains 'revision')" 'n True False'
  Check 'commits have no one else''s changes' (git -C $inc status --porcelain) ''
} finally {
  if ($script:bad) { $out; ($script:log -split "`n" | Select-Object -Last 40) -join "`n" }
  Remove-Item -Recurse -Force $d
}
if ($script:bad) { "$($script:bad) failed."; exit 1 }
'All passed.'
