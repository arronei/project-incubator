<#
.SYNOPSIS
  Web Platform Incubator's daily run: refresh every proposal's Chromium patch, check it, publish it, and update the dashboard.

.DESCRIPTION
  1. Pull the proposal repos and find what changed: new proposals, and proposals whose spec or tests changed since
     their patch was made.
  2. On the weekly run, update Chromium to the latest main. Other days stay on the same Chromium, so only what the
     patches changed compiles again (skipped with -DetectOnly).
  3. After an update, move each proposal's branch onto it, to check each patch still applies alone.
  4. Stack every patch with tools/stack-tree.py, which writes only the files that changed, build once (out\Default,
     plus out\Asan on the weekly run or when a patch changed), run the checks (daily/gates.ps1: all of them for every
     patch on the weekly run and for a changed patch on any day; otherwise the patch's own tests), and publish each
     patch whose own tests pass (works) to <proposal>/patch/, with patch.json and README.md; a later check that fails
     is flagged, not held back (skipped with -DetectOnly).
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
  [switch]$Weekly = ((Get-Date).DayOfWeek -eq 'Sunday'),  # new Chromium, both builds, and every check on every patch
  [switch]$NewChromium = $Weekly  # update Chromium without the weekly checks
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

. "$PSScriptRoot/archived.ps1"
. "$PSScriptRoot/spec-changes.ps1"
. "$PSScriptRoot/flaky.ps1"   # Get-ChromiumFixes
$usedFixes = @{}
function Invoke-Git { git @args; if ($LASTEXITCODE) { throw "git $args failed" } }
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 6).Replace("`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# 1. Proposals and what changed since each patch was made.
$proposals = foreach ($repo in $ProposalRepos) {
  Invoke-Git -C $repo pull -q --ff-only | Out-Host   # Out-Host: an autostash message mustn't join the list
  $family = (Split-Path $repo -Leaf) -replace '-Additions$'
  $repoName = Split-Path $repo -Leaf
  $inArchive = @{}; foreach ($a in Get-Archived $repo) { $inArchive[$a.folder] = $a }
  foreach ($dir in Get-ChildItem $repo -Directory | Where-Object { $_.Name -notin $notProposals -and $_.Name -notlike '.*' -and $_.Name -notlike '_*' -and ((Test-Path "$($_.FullName)/spec") -or (Test-Path "$($_.FullName)/patch")) -and "$repoName/$($_.Name)" -notin $drafts -and -not ((Test-Path "$($_.FullName)/README.md") -and (Select-String "$($_.FullName)/README.md" -Pattern '^\*\*Moved\.\*\*' -Quiet -ErrorAction SilentlyContinue)) }) {   # a "**Moved.**" stub points to the proposal in the other repo
    $name = $dir.Name
    $meta = if (Test-Path "$dir/patch/patch.json") { Get-Content "$dir/patch/patch.json" -Raw | ConvertFrom-Json }
    # An archived proposal is shown as it was at its last commit, so nothing after that counts as a change.
    $a = $inArchive[$name]; $at = $a.commit ?? 'HEAD'
    # What changed in the spec or its tests since the patch was written. The tests' README is only a page about them, so
    # editing it (or a link in it) doesn't make the patch out of date. Neither does a commit whose message has the line
    # "No-Design-Change: true", for edits that change nothing a browser does, such as the license.
    $notDesign = '--invert-grep', '--grep=^No-Design-Change: true$'
    # proposal_commit is the spec the patch matches, and tests_commit, if there, the tests it last passed
    # (record-spec-version.ps1), so a change to the tests is told apart from a change to the spec.
    $since = @($meta.proposal_commit, $meta.tests_commit | Where-Object { $_ })
    # A commit that only touches a spec's open issues doesn't count either (spec-changes.ps1).
    $specChange = Get-SpecChange $repo $name (@($notDesign) + $at + @(if ($since) { '--not', $since[0] }))
    $testChange = git -C $repo log -1 --format=%H @notDesign $at @(if ($since) { @('--not') + $since }) -- "$name/tests" ":(exclude)$name/tests/README.md"
    $changed = if ($specChange -and $testChange) { 'spec and tests' } elseif ($specChange) { 'spec' } elseif ($testChange) { 'tests' }
    if ($meta -and -not $a -and (Test-Path "$dir/patch/results.json")) {   # for the page's note about them
      $r = Get-Content "$dir/patch/results.json" -Raw | ConvertFrom-Json -AsHashtable
      foreach ($g in @($r.gates.Values) + @($r.attempt.gates.Values)) { foreach ($f in $g.chromium_fixes) { $usedFixes["$f"] = $true } }
    }
    $p = [ordered]@{ family = $family; name = $name; repo = $repo; patch = $null; applies = $null; builds = $null
                     tests = $null; gates = $meta.gates; verified = $null; flag = $meta.flag; needs = $null; changed = $null; note = ''
                     separate = $name -in $separateBuilds }
    # Where the dashboard links the proposal's name: its spec on GitHub Pages, or the proposal's own page if it has none there.
    $p.spec = if (Test-Path "$dir/spec/index.html") { "$name/spec/" } else { "$name/" }
    # The native-only demo (no polyfill), which the dashboard links after Diff, when the proposal has one.
    $p.demo = if (Test-Path "$dir/demo/index.html") { "$name/demo/" }
    if ($a) { $p.archived = [ordered]@{ date = $a.archived; reason = $a.reason; replaced_by = $a.replaced_by; commit = $a.commit; title = $a.name } }
    elseif (Test-Path "$incubator/work/$name.md") { $attention.Add("$($name): the last attempt didn't pass every check; see work/$name.md") }
    if (-not $meta -and "$repoName/$($dir.Name)" -in $level2) { $p.note = 'Level 2: no patch' }
    elseif (-not $meta) { $p.needs = 'patch'; $p.note = 'Needs a patch' }
    else {
      $p.patch = "$name.patch"; $p.applies = $meta.applies; $p.builds = $meta.builds; $p.tests = $meta.tests
      $p.verified = $meta.verified; $p.revision = $meta.chromium_revision; $p.built_on = $meta.built_on   # a label, not shown on any page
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

# Archived proposals only go on the dashboard, in a section of their own. Nothing below builds, tests or counts them.
$archived = @($proposals | Where-Object archived)
$proposals = @($proposals | Where-Object { -not $_.archived })

# The last run's results: a day with nothing new to build reuses them.
$previous = if (Test-Path "$incubator/status.json") { Get-Content "$incubator/status.json" -Raw | ConvertFrom-Json }
$build = [ordered]@{ state = 'not-run'; finished = $null; note = 'Skipped: detect-only run' }
$stack = [ordered]@{ state = 'not-run'; conflicts = @(); note = 'Skipped: detect-only run' }
$revision = if (Test-Path $Chromium) { git -C $Chromium rev-parse origin/main }
# A detect-only run (publish-written runs one) keeps the last build's tiles: it didn't build anything itself.
if ($DetectOnly -and $previous.build) {
  $build = $previous.build; $stack = $previous.stack; if ($previous.chromium.revision) { $revision = $previous.chromium.revision }
}

if (-not $DetectOnly) {
  if (Get-Process ninja, siso -ErrorAction SilentlyContinue) { throw 'A Chromium build is running. Try again when it finishes.' }
  Push-Location $Chromium
  try {
    $stackTree = "$incubator/tools/stack-tree.py"
    # 2. Latest Chromium, on the weekly run. Nothing here checks out main: going there and back writes every patched
    # file again, and the build tool compiles everything that includes a file written again, changed or not.
    Invoke-Git checkout -q --detach
    if ($NewChromium) { Invoke-Git fetch -q origin main; Invoke-Git branch -q -f main origin/main }
    $revision = git rev-parse main
    # Dependencies follow main: synced when main hasn't moved since the last sync (run-full3.ps1 shares the marker).
    $syncMarker = Join-Path $Chromium '.git/incubator/synced'
    $synced = (Get-Content $syncMarker -ErrorAction SilentlyContinue) -eq $revision
    $build.state = 'ok'; $build.note = ''

    # 3. Each patch on its own: does it still apply to this Chromium?
    $staging = Join-Path ([IO.Path]::GetTempPath()) 'incubator-patches'; Remove-Item -Recurse $staging -ErrorAction SilentlyContinue
    New-Item -ItemType Directory $staging | Out-Null
    function Export-Patch($name) {
      # --output, not a PowerShell pipe: piping drops the line breaks.
      git format-patch -1 "--output=$(Join-Path $staging "$name.patch")" "incubator/$name" | Out-Null
    }
    # In config/order.txt's order, where a patch that builds on another comes after it.
    $order = @(Get-Content "$incubator/config/order.txt" | ForEach-Object { $_.Trim() })
    $withPatch = @($proposals | Where-Object patch | Sort-Object { $i = $order.IndexOf($_.name); $i -lt 0 ? $order.Count : $i }, { $_.name })
    foreach ($p in $withPatch) { Export-Patch $p.name }
    $ready = @(foreach ($p in $withPatch) {
      $dependsOn = @((Get-Content "$($p.repo)/$($p.name)/patch/patch.json" -Raw | ConvertFrom-Json).depends_on | Where-Object { $_ })
      $p.applies = $true
      git merge-base --is-ancestor main "incubator/$($p.name)"
      if ($LASTEXITCODE) {
        $needs = @($dependsOn | ForEach-Object { '--needs'; Join-Path $staging "$_.patch" })
        $moved = python3 $stackTree rebase --base main @needs (Join-Path $staging "$($p.name).patch") 2>$null
        $p.applies = -not $LASTEXITCODE
        if ($p.applies) { Invoke-Git branch -q -f "incubator/$($p.name)" $moved }
        else { $attention.Add("$($p.name): patch no longer applies to Chromium $($revision.Substring(0,10))") }
      }
      if ($p.applies) { $p }
    })
    # Exported again only now: while one patch moves, the ones it builds on must still be the versions it was made with.
    foreach ($p in $ready) { Export-Patch $p.name }

    # 4. All of them together, built once in out\Default and out\Asan, then each proposal's checks (daily/gates.ps1).
    # A patch whose own tests fail isn't published: the last published one stays and it's flagged.

    # Patches in config/separate-builds.txt get builds of their own, never this shared one.
    $ready = @($ready | Where-Object name -notin $separateBuilds)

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
    if ($quiet) { git diff --quiet $previous.build.revision main -- @touched; $quiet = $LASTEXITCODE -eq 0 }
    if ($quiet) {
      $build = [ordered]@{ state = 'skipped'; finished = $previous.build.finished; full = $previous.build.full; full_revision = $previous.build.full_revision; revision = $previous.build.revision; patches = $fingerprint
                           note = "Nothing to build: no Blink or patched-file changes since Chromium $($previous.build.revision.Substring(0,10))" }
      $stack = $previous.stack
      foreach ($a in $previous.attention | Where-Object { $_ -match ': not published|doesn''t build' }) { $attention.Add($a) }
      foreach ($p in $ready) { $p.note = ($previous.proposals | Where-Object name -eq $p.name).note ?? '' }
      $ready = @()
    }

    # What goes in the build: each patch's file, or $null for a patch held back, whose names stay in the shared lists.
    $use = [ordered]@{}; foreach ($p in $ready) { $use[$p.name] = Join-Path $staging "$($p.name).patch" }
    # The last version that built on this Chromium: what a patch held back falls back to.
    function Get-LastBuilt($name) { $f = python3 $stackTree last-built --base main $name 2>$null; if (-not $LASTEXITCODE) { $f } }
    # Changed: its lines differ from the published patch's. A rebase onto a new Chromium alone doesn't count, so a
    # Chromium update doesn't make every patch rerun every check (the weekly run does those anyway).
    . "$PSScriptRoot/flaky.ps1"
    # One that already built in this form on this Chromium (and failed its tests, so it isn't published) isn't changed again.
    $changedPatches = @($ready | Where-Object { $file = Join-Path $staging "$($_.name).patch"; $last = Get-LastBuilt $_.name
      (Get-PatchVersion $file) -ne (Get-PatchVersion (Join-Path $_.repo "$($_.name)/patch/$($_.name).patch")) -and
      -not ($last -and (Get-FileHash $last).Hash -eq (Get-FileHash $file).Hash) } | ForEach-Object name)
    # A Chromium that hasn't had every check on every patch yet (a weekly run that stopped early, or -NewChromium):
    # today's run does them.
    $fullRevision = $previous.build.full_revision ?? $previous.build.revision
    $newBase = [bool]($fullRevision -and $revision -ne $fullRevision)
    $heldBack = [ordered]@{}   # name -> why

    # Leave a patch's new version out: its last version that built on this Chromium takes its place, if there is one.
    function Hold-Back($name, $why) {
      $last = Get-LastBuilt $name
      $use[$name] = if ($last -and -not $heldBack.Contains($name) -and $last -ne $use[$name]) { $last }
      $heldBack[$name] = $why
    }
    # Stack what's in $use and move the checkout to it, writing only the files that differ. Returns whether it worked.
    function Set-Stack {
      while ($true) {
        $names = @($use.Keys); if (-not $names) { $stack.note = 'No patches yet' }
        $absent = @($names | Where-Object { -not $use[$_] } | ForEach-Object { '--absent'; $_ })
        $local = @(if ($IsWindows) { Get-ChildItem "$incubator/config/local-tree/*.diff" | ForEach-Object { '--local'; $_.FullName } })
        $files = @($names | ForEach-Object { $use[$_] ?? (Join-Path $staging "$_.patch") })
        $out = python3 $stackTree make --base main @absent @local @files 2>&1 | Out-String
        if (-not $LASTEXITCODE) { [regex]::Matches($out, '(?m)^.*(Test correction|Chromium fix) left out.*$').Value | Out-Host; break }
        # A patch that conflicts with the ones before it is held back, and the rest go on.
        $clash = if ($out -match '(?m)^(.*)\.patch: (conflict needs a person|`git am --continue` failed)') { Split-Path $Matches[1] -Leaf }
        if ($clash -and $use.Contains($clash) -and -not $use[$clash]) { $use.Remove($clash); continue }   # absent, and even its names don't apply: leave it out entirely
        if (-not $clash -or -not $use[$clash]) { Write-Host $out; $stack.state = 'conflicts'; $attention.Add('Some patches don''t apply together: see the All patches together tile'); return $false }
        $stack.conflicts = @($stack.conflicts) + $clash
        Hold-Back $clash 'conflicts with another patch'
      }
      # For gates.ps1: what's in the build. A patch held back isn't, unless its last version that built is.
      $entries = [ordered]@{}; foreach ($n in $names | Where-Object { $use[$_] }) {         # Its regression tests, when they run today.
        $facts = "$(($ready | Where-Object name -eq $n).repo)/$n/patch/patch.json"
        $tests = @(if (($Weekly -or $newBase -or $n -in $changedPatches) -and (Test-Path $facts)) { (Get-Content $facts -Raw | ConvertFrom-Json).regression_tests })
        $needs = @(if (Test-Path $facts) { (Get-Content $facts -Raw | ConvertFrom-Json).depends_on | Where-Object { $_ } })
        $entries[$n] = @{ built = Get-PatchVersion $use[$n]; file = $use[$n]; regression_tests = $tests; depends_on = $needs } }
      $env:INCUBATOR_STACK = Join-Path $staging 'stack.json'; Save-Stack $env:INCUBATOR_STACK $entries
      $stack.state = if ($stack.conflicts) { 'conflicts' } else { 'ok' }
      $stack.note = "$(@($names | Where-Object { $use[$_] }).Count) patches applied together"
      python3 $stackTree cost | Out-Host
      git -C $Chromium checkout -q -- third_party/blink/web_tests/VirtualTestSuites   # a killed test run's scratch change would stop the switch
      python3 $stackTree switch | Out-Host
      if ($LASTEXITCODE) { throw 'The Chromium checkout has uncommitted changes' }
      if (-not $script:synced) {
        gclient sync -D --no-history | Out-Host; if ($LASTEXITCODE) { throw 'gclient sync failed' }
        New-Item -ItemType Directory -Force (Split-Path $syncMarker) | Out-Null; Set-Content $syncMarker $revision; $script:synced = $true
      }
      $true
    }
    # Compile the stack. Returns $null when it builds, else the errors' places as file:line.
    function Get-CompileErrors {
      # Just the changed C++ files first: a compile error shows in minutes, not after the full build.
      $log = & "$PSScriptRoot/quick-compile.ps1" -Patches @($use.Values | Where-Object { $_ }) 2>&1 | Tee-Object -Variable lines | Out-String; $lines | Out-Host
      if (-not $LASTEXITCODE) {
        & "$PSScriptRoot/move-locked.ps1" -Out out/Default | Out-Host   # files a frozen test browser holds
        $log = autoninja -C out/Default -k 20 chrome blink_tests 2>&1 | ForEach-Object { Write-Host $_; "$_" } | Out-String
        if (-not $LASTEXITCODE) { return $null }
      }
      # clang writes file:12:3: error, clang-cl file(12,3): error.
      $places = @([regex]::Matches($log, '(?m)((?:third_party|chrome|content|services|components|ui)[^\s:(]*)[:(](\d+)[:,]\d+\)?: (?:fatal )?error') |
        ForEach-Object { "$($_.Groups[1].Value):$($_.Groups[2].Value)" } | Select-Object -Unique)
      if ($places) { , $places } else { , @('unknown') }
    }
    function Build-Stack {
      for ($try = 1; $try -le 6; $try++) {
        if (-not (Set-Stack)) { return $false }
        $places = Get-CompileErrors
        if ($null -eq $places) { return $true }
        # The patches that wrote the lines with errors are held back, and the rest build again. An error in Chromium's
        # own lines names nobody: a person has to look.
        $names = @(if ($places[0] -ne 'unknown') { python3 $stackTree who @places } ) | Where-Object { $_ -and $use[$_] }
        if (-not $names) { return $false }
        foreach ($n in $names) { Hold-Back $n "doesn't build on Chromium $($revision.Substring(0,10))" }
      }
      $false
    }

    if (-not $quiet) {
      $buildClock = [Diagnostics.Stopwatch]::StartNew()
      $built = Build-Stack
      foreach ($n in $heldBack.Keys) {
        $p = $ready | Where-Object name -eq $n
        $p.builds = $false; $p.note = if ($heldBack[$n] -like 'doesn*') { 'Doesn''t build' } else { 'Conflicts with another patch' }
        $attention.Add("$($n): $($heldBack[$n]); not published")
      }
      $ready = @($ready | Where-Object { -not $heldBack.Contains($_.name) })
      if ($built) { python3 $stackTree built --base main @($use.Values | Where-Object { $_ -and (Split-Path $_) -eq $staging }) }
      # The memory-safety check runs when a patch is new or changed (the Claude run) and weekly over every patch.
      if ($built -and ($Weekly -or $newBase -or $pendingMemory -or $changedPatches)) { & "$PSScriptRoot/move-locked.ps1" -Out out/Asan | Out-Host; autoninja -C out/Asan blink_tests -j 16; $built = -not $LASTEXITCODE }   # -j 16: ASan runs out of memory at full parallelism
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
      # For the health page: the last run that did every check on every patch, and what this one did.
      $fullRun = $built -and ($Weekly -or $newBase)
      $build.full = if ($fullRun) { $now } else { $previous.build.full }
      $build.full_revision = if ($fullRun) { $revision } else { $fullRevision }
      if ($built -and -not $fullRun) {
        $n = @($ready | Where-Object name -in $changedPatches).Count
        $build.note = "$n $($n -eq 1 ? 'patch' : 'patches') changed and got every check. The other $(@($ready).Count - $n) reran only their own tests."
      }
      $build.finished = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
      $build.minutes = [math]::Round($buildClock.Elapsed.TotalMinutes)
    }

    foreach ($p in $ready) {
      $patchDir = Join-Path $p.repo "$($p.name)/patch"
      $p.builds = $built
      if (-not $built) { continue }
      if ($missing = @(Get-MissingPatches ((Read-Stack)[$p.name].depends_on) (Read-Stack))) { $attention.Add("$($p.name): not tested, because $(Get-MissingText $missing)"); continue }
      # The weekly run does every check on every patch, except performance, which only reruns when the patch changed or
      # it has no result. Between them, a patch that didn't change runs its own tests; its other results carry over.
      $whole = $Weekly -or $newBase -or $p.name -in $changedPatches
      $skip = @(if ($p.name -notin $changedPatches -and -not (Test-Pending $p 'performance')) { 'performance' }) +
              @(foreach ($g in 'memory', 'regressions') { if (-not $whole -and -not (Test-Pending $p $g)) { $g } })
      $p.gates = & "$PSScriptRoot/gates.ps1" -Proposal $p.name -Repo $p.repo -Chromium $Chromium -Skip $skip -PatchFile (Join-Path $staging "$($p.name).patch")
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
    # A patch whose code breaks a test with its feature off runs that test from now on.
    Add-RegressionTests @($ready | ForEach-Object { $_.gates.memory.items; $_.gates.regressions.items } | Where-Object { $_ }) $ProposalRepos | Out-Null
    # Repeat the tests that were unsteady, on the build they were unsteady in, to see whether the patch is why.
    if (@($ready | Where-Object builds).Count) {
      try { & "$PSScriptRoot/repeat-flaky.ps1" -Chromium $Chromium -ProposalRepos $ProposalRepos -NoPush | Out-Host }
      catch { $attention.Add("Couldn't repeat the unsteady tests: $_") }
    }
    $env:INCUBATOR_STACK = $null   # the Claude run's builds are its own
    # The checkout stays on the stack: the next run moves straight from it to the next one.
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
  # Fixes for Chromium's own bugs that published results were made with, until Chromium has them (config/chromium-fixes).
  chromium_fixes = @(Get-ChromiumFixes | Where-Object { $_.note -and $usedFixes[$_.name] } | ForEach-Object note)
  chromium = [ordered]@{ revision = $revision; date = $(if (Test-Path $Chromium) { git -C $Chromium log -1 --format=%cI $revision } else { $previous.chromium.date }) }   # the refresh job on GitHub has no Chromium
  build = $build; stack = $stack; attention = @($attention)
  proposals = @($proposals | ForEach-Object { $_.Remove('repo'); $_ })
  archived = @($archived | ForEach-Object { $_.Remove('repo'); $_ })
})
if (-not $NoPush) {
  git -C $incubator add status.json config/flaky-confirmed.json
  if (Test-Path "$incubator/data") { git -C $incubator add data }   # every test attempt that wasn't a first-try pass (flaky.ps1)
  $paths = @('status.json', 'config/flaky-confirmed.json', 'data' | Where-Object { git -C $incubator diff --cached --name-only -- $_ })   # nothing else that someone added
  if ($paths) { Invoke-Git -C $incubator commit -q -m "Daily status $($now.Substring(0,10))" -- @paths
    # Pick up changes pushed from elsewhere (scripts, pages) so the push is never rejected. If both sides changed
    # status.json, this run's copy wins: -X theirs is the commit being replayed during a rebase.
    Invoke-Git -C $incubator pull -q --rebase --autostash -X theirs; Invoke-Git -C $incubator push -q }
}

# 6. Claude picks up what's flagged: writes or updates one patch, and publishes it only if it passes every check.
if (-not $NoClaude -and ($new -or $stale)) {
  # The prompt names the Windows paths; on another machine, point them at this one's.
  $prompt = (Get-Content "$PSScriptRoot/claude-prompt.md" -Raw).Replace('D:\GitHub\wpi', $incubator).Replace('D:\src\Chromium\src', $Chromium)
  foreach ($repo in $ProposalRepos) { $prompt = $prompt.Replace("D:\GitHub\$(Split-Path $repo -Leaf)", $repo) }
  claude -p $prompt --permission-mode acceptEdits
}
