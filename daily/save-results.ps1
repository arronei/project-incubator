# Saves a run of daily/gates.ps1 for one patch:
#   patch.json gates: each check's ok, detail and minutes (what the patch page's Checks table shows).
#   results.json: the same plus every test or story behind each check (items), for the results page (RESULTS.md).
# A published run replaces the checks it ran and keeps the others' last results (performance and memory don't rerun
# every day), also those of the last failed run when it was the same patch on the same Chromium. With -Attempt, the patch
# wasn't published: the run goes in results.json "attempt", shown above the published results, and patch.json is left alone.
param([Parameter(Mandatory)][string]$PatchDir, [Parameter(Mandatory)]$Gates, [string]$Revision, [string]$Ran = (Get-Date).ToUniversalTime().ToString('o'),
      [switch]$Attempt)
. "$PSScriptRoot/flaky.ps1"
$proposal = Split-Path (Split-Path ([IO.Path]::GetFullPath($PatchDir, $PWD.Path).TrimEnd('/', '\'))) -Leaf
function Save($path, $value) {
  [IO.File]::WriteAllText($path, (($value | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}
$file = "$PatchDir/results.json"
$results = if (Test-Path $file) { Get-Content $file -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{ gates = [ordered]@{} } }
$run = [ordered]@{}
foreach ($g in $Gates.Keys) {
  $run[$g] = [ordered]@{ ok = $Gates[$g].ok; detail = $Gates[$g].detail; minutes = $Gates[$g].minutes
                         summary = $Gates[$g].summary   # what the test runner said, for rewriting detail (repeat-flaky.ps1)
                         patch_version = $Gates[$g].patch_version   # which patch it was (Get-PatchVersion in flaky.ps1)
                         ran = $Ran; chromium_revision = $Revision; items = @($Gates[$g].items | Where-Object { $_ }) }
}
if ($Attempt) {
  # The last failed run's other checks stay when it was the same patch on the same Chromium: most nights only its own tests run.
  $last = $results.attempt
  if ($last -and $last.chromium_revision -eq $Revision) {
    $version = @($Gates.Values.patch_version | Where-Object { $_ })[0]
    foreach ($g in @($last.gates.Keys)) { if (-not $run.Contains($g) -and $version -and $last.gates[$g].patch_version -eq $version) { $run[$g] = $last.gates[$g] } }
  }
  Set-MemoryMismatches $run $proposal | Out-Null
  $results.attempt = [ordered]@{ ran = $Ran; chromium_revision = $Revision; gates = $run }
} else {
  if (-not $results.gates) { $results.gates = [ordered]@{} }
  foreach ($g in $run.Keys) { $results.gates[$g] = $run[$g] }
  # Other checks of the last failed run stay too, when its own tests now pass: the same patch version on the same Chromium.
  $moved = [ordered]@{}; $last = $results.attempt
  $version = @($Gates.Values.patch_version | Where-Object { $_ })[0]
  if ($last -and $Gates.works.ok -and $version -and $last.chromium_revision -eq $Revision) {
    foreach ($g in @($last.gates.Keys)) {
      if (-not $run.Contains($g) -and $last.gates[$g].patch_version -eq $version) { $results.gates[$g] = $moved[$g] = $last.gates[$g] }
    }
  }
  $results.Remove('attempt')
  $meta = Get-Content "$PatchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  if (-not $meta.gates) { $meta.gates = [ordered]@{} }
  foreach ($g in $Gates.Keys) {
    $meta.gates[$g] = [ordered]@{ ok = $Gates[$g].ok; detail = $Gates[$g].detail; minutes = $Gates[$g].minutes }
    foreach ($k in 'passed', 'total') { if ($null -ne $Gates[$g].$k) { $meta.gates[$g][$k] = $Gates[$g].$k } }
  }
  foreach ($g in $moved.Keys) { $meta.gates[$g] = [ordered]@{ ok = $moved[$g].ok; detail = $moved[$g].detail; minutes = $moved[$g].minutes } }
  # A new regressions check can also change what counts in the memory check, whichever of the two ran now.
  if ((Set-MemoryMismatches $results.gates $proposal) -and $meta.gates.memory) { $meta.gates.memory.ok = $results.gates.memory.ok; $meta.gates.memory.detail = $results.gates.memory.detail }
  Save "$PatchDir/patch.json" $meta
}
Save $file $results
