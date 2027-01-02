#!/usr/bin/env python3
"""Tests the private status page's reporter and server (dashboard/) with made-up logs in the scripts' own words, looked at
from chosen moments. Run it after a change to dashboard/, or to a line that the build and test scripts write to their logs:

  python3 tools/test-status-page.py
"""
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import time
import types

os.environ["TZ"] = "America/Los_Angeles"
time.tzset()
sys.dont_write_bytecode = True
HERE = os.environ.get("STATUS_PAGE_DIR") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dashboard")
spec = importlib.util.spec_from_file_location("report", os.path.join(HERE, "report.py"))
R = importlib.util.module_from_spec(spec)
spec.loader.exec_module(R)
NOW = [0]
R.time = types.SimpleNamespace(time=lambda: NOW[0], sleep=time.sleep)
R.started_up = lambda: 0
bad = count = 0


def check(what, got, want):
    global bad, count
    count += 1
    if got != want:
        bad += 1
        print(f"FAILED {what}\n   got  {got!r}\n   want {want!r}")


def look(at, files, state=None, reporter=None):
    """What the reporter says at a moment. files: name -> (text, when it last changed)."""
    NOW[0] = R.when(at)
    with tempfile.TemporaryDirectory() as folder:
        for name, (text, changed) in files.items():
            path = os.path.join(folder, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(text if isinstance(text, str) else json.dumps(text))
            os.utime(path, (R.when(changed),) * 2)
        sources, steps = R.standard(folder)
        r = R.Sources(sources, {} if state is None else state).report()
        r = R.Chain(steps).add(r)
    return r


def bar(p):
    return p and (p["done"], p["total"], p["unit"])


def texts(r):
    return [e["text"] for e in r["recent"]]


D = "2026-03-10T"
# ---- one job after the other in a log that goes on for days
steps = """STEP old START 2026-03-06T20:00:00Z
STEP old END rc=0 2026-03-06T21:00:00Z
STEP first START 2026-03-10T17:00:00Z
STEP first END rc=0 2026-03-10T17:20:00Z
STEP second START 2026-03-10T17:20:10Z
STEP second END rc=0 stopped 2026-03-10T17:25:00Z
STEP third START 2026-03-10T17:25:05Z
STEP third END rc=1 2026-03-10T17:30:00Z
STEP old START 2026-03-10T17:30:05Z
"""
plan = "gone = Never ran\nold = Repeat a test\nfirst = First check\nsecond = Second check\nthird = Third check\nold = Repeat a test\nlast = Last check\n"
files = {"steps.log": (steps, D + "10:30:05"), "steps-plan.txt": (plan, D + "09:00:00")}
r = look(D + "11:00:00", files)
check("days: the time is the current step's own", r["since"], R.when(D + "10:30:05"))
check("days: older work isn't in the list", [(s["label"], s["state"]) for s in r["steps"]],
      [("First check", "done"), ("Second check", "stopped"), ("Third check", "failed"), ("Repeat a test", "now"), ("Last check", "todo")])
check("days: the bar", bar(r["progress"]), (3, 5, "steps"))
check("days: how long it took before", (r["part"]["eta"], r["part"]["eta_note"]), (R.when(D + "11:30:05"), "This step only. It took 60 minutes the last time"))
check("days: exit codes don't say that tests passed", texts(r),
      ["Third check: stopped with an error", "Second check: stopped before its end", "First check: ran to its end"])

# ---- the repeats inside a step: their own bar and the steps' bar
repeats = {"flaky-out/progress.log": (D + "10:30:05 starting repeat-flaky.ps1\n", D + "10:30:05"),
           "flaky-out/repeat.log": ("7 unsteady results to check, in 6 patches, on Chromium 0123456789\n25 runs each way, 8 min; still open: 7\n"
                                    "200 runs each way, 56 min; still open: 3\n", D + "11:26:00")}
r = look(D + "11:30:00", {**files, **repeats})
check("repeats: both bars", (bar(r["part"]), bar(r["progress"])), ((200, 300, "runs each way at most"), (3, 5, "steps")))
earlier = {"full-20260309-180003.log": ("=== full build 2026-03-09T18:00:04\n=== done 2026-03-09T18:03:05\n", "2026-03-09T18:03:05")}
check("repeats: the same after a full build", bar(look(D + "11:30:00", {**files, **repeats, **earlier})["progress"]), (3, 5, "steps"))
check("repeats: when they end", (round((r["part"]["eta"] - R.when(D + "11:26:00")) / 60), r["part"]["eta_note"]), (28, "After 300 runs. What isn't clear by then can go on to 1,000"))
check("repeats: what is open", (r["headline"], r["note"]), ("Repeat a test", "3 of 7 results still unclear"))

# ---- what a computer that sends its results says about a step
sent = {"steps.log": ("STEP build START 2026-03-10T17:00:00Z\nSTEP build END rc=0 2026-03-10T17:20:00Z\nSTEP CSS/lines START 2026-03-10T17:20:10Z\n"
                      "STEP CSS/lines END rc=0 2026-03-10T18:00:00Z\nSTEP HTML/toast START 2026-03-10T18:00:01Z\n", D + "11:00:01"),
        "steps-plan.txt": ("build = Build\nCSS/lines = Test lines\nHTML/toast = Test toast\n", D + "10:00:00"),
        "results/job/run.txt": ("works        True   148/148 proposal tests; web_tests: All 45 tests ran as expected.\nmemory       False  20 tests ran as expected, 3 didn't: New failures: a.html\n"
                                "review       True   ok\nresults/CSS/lines/20260310T175900Z-linux-1-works-memory.json\n"
                                "works        True   10/10 proposal tests; web_tests: All 4 tests ran as expected.\n"
                                "2 unsteady results to check, in 1 patches, on Chromium 0123456789\n75 runs each way, 9 min; still open: 1\n", D + "11:20:00")}
r = look(D + "11:21:00", sent)
check("sent: a step that ran to its end can have failures", [(f["name"], f["note"]) for f in r["failures"]],
      [("lines", "Failed: memory safety. 148 of 148 proposal tests pass.")])
check("sent: the repeats", r["note"], "Repeating unsteady tests: 75 runs each way so far, 1 result still unclear")
check("sent: results", texts(r), ["Test lines: ran to its end", "lines: tested, with failures", "Build: ran to its end"])

# ---- a night: two patches with every check, eleven with only their own tests
own = [f"own-{x}" for x in "abcdefghij"]


def publish(name, k, at, checks=("works        True   5/5 proposal tests; web_tests: All 2 tests ran as expected.",)):
    return "\n".join(checks) + f"\n=== published [{k}/12] {name} {D}{at}\n"


START = f"=== full build {D}18:00:04\n=== stack 12 patches on 0123456789 (attempt 1) {D}18:02:00\n=== build Default {D}18:04:00\n"
ASAN = START + f"=== build Asan {D}19:00:00\n"
ONE = ASAN + f"=== fast pass: 2 patches {D}20:00:00\nproposal tests full-a {D}20:00:00\nproposal tests full-b {D}20:01:00\n=== Default on {D}20:02:00\n"
LISTED = ONE + f"=== Default off {D}20:10:00\n=== Default listed {D}20:15:00\n=== Asan on {D}20:20:00\n=== Asan off {D}20:50:00\n=== Asan listed {D}21:10:00\n"
CHECKS = ("works        True   9/9 proposal tests; web_tests: All 2 tests ran as expected.", "memory       True   All 9 tests ran as expected.",
          "regressions  True   All 9 tests ran as expected.", "review       True   It never lets a script throw here.")
TWO = (LISTED + "=== timing: proposal tests 2 min, Default 18 min, Asan 60 min\n" + publish("full-a", 1, "21:20:00", CHECKS)
       + publish("full-b", 2, "21:20:05", (CHECKS[0], "memory              Couldn't run: no build", *CHECKS[2:])) + f"=== done {D}21:20:20\n=== fast pass: 10 patches {D}21:20:24\n"
       + "".join(f"proposal tests {n} {D}21:2{i // 2}:3{i % 2}\n" for i, n in enumerate(own)) + f"=== Default on {D}21:26:00\n")
END = (TWO + "=== timing: proposal tests 5 min, Default 2 min, Asan  min\n" + "".join(publish(n, i + 3, f"21:28:1{i}") for i, n in enumerate(own[:-1]))
       + f"FAILED own-j: left out, because main has another version now than the one built and tested here\n=== published [12/12] own-j {D}21:28:30\n=== done {D}21:28:40\n=== done {D}21:29:00\n")
LOG = "full-20260310-180003.log"


def night(at, text, changed, done=0, plan=True, **more):
    state = {"started": "2026-03-11T01:00:04.1884969Z", "daily": True, "phase": "test", "count": 12, **more}
    if plan:
        state["plan"] = [{"names": ["full-a", "full-b"], "own": False, "done": done > 0}, {"names": own, "own": True, "done": done > 1}]
    return look(D + at, {LOG: (text, D + changed), "run-state.json": (state, D + "18:00:04"), "next-build.txt": ("# old\nsome-patch\n", "2026-03-09T10:00:00"),
                         "nightly.log": (f"{D}17:30:01 Not time yet; the next start is at 18:00.\n{D}18:00:03 Starting the nightly run. Its log: x\\{LOG}\n"
                                         + (f"{D}21:29:01 Ended: finished.\n" if text is END else ""), D + "18:00:03")})


r = night("18:30:00", START, "18:04:00", plan=False)
check("night: while it builds, only the builds are estimated", (r["headline"], r["eta_note"]), ("Building Default with 12 patches", "The builds and each patch's own tests. Some patches need every check, which takes longer. How many is known after the builds."))
check("night: the present build has a time of its own", (r["eta_kind"], 0 < r["part"]["eta"] - NOW[0] < r["eta"] - NOW[0]), ("least", True))
r = night("20:55:00", LISTED, "20:50:00")
check("night: batches from the run's plan", [s["label"] for s in r["steps"]][2:], ["Batch 1: 2 patches, every check", "Batch 2: 10 patches, own tests"])
check("night: the first batch", (r["headline"], bar(r["progress"])), ("Testing 12 patches, batch 1 of 2", (0, 12, "patches tested")))
check("night: the tests known to vary have their own part", r["note"], "Asan, tests known to vary")
r = night("21:22:00", TWO, "21:22:00", 1)
check("night: the present batch has a time of its own", 0 < r["part"]["eta"] - NOW[0] <= r["eta"] - NOW[0], True)
check("night: quick batches are estimated as quick ones", 3 * 60 < r["eta"] - NOW[0] < 15 * 60, True)
check("night: patches tested so far", bar(r["progress"]), (2, 12, "patches tested"))
check("night: a check that couldn't run isn't a pass", texts(r)[:2], ["full-b: some checks couldn't run", "full-a: passed every check"])
state = {}
r = night("22:00:00", END, "21:29:00", 2)
check("night: the end", (r["state"], r["headline"], r["note"]),
      ("idle", "Finished the nightly run of 12 patches", "2 had every check, 10 only their own tests. 2 patches need a look."))
check("night: own tests aren't every check", texts(r)[1], "own-i: passed its own tests")
check("night: why one wasn't published", r["failures"][-1]["note"], "The published version is another one than the one tested here, so these results aren't published.")
check("night: what comes next, without the list that it doesn't read", r["next"], ["Nightly run at 6:00 PM"])
big = TWO.replace("fast pass: 2 patches", "fast pass: 10 patches")
r = look(D + "22:00:00", {LOG: (END, D + "21:29:00"), "full9.log": (big, D + "21:26:00")}, state)
check("night: quick batches don't change the times of full ones", (list(state["timed"]["Own tests"].values()), list(state["timed"]["Asan, feature on"].values())), ([8.3], [30.0]))

# Five patches can need as many of Chromium's tests as ten, or more: minutes of a real batch, against what earlier ones took.
usual = {"Proposal tests": 4, "Default, feature on": 9, "Default, feature off": 7, "Default, tests known to vary": 2, "Asan, feature on": 33, "Asan, feature off": 17, "Asan, tests known to vary": 5}
real = [("Proposal tests", 0), ("Default, feature on", 4), ("Default, feature off", 17), ("Default, tests known to vary", 25), ("Asan, feature on", 29), ("Asan, feature off", 91), ("Asan, tests known to vary", 115)]
build = R.FullBuild({"log": "/nowhere/full*.log"}, {"timed": {p: {str(i): t for i in range(3)} for p, t in usual.items()}})
for at, low, high in ((1, 60, 80), (26, 70, 105), (92, 20, 40)):   # it ended at 125
    phases = [[p, 6000 + t * 60] for p, t in real if t <= at]
    left = build.batch_left({"size": 5, "start": 6000, "phases": phases}, 6000 + at * 60)
    check(f"batch of five: minutes left after {at}, {round(left)}", low <= left <= high, True)

# ---- a log line at the end of a run that didn't go well
files = lambda text, changed, **more: {LOG: (text, D + changed), **more}
r = look(D + "18:10:00", files(f"=== full build {D}18:00:04\n=== nothing to build {D}18:03:00\n=== done {D}18:03:05\n", "18:03:05"))
check("nothing to build", (r["state"], r["headline"], r["note"]), ("idle", "The nightly run had nothing to do", "No patch or test changed since the last run."))
r = look(D + "18:10:00", files(f"=== full build {D}18:00:04\n=== GitHub can't be reached; nothing was started\n", "18:00:20"))
check("offline", (r["state"], r["note"]), ("idle", "GitHub can't be reached."))
error = "\x1b[31;1mException: \x1b[0mD:\\x\\run-full3.ps1:107\nLine |\n 107 |  throw 'no patch'\n     |  ~~~~~~~\n     | build failed, no patch to drop\n"
r = look(D + "18:32:00", files(START + error, "18:31:00"))
check("an error is a failure at once", (r["state"], r["note"]), ("failed", "build failed, no patch to drop"))
r = look(D + "20:12:00", files(ONE + error + f"=== batch 1 didn't finish\n=== fast pass: 10 patches {D}20:11:00\nproposal tests own-a {D}20:11:00\n", "20:11:00"))
check("a batch that broke is tried again", (r["state"], r["steps"][2]["state"], r["steps"][2]["note"]), ("working", "stopped", "didn't finish; it's tried again after the others"))
r = look(D + "20:12:00", files(ONE + error + f"=== batch 1 didn't finish\n=== done {D}20:11:10\n", "20:11:10"))
check("the last batch broke: the run's end is the run's", (r["state"], r["ended"]), ("idle", R.when(D + "20:11:10")))
r = look(D + "20:12:00", files(START + f"=== problem: some-patch: left out, because it doesn't compile\n", "18:20:00"))
check("problems the run wrote down", r["failures"], [{"name": "some-patch", "note": "Left out, because it doesn't compile."}])

# ---- a run that goes on after a restart: what the first part tested counts
again = f"=== full build {D}21:30:00\n=== going on with the run of 03/11/2026 01:00:04\n=== stack 12 patches on 0123456789 (attempt 1) {D}21:30:10\n=== fast pass: 10 patches {D}21:30:20\nproposal tests own-a {D}21:30:20\n"
r = night("21:31:00", again, "21:30:20", 1)
check("going on", (bar(r["progress"]), r["steps"][0]["state"], r["steps"][2]["state"], r["headline"]), ((2, 12, "patches tested"), "done", "done", "Testing 12 patches, batch 2 of 2"))

# ---- the repeats after a nightly run, and a step that never wrote its end
said = f"{D}21:29:01 Ended: finished.\n{D}21:29:30 Repeating the unsteady tests until 08:00 at most. Its log: D:\\x\\.tmp\\repeat-20260310-212905.log\n"
after = files(END, "21:29:00", **{"nightly.log": (said, D + "21:29:30"), "steps.log": ("STEP lost START 2026-03-10T21:00:00Z\n", D + "14:00:00"), "steps-plan.txt": ("lost = Lost step\n", D + "13:00:00"),
                                  "repeat-20260310-212905.log": ("5 unsteady results to check, in 2 patches, on Chromium 0123456789\n50 runs each way, 17 min; still open: 5\n", D + "21:50:00")})
r = look(D + "21:55:00", after)
check("nightly repeats", (r["headline"], r["note"], bar(r["progress"])), ("Repeating unsteady tests", "5 of 5 results still unclear, until 8:00 AM at most", (50, 300, "runs each way at most")))
after["nightly.log"] = (said + f"{D}23:10:00 The repeats ended.\n", D + "23:10:00")
r = look(D + "23:20:00", after)
check("nightly repeats: the end, and no lost step", (r["state"], r["note"]), ("idle", "Last job: Repeating unsteady tests. It ran to its end."))

# ---- the nightly schedule
for line, want in [("Paused in nightly.local.json.", (["Nightly runs are paused"], [])),
                   ("Waiting: a build or test is running (siso 12).", (["The nightly run, as soon as the present work ends"], [])),
                   ("Ended: failed.", (["The nightly run once more, within 30 minutes"], ["The last nightly run failed."])),
                   ("Not started: this computer's copy has commits that aren't on GitHub.", (["The nightly run, within 30 minutes"], ["The nightly run didn't start: this computer's copy has commits that aren't on GitHub."]))]:
    r = look(D + "20:10:00", {"nightly.log": (f"{D}17:30:01 Not time yet; the next start is at 18:00.\n{D}20:00:01 {line}\n", D + "20:00:01")})
    check("schedule: " + line, (r["next"], r["warnings"]), want)
for full, want in [("2026-03-05T02:00:00.1234567Z", "Nightly run at 6:00 PM"), ("2026-03-04T03:00:00.1234567Z", "Weekly run on a new Chromium, with every check, at 6:00 PM")]:
    r = look(D + "10:10:00", {"nightly.log": (f"{D}10:00:01 Not time yet; the next start is at 18:00.\n", D + "10:00:01"), "last-runs.json": ({"full": {"started": full}}, D + "09:00:00")})
    check("schedule: weekly", r["next"], [want])
with tempfile.TemporaryDirectory() as folder:
    with open(os.path.join(folder, "nightly.log"), "w") as f:
        f.write(f"{D}08:00:01 Tonight's run: finished.\n")
    n = R.Nightly(os.path.join(folder, "nightly.log"))
    warned = []
    for minute in range(0, 120):
        NOW[0] = R.when(D + "09:00:00") + minute * 60
        warned.append(bool(n.read()["warnings"]))
    check("schedule: a warning only after this computer was on for a while", (warned[30], warned[60]), (False, True))

# A look while the repeats go on, and a start that the computer missed.
after["nightly.log"] = (said + f"{D}22:00:01 The nightly run is going.\n", D + "22:00:01")
r = look(D + "22:05:00", after)
check("nightly repeats: still going after the next look", (r["state"], r["headline"]), ("working", "Repeating unsteady tests"))
after["nightly.log"] = (said + "2026-03-11T08:00:10 The repeats ended.\n", "2026-03-11T08:00:10")
after["repeat-20260310-212905.log"] = ("5 unsteady results to check, in 2 patches, on Chromium 0\nStopped at 07:58, before 08:00: 3 not settled yet (x)\n", "2026-03-11T07:58:00")
check("nightly repeats: out of time", look("2026-03-11T08:10:00", after)["note"], "Last job: Repeating unsteady tests. Its time was up with 3 results not settled yet.")
r = look(D + "20:05:00", {"nightly.log": (f"{D}09:00:01 Tonight's run: finished.\n", D + "09:00:01")})
check("schedule: a missed start", r["next"], ["The nightly run, within 30 minutes"])

# ---- cases from the independent review of 2026-12-30
bad_a = LISTED + publish("full-a", 1, "21:20:00", ("works        False  5/9 proposal tests; web_tests: All 2 tests ran as expected.",)) + publish("full-b", 2, "21:20:05") + f"=== done {D}21:20:20\n"
rest = f"=== full build {D}21:30:00\n=== going on with the run of x\n=== stack 12 patches on 0123456789 (attempt 1) {D}21:30:10\n"
state_file = lambda **more: ({"started": "2026-03-11T01:00:04Z", "daily": True, "plan": [{"names": ["full-a", "full-b"], "own": False, "done": True}, {"names": own, "own": True, "done": True}], **more}, D + "21:40:00")
both = {"full-20260310-180003.log": (bad_a, D + "21:20:20"), "run-state.json": state_file()}
r = look(D + "22:00:00", {**both, "full-20260310-213000.log": (rest + f"=== fast pass: 10 patches {D}21:30:20\nproposal tests own-a {D}21:30:20\n=== done {D}21:39:00\n=== done {D}21:40:00\n", D + "21:40:00")})
check("going on: the first part's failures count", (r["failures"][0]["name"], r["note"]), ("full-a", "2 had every check, 10 only their own tests. 1 patch needs a look."))
r = look(D + "21:30:15", {**both, "full-20260310-213000.log": (rest, D + "21:30:10")})
check("going on: the builds are done", [s["state"] for s in r["steps"][:2]], ["done", "done"])
r = look(D + "21:32:00", {"full-20260310-213000.log": (rest + f"=== fast pass: 5 patches {D}21:30:20\nproposal tests own-f {D}21:31:30\n", D + "21:31:30"),
      "run-state.json": state_file(plan=[{"names": ["full-a", "full-b"], "own": False, "done": True}, {"names": own[:5], "own": True, "done": True}, {"names": own[5:], "own": True, "done": False}])})
check("going on: what every earlier batch tested counts", (r["progress"]["done"], r["progress"]["total"]), (7, 12))
r = look(D + "18:32:00", files(START + f"patch full-a doesn't apply: x\n=== problem: full-a: its new version doesn't fit this Chromium together with the other patches, so the published one was built\n", "18:31:00"))
check("only a new version was left out", [f["note"] for f in r["failures"]], ["Its new version doesn't fit this Chromium together with the other patches, so the published one was built."])
said = f"{D}18:00:03 Starting the nightly run. Its log: D:\\x\\{LOG}\n{D}18:40:00 Ended: failed.\n"
r = look(D + "18:41:00", files(START, "18:39:00", **{"nightly.log": (said, D + "18:40:00"), "nightly.json": ({"failures": 2}, D + "18:40:00")}))
check("nightly.ps1 saw it fail", (r["state"], r["next"]), ("failed", ["Nightly run at 6:00 PM"]))
r = look(D + "22:00:00", files(END, "21:29:00", **{"run-state.json": state_file(asan=False)}))
check("no memory build", (r["steps"][2]["label"], r["note"][:35]), ("Batch 1: 2 patches, every check but memory", "2 had every check but memory, 10 on"))
r = look(D + "22:00:00", files(END.replace("=== fast pass: 2 patches", "=== skipped (replacement on next-build): full-a\n=== fast pass: 1 patches"), "21:29:00", **{"run-state.json": state_file(daily=False)}))
check("skipped patches aren't counted", r["note"][:12], "1 had every ")
r = look(D + "20:00:30", files(ASAN + f"=== fast pass: 2 patches {D}20:00:00\n", "20:00:00", **{"run-state.json": ({"started": "2026-03-11T01:00:04Z", "plan": [{"names": ["full-a", "full-b"], "own": False, "done": False}, {}]}, D + "20:00:00")}))
check("a batch that hasn't named a patch yet", r["headline"], "Testing 12 patches, batch 1 of 1")
look(D + "18:32:00", {LOG: (START + "=== fast pass: 2 patches 2026-03-1", D + "18:31:00"), "run-state.json": ({"started": "x", "plan": 3}, D + "18:31:00"), "last-runs.json": ({"full": 3}, D + "18:31:00"),
                      "nightly.log": (f"{D}17:30:01 Not time yet; the next start is at 18:00.\n", D + "17:30:01")})


def chain(plan, log, at="10:59:00"):
    lines = "".join(f"STEP {name} {kind} 2026-03-10T17:{minute:02}:00Z\n" for name, kind, minute in log)
    r = look(D + at, {"steps.log": (lines, D + "10:30:00"), "steps-plan.txt": ("".join(f"{n} = {n.upper()}\n" for n in plan), D + "09:00:00")})
    return r["state"], r.get("headline"), [(s["label"], s["state"]) for s in r.get("steps", [])]


END0 = "END rc=0"
check("a step planned twice, first time", chain("xaba", [("x", "START", 0), ("x", END0, 1), ("a", "START", 2)]), ("working", "A", [("X", "done"), ("A", "now"), ("B", "todo"), ("A", "todo")]))
check("the first step planned twice, second time", chain("aba", [("a", "START", 0), ("a", END0, 1), ("b", "START", 2), ("b", END0, 3), ("a", "START", 4)]), ("working", "A", [("A", "done"), ("B", "done"), ("A", "now")]))
check("a running step that isn't in the plan", chain("ab", [("z", "START", 0)]), ("working", "z", [("z", "now"), ("A", "todo"), ("B", "todo")]))
check("a step that never wrote its end", chain("ab", [("a", "START", 0), ("b", "START", 5), ("b", END0, 9)]), ("idle", "Nothing running", []))
two = [("b", "START", 0), ("m", "START", 0), ("b", END0, 2), ("o", "START", 2)]
check("two at a time", chain("bmo", two)[2], [("B", "done"), ("M", "now"), ("O", "now")])
check("two at a time, later", chain("bmxo", [("x", "START", 0)] + [(a, b, c + 1) for a, b, c in two] + [("m", END0, 9)])[2][-3:], [("B", "done"), ("M", "done"), ("O", "now")])
speed = {f"incubator-perf-toast-blink_perf.dom-{n}-77.log": ("", D + t) for n, t in (("False-1", "10:10:00"), ("True-1", "10:20:00"), ("False-2", "10:28:00"))}
r = look(D + "10:35:00", {**speed, **{"full-20260309-180003.log": ("=== full build 2026-03-09T18:00:04\n=== done 2026-03-09T18:03:05\n", "2026-03-09T18:03:05")}, "steps.log": ("STEP perf START 2026-03-10T17:00:00Z\nSTEP perf END rc=0 stopped 2026-03-10T17:32:00Z\n", D + "10:32:00"), "steps-plan.txt": ("perf = Speed check: toast\n", D + "09:00:00")})
check("a speed check that its script stopped is over", (r["state"], r["note"], r["ended"], r.get("since")), ("idle", "Last job: Speed check: toast. It stopped before its end.", R.when(D + "10:32:00"), None))
build = {"build-full.log": ("== 2026-03-10T17:00:00Z build-full 0123456789, 30 patches\nPATCHES APPLIED: 30 of 30\nBUILD START 2026-03-10T17:01:00Z\n[20000/50000] 30m1.00s S CXX x\n", D + "10:31:00"),
         "steps.log": ("STEP a START 2026-03-10T17:20:00Z\n", D + "10:20:00"), "steps-plan.txt": ("a = A\n", D + "09:00:00")}
r = look(D + "10:31:10", build)
check("a build that began before the step", (r["headline"], bar(r["part"])), ("A", (20000, 50000, "build steps")))
with tempfile.TemporaryDirectory() as folder:   # its last file takes long, so its count hasn't moved since before the step
    NOW[0] = R.when(D + "10:31:10")
    for name, (text, changed) in build.items():
        if name != "build-full.log":
            with open(os.path.join(folder, name), "w") as f:
                f.write(text)
            os.utime(os.path.join(folder, name), (R.when(changed),) * 2)
    live = {"state": "working", "headline": "Building", "since": R.when(D + "10:01:00"), "active": R.when(D + "10:15:00"), "recent": [], "proven": True, "progress": {"done": 49999, "total": 50000, "unit": "build steps"}}
    check("a build that answers for itself goes on", bar(R.Chain(R.standard(folder)[1]).add(live)["part"]), (49999, 50000, "build steps"))
R.running = lambda: True
old_log = {"results/pt/one.txt": ("FILES 10\n" + "ok   a.html   3/3\n" * 3, D + "10:18:00"), "steps.log": ("STEP a START 2026-03-10T17:20:00Z\n", D + "10:20:00"), "steps-plan.txt": ("a = A\n", D + "09:00:00")}
check("a test log from before the step isn't the step's", look(D + "10:21:00", old_log)["part"], None)

# ---- speed checks and patches built by themselves
speed = {f"incubator-perf-my-patch-blink_perf.dom-{on}-{n}-77.log": ("x", D + at) for on, n, at in [("False", 1, "10:07:00"), ("True", 1, "10:15:00"), ("False", 2, "10:20:00")]}
r = look(D + "10:21:00", speed | {LOG: (f"=== full build 2026-03-09T18:00:04\n=== done 2026-03-09T18:03:05\n", "2026-03-09T18:03:05")})
check("speed check", (r["headline"], r["note"], bar(r["progress"])), ("Speed check: my-patch", "Suite blink_perf.dom", (2, 6, "runs of this suite")))
r = look(D + "11:21:00", speed | {LOG: (f"=== full build 2026-03-09T18:00:04\n=== done 2026-03-09T18:03:05\n", "2026-03-09T18:03:05")})
check("speed check: stopped", (r["state"], r["note"]), ("idle", "Last job: Speed check: my-patch. It stopped before its end."))

# ---- a build's end, while its number of steps shrinks
s = R.Steps()
for minute, done, total in [(0, 500, 20000), (30, 1500, 9000), (45, 2000, 8000), (60, 3000, 7000)]:
    NOW[0] = 1_000_000 + minute * 60
    s.samples.append((NOW[0], done, total))
soon, late = s.left(3000, 7000, 1_000_000)
check("build: soonest and latest", (round(soon / 60), round(late / 60)), (15, 80))
check("build: a wide guess is a range", R.expect(soon, late)["eta_from"] is not None, True)
check("build: a narrow one isn't", R.expect(3000, 3100)["eta_from"], None)

r = R.repeat_progress("7 unsteady results to check, in 6 patches\n275 runs each way, 72 min; still open: 3\n300 runs each way, 78 min; still open: 0\n", NOW[0])
check("repeats: nothing left to repeat", r, {"note": "No more runs needed for the 7 results, finishing up", "progress": {"done": 300, "total": 300, "unit": "runs each way"}})
r = R.repeat_progress("7 unsteady results to check, in 6 patches\n300 runs each way, 78 min; still open: 2\n", NOW[0])
check("repeats: past 300 with some open", (r["progress"]["total"], round((r["eta"] - NOW[0]) / 60), r["eta_note"]), (1000, 182, "After 1,000 runs"))
r = R.repeat_progress("5 unsteady results to check, in 2 patches\n25 runs each way, 10 min; still open: 5\n", NOW[0])
check("repeats: early, a range", (round((r["eta_from"] - NOW[0]) / 60), round((r["eta"] - NOW[0]) / 60)), (30, 110))
r = R.repeat_progress("5 unsteady results to check, in 2 patches\n300 runs each way, 100 min; still open: 5\n", NOW[0], NOW[0] + 3600)
check("repeats: no longer than their time", (r["eta"], r["eta_note"]), (NOW[0] + 3600, "Its time is up then"))

# ---- how long steps should take
with open(os.path.join(HERE, "server.py")) as f:
    code = f.read()
server = {}
exec(code[code.index("def estimate"):code.index("class Handler")], server)
def expected(plan, log, at="10:59:00"):
    r = look(D + at, {"steps.log": (log, D + "10:50:00"), "steps-plan.txt": (plan, D + "09:00:00")})
    server["overall"](r, NOW[0])   # as the server does with a report
    return r, [[round(x / 60) for x in s["about"]] if s.get("about") else None for s in r["steps"] if s["state"] in ("now", "todo")]


log = """STEP regr-a START 2026-03-10T16:00:00Z
STEP regr-a END rc=0 2026-03-10T16:03:00Z
STEP regr-b START 2026-03-10T16:03:00Z
STEP regr-b END rc=0 2026-03-10T16:11:00Z
STEP pt7 START 2026-03-10T16:11:00Z
STEP pt7 END rc=0 2026-03-10T16:41:00Z
STEP broken START 2026-03-10T16:41:00Z
STEP broken END rc=1 2026-03-10T16:42:00Z
STEP pt8 START 2026-03-10T17:50:00Z
"""
r, about = expected("pt8 = Proposal tests\nregr-c = Check c\nnew = Something new ~45 min\n", log)
check("times: similar steps, and one the plan gives", (about, r["steps"][2]["label"]), ([[30, 30], [3, 8], [45, 45]], "Something new"))
check("times: this step's and all the steps'", (r["part"]["eta"], r["part"]["eta_note"], r["eta"]), (R.when(D + "11:20:00"), "This step only. 1 similar step took 30 minutes", R.when(D + "12:13:00")))
r, about = expected("pt8 = Proposal tests\nbroken = Broken before\nregr-c = Check c\n", log)
check("times: none from a run that failed, and then only the earliest end of them all", (about, r["eta_kind"], r["eta"], r["eta_note"]),
      ([[30, 30], None, [3, 8]], "least", R.when(D + "11:23:00"), "Nothing says yet how long 1 of the 2 steps after it will take."))
r, about = expected("pt8 = Proposal tests\n", log)
check("times: the last step's is that of all the work", (r["eta"], r.get("eta_kind")), (r["part"]["eta"], None))
r, about = expected("first = First of its kind\n", "STEP first START 2026-03-10T17:50:00Z\n")
check("times: none when nothing is known", r.get("eta"), None)
r, about = expected("first = First of its kind\nregr-c = Check c ~40 min\n", "STEP first START 2026-03-10T17:50:00Z\n")
check("times: the running step has none", (r["eta"], r["eta_kind"], r["eta_note"]), (R.when(D + "11:39:00"), "least", "Nothing says yet how long the step that runs now will take."))
until = lambda t: expected(f"pt8 = Proposal tests\nregr-c = Check c\n# until {t}\n", log)[0]
check("times: a script that stops at a set time, with less to do", (until(D + "17:30:00")["eta"], until(D + "17:30:00").get("eta_kind")), (R.when(D + "11:28:00"), None))
check("times: with more to do", (until(D + "11:25:00")["eta"], until(D + "11:25:00")["eta_kind"]), (R.when(D + "11:25:00"), "most"))
check("times: a set time that is over says nothing", until(D + "08:00:00").get("eta_kind"), None)
r = expected(f"pt8 = Proposal tests\n# until {D}17:30:00\n", log)[0]
check("times: a script that adds its steps one by one", (r["eta"], r["eta_kind"]), (R.when(D + "17:30:00"), "most"))
r, about = expected("pt8 = Proposal tests\nregr-a = One thing\nregr-a = Another\n", log)
check("times: none for a name with two meanings", about, [[30, 30], None, None])

r, about = expected("pt8 = Proposal tests\nbuild9 = Something\nx = Build x\nbuild10 = Build y ~90 min\n", log.replace("pt7", "build7").replace("STEP regr-b", "STEP x"))
check("times: none for a build, unless the plan gives one", about, [None, None, None, [90, 90]])

# ---- every kind of work, and every way it can end other than by saying so in its log. At 11:00 its log changed last.
class Tools(R.Programs):
    """The programs that run, as the test says: {name: when it started}. None when the computer can't tell."""
    def __init__(self, names, cores):
        super().__init__()
        self.names, self.use = names, cores

    def look(self):
        real, R.programs = R.programs, (lambda: {i: (n, R.when(D + t), 0) for i, (n, t) in enumerate(self.names.items())}) if self.names is not None else self.untold
        super().look()
        R.programs, self.cores = real, self.use

    def untold(self):
        raise OSError

    def line_up(self, pid):   # these programs aren't real
        raise OSError


def full_card(at, files, names=(), hand=None, up="06:00:00", cores=0):
    """The whole card, with the programs that run, as {name} or {name: when it started}, and the time when the computer started."""
    NOW[0] = R.when(at)
    R.started_up = lambda: R.when(D + up)
    if names is not None and not isinstance(names, dict):
        names = dict.fromkeys(names, "10:45:00")
    try:
        with tempfile.TemporaryDirectory() as folder:
            for name, (text, changed) in files.items():
                path = os.path.join(folder, name)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "w") as f:
                    f.write(text if isinstance(text, str) else json.dumps(text))
                os.utime(path, (R.when(changed),) * 2)
            tools = Tools(names, cores)
            sources, steps = R.standard(folder)
            r = R.card(R.Sources(sources, {}, tools), R.Chain(steps), None, tools)
            r["hand"] = hand or {}
            R.unproven(r)
            R.beside(r, tools)
            return r
    finally:
        R.started_up = lambda: 0


# Work that no log shows gets a name.
line = lambda *argvs: [(9 - i, a.split(" "), 100.0 - i) for i, a in enumerate(argvs)]
for argvs, want in {
    ("content_shell --run-web-tests", "python3 third_party/blink/tools/run_web_tests.py -t Asan wpt_internal/tooltip-pseudo/displayed-not-exposed.html", "bash /x/memory-both.sh"):
        ("Web tests, Asan build: tooltip-pseudo/displayed-not-exposed.html", "memory-both.sh"),
    ("run_web_tests.py --target=Default external/wpt/a external/wpt/b --child-processes=4", "bash -c 'x'"): ("Web tests, Default build: 2 tests or folders", ""),
    ("clang++ -c a.cc", "siso ninja -C out/Asan content_shell", "python3 /d/autoninja.py -C out/Asan content_shell", "bash"): ("Building in out/Asan", ""),
    (r"siso.exe ninja -C D:\\c\\src\\out\\Default chrome", r"pwsh.exe -File D:\\x\\some.ps1"): ("Building in out/Default", "some.ps1"),
    ("python3 tools/perf/run_benchmark run blink_perf.dom --browser=exact",): ("Speed check: blink_perf.dom", ""),
    ("clang++ --target=x86_64-unknown-linux-gnu -c a.cc", "siso ninja -C out/Default chrome", "bash publish.sh"): ("Building in out/Default", "publish.sh"),
    ("content_shell a.html", "bash"): ("A test browser", ""),
    ("python3 ./mach build",): ("Firefox build or test", ""),
}.items():
    lines = line(*argvs)
    check(f"no log: {argvs[0][:40]}", (R.describe(lines), R.started_by(lines[R.own_part(lines):])), want)
lines = line("clang-cl.exe a.cc", "siso.exe ninja -C out/Asan", "cmd.exe /c autoninja.bat -C out/Asan", "pwsh.exe -File D:/x/run-full3.ps1 -Nightly", "pwsh.exe -Command & 'D:/x/nightly.ps1' -Now")
own = R.own_part(lines)
check("no log: a build's own start, and the script around it", (own, R.started_by(lines[own:]), R.started_by(lines[own + 1:])), (3, "run-full3.ps1", "nightly.ps1"))

def beside_full(at, plan_at):
    mem = "STEP memory START 2026-03-10T16:00:00Z\nSTEP memory END rc=0 2026-03-10T16:30:00Z\n"
    r = full_card(D + at, files(ASAN + f"=== fast pass: 2 patches {D}20:00:00\n", "20:00:00", **{"steps.log": (mem, D + "09:30:00"), "steps-plan.txt": ("memory = Memory checks\n# new run\nleak = Leak trial ~2 h\n# after: Speed checks\n", plan_at)}), {"run_web_tests.py": "20:00:00"})
    return r["state"], len(r["steps"]) > 1, [(x["label"], x.get("about", [0])[0]) for x in r.get("after") or []]
check("after: also while a full build goes on, which keeps its own steps", beside_full("20:00:30", D + "17:00:00"), ("working", True, [("Leak trial", 7200), ("Speed checks", 0)]))
check("after: a full build and an old plan", beside_full("20:00:30", "2026-03-09T07:00:00"), ("working", True, []))

done = {"steps.log": (f"STEP one START 2026-03-10T17:00:00Z\nSTEP one END rc=0 2026-03-10T17:59:30Z\n", D + "10:59:30"), "steps-plan.txt": ("one = First thing\n", D + "09:00:00")}
r = full_card(D + "11:00:00", done, {"run_web_tests.py": "10:20:00", "siso": "10:59:00"}, cores=3)
check("no log: a job's own programs that still end aren't other work", (r["state"], r["busy"]), ("idle", False))
r = full_card(D + "11:02:00", done, {"run_web_tests.py": "11:01:00"}, cores=3)
check("no log: what starts after a job does show, by name", (r["busy"], r["unlogged"]), (True, [{"what": "Web tests", "since": R.when(D + "11:01:00"), "by": ""}]))
check("no log: and is busy when it goes on", full_card(D + "11:20:00", done, {"run_web_tests.py": "10:20:00"}, cores=3)["busy"], True)
tools, shown = Tools({"run_web_tests.py": "11:00:00"}, 1), []
for second in range(0, 150, 15):   # it ended after the first look, and another one came for a moment
    NOW[0] = R.when(D + "11:10:00") + second
    tools.names = {0: {"run_web_tests.py": "11:00:00"}, 30: {"gclient": "11:10:20"}}.get(second, {})
    tools.look()
    shown.append([x["what"] for x in tools.unlogged(None, bool(tools.names))])
check("no log: the list doesn't come and go", [len(x) for x in shown], [1, 1, 2, 2, 2, 1, 1, 0, 0, 0])
r = full_card(D + "11:20:00", {**done, "logs/shell-build4.log": ("[200/500] 30m1.00s S CXX x\n", D + "10:59:31")})
check("a job's log that changed a second after its step's end", r["note"], "Last job: First thing. It ran to its end.")
r = full_card(D + "11:20:00", {**done, "steps-plan.txt": ("one = First thing\nmore = Added later\n", D + "11:15:00")})
check("a line added to the plan doesn't hide how the last step ended", r["note"], "Last job: First thing. It ran to its end.")
r = full_card(D + "11:00:00", {**done, "steps-plan.txt": ("more = A new plan\n", D + "10:59:35")})
check("nor does a new plan", (r["state"], r["headline"], [x["label"] for x in r["steps"] if x["state"] == "todo"]), ("working", "Between steps", ["A new plan"]))
if not R.WINDOWS:   # a real program, found through its parents
    import signal, subprocess
    with tempfile.TemporaryDirectory() as folder:
        for name, text in (("some-round.sh", f"cd {folder}\npython3 run_web_tests.py -t Asan external/wpt/dom\ntrue\n"), ("run_web_tests.py", "import time; time.sleep(30)\n")):
            with open(os.path.join(folder, name), "w") as f:
                f.write(text)
        p = subprocess.Popen(["bash", os.path.join(folder, "some-round.sh")], start_new_session=True)
        try:
            tools, clock = R.Programs(), R.time.time
            R.time.time = time.time
            for _ in range(50):
                tools.look()
                mine = [
                    lines for lines in map(tools.line_up, tools.now or {}) if lines and R.started_by(lines[R.own_part(lines):]) == "some-round.sh"]
                if mine:
                    break
                R.time.sleep(0.1)
            check("no log: a real program", [(R.describe(x), abs(x[0][2] - time.time()) < 10) for x in mine], [("Web tests, Asan build: wpt/dom", True)])
            check("no log: a script's own tests", [x["what"] for x in tools.unlogged(None) if "own tests: test-status-page.py" in x["what"]], ["Our scripts' own tests: test-status-page.py"])
        finally:
            R.time.time = clock
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()

AT = D + "11:00:00"
# A short check by hand that logs its own step beside a longer one, which goes on.
lines = "STEP long START 2026-03-10T17:00:00Z\nSTEP hand START 2026-03-10T17:10:00Z\n"
plan = "long = Long build\nnext = Its tests\nhand = A check by hand\n"
for name, more, at, running, want in (("during it", "", "10:10:20", {"siso": "10:00:01"}, "A check by hand"),
                                      ("after it", "STEP hand END rc=0 2026-03-10T17:11:00Z\n", "10:30:00", {"siso": "10:00:01"}, "Long build"),
                                      ("the first one is gone", "STEP hand END rc=0 2026-03-10T17:11:00Z\n", "10:30:00", {}, "Nothing running"),
                                      ("only the nightly run goes on", "STEP hand END rc=0 2026-03-10T17:11:00Z\n", "10:30:00", {"run-full3.ps1": "10:05:00"}, "Nothing running"),
                                      ("then its tests", "STEP hand END rc=0 2026-03-10T17:11:00Z\nSTEP long END rc=0 2026-03-10T17:20:00Z\nSTEP next START 2026-03-10T17:20:01Z\n", "10:20:30", {"run_web_tests.py": "10:20:02"}, "Its tests")):
    r = full_card(D + at, {"steps.log": (lines + more, D + at), "steps-plan.txt": (plan, D + "09:00:00")}, running)
    check(f"a check by hand beside a step: {name}", (r["headline"], [x["label"] for x in r.get("steps", []) if x["state"] in ("now", "todo")][:2] if name == "after it" else None), (want, ["Long build", "Its tests"] if name == "after it" else None))
before = {"full-20260309-180003.log": ("=== full build 2026-03-09T18:00:04\n=== done 2026-03-09T18:03:05\n", "2026-03-09T18:03:05")}
testing = f"=== full build {D}08:00:00\n=== stack 12 patches on 0123456789 (attempt 1) {D}08:00:10\n=== build Default {D}08:05:00\n"
# name: (its logs, its headline, a program that proves it, one that doesn't)
KINDS = {
    "full build, building": ({"full-20260310-080000.log": (testing, AT)}, "Building Default with 12 patches", "siso", "run_benchmark"),
    "full build, testing": ({"full-20260310-080000.log": (testing + f"=== build Asan {D}09:00:00\n=== fast pass: 10 patches {D}10:30:00\nproposal tests a {D}10:30:00\n", AT)}, "Testing 12 patches, batch 1 of 2", "run_web_tests.py", "run_benchmark"),
    "tests again": ({**before, "x-rerun.log": (f"=== fast pass: 2 patches {D}10:30:00\nproposal tests a {D}10:30:00\n", AT)}, "Testing 2 patches again", "run_web_tests.py", "siso"),
    "repeats": ({**before, "flaky-out/progress.log": (D + "10:30:05 starting repeat-flaky.ps1\n", D + "10:30:05"),
                 "flaky-out/repeat.log": ("7 unsteady results to check, in 6 patches\n25 runs each way, 8 min; still open: 7\n", AT)}, "Repeating unsteady tests", "repeat-flaky.ps1", "siso"),
    "speed check": ({**before, "incubator-perf-toast-blink_perf.dom-False-1-77.log": ("", D + "10:30:00"), "incubator-perf-toast-blink_perf.dom-True-1-77.log": ("", AT)}, "Speed check: toast", "run_benchmark", "siso"),
    "one-off build and tests": ({**before, "separate-toast.log": (f"=== toast {D}10:30:00\n", AT)}, "Building and testing toast by itself", "siso", "run_benchmark"),
    "nightly repeats": ({"full-20260309-180003.log": before["full-20260309-180003.log"], "nightly.log": (f"{D}10:30:00 Repeating the unsteady tests until 23:00 at most. Its log: x/repeat-1.log\n", D + "10:30:00"),
                         "repeat-1.log": ("5 unsteady results to check, in 2 patches\n", AT)}, "Repeating unsteady tests", "repeat-flaky.ps1", "siso"),
    "build with its own log": ({"build-full.log": ("== 2026-03-10T17:00:00Z build-full 0123456789, 30 patches\nPATCHES APPLIED: 30 of 30\nBUILD START 2026-03-10T17:01:00Z\n[20000/50000] 30m1.00s S CXX x\n", AT)}, "Building 30 patches together", "siso", "run_benchmark"),
    "patches being applied": ({"build-full.log": ("== 2026-03-10T17:00:00Z build-full 0123456789, 30 patches\n", AT)}, "Applying 30 patches", "siso", "run_benchmark"),
    "one build": ({"logs/shell-build4.log": ("[200/500] 30m1.00s S CXX x\n", AT)}, "Building (build 4)", "siso", "run_benchmark"),
    "one patch": ({"logs/one-off-toast.log": ("== build 10:30\n[200/500] 30m1.00s S CXX x\n", AT)}, "Building and testing toast", "one-off.py", "run_benchmark"),
    "proposal tests": ({"results/pt/toast.txt": ("FILES 10\nok   a.html   3/3\n", AT)}, "Testing toast", "run-tests.mjs", "siso"),
    "web tests or a memory check": ({"results/wt/toast/log.txt": ("[20/50] a.html passed\n", AT)}, "Running Chromium's tests (toast)", "run_web_tests.py", "siso"),
}
LONG = {"one build", "one patch", "proposal tests", "web tests or a memory check"}   # these say so after five minutes
state_of = lambda r: (r["state"], r["headline"])
OVER = ("idle", "Nothing running")
for kind, (logs, headline, proof, other) in KINDS.items():
    on = ("working", headline)
    check(f"{kind}: goes on", state_of(full_card(D + "11:02:00", logs, {proof})), on)
    r = full_card(D + "11:15:00", logs, {proof})
    check(f"{kind}: quiet, but its program runs", (state_of(r), r["alive"]), (on, True))
    check(f"{kind}: no program in between two steps", state_of(full_card(D + "11:04:00", logs)), on)
    r = full_card(D + "11:11:00", logs)
    check(f"{kind}: killed", (state_of(r), headline in (r.get("note") or ""), [k for k in ("since", "progress", "part", "steps", "eta") if r.get(k)], r.get("ended")), (OVER, True, [], R.when(AT)))
    check(f"{kind}: killed, and other work goes on", state_of(full_card(D + "11:11:00", logs, {other})), OVER)
    check(f"{kind}: the computer restarted", state_of(full_card(D + "11:03:00", logs, up="11:01:00")), OVER)
    check(f"{kind}: the computer restarted, and something else runs", state_of(full_card(D + "11:03:00", logs, {proof}, up="11:01:00")), OVER)
    # A script's steps around it, or after it.
    def stepped(text, changed, at, names=(), plan="one = First thing\ntwo = Second thing\n", **more):
        return full_card(at, {**logs, "steps.log": (text, changed), "steps-plan.txt": (plan, D + "09:00:00")}, names, **more)
    first = "STEP one START 2026-03-10T17:00:00Z\n" if "build-full.log" in logs else "STEP one START 2026-03-10T17:30:00Z\n"
    if "full-20260310" in str(logs):   # its own card says more than a step does
        first = "STEP one START 2026-03-10T15:00:00Z\n"
    one = "one = First thing\n"
    if kind.startswith("full build"):
        continue
    r = stepped(first + "STEP one END rc=0 stopped 2026-03-10T18:00:20Z\n", D + "11:00:20", D + "11:01:00", plan=one)
    check(f"{kind}: its script stopped it", (state_of(r), r.get("ended"), r.get("part")), (OVER, R.when(D + "11:00:20"), None))
    r = stepped(first + "STEP one END rc=1 2026-03-10T18:00:20Z\n", D + "11:00:20", D + "11:01:00", {proof}, plan=one)
    check(f"{kind}: it broke, and a left-over program still runs", (state_of(r), r.get("note")), (OVER, "Last job: First thing. It stopped with an error."))
    r = stepped(first + "STEP one END rc=0 2026-03-10T18:00:20Z\nSTEP two START 2026-03-10T18:00:21Z\n", D + "11:00:21", D + "11:01:00", {"siso"})
    check(f"{kind}: the next step begins right after it", (state_of(r), r.get("part"), (r.get("progress") or {}).get("done")), (("working", "Second thing"), None, 1))
    r = stepped(first + "STEP two START 2026-03-10T18:00:41Z\n", D + "11:00:41", D + "11:04:00", {"siso": "11:00:42"})
    check(f"{kind}: cut off, and the next step began", (state_of(r), r.get("part"), (r.get("steps") or [{}])[0].get("state")), (("working", "Second thing"), None, "stopped"))
    r = stepped(first, D + "10:30:00", D + "11:30:00", plan=one)
    check(f"{kind}: its step has no proof", (r["state"], r["alive"]), ("working", False))   # the page then says that it has probably stopped
    check(f"{kind}: its step has had none for an hour", state_of(stepped(first, D + "10:30:00", D + "12:01:00", plan=one)), OVER)
    r = stepped(first, D + "10:30:00", D + "11:03:00", plan=one, up="11:01:00")
    check(f"{kind}: the computer restarted during its step", state_of(r), OVER)
    r = stepped(first, D + "10:30:00", D + "11:03:00", plan=one, hand={"now": "Nothing running", "at": R.when(D + "11:01:00")})
    check(f"{kind}: a later note says that nothing runs", state_of(r), OVER)

# ---- steps without a log of their own
only = lambda text, changed, at, names=(), **more: full_card(D + at, {"steps.log": (text, D + changed), "steps-plan.txt": ("one = First thing\nw = Waiting for the build\n", D + "09:00:00")}, names, **more)
check("a step: a program runs for hours", only("STEP one START 2026-03-10T17:00:00Z\n", "10:00:00", "15:00:00", {"siso"})["state"], "working")
check("a step: it only waits", only("STEP w START 2026-03-10T17:00:00Z\n", "10:00:00", "12:00:00")["state"], "working")
check("a step: programs can't be told", only("STEP one START 2026-03-10T17:00:00Z\n", "10:00:00", "12:00:00", None)["state"], "working")
r = only("STEP one START 2026-03-10T17:00:00Z\n", "10:00:00", "10:10:00", up="10:05:00")
check("a step: cut off by a restart", (state_of(r), r["note"]), (OVER, "Last job: First thing. It was cut off when the computer restarted or was turned off."))
r = only("STEP one START 2026-03-10T17:00:00Z\nSTEP one END rc=1 2026-03-10T17:05:00Z\nSTEP one START 2026-03-10T17:06:00Z\nSTEP one END rc=0 2026-03-10T17:08:00Z\n", "10:08:00", "10:20:00")
check("a step: redone after it broke", (state_of(r), r["note"], r["failures"]), (OVER, "Last job: First thing. It ran to its end.", []))

# ---- two at once
def together(a, b, at, names, **changes):
    logs = {**KINDS[a][0], **KINDS[b][0]}
    return full_card(D + at, {k: (t, changes.get(k.split(".")[0].replace("/", "_"), c)) for k, (t, c) in logs.items()}, names)


r = full_card(D + "11:02:00", {**KINDS["speed check"][0], "x-rerun.log": (f"=== fast pass: 1 patches {D}10:50:00\nproposal tests a {D}10:50:00\n=== done {D}10:55:00\n", D + "10:55:00")}, {"run_benchmark"})
check("a short job ends beside a longer one", state_of(r), ("working", "Speed check: toast"))
r = full_card(D + "11:20:00", {**KINDS["speed check"][0], **KINDS["one build"][0], "logs/shell-build4.log": ("[200/500] 30m1.00s S CXX x\n", D + "10:50:00")}, {"siso"})
check("a dead job doesn't hide one that runs", state_of(r), ("working", "Building (build 4)"))
r = full_card(D + "11:02:00", {**KINDS["full build, building"][0], "x-rerun.log": (f"=== fast pass: 1 patches {D}11:01:00\nproposal tests a {D}11:01:00\n=== done {D}11:01:30\n", D + "11:01:30")}, {"run-full3.ps1", "siso"})
check("a job by hand doesn't end a full build that is quiet", state_of(r), ("working", "Building Default with 12 patches"))

# ---- the reporter keeps running, or restarts, while programs come and go
seen, tools = R.programs, R.Programs()
for at, now, want in [(0, {1: ("content_shell", 100, 0)}, (False, False)), (20, {1: ("content_shell", 100, 0), 2: ("content_shell", 1015, 0)}, (True, True)),
                      (300, {1: ("content_shell", 100, 0), 2: ("content_shell", 1015, 0)}, (False, False)), (310, {3: ("siso", 700, 5)}, (True, False)), (320, {3: ("siso", 700, 12)}, (True, True)),
                      (330, {4: ("run_web_tests.py", 100, 1)}, (True, False)), (340, {4: ("run_web_tests.py", 100, 1)}, (True, False)), (350, {5: ("other: git", 1349, 1)}, (False, False))]:
    NOW[0], R.programs = 1000 + at, lambda now=now: now
    tools.look()
    check(f"programs: one that hangs proves nothing, {at}", (tools.any(), bool(tools.any()) and tools.busy()), want)
R.programs = seen
check("programs: what is run counts, not what is named", [R.known(x) for x in (["bash", "-c", "tail siso.log"], ["less", "content_shell.log"], ["/x/siso", "ninja"], ["python3", "/a/run_web_tests.py", "-t"],
      ["pwsh", "-NoProfile", "-File", "/x/daily/run-full3.ps1"], ["pwsh", "-File", "/x/nightly.ps1"], ["clangd"], ["node", "tools/run-tests.mjs"])],
      [None, None, "siso", "run_web_tests.py", "run-full3.ps1", None, None, "run-tests.mjs"])
line = lambda text: R.known(R.words(text))
check("programs: PowerShell and Windows command lines", [line(x) for x in (
    """pwsh -c "while (Get-Process | ? CommandLine -match 'run-full3.ps1 ') { sleep 9 }\"""", "pwsh tools/test-quick-compile.ps1", 'pwsh -c "Get-Content daily/gates.ps1"', "cmd /c type gates.ps1",
    '"C:\\Program Files\\PowerShell\\7\\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "D:\\a b\\daily\\repeat-flaky.ps1" -Until x', """pwsh -Command "cd D:\\x; & 'D:\\x\\daily\\gates.ps1' -Proposal y\"""",
    'C:\\WINDOWS\\system32\\cmd.exe /c ""D:\\depot_tools\\vpython3.bat" third_party/blink/tools/run_web_tests.py -t Default"', "vpython3 -u third_party\\x\\run_benchmark --y", "D:\\p\\content_shell.exe --run-web-tests", "pwsh -NoProfile daily/run-full3.ps1 -Nightly")],
      [None, "test-quick-compile.ps1", None, None, "repeat-flaky.ps1", "gates.ps1", "run_web_tests.py", "run_benchmark", "content_shell", "run-full3.ps1"])

# ---- what an independent check found on 2026-12-30: other work beside, before or after
full, steps_of = KINDS["full build, building"][0], lambda *lines, at, plan="one = First thing\ntwo = Second thing\n": {
    "steps.log": ("".join(f"STEP {n} {k} {D}{t}Z\n" for n, k, t in lines), D + at), "steps-plan.txt": (plan, D + "07:00:00")}
early = {"full-20260310-080000.log": (testing, D + "08:05:00")}
tests_step = steps_of(("one", "START", "15:06:00"), at="08:06:00")
for at in ("08:15:00", "11:00:00", "14:10:00"):
    check(f"1. a killed full build doesn't hide the next step, {at}", state_of(full_card(D + at, {**early, **tests_step}, {"run_web_tests.py": "08:06:05"}, cores=3)), ("working", "First thing"))
check("1. nor do later tests by hand revive it", (state_of(r := full_card(D + "11:00:00", early, {"run_web_tests.py": "10:00:00"}, cores=3)), r["busy"]), (OVER, True))
check("1. but a full build that runs goes before a step", state_of(full_card(D + "09:00:00", {**early, **tests_step}, {"run-full3.ps1": "08:00:00", "siso": "08:05:00"}))[1], "Building Default with 12 patches")
own_log = {"build-full.log": (KINDS["build with its own log"][0]["build-full.log"][0], D + "07:31:00")}
check("2. a later build doesn't revive an old log", state_of(full_card(D + "11:00:00", own_log, {"siso": "10:00:00"}, cores=3)), OVER)
dead = {"logs/shell-build4.log": ("[200/500] 30m1.00s S CXX x\n", D + "08:30:00")}
check("3. a dead job doesn't hide a quiet nightly run", state_of(full_card(D + "11:00:00", {**early, **dead}, {"run-full3.ps1": "08:00:00", "siso": "08:05:00"}, cores=3))[1], "Building Default with 12 patches")
three = {**before, **{f"incubator-perf-toast-blink_perf.dom-{x}-77.log": ("", D + t) for x, t in (("False-1", "10:10:00"), ("True-1", "10:20:00"), ("False-2", "10:31:30"))}}
short = steps_of(("one", "START", "17:00:00"), ("one", "END rc=0 stopped", "17:32:00"), ("two", "START", "17:32:30"), ("two", "END rc=0", "17:34:00"), at="10:34:00")
for names in ((), None):
    check(f"5. a stopped job, then a short step, {names}", state_of(full_card(D + "10:36:00", {**three, **short}, names)), OVER)
ended = steps_of(("one", "START", "16:00:00"), ("one", "END rc=0", "17:00:00"), at="10:00:00")
check("6. between steps", state_of(full_card(D + "10:01:00", ended)), ("working", "Between steps"))
check("6. between steps, and a restart", state_of(full_card(D + "10:01:30", ended, up="10:01:00")), OVER)
check("6. stopped with a step left", state_of(full_card(D + "10:01:00", steps_of(("one", "START", "16:00:00"), ("one", "END rc=0 stopped", "17:00:00"), at="10:00:00"))), OVER)
with tempfile.TemporaryDirectory() as folder:
    NOW[0], path = R.when(D + "11:00:00"), os.path.join(folder, "status-note.txt")
    with open(path, "w") as f:
        f.write("now: Building by hand\nnext: More\n")
    os.utime(path, (R.when(D + "10:50:00"),) * 2)
    for up, want in (("06:00:00", "Building by hand"), ("10:55:00", None)):
        R.started_up = lambda: R.when(D + up)
        check(f"9. a note, and the computer started at {up}", (R.note_file(path)["now"], R.note_file(path)["next"]), (want, ["More"]))
    R.started_up = lambda: 0
    log, watched = os.path.join(folder, "full-1.log"), os.path.join(folder, "watched")
    for path, text, changed in ((log, testing, "08:05:00"), (watched, "", "10:58:00")):
        with open(path, "w") as f:
            f.write(text)
        os.utime(path, (R.when(D + changed),) * 2)
    tools = Tools({}, 0)
    check("4. another file that changes doesn't revive a killed build", R.card(R.Sources([{"kind": "full-build", "log": log, "watch": [watched]}], {}, tools), None, None, tools)["state"], "idle")
    os.makedirs(os.path.join(folder, "Default"))
    with open(os.path.join(folder, "Default", ".siso_port"), "w") as f:
        f.write("x")
    os.utime(f.name, (R.when(D + "10:30:00"),) * 2)
    live = R.Steps()
    live.samples.append((NOW[0] - 1500, 0, 9000))
    for done, want in ((800, True), (5000, False)):
        live.read = lambda out: (done, 9000)
        r = live.add({"state": "idle", "headline": "Nothing running"}, folder)
        check(f"a build's end after {done} steps", (r["progress"]["early"], "eta" not in r), (want, want))
    live.read = lambda out: (386, 5294)
    r = live.add({"state": "working", "headline": "Building Default", "active": NOW[0], "eta": 99, "eta_note": "The builds only",
                  "progress": {"done": 386, "total": 5294, "unit": "build steps"}}, folder)
    check("a full build keeps its time from earlier builds in its first tenth", (r["eta"], r["eta_note"], live.left(386, 5294, NOW[0] - 1500)), (99, "The builds only", None))
    r = live.add({"state": "working", "headline": "Testing toast", "active": NOW[0], "proof": R.TESTS}, folder)
    check("15. a build's count isn't the tests' beside it", (r["headline"], r.get("progress")), ("Testing toast", None))
tests_over = {"results/pt/toast.txt": ("FILES 1\nok   a.html   3/3\n3/3 subtests passed in 5s\n", D + "10:00:00")}
r = full_card(D + "11:00:00", tests_over, {"siso": "10:30:00"}, cores=3)
check("10. another kind of program after a job", (r["state"], r["busy"]), ("idle", True))
check("10. a download after the nightly run", full_card(D + "09:10:00", {"full-20260310-080000.log": (testing + f"=== done {D}09:00:00\n", D + "09:00:00")}, {"get-plain-shell.py": "09:00:10"})["busy"], True)
check("11. a quiet build beside a short test that ended", state_of(full_card(D + "11:03:00", {"logs/shell-build4.log": ("[200/500] 30m1.00s S CXX x\n", D + "10:58:00"), **tests_over}, {"siso": "10:30:00"})), ("working", "Building (build 4)"))
check("11. tests again beside a later speed check that was killed", state_of(full_card(D + "11:00:00", {**three, "x-rerun.log": (f"=== fast pass: 2 patches {D}10:00:00\nproposal tests a {D}10:00:00\n", D + "10:58:00")}, {"fast-pass.ps1": "10:00:00"})), ("working", "Testing 2 patches again"))
paused = {**KINDS["nightly repeats"][0]}
paused["nightly.log"] = (paused["nightly.log"][0] + f"{D}10:40:01 Paused in nightly.local.json.\n", D + "10:40:01")
check("12. paused during the repeats", state_of(full_card(D + "11:02:00", paused, {"repeat-flaky.ps1": "10:30:00"})), ("working", "Repeating unsteady tests"))
nothing = {"full-20260310-100000.log": (f"=== full build {D}10:00:04\n=== nothing to build {D}10:03:00\n=== done {D}10:03:05\n", D + "10:03:05")}
firefox = steps_of(("one", "START", "16:30:00"), at="09:30:00", plan="one = Build Firefox\n")
r = full_card(D + "11:00:00", {**nothing, **firefox}, {"mach": "09:30:02", "rustc": "10:59:00"}, cores=3)
check("13. a Firefox build beside a nightly run that had nothing to do", (state_of(r), r["alive"]), (("working", "Build Firefox"), True))
check("13. and without its programs", state_of(full_card(D + "11:00:00", {**nothing, **firefox}))[0], "idle")
R_long = {"steps.log": ("STEP one START 2026-03-09T17:00:00Z\n", "2026-03-09T10:00:00"), "steps-plan.txt": ("one = First thing\n", "2026-03-09T09:00:00")}
real_when, R.when = R.when, lambda t: real_when(t.replace(D + "2026", "2026"))   # a start on the day before
check("13. a step that runs for more than a day", state_of(full_card(D + "11:00:00", R_long, {"repeat-flaky.ps1": "2026-03-09T10:00:05"}, up="2026-03-01T06:00:00")), ("working", "First thing"))
R.when = real_when
r = full_card(D + "11:05:00", steps_of(("one", "START", "17:00:00"), at="10:00:00"), {"other: curl": "10:00:05"})
check("13. a step that only downloads", (state_of(r), r["alive"]), (("working", "First thing"), True))
broken = {"build-full.log": ("== 2026-03-10T15:00:00Z build-full 0123456789, 30 patches\nPATCHES APPLIED: 30 of 30\nBUILD START 2026-03-10T15:01:00Z\nBUILD ENDED exit 1 after 20 minutes\n", D + "08:21:00")}
one = [("one", "START", "15:00:00"), ("one", "END rc=1", "15:21:05")]
check("14. a failed build that was redone", (r := full_card(D + "11:00:00", {**broken, **steps_of(*one, ("two", "START", "15:30:00"), ("two", "END rc=0", "17:00:00"), at="10:00:00")}))["state"], "idle")
check("14. a failed build that wasn't", full_card(D + "11:00:00", {**broken, **steps_of(*one, at="08:21:05", plan="one = First thing\n")})["state"], "failed")
r = full_card(D + "11:00:00", {**early, "nightly.log": (f"{D}08:00:03 Starting the nightly run. Its log: x/full-20260310-080000.log\n{D}10:30:01 Not started: this copy has commits that aren't on GitHub.\n", D + "10:30:01")})
check("a killed nightly run doesn't hide a warning", (r["state"], r["warnings"]), ("idle", ["The nightly run didn't start: this copy has commits that aren't on GitHub."]))
six = {**before, **{f"incubator-perf-toast-blink_perf.dom-{'TF'[i % 2] == 'T' and 'True' or 'False'}-{i}-77.log": ("", f"{D}10:{10 + 6 * i}:00") for i in range(6)}}
check("the sixth run of a suite is quiet", state_of(full_card(D + "10:58:00", six, {"run_benchmark": "10:35:00"})), ("working", "Speed check: toast"))
r = full_card(D + "11:01:00", {"logs/shell-build4.log": ("[500/500] 30m1.00s S CXX x\nSHELL BUILD EXIT 1\n[200/500] 3m1.00s S CXX x\n", AT)}, {"siso"})
check("a new build in the same log", state_of(r), ("working", "Building (build 4)"))

# ---- the server's own estimates, without starting it
with open(os.path.join(HERE, "server.py")) as f:
    code = f.read()
space = {}
exec(code[code.index("def estimate"):code.index("class Handler")], space)
old = {}
for at, done in [(0, 200), (600, 225), (1200, 250), (1800, 275)]:
    r = {"state": "working", "headline": "x", "progress": {"done": 3, "total": 5, "unit": "steps"}, "part": {"done": done, "total": 300, "unit": "runs each way at most"}}
    space["estimate"](r, old, at)
    old = r
check("server: the running step gets the time, its script none", (r["part"].get("eta"), r.get("eta")), (2400, None))
r = {"state": "working", "headline": "x", "progress": {"done": 3, "total": 5, "unit": "steps"}, "rest": {"low": 4000, "high": 4000, "steps": 1, "unknown": 0, "running": True, "until": None}, "part": {"done": 275, "total": 300, "unit": "runs each way at most", "eta": 5000, "guess": True}}
space["estimate"](r, old, 1800)
space["overall"](r, 1800)
r2 = {"state": "working", "headline": "x", "progress": {"done": 3, "total": 5, "unit": "steps"}, "part": {"done": 275, "total": 300, "unit": "runs each way at most", "early": True}}
space["estimate"](r2, old, 1800)
check("server: no guess early in a build", r2["part"].get("eta"), None)
check("server: its speed beats a time from earlier runs", (r["part"]["eta"], r["eta"]), (2400, 6400))
r = {"state": "working", "headline": "x", "progress": {"done": 3, "total": 5, "unit": "steps"}, "part": {"eta": 5000, "guess": True}}
space["estimate"](r, old, 1800)
check("server: a step with a time and no count", r["part"]["eta"], 5000)

# A weekly run builds Chromium without patches first.
PLAIN = f"=== full build {D}18:00:04\n=== sync {D}18:01:00\n=== build Plain {D}18:02:00\n"
r = look(D + "18:30:00", {LOG: (PLAIN, D + "18:30:00")})
check("weekly: Chromium without patches", (r["headline"], [(x["label"], x["state"]) for x in r["steps"][:3]]),
      ("Building Chromium without patches, for the memory checks", [("Build Chromium without patches", "now"), ("Build Default", "todo"), ("Build Asan", "todo")]))
r = look(D + "20:30:00", {LOG: (PLAIN + "=== no build without patches: the build failed\n=== problem: Chromium without patches couldn't be built for the memory checks, so Google's build of it is used\n"
                               + f"=== stack 12 patches on 0123456789 (attempt 1) {D}20:00:00\n=== build Default {D}20:01:00\n", D + "20:30:00")})
check("weekly: it failed, and the run went on", (r["headline"], [(x["label"], x["state"]) for x in r["steps"][:3]]),
      ("Building Default with 12 patches", [("Build Chromium without patches", "failed"), ("Build Default", "now"), ("Build Asan", "todo")]))

# A run that stops for the day between two batches.
STOP = TWO.split("=== fast pass: 10 patches")[0] + f"=== paused: 10 of 12 patches are left {D}21:20:30\n"
r = look(D + "23:50:00", {LOG: (STOP, D + "21:20:30"), "run-state.json": ({"started": "2026-03-11T01:00:04.1884969Z", "daily": False, "phase": "test", "count": 12,
          "plan": [{"names": ["full-a", "full-b"], "own": False, "done": True}, {"names": [f"own-{x}" for x in "abcdefghij"], "own": False, "done": False}]}, D + "21:20:30"),
          "nightly.log": (f"{D}18:00:03 Starting the weekly run, on a new Chromium. Its log: x\\{LOG}\n{D}21:20:31 Stopped for the day; the run goes on at 23:59.\n{D}23:30:01 Stopped for the day; the run goes on at 23:59.\n", D + "23:30:01")})
check("paused for the day", (r["state"], r["headline"], r["note"], r["next"], r["warnings"]),
      ("idle", "The weekly run is paused for the day", "2 of 12 patches tested. It goes on with the others at its next start.", ["The run goes on, at 11:59 PM"], []))

# The speed checks that wait, from the log of the script that runs them.
queue = "=== zero left out: another version is in the build\r\n5 patches\r\none 1 ~45 min\r\ntwo 2 ~60 min\r\nthree 1 ~50 min\r\nfour 2 ~124 min\r\nfive 1 ~10 min\r\n=== one 2026-03-10T10:00:00\r\nTrue 40 min\r\n=== published one 2026-03-10T10:40:00 ## main\r\n=== two 2026-03-10T10:41:00\r\n"
def waits(until, at="10:51:00", text=queue, last=""):
    r = look(D + at, {"steps.log": ("STEP perf-one START 2026-03-10T17:00:00Z\nSTEP perf-one END rc=0 2026-03-10T17:40:00Z\nSTEP perf-two START 2026-03-10T17:41:00Z\n" + last, D + "10:41:00"),
                             "steps-plan.txt": (f"perf-one = Speed check: one ~45 min\nperf-two = Speed check: two ~60 min\n{until}", D + "10:41:00"), "night-speed.log": (text, D + "10:41:00")})
    server["overall"](r, NOW[0])
    return r
names = lambda xs: [x["label"].split(": ")[-1] for x in xs or []]
r = waits(f"# until {D}13:00:00\n")
check("queue: what fits today, and what doesn't", (names(r["steps"]), names(r.get("later")), r["progress"]["total"], r["later"][0]["about"]), (["one", "two", "three", "five"], ["four"], 4, [7440, 7440]))
check("queue: this run ends at its set time", (r["eta"], r.get("eta_kind")), (R.when(D + "13:00:00"), "most"))
r = waits(f"# until {D}12:33:00\n")
check("queue: 6% to spare, as in the script", (names(r["steps"]), names(r["later"])), (["one", "two", "five"], ["three", "four"]))
r = waits(f"# until {D}13:00:00\n", at="11:40:30", text=queue + "=== published two 2026-03-10T11:40:00 ## main\r\n", last="STEP perf-two END rc=0 2026-03-10T18:40:00Z\n")
check("queue: between two checks", (r["state"], r["headline"], names(r["steps"]), names(r["later"])), ("working", "Between steps", ["one", "two", "three", "five"], ["four"]))
r = waits(f"# until {D}13:00:00\n", text=queue + "=== five left out: no time before the end\r\n")
check("queue: one that the script left out", names(r["later"]), ["four", "five"])
r = waits(f"# until {D}13:00:00\n", text=queue + "=== end\r\n")
check("queue: gone through", (names(r["steps"]), names(r["later"])), (["one", "two"], ["three", "four", "five"]))
r = waits("")
check("queue: all of them, for a script that goes on to the end", (names(r["steps"]), r.get("later"), r["eta"]), (["one", "two", "three", "four", "five"], None, R.when(D + "14:45:00")))
check("queue: one from another run says nothing", names(waits("", text=queue.replace("10:41:00", "03:41:00"))["steps"]), ["one", "two"])
r = waits("", last="STEP perf-two END rc=0 stopped 2026-03-10T17:50:00Z\nSTEP hand START 2026-03-10T17:50:10Z\n")
check("queue: something else runs now", (r["headline"], names(r["later"])), ("hand", ["three", "four", "five"]))

# ---- times in hours, and a step that began again after it was cut off
log = "STEP get START 2026-03-10T15:50:00Z\nSTEP get END rc=0 2026-03-10T16:00:00Z\nSTEP build START 2026-03-10T16:00:00Z\nSTEP build START 2026-03-10T16:20:00Z\nSTEP build END rc=0 stopped 2026-03-10T16:30:00Z\nSTEP build START 2026-03-10T16:31:00Z\n"
def hours(plan, at=D + "09:32:00"):
    return look(D + "09:40:00", {"steps.log": (log, at), "steps-plan.txt": (plan, D + "08:00:00")})
r = hours("get = Get the code\nbuild = Full build ~3 h\ntests = Tests ~1 h 30 min\nmore = More ~1.5 h\nlast = Last ~20 min\nplain = Only ~\n")
check("plan: hours", [(x["label"], x.get("about")) for x in r["steps"][1:]], [("Full build", [10800] * 2), ("Tests", [5400] * 2), ("More", [5400] * 2), ("Last", [1200] * 2), ("Only ~", None)])
check("a step that began again is one step", ([(x["name"], x["state"], x.get("note")) for x in r["steps"]][:2], r["progress"]), ([("get", "done", ""), ("build", "now", "Started 3 times, because it was stopped before")], {"done": 1, "total": 6, "unit": "steps"}))

r = hours("get = Get the code\nbuild = Full build ~3 h\nspeed = Speed trial from 10 PM ~7 h\nafter = Report, from 6:30 am ~10 min\n")
check("plan: a step that waits for a time", [(x["label"], x.get("from"), x["about"]) for x in r["steps"][2:]],
      [("Speed trial", R.when(D + "22:00:00"), [25200] * 2), ("Report", R.when("2026-03-11T06:30:00"), [600] * 2)])
server["overall"](r, NOW[0])
check("plan: the wait counts in the end", r["eta"], R.when("2026-03-11T06:40:00"))

kept, log = log, "STEP b START 2026-03-10T16:00:00Z\nSTEP b END rc=0 2026-03-10T16:20:00Z\nSTEP a START 2026-03-10T16:21:00Z\n"
check("plan: a step out of order keeps its time", [(x["name"], x["state"], x.get("about")) for x in hours("first = First ~5 min\na = Build A ~14 min\nb = B ~20 min\nc = C ~10 min\n")["steps"]],
      [("a", "now", [840, 840]), ("b", "done", None), ("c", "todo", [600, 600])])
log = kept

# ---- unrelated work a few minutes later
mem = "STEP memory START 2026-03-10T16:00:00Z\nSTEP memory END rc=0 2026-03-10T16:30:00Z\n"
def other(more, plan="memory = Memory checks\n# new run: Firefox\nfetch = Get Firefox\nbuild = Build Firefox\n"):
    r = look(D + "09:40:00", {"steps.log": (mem + more, D + "09:39:00"), "steps-plan.txt": (plan, D + "08:00:00")})
    return [(x["name"], x["state"]) for x in r["steps"]] if r.get("steps") else r["state"], r.get("progress")
check("new run: its own list", other("STEP fetch START 2026-03-10T16:35:00Z\n"), ([("fetch", "now"), ("build", "todo")], {"done": 0, "total": 2, "unit": "steps"}))
check("new run: also with a step that isn't planned", other("STEP fetch START 2026-03-10T16:32:00Z\nSTEP fetch END rc=0 2026-03-10T16:35:00Z\nSTEP odd START 2026-03-10T16:35:05Z\n")[0], [("fetch", "done"), ("odd", "now"), ("build", "todo")])
check("new run: not begun yet", other("STEP memory START 2026-03-10T16:35:00Z\n", "first = First\nmemory = Memory checks\n# New run\nfetch = Get Firefox\n")[0], [("memory", "done"), ("memory", "now")])
def after(more, at="09:40:00", plan="memory = Memory checks\n# new run\nfetch = Get Firefox from 10 PM ~20 min\nbuild = Build Firefox\n# after: Turns off\n"):
    r = look(D + at, {"steps.log": (mem + more, D + at), "steps-plan.txt": (plan, D + "08:00:00")})
    return r["state"], [(x["label"], x.get("about", [0])[0]) for x in r.get("after") or []]
todo = [("Get Firefox", 1200), ("Build Firefox", 0), ("Turns off", 0)]
check("after: the next run, and then off", after("STEP memory START 2026-03-10T16:35:00Z\n"), ("working", todo))
check("after: its last run", after("STEP fetch START 2026-03-10T16:35:00Z\n"), ("working", todo[2:]))
check("after: waiting for the next run", after(""), ("idle", todo))
check("after: just between two runs", after("", "09:31:00"), ("working", todo))
check("after: the rest of a plan goes on waiting", after("", "23:40:00"), ("idle", todo))
NOW[0] = R.when("2026-03-10T23:00:00")
check("a time of day", [R.coming(*x) for x in (("12", "30", "AM"), ("12", None, "AM"), ("12", "00", "PM"), ("11", "30", "PM"), ("7", None, "am"))],
      [R.when(x) for x in ("2026-03-11T00:30:00", "2026-03-11T00:00:00", "2026-03-11T12:00:00", "2026-03-10T23:30:00", "2026-03-11T07:00:00")])
r = look("2026-03-12T09:40:00", {"steps.log": (mem, D + "09:30:00"), "steps-plan.txt": ("memory = Memory checks\n# new run\nfetch = Get Firefox\n# after: Turns off\n", D + "08:00:00")})
check("after: an old plan says nothing", (r["state"], r.get("after")), ("idle", []))
grouped = """memory = Memory checks
# new run
eq-build = queries > Build ~20 min
eq-tests = queries > Proposal tests ~2 min
# new run: Speed trial
one = First round from 10 PM ~4 h
two = Second round ~1 h
# new run: Something
three = No time
"""
r = look(D + "09:40:00", {"steps.log": (mem + "STEP eq-build START 2026-03-10T16:35:00Z\n", D + "09:35:00"), "steps-plan.txt": (grouped, D + "08:00:00")})
check("groups: each step knows its own", ([(x["label"], x.get("group"), x["about"]) for x in r["steps"]], r["headline"]), ([("queries: Build", "queries", [1200] * 2), ("queries: Proposal tests", "queries", [120] * 2)], "queries: Build"))
check("after: a run with a name is one line", r["after"], [{"label": "Speed trial", "about": [18000, 18000], "from": R.when(D + "22:00:00")}, {"label": "Something"}])
check("new run: without the line, one list", other("STEP fetch START 2026-03-10T16:35:00Z\n", "memory = Memory checks\nfetch = Get Firefox\n")[0], [("memory", "done"), ("fetch", "now")])

r = hours("get = Get the code\nbuild = Full build\n")
check("cost: a run counts from its first step, also one that began again", r["ran"], [R.when(D + "08:50:00"), None])
r = look(D + "09:40:00", {"steps.log": (mem, D + "09:30:00"), "steps-plan.txt": ("memory = Memory checks\n", D + "08:00:00")})
check("cost: a run that ended", (r["state"], r["ran"]), ("idle", [R.when(D + "09:00:00"), R.when(D + "09:30:00")]))

# ---- a rented computer that comes back with more CPUs
cpus, R.os.cpu_count = R.os.cpu_count, lambda: 90
real_start, R.started_up = R.started_up, lambda: R.when(D + "09:00:00")
NOW[0], state = R.when(D + "10:00:00"), {}
R.note_size(state, 8)
R.note_size(state, 8)
check("size: noted once, from the start", (state["sizes"], R.size_at(R.when(D + "08:00:00")), R.size_at()), ([[0, 8], [R.when(D + "09:00:00"), 90]], 8, 90))
f = R.FullBuild({"log": "/nowhere/full*.log"}, {"timed": {"Default": {str(int(R.when(D + "01:00:00"))): 270}}})
check("size: a build's time from the other size", f.minutes("Default"), 24)
sizes = "STEP tests-a START 2026-03-10T13:00:00Z\nSTEP tests-a END rc=0 2026-03-10T14:00:00Z\nSTEP tests-a START 2026-03-10T16:10:00Z\n"
again = "STEP tests-a END rc=0 2026-03-10T16:20:00Z\nSTEP tests-a START 2026-03-10T16:20:10Z\n"
late = lambda text: look(D + "09:25:00", {"steps.log": (text, D + "09:21:00"), "steps-plan.txt": ("tests-a = Web tests\n", D + "05:00:00")})["steps"][-1]["about"]
check("size: steps on fewer CPUs don't count, those since do", (late(sizes), late(sizes + again)), (None, [600, 600]))
check("size: a planned time for the other size doesn't count", (hours("build = Full build ~3 h\n")["steps"][0]["label"], hours("build = Full build ~3 h\n")["steps"][0]["about"]), ("Full build", None))
def price(settings):
    c = R.Cost({"created": "2026-03-10T08:00:00Z", "per_hour_always": 0.03, **settings}, {"on": {"old": [R.when(D + "02:00:00"), R.when(D + "04:00:00")], boot: [R.when(D + "09:00:00"), R.when(D + "09:30:00")]}})
    c.checked = NOW[0]
    return c.report()
NOW[0] = R.when(D + "10:00:00")
with open("/proc/sys/kernel/random/boot_id") as f:
    boot = f.read().strip().replace("-", "")
r = price({"per_hour_by_cpus": {"8": 0.1, "90": 0.9}})
check("size: each start at its own price", (round(r["on_cost"], 6), r["per_hour_on"], r["on"]), (1.1, 0.9, 10800))
r = price({"per_hour_on": 0.1})
check("cost: each time it was on, for one run", [x[2] for x in r["spans"]], [0.1, 0.1])
check("size: one price", (round(r["on_cost"], 6), r["per_hour_on"]), (0.3, 0.1))
R.os.cpu_count = lambda: 8   # back to the small one
R.started_up = lambda: R.when(D + "12:00:00")
NOW[0] = R.when(D + "12:01:00")
R.note_size(state, 8)
check("size: small again", (len(state["sizes"]), R.size_at(), R.size_at(R.when(D + "10:00:00"))), (3, 8, 90))
R.SIZES.clear()
R.os.cpu_count, R.started_up = cpus, real_start

with tempfile.TemporaryDirectory() as folder:   # the history: a line only when what a card says changes
    space = {"os": os, "json": json, "time": time, "HISTORY": os.path.join(folder, "history.jsonl")}
    exec(code[code.index("def remember"):code.index("def estimate")], space)
    first, second = {"state": "idle", "headline": "Nothing running", "active": 1}, {"state": "idle", "headline": "Nothing running", "busy": True, "unlogged": [{"what": "Web tests"}]}
    for r, old in ((first, {}), ({**first, "active": 2}, first), (second, first), ({**second, "off": 5}, second)):
        space["remember"]("A", r, old)
    with open(space["HISTORY"]) as f:
        lines = [json.loads(x) for x in f]
    check("history: only changes", [(x["name"], x.get("busy"), x.get("off")) for x in lines], [("A", None, None), ("A", True, None), ("A", True, 5)])

print(f"{count - bad} of {count} checks passed")
sys.exit(1 if bad else 0)
