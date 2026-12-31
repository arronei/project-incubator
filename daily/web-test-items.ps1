# Lists every test in one run_web_tests results folder (layout-test-results), for a patch's results page.
# Each item: test, status (passed, unexpected pass, failed, known failure, expected failure, skipped, unsteady), expected, actual, reason, log.
# unsteady: failed, then passed on a retry. Items that didn't pass also have signatures (what kinds of failure, from
# run_histories.json when the run wrote one), leaked (after a leak, the most of each kind of thing that an attempt left in memory), crashed_once (crashed or leaked on one attempt and not on another), listed
# (Chromium lists it as sometimes failing, and it didn't pass) and recheck (repeat-flaky.ps1 should look at it).
# reason says why a test didn't pass or didn't run when we know; log is an excerpt of what the test printed.
param([Parameter(Mandatory)][string]$Dir, [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'))
. "$PSScriptRoot/flaky.ps1"
$attempts = Read-Attempts "$Dir/run_histories.json"
$json = Get-Content "$Dir/full_results.json" -Raw
$results = $json.Substring($json.IndexOf('{'), $json.LastIndexOf('}') - $json.IndexOf('{') + 1) | ConvertFrom-Json
$expectations = foreach ($f in 'TestExpectations', 'NeverFixTests') {
  $comment = ''
  foreach ($line in Get-Content (Join-Path $Chromium "third_party/blink/web_tests/$f") -ErrorAction SilentlyContinue) {
    if ($line -match '^#') { $comment = $line.TrimStart('#', ' ') } elseif (-not $line.Trim()) { $comment = '' }
    elseif ($line -match '^(?:\S+\s+)*?(?:\[[^\]]*\]\s+)?([\w./-]+)\s+\[[^\]]*Skip[^\]]*\]') {
      [pscustomobject]@{ file = $f; path = $Matches[1]; line = $line.Trim(); comment = $comment } }
  }
}
function Excerpt($test) {
  # The most telling file first: crash and leak logs, then the text the test produced, then stderr without INFO lines.
  $base = Join-Path $Dir ($test -replace '\.[^./]+$', '')
  $labels = [ordered]@{ '-crash-log.txt' = 'Crash log'; '-leak-log.txt' = 'Leak log'; '-actual.txt' = 'Test output'; '-message.txt' = 'Message'; '-stderr.txt' = 'Error output' }
  foreach ($suffix in $labels.Keys) {
    # A test with an expected file, such as the listings of every property: what differs says more than the start of a long output.
    if ($suffix -eq '-actual.txt' -and (Test-Path "$base-diff.txt")) {
      $lines = @(Get-Content "$base-diff.txt" | Where-Object { $_ -match '^[-+]' -and $_ -notmatch '^(---|\+\+\+) ' -and $_.Substring(1).Trim() })
      if ($lines) { return "Differences from the expected output (- expected, + actual):`n" + (@($lines | Select-Object -First 40) -join "`n") + $(if ($lines.Count -gt 40) { "`n... and $($lines.Count - 40) more lines" }) }
    }
    if (Test-Path "$base$suffix") {
      $lines = @(Get-Content "$base$suffix" | Where-Object { $_.Trim() -and $_ -notmatch ':INFO:' } | Select-Object -First 15)
      if ($lines) { return "$($labels[$suffix]):`n" + ($lines -join "`n") }
    }
  }
  if (Test-Path "$base-diff.png") { 'The page looked different from its reference (see the -diff.png in the results folder).' }
}
function Walk($node, $path) {
  foreach ($p in $node.PSObject.Properties) {
    $test = "$path$($p.Name)"
    if ($p.Value.PSObject.Properties.Name -notcontains 'actual') { Walk $p.Value "$test/"; continue }
    $r = $p.Value; $runs = @($r.actual -split ' ')
    $status = if ($runs -notcontains 'PASS' -and $runs -contains 'SKIP') { 'skipped' }
      elseif ($r.is_unexpected -and -not ($runs | Where-Object { $_ -ne 'PASS' })) { 'unexpected pass' }
      elseif ($r.is_flaky -or ($r.is_unexpected -and $runs -contains 'PASS')) { 'unsteady' }
      elseif (-not $r.is_unexpected) { if ($runs -contains 'PASS') { 'passed' } else { 'expected failure' } }
      else { 'failed' }
    # A testharness test whose only non-passing subtests are PRECONDITION_FAILED couldn't be checked in this browser:
    # shown as skipped (couldn't be checked), never as a pass.
    $precond = $false
    if ($status -eq 'failed' -and -not ($runs | Where-Object { $_ -notin 'FAIL', 'TEXT' })) {
      $out = Join-Path $Dir (($test -replace '\.[^./]+$', '') + '-actual.txt')
      $bad = @(if (Test-Path $out) { Get-Content $out | Where-Object { $_ -match '^\[(FAIL|TIMEOUT|NOTRUN|PRECONDITION_FAILED)\]' } })
      if ($bad -and -not @($bad | Where-Object { $_ -notmatch '^\[PRECONDITION_FAILED\]' })) { $status = 'skipped'; $precond = $true }
    }
    # A crash, memory error or leak on any attempt is a failure, even if a retry passes.
    $tries = @($attempts[$test] | Where-Object { $_ })
    $crashes = if ($tries) { @($tries | Where-Object { $_.type -eq 'CRASH' -or $_.leak }).Count } else { @($runs | Where-Object { $_ -eq 'CRASH' }).Count }
    $crashedOnce = $crashes -gt 0 -and $crashes -lt $(if ($tries) { $tries.Count } else { $runs.Count }) -and $status -in 'unsteady', 'failed'
    if ($crashedOnce) { $status = 'failed' }
    # Neither Chromium's expectations nor a precondition say anything about leaks: a leak counts there too (2026-12-30).
    $leakToo = $status -in 'expected failure', 'skipped' -and @($tries | Where-Object leak).Count -gt 0
    if ($leakToo) { $status = 'failed'; $precond = $false }
    $listed = $status -eq 'expected failure' -and "$($r.expected)" -split ' ' -contains 'PASS'
    $reason = switch ($status) {
      'skipped' {
        $hit = $expectations | Where-Object { $test -eq $_.path -or $test.StartsWith($_.path.TrimEnd('/') + '/') } | Select-Object -First 1
        if ($precond) { "Couldn't be checked in Chrome here: every subtest that didn't pass had a failed precondition (PRECONDITION_FAILED)." }
        elseif ($test -match '-manual\.') { 'A manual test: it needs a person, so run_web_tests never runs it.' }
        elseif ($hit) { "Chromium's $($hit.file) skips it$(if ($hit.comment) { ": $($hit.comment)" }) (``$($hit.line)``)" }
        else { "Chromium's test expectations skip it on this platform." } }
      'expected failure' { "Chromium's test expectations already expect it to fail: $($r.expected)." }
      'unexpected pass' { "Passes with the patch; Chromium's test expectations say it fails ($($r.expected))." }
      'unsteady' { "$(if ($runs -contains 'PASS') { 'Failed, then passed when run again' } else { 'Gave different results when run again' }) ($($r.actual)). Not yet compared with the feature off." }
      'failed' { if ($leakToo) { "Leaked memory. Chromium's test expectations expect $($r.expected), but not a leak." } elseif ($crashedOnce) { "Crashed or leaked memory on one attempt ($($r.actual)). A retry that passes doesn't clear that." } elseif ($runs -contains 'TIMEOUT') { 'Timed out.' } elseif ($runs -contains 'CRASH') { 'Crashed.' } else { 'Failed.' } }
    }
    $item = [ordered]@{ test = $test; status = $status; expected = $r.expected; actual = $r.actual; reason = $reason
                log = if ($status -in 'failed', 'known failure', 'expected failure', 'unsteady') { Excerpt $test } }
    if ($status -notin 'passed', 'skipped', 'unexpected pass') {
      $item.signatures = @($tries.signature | Where-Object { $_ } | Select-Object -Unique)
      if ($most = Get-LargestLeak $tries) { $item.leaked = $most }
      $item.crashed_once = $crashedOnce; $item.listed = $listed; $item.recheck = $status -eq 'unsteady'
    }
    $item
  }
}
Walk $results.tests ''
