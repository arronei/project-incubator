<#
.SYNOPSIS
  The checks a proposal's patch must pass before it's published. Run in Chromium's src folder with the patch applied
  and both builds current: out\Default (chrome, blink_tests) and out\Asan (blink_tests).

  works        The proposal's own tests pass in Chrome with only this feature turned on, plus the patch's
               web_tests in wpt_internal/<proposal>.
  memory       The same web_tests under AddressSanitizer: no crash, use-after-free, overflow or leak.
  regressions  The web_tests folders the patch lists in patch.json "regression_tests" show no new failures,
               with the feature turned on.
  performance  The blink_perf suites in patch.json "perf_benchmarks" are no more than 3% slower with the feature
               on than off, in the same build.
  review       patch.json "security_review" says ok: the writer's review against Chromium's security guidelines.

  Returns an ordered table: gate -> @{ ok = $true|$false|$null; detail = '...'; minutes = <how long it took> }. $null means the gate couldn't run.
#>
param(
  [Parameter(Mandatory)][string]$Proposal,
  [Parameter(Mandatory)][string]$Repo,        # the proposal repo, e.g. D:\GitHub\HTML-Additions
  [string]$Chromium = 'D:\src\Chromium\src',
  [string[]]$Skip = @()                        # e.g. 'performance' on the daily refresh of an unchanged patch
)
$meta = Get-Content "$Repo/$Proposal/patch/patch.json" -Raw | ConvertFrom-Json
$feature = "--additional-driver-flag=--enable-blink-features=$($meta.flag)"
$own = "wpt_internal/$Proposal"
$result = [ordered]@{}
function Gate($name, [scriptblock]$check) {
  if ($name -in $Skip) { return }
  $clock = [Diagnostics.Stopwatch]::StartNew()
  try { $result[$name] = & $check } catch { $result[$name] = @{ ok = $null; detail = "Couldn't run: $_" } }
  $result[$name].minutes = [math]::Round($clock.Elapsed.TotalMinutes, 1)
}
function WebTests($target, [string[]]$paths) {
  # run_web_tests exits with the number of unexpected results, crashes and leaks included.
  $out = vpython3 third_party/blink/tools/run_web_tests.py -t $target --no-show-results --enable-leak-detection $feature @paths 2>&1 | Out-String
  $summary = ($out -split "`n" | Where-Object { $_ -match 'tests ran as expected|unexpected' } | Select-Object -Last 1)
  @{ ok = ($LASTEXITCODE -eq 0); detail = "$summary".Trim() }
}

Push-Location $Chromium
try {
  Gate works {
    $env:CHROME = "$Chromium\out\Default\chrome.exe"; $env:CHROME_ARGS = "--enable-blink-features=$($meta.flag)"
    $out = node "$Repo/tools/run-tests.mjs" $Proposal 2>&1 | Out-String
    if ($out -notmatch '(\d+)/(\d+) subtests passed') { throw 'no test results' }
    $passed = [int]$Matches[1]; $total = [int]$Matches[2]
    $own = WebTests Default $own
    @{ ok = ($total -gt 0 -and $passed -eq $total -and $own.ok); detail = "$passed/$total proposal tests; web_tests: $($own.detail)"
       passed = $passed; total = $total }
  }
  Gate memory { WebTests Asan (@($own) + @($meta.regression_tests)) }
  Gate regressions {
    if (-not $meta.regression_tests) { return @{ ok = $false; detail = 'patch.json lists no regression_tests' } }
    WebTests Default @($meta.regression_tests)
  }
  Gate performance {
    if (-not $meta.perf_benchmarks) { return @{ ok = $false; detail = 'patch.json lists no perf_benchmarks' } }
    # ponytail: 3% on a single run is noisy; repeat runs or use pinpoint-style stats if it flaps.
    function Bench($suite, [bool]$on) {
      $dir = Join-Path $env:TEMP "incubator-perf-$Proposal-$suite-$on"; Remove-Item -Recurse $dir -ErrorAction SilentlyContinue
      $extra = if ($on) { @("--extra-browser-args=--enable-blink-features=$($meta.flag)") } else { @() }
      vpython3 tools/perf/run_benchmark $suite --browser=exact --browser-executable=out\Default\chrome.exe `
        --output-format=csv --output-dir=$dir @extra | Out-Null
      Import-Csv (Get-ChildItem $dir -Filter *.csv -Recurse | Select-Object -First 1).FullName
    }
    $worst = 0; $lines = foreach ($suite in $meta.perf_benchmarks) {
      $off = Bench $suite $false; $on = Bench $suite $true
      foreach ($row in $on) {
        $base = $off | Where-Object { $_.name -eq $row.name -and $_.stories -eq $row.stories } | Select-Object -First 1
        if (-not $base -or -not [double]$base.avg) { continue }
        $change = ([double]$row.avg - [double]$base.avg) / [double]$base.avg
        if ($row.unit -match '/s|score') { $change = -$change }   # higher is better for rates and scores
        if ($change -gt $worst) { $worst = $change; "$suite $($row.stories): $([math]::Round($change * 100, 1))% slower" }
      }
    }
    @{ ok = ($worst -le 0.03); detail = if ($lines) { @($lines)[-1] } else { 'No slowdown' } }
  }
  Gate review {
    $r = $meta.security_review
    @{ ok = [bool]$r.ok; detail = if ($r) { $r.notes } else { 'No security review recorded' } }
  }
} finally { Pop-Location }
$result
