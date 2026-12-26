# Invoke-TestRunner: one finished run of Chromium's run_web_tests.py, for gates.ps1, fast-pass.ps1 and repeat-flaky.ps1.
# Run it in Chromium's src folder.

# Waits for run_web_tests itself, with its output in a file, not for its output pipe: a test browser that hangs on exit
# (Windows can't end it) keeps holding the pipe, which stalled whole batches. Such a browser is logged, never hidden.
# The arguments are joined with spaces, unquoted, so none may contain a space (a results folder with a space is refused).
function Start-TestRunner([string[]]$arguments, [string]$dir) {
  if ($arguments -match '\s') { throw "A run_web_tests argument has a space: $($arguments -match '\s')" }
  New-Item -ItemType Directory -Force $dir | Out-Null
  $t0 = Get-Date
  # A browser left from an earlier run in this folder may still hold that run's log, so then use another name.
  $log = "$dir/run_web_tests.log"; Remove-Item $log, "$log.err" -ErrorAction SilentlyContinue
  if ((Test-Path $log) -or (Test-Path "$log.err")) { $log = "$dir/run_web_tests-$($t0.ToString('yyyyMMdd-HHmmss')).log" }
  $p = Start-Process vpython3 -ArgumentList (@('third_party/blink/tools/run_web_tests.py') + $arguments) -NoNewWindow -PassThru -ErrorAction Stop `
    -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  # While it runs, note each test browser's flags: a browser that hangs on exit may no longer show them.
  $seen = @{}
  $browsers = { if ($IsWindows) { @(Get-CimInstance Win32_Process -Filter "Name='content_shell.exe'" -ErrorAction Stop | Where-Object { $_.CreationDate -ge $t0 -and $_.CommandLine -notmatch '--type=' }) } }
  while (-not $p.WaitForExit(15000)) {
    try { foreach ($c in & $browsers) { if ($c.CommandLine) { $seen[$c.ProcessId] = $c.CommandLine } } }
    catch { Write-Host "=== couldn't list the test browsers, will try again: $_" }   # never a reason to stop a good run
  }
  $out = (Get-Content $log, "$log.err" -Raw -ErrorAction SilentlyContinue) -join "`n"
  if ($out -match 'holding the OS lock') { return $out }   # another run's browsers aren't this run's
  try {
    $left = & $browsers
    if ($left) { Start-Sleep 30; $left = & $browsers }   # browsers that close normally are gone by now
    foreach ($c in $left) {
      $line = $c.CommandLine ?? $seen[$c.ProcessId]
      $suite = if ($line) { ([regex]::Matches($line, '--(enable|disable)-blink-features=\S+').Value -join ' ') } else { 'its flags are unknown' }
      $note = "=== test browser hung on exit: content_shell $($c.ProcessId), started $($c.CreationDate.ToString('s')), $suite. Run: $dir"
      Write-Host $note; Add-Content "$dir/hung-browsers.txt" $note
    }
  } catch { Write-Host "=== couldn't check for test browsers left running: $_" }
  $out
}

# Runs the tests, after any other web test run has finished (they share server ports), and returns the runner's output.
# Results are in $dir/layout-test-results, with every attempt in run_histories.json. Missing, old or incomplete results
# throw: they count as not run, never as passed.
function Invoke-TestRunner([string]$target, [string]$dir, [string[]]$arguments) {
  $res = "$dir/layout-test-results"
  # Without the two limits, the runner stops early after many failures, and its results are incomplete.
  $all = @('-t', $target, '--no-show-results', '--enable-leak-detection', '--exit-after-n-failures=1000000', '--exit-after-n-crashes-or-timeouts=1000000',
    "--results-directory=$dir", "--write-run-histories-to=$([IO.Path]::GetFullPath("$res/run_histories.json", $PWD.Path))") + $arguments
  Remove-Item -Recurse -Force $res -ErrorAction SilentlyContinue
  do {
    $start = Get-Date
    $out = Start-TestRunner $all $dir
    $busy = $out -match 'holding the OS lock'
    if ($busy) { Start-Sleep 60 }
  } while ($busy)
  $last = ($out -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' '
  foreach ($f in 'full_results.json', 'run_histories.json') {
    if (-not (Test-Path "$res/$f") -or (Get-Item "$res/$f").LastWriteTime -lt $start) { throw "run_web_tests didn't run to the end (no new $f): $last" }
  }
  $r = (Get-Content "$res/full_results.json" -Raw) -replace '^ADD_RESULTS\(|\);\s*$' | ConvertFrom-Json
  if (-not $r -or $r.interrupted) { throw "run_web_tests didn't run to the end: $last" }
  $out
}
