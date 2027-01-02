<#
.SYNOPSIS
  Repeats the tests that were unsteady in the last results, to find out whether the patch makes them unsteady. Run it when no
  build or test run is going, on the build that the results came from. It never runs a build.

.DESCRIPTION
  Takes every item marked "recheck", and every unsteady proposal test, from the proposals' results.json files. In out\Default
  or out\Asan, whichever it was unsteady in, each runs 100 times with the feature on and 100 times with every proposal off,
  in turns of 25 in the same run, so that a busy moment on the computer affects both. If that doesn't settle it, up to 300 times,
  and then up to 1,000 for a test that runs in plain Chromium too: at a failure rate near one half, 300 can be too few.
  With -PlainTarget (a folder under out\ with a content_shell of the same Chromium without patches, built here or Google's
  prebuilt one of that commit or a few commits from it), Default tests run there too.
  With -PlainAsanTarget (the same with AddressSanitizer: our own from the weekly run, tools/get-plain-shell.py --own, or Google's, --asan), Asan tests run in that one, with the same
  limits (Arron, 2026-12-30). Crashes and memory errors in out\Asan always count all the same, and so does a test that failed
  on every try there. A test that leaked still runs in -PlainTarget: the leak check doesn't depend on ASan.
  Proposal tests run only with the feature on.
  With -PlainTarget, a Chromium test that failed on every try in out\Default is compared in the same way (Test-CanRepeat in
  flaky.ps1): that can be chance too. It stays failed unless the comparison shows that it's flaky in Chromium.
  A test whose expected file several patches edit can't pass with their features off, or in plain Chromium. Its other side has
  the features on that its results name ("features"), and it's never excused as flaky.

  Only a test that's about as flaky with the feature off, fails in the same way, and is flaky in plain Chromium too is
  excused (Get-FlakyVerdict in flaky.ps1). It goes in config/flaky-confirmed.json for 14 days or until the next Chromium.
  Every other test keeps counting, with its failure rates on the results page.
  A test that leaks memory is excused only if it leaks about as often with every proposal off, and Chromium's own leak tests
  show it too (Get-LeakRecord in flaky.ps1, which asks Chromium's public test history), or, with -PlainTarget, plain Chromium
  leaks the same things here as often and as many of them (Compare-Leaks). That goes for leaks in out\Asan too. Naming a proposal with -Proposal
  also repeats the leaks in its results that were checked before.
  In these runs each test gets a new browser each time. In the checks other tests ran before it, and then more can
  stay in memory. So where the checks found more than these runs, the test also runs among its neighbours, here and in plain Chromium, with the
  same limits: only an amount that plain Chromium leaves there about as often is allowed, and only for a leak that the runs above already explain.
  A test that failed in the checks and never in these runs is taken among its neighbors too: with the feature on, with it off and in plain Chromium,
  with the same limits and up to as many runs. What that shows is its result. If it shows nothing, the test counts as before.
  -Recorded runs nothing. It judges the tests marked "less steady" again, after a change to the rules, from the records of the
  runs that were made for the same patch and Chromium (data/attempts), and changes only those that now are flaky in Chromium.

.EXAMPLE
  pwsh daily/repeat-flaky.ps1 -PlainTarget Plain -PlainAsanTarget PlainAsan
#>
param(
  [string[]]$Proposal = @(),   # default: every proposal with something to check
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
  [string[]]$ProposalRepos = $(if ($env:INCUBATOR_REPOS) { $env:INCUBATOR_REPOS -split ';' } else { @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions', 'D:\GitHub\JavaScript-Additions') }),
  [string]$PlainTarget = '',
  [string]$PlainAsanTarget = '',
  [int]$AsanJobs = ($env:INCUBATOR_ASAN_JOBS ?? $(if ($IsWindows) { 4 } else { 8 })),   # as in the run that it repeats
  [int]$Turn = 25,
  [datetime]$Until = [datetime]::MaxValue,   # start no turn that would still be going then, such as 17:45. What's undecided waits for the next time
  [string]$OutRoot = (Join-Path ([IO.Path]::GetTempPath()) 'incubator-repeat'),
  [string]$ConfirmedList,      # default: config/flaky-confirmed.json
  [string]$Base,               # the Chromium commit under the patches, as in gates.ps1; otherwise found from origin/main
  [switch]$Recorded,           # judge "less steady" tests again from earlier runs, without new ones
  [switch]$ResultsOnly,        # change only results.json (and the list): no patch.json, pages or push. For build-test-send.ps1
  [switch]$NoPush
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/archived.ps1"
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/web-tests.ps1"
. "$PSScriptRoot/received.ps1"
. "$PSScriptRoot/merge-results.ps1"
Enter-BatchJob $PSCommandPath   # nothing this run starts outlives it
if ($ConfirmedList) { $ConfirmedFile = $ConfirmedList }
$incubator = Split-Path $PSScriptRoot
$revision = if ($Base) { git -C $Chromium rev-parse --verify --quiet "$Base^{commit}" } else { git -C $Chromium merge-base HEAD origin/main }
if ($LASTEXITCODE -or -not $revision) { throw "Couldn't read the Chromium revision in $Chromium. In a shallow checkout, name it with -Base" }
foreach ($t in $PlainTarget, $PlainAsanTarget | Where-Object { $_ }) { if (-not (Test-Path "$Chromium/out/$t")) { throw "There's no $Chromium/out/$t" } }
if ($PlainAsanTarget -and $PlainAsanTarget -eq $PlainTarget) { throw 'Plain Chromium with and without ASan are two builds' }
if ($IsLinux -and -not $env:ASAN_OPTIONS) { $env:ASAN_OPTIONS = 'detect_odr_violation=0:detect_leaks=0' }   # as in gates.ps1
if (-not $Recorded -and (Get-Process ninja, siso -ErrorAction SilentlyContinue)) { throw 'A Chromium build is running. Try again when it finishes.' }
$Proposal = @($Proposal | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$stack = Read-Stack   # what's in the build, when the caller says so
$plainAsanKind = if ($PlainAsanTarget -and (Test-Path "$Chromium/out/$PlainAsanTarget/plain.json") -and (Get-Content "$Chromium/out/$PlainAsanTarget/plain.json" -Raw | ConvertFrom-Json).own) { 'plain-asan-own' } else { 'plain-asan' }   # for the records
# Which fixes for Chromium's own bugs our build without patches has (config/chromium-fixes). Google's builds have none.
$plainFixes = @(if ($plainAsanKind -eq 'plain-asan-own') { (Get-Content "$Chromium/out/$PlainAsanTarget/plain.json" -Raw | ConvertFrom-Json).chromium_fixes })
$gateBuild = [ordered]@{ works = 'Default'; regressions = 'Default'; memory = 'Asan' }

# 1. What to check. A result from another Chromium revision, or an older version of the patch, isn't in this build.
# A check's newest result on this system, or nothing: @{ gate; in; at; page }. "gate" has the items, "in" is the gates that it's from, and
# "page" says that they're the page's own, not the last failed run's. A failure here that another system's result hides is in
# failed_on ("at"; Join-Check in merge-results.ps1). What another system found has to be settled there.
function Get-ResultHere($Results, [string]$Gate, [string]$Version) {
  $here = Get-TestPlatform; $best = $null
  $failed = @($Results.attempt.gates.Values.patch_version | Where-Object { $_ })[0]
  foreach ($page in $false, $true) {
    # A failed run of another version: that one is in this build, and the page's results aren't for it.
    if ($page -and $Results.attempt -and $failed -ne $Version) { continue }
    $in = $page ? $Results.gates : $Results.attempt.gates; $shown = $in.$Gate
    foreach ($at in '', $here) {
      $g = if ($at) { $shown.failed_on.$at } elseif (-not $shown.platform -or $shown.platform -eq $here) { $shown }
      if (-not $g -or -not $g.items -or $g.chromium_revision -ne $revision) { continue }
      if ($page -and $g.patch_version -and $g.patch_version -ne $Version) { continue }
      if (-not $best -or ($g.ran -and $best.gate.ran -and (Get-Time $g.ran) -gt (Get-Time $best.gate.ran))) { $best = @{ gate = $g; in = $in; at = $at; page = $page } }
    }
  }
  $best
}
$work = [Collections.Generic.List[object]]::new(); $patches = [ordered]@{}
foreach ($repo in $ProposalRepos) {
  foreach ($file in Get-ChildItem "$repo/*/patch/results.json" -ErrorAction SilentlyContinue) {
    $dir = $file.Directory.FullName; $name = $file.Directory.Parent.Name
    if (($Proposal -and $name -notin $Proposal) -or (Test-Archived $repo $name)) { continue }
    # Not in this build, or without a patch it needs: its tests would only fail. They wait for a build that has both.
    if ($stack -and -not $Recorded -and @(Get-MissingPatches @($name) $stack)) { continue }
    $results = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
    $found = @{}; $foundVersion = $null; $version = Get-PatchVersion "$dir/$name.patch"
    foreach ($gate in $gateBuild.Keys) {
      $place = Get-ResultHere $results $gate $version; $g = $place.gate
      if (-not $g) { continue }
      foreach ($i in $g.items) {
        # Results saved before the flaky test rules (2026-12-25) call every test that passed on a retry flaky.
        if ($i.status -eq 'flaky') {
          $i.status = if ("$($i.actual)" -match 'CRASH') { 'failed' } elseif ($i.test -like "wpt_internal/$name/*") { 'unsteady proposal test' } else { 'unsteady' }
          $i.recheck = $i.status -eq 'unsteady'; $i.legacy = $true
        } elseif ($i.status -eq 'known failure' -and -not $i.signatures -and "$($i.actual)" -match 'CRASH' -and "$($i.reason)" -like 'Also fails*') {
          # They also excused a crash that happened with the features off too. The patches' code is in that build.
          $i.status = 'failed'; $i.recheck = $true; $i.legacy = $true
        }
        $again = $Proposal -and $i.status -in 'failed', 'unsteady' -and $i.test -notlike "wpt_internal/$name/*" -and (Test-LeakOnly $i.signatures)
        # Only plain Chromium can clear one, so without it the runs would settle nothing.
        $steady = $PlainTarget -and $gate -eq 'regressions' -and (Test-CanRepeat $i $name)
        # A crash that says where: only the build without patches can clear it. Our own has the same debug checks as out/Default.
        $crash = $gate -eq 'regressions' -and $plainAsanKind -eq 'plain-asan-own' -and (Test-CanCompareCrash $i $name)
        $was = $Recorded -and $i.status -eq 'less steady' -and -not $i.features -and $gate -eq 'regressions'
        if ($Recorded -and (-not $was -or (Get-TestFix $i.test) -or @(Get-FixedBugs $i.test $i.signatures))) { continue }   # the records don't say which text of a corrected test ran, or if the build had a fix
        if (-not $was -and -not $i.recheck -and -not $again -and -not $steady -and -not $crash -and $i.status -ne 'unsteady proposal test') { continue }
        $found[$gate] = $place; $foundVersion = $g.patch_version
        $work.Add([pscustomobject]@{ proposal = $name; build = $gateBuild[$gate]; gate = $g; item = $i; test = $i.test; own = $i.test -like "wpt_internal/$name/*"
                                     on = [Collections.Generic.List[object]]::new(); off = [Collections.Generic.List[object]]::new(); plain = [Collections.Generic.List[object]]::new(); verdict = 'undecided'; steady = $steady; crash = $crash; leaks = -not $i.features -and (Test-LeakOnly $i.signatures); alone = ''; record = $null; asked = $false; near = $null })
      }
    }
    if ($found.Count) {
      $patches[$name] = [pscustomobject]@{ name = $name; repo = $repo; dir = $dir; file = $file.FullName; results = $results; found = $found; family = (Split-Path $repo -Leaf) -replace '-Additions$'
                                           meta = Get-Content "$dir/patch.json" -Raw | ConvertFrom-Json; version = ($foundVersion ?? $version) }
    }
  }
}
if ($Recorded) {
  # The records of each side, by test. Runs of one test at a time ("alone") aren't part of the comparison.
  $records = @{}
  foreach ($file in Get-ChildItem ($env:INCUBATOR_ATTEMPTS ?? "$incubator/data/attempts") -Recurse -Filter '*-repeat-*.jsonl') {
    $lines = [IO.File]::ReadAllLines($file.FullName); $head = $lines[0] | ConvertFrom-Json
    if ($head.revision -ne $revision -or $head.platform -ne (Get-TestPlatform) -or $head.features -or $head.label -notlike '*-repeat-*' -or $head.build -notin 'Default', 'plain') { continue }
    foreach ($line in $lines | Select-Object -Skip 1) { $r = $line | ConvertFrom-Json; $records["$($head.proposal) $($head.patch_version) $($head.feature) $($r.test)"] += @($r) }
  }
  foreach ($w in $work) {
    $sides = @{}; foreach ($side in 'on', 'off', 'plain') { $sides[$side] = Measure-Records $records["$($w.proposal) $($patches[$w.proposal].version) $side $($w.test)"] -On:($side -eq 'on') }
    $w | Add-Member recorded $sides
    # As many runs on every side as a fresh comparison that ends here has.
    # Runs in two browsers aren't one comparison.
    $browsers = @('on', 'off', 'plain' | ForEach-Object { $records["$($w.proposal) $($patches[$w.proposal].version) $_ $($w.test)"] } | Where-Object { $_ } | ForEach-Object { "$($_.runner)" } | Select-Object -Unique)
    if ($browsers.Count -eq 1 -and $sides.on.runs -ge $FlakyRepeats -and $sides.off.runs -eq $sides.on.runs -and $sides.plain.runs -eq $sides.on.runs) { $w.verdict = Get-FlakyVerdict $sides.on $sides.off $sides.plain }
    "{0,-20} {1} {2}: {3}, {4} and {5} failed of {6}, {7} and {8}" -f $w.proposal, $(if ($w.verdict -eq 'flaky') { 'flaky in Chromium' } else { 'stays less steady' }), $w.test, $sides.on.failed, $sides.off.failed, $sides.plain.failed, $sides.on.runs, $sides.off.runs, $sides.plain.runs
  }
  $work = @($work | Where-Object verdict -eq 'flaky')
  foreach ($name in @($patches.Keys)) { if ($name -notin $work.proposal) { $patches.Remove($name) } }
}
if (-not $work.Count) { 'Nothing to check: no unsteady tests in the results for this build.'; return }
# dashboard/report.py reads this line.
"$($work.Count) unsteady results to check, in $($patches.Count) patches, on Chromium $($revision.Substring(0, 10))"

Set-ProposalFeatures $Chromium; Set-CrashTree $Chromium $revision
$suitesFile = "$Chromium/third_party/blink/web_tests/VirtualTestSuites"
$original = [IO.File]::ReadAllText($suitesFile)
function New-Suite($prefix, $bases, $switches) {
  [ordered]@{ prefix = $prefix; platforms = @('Linux', 'Mac', 'Win'); bases = @($bases | Select-Object -Unique); args = @($switches); expires = 'never'; owners = @('incubator@example.com') }
}
# One patch's suites for these tests, feature on and off. $about says what each suite is: its side, its patch and its features.
$about = @{}
function New-Sides($name, $mine, $compare) {
  $about["inc-on-$name"] = @{ side = 'on'; name = $name }
  New-Suite "inc-on-$name" $mine.test @(Get-FeatureArgs $patches[$name].meta 'On')
  $n = 0
  foreach ($group in Get-OwnGroups @($compare | ForEach-Object item)) {
    $prefix = "inc-off$(if ($group.features) { $n++; $n })-$name"
    $about[$prefix] = @{ side = 'off'; name = $name; features = $group.features }
    New-Suite $prefix $group.tests @(if ($group.features) { Get-FeatureArgs $patches[$name].meta 'Own' $group.features } else { Get-FeatureArgs $patches[$name].meta 'Off' })
  }
}
function Invoke-Turn([string]$target, $suites, [int]$times, [int]$jobs, [switch]$together) {   # -together: a suite's tests in one folder run one after another in one browser, as in the checks
  # Each patch and side is a virtual test suite with its own switches, all in one run: A on, A off, A on, A off and so on.
  $at = $original.LastIndexOf(']')
  [IO.File]::WriteAllText($suitesFile, $original.Substring(0, $at).TrimEnd().TrimEnd(',') + ",`n" + (@($suites | ForEach-Object { $_ | ConvertTo-Json -Depth 5 }) -join ",`n") + "`n]`n", [Text.UTF8Encoding]::new($false))
  $dir = Join-Path $OutRoot $target; $file = "$dir/layout-test-results/run_histories.json"
  while ($true) {
    $script:turns++
    $out = Invoke-TestRunner $target $dir (@("--iterations=$times", '--num-retries=0') + $(if ($together) { '--restart-shell-between-tests=never' } else { '--fully-parallel' }) +   # with --iterations the runner otherwise starts a new browser for each test
      @(if ($jobs) { "--child-processes=$jobs" } elseif ($target -in 'Asan', $PlainAsanTarget) { "--child-processes=$AsanJobs" }) +
      @(if ($target -ne 'Default' -and $IsWindows) { '--additional-driver-flag=--no-sandbox' }) + @($suites | ForEach-Object { "virtual/$($_.prefix)" }))
    # The next turn writes over these, so keep a copy.
    $kept = "$OutRoot/turns/$("$script:turns".PadLeft(3, '0'))-$target"
    Set-Content "$kept.log" $out; Copy-Item $file "$kept.json"
    # A turn in which a browser couldn't start is run again, for every side alike. Only a few times: then its crashes count.
    if ($script:redone -ge 3 -or -not (Test-OnlyScreenCrashes $out @((Read-Attempts $file).Values | ForEach-Object { $_ }))) { break }
    $script:redone++; Write-Host "=== a test browser couldn't reach the screen as it started, so this turn runs again ($script:redone of at most 3): $kept.log"
  }
  $file
}
# Which build of plain Chromium a test runs in too, or none. What stays alive doesn't depend on ASan, so a leak has no need of the ASan one.
# A test that Chromium lists as sometimes failing is unsteady here only because it failed on every try ("listed"), and in the ASan build that always counts.
function Test-AlwaysFailed($w) { $w.build -eq 'Asan' -and $w.item.listed -and -not $w.leaks }
# A test that our builds correct in the test browser has none: it's never excused by a browser that still has the fault, and counts until it passes.
# With a fix for a bug of Chromium in our build, a failure that looks like that bug is new: a build without the fix, or Chromium's own tests, can't excuse it.
function Test-FixedBug($w, [string]$Target, $Runs = $w.on) {
  [bool]@(Get-FixedBugs $w.test (@($w.item.signatures) + (Measure-Attempts $Runs).signatures) "$Chromium/third_party/blink/web_tests" |
    Where-Object { $Target -ne $PlainAsanTarget -or -not $Target -or $_.id -notin $plainFixes }).Count
}
function Get-PlainTarget($w) { $t = Get-AnyPlainTarget $w; if ($t -and -not (Test-FixedBug $w $t)) { $t } else { '' } }
function Get-AnyPlainTarget($w) { if ($w.own -or (Test-AlwaysFailed $w) -or (Test-BrowserFixed $w.test)) { '' } elseif ($w.crash) { $PlainAsanTarget } elseif ($w.build -eq 'Default' -or $w.leaks) { $PlainTarget } else { $PlainAsanTarget } }
# What the later checks may find in memory after a test whose leak is explained: what these runs left on both sides.
function Get-AllowedLeak($w) {
  $other = if ($w.verdict -eq 'leaks in plain Chromium') { $w.plain } else { $w.off }
  $shared = Get-SharedLeak (Measure-Attempts $w.on).largest (Measure-Attempts $other).largest
  if ($w.near.verdict -eq 'same') { $shared = Get-LargerLeak $shared (Get-SharedLeak (Measure-Attempts $w.near.on).largest (Measure-Attempts $w.near.plain).largest) }
  $shared
}
# What the checks found and what both sides of these runs allow, so that the results page shows where they differ.
function Get-MoreText($i, $allowed) {
  $text = { param($h) if ($h.Count) { (@($h.Keys | Sort-Object) | ForEach-Object { "$($h[$_]) $(($_ -creplace '^numberOf(Live)?', '' -creplace '(?<=[a-z])(?=[A-Z])', ' ').ToLower())" }) -join ', ' } else { 'an unknown amount' } }
  " The checks found more left in memory than these runs did, or didn't record how much, so it counts: $(& $text (Get-ItemLeak $i)) in the checks, and here, on both sides, $(& $text $allowed)."
}
function Get-NearText($w) {
  if (-not $w.near) { return '' }
  if ($w.near.verdict -eq 'no time') { return ' It still has to run among other tests, as in the checks.' }
  $a = Measure-Attempts $w.near.on; $b = Measure-Attempts $w.near.plain
  " Among other tests in the same browser, as in the checks, it leaked in $($a.leaks) of $($a.runs) runs with the feature on and in $($b.leaks) of $($b.runs) in plain Chromium, $(if ($w.near.verdict -eq 'same') { 'and about as much stayed in memory' } else { 'but not shown to be as often and as much' })."
}
function Measure-Work($w) {
  # Plain Chromium never clears a crash or a memory error of the ASan build.
  $plain = if ((Get-PlainTarget $w) -and ($w.build -eq 'Default' -or -not ($w.leaks -or (Measure-Attempts $w.on).crashed))) { Measure-Attempts $w.plain }
  if ($w.item.features) {
    $on = Measure-Attempts $w.on
    if ($on.failed -and -not $on.crashed) { return 'shared file' }
  }
  # The checks saw a crash that these runs don't show: nothing to compare, and never a flaky test.
  if ($w.crash -and -not (Measure-Attempts $w.on).crashed) { return $(if ($w.on.Count -lt $FlakyRepeatsMax) { 'undecided' } else { 'crash not seen' }) }
  # With other features on, a leak on the other side may be another patch's.
  $record = if (-not $w.item.features -and -not (Test-FixedBug $w)) { { $w.asked = $true; $w.record = Get-LeakRecord $w.test; $w.record } }
  $plainLeaks = if ($w.leaks -and (Get-PlainTarget $w)) { Measure-Attempts $w.plain }
  if (-not $w.own) { return Get-FlakyVerdict (Measure-Attempts $w.on) (Measure-Attempts $w.off) $plain $record $plainLeaks }
  $on = Measure-Attempts $w.on
  if ($on.crashed) { 'crash' } elseif ($on.failed) { 'own' } elseif ($on.runs -lt $FlakyRepeats) { 'undecided' } else { 'own clean' }
}

# 2. Repeat them, in turns, until each has a verdict or has run 300 times each way, or 1,000.
$clock = [Diagnostics.Stopwatch]::StartNew()
New-Item -ItemType Directory -Force "$OutRoot/turns" | Out-Null
Remove-Item "$OutRoot/turns/*.log", "$OutRoot/turns/*.json" -ErrorAction SilentlyContinue
$turns = 0; $redone = 0; $longest = [timespan]::Zero; $stopped = $false
Push-Location $Chromium
try {
  for ($done = 0; -not $Recorded -and $done -lt $FlakyRepeatsLong; $done += $Turn) {
    $open = @($work | Where-Object verdict -eq 'undecided')
    if (-not $open) { break }
    if ((Get-Date).Add($longest * 1.25) -ge $Until) { $stopped = $true; break }
    $turnStart = Get-Date
    foreach ($target in @('Default', 'Asan') + @($PlainTarget, $PlainAsanTarget | Where-Object { $_ })) {
      $isPlain = $target -in $PlainTarget, $PlainAsanTarget
      $here = @($open | Where-Object { if ($isPlain) { (Get-PlainTarget $_) -eq $target } else { $_.build -eq $target } })
      # Plain Chromium must run a test in the same browser. Where it has no headless_shell, the test keeps counting ("needs plain").
      if ($isPlain -and -not (Test-WebDriver $target)) { $here = @($here | Where-Object { $_.on.runner -notcontains 'webdriver' }) }
      if (-not $here) { continue }
      $suites = foreach ($name in $here.proposal | Select-Object -Unique) {
        $mine = @($here | Where-Object proposal -eq $name); $meta = $patches[$name].meta
        if ($isPlain) { $about["inc-plain-$name"] = @{ side = 'plain'; name = $name }; New-Suite "inc-plain-$name" $mine.test @(Get-FeatureArgs $meta 'Off'); continue }
        New-Sides $name $mine @($mine | Where-Object { -not $_.own })
      }
      $suites = @($suites)
      $histories = Invoke-Turn $target $suites $Turn
      foreach ($s in $suites) {
        $side, $name = $about[$s.prefix].side, $about[$s.prefix].name
        $attempts = Read-Attempts $histories $s.prefix -Plain:$isPlain
        Save-Attempts $attempts @{ label = "$name-$target-repeat-$side"; proposal = $name; build = $(if ($side -ne 'plain') { $target } elseif ($target -eq $PlainAsanTarget) { $plainAsanKind } else { 'plain' }); feature = $side; revision = $revision
          patch_version = $patches[$name].version; repeats = $Turn; features = $about[$s.prefix].features }
        foreach ($w in $here | Where-Object proposal -eq $name) { foreach ($a in @($attempts[$w.test] | Where-Object { $_ -and ($side -ne 'plain' -or $_.runner -eq $w.on[0].runner) })) { $w.$side.Add($a) } }
      }
    }
    # Verdicts come only after 100, 300 and 1,000 runs: looking after every turn would find a pattern by chance.
    if ($FlakyRepeats, $FlakyRepeatsMax, $FlakyRepeatsLong | Where-Object { $done -lt $_ -and $done + $Turn -ge $_ }) {
      foreach ($w in $open) {
        $w.verdict = Measure-Work $w
        # More runs can't clear a test that has nothing to compare with in plain Chromium.
        if ($w.verdict -eq 'undecided' -and $done + $Turn -ge $FlakyRepeatsMax -and -not $w.plain.Count) { $w.verdict = 'unclear' }
      }
    }
    if ((Get-Date) - $turnStart -gt $longest) { $longest = (Get-Date) - $turnStart }
    "$($done + $Turn) runs each way, $([math]::Round($clock.Elapsed.TotalMinutes)) min; still open: $(@($work | Where-Object verdict -eq 'undecided').Count)"
  }
  # A test that only timed out may just need a quieter computer: run it one at a time too, and say so on its page.
  # That never excuses it.
  if ($stopped) {
    # Their results stay as they were, and are still marked to be repeated.
    $waiting = @($work | Where-Object verdict -eq 'undecided'); $work = @($work | Where-Object verdict -ne 'undecided')
    "Stopped at $(Get-Date -Format HH:mm), before $($Until.ToString('HH:mm')): $($waiting.Count) not settled yet ($(@($waiting | ForEach-Object { "$($_.proposal), $($_.test)" }) -join '; '))"
    foreach ($name in @($patches.Keys)) { if ($name -notin $work.proposal) { $patches.Remove($name) } }
  }
  # A leak that was larger in the checks: compare it among its neighbours too.
  $larger = @($work | Where-Object { $_.leaks -and (Get-PlainTarget $_) -and -not $_.own -and $_.verdict -in 'leaks in Chromium', 'leaks in plain Chromium' -and (Get-ItemLeak $_.item).Count -and -not (Test-LeakWithin $_.item (Get-AllowedLeak $_)) })
  # A failure that the checks saw and these runs didn't: what ran before the test may cause it. All three sides, because it isn't explained yet.
  $unseen = @($work | Where-Object { $_.verdict -eq 'not seen' -and -not $_.own -and -not $_.leaks -and -not $_.item.features -and (Get-PlainTarget $_) })
  foreach ($w in $larger + $unseen) {
    $w.near = [pscustomobject]@{ on = [Collections.Generic.List[object]]::new(); off = [Collections.Generic.List[object]]::new(); plain = [Collections.Generic.List[object]]::new(); verdict = 'unclear'
                                 all = $w.verdict -eq 'not seen'; plainTarget = $(if ($w.verdict -eq 'not seen') { Get-PlainTarget $w } else { $PlainTarget }) }
  }
  $copies = 5; $each = [int][math]::Ceiling($Turn / $copies)   # suites with the same tests run side by side, each in a browser of its own
  if ($longest.TotalMinutes -lt 10) { $longest = [timespan]::FromMinutes(10) }
  for ($done = 0; $done -lt $FlakyRepeatsLong; $done += $copies * $each) {
    $open = @($larger + $unseen | Where-Object { $_.near.verdict -eq 'unclear' -and ($_.near.all -or $done -lt $FlakyRepeatsMax) }); if (-not $open) { break }
    if ($stopped -or (Get-Date).Add($longest * 1.25) -ge $Until) { foreach ($w in $open) { $w.near.verdict = 'no time' }; "No time left to run $($open.Count) tests among their neighbors"; break }
    $turnStart = Get-Date
    foreach ($target in @('Default', 'Asan') + @($PlainTarget, $PlainAsanTarget | Where-Object { $_ })) {
      $isPlain = $target -in $PlainTarget, $PlainAsanTarget
      $here = @($open | Where-Object { $(if ($isPlain) { $_.near.plainTarget } else { $_.build }) -eq $target }); if (-not $here) { continue }
      $n = 0; $groups = @(foreach ($g in $here | Group-Object proposal, build, { $_.near.all }, { $_.test -replace '\?.*$' -replace '/[^/]*$' }) {
        $tests = @($g.Group | ForEach-Object { Get-Neighbours $_.gate.items $_.test } | Select-Object -Unique)
        # On and off in one run, so that a busy moment on the computer affects both.
        foreach ($side in $(if ($isPlain) { 'plain' } elseif ($g.Group[0].near.all) { 'on', 'off' } else { 'on' })) { $n++; [pscustomobject]@{ work = @($g.Group); prefix = "inc-near$n"; side = $side; tests = $tests } } })
      $histories = Invoke-Turn $target @(foreach ($c in 1..$copies) { foreach ($g in $groups) { New-Suite "$($g.prefix)-$c" $g.tests @(Get-FeatureArgs $patches[$g.work[0].proposal].meta $(if ($g.side -eq 'on') { 'On' } else { 'Off' })) } }) $each -together
      foreach ($g in $groups) {
        $kept = @{}; $side = $g.side
        foreach ($c in 1..$copies) { $attempts = Read-Attempts $histories "$($g.prefix)-$c" -Plain:$isPlain; foreach ($w in $g.work) {
          foreach ($a in @($attempts[$w.test] | Where-Object { $_ -and (-not $w.near.all -or $side -ne 'plain' -or $_.runner -eq $w.on[0].runner) })) { $w.near.$side.Add($a); $kept[$w.test] += @($a) } } }
        $name = $g.work[0].proposal
        Save-Attempts $kept @{ label = "$name-$target-near-$side"; proposal = $name; build = $(if (-not $isPlain) { $target } elseif ($target -eq $PlainAsanTarget) { $plainAsanKind } else { 'plain' }); feature = $side; revision = $revision; patch_version = $patches[$name].version; repeats = $copies * $each }
      }
    }
    if ($FlakyRepeats, $FlakyRepeatsMax, $FlakyRepeatsLong | Where-Object { $done -lt $_ -and $done + $copies * $each -ge $_ }) {
      foreach ($w in $open) {
        $on = Measure-Attempts $w.near.on; $plain = Measure-Attempts $w.near.plain
        if ($w.near.all -and $w.build -eq 'Asan' -and $on.crashed) { $plain = $null }   # as in Measure-Work: plain Chromium never clears a crash there
        if ($w.near.all -and (Test-FixedBug $w $w.near.plainTarget $w.near.on)) { $plain = $null }   # nor a bug that our builds have a fix for
        $w.near.verdict = if ($w.near.all) {
          # 'needs plain' can't happen unless plain Chromium has no browser of the same kind: more runs don't change that.
          $v = Get-FlakyVerdict $on (Measure-Attempts $w.near.off) $plain; if ($v -eq 'undecided') { 'unclear' } else { $v }
        }
        # Any other failure there isn't a leak that plain Chromium explains.
        elseif (-not $on.runs -or $on.failed -ne $on.leaks) { 'more' } else { Compare-Leaks $on $plain }
      }
    }
    if ((Get-Date) - $turnStart -gt $longest) { $longest = (Get-Date) - $turnStart }
    "$($done + $copies * $each) runs each way among other tests, $([math]::Round($clock.Elapsed.TotalMinutes)) min; still open: $(@($open | Where-Object { $_.near.verdict -eq 'unclear' }).Count)"
  }
  foreach ($target in 'Default', 'Asan' | Where-Object { -not $stopped }) {
    $slow = @($work | Where-Object { $_.build -eq $target -and $_.on.type -contains 'TIMEOUT' -and -not @($_.on.type | Where-Object { $_ -notin 'PASS', 'TIMEOUT' }).Count })
    if (-not $slow) { continue }
    $most = [timespan]::FromSeconds(2 * $Turn * ($slow | ForEach-Object { ($_.on.seconds | Measure-Object -Maximum).Maximum } | Measure-Object -Sum).Sum)
    if ((Get-Date).Add($most) -ge $Until) { "No time left to run the tests that only timed out one at a time in out/$target"; continue }
    $suites = @(foreach ($name in $slow.proposal | Select-Object -Unique) {
      $mine = @($slow | Where-Object proposal -eq $name)
      New-Sides $name $mine $mine
    })
    $histories = Invoke-Turn $target $suites $Turn 1
    foreach ($s in $suites) {
      $side, $name = $about[$s.prefix].side, $about[$s.prefix].name
      $attempts = Read-Attempts $histories $s.prefix
      Save-Attempts $attempts @{ label = "$name-$target-alone-$side"; proposal = $name; build = $target; feature = $side; revision = $revision; patch_version = $patches[$name].version; repeats = $Turn; features = $about[$s.prefix].features }
      foreach ($w in $slow | Where-Object { $_.proposal -eq $name -and $attempts[$_.test] }) {
        $m = Measure-Attempts $attempts[$w.test]
        $w.alone += if ($side -eq 'on') { " One test at a time: $($m.failed) of $($m.runs) failed with the feature on" } else { ", $($m.failed) of $($m.runs) $(if ($w.item.features) { "with only $($w.item.features -join ', ') on" } else { 'with it off' })." }
      }
    }
  }
} finally {
  [IO.File]::WriteAllText($suitesFile, $original, [Text.UTF8Encoding]::new($false))
  Pop-Location
}

if (-not $work.Count) { 'Nothing was settled, so nothing changed.'; return }
# What a test did among its neighbors is its result where it failed there, for or against the patch.
foreach ($w in $work | Where-Object { $_.near.all }) {
  $runs = "$($w.on.Count) runs with the feature on and $($w.off.Count) with it off"
  if ($w.near.verdict -in 'flaky', 'less steady', 'crash') {
    $w.verdict = $w.near.verdict; $w.on = $w.near.on; $w.off = $w.near.off; $w.plain = $w.near.plain
    $w.alone = " These runs had other tests before it in the same browser, as in the checks. On its own it never failed, in $runs."
  } elseif ($w.near.verdict -ne 'no time') {
    $a, $b, $c = (Measure-Attempts $w.near.on), (Measure-Attempts $w.near.off), (Measure-Attempts $w.near.plain)
    $w.alone = " With other tests before it in the same browser, as in the checks, it failed in $($a.failed) of $($a.runs) runs with the feature on, $($b.failed) of $($b.runs) with it off and $($c.failed) of $($c.runs) in plain Chromium, which doesn't settle it."
  }
}

# 3. Write the verdicts into the results, and the confirmed ones into the list.
$now = [datetime]::UtcNow; $checkedOn = "Checked $([TimeZoneInfo]::ConvertTimeBySystemTimeZoneId($now, 'America/Los_Angeles').ToString('MMMM d, yyyy', [cultureinfo]::InvariantCulture))."
# Ended entries go, and so does any entry checked again now.
$entries = [Collections.Generic.List[object]]::new()
foreach ($e in Read-Confirmed) {
  if ((Test-Live $e $revision $now) -and -not @($work | Where-Object { $_.test -eq $e.test -and $_.build -eq $e.build -and $_.proposal -eq $e.proposal -and $e.platform -eq (Get-TestPlatform) }).Count) { $entries.Add($e) }
}
$kept = $entries.Count
foreach ($w in $work) {
  $on, $off, $plain = if ($Recorded) { $w.recorded.on, $w.recorded.off, $w.recorded.plain } else { (Measure-Attempts $w.on), (Measure-Attempts $w.off), (Measure-Attempts $w.plain) }
  $i = $w.item
  $rates = "$($on.failed) of $($on.runs) runs with the feature on, $($off.failed) of $($off.runs) $(if ($i.features) { "with only $($i.features -join ', ') on" } else { 'with it off' })$(if ($plain.runs) { ", $($plain.failed) of $($plain.runs) in plain Chromium" })"
  $checked = "$checkedOn$($w.alone)"
  $fixed = if (-not $w.own -and (Test-FixedBug $w)) { "It looks like a bug of Chromium that our test builds have a fix for, so Chromium without the fix doesn't excuse it. " }
  $i.recheck = $false
  if ($w.steady -or $w.crash) { $i.repeated = $true }   # once for each run of the checks
  switch ($w.verdict) {
    'flaky' {
      # A test that failed every time in the results is excused only here, by the whole comparison ($w.steady; Arron, 2026-12-30).
      # So is one that Chromium lists as sometimes failing: it's here because it failed every time and passed with the feature off.
      $i.reason = "Fails now and then with or without this patch: $rates. $checked"
      # The patches' code is also in the build with every feature off, so equal rates there don't rule it out: say so when plain Chromium does better.
      if ($plain.runs -and (Get-RateDifference $on.failed $on.runs $plain.failed $plain.runs).low -gt 0) {
        $i.reason += ' It fails less often in plain Chromium. That can come from the build, which has no debug checks when it''s Google''s, or from patch code that also runs with the features off.' }
      if (($i.status -eq 'unsteady' -or $w.steady -or $Recorded) -and ($i.legacy -or @($i.signatures | Where-Object { $_ }).Count) -and -not @($i.signatures | Where-Object { $_ -and $_ -notin $on.signatures + $off.signatures }).Count) { $i.status = 'flaky in Chromium' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision
        signatures = @($on.signatures + $off.signatures | Select-Object -Unique)
        on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; plain = [ordered]@{ failed = $plain.failed; runs = $plain.runs }
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'crashes in Chromium' {
      # The feature-off side may show one of the test's other failures, such as a timeout, that the feature-on side didn't this time. Never a crash.
      $seen = @(@($on.signatures) + @($off.signatures | Where-Object { -not (Test-Crash $_) }) | Select-Object -Unique)
      $i.reason = "Crashes at the same line of Chromium's code, with the same message, without our patches: $rates. $checked"
      if (@($i.signatures | Where-Object { $_ }).Count -and -not @($i.signatures | Where-Object { $_ -and $_ -notin $seen }).Count) { $i.status = 'known failure' }
      else { $i.reason += ' The checks also saw it fail in a way that these runs didn''t, so it counts.' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision; crash = $true; features = @($i.features | Where-Object { $_ })
        signatures = $seen; on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; plain = [ordered]@{ failed = $plain.failed; runs = $plain.runs }
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'leaks in Chromium' {
      $r = $w.record; $shared = Get-AllowedLeak $w
      $i.reason = "Leaks memory with or without this patch: $rates. Chromium's own leak tests show it too: it failed in $($r.leak.failed) of $($r.leak.runs) runs there in the last $($r.days) days, and in $($r.other.failed) of $($r.other.runs) without the leak check.$(Get-NearText $w) $checked"
      if (-not (Test-LeakWithin $i $shared)) { $i.status = 'failed'; $i.reason += Get-MoreText $i $shared }
      elseif (-not @($i.signatures | Where-Object { $_ -and $_ -notin $on.signatures }).Count) { $i.status = 'known failure' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision; crash = $true
        signatures = @($on.signatures); on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; chromium_leak_tests = $r.leak; chromium_without_leak_check = $r.other; leaked = $shared
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'leaks in plain Chromium' {
      $shared = Get-AllowedLeak $w
      $i.reason = "Leaks memory with or without this patch, and in plain Chromium, where the same things stay in memory: $rates.$(Get-NearText $w) $checked"
      if (-not (Test-LeakWithin $i $shared)) { $i.status = 'failed'; $i.reason += Get-MoreText $i $shared }
      elseif (-not @($i.signatures | Where-Object { $_ -and $_ -notin $on.signatures }).Count) { $i.status = 'known failure' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision; crash = $true
        signatures = @($on.signatures); on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; plain = [ordered]@{ failed = $plain.failed; runs = $plain.runs }; leaked = $shared
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'less steady' { if (-not $w.steady) { $i.status = 'less steady' }; $i.reason = "Fails more often with this patch, or in a different way: $rates. $checked" }
    'crash' {
      $i.status = 'failed'
      $i.reason = "$(if ($on.leaks -eq $on.failed) { 'Leaked memory' } else { 'Crashed or leaked memory' }) when repeated: $rates. $(
        if ($w.asked -and -not $w.record) { 'Chromium''s own leak tests couldn''t be read, so it counts until they are. ' }
        elseif ($w.asked) { "Chromium's own leak tests don't clearly show it: it failed in $($w.record.leak.failed) of $($w.record.leak.runs) runs there in the last $($w.record.days) days. " })$(
        $fixed)$(
        if ($plain.leaks -and $w.leaks) { 'Plain Chromium leaks too, but not shown to be as often and as much. ' })$checked"
      $i.recheck = $w.asked -and -not $w.record
    }
    'crash not seen' { $i.reason = "Crashed in the checks, and never when repeated, so it couldn't be compared, and it counts: $rates. $checked" }
    'own' { $i.reason = "This proposal's own test doesn't pass every time: $($on.failed) of $($on.runs) runs failed. $checked" }
    'own clean' { $i.reason = "This proposal's own test failed once and then passed $($on.runs) times in a row. It counts until the next full run passes. $checked" }
    'shared file' { $i.reason = "Doesn't pass every time: $rates. Its expected results hold several patches' names, so it can't be compared with those features off or with plain Chromium, and it counts. $checked" }
    { $_ -eq 'needs plain' -and (Test-FixedBug $w) } { $i.reason = "About as unsteady with the feature on and off: $rates. $fixed$checked"; break }
    'needs plain' { $i.reason = "About as unsteady with the feature on and off: $rates. Not yet compared with plain Chromium, so it still counts. $checked"; $i.recheck = $true }
    'not seen' { $i.reason = "Failed, then passed when run again. It didn't fail again: $rates. It counts until the next full run passes. $checked" }
    default { $i.reason = "Unsteady, and the runs don't show why: $rates. $checked"; $i.recheck = $true }
  }
  if ($w.verdict -eq 'needs plain' -and (Test-BrowserFixed $w.test)) {
    $i.reason = "About as unsteady with the feature on and off: $rates. Our test browser has a correction for this test that plain Chromium's doesn't have, so they can't be compared, and it counts. $checked"; $i.recheck = $false
  }
  if ($w.near.verdict -eq 'no time') { $i.recheck = $true }
  if ($PlainAsanTarget -and $w.verdict -in 'needs plain', 'undecided', 'unclear' -and (Test-AlwaysFailed $w)) {
    $i.reason = "Failed on every try in the checks, so it counts. When repeated: $rates. $checked"; $i.recheck = $false
  }
  "{0,-20} {1,-8} {2,-12} {3}: {4}" -f $w.proposal, $w.build, $w.verdict, $w.test, $rates
}
foreach ($e in @($entries | Select-Object -Skip $kept)) {   # which corrected text, and which fixes, it's for (Test-Live)
  if ($fix = Get-TestFix $e.test) { $e | Add-Member test_fix $fix }
  if ($fix = Get-FixIds $e) { $e | Add-Member chromium_fixes $fix }
}
$sorted = @($entries | Sort-Object test, build, proposal)
[IO.File]::WriteAllText($ConfirmedFile, ((ConvertTo-Json ([ordered]@{ entries = $sorted }) -Depth 6) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
foreach ($w in $work) { $w.item.Remove('legacy') }
foreach ($p in $patches.Values) {
  $meta = Get-Content "$($p.dir)/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  foreach ($gate in $gateBuild.Keys) {
    $place = $p.found[$gate]; $g = $place.gate
    if (-not @($work | Where-Object { [object]::ReferenceEquals($_.gate, $g) }).Count -or $gate -eq 'works') { continue }   # works never excuses a test
    # Results from before 2026-12-25 have no summary, but their detail starts with it.
    $summary = $g.summary ?? $(if ("$($g.detail)" -match "^(All \d+ tests ran as expected\.|\d+ tests? ran as expected, \d+ didn't[^:]*:)") { $Matches[1] })
    $new = Get-GateResult $g.items "$summary"
    $g.judged = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
    if ($place.at) {
      # The page shows another system's failure. This one stays with its items, or it's a pass of the same run now.
      $g.detail = $new.detail; if (-not $new.ok) { continue }
      $place.in[$gate] = Set-HiddenPass $place.in[$gate] $place.at $g.judged
      if ($place.page) { $meta.gates[$gate] = Get-PageGate $place.in[$gate] }
      continue
    }
    # What another system found isn't settled here (Join-Check in merge-results.ps1).
    if ($g.failed_on) { $new.ok = $false; $new.detail += " Not settled on $(@($g.failed_on.Keys | Sort-Object) -join ' and ') yet." }
    $g.ok = $new.ok; $g.detail = $new.detail
    if ($place.page -and $meta.gates[$gate]) { $meta.gates[$gate].ok = $new.ok; $meta.gates[$gate].detail = $new.detail }
  }
  [IO.File]::WriteAllText($p.file, (($p.results | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  if ($ResultsOnly) { continue }
  [IO.File]::WriteAllText("$($p.dir)/patch.json", (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $p.dir -Proposal $p.name -Family $p.family
}
$unsent = @()
if (-not $NoPush -and -not $ResultsOnly) {
  foreach ($repo in $patches.Values.repo | Select-Object -Unique) {
    $names = @($patches.Values | Where-Object repo -eq $repo | ForEach-Object name)
    git -C $repo add README.md @($names | ForEach-Object { "$_/patch" })
    git -C $repo diff --cached --quiet
    if ($LASTEXITCODE) { git -C $repo commit -q -m "Unsteady tests repeated: $($names -join ', ')"; try { & "$PSScriptRoot/sync-repo.ps1" -Repo $repo -Proposal $names } catch { $unsent += "$_"; Write-Warning "$_" } }
  }
  git -C $incubator add config/flaky-confirmed.json data
  $paths = @('config/flaky-confirmed.json', 'data' | Where-Object { git -C $incubator diff --cached --name-only -- $_ })   # nothing else that someone added
  if ($paths) { git -C $incubator commit -q -m "Flaky tests: results of the repeat runs" -- @paths; git -C $incubator pull -q --rebase --autostash; git -C $incubator push -q }
}
"Done in $([math]::Round($clock.Elapsed.TotalMinutes)) min"
if ($unsent) { throw ($unsent -join '; ') }
