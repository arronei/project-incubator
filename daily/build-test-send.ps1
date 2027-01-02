# Builds patches together on a computer without push access to the proposal repos, tests each one with gates.ps1, and sends
# the results with tools/send-results.py. GitHub publishes them (daily/publish-results.ps1). Written for Linux.
#
#   pwsh daily/build-test-send.ps1 -Proposals HTML/toasts,CSS/connectors -Base <commit> -Label linux-1 [-NextBuild] [-Memory | -MemoryOnly] [-DryRun]
#
# -Proposals  the patches to stack, in order, with any that they build on.
# -Base       the Chromium commit to stack them on. It must be in the checkout already.
# -NextBuild  take a patch's next-build version where it has one. The tests always come from main.
# -Memory     also build out/Asan and run the memory check. Performance is only measured on the PC that always does it.
# -MemoryOnly only that check and its build, for a version whose other results were sent before. It needs a published version.
# -OwnOnly    of the web tests only each patch's own, for many patches at once. Chromium's existing ones stay as they are on the page.
# -DryRun     build and test, but only write the result files.
#
# Before this: depot_tools in PATH, a clean Chromium checkout in $INCUBATOR_CHROMIUM, clones of the proposal repos that
# nothing else uses in $INCUBATOR_REPOS_DIR, and send-results.py's own setup.
# $INCUBATOR_TEST_TARGETS names what to build for the web tests beside chrome, instead of everything run_web_tests.py can
# use. "content_shell" is enough where that's too big a build and out/ has an image_diff already, but a test that needs one of
# Chromium's generated test files (fake devices, for example) then fails with every feature off too.
# $INCUBATOR_PLAIN_TARGET names a folder under out/ with a content_shell without patches (-PlainTarget in repeat-flaky.ps1).
# When it's set, a test that was unsteady is repeated before the results are sent, with the feature on, with every feature
# off and in that plain content_shell, and the results say what came out. Without it, an unsteady test just counts.
# $INCUBATOR_PLAIN_ASAN_TARGET names one with AddressSanitizer (-PlainAsanTarget), for the memory check's unsteady tests.
# -Proposals open takes the published patches with a check that failed on Linux and hasn't passed there since: only Linux can settle
# that. Each once: not again for the same version and Chromium, unless another computer found a failure later. It ends at
# once when there are none, so it can start after every other run. With -Memory it also takes those whose memory check failed.
# $INCUBATOR_RUNS (default ~/incubator-runs) gets a folder for each run with record.json (what was built and tested),
# the patches as built and each patch's results, and the steps for the private status page (step-record.ps1).
# -Then: what comes after the run, for that page, one or more texts with ; between them.
param(
  [Parameter(Mandatory)][string]$Proposals,
  [Parameter(Mandatory)][string]$Base,
  [Parameter(Mandatory)][string]$Label,
  [switch]$NextBuild, [switch]$Memory, [switch]$MemoryOnly, [switch]$OwnOnly, [switch]$DryRun,
  [string]$Then,
  [string]$Chromium = $env:INCUBATOR_CHROMIUM,
  [string]$Repos = $env:INCUBATOR_REPOS_DIR,
  [string]$Runs = ($env:INCUBATOR_RUNS ?? "$HOME/incubator-runs")
)
$ErrorActionPreference = 'Stop'; $PSNativeCommandUseErrorActionPreference = $false
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/archived.ps1"
. "$PSScriptRoot/step-record.ps1"
. "$PSScriptRoot/received.ps1"        # Get-Time
. "$PSScriptRoot/chromium-date.ps1"   # Get-OpenFailures
$tools = "$PSScriptRoot/../tools"
$open = $Proposals -eq 'open'
if ($OwnOnly -and ($open -or $Memory -or $MemoryOnly)) { throw '-OwnOnly goes with a list of patches, and with no memory check' }
$list = @(if (-not $open) { $Proposals -split '[,\s]+' | Where-Object { $_ } })
foreach ($p in $list) { if ($p -cnotmatch '^(HTML|CSS|JavaScript)/[a-z0-9][a-z0-9-]*$') { throw "$p should be a family and a proposal, such as HTML/toasts" } }
if (-not $Chromium -or -not $Repos) { throw 'Set INCUBATOR_CHROMIUM and INCUBATOR_REPOS_DIR' }
if ($MemoryOnly) { $Memory = $true }
if ($open -and $NextBuild) { throw '-Proposals open is for published patches, without -NextBuild' }
# When this computer last ran each check of a patch, and on what: "family/proposal check" -> key, at.
$doneFile = "$Runs/checked.json"; $done = if (Test-Path $doneFile) { Get-Content $doneFile -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
if ($open) {
  $at = git -C $Chromium rev-parse --verify --quiet "$Base^{commit}"; if ($LASTEXITCODE) { throw "$Base isn't in $Chromium" }
  $want = @(if (-not $MemoryOnly) { 'works', 'regressions' }; if ($Memory) { 'memory' })
  $list = @(foreach ($r in Get-ChildItem $Repos -Directory -Filter '*-Additions' | Sort-Object Name) {
    $f = $r.Name -replace '-Additions$'; git -C $r fetch -q origin main; if ($LASTEXITCODE) { throw "Couldn't fetch $($r.Name)" }
    foreach ($file in git -C $r ls-tree -r --name-only origin/main | Where-Object { $_ -cmatch '^[a-z0-9][a-z0-9-]*/patch/results\.json$' }) {
      $n = ($file -split '/')[0]; $text = Read-Git @('-C', "$r", 'show', "origin/main:$n/patch/$n.patch"); if (-not $text -or (Test-Archived $r $n)) { continue }
      $version = Get-PatchTextVersion $text
      $failed = Get-OpenFailures ((Read-Git @('-C', "$r", 'show', "origin/main:$file")) -join "`n" | ConvertFrom-Json -AsHashtable) $version 'linux'
      $again = @($failed.Keys | Where-Object { $_ -in $want -and -not ($done["$f/$n $_"].key -eq "$at $version" -and (Get-Time $done["$f/$n $_"].at) -ge $failed[$_]) })
      if ($again) { Write-Host "$f/$n`: $(($again | Sort-Object) -join ', ') failed on Linux"; "$f/$n" }
    }
  })
  if (-not $list) { Write-Host 'No check has to run again on Linux.'; exit 0 }
}
$started = [datetime]::UtcNow
$run = "$Runs/$($started.ToString('yyyyMMdd-HHmmss'))"; New-Item -ItemType Directory $run | Out-Null
$env:INCUBATOR_ATTEMPTS = "$Runs/attempts"   # this computer can't push them to web-platform-incubator
function Utc { [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
function Step($name, [scriptblock]$do) {
  Write-StepStart $name; $rc = 1; $clock = [Diagnostics.Stopwatch]::StartNew()
  try { & $do; $rc = 0 } finally {
    Write-StepEnd $name $rc
    if (-not $rc -and -not ($MemoryOnly -and $name -eq 'build')) { $times[$name] = [math]::Max(1, [math]::Round($clock.Elapsed.TotalMinutes)); try { $times | ConvertTo-Json | Set-Content $timesFile } catch { } }
  }
}
# Runs repeat-flaky.ps1 on these results, in a folder of the run's own. If it fails, they're sent as they were, and still count.
function Repeat-Unsteady($p, $repo, $ran) {
  try {
    $dir = "$run/repeat/$($p.family)-Additions/$($p.proposal)/patch"; New-Item -ItemType Directory -Force $dir | Out-Null
    Copy-Item "$run/$($p.file)" "$dir/$($p.proposal).patch"; Copy-Item "$run/$($p.proposal).meta.json" "$dir/patch.json"
    & "$PSScriptRoot/save-results.ps1" -PatchDir $dir -Gates $ran -Revision $revision -Attempt
    & "$PSScriptRoot/repeat-flaky.ps1" -Proposal $p.proposal -Chromium $Chromium -ProposalRepos "$run/repeat/$($p.family)-Additions" -PlainTarget "$plain" -PlainAsanTarget "$plainAsan" `
      -Base $revision -OutRoot "$run/repeat/out" -ConfirmedList "$run/repeat/flaky-confirmed.json" -ResultsOnly | Out-Host
    $after = (Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable).attempt.gates
    $new = [ordered]@{}
    foreach ($k in $ran.Keys) {
      $new[$k] = [ordered]@{}; foreach ($x in $ran[$k].Keys) { $new[$k][$x] = $ran[$k][$x] }
      foreach ($x in 'ok', 'detail', 'items') { $new[$k][$x] = $after[$k][$x] }
      if ($new[$k].ok -ne $ran[$k].ok -or $new[$k].detail -ne $ran[$k].detail) { "{0,-12} {1,-6} {2} (after the repeats)" -f $k, $new[$k].ok, $new[$k].detail | Out-Host }
    }
    $new
  } catch { Write-Host "=== $($p.proposal): the unsteady tests couldn't be repeated, so they count: $_"; $ran }
}
function Assert-Clean($dir) { if (git -C $dir status --porcelain --untracked-files=no --ignore-submodules=all) { throw "$dir has uncommitted changes" } }

# For the private status page. How long a step took the last time here; before that, a rough guess.
$timesFile = "$Runs/step-times.json"; $times = try { Get-Content $timesFile -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable } catch { @{} }
$plan = @([ordered]@{ name = 'build'; label = $MemoryOnly ? 'Put the patches together' : 'Build'; minutes = $MemoryOnly ? 5 : ($times.build ?? 120) }
  if ($Memory) { [ordered]@{ name = 'asan'; label = 'Build for the memory check'; minutes = $times.asan ?? 120 } }
  foreach ($p in $list) { [ordered]@{ name = $p; label = "$(($p -split '/')[1]): tests$(if (@($list | Where-Object { ($_ -split '/')[1] -eq ($p -split '/')[1] }).Count -gt 1) { " ($(($p -split '/')[0]))" })"; minutes = $times[$p] ?? 15 } })

# What this run builds and tests, copied and written down first: the clones may move on while it runs.
$families = @($list | ForEach-Object { ($_ -split '/')[0] } | Select-Object -Unique)
$tested = @{}
foreach ($f in $families) {
  $r = "$Repos/$f-Additions"; Assert-Clean $r
  git -C $r fetch -q origin main next-build; if ($LASTEXITCODE) { throw "Couldn't fetch $f-Additions" }
  git -C $r checkout -q --detach origin/main; if ($LASTEXITCODE) { throw "Couldn't move $r to main" }
  $tested[$f] = git -C $r rev-parse HEAD
}
$patches = @(foreach ($p in $list) {
  $f, $n = $p -split '/'; $r = "$Repos/$f-Additions"; if (Test-Archived $r $n) { throw "$p is archived" }; $path = "$n/patch/$n.patch"; $file = "$run/$n.patch"; $from = 'origin/main'
  if ($NextBuild) { git -C $r cat-file -e "origin/next-build:$path" 2>$null; if (-not $LASTEXITCODE) { $from = 'origin/next-build' } }
  git -C $r show "${from}:$path" > $file; if ($LASTEXITCODE) { throw "$p has no patch on $from" }
  # The switches and tests that belong to this version: main's patch.json, with what the version changes in it (as publish-results.ps1 does).
  $meta = [ordered]@{}
  foreach ($ref in 'origin/main', $from | Select-Object -Unique) {
    if ($facts = Read-Git '-C', $r, 'show', "${ref}:$n/patch/patch.json") {
      $new = $facts -join "`n" | ConvertFrom-Json -AsHashtable
      foreach ($k in 'flag', 'driver_flags', 'regression_tests', 'perf_benchmarks', 'security_review', 'depends_on') { if ($new.Contains($k)) { $meta[$k] = $new[$k] } }
    }
  }
  $meta | ConvertTo-Json -Depth 8 | Set-Content "$run/$n.meta.json"
  [ordered]@{ family = $f; proposal = $n; file = "$n.patch"; from = $from; patch_version = Get-PatchVersion $file; sha256 = (Get-FileHash $file).Hash.ToLower()
    # Main's, and those of the version that's built.
    regression_tests = @(foreach ($ref in 'origin/main', $from | Select-Object -Unique) { if ($facts = Read-Git '-C', $r, 'show', "${ref}:$n/patch/patch.json") { ($facts -join "`n" | ConvertFrom-Json).regression_tests } }) | Where-Object { $_ } | Select-Object -Unique }
})
$revision = git -C $Chromium rev-parse --verify --quiet "$Base^{commit}"; if ($LASTEXITCODE) { throw "$Base isn't in $Chromium" }
$record = [ordered]@{ started = $started.ToString('s') + 'Z'; chromium_revision = $revision; patches = $patches; tested = $tested; memory = [bool]$Memory }
$record | ConvertTo-Json -Depth 5 | Set-Content "$run/record.json"
# For gates.ps1: what's built together.
$stacked = [ordered]@{}; foreach ($p in $patches) { $stacked[$p.proposal] = @{ built = $p.patch_version; file = "$run/$($p.file)"; regression_tests = @($p.regression_tests); depends_on = @((Get-Content "$run/$($p.proposal).meta.json" -Raw | ConvertFrom-Json).depends_on | Where-Object { $_ }) } }
foreach ($p in $patches) { if ($missing = @(Get-MissingPatches $stacked[$p.proposal].depends_on $stacked)) { throw "$($p.proposal) can't be tested: $(Get-MissingText $missing). Name it in -Proposals too" } }
$env:INCUBATOR_STACK = "$run/stack.json"; Save-Stack $env:INCUBATOR_STACK $stacked

# What run_web_tests.py needs, content_shell included. blink_tests is this and the unit tests, which gates.ps1 doesn't run.
$webTests = @(($env:INCUBATOR_TEST_TARGETS ? $env:INCUBATOR_TEST_TARGETS : 'blink_web_tests_support_data') -split '[,\s]+' | Where-Object { $_ })
$record.targets = $webTests
$plain = $env:INCUBATOR_PLAIN_TARGET; $plainAsan = $env:INCUBATOR_PLAIN_ASAN_TARGET
foreach ($t in $plain, $plainAsan | Where-Object { $_ }) {
  if (-not (Test-Path "$Chromium/out/$t/content_shell")) { throw "There's no content_shell in $Chromium/out/$t" }
  # tools/get-plain-shell.py writes down which Chromium it fetched it for.
  if ((Test-Path "$Chromium/out/$t/plain.json") -and (Get-Content "$Chromium/out/$t/plain.json" -Raw | ConvertFrom-Json).base -ne $revision) { throw "out/$t is from another Chromium: run tools/get-plain-shell.py again" }
}
$bad = @()
Push-Location $Chromium
try {
  Start-StepRecord 'Build, test and send' $Runs $plan ($Then -split '\s*;\s*')
  Step build {
    python3 "$tools/stack-tree.py" make --base $revision @($patches | ForEach-Object { "$run/$($_.file)" }) | Out-Host
    if ($LASTEXITCODE) { throw "The patches don't apply together on $revision" }
    $record.tree = git rev-parse refs/incubator/next
    python3 "$tools/stack-tree.py" switch $record.tree | Out-Host; if ($LASTEXITCODE) { throw "Couldn't move the checkout" }
    $record | ConvertTo-Json -Depth 5 | Set-Content "$run/record.json"
    # Nothing is sent when it doesn't build: with several patches together, only a person or Claude can say whose fault it is.
    if (-not $MemoryOnly) { autoninja -C out/Default chrome $webTests | Out-Host; if ($LASTEXITCODE) { throw "It doesn't build" }
      $record.built = $true; $record | ConvertTo-Json -Depth 5 | Set-Content "$run/record.json" }   # speed-checks.ps1 measures this build
  }
  if ($Memory) { Step asan { autoninja -C out/Asan $webTests | Out-Host; if ($LASTEXITCODE) { throw "The ASan build doesn't build" } } }
  $skip = @('performance') + @(if ($MemoryOnly) { 'works', 'regressions', 'review' } elseif ($OwnOnly) { 'regressions' }) + @(if (-not $Memory) { 'memory' })
  foreach ($p in $patches) {
    $name = "$($p.family)/$($p.proposal)"
    try {
      Step $name {
        # Read by gates.ps1: a clean checkout of main, which nothing moved since the run began.
        $r = "$Repos/$($p.family)-Additions"; Assert-Clean $r; Assert-Clean $Chromium
        if ((git -C $r rev-parse HEAD) -ne $tested[$p.family] -or (git rev-parse HEAD) -ne $record.tree) { throw 'A checkout moved during the run' }
        $gates = & "$PSScriptRoot/gates.ps1" -Proposal $p.proposal -Repo $r -Chromium $Chromium -PatchFile "$run/$($p.file)" -MetaFile "$run/$($p.proposal).meta.json" -Base $revision -Skip $skip
        if ((git -C $r rev-parse HEAD) -ne $tested[$p.family] -or (git rev-parse HEAD) -ne $record.tree) { throw 'A checkout moved during the tests' }
        $ended = Utc   # the run's time; the repeats below don't make it a newer one
        # A check that couldn't run says nothing about the patch, so it isn't sent.
        $ran = [ordered]@{}
        foreach ($k in @($gates.Keys)) { "{0,-12} {1,-6} {2}" -f $k, $gates[$k].ok, $gates[$k].detail | Out-Host; if ($null -ne $gates[$k].ok) { $ran[$k] = $gates[$k] } }
        $gates | ConvertTo-Json -Depth 8 | Set-Content "$run/$($p.proposal).all.json"
        if (($plain -or $plainAsan) -and @($ran.Values.items | Where-Object { $_.recheck -or (Test-CanRepeat $_ $p.proposal) })) { $ran = Repeat-Unsteady $p $r $ran }
        $ran | ConvertTo-Json -Depth 8 | Set-Content "$run/$($p.proposal).json"
        python3 "$tools/send-results.py" --family $p.family --proposal $p.proposal --gates "$run/$($p.proposal).json" --patch "$run/$($p.file)" `
          --tested $tested[$p.family] --chromium $revision --built-on $Label --ran $ended @(if ($DryRun) { '--dry-run' }) | Out-Host
        if ($LASTEXITCODE) { throw 'The results were not sent' }
        if (-not $DryRun) {
          foreach ($k in $ran.Keys) { $done["$name $k"] = @{ key = "$revision $($p.patch_version)"; at = Utc } }
          $done | ConvertTo-Json -Depth 4 | Set-Content $doneFile
        }
        if ($MemoryOnly) { if ($null -eq $gates.memory.ok) { throw "The memory check couldn't run: $($gates.memory.detail)" } }
        elseif ($null -eq $gates.works.ok) { throw "Its own tests couldn't run: $($gates.works.detail)" }
      }
    } catch { $bad += $name; Write-Host "=== ${name}: $_" }   # the other patches still get their tests
  }
} finally { Pop-Location; Stop-StepRecord }
if ($bad) { Write-Host "Finished, but not for: $($bad -join ', '). See $run"; exit 1 }
Write-Host "Finished. See $run"
