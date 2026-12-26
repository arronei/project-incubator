# Rewrites status.json, the health page's data, from the proposal repos, and pushes it if anything but its time changed.
# Used by .github/workflows/refresh-status.yml. It needs no Chromium checkout and starts nothing.
param([Parameter(Mandatory)][string[]]$ProposalRepos, [switch]$Push)
$ErrorActionPreference = 'Stop'
$incubator = Split-Path $PSScriptRoot
$repos = @($ProposalRepos | ForEach-Object { (Resolve-Path $_).Path })
function Get-Comparable($text) { $s = $text | ConvertFrom-Json -AsHashtable; $s.Remove('updated'); $s | ConvertTo-Json -Depth 12 -Compress }
for ($try = 1; $try -le 5; $try++) {
  if ($Push) { git -C $incubator fetch -q origin main; git -C $incubator reset -q --hard origin/main; if ($LASTEXITCODE) { throw 'reset failed' } }
  $before = Get-Comparable (Get-Content "$incubator/status.json" -Raw)
  # Started again from the newest status.json on each try, so a build's own tiles, written meanwhile, are never undone.
  & "$PSScriptRoot/run.ps1" -DetectOnly -NoPush -NoClaude -Chromium (Join-Path $incubator 'no-chromium-here') -ProposalRepos $repos 2>&1 | Out-Host
  if ((Get-Comparable (Get-Content "$incubator/status.json" -Raw)) -ceq $before) { git -C $incubator checkout -q -- status.json; 'Nothing changed.'; return }
  if (-not $Push) { 'Changed; not pushed.'; return }
  git -C $incubator add status.json
  git -C $incubator commit -q -m "Daily status $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'))"
  git -C $incubator push -q origin HEAD:main
  if (-not $LASTEXITCODE) { 'Pushed.'; return }
}
throw 'Couldn''t push after 5 tries'
