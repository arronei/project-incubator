# Compiles only the C++ files the patches change, before the full build, so a compile error shows up in minutes
# instead of after an hour. Run in Chromium's src folder with the patches applied. Builds each changed .cc file's
# object with ninja's `file.cc^` syntax (which also regenerates any json5/IDL-generated code it depends on), keeps
# going past errors, and prints them. After stack-tree.py, each error comes with the patch that wrote its line.
# Exit code: 0 when everything compiles, 1 with compile errors, 2 when it failed without one (the output's end is
# printed, and only the full build can tell more).
# -Patches  the stack's patch files, to name the patches that change a file when the error is in Chromium's own line.
param([string]$Base = 'main', [string]$OutDir = 'out\Default', [string[]]$Patches = @())
$files = @(git diff --name-only --no-renames --diff-filter=AM $Base -- '*.cc' | Where-Object { $_ -notmatch '_(unit)?test\.cc$' })
$files += @(git diff --name-only --no-renames --diff-filter=AM -- '*.cc')   # uncommitted fixes too
$files = @($files | Sort-Object -Unique)
if (-not $files) { 'No changed C++ files.'; exit 0 }
"Compiling $($files.Count) changed files"
# On Windows autoninja is a .bat file, and cmd.exe takes at most 8191 characters: the whole stack's files need several runs.
$groups = [Collections.Generic.List[object]]::new(); $length = 0
foreach ($f in $files) {
  $target = "../../$f^"
  if (-not $groups.Count -or $length + $target.Length + 1 -gt 6000) { $groups.Add([Collections.Generic.List[string]]::new()); $length = 0 }
  $groups[-1].Add($target); $length += $target.Length + 1
}
$log = ''; $failed = $false; $tail = ''
foreach ($g in $groups) {
  $out = autoninja -C $OutDir -k 0 @g 2>&1 | Out-String -Width 4096
  if ($LASTEXITCODE) { $failed = $true; $log += $out; if ($out -notmatch 'error:') { $tail = $out } }
}
if (-not $failed) { 'All changed files compile.'; exit 0 }
$errors = @($log -split "`r?`n" | Where-Object { $_ -match 'error:' } | ForEach-Object { $_ -replace '^.*?\.\.[\\/]\.\.[\\/]' } | Sort-Object -Unique)
# stack-tree.py knows only its own last stack: not a patch that was applied by hand since.
$stacked = "$(git rev-parse -q --verify refs/incubator/next)" -eq "$(git rev-parse HEAD)"
$named = [ordered]@{}; $places = @{}; $found = $false
foreach ($e in $errors) {
  $e
  # clang writes file:12:3: error, clang-cl file(12,3): error.
  if ($e -notmatch '^([^\s:(]+)[:(](\d+)[:,]\d+\)?: (?:fatal )?error:') { continue }
  $found = $true; $file = $Matches[1] -replace '\\', '/'; $place = "${file}:$($Matches[2])"
  if (-not $places.Contains($place)) {
    $who = @(if ($stacked) { python3 "$PSScriptRoot/../tools/stack-tree.py" who $place 2>$null | Where-Object { $_ } })
    $places[$place] = if ($who) { "  patch: $($who -join ', ')"; $who | ForEach-Object { $named[$_] = $true } } else {
      $change = @($Patches | Where-Object { $_ } | Where-Object { Select-String -LiteralPath $_ -SimpleMatch "+++ b/$file" -Quiet } | ForEach-Object { Split-Path $_ -LeafBase })
      "  $(if ($stacked) { "not a patch's own line" } else { 'patch unknown' })$(if ($change) { "; patches that change this file: $($change -join ', ')" })"
    }
  }
  $places[$place]
}
if ($tail) { 'Failed without a compile error:'; $tail.TrimEnd() -split "`r?`n" | Select-Object -Last 20 }
if (-not $found) { exit 2 }
# The status page reads this line.
"build failed in: $(@($places.Keys | ForEach-Object { $_ -replace ':\d+$' } | Sort-Object -Unique) -join ', ') -> $($named.Keys -join ', ')"
exit 1
