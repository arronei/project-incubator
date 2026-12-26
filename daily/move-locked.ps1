# Before a build: moves aside each file in the build folder that a process holds open (such as a test browser that hung
# on exit and that Windows can't end), so the build can write a new one. Windows lets an in-use file be renamed. A copy
# goes back under the old name, with its time kept, so nothing rebuilds for it. Also deletes earlier moved-aside files
# that nothing holds any more. Logs each case.
param([Parameter(Mandatory)][string]$Out, [string]$Log = (Join-Path $Out 'locked-files.log'))
function Write-Note($t) { $line = "$(Get-Date -Format s) $t"; Add-Content $Log $line; Write-Host $line }
# What a browser loads or maps: its code, and its resource, ICU and V8 snapshot files.
foreach ($f in Get-ChildItem "$Out\*" -File -Include *.dll, *.exe, *.pak, *.dat, *.bin) {
  if ($f.IsReadOnly) { continue }   # not writable anyway: not something a build replaces
  try { $s = [IO.File]::Open($f.FullName, 'Open', 'ReadWrite', 'None'); $s.Close(); continue }
  catch [IO.IOException], [UnauthorizedAccessException] { $why = $_.Exception.Message }
  $aside = "$($f.FullName).locked-$(Get-Date -Format yyyyMMddHHmmss)"
  try { Rename-Item $f.FullName $aside -ErrorAction Stop } catch { Write-Note "=== couldn't move aside $($f.Name) ($why): $_"; continue }
  try { Copy-Item $aside $f.FullName -ErrorAction Stop; Write-Note "=== moved aside a locked file: $($f.Name) -> $(Split-Path -Leaf $aside)" }
  catch { Write-Note "=== moved aside $($f.Name), but couldn't copy it back (the build makes a new one): $_" }
}
$gone = 0; $held = 0
foreach ($f in Get-ChildItem $Out -File -Filter *.locked-*) { try { Remove-Item $f.FullName -ErrorAction Stop; $gone++ } catch { $held++ } }
if ($gone) { Write-Note "=== deleted $gone moved-aside files that nothing holds any more" }
if ($held) { Write-Note "=== $held moved-aside files are still held or can't be deleted" }
