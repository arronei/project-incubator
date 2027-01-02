# Shared by gates.ps1, fast-pass.ps1 and repeat-flaky.ps1 (dot-sourced): what the checks do with a test that sometimes
# passes and sometimes fails. The rules are in CLAUDE.md, "Flaky tests".
#
# Statuses that count against a patch: a retry that passes doesn't clear a test.
$CountedStatuses = 'failed', 'unsteady', 'less steady', 'unsteady proposal test'
$FlakyRepeats = 100        # runs each way before the first verdict
$FlakyRepeatsMax = 300     # runs each way when the first verdict is "undecided"
$FlakyRepeatsLong = 1000   # and when it still is then (Arron, 2026-12-30), for a test that plain Chromium can clear. The margin stays the same
$FlakyMargin = 0.10        # the feature may add less than this to the failure rate, with 95% confidence
$FlakyMinFailures = 3      # failures needed with the feature off, and in plain Chromium
$FlakyDays = 14            # how long a confirmed entry lasts; a new Chromium revision ends it sooner

# The switches for a patch's web tests. content_shell and Chrome keep only the last --enable-blink-features and
# --disable-blink-features, so each is given once, with the patch's driver_flags merged in. What driver_flags turns off
# is turned off on both sides of a comparison, so that the feature is the only difference.
#   On   the feature on.   Off   every proposal off.   Own   every other proposal off, except those named in -With.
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
function Get-FeatureArgs($meta, [ValidateSet('On', 'Off', 'Own')][string]$Side, [string[]]$With = @()) {
  $flags = @($meta.driver_flags | Where-Object { $_ })
  function Names($switch) { @($flags | Where-Object { $_ -like "--$switch-blink-features=*" } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' }) }
  if ($Side -ne 'On' -and -not $ProposalFeatures) { throw 'Call Set-ProposalFeatures first' }
  $on = @(); $off = @(Names 'disable')
  if ($Side -eq 'Off') { $off = @($meta.flag) + $ProposalFeatures + $off } else { $on = @($meta.flag) + @(Names 'enable') + $With }
  if ($Side -eq 'Own') { $off = @($ProposalFeatures | Where-Object { $_ -notin $on }) + $off }
  $on = @($on | Where-Object { $_ } | Select-Object -Unique); $off = @($off | Where-Object { $_ } | Select-Object -Unique)
  if ($on.Count) { "--enable-blink-features=$($on -join ',')" }
  if ($off.Count) { "--disable-blink-features=$($off -join ',')" }
  $flags | Where-Object { $_ -notmatch '^--(enable|disable)-blink-features=' }
}

# Tests whose expected file a patch edits. In a combined build that file holds the names of every patch that edits it, so
# such a test can't pass with every proposal off, or with only one of them on. Its Own rerun therefore turns on every
# feature whose patch edits the same file. Every other test keeps its exact switches.
# $INCUBATOR_STACK lists what's in the build: { "<proposal>": { "file": "<the patch file that was stacked>",
# "regression_tests": [the tests that this patch's own checks run in this build], "depends_on": [the patches it needs], ... } }.
# Save-Stack writes it. A patch that was held back isn't in it. Without the list no test is treated this way.
$ExpectedEditors = @{}   # a path under web_tests, without "-expected.txt" -> the patches that edit it
$StackedPatches = @()    # name, features, the names it declares, and lines: what the patch adds outside web_tests
$ExpectedRoot = ''
$StackBase = ''          # the Chromium commit under the patches
$OutputSince = [datetime]::MinValue   # a test's output from before this is left over from an earlier run, and never read
function Test-Output([string]$File) { (Test-Path -LiteralPath $File) -and (Get-Item -LiteralPath $File).LastWriteTime -ge $OutputSince }
# $Entries: name -> @{ built; file; ... }. The files are copied beside the list, because their checkouts move on before the tests.
function Save-Stack([string]$Path, $Entries) {
  $dir = "$Path.patches"; Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force $dir | Out-Null
  foreach ($name in @($Entries.Keys)) { Copy-Item $Entries[$name].file "$dir/$name.patch"; $Entries[$name].file = "$dir/$name.patch" }
  $Entries | ConvertTo-Json -Depth 5 | Set-Content $Path
}
function Read-Stack([string]$Path = $env:INCUBATOR_STACK) { if ($Path -and (Test-Path $Path)) { Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable } }
# The patches that $Needs names ("depends_on" in patch.json) and that aren't in the build, also those that one of them needs.
# Without them a patch's tests say nothing about it, so it isn't tested: that isn't a pass, a failure or an unsteady test, and its last results stay.
function Get-MissingPatches($Needs, $Stack) {
  $seen = @{}; $todo = [Collections.Generic.Queue[string]]::new([string[]]@($Needs | Where-Object { $_ }))
  while ($todo.Count) {
    $n = $todo.Dequeue(); if ($seen[$n]) { continue }; $seen[$n] = $true
    if (-not $Stack.Contains($n)) { $n; continue }
    foreach ($m in @($Stack[$n].depends_on | Where-Object { $_ })) { $todo.Enqueue($m) }
  }
}
function Get-MissingText($Missing) { $m = @($Missing); "it needs $($m -join ' and '), which $(if ($m.Count -eq 1) { "isn't" } else { "aren't" }) in this build" }
function Set-ExpectedEditors([string]$Chromium, [string]$Stack = $env:INCUBATOR_STACK, [string]$Base = 'origin/main') {
  $script:StackBase = $Base; $script:NewNames = @{}
  $script:ExpectedEditors = @{}; $script:StackedPatches = @(); $script:ExpectedRoot = "$Chromium/third_party/blink/web_tests"
  if (-not $Stack -or -not (Test-Path $Stack)) { return }
  $list = Get-Content $Stack -Raw | ConvertFrom-Json -AsHashtable
  $script:StackedPatches = @(foreach ($name in $list.Keys | Sort-Object) {
    if (-not $list[$name].file) { continue }
    $text = [IO.File]::ReadAllLines($list[$name].file)
    if ($list[$name].built -and (Get-PatchTextVersion $text) -ne $list[$name].built) { throw "$($list[$name].file) isn't the version that was built" }
    $path = ''; $edits = [Collections.Generic.List[string]]::new(); $names = [Collections.Generic.List[string]]::new()
    $idl = [Collections.Generic.List[string]]::new(); $code = [Collections.Generic.List[string]]::new(); $declared = [Collections.Generic.HashSet[string]]::new()
    foreach ($line in $text) {
      if ($line.StartsWith('+++ ')) {
        $path = ($line.Substring(4) -replace '^b/').TrimEnd("`t")
        if ($path -match '^third_party/blink/web_tests/(.+)-expected\.txt$') { $edits.Add($Matches[1]) }
      } elseif ($line.StartsWith('diff --git ')) { $path = ''
      } elseif ($line.StartsWith('+') -and $path -and $path -notlike 'third_party/blink/web_tests/*') {
        if ($path -like '*/runtime_enabled_features.json5' -and $line -match '^\+\s*(?:\{\s*)?name:\s*"(\w+)"') { $names.Add($Matches[1]) }
        if ($path -match '\.(idl|json5)$') { foreach ($m in [regex]::Matches(($line.Substring(1) -replace '//.*'), '[A-Za-z_][\w-]+')) { [void]$declared.Add($m.Value) } }
        if ($path -like '*.idl') { $idl.Add($line.Substring(1)) } else { $code.Add($line.Substring(1)) }
      }
    }
    $patch = [pscustomobject]@{ name = $name; tests = @($list[$name].regression_tests | Where-Object { $_ }); idl = $idl; code = $code; declared = @($declared | Sort-Object)
      features = @($names | Where-Object { $_ -in $ProposalFeatures -and $_ -notmatch '^(HTML|CSS|JavaScript)Additions$' } | Select-Object -Unique) }
    foreach ($e in $edits | Select-Object -Unique) { $script:ExpectedEditors[$e] = @($script:ExpectedEditors[$e] | Where-Object { $_ }) + $patch }
    $patch
  })
}
# The patches that edit the expected file this test uses here. Chromium takes the first copy it finds: the test's own
# folder under platform/ first, then the shared one, and for a virtual test its own copies before the base test's.
function Get-ExpectedEditors([string]$Test) {
  if (-not $ExpectedEditors.Count) { return }
  $query = $Test.IndexOf('?'); $path = if ($query -lt 0) { $Test } else { $Test.Substring(0, $query) }
  $base = ($path -replace '\.[^./]+$') + $(if ($query -ge 0) { $Test.Substring($query) -replace '[~#%&*{}\\:<>?/|"]', '_' })
  $platforms = @(switch (Get-TestPlatform) { 'windows' { 'win' } 'mac' { 'mac' } default { 'linux', 'win' } })
  foreach ($name in @($base) + @(if ($base -match '^virtual/[^/]+/(.+)$') { $Matches[1] })) {
    $found = @()
    foreach ($p in $platforms) {
      # An OS version's folder, such as win10, may or may not be this computer's, so it counts beside the shared one.
      $found += @(Get-ChildItem "$ExpectedRoot/platform" -Directory -Filter "$p*" -ErrorAction SilentlyContinue | ForEach-Object { "platform/$($_.Name)/$name" } |
        Where-Object { Test-Path -LiteralPath "$ExpectedRoot/$_-expected.txt" })
      if ("platform/$p/$name" -in $found) { break }
    }
    if (-not @($found | Where-Object { $_ -in @($platforms | ForEach-Object { "platform/$_/$name" }) }) -and (Test-Path -LiteralPath "$ExpectedRoot/$name-expected.txt")) { $found += $name }
    if ($found) { return @($found | ForEach-Object { $ExpectedEditors[$_] } | Where-Object { $_ } | Sort-Object name -Unique) }
  }
}
# Notes on each such test which features its Own rerun has on: this patch's, and those of every patch that edits its file.
# The proposal's own tests (-OwnFolder) aren't rerun, so they get no note.
function Set-SharedFeatures($Items, $meta, [string]$OwnFolder) {
  $mine = @(Get-FeatureArgs $meta 'On' | Where-Object { $_ -like '--enable-blink-features=*' } | ForEach-Object { ($_ -split '=', 2)[1] -split ',' })
  foreach ($i in $Items | Where-Object { $_.status -notin 'passed', 'skipped' -and $_.test -notlike "$OwnFolder/*" }) {
    if ($editors = Get-ExpectedEditors $i.test) { $i.features = @(@($mine) + @($editors.features) | Where-Object { $_ } | Sort-Object -Unique) }
  }
}
# The Own reruns for these items: the tests that need the same switches together. Tests without a note come first, as ever.
function Get-OwnGroups($Items) {
  foreach ($g in $Items | Group-Object { "$($_.features -join ',')" } | Sort-Object Name) {
    [pscustomobject]@{ tests = @($g.Group.test); features = @($g.Name -split ',' | Where-Object { $_ }) }
  }
}
# The regression tests of a patch: those in patch.json, and those of the version that was stacked, which may be a newer one.
function Get-RegressionTests([string]$Proposal, $meta) {
  @(@($meta.regression_tests) + @(($StackedPatches | Where-Object name -eq $Proposal).tests) | Where-Object { $_ } | Select-Object -Unique)
}
function Test-Listed([string[]]$Tests, [string]$Test) { [bool]@($Tests | Where-Object { $Test -eq $_ -or $Test.StartsWith("$($_.TrimEnd('/'))/", [StringComparison]::Ordinal) }).Count }
# A patch whose code breaks a test with every feature off should run that test itself, so that the failure counts on its own
# page. This adds the test to its patch.json, for the next run, when the failure still counts where it was found.
# Get-NewRegressionTests only says what's missing where; Add-RegressionTests writes it, and returns the patch.json files it changed.
function Get-NewRegressionTests($Items, [string[]]$Repos) {
  foreach ($cause in @($Items.caused_by | Where-Object { $_ } | Select-Object -Unique)) {
    $file = @($Repos | ForEach-Object { "$_/$cause/patch/patch.json" } | Where-Object { Test-Path $_ }) | Select-Object -First 1
    if (-not $file) { continue }
    $meta = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable; $old = @($meta.regression_tests | Where-Object { $_ })
    $missing = @($Items | Where-Object { $cause -in $_.caused_by -and $_.status -eq 'failed' -and -not (Test-Listed $old $_.test) } | ForEach-Object test | Select-Object -Unique)
    if ($missing) { [pscustomobject]@{ proposal = $cause; file = $file; tests = $missing } }
  }
}
function Add-RegressionTests($Items, [string[]]$Repos) {
  foreach ($n in @(Get-NewRegressionTests $Items $Repos)) {
    $meta = Get-Content $n.file -Raw | ConvertFrom-Json -AsHashtable
    $meta.regression_tests = @($meta.regression_tests | Where-Object { $_ }) + $n.tests
    [IO.File]::WriteAllText($n.file, (($meta | ConvertTo-Json -Depth 8) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
    $n.file
  }
}

# Adds them in clean clones of the proposal repos and pushes. Someone may change the same file at any moment, so a push that's
# refused takes its own commit back and starts again on the new main. What isn't on GitHub yet (another commit whose push
# failed, or a change that isn't committed) is never thrown away: where that's in the way, nothing is added, and the failure
# goes on counting where it was found.
function Publish-RegressionTests($Items, [string[]]$Repos) {
  if (-not @($Items.caused_by | Where-Object { $_ })) { return }
  foreach ($repo in $Repos) {
    for ($try = 1; $try -le 3; $try++) {
      $done = $false
      git -C $repo fetch -q origin main
      git -C $repo merge -q --ff-only origin/main 2>&1 | Out-Null
      if ($LASTEXITCODE) {
        git -C $repo pull -q --rebase --autostash 2>&1 | Out-Null
        if ($LASTEXITCODE) { git -C $repo rebase --abort 2>&1 | Out-Null; break }
      }
      $files = @(Add-RegressionTests $Items $repo)
      if (-not $files) { $done = $true; break }
      $names = @($files | ForEach-Object { Split-Path (Split-Path (Split-Path $_)) -Leaf }) -join ', '
      git -C $repo commit -q -m "Regression tests that these patches break with their features off: $names" -- $files
      if ($LASTEXITCODE) { git -C $repo checkout -q HEAD -- $files; break }
      git -C $repo push -q 2>&1 | Out-Null
      if (-not $LASTEXITCODE) { "=== regression tests added: $names"; $done = $true; break }
      git -C $repo reset -q --keep HEAD~1   # only the commit just made
    }
    if (-not $done) { "=== couldn't add regression tests in $(Split-Path $repo -Leaf); the next run tries again" }
  }
}

# What a test printed with every proposal off that only a stacked patch can have put there: a name that the patch declares in
# an .idl or .json5 file (an interface, attribute, event, CSS property and so on), that no such file of plain Chromium has,
# and that the test itself doesn't mention. The patch's code then runs with its feature off.
$NewNames = @{}   # name -> whether plain Chromium lacks it
function Get-LeakedNames([string]$Results, [string]$Test) {
  if (-not $StackedPatches) { return }
  $file = "$Results/$($Test -replace '\.[^./]+$')"
  # Only what's wrong: the lines its expected file doesn't have, or everything but the passes when it has none.
  $lines = if (Test-Output "$file-diff.txt") { @(Get-Content -LiteralPath "$file-diff.txt" | Where-Object { $_ -match '^\+(?!\+\+ )' }) }
    elseif (Test-Output "$file-actual.txt") { @(Get-Content -LiteralPath "$file-actual.txt" | Where-Object { $_ -notmatch '^(\[PASS\]|PASS )' }) }
  $words = [Collections.Generic.HashSet[string]]::new([string[]]@([regex]::Matches(($lines -join "`n"), '[A-Za-z_][\w-]+').Value))
  if (-not $words.Count) { return }
  $source = $Test -replace '^virtual/[^/]+/' -replace '\?.*$' -replace '\.(window|any|worker)\..*html$', '.$1.js'
  $source = if (Test-Path -LiteralPath "$ExpectedRoot/$source") { [IO.File]::ReadAllText("$ExpectedRoot/$source") } else { '' }
  $found = @(foreach ($p in $StackedPatches) {
    $names = @($p.declared | Where-Object { $words.Contains($_) -and $source -cnotmatch "(?<![\w-])$([regex]::Escape($_))(?![\w-])" } | Where-Object {
      if (-not $NewNames.ContainsKey($_)) {
        git -C "$ExpectedRoot/../../.." grep -q -w -F -e $_ $StackBase -- 'third_party/blink/renderer/*.idl' 'third_party/blink/renderer/*.json5' 2>&1 | Out-Null
        if ($LASTEXITCODE -gt 1) { throw "Couldn't look for $_ in Chromium at $StackBase" }
        $NewNames[$_] = $LASTEXITCODE -eq 1
      }
      $NewNames[$_] })
    if ($names) { [pscustomobject]@{ patch = $p.name; names = $names } }
  })
  # Two patches can declare the same name: the fewest patches that explain every name are named, and all of those that
  # explain the same ones, because nothing tells them apart.
  $left = @($found.names | Select-Object -Unique)
  while ($left) {
    $best = @($found | ForEach-Object { [pscustomobject]@{ patch = $_; hits = @($_.names | Where-Object { $_ -in $left }) } } | Sort-Object { -$_.hits.Count } -Stable)
    $same = @($best | Where-Object { "$($_.hits)" -eq "$($best[0].hits)" })
    $same.patch; $left = @($left | Where-Object { $_ -notin $best[0].hits })
  }
}

# Which patches added the names that a test printed and its expected file lacks, from the run's own diff
# (<test>-diff.txt in layout-test-results): the fewest patches that explain them, those that add them in an .idl file first.
function Get-UnlistedNames([string]$Results, [string]$Test) {
  $file = "$Results/$($Test -replace '\.[^./]+$')-diff.txt"
  if (-not (Test-Output $file)) { return }
  # A listing has "interface Foo : Bar", "    method baz" or just a name on a line.
  $left = @(Get-Content -LiteralPath $file | ForEach-Object {
    if ($_ -cmatch '^\+\s*(?:static )?(?:interface|attribute|getter|setter|method|property) ([\w-]+)' -or $_ -cmatch '^\+\s*([\w-]+)\s*$') { $Matches[1] } } | Select-Object -Unique)
  $names = $left; $by = @()
  foreach ($part in 'idl', 'code') {
    while ($left) {
      $best = $null; $most = @()
      foreach ($p in $StackedPatches) {
        $text = $p.$part -join "`n"
        $hits = @($left | Where-Object { $text -cmatch "(?<![\w-])$([regex]::Escape($_))(?![\w-])" })
        if ($hits.Count -gt $most.Count) { $best = $p.name; $most = $hits }
      }
      if (-not $best) { break }
      $by += $best; $left = @($left | Where-Object { $_ -notin $most })
    }
  }
  [pscustomobject]@{ names = @($names); patches = @($by | Select-Object -Unique) }
}
function Get-UnlistedText($Unlisted) {
  if (-not $Unlisted.names) { return '' }
  $some = @($Unlisted.names | Select-Object -First 5) -join ', '; if ($Unlisted.names.Count -gt 5) { $some += " and $($Unlisted.names.Count - 5) more" }
  " Names that the expected results don't have: $some, $(if ($Unlisted.patches) { "added by $($Unlisted.patches -join ', ')" } else { 'from a patch that couldn''t be found' })."
}

# What kind of failure this is, so that two failures can be compared: the result and its first message, without the parts
# that differ from run to run (numbers, addresses, paths).
function Get-FailureSignature([string]$type, [string]$message) {
  $m = ($message -split "`n" | ForEach-Object Trim | Where-Object { $_ } | Select-Object -First 3) -join ' '
  $m = $m -replace '(?:[A-Za-z]:|\.\.)?[\\/][^\s:()"'']*[\\/]', '' -replace '\b0x[0-9a-fA-F]+\b|\b[0-9A-Fa-f]{12,}\b', '#' -replace '\d+(\.\d+)?', '#' -replace '\s+', ' '
  if ($m.Length -gt 200) { $m = $m.Substring(0, 200) }
  "$($type): $m".TrimEnd(' ', ':')
}

# Where a crash happened: the file and line of the check that stopped the browser, and what it says. Patches move lines, so the line is
# the one in Chromium without our patches ($CrashTree, from Set-CrashTree): one check has the same text in both builds, and another
# with the same words, further down the file, doesn't. -Plain: the build has no patches. "line ?": a patch wrote that line, or nobody knows.
function Set-CrashTree([string]$Chromium, [string]$Base) { $script:CrashTree = @{ chromium = $Chromium; base = $Base; files = @{} } }
function Get-BaseLine([string]$File, [int]$Line) {
  if (-not $CrashTree.base) { return '?' }
  if (-not $CrashTree.files.ContainsKey($File)) {
    $diff = git -C $CrashTree.chromium -c core.quotepath=off diff -U0 --no-color --no-ext-diff $CrashTree.base -- $File 2>$null
    $known = -not $LASTEXITCODE
    if ($known) { git -C $CrashTree.chromium cat-file -e "$($CrashTree.base):$File" 2>$null; $known = -not $LASTEXITCODE }
    $CrashTree.files[$File] = @{ known = $known; hunks = @($diff | Where-Object { $_ -match '^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@' } | ForEach-Object { , @([int]($Matches[1] ?? 1), [int]$Matches[2], [int]($Matches[3] ?? 1)) }) }
  }
  $f = $CrashTree.files[$File]; if (-not $f.known) { return '?' }
  $moved = 0
  foreach ($h in $f.hunks) {
    $old, $start, $new = $h
    if ($new -and $Line -ge $start -and $Line -lt $start + $new) { return '?' }
    if ($Line -ge $start + [math]::Max($new, 1)) { $moved += $old - $new }   # with 0 new lines, what follows starts at the next one
  }
  $Line + $moved
}
function Get-CrashMessage([string]$Message, [switch]$Plain) {
  if ($Message -notmatch '^(?<file>(?:[A-Za-z]:)?[-\w./\\]+\.\w+)(?:\((?<line>\d+)\)|:(?<line>\d+)): *(?<text>\S.*)') { return $null }
  $file = $Matches.file.Replace('\', '/') -creplace '^(?:[A-Za-z]:)?/(?:.*/)?src/' -replace '^(?:\.\./)+'; $text = $Matches.text; $line = [int]$Matches.line
  @{ file = $file; line = "$(if ($Plain) { $line } else { Get-BaseLine $file $line })"; text = $text }
}
# Whether a crash's signature says enough to know the same crash again. Code that's called from everywhere (headers, base/, wtf/, V8) stops
# the browser at one line for any caller's mistake, so there the line says nothing about whose mistake it is.
function Test-CrashPlace([string]$Signature) { $Signature -match '^CRASH: (\S+\.(?:cc|cpp|mm)), line \d+: \S' -and $Matches[1] -notmatch '(^|/)(base|wtf|v8|partition_allocator)/' }

# run_web_tests --write-run-histories-to: every attempt of every test, as test -> list of attempts in order.
# -Plain: from a build without patches. -Prefix keeps one virtual suite's tests and takes "virtual/<prefix>/" off their names.
function Read-Attempts([string]$Path, [string]$Prefix, [switch]$Plain) {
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
    $crash = if ($r.type -eq 'CRASH' -and -not $leak) { Get-CrashMessage "$($r.failure_reason.primary_error_message)" -Plain:$Plain }
    if (-not $tests.ContainsKey($name)) { $tests[$name] = [Collections.Generic.List[object]]::new() }
    $tests[$name].Add([pscustomobject]@{
      # What stayed alive, such as numberOfLiveDocuments: two leaks are the same kind when the same things do.
      leaked = @(if ($leak) { [regex]::Matches($messages -join ' ', '"(numberOf\w+)"') | ForEach-Object { $_.Groups[1].Value } })
      grown = $(if ($leak) { Get-Grown ($messages -join ' ') })
      runner = $r.runner   # webdriver, or nothing for content_shell
      type = $r.type; leak = $leak; expected = @($r.expected_results)
      seconds = [math]::Round([double]($r.total_run_time ?? 0), 2); worker = $r.worker_number
      signature = $(if ($crash) { "CRASH: $($crash.file), line $($crash.line): $((Get-FailureSignature '' $crash.text).Substring(2))" } elseif ($r.type -ne 'PASS') { Get-FailureSignature $(if ($leak) { 'LEAK' } else { $r.type }) $message }) })
  }
  $tests
}

# Whether two sets of failures are the same kind. Without attempt records (older runs), nothing says they differ.
function Test-SameFailure($a, $b) {
  $a = @($a | Where-Object { $_ }); $b = @($b | Where-Object { $_ })
  if (-not $a.Count -or -not $b.Count) { return $true }
  [bool]@($a | Where-Object { $_ -in $b }).Count
}

# Whether every crash in a run was a test browser that couldn't reach the screen as it started, before it loaded a page (seen
# on Linux, 2026-12-30: "Missing X server"). That says nothing about a test or a patch. $Output is what run_web_tests printed,
# which doesn't say which test the browser was for, so it takes as many of these as there are crashes, and no leak. Any other
# crash at startup can be a patch's.
function Test-OnlyScreenCrashes([string]$Output, $Attempts) {
  $starts = @($Output -split 'process crashed while starting' | Select-Object -Skip 1)
  $noScreen = @($starts | Where-Object { ($_ -split '\n\[?\d\d:\d\d:\d\d')[0] -match 'Missing X server or \$DISPLAY' })
  $crashes = @($Attempts | Where-Object type -eq 'CRASH')
  $starts.Count -gt 0 -and $noScreen.Count -eq $starts.Count -and $crashes.Count -eq $starts.Count -and
    -not @($crashes | Where-Object { $_.signature -notmatch '^CRASH(: content/web_test/browser/web_test_browser_main_runner\.cc, .*)?$' }).Count -and -not @($Attempts | Where-Object leak).Count
}

# What the items of the feature-off and own-feature reruns say about the tests that didn't pass with the feature on.
# Both reruns must allow 3 retries, so that "failed" means it failed four times out of four.
# The most that these attempts left in memory, by kind: numberOfLiveDocuments = 1 is one more than before the test. $null when
# an attempt leaked and what it left isn't known, or none leaked. One signature covers every leak, so results and the confirmed list keep this too.
function Get-LargestLeak($Attempts) {
  $grown = @($Attempts | Where-Object leak | ForEach-Object { $_.grown ?? @{} })
  if (-not $grown.Count -or @($grown | Where-Object { -not $_.Count }).Count) { return $null }
  $most = [ordered]@{}
  foreach ($what in $grown.Keys | Sort-Object -Unique) { $most[$what] = ($grown | ForEach-Object { $_[$what] } | Measure-Object -Maximum).Maximum }
  $most
}
# What both sides left in memory, up to the smaller amount: a rare larger leak with the feature on must not excuse later ones.
function Get-SharedLeak($a, $b) {
  $both = [ordered]@{}
  if ($a -and $b) { foreach ($what in $a.Keys) { if ($b.Contains($what)) { $both[$what] = [math]::Min($a[$what], $b[$what]) } } }
  if ($both.Count) { $both }
}
# The larger amount of each kind, from two comparisons that both allow what they hold.
function Get-LargerLeak($a, $b) {
  $most = [ordered]@{}
  foreach ($side in $a, $b | Where-Object { $_ }) { foreach ($what in $side.Keys) { $most[$what] = [math]::Max($side[$what], ($most[$what] ?? 0)) } }
  if ($most.Count) { $most }
}
# The tests around one in its folder, by name, that ran in the same check: what the browser may have loaded before it. The runner shuffles them
# anew at each start, in both builds, so over many starts each of them comes before the test in some. When the one that matters isn't
# among them, plain Chromium doesn't show the amount either, and the leak keeps counting.
function Get-Neighbours($Items, [string]$Test, [int]$Before = 10, [int]$After = 5) {
  $folder = { ($args[0] -replace '\?.*$') -replace '/[^/]*$' }; $mine = & $folder $Test
  $all = @($Items | Where-Object { $_.status -ne 'skipped' -and (& $folder $_.test) -eq $mine } | ForEach-Object test | Sort-Object -Unique)
  $at = [Array]::IndexOf($all, $Test); if ($at -lt 0) { return $Test }
  $all[([math]::Max(0, $at - $Before))..([math]::Min($all.Count - 1, $at + $After))]
}
# Whether what an item leaked stays within $Allowed, from Get-LargestLeak: no other kind and no larger amount. An item with no
# leak passes. Results from before 2026-12-30 have no amounts, but their log is the whole report of one attempt.
function Get-ItemLeak($Item) {
  if ($Item.leaked) { $Item.leaked | ConvertTo-Json | ConvertFrom-Json -AsHashtable }
  elseif ("$($Item.log)" -match '(?s)^Leak log:\s*\(\{(.+)\}\)\s*$') { Get-Grown $Matches[1] }
}
function Test-LeakWithin($Item, $Allowed) {
  if (-not @($Item.signatures | Where-Object { $_ -match '^LEAK\b' }).Count) { return $true }
  $leaked = Get-ItemLeak $Item
  if (-not $Allowed -or -not $leaked.Count) { return $false }
  $Allowed = $Allowed | ConvertTo-Json | ConvertFrom-Json -AsHashtable
  -not @($leaked.Keys | Where-Object { -not $Allowed.Contains($_) -or $leaked[$_] -gt $Allowed[$_] }).Count
}
# Reads how many more of each kind there are than before the test: "numberOfLiveDocuments":[1,2] is one more.
function Get-Grown([string]$Text) {
  $h = @{}; foreach ($m in [regex]::Matches($Text, '"(numberOf\w+)"\s*:\s*\[\s*(\d+)\s*,\s*(\d+)\s*\]')) { $h[$m.Groups[1].Value] = [int]$m.Groups[3].Value - [int]$m.Groups[2].Value }; $h
}
function Test-LeakOnly($Signatures) { $s = @($Signatures | Where-Object { $_ }); $s.Count -gt 0 -and -not @($s -notmatch '^LEAK\b').Count }
function Test-Crash($Signatures) { [bool]@($Signatures | Where-Object { $_ -match '^(CRASH|LEAK)\b' }).Count }
# Whether a Chromium test that failed on every try may still go through repeat-flaky.ps1's comparison, like an unsteady one: a
# test that fails 78% of the time fails four times out of four in one run of three. Failing here is no evidence of flakiness,
# so it counts unless the whole comparison shows it. Never a crash or a leak, a test whose expected file patches edit, or
# one whose output with every feature off names what a patch adds.
function Test-CanRepeat($Item, [string]$Proposal) {
  $s = @($Item.signatures | Where-Object { $_ })
  $Item.status -eq 'failed' -and $s.Count -and -not (Test-Crash $s) -and -not $Item.crashed_once -and -not $Item.features -and
    -not $Item.caused_by -and -not $Item.listed -and -not $Item.repeated -and $Item.test -notlike "wpt_internal/$Proposal/*"
}
# Whether a crash can be compared with a build without patches: every crash says at which line of code, no leak, and not the
# proposal's own test. The items of the regressions gate only: in the ASan build a crash can be a memory error, so there it always counts.
function Test-CanCompareCrash($Item, [string]$Proposal) {
  $s = @($Item.signatures | Where-Object { $_ -match '^(CRASH|LEAK)\b' })
  $Item.status -eq 'failed' -and $s.Count -and -not @($s | Where-Object { -not (Test-CrashPlace $_) }).Count -and
    -not $Item.features -and -not $Item.repeated -and $Item.test -notlike "wpt_internal/$Proposal/*"
}
# $OnDir and $OwnDir (test -> folder): the layout-test-results of the first run and of the Own reruns, and $OffDir of the Off rerun, to name the patches whose names are missing from an expected file,
# or whose code runs with its feature off. $Proposal is the patch whose items these are.
function Set-RerunVerdicts($Items, $Off, $Own, [string]$OnDir, [hashtable]$OwnDir = @{}, [string]$OffDir, [string]$Proposal) {
  foreach ($i in $Items) {
    $o = $Off[$i.test]
    if ($i.status -eq 'failed' -and -not $i.crashed_once) {
      if ($i.features -and (Test-Crash $i.signatures) -and -not (Test-Crash $o.signatures)) {
        # A pass in the Own rerun says whose names a file lacks, not whose code crashed, so it never excuses a crash.
        $i.recheck = $true; $i.reason = 'Crashed or leaked memory. That counts until the same crash is seen in plain Chromium, whatever the reruns with other features did.'
      } elseif ($i.features -and -not (Test-Crash $i.signatures)) {
        # Its expected file has other patches' names too, so failing with every proposal off says nothing, and never excuses it.
        $with = "with only $($i.features -join ', ') on, the features whose patches change this test's expected results and this patch's own"
        if ($Own[$i.test].status -in 'passed', 'expected failure') {
          $i.status = 'known failure'; $i.reason = "Passes $with, so another proposal in the combined build causes it.$(Get-UnlistedText (Get-UnlistedNames $OnDir $i.test))"
        } else {
          $i.reason = "$(if ($Own[$i.test].status -eq 'unsteady') { 'Failed, and passed only some of the time' } else { 'Also fails' }) $with.$(if ($OwnDir[$i.test]) { Get-UnlistedText (Get-UnlistedNames $OwnDir[$i.test] $i.test) })"
        }
      } elseif ($o.status -in 'failed', 'known failure' -and (Test-Crash $i.signatures)) {
        # The patches' code is still in the build with every feature off, so this can be a patch's crash all the same.
        $i.recheck = $true; $i.reason = 'Crashed or leaked memory, also with every proposal feature turned off. The patches'' code is still in that build, so it counts until the same crash is seen in plain Chromium.'
      } elseif ($o.status -in 'failed', 'known failure' -and -not $o.crashed_once) {
        $leaked = @(if ($OffDir) { Get-LeakedNames $OffDir $i.test })
        if ($leaked -and (Test-SameFailure $i.signatures $o.signatures)) {
          # It counts on the page of the patch that causes it, but only once that patch runs this test itself: until then, here.
          $i.caused_by = @($leaked.patch); $why = 'Also fails with every proposal feature turned off, because a patch''s code runs with its feature off: the output there has ' +
            "$(@($leaked | ForEach-Object { "$(@($_.names | Select-Object -First 5) -join ', ') from $($_.patch)" }) -join '; ')."
          $unlisted = @($leaked.patch | Where-Object { $name = $_; -not (Test-Listed ($StackedPatches | Where-Object name -eq $name).tests $i.test) })
          if ($Proposal -in $leaked.patch) { $i.reason = "$why That's this patch$(if ($leaked.Count -gt 1) { ' and others' }), so it counts." }
          elseif ($unlisted) { $i.reason = "$why It counts here until $($unlisted -join ' and ') $(if ($unlisted.Count -eq 1) { 'runs' } else { 'run' }) this test too." }
          else { $i.status = 'known failure'; $i.reason = "$why It counts on that patch's page, not here." }
        } elseif (Test-SameFailure $i.signatures $o.signatures) {
          $i.status = 'known failure'; $i.reason = 'Also fails with every proposal feature turned off in this build, four times out of four, so no proposal caused it.'
        } else { $i.reason = 'Failed. It also fails with every proposal feature turned off, but in a different way, so it still counts against this patch.' }
      } elseif ($o.status -eq 'unsteady') {
        $i.recheck = $true; $i.reason = 'Failed every time with this patch, and only some of the time with every proposal feature turned off. It still counts against this patch.'
      } elseif ($o -and $Own[$i.test].status -in 'passed', 'expected failure') {   # not without a result with every feature off
        $i.status = 'known failure'; $i.reason = 'Passes with only this feature on, and with every proposal feature off: another proposal in the combined build causes it.'
      }
    }
    # Chromium's own leak tests may show a leak too: repeat-flaky.ps1 finds out. It counts until then.
    if ($i.status -eq 'failed' -and (Test-LeakOnly $i.signatures)) { $i.recheck = $true }
  }
}

# Tests that Chromium lists as sometimes failing are never retried or reported, whatever they do. The ones that didn't pass
# are run four more times with the feature on and off ($On, $Off: from Read-Attempts). One that never passes with the
# feature on, and does with it off, counts until it's checked. So does one that crashes or leaks.
function Set-ListedVerdicts($Items, $On, $Off) {
  foreach ($i in $Items | Where-Object listed) {
    $a = @($On[$i.test] | Where-Object { $_ }); $b = @($Off[$i.test] | Where-Object { $_ })
    # A leak on any attempt counts, whatever Chromium lists, and a crash or memory error unless Chromium lists a crash.
    $crashes = @($a | Where-Object { $_.leak -or ($_.type -eq 'CRASH' -and "$($i.expected)" -notmatch '\bCRASH\b') })
    if ($crashes) {
      $i.status = 'failed'; $i.recheck = $true; $i.signatures = @($a.signature | Where-Object { $_ } | Select-Object -Unique)
      if ($most = Get-LargestLeak $a) { $i.leaked = $most }
      $i.reason = "Chromium lists this test as sometimes failing, but it $(if (Test-LeakOnly $crashes.signature) { 'leaked memory' } else { 'crashed or leaked memory' }) in $($crashes.Count) of $($a.Count) more runs with this patch."
      continue
    }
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
# The project's name in a patch's comments and descriptions, as it was before the rename (2026-12-29): a patch that only
# got the new name is the same version, so its results still count. The same in send-results.py.
function Get-OldName([string]$Text) {
  $Text -creplace 'Web Platform Incubator|(?<![A-Za-z0-9_])WPI(?![A-Za-z0-9_])', 'Project Incubator' -creplace 'Web Platform([ \t]*"?\r?\n[+ -]?[ \t]*(?://+|#|\*|")?[ \t]*)Incubator', 'Project$1Incubator'
}
function Get-PatchTextVersion([string[]]$Text) {
  $lines = $Text -match '^(diff --git |[+-])' -notmatch '^(\+\+\+|---) '
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((Get-OldName ($lines -join "`n"))))).Substring(0, 16).ToLower()
}

# Which kind of computer ran the tests. Never its name: these files are public.
function Get-TestPlatform { $env:INCUBATOR_PLATFORM ?? $(if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'mac' } else { 'linux' }) }

$ConfirmedFile = $env:INCUBATOR_CONFIRMED ?? (Join-Path (Split-Path $PSScriptRoot) 'config/flaky-confirmed.json')   # its own on a computer that sends its results (nightly.ps1)
function Read-Confirmed([string]$File = $ConfirmedFile) {
  if (Test-Path $File) { @((Get-Content $File -Raw | ConvertFrom-Json).entries | Where-Object { $_ }) } else { @() }
}
# Which corrected text of a Chromium test the builds have (config/test-tree): part of the hash of its diff, or nothing.
function Get-TestFix([string]$Test, [string]$Dir = (Join-Path (Split-Path $PSScriptRoot) 'config/test-tree')) {
  if (-not $script:testFixes) {
    $script:testFixes = @{}; $script:browserFixed = @{}
    foreach ($f in Get-ChildItem "$Dir/*.diff" -ErrorAction Ignore) {
      $text = [IO.File]::ReadAllText($f.FullName) -replace "`r"
      $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 12).ToLower()
      foreach ($m in [regex]::Matches($text, '(?m)^(?:\+\+\+ b/third_party/blink/web_tests/|Corrects: )(\S+)$')) { $script:testFixes[$m.Groups[1].Value] = $hash; if ($m.Value -like 'Corrects:*') { $script:browserFixed[$m.Groups[1].Value] = $true } }
    }
  }
  "$($script:testFixes[($Test -replace '^virtual/[^/]+/' -replace '[?#].*$')])"
}
# Whether that correction is in the test browser and not in the test. A build of plain Chromium made elsewhere still has the
# fault then, so that it fails there proves nothing.
function Test-BrowserFixed([string]$Test) { (Get-TestFix $Test) -and [bool]$script:browserFixed[($Test -replace '^virtual/[^/]+/' -replace '[?#].*$')] }
# The fixes for Chromium's own bugs that our builds have until Chromium does (config/chromium-fixes), and which failures look like those bugs.
function Get-ChromiumFixes([string]$Dir = (Join-Path (Split-Path $PSScriptRoot) 'config/chromium-fixes')) {
  if ($null -eq $script:chromiumFixes) {
    $about = if (Test-Path "$Dir/fixes.json") { Get-Content "$Dir/fixes.json" -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
    $script:chromiumFixes = @(foreach ($f in Get-ChildItem "$Dir/*.diff" -ErrorAction Ignore | Sort-Object Name) {
      $text = [IO.File]::ReadAllText($f.FullName) -replace "`r"; $a = $about[$f.BaseName] ?? @{}
      $any = -not $a.crash -and -not $a.leak   # nobody said how the bug shows: every crash and leak may be it
      [pscustomobject]@{ name = $f.BaseName; note = $a.note; crash = $any ? '.' : $a.crash; leak = $any ? '.' : $a.leak
        id = "$($f.BaseName)@$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 12).ToLower())"
        tests = @([regex]::Matches($text, '(?m)^\+\+\+ b/third_party/blink/web_tests/(\S+)$') | ForEach-Object { $_.Groups[1].Value }) } })
  }
  $script:chromiumFixes
}
# The ones in a build, as name@hash, from the message of its commit (stack-tree.py).
function Get-BuiltFixes([string]$Chromium) {
  if ((Read-Git '-C', $Chromium, 'log', '-1', '--format=%B', 'HEAD') -join "`n" -match '(?m)^Chromium fixes: (.+)$') { @($Matches[1].Trim() -split ', ') }
}
# A test's text, with that of the scripts and pages in Chromium's web_tests folder that it names, and that they name. Nothing if the test can't be read.
function Get-TestText([string]$File, [string]$WebTests) {
  $seen = @{}; $queue = [Collections.Generic.Queue[string]]::new()
  foreach ($p in $File, ($File -replace '\.any(\.[\w-]+)*\.html$', '.any.js'), ($File -replace '\.(window|worker)\.html$', '.$1.js')) { if (Test-Path -LiteralPath "$WebTests/$p" -PathType Leaf) { $queue.Enqueue($p); break } }
  while ($queue.Count) {
    $at = $queue.Dequeue(); if ($seen[$at]) { continue }; $seen[$at] = $true
    $part = [IO.File]::ReadAllText("$WebTests/$at"); $part
    $folder = $at -replace '[^/]*$'
    foreach ($m in [regex]::Matches($part, '[\w./-]+\.(?:m?js|x?html?)\b')) {
      $name = $m.Value
      if ($name -match '(^|/)(testharness|testharnessreport|testdriver[\w-]*)\.js$') { continue }   # every shared test has them
      # A name from the root is the server's: the shared tests', http/tests', or for a plain file web_tests itself.
      $places = if ($name -match '^/') { 'external/wpt', 'http/tests', '.' | ForEach-Object { "$_$name" } } else { "$folder$name" }
      foreach ($p in $places) {
        $full = [IO.Path]::GetFullPath($p, [IO.Path]::GetFullPath($WebTests)); $near = [IO.Path]::GetRelativePath([IO.Path]::GetFullPath($WebTests), $full) -replace '\\', '/'
        if ($near -notmatch '^\.\.' -and -not $seen[$near] -and (Test-Path -LiteralPath $full -PathType Leaf)) { $queue.Enqueue($near) }
      }
    }
  }
}
# The fixed bugs that a failure can be. A leak doesn't say what leaked, so without -WebTests (Chromium's web_tests folder) every leak can be one of them.
# With it, the test's name or its text has to match, or a script or page that it names; a test that can't be read does.
function Get-FixedBugs([string]$Test, $Signatures, [string]$WebTests) {
  $file = $Test -replace '^virtual/[^/]+/' -replace '[?#].*$'; $signs = @($Signatures | Where-Object { $_ }); $text = $null
  foreach ($f in Get-ChromiumFixes) {
    if ($f.tests -contains $file) { $f; continue }   # the fix's own test, whatever it says
    if ($f.crash -and @($signs | Where-Object { $_ -match '^CRASH: (\S+?), line ' -and $Matches[1] -match $f.crash }).Count) { $f; continue }
    if (-not $f.leak -or -not @($signs -match '^LEAK\b').Count) { continue }
    if ($WebTests -and $file -notmatch $f.leak) {
      if ($null -eq $text) { $text = "$(Get-TestText $file $WebTests)" }
      if ($text -and $text -notmatch $f.leak) { continue }
    }
    $f
  }
}
function Get-FixIds($Entry) { @(Get-FixedBugs $Entry.test $Entry.signatures).id -join ', ' }   # which fixes a confirmed entry has to know about

# An entry ends with its time, with another Chromium, and when the test itself was corrected since, or a bug of Chromium that it can come from.
function Test-Live($entry, [string]$Revision, [datetime]$Now = [datetime]::UtcNow) {
  $ends = if ($entry.expires -is [datetime]) { $entry.expires.ToUniversalTime() } else { [datetime]::Parse($entry.expires, [cultureinfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal') }
  $entry.revision -eq $Revision -and $Now -lt $ends -and "$($entry.test_fix)" -eq (Get-TestFix $entry.test) -and "$($entry.chromium_fixes)" -eq (Get-FixIds $entry)
}

# Marks unsteady tests that repeat-flaky.ps1 confirmed for this patch, build, kind of computer, failure and revision.
# A test that failed every attempt isn't excused by the list, whatever it says.
function Set-ConfirmedVerdicts($Items, [string]$Proposal, [string]$PatchVersion, [string]$Build, [string]$Revision, $Entries, [datetime]$Now = [datetime]::UtcNow) {
  if (-not $PatchVersion) { return }
  foreach ($i in $Items | Where-Object { $_.status -eq 'unsteady' -or ($_.status -eq 'failed' -and (Test-Crash $_.signatures) -and $_.test -notlike "wpt_internal/$Proposal/*") }) {
    if ($i.listed -or -not @($i.signatures | Where-Object { $_ }).Count) { continue }
    $hit = @($Entries | Where-Object { $_.test -eq $i.test -and $_.build -eq $Build -and $_.platform -eq (Get-TestPlatform) -and $_.proposal -eq $Proposal -and
      $_.patch_version -eq $PatchVersion -and (Test-Live $_ $Revision $Now) }) | Select-Object -First 1
    if ($hit -and "$($hit.features -join ',')" -ne "$($i.features -join ',')") { continue }   # compared with other switches
    if ($hit -and -not @($i.signatures | Where-Object { $_ -notin $hit.signatures }).Count) {
      if ($i.status -eq 'failed' -and -not $hit.crash) { continue }   # an entry excuses a crash only if it's for one
      if (-not (Test-LeakWithin $i $hit.leaked)) { continue }   # and a leak only up to what the repeat runs left in memory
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
                     crashed = [bool]@($bad | Where-Object { $_.type -eq 'CRASH' -or $_.leak }).Count
                     leaks = @($bad | Where-Object leak).Count; leaked = @($bad.leaked | Where-Object { $_ } | Sort-Object -Unique)
                     grown = @($bad | Where-Object leak | ForEach-Object { $_.grown ?? @{} }); largest = Get-LargestLeak $bad; times = $(Get-Times $bad.signature) }
}
# How many attempts failed in each way.
function Get-Times($Signatures) { $h = @{}; foreach ($s in $Signatures | Where-Object { $_ }) { $h[$s] = 1 + $h[$s] }; $h }

# The same from the records of earlier repeat runs of this test (Save-Attempts), to judge it by newer rules without new runs.
# A record from without "times" (until 2026-12-30) says which ways a turn failed, not how often each did (times). So there, with the feature on, every failure of a turn counts for each
# of its ways, and on the other sides each way counts once: no more is shown than the records prove.
function Measure-Records($Records, [switch]$On) {
  $times = @{}
  foreach ($r in $Records) { foreach ($s in $r.failures) { $times[$s] += $(if ($r.times) { $r.times.$s } elseif ($On) { $r.failed } else { 1 }) } }
  $ways = @($times.Keys | Sort-Object)
  [pscustomobject]@{ runs = [int]($Records | Measure-Object runs -Sum).Sum; failed = [int]($Records | Measure-Object failed -Sum).Sum; signatures = $ways; times = $times
                     crashed = Test-Crash $ways; leaks = 0; leaked = @(); grown = @() }
}

# Compares the leaks with the feature on with those in plain Chromium: how often each kind of thing stayed alive, and how many.
# A test that always leaks one document in plain Chromium must not hide a second one from a patch, so for every amount seen
# with the feature on, at least that many must be left about as often in plain Chromium.
#   same      less than 10 points more often, for every kind and amount (95% confidence)
#   more      leaks clearly more often than plain Chromium, or an amount isn't known
#   unclear   more runs could settle it
function Compare-Leaks($On, $Plain) {
  if (-not $On.runs -or -not $Plain.runs -or $On.leaks -ne @($On.grown | Where-Object { $_.Count }).Count) { return 'more' }
  # Something that plain Chromium never leaves behind, or a leak that's more common than there.
  if ((Get-RateDifference $On.leaks $On.runs $Plain.leaks $Plain.runs).low -gt 0) { return 'more' }
  $same = $Plain.leaks -ge $FlakyMinFailures
  foreach ($what in $On.leaked) {
    $mine = @($On.grown | ForEach-Object { $_[$what] } | Where-Object { $_ })
    if (-not $mine.Count) { return 'more' }
    $theirs = @($Plain.grown | ForEach-Object { $_[$what] } | Where-Object { $_ })
    foreach ($amount in $mine | Sort-Object -Unique) {
      $d = Get-RateDifference @($mine -ge $amount).Count $On.runs @($theirs -ge $amount).Count $Plain.runs
      if ($d.high -ge $FlakyMargin) { $same = $false }
    }
  }
  if ($same) { 'same' } else { 'unclear' }
}

# The verdict on a repeated test, from Measure-Attempts of each side ($Plain is $null when there's no plain Chromium
# build to compare with). Only "flaky" excuses a test.
#   crash        crashed or leaked with the feature on: never excused as flaky
#   crashes in Chromium  plain Chromium crashes at the same line of code, with the same words, and the patch makes no failure of this test
#                more common, compared with the feature off and with plain Chromium
#   leaks in Chromium  the one leak that isn't held against a patch (Arron, 2026-12-29): it's about as common with every
#                proposal off, the same things leak, and Chromium's own leak tests show it. $LeakRecord, a script block,
#                reads their record (Get-LeakRecord) and only runs when the rest is shown. Without it, every leak counts.
#   leaks in plain Chromium  the same, except that plain Chromium of the same revision shows the leak in as many runs here, instead
#                of Chromium's own tests: no more often and no larger with the feature on (Compare-Leaks). $PlainLeaks
#                has those runs, also for the ASan build: what stays alive doesn't depend on ASan. For the rest of
#                the ASan build, $Plain has runs of plain Chromium with ASan, but never for a crash or a memory error: that always counts.
#   flaky        about as flaky with the feature off, in the same way, and flaky in plain Chromium too
#   less steady  fails more often with the feature on, or in a way it doesn't with it off or in plain Chromium
#   needs plain  everything but plain Chromium is shown
#   undecided    more runs could settle it
#   not seen     never failed again on either side
function Get-FlakyVerdict($On, $Off, $Plain, [scriptblock]$LeakRecord, $PlainLeaks) {
  if (-not $On.runs -or -not $Off.runs) { return 'undecided' }
  if ($On.crashed) {
    # The one crash that isn't held against a patch: plain Chromium stops at the same line of code, with the same words, and no
    # less often. A crash with no such line recorded can't be shown to be the same one (Test-CrashPlace).
    $places = @($On.signatures | Where-Object { $_ -match '^CRASH\b' })
    if ($places -and -not $On.leaks -and $Plain.runs -and -not @($places | Where-Object { -not (Test-CrashPlace $_) -or -not $Plain.times[$_] }).Count) {
      # Its other failures, such as a timeout, have to be there with the feature off, like those of a test that never crashes.
      # And with the feature on, nothing may be more common: no failure of any kind than with it off, and no crash than in plain Chromium.
      $other = @($On.signatures | Where-Object { $_ -notin $places })
      $limits = @(Get-RateDifference $On.failed $On.runs $Plain.failed $Plain.runs; Get-RateDifference $On.failed $On.runs $Off.failed $Off.runs
        foreach ($s in $places) { Get-RateDifference $On.times[$s] $On.runs $Plain.times[$s] $Plain.runs }
        foreach ($s in $On.signatures) { Get-RateDifference $On.times[$s] $On.runs ($Off.times[$s] ?? 0) $Off.runs })
      if (@($limits | Where-Object { $_.low -gt 0 }).Count) { return 'crash' }
      if (-not @($limits | Where-Object { $_.high -ge $FlakyMargin }).Count -and -not @($places | Where-Object { $Plain.times[$_] -lt $FlakyMinFailures }).Count -and
          -not @($other | Where-Object { -not $Off.times[$_] }).Count) { return 'crashes in Chromium' }
      return $(if ($On.runs -lt $FlakyRepeatsLong) { 'undecided' } else { 'crash' })
    }
    if (-not $LeakRecord -or $On.leaks -ne $On.failed -or -not $On.leaked -or @($On.leaked | Where-Object { $_ -notin $Off.leaked -and $Off.leaks }).Count) { return 'crash' }
    $d = Get-RateDifference $On.leaks $On.runs $Off.leaks $Off.runs
    if ($d.low -gt 0) { return 'crash' }
    if ($Off.leaks -lt $FlakyMinFailures -or $d.high -ge $FlakyMargin) { return $(if ($On.runs -lt $FlakyRepeatsMax) { 'undecided' } else { 'crash' }) }
    if (Test-LeakRecord (& $LeakRecord)) { return 'leaks in Chromium' }
    if (-not $PlainLeaks -or -not $PlainLeaks.runs) { return 'crash' }
    return $(switch (Compare-Leaks $On $PlainLeaks) {
      'same' { 'leaks in plain Chromium' }
      'more' { 'crash' }
      default { if ($PlainLeaks.runs -lt $FlakyRepeatsLong) { 'undecided' } else { 'crash' } }
    })
  }
  if (-not $On.failed -and -not $Off.failed) { return $(if ($On.runs -lt $FlakyRepeatsMax) { 'undecided' } else { 'not seen' }) }
  $d = Get-RateDifference $On.failed $On.runs $Off.failed $Off.runs
  if ($d.low -gt 0) { return 'less steady' }
  if ($Off.failed -ge $FlakyMinFailures) {
    # A failure that the other side didn't show counts, unless plain Chromium fails in that way too, and it's rare
    # enough that the other side can have missed it by chance (2026-12-30).
    $new = @($On.signatures | Where-Object { $_ -notin $Off.signatures })
    if (@($new | Where-Object { -not $Plain -or $_ -notin $Plain.signatures }).Count) { return 'less steady' }
    if (@($new | Where-Object { (Get-RateDifference $On.times[$_] $On.runs 0 $Off.runs).low -gt 0 }).Count) { return 'less steady' }   # too often for chance
  }
  if ($Off.failed -ge $FlakyMinFailures -and $d.high -lt $FlakyMargin) {
    if (-not $Plain -or -not $Plain.runs) { return 'needs plain' }
    if ($Plain.failed -ge $FlakyMinFailures -and (Test-SameFailure $On.signatures $Plain.signatures)) { return 'flaky' }
    return $(if ($Plain.runs -lt $FlakyRepeatsMax) { 'undecided' } else { 'less steady' })
  }
  'undecided'
}

# How often a test failed lately on Chromium's own computers, from Chromium's public test history: on the builder that looks
# for leaks, and on the ASan builder, which runs the same tests without looking for leaks. $null when it can't be read.
# Only the test's name is sent. The tests give another address in $INCUBATOR_TEST_HISTORY.
$LeakBuilder = 'linux-blink-leak-rel'; $NoLeakBuilder = 'linux-blink-asan-rel'
function Get-LeakRecord([string]$Test, [string]$Url = ($env:INCUBATOR_TEST_HISTORY ?? 'https://analysis.api.luci.app/prpc/luci.analysis.v1.TestHistory/QueryStats')) {
  $path, $query = $Test -split '(?=\?)', 2
  $id = "$(($path -replace '/[^/]*$') -replace '[\\:!#]', '\$0')#$("$($path -replace '.*/')$query" -replace '[\\:!#]', '\$0')"
  # Chromium runs web-platform-tests in another suite.
  $suites = if ($path -match '(^|/)(external/wpt|wpt_internal)/') { 'headless_shell_wpt', 'blink_web_tests' } else { 'blink_web_tests' }
  $now = [datetime]::UtcNow; $time = { $args[0].ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture) }
  foreach ($suite in $suites) {
    $record = [ordered]@{ days = $FlakyDays }
    foreach ($builder in $LeakBuilder, $NoLeakBuilder) {
      $failed = 0; $runs = 0; $page = ''
      do {
        $ask = @{ project = 'chromium'; testId = "://\:$suite!webtest::$id"; pageSize = 1000; pageToken = $page
          predicate = @{ subRealm = 'ci'; variantPredicate = @{ contains = @{ def = @{ builder = $builder } } }
            partitionTimeRange = @{ earliest = (& $time $now.AddDays(-$FlakyDays)); latest = (& $time $now) } } } | ConvertTo-Json -Depth 8 -Compress
        try {
          $answer = Invoke-WebRequest $Url -Method Post -Body $ask -ContentType 'application/json' -Headers @{ Accept = 'application/json' } -TimeoutSec 30 -MaximumRetryCount 2 -RetryIntervalSec 5 -UseBasicParsing
          $text = if ($answer.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($answer.Content) } else { $answer.Content }
          $data = $text.Substring($text.IndexOf('{')) | ConvertFrom-Json   # it starts with )]}'
        } catch { return $null }
        # Its "flaky" is a test that failed and then passed. "skipped" says nothing.
        foreach ($c in $data.groups.verdictCounts | Where-Object { $_ }) { $bad = [int]$c.failed + [int]$c.flaky; $failed += $bad; $runs += $bad + [int]$c.passed }
        $page = "$($data.nextPageToken)"
      } while ($page)
      $record[$(if ($builder -eq $LeakBuilder) { 'leak' } else { 'other' })] = [ordered]@{ failed = $failed; runs = $runs }
    }
    if ($record.leak.runs) { break }
  }
  [pscustomobject]$record
}
# Whether that shows a leak: it fails where leaks are looked for, and clearly less often where they aren't.
function Test-LeakRecord($Record) {
  $Record -and $Record.leak.failed -ge $FlakyMinFailures -and $Record.other.runs -and
    (Get-RateDifference $Record.leak.failed $Record.leak.runs $Record.other.failed $Record.other.runs).low -gt 0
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

# The browser that attempts ran in, for their record: nothing for content_shell. Results from two browsers are never compared.
function Get-Runner($Attempts) { $r = @($Attempts | Select-Object -First 1)[0].runner; if ($r) { [ordered]@{ runner = $r } } else { [ordered]@{} } }
# What leaking attempts left in memory, for their record: each different set of amounts, with how many attempts left it.
function Get-Left($Attempts) {
  $sets = @($Attempts | Where-Object leak | Group-Object { ($g = $_.grown ?? @{}).Keys | Sort-Object | ForEach-Object { "$_=$($g[$_])" } | Join-String -Separator ' ' } | Sort-Object Count -Descending)
  if ($sets) { [ordered]@{ left = @($sets | ForEach-Object { [ordered]@{ times = $_.Count; amounts = $(if ($_.Name) { $_.Name } else { 'not known' }) } }) } } else { [ordered]@{} }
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
      $lines.Add(([ordered]@{ test = $test; runs = $m.runs; failed = $m.failed; seconds = [math]::Round(($list | Measure-Object seconds -Average).Average, 2); failures = $m.signatures; times = $m.times } + (Get-Left $list) + (Get-Runner $list) | ConvertTo-Json -Compress)); continue
    }
    $n = 0
    foreach ($a in $list) { $n++; $lines.Add(([ordered]@{ test = $test; attempt = $n; result = $a.type; seconds = $a.seconds; failure = $a.signature } + (Get-Left $a) + (Get-Runner $a) | ConvertTo-Json -Compress)) }
  }
  $head = [ordered]@{ time = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); platform = Get-TestPlatform; at_once = $workers.Count; first_try_passes = $plain }
  foreach ($k in $Run.Keys | Sort-Object) { if ($k -ne 'features' -or $Run[$k]) { $head[$k] = $Run[$k] } }   # features: which ones an Own run had on besides
  $dir = Join-Path $Root $now.ToString('yyyy-MM-dd'); New-Item -ItemType Directory -Force $dir | Out-Null
  $name = "$($now.ToString('HHmmss'))-$(($Run.label ?? 'run') -replace '[^\w-]', '-')"
  $file = Join-Path $dir "$name.jsonl"
  for ($n = 2; Test-Path $file; $n++) { $file = Join-Path $dir "$name-$n.jsonl" }   # two runs in the same second
  $text = ((@($head | ConvertTo-Json -Compress) + $lines) -join "`n") + "`n"
  [IO.File]::WriteAllText($file, $text, [Text.UTF8Encoding]::new($false))
}

# Deletes the days of attempts older than this. Nothing reads them back, and git's history keeps them.
function Remove-OldAttempts([string]$Root, [int]$Days = 30) {
  $first = [datetime]::UtcNow.Date.AddDays(-$Days).ToString('yyyy-MM-dd')
  Get-ChildItem $Root -Directory -ErrorAction Ignore | Where-Object { $_.Name -match '^\d{4}-\d\d-\d\d$' -and [string]::CompareOrdinal($_.Name, $first) -lt 0 } | Remove-Item -Recurse -Force
}

# A proposal's own tests must pass every time, so one that passed only on a retry is its own status and is never excused.
function Set-OwnTestVerdicts($Items, [string]$OwnFolder) {
  foreach ($i in $Items | Where-Object { $_.status -eq 'unsteady' -and $_.test -like "$OwnFolder/*" }) {
    $i.status = 'unsteady proposal test'
    $i.reason = "This proposal's own test doesn't pass every time ($($i.actual)). The test and the patch are both checked against the spec."
  }
}
