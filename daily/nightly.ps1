<#
.SYNOPSIS
  Starts the night's build by itself, and goes on with one that was cut off. tools/install-nightly.ps1 has Windows run it
  every 30 minutes; anything that runs a command on a schedule can do the same on Linux.

.DESCRIPTION
  Each time it runs, it first starts the private status page's reporter again if that stopped (keep-reporter.ps1). Then it does
  one of these:
  - nothing, when tonight's run is finished, another build or test is going, or it isn't time yet;
  - nothing, and says why on the health page, when someone's own work in this clone would go to GitHub with the run's status:
    commits that aren't pushed, or another branch than main. It looks again the next time;
  - starts tonight's run (run-full3.ps1 -Nightly): once a week on a new Chromium with every check, otherwise with -Daily;
  - goes on with a run that the computer cut off, or tries once more after one that failed.
  - when a run is still going at "pause_at": lets the batch that runs then end, and goes on with the others at the next start. A run that
    was cut off or failed waits for the next start too, from that time on. A run started in the daytime isn't held up before the next morning.
  - after a run that finished, with "repeat_unsteady" set: repeats the unsteady tests (repeat-flaky.ps1), also in Google's builds of
    plain Chromium, which it fetches when there's a new Chromium. It ends before "repeat_until"; the next night does what's left.
    If it hangs, it's stopped "repeat_grace_minutes" later, so that it never holds up the next run.
  A run has two tries. After the second the health page says what's wrong, and the next night starts a new one.

  Settings are in nightly.local.json beside this file, which git ignores. All are optional:
    { "root": "D:\\src",         the folder with chromium, pub and .tmp
      "start": "18:00",          this computer's own time
      "window_hours": 10,        a missed start still happens this long after it
      "pause_at": "off",         "07:00": a run that's still going stops then until the next start. Off: it goes on to its end
      "busy_hours": "08:00-18:00",   when someone uses this computer: what failed then in a way that a busy computer can cause gets every check
                                 again the next night. "off": nothing does
      "new_chromium_days": 7,    nights from one new Chromium to the next: the newest, or the one in config/weekly-chromium.txt
      "repeat_unsteady": false,  true: repeat the unsteady tests after a run that finished
      "repeat_until": "08:00",   and be done by then, the morning after the run's night
      "repeat_grace_minutes": 60,
      "repeat_minutes": 0,       60: repeat them for an hour at most
      "asan_jobs": 0,            memory checks at once. Otherwise 4 on Windows and 8 on Linux
      "chromium": "newest",      "published": no Chromium of its own choice, but the one that the health page names, as soon as it names another
      "send": "off",             "results": this computer can't push to the proposal repos, so everything goes to the results repo (send.ps1), and
                                 GitHub publishes it. "trial": the same, into a folder that nothing publishes from
      "built_on": "linux-2",     with "send": this computer's neutral label
      "results": "~/incubator-results",   and the results repo's checkout
      "paused": false }          true: start nothing
.EXAMPLE
  pwsh daily/nightly.ps1 -Plan    # says what it would do now
  pwsh daily/nightly.ps1 -Now     # starts tonight's run without waiting for the time
#>
param([switch]$Plan, [switch]$Now, [string]$Settings = "$PSScriptRoot/nightly.local.json", [datetime]$At = (Get-Date))
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()   # $At plus this is now
$inc = Split-Path $PSScriptRoot
. "$PSScriptRoot/run-state.ps1"
$set = if (Test-Path $Settings) { Get-Content $Settings -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
$root = $set.root ?? $env:INCUBATOR_ROOT ?? 'D:\src'
$tmp = Join-Path $root '.tmp'; New-Item -ItemType Directory -Force $tmp | Out-Null
$env:INCUBATOR_ROOT = $root; $env:INCUBATOR_HOME = $inc
$env:INCUBATOR_REPOS = @('HTML', 'CSS', 'JavaScript' | ForEach-Object { Join-Path $root "pub/$_-Additions" }) -join ';'   # for Set-BuildStatus
$begin = [timespan]::Parse(($set.start ?? '18:00'), [cultureinfo]::InvariantCulture)
$pauseAt = if ("$($set.pause_at ?? 'off')" -notin 'off', 'false', '') { [timespan]::Parse($set.pause_at, [cultureinfo]::InvariantCulture) }
$env:INCUBATOR_BUSY = $set.busy_hours ?? $env:INCUBATOR_BUSY ?? '08:00-18:00'   # for run-full3.ps1
$stateFile = "$tmp/nightly.json"
if ($set.asan_jobs) { $env:INCUBATOR_ASAN_JOBS = $set.asan_jobs }
$env:INCUBATOR_SEND = $env:INCUBATOR_ATTEMPTS = $env:INCUBATOR_CONFIRMED = $null
if ("$($set.send ?? 'off')" -ne 'off') {
  if ($set.send -cnotin 'results', 'trial' -or $set.built_on -cnotin 'linux-1', 'linux-2') { throw 'nightly.local.json: "send" is off, results or trial, and "built_on" is linux-1 or linux-2' }
  $env:INCUBATOR_SEND = $set.send; $env:INCUBATOR_BUILT_ON = $set.built_on; $env:INCUBATOR_RESULTS = "$($set.results ?? '~/incubator-results')" -replace '^~', $HOME
  . "$PSScriptRoot/flaky.ps1"; . "$PSScriptRoot/send.ps1"
  if (-not (Test-Path "$(Get-SendRepo)/.git")) { throw "There's no checkout of the results repo in $(Get-SendRepo)" }
  $env:INCUBATOR_ATTEMPTS = Join-Path (Get-SendRepo) (Get-SendPath "attempts/$($set.built_on)")
  $env:INCUBATOR_CONFIRMED = $ConfirmedFile = Join-Path (Get-SendRepo) (Get-SendPath "confirmed/$($set.built_on).json")
}

function Say($text) { "$(Get-Date -Format s) $text" }
# The night a moment belongs to: from one start to the next.
function Get-Night([datetime]$time) { ($time - $begin).Date }
# The first time after a moment that the clock says $time.
function Get-Next([datetime]$after, [timespan]$time) { $next = $after.Date + $time; if ($next -le $after) { $next.AddDays(1) } else { $next } }
# When a run that's going now has to stop for the day and when it goes on, or nothing: by the second morning it goes on to its end,
# because the start after that is too late for it.
function Get-Pause([datetime]$started) {
  if ($null -eq $pauseAt) { return }
  $stop = Get-Next $At $pauseAt; $on = Get-Next $stop $begin
  if (($on - $started).TotalHours -lt 36) { @{ stop = $stop; on = $on } }
}
# Why a run can't start in this clone, or nothing. The run pushes its status from here, and whatever is committed goes along.
# Changes that aren't committed are fine: git sets them aside for each pull, and only the status is committed.
function Get-Obstacle {
  if ("$(git -C $inc branch --show-current)" -ne 'main') { return "this computer's copy of $repoName isn't on its main branch" }
  # A status or a repeat run's results that couldn't be pushed are our own, and go with the next one.
  $own = @(git -C $inc log -m --format= --name-only origin/main..HEAD | Where-Object { $_ -and $_ -notin 'status.json', 'config/flaky-confirmed.json' -and $_ -notlike 'data/*' })
  if ($own) { "this computer's copy of $repoName has commits that aren't on GitHub" }
}
# Says so on the health page, from a fresh copy: this clone is what's in the way.
function Write-Obstacle([string]$why) {
  $copy = Join-Path $tmp "status-$([guid]::NewGuid())"
  try {
    git clone -q --depth 1 --branch main (git -C $inc remote get-url origin) $copy *> $null; if ($LASTEXITCODE) { return $false }
    foreach ($k in 'user.name', 'user.email', 'core.sshCommand', 'credential.helper') { if ($v = git -C $inc config $k) { git -C $copy config $k $v } }
    Set-BuildStatus $copy @{ state = 'failed'; started = $null; finished = $null; minutes = $null; note = "The nightly run didn't start: $why" } -Message 'Nightly run held'
    git -C $copy fetch -q; -not [int](git -C $copy rev-list --count origin/main..HEAD)
  } finally { Remove-Item -Recurse -Force $copy -ErrorAction Ignore }
}
function Repeat-Unsteady {
  $src = $env:INCUBATOR_CHROMIUM ?? (Join-Path $root 'chromium' 'src'); $base = (Read-State "$tmp/last-runs.json").latest.revision
  if (-not $base) { throw 'the last run didn''t write down its Chromium' }
  # Counted from the run's own night, not from now: a run that went on the next day must not reach into the next night.
  $first = [datetime]::ParseExact($state.night, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
  # One that went on into the next night: that night's own run comes first, for the patches that changed, and the repeats after it.
  $this = Get-Night ($At + $clock.Elapsed)
  if ($this -gt $first) {
    if (($At + $clock.Elapsed - $this - $begin).TotalHours -le ($set.window_hours ?? 10)) { Say "Tonight's own run comes first, then the repeats."; return }
    $first = $this
  }
  $until = $first + [timespan]::Parse(($set.repeat_until ?? '08:00'), [cultureinfo]::InvariantCulture); if ($until -le $first + $begin) { $until = $until.AddDays(1) }
  # Whatever hangs ends some time later, and always before the next start.
  if ($set.repeat_minutes) { $until = @($until, ($At + $clock.Elapsed).AddMinutes($set.repeat_minutes)) | Sort-Object | Select-Object -First 1 }
  $end = @($until.AddMinutes($set.repeat_grace_minutes ?? 60), ($first.AddDays(1) + $begin).AddMinutes(-15)) | Sort-Object | Select-Object -First 1
  $left = { ($end - $At - $clock.Elapsed).TotalMinutes }
  if ($At + $clock.Elapsed -ge $until) { Say "No time left to repeat the unsteady tests: that ends at $($until.ToString('yyyy-MM-dd HH:mm'))."; return }
  $env:TEMP = $tmp; $env:TMP = $tmp; $env:VPYTHON_VIRTUALENV_ROOT = Join-Path $root '.vpython-root'   # as in run-full3.ps1
  $env:INCUBATOR_STACK = Join-Path $tmp 'stack-versions.json'   # what's in the build
  $log = Join-Path $tmp "repeat-$(Get-Date -Format yyyyMMdd-HHmmss).log"
  $options = @('-NoProfile', '-File', "$inc/daily/repeat-flaky.ps1", '-Chromium', $src, '-Base', $base, '-Until', $until.ToString('s'))
  if ($env:INCUBATOR_SEND) {
    # On copies of the results that were sent. What the repeats change is sent again.
    New-Item -ItemType Directory -Force (Split-Path $env:INCUBATOR_CONFIRMED) | Out-Null
    $env:INCUBATOR_REPOS = @('HTML', 'CSS', 'JavaScript' | ForEach-Object { Join-Path $tmp "sent/$_-Additions" }) -join ';'
    $options += '-ResultsOnly', '-ConfirmedList', $env:INCUBATOR_CONFIRMED
  }
  # For the memory check, the weekly run's own build of plain Chromium (run-full3.ps1) has the same settings as ours; Google's is for when that's missing.
  # Without either, or the other one, their tests are still repeated in our builds, and keep counting until it's there.
  foreach ($plain in @('-PlainTarget', 'Plain'), @('-PlainAsanTarget', 'PlainAsanOwn', '--own'), @('-PlainAsanTarget', 'PlainAsan', '--asan')) {
    if ($plain[0] -in $options) { continue }
    $fetchLog = $log -replace '\.log$', "-$($plain[1]).log"
    $code = Invoke-Limited $(if ($IsWindows) { 'python' } else { 'python3' }) (@("$inc/tools/get-plain-shell.py", '--chromium', $src, '--base', $base, '--keep', '--name', $plain[1]) + @($plain | Select-Object -Skip 2)) $fetchLog (& $left)
    if ($code -and $plain[1] -eq 'PlainAsanOwn') { Say "There's no memory-check build of our own without patches for this Chromium, so Google's is used." }
    elseif ($code) { Say "Plain Chromium couldn't be fetched for out/$($plain[1]): see $fetchLog and $fetchLog.err" } else { $options += $plain[0..1] }
  }
  if ($At + $clock.Elapsed -ge $until) { Say 'No time left to repeat the unsteady tests.'; return }
  Say "Repeating the unsteady tests until $($until.ToString('HH:mm')) at most. Its log: $log"
  # It puts these files back itself, unless it's stopped. The second as it is in Chromium: an earlier run may have left it changed.
  $suites = "$src/third_party/blink/web_tests/VirtualTestSuites"; $was = [IO.File]::ReadAllBytes($suites)
  $runner = 'third_party/blink/tools/blinkpy/web_tests/models/test_failures.py'
  $code = Invoke-Limited 'pwsh' $options $log (& $left)
  if ($code -eq 'stopped') { [IO.File]::WriteAllBytes($suites, $was); if (Test-Path "$src/$runner") { git -C $src checkout -q -- $runner } }
  if ($env:INCUBATOR_SEND) { foreach ($line in Send-Repeated) { Say $line }; Send-Status @{} @{} 'Repeats' }
  Say $(if ($code -eq 'stopped') { "The repeats were still going at $($end.ToString('HH:mm')), so they were stopped." } elseif ($code) { "The repeats stopped with an error: see $log.err" } else { 'The repeats ended.' })
}
$repoName = 'web-platform-incubator'; $heldFile = "$tmp/nightly-held.json"

# Before anything that returns, also while a run is going. Whatever goes wrong here, the run comes first.
try { foreach ($line in & "$PSScriptRoot/keep-reporter.ps1" -Plan:$Plan) { Say $line } } catch { Say "The status page's reporter couldn't be checked: $_" }

if ($set.paused) { Say 'Paused in nightly.local.json.'; return }
# Held while this runs; the system lets go of it when the process ends, however it ends.
try { $lock = [IO.File]::Open("$tmp/nightly.lock", 'OpenOrCreate', 'ReadWrite', 'None') } catch [IO.IOException] { Say 'The nightly run is going.'; return }
try {
  $state = Read-State $stateFile
  $night = Get-Night $At; $tonight = $night.ToString('yyyy-MM-dd')
  $resume = $false
  # 'running' with nobody holding the lock: it was cut off. Going on is for as long as that night's results are still worth having.
  if ($state.outcome -in 'running', 'failed', 'paused' -and ($At.ToUniversalTime() - (Get-UtcTime $state.started)).TotalHours -lt 36) {
    if ($state.failures -lt 2 -and $state.starts -lt 6) { $resume = $true }
    elseif ($state.outcome -eq 'running') { $state.outcome = 'failed'; if (-not $Plan) { Save-State $stateFile $state } }
  }
  if ($resume -and -not $Now) {
    if ($state.outcome -eq 'paused') { $wait = [datetime]$state.goes_on }
    elseif ($null -ne $pauseAt) {   # cut off or failed, and it's past the time to stop, which came after it began
      $on = Get-Next $At $begin; $stop = Get-Next $At $pauseAt; $began = (Get-UtcTime $state.started).ToLocalTime()
      $wait = if ($on -lt $stop -and $began -lt $stop.AddDays(-1) -and ($on - $began).TotalHours -lt 36) { $on }
    }
    if ($wait -and $At -lt $wait) {
      if ($state.outcome -ne 'paused' -and -not $Plan) {
        $state.outcome = 'paused'; $state.goes_on = $wait.ToString('s'); Save-State $stateFile $state
        if (-not (Get-Obstacle)) { Set-BuildStatus $inc @{ state = 'paused'; finished = $null; minutes = $null; note = "It goes on at $($wait.ToUniversalTime().ToString('u'))" } -Message 'Nightly run paused' }
      }
      Say "Stopped for the day; the run goes on at $($wait.ToString('HH:mm'))."; return
    }
  }
  if (-not $resume -and -not $Now) {
    if ($state.night -eq $tonight) { Say "Tonight's run: $($state.outcome)."; return }
    if (($At - $night - $begin).TotalHours -gt ($set.window_hours ?? 10)) { Say "Not time yet; the next start is at $($set.start ?? '18:00')."; return }
  }

  # Someone may be building or testing by hand, in this checkout or on this computer.
  $busy = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID } | Where-Object {
    $_.ProcessName -match '^(ninja|siso)$' -or ($_.ProcessName -match '^(pwsh|powershell|python[\d.]*|vpython3?)$' -and
      "$($_.CommandLine)" -match '(run-full3|fast-pass|gates|repeat-flaky|build-test-send|quick-compile)\.ps1|[\\/]run\.ps1|run_web_tests\.py|one-off\.py') })
  if ($busy) { Say "Waiting: a build or test is running ($(@($busy | ForEach-Object { "$($_.ProcessName) $($_.Id)" }) -join ', '))."; return }

  $daily = $false
  if ($resume) { $daily = [bool]$state.daily }
  else {
    $runs = Read-State "$tmp/last-runs.json"; $full = $runs.full
    if (-not $full) {   # the last full build started by hand
      # GitHub's copy: the one here may be from before that build ended.
      git -C $inc fetch -q origin main 2>&1 | Out-Null
      $b = try { ((git -C $inc show origin/main:status.json 2>$null) -join "`n" | ConvertFrom-Json -AsHashtable).build } catch { }
      if ($b.state -eq 'ok' -and $b.finished) { $full = @{ started = (Get-UtcTime $b.finished).AddMinutes(-[double]($b.minutes ?? 0)).ToString('o') }
        # Kept, because tonight's run writes over it.
        if (-not $Plan) { $runs.full = $full; Save-State "$tmp/last-runs.json" $runs } }
    }
    $daily = $full -and ($night - (Get-Night (Get-UtcTime $full.started).ToLocalTime())).TotalDays -lt ($set.new_chromium_days ?? 7)
  }
  if (-not $resume -and $set.chromium -eq 'published') {
    git -C $inc fetch -q origin main 2>&1 | Out-Null
    $chromium = "$(try { (((git -C $inc show origin/main:status.json 2>$null) -join "`n") | ConvertFrom-Json -AsHashtable).chromium.revision } catch { })"
    if ($chromium -cnotmatch '^[0-9a-f]{40}$') { Say 'Not started: the health page''s data has no Chromium commit.'; return }
    $daily = "$(git -C ($env:INCUBATOR_CHROMIUM ?? (Join-Path $root 'chromium' 'src')) rev-parse main)" -eq $chromium
  } elseif (-not $resume -and -not $daily) {
    # A commit picked before, so that another computer could build it ahead. Once this checkout has had it, or a newer one, it's over.
    git -C $inc fetch -q origin main 2>&1 | Out-Null
    $pick = "$(git -C $inc show origin/main:config/weekly-chromium.txt 2>$null | Where-Object { $_ -cmatch '^[0-9a-f]{40}$' } | Select-Object -First 1)"
    if ($pick) { git -C ($env:INCUBATOR_CHROMIUM ?? (Join-Path $root 'chromium' 'src')) merge-base --is-ancestor $pick main 2>&1 | Out-Null; if ($LASTEXITCODE) { $chromium = $pick } }
  }
  $what = if ($resume) { 'Going on with the run that didn''t finish' } elseif ($daily) { 'Starting the nightly run' } else { 'Starting the weekly run, on a new Chromium' }
  git -C $inc fetch -q origin main 2>&1 | Out-Null
  $why = Get-Obstacle
  if ($why) {
    Say "Not started: $why."
    if (-not $Plan -and (Read-State $heldFile).said -ne "$tonight $why") { if (Write-Obstacle $why) { Save-State $heldFile @{ said = "$tonight $why" } } }
    return
  }
  if ($Plan) { "$what."; return }
  Remove-Item $heldFile -ErrorAction Ignore

  if ($resume) { $state.starts = 1 + $state.starts }
  else { $state = @{ night = $tonight; started = ($At + $clock.Elapsed).ToUniversalTime().ToString('o'); daily = $daily; starts = 1; failures = 0 } }
  $env:INCUBATOR_NIGHT = $state.night
  $before = $state.outcome
  $state.outcome = 'running'; Save-State $stateFile $state
  # A new process, so that it's the scripts just pulled that run. If GitHub can't be reached, run-full3.ps1 says so.
  git -C $inc pull -q --rebase --autostash 2>&1 | Out-Null; if ($LASTEXITCODE) { git -C $inc rebase --abort 2>&1 | Out-Null }
  $log = Join-Path $tmp "full-$(Get-Date -Format yyyyMMdd-HHmmss).log"   # the status page reads full*.log
  Say "$what. Its log: $log"
  if ($resume) { $chromium = $state.chromium } else { $state.chromium = $chromium; Save-State $stateFile $state }
  $options = @('-Nightly'; if ($chromium -and -not $daily) { '-Revision', $chromium }; if ($daily) { '-Daily' }; if ($resume) { '-Resume' })
  # Times on the real clock: $At can be another one.
  if ($pause = Get-Pause (Get-UtcTime $state.started).ToLocalTime()) { $options += '-PauseAt', ((Get-Date) + ($pause.stop - $At - $clock.Elapsed)).ToString('s'), '-GoesOn', $pause.on.ToString('s') }
  pwsh -NoProfile -File "$inc/daily/run-full3.ps1" @options *> $log
  $code = $LASTEXITCODE
  if ($code -eq 75) {   # nothing was started: as if this time never came, so the next one tries again
    Say "GitHub or Chromium's server can't be reached; trying again later."
    if ($resume) { $state.starts--; $state.outcome = $before; Save-State $stateFile $state } else { Remove-Item $stateFile }
    return
  }
  if ($code -eq 76) { $state.outcome = 'paused'; $state.goes_on = $pause.on.ToString('s'); Save-State $stateFile $state; Say "Stopped for the day; the run goes on at $($pause.on.ToString('HH:mm'))."; return }
  if ($code) { $state.failures = 1 + $state.failures; $state.outcome = 'failed' } else { $state.outcome = 'finished' }
  Save-State $stateFile $state
  if ($code -and $state.failures -ge 2) {
    # run-full3.ps1 writes the reasons it knows. This is for a stop it didn't expect.
    $status = Read-State $(if ($env:INCUBATOR_SEND) { "$(Get-SendRepo)/$(Get-SendPath "status/$($env:INCUBATOR_BUILT_ON).json")" } else { "$inc/status.json" })
    if ($status.build.state -ne 'failed') { Set-BuildStatus $inc @{ state = 'failed'; finished = $null; minutes = $null; note = 'The nightly run stopped twice before it finished' } -Message 'Nightly run stopped' }
  }
  if ($env:INCUBATOR_SEND) { Send-Status @{} @{} "Night $($state.night)" @{ outcome = $(if ($code -and $state.failures -lt 2) { 'running' } else { $state.outcome }) } }   # failed once: it's tried again
  Say "Ended: $($state.outcome)."
  # The night's results are published by now, so nothing that goes wrong here can spoil them.
  if (-not $code -and $set.repeat_unsteady) { try { Repeat-Unsteady } catch { Say "The unsteady tests couldn't be repeated: $_" } }
  # Logs of the last month are enough.
  Get-ChildItem $tmp -File | Where-Object { $_.Name -match '^(full|repeat)-\d{8}-\d{6}(-\w+)?\.log(\.err)?$' -and $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item
} finally { $lock.Dispose() }
