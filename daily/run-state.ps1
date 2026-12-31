# Shared by nightly.ps1, run-full3.ps1 and fast-pass.ps1 (dot-sourced): the files that let a run pick up where it stopped,
# and the build's part of status.json.

function Read-State([string]$File) {
  if (Test-Path $File) { try { return Get-Content $File -Raw | ConvertFrom-Json -AsHashtable } catch { Write-Host "=== $File can't be read, so it's left out: $_" } }
  @{}
}
# Written beside the file and moved over it, so a computer that stops halfway never leaves half a file.
function Save-State([string]$File, $Value) {
  [IO.File]::WriteAllText("$File.new", ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
  [IO.File]::Move("$File.new", $File, $true)
}
# Runs one program with its output in a file, and stops it with everything it started when $minutes are over. Returns its exit code, or 'stopped'.
function Invoke-Limited([string]$program, [string[]]$arguments, [string]$log, [double]$minutes) {
  $p = Start-Process $program -ArgumentList @($arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  $null = $p.Handle   # without it, Windows forgets the exit code
  if ($p.WaitForExit([int][math]::Max(1, $minutes * 60000))) { return $p.ExitCode }
  $p.Kill($true); [void]$p.WaitForExit(60000); 'stopped'
}
# Whether a time between two others is in the hours that someone uses this computer ("08:00-18:00", its own time; anything else: never).
function Test-Busy([datetime]$from, [datetime]$to, [string]$hours) {
  if ($hours -notmatch '^(\d\d?:\d\d)-(\d\d?:\d\d)$') { return $false }
  $start, $end = $Matches[1, 2] | ForEach-Object { [timespan]::Parse($_, [cultureinfo]::InvariantCulture) }
  for ($day = $from.Date; $day -le $to.Date; $day = $day.AddDays(1)) { if ($from -lt $day + $end -and $to -gt $day + $start) { return $true } }
  $false
}
# Whether results have a failure that a busy computer can cause: a test that timed out, that didn't fail every time, or one of the proposal's
# own page tests, which run once. Crashes and memory errors aren't: they count as always.
function Test-MaybeBusy($gates) {
  foreach ($k in 'works', 'memory', 'regressions') {
    foreach ($i in $gates.$k.items) {
      if ("$($i.actual)" -match 'CRASH' -or $i.signatures -match '^(CRASH|LEAK)\b') { continue }
      if ($i.status -in 'unsteady', 'less steady', 'unsteady proposal test' -or ($i.status -eq 'failed' -and "$($i.actual)" -match 'TIMEOUT|subtests$')) { return $true }
    }
  }
  $false
}
# ConvertFrom-Json has already made a date of most of them.
function Get-UtcTime($Text) { if ($Text -is [datetime]) { return $Text.ToUniversalTime() }; [datetime]::Parse($Text, [cultureinfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal') }

# A build part with some keys set and the others kept; $null removes one.
function Merge-Build($Old, [hashtable]$Build) {
  $Old ??= @{}; $new = [ordered]@{}
  foreach ($k in @(@('state', 'finished', 'note') + @($Old.Keys) + @($Build.Keys) | Select-Object -Unique)) {
    # Not $value = if (...) { ... }: that turns a list of one into its entry, and the page then showed a warning letter by letter.
    if ($Build.ContainsKey($k)) { $value = $Build[$k] } else { $value = $Old[$k] }
    if ($k -eq 'problems' -and $null -ne $value) { $value = @($value) }   # one that was written so before 2026-12-31
    if ($null -ne $value -or $k -eq 'finished') { $new[$k] = $value }
  }
  $new
}
# Changes parts of status.json and pushes it. -Build sets keys of its build part and keeps the others; $null removes one.
# The 20-minute job writes the same file, so a refused push or a conflict starts again from the new version.
# A run never stops because this fails: it says so, and the next write has the same facts.
# "time" says when, so that a status sent by another computer (daily/refresh-status.ps1) never goes over a newer one.
function Set-BuildStatus([string]$Inc, [hashtable]$Build, [hashtable]$Other = @{}, [string]$Message, [string[]]$Also = @()) {
  if ($env:INCUBATOR_SEND) { . "$PSScriptRoot/send.ps1"; Send-Status $Build $Other $Message; return }
  $Build.time = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
  Push-Location $Inc
  try {
    for ($try = 1; $try -le 4; $try++) {
      git pull -q --rebase --autostash
      if ($LASTEXITCODE) { git rebase --abort 2>$null }
      & "$Inc/daily/run.ps1" -DetectOnly -NoClaude *> $null
      $f = "$Inc/status.json"; $s = Get-Content $f -Raw | ConvertFrom-Json -AsHashtable
      $s.build = Merge-Build $s.build $Build
      foreach ($k in $Other.Keys) { $s[$k] = $Other[$k] }
      [IO.File]::WriteAllText($f, (($s | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
      git add status.json; foreach ($a in $Also) { if (Test-Path $a) { git add $a } }
      # Only these: someone who works in this clone may have added files of their own.
      $paths = @('status.json') + @($Also | Where-Object { git diff --cached --name-only -- $_ })
      git commit -q -m $Message -- @paths 2>$null
      git pull -q --rebase --autostash
      if ($LASTEXITCODE) {   # the job's version went first: this build's facts go over it, and the next refresh fills in the rest
        git checkout -q --theirs status.json; git add status.json; $env:GIT_EDITOR = 'true'; git rebase --continue 2>$null | Out-Null
        if ($LASTEXITCODE) { git rebase --abort 2>$null }
      }
      git push -q
      if (-not $LASTEXITCODE) { return }
      Start-Sleep -Seconds ($try * [double]($env:INCUBATOR_WAIT ?? 5))
    }
    Write-Host "=== status.json couldn't be pushed: $Message"
  } catch { Write-Host "=== status.json couldn't be written: $_" } finally { Pop-Location }
}

# The versions of a patch file on a branch, newest first, one for each commit that changed it. Needs flaky.ps1.
function Get-BranchVersions([string]$Repo, [string]$Ref, [string]$Path) {
  Push-Location $Repo
  try {
    foreach ($commit in git log --format=%H $Ref -- $Path) {
      if ($text = Read-Git 'show', "${commit}:$Path") { Get-PatchTextVersion $text }
    }
  } finally { Pop-Location }
}
# Should a build take next-build's copy of a patch? Only when it's a later version than main's: main's comes before it in
# next-build's history, and it was never on main itself. The branch also has old copies of every other patch.
# Returns 'next', 'main', or 'unclear' when each branch has a version that the other never had.
function Select-Version([string]$Repo, [string]$Name, [string]$Next = 'origin/next-build', [string]$Main = 'origin/main') {
  $path = "$Name/patch/$Name.patch"
  $n = @(Get-BranchVersions $Repo $Next $path)
  if (-not $n) { return 'main' }
  $m = @(Get-BranchVersions $Repo $Main $path)
  if (-not $m) { return 'next' }
  if ($n[0] -in $m) { return 'main' }
  if ($m[0] -in $n) { return 'next' }
  'unclear'
}
