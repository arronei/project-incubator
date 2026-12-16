<#
.SYNOPSIS
  Project Incubator's daily run: refresh every proposal's Chromium patch, check it, publish it, and update the dashboard.

.DESCRIPTION
  1. Pull the proposal repos and find what changed: new proposals, and proposals whose spec or tests changed since
     their patch was made.
  2. Update Chromium to the latest main (skipped with -DetectOnly).
  3. Rebase each proposal's branch onto it, to check each patch still applies alone (skipped with -DetectOnly).
  4. Apply every patch together with tools/apply-patches.py, build once (out\Default, plus out\Asan on the weekly pass), run each
     proposal's checks (daily/gates.ps1), and publish only the patches that pass all of them to <proposal>/patch/,
     with patch.json and README.md (skipped with -DetectOnly).
  5. Write status.json for the dashboard and push it.
  6. Start the daily Claude run (daily/claude-prompt.md) for whatever is flagged, unless -NoClaude. It writes or
     updates one patch and publishes it only when it passes every check.

  Each proposal's patch lives on a Chromium branch named incubator/<proposal>, one commit on top of main. Its
  <proposal>/patch/patch.json records the proposal commit it was made from, which is how changes are detected.

.EXAMPLE
  pwsh daily/run.ps1 -DetectOnly -NoPush
#>
param(
  [string]$Chromium = 'D:\src\Chromium\src',
  [string[]]$ProposalRepos = @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions'),
  [switch]$DetectOnly,  # no Chromium work: only detect changes and refresh status.json
  [switch]$NoPush,
  [switch]$NoClaude,
  [switch]$Weekly = ((Get-Date).DayOfWeek -eq 'Sunday')  # the weekly memory-safety pass over every patch
)
$ErrorActionPreference = 'Stop'
$incubator = Split-Path $PSScriptRoot
$notProposals = '_layouts', 'daily-patch', 'process', 'resources', 'tools', 'support'
$attention = [System.Collections.Generic.List[string]]::new()
$now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

function Invoke-Git { git @args; if ($LASTEXITCODE) { throw "git $args failed" } }
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 6).Replace("`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# 1. Proposals and what changed since each patch was made.
$proposals = foreach ($repo in $ProposalRepos) {
  Invoke-Git -C $repo pull -q --ff-only
  $family = (Split-Path $repo -Leaf) -replace '-Additions$'
  foreach ($dir in Get-ChildItem $repo -Directory | Where-Object { $_.Name -notin $notProposals -and $_.Name -notlike '.*' }) {
    $name = $dir.Name
    $meta = if (Test-Path "$dir/patch/patch.json") { Get-Content "$dir/patch/patch.json" -Raw | ConvertFrom-Json }
    $designCommit = git -C $repo log -1 --format=%H -- "$name/spec" "$name/tests"
    $p = [ordered]@{ family = $family; name = $name; repo = $repo; patch = $null; applies = $null; builds = $null
                     tests = $null; gates = $meta.gates; verified = $null; flag = $meta.flag; needs = $null; note = '' }
    if (Test-Path "$incubator/work/$name.md") { $attention.Add("$($name): the last attempt didn't pass every check; see work/$name.md") }
    if (-not $meta) { $p.needs = 'patch'; $p.note = 'Needs a patch' }
    else {
      $p.patch = "$name.patch"; $p.applies = $meta.applies; $p.builds = $meta.builds; $p.tests = $meta.tests
      $p.verified = $meta.verified
      # proposal_commit is the last commit to the spec or tests when the patch was last written.
      if ($designCommit -and $meta.proposal_commit -ne $designCommit) { $p.needs = 'update'; $p.note = 'Spec or tests changed since the patch was made' }
    }
    $p
  }
}

$build = [ordered]@{ state = 'not-run'; finished = $null; note = 'Skipped: detect-only run' }
$stack = [ordered]@{ state = 'not-run'; conflicts = @(); note = 'Skipped: detect-only run' }
$revision = git -C $Chromium rev-parse origin/main

if (-not $DetectOnly) {
  if (Get-Process ninja, siso -ErrorAction SilentlyContinue) { throw 'A Chromium build is running. Try again when it finishes.' }
  # 2. Latest Chromium.
  Push-Location $Chromium
  try {
    Invoke-Git checkout -q main
    Invoke-Git pull -q --rebase origin main
    gclient sync -D --no-history; if ($LASTEXITCODE) { throw 'gclient sync failed' }
    $revision = git rev-parse HEAD
    $build.state = 'ok'; $build.note = ''

    # 3. Each patch on its own: does it still apply to the latest Chromium?
    $ready = foreach ($p in $proposals | Where-Object patch) {
      git rebase -q main "incubator/$($p.name)" 2>$null
      $p.applies = -not $LASTEXITCODE
      if ($p.applies) { $p } else { git rebase --abort; $attention.Add("$($p.name): patch no longer applies to Chromium $($revision.Substring(0,10))") }
      Invoke-Git checkout -q main
    }

    # 4. All of them together, built once in out\Default and out\Asan, then each proposal's checks (daily/gates.ps1).
    # Only a patch that passes every check is published; otherwise the last published one stays and it's flagged.
    # ponytail: one build for all patches; a build break isn't pinned to one patch, so bisect by hand when it happens.
    $staging = Join-Path $env:TEMP 'incubator-patches'; Remove-Item -Recurse $staging -ErrorAction SilentlyContinue
    New-Item -ItemType Directory $staging | Out-Null
    $files = foreach ($p in $ready) {
      $file = Join-Path $staging "$($p.name).patch"
      # --output, not a PowerShell pipe: piping drops the line breaks.
      git format-patch -1 --output=$file "incubator/$($p.name)" | Out-Null; $file
    }
    Invoke-Git checkout -q -B incubator/_stack main
    if ($files) {
      $out = python3 "$incubator/tools/apply-patches.py" @files 2>&1 | Out-String
      if ($LASTEXITCODE) {
        git am --abort 2>$null
        $stack.state = 'conflicts'; $stack.conflicts = @($out -split "`n" | Where-Object { $_ -match 'conflict' })
        $attention.Add('Some patches don''t apply together: see the All patches together tile')
      } else { $stack.state = 'ok'; $stack.note = "$(@($files).Count) patches applied together" }
    } else { $stack.note = 'No patches yet' }
    $buildClock = [Diagnostics.Stopwatch]::StartNew()
    autoninja -C out/Default chrome blink_tests
    $built = -not $LASTEXITCODE
    # The memory-safety check runs when a patch is new or changed (the Claude run) and weekly over every patch.
    if ($built -and $Weekly) { autoninja -C out/Asan blink_tests; $built = -not $LASTEXITCODE }
    $build.state = if ($built) { 'ok' } else { 'failed' }
    if (-not $built) { $attention.Add('Chromium doesn''t build with the patches applied') }
    $build.finished = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $build.minutes = [math]::Round($buildClock.Elapsed.TotalMinutes)

    foreach ($p in $ready) {
      $patchDir = Join-Path $p.repo "$($p.name)/patch"
      $p.builds = $built
      if (-not $built) { continue }
      # Performance, and memory safety outside the weekly pass, only need rechecking when the patch changed, which is
      # the Claude run's job. Their last results carry over.
      $skip = @('performance') + @(if (-not $Weekly) { 'memory' })
      $p.gates = & "$PSScriptRoot/gates.ps1" -Proposal $p.name -Repo $p.repo -Chromium $Chromium -Skip $skip
      $p.tests = if ($p.gates.works.total) { [ordered]@{ passed = $p.gates.works.passed; total = $p.gates.works.total } }
      $failed = @($p.gates.Keys | Where-Object { $p.gates[$_].ok -ne $true })
      if ($failed) { $attention.Add("$($p.name): not published, failed $($failed -join ', ')"); $p.note = "Failed $($failed -join ', ')"; continue }
      $p.verified = $now
      Copy-Item (Join-Path $staging "$($p.name).patch") "$patchDir/$($p.name).patch"
      $meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
      $meta.chromium_revision = $revision; $meta.applies = $true; $meta.builds = $true; $meta.tests = $p.tests; $meta.verified = $now
      if (-not $meta.gates) { $meta.gates = [ordered]@{} }   # keeps the performance result from the last full check
      foreach ($g in $p.gates.Keys) { $meta.gates[$g] = $p.gates[$g] }
      Save-Json "$patchDir/patch.json" $meta
      $changed = (git show --stat=200 --format= "incubator/$($p.name)" | Select-Object -SkipLast 1 | ForEach-Object { "- ``$($_.Split('|')[0].Trim())``" }) -join "`n"
      & "$PSScriptRoot/fill-readme.ps1" -PatchDir $patchDir -Proposal $p.name -Family $p.family -FilesChanged $changed
    }
    Invoke-Git checkout -q main
    foreach ($repo in $ProposalRepos) {
      git -C $repo add '*/patch/*'
      git -C $repo diff --cached --quiet
      if ($LASTEXITCODE -and -not $NoPush) { Invoke-Git -C $repo commit -q -m "Daily patches for Chromium $($revision.Substring(0,10))"; Invoke-Git -C $repo push -q }
    }
  } finally { Pop-Location }
}

# 5. Dashboard.
$new = @($proposals | Where-Object needs -eq 'patch').Count
$stale = @($proposals | Where-Object needs -eq 'update')
if ($new) { $attention.Add("$new proposals need a patch") }
foreach ($p in $stale) { $attention.Add("$($p.name): spec or tests changed since its patch was made") }
Save-Json "$incubator/status.json" ([ordered]@{
  updated = $now
  chromium = [ordered]@{ revision = $revision; date = git -C $Chromium log -1 --format=%cI $revision }
  build = $build; stack = $stack; attention = @($attention)
  proposals = @($proposals | ForEach-Object { $_.Remove('repo'); $_ })
})
if (-not $NoPush) {
  git -C $incubator add status.json
  git -C $incubator diff --cached --quiet
  if ($LASTEXITCODE) { Invoke-Git -C $incubator commit -q -m "Daily status $($now.Substring(0,10))"; Invoke-Git -C $incubator push -q }
}

# 6. Claude picks up what's flagged: writes or updates one patch, and publishes it only if it passes every check.
if (-not $NoClaude -and ($new -or $stale)) {
  claude -p (Get-Content "$PSScriptRoot/claude-prompt.md" -Raw) --permission-mode acceptEdits
}
