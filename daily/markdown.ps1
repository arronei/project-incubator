# Turns the prose in patch.json and results.json into Markdown that reads well and renders the same on GitHub and on
# GitHub Pages (Jekyll). Dot-sourced by fill-readme.ps1.

$codeSpan = '(?s)(`+)(?!`)(.+?)(?<!`)\1(?!`)'
# Jekyll runs Liquid over the page first, so {{ and {% can't appear anywhere, code included.
function Hide-Liquid([string]$text) { $text -replace '\{(?=[{%])', '&#123;' }

# Escapes text for a page: <tags> and C++ templates outside code become code, any other < becomes &lt;, and Liquid's
# braces become entities. Code spans, lists and other Markdown stay as written.
function SafeText([string]$text) {
  $out = [Text.StringBuilder]::new(); $at = 0
  $plain = {
    param($t)
    $i = 0; $r = ''
    foreach ($m in [regex]::Matches($t, '[\w:.-]+<>|[\w:.-]*<(?=[/!]?[A-Za-z])(?>[^<>\n]+|(?<o><)|(?<-o>>))*(?(o)(?!))>(?:\{[\d,]+\}|\(\)|[\w#*+?])*')) {
      $r += $t.Substring($i, $m.Index - $i).Replace('<', '&lt;') + '`' + $m.Value + '`'; $i = $m.Index + $m.Length
    }
    Hide-Liquid ($r + $t.Substring($i).Replace('<', '&lt;'))
  }
  foreach ($m in [regex]::Matches($text, $codeSpan)) {
    [void]$out.Append((& $plain $text.Substring($at, $m.Index - $at)))
    $code = $m.Groups[2].Value
    # Entities aren't decoded in a code span, so code with Liquid's braces is written as <code>.
    [void]$out.Append($(if ($code -match '\{[{%]') { "<code>$(Hide-Liquid ([Net.WebUtility]::HtmlEncode($code.Trim())))</code>" } else { $m.Value }))
    $at = $m.Index + $m.Length
  }
  [void]$out.Append((& $plain $text.Substring($at)))
  $out.ToString()
}

# The same for one table cell: one line, with its pipes escaped.
function Cell([string]$text) { ((SafeText $text) -replace '\s*\n\s*', ' ') -replace '(?<!\\)\|', '\|' }

# A test log's lines for a <pre>: escaped, so that nothing in it is read as HTML or Liquid.
function LogText([string]$log) { (Hide-Liquid ([Net.WebUtility]::HtmlEncode($log.Replace("`r", '')))).Split("`n") }

# Splits prose where $pattern matches, except inside code, parentheses and brackets.
function Split-Prose([string]$text, [string]$pattern) {
  $mask = [regex]::Replace($text, $codeSpan, { param($m) 'x' * $m.Length }).ToCharArray()
  $depth = 0
  for ($i = 0; $i -lt $mask.Count; $i++) {
    $c = $mask[$i]
    if ($c -eq '(' -or $c -eq '[') { $depth++ }
    if ($depth) { $mask[$i] = 'x' }
    if ($depth -and ($c -eq ')' -or $c -eq ']')) { $depth-- }
  }
  $at = 0
  foreach ($m in [regex]::Matches([string]::new($mask), $pattern)) { $text.Substring($at, $m.Index + 1 - $at).Trim(); $at = $m.Index + $m.Length }
  $text.Substring($at).Trim()
}
function Split-Sentences([string]$text) { Split-Prose $text '(?<!\b(?:e\.g|i\.e|vs|etc))\.\s+(?=\S)' }

# One sentence as a bullet. A long one that lists things after semicolons gets a bullet for each of them.
function Bullet([string]$sentence, [string]$indent = '') {
  $parts = @(Split-Prose $sentence ';\s+')
  if ($sentence.Length -lt 250 -or $parts.Count -lt 3) { return "$indent- $sentence" }
  $head = @(Split-Prose $parts[0] ':\s+')
  if ($head.Count -eq 2 -and $head[0].Length -lt 120) { "$indent- $($head[0])"; $parts[0] = $head[1]; $indent += '  ' }
  $parts | ForEach-Object { $p = $_.TrimEnd(';', '.') -replace '^and (?=\w)'; "$indent- $p." }
}

# Prose for a section: an opening sentence, then bullets. Text that's already laid out with a list or paragraphs is
# kept, except that a very long bullet gets a sub-bullet for each sentence after its first. This is the fallback for a
# patch.json that has one dense paragraph; claude-prompt.md asks for text that's laid out already.
function Prose([string]$text, [switch]$AllBullets) {
  $text = $text.Trim().Replace("`r`n", "`n")
  $lines = if ($text -match '(?m)^\s*[-*] |\n\s*\n') {
    foreach ($line in $text.Split("`n")) {
      $s = if ($line.Length -gt 400 -and $line.StartsWith('- ')) { @(Split-Sentences $line.Substring(2)) } else { @() }
      if ($s.Count -gt 2) { "- $($s[0])"; $s | Select-Object -Skip 1 | ForEach-Object { Bullet $_ '  ' } } else { $line }
    }
  } else {
    $s = @(Split-Sentences $text)
    if ($s.Count -lt 3) { $text }
    elseif ($AllBullets) { $s | ForEach-Object { Bullet $_ } }
    else { $s[0]; ''; $s | Select-Object -Skip 1 | ForEach-Object { Bullet $_ } }
  }
  SafeText ($lines -join "`n")
}
