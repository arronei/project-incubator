# What gates.ps1's performance check makes of the measurements of one blink_perf suite. Tests: tools/test-speed.ps1.
#
# Each story has its own time (or a rate), and often side measurements: the time spent in one part of Chromium, such as
# Document::recalcStyle, while the story ran. Some of those are 0 ms in nearly every sample. One stray reading of 2.5 ms, compared with
# another stray one, then shows a story as many times slower whose own time didn't change (seen 2026-12-31: 871%).
# So a side measurement that's 0 in most samples, on either side, is compared by the time it adds to its story: 0.1 ms more in a story of
# 8 ms is 1.3%. Nothing is left out, and work that only happens with the feature on, which has no ratio, counts this way too.
# The suite also still fails when it's too slow counted the earlier way, by the ratio of whatever wasn't 0: this never excuses a suite.

function Median($values) { $v = @($values | Sort-Object); if ($v.Count % 2) { $v[[int][math]::Floor($v.Count / 2)] } else { ($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2 } }
function Get-Mean($values) { ($values | Measure-Object -Average).Average }
# A story's own measurement has its name: complex-content in complex_content_html_1. Everything else is a side measurement.
function Test-OwnTime([string]$Story, [string]$Name) { ($Story -replace '\W', '_').StartsWith("$($Name -replace '\W', '_')_") }
function Get-GeoMean($ratios) { [math]::Exp((Get-Mean @($ratios | ForEach-Object { [math]::Log($_) }))) }

# One run's measurements. Each story writes artifacts/<run>/<story>/measurements.json: { measurements: { name: { unit, samples } } }.
function Read-Speed([string]$Dir) {
  foreach ($file in Get-ChildItem $Dir -Recurse -Filter measurements.json -ErrorAction Ignore) {
    foreach ($m in (Get-Content $file.FullName -Raw | ConvertFrom-Json).measurements.PSObject.Properties) {
      if (@($m.Value.samples).Count) { [pscustomobject]@{ name = $m.Name; story = $file.Directory.Name; unit = $m.Value.unit; samples = @($m.Value.samples | ForEach-Object { [double]$_ }) } }
    }
  }
}

# $Rows: Read-Speed's rows of every round, each with a property "on". Returns nothing without measurements to compare; otherwise items for the results page, overall (what the suite adds up
# to, 0.02 is 2% slower), byRatio (the same, counted the earlier way), worst (the slowest one) and failed.
function Compare-Speed([string]$Suite, $Rows, [double]$Threshold) {
  $stories = [ordered]@{}
  foreach ($r in $Rows) {
    if (-not $stories.Contains($r.story)) { $stories[$r.story] = [ordered]@{} }
    $m = $stories[$r.story][$r.name] ??= @{ unit = $r.unit; off = [Collections.Generic.List[object]]::new(); on = [Collections.Generic.List[object]]::new() }
    $m[$(if ($r.on) { 'on' } else { 'off' })].Add($r.samples)
  }
  $items = [Collections.Generic.List[object]]::new(); $all = [Collections.Generic.List[object]]::new(); $byRatio = [Collections.Generic.List[double]]::new()
  foreach ($story in $stories.Keys) {
    # The story's own time, without the feature: what a side measurement is part of. A rate (runs/s) doesn't say it.
    $own = @($stories[$story].GetEnumerator() | Where-Object { (Test-OwnTime $story $_.Key) -and $_.Value.unit -eq 'ms' -and $_.Value.off.Count })
    $time = if ($own.Count -eq 1) { Median @($own[0].Value.off | ForEach-Object { Get-Mean $_ }) } else { 0 }
    foreach ($name in $stories[$story].Keys) {
      $m = $stories[$story][$name]; if (-not $m.off.Count -or -not $m.on.Count) { continue }
      $off = @($m.off | ForEach-Object { Get-Mean $_ }); $on = @($m.on | ForEach-Object { Get-Mean $_ })
      $better = $m.unit -match '/s|score'   # higher is better for rates and scores
      $old = $null; $some = @($on | Where-Object { $_ }), @($off | Where-Object { $_ })
      if ($some[0].Count -and $some[1].Count) { $old = (Median $some[0]) / (Median $some[1]); if ($better) { $old = 1 / $old }; $byRatio.Add($old) }
      $rare = -not (Test-OwnTime $story $name) -and @($m.off, $m.on | Where-Object { $s = @($_ | ForEach-Object { $_ }); @($s | Where-Object { -not $_ }).Count * 2 -gt $s.Count }).Count
      if ($rare) {
        $a = Get-Mean $off; $b = Get-Mean $on
        if (-not $a -and -not $b) { continue }   # 0 everywhere: nothing was measured
        $actual = "$([math]::Round($a, 3)) ms with it off, $([math]::Round($b, 3)) ms on"; $reason = '0 ms in most samples, so it''s compared by the time it adds to its story.'
        # Without a time to compare with (a rate, runs/s), it counts by its ratio when it has one, and is only listed otherwise.
        $ratio = if ($time) { [math]::Max(0.01, ($time + $b - $a) / $time) } else { $reason = '0 ms in most samples.'; $old }
      } elseif ($null -eq $old) { continue }
      else {
        $ratio = $old; if ((Median $on) -and (Median $off)) { $ratio = (Median $on) / (Median $off); if ($better) { $ratio = 1 / $ratio } }
        $actual = "$([math]::Round(($ratio - 1) * 100, 1))%"; $reason = $null
      }
      if ($ratio) { $all.Add([pscustomobject]@{ story = $story; ratio = $ratio }) }
      $items.Add([ordered]@{ test = "$Suite/$story ($name)"; status = $(if ($ratio -and $ratio - 1 -gt $Threshold) { 'slower' } else { 'passed' }); actual = $actual; reason = $reason; log = $null })
    }
  }
  if (-not $all.Count) { return }
  $overall = (Get-GeoMean $all.ratio) - 1; $earlier = if ($byRatio.Count) { (Get-GeoMean $byRatio) - 1 } else { 0 }
  [pscustomobject]@{ items = $items; overall = $overall; byRatio = $earlier; worst = $all | Sort-Object ratio -Descending | Select-Object -First 1
                     failed = $overall -gt $Threshold -or $earlier -gt $Threshold }
}
# One suite's part of the check's summary.
function Get-SpeedText([string]$Suite, $Result, [double]$Threshold) {
  "$Suite $([math]::Round($Result.overall * 100, 1))% overall (slowest story $($Result.worst.story) $([math]::Round(($Result.worst.ratio - 1) * 100, 1))%)" +
    $(if ($Result.failed -and $Result.overall -le $Threshold) { ", but $([math]::Round($Result.byRatio * 100, 1))% when measurements that are mostly 0 ms count by their ratio" })
}
# The same as numbers, for the health page: how much slower in percent, below 0 is faster.
function Get-SpeedNumbers([string]$Suite, $Result) {
  [ordered]@{ suite = $Suite; percent = [math]::Round($Result.overall * 100, 1); story = $Result.worst.story; story_percent = [math]::Round(($Result.worst.ratio - 1) * 100, 1) }
}
