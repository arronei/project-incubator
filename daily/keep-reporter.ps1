# Windows: starts the private status page's reporter (dashboard/report.py) again if it stopped. nightly.ps1 calls it every time it
# looks, so it's never off for much longer than 30 minutes. It does nothing where dashboard/install-windows.ps1 didn't put it.
# -Plan only says what it would do.
param([switch]$Plan, [string]$Shortcut = $(if ($IsWindows) { "$([Environment]::GetFolderPath('Startup'))\Incubator status.lnk" }), [string]$Opener = 'explorer.exe')
if (-not $Shortcut -or -not (Test-Path -LiteralPath $Shortcut)) { return }
# One whose command line is hidden runs as administrator, and may be the reporter: never start a second one beside it.
$running = @(Get-Process -Name pythonw -ErrorAction Ignore | Where-Object { -not $_.CommandLine -or $_.CommandLine -match 'report\.py' })
if ($running) { return }
if ($Plan) { "The status page's reporter isn't running; it would be started."; return }
# Opened by Explorer, as at sign-in, so that it doesn't end with the scheduled task.
Start-Process $Opener "`"$Shortcut`""
"The status page's reporter wasn't running; started it."
