<#
.SYNOPSIS
  Project Incubator's daily run: refresh every proposal's Chromium patch, check it, publish it, and update the dashboard.

.DESCRIPTION
  1. Pull the proposal repos and find what changed: new proposals, and proposals whose spec or tests changed since
     their patch was made.
  2. Update Chromium to the latest main (skipped with -DetectOnly).
  3. Rebase each proposal's branch onto it, to check each patch still applies alone (skipped with -DetectOnly).
  4. Apply every patch together with tools/apply-patches.py, build once (out\Default, plus out\Asan on the weekly pass), run each
     proposal's checks (daily/gates.ps1), and publish each patch whose own tests pass (works) to <proposal>/patch/,
     with patch.json and README.md; a later check that fails is flagged, not held back (skipped with -DetectOnly).
  5. Copy the all-patches build to -TryDir (D:\ChromiumTry), to run by hand. Write status.json for the dashboard and push it.
  6. Start the daily Claude run (daily/claude-prompt.md) for whatever is flagged, unless -NoClaude. It writes or
     updates patches in config/order.txt order and publishes each once it builds and its own tests pass.

  Each proposal's patch lives on a Chromium branch named incubator/<proposal>, one commit on top of main. Its
  <proposal>/patch/patch.json records the proposal commit it was made from, which is how changes are detected.

.EXAMPLE
  pwsh daily/run.ps1 -DetectOnly -NoPush
#>
param(
  # Defaults are the Windows PC; the cloud VM sets INCUBATOR_CHROMIUM and INCUBATOR_REPOS (cloud/setup-vm.sh).
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
  [string[]]$ProposalRepos = $(if ($env:INCUBATOR_REPOS) { $env:INCUBATOR_REPOS -split ';' } else { @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions', 'D:\GitHub\JavaScript-Additions') }),
  [switch]$DetectOnly,  # no Chromium work: only detect changes and refresh status.json
  [switch]$NoPush,
  [switch]$NoClaude,
  [string]$TryDir = 'D:\ChromiumTry',  # gets a copy of the all-patches build; '' to skip
  [switch]$Weekly = ((Get-Date).DayOfWeek -eq 'Sunday')  # the weekly memory-safety pass over every patch
)
$ErrorActionPreference = 'Stop'
$incubator = Split-Path $PSScriptRoot
$notProposals = '_layouts', 'daily-patch', 'diff', 'home', 'process', 'resources', 'tools', 'support'   # home: the home page's pictures   # diff: the side-by-side patch viewer
# Specs still being drafted, as <proposal repo>/<folder>: skipped entirely until their line is removed.
$separateBuilds = @(Get-Content "$incubator/config/separate-builds.txt" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' })
$drafts = @(Get-Content "$incubator/config/drafts.txt" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' })
# Level 2 specs get no patch yet: listed, never flagged as needing one.
$level2 = @(Get-Content "$incubator/config/level2.txt" -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' })
$attention = [System.Collections.Generic.List[string]]::new()
$now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

function Invoke-Git { git @args; if ($LASTEXITCODE) { throw "git $args failed" } }
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 6).Replace("`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# 1. Proposals and what changed since each patch was made.
$proposals = foreach ($repo in $ProposalRepos) {
  Invoke-Git -C $repo pull -q --ff-only | Out-Host   # Out-Host: an autostash message mustn't join the list
  $family = (Split-Path $repo -Leaf) -replace '-Additions$'
  $repoName = Split-Path $repo -Leaf
  foreach ($dir in Get-ChildItem $repo -Directory | Where-Object { $_.Name -notin $notProposals -and $_.Name -notlike '.*' -and $_.Name -notlike '_*' -and ((Test-Path "$($_.FullName)/spec") -or (Test-Path "$($_.FullName)/patch")) -and "$repoName/$($_.Name)" -notin $drafts -and -not ((Test-Path "$($_.FullName)/README.md") -and (Select-String "$($_.FullName)/README.md" -Pattern '^\*\*Moved\.\*\*' -Quiet -ErrorAction SilentlyContinue)) }) {   # a "**Moved.**" stub points to the proposal in the other repo
    $name = $dir.Name
    $meta = if (Test-Path "$dir/patch/patch.json") { Get-Content "$dir/patch/patch.json" -Raw | ConvertFrom-Json }
    # What changed in the spec or its tests since the patch was written. The tests' README is only a page about them, so
    # editing it (or a link in it) doesn't make the patch out of date. Neither does a commit whose message has the line
    # "No-Design-Change: true", for edits that change nothing a browser does, such as the license.
    $notDesign = '--invert-grep', '--grep=^No-Design-Change: true$'
    # proposal_commit is the spec the patch matches, and tests_commit, if there, the tests it last passed
    # (record-spec-version.ps1), so a change to the tests is told apart from a change to the spec.
    $since = @($meta.proposal_commit, $meta.tests_commit | Where-Object { $_ } | ForEach-Object { "^$_" })
    $specChange = git -C $repo log -1 --format=%H @notDesign HEAD @($since | Select-Object -First 1) -- "$name/spec"
    $testChange = git -C $repo log -1 --format=%H @notDesign HEAD @since -- "$name/tests" ":(exclude)$name/tests/README.md"
    $changed = if ($specChange -and $testChange) { 'spec and tests' } elseif ($specChange) { 'spec' } elseif ($testChange) { 'tests' }
    $p = [ordered]@{ family = $family; name = $name; repo = $repo; patch = $null; applies = $null; builds = $null
                     tests = $null; gates = $meta.gates; verified = $null; flag = $meta.flag; needs = $null; changed = $null; note = ''
                     separate = $name -in $separateBuilds }
    # Where the dashboard links the proposal's name: its spec on GitHub Pages, or the proposal's own page if it has none there.
    $p.spec = if (Test-Path "$dir/spec/index.html") { "$name/spec/" } else { "$name/" }
    # The native-only demo (no polyfill), which the dashboard links after Diff, when the proposal has one.
    $p.demo = if (Test-Path "$dir/demo/index.html") { "$name/demo/" }
    if (Test-Path "$incubator/work/$name.md") { $attention.Add("$($name): the last attempt didn't pass every check; see work/$name.md") }
    if (-not $meta -and "$repoName/$($dir.Name)" -in $level2) { $p.note = 'Level 2: no patch' }
    elseif (-not $meta) { $p.needs = 'patch'; $p.note = 'Needs a patch' }
    else {
      $p.patch = "$name.patch"; $p.applies = $meta.applies; $p.builds = $meta.builds; $p.tests = $meta.tests
      $p.verified = $meta.verified; $p.revision = $meta.chromium_revision; $p.built_on = $meta.built_on   # Local, Remote or Cloud
      # When the patch last changed and when its tests last ran, so the dashboard can say that results are for an older version.
      $results = if (Test-Path "$dir/patch/results.json") { Get-Content "$dir/patch/results.json" -Raw | ConvertFrom-Json }
      $p.written = $meta.written; $works = $results.gates.works
      $p.tested = if ($null -ne $works.ok -and $works.ran) { $works.ran } else { $meta.verified }   # ok is null when the tests couldn't run
      # A one-off build records its run in patch.json's works gate.
      if ($meta.gates.works.ran -and (-not $p.tested -or [datetime]$meta.gates.works.ran -gt [datetime]$p.tested)) { $p.tested = $meta.gates.works.ran }
      if (-not $meta.verified) { $p.note = if ($meta.builds -and $meta.gates.works.ok -eq $false) { 'Built; some tests fail' } else { 'Not built or tested yet' } }
      # A later run that didn't pass every check (results.json attempt) is what the page shows: its gates, date and
      # revision. The published patch stays; failures are only flagged.
      $a = $results.attempt
      # An attempt older than the patch's written date was for an earlier version, so it doesn't count.
      if ($a.ran -and (-not $p.tested -or [datetime]$a.ran -gt [datetime]$p.tested) -and (-not $meta.written -or [datetime]$a.ran -gt [datetime]$meta.written)) {
        $p.gates = $a.gates; $p.tested = $a.ran; $p.revision = $a.chromium_revision
        $failed = @($a.gates.PSObject.Properties | Where-Object { $_.Value.ok -eq $false } | ForEach-Object Name)
        if ($failed) { $p.note = "Failed $($failed -join ', ') on the latest run" }
      }
      # changed says what: 'spec', 'tests' or 'spec and tests'.
      if ($changed) { $p.needs = 'update'; $p.changed = $changed; $p.note = "$($changed.Substring(0, 1).ToUpper() + $changed.Substring(1)) changed since the patch was made" }
    }
    $p
  }
}

# The last run's results: a day with nothing new to build reuses them.
$previous = if (Test-Path "$incubator/status.json") { Get-Content "$incubator/status.json" -Raw | ConvertFrom-Json }
$build = [ordered]@{ state = 'not-run'; finished = $null; note = 'Skipped: detect-only run' }
$stack = [ordered]@{ state = 'not-run'; conflicts = @(); note = 'Skipped: detect-only run' }
$revision = git -C $Chromium rev-parse origin/main
# A detect-only run (publish-written runs one) keeps the last build's tiles: it didn't build anything itself.
if ($DetectOnly -and $previous.build) {
  $build = $previous.build; $stack = $previous.stack; if ($previous.chromium.revision) { $revision = $previous.chromium.revision }
}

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
    # A patch whose own tests fail isn't published: the last published one stays and it's flagged.
    $staging = Join-Path ([IO.Path]::GetTempPath()) 'incubator-patches'; Remove-Item -Recurse $staging -ErrorAction SilentlyContinue
    New-Item -ItemType Directory $staging | Out-Null
    foreach ($p in $ready) {
      # --output, not a PowerShell pipe: piping drops the line breaks.
      git format-patch -1 "--output=$(Join-Path $staging "$($p.name).patch")" "incubator/$($p.name)" | Out-Null
    }

    # A no-op day: no upstream change under third_party/blink or in any file a patch touches, the same patches as the
    # last build, and not the weekly pass. Nothing to build; the last results stand.
    $touched = @('third_party/blink') + @($ready | ForEach-Object { git diff --name-only main "incubator/$($_.name)" }) | Sort-Object -Unique
    $diffs = foreach ($p in $ready) { $p.name; (git diff -U0 main "incubator/$($p.name)") -notmatch '^(@@|index )' }
    $fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($diffs -join "`n"))))
    # A check still Pending (published early, the slow checks never finished) gets run today.
    function Test-Pending($p, $gate) { $g = $p.gates.$gate; -not $g -or $null -eq $g.ok }
    $pendingMemory = @($ready | Where-Object { Test-Pending $_ 'memory' }).Count -gt 0
    $pendingPerf = @($ready | Where-Object { Test-Pending $_ 'performance' }).Count -gt 0
    $quiet = (-not $Weekly) -and (-not $pendingMemory) -and (-not $pendingPerf) -and $previous.build.revision -and $previous.build.state -in 'ok', 'skipped' -and $previous.build.patches -eq $fingerprint
    if ($quiet) { git diff --quiet $previous.build.revision HEAD -- @touched; $quiet = $LASTEXITCODE -eq 0 }
    if ($quiet) {
      $build = [ordered]@{ state = 'skipped'; finished = $previous.build.finished; revision = $previous.build.revision; patches = $fingerprint
                           note = "Nothing to build: no Blink or patched-file changes since Chromium $($previous.build.revision.Substring(0,10))" }
      $stack = $previous.stack
      foreach ($a in $previous.attention | Where-Object { $_ -match ': not published|doesn''t build' }) { $attention.Add($a) }
      foreach ($p in $ready) { $p.note = ($previous.proposals | Where-Object name -eq $p.name).note ?? '' }
      $ready = @()
    }

    function Build-Stack($list) {
      # Apply $list together on a fresh branch off main and build out\Default. Returns whether it built.
      Invoke-Git checkout -q -B incubator/_stack main | Out-Null
      # Patches in config/separate-builds.txt get builds of their own, never this shared one.
      $separate = @(Get-Content "$incubator/config/separate-builds.txt" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' })
      $list = @($list | Where-Object name -notin $separate)
      $files = foreach ($p in $list) { Join-Path $staging "$($p.name).patch" }
      if ($files) {
        $out = python3 "$incubator/tools/apply-patches.py" @files 2>&1 | Out-String
        if ($LASTEXITCODE) {
          git am --abort 2>$null | Out-Null
          $stack.state = 'conflicts'; $stack.conflicts = @($out -split "`n" | Where-Object { $_ -match 'conflict' })
          $attention.Add('Some patches don''t apply together: see the All patches together tile')
        } else { $stack.state = 'ok'; $stack.conflicts = @(); $stack.note = "$(@($files).Count) patches applied together" }
      } else { $stack.note = 'No patches yet' }
      # Compile just the changed C++ files first: a compile error shows in minutes, not after the full build.
      & "$PSScriptRoot/quick-compile.ps1" | Out-Host
      if ($LASTEXITCODE) { return $false }
      & "$PSScriptRoot/move-locked.ps1" -Out out/Default | Out-Host   # files a frozen test browser holds
      autoninja -C out/Default chrome blink_tests | Out-Host   # Out-Host: keep build output out of the return value
      -not $LASTEXITCODE
    }

    if (-not $quiet) {
      $buildClock = [Diagnostics.Stopwatch]::StartNew()
      $built = Build-Stack $ready
      if (-not $built -and @($ready).Count -gt 1) {
        # Find the patches that break the build: build each alone on the latest Chromium, then rebuild without them.
        $broken = @(foreach ($p in $ready) {
          Invoke-Git checkout -q "incubator/$($p.name)" | Out-Null
          & "$PSScriptRoot/move-locked.ps1" -Out out/Default | Out-Host
          autoninja -C out/Default chrome blink_tests | Out-Host
          if ($LASTEXITCODE) {
            $p.builds = $false; $p.note = 'Doesn''t build'
            $attention.Add("$($p.name): doesn't build on Chromium $($revision.Substring(0,10)); not published")
            $p.name
          }
        })
        if ($broken -and $broken.Count -lt @($ready).Count) {
          $ready = @($ready | Where-Object name -notin $broken)
          $built = Build-Stack $ready
        } else { Invoke-Git checkout -q incubator/_stack }
      }
      # The memory-safety check runs when a patch is new or changed (the Claude run) and weekly over every patch.
      if ($built -and ($Weekly -or $pendingMemory)) { & "$PSScriptRoot/move-locked.ps1" -Out out/Asan | Out-Host; autoninja -C out/Asan blink_tests -j 16; $built = -not $LASTEXITCODE }   # -j 16: ASan runs out of memory at full parallelism
      $build.state = if ($built) { 'ok' } else { 'failed' }
      if ($built) { $build.revision = $revision; $build.patches = $fingerprint }
      if (-not $built) { $attention.Add('Chromium doesn''t build with the patches applied') }
    if ($built -and $TryDir) {
      # A copy of today's all-patches build to run by hand, so trying it never blocks the next build.
      robocopy "$Chromium\out\Default" $TryDir chrome.exe chrome_proxy.exe *.manifest *.dll *.pak *.dat *.bin *.json `
        /E /PURGE /XD obj gen /NFL /NDL /NJH /NJS /NP | Out-Null
      # robocopy exit codes 0-7 mean success; 8 and up mean some files couldn't be copied.
      if ($LASTEXITCODE -ge 8) { $attention.Add("Couldn't refresh $TryDir. Close the Chromium running from it") }
    }
      $build.finished = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
      $build.minutes = [math]::Round($buildClock.Elapsed.TotalMinutes)
    }

    foreach ($p in $ready) {
      $patchDir = Join-Path $p.repo "$($p.name)/patch"
      $p.builds = $built
      if (-not $built) { continue }
      # Performance, and memory safety outside the weekly pass, only need rechecking when the patch changed, which is
      # the Claude run's job. Their last results carry over.
      $skip = @(if (-not (Test-Pending $p 'performance')) { 'performance' }) + @(if (-not $Weekly -and -not (Test-Pending $p 'memory')) { 'memory' })
      $p.gates = & "$PSScriptRoot/gates.ps1" -Proposal $p.name -Repo $p.repo -Chromium $Chromium -Skip $skip
      if ($null -ne $p.gates.works.ok) { $p.tested = $now }
      $p.tests = if ($p.gates.works.total) { [ordered]@{ passed = $p.gates.works.passed; total = $p.gates.works.total } }
      # Publish early: a patch goes out once it builds and its own tests pass (works). A later check that fails is
      # flagged on its page and the dashboard; it doesn't hold the patch back.
      $failed = @($p.gates.Keys | Where-Object { $p.gates[$_].ok -eq $false })
      if ($failed -and $p.gates.works.ok) {
        $attention.Add("$($p.name): published, but failed $($failed -join ', '); see its results page"); $p.note = "Failed $($failed -join ', ')" }
      if (-not $p.gates.works.ok) { $failed = @('works') + @($failed | Where-Object { $_ -ne 'works' })
        $attention.Add("$($p.name): not published, failed $($failed -join ', ')"); $p.note = "Failed $($failed -join ', ')"
        # The results page shows why, above the results of the version that stays published.
        if (Test-Path "$patchDir/patch.json") {
          & "$PSScriptRoot/save-results.ps1" -PatchDir $patchDir -Gates $p.gates -Revision $revision -Ran $now -Attempt
          if (Test-Path "$patchDir/README.md") { & "$PSScriptRoot/fill-readme.ps1" -PatchDir $patchDir -Proposal $p.name -Family $p.family } }
        continue }
      $p.verified = $now; $p.revision = $revision
      Copy-Item (Join-Path $staging "$($p.name).patch") "$patchDir/$($p.name).patch"
      $meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
      $meta.chromium_revision = $revision; $meta.applies = $true; $meta.builds = $true; $meta.tests = $p.tests; $meta.verified = $now
      Save-Json "$patchDir/patch.json" $meta
      # Keeps the performance and memory results from the last full check; results.json holds every test behind them.
      & "$PSScriptRoot/save-results.ps1" -PatchDir $patchDir -Gates $p.gates -Revision $revision -Ran $now
      & "$PSScriptRoot/fill-readme.ps1" -PatchDir $patchDir -Proposal $p.name -Family $p.family
    }
    # Repeat the tests that were unsteady, on the build they were unsteady in, to see whether the patch is why.
    if (@($ready | Where-Object builds).Count) {
      try { & "$PSScriptRoot/repeat-flaky.ps1" -Chromium $Chromium -ProposalRepos $ProposalRepos -NoPush | Out-Host }
      catch { $attention.Add("Couldn't repeat the unsteady tests: $_") }
    }
    Invoke-Git checkout -q main
    foreach ($repo in $ProposalRepos) {
      git -C $repo add '*/patch/*' README.md
      git -C $repo diff --cached --quiet
      if ($LASTEXITCODE -and -not $NoPush) { Invoke-Git -C $repo commit -q -m "Daily patches for Chromium $($revision.Substring(0,10))"
        # The run takes hours, and the repo may have moved on meanwhile (spec edits, other pushes).
        Invoke-Git -C $repo pull -q --rebase --autostash; Invoke-Git -C $repo push -q }
    }
  } finally { Pop-Location }
}

# 5. Dashboard.
$new = @($proposals | Where-Object needs -eq 'patch').Count
$stale = @($proposals | Where-Object needs -eq 'update')
if ($new) { $attention.Add("$new proposals need a patch") }
foreach ($p in $stale) { $attention.Add("$($p.name): $($p.changed) changed since its patch was made") }
Save-Json "$incubator/status.json" ([ordered]@{
  updated = $now
  chromium = [ordered]@{ revision = $revision; date = git -C $Chromium log -1 --format=%cI $revision }
  build = $build; stack = $stack; attention = @($attention)
  proposals = @($proposals | ForEach-Object { $_.Remove('repo'); $_ })
})
if (-not $NoPush) {
  git -C $incubator add status.json config/flaky-confirmed.json
  if (Test-Path "$incubator/data") { git -C $incubator add data }   # every test attempt that wasn't a first-try pass (flaky.ps1)
  git -C $incubator diff --cached --quiet
  if ($LASTEXITCODE) { Invoke-Git -C $incubator commit -q -m "Daily status $($now.Substring(0,10))"
    # Pick up changes pushed from elsewhere (scripts, pages) so the push is never rejected. If both sides changed
    # status.json, this run's copy wins: -X theirs is the commit being replayed during a rebase.
    Invoke-Git -C $incubator pull -q --rebase --autostash -X theirs; Invoke-Git -C $incubator push -q }
}

# 6. Claude picks up what's flagged: writes or updates one patch, and publishes it only if it passes every check.
if (-not $NoClaude -and ($new -or $stale)) {
  # The prompt names the Windows paths; on another machine, point them at this one's.
  $prompt = (Get-Content "$PSScriptRoot/claude-prompt.md" -Raw).Replace('D:\src\project-incubator', $incubator).Replace('D:\src\Chromium\src', $Chromium)
  foreach ($repo in $ProposalRepos) { $prompt = $prompt.Replace("D:\GitHub\$(Split-Path $repo -Leaf)", $repo) }
  claude -p $prompt --permission-mode acceptEdits
}
