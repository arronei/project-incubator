# Rewrites the list of patches on a proposal repo's front page (its README.md), between the
# <!-- patch-index:start --> and <!-- patch-index:end --> markers, from every <proposal>/patch/patch.json in the repo.
# fill-readme.ps1 runs it, so a patch is listed as soon as it is published. Each row links the patch's notes, its
# side-by-side diff on the repo's GitHub Pages site, and the .patch file to download.
param([string]$Repo, [string]$Family)
$site = "https://arronei.github.io/$Family-Additions"
$dot = [char]0xB7
$root = (Resolve-Path $Repo).Path
$rows = @(Get-ChildItem $root -Filter patch.json -Recurse -Depth 3 | Where-Object { $_.Directory.Name -eq 'patch' } | ForEach-Object {
  $proposalDir = $_.Directory.Parent
  # A proposal can be nested, such as system-media-queries/<name>; the diff viewer takes the same path.
  $proposal = [IO.Path]::GetRelativePath($root, $proposalDir.FullName).Replace('\', '/')
  $file = "$($proposalDir.Name).patch"
  if (-not (Test-Path (Join-Path $_.DirectoryName $file))) { return }
  $meta = Get-Content $_.FullName -Raw | ConvertFrom-Json
  $title = (Get-Content (Join-Path $proposalDir.FullName 'README.md') -TotalCount 1) -replace '^#\s*'
  $verified = if ($meta.verified) { ([datetime]$meta.verified).ToString('yyyy-MM-dd') } else { 'not yet' }
  $tests = if ($meta.tests) { ", $($meta.tests.passed) of $($meta.tests.total) tests pass" } else { '' }
  [pscustomobject]@{ key = $proposal; row = "| [$title]($proposal/patch/) | [View diff]($site/diff/?patch=$proposal) $dot <a href=""$proposal/patch/$file"" download>Download</a> | $verified$tests |" }
} | Sort-Object key | ForEach-Object row)
$table = if ($rows) { "| Proposal | Patch | Last verified |`n| --- | --- | --- |`n" + ($rows -join "`n") } else { 'No patches yet.' }

$readme = Join-Path $root 'README.md'
$text = [IO.File]::ReadAllText($readme)
$pattern = '(?s)(<!-- patch-index:start -->).*?(<!-- patch-index:end -->)'
if ($text -notmatch $pattern) { Write-Warning "$readme has no patch-index markers; its patch list wasn't updated"; return }
# Blank lines around the table: without them kramdown (GitHub Pages) treats it as part of the comment's paragraph.
$text = [regex]::Replace($text, $pattern, { param($m) "$($m.Groups[1].Value)`n`n$table`n`n$($m.Groups[2].Value)" })
[IO.File]::WriteAllText($readme, $text.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
