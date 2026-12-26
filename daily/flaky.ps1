# Shared by gates.ps1, fast-pass.ps1 and repeat-flaky.ps1 (dot-sourced): what the checks do with a test that sometimes
# passes and sometimes fails. The rules are in CLAUDE.md, "Flaky tests".
#
# Statuses that count against a patch: a retry that passes doesn't clear a test.
$CountedStatuses = 'failed', 'unsteady', 'less steady', 'unsteady proposal test'
$FlakyRepeats = 100        # runs each way before the first verdict
$FlakyRepeatsMax = 300     # runs each way when the first verdict is "undecided"
$FlakyMargin = 0.10        # the feature may add less than this to the failure rate, with 95% confidence
$FlakyMinFailures = 3      # failures needed with the feature off, and in plain Chromium
$FlakyDays = 14            # how long a confirmed entry lasts; a new Chromium revision ends it sooner

# The switches for a patch's web tests. content_shell and Chrome keep only the last --enable-blink-features and
# --disable-blink-features, so each is given once, with the patch's driver_flags merged in. What driver_flags turns off
# is turned off on both sides of a comparison, so that the feature is the only difference.
#   On   the feature on.   Off   every proposal off.   Own   every other proposal off.
# run_web_tests turns on every feature with status "experimental", which is every proposal in the build. Turning off the
# umbrella features doesn't turn those off (implied_by only adds a way to turn one on), so Off and Own name each one.
# Set-ProposalFeatures reads them from the tree that was built; call it before Get-FeatureArgs.
$ProposalFeatures = @()
function Set-ProposalFeatures([string]$Chromium) {
  $file = "$Chromium/third_party/blink/renderer/platform/runtime_enabled_features.json5"; $name = $null
  $script:ProposalFeatures = @(foreach ($line in [IO.File]::ReadAllLines($file)) {
    if ($line -match '^\s*(?:\{\s*)?name:\s*"(\w+)"') { $name = $Matches[1]; if ($name -match '^(HTML|CSS|JavaScript)Additions$') { $name } }
    if ($line -match 'implied_by:.*"(HTML|CSS|JavaScript)Additions"') { $name }
  }) | Select-Object -Unique
  if (-not $script:ProposalFeatures) { throw "No proposal features in $file" }
}
function Get-FeatureArgs($meta, [ValidateSet('On', 'Off', 'Own')][string]$Side) {
  $flags = @($meta.driver_flags | Where-Object { $_ })
  function Names($switch) { @($flags | Where-Object { $_ -like "--$switch-blink-features=*" } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' }) }
  if ($Side -ne 'On' -and -not $ProposalFeatures) { throw 'Call Set-ProposalFeatures first' }
  $on = @(); $off = @(Names 'disable')
  if ($Side -eq 'Off') { $off = @($meta.flag) + $ProposalFeatures + $off } else { $on = @($meta.flag) + @(Names 'enable') }
  if ($Side -eq 'Own') { $off = @($ProposalFeatures | Where-Object { $_ -notin $on }) + $off }
  $on = @($on | Where-Object { $_ } | Select-Object -Unique); $off = @($off | Where-Object { $_ } | Select-Object -Unique)
  if ($on.Count) { "--enable-blink-features=$($on -join ',')" }
  if ($off.Count) { "--disable-blink-features=$($off -join ',')" }
  $flags | Where-Object { $_ -notmatch '^--(enable|disable)-blink-features=' }
}

# What kind of failure this is, so that two failures can be compared: the result and its first message, without the parts
# that differ from run to run (numbers, addresses, paths).
function Get-FailureSignature([string]$type, [string]$message) {
  $m = ($message -split "`n" | ForEach-Object Trim | Where-Object { $_ } | Select-Object -First 3) -join ' '
  $m = $m -replace '(?:[A-Za-z]:|\.\.)?[\\/][^\s:()"'']*[\\/]', '' -replace '\b0x[0-9a-fA-F]+\b|\b[0-9A-Fa-f]{12,}\b', '#' -replace '\d+(\.\d+)?', '#' -replace '\s+', ' '
  if ($m.Length -gt 200) { $m = $m.Substring(0, 200) }
  "$($type): $m".TrimEnd(' ', ':')
}

# run_web_tests --write-run-histories-to: every attempt of every test, as test -> list of attempts in order.
# -Prefix keeps one virtual suite's tests and takes "virtual/<prefix>/" off their names.
function Read-Attempts([string]$Path, [string]$Prefix) {
  $tests = @{}
  if (-not (Test-Path $Path)) { return $tests }
  $json = Get-Content $Path -Raw
  $start = if ($Prefix) { "virtual/$Prefix/" } else { '' }
  foreach ($r in ($json | ConvertFrom-Json).run_histories) {
    $name = $r.test_name
    if ($r.type -eq 'SKIP' -or -not $name.StartsWith($start, [StringComparison]::Ordinal)) { continue }
    $name = $name.Substring($start.Length)
    $messages = @(@($r.failures.message) | Where-Object { $_ })
    $leak = [bool]@($messages | Where-Object { $_ -like 'leak detected*' }).Count
    $message = if ($leak) { 'leak detected' } elseif ($r.type -eq 'CRASH') { "$($r.crash_site)" } elseif ($r.failure_reason.primary_error_message) { $r.failure_reason.primary_error_message } else { $messages -join '; ' }
    if (-not $tests.ContainsKey($name)) { $tests[$name] = [Collections.Generic.List[object]]::new() }
    $tests[$name].Add([pscustomobject]@{
      type = $r.type; leak = $leak; expected = @($r.expected_results)
      seconds = [math]::Round([double]($r.total_run_time ?? 0), 2); worker = $r.worker_number
      signature = $(if ($r.type -ne 'PASS') { Get-FailureSignature $(if ($leak) { 'LEAK' } else { $r.type }) $message }) })
  }
  $tests
}

# Whether two sets of failures are the same kind. Without attempt records (older runs), nothing says they differ.
function Test-SameFailure($a, $b) {
  $a = @($a | Where-Object { $_ }); $b = @($b | Where-Object { $_ })
  if (-not $a.Count -or -not $b.Count) { return $true }
  [bool]@($a | Where-Object { $_ -in $b }).Count
}

# What the items of the feature-off and own-feature reruns say about the tests that didn't pass with the feature on.
# Both reruns must allow 3 retries, so that "failed" means it failed four times out of four.
function Test-Crash($Signatures) { [bool]@($Signatures | Where-Object { $_ -match '^(CRASH|LEAK)\b' }).Count }
function Set-RerunVerdicts($Items, $Off, $Own) {
  foreach ($i in $Items) {
    $o = $Off[$i.test]
    if ($i.status -eq 'failed' -and -not $i.crashed_once) {
      if ($o.status -in 'failed', 'known failure' -and (Test-Crash $i.signatures)) {
        # The patches' code is still in the build with every feature off, so this can be a patch's crash all the same.
        $i.recheck = $true; $i.reason = 'Crashed or leaked memory, also with every proposal feature turned off. The patches'' code is still in that build, so it counts until the same crash is seen in plain Chromium.'
      } elseif ($o.status -in 'failed', 'known failure' -and -not $o.crashed_once) {
        if (Test-SameFailure $i.signatures $o.signatures) {
          $i.status = 'known failure'; $i.reason = 'Also fails with every proposal feature turned off in this build, four times out of four, so no proposal caused it.'
        } else { $i.reason = 'Failed. It also fails with every proposal feature turned off, but in a different way, so it still counts against this patch.' }
      } elseif ($o.status -eq 'unsteady') {
        $i.recheck = $true; $i.reason = 'Failed every time with this patch, and only some of the time with every proposal feature turned off. It still counts against this patch.'
      } elseif ($Own[$i.test].status -in 'passed', 'expected failure') {
        $i.status = 'known failure'; $i.reason = 'Passes with only this feature on, and with every proposal feature off: another proposal in the combined build causes it.'
      }
    }
  }
}

# Tests that Chromium lists as sometimes failing are never retried or reported, whatever they do. The ones that didn't pass
# are run four more times with the feature on and off ($On, $Off: from Read-Attempts). One that never passes with the
# feature on, and does with it off, counts until it's checked.
function Set-ListedVerdicts($Items, $On, $Off) {
  foreach ($i in $Items | Where-Object listed) {
    $a = @($On[$i.test] | Where-Object { $_ }); $b = @($Off[$i.test] | Where-Object { $_ })
    if (-not $a.Count -or -not $b.Count -or 'PASS' -in $a.type) { continue }
    $passes = @($b | Where-Object type -eq 'PASS').Count
    if ($passes) {
      $i.status = 'unsteady'; $i.recheck = $true; $i.signatures = @($a.signature | Select-Object -Unique)
      $i.reason = "Chromium lists this test as sometimes failing, but it failed all $($a.Count + 1) times with this patch and passed $passes of $($b.Count) times with the feature off."
    }
  }
}

# The patch's version for the confirmed list: a hash of the lines it adds and removes, so a rebase doesn't change it.
function Get-PatchVersion([string]$File) {
  if (-not (Test-Path $File)) { return $null }
  Get-PatchTextVersion ([IO.File]::ReadAllLines($File))
}
# Git's output as UTF-8 lines, split as ReadAllLines does; nothing when git fails. PowerShell itself reads a program's output
# in the console's encoding, which on Windows garbles anything but ASCII, so a patch read that way gets another version.
function Read-Git([string[]]$Arguments) {
  $start = [Diagnostics.ProcessStartInfo]::new('git'); foreach ($a in $Arguments) { $start.ArgumentList.Add($a) }
  $start.WorkingDirectory = $PWD.ProviderPath; $start.RedirectStandardOutput = $true; $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
  $p = [Diagnostics.Process]::Start($start)
  $lines = [Collections.Generic.List[string]]::new()
  while ($null -ne ($line = $p.StandardOutput.ReadLine())) { $lines.Add($line) }
  $p.WaitForExit()
  if (-not $p.ExitCode) { , $lines.ToArray() }
}
function Get-PatchTextVersion([string[]]$Text) {
  $lines = $Text -match '^(diff --git |[+-])' -notmatch '^(\+\+\+|---) '
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($lines -join "`n")))).Substring(0, 16).ToLower()
}

# Which kind of computer ran the tests. Never its name: these files are public.
function Get-TestPlatform { $env:INCUBATOR_PLATFORM ?? $(if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }) }

$ConfirmedFile = Join-Path (Split-Path $PSScriptRoot) 'config/flaky-confirmed.json'
function Read-Confirmed([string]$File = $ConfirmedFile) {
  if (Test-Path $File) { @((Get-Content $File -Raw | ConvertFrom-Json).entries | Where-Object { $_ }) } else { @() }
}
function Test-Live($entry, [string]$Revision, [datetime]$Now = [datetime]::UtcNow) {
  $ends = if ($entry.expires -is [datetime]) { $entry.expires.ToUniversalTime() } else { [datetime]::Parse($entry.expires, [cultureinfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal') }
  $entry.revision -eq $Revision -and $Now -lt $ends
}

# Marks unsteady tests that repeat-flaky.ps1 confirmed for this patch, build, kind of computer, failure and revision.
# A test that failed every attempt isn't excused by the list, whatever it says.
function Set-ConfirmedVerdicts($Items, [string]$Proposal, [string]$PatchVersion, [string]$Build, [string]$Revision, $Entries, [datetime]$Now = [datetime]::UtcNow) {
  if (-not $PatchVersion) { return }
  foreach ($i in $Items | Where-Object { $_.status -eq 'unsteady' -or ($_.status -eq 'failed' -and (Test-Crash $_.signatures) -and $_.test -notlike "wpt_internal/$Proposal/*") }) {
    if ($i.listed -or -not @($i.signatures | Where-Object { $_ }).Count) { continue }
    $hit = @($Entries | Where-Object { $_.test -eq $i.test -and $_.build -eq $Build -and $_.platform -eq (Get-TestPlatform) -and $_.proposal -eq $Proposal -and
      $_.patch_version -eq $PatchVersion -and (Test-Live $_ $Revision $Now) }) | Select-Object -First 1
    if ($hit -and -not @($i.signatures | Where-Object { $_ -notin $hit.signatures }).Count) {
      if ($i.status -eq 'failed' -and -not $hit.crash) { continue }   # an entry excuses a crash only if it's for one
      $i.status = $(if ($hit.crash) { 'known failure' } else { 'flaky in Chromium' }); $i.recheck = $false; $i.reason = $hit.reason
    }
  }
}

# Wilson interval (one-sided 95% each end) for k failures in n runs.
function Get-Wilson([int]$k, [int]$n) {
  $z = 1.645; $p = $k / $n; $d = 1 + $z * $z / $n; $c = ($p + $z * $z / (2 * $n)) / $d
  $h = $z * [math]::Sqrt($p * (1 - $p) / $n + $z * $z / (4 * $n * $n)) / $d
  @(($c - $h), ($c + $h))
}
# 95% limits (Newcombe) for how much higher the failure rate is with the feature on.
function Get-RateDifference([int]$OnFailed, [int]$OnRuns, [int]$OffFailed, [int]$OffRuns) {
  $p1 = $OnFailed / $OnRuns; $p0 = $OffFailed / $OffRuns
  $w1 = Get-Wilson $OnFailed $OnRuns; $w0 = Get-Wilson $OffFailed $OffRuns
  [pscustomobject]@{ low = $p1 - $p0 - [math]::Sqrt([math]::Pow($p1 - $w1[0], 2) + [math]::Pow($w0[1] - $p0, 2))
                     high = $p1 - $p0 + [math]::Sqrt([math]::Pow($w1[1] - $p1, 2) + [math]::Pow($p0 - $w0[0], 2)) }
}

# Counts one test's attempts. Runs that never finished (none expected) aren't counted as passes.
function Measure-Attempts($Attempts) {
  $a = @($Attempts | Where-Object { $_ })
  $bad = @($a | Where-Object type -ne 'PASS')
  [pscustomobject]@{ runs = $a.Count; failed = $bad.Count; signatures = @($bad.signature | Where-Object { $_ } | Select-Object -Unique)
                     crashed = [bool]@($bad | Where-Object { $_.type -eq 'CRASH' -or $_.leak }).Count }
}

# The verdict on a repeated test, from Measure-Attempts of each side ($Plain is $null when there's no plain Chromium
# build to compare with). Only "flaky" excuses a test.
#   crash        crashed or leaked with the feature on: never excused as flaky
#   flaky        about as flaky with the feature off, in the same way, and flaky in plain Chromium too
#   less steady  fails more often with the feature on, or in a way it doesn't with it off
#   needs plain  everything but plain Chromium is shown
#   undecided    more runs could settle it
#   not seen     never failed again on either side
function Get-FlakyVerdict($On, $Off, $Plain) {
  if (-not $On.runs -or -not $Off.runs) { return 'undecided' }
  if ($On.crashed) {
    # The one crash that isn't held against a patch: plain Chromium crashes in the same place, and no less often.
    # A leak, or a crash with no place recorded, can't be shown to be the same one.
    if ($Plain -and $Plain.failed -ge $FlakyMinFailures -and -not @($On.signatures | Where-Object { $_ -notmatch '^CRASH: .' }).Count -and -not @($On.signatures | Where-Object { $_ -notin $Plain.signatures }).Count -and
        (Get-RateDifference $On.failed $On.runs $Plain.failed $Plain.runs).high -lt $FlakyMargin) { return 'crashes in Chromium' }
    return 'crash'
  }
  if (-not $On.failed -and -not $Off.failed) { return $(if ($On.runs -lt $FlakyRepeatsMax) { 'undecided' } else { 'not seen' }) }
  $d = Get-RateDifference $On.failed $On.runs $Off.failed $Off.runs
  if ($d.low -gt 0) { return 'less steady' }
  if ($Off.failed -ge $FlakyMinFailures -and @($On.signatures | Where-Object { $_ -notin $Off.signatures }).Count) { return 'less steady' }
  if ($Off.failed -ge $FlakyMinFailures -and $d.high -lt $FlakyMargin) {
    if (-not $Plain -or -not $Plain.runs) { return 'needs plain' }
    if ($Plain.failed -ge $FlakyMinFailures -and (Test-SameFailure $On.signatures $Plain.signatures)) { return 'flaky' }
    return $(if ($Plain.runs -lt $FlakyRepeatsMax) { 'undecided' } else { 'less steady' })
  }
  'undecided'
}

# A gate's result from its items. summary is what run_web_tests said, kept so the detail can be written again later.
function Get-GateResult($Items, [string]$Summary) {
  $counted = @($Items | Where-Object { $_.status -in $CountedStatuses })
  $new = @($counted | Where-Object status -eq 'failed'); $unsteady = @($counted | Where-Object status -ne 'failed')
  $known = @($Items | Where-Object status -eq 'known failure'); $flaky = @($Items | Where-Object status -eq 'flaky in Chromium')
  $detail = $Summary.Trim()
  if ($known) { $detail += " $($known.Count) of them also fail without the feature." }
  if ($flaky) { $detail += " $($flaky.Count) $(if ($flaky.Count -eq 1) { 'is' } else { 'are' }) flaky in Chromium with or without the patch." }
  if ($unsteady) { $detail += ' Unsteady: ' + ($unsteady.test -join ', ') + '.' }
  if ($new) { $detail += ' New failures: ' + ($new.test -join ', ') }
  @{ ok = (-not $counted); detail = $detail.Trim(); summary = $Summary.Trim(); items = @($Items) }
}

# Saves every attempt that wasn't a plain first-try pass as JSON lines, one file per run, for working out flakiness later:
# data/attempts/<day>/<time>-<label>.jsonl. The first line describes the run and counts the plain passes.
function Save-Attempts($Attempts, [hashtable]$Run, [string]$Root = ($env:INCUBATOR_ATTEMPTS ?? (Join-Path (Split-Path $PSScriptRoot) 'data/attempts'))) {
  if (-not $Attempts.Count) { return }
  $now = [datetime]::UtcNow
  $lines = [Collections.Generic.List[string]]::new(); $plain = 0; $workers = [Collections.Generic.HashSet[int]]::new()
  foreach ($test in $Attempts.Keys | Sort-Object) {
    $list = @($Attempts[$test]); foreach ($a in $list) { if ($null -ne $a.worker) { [void]$workers.Add([int]$a.worker) } }
    if ($list.Count -eq 1 -and $list[0].type -eq 'PASS') { $plain++; continue }
    if ($Run.repeats) {   # a repeat run: counts, not a line for each of hundreds of runs
      $m = Measure-Attempts $list
      $lines.Add(([ordered]@{ test = $test; runs = $m.runs; failed = $m.failed; seconds = [math]::Round(($list | Measure-Object seconds -Average).Average, 2); failures = $m.signatures } | ConvertTo-Json -Compress)); continue
    }
    $n = 0
    foreach ($a in $list) { $n++; $lines.Add(([ordered]@{ test = $test; attempt = $n; result = $a.type; seconds = $a.seconds; failure = $a.signature } | ConvertTo-Json -Compress)) }
  }
  $head = [ordered]@{ time = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); platform = Get-TestPlatform; at_once = $workers.Count; first_try_passes = $plain }
  foreach ($k in $Run.Keys | Sort-Object) { $head[$k] = $Run[$k] }
  $dir = Join-Path $Root $now.ToString('yyyy-MM-dd'); New-Item -ItemType Directory -Force $dir | Out-Null
  $name = "$($now.ToString('HHmmss'))-$(($Run.label ?? 'run') -replace '[^\w-]', '-')"
  $file = Join-Path $dir "$name.jsonl"
  for ($n = 2; Test-Path $file; $n++) { $file = Join-Path $dir "$name-$n.jsonl" }   # two runs in the same second
  $text = ((@($head | ConvertTo-Json -Compress) + $lines) -join "`n") + "`n"
  [IO.File]::WriteAllText($file, $text, [Text.UTF8Encoding]::new($false))
}

# A proposal's own tests must pass every time, so one that passed only on a retry is its own status and is never excused.
function Set-OwnTestVerdicts($Items, [string]$OwnFolder) {
  foreach ($i in $Items | Where-Object { $_.status -eq 'unsteady' -and $_.test -like "$OwnFolder/*" }) {
    $i.status = 'unsteady proposal test'
    $i.reason = "This proposal's own test doesn't pass every time ($($i.actual)). The test and the patch are both checked against the spec."
  }
}
