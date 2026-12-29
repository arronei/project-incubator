# Tests daily/quick-compile.ps1, and what run-full3.ps1 does with its answer, on a toy repo with a stand-in for autoninja.
# Needs git and python3 on Linux or macOS; no Chromium and no network.
$ErrorActionPreference = 'Stop'
$inc = Split-Path $PSScriptRoot
$d = Join-Path ([IO.Path]::GetTempPath()) "test-quick-$([guid]::NewGuid())"; New-Item -ItemType Directory "$d/bin", "$d/c/core/a_folder_with_a_long_name" | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }

# The stand-in: notes each run's length and files, and reports a line with BAD the way clang-cl does, FATAL the way clang does.
[IO.File]::WriteAllText("$d/bin/autoninja", @'
#!/usr/bin/env python3
import os, sys
d = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
files = [a[6:-1] for a in sys.argv[1:] if a.startswith('../../') and a.endswith('^')]
open(d + '/runs.txt', 'a').write(f"{len(' '.join(sys.argv[1:]))} {len(files)}\n")
open(d + '/files.txt', 'a').write(''.join(f + '\n' for f in files))
bad = False
if os.path.exists(d + '/broken'): print('siso: the build files are broken'); bad = True
for f in files:
    for n, line in enumerate(open(f), 1):
        if 'BAD' in line: print(f'../../{f}({n},3): error: bad code in {f}'); bad = True
        if 'FATAL' in line: print(f'../../{f}:{n}:3: fatal error: {f} not found'); bad = True
print('done')
sys.exit(bad)
'@.Replace("`r", '')); chmod +x "$d/bin/autoninja"
$env:PATH = "$d/bin:$env:PATH"

$c = "$d/c"; $names = 'third_party/blink/renderer/platform/runtime_enabled_features.json5'
New-Item -ItemType Directory "$c/$(Split-Path $names)" -Force | Out-Null
git init -q $c; Set-Content "$c/$names" "{`n  name: `"HTMLAdditions`",`n},"
Set-Content "$c/core/style.cc" 'int size;', 'int more;', 'int end;'; Set-Content "$c/core/other.cc" base
git -C $c add -A; git -C $c commit -q -m base; $base = git -C $c rev-parse HEAD
# A patch: a script block changes the files.
function Patch($n, [scriptblock]$change) {
  git -C $c checkout -q --detach $base; Push-Location $c; & $change; Pop-Location
  git -C $c add -A; git -C $c commit -q -m $n; git -C $c format-patch -1 -q --output="$d/$n.patch" HEAD; git -C $c checkout -q --detach $base
  "$d/$n.patch"
}
function Stack([string[]]$files) {
  Push-Location $c
  try { python3 "$inc/tools/stack-tree.py" make --base $base @files *> $null; if ($LASTEXITCODE) { throw 'toy patches do not stack' }; python3 "$inc/tools/stack-tree.py" switch *> $null } finally { Pop-Location }
}
function Quick([string[]]$files) {
  Remove-Item "$d/runs.txt", "$d/files.txt" -ErrorAction SilentlyContinue
  Push-Location $c; try { $script:out = (& "$inc/daily/quick-compile.ps1" -Base $base -Patches $files) -join "`n"; $script:rc = $LASTEXITCODE } finally { Pop-Location }
}
try {
  # Enough files that one command line would be too long for cmd.exe, as with the real stack.
  $many = Patch many { 1..200 | ForEach-Object { Set-Content "core/a_folder_with_a_long_name/a_source_file_with_a_long_name_$_.cc" 'int x;' }; Set-Content core/many_unittest.cc BAD; Set-Content core/many.h BAD }
  $style = Patch style { Set-Content core/style.cc 'int size;', 'int more;', 'int end;', 'int style;' }
  Stack $many, $style; Quick $many, $style
  Check 'everything compiles' "$rc $($out -split "`n" | Select-Object -Last 1)" '0 All changed files compile.'
  Check 'every changed .cc file once, and no unit test' "$(@(Get-Content "$d/files.txt").Count) $(@(Get-Content "$d/files.txt" | Sort-Object -Unique).Count) $(@(Get-Content "$d/files.txt") -match 'unittest')" '201 201 '
  $runs = @(Get-Content "$d/runs.txt" | ForEach-Object { [int]($_ -split ' ')[0] })
  Check 'no command line too long for cmd.exe' "$($runs.Count -gt 1) $(($runs | Measure-Object -Maximum).Maximum -lt 7000)" 'True True'

  # Errors in the first run's files and in a later run's, in both compilers' formats.
  $one = Patch one { Set-Content core/a.cc 'int a;', 'BAD' }
  $two = Patch two { Set-Content core/z.cc 'FATAL' }
  Stack $many, $one, $two, $style; Quick $many, $one, $two, $style
  Check 'all errors are listed, each with its patch' $out @'
Compiling 203 changed files
core/a.cc(2,3): error: bad code in core/a.cc
  patch: one
core/z.cc:1:3: fatal error: core/z.cc not found
  patch: two
build failed in: core/a.cc, core/z.cc -> one, two
'@.Replace("`r", '')
  Check 'exit code with errors' $rc 1

  # A size check like computed_style.cc's: the error is in Chromium's own line.
  git -C $c checkout -q --detach $base; Set-Content "$c/core/style.cc" 'int size; // BAD', 'int more;', 'int end;'; git -C $c commit -qam 'a check that fails'; $base = git -C $c rev-parse HEAD
  $style = Patch style { Set-Content core/style.cc 'int size; // BAD', 'int more;', 'int end;', 'int style;' }
  Stack $one, $style; Quick $one, $style
  Check 'an error in Chromium''s own line names the patches that change the file' ($out -split "`n" | Select-Object -Skip 3) "core/style.cc(1,3): error: bad code in core/style.cc   not a patch's own line; patches that change this file: style build failed in: core/a.cc, core/style.cc -> one"

  git -C $c checkout -q --detach $base; git -C $c apply $one; git -C $c add -A; git -C $c commit -q -m 'by hand'; Quick
  Check 'a patch applied by hand isn''t taken for one of the last stack''s' "$rc $($out -match 'patch unknown') $($out -match 'patch: ')" '1 True False'

  Stack $two; New-Item "$d/broken" | Out-Null; git -C $c checkout -q --detach $base; Quick
  Check 'nothing changed, nothing to do' "$rc $out" '0 No changed C++ files.'
  $fine = Patch fine { Set-Content core/fine.cc 'int x;' }
  Stack $fine; Quick $fine
  Check 'a failure without a compile error shows the output' "$rc $($out -match "Failed without a compile error:\n.*the build files are broken")" '2 True'
  Remove-Item "$d/broken"

  # run-full3.ps1 has fixed Windows folders, so its step runs here on its own.
  $text = [IO.File]::ReadAllText("$inc/daily/run-full3.ps1").Replace("`r", '')
  $at = 'switch', 'gclient sync -D', 'quick-compile.ps1"', 'autoninja -C out/Default' | ForEach-Object { $text.IndexOf($_, $text.IndexOf('stack-tree.py" switch')) }
  Check 'run-full3.ps1: after stacking and syncing, before the full build' "$(@($at | Where-Object { $_ -lt 0 }).Count) $(($at -join ',') -eq (($at | Sort-Object) -join ','))" '0 True'
  $step = [regex]::Match($text, '(?ms)^    & "\$inc/daily/quick-compile\.ps1".*?(?=^    & "\$inc/daily/move-locked)').Value
  function Step([string[]]$files) {
    $health = [Collections.Generic.List[string]]::new()
    function Set-Health { $health.Add($args -join ': ') }
    $rev = $base; $short = 'abc'; $list = @($files | ForEach-Object { [pscustomobject]@{ file = $_ } })
    Push-Location $c
    try { $said = . ([scriptblock]::Create($step)); $end = 'goes on' } catch { $end = "$_" } finally { Pop-Location }
    "$end | $health | $(@($said)[-1])"
  }
  Check 'run-full3.ps1 goes on when all is well' (Step $fine) 'goes on |  | All changed files compile.'
  Stack $one, $two
  Check 'run-full3.ps1 stops with errors' (Step $one, $two) "compile errors in the patches' files (one, two) | failed: Compile errors in the patches' files on Chromium abc (one, two); the full build didn't start | "
  Stack $fine; New-Item "$d/broken" | Out-Null
  Check 'run-full3.ps1 leaves another failure to the full build' (Step $fine) 'goes on |  | The quick compile failed without a compile error. The full build will tell more.'
} finally {
  Remove-Item -Recurse -Force $d
}
if ($script:bad) { "$($script:bad) failed."; exit 1 }
'All passed.'
