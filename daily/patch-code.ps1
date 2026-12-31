# Get-PatchCode: a patch file's changes without its commit message and its copies of the proposal's tests, to tell
# whether two versions of a patch differ in code. The project's new name isn't a difference (Get-OldName in flaky.ps1).
function Get-PatchCode([string]$text) {
  # The index lines hash whole files, comments and other patches' lines included.
  $text = $text.Replace("`r`n", "`n") -replace '(?m)^index [0-9a-f]+\.\.[0-9a-f]+[^\n]*\n'
  $blocks = [regex]::Split($text, '(?m)^(?=diff --git )') | Select-Object -Skip 1
  (Get-OldName (($blocks | Where-Object { $_ -notmatch '^diff --git a/third_party/blink/web_tests/wpt_internal/' }) -join '')) -replace '(?ms)^-- \n[^\n]*\n*\z' -replace '\s+\z'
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
# The regression tests that fast-pass.ps1 runs for a patch in a build: main's, the draft's as it would merge it, and those beside
# the next-build version when that's a new one. $Main and $File are patch files; $Draft is a next-build patch's, if there is one.
# Needs flaky.ps1 too.
function Get-StackedRegressions([string]$Main, [string]$File, [string]$Draft) {
  function Facts($path) { if ($path -and (Test-Path $path)) { Get-Content $path -Raw | ConvertFrom-Json -AsHashtable } }
  $same = $Main -and (Get-PatchVersion $Main) -eq (Get-PatchVersion $File)
  $meta = $(if ($Main) { Facts "$(Split-Path $Main)/patch.json" }) ?? [ordered]@{}
  $tests = @($meta.regression_tests)
  if ($new = Facts $Draft) { Merge-Draft $meta $new $same; $tests += $meta.regression_tests }
  if (-not $same) { $tests += (Facts "$(Split-Path $File)/patch.json").regression_tests }
  @($tests | Where-Object { $_ } | Select-Object -Unique)
}
# The patches that the built version needs: what its draft or its own patch.json says, or else main's.
function Get-StackedDependencies([string]$Main, [string]$File, [string]$Draft) {
  foreach ($path in $Draft, "$(Split-Path $File)/patch.json", $(if ($Main) { "$(Split-Path $Main)/patch.json" })) {
    if (-not $path -or -not (Test-Path $path)) { continue }
    $facts = Get-Content $path -Raw | ConvertFrom-Json -AsHashtable
    if ($facts.Contains('depends_on')) { return @($facts.depends_on | Where-Object { $_ }) }
  }
}
function Merge-Draft($Meta, $Draft, [bool]$SamePatch) {
  $keep = $SamePatch -and (Get-WrittenTime $Draft) -le (Get-WrittenTime $Meta)
  foreach ($k in $DraftKeys) { if ($Draft.Contains($k) -and -not ($keep -and $Meta.Contains($k))) { $Meta[$k] = $Draft[$k] } }
}
# The draft patch.json of a next-build patch: a file kept on this computer, if there is one. In a nightly run it's the branch's
# own, beside the patch, unless this computer's was written later: nobody looks at the kept files then.
function Get-DraftFile([string]$Kept, [string]$Patch) {
  $have = Test-Path $Kept
  if (-not $env:INCUBATOR_NIGHTLY) { if ($have) { $Kept }; return }
  $branch = "$(Split-Path $Patch)/patch.json"
  if (-not (Test-Path $branch)) { if ($have) { $Kept }; return }
  $time = { Get-WrittenTime (Get-Content $args[0] -Raw | ConvertFrom-Json -AsHashtable) }
  if ($have -and (& $time $Kept) -gt (& $time $branch)) { $Kept } else { $branch }
}
