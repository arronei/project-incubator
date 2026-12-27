# Get-PatchCode: a patch file's changes without its commit message and its copies of the proposal's tests, to tell
# whether two versions of a patch differ in code.
function Get-PatchCode([string]$text) {
  $blocks = [regex]::Split($text.Replace("`r`n", "`n"), '(?m)^(?=diff --git )') | Select-Object -Skip 1
  (($blocks | Where-Object { $_ -notmatch '^diff --git a/third_party/blink/web_tests/wpt_internal/' }) -join '') -replace '(?ms)^-- \n[^\n]*\n*\z' -replace '\s+\z'
}
# What a next-build patch's draft patch.json says, put in the published one's data. When the patch is the same as the
# published one, a draft that isn't newer changes nothing that's there: it may only be an old file left on this computer.
$DraftKeys = 'flag', 'summary', 'gaps', 'changes', 'proposal_commit', 'regression_tests', 'perf_benchmarks', 'security_review', 'test_changes', 'written', 'driver_flags', 'depends_on'
function Get-WrittenTime($meta) {
  if ($meta.written -is [datetime]) { return $meta.written.ToUniversalTime() }
  $time = [datetime]::MinValue
  [void][datetime]::TryParse("$($meta.written)", [cultureinfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal', [ref]$time)
  $time
}
function Merge-Draft($Meta, $Draft, [bool]$SamePatch) {
  $keep = $SamePatch -and (Get-WrittenTime $Draft) -le (Get-WrittenTime $Meta)
  foreach ($k in $DraftKeys) { if ($Draft.Contains($k) -and -not ($keep -and $Meta.Contains($k))) { $Meta[$k] = $Draft[$k] } }
}
