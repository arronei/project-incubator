# Writes <proposal>/patch/README.md from templates/patch-README.md and <proposal>/patch/patch.json.
# patch.json holds: flag, summary, gaps, changes (written by whoever writes the patch), and proposal_commit,
# chromium_revision, verified, applies, builds, tests (written by the daily run).
# The list of changed files comes from the .patch file itself; -FilesChanged is accepted for older callers and ignored.
param([string]$PatchDir, [string]$Proposal, [string]$Family, [string]$FilesChanged)
$files = Select-String -Path "$PatchDir/$Proposal.patch" -Pattern '^diff --git a/(.+?) b/(.+)$' | ForEach-Object {
  $a, $b = $_.Matches[0].Groups[1].Value, $_.Matches[0].Groups[2].Value
  if ($a -eq $b) { "- ``$b``" } else { "- ``$a`` renamed to ``$b``" } }
$FilesChanged = $files -join "`n"
$meta = Get-Content "$PatchDir/patch.json" -Raw | ConvertFrom-Json
$title = (Get-Content "$PatchDir/../README.md" -TotalCount 1) -replace '^#\s*'
$labels = [ordered]@{ works = 'Works: the proposal''s tests and the patch''s own tests pass'; memory = 'Memory safety: no errors under AddressSanitizer'
  regressions = 'No regressions in existing Chromium tests'; performance = 'Performance: no more than 10% slower (coarse screen)'; review = 'Security review' }
$checks = "| Check | Result |`n| --- | --- |`n" + (($labels.Keys | ForEach-Object {
  $g = $meta.gates.$_; "| $($labels[$_]) | $(if ($null -eq $g.ok) { 'Pending' } elseif ($g.ok) { 'Passed' } else { 'Not passed' }): $($g.detail) |" }) -join "`n")
$values = @{
  CHECKS = $checks
  TITLE = $title; PROPOSAL = $Proposal; FAMILY = "$Family Additions"; FLAG = $meta.flag
  PATCH_FILE = "$Proposal.patch"; BRANCH = "incubator/$Proposal"
  CHROMIUM_REVISION = $meta.chromium_revision; VERIFIED_DATE = ([datetime]$meta.verified).ToString('yyyy-MM-dd')
  TESTS_PASSED = $meta.tests.passed ?? '?'; TESTS_TOTAL = $meta.tests.total ?? '?'
  SUMMARY = $meta.summary; GAPS = $meta.gaps ?? 'Nothing known.'; CHANGES = $meta.changes ?? 'First patch.'
  FILES_CHANGED = $FilesChanged; REPO_URL = "https://github.com/arronei/$Family-Additions"
  DIFF_URL = "https://arronei.github.io/$Family-Additions/diff/?patch=$Proposal"
}
$text = Get-Content "$PSScriptRoot/../templates/patch-README.md" -Raw
foreach ($k in $values.Keys) { $text = $text.Replace("{{$k}}", "$($values[$k])") }
if ($text -match '\{\{\w+\}\}') { throw "patch README for $Proposal still has $($Matches[0])" }
[IO.File]::WriteAllText("$PatchDir/README.md", $text.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
# The repo's front page lists every published patch; refresh it now that this one changed.
& "$PSScriptRoot/fill-patch-index.ps1" -Repo (Join-Path $PatchDir ../..) -Family $Family
