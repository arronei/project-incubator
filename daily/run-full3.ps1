# Full build, fast version: sync Chromium, stack every full-build patch, build Default + Asan, then test with
# fast-pass.ps1 in batches (each batch publishes its patches). The C++ files that the patches change compile first. A patch
# that doesn't apply or doesn't compile never holds up the others: main's published copy of it is built instead when the
# broken one came from next-build, and otherwise it's left out. What went wrong shows on the health page (build.problems).
#
# nightly.ps1 starts it with -Nightly. By hand, wait until no other run is going (nightly.ps1 waits too).
# -NoSync     stay on the Chromium that's there
# -NextBuild  take the patches named in <root>/.tmp/next-build.txt from the next-build branches
# -Nightly    take every patch from next-build that's newer there than on main (Select-Version in run-state.ps1)
# -Daily      no new Chromium; every check for a patch that hasn't had them all on this Chromium, its own tests for the rest
# -Resume     go on with the run in <root>/.tmp/run-state.json: with the tests that are left, or with the build
# Exit code: 0 finished, 75 GitHub or Chromium's server couldn't be reached and nothing was started, 1 anything else.
# -Revision   take this Chromium commit instead of the newest one ("chromium": "published" in nightly.local.json)
# With $INCUBATOR_SEND set, nothing is pushed to the proposal repos or to this one: daily/send.ps1.
# -PauseAt    from then on it starts no other batch of tests: it ends with exit code 76, and -Resume does the rest. -GoesOn is when that will be.
param([int]$Batch = 10, [switch]$NoSync, [switch]$NextBuild, [switch]$Nightly, [switch]$Daily, [switch]$Resume, [string]$Revision, [datetime]$PauseAt = [datetime]::MaxValue, [datetime]$GoesOn)
$ErrorActionPreference = 'Stop'
$root = $env:INCUBATOR_ROOT ?? 'D:\src'
$tmp = Join-Path $root '.tmp'; $pub = Join-Path $root 'pub'; $src = Join-Path $root 'chromium/src'
# This repository's folder, whatever its name. A copy of this script outside it needs INCUBATOR_HOME.
$inc = $env:INCUBATOR_HOME ?? (Split-Path $PSScriptRoot); $env:INCUBATOR_HOME = $inc
$families = 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions'
$python = $IsWindows ? 'python' : 'python3'
$asanJobs = @(if ($IsWindows) { '-j', '16' })   # that computer hasn't the memory for more
$env:TEMP = $tmp; $env:TMP = $tmp; $env:VPYTHON_VIRTUALENV_ROOT = Join-Path $root '.vpython-root'
$env:INCUBATOR_REPOS = @($families | ForEach-Object { Join-Path $pub $_ }) -join ';'
$env:INCUBATOR_NIGHTLY = $Nightly ? '1' : $null
$stateFile = "$tmp/run-state.json"; $lastFile = "$tmp/last-runs.json"
. "$inc/daily/flaky.ps1"   # Get-PatchVersion, Save-Stack
. "$inc/daily/archived.ps1"
. "$inc/daily/patch-code.ps1"   # Get-StackedRegressions, Get-DraftFile
. "$inc/daily/run-state.ps1"
. "$inc/daily/received.ps1"   # Get-Time
. "$inc/daily/chromium-date.ps1"   # Test-Checked

$last = Read-State $lastFile   # full, latest: when they ended and on what. broken: patches that didn't build. built: the last stack that did.
$last.checked_at ??= @{}   # when that was
$last.checked ??= @{}   # with INCUBATOR_SEND: patches that had every check here -> Chromium and patch version. The published results may come later, or be another computer's
$last.again ??= @{}   # patches that get every check again: name -> Chromium and patch version
$run = if ($Resume) { Read-State $stateFile } else { @{} }
$again = $run.phase -in 'build', 'test'
if ($again) { $Daily = [bool]$run.daily; $Batch = $run.batch; if ($run.revision) { $NoSync = $true } }
else { $run = @{ phase = 'build'; daily = [bool]$Daily; batch = $Batch; started = [datetime]::UtcNow.ToString('o'); problems = @() } }
$started = Get-UtcTime $run.started
$dropped = [ordered]@{}
function Save-Run { Save-State $stateFile $run }
# Plain sentences for a public page: never a path or a message from a program.
function Add-Problem([string]$text) { if ($text -notin $run.problems) { $run.problems = @($run.problems) + $text; "=== problem: $text" } }
function Set-Health($state, $note, $stackNote) {
  $other = @{}
  if ($stackNote) { $other.stack = [ordered]@{ state = $(if ($dropped.Count) { 'conflicts' } else { 'ok' }); conflicts = @($dropped.Keys); note = $stackNote } }
  Set-BuildStatus $inc @{ state = $state; finished = $null; minutes = $null; note = $note; started = $run.started; problems = @($run.problems) } $other "Full build: $note"
}

if (-not $again) { Save-Run }
"=== full build $(Get-Date -Format s)"
foreach ($repo in @($families | ForEach-Object { "$pub/$_" }) + $inc) {
  git -C $repo fetch -q origin; if ($LASTEXITCODE) { "=== GitHub can't be reached; nothing was started"; exit 75 }
  git -C $repo pull -q --rebase --autostash
  if ($LASTEXITCODE) {
    git -C $repo rebase --abort 2>$null
    Set-Health 'failed' "This computer's copy of $(Split-Path $repo -Leaf) has changes that don't fit GitHub's; the build didn't start"
    throw "$repo couldn't be updated"
  }
}

Push-Location $src
try {
  # A test run that was killed leaves its scratch suites file changed, which would stop every switch from now on.
  git checkout -q -- third_party/blink/web_tests/VirtualTestSuites
  $testing = $run.phase -eq 'test' -and "$(git rev-parse HEAD)" -eq $run.commit -and (Test-Path $run.versions)
  if ($testing) {
    $rev = $run.revision; $short = $rev.Substring(0, 10)
    foreach ($k in @($run.dropped.Keys)) { $dropped[$k] = $run.dropped[$k] }
    $env:INCUBATOR_BASE = $rev; $env:INCUBATOR_NEXT = $run.next -join ','; $env:INCUBATOR_STACK = $run.versions
    "=== going on with the run of $($run.started)"
    "=== stack $($run.count) patches on $short (attempt 1) $(Get-Date -Format s)"
  } else {
    if ($again) { "=== starting the build of $($run.started) again"; $run.phase = 'build'; $run.plan = $null; $run.problems = @() }
    if (-not $NoSync -and -not $Daily) {
      "=== sync $(Get-Date -Format s)"
      # Only main moves: the checkout stays on the last stack, so the switch below rewrites only files that differ.
      # gclient sync runs after the switch, for the new main's dependencies.
      if ($Revision) {
        # A checkout without history stays one.
        git fetch -q origin $Revision @(if ("$(git rev-parse --is-shallow-repository)" -eq 'true') { '--depth=1' })
        if (-not $LASTEXITCODE) { git branch -q -f main $Revision }
      } else { git fetch -q origin main:main }
      if ($LASTEXITCODE) { "=== Chromium can't be fetched; nothing was started"; exit 75 }
    }
    $rev = git rev-parse main; $short = $rev.Substring(0, 10)
    $run.revision = $rev; Save-Run
    $broken = $last.broken; if (-not $broken -or $broken.revision -ne $rev) { $broken = @{ revision = $rev; patches = @{} } }

    $next = @()
    if ($NextBuild -or $Nightly) {
      # Build each repo's next-build branch copy of a patch where it has a later one (fast-pass.ps1 publishes it with its results).
      # The branch also holds main's copies of every other patch, some older than main's.
      foreach ($r in $families) {
        git -C "$tmp/nb-$r" fetch -q origin next-build; if ($LASTEXITCODE) { "=== GitHub can't be reached; nothing was started"; exit 75 }
        git -C "$tmp/nb-$r" reset -q --hard FETCH_HEAD
        if ($Nightly) { git -C "$pub/$r" fetch -q origin '+main:refs/remotes/origin/main' '+next-build:refs/remotes/origin/next-build'; if ($LASTEXITCODE) { exit 75 } }
      }
      if (-not $Nightly) { $next = @(Get-Content "$tmp/next-build.txt" | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' }) }
    }
    $sep = @(Get-Content "$inc/config/separate-builds.txt" | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' })
    $unclear = [Collections.Generic.List[string]]::new()   # said after the list is made: whatever is written inside it becomes an entry
    $all = @(foreach ($n in Get-Content "$inc/config/order.txt" | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' -and $_ -notin $sep }) {
      foreach ($r in $families) {
        if (Test-Archived "$pub/$r" $n) { continue }
        $main = "$pub/$r/$n/patch/$n.patch"; $new = "$tmp/nb-$r/$n/patch/$n.patch"
        if (-not (Test-Path $main)) { $main = $null }
        if (-not (Test-Path $new)) { $new = $null }
        if (-not $main -and -not $new) { continue }
        $take = if ($Nightly) { $new ? (Select-Version "$pub/$r" $n) : 'main' } else { $new -and $n -in $next ? 'next' : 'main' }
        if ($take -eq 'unclear') { [void]$unclear.Add($n); $take = 'main' }
        if ($take -eq 'main' -and -not $main) { continue }
        [pscustomobject]@{ name = $n; main = $main; next = $take -eq 'next'; file = $(if ($take -eq 'next') { $new } else { $main }) }
        break
      }
    })
    foreach ($n in $unclear) { Add-Problem "${n}: next-build and the published patch each have changes that the other doesn't, so the published one was built" }
    # A patch that didn't build on this Chromium isn't tried again until it changes: taking it out again would recompile
    # everything its files touch, every night.
    function Skip-Patch($p, [string]$why) {
      $said = $why -replace "doesn't apply", "doesn't fit this Chromium together with the other patches"   # for the page's readers
      if ($p.next -and $p.main) {
        Add-Problem "$($p.name): its new version $said, so the published one was built"
        $p.next = $false; $p.file = $p.main
        $old = $broken.patches["$($p.name) $(Get-PatchVersion $p.file)"]
        if (-not $old) { return }
        $why = $old; $said = $why -replace "doesn't apply", "doesn't fit this Chromium together with the other patches"
      }
      Add-Problem "$($p.name): left out, because it $said"
      $dropped[$p.name] = "$why on Chromium $short"
    }
    function Add-Broken([string]$name, [string]$why) {
      $p = $all | Where-Object name -eq $name | Select-Object -First 1
      $broken.patches["$name $(Get-PatchVersion $p.file)"] = $why; $last.broken = $broken; Save-State $lastFile $last
      Skip-Patch $p $why
    }
    foreach ($p in $all) { if ($why = $broken.patches["$($p.name) $(Get-PatchVersion $p.file)"]) { Skip-Patch $p $why } }

    # Which of the patches that change a file broke it: those that changed since the last stack that built here, if any did.
    function Select-Changed([string[]]$names) {
      if ($last.built.revision -ne $rev) { return $names }
      $new = @($names | Where-Object { $n = $_; $last.built.versions[$n] -ne (Get-PatchVersion ($all | Where-Object name -eq $n).file) })
      if ($new) { $new } else { $names }
    }

    # The old way left the mouse fix uncommitted in the tree; stack-tree.py adds it to the stack (--local), and its
    # switch stops on any uncommitted change.
    if ((@(git diff --name-only) -join ',') -eq 'ui/platform_window/win/win_window.cc') { git checkout -q -- ui/platform_window/win/win_window.cc }
    $env:INCUBATOR_BASE = $rev   # fast-pass.ps1: the stack is one commit, so HEAD~N is no longer the Chromium base
    $env:INCUBATOR_STACK = Join-Path $tmp 'stack-versions.json'
    # Dependencies follow main: synced when main moved since the last sync (also by run.ps1, which shares this checkout).
    function Sync-Dependencies {
      $marker = "$src/.git/incubator/synced"
      if ((Get-Content $marker -ErrorAction SilentlyContinue) -eq $rev) { return }
      gclient sync -D --no-history | Out-Host; if ($LASTEXITCODE) { throw 'gclient sync failed' }
      New-Item -ItemType Directory -Force (Split-Path $marker) | Out-Null; Set-Content $marker $rev
    }
    # Once for each new Chromium, before any patch goes in: content_shell with out/Asan's settings and none of our patches, to compare
    # unsteady memory checks with (nightly.ps1, repeat-flaky.ps1). It's built in out/Asan and copied out, so the build with the
    # patches goes on from it and compiles only what they change. Never once a stack was built on this Chromium: going back to plain files
    # would compile most of Blink again (so not with -Daily, which stays on the same Chromium). Whatever goes wrong here, the run goes on, and those checks count as they do without it.
    $plain = if ($last.plain.revision -eq $rev) { $last.plain } else { @{ revision = $rev; tries = 0; done = $false } }
    if (-not $Daily -and $last.built.revision -ne $rev -and -not $plain.done -and $plain.tries -lt 2) {
      $plain.tries++; $last.plain = $plain; Save-State $lastFile $last
      Set-Health 'running' "Building Chromium $short without patches first, to compare the memory checks with, started $($started.ToString('u'))"
      "=== build Plain $(Get-Date -Format s)"
      try {
        $out = & $python "$inc/tools/stack-tree.py" make --base $rev --local "$inc/config/local-tree/no-cursor-warp.diff" 2>&1 | Out-String
        if ($LASTEXITCODE) { throw "the mouse fix doesn't apply: $out" }
        & $python "$inc/tools/stack-tree.py" switch; if ($LASTEXITCODE) { throw 'the checkout has uncommitted changes' }
        Sync-Dependencies
        & "$inc/daily/move-locked.ps1" -Out out/Asan
        $code = Invoke-Limited ($IsWindows ? 'autoninja.bat' : 'autoninja') (@('-C', 'out/Asan', 'content_shell') + $asanJobs) "$tmp/plain-build.log" ([double]($env:INCUBATOR_PLAIN_MINUTES ?? 360))
        if ($code) { Get-Content "$tmp/plain-build.log" -Tail 5; throw "the build $(if ($code -eq 'stopped') { 'took too long' } else { 'failed' })" }
        & $python "$inc/tools/get-plain-shell.py" --chromium $src --base $rev --name PlainAsanOwn --keep-built; if ($LASTEXITCODE) { throw "it couldn't be copied" }
        $plain.done = $true; Save-State $lastFile $last
      } catch { "=== no build without patches: $_"; Add-Problem 'Chromium without patches couldn''t be built for the memory checks, so Google''s build of it is used' }
    }
    # A fix for a bug of Chromium's own (config/chromium-fixes) that doesn't compile here must not cost a patch or the whole run.
    $noFixes = @()
    function Skip-Fixes([string[]]$Files, [switch]$Any) {
      $fixes = @(Get-BuiltFixes $src | ForEach-Object { $_ -replace '@.*' })
      if ($noFixes -or -not $fixes) { return $false }
      if (-not $Any -and -not @($fixes | Where-Object { $d = "$inc/config/chromium-fixes/$_.diff"; @($Files | Where-Object { Select-String -LiteralPath $d -SimpleMatch "+++ b/$_" -Quiet }).Count }).Count) { return $false }
      $script:noFixes = @('--no-fixes')
      Add-Problem "Built without our fixes for Chromium's own bugs ($($fixes -join ', ')): something they change didn't compile, or no patch explains the error" | Out-Host
      $true
    }
    for ($attempt = 1; $attempt -le 12; $attempt++) {
      $env:INCUBATOR_NEXT = @($all | Where-Object { $_.next }).name -join ','
      if ($env:INCUBATOR_NEXT) { "=== next-build patches: $env:INCUBATOR_NEXT" }
      $list = @($all | Where-Object { $_.name -notin $dropped.Keys })
      if (-not $list) { Set-Health 'failed' "No patch builds on Chromium $short"; throw 'no patch left' }
      # Which version of each patch goes in this build, and which one main has now: the tests start hours later, and
      # fast-pass.ps1 mustn't take a version published meanwhile for the one that's built.
      $versions = [ordered]@{}; $skipTests = @(if (-not $Nightly) { Get-Content "$tmp/skip-tests.txt" -ErrorAction SilentlyContinue | ForEach-Object Trim })
      foreach ($p in $list) {
        $entry = @{ built = Get-PatchVersion $p.file; file = $p.file; published = $(if ($p.main) { Get-PatchVersion $p.main }) }
        # None for a patch whose tests are skipped, so that no other patch's failure is left to it.
        $draft = if ($p.next) { Get-DraftFile "$tmp/$($p.name).patch.json" $p.file }
        $entry.regression_tests = @(if ($p.name -notin $skipTests) { Get-StackedRegressions $p.main $p.file $draft })
        $entry.depends_on = @(Get-StackedDependencies $p.main $p.file $draft)
        $versions[$p.name] = $entry
      }
      # A patch that needs another one builds without it, but isn't tested then, so no other patch's failure is left to it either.
      $waiting = [ordered]@{}
      foreach ($p in $list) { if ($missing = @(Get-MissingPatches $versions[$p.name].depends_on $versions)) { $waiting[$p.name] = $missing; $versions[$p.name].regression_tests = @() } }
      # What a night's result depends on: Chromium, the patches in the build, their tests, and what we correct in Chromium itself. The same as last time: nothing to do.
      $ours = (Get-ChildItem "$inc/config/test-tree/*.diff", "$inc/config/chromium-fixes/*.diff", "$inc/config/local-tree/no-cursor-warp.diff" -ErrorAction Ignore | Sort-Object Name | ForEach-Object { "$($_.Name) $((Get-FileHash $_).Hash)" }) -join ' '
      $key = (@($rev, $ours) + @(foreach ($p in $list) {
        $repo = Split-Path (Split-Path (Split-Path ($p.main ?? $p.file)))
        "$($p.name) $($versions[$p.name].built) $(git -C $repo rev-parse -q --verify "HEAD:$($p.name)/tests" 2>$null)" })) -join '|'
      if ($Daily) {
        $unchecked = @($list | Where-Object { $_.name -notin $waiting.Keys -and 
          -not $(if ($env:INCUBATOR_SEND) { $last.checked[$_.name] -eq "$rev $($versions[$_.name].built) $env:INCUBATOR_SEND" } else { Test-Checked (Split-Path ($_.main ?? $_.file)) $versions[$_.name].built $rev $src }) }).name
        # And what another computer with this system found failing since this one's last checks: only this system can settle it. Once:
        # a failure of its own isn't run again for a better result.
        if ($env:INCUBATOR_SEND) {
          foreach ($p in $list | Where-Object { $_.main -and $_.name -notin $waiting.Keys -and $_.name -notin $unchecked }) {
            $page = Read-State "$(Split-Path $p.main)/results.json"; $since = $last.checked_at[$p.name]
            $open = Get-OpenFailures $page $versions[$p.name].built (Get-TestPlatform)
            if (@($open.Values | Where-Object { $since -and $_ -gt (Get-Time $since) })) { "$($p.name): failed on another computer with this system, so all its checks run again"; $unchecked = @($unchecked) + $p.name }
          }
        }
        # And what failed in the daytime, perhaps only because the computer was busy: every check again, once, at night.
        $unchecked = @($unchecked) + @($list.name | Where-Object { $_ -notin $waiting.Keys -and $last.again[$_] -eq "$rev $($versions[$_].built)" }) | Where-Object { $_ } | Select-Object -Unique
        if ($last.latest.key -eq $key -and -not $unchecked) {
          "=== nothing to build $(Get-Date -Format s)"
          $now = [datetime]::UtcNow.ToString('o')
          Set-BuildStatus $inc @{ state = 'skipped'; finished = $now; last = $now; started = $null; minutes = $null; problems = @($run.problems); note = "Nothing to build: no patch or test changed since the last run" } -Message 'Full build: nothing changed'
          $run.phase = 'done'; Save-Run
          "=== done $(Get-Date -Format s)"
          exit 0
        }
      }
      Save-Stack $env:INCUBATOR_STACK $versions
      "=== stack $($list.Count) patches on $short (attempt $attempt) $(Get-Date -Format s)"
      # A dropped patch stays in the list as --absent: its names stay in the shared lists, so they don't change.
      $absent = @($dropped.Keys | Where-Object { $_ -in $all.name } | ForEach-Object { '--absent'; $_ })
      $out = & $python "$inc/tools/stack-tree.py" make --base $rev --local "$inc/config/local-tree/no-cursor-warp.diff" @noFixes @absent @($all.file) 2>&1 | Out-String
      [regex]::Matches($out, '(?m)^.*(Test correction|Chromium fix) left out.*$').Value
      if ($LASTEXITCODE) {
        $bad = if ($out -match '(?m)^(.*)\.patch: (conflict needs a person|`git am --continue` failed)') { Split-Path $Matches[1] -Leaf }
        # All that git said about it, and nothing about the patches before it. Stacking stops at the first one that fails.
        $why = if ($bad) { $out.Substring($out.IndexOf($Matches[0]) + $Matches[1].Length + 8).Trim() -replace "\r?\nThe patches don't apply together\..*" -replace '\r?\n', "`n    " }
        if (-not $bad) { $out; Set-Health 'failed' "The patches don't stack on Chromium $short"; throw 'stacking failed, no patch to drop' }
        # Already absent, and even its names don't apply: leave it out entirely (the shared headers then compile again).
        if ($bad -in $dropped.Keys) { "patch $bad left out entirely: its names don't apply either"; $all = @($all | Where-Object name -ne $bad); continue }
        "patch $bad doesn't apply: $why"
        Add-Broken $bad "doesn't apply"
        continue
      }
      & $python "$inc/tools/stack-tree.py" cost | Select-Object -First 5
      & $python "$inc/tools/stack-tree.py" switch
      if ($LASTEXITCODE) { git status --short | Select-Object -First 20; Set-Health 'failed' "The Chromium checkout has uncommitted changes; the build didn't start"; throw 'The Chromium checkout has uncommitted changes' }
      try { Sync-Dependencies } catch { Set-Health 'failed' "Chromium's dependencies couldn't be downloaded; the build didn't start"; throw }
      Set-Health 'running' "Building $($list.Count) patches together on Chromium $short, started $($started.ToString('u'))" "$($list.Count) patches applied together"
      "=== build Default $(Get-Date -Format s)"
      # The patches' own files first: an error there is ours to fix, and shows in minutes with every other one.
      & "$inc/daily/quick-compile.ps1" -Base $rev -Patches @($list.file) | Tee-Object -Variable quick
      if ($LASTEXITCODE -eq 1) {
        # The patches that wrote the lines with errors. An error in one of Chromium's own lines names only the patches that change its file.
        $culprits = @(if ("$($quick[-1])" -match ' -> (.+)$') { $Matches[1] -split ', ' })
        # Or a fix of ours for a bug of Chromium. That goes first, also because it moves the lines that stack-tree.py goes by.
        $errorFiles = @(if ("$($quick[-1])" -match '^build failed in: (.*) -> ') { $Matches[1] -split ', ' })
        if (Skip-Fixes $errorFiles -Any:(-not $culprits)) { continue }
        if (-not $culprits) {
          $culprits = @(Select-Changed @($quick | ForEach-Object { if ($_ -match 'patches that change this file: (.+)$') { $Matches[1] -split ', ' } } | Select-Object -Unique))
          if ($culprits) { "build failed in: Chromium's own lines -> $($culprits -join ', ')" }
        }
        $culprits = @($culprits | Where-Object { $_ -in $list.name })
        if (-not $culprits) { Set-Health 'failed' "Compile errors on Chromium $short that no patch explains; the full build didn't start"; throw 'compile errors, no patch to drop' }
        foreach ($c in $culprits) { Add-Broken $c "doesn't compile" }
        continue
      }
      if ($LASTEXITCODE) { "The quick compile failed without a compile error. The full build will tell more." }
      & "$inc/daily/move-locked.ps1" -Out out/Default   # files a frozen test browser holds
      $log = autoninja -C out/Default chrome blink_tests 2>&1 | Tee-Object -Append -FilePath "$tmp/full3-build.log" | Out-String
      if ($LASTEXITCODE) {
        # Map each file with a compile error back to the patches that change it.
        $files = @([regex]::Matches($log, '(?m)\.\.[\\/]\.\.[\\/]([^\s(:]+)(?:\(\d+,\d+\)|:\d+:\d+): (?:fatal )?error') | ForEach-Object { $_.Groups[1].Value -replace '\\', '/' } | Select-Object -Unique)
        if (Skip-Fixes $files) { continue }
        $culprits = @(foreach ($f in $files) { foreach ($p in $list) { if (Select-String -LiteralPath $p.file -SimpleMatch "+++ b/$f" -Quiet) { $p.name } } }) | Select-Object -Unique
        if ($culprits) { $culprits = @(Select-Changed $culprits) }
        "build failed in: $($files -join ', ') -> $($culprits -join ', ')"
        if (-not $culprits -and (Skip-Fixes -Any)) { continue }
        if (-not $culprits) { Set-Health 'failed' "The all-patches build failed on Chromium $short" "$($list.Count) patches applied together"; throw 'build failed, no patch to drop' }
        foreach ($c in $culprits) { Add-Broken $c 'breaks the build' }
        continue
      }
      break
    }
    if ($attempt -gt 12) { Set-Health 'failed' "The all-patches build failed 12 times on Chromium $short"; throw 'build failed 12 times' }
    "=== dropped: $(($dropped.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value)" }) -join '; ')"
    $last.built = @{ revision = $rev; versions = @{} }; foreach ($p in $list) { $last.built.versions[$p.name] = $versions[$p.name].built }
    Save-State $lastFile $last
    "=== build Asan $(Get-Date -Format s)"
    & "$inc/daily/move-locked.ps1" -Out out/Asan
    # Never test on an Asan build of an earlier stack: without this one, the memory checks wait.
    foreach ($try in 1, 2) { autoninja -C out/Asan blink_tests @asanJobs 2>&1 | Select-Object -Last 5; $asan = -not $LASTEXITCODE; if ($asan) { break } }
    if (-not $asan) { 'ASan build failed'; Add-Problem 'The build for the memory checks failed, so they weren''t run' }

    # What to test: every check first, then the patches that only need their own tests.
    foreach ($n in $waiting.Keys) { "=== not tested: $n, because $(Get-MissingText $waiting[$n])"; Add-Problem "${n}: not tested, because $(Get-MissingText $waiting[$n])" }
    $names = @($list.name | Where-Object { $_ -notin $waiting.Keys })
    $full = @(if ($Daily) { $names | Where-Object { $_ -in $unchecked } } else { $names })
    $plan = @(foreach ($own in $false, $true) {
      $part = @(if ($own) { $names | Where-Object { $_ -notin $full } } else { $full })
      for ($i = 0; $i -lt $part.Count; $i += $Batch) { @{ names = @($part[$i..([Math]::Min($i + $Batch, $part.Count) - 1)]); own = $own; tries = 0; done = $false } }
    })
    $run.plan = $plan; $run.count = $names.Count; $run.asan = $asan; $run.key = $key; $run.dropped = $dropped
    $run.next = @($env:INCUBATOR_NEXT -split ',' | Where-Object { $_ }); $run.versions = $env:INCUBATOR_STACK
    $run.commit = git rev-parse HEAD; $run.phase = 'test'; Save-Run
  }
} finally { Pop-Location }

if ($run.paused) { $run.idle = $run.idle + ([datetime]::UtcNow - (Get-UtcTime $run.paused)).TotalMinutes; $run.paused = $null; Save-Run }
Set-Health 'running' "Built on Chromium $short; running each patch's checks" "$($run.count) patches applied together"
# Each batch gets two tries; the second comes after all the others.
$env:INCUBATOR_RUN = "$($started.ToString('o')) $($run.commit)"
foreach ($round in 1, 2) {
  for ($b = 0; $b -lt $run.plan.Count; $b++) {
    $part = $run.plan[$b]
    if ($part.done -or $part.tries -ge $round) { continue }
    if ((Get-Date) -ge $PauseAt) {
      $left = ($run.plan | Where-Object { -not $_.done } | ForEach-Object { $_.names.Count } | Measure-Object -Sum).Sum
      $run.paused = [datetime]::UtcNow.ToString('o'); Save-Run
      Set-Health 'paused' "$left of $($run.count) patches are still to be tested on Chromium $short. It goes on at $($GoesOn.ToUniversalTime().ToString('u'))"
      "=== paused: $left of $($run.count) patches are left $(Get-Date -Format s)"
      exit 76
    }
    $offset = 0; for ($i = 0; $i -lt $b; $i++) { $offset += $run.plan[$i].names.Count }
    $options = @(if ($part.own) { '-OwnOnly' }; if (-not $run.asan) { '-NoAsan' })
    # Its second try doesn't run tests again that had run to the end (fast-pass.ps1), so its time counts from the first.
    $part.began ??= [datetime]::UtcNow.ToString('o'); Save-Run
    $began = (Get-UtcTime $part.began).ToLocalTime(); $folder = Join-Path $tmp "fast-run3/b$($b + 1)"
    pwsh -NoProfile -File "$inc/daily/fast-pass.ps1" -Names ($part.names -join ',') -OutRoot $folder -Offset $offset -Total $run.count @options | Tee-Object -Variable said
    # Counted after it ended: a batch that was cut off with the computer isn't a failed try.
    $part.tries = $round; $part.done = -not $LASTEXITCODE
    foreach ($line in $said) {
      if ($line -match "^FAILED (\S+): (?!left out, because main has another version)") { Add-Problem "$($Matches[1]): its results couldn't be published" }
      if ($line -match '^not published: (\S+) ') { Add-Problem "$($Matches[1]): not published yet, because its own tests don't pass" }
    }
    if ($part.done) {
      $busy = Test-Busy $began (Get-Date) $env:INCUBATOR_BUSY; $stacked = Get-Content $run.versions -Raw | ConvertFrom-Json -AsHashtable
      foreach ($n in $part.names) {
        if ($env:INCUBATOR_SEND -and -not $part.own -and (Test-Path "$folder/$n.json") -and (Get-Item "$folder/$n.json").LastWriteTime -ge $began) {
          $g = Read-State "$folder/$n.json"
          if (@('works', 'memory', 'regressions' | Where-Object { $null -ne $g.$_.ok }).Count -eq 3) { $last.checked[$n] = "$rev $($stacked[$n].built) $env:INCUBATOR_SEND"; $last.checked_at[$n] = [datetime]::UtcNow.ToString('o') }
        }
        if (-not $busy) { if (-not $part.own) { $last.again.Remove($n) }; continue }
        $file = Get-Item "$folder/$n.json" -ErrorAction Ignore
        if (-not $file -or $file.LastWriteTime -lt $began -or -not (Test-MaybeBusy (Get-Content $file -Raw | ConvertFrom-Json -AsHashtable))) { continue }
        $last.again[$n] = "$rev $($stacked[$n].built)"
        Add-Problem "${n}: a test failed or timed out while the computer was also in use, so all its checks run again the next night"
      }
      Save-State $lastFile $last
    }
    if (-not $part.done) { "=== batch $($b + 1) didn't finish"; if ($round -eq 2) { Add-Problem "The checks didn't finish for $($part.names -join ', ')" } }
    Save-Run
  }
}
$now = [datetime]::UtcNow; $mins = [math]::Round(($now - $started).TotalMinutes - $run.idle)
$bad = @($run.plan | Where-Object { -not $_.done }).Count
if ($bad -eq $run.plan.Count) { Set-Health 'failed' "Built on Chromium $short, but no check finished"; throw 'no batch finished' }
$last.latest = @{ finished = $now.ToString('o'); revision = $rev; key = $(if (-not $bad) { $run.key }) }
if (-not $run.daily) { $last.full = @{ started = $run.started; finished = $now.ToString('o'); revision = $rev } }
Save-State $lastFile $last
$build = @{ state = 'ok'; finished = $now.ToString('o'); last = $now.ToString('o'); started = $null; revision = $rev; minutes = $mins; note = ''; problems = @($run.problems) }
if (-not $run.daily) { $build.full = $now.ToString('o') }
try { Remove-OldAttempts ($env:INCUBATOR_ATTEMPTS ?? "$inc/data/attempts") } catch { "=== old attempts couldn't be deleted: $_" }
Set-BuildStatus $inc $build @{ chromium = [ordered]@{ revision = $rev; date = git -C $src log -1 --format=%cI $rev } } 'Full build finished' -Also 'data/attempts'
$run.phase = 'done'; Save-Run
"=== done $(Get-Date -Format s)"
