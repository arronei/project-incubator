# A random test of daily/merge-results.ps1. It makes up stories: runs of one check on three systems and two Chromium versions, some of
# which arrive late; repeats that settle some or all tests of one system's failure; and two copies of the page that go separate ways and are
# merged again. After every step it compares the page with what should count: the newest run on a system counts until all of its
# failed tests are settled. No Chromium and no network. About half a minute for 1,500 stories.
#   -N, -Seed   how many stories, and which; the same seed makes the same ones
#   -Scripts    another checkout's scripts, to compare
# It fails when a page is green although something is open, when it's red and doesn't name the run that's open, or on an error. Pages that
# are red although everything is settled do no harm: the next run clears them. More than -Strict percent of them is a mistake too.
# Most come from two computers that each settled other tests of the same failure.
param([int]$N = 1500, [int]$Seed = 7, [string]$Scripts = (Split-Path $PSScriptRoot), [double]$Strict = 1)
$ErrorActionPreference = 'Stop'
foreach ($f in 'flaky', 'received', 'chromium-date', 'patch-code', 'merge-results') { . "$Scripts/daily/$f.ps1" }
$old = -not (Get-Command Set-HiddenPass -ErrorAction Ignore)   # before this test: repeats settled only the shown failure
$rnd = [Random]::new($Seed); $start = [datetime]::new(2026, 12, 20, 0, 0, 0, [DateTimeKind]::Utc)
$revisions = ('a' * 40), ('b' * 40); $ChromiumDates = @{ $revisions[0] = $start.AddDays(-2); $revisions[1] = $start.AddDays(-1) }
function Time($hours) { $start.AddHours($hours).ToString('yyyy-MM-ddTHH:mm:ssZ') }
function Copy-It($x) { if ($null -ne $x) { ConvertTo-Json $x -Depth 20 | ConvertFrom-Json -AsHashtable } }
function Page($gate) { @{ version = 'v'; meta = @{ gates = @{ memory = @{ ok = $gate.ok; detail = $gate.detail } } }; results = @{ gates = @{ memory = $gate } } } }
# A side is one copy of the page (gate), and what really happened as far as it knows: the runs, and which of their tests were settled.
function Add-Run($side) {
  $script:clock++; $at = $clock; if ($side.runs -and $rnd.Next(5) -eq 0) { $at = $clock - 2.5 }   # started earlier, arrives late
  $system = ('linux', 'windows', 'mac')[$rnd.Next(5) -lt 1 ? 2 : $rnd.Next(2)]; $failed = @('a', 'b' | Where-Object { $rnd.Next(2) }); $rev = $rnd.Next(4) ? 1 : 0
  $run = @{ system = $system; at = $at; rev = $rev; failed = $failed; order = $rev * 10000 + $at }
  $gate = @{ ok = -not $failed.Count; platform = $system; ran = (Time $at); chromium_revision = $revisions[$rev]; summary = 's'; patch_version = 'v'; detail = 's'
             items = @(@($failed | ForEach-Object { @{ test = $_; status = 'failed' } }) + @{ test = 'good'; status = 'passed' }) }
  if ($failed -and $system -eq 'windows' -and $rnd.Next(6) -eq 0) { $gate.Remove('platform') }   # as results from before 2026-12-31
  $latest = -not @($side.runs | Where-Object { $_.order -gt $run.order }) -and $rnd.Next(2)
  $side.runs = @($side.runs) + $run; $side.log += "run $system $at r$rev [$failed]$(if ($latest) { ' latest' }); "
  $side.gate = if ($side.gate) { (Join-Check $side.gate $gate -Latest:$latest).gate } else { $gate }
  foreach ($s in @($side.gate.failed_on.Keys | Where-Object { $_ })) { if ($rnd.Next(25) -eq 0) { $side.gate.failed_on[$s].Remove('items') } }   # as older scripts left it
}
# The write-back of repeat-flaky.ps1, for one system's failure and some of its tests.
function Settle($side) {
  $page = $side.gate; if ($page.ok) { return }
  $script:clock++; $now = Time $clock; $shown = $page.platform ?? 'windows'
  $systems = @($shown; if (-not $old) { $page.failed_on.Keys | Where-Object { $_ } }); $system = $systems[$rnd.Next($systems.Count)]; $hidden = $system -ne $shown
  $gate = if ($hidden) { $page.failed_on[$system] } else { $page }
  $did = @($gate.items | Where-Object { $_.status -eq 'failed' -and $rnd.Next(3) }); if (-not $did) { return }
  foreach ($i in $did) { $i.status = 'flaky in Chromium' }
  $ran = (Get-Time $gate.ran).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); $gate.judged = $now; $new = Get-GateResult $gate.items 's'; $gate.detail = $new.detail
  $side.settled = @($side.settled) + @($did | ForEach-Object { "$system $ran $($_.test)" }); $side.log += "settled $system $ran [$($did.test)]; "
  if (-not $hidden) { $page.ok = $new.ok -and -not $page.failed_on; if ($page.failed_on) { $page.detail += " Not settled on $(@($page.failed_on.Keys | Sort-Object) -join ' and ') yet." } }
  elseif ($new.ok) { $side.gate = Set-HiddenPass $page $system $now }
}
function Get-Open($side) {
  foreach ($s in $side.runs.system | Sort-Object -Unique) {
    $r = @($side.runs | Where-Object { $_.system -eq $s } | Sort-Object { $_.order })[-1]; $ran = Time $r.at
    if (@($r.failed | Where-Object { "$s $ran $_" -notin $side.settled })) { @{ system = $s; ran = $ran } }
  }
}
$count = @{ states = 0; green = 0; wrong = 0; lost = 0; strict = 0; errors = 0 }
function Say($kind, $what, $side) { $count[$kind]++; if ($count[$kind] -le 3) { Write-Host "$what`n  $($side.log)`n  $(ConvertTo-Json $side.gate -Depth 9 -Compress)" } }
function Test-Side($side, $what) {
  $count.states++; $page = $side.gate; $open = @(Get-Open $side); if ($page.ok) { $count.green++ }
  if ($page.ok -and $open) { Say wrong "GREEN BUT OPEN on $($open.system) ($what)" $side; return $false }
  if (-not $page.ok -and -not $open) { Say strict "red although settled ($what)" $side }
  foreach ($o in $open) {
    $named = @($(if (($page.platform ?? 'windows') -eq $o.system) { $page }), $page.failed_on.($o.system) | Where-Object { $_ -and (Get-Time $_.ran) -eq (Get-Time $o.ran) })
    if (-not $named) { Say lost "OPEN ON $($o.system) SINCE $($o.ran), BUT NOT NAMED ($what)" $side; return $false }
  }
  $true
}
foreach ($n in 1..$N) {
  $clock = 10; $s = @{ gate = $null; runs = @(); settled = @(); log = '' }
  try {
    foreach ($k in 1..$rnd.Next(1, 4)) { Add-Run $s; if ($rnd.Next(2)) { Settle $s } }
    if (-not (Test-Side $s 'one page')) { continue }
    foreach ($round in 1, 2) {
      $sides = foreach ($side in 'A', 'B') { @{ gate = Copy-It $s.gate; runs = @($s.runs); settled = @($s.settled); log = "$($s.log) || ${side}: " } }
      foreach ($x in $sides) { foreach ($k in 1..$rnd.Next(1, 5)) { if ($rnd.Next(2)) { Add-Run $x } else { Settle $x } } }
      if (-not (Test-Side $sides[0] 'one side') -or -not (Test-Side $sides[1] 'one side')) { break }
      $m = Merge-Results (Page $s.gate) (Page (Copy-It $sides[0].gate)) (Page (Copy-It $sides[1].gate))
      $s = @{ gate = Copy-It $m.results.gates.memory; settled = @($sides.settled | Select-Object -Unique); log = "{$($sides[0].log)} {$($sides[1].log)} merged: "
              runs = @($sides.runs | Group-Object { "$($_.system) $($_.at)" } | ForEach-Object { $_.Group[0] }) }
      if ($m.meta.gates.memory.ok -ne $s.gate.ok -or $m.meta.gates.memory.detail -cne $s.gate.detail) { Say wrong 'patch.json and results.json differ' $s; break }
      if (-not (Test-Side $s 'merged')) { break }
    }
  } catch { Say errors "ERROR $_ $("$($_.ScriptStackTrace)".Split("`n")[0])" $s }
}
"$N stories, seed ${Seed}: $($count.states) pages, $($count.green) green; wrongly green $($count.wrong), open but not named $($count.lost), red although settled $($count.strict), errors $($count.errors)"
exit [int]($count.wrong + $count.lost + $count.errors -gt 0 -or $count.strict -gt $count.states * $Strict / 100)
