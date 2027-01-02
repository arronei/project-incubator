# Which of two results for a patch counts, and how two computers' results for one patch become one page. Used by
# publish-results.ps1 and sync-repo.ps1 (dot-sourced). Needs flaky.ps1, received.ps1 and chromium-date.ps1 too.

# Whether run $a beats run $b: both have ran and chromium_revision.
function Test-Newer($a, $b) {
  if (-not $b -or -not $b.ran) { return $true }
  if ($b.chromium_revision -and $a.chromium_revision -ne $b.chromium_revision) {
    $x, $y = (Get-ChromiumDate $a.chromium_revision), (Get-ChromiumDate $b.chromium_revision)
    if ($x -ne $y) { return $x -gt $y }
  }
  (Get-Time $a.ran) -gt (Get-Time $b.ran)
}

# What the page shows now for one check. Older results lack a time or a version of their own.
function Get-Published($meta, $saved, [string]$check) {
  $a = $saved.gates.$check; $b = $meta.gates.$check
  if (-not $a -and -not $b) { return $null }
  @{ ran = $(if ($null -eq ($a ?? $b).ok) { $null } else { $a.ran ?? $b.ran ?? $meta.verified })
     chromium_revision = $a.chromium_revision ?? $b.chromium_revision ?? $meta.chromium_revision; patch_version = $a.patch_version; corrected = $a.corrected }
}

# Whether $a is the same run as $b, looked at again later: after the repeats.
function Test-Rejudged($a, $b) {
  [bool]($a.judged -and $a.ran -and $b.ran -and (Get-Time $a.ran) -eq (Get-Time $b.ran) -and $a.chromium_revision -eq $b.chromium_revision -and
    (-not $b.judged -or (Get-Time $a.judged) -gt (Get-Time $b.judged)))
}

# Puts two results of one check, for the same version of the patch, together: @{ gate; from = 'There' or 'New' }, where the
# gate is a copy in results.json's form. A failure counts until the check passes later on the same system: Linux can't
# settle a failure on Windows, or the other way around. So a gate also says what happened on the other systems:
#   failed_on   where it failed too, and didn't pass since;
#   passed_on   where it passed (when the gate itself failed, also its own system: then only the others still count);
#               "unknown" is a pass from before 2026-12-31, as long as nothing is known from Windows. It settles nothing.
# Both are system -> ran, chromium_revision. failed_on also has that run's summary, patch_version, judged and the items that didn't
# pass, so that repeat-flaky.ps1 can repeat them there. Once they're all settled it's a pass of that run, with the time it was
# judged, and that counts over the same run's failure. -Latest: the new run comes after everything that's there, without comparing.
function Join-Check($There, $New, [switch]$Latest) {
  function Copy-Gate($g) { ConvertTo-Json $g -Depth 20 | ConvertFrom-Json -AsHashtable }
  if (-not $There) { return @{ gate = Copy-Gate $New; from = 'New' } }
  if ($null -eq $New.ok) { return @{ gate = Copy-Gate $There; from = 'There' } }   # couldn't run: says nothing
  if ($null -eq $There.ok) { return @{ gate = Copy-Gate $New; from = 'New' } }
  # Results from before 2026-12-31 don't say on which system. A failure counts as Windows', where nearly all ran; a pass as either's.
  $onThere = $There.platform ?? $(if ($There.ok) { $New.platform }) ?? 'windows'
  $onNew = $New.platform ?? $(if ($New.ok) { $onThere }) ?? 'windows'
  if ($onThere -eq $onNew -and $There.ran -and $New.ran -and (Get-Time $There.ran) -eq (Get-Time $New.ran) -and $There.chromium_revision -eq $New.chromium_revision) {
    # The same run, looked at again: after the repeats, or as a correction.
    if ($New.corrected -and $New.corrected -cne $There.corrected) { $one = Copy-Gate $New; $from = 'New' }
    elseif ($There.corrected -or -not $New.judged) { $one = Copy-Gate $There; $from = 'There' }
    elseif (-not $There.judged) { $one = Copy-Gate $New; $from = 'New' }
    elseif ((Get-Time $There.judged) -eq (Get-Time $New.judged)) { $one = Copy-Gate $There; $from = 'There' }
    else { $one = Join-Judged $null $There $New; $from = 'There' }
    foreach ($k in 'failed_on', 'passed_on') { if ($There.$k) { $one.$k = $There.$k } else { $one.Remove($k) } }
    if ($one.ok -and $one.failed_on) { $one.ok = $false }
    return @{ gate = $one; from = $from }
  }
  $later = { param($x, $y) if ($x.new -ne $y.new -and $Latest) { $x.new } else { Test-Newer $x $y } }
  $fails = @{}; $passes = @{}; $kept = 'summary', 'patch_version', 'judged'
  $note = { param($list, $system, $run, $new)
    $x = @{ ran = $run.ran; chromium_revision = $run.chromium_revision; judged = $run.judged; run = $run; new = $new }
    if (-not $list[$system] -or (& $later $x $list[$system]) -or (Test-Rejudged $x $list[$system])) { $list[$system] = $x } }
  foreach ($g in @($There, $onThere, $false), @($New, $onNew, $true)) {
    & $note $(if ($g[0].ok) { $passes } else { $fails }) $g[1] $g[0] $g[2]
    foreach ($s in @($g[0].failed_on.Keys)) { if ($s) { & $note $fails $s $g[0].failed_on[$s] $g[2] } }
    foreach ($s in @($g[0].passed_on.Keys)) { if ($s) { & $note $passes $s $g[0].passed_on[$s] $g[2] } }
  }
  # A pass that doesn't say where it ran nearly always ran on Windows. Until a run there says more, it's kept as "unknown", so
  # that Test-Checked (chromium-date.ps1) still finds it when another system's result takes its place.
  foreach ($g in @($There, $false), @($New, $true)) { if ($g[0].ok -and -not $g[0].platform) { & $note $passes 'unknown' $g[0] $g[1] } }
  if ($passes.windows -or $fails.windows) { $passes.Remove('unknown') }
  $open = @($fails.Keys | Where-Object { -not $passes[$_] -or -not ((& $later $passes[$_] $fails[$_]) -or (Test-Rejudged $passes[$_] $fails[$_])) })
  # The one that's shown: the latest failure that counts, or the latest pass.
  $both = @(@{ gate = $There; on = $onThere; from = 'There'; ran = $There.ran; chromium_revision = $There.chromium_revision; new = $false }
            @{ gate = $New; on = $onNew; from = 'New'; ran = $New.ran; chromium_revision = $New.chromium_revision; new = $true })
  $can = @($both | Where-Object { [bool]$_.gate.ok -ne [bool]$open.Count })
  if ($open) { $counts = @($can | Where-Object { $_.on -in $open }); if ($counts) { $can = $counts } }
  $shown = if ($can.Count -eq 2 -and (& $later $can[1] $can[0])) { $can[1] } else { $can[0] }
  $gate = Copy-Gate $shown.gate; $gate.platform = $shown.on
  $keep = { param($list, $systems) $r = [ordered]@{}
    foreach ($s in $systems | Sort-Object) {
      $run = $list[$s].run; $r[$s] = [ordered]@{ ran = $run.ran; chromium_revision = $run.chromium_revision }
      if ($list -eq $passes) { if ($run.judged) { $r[$s].judged = $run.judged }; continue }
      $open = @($run.items | Where-Object { $_ -and $_.status -ne 'passed' }); if (-not $open) { continue }
      foreach ($k in $kept) { if ($run.$k) { $r[$s][$k] = $run.$k } }
      $r[$s].items = @($open | ForEach-Object { Copy-Gate $_ })
    }
    $r }
  $f = & $keep $fails @($open | Where-Object { $_ -ne $shown.on }); $p = & $keep $passes @($passes.Keys | Where-Object { $_ -notin $open -and -not ($gate.ok -and $_ -eq $shown.on) })
  foreach ($x in @('failed_on', $f), @('passed_on', $p)) { if ($x[1].Count) { $gate[$x[0]] = $x[1] } else { $gate.Remove($x[0]) } }
  @{ gate = $gate; from = $shown.from }
}
# One run that two computers judged differently, because they repeated different tests of it. Test by test: what only one of them
# changed since $Base, the same run before; otherwise a settled status before "unsteady", and the worse of two settled ones.
function Join-Judged($Base, $A, $B) {
  $red = if ($B.ok -eq $false) { $B } else { $A }
  $one = ConvertTo-Json $red -Depth 20 | ConvertFrom-Json -AsHashtable
  $judged = @($A.judged, $B.judged | Where-Object { $_ } | Sort-Object { Get-Time $_ }); if ($judged) { $one.judged = $judged[-1] }
  # Only the repeats settle tests, and only in these two checks, whose text can be counted anew. Anything else: what didn't pass.
  if (-not $A.summary -or -not $B.summary -or $A.corrected -cne $B.corrected -or $A.suites -or $B.suites -or $null -ne $A.passed -or $null -ne $B.passed) { return $one }
  $worst = 'failed', 'less steady', 'unsteady proposal test', 'slower', 'known failure', 'flaky in Chromium', 'expected failure', 'unexpected pass', 'skipped', 'optional', 'passed'
  $rank = { param($i) if ($i.status -eq 'unsteady') { 100 } else { $n = $worst.IndexOf("$($i.status)"); if ($n -lt 0) { -1 } else { $n } } }
  $index = { param($gate) $r = [ordered]@{}; $seen = @{}; foreach ($i in $gate.items | Where-Object { $_ }) { $n = $seen[$i.test] = 1 + $seen[$i.test]; $r["$($i.test) $n"] = $i }; $r }
  $text = { param($i) ConvertTo-Json $i -Depth 20 -Compress }
  if ($Base -and (-not $Base.ran -or (Get-Time $Base.ran) -ne (Get-Time $A.ran) -or $Base.chromium_revision -ne $A.chromium_revision)) { $Base = $null }
  $x, $y, $z = (& $index $Base), (& $index $A), (& $index $B)
  $items = foreach ($k in @(@($y.Keys; $z.Keys) | Select-Object -Unique)) {
    $i, $j = $y[$k], $z[$k]
    if (-not $i -or -not $j) { $i ?? $j; continue }
    $was = if ($x.Contains($k)) { & $text $x[$k] }
    if ($was -and (& $text $i) -ceq $was) { $j } elseif ($was -and (& $text $j) -ceq $was) { $i }
    elseif ((& $rank $i) -lt (& $rank $j)) { $i } else { $j }
  }
  $new = Get-GateResult @($items) $one.summary
  $one.ok = $new.ok; $one.detail = $new.detail; $one.items = @($items)
  $one
}
# A check in patch.json's form, from results.json's.
function Get-PageGate($Gate) {
  $g = [ordered]@{ ok = $Gate.ok; detail = $Gate.detail; minutes = $Gate.minutes }
  if ($Gate.platform) { $g.platform = $Gate.platform }
  if ($Gate.suites) { $g.suites = @($Gate.suites) }
  $g
}

# The data of two versions of a patch's page, $Ours and $Theirs, which both come from $Base, as one: @{ meta; results; facts }.
# Each is @{ version; meta; results }: the version of the .patch file, patch.json and results.json. "facts" says whose run of
# the patch's own tests counts ('Ours' or 'Theirs'). Throws when a person has to decide. For each check:
# - what only one side changed is taken from it;
# - when one side has another version of the patch, the other side's results are for the old version and say nothing about it;
# - a check that couldn't run never replaces a result;
# - otherwise Join-Check says it: the newer run counts, but a failure stays until the check passes on the same system;
# - when both sides judged the same run anew, Join-Judged puts it together test by test.
# A failed run that's newer than what's published always stays. Regression tests from both sides stay.
function Merge-Results($Base, $Ours, $Theirs) {
  function Text($x) { if ($null -eq $x) { '' } else { ConvertTo-Json $x -Depth 20 -Compress } }
  function Copy-Data($x) { if ($null -eq $x) { [ordered]@{} } else { ConvertTo-Json $x -Depth 20 | ConvertFrom-Json -AsHashtable } }
  # Whose value counts when at most one side changed it, or nothing.
  function Get-Side($b, $o, $t) { $b, $o, $t = (Text $b), (Text $o), (Text $t); if ($o -ceq $t -or $o -ceq $b) { 'Theirs' } elseif ($t -ceq $b) { 'Ours' } }
  $sides = @{ Ours = $Ours; Theirs = $Theirs }
  $patch = if ($Ours.version -eq $Theirs.version) { $null } elseif ($Ours.version -eq $Base.version) { 'Theirs' } elseif ($Theirs.version -eq $Base.version) { 'Ours' } else { throw 'both sides changed the patch' }
  $version = $sides[$patch ?? 'Theirs'].version
  $meta = Copy-Data $Theirs.meta; $results = Copy-Data $Theirs.results
  if (-not $meta.gates) { $meta.gates = [ordered]@{} }
  if (-not $results.gates) { $results.gates = [ordered]@{} }

  $won = @{}
  foreach ($k in @(@($Theirs, $Ours | ForEach-Object { $_.meta.gates.Keys; $_.results.gates.Keys }) | Where-Object { $_ } | Select-Object -Unique)) {
    $both = { param($s) if ($s.meta.gates.$k -or $s.results.gates.$k) { , @($s.meta.gates.$k, $s.results.gates.$k) } }
    $won[$k] = $patch ?? (Get-Side (& $both $Base) (& $both $Ours) (& $both $Theirs))
    $joined = $null
    if (-not $won[$k]) {
      # Older results have less in results.json, or a check only in patch.json.
      $o, $t = $Ours, $Theirs | ForEach-Object {
        $g = Copy-Data ($_.results.gates.$k ?? $_.meta.gates.$k); $there = Get-Published $_.meta $_.results $k
        if ($null -ne $g.ok) { $g.ran = $there.ran; $g.chromium_revision = $there.chromium_revision }; $g }
      if (-not $o.Count -or -not $t.Count) { $won[$k] = if ($o.Count) { 'Ours' } else { 'Theirs' } }
      elseif (($null -eq $o.ok) -ne ($null -eq $t.ok)) { $won[$k] = if ($null -eq $o.ok) { 'Theirs' } else { 'Ours' } }
      elseif ($o.patch_version -and $t.patch_version -and $o.patch_version -ne $t.patch_version) { $won[$k] = if ($o.patch_version -eq $version) { 'Ours' } else { 'Theirs' } }
      elseif (-not $o.ran -or -not $t.ran) { $won[$k] = if ($t.ok -eq $false) { 'Theirs' } elseif ($o.ok -eq $false -or $o.ran) { 'Ours' } else { 'Theirs' } }
      elseif ((Get-Time $o.ran) -eq (Get-Time $t.ran) -and $o.chromium_revision -eq $t.chromium_revision -and ($o.platform ?? $t.platform) -eq ($t.platform ?? $o.platform)) {
        $won[$k] = if ($o.ok -eq $false -and $t.ok) { 'Ours' } else { 'Theirs' }; $joined = Join-Judged $Base.results.gates.$k $o $t
        # A system that one side settled by repeats isn't open any more because the other side didn't know that yet.
        $fo = Copy-Data ($o.failed_on ?? $t.failed_on); $fp = Copy-Data ($o.passed_on ?? $t.passed_on)
        foreach ($s in @($fo.Keys)) { foreach ($x in $o, $t) { if (Test-Rejudged $x.passed_on.$s $fo[$s]) { $fo.Remove($s); $fp[$s] = $x.passed_on.$s; break } } }
        if ($fo.Count) { $joined.failed_on = $fo; $joined.ok = $false } else { $joined.Remove('failed_on') }; if ($fp.Count) { $joined.passed_on = $fp }
      } else { $j = Join-Check $t $o; $won[$k] = if ($j.from -eq 'New') { 'Ours' } else { 'Theirs' }; $joined = $j.gate }
    }
    foreach ($pair in @($meta, 'meta'), @($results, 'results')) {
      $value = $sides[$won[$k]][$pair[1]].gates.$k
      if ($null -eq $value) { $pair[0].gates.Remove($k) } else { $pair[0].gates[$k] = Copy-Data $value }
    }
    if ($joined) {
      $results.gates[$k] = $joined
      if ($meta.gates[$k]) { foreach ($x in 'ok', 'detail') { $meta.gates[$k][$x] = $joined[$x] } } else { $meta.gates[$k] = Get-PageGate $joined }
    }
  }

  # What the page says about the run as a whole belongs to the run of the patch's own tests that counts.
  $facts = 'chromium_revision', 'verified', 'applies', 'builds', 'built_on', 'tests', 'tests_commit'
  $all = { param($s) , @($facts | ForEach-Object { Text $s.meta.$_ }) }
  $works = { param($s) , @($s.meta.gates.works, $s.results.gates.works) }
  $side = $patch ?? (Get-Side (& $all $Base) (& $all $Ours) (& $all $Theirs)) ?? $(
    if ((Text (& $works $Ours)) -cne (Text (& $works $Theirs))) { $won.works }
    elseif (Test-Newer @{ ran = $Ours.meta.verified ?? [datetime]::MinValue; chromium_revision = $Ours.meta.chromium_revision } @{ ran = $Theirs.meta.verified; chromium_revision = $Theirs.meta.chromium_revision }) { 'Ours' } else { 'Theirs' })
  # What was written about the patch goes with the patch, or with the later text.
  $a, $b = (Get-WrittenTime $Ours.meta), (Get-WrittenTime $Theirs.meta)
  $text = $patch ?? $(if ($a -gt $b) { 'Ours' } elseif ($b -gt $a) { 'Theirs' })
  foreach ($k in @(@($Base.meta.Keys; $Theirs.meta.Keys; $Ours.meta.Keys) | Where-Object { $_ -and $_ -ne 'gates' } | Select-Object -Unique)) {
    if ($k -eq 'regression_tests') {
      $gone = @($Base.meta.$k | Where-Object { $_ -and ($_ -cnotin @($Ours.meta.$k) -or $_ -cnotin @($Theirs.meta.$k)) })
      $meta[$k] = @(@($Theirs.meta.$k; $Ours.meta.$k) | Where-Object { $_ -and $_ -cnotin $gone } | Select-Object -Unique); continue
    }
    $from = if ($k -in $facts) { $side } else { (Get-Side $Base.meta.$k $Ours.meta.$k $Theirs.meta.$k) ?? $(if ($k -in $DraftKeys) { $text }) }
    if (-not $from) { throw "both sides changed $k" }
    if ($sides[$from].meta.Contains($k)) { $meta[$k] = $sides[$from].meta.$k } else { $meta.Remove($k) }
  }

  # The last failed run, which isn't published.
  $o, $t = $Ours.results.attempt, $Theirs.results.attempt
  $keep = switch ("$(Get-Side $Base.results.attempt $o $t)") {
    'Ours' { $o } 'Theirs' { $t }
    default {
      if ($o -and $t) {
        $vo, $vt = $o, $t | ForEach-Object { @($_.gates.Values.patch_version | Where-Object { $_ })[0] ?? '' }
        $new, $old = if ($(if ($vo -ne $vt) { (Get-Time $o.ran) -gt (Get-Time $t.ran) } else { Test-Newer $o $t })) { $o, $t } else { $t, $o }
        $new = Copy-Data $new
        # As in save-results.ps1: its other checks stay when it was the same patch on the same Chromium.
        if ($vo -and $vo -eq $vt -and $o.chromium_revision -eq $t.chromium_revision) { foreach ($k in $old.gates.Keys) { if (-not $new.gates.Contains($k)) { $new.gates[$k] = $old.gates[$k] } } }
        $new
      } else {
        $run, $other = if ($o) { $o, $Theirs } else { $t, $Ours }
        if (Test-Newer $run (Get-Published $other.meta $other.results 'works')) { $run }   # the other side took it away when its own tests passed
      }
    }
  }
  # What a failed run of this version found isn't gone because its tests passed later on another system.
  $run = Get-Published $meta $results 'works'
  foreach ($a in $o, $t) {
    if (-not $a -or ($run.ran -and (Test-Newer $a $run))) { continue }
    foreach ($k in @($a.gates.Keys)) {
      $g = $a.gates[$k]
      if ($g.ok -ne $false -or -not $g.patch_version -or $g.patch_version -ne $version) { continue }
      $there = $results.gates[$k]; if ($there.patch_version -and $there.patch_version -ne $version) { $there = $null }
      $j = Join-Check $g $there
      if (-not $there) { $j = @{ gate = Copy-Data $g; from = 'There' } }
      $results.gates[$k] = $j.gate
      if ($j.from -eq 'There') { $meta.gates[$k] = Get-PageGate $j.gate; if ($k -eq 'works') { $meta.verified = $null } }
    }
  }
  if ($keep -and $run.ran -and -not (Test-Newer $keep $run) -and -not @($keep.gates.Values | Where-Object { $_.patch_version -ne $version })) { $keep = $null }   # all in it that counts is in the checks now
  if ($keep) { $results.attempt = $keep } else { $results.Remove('attempt') }
  @{ meta = $meta; results = $results; facts = $side }
}
