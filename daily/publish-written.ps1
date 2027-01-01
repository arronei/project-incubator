# Publishes a patch as soon as it's written, before any build or test: exports incubator/<proposal> to
# <proposal>/patch/<proposal>.patch, writes its README (marked "Not built or tested yet" until patch.json has
# verified), and refreshes the repo's index. patch.json must already exist (written by the patch writer).
# Commits and pushes the proposal repo unless -NoPush.
param([Parameter(Mandatory)][string[]]$Proposal, [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
      [string[]]$Repos = $(if ($env:INCUBATOR_REPOS) { $env:INCUBATOR_REPOS -split ';' } else { @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions', 'D:\GitHub\JavaScript-Additions') }), [switch]$NoPush)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/archived.ps1"
$touched = @{}
foreach ($p in $Proposal) {
  $repo = $Repos | Where-Object { Test-Path (Join-Path $_ "$p/patch/patch.json") } | Select-Object -First 1
  if (-not $repo) { throw "$p has no patch/patch.json in $($Repos -join ' or ')" }
  if (Test-Archived $repo $p) { throw "$p is archived" }
  $family = (Split-Path $repo -Leaf) -replace '-Additions$'
  $dir = Join-Path $repo "$p/patch"
  # --output, not a PowerShell pipe: piping drops the line breaks.
  git -C $Chromium format-patch -1 "--output=$dir/$p.patch" "incubator/$p" | Out-Null
  if ($LASTEXITCODE) { throw "couldn't export incubator/$p" }
  # A changed patch gets a new written date: the proposal repos' home page shows "updated since testing" when written is
  # later than verified.
  # status, not diff: a new patch file is untracked, which diff doesn't see.
  if (git -C $repo status --porcelain -- "$p/patch/$p.patch") {
    python -c "import json,sys,datetime;f=sys.argv[1];d=json.load(open(f,encoding='utf-8'));d['written']=datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ');open(f,'w',encoding='utf-8',newline='\n').write(json.dumps(d,indent=2,ensure_ascii=False)+'\n')" "$dir/patch.json"
  }
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $dir -Proposal $p -Family $family
  $touched[$repo] += @($p)
}
$unsent = @()
foreach ($repo in $touched.Keys) {
  git -C $repo add README.md $($touched[$repo] | ForEach-Object { "$_/patch" })
  git -C $repo diff --cached --quiet
  if ($LASTEXITCODE -and -not $NoPush) {
    git -C $repo commit -q -m "Publish Chromium patches, not built or tested yet: $($touched[$repo] -join ', ')"
    try { & "$PSScriptRoot/sync-repo.ps1" -Repo $repo -Proposal $touched[$repo] } catch { $unsent += "$_"; Write-Warning "$_" }
  }
}

# Keep the dashboard in step with what was just published.
& "$PSScriptRoot/run.ps1" -DetectOnly -NoClaude | Out-Null
if ($unsent) { throw ($unsent -join '; ') }
