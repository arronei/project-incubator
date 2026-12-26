<#
.SYNOPSIS
  Repeats the tests that were unsteady in the last results, to find out whether the patch makes them unsteady. Run it when no
  build or test run is going, on the build that the results came from. It never runs a build.

.DESCRIPTION
  Takes every item marked "recheck", and every unsteady proposal test, from the proposals' results.json files. In out\Default
  or out\Asan, whichever it was unsteady in, each runs 100 times with the feature on and 100 times with every proposal off,
  in turns of 25 in the same run, so that a busy moment on the computer affects both. If that doesn't settle it, up to 300 times.
  With -PlainTarget (a build folder under out\ of the same Chromium with no patches), Default tests run there too.
  Proposal tests run only with the feature on.

  Only a test that's about as flaky with the feature off, fails in the same way, and is flaky in plain Chromium too is
  excused (Get-FlakyVerdict in flaky.ps1). It goes in config/flaky-confirmed.json for 14 days or until the next Chromium.
  Every other test keeps counting, with its failure rates on the results page.

.EXAMPLE
  pwsh daily/repeat-flaky.ps1 -PlainTarget Plain
#>
param(
  [string[]]$Proposal = @(),   # default: every proposal with something to check
  [string]$Chromium = ($env:INCUBATOR_CHROMIUM ?? 'D:\src\Chromium\src'),
  [string[]]$ProposalRepos = $(if ($env:INCUBATOR_REPOS) { $env:INCUBATOR_REPOS -split ';' } else { @('D:\GitHub\HTML-Additions', 'D:\GitHub\CSS-Additions', 'D:\GitHub\JavaScript-Additions') }),
  [string]$PlainTarget = '',
  [int]$AsanJobs = 8,
  [int]$Turn = 25,
  [string]$OutRoot = (Join-Path ([IO.Path]::GetTempPath()) 'incubator-repeat'),
  [string]$ConfirmedList,      # default: config/flaky-confirmed.json
  [switch]$NoPush
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/flaky.ps1"
if ($ConfirmedList) { $ConfirmedFile = $ConfirmedList }
$incubator = Split-Path $PSScriptRoot
$revision = git -C $Chromium merge-base HEAD origin/main
if ($LASTEXITCODE) { throw "Couldn't read the Chromium revision in $Chromium" }
if ($PlainTarget -and -not (Test-Path "$Chromium/out/$PlainTarget")) { throw "There's no $Chromium/out/$PlainTarget" }
if (Get-Process ninja, siso -ErrorAction SilentlyContinue) { throw 'A Chromium build is running. Try again when it finishes.' }
$Proposal = @($Proposal | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$gateBuild = [ordered]@{ works = 'Default'; regressions = 'Default'; memory = 'Asan' }

# 1. What to check. A result from another Chromium revision, or an older version of the patch, isn't in this build.
$work = [Collections.Generic.List[object]]::new(); $patches = [ordered]@{}
foreach ($repo in $ProposalRepos) {
  foreach ($file in Get-ChildItem "$repo/*/patch/results.json" -ErrorAction SilentlyContinue) {
    $dir = $file.Directory.FullName; $name = $file.Directory.Parent.Name
    if ($Proposal -and $name -notin $Proposal) { continue }
    $results = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
    $latest = if ($results.attempt) { $results.attempt.gates } else { $results.gates }   # the attempt is the newer run
    $found = $false; $version = Get-PatchVersion "$dir/$name.patch"
    foreach ($gate in $gateBuild.Keys) {
      $g = $latest[$gate]
      if (-not $g -or $g.chromium_revision -ne $revision) { continue }
      if (-not $results.attempt -and $g.patch_version -and $g.patch_version -ne $version) { continue }
      foreach ($i in $g.items) {
        # Results saved before the flaky test rules (2026-12-25) call every test that passed on a retry flaky.
        if ($i.status -eq 'flaky') {
          $i.status = if ("$($i.actual)" -match 'CRASH') { 'failed' } elseif ($i.test -like "wpt_internal/$name/*") { 'unsteady proposal test' } else { 'unsteady' }
          $i.recheck = $i.status -eq 'unsteady'; $i.legacy = $true
        } elseif ($i.status -eq 'known failure' -and -not $i.signatures -and "$($i.actual)" -match 'CRASH' -and "$($i.reason)" -like 'Also fails*') {
          # They also excused a crash that happened with the features off too. The patches' code is in that build.
          $i.status = 'failed'; $i.recheck = $true; $i.legacy = $true
        }
        if (-not $i.recheck -and $i.status -ne 'unsteady proposal test') { continue }
        $found = $true
        $work.Add([pscustomobject]@{ proposal = $name; build = $gateBuild[$gate]; gate = $g; item = $i; test = $i.test; own = $i.test -like "wpt_internal/$name/*"
                                     on = [Collections.Generic.List[object]]::new(); off = [Collections.Generic.List[object]]::new(); plain = [Collections.Generic.List[object]]::new(); verdict = 'undecided'; alone = '' })
      }
    }
    if ($found) {
      $patches[$name] = [pscustomobject]@{ name = $name; repo = $repo; dir = $dir; file = $file.FullName; results = $results; family = (Split-Path $repo -Leaf) -replace '-Additions$'
                                           meta = Get-Content "$dir/patch.json" -Raw | ConvertFrom-Json; version = ($g.patch_version ?? $version) }
    }
  }
}
if (-not $work.Count) { 'Nothing to check: no unsteady tests in the results for this build.'; return }
"$($work.Count) unsteady results to check, in $($patches.Count) patches, on Chromium $($revision.Substring(0, 10))"

Set-ProposalFeatures $Chromium
$suitesFile = "$Chromium/third_party/blink/web_tests/VirtualTestSuites"
$original = [IO.File]::ReadAllText($suitesFile)
function New-Suite($prefix, $bases, $switches) {
  [ordered]@{ prefix = $prefix; platforms = @('Linux', 'Mac', 'Win'); bases = @($bases | Select-Object -Unique); args = @($switches); expires = 'never'; owners = @('incubator@example.com') }
}
# Waits for run_web_tests itself, with its output in a file, not for its output pipe: a test browser that hangs on exit
# (Windows can't end it) keeps holding the pipe, which stalled whole batches. Such a browser is logged, never hidden.
# The arguments are joined with spaces, unquoted, so none may contain a space (an OutRoot with a space is refused).
function Invoke-WebTests([string[]]$arguments, $dir) {
  if ($arguments -match '\s') { throw "A run_web_tests argument has a space: $($arguments -match '\s')" }
  New-Item -ItemType Directory -Force $dir | Out-Null
  $log = "$dir/run_web_tests.log"; $script:runStart = $t0 = Get-Date
  $p = Start-Process vpython3 -ArgumentList (@('third_party/blink/tools/run_web_tests.py') + $arguments) -NoNewWindow -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  # While it runs, note each test browser's flags: a browser that hangs on exit may no longer show them.
  $seen = @{}
  $browsers = { if ($IsWindows) { @(Get-CimInstance Win32_Process -Filter "Name='content_shell.exe'" | Where-Object { $_.CreationDate -ge $t0 -and $_.CommandLine -notmatch '--type=' }) } }
  while (-not $p.WaitForExit(15000)) { foreach ($c in & $browsers) { if ($c.CommandLine) { $seen[$c.ProcessId] = $c.CommandLine } } }
  $out = (Get-Content $log, "$log.err" -Raw -ErrorAction SilentlyContinue) -join "`n"
  if ($out -match 'holding the OS lock') { return $out }   # another run's browsers aren't this run's
  try {
    $left = & $browsers
    if ($left) { Start-Sleep 30; $left = & $browsers }   # browsers that close normally are gone by now
    foreach ($c in $left) {
      $line = $c.CommandLine ?? $seen[$c.ProcessId]
      $suite = if ($line) { ([regex]::Matches($line, '--(enable|disable)-blink-features=\S+').Value -join ' ') } else { 'its flags are unknown' }
      $note = "=== test browser hung on exit: content_shell $($c.ProcessId), started $($c.CreationDate.ToString('s')), $suite. Run: $dir"
      Write-Host $note; Add-Content "$dir/hung-browsers.txt" $note
    }
  } catch { Write-Host "=== couldn't check for test browsers left running: $_" }
  $out
}
# Missing, old or incomplete results count as not run, never as passed.
function Assert-Complete($results, $out) {
  $r = if ((Test-Path $results) -and (Get-Item $results).LastWriteTime -ge $script:runStart) { (Get-Content $results -Raw) -replace '^ADD_RESULTS\(|\);\s*$' | ConvertFrom-Json }
  if (-not $r -or $r.interrupted) { throw "run_web_tests didn't run to the end: $(($out -split "`n" | Select-Object -Last 3) -join ' ')" }
}
function Invoke-Turn([string]$target, $suites, [int]$times, [int]$jobs) {
  # Each patch and side is a virtual test suite with its own switches, all in one run: A on, A off, A on, A off and so on.
  $at = $original.LastIndexOf(']')
  [IO.File]::WriteAllText($suitesFile, $original.Substring(0, $at).TrimEnd().TrimEnd(',') + ",`n" + (@($suites | ForEach-Object { $_ | ConvertTo-Json -Depth 5 }) -join ",`n") + "`n]`n", [Text.UTF8Encoding]::new($false))
  $dir = Join-Path $OutRoot $target; Remove-Item -Recurse -Force "$dir/layout-test-results" -ErrorAction SilentlyContinue
  $histories = "$dir/layout-test-results/run_histories.json"
  $arguments = @('-t', $target, '--no-show-results', '--enable-leak-detection', "--iterations=$times", '--num-retries=0', "--results-directory=$dir", "--write-run-histories-to=$histories",
    '--exit-after-n-failures=1000000', '--exit-after-n-crashes-or-timeouts=1000000', '--fully-parallel') +   # without it, tests in one folder run one at a time
    @(if ($jobs) { "--child-processes=$jobs" } elseif ($target -eq 'Asan') { "--child-processes=$AsanJobs" }) +
    @(if ($target -eq 'Asan' -and $IsWindows) { '--additional-driver-flag=--no-sandbox' }) + @($suites | ForEach-Object { "virtual/$($_.prefix)" })
  do {
    $out = Invoke-WebTests $arguments $dir
    $busy = $out -match 'holding the OS lock'
    if ($busy) { Start-Sleep 60 }
  } while ($busy)
  Assert-Complete "$dir/layout-test-results/full_results.json" $out
  if (-not (Test-Path $histories)) { throw "run_web_tests wrote no run histories: $(($out -split "`n" | Select-Object -Last 3) -join ' ')" }
  $histories
}
function Measure-Work($w) {
  $plain = if ($PlainTarget -and $w.build -eq 'Default') { Measure-Attempts $w.plain }
  if (-not $w.own) { return Get-FlakyVerdict (Measure-Attempts $w.on) (Measure-Attempts $w.off) $plain }
  $on = Measure-Attempts $w.on
  if ($on.crashed) { 'crash' } elseif ($on.failed) { 'own' } elseif ($on.runs -lt $FlakyRepeats) { 'undecided' } else { 'own clean' }
}

# 2. Repeat them, in turns, until each has a verdict or has run 300 times each way.
$clock = [Diagnostics.Stopwatch]::StartNew()
New-Item -ItemType Directory -Force $OutRoot | Out-Null
Push-Location $Chromium
try {
  for ($done = 0; $done -lt $FlakyRepeatsMax; $done += $Turn) {
    $open = @($work | Where-Object verdict -eq 'undecided')
    if (-not $open) { break }
    foreach ($target in @('Default', 'Asan') + @($PlainTarget | Where-Object { $_ })) {
      $here = @($open | Where-Object { if ($target -eq $PlainTarget) { $_.build -eq 'Default' -and -not $_.own } else { $_.build -eq $target } })
      if (-not $here) { continue }
      $suites = foreach ($name in $here.proposal | Select-Object -Unique) {
        $mine = @($here | Where-Object proposal -eq $name); $meta = $patches[$name].meta
        if ($target -eq $PlainTarget) { New-Suite "inc-plain-$name" $mine.test @(Get-FeatureArgs $meta 'Off'); continue }
        New-Suite "inc-on-$name" $mine.test @(Get-FeatureArgs $meta 'On')
        $compare = @($mine | Where-Object { -not $_.own })
        if ($compare) { New-Suite "inc-off-$name" $compare.test @(Get-FeatureArgs $meta 'Off') }
      }
      $suites = @($suites)
      $histories = Invoke-Turn $target $suites $Turn
      foreach ($s in $suites) {
        $null, $side, $name = $s.prefix -split '-', 3
        $attempts = Read-Attempts $histories $s.prefix
        Save-Attempts $attempts @{ label = "$name-$target-repeat-$side"; proposal = $name; build = $(if ($side -eq 'plain') { 'plain' } else { $target }); feature = $side; revision = $revision
          patch_version = $patches[$name].version; repeats = $Turn }
        foreach ($w in $here | Where-Object proposal -eq $name) { foreach ($a in @($attempts[$w.test] | Where-Object { $_ })) { $w.$side.Add($a) } }
      }
    }
    # The first verdict is after 100 runs, and then again only at 300: looking after every turn would find a pattern by chance.
    if ($done + $Turn -ge $FlakyRepeats -and ($done + $Turn -lt $FlakyRepeats + $Turn -or $done + $Turn -ge $FlakyRepeatsMax)) {
      foreach ($w in $open) { $w.verdict = Measure-Work $w }
    }
    "$($done + $Turn) runs each way, $([math]::Round($clock.Elapsed.TotalMinutes)) min; still open: $(@($work | Where-Object verdict -eq 'undecided').Count)"
  }
  # A test that only timed out may just need a quieter computer: run it one at a time too, and say so on its page.
  # That never excuses it.
  foreach ($target in 'Default', 'Asan') {
    $slow = @($work | Where-Object { $_.build -eq $target -and $_.on.type -contains 'TIMEOUT' -and -not @($_.on.type | Where-Object { $_ -notin 'PASS', 'TIMEOUT' }).Count })
    if (-not $slow) { continue }
    $suites = @(foreach ($name in $slow.proposal | Select-Object -Unique) {
      $tests = @($slow | Where-Object proposal -eq $name).test
      foreach ($side in 'on', 'off') { New-Suite "inc-$side-$name" $tests @(Get-FeatureArgs $patches[$name].meta $side) }
    })
    $histories = Invoke-Turn $target $suites $Turn 1
    foreach ($s in $suites) {
      $null, $side, $name = $s.prefix -split '-', 3
      $attempts = Read-Attempts $histories $s.prefix
      Save-Attempts $attempts @{ label = "$name-$target-alone-$side"; proposal = $name; build = $target; feature = $side; revision = $revision; patch_version = $patches[$name].version; repeats = $Turn }
      foreach ($w in $slow | Where-Object proposal -eq $name) {
        $m = Measure-Attempts $attempts[$w.test]
        $w.alone += if ($side -eq 'on') { " One test at a time: $($m.failed) of $($m.runs) failed with the feature on" } else { ", $($m.failed) of $($m.runs) with it off." }
      }
    }
  }
} finally {
  [IO.File]::WriteAllText($suitesFile, $original, [Text.UTF8Encoding]::new($false))
  Pop-Location
}

# 3. Write the verdicts into the results, and the confirmed ones into the list.
$now = [datetime]::UtcNow; $checkedOn = "Checked $([TimeZoneInfo]::ConvertTimeBySystemTimeZoneId($now, 'America/Los_Angeles').ToString('MMMM d, yyyy', [cultureinfo]::InvariantCulture))."
# Ended entries go, and so does any entry checked again now.
$entries = [Collections.Generic.List[object]]::new()
foreach ($e in Read-Confirmed) {
  if ((Test-Live $e $revision $now) -and -not @($work | Where-Object { $_.test -eq $e.test -and $_.build -eq $e.build -and $_.proposal -eq $e.proposal -and $e.platform -eq (Get-TestPlatform) }).Count) { $entries.Add($e) }
}
foreach ($w in $work) {
  $on = Measure-Attempts $w.on; $off = Measure-Attempts $w.off; $plain = Measure-Attempts $w.plain; $i = $w.item
  $rates = "$($on.failed) of $($on.runs) runs with the feature on, $($off.failed) of $($off.runs) with it off$(if ($plain.runs) { ", $($plain.failed) of $($plain.runs) in plain Chromium" })"
  $checked = "$checkedOn$($w.alone)"
  $i.recheck = $false
  switch ($w.verdict) {
    'flaky' {
      # A test that failed every time in the results, but not here, still counts there.
      $i.reason = "Fails now and then with or without this patch: $rates. $checked"
      if ($i.status -eq 'unsteady' -and -not $i.listed -and ($i.legacy -or @($i.signatures | Where-Object { $_ }).Count) -and -not @($i.signatures | Where-Object { $_ -and $_ -notin $on.signatures + $off.signatures }).Count) { $i.status = 'flaky in Chromium' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision
        signatures = @($on.signatures + $off.signatures | Select-Object -Unique)
        on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; plain = [ordered]@{ failed = $plain.failed; runs = $plain.runs }
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'crashes in Chromium' {
      $i.reason = "Crashes in the same place in plain Chromium: $rates. $checked"
      if ($i.legacy -or -not @($i.signatures | Where-Object { $_ -and $_ -notin $on.signatures }).Count) { $i.status = 'known failure' }
      $entries.Add([pscustomobject][ordered]@{ test = $w.test; build = $w.build; platform = Get-TestPlatform; proposal = $w.proposal; patch_version = $patches[$w.proposal].version; revision = $revision; crash = $true
        signatures = @($on.signatures); on = [ordered]@{ failed = $on.failed; runs = $on.runs }; off = [ordered]@{ failed = $off.failed; runs = $off.runs }; plain = [ordered]@{ failed = $plain.failed; runs = $plain.runs }
        confirmed = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); expires = $now.AddDays($FlakyDays).ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = $i.reason })
    }
    'less steady' { $i.status = 'less steady'; $i.reason = "Fails more often with this patch, or in a different way: $rates. $checked" }
    'crash' { $i.status = 'failed'; $i.reason = "Crashed or leaked memory when repeated ($($on.failed) of $($on.runs) runs failed with the feature on). $checked" }
    'own' { $i.reason = "This proposal's own test doesn't pass every time: $($on.failed) of $($on.runs) runs failed. $checked" }
    'own clean' { $i.reason = "This proposal's own test failed once and then passed $($on.runs) times in a row. It counts until the next full run passes. $checked" }
    'needs plain' { $i.reason = "About as unsteady with the feature on and off: $rates. Not yet compared with plain Chromium, so it still counts. $checked"; $i.recheck = $true }
    'not seen' { $i.reason = "Failed, then passed when run again. It didn't fail again: $rates. It counts until the next full run passes. $checked" }
    default { $i.reason = "Unsteady, and the runs don't show why: $rates. $checked"; $i.recheck = $true }
  }
  "{0,-20} {1,-8} {2,-12} {3}: {4}" -f $w.proposal, $w.build, $w.verdict, $w.test, $rates
}
$sorted = @($entries | Sort-Object test, build, proposal)
[IO.File]::WriteAllText($ConfirmedFile, ((ConvertTo-Json ([ordered]@{ entries = $sorted }) -Depth 6) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
foreach ($w in $work) { $w.item.Remove('legacy') }
foreach ($p in $patches.Values) {
  $meta = Get-Content "$($p.dir)/patch.json" -Raw | ConvertFrom-Json -AsHashtable
  foreach ($gate in $gateBuild.Keys) {
    $g = ($p.results.attempt ? $p.results.attempt.gates : $p.results.gates)[$gate]
    if (-not @($work | Where-Object { [object]::ReferenceEquals($_.gate, $g) }).Count -or $gate -eq 'works') { continue }   # works never excuses a test
    # Results from before 2026-12-25 have no summary, but their detail starts with it.
    $summary = $g.summary ?? $(if ("$($g.detail)" -match "^(All \d+ tests ran as expected\.|\d+ tests? ran as expected, \d+ didn't[^:]*:)") { $Matches[1] })
    $new = Get-GateResult $g.items "$summary"
    $g.ok = $new.ok; $g.detail = $new.detail
    if (-not $p.results.attempt -and $meta.gates[$gate]) { $meta.gates[$gate].ok = $new.ok; $meta.gates[$gate].detail = $new.detail }
  }
  [IO.File]::WriteAllText($p.file, (($p.results | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  [IO.File]::WriteAllText("$($p.dir)/patch.json", (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $p.dir -Proposal $p.name -Family $p.family
}
if (-not $NoPush) {
  foreach ($repo in $patches.Values.repo | Select-Object -Unique) {
    $names = @($patches.Values | Where-Object repo -eq $repo | ForEach-Object name)
    git -C $repo add README.md @($names | ForEach-Object { "$_/patch" })
    git -C $repo diff --cached --quiet
    if ($LASTEXITCODE) { git -C $repo commit -q -m "Unsteady tests repeated: $($names -join ', ')"; & "$PSScriptRoot/sync-repo.ps1" -Repo $repo -Proposal $names }
  }
  git -C $incubator add config/flaky-confirmed.json data
  git -C $incubator diff --cached --quiet
  if ($LASTEXITCODE) { git -C $incubator commit -q -m "Flaky tests: results of the repeat runs"; git -C $incubator pull -q --rebase --autostash; git -C $incubator push -q }
}
"Done in $([math]::Round($clock.Elapsed.TotalMinutes)) min"
