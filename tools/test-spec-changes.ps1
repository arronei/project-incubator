# Tests daily/spec-changes.ps1 on a toy repo in a temporary folder. Needs git; no Chromium, no network.
$ErrorActionPreference = 'Stop'
. "$(Split-Path $PSScriptRoot)/daily/spec-changes.ps1"
$d = Join-Path ([IO.Path]::GetTempPath()) "test-spec-$([guid]::NewGuid())"; New-Item -ItemType Directory "$d/p/spec" | Out-Null
$env:GIT_CONFIG_GLOBAL = "$d/gitconfig"
git config --global user.name Tester; git config --global user.email tester@example.com; git config --global init.defaultBranch main
$script:bad = 0
function Check($what, $got, $want) { if ("$got" -eq "$want") { "ok    $what" } else { $script:bad++; "FAIL  $what`n      got:  $got`n      want: $want" } }
function Commit($text, $message = 'spec') {
  [IO.File]::WriteAllText("$d/p/spec/index.bs", $text); [IO.File]::WriteAllText("$d/p/spec/index.html", "<!-- made from -->$text")
  git -C $d add -A; git -C $d commit -q --allow-empty -m $message; git -C $d rev-parse HEAD
}
$base = "# Title`n`nThe button must be blue.`n`n## Open issues`n`nIssue: Is blue right?`nOr green?`n`nLast words.`n"
# A change from $base (or $from) to $to: does it count?
function Counts($what, $to, $want, $from = $base) {
  Commit $from 'from' | Out-Null; $since = git -C $d rev-parse HEAD; $c = Commit $to
  Check $what ([bool](Get-SpecChange $d p @('HEAD', '--not', $since))) $want
}
try {
  git init -q $d; $first = Commit $base
  Check 'the first commit counts' (Get-SpecChange $d p @('HEAD')) $first
  $div = "`n<div class=issue id=x>`n<strong>Parts.</strong> Which?`n`n<xmp highlight=html>`n<div>`n# not a heading`n</xmp>`n`n* <div>one</div>`n* two`n</div>`n"
  Counts 'a new Issue: paragraph' "$base`nIssue: And the border?`n" $false
  Counts 'an edited one' $base.Replace('Or green?', 'Or red — or “green”?') $false
  Counts 'one more line in one' $base.Replace('Or green?', "Or green?`nOr red?") $false
  Counts 'a removed one' $base.Replace("Issue: Is blue right?`nOr green?`n`n", '') $false
  Counts 'a new <div class=issue>, with an example, a list and a <div> inside' "$base$div" $false
  Counts 'an edited one' "$base$($div.Replace('Which?', 'Which ones?'))" $false "$base$div"
  Counts 'a <p class=issue>' "$base`n<p class=`"note issue`" id=y>Really?`nYes?</p>`n" $false
  Counts 'a <p class=issue> without </p>' "$base`n<p class=issue>Really?`nYes?`n" $false
  Counts 'the normative text' $base.Replace('blue.', 'red.') $true
  Counts 'an issue and the normative text' "$($base.Replace('blue.', 'red.'))`nIssue: And the border?`n" $true
  Counts 'text after an issue' $base.Replace('Last words.', 'Very last words.') $true
  Counts 'a normative paragraph right after a new issue' "$base`nIssue: And?`n`nThe border must be red.`n" $true
  Counts 'a list right under an issue' "$base`nIssue: And?`n* The border must be red.`n" $true
  Counts 'a <p> right under an issue' "$base`nIssue: And?`n<p>The border must be red.`n" $true
  Counts 'an issue that becomes normative text' $base.Replace('Issue: Is blue right?', 'Blue is right.') $true
  Counts 'Issue: inside a paragraph' $base.Replace('must be blue.', "must be blue.`nIssue: red.") $true
  Counts 'a class that only starts with issue' "$base`n<p class=issues>The border must be red.</p>`n" $true
  Counts 'normative text after a <div class=issue>' "$base$div`nThe border must be red.`n" $true
  Counts 'an issue that never ends' "$base`n<div class=issue>`nWhich?`n`n## More`n`nThe border must be red.`n" $true
  Counts 'text after </div> on its line' "$base`n<div class=issue>Which?</div> The border must be red.`n" $true
  Counts 'a note' "$base`nNote: Blue is nice.`n" $true
  Counts 'CRLF line ends in the issue''s commit' "$base`nIssue: And the border?`n".Replace("`n", "`r`n") $false

  Commit $base | Out-Null; $since = git -C $d rev-parse HEAD
  $real = Commit $base.Replace('blue.', 'red.'); Commit "$($base.Replace('blue.', 'red.'))`nIssue: Hm?`n" | Out-Null
  Check 'an issue commit doesn''t hide the real change before it' (Get-SpecChange $d p @('HEAD', '--not', $since)) $real
  $since = git -C $d rev-parse HEAD; [IO.File]::WriteAllText("$d/p/spec/x.include", 'x'); $c = Commit "$base`nIssue: Hm?`nHm.`n"
  Check 'another file in spec counts' (Get-SpecChange $d p @('HEAD', '--not', $since)) $c
  $since = git -C $d rev-parse HEAD; [IO.File]::WriteAllText("$d/p/spec/index.html", 'by hand'); git -C $d commit -qam html
  Check 'index.html alone counts' (Get-SpecChange $d p @('HEAD', '--not', $since)) (git -C $d rev-parse HEAD)
  Check 'nothing since' ([bool](Get-SpecChange $d p @('HEAD', '^HEAD'))) $false
}
finally { Remove-Item -Recurse -Force $d }
if ($script:bad) { "$script:bad failed"; exit 1 } else { 'All passed' }
