#!/usr/bin/env python3
"""Shows that the status page's tests can fail: breaks dashboard/ in one place after the other, in a copy, and runs the tests on it.
Each fault has to be found.

  python3 tools/test-status-page-tests.py [part of a fault's name]
"""
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

TOOLS = os.path.dirname(os.path.abspath(__file__))
SOURCE = os.path.join(TOOLS, "..", "dashboard")
DAYS, VIEW = "test-status-page-days.py", "test-status-page-view.js"
FAULTS = [   # what, the test that has to find it, file, the text there, what it becomes
    ("the last run of the plan counts as the present one", DAYS, "report.py", 'current = going[-1]["run"] if going else last["run"] if found else 0', 'current = max([x["run"] for x in steps if x.get("start")], default=0)'),
    ("a step is called quiet while its program runs", DAYS, "report.py", 'if busy or r["alive"] and (tools.cores', 'if busy or False and (tools.cores'),
    ("a stuck step is never quiet", DAYS, "report.py", "(tools.cores >= 0.05 or soon)", "True"),
    ("what comes after a full build is left out", DAYS, "report.py", 'r["after"] = chain.upcoming()', "pass"),
    ("a name that comes again is the first one", DAYS, "report.py", "if k == 0 and len(found) < len(whole):", "if False:"),
    ("a long break drops the steps before it", DAYS, "report.py", "> quiet and not together:", "> quiet:"),
    ("the count of steps", DAYS, "report.py", 'sum(x["state"] not in ("todo", "now") for x in steps)', 'sum(x["state"] == "failed" for x in steps)'),
    ("the count of tested patches", DAYS, "report.py", 'elif m := re.match(r"=== published \\[\\S+\\] (\\S+) ", line):', 'elif m := re.match(r"=== published \\[1\\S+\\] (\\S+) ", line):'),
    ("a step's start", DAYS, "report.py", 'steps[i].update(state="now", start=at, end=None)', 'steps[i].update(state="now", start=at - 300, end=None)'),
    ("a damaged line takes the card away", DAYS, "report.py", "if IMPOSSIBLE.search(text):", "if False:"),
    ("a record's run that was killed seems to go on", DAYS, "report.py", 'worker.lives(x.get("owner"))]', "True]"),
    ("a step by hand takes the run's place", DAYS, "report.py", 'key=lambda x: (not x.get("by_hand"), x["begun"])', 'key=lambda x: x["begun"]'),
    ("a run that waits isn't in “Up next”", DAYS, "report.py", "return [self.line(x) for x in waiting] + ", "return "),
    ("the check isn't run", DAYS, "report.py", "watcher = checker.Watcher(cfg) if checker else None", "watcher = None"),
    ("the check warns at once", DAYS, "check.py", "EVERY, LASTS = 60, 150", "EVERY, LASTS = 60, 0"),
    ("the check never warns", DAYS, "check.py", "if now - self.since[kind] >= LASTS", "if False"),
    ("the check doesn't read the log", DAYS, "check.py", "out += written_steps(", "written_steps("),
    ("the check doesn't read the records", DAYS, "check.py", "out += found + records", "out += found"),
    ("the check doesn't look at the programs", DAYS, "check.py", "out += programs_say(", "programs_say("),
    ("the check doesn't look at the card itself", DAYS, "check.py", "    out = shape(r)\n", "    out = []\n"),
    ("the check doesn't read the full build's log", DAYS, "check.py", "found, full = full_build(", "_, full = found, None = [], None; full_build("),
    ("a name can be in a plan twice", DAYS, "steps.py", "if name in names:", "if False:"),
    ("a plan doesn't have to say what comes next", DAYS, "steps.py", "if not isinstance(then, list):\n        wrong.append(", "if not isinstance(then, list):\n        str("),
    ("unfinished labels are taken", DAYS, "steps.py", 'return f"{what} looks unfinished: {text!r}"', "return None"),
    ("a failed command's exit code is lost", DAYS, "steps.py", "rc = execute(command, alive=rec.alive)", "rc = execute(command, alive=rec.alive) and 0"),
    ("a record that can't be written stops the work", DAYS, "steps.py", "        except OSError as e:\n            if not self.said:", "        except ZeroDivisionError as e:\n            if not self.said:"),
    ("a step goes on after the one that failed", DAYS, "steps.py", 'if x["if_failed"] == "stop":', "if False:"),
    ("a changed plan isn't taken", DAYS, "steps.py", "            rec.take_change()\n            x = next(", "            x = next("),
    ("two steps written at once", DAYS, "steps.py", 'if x["state"] != "now":\n                return refuse(', 'if False:\n                return refuse('),
    ("each missing file costs time", DAYS, "steps.py", "        except FileNotFoundError:\n            return None\n", ""),
    ("the server forgets the cards", DAYS, "server.py", "        json.dump(latest, f)", "        json.dump({}, f)"),
    ("the server's history grows", DAYS, "server.py", "> 5_000_000", "> 5_000_000_000"),
    ("the server takes any name", DAYS, "server.py", "if name not in ABOUT:", "if False:"),
    ("an exit code above 9 counts as done", DAYS, "report.py", '"done" if re.search(r"rc=0\\s*$", rest) else "failed"', '"failed" if re.search(r"rc=[1-9]$", rest) else "done"'),
    ("a run above the present one is forgotten", DAYS, "report.py", "later = earlier + later", "pass"),
    ("a short gap ends the run", DAYS, "report.py", "time.time() - last < 300 and last", "time.time() - last < 20 and last"),
    ("the steps left over are lost", DAYS, "report.py", "return self.waiting + self.after if age", "return self.after if age"),
    ("a step that waits is quiet", DAYS, "report.py", "or waits and soon is not False:", "or False:"),
    ("12 AM is noon", "test-status-page.py", "report.py", "hour=int(hour) % 12 + 12", "hour=int(hour) + 12 * (int(hour) < 12) - 12 * (int(hour) < 12) + 12"),
    ("the end leaves out a wait", "test-status-page.py", "server.py", "low, high = max(low, begins) + short, max(high, begins) + long", "low, high = low + short, high + long"),
    ("another program with the same number is the run", DAYS, "steps.py", 'mark(owner.get("pid")) == owner["mark"]', 'bool(mark(owner.get("pid")))'),
    ("a step that can't be done in time begins", DAYS, "steps.py", 'begins + x["minutes"] * 60 > rec.r["until"]', 'begins > rec.r["until"]'),
    ("a run is lost behind newer ones", DAYS, "steps.py", 'over = [x["id"] for x in found if x["ended"]][:-count]', 'over = [x["id"] for x in found][:-count]'),
    ("a sign that the screen doesn't know stops the work", DAYS, "steps.py", 'stream.reconfigure(errors="replace")', "pass"),
    ("a script's changed plan isn't taken", DAYS, "steps.py", "        rec.take_change()\n        x = rec", "        x = rec"),
    ("the check misses a run that waits", DAYS, "check.py", 'if not x["ended"] and not x["begun"] and now', "if False and now"),
    ("the check misses what was planned on an idle card", DAYS, "check.py", "if not working and places and age(plan_file) < 86400:", "if False:"),
    ("old cards look new", VIEW, "page.html", "now - c.received > 75", "false"),
    ("the warning isn't shown", VIEW, "page.html", "if (c.doubt?.length) box.append(", "if (false) box.append("),
    ("a doubtful card says Working", VIEW, "page.html", 'if (c.doubt?.length) return ["warn", "Unclear", "warn"];', ""),
    ("“Up next” isn't shown", VIEW, "page.html", 'out.push(...list("Up next"', 'void (...x => x)(...list("Up next"'),
    ("the bar is always full", VIEW, "page.html", "Math.min(100, 100 * p.done / p.total)", "100"),
    ("the times aren't Pacific", VIEW, "page.html", 'timeZone: "America/Los_Angeles"', 'timeZone: "America/New_York"'),
    ("the steps aren't shown", VIEW, "page.html", "(c.steps || []).map(s => el(\"li\", s.state,", "[].map(s => el(\"li\", s.state,"),
    ("long words run out of the card", VIEW, "page.html", "overflow-wrap: anywhere", "overflow-wrap: normal"),
    ("a lost host isn't noticed", VIEW, "page.html", "Date.now() - last > 20000", "false"),
]


def try_one(fault):
    what, test, name, old, new = fault
    with tempfile.TemporaryDirectory() as folder:
        copy = os.path.join(folder, "dashboard")
        shutil.copytree(SOURCE, copy, ignore=shutil.ignore_patterns("__pycache__"))
        path = os.path.join(copy, name)
        with open(path, encoding="utf-8") as f:
            text = f.read()
        if old not in text:
            return what, "its text isn't in the file any more: correct it here"
        with open(path, "w", encoding="utf-8") as f:
            f.write(text.replace(old, new))
        x = subprocess.run([sys.executable if test.endswith(".py") else "node", os.path.join(TOOLS, test)], capture_output=True, text=True,
                           env={**os.environ, "STATUS_PAGE_DIR": copy, "FIRST": "1"}, timeout=170)
        return what, "" if x.returncode else "no test noticed it"


chosen = [f for f in FAULTS if len(sys.argv) < 2 or sys.argv[1] in f[0]]
with ThreadPoolExecutor(os.cpu_count() or 2) as pool:
    missed = [(what, why) for what, why in pool.map(try_one, chosen) if why]
for what, why in missed:
    print(f"MISSED {what}: {why}")
print(f"{len(chosen) - len(missed)} of {len(chosen)} faults found")
sys.exit(bool(missed))
