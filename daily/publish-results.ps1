<#
.SYNOPSIS
  Publishes test results that another computer sent (tools/send-results.py) to one proposal repo. It runs in a GitHub job
  (.github/workflows/publish-results.yml), so the computers that test never write to a proposal repo themselves.

.DESCRIPTION
  -Inbox is a checkout of the results repo: results/<family>/<proposal>/<time>-<built on>.json, one file for each run.
  Files are never changed after they're sent, so running this again changes nothing, and nothing has to be marked as done.

  A result is published only if it's for the newest version of the patch:
  - the version on main: its checks replace the ones on the patch's page, each only if it's newer than what's there;
  - the version on next-build, when that's a later version of the patch than main's: published together with its results if
    its own tests pass. If they don't, main keeps its patch and shows the failed run, as fast-pass.ps1 does.
  Newer means on a newer Chromium, or on the same Chromium and run later. Anything else is left out, with the reason.

  regressions/<family>/<time>-<built on>.json lists tests that a patch breaks with its feature off, and that it doesn't run yet.
  They're added to that patch's regression_tests, so they only ever make it run more.

  Failures are published as they are: the patch's page and the health page show them. Nothing here judges a failure.
  With -Push, a push that's refused because someone else pushed first starts again from the new main.
#>
param([Parameter(Mandatory)][string]$Repo,       # a checkout of the proposal repo with its whole history
      [Parameter(Mandatory)][string]$Inbox,
      [hashtable]$ChromiumDates = @{},           # Chromium commit -> date, for tests; otherwise read from Chromium's site
      [int]$Days = 14,                           # older result files are ignored
      [switch]$Push)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/flaky.ps1"
. "$PSScriptRoot/patch-code.ps1"
. "$PSScriptRoot/archived.ps1"
. "$PSScriptRoot/received.ps1"        # Read-Json, Get-Time, Get-Plain, Test-Number, Get-ReceivedFiles
. "$PSScriptRoot/chromium-date.ps1"   # Get-ChromiumDate, which reads $ChromiumDates first
. "$PSScriptRoot/merge-results.ps1"   # Test-Newer, Get-Published
$family = (Split-Path (Resolve-Path $Repo) -Leaf) -replace '-Additions$'
$checks = 'works', 'memory', 'regressions', 'performance'
$statuses = 'passed', 'failed', 'known failure', 'expected failure', 'unexpected pass', 'unsteady', 'less steady', 'unsteady proposal test', 'flaky in Chromium', 'optional', 'skipped', 'slower'

function Invoke-Git { git -C $Repo @args; if ($LASTEXITCODE) { throw "git $args failed" } }
function Save-Json($path, $value) {
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json -Depth 8).Replace("`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# Reads one result file. Whoever has a testing computer's key can write anything in it, so nothing in it is trusted or run:
# everything used as a path, a commit or a value is checked, and only the fields named here are kept.
function Read-Result($file) {
  if ($file.Length -gt 20MB) { throw 'larger than 20 MB' }
  $r = Read-Json $file.FullName
  if ($r.format -ne 1) { throw "unknown format $($r.format)" }
  if ($r.family -cne $family -or $r.proposal -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or $r.proposal -cne $file.Directory.Name) { throw 'the proposal doesn''t match its folder' }
  if ($r.built_on -cnotin 'linux-1', 'linux-2') { throw 'unknown built_on' }
  if ($r.chromium_revision -cnotmatch '^[0-9a-f]{40}$') { throw 'no full Chromium commit' }
  if ($r.patch_version -cnotmatch '^[0-9a-f]{16}$') { throw 'no patch version' }
  if ($r.tested -and $r.tested -cnotmatch '^[0-9a-f]{40}$') { throw 'tested isn''t a full commit' }
  if ((Get-Time $r.ran) -gt [datetime]::UtcNow.AddMinutes(10)) { throw 'its time is in the future' }
  $r.ran = (Get-Time $r.ran).ToString('yyyy-MM-ddTHH:mm:ssZ')
  if ($r.judged) {   # when unsteady tests of this run were repeated
    if ((Get-Time $r.judged) -gt [datetime]::UtcNow.AddMinutes(10) -or (Get-Time $r.judged) -lt (Get-Time $r.ran)) { throw 'the time of its repeats can''t be right' }
    $r.judged = (Get-Time $r.judged).ToString('yyyy-MM-ddTHH:mm:ssZ')
  }
  if (-not $r.gates -or @($r.gates.Keys | Where-Object { $_ -cnotin $checks })) { throw 'no checks, or an unknown one' }
  foreach ($g in $r.gates.Values) {
    if ($null -ne $g.ok -and $g.ok -isnot [bool]) { throw 'a check''s ok isn''t true, false or null' }
    foreach ($k in 'passed', 'total', 'minutes') { if ($null -ne $g[$k] -and (-not (Test-Number $g[$k]) -or $g[$k] -lt 0)) { throw "$k isn't a number" } }
    foreach ($i in @($g.items | Where-Object { $_ })) {
      if ($i.test -isnot [string] -or $i.test -notmatch '^[^`<>{}\\\p{C}]{1,500}\z' -or $i.status -cnotin $statuses) { throw 'a test has a bad name or status' }
      if ("$($i.actual)" -notmatch '^[^`<>{}\[\]\\\p{C}]{0,200}\z') { throw "a test's result has characters it can't have" }
      foreach ($f in @($i.features | Where-Object { $null -ne $_ })) { if ($f -isnot [string] -or $f -cnotmatch '^\w{1,100}\z') { throw 'a test has a bad feature name' } }
    }
    if (@($g.chromium_fixes).Count -gt 20 -or @($g.chromium_fixes | Where-Object { $null -ne $_ -and ($_ -isnot [string] -or $_ -cnotmatch '^[a-z0-9-]{1,60}\z') }).Count) { throw 'a Chromium fix has a bad name' }
    foreach ($s in @($g.suites | Where-Object { $_ })) {
      if ($s.suite -isnot [string] -or $s.suite -cnotmatch '^blink_perf\.\w{1,50}\z' -or $s.story -isnot [string] -or $s.story -cnotmatch '^\w{1,200}\z') { throw 'a suite or story has a bad name' }
      if (-not (Test-Number $s.percent) -or -not (Test-Number $s.story_percent)) { throw 'a suite''s percentage isn''t a number' }
    }
    # A check can't pass with a test that counts against it.
    # Except that one slower story doesn't fail the speed check: each suite as a whole has the limit (speed.ps1).
    $speed = [object]::ReferenceEquals($g, $r.gates.performance)
    if ($speed -and $g.ok -and @($g.suites | Where-Object { $_ -and $_.percent -gt 10 })) { throw 'the speed check says it passed, but a suite is over the limit' }
    if ($g.ok -and @($g.items | Where-Object { $_.status -in 'failed', 'unsteady', 'less steady', 'unsteady proposal test' -or ($_.status -eq 'slower' -and -not $speed) })) { throw 'a check says it passed, but one of its tests didn''t' }
    if ($g.ok -and $null -ne $g.total -and ($g.passed -ne $g.total -or $g.total -lt 1)) { throw 'a check says it passed, but not every test did' }
  }
  if ($null -ne $r.corrects -and ($r.corrects -isnot [string] -or -not $r.corrects.Trim())) { throw 'corrects isn''t a reason' }
  $corrects = if ($r.corrects) { Get-Plain $r.corrects 300 }
  $gates = [ordered]@{}
  foreach ($k in $r.gates.Keys) {
    $g = $r.gates[$k]
    $gates[$k] = @{ ok = $g.ok; detail = Get-Plain $g.detail; minutes = $g.minutes; passed = $g.passed; total = $g.total; summary = Get-Plain $g.summary
      items = @($g.items | Where-Object { $_ } | ForEach-Object {
        # The log goes in a <pre>, where fill-readme.ps1 escapes everything.
        $log = "$($_.log)" -replace '[^\P{C}\n\t]'
        $item = [ordered]@{ test = $_.test; status = $_.status; expected = Get-Plain $_.expected 200; actual = $(if ($_.actual) { "$($_.actual)" }); reason = Get-Plain $_.reason 1000
                    log = $(if ($log) { $log.Substring(0, [Math]::Min(8000, $log.Length)) }) }
        if ($_.features) { $item.features = @($_.features) }   # the switches of its rerun (Set-SharedFeatures in flaky.ps1)
        $item }) }
    if ($g.chromium_fixes) { $gates[$k].chromium_fixes = @($g.chromium_fixes) }   # which fixes for Chromium's own bugs the build had
    if ($k -eq 'performance' -and $g.suites) { $gates[$k].suites = @($g.suites | Where-Object { $_ } | ForEach-Object { [ordered]@{ suite = $_.suite; percent = $_.percent; story = $_.story; story_percent = $_.story_percent } }) }
  }
  # Only a commit on main says which tests ran; anything else would set the page's spec and test marks from nowhere.
  if ($r.tested) { git -C $Repo merge-base --is-ancestor $r.tested origin/main 2>$null; if ($LASTEXITCODE) { $r.tested = $null } }
  @{ corrects = $corrects; family = $r.family; proposal = $r.proposal; built_on = $r.built_on; ran = $r.ran; judged = $r.judged; chromium_revision = $r.chromium_revision
     tested = $r.tested; patch_version = $r.patch_version; gates = $gates; file = $file.Name }
}

# Tests to add to patches here: proposal -> tests. As strict as Read-Result.
function Read-Regressions($file) {
  if ($file.Length -gt 1MB) { throw 'larger than 1 MB' }
  $r = Read-Json $file.FullName
  if ($r.format -ne 1 -or $r.built_on -cnotin 'linux-1', 'linux-2' -or $r.tests -isnot [Collections.IDictionary]) { throw 'unknown format' }
  $ran = Get-Time $r.ran; if ($ran -gt [datetime]::UtcNow.AddMinutes(10)) { throw 'its time is in the future' }
  if ($ran -le [datetime]::UtcNow.AddDays(-$Days)) { return }
  foreach ($n in $r.tests.Keys) {
    if ($n -cnotmatch '^[a-z0-9][a-z0-9-]*\z') { throw 'a bad proposal name' }
    $tests = @($r.tests[$n]); if ($tests.Count -gt 50) { throw 'more than 50 tests for one patch' }
    foreach ($t in $tests) { if ($t -isnot [string] -or $t -cnotmatch '^[A-Za-z0-9_][\w./?=&+-]{0,299}\z' -or $t -match '\.\.') { throw 'a bad test name' } }
    [pscustomobject]@{ proposal = $n; tests = $tests }
  }
}
function Publish-Regressions($r) {
  $file = "$Repo/$($r.proposal)/patch/patch.json"
  if (-not (Test-Path $file) -or (Test-Archived $Repo $r.proposal)) { return }
  $meta = Read-Json $file; $old = @($meta.regression_tests | Where-Object { $_ })
  $new = @($r.tests | Where-Object { -not (Test-Listed $old $_) } | Select-Object -Unique); if (-not $new) { return }
  $meta.regression_tests = $old + $new; Save-Json $file $meta
  "regression tests added: $($new -join ', ')"
}

# The versions of a patch file on a branch, newest first, one for each commit that changed it.
function Get-Versions([string]$ref, [string]$path) {
  foreach ($commit in git -C $Repo log --format=%H $ref -- $path) {
    # A commit that deleted the file has no version.
    if ($text = Read-Git '-C', $Repo, 'show', "${commit}:$path") { Get-PatchTextVersion $text }
  }
}

# Publishes one result into the checkout. Returns what it did, starting with "published" when it changed something.
function Publish-Result($r) {
  $name = $r.proposal; $dir = "$Repo/$name/patch"; $path = "$name/patch/$name.patch"
  if (-not (Test-Path "$Repo/$name/README.md")) { return "left out: there's no proposal $name" }
  if (Test-Archived $Repo $name) { return 'left out: the proposal is archived, and its last results stay' }
  $mainVersion = Get-PatchVersion "$dir/$name.patch"
  $candidate = $false
  if ($r.patch_version -ne $mainVersion) {
    $next = @(if ($hasNext) { Get-Versions 'origin/next-build' $path })
    if (-not $next -or $next[0] -ne $r.patch_version) { return 'left out: it''s for an older version of the patch, or one that was never pushed' }
    # next-build also holds copies older than main's, so main's version has to come before the tested one there.
    if ($mainVersion -and $next.IndexOf($mainVersion) -lt 1) { return 'left out: can''t tell that this version is newer than the published one' }
    $candidate = $true
  }
  $meta = if (Test-Path "$dir/patch.json") { Read-Json "$dir/patch.json" }
  $saved = if (Test-Path "$dir/results.json") { Read-Json "$dir/results.json" } else { @{} }
  $works = $r.gates.works
  $gates = [ordered]@{}; foreach ($k in $checks) { if ($r.gates[$k]) { $gates[$k] = $r.gates[$k] } }

  # The latest failed run, which the page shows first, counts too. If it was for another version of the patch, only the
  # time matters: a new version isn't held back because the old one failed on a newer Chromium.
  $attempt = $saved.attempt
  if ($attempt) {
    $version = @($attempt.gates.Values.patch_version | Where-Object { $_ })[0]
    $newer = if ($version -and $version -ne $r.patch_version) { (Get-Time $r.ran) -gt (Get-Time $attempt.ran) } else { Test-Newer $r $attempt }
    # The same failed run, after its unsteady tests were repeated.
    $again = $r.judged -and $version -eq $r.patch_version -and $r.chromium_revision -eq $attempt.chromium_revision -and (Get-Time $r.ran) -eq (Get-Time $attempt.ran) -and
      -not @($attempt.gates.Values | Where-Object { $_.judged -and (Get-Time $_.judged) -ge (Get-Time $r.judged) })
    if (-not $newer -and -not $again) { return 'left out: a newer run is already on the page' }
  }

  # The page names the Chromium commit, so it has to be one of Chromium's own, not a local one. An unknown one is an error.
  Get-ChromiumDate $r.chromium_revision | Out-Null

  if ($candidate) {
    if ($null -eq $works.ok) { return 'left out: a new version of the patch needs a run of its own tests' }
    if (-not $works.ok) {
      if (-not $meta) { return 'left out: no version is published yet, and this one''s own tests didn''t pass' }
      $there = Get-Published $meta $saved 'works'
      if ($there.ran -and (Get-Time $r.ran) -le (Get-Time $there.ran)) { return 'left out: a newer run is already on the page' }
    }
  } else {
    if (-not $meta) { return 'left out: the patch has no patch.json' }
    foreach ($k in @($gates.Keys)) {
      $there = Get-Published $meta $saved $k
      if ($null -eq $gates[$k].ok -and $there.ran) { $gates.Remove($k); continue }   # couldn't run: keep the last result
      # A result for another version of the patch says nothing about this one.
      if ($there.patch_version -and $there.patch_version -ne $r.patch_version) { continue }
      # A correction says that it's one, and takes the place of the result with exactly its time, once.
      $same = $r.corrects -and $there.ran -and (Get-Time $r.ran) -eq (Get-Time $there.ran) -and $r.chromium_revision -eq $there.chromium_revision -and $r.patch_version -eq $there.patch_version
      if ($same) { if ($there.corrected -ceq $r.corrects) { $gates.Remove($k) }; continue }
      # Otherwise it's published if it changes what's known: an older failure counts too, if the check didn't pass on Linux since.
      $now = $saved.gates.$k ?? $meta.gates.$k
      if (-not $now -or $null -eq $now.ok -or -not $there.ran) { continue }
      $now = $now | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable; $now.ran = $there.ran; $now.chromium_revision = $there.chromium_revision
      $j = Join-Check $now @{ ok = $gates[$k].ok; detail = $gates[$k].detail; summary = $gates[$k].summary; items = $gates[$k].items; platform = 'linux'; ran = $r.ran; judged = $r.judged; chromium_revision = $r.chromium_revision; patch_version = $r.patch_version; corrected = $r.corrects }
      $now.platform = $j.gate.platform
      if ($j.from -eq 'There' -and ($j.gate | ConvertTo-Json -Depth 20 -Compress) -ceq ($now | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable | ConvertTo-Json -Depth 20 -Compress)) { $gates.Remove($k) }
    }
    if (-not $gates.Count) { return 'left out: nothing in it is newer than the page' }
  }

  # This version's own tests failed on another system and didn't pass there since: it isn't published for passing on Linux.
  $held = $candidate -and $works.ok -and $attempt.gates.works -and $attempt.gates.works.patch_version -eq $r.patch_version -and
    (Join-Check $attempt.gates.works @{ ok = $true; platform = 'linux'; ran = $r.ran; chromium_revision = $r.chromium_revision }).gate.ok -eq $false
  if ($candidate -and $works.ok -and -not $held) {
    $temp = Join-Path ([IO.Path]::GetTempPath()) "next-$([guid]::NewGuid())"
    Invoke-Git worktree add -q --detach $temp origin/next-build
    try {
      $file = "$temp/$path"
      $old = if ($mainVersion) { [IO.File]::ReadAllText("$dir/$name.patch") } else { '' }
      $newCode = (Get-PatchCode $old) -ne (Get-PatchCode ([IO.File]::ReadAllText($file)))
      New-Item -ItemType Directory -Force $dir | Out-Null
      Copy-Item $file "$dir/$name.patch" -Force
      if (-not $meta) { $meta = [ordered]@{} }
      if (Test-Path "$temp/$name/patch/patch.json") {
        $new = Read-Json "$temp/$name/patch/patch.json"
        foreach ($k in 'flag', 'summary', 'gaps', 'changes', 'regression_tests', 'perf_benchmarks', 'security_review', 'test_changes', 'written', 'driver_flags', 'depends_on') { if ($new.Contains($k)) { $meta[$k] = $new[$k] } }
        if (-not $meta.proposal_commit) { $meta.proposal_commit = $new.proposal_commit }
      }
      if ($newCode) {
        # A result from before results named their version is for the code that's replaced here, so save-results.ps1 mustn't join it with this one.
        foreach ($k in $checks) { if ($saved.gates.$k -and -not $saved.gates.$k.patch_version) { $saved.gates[$k].patch_version = $mainVersion } }
        # The other checks ran on the older code: they're pending again until they run on this one.
        foreach ($k in $checks) { if (-not $gates[$k]) { if ($meta.gates) { $meta.gates.Remove($k) }; if ($saved.gates) { $saved.gates.Remove($k) } } }
        if (Test-Path "$dir/results.json") { Save-Json "$dir/results.json" $saved }
      }
      if ($r.tested) { & "$PSScriptRoot/record-spec-version.ps1" -Repo $Repo -Proposal $name -Meta $meta -Tested $r.tested -Candidate $(if ($newCode) { $file }) }
    } finally { git -C $Repo worktree remove --force $temp }
    $review = $meta.security_review
    $gates.review = @{ ok = [bool]$review.ok; detail = ($review.notes ?? 'No security review recorded') }
  } elseif ($gates.works.ok -and $r.tested -and -not $held) {
    & "$PSScriptRoot/record-spec-version.ps1" -Repo $Repo -Proposal $name -Meta $meta -Tested $r.tested
  }
  # The page's own facts are about the last run of the patch's own tests, so a memory check alone doesn't change them.
  $failed = $candidate -and ($held -or -not $works.ok)   # a failed candidate leaves main's patch and its results as they were
  if ($gates.works -and $null -ne $works.ok) {
    if ($works.total) { $meta.tests = [ordered]@{ passed = $works.passed; total = $works.total } }
    $meta.applies = $true; $meta.builds = $true; $meta.chromium_revision = $r.chromium_revision; $meta.built_on = $r.built_on
    $meta.verified = $(if ($works.ok) { $r.ran })   # empty when the published version's own tests don't all pass
    if (-not $failed) { Save-Json "$dir/patch.json" $meta }
  }
  foreach ($g in $gates.Values) { $g.patch_version = $r.patch_version; $g.platform = 'linux'; if ($r.corrects) { $g.corrected = $r.corrects }; if ($r.judged) { $g.judged = $r.judged } }   # both labels are Linux computers
  & "$PSScriptRoot/save-results.ps1" -PatchDir $dir -Gates $gates -Revision $r.chromium_revision -Ran $r.ran -Attempt:$failed -Compare
  if ($attempt -and -not $gates.works) {
    # save-results drops the last attempt when it saves a published run. Only a run of the patch's own tests replaces it.
    $now = Read-Json "$dir/results.json"; $now.attempt = $attempt; Save-Json "$dir/results.json" $now
  }
  & "$PSScriptRoot/fill-readme.ps1" -PatchDir $dir -Proposal $name -Family $family | Out-Null
  "published: $(($gates.Keys | Where-Object { $_ -ne 'review' } | ForEach-Object { "$_ $(if ($null -eq $gates[$_].ok) { 'pending' } elseif ($gates[$_].ok) { 'passed' } else { 'NOT PASSED' })" }) -join ', ')$(if ($held) { ' (new version, not published: its own tests still fail on another system)' } elseif ($failed) { ' (new version, not published)' } elseif ($candidate) { ', with a new version of the patch' })"
}

# -Push starts from GitHub's main each time, and a result that can't be used is cleaned up: whatever is only here would be lost.
if ($Push -and ((git -C $Repo status --porcelain) -or (git -C $Repo log --format=%h origin/main..HEAD))) { throw "$Repo has changes or commits that aren't on GitHub; -Push needs a clean copy" }
for ($try = 1; $try -le 5; $try++) {
  if ($Push) { Invoke-Git fetch -q origin; Invoke-Git reset -q --hard origin/main }
  git -C $Repo rev-parse -q --verify origin/next-build *> $null; $hasNext = -not $LASTEXITCODE
  $done = [Collections.Generic.List[string]]::new()
  $files = @(Get-ReceivedFiles $Inbox "results/$family" '[a-z0-9-]+/[\w.-]+\.json')
  $results = foreach ($f in $files) {
    try { $r = Read-Result $f; if ((Get-Time $r.ran) -gt [datetime]::UtcNow.AddDays(-$Days)) { $r } }
    catch { Write-Host "::warning::$($f.Directory.Name)/$($f.Name) can't be used: $("$_" -replace '\s+', ' ')" }
  }
  # Oldest first, so that when several wait, the page ends on the newest.
  foreach ($r in $results | Sort-Object { Get-Time $_.ran }, { Get-Time ($_.judged ?? $_.ran) }, { $_.file }) {
    try {
      $said = Publish-Result $r
      Write-Host "$($r.proposal), $($r.built_on), $($r.ran): $said"
      if ($said -like 'published*') { Invoke-Git add -A; if ($done -notcontains $r.proposal) { $done.Add($r.proposal) } }
    } catch {
      # One bad result mustn't stop or damage the others: put back what's staged so far, which is all the earlier ones.
      Write-Host "::warning::$($r.proposal), $($r.ran): not published: $("$_" -replace '\s+', ' ')"
      git -C $Repo checkout -q -- .; git -C $Repo clean -qfd
    }
  }
  foreach ($f in Get-ReceivedFiles $Inbox "regressions/$family" '[\w.-]+\.json') {
    try {
      foreach ($r in @(Read-Regressions $f)) {
        if ($said = Publish-Regressions $r) { Write-Host "$($r.proposal): $said"; Invoke-Git add -A; if ($done -notcontains $r.proposal) { $done.Add($r.proposal) } }
      }
    } catch { Write-Host "::warning::$($f.Name) can't be used: $("$_" -replace '\s+', ' ')"; git -C $Repo checkout -q -- . }
  }
  git -C $Repo diff --cached --quiet
  if (-not $LASTEXITCODE) { Write-Host 'Nothing new to publish.'; return }
  if (-not $Push) { Write-Host "Not pushed: $($done -join ', ')"; return }
  Invoke-Git commit -q -m "Test results: $($done -join ', ')"
  git -C $Repo push -q origin HEAD:main
  if (-not $LASTEXITCODE) { Write-Host "Pushed: $($done -join ', ')"; return }
  Write-Host "Someone else pushed first; starting again from the new main (try $try)"
}
throw 'Couldn''t push after 5 tries'
