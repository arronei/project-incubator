# Writes <proposal>/patch/README.md from templates/patch-README.md and <proposal>/patch/patch.json.
# patch.json holds: flag, summary, gaps, changes (written by whoever writes the patch), and proposal_commit,
# chromium_revision, verified, applies, builds, tests (written by the daily run).
# The list of changed files comes from the .patch file itself; -FilesChanged is accepted for older callers and ignored.
# summary, gaps, changes and the security review are Markdown; markdown.ps1 escapes them and breaks up a dense paragraph.
param([string]$PatchDir, [string]$Proposal, [string]$Family, [string]$FilesChanged)
. "$PSScriptRoot/markdown.ps1"
$files = Select-String -Path "$PatchDir/$Proposal.patch" -Pattern '^diff --git a/(.+?) b/(.+)$' | ForEach-Object {
  $a, $b = $_.Matches[0].Groups[1].Value, $_.Matches[0].Groups[2].Value
  if ($a -eq $b) { "- ``$b``" } else { "- ``$a`` renamed to ``$b``" } }
$FilesChanged = $files -join "`n"
$meta = Get-Content "$PatchDir/patch.json" -Raw | ConvertFrom-Json
# A later run that didn't pass every check (results.json attempt) is what the Checks table and status show; the
# published patch stays, and the results page keeps the last full results below it.
$res = if (Test-Path "$PatchDir/results.json") { Get-Content "$PatchDir/results.json" -Raw | ConvertFrom-Json }
$attempt = if ($res.attempt.ran -and (-not $meta.verified -or [datetime]$res.attempt.ran -gt [datetime]$meta.verified) -and (-not $meta.written -or [datetime]$res.attempt.ran -gt [datetime]$meta.written)) { $res.attempt }
$shown = if ($attempt) { $attempt.gates } else { $meta.gates }
$title = (Get-Content "$PatchDir/../README.md" -TotalCount 1) -replace '^#\s*'
$labels = [ordered]@{ works = 'Works: the proposal''s tests and the patch''s own tests pass'; memory = 'Memory safety: no errors under AddressSanitizer'
  regressions = 'No regressions in existing Chromium tests'; performance = 'Performance: no more than 10% slower (coarse screen)'; review = 'Security review' }
$anchors = [ordered]@{ works = 'works'; memory = 'memory-safety'; regressions = 'regressions'; performance = 'performance'; review = 'security-review' }
function Verdict($g) { if ($null -eq $g.ok) { 'Pending' } elseif ($g.ok) { 'Passed' } else { 'Not passed' } }
$checks = "| Check | Result | |`n| --- | --- | --- |`n" + (($labels.Keys | ForEach-Object {
  $g = $shown.$_; "| $($labels[$_]) | $(Verdict $g)$(if ($_ -eq 'review' -and $g.detail) { ': the notes are in Details' } else { ": $(Cell ($g.detail ?? 'not run yet'))" }) | [Details](RESULTS.md#$($anchors[$_])) |" }) -join "`n")
# A patch is published as soon as it's written (written, no verified), then built and tested.
$status = if ($attempt) {
  $failed = @($attempt.gates.PSObject.Properties | Where-Object { $_.Value.ok -eq $false } | ForEach-Object Name)
  "**Latest run $(([datetime]$attempt.ran).ToUniversalTime().ToString('yyyy-MM-dd')) on Chromium $($attempt.chromium_revision.Substring(0, 10)):** $(if ($failed) { "didn't pass $($failed -join ', ')" } else { 'passed' }); see the results page.$(if ($meta.verified) { " Last verified $(([datetime]$meta.verified).ToString('yyyy-MM-dd'))." })"
} elseif ($meta.verified) {
  "Verified $(([datetime]$meta.verified).ToString('yyyy-MM-dd')): it applied, built, and passed $($meta.tests.passed ?? '?') of $($meta.tests.total ?? '?') tests"
} elseif ($meta.builds -and $meta.tests.total) { "**Built; passed $($meta.tests.passed) of $($meta.tests.total) tests$(if ($meta.gates.works.ran) { " on $(([datetime]$meta.gates.works.ran).ToUniversalTime().ToString('yyyy-MM-dd'))" }).** See the Checks table and the results page."
} elseif ($meta.builds -eq $false) { "**Doesn't build yet.** Written $(([datetime]$meta.written).ToString('yyyy-MM-dd')); see the results page." }
elseif ($meta.builds) { "**Builds; not tested yet.** It applied and built with every other patch on the revision above. Test results show here as they come in." }
else { "**Not built or tested yet.** Written $(([datetime]$meta.written).ToString('yyyy-MM-dd')) for the revision above. Build and test results show here as they come in." }
# Links to a proposal's folders, seen from its patch/ folder. A folder with no page of its own (polyfill/ often has no
# README) is a 404 on GitHub Pages, so it links to GitHub's listing.
$root = Split-Path (Resolve-Path $PatchDir)
function Folder([string]$path) {
  if ((Test-Path "$root/$path/index.html") -or (Test-Path "$root/$path/README.md")) { "../$path/" }
  else { "https://github.com/arronei/$Family-Additions/tree/main/$Proposal/$path" }
}
$demoHelp = "turns the polyfill off,`n  so what you see comes from the patch, and the badge in the corner says whether your build implements the feature."
if (Test-Path "$root/spec") {
  $try = "- [Demo](../polyfill/demo.html?polyfill=off): open it in your build with the flag on. This link $demoHelp`n" +
    "- [Spec]($(Folder 'spec')): what the feature should do.`n" +
    "- [Polyfill]($(Folder 'polyfill')): compare your build against it in another browser."
  $tests = "proposal's [tests]($(Folder 'tests'))"
} else {
  # An umbrella proposal, such as system-media-queries: the spec, tests and demos are in a folder for each part.
  $rows = foreach ($part in Get-ChildItem $root -Directory | Where-Object { Test-Path "$($_.FullName)/spec" }) {
    $n = $part.Name
    $links = @(
      if (Test-Path "$part/polyfill/demo.html") { "[Demo](../$n/polyfill/demo.html?polyfill=off)" }
      if (Test-Path "$part/demo/index.html") { "[Native demo](../$n/demo/)" }
      "[Spec]($(Folder "$n/spec"))"
      if (Test-Path "$part/polyfill") { "[Polyfill]($(Folder "$n/polyfill"))" }
      if (Test-Path "$part/tests") { "[Tests]($(Folder "$n/tests"))" })
    "| [$((Get-Content "$part/README.md" -TotalCount 1) -replace '^#\s*')](../$n/) | $($links -join " $([char]0xB7) ") |"
  }
  if (-not $rows) { throw "$Proposal has no spec/ folder, and none of its subfolders has one" }
  $try = "This patch covers several proposals, each with its own pages. Open a demo in your build with the flag on. The Demo link $($demoHelp -replace '\n\s*', ' ') The polyfill is for comparing your build with another browser.`n`n" +
    "| Proposal | Links |`n| --- | --- |`n" + ($rows -join "`n")
  $tests = "proposals' tests, linked in the table above,"
}
# A patch for Firefox, <proposal>-firefox.patch, is written and tested by hand: patch.json has it under kinds.firefox.
$ff = $meta.kinds.firefox
$firefox = if ($ff -and (Test-Path "$PatchDir/$Proposal-firefox.patch")) {
  $rev, $w = $ff.firefox_revision, $ff.gates.works
  $names = [ordered]@{ works = 'Works: the tests in the patch pass'; memory = 'Memory safety: no errors under AddressSanitizer'
    regressions = 'No regressions in existing Firefox tests'; performance = 'Performance' }
  $ffStatus = if ($null -eq $w.ok) { '**Not built or tested yet.**' } else { "$(if ($w.ok) { 'Built and tested' } else { '**Some tests fail.** Tested' }) $(([datetime]$w.ran).ToUniversalTime().ToString('yyyy-MM-dd')): $($w.passed) of $($w.total) tests pass" }
  $ffRows = foreach ($k in $names.Keys) { $g = $ff.gates.$k; "| $($names[$k]) | $(if ($null -eq $g.ok) { 'Not run yet' } else { "$(Verdict $g)$(if ($g.detail) { ": $(Cell $g.detail)" })" }) |" }
  @"
## Firefox

There is also a patch for Firefox. It's updated by hand, not every day.

| | |
| --- | --- |
| Patch | [``$Proposal-firefox.patch``]($Proposal-firefox.patch) · <a href="$Proposal-firefox.patch" download>Download</a> |
| View the changes | [Side-by-side diff](https://arronei.github.io/$Family-Additions/diff/?patch=$Proposal&version=firefox) |
| Firefox revision | [``$rev``](https://github.com/mozilla-firefox/firefox/commit/$rev) |
| Status | $ffStatus |
| Preference | ``$($ff.pref)``, off by default |

| Check | Result |
| --- | --- |
$($ffRows -join "`n")

Follow Mozilla's guide to [building Firefox](https://firefox-source-docs.mozilla.org/setup/index.html), then apply the patch in
your checkout and build:

``````sh
git fetch origin $rev
git checkout -b incubator/$Proposal $rev
git am path/to/$Proposal-firefox.patch
./mach build
``````

To turn the feature on, open ``about:config`` in your build and set ``$($ff.pref)`` to true, or start it with:

``````sh
./mach run --setpref $($ff.pref)=true
``````

To run the tests, which turn it on themselves:

``````sh
./mach wpt $($ff.tests_folder)
``````

### Not implemented yet in Firefox

$(Prose ($ff.gaps ?? 'Nothing known.'))


"@
} else { '' }
$values = @{
  FIREFOX = $firefox
  TRY = $try; TESTS = $tests
  CHECKS = $checks
  TITLE = $title; PROPOSAL = $Proposal; FAMILY = "$Family Additions"; FLAG = $meta.flag
  PATCH_FILE = "$Proposal.patch"; BRANCH = "incubator/$Proposal"
  CHROMIUM_REVISION = $meta.chromium_revision; STATUS = $status
    SUMMARY = Prose $meta.summary; GAPS = Prose ($meta.gaps ?? 'Nothing known.'); CHANGES = Prose ($meta.changes ?? 'First patch.')
  FILES_CHANGED = $FilesChanged; REPO_URL = "https://github.com/arronei/$Family-Additions"
  DIFF_URL = "https://arronei.github.io/$Family-Additions/diff/?patch=$Proposal"
  # A row after "View the changes" linking the native-only demo, when the proposal has one; nothing otherwise.
  DEMO_ROW = if (Test-Path "$PatchDir/../demo/index.html") { "`n| Native demo | [Demo](../demo/): checks the browser's own implementation, with no polyfill, and shows pass, fail, or not supported for each behavior |" } else { '' }
}
$text = Get-Content "$PSScriptRoot/../templates/patch-README.md" -Raw
foreach ($k in $values.Keys) { $text = $text.Replace("{{$k}}", "$($values[$k])") }
if ($text -match '\{\{\w+\}\}') { throw "patch README for $Proposal still has $($Matches[0])" }
[IO.File]::WriteAllText("$PatchDir/README.md", $text.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
# RESULTS.md: every test and check behind the Checks table, from results.json (daily/save-results.ps1), with why each
# one that didn't pass or didn't run didn't, and an excerpt of its log.
$results = if (Test-Path "$PatchDir/results.json") { Get-Content "$PatchDir/results.json" -Raw | ConvertFrom-Json }
$headings = [ordered]@{ works = 'Works'; memory = 'Memory safety'; regressions = 'Regressions'; performance = 'Performance'; review = 'Security review' }
$explain = [ordered]@{
  works = "The proposal's own tests in Chrome with only this feature on, then the patch's web_tests in ``wpt_internal/$Proposal``."
  memory = "The patch's web_tests and the regression folders below, in an AddressSanitizer build with leak detection. A crash, memory error or leak fails a test, even if it passes when run again. A leak doesn't count only if it's as common with the feature off and Chromium's own leak tests show it too."
  regressions = "Chromium's existing web_tests in the folders patch.json lists, with the feature on. A test counts if it fails with the patch and not without it, or if it only passes some of the time and that isn't shown to happen without the patch too."
  performance = "Chromium's blink_perf suites, with the feature on and off in the same build, alternating, medians of 3 rounds. A suite fails if it's more than 10% slower overall. Each story's change is listed. A side measurement that's 0 ms in most samples is compared by the time it adds to its story; it runs on a PC that's also in use, so single stories are noisy. A story that gives a number only with the feature off fails its suite."
  review = "The patch writer's review against Chromium's security guidelines." }
$why = [ordered]@{ 'failed' = 'Failed with the patch, and not known to fail without it.'; 'known failure' = 'Also fails without the patch, so it doesn''t count against it.'
  'unsteady' = 'Failed, then passed when run again. Not yet compared with the feature off.'
  'less steady' = 'Fails more often with this patch than without it.'; 'unsteady proposal test' = 'This proposal''s own test doesn''t pass every time.'
  'flaky in Chromium' = 'Fails now and then with or without this patch, so it doesn''t count against it.'
  'expected failure' = 'Chromium already expects this test to fail, with or without the patch.'; 'skipped' = 'Not run.'
  'unexpected pass' = 'Passes, though Chromium expects it to fail.'; 'slower' = 'More than 10% slower with the feature on.' }
$order = [Collections.Generic.List[string]]@('failed', 'less steady', 'unsteady proposal test', 'unsteady', 'slower', 'flaky in Chromium', 'known failure', 'expected failure', 'unexpected pass', 'optional', 'skipped', 'passed')   # worst first
# Results saved before the flaky test rules (2026-12-25) call every test that passed on a retry flaky.
foreach ($g in @($results.gates, $results.attempt.gates | Where-Object { $_ } | ForEach-Object { $_.PSObject.Properties.Value })) {
  foreach ($i in $g.items | Where-Object status -eq 'flaky') { $i.status = 'unsteady'; $i.reason = $why['unsteady'] }
}
function Short($rev) { if ($rev) { "[``$($rev.Substring(0, 10))``](https://chromium.googlesource.com/chromium/src/+/$rev)" } else { 'an unrecorded revision' } }
function Section($g, $level) {
  $items = @($g.items)
  $out = @()
  if ($g.ran) { $out += "Ran $(([datetime]$g.ran).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) UTC on Chromium $(Short $g.chromium_revision)$(if ($g.platform -in 'windows', 'linux') { ", on $($g.platform.Substring(0, 1).ToUpper() + $g.platform.Substring(1))" })$(if ($g.minutes) { ", in $($g.minutes) minutes" })." }
  # A failure counts until the check passes on the same system (Join-Check in merge-results.ps1).
  $name = { param($s) $s.Substring(0, 1).ToUpper() + $s.Substring(1) }
  $still = @($g.failed_on.PSObject.Properties.Name; if (-not $g.ok -and $g.platform -and -not $g.passed_on.($g.platform)) { $g.platform }) | Where-Object { $_ -in 'windows', 'linux', 'mac' } | Sort-Object
  $since = @($g.passed_on.PSObject.Properties.Name | Where-Object { $_ -in 'windows', 'linux', 'mac' } | Sort-Object)
  if (-not $g.ok -and ($g.failed_on -or $since)) { $out += "`n$(if ($since) { "Passed on $(($since | ForEach-Object { & $name $_ }) -join ' and '). " })Still counts until it passes on $(($still | ForEach-Object { & $name $_ }) -join ' and ')." }
  if ($g.corrected) { $out += "`nCorrected afterwards: $(SafeText $g.corrected)" }
  if ($items) {
    $counts = $items | Group-Object status | Sort-Object { $order.IndexOf($_.Name) } -Descending |
      ForEach-Object { "$($_.Count) $($_.Name -replace '(failure|proposal test)$', $(if ($_.Count -gt 1) { '$1s' } else { '$1' }))" }
    $out += "
$($items.Count) $(if ($items[0].test -match '^blink_perf') { 'stories' } elseif ($items.Count -eq 1) { 'test' } else { 'tests' }): $($counts -join ', ')."
    $other = @($items | Where-Object status -ne 'passed' | Sort-Object { $order.IndexOf($_.status) })
    if ($other) {
      $out += "`n$level Didn't pass or didn't run`n"
      foreach ($i in $other) {
        $out += "- ``$($i.test)``: **$($i.status)**$(if ($i.actual -and $i.status -ne 'skipped') { " ($($i.actual))" }). $(if ($i.reason) { SafeText $i.reason } else { $why[$i.status] })"
        # HTML, not a code fence: Jekyll doesn't read Markdown inside <details>, so a fence there would show the log's tags
        # as real elements. A blank line before <pre> makes GitHub take everything up to </pre> as is.
        if ($i.log) { $out += "  <details><summary>Log excerpt</summary>`n`n  <pre>$((LogText $i.log) -join "`n  ")</pre>`n`n  </details>" }
      }
    }
    $passed = @($items | Where-Object status -eq 'passed')
    if ($passed) {
      $out += "`n<details markdown=""1""><summary>$($passed.Count) passed</summary>`n"   # markdown="1": Jekyll reads the list as Markdown
      $out += ($passed | ForEach-Object { "- ``$($_.test)``$(if ($_.actual -and $_.actual -notmatch '^PASS') { " ($($_.actual))" })" }) -join "`n"
      $out += "`n</details>"
    }
  } elseif ($null -ne $g.ok) { $out += 'No per-test record: this check ran before the results page existed, or has no tests.' }
  $out -join "`n"
}
$page = @("# $title patch: test results", '',
  "Every test and check behind the [patch page](README.md)'s Checks table. For anything that didn't pass or didn't run, it says why when that's known, with an excerpt of the test's log.", '')
if ($results.attempt) {
  $a = $results.attempt
  $page += "## Latest attempt, not published", ''
  $page += "The daily run on $(([datetime]$a.ran).ToUniversalTime().ToString('yyyy-MM-dd')) rebuilt this patch on Chromium $(Short $a.chromium_revision), and it didn't pass every check, so the patch below stays the published one.", ''
  foreach ($k in $headings.Keys) { if ($a.gates.$k) { $page += "### $($headings[$k]): $(Verdict $a.gates.$k)", '', (Prose "$($a.gates.$k.detail)" -AllBullets), '', (Section $a.gates.$k '####'), '' } }
  $page += "## Published patch", ''
}
foreach ($k in $headings.Keys) {
  $g = $results.gates.$k ?? $meta.gates.$k
  $page += "## $($headings[$k])", '', "**$(Verdict $g)**$(if ($g.detail -and $k -ne 'review') { ": $(SafeText $g.detail)" })", '', $explain[$k], ''
  if ($k -eq 'review' -and $g.detail) { $page += (Prose $g.detail -AllBullets), '' }
  if ($null -eq $g.ok) { $page += 'This check is still running, or hasn''t run yet for this version of the patch.', '' }
  elseif ($k -ne 'review') { $page += (Section ($results.gates.$k ?? $g) '###'), '' }
}
if ($meta.test_changes) {
  # Every change to a copied proposal test or to the patch's own tests after they failed, with why and the spec text
  # that says the old test was wrong. Reviewed independently before the patch is rebuilt.
  $page += '## Changes to tests', '', 'After a test failed, these tests were changed instead of the code. Each says why, and quotes the spec where the old test disagreed with it.', ''
  foreach ($c in $meta.test_changes) {
    $page += "- ``$($c.file)``: $(SafeText $c.change)"
    if ($c.why) { $page += "  - Why: $(SafeText $c.why)" }
    if ($c.spec) { $page += "  - Spec: $(SafeText $c.spec)" }
  }
  $page += ''
}
$page += "Config: [confirmed flaky tests](https://github.com/arronei/web-platform-incubator/blob/main/config/flaky-confirmed.json) · [how the checks work](https://github.com/arronei/web-platform-incubator#quality-gates)"
[IO.File]::WriteAllText("$PatchDir/RESULTS.md", (($page -join "`n") -replace "`r`n", "`n" -replace "`n{3,}", "`n`n") + "`n", [Text.UTF8Encoding]::new($false))
# The repo's front page lists every published patch; refresh it now that this one changed.
& "$PSScriptRoot/fill-patch-index.ps1" -Repo (Join-Path $PatchDir ../..) -Family $Family
