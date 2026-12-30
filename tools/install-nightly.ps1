<#
.SYNOPSIS
  Windows: start daily/nightly.ps1 every 30 minutes, day and night. It decides by itself whether there's something to do.

.DESCRIPTION
  Needs no administrator. It runs as the user who installs it, and only while that user is signed in, because the test
  browsers need a desktop (a locked screen is fine) and git needs that user's sign-in to GitHub. Run it again to update.
  What it says each time goes to <root>/.tmp/nightly.log.

.EXAMPLE
  pwsh tools/install-nightly.ps1            # install or update
  pwsh tools/install-nightly.ps1 -Remove    # stop starting runs; one that's going isn't ended
#>
param([switch]$Remove, [string]$Name = 'WPI nightly run')
$ErrorActionPreference = 'Stop'
if ($Remove) { Unregister-ScheduledTask -TaskName $Name -Confirm:$false; 'Removed.'; return }
$script = (Resolve-Path "$PSScriptRoot/../daily/nightly.ps1").Path
$settings = "$(Split-Path $script)/nightly.local.json"
$root = $(if (Test-Path $settings) { (Get-Content $settings -Raw | ConvertFrom-Json).root }) ?? $env:INCUBATOR_ROOT ?? 'D:\src'
$log = Join-Path $root '.tmp\nightly.log'
$pwsh = (Get-Command pwsh).Source
# conhost --headless: no window appears. Its paths go in a command, not a file, so that the output can go to the log.
# Line by line: a redirection would hold the log open for the whole night, and the looks during a run couldn't write to it.
$command = "`$log = '$($log -replace "'", "''")'; try { & '$($script -replace "'", "''")' *>&1 | ForEach-Object { Add-Content -LiteralPath `$log `$_ } } catch { Add-Content -LiteralPath `$log `$_; exit 1 }"
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -Command `"$command`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 30)
# Parallel: it also looks while a run is going, for the status page's reporter. The run's lock keeps it from starting a second one.
$options = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]::Zero) -MultipleInstances Parallel -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 6
$who = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Settings $options -Principal $who -Force -Description 'Builds and tests the proposal patches each night. daily/nightly.ps1 in web-platform-incubator.' | Out-Null
"Installed. It looks every 30 minutes; what it would do now:"
& $script -Plan
