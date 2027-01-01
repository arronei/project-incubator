# Which spec change since a patch was made counts for the health page's "Spec changed" mark. A commit that only adds,
# edits or removes open issues doesn't (decided 2026-12-31): a question in a spec asks nothing of the patch. A commit that
# also changes anything else counts. Used by run.ps1. Test: tools/test-spec-changes.ps1.

# A Bikeshed source without its open issues: paragraphs that start with "Issue:", and <p> and <div> with class=issue.
# When it isn't clear where an issue ends, its text stays, so a change there still counts.
function Remove-Issues([string]$Text) {
  $lines = $Text -split "\r?\n"; $kept = [Collections.Generic.List[string]]::new()
  $heading = '^\s*(#{1,6}\s|<h[1-6][\s>])'
  # A line that starts something else, so it ends a paragraph even without an empty line before it.
  $block = '^\s*(</?(address|article|aside|blockquote|dd|details|div|dl|dt|fieldset|figure|figcaption|footer|form|h[1-6]|header|hr|li|main|nav|ol|p|pre|script|section|style|summary|table|tbody|td|tfoot|th|thead|tr|ul|xmp)\b|<!--|<\?|#{1,6}\s|[-*+]\s|\d+[.)]\s|:{1,2}\s|(Note|Issue|Advisement|Assert|Example)\b[^:]{0,40}:|```|~~~)'
  $issueTag = '^\s*<(p|div)\s(?:[^>]*\s)?class\s*=\s*(?:"(?:[^">]*\s)?issue(?:\s[^">]*)?"|''(?:[^''>]*\s)?issue(?:\s[^''>]*)?''|issue(?=[\s>]))[^>]*>'
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $end = -1   # the issue's last line
    # "Issue:" in the middle of a paragraph is only a word there.
    if ($lines[$i] -cmatch '^\s*Issue(\([^)]*\))?:' -and ($i -eq 0 -or $lines[$i - 1] -match '^\s*(</?[a-z][^>]*>)?\s*$')) {
      $end = $i
      while ($end + 1 -lt $lines.Count -and $lines[$end + 1].Trim() -and $lines[$end + 1] -notmatch $block) { $end++ }
    }
    elseif ($lines[$i] -match $issueTag) {
      $tag = $Matches[1]; $depth = 0; $raw = $null
      for ($j = $i; $j -lt $lines.Count; $j++) {
        $line = $lines[$j]
        if (-not $raw -and $j -gt $i -and ($line -match $heading -or ($tag -eq 'p' -and (-not $line.Trim() -or $line -match $block)))) {
          if ($tag -eq 'p' -and $line -notmatch '^\s*</p>') { $end = $j - 1; break }   # a <p> may leave out its end tag
          if ($tag -eq 'div') { break }
        }
        $after = $null
        foreach ($m in [regex]::Matches($line, "(?i)<!--|-->|<(/?)(xmp|script|style|$tag)(?=[\s>])[^>]*>")) {
          # Tags in a code example or a comment aren't tags.
          if ($raw) { if ($m.Value -eq $raw) { $raw = $null }; continue }
          if ($m.Value -eq '<!--') { $raw = '-->'; continue }
          if ($m.Value -eq '-->') { continue }
          if ($m.Groups[2].Value -ne $tag) { if (-not $m.Groups[1].Value) { $raw = "</$($m.Groups[2].Value)>" }; continue }
          $depth += if ($m.Groups[1].Value) { -1 } else { 1 }
          if (-not $depth) { $after = $line.Substring($m.Index + $m.Length); break }
        }
        if ($null -ne $after) { if (-not $after.Trim()) { $end = $j }; break }   # text after the issue on the same line: keep it all
      }
      if ($j -eq $lines.Count -and $tag -eq 'p' -and -not $raw) { $end = $j - 1 }   # the text ends in the paragraph
    }
    if ($end -ge $i) { $kept.Add(''); $i = $end } else { $kept.Add($lines[$i]) }
  }
  (($kept -join "`n") -replace '\n\s*\n', "`n`n").Trim()
}

# Whether a commit changed nothing in the proposal's spec but its open issues. index.html is made from index.bs, so it
# doesn't count beside it. Any other file does, and so does a merge or a first commit.
function Test-OnlyIssues([string]$Repo, [string]$Commit, [string]$Proposal) {
  if (@((git -C $Repo log -1 --format=%P $Commit) -split ' ' | Where-Object { $_ }).Count -ne 1) { return $false }
  $files = @(git -C $Repo diff-tree -r --no-commit-id --name-status --no-renames $Commit -- "$Proposal/spec")
  if ("M`t$Proposal/spec/index.bs" -cnotin $files) { return $false }
  if (@($files | Where-Object { $_ -cnotin "M`t$Proposal/spec/index.bs", "M`t$Proposal/spec/index.html" })) { return $false }
  # ~1 and --not instead of ^, here and in run.ps1: on Windows, a git.bat that comes first on PATH loses a ^ on its command line.
  $old = (git -C $Repo show "${Commit}~1:$Proposal/spec/index.bs") -join "`n"; if ($LASTEXITCODE) { return $false }
  $new = (git -C $Repo show "${Commit}:$Proposal/spec/index.bs") -join "`n"; if ($LASTEXITCODE) { return $false }
  (Remove-Issues $old) -ceq (Remove-Issues $new)
}

# The last commit that changed the proposal's spec, among those that `git log` lists with $Log, or nothing.
function Get-SpecChange([string]$Repo, [string]$Proposal, [string[]]$Log) {
  foreach ($commit in @(git -C $Repo log --format=%H @Log -- "$Proposal/spec")) {
    if (-not (Test-OnlyIssues $Repo $commit $Proposal)) { return $commit }
  }
}
