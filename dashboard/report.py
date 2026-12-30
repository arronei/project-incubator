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
VERSION = "2026-12-30.1"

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


def read_text(path, limit=4_000_000):
    try:
        with open_shared(path) as f:
            data = f.read(limit)
    except OSError:
        return ""
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text = data.decode("utf-16", "replace")
    else:
        text = data.decode("utf-8-sig", "replace")
    return text.replace("\r\n", "\n")


def newest(pattern):
    return max(glob(os.path.expanduser(pattern)), key=mtime, default=None)


def mtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0


def when(text):
    """2026-12-25T09:06:42 is this computer's time; with a Z it is UTC. Returns seconds since 1970."""
    if text.endswith("Z"):
        return datetime.fromisoformat(text[:-1] + "+00:00").timestamp()
    return datetime.fromisoformat(text).timestamp()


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


TOOLS = re.compile(rb"siso|ninja|run-tests\.mjs|run_web_tests|content_shell|unittests|one-off\.py|clang")


def running():
    """Is a build or test program running? Only looks at names in /proc, so it always says no on Windows."""
    for f in glob("/proc/[0-9]*/cmdline"):
        try:
            with open(f, "rb") as h:
                if TOOLS.search(h.read(400)):
                    return True
        except OSError:
            pass
    return False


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


class Steps:
    """The live step count of a Chromium build. While it runs, the build program (siso) answers on this computer, at the
    address it leaves in the build folder; "siso ps" asks the same way. This works even when the build prints nothing."""

    def __init__(self):
        self.folder, self.samples, self.moved = None, deque(), 0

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
        self.samples.append((now, done))
        while now - self.samples[0][0] > 1800:
            self.samples.popleft()
        return min(done, total), total

    def left(self, done, total, start):
        """Seconds until the build ends, from its speed over the last half hour, or since its start if that isn't known yet."""
        (t0, d0), (t1, d1) = self.samples[0], self.samples[-1]
        if t1 - t0 < 300:
            t0, d0 = start, 0
        return (total - done) * (t1 - t0) / (d1 - d0) if d1 > d0 and t1 > t0 else None

    def add(self, r, out):
        """Make sure that a running build shows, whichever log it writes. A log that stopped before the build began is
        about something else, so its steps and failures are left out then."""
        for port in sorted(glob(os.path.join(os.path.expanduser(out), "*", ".siso_port")), key=mtime, reverse=True):
            if count := self.read(os.path.dirname(port)):
                break
        else:
            return r
        start = mtime(port)
        if r["state"] != "working" or (r.get("active") or 0) < start - 60:
            r = {"state": "working", "headline": f"Building Chromium in out/{os.path.basename(os.path.dirname(port))}", "since": start,
                 "active": self.moved, "recent": r.get("recent", []), "next": r.get("next", [])}
        elif r.get("progress", {}).get("unit", "build steps") != "build steps":
            return r
        r["progress"] = {"done": count[0], "total": count[1], "unit": "build steps"}
        left = self.left(*count, start)
        if left is not None:
            r.update(eta=time.time() + left, eta_note="This build only, from its speed so far")
        return r


class Chain:
    """Work that a script does one step after the other, such as builds, tests and speed checks. The script adds a line
    to a log when a step starts and ends, and a plan names all the steps in order, so the page can show what is left:

      log    STEP <name> START <time>  and  STEP <name> END rc=<exit code> <time>    (02:39:51Z, or with the date)
      plan   <name> = <what the page calls it>    (one line for each step)

    A step whose text ends in a count, such as "Web tests, 38 patches", gets a bar of its own from the lines that the
    script adds to the log for each one:  RESULT <patch> ...  or  WT <patch> ...
    """

    LINE = re.compile(r"^STEP (.+?) (START|END)\b(.*?)(\d{4}-\d\d-\d\dT)?(\d\d:\d\d:\d\dZ)$", re.M)

    def __init__(self, cfg):
        self.log, self.plan = os.path.expanduser(cfg["log"]), os.path.expanduser(cfg["plan"])
        self.watch = [os.path.expanduser(w) for w in cfg.get("watch", [])]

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
        plan = [[x.strip() for x in line.split("=", 1)] for line in read_text(self.plan).splitlines() if "=" in line and not line.startswith("#")]
        found, limit = [], mtime(self.log) + 60
        for m in reversed(list(self.LINE.finditer(read_text(self.log)))):
            if m[4]:
                at = when(m[4] + m[5])
            else:   # only a time of day: the last one before the line that follows it
                at = when(datetime.fromtimestamp(limit, timezone.utc).strftime("%Y-%m-%dT") + m[5])
                at -= 86400 if at > limit else 0
            limit = at
            found.append((m[1], m[2], m[3], at))
            if plan and (m[1], m[2]) == (plan[0][0], "START"):   # this run began here
                break
        else:
            found = []
        found.reverse()
        names = [name for name, _ in plan]
        begun = [f[0] for f in found if f[1] == "START"]
        again = {name for name in names if 0 < begun.count(name) < names.count(name)}   # planned once more than it ran
        for i in range(len(found) - 1, 0, -1):
            quiet = 3600 if found[i - 1][1] == "END" else 86400   # one that never ended was cut off, or can take long
            if found[i][1] == "START" and found[i][3] - found[i - 1][3] > quiet:
                found = found[i:]
                break
        found = [f for f in found if f[0] not in again]
        ran = {f[0] for f in found}
        # The plan is in order, so what comes before a step that has begun, and didn't run itself, was left out or is from
        # an earlier run. A name that is in the plan twice counts where it comes last.
        first = max((i for i, name in enumerate(names) if name in ran), default=0)
        plan = [x for i, x in enumerate(plan) if x[0] not in names[i + 1:] and (i >= first or x[0] in ran)]
        steps = {name: {"name": name, "label": label, "state": "todo"} for name, label in plan}
        for name, kind, rest, at in found:
            step = steps.setdefault(name, {"name": name, "label": name})
            if kind == "START":
                step.update(state="now", start=at, end=None)
            elif step.get("start"):
                step.update(state="failed" if re.search(r"rc=[1-9]", rest) else "done", end=at)
        return list(steps.values())

    def only_this_run(self, r, begun):
        """Leave out results and failures from before this run, and add how its steps ended."""
        since = begun[0]["start"]
        ended = [{"at": x["end"], "text": f"{x['label']}: " + ("ended with failures" if x["state"] == "failed" else "finished")} for x in begun if x["end"]]
        ours = [e for e in r.get("recent", []) if e["at"] >= since and not e["text"].startswith("Build ")]
        for x, e in zip([x for x in begun if x["end"]], ended):   # a step and its log are one result
            logs = [o for o in ours if o.get("result") and x["start"] <= o["at"] <= x["end"] + 5]
            if logs:
                e["text"] = f"{x['label']}: {max(logs, key=lambda o: o['at'])['result']}"
                ours = [o for o in ours if o not in logs]
        r["recent"] = sorted(ours + ended, key=lambda e: e["at"], reverse=True)[:8]
        r["failures"] = [f for f in r.get("run_failures", r.get("failures", [])) if f.get("at", 0) >= since]

    def add(self, r):
        """Put the steps on the card, and a bar for them unless a build has its own."""
        steps = self.read()
        begun = [x for x in steps if x.get("start")]
        if not begun:
            return r
        now = next((x for x in reversed(begun) if x["state"] == "now"), None)
        left = [x for x in steps if x["state"] == "todo"]
        last = max(x["end"] or x["start"] for x in begun)
        if not now and not (left and time.time() - last < 300):   # finished, or it stopped between two steps
            if r["state"] == "idle" and last > (r.get("ended") or 0):
                end = max(begun, key=lambda x: x["end"] or 0)
                self.only_this_run(r, begun)
                r.update(headline="Nothing running", ended=last,
                         note=f"Last job: {end['label']}. " + ("Ended with failures." if end["state"] == "failed" else "Finished."))
            return r
        if now and time.time() - now["start"] > 86400:
            return r   # it stopped long ago
        if now and now["start"] < started_up():
            return r   # the computer was turned off in the middle of it
        if r["state"] == "working" and r.get("steps") and (r.get("since") or 0) >= begun[0]["start"] - 300:
            return r   # the run's own log says more, such as each batch of tests
        building = r["state"] == "working" and r.get("progress", {}).get("unit") == "build steps"
        r["steps"], r["since"] = steps, now["start"] if now else begun[0]["start"]   # the headline names the step
        r["log"] = os.path.basename(self.log)
        self.only_this_run(r, begun)
        r["active"] = max([r.get("active") or 0, mtime(self.log)] + [mtime(f) for w in self.watch for f in glob(w)])
        if not building:
            for key in ("eta", "eta_note", "ended"):
                r.pop(key, None)
            detail = r["headline"] if r["state"] == "working" and r["headline"].startswith("Testing ") else ""
            if r["state"] == "working" and (p := r.get("progress")) and p["unit"] != "steps":
                detail = f"{p['done']:,} of {p['total']:,} {p['unit']} in this step"
            r.update(state="working", headline=now["label"] if now else "Between steps", note=detail,
                     progress={"done": sum(x["state"] in ("done", "failed") for x in steps), "total": len(steps), "unit": "steps"})
            if part := now and self.within(now):
                r["progress"] = part
                if part["done"] >= 3:
                    r.update(eta=time.time() + (time.time() - now["start"]) / part["done"] * (part["total"] - part["done"]),
                             eta_note="This step only, from its speed so far")
        return r


# ---------------------------------------------------------------- the all-patches build and its test batches

class FullBuild:
    """The full build script's log: build Default, build Asan, then test the patches in batches of ten."""

    PHASES = ["Proposal tests", "Default, feature on", "Default, feature off", "Asan, feature on", "Asan, feature off", "Publish"]
    # Minutes per phase for ten patches and per build, on a 24-core PC. Only used until this computer has its own.
    GUESS = {"Proposal tests": 1.4, "Default, feature on": 9, "Default, feature off": 5, "Asan, feature on": 18,
             "Asan, feature off": 10, "Publish": 1, "Default": 132, "Asan": 203}
    CHECKS = {"works": "its own tests", "memory": "memory safety", "regressions": "Chromium's tests", "review": "security review"}

    def __init__(self, cfg, state):
        self.cfg, self.state, self.activity, self.steps = cfg, state, Activity(), Steps()

    def minutes(self, phase):
        known = self.state.get("minutes", {}).get(phase)
        return sum(known) / len(known) if known else self.GUESS[phase]

    def learn(self, key, phase, minutes):
        """Remember how long a finished phase took, once per run, keeping the last six."""
        done = self.state.setdefault("learned", [])
        if key in done:
            return
        done.append(key)
        del done[:-200]
        times = self.state.setdefault("minutes", {}).setdefault(phase, [])
        times.append(round(minutes, 1))
        del times[:-6]

    def report(self):
        # The run that started last, by the log's own first line: an older log that is touched again doesn't take over.
        runs = [(f, self.parse(read_text(f))) for f in sorted(glob(self.cfg["log"]), key=mtime, reverse=True)[:8]]
        runs = [x for x in runs if x[1]["start"]]   # the others are the build program's own output
        if not runs:
            return {"state": "idle", "headline": "No build log found"}
        log, run = max(runs, key=lambda x: (x[1]["start"] or 0, mtime(x[0])))
        watch = [log] + [p for w in self.cfg.get("watch", []) for p in glob(w)]
        active = self.activity.check(watch)
        jobs = [j for j in self.reruns() + self.repeats() if j["start"] > (run["start"] or 0)]
        last = max(jobs, key=lambda j: j["start"], default=None)
        # A run that was cut off never logs its end. It is over once something else has begun, the computer has
        # restarted, or its log has been still for longer than any step takes.
        building = run["builds"] and not run["builds"][-1]["end"]
        testing = run["batches"] and not run["batches"][-1]["end"]
        quiet = mtime(log)
        if not run["end"] and (last and last["start"] > quiet or self.over(quiet, 6 if building else 3 if testing else 0.5)):
            run["stopped"] = quiet
        for j in jobs:   # a later test of the same patch replaces its result
            names = {p["name"] for p in j["published"]}
            run["published"] = [p for p in run["published"] if p["name"] not in names] + j["published"]
        out = self.describe(run, log, active)
        if last and (run["end"] or run.get("stopped")):
            self.show(out, last, active)
        return out

    def over(self, at, hours):
        """Has work whose last sign of life was then surely ended?"""
        return at < started_up() or time.time() - at > hours * 3600

    def reruns(self):
        """Batches that were tested again outside the full build. Each log has the same lines as the full build's."""
        found = []
        for path in {f for g in self.cfg.get("reruns", []) for f in glob(g)}:
            r = self.parse(read_text(path))
            if not r["batches"] or not r["batches"][-1]["start"]:
                continue
            b, at = r["batches"][-1], mtime(path)
            names = plural(b["size"], "patch", "patches")
            job = {"title": f"Testing {names} again", "start": b["start"], "published": r["published"], "log": os.path.basename(path)}
            if b["end"] or b["error"] or self.over(at, 3):
                job.update(end=b["end"] or at, result="Finished." if b["end"] else "Ended with an error." if b["error"] else "Stopped before its end.")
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
        job = {"title": "Repeating unsteady tests", "start": start, "published": [], "log": os.path.basename(cfg["log"])}
        at = max(mtime(cfg["log"]), start)
        if ended:
            return [{**job, "end": when(ended[0][0]), "result": "Finished." if ended[0][1] == "0" else "Ended with an error."}]
        if self.over(at, 3):
            return [{**job, "end": at, "result": "Stopped before its end."}]
        text = read_text(cfg["log"]) if mtime(cfg["log"]) >= start else ""
        found = list(re.finditer(r"^(\d+) unsteady results to check", text, re.M))
        text = text[found[-1].end():] if found else ""
        turns = re.findall(r"^(\d+) runs each way, \d+ min; still open: (\d+)", text, re.M)
        done, left = turns[-1] if turns else (0, None)
        note = f"{plural(int(left), 'test')} still unclear" if left else f"{plural(int(found[-1][1]), 'result')} to check" if found else ""
        return [{**job, "end": None, "note": note, "progress": {"done": int(done), "total": 300 if int(done) < 300 else 1000, "unit": "runs each way at most"}}]

    def show(self, out, job, active):
        """Put a job from after the full build on the card, in place of the build's own steps."""
        for key in ("steps", "progress", "eta", "eta_note", "ended", "live"):
            out.pop(key, None)
        names = {p["name"] for p in job["published"]}   # the build's other results are on the health page
        out.update(since=job["start"], log=job["log"], failures=[f for f in out["failures"] if f["name"] in names])
        if job["end"]:
            out.update(state="idle", headline="Nothing running", ended=job["end"], note=f"Last job: {job['title']}. {job['result']}")
        else:
            out.update(state="working", headline=job["title"], active=active,
                       **{k: job[k] for k in ("note", "steps", "progress", "eta", "eta_note") if k in job})

    def parse(self, text):
        r = {"start": None, "patches": 0, "commit": "", "dropped": {}, "builds": [], "batches": [], "published": [],
             "skipped": [], "included": [], "end": None, "error": None}
        checks, held, batch = {}, None, None
        for line in text.splitlines():
            line = re.sub(r"\x1b?\[[\d;]*m", "", line).strip()
            m = re.search(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)$", line)
            t = when(m[1]) if m else None
            if line.startswith("=== full build") and t:
                r.update(start=t, dropped={}, builds=[], batches=[], published=[], skipped=[], end=None, error=None)
                batch = None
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
            elif line == "ASan build failed" and r["builds"]:
                r["builds"][-1]["ok"] = False
            elif m := re.match(r"=== next-build patches: (.+)", line):
                r["included"] = m[1].split(",")
            elif m := re.match(r"(?:not published: (\S+) |FAILED (\S+): )", line):
                held = "Its own tests didn't pass, so it isn't published." if m[1] else "Its results couldn't be published."
            elif m := re.match(r"=== skipped \(replacement on next-build\): (.+)", line):
                r["skipped"] += re.split(r"[,\s]+", m[1].strip())
            elif m := re.match(r"=== fast pass: (\d+) patches", line):
                batch = {"size": int(m[1]), "start": t, "end": None, "phases": [["Proposal tests", t]], "testing": None, "error": None}
                r["batches"].append(batch)
            elif batch and (m := re.match(r"proposal tests (\S+) ", line)):
                batch["testing"] = m[1]
            elif batch and (m := re.match(r"=== (Default|Asan) (on|off) ", line)):
                batch["phases"].append([f"{m[1]}, feature {m[2]}", t])
            elif batch and line.startswith("=== timing:"):
                batch["phases"].append(["Publish", None])
            elif m := re.match(r"(works|memory|regressions|review)\s+(True|False)?\s*(.*)", line):
                checks[m[1]] = (m[2], m[3])
            elif m := re.match(r"=== published \[\S+\] (\S+) ", line):
                r["published"].append({"name": m[1], "at": t, "checks": checks, "held": held})
                checks, held = {}, None
            elif line.startswith("=== done") and t:
                # Each batch ends with one; the whole run ends with one more, after the last batch.
                if batch and not batch["end"]:
                    batch["end"] = t
                else:
                    r["end"] = t
            elif re.match(r"(Exception|.*\bthrow\b)", line):
                r["error"] = line[:200]
                if batch:
                    batch["error"] = r["error"]
        # A build ends when the next thing starts.
        marks = [b["start"] for b in r["builds"]] + [b["start"] for b in r["batches"]]
        for b in r["builds"]:
            later = [x for x in marks if x and b["start"] and x > b["start"]]
            if later:
                b["end"] = min(later)
                b["ok"] = b["ok"] is not False
        return r

    def describe(self, r, log, active):
        now = time.time()
        total, done = r["patches"] - len(r["skipped"]), len(r["published"])
        for b in r["builds"]:
            if b["end"] and b["ok"]:
                self.learn(f"{b['name']} {b['start']}", b["name"], (b["end"] - b["start"]) / 60)
        for b in r["batches"]:
            starts = [p for p in b["phases"] if p[1]]
            for (name, s), (_, e) in zip(starts, starts[1:]):
                self.learn(f"{name} {s}", name, (e - s) / 60 * 10 / b["size"])
            if b["end"] and starts:   # publishing has no start time of its own, so it counts with the last phase
                name, s = starts[-1]
                self.learn(f"{name} {s}", name, (b["end"] - s) / 60 * 10 / b["size"])

        steps = []
        for name in ("Default", "Asan"):
            tries = [b for b in r["builds"] if b["name"] == name]
            label = f"Build {name}"
            if not tries:
                steps.append({"label": label, "state": "todo"})
            elif tries[-1]["end"]:
                ok = tries[-1]["ok"]
                steps.append({"label": label, "state": "done" if ok else "failed", "start": tries[-1]["start"], "end": tries[-1]["end"],
                              "note": f"on try {len(tries)}" if len(tries) > 1 else ""})
            else:
                steps.append({"label": label, "state": "now", "start": tries[-1]["start"]})
        size = r["batches"][0]["size"] if r["batches"] else 10
        started = sum(b["size"] for b in r["batches"])
        count = len(r["batches"]) + math.ceil(max(total - started, 0) / size)
        for i in range(count):
            label = f"Test batch {i + 1}"
            if i >= len(r["batches"]):
                steps.append({"label": label, "state": "todo"})
                continue
            b = r["batches"][i]
            phase = b["phases"][-1][0]
            step = {"label": label, "state": "done" if b["end"] else "now", "start": b["start"], "end": b["end"]}
            if not b["end"] and (r.get("stopped") or b is not r["batches"][-1]):
                step.update(state="failed", note="stopped before its end")
            elif not b["end"]:
                step["note"] = phase + (f": {b['testing']}" if phase == "Proposal tests" and b["testing"] else "")
            steps.append(step)

        out = {"since": r["start"], "active": active, "log": os.path.basename(log), "steps": steps,
               "facts": [["Chromium", r["commit"]]], "recent": self.recent(r)}
        out["failures"] = [{"name": n, "note": f"Left out of this build: it {why}."} for n, why in r["dropped"].items()] + self.failures(r)
        if r["skipped"]:
            out["facts"].append(["skipped until the next build:", ", ".join(r["skipped"])])
        building = next((b for b in reversed(r["builds"]) if not b["end"]), None)
        current = r["batches"][-1] if r["batches"] and not r["batches"][-1]["end"] else None
        if total and (r["batches"] or r["end"]):
            out["progress"] = {"done": done, "total": total, "unit": "patches tested"}
        speed = None
        if building and not current and not r["end"] and not r.get("stopped") and self.cfg.get("out"):
            if count_now := self.steps.read(os.path.join(self.cfg["out"], building["name"])):
                out["progress"] = {"done": count_now[0], "total": count_now[1], "unit": "build steps"}
                out["live"] = True
                speed = self.steps.left(*count_now, building["start"])
        if r["end"]:
            bad = len({f["name"] for f in out["failures"]})
            out.update(state="idle", headline=f"Finished the full build of {plural(total, 'patch', 'patches')}", ended=r["end"],
                       note=f"{plural(bad, 'patch', 'patches')} with something to look at." if bad else "Every patch passed.")
        elif r.get("stopped"):
            out.update(state="idle", headline="Nothing running", ended=r["stopped"], note="The full build stopped before its end.")
            out.pop("progress", None)
        elif current:
            out.update(state="working", headline=f"Testing {plural(total, 'patch', 'patches')}, batch {len(r['batches'])} of {count}",
                       note=current["phases"][-1][0])
        elif building:
            out.update(state="working", headline=f"Building {building['name']} with {plural(total, 'patch', 'patches')}")
        elif r["builds"] or r["start"]:
            out.update(state="working", headline="Between steps of the full build")
        if r["error"] and not r["end"]:
            out["failures"].insert(0, {"name": "Error in the log", "note": r["error"]})
        if out["state"] == "working":
            left = self.left(r, building, current, size, now, speed)
            out.update(eta=now + left * 60, eta_note="Builds and tests, estimated from how long earlier steps took")
        out["next"] = self.upcoming(r)
        return out

    def left(self, r, building, current, size, now, speed):
        """Minutes until the last batch is done. speed: seconds left in the current build, when its step count is known."""
        batch = sum(self.minutes(p) for p in self.PHASES[:5])
        left = 0
        if building:
            left += speed / 60 if speed is not None else max(self.minutes(building["name"]) - (now - building["start"]) / 60, 1)
        if not any(b["name"] == "Asan" for b in r["builds"]):
            left += self.minutes("Asan")
        if not r["builds"]:
            left += self.minutes("Default")
        tested = sum(b["size"] for b in r["batches"])
        left += max(r["patches"] - len(r["skipped"]) - tested, 0) / 10 * batch
        if current:
            left += self.batch_left(current, now)
        return left

    def batch_left(self, batch, now):
        """Minutes until this batch is done."""
        if batch["phases"][-1][0] == "Publish":
            return 1
        scale = batch["size"] / 10
        name, start = [p for p in batch["phases"] if p[1]][-1]
        rest = sum(self.minutes(p) for p in self.PHASES[self.PHASES.index(name) + 1:5]) * scale
        return max(self.minutes(name) * scale - (now - start) / 60, 0.5) + rest

    def failures(self, r):
        out = []
        for p in r["published"]:
            bad = [k for k, (ok, _) in p["checks"].items() if ok == "False"]
            if p["held"]:
                out.append({"name": p["name"], "note": p["held"]})
                continue
            if not bad:
                continue
            detail = p["checks"].get("works", ("", ""))[1]
            note = "Failed: " + ", ".join(self.CHECKS[b] for b in bad) + "."
            if m := re.match(r"(\d+)/(\d+) proposal tests", detail):
                note += f" {m[1]} of {m[2]} proposal tests pass"
                extra = re.search(r"web_tests: \d+ tests ran as expected, (\d+) didn't", detail)
                note += f"; {plural(int(extra[1]), 'extra test fails', 'extra tests fail')}." if extra else "."
            out.append({"name": p["name"], "note": note})
        return out

    def recent(self, r):
        ev = [(p["at"], f"{p['name']}: " + ("not published" if p["held"] else "no results in the log" if not p["checks"]
                                            else "passed every check" if all(ok != "False" for ok, _ in p["checks"].values())
                                            else "tested, with failures")) for p in r["published"]]
        ev += [(b["end"], f"Build {b['name']} " + ("finished" if b["ok"] else "failed")) for b in r["builds"] if b["end"]]
        ev += [(b["end"], f"Test batch {i} finished") for i, b in enumerate(r["batches"], 1) if b["end"]]
        return [{"at": t, "text": s} for t, s in sorted(ev, key=lambda e: e[0], reverse=True)[:8]]

    def upcoming(self, r):
        names = []
        path = self.cfg.get("next")
        if path:
            names = [x.strip() for x in read_text(path).splitlines() if x.strip() and not x.startswith("#")]
            names = [n for n in names if n not in r["included"]]
        if not names:
            return []
        return [f"Next full build, adding {plural(len(names), 'waiting patch', 'waiting patches')}: {', '.join(names)}"]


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
        out = {"since": r["start"], "active": active, "log": log, "steps": steps, "failures": failures,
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
             (r"batch\.txt$", "Running a batch of tests"), (r"pt/(.+)\.txt$", "Testing {}"), (r"wt/(.+)/log\.txt$", "Running Chromium's tests ({})")]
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
        now = jobs[0] if jobs[0]["result"] else min(at_once, key=lambda j: bool(j["trouble"]))
        out = {"active": active, "log": now["file"], "failures": now["failures"], "next": [],
               "recent": [{"at": j["at"], "text": f"{j['title']}: {j['result']}", "result": j["result"]} for j in jobs if j["result"]][:8],
               # For a script's run, which has many logs. What fails again without the features isn't theirs.
               "run_failures": [{**f, "at": j["at"]} for j in jobs if not j["off"] for f in j["failures"]]}
        if now["result"]:
            out.update(state="idle", headline="Nothing running", ended=now["at"], note=f"Last job: {now['title']}. {now['result']}")
        elif running() or time.time() - now["at"] < (1800 if WINDOWS else 300):   # running() can't tell on Windows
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
             "progress": None, "elapsed": None, "failures": [], "trouble": ""}
        if "/wt/" in path and re.search(r"^\[\d+/\d+\] (?:virtual/[^/]+/)?wpt_internal/", text, re.M):
            j["title"] = f"Running web tests of our own ({m[1]})"
        if j["off"]:
            j["title"] = f"Failed tests again, with the features off ({m[1][:-4]})"
        ends = [e for e in self.END.finditer(text)]
        # A batch, and a one-off's web tests, print finish lines for each part: only the last kind counts for them.
        last = r"== BATCH DONE" if path.endswith("batch.txt") else r"RESULT" if "one-off-" in path else r""
        ends = [e for e in ends if e[1].startswith(last)]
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
         "repeats": {"log": at("flaky-out", "repeat.log"), "times": at("flaky-out", "progress.log")}},
        {"kind": "ninja-build", "log": at("build-full*.log"), "results": [at("results", "*.txt")]},
        {"kind": "jobs", "logs": [at("logs", "*.log"), at("results", "batch.txt"), at("results", "pt", "*.txt"), at("results", "wt", "*", "log.txt")]},
    ], {"log": at("steps.log"), "plan": at("steps-plan.txt")}


class Sources:
    """All the kinds of logs that a computer may write. The one with work going on is shown, or else the one that ended last."""

    def __init__(self, cfgs, state):
        self.out = next((c["out"] for c in cfgs if c.get("out")), None)
        self.all = [SOURCES[c["kind"]](c, state) for c in cfgs]

    def report(self):
        return max((s.report() for s in self.all), key=lambda r: (r["state"] == "working", (r.get("active") if r["state"] == "working" else r.get("ended")) or 0))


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
        return {"at": now, "since": spans[boot][0], "from": max(first, created), "until": following.timestamp(),
                "on": sum(max(0, end - max(start, first)) for start, end in spans.values()),
                **{k: self.cfg.get(k) for k in ("per_hour_on", "per_hour_always", "priced", "bill")}}


def note_file(path):
    """An optional hand-written file: "now: ..." and "next: ..." lines, for work that has no log. Ignored after 12 hours."""
    if not path or time.time() - mtime(os.path.expanduser(path)) > 12 * 3600:
        return {}
    out = {"now": None, "next": [], "at": mtime(os.path.expanduser(path))}
    for line in read_text(os.path.expanduser(path)).splitlines():
        key, _, value = line.partition(":")
        if key.strip().lower() == "now":
            out["now"] = value.strip()
        elif key.strip().lower() == "next":
            out["next"].append(value.strip())
    return out


def main():
    cfg = json.loads(read_text(sys.argv[1]))
    state_file = os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "report-state.json")
    try:
        state = json.loads(read_text(state_file) or "{}")
    except ValueError:
        state = {}
    sources, steps = cfg.get("source", []), cfg.get("steps")
    sources = sources if isinstance(sources, list) else [sources]
    if cfg.get("work"):
        more, usual = standard(cfg["work"])
        sources = sources + [x for x in more if x["kind"] not in {y["kind"] for y in sources}]
        steps = steps or usual
    source = Sources(sources, state)
    cpu, live = Processor(), Steps()
    chain = Chain(steps) if steps else None
    cost = Cost(cfg["cost"], state) if cfg.get("cost") else None

    def build():
        try:
            r = source.report()
            if not r.pop("live", False) and source.out:
                r = live.add(r, source.out)
            if chain:
                r = chain.add(r)
        except Exception as e:   # a log in an unexpected shape mustn't stop the reports
            r = {"state": "unknown", "headline": "Couldn't read the logs", "note": f"{type(e).__name__}: {e}"}
        r.pop("run_failures", None)
        r.update(name=cfg["name"], version=VERSION, sent=time.time(), cpu=cpu.percent())
        # A build or test program that keeps at least half a core in use, so one that got stuck doesn't count.
        busy = (r["cpu"] or 0) >= 50 / (os.cpu_count() or 1) and running()
        if r["state"] == "working":
            if busy:   # some steps write nothing to their log for a long time
                r["active"] = time.time()
        else:
            r["busy"] = busy   # work that none of the logs show
        try:
            r["disk_free"] = shutil.disk_usage(cfg.get("disk", "/")).free
        except OSError:
            pass
        r["hand"] = note_file(cfg.get("note"))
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
