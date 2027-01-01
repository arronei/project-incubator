# Publishes check results for patches built and tested outside the daily run (a Claude batch): saves each gates.ps1
# result (a JSON file per proposal: <ResultsDir>/<proposal>.json, plus any <proposal>.<gate>.json with later
# checks), marks the patch verified when its own tests pass, re-exports the patch, rewrites its pages, and commits.
# -BuildOnly marks patches that built (in a combined build) with no check results yet.
param([Parameter(Mandatory)][string[]]$Proposal, [string]$ResultsDir = 'D:\src\batch-results',
      [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'), [string]$Revision,
      [string[]]$Repos = $(if ($env:INCUBATOR_REPOS) { $env:INCUBATOR_REPOS -split ';' } else { @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions', 'D:\GitHub\JavaScript-Additions') }), [switch]$NoPush, [switch]$BuildOnly)
$ErrorActionPreference = 'Stop'
if (-not $Revision) { $Revision = git -C $Chromium rev-parse main }
. "$PSScriptRoot/archived.ps1"
$touched = @{}
foreach ($p in $Proposal) {
  $repo = $Repos | Where-Object { Test-Path (Join-Path $_ "$p/patch/patch.json") } | Select-Object -First 1
  if (Test-Archived $repo $p) { Write-Warning "$p is archived; not published"; continue }
  $family = (Split-Path $repo -Leaf) -replace '-Additions$'
  $dir = Join-Path $repo "$p/patch"
  # Later files win: <p>.json, then <p>.<anything>.json in name order.
  $gates = [ordered]@{}
  foreach ($f in @(Get-Item "$ResultsDir/$p.json" -ErrorAction SilentlyContinue) + @(Get-ChildItem "$ResultsDir/$p.*.json" | Sort-Object Name)) {
    $g = Get-Content $f -Raw | ConvertFrom-Json -AsHashtable
    foreach ($k in $g.Keys) { if ($null -ne $g[$k].ok -or -not $gates[$k]) { $gates[$k] = $g[$k]; $gates[$k].ran ??= $f.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ') } }   # the time of the run, not of publishing it
  }
  if (-not $gates.Count -and -not $BuildOnly) { Write-Warning "$p has no results"; continue }
  if ($gates.Count) { & "$PSScriptRoot/save-results.ps1" -PatchDir $dir -Gates $gates -Revision $Revision }
  $meta = Get-Content "$dir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  $meta.chromium_revision = $Revision; $meta.applies = $true; $meta.builds = $true
  if ($gates.works.ok) {
    if ($meta.gates.works.ok) { $meta.verified = $gates.works.ran }   # not while they still fail on another system
    $meta.tests = [ordered]@{ passed = $gates.works.passed; total = $gates.works.total }
  }
  [IO.File]::WriteAllText("$dir/patch.json", (($meta | ConvertTo-Json -Depth 6) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  git -C $Chromium format-patch -1 "--output=$dir/$p.patch" "incubator/$p" | Out-Null
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $dir -Proposal $p -Family $family
  $touched[$repo] += @($p)
}
$unsent = @()
foreach ($repo in $touched.Keys) {
  git -C $repo add README.md $($touched[$repo] | ForEach-Object { "$_/patch" })
  git -C $repo diff --cached --quiet
  if ($LASTEXITCODE -and -not $NoPush) {
    git -C $repo commit -q -m "Chromium patch results: $($touched[$repo] -join ', ')"
    try { & "$PSScriptRoot/sync-repo.ps1" -Repo $repo -Proposal $touched[$repo] } catch { $unsent += "$_"; Write-Warning "$_" }
  }
}

# Keep the dashboard in step with what was just published.
& "$PSScriptRoot/run.ps1" -DetectOnly -NoClaude | Out-Null
if ($unsent) { throw ($unsent -join '; ') }
