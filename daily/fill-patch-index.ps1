# Adds each published patch to its proposal's row in the proposal repo's front page (README.md), from every
# <proposal>/patch/patch.json in the repo. fill-readme.ps1 runs it, so a patch shows up as soon as it is published.
# The proposals tables get a Patch column (added if missing) that reads Info (the patch's page) · Diff (the side-by-side
# diff on the repo's GitHub Pages site) · Download, empty for a proposal without a patch, and the "What it adds" cell
# ends with when the patch was last verified. Running it again replaces what it wrote before, so it is safe to run daily.
param([string]$Repo, [string]$Family)
$site = "https://arronei.github.io/$Family-Additions"
$dot = [char]0xB7
$root = (Resolve-Path $Repo).Path
$readme = Join-Path $root 'README.md'
$lines = [IO.File]::ReadAllText($readme).Replace("`r`n", "`n").Split("`n")

# What earlier runs wrote, so it can be replaced: the patch cell, the verified note, and the links older runs put in
# the "Read and try" cell.
$cell = "\[Info\]\([^)]*\) $dot \[Diff\]\([^)]*\) $dot <a href=""[^""]*"" download>Download</a>"
$oldLinks = " $dot \[Patch\]\([^)]*/patch/\) $dot \[View diff\]\([^)]*\) $dot <a href=""[^""]*"" download>Download patch</a>"
$oldVerified = ' Chromium patch last verified [^|]*?\.( \|)'

# Each proposal table row as $rows[proposal] = @{ i = line; what; read }, with the Patch cell taken off.
$rows = @{}
$inTable = $false
for ($i = 0; $i -lt $lines.Count; $i++) {
  $line = $lines[$i]
  if ($line.StartsWith('| Proposal | What it adds |')) {
    $inTable = $true
    if (-not $line.Contains('| Patch |')) { $lines[$i] = $line.TrimEnd() + ' Patch |' }
    if ($lines[$i + 1] -match '^\| --- \| --- \| --- \|$') { $lines[$i + 1] += ' --- |' }
    $i++
    continue
  }
  if (-not $inTable -or -not $line.StartsWith('| [')) { $inTable = $inTable -and $line.StartsWith('|'); continue }
  $row = $line.TrimEnd() -replace $oldLinks, '' -replace $oldVerified, '$1'
  $m = [regex]::Match($row, "^(.*\S) \|(?: $cell)? *\|$")
  $body = if ($m.Success) { $m.Groups[1].Value } else { $row.Substring(0, $row.Length - 1).TrimEnd() }
  # The body is | Proposal | What it adds | Read and try. Split at the last cell, since the text can hold a |.
  $cut = $body.LastIndexOf(' | ')
  $link = [regex]::Match($body, '^\| \[[^\]]*\]\(([^)]*)/\) \|')
  $key = if ($link.Success) { $link.Groups[1].Value } else { "row$i" }
  $rows[$key] = @{ i = $i; what = $body.Substring(0, $cut); read = $body.Substring($cut + 3); patch = '' }
}

Get-ChildItem $root -Filter patch.json -Recurse -Depth 3 | Where-Object { $_.Directory.Name -eq 'patch' } | ForEach-Object {
  $proposalDir = $_.Directory.Parent
  # A proposal can be nested, such as system-media-queries/<name>; the diff viewer takes the same path.
  $proposal = [IO.Path]::GetRelativePath($root, $proposalDir.FullName).Replace('\', '/')
  $file = "$($proposalDir.Name).patch"
  if (-not (Test-Path (Join-Path $_.DirectoryName $file))) { return }
  $r = $rows[$proposal]
  if (-not $r) { Write-Warning "$readme has no table row for $proposal; its patch links weren't added"; return }
  $meta = Get-Content $_.FullName -Raw | ConvertFrom-Json
  if ($meta.verified) {
    $tests = if ($meta.tests) { ": $($meta.tests.passed) of $($meta.tests.total) tests pass" } else { '' }
    $r.what += " Chromium patch last verified $(([datetime]$meta.verified).ToString('yyyy-MM-dd'))$tests."
  }
  $r.patch = "[Info]($proposal/patch/) $dot [Diff]($site/diff/?patch=$proposal) $dot <a href=""$proposal/patch/$file"" download>Download</a>"
}
foreach ($r in $rows.Values) { $lines[$r.i] = "$($r.what) | $($r.read) | $($r.patch) |" }
[IO.File]::WriteAllText($readme, ($lines -join "`n"), [Text.UTF8Encoding]::new($false))
