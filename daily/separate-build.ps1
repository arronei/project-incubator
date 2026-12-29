# Builds and checks one patch on its own, for the proposals in config/separate-builds.txt (they never join the
# all-patches build). Applies <proposal>/patch/<proposal>.patch (plus any patches in patch.json "depends_on") to the
# given Chromium revision, builds out\Default (and out\Asan unless -SkipAsan), runs daily/gates.ps1, and saves the
# results to the patch page the same way run.ps1 does. Commit and push the proposal repo yourself afterwards.
param(
  [Parameter(Mandatory)][string]$Proposal,
  [Parameter(Mandatory)][string]$Repo,                 # e.g. D:\src\pub\HTML-Additions
  [string]$Family = ((Split-Path $Repo -Leaf) -replace '-Additions$'),
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\chromium\src'),
  [string]$Revision = (git -C ($env:INCUBATOR_CHROMIUM ?? 'D:\src\chromium\src') rev-parse main),   # not HEAD: that's the last build's stack
  [switch]$SkipAsan
)
$ErrorActionPreference = 'Stop'
# A hold file stops queued separate builds, so the full build can go first when it's ready.
if (Test-Path D:\src\.tmp\hold-separate) { throw "held: D:\src\.tmp\hold-separate exists" }
. "$PSScriptRoot/archived.ps1"
if (Test-Archived $Repo $Proposal) { throw "$Proposal is archived" }
function Invoke-Git { git @args; if ($LASTEXITCODE) { throw "git $args failed" } }
$patchDir = Join-Path $Repo "$Proposal/patch"
$meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
$files = @(foreach ($d in @($meta.depends_on | Where-Object { $_ })) {
  Get-ChildItem (Split-Path $Repo) -Recurse -Depth 3 -Filter "$d.patch" | Select-Object -First 1 -ExpandProperty FullName }) +
  (Join-Path $patchDir "$Proposal.patch")
Push-Location $Chromium
try {
  # Moves the checkout straight from the last build's stack to this one, so only files that differ compile again.
  $local = @(if ($IsWindows) { Get-ChildItem "$PSScriptRoot/../config/local-tree/*.diff" | ForEach-Object { '--local'; $_.FullName } })   # as run.ps1
  python3 "$PSScriptRoot/../tools/stack-tree.py" make --base $Revision @local @files | Out-Null
  if ($LASTEXITCODE) { throw "$Proposal doesn't apply on $($Revision.Substring(0,10))" }
  python3 "$PSScriptRoot/../tools/stack-tree.py" switch | Out-Host
  if ($LASTEXITCODE) { throw "The Chromium checkout has uncommitted changes" }
  & "$PSScriptRoot/move-locked.ps1" -Out out/Default | Out-Host   # files a frozen test browser holds
  autoninja -C out/Default chrome blink_tests | Out-Host
  $built = -not $LASTEXITCODE
  $skip = @()
  if ($built -and -not $SkipAsan) { & "$PSScriptRoot/move-locked.ps1" -Out out/Asan | Out-Host; autoninja -C out/Asan blink_tests -j 16 | Out-Host; if ($LASTEXITCODE) { $skip += 'memory' } } elseif ($SkipAsan) { $skip += 'memory' }
  $now = (Get-Date).ToUniversalTime().ToString('o')
  if (-not $built) {
    $gates = [ordered]@{ works = @{ ok = $false; detail = "Doesn't build on Chromium $($Revision.Substring(0,10))"; minutes = 0 } }
    & "$PSScriptRoot/save-results.ps1" -PatchDir $patchDir -Gates $gates -Revision $Revision -Ran $now -Attempt
    $meta.builds = $false
  } else {
    $gates = & "$PSScriptRoot/gates.ps1" -Proposal $Proposal -Repo $Repo -Chromium $Chromium -Skip $skip
    $meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
    $meta.applies = $true; $meta.builds = $true; $meta.chromium_revision = $Revision
    if ($gates.works.total) { $meta.tests = [ordered]@{ passed = $gates.works.passed; total = $gates.works.total } }
    if ($gates.works.ok) { $meta.verified = $now }
    [IO.File]::WriteAllText("$patchDir/patch.json", (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
    & "$PSScriptRoot/save-results.ps1" -PatchDir $patchDir -Gates $gates -Revision $Revision -Ran $now -Attempt:(-not $gates.works.ok)
  }
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $patchDir -Proposal $Proposal -Family $Family
  $gates.Keys | ForEach-Object { "{0,-12} {1,-6} {2}" -f $_, $gates[$_].ok, $gates[$_].detail }
} finally { Pop-Location }
