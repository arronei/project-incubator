# For the GitHub jobs that publish what other computers sent to the results repo (publish-results.ps1, refresh-status.ps1). Whoever has a
# testing computer's key can write anything there, so nothing in it is trusted or run.

function Read-Json($path) { Get-Content $path -Raw | ConvertFrom-Json -AsHashtable }
# ConvertFrom-Json turns times into dates by itself.
function Get-Time($time) {
  if ($time -is [datetime]) { return $time.ToUniversalTime() }
  [DateTimeOffset]::Parse($time, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal').UtcDateTime
}
# One line of plain text for a page. fill-readme.ps1 escapes tags and Liquid, but keeps Markdown, because it's made for our
# own text. Text from outside gets none: no code (a stray backtick or backslash can turn that escaping around), no links or
# pictures, and no kramdown attributes.
function Get-Plain($text, [int]$max = 4000) {
  if ($null -eq $text) { return $null }
  if ($text -isnot [string] -and $text -isnot [datetime]) { throw 'a text isn''t text' }
  $t = ("$text" -replace '[\s\p{C}]+', ' ').Replace('`', "'").Replace('\', '/') -replace '\{(?=[:{%])', '{ ' -replace '\](?=[(\[:])', '] '
  if ($t.Length -gt $max) { $t.Substring(0, $max) + ' (cut)' } else { $t }
}
function Test-Number($n) { $n -is [int] -or $n -is [long] -or $n -is [double] }
# Only plain files that git has in that folder: a link in the results repo could point at any file here. $Name is a pattern.
function Get-ReceivedFiles([string]$Inbox, [string]$Folder, [string]$Name) {
  git -C $Inbox -c core.quotePath=true ls-files -s -- $Folder | Where-Object { $_ -cmatch "^100644 \S+ 0\t($Folder/$Name)\z" } | ForEach-Object { Get-Item -LiteralPath "$Inbox/$($Matches[1])" }
}

# The build part of the health page's data from status/<label>.json, or nothing. Only the fields named here are kept.
function Read-ReceivedStatus($File) {
  if ($File.Length -gt 1MB) { throw 'larger than 1 MB' }
  $r = Read-Json $File.FullName
  if ($r.format -ne 1 -or $r.built_on -cnotin 'linux-1', 'linux-2' -or $File.BaseName -cne $r.built_on -or $r.build -isnot [Collections.IDictionary]) { throw 'unknown format' }
  $time = Get-Time $r.time; if ($time -gt [datetime]::UtcNow.AddMinutes(10)) { throw 'its time is in the future' }
  $b = $r.build; $new = [ordered]@{}
  if ($b.state -cnotin 'running', 'paused', 'ok', 'failed', 'skipped') { throw 'an unknown state' }
  $new.state = $b.state; $new.finished = $null
  foreach ($k in 'finished', 'last', 'started', 'full') { if ($null -ne $b[$k]) { $at = Get-Time $b[$k]; if ($at -gt [datetime]::UtcNow.AddMinutes(10)) { throw "$k is in the future" }; $new[$k] = $at.ToString('yyyy-MM-ddTHH:mm:ssZ') } }
  if ($null -ne $b.minutes) { if (-not (Test-Number $b.minutes) -or $b.minutes -lt 0) { throw 'minutes isn''t a number' }; $new.minutes = $b.minutes }
  $new.note = (Get-Plain $b.note 500) ?? ''
  if ($b.revision) { if ($b.revision -cnotmatch '^[0-9a-f]{40}\z') { throw 'no full Chromium commit' }; Get-ChromiumDate $b.revision | Out-Null; $new.revision = $b.revision }
  $problems = @($b.problems | Where-Object { $null -ne $_ }); if ($problems.Count -gt 200) { throw 'too many problems' }
  $new.problems = @($problems | ForEach-Object { Get-Plain $_ 500 })
  $new.time = $time.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
  $result = @{ time = $time; build = $new }
  if ($r.stack) {
    $s = $r.stack; $names = @($s.conflicts | Where-Object { $_ })
    if ($s.state -cnotin 'ok', 'conflicts' -or $names.Count -gt 200 -or @($names | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '^[a-z0-9][a-z0-9-]*\z' })) { throw 'a bad stack' }
    $result.stack = [ordered]@{ state = $s.state; conflicts = $names; note = Get-Plain $s.note 500 }
  }
  if ($rev = $r.chromium.revision) {
    if ($rev -isnot [string] -or $rev -cnotmatch '^[0-9a-f]{40}\z') { throw 'no full Chromium commit' }
    $result.chromium = [ordered]@{ revision = $rev; date = (Get-ChromiumDate $rev).ToString('yyyy-MM-ddTHH:mm:ssZ') }   # Chromium's own date, not the sender's
  }
  $result
}
# Puts the newest status that another computer sent into status.json's data, unless what's there was written later. Says whether it did.
function Set-ReceivedStatus($Status, [string]$Inbox) {
  $newest = $null
  foreach ($f in Get-ReceivedFiles $Inbox 'status' 'linux-[12]\.json') {
    try { $r = Read-ReceivedStatus $f; if (-not $newest -or $r.time -gt $newest.time) { $newest = $r } }
    catch { Write-Host "::warning::$($f.Name) can't be used: $("$_" -replace '\s+', ' ')" }
  }
  $there = $Status.build.time ?? $Status.build.last ?? $Status.build.started
  if (-not $newest -or ($there -and (Get-Time $there) -ge $newest.time)) { return $false }
  $Status.build = $newest.build
  foreach ($k in 'stack', 'chromium') { if ($newest[$k]) { $Status[$k] = $newest[$k] } }
  $true
}
