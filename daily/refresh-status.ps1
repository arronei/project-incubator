# Rewrites status.json, the health page's data, from the proposal repos, and pushes it if anything but its time changed, or if
# its time is 12 hours old: the page says when the data was last checked, and warns after 26 hours, when this job may have stopped.
# -Inbox is a checkout of the results repo: with it, the build's part comes from the newest status there, if that's newer than the page's.
# Used by .github/workflows/refresh-status.yml. It needs no Chromium checkout and starts nothing.
param([Parameter(Mandatory)][string[]]$ProposalRepos, [string]$Inbox, [switch]$Push)
$ErrorActionPreference = 'Stop'
$incubator = Split-Path $PSScriptRoot
. "$PSScriptRoot/chromium-date.ps1"; . "$PSScriptRoot/received.ps1"
$repos = @($ProposalRepos | ForEach-Object { (Resolve-Path $_).Path })
function Get-Comparable($text) { $s = $text | ConvertFrom-Json -AsHashtable; $s.Remove('updated'); $s | ConvertTo-Json -Depth 12 -Compress }
# -Push starts from GitHub's main each time, so whatever is only here would be lost.
if ($Push -and ((git -C $incubator status --porcelain --untracked-files=no) -or (git -C $incubator log --format=%h origin/main..HEAD))) { throw "$incubator has changes or commits that aren't on GitHub; -Push needs a clean copy" }
for ($try = 1; $try -le 5; $try++) {
  if ($Push) { git -C $incubator fetch -q origin main; git -C $incubator reset -q --hard origin/main; if ($LASTEXITCODE) { throw 'reset failed' } }
  $text = Get-Content "$incubator/status.json" -Raw; $before = Get-Comparable $text
  $old = ([datetime]::UtcNow - ([datetime]($text | ConvertFrom-Json).updated).ToUniversalTime()).TotalHours -ge 12
  if ($Inbox) {
    $s = $text | ConvertFrom-Json -AsHashtable
    if (Set-ReceivedStatus $s $Inbox) { [IO.File]::WriteAllText("$incubator/status.json", (($s | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false)); 'A newer build status was sent.' }
  }
  # Started again from the newest status.json on each try, so a build's own tiles, written meanwhile, are never undone.
  & "$PSScriptRoot/run.ps1" -DetectOnly -NoPush -NoClaude -Chromium (Join-Path $incubator 'no-chromium-here') -ProposalRepos $repos 2>&1 | Out-Host
  if (-not $old -and (Get-Comparable (Get-Content "$incubator/status.json" -Raw)) -ceq $before) { git -C $incubator checkout -q -- status.json; 'Nothing changed.'; return }
  if (-not $Push) { 'Changed; not pushed.'; return }
  git -C $incubator add status.json
  git -C $incubator commit -q -m "Daily status $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'))"
  git -C $incubator push -q origin HEAD:main
  if (-not $LASTEXITCODE) { 'Pushed.'; return }
}
throw 'Couldn''t push after 5 tries'
