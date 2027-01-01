# Rebases a proposal repo's new local commits onto GitHub's version, rewrites the generated pages and pushes.
# Another session or computer may have pushed meanwhile. When it published results for the same patch, patch.json and
# results.json are put together check by check (merge-results.ps1), whatever git makes of their lines. Pages are made again
# by fill-readme.ps1, so for those GitHub's version will do. Any other conflict stops here: the rebase is undone, the
# commits stay on this computer, and the next run tries again. The repo may be a worktree, where .git is a file.
param([Parameter(Mandatory)][string]$Repo, [string[]]$Proposal = @(), [hashtable]$ChromiumDates = @{})   # dates: for tests
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/patch-code.ps1"
. "$PSScriptRoot/received.ps1"
. "$PSScriptRoot/chromium-date.ps1"
. "$PSScriptRoot/merge-results.ps1"
$Repo = (Resolve-Path $Repo).ProviderPath
$family = (Split-Path $Repo -Leaf) -replace '-Additions$'
function Invoke-Git { git -C $Repo @args; if ($LASTEXITCODE) { throw "git $args failed in $Repo" } }
function Test-Rebasing {
  foreach ($n in 'rebase-merge', 'rebase-apply') {
    $path = git -C $Repo rev-parse --git-path $n   # relative to the repo, or absolute
    if (Test-Path ([IO.Path]::Combine($Repo, $path))) { return $true }
  }
  $false
}
function Read-Side([string]$Commit, [string]$Name) {
  $read = { param($file) $at = "${Commit}:$Name/patch/$file"; git -C $Repo cat-file -e $at 2>$null; if (-not $LASTEXITCODE) { Read-Git @('-C', $Repo, 'show', $at) } }
  $side = @{ version = $null; meta = [ordered]@{}; results = [ordered]@{} }
  if ($lines = & $read "$Name.patch") { $side.version = Get-PatchTextVersion $lines }
  if ($lines = & $read 'patch.json') { $side.meta = $lines -join "`n" | ConvertFrom-Json -AsHashtable }
  if ($lines = & $read 'results.json') { $side.results = $lines -join "`n" | ConvertFrom-Json -AsHashtable }
  $side
}
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 8).Replace("`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

if (Test-Rebasing) { throw "$Repo has an unfinished rebase" }
$names = @($Proposal)
for ($try = 1; $try -le 5; $try++) {
  if ($try -gt 1) { Start-Sleep ([math]::Min(20, 2 * $try)) }
  git -C $Repo fetch -q; if ($LASTEXITCODE) { continue }
  $ours = Invoke-Git rev-parse HEAD; $theirs = Invoke-Git rev-parse '@{u}'; $base = Invoke-Git merge-base $ours $theirs

  # Patches that both sides changed. Everything is worked out before anything in the repo changes.
  $touched = foreach ($side in $ours, $theirs) {
    , @(Invoke-Git diff --name-only --no-renames $base $side | Where-Object { $_ -cmatch '^([^/]+)/patch/(patch\.json|results\.json|\1\.patch)$' } | ForEach-Object { ($_ -split '/')[0] } | Select-Object -Unique)
  }
  $merged = @{}
  foreach ($n in $touched[0] | Where-Object { $_ -in $touched[1] }) {
    $b, $o, $t = $base, $ours, $theirs | ForEach-Object { Read-Side $_ $n }
    if (-not $o.meta.Count -or -not $t.meta.Count) { continue }   # one side took it away; git reports that
    if (git -C $Repo status --porcelain -- "$n/patch") { throw "$n/patch in $Repo has changes that aren't committed" }
    try { $merged[$n] = Merge-Results $b $o $t } catch { throw "Couldn't put both results for $n in $Repo together: $_" }
  }

  try {
    git -C $Repo rebase -q --autostash $theirs 2>&1 | Out-Null
    $code = $LASTEXITCODE
    while (Test-Rebasing) {
      $conflicts = @(Invoke-Git diff --name-only --diff-filter=U)
      $other = @($conflicts | Where-Object { $n = ($_ -split '/')[0]; $_ -cnotmatch '^(README\.md|[^/]+/patch/(README|RESULTS)\.md)$' -and -not ($merged[$n] -and $_ -cin "$n/patch/patch.json", "$n/patch/results.json", "$n/patch/$n.patch") })
      if (-not $conflicts.Count -or $other.Count) { throw "conflicts in $(($other.Count ? $other : @('no file')) -join ', ')" }
      Invoke-Git checkout -q --ours -- @conflicts   # during a rebase, ours is GitHub's version
      Invoke-Git add -- @conflicts
      $names += @($conflicts -match '/patch/' -replace '/.*')
      git -C $Repo -c core.editor=true rebase --continue 2>&1 | Out-Null; $code = $LASTEXITCODE
    }
    if ($code) { throw 'git rebase failed' }
  } catch {
    if (Test-Rebasing) { git -C $Repo rebase --abort }
    throw "Couldn't rebase ${Repo}: $_"
  }

  try {
    foreach ($n in $merged.Keys) {
      $m = $merged[$n]; $dir = "$Repo/$n/patch"
      # The same version of a patch can be exported twice, with other dates and line numbers.
      Invoke-Git checkout -q $(if ($m.facts -eq 'Ours') { $ours } else { $theirs }) -- "$n/patch/$n.patch"
      Save-Json "$dir/patch.json" $m.meta; Save-Json "$dir/results.json" $m.results
      Write-Host "$n`: put together with results that were published meanwhile"
    }
    $names = @(@($names; $merged.Keys) | Where-Object { $_ -and (Test-Path "$Repo/$_/patch/patch.json") } | Select-Object -Unique)
    foreach ($n in $names) { & "$PSScriptRoot/fill-readme.ps1" -PatchDir "$Repo/$n/patch" -Proposal $n -Family $family | Out-Null }
    Invoke-Git add README.md @($names | ForEach-Object { "$_/patch" })
    git -C $Repo diff --cached --quiet
    if ($LASTEXITCODE) { Invoke-Git commit -q -m 'Chromium patch index: refresh after the latest README changes' }
  } catch {
    # Back to this computer's own commits, so that the next run finds both sides again.
    git -C $Repo reset -q -- README.md @($names | ForEach-Object { "$_/patch" }); git -C $Repo checkout -q HEAD -- README.md @($names | ForEach-Object { "$_/patch" }); git -C $Repo reset -q --keep $ours
    throw
  }
  git -C $Repo push -q
  if (-not $LASTEXITCODE) { return }
  Write-Host "The push to $Repo was refused; starting again from GitHub's version (try $try)"
}
throw "Couldn't push $Repo after 5 tries; its commits stay on this computer"
