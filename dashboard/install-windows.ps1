<#
.SYNOPSIS
  Install the status reporter on Windows: copy it to a folder, start it, and start it again at each sign-in.

.DESCRIPTION
  Needs Python 3.9 or later on the PATH, and no administrator rights. Run it again to update. README.md says how to
  remove it.

.EXAMPLE
  pwsh -File install-windows.ps1 report.local.json
#>
param([Parameter(Mandatory)][string]$Settings, [string]$Dir = "$env:LOCALAPPDATA\incubator-dashboard")
$ErrorActionPreference = 'Stop'
$null = Get-Content $Settings -Raw | ConvertFrom-Json   # stop here if it isn't valid

python "$PSScriptRoot\tested.py"
if ($LASTEXITCODE) { throw 'This version has not passed its tests, so nothing was changed.' }

$python = python -c "import sys, os; print(os.path.join(sys.base_prefix, 'pythonw.exe'))"
if (-not (Test-Path $python)) { throw "pythonw.exe not found at $python" }

# Stop the reporter that an earlier install started.
$running = @(Get-CimInstance Win32_Process -Filter "Name='pythonw.exe'")
if ($running | Where-Object { -not $_.CommandLine }) {
  throw 'A pythonw process is running as administrator, and it may be an earlier reporter. Run this in an administrator terminal.'
}
$running | Where-Object { $_.CommandLine -like '*\report.py*' } | ForEach-Object { Stop-Process -Id $_.ProcessId }

New-Item -ItemType Directory -Force $Dir | Out-Null
$Dir = (Resolve-Path $Dir).Path
Copy-Item "$PSScriptRoot\check.py", "$PSScriptRoot\steps.py", "$PSScriptRoot\report.py" $Dir
Copy-Item $Settings "$Dir\report.local.json"
$arguments = "`"$Dir\report.py`" `"$Dir\report.local.json`""
$link = (New-Object -ComObject WScript.Shell).CreateShortcut("$([Environment]::GetFolderPath('Startup'))\Incubator status.lnk")
$link.TargetPath = $python; $link.Arguments = $arguments; $link.WorkingDirectory = $Dir
$link.Save()
Start-Process $python -ArgumentList $arguments -WorkingDirectory $Dir
'Started.'
