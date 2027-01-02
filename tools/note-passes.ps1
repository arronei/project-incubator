# Once, for the night of January 1, 2027, and not for main. Checks that passed in that run but aren't on the patches' pages, because another
# system's results there are newer: notes them (save-results.ps1 -Compare), also where such a pass settles an older failure on this system.
# It reads <root>/.tmp/fast-run3/b*/<name>.json and changes the clones in <root>/pub. Without -Push, nothing is committed.
# -Since: when the run began. A check that failed on this system since then, also in the first try of a batch, is left alone.
param([Parameter(Mandatory)][datetime]$Since, [string]$Root = ($env:INCUBATOR_ROOT ?? 'D:\src'), [switch]$Push)
$ErrorActionPreference = 'Stop'; $inc = Split-Path $PSScriptRoot; $Since = $Since.ToUniversalTime()
foreach ($f in 'flaky', 'received', 'chromium-date') { . "$inc/daily/$f.ps1" }
$here = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }
$repos = 'HTML-Additions', 'CSS-Additions', 'JavaScript-Additions' | ForEach-Object { Join-Path $Root "pub/$_" }
foreach ($r in $repos) {
  if (git -C $r status --porcelain --untracked-files=no) { throw "$r has changes that aren't committed" }
  git -C $r pull -q --rebase; if ($LASTEXITCODE) { throw "couldn't pull in $r" }
}
$state = Get-Content "$Root/.tmp/run-state.json" -Raw | ConvertFrom-Json -AsHashtable
$versions = Get-Content $state.versions -Raw | ConvertFrom-Json -AsHashtable; $done = [ordered]@{}
foreach ($file in Get-ChildItem "$Root/.tmp/fast-run3/b*/*.json" | Where-Object { $_.LastWriteTimeUtc -ge $Since -and $versions[$_.BaseName] }) {
  $name = $file.BaseName; $repo = $repos | Where-Object { Test-Path "$_/$name/patch/results.json" } | Select-Object -First 1; if (-not $repo) { continue }
  $dir = "$repo/$name/patch"; $page = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable; $mine = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
  $gates = [ordered]@{}
  foreach ($k in 'works', 'memory', 'regressions') {
    $g = $mine.$k; $there = $page.gates.$k
    if (-not $g.ok -or $g.patch_version -ne $versions[$name].built -or $there.patch_version -ne $g.patch_version) { continue }
    $ran = @($(if ($there.platform -eq $here) { $there }), $there.passed_on.$here, $there.failed_on.$here; $a = $page.attempt.gates.$k; if ($a.platform -eq $here) { $a }) | Where-Object { $_ -and (Get-Time $_.ran) -ge $Since }
    if (-not $ran) { $gates[$k] = $g }
  }
  if (-not $gates.Count) { continue }
  $was = ($page.gates.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value.ok)" }) -join ', '
  & "$inc/daily/save-results.ps1" -PatchDir $dir -Gates $gates -Revision $state.revision -Ran $file.LastWriteTimeUtc.ToString('o') -Compare
  & "$inc/daily/fill-readme.ps1" -PatchDir $dir -Proposal $name -Family ((Split-Path $repo -Leaf) -replace '-Additions$') | Out-Null
  $now = ((Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable).gates.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value.ok)" }) -join ', '
  "${name}: $($gates.Keys -join ', ')$(if ($now -ne $was) { "   CHANGED from $was to $now" })"; $done["$repo|$name"] = 1
}
"$($done.Count) patches"
if ($Push) {
  foreach ($r in $repos) {
    $names = @($done.Keys | Where-Object { $_.StartsWith("$r|") } | ForEach-Object { $_.Split('|')[1] }); if (-not $names) { continue }
    git -C $r add README.md @($names | ForEach-Object { "$_/patch" }); git -C $r commit -q -m 'Checks that also passed on Windows'
    git -C $r pull -q --rebase; if ($LASTEXITCODE) { git -C $r rebase --abort; throw "pull conflict in $r" }; git -C $r push -q; if ($LASTEXITCODE) { throw "couldn't push $r" }
  }
}
