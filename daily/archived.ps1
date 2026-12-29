# Archived proposals: no longer built, tested or updated. Each proposal repo lists its own in _data/archived.json, which
# tools/archive-proposal.py writes. What's published for them stays as it was, so every script that would build one, or write
# to its patch folder, leaves it out.
function Get-Archived([string]$Repo) {
  $file = Join-Path $Repo '_data/archived.json'
  if (Test-Path $file) { Get-Content $file -Raw | ConvertFrom-Json | ForEach-Object { $_ } }
}
function Test-Archived([string]$Repo, [string]$Proposal) { $Proposal -in @((Get-Archived $Repo).folder) }
