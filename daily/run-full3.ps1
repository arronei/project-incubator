# Full build, fast version: sync Chromium, stack every full-build patch, build Default + Asan, then test with
# fast-pass.ps1 in batches (each batch publishes its patches). The C++ files that the patches change compile first, and a
# compile error there stops the run, with every error listed. A patch that doesn't apply, or that breaks the build
# later, is dropped from this build and reported (the coordinator: one patch must not hold up the build).
param([int]$Batch = 10, [switch]$NoSync, [switch]$NextBuild)
$ErrorActionPreference = 'Stop'
$env:TEMP='D:\src\.tmp'; $env:TMP='D:\src\.tmp'; $env:VPYTHON_VIRTUALENV_ROOT='D:\src\.vpython-root'
$env:INCUBATOR_REPOS='D:\src\pub\HTML-Additions;D:\src\pub\CSS-Additions;D:\src\pub\JavaScript-Additions'
$inc='D:\src\project-incubator'; $src='D:\src\chromium\src'
$started = (Get-Date).ToUniversalTime()
$dropped = [ordered]@{}
. "$inc\daily\flaky.ps1"   # Get-PatchVersion, Save-Stack
. "$inc\daily\archived.ps1"
. "$inc\daily\patch-code.ps1"   # Get-StackedRegressions

function Set-Health($state, $note, $stackNote) {
  Push-Location $inc
  try {
    git pull -q --rebase --autostash
    & "$inc\daily\run.ps1" -DetectOnly -NoClaude *> $null
    $f = "$inc\status.json"; $s = Get-Content $f -Raw | ConvertFrom-Json -AsHashtable
    $s.build = [ordered]@{ state = $state; finished = $null; note = $note }
    if ($stackNote) { $s.stack = [ordered]@{ state = $(if ($dropped.Count) { 'conflicts' } else { 'ok' }); conflicts = @($dropped.Keys); note = $stackNote } }
    [IO.File]::WriteAllText($f, (($s | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
    git add status.json; git commit -q -m "Full build: $note" 2>$null; git pull -q --rebase --autostash; git push -q
  } finally { Pop-Location }
}

"=== full build $(Get-Date -Format s)"
foreach ($r in 'HTML', 'CSS', 'JavaScript') { git -C "D:\src\pub\$r-Additions" pull -q --rebase --autostash }
git -C $inc pull -q --rebase --autostash
Push-Location $src
try {
  if (-not $NoSync) {
    "=== sync $(Get-Date -Format s)"
    # Only main moves: the checkout stays on the last stack, so the switch below rewrites only files that differ.
    # gclient sync runs after the switch, for the new main's dependencies.
    git fetch -q origin main:main; if ($LASTEXITCODE) { throw 'fetching main failed' }
  }
  if ($NextBuild) {
    # Build each repo's next-build branch copy of a patch where it has one (fast-pass.ps1 publishes it with its results).
    # The patches to take from next-build are listed in D:\src\.tmp\next-build.txt (the branch also holds main's
    # copies of every other patch, some older than main's).
    foreach ($r in 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions') {
      git -C "D:\src\.tmp\nb-$r" fetch -q origin next-build; git -C "D:\src\.tmp\nb-$r" reset -q --hard FETCH_HEAD
    }
    $env:INCUBATOR_NEXT = @(Get-Content D:\src\.tmp\next-build.txt | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' }) -join ','
    "=== next-build patches: $env:INCUBATOR_NEXT"
  }
  $rev = git rev-parse main; $short = $rev.Substring(0, 10)
  $sep = @(Get-Content "$inc\config\separate-builds.txt" | % Trim | ? { $_ -and $_ -notlike '#*' })
  $all = foreach ($n in Get-Content "$inc\config\order.txt" | % Trim | ? { $_ -and $_ -notlike '#*' -and $_ -notin $sep }) {
    foreach ($r in 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions') { if (Test-Archived "D:\src\pub\$r" $n) { continue }; $f = "D:\src\pub\$r\$n\patch\$n.patch"; if ($NextBuild -and $n -in ($env:INCUBATOR_NEXT -split ',') -and (Test-Path "D:\src\.tmp\nb-$r\$n\patch\$n.patch")) { $f = "D:\src\.tmp\nb-$r\$n\patch\$n.patch" }; if (Test-Path $f) { [pscustomobject]@{ name = $n; file = $f }; break } } }

  # The old way left the mouse fix uncommitted in the tree; stack-tree.py adds it to the stack (--local), and its
  # switch stops on any uncommitted change.
  if ((@(git diff --name-only) -join ',') -eq 'ui/platform_window/win/win_window.cc') { git checkout -q -- ui/platform_window/win/win_window.cc }
  # A test run that was killed leaves its scratch suites file changed, which would stop every switch from now on.
  git checkout -q -- third_party/blink/web_tests/VirtualTestSuites
  $env:INCUBATOR_BASE = $rev   # fast-pass.ps1: the stack is one commit, so HEAD~N is no longer the Chromium base
  for ($attempt = 1; $attempt -le 6; $attempt++) {
    $list = @($all | ? { $_.name -notin $dropped.Keys })
    # Which version of each patch goes in this build, and which one main has now: the tests start hours later, and
    # fast-pass.ps1 mustn't take a version published meanwhile for the one that's built.
    $versions = [ordered]@{}; $skipTests = @(Get-Content D:\src\.tmp\skip-tests.txt -ErrorAction SilentlyContinue | % Trim)
    foreach ($p in $list) {
      $main = 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions' | % { "D:\src\pub\$_\$($p.name)\patch\$($p.name).patch" } | ? { Test-Path $_ } | select -First 1
      $entry = @{ built = Get-PatchVersion $p.file; file = $p.file; published = $(if ($main) { Get-PatchVersion $main }) }
      # None for a patch whose tests are skipped, so that no other patch's failure is left to it.
      $draft = if ($p.file -like 'D:\src\.tmp\nb-*') { "D:\src\.tmp\$($p.name).patch.json" }
      $entry.regression_tests = @(if ($p.name -notin $skipTests) { Get-StackedRegressions $main $p.file $draft })
      $versions[$p.name] = $entry
    }
    $env:INCUBATOR_STACK = 'D:\src\.tmp\stack-versions.json'
    Save-Stack $env:INCUBATOR_STACK $versions
    "=== stack $($list.Count) patches on $short (attempt $attempt) $(Get-Date -Format s)"
    # A dropped patch stays in the list as --absent: its names stay in the shared lists, so they don't change.
    $absent = @($dropped.Keys | % { '--absent'; $_ })
    $out = python "$inc\tools\stack-tree.py" make --base $rev --local "$inc\config\local-tree\no-cursor-warp.diff" @absent @($all.file) 2>&1 | Out-String
    if ($LASTEXITCODE) {
      $bad = if ($out -match '(?m)^(.*)\.patch: (conflict needs a person|`git am --continue` failed)') { Split-Path $Matches[1] -Leaf }
      if (-not $bad) { $out; Set-Health 'failed' "The patches don't stack on Chromium $short"; throw 'stacking failed, no patch to drop' }
      # Already absent, and even its names don't apply: leave it out entirely (the shared headers then compile again).
      if ($bad -in $dropped.Keys) { "patch $bad left out entirely: its names don't apply either"; $all = @($all | ? name -ne $bad); continue }
      "patch $bad doesn't apply: $(($out -split "`n" | ? { $_ -match 'conflict|error' } | select -Last 2) -join ' ')"
      $dropped[$bad] = "doesn't apply on Chromium $short"
      continue
    }
    python "$inc\tools\stack-tree.py" cost | Select-Object -First 5
    python "$inc\tools\stack-tree.py" switch
    if ($LASTEXITCODE) { git status --short | Select-Object -First 20; Set-Health 'failed' "The Chromium checkout has uncommitted changes; the build didn't start"; throw 'The Chromium checkout has uncommitted changes' }
    # Dependencies follow main: synced when main moved since the last sync (also by run.ps1, which shares this checkout).
    $marker = "$src\.git\incubator\synced"
    if (-not $synced -and (Get-Content $marker -ErrorAction SilentlyContinue) -ne $rev) {
      gclient sync -D --no-history; if ($LASTEXITCODE) { throw 'gclient sync failed' }
      New-Item -ItemType Directory -Force (Split-Path $marker) | Out-Null; Set-Content $marker $rev
    }
    $synced = $true
    Set-Health 'running' "Building $($list.Count) patches together on Chromium $short, started $($started.ToString('u'))" "$($list.Count) patches applied together"
    "=== build Default $(Get-Date -Format s)"
    # The patches' own files first: an error there is ours to fix, and shows in minutes with every other one.
    & "$inc/daily/quick-compile.ps1" -Base $rev -Patches @($list.file) | Tee-Object -Variable quick
    if ($LASTEXITCODE -eq 1) {
      $culprits = if ("$($quick[-1])" -match ' -> (.+)$') { " ($($Matches[1]))" }
      Set-Health 'failed' "Compile errors in the patches' files on Chromium $short$culprits; the full build didn't start"
      throw "compile errors in the patches' files$culprits"
    }
    if ($LASTEXITCODE) { "The quick compile failed without a compile error. The full build will tell more." }
    & "$inc/daily/move-locked.ps1" -Out out/Default   # files a frozen test browser holds
    $log = autoninja -C out/Default chrome blink_tests 2>&1 | Tee-Object -Append -FilePath D:\src\.tmp\full3-build.log | Out-String
    if ($LASTEXITCODE) {
      # Map each file with a compile error back to the patches that change it.
      $files = @([regex]::Matches($log, '(?m)\.\.[\\/]\.\.[\\/]([^\s(]+?)\(\d+,\d+\): (?:fatal )?error') | % { $_.Groups[1].Value -replace '\\', '/' } | Select-Object -Unique)
      $culprits = @(foreach ($f in $files) { foreach ($p in $list) { if (Select-String -Path $p.file -SimpleMatch "+++ b/$f" -Quiet) { $p.name } } }) | Select-Object -Unique
      "build failed in: $($files -join ', ') -> $($culprits -join ', ')"
      if (-not $culprits) { Set-Health 'failed' "The all-patches build failed on Chromium $short" "$($list.Count) patches applied together"; throw 'build failed, no patch to drop' }
      foreach ($c in $culprits) { $dropped[$c] = "breaks the build on Chromium $short ($($files -join ', '))" }
      continue
    }
    break
  }
  if ($attempt -gt 6) { Set-Health 'failed' "The all-patches build failed 6 times on Chromium $short"; throw 'build failed 6 times' }
  "=== dropped: $(($dropped.GetEnumerator() | % { "$($_.Key): $($_.Value)" }) -join '; ')"
  "=== build Asan $(Get-Date -Format s)"
  & "$inc/daily/move-locked.ps1" -Out out/Asan
  autoninja -C out/Asan blink_tests -j 16 2>&1 | Select-Object -Last 5
  if ($LASTEXITCODE) { "ASan build failed" }
} finally { Pop-Location }

Set-Health 'running' "Built on Chromium $short; running each patch's checks" "$($list.Count) patches applied together"
$names = @($list.name)
for ($i = 0; $i -lt $names.Count; $i += $Batch) {
  $chunk = $names[$i..([Math]::Min($i + $Batch, $names.Count) - 1)]
  pwsh -NoProfile -File "$inc\daily\fast-pass.ps1" -Names ($chunk -join ',') -OutRoot "D:\src\.tmp\fast-run3\b$([math]::Floor($i / 10) + 1)" -Offset $i -Total $names.Count
}
$mins = [math]::Round(((Get-Date).ToUniversalTime() - $started).TotalMinutes)
Push-Location $inc
try {
  git pull -q --rebase --autostash
  & "$inc\daily\run.ps1" -DetectOnly -NoClaude *> $null
  $f = "$inc\status.json"; $s = Get-Content $f -Raw | ConvertFrom-Json -AsHashtable
  $s.build = [ordered]@{ state = 'ok'; finished = (Get-Date).ToUniversalTime().ToString('o'); revision = $rev; minutes = $mins; note = '' }
  $s.chromium = [ordered]@{ revision = $rev; date = git -C $src log -1 --format=%cI $rev }
  [IO.File]::WriteAllText($f, (($s | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  git add status.json; git commit -q -m "Full build finished"; git pull -q --rebase --autostash; git push -q
} finally { Pop-Location }
"=== done $(Get-Date -Format s)"
