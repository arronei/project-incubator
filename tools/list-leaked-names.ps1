# Lists the excused failures of a test run that daily/flaky.ps1 may not excuse now, because their output with every proposal
# off names something that only a stacked patch declares (Get-LeakedNames). It only reads: nothing is run or published.
#
#   pwsh tools/list-leaked-names.ps1 -Results D:\src\.tmp\fast-run3 -Stack D:\src\.tmp\stack-versions.json -Base <commit>
#
# -Results  fast-pass.ps1's output folder, or one that holds several (run-full3.ps1's batches).
# -Stack    the list of the patches in that build, with their files (Save-Stack in flaky.ps1).
# -Base     the Chromium commit under the patches.
# -Since    leaves out results and output from before this time. Default: when the list in -Stack was written, which is just
#           before the build. Give the time that the build started if the list was written again later.
param([Parameter(Mandatory)][string]$Results, [Parameter(Mandatory)][string]$Stack, [Parameter(Mandatory)][string]$Base, [Nullable[datetime]]$Since,
      [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../daily/flaky.ps1"
Set-ProposalFeatures $Chromium
Set-ExpectedEditors $Chromium $Stack $Base
if (-not $StackedPatches) { throw "$Stack lists no patch files" }
$OutputSince = $Since ?? (Get-Item $Stack).LastWriteTime
$checked = 0; $missing = 0; $old = 0
$found = @(foreach ($dir in Get-ChildItem $Results -Recurse -Depth 2 -Directory -Filter '*-off-split' | Get-ChildItem -Directory) {
  $target = $dir.Parent.Name -replace '-off-split$'; $file = "$($dir.Parent.Parent.FullName)/$($dir.Name).json"
  if (-not (Test-Path $file)) { $missing++; continue }
  $skip = @($file, "$($dir.FullName)/run_histories.json" | Where-Object { -not (Test-Output $_) }).Count; if ($skip) { $old += $skip; continue }
  $gates = Get-Content $file -Raw | ConvertFrom-Json
  $items = if ($target -eq 'Asan') { $gates.memory.items } else { @($gates.works.items) + @($gates.regressions.items) }
  foreach ($i in $items | Where-Object { $_.status -eq 'known failure' -and $_.reason -like 'Also fails with every proposal*' }) {
    $checked++
    if ($leaked = @(Get-LeakedNames $dir.FullName $i.test)) {
      [pscustomobject]@{ proposal = $dir.Name; build = $target; test = $i.test
        from = @($leaked | ForEach-Object { "$($_.patch) ($($_.names -join ', '))$(if (-not (Test-Listed ($StackedPatches | Where-Object name -eq $_.patch).tests $i.test)) { ", doesn't run it" })" }) -join '; ' }
    }
  }
})
$found | Sort-Object test, proposal, build | Format-Table -AutoSize -Wrap | Out-String -Width 250
"$checked excused failures checked; $($found.Count) are a patch's code running with its feature off, in $(@($found.proposal | Select-Object -Unique).Count) patches."
"Each counts on the page of the patch it's from if that patch runs the test, and otherwise on the page where it was found."
if ($old) { "$old results files from before $($OutputSince.ToString('yyyy-MM-dd HH:mm')) were skipped, with the output beside them$(if (-not $checked) { '. Nothing else was found: is -Since right?' })" }
if ($missing) { "$missing folders had no results file beside them, so they weren't checked." }
