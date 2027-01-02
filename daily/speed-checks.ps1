# The speed checks of a computer that sends its results (tools/send-results.py), at night, on the build that build-test-send.ps1 made
# last. Written for Linux. Nothing is built, and nothing else should run on the computer meanwhile.
#
#   pwsh daily/speed-checks.ps1 -Label linux-1 [-Until 07:00] [-Suites css,dom] [-Proposals HTML/toasts] [-DryRun]
#
# It takes the patches of that build whose page has no speed result for the version that was built, and whose suites are all in
# -Suites: a patch's check is one result, so one computer measures all of its suites. It's the same check as everywhere else (gates.ps1).
# -Until     doesn't start a patch that wouldn't be done by then, going by how long its suites took here before. A time, or a day and a time
#            such as "2027-01-04 07:00".
# -Proposals only these, also when the page has a result already.
# -Hold      patches to leave out, for example one whose results mustn't be sent yet.
# -DryRun    measures, but sends nothing. Each result is kept, and no later run measures that version on that Chromium again.
# -SendKept  sends what was kept and measures nothing: all of it, or what -Proposals names, without what -Hold names.
#
# Three things it's strict about. A result isn't sent, and the patch gets its turn again another night:
# - when something else used the computer during the check (tools/watch-load.py);
# - when a story gave no number on both sides, for example because it ran out of time: it would count as measured, and it wasn't;
# - when the checkout moved.
# Blink's slowest stories need over 600 s in a build with debug checks on a slow computer, and the benchmark gives up then. While this
# runs, that limit is an hour, in the checkout's own copy, which is put back.
#
# Settings: as in build-test-send.ps1 ($INCUBATOR_CHROMIUM, $INCUBATOR_REPOS_DIR, $INCUBATOR_RUNS). It notes its steps
# for the private status page (step-record.ps1). -Then: what comes after the run, for that page, one or more texts with ; between them.
param([Parameter(Mandatory)][string]$Label, [string]$Until = '07:00', [string]$Suites = 'css,dom', [string]$Proposals, [string]$Hold, [string]$Then, [switch]$DryRun, [switch]$SendKept,
      [string]$Chromium = $env:INCUBATOR_CHROMIUM, [string]$Repos = $env:INCUBATOR_REPOS_DIR, [string]$Runs = ($env:INCUBATOR_RUNS ?? "$HOME/incubator-runs"))
$ErrorActionPreference = 'Stop'; $PSNativeCommandUseErrorActionPreference = $false
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/archived.ps1"
. "$PSScriptRoot/step-record.ps1"
$tools = "$PSScriptRoot/../tools"
if (-not $Chromium -or -not $Repos) { throw 'Set INCUBATOR_CHROMIUM and INCUBATOR_REPOS_DIR' }
$may = @($Suites -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { "blink_perf.$_" }); $only = @($Proposals -split '[,\s]+' | Where-Object { $_ })
$held = @($Hold -split '[,\s]+' | Where-Object { $_ })
foreach ($p in $only + $held) { if ($p -cnotmatch '^(HTML|CSS|JavaScript)/[a-z0-9][a-z0-9-]*$') { throw "$p should be a family and a proposal, such as HTML/toasts" } }
if ($Until -match '^\d{4}-\d\d-\d\d ') { $end = [datetime]::ParseExact($Until, 'yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture); if ($end -lt (Get-Date)) { throw "$Until is over" } }
elseif ($Until -match '^\d\d?:\d\d$') { $end = [datetime]::Today + [timespan]::Parse($Until); if ($end -lt (Get-Date)) { $end = $end.AddDays(1) } }
else { throw '-Until is a time such as 07:00, or a day and a time such as "2027-01-04 07:00"' }

# What was measured, sent or not: one file for each result, with what send-results.py has to know.
$kept = @(Get-ChildItem "$Runs/speed/*/*.kept.json" -ErrorAction Ignore | Sort-Object FullName | ForEach-Object { Get-Content $_ -Raw | ConvertFrom-Json | Add-Member path $_.FullName -PassThru })
function Send-Result($k) {
  $ran = if ($k.ran -is [datetime]) { $k.ran.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $k.ran }   # read from a file, it's a time
  python3 "$tools/send-results.py" --family $k.family --proposal $k.proposal --gates $k.gates --patch $k.patch --tested $k.tested --chromium $k.chromium --built-on $Label --ran $ran | Out-Host
  if ($LASTEXITCODE) { throw 'the result was not sent' }
  $k.sent = $true; $k | Select-Object * -ExcludeProperty path | ConvertTo-Json | Set-Content $k.path
}
if ($SendKept) {
  $bad = 0; $n = 0
  foreach ($k in $kept | Where-Object { -not $_.sent }) {
    $name = "$($k.family)/$($k.proposal)"; if (($only -and $name -cnotin $only) -or $name -cin $held) { continue }
    try { Send-Result $k; $n++ } catch { $bad++; "=== ${name}: $_" }
  }
  "Sent: $n"; exit [int][bool]$bad
}

$built = Get-ChildItem $Runs -Directory | Sort-Object Name -Descending | Where-Object { (Test-Path "$_/record.json") -and (Get-Content "$_/record.json" -Raw | ConvertFrom-Json).built } | Select-Object -First 1
if (-not $built) { throw "No build in $Runs" }
$run = $built.FullName; $record = Get-Content "$run/record.json" -Raw | ConvertFrom-Json
function Test-Build { (git -C $Chromium rev-parse HEAD) -eq $record.tree }
if (-not (Test-Build)) { throw "$Chromium isn't on the build of $run any more" }
$limit = "$Chromium/tools/perf/benchmarks/blink_perf.py"; $usual = "'testRunner.isDone', timeout=600)"; $longer = "'testRunner.isDone', timeout=3600)"
$before = [IO.File]::ReadAllText($limit)
if ($before.Contains($longer)) { $before = $before.Replace($longer, $usual); [IO.File]::WriteAllText($limit, $before) }   # left by a run that was killed
if (-not $before.Contains($usual)) { throw "$limit has another time limit now; look at it first" }
if (git -C $Chromium status --porcelain --untracked-files=no --ignore-submodules=all) { throw "$Chromium has uncommitted changes" }
$env:INCUBATOR_STACK = "$run/stack.json"; $env:INCUBATOR_ATTEMPTS = "$Runs/attempts"

# How long each suite took here, in minutes. Before the first time, a careful guess.
$timesFile = "$Runs/speed-times.json"; $times = if (Test-Path $timesFile) { Get-Content $timesFile -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
$work = @(foreach ($p in $record.patches) {
  $name = "$($p.family)/$($p.proposal)"; $repo = "$Repos/$($p.family)-Additions"
  if (($only -and $name -cnotin $only) -or $name -cin $held) { continue }
  if (-not $script:fetched) { $script:fetched = @{} }
  if (-not $script:fetched[$repo]) { git -C $repo fetch -q origin main; if ($LASTEXITCODE) { throw "Couldn't fetch $repo" }; $script:fetched[$repo] = $true }
  if (Test-Archived $repo $p.proposal) { continue }
  $mine = @((Get-Content "$run/$($p.proposal).meta.json" -Raw | ConvertFrom-Json).perf_benchmarks | Where-Object { $_ })
  if (-not $mine -or @($mine | Where-Object { $_ -notin $may })) { continue }
  $page = (Read-Git '-C', $repo, 'show', "origin/main:$($p.proposal)/patch/results.json") -join "`n"; $page = if ($page) { $page | ConvertFrom-Json -AsHashtable } else { @{} }
  $there = @($page.gates.performance, $page.attempt.gates.performance | Where-Object { $_ -and $_.patch_version -eq $p.patch_version -and $null -ne $_.ok })
  if ($there -and -not $only) { continue }
  if (-not $only -and @($kept | Where-Object { $_.family -eq $p.family -and $_.proposal -eq $p.proposal -and $_.patch_version -eq $p.patch_version -and $_.chromium -eq $record.chromium_revision })) { continue }
  [pscustomobject]@{ name = $name; p = $p; suites = $mine; minutes = ($mine | ForEach-Object { $times[$_] ?? 150 } | Measure-Object -Sum).Sum }
})
if (-not $work) { 'No speed check to run here.'; exit 0 }
$work = @($work | Sort-Object minutes, name)   # the short ones first: more patches done by morning

$left = $end - (Get-Date); $plan = @(foreach ($w in $work) { if ($w.minutes -le $left.TotalMinutes) { $left -= [timespan]::FromMinutes($w.minutes); [ordered]@{ name = "speed-$($w.p.proposal)"; label = "$($w.p.proposal): speed check"; minutes = [math]::Max(1, [int]$w.minutes) } } })
$folder = "$Runs/speed/$(Get-Date -Format yyyyMMdd-HHmmss)"; New-Item -ItemType Directory $folder | Out-Null
$bad = @()
Push-Location $Chromium
try {
  Start-StepRecord 'Speed checks' $Runs $plan ($Then -split '\s*;\s*')
  [IO.File]::WriteAllText($limit, $before.Replace($usual, $longer))
  foreach ($w in $work) {
    if ((Get-Date).AddMinutes($w.minutes) -gt $end) { "$($w.name): not tonight, it needs ~$([int]$w.minutes) min"; continue }
    $n = $w.p.proposal; $rc = 1; Write-StepStart "speed-$n" "${n}: speed check" $w.minutes
    try {
      $load = "$folder/$n.load.jsonl"
      $watch = Start-Process python3 -PassThru -NoNewWindow -ArgumentList "`"$tools/watch-load.py`"", '--mine', $PID, '--tree', "`"$Chromium`"", '--out', "`"$load`""
      $clock = [Diagnostics.Stopwatch]::StartNew()
      try {
        $gates = & "$PSScriptRoot/gates.ps1" -Proposal $n -Repo "$Repos/$($w.p.family)-Additions" -Chromium $Chromium -PatchFile "$run/$($w.p.file)" -MetaFile "$run/$n.meta.json" `
          -Base $record.chromium_revision -Skip 'works', 'memory', 'regressions', 'review'
      } finally { /bin/kill -TERM $watch.Id 2>$null; if (-not $watch.WaitForExit(30000)) { Stop-Process $watch } }
      $ended = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); $g = $gates.performance
      @{ performance = $g } | ConvertTo-Json -Depth 8 | Set-Content "$folder/$n.json"
      if ($null -eq $g.ok) { throw $g.detail }
      if (-not (Test-Build)) { throw 'the checkout moved during the check' }
      $none = @($g.items | Where-Object { $_.status -eq 'skipped' }); if ($none) { throw "not measured: $($none.test -join ', ')" }
      foreach ($s in $w.suites) { $times[$s] = [math]::Max(0.1, [math]::Round($(if ($w.suites.Count -eq 1) { $clock.Elapsed.TotalMinutes } else { $clock.Elapsed.TotalMinutes * ($times[$s] ?? 150) / $w.minutes }), 1)) }
      $times | ConvertTo-Json | Set-Content $timesFile
      $quiet = python3 "$tools/watch-load.py" --judge $load; if ($LASTEXITCODE) { throw "disturbed: $quiet" }
      "$($w.name): $($g.ok ? 'passed' : 'FAILED'), $($g.detail)"
      $k = [pscustomobject]@{ family = $w.p.family; proposal = $n; patch_version = $w.p.patch_version; gates = "$folder/$n.json"; patch = "$run/$($w.p.file)"
        tested = $record.tested.($w.p.family); chromium = $record.chromium_revision; ran = $ended; sent = $false; path = "$folder/$n.kept.json" }
      $k | Select-Object * -ExcludeProperty path | ConvertTo-Json | Set-Content $k.path
      if (-not $DryRun) { Send-Result $k }
      $rc = 0
    } catch { $bad += $w.name; "=== $($w.name): nothing sent, $_ ($folder/$n.json)" } finally { Write-StepEnd "speed-$n" $rc }
  }
} finally { [IO.File]::WriteAllText($limit, $before); Pop-Location; Stop-StepRecord }
if ($bad) { "Finished, but not for: $($bad -join ', ')"; exit 1 }
'Finished.'
