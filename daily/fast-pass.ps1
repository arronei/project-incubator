# Faster test pass: the same checks as daily/gates.ps1 (works, memory, regressions, review), but every patch's web tests
# run in one run_web_tests call per build (out\Default, out\Asan), each patch in its own virtual test suite with only its
# flag on (what gates.ps1 passes as --additional-driver-flag). Failing tests outside a patch's own folder are rerun with
# the feature off, again in one call per build. Results are split back per patch and published as run-full2.ps1 does.
# On Windows, Asan tests run 4 at a time: with 8, slow ones time out with the features on or off (2026-12-26).
# The folders are under $INCUBATOR_ROOT (default D:\src), as in run-full3.ps1. With $INCUBATOR_SEND set, this computer can't push to the
# proposal repos: the results go to the results repo (daily/send.ps1), and GitHub publishes them.
# -NoPublish writes each patch's gates to $OutRoot/<name>.json instead (for comparing with an earlier run).
param([Parameter(Mandatory)][string[]]$Names, [int]$AsanJobs = ($env:INCUBATOR_ASAN_JOBS ?? $(if ($IsWindows) { 4 } else { 8 })), [switch]$NoPublish,
      [string]$OutRoot = (Join-Path ($env:INCUBATOR_ROOT ?? 'D:\src') '.tmp/fast'),
      [string]$Total = '56', [int]$Offset = 0,
      [switch]$OwnOnly,   # only the proposal's tests and the patch's own, on Default: for a patch whose other checks already ran on this Chromium
      [switch]$NoAsan)    # there's no Asan build of this stack: no memory check
$ErrorActionPreference = 'Stop'
$root = $env:INCUBATOR_ROOT ?? 'D:\src'; $tmp = Join-Path $root '.tmp'; $pub = Join-Path $root 'pub'; $src = Join-Path $root 'chromium/src'
$targets = @(if ($OwnOnly -or $NoAsan) { 'Default' } else { 'Default', 'Asan' })
$Names = @($Names | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
# Patches whose replacement is already on next-build are skipped (<root>/.tmp/skip-tests.txt): the next build tests them.
# Not in a nightly run, which takes the newest version of each patch by itself.
$skip = @(if (-not $env:INCUBATOR_NIGHTLY) { Get-Content "$tmp/skip-tests.txt" -ErrorAction SilentlyContinue | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' } })
if ($skip) { $skipped = @($Names | Where-Object { $_ -in $skip }); if ($skipped) { "=== skipped (replacement on next-build): $($skipped -join ', ')" }; $Names = @($Names | Where-Object { $_ -notin $skip }) }
$env:TEMP = $tmp; $env:TMP = $tmp; $env:VPYTHON_VIRTUALENV_ROOT = Join-Path $root '.vpython-root'
$families = 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions'
$env:INCUBATOR_REPOS = @($families | ForEach-Object { Join-Path $pub $_ }) -join ';'
# As in gates.ps1: Linux builds Asan as a component build, where one media class is in two libraries, and without this every start fails.
if ($IsLinux -and -not $env:ASAN_OPTIONS) { $env:ASAN_OPTIONS = 'detect_odr_violation=0:detect_leaks=0' }
$inc = $env:INCUBATOR_HOME ?? (Split-Path $PSScriptRoot)
# The Chromium base: run-full3.ps1 says it (its stack is one commit); otherwise the patches are one commit each on it.
$rev = $env:INCUBATOR_BASE ?? (git -C $src rev-parse "HEAD~$Total"); if ($LASTEXITCODE) { throw "HEAD~$Total isn't a commit" }
. "$inc/daily/flaky.ps1"
Set-ProposalFeatures $src; Set-CrashTree $src $rev
Set-ExpectedEditors $src -Base $rev
$OutputSince = (Get-Date).AddSeconds(-2)   # copies keep the time; some file systems keep only even seconds
. "$inc/daily/web-tests.ps1"
Enter-BatchJob $PSCommandPath   # nothing this batch starts outlives it
. "$inc/daily/archived.ps1"
. "$inc/daily/run-state.ps1"
. "$inc/daily/send.ps1"
. "$inc/daily/chromium-date.ps1"   # Remove-Older
. "$inc/daily/patch-code.ps1"   # $inc, not $PSScriptRoot: a copy of this script outside the repository needs INCUBATOR_HOME
$vts = "$src/third_party/blink/web_tests/VirtualTestSuites"
New-Item -ItemType Directory -Force $OutRoot | Out-Null
# What run-full3.ps1 put in the build; without it, the files as they are now.
$stacked = if ($env:INCUBATOR_STACK -and (Test-Path $env:INCUBATOR_STACK)) { Get-Content $env:INCUBATOR_STACK -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
$list = foreach ($n in $Names) {
  foreach ($r in $families) {
    if (Test-Archived "$pub/$r" $n) { continue }
    $d = "$pub/$r/$n/patch"
    # INCUBATOR_NEXT (run-full3.ps1 -NextBuild) lists patches on the repo's next-build branch (checked out in
    # <root>/.tmp/nb-<repo>) is built instead of main's copy. Its draft patch.json, if any, is <root>/.tmp/<name>.patch.json.
    $cand = if ($n -in (($env:INCUBATOR_NEXT ?? '') -split ',') -and (Test-Path "$tmp/nb-$r/$n/patch/$n.patch")) { "$tmp/nb-$r/$n/patch/$n.patch" }
    $draft = if ($cand) { Get-DraftFile "$tmp/$n.patch.json" $cand }
    if ((Test-Path "$d/patch.json") -or $draft) {
      $m = if (Test-Path "$d/patch.json") { Get-Content "$d/patch.json" -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{} }
      if ($draft) { Merge-Draft $m (Get-Content $draft -Raw | ConvertFrom-Json -AsHashtable) ((Get-PatchVersion $cand) -eq (Get-PatchVersion "$d/$n.patch")) }
      [pscustomobject]@{ name = $n; repo = "$pub/$r"; family = $r -replace '-Additions$'; dir = $d; meta = $m
                         prefix = "inc-$n"; own = "wpt_internal/$n"; regs = @(if (-not $OwnOnly) { Get-RegressionTests $n $m }); cand = $cand; draft = $draft
                         version = $stacked[$n] ? $stacked[$n].built : (Get-PatchVersion $(if ($cand) { $cand } else { "$d/$n.patch" }))
                         published = $stacked[$n] ? $stacked[$n].published : (Get-PatchVersion "$d/$n.patch")}   # main's version then
      break
    }
  }
}
if ($stacked.Count) {
  foreach ($p in $list) { if ($missing = @(Get-MissingPatches $p.meta.depends_on $stacked)) { "=== not tested: $($p.name), because $(Get-MissingText $missing)"; $list = @($list | Where-Object name -ne $p.name) } }
  if (-not $list) { "=== done: nothing to test $(Get-Date -Format s)"; return }
}
"=== fast pass: $(@($list).Count) patches $(Get-Date -Format s)"
if (-not $list) { throw 'no patches found' }
$original = [IO.File]::ReadAllText($vts)

function Set-Suites($suites) {
  # Append to the checkout's VirtualTestSuites (restored in finally); text insert keeps the original bytes.
  $body = ($suites | ForEach-Object { $_ | ConvertTo-Json -Depth 5 }) -join ",`n"
  $i = $original.LastIndexOf(']')
  [IO.File]::WriteAllText($vts, $original.Substring(0, $i).TrimEnd() + ",`n" + $body + "`n]`n", [Text.UTF8Encoding]::new($false))
}
function Suite($prefix, $bases, $flags) {
  [ordered]@{ prefix = $prefix; platforms = @('Linux', 'Mac', 'Win'); bases = @($bases); args = @($flags); expires = 'never'; owners = @('incubator@example.com') }
}
function Run-WebTests($target, $dir, [string[]]$prefixes, [string[]]$options = @()) {
  # --fully-parallel changes only the retries: tests in virtual suites still go folder by folder the first time. A retry has a browser of its own
  # either way, but without this the failures of one folder wait for each other: 66 of them took over 10 minutes, with 60 allowed at once (2026-12-31).
  # Not on Windows, where 4 slow ones side by side could time out again.
  $out = Invoke-TestRunner $target $dir (@(if ($IsLinux) { '--fully-parallel' }; if ($target -eq 'Asan') { if ($IsWindows) { '--additional-driver-flag=--no-sandbox' }; "--child-processes=$AsanJobs" }) +
    @($options | Where-Object { $_ }) + @($prefixes | Where-Object { $_ } | ForEach-Object { "virtual/$_" }))
  ($out -split "`n" | Where-Object { $_ -match 'tests ran as expected|unexpected' } | Select-Object -Last 1)
}
function Save-Slice($dir, $prefix, $dest, $p, $target, $side, $features) {
  # One suite's attempts from a combined run, for web-test-items.ps1 and for data/attempts. Returns them too.
  $file = "$dir/layout-test-results/run_histories.json"
  if ($script:historiesFile -ne "$file $((Get-Item $file).LastWriteTimeUtc.Ticks)") {
    $script:historiesFile = "$file $((Get-Item $file).LastWriteTimeUtc.Ticks)"; $script:histories = @{}
    foreach ($h in (Get-Content $file -Raw | ConvertFrom-Json).run_histories) {
      if ($h.test_name -notmatch '^virtual/([^/]+)/(.+)$') { continue }
      $suite = $Matches[1]; $h.test_name = $Matches[2]
      if (-not $script:histories.ContainsKey($suite)) { $script:histories[$suite] = [Collections.Generic.List[object]]::new() }
      $script:histories[$suite].Add($h)
    }
  }
  $mine = if ($script:histories.ContainsKey($prefix)) { $script:histories[$prefix].ToArray() } else { @() }
  New-Item -ItemType Directory -Force $dest | Out-Null
  [IO.File]::WriteAllText("$dest/run_histories.json", (ConvertTo-Json @{ run_histories = @($mine) } -Depth 20 -Compress))
  $attempts = Read-Attempts "$dest/run_histories.json"
  if (-not $NoPublish) { Save-Attempts $attempts @{ label = "$($p.name)-$target-$side"; proposal = $p.name; build = $target; feature = $side; revision = $rev; patch_version = $p.version; features = $features } }
  $attempts
}
function Split-Results($dir, $prefix, $dest, $p, $target, $side, $features) {
  # One patch's slice of a combined run, with the virtual prefix taken off, so web-test-items.ps1 and
  # expectations see the same test names as a run of that patch alone.
  $res = "$dir/layout-test-results"
  $json = Get-Content "$res/full_results.json" -Raw
  $all = $json.Substring($json.IndexOf('{'), $json.LastIndexOf('}') - $json.IndexOf('{') + 1) | ConvertFrom-Json
  $node = $all.tests.virtual.$prefix
  Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force $dest | Out-Null
  if (Test-Path "$res/virtual/$prefix") { Copy-Item "$res/virtual/$prefix/*" $dest -Recurse -Force }
  Save-Slice $dir $prefix $dest $p $target $side $features | Out-Null
  [IO.File]::WriteAllText("$dest/full_results.json", (@{ tests = $(if ($node) { $node } else { @{} }) } | ConvertTo-Json -Depth 100 -Compress))
  @(& "$inc/daily/web-test-items.ps1" -Dir $dest -Chromium $src)
}
function Gate-Result($items) {
  $ran = @($items | Where-Object { $_.status -ne 'skipped' })
  $unexp = @($items | Where-Object { $_.status -in ($CountedStatuses + 'known failure', 'flaky in Chromium', 'unexpected pass') })
  $summary = if (-not $unexp) { "All $($ran.Count) tests ran as expected." } else { "$($ran.Count - $unexp.Count) tests ran as expected, $($unexp.Count) didn't:" }
  Get-GateResult $items $summary
}
function Proposal-Tests($p) {
  # gates.ps1's works check: the proposal's own tests in Chrome with only this feature on (HTML-Additions only).
  $chrome = Join-Path $src 'out/Default' $(if ($IsWindows) { 'chrome.exe' } else { 'chrome' })
  $env:CHROME = $chrome; $drv = @($p.meta.driver_flags | Where-Object { $_ })
  $feat = @($p.meta.flag) + @($drv | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
  $env:CHROME_ARGS = (@("--enable-blink-features=$(($feat | Select-Object -Unique) -join ',')") + @($drv | Where-Object { $_ -notlike '--enable-blink-features=*' })) -join ' '
  # Ubuntu and Mint block the user namespaces that the sandbox of a browser built here needs.
  if (Test-NoSandbox) { $env:CHROME_ARGS += ' --no-sandbox' }
  $repo = $p.repo; $name = $p.name
  # HTML-Additions' runner attaches to whatever Chrome holds its port: a Chrome left there by an earlier run lacks this
  # feature, which once turned whole patches into 0 passes. So each run gets a free port of its own (web-tests.ps1).
  $env:CHROME_PORT = $port = Get-FreePort
  if ($held = if (Get-Command Get-NetTCPConnection -ErrorAction Ignore) { Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue }) {   # taken since: not run
    return @{ error = "port $port is held by another Chrome (pid $(@($held)[0].OwningProcess)), so the tests would run without this feature" }
  }
  $job = Start-ThreadJob { node "$using:repo/tools/run-tests.mjs" "$using:name/" 2>&1 | Out-String }
  if (Wait-Job $job -Timeout 1200) { $out = Receive-Job $job } else {
    if (-not $IsWindows) { pkill -KILL -f "run-tests\.mjs $([regex]::Escape($name))/" }
    else { Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object CommandLine -match "run-tests\.mjs.*[\s`"]$([regex]::Escape($name))/" |
      ForEach-Object { taskkill /T /F /PID $_.ProcessId | Out-Null } }
    $out = Receive-Job $job; $out += "`nTimed out after 20 minutes."
  }
  Remove-Job $job -Force
  Stop-TestChrome $port $src
  if ($out -match 'Target crashed') { return @{ crashed = $true; log = ($out -split "`n" | Where-Object { $_ -match 'crash|Error' } | Select-Object -First 10) -join "`n" } }
  if ($out -notmatch '(\d+)/(\d+) subtests passed') { return @{ error = 'no test results' } }
  $passed = [int]$Matches[1]; $total = [int]$Matches[2]
  $items = [Collections.Generic.List[object]]::new()
  foreach ($line in $out -split "`r?`n") {
    if ($line -match '^(ok|FAIL)\s+(\S+)\s+(\d+)/(\d+)') {
      $items.Add([ordered]@{ test = $Matches[2]; status = $(if ($Matches[1] -eq 'ok') { 'passed' } else { 'failed' })
                             actual = "$($Matches[3])/$($Matches[4]) subtests"; reason = $null; log = $null })
    } elseif ($line -match '^\s{8}' -and $items.Count -and $items[-1].status -ne 'passed') {
      $items[-1].log = (@($items[-1].log, $line.Trim()) | Where-Object { $_ }) -join "`n"
    }
  }
  foreach ($i in $items) {
    if ($i.status -ne 'failed') { continue }
    $results = @("$($i.log)" -split "`n" | Where-Object { $_ -match '^(PASS|FAIL|TIMEOUT|NOTRUN|PRECONDITION_FAILED)\s' })
    if ($results -and -not @($results | Where-Object { $_ -notmatch '^PRECONDITION_FAILED' })) {
      # Only the failing subtests are logged, so this can be a test whose other subtests passed: drop just the
      # ones that couldn't run from the total (dropping the whole test let passed exceed total).
      $sp = [int]($i.actual -replace '^(\d+)/.*', '$1'); $st = [int]($i.actual -replace '^\d+/(\d+).*', '$1')
      $total -= $st - $sp
      if ($sp) { $i.status = 'passed'; $i.reason = "$($st - $sp) subtests couldn't run in Chrome here (precondition failed); not counted." }
      else { $i.status = 'skipped'; $i.reason = "Couldn't run in Chrome here: every subtest's precondition failed." }
    } elseif ($i.test -match '\.optional\.') {
      $i.status = 'optional'; $i.reason = 'Optional behaviour (.optional. test): not counted.'
      $passed -= [int]($i.actual -replace '^(\d+)/.*', '$1'); $total -= [int]($i.actual -replace '^\d+/(\d+).*', '$1')
    } else { $i.reason = 'Subtests failed in Chrome with only this feature on.' }
  }
  @{ passed = $passed; total = $total; items = @($items) }
}

# run-full3.ps1 starts a batch again when something went wrong in it. Tests that had run to the end don't run again then: a second run
# would go over the failures of the first. $INCUBATOR_RUN is the run and its build.
$testedFile = "$OutRoot/tested.json"
$which = "$env:INCUBATOR_RUN $rev $($targets -join ',') $OwnOnly $(@($list | ForEach-Object { "$($_.name)=$($_.version)" }) -join ' ')"
$before = if ($env:INCUBATOR_RUN) { Read-State $testedFile }
if ($before.which -ceq $which) {
  "=== tested already in this run: only publishing $(Get-Date -Format s)"
  $finished = (Get-UtcTime $before.finished).ToString('o'); $all = $before.gates; $items = $before.items; $tested = $before.tested
} else {
  Push-Location $src
  $clock = [Diagnostics.Stopwatch]::StartNew(); $finished = $null; Remove-Item $testedFile -ErrorAction Ignore
  try {
    # 1. Proposal tests in Chrome, one patch at a time (each starts its own browser).
    $prop = @{}; $tested = @{}
    foreach ($p in $list) { if (Test-Path "$($p.repo)/tools/run-tests.mjs") { "proposal tests $($p.name) $(Get-Date -Format s)"; $tested[$p.name] = git -C $p.repo rev-parse HEAD; $prop[$p.name] = Proposal-Tests $p } }
    $tProp = $clock.Elapsed.TotalMinutes
    # 2. Every patch's own and regression folders, feature on, one call per build.
    $suites = foreach ($p in $list) {
      Suite $p.prefix (@($p.own) + $p.regs) @(Get-FeatureArgs $p.meta 'On')
    }
    Set-Suites $suites
    $items = @{}   # "<target>|<name>" -> items
    $mins = @{}
    foreach ($target in $targets) {
      $t0 = $clock.Elapsed.TotalMinutes
      "=== $target on $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot/$target-on" @($list.prefix)
      foreach ($p in $list) {
        $items["$target|$($p.name)"] = @(Split-Results "$OutRoot/$target-on" $p.prefix "$OutRoot/$target-on-split/$($p.name)" $p $target 'on')
        Set-OwnTestVerdicts $items["$target|$($p.name)"] $p.own
        Set-SharedFeatures $items["$target|$($p.name)"] $p.meta $p.own
      }
      # 3. Reruns of tests outside a patch's own folder that failed (gates.ps1: "Also fails with every proposal feature turned off").
      #    A run_web_tests call for whole suites retries a failure 3 times, but say so: one failure isn't enough to excuse a test.
      $ownGroups = @{}
      $off = @(foreach ($p in $list) {
        $mine = @($items["$target|$($p.name)"] | Where-Object { $_.test -notlike "$($p.own)/*" })
        $others = @($mine | Where-Object status -eq 'failed')
        if ($others) {
          Suite "inc-off-$($p.name)" @($others.test) @(Get-FeatureArgs $p.meta 'Off')
          # Every other proposal off and only this one on: tells this patch's failures from another patch's in the combined build.
          # A test whose expected file patches edit gets those patches' features too, in a suite with the others like it.
          $n = 0
          $ownGroups[$p.name] = @(foreach ($group in Get-OwnGroups $others) {
            $group | Add-Member -PassThru prefix "inc-own$(if ($group.features) { $n++; $n })-$($p.name)"
          })
          foreach ($group in $ownGroups[$p.name]) { Suite $group.prefix @($group.tests) @(Get-FeatureArgs $p.meta 'Own' $group.features) }
        }
        # Tests that only timed out in the big run are run again on their own, feature on: a full machine slows ASan
        # enough to time out tests that pass when run with fewer others (seen in the comparison on 2026-12-24).
        $slow = @($items["$target|$($p.name)"] | Where-Object { $_.status -in 'failed', 'expected failure' -and -not (@("$($_.actual)" -split ' ') | Where-Object { $_ -ne 'TIMEOUT' }) })
        if ($slow) { Suite "inc-re-$($p.name)" @($slow.test) @(Get-FeatureArgs $p.meta 'On') }
      })
      if ($off) {
        Set-Suites (@($suites) + $off)
        "=== $target off $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot/$target-off" @($off.prefix) '--num-retries=3' | Out-Null
        foreach ($p in $list) {
          if ("inc-re-$($p.name)" -in $off.prefix) {
            $re = @{}; foreach ($i in (Split-Results "$OutRoot/$target-off" "inc-re-$($p.name)" "$OutRoot/$target-re-split/$($p.name)" $p $target 'on-alone')) { $re[$i.test] = $i }
            foreach ($i in $items["$target|$($p.name)"]) {
              $r = $re[$i.test]
              if (-not $r -or $i.status -notin 'failed', 'expected failure' -or $r.status -notin 'passed', 'expected failure', 'unsteady') { continue }
              $i.expected = $r.expected; $i.actual = "$($i.actual) (alone: $($r.actual))"
              if ($i.status -eq 'failed' -and $r.status -ne 'expected failure') {
                # Passing alone doesn't clear it: the feature may be what makes it too slow. repeat-flaky.ps1 finds out.
                $i.status = 'unsteady'; $i.recheck = $true
                $i.reason = 'Timed out in the run of every patch together, and passed when run again with fewer tests at once. Not yet compared with the feature off.'
              } else { $i.status = $r.status; $i.log = $r.log; $i.reason = $r.reason; $i.listed = $r.listed; $i.recheck = $r.recheck }
            }
            Set-OwnTestVerdicts $items["$target|$($p.name)"] $p.own
          }
          if ("inc-off-$($p.name)" -notin $off.prefix) { continue }
          $o = @{}; foreach ($i in (Split-Results "$OutRoot/$target-off" "inc-off-$($p.name)" "$OutRoot/$target-off-split/$($p.name)" $p $target 'off')) { $o[$i.test] = $i }
          $own = @{}; $ownDir = @{}
          foreach ($group in $ownGroups[$p.name]) {
            $split = "$OutRoot/$target-own-split/$($group.prefix)"
            foreach ($i in (Split-Results "$OutRoot/$target-off" $group.prefix $split $p $target 'own' $group.features)) { $own[$i.test] = $i; $ownDir[$i.test] = $split }
          }
          Set-RerunVerdicts @($items["$target|$($p.name)"] | Where-Object { $_.test -notlike "$($p.own)/*" }) $o $own "$OutRoot/$target-on-split/$($p.name)" $ownDir "$OutRoot/$target-off-split/$($p.name)" $p.name
        }
      }
      # Tests that Chromium lists as sometimes failing, and that didn't pass: four more runs each with the feature on and off.
      $listed = @{}
      foreach ($p in $list) { $l = @($items["$target|$($p.name)"] | Where-Object { $_.listed -and $_.test -notlike "$($p.own)/*" }); if ($l) { $listed[$p.name] = $l } }
      if ($listed.Count) {
        $extra = @(foreach ($p in $list | Where-Object { $listed[$_.name] }) {
          foreach ($side in 'on', 'off') { Suite "inc-l$side-$($p.name)" @($listed[$p.name].test) @(Get-FeatureArgs $p.meta $side) }
        })
        Set-Suites (@($suites) + $extra)
        "=== $target listed $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot/$target-listed" @($extra.prefix) '--iterations=4', '--num-retries=0' | Out-Null
        foreach ($p in $list | Where-Object { $listed[$_.name] }) {
          $tries = @{}; foreach ($side in 'on', 'off') { $tries[$side] = Save-Slice "$OutRoot/$target-listed" "inc-l$side-$($p.name)" "$OutRoot/$target-listed-split/$($p.name)-$side" $p $target "listed-$side" }
          Set-ListedVerdicts $listed[$p.name] $tries.on $tries.off
        }
      }
      Set-Suites $suites
      foreach ($p in $list) { Set-ConfirmedVerdicts $items["$target|$($p.name)"] $p.name $p.version $target $rev (Read-Confirmed) }
      $mins[$target] = [math]::Round($clock.Elapsed.TotalMinutes - $t0, 1)
    }
    $finished = (Get-Date).ToUniversalTime().ToString('o')   # when the tests ended: publishing can come much later
    "=== timing: proposal tests $([math]::Round($tProp,1)) min, Default $($mins.Default) min, Asan $($mins.Asan) min"

    # 4. Each patch's gates, in gates.ps1's shape.
    $all = [ordered]@{}; $builtFixes = @(Get-BuiltFixes $src | ForEach-Object { $_ -replace '@.*' })   # as in gates.ps1
    foreach ($p in $list) {
      $g = [ordered]@{}
      $def = @($items["Default|$($p.name)"])
      $ownItems = @($def | Where-Object { $_.test -like "$($p.own)/*" })
      $regItems = @($def | Where-Object { $_.test -notlike "$($p.own)/*" })
      $own = Gate-Result $ownItems
      if (-not (Test-Path "$($p.repo)/tools/run-tests.mjs")) {
        $ran = @($own.items | Where-Object { $_.status -ne 'skipped' }); $ok = @($ran | Where-Object { $_.status -in 'passed', 'expected failure' })
        $g.works = @{ ok = ($ran.Count -gt 0 -and $own.ok); detail = "web_tests (the proposal's tests and the patch's own): $($own.detail)"; passed = $ok.Count; total = $ran.Count; items = $own.items }
      } else {
        $r = $prop[$p.name]
        if ($r.crashed) {
          $g.works = @{ ok = $false; detail = "The page crashed while running the proposal's tests. web_tests: $($own.detail)"; passed = 0; total = 0
                        items = @([ordered]@{ test = "$($p.name)/tests"; status = 'failed'; actual = 'CRASH'; reason = 'The renderer crashed.'; log = $r.log }) + @($own.items) }
        } elseif ($r.error) { $g.works = @{ ok = $null; detail = "Couldn't run: $($r.error)" } }
        else { $g.works = @{ ok = ($r.total -gt 0 -and $r.passed -eq $r.total -and $own.ok); detail = "$($r.passed)/$($r.total) proposal tests; web_tests: $($own.detail)"; passed = $r.passed; total = $r.total; items = @($r.items) + @($own.items) } }
      }
      if ('Asan' -in $targets) { $g.memory = Gate-Result @($items["Asan|$($p.name)"]) }
      if (-not $OwnOnly) { $g.regressions = if (-not $p.regs) { @{ ok = $false; detail = 'patch.json lists no regression_tests' } } else { Gate-Result $regItems } }
      $rv = $p.meta.security_review
      $g.review = @{ ok = [bool]$rv.ok; detail = if ($rv) { $rv.notes } else { 'No security review recorded' } }
      foreach ($gate in $g.Values) { $gate.patch_version = $p.version; if ($builtFixes) { $gate.chromium_fixes = $builtFixes } }
      $all[$p.name] = $g
      [IO.File]::WriteAllText("$OutRoot/$($p.name).json", ($g | ConvertTo-Json -Depth 8))
    }
    if ($env:INCUBATOR_RUN) { Save-State $testedFile @{ which = $which; finished = $finished; gates = $all; items = $items; tested = $tested } }
  } finally {
    [IO.File]::WriteAllText($vts, $original, [Text.UTF8Encoding]::new($false))
    Pop-Location
  }
}
if (-not $finished) { throw "The tests didn't run to the end, so nothing is published." }
foreach ($p in $list) { $p | Add-Member tested $tested[$p.name] }
if ($NoPublish) { "=== done (not published) $(Get-Date -Format s)"; return }

if ($env:INCUBATOR_SEND) {
  $k = $Offset
  foreach ($p in $list) {
    $k++
    try { Send-Tested $p $all[$p.name] $rev $finished } catch { "FAILED $($p.name): $_" }
    "=== published [$k/$Total] $($p.name) $(Get-Date -Format s)"   # the status page counts these lines
  }
  try { Send-RegressionTests @($items.Values | ForEach-Object { $_ }) ($env:INCUBATOR_REPOS -split ';') } catch { "Couldn't send regression tests: $_" }
  Set-BuildStatus $inc @{ state = 'running'; finished = $null; minutes = $null; note = "Built on Chromium $($rev.Substring(0, 10)); checks done for $k of $Total patches" }
  "=== done $(Get-Date -Format s)"
  return
}

# 5. Publish each patch's results as run-full2.ps1 does.
function Set-Health($note) {
  Set-BuildStatus $inc @{ state = 'running'; finished = $null; minutes = $null; note = $note } -Message "Full build: $note" -Also 'data'
}
# Moves a proposal repo to main when its own commits don't fit there. What never got to GitHub is kept first: commits on a
# branch unpublished-<time>, changes that aren't committed as a stash. A person has to look at those.
function Reset-ToMain([string]$repo) {
  git -C $repo fetch -q origin main
  if (git -C $repo status --porcelain --untracked-files=no) { git -C $repo stash push -q -m 'kept by fast-pass.ps1'; if ($LASTEXITCODE) { throw "couldn't keep the changes in $repo" }; "=== kept in ${repo}: a stash" }
  if ([int](git -C $repo rev-list --count origin/main..HEAD)) {
    $name = "unpublished-$(Get-Date -Format yyyyMMdd-HHmmss-fff)"; git -C $repo branch $name; if ($LASTEXITCODE) { throw "couldn't keep the commits in $repo" }
    "=== kept in ${repo}: commits that couldn't be published, on the branch $name"
  }
  git -C $repo reset -q --hard origin/main
}
$short = $rev.Substring(0, 10)
$k = $Offset
foreach ($p in $list) {
  $k++; $gates = $all[$p.name]; $patchDir = $p.dir; $newCode = $false
  $mine = [ordered]@{}; foreach ($gate in 'works', 'memory', 'regressions') { if ($null -ne $gates[$gate].ok) { $mine[$gate] = $gates[$gate] } }
  try {
    for ($try = 1; $try -le 3; $try++) {
      git -C $p.repo pull -q --rebase --autostash
      if ($LASTEXITCODE) { git -C $p.repo rebase --abort 2>$null; Reset-ToMain $p.repo }
      git -C $inc pull -q --rebase --autostash
      if ($LASTEXITCODE) { git -C $inc rebase --abort 2>$null }
      # Someone may have published another version of this patch while it was tested here. These results aren't for that
      # one, and a next-build copy mustn't go over it.
      $there = Get-PatchVersion "$patchDir/$($p.name).patch"
      if ($there -ne $p.version -and ($there -ne $p.published -or -not $p.cand -or (Get-PatchVersion $p.cand) -ne $p.version)) {
        "FAILED $($p.name): left out, because main has another version now than the one built and tested here"; break
      }
      # Another computer may have tested this version on a newer Chromium: its results stay. What ran here is noted in them
      # (Join-Check), or the next night would run every check again, and a failure here would never be settled.
      $left = $there -ne $p.version -or (Remove-Older $gates $patchDir $p.version $rev $src)
      $older = [ordered]@{}; foreach ($gate in $mine.Keys) { if (-not $gates.Contains($gate)) { $older[$gate] = $mine[$gate] } }
      if ($older.Count) { & "$inc/daily/save-results.ps1" -PatchDir $patchDir -Gates $older -Revision $rev -Ran $finished -Compare }
      if (-not $left) { "left out: $($p.name)'s results on its page are from a newer Chromium" }
      if ($left) {
        $ranWorks = $gates.Contains('works')
        if ($p.cand) {
          # A next-build patch is published together with its results only once it built and its own tests pass;
          # otherwise main keeps its published patch and gets only the failed attempt (or nothing, if it has none).
          if ($gates.works.ok) {
            New-Item -ItemType Directory -Force $patchDir | Out-Null
            $old = if (Test-Path "$patchDir/$($p.name).patch") { [IO.File]::ReadAllText("$patchDir/$($p.name).patch") } else { '' }
            $newCode = (Get-PatchCode $old) -ne (Get-PatchCode ([IO.File]::ReadAllText($p.cand)))
            Copy-Item $p.cand "$patchDir/$($p.name).patch" -Force
            $base = if (Test-Path "$patchDir/patch.json") { Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{} }
            if ($p.draft) {
              # $there is main's version now, just pulled: with the same patch, main's newer facts stay.
              Merge-Draft $base (Get-Content $p.draft -Raw | ConvertFrom-Json -AsHashtable) ($there -eq (Get-PatchVersion $p.cand))
            }
            if ($newCode) {
              # Checks that didn't run now ran on the older code: they're pending again until they run on this one.
              $saved = if (Test-Path "$patchDir/results.json") { Get-Content "$patchDir/results.json" -Raw | ConvertFrom-Json -AsHashtable }
              foreach ($gate in 'memory', 'regressions') { if (-not $gates.Contains($gate)) { if ($base.gates) { $base.gates.Remove($gate) }; if ($saved.gates) { $saved.gates.Remove($gate) } } }
              if ($saved) { [IO.File]::WriteAllText("$patchDir/results.json", (($saved | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false)) }
            }
            [IO.File]::WriteAllText("$patchDir/patch.json", (($base | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
          } elseif (-not (Test-Path "$patchDir/patch.json")) {
            ($gates | ConvertTo-Json -Depth 8) | Set-Content "$OutRoot/$($p.name)-unpublished.json"
            "not published: $($p.name) has no published patch and its own tests didn't pass"; break
          }
        }
        $meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
        $now = $finished
        $meta.regression_tests = @(Get-RegressionTests $p.name $meta)   # what ran, also from the version on next-build
        if ($ranWorks) { $meta.applies = $true; $meta.builds = $true; $meta.chromium_revision = $rev; $meta.built_on = 'Local' }   # facts of the last run of its own tests
        if ($gates.works.total) { $meta.tests = [ordered]@{ passed = $gates.works.passed; total = $gates.works.total } }
        if ($gates.works.ok) {
          $meta.verified = $now
          # Clears the page's "Spec changed" and "Tests changed" marks when this version matches them.
          if ($p.tested) { & "$inc/daily/record-spec-version.ps1" -Repo $p.repo -Proposal $p.name -Meta $meta -Tested $p.tested -Candidate $(if ($newCode) { $p.cand }) }
        }
        [IO.File]::WriteAllText("$patchDir/patch.json", (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
        & "$inc/daily/save-results.ps1" -PatchDir $patchDir -Gates $gates -Revision $rev -Ran $now -Attempt:($ranWorks -and -not $gates.works.ok)
      }
      & "$inc/daily/fill-readme.ps1" -PatchDir $patchDir -Proposal $p.name -Family $p.family
      if ($left) { $gates.Keys | % { "{0,-12} {1,-6} {2}" -f $_, $gates[$_].ok, ("$($gates[$_].detail)" -replace '\s+',' ').Substring(0, [Math]::Min(200, "$($gates[$_].detail)".Length)) } }
      git -C $p.repo add "$($p.name)/patch/*" README.md
      git -C $p.repo commit -q -m "$(if ($OwnOnly) { 'Daily tests' } else { 'Full build and checks' }): $($p.name)" -- "$($p.name)/patch" README.md; $committed = -not $LASTEXITCODE
      git -C $p.repo pull -q --rebase --autostash
      if ($LASTEXITCODE) { "pull conflict for $($p.name), try $try"; git -C $p.repo rebase --abort 2>$null
        # This commit is made again on the new main. Earlier ones that never got to GitHub stay for the pull above.
        if ($committed) { git -C $p.repo reset -q --keep HEAD~1; if ($LASTEXITCODE) { Reset-ToMain $p.repo } }
        continue }
      git -C $p.repo push -q
      if (-not $LASTEXITCODE) { break }
    }
    if ($try -gt 3) { "FAILED $($p.name): its results couldn't be pushed" }
  } catch { "FAILED $($p.name): $_" }
  # Said for every patch, also one that failed or was left out: the status page counts these lines.
  "=== published [$k/$Total] $($p.name) $(Get-Date -Format s)"
}
# Tests that a patch's code breaks with its feature off, and that it doesn't run yet.
try { Publish-RegressionTests @($items.Values | ForEach-Object { $_ }) ($env:INCUBATOR_REPOS -split ';') } catch { "Couldn't add regression tests: $_" }
Set-Health "Built on Chromium $short; checks done for $k of $Total patches"
"=== done $(Get-Date -Format s)"
