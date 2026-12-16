# Adds each published patch to its proposal's row in the proposal repo's front page (README.md), from every
# <proposal>/patch/patch.json in the repo. fill-readme.ps1 runs it, so a patch shows up as soon as it is published.
# In the row, the "Read and try" cell gets Patch (its notes), View diff (the side-by-side diff on the repo's GitHub
# Pages site) and Download patch links, and the "What it adds" cell ends with when the patch was last verified.
# Running it again replaces what it wrote before, so it is safe to run every day.
param([string]$Repo, [string]$Family)
$site = "https://arronei.github.io/$Family-Additions"
$dot = [char]0xB7
$root = (Resolve-Path $Repo).Path
$readme = Join-Path $root 'README.md'
$lines = [IO.File]::ReadAllText($readme).Replace("`r`n", "`n").Split("`n")

# What earlier runs wrote, so it can be replaced.
$oldLinks = " $dot \[Patch\]\([^)]*/patch/\) $dot \[View diff\]\([^)]*\) $dot <a href=""[^""]*"" download>Download patch</a>"
$oldVerified = ' Chromium patch last verified [^|]*?\.( \|)'
for ($i = 0; $i -lt $lines.Count; $i++) {
  if ($lines[$i].StartsWith('| [')) { $lines[$i] = $lines[$i] -replace $oldLinks, '' -replace $oldVerified, '$1' }
}

Get-ChildItem $root -Filter patch.json -Recurse -Depth 3 | Where-Object { $_.Directory.Name -eq 'patch' } | ForEach-Object {
  $proposalDir = $_.Directory.Parent
  # A proposal can be nested, such as system-media-queries/<name>; the diff viewer takes the same path.
  $proposal = [IO.Path]::GetRelativePath($root, $proposalDir.FullName).Replace('\', '/')
  $file = "$($proposalDir.Name).patch"
  if (-not (Test-Path (Join-Path $_.DirectoryName $file))) { return }
  $meta = Get-Content $_.FullName -Raw | ConvertFrom-Json
  $i = [array]::FindIndex($lines, [Predicate[string]] { param($l) $l.StartsWith('| [') -and $l.Contains("]($proposal/) |") })
  if ($i -lt 0) { Write-Warning "$readme has no table row for $proposal; its patch links weren't added"; return }
  # The row is | Proposal | What it adds | Read and try |. Split at the last cell, since the text can hold a |.
  $row = $lines[$i].TrimEnd()
  $cut = $row.Substring(0, $row.Length - 1).TrimEnd().LastIndexOf(' | ')
  $what = $row.Substring(0, $cut)
  $read = $row.Substring($cut + 3).TrimEnd('|', ' ')
  if ($meta.verified) {
    $tests = if ($meta.tests) { ": $($meta.tests.passed) of $($meta.tests.total) tests pass" } else { '' }
    $what += " Chromium patch last verified $(([datetime]$meta.verified).ToString('yyyy-MM-dd'))$tests."
  }
  $read += " $dot [Patch]($proposal/patch/) $dot [View diff]($site/diff/?patch=$proposal) $dot <a href=""$proposal/patch/$file"" download>Download patch</a>"
  $lines[$i] = "$what | $read |"
}
[IO.File]::WriteAllText($readme, ($lines -join "`n"), [Text.UTF8Encoding]::new($false))
