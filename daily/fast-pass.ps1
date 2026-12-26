# Faster test pass: the same checks as daily/gates.ps1 (works, memory, regressions, review), but every patch's web tests
# run in one run_web_tests call per build (out\Default, out\Asan), each patch in its own virtual test suite with only its
# flag on (what gates.ps1 passes as --additional-driver-flag). Failing tests outside a patch's own folder are rerun with
# the feature off, again in one call per build. Results are split back per patch and published as run-full2.ps1 does.
# -NoPublish writes each patch's gates to $OutRoot\<name>.json instead (for comparing with an earlier run).
param([Parameter(Mandatory)][string[]]$Names, [int]$AsanJobs = 8, [switch]$NoPublish, [string]$OutRoot = 'D:\src\.tmp\fast',
      [string]$Total = '56', [int]$Offset = 0)
$ErrorActionPreference = 'Stop'
$Names = @($Names | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
# Patches whose replacement is already on next-build are skipped (D:\src\.tmp\skip-tests.txt): the next build tests them.
$skip = @(Get-Content D:\src\.tmp\skip-tests.txt -ErrorAction SilentlyContinue | ForEach-Object Trim | Where-Object { $_ -and $_ -notlike '#*' })
if ($skip) { $skipped = @($Names | Where-Object { $_ -in $skip }); if ($skipped) { "=== skipped (replacement on next-build): $($skipped -join ', ')" }; $Names = @($Names | Where-Object { $_ -notin $skip }) }
$env:TEMP='D:\src\.tmp'; $env:TMP='D:\src\.tmp'; $env:VPYTHON_VIRTUALENV_ROOT='D:\src\.vpython-root'
$env:INCUBATOR_REPOS='D:\src\pub\HTML-Additions;D:\src\pub\CSS-Additions;D:\src\pub\JavaScript-Additions'
$inc = 'D:\src\project-incubator'; $src = 'D:\src\chromium\src'
$rev = git -C $src rev-parse "HEAD~$Total"; if ($LASTEXITCODE) { throw "HEAD~$Total isn't a commit" }
. "$inc/daily/flaky.ps1"
Set-ProposalFeatures $src
. "$inc/daily/patch-code.ps1"   # $inc, not $PSScriptRoot: run-full3.ps1 runs a copy of this script
$vts = "$src\third_party\blink\web_tests\VirtualTestSuites"
New-Item -ItemType Directory -Force $OutRoot | Out-Null
$list = foreach ($n in $Names) {
  foreach ($r in 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions') {
    $d = "D:\src\pub\$r\$n\patch"
    # INCUBATOR_NEXT (run-full3.ps1 -NextBuild) lists patches on the repo's next-build branch (checked out in
    # D:\src\.tmp\nb-<repo>) is built instead of main's copy. Its draft patch.json, if any, is D:\src\.tmp\<name>.patch.json.
    $cand = if ($n -in (($env:INCUBATOR_NEXT ?? '') -split ',') -and (Test-Path "D:\src\.tmp\nb-$r\$n\patch\$n.patch")) { "D:\src\.tmp\nb-$r\$n\patch\$n.patch" }
    $draft = if ($cand -and (Test-Path "D:\src\.tmp\$n.patch.json")) { "D:\src\.tmp\$n.patch.json" }
    if ((Test-Path "$d\patch.json") -or $draft) {
      $m = Get-Content $(if ($draft) { $draft } else { "$d\patch.json" }) -Raw | ConvertFrom-Json
      [pscustomobject]@{ name = $n; repo = "D:\src\pub\$r"; family = $r -replace '-Additions$'; dir = $d; meta = $m
                         prefix = "inc-$n"; own = "wpt_internal/$n"; regs = @($m.regression_tests | Where-Object { $_ }); cand = $cand; draft = $draft
                         version = Get-PatchVersion $(if ($cand) { $cand } else { "$d\$n.patch" }) }
      break
    }
  }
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
function Run-WebTests($target, $dir, [string[]]$prefixes, [string[]]$options = @()) {
  $arguments = @('-t', $target, '--no-show-results', '--enable-leak-detection', '--exit-after-n-failures=1000000', '--exit-after-n-crashes-or-timeouts=1000000', "--results-directory=$dir", "--write-run-histories-to=$dir/layout-test-results/run_histories.json") +
    @(if ($target -eq 'Asan') { '--additional-driver-flag=--no-sandbox', "--child-processes=$AsanJobs" }) +
    @($options | Where-Object { $_ }) + @($prefixes | Where-Object { $_ } | ForEach-Object { "virtual/$_" })
  Remove-Item -Recurse -Force "$dir/layout-test-results" -ErrorAction SilentlyContinue
  do {
    $out = Invoke-WebTests $arguments $dir
    $busy = $out -match 'holding the OS lock'
    if ($busy) { Start-Sleep 60 }
  } while ($busy)
  Assert-Complete "$dir/layout-test-results/full_results.json" $out
  if (-not (Test-Path "$dir/layout-test-results/run_histories.json")) { throw "run_web_tests wrote no run histories: $(($out -split "`n" | Select-Object -Last 3) -join ' ')" }
  ($out -split "`n" | Where-Object { $_ -match 'tests ran as expected|unexpected' } | Select-Object -Last 1)
}
function Save-Slice($dir, $prefix, $dest, $p, $target, $side) {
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
  if (-not $NoPublish) { Save-Attempts $attempts @{ label = "$($p.name)-$target-$side"; proposal = $p.name; build = $target; feature = $side; revision = $rev; patch_version = $p.version } }
  $attempts
}
function Split-Results($dir, $prefix, $dest, $p, $target, $side) {
  # One patch's slice of a combined run, with the virtual prefix taken off, so web-test-items.ps1 and
  # expectations see the same test names as a run of that patch alone.
  $res = "$dir/layout-test-results"
  $json = Get-Content "$res/full_results.json" -Raw
  $all = $json.Substring($json.IndexOf('{'), $json.LastIndexOf('}') - $json.IndexOf('{') + 1) | ConvertFrom-Json
  $node = $all.tests.virtual.$prefix
  Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force $dest | Out-Null
  if (Test-Path "$res/virtual/$prefix") { Copy-Item "$res/virtual/$prefix/*" $dest -Recurse -Force }
  Save-Slice $dir $prefix $dest $p $target $side | Out-Null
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
  $chrome = Join-Path $src 'out\Default\chrome.exe'
  $env:CHROME = $chrome; $drv = @($p.meta.driver_flags | Where-Object { $_ })
  $feat = @($p.meta.flag) + @($drv | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
  $env:CHROME_ARGS = (@("--enable-blink-features=$(($feat | Select-Object -Unique) -join ',')") + @($drv | Where-Object { $_ -notlike '--enable-blink-features=*' })) -join ' '
  $repo = $p.repo; $name = $p.name
  # HTML-Additions' runner uses port 9335 unless CHROME_PORT says otherwise, and connects to whatever Chrome holds it.
  # A Chrome left there by an earlier run lacks this feature, which once turned whole patches into 0 passes: not run.
  $port = if ($p.family -eq 'HTML') { 9335 }
  if ($port -and (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
    return @{ error = "port $port is held by another Chrome (pid $((Get-NetTCPConnection -LocalPort $port -State Listen)[0].OwningProcess)), so the tests would run without this feature" }
  }
  $job = Start-ThreadJob { node "$using:repo/tools/run-tests.mjs" $using:name 2>&1 | Out-String }
  if (Wait-Job $job -Timeout 1200) { $out = Receive-Job $job } else {
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object CommandLine -match "run-tests\.mjs.*\b$([regex]::Escape($name))\b" |
      ForEach-Object { taskkill /T /F /PID $_.ProcessId | Out-Null }
    $out = Receive-Job $job; $out += "`nTimed out after 20 minutes."
  }
  Remove-Job $job -Force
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

Push-Location $src
$clock = [Diagnostics.Stopwatch]::StartNew()
try {
  # 1. Proposal tests in Chrome, one patch at a time (each starts its own browser).
  $prop = @{}
  foreach ($p in $list) { if (Test-Path "$($p.repo)/tools/run-tests.mjs") { "proposal tests $($p.name) $(Get-Date -Format s)"; $p | Add-Member tested (git -C $p.repo rev-parse HEAD); $prop[$p.name] = Proposal-Tests $p } }
  $tProp = $clock.Elapsed.TotalMinutes
  # 2. Every patch's own and regression folders, feature on, one call per build.
  $suites = foreach ($p in $list) {
    Suite $p.prefix (@($p.own) + $p.regs) @(Get-FeatureArgs $p.meta 'On')
  }
  Set-Suites $suites
  $items = @{}   # "<target>|<name>" -> items
  $mins = @{}
  foreach ($target in 'Default', 'Asan') {
    $t0 = $clock.Elapsed.TotalMinutes
    "=== $target on $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot\$target-on" @($list.prefix)
    foreach ($p in $list) {
      $items["$target|$($p.name)"] = @(Split-Results "$OutRoot\$target-on" $p.prefix "$OutRoot\$target-on-split\$($p.name)" $p $target 'on')
      Set-OwnTestVerdicts $items["$target|$($p.name)"] $p.own
    }
    # 3. Reruns of tests outside a patch's own folder that failed (gates.ps1: "Also fails with every proposal feature turned off").
    #    A run_web_tests call for whole suites retries a failure 3 times, but say so: one failure isn't enough to excuse a test.
    $off = @(foreach ($p in $list) {
      $mine = @($items["$target|$($p.name)"] | Where-Object { $_.test -notlike "$($p.own)/*" })
      $others = @($mine | Where-Object status -eq 'failed')
      if ($others) {
        Suite "inc-off-$($p.name)" @($others.test) @(Get-FeatureArgs $p.meta 'Off')
        # Every other proposal off and only this one on: tells this patch's failures from another patch's in the combined build.
        Suite "inc-own-$($p.name)" @($others.test) @(Get-FeatureArgs $p.meta 'Own')
      }
      # Tests that only timed out in the big run are run again on their own, feature on: a full machine slows ASan
      # enough to time out tests that pass when run with fewer others (seen in the comparison on 2026-12-24).
      $slow = @($items["$target|$($p.name)"] | Where-Object { $_.status -in 'failed', 'expected failure' -and -not (@("$($_.actual)" -split ' ') | Where-Object { $_ -ne 'TIMEOUT' }) })
      if ($slow) { Suite "inc-re-$($p.name)" @($slow.test) @(Get-FeatureArgs $p.meta 'On') }
    })
    if ($off) {
      Set-Suites (@($suites) + $off)
      "=== $target off $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot\$target-off" @($off.prefix) '--num-retries=3' | Out-Null
      foreach ($p in $list) {
        if ("inc-re-$($p.name)" -in $off.prefix) {
          $re = @{}; foreach ($i in (Split-Results "$OutRoot\$target-off" "inc-re-$($p.name)" "$OutRoot\$target-re-split\$($p.name)" $p $target 'on-alone')) { $re[$i.test] = $i }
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
        $o = @{}; foreach ($i in (Split-Results "$OutRoot\$target-off" "inc-off-$($p.name)" "$OutRoot\$target-off-split\$($p.name)" $p $target 'off')) { $o[$i.test] = $i }
        $own = @{}; foreach ($i in (Split-Results "$OutRoot\$target-off" "inc-own-$($p.name)" "$OutRoot\$target-own-split\$($p.name)" $p $target 'own')) { $own[$i.test] = $i }
        Set-RerunVerdicts @($items["$target|$($p.name)"] | Where-Object { $_.test -notlike "$($p.own)/*" }) $o $own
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
      "=== $target listed $(Get-Date -Format s)"; Run-WebTests $target "$OutRoot\$target-listed" @($extra.prefix) '--iterations=4', '--num-retries=0' | Out-Null
      foreach ($p in $list | Where-Object { $listed[$_.name] }) {
        $tries = @{}; foreach ($side in 'on', 'off') { $tries[$side] = Save-Slice "$OutRoot\$target-listed" "inc-l$side-$($p.name)" "$OutRoot\$target-listed-split\$($p.name)-$side" $p $target "listed-$side" }
        Set-ListedVerdicts $listed[$p.name] $tries.on $tries.off
      }
    }
    Set-Suites $suites
    foreach ($p in $list) { Set-ConfirmedVerdicts $items["$target|$($p.name)"] $p.name $p.version $target $rev (Read-Confirmed) }
    $mins[$target] = [math]::Round($clock.Elapsed.TotalMinutes - $t0, 1)
  }
  "=== timing: proposal tests $([math]::Round($tProp,1)) min, Default $($mins.Default) min, Asan $($mins.Asan) min"

  # 4. Each patch's gates, in gates.ps1's shape.
  $all = [ordered]@{}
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
    $g.memory = Gate-Result @($items["Asan|$($p.name)"])
    $g.regressions = if (-not $p.regs) { @{ ok = $false; detail = 'patch.json lists no regression_tests' } } else { Gate-Result $regItems }
    $rv = $p.meta.security_review
    $g.review = @{ ok = [bool]$rv.ok; detail = if ($rv) { $rv.notes } else { 'No security review recorded' } }
    foreach ($gate in $g.Values) { $gate.patch_version = $p.version }
    $all[$p.name] = $g
    [IO.File]::WriteAllText("$OutRoot\$($p.name).json", ($g | ConvertTo-Json -Depth 8))
  }
} finally {
  [IO.File]::WriteAllText($vts, $original, [Text.UTF8Encoding]::new($false))
  Pop-Location
}
if ($NoPublish) { "=== done (not published) $(Get-Date -Format s)"; return }

# 5. Publish each patch's results as run-full2.ps1 does.
function Set-Health($note) {
  Push-Location $inc
  try {
    & "$inc\daily\run.ps1" -DetectOnly -NoClaude *> $null
    $f = "$inc\status.json"; $s = Get-Content $f -Raw | ConvertFrom-Json -AsHashtable
    $s.build = [ordered]@{ state = 'running'; finished = $null; note = $note }
    [IO.File]::WriteAllText($f, (($s | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
    git add status.json; if (Test-Path data) { git add data }; git commit -q -m "Full build: $note" 2>$null; git pull -q --rebase --autostash
    if ($LASTEXITCODE) { git checkout -q --theirs status.json; git add status.json; $env:GIT_EDITOR = 'true'; git rebase --continue 2>$null; if ($LASTEXITCODE) { git rebase --abort 2>$null } }
    git push -q
  } finally { Pop-Location }
}
$short = $rev.Substring(0, 10)
$k = $Offset
foreach ($p in $list) {
  $k++; $gates = $all[$p.name]; $patchDir = $p.dir; $newCode = $false
  try {
    for ($try = 1; $try -le 3; $try++) {
      git -C $p.repo pull -q --rebase --autostash
      if ($LASTEXITCODE) { git -C $p.repo rebase --abort 2>$null; git -C $p.repo fetch -q origin main; git -C $p.repo reset -q --hard origin/main }
      git -C $inc pull -q --rebase --autostash
      if ($LASTEXITCODE) { git -C $inc rebase --abort 2>$null }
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
            $dm = Get-Content $p.draft -Raw | ConvertFrom-Json -AsHashtable
            foreach ($key in 'flag', 'summary', 'gaps', 'changes', 'proposal_commit', 'regression_tests', 'perf_benchmarks', 'security_review', 'test_changes', 'written', 'driver_flags') { if ($dm.Contains($key)) { $base[$key] = $dm[$key] } }
          }
          [IO.File]::WriteAllText("$patchDir/patch.json", (($base | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
        } elseif (-not (Test-Path "$patchDir/patch.json")) {
          ($gates | ConvertTo-Json -Depth 8) | Set-Content "$OutRoot\$($p.name)-unpublished.json"
          "not published: $($p.name) has no published patch and its own tests didn't pass"; break
        }
      }
      $meta = Get-Content "$patchDir/patch.json" -Raw | ConvertFrom-Json -AsHashtable
      $now = (Get-Date).ToUniversalTime().ToString('o')
      $meta.applies = $true; $meta.builds = $true; $meta.chromium_revision = $rev; $meta.built_on = 'Local'
      if ($gates.works.total) { $meta.tests = [ordered]@{ passed = $gates.works.passed; total = $gates.works.total } }
      if ($gates.works.ok) {
        $meta.verified = $now
        # Clears the page's "Spec changed" and "Tests changed" marks when this version matches them.
        if ($p.tested) { & "$inc\daily\record-spec-version.ps1" -Repo $p.repo -Proposal $p.name -Meta $meta -Tested $p.tested -Candidate $(if ($newCode) { $p.cand }) }
      }
      [IO.File]::WriteAllText("$patchDir/patch.json", (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
      & "$inc\daily\save-results.ps1" -PatchDir $patchDir -Gates $gates -Revision $rev -Ran $now -Attempt:(-not $gates.works.ok)
      & "$inc\daily\fill-readme.ps1" -PatchDir $patchDir -Proposal $p.name -Family $p.family
      $gates.Keys | % { "{0,-12} {1,-6} {2}" -f $_, $gates[$_].ok, ("$($gates[$_].detail)" -replace '\s+',' ').Substring(0, [Math]::Min(200, "$($gates[$_].detail)".Length)) }
      git -C $p.repo add "$($p.name)/patch/*" README.md
      git -C $p.repo commit -q -m "Full build and checks: $($p.name)" -- "$($p.name)/patch" README.md
      git -C $p.repo pull -q --rebase --autostash
      if ($LASTEXITCODE) { "pull conflict for $($p.name), try $try"; git -C $p.repo rebase --abort 2>$null; git -C $p.repo fetch -q origin main; git -C $p.repo reset -q --hard origin/main; continue }
      git -C $p.repo push -q
      if (-not $LASTEXITCODE) { break }
    }
  } catch { "FAILED $($p.name): $_" }
  "=== published [$k/$Total] $($p.name) $(Get-Date -Format s)"
}
Set-Health "Built on Chromium $short; checks done for $k of $Total patches"
"=== done $(Get-Date -Format s)"
