# Pulls (rebase) and pushes a proposal repo after a publish commit. Another session may have edited the same index
# tables (README.md files) meanwhile: keep their version, then fill in the patch cells again for the proposals published.
param([Parameter(Mandatory)][string]$Repo, [string[]]$Proposal = @())
git -C $Repo pull -q --rebase --autostash 2>$null
while (Test-Path "$Repo/.git/rebase-merge") {
  $conflicts = @(git -C $Repo diff --name-only --diff-filter=U)
  if (-not $conflicts.Count -or ($conflicts | Where-Object { $_ -notmatch '(^|/)README\.md$' })) {
    git -C $Repo rebase --abort; throw "Couldn't rebase ${Repo}: conflicts in $($conflicts -join ', ')"
  }
  git -C $Repo checkout --ours -- $conflicts; git -C $Repo add -- $conflicts   # during a rebase, ours is upstream
  $env:GIT_EDITOR = 'true'; git -C $Repo rebase --continue 2>$null | Out-Null
}
$family = (Split-Path $Repo -Leaf) -replace '-Additions$'
foreach ($p in $Proposal) {
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir (Join-Path $Repo "$p/patch") -Proposal $p -Family $family | Out-Null
}
git -C $Repo add -- README.md @($Proposal | ForEach-Object { "$_/README.md"; "$_/patch" } | Where-Object { Test-Path (Join-Path $Repo $_) })
git -C $Repo diff --cached --quiet
if ($LASTEXITCODE) { git -C $Repo commit -q -m "Chromium patch index: refresh after the latest README changes" }
git -C $Repo push -q
