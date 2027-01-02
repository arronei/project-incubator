# Tests daily/build-test-send.ps1 with gates.ps1, on Linux, on toy repos with stand-ins for Chromium's build and test tools.
# Needs git, python3 and node; no Chromium and no network, and it pushes nothing outside its temporary folder.
$ErrorActionPreference = 'Stop'
# On Windows the stand-ins wouldn't be found, and the real tools would run in their place.
if ($IsWindows) { throw 'This test runs on Linux only' }
$inc = Split-Path $PSScriptRoot
$d = Join-Path ([IO.Path]::GetTempPath()) "test-build-$([guid]::NewGuid())"; New-Item -ItemType Directory "$d/bin", "$d/repos", "$d/runs" | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }
function Tool($name, $text) { [IO.File]::WriteAllText("$d/bin/$name", $text.Replace("`r", '')); chmod +x "$d/bin/$name" }

# A Chromium with one source file for each patch, and patches that also bring a web test.
$c = "$d/chromium"; $names = 'third_party/blink/renderer/platform/runtime_enabled_features.json5'
New-Item -ItemType Directory "$c/$(Split-Path $names)", "$c/third_party/blink/web_tests/wpt_internal" -Force | Out-Null
git init -q $c
Set-Content "$c/$names" "{`n  name: `"HTMLAdditions`",`n},"; 'one', 'two' | ForEach-Object { Set-Content "$c/$_.cc" base }
New-Item -ItemType Directory "$c/third_party/blink/web_tests/shaky" | Out-Null; 'shaky', 'fine' | ForEach-Object { Set-Content "$c/third_party/blink/web_tests/shaky/$_.html" $_ }
Set-Content "$c/third_party/blink/web_tests/VirtualTestSuites" "[`n  `"a comment`"`n]`n"
Set-Content "$c/third_party/blink/web_tests/old.html" old; Set-Content "$c/.gitignore" out/
git -C $c add -A; git -C $c commit -q -m base; $base = git -C $c rev-parse HEAD
function Patch($n, $code) {
  git -C $c checkout -q --detach $base; Set-Content "$c/$n.cc" $code
  New-Item -ItemType Directory "$c/third_party/blink/web_tests/wpt_internal/$n" -Force | Out-Null
  Set-Content "$c/third_party/blink/web_tests/wpt_internal/$n/a.html" $n
  git -C $c add -A; git -C $c commit -q -m $n; $text = (git -C $c format-patch -1 --stdout) -join "`n"; git -C $c checkout -q --detach $base; "$text`n"
}
# The build fails when a file says so. The tests: a page fails when its patch's code says "broken".
Tool autoninja "#!/bin/sh`necho `"`$@`" >> '$d/builds.txt'`n! grep -q nobuild *.cc`n"
New-Item -ItemType Directory "$c/tools/perf/benchmarks" -Force | Out-Null
Set-Content "$c/tools/perf/benchmarks/blink_perf.py" "wait('testRunner.isDone', timeout=600)"; git -C $c checkout -q --detach $base; git -C $c add tools; git -C $c commit -q --amend --no-edit; $base = git -C $c rev-parse HEAD
Tool vpython3 @'
#!/usr/bin/env python3
import json, os, sys
if sys.argv[1].endswith('run_benchmark'):   # $d/slow: the time of the feature's side; $d/stuck: a story without a number
    out = [x.split('=', 1)[1] for x in sys.argv if x.startswith('--output-dir=')][0]; on = any('--enable-blink' in x for x in sys.argv)
    open('../limits.txt', 'a').write(open('tools/perf/benchmarks/blink_perf.py').read()); suite = sys.argv[2]
    for s in ('a', 'b'):
        print(f'[ RUN      ] {suite}/{s}.html')
        if s == 'b' and os.path.exists('../stuck'): continue
        os.makedirs(f'{out}/artifacts/run/{s}_html_1')
        json.dump({'measurements': {s: {'unit': 'ms', 'samples': [12 if on and os.path.exists('../slow') else 10]}}}, open(f'{out}/artifacts/run/{s}_html_1/measurements.json', 'w'))
    sys.exit()
a = sys.argv[2:]; opt = {x.split('=')[0]: x.split('=', 1)[1] for x in a if '=' in x}
out = opt['--results-directory'] + '/layout-test-results'; os.makedirs(out, exist_ok=True)
open('../flags.txt', 'a').write(' '.join(a) + '\n')
paths = [x for i, x in enumerate(a) if not x.startswith('-') and a[i - 1] != '-t']
if '--test-list' in opt: paths += open(opt['--test-list']).read().split()
tests, runs = {}, []
# Suites that repeat-flaky.ps1 adds: shaky.html fails one run in ten, on every side.
if any(p.startswith('virtual/') for p in paths):
    for s in json.load(open('third_party/blink/web_tests/VirtualTestSuites')):
        for t in s['bases'] if isinstance(s, dict) and f"virtual/{s['prefix']}" in paths else []:
            for n in range(int(opt['--iterations'])):
                bad = n % 10 == 0 and not (a[a.index('-t') + 1] == 'Plain' and os.path.exists('out/Plain/steady'))
                runs.append({'test_name': f"virtual/{s['prefix']}/{t}", 'type': 'FAIL' if bad else 'PASS', 'failures': [{'message': 'late'}] if bad else [], 'expected_results': ['PASS'], 'total_run_time': 1, 'worker_number': 0})
    paths = []
for p in paths:
    full = 'third_party/blink/web_tests/' + p
    for t in ([p] if os.path.isfile(full) else [f'{p}/{x}' for x in sorted(os.listdir(full))]):
        owner = t.split('/')[1] if t.startswith('wpt_internal/') else ''
        r = 'FAIL' if owner and 'broken' in open(owner + '.cc').read() else 'PASS'
        node = tests
        for part in t.split('/')[:-1]: node = node.setdefault(part, {})
        node[t.split('/')[-1]] = {'expected': 'PASS', 'actual': r, **({'is_unexpected': True} if r == 'FAIL' else {})}
        if t == 'shaky/shaky.html':   # fails, then passes when it's run again
            node[t.split('/')[-1]] = {'expected': 'PASS', 'actual': 'FAIL PASS', 'is_flaky': True}
            runs.append({'test_name': t, 'type': 'FAIL', 'failures': [{'message': 'late'}], 'expected_results': ['PASS'], 'total_run_time': 1, 'worker_number': 0})
        runs.append({'test_name': t, 'type': r, 'failures': [], 'expected_results': ['PASS'], 'total_run_time': 1, 'worker_number': 0})
json.dump({'version': 3, 'interrupted': False, 'tests': tests}, open(out + '/full_results.json', 'w'))
json.dump({'run_histories': runs}, open(opt['--write-run-histories-to'], 'w'))
print(len(runs), 'tests ran as expected')
'@

git init -q --bare "$d/origin.git"; git init -q --bare "$d/results.git"; git clone -q "$d/origin.git" "$d/work" 2>$null; $w = "$d/work"
New-Item -ItemType Directory "$w/tools" | Out-Null
Set-Content "$w/tools/run-tests.mjs" "console.log('ok    ' + process.argv[2] + 'tests/t.html  2/2\n2/2 subtests passed in 1 files');"
foreach ($n in 'one', 'two') {
  New-Item -ItemType Directory "$w/$n/patch", "$w/$n/tests" | Out-Null; Set-Content "$w/$n/tests/t.html" t
  [IO.File]::WriteAllText("$w/$n/patch/$n.patch", (Patch $n good))
  @{ flag = "Feature$n"; regression_tests = @('old.html') } | ConvertTo-Json | Set-Content "$w/$n/patch/patch.json"
}
git -C $w add -A; git -C $w commit -q -m start; git -C $w push -q origin HEAD:main HEAD:next-build 2>$null; $main = git -C $w rev-parse HEAD
function Next($n, $code) { [IO.File]::WriteAllText("$w/$n/patch/$n.patch", (Patch $n $code)); git -C $w commit -qam "$n $code"; git -C $w push -q origin HEAD:next-build 2>$null }
git clone -q "$d/origin.git" "$d/repos/HTML-Additions"
git clone -q "$d/results.git" "$d/results" 2>$null; Set-Content "$d/results/README.md" r; git -C "$d/results" add -A; git -C "$d/results" commit -q -m start; git -C "$d/results" push -q origin HEAD:main 2>$null
Set-Content "$d/private.json" '{ "private": ["test-box"] }'
$env:INCUBATOR_CHROMIUM = $c; $env:INCUBATOR_REPOS_DIR = "$d/repos"; $env:INCUBATOR_RUNS = "$d/runs"; $env:INCUBATOR_RESULTS = "$d/results"; $env:INCUBATOR_PRIVATE = "$d/private.json"
$env:PATH = "$d/bin:$env:PATH"

function Run([string[]]$more) {
  Start-Sleep 1   # run folders and result files are named by the second
  $script:out = pwsh -NoProfile -File "$inc/daily/build-test-send.ps1" -Proposals HTML/one,HTML/two -Base $base -Label linux-1 @more 2>&1 | Out-String
  $script:rc = $LASTEXITCODE
}
function Sent { @(git -C "$d/results.git" ls-tree -r --name-only main | Where-Object { $_ -like 'results/*' }) }
function Last($n) { git -C "$d/results.git" show "main:$(Sent | Where-Object { $_ -like "*/$n/*" } | Select-Object -Last 1)" | Out-String | ConvertFrom-Json }
# As in a shallow checkout: origin/main is there, but shares no history with the commit that's built on.
git -C $c update-ref refs/remotes/origin/main (git -C $c commit-tree "$base^{tree}" -m unrelated)
try {
  Run
  Check 'both sent' "$rc $((Sent).Count)" '0 2'
  $one = Last one
  Check 'what it says' "$($one.built_on) $($one.gates.works.ok) $($one.gates.works.passed)/$($one.gates.works.total) $($one.gates.regressions.ok) $(@($one.gates.works.items).Count) $($one.chromium_revision -eq $base) $($one.tested -eq $main)" 'linux-1 True 2/2 True 2 True True'
  Check 'memory and performance not run, not sent' "$($one.gates.PSObject.Properties.Name -join ' ')" 'works regressions'
  $heads = @(Get-ChildItem "$d/runs/attempts" -Recurse -File | ForEach-Object { Get-Content $_ -TotalCount 1 | ConvertFrom-Json })
  Check 'gates.ps1 is told the Chromium commit' "$($heads.Count -gt 0) $(@($heads | Where-Object revision -ne $base).Count)" 'True 0'
  $stopped = try { & "$inc/daily/gates.ps1" -Proposal one -Repo "$d/repos/HTML-Additions" -Chromium $c -Skip works, memory, regressions, performance, review 2>$null | Out-Null; 'ran' } catch { "$_" }
  Check 'gates.ps1 alone stops when it can''t find it' ($stopped -match 'Name it with -Base') $true
  $stack = Get-Content (Get-ChildItem "$d/runs/*/stack.json" | Select-Object -Last 1) -Raw | ConvertFrom-Json
  Check 'gates.ps1 is told what is built together' "$($stack.PSObject.Properties.Name -join ' ') $(Test-Path $stack.two.file)" 'one two True'
  $was = Get-Content "$w/two/patch/patch.json" -Raw; $sent = (Sent).Count; $builds = Get-Content "$d/builds.txt" -Raw
  @{ flag = 'Featuretwo'; regression_tests = @('old.html'); depends_on = @('one', 'pseudo') } | ConvertTo-Json | Set-Content "$w/two/patch/patch.json"; git -C $w commit -qam needs; git -C $w push -q origin HEAD:main 2>$null; Run
  Check 'a patch it needs isn''t in the list: stops before the build' "$rc $((Sent).Count - $sent) $((Get-Content "$d/builds.txt" -Raw) -eq $builds) $($out -replace '\s+', ' ' -match "two can't be tested: it needs pseudo, which isn't in this build")" '1 0 True True'
  Set-Content "$w/two/patch/patch.json" $was; git -C $w commit -qam back; git -C $w push -q origin HEAD:main 2>$null; $main = git -C $w rev-parse HEAD
  Check 'version is the published patch''s' $one.patch_version (& { . "$inc/daily/flaky.ps1"; Get-PatchVersion "$w/one/patch/one.patch" })
  function Steps { Get-ChildItem "$d/runs/steps/*.json" | Sort-Object Name | Select-Object -Last 1 | Get-Content -Raw | ConvertFrom-Json }
  function Say($r) { "$($r.name): $(@($r.steps | ForEach-Object { "$($_.name) $($_.state) $($_.rc)" }) -join ', ') | $([bool]$r.ended)" }
  Check 'status page can follow it' (Say (Steps)) 'Build, test and send: build done 0, HTML/one done 0, HTML/two done 0 | True'
  Check 'nothing in the old log' (Test-Path "$d/runs/steps.log") False
  if ($script:bad) { $out }

  @{ flag = 'Featuretwo'; regression_tests = @('wpt_internal/one') } | ConvertTo-Json | Set-Content "$w/two/patch/patch.json"
  # The next version brings a switch of its own.
  @{ flag = 'Featuretwo'; regression_tests = @('wpt_internal/one'); driver_flags = @('--enable-blink-features=Featuretwo,Extra') } | ConvertTo-Json | Set-Content "$w/two/patch/patch.json"
  Next two broken
  $env:INCUBATOR_TEST_TARGETS = $null; Remove-Item "$d/flags.txt"; Run '-NextBuild', '-DryRun', '-Memory'
  Check 'the next version is tested with its own switches' "$(@(Get-Content "$d/flags.txt" | Where-Object { $_ -match 'enable-blink-features=Featuretwo,Extra(\s|$)' }).Count -gt 0) $(@(Get-Content "$d/flags.txt" | Where-Object { $_ -match '--enable-blink-features=Featuretwo(\s|$)' }).Count)" 'True 0'
  $record = Get-Content (Get-ChildItem "$d/runs/*/record.json" | Select-Object -Last 1) -Raw | ConvertFrom-Json
  Check 'dry run sends nothing' "$rc $((Sent).Count)" '0 2'
  Check 'next-build and the tree are recorded' "$($record.patches.from -join ' ') $($record.tree -eq (git -C $c rev-parse HEAD))" 'origin/next-build origin/next-build True'
  $stack = Get-Content (Get-ChildItem "$d/runs/*/stack.json" | Select-Object -Last 1) -Raw | ConvertFrom-Json
  Check 'the regression tests are main''s and next-build''s' "$($stack.one.regression_tests -join ',') $($stack.two.regression_tests -join ',')" 'old.html old.html,wpt_internal/one'
  Check 'ASan is built too' ((Get-Content "$d/builds.txt" -Raw) -match '-C out/Asan blink_web_tests_support_data') $true
  $env:INCUBATOR_TEST_TARGETS = 'content_shell'; Remove-Item "$d/builds.txt"; Run '-NextBuild', '-DryRun', '-Memory'; $env:INCUBATOR_TEST_TARGETS = $null
  $record = Get-Content (Get-ChildItem "$d/runs/*/record.json" | Select-Object -Last 1) -Raw | ConvertFrom-Json
  Check 'a smaller build, when the settings say so' "$((Get-Content "$d/builds.txt") -join ', ') | $($record.targets)" '-C out/Default chrome content_shell, -C out/Asan content_shell | content_shell'
  git -C "$d/results" clean -qfd
  Run '-NextBuild'
  $two = Last two
  Check 'a failure is sent as it is' "$rc $($two.gates.works.ok) $(@($two.gates.works.items | Where-Object status -eq 'failed').test)" '0 False wpt_internal/two/a.html'
  Check 'the tests are main''s' ($two.tested -eq $main) $true
  if ($script:bad) { $out }

  # Only each patch's own web tests, and at night the speed checks of that build.
  @{ flag = 'Featureone'; regression_tests = @('old.html'); perf_benchmarks = @('blink_perf.css', 'blink_perf.dom') } | ConvertTo-Json | Set-Content "$w/one/patch/patch.json"
  @{ flag = 'Featuretwo'; regression_tests = @('old.html'); perf_benchmarks = @('blink_perf.css', 'blink_perf.layout') } | ConvertTo-Json | Set-Content "$w/two/patch/patch.json"
  git -C $w commit -qam speed; git -C $w push -q origin HEAD:main 2>$null
  Run '-OwnOnly'
  Check 'own tests alone' "$rc $((Last one).gates.PSObject.Properties.Name)" '0 works'
  function Speed([string[]]$more, [switch]$After) { Start-Sleep 1; if (-not $After) { Remove-Item "$d/runs/speed/*/*.kept.json" -ErrorAction Ignore }; $n = (Sent).Count; $script:out = pwsh -NoProfile -File "$inc/daily/speed-checks.ps1" -Label linux-1 @(if ('-Until' -notin $more) { '-Until', (Get-Date).AddHours(8).ToString('HH:mm') }) @more 2>&1 | Out-String; "$LASTEXITCODE $((Sent).Count - $n)" }
  Set-Content "$c/tools/perf/benchmarks/blink_perf.py" "wait('testRunner.isDone', timeout=3600)"   # as a killed run leaves it
  Check 'speed: a patch with a layout suite isn''t for this computer' (Speed) '0 1'
  $g = (Last one).gates
  Check 'speed: what it says' "$($g.PSObject.Properties.Name) $($g.performance.ok) $($g.performance.suites.suite -join ' ') $((Last one).patch_version -eq $one.patch_version)" 'performance True blink_perf.css blink_perf.dom True'
  Check 'speed: an hour for each story, and the limit is put back' "$((Get-Content "$d/limits.txt" | Select-Object -Unique) -join '') $(git -C $c status --porcelain)" "wait('testRunner.isDone', timeout=3600) "
  if ($script:bad) { $out }
  Set-Content "$d/slow" x; Check 'speed: a slow one is sent as it is' "$(Speed) $((Last one).gates.performance.ok)" '0 1 False'; Remove-Item "$d/slow"
  Set-Content "$d/stuck" x; Check 'speed: a story without a number: not sent' "$(Speed) $($out -match 'not measured: blink_perf.css/b_html_1')" '1 0 True'; Remove-Item "$d/stuck"
  $was = Get-Content "$d/runs/speed-times.json" -Raw; Set-Content "$d/runs/speed-times.json" '{ "blink_perf.dom": 90 }'
  Check 'speed: no time left' "$(Speed '-Until', (Get-Date).AddMinutes(2).ToString('HH:mm')) $($out -match 'not tonight')" '0 0 True'
  Set-Content "$d/runs/speed-times.json" $was
  Check 'speed: dry run' (Speed '-DryRun') '0 0'
  Check 'speed: status page can follow it' (Say (Steps)) 'Speed checks: speed-one done 0 | True'
  Speed '-DryRun', '-Then', 'Nightly run at 6:00 PM; Turns off' | Out-Null
  Check 'speed: what comes after it' ((Steps).then -join ',') 'Nightly run at 6:00 PM,Turns off'
  Rename-Item "$d/runs/steps" steps-away; Set-Content "$d/runs/steps" 'not a folder'
  Check 'speed: steps that can''t be noted change nothing' (Speed '-DryRun') '0 0'; Remove-Item "$d/runs/steps"; Rename-Item "$d/runs/steps-away" steps
  . "$inc/daily/step-record.ps1"
  Start-StepRecord 'Two checks' "$d/runs" @([ordered]@{ name = 'a'; label = 'First check'; minutes = 5 }); sh -c 'exit 3'; Write-StepStart a; Write-StepEnd a 1
  Write-StepStart b 'Second check' 0.2; Check 'a step that came later, and the exit code stays' "$(Say (Steps)) $((Steps).steps[1].label) $LASTEXITCODE" 'Two checks: a failed 1, b now  | False Second check 3'
  Write-StepEnd b 0; Stop-StepRecord; Check 'and it ends' (Say (Steps)) 'Two checks: a failed 1, b done 0 | True'
  Check 'speed: what was kept isn''t measured again' "$(Speed -After) $($out -match 'No speed check to run')" '0 0 True'
  Check 'speed: what was kept and is held isn''t sent' (Speed -After '-SendKept', '-Hold', 'HTML/one') '0 0'
  Check 'speed: what was kept is sent' "$(Speed -After '-SendKept') $((Last one).gates.performance.ok)" '0 1 True'
  Check 'speed: and only once' "$(Speed -After '-SendKept') $($out -match 'Sent: 0')" '0 0 True'
  Check 'speed: nor measured again before it''s on the page' "$(Speed -After) $($out -match 'No speed check to run')" '0 0 True'
  Check 'speed: an end some days away' (Speed '-DryRun', '-Until', (Get-Date).AddDays(3).ToString('yyyy-MM-dd HH:mm')) '0 0'
  Check 'speed: that keeps a result too' ([bool](Get-Item "$d/runs/speed/*/one.kept.json")) True
  Check 'speed: an end that is over stops it' "$(Speed '-Until', '2026-01-01 07:00') $($out -match 'is over')" '1 0 True'
  Check 'speed: one that is held, also when it is named' "$(Speed '-Hold', 'HTML/one', '-Proposals', 'HTML/one') $($out -match 'No speed check to run')" '0 0 True'
  Check 'speed: a name without its family stops it' "$(Speed '-Hold', 'one') $($out -match 'a family and a proposal')" '1 0 True'
  . "$inc/daily/flaky.ps1"
  @{ gates = @{ performance = @{ ok = $true; patch_version = (Get-PatchVersion "$w/one/patch/one.patch") } } } | ConvertTo-Json -Depth 5 | Set-Content "$w/one/patch/results.json"; git -C $w add -A; git -C $w commit -qm result; git -C $w push -q origin HEAD:main 2>$null
  Check 'speed: once it''s on the page, not again' "$(Speed) $($out -match 'No speed check to run')" '0 0 True'
  Check 'speed: unless it''s named' (Speed '-Proposals', 'HTML/one') '0 1'
  git -C $c checkout -q --detach $base; Check 'speed: another checkout stops it' "$(Speed) $($out -match 'on the build of')" '1 0 True'
  # What else was running.
  function Load([string[]]$parts) { Set-Content "$d/load" $parts; "$(python3 "$inc/tools/watch-load.py" --judge "$d/load") $LASTEXITCODE" }
  Check 'load: steady is fine' (Load '{"programs":{"claude":15}}', '{"programs":{"claude":22,"cron":1}}') 'quiet 0'
  Check 'load: one part with more' (Load '{"programs":{"claude":15}}', '{"programs":{"claude":15,"nginx":30}}') 'nginx went from 0 to 30% of a core 1'
  Check 'load: too much all the time' (Load '{"programs":{"x":70}}', '{"programs":{"x":70}}') 'other programs used 70% of a core together 1'
  Check 'load: no record' (Load @()) 'no records of what else was running 1'
  Tool spin "#!/bin/sh`nexec timeout 4 sh -c 'while :; do :; done'`n"; New-Item -ItemType Directory "$d/tree" | Out-Null
  $mine = Start-Process sleep 4 -PassThru; $spin = Start-Process "$d/bin/spin" -PassThru
  python3 "$inc/tools/watch-load.py" --mine $mine.Id --tree "$d/tree" --out "$d/seen" --every 0.5 --part 2
  Check 'load: another program is seen' "$([bool](Get-Content "$d/seen" | ForEach-Object { ($_ | ConvertFrom-Json).programs.sh } | Where-Object { $_ -gt 30 }))" 'True'
  $mine = Start-Process sh -ArgumentList '-c', "`"'$d/bin/spin'; true`"" -PassThru; Remove-Item "$d/seen"
  python3 "$inc/tools/watch-load.py" --mine $mine.Id --tree "$d/tree" --out "$d/seen" --every 0.5 --part 2
  Check 'load: what the check started isn''t' "$(@(Get-Content "$d/seen" | ForEach-Object { ($_ | ConvertFrom-Json).programs.sh } | Where-Object { $_ -gt 30 }).Count)" '0'
  if ($script:bad) { $out }
  git -C $w rm -q one/patch/results.json; git -C $w commit -qm gone; git -C $w push -q origin HEAD:main 2>$null

  Remove-Item "$d/builds.txt"; Run '-MemoryOnly'
  Check 'memory alone' "$rc $((Last one).gates.PSObject.Properties.Name) $((Last one).gates.memory.ok) $(@(Get-Content "$d/builds.txt") -join ', ')" '0 memory True -C out/Asan blink_web_tests_support_data'
  # An unsteady test: it counts, until it's repeated beside plain Chromium.
  @{ flag = 'Featureone'; regression_tests = @('shaky') } | ConvertTo-Json | Set-Content "$w/one/patch/patch.json"; git -C $w commit -qam shaky; git -C $w push -q origin HEAD:main 2>$null
  function Shaky { $g = (Last one).gates.regressions; "$rc $($g.ok) $(($g.items | Where-Object test -eq 'shaky/shaky.html').status)" }
  Run
  Check 'unsteady: counts without plain Chromium' (Shaky) '0 False unsteady'
  $env:INCUBATOR_PLAIN_TARGET = 'Plain'; Run
  Check 'unsteady: a missing plain Chromium stops it before the build' "$rc $($out -match "There's no content_shell")" '1 True'
  New-Item -ItemType Directory "$c/out/Plain" -Force | Out-Null; Set-Content "$c/out/Plain/content_shell" x
  Set-Content "$c/out/Plain/plain.json" '{ "base": "0" }'; Run
  Check 'unsteady: a plain Chromium of another commit stops it too' "$rc $($out -match 'from another Chromium')" '1 True'
  Set-Content "$c/out/Plain/plain.json" "{ `"base`": `"$base`" }"; Run
  Check 'unsteady: as unsteady in plain Chromium' (Shaky) '0 True flaky in Chromium'
  $g = (Last one).gates.regressions
  Check 'unsteady: the counts are sent' "$(($g.items | Where-Object test -eq 'shaky/shaky.html').reason -match '^Fails now and then with or without this patch: 12 of 100 runs with the feature on, 12 of 100 with it off, 12 of 100 in plain Chromium') $($g.detail -match '1 is flaky in Chromium')" 'True True'
  Check 'unsteady: nothing left behind' "$(git -C $c status --porcelain) $(git -C "$d/repos/HTML-Additions" status --porcelain) $(git -C $inc status --porcelain config)".Trim() ''
  if ($script:bad) { $out }
  Set-Content "$c/out/Plain/steady" x; Run
  Check 'unsteady: steady in plain Chromium counts' (Shaky) '0 False less steady'
  Remove-Item "$c/out/Plain/steady"; $suites = "$c/third_party/blink/web_tests/VirtualTestSuites"
  Rename-Item "$d/bin/vpython3" real; Tool vpython3 "#!/bin/sh`ncase `"`$*`" in *iterations=25*) exit 1;; esac`nexec '$d/bin/real' `"`$@`"`n"; Run
  Check 'unsteady: a repeat that breaks leaves the results as they were' "$(Shaky) $($out -match "couldn't be repeated") $((Get-Content $suites) -join '')" '0 False unsteady True [  "a comment"]'
  Move-Item "$d/bin/real" "$d/bin/vpython3" -Force; $env:INCUBATOR_PLAIN_TARGET = $null
  if ($script:bad) { $out }

  # Published failures from Linux run again by themselves, once, and only those.
  function Fail($n, $check, $on, $minutes) {
    git -C $w checkout -q -B main origin/main; . "$inc/daily/flaky.ps1"
    @{ gates = @{ $check = @{ ok = $false; platform = $on; patch_version = (Get-PatchVersion "$w/$n/patch/$n.patch"); chromium_revision = $base; ran = [datetime]::UtcNow.AddMinutes($minutes).ToString('o'); items = @() } } } | ConvertTo-Json -Depth 6 | Set-Content "$w/$n/patch/results.json"
    git -C $w add -A; git -C $w commit -q -m "failed $n $check"; git -C $w push -q origin HEAD:main 2>$null
  }
  function Open([string[]]$more) { Start-Sleep 1; $n = (Sent).Count; $o = pwsh -NoProfile -File "$inc/daily/build-test-send.ps1" -Proposals open -Base $base -Label linux-1 @more 2>&1 | Out-String; $script:out = $o
    "$LASTEXITCODE $(@(Sent).Count - $n) $(([regex]::Matches($o, '(?m)^HTML/\S+: .* failed on Linux') | ForEach-Object Value) -join '; ')" }
  git -C $w fetch -q; $was = git -C $w rev-parse origin/main
  Check 'open: none' (Open) '0 0 '
  Fail one regressions windows 0; Check 'open: a failure on Windows isn''t for Linux' (Open) '0 0 '
  Fail one regressions linux -600; Check 'open: one that this computer ran since isn''t run again' (Open) '0 0 '
  Fail one regressions linux 0; Check 'open: a later one from another computer runs' (Open) '0 1 HTML/one: regressions failed on Linux'
  Check 'open: once' (Open) '0 0 '
  Fail two memory linux 0; Check 'open: a memory check needs -Memory' "$(Open)|$(Open '-Memory')" '0 0 |0 1 HTML/two: memory failed on Linux'
  git -C $w checkout -q -B main origin/main; git -C $w reset -q --hard $was; git -C $w push -q -f origin HEAD:main 2>$null
  if ($script:bad) { $out }

  $n = (Sent).Count
  Next one nobuild; Run '-NextBuild'
  Check 'a failed build sends nothing' "$rc $((Sent).Count) $($out -match "doesn't build")" "1 $n True"
  git -C $c checkout -q --detach $base; Set-Content "$c/one.cc" mine; Run
  Check 'local changes in Chromium are left alone' "$rc $((Sent).Count) $(Get-Content "$c/one.cc")" "1 $n mine"
  git -C $c checkout -q -- .
  Set-Content "$d/repos/HTML-Additions/one/tests/t.html" mine; Run
  Check 'local changes in a proposal repo stop it' "$rc $($out -match 'uncommitted changes') $(Get-Content "$d/repos/HTML-Additions/one/tests/t.html")" '1 True mine'
} finally {
  Remove-Item -Recurse -Force $d
}
if ($script:bad) { "$($script:bad) failed."; exit 1 }
'All passed.'
