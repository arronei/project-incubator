<#
.SYNOPSIS
  Counts a patch's published speed check again from the measurements that it left on this computer, after a change to the arithmetic in
  daily/speed.ps1. It measures nothing. The results page says that the result was corrected, and why.
.DESCRIPTION
  Only when every round of every suite is still there, and gives the published numbers when it's counted the earlier way: another
  check of the same patch writes over them. Commits in the proposal's repo, and pushes with -Push.
.EXAMPLE
  pwsh tools/recount-speed.ps1 -Proposal visibility-visually-hidden -Repo D:\GitHub\CSS-Additions -Why 'one sentence' -Push
#>
param([Parameter(Mandatory)][string]$Proposal, [Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Why,
      [string]$From = [IO.Path]::GetTempPath(), [int]$Rounds = 3, [double]$Threshold = 0.10, [switch]$Push)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../daily/speed.ps1"
if (git -C $Repo status --porcelain --untracked-files=no) { throw "$Repo has changes that aren't committed" }
if ($Push) { git -C $Repo pull -q --rebase; if ($LASTEXITCODE) { throw "$Repo couldn't be updated" } }
$dir = "$Repo/$Proposal/patch"
$results = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable; $meta = Get-Content "$dir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
$g = $results.gates.performance; if (-not $g -or $null -eq $g.ok) { throw "$Proposal has no speed result" }
$was = @([regex]::Matches($g.detail, '(blink_perf\.\w+) (-?[\d.]+)% overall') | ForEach-Object { , @($_.Groups[1].Value, $_.Groups[2].Value) })
if (-not $was) { throw "its text doesn't name its suites: $($g.detail)" }
$items = [Collections.Generic.List[object]]::new(); $lines = @(); $failed = $false
foreach ($pair in $was) {
  $suite, $percent = $pair
  $rows = @(foreach ($round in 1..$Rounds) { foreach ($on in $false, $true) {
    $these = @(Read-Speed (Join-Path $From "incubator-perf-$Proposal-$suite-$on-$round")); if (-not $these) { throw "round $round of $suite, feature $(if ($on) { 'on' } else { 'off' }), isn't here any more" }
    foreach ($row in $these) { $row | Add-Member -PassThru on $on }
  } })
  $r = Compare-Speed $suite $rows $Threshold
  $earlier = [math]::Round($r.byRatio * 100, 1)
  if ($earlier -ne [double]::Parse($percent, [cultureinfo]::InvariantCulture)) { throw "these aren't the published measurements: $suite gives $earlier% when counted the earlier way, and the page says $percent%" }
  $items.AddRange($r.items); $lines += Get-SpeedText $suite $r $Threshold; $failed = $failed -or $r.failed
}
"before: $($g.detail)"
$g.detail = "$($lines -join '; '). Medians of $Rounds rounds on a shared PC; fails above $($Threshold * 100)%."; $g.ok = -not $failed; $g.items = @($items); $g.corrected = $Why
"now:    $($g.detail)"
$meta.gates.performance.detail = $g.detail; $meta.gates.performance.ok = $g.ok
function Save($path, $value) { [IO.File]::WriteAllText((Resolve-Path $path), (($value | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false)) }
Save "$dir/results.json" $results; Save "$dir/patch.json" $meta
& "$PSScriptRoot/../daily/fill-readme.ps1" -PatchDir $dir -Proposal $Proposal -Family ((Split-Path $Repo -Leaf) -replace '-Additions$') | Out-Null
git -C $Repo add -- README.md "$Proposal/README.md" "$Proposal/patch"; git -C $Repo commit -q -m "Speed check counted again: $Proposal"
if ($Push) { & "$PSScriptRoot/../daily/sync-repo.ps1" -Repo $Repo -Proposal $Proposal }
git -C $Repo log -1 --format='%h %s' --stat
