# For a computer that can't push to the proposal repos or to this one: what a nightly run would publish goes to the private
# results repo instead (tools/send-results.py), and GitHub's jobs check and publish it. Dot-sourced after flaky.ps1.
#
# nightly.ps1 sets these from nightly.local.json ("send", "built_on", "results"):
#   INCUBATOR_SEND      'results', or 'trial': the same files in the results repo's trial folder, which no job reads
#   INCUBATOR_BUILT_ON  this computer's neutral label, linux-1 or linux-2
#   INCUBATOR_RESULTS   the results repo's checkout
#   INCUBATOR_NIGHT     the night that the run belongs to
# In the results repo: results/ (one file for each run of a patch), status/<label>.json (the health page's build part),
# regressions/<family>/ (tests to add to a patch), confirmed/<label>.json (this computer's list of unsteady tests that a comparison
# excused) and attempts/<label>/ (the records of every attempt). The last two are only for the computer that wrote them.
# <root>/.tmp/sent has a copy of each patch's last results with what repeat-flaky.ps1 needs, in folders like a proposal repo's.

function Get-SendPath([string]$Path) { "$(if ($env:INCUBATOR_SEND -eq 'trial') { 'trial/' })$Path" }
function Get-SendRepo { $env:INCUBATOR_RESULTS ?? (Join-Path $HOME 'incubator-results') }
function Invoke-Send([string[]]$Arguments) {
  $env:PYTHONIOENCODING = 'utf-8'
  $said = & $(if ($IsWindows) { 'python' } else { 'python3' }) "$PSScriptRoot/../tools/send-results.py" @Arguments 2>&1 | Out-String
  # 3: GitHub can't be reached now. It's kept here, and goes out with the next one.
  if ($LASTEXITCODE -notin 0, 3) { throw "not sent: $($said.Trim())" }
  $said.Trim()
}
function Write-SendFile([string]$Path, $Value) {
  $file = Join-Path (Get-SendRepo) (Get-SendPath $Path); New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
  [IO.File]::WriteAllText($file, (($Value | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# The build part of the health page's data, as Set-BuildStatus writes it on a computer that can push. $More: 'outcome' of the night.
# The records of the attempts go along.
function Send-Status([hashtable]$Build, [hashtable]$Other = @{}, [string]$Message, [hashtable]$More = @{}) {
  try {
    $path = "status/$($env:INCUBATOR_BUILT_ON).json"; $s = Read-State (Join-Path (Get-SendRepo) (Get-SendPath $path))
    $new = [ordered]@{ format = 1; built_on = $env:INCUBATOR_BUILT_ON; time = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
      night = $env:INCUBATOR_NIGHT ?? $s.night; outcome = $More.outcome ?? $(if ($s.night -eq $env:INCUBATOR_NIGHT) { $s.outcome }); build = Merge-Build $s.build $Build }
    foreach ($k in 'stack', 'chromium') { if ($v = $Other[$k] ?? $s[$k]) { $new[$k] = $v } }
    Write-SendFile $path $new
    Invoke-Send '--add', (Get-SendPath $path), (Get-SendPath "attempts/$($env:INCUBATOR_BUILT_ON)"), (Get-SendPath "confirmed/$($env:INCUBATOR_BUILT_ON).json"), '--message', ($Message ? $Message : 'Status') | Out-Host
  } catch { Write-Host "=== the status couldn't be sent: $_" }   # never a reason to stop a run
}

# What a check says, to see whether the repeats changed it.
function Get-GateText($Gate) { "$($Gate.ok)|$($Gate.detail)|$(@($Gate.items | Where-Object { $_ } | ForEach-Object { "$($_.test) $($_.status) $($_.reason)" }) -join '|')" }

# One patch's results. $p is fast-pass.ps1's entry for it.
function Send-Tested($p, $Gates, [string]$Revision, [string]$Ran) {
  $patch = $p.cand ? $p.cand : "$($p.dir)/$($p.name).patch"
  if ((Get-PatchVersion $patch) -ne $p.version) { throw 'left out, because main has another version now than the one built and tested here' }
  # A check that couldn't run says nothing about the patch, so it isn't sent.
  $run = [ordered]@{}; foreach ($k in 'works', 'memory', 'regressions') { if ($Gates[$k] -and $null -ne $Gates[$k].ok) { $run[$k] = $Gates[$k]; $run[$k].patch_version = $p.version } }
  foreach ($k in $Gates.Keys | Where-Object { $_ -ne 'review' }) { "{0,-12} {1,-6} {2}" -f $k, $Gates[$k].ok, ("$($Gates[$k].detail)" -replace '\s+', ' ').Substring(0, [Math]::Min(200, "$($Gates[$k].detail)".Length)) }
  if (-not $run.Count) { throw 'none of its checks could run' }
  $dir = Join-Path $env:INCUBATOR_ROOT ".tmp/sent/$(Split-Path $p.repo -Leaf)/$($p.name)/patch"; New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item $patch "$dir/$($p.name).patch" -Force; Save-State "$dir/patch.json" $p.meta
  & "$PSScriptRoot/save-results.ps1" -PatchDir $dir -Gates $run -Revision $Revision -Ran $Ran -Attempt
  $facts = @{ family = $p.family; tested = $p.tested ?? (git -C $p.repo rev-parse HEAD); chromium = $Revision }
  Send-Checks $dir $facts @($run.Keys) $Ran
  if ($null -eq $Gates.works.ok) { throw "its own tests couldn't run: $($Gates.works.detail)" }
}
function Send-Checks([string]$Dir, $Facts, [string[]]$Checks, [string]$Ran, [string]$Repeated) {
  $name = Split-Path (Split-Path $Dir) -Leaf; $saved = (Read-State "$Dir/results.json").attempt.gates
  $given = [ordered]@{}; foreach ($k in $Checks) { $given[$k] = $saved[$k] }
  $file = "$Dir/sending.json"; Save-State $file $given
  $utc = { param($t) [datetime]::Parse($t, [cultureinfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal').ToString('yyyy-MM-ddTHH:mm:ssZ') }
  Invoke-Send (@('--family', $Facts.family, '--proposal', $name, '--gates', $file, '--patch', "$Dir/$name.patch", '--tested', $Facts.tested, '--chromium', $Facts.chromium, '--ran', (& $utc $Ran)) + @(if ($Repeated) { '--repeated', (& $utc $Repeated) }))
  $said = @{}; foreach ($k in $saved.Keys) { $said[$k] = Get-GateText $saved[$k] }   # every check here was sent, now or before
  Save-State "$Dir/sent.json" ($Facts + @{ said = $said; ran = (& $utc $Ran) })
}
# The run's own time: repeating its tests doesn't make it a newer one.
function Get-RunTime($Facts, $Gates) { (@($Facts.ran, @($Gates.Values.ran)[0] | Where-Object { $_ })[0] | ForEach-Object { if ($_ -is [datetime]) { $_.ToUniversalTime().ToString('o') } else { "$_" } }) }
# After repeat-flaky.ps1: the checks that say something else now. The patch's own tests go along while they fail, because a new
# version that isn't published yet is only taken with them.
function Send-Repeated {
  foreach ($file in Get-ChildItem (Join-Path $env:INCUBATOR_ROOT '.tmp/sent/*/*/patch/sent.json') -ErrorAction Ignore) {
    $dir = $file.Directory.FullName; $name = $file.Directory.Parent.Name
    try {
      $facts = Read-State $file.FullName; $gates = (Read-State "$dir/results.json").attempt.gates
      $changed = @($gates.Keys | Where-Object { (Get-GateText $gates[$_]) -cne $facts.said[$_] })
      if (-not $changed) { continue }
      if ($gates.works -and -not $gates.works.ok -and 'works' -notin $changed) { $changed = @('works') + $changed }
      Send-Checks $dir @{ family = $facts.family; tested = $facts.tested; chromium = $facts.chromium } $changed (Get-RunTime $facts $gates) ([datetime]::UtcNow.ToString('o')) | Out-Null
      "${name}: sent again after the repeats: $($changed -join ', ')"
    } catch { "${name}: the results of the repeats weren't sent: $_" }
  }
}
# Tests that a patch breaks with its feature off, and that it doesn't run yet (Add-RegressionTests in flaky.ps1).
function Send-RegressionTests($Items, [string[]]$Repos) {
  $now = [datetime]::UtcNow; $new = @(Get-NewRegressionTests $Items $Repos)
  foreach ($group in $new | Group-Object { Split-Path (Split-Path (Split-Path (Split-Path $_.file))) -Leaf }) {
    $path = "regressions/$($group.Name -replace '-Additions$')/$($now.ToString('yyyyMMddTHHmmssZ'))-$($env:INCUBATOR_BUILT_ON).json"
    $tests = [ordered]@{}; foreach ($n in $group.Group) { $tests[$n.proposal] = @($n.tests) }
    Write-SendFile $path ([ordered]@{ format = 1; built_on = $env:INCUBATOR_BUILT_ON; ran = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); tests = $tests })
    Invoke-Send '--add', (Get-SendPath $path), '--message', "Regression tests for $($tests.Keys -join ', ')"
  }
}
