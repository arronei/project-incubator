# Notes a script's steps for the private status page, through dashboard/steps.py. Dot-source it:
#   Start-StepRecord 'Speed checks' "$Runs" @([ordered]@{ name = 'a'; label = 'What it is'; minutes = 20 }) -Then 'Nightly run at 6:00 PM'
#   Write-StepStart a; Write-StepEnd a 0; Stop-StepRecord
# It never stops or changes the work: when a step can't be noted it says so and goes on, and $LASTEXITCODE stays what it was.
$script:stepRun = $null; $script:stepWork = $null; $script:stepNames = @()
function Invoke-Steps([string[]]$say, $plan) {
  $was = $global:LASTEXITCODE; $ErrorActionPreference = 'Continue'; $PSNativeCommandUseErrorActionPreference = $false
  try {
    $steps = "$PSScriptRoot/../dashboard/steps.py"
    $python = if ($IsWindows) { 'python' } else { 'python3' }
    if ($plan) { ConvertTo-Json -InputObject $plan -Depth 5 | & $python $steps --work $script:stepWork @say } else { & $python $steps --work $script:stepWork @say }
  } catch { Write-Host "The status page isn't told of this step: $_" } finally { $global:LASTEXITCODE = $was }
}
function Get-StepPlan($steps) { [ordered]@{ name = $script:stepAs.name; then = $script:stepAs.then; steps = @($steps) } }
function Start-StepRecord([string]$Name, [string]$Work, [object[]]$Steps, [string[]]$Then) {
  if (-not $Steps) { return }
  $script:stepWork = $Work; $script:stepAs = @{ name = $Name; then = @($Then | Where-Object { $_ }) }; $script:stepNames = @($Steps.name)
  $script:stepRun = Invoke-Steps 'begin', '-', '--pid', "$PID" (Get-StepPlan $Steps) | Select-Object -Last 1
}
# A step that wasn't in the plan, because there's time left after all, comes with its label and minutes.
function Write-StepStart([string]$Name, [string]$Label, [double]$Minutes) {
  if (-not $script:stepRun) { return }
  if ($Label -and $Name -cnotin $script:stepNames) {
    $more = [ordered]@{ name = $Name; label = $Label; minutes = [math]::Max(1, [math]::Round($Minutes)) }
    Invoke-Steps 'change', $script:stepRun, '-' (Get-StepPlan $more) | Out-Host; $script:stepNames += $Name
  }
  Invoke-Steps 'start', $script:stepRun, $Name | Out-Host
}
function Write-StepEnd([string]$Name, [int]$Code) { if ($script:stepRun) { Invoke-Steps 'end', $script:stepRun, $Name, "$Code" | Out-Host } }
function Stop-StepRecord { if ($script:stepRun) { Invoke-Steps 'finish', $script:stepRun | Out-Host; $script:stepRun = $null } }
