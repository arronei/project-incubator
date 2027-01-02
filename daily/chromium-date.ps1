# Shared by publish-results.ps1, run-full3.ps1 and fast-pass.ps1 (dot-sourced): which of two Chromium commits is newer.
if (-not $ChromiumDates) { $ChromiumDates = @{} }   # commit -> date, so that each is read once
# When a Chromium commit landed. Two runs on different commits can't be put in order without it, so no date is an error.
function Get-ChromiumDate([string]$revision) {
  if (-not $ChromiumDates[$revision]) {
    $page = Invoke-RestMethod "https://chromium.googlesource.com/chromium/src/+/${revision}?format=JSON" -MaximumRetryCount 3 -RetryIntervalSec 5
    $time = ($page -replace "^\)\]\}'\s*" | ConvertFrom-Json).committer.time   # Thu Dec 25 01:34:22 2026 -0800, or without a zone (UTC)
    $m = [regex]::Match($time, '^\w+ (\w+ \d+ [\d:]+ \d+)(?: ([+-]\d\d)(\d\d))?$')
    if (-not $m.Success) { throw "can't read the date of Chromium $revision" }
    $zone = if ($m.Groups[2].Success) { "$($m.Groups[2].Value):$($m.Groups[3].Value)" } else { '+00:00' }
    $ChromiumDates[$revision] = [DateTimeOffset]::ParseExact("$($m.Groups[1].Value) $zone", 'MMM d HH:mm:ss yyyy zzz', [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
  }
  $ChromiumDates[$revision]
}
# Is a published check's result from a newer Chromium than $Revision, so that a run on that one mustn't go over it?
# $Src, a Chromium checkout, answers without the network when the other commit is an older one. A result on a commit that
# Chromium's site doesn't have is never newer. When the site can't be read, it counts as newer: a later night can publish.
function Test-FromNewer($Gate, [string]$Revision, [string]$Src) {
  $there = $Gate.chromium_revision
  if (-not $there -or $there -eq $Revision) { return $false }
  git -C $Src merge-base --is-ancestor $there $Revision 2>$null
  if (-not $LASTEXITCODE) { return $false }
  try { $x = Get-ChromiumDate $there } catch { return $_.Exception.Response.StatusCode -ne 404 }
  try { $y = Get-ChromiumDate $Revision } catch { return $true }
  $x -gt $y
}
# Takes out of $Gates what the page already has from a newer Chromium for the same version of the patch. Says whether any
# test result is left to publish.
function Remove-Older($Gates, [string]$PatchDir, [string]$Version, [string]$Revision, [string]$Src) {
  $saved = if (Test-Path "$PatchDir/results.json") { Get-Content "$PatchDir/results.json" -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
  $here = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }
  foreach ($k in 'works', 'memory', 'regressions') {
    foreach ($run in $saved.attempt.gates, $saved.gates) {
      $there = $run.$k; if (-not $Gates.Contains($k) -or -not $there -or $there.patch_version -ne $Version) { continue }
      # A failure stays out only when this system itself ran the check on a newer one: a newer pass on another system doesn't settle it (Join-Check).
      $runs = if ($Gates[$k].ok -eq $false) { $(if (($there.platform ?? $here) -eq $here) { $there }), $there.passed_on.$here, $there.failed_on.$here } else { , $there }
      if (@($runs | Where-Object { $_ -and (Test-FromNewer $_ $Revision $Src) })) { $Gates.Remove($k) }
    }
  }
  [bool]@('works', 'memory', 'regressions' | Where-Object { $Gates.Contains($_) }).Count
}
# Have all three checks run on this version of a patch, on this Chromium or a newer one, on this system? A failed run counts: it ran.
# Results from before 2026-12-31 don't say on which system, and count, also when another system's result took their place ("unknown").
function Test-Checked([string]$PatchDir, [string]$Version, [string]$Revision, [string]$Src) {
  $r = if (Test-Path "$PatchDir/results.json") { Get-Content "$PatchDir/results.json" -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
  $here = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }
  foreach ($run in $r.gates, $r.attempt.gates) {
    $ran = @('works', 'memory', 'regressions' | Where-Object {
      $g = $run.$_; if (-not $g -or $null -eq $g.ok -or $g.patch_version -ne $Version) { return $false }
      # A failure on another system stays on the page, and says where the check ran since.
      foreach ($at in $(if (($g.platform ?? $here) -eq $here) { $g }), $g.passed_on.$here, $g.failed_on.$here, $g.passed_on.unknown) { if ($at -and ($at.chromium_revision -eq $Revision -or (Test-FromNewer $at $Revision $Src))) { return $true } }
      $false })
    if ($ran.Count -eq 3) { return $true }
  }
  $false
}
# The checks that a system has to run again: the newest run there of this version of the patch failed, and until the check
# passes there it counts on the page (Join-Check in merge-results.ps1), whatever another system found. check -> that run's time.
# $Page is results.json's data. The speed check isn't one of them: it runs by itself, on a quiet computer.
function Get-OpenFailures($Page, [string]$Version, [string]$System) {
  $open = @{}
  foreach ($run in $Page.gates, $Page.attempt.gates) {
    foreach ($k in 'works', 'memory', 'regressions') {
      $g = $run.$k; if (-not $g -or $g.ok -ne $false -or $g.patch_version -ne $Version) { continue }
      $at = if ($g.failed_on.$System) { $g.failed_on.$System } elseif ($g.platform -eq $System -and -not $g.passed_on.$System) { $g }
      if ($at.ran -and (-not $open[$k] -or (Get-Time $at.ran) -gt $open[$k])) { $open[$k] = Get-Time $at.ran }
    }
  }
  $open
}
