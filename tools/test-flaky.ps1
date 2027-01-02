# Tests the flaky test rules (daily/flaky.ps1) and the scripts that use them, with a stand-in for Chromium's test runner
# (tools/test-flaky/run_web_tests.py). No Chromium needed. Run: pwsh tools/test-flaky.ps1
$ErrorActionPreference = 'Stop'
$inc = Split-Path $PSScriptRoot
$root = Join-Path ([IO.Path]::GetTempPath()) "incubator-test-flaky-$PID"
$script:bad = 0; $script:count = 0
function Check($what, $got, $want) {
  $script:count++
  if ("$got" -cne "$want") { $script:bad++; Write-Host "FAIL $what`n     got  $got`n     want $want" }
}
function Write-Text($path, $text) { New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null; [IO.File]::WriteAllText($path, $text) }
function Q { git @args 2>&1 | Out-Null; if ($LASTEXITCODE) { throw "git $args failed" } }

. "$inc/daily/flaky.ps1"
. "$inc/daily/patch-code.ps1"
# 1. The rules on their own.
function M($failed, $runs, $sig = 'FAIL: a', [bool]$crashed) { [pscustomobject]@{ runs = $runs; failed = $failed; signatures = @(if ($failed) { $sig }); crashed = $crashed; times = @{ $sig = $failed } } }
Check 'same rate, plain too' (Get-FlakyVerdict (M 5 100) (M 5 100) (M 5 100)) 'flaky'
Check 'same rate, no plain build' (Get-FlakyVerdict (M 5 100) (M 5 100) $null) 'needs plain'
Check 'steady in plain Chromium, 100 runs' (Get-FlakyVerdict (M 5 100) (M 5 100) (M 0 100)) 'undecided'
Check 'steady in plain Chromium, 300 runs' (Get-FlakyVerdict (M 15 300) (M 15 300) (M 0 300)) 'less steady'
Check 'much worse with the patch' (Get-FlakyVerdict (M 31 100) (M 4 100) (M 4 100)) 'less steady'
Check 'never fails without the patch' (Get-FlakyVerdict (M 10 100) (M 0 100) (M 0 100)) 'less steady'
Check 'one failure, none without' (Get-FlakyVerdict (M 1 100) (M 0 100) (M 0 100)) 'undecided'
Check 'too few failures without the patch' (Get-FlakyVerdict (M 2 100) (M 2 100) (M 2 100)) 'undecided'
Check 'a bit worse isn''t excused' (Get-FlakyVerdict (M 18 100) (M 10 100) (M 10 100)) 'undecided'
Check 'better with the patch' (Get-FlakyVerdict (M 3 100) (M 20 100) (M 20 100)) 'flaky'
Check 'a different failure' (Get-FlakyVerdict (M 5 100 'FAIL: b') (M 5 100) (M 5 100)) 'less steady'
# T: how often it failed in each way. A way that the feature-off side doesn't show has to be as common in plain Chromium.
function T($runs, [hashtable]$times) { [pscustomobject]@{ runs = $runs; failed = ($times.Values | Measure-Object -Sum).Sum; signatures = @($times.Keys); crashed = $false; times = $times } }
Check 'rare way, in plain Chromium too' (Get-FlakyVerdict (T 300 @{ a = 140; b = 2 }) (T 300 @{ a = 157 }) (T 300 @{ a = 104; b = 4 })) 'flaky'
Check 'rare way, only with the patch' (Get-FlakyVerdict (T 300 @{ a = 140; b = 2 }) (T 300 @{ a = 157 }) (T 300 @{ a = 108 })) 'less steady'
Check 'rare way, no plain build' (Get-FlakyVerdict (T 300 @{ a = 140; b = 2 }) (T 300 @{ a = 157 }) $null) 'less steady'
Check 'new way, clearly more often than with the feature off' (Get-FlakyVerdict (T 300 @{ a = 120; b = 18 }) (T 300 @{ a = 138 }) (T 300 @{ a = 129; b = 9 })) 'less steady'
Check 'one of two ways in plain Chromium' (Get-FlakyVerdict (T 300 @{ a = 140; b = 2; c = 1 }) (T 300 @{ a = 157 }) (T 300 @{ a = 104; b = 4 })) 'less steady'
Check 'common way that''s rare in plain Chromium, 300 runs' (Get-FlakyVerdict (T 300 @{ a = 40; b = 100 }) (T 300 @{ a = 157 }) (T 300 @{ a = 104; b = 4 })) 'less steady'
Check 'common way that''s rare in plain Chromium, 100 runs' (Get-FlakyVerdict (T 100 @{ a = 30; b = 12 }) (T 100 @{ a = 45 }) (T 100 @{ a = 35; b = 4 })) 'less steady'
$m = Measure-Records @([pscustomobject]@{ runs = 25; failed = 12; failures = 'a', 'b' }, [pscustomobject]@{ runs = 25; failed = 9; failures = @('a') }) -On
Check 'records: the most with the feature on' "$($m.runs) $($m.failed) $($m.times.a) $($m.times.b)" '50 21 21 12'
$m = Measure-Records @([pscustomobject]@{ runs = 25; failed = 12; failures = 'a', 'b' }, [pscustomobject]@{ runs = 25; failed = 9; failures = @('a') })
Check 'records: the least on the other sides' "$($m.runs) $($m.failed) $($m.times.a) $($m.times.b)" '50 21 2 1'
$m = Measure-Records @([pscustomobject]@{ runs = 25; failed = 12; failures = 'a', 'b'; times = [pscustomobject]@{ a = 11; b = 1 } }) -On
Check 'records: how often each way, when known' "$($m.times.a) $($m.times.b)" '11 1'
$leak = { param($g) [pscustomobject]@{ leak = $true; grown = $g } }
Check 'records: what leaks left' ((Get-Left @((& $leak @{ b = 1; a = 2 }), (& $leak @{ a = 2; b = 1 }), (& $leak @{}), [pscustomobject]@{ leak = $false })).left | ForEach-Object { "$($_.times) x $($_.amounts)" }) '2 x a=2 b=1 1 x not known'
Check 'records: none, and a crash' "$((Measure-Records $null).runs) $((Measure-Records @([pscustomobject]@{ runs = 25; failed = 1; failures = @('CRASH: x') })).crashed)" '0 True'
$cx = 'CRASH: content/a.cc, line 12: DCHECK failed: x.'; $cy = 'CRASH: content/a.cc, line 40: DCHECK failed: x.'; $time = 'TIMEOUT: test timed out'
Check 'crash without the patch too' (Get-FlakyVerdict (M 5 100 $cx $true) (M 5 100 $cx $true) (M 5 100 $cx $true)) 'crashes in Chromium'
Check 'crash, no plain build' (Get-FlakyVerdict (M 100 100 $cx $true) (M 100 100 $cx $true) $null) 'crash'
Check 'crash, not in plain Chromium' (Get-FlakyVerdict (M 100 100 $cx $true) (M 100 100 $cx $true) (M 0 100)) 'crash'
Check 'crash, somewhere else in plain Chromium' (Get-FlakyVerdict (M 5 100 $cx $true) (M 5 100 $cx $true) (M 5 100 $cy $true)) 'crash'
function C($runs, [hashtable]$times) { $t = T $runs $times; $t.crashed = [bool]@($times.Keys -match '^CRASH').Count; $t }
foreach ($vague in 'CRASH', 'CRASH: x', 'CRASH: content/a.cc, line ?: DCHECK failed: x.', 'CRASH: content/a.h, line 12: DCHECK failed: x.', 'CRASH: base/a.cc, line 12: Check failed: x.', 'CRASH: third_party/blink/renderer/platform/wtf/a.cc, line 1: x', 'CRASH: content/a.cc, line 12:') {
  Check "crash that doesn't say enough: $vague" (Get-FlakyVerdict (M 100 100 $vague $true) (M 100 100 $vague $true) (M 100 100 $vague $true)) 'crash' }
Check 'crash or timeout, the same everywhere' (Get-FlakyVerdict (C 300 @{ $cx = 240; $time = 60 }) (C 300 @{ $cx = 240; $time = 60 }) (C 300 @{ $cx = 240; $time = 60 })) 'crashes in Chromium'
Check 'crash or timeout, no timeouts in plain Chromium' (Get-FlakyVerdict (C 300 @{ $cx = 285; $time = 15 }) (C 300 @{ $cx = 285; $time = 15 }) (C 300 @{ $cx = 300 })) 'crashes in Chromium'
Check 'crash or timeout, a timeout only with the feature on' (Get-FlakyVerdict (C 1000 @{ $cx = 998; $time = 2 }) (C 1000 @{ $cx = 1000 }) (C 1000 @{ $cx = 1000 })) 'crash'
Check 'crash or timeout, more timeouts with the feature on' (Get-FlakyVerdict (C 300 @{ $cx = 240; $time = 60 }) (C 300 @{ $cx = 285; $time = 15 }) (C 300 @{ $cx = 300 })) 'crash'
Check 'crash or timeout, more crashes with the feature on' (Get-FlakyVerdict (C 300 @{ $cx = 285; $time = 15 }) (C 300 @{ $cx = 240; $time = 60 }) (C 300 @{ $cx = 300 })) 'crash'
Check 'crash, more often than in plain Chromium, also with the feature off' (Get-FlakyVerdict (C 300 @{ $cx = 300 }) (C 300 @{ $cx = 300 }) (C 300 @{ $cx = 200; $time = 100 })) 'crash'
Check 'crash, and a second one with the feature on' (Get-FlakyVerdict (C 300 @{ $cx = 299; $cy = 1 }) (C 300 @{ $cx = 300 }) (C 300 @{ $cx = 300 })) 'crash'
Check 'crash, and one without a place' (Get-FlakyVerdict (C 300 @{ $cx = 299; CRASH = 1 }) (C 300 @{ $cx = 300; }) (C 300 @{ $cx = 300 })) 'crash'
Check 'crash, too close to say' (Get-FlakyVerdict (C 100 @{ $cx = 50 }) (C 100 @{ $cx = 50 }) (C 100 @{ $cx = 45 })) 'undecided'
Check 'crash, still too close' (Get-FlakyVerdict (C 1000 @{ $cx = 500 }) (C 1000 @{ $cx = 500 }) (C 1000 @{ $cx = 440 })) 'crash'
Check 'crash, seen too rarely in plain Chromium' (Get-FlakyVerdict (C 1000 @{ $cx = 4 }) (C 1000 @{ $cx = 4 }) (C 1000 @{ $cx = 2 })) 'crash'
Check 'crash, place unknown' (Get-FlakyVerdict (M 5 100 'CRASH' $true) (M 5 100 'CRASH' $true) (M 5 100 'CRASH' $true)) 'crash'
Check 'leak without the patch too' (Get-FlakyVerdict (M 5 100 'LEAK: leak detected' $true) (M 5 100 'LEAK: leak detected' $true) (M 5 100 'LEAK: leak detected' $true)) 'crash'
# With Chromium's record at hand, a leak may be excused. Each case changes one thing.
function L($leaks, $runs, $what = 'numberOfLiveNodes', $failed = $leaks) { [pscustomobject]@{ runs = $runs; failed = $failed; signatures = @(if ($leaks) { 'LEAK: leak detected' }); crashed = $leaks -gt 0; leaks = $leaks; leaked = @(if ($leaks) { $what }) } }
function Record($failed, $runs, $other, $otherRuns) { [pscustomobject]@{ days = 14; leak = @{ failed = $failed; runs = $runs }; other = @{ failed = $other; runs = $otherRuns } } }
$seen = { Record 348 1209 0 579 }
Check 'leak: with proof from Chromium' (Get-FlakyVerdict (L 93 100) (L 93 100) $null $seen) 'leaks in Chromium'
Check 'leak: no proof asked for' (Get-FlakyVerdict (L 93 100) (L 93 100) $null) 'crash'
Check 'leak: Chromium''s record can''t be read' (Get-FlakyVerdict (L 93 100) (L 93 100) $null { $null }) 'crash'
Check 'leak: never in Chromium' (Get-FlakyVerdict (L 93 100) (L 93 100) $null { Record 0 1209 0 579 }) 'crash'
Check 'leak: too rare in Chromium' (Get-FlakyVerdict (L 93 100) (L 93 100) $null { Record 2 1209 0 579 }) 'crash'
Check 'leak: fails there without the leak check too' (Get-FlakyVerdict (L 93 100) (L 93 100) $null { Record 348 1209 170 579 }) 'crash'
Check 'leak: nothing to compare with there' (Get-FlakyVerdict (L 93 100) (L 93 100) $null { Record 348 1209 0 0 }) 'crash'
Check 'leak: only with the patch' (Get-FlakyVerdict (L 30 100) (L 0 100) $null { throw 'asked' }) 'crash'
Check 'leak: more often with the patch' (Get-FlakyVerdict (L 60 100) (L 30 100) $null { throw 'asked' }) 'crash'
Check 'leak: too few without the patch, 100 runs' (Get-FlakyVerdict (L 1 100) (L 0 100) $null { throw 'asked' }) 'undecided'
Check 'leak: too few without the patch, 300 runs' (Get-FlakyVerdict (L 2 300) (L 2 300) $null { throw 'asked' }) 'crash'
Check 'leak: something else leaks with the patch' (Get-FlakyVerdict (L 93 100 'numberOfLiveNodes', 'numberOfLiveFrames') (L 93 100) $null $seen) 'crash'
Check 'leak: what leaked isn''t known' (Get-FlakyVerdict (L 93 100 @()) (L 93 100 @()) $null $seen) 'crash'
Check 'leak: other failures too' (Get-FlakyVerdict (L 93 100 'numberOfLiveNodes' 94) (L 93 100) $null $seen) 'crash'
Check 'leak: failures without the patch that aren''t leaks' (Get-FlakyVerdict (L 93 300) (L 2 300 'numberOfLiveNodes' 93) $null $seen) 'crash'
# Or plain Chromium shows it here (P: each entry is one run's leaks, how many more of what). Each case changes one thing.
function P($runs, [hashtable[]]$grown, $failed = $grown.Count) { [pscustomobject]@{ runs = $runs; failed = $failed; signatures = @('LEAK: leak detected'); crashed = $true; leaks = $grown.Count; leaked = @($grown.Keys | Sort-Object -Unique); grown = $grown } }
$never = { Record 0 1209 0 579 }; $doc = @{ numberOfLiveDocuments = 1; numberOfLiveFrames = 1 }; $two = @{ numberOfLiveDocuments = 2; numberOfLiveFrames = 1 }
$all = P 100 (, $doc * 100)
Check 'plain leak: the same' (Get-FlakyVerdict $all $all $null $never $all) 'leaks in plain Chromium'
Check 'plain leak: Chromium''s record can''t be read' (Get-FlakyVerdict $all $all $null { $null } $all) 'leaks in plain Chromium'
Check 'plain leak: Chromium''s own proof comes first' (Get-FlakyVerdict $all $all $null $seen (P 100 @() 0)) 'leaks in Chromium'
Check 'plain leak: other features on too' (Get-FlakyVerdict $all $all $null $null $all) 'crash'
Check 'plain leak: no runs there' (Get-FlakyVerdict $all $all $null $never (P 0 @() 0)) 'crash'
Check 'plain leak: not there' (Get-FlakyVerdict $all $all $null $never (P 100 @() 0)) 'crash'
Check 'plain leak: fails there in another way' (Get-FlakyVerdict $all $all $null $never (P 100 @() 100)) 'crash'
Check 'plain leak: only with the patch''s code' (Get-FlakyVerdict (P 100 (, $two * 100)) (P 100 (, $two * 100)) $null $never (P 100 (, $two * 60))) 'crash'
Check 'plain leak: only with the feature' (Get-FlakyVerdict $all (P 100 @() 0) $null $never $all) 'crash'
foreach ($n in @(100, 'undecided'), @(300, 'undecided'), @(1000, 'crash')) {
  Check "plain leak: one more document each time, $($n[0])" (Get-FlakyVerdict (P $n[0] (, $two * $n[0])) (P $n[0] (, $two * $n[0])) $null $never (P $n[0] (, $doc * $n[0]))) $n[1]
  $some = [int]($n[0] * .2); $on = P $n[0] ((, $two * $some) + (, $doc * ($n[0] - $some)))
  Check "plain leak: one more document in a fifth of the runs, $($n[0])" (Get-FlakyVerdict $on $on $null $never (P $n[0] (, $doc * $n[0]))) $n[1]
}
Check 'plain leak: something else too' (Get-FlakyVerdict (P 1000 (, @{ numberOfLiveNodes = 5; numberOfLiveDocuments = 1 } * 1000)) (P 1000 (, @{ numberOfLiveNodes = 5; numberOfLiveDocuments = 1 } * 1000)) $null $never (P 1000 (, @{ numberOfLiveNodes = 5 } * 1000))) 'crash'
Check 'plain leak: less than there' (Get-FlakyVerdict $all $all $null $never (P 100 (, $two * 100))) 'leaks in plain Chromium'
Check 'plain leak: amounts not known' (Get-FlakyVerdict (P 100 (, @{} * 100)) $all $null $never $all) 'crash'
Check 'plain leak: a crash too' (Get-FlakyVerdict (P 100 (, $doc * 99) 100) $all $null $never $all) 'crash'
$vary = { param($k) P 1000 (1..1000 | ForEach-Object { @{ numberOfLiveNodes = 5 + ($_ * $k) % 7 } }) }
Check 'plain leak: amounts that vary' (Get-FlakyVerdict (& $vary 1) (& $vary 1) $null $never (& $vary 3)) 'leaks in plain Chromium'
Check 'leaks only' "$(Test-LeakOnly @('LEAK: leak detected')) $(Test-LeakOnly @('LEAK: leak detected', 'FAIL: a')) $(Test-LeakOnly @())" 'True False False'
Check 'crash, more often' (Get-FlakyVerdict (M 50 100 $cx $true) (M 50 100 $cx $true) (M 5 100 $cx $true)) 'crash'
Check 'not seen again' (Get-FlakyVerdict (M 0 300) (M 0 300) (M 0 300)) 'not seen'
Check 'no runs' (Get-FlakyVerdict (M 0 0) (M 0 0) $null) 'undecided'
Check 'signature' (Get-FailureSignature 'FAIL' "expected 12 but got 3.5 at 0x00ab D:\src\x\foo.cc(12)`nmore") 'FAIL: expected # but got # at # foo.cc(#) more'
$meta = [pscustomobject]@{ flag = 'Foo'; driver_flags = @('--disable-blink-features=Bar', '--enable-blink-features=Foo,Dep', '--other=1') }
$ProposalFeatures = 'HTMLAdditions', 'Foo', 'Other'
Check 'switches on' ((Get-FeatureArgs $meta On) -join ' ') '--enable-blink-features=Foo,Dep --disable-blink-features=Bar --other=1'
Check 'switches off' ((Get-FeatureArgs $meta Off) -join ' ') '--disable-blink-features=Foo,HTMLAdditions,Other,Bar --other=1'
Check 'switches own' ((Get-FeatureArgs $meta Own) -join ' ') '--enable-blink-features=Foo,Dep --disable-blink-features=HTMLAdditions,Other,Bar --other=1'
Check 'switches off, no features read' $(try { $ProposalFeatures = @(); Get-FeatureArgs $meta Off } catch { 'refused' }) 'refused'
Check 'switches, no driver_flags' (@(Get-FeatureArgs ([pscustomobject]@{ flag = 'Foo' }) On) -join '|') '--enable-blink-features=Foo'

# Chromium's test history: what's asked, and how the answer is read.
$asked = "$root/asked.txt"
$start = [Diagnostics.ProcessStartInfo]::new($(if ($IsWindows) { 'python' } else { 'python3' })); $start.RedirectStandardOutput = $start.RedirectStandardInput = $true
foreach ($a in "$PSScriptRoot/test-flaky/test_history.py", $asked) { $start.ArgumentList.Add($a) }
New-Item -ItemType Directory -Force $root | Out-Null
$history = [Diagnostics.Process]::Start($start); $env:INCUBATOR_TEST_HISTORY = "http://127.0.0.1:$($history.StandardOutput.ReadLine())/"
$env:NO_PROXY = "127.0.0.1,$env:NO_PROXY"
$record = Get-LeakRecord 'fast/x/leak-chromium.html'
Check 'history: every page counts, and skipped runs don''t' "$($record.leak.failed)/$($record.leak.runs) $($record.other.failed)/$($record.other.runs)" '30/100 0/100'
Get-LeakRecord 'external/wpt/x/a.html?b:c' | Out-Null
Check 'history: what is asked' ((Get-Content $asked | Sort-Object -Unique) -join '|') ('linux-blink-asan-rel ://\:blink_web_tests!webtest::fast/x#leak-chromium.html |linux-blink-asan-rel ://\:blink_web_tests!webtest::fast/x#leak-chromium.html more|linux-blink-asan-rel ://\:headless_shell_wpt!webtest::external/wpt/x#a.html?b\:c |linux-blink-asan-rel ://\:headless_shell_wpt!webtest::external/wpt/x#a.html?b\:c more|' +
  'linux-blink-leak-rel ://\:blink_web_tests!webtest::fast/x#leak-chromium.html |linux-blink-leak-rel ://\:blink_web_tests!webtest::fast/x#leak-chromium.html more|linux-blink-leak-rel ://\:headless_shell_wpt!webtest::external/wpt/x#a.html?b\:c |linux-blink-leak-rel ://\:headless_shell_wpt!webtest::external/wpt/x#a.html?b\:c more')
Check 'history: the other suite' (Get-LeakRecord 'external/wpt/x/in-the-other-suite.html').leak.runs 100
Check 'history: can''t be read' ($null -eq (Get-LeakRecord 'fast/x/leak-unread.html')) $true

# A browser that couldn't reach the screen as it started. Any other crash or a leak in the same run counts.
$one = "12:00:00 The content_shell process crashed while starting (exit code -6): `n`"b'ERROR Missing X server or `$DISPLAY\nFATAL DCHECK'`"`n12:00:01 "
$other = $one.Replace('Missing X server or $DISPLAY', 'something else'); $died = [pscustomobject]@{ type = 'CRASH'; signature = 'CRASH'; leak = $false }; $fine = [pscustomobject]@{ type = 'PASS' }
foreach ($c in @('one', $one, @($died, $fine), $true), @('two', "$one$one", @($died, $died), $true), @('none', '', @($fine), $false), @('a crash not explained', $one, @($died, $died), $false), @('another reason', $other, @($died), $false),
         @('one of two for another reason', "$other$one", @($died, $died), $false), @('a crash with a place', $one, @([pscustomobject]@{ type = 'CRASH'; signature = 'CRASH: Foo::Bar' }), $false), @('its own check', $one, @([pscustomobject]@{ type = 'CRASH'; signature = 'CRASH: content/web_test/browser/web_test_browser_main_runner.cc, line 3: DCHECK failed' }), $true),
         @('a leak too', $one, @($died, [pscustomobject]@{ type = 'FAIL'; leak = $true }), $false), @('no crash', $one, @($fine), $false)) { Check "no screen: $($c[0])" (Test-OnlyScreenCrashes $c[1] $c[2]) $c[3] }

# 2. gates.ps1 and repeat-flaky.ps1 on a small Chromium and two proposals.
$src = "$root/src"; $w = 'external/wpt/x'
Write-Text "$src/third_party/blink/web_tests/VirtualTestSuites" "[`n  `"a comment`"`n]`n"
Write-Text "$src/third_party/blink/web_tests/TestExpectations" "crbug.com/1 $w/listed-broken.html [ Failure Pass ]`n"
Write-Text "$src/third_party/blink/renderer/platform/runtime_enabled_features.json5" @"
{ data: [
    {
      name: "CSSAdditions",
      status: "experimental",
    },
    {
      name: "Foo",
      status: "experimental",
      implied_by: ["CSSAdditions"],
    },
    {
      name: "Bar",
      status: "experimental",
      implied_by: ["HTMLAdditions"],
    },
    {
      name: "Other",
      implied_by: ["Elsewhere", "JavaScriptAdditions"],
    },
] }
"@
# Chromium's own pattern on 2026-12-30, which reads file.cc(12) only, and a source file that patch one adds lines to.
$runnerText = "FATAL_MESSAGE_RE = re.compile(`n    r'^.*FATAL.*?([a-zA-Z0-9_.]+\.[a-zA-Z0-9_]+\([0-9]+\))\]? (.*)$',`n    re.MULTILINE,`n)`n"; $runnerFile = "$src/third_party/blink/tools/blinkpy/web_tests/models/test_failures.py"
Write-Text $runnerFile $runnerText; Write-Text "$src/content/foo.cc" ((1..40 | ForEach-Object { "line $_`n" }) -join '')
Write-Text "$src/tools/perf/run_benchmark" @"
import json, os, sys
suite, args = sys.argv[1], dict(a.split('=', 1) for a in sys.argv[2:])
on = '--enable-blink-features=' in args['--extra-browser-args']
for story in {'none': [], 'stuck': ['a', 'b-b'], 'gone': ['a', 'b-b']}.get(suite, ['a']):
    print('[ RUN      ] ' + suite + '/' + story + '.html', flush=True)
    if story != 'a' and (suite != 'stuck' or on): continue
    d = args['--output-dir'] + '/artifacts/run_1/' + story.replace('-', '_') + '_html_1'; os.makedirs(d)
    json.dump({'measurements': {'a': {'unit': 'ms', 'samples': [8, 9 if on and suite == 'slow' else 8]}, 'X::y': {'unit': 'ms', 'samples': [0] * 30 + ([0.1] if on else [0])}}}, open(d + '/measurements.json', 'w'))
"@
Copy-Item "$PSScriptRoot/test-flaky/run_web_tests.py" (New-Item -ItemType Directory -Force "$src/third_party/blink/tools")
foreach ($t in 'Default', 'Asan', 'Plain', 'PlainAsan') { New-Item -ItemType Directory -Force "$src/out/$t" | Out-Null }
Write-Text "$src/out/Default/args.gn" "# is_asan = true is in args-asan.gn`nis_debug = false`n"; foreach ($t in 'Asan', 'PlainAsan') { Write-Text "$src/out/$t/args.gn" "is_debug = false`nis_asan = true`n" }
Copy-Item "$PSScriptRoot/test-flaky/run_web_tests.py" "$src/third_party/blink/tools/run_wpt_tests.py"
$end = if ($IsWindows) { '.exe' } else { '' }
foreach ($t in 'Default', 'Asan', 'Plain', 'PlainAsan') { foreach ($p in 'headless_shell', 'chromedriver') { Write-Text "$src/out/$t/$p$end" '' } }
Write-Text "$src/third_party/blink/web_tests/TestLists/content_shell.filter" "# kept in content_shell`nwpt_internal/*`n$w/slow.html  # a comment`n"
Write-Text "$src/third_party/blink/web_tests/TestLists/chrome.filter" "$w/listed*`n"
Write-Text "$src/.gitignore" "out/`n"
Q -C $src init -q -b main; Q -C $src config user.email t@example.com; Q -C $src config user.name t; Q -C $src add -A; Q -C $src commit -q -m base
Q -C $src update-ref refs/remotes/origin/main HEAD
$base = git -C $src rev-parse HEAD
Write-Text "$src/content/foo.cc" ((@(1..4) + 'a', 'b', 'c' + @(5..20) + @(22..30) + 'new' + @(32..40) | ForEach-Object { "line $_`n" }) -join '')
Q -C $src commit -q -a -m 'patch one'; Q -C $src commit -q --allow-empty -m 'patch two'
# Lines of a crash, in Chromium without the patches: three lines added after 4, line 21 removed, line 31 rewritten.
Set-CrashTree $src $base
foreach ($c in @(4, '4'), @(5, '?'), @(7, '?'), @(8, '5'), @(23, '20'), @(24, '22'), @(32, '30'), @(33, '?'), @(34, '32')) { Check "crash line $($c[0])" (Get-BaseLine 'content/foo.cc' $c[0]) $c[1] }
Check 'crash line: a file that a patch adds, or nobody has' (Get-BaseLine 'content/none.cc' 3) '?'
Check 'crash: what it says' "$((Get-CrashMessage 'D:\x\src\content\foo.cc(15): DCHECK failed: a.').Values | Sort-Object)|$((Get-CrashMessage 'content\foo.cc:15: a.' -Plain).line)|$(Get-CrashMessage 'test timed out')" '12 content/foo.cc DCHECK failed: a.|15|'
Write-Text "$root/bin/vpython3" "#!/bin/sh`nexec python3 `"`$@`"`n"
if ($IsWindows) { Write-Text "$root/bin/vpython3.cmd" "@python %*`r`n" } else { chmod +x "$root/bin/vpython3" }
$env:PATH = "$root/bin$([IO.Path]::PathSeparator)$env:PATH"
$repo = "$root/CSS-Additions"
New-Item -ItemType Directory -Force "$src/third_party/blink/web_tests/$w", "$src/third_party/blink/web_tests/wpt_internal/one", "$src/third_party/blink/web_tests/wpt_internal/two" | Out-Null
foreach ($n in 'one', 'two') {
  Write-Text "$repo/$n/README.md" "# The $n proposal`n"; Write-Text "$repo/$n/spec/index.html" 'spec'
  Write-Text "$repo/$n/patch/$n.patch" "diff --git a/f b/f`n--- a/f`n+++ b/f`n@@ -1 +1 @@`n-a`n+$n`n"
  Write-Text "$repo/$n/patch/patch.json" (@{ flag = 'Foo'; summary = 's'; driver_flags = @(if ($n -eq 'one') { '--disable-blink-features=TestOnly' }); regression_tests = @($w)
    chromium_revision = $base; written = '2026-12-25'; security_review = @{ ok = $true; notes = 'n' } } | ConvertTo-Json)
}
Write-Text "$repo/README.md" "# CSS`n"
Q -C $repo init -q -b main
$often = ('FAIL FAIL PASS FAIL ' * 100).Trim()
function Get-Pattern([int]$percent) { (1..100 | ForEach-Object { if ([math]::Floor($_ * $percent / 100) -gt [math]::Floor(($_ - 1) * $percent / 100)) { 'FAIL' } else { 'PASS' } }) -join ' ' }
$scenario = @{
  _always_off = 'TestOnly'                                                      # proposal one's driver_flags must be on every side
  'wpt_internal/one/good.html' = @{}
  'wpt_internal/one/own-flaky.html' = @{ on = '10%' }
  "$w/pass.html" = @{}
  "$w/broken.html" = @{ on = 'FAIL'; off = 'PASS' }                             # the patch breaks it
  "$w/often-both.html" = @{ on = 'FAIL FAIL FAIL FAIL ' + $often; off = "PASS $often"; plain = $often }   # fails four of four by chance
  "$w/often-patch.html" = @{ on = 'FAIL FAIL FAIL FAIL ' + $often; off = "PASS $often"; plain = 'PASS' }  # but plain Chromium passes
  "$w/close.html" = @{ on = "FAIL PASS $("$(Get-Pattern 50) " * 3)$("$(Get-Pattern 46) " * 9)"; off = "$(Get-Pattern 45) " * 12; plain = "$(Get-Pattern 45) " * 12 }   # 300 runs can't tell
  "$w/broken-everywhere.html" = @{ on = 'FAIL'; off = 'FAIL' }
  "$w/broken-differently.html" = @{ on = 'FAIL'; off = 'FAIL'; message = @{ on = 'red'; off = 'blue'; own = 'red' } }
  "$w/broken-flaky-without.html" = @{ on = 'FAIL'; off = 'FAIL PASS' }           # one failure without the patch isn't an excuse
  "$w/other-patch.html" = @{ on = 'FAIL'; off = 'PASS'; own = 'PASS' }
  "$w/flaky-both.html" = @{ on = 'FAIL PASS PASS PASS PASS PASS PASS PASS PASS PASS FAIL PASS PASS PASS PASS FAIL PASS PASS PASS FAIL PASS'; off = '4%'; plain = '4%' }
  "$w/flaky-with-patch.html" = @{ on = '50%'; off = 'PASS' }
  "$w/slow.html" = @{ on = 'TIMEOUT PASS TIMEOUT PASS TIMEOUT PASS' }
  "$w/crash-once.html" = @{ on = 'CRASH PASS' }
  "$w/leak-once.html" = @{ on = 'LEAK PASS' }
  "$w/leak-chromium.html" = @{ on = 'LEAK'; off = 'PASS LEAK'; plain = 'PASS' }                  # one lucky pass without the patch
  "$w/leak-patch.html" = @{ on = 'LEAK'; off = 'PASS' }
  "$w/leak-here.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'PASS' }                           # but not in Chromium's own leak tests
  "$w/leak-plain.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK' }          # nor there, but plain Chromium shows it here
  "$w/leak-grew.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK' }           # made larger in the results below
  "$w/leak-larger.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK'; leaked = @{ on = @{ numberOfLiveNodes = @(4, 10) }; off = @{ numberOfLiveNodes = @(4, 10) } } }   # one node more
  "$w/leak-unread.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'PASS' }
  'wpt_internal/one/leak-chromium-own.html' = @{ on = 'LEAK' }
  "$w/crash-both.html" = @{ on = 'CRASH'; off = 'CRASH'; plain = 'PASS' }        # the patch's code crashes even with the feature off
  "$w/crash-chromium.html" = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH' }
  "$w/listed-ok.html" = @{ expected = 'FAIL PASS'; on = 'FAIL PASS'; off = 'PASS' }
  "$w/listed-broken.html" = @{ expected = 'FAIL PASS'; on = 'FAIL'; off = 'FAIL PASS' }
  "$w/listed-chance.html" = @{ expected = 'FAIL PASS'; on = 'FAIL FAIL FAIL FAIL FAIL ' + $often; off = "PASS $often"; plain = $often }   # five of five by chance
  "$w/listed-leak.html" = @{ expected = 'FAIL PASS'; on = 'LEAK'; off = 'LEAK'; plain = 'LEAK' }         # leaks in plain Chromium too
  "$w/listed-leak-patch.html" = @{ expected = 'FAIL'; on = 'LEAK'; off = 'FAIL' }                        # leaks only with the patch
  "$w/listed-leak-later.html" = @{ expected = 'FAIL PASS'; on = 'FAIL LEAK PASS'; off = 'FAIL PASS' }    # not in the first run
  "$w/listed-crash-later.html" = @{ expected = 'FAIL PASS'; on = 'FAIL CRASH PASS CRASH'; off = 'FAIL' }       # and none passes with the feature off
  "$w/listed-crash-known.html" = @{ expected = 'CRASH FAIL PASS'; on = 'FAIL CRASH PASS'; off = 'FAIL PASS' }   # Chromium lists the crash
  "$w/listed-fails.html" = @{ expected = 'FAIL PASS'; on = 'FAIL'; off = 'FAIL' }
  "$w/expected-fail.html" = @{ expected = 'FAIL'; on = 'FAIL' }
}
$scenario["$w/flaky-with-patch.html"].on = 'FAIL PASS FAIL PASS PASS FAIL FAIL PASS FAIL FAIL PASS FAIL'
$scenario['wpt_internal/one/own-flaky.html'].on = 'FAIL PASS PASS PASS FAIL PASS'
$env:FAKE_SCENARIO = "$root/scenario.json"
Write-Text $env:FAKE_SCENARIO ($scenario | ConvertTo-Json -Depth 5)
# The scripts write to config/ and data/ beside them, so run a copy.
$copy = "$root/incubator"; New-Item -ItemType Directory $copy | Out-Null
foreach ($d in 'daily', 'config', 'templates', 'tools') { Copy-Item "$inc/$d" $copy -Recurse }
Remove-Item -Recurse "$copy/config/chromium-fixes" -ErrorAction Ignore; $chromiumFixes = @()   # only where a test is about them
Write-Text "$copy/config/flaky-confirmed.json" '{ "entries": [] }'
$gates = & "$copy/daily/gates.ps1" -Proposal one -Repo $repo -Chromium $src -Skip performance
function Status($g, $name) { ($g.items | Where-Object { $_.test -like "*/$name.html" }).status }
foreach ($g in 'regressions', 'memory') {
  $r = $gates[$g]
  Check "$g ok ($($r.detail))" $r.ok $false
  Check "$g broken" (Status $r 'broken') 'failed'
  Check "$g fails often, both" (Status $r 'often-both') 'failed'
  Check "$g broken everywhere" (Status $r 'broken-everywhere') 'known failure'
  Check "$g broken differently" (Status $r 'broken-differently') 'failed'
  Check "$g broken, flaky without" (Status $r 'broken-flaky-without') 'failed'
  Check "$g other patch" (Status $r 'other-patch') 'known failure'
  Check "$g flaky both" (Status $r 'flaky-both') 'unsteady'
  Check "$g flaky with the patch" (Status $r 'flaky-with-patch') 'unsteady'
  Check "$g crash once" (Status $r 'crash-once') 'failed'
  Check "$g leak once" (Status $r 'leak-once') 'failed'
  Check "$g crash both" (Status $r 'crash-both') 'failed'
  Check "$g crash in Chromium" (Status $r 'crash-chromium') 'failed'
  Check "$g listed, passes sometimes" (Status $r 'listed-ok') 'expected failure'
  Check "$g listed, broken by the patch" (Status $r 'listed-broken') 'unsteady'
  Check "$g listed, fails either way" (Status $r 'listed-fails') 'expected failure'
  Check "$g listed, leaks" (('listed-leak', 'listed-leak-patch', 'listed-leak-later' | ForEach-Object { Status $r $_ }) -join ', ') 'failed, failed, failed'
  Check "$g listed, crashes" (('listed-crash-later', 'listed-crash-known' | ForEach-Object { Status $r $_ }) -join ', ') 'failed, expected failure'
  Check "$g expected failure" (Status $r 'expected-fail') 'expected failure'
  Check "$g pass" (Status $r 'pass') 'passed'
}
Check 'works fails on an unsteady own test' $gates.works.ok $false
Check 'works own test' (Status $gates.works 'own-flaky') 'unsteady proposal test'
Check 'works count' "$($gates.works.passed)/$($gates.works.total)" '1/3'
Check 'review' $gates.review.ok $true
$log = @(Get-Content "$env:FAKE_SCENARIO.log")
Check 'feature-off reruns allow retries' (@($log | Where-Object { $_ -match 'feature-off' -and $_ -notmatch '--num-retries=3' }).Count) 0
Check 'attempts recorded' (@(Get-ChildItem "$copy/data/attempts" -Recurse -File).Count) $log.Count
$dir = "$repo/one/patch"
& "$copy/daily/save-results.ps1" -PatchDir $dir -Gates $gates -Revision $base -Ran ([datetime]::UtcNow.ToString('o'))
& "$copy/daily/fill-readme.ps1" -PatchDir $dir -Proposal one -Family CSS
$page = Get-Content "$dir/RESULTS.md" -Raw
Check 'page counts' ($page -match '1 unsteady proposal test\b') $true
Check 'page reason' ($page -match 'flaky-both\.html`: \*\*unsteady\*\* \(FAIL PASS\)\. Failed, then passed when run again') $true

# A wrong patch version, Chromium or date never excuses anything; the right one does.
$items = { @([ordered]@{ test = 't'; status = 'unsteady'; signatures = @('FAIL: a'); recheck = $true }) }
$entry = { param($h) $e = [ordered]@{ test = 't'; build = 'Asan'; platform = Get-TestPlatform; proposal = 'one'; patch_version = 'v'; revision = 'r'; signatures = @('FAIL: a'); expires = '2030-01-01T00:00:00Z'; reason = 'ok' }
  foreach ($k in $h.Keys) { $e[$k] = $h[$k] }; [pscustomobject]$e }
foreach ($c in @(@{}, 'flaky in Chromium'), @(@{ revision = 'q' }, 'unsteady'), @(@{ patch_version = 'q' }, 'unsteady'), @(@{ expires = '2020-01-01T00:00:00Z' }, 'unsteady'),
         @(@{ build = 'Default' }, 'unsteady'), @(@{ signatures = @('FAIL: b') }, 'unsteady'), @(@{ proposal = 'two' }, 'unsteady')) {
  $i = @(& $items); Set-ConfirmedVerdicts $i 'one' 'v' 'Asan' 'r' @(& $entry $c[0]); Check "confirmed list: $($c[0].Keys)" $i[0].status $c[1]
}

# Nor does one for another text of a test that config/test-tree corrects, also in a virtual suite.
New-Item -ItemType Directory "$root/fixes" | Out-Null
Write-Text "$root/fixes/a.diff" "--- a/third_party/blink/web_tests/t`n+++ b/third_party/blink/web_tests/t`n@@ -1 +1 @@`n-a`n+b`n"
$testFixes = $null; $fix = Get-TestFix 'virtual/x/t?1' "$root/fixes"
Check 'corrected test: its text has a name' "$($fix -match '^[0-9a-f]{12}$') $(Get-TestFix t2)" 'True '
foreach ($c in @(@{}, 'unsteady'), @(@{ test_fix = 'other' }, 'unsteady'), @(@{ test_fix = $fix }, 'flaky in Chromium')) {
  $i = @(& $items); Set-ConfirmedVerdicts $i 'one' 'v' 'Asan' 'r' @(& $entry $c[0]); Check "corrected test, confirmed list: $($c[0].Values)" $i[0].status $c[1]
}
$testFixes = $null; Write-Text "$root/fixes/b.diff" "Corrects: u/v.html`n`n--- a/content/test/c.cc`n+++ b/content/test/c.cc`n@@ -1 +1 @@`n-a`n+b`n"
Check 'corrected test browser: the tests it names' "$((Get-TestFix u/v.html "$root/fixes") -match '^[0-9a-f]{12}$') $(Get-TestFix content/test/c.cc)" 'True '
Check 'corrected test browser: not the corrected tests themselves' "$(Test-BrowserFixed 'virtual/y/u/v.html?2') $(Test-BrowserFixed x/t) $(Test-BrowserFixed other.html)" 'True False False'
$testFixes = $null

# A fix for a bug of Chromium in our builds: an entry from before it, or for another text of it, excuses nothing that can be that bug.
New-Item -ItemType Directory "$root/bugs" | Out-Null; $chromiumFixes = $null
Write-Text "$root/bugs/foo.diff" "--- a/content/foo.cc`n+++ b/content/foo.cc`n@@ -1 +1 @@`n-a`n+b`n--- /dev/null`n+++ b/third_party/blink/web_tests/wpt_internal/foo.html`n@@ -0,0 +1 @@`n+a`n"
Write-Text "$root/bugs/keep.diff" "--- a/content/keep.cc`n+++ b/content/keep.cc`n@@ -1 +1 @@`n-a`n+b`n"
Write-Text "$root/bugs/fixes.json" '{ "foo": { "note": "a crash", "crash": "(^|/)foo\\.cc$" }, "keep": { "note": "a leak", "leak": "clipboard" } }'
$bugs = Get-ChromiumFixes "$root/bugs"; $id = @{}; foreach ($b in $bugs) { $id[$b.name] = $b.id }
Check 'Chromium fixes: read' "$($bugs.name -join ',') $(@($bugs.id -match '^\w+@[0-9a-f]{12}$').Count) $($bugs[0].tests)" 'foo,keep 2 wpt_internal/foo.html'
$foo = 'CRASH: content/foo.cc, line 12: DCHECK failed: a.'; $gone = 'LEAK: leak detected'; New-Item -ItemType Directory "$root/bugs/t" | Out-Null
Write-Text "$root/bugs/t/a.html" '<script src="/CLIPBOARD-apis/x.js">'; Write-Text "$root/bugs/t/b.html" 'x'; Write-Text "$root/bugs/t/c.any.js" 'x'
# e's page names a frame, whose script writes to the clipboard; f names only files without it, the shared harness, itself, and one outside.
Write-Text "$root/bugs/t/e.html" '<iframe src="s/frame.html?1">'; Write-Text "$root/bugs/t/s/frame.html" '<script src="../../r/copy.js"></script>'; Write-Text "$root/bugs/r/copy.js" 'navigator.clipboard.write(x)'
Write-Text "$root/bugs/t/f.html" '<script src="/resources/testharness.js"></script><script src="/r/none.js"></script> f.html ../../../outside.js gone.js'
Write-Text "$root/bugs/external/wpt/resources/testharness.js" 'clipboard'; Write-Text "$root/bugs/external/wpt/r/none.js" 'x'; Write-Text "$root/bugs/t/g.window.js" '// META: script=/r/served.js'; Write-Text "$root/bugs/external/wpt/r/served.js" 'clipboard'
foreach ($c in @('its file', 't/b.html', $foo, 'foo'), @('another file', 't/b.html', 'CRASH: content/afoo.cc, line 12: DCHECK failed: a.', ''), @('no crash', 't/b.html', 'FAIL: foo.cc', ''), @('its own test', 'wpt_internal/foo.html', 'FAIL: a', 'foo'),
         @('a leak, by its text', 't/a.html', $gone, 'keep'), @('a leak, by its name', 'clipboard/b.html', $gone, 'keep'), @('another leak', 'virtual/v/t/b.html?x', $gone, ''), @('another leak, .any', 't/c.any.worker.html', $gone, ''), @('a leak through a shared script of its frame', 't/e.html', $gone, 'keep'),
         @('a leak through a script from the root', 't/g.window.html', $gone, 'keep'), @('another leak, with scripts', 't/f.html', $gone, ''), @('a leak in a test that can''t be read', 't/d.html', $gone, 'keep')) {
  Check "Chromium fixes: $($c[0])" "$(@(Get-FixedBugs $c[1] $c[2] "$root/bugs").name)" $c[3] }
foreach ($c in @('a crash from before', $foo, '', 'failed'), @('another text of the fix', $foo, 'foo@000000000000', 'failed'), @('a crash since', $foo, $id.foo, 'known failure'), @('a leak from before', $gone, '', 'failed'), @('a leak since', $gone, $id.keep, 'known failure'),
         @('another crash', 'CRASH: content/bar.cc, line 1: a', '', 'known failure')) {
  $i = [ordered]@{ test = 't'; status = 'failed'; signatures = @($c[1]); recheck = $true; leaked = @{ numberOfLiveNodes = 1 } }
  Set-ConfirmedVerdicts @($i) 'one' 'v' 'Asan' 'r' @(& $entry @{ signatures = @($c[1]); crash = $true; leaked = [pscustomobject]@{ numberOfLiveNodes = 1 }; chromium_fixes = $c[2] }); Check "Chromium fixes, confirmed list: $($c[0])" $i.status $c[3] }
$chromiumFixes = $null; $bugs = Get-ChromiumFixes
Check 'Chromium fixes: each has its entry' "$(@($bugs | Where-Object { -not $_.note -or $_.leak -eq '.' -or $_.crash -eq '.' }).name)" ''
$chromiumFixes = @()

# A leak only up to the kinds and amounts that the repeat runs left in memory.
$log = { "Leak log:`n({`"numberOfLiveDocuments`":[1,$($args[0])],`"numberOfLiveNodes`":[4,18]})" }
foreach ($c in @('the same', @{ numberOfLiveDocuments = 1; numberOfLiveNodes = 14 }, '', 'known failure'), @('less', @{ numberOfLiveDocuments = 1 }, '', 'known failure'),
         @('two documents', @{ numberOfLiveDocuments = 2; numberOfLiveNodes = 14 }, '', 'failed'), @('another kind', @{ numberOfLiveDocuments = 1; numberOfLiveFrames = 1 }, '', 'failed'),
         @('not known', $null, '', 'failed'), @('from an older log', $null, (& $log 2), 'known failure'), @('two documents in an older log', $null, (& $log 3), 'failed'), @('a cut log', $null, (& $log 2).Substring(0, 50), 'failed')) {
  $i = [ordered]@{ test = 't'; status = 'failed'; signatures = @('LEAK: leak detected'); recheck = $true; log = $c[2] }; if ($c[1]) { $i.leaked = $c[1] }
  Set-ConfirmedVerdicts @($i) 'one' 'v' 'Asan' 'r' @(& $entry @{ signatures = @('LEAK: leak detected'); crash = $true; leaked = [pscustomobject]@{ numberOfLiveDocuments = 1; numberOfLiveNodes = 14 } })
  Check "confirmed leak: $($c[0])" "$($i.status) $($i.recheck)" "$($c[3]) $($c[3] -eq 'failed')"
}
Check 'shared leak' "$(Get-SharedLeak ([ordered]@{ a = 2; b = 1; c = 1 }) ([ordered]@{ a = 1; b = 3 }) | ConvertTo-Json -Compress) $($null -eq (Get-SharedLeak $null ([ordered]@{ a = 1 })))" '{"a":1,"b":1} True'
$i = [ordered]@{ test = 't'; status = 'failed'; signatures = @('LEAK: leak detected'); recheck = $true; leaked = @{ numberOfLiveDocuments = 1 } }
Set-ConfirmedVerdicts @($i) 'one' 'v' 'Asan' 'r' @(& $entry @{ signatures = @('LEAK: leak detected'); crash = $true }); Check 'confirmed leak: an entry without amounts' $i.status 'failed'

# 3. Repeat them. One result is made to look like the ones saved before these rules.
$old = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable
$i = $old.gates.regressions.items | Where-Object { $_.test -like '*/flaky-both.html' }
$i.status = 'flaky'; foreach ($k in 'signatures', 'recheck', 'listed', 'crashed_once') { $i.Remove($k) }
foreach ($k in 'summary', 'patch_version') { $old.gates.regressions.Remove($k) }
$i = $old.gates.regressions.items | Where-Object { $_.test -like '*/crash-both.html' }
$i.status = 'known failure'; $i.reason = 'Also fails with the feature turned off in this build, so the patch didn''t cause it.'; $i.actual = 'CRASH CRASH CRASH CRASH'; $i.Remove('signatures')
Write-Text "$dir/results.json" ($old | ConvertTo-Json -Depth 8)
$i = $old.gates.memory.items | Where-Object { $_.test -like '*/leak-grew.html' }
Check 'leak in the results' "$($i.leaked.numberOfLiveNodes)" '5'
$i.leaked.numberOfLiveNodes = 6; Write-Text "$dir/results.json" ($old | ConvertTo-Json -Depth 8)
$suitesBefore = Get-Content "$src/third_party/blink/web_tests/VirtualTestSuites" -Raw
Copy-Item -Recurse $repo "$root/asan-repo"; Copy-Item "$env:FAKE_SCENARIO.counts" "$root/asan-counts"
& "$copy/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos $repo -PlainTarget Plain -OutRoot "$root/repeat" -NoPush | Out-Host
$after = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json
Check 'repeat: flaky both, Default' (Status $after.gates.regressions 'flaky-both') 'flaky in Chromium'
Check 'repeat: flaky both, Asan has no plain build' (Status $after.gates.memory 'flaky-both') 'unsteady'
Check 'repeat: flaky with the patch' (Status $after.gates.regressions 'flaky-with-patch') 'less steady'
Check 'repeat: crash not in plain Chromium' (Status $after.gates.regressions 'crash-both') 'failed'
Check 'repeat: crash in plain Chromium too' (Status $after.gates.regressions 'crash-chromium') 'known failure'
Check 'repeat: no plain Asan build to clear a crash' (Status $after.gates.memory 'crash-chromium') 'failed'
foreach ($g in 'memory', 'regressions') {
  Check "repeat: leaks, $g" (('leak-chromium', 'leak-patch', 'leak-here', 'leak-unread', 'leak-once', 'leak-plain', 'leak-larger' | ForEach-Object { Status $after.gates.$g $_ }) -join ', ') 'known failure, failed, failed, failed, failed, known failure, failed'
}
$leaks = @{}; foreach ($i in $after.gates.memory.items) { $leaks[$i.test -replace '.*/|\.html$'] = $i }
Check 'repeat: a leak that Chromium has too says so' ($leaks.'leak-chromium'.reason -match "^Leaks memory with or without this patch: \d+ of \d+ runs with the feature on, \d+ of \d+ with it off, 0 of \d+ in plain Chromium\. Chromium's own leak tests show it too: it failed in 30 of 100 runs there in the last 14 days, and in 0 of 100 without the leak check\. Checked") $true
Check 'repeat: other leaks say why they count' "$($leaks.'leak-here'.reason -match 'don''t clearly show it: it failed in 0 of 100') $($leaks.'leak-unread'.reason -match 'couldn''t be read') $($leaks.'leak-unread'.recheck) $($leaks.'leak-here'.recheck) $($leaks.'leak-patch'.reason -match "own leak tests")" 'True True True False False'
Check 'repeat: a leak in plain Chromium says so' "$($leaks.'leak-plain'.reason -match '^Leaks memory with or without this patch, and in plain Chromium, where the same things stay in memory: 100 of 100 runs with the feature on, 100 of 100 with it off, 100 of 100 in plain Chromium\. Checked') $($leaks.'leak-larger'.reason -match 'of 1000 runs .*Plain Chromium leaks too, but not shown to be as often and as much')" 'True True'
Check 'repeat: a leak that was larger in the checks counts' "$(Status $after.gates.memory 'leak-grew') $($leaks.'leak-grew'.reason -match 'The checks found more left in memory.*: \d.* in the checks, and here, on both sides, \d')" 'failed True'
foreach ($g in 'memory', 'regressions') { Check "repeat: listed leaks, $g" (('listed-leak', 'listed-leak-patch', 'listed-leak-later' | ForEach-Object { Status $after.gates.$g $_ }) -join ', ') 'known failure, failed, failed' }
Check 'repeat: listed crash not in plain Chromium' "$(Status $after.gates.regressions 'listed-crash-later') $(Status $after.gates.memory 'listed-crash-later')" 'failed failed'
Check 'repeat: own leak never excused' (Status $after.gates.works 'leak-chromium-own') 'failed'
$i = $after.gates.regressions.items | Where-Object { $_.test -like '*/close.html' }
Check 'repeat: 1,000 runs settle what 300 can''t' "$($i.status) $($i.reason -match '^Fails now and then with or without this patch: 4\d\d of 1000 runs with the feature on, 4\d\d of 1000 with it off, 4\d\d of 1000 in plain Chromium')" 'flaky in Chromium True'
Check 'repeat: no more than 300 without plain Chromium' (($after.gates.memory.items | Where-Object { $_.test -like '*/close.html' }).reason -match 'of 300 runs') $true
Check 'repeat: broken stays failed' (Status $after.gates.regressions 'broken') 'failed'
Check 'repeat: failed every time by chance' "$(Status $after.gates.regressions 'often-both') $(Status $after.gates.regressions 'often-patch')" 'flaky in Chromium failed'
Check 'repeat: failed every time, no plain Asan build' (Status $after.gates.memory 'often-both') 'failed'
Check 'repeat: a failure in another way, or off by default, stays failed' "$(Status $after.gates.regressions 'broken-differently') $(Status $after.gates.regressions 'broken-flaky-without')" 'failed failed'
Check 'repeat: listed, broken by the patch' (Status $after.gates.regressions 'listed-broken') 'less steady'
Check 'repeat: listed, failed five times by chance' "$(Status $gates.regressions 'listed-chance'), $(Status $after.gates.regressions 'listed-chance'), $(Status $after.gates.memory 'listed-chance')" 'unsteady, flaky in Chromium, unsteady'
Check 'repeat: own test never excused' (Status $after.gates.works 'own-flaky') 'unsteady proposal test'
Check 'repeat: timeouts run alone too' (($after.gates.regressions.items | Where-Object { $_.test -like '*/slow.html' }).reason -match 'One test at a time: \d+ of 25 failed with the feature on, 0 of 25 with it off\.') $true
Check 'repeat: old summary kept' ($after.gates.regressions.detail -match "^\d+ tests ran as expected, \d+ didn't:") $true
Check 'repeat: gate' $after.gates.regressions.ok $false
Check 'repeat: detail' ($after.gates.regressions.detail -match '4 are flaky in Chromium with or without the patch') $true
Check 'suites file restored' (Get-Content "$src/third_party/blink/web_tests/VirtualTestSuites" -Raw) $suitesBefore
$list = @(Read-Confirmed "$copy/config/flaky-confirmed.json")
Check 'confirmed list' (($list | ForEach-Object { "$($_.test -replace '.*/') $($_.build) $($_.revision -eq $base)" }) -join ', ') 'close.html Default True, crash-chromium.html Default True, flaky-both.html Default True, leak-chromium.html Asan True, leak-chromium.html Default True, leak-grew.html Asan True, leak-grew.html Default True, leak-plain.html Asan True, leak-plain.html Default True, listed-chance.html Default True, listed-leak.html Asan True, listed-leak.html Default True, often-both.html Default True'
Check 'confirmed list: leaks have amounts' (@($list | Where-Object { $_.signatures -match '^LEAK' } | ForEach-Object { $_.leaked.numberOfLiveNodes }) -join ' ') '5 5 5 5 5 5 5 5'
Check 'page after repeat' ((Get-Content "$dir/RESULTS.md" -Raw) -match 'flaky-both\.html`: \*\*flaky in Chromium\*\* \(FAIL PASS\)\. Fails now and then with or without this patch: \d+ of \d+ runs with the feature on, \d+ of \d+ with it off, \d+ of \d+ in plain Chromium\. Checked') $true

# With plain Chromium's ASan build too, the memory check's unsteady tests are compared like the others. The same results as above.
$kept = Get-Content "$env:FAKE_SCENARIO.counts" -Raw; Copy-Item "$root/asan-counts" "$env:FAKE_SCENARIO.counts" -Force
$env:INCUBATOR_ATTEMPTS = "$root/asan-attempts"
$options = @{ Chromium = $src; ProposalRepos = "$root/asan-repo"; PlainTarget = 'Plain'; PlainAsanTarget = 'PlainAsan'; ConfirmedList = "$root/asan-list.json"; OutRoot = "$root/repeat-asan"; NoPush = $true }
Write-Text "$root/asan-list.json" '{ "entries": [] }'; $first = Get-Content "$root/asan-repo/one/patch/results.json" -Raw
$out = & "$copy/daily/repeat-flaky.ps1" @options -Until (Get-Date) | Out-String
Check 'repeat, no time left: nothing runs, nothing changes' "$((Get-Content "$root/asan-repo/one/patch/results.json" -Raw) -ceq $first)" 'True'
Check 'repeat, no time left: says so' "$($out -match 'Stopped at \d\d:\d\d, before') $($out -match 'Nothing was settled')" 'True True'
& "$copy/daily/repeat-flaky.ps1" @options | Out-Host
$asan = (Get-Content "$root/asan-repo/one/patch/results.json" -Raw | ConvertFrom-Json).gates
Check 'plain ASan: flaky there too' "$(Status $asan.memory 'flaky-both') $(($asan.memory.items | Where-Object { $_.test -like '*/flaky-both.html' }).reason -match 'in plain Chromium\. Checked')" 'flaky in Chromium True'
Check 'plain ASan: 1,000 runs' "$(Status $asan.memory 'close') $(($asan.memory.items | Where-Object { $_.test -like '*/close.html' }).reason -match 'of 1000 in plain Chromium')" 'flaky in Chromium True'
$i = $asan.memory.items | Where-Object { $_.test -like '*/listed-chance.html' }
Check 'plain ASan: listed, failed five times by chance' "$($i.status) $($i.reason -match '^Failed on every try in the checks, so it counts\.') $($i.recheck) $(Status $asan.regressions 'listed-chance')" 'unsteady True False flaky in Chromium'
Check 'plain ASan: crashes always count' "$(Status $asan.memory 'crash-chromium') $(Status $asan.memory 'crash-both') $(Status $asan.regressions 'crash-chromium')" 'failed failed known failure'
Check 'plain ASan: failed on every try' "$(Status $asan.memory 'often-both') $(Status $asan.memory 'broken')" 'failed failed'
Check 'plain ASan: worse with the patch, or its own test' "$(Status $asan.memory 'flaky-with-patch') $(Status $asan.memory 'listed-broken') $(Status $asan.memory 'own-flaky')" 'less steady less steady unsteady proposal test'
Check 'plain ASan: leaks as before' (('leak-chromium', 'leak-patch', 'leak-here', 'leak-plain', 'leak-larger' | ForEach-Object { Status $asan.memory $_ }) -join ', ') 'known failure, failed, failed, known failure, failed'
$ran = @(Get-Content "$env:FAKE_SCENARIO.log" | Where-Object { $_ -match '"PlainAsan"' }); $suitesNow = Get-Content "$root/repeat-asan/turns/*-PlainAsan.json" -Raw
Check 'plain ASan: as many at a time as out\Asan, and no leaked, own or Default test there' "$($ran.Count -gt 0) $(@($ran | Where-Object { $_ -notmatch '--child-processes=\d' }).Count) $([bool]($suitesNow -match 'leak-|own-flaky|listed-chance'))" 'True 0 False'
$ran = Get-Content "$env:FAKE_SCENARIO.log" | Group-Object { "$([regex]::Match($_, '"-t", "(\w+)"').Groups[1].Value) $($_ -match '"--timeout-ms=48000"')" } | ForEach-Object Name | Sort-Object
Check 'time limit: longer in ASan builds only' ($ran -join ', ') 'Asan True, Default False, Plain False, PlainAsan True'
Check 'plain ASan: its runs have their own name in the records' ([bool]@(Get-ChildItem $env:INCUBATOR_ATTEMPTS -Recurse -Filter '*-PlainAsan-repeat-plain*' | Where-Object { (Get-Content $_ -TotalCount 1) -match '"build":"plain-asan"' }).Count) True

# A crash in out/Default compared with our own build without patches, which has the same debug checks: the same line of Chromium's code, not only the same words.
& {
  $scene = Get-Content $env:FAKE_SCENARIO -Raw; $repo = "$root/crash-repo"; $x = 'external/wpt/crash'; $here = 'CRASH: content/foo.cc, line 12: DCHECK failed: a == b (# vs. #).'
  $cases = [ordered]@{   # results on each side, what the checks saw, and what's expected
    same = @{ on = 'TIMEOUT CRASH'; off = 'TIMEOUT CRASH'; plain = 'CRASH' }, @($time, $here), 'known failure'
    'timeout-off' = @{ on = 'CRASH'; off = 'TIMEOUT CRASH'; plain = 'CRASH' }, @($time, $here), 'known failure'
    'timeout-never' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH' }, @($time, $here), 'failed'
    'timeout-on' = @{ on = 'TIMEOUT CRASH'; off = 'CRASH'; plain = 'CRASH' }, @($time, $here), 'failed'
    'other-line' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH'; line = @{ on = 30; off = 30 } }, @($here), 'failed'
    'patch-line' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH'; line = @{ on = 6; off = 6; plain = 6 } }, @($here), 'failed'
    'other-words' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH'; says = @{ on = 'DCHECK failed: c.' } }, @($here), 'failed'
    'one-other' = @{ on = 'CRASH FAIL CRASH'; off = 'CRASH'; plain = 'CRASH' }, @($here), 'failed'
    'only-ours' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'PASS' }, @($here), 'failed'
    'no-words' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH'; site = $null }, @($here), 'failed'
    header = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH'; site = 'content/foo.h' }, @($here), 'failed'
    gone = @{ on = 'PASS'; off = 'PASS'; plain = 'CRASH' }, @($here), 'failed'
    'seen-bare' = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH' }, @('CRASH'), 'failed'
  }
  $scenario = @{}; foreach ($n in $cases.Keys) { $scenario["$x/$n.html"] = $cases[$n][0] }
  Write-Text $env:FAKE_SCENARIO ($scenario | ConvertTo-Json -Depth 5); Remove-Item "$env:FAKE_SCENARIO.counts"
  Copy-Item -Recurse "$root/asan-repo" $repo; New-Item -ItemType Directory -Force "$src/out/PlainAsanOwn" | Out-Null
  Write-Text "$src/out/PlainAsanOwn/plain.json" '{ "own": true }'; Copy-Item "$src/out/PlainAsan/args.gn" "$src/out/PlainAsanOwn"
  $file = "$repo/one/patch/results.json"; $version = Get-PatchVersion "$repo/one/patch/one.patch"
  $items = @(foreach ($n in $cases.Keys) { @{ test = "$x/$n.html"; status = 'failed'; expected = 'CRASH FAIL'; actual = 'TIMEOUT CRASH'; signatures = $cases[$n][1]; crashed_once = $true; recheck = $false } })
  $write = { Write-Text $file (@{ gates = @{ regressions = @{ ok = $false; chromium_revision = $base; patch_version = $version; items = $items }; memory = @{ ok = $false; chromium_revision = $base; patch_version = $version; items = $items } } } | ConvertTo-Json -Depth 8) }
  $repeat = { & "$copy/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos $repo -PlainTarget Plain -PlainAsanTarget $args[0] -ConfirmedList "$root/crash-list.json" -OutRoot "$root/repeat-crash" -NoPush | Out-String }
  & $write; $was = Get-Content $file -Raw; $out = & $repeat 'PlainAsan'
  Check 'crash compared: not with Google''s build, which has no debug checks' "$($out -match 'Nothing to check') $((Get-Content $file -Raw) -ceq $was)" 'True True'
  & $repeat 'PlainAsanOwn' | Out-Host; $after = (Get-Content $file -Raw | ConvertFrom-Json).gates
  foreach ($n in $cases.Keys) { Check "crash compared: $n" (Status $after.regressions $n) $cases[$n][2] }
  Check 'crash compared: never in the memory check' (@($after.memory.items.status | Select-Object -Unique) -join ',') 'failed'
  Check 'crash compared: why' (@($after.regressions.items | Where-Object { $_.test -like '*/same.html' }).reason -match '^Crashes at the same line of Chromium''s code, with the same message, without our patches: 100 of 100 runs') True
  Check 'crash compared: once for each run of the checks' ((& $repeat 'PlainAsanOwn') -match 'Nothing to check') True
  Check 'crash compared: Chromium''s runner has its own text back' ((Get-Content $runnerFile -Raw) -ceq $runnerText) True
  # Killed halfway: the changed line stays, the next run has it too and then puts Chromium's own back, and so does the next build.
  $isOurs = { ((Get-Content $runnerFile -Raw) -cne $runnerText) }; Push-Location $src
  $kill = { Write-Text "$root/killed.ps1" ". '$inc/daily/web-tests.ps1'; Set-Location '$src'; Use-CrashMessages { Set-Content '$root/started' x; Start-Sleep 100 }"; Remove-Item "$root/started" -ErrorAction Ignore
    $p = Start-Process pwsh -PassThru -ArgumentList '-NoProfile', '-File', "$root/killed.ps1"; while (-not (Test-Path "$root/started")) { Start-Sleep -Milliseconds 200 }; $p.Kill(); $p.WaitForExit() }
  . "$inc/daily/web-tests.ps1"; & $kill; $left = & $isOurs; $during = Use-CrashMessages { & $isOurs }
  Check 'killed run: the next one still reads crashes, and puts it back' "$left $during $(& $isOurs)" 'True True False'
  & $kill; $left = & $isOurs; python3 "$inc/tools/stack-tree.py" switch HEAD | Out-Null
  Check 'killed run: the next build isn''t stopped' "$left $LASTEXITCODE $(& $isOurs)" 'True 0 False'
  & $kill; Add-Content $runnerFile 'mine'; $out = python3 "$inc/tools/stack-tree.py" switch HEAD 2>&1 | Out-String
  Check 'killed run: someone''s own change still stops it' "$LASTEXITCODE $($out -match 'uncommitted changes') $((Get-Content $runnerFile -Raw) -match 'mine')" '1 True True'
  git checkout -q -- $runnerFile; Pop-Location
  # As often with the feature on as off, and clearly less often in plain Chromium: still flaky, and the page says so.
  Write-Text $env:FAKE_SCENARIO (@{ "$x/lower.html" = @{ on = '50%'; off = '50%'; plain = '20%' }; "$x/equal.html" = @{ on = '50%'; off = '50%'; plain = '50%' }; "$x/browser.html" = @{ on = '50%'; off = '50%'; plain = '50%' } } | ConvertTo-Json -Depth 5)
  Write-Text "$copy/config/test-tree/zz.diff" "Corrects: $x/browser.html`n"   # the third one is corrected in the test browser
  $items = @(foreach ($n in 'lower', 'equal', 'browser') { @{ test = "$x/$n.html"; status = 'unsteady'; expected = 'PASS'; actual = 'FAIL PASS'; signatures = @(); recheck = $true } })
  Write-Text $file (@{ gates = @{ regressions = @{ ok = $false; chromium_revision = $base; patch_version = $version; items = $items } } } | ConvertTo-Json -Depth 8)
  Copy-Item "$root/crash-list.json" "$root/crash-list.kept"; & $repeat 'PlainAsanOwn' | Out-Host; Copy-Item "$root/crash-list.kept" "$root/crash-list.json" -Force
  $after = (Get-Content $file -Raw | ConvertFrom-Json).gates.regressions.items
  Check 'flaky: says when plain Chromium does better' (@(foreach ($n in 'lower', 'equal') { $r = ($after | Where-Object { $_.test -like "*/$n.html" }).reason; "$($r -match '^Fails now and then') $($r -match 'less often in plain Chromium')" }) -join ', ') 'True True, True False'
  $r = $after | Where-Object { $_.test -like '*/browser.html' }
  Check 'flaky: corrected in our test browser only, so never excused' "$($r.status) $($r.recheck) $($r.reason -match 'so they can''t be compared, and it counts') $([bool]((Get-Content "$root/repeat-crash/turns/*-Plain*.json" -Raw) -match 'browser\.html'))" 'unsteady False True False'
  Remove-Item "$copy/config/test-tree/zz.diff"
  $list = Read-Confirmed "$root/crash-list.json"
  foreach ($c in @('the same again', @($time, $here), 'known failure'), @('at another line', @($here.Replace('12', '13')), 'failed'), @('and another one', @($here, 'CRASH'), 'failed'), @('and a leak', @($here, 'LEAK: leak detected'), 'failed')) {
    $i = [ordered]@{ test = "$x/same.html"; status = 'failed'; signatures = $c[1]; actual = 'CRASH' }
    Set-ConfirmedVerdicts @($i) 'one' $version 'Default' $base $list; Check "crash in the next run: $($c[0])" $i.status $c[2] }
  # A fix for a bug of Chromium in our builds: only a build without patches that has the same fix can excuse a failure like that.
  New-Item -ItemType Directory "$copy/config/chromium-fixes" | Out-Null; Copy-Item "$root/bugs/*.*" "$copy/config/chromium-fixes"
  Write-Text $env:FAKE_SCENARIO (@{ "$x/same.html" = @{ on = 'CRASH'; off = 'CRASH'; plain = 'CRASH' }; "$x/copies.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK' }; "$x/other.html" = @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK' } } | ConvertTo-Json -Depth 5)
  Write-Text "$src/third_party/blink/web_tests/$x/copies.html" 'navigator.clipboard.write()'; Write-Text "$src/third_party/blink/web_tests/$x/other.html" 'x'
  $gate = { param($items) @{ ok = $false; chromium_revision = $base; patch_version = $version; items = @($items) } }
  foreach ($has in $false, $true) {
    Write-Text "$src/out/PlainAsanOwn/plain.json" (@{ own = $true; chromium_fixes = @(if ($has) { $id.foo }) } | ConvertTo-Json); Write-Text "$root/crash-list.json" '{ "entries": [] }'
    $crash = @{ test = "$x/same.html"; status = 'failed'; actual = 'CRASH'; signatures = @($here); crashed_once = $true }
    $leaks = foreach ($n in 'copies', 'other') { @{ test = "$x/$n.html"; status = 'failed'; actual = 'LEAK'; signatures = @('LEAK: leak detected'); recheck = $true; leaked = @{ numberOfLiveNodes = 5 } } }
    Write-Text $file (@{ gates = @{ regressions = & $gate $crash; memory = & $gate $leaks } } | ConvertTo-Json -Depth 8)
    & $repeat 'PlainAsanOwn' | Out-Host; $after = (Get-Content $file -Raw | ConvertFrom-Json).gates; $i = $after.regressions.items[0]
    Check "Chromium fixes, repeated: a crash, $($has ? 'the other build has the fix too' : 'the other build has no fix')" "$($i.status) $($i.reason -match 'our test builds have a fix for')" $($has ? 'known failure False' : 'failed True')
    Check 'Chromium fixes, repeated: leaks' "$(Status $after.memory 'copies') $(($after.memory.items | Where-Object test -like '*/copies.html').reason -match 'our test builds have a fix for') $(Status $after.memory 'other')" 'failed True known failure'
    Check 'Chromium fixes, repeated: the list' ((Read-Confirmed "$root/crash-list.json" | ForEach-Object { "$($_.test -replace '.*/') $($_.chromium_fixes)" }) -join ', ') "other.html $($id.keep)$(if ($has) { ", same.html $($id.foo)" })"
  }
  Remove-Item -Recurse "$copy/config/chromium-fixes"
  Write-Text $env:FAKE_SCENARIO $scene
}
[IO.File]::WriteAllText("$env:FAKE_SCENARIO.counts", $kept); $env:INCUBATOR_ATTEMPTS = $null

# With WebDriver: the same verdicts, every test in exactly one browser, and never a comparison between two.
& {
. "$inc/daily/web-tests.ps1"; $env:INCUBATOR_WEBDRIVER = '1'; Push-Location $src
Remove-Item "$env:FAKE_SCENARIO.counts"
$flags = @(Get-FeatureArgs (Get-Content "$root/asan-repo/one/patch/patch.json" -Raw | ConvertFrom-Json) 'On' | ForEach-Object { "--additional-driver-flag=$_" })
$web = "$root/web"; $said = Invoke-TestRunner Default $web @('--num-retries=3'; $flags) @($w, 'wpt_internal/one'); $res = "$web/layout-test-results"
$all = Read-Attempts "$res/run_histories.json"; $items = @{}; foreach ($i in & "$inc/daily/web-test-items.ps1" -Dir $res -Chromium $src) { $items[$i.test -replace '.*/'] = $i }
Check 'WebDriver: every test ran, once' "$($all.Count) $($items.Count) $(@($items.Values.actual | Where-Object { -not $_ }).Count)" "$($scenario.Keys.Count - 1) $($scenario.Keys.Count - 1) 0"
Check 'WebDriver: Chromium''s lists stay in content_shell' (@($all.Keys | Where-Object { -not $all[$_][0].runner } | ForEach-Object { $_ -replace '.*/' } | Sort-Object) -join ' ') `
  (@($scenario.Keys | Where-Object { $_ -match '^wpt_internal/|/(listed.*|slow)\.html$' } | ForEach-Object { $_ -replace '.*/' } | Sort-Object) -join ' ')
Check 'WebDriver: statuses' (('pass.html', 'broken.html', 'flaky-both.html', 'crash-once.html', 'leak-once.html', 'expected-fail.html', 'good.html', 'slow.html' | ForEach-Object { $items[$_].status }) -join ', ') 'passed, failed, unsteady, failed, failed, expected failure, passed, unsteady'
Check 'WebDriver: a leak has its kind and amounts' "$($items['leak-once.html'].signatures) $($items['leak-once.html'].leaked.numberOfLiveNodes) $($items['leak-once.html'].actual) $($items['leak-once.html'].log)" "LEAK: leak detected 5 FAIL PASS Leak log:`n({`"numberOfLiveNodes`":[4,9]})"
Check 'WebDriver: a crash whose place isn''t known' "$($all["$w/crash-once.html"][0].signature)" 'CRASH'
Check 'WebDriver: each attempt has its own message' "$($all["$w/broken.html"].Count) $($all["$w/broken.html"][3].signature)" '4 FAIL: [FAIL] it works at # after # ms'
Check 'WebDriver: summary' ($said.Trim().Split("`n")[-1] -match "^\d+ tests ran as expected, \d+ didn't:$") $true
Check 'WebDriver: only tests that aren''t for it' (Invoke-TestRunner Default $web @('--num-retries=0'; $flags) @('wpt_internal/one/good.html')).Trim().Split("`n")[-1] 'All 1 tests ran as expected.'
Check 'WebDriver: only tests that are' (Invoke-TestRunner Default $web @('--num-retries=0'; $flags) @("$w/pass.html")).Trim().Split("`n")[-1] 'All 1 tests ran as expected.'
$env:FAKE_NO_RESULTS = '1'; Check 'WebDriver: no results count as not run' $(try { Invoke-TestRunner Default $web $flags @("$w/pass.html"); 'ran' } catch { "$_" -replace ':.*' }) "run_wpt_tests didn't run to the end (no full_results.json)"; $env:FAKE_NO_RESULTS = $null
$seen = @(Get-Content "$env:FAKE_SCENARIO.log").Count
foreach ($t in 'Default', 'Asan') { [void](Invoke-TestRunner $t $web @('--num-retries=0'; $flags) @("$w/pass.html", 'wpt_internal/one/good.html')) }
Check 'WebDriver: longer in ASan builds only, in both browsers' (@(Get-Content "$env:FAKE_SCENARIO.log" | Select-Object -Skip $seen | ForEach-Object { [regex]::Match($_, '--timeout[-=\w]*').Value }) -join ',') ',,--timeout-multiplier=5,--timeout-ms=48000'
Remove-Item "$src/out/Plain/headless_shell$end"
Check 'WebDriver: a build without headless_shell stays in content_shell' "$(Test-WebDriver Default) $(Test-WebDriver Plain)" 'True False'
Pop-Location
$webRepo = "$root/web-repo"; Copy-Item -Recurse "$root/asan-repo" $webRepo; Write-Text "$webRepo/one/patch/results.json" $first; Remove-Item "$env:FAKE_SCENARIO.counts"
$options.ProposalRepos = $webRepo; $options.OutRoot = "$root/repeat-web"; $options.Remove('PlainAsanTarget'); $env:INCUBATOR_ATTEMPTS = "$root/web-attempts"
& "$copy/daily/repeat-flaky.ps1" @options | Out-Host
$i = (Get-Content "$webRepo/one/patch/results.json" -Raw | ConvertFrom-Json).gates.regressions.items | Where-Object { $_.test -like '*/flaky-both.html' }
Check 'WebDriver: plain Chromium in another browser clears nothing' "$($i.status) $($i.recheck) $($i.reason -match 'Not yet compared with plain Chromium') $($i.reason -match 'in plain Chromium\.')" 'unsteady True True False'
$env:INCUBATOR_WEBDRIVER = $null; $env:INCUBATOR_ATTEMPTS = $null
}
Write-Text "$src/out/Plain/headless_shell$end" ''; [IO.File]::WriteAllText("$env:FAKE_SCENARIO.counts", $kept)
# What a page shows of a failed listing: the lines that differ, not the start of a long output.
& {
  $dir = "$root/excerpt"; Write-Text "$dir/full_results.json" '{ "tests": { "list.html": { "expected": "PASS", "actual": "FAIL", "is_unexpected": true }, "long.html": { "expected": "PASS", "actual": "FAIL", "is_unexpected": true }, "none.html": { "expected": "PASS", "actual": "FAIL", "is_unexpected": true } } }'
  foreach ($t in 'list', 'long', 'none') { Write-Text "$dir/$t-actual.txt" (@(1..30 | ForEach-Object { "line $_" }) -join "`n") }
  Write-Text "$dir/list-diff.txt" "--- a`n+++ b`n@@ -1,3 +1,3 @@`n same`n-old`n-`n+new: 1`n"
  Write-Text "$dir/long-diff.txt" (@('--- a', '+++ b') + @(1..50 | ForEach-Object { "+n$_" }) -join "`n")
  $log = @{}; foreach ($i in & "$inc/daily/web-test-items.ps1" -Dir $dir -Chromium $src) { $log[$i.test] = $i.log }
  Check 'excerpt: the lines that differ' (($log.'list.html' -split "`n" | Select-Object -Skip 1) -join '|') '-old|+new: 1'
  Check 'excerpt: at most 40' "$(($log.'long.html' -split "`n").Count) $($log.'long.html' -match 'and 10 more lines$')" '42 True'
  Check 'excerpt: no difference file' (($log.'none.html' -split "`n")[0, 1] -join '|') 'Test output:|line 1'
}
Write-Text "$root/userns1" "1`n"; Write-Text "$root/userns0" "0`n"
& { . "$inc/daily/web-tests.ps1"; Check 'no sandbox, only where Linux forbids it' "$(Test-NoSandbox "$root/userns1") $(Test-NoSandbox "$root/userns0") $(Test-NoSandbox "$root/none")" "$IsLinux False False" }
# A leak that's larger when another test ran before it in the same browser, as in the checks.
Check 'neighbours' "$(Get-Neighbours @(foreach ($n in 'a/9', 'a/1', 'a/3?x/y', 'a/b/2', 'a/5', 'a/7') { @{ test = $n; status = $(if ($n -eq 'a/7') { 'skipped' } else { 'passed' }) } }) 'a/3?x/y' 1 1) | $(Get-Neighbours @() 'a/1')" 'a/1 a/3?x/y a/5 | a/1'
Check 'larger leak' (Get-LargerLeak ([ordered]@{ a = 2; b = 1 }) ([ordered]@{ a = 1; b = 3; c = 1 }) | ConvertTo-Json -Compress) '{"a":2,"b":3,"c":1}'
& {
  $scenarioWas = $env:FAKE_SCENARIO; $env:FAKE_SCENARIO = "$root/near.json"; $env:INCUBATOR_ATTEMPTS = "$root/near-attempts"
  $n = 'external/wpt/near'; $five = @{ numberOfLiveNodes = @(4, 9) }; $six = @{ numberOfLiveNodes = @(4, 10) }; $seven = @{ numberOfLiveNodes = @(4, 11) }
  $leak = { @{ on = 'LEAK'; off = 'LEAK'; plain = 'LEAK'; leaked = @{ on = $five; off = $five; plain = $five }; after = $args[0] } }
  Write-Text $env:FAKE_SCENARIO (@{ "$n/a.html" = @{}; "$n/both.html" = & $leak @{ on = $six; plain = $six }; "$n/c.html" = @{}; "$n/patch.html" = & $leak @{ on = $six }; "$n/q.html" = @{}; "$n/rest.html" = & $leak @{ on = $six; plain = $six } } | ConvertTo-Json -Depth 8)
  $r = Get-Content "$root/asan-repo/one/patch/results.json" -Raw | ConvertFrom-Json -AsHashtable; $r.Remove('attempt'); foreach ($g in 'works', 'memory') { $r.gates.Remove($g) }
  $item = { @{ test = "$n/$($args[0]).html"; status = $(if ($args[1]) { 'failed' } else { 'passed' }); recheck = [bool]$args[1]; signatures = @(if ($args[1]) { 'LEAK: leak detected' }); actual = 'x'; leaked = $(if ($args[1]) { @{ numberOfLiveNodes = $args[1] } }) } }
  $r.gates.regressions.items = @((& $item a), (& $item both 6), (& $item c), (& $item patch 6), (& $item q), (& $item rest 7))
  $r.gates.regressions.patch_version = Get-PatchVersion "$root/asan-repo/one/patch/one.patch"
  Copy-Item -Recurse "$root/asan-repo" "$root/near-repo"; $file = "$root/near-repo/one/patch/results.json"; $text = $r | ConvertTo-Json -Depth 8
  $go = { param($more) Write-Text $file $text; Write-Text "$root/near-list.json" '{ "entries": [] }'
    & "$copy/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos "$root/near-repo" -ConfirmedList "$root/near-list.json" -OutRoot "$root/repeat-near" -NoPush @more | Out-Host
    $h = @{}; foreach ($i in (Get-Content $file -Raw | ConvertFrom-Json).gates.regressions.items) { $h[$i.test -replace '.*/|\.html$'] = $i }; $h }
  $h = (& $go @{ PlainTarget = 'Plain' }) | Select-Object -Last 1
  Check 'near: excused only where plain Chromium leaves as much' "$($h.both.status), $($h.patch.status), $($h.rest.status)" 'known failure, failed, failed'
  Check 'near: says so' "$($h.both.reason -match 'Among other tests in the same browser, as in the checks, it leaked in 100 of 100 runs with the feature on and in 100 of 100 in plain Chromium, and about as much') $($h.patch.reason -match 'in 300 of 300 .* but not shown .* The checks found more')" 'True True'
  Check 'near: the list has the larger amount only there' ((Read-Confirmed "$root/near-list.json" | ForEach-Object { "$($_.test -replace '.*/') $($_.leaked.numberOfLiveNodes)" }) -join ', ') 'both.html 6, patch.html 5, rest.html 6'
  $log = @(Get-Content "$env:FAKE_SCENARIO.log" | Where-Object { $_ -match 'inc-near' })
  Check 'near: tests in one folder run in turn, in one browser' "$($log.Count -gt 0) $(@($log -match 'fully-parallel').Count) $(@($log -notmatch '--restart-shell-between-tests=never').Count)" 'True 0 0'
  Check 'near: no plain Chromium, nothing excused' ((& $go @{}) | Select-Object -Last 1).both.status 'failed'

  # Failures that the checks saw and the repeats don't: only among other tests, on every side or with the patch alone, or never again.
  $env:FAKE_SCENARIO = "$root/unseen.json"; $pass = @{ on = 'PASS'; off = 'PASS'; plain = 'PASS' }
  $among = { $pass + @{ among = @{ on = $args[0]; off = $args[1]; plain = $args[2] } } }
  Write-Text $env:FAKE_SCENARIO (@{ "$n/a.html" = @{}; "$n/z-crash.html" = & $among '20%' '20%' '20%' | ForEach-Object { $_.among.on = 'CRASH'; $_ }; "$n/ends.html" = & $among '50%' '50%' '50%'; "$n/never.html" = $pass; "$n/ours.html" = & $among '50%' '10%' '10%'; "$n/plain.html" = & $among '50%' '50%' 'PASS' } | ConvertTo-Json -Depth 8)
  $item = { @{ test = "$n/$($args[0]).html"; status = $(if ($args[1]) { 'unsteady' } else { 'passed' }); recheck = [bool]$args[1]; signatures = @(if ($args[1]) { $args[1] }); actual = 'FAIL PASS' } }
  $f = 'FAIL: [FAIL] it works at # after # ms'
  $r.gates.regressions.items = @((& $item a), (& $item z-crash $f), (& $item ends $f), (& $item never $f), (& $item ours $f), (& $item plain $f)); $text = $r | ConvertTo-Json -Depth 8
  $h = (& $go @{ PlainTarget = 'Plain' }) | Select-Object -Last 1
  Check 'near, not seen alone: verdicts' "$($h.ends.status), $($h.ours.status), $($h.plain.status), $($h.never.status), $($h.'z-crash'.status)" 'flaky in Chromium, less steady, less steady, unsteady, failed'
  Check 'near, not seen alone: says so' "$($h.ends.reason -match 'had other tests before it in the same browser') $($h.never.reason -match 'it failed in 0 of 300 runs with the feature on, 0 of 300 with it off and 0 of 300 in plain')" 'True True'
  Check 'near, not seen alone: the list' ((Read-Confirmed "$root/near-list.json" | ForEach-Object { $_.test -replace '.*/' }) -join ', ') 'ends.html'
  $h = (& $go @{}) | Select-Object -Last 1
  Check 'near, not seen alone: nothing excused without plain Chromium' "$($h.ends.status) $(@(Get-Content "$env:FAKE_SCENARIO.log" | Where-Object { $_ -match 'Default' -and $_ -match 'inc-near' }).Count -gt 0)" 'unsteady True'
  $env:FAKE_SCENARIO = $scenarioWas; $env:INCUBATOR_ATTEMPTS = $null
}

# Judged again from the records, without new runs. An older verdict is put back; a test that really is less steady stays so.
$again = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable
$i = $again.gates.regressions.items | Where-Object { $_.test -like '*/flaky-both.html' }
$i.status = 'less steady'; $i.signatures = @((Read-Confirmed "$copy/config/flaky-confirmed.json" | Where-Object { $_.test -like '*/flaky-both.html' }).signatures)   # it had none, as an old result
Write-Text "$dir/results.json" ($again | ConvertTo-Json -Depth 8)
$runs = @(Get-Content "$env:FAKE_SCENARIO.log").Count
$out = & "$copy/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos $repo -Recorded -OutRoot "$root/repeat" -NoPush | Out-String
$judged = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json
Check 'recorded: verdicts' "$(Status $judged.gates.regressions 'flaky-both'), $(Status $judged.gates.regressions 'flaky-with-patch'), $(Status $judged.gates.memory 'flaky-both')" 'flaky in Chromium, less steady, unsteady'
Check 'recorded: no new runs' @(Get-Content "$env:FAKE_SCENARIO.log").Count $runs
Check 'recorded: the same rates' (($judged.gates.regressions.items | Where-Object { $_.test -like '*/flaky-both.html' }).reason -replace 'Checked.*') (($after.gates.regressions.items | Where-Object { $_.test -like '*/flaky-both.html' }).reason -replace 'Checked.*')
Check 'recorded: the rest unchanged' (@($judged.gates.regressions.items.status) -join ' ') (@($after.gates.regressions.items.status) -join ' ')
Check 'recorded: confirmed list' @(Read-Confirmed "$copy/config/flaky-confirmed.json").Count $list.Count

# Every failure that counts for this system is found, also when the last failed run didn't run that check or the page shows another
# system's failure. What another system found is settled there. Judged from the same records, so without new runs.
$hereNow = Get-TestPlatform; $item = $i | ConvertTo-Json -Depth 5; $v = Get-PatchVersion "$dir/one.patch"; $keptMeta = Get-Content "$dir/patch.json" -Raw; $run1 = '2026-12-20T00:00:00Z'; $run2 = '2026-12-21T00:00:00Z'
$fail = { param($more = @{}) $g = [ordered]@{ ok = $false; detail = '5 tests ran as expected, 1 didn''t:'; summary = '5 tests ran as expected, 1 didn''t:'; patch_version = $v; platform = $hereNow; ran = $run1; chromium_revision = $base; items = @($item | ConvertFrom-Json -AsHashtable) }
  foreach ($k in $more.Keys) { $g[$k] = $more[$k] }; $g }
$broken = [ordered]@{ test = "$w/other.html"; status = 'failed'; reason = 'r' }; $hidden = & $fail; $hidden.Remove('ok'); $hidden.Remove('platform')
$also = & $fail @{ items = @($hidden.items + $broken) }
foreach ($c in @(
    @('the last failed run ran only the own tests', @{ attempt = @{ ran = $run2; chromium_revision = $base; gates = @{ works = (& $fail @{ items = @() }) } }; gates = @{ regressions = (& $fail) } }, "True/True $hereNow failed:  passed:  flaky in Chromium"),
    @('the last failed run was of another version', @{ attempt = @{ ran = $run2; chromium_revision = $base; gates = @{ works = (& $fail @{ items = @(); patch_version = 'w' }) } }; gates = @{ regressions = (& $fail) } }, "False/False $hereNow failed:  passed:  less steady"),
    @('found by another system', @{ gates = @{ regressions = (& $fail @{ platform = 'other' }) } }, 'False/False other failed:  passed:  less steady'),
    @('behind another system''s failure', @{ gates = @{ regressions = (& $fail @{ platform = 'other'; items = @($broken); ran = $run2; failed_on = @{ $hereNow = $hidden } }) } }, "False/False other failed:  passed: $hereNow failed"),
    @('behind one, with another failure', @{ gates = @{ regressions = (& $fail @{ platform = 'other'; items = @($broken); ran = $run2; failed_on = @{ $hereNow = $also } }) } }, "False/False other failed: $hereNow passed:  failed / flaky in Chromium failed"),
    @('behind one that passed since', @{ gates = @{ regressions = (& $fail @{ platform = 'other'; items = @($broken); ran = $run2; failed_on = @{ $hereNow = $hidden }; passed_on = @{ other = @{ ran = '2026-12-22T00:00:00Z'; chromium_revision = $base } } }) } }, "True/True $hereNow failed:  passed: other flaky in Chromium"),
    @('behind one that''s settled', @{ gates = @{ regressions = (& $fail @{ platform = 'other'; items = @(@{ test = 'x'; status = 'flaky in Chromium' }); judged = $run2; detail = "5 tests ran. Not settled on $hereNow yet."; failed_on = @{ $hereNow = $hidden } }) } }, "True/True other failed:  passed: $hereNow flaky in Chromium"),
    @('behind one, with a third system', @{ gates = @{ regressions = (& $fail @{ platform = 'other'; items = @(@{ test = 'x'; status = 'flaky in Chromium' }); judged = $run2; detail = "5 tests ran. Not settled on $hereNow and third yet."; failed_on = @{ $hereNow = $hidden; third = @{ ran = $run1 } } }) } }, "False/False other failed: third passed: $hereNow flaky in Chromium"),
    @('behind one, in the last failed run', @{ attempt = @{ ran = $run2; chromium_revision = $base; gates = @{ works = (& $fail @{ items = @() }); regressions = (& $fail @{ platform = 'other'; items = @($broken); failed_on = @{ $hereNow = $hidden } }) } }; gates = @{} }, "False/False other failed:  passed: $hereNow failed"))) {
  Write-Text "$dir/results.json" ($c[1] | ConvertTo-Json -Depth 8); Write-Text "$dir/patch.json" $keptMeta
  $m = $keptMeta | ConvertFrom-Json -AsHashtable; $m.gates.regressions = @{ ok = $false; detail = 'x' }; Write-Text "$dir/patch.json" ($m | ConvertTo-Json -Depth 8)
  & "$copy/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos $repo -Recorded -OutRoot "$root/repeat" -NoPush | Out-Null
  $r = Get-Content "$dir/results.json" -Raw | ConvertFrom-Json -AsHashtable; $g = $r.attempt.gates.regressions ?? $r.gates.regressions; $m = Get-Content "$dir/patch.json" -Raw | ConvertFrom-Json
  Check "finds a failure $($c[0])" "$($g.ok)/$($m.gates.regressions.ok) $($g.platform) failed: $($g.failed_on.Keys | Sort-Object) passed: $($g.passed_on.Keys) $($g.items.status)$(if ($g.failed_on.$hereNow) { " / $($g.failed_on.$hereNow.items.status)" })" $c[2]
}
Write-Text "$dir/results.json" ($judged | ConvertTo-Json -Depth 8); Write-Text "$dir/patch.json" $keptMeta

# 4. Nothing wrong anywhere: no reruns, empty lists, and everything passes.
$clean = [ordered]@{ 'wpt_internal/two/good.html' = @{}; "$w/pass.html" = @{} }
Write-Text $env:FAKE_SCENARIO ($clean | ConvertTo-Json -Depth 5); Remove-Item "$env:FAKE_SCENARIO.log", "$env:FAKE_SCENARIO.counts"
# The performance check: what it runs and how it reads that. The arithmetic has tests of its own, test-speed.ps1.
$file = "$repo/two/patch/patch.json"; $kept = Get-Content $file -Raw
foreach ($c in @(@('good'), 'True good 0% overall (slowest story a_html_1 0%) 2', 'good 0 0'), @(@('good', 'slow'), 'True good 0% overall (slowest story a_html_1 0%); slow 3.1% overall (slowest story a_html_1 6.2%) 4', 'good 0 0, slow 3.1 6.2'), @(@('good', 'none'), ' good 0% overall (slowest story a_html_1 0%); none gave no measurements 2', 'good 0 0'),
  @(@('stuck'), 'False stuck 0% overall (slowest story a_html_1 0%), but no number with the feature on: b_b_html_1 3', 'stuck 0 0'), @(@('gone'), 'True gone 0% overall (slowest story a_html_1 0%), not measured: b_b_html_1 3', 'gone 0 0')) {
  $m = $kept | ConvertFrom-Json -AsHashtable; $m.perf_benchmarks = $c[0]; Write-Text $file ($m | ConvertTo-Json -Depth 8)
  $p = (& "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip works, memory, regressions).performance
  Check "performance: $($c[0])" "$($p.ok) $($p.detail -replace '\. Medians of 3 rounds.*') $($p.items.Count)" $c[1]
  Check "performance: $($c[0]), as numbers" (@($p.suites | ForEach-Object { "$($_.suite) $($_.percent) $($_.story_percent)" }) -join ', ') $c[2]
}
Write-Text $file $kept
$gates = & "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip performance
# The project's new name alone doesn't make another version. Any other difference does.
$named = "diff --git a/x.cc b/x.cc`nindex 11111..22222 100644`n--- a/x.cc`n+++ b/x.cc`n@@ -1 +1,3 @@`n+// Project Incubator: a`n+// (Project`n+// Incubator)`n+int x;`n"
$renamed = $named.Replace('Project Incubator', 'WPI').Replace('(Project', '(Web Platform').Replace('22222', '33333')
Check 'the new name is the same version' (Get-PatchTextVersion ($renamed -split "`n")) (Get-PatchTextVersion ($named -split "`n"))
Check 'other changes are another version' ((Get-PatchTextVersion ($renamed.Replace('int x', 'int WPIx') -split "`n")) -ne (Get-PatchTextVersion ($named.Replace('int x', 'int Project Incubatorx') -split "`n"))) $true
Check 'the new name isn''t new code' (& { . "$PSScriptRoot/../daily/patch-code.ps1"; (Get-PatchCode $renamed) -ceq (Get-PatchCode $named); (Get-PatchCode $renamed.Replace('int x', 'int y')) -ceq (Get-PatchCode $named) } | Join-String -Separator ' ') 'True False'
Check 'version from the published file' $gates.works.patch_version (Get-PatchVersion "$repo/two/patch/two.patch")
foreach ($g in 'works', 'memory', 'regressions') { Check "clean $g ($($gates[$g].detail))" $gates[$g].ok $true }
Check 'clean: one run a gate' (@(Get-Content "$env:FAKE_SCENARIO.log").Count) 3
# Folders are retried, and a gate that names only single tests isn't: one failure there is a failure.
$file = "$repo/two/patch/patch.json"; $saved = Get-Content $file -Raw
Write-Text $env:FAKE_SCENARIO (@{ 'wpt_internal/two/good.html' = @{}; "$w/once.html" = @{ on = 'FAIL PASS'; off = 'PASS' } } | ConvertTo-Json -Depth 5)
$got = foreach ($tests in $w, "$w/once.html") {
  Write-Text $file ($saved | ConvertFrom-Json -AsHashtable | ForEach-Object { $_.regression_tests = @($tests); $_ } | ConvertTo-Json); Remove-Item "$env:FAKE_SCENARIO.counts"
  Status (& "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip performance, memory, works).regressions 'once'
}
Check 'retries: a folder, and a single test' "$got" 'unsteady failed'
Write-Text $file $saved; Write-Text $env:FAKE_SCENARIO ($clean | ConvertTo-Json -Depth 5); Remove-Item "$env:FAKE_SCENARIO.counts"
# A test browser that hangs on exit doesn't hold up the checks, and results that are missing, old or incomplete aren't a pass.
$env:FAKE_HUNG = '300'; $clock = [Diagnostics.Stopwatch]::StartNew()
$g = & "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip performance, memory, regressions
$env:FAKE_HUNG = $null
Check 'hung browser: results kept, no waiting' "$($g.works.ok) $($clock.Elapsed.TotalSeconds -lt 120)" 'True True'
$hung = @(Get-Content "$env:FAKE_SCENARIO.hung" | ForEach-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
Check 'hung browser: it was still running' ($hung.Count -gt 0) $true
$hung | Stop-Process -Force; $hung | Wait-Process -ErrorAction SilentlyContinue   # Windows can't move the folder it runs in
foreach ($k in 'FAKE_INTERRUPTED', 'FAKE_NO_RESULTS') {
  Set-Item "env:$k" '1'
  $g = & "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip performance, memory
  Remove-Item "env:$k"
  foreach ($n in 'works', 'regressions') { Check "$k $n isn't a pass" "$($null -eq $g.$n.ok) $($g.$n.detail -match "Couldn't run.*to the end")" 'True True' }
}
& "$copy/daily/save-results.ps1" -PatchDir "$repo/two/patch" -Gates $gates -Revision $base -Ran ([datetime]::UtcNow.ToString('o'))
Check 'clean: nothing to repeat' (& "$copy/daily/repeat-flaky.ps1" -Proposal two -Chromium $src -ProposalRepos $repo -NoPush) 'Nothing to check: no unsteady tests in the results for this build.'

# A turn in which a browser couldn't reach the screen runs again, but only three times.
$few = ('FAIL' + ' PASS' * 24 + ' ') * 40   # one failure in each turn
foreach ($c in @(1, 'flaky in Chromium', 13), @(9, 'failed', 13)) {
  Write-Text "$copy/config/flaky-confirmed.json" '{ "entries": [] }'
  $lost = ("NOSCREEN$(' PASS' * 24) " * $c[0])
  Write-Text $env:FAKE_SCENARIO (@{ 'wpt_internal/two/good.html' = @{}; "$w/shaky.html" = @{ on = "FAIL PASS $lost$few"; off = $few; plain = $few } } | ConvertTo-Json -Depth 5); Remove-Item "$env:FAKE_SCENARIO.counts"
  $g = & "$copy/daily/gates.ps1" -Proposal two -Repo $repo -Chromium $src -Skip performance, memory
  & "$copy/daily/save-results.ps1" -PatchDir "$repo/two/patch" -Gates $g -Revision $base -Ran ([datetime]::UtcNow.ToString('o'))
  $out = & "$copy/daily/repeat-flaky.ps1" -Proposal two -Chromium $src -ProposalRepos $repo -PlainTarget Plain -OutRoot "$root/repeat" -NoPush 6>&1 | Out-String
  $i = (Get-Content "$repo/two/patch/results.json" -Raw | ConvertFrom-Json).gates.regressions.items | Where-Object { $_.test -like '*/shaky.html' }
  Check "no screen, $($c[0]) times" "$($i.status), $([regex]::Matches($out, 'so this turn runs again').Count) again, $($i.reason -match 'of 100 runs with the feature on'), $(@(Get-ChildItem "$root/repeat/turns/*.log").Count)" "$($c[1]), $([math]::Min($c[0], 3)) again, True, $(8 + [math]::Min($c[0], 3))"
}

# 5. fast-pass.ps1: the same results as gates.ps1 for several patches in one run, then published. INCUBATOR_ROOT points it
#    here. run.ps1 only makes the health page's data, so it's replaced with one that does nothing.
$d = "$root/d"
$fast = Get-Content "$inc/daily/fast-pass.ps1" -Raw; $env:INCUBATOR_ROOT = $d
# Get-NetTCPConnection is only on Windows: FAKE_PORT_HELD says whether another Chrome holds the port.
$fast = $fast -replace '(?m)^\$ErrorActionPreference = ''Stop''', "function Get-NetTCPConnection { if (`$env:FAKE_PORT_HELD) { [pscustomobject]@{ OwningProcess = 1 } } }`n`$0"
Write-Text "$copy/daily/fast-pass.ps1" $fast
Write-Text "$copy/daily/run.ps1" 'param([switch]$DetectOnly, [switch]$NoClaude)'
Write-Text "$copy/status.json" '{ "proposals": [] }'; Write-Text "$copy/config/flaky-confirmed.json" '{ "entries": [] }'
Remove-Item -Recurse -Force "$copy/data"
New-Item -ItemType Directory -Force "$d/chromium", "$d/pub", "$d/.tmp" | Out-Null
Move-Item $src "$d/chromium/src"; $src = "$d/chromium/src"
Remove-Item -Recurse -Force "$repo/.git"
Remove-Item "$repo/*/patch/results.json", "$repo/*/patch/RESULTS.md"
Move-Item $repo "$d/pub/CSS-Additions"; Move-Item $copy "$d/project-incubator"
function New-Patch($family, $name, $regs, $under = "$d/pub/$family") {
  Write-Text "$under/$name/README.md" "# The $name proposal`n"; Write-Text "$under/$name/spec/index.html" 'spec'
  Write-Text "$under/$name/patch/$name.patch" "diff --git a/f b/f`n--- a/f`n+++ b/f`n@@ -1 +1 @@`n-a`n+$name`n"
  Write-Text "$under/$name/patch/patch.json" (@{ flag = 'Bar'; summary = 's'; regression_tests = @($regs); chromium_revision = $base; written = '2026-12-25'; security_review = @{ ok = $true; notes = 'n' } } | ConvertTo-Json)
}
New-Patch HTML-Additions three @('external/wpt/y')
New-Patch HTML-Additions none @()
New-Patch CSS-Additions four @('external/wpt/y'); New-Patch CSS-Additions four @('external/wpt/y') "$d/.tmp/nb-CSS-Additions"
Add-Content "$d/.tmp/nb-CSS-Additions/four/patch/four.patch" '+newer'
Write-Text "$d/pub/HTML-Additions/README.md" "# HTML`n"
Write-Text "$d/pub/HTML-Additions/tools/run-tests.mjs" "console.log('ok    a.html  2/2'); console.log('2/2 subtests passed');"
foreach ($r in "$d/pub/CSS-Additions", "$d/pub/HTML-Additions", "$d/project-incubator") {
  Q init -q --bare -b main "$r.git"; Q -C $r init -q -b main; Q -C $r config user.email t@example.com; Q -C $r config user.name t
  Q -C $r add -A; Q -C $r commit -q -m start; Q -C $r remote add origin "$r.git"; Q -C $r push -q -u origin main
}
$scenario.Remove('_always_off')
foreach ($n in 'two', 'three', 'four', 'none') { $scenario["wpt_internal/$n/good.html"] = @{} }
$scenario['external/wpt/y/pass.html'] = @{}
$scenario["$w/slow-asan.html"] = @{ on = @{ Asan = 'TIMEOUT TIMEOUT TIMEOUT TIMEOUT PASS'; Default = 'PASS' }; off = 'PASS' }
function Run-Fast([string[]]$names, [string[]]$options = @()) {
  Remove-Item "$env:FAKE_SCENARIO.log", "$env:FAKE_SCENARIO.counts" -ErrorAction SilentlyContinue
  $out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names ($names -join ',') -Total 2 -OutRoot "$root/fast" @options 2>&1 | Out-String
  if ($LASTEXITCODE -or $out -match 'FAILED|Exception|Error:') { $script:bad++; Write-Host "FAIL fast-pass $names`n$out" }
}
$suitesBefore = Get-Content "$src/third_party/blink/web_tests/VirtualTestSuites" -Raw
# Nothing wrong: one run a build and no reruns. This is where an empty list became a null argument on 2026-12-25.
Write-Text $env:FAKE_SCENARIO (@{ 'wpt_internal/three/good.html' = @{}; 'wpt_internal/none/good.html' = @{}; 'external/wpt/y/pass.html' = @{} } | ConvertTo-Json -Depth 5)
Run-Fast three, none
Check 'fast, clean: one run a build' (@(Get-Content "$env:FAKE_SCENARIO.log").Count) 2
$r = Get-Content "$d/pub/HTML-Additions/three/patch/results.json" -Raw | ConvertFrom-Json
Check 'fast, clean: results' "$($r.gates.works.ok) $($r.gates.memory.ok) $($r.gates.regressions.ok)" 'True True True'
Check 'fast, clean: patch version saved' ($r.gates.memory.patch_version -eq (Get-PatchVersion "$d/pub/HTML-Additions/three/patch/three.patch")) $true
# A night with only the proposal's own tests: one run, and the other checks keep their results. Then without an Asan build.
Run-Fast three '-OwnOnly'
$r2 = Get-Content "$d/pub/HTML-Additions/three/patch/results.json" -Raw | ConvertFrom-Json
Check 'fast, own tests only: one run, on Default' "$(@(Get-Content "$env:FAKE_SCENARIO.log").Count) $(@($r2.gates.works.items).Count)" "1 $(@($r.gates.works.items).Count)"
Check 'fast, own tests only: the others stay' "$($r2.gates.works.ran -gt $r.gates.works.ran) $($r2.gates.memory.ran -eq $r.gates.memory.ran) $($r2.gates.regressions.ran -eq $r.gates.regressions.ran)" 'True True True'
Run-Fast three '-NoAsan'
$r3 = Get-Content "$d/pub/HTML-Additions/three/patch/results.json" -Raw | ConvertFrom-Json
Check 'fast, no Asan build: memory stays as it was' "$($r3.gates.memory.ran -eq $r.gates.memory.ran) $($r3.gates.regressions.ran -gt $r.gates.regressions.ran)" 'True True'
# Results from a newer Chromium stay. The commit isn't in this checkout, so its date comes from the list below.
. "$inc/daily/chromium-date.ps1"
$newer = '1' * 40; $gone = '2' * 40; $ChromiumDates[$newer] = [datetime]'2027-01-02'; $ChromiumDates['3' * 40] = [datetime]'2026-01-02'
Check 'newer Chromium: its date tells' "$(Test-FromNewer @{ chromium_revision = $newer } ('3' * 40) $src) $(Test-FromNewer @{ chromium_revision = '3' * 40 } $newer $src) $(Test-FromNewer @{ chromium_revision = $base } $base $src) $(Test-FromNewer @{} $base $src)" 'True False False False'
$pd = "$root/older"; New-Item -ItemType Directory $pd | Out-Null
Write-Text "$pd/results.json" (@{ gates = @{ works = @{ ok = $true; patch_version = 'v'; chromium_revision = $newer }; memory = @{ ok = $true; patch_version = 'old'; chromium_revision = $newer } } } | ConvertTo-Json -Depth 5)
$g = [ordered]@{ works = @{ ok = $true }; memory = @{ ok = $true }; review = @{ ok = $true } }
Check 'newer Chromium: only that check is left out, and only for the same version' "$(Remove-Older $g $pd v ('3' * 40) $src) $($g.Keys)" 'True memory review'
$g.Remove('memory'); Check 'newer Chromium: nothing left to publish' (Remove-Older $g $pd v ('3' * 40) $src) False
# A failure here counts beside a newer pass of another system, and not when the check ran here on the newer Chromium too.
$here = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }
foreach ($c in @('another system passed', @{ platform = 'other' }, $false, 'True False'), @('it passed here since', @{ platform = 'other'; passed_on = @{ $here = @{ chromium_revision = $newer } } }, $false, 'False False'),
         @('it ran here since', @{ platform = $here }, $false, 'False False'), @('a pass here', @{ platform = 'other' }, $true, 'False True')) {
  $was = @{ ok = $true; patch_version = 'v'; chromium_revision = $newer } + $c[1]; Write-Text "$root/older2/results.json" (@{ gates = @{ works = $was } } | ConvertTo-Json -Depth 5)
  $g = [ordered]@{ works = @{ ok = $c[2] } }; Check "older Chromium, newer result: $($c[0])" "$(Remove-Older $g "$root/older2" v ('3' * 40) $src) $($c[2])" $c[3]
}
Check 'three checks needed' (Test-Checked $pd v ('3' * 40) $src) False
# All three checks ran here; then another system's passes, on a newer Chromium, take their place. The patch isn't checked anew for that.
foreach ($c in @('by name', $here, $newer, $true, 'True True False'), @('without a system', $null, $newer, $true, 'True True False'), @('which another system found failing', $null, $newer, $false, 'True True False'),
         @('on an older Chromium', $null, ('3' * 40), $true, 'False False False')) {
  $pd = "$root/replaced"; Remove-Item -Recurse -Force $pd -ErrorAction Ignore; $r = @{ gates = @{} }
  foreach ($k in 'works', 'memory', 'regressions') { $r.gates[$k] = @{ ok = $true; patch_version = 'v'; chromium_revision = $c[2]; ran = '2026-12-30T00:00:00Z' }; if ($c[1]) { $r.gates[$k].platform = $c[1] } }
  Write-Text "$pd/results.json" ($r | ConvertTo-Json -Depth 5); Write-Text "$pd/patch.json" '{ "flag": "F" }'
  $was = Test-Checked $pd v $newer $src; $g = [ordered]@{}; foreach ($k in $r.gates.Keys) { $g[$k] = @{ ok = $c[3]; patch_version = 'v'; platform = 'other' } }
  & "$inc/daily/save-results.ps1" -PatchDir $pd -Gates $g -Revision ('4' * 40) -Ran 2027-01-01T00:00:00Z
  Check "checks done here, $($c[0]), and then elsewhere" "$was $(Test-Checked $pd v $newer $src) $(Test-Checked $pd w $newer $src)" $c[4]
}
# That pass settles no failure.
. "$inc/daily/received.ps1"; . "$inc/daily/merge-results.ps1"
$j = Join-Check @{ ok = $false; platform = 'other'; ran = '2026-12-29T00:00:00Z'; failed_on = @{ third = @{ ran = '2026-12-29T00:00:00Z' } } } @{ ok = $true; ran = '2026-12-30T00:00:00Z' }
Check 'a pass without a system doesn''t settle two systems' "$($j.gate.ok) $($j.gate.passed_on.Contains('unknown'))" 'False True'
# A failure behind another system's keeps its items, so that it can be repeated. Once they're settled, it's a pass of the same run.
$win = @{ ok = $false; platform = 'one'; ran = '2026-12-29T00:00:00Z'; chromium_revision = 'r'; summary = 's'; patch_version = 'v'; items = @(@{ test = 'a'; status = 'failed'; leaked = @{ n = 1 } }, @{ test = 'b'; status = 'passed' }) }
$lin = @{ ok = $false; platform = 'two'; summary = 's'; ran = '2026-12-30T00:00:00Z'; chromium_revision = 'r'; items = @(@{ test = 'c'; status = 'failed' }) }
$j = (Join-Check $win $lin).gate; $f = $j.failed_on.one
Check 'a failure behind another one keeps its tests' "$($j.items.test) $($f.items.test) $($f.items[0].leaked.n) $($f.summary) $($f.patch_version) $($f.Contains('judged'))" 'c a 1 s v False'
$g = (Join-Check $j @{ ok = $true; platform = 'two'; ran = '2026-12-31T00:00:00Z'; chromium_revision = 'r' }); $f = $g.gate
Check 'and after that one passed, the page shows it' "$($g.from) $($f.ok) $($f.platform) $($f.items.test) $($f.ran.Day) $($f.detail) failed: $($f.failed_on.Keys) passed: $($f.passed_on.Keys)" 'Built False one a 29 s New failures: a failed:  passed: two'
foreach ($c in @('settled', '2026-12-29T09:00:00Z', $null, 'True'), @('not judged', $null, $null, 'False'), @('judged again since', '2026-12-29T09:00:00Z', '2026-12-29T10:00:00Z', 'False'), @('judged before that', '2026-12-29T11:00:00Z', '2026-12-29T10:00:00Z', 'True')) {
  $there = ConvertTo-Json $j -Depth 9 | ConvertFrom-Json -AsHashtable; if ($c[2]) { $there.failed_on.one.judged = $c[2] }
  $new = $win.Clone(); $new.ok = $true; if ($c[1]) { $new.judged = $c[1] }
  Check "the same run's pass counts only when judged: $($c[0])" ($null -eq (Join-Check $there $new).gate.failed_on) $c[3]
}
# Two computers at once: one settled the failure behind, the other judged the shown one.
$open = ConvertTo-Json (Join-Check $win $lin).gate -Depth 9 | ConvertFrom-Json -AsHashtable
$mine = ConvertTo-Json $open -Depth 9 | ConvertFrom-Json -AsHashtable; $mine.Remove('failed_on'); $mine.passed_on = @{ one = @{ ran = $win.ran; chromium_revision = 'r'; judged = '2026-12-31T00:00:00Z' } }
$other = ConvertTo-Json $open -Depth 9 | ConvertFrom-Json -AsHashtable; $other.detail = 'judged'; $other.judged = '2026-12-31T01:00:00Z'
foreach ($c in @($mine, $other), @($other, $mine)) {
  $page = { param($g) @{ version = 'v'; meta = @{ gates = @{ memory = @{ ok = $false; detail = 'd' } } }; results = @{ gates = @{ memory = $g } } } }
  $g = (Merge-Results (& $page $open) (& $page $c[0]) (& $page $c[1])).results.gates.memory
  Check 'settled here while the other result was judged elsewhere' "$($g.ok) $($g.platform) failed: $($g.failed_on.Keys) passed: $($g.passed_on.Keys)" 'False two failed:  passed: one'
}
# One side judged the shown run, the other knows a newer run of the system behind it. Whoever merges, that newer one counts.
$run = { param($test, $at, $ok = $false, $on = 'one') @{ ok = $ok; platform = $on; ran = $at; chromium_revision = 'r'; summary = 's'; patch_version = 'v'; items = @($(if (-not $ok) { @{ test = $test; status = 'failed' } })) } }
$copyOf = { param($g) ConvertTo-Json $g -Depth 9 | ConvertFrom-Json -AsHashtable }
$base2 = (Join-Check $win $lin).gate; $ours = & $copyOf $base2; $ours.items[0].status = 'flaky in Chromium'; $ours.judged = '2026-12-31T01:00:00Z'; $ours.detail = 's Not settled on one yet.'
foreach ($c in @('failed in another test', $false, 'False one z failed:  passed: two'), @('passed', $true, 'True two c failed:  passed: one')) {
  $theirs = (Join-Check $base2 (& $run z '2026-12-29T12:00:00Z' $c[1])).gate
  foreach ($turn in @($ours, $theirs), @($theirs, $ours)) {
    $g = (Merge-Results (& $page $base2) (& $page (& $copyOf $turn[0])) (& $page (& $copyOf $turn[1]))).results.gates.memory
    Check "the newest run behind counts: it $($c[0])" "$($g.ok) $($g.platform) $($g.items.test) failed: $($g.failed_on.Keys) passed: $($g.passed_on.Keys)" $c[2]
    $g = (Join-Check (& $copyOf $turn[0]) (& $copyOf $turn[1])).gate
    Check "and in one check: it $($c[0])" "$($g.ok) $($g.platform) $($g.items.test) failed: $($g.failed_on.Keys) passed: $($g.passed_on.Keys)" $c[2]
  }
}
# The shown result is settled on its own system and only red because of the other one: a whole pass there clears it, a pass elsewhere doesn't.
foreach ($c in @('there', 'one', $true, 'one', 'True one failed:  passed: two'), @('on a third system', 'three', $true, 'one', 'False one failed:  passed: three two'), @('there, earlier', 'one', $true, 'before', 'True two failed:  passed: one'),
         @('there, before the failure', 'one', $true, 'old', 'False one failed:  passed: two'), @('there, but it failed again', 'one', $false, 'one', 'False one failed:  passed: two')) {
  $at = @{ one = '2027-01-01T00:00:00Z'; before = '2026-12-29T12:00:00Z'; old = '2026-12-28T00:00:00Z' }[$c[3]]
  $g = (Join-Check (& $copyOf $ours) (& $run z $at $c[2] $c[1])).gate
  Check "only red because of another system, and a run $($c[0])" "$($g.ok) $($g.platform) failed: $($g.failed_on.Keys) passed: $($g.passed_on.Keys)" $c[4]
  if ($g.ok -and $g.platform -eq 'two') { Check 'and it no longer says that something is open' $g.detail 's' }
}
# An older result of a system never hides its newer failure that only the other side knows, behind a settled one (found 2027-01-02).
$newer = (Join-Check (& $run z '2026-12-30T06:00:00Z') (& $run c '2026-12-30T12:00:00Z' $false 'two')).gate; $newer.items[0].status = 'flaky in Chromium'; $newer.judged = '2026-12-31T00:00:00Z'
foreach ($turn in @((& $run a '2026-12-30T00:00:00Z'), $newer), @($newer, (& $run a '2026-12-30T00:00:00Z'))) {
  $g = (Join-Check (& $copyOf $turn[0]) (& $copyOf $turn[1])).gate; Check 'an older failure doesn''t hide a newer one' "$($g.ok) $($g.platform) $($g.items.test) passed: $($g.passed_on.Keys)" 'False one z passed: two'
}
# A failure without a system was Windows'. Once it's settled it's a pass there, not wherever the next result comes from.
$g = (Join-Check @{ ok = $true; judged = '2026-12-31T00:00:00Z'; ran = '2026-12-30T00:00:00Z'; chromium_revision = 'r' } (& $run a '2026-12-29T00:00:00Z' $false 'linux')).gate
Check 'a settled failure without a system doesn''t pass for another one' "$($g.ok) $($g.platform) passed: $($g.passed_on.Keys)" 'False linux passed: windows'
# Still red when a test of its own counts.
$red = & $copyOf $base2; $red.judged = '2026-12-31T01:00:00Z'
$g = (Join-Check $red (& $run z '2027-01-01T00:00:00Z' $true)).gate; Check 'its own failure still counts' "$($g.ok) $($g.platform) passed: $($g.passed_on.Keys)" 'False two passed: one'
# After a failed run, its other checks stay in the attempt while the patch and Chromium are the same.
$pd = "$root/attempt"; New-Item -ItemType Directory $pd | Out-Null; $g = { param($v) @{ ok = $false; patch_version = $v } }
& "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = & $g a; memory = & $g a } -Revision r1 -Ran 2026-01-01T00:00:00Z -Attempt
& "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = & $g a } -Revision r1 -Ran 2026-01-02T00:00:00Z -Attempt
$a = (Get-Content "$pd/results.json" -Raw | ConvertFrom-Json).attempt.gates
Check 'a failed run of the own tests keeps the last one''s memory check' "$($a.works.ran.Day) $($a.memory.ran.Day)" '2 1'
& "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = & $g b } -Revision r1 -Ran 2026-01-03T00:00:00Z -Attempt
Check 'but not for another version' "$($null -eq (Get-Content "$pd/results.json" -Raw | ConvertFrom-Json).attempt.gates.memory)" True
# When its own tests then pass, those checks move to the published results, and a failure also when Chromium is newer: it counts until the check runs again.
foreach ($c in @('a', 'r1', 'False 1 False'), @('b', 'r1', 'none'), @('a', 'r2', 'False 1 False')) {
  Remove-Item "$pd/*"; Write-Text "$pd/patch.json" '{ "flag": "F" }'
  & "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = & $g a; memory = & $g a } -Revision r1 -Ran 2026-01-01T00:00:00Z -Attempt
  & "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = @{ ok = $true; patch_version = $c[0] } } -Revision $c[1] -Ran 2026-01-02T00:00:00Z
  $r = Get-Content "$pd/results.json" -Raw | ConvertFrom-Json; $m = (Get-Content "$pd/patch.json" -Raw | ConvertFrom-Json).gates
  Check "a pass after a failed run, version $($c[0]) on $($c[1])" "$($r.gates.works.ok) $($null -eq $r.attempt) $(if ($r.gates.memory) { "$($r.gates.memory.ok) $($r.gates.memory.ran.Day) $($m.memory.ok)" } else { 'none' })" "True True $($c[2])"
}
# A run without the patch's own tests leaves a failed run of them where it is.
Remove-Item "$pd/*"; Write-Text "$pd/patch.json" '{ "flag": "F" }'
& "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ works = & $g a } -Revision r2 -Ran 2026-01-01T00:00:00Z -Attempt
& "$inc/daily/save-results.ps1" -PatchDir $pd -Gates @{ memory = & $g a } -Revision r1 -Ran 2026-01-02T00:00:00Z
$r = Get-Content "$pd/results.json" -Raw | ConvertFrom-Json
Check 'a memory check alone keeps the failed run of the own tests' "$($r.attempt.gates.works.ok) $($r.gates.memory.ok) $($null -eq $r.gates.works)" 'False False True'
# A next-build patch with other code, published without its memory check, with another patch after it: the count goes on.
$next = "$d/.tmp/nb-HTML-Additions/none/patch"; New-Item -ItemType Directory -Force $next | Out-Null
Write-Text "$next/none.patch" ((Get-Content "$d/pub/HTML-Additions/none/patch/none.patch" -Raw) + "+next`n"); $env:INCUBATOR_NEXT = 'none'
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names "none,three" -Total 2 -OutRoot "$root/fast" -NoAsan 2>&1 | Out-String
$env:INCUBATOR_NEXT = $null; $r = Get-Content "$d/pub/HTML-Additions/none/patch/results.json" -Raw | ConvertFrom-Json
Check 'fast: new code without a memory check, and the patch after it' "$LASTEXITCODE $($out -match 'published \[1/2\] none') $($out -match 'published \[2/2\] three') $($r.gates.works.ok) $($null -eq $r.gates.memory)" '0 True True True True'
# A batch that broke off while it was being published: the second try publishes the first one's results, also a failure that
# wouldn't come again. In another run its tests run again.
$page = { (git -C "$d/pub/HTML-Additions.git" show main:three/patch/results.json) -join "`n" | ConvertFrom-Json }; $readme = "$d/project-incubator/daily/fill-readme.ps1"; $was = Get-Content $readme -Raw
$env:INCUBATOR_RUN = 'night 1'; $y = @{ 'wpt_internal/three/good.html' = @{}; 'external/wpt/y/pass.html' = @{ on = 'FAIL FAIL FAIL FAIL'; off = 'PASS' } }; Write-Text $env:FAKE_SCENARIO ($y | ConvertTo-Json -Depth 5)
Write-Text $readme 'param($PatchDir, $Proposal, $Family) [Environment]::Exit(1)'; $null = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names three -Total 2 -OutRoot "$root/fast" 2>&1
$first = "$LASTEXITCODE $((& $page).gates.regressions.ok)"; Write-Text $readme $was; Q -C "$d/pub/HTML-Additions" checkout -q -- .
$y['external/wpt/y/pass.html'] = @{}; Write-Text $env:FAKE_SCENARIO ($y | ConvertTo-Json -Depth 5); Run-Fast three
Check 'fast: the second try of a batch only publishes' "$first, $(Test-Path "$env:FAKE_SCENARIO.log") $((& $page).gates.regressions.ok) $((& $page).gates.regressions.items.status) $((& $page).gates.memory.ok)" '1 True, False False failed False'
Run-Fast three; Check 'fast: a third changes nothing' "$(Test-Path "$env:FAKE_SCENARIO.log") $((& $page).gates.regressions.ok)" 'False False'
$env:INCUBATOR_RUN = 'night 2'; Run-Fast three; $env:INCUBATOR_RUN = $null
Check 'fast: in the next run its tests run again' "$(Test-Path "$env:FAKE_SCENARIO.log") $((& $page).gates.regressions.ok)" 'True True'
# Another system's results from a newer Chromium stay, and say that the checks passed here, so that they don't all run again the next night.
$file = "$d/pub/HTML-Additions/three/patch/results.json"; $x = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
$fresh = $base; $ahead = '5' * 40; $dates = "$d/project-incubator/daily/chromium-date.ps1"; $was = Get-Content $dates -Raw
Write-Text $dates "`$ChromiumDates = @{ '$ahead' = [datetime]'2099-01-01'; '$fresh' = [datetime]'2026-01-01' }`n$was"
foreach ($k in 'works', 'memory', 'regressions') { $x.gates[$k].platform = 'other'; $x.gates[$k].chromium_revision = $ahead; $x.gates[$k].Remove('passed_on') }
Write-Text $file ($x | ConvertTo-Json -Depth 12); Q -C "$d/pub/HTML-Additions" commit -q -a -m other; Q -C "$d/pub/HTML-Additions" push -q
Run-Fast three; $x = & $page; $version = Get-PatchVersion "$d/pub/HTML-Additions/three/patch/three.patch"
Check 'fast: another system''s newer results stay, and say what passed here' "$($x.gates.works.platform) $($x.gates.memory.chromium_revision -eq $ahead) $($x.gates.memory.passed_on.$here.chromium_revision -eq $base) $(Test-Checked (Split-Path $file) $version $base $src)" 'other True True True'
Write-Text $dates $was; Q -C "$d/pub/HTML-Additions" checkout -q -- .
# Not run is never a pass: another Chrome on the runner's port, and a test run that was interrupted.
$env:FAKE_PORT_HELD = '1'; Run-Fast three -NoPublish; $env:FAKE_PORT_HELD = $null
$g = Get-Content "$root/fast/three.json" -Raw | ConvertFrom-Json
Check 'fast, port held: not run' "$($null -eq $g.works.ok) $($g.works.detail -match 'held by another Chrome')" 'True True'
Remove-Item "$root/fast/three.json"; $env:FAKE_INTERRUPTED = '1'
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names three -Total 2 -OutRoot "$root/fast" -NoPublish 2>&1 | Out-String
$env:FAKE_INTERRUPTED = $null
Check 'fast, interrupted: stops, no results' "$($out -match 'run to the end') $(Test-Path "$root/fast/three.json")" 'True False'
# Everything wrong at once, beside patches with nothing wrong, one of them from next-build.
Write-Text $env:FAKE_SCENARIO ($scenario | ConvertTo-Json -Depth 5)
$env:INCUBATOR_NEXT = 'four'
Run-Fast one, two, three, four
$env:INCUBATOR_NEXT = $null
$css = "$d/pub/CSS-Additions"
$r = (Get-Content "$css/one/patch/results.json" -Raw | ConvertFrom-Json).attempt.gates
$want = [ordered]@{ 'pass' = 'passed'; 'broken' = 'failed'; 'broken-everywhere' = 'known failure'; 'broken-differently' = 'failed'; 'broken-flaky-without' = 'failed'
  'other-patch' = 'known failure'; 'flaky-both' = 'unsteady'; 'flaky-with-patch' = 'unsteady'; 'slow' = 'unsteady'; 'crash-once' = 'failed'; 'leak-once' = 'failed'; 'crash-both' = 'failed'; 'crash-chromium' = 'failed'
  'listed-ok' = 'expected failure'; 'listed-broken' = 'unsteady'; 'listed-fails' = 'expected failure'; 'expected-fail' = 'expected failure' }
foreach ($g in 'regressions', 'memory') { foreach ($t in $want.Keys) { Check "fast $g $t" (Status $r.$g $t) $want[$t] } }
Check 'fast: timed out together, passed alone' (Status $r.memory 'slow-asan') 'unsteady'
Check 'fast: that one is checked again' ($r.memory.items | Where-Object { $_.test -like '*/slow-asan.html' }).recheck $true
Check 'fast: own test' (Status $r.works 'own-flaky') 'unsteady proposal test'
Check 'fast: gates' "$($r.works.ok) $($r.memory.ok) $($r.regressions.ok)" 'False False False'
$log = @(Get-Content "$env:FAKE_SCENARIO.log")
Check 'fast: runs' $log.Count 6
Check 'fast: Asan runs limited to a few at a time' (@($log | Where-Object { $_ -match '"Asan"' -and $_ -notmatch "--child-processes=$(if ($IsWindows) { 4 } else { 8 })`"" }).Count) 0
Check 'fast: next-build patch published' ((Get-Content "$css/four/patch/four.patch" -Raw) -match '\+newer') $true
Check 'fast: suites file restored' (Get-Content "$src/third_party/blink/web_tests/VirtualTestSuites" -Raw) $suitesBefore
Check 'fast: results pushed' (git -C $css rev-list --count origin/main..main) 0
Check 'fast: every patch committed' (@(git -C "$css.git" log --format=%s main | Where-Object { $_ -like 'Full build and checks*' }).Count) 3
Check 'fast: attempts pushed' (@(git -C "$d/project-incubator.git" ls-tree -r --name-only main | Where-Object { $_ -like 'data/attempts/*one-Asan-off*' }).Count) 1
# Another version of a patch goes to main while its old one is tested here: it stays, without these results.
$other = "$root/other"; Q clone -q "$d/pub/HTML-Additions.git" $other; Q -C $other config user.email t@example.com; Q -C $other config user.name t
Add-Content "$other/three/patch/three.patch" '+from another computer'; Q -C $other commit -q -a -m newer
$runner = "$d/pub/HTML-Additions/tools/run-tests.mjs"; $runnerBefore = Get-Content $runner -Raw
Write-Text $runner ("import { execFileSync } from 'child_process'; execFileSync('git', ['-C', '$($other -replace '\\', '/')', 'push', '-q', 'origin', 'HEAD:main']);`n" + $runnerBefore)
$ranBefore = "$((Get-Content "$d/pub/HTML-Additions/three/patch/results.json" -Raw | ConvertFrom-Json).gates.works.ran)"
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names three -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
Write-Text $runner $runnerBefore
Check 'fast: a version published meanwhile stays' "$((git -C "$d/pub/HTML-Additions.git" show main:three/patch/three.patch) -contains '+from another computer') $($out -match 'FAILED three: left out')" 'True True'
Check 'fast: and gets no results of the old one' "$(((git -C "$d/pub/HTML-Additions.git" show main:three/patch/results.json) -join "`n" | ConvertFrom-Json).gates.works.ran)" $ranBefore
# Main got another version after the build but before this batch started: only run-full3.ps1's list can tell.
$version = Get-PatchVersion "$d/pub/HTML-Additions/none/patch/none.patch"
$env:INCUBATOR_STACK = "$root/stack.json"; Write-Text $env:INCUBATOR_STACK (@{ none = @{ built = 'feedfeedfeedfeed'; published = 'feedfeedfeedfeed' } } | ConvertTo-Json)
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names none -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
Check 'fast: changed between build and batch, left out' ($out -match 'FAILED none: left out[\s\S]*=== published \[1/2\] none') $true
# A test run that breaks off publishes nothing.
$stub = "$src/third_party/blink/tools/run_web_tests.py"; $stubBefore = Get-Content $stub -Raw; $head = git -C "$d/pub/HTML-Additions.git" rev-parse main
Write-Text $stub "import sys`nsys.exit(1)`n"
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names none -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
Check 'fast: a test run that broke off publishes nothing' "$(git -C "$d/pub/HTML-Additions.git" rev-parse main) $($out -match '=== published')" "$head False"
Write-Text $stub $stubBefore
Write-Text $env:INCUBATOR_STACK (@{ none = @{ built = $version; published = $version } } | ConvertTo-Json)
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names none -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
$env:INCUBATOR_STACK = $null
Check 'fast: the version that was built, published' "$($out -match 'published \[1/2\] none') $($out -match 'FAILED')" 'True False'
# A confirmed entry for this patch, build and Chromium stops counting against it; repeat-flaky.ps1 reads what fast-pass.ps1 saved.
& "$d/project-incubator/daily/repeat-flaky.ps1" -Proposal one -Chromium $src -ProposalRepos $css -PlainTarget Plain -OutRoot "$root/repeat" | Out-Host
$list = @(Read-Confirmed "$d/project-incubator/config/flaky-confirmed.json")
Check 'fast then repeat: confirmed' ($list.test -contains "$w/flaky-both.html") $true
Check 'fast then repeat: pushed' "$(git -C $css rev-list --count origin/main..main) $(git -C "$d/project-incubator" rev-list --count origin/main..main) $(git -C $css status --short)" '0 0 '
Run-Fast one -NoPublish
$g = Get-Content "$root/fast/one.json" -Raw | ConvertFrom-Json
Check 'fast, next run: confirmed test' (Status $g.regressions 'flaky-both') 'flaky in Chromium'
Check 'fast, next run: confirmed crash' "$(Status $g.regressions 'crash-chromium') $(Status $g.memory 'crash-chromium') $(Status $g.regressions 'crash-both')" 'known failure failed failed'
Check 'fast, next run: not in Asan' (Status $g.memory 'flaky-both') 'unsteady'

# A computer that can't push: the same results go to the results repo, and what the repeats change is sent again.
$results = "$root/results"; Q init -q --bare -b main "$results.git"; Q clone -q "$results.git" $results; Q -C $results commit -q --allow-empty -m start; Q -C $results push -q origin HEAD:main
Write-Text "$root/private.json" '{ "private": ["a-private-name"] }'
$heads = { "$(git -C "$css.git" rev-parse main) $(git -C "$d/pub/HTML-Additions.git" rev-parse main) $(git -C "$d/project-incubator.git" rev-parse main) $(git -C $css status --porcelain) $(git -C "$d/project-incubator" status --porcelain)" }; $before = & $heads
$sendEnv = @{ INCUBATOR_SEND = 'results'; INCUBATOR_BUILT_ON = 'linux-2'; INCUBATOR_RESULTS = $results; INCUBATOR_PRIVATE = "$root/private.json"; INCUBATOR_ATTEMPTS = "$results/attempts/linux-2"; INCUBATOR_CONFIRMED = "$results/confirmed/linux-2.json"; INCUBATOR_NIGHT = '2026-01-01' }
foreach ($k in $sendEnv.Keys) { Set-Item "env:$k" $sendEnv[$k] }
Run-Fast one, three
$sent = { @(git -C "$results.git" ls-tree -r --name-only main $args[0]) }; $read = { (git -C "$results.git" show "main:$($args[0])") -join "`n" | ConvertFrom-Json }
Check 'send: one file for each patch, nothing pushed anywhere else' "$((& $sent results | ForEach-Object { $_ -replace '\d{8}T\d{6}Z', 'T' }) -join ' ') $((& $heads) -eq $before)" 'results/CSS/one/T-linux-2-works-memory-regressions.json results/HTML/three/T-linux-2-works-memory-regressions.json True'
$first = & $read (& $sent results/CSS/one)
Check 'send: with the version that was tested' "$($first.patch_version -eq (Get-PatchVersion "$css/one/patch/one.patch")) $($first.tested -eq (git -C $css rev-parse HEAD)) $($first.chromium_revision -eq $base) $(Status $first.gates.regressions 'flaky-both') $($first.gates.works.ok)" 'True True True unsteady False'
$st = & $read status/linux-2.json
Check 'send: the status and the records of the attempts' "$($st.night) $($st.build.state) $($st.build.note -match 'checks done for 2 of 2') $(@(& $sent attempts/linux-2 | Where-Object { $_ -like '*one-Asan-off*' }).Count)" '2026-01-01 running True 1'
. "$inc/daily/run-state.ps1"; . "$inc/daily/send.ps1"
Check 'send: nothing to send again before the repeats' "$(Send-Repeated)" ''
New-Item -ItemType Directory -Force "$results/confirmed" | Out-Null; Start-Sleep 1
& "$d/project-incubator/daily/repeat-flaky.ps1" -Chromium $src -ProposalRepos "$d/.tmp/sent/HTML-Additions", "$d/.tmp/sent/CSS-Additions" -PlainTarget Plain -OutRoot "$root/repeat" -ResultsOnly -ConfirmedList $env:INCUBATOR_CONFIRMED | Out-Host
$said = "$(Send-Repeated)"; Send-Status @{} @{} 'Repeats'
$second = & $read (& $sent results/CSS/one | Where-Object { $_ -match '-repeated-' } | Select-Object -Last 1)
Check 'send: what the repeats changed goes out again, once' "$said|$(Send-Repeated)|$(Status $second.gates.regressions 'flaky-both')|$($second.ran -eq $first.ran -and $second.judged -gt $first.ran)|$(@(& $sent results/HTML).Count)" 'one: sent again after the repeats: works, memory, regressions||flaky in Chromium|True|1'
Check 'send: its own list of unsteady tests' "$(@((& $read confirmed/linux-2.json).entries.platform | Select-Object -Unique)) $(((& $read confirmed/linux-2.json).entries.test) -contains "$w/flaky-both.html") $((& $heads) -eq $before)" "$(Get-TestPlatform) True True"
Run-Fast one; $third = & $read (& $sent results/CSS/one | Select-Object -Last 1)
Check 'send: the next run reads that list' (Status $third.gates.regressions 'flaky-both') 'flaky in Chromium'
$added = @([pscustomobject]@{ test = 'fast/new.html'; status = 'failed'; caused_by = @('two', 'three') }, [pscustomobject]@{ test = 'fast/ok.html'; status = 'known failure'; caused_by = @('two') })
Send-RegressionTests $added @($css, "$d/pub/HTML-Additions") | Out-Null
Check 'send: tests to add to a patch' "$((& $read (& $sent regressions/CSS)).tests | ConvertTo-Json -Compress) $((& $read (& $sent regressions/HTML)).tests | ConvertTo-Json -Compress) $((& $heads) -eq $before)" '{"two":["fast/new.html"]} {"three":["fast/new.html"]} True'
foreach ($k in $sendEnv.Keys) { Remove-Item "env:$k" }

# 6. A draft patch.json left on this computer: it changes nothing when main has the same patch and a newer patch.json.
$draft = "$d/.tmp/four.patch.json"; $file = "$css/four/patch/patch.json"; $env:INCUBATOR_NEXT = 'four'
function Set-Main($values) { $m = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable; foreach ($k in $values.Keys) { $m[$k] = $values[$k] }; Write-Text $file ($m | ConvertTo-Json -Depth 8); Q -C $css commit -q -a -m facts; Q -C $css push -q }
function Facts { $m = Get-Content $file -Raw | ConvertFrom-Json; "$($m.gaps) $($m.changes) $($m.proposal_commit) $(@($m.test_changes).Count) $($m.regression_tests -join ',') $(([datetime]$m.written).ToString('yyyy-MM-dd'))" }
$old = @{ flag = 'Bar'; summary = 's'; gaps = 'old'; changes = 'old'; proposal_commit = 'aaaa'; test_changes = @(); regression_tests = @('external/wpt/gone'); written = '2026-12-17T08:16:10Z'; perf_benchmarks = @('p') }
Set-Main @{ gaps = 'new'; changes = 'new'; proposal_commit = 'bbbb'; test_changes = @(@{ file = 'f' }); written = '2026-12-26T04:05:44Z' }
Write-Text $draft ($old | ConvertTo-Json); Run-Fast four
Check 'draft: an older one changes nothing on main' (Facts) 'new new bbbb 1 external/wpt/y 2026-12-26'
Check 'draft: it still adds what main has not got' "$((Get-Content $file -Raw | ConvertFrom-Json).perf_benchmarks)" 'p'
$old.written = '2026-12-26T04:05:44Z'; Write-Text $draft ($old | ConvertTo-Json); Run-Fast four
Check 'draft: nor does one from the same time' (Facts) 'new new bbbb 1 external/wpt/y 2026-12-26'
$new = $old.Clone(); $new.written = '2026-12-27T00:00:00Z'; $new.gaps = 'newest'; $new.regression_tests = @('external/wpt/y'); Write-Text $draft ($new | ConvertTo-Json); Run-Fast four
Check 'draft: a newer one is used' (Facts) 'newest old aaaa 0 external/wpt/y 2026-12-27'
$old.regression_tests = @('external/wpt/y'); $old.gaps = 'for the new patch'; Write-Text $draft ($old | ConvertTo-Json)
Add-Content "$d/.tmp/nb-CSS-Additions/four/patch/four.patch" '+newest'; Run-Fast four
Check 'draft: a new patch brings its own' (Facts) 'for the new patch old aaaa 0 external/wpt/y 2026-12-26'
$env:INCUBATOR_NEXT = $null; Remove-Item $draft

# 7. Tests whose expected file several patches edit. Foo and Bar's patches edit the listing's; Other's adds a name and doesn't.
$tests = 'third_party/blink/web_tests'; $html = "$d/pub/HTML-Additions"
function New-ListPatch($name, $feature, $interface, [string[]]$expected, [string[]]$regressions = 'webexposed') {
  New-Patch HTML-Additions $name $regressions
  $m = Get-Content "$html/$name/patch/patch.json" -Raw | ConvertFrom-Json -AsHashtable; $m.flag = $feature; Write-Text "$html/$name/patch/patch.json" ($m | ConvertTo-Json)
  $text = "diff --git a/x/runtime_enabled_features.json5 b/x/runtime_enabled_features.json5`
--- a/x/runtime_enabled_features.json5`
+++ b/x/runtime_enabled_features.json5`
@@ -1 +1,3 @@`
+    {`
+      name: `"$feature`",`
+      name: `"HTMLAdditions`",`
" +
    "diff --git a/x/$name.idl b/x/$name.idl`
--- /dev/null`
+++ b/x/$name.idl`
@@ -0,0 +1 @@`
+interface $interface : Event {`
"
  foreach ($e in $expected) { $text += "diff --git a/$tests/$e-expected.txt b/$tests/$e-expected.txt`
--- a/$tests/$e-expected.txt`
+++ b/$tests/$e-expected.txt`
@@ -1 +1,2 @@`
 a`
+interface $interface`
" }
  Write-Text "$html/$name/patch/$name.patch" $text
  foreach ($e in $expected) { Write-Text "$src/$tests/$e-expected.txt" "a`
" }
}
New-ListPatch lists-a Foo FooEvent @('webexposed/listing', 'webexposed/solo', 'webexposed/shaky')
New-ListPatch lists-b Bar BarEvent @('webexposed/listing', 'webexposed/shaky', 'webexposed/sometimes', 'platform/win/webexposed/special', 'platform/linux/webexposed/special', 'platform/mac/webexposed/special', 'webexposed/q_a=b', 'virtual/v/webexposed/listing')
New-ListPatch adds Other OtherEvent @()
New-ListPatch quiet Other QuietEvent @() @('external/wpt/y')   # breaks a test with its feature off, and doesn't run it
Write-Text "$src/$tests/webexposed/special-expected.txt" "a`
"
$files = [ordered]@{}; foreach ($n in 'lists-a', 'lists-b', 'adds', 'quiet') { $files[$n] = "$html/$n/patch/$n.patch" }
function Use-Stack([string[]]$names) { $s = [ordered]@{}; foreach ($n in $names) { $v = Get-PatchVersion $files[$n]; $s[$n] = @{ built = $v; published = $v; file = $files[$n]; regression_tests = @((Get-Content "$html/$n/patch/patch.json" -Raw | ConvertFrom-Json).regression_tests) } }; Save-Stack "$root/stacked.json" $s; $env:INCUBATOR_STACK = "$root/stacked.json" }
function Editors($test) { (Get-ExpectedEditors $test).name -join ' ' }
Use-Stack lists-a, lists-b, adds; Set-ProposalFeatures $src; Set-ExpectedEditors $src
Check 'expected files: who edits them' "$(Editors 'webexposed/listing.html'), $(Editors 'webexposed/solo.html'), $(Editors "$w/pass.html")" 'lists-a lists-b, lists-a, '
Check 'expected files: a platform''s own' (Editors 'webexposed/special.html') 'lists-b'
Check 'expected files: with a query' (Editors 'webexposed/q.html?a=b') 'lists-b'
Check 'expected files: a virtual test with and without its own' "$(Editors 'virtual/v/webexposed/listing.html'), $(Editors 'virtual/v/webexposed/solo.html')" 'lists-b, lists-a'
$foo = [pscustomobject]@{ flag = 'Foo' }
Check 'expected files: switches' ((Get-FeatureArgs $foo Own Bar) -join ' ') '--enable-blink-features=Foo,Bar --disable-blink-features=CSSAdditions,Other'
Use-Stack lists-a, adds; Set-ExpectedEditors $src
Check 'expected files: a patch held back doesn''t count' (Editors 'webexposed/listing.html') 'lists-a'
$env:INCUBATOR_STACK = $null; Set-ExpectedEditors $src
Check 'expected files: no list, no rule' (Editors 'webexposed/listing.html') ''
Use-Stack lists-a, lists-b, adds; Add-Content "$root/stacked.json.patches/adds.patch" '+other'
Check 'expected files: another version than was built' $(try { Set-ExpectedEditors $src } catch { 'refused' }) 'refused'
Q -C $html add -A; Q -C $html commit -q -m lists; Q -C $html pull -q --rebase; Q -C $html push -q
Use-Stack lists-a, lists-b, adds, quiet
$prints = @{ Foo = 'interface FooEvent : Event'; Bar = 'interface BarEvent : Event'; Other = 'interface OtherEvent : Event' }
Write-Text $env:FAKE_SCENARIO (@{
  'wpt_internal/lists-a/good.html' = @{}; 'wpt_internal/lists-b/good.html' = @{}; 'wpt_internal/adds/good.html' = @{}; 'wpt_internal/quiet/good.html' = @{}; 'external/wpt/y/pass.html' = @{}
  'webexposed/listing.html' = @{ names = $prints; file = @('Foo', 'Bar') }
  'webexposed/solo.html' = @{ names = @{ Foo = $prints.Foo; Other = $prints.Other }; file = @('Foo') }
  'webexposed/shaky.html' = @{ names = @{ Foo = $prints.Foo; Bar = $prints.Bar }; file = @('Foo', 'Bar'); on = 'FAIL PASS FAIL PASS FAIL PASS FAIL PASS PASS'; some = '4%' }
  'webexposed/sometimes.html' = @{ names = @{ Bar = $prints.Bar; Other = $prints.Other }; file = @('Bar'); some = 'FAIL PASS'; own = 'PASS' }
  'webexposed/plain.html' = @{ on = 'FAIL'; off = 'PASS'; own = 'PASS' }        # nobody edits its file: the stand-in refuses other switches
  'webexposed/off-too.html' = @{ on = 'FAIL'; off = 'FAIL' }
  # Patch code that runs with every feature off: adds declares OtherEvent, plain Chromium has "implied_by", and "Bar" is a pass.
  'webexposed/leaks.html' = @{ on = 'FAIL'; off = 'FAIL'; prints = @{ off = @('[PASS] BarEvent', '[FAIL] every event', '  got ["OtherEvent", "implied_by"]') } }
  'webexposed/leaks-diff.html' = @{ on = 'FAIL'; off = 'FAIL'; to = '-diff.txt'; prints = @{ off = @('--- x', '+++ y', ' FooEvent', '-BarEvent', '+OtherEvent here') } }
  'webexposed/quiet.html' = @{ on = 'FAIL'; off = 'FAIL'; prints = @{ off = @('[FAIL] QuietEvent') } }
  'webexposed/no-leak.html' = @{ on = 'FAIL'; off = 'FAIL'; prints = @{ on = @('[FAIL] OtherEvent'); off = @('[PASS] OtherEvent', '[FAIL] implied_by OtherEvents x-OtherEvent') } }
  'webexposed/asks.html' = @{ on = 'FAIL'; off = 'FAIL'; prints = @{ off = @('[FAIL] OtherEvent is in the test itself') } }
} | ConvertTo-Json -Depth 5)
Write-Text "$src/$tests/webexposed/asks.html" "new OtherEvent('x')"
Remove-Item "$env:FAKE_SCENARIO.log", "$env:FAKE_SCENARIO.counts" -ErrorAction SilentlyContinue
function Check-Lists($what, $r) {
  $item = { param($n, $t) $r[$n].regressions.items | Where-Object { $_.test -like "*/$t.html" } }
  foreach ($n in 'lists-a', 'lists-b') {
    $i = & $item $n 'listing'
    Check "$what ${n}: passes with the features whose patches edit the file" "$($i.status) $($i.features -join ',')" 'known failure Bar,Foo'
    Check "$what ${n}: names the patch whose names are missing" ($i.reason -match 'only Bar, Foo on.*have: OtherEvent, added by adds\.') $true
  }
  $i = & $item 'adds' 'listing'
  Check "$what names added without editing the file still fail" "$($i.status) $($i.features -join ',') $($i.reason -match 'Also fails.*have: OtherEvent, added by adds\.')" 'failed Bar,Foo,Other True'
  Check "$what one editor, tested by another patch" "$((& $item 'lists-b' 'solo').status) $((& $item 'lists-b' 'solo').features -join ',')" 'known failure Bar,Foo'
  Check "$what one editor, tested by itself" "$((& $item 'lists-a' 'solo').status) $((& $item 'lists-a' 'solo').features -join ',')" 'known failure Foo'
  $i = & $item 'lists-a' 'sometimes'
  Check "$what passes only sometimes with them" "$($i.status) $($i.reason -match 'only some of the time with only Bar, Foo on')" 'failed True'
  foreach ($t in 'leaks', 'leaks-diff') {
    $i = & $item 'lists-a' $t
    Check "$what ${t}: another patch's code with every feature off, and that patch runs the test" "$($i.status) $($i.reason -match 'has OtherEvent from adds\. It counts on that patch''s page')" 'known failure True'
    $i = & $item 'adds' $t
    Check "$what ${t}: this patch's code with every feature off" "$($i.status) $($i.reason -match 'has OtherEvent from adds\. That''s this patch, so it counts')" 'failed True'
  }
  $i = & $item 'lists-a' 'quiet'
  Check "$what the other patch doesn't run the test: it counts here" "$($i.status) $($i.caused_by) $($i.reason -match 'counts here until quiet runs this test too')" 'failed quiet True'
  Check "$what not from a patch, or in the test itself" "$((& $item 'adds' 'no-leak').status), $((& $item 'adds' 'asks').status)" 'known failure, known failure'
  Check "$what other tests as before" "$((& $item 'adds' 'plain').status) $((& $item 'adds' 'plain').features) $((& $item 'adds' 'off-too').status)" 'known failure  known failure'
}
$got = @{}; foreach ($n in $files.Keys) { $got[$n] = & "$d/project-incubator/daily/gates.ps1" -Proposal $n -Repo $html -Chromium $src -Skip performance, memory }
Check-Lists 'gates:' $got
Remove-Item "$env:FAKE_SCENARIO.log", "$env:FAKE_SCENARIO.counts"; Remove-Item -Recurse -Force "$d/project-incubator/data/attempts"
Run-Fast @($files.Keys)
$got = @{}; foreach ($n in $files.Keys) { $got[$n] = Get-Content "$html/$n/patch/results.json" -Raw | ConvertFrom-Json -AsHashtable | ForEach-Object gates }
Check-Lists 'fast:' $got
$heads = @(Get-ChildItem "$d/project-incubator/data/attempts" -Recurse -Filter '*lists-a-Default-own*' | ForEach-Object { Get-Content $_ -TotalCount 1 | ConvertFrom-Json })
# The patch that broke it runs the test from now on, and gets the failure on its own page instead.
Check 'fast: the test is added to that patch, once' "$(((git -C "$html.git" show main:quiet/patch/patch.json) -join "`n" | ConvertFrom-Json).regression_tests -join ',') $(@(git -C "$html.git" log --format=%s main | Where-Object { $_ -like 'Regression tests that*' }) -join '|')" 'external/wpt/y,webexposed/quiet.html Regression tests that these patches break with their features off: quiet'
Check 'fast: and to no other' "$((Get-Content "$html/adds/patch/patch.json" -Raw | ConvertFrom-Json).regression_tests)" 'webexposed'
Use-Stack lists-a, lists-b, adds, quiet; Remove-Item "$env:FAKE_SCENARIO.counts"
Run-Fast lists-a, quiet
$next = @{}; foreach ($n in 'lists-a', 'quiet') { $next[$n] = (Get-Content "$html/$n/patch/results.json" -Raw | ConvertFrom-Json).gates }
foreach ($g in 'regressions', 'memory') { Check "fast, next run, ${g}: it counts on the page of the patch that causes it" "$(Status $next['lists-a'].$g 'quiet'), $(Status $next.quiet.$g 'quiet')" 'known failure, failed' }
# A newer version's regression tests, from next-build, run and are published with it.
$s = Get-Content "$root/stacked.json" -Raw | ConvertFrom-Json -AsHashtable; $s.quiet.regression_tests += 'webexposed/plain.html'; Write-Text "$root/stacked.json" ($s | ConvertTo-Json -Depth 5)
Run-Fast quiet
Check 'fast: the stacked version''s regression tests' "$(Status (Get-Content "$html/quiet/patch/results.json" -Raw | ConvertFrom-Json).gates.regressions 'plain') $((Get-Content "$html/quiet/patch/patch.json" -Raw | ConvertFrom-Json).regression_tests -join ',')" 'known failure external/wpt/y,webexposed/quiet.html,webexposed/plain.html'
$gates = & "$d/project-incubator/daily/gates.ps1" -Proposal quiet -Repo $html -Chromium $src -Skip performance, memory
Check 'gates: the stacked version''s regression tests' "$(Status $gates.regressions 'plain') $(Status $gates.regressions 'quiet')" 'known failure failed'

# The rule on its own: several causes, a name that two patches share, and crashes.
$StackedPatches = @(foreach ($p in @('a', 'A1 A2 Shared', 'webexposed'), @('b', 'Shared', ''), @('c', 'C1', 'webexposed/two.html'), @('d', 'C1', 'webexposed')) { [pscustomobject]@{ name = $p[0]; declared = -split $p[1]; tests = -split $p[2]; idl = @(); code = @() } })
$ExpectedRoot = "$src/$tests"; $StackBase = $base; $NewNames = @{}
function Judge($text, $proposal, $test = 'webexposed/one.html', $sig = 'FAIL: x', $offSig = 'FAIL: x') {
  Write-Text "$root/judge/$($test -replace '\.html')-actual.txt" "[FAIL] $text`
"
  $i = @([ordered]@{ test = $test; status = 'failed'; signatures = @($sig) })
  Set-RerunVerdicts $i @{ $test = @{ status = 'failed'; signatures = @($offSig) } } @{} '' @{} "$root/judge" $proposal; $i[0]
}
Check 'causes: one patch explains a shared name' "$((Judge 'A1 Shared' x).caused_by) $((Judge 'A1 Shared' x).status)" 'a known failure'
Check 'causes: the other isn''t blamed' (Judge 'A1 Shared' b).status 'known failure'
Check 'causes: only the shared name, so both' "$((Judge 'Shared' x).caused_by) $((Judge 'Shared' x).status) $((Judge 'Shared' b).status)" 'a b failed failed'
$i = Judge 'A1 C1' x
Check 'causes: several, not all of them run the test' "$($i.caused_by) $($i.status) $($i.reason -match 'here until c runs this test too')" 'a c d failed True'
Check 'causes: several, all of them run it' (Judge 'A1 C1' x 'webexposed/two.html').status 'known failure'
Check 'causes: several, this patch is one' (Judge 'A1 C1' a 'webexposed/two.html').status 'failed'
Check 'causes: a different failure without the features' (Judge 'A1' x 'webexposed/one.html' 'FAIL: y').status 'failed'
foreach ($c in 'CRASH: z', 'LEAK: leak detected') { $i = Judge 'A1' x 'webexposed/one.html' $c $c; Check "causes: $c" "$($i.status) $($i.recheck) $($i.caused_by)" 'failed True ' }

# Output left over from an earlier run is never read.
$OutputSince = (Get-Date).AddMinutes(1); Check 'left-over output says nothing' "$((Judge 'A1' x).status) $((Judge 'A1' x).caused_by)" 'known failure '
Write-Text "$root/judge/webexposed/one-diff.txt" "+A1`
"; (Get-Item "$root/judge/webexposed/one-diff.txt").LastWriteTime = (Get-Date).AddDays(-1); $OutputSince = (Get-Date).AddHours(-1)
Check 'left-over diff beside new output' "$((Judge 'C1' x).caused_by)" 'c d'

# Adding a regression test while someone else changes the same line of the same file: a hook pushes theirs just before ours.
$StackedPatches = @(); $file = "$html/adds/patch/patch.json"
$broken = @([ordered]@{ test = 'webexposed2/new.html'; status = 'failed'; caused_by = @('adds') }, [ordered]@{ test = 'webexposed2/known.html'; status = 'known failure'; caused_by = @('adds') })
function Tests-On($n) { ((git -C "$html.git" show "main:$n/patch/patch.json") -join "`
" | ConvertFrom-Json).regression_tests -join ',' }
function State { "$(git -C $html status --porcelain --untracked-files=no) $(git -C $html rev-list --count origin/main..HEAD) $(Test-Path "$html/.git/rebase-merge")" }
$racer = "$root/racer"; Q clone -q "$html.git" $racer; Q -C $racer config user.email t@example.com; Q -C $racer config user.name t
$m = Get-Content "$racer/adds/patch/patch.json" -Raw | ConvertFrom-Json -AsHashtable; $m.regression_tests = @('webexposed', 'theirs'); Write-Text "$racer/adds/patch/patch.json" ($m | ConvertTo-Json -Depth 8); Q -C $racer commit -q -a -m theirs
$hook = "$html/.git/hooks/pre-push"; Write-Text $hook "#!/bin/sh`
rm -f '$($hook -replace '\\', '/')'`
unset GIT_DIR`
git -C '$($racer -replace '\\', '/')' push -q origin HEAD:main`
"; if (-not $IsWindows) { chmod +x $hook }
$out = Publish-RegressionTests $broken @($html, $css)
Check 'add a test: someone changed the same file' "$(Tests-On adds) | $(State) | $out" 'webexposed,theirs,webexposed2/new.html |  0 False | === regression tests added: adds'
Check 'add a test: again changes nothing' "$(Publish-RegressionTests $broken @($html, $css)) $(State)" '  0 False'
# A commit that never reached GitHub, and that conflicts with main, stays; so does a change that isn't committed.
$broken[0].test = 'webexposed2/newer.html'
Q -C $racer pull -q --rebase; $m = Get-Content "$racer/adds/patch/patch.json" -Raw | ConvertFrom-Json -AsHashtable; $m.summary = 'theirs'; Write-Text "$racer/adds/patch/patch.json" ($m | ConvertTo-Json -Depth 8); Q -C $racer commit -q -a -m theirs; Q -C $racer push -q
$m = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable; $m.summary = 'not pushed'; Write-Text $file ($m | ConvertTo-Json -Depth 8); Q -C $html commit -q -a -m unpublished; $head = git -C $html rev-parse HEAD
Add-Content "$html/README.md" 'not committed'
$out = Publish-RegressionTests $broken @($html)
Check 'add a test: unpublished work is kept' "$($out -match "couldn't add") $((git -C $html rev-parse HEAD) -eq $head) $(Get-Content "$html/README.md" -Tail 1) $(Test-Path "$html/.git/rebase-merge") $(git -C $html stash list)" 'True True not committed False '
Q -C $html reset -q --hard origin/main
# One that only waits for a push goes out with it.
Write-Text "$html/note.txt" 'n'; Q -C $html add note.txt; Q -C $html commit -q -m waiting
$out = Publish-RegressionTests $broken @($html)
Check 'add a test: a commit that waited goes out too' "$(Tests-On adds) $(git -C "$html.git" show main:note.txt) | $(State)" 'webexposed,theirs,webexposed2/new.html,webexposed2/newer.html n |  0 False'

# The publishing loop: a commit that never got to GitHub and conflicts with main, and a change that isn't committed, are kept.
function Race($n, $text, $file = 'README.md') { Q -C $racer fetch -q; Q -C $racer reset -q --hard origin/main; Write-Text "$racer/$n/patch/$file" "$text`
"; Q -C $racer add -A; Q -C $racer commit -q -m "theirs $n" }
$env:INCUBATOR_STACK = $null
Write-Text "$html/adds/patch/README.md" "never pushed`
"; Q -C $html commit -q -a -m 'never pushed'; $kept = git -C $html rev-parse HEAD; Add-Content "$html/README.md" 'not committed'
Race adds one; Q -C $racer push -q
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names none -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
$branch = git -C $html branch --list 'unpublished-*' --format '%(refname:short)'
Check 'publish: unpublished work that conflicts is kept' "$((git -C $html rev-parse "$branch") -eq $kept) $(@(git -C $html stash list).Count) $([regex]::Matches($out, '=== kept in').Count) $($out -match 'FAILED') $(State)" 'True 1 2 False  0 False'
Check 'publish: and the results still go out' "$(git -C "$html.git" log -1 --format=%s main)" 'Full build and checks: none'
Check 'publish: over nothing of theirs' (git -C "$html.git" show main:adds/patch/README.md) 'one'
# Someone pushes the same patch's page between the commit and the pull. An earlier commit that waits for a push goes out too.
Write-Text "$html/waits.txt" 'w'; Q -C $html add waits.txt; Q -C $html commit -q -m waits
Race none '{ "gates": {} }' results.json; $hook = "$html/.git/hooks/post-commit"
Write-Text $hook "#!/bin/sh`
rm -f '$($hook -replace '\\', '/')'`
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE`
git -C '$($racer -replace '\\', '/')' push -q origin HEAD:main`
"; if (-not $IsWindows) { chmod +x $hook }
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names none -Total 2 -OutRoot "$root/fast" 2>&1 | Out-String
Check 'publish: a conflict with a push at the same moment' "$($out -match 'pull conflict for none, try 1') $($out -match 'FAILED|kept in') $(git -C "$html.git" show main:waits.txt) $(@(git -C "$html.git" log --format=%s main | Where-Object { $_ -in 'theirs none', 'waits' }).Count) $(git -C "$html.git" log -1 --format=%s main) $(State)" 'True False w 2 Full build and checks: none  0 False'

# What run-full3.ps1 says a patch will run.
function Put($where, $line, $meta) { Write-Text "$root/list/$where/p.patch" "diff --git a/f b/f`
+$line`
"; Write-Text "$root/list/$where/patch.json" ($meta | ConvertTo-Json) }
Put main old @{ written = '2026-12-20'; regression_tests = @('m') }; Put nb new @{ regression_tests = @('nb') }; Put same old @{ regression_tests = @('older') }
Write-Text "$root/list/new.json" (@{ written = '2026-12-25'; regression_tests = @('m', 'draft') } | ConvertTo-Json); Write-Text "$root/list/old.json" (@{ written = '2026-12-10'; regression_tests = @('gone') } | ConvertTo-Json)
$l = "$root/list"
Check 'stacked tests: main''s own version' ((Get-StackedRegressions "$l/main/p.patch" "$l/main/p.patch" '') -join ',') 'm'
Check 'stacked tests: a new version and its draft' ((Get-StackedRegressions "$l/main/p.patch" "$l/nb/p.patch" "$l/new.json") -join ',') 'm,draft,nb'
Check 'stacked tests: a new version without a draft' ((Get-StackedRegressions "$l/main/p.patch" "$l/nb/p.patch" "$l/none.json") -join ',') 'm,nb'
Check 'stacked tests: the same version, an old draft' ((Get-StackedRegressions "$l/main/p.patch" "$l/same/p.patch" "$l/old.json") -join ',') 'm'
Check 'stacked tests: not on main yet' ((Get-StackedRegressions '' "$l/nb/p.patch" "$l/new.json") -join ',') 'm,draft,nb'

# The list of failures that were excused before this rule: from a run without the list of patches.
$env:INCUBATOR_STACK = $null; Remove-Item "$env:FAKE_SCENARIO.counts"; Remove-Item -Recurse -Force "$root/fast"; Run-Fast lists-a, lists-b, adds @('-NoPublish'); $env:INCUBATOR_STACK = "$root/stacked.json"
$out = & "$inc/tools/list-leaked-names.ps1" -Results $root -Stack $env:INCUBATOR_STACK -Base $base -Chromium $src | Out-String
Check 'list: what the rule would change' "$([regex]::Matches($out, 'webexposed/leaks(-diff)?\.html +adds \(OtherEvent\)').Count) $([regex]::Matches($out, 'quiet\.html +quiet \(QuietEvent\)').Count) $($out -match '\b18 are a patch''s code.* in 3 patches')" '12 6 True'
foreach ($f in Get-ChildItem "$root/fast" -Recurse -File | Where-Object { $_.FullName -match '[\\/](lists-b\.json$|Default-off-split[\\/]adds[\\/])' }) { $f.LastWriteTime = [datetime]'2020-01-01' }
$out = & "$inc/tools/list-leaked-names.ps1" -Results $root -Stack $env:INCUBATOR_STACK -Base $base -Chromium $src -Since '2021-01-01' | Out-String
Check 'list: older results are skipped' "$($out -match '\b9 are a patch''s code') $($out -match '\b3 results files from before 2021-01-01')" 'True True'
$out = & "$inc/tools/list-leaked-names.ps1" -Results $root -Stack $env:INCUBATOR_STACK -Base $base -Chromium $src -Since (Get-Date).AddDays(1) | Out-String
Check 'list: nothing new enough' ($out -match 'Nothing else was found') $true
# Sorted by length: how brackets sort depends on whether .NET has language data (ICU) on this computer.
Check 'fast: attempts say which features were on' ((@($heads | ForEach-Object { "[$($_.features -join ',')]" }) | Sort-Object Length) -join ' ') '[] [Foo] [Bar,Foo]'
$i = $got['lists-a'].regressions.items | Where-Object test -like '*/shaky.html'
Check 'fast: unsteady one has its switches too' "$($i.status) $($i.features -join ',')" 'unsteady Bar,Foo'
# Plain Chromium always fails it, and so does the build with every feature off: neither may excuse it.
& "$d/project-incubator/daily/repeat-flaky.ps1" -Proposal lists-a -Chromium $src -ProposalRepos $html -PlainTarget Plain -OutRoot "$root/repeat" -NoPush | Out-Host
$i = (Get-Content "$html/lists-a/patch/results.json" -Raw | ConvertFrom-Json).gates.regressions.items | Where-Object test -like '*/shaky.html'
Check 'repeat: never excused as flaky' "$($i.status) $($i.reason -match '4 of 100 with only Bar, Foo on')" 'unsteady True'
$confirmed = @(& $entry @{ features = @('Bar', 'Foo') })
foreach ($c in @(@('Bar', 'Foo'), 'flaky in Chromium'), @(@('Foo'), 'unsteady'), @(@(), 'unsteady')) {
  $i = @(& $items); if ($c[0]) { $i[0].features = $c[0] }
  Set-ConfirmedVerdicts $i 'one' 'v' 'Asan' 'r' $confirmed; Check "confirmed list, features $($c[0])" $i[0].status $c[1]
}
# A crash is still a crash when it also crashes with every proposal off.
$i = @([ordered]@{ test = 'webexposed/listing.html'; status = 'failed'; signatures = @('CRASH: x'); features = @('Foo') })
Set-RerunVerdicts $i @{ 'webexposed/listing.html' = @{ status = 'failed'; signatures = @('CRASH: x') } } @{ 'webexposed/listing.html' = @{ status = 'passed' } }
Check 'expected files: a crash with the features off too' "$($i[0].status) $($i[0].recheck)" 'failed True'
# And when it doesn't crash there, whether that run fails or passes, although the rerun with the editors' features passes.
foreach ($sig in 'CRASH: x', 'LEAK: leak detected') { foreach ($o in @{ status = 'failed'; signatures = @('FAIL: text diff') }, @{ status = 'passed' }) {
  $i = @([ordered]@{ test = 'webexposed/listing.html'; status = 'failed'; signatures = @($sig); features = @('Foo') })
  Set-RerunVerdicts $i @{ 'webexposed/listing.html' = $o } @{ 'webexposed/listing.html' = @{ status = 'passed' } }
  Check "expected files: $sig, $($o.status) with the features off" "$($i[0].status) $($i[0].recheck)" 'failed True'
} }
$env:INCUBATOR_STACK = $null

# While a patch is being written, its version comes from its branch, and matches the file exported from it, also where
# git's output isn't read as UTF-8, as on Windows.
$encoding = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.Encoding]::Latin1
Q -C $src checkout -q -b incubator/two; Write-Text "$src/new.txt" "a`nb – é`n"; Q -C $src add new.txt; Q -C $src commit -q -m 'two, newer'
$gates = & "$d/project-incubator/daily/gates.ps1" -Proposal two -Repo $css -Chromium $src -Skip performance, memory, regressions
[Console]::OutputEncoding = $encoding
Check 'version from the branch' ($gates.works.patch_version -ne (Get-PatchVersion "$css/two/patch/two.patch")) $true
Q -C $src format-patch -1 "--output=$root/two.patch" incubator/two
Check 'same version once exported' $gates.works.patch_version (Get-PatchVersion "$root/two.patch")

# A patch that needs another one isn't tested without it: neither passed nor failed.
$s = @{ a = @{ depends_on = @('b') }; b = @{ depends_on = @('c', 'a') }; d = @{} }
Check 'needs: also what a needed patch needs' "$(Get-MissingPatches @('b') $s)|$(Get-MissingPatches @('d') $s)|$(Get-MissingPatches $null $s)|$(Get-MissingPatches @('x', 'y') $s)|$(Get-MissingText @('x', 'y'))" "c|||x y|it needs x and y, which aren't in this build"
$file = "$css/two/patch/patch.json"; $kept = Get-Content $file -Raw; $stackWas = $env:INCUBATOR_STACK; $env:INCUBATOR_STACK = $null
function Needs($what) { $m = $kept | ConvertFrom-Json -AsHashtable; $m.depends_on = @($what); Write-Text $file ($m | ConvertTo-Json -Depth 8) }
$two = { $g = & "$d/project-incubator/daily/gates.ps1" -Proposal two -Repo $css -Chromium $src -Skip performance, memory; "$($g.works.ok) $($g.regressions.ok) $($g.works.detail)" }
$runs = @(Get-Content "$env:FAKE_SCENARIO.log").Count
Needs gone; Check 'gates: a needed patch that isn''t there' "$(& $two) $(@(Get-Content "$env:FAKE_SCENARIO.log").Count - $runs)" "  Not run: it needs gone, which isn't in this build 0"
Needs four; Check 'gates: in a checkout of its own, a needed patch is there when its feature is' ((& $two) -match 'Not run') $false
Write-Text "$root/needs.json" '{ "two": { "depends_on": ["four"] } }'; $env:INCUBATOR_STACK = "$root/needs.json"
Check 'gates: with a list of the build, that decides' ((& $two) -match 'it needs four, which') $true
Remove-Item "$env:FAKE_SCENARIO.log"; $before = git -C $css rev-parse HEAD
$out = pwsh -NoProfile -File "$d/project-incubator/daily/fast-pass.ps1" -Names two -Total 1 -OutRoot "$root/fast" 2>&1 | Out-String
Check 'fast: not tested, nothing published' "$LASTEXITCODE $($out -match "=== not tested: two, because it needs four, which isn't in this build") $(Test-Path "$env:FAKE_SCENARIO.log") $((git -C $css rev-parse HEAD) -eq $before)" '0 True False True'
[IO.File]::WriteAllText($file, $kept); $env:INCUBATOR_STACK = $stackWas

# Test names reach run_web_tests whole, whatever is in them, and however many there are: on Windows vpython3 is a .cmd, run by
# cmd.exe, which splits at &, replaces %PATH% and refuses more than 8,191 characters.
. "$inc/daily/web-tests.ps1"; Push-Location $src
$names = @('fast/pass.html?a=1&b=2', 'fast/pass.html?%PATH%^|<>"', 'fast\') + @(1..400 | ForEach-Object { "fast/pass.html?variant-number-$_" })
Start-TestRunner @('-t', 'Default', "--results-directory=$root/amp") "$root/amp" $names | Out-Null
Check 'test names reach run_web_tests whole' ((@(Get-Content "$env:FAKE_SCENARIO.log" -Tail 1 | ConvertFrom-Json) | Select-Object -Last $names.Count) -join ' ') ($names -join ' ')
function Refused($arguments, $tests) { try { Start-TestRunner $arguments "$root/amp" $tests | Out-Null; 'ran' } catch { $_.Exception.Message -replace ':.*' } }
Check 'a name that a list would cut is refused' (Refused @('-t', 'Default') @('fast/pass.html?a#b')) "A test name has a space or #, so it can't be listed for run_web_tests"
Check 'an argument that cmd.exe would change is refused' (Refused @('-t', 'Default', '--results-directory=a&b') @('fast/pass.html')) 'A run_web_tests argument has a space or another character that a command line changes'
Pop-Location
# A rerun that left a test out never excuses it.
$i = [pscustomobject]@{ test = 'a.html'; status = 'failed'; crashed_once = $false; features = @(); signatures = @('FAIL: x'); reason = ''; recheck = $false }
Set-RerunVerdicts @($i) @{} @{ 'a.html' = [pscustomobject]@{ status = 'passed' } }
Check 'no result with every feature off: not excused' $i.status 'failed'

$history.Kill()
if ($env:KEEP) { "kept $root" } else { Remove-Item -Recurse -Force $root }
"$($script:count - $script:bad) of $($script:count) checks passed"
exit [int]($script:bad -gt 0)
