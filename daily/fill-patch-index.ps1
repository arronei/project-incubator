# Adds each published patch to its proposal's row in the proposal repo's index pages, from every
# <proposal>/patch/patch.json in the repo. fill-readme.ps1 runs it, so a patch shows up as soon as it is published.
# An index page is any README.md with a table whose header starts "| Proposal | What it adds |" and whose last column
# before Patch is Details: the front page, and umbrella pages such as system-media-queries/README.md.
# Those tables get a Patch column (added if missing) that reads Info (the patch's page) · Diff (the side-by-side diff on
# the repo's GitHub Pages site) · Demo (the native-only demo, when <proposal>/demo/index.html exists) · Results (its test results page) · Download, empty for a proposal without a patch, and the "What it adds" cell ends with
# when the patch was last verified. Running it again replaces what it wrote before, so it is safe to run every day.
param([string]$Repo, [string]$Family)
$site = "https://arronei.github.io/$Family-Additions"
$dot = [char]0xB7
$root = (Resolve-Path $Repo).Path

# What earlier runs wrote, so it can be replaced: the patch cell, the verified note, and the links older runs put in
# the Details cell.
$cell = "\[Info\]\([^)]*\) $dot \[Diff\]\([^)]*\)(?: $dot \[Demo\]\([^)]*\))?(?:(?: $dot |<br>)\[Results\]\([^)]*\))? $dot <a href=""[^""]*"" download>Download</a>"
$oldLinks = " $dot \[Patch\]\([^)]*/patch/\) $dot \[View diff\]\([^)]*\) $dot <a href=""[^""]*"" download>Download patch</a>"
$oldVerified = '(?: |<br><br>)Chromium patch (?:last verified|written) [^|]*?\.(?= \|)'

# Every published patch, by proposal path (nested ones too, such as system-media-queries/network).
$patches = @{}
Get-ChildItem $root -Filter patch.json -Recurse -Depth 3 | Where-Object { $_.Directory.Name -eq 'patch' } | ForEach-Object {
  $dir = $_.Directory.Parent
  $file = "$($dir.Name).patch"
  if (Test-Path (Join-Path $_.DirectoryName $file)) {
    $patches[[IO.Path]::GetRelativePath($root, $dir.FullName).Replace('\', '/')] = @{ file = $file; results = Test-Path (Join-Path $_.DirectoryName 'RESULTS.md'); meta = Get-Content $_.FullName -Raw | ConvertFrom-Json }
  }
}
$listed = @{}

Get-ChildItem $root -Filter README.md -Recurse -Depth 2 | ForEach-Object {
  $readme = $_.FullName
  $base = [IO.Path]::GetRelativePath($root, $_.DirectoryName).Replace('\', '/')
  $prefix = if ($base -eq '.') { '' } else { "$base/" }
  $lines = [IO.File]::ReadAllText($readme).Replace("`r`n", "`n").Split("`n")
  $inTable = $false
  $columns = 0
  $changed = $false
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    if ($line.StartsWith('| Proposal | What it adds |') -and $line -match '\| Details \|( Patch \|)?$') {
      if (-not $Matches[1]) {
        $lines[$i] = $line + ' Patch |'
        if ($lines[$i + 1] -match '^(\| --- )+\|$') { $lines[$i + 1] += ' --- |' }
      }
      # Cells between What it adds and Details, such as "Main protections".
      $columns = ($lines[$i] -split ' \| ').Count - 4
      $changed = $inTable = $true
      $i++
      continue
    }
    if (-not $line.StartsWith('|')) { $inTable = $false }
    if (-not $inTable -or -not $line.StartsWith('| [')) { continue }
    $row = $line.TrimEnd() -replace $oldLinks, '' -replace $oldVerified, ''
    $m = [regex]::Match($row, "^(.*\S) \|(?: $cell)? *\|$")
    $body = if ($m.Success) { $m.Groups[1].Value } else { $row.Substring(0, $row.Length - 1).TrimEnd() }
    # Split from the right, since the What it adds text can hold a |: Details, then any middle cells.
    $cut = $body.LastIndexOf(' | ')
    $details = $body.Substring($cut + 3)
    $what = $body.Substring(0, $cut)
    $middle = @()
    for ($c = 0; $c -lt $columns; $c++) { $cut = $what.LastIndexOf(' | '); $middle = @($what.Substring($cut + 3)) + $middle; $what = $what.Substring(0, $cut) }
    $patchCell = ''
    $link = [regex]::Match($body, '^\| \[[^\]]*\]\(([^)]*)/\) \|')
    $proposal = if ($link.Success) { "$prefix$($link.Groups[1].Value)" }
    $p = if ($proposal) { $patches[$proposal] }
    if ($p) {
      $listed[$proposal] = $true
      $here = $link.Groups[1].Value
      if (-not $p.meta.verified -and $p.meta.written) {
        # Published as soon as it was written: say so until it has been built and tested.
        $what += "<br><br>Chromium patch written $(([datetime]$p.meta.written).ToString('yyyy-MM-dd')), not built or tested yet."
      }
      if ($p.meta.verified) {
        $tests = if ($p.meta.tests) { ": $($p.meta.tests.passed) of $($p.meta.tests.total) tests pass" } else { '' }
        # On a line of its own, so it stands apart from the description. The Chromium commit the patch was built on:
        # patches can sit on different commits when a day's run takes long.
        $rev = $p.meta.chromium_revision
        $on = if ($rev) { " on Chromium [``$($rev.Substring(0, 10))``](https://chromium.googlesource.com/chromium/src/+/$rev)" } else { '' }
        $what += "<br><br>Chromium patch last verified $(([datetime]$p.meta.verified).ToString('yyyy-MM-dd'))$on$tests."
      }
      # Two lines: Info · Diff · Demo (the native-only demo, when the proposal has one), then Results · Download.
      $demo = if (Test-Path (Join-Path $root "$proposal/demo/index.html")) { " $dot [Demo]($here/demo/)" } else { '' }
      $results = if ($p.results) { "<br>[Results]($here/patch/RESULTS.md)" } else { '' }
      $patchCell = "[Info]($here/patch/) $dot [Diff]($site/diff/?patch=$proposal)$demo$results $dot <a href=""$here/patch/$($p.file)"" download>Download</a>"
    }
    $lines[$i] = (@($what) + $middle + @($details, $patchCell) -join ' | ') + ' |'
  }
  if ($changed) { [IO.File]::WriteAllText($readme, ($lines -join "`n"), [Text.UTF8Encoding]::new($false)) }
}
# A repo whose index uses the newer "| Proposal | What it adds | Try it | Patch |" layout (HTML-Additions since 604b09b)
# keeps its own Patch links; this script leaves those tables alone, so it doesn't warn there.
foreach ($proposal in $(if ($listed.Count) { $patches.Keys })) {
  if (-not $listed[$proposal]) { Write-Warning "No index page has a table row for $proposal; its patch links weren't added" }
}
