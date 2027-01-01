# Tests daily/speed.ps1, the arithmetic of the performance check, with made-up measurements. Run: pwsh tools/test-speed.ps1
. "$PSScriptRoot/../daily/speed.ps1"
$bad = 0
function Check($what, $got, $want) { if ("$got" -cne "$want") { $script:bad++; "FAIL $what`n     got  $got`n     want $want" } }
# $sides: name -> @(rounds with it off, rounds with it on), each round a list of samples.
function Suite([hashtable]$stories, [string]$unit = 'ms') {
  foreach ($story in $stories.Keys) { foreach ($name in $stories[$story].Keys) { foreach ($side in 0, 1) { foreach ($round in $stories[$story][$name][$side]) {
    [pscustomobject]@{ name = $name; story = $story; unit = $(if ($name -match '::') { 'ms' } else { $unit }); on = [bool]$side; samples = @($round | ForEach-Object { [double]$_ }) } } } } }
}
function Rounds($a, $b, $c) { , @(@(, $a) + @(, $b) + @(, $c)) }
function Item($r, $name) { $i = $r.items | Where-Object { $_.test -like "*($name)" }; "$($i.status), $($i.actual)" }
$same = @((Rounds (8, 8) (8, 8) (8, 8)), (Rounds (8, 8) (8, 8) (8, 8))); $none = Rounds (0, 0) (0, 0) (0, 0)

# The case of 2026-12-31: a stray reading on each side, 2.5 ms against 0.25, and the story's own time as before.
$stray = @((Rounds (0, 0, 0, 0) (0, 0, 0, 0.25) (0, 0, 0, 0)), (Rounds (0, 0, 0, 0) (0, 0, 2.5, 0) (0, 0, 0, 0)))
$r = Compare-Speed css (Suite @{ a_b_html_1 = @{ 'a-b' = $same; 'Document::recalcStyle' = $stray } }) 0.1
Check 'stray reading' (Item $r 'Document::recalcStyle') 'passed, 0.021 ms with it off, 0.208 ms on'
Check 'stray reading: by the time it adds' ([math]::Round($r.worst.ratio, 4)) 1.0234
Check 'stray reading: the earlier way, still a limit' "$([math]::Round($r.byRatio, 2)) $($r.failed)" '2.16 True'
Check 'stray reading: why it still fails' (Get-SpeedText css $r 0.1) 'css 1.2% overall (slowest story a_b_html_1 2.3%), but 216.2% when measurements that are mostly 0 ms count by their ratio'
$many = @{ a_html_1 = @{ a = $same; 'Document::recalcStyle' = $stray } }; foreach ($n in 1..100) { $many["s${n}_html_1"] = @{ "s$n" = $same } }
$r = Compare-Speed css (Suite $many) 0.1
Check 'stray reading in a whole suite' "$($r.failed) $(Get-SpeedText css $r 0.1)" 'False css 0% overall (slowest story a_html_1 2.3%)'

# Real slowdowns.
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @((Rounds (2, 2) (2, 2) (2, 2)), (Rounds (3, 3) (3, 3) (3, 3))) } }) 0.1
Check 'a side measurement that took longer' "$(Item $r 'X::y') $($r.failed)" 'slower, 50% True'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @($none, (Rounds (3, 3) (3, 3) (3, 3))) } }) 0.1
Check 'work that only happens with the feature on' "$(Item $r 'X::y') $($r.failed)" 'slower, 0 ms with it off, 3 ms on True'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @($none, (Rounds (9, 0, 0) (0, 9, 0) (0, 0, 9))) } }) 0.1
Check 'in one sample of three, but much' "$(Item $r 'X::y') $($r.failed)" 'slower, 0 ms with it off, 3 ms on True'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = @($same[0], (Rounds (9, 9) (9, 9) (9, 9))) } }) 0.1
Check 'the story itself' "$(Item $r a) $($r.failed)" 'slower, 12.5% True'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = @((Rounds (100, 100) (100, 100) (100, 100)), (Rounds (80, 80) (80, 80) (80, 80))) } } 'runs/s') 0.1
Check 'a rate: lower is slower' "$(Item $r a) $($r.failed)" 'slower, 25% True'

$n = Get-SpeedNumbers blink_perf.css (Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'Document::recalcStyle' = $stray } }) 0.1)
Check 'as numbers' ($n | ConvertTo-Json -Compress) '{"suite":"blink_perf.css","percent":1.2,"story":"a_html_1","story_percent":2.3}'

# The rest.
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @((Rounds (3, 3) (3, 3) (3, 3)), $none) } }) 0.1
Check 'work that the feature saves' "$(Item $r 'X::y') $($r.failed)" 'passed, 3 ms with it off, 0 ms on False'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @($none, $none) } }) 0.1
Check '0 everywhere: not listed' @($r.items).Count 1
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @($none, (Rounds (3, 3) (3, 3) (3, 3))) } } 'runs/s') 0.1
Check 'a rate has no time to compare with: listed' (Item $r 'X::y') 'passed, 0 ms with it off, 3 ms on'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same; 'X::y' = @((Rounds (2, 2) (2, 2) (2, 2)), (Rounds (2, 2) (2, 2) (20, 20))) } }) 0.1
Check 'one odd round of three' "$(Item $r 'X::y') $($r.failed)" 'passed, 0% False'
Check 'no measurements' ($null -eq (Compare-Speed css @() 0.1)) True
Check 'measured on one side only' ($null -eq (Compare-Speed css (Suite @{ a_html_1 = @{ a = @($same[0], @()) } }) 0.1)) True

# Stories without a number.
$two = @{ a_html_1 = @{ a = $same }; b_html_1 = @{ b = @($same[0], @()) } }
$r = Compare-Speed css (Suite $two) 0.1 @('b_html_1')
Check 'a number only with the feature off' "$($r.failed) $(@($r.items | Where-Object status -eq 'failed').test) $(Get-SpeedText css $r 0.1)" 'True css/b_html_1 css 0% overall (slowest story a_html_1 0%), but no number with the feature on: b_html_1'
$two.b_html_1.b = @(@(), $same[0]); $r = Compare-Speed css (Suite $two) 0.1
Check 'only with it on' "$($r.failed) $(@($r.items | Where-Object status -eq 'skipped').test)" 'False css/b_html_1'
$r = Compare-Speed css (Suite @{ a_html_1 = @{ a = $same } }) 0.1 @('c_html_1', 'c_html_1', 'a_html_1')
Check 'on neither side, and one round of a story that has others' "$($r.failed) $(@($r.items | ForEach-Object { "$($_.test) $($_.status)" }) -join ', ') $(Get-SpeedText css $r 0.1)" 'False css/a_html_1 (a) passed, css/c_html_1 skipped css 0% overall (slowest story a_html_1 0%), not measured: c_html_1'

# Files as the benchmark writes them.
$d = Join-Path ([IO.Path]::GetTempPath()) "speed-test-$PID"
try {
  New-Item -ItemType Directory -Force "$d/artifacts/run_1/a_html_1", "$d/artifacts/run_1/b_html_1" | Out-Null
  Set-Content "$d/artifacts/run_1/a_html_1/measurements.json" '{ "measurements": { "a": { "unit": "ms", "samples": [1, 2.5] }, "X::y": { "unit": "ms", "samples": [0.0, 0] } } }'
  Set-Content "$d/artifacts/run_1/b_html_1/measurements.json" '{ "measurements": { "b": { "unit": "ms", "samples": [] } } }'
  Check 'files' ((Read-Speed $d | ForEach-Object { "$($_.story) $($_.name) $($_.unit) $($_.samples -join '+')" }) -join ', ') 'a_html_1 a ms 1+2.5, a_html_1 X::y ms 0+0'
  Check 'files: none' @(Read-Speed "$d/none").Count 0
  Set-Content "$d/log" @'
[ RUN      ] blink_perf.css/a.html
[       OK ] blink_perf.css/a.html (512 ms)
[ RUN      ] blink_perf.css/b.html
[       OK ] blink_perf.css/b.html (512 ms)
[ RUN      ] blink_perf.css/long-list.html
[  FAILED  ] blink_perf.css/long-list.html (900000 ms)
[ RUN      ] blink_perf.css/c.html
== Skipping story: crbug.com/1 ==
[  SKIPPED ] blink_perf.css/c.html (0 ms)
[  FAILED  ] 1 test, listed below:
[  FAILED  ]  blink_perf.css/long-list.html
'@
  Check 'the log: what gave no number' "$(Read-NoNumber $d "$d/log")" 'b_html_1 long_list_html_1'
  Set-Content "$d/empty" '' -NoNewline; Check 'the log: empty' @(Read-NoNumber $d "$d/empty").Count 0
  Check 'the log: none' @(Read-NoNumber $d "$d/nolog").Count 0
} finally { Remove-Item -Recurse -Force $d }
if ($bad) { "$bad failed."; exit 1 }
'All passed.'
