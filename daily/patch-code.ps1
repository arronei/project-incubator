# Get-PatchCode: a patch file's changes without its commit message and its copies of the proposal's tests, to tell
# whether two versions of a patch differ in code.
function Get-PatchCode([string]$text) {
  $blocks = [regex]::Split($text.Replace("`r`n", "`n"), '(?m)^(?=diff --git )') | Select-Object -Skip 1
  (($blocks | Where-Object { $_ -notmatch '^diff --git a/third_party/blink/web_tests/wpt_internal/' }) -join '') -replace '(?ms)^-- \n[^\n]*\n*\z' -replace '\s+\z'
}
