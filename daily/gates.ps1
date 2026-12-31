<#
.SYNOPSIS
  The checks a proposal's patch must pass before it's published. Run in Chromium's src folder with the patch applied
  and both builds current: out\Default (chrome, blink_tests) and out\Asan (blink_tests).

  works        The proposal's own tests pass in Chrome with only this feature turned on, plus the patch's
               web_tests in wpt_internal/<proposal>.
  memory       The same web_tests under AddressSanitizer: no crash, use-after-free, overflow or leak.
  regressions  The web_tests folders the patch lists in patch.json "regression_tests" show no new failures,
               with the feature turned on.
  performance  A coarse screen: the blink_perf suites in patch.json "perf_benchmarks", run with the feature on and
               off in the same build, alternating,  rounds. A suite fails when its median results are more
               than $PerfThreshold slower overall.
  review       patch.json "security_review" says ok: the writer's review against Chromium's security guidelines.

  In works, memory and regressions, a test that fails and then passes on a retry still counts, until repeat-flaky.ps1
  shows that it's just as flaky without the patch (CLAUDE.md, "Flaky tests").

  Returns an ordered table: gate -> @{ ok = $true|$false|$null; detail = '...'; minutes = <how long it took>; items = every test or story }. $null means the gate couldn't run.
#>
param(
  [Parameter(Mandatory)][string]$Proposal,
  [Parameter(Mandatory)][string]$Repo,        # the proposal repo, e.g. D:\GitHub\HTML-Additions
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
  [string]$PatchFile,                          # the patch being built, when it isn't the published one yet
  [string]$MetaFile,                           # the patch.json that belongs to -PatchFile; otherwise the published one
  [string]$Base,                               # the Chromium commit under the patches; otherwise found from origin/main
  [string[]]$Skip = @(),                       # e.g. 'performance' on the daily refresh of an unchanged patch
  [int]$PerfRounds = 3,
  [double]$PerfThreshold = 0.10                # 10% on a PC that's also in use; tighten on a dedicated perf machine
)
$meta = Get-Content ($MetaFile ? $MetaFile : "$Repo/$Proposal/patch/patch.json") -Raw | ConvertFrom-Json
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/web-tests.ps1"
Set-ProposalFeatures $Chromium
$own = "wpt_internal/$Proposal"
# The version that's built here. While a patch is being written, its branch is checked out and the published file is older.
git -C $Chromium merge-base --is-ancestor "incubator/$Proposal" HEAD 2>$null
$patchVersion = if ($PatchFile) { Get-PatchVersion $PatchFile } elseif ($LASTEXITCODE -eq 0) { Get-PatchTextVersion (Read-Git '-C', $Chromium, 'format-patch', '-1', '--stdout', "incubator/$Proposal") } else { Get-PatchVersion "$Repo/$Proposal/patch/$Proposal.patch" }
$revision = if ($Base) { git -C $Chromium rev-parse --verify --quiet "$Base^{commit}" } else { git -C $Chromium merge-base HEAD origin/main }   # the Chromium commit under the patches
# In a shallow checkout, origin/main may share no fetched history with it.
if (-not $revision) { throw "Couldn't find the Chromium commit under the patches in $Chromium$(if ($Base) { ": $Base isn't there" } else { '. Name it with -Base' })" }
Set-CrashTree $Chromium $revision
$OutputSince = (Get-Date).AddSeconds(-2)   # some file systems keep whole or even seconds
Set-ExpectedEditors $Chromium -Base $revision   # what else is in a combined build: $INCUBATOR_STACK
$regressionTests = @(Get-RegressionTests $Proposal $meta)
$result = [ordered]@{}
# With a patch missing that this one needs, no check says anything about it.
if ($needs = @($meta.depends_on | Where-Object { $_ })) {
  $stack = Read-Stack
  if (-not $stack) {   # one patch's own checkout: the build has a patch when it has its feature
    $stack = @{}
    foreach ($n in $needs) {
      $file = Get-Item "$Repo/../*/$n/patch/patch.json" -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($file -and (Get-Content $file -Raw | ConvertFrom-Json).flag -in $ProposalFeatures) { $stack[$n] = @{} }
    }
  }
  if ($missing = @(Get-MissingPatches $needs $stack)) {
    foreach ($g in 'works', 'memory', 'regressions', 'performance' | Where-Object { $_ -notin $Skip }) { $result[$g] = @{ ok = $null; detail = "Not run: $(Get-MissingText $missing)"; patch_version = $patchVersion } }
    return $result
  }
}
$chrome = Join-Path $Chromium 'out' 'Default' $(if ($IsWindows) { 'chrome.exe' } else { 'chrome' })
function Gate($name, [scriptblock]$check) {
  if ($name -in $Skip) { return }
  $clock = [Diagnostics.Stopwatch]::StartNew()
  try { $result[$name] = & $check } catch { $result[$name] = @{ ok = $null; detail = "Couldn't run: $_" } }
  $result[$name].minutes = [math]::Round($clock.Elapsed.TotalMinutes, 1)
  $result[$name].patch_version = $patchVersion
}
function Invoke-WebTests([string]$target, [string]$dir, [string[]]$tests, [string]$side, [string[]]$options = @(), [string[]]$features = @()) {
  # One run_web_tests run. Its results are in $dir/layout-test-results, with every attempt in run_histories.json.
  # ASan builds on Windows fail to start sandboxed child processes (ICU won't load), so they run unsandboxed, and with
  # a worker per core every ASan content_shell crashes at startup, so they run 4 at a time: with 8, slow
  # tests time out with the features on or off.
  $out = Invoke-TestRunner $target $dir (@(Get-FeatureArgs $meta $side $features | ForEach-Object { "--additional-driver-flag=$_" }) +
    @(if ($target -eq 'Asan' -and $IsWindows) { '--additional-driver-flag=--no-sandbox', "--child-processes=$($env:INCUBATOR_ASAN_JOBS ?? 4)" }) +
    @($options | Where-Object { $_ })) @($tests | Where-Object { $_ })
  Save-Attempts (Read-Attempts "$dir/layout-test-results/run_histories.json") @{ label = "$Proposal-$target-$side"; proposal = $Proposal; build = $target
    feature = $side.ToLower(); revision = $revision; patch_version = $patchVersion; options = "$options"; features = $features }
  "$($out -split "`n" | Where-Object { $_ -match 'tests ran as expected|unexpected' } | Select-Object -Last 1)".Trim()
}
function Get-Items([string]$dir) { @(& "$PSScriptRoot/web-test-items.ps1" -Dir "$dir/layout-test-results" -Chromium $Chromium) }
function By-Test($list) { $h = @{}; foreach ($i in $list) { $h[$i.test] = $i }; $h }
function WebTests([string]$target, [string[]]$paths) {
  # run_web_tests retries failures 3 times when its tests come from a file. A gate that names only single tests never retried
  # them, and still doesn't: there, one failure is a failure.
  $folders = @($paths | Where-Object { $_ -and (Test-Path -LiteralPath "third_party/blink/web_tests/$($_ -replace '\?.*$')" -PathType Container) })
  $summary = Invoke-WebTests $target "out/$target" $paths 'On' @(if (-not $folders) { '--num-retries=0' })
  # Every test, with why it didn't pass or didn't run, for the patch's results page (daily/web-test-items.ps1).
  $items = @(Get-Items "out/$target")
  # The patch's own tests (wpt_internal/<proposal>) fail with the feature off by design, so they're never excused.
  Set-OwnTestVerdicts $items $own
  Set-SharedFeatures $items $meta $own
  $others = @($items | Where-Object { $_.status -eq 'failed' -and $_.test -notlike "$own/*" })
  if ($others) {
    # Rerun just those tests with the feature off, in the same build: a test that fails either way isn't caused by
    # the feature (screenshot tests whose baselines don't match this PC, other patches in a combined build).
    # run_web_tests doesn't retry tests given by name unless it's told to, and one failure isn't enough to excuse a test.
    Invoke-WebTests $target "out/$target/feature-off" $others.test 'Off' '--num-retries=3' | Out-Null
    $off = By-Test (Get-Items "out/$target/feature-off")
    # Every proposal is off at once there, so a test that passes then may still be another patch's
    # in a combined build: rerun those with every proposal off but this one.
    # A test whose expected file patches edit always fails with them off, so it's rerun too, with their features on.
    $passOff = @($others | Where-Object { $_.features -or $off[$_.test].status -notin 'failed', 'known failure' })
    $alone = @{}; $ownDir = @{}; $n = 0
    foreach ($group in Get-OwnGroups $passOff) {
      $dir = "out/$target/feature-own$(if ($group.features) { $n++; "-$n" })"
      Invoke-WebTests $target $dir $group.tests 'Own' '--num-retries=3' $group.features | Out-Null
      foreach ($i in Get-Items $dir) { $alone[$i.test] = $i; $ownDir[$i.test] = "$dir/layout-test-results" }
    }
    Set-RerunVerdicts $others $off $alone "out/$target/layout-test-results" $ownDir "out/$target/feature-off/layout-test-results" $Proposal
  }
  $listed = @($items | Where-Object { $_.listed -and $_.test -notlike "$own/*" })
  if ($listed) {
    $tries = @{}
    foreach ($side in 'On', 'Off') {
      $dir = "out/$target/listed-$($side.ToLower())"
      Invoke-WebTests $target $dir $listed.test $side '--iterations=4', '--num-retries=0' | Out-Null
      $tries[$side] = Read-Attempts "$dir/layout-test-results/run_histories.json"
    }
    Set-ListedVerdicts $listed $tries.On $tries.Off
  }
  Set-ConfirmedVerdicts $items $Proposal $patchVersion $target $revision (Read-Confirmed)
  # A hung browser can keep the runner's log from being read. The results themselves come from its files.
  if (-not $summary) { $summary = "$(@($items | Where-Object status -ne 'skipped').Count) tests ran." }
  Get-GateResult $items $summary
}

Push-Location $Chromium
try {
  Gate works {
    if (-not (Test-Path "$Repo/tools/run-tests.mjs")) {
      # CSS-Additions has no Chrome test runner: its tests are WPT reftests and testharness pages that the patch
      # copies into wpt_internal/<proposal>, so the web tests are the proposal's tests.
      $webTests = WebTests Default $own
      $ran = @($webTests.items | Where-Object { $_.status -ne 'skipped' })
      $ok = @($ran | Where-Object { $_.status -in 'passed', 'expected failure' })
      return @{ ok = ($ran.Count -gt 0 -and $webTests.ok); detail = "web_tests (the proposal's tests and the patch's own): $($webTests.detail)"
                passed = $ok.Count; total = $ran.Count; items = $webTests.items }
    }
    $env:CHROME = $chrome; $drv = @($meta.driver_flags | Where-Object { $_ })
  $feat = @($meta.flag) + @($drv | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
  $env:CHROME_ARGS = (@("--enable-blink-features=$(($feat | Select-Object -Unique) -join ',')") + @($drv | Where-Object { $_ -notlike '--enable-blink-features=*' })) -join ' '
    # Ubuntu and Mint block the user namespaces that the sandbox of a browser built here needs.
    $restricted = '/proc/sys/kernel/apparmor_restrict_unprivileged_userns'
    if ($IsLinux -and (Test-Path $restricted) -and (Get-Content $restricted) -eq '1') { $env:CHROME_ARGS += ' --no-sandbox' }
    # A proposal test that hangs (a page that never finishes) would stall every check after it: give up after 5 minutes.
$env:CHROME_PORT = $port = Get-FreePort   # its own port: the runner attaches to whatever Chrome holds it
$job = Start-ThreadJob { node "$using:Repo/tools/run-tests.mjs" "$using:Proposal/" 2>&1 | Out-String }
if (Wait-Job $job -Timeout 1200) { $out = Receive-Job $job } else {
  if (-not $IsWindows) { pkill -KILL -f "run-tests\.mjs $([regex]::Escape($Proposal))/" }
  else { Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object CommandLine -match "run-tests\.mjs.*[\s`"]$([regex]::Escape($Proposal))/" |
    ForEach-Object { taskkill /T /F /PID $_.ProcessId | Out-Null } }
  $out = Receive-Job $job; $out += "`nTimed out after 20 minutes."
}
Remove-Job $job -Force
Stop-TestChrome $port $Chromium
    if ($out -match 'Target crashed') {
      $webTests = WebTests Default $own
      return @{ ok = $false; detail = "The page crashed while running the proposal's tests. web_tests: $($webTests.detail)"; passed = 0; total = 0
                items = @([ordered]@{ test = "$Proposal/tests"; status = 'failed'; actual = 'CRASH'; reason = 'The renderer crashed.'
                                      log = ($out -split "`n" | Where-Object { $_ -match 'crash|Error' } | Select-Object -First 10) -join "`n" }) + @($webTests.items) }
    }
    if ($out -notmatch '(\d+)/(\d+) subtests passed') { throw 'no test results' }
    $passed = [int]$Matches[1]; $total = [int]$Matches[2]
    # run-tests.mjs prints "ok|FAIL  <file>  <passed>/<total>", then the failing subtests and their messages, indented.
    $items = [Collections.Generic.List[object]]::new()
    foreach ($line in $out -split "`r?`n") {
      if ($line -match '^(ok|FAIL)\s+(\S+)\s+(\d+)/(\d+)') {
        $items.Add([ordered]@{ test = $Matches[2]; status = $(if ($Matches[1] -eq 'ok') { 'passed' } else { 'failed' })
                               actual = "$($Matches[3])/$($Matches[4]) subtests"; reason = $null; log = $null })
      } elseif ($line -match '^\s{8}' -and $items.Count -and $items[-1].status -ne 'passed') {
        $items[-1].log = (@($items[-1].log, $line.Trim()) | Where-Object { $_ }) -join "`n"
      }
    }
    foreach ($i in $items) {
      if ($i.status -ne 'failed') { continue }
      # Every subtest PRECONDITION_FAILED: the test couldn't run in this browser setup (for example Chrome under
      # automation refusing fullscreen), so it says nothing either way. It doesn't count in the total.
      $results = @("$($i.log)" -split "`n" | Where-Object { $_ -match '^(PASS|FAIL|TIMEOUT|NOTRUN|PRECONDITION_FAILED)\s' })
      if ($results -and -not @($results | Where-Object { $_ -notmatch '^PRECONDITION_FAILED' })) {
        # Only the failing subtests are logged, so this can be a test whose other subtests passed: drop just the
        # ones that couldn't run from the total (dropping the whole test let passed exceed total).
        $sp = [int]($i.actual -replace '^(\d+)/.*', '$1'); $st = [int]($i.actual -replace '^\d+/(\d+).*', '$1')
        $total -= $st - $sp
        if ($sp) { $i.status = 'passed'; $i.reason = "$($st - $sp) subtests couldn't run in Chrome here (precondition failed); not counted." }
        else { $i.status = 'skipped'; $i.reason = "Couldn't run in Chrome here: every subtest's precondition failed." }
      } elseif ($i.test -match '\.optional\.') {
        # WPT's .optional. tests check behaviour the spec allows but doesn't require: shown, not counted.
        $i.status = 'optional'; $i.reason = 'Optional behaviour (.optional. test): not counted.'
        $passed -= [int]($i.actual -replace '^(\d+)/.*', '$1'); $total -= [int]($i.actual -replace '^\d+/(\d+).*', '$1')
      } else { $i.reason = 'Subtests failed in Chrome with only this feature on.' }
    }
    $webTests = WebTests Default $own
    @{ ok = ($total -gt 0 -and $passed -eq $total -and $webTests.ok); detail = "$passed/$total proposal tests; web_tests: $($webTests.detail)"
       passed = $passed; total = $total; items = @($items) + @($webTests.items) }
  }
  # Linux builds ASan as a component build, where one media class is in two libraries: without this, every start fails.
  if ($IsLinux -and -not $env:ASAN_OPTIONS) { $env:ASAN_OPTIONS = 'detect_odr_violation=0:detect_leaks=0' }
  Gate memory { WebTests Asan (@($own) + $regressionTests) }
  Gate regressions {
    if (-not $regressionTests) { return @{ ok = $false; detail = 'patch.json lists no regression_tests' } }
    WebTests Default $regressionTests
  }
  Gate performance {
    if (-not $meta.perf_benchmarks) { return @{ ok = $false; detail = 'patch.json lists no perf_benchmarks' } }
    # A coarse screen, not a benchmark: it runs on a PC that's also in use. Off and on runs alternate for
    # $PerfRounds rounds, each story's result is the median across rounds, and a suite fails only when its
    # geometric mean is more than $PerfThreshold slower with the feature on. A dedicated perf machine can tighten both.
    function Bench($suite, [bool]$on, [int]$round) {
      $dir = Join-Path ([IO.Path]::GetTempPath()) "incubator-perf-$Proposal-$suite-$on-$round"; Remove-Item -Recurse $dir -ErrorAction SilentlyContinue
      # Headless: telemetry can't find a foreground tab when nobody's desktop is showing the window.
      $browserArgs = '--headless=new' + $(if ($on) { " --enable-blink-features=$($meta.flag)" } else { '' })
      # Waits for the benchmark itself, with its output in files of its own: a browser left hanging can't hold a pipe open,
      # and one left from an earlier round may still hold that round's files.
      $p = Start-Process vpython3 -NoNewWindow -PassThru -RedirectStandardOutput "$dir-$PID.log" -RedirectStandardError "$dir-$PID.err" -ArgumentList `
        "tools/perf/run_benchmark $suite --browser=exact `"--browser-executable=$chrome`" `"--extra-browser-args=$browserArgs`" `"--output-dir=$dir`""
      $p.WaitForExit()
      # Each story writes artifacts/<run>/<story>/measurements.json: { measurements: { name: { unit, samples } } }.
      foreach ($file in Get-ChildItem $dir -Recurse -Filter measurements.json) {
        $story = $file.Directory.Name
        foreach ($m in (Get-Content $file.FullName -Raw | ConvertFrom-Json).measurements.PSObject.Properties) {
          [pscustomobject]@{ name = $m.Name; stories = $story; unit = $m.Value.unit
                             avg = ($m.Value.samples | Measure-Object -Average).Average }
        }
      }
    }    function Median($values) { $v = @($values | Sort-Object); if ($v.Count % 2) { $v[[int][math]::Floor($v.Count / 2)] } else { ($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2 } }
    $perfItems = [Collections.Generic.List[object]]::new()
    $failed = @(); $lines = foreach ($suite in $meta.perf_benchmarks) {
      $runs = @{}   # "name|story" -> @{ unit; off = @(); on = @() }
      for ($round = 1; $round -le $PerfRounds; $round++) {
        foreach ($on in $false, $true) {
          foreach ($row in Bench $suite $on $round) {
            if (-not [double]$row.avg) { continue }
            $key = "$($row.name)|$($row.stories)"
            if (-not $runs[$key]) { $runs[$key] = @{ unit = $row.unit; off = @(); on = @() } }
            $runs[$key][$(if ($on) { 'on' } else { 'off' })] += [double]$row.avg
          }
        }
      }
      $ratios = foreach ($key in $runs.Keys) {
        $r = $runs[$key]; if (-not $r.off -or -not $r.on) { continue }
        $ratio = (Median $r.on) / (Median $r.off)
        if ($r.unit -match '/s|score') { $ratio = 1 / $ratio }   # higher is better for rates and scores
        [pscustomobject]@{ story = $key.Split('|')[1]; ratio = $ratio }
        $perfItems.Add([ordered]@{ test = "$suite/$($key.Split('|')[1]) ($($key.Split('|')[0]))"
          status = $(if ($ratio - 1 -gt $PerfThreshold) { 'slower' } else { 'passed' })
          actual = "$([math]::Round(($ratio - 1) * 100, 1))%"; reason = $null; log = $null })
      }
      if (-not $ratios) { continue }
      $geomean = [math]::Exp((($ratios | ForEach-Object { [math]::Log($_.ratio) }) | Measure-Object -Sum).Sum / @($ratios).Count)
      $worst = $ratios | Sort-Object ratio -Descending | Select-Object -First 1
      if ($geomean - 1 -gt $PerfThreshold) { $failed += $suite }
      "$suite $([math]::Round(($geomean - 1) * 100, 1))% overall (slowest story $($worst.story) $([math]::Round(($worst.ratio - 1) * 100, 1))%)"
    }
    @{ ok = (-not $failed); detail = "$($lines -join '; '). Medians of $PerfRounds rounds on a shared PC; fails above $($PerfThreshold * 100)%."; items = @($perfItems) }
  }
  Gate review {
    $r = $meta.security_review
    @{ ok = [bool]$r.ok; detail = if ($r) { $r.notes } else { 'No security review recorded' } }
  }
} finally { Pop-Location }
$result
