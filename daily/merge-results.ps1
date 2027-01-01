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

# The data of two versions of a patch's page, $Ours and $Theirs, which both come from $Base, as one: @{ meta; results; facts }.
# Each is @{ version; meta; results }: the version of the .patch file, patch.json and results.json. "facts" says whose run of
# the patch's own tests counts ('Ours' or 'Theirs'). Throws when a person has to decide. For each check:
# - what only one side changed is taken from it;
# - when one side has another version of the patch, the other side's results are for the old version and say nothing about it;
# - a check that couldn't run never replaces a result, and otherwise the newer run counts, passed or not;
# - when both sides judged the same run anew, the one that didn't pass counts.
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
    $won[$k] = $patch ?? (Get-Side (& $both $Base) (& $both $Ours) (& $both $Theirs)) ?? $(
      $o, $t = (Get-Published $Ours.meta $Ours.results $k), (Get-Published $Theirs.meta $Theirs.results $k)
      $okOurs, $okTheirs = ($Ours.results.gates.$k ?? $Ours.meta.gates.$k).ok, ($Theirs.results.gates.$k ?? $Theirs.meta.gates.$k).ok
      if (-not $o -or -not $t) { if ($o) { 'Ours' } else { 'Theirs' } }
      elseif (($o.patch_version -eq $version) -ne ($t.patch_version -eq $version)) { if ($o.patch_version -eq $version) { 'Ours' } else { 'Theirs' } }
      elseif (($null -eq $okOurs) -ne ($null -eq $okTheirs)) { if ($null -eq $okOurs) { 'Theirs' } else { 'Ours' } }
      elseif (-not $o.ran -or -not $t.ran) { if ($t.ran) { 'Theirs' } elseif ($o.ran) { 'Ours' } elseif ($okTheirs -eq $false) { 'Theirs' } else { 'Ours' } }
      elseif (Test-Newer $o $t) { 'Ours' } elseif (Test-Newer $t $o) { 'Theirs' }
      elseif ($okTheirs -eq $false) { 'Theirs' } else { 'Ours' })
    foreach ($pair in @($meta, 'meta'), @($results, 'results')) {
      $value = $sides[$won[$k]][$pair[1]].gates.$k
      if ($null -eq $value) { $pair[0].gates.Remove($k) } else { $pair[0].gates[$k] = $value }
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
  if ($keep) { $results.attempt = $keep } else { $results.Remove('attempt') }
  @{ meta = $meta; results = $results; facts = $side }
}
