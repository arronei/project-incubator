# Invoke-TestRunner: one finished run of Chromium's web tests, for gates.ps1, fast-pass.ps1 and repeat-flaky.ps1.
# Run it in Chromium's src folder.

# Waits for run_web_tests itself, with its output in a file, not for its output pipe: a test browser that hangs on exit
# (Windows can't end it) keeps holding the pipe, which stalled whole batches. Such a browser is logged, never hidden.
# The arguments are joined with spaces, unquoted, and on Windows vpython3 is a .bat, so cmd.exe reads them too. None may
# contain what either would change (a results folder with a space is refused). Test names can (?pointerType=mouse&preventDefault=),
# and there can be more of them than a command line holds, so $tests go in a file.
function Start-TestRunner([string[]]$arguments, [string]$dir, [string[]]$tests, [switch]$ownDesktop, [string]$script = 'run_web_tests') {
  if ($arguments -match '[\s"&|<>^%]') { throw "A run_web_tests argument has a space or another character that a command line changes: $($arguments -match '[\s"&|<>^%]')" }
  # In the file, # starts a comment, and spaces are trimmed or joined.
  if ($tests -match '[\s#]') { throw "A test name has a space or #, so it can't be listed for run_web_tests: $($tests -match '[\s#]')" }
  New-Item -ItemType Directory -Force $dir | Out-Null
  if ($tests) {
    $list = [IO.Path]::GetFullPath("$dir/tests.txt", $PWD.Path)
    [IO.File]::WriteAllText($list, ($tests -join "`n") + "`n"); $arguments += "--test-list=$list"
  }
  $t0 = Get-Date
  # A browser left from an earlier run in this folder may still hold that run's log, so then use another name.
  $log = "$dir/$script.log"; Remove-Item $log, "$log.err" -ErrorAction SilentlyContinue
  if ((Test-Path $log) -or (Test-Path "$log.err")) { $log = "$dir/$script-$($t0.ToString('yyyyMMdd-HHmmss')).log" }
  $p = if ($ownDesktop) { Start-OnOwnDesktop "vpython3 third_party/blink/tools/$script.py $($arguments -join ' ') > $log 2> $log.err" }
  else {
    Start-Process vpython3 -ArgumentList (@("third_party/blink/tools/$script.py") + $arguments) -NoNewWindow -PassThru -ErrorAction Stop `
      -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  }
  # While it runs, note each test browser's flags: a browser that hangs on exit may no longer show them.
  $seen = @{}; $crashpad = @{}   # which browsers had a crash handler of their own
  $browsers = { if ($IsWindows) { @(Get-CimInstance Win32_Process -Filter "Name='content_shell.exe' OR Name='headless_shell.exe' OR Name='chromedriver.exe'" -ErrorAction Stop | Where-Object { $_.CreationDate -ge $t0 -and $_.CommandLine -notmatch '--type=' }) } }
  while (-not $p.WaitForExit(15000)) {
    if (-not $IsWindows) { continue }
    try { foreach ($c in & $browsers) { if ($c.CommandLine) { $seen[$c.ProcessId] = $c.CommandLine } } ; foreach ($h in @(Get-CimInstance Win32_Process -Filter "Name='crashpad_handler.exe'" -ErrorAction Stop)) { $crashpad[$h.ParentProcessId] = $true } }
    catch { Write-Host "=== couldn't list the test browsers, will try again: $_" }   # never a reason to stop a good run
  }
  $out = (Get-Content $log, "$log.err" -Raw -ErrorAction SilentlyContinue) -join "`n"
  if ($out -match 'holding the OS lock') { return $out }   # another run's browsers aren't this run's
  try {
    $left = & $browsers
    if ($left) { Start-Sleep 30; $left = & $browsers }   # browsers that close normally are gone by now
    foreach ($c in $left) {
      $line = $c.CommandLine ?? $seen[$c.ProcessId]
      $suite = if ($line) { ([regex]::Matches($line, '--(enable|disable)-blink-features=\S+').Value -join ' ') } else { 'its flags are unknown' }
      $handler = if ($crashpad[$c.ProcessId]) { 'had a crashpad_handler' } else { 'no crashpad_handler seen' }
      $note = "=== test browser hung on exit: $($c.Name -replace '\.exe$') $($c.ProcessId), started $($c.CreationDate.ToString('s')), $suite, $handler. Run: $dir"
      Write-Host $note; Add-Content "$dir/hung-browsers.txt" $note
      $resumed = try { Resume-Browser $c } catch { "couldn't resume it: $_" }
      $note = "=== $($c.Name -replace '\.exe$') $($c.ProcessId): $resumed"; Write-Host $note; Add-Content "$dir/hung-browsers.txt" $note
    }
  } catch { Write-Host "=== couldn't check for test browsers left running: $_" }
  $out
}

# Windows: every web test in a content_shell that wasn't built here moves the mouse to (0, 0): config/local-tree/no-cursor-warp.diff
# stops that only in our builds. So another build's tests run on a desktop of their own, where they can't reach the mouse.
# The command goes through cmd.exe, which does the redirections. What it starts is on that desktop too, and in this process's job.
function Start-OnOwnDesktop([string]$command) {
  if (-not ('Incubator.Desktop' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.ComponentModel; using System.Diagnostics; using System.Runtime.InteropServices; using System.Text;
namespace Incubator { public static class Desktop {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct Startup { public int cb; public string reserved, desktop, title;
    public int x, y, width, height, xChars, yChars, fill, flags; public short show, reserved2; public IntPtr reserved3, input, output, error; }
  [StructLayout(LayoutKind.Sequential)] struct Info { public IntPtr process, thread; public int processId, threadId; }
  [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr mode, int flags, uint access, IntPtr security);
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcessW(string app, StringBuilder command, IntPtr processSecurity, IntPtr threadSecurity,
    bool inherit, uint flags, IntPtr environment, string folder, ref Startup startup, out Info info);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
  static IntPtr desktop;   // open until this process ends
  public static Process Start(string command, string folder) {
    if (desktop == IntPtr.Zero && (desktop = CreateDesktopW("IncubatorTests", IntPtr.Zero, IntPtr.Zero, 0, 0x10000000, IntPtr.Zero)) == IntPtr.Zero) throw new Win32Exception();
    var startup = new Startup { cb = Marshal.SizeOf<Startup>(), desktop = "IncubatorTests" };
    // CREATE_NO_WINDOW. A program that can't be put there doesn't start at all.
    if (!CreateProcessW(null, new StringBuilder("cmd.exe /d /s /c \"" + command + "\""), IntPtr.Zero, IntPtr.Zero, false, 0x08000000, IntPtr.Zero, folder, ref startup, out var info)) throw new Win32Exception();
    var process = Process.GetProcessById(info.processId); var keep = process.Handle; CloseHandle(info.thread); CloseHandle(info.process); return process;
  } } }
"@
  }
  [Incubator.Desktop]::Start($command, $PWD.ProviderPath)
}

# Whether a build's external/wpt tests run through WebDriver, as on Chromium's own bots: only with INCUBATOR_WEBDRIVER=1, and
# when that build has the two programs it takes (blink_tests builds them).
function Test-WebDriver([string]$target) {
  if ($env:INCUBATOR_WEBDRIVER -ne '1') { return $false }
  $end = if ($IsWindows) { '.exe' } else { '' }
  -not @('headless_shell', 'chromedriver' | Where-Object { -not (Test-Path "out/$target/$_$end") }).Count
}
function Read-WebDriverResults([string]$what, [string]$web, [string]$to) {
  $said = & $(if ($IsWindows) { 'python' } else { 'python3' }) "$PSScriptRoot/webdriver-results.py" $what $web $to 2>&1 | Out-String
  if ($LASTEXITCODE) { throw "The WebDriver results couldn't be read ($what): $said" }
  $said.Trim()
}

# Ubuntu doesn't let a browser that isn't installed set up its sandbox, so there every browser runs without one, plain Chromium too.
function Test-NoSandbox([string]$file = '/proc/sys/kernel/apparmor_restrict_unprivileged_userns') { $IsLinux -and (Test-Path $file) -and "$(Get-Content $file)".Trim() -eq '1' }
# With ASan, a test gets as long as on Chromium's own ASan and leak computers (infra/config, linux-blink-asan-rel: --timeout-ms 48000).
# The runner's own limit, 12 s with debug checks, cuts off tests that are only slow there, before they could show a memory error.
# A test that hangs still times out, and out\Default keeps the runner's limit.
$AsanTimeLimit = 48000
function Get-TimeLimit([string]$target) {
  if ((Test-Path "out/$target/args.gn") -and (Get-Content "out/$target/args.gn" -Raw) -match '(?m)^\s*is_asan\s*=\s*true') { "--timeout-ms=$AsanTimeLimit" }
}
# The runner looks for "file.cc(12)] message" in what a crashed browser printed, to put it in run_histories.json. Chromium has written
# "file.cc:12] message" for a while, so it found nothing, and every crash looked alike. So it reads both while our tests run, with the
# folder too, and gets its own text back afterwards. If Chromium changes that line, nothing is replaced: crashes have no place then, and all count.
function Use-CrashMessages([scriptblock]$Run) {
  $file = "$PWD/third_party/blink/tools/blinkpy/web_tests/models/test_failures.py"; $bytes = $null
  if (Test-Path $file) {
    $ours = '|:[0-9]+))\]? (.*)$'; $text = [IO.File]::ReadAllText($file)
    # A run that was killed left it changed: Chromium's own text first, so that this run puts that back. stack-tree.py switch does the same.
    if ($text.Contains($ours)) { git checkout -q -- $file; $text = [IO.File]::ReadAllText($file) }
    $new = $text.Replace('([a-zA-Z0-9_.]+\.[a-zA-Z0-9_]+\([0-9]+\))\]? (.*)$', '((?:[a-zA-Z]:)?[-a-zA-Z0-9_./\\]+\.[a-zA-Z0-9_]+(?:\([0-9]+\)|:[0-9]+))\]? (.*)$')
    if ($new -cne $text) { $bytes = [IO.File]::ReadAllBytes($file); [IO.File]::WriteAllText($file, $new, [Text.UTF8Encoding]::new($false)) }
    elseif (-not $text.Contains($ours)) { Write-Host "=== run_web_tests won't say where a crash happened: test_failures.py has changed, see Use-CrashMessages" }
  }
  try { & $Run } finally { if ($bytes) { [IO.File]::WriteAllBytes($file, $bytes) } }
}

# Runs the tests, after any other web test run has finished (they share server ports), and returns the runner's output.
# Results are in $dir/layout-test-results, with every attempt in run_histories.json. Missing, old or incomplete results
# throw: they count as not run, never as passed.
# With Test-WebDriver, run_wpt_tests.py runs external/wpt in headless_shell first, except what Chromium's own lists keep in
# content_shell or Chrome. Then run_web_tests.py runs every test that didn't run there, so none is left out or run twice, and the
# results are joined. A test that ran there has runner = webdriver in both files.
function Invoke-TestRunner([string]$target, [string]$dir, [string[]]$arguments, [string[]]$tests) {
  if (Test-NoSandbox) { $arguments += '--additional-driver-flag=--no-sandbox' }
  $res = "$dir/layout-test-results"
  # Without the two limits, the runner stops early after many failures, and its results are incomplete.
  $all = @('-t', $target, '--no-show-results', '--enable-leak-detection', '--exit-after-n-failures=1000000', '--exit-after-n-crashes-or-timeouts=1000000',
    "--results-directory=$dir", "--write-run-histories-to=$([IO.Path]::GetFullPath("$res/run_histories.json", $PWD.Path))") + $arguments
  Remove-Item -Recurse -Force $res, "$dir/webdriver" -ErrorAction SilentlyContinue
  $web = $null; $limit = @(Get-TimeLimit $target)
  if (Test-WebDriver $target) {
    # The runner's default depends on how many tests it's given, which is now less than all. Callers that name each test say so themselves.
    if (-not ($arguments -match '^--num-retries=')) { $arguments += '--num-retries=3'; $all += '--num-retries=3' }
    $webDir = [IO.Path]::GetFullPath("$dir/webdriver", $PWD.Path)
    $lists = 'content_shell', 'chrome' | ForEach-Object { "third_party/blink/web_tests/TestLists/$_.filter" }
    foreach ($l in $lists) { if (-not (Test-Path $l)) { throw "Chromium's list of the tests that don't run in headless_shell is gone: $l" } }
    $first = Start-TestRunner (@($all | Where-Object { $_ -notmatch '^--(results-directory|write-run-histories-to)=' }) + "--results-directory=$webDir" +
      @($lists | ForEach-Object { "--inverted-test-launcher-filter-file=$_" }) + @(if ($limit) { '--timeout-multiplier=5' })) $webDir $tests -script run_wpt_tests -ownDesktop:($IsWindows -and $target -notin 'Default', 'Asan')
    $web = "$webDir/layout-test-results"
    if (-not (Test-Path "$web/full_results.json")) {
      if ($first -notmatch 'No tests to run') { throw "run_wpt_tests didn't run to the end (no full_results.json): $((@($first -split "`n" | Where-Object { $_.Trim() }) | Select-Object -Last 3) -join ' ')" }
      $web = $null   # none of these tests is for it
    } elseif ($first -match 'test\(s\) never completed|Exiting early') { throw "run_wpt_tests didn't run to the end: $($Matches[0])" }
    else {
      [void](Read-WebDriverResults ran $web "$webDir/ran.filter")
      $all += "--test-launcher-filter-file=$webDir/ran.filter", '--zero-tests-executed-ok'
    }
  }
  $all += $limit
  do {
    $start = Get-Date
    $out = Use-CrashMessages { Start-TestRunner $all $dir $tests -ownDesktop:($IsWindows -and $target -notin 'Default', 'Asan') }
    $busy = $out -match 'holding the OS lock'
    if ($busy) { Start-Sleep 60 }
  } while ($busy)
  $last = ($out -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' '
  foreach ($f in 'full_results.json', 'run_histories.json') {
    if (-not (Test-Path "$res/$f") -or (Get-Item "$res/$f").LastWriteTime -lt $start) { throw "run_web_tests didn't run to the end (no new $f): $last" }
  }
  $r = (Get-Content "$res/full_results.json" -Raw) -replace '^ADD_RESULTS\(|\);\s*$' | ConvertFrom-Json
  if (-not $r -or $r.interrupted) { throw "run_web_tests didn't run to the end: $last" }
  if ($web) { "$first`n$out`n$(Read-WebDriverResults merge $web $res)" } else { $out }
}

# A test browser that hung on exit was frozen (suspended), not stuck: resuming it lets Windows finish ending it (seen on
# 2026-12-26 with an administrator's resume). Try it as this user, and say what happened; the browser stays in the log.
function Resume-Browser($c) {
  if (-not ('Incubator.Native' -as [type])) {
    Add-Type -Namespace Incubator -Name Native -MemberDefinition @"
[DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
[DllImport("kernel32.dll")] public static extern bool GetProcessTimes(IntPtr h, out long created, out long exited, out long kernel, out long user);
[DllImport("kernel32.dll")] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
[DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr process);
"@
  }
  $h = [Incubator.Native]::OpenProcess(0x0800 -bor 0x1000 -bor 0x00100000, $false, [int]$c.ProcessId)   # SUSPEND_RESUME, QUERY_LIMITED, SYNCHRONIZE
  if ($h -eq [IntPtr]::Zero) { return "couldn't open it to resume it (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))" }
  try {
    # The same process, not a new one that reused its id since the list was made.
    $created = 0L; $x = 0L; [void][Incubator.Native]::GetProcessTimes($h, [ref]$created, [ref]$x, [ref]$x, [ref]$x)
    if ([math]::Abs(([datetime]::FromFileTime($created) - $c.CreationDate).TotalSeconds) -gt 1) { return 'its id now belongs to another process; not resumed' }
    $status = [Incubator.Native]::NtResumeProcess($h)
    if ($status -ne 0) { return "couldn't resume it (status 0x{0:X8})" -f $status }
    if ([Incubator.Native]::WaitForSingleObject($h, 10000) -eq 0) { 'resumed, then it ended' } else { 'resumed, but it is still there' }
  } finally { [void][Incubator.Native]::CloseHandle($h) }
}
# Puts this script's process, and every process it starts from now on, in a job that Windows ends when this process
# ends, so nothing a batch started (a test browser, node, a headless Chrome) outlives it. Holds nothing else.
function Enter-BatchJob([string]$scriptPath) {
  if (-not $IsWindows) { return }
  # Only when this script is the process's own entry point (pwsh -File): run with & it shares its caller's process,
  # and the job would then hold the caller and everything it starts later.
  $me = (Resolve-Path $scriptPath).Path
  if (-not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -and (Resolve-Path $_ -ErrorAction SilentlyContinue).Path -eq $me })) { return }
  if (-not ('Incubator.Job' -as [type])) {
    Add-Type -Namespace Incubator -Name Job -MemberDefinition @"
[DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr CreateJobObject(IntPtr attributes, string name);
[DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetInformationJobObject(IntPtr job, int infoClass, byte[] info, int length);
[DllImport("kernel32.dll", SetLastError=true)] public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
"@
  }
  $job = [Incubator.Job]::CreateJobObject([IntPtr]::Zero, $null)
  # JOBOBJECT_EXTENDED_LIMIT_INFORMATION (144 bytes on x64) with LimitFlags = KILL_ON_JOB_CLOSE (0x2000) at offset 16.
  $info = [byte[]]::new(144); [BitConverter]::GetBytes([uint32]0x2000).CopyTo($info, 16)
  if (-not [Incubator.Job]::SetInformationJobObject($job, 9, $info, $info.Length) -or
      -not [Incubator.Job]::AssignProcessToJobObject($job, [Diagnostics.Process]::GetCurrentProcess().Handle)) {
    Write-Host "=== couldn't put this batch in a job (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error())); leftovers are ended by port instead"
    return
  }
  $script:batchJob = $job   # kept open until this process ends; Windows then ends whatever is left in it
}

# HTML-Additions' runner (tools/run-tests.mjs) attaches to whatever Chrome holds CHROME_PORT, 9335 if unset. Give each
# run a free port of its own, and afterwards end any Chrome still holding it, with its whole process tree.
function Get-FreePort { $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop(); $port }
function Stop-TestChrome([int]$port, [string]$chromium) {
  if (-not $IsWindows) { pkill -KILL -f -- "--remote-debugging-port=$port( |`$)"; return }
  foreach ($c in Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" -ErrorAction SilentlyContinue | Where-Object {
      $_.CommandLine -match "--remote-debugging-port=$port\b" -and $_.CommandLine -notmatch '--type=' -and $_.ExecutablePath -like "$chromium\out\*" }) {   # the browser; /T takes its children
    taskkill /T /F /PID $c.ProcessId 2>&1 | Out-Null
    Write-Host $(if ($LASTEXITCODE) { "=== couldn't end a test Chrome left on port $port (pid $($c.ProcessId))" } else { "=== ended a test Chrome left on port $port (pid $($c.ProcessId))" })
  }
}