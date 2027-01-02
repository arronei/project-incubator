#!/usr/bin/env python3
"""Tests that the private status page's cards are right, stay right when something goes wrong, and say so when they aren't:

  python3 tools/test-status-page-days.py

- Whole days of real work (tools/status-page-days/) are played again: at every start and end and in between, the card has to show what ran
  then, going by the whole log, and the card's own check (dashboard/check.py) has to agree.
- Every kind of mistake that a card had before is put into it, and the check has to find it.
- steps.py refuses bad plans, and its record is right when work fails, is stopped or is killed.
- Files that are missing, cut off or damaged, restarts, an older reporter, midnight, and days of running.

test-status-page.py has the many kinds of logs. test-status-page-view.js looks at the page in a browser. Linux only.
"""
import atexit
import faulthandler
import json
import os
import random
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import types
import urllib.error
import urllib.request
from datetime import datetime, timezone

os.environ["TZ"] = "America/Los_Angeles"
time.tzset()
sys.dont_write_bytecode = True
faulthandler.dump_traceback_later(40 if os.environ.get("FIRST") else 150, exit=True)   # it says where it hangs
TOOLS = os.path.dirname(os.path.abspath(__file__))
HERE = os.environ.get("STATUS_PAGE_DIR") or os.path.join(TOOLS, "..", "dashboard")   # another folder: test-status-page-tests.py breaks a copy
DAYS = os.path.join(TOOLS, "status-page-days")
sys.path.insert(0, HERE)
import report as R
import steps as S
import check as C

clock = types.SimpleNamespace(now=0)
fake = types.SimpleNamespace(time=lambda: clock.now, sleep=lambda s: None)
R.time = C.time = fake
booted = [0]
R.started_up = lambda: booted[0]
bad = count = 0


def check(what, got, want=True):
    global bad, count
    count += 1
    if got != want:
        bad += 1
        if os.environ.get("FIRST"):   # test-status-page-tests.py only asks whether something fails
            print(f"FAILED {what}", flush=True)
            sys.exit(1)
        if bad <= 25:
            print(f"FAILED {what}\n   got  {got!r}\n   want {want!r}", flush=True)


def put(folder, name, text, at=None):
    path = os.path.join(folder, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text if isinstance(text, str) else json.dumps(text))
    if at:
        os.utime(path, (at, at))
    return path


class NoTools:
    """Programs as Linux or Windows would list them."""
    def __init__(self, programs=(), cores=0.0):
        self.p = R.Programs()
        self.p.now, self.p.cores = {i: (n, s, 1.0) for i, (n, s) in enumerate(programs)}, cores
        self.p.line_up = lambda pid: []
        self.p.look = lambda: None


def card(folder, programs=(), cores=0.0, state=None):
    """The card that the reporter would send, and the check's view of it."""
    tools = NoTools(programs, cores).p
    sources, steps = R.standard(folder)
    r = R.card(R.Sources(sources, {} if state is None else state, tools), R.Chain(steps), R.Steps(), tools, R.Records(folder, steps))
    r.update(name="One", hand=R.note_file(os.path.join(folder, "status-note.txt")))
    R.unproven(r)
    R.beside(r, tools)
    return r, C.differences(r, folder, tools.now, tools.cores, booted[0], alive=S.lives)


def read(name):
    with open(os.path.join(DAYS, name), encoding="utf-8") as f:
        return f.read()


utc = lambda text: datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
pacific = lambda text: datetime.fromisoformat(text).timestamp()
kinds = lambda found: sorted({k for k, _ in found})

# ---------------------------------------------------------------- accuracy: whole days again


def spans(log):
    """What ran from when to when, going by the whole log: [name, start, end, rest]. This is what is known to have run."""
    out = []
    for m in re.finditer(r"^STEP (.+?) (START|END)(.*) (\d{4}-\S+Z)$", log, re.M):
        if m[2] == "START":
            out.append([m[1], utc(m[4]), None, ""])
        elif x := next((x for x in reversed(out) if x[0] == m[1] and not x[2]), None):
            x[2], x[3] = utc(m[4]), m[3]
    return out


def play(day, from_, to, plan_at, each=(15, 400, 1500)):
    """Looks at the card after each line of the day's steps log. plan_at: the plan as it was after a line, from the names begun by then."""
    log, looks = read(f"{day}-steps.log.txt"), 0
    known, lines = spans(log), [x for x in log.splitlines(True) if x.startswith("STEP")]
    times = [utc(x.split()[-1]) if re.search(r"Z$", x.strip()) else None for x in lines]
    for i, t in enumerate(times):
        if not t or not utc(from_) <= t <= utc(to):
            continue
        following = next((x for x in times[i + 1:] if x), t + 3000)
        for wait in each:
            now = clock.now = t + wait
            if now >= following:
                continue
            runs = [x for x in known if x[1] <= now and (not x[2] or x[2] > now)]
            begun = [x[0] for x in known if x[1] <= now]
            with tempfile.TemporaryDirectory() as folder:
                plan = plan_at(begun)
                put(folder, "steps.log", "".join(lines[:i + 1]), t)
                put(folder, "steps-plan.txt", plan, min(t, now) - 30)
                # Each step that runs has a program, as it had that day.
                r, found = card(folder, [("run_benchmark", x[1] + 3) for x in runs], 0.3 if runs else 0)
            looks += 1
            at = f"{day}, {datetime.fromtimestamp(now):%b %d %H:%M:%S}"
            labels = dict(x[:2] for x in C.plan_lines_of(plan))
            want = {labels.get(x[0], x[0]) for x in runs}
            shown = [x for x in r.get("steps") or [] if x["state"] == "now"]
            if runs:
                check(f"{at}: it works", r["state"], "working")
                check(f"{at}: the steps that run", {x["label"] for x in shown}, want)
                check(f"{at}: the headline is one of them", r["headline"] in want)
                check(f"{at}: their starts", {x["start"] for x in shown}, {x[1] for x in runs})
                check(f"{at}: it isn't called quiet", now - r["active"] < 1200)
                ours = {x["name"]: x for x in r["steps"]}
                for name, x in ours.items():   # what the list says about the other steps
                    last = next((y for y in reversed(known) if y[0] == name and y[1] <= now), None)
                    if x["state"] == "done":
                        check(f"{at}: {name} is done", bool(last and last[2] and last[2] <= now and "rc=0" in last[3]))
                    if x["state"] == "todo":
                        check(f"{at}: {name} is still to come", not last or "rc=0" not in last[3] or last[1] < (r["ran"] or [0])[0])
            elif now - t > 300:
                check(f"{at}: nothing runs", r["state"], "idle")
            check(f"{at}: the check agrees", [x for x in found if not x[1].startswith("The step that runs isn't in the plan") or runs and runs[-1][0] in labels], [])
    return looks


def lines_of(text):
    """(name, label) of a plan's steps, in the plainest way."""
    out = []
    for line in text.splitlines():
        if "=" in line and not line.startswith("#"):
            name, label = line.split("=", 1)
            out.append((name.strip(), re.sub(r" ~[\d.]+ (h|min)( \d+ min)?$", "", label.strip())))
    return out


C.plan_lines_of = lines_of


def growing(day, ahead):
    """A plan that is written while the work goes on: the lines up to the last step that began, and the next ones."""
    lines = [x for x in read(f"{day}-plan.txt").splitlines() if not x.startswith("# after")]
    after = [x for x in read(f"{day}-plan.txt").splitlines() if x.startswith("# after")]

    def at(begun):
        upto = -1
        for i, x in enumerate(lines):   # a name can be there again further down, for a later time
            name = x.split(" =")[0]
            if begun.count(name) >= sum(y.split(" =")[0] == name for y in lines[:i + 1]):
                upto = i
        return "\n".join(lines[:upto + 1 + ahead] + after) + "\n"
    return at


if "play" not in os.environ.get("SKIP", ""):
    n = play("a", "2026-12-27T01:00:00Z", "2027-01-02T00:36:00Z", growing("a", 0))
    n += play("b", "2026-12-31T20:00:00Z", "2027-01-01T12:00:00Z", lambda begun: "")
    whole = read("b-plan.txt")
    n += play("b", "2027-01-01T15:17:00Z", "2027-01-02T05:55:00Z", lambda begun: whole)
    check("days: enough moments", n > 300)
    print(f"{n} moments of 6 days played", flush=True)
def play_full():
    """The full build of a night, cut off after each of its lines, beside the same computer's steps log and plan."""
    name = "a-full-20270101-180003.log"
    lines, looks, steps, plan = read(name + ".txt").splitlines(True), 0, read("a-steps.log.txt"), read("a-plan.txt")
    after = [x.split(": ", 1)[1] for x in plan.splitlines() if x.startswith("# after")]
    for i, line in enumerate(lines):
        m = re.search(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)$", line.strip())
        following = next((re.search(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)$", x.strip()) for x in lines[i + 1:] if re.search(r"\dT\d\d:\d\d:\d\d$", x.strip())), None)
        for wait in (5, 1500) if m else ():
            clock.now = pacific(m[1]) + wait
            if wait > 5 and following and clock.now >= pacific(following[1]):
                continue
            with tempfile.TemporaryDirectory() as folder:
                put(folder, name[2:], "".join(lines[:i + 1]), clock.now - wait)
                put(folder, "steps.log", steps, utc("2027-01-02T00:36:09Z"))
                put(folder, "steps-plan.txt", plan, pacific("2027-01-01T17:30:00"))
                r, found = card(folder, [("run-full3.ps1", pacific("2027-01-01T18:00:03"))], 3)
            looks += 1
            so_far, at = "".join(lines[:i + 1]), f"full build, {m[1]}, {wait} s later"
            mark = re.findall(r"^=== (build \w+|fast pass|stack|full build)", so_far, re.M)[-1]
            check(f"{at}: it works", r["state"], "working")
            check(f"{at}: what it does", r["headline"].split(" ")[0] in {"build": ("Building", "Between"), "fast": ("Testing", "Between"), "stack": ("Preparing",), "full": ("Preparing",)}[mark.split()[0]], True)
            if mark.startswith("build"):
                check(f"{at}: which build", mark.split()[1] in r["headline"])
            tested = len(re.findall(r"^=== published", so_far, re.M))
            if tested:
                check(f"{at}: how many patches are tested", (r["progress"]["done"], r["progress"]["total"]), (tested, 66))
            check(f"{at}: what comes after it", [x["label"] for x in r["after"]], after)
            check(f"{at}: the check agrees", found, [])
    return looks


if "play" not in os.environ.get("SKIP", ""):
    check("the full build: enough moments", play_full() > 40)

# ---------------------------------------------------------------- the mistakes that cards had, each one put into a right card

T0 = pacific("2027-01-01T20:00:00")
LOG = "STEP one START 2027-01-02T02:00:00Z\nSTEP one END rc=0 2027-01-02T03:00:00Z\nSTEP two START 2027-01-02T03:00:05Z\n"
PLAN = "one = First check ~60 min\ntwo = Second check ~90 min\nthree = Third check ~30 min\n# new run: Trial of a test\ntrial = Trial ~60 min\n# after: Nightly run at 3:00 AM\n"


def small(log=LOG, plan=PLAN, programs=(("run_benchmark", T0 - 3595),), cores=0.3, at=T0, more=None, break_=None):
    clock.now = at
    with tempfile.TemporaryDirectory() as folder:
        times = re.findall(r" (\d{4}-\S+Z)$", log, re.M)
        put(folder, "steps.log", log, utc(times[-1]) if times else at)
        put(folder, "steps-plan.txt", plan, at - 7200)
        for name, text in (more or {}).items():
            put(folder, name, text, at - 20)
        r, found = card(folder, programs, cores)
        if break_:
            r = json.loads(json.dumps(r))
            break_(r)
            tools = NoTools(programs, cores).p
            found = C.differences(r, folder, tools.now, cores, booted[0], watch=[os.path.join(folder, "speed", "*")], alive=S.lives)
    return r, found


r, found = small()
check("a right card", (r["state"], r["headline"], r["progress"]["done"], r["progress"]["total"], [x["label"] for x in r["after"]]), ("working", "Second check", 1, 3, ["Trial of a test", "Nightly run at 3:00 AM"]))
check("a right card: no difference", found, [])


def gone_idle(r):
    r.update(state="idle", headline="Nothing running")


def with_step(name, **to):
    return lambda r: next(x for x in r["steps"] if x["name"] == name).update(to)


def swap(r):   # the card is one step behind
    with_step("one", state="now", end=None)(r), with_step("two", state="todo", start=None)(r)
    r.update(headline="First check")
    r["progress"]["done"] = 0


for what, kind, change in [
    ("it says idle while a step runs", "idle", gone_idle),
    ("it shows the step before", "step", swap),
    ("a step that has ended still runs", "ended", with_step("one", state="now")),
    ("the step's start is another one's", "since", with_step("two", start=T0 - 9000)),
    ("92 hours: a start that can't be", "times", with_step("two", start=T0 + 9000)),
    ("the count isn't the list's", "count", lambda r: r["progress"].update(done=2)),
    ("the count stays at 0 (the bar)", "count", lambda r: r["progress"].update(done=0)),
    ("“Up next” is empty", "after", lambda r: r.update(after=[])),
    ("“Up next” has lost the next run", "after", lambda r: r["after"].pop(0)),
    ("the plan's last line is left out", "after", lambda r: r["after"].pop()),
    ("a step to come is missing", "missing", lambda r: (r["steps"].pop(), r["progress"].update(total=2))),
    ("a step without a text", "label", with_step("three", label="Speed check: ")),
    ("a step twice", "twice", lambda r: (r["steps"].append({**r["steps"][-1]}), r["progress"].update(total=4))),
    ("it has run, and is shown as waiting", "done", with_step("one", state="todo")),
    ("gone quiet while its program works", "quiet", lambda r: r.update(active=T0 - 1300)),
    ("an end in two years", "times", lambda r: r["part"].update(eta=T0 + 9e7)),
]:
    check(f"found: {what}", kind in kinds(small(break_=change)[1]))
check("found: the file of a step that should wait grows", "done" in kinds(small(more={"speed/three.load.jsonl": "{}"}, break_=lambda r: None)[1]))
check("found: programs run beside an idle card", kinds(small(log="", plan="", programs=[("siso", T0 - 900)], cores=3, break_=lambda r: r.update(busy=False, unlogged=[]))[1]), ["idle"])
r, found = small(log=LOG.replace("STEP two START", "STEP perf- START"), plan=PLAN + "perf- = Speed check:  ~ min\nperf- = Speed check:  ~ min\n")
check("found: a loop that had no names", "label" in kinds(found))
r, found = small(log=LOG.replace("STEP two", "STEP new"))
check("found: a step that the plan doesn't have", kinds(found), ["plan"])

FULL = "=== full build 2027-01-01T18:00:04\n=== stack 20 patches on 0123456789 (attempt 1) 2027-01-01T18:02:00\n=== build Default 2027-01-01T18:04:00\n=== build Asan 2027-01-01T19:00:00\n=== fast pass: 10 patches 2027-01-01T19:30:00\n" \
    "=== published [1/20] aa 2027-01-01T19:58:00\n=== published [2/20] bb 2027-01-01T19:59:00\n"
# ---- what independent reviewers found on January 1, each one as they ran it
END1 = "STEP one START 2027-01-02T02:00:00Z\nSTEP one END rc={} 2027-01-02T02:30:00Z\nSTEP two START 2027-01-02T02:30:05Z\n"
for rc in ("1", "9", "10", "137", "255", "-1", "-9", ""):
    check(f"exit code {rc}: not done", small(log=END1.format(rc))[0]["steps"][0]["state"], "failed")
at = lambda text: pacific("2027-01-01T" + text)
gone = lambda log, when_, plan=PLAN, **more: small(log=log, plan=plan, programs=(), cores=0, at=at(when_), **more)
labels = lambda r: [x["label"] for x in r.get("after") or []]
r, found = gone(END1.format("0")[:END1.index("STEP two") - 1], "18:34:10")
check("four minutes between two steps", (r["state"], [x["state"] for x in r["steps"]], found), ("working", ["done", "todo", "todo"], []))
r, found = gone(END1.format("0")[:END1.index("STEP two") - 1], "18:50:00")
check("nothing runs any more: what was planned isn't lost", (r["state"], labels(r), found), ("idle", ["Second check", "Third check", "Trial of a test", "Nightly run at 3:00 AM"], []))
check("nothing runs any more, and it's lost: found", "after" in kinds(small(log=END1[:END1.index("STEP two")].format("0"), programs=(), cores=0, at=at("18:50:00"), break_=lambda r: r.update(after=r["after"][1:]))[1]))
WAITS = "one = First check ~30 min\ntwo = Second check from 10 PM ~45 min\nthree = Third check ~60 min\n"
r, found = gone(END1.format("0")[:END1.index("STEP two") - 1], "19:00:00", WAITS)
check("waiting for 10 PM", (r["state"], labels(r), r["after"][0]["from"], found), ("idle", ["Second check", "Third check"], at("22:00:00"), []))
r, found = gone(END1.format("0").replace("02:30:05Z", "06:00:00Z"), "22:10:00", WAITS)
check("the step before the wait stays", [x["state"] for x in r["steps"]], ["done", "now", "todo"])
r, found = gone("STEP one START 2027-01-02T02:00:00Z\n", "19:10:00", "one = Copy a build to another disk ~180 min\ntwo = Second check ~5 min\n")
check("a step without a program that we know isn't over before its time", (r["state"], len(r["steps"])), ("working", 2))
r, found = gone("STEP one START 2027-01-02T02:00:00Z\n", "23:10:00", "one = Copy a build to another disk ~180 min\ntwo = Second check ~5 min\n")
check("long after its time it is, and the next step isn't lost", (r["state"], labels(r)), ("idle", ["Second check"]))
for label in ("Waits for the 3 PM backup", "Waiting for a build", "Backup pause until 3 PM"):
    r, found = gone("STEP one START 2027-01-02T02:00:00Z\n", "19:20:00", f"one = {label} ~100 min\ntwo = Second check ~5 min\n")
    check(f"{label}: it isn't quiet", (r["state"], clock.now - r["active"] < 60, found), ("working", True, []))
B = read("b-plan.txt")
log = "".join(x for x in read("b-steps.log.txt").splitlines(True) if x.strip().endswith("Z") and x.split()[-1] <= "2027-01-01T21:33:00Z" and x.startswith("STEP"))
clock.now = pacific("2027-01-01T13:34:00")
with tempfile.TemporaryDirectory() as folder:
    put(folder, "steps.log", log, clock.now - 90), put(folder, "steps-plan.txt", B, clock.now - 3600)
    r, found = card(folder, [("siso", clock.now - 90)], 3)
check("the last run of a plan goes first", (r["headline"], labels(r), found), ("Rest of the build", ["Move our files", "Try a faster browser", "Speed checks"], []))
WAITING = {"format": 1, "id": "20270101-170000-later", "name": "Later run", "only_here": None, "until": None, "then": ["Turns off"], "made": T0 - 10800, "begun": None, "ended": None,
           "steps": [{"name": "x", "label": "Something later", "minutes": 30, "from": None, "state": "todo"}]}
later = {"steps/20270101-170000-later.json": WAITING}
for what, more in (("an older script's step", {}), ("a full build", dict(log="", plan="", programs=[("run-full3.ps1", T0 - 7200)], cores=5, more={"full-20270101-180003.log": FULL})), ("nothing", dict(log="", plan="", programs=(), cores=0)),
                   ("nothing, after older work", dict(log=END1[:END1.index("STEP two")].format("0"), programs=(), cores=0))):
    r, found = small(**{**more, "more": {**more.get("more", {}), **later}})
    check(f"a run that waits, beside {what}", ("Later run" in labels(r), found), (True, []))
    check(f"a run that waits, beside {what}, left out: found", "after" in kinds(small(**{**more, "more": {**more.get("more", {}), **later}}, break_=lambda r: r.update(after=[x for x in r["after"] if x["label"] != "Later run"]))[1]))
r, found = small(at=T0 + 50000, programs=[("run_benchmark", T0 - 3595)], plan=PLAN.replace("~90 min", "~900 min"), break_=lambda r: r["after"].pop())
check("a plan of yesterday still counts while its work goes on", "after" in kinds(found))
r, found = small(more={"flaky-out/x": ""}, plan="one = First check\nsame = Same\ntwo = Second check\none = First check again\n")
check("a name that comes again is no false alarm", (r["steps"][-1]["label"], found), ("First check again", []))
r, found = gone("STEP one START 2027-01-02T02:00:00Z\nSTEP one END rc=0 2027-01-02T02:30:00Z\n", "19:00:00", "one = Speed check:  ~ min\n")
check("a note without its text", "label" in kinds(found))

for what, kind, change in [("fewer patches than its log", "count", lambda r: r["progress"].update(done=0)), ("building while it tests", "step", lambda r: r.update(headline="Building Asan with 20 patches")),
                           ("idle during a full build", "idle", gone_idle), ("what comes after it", "after", lambda r: r.pop("after"))]:
    f = dict(log="", programs=[("run-full3.ps1", T0 - 7200)], cores=5, more={"full-20270101-180003.log": FULL})
    check(f"full build, right: {what}", small(**f)[1], [])
    check(f"full build, found: {what}", kind in kinds(small(**f, break_=change)[1]))

# January 1, in the evening: the three wrong cards of one night.
quiet = small(at=T0 + 3000, programs=[("run_benchmark", T0 - 3590)], cores=0.01)[0]   # its output goes to a file that the reporter doesn't know
check("that night: a speed check isn't quiet", clock.now - quiet["active"] < 300)
stuck = small(at=T0 + 9000, programs=[("run_benchmark", T0 - 3590)], cores=0.0)[0]
check("one that does nothing, long after its time, is", clock.now - stuck["active"] > 1200)
clock.now = pacific("2027-01-01T22:19:00")
log = read("b-steps.log.txt")
with tempfile.TemporaryDirectory() as folder:
    put(folder, "steps.log", log, utc("2027-01-02T05:50:23Z"))
    put(folder, "steps-plan.txt", read("b-plan.txt"), clock.now - 60)
    r, found = card(folder, [("run_benchmark", utc("2027-01-02T05:50:25Z"))], 0.3)
check("that night: the steps of the run", (r["headline"], r["progress"]["done"], r["progress"]["total"]), ("hidden-visually: speed check", 2, 9))
check("that night: “Up next”", [x["label"] for x in r["after"]], ["Extra: A build for quick fixes"])


# A break of hours inside a run that the plan names: what ran before it stays in the list.
r, found = small(log="STEP one START 2027-01-01T22:00:00Z\nSTEP one END rc=0 2027-01-01T23:00:00Z\nSTEP two START 2027-01-02T03:00:05Z\n", plan="# new run: Checks\n" + PLAN)
check("a break inside a run", ([x["state"] for x in r["steps"]], r["ran"][0], found), (["done", "now", "todo"], utc("2027-01-01T22:00:00Z"), []))


# ---- what the third round of reviewers found
def line(name, start, end=None, rc="0"):   # times of January 1, or "2 08:00" for January 2
    z = lambda t: datetime.fromtimestamp(pacific(f"2027-01-0{t[0]}T{t[2:]}:00" if t[1] == " " else f"2027-01-01T{t}:00"), timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return [(z(start), f"STEP {name} START {z(start)}\n")] + ([(z(end), f"STEP {name} END rc={rc} {z(end)}\n")] if end else [])


logged = lambda *steps: "".join(x for _, x in sorted((x for y in steps for x in y), key=lambda x: x[0]))
bench = lambda t: [("run_benchmark", at(t + ":03"))]
TURNS = "# new run: Speed checks\ns1 = Check A ~60 min\ns2 = Check B ~60 min\ns3 = Check C ~60 min\ns4 = Check D ~60 min\n# new run: Quick fix build\nq = Build the fix ~60 min\n"
turns = logged(line("s1", "10:00", "11:00"), line("s2", "11:00", "12:00"), line("q", "12:10"))
r, found = small(log=turns, plan=TURNS, programs=[("siso", at("12:10:02"))], cores=3, at=at("12:30:00"))
check("a run that another one interrupted", ([x["label"] for x in r["steps"]], labels(r), r["after"][0]["about"], found), (["Build the fix"], ["Speed checks"], [7200, 7200], []))
check("and it's lost: found", "after" in kinds(small(log=turns, plan=TURNS, programs=[("siso", at("12:10:02"))], cores=3, at=at("12:30:00"), break_=lambda r: r.update(after=[]))[1]))
r, found = small(log=logged(line("q", "12:10", "12:40"), line("q2", "12:40")), plan="a = First ~10 min\nb = Second ~10 min\n# new run: Quick fix build\nq = Build the fix ~30 min\nq2 = Try it ~30 min\n", programs=bench("12:40"), at=at("12:50:00"))
check("an unnamed first run that hasn't begun", ([x["label"] for x in r["steps"]], labels(r), found), (["Build the fix", "Try it"], ["First", "Second"], []))
r, found = small(log=logged(line("s1", "10:00", "11:00"), line("s3", "11:00", "12:00"), line("s4", "12:00", "12:09"), line("q", "12:10")), plan=TURNS, programs=[("siso", at("12:10:02"))], cores=3, at=at("12:30:00"))
check("a step that an earlier run left out doesn't come back", (labels(r), found), ([], []))
BIG = "# new run: Checks\nx = Check X ~60 min\ny = Check Y ~60 min\n# new run: Big build\ne = Build it all ~20 h\nf = Try it ~60 min\n"
r, found = small(log=logged(line("e", "07:40"), line("x", "08:00")), plan=BIG, programs=[("siso", at("07:40:02")), ("run_benchmark", at("08:00:02"))], cores=8, at=at("08:10:00"))
check("a longer step from before the plan's first", ([(x["label"], x["state"]) for x in r["steps"]], labels(r), found), ([("Check X", "now"), ("Check Y", "todo"), ("Build it all", "now")], ["Try it"], []))
r, found = small(log=logged(line("e", "07:40"), line("x", "08:00")), plan=BIG, programs=bench("08:00"), at=at("08:10:00"))
check("one that was killed isn't", ([x["label"] for x in r["steps"]], labels(r)), (["Check X", "Check Y"], ["Big build"]))
night = dict(programs=[("run-full3.ps1", T0 - 7200), ("run_benchmark", at("19:30:02"))], cores=5, more={"full-20270101-180003.log": FULL})
r, found = small(log=logged(line("one", "19:30")), **night)
check("a step beside a full build", (r["also"], labels(r), found), (["First check"], ["Second check", "Third check", "Trial of a test", "Nightly run at 3:00 AM"], []))
check("and it's lost: found", "step" in kinds(small(log=logged(line("one", "19:30")), **night, break_=lambda r: r.pop("also"))[1]))
check("what the plan has is lost beside a full build: found", "after" in kinds(small(log=logged(line("one", "19:30")), **night, break_=lambda r: r["after"].pop(0))[1]))
r, found = small(log=logged(line("one", "19:30"), line("two", "19:31")), **night)
check("and a record's step there too", sorted(small(log=logged(line("one", "19:30")), **{**night, "more": {**night["more"], "steps/20270101-193500-own.json": {**WAITING, "id": "20270101-193500-own", "name": "Own", "then": [], "begun": T0 - 60, "owner": S.me(),
      "steps": [{"name": "x", "label": "By a record", "minutes": 30, "from": None, "state": "now", "start": T0 - 60, "end": None}]}}})[0]["also"]), ["By a record", "First check"])
r, found = gone(logged(line("one", "10:00")), "10:07:00", "one = Tests of our own scripts ~22 min\n")
r2 = small(log=logged(line("one", "10:00")), plan="one = Tests of our own scripts ~22 min\n", programs=[("test-nightly.ps1", at("10:00:02"))], cores=0, at=at("10:07:00"))[0]
check("our own test scripts are work", ([R.known(["pwsh", "-File", f"tools/{x}"]) for x in ("test-nightly.ps1", "test-status-page.py", "testing.ps1")], clock.now - r2["active"]), (["test-nightly.ps1", "test-status-page.py", None], 0))
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "steps.log", logged(line("one", "09:00", "10:00")), at("10:00:00"))
    put(folder, "steps-plan.txt", PLAN.replace("at 3:00 AM", "of Sunday"), pacific("2026-12-31T19:00:00"))
    put(folder, "full-20270101-180003.log", FULL, T0 - 20)
    r, found = card(folder, [("run-full3.ps1", T0 - 7200)], 5)
check("a plan that was a day old only after the full build began", labels(r)[-1], "Nightly run of Sunday")
TWICE = "a = Build ~600 min\nb = Speed from 12:30 AM ~60 min\nc = Speed again from 6 AM ~30 min\n"
for t in ("12:00", "23:00"):
    r, found = small(log=logged(line("a", "09:00")), plan=TWICE, programs=[("siso", at("09:00:02"))], cores=3, at=at(t + ":00"))
    check(f"two times of day in one night, {t}", [x.get("from") for x in r["steps"]], [None, pacific("2027-01-02T00:30:00"), pacific("2027-01-02T06:00:00")])
r, found = small(log=logged(line("a", "10:00")), plan="a = Build ~600 min\nb = Speed check from 7 AM ~60 min\n", programs=[("siso", at("10:00:02"))], cores=3, at=at("10:30:00"))
check("7 AM after a build until 8 PM is the next day's", r["steps"][1]["from"], pacific("2027-01-02T07:00:00"))
with tempfile.TemporaryDirectory() as folder:
    clock.now = at("10:30:00")
    put(folder, "steps.log", logged(line("a", "10:00")), at("10:00:00")), put(folder, "steps-plan.txt", "a = Build ~600 min\nb = Speed check from 7 AM ~60 min\n", at("06:00:00"))
    check("also in a plan from before 7 AM", card(folder, [("siso", at("10:00:02"))], 3)[0]["steps"][1]["from"], pacific("2027-01-02T07:00:00"))
with tempfile.TemporaryDirectory() as folder:
    clock.now = pacific("2027-01-02T09:30:00")
    put(folder, "steps.log", logged(line("one", "08:00")), at("08:00:00")), put(folder, "steps-plan.txt", "one = Speed ~273 min\n", at("07:50:00"))
    r, found = card(folder)
check("killed more than a day ago", (r["state"], r["note"], found), ("idle", "Last job: Speed. It was cut off.", []))
with tempfile.TemporaryDirectory() as folder:
    clock.now = pacific("2027-01-02T09:00:00")
    put(folder, "steps.log", logged(line("one", "08:00")), at("08:00:00")), put(folder, "steps-plan.txt", "one = Big copy ~30 h\n", at("07:50:00"))
    r, found = card(folder)
check("a step that is planned for 30 hours", (r["state"], r["headline"]), ("working", "Big copy"))
CRASH = FULL[:FULL.index("=== build Asan")] + "Exception: D:\\x\\run.ps1:212\n|      | There is not enough space on the disk.\n"
with tempfile.TemporaryDirectory() as folder:
    clock.now = at("21:40:00")
    put(folder, "full-20270101-180003.log", CRASH, at("18:30:00"))
    put(folder, "steps.log", logged(line("one", "21:00", "21:20", "1")), at("21:20:00")), put(folder, "steps-plan.txt", "one = First check ~20 min\n", at("20:50:00"))
    r, found = card(folder)
check("a step that failed after a full build that had failed", (r["state"], r["note"]), ("idle", "Last job: First check. It stopped with an error."))
with tempfile.TemporaryDirectory() as folder:
    clock.now = at("18:04:10")
    put(folder, "full-20270101-180003.log", "=== full build 2027-01-01T18:00:03\n=== GitHub couldn't be reached; nothing was started\n", at("18:00:40"))
    r, found = card(folder)
check("a full build that had nothing to do is no false alarm", found, [])
for text, minutes in (("60 mins", 60), ("1.5 hrs", 90), ("2 hr", 120), ("1 h 5 min", 65), ("3 hours", 180)):
    r = small(log=logged(line("one", "19:30")), plan=f"one = Long build ~{text}\n")[0]
    check(f"a planned time: {text}", (r["headline"], r["steps"][0]["about"]), ("Long build", [minutes * 60] * 2))
for label, waits in (("Line break tests", False), ("Speed: Waits for the 3 PM backup", True), ("A break until 3 PM", True), ("Backup pause", True), ("Awaited values", False)):
    check(f"does it wait: {label}", R.expected({"progress": {"unit": "steps"}, "steps": [{"state": "now", "start": T0, "label": label, "about": None}]})[1], waits)
wrong = lambda change, **more: kinds(small(**{**more, "break_": change})[1])
three = dict(log=logged(line("one", "17:00", "18:00"), line("two", "18:00", "19:00", "1"), line("three", "19:00")), programs=bench("19:00"))
check("a right card with a step that failed", small(**three)[1], [])
for what, change in (("done, and it failed", with_step("two", state="done")), ("failed, and it was done", with_step("one", state="failed")), ("stopped, and it was done", with_step("one", state="stopped")),
                     ("its end is another day's", with_step("one", start=at("17:00:00") - 86400, end=at("18:00:00") - 86400)), ("a step as done that never ran", lambda r: r["steps"].insert(0, {"name": "zero", "label": "Never ran", "state": "done", "start": at("16:00:00"), "end": at("16:30:00")}) or r["progress"].update(done=3, total=4))):
    check(f"found: {what}", "state" in wrong(change, **three))
check("found: a step that ran isn't there", "lost" in wrong(lambda r: (r["steps"].pop(0), r["progress"].update(done=1, total=2)), **three))
ended = dict(log=logged(line("one", "17:00", "18:00", "1")), plan="one = First check ~60 min\n", programs=(), cores=0)
check("found: it ran to its end, and it failed", ("result" in wrong(lambda r: r.update(note="Last job: First check. It ran to its end."), **ended), small(**ended)[1]), (True, []))
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "steps.log", logged(line("one", "15:00")), at("15:00:00")), put(folder, "steps-plan.txt", "one = First check ~60 min\n", at("14:00:00"))
    for label, want in (("First check", True), ("Waits for a build", False)):
        r = {"state": "working", "headline": label, "log": "steps.log", "active": T0, "steps": [{"name": "one", "label": label, "state": "now", "start": at("15:00:00"), "about": [3600, 3600] if want else None}]}
        check(f"found: a step that was killed still works: {label}", "over" in kinds(C.differences(r, folder, {})), want)
build = dict(log="", plan="", programs=[("run-full3.ps1", T0 - 7200)], cores=5, more={"full-20270101-180003.log": FULL})
check("found: a full build counts too many", "count" in wrong(lambda r: r["progress"].update(done=60), **build))
check("found: it builds the other one", "step" in wrong(lambda r: r.update(headline="Building Default with 20 patches"), **{**build, "more": {"full-20270101-180003.log": FULL[:FULL.index("=== fast")]}}))
check("found: a finished full build that failed", "state" in wrong(lambda r: r.update(state="failed", log="full-20270101-180003.log"), **{**build, "programs": (), "cores": 0, "more": {"full-20270101-180003.log": FULL + "=== done 2027-01-01T19:59:30\n"}}))
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "full-20270101-180003.log", FULL, T0 - 3000)
    check("found: a full build that was killed", "over" in kinds(C.differences({"state": "working", "headline": "Testing 10 patches", "log": "full-20270101-180003.log", "active": T0, "progress": {"unit": "patches tested", "done": 2, "total": 20}}, folder, {})))
PAIR = "speed-toasts = toasts: speed check ~60 min\nregr-toasts = toasts: Chromium's tests ~30 min\n"
check("the file of the step that runs isn't another's", small(log=logged(line("speed-toasts", "19:30")), plan=PAIR, programs=bench("19:30"), more={"speed/toasts.load.jsonl": "{}"}, break_=lambda r: None)[1], [])
CUT = {**WAITING, "id": "20270101-080000-memory", "name": "Memory check", "then": [], "begun": at("08:00:00"), "owner": {"pid": 1, "mark": "x"},
       "steps": [{"name": "x", "label": "Memory", "minutes": 300, "from": None, "state": "now", "start": at("08:00:00"), "end": None}, {"name": "y", "label": "Send", "minutes": 3, "from": None, "state": "todo"}]}
COPY = {**CUT, "id": "20270101-190000-copy", "name": "Copy the results", "by_hand": True, "begun": T0 - 10, "ended": T0 - 5, "steps": [{"name": "x", "label": "Copy", "minutes": 2, "from": None, "state": "done", "start": T0 - 10, "end": T0 - 5}]}
r = small(log="", plan="", programs=(), cores=0, more={"steps/20270101-080000-memory.json": CUT, "steps/20270101-190000-copy.json": COPY})[0]
check("a run that was cut off isn't forgotten", r["note"], "Last job: Copy the results. It ran to its end.")
check("but it's listed", [(x["name"], x["note"]) for x in r["failures"]], [("Memory check", "Was cut off at 7:59 PM.")])
r = small(log="", plan="", programs=(), cores=0, more={"steps/20270101-080000-memory.json": CUT})[0]
check("when it was cut off", (r["ended"], r["ran"]), (T0 - 20, [at("08:00:00"), T0 - 20]))

# ---- what the fourth round of reviewers found
AB = "# new run: Alpha\na1 = Build it ~180 min\na2 = Test it ~30 min\n# new run: Beta\nb1 = Check one ~20 min\nb2 = Check two ~20 min\n"
states = lambda r: [(x["label"], x["state"]) for x in r.get("steps") or []]
progs = lambda *times: [(("siso", "run_benchmark", "one-off.py")[i], at(t + ":02")) for i, t in enumerate(times)]
r, found = small(log=logged(line("a1", "09:00"), line("b1", "10:00", "10:20")), plan=AB, programs=progs("09:00"), at=at("10:21:00"))
check("a later run's step ended beside a longer one", (states(r), labels(r), found), ([("Build it", "now"), ("Test it", "todo")], ["Beta"], []))
r, found = gone(logged(line("a1", "09:00", "09:10", "0 stopped")), "09:20:00", AB)
check("a step that was stopped on purpose", (r["note"], found), ("Last job: Build it. It stopped before its end.", []))
LONG = "l = Long job ~600 min\na = Short A ~5 min\nb = Short B ~5 min\nc = Short C ~5 min\n"
r, found = small(log=logged(line("l", "09:00"), line("a", "09:00", "09:05"), line("b", "11:00")), plan=LONG, programs=progs("09:00", "11:00"), at=at("11:02:00"))
check("a break beside a longer step", (states(r), found), ([("Long job", "now"), ("Short A", "done"), ("Short B", "now"), ("Short C", "todo")], []))
server_of = types.ModuleType("server_of")
text = open(os.path.join(HERE, "server.py"), encoding="utf-8").read()
exec("import time\ndef overall" + text.split("def overall")[1].split("class Handler")[0], server_of.__dict__)
server_of.overall(r, clock.now)
check("the longer one says when all is over", r["eta"], at("19:05:00"))
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "steps.log", logged(line("one", "17:00")), at("17:00:00")), put(folder, "steps-plan.txt", PLAN, at("16:50:00"))
    put(folder, "full-20270101-180003.log", FULL, T0 - 20)
    r, found = card(folder, [("siso", at("17:00:02")), ("run-full3.ps1", at("18:00:03"))], 5)
check("a step from before a full build that still goes on", (r["also"], found), (["First check"], []))
r, found = small(log=logged(line("b1", "09:00", "09:20"), line("b2", "09:20", "09:40"), line("a1", "09:41")), plan=AB, programs=progs("09:41"), at=at("10:30:00"))
check("a later run that went first doesn't come again", (labels(r), found), ([], []))
r, found = small(log=logged(line("one", "20:00")), plan="one = First ~60 min\ntwo = Test one, from 10 PM ~60 min\nthree = Test two, from 10 PM ~60 min\nfour = Test three, from 3 PM ~60 min\n", programs=progs("20:00"), at=at("20:30:00"))
check("two steps that wait for the same time", [x.get("from") for x in r["steps"]], [None, at("22:00:00"), at("22:00:00"), pacific("2027-01-02T15:00:00")])
r, found = small(log=logged(line("one", "09:00", "09:30"), line("two", "11:30")), plan="one = One ~30 min\ntwo = Two ~30 min\n# new run: Beta\nb1 = Check one ~20 min\n", programs=progs("11:30"), at=at("11:40:00"))
check("a break before the first title", (states(r), labels(r), found), ([("One", "done"), ("Two", "now")], ["Beta"], []))
r, found = small(log=logged(line("a1", "09:00", "10:00"), line("b1", "10:01", "10:20"), line("a2", "12:00")), plan=AB, programs=progs("12:00"), at=at("12:10:00"))
check("a run that goes on after another and a break", (states(r), labels(r), r["after"][0]["about"]), ([("Build it", "done"), ("Test it", "now")], ["Beta"], [1200, 1200]))
r, found = small(log=logged(line("a1", "09:00"), line("a2", "09:10", "09:20"), line("b1", "09:21")), plan=AB, programs=progs("09:00", "09:21"), at=at("09:22:00"))
check("what the other run's short step did is no false alarm", found, [])
SAID = {**WAITING, "id": "20270101-070000-own", "name": "Own run", "then": ["After this"], "begun": at("07:00:00"), "ended": at("08:00:00"), "result": "", "steps": [{"name": "x", "label": "Own", "minutes": 60, "from": None, "state": "done", "start": at("07:00:00"), "end": at("08:00:00")}]}
own = {"steps/20270101-070000-own.json": SAID}
for what, more in (("ended before", dict(log=logged(line("one", "06:10", "06:30")), at=at("09:00:00"))), ("ended after", dict(log=logged(line("one", "08:10", "08:20")), at=at("09:00:00")))):
    r, found = small(**more, plan="one = Old step ~10 min\n# after: Old plan's next\n", programs=(), cores=0, more=own)
    check(f"a record and an older plan that {what}", (sorted(labels(r)), found), (["After this", "Old plan's next"], []))
PART = {**SAID, "steps": [{**SAID["steps"][0], "state": "stopped"}, {**SAID["steps"][0], "name": "y", "label": "Last"}]}
check("a run that went on after a stopped step", small(log="", plan="", programs=(), cores=0, more={"steps/20270101-070000-own.json": PART})[0]["note"], "Last job: Own run. It ended, but this was stopped or never noted its end: Own.")
SOON = {**WAITING, "id": "20270101-170001-nightly", "name": "Nightly run", "only_here": "needs quiet", "then": []}
HANDS = {**WAITING, "id": "20270101-195900-hand", "name": "By hand", "by_hand": True, "then": [], "begun": T0 - 60, "owner": S.me(), "steps": [{"name": "x", "label": "By hand", "minutes": 5, "from": None, "state": "now", "start": T0 - 60, "end": None}]}
FITS = {**WAITING, "id": "20270101-195800-fits", "name": "Fits", "then": ["Nightly run"], "until": T0 + 7800, "begun": T0 - 60, "owner": S.me(), "steps": [{"name": "b1", "label": "It fits", "minutes": 120, "from": None, "state": "todo"}, {"name": "b2", "label": "It doesn't", "minutes": 30, "from": None, "state": "todo"}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (SOON, HANDS, FITS)})
check("what another run still has", ([(x["label"], x.get("about")) for x in r["after"]]), [("It fits", [7200, 7200]), ("Nightly run (only here: needs quiet)", [1800, 1800])])
GAP = {**FITS, "until": None, "steps": [{**SAID["steps"][0], "start": T0 - 50, "end": T0 - 40}, {"name": "b", "label": "No time", "minutes": 5, "from": None, "state": "todo"}, {"name": "c", "label": "At ten", "minutes": 5, "from": T0 + 7200, "state": "todo"}]}
check("between two steps, with a wait later", small(log="", plan="", programs=(), cores=0, more={f"steps/{GAP['id']}.json": GAP})[0]["headline"], "Between steps")
TWO_AT = {**FITS, "until": None, "steps": [{"name": x, "label": f"Part {x}", "minutes": m, "from": None, "state": "now", "start": T0 - s, "end": None} for x, m, s in (("a", 120, 1800), ("b", 30, 1200))] + [{"name": "c", "label": "Then", "minutes": 60, "from": None, "state": "todo"}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{TWO_AT['id']}.json": TWO_AT})
server_of.overall(r, T0)
check("two steps of a record at once", (r["eta"], found), (T0 + 5400 + 3600, []))
# The check, against a record and against a full build.
DOES = {**TWO_AT, "steps": [{"name": "a", "label": "Part a", "minutes": 60, "from": None, "state": "done", "start": T0 - 7200, "end": T0 - 3600}, {"name": "b", "label": "Part b", "minutes": 120, "from": None, "state": "now", "start": T0 - 3600, "end": None}, {"name": "c", "label": "Part c", "minutes": 5, "from": None, "state": "todo"}]}
of = dict(log="", plan="", programs=(), cores=0, more={f"steps/{DOES['id']}.json": DOES})
check("a record's card is right", small(**of)[1], [])
for what, kind, change in [("done, shown as failed", "state", with_step("a", state="failed")), ("done, shown as waiting", "lost", with_step("a", state="todo")), ("a step that ran is left out", "lost", lambda r: r["steps"].pop(0)),
                           ("another end", "state", with_step("a", end=T0)), ("another start", "state", with_step("b", start=T0 - 9000)), ("the headline of another", "step", lambda r: r.update(headline="Part a")),
                           ("started at another time", "step", lambda r: r.update(since=T0 - 36000)), ("a step that it doesn't have", "state", lambda r: r["steps"].append({"label": "Made up", "state": "done", "start": T0 - 99, "end": T0 - 9}))]:
    check(f"a record's card, found: {what}", kind in wrong(change, **of))
BAD = {**DOES, "ended": T0 - 60, "result": "", "steps": [{**DOES["steps"][0], "state": "failed"}]}
check("a record's card, found: it failed, and ran to its end", "result" in wrong(lambda r: r.update(note="Last job: Fits. It ran to its end."), **{**of, "more": {f"steps/{BAD['id']}.json": BAD}}))
for what, kind, change in [("another headline", "step", lambda r: r.update(headline="First check")), ("another start", "since", lambda r: r.update(since=T0 - 36000)), ("another text", "step", lambda r: (with_step("two", label="Third checks")(r), r.update(headline="Third checks")))]:
    check(f"found: {what}", kind in wrong(change))
check("found: a full build with other patches", "count" in wrong(lambda r: r["progress"].update(total=65), **build))
RESUMED = "=== full build 2027-01-01T18:00:04\n=== going on with the run of 2026-12-31\n=== stack 20 patches on 0123456789 (attempt 1) 2027-01-01T18:02:00\n=== fast pass: 10 patches 2027-01-01T19:30:00\n"
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "full-20270101-180003.log", RESUMED, T0 - 20)
    check("a full build that goes on with an earlier one counts that too", C.differences({"state": "working", "headline": "Testing 20 patches", "log": "full-20270101-180003.log", "active": T0, "progress": {"unit": "patches tested", "done": 15, "total": 20}}, folder, {1: ("run-full3.ps1", T0 - 7200, 1)}, 3), [])
    put(folder, "full-20270101-180003.log", FULL + "=== done 2027-01-01T19:59:30\n", T0 - 20)
    check("its script ends a moment later", C.differences({"state": "idle", "headline": "Finished", "note": "", "log": None}, folder, {1: ("run-full3.ps1", T0 - 7200, 1)}, 0), [])
check("steps without names have no start", C.shape({"state": "working", "headline": "Testing a again", "steps": [{"label": "Default, feature on", "state": "now"}], "progress": {"unit": "steps", "done": 0, "total": 1}}), [])
hangs = {"state": "working", "headline": "Web tests", "active": T0 - 1300}
check("an old test browser proves nothing", [kinds(C.programs_say(hangs, {1: (name, T0 - 4000, 1)}, 0.2, [])) for name in ("content_shell", "siso")], [[], ["quiet"]])

# ---- what the fifth round of reviewers found
r, found = small(log=logged(line("one", "08:01", "09:00"), line("two", "10:30")), plan="one = Alpha ~60 min\ntwo = Beta from 10:30 AM ~60 min\nthree = Gamma ~60 min\n", programs=progs("10:30"), at=at("10:40:00"))
check("a planned wait after the first step", ([x["state"] for x in r["steps"]], found), (["done", "now", "todo"], []))
BACK = "one = Alpha ~60 min\ntwo = Beta ~60 min\n# new run: Background\nbg = Long build ~120 min\n"
back = logged(line("bg", "08:01", "10:01"), line("one", "08:30", "09:30"), line("two", "09:31"))
r, found = small(log=back, plan=BACK, programs=progs("09:31"), at=at("10:10:00"))
check("a run in the background that has ended", (labels(r), found), ([], []))
LATER = "one = Alpha ~60 min\n# new run: Later\nb1 = Beta ~60 min\nb2 = Gamma ~10 min\n"
r, found = small(log=logged(line("b1", "08:01", "09:00", "1"), line("one", "09:01")), plan=LATER, programs=progs("09:01"), at=at("09:10:00"))
check("tests that failed in a later run don't come again", (labels(r), r["after"][0]["about"], found), (["Later"], [600, 600], []))
r, found = small(log=logged(line("one", "14:01")), plan="one = Alpha ~60 min\ntwo = Beta from 9 AM ~60 min\n", programs=progs("14:01"), at=at("14:10:00"))
check("9 AM in a plan of the afternoon", r["steps"][1]["from"], at("09:00:00") + 86400)
EVENING = "one = Alpha ~30 min\ntwo = Beta from 6 PM ~60 min\nthree = Gamma from 9 AM ~60 min\n"
for t, log in (("08:10", logged(line("one", "08:01"))), ("18:10", logged(line("one", "08:01", "08:30"), line("two", "18:00")))):
    r, found = small(log=log, plan=EVENING, programs=progs("08:01" if t[0] == "0" else "18:00"), at=at(t + ":00"))
    check(f"9 AM after 6 PM, {t}", r["steps"][2]["from"], pacific("2027-01-02T09:00:00"))
HALVES = "a1 = Check: first half ~30 min\nb2 = Build ~30 min\na1 = Check: second half ~30 min\n"
r, found = small(log=logged(line("x1", "07:00", "07:30"), line("x2", "07:31", "07:55"), line("a1", "08:01")), plan=HALVES, programs=progs("08:01"), at=at("08:10:00"))
check("other work before it isn't counted", (states(r), found), ([("Check: first half", "now"), ("Build", "todo"), ("Check: second half", "todo")], []))
ROOM = "a1 = Alpha ~10 min\na2 = Big build ~120 min\n# new run: Quick\nb1 = Beta ~60 min\n"
r, found = small(log=logged(line("a1", "08:01", "08:11"), line("a2", "08:12", "09:00", "1 stopped"), line("b1", "09:01")), plan=ROOM, programs=progs("09:01"), at=at("09:10:00"))
check("a step that was stopped for another run was given up: one that goes on later has a new name", (labels(r), found), ([], []))
FAILED = {**CUT, "id": "20270101-090000-patch", "name": "Patch tests", "begun": T0 - 3000, "ended": T0 - 1200, "result": "a step before it failed", "steps": [{"name": "x", "label": "Build", "minutes": 300, "from": None, "state": "failed", "start": T0 - 3000, "end": T0 - 1200}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (FAILED, CUT, COPY)})
check("a short step later doesn't hide what failed", ([x["name"] for x in r["failures"]], found), (["Memory check", "Patch tests"], []))
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (FAILED, CUT, DOES)})
check("nor does a run that goes on", ([x["name"] for x in r["failures"]], r["state"], found), (["Memory check", "Patch tests"], "working", []))
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (FAILED, {**DOES, "name": "Patch tests", "steps": [DOES["steps"][0], {**DOES["steps"][1], "label": "Build"}, *DOES["steps"][2:]]})})
check("unless it's done again", r["failures"], [])
AGAIN = {**SOON, "id": "20270101-170003-two", "name": "Speed at 200 percent"}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (AGAIN, {**AGAIN, "id": "20270101-170002-one", "name": "Speed at 100 percent"}, {**SAID, "then": ["Nightly run at 11 PM", "Nightly run at 6 AM", "Nightly run"]})})
check("lines that differ stay apart", (labels(r), found), (["Speed at 100 percent (only here: needs quiet)", "Speed at 200 percent (only here: needs quiet)", "Nightly run at 11 PM", "Nightly run at 6 AM"], []))
SKIPS = {**SAID, "result": "the script ended before it", "steps": [SAID["steps"][0], {"name": "y", "label": "Only if changed", "minutes": 5, "from": None, "state": "left out"}]}
check("a script that skips a step: only it knows whether that was on purpose", small(log="", plan="", programs=(), cores=0, more={"steps/20270101-070000-own.json": SKIPS})[0]["note"], "Last job: Own run. It ended. 1 step didn't begin.")
old_run = {**WAITING, "made": T0 - 5 * 86400}
r, found = small(log="", plan="", programs=(), cores=0, more={"steps/20270101-170000-later.json": old_run}, break_=lambda r: r.update(after=[]))
check("a run that has waited for five days, left out: found", "after" in kinds(found))
check("and it's on the card", labels(small(log="", plan="", programs=(), cores=0, more={"steps/20270101-170000-later.json": old_run})[0]), ["Later run"])

# ---- what the sixth round of reviewers found
SIX = {**SAID, "then": ["Nightly run at 6:00 PM"], "begun": at("16:00:00"), "ended": at("17:00:00"), "steps": [{**SAID["steps"][0], "start": at("16:00:00"), "end": at("17:00:00")}]}
six = lambda t, **more: small(log="", programs=more.pop("programs", ()), cores=0, at=at(t), more={"steps/20270101-070000-own.json": SIX, **more.pop("more", {})}, **more)
for t, want in (("17:30:00", ["Nightly run at 6:00 PM"]), ("18:05:00", ["Nightly run at 6:00 PM"]), ("20:00:00", [])):
    r, found = six(t, plan="")
    check(f"the nightly run at 6 PM, {t}", (labels(r), found), (want, []))
r, found = small(log="", plan="# after: Nightly run at 6:00 PM\n# after: Turns off\n", at=at("20:30:00"), programs=[("run-full3.ps1", at("18:00:03"))], cores=5, more={"full-20270101-180003.log": FULL})
check("the plan says 6 PM, written at 6:30 PM: tomorrow's", (labels(r), found), (["Nightly run at 6:00 PM", "Turns off"], []))
with tempfile.TemporaryDirectory() as folder:
    clock.now = T0
    put(folder, "steps-plan.txt", "# after: Nightly run at 6:00 PM\n# after: Turns off\n", at("15:00:00")), put(folder, "full-20270101-180003.log", FULL, T0 - 20)
    r, found = card(folder, [("run-full3.ps1", at("18:00:03"))], 5)
check("the nightly run isn't to come while it runs", (labels(r), found), (["Turns off"], []))
# A step that runs keeps its start: what comes after it still fits.
END = {**DOES, "until": T0 + 7200, "steps": [{**DOES["steps"][0]}, {**DOES["steps"][1], "minutes": 120}, {**DOES["steps"][2], "minutes": 45}, {"name": "d", "label": "Part d", "minutes": 30, "from": None, "state": "todo"}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{END['id']}.json": END})
check("what fits before the set end", ([x["label"] for x in r["steps"]], [x["label"] for x in r["later"]], r.get("left_out"), found), (["Part a", "Part b", "Part c"], ["Part d"], True, []))
endless = dict(log="", plan="", programs=(), cores=0, more={f"steps/{END['id']}.json": END})
check("found: a step that fits is left out", "fits" in wrong(lambda r: r["later"].append({"label": r["steps"].pop()["label"]}), **endless))
check("found: a step that doesn't fit is to come", "fits" in wrong(lambda r: r["steps"].append({**r["later"].pop(), "state": "todo"}), **endless))
BOTH = {f"steps/{x['id']}.json": x for x in (FAILED, CUT)}
night = dict(log="", plan="", programs=[("run-full3.ps1", T0 - 7200)], cores=5)
for what, more in (("a full build", {**night, "more": {**BOTH, "full-20270101-180003.log": FULL}}), ("an older script's step", dict(more=BOTH)),
                   ("an older script's step that ended later", dict(log=logged(line("one", "19:50", "19:59")), plan=PLAN, programs=(), cores=0, more=BOTH))):
    r, found = small(**more)
    check(f"what failed stays, with {what}", ([x["name"] for x in r["failures"]], found), (["Memory check", "Patch tests"], []))
    check(f"and it's lost: found, with {what}", "failures" in wrong(lambda r: r.update(failures=[]), **more))
r = small(log="", plan="", programs=(), cores=0, more={f"steps/{FAILED['id']}.json": {**FAILED, "begun": at("10:00:00") - 50000, "ended": T0 - 80000, "steps": [{**FAILED["steps"][0], "start": T0 - 80100, "end": T0 - 80000}]}, f"steps/{COPY['id']}.json": COPY})[0]
check("yesterday's has its day", r["failures"][0]["note"], "Stopped with an error at Dec 31, 9:46 PM: Build.")
MORE = {**FAILED, "result": "", "steps": [{**FAILED["steps"][0], "name": n, "label": n, "state": s} for n, s in (("patch-1", "failed"), ("patch-2", "failed"), ("patch-3", "done"))]}
check("which steps failed", small(log="", plan="", programs=(), cores=0, more={f"steps/{MORE['id']}.json": MORE})[0]["note"], "Last job: Patch tests. 2 steps stopped with an error: patch-1, patch-2.")
# ---- what the seventh round of reviewers found
LATE = "one = Build ~840 min\ntwo = Speed check from 9:30 PM ~60 min\n"
check("a time just before a long run began is the next day's", small(log=logged(line("one", "08:00")), plan=LATE.replace("9:30 PM", "7:30 AM"), programs=progs("08:00"), at=at("08:30:00"))[0]["steps"][1]["from"], pacific("2027-01-02T07:30:00"))
NIGHTS = dict(log=logged(line("one", "15:00", "16:00"), line("two", "16:00", "17:00", "1"), line("three", "17:00", "18:00")), plan="one = First ~60 min\ntwo = Second ~60 min\nthree = Third ~60 min\n", programs=(), cores=0)
r, found = small(**NIGHTS)
check("a later step doesn't hide the one that failed", (r["note"], [(x["name"], x["note"]) for x in r["failures"]], found), ("Last job: Third. It ran to its end.", [("Second", "Stopped with an error at 5:00 PM.")], []))
check("found: it's hidden", "failures" in wrong(lambda r: r.update(failures=[]), **NIGHTS))
r, found = small(**{**NIGHTS, "log": logged(line("one", "15:00", "16:00"), line("two", "16:00", "17:00", "1"), line("two", "17:00", "18:00"))})
check("unless it ran well later", (r["failures"], found), ([], []))
r, found = small(**{**NIGHTS, "log": logged(line("two", "16:00", "17:00", "1"))})
check("it's there once", (r["note"], r["failures"], found), ("Last job: Second. It stopped with an error.", [], []))
r, found = small(**NIGHTS, more={f"steps/{COPY['id']}.json": COPY})
check("nor does a record's run hide it", (r["note"], [x["name"] for x in r["failures"]], found), ("Last job: Copy the results. It ran to its end.", ["Second"], []))
r, found = small(**NIGHTS, more={f"steps/{DOES['id']}.json": DOES})
check("nor one that goes on", (r["state"], [x["name"] for x in r["failures"]], found), ("working", ["Second"], []))
HALT = {**FAILED, "id": "20270101-194500-patch", "begun": T0 - 900, "ended": T0 - 600, "result": "it was stopped", "steps": [{**FAILED["steps"][0], "state": "stopped", "start": T0 - 900, "end": T0 - 600}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (FAILED, HALT, COPY)})
check("a second try that was stopped doesn't clear the failure", ([x["name"] for x in r["failures"]], found), (["Patch tests"], []))
ON = {**FAILED, "ended": T0 - 300, "result": "", "steps": [{**FAILED["steps"][0], "end": T0 - 2000}, {"name": "z", "label": "Send", "minutes": 5, "from": None, "state": "done", "start": T0 - 2000, "end": T0 - 300}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (ON, COPY)})
check("when it failed, not when the rest was done", (r["failures"][0]["note"], found), (f"Stopped with an error at {R.clock(T0 - 2000)}: Build.", []))
GOES = {**ON, "id": "20270101-090001-other", "name": "Other tests", "ended": None, "owner": S.me(), "steps": [ON["steps"][0], {**ON["steps"][1], "state": "now", "end": None}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (GOES, {**DOES, "begun": T0 - 60})})
check("a failure in a run beside the one on the card", ([(x["name"], x["note"][-22:]) for x in r["failures"]], found), ([("Other tests", "Its other steps go on.")], []))
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{GOES['id']}.json": GOES})
check("on the card, its list says it", (r["failures"], [x["state"] for x in r["steps"]], found), ([], ["failed", "now"], []))
LONG = {**ON, "id": "20270101-100000-web", "name": "Web tests", "begun": T0 - 7200, "ended": T0 - 300, "steps": [{**ON["steps"][1], "start": T0 - 7200, "end": T0 - 300}]}
SHORT = {**LONG, "id": "20270101-110000-web", "begun": T0 - 3600, "ended": T0 - 2400, "steps": [{**FAILED["steps"][0], "start": T0 - 3600, "end": T0 - 2400}]}
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (LONG, SHORT)})
check("two runs of one name at once", (r["note"], [x["name"] for x in r["failures"]], found), ("Last job: Web tests. It ran to its end.", ["Web tests"], []))
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in ({**LONG, "ended": None, "owner": S.me(), "steps": [{**LONG["steps"][0], "state": "now", "end": None}]}, SHORT)})
check("and while the longer one goes on", (r["state"], [x["name"] for x in r["failures"]], found), ("working", ["Web tests"], []))

# ---- what the eighth round of reviewers found
RUNS = "# new run: Evening tests\naa = Web tests of toasts ~30 min\n# new run: Morning build\nbb = Get Chromium ~60 min\n"
for what, more, left in (("the next run goes on", [line("bb", "18:31")], ["Web tests of toasts"]), ("the next run is over", [line("bb", "17:31", "18:31")], ["Web tests of toasts"]),
                         ("it was done again with a number", [line("aa-2", "17:31", "18:31")], []), ("it failed once more", [line("aa", "17:31", "18:31", "1"), line("bb", "18:32", "19:00")], ["Web tests of toasts"])):
    r, found = small(log=logged(line("aa", "17:00", "17:30", "1"), *more), plan=RUNS, programs=progs("18:31") if "goes on" in what else (), cores=1)
    check(f"what failed in an earlier run, when {what}", ([x["name"] for x in r["failures"]], found), (left, []))
check("found: it's gone", "failures" in wrong(lambda r: r.update(failures=[]), log=logged(line("aa", "17:00", "17:30", "1"), line("bb", "18:31")), plan=RUNS, programs=progs("18:31")))
TWO = "# new run: Tests\naa = A ~30 min\nbb = B ~30 min\ncc = C ~60 min\n# new run: Build\nff = F ~300 min\n"
r = small(log=logged(line("ff", "17:00"), line("aa", "17:10", "17:40"), line("bb", "17:40")), plan=TWO, programs=[("siso", at("17:00:02")), ("content_shell", at("17:40:02"))], cores=3, at=at("17:45:00"))[0]
check("steps don't wait for the long one beside them", (r["headline"], sorted(x["label"] for x in r["steps"] if x["state"] == "now"), r["rest"]["legs"], "apart" in r["steps"][0]), ("B", ["B", "F"], [[0, 3600, 3600], [at("22:00:00"), 0, 0]], False))

# ---- what the ninth round of reviewers found
HAND = {**DOES, "id": "20270101-190000-disk", "name": "Repair the disk list", "by_hand": True, "then": [], "begun": T0 - 3000, "steps": [{"name": "step", "label": "Repair the disk list", "minutes": 90, "from": None, "state": "now", "start": T0 - 3000, "end": None}]}
DEAD = dict(log=logged(line("o1", "18:30")), plan="o1 = Old one ~30 min\no2 = Old two ~30 min\n", cores=0)
for programs in ((), [("node", T0 - 2900)]):
    with tempfile.TemporaryDirectory() as folder:
        clock.now = T0
        put(folder, "steps.log", DEAD["log"], at("18:30:00")), put(folder, "steps-plan.txt", DEAD["plan"], at("18:00:00")), put(folder, f"steps/{HAND['id']}.json", HAND, T0 - 3000)
        sources, chain = R.standard(folder)
        tools = NoTools().p if not programs else NoTools(programs).p
        tools.line_up = lambda pid: [(5, ["node", "x"], T0 - 2900), (S.me()["pid"], ["python3", "steps.py"], T0 - 3000)]
        r = R.card(R.Sources(sources, {}, tools), R.Chain(chain), R.Steps(), tools, R.Records(folder, chain))
    check(f"an old step that was killed doesn't hide a step by hand, {len(programs)}", (r["state"], r["headline"], r.get("also")), ("working", "Repair the disk list", None))
LOST = dict(log=logged(line("s1", "15:00", "15:30", "1"), line("s2", "15:30", "16:00")), plan="s1 = One ~30 min\ns2 = Two ~30 min\n", programs=(), cores=0, more={f"steps/{DOES['id']}.json": DOES})
check("found: an older script's failure is lost beside a record's run", "failures" in wrong(lambda r: r.update(failures=[]), **LOST))
TRY = lambda name, hour, *states, result="", **more: {**FAILED, "id": f"20270101-{hour}0000-{name.lower()}", "name": name, "result": result, "begun": at(f"{hour}:00:00"), "ended": at(f"{hour}:50:00"),
    "steps": [{"name": n, "label": f"Part {n}", "minutes": 20, "from": None, "state": s, **({"start": at(f"{hour}:{i}0:00"), "end": at(f"{hour}:{i}5:00")} if s not in ("todo", "left out") else {})} for i, (n, s) in enumerate(states)], **more}
tries = lambda *runs: small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in runs})
r, found = tries(TRY("Nice", 11, ("x", "failed"), ("y", "done")), TRY("Nice", 14, ("z", "done")))
check("a later run without the step that failed doesn't clear it", ([x["name"] for x in r["failures"]], found), (["Nice"], []))
r, found = tries(TRY("Nice", 11, ("x", "failed"), ("y", "done")), TRY("Nice", 14, ("x", "done")))
check("with it, it does", (r["failures"], found), ([], []))
r, found = tries(TRY("Nice", 11, ("x", "failed")), TRY("Nice", 14, ("x", "stopped")))
check("nor does a script's own try that was stopped", ([x["name"] for x in r["failures"]], found), (["Nice"], []))
r, found = tries(TRY("Nice", 14, ("x", "stopped"), ("y", "done"), ("z", "done")))
check("an end that a script forgot", (r["note"], found), ("Last job: Nice. It ended, but this was stopped or never noted its end: Part x.", []))
GONE = {**WAITING, "id": "20270101-130000-queue", "name": "Queue one", "ended": at("15:10:00"), "result": "it was taken away"}
r, found = tries(TRY("Main", 14, ("x", "done"), then=["Queue one", "Something else"]), GONE)
check("a run that was taken away isn't to come, also when another one names it", (labels(r), found), (["Something else"], []))
r, found = tries(TRY("Main", 16, ("x", "done"), then=["Queue one"]), GONE)
check("unless that one came later", (labels(r), found), (["Queue one"], []))

# ---- what the tenth round of reviewers found: work that is started by hand beside what is planned
class Built:
    """A build that answers for itself (siso), as report.Steps would have it."""
    def __init__(self, since):
        self.since = since

    def add(self, r, out):
        if r["state"] == "working" and r.get("progress", {}).get("unit", "build steps") != "build steps":
            return r
        return {"state": "working", "headline": "Building Chromium in out/Default", "since": self.since, "log": "", "active": clock.now, "recent": r.get("recent", []), "next": [], "proven": True,
                "progress": {"done": 9000, "total": 20000, "unit": "build steps"}, "eta": clock.now + 1800}


def building(since, by=None, log="", plan="", then=T0, more={}):
    """The card while a build runs that the process by started."""
    with tempfile.TemporaryDirectory() as folder:
        clock.now = then
        put(folder, "steps.log", log, then - 60), put(folder, "steps-plan.txt", plan, at("16:00:00"))
        for name, x in more.items():
            put(folder, name, x, then - 60)
        sources, chain = R.standard(folder)
        tools = NoTools([("siso", since + 2)], 3).p
        tools.line_up = lambda pid: [(900, ["siso"], since + 2), (by or 901, ["bash"], since)]
        source = R.Sources(sources, {}, tools)
        source.out = "somewhere"
        r = R.card(source, R.Chain(chain), Built(since), tools, R.Records(folder, chain))
        r.update(name="One", hand={})
        return r, C.differences(r, folder, tools.now, 3, 0, alive=S.lives)


QUEUE = "# new run: Checks\na = Own tests ~10 min\n# new run: All night\nb = Speed check: lines ~120 min\n# after: Turns off\n"
r, found = building(T0 - 3000, log=logged(line("a", "18:00", "18:10")), plan=QUEUE)
check("a build by hand doesn't empty “Up next”", (r["headline"], labels(r), found), ("Building Chromium in out/Default", ["All night", "Turns off"], []))
QUICK = {**HAND, "id": "20270101-190500-quick", "name": "Quick build", "steps": [{**HAND["steps"][0], "label": "Quick build"}]}
r, found = building(T0 - 2990, by=S.me()["pid"], log=logged(line("a", "18:00", "18:10")), plan=QUEUE, more={f"steps/{QUICK['id']}.json": QUICK})
check("a step by hand that builds is one job", (r["headline"], r["part"]["total"], r.get("also"), labels(r), found), ("Quick build", 20000, None, ["All night", "Turns off"], []))
CHECKS = {**QUICK, "id": "20270101-190501-speed", "name": "Night", "by_hand": False, "steps": [{**QUICK["steps"][0], "label": "Lines"}]}
r, found = building(T0 - 600, more={f"steps/{CHECKS['id']}.json": CHECKS})
check("a build by hand beside a run isn't its step's", (r["headline"], (r["part"] or {}).get("total"), r["part"]["eta"], r["also"], found), ("Lines", None, T0 - 3000 + 5400, ["Building"], []))
BACK = "# new run: Quick fixes\nebuild = Rest of the build ~300 min\n# new run: Try it\nwtry = Try it on toasts ~30 min\n"
r, found = building(at("17:00:00"), log=logged(line("ebuild", "17:00"), line("wtry", "19:50")), plan=BACK)
check("a build that an earlier step started isn't the later one's", (r["headline"], (r["part"] or {}).get("total"), r["part"]["eta"], found), ("Try it on toasts", None, at("20:20:00"), []))
r, found = building(at("19:50:00"), log=logged(line("sp", "19:00")), plan="sp = lines: speed check ~120 min\n")
check("nor is it a speed check's", ((r["part"] or {}).get("total"), r["part"]["eta"], found), (None, at("21:00:00"), []))

# ---- what the eleventh round of reviewers found: who started which program
HANDS = (4, ["-bash"], T0 - 90000)   # the shell that somebody types in


def among(programs, log="", plan="", siso=None, more={}, then=T0, times={}):
    """The card while these programs run: (name, when it started, its command line, [what started it])."""
    with tempfile.TemporaryDirectory() as folder:
        clock.now = then
        put(folder, "steps.log", log, times.get("steps.log", then - 60)), put(folder, "steps-plan.txt", plan, at("16:00:00"))
        for name, x in more.items():
            put(folder, name, x, times.get(name, then - 20))
        sources, chain = R.standard(folder)
        tools = NoTools([(name, start) for name, start, _, _ in programs], 3).p
        tools.line_up = lambda pid: [(1000 + pid, programs[pid][2], programs[pid][1]), *programs[pid][3]]
        source = R.Sources(sources, {}, tools)
        source.out = "somewhere" if siso else ""
        r = R.card(source, R.Chain(chain), Built(siso), tools, R.Records(folder, chain))
        r.update(name="One", hand={})
        return r, C.differences(r, folder, tools.now, 3, 0, alive=S.lives)


TESTING = lambda start, *by: ("run_web_tests.py", start, ["python3", "run_web_tests.py", "external/wpt/x"], list(by))
SISO = lambda start, *by: ("siso", start, ["siso", "ninja", "-C", "out/Default"], list(by))
SPEEDS = lambda start, *by: ("run_benchmark", start, ["run_benchmark", "blink_perf.css"], list(by))
SCRIPT = lambda start: (5, ["bash", "night.sh"], start)
WT = {"results/wt/lines/log.txt": "Found 400 tests\n[200/400] external/wpt/x/a.html passed\n"}
bar_of = lambda r: (r["part"] or {}).get("total")
r, found = among([SPEEDS(at("19:00:02"), SCRIPT(at("18:59:00"))), TESTING(at("19:30:00"), HANDS)], logged(line("sp", "19:00")), "sp = lines: pages ~120 min\n", more=WT)
check("tests by hand beside an older script's step", (r["headline"], bar_of(r), r["part"]["eta"], r["also"], found), ("lines: pages", None, at("21:00:00"), ["Web tests: wpt/x"], []))
r, found = among([TESTING(at("19:00:02"), SCRIPT(at("18:59:00")))], logged(line("sp", "19:00")), "sp = lines: its tests ~120 min\n", more=WT)
check("the step's own tests", (r["headline"], bar_of(r), r.get("also"), found), ("lines: its tests", 400, None, []))
r, found = among([SPEEDS(at("19:50:02"), SCRIPT(at("18:59:00"))), SISO(at("19:53:00"), HANDS)], logged(line("a", "19:00", "19:50"), line("b", "19:50")), "a = Tests ~50 min\nb = Memory ~15 min\n", siso=at("19:53:00"))
check("a build by hand beside an older script's step", (r["headline"], bar_of(r), r["also"], found), ("Memory", None, ["Building in out/Default"], []))
r, found = among([SISO(at("18:30:00"), HANDS)], logged(line("a", "18:00")), "a = Speed ~30 min\n", siso=at("18:30:00"))
check("a step that was killed doesn't hide a build by hand", (r["state"], r["headline"]), ("working", "Building Chromium in out/Default"))
ME = (S.me()["pid"], ["python3", "steps.py", "do"], T0 - 3000)
r, found = among([TESTING(T0 - 2990, ME)], logged(line("a", "19:00")), "a = Lines ~120 min\n", more={**WT, f"steps/{HAND['id']}.json": HAND})
check("tests of a step by hand are one job", (r["headline"], bar_of(r), r["also"]), ("Lines", None, ["Repair the disk list"]))
NIGHTLY = ("run-full", at("18:00:03"), ["pwsh", "-File", "run-full3.ps1"], [])
WHOLE = (6, ["pwsh", "-File", "run-full3.ps1"], at("18:00:03"))
r, found = among([NIGHTLY, SISO(at("18:10:00"), WHOLE), TESTING(at("19:00:00"), HANDS)], more={"full-20270101-180003.log": FULL})
check("tests by hand beside a full build", (r["state"], r.get("also"), found), ("working", ["Web tests: wpt/x"], []))
r, found = among([NIGHTLY, SISO(at("18:10:00"), WHOLE)], logged(line("a", "18:20")), "a = Speed ~30 min\n", more={"full-20270101-180003.log": FULL})
check("a step that was killed isn't beside a full build for hours", (r["state"], r.get("also")), ("working", None))
EARLY = {**HAND, "begun": at("18:00:00"), "steps": [{**HAND["steps"][0], "minutes": 240, "start": at("18:00:00")}]}
r, found = among([SPEEDS(at("18:30:20"), (S.me()["pid"], ["python3", "steps.py", "do"], at("18:00:00")))], logged(line("a", "18:30")), "a = Lines ~30 min\n", more={f"steps/{EARLY['id']}.json": EARLY}, times={"steps.log": at("18:30:00")})
check("a record's program isn't an older script's, also when it began with its step", (r["headline"], r.get("also"), found), ("Repair the disk list", None, []))
# ---- what the twelfth round of reviewers found: a script that is typed in an open window, and ones that only name the full build
WINDOW, WAITED = (7, ["pwsh.exe"], T0 - 90000), (8, ["bash", "-c", "while pgrep -f run-full3.ps1; do sleep 60; done; python3 run_web_tests.py"], at("17:00:00"))
for what, by, hands in (("in an open window", WINDOW, ["Web tests: wpt/x"]), ("after waiting for the full build", WAITED, ["Web tests: wpt/x"]), ("without an ending", (9, ["bash", "/x/night"], at("17:00:00")), ["Web tests: wpt/x"])):
    r, found = among([TESTING(at("19:30:00"), by)], logged(line("sp", "18:00")), "sp = lines: its tests ~60 min\n", more=WT)
    check(f"a script {what}, whose programs begin again", (r["headline"], bar_of(r), r.get("also"), found), ("lines: its tests", 400, None, []))
P = R.Programs()
P.line_up = lambda pid: [(1000 + pid, ["python3", "run_web_tests.py"], P.now[pid][1]), {1: WINDOW, 2: HANDS, 3: (9, ["bash", "recheck.sh"], at("17:00:00"))}[pid % 10]]
P.now = {2: ("run_web_tests.py", at("18:00:05"), 1.0)}
check("also a shell that somebody typed in", P.home(at("18:00:00")), {HANDS[0]})
P.homes, P.families = {}, {}
P.now = {1: ("run_web_tests.py", at("18:00:05"), 1.0)}
check("what a step works under is remembered", (P.mine(began=at("18:00:00")), P.home(at("18:00:00"))), (True, {7}))
P.now = {n: ("run_web_tests.py", at("19:00:00"), 1.0) for n in (11, 12, 13)}
P.families = {}
check("also when its programs are others now", [P.step_did(P.lines(n), at("18:00:00")) for n in (11, 12, 13)], [True, False, False])
r, found = building(at("17:00:00"), by=7, log=logged(line("eb", "17:00"), line("wc", "18:00", "18:01")), plan="# new run: Small build\neb = Rest of the build ~300 min\n# new run: Faster\nwc = Copy a file ~2 min\n")
check("a long step beside a short one", (r["state"], r["headline"], found), ("working", "Rest of the build", []))
ALONE = [("run_web_tests.py", T0 - 2990, ["python3", "run_web_tests.py"], [])]
r, found = among(ALONE, more={**WT, f"steps/{HAND['id']}.json": HAND})
check("a step by hand whose program doesn't say who started it is one job", (r["headline"], bar_of(r), r.get("also"), found), ("Repair the disk list", 400, None, []))
OTHER = subprocess.Popen(["sleep", "60"])
TWODO = {**HAND, "id": "20270101-191500-two", "name": "Speed by hand", "begun": T0 - 1800, "owner": S.me(OTHER.pid), "steps": [{**HAND["steps"][0], "label": "Speed by hand", "start": T0 - 1800}]}
r, found = among([SISO(T0 - 2990, ME), SPEEDS(T0 - 1790, (OTHER.pid, ["python3", "steps.py", "do"], T0 - 1800))], siso=T0 - 2990, more={f"steps/{x['id']}.json": x for x in (HAND, TWODO)})
check("two steps by hand: the card is the build's", (r["headline"], bar_of(r), r["also"], found), ("Repair the disk list", 20000, ["Speed by hand"], []))
OTHER.kill(), OTHER.wait()

# One reporter that runs on: a script's record is from its step's start, and it was killed hours later.
with tempfile.TemporaryDirectory() as folder:
    script = {**DOES, "steps": DOES["steps"][1:]}
    put(folder, f"steps/{script['id']}.json", script, T0 - 3600)
    sources, chain = R.standard(folder)
    records, tools = R.Records(folder, chain), NoTools().p
    for clock.now, owner in ((T0 - 3000, S.me()), (T0 + 18000, S.me()), (T0 + 18060, {"pid": 1, "mark": "x"})):
        put(folder, f"steps/{script['id']}.json", {**script, "owner": owner}, T0 - 3600)
        r = R.card(R.Sources(sources, {}, tools), None, R.Steps(), tools, records)
check("a script's run that was killed after hours", (r["note"][:29], r["ended"]), ("Last job: Fits. It was cut of", T0 + 18000))
TWINS = [{**DOES, "id": f"20270101-19580{i}-run", "name": f"Patch {n}", "then": [], "begun": T0 - 3600 - i, "steps": [{**DOES["steps"][1], "label": f"Build {n}"}, {"name": "w", "label": "Web tests", "minutes": 30 * (i + 1), "from": None, "state": "todo"}]} for i, n in enumerate("ABC")]
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in TWINS})
check("two runs with a step of the same name", (r["headline"], sorted((x["label"], x["about"][0]) for x in r["after"]), found), ("Build A", [("Patch C: Web tests", 5400), ("Web tests", 3600)], []))
r, found = small(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in ({**DOES, "then": ["Nightly run at 11:00 PM"]}, SOON)})
check("the run that waits is the one of “then”", (labels(r), found), (["Nightly run (only here: needs quiet)"], []))
REDO = {**DOES, "steps": [{**DOES["steps"][0], "state": "stopped"}, DOES["steps"][1], {**DOES["steps"][2], "label": "Part a"}]}
check("a step done again under its old text is no false alarm", small(log="", plan="", programs=(), cores=0, more={f"steps/{REDO['id']}.json": REDO})[1], [])
# The check, when all the records are seen together.
ASIDE = {**DOES, "id": "20270101-190001-aside", "name": "Aside", "then": ["After aside"], "begun": T0 - 7000, "steps": [{**DOES["steps"][1], "label": "Aside now"}, {"name": "w", "label": "Aside later", "minutes": 30, "from": None, "state": "todo"}]}
FOUR = {**DOES, "steps": DOES["steps"] + [{"name": "d", "label": "Part d", "minutes": 30, "from": None, "state": "todo"}]}
pair = dict(log="", plan="", programs=(), cores=0, more={f"steps/{x['id']}.json": x for x in (FOUR, ASIDE)})
r, found = small(**pair)
check("two runs: a right card", (r["headline"], found), ("Part b", []))
without = lambda label: lambda r: r.update(after=[x for x in r["after"] if x["label"] != label])
for what, kind, change in [("a step of the other run is lost", "missing", without("Aside later")), ("what comes after the other run is lost", "after", without("After aside")), ("a step that waits is shown as done", "state", with_step("c", state="done", start=T0 - 99, end=T0 - 9)),
                           ("the order of the steps", "state", lambda r: r["steps"].append(r["steps"].pop(-2)))]:
    check(f"two runs, found: {what}", kind in wrong(change, **pair))
over = lambda **more: {**DOES, "ended": T0 - 600, "result": "", "steps": [{**DOES["steps"][0]}], "then": ["Something next"], **more}
alone = lambda x, *others: dict(log="", plan="", programs=(), cores=0, more={f"steps/{y['id']}.json": y for y in (x, *others)})
check("a run that is over: a right card", small(**alone(over()))[1], [])
AWAY = {**WAITING, "ended": T0 - 99, "result": "it was taken away", "then": []}
for what, kind, x, change in [("it's over, and still works", "over", over(), lambda r: r.update(state="working", log=DOES["id"])), ("its end", "times", over(), lambda r: r.update(ended=T0 - 7800)), ("what comes next is lost", "after", over(), lambda r: r.update(after=[])),
                              ("it was stopped, and ran to its end", "result", over(result="it was stopped"), lambda r: r.update(note="Last job: Fits. It ran to its end.")),
                              ("it was cut off, and ran to its end", "result", over(ended=None, owner={"pid": 1, "mark": "x"}), lambda r: r.update(note="Last job: Fits. It ran to its end."))]:
    check(f"found: {what}", kind in wrong(change, **alone(x)))
check("found: a run that was taken away is to come", "after" in wrong(lambda r: r["after"].append({"label": "Later run"}), **alone(over(), AWAY)))

# ---- the check in the reporter: only a difference that lasts is shown, and it goes when the card is right again
w = C.Watcher({"work": tempfile.mkdtemp()})
tools = NoTools().p
says = []
for s, wrong in [(0, True), (60, True), (120, True), (180, True), (240, False), (300, True), (360, True)]:
    clock.now = T0 + s
    r = {"state": "working" if not wrong else "working", "headline": "Speed check: " if wrong else "Speed check: toasts"}
    w.look(r, tools)
    says.append(bool(r.get("doubt")))
check("the check: it has to last", says, [False, False, False, True, False, False, False])
check("the check: a moment ago is fine", r["checked"], T0 + 360)

# ---------------------------------------------------------------- steps.py
R.time = C.time = time   # from here on, real programs run
R.started_up = lambda: 0
PY, STEPS = sys.executable, os.path.join(HERE, "steps.py")


def steps(work, *args, plan=None, **more):
    return subprocess.run([PY, STEPS, "--work", work, *args], input=json.dumps(plan) if plan is not None else None, capture_output=True, text=True, timeout=60, **more)


def real(work, **more):
    sources, cfg = R.standard(work)
    tools = R.Programs()
    r = R.card(R.Sources(sources, {}, tools), R.Chain(cfg), R.Steps(), tools, R.Records(work, cfg))
    r.update(hand={})
    R.unproven(r)
    R.beside(r, tools)
    return r, C.differences(r, work, tools.now, tools.cores, 0, alive=S.lives)


def wait_for(what, until=15):
    end = time.time() + until
    while time.time() < end:
        try:
            if x := what():
                return x
        except (OSError, ValueError, KeyError, IndexError):
            pass   # not yet
        time.sleep(0.05)
    return None


step = lambda name, minutes=5, run=("true",), **more: {"name": name, "label": f"Test of {name}", "minutes": minutes, "run": list(run), **more}
good = {"name": "A good run", "then": ["Nightly run at 3:00 AM"], "steps": [step("one"), step("two")]}
check("plan: a good one", S.look_over(good)[1], [])
for what, plan, words in [
    ("no list", [], "JSON object"), ("no name", {**good, "name": ""}, "no text"), ("no steps", {**good, "steps": []}, "has no steps"),
    ("nothing about what comes next", {k: v for k, v in good.items() if k != "then"}, "has to say what comes after"),
    ("a name twice", {**good, "steps": [step("one"), {**step("one"), "label": "Another one"}]}, "name of an earlier step"),
    ("a label twice", {**good, "steps": [step("one"), {**step("one"), "name": "two"}]}, "label of an earlier step"),
    ("a name of a loop without names", {**good, "steps": [{**step("one"), "name": "perf-"}]}, "needs a name"),
    ("an unfinished label", {**good, "steps": [{**step("one"), "label": "Speed check: "}]}, "unfinished"),
    ("no label", {**good, "steps": [{"name": "one", "minutes": 5, "run": ["true"]}]}, "no text"),
    ("no minutes", {**good, "steps": [{**step("one"), "minutes": None}]}, "rough length"), ("minutes as words", {**good, "steps": [{**step("one"), "minutes": "~5"}]}, "rough length"),
    ("no command", {**good, "steps": [{**step("one"), "run": []}]}, 'needs "run"'), ("a step that is no step", {**good, "steps": ["one"]}, "JSON object"),
    ("a wrong time", {**good, "steps": [step("one", **{"from": "10 PM"})]}, "a day and a time"), ("an end that is over", {**good, "until": "2020-01-01T00:00"}, "over already"),
    ("something unknown", {**good, "stepps": []}, "unknown"), ("a variable that was empty", {**good, "then": ["Run of $name"]}, "unfinished"),
]:
    wrong = S.look_over(plan)[1]
    check(f"plan, refused: {what}", any(words in x for x in wrong))
work = tempfile.mkdtemp()
x = steps(work, "run", "-", plan={**good, "steps": [step("one"), step("one")]})
check("a refused plan does nothing", (x.returncode, os.path.exists(os.path.join(work, "steps"))), (2, False))

x = steps(work, "run", "-", plan={**good, "steps": [step("ok"), step("bad", run=["sh", "-c", "exit 9"], if_failed="go on"), step("next", run=["sh", "-c", "echo out"])]})
rec = S.records(work)[0][-1]
check("run: a step that fails, and the next one", (x.returncode, [(y["state"], y.get("rc")) for y in rec["steps"]], bool(rec["ended"])), (1, [("done", 0), ("failed", 9), ("done", 0)], True))
r, found = real(work)
check("run: the card when it's over", (r["state"], r["note"], [y["label"] for y in r["after"]], found), ("idle", "Last job: A good run. Stopped with an error: Test of bad.", ["Nightly run at 3:00 AM"], []))
x = steps(work, "run", "-", plan={**good, "steps": [step("bad", run=["false"]), step("never")]})
check("run: a failure ends it", [y["state"] for y in S.records(work)[0][-1]["steps"]], ["failed", "left out"])
x = steps(work, "run", "-", plan={**good, "until": datetime.fromtimestamp(time.time() + 602).isoformat(), "steps": [step("first", 1, ["sleep", "2.5"]), step("long", 10), step("short", 1)]})
check("run: a step that doesn't fit", ([y["state"] for y in S.records(work)[0][-1]["steps"]], x.returncode), (["done", "left out", "done"], 0))
check("run: a program that isn't there", steps(work, "run", "-", plan={**good, "steps": [step("gone", run=["/no/such/program"])]}).returncode, 1)

# While it runs: the card, a second run that waits, a changed plan, a step by hand beside it, and an end without a word.
work = tempfile.mkdtemp()
steps(work, "add", "-", plan={**good, "name": "Another run", "only_here": "needs a quiet PC", "then": ["Turns off"], "steps": [step("later", 120)]})
flag = os.path.join(work, "go")
p = subprocess.Popen([PY, STEPS, "--work", work, "run", "-"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True, start_new_session=True)
p.stdin.write(json.dumps({**good, "steps": [step("first"), step("waits", run=["sh", "-c", f"while [ ! -e {flag} ]; do sleep 0.05; done"]), step("old", run=["sleep", "60"])]}))
p.stdin.close()
going = lambda name: lambda: any(y["name"] == name and y["state"] == "now" for x in S.records(work)[0] for y in x["steps"])
check("card: the step begins", wait_for(going("waits")))
r, found = real(work)
check("card: what runs", (r["state"], r["headline"], [y["state"] for y in r["steps"]], r["progress"]["done"], r["alive"]), ("working", "Test of waits", ["done", "now", "todo"], 1, True))
check("card: “Up next”", [(y["label"], y.get("about")) for y in r["after"]], [("Another run (only here: needs a quiet PC)", [7200, 7200]), ("Nightly run at 3:00 AM", None)])
check("card: the check agrees", found, [])
C.time = types.SimpleNamespace(time=lambda: time.time() + 100)   # a step that has just begun gets a minute
for what, kind, change in (("idle while a run goes on", "idle", gone_idle), ("another step", "step", lambda r: r["steps"][1].update(state="todo")), ("a step is missing", "missing", lambda r: r["steps"].pop()),
                           ("“Up next” is empty", "after", lambda r: r.update(after=[]))):
    wrong = json.loads(json.dumps(r))
    change(wrong)
    check(f"card of a record, found: {what}", kind in kinds(C.recorded(wrong, os.path.join(work, "steps"), S.lives)))
C.time = time
run = next(y["id"] for y in S.records(work)[0] if y["begun"])
check("change: an old name can't come back", steps(work, "change", run, "-", plan={**good, "steps": [step("first")]}).returncode, 2)
check("change: it's taken", steps(work, "change", run, "-", plan={**good, "then": ["Something else"], "steps": [step("new", run=["sleep", "60"]), step("newer")]}).returncode, 0)
r, found = real(work)
check("change: the card has it at once", ([(y["name"], y["state"]) for y in r["steps"]], r["after"][-1]["label"], found), ([("first", "done"), ("waits", "now"), ("new", "todo"), ("newer", "todo")], "Something else", []))
hand = subprocess.Popen([PY, STEPS, "--work", work, "do", "A test by hand", "5", "--", "sleep", "60"])
check("by hand: it begins", wait_for(lambda: len(S.records(work)[0]) == 3))
r, found = real(work)
check("by hand: it doesn't take the run's place", (r["headline"], r["also"], found), ("Test of waits", ["A test by hand"], []))
hand.send_signal(signal.SIGTERM)
check("by hand: stopped, with the command's own code", hand.wait(10), 143)
put(work, "go", "")
check("change: the new step runs, not the old one", wait_for(going("new")))
os.killpg(p.pid, signal.SIGKILL)   # as when the computer loses power
p.wait()
r, found = real(work)
check("killed: the card knows at once", (r["state"], r["note"], [y["label"] for y in r["after"]], found), ("idle", "Last job: A good run. It was cut off. 1 step didn't begin.", ["Another run (only here: needs a quiet PC)", "Something else"], []))
waits = next(y["id"] for y in S.records(work)[0] if not y["begun"])
check("drop: a run that waits", (steps(work, "drop", waits).returncode, real(work)[0]["after"]), (0, [{"label": "Something else"}]))

# A script that does its own work.
own = {**good, "steps": [{k: v for k, v in step(n).items() if k != "run"} for n in ("one", "HTML/two")]}
p = subprocess.Popen(["sleep", "60"])
run = steps(work, "begin", "-", "--pid", str(p.pid), plan=own).stdout.strip()
steps(work, "start", run, "one"), steps(work, "end", run, "one", "0"), steps(work, "start", run, "HTML/two")
r, found = real(work)
check("script: its card", (r["headline"], [y["state"] for y in r["steps"]], found), ("Test of HTML/two", ["done", "now"], []))
x = steps(work, "start", run, "one")
check("script: a step again is refused, and the script goes on", (x.returncode, "begun before" in x.stderr, [y["state"] for y in S.find(work, run).r["steps"]]), (0, True, ["done", "now"]))
many = [subprocess.Popen([PY, STEPS, "--work", work, *a], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for a in (["end", run, "HTML/two", "1", "why it failed"], ["start", run, "nope"], ["show"], ["end", run, "one", "5"])]
[y.wait(20) for y in many]
check("script: several at once", [(y["state"], y.get("why")) for y in S.find(work, run).r["steps"]], [("done", None), ("failed", "why it failed")])
p.kill(), p.wait()
check("script: gone without a word", real(work)[0]["note"], "Last job: A good run. It was cut off.")
blocked = put(tempfile.mkdtemp(), "file", "")   # a work folder that can't be written
x = steps(blocked, "do", "A test by hand", "5", "--", "sh", "-c", "exit 7")
check("a record that can't be written doesn't stop the work, or change its exit code", (x.returncode, "couldn't be written" in x.stderr), (7, True))
check("nor does a bad description", steps(work, "do", "x", "soon", "--", "sh", "-c", "exit 6").returncode, 6)
check("nor for a script", steps(blocked, "begin", "-", plan=own).returncode, 0)
x = steps(blocked, "run", "-", plan={**good, "steps": [step("write", run=["sh", "-c", f"echo x > {work}/written"])]})
check("nor for a run", (x.returncode, os.path.exists(f"{work}/written")), (0, True))

# More of what the reviewers found, with real programs.
x = steps(work, "do", "A command that is killed", "1", "--", "sh", "-c", "kill -9 $$")
check("a killed command has the code that a shell gives it", x.returncode, 137)
x = subprocess.run([PY, STEPS, "--work", work, "run", "-"], input=json.dumps({**good, "steps": [{**step("one"), "label": "Copy the logs → share"}]}), capture_output=True, text=True, env={**os.environ, "PYTHONIOENCODING": "cp1252"})
check("a sign that the screen doesn't know doesn't lose the message", "Copy the logs ? share" in x.stdout)
check("a sign that the screen doesn't know", (x.returncode, S.records(work)[0][-1]["steps"][0]["state"]), (0, "done"))
me = str(os.getpid())
run = steps(work, "begin", "-", "--pid", me, plan=own).stdout.strip()
[steps(work, a, run, n, *c) for n in ("one", "HTML/two") for a, c in (("start", ()), ("end", ("0",)))]
steps(work, "finish", run)
check("a script that did it all ran to its end", real(work)[0]["note"], "Last job: A good run. It ran to its end.")
run = steps(work, "begin", "-", "--pid", me, plan=own).stdout.strip()
steps(work, "start", run, "one"), steps(work, "end", run, "one", "0")
steps(work, "change", run, "-", plan={**own, "steps": [{"name": "new", "label": "A new step", "minutes": 5}]})
steps(work, "start", run, "new")
check("a script's run takes a changed plan", [(y["name"], y["state"]) for y in S.find(work, run).r["steps"]], [("one", "done"), ("new", "now")])
r, found = real(work)
check("a then line that is a run which waits", (steps(work, "add", "-", plan={**good, "name": "Something else", "then": []}).returncode,), (0,))
steps(work, "change", run, "-", plan={**own, "then": ["Something else"], "steps": [{"name": "last", "label": "The last step", "minutes": 5}]})
r, found = real(work)
check("it's there once", ([y["label"] for y in r["after"]], found), (["Something else"], []))
for i in range(45):   # many short checks by hand, newer than the run
    rec = {"format": 1, "id": f"2099010{i % 9 + 1}-0000{i:02}-hand", "name": f"Hand {i}", "only_here": None, "until": None, "then": [], "made": time.time() + i, "begun": time.time(), "ended": time.time(), "by_hand": True, "steps": []}
    put(work, f"steps/{rec['id']}.json", rec)
r, found = real(work)
check("a run isn't lost behind many newer ones", (r["state"], r["headline"], found), ("working", "A new step", []))
steps(work, "finish", run)
w2 = tempfile.mkdtemp()
waits = steps(w2, "add", "-", plan={**good, "steps": [step("first")]}).stdout.strip()
steps(w2, "change", waits, "-", plan={**good, "steps": [step("second")]})
steps(w2, "run", "-", plan={**good, "steps": [step("third")]})
check("the plan that is run wins over an older change", [(y["name"], y["state"]) for y in S.records(w2)[0][-1]["steps"]], [("third", "done")])
soon = lambda m: datetime.fromtimestamp(time.time() + m * 60).isoformat()
check("plan, refused: a time after its end", any("too little" in y for y in S.look_over({**good, "until": soon(60), "steps": [step("one", 5, **{"from": soon(58)})]})[1]))
check("plan, refused: a line of what comes next twice", any("line twice" in y for y in S.look_over({**good, "then": ["The same", "The same"]})[1]))
check("another program with the same number isn't the run", S.lives({"pid": os.getpid(), "mark": "another"}), False)
w3 = tempfile.mkdtemp()
steps(w3, "add", "-", plan={**good, "steps": [step("first")]}), steps(w3, "run", "-", plan={**good, "steps": [step("trial")]})
check("a quick run of the same name doesn't take away the one that waits", sorted((bool(x["begun"]), x["steps"][0]["name"]) for x in S.records(w3)[0]), [(False, "first"), (True, "trial")])
steps(w3, "run", "-", plan={**good, "steps": [step("first")]})
check("but the same one begins it", sorted((bool(x["begun"]), x["steps"][0]["name"]) for x in S.records(w3)[0]), [(True, "first"), (True, "trial")])
old = put(w2, "steps/20200101-000000-old.json", {**WAITING, "id": "20200101-000000-old", "begun": 1, "ended": 2}, 1e9)
steps(w2, "run", "-", plan=good)
check("old records are put away, not deleted", (os.path.exists(old), os.path.exists(os.path.join(w2, "steps", "old", "20200101-000000-old.json"))), (False, True))
# A step by hand beside an older script's run, which then stays the card.
stamp = datetime.fromtimestamp(time.time() - 3600, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
put(w2, "steps.log", f"STEP sp1 START {stamp}\n"), put(w2, "steps-plan.txt", "sp1 = Speed check ~120 min\nsp2 = Another check ~60 min\n# after: Nightly run\n")
p = subprocess.Popen([PY, STEPS, "--work", w2, "do", "Quick look at a log", "5", "--", "sleep", "60"])
wait_for(lambda: S.records(w2)[0][-1].get("by_hand"))
r, found = real(w2)
check("by hand beside an older script's step", (r["headline"], r["also"], [y["label"] for y in r["after"]], found), ("Speed check", ["Quick look at a log"], ["Nightly run at 3:00 AM"], []))
p.terminate(), p.wait()

# What the second round of reviewers found: several runs at once, ends, and how work is stopped.
def rec(name, *states, then=(), **more):
    """A record of a run that goes on (its program is this one)."""
    begun = T0 - 1800
    return {"format": 1, "id": f"20270101-1{len(name):02}000-{name.lower().replace(' ', '-')}", "name": name, "only_here": None, "until": None, "then": list(then), "made": begun, "begun": begun, "ended": None, "owner": S.me(),
            "steps": [{"name": f"s{i}", "label": f"{name} {'ABCDE'[i]}", "minutes": 60, "from": None, "state": s, **({"start": begun + i, "end": None} if s != "todo" else {}), **({"end": T0 - 900} if s in ("done", "failed") else {})} for i, s in enumerate(states)], **more}


def many(*recs, **more):
    return small(**{"log": "", "plan": "", "programs": (), "cores": 0, **more, "more": {**more.get("more", {}), **{f"steps/{x['id']}.json": x for x in recs}}})


R.time = C.time = fake
ONE, TWO, NIGHT = rec("Speed", "now", "todo", then=["Nightly run"]), rec("Memory", "now", "todo", then=["Weekend build"], begun=T0 - 600), T0 + 7200
r, found = many(ONE, TWO)
check("two runs at once", (r["headline"], r["also"], sorted(labels(r)), found), ("Memory A", ["Speed A"], ["Nightly run", "Speed B", "Weekend build"], []))
check("two runs at once, one's rest is lost: found", "missing" in kinds(many(ONE, TWO, break_=lambda r: r.update(after=[x for x in r["after"] if x["label"] != "Speed B"]))[1]))
build = dict(programs=[("run-full3.ps1", T0 - 7200)], cores=5, more={"full-20270101-180003.log": FULL})
r, found = many(ONE, **build)
check("a run beside a full build", (r["also"], labels(r), found), (["Speed A"], ["Speed B", "Nightly run"], []))
WAITS10 = rec("Later", "todo", "todo")
WAITS10["steps"][0]["from"] = NIGHT
r, found = many(WAITS10, **build)
check("a run that waits for its time, beside a full build", (labels(r), r["after"][0]["from"], found), (["Later A", "Later B"], NIGHT, []))
r, found = many(WAITS10, programs=[("siso", T0 - 500)], cores=4, more={"build-full-1.log": "=== full build\n", "logs/one-off-toasts.log": "[100/5000] 2m10.00s S CXX a.o\n"})
check("a run that waits, beside another build", (r["headline"], labels(r), found), ("Building and testing toasts", ["Later A", "Later B"], []))
r, found = many(WAITS10, ONE)
check("the run that works goes before the one that waits", (r["headline"], labels(r), found), ("Speed A", ["Later A", "Later B", "Nightly run"], []))
r, found = many(TWO, log=LOG, plan=PLAN, programs=[("run_benchmark", T0 - 3595)], cores=0.3)
check("a run beside an older script's", (r["headline"], r["also"], labels(r), found), ("Memory A", ["Second check"], ["Third check", "Weekend build", "Trial of a test", "Nightly run at 3:00 AM"], []))
DONE, HAND = {**rec("Speed", "done", then=["Nightly run"]), "ended": T0 - 900}, rec("By hand", "now", by_hand=True, begun=T0 - 60)
check("a step by hand after a run", (labels(many(DONE, HAND)[0]), labels(many(DONE, {**HAND, "ended": T0 - 10, "steps": [{**HAND["steps"][0], "state": "done", "end": T0 - 10}]})[0])), (["Nightly run"],) * 2)
server_of = types.ModuleType("server_of")
text = open(os.path.join(HERE, "server.py"), encoding="utf-8").read()
exec("import time\ndef estimate" + text.split("def estimate")[1].split("def overall")[0], server_of.__dict__)
exec("import time\ndef overall" + text.split("def overall")[1].split("class Handler")[0], server_of.__dict__)
old, left = {}, []
for minute in range(0, 61):   # 2 a second, and after 30 minutes the run begins again
    r = {"state": "working", "headline": "Testing toasts", "progress": {"done": 120 * (minute % 30), "total": 6000, "unit": "tests"}}
    server_of.estimate(r, old, T0 + 60 * minute)
    old = r
    if minute in (20, 50):
        left.append(round((r["eta"] - T0) / 60 - minute))
r = {"state": "working", "headline": "Testing lines", "progress": {"done": 3600, "total": 6000, "unit": "tests"}}
server_of.estimate(r, old, T0 + 4500)
check("the next job has its own speed", r.get("eta"), None)
r = {"state": "working", "headline": "Testing toasts", "progress": {"done": 3700, "total": 6000, "unit": "tests"}}
server_of.estimate(r, {**old, "received": T0 + 3600}, T0 + 40000)
check("nor do hours without a report count", r.get("eta"), None)
check("a run that begins again has its own speed", left, [30, 30])
UNTIL = rec("Speed", "now", "todo", "todo", until=T0 + 6000)
r, found = many(UNTIL)
server_of.overall(r, T0)
check("a set end: what doesn't fit isn't to come", ([x["label"] for x in r["steps"]], [x["label"] for x in r["later"]], r["eta"], r.get("eta_kind"), found), (["Speed A", "Speed B"], ["Speed C"], T0 + 5400, None, []))
r, found = many({**UNTIL, "steps": UNTIL["steps"][:1], "until": T0 + 50000})
server_of.overall(r, T0)
check("a set end far away: the run ends with its last step", (r["eta"], r.get("eta_kind")), (T0 + 1800, None))
r, found = gone("STEP build START 2027-01-02T04:00:00Z\n", "23:59:00", "build = Build ~600 min\nspeed = Speed check from 10 PM ~45 min\n")
early = r["steps"][1]["from"]
r, found = small(log="STEP build START 2027-01-02T04:00:00Z\n", plan="build = Build ~600 min\nspeed = Speed check from 10 PM ~45 min\n", programs=[("siso", utc("2027-01-02T04:00:02Z"))], cores=3, at=pacific("2027-01-02T04:30:00"))
check("10 PM passed while the step before it runs", (early, r["steps"][1]["from"]), (at("22:00:00"),) * 2)
ERROR = FULL + "=== fast pass: 10 patches 2027-01-01T20:00:00\nException: D:\\x\\gates.ps1:212\n|      | There is not enough space on the disk.\n"
for minutes in (12, 400):
    r, found = gone("", "20:00:00", "", more={"full-20270101-180003.log": ERROR}) if minutes < 0 else (None, None)
    with tempfile.TemporaryDirectory() as folder:
        clock.now = T0 + minutes * 60
        put(folder, "full-20270101-180003.log", ERROR, T0 + 20)
        r, found = card(folder)
    check(f"a full build's script that stopped with an error, {minutes} minutes later", (r["state"], "not enough space" in r["note"]), ("failed", True))
with tempfile.TemporaryDirectory() as folder:
    clock.now = pacific("2027-01-01T19:35:00")
    put(folder, "full-20270101-180003.log", FULL[:FULL.index("=== published")], clock.now - 20)
    r, found = card(folder, [("run-full3.ps1", T0 - 7200)], 5)
check("the whole never ends before its part", r["eta"] >= r["part"]["eta"])

R.time = C.time = time
for odd in ("Speed check ~ min", "Fuzz the ~minimal page set", "Speed check:", "a -", "Run of ${x}", "None", "Copy (", "All 20 tests, twice", "10 min of noise", "See: the log", "A ~ B", "Wait ~5 min", "~20 min of fuzzing"):
    if not S.text_wrong(odd, "x"):
        check(f"a text that steps.py takes is fine for the check: {odd}", bool(C.unfinished(odd)), False)
check("and it takes ordinary ones", [S.text_wrong(x, "x") for x in ("Fuzz the ~minimal page set", "All 20 tests, twice", "Toasts: speed check (repeat)")], [None] * 3)
w3 = tempfile.mkdtemp()
p = subprocess.Popen([PY, STEPS, "--work", w3, "run", "-"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
p.stdin.write(json.dumps({**good, "steps": [step("a", run=["false"], if_failed="go on"), step("w", run=["sh", "-c", f"while [ ! -e {w3}/go ]; do sleep 0.05; done"])]})), p.stdin.close()
wait_for(lambda: any(y["name"] == "w" and y["state"] == "now" for y in S.records(w3)[0][0]["steps"]))
run = S.records(w3)[0][0]["id"]
check("change: a failed step's name can't come again", steps(w3, "change", run, "-", plan={**good, "steps": [step("a")]}).returncode, 2)
put(w3, "go", ""), p.wait(10)
r = S.fresh(w3, {"name": "Left", "only_here": None, "until": None, "then": [], "steps": [{**step("x"), "state": "left out", "from": None}, {**step("y"), "state": "now", "start": time.time(), "from": None}]}, owner=S.me())
r.r["begun"] = time.time()
r.save()
check("change: one that was left out can", (steps(w3, "change", r.r["id"], "-", plan={**good, "steps": [step("x")]}).returncode, [(y["name"], y["state"]) for y in S.changed(r.r, r.path)["steps"]]), (0, [("y", "now"), ("x", "todo")]))
r.r["owner"] = {"pid": 1, "mark": "x"}
r.save()
check("change: not for a run that was cut off", steps(w3, "change", r.r["id"], "-", plan=good).returncode, 2)
with open("/dev/full", "w") as full_disk:
    check("a full disk for its messages", subprocess.run([PY, STEPS, "--work", w3, "run", "-"], input=json.dumps(good), stdout=full_disk, stderr=full_disk, text=True, timeout=30).returncode, 0)
    check("and by hand, also without a record", subprocess.run([PY, STEPS, "--work", "/proc/nope", "do", "Simple thing", "1", "--", "touch", f"{w3}/made"], stdout=full_disk, stderr=full_disk, timeout=30).returncode, 0)
check("the command ran", os.path.exists(f"{w3}/made"))
env = {k: v for k, v in os.environ.items() if k != "INCUBATOR_STEPS"}
check("a script's steps without a work folder", [subprocess.run([PY, STEPS, *a], capture_output=True, env=env, timeout=30).returncode for a in (["start", "x", "y"], ["finish", "x"], ["end", "x", "y", "0"])], [0, 0, 0])
run = steps(w3, "begin", "-", "--pid", me, plan=own).stdout.strip()
steps(w3, "start", run, "one"), steps(w3, "finish", run)
check("a script that quits in the middle of a step", [y["state"] for y in S.find(w3, run).r["steps"]], ["stopped", "left out"])
x = steps(w3, "run", "-", plan={**good, "steps": [step("a/b", run=["echo", "FIRST"]), step("a_b", run=["echo", "SECOND"])]})
run = S.records(w3)[0][-1]["id"]
check("each step has its own output", sorted(open(os.path.join(w3, "steps", n)).read() for n in os.listdir(os.path.join(w3, "steps")) if n.startswith(run) and n.endswith(".log")), ["FIRST\n", "SECOND\n"])
check("plan, refused: longer than there is time", any("longer than there is" in y for y in S.look_over({**good, "until": soon(10), "steps": [step("one", 60)]})[1]))
NAP = f"61.{os.getpid()}1"   # its own, because other copies of this test can run at the same time
p = subprocess.Popen([PY, STEPS, "--work", w3, "do", "Wrapped command", "5", "--", "sh", "-c", 'trap "sleep 1" TERM; sleep '+NAP+'; true'])
wait_for(lambda: subprocess.run(["pgrep", "-f", "^sleep " + NAP], capture_output=True).returncode == 0)
p.terminate(), time.sleep(0.3), p.terminate(), p.wait(40)
check("stopped twice: nothing that it started goes on", subprocess.run(["pgrep", "-f", "^sleep "+NAP], capture_output=True).returncode, 1)
check("and the record says so", S.records(w3)[0][-1]["steps"][0]["state"], "stopped")

# What the last rounds of reviewers found, with real programs.
w6 = tempfile.mkdtemp()
run = steps(w6, "begin", "-", "--pid", me, plan={**own, "name": "Speed checks of every open patch on the Linux PC"}).stdout.strip()
steps(w6, "start", run, "one")
check("a name that is cut off at a space", S.records(w6)[0][0]["steps"][0]["state"], "now")
two = [subprocess.Popen([PY, STEPS, "--work", w6, "do", "Same label", "1", "--", "true"]) for _ in range(6)]
check("by hand: each has an id of its own", S.fresh(w6, {"name": "x"}, by_hand=True).r["id"].endswith(f"-x-{os.getpid()}"))
check("by hand, six at once", ([p.wait(20) for p in two], sum(y["name"] == "Same label" for y in S.records(w6)[0])), ([0] * 6, 6))
x = S.fresh(w6, {"name": "Waits", "only_here": None, "until": None, "then": [], "steps": [{**step("x"), "state": "todo", "from": time.time() + 999}]})
x.finish("it was stopped")
check("stopped while it waits for a time", x.r["steps"][0]["state"], "left out")
w4 = tempfile.mkdtemp()
x = steps(w4, "run", "-", plan={**good, "until": datetime.fromtimestamp(time.time() + 6).isoformat(), "steps": [step("a", 0.02, ["sleep", "2"]), step("b", 0.085), step("c", 0.005)]})
check("a step that would go past the end doesn't begin", [y["state"] for y in S.records(w4)[0][-1]["steps"]], ["done", "left out", "done"])
check("plan, refused: its time has passed, and it doesn't fit", any("too little" in y for y in S.look_over({**good, "until": soon(10), "steps": [{**step("one", 60), "from": datetime.fromtimestamp(time.time() - 3600).isoformat()}]})[1]))
p = subprocess.Popen([PY, STEPS, "--work", w4, "run", "-"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
p.stdin.write(json.dumps({**good, "then": ["Old"], "steps": [step("a", run=["sh", "-c", f"while [ ! -e {w4}/go ]; do sleep 0.05; done; exit 1"]), step("b")]})), p.stdin.close()
wait_for(lambda: any(y["state"] == "now" for y in S.records(w4)[0][-1]["steps"]))
run = S.records(w4)[0][-1]["id"]
steps(w4, "change", run, "-", plan={**good, "then": ["New"], "steps": [step("c")]})
put(w4, "go", ""), p.wait(10)
check("a change during a step that fails", ([(y["name"], y["state"]) for y in S.find(w4, run).r["steps"]], S.find(w4, run).r["then"], os.path.exists(os.path.join(w4, "steps", run + ".change"))), ([("a", "failed"), ("c", "left out")], ["New"], False))
for closed in (">&-", "2>&-", ">&- 2>&-", "<&- >&- 2>&-"):
    rc = subprocess.run(["bash", "-c", f"rm -f {w4}/ran; {PY} {STEPS} --work {w4} do 'By hand' 1 -- sh -c 'echo x; touch {w4}/ran; exit 4' {closed}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30).returncode
    check(f"a closed screen: {closed}", (rc, os.path.exists(f"{w4}/ran"), S.records(w4)[1]), (4, True, []))
p = subprocess.Popen([PY, STEPS, "--work", w4, "do", "Closed terminal", "1", "--", "sleep", NAP + "5"])
wait_for(lambda: subprocess.run(["pgrep", "-f", "^sleep " + NAP+"5"], capture_output=True).returncode == 0)
p.send_signal(signal.SIGHUP), p.wait(40)
check("its terminal is closed", (subprocess.run(["pgrep", "-f", "^sleep "+NAP+"5"], capture_output=True).returncode, S.records(w4)[0][-1]["steps"][0]["state"]), (1, "stopped"))
check("the example in the documentation", [y for y in S.look_over(json.loads(S.__doc__[S.__doc__.index('  {"name"'):S.__doc__.index('\n\n"then" says')].replace("2027-", "2099-")))[1]], [])
w5 = tempfile.mkdtemp()
for i in range(42):
    x = S.fresh(w5, {"name": f"Hand {i}" if i else "A long one", "only_here": None, "until": None, "then": [], "steps": []})
    x.r.update(begun=1000 + i, ended=1100 + i if i else 9999)
    x.save()
check("a long run that ends after 41 short ones is there", "A long one" in [y["name"] for y in S.records(w5)[0]])

# ---------------------------------------------------------------- stability
R.time = C.time = fake
booted[0] = 0
rng, files = random.Random(7), {"steps.log": read("a-steps.log.txt"), "steps-plan.txt": read("a-plan.txt"), "full-20270101-180003.log": read("a-full-20270101-180003.log.txt"), "night-speed.log": read("a-night-speed.log.txt"),
                                "run-state.json": '{"started": "2027-01-02T02:00:03Z", "daily": true, "plan": [{"names": ["a"], "own": true}]}', "nightly.log": "2027-01-01T18:00:03 Starting the nightly run. Its log: x\\full-20270101-180003.log\n",
                                "nightly.json": "{}", "last-runs.json": "{}", "steps/20270101-180000-x.json": json.dumps({"format": 1, "id": "20270101-180000-x", "name": "Run", "then": [], "made": 1, "begun": 1, "ended": None, "owner": {"pid": 1, "mark": "x"}, "steps": []})}


def damage(text):
    b, how = bytearray(text.encode()), rng.randrange(6)
    at = rng.randrange(len(b) + 1)
    if how == 0:
        return b[:at]                                                   # cut off
    if how == 1:
        return b""                                                      # empty
    if how == 2:
        b[at:at] = bytes(rng.randrange(256) for _ in range(300))        # something else in the middle
    if how == 3:
        b = bytearray(b"\0" * len(b))                                   # as after a power cut
    if how == 4:
        b = b[at:] + b[:at]                                             # in another order
    if how == 5:
        b = bytearray(re.sub(rb"\d{4}-\d\d-\d\dT", lambda m: rng.choice([b"9999-99-99T", b"T", b"0000-00-00T", m[0]]), bytes(b)))
    return bytes(b)


clock.now, unclear, hidden = T0, 0, 0
for i in range(150):
    with tempfile.TemporaryDirectory() as folder:
        for name, text in files.items():
            path = put(folder, name, "", T0 - 60)
            x = damage(text) if rng.random() < 0.4 else text.encode()
            if rng.random() < 0.1:
                os.remove(path)
                continue
            with open(path, "wb") as f:
                f.write(x)
            os.utime(path, (T0 - 60,) * 2)
        try:
            r, found = card(folder, [("run-full3.ps1", T0 - 7000)], 2)
            json.dumps(r, allow_nan=False)
            unclear += r["state"] == "unknown"
            if os.environ.get("SHOW") and r["state"] == "unknown":
                print(r["note"])
            hidden += r["state"] not in ("working", "failed", "unknown") and not found
        except Exception as e:
            check(f"damaged files {i}: the reporter goes on", f"{type(e).__name__}: {e}", "")
check("damaged files: a card that can't be made says so, and never looks idle", hidden, 0)
check("damaged files: it can still read nearly all", unclear < 15)

# Midnight and the change of the clocks: nothing moves but the time.
for what, begun in (("midnight", "2027-01-02T07:30:00Z"), ("the clocks go forward", "2027-03-14T09:30:00Z"), ("the clocks go back", "2026-11-01T08:30:00Z"), ("a new year", "2027-01-01T07:30:00Z")):
    b = utc(begun)
    r, found = small(log=f"STEP two START {begun}\n", programs=[("siso", b + 2)], at=b + 7200, cores=1)
    check(f"{what}: the step goes on", (r["state"], r["headline"], r["since"], found), ("working", "Second check", b, []))

# Ten days of work in one folder, looked at again and again: neither the reporter's memory nor its time grows.
import tracemalloc
work, state, sizes, took = tempfile.mkdtemp(), {}, [], []
tools = NoTools().p
sources, cfg = R.standard(work)
kept = (R.Sources(sources, state, tools), R.Chain(cfg), R.Steps(), tools, R.Records(work, cfg))
watch, lines = C.Watcher({"work": work}), []
tracemalloc.start()
for hour in range(240):
    clock.now = T0 + hour * 3600
    stamp = lambda s: datetime.fromtimestamp(clock.now + s, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    lines += [f"STEP s{hour} START {stamp(-3000)}\n", f"STEP s{hour} END rc=0 {stamp(-60)}\n"]
    put(work, "steps.log", "".join(lines), clock.now - 60)
    put(work, "steps-plan.txt", "".join(f"s{i} = Work of hour {i} ~50 min\n" for i in range(max(0, hour - 30), hour + 2)), clock.now - 60)
    put(work, f"steps/{datetime.fromtimestamp(clock.now):%Y%m%d-%H%M%S}-r.json", {**json.loads(files["steps/20270101-180000-x.json"]), "id": f"{datetime.fromtimestamp(clock.now):%Y%m%d-%H%M%S}-r", "begun": clock.now - 100, "made": clock.now - 100, "ended": clock.now - 50})
    t = time.perf_counter()
    r = R.card(*kept)
    watch.look(r, tools)
    took.append(time.perf_counter() - t)
    sizes.append((len(json.dumps(r)), len(json.dumps(state)), tracemalloc.get_traced_memory()[0]))
tracemalloc.stop()
check("ten days: the card doesn't grow", max(x[0] for x in sizes[-50:]) < 1.5 * max(x[0] for x in sizes[40:90]))
check("ten days: nor what it remembers", (max(x[1] for x in sizes) < 20_000, sizes[-1][2] - sizes[120][2] < 1_500_000), (True, True))
check("ten days: a look stays quick", sorted(took[-50:])[25] < 0.25)

# ---------------------------------------------------------------- the server: old and new reporters, restarts, and days of cards
R.time = C.time = time
with socket.socket() as free:
    free.bind(("127.0.0.1", 0))
    port = free.getsockname()[1]
home = tempfile.mkdtemp()
for n in ("server.py", "alerts.py", "page.html"):
    shutil.copy(os.path.join(HERE, n), home)
put(home, "c.json", {"port": port, "computers": [{"name": "New"}, {"name": "Old"}], "alerts": {"repo": os.path.join(home, "nowhere"), "as": {"New": "linux-1"}}})
host = None
atexit.register(lambda: host and host.kill())
web = urllib.request.build_opener(urllib.request.ProxyHandler({}))
get = lambda: json.load(web.open(f"http://127.0.0.1:{port}/status.json", timeout=5))


def serve():
    global host
    p = host = subprocess.Popen([PY, os.path.join(home, "server.py"), os.path.join(home, "c.json")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    check("server: it starts", bool(wait_for(get)))
    return p


def send(r):
    body = r if isinstance(r, bytes) else json.dumps(r).encode()
    try:
        return web.open(urllib.request.Request(f"http://127.0.0.1:{port}/report", body, {"Content-Type": "application/json"}), timeout=5).status
    except urllib.error.HTTPError as e:
        return e.code


server = serve()
now = time.time()
new = {"name": "New", "version": "2027-01-02.1", "state": "working", "headline": "Second check", "since": now - 60, "active": now, "checked": now, "doubt": ["It counts 1 of 3 steps"],
       "steps": [{"name": "two", "label": "Second check", "state": "now", "start": now - 60}], "part": {"eta": now + 600}, "rest": {"low": 60, "high": 60, "steps": 1, "unknown": 0, "running": True, "until": None, "legs": [[0, 60, 60]]}}
old = {"name": "Old", "version": "2026-12-20.1", "state": "working", "headline": "Building"}   # an early reporter: without most of the fields
check("server: both reporters", (send(new), send(old)), (200, 200))
check("server: both cards", [(c["name"], c.get("headline")) for c in get()["computers"]], [("New", "Second check"), ("Old", "Building")])
check("server: what it refuses", [send(x) for x in (b"", b"{", b"[]", b'{"name": "Other"}', b'{"name": 5}', b"x" * 600_000)], [400] * 6)
for x in ({"name": "Old", "steps": 5}, {"name": "Old", "part": [], "state": "working"}, {"name": "Old", "rest": {"steps": "x"}, "state": "working"}, {"name": "Old", "progress": {"done": None, "total": 3}, "state": "working"}):
    check("server: a strange card doesn't stop it", send(x), 200)
send(old)
server.kill(), server.wait()
put(home, "latest.json.new", "{")   # it was writing just then
server = serve()
check("server: the cards are there after a restart", [c.get("headline") for c in get()["computers"]], ["Second check", "Building"])
server.kill(), server.wait()
put(home, "latest.json", '{"New": {"na')
put(home, "history.jsonl", "x" * 5_100_000)
server = serve()
check("server: a damaged file of cards", ([c.get("headline") for c in get()["computers"]], send(new)), ([None, None], 200))
check("server: its history stays small", os.path.getsize(os.path.join(home, "history.jsonl")) < 10_000)
server.kill(), server.wait()

# The real reporter as a program of its own, which goes on when the server is away and comes back.
put(home, "r.json", {"name": "New", "server": f"http://127.0.0.1:{port}", "work": work, "every": 0.3})
for n in ("report.py", "steps.py", "check.py"):
    shutil.copy(os.path.join(HERE, n), home)
p = subprocess.Popen([PY, os.path.join(home, "report.py"), os.path.join(home, "r.json")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(2)
server = serve()
first = wait_for(lambda: next((c for c in get()["computers"] if c["name"] == "New" and c.get("checked") and c["version"] == R.VERSION and not c.get("doubt")), None))
check("reporter: it goes on when the server comes back, and checks its card", bool(first))
check("reporter: it still runs", p.poll(), None)
p.terminate(), p.wait(10)
for gone in ("steps.py", "check.py"):   # an install that left a file out: the page says so, and the card is still there
    os.remove(os.path.join(home, gone))
x = subprocess.run([PY, os.path.join(home, "report.py"), os.path.join(home, "r.json"), "--once"], capture_output=True, text=True, timeout=30)
check("reporter: without its two other files", json.loads(x.stdout)["doubt"], ["The check of this card is missing"])
server.kill(), server.wait()

# ---- the alerts: what leaves the computer, when, and that they don't touch the clone they use
import alerts as ALERTS
SAID = ["It doesn't show a step that runs beside it: Secret website", "“Up next” doesn't have what the plan says: Secret", "It looks as if nothing goes on, and siso is at work", "It has 3 steps (Secret)"]
CARD = lambda **more: {"One": {"received": T0, "doubt": SAID[:1], **more}, "Two": {"received": T0}}
check("an alert has no names in it", [ALERTS.kind(x) for x in SAID], ["It doesn't show a step that runs beside it", "", "It looks as if nothing goes on, and siso is at work", "It has steps"])
check("which cards it names", ALERTS.wrong(CARD(), {"One": "linux-1", "Two": "linux-2"}, T0), {"linux-1": ["It doesn't show a step that runs beside it"]})
check("not one that's off, old, or that has no neutral name", [ALERTS.wrong(CARD(**x), names, T0) for x, names in (({"off": T0}, {"One": "a"}), ({"received": T0 - 400}, {"One": "a"}), ({}, {"Two": "b"}))], [{}, {}, {}])
out = []
A = ALERTS.Alerts("x", {"One": "linux-1"}, send=lambda says, now: out.append((int(now - T0), says)))
for t in range(0, 3000, 30):
    A.look({"One": {"received": T0 + t, "doubt": SAID[:1] if 60 <= t < 300 or 500 <= t < 700 else None}}, T0 + t)
check("an alert comes at once, and its end after ten quiet minutes", out, [(0, {}), (60, {"linux-1": ["It doesn't show a step that runs beside it"]}), (1290, {})])
out.clear()
A = ALERTS.Alerts("x", {"One": "linux-1"}, send=lambda says, now: out.append(now))
for t in range(0, 86000, 30):
    A.look({"One": {"received": T0 + t, "doubt": SAID[:1] if t % 1400 < 60 else None}}, T0 + t)
check("no more than so many in a day", len(out), ALERTS.MOST)
with tempfile.TemporaryDirectory() as folder:
    G = lambda *a, at=folder: subprocess.run(["git", "-C", at, *a], capture_output=True, text=True, env={**os.environ, **ALERTS.WHO}, check=True).stdout.strip()
    host, clone = os.path.join(folder, "host.git"), os.path.join(folder, "clone")
    G("init", "-q", "--bare", "-b", "main", host), G("clone", "-q", host, clone)
    put(clone, "a.txt", "one\n", T0), G("add", "a.txt", at=clone), G("commit", "-qm", "one", at=clone), G("push", "-q", "origin", "HEAD:main", "HEAD:status-alerts", at=clone)
    put(clone, "b.txt", "not added\n", T0), put(clone, "a.txt", "changed\n", T0), G("add", "a.txt", at=clone)
    before = G("status", "--porcelain", at=clone), G("rev-parse", "HEAD", at=clone)
    A = ALERTS.Alerts(clone, {"One": "linux-1"})
    A.look(CARD(), T0)
    sent = json.loads(G("show", "status-alerts:alerts/now.json", at=host))
    check("the alert arrives", (sent["wrong"], G("log", "-1", "--format=%s", "status-alerts", at=host), G("show", "status-alerts:a.txt", at=host)), ({"linux-1": ["It doesn't show a step that runs beside it"]}, "Cards to look at: linux-1", "one"))
    check("the clone stays as it was", (G("status", "--porcelain", at=clone), G("rev-parse", "HEAD", at=clone)), before)
    ALERTS.Alerts(clone, {"One": "linux-1"}).look(CARD(), T0 + 5)
    check("not again after a restart", G("rev-list", "--count", "status-alerts", at=host), "2")
    ALERTS.Alerts(clone, {"One": "linux-1"}).look({}, T0 + 9)
    check("but that it's over", json.loads(G("show", "status-alerts:alerts/now.json", at=host))["wrong"], {})

print(f"{count - bad} of {count} checks passed")
sys.exit(bool(bad))
