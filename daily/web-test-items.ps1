# Lists every test in one run_web_tests results folder (layout-test-results), for a patch's results page.
# Each item: test, status (passed, unexpected pass, failed, known failure, expected failure, skipped, flaky), expected, actual, reason, log.
# reason says why a test didn't pass or didn't run when we know; log is an excerpt of what the test printed.
param([Parameter(Mandatory)][string]$Dir, [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'))
$known = @{}   # config/known-failures.txt: one test per line; the comment above a group of tests is its reason.
$why = 'Fails on this PC without any patch.'
foreach ($line in Get-Content "$PSScriptRoot/../config/known-failures.txt" -ErrorAction SilentlyContinue) {
  if ($line -match '^\s*#\s*(\d{4}-\d\d-\d\d:.*)') { $why = "Fails on this PC without any patch (checked $($Matches[1].Trim()))" }
  elseif ($line.Trim() -and $line -notmatch '^\s*#') { $known[$line.Trim()] = $why }
}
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
  $labels = [ordered]@{ '-crash-log.txt' = 'Crash log'; '-leak-log.txt' = 'Leak log'; '-actual.txt' = 'Test output'; '-stderr.txt' = 'Error output' }
  foreach ($suffix in $labels.Keys) {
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
      elseif ($r.is_flaky -or ($r.is_unexpected -and $runs -contains 'PASS')) { 'flaky' }
      elseif (-not $r.is_unexpected) { if ($runs -contains 'PASS') { 'passed' } else { 'expected failure' } }
      elseif ($known[$test]) { 'known failure' } else { 'failed' }
    # A testharness test whose only non-passing subtests are PRECONDITION_FAILED couldn't be checked in this browser:
    # shown as skipped (couldn't be checked), never as a pass.
    $precond = $false
    if ($status -eq 'failed' -and -not ($runs | Where-Object { $_ -notin 'FAIL', 'TEXT' })) {
      $out = Join-Path $Dir (($test -replace '\.[^./]+$', '') + '-actual.txt')
      $bad = @(if (Test-Path $out) { Get-Content $out | Where-Object { $_ -match '^\[(FAIL|TIMEOUT|NOTRUN|PRECONDITION_FAILED)\]' } })
      if ($bad -and -not @($bad | Where-Object { $_ -notmatch '^\[PRECONDITION_FAILED\]' })) { $status = 'skipped'; $precond = $true }
    }
    $reason = switch ($status) {
      'known failure' { $known[$test] }
      'skipped' {
        $hit = $expectations | Where-Object { $test -eq $_.path -or $test.StartsWith($_.path.TrimEnd('/') + '/') } | Select-Object -First 1
        if ($precond) { "Couldn't be checked in Chrome here: every subtest that didn't pass had a failed precondition (PRECONDITION_FAILED)." }
        elseif ($test -match '-manual\.') { 'A manual test: it needs a person, so run_web_tests never runs it.' }
        elseif ($hit) { "Chromium's $($hit.file) skips it$(if ($hit.comment) { ": $($hit.comment)" }) (``$($hit.line)``)" }
        else { "Chromium's test expectations skip it on this platform." } }
      'expected failure' { "Chromium's test expectations already expect it to fail: $($r.expected)." }
      'unexpected pass' { "Passes with the patch; Chromium's test expectations say it fails ($($r.expected))." }
      'flaky' { "Passed on a retry: $($r.actual)." }
      'failed' { if ($runs -contains 'TIMEOUT') { 'Timed out.' } elseif ($runs -contains 'CRASH') { 'Crashed.' } else { 'Failed.' } }
    }
    [ordered]@{ test = $test; status = $status; expected = $r.expected; actual = $r.actual; reason = $reason
                log = if ($status -in 'failed', 'known failure', 'expected failure', 'flaky') { Excerpt $test } }
  }
}
Walk $results.tests ''
