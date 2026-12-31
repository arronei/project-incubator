<#
.SYNOPSIS
  Runs one patch's speed check several times, to see how steady a computer's results are. It publishes nothing.
.DESCRIPTION
  The same measuring as the performance check in daily/gates.ps1 (off and on alternate, daily/speed.ps1 has the arithmetic), but with
  any Chrome, for example one that another computer built. Run it on a computer that does nothing else. Each round's measurements
  go in <Out>/<suite>-run<N>.json with the computer's load before the round, and the results in <Out>/summary.txt.
  Started again, it goes on with the runs that aren't there yet.
  -LeaveOut names stories (a regular expression) to run on neither side; the summary says so. A story that ran and gave no number is named too.
.EXAMPLE
  pwsh tools/speed-trial.ps1 -Chrome ~/speed/chrome -Chromium ~/src/chromium/src -Feature JsonEnctype -Suites blink_perf.dom -Out ~/speed/json-enctype
#>
param([Parameter(Mandatory)][string]$Chrome, [Parameter(Mandatory)][string]$Chromium, [Parameter(Mandatory)][string]$Feature,
      [Parameter(Mandatory)][string[]]$Suites, [Parameter(Mandatory)][string]$Out, [int]$Runs = 2, [int]$Rounds = 3, [double]$Threshold = 0.10, [string]$LeaveOut)
$ErrorActionPreference = 'Stop'
$Suites = @($Suites -split ',')   # `pwsh file.ps1 -Suites a,b` hands over one text
. "$PSScriptRoot/../daily/speed.ps1"
$Chrome = (Resolve-Path $Chrome).Path; $Out = (New-Item -ItemType Directory -Force $Out).FullName
if ($LeaveOut -match '[\s"]') { throw '-LeaveOut goes on a command line: no spaces or quotes' }
$leave = $(if ($LeaveOut) { ' "--story-filter-exclude=' + $LeaveOut + '"' })
function Say($text) { $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $text"; $line; Add-Content "$Out/summary.txt" $line }
Push-Location $Chromium
try {
  if ($LeaveOut) { Say "Left out on both sides: $LeaveOut" }
  foreach ($run in 1..$Runs) { foreach ($suite in $Suites) {
    $file = "$Out/$suite-run$run.json"; if (Test-Path $file) { continue }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $load = [Collections.Generic.List[string]]::new(); $none = [Collections.Generic.List[string]]::new()
    $rows = @(foreach ($round in 1..$Rounds) { foreach ($on in $false, $true) {
      $load.Add($(if (Test-Path /proc/loadavg) { (Get-Content /proc/loadavg).Split(' ')[0] }))
      $dir = "$Out/raw/$suite-run$run-$round-$on"; Remove-Item -Recurse -Force $dir -ErrorAction Ignore; New-Item -ItemType Directory -Force "$Out/raw" | Out-Null
      $browserArgs = '--headless=new' + $(if ($on) { " --enable-blink-features=$Feature" })
      $p = Start-Process vpython3 -NoNewWindow -PassThru -RedirectStandardOutput "$dir.log" -RedirectStandardError "$dir.err" -ArgumentList `
        "tools/perf/run_benchmark $suite --browser=exact `"--browser-executable=$Chrome`" `"--extra-browser-args=$browserArgs`" `"--output-dir=$dir`"$leave"
      $p.WaitForExit()
      # Telemetry's own list of what failed: such a story has no measurement, and nothing else would say so.
      foreach ($m in Select-String -Path "$dir.log", "$dir.err" -Pattern '\[\s+FAILED\s+\]\s+(\S+/\S+)' -ErrorAction Ignore) { $none.Add("$($m.Matches[0].Groups[1].Value) (round $round, $($on ? 'on' : 'off'))") }
      $these = @(Read-Speed $dir); if (-not $these) { throw "$suite gave no measurements, see $dir.err" }
      foreach ($row in $these) { $row | Add-Member -PassThru on $on | Add-Member -PassThru round $round }
    } })
    $r = Compare-Speed $suite $rows $Threshold
    if (-not $r) { throw "$suite gave nothing to compare" }
    @{ suite = $suite; feature = $Feature; minutes = [math]::Round($clock.Elapsed.TotalMinutes, 1); load = $load; left_out = $LeaveOut; no_number = @($none | Select-Object -Unique); overall = $r.overall; byRatio = $r.byRatio; failed = $r.failed; items = $r.items; rows = $rows } |
      ConvertTo-Json -Depth 8 -Compress | Set-Content "$file.new"
    Move-Item "$file.new" $file
    Say "run ${run}: $(if ($r.failed) { 'FAILED' } else { 'passed' }), $(Get-SpeedText $suite $r $Threshold); $(@($r.items | Where-Object status -eq 'slower').Count) of $($r.items.Count) stories over the limit; $([math]::Round($clock.Elapsed.TotalMinutes)) minutes; load before each round $($load -join ' ')$(if ($none.Count) { "; without a number: $(($none | Select-Object -Unique) -join ', ')" })"
  } }
  Say 'done'
} finally { Pop-Location }
