# Compiles only the C++ files the patches change, before the full build, so a compile error shows up in minutes
# instead of after an hour. Run in Chromium's src folder with the patches applied. Builds each changed .cc file's
# object with ninja's `file.cc^` syntax (which also regenerates any json5/IDL-generated code it depends on), keeps
# going past errors, and prints them. Exits non-zero if any file fails.
param([string]$Base = 'main', [string]$OutDir = 'out\Default')
$files = @(git diff --name-only --diff-filter=AM $Base -- '*.cc' | Where-Object { $_ -notmatch '_(unit)?test\.cc$' })
$files += @(git diff --name-only --diff-filter=AM -- '*.cc')   # uncommitted fixes too
$files = @($files | Sort-Object -Unique)
if (-not $files) { 'No changed C++ files.'; exit 0 }
"Compiling $($files.Count) changed files"
$log = autoninja -C $OutDir -k 0 @($files | ForEach-Object { "../../$_^" }) 2>&1 | Out-String
$errors = $log -split "`n" | Where-Object { $_ -match 'error:' } | ForEach-Object { $_ -replace '^.*?(third_party|chrome|content)', '$1' } | Sort-Object -Unique
if ($LASTEXITCODE -or $errors) { $errors; exit 1 }
'All changed files compile.'
