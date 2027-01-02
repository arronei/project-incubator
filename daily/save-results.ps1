# Saves a run of daily/gates.ps1 for one patch:
#   patch.json gates: each check's ok, detail and minutes (what the patch page's Checks table shows).
#   results.json: the same plus every test or story behind each check (items), for the results page (RESULTS.md).
# A published run replaces the checks it ran and keeps the others' last results (performance and memory don't rerun
# every day), also those of the last failed run when it was the same patch on the same Chromium. With -Attempt, the patch
# wasn't published: the run goes in results.json "attempt", shown above the published results, and patch.json is left alone.
# A failure on another system stays until the check passes there too (Join-Check in merge-results.ps1). -Compare: the run may
# be older than what's there, so their times and Chromium versions are compared; otherwise it's the latest.
param([Parameter(Mandatory)][string]$PatchDir, [Parameter(Mandatory)]$Gates, [string]$Revision, [string]$Ran = (Get-Date).ToUniversalTime().ToString('o'),
      [switch]$Attempt, [switch]$Compare)
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/received.ps1"
. "$PSScriptRoot/chromium-date.ps1"
. "$PSScriptRoot/merge-results.ps1"
$given = $PSBoundParameters.ContainsKey('Ran')
function Save($path, $value) {
  [IO.File]::WriteAllText($path, (($value | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}
$file = "$PatchDir/results.json"
$results = if (Test-Path $file) { Get-Content $file -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{ gates = [ordered]@{} } }
$run = [ordered]@{}; $here = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }
foreach ($g in $Gates.Keys) {
  $run[$g] = [ordered]@{ ok = $Gates[$g].ok; detail = $Gates[$g].detail; minutes = $Gates[$g].minutes
                         summary = $Gates[$g].summary   # what the test runner said, for rewriting detail (repeat-flaky.ps1)
                         patch_version = $Gates[$g].patch_version   # which patch it was (Get-PatchVersion in flaky.ps1)
                         platform = $Gates[$g].platform ?? $here   # where the tests ran
                         ran = $(if ($given) { $Ran } else { $Gates[$g].ran ?? $Ran }); chromium_revision = $Revision; items = @($Gates[$g].items | Where-Object { $_ }) }
  if ($Gates[$g].suites) { $run[$g].suites = @($Gates[$g].suites) }   # the speed check's totals as numbers (speed.ps1)
  if ($Gates[$g].chromium_fixes) { $run[$g].chromium_fixes = @($Gates[$g].chromium_fixes) }   # fixes for Chromium's own bugs in the build (config/chromium-fixes)
  if ($Gates[$g].judged) { $run[$g].judged = $Gates[$g].judged }   # when its tests were repeated, if they were
  if ($Gates[$g].corrected) { $run[$g].corrected = $Gates[$g].corrected }   # why it took the place of a wrong result of the same run (publish-results.ps1)
}
# What's kept of two results of one check, unless they're known to be for different versions of the patch.
function Join($there, $new, [switch]$Strict) {
  if (-not $there -or ($there.patch_version -ne $new.patch_version -and ($Strict -or ($there.patch_version -and $new.patch_version)))) { return @{ gate = $new; from = 'New' } }
  Join-Check $there $new -Latest:(-not $Compare)
}
if ($Attempt) {
  # The last failed run's other checks stay when it was the same patch on the same Chromium: most nights only its own tests run.
  # So do its failures on an older Chromium, and on another system.
  $last = $results.attempt
  $version = @($Gates.Values.patch_version | Where-Object { $_ })[0]
  foreach ($g in @($last.gates.Keys | Where-Object { $_ })) {
    $was = $last.gates[$g]; if (-not $version -or $was.patch_version -ne $version) { continue }
    if ($run.Contains($g)) { $run[$g] = (Join $was $run[$g] -Strict).gate }
    elseif ($last.chromium_revision -eq $Revision -or $was.ok -eq $false) { $run[$g] = $was }
  }
  $results.attempt = [ordered]@{ ran = $Ran; chromium_revision = $Revision; gates = $run }
} else {
  if (-not $results.gates) { $results.gates = [ordered]@{} }
  $moved = [ordered]@{}; $last = $results.attempt
  $version = @($Gates.Values.patch_version | Where-Object { $_ })[0]
  foreach ($g in @($run.Keys)) {
    if ($g -eq 'review') { $results.gates[$g] = $run[$g]; continue }
    $j = Join $results.gates[$g] $run[$g]; $kept = $j.from -eq 'There'; $built = $j.from -eq 'Built'
    if ($last.gates.$g -and $last.gates.$g.ok -eq $false -and $version) {
      $again = Join $last.gates[$g] $j.gate -Strict
      if ($again.from -ne 'New') { $built = $true }
      $j = $again
    }
    $results.gates[$g] = $j.gate
    if ($built) { $moved[$g] = $j.gate }   # neither the run nor what patch.json has
    elseif ($kept) { $moved[$g] = $null }   # patch.json keeps what it has
  }
  # Other checks of the last failed run stay too, when its own tests now pass: the same patch version, on the same Chromium or failed.
  if ($last -and $Gates.works.ok -and $version) {
    foreach ($g in @($last.gates.Keys)) {
      $was = $last.gates[$g]
      if ($run.Contains($g) -or $was.patch_version -ne $version) { continue }
      if ($was.ok -eq $false) { $results.gates[$g] = $moved[$g] = (Join $results.gates[$g] $was -Strict).gate }
      elseif ($last.chromium_revision -eq $Revision) { $results.gates[$g] = $moved[$g] = $was }
    }
  }
  if ($Gates.works) { $results.Remove('attempt') }   # only a run of the patch's own tests takes a failed one's place
  $meta = Get-Content "$PatchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  if (-not $meta.gates) { $meta.gates = [ordered]@{} }
  foreach ($g in $Gates.Keys) {
    if ($moved.Contains($g)) {
      if (-not $moved[$g]) { if ($meta.gates[$g]) { foreach ($k in 'ok', 'detail') { $meta.gates[$g][$k] = $results.gates[$g][$k] } } else { $moved[$g] = $results.gates[$g] } }
      continue
    }
    $meta.gates[$g] = [ordered]@{ ok = $Gates[$g].ok; detail = $Gates[$g].detail; minutes = $Gates[$g].minutes }
    if ($g -ne 'review') { $meta.gates[$g].platform = $run[$g].platform }
    foreach ($k in 'passed', 'total') { if ($null -ne $Gates[$g].$k) { $meta.gates[$g][$k] = $Gates[$g].$k } }
    if ($run[$g].suites) { $meta.gates[$g].suites = $run[$g].suites }
  }
  foreach ($g in $moved.Keys) { if ($moved[$g]) { $meta.gates[$g] = Get-PageGate $moved[$g] } }
  if ($Gates.works.ok -and $results.gates.works.ok -eq $false) { $meta.verified = $null }   # passed here, but still failing on another system
  Save "$PatchDir/patch.json" $meta
}
Save $file $results
