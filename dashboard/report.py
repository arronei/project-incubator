#!/usr/bin/env python3
"""Report what this computer is doing to the status dashboard.

Reads the logs that the builds and tests already write, and posts a short summary every few seconds. It never writes
to those logs, never starts or stops anything, and needs only Python's standard library (3.9 or later). The settings
file says which logs to read; see examples/.

  python3 report.py report.local.json          keep reporting
  python3 report.py report.local.json --once   print one report and stop (for checking a config)
"""
import ctypes
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from collections import deque
from datetime import datetime, timedelta, timezone
from glob import glob

# Change this with every change to this file. The page says so when a computer still runs an older one.
VERSION = "2027-01-02.13"

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:   # the page says so when one is missing
    import steps as worker
except Exception:
    worker = None
try:
    import check as checker
except Exception:
    checker = None

WINDOWS = os.name == "nt"


def open_shared(path):
    """Open for reading without stopping anyone else from writing, renaming or deleting the file (Windows locks it otherwise)."""
    if not WINDOWS:
        return open(path, "rb")
    import msvcrt
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateFileW.restype = ctypes.c_void_p
    k.CreateFileW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32,
                              ctypes.c_uint32, ctypes.c_void_p]
    # GENERIC_READ; share read, write and delete; OPEN_EXISTING; normal attributes
    h = k.CreateFileW(str(path), 0x80000000, 7, None, 3, 0x80, None)
    if h is None or h == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    return os.fdopen(msvcrt.open_osfhandle(h, os.O_RDONLY | os.O_BINARY), "rb")


# A day or time that no calendar has.
IMPOSSIBLE = re.compile(r"(?<!\d)(?:(?!(?:19|20)\d\d)\d{4}-\d\d-\d\d|\d{4}-(?!0[1-9]|1[0-2])\d\d-\d\d|\d{4}-\d\d-(?!0[1-9]|[12]\d|3[01])\d\d|\d{4}-\d\d-\d\dT(?:2[4-9]|[3-9]\d|\d\d:[6-9]\d|\d\d:\d\d:[6-9]\d))")


def read_text(path, limit=4_000_000):
    try:
        with open_shared(path) as f:
            data = f.read(limit)
            if len(data) == limit and (more := f.read()):   # of a very long one, the start and the end
                data = data[:limit // 4] + b"\n" + (data + more)[-limit // 4 * 3:]
    except OSError:
        return ""
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text = data.decode("utf-16", "replace")
    else:
        text = data.decode("utf-8-sig", "replace")
    text = text.replace("\r\n", "\n")
    if IMPOSSIBLE.search(text):   # a damaged line mustn't take the whole card away
        text = "".join(x for x in text.splitlines(True) if not IMPOSSIBLE.search(x))
    return text


def newest(pattern):
    return max(glob(os.path.expanduser(pattern)), key=mtime, default=None)


def mtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0


def when(text):
    """2026-12-25T09:06:42 is this computer's time; with a Z it is UTC. Returns seconds since 1970."""
    text = re.sub(r"\.\d+", "", text)   # PowerShell writes more digits than Python 3.9 reads
    if text.endswith("Z"):
        return datetime.fromisoformat(text[:-1] + "+00:00").timestamp()
    return datetime.fromisoformat(text).timestamp()


def moment(text):
    """when(), for a file that another program writes: 0 for anything that isn't a time."""
    try:
        return when(text)
    except (AttributeError, TypeError, ValueError):
        return 0


def clock(at):
    return datetime.fromtimestamp(at).strftime("%I:%M %p").lstrip("0")


def day_clock(at):
    """The same, with the day when it isn't today."""
    day = datetime.fromtimestamp(at)
    return ("" if day.date() == datetime.fromtimestamp(time.time()).date() else f"{day:%b} {day.day}, ") + clock(at)


def passed(line, since):
    """Is the time over that a line such as "Nightly run at 6:00 PM" names, going by when it was written?"""
    m = re.search(r" at (\d{1,2})(?::(\d\d))? ?([AP]M)\b", line, re.I)
    if not m or not 0 < int(m[1]) < 13 or int(m[2] or 0) > 59:
        return False
    at = coming(*m.groups(), since)
    return time.time() > at + 86400 * (at < since) + 600


def coming(hour, minute, half, now=None):
    """The moment that a plan's "from 10 PM" means, in Pacific time: the next one, or one that has just passed. now: when the work began."""
    try:
        from zoneinfo import ZoneInfo
        zone = ZoneInfo("America/Los_Angeles")
    except Exception:   # Windows has no list of time zones; the computer's own is the same
        zone = None
    now = now or time.time()
    at = datetime.fromtimestamp(now, zone).replace(hour=int(hour) % 12 + 12 * (half.upper() == "PM"), minute=int(minute or 0), second=0, microsecond=0)
    at += timedelta(days=(at.timestamp() <= now - 6 * 3600) - (at.timestamp() > now + 18 * 3600))
    return at.timestamp()


def read_json(path):
    try:
        found = json.loads(read_text(path) or "{}")
    except ValueError:
        return {}
    return found if isinstance(found, dict) else {}


def plural(n, one, many=None):
    return f"{n:,} {one if n == 1 else many or one + 's'}"


class Lines:
    """The complete lines added to a growing log since the last call. Starts over when the log is replaced."""

    def __init__(self, path):
        self.path, self.pos, self.rest, self.key = path, 0, b"", None

    def new(self):
        """Returns (started_over, lines)."""
        try:
            st = os.stat(self.path)
        except OSError:
            return False, []
        key = st.st_ino
        fresh = self.key is None or key != self.key or st.st_size < self.pos
        if fresh:
            self.pos, self.rest, self.key = 0, b"", key
        if st.st_size == self.pos:
            return fresh, []
        with open_shared(self.path) as f:
            f.seek(self.pos)
            data = f.read()
            self.pos = f.tell()
        parts = (self.rest + data).split(b"\n")
        self.rest = parts.pop()
        return fresh, [p.decode("utf-8", "replace").rstrip("\r") for p in parts]


# What proves that work goes on: these programs, or an interpreter that runs one of these scripts.
PROGRAMS = re.compile(r"(siso|ninja|clang|clang-cl|clang\+\+|clang-\d+|lld|ld\.lld|lld-link|rustc|content_shell|headless_shell|\w*unittests)(\.exe)?$", re.I)
SCRIPTS = re.compile(r"((?:run-full\d*|run|fast-pass|gates|repeat-flaky|build-test-send|quick-compile|separate-build)\.ps1|run_web_tests(?:\.py)?|run_benchmark|one-off\.py|"
                     r"run-tests\.mjs|test-[\w-]+\.(?:ps1|py|sh|m?js)|gclient(?:\.py)?|autoninja(?:\.py|\.bat)?|stack-tree\.py|get-plain-shell\.py|shell-build\.sh|mach)$", re.I)
INTERPRETERS = re.compile(r"(python[\d.]*|vpython3?|pythonw|pwsh|powershell|node|cmd|bash|sh)(\.exe|\.bat)?$", re.I)
# What a script's step may run besides those. Other people's work uses them too, so they count for nothing else.
OTHERS = re.compile(r"(git|git-remote-https|curl|wget|tar|xz|unzip|rsync|scp|gsutil|cargo|make|gmake|cmake)(\.exe)?$", re.I)
# A test browser can hang for days after its test, so it proves something only in its first three minutes. Tests keep starting new ones.
BROWSERS = re.compile(r"content_shell|headless_shell|unittests", re.I)
# The programs that a kind of work can't go on without.
BUILD, TESTS = r"siso|ninja|clang|lld|rustc|gclient|one-off|shell-build|mach", r"run_web_tests|content_shell|headless_shell|unittests|run-tests"
FULL, SPEED, REPEATS = r"run-full|fast-pass|quick-compile|stack-tree|run_web_tests|autoninja|siso|ninja", r"run_benchmark|gates", r"repeat-flaky|get-plain|run_web_tests"
# Scripts that end with their work, so they are work even when they use little of the processor.
SURE = r"^(run-full|run\.ps1|fast-pass|repeat-flaky|build-test-send|get-plain|separate-build|gclient|one-off)"


def known(argv):
    """The build or test program or script that a command line runs, or None. Only what is run counts, not a file that is
    just named, as when someone reads a log or waits for a script to end."""
    base = lambda x: re.split(r"[\\/]", x.strip("\"'"))[-1]
    if not argv or not argv[0]:
        return None
    name = base(argv[0])
    for kind in (PROGRAMS, SCRIPTS):
        if m := kind.match(name):
            return m[1].lower()
    if m := OTHERS.match(name):
        return "other: " + m[1].lower()
    if not INTERPRETERS.match(name):
        return None
    rest = argv[1:]
    if re.match(r"pwsh|powershell", name, re.I):
        for i, x in enumerate(rest):
            if re.match(r"-(c|command)$", x, re.I):   # a whole command: the script has to be what one of its parts runs
                for part in re.split(r"[;|{}()\n]|&&|=", " ".join(rest[i + 1:]).strip("\"' ")):
                    first = re.match(r"\s*[&.]?\s*(?:\"([^\"]+)\"|'([^']+)'|([^\s\"']+))", part)
                    if first and (m := SCRIPTS.match(base(first[1] or first[2] or first[3]))):
                        return m[1].lower()
                return None
            if re.match(r"-(f|file)$", x, re.I):
                m = SCRIPTS.match(base(rest[i + 1])) if len(rest) > i + 1 else None
                return m and m[1].lower()
        # Without either, the first word that isn't an option or its value.
        x = next((x for x, before in zip(rest, [""] + rest) if not x.startswith("-") and not re.match(r"-(ex|executionpolicy|ep|wd|workingdirectory|w|windowstyle)$", before, re.I)), "")
        m = SCRIPTS.match(base(x))
        return m and m[1].lower()
    for x in rest[:8]:
        if x.startswith("-") or re.match(r"/[a-z]$", x, re.I) or INTERPRETERS.match(base(x)):
            if x == "-c":
                return None
            continue
        m = SCRIPTS.match(base(x))   # the first word that isn't an option is what it runs
        return m and m[1].lower()
    return None


def words(line):
    """The words of a Windows command line, without the quotes around them."""
    line = re.sub(r'(?i)(\s/[a-z]\s+)"(.*)"\s*$', r"\1\2", line)   # cmd /c "a whole command"
    return [a or b for a, b in re.findall(r'"([^"]*)"|(\S+)', line)]


class Process(ctypes.Structure):
    """Windows' PROCESSENTRY32W."""
    _fields_ = [("size", ctypes.c_uint32), ("usage", ctypes.c_uint32), ("pid", ctypes.c_uint32), ("heap", ctypes.c_size_t),
                ("module", ctypes.c_uint32), ("threads", ctypes.c_uint32), ("parent", ctypes.c_uint32), ("priority", ctypes.c_int32),
                ("flags", ctypes.c_uint32), ("name", ctypes.c_wchar * 260)]


PARENTS = {}   # on Windows, from the last look: {process id: (the one that started it, name)}


def windows_programs():
    """The build and test programs that run on this Windows computer, as {process id: (name, when it started, seconds of processor time)}."""
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateToolhelp32Snapshot.restype = ctypes.c_void_p
    k.CreateToolhelp32Snapshot.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
    for step in (k.Process32FirstW, k.Process32NextW):
        step.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    k.CloseHandle.argtypes = [ctypes.c_void_p]
    snapshot, found = k.CreateToolhelp32Snapshot(2, 0), {}   # 2: the list of processes
    if snapshot is None or snapshot == ctypes.c_void_p(-1).value:
        raise OSError("no list of processes")
    entry = Process(size=ctypes.sizeof(Process))
    more = k.Process32FirstW(snapshot, ctypes.byref(entry))
    PARENTS.clear()
    while more:
        PARENTS[entry.pid] = (entry.parent, entry.name)
        line = windows_ask(k, entry.pid, True) if INTERPRETERS.match(entry.name) else ""
        if name := known([entry.name] + words(line)[1:]):
            found[entry.pid] = (name, *windows_ask(k, entry.pid, False))
        more = k.Process32NextW(snapshot, ctypes.byref(entry))
    k.CloseHandle(snapshot)
    return found


def windows_ask(k, pid, command):
    """A process's command line, or else when it started and its processor time. "" or zeros if Windows doesn't say."""
    nothing = "" if command else (0, 0)
    k.OpenProcess.restype = ctypes.c_void_p
    k.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
    handle = k.OpenProcess(0x1000, 0, pid)   # the least that allows the question
    if not handle:
        return nothing
    try:
        if not command:
            t = [ctypes.c_uint64() for _ in range(4)]   # started, ended, in Windows itself, in the program: units of 100 ns
            k.GetProcessTimes.argtypes = [ctypes.c_void_p] * 5
            if not k.GetProcessTimes(handle, *[ctypes.byref(x) for x in t]):
                return nothing
            return t[0].value / 1e7 - 11_644_473_600, (t[2].value + t[3].value) / 1e7   # Windows counts from 1601
        ask = ctypes.WinDLL("ntdll").NtQueryInformationProcess
        ask.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p]
        ask.restype = ctypes.c_int32
        room, size = ctypes.create_string_buffer(70_000), ctypes.c_uint32()
        if ask(handle, 60, room, len(room), ctypes.byref(size)) < 0:   # 60: its command line
            return nothing
        length = ctypes.c_uint16.from_buffer(room).value   # a UNICODE_STRING: its length in bytes, then where the text is
        where = ctypes.c_void_p.from_buffer(room, ctypes.sizeof(ctypes.c_void_p)).value
        return ctypes.wstring_at(where, length // 2) if where and length else nothing
    finally:
        k.CloseHandle(handle)


def programs():
    """The build and test programs that run on this computer, as {process id: (name, when it started, seconds of processor time)}."""
    if WINDOWS:
        return windows_programs()
    with open("/proc/stat") as f:
        boot = int(re.search(r"^btime (\d+)", f.read(), re.M)[1])
    tick, found = os.sysconf("SC_CLK_TCK"), {}
    for folder in glob("/proc/[0-9]*"):
        try:
            with open(folder + "/cmdline", "rb") as f:
                name = known(f.read(4000).decode("utf-8", "replace").split("\0"))
            if name:
                with open(folder + "/stat") as f:
                    x = f.read().rsplit(")", 1)[1].split()   # from the third field on
                if x[0] != "Z":
                    found[int(folder.split("/")[2])] = (name, boot + int(x[19]) / tick, (int(x[11]) + int(x[12])) / tick)
        except (OSError, IndexError, ValueError):   # it ended meanwhile
            continue
    return found


def family(pid):
    """A program and the ones that started it, from the inside out, as [(process id, command line in words, when it started)]."""
    out, k = [], ctypes.WinDLL("kernel32") if WINDOWS else None
    if not WINDOWS:
        with open("/proc/stat") as f:
            boot = int(re.search(r"^btime (\d+)", f.read(), re.M)[1])
    while pid > 1 and len(out) < 15:
        try:
            if WINDOWS:
                parent, name = PARENTS[pid]
                argv, start = [name] + words(windows_ask(k, pid, True))[1:], windows_ask(k, pid, False)[0]
                if not start:
                    break   # it ended meanwhile
                if out and start > out[-1][2]:
                    break   # the one that started it is gone, and another program has its number now
            else:
                with open(f"/proc/{pid}/cmdline", "rb") as f:
                    argv = f.read(200_000).decode("utf-8", "replace").strip("\0").split("\0")
                with open(f"/proc/{pid}/stat") as f:
                    x = f.read().rsplit(")", 1)[1].split()
                parent, start = int(x[1]), boot + int(x[19]) / os.sysconf("SC_CLK_TCK")
        except (OSError, KeyError, IndexError, ValueError):
            break
        if re.match(r"claude", re.split(r"[\\/]", argv[0])[-1], re.I):
            break   # what's outside of it started everything that is done by hand
        out.append((pid, argv, start))
        pid = parent
    return out


# What to call work that no log names, by the program that does it. The first one that is found counts.
CALLED = [(r"repeat-flaky", "Repeating unsteady tests"), (r"run_benchmark", "Speed check"), (r"mach$", "Firefox build or test"),
          (r"get-plain", "Getting Google's Chromium"), (r"gclient", "Getting Chromium's code"), (r"stack-tree", "Putting patches together"),
          (r"run_web_tests", "Web tests"), (r"run-tests", "Proposal tests"), (r"siso|ninja|clang|lld|rustc", "Building"),
          (r"unittests", "Unit tests"), (r"content_shell|headless_shell", "A test browser")]


def describe(lines):
    """What a program does, from its own command line and those of the ones that started it, inside out."""
    names = [(known(argv) or "", argv) for _, argv, _ in lines]
    for pattern, what in CALLED:
        if found := [argv for name, argv in names if re.search(pattern, name)]:
            found = max(found, key=lambda argv: bool(re.search(r"^-C" if what == "Building" else r"^(-t|--target)", "\n".join(argv), re.M)))   # the one that says where
            break
    else:
        return next((name for name, _ in names if name), "A build or test")
    text = " ".join(found)
    if m := re.search(r"(?:^|\s)" + ("-C" if what == "Building" else "(?:-t|--target)") + r"[ =]?(?:\S*[\\/])?([\w.-]+)", text):
        what += f" in out/{m[1]}" if what == "Building" else f", {m[1]} build"
    if what.startswith("Web tests"):
        tests = [x for x in found[1:] if re.match(r"(\./)?(third_party|external|wpt_internal|virtual|fast|http|css\d*|editing|accessibility|animations|webexposed|shadow-dom|inspector-protocol)[\\/]", x)
                 and not x.endswith("run_web_tests.py")]
        if tests:
            what += ": " + ("/".join(re.split(r"[\\/]", tests[0].rstrip("\\/"))[-2:]) if len(tests) == 1 else f"{len(tests)} tests or folders")
    elif what.startswith("Speed check") and (m := re.search(r"\b(blink_perf[\w.]*|speedometer\S*|jetstream\S*)", text)):
        what += f": {m[1]}"
    return what


def own_part(lines):
    """How many of these programs, from the inside out, do the work that describe() names. What started them comes after."""
    pattern = next((p for p, _ in CALLED if any(re.search(p, known(argv) or "") for _, argv, _ in lines)), "")
    return 1 + max((i for i, (_, argv, _) in enumerate(lines) if (name := known(argv)) and re.search(pattern, name)), default=0)


def started_by(lines):
    """The script that started a program, from the ones around it, inside out."""
    for _, argv, _ in lines:
        if INTERPRETERS.match(re.split(r"[\\/]", argv[0])[-1]):
            if script := next((x for x in re.split(r"[\s\"';&|]+", " ".join(argv[1:])[:2000]) if re.search(r"\.(sh|ps1|py|mjs|js|bat)$", x, re.I)), None):
                return re.split(r"[\\/]", script)[-1]
    return ""


def is_script(argv):
    """Does this program run a script or a whole command, and not just wait for somebody to type?"""
    return bool(INTERPRETERS.match(re.split(r"[\\/]", argv[0])[-1])) and any(not x.startswith("-") for x in argv[1:])


def whole_build(argv):
    """Is it the script of the full build? One that only waits for it, or that has it in its text, isn't."""
    return "-c" not in argv[1:3] and bool(re.match(r"run-full|nightly", started_by([(0, argv, 0)]) or known(argv) or ""))


class Programs:
    """Which build and test programs run now. now is None when that can't be told."""

    def __init__(self):
        self.now, self.at, self.cores, self.last, self.shown, self.owners, self.homes, self.families = None, 0, 0, {}, {}, set(), {}, {}

    def look(self):
        before, at = self.now or {}, time.time()
        try:
            self.now = programs()
        except (OSError, AttributeError, ValueError, TypeError):
            self.now = None
            return
        used = sum(cpu - before[pid][2] for pid, (name, start, cpu) in self.now.items() if pid in before and before[pid][:2] == (name, start))
        self.cores, self.at = used / max(at - self.at, 1), at
        for pid, (name, start, _) in self.now.items():
            if self.counts(name, start):
                self.last[pid] = (name, start, at)
        self.last = {pid: x for pid, x in self.last.items() if at - x[2] < 900}

    def counts(self, name, start):
        return not BROWSERS.search(name) or time.time() - start < 180

    def any(self, kind="", by=None, since=None, others=False):
        """Does a program of this kind run? None: can't tell. by: only one that had started then or soon after. A job whose
        log ended before isn't proven by a program that came later. since: only one that started after that."""
        if self.now is None:
            return None
        return any(self.fits(name, start, kind, by, since, others) and self.counts(name, start) for name, start, _ in self.now.values())

    def fits(self, name, start, kind, by, since, others):
        return bool((others if name.startswith("other: ") else re.search(kind, name)) and (by is None or start <= by + 300) and (since is None or start >= since - 5))

    def lines(self, pid):
        """What started a program, or nothing when that can't be told."""
        if pid not in self.families:
            try:
                self.families[pid] = self.line_up(pid)
            except (OSError, AttributeError, ValueError, TypeError, ctypes.ArgumentError):
                self.families[pid] = []
        return self.families[pid] if len(self.families[pid]) > 1 else []   # alone: what started it is gone

    def mine(self, kind="", owner=None, began=None, others=False, only=False):
        """Who started the programs of this kind that run: did that process (owner), or else the script's step that began then, start any
        of them? None: can't tell. The programs of steps.py's runs (self.owners) are never an older script's. only: did it start all of them?"""
        unknown, found = False, []
        for pid, (name, start, _) in (self.now or {}).items():
            if not self.fits(name, start, kind, None, None, others) or not self.counts(name, start):
                continue
            if re.match(r"run-full|nightly", name):
                found.append(False)
            elif not (lines := self.lines(pid)):
                unknown = True
            else:
                started = {x[0] for x in lines}
                did = owner in started if owner else not self.owners & started and self.step_did(lines, began)
                unknown = unknown or did is None
                found += [did] if did is not None else []
        if only and False in found or not only and True in found:
            return not only
        return None if unknown or self.now is None or only and not found else only

    def only_theirs(self, kind):
        """Are all the programs of this kind those of steps.py's runs?"""
        found = [self.lines(pid) for pid, (name, start, _) in (self.now or {}).items() if self.fits(name, start, kind, None, None, False) and self.counts(name, start)]
        return bool(found) and all(self.owners & {x[0] for x in lines} for lines in found)

    def home(self, began):
        """The processes that a script's step works under: what started the programs that began with it. It's remembered, because those end."""
        found = self.homes.setdefault(began, set())
        for pid, (name, start, _) in (self.now or {}).items():
            if not began - 5 <= start <= began + 60 or not (lines := self.lines(pid)) or self.owners & {x[0] for x in lines} or any(whole_build(x[1]) for x in lines):
                continue
            found |= {x[0] for x in lines[1:] if is_script(x[1])} or {x[0] for x in lines[1:] if INTERPRETERS.match(re.split(r"[\\/]", x[1][0])[-1].lstrip("-"))}
        while len(self.homes) > 200:
            del self.homes[next(iter(self.homes))]
        return found

    def step_did(self, lines, began):
        """A script's step began then. Is this one of its programs? None: maybe, because a shell that is open can have either a script or somebody in it."""
        if any(whole_build(x[1]) for x in lines):
            return False
        top = max(i for i, x in enumerate(lines) if i == 0 or known(x[1]))
        if began - 5 <= lines[top][2] <= began + 60:
            return True
        if home := self.home(began):
            return bool(home & {x[0] for x in lines[1:]})
        older = [x[1] for x in lines[1:] if x[2] <= began + 5]
        return any(is_script(x) for x in older) or (None if any(INTERPRETERS.match(re.split(r"[\\/]", x[0])[-1]) for x in older) else False)

    def strays(self, claimed):
        """Work that nothing on the card shows, by what it does. claimed: says of a program, by what started it, whether the card shows it."""
        jobs = {}
        for pid, (name, start, _) in (self.now or {}).items():
            if name.startswith("other: ") or not self.counts(name, start) or not (lines := self.lines(pid)) or self.owners & {x[0] for x in lines} or claimed(lines):
                continue
            top = max(i for i, x in enumerate(lines) if i == 0 or known(x[1]))
            if time.time() - lines[top][2] > 60 and len(lines) > jobs.get(lines[top][0], (0, ""))[0]:
                jobs[lines[top][0]] = (len(lines), describe(lines))
        return list(dict.fromkeys(what for _, what in jobs.values()))

    def line_up(self, pid):
        return family(pid)

    def build_folders(self):
        """Where the builds that run now write. One may run outside the usual folders, also in a view of the disk that only it has."""
        found = []
        for pid, (name, _, _) in (self.now or {}).items():
            if name != "siso" or WINDOWS:
                continue
            try:
                argv = family(pid)[0][1]
                out = next((argv[i + 1] if x == "-C" else x[2:] for i, x in enumerate(argv) if x == "-C" and i + 1 < len(argv) or x.startswith("-C") and len(x) > 2), ".")
                found.append(f"/proc/{pid}/root{out}" if out.startswith("/") else f"/proc/{pid}/cwd/{out}")
            except (OSError, IndexError, ValueError):
                continue
        return found

    def older(self, begun, later):
        """Does work go on that began at the first time, now that something else began later? Either one of its programs is from
        before that, or the script that started it. The nightly run isn't a script's step."""
        for pid, (name, start, _) in (self.now or {}).items():
            if start < begun - 5 or not self.counts(name, start):
                continue
            lines = self.lines(pid)
            if re.match(r"run-full|nightly", name) or any(whole_build(x[1]) for x in lines):
                continue
            if start < later - 2 or any(x[2] < later - 2 and is_script(x[1]) for x in lines) or self.home(begun) & {x[0] for x in lines[1:]}:
                return True
        return False

    def unlogged(self, ended, busy=True):
        """The work that runs while no log shows any: [{what, since, by}], the newest first. A program from before the last
        job's end belongs to that job, and gets two minutes to end too."""
        jobs, now = {}, time.time()
        for pid, (name, start, _) in (self.now or {}).items() if busy else ():
            if name.startswith("other: ") or not self.counts(name, start) or ended and now - ended < 120 and start <= ended:
                continue
            try:
                lines = self.line_up(pid)
            except (OSError, AttributeError, ValueError, TypeError, ctypes.ArgumentError):
                lines = [(pid, [name], start)]
            if not lines:   # it ended meanwhile
                continue
            top = max(i for i, x in enumerate(lines) if i == 0 or known(x[1]))   # the outermost one that is a build or test
            job = jobs.setdefault(lines[top][0], {"what": "", "depth": -1})
            if len(lines) > job["depth"] and (what := describe(lines)):
                own = own_part(lines)
                job.update(what=what, since=lines[own - 1][2], by=started_by(lines[own:]), depth=len(lines))
                if m := next((x for x in (started_by([y]) for y in lines) if re.match(r"test-[\w-]+\.(ps1|sh|py)$", x)), None):
                    job.update(what=f"Our scripts' own tests: {m}", by="")
        found = {(j["what"], j["by"]): j for j in sorted(jobs.values(), key=lambda j: -j["since"])}   # the oldest of the same ones
        # Tests start and end many short programs, so what ran a moment ago still counts: the card would come and go otherwise.
        self.shown = {key: x for key, x in self.shown.items() if now - x[1] <= 60 and (not ended or x[0]["since"] > ended or now - ended >= 120)}
        for key, j in found.items():
            old = self.shown.get(key)
            self.shown[key] = ({"what": j["what"], "since": min(j["since"], old[0]["since"]) if old else j["since"], "by": j["by"]}, now)
        return sorted((dict(x[0]) for x in self.shown.values()), key=lambda j: -j["since"])[:3]

    def last_seen(self, kind="", by=None):
        return max((at for name, start, at in self.last.values() if self.fits(name, start, kind, by, None, False)), default=0)

    def busy(self):
        """Do they really do something? One that got stuck uses no time and starts nothing."""
        if not self.now:
            return False
        ours = [(name, start) for name, start, _ in self.now.values() if not name.startswith("other: ")]
        return self.cores >= 0.5 or any(time.time() - start < 180 or re.search(SURE, name) for name, start in ours)


def running():
    """Is a build or test program running?"""
    return not WINDOWS and any(not name.startswith("other: ") for name, _, _ in programs().values())


SIZES = []   # [from when, how many CPUs]: a rented computer can come back bigger or smaller, and then other times count


def note_size(state, before=None):
    """Remember how many CPUs this computer has since it started. before: how many it had until the first note."""
    here = os.cpu_count()
    sizes = state.setdefault("sizes", [[0, before or here]])
    if sizes[-1][1] != here:
        sizes.append([min(started_up() or time.time(), time.time()), here])
    SIZES[:] = sizes


def size_at(at=None):
    """How many CPUs this computer had at a time, or has now. None when nothing was noted."""
    return next((n for since, n in reversed(SIZES) if at is None or since <= at + 5), None)


def started_up():
    """When this computer started, or 0 if that isn't known."""
    try:
        if WINDOWS:
            ticks = ctypes.windll.kernel32.GetTickCount64
            ticks.restype = ctypes.c_uint64
            return time.time() - ticks() / 1000
        with open("/proc/uptime") as f:
            return time.time() - float(f.read().split()[0])
    except (AttributeError, OSError, ValueError):
        return 0


class Activity:
    """When any of the watched files last changed, by size or time."""

    def __init__(self):
        self.last, self.seen = 0, {}

    def check(self, paths):
        for p in paths:
            try:
                st = os.stat(p)
            except OSError:
                continue
            sig = (st.st_size, st.st_mtime)
            if p not in self.seen:
                self.last = max(self.last, st.st_mtime)
            elif self.seen[p] != sig:
                self.last = time.time()
            self.seen[p] = sig
        return min(self.last, time.time()) or None


def expect(soonest, latest):
    """When something ends, from now. A wide guess is shown as a range."""
    now = time.time()
    return {"eta": now + latest, "eta_from": now + soonest if latest - soonest > max(900, 0.15 * latest) else None}


def minutes_text(low, high):
    """Seconds, as "8 minutes" or "3 to 8 minutes"."""
    low, high = round(low / 60), round(high / 60)
    return "less than a minute" if not high else plural(high, "minute") if low == high else f"{low or 1} to {plural(high, 'minute')}" if high > 1 else "about a minute"


class Steps:
    """The live step count of a Chromium build. While it runs, the build program (siso) answers on this computer, at the
    address it leaves in the build folder; "siso ps" asks the same way. This works even when the build prints nothing."""

    def __init__(self):
        self.folder, self.samples, self.moved, self.elsewhere = None, deque(), 0, []

    def read(self, folder):
        """Returns (done, total), or None when no build answers."""
        address = read_text(os.path.join(os.path.expanduser(folder), ".siso_port")).strip()
        if not re.fullmatch(r"(127\.0\.0\.1|localhost|\[::1\]):\d+", address):
            return None
        try:
            # No proxy: it is this computer.
            with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(f"http://{address}/api/progress", timeout=5) as f:
                p = json.load(f)
            done, total = int(p["done"]), int(p["total"])
        except (OSError, ValueError, KeyError, TypeError):   # it has ended, and left the file behind
            return None
        if total < 100:   # it is still working out what to build
            return None
        now = time.time()
        if folder != self.folder or self.samples and done < self.samples[-1][1]:
            self.folder = folder
            self.samples.clear()
        if not self.samples or done != self.samples[-1][1]:
            self.moved = now
        self.samples.append((now, done, total))
        while now - self.samples[0][0] > 1800:
            self.samples.popleft()
        return min(done, total), total

    def left(self, done, total, start):
        """Seconds until the build ends, as (soonest, latest), or None if it's too early to say. The number of steps still
        shrinks while a build runs, and its last files can be its slowest. So one guess is from the whole build's speed, and
        the other from how fast the steps that are left went down over the last half hour. The first files are slow too, so
        the first tenth of a build says nothing."""
        if done < total / 10:
            return None
        now, guesses = time.time(), []
        if now - start >= 300 and done:
            guesses.append((total - done) * (now - start) / done)
        t0, d0, n0 = self.samples[0]
        if now - t0 >= 300 and n0 - d0 > total - done:
            guesses.append((total - done) * (now - t0) / (n0 - d0 - total + done))
        return (min(guesses), max(guesses)) if guesses else None

    def add(self, r, out):
        """Make sure that a running build shows, whichever log it writes. A log that stopped before the build began is
        about something else, so its steps and failures are left out then."""
        usual = sorted(glob(os.path.join(os.path.expanduser(out), "*", ".siso_port")), key=mtime, reverse=True)
        for port in usual + [os.path.join(x, ".siso_port") for x in self.elsewhere]:
            if count := self.read(os.path.dirname(port)):
                break
        else:
            return r
        start = mtime(port)
        if r["state"] != "working" or (r.get("active") or 0) < start - 60:
            r = {"state": "working", "headline": f"Building Chromium in out/{os.path.basename(os.path.dirname(port))}".replace(" in out/.", ""), "since": start, "log": "",
                 "active": self.moved, "recent": r.get("recent", []), "next": r.get("next", [])}
        elif r.get("progress", {}).get("unit", "build steps") != "build steps" or r.get("proof") == TESTS:
            return r   # tests beside a build: the build's count isn't theirs
        r["progress"], r["proven"] = {"done": count[0], "total": count[1], "unit": "build steps"}, True
        left = self.left(*count, start)
        r["progress"]["early"] = not left   # then the server shouldn't guess either
        if left:
            r.update(expect(*left), eta_note="This build only, from its speed so far")
        return r


class Chain:
    """Work that a script does one step after the other, such as builds, tests and speed checks. The script adds a line
    to a log when a step starts and ends, and a plan names all the steps in order, so the page can show what is left:

      log    STEP <name> START <time>  and  STEP <name> END rc=<exit code> <time>    (02:39:51Z, or with the date)
      plan   <name> = <what the page calls it>    (one line for each step)

    A step whose text ends in a count, such as "Web tests, 38 patches", gets a bar of its own from the lines that the
    script adds to the log for each one:  RESULT <patch> ...  or  WT <patch> ...

    A text that ends in a time, such as "Speed check ~45 min", tells how long the step should take. Without one, the
    page goes by how long the same step, or similar ones, took before.
    """

    by_record = False
    LINE = re.compile(r"^STEP (.+?) (START|END)\b(.*?)(\d{4}-\d\d-\d\dT)?(\d\d:\d\d:\d\dZ)$", re.M)

    def __init__(self, cfg):
        self.log, self.plan = os.path.expanduser(cfg["log"]), os.path.expanduser(cfg["plan"])
        self.watch = [os.path.expanduser(w) for w in cfg.get("watch", [])]
        self.runs = [os.path.expanduser(w) for w in cfg.get("runs", [])]
        self.queue = os.path.expanduser(cfg.get("queue", ""))
        self.programs = None
        self.waiting, self.runs_after, self.after = [], [], []
        self.before = []   # (name, how long it took) of each step that ran to its end on this many CPUs, the latest last

    def within(self, step):
        """How many of the things that the current step counts are done, or None if it doesn't count any."""
        m = re.search(r", (\d+) (\w+)$", step["label"])
        if not m or not int(m[1]):
            return None
        text = read_text(self.log)
        begun = [x.end() for x in self.LINE.finditer(text) if (x[1], x[2]) == (step["name"], "START")]
        done = set(re.findall(r"^(?:RESULT|WT) (\S+)", text[begun[-1]:], re.M))
        return {"done": min(len(done), int(m[1])), "total": int(m[1]), "unit": f"{m[2]} in this step"}

    def read(self):
        """Every planned step, and any others that ran, each with its start and end. A log can go on for days, with new
        steps added at its end, so work that began more than an hour after everything before it had ended is a new run,
        and what came before isn't shown."""
        plan, runs, titles, groups = [], [], [""], {}   # runs: for each planned step, how many "# new run" lines are above it
        for line in read_text(self.plan).splitlines():
            if m := re.match(r"#\s*new run\b\s*:?\s*(.*)", line, re.I):
                runs.append(None)
                titles.append(m[1].strip())
            elif "=" in line and not line.startswith("#"):
                plan.append([x.strip() for x in line.split("=", 1)])
                runs.append(runs.count(None))
        runs = [n for n in runs if n is not None]
        said = [re.search(r"\s*~\s*(?=\d)(?:(\d+(?:\.\d+)?) ?h(?:ours?|rs?)?)? ?(?:(\d+) ?min(?:ute)?s?)?$", label) for _, label in plan]
        fits = size_at(mtime(self.plan)) == size_at()   # a time from before the computer changed size says nothing
        plan = [[name, label[:m.start()] if m else label] for (name, label), m in zip(plan, said)]
        for x in plan:   # small steps that belong together:  <name> = external-queries > Proposal tests ~2 min
            group, sign, label = x[1].partition(" > ")
            if sign:
                x[1] = f"{group}: {label}"
                groups[x[1]] = group
        begins = {}   # a step that waits for a time of day:  <name> = <label> from 10 PM ~45 min
        for x in plan:
            if m := re.search(r",? from (\d{1,2})(?::(\d\d))? ?([AP]M)$", x[1], re.I):
                group = groups.get(x[1])
                x[1], begins[x[0]] = x[1][:m.start()], m.groups()
                if group:
                    groups[x[1]] = group
        found, everything, limit = [], [], mtime(self.log) + 60
        for m in reversed(list(self.LINE.finditer(read_text(self.log)))):
            if m[4]:
                at = when(m[4] + m[5])
            else:   # only a time of day: the last one before the line that follows it
                at = when(datetime.fromtimestamp(limit, timezone.utc).strftime("%Y-%m-%dT") + m[5])
                at -= 86400 if at > limit else 0
            limit = at
            everything.append((m[1], m[2], m[3], at))
        if self.programs and everything and everything[0][1] == "START":
            self.programs.home(everything[0][3])   # noted now, while the programs that began with it still run
        # This run began at the first planned step. If that name is in the plan more than once, it's that many starts back.
        first, starts = plan[0][0] if plan else None, 0
        for f in everything:
            found.append(f)
            if first and f[:2] == (first, "START"):
                starts += 1
                if starts == [name for name, _ in plan].count(first):
                    break
        else:   # the first planned step was left out, or a new plan's work hasn't begun yet
            last = next((f for f in everything if f[1] == "START"), None)
            over = everything and everything[0][1] == "END"
            if not last or not starts and over and last[3] < mtime(self.plan):
                found = found[:found.index(last) + 1] if last else []   # the plan's work comes after this last step
        # A longer step of another run, from before this one's first step, that still goes on beside it.
        if self.programs and found and len(found) < len(everything) and found[-1][1] == "START":
            ended, top = {f[0] for f in found}, found[-1][3]
            for f in everything[len(found):]:
                if f[1] == "START" and f[0] not in ended and top - f[3] < 86400 and dict(zip([x[0] for x in plan], runs)).get(f[0]) not in (None, dict(zip([x[0] for x in plan], runs)).get(found[-1][0])) and self.programs.older(f[3], top):
                    found.append(f)
                ended.add(f[0])
        self.before, open_at = [], {}
        for name, kind, rest, at in reversed(everything):
            if kind == "START":
                open_at[name] = at
            elif name in open_at and re.search(r"rc=0\s*$", rest):
                begun = open_at.pop(name)
                if size_at(begun) == size_at():
                    self.before.append((name, at - begun))
        found.reverse()
        # Other work, from just before the plan's first step that ran, isn't part of this run.
        at_ = next((i for i, f in enumerate(found) if f[1] == "START" and any(f[0] == name for name, _ in plan)), 0)
        if at_ and all(any(y[:2] == (f[0], "END") for y in found[:at_]) for f in found[:at_] if f[1] == "START"):
            found = found[at_:]
        whole = found
        section = {name: n for (name, _), n in zip(plan, runs)}
        for i in range(len(found) - 1, 0, -1):
            quiet = 3600 if found[i - 1][1] == "END" else 86400   # one that never ended was cut off, or can take long
            # A break inside one run: the plan names the run, or the plan was there before both of them, or the later one waited for its time.
            one, two = (section.get(f[0]) for f in (found[i - 1], found[i]))
            before = max((f[3] for f in found[:i] if f[:2] == (found[i - 1][0], "START")), default=0)
            together = one is not None and one == two and (one or mtime(self.plan) <= before or found[i][0] in begins)
            if len(titles) > 1 and two is not None:   # the run goes on, also after other ones that came between its steps
                together = together or any(section.get(f[0]) == two for f in found[:i])
            # It's no break while a longer step goes on.
            together = together or any(f[1] == "START" and not any(x[0] == f[0] for x in found[k + 1:i]) and
                                       (next((x[1] for x in found[i:] if x[0] == f[0]), "") == "END" or self.programs and not any(x[0] == f[0] for x in found[i:]) and self.programs.older(f[3], found[i][3]))
                                       for k, f in enumerate(found[:i]))
            if found[i][1] == "START" and found[i][3] - found[i - 1][3] > quiet and not together:
                found = found[i:]
                break
        # Each start is the next step of that name in the plan. One that isn't planned, or not so often, comes after the
        # step before it. The steps come one after the other, so a start also ends a step that didn't write its end, unless
        # the script runs two at a time: then it started both within a minute, or the step's end comes later.
        steps = [{"name": name, "label": label, "state": "todo", **({"said": round(float(m[1] or 0) * 3600) + int(m[2] or 0) * 60} if m and fits else {}), "run": n} for (name, label), m, n in zip(plan, said, runs)]
        labels, place, going = dict(plan), -1, []
        times = {x["name"]: x["said"] for x in steps if "said" in x}   # a step that runs out of the plan's order keeps its time
        for k, (name, kind, rest, at) in enumerate(found):
            if kind == "START":
                for x in going[:]:
                    beside = any(f[:2] == (x["name"], "END") for f in found[k:]) or name != x["name"] and (
                        at - x["start"] <= 60 or any(y is not x and y.get("start") and abs(y["start"] - x["start"]) <= 60 and (y["end"] or at) > x["start"] for y in steps))
                    beside = beside or name != x["name"] and self.programs and self.programs.older(x["start"], at)
                    again = next((f[1] for f in found[k:] if f[0] == x["name"]), "END") == "START"   # it began again without an end
                    if again or not beside:
                        x.update(state="stopped", end=at, note="never wrote its end")
                        going.remove(x)
                i = next((i for i in range(place + 1, len(steps)) if steps[i]["name"] == name and steps[i]["state"] == "todo"), None)
                if k == 0 and len(found) < len(whole):   # work before this isn't shown, but it was the plan's earlier steps of that name
                    there, again = [i for i, x in enumerate(steps) if x["name"] == name], sum(f[:2] == (name, "START") for f in whole[:-len(found)])
                    i = there[min(again, len(there) - 1)] if there else None
                if i is None:   # the runs can take turns
                    i = next((i for i, x in enumerate(steps) if x["name"] == name and x["state"] == "todo"), None)
                if i is None:
                    i = place + 1
                    if name in section and place >= 0 and steps[place]["run"] != section[name]:   # back in its own run, after its last try
                        i = max([k for k, x in enumerate(steps) if x["name"] == name], default=place) + 1
                    steps.insert(i, {"name": name, "label": labels.get(name, name), "again": True, "run": section.get(name, steps[place]["run"] if place >= 0 else 0), **({"said": times[name]} if name in times else {})})
                place = i
                steps[i].update(state="now", start=at, end=None)
                going.append(steps[i])
            elif now := next((x for x in going if x["name"] == name), None):
                # The exit code only says whether the step ran to its end, not whether its tests passed.
                state = "stopped" if "stopped" in rest else "done" if re.search(r"rc=0\s*$", rest) else "failed"
                now.update(state=state, end=at, note={"stopped": "stopped before its end", "failed": "stopped with an error"}.get(state, ""))
                going.remove(now)
                if going:   # a short check beside a longer step: go on from there
                    place = steps.index(going[-1])
            last = now if kind == "END" and now else steps[place]
        # What failed in the last day and wasn't done again, in whatever run: under the same name, with a number after it, or with the same text.
        tries = {}
        for name, kind, rest, at in reversed(everything):
            if kind == "END" and "stopped" not in rest:
                tries[name] = (at, bool(re.search(r"rc=0\s*$", rest)))
        same = lambda a, b: a == b or re.fullmatch(re.escape(a) + r"-\d+", b) or labels.get(a, a) == labels.get(b, b)
        self.broke = [{"name": labels.get(name, name), "at": at, "note": f"Stopped with an error at {day_clock(at)}."} for name, (at, good) in tries.items()
                      if not good and time.time() - at < 86400 and not any(x[0] > at and same(name, other) for other, x in tries.items())]
        # The present run is the one whose step runs now, or else ended last. What a later run has done already stays done. What was
        # stopped there comes again, because the plan still has it.
        current = going[-1]["run"] if going else last["run"] if found else 0
        # One that came before the plan's first step has run too, unless this is the same plan once more.
        ran = {f[0] for f in everything if f[1] == "END" and "stopped" not in f[2]} if len(whole) == len(found) and sum(f[:2] == (first, "START") for f in everything) == 1 else set()
        steps = [x for x in steps if not (x["run"] > current and x["state"] == "todo" and x["name"] in ran)]
        if found and any(x["run"] > current and x.get("start") for x in steps):
            done = {x["name"] for x in steps if x["run"] > current and x["state"] in ("done", "failed", "now")}
            steps = [x for x in steps if x["run"] <= current or x["state"] == "now" or not x.get("again") and x["name"] not in done]
            for x in steps:
                if x["run"] > current and x["state"] != "now":
                    x.update(state="todo")
                    for key in ("start", "end", "note"):
                        x.pop(key, None)
            place = steps.index(last) if last in steps else len(steps)
        place = min([place] + [steps.index(x) for x in going])
        # What the plan has before the last step that began, and didn't run, was left out or is from an earlier run.
        steps = [x for i, x in enumerate(steps) if x["state"] != "todo" or i > place]
        # Unrelated work that the plan calls a new run has a list of its own, as soon as its first step begins.
        later = [x for x in steps if x["run"] > current and x["state"] != "now"]
        # Runs can take turns. One above the present one that nothing of has ever run is still to come, as long as the plan has it.
        ever = {f[0] for f in everything if f[1] == "START"}
        earlier = [x for n in range(1, current) if titles[n] and (mine := [{"name": name, "label": label, "state": "todo", "run": n, **({"said": times[name]} if name in times else {})}
                                                                          for (name, label), k in zip(plan, runs) if k == n]) and not any(x["name"] in ever for x in mine) for x in mine] if current else []
        # And one that another run interrupted goes on with what comes after its last step that ran.
        for n in range(current):
            mine = [(name, label) for (name, label), k in zip(plan, runs) if k == n]
            if ran := [i for i, (name, _) in enumerate(mine) if name in ever]:
                earlier += [{"name": name, "label": label, "state": "todo", "run": n, **({"said": times[name]} if name in times else {})} for name, label in mine[ran[-1] + 1:]]
            elif not titles[n]:
                earlier += [{"name": name, "label": label, "state": "todo", "run": n, **({"said": times[name]} if name in times else {})} for name, label in mine]
        later = earlier + later
        busy = {x["run"] for x in steps if x["state"] == "now"}
        steps = [x for x in steps if x["run"] == current or x["state"] == "now"]
        for x in steps + later:
            if x["label"] in groups:
                x["group"] = groups[x["label"]]
        self.began = min((x["start"] for x in steps if x.get("start")), default=None)
        for x in steps:
            x["apart"] = x.pop("run") != current   # of a run beside the present one
            x.pop("again", None)
        # One that was cut off and then began again, as when a rented computer is taken away, is still one step.
        for x, y in zip(steps[:], steps[1:]):
            if x["state"] == "stopped" and x["name"] == y["name"] and y.get("start"):
                y["tries"] = x.get("tries", 1) + 1
                if "said" in x:
                    y.setdefault("said", x["said"])
                steps.remove(x)
        for x in steps:
            if tries := x.pop("tries", 0):
                x["note"] = ". ".join(filter(None, [x.get("note"), f"Started {tries} times, because it was stopped before"]))
        # Earlier times say nothing when one name stands for different work, nor for a build, which takes from seconds to hours.
        reused = {name for name, label in plan if label != labels[name]}
        reused |= {x["name"] for x in steps + later if re.search(r"build|compil", x["name"] + " " + x["label"][len(x.get("group", "")):].lstrip(": ").split(" ")[0], re.I)}
        works, before, ends = any(y["state"] == "now" for y in steps), 0, 0
        for x in steps + later:
            planned = x.pop("said", None)
            if x["state"] == "now":
                ends = max(ends, x["start"] + (planned or 0))
            if x.get("start") and x["name"] in begins:   # it has waited for its time already
                before = max(before, coming(*begins[x["name"]], x["start"]))
            if x["state"] == "todo" and x["name"] in begins:
                x["from"] = coming(*begins[x["name"]], max(self.began or 0, time.time() - 12 * 3600) if works else None)
                # It's after the time that an earlier step waits for. One that had passed before this work began, and is long over
                # when its turn comes, is the next day's.
                if x["from"] < before or not works and x["from"] < mtime(self.plan) - 3600 or works and x["from"] < (self.began or 0) and (
                        ends - x["from"] > 12 * 3600 or x["from"] < min(self.began - 3600, mtime(self.plan))):
                    x["from"] = coming(*begins[x["name"]], before + 6 * 3600 - 60 if x["from"] < before else x["from"] + 6.5 * 3600)
                before = x["from"]
            if x["state"] == "todo":
                ends = max(ends, before) + (planned or 0)
            if x["state"] in ("todo", "now"):
                x["about"], x["why"] = ([planned] * 2, "As planned for this step") if planned else (None, "") if x["name"] in reused else self.usual(x["name"])
        # What comes after this run: the steps of the next ones, and lines such as  # after: Turns off
        self.after = []
        for n in sorted({x["run"] for x in later}):   # one line for a run that has a name, or else each of its steps
            run = [x for x in later if x["run"] == n]
            if titles[n] and n not in busy:
                known = all(x["about"] for x in run)
                run = [{"label": titles[n], "from": run[0].get("from"), "about": [sum(x["about"][i] for x in run) for i in (0, 1)] if known else None}]
            self.after += [{k: x[k] for k in ("label", "about", "from") if x.get(k)} for x in run]
        self.runs_after = [x for x in self.after if x["label"] in titles]
        self.waiting = [{"label": x["label"], **{k: x[k] for k in ("about", "from") if x.get(k)}} for x in steps if x["state"] == "todo"]
        self.after += [{"label": m.strip()} for m in re.findall(r"^#\s*after\s*:\s*(\S.*)$", read_text(self.plan), re.M | re.I)]
        return steps

    def usual(self, name):
        """How long a step should take, (shortest, longest), from the last times that it or steps like it ran to their end,
        and in words what that's based on. Steps are alike when only the number at the end of their names differs, or
        when they have the same first word, as in regr-one and regr-two."""
        same = [t for n, t in self.before if n == name][-3:]
        if same:
            return [min(same), max(same)], f"It took {minutes_text(min(same), max(same))} " + ("the last time" if len(same) == 1 else f"the last {len(same)} times")
        plain = re.sub(r"\d+$", "", name)
        like = [t for n, t in self.before if plain and n != plain != name and re.sub(r"\d+$", "", n) == plain][-6:]
        if not like:
            first = re.match(r"[^/-]+[/-]", name)
            like = [t for n, t in self.before if first and n.startswith(first[0])][-6:]
            if len(like) < 2:   # one other step says too little
                return None, ""
        return [min(like), max(like)], f"{plural(len(like), 'similar step')} took {minutes_text(min(like), max(like))}"

    def only_this_run(self, r, begun):
        """Leave out results and failures from before this run, and add how its steps ended."""
        since = begun[0]["start"]
        ended = [{"at": x["end"], "text": f"{x['label']}: " + (x["note"] or "ran to its end")} for x in begun if x["end"]]
        ours = [e for e in r.get("recent", []) if e["at"] >= since and not e["text"].startswith("Build ")]
        for x, e in zip([x for x in begun if x["end"]], ended):   # a step and its log are one result
            logs = [o for o in ours if o.get("result") and x["start"] <= o["at"] <= x["end"] + 5]
            if len(logs) == 1:   # with more, each keeps its own line
                e["text"] = f"{x['label']}: {logs[0]['result']}"
                ours = [o for o in ours if o not in logs]
        r["recent"] = sorted(ours + ended, key=lambda e: e["at"], reverse=True)[:8]
        r["failures"] = [f for f in r.get("run_failures", r.get("failures", [])) if f.get("at", 0) >= since]
        self.add_run(r, since)

    def add_run(self, r, since):
        """What build-test-send.ps1 said: each patch's checks once they are sent, and how far the repeats of unsteady tests are."""
        path = max((f for g in self.runs for f in glob(g)), key=mtime, default=None)
        if not path or mtime(path) < since:
            return
        results, checks, turn = [], {}, None
        for line in read_text(path).splitlines():
            if m := CHECK.match(line):
                checks[m[1]] = (m[2], m[3])
            elif m := re.match(r"(\d+) runs each way, \d+ min; still open: (\d+)", line):
                turn = m
            elif m := re.match(r"results/\w+/([\w-]+)/(\d{8}T\d{6})Z", line):
                at = datetime.strptime(m[2], "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc).timestamp()
                results.append({"name": m[1], "at": at, "checks": checks, "held": None})
                checks, turn = {}, None
            elif m := re.match(r"=== \w+/([\w-]+): (.+)", line):
                results.append({"name": m[1], "at": mtime(path), "checks": {}, "held": m[2][:200]})
                checks, turn = {}, None
        results = [x for x in results if x["at"] >= since]
        r["recent"] = sorted(r["recent"] + [{"at": x["at"], "text": verdict(x)} for x in results], key=lambda e: e["at"], reverse=True)[:8]
        r["failures"] += look_at(results)
        if turn:
            r["turn"] = f"Repeating unsteady tests: {turn[1]} runs each way so far, " + (
                f"{plural(int(turn[2]), 'result')} still unclear" if turn[2] != "0" else "finishing up")

    def upcoming(self, since=None):
        """What the plan still has, for a card that doesn't list its steps. The older a plan is, the less it says about today.
        since: when the work on the card began, if it goes on."""
        age = (since or time.time()) - mtime(self.plan)
        over = [x for x in self.after if set(x) == {"label"} and passed(x["label"], mtime(self.plan))]   # the nightly run has begun, or wasn't to come
        return self.waiting + [x for x in self.after if x not in over] if age < 86400 else self.waiting + self.runs_after if age < 4 * 86400 else []

    def until(self):
        """When the script stops, however much is left, if its plan says so:  # until 2026-03-10T17:30:00"""
        at = max((moment(t) for t in re.findall(r"^#\s*until\s+(\S+)", read_text(self.plan), re.M)), default=0)
        return at if at > time.time() else None

    def queued(self, steps):
        """The speed checks that still wait, and whether their script goes on. It adds each one to the plan only as it starts, but its own
        log names all of them first, in order:  "42 patches", then  <patch> <suites> ~<minutes> min.  "=== <patch> <time>" is a start,
        "=== <patch> left out: no time ..." one that no longer fits, and "=== end" the end of the queue."""
        text = (read_text(self.queue) if self.queue else "").replace("\r", "")
        begun = re.findall(r"^=== (\S+) (\d{4}-\S+)$", text, re.M)
        last = begun and next((x for x in steps if x["name"] == "perf-" + begun[-1][0] and abs((x.get("start") or 0) - moment(begun[-1][1])) < 300), None)
        block = re.search(r"^\d+ patches\n((?:(?!===).*\n)*)", text, re.M)
        if not last or not block:
            return [], False   # it hasn't begun, or this is another run's
        out = set(re.findall(r"^=== (\S+) left out", text, re.M))
        known = {x["name"] for x in steps if x["state"] == "todo"} | {"perf-" + name for name, _ in begun}
        return [{"name": "perf-" + name, "label": f"Speed check: {name}", "state": "todo", "about": [int(m) * 60] * 2 if m else None, "out": name in out}
                for name, m in re.findall(r"^([a-z][\w-]*) \d+(?: ~(\d+) min)?$", block[1], re.M) if "perf-" + name not in known], \
            last["state"] != "stopped" and not re.search(r"^=== end\b", text, re.M)

    def share_out(self, r, steps):
        """Put what fits before the script's end among the steps, and the others apart. Like the script, it goes on to a shorter one
        when one doesn't fit, and leaves 6% to spare."""
        (waiting, goes_on), until, later = self.queued(steps), self.until(), []
        at = max(time.time(), (r["part"] or {}).get("eta") or 0) + sum(x["about"][1] for x in steps if x["state"] == "todo" and x["about"])
        for x in waiting:
            if goes_on and not x.pop("out") and (not until or x["about"] and at + 1.06 * x["about"][1] <= until):
                at += (x["about"] or [0, 0])[1]
                steps.append(x)
            else:
                later.append({"label": x["label"], "about": x["about"]})
        if later:
            r["later"] = later
        r["progress"]["total"] = len(steps)

    def rest(self, r, steps, now):
        """What comes after the running step: how long that takes, and what isn't known. The server adds it to that step's own
        time, to say when all the work ends."""
        left = [x for x in steps if x["state"] == "todo"]
        about = [x["about"] for x in left if x["about"]]
        long = [(x.pop("apart", False), [x["start"] + x["about"][1], 0, 0]) for x in steps if x["state"] == "now" and x is not now and x.get("about")]   # one beside it can take longer
        r["rest"] = {"low": sum(x[0] for x in about), "high": sum(x[1] for x in about), "steps": len(left), "unknown": len(left) - len(about),
                     "running": bool(now), "until": self.until(),
                     "legs": [x for apart, x in long if not apart] + [[x.get("from") or 0, *(x["about"] or [0, 0])] for x in left] +   # one after the other, each not before its time
                             [x for apart, x in long if apart]}   # the steps that wait don't wait for another run's
        for x in steps:
            x.pop("apart", None)

    def add(self, r):
        """Put the steps on the card, and a bar for them unless a build has its own."""
        steps = self.read()
        begun = [x for x in steps if x.get("start")]
        if not begun:
            return r
        self.going = [x["start"] for x in begun if x["state"] == "now"] or ([begun[-1]["start"]] if time.time() - (begun[-1]["end"] or 0) < 300 else [])
        now = max((x for x in reversed(begun) if x["state"] == "now"), key=lambda x: not x.get("apart"), default=None)   # the present run's
        left = [x for x in steps if x["state"] == "todo"] or self.queued(steps)[1] or any(x.get("about") for x in self.after)
        last = max(x["end"] or x["start"] for x in begun)
        # A job's own log can't tell that the job was stopped, but the script said so, or went on with its next step.
        # A build that answers for itself is going on, and a whole full build isn't a script's step.
        grew = r.get("touched") or r.get("active") or 0
        ours = any(x["start"] - 120 <= (r.get("since") or x["start"]) <= x["end"] and x["start"] <= grew <= x["end"] + 60 for x in begun if x["end"])
        if r["state"] == "working" and not r.get("proven") and (r.get("job") or not r.get("whole_run") or r.get("main") is False and now) and (grew < now["start"] if now else ours):
            r = {k: v for k, v in r.items() if k not in WORKING} | {"state": "idle", "note": "", "ended": None}
        final = max(begun, key=lambda x: x["end"] or x["start"])
        if not now and not (left and time.time() - last < 300 and last >= started_up() and final["state"] != "stopped"):   # finished, or it stopped between two steps
            if (r["state"] == "idle" or r["state"] == "failed" and (final["state"] == "done" or final["start"] > (r.get("ended") or r.get("active") or last))) and last > (r.get("ended") or 0) - 10:   # a job can still write a line as its script notes the end
                end = max(begun, key=lambda x: x["end"] or 0)
                self.only_this_run(r, begun)
                r.update(state="idle", headline="Nothing running", ended=last,
                         note=f"Last job: {end['label']}. " + (f"It {end['note']}." if end["note"] else "It ran to its end."))
                for key in ("turn", "steps", "since"):   # those of the work before it
                    r.pop(key, None)
                r["ran"], r["after"] = [self.began, last], self.upcoming()
            return r
        # Something that a step started, and that still runs, proves it.
        proven = now and self.programs and self.programs.any(since=now["start"], by=(r["whole_run"] - 300) if (r.get("whole_run") or 0) > now["start"] else None, others=True) and self.programs.mine(began=now["start"], others=True) is not False
        if now and time.time() - now["start"] > max(86400, 1.5 * (now["about"] or [0, 0])[1]) and not proven:
            if r["state"] == "idle" and now["start"] > (r.get("ended") or 0):
                now.update(state="stopped", end=max(mtime(self.log), now["start"]), note="was cut off")
                self.only_this_run(r, begun)
                r.update(headline="Nothing running", ended=now["end"], note=f"Last job: {now['label']}. It {now['note']}.", ran=[self.began, now["end"]], after=self.upcoming())
                r.pop("steps", None)
            return r   # it stopped long ago
        if now and (r.get("whole_run") or 0) > now["start"] and not (proven and r["state"] != "working"):
            if proven:   # it still goes on beside that
                r["also"] = [x["label"] for x in begun if x["state"] == "now"]
            return r   # a full build began after it, so it had ended without saying so
        if now and now["start"] < started_up():
            if r["state"] == "idle" and now["start"] > (r.get("ended") or 0):   # the computer was turned off in the middle of it
                now.update(state="stopped", end=max(mtime(self.log), now["start"]), note="was cut off when the computer restarted or was turned off")
                self.only_this_run(r, begun)
                r.update(headline="Nothing running", ended=now["end"], note=f"Last job: {now['label']}. It {now['note']}.")
                r.pop("steps", None)
            return r
        if r["state"] == "working" and r.get("whole_run") and not r.get("job"):
            if now and (proven or time.time() - now["start"] < (1.5 * now["about"][1] if now["about"] else 3600)):
                r["also"] = [x["label"] for x in begun if x["state"] == "now"]
            return r   # a step by hand beside a full build doesn't take its place
        if r["state"] == "working" and r.get("steps") and (r.get("since") or 0) >= begun[0]["start"] - 300:
            return r   # the run's own log says more, such as each batch of tests
        # Work of another kind that somebody started stays on the card when the step is long over and nothing of it runs.
        if r["state"] == "working" and now and not proven and time.time() - now["start"] > (1.5 * now["about"][1] if now["about"] else 3600) and self.others_do(r, now["start"]):
            return r
        return self.present(r, steps, begun, now)

    def others_do(self, r, began):
        """Is the work that has a log or a count of its own somebody else's than this step's, or can't it be told whose, because both do such work?"""
        return bool(self.programs) and self.programs.mine(BUILD if r.get("progress", {}).get("unit") == "build steps" else r.get("proof") or "", began=began, only=True) is False

    def present(self, r, steps, begun, now):
        """The card of a script's work that goes on."""
        # Another log's own bar and note are the step's, unless that log is from before the step. A build is always going on.
        inner = r if r["state"] == "working" else {}
        begin = now["start"] if now else 0
        if not inner.get("proven") and inner.get("progress", {}).get("unit") != "build steps" and ((inner.get("since") or begin) < begin - 120 or (inner.get("touched") or begin) < begin):
            inner = {}
        # A build or test that an earlier step started, and that goes on beside this one, isn't this one's. A speed check never builds.
        if inner.get("progress", {}).get("unit") == "build steps" and now and re.search(r"\bspeed check", now["label"], re.I) or (inner.get("since") or begin) < begin - 60 and any(x["state"] == "now" and x is not now and x["start"] <= inner["since"] + 60 for x in begun):
            inner = {}
        if inner and not self.by_record and self.others_do(inner, begin or self.began):
            inner = {}
        r["part"] = None
        if inner.get("progress", {}).get("unit", "steps") != "steps":
            r["part"] = {**inner["progress"], **{k: inner[k] for k in ("eta", "eta_from", "eta_note") if inner.get(k) and not inner.get("eta_kind")}}
        detail = inner.get("note", "")
        if r["part"] and r["part"]["unit"] == "build steps":
            detail = inner["headline"]
        self.only_this_run(r, begun)
        r["steps"], r["log"] = steps, os.path.basename(self.log)
        r["ran"], r["after"] = [self.began, None], self.after
        r["since"] = now["start"] if now else None   # the headline names the step
        r["active"] = max([inner.get("active") or 0, mtime(self.log)] + [mtime(f) for w in self.watch + self.runs for f in glob(w)])
        for key in ("eta", "eta_from", "eta_note", "ended", "whole_run", "main", "job"):   # the card is the step's now
            r.pop(key, None)
        detail = r.pop("turn", None) or detail
        r.update(state="working", headline=now["label"] if now else "Between steps", note=detail,
                 progress={"done": sum(x["state"] not in ("todo", "now") for x in steps), "total": len(steps), "unit": "steps"})
        if part := now and self.within(now):
            r["part"] = part
            if part["done"] >= 3:
                r["part"].update(eta=time.time() + (time.time() - now["start"]) / part["done"] * (part["total"] - part["done"]),
                                 eta_note="This step only, from its speed so far")
        if now and now["about"] and not (r["part"] or {}).get("eta"):   # "guess": a time from the bar's own speed is better, once there is one
            soonest, latest = (now["start"] + x for x in now["about"])
            r["part"] = {**(r["part"] or {}), "eta": latest, "eta_from": soonest if soonest > time.time() and latest - soonest > 300 else None,
                         "eta_note": f"This step only. {now['why']}", "guess": True}
        self.share_out(r, steps)
        self.rest(r, steps, now)
        for x in steps:
            x.pop("why", None)
        return r


class Records(Chain):
    """Work that steps.py does, or that a script notes with it. Its record says what ran, what runs and what comes, and the process that
    does the work proves that it goes on, so nothing here has to be worked out from names, gaps or the order of a log."""

    by_record = True

    def __init__(self, work, cfg):
        super().__init__(cfg)
        self.work, self.queue, self.r, self.after, self.seen, self.dropped = work, "", None, [], {}, {}

    def owners(self):
        """The processes that do the work of the runs that go on."""
        return {x["owner"]["pid"] for x in worker.records(self.work)[0] if x["begun"] and not x["ended"] and worker.lives(x.get("owner"))}

    def until(self):
        at = self.r.get("until") or 0
        return at if at > time.time() else None

    def within(self, step):
        return None

    @staticmethod
    def line(run):
        """One line under "Up next" for a run that waits."""
        left = [x for x in run["steps"] if x["state"] == "todo"]
        return {"label": run["name"] + (f" (only here: {run['only_here']})" if run.get("only_here") else ""), "about": [sum(x.get("minutes") or 0 for x in left) * 60] * 2,
                **({"from": left[0]["from"]} if left and left[0].get("from") else {})}

    def next_up(self, run, waiting):
        """The runs that wait, and what the present one says about afterwards. That can be one of them by name."""
        names = {x["name"].lower() for x in waiting} | {name for name, at in self.dropped.items() if at > ((run or {}).get("begun") or 0)}
        return [self.line(x) for x in waiting] + [{"label": x} for x in (run or {}).get("then", []) if x.lower() not in names and not (run["ended"] and passed(x, run["ended"]))]

    @staticmethod
    def rest_of(run):
        """What a run that goes on still has, for a card that is of other work."""
        return [{"label": x["label"], **({"about": [x["minutes"] * 60] * 2} if x.get("minutes") else {}), **({"from": x["from"]} if x.get("from") else {})}
                for x in Records.fits(run, [x for x in run["steps"] if x["state"] == "todo"], Records.free(run))[0]] + [{"label": x} for x in run["then"]]

    @staticmethod
    def free(run):
        """When the steps that run now should be over."""
        return max([time.time()] + [x["start"] + (x.get("minutes") or 0) * 60 for x in run["steps"] if x["state"] == "now" and x.get("start")])

    @staticmethod
    def joined(*lists):
        """Each line once."""
        out = {}
        for x in [x for y in lists for x in y or []]:
            key = re.sub(r" \(only here.*", "", x["label"]).lower()
            if key not in out or len(x) > len(out[key]):   # the one that says more, such as how long it takes
                out[key] = x
        timed = {re.sub(r" at \d{1,2}(:\d\d)? ?[ap]m\b.*", "", key) for key in out if re.search(r" at \d{1,2}(:\d\d)? ?[ap]m\b", key)}
        twice = [key for key, x in out.items() if len(x) == 1 and (base := re.sub(r" at \d{1,2}(:\d\d)? ?[ap]m\b.*", "", key)) != key and len(out.get(base, {})) > 1]
        return [x for key, x in out.items() if (key not in timed or len(x) > 1) and key not in twice]   # "Nightly run" and "Nightly run at 6:00 PM" are one

    @staticmethod
    def again(x, y, bad):
        """Was this run done again by that one? Not if that one was stopped, or doesn't have what failed."""
        if y["name"] != x["name"] or y["begun"] <= x["begun"] or y.get("result") == "it was stopped":
            return False
        ran = [z for z in y["steps"] if z["state"] not in ("todo", "left out")]
        halted = y["ended"] and ran and ran[-1]["state"] == "stopped"
        return not halted and {z["label"] for z in bad} <= {z["label"] for z in y["steps"] if z["state"] != "left out"}

    @staticmethod
    def troubles(runs, going=(), but=None):
        """The runs of the last day that failed or were cut off, and weren't done again. Other work that goes on or ended later mustn't hide them."""
        out = []
        for x in runs:
            at, bad = Records.ended(x), [y for y in x["steps"] if y["state"] == "failed"]
            goes_on = x in going
            if x is but or time.time() - at > 86400 or (x["ended"] or goes_on) and not bad or any(Records.again(x, y, bad) for y in runs):
                continue
            cut = None if x["ended"] or goes_on else f"Was cut off at {day_clock(at)}."
            at = at if cut else max(y.get("end") or at for y in bad)   # the steps after it can have gone on for hours
            out.append({"name": x["name"], "at": at, "note": cut or f"Stopped with an error at {day_clock(at)}: {', '.join(y['label'] for y in bad)}." + (" Its other steps go on." if goes_on else "")})
        return out

    @staticmethod
    def fits(run, steps, at):
        """What steps.py still does before the run's set end, and what it leaves out."""
        out, late = [], []
        for x in steps:
            ends = max(at, x.get("from") or 0) + (x.get("minutes") or (x.get("about") or [0, 0])[1] / 60) * 60
            if run.get("until") and ends > run["until"]:
                late.append(x)
            else:
                out.append(x)
                at = ends
        return out, late

    @staticmethod
    def ended(x):
        return x["ended"] or max([x["begun"], x.get("touched") or 0] + [y.get("end") or y.get("start") or 0 for y in x["steps"]])

    def last(self, over):
        """The last run that wasn't a step by hand, if that was today."""
        run = max((x for x in over if not x.get("by_hand")), key=self.ended, default=None)
        return run if run and time.time() - self.ended(run) < 86400 else None

    @staticmethod
    def shown(x):
        out = {k: x[k] for k in ("name", "label", "start", "end", "from") if x.get(k)}
        note = {"failed": "stopped with an error", "stopped": "stopped before its end"}.get(x["state"], "") + (f": {x['why']}" if x.get("why") and x["state"] == "failed" else "")
        return {**out, "state": x["state"], "end": x.get("end"), "note": note, "about": [(x.get("minutes") or 0) * 60] * 2 if x.get("minutes") else None, "why": "As planned for this step"}

    def add(self, r):
        if not worker:
            return r
        now = time.time()
        runs, broken = worker.records(self.work)
        if broken:
            r.setdefault("warnings", []).append(f"{plural(len(broken), 'record')} of its work can't be read, so something may be missing here.")
        going = [x for x in runs if x["begun"] and not x["ended"] and worker.lives(x.get("owner"))]
        self.seen = {k: v for k, v in self.seen.items() if now - v < 2 * 86400} | {x["id"]: now for x in going}
        self.dropped = {x["name"].lower(): x["ended"] for x in runs if x.get("result") == "it was taken away"}
        waiting = [x for x in runs if not x["begun"] and not x["ended"] and now - (x["made"] or 0) < 14 * 86400]
        # A script's record is written only as a step starts or ends, so for one that was killed it counts when it was last seen.
        over = [{**x, "touched": max(x.get("touched") or 0, self.seen.get(x["id"], 0))} for x in runs if x["begun"] and x not in going]
        on_card = None
        if going:
            r = self.beside(r, going, waiting, over)
            on_card = self.r if r.get("recorded") else None
        elif over and self.finished(r, over, waiting):
            on_card = self.r
        else:
            r["after"] = self.joined(self.next_up(self.last(over), waiting), r.get("after"))
        # Whatever else is on the card: work that failed today, and wasn't done again, is still to look at.
        if bad := self.troubles(over + going, going, on_card):
            r["failures"] = (r.get("failures") or []) + bad
        return r

    def beside(self, r, going, waiting, over, more=()):
        """The card while at least one of the runs goes on."""
        now = time.time()
        # One that works goes before one that waits for its time, and a script's run before a step by hand.
        works = lambda x: [y["label"] for y in x["steps"] if y["state"] == "now"]
        self.r = run = max(going, key=lambda x: (bool(works(x)), not x.get("by_hand"), x["begun"]))
        rest, going = [], [*going, *more]
        for x in [x for x in going if x is not run]:
            for y in self.rest_of(x):   # two runs can have a step of the same name
                same = any(z["label"].lower() == y["label"].lower() for z in rest + [{"label": w["name"]} for w in waiting])
                rest.append({**y, "label": f"{x['name']}: {y['label']}"} if same and y["label"] not in x["then"] else y)
        says = run if not run.get("by_hand") else self.last(over)   # a step by hand doesn't change what comes next
        others = [y for x in going if x is not run for y in works(x)]
        # Is the work that has a log or a count of its own what this run does, or something else beside it?
        apart = r["state"] == "working" and not any(y.get("name") for y in r.get("steps") or []) and not (r.get("whole_run") and not r.get("job"))
        own, whose, kind = None, True, BUILD if r.get("progress", {}).get("unit") == "build steps" else r.get("proof") or ""
        if apart and self.programs and run.get("by_hand") and (does := [x for x in going if works(x) and self.programs.mine(kind, owner=x["owner"]["pid"])]) and run not in does:
            return self.beside(r, [x for x in going if x in does], waiting, over, [x for x in going if x not in does])   # the card is of the one whose log or count this is
        if apart and self.programs:
            own = self.programs.mine(kind, owner=run["owner"]["pid"])
            if own is None and run.get("by_hand"):   # what started it can't be told, so it's the step's if it began with it
                at = max([y["start"] for y in run["steps"] if y["state"] == "now"], default=0)
                own = any(self.programs.fits(name, start, kind, at + 60 - 300, at, False) for name, start, _ in (self.programs.now or {}).values())
            whose = self.programs.mine(kind, owner=run["owner"]["pid"], only=True) is not False   # with two at once, its bar could be either's
        if r["state"] == "working" and (r.get("whole_run") and not r.get("job") or run.get("by_hand") and not own or not works(run)):
            # None of these takes the place of a whole full build, or of other work.
            r["after"] = self.joined(self.rest_of(run)[:-len(run["then"]) or None], rest, self.next_up(says, waiting), r.get("after"))
            if mine := list(dict.fromkeys(works(run) + others + r.get("also", []))):
                r["also"] = mine
            return r
        beside = [y for y in r.get("steps") or [] if y.get("name")] if r["state"] == "working" else []   # an older script's steps
        self.after = self.joined(rest, [{k: y[k] for k in ("label", "about", "from") if y.get(k)} for y in beside if y["state"] == "todo"], self.next_up(says, waiting), r.get("after"))
        steps = [self.shown(x) for x in run["steps"] if x["state"] != "left out"]
        begun = [x for x in steps if x.get("start")]
        step = next((x for x in reversed(begun) if x["state"] == "now"), None)
        self.began = run["begun"]
        if not begun:   # it waits for the time of its first step
            begun = [{"start": run["begun"], "end": None, "state": "todo", "label": ""}]
        others += [x["label"] for x in beside if x["state"] == "now" and x["label"] not in {y["label"] for y in steps}]
        # steps.py leaves out what wouldn't be done by the set end, so that isn't to come either.
        _, late = self.fits(run, [x for x in steps if x["state"] == "todo"], self.free(run))
        steps = [x for x in steps if x not in late]
        late = [{"label": x["label"], "about": x["about"]} for x in late]
        inner = {**r} if r["state"] == "working" and step and whose else {**{k: v for k, v in r.items() if k not in WORKING}, "state": "idle"}
        r = self.present(inner, steps, begun, step)
        if not step:
            r.update(headline="Waits for the time of its next step" if (next((x for x in steps if x["state"] == "todo"), {}).get("from") or 0) > now else "Between steps")
        r["rest"]["exact"] = True   # every step is known, so the work ends with the last one and not at the set end
        if out := [{"label": x["label"], "about": [x["minutes"] * 60] * 2 if x.get("minutes") else None} for x in run["steps"] if x["state"] == "left out"] + late:
            r["later"], r["left_out"] = out, True   # nothing keeps them for another day
        r.update(active=now, recorded=run["id"], log=run["id"])
        if others:
            r["also"] = others
        if step and (step.get("about") or [0, 0])[1] * 3 + 3600 < now - step["start"]:
            r.setdefault("warnings", []).append("This step has taken more than three times as long as planned. It may be stuck.")
        return r

    def finished(self, r, over, waiting):
        """The run that ended last, unless other work began or ended after it."""
        run = self.r = max(over, key=self.ended)
        at, now = self.ended(run), time.time()
        if now - at > 30 * 86400 or r["state"] == "working" or (r.get("ended") or 0) > at + 60:
            return False
        steps = [self.shown(x) for x in run["steps"]]
        begun, cut = [x for x in steps if x.get("start")], not run["ended"]
        for x in begun:
            if x["state"] == "now":
                x.update(state="stopped", end=at, note="was cut off")
        if begun:
            self.only_this_run(r, begun)
        bad = [x["label"] for x in steps if x["state"] == "failed"]
        left = sum(x["state"] in ("left out", "todo") for x in steps)
        early = left and run.get("result") == "the script ended before it"   # on purpose or not: only the script knows
        lost = [x["label"] for x in begun[:-1] if x["state"] == "stopped"]   # nobody noted how it ended
        say = "It was cut off." if cut else f"Stopped with an error: {bad[0]}." if len(bad) == 1 else f"{len(bad)} steps stopped with an error: {', '.join(bad)}." if bad else \
            "It was stopped before its end." if run.get("result") not in (None, "", "the script ended before it") or begun and begun[-1]["state"] == "stopped" else \
            f"It ended, but this was stopped or never noted its end: {', '.join(lost)}." if lost else "It ended." if early else "It ran to its end."
        planned = r.get("after")
        for key in WORKING:
            r.pop(key, None)
        r.update(state="idle", headline="Nothing running", ended=at, note=f"Last job: {run['name']}. {say}" + (f" {plural(left, 'step')} didn't begin." if left else ""),
                 ran=[run["begun"], at], after=self.joined(self.next_up(self.last(over), waiting), planned))
        return True


# ---------------------------------------------------------------- the all-patches build and its test batches

CHECKS = {"works": "its own tests", "memory": "memory safety", "regressions": "Chromium's tests", "review": "security review",
          "performance": "speed"}
CHECK = re.compile(r"(works|memory|regressions|review|performance)\s+(True|False)?\s*(.*)")


def verdict(p):
    """One line about a patch's checks. It never says more than what ran: many nights run only a patch's own tests."""
    ran = {k: ok for k, (ok, _) in p["checks"].items() if k != "review"}
    if p["held"]:
        what = "not published"
    elif not ran:
        what = "no results in the log"
    elif "False" in [ok for ok, _ in p["checks"].values()]:
        what = "tested, with failures"
    elif None in ran.values():
        what = "some checks couldn't run"
    elif {"works", "memory", "regressions"} <= ran.keys():
        what = "passed every check"
    else:
        what = "passed " + " and ".join(CHECKS[k] for k in ran)
    return f"{p['name']}: {what}"


def look_at(published):
    """The patches that need a look, and why."""
    out = []
    for p in published:
        if p["held"]:
            out.append({"name": p["name"], "note": p["held"]})
            continue
        bad = [CHECKS[k] for k, (ok, _) in p["checks"].items() if ok == "False"]
        missing = [CHECKS[k] for k, (ok, _) in p["checks"].items() if ok is None and k != "review"]
        note = ("Failed: " + ", ".join(bad) + ".") if bad else ""
        detail = p["checks"].get("works", ("", ""))[1]
        if bad and (m := re.match(r"(\d+)/(\d+) proposal tests", detail)):
            note += f" {m[1]} of {m[2]} proposal tests pass"
            extra = re.search(r"web_tests: \d+ tests? ran as expected, (\d+) didn't", detail)
            note += f"; {plural(int(extra[1]), 'extra test fails', 'extra tests fail')}." if extra else "."
        if missing:
            note += " Couldn't run: " + ", ".join(missing) + "."
        if note:
            out.append({"name": p["name"], "note": note.strip()})
    return out


def repeat_progress(text, at, until=None):
    """What repeat-flaky.ps1's output says, as a card's note, progress and expected end. at: when it last printed something.
    It looks at the results after 100, 300 and 1,000 runs, and stops when each one is settled."""
    found = list(re.finditer(r"^(\d+) unsteady results to check", text, re.M))
    if not found:
        return {}
    turns = [tuple(map(int, t)) for t in re.findall(r"^(\d+) runs each way, (\d+) min; still open: (\d+)", text[found[-1].end():], re.M)]
    count = int(found[-1][1])
    done, minutes, left = turns[-1] if turns else (0, 0, count)
    if not left:   # what's left is running the tests that only timed out one at a time, and writing the results
        return {"note": f"No more runs needed for the {plural(count, 'result')}, finishing up", "progress": {"done": done, "total": done, "unit": "runs each way"}}
    out = {"note": f"{left} of {plural(count, 'result')} still unclear" if turns else f"{plural(left, 'result')} to check",
           "progress": {"done": done, "total": 300 if done < 300 else 1000, "unit": "runs each way at most"}}
    before = turns[-5] if len(turns) > 4 else (0, 0, 0)   # the runs get quicker as results are settled, so go by the latest ones
    if turns and minutes > before[1] and done < 1000:
        pace, looks = (minutes - before[1]) * 60 / (done - before[0]), [n for n in (100, 300, 1000) if n > done]
        ends = [max(at + pace * (n - done), time.time() + 60) for n in (looks[0], 300 if done < 100 else looks[0])]
        note = f"After {looks[0]:,} runs" + (" if everything is clear by then, or after 300" if done < 100 else "") + ("" if done >= 300 else ". What isn't clear by then can go on to 1,000")
        if until and ends[1] > until:
            ends, note = [min(e, until) for e in ends], "Its time is up then"
        out.update(expect(*(e - time.time() for e in ends)), eta_note=note)
    return out


class Nightly:
    """What nightly.ps1 says each time it looks, every 30 minutes: whether tonight's run started, and when the next one does."""

    def __init__(self, log):
        self.log, self.folder, self.asleep, self.last, self.programs = log, os.path.dirname(log), 0, 0, None

    def read(self):
        now = time.time()
        if now - self.last > 300:   # this reporter just started, or the computer slept: give the schedule time to look
            self.asleep = now
        self.last = now
        lines = re.findall(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d) (.+)$", read_text(self.log), re.M)
        out = {"next": [], "warnings": [], "jobs": [], "ended": {}, "used": bool(lines)}
        if not lines:
            return out
        begin, run, repeat, said, name, seen = "18:00", None, None, "", "", 0
        for stamp, text in lines:
            if m := re.search(r"next start is at (\d\d:\d\d)", text):
                begin = m[1]
            if "status page's reporter" in text or text == "The nightly run is going.":   # said beside a run or its repeats
                continue
            said = text
            if re.match(r"(Starting the|Going on with)", text):
                run = seen = when(stamp)
                name = re.split(r"[\\/]", text.strip())[-1]
                if repeat:
                    repeat.update(end=run, result="It stopped before its end.")
                repeat = None
            elif text.startswith("Ended:") or "can't be reached" in text:
                run, out["ended"][name] = None, (when(stamp), text)
            elif text.startswith("Stopped for the day"):
                run = None
            elif text.startswith("Tonight's run:"):
                seen = when(stamp)
            elif m := re.match(r"Repeating the unsteady tests until (\d\d:\d\d) at most\. Its log: (.+)", text):
                repeat = {"title": "Repeating unsteady tests", "start": when(stamp), "end": None, "published": [], "until": m[1],
                          "log": re.split(r"[\\/]", m[2].strip())[-1]}
                out["jobs"].append(repeat)
            elif repeat and (m := re.match(r"The repeats (ended|were still going|stopped with an error)", text)):
                repeat.update(end=when(stamp), result={"ended": "It ran to its end.", "were still going": "It ran out of time and was stopped."}
                              .get(m[1], "It stopped with an error."))
                repeat = None
            elif repeat and not text.startswith("Paused"):   # the next look, with no end in between: the computer restarted
                repeat.update(end=max(repeat["start"], mtime(os.path.join(self.folder, repeat["log"]))), result="It stopped before its end.")
                repeat = None
        if run and self.programs and self.programs.any("run-full") is False and now - max(run, self.programs.last_seen("run-full")) > 300:
            run = None   # it was cut off, so what comes next and any warning count again
        for job in out["jobs"]:
            left = re.search(r"^Stopped at .*?: (\d+) not settled yet", read_text(os.path.join(self.folder, job["log"])), re.M)
            if job["end"] and left and "end." in job["result"]:
                job["result"] = f"Its time was up with {plural(int(left[1]), 'result')} not settled yet."
            if not job["end"]:
                path = os.path.join(self.folder, job["log"])
                job.update(touched=max(mtime(path), job["start"]), proof=REPEATS)
                hour, minute = map(int, job["until"].split(":"))
                until = datetime.fromtimestamp(job["start"]).replace(hour=hour, minute=minute, second=0, microsecond=0)
                until += timedelta(days=until.timestamp() <= job["start"])
                job.update(repeat_progress(read_text(path), mtime(path), until.timestamp()))
                job["note"] = (job["note"] + ", until " if job.get("note") else "Until ") + clock(until.timestamp()) + " at most"
        if run and run > started_up() and now - run < 36 * 3600:
            return out   # the run has a card of its own
        if said.startswith("Paused"):
            out["next"] = ["Nightly runs are paused"]
            return out
        looked = when(lines[-1][0])
        if not repeat and now - looked > 75 * 60 and now - self.asleep > 45 * 60:
            out["warnings"].append(f"The nightly schedule hasn't looked for work since {datetime.fromtimestamp(looked).strftime('%b %d').replace(' 0', ' ')}, {clock(looked)}. The next run may not start.")
        if said.startswith("Not started: "):
            out["warnings"].append("The nightly run didn't start: " + said[13:])
        elif "run: failed" in said or said.startswith("Ended: failed"):
            out["warnings"].append("The last nightly run failed.")
        hour, minute = map(int, begin.split(":"))
        at = datetime.fromtimestamp(now).replace(hour=hour, minute=minute, second=0, microsecond=0)
        night = at if at.timestamp() <= now else at - timedelta(days=1)   # the start that this moment belongs to
        failures = read_json(os.path.join(self.folder, "nightly.json")).get("failures") or 0
        if m := re.match(r"Stopped for the day; the run goes on at (\d\d):(\d\d)", said):
            on = datetime.fromtimestamp(now).replace(hour=int(m[1]), minute=int(m[2]), second=0, microsecond=0)
            out["next"] = ["The run goes on, " + ("within 30 minutes" if when(lines[-1][0]) < on.timestamp() <= now else f"at {clock(on.timestamp())}")]
        elif said.startswith("Ended: failed") and failures < 2 or "trying again later" in said:
            out["next"] = ["The nightly run once more, within 30 minutes"]
        elif said.startswith("Waiting: "):
            out["next"] = ["The nightly run, as soon as the present work ends"]
        elif seen < night.timestamp() and now - night.timestamp() < 10 * 3600:   # nightly.ps1's window for a start that was missed
            out["next"] = ["The nightly run, within 30 minutes"]
        else:
            if at.timestamp() <= now:
                at += timedelta(days=1)
            full = read_json(os.path.join(self.folder, "last-runs.json")).get("full")
            weekly, full = False, moment(full.get("started")) if isinstance(full, dict) else 0
            if full:   # as nightly.ps1 counts: nights begin at the start time
                night = lambda t: (t - timedelta(hours=hour, minutes=minute)).date()
                weekly = (night(at) - night(datetime.fromtimestamp(full))).days >= 7
            out["next"] = [("Weekly run on a new Chromium, with every check, " if weekly else "Nightly run ") + f"at {clock(at.timestamp())}"]
        return out


class FullBuild:
    """The full build script's log: build Default, build Asan, then test the patches in batches of ten."""

    # What a batch does, in order. The names are the page's.
    PHASES = ["Proposal tests", "Default, feature on", "Default, feature off", "Default, tests known to vary",
              "Asan, feature on", "Asan, feature off", "Asan, tests known to vary", "Publish"]
    # Minutes per phase for ten patches and per build, on a 24-core PC. Only used until this computer has its own.
    GUESS = {"Proposal tests": 4, "Default, feature on": 8, "Default, feature off": 6, "Default, tests known to vary": 4,
             "Asan, feature on": 34, "Asan, feature off": 24, "Asan, tests known to vary": 7, "Publish": 1, "Own tests": 8, "Default": 65, "Asan": 75,
             "Default, new Chromium": 160, "Asan, new Chromium": 210,
             "Plain": 210, "Plain, new Chromium": 210}   # Plain: content_shell without patches, built in out/Asan (run-full3.ps1)

    def __init__(self, cfg, state):
        self.cfg, self.state, self.activity, self.steps = cfg, state, Activity(), Steps()
        folder = os.path.dirname(cfg["log"])
        self.plan_file, self.nightly = os.path.join(folder, "run-state.json"), Nightly(os.path.join(folder, "nightly.log"))

    def minutes(self, phase):
        known, guess = (self.state.get("timed", {}).get(phase) or {}).items(), self.GUESS[phase]
        times = [t for at, t in known if size_at(int(at)) == size_at()]
        if len(times) > 2:
            return sum(times) / len(times)
        if other := [t * size_at(int(at)) / size_at() for at, t in known if size_at(int(at)) != size_at()]:
            guess = sum(other) / len(other)   # with twice the CPUs, about half the time
        return (sum(times) + guess) / (len(times) + 1)   # one time says little

    @staticmethod
    def share(phase, size):
        """How a batch's size changes the time of a phase. Only the proposals' own tests grow with the number of patches. The
        others are folders of Chromium's tests, and five patches can need as many of those as ten."""
        return size / 10 if phase in ("Proposal tests", "Own tests") else 1

    def learn(self, start, phase, minutes):
        """Remember how long a finished phase took: the six latest, by their start."""
        times = self.state.setdefault("timed", {}).setdefault(phase, {})
        times[str(int(start))] = round(minutes, 1)
        for old in sorted(times, key=int)[:-6]:
            del times[old]

    def learn_from(self, r):
        for b in r["builds"]:
            if b["end"] and b["ok"]:
                self.learn(b["start"], b["name"] + r["fresh"], (b["end"] - b["start"]) / 60)
        for b in r["batches"]:
            if not b["end"] or b["failed"] or b["size"] < 5:   # a few patches say little about ten
                continue
            if b["own"] and r["no_asan"]:   # it can be either kind
                continue
            if b["own"]:   # a night's quick batches say nothing about the ones with every check
                self.learn(b["start"], "Own tests", (b["end"] - b["start"]) / 60 * 10 / b["size"])
                continue
            starts = [p for p in b["phases"] if p[1]]
            for (name, s), (_, e) in zip(starts, starts[1:] + [["", b["end"]]]):   # publishing counts with the last one
                self.learn(s, name, (e - s) / 60 / self.share(name, b["size"]))

    def report(self):
        # The run that started last, by the log's own first line: an older log that is touched again doesn't take over.
        runs = [(f, self.parse(read_text(f))) for f in sorted(glob(self.cfg["log"]), key=mtime, reverse=True)[:8]]
        runs = [x for x in runs if x[1]["start"]]   # the others are the build program's own output
        self.nightly.programs = self.programs
        nightly = self.nightly.read()
        going = self.programs.any("run-full") if self.programs else None
        if not runs:
            out = {"state": "idle", "headline": "No build log found", "next": nightly["next"], "warnings": nightly["warnings"], "failures": [], "recent": []}
            if jobs := self.jobs(nightly):
                self.show(out, self.current(jobs), self.activity.check(self.cfg.get("watch", [])) or time.time())
            return out
        log, run = max(runs, key=lambda x: (x[1]["start"] or 0, mtime(x[0])))
        watch = [log] + [p for w in self.cfg.get("watch", []) for p in glob(w)]
        active = self.activity.check(watch)
        run["night"] = bool(re.search(r"full-\d{8}-\d{6}\.log$", log))   # the name that nightly.ps1 gives
        plan = read_json(self.plan_file)
        begun = moment(plan.get("started"))
        # The run's own plan: which patches each batch has, and whether they get every check or only their own tests.
        run["plan"] = plan if begun and (abs(begun - run["start"]) < 300 or run["resumed"] and begun < run["start"]) else {}
        if not isinstance(run["plan"].get("plan"), list):
            run["plan"] = {**run["plan"], "plan": []}
        if run["plan"] and run["resumed"]:   # what the parts of the run before this one published counts too
            for _, r in sorted(runs, key=lambda x: x[1]["start"], reverse=True):
                if begun - 300 < r["start"] < run["start"]:
                    names = {p["name"] for p in run["published"]}
                    run["published"] = [p for p in r["published"] if p["name"] not in names] + run["published"]
                    run["problems"] = [x for x in r["problems"] if x not in run["problems"]] + run["problems"]
                    run["dropped"] = {**r["dropped"], **run["dropped"]}
        self.parts(run)   # tells the batches which kind they are
        for _, r in runs:
            self.learn_from(r)
        ended = nightly["ended"].get(os.path.basename(log))
        if ended and not run["end"] and not run["crashed"]:   # nightly.ps1 saw it end, whatever its own log says
            at, text = ended
            if "failed" in text:
                run.update(crashed=True, error=run["error"] or "Its log doesn't say why.")
            else:
                run["end"], run["nothing"] = at, run["nothing"] or ("" if "finished" in text else "GitHub or Chromium's server couldn't be reached.")
        jobs = [j for j in self.jobs(nightly) if j["start"] > run["start"]]
        last = self.current(jobs)
        # A run that was cut off never logs its end. It is over once something else has begun, the computer has
        # restarted, or its log has been still for longer than any step takes.
        building = run["builds"] and not run["builds"][-1]["end"]
        testing = run["batches"] and not run["batches"][-1]["end"]
        quiet = mtime(log)
        if not run["end"] and not run["crashed"] and not run["paused"] and not going and (last and last["start"] > quiet or self.over(quiet, 6 if building else 3 if testing else 2)):
            run["stopped"] = quiet
        for j in jobs:   # a later test of the same patch replaces its result
            names = {p["name"] for p in j["published"]}
            run["published"] = [p for p in run["published"] if p["name"] not in names] + j["published"]
        out = self.describe(run, log, active)
        out["touched"] = quiet
        if out["state"] == "working":
            out["error"] = run["error"]
            out["main"] = going   # it goes before other work
        if last and (run["end"] or run["paused"] or run["crashed"] or run.get("stopped")):
            self.show(out, last, max(active or 0, mtime(os.path.join(os.path.dirname(self.cfg["log"]), last["log"])), mtime(self.cfg.get("repeats", {}).get("log", "")) if last["title"].startswith("Repeating") and not last.get("until") else 0))
        out["next"], out["warnings"] = nightly["next"] if nightly["used"] else self.upcoming(run), nightly["warnings"]
        return out

    def current(self, jobs):
        """The job that goes on, or else the one that began last."""
        def goes(j):
            if j["end"]:
                return False
            at = j.get("touched", 0)
            alive = self.programs.any(j.get("proof", ""), by=at) if self.programs else None
            return time.time() - at < 300 or (alive if alive is not None else at > max((x["end"] or 0 for x in jobs), default=0))
        latest = lambda jobs: max(jobs, key=lambda j: j["start"], default=None)
        return latest([j for j in jobs if goes(j)]) or latest(jobs)

    def over(self, at, hours):
        """Has work whose last sign of life was then surely ended?"""
        return at < started_up() or time.time() - at > hours * 3600

    def jobs(self, nightly):
        """The other work whose logs say when it began and ended."""
        return self.reruns() + self.repeats() + self.speed() + self.separate() + nightly["jobs"]

    def reruns(self):
        """Batches that were tested again outside the full build. Each log has the same lines as the full build's."""
        found = []
        for path in {f for g in self.cfg.get("reruns", []) for f in glob(g)}:
            r = self.parse(read_text(path))
            if not r["batches"] or not r["batches"][-1]["start"]:
                continue
            b, at = r["batches"][-1], mtime(path)
            names = " and ".join(b["names"]) if len(b["names"]) == b["size"] < 3 else plural(b["size"], "patch", "patches")
            job = {"title": f"Testing {names} again", "start": b["start"], "published": r["published"], "log": os.path.basename(path), "touched": at, "proof": rf"fast-pass|gates|{TESTS}"}
            if b["end"] or b["error"] or self.over(at, 3):
                job.update(end=b["end"] or at, result="It ran to its end." if b["end"] else "It stopped with an error." if b["error"] else "It stopped before its end.")
            else:
                phase = b["phases"][-1][0]
                steps = [{"label": p, "state": "now" if p == phase else "todo"} for p in self.PHASES]
                for s in steps[:self.PHASES.index(phase)]:
                    s["state"] = "done"
                job.update(end=None, steps=steps, note=phase + (f": {b['testing']}" if phase == self.PHASES[0] and b["testing"] else ""),
                           progress={"done": self.PHASES.index(phase), "total": len(steps), "unit": "steps"},
                           eta=time.time() + self.batch_left(b, time.time()) * 60, eta_note="Estimated from how long earlier tests took")
            found.append(job)
        return found

    def repeats(self):
        """Unsteady tests that repeat-flaky.ps1 runs many times. Its own log has the counts, and a second one has the times."""
        cfg = self.cfg.get("repeats")
        if not cfg:
            return []
        marks = re.findall(r"^(\S+) (?:starting repeat-flaky|repeat-flaky\.ps1 ended with exit code (\d+))", read_text(cfg["times"]), re.M)
        begun = [i for i, m in enumerate(marks) if not m[1]]
        if not begun:
            return []
        start, ended = when(marks[begun[-1]][0]), marks[begun[-1] + 1:]
        at = max(mtime(cfg["log"]), start)
        job = {"title": "Repeating unsteady tests", "start": start, "published": [], "log": os.path.basename(cfg["log"]), "touched": at, "proof": REPEATS}
        if ended:
            return [{**job, "end": when(ended[0][0]), "result": "It ran to its end." if ended[0][1] == "0" else "It stopped with an error."}]
        if self.over(at, 3):
            return [{**job, "end": at, "result": "It stopped before its end."}]
        return [{**job, "end": None, "note": "", **repeat_progress(read_text(cfg["log"]) if mtime(cfg["log"]) >= start else "", at)}]

    def speed(self):
        """Speed checks: gates.ps1 runs each suite three times without and with the feature, each time with a log of its own."""
        runs = {}
        for f in self.cfg.get("speed", []):
            for path in glob(f):
                if m := re.search(r"incubator-perf-(.+)-([\w.]+)-(True|False)-(\d+)-(\d+)\.log$", path):
                    runs.setdefault((m[1], m[5]), []).append((mtime(path), path, m[2]))
        found = []
        for (name, _), logs in runs.items():
            logs.sort()
            try:
                start = min(os.stat(p).st_ctime if WINDOWS else t for t, p, _ in logs)   # on Windows, when it was made
            except OSError:
                continue
            at, path, suite = logs[-1]
            count = sum(s == suite for _, _, s in logs)
            job = {"title": f"Speed check: {name}", "start": start, "published": [], "log": os.path.basename(path), "touched": at, "proof": SPEED}
            whole = count % 6 == 0
            alive = self.programs.any(SPEED, by=at) if self.programs else None
            if at < started_up() or not alive and self.over(at, 0.25 if whole else 0.75):   # the logs don't say how many suites there are
                found.append({**job, "end": at, "result": f"Its last suite, {suite}, had all six runs." if whole else "It stopped before its end."})
            else:
                found.append({**job, "end": None, "note": f"Suite {suite}", "progress": {"done": (count - 1) % 6, "total": 6, "unit": "runs of this suite"}})
        return found

    def separate(self):
        """Patches that are built and checked by themselves, one after the other."""
        found = []
        for path in {f for g in self.cfg.get("separate", []) for f in glob(g)}:
            marks = re.findall(r"^=== (done )?([a-z][\w-]+) (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)$", read_text(path), re.M)
            begun = [i for i, m in enumerate(marks) if not m[0]]
            if not begun:
                continue
            _, name, stamp = marks[begun[-1]]
            job = {"title": f"Building and testing {name} by itself", "start": when(stamp), "published": [], "log": os.path.basename(path), "touched": max(mtime(path), when(stamp)), "proof": rf"{BUILD}|{TESTS}|gates"}
            if ended := marks[begun[-1] + 1:]:
                found.append({**job, "end": when(ended[0][2]), "result": "It ran to its end."})
            elif self.over(mtime(path), 6):
                found.append({**job, "end": max(mtime(path), when(stamp)), "result": "It stopped before its end."})
            else:
                found.append({**job, "end": None, "note": ""})
        return found

    def show(self, out, job, active):
        """Put a job from after the full build on the card, in place of the build's own steps."""
        for key in ("steps", "progress", "eta", "eta_from", "eta_note", "ended", "live", "proof", "main"):
            out.pop(key, None)
        names = {p["name"] for p in job["published"]}   # the build's other results are on the health page
        out.update(job=True, since=job["start"], log=job["log"], failures=[f for f in out["failures"] if f["name"] in names])
        if job["end"]:
            out.update(state="idle", headline="Nothing running", ended=job["end"], note=f"Last job: {job['title']}. {job['result']}")
        else:
            out.update(state="working", headline=job["title"], active=active,
                       **{k: job[k] for k in ("note", "steps", "progress", "eta", "eta_from", "eta_note", "touched", "proof") if k in job})

    def parse(self, text):
        r = {"start": None, "patches": 0, "commit": "", "dropped": {}, "builds": [], "batches": [], "published": [],
             "skipped": [], "included": [], "end": None, "error": None, "crashed": None, "resumed": False, "nothing": "", "problems": [],
             "fresh": "", "no_asan": False, "paused": None}
        checks, held, batch = {}, None, None
        for line in text[:text.rfind("\n") + 1].splitlines():   # not a line that's still being written
            line = re.sub(r"\x1b?\[[\d;]*m", "", line).strip()
            m = re.search(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)$", line)
            t = when(m[1]) if m else None
            if line.startswith("=== full build") and t:
                r.update(start=t, dropped={}, builds=[], batches=[], published=[], skipped=[], end=None, error=None, crashed=None, resumed=False, nothing="", problems=[], fresh="", no_asan=False, paused=None)
                batch, checks, held = None, {}, None
            elif re.match(r"=== (going on with|starting) the (run|build) of ", line):
                r["resumed"] = True
            elif line.startswith("=== nothing to build"):
                r["nothing"] = "No patch or test changed since the last run."
            elif m := re.match(r"=== (.+); nothing was started$", line):
                r["nothing"], r["end"] = m[1] + ".", r["start"]
            elif m := re.match(r"=== problem: (?:([\w-]+): )?(.+)", line):
                r["problems"].append((m[1], m[2]))
                if "so the published one was built" in m[2]:   # only its new version was left out
                    r["dropped"].pop(m[1], None)
            elif line.startswith("=== sync "):
                r["fresh"] = ", new Chromium"
            elif batch and re.match(r"=== batch \d+ didn't finish", line):
                batch["failed"], r["error"] = True, None   # it's tried again after the others
            elif m := re.match(r"=== stack (\d+) patches on (\w+)", line):
                r["patches"], r["commit"] = int(m[1]), m[2]
            elif m := re.match(r"=== build (\w+) ", line):
                r["builds"].append({"name": m[1], "start": t, "end": None, "ok": None})
            elif m := re.match(r"build failed in: (.*) -> (.*)", line):
                if r["builds"]:
                    r["builds"][-1]["ok"] = False
                for name in filter(None, m[2].split(", ")):
                    r["dropped"][name] = "breaks the build"
            elif m := re.match(r"patch (\S+) doesn't apply", line):
                r["dropped"][m[1]] = "doesn't apply on this Chromium"
            elif line.startswith("=== no build without patches: "):
                if r["builds"]:
                    r["builds"][-1]["ok"] = False
            elif line == "ASan build failed" and r["builds"]:
                r["no_asan"] = True
                r["builds"][-1]["ok"] = False
            elif m := re.match(r"=== next-build patches: (.+)", line):
                r["included"] = m[1].split(",")
            elif line.startswith("not published: "):
                held = "Its own tests didn't pass, so it isn't published."
            elif m := re.match(r"(?:FAILED \S+: |left out: \S+'s )(.+)", line):
                held = ("The published version is another one than the one tested here, so these results aren't published." if "main has another version" in m[1]
                        else "Its page has results from a newer Chromium, so these aren't published." if "newer Chromium" in m[1]
                        else "Its results couldn't be published.")
            elif m := re.match(r"=== skipped \(replacement on next-build\): (.+)", line):
                r["skipped"] += re.split(r"[,\s]+", m[1].strip())
            elif m := re.match(r"=== fast pass: (\d+) patches", line):
                batch = {"size": int(m[1]), "start": t, "end": None, "phases": [["Proposal tests", t]], "testing": None, "error": None,
                         "failed": False, "own": True, "names": []}
                r["batches"].append(batch)
            elif batch and (m := re.match(r"proposal tests (\S+) ", line)):
                batch["testing"] = m[1]
                batch["names"].append(m[1])
            elif batch and (m := re.match(r"=== (Default|Asan) (on|off|listed) ", line)):
                batch["phases"].append([f"{m[1]}, " + ("tests known to vary" if m[2] == "listed" else f"feature {m[2]}"), t])
                batch["own"] = batch["own"] and m[1] != "Asan"   # until the run's plan says
            elif batch and line.startswith("=== timing:"):
                batch["phases"].append(["Publish", None])
            elif m := CHECK.match(line):
                checks[m[1]] = (m[2], m[3])
            elif m := re.match(r"=== published \[\S+\] (\S+) ", line):
                r["published"].append({"name": m[1], "at": t, "checks": checks, "held": held})
                checks, held = {}, None
            elif line.startswith("=== paused: ") and t:
                r["paused"] = t
            elif line.startswith("=== done") and t:
                # Each batch ends with one; the whole run ends with one more, after the last batch.
                if batch and not batch["end"] and not batch["failed"]:
                    batch["end"] = t
                else:
                    r["end"] = t
            elif re.match(r"[A-Z][\w-]+: .*\.ps1:\d+$", line):   # PowerShell's words for a script that stopped
                r["error"] = "A script stopped."
                if batch and not batch["end"]:
                    batch["error"] = r["error"]
            elif r["error"] and (m := re.match(r"\| +([^~\s].*)", line)):   # and its reason
                r["error"] = m[1][:200]
        # An error outside a batch ends the whole run; one in a batch only that batch.
        if r["error"] and not r["end"] and not (batch and not batch["end"] and not batch["failed"]):
            r["crashed"] = True
        # A build ends when the next thing starts.
        marks = [b["start"] for b in r["builds"]] + [b["start"] for b in r["batches"]]
        for b in r["builds"]:
            later = [x for x in marks if x and b["start"] and x > b["start"]]
            if later:
                b["end"] = min(later)
                b["ok"] = b["ok"] is not False
        return r

    def parts(self, r):
        """The batches in order, from the run's plan if there is one: {names, own, done, batch: the last try in this log}.
        own is None when it isn't known yet whether the batch gets every check."""
        if r.get("plan", {}).get("plan"):
            parts = [{"names": [n for n in p.get("names") or [] if n not in r["skipped"]], "own": p.get("own"), "done": bool(p.get("done")), "batch": None} for p in r["plan"]["plan"]]
            parts = [p for p in parts if p["names"]]
            for b in r["batches"]:
                # A batch that hasn't named a patch yet is the next one that isn't done.
                p = next((p for p in parts if set(b["names"]) & set(p["names"])), None) or (
                    None if b["names"] else next((p for p in parts if not p["done"] and not p["batch"]), None))
                if p:
                    p["batch"], b["own"] = b, p["own"]
                    p["done"] = p["done"] or bool(b["end"])
            return parts
        parts = [{"names": b["names"], "size": b["size"], "own": b["own"] if b["end"] else None, "done": bool(b["end"]), "batch": b} for b in r["batches"]]
        size = parts[0]["size"] if parts else 10
        left = max(r["patches"] - len(r["skipped"]) - sum(p["size"] for p in parts), 0)
        while left:
            parts.append({"names": [], "size": min(size, left), "own": None, "done": False, "batch": None})
            left -= parts[-1]["size"]
        return parts

    def describe(self, r, log, active):
        now = time.time()
        parts = self.parts(r)
        for p in parts:
            p.setdefault("size", len(p["names"]))
        names = {n for p in parts for n in p["names"]}
        total = r["patches"] - len(r["skipped"])
        done = {p["name"] for p in r["published"]}   # and what an earlier part of the same run tested
        done |= {n for p in parts if p["done"] for n in p["names"]}
        done = len(done & names if r["plan"].get("plan") else done)
        kind = "full build" if not r["night"] else "nightly run" if r["plan"].get("daily", True) else "weekly run"
        over = r["end"] or r["crashed"] or r["paused"] or r.get("stopped")
        built = bool(r["resumed"] and r["plan"].get("plan"))   # it goes on with its tests: the builds are in an earlier log
        every = "every check but memory" if r["plan"].get("asan") is False or r["no_asan"] else "every check"

        steps = []
        names = [*(["Plain"] if any(b["name"] == "Plain" for b in r["builds"]) else []), "Default", "Asan"]
        for name in names:
            tries = [b for b in r["builds"] if b["name"] == name]
            label = self.build_label(name)
            if not tries:
                steps.append({"label": label, "state": "done" if built else "todo"})
            elif tries[-1]["end"]:
                ok = tries[-1]["ok"]
                steps.append({"label": label, "state": "done" if ok else "failed", "start": tries[-1]["start"], "end": tries[-1]["end"],
                              "note": f"on try {len(tries)}" if len(tries) > 1 else ""})
            else:
                steps.append({"label": label, "state": "stopped" if over else "now", "start": tries[-1]["start"], "note": "stopped before its end" if over else ""})
        for step, name in zip(steps, names):
            if step["state"] in ("todo", "now"):
                step["about"] = [self.minutes(name + r["fresh"]) * 60] * 2
        last = r["batches"][-1] if r["batches"] else None
        current = last if last and not last["end"] and not last["failed"] and not over else None
        for i, p in enumerate(parts, 1):
            b, what = p["batch"], {True: ", own tests", False: f", {every}", None: ""}[p["own"]]
            step = {"label": f"Batch {i}: {plural(p['size'], 'patch', 'patches')}{what}", "state": "done" if p["done"] else "todo"}
            if b:
                step.update(start=b["start"], end=b["end"])
                if b is current:
                    step.update(state="now", note=self.phase(b))
                elif not b["end"]:
                    step.update(state="stopped", note="didn't finish" + ("" if over else "; it's tried again after the others"))
            if step["state"] in ("todo", "now") and p["own"] is not None:
                step["about"] = [self.batch_minutes(p, "but" not in every) * 60] * 2
            steps.append(step)

        out = {"since": r["start"], "active": active, "log": os.path.basename(log), "steps": steps, "whole_run": r["start"], "proof": FULL,
               "facts": [["Chromium", r["commit"]]], "recent": self.recent(r)}
        out["failures"] = [{"name": n, "note": f"Left out of this build: it {why}."} for n, why in r["dropped"].items()] + look_at(r["published"])
        known = {f["name"] for f in out["failures"]}
        out["failures"] += [{"name": n or "The run", "note": text[0].upper() + text[1:] + "."} for n, text in r["problems"] if n not in known]
        if r["skipped"]:
            out["facts"].append(["skipped until the next build:", ", ".join(r["skipped"])])
        building = next((b for b in reversed(r["builds"]) if not b["end"]), None)
        if total and (r["batches"] or r["end"]):
            out["progress"] = {"done": done, "total": total, "unit": "patches tested"}
        speed = None
        if building and not current and not over and self.cfg.get("out"):
            if count := self.steps.read(os.path.join(self.cfg["out"], "Asan" if building["name"] == "Plain" else building["name"])):
                out["progress"] = {"done": count[0], "total": count[1], "unit": "build steps"}
                out["live"] = True
                speed = self.steps.left(*count, building["start"])
        if r["nothing"]:
            out.update(state="idle", headline=f"The {kind} had nothing to do", ended=r["end"] or r["start"], note=r["nothing"], steps=[])
            out.pop("progress", None)
        elif r["end"]:
            bad = len({f["name"] for f in out["failures"]} - {"The run"})
            full, own = (sum(p["size"] for p in parts if p["own"] is x and p["done"]) for x in (False, True))
            ran = f"{full} had {every}, {own} only their own tests. " if full and own else "Only their own tests ran. " if own else f"The memory checks didn't run. " if full and "but" in every else ""
            if missed := sum(p["size"] for p in parts if not p["done"]):
                ran += f"{missed} weren't tested. "
            out.update(state="idle", headline=f"Finished the {kind} of {plural(total, 'patch', 'patches')}", ended=r["end"],
                       note=ran + (f"{plural(bad, 'patch needs', 'patches need')} a look." if bad else "" if missed else "Nothing failed."))
        elif r["paused"]:
            out.update(state="idle", headline=f"The {kind} is paused for the day", ended=r["paused"],
                       note=f"{done} of {plural(total, 'patch', 'patches')} tested. It goes on with the others at its next start.")
            out.pop("progress", None)
        elif r["crashed"] or r.get("stopped") and r["error"]:
            out.update(state="failed", headline=f"The {kind} stopped with an error", ended=mtime(log), note=r["error"])
        elif r.get("stopped"):
            out.update(state="idle", headline="Nothing running", ended=r["stopped"], note=f"The {kind} stopped before its end.")
            out.pop("progress", None)
        elif current:
            i = next((i for i, p in enumerate(parts, 1) if p["batch"] is current), len(r["batches"]))
            out.update(state="working", headline=f"Testing {plural(total, 'patch', 'patches')}, batch {i} of {len(parts)}", note=self.phase(current))
        elif building:
            out.update(state="working", headline="Building Chromium without patches, for the memory checks" if building["name"] == "Plain" else
                       f"Building {building['name']} with {plural(total, 'patch', 'patches')}")
        else:
            out.update(state="working", headline=f"Between steps of the {kind}" if r["builds"] else f"Preparing the {kind}")
        if out["state"] == "working":
            # A nightly run gives every check only to some patches. How many is written down once the builds are done.
            known = bool(r["plan"].get("plan")) or not r["night"]
            soonest, latest = self.left(r, parts if known else [], building, current, now, speed, built, "but" not in every)
            if not known:   # at least each patch's own tests
                soonest, latest = (x + self.minutes("Own tests") * total / 10 for x in (soonest, latest))
            out.update(expect(soonest * 60, latest * 60), eta_note="Builds and tests, estimated from how long earlier ones took" if known else
                       "The builds and each patch's own tests. Some patches need every check, which takes longer. How many is known after the builds.")
            if not known:
                out["eta_kind"] = "least"
            if building:
                guess = [x * 60 for x in self.left(r, [], building, None, now, speed, True, True)]
                out["part"] = {**expect(*guess), "eta_note": "From its speed so far" if speed else "From how long earlier ones took"}
            elif current:
                size = next((p for p in parts if p["batch"] is current), {"own": False})
                phases = [x for x in self.PHASES[:-1] if "but" not in every or not x.startswith("Asan")]
                out["part"] = {**expect(*[self.batch_left(current, now, size["own"], phases) * 60] * 2), "eta_note": "From how long earlier batches took"}
            if (out.get("part") or {}).get("eta") and out["part"]["eta"] > out.get("eta", 0):   # the whole can't end before its part
                out.update(eta=out["part"]["eta"], eta_from=None)
        return out

    @staticmethod
    def build_label(name):
        return "Build Chromium without patches" if name == "Plain" else f"Build {name}"

    def phase(self, batch):
        """What a batch is doing. Its patches all get their results at its end, so this is what moves in between."""
        name = batch["phases"][-1][0]
        if name == "Proposal tests" and batch["names"]:
            return f"{name}: {batch['testing']}, {len(batch['names'])} of {batch['size']}"
        return "Publishing the results" if name == "Publish" else name

    def left(self, r, parts, building, current, now, speed, built, memory):
        """Minutes until the last batch is done, as (soonest, latest). speed: seconds left in the current build, if known."""
        soonest = latest = 0
        if building:
            guess = max(self.minutes(building["name"] + r["fresh"]) - (now - building["start"]) / 60, 1)
            soonest, latest = (x / 60 for x in speed) if speed else (guess, guess)
        rest = 0
        phases = [x for x in self.PHASES[:-1] if memory or not x.startswith("Asan")]
        if not built:
            rest += sum(self.minutes(name + r["fresh"]) for name in ("Default", "Asan") if not any(b["name"] == name for b in r["builds"]))
        for p in parts:
            if p["batch"] is current and current:
                rest += self.batch_left(current, now, p["own"], phases)
            elif not p["done"]:
                rest += self.batch_minutes(p, memory)
        return soonest + rest, latest + rest

    def batch_minutes(self, part, memory):
        """How long a whole batch should take."""
        phases = ["Own tests"] if part["own"] else [x for x in self.PHASES[:-1] if memory or not x.startswith("Asan")]
        return sum(self.minutes(x) * self.share(x, part["size"]) for x in phases)

    def batch_left(self, batch, now, own=False, phases=PHASES[:-1]):
        """Minutes until this batch is done."""
        if batch["phases"][-1][0] == "Publish":
            return 1
        usual = lambda x: self.minutes(x) * self.share(x, batch["size"])
        if own:
            return max(usual("Own tests") - (now - batch["start"]) / 60, 1)
        name, start = [p for p in batch["phases"] if p[1]][-1]
        # The phases that are done tell how much this batch has to test, compared with earlier ones.
        starts = [p for p in batch["phases"] if p[1]]
        ran = [(p, (after - at) / 60) for (p, at), (_, after) in zip(starts, starts[1:]) if "feature" in p]
        pace = min(max(sum(t for _, t in ran) / sum(usual(p) for p, _ in ran), 0.3), 4) if ran else 1
        rest = sum(usual(p) for p in self.PHASES[self.PHASES.index(name) + 1:] if p in phases)
        return max(usual(name) * pace - (now - start) / 60, 0.5) + rest * pace

    def recent(self, r):
        ev = [(p["at"], verdict(p)) for p in r["published"]]
        ev += [(b["end"], self.build_label(b["name"]) + " " + ("finished" if b["ok"] else "failed")) for b in r["builds"] if b["end"]]
        return [{"at": t, "text": s} for t, s in sorted(ev, key=lambda e: e[0], reverse=True)[:8]]

    def upcoming(self, r):
        """What a full build started by hand takes along. Nightly runs find that out by themselves and don't read the list."""
        path = self.cfg.get("next")
        names = [x.strip() for x in read_text(path).splitlines() if x.strip() and not x.startswith("#")] if path else []
        names = [n for n in names if n not in r["included"]]
        return [f"Next full build, adding {plural(len(names), 'waiting patch', 'waiting patches')}: {', '.join(names)}"] if names else []


# ---------------------------------------------------------------- one ninja-style build log, then test result files

class NinjaBuild:
    """A log with [done/total] progress lines, BUILD START and ENDED marks, and one result file per proposal."""

    def __init__(self, cfg, state):
        self.cfg, self.activity, self.lines = cfg, Activity(), None
        self.reset()

    def reset(self):
        self.r = {"start": None, "patches": None, "applied": None, "dropped": [], "done": 0, "total": 0, "passes": [],
                  "failed": [], "ended": None, "commit": ""}
        self.samples = deque()

    def report(self):
        logs = self.cfg["log"] if isinstance(self.cfg["log"], list) else [self.cfg["log"]]
        path = max(filter(None, map(newest, logs)), key=mtime, default=None)   # a new log takes over from an old one
        if not path:
            return {"state": "idle", "headline": "No build has run yet"}
        if self.lines is None or self.lines.path != path:
            self.lines = Lines(path)
        fresh, lines = self.lines.new()
        if fresh:
            self.reset()
        for line in lines:
            self.feed(line)
        if not self.r["start"]:
            return {"state": "idle", "headline": "No build has run yet"}
        results = self.results()
        watch = [path] + self.files()
        return self.describe(results, self.activity.check(watch), os.path.basename(path))

    def feed(self, line):
        r = self.r
        if line.startswith("["):
            m = re.match(r"\[(\d+)/(\d+)\] (?:(\d+)h)?(?:(\d+)m)?([\d.]+)s ", line)
            if m:
                r["done"], r["total"] = int(m[1]), int(m[2])
                at = int(m[3] or 0) * 3600 + int(m[4] or 0) * 60 + float(m[5])
                if self.samples and at < self.samples[-1][0]:
                    self.samples.clear()
                if not self.samples or at - self.samples[-1][0] >= 60:
                    self.samples.append((at, r["done"]))
                    while at - self.samples[0][0] > 1800:
                        self.samples.popleft()
                self.now = (at, r["done"])
            return
        if m := re.match(r"== (\S+Z) build-full (\w+), (\d+) patches", line):
            self.reset()
            self.r.update(start=when(m[1]), commit=m[2][:10], patches=int(m[3]))
        elif m := re.match(r"PATCHES APPLIED: (\d+) of (\d+)", line):
            r["applied"] = int(m[1])
        elif line.startswith("DROPPED "):
            r["dropped"].append(line[8:].strip())
        elif m := re.match(r"BUILD2? START (\S+Z)", line):
            r["passes"].append({"start": when(m[1]), "end": None, "code": None})
            self.samples.clear()
            r["done"] = r["total"] = 0
            r["failed"] = []   # this pass tries them again
        elif m := re.match(r"BUILD2? ENDED exit (\d+) after (\d+) minutes", line):
            if r["passes"]:
                p = r["passes"][-1]
                p["code"], p["end"] = int(m[1]), p["start"] + int(m[2]) * 60
        elif line.startswith("BUILD2 not needed"):
            r["second"] = "not needed"
        elif m := re.match(r"FAILED: (?:\S+ )?(\S+)", line):
            r["failed"].append(m[1].strip('"'))

    def files(self):
        patterns = self.cfg.get("results", [])
        return [f for p in ([patterns] if isinstance(patterns, str) else patterns) for f in glob(os.path.expanduser(p))]

    def results(self):
        out = {}
        # Results from before the last build began are about an older build.
        since = self.r["passes"][-1]["start"] if self.r["passes"] else self.r["start"] or 0
        for f in sorted(self.files(), key=mtime):
            if mtime(f) < since:
                continue
            text = read_text(f)
            m = re.search(r"^(\d+)/(\d+) subtests passed", text, re.M)
            name = os.path.basename(f)[:-4]
            out[name] = {"name": name, "at": mtime(f), "passed": int(m[1]) if m else None, "total": int(m[2]) if m else None}
        return list(out.values())   # the newest for each patch

    def left(self):
        """Seconds until the build ends, from its speed over the last half hour."""
        if len(self.samples) < 2:
            return None
        (t0, d0), (t1, d1) = self.samples[0], self.now
        return (self.r["total"] - d1) * (t1 - t0) / (d1 - d0) if d1 > d0 else None

    def describe(self, results, active, log):
        r, now = self.r, time.time()
        n = r["applied"] or r["patches"]
        steps = [{"label": f"Apply {plural(n, 'patch', 'patches')}", "state": "done" if r["passes"] else "now"}]
        for i, p in enumerate(r["passes"], 1):
            state = "now" if p["end"] is None else "done" if p["code"] == 0 else "failed"
            steps.append({"label": "Build" if i == 1 else "Build again after fixes", "state": state, "start": p["start"], "end": p["end"]})
        if not r["passes"]:
            steps.append({"label": "Build", "state": "todo"})
        finished = [x for x in results if x["total"] is not None]
        # A result file without its last line: still being written, or some other file that will never have one.
        running = [x for x in results if x["total"] is None and now - x["at"] < 300]
        building = bool(r["passes"]) and r["passes"][-1]["end"] is None
        steps.append({"label": "Test the waiting patches", "state": "now" if running else "todo" if not finished else "done",
                      "note": f"{len(finished)} finished" if results else ""})
        failures = [{"name": d.split()[0], "note": "Left out of this build: it doesn't apply."} for d in r["dropped"]]
        failures += [{"name": os.path.basename(f), "note": "This file didn't compile."} for f in dict.fromkeys(r["failed"])]
        failures += [{"name": x["name"], "note": f"{x['passed']} of {x['total']} subtests pass.", "at": x["at"]} for x in finished if x["passed"] < x["total"]]
        out = {"since": r["start"], "active": active, "log": log, "steps": steps, "failures": failures, "touched": active, "proof": rf"{BUILD}|{TESTS}",
               "facts": [["Chromium", r["commit"]]], "next": [],
               "recent": [{"at": x["at"], "text": f"{x['name']}: {x['passed']} of {x['total']} subtests pass"} for x in finished]}
        for p in r["passes"]:
            if p["end"]:
                out["recent"].append({"at": p["end"], "text": "Build finished" if p["code"] == 0 else "Build ended with errors"})
        out["recent"] = sorted(out["recent"], key=lambda e: e["at"], reverse=True)[:8]
        if building:
            out.update(state="working", headline=f"Building {plural(n, 'patch', 'patches')} together",
                       progress={"done": r["done"], "total": r["total"], "unit": "build steps"})
            left = self.left()
            if left is not None:
                # The log's own clock can be a little behind: count from the last sign of life.
                out.update(eta=(active or now) + left, eta_note="Build only, from its speed over the last half hour")
        elif running:
            out.update(state="working", headline=f"Testing {running[-1]['name']}")
        elif not r["passes"]:
            out.update(state="working", headline=f"Applying {plural(n, 'patch', 'patches')}")
        elif r["passes"][-1]["code"]:
            out.update(state="failed", headline="The build ended with errors", ended=r["passes"][-1]["end"])
        else:
            last = max([p["end"] for p in r["passes"]] + [x["at"] for x in finished])
            out.update(state="idle", headline="Build finished" + (f", {plural(len(finished), 'patch', 'patches')} tested" if finished else ""), ended=last)
        return out


# ---------------------------------------------------------------- one job at a time, each with its own log

class Jobs:
    """Whichever log changed last is the current job. Each kind of log has its own way to show progress and the end."""

    # file name pattern -> what the job is. The part in brackets is the proposal or the build's number.
    KINDS = [(r"one-off-(.+)\.log$", "Building and testing {}"), (r"shell-build(\d+)\.log$", "Building (build {})"),
             (r"build-baseline\.log$", "Building plain Chromium"), (r"([^/]+)-direct\.log$", "Compiling the changed files of {}"),
             (r"batch\.txt$", "Running a batch of tests"), (r"(?:^|/)pt/(.+)\.txt$", "Testing {}"), (r"(?:^|/)wt/(.+)/log\.txt$", "Running Chromium's tests ({})")]
    END = re.compile(r"^(?:\S+ )?(RESULT \{.*|(?:SHELL BUILD )?EXIT \d+.*|ALL DONE.*|== BATCH DONE.*|\d+/\d+ subtests passed in.*|"
                     r"All \d+ tests ran as expected.*|(?:The|\d+) tests? ran as expected.*)$", re.M)

    def __init__(self, cfg, state):
        self.cfg, self.activity, self.empty = cfg, Activity(), {}

    def report(self):
        files = [f for g in self.cfg["logs"] for f in glob(os.path.expanduser(g))]
        jobs = [j for j in (self.job(f) for f in sorted(files, key=mtime, reverse=True)[:30]) if j]
        if not jobs:
            return {"state": "idle", "headline": "Nothing has run yet"}
        active = self.activity.check(files)
        # When several run at once, a job that gives results comes before one that doesn't.
        at_once = [j for j in jobs if not j["result"] and jobs[0]["at"] - j["at"] < 300]
        alive = lambda j: self.programs.any(j["proof"], by=j["at"], since=j["at"] - (j["elapsed"] or 86400) - 300) if self.programs else None
        quiet = [j for j in jobs if not j["result"] and alive(j)]   # one that writes nothing now, beside one that has ended
        now = min(at_once, key=lambda j: bool(j["trouble"])) if at_once and not jobs[0]["result"] else quiet[0] if quiet else jobs[0]
        out = {"active": active, "touched": now["at"], "proof": now["proof"], "log": now["file"], "failures": now["failures"], "next": [],
               "recent": [{"at": j["at"], "text": f"{j['title']}: {j['result']}", "result": j["result"]} for j in jobs if j["result"]][:8],
               # For a script's run, which has many logs. What fails again without the features isn't theirs.
               "run_failures": [{**f, "at": j["at"]} for j in jobs if not j["off"] for f in j["failures"]]}
        if now["result"]:
            out.update(state="idle", headline="Nothing running", ended=now["at"], note=f"Last job: {now['title']}. {now['result']}")
        elif (alive(now) if alive(now) is not None else running()) or time.time() - now["at"] < (1800 if WINDOWS else 300):
            out.update(state="working", headline=now["title"], note=now["note"], trouble=now["trouble"])
            if now["elapsed"]:
                out["since"] = now["at"] - now["elapsed"]
            if now["progress"]:
                out["progress"] = now["progress"]
                p = now["progress"]
                if now["elapsed"] and p["done"] > 50:
                    out.update(eta=now["at"] + (p["total"] - p["done"]) * now["elapsed"] / p["done"], eta_note="This step only, from its speed so far")
        else:
            out.update(state="idle", headline="Nothing running", ended=now["at"], note=f"Last job: {now['title']}. Its log stops without a finish line.")
        return out

    def job(self, path):
        real, path = path, path.replace("\\", "/")
        for pattern, title in self.KINDS:
            if m := re.search(pattern, path):
                break
        else:
            return None
        try:
            with open_shared(real) as f:   # the end is enough, and some logs are large
                f.seek(max(0, os.stat(real).st_size - 200_000))
                text = f.read().decode("utf-8", "replace").replace("\r\n", "\n")
        except OSError:
            return None
        j = {"file": os.path.basename(path), "at": mtime(real), "title": title.format(*m.groups()), "note": "", "result": "", "off": "/wt/" in path and path.endswith("-off/log.txt"),
             "proof": TESTS if re.search(r"/(pt|wt)/", path) else f"{BUILD}|{TESTS}", "progress": None, "elapsed": None, "failures": [], "trouble": ""}
        if "/wt/" in path and re.search(r"^\[\d+/\d+\] (?:virtual/[^/]+/)?wpt_internal/", text, re.M):
            j["title"] = f"Running web tests of our own ({m[1]})"
        if j["off"]:
            j["title"] = f"Failed tests again, with the features off ({m[1][:-4]})"
        ends = [e for e in self.END.finditer(text)]
        # A batch, and a one-off's web tests, print finish lines for each part: only the last kind counts for them.
        last = r"== BATCH DONE" if path.endswith("batch.txt") else r"RESULT" if "one-off-" in path else r""
        ends = [e for e in ends if e[1].startswith(last)]
        if ends and re.search(r"(shell-build\d+|-direct|build-baseline)\.log$", path) and re.search(r"^\[\d+/\d+\] ", text[ends[-1].end():], re.M):
            ends = []   # a new build in the same log
        steps = re.findall(r"^\[(\d+)/(\d+)\] (?:(?:(\d+)h)?(?:(\d+)m)?([\d.]+)s [SF] )?", text, re.M)
        if ends:
            j["result"] = "Stopped." if "\n interrupt by signal" in text else self.outcome(ends[-1][1])
        elif steps:
            n, total, h, mi, sec = steps[-1]
            j["progress"] = {"done": int(n), "total": int(total), "unit": "tests" if "/wt/" in path else "build steps"}
            if sec:
                j["elapsed"] = int(h or 0) * 3600 + int(mi or 0) * 60 + float(sec)
        files = re.findall(r"^(ok|FAIL) +(\S+)  +(\d+)/(\d+)$", text, re.M)
        if "/pt/" in path and not ends:
            tried = files + re.findall(r"^(NONE|STOPPED) +(\S+)", text, re.M)   # those ended without any result
            j["note"] = f"{plural(len(files), 'test file')} done"
            if m := re.findall(r"^FILES (\d+)$", text, re.M):
                j["progress"] = {"done": min(len(tried), int(m[-1])), "total": int(m[-1]), "unit": "test files"}
            if len(tried) >= 3 and not files:
                j["trouble"] = f"{plural(len(tried), 'test file has', 'test files have')} ended without a result."
            elif not tried and "FILES " in text:   # a browser that crashes at every start leaves it like this
                quiet = time.time() - self.empty.setdefault(path, j["at"])
                if quiet >= 300:
                    j["trouble"] = f"No test has given a result in {plural(int(quiet / 60), 'minute')}."
        if files or ends:
            self.empty.pop(path, None)
        if m := re.findall(r"^== (\S+) \d\d:", text, re.M):
            j["note"] = f"Step: {m[-1]}"
        if "TESTS START" in text:
            j["note"], j["progress"] = "Built, now testing", None
        j["failures"] = [{"name": n.split("/")[-1], "note": f"Proposal test: {a} of {b} subtests pass."} for ok, n, a, b in files if ok == "FAIL"]
        j["failures"] += [{"name": n.split("/")[-1], "note": f"{'The copy in the patch' if n.startswith('wpt_internal/') else 'Web test'}: failed ({why})."} for n, why in re.findall(r"^\[\d+/\d+\] (\S+) failed unexpectedly \((.*?)\)", text, re.M)]
        ran = {n for n, _ in re.findall(r"^\[(\d+)/(\d+)\] \S+ (?:passed|failed)", text, re.M)} if "/wt/" in path else ()
        if len(ran) >= 20 and len(re.findall(r"^\[\d+/\d+\] \S+ failed unexpectedly", text, re.M)) >= 0.9 * len(ran):
            j["trouble"] = "Nearly every test so far has failed."
        return j

    def outcome(self, line):
        if m := re.match(r"(\d+)/(\d+) subtests passed", line):
            return f"{int(m[1]):,} of {int(m[2]):,} subtests pass."
        if m := re.match(r"(?:SHELL BUILD )?EXIT (\d+)", line):
            return "Finished." if m[1] == "0" else "Ended with errors."
        if m := re.match(r"RESULT (\{.*\})", line):
            try:
                bad = [k for k, ok in json.loads(m[1]).items() if not ok]
            except ValueError:
                bad = []
            return "Failed: " + ", ".join(bad) + "." if bad else "Passed."
        if m := re.match(r"(?:The|(\d+)) tests? ran as expected(?: \(.*?\))?, (\d+) didn't", line):
            bad = int(m[2])
            return f"{bad:,} of {int(m[1] or 1) + bad:,} tests gave another result than expected."
        return line.rstrip(".:") + "." if " ran as expected" in line else "Finished."


SOURCES = {"full-build": FullBuild, "ninja-build": NinjaBuild, "jobs": Jobs}


def standard(work):
    """The logs of every kind of build and test, at the same places below a computer's work folder. The page can then
    show the same work the same way on every computer. Returns (sources, steps)."""
    at = lambda *names: os.path.join(os.path.expanduser(work), *names)
    return [
        {"kind": "full-build", "log": at("full*.log"), "next": at("next-build.txt"), "reruns": [at("*-rerun.log")],
         "repeats": {"log": at("flaky-out", "repeat.log"), "times": at("flaky-out", "progress.log")},
         "speed": [at("incubator-perf-*.log")], "separate": [at("separate-*.log")]},
        {"kind": "ninja-build", "log": at("build-full*.log"), "results": [at("results", "*.txt")]},
        {"kind": "jobs", "logs": [at("logs", "*.log"), at("results", "batch.txt"), at("results", "pt", "*.txt"), at("results", "wt", "*", "log.txt")]},
    ], {"log": at("steps.log"), "plan": at("steps-plan.txt"), "runs": [at("results", "*", "run.txt")], "queue": at("night-speed.log")}


def settle(r, programs):
    """Work whose log has no end is only going on if something proves it: its log still grows, or its programs run.
    Without either for five minutes, or once the computer has restarted, it's over."""
    if r["state"] != "working":
        return r
    grew = r.get("touched") or r.get("active") or 0
    kind = r.get("proof", "")
    if grew >= started_up():
        theirs = lambda: r.get("whole_run") and programs.owners and programs.only_theirs(kind)   # only steps.py's runs do such work now
        if not programs or programs.any(kind, by=grew) is not False and not theirs() or time.time() - max(grew, programs.last_seen(kind, by=grew)) <= 300:
            return r
        why = f"Its log stops at {clock(grew)} without an end, and none of its programs run."
    else:
        why = "It was cut off when the computer restarted or was turned off."
    over = {k: v for k, v in r.items() if k not in WORKING}
    if r.get("error"):
        return {**over, "state": "failed", "headline": "Stopped with an error", "ended": grew or None, "note": f"Last job: {r['headline']}. {r['error']}"}
    return {**over, "state": "idle", "headline": "Nothing running", "ended": grew or None, "note": f"Last job: {r['headline']}. {why}"}


# What only a card with work going on has.
WORKING = ("since", "ran", "after", "later", "rest", "eta_kind", "progress", "part", "steps", "eta", "eta_from", "eta_note", "job", "turn", "trouble", "also", "error", "live", "whole_run", "touched", "proof", "proven", "main")


class Sources:
    """All the kinds of logs that a computer may write. The one with work going on is shown, or else the one that ended last."""

    def __init__(self, cfgs, state, programs=None):
        self.programs = programs
        self.out = next((c["out"] for c in cfgs if c.get("out")), None)
        self.all = [SOURCES[c["kind"]](c, state) for c in cfgs]
        for x in self.all:
            x.programs = programs

    def report(self):
        return max((settle(s.report(), self.programs) for s in self.all), key=lambda r: (r["state"] == "working", bool(r.get("main")), (r.get("active") if r["state"] == "working" else r.get("ended")) or 0))


# ---------------------------------------------------------------- the computer itself

class Processor:
    """How busy the processor was since the last call, in percent."""

    def __init__(self):
        self.last = self.read()

    def read(self):
        try:
            if WINDOWS:
                t = [ctypes.c_uint64() for _ in range(3)]
                ctypes.windll.kernel32.GetSystemTimes(*[ctypes.byref(x) for x in t])
                idle, kernel, user = (x.value for x in t)   # kernel time includes idle time
                return idle, kernel + user
            with open("/proc/stat") as f:
                v = [int(x) for x in f.readline().split()[1:9]]
            return v[3] + v[4], sum(v)
        except (OSError, AttributeError, ValueError):
            return 0, 0

    def percent(self):
        now, (idle0, all0) = self.read(), self.last
        self.last = now
        return round(100 * (1 - (now[0] - idle0) / (now[1] - all0))) if now[1] > all0 else None


class Cost:
    """How long a rented computer has been on this month, for the page's rough cost. Linux only: reads the system
    log's list of starts, which needs no account or key. Remembers it, because the log drops its oldest entries."""

    def __init__(self, cfg, state):
        self.cfg, self.on, self.checked = cfg, state.setdefault("on", {}), 0

    def report(self):
        # Google's billing months start at midnight Pacific time.
        from zoneinfo import ZoneInfo
        now = time.time()
        if now - self.checked > 600:
            out = subprocess.run(["journalctl", "--list-boots", "-o", "json"], capture_output=True, text=True, timeout=20, check=True)
            for b in json.loads(out.stdout):
                start, end = b["first_entry"] / 1e6, b["last_entry"] / 1e6
                old = self.on.get(b["boot_id"], [start, end])
                self.on[b["boot_id"]] = [min(start, old[0]), max(end, old[1])]
            self.checked = now
        with open("/proc/sys/kernel/random/boot_id") as f:
            boot = f.read().strip().replace("-", "")
        month = datetime.fromtimestamp(now, ZoneInfo(self.cfg.get("timezone", "America/Los_Angeles"))).replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        following = (month + timedelta(days=32)).replace(day=1)
        first, created = month.timestamp(), when(self.cfg["created"])
        for key in [k for k, (_, end) in self.on.items() if end < first and k != boot]:
            del self.on[key]
        spans = {k: (start, now if k == boot else end) for k, (start, end) in self.on.items()}
        # Each start is counted at the price of the size that the computer had then.
        prices = {int(n): p for n, p in self.cfg.get("per_hour_by_cpus", {}).items()}
        price = lambda at: prices[size_at(at)] if prices else self.cfg["per_hour_on"]
        used = [(max(0, end - max(start, first)), end) for start, end in spans.values()]
        return {"at": now, "since": spans[boot][0], "from": max(first, created), "until": following.timestamp(),
                "on": sum(t for t, _ in used), "on_cost": sum(t / 3600 * price(end) for t, end in used if t), "per_hour_on": price(now),
                "spans": sorted([start, end, price(end)] for start, end in spans.values()),   # for the cost of one run
                **{k: self.cfg.get(k) for k in ("per_hour_always", "priced", "bill")}}


def note_file(path):
    """An optional hand-written file: "now: ..." and "next: ..." lines, for work that has no log. Ignored after 12 hours.
    What it says goes on now doesn't count after a restart."""
    if not path or time.time() - mtime(os.path.expanduser(path)) > 12 * 3600:
        return {}
    out = {"now": None, "next": [], "at": mtime(os.path.expanduser(path))}
    for line in read_text(os.path.expanduser(path)).splitlines():
        key, _, value = line.partition(":")
        if key.strip().lower() == "now":
            out["now"] = value.strip() if out["at"] >= started_up() else None
        elif key.strip().lower() == "next":
            out["next"].append(value.strip())
    return out


def shows(r, chain, tools):
    """Which programs are those of the work on the card, going by what started them? For Programs.strays()."""
    starts = [x["start"] for x in r.get("steps") or [] if x["state"] == "now" and x.get("start")] if not r.get("recorded") else []
    starts += chain.going if chain else []
    whole = r.get("whole_run") and not r.get("job")
    script = any(x.get("name") for x in r.get("steps") or []) and not whole
    kind = None if script or whole else BUILD if r.get("progress", {}).get("unit") == "build steps" else r.get("proof") or ""

    def claimed(lines):
        names = [known(argv) or "" for _, argv, _ in lines]
        if any(whole_build(argv) for _, argv, _ in lines) or whole and any(re.match("fast-pass", x) for x in names):
            return True
        return kind is not None and any(re.search(kind, x) for x in names if x) or any(tools.step_did(lines, at) is not False for at in starts)
    return claimed


def card(source, chain, live, tools, records=None):
    """What the logs and programs say now."""
    tools.look()
    tools.families = {}
    try:
        tools.owners = records.owners() if records and worker else set()
        r = source.report()
        if not r.pop("live", False) and source.out:
            live.elsewhere = tools.build_folders()
            r = live.add(r, source.out)
        if chain:
            chain.programs = tools
            chain.broke, chain.going = [], []
            r = chain.add(r)
            # Other work, such as a full build or one that was started by hand, doesn't change what the plan still has.
            if "after" not in r:
                r["after"] = chain.upcoming(r.get("whole_run") if r["state"] == "working" else None)
        if records:
            records.programs = tools
            # An older script's step that is long over mustn't look alive because a record's run is at work.
            if worker and r["state"] == "working" and r.get("log") == os.path.basename(chain.log if chain else "") and tools.owners:
                r["alive"] = tools.any(since=r.get("since"), others=True) and tools.mine(began=r.get("since") or 0, others=True) is not False
                unproven(r)
                r.pop("alive", None)
            r = records.add(r)
        # A script's step that failed stays to look at, unless the card says so elsewhere: later steps and other work mustn't hide it.
        if r["state"] == "working" and (more := [x for x in tools.strays(shows(r, chain, tools)) if x not in (r.get("also") or [])]):
            r["also"] = (r.get("also") or []) + more
        listed = {x["label"] for x in r.get("steps") or [] if x["state"] == "failed"} if r["state"] == "working" else set()
        if chain and (broke := [x for x in chain.broke if x["name"] not in listed and not (r.get("note") or "").startswith(f"Last job: {x['name']}. ")]):
            r["failures"] = (r.get("failures") or []) + broke
    except Exception as e:   # a log in an unexpected shape mustn't stop the reports
        r = {"state": "unknown", "headline": "Couldn't read the logs", "note": f"{type(e).__name__}: {e}"}
    # A script's step can be anything, so any of the programs counts.
    script = r["state"] == "working" and r.get("steps") and r.get("progress", {}).get("unit") == "steps" and not r.get("whole_run")
    kind = r.get("proof", "") if r["state"] == "working" and not script else ""
    grew = (r.get("touched") or r.get("active")) if r["state"] == "working" and not r.get("proven") and not script else None
    for key in ("run_failures", "error", "whole_run", "job", "turn", "touched", "proof", "proven", "main"):   # only for the parts of this program
        r.pop(key, None)
    r["alive"] = True if r.pop("recorded", None) else tools.any(kind, by=grew, since=r.get("since") if script else None, others=bool(script))   # the page says so when nothing proves that the work goes on
    return r


def beside(r, tools):
    """Work that none of the logs show."""
    busy = bool(r["alive"]) and tools.busy()
    if r["state"] == "working":
        # Some steps write nothing to their log for a long time. One whose own program runs isn't quiet while that does something, or
        # until the step has taken half as long again as it should.
        # One that only waits has no program at all.
        soon, waits = expected(r)
        if busy or r["alive"] and (tools.cores >= 0.05 or soon) or waits and soon is not False:
            r["active"] = time.time()
        return
    r["unlogged"] = tools.unlogged(r.get("ended"), busy)
    r["busy"] = bool(r["unlogged"])


def expected(r):
    """Should the step that runs still take a while, going by its planned time? Or None without one. And does it only wait?"""
    step = next((x for x in r.get("steps") or [] if x.get("state") == "now" and x.get("start")), None) if (r.get("progress") or {}).get("unit") == "steps" else None
    about = (step or {}).get("about")
    return about and time.time() < step["start"] + 1.5 * about[1], bool(step and re.search(r"(^|: )(\w+ )?((waits?|waiting|pauses?|paused)\b|break($| (for|until|of|at)\b|[,.(]))", step["label"], re.I))


def unproven(r):
    """A script's step has no programs of its own to look for. It's over when its script's note, written later, says that
    nothing runs, or after an hour without any proof, unless it only waits."""
    if r["state"] != "working" or r.get("alive") is not False:
        return
    quiet, hand = time.time() - (r.get("active") or 0), r.get("hand") or {}
    soon, waits = expected(r)
    said = re.match(r"(nothing|none|idle)\b", hand.get("now") or "", re.I) and hand["at"] >= (r.get("active") or 0) - 60
    if said or quiet > 3600 and not soon and not (waits and soon is None):   # until its time is over, the page says that it's quiet
        note = f"Last job: {r['headline']}. " + ("A note written after it says that nothing runs." if said else f"Its log stops at {clock(r.get('active') or 0)} without an end, and no build or test program runs.")
        next_up = [{k: x[k] for k in ("label", "about", "from") if x.get(k)} for x in r.get("steps") or [] if x["state"] == "todo"] + (r.get("after") or [])
        for key in WORKING:
            r.pop(key, None)
        r.update(state="idle", headline="Nothing running", note=note, ended=r.get("active"), after=next_up)


def main():
    cfg = json.loads(read_text(sys.argv[1]))
    state_file = os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "report-state.json")
    try:
        state = json.loads(read_text(state_file) or "{}")
    except ValueError:
        state = {}
    for old in ("learned", "minutes"):   # these mixed a night's quick batches with the ones that had every check
        state.pop(old, None)
    note_size(state, cfg.get("cost", {}).get("cpus_before"))
    sources, steps = cfg.get("source", []), cfg.get("steps")
    sources = sources if isinstance(sources, list) else [sources]
    if cfg.get("work"):
        more, usual = standard(cfg["work"])
        kinds = {x["kind"]: x for x in more}
        sources = [{**kinds.pop(x["kind"], {}), **x} for x in sources] + list(kinds.values())   # what the settings say goes first
        steps = {**usual, **(steps or {})}
    tools = Programs()
    source = Sources(sources, state, tools)
    cpu, live = Processor(), Steps()
    chain = Chain(steps) if steps else None
    records = Records(cfg["work"], steps) if cfg.get("work") else None
    watcher = checker.Watcher(cfg) if checker else None
    cost = Cost(cfg["cost"], state) if cfg.get("cost") else None

    def build():
        r = card(source, chain, live, tools, records)
        r.update(name=cfg["name"], version=VERSION, sent=time.time(), cpu=cpu.percent())
        try:
            r["disk_free"] = shutil.disk_usage(cfg.get("disk", "/")).free
        except OSError:
            pass
        r["hand"] = note_file(cfg.get("note"))
        unproven(r)
        beside(r, tools)
        if watcher:
            try:
                watcher.look(r, tools, started_up(), worker.lives if worker else None)
            except Exception as e:   # the check mustn't stop the reports, but the page says that it doesn't work
                r["doubt"] = [f"The check of this card doesn't work: {type(e).__name__}"]
        else:
            r["doubt"] = ["The check of this card is missing"]
        if cost:
            try:
                r["cost"] = cost.report()
            except Exception as e:   # leave the cost out rather than stop the reports
                print(f"{datetime.now():%F %T} no cost: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
        return r

    def post(r):
        body = json.dumps(r).encode()
        req = urllib.request.Request(cfg["server"] + "/report", body, {"Content-Type": "application/json"})
        # No proxy: the server is on the private network.
        urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=8).read()

    if "--once" in sys.argv:
        time.sleep(0.5)
        print(json.dumps(build(), indent=1))
        return

    def stop(*_):
        try:
            # Only this program is stopped, for an update, when Linux says that it keeps running. Then the computer isn't off.
            try:
                says = subprocess.run(["systemctl", "is-system-running"], capture_output=True, text=True, timeout=3).stdout.strip()
            except (OSError, subprocess.SubprocessError):
                says = ""
            if says not in ("running", "degraded", "starting"):
                post({"name": cfg["name"], "sent": time.time(), "bye": True})
        finally:
            os._exit(0)
    signal.signal(signal.SIGTERM, stop)

    saved = None
    while True:
        r = build()
        text = json.dumps(state)
        try:
            if text != saved:
                with open(state_file + ".new", "w") as f:
                    f.write(text)
                os.replace(state_file + ".new", state_file)
                saved = text
            post(r)
        except Exception as e:   # the dashboard may be off for a while: keep trying
            print(f"{datetime.now():%F %T} couldn't send: {e}", file=sys.stderr, flush=True)
        time.sleep(cfg.get("every", 15))


if __name__ == "__main__":
    main()
