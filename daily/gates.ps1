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

  Returns an ordered table: gate -> @{ ok = $true|$false|$null; detail = '...'; minutes = <how long it took>; items = every test or story }. $null means the gate couldn't run.
#>
param(
  [Parameter(Mandatory)][string]$Proposal,
  [Parameter(Mandatory)][string]$Repo,        # the proposal repo, e.g. D:\GitHub\HTML-Additions
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
  [string[]]$Skip = @(),                       # e.g. 'performance' on the daily refresh of an unchanged patch
  [int]$PerfRounds = 3,
  [double]$PerfThreshold = 0.10                # 10% on a PC that's also in use; tighten on a dedicated perf machine
)
$meta = Get-Content "$Repo/$Proposal/patch/patch.json" -Raw | ConvertFrom-Json
$feature = @("--additional-driver-flag=--enable-blink-features=$($meta.flag)") +
  # patch.json "driver_flags": extra content_shell flags, such as turning off a test-only feature that Chrome doesn't
  # ship, so the web tests see the same platform as Chrome with only this feature on.
  @($meta.driver_flags | Where-Object { $_ } | ForEach-Object { "--additional-driver-flag=$_" })
$own = "wpt_internal/$Proposal"
$result = [ordered]@{}
$chrome = Join-Path $Chromium 'out' 'Default' $(if ($IsWindows) { 'chrome.exe' } else { 'chrome' })
function Gate($name, [scriptblock]$check) {
  if ($name -in $Skip) { return }
  $clock = [Diagnostics.Stopwatch]::StartNew()
  try { $result[$name] = & $check } catch { $result[$name] = @{ ok = $null; detail = "Couldn't run: $_" } }
  $result[$name].minutes = [math]::Round($clock.Elapsed.TotalMinutes, 1)
}
function WebTests($target, [string[]]$paths) {
  # run_web_tests exits with the number of unexpected results, crashes and leaks included.
  # ASan builds on Windows fail to start sandboxed child processes (ICU won't load), so they run unsandboxed, and with
  # a worker per core every ASan content_shell crashes at startup, so they run 8 at a time.
  $sandbox = if ($target -eq 'Asan' -and $IsWindows) { @('--additional-driver-flag=--no-sandbox', '--child-processes=8') } else { @() }
  # Never read an earlier run's results: clear them, and wait for any other web test run (they share server ports).
  Remove-Item -Recurse -Force "out/$target/layout-test-results" -ErrorAction SilentlyContinue
  do {
    $out = vpython3 third_party/blink/tools/run_web_tests.py -t $target --no-show-results --enable-leak-detection @feature @sandbox @paths 2>&1 | Out-String
    $busy = $out -match 'holding the OS lock'
    if ($busy) { Start-Sleep 60 }
  } while ($busy)
  if (-not (Test-Path "out/$target/layout-test-results/full_results.json")) { throw "run_web_tests didn't run: $(($out -split "`n" | Select-Object -Last 3) -join ' ')" }
  $exit = $LASTEXITCODE
  $summary = ($out -split "`n" | Where-Object { $_ -match 'tests ran as expected|unexpected' } | Select-Object -Last 1)
  # Every test, with why it didn't pass or didn't run, for the patch's results page (daily/web-test-items.ps1).
  # Tests that also fail on this machine without any patch (config/known-failures.txt) don't count against a patch.
  $items = @(& "$PSScriptRoot/web-test-items.ps1" -Dir "out/$target/layout-test-results" -Chromium $Chromium)
  $known = @($items | Where-Object status -eq 'known failure')
  $new = @($items | Where-Object status -eq 'failed')
  # The patch's own tests (wpt_internal/<proposal>) fail with the feature off by design, so they're never excused.
  $others = @($new | Where-Object { $_.test -notlike "wpt_internal/$Proposal/*" })
  if ($others) {
    # Rerun just those tests with the feature off, in the same build: a test that fails either way isn't caused by
    # the feature (screenshot tests whose baselines don't match this PC, other patches in a combined build).
    $offDir = "out/$target/feature-off"   # run_web_tests writes into <dir>/layout-test-results
    Remove-Item -Recurse -Force "$offDir/layout-test-results" -ErrorAction SilentlyContinue
    # Turn the feature off explicitly: content_shell runs experimental features, and the umbrella switch implies it.
    vpython3 third_party/blink/tools/run_web_tests.py -t $target --no-show-results --enable-leak-detection @sandbox "--results-directory=$offDir" `
      "--additional-driver-flag=--disable-blink-features=$($meta.flag),HTMLAdditions,CSSAdditions" `
      @($others | ForEach-Object test) 2>&1 | Out-Null
    $off = @{}
    foreach ($i in @(& "$PSScriptRoot/web-test-items.ps1" -Dir "$offDir/layout-test-results" -Chromium $Chromium)) { $off[$i.test] = $i.status }
    # The umbrella switches turn every proposal off at once, so a test that passes then may still be another patch's
    # in a combined build: rerun those with every proposal off but this one.
    $passOff = @($others | Where-Object { $off[$_.test] -notin 'failed', 'known failure' })
    $own = @{}
    if ($passOff) {
      $ownDir = "out/$target/feature-own"
      Remove-Item -Recurse -Force "$ownDir/layout-test-results" -ErrorAction SilentlyContinue
      $drv = @($meta.driver_flags | Where-Object { $_ })
      $feat = @($meta.flag) + @($drv | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
      vpython3 third_party/blink/tools/run_web_tests.py -t $target --no-show-results --enable-leak-detection @sandbox "--results-directory=$ownDir" `
        '--additional-driver-flag=--disable-blink-features=HTMLAdditions,CSSAdditions' `
        "--additional-driver-flag=--enable-blink-features=$(($feat | Select-Object -Unique) -join ',')" `
        @($drv | Where-Object { $_ -notlike '--enable-blink-features=*' } | ForEach-Object { "--additional-driver-flag=$_" }) `
        @($passOff | ForEach-Object test) 2>&1 | Out-Null
      foreach ($i in @(& "$PSScriptRoot/web-test-items.ps1" -Dir "$ownDir/layout-test-results" -Chromium $Chromium)) { $own[$i.test] = $i.status }
    }
    foreach ($i in $others) {
      if ($off[$i.test] -in 'failed', 'known failure') {
        $i.status = 'known failure'; $i.reason = 'Also fails with every proposal feature turned off in this build, so no proposal caused it.'
      } elseif ($own[$i.test] -in 'passed', 'expected failure', 'flaky') {
        $i.status = 'known failure'; $i.reason = 'Passes with only this feature on, and with every proposal feature off: another proposal in the combined build causes it.'
      }
    }
    $new = @($items | Where-Object status -eq 'failed')
    $known = @($items | Where-Object status -eq 'known failure')
  }
  $detail = "$summary".Trim() + $(if ($known) { " $($known.Count) of them also fail without the feature." } else { '' })
  if ($new) { $detail += ' New failures: ' + ($new.test -join ', ') }
  @{ ok = ($exit -eq 0 -or -not $new); detail = $detail; items = $items }
}

Push-Location $Chromium
try {
  Gate works {
    if (-not (Test-Path "$Repo/tools/run-tests.mjs")) {
      # CSS-Additions has no Chrome test runner: its tests are WPT reftests and testharness pages that the patch
      # copies into wpt_internal/<proposal>, so the web tests are the proposal's tests.
      $own = WebTests Default $own
      $ran = @($own.items | Where-Object { $_.status -ne 'skipped' })
      $ok = @($ran | Where-Object { $_.status -in 'passed', 'expected failure' })
      return @{ ok = ($ran.Count -gt 0 -and $own.ok); detail = "web_tests (the proposal's tests and the patch's own): $($own.detail)"
                passed = $ok.Count; total = $ran.Count; items = $own.items }
    }
    $env:CHROME = $chrome; $drv = @($meta.driver_flags | Where-Object { $_ })
  $feat = @($meta.flag) + @($drv | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
  $env:CHROME_ARGS = (@("--enable-blink-features=$(($feat | Select-Object -Unique) -join ',')") + @($drv | Where-Object { $_ -notlike '--enable-blink-features=*' })) -join ' '
    # A proposal test that hangs (a page that never finishes) would stall every check after it: give up after 5 minutes.
$job = Start-ThreadJob { node "$using:Repo/tools/run-tests.mjs" $using:Proposal 2>&1 | Out-String }
if (Wait-Job $job -Timeout 1200) { $out = Receive-Job $job } else {
  Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object CommandLine -match "run-tests\.mjs.*\b$([regex]::Escape($Proposal))\b" |
    ForEach-Object { taskkill /T /F /PID $_.ProcessId | Out-Null }
  $out = Receive-Job $job; $out += "`nTimed out after 20 minutes."
}
Remove-Job $job -Force
    if ($out -match 'Target crashed') {
      $own = WebTests Default $own
      return @{ ok = $false; detail = "The page crashed while running the proposal's tests. web_tests: $($own.detail)"; passed = 0; total = 0
                items = @([ordered]@{ test = "$Proposal/tests"; status = 'failed'; actual = 'CRASH'; reason = 'The renderer crashed.'
                                      log = ($out -split "`n" | Where-Object { $_ -match 'crash|Error' } | Select-Object -First 10) -join "`n" }) + @($own.items) }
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
    $own = WebTests Default $own
    @{ ok = ($total -gt 0 -and $passed -eq $total -and $own.ok); detail = "$passed/$total proposal tests; web_tests: $($own.detail)"
       passed = $passed; total = $total; items = @($items) + @($own.items) }
  }
  Gate memory { WebTests Asan (@($own) + @($meta.regression_tests)) }
  Gate regressions {
    if (-not $meta.regression_tests) { return @{ ok = $false; detail = 'patch.json lists no regression_tests' } }
    WebTests Default @($meta.regression_tests)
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
      vpython3 tools/perf/run_benchmark $suite --browser=exact --browser-executable=$chrome `
        "--extra-browser-args=$browserArgs" --output-dir=$dir | Out-Null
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
