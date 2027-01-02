#!/usr/bin/env python3
"""Shows that the status page's tests can fail: breaks dashboard/ in one place after the other, in a copy, and runs the tests on it.
Each fault has to be found.

  python3 tools/test-status-page-tests.py [part of a fault's name, or 1/3 for the first third]
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

TOOLS = os.path.dirname(os.path.abspath(__file__))
SOURCE = os.path.join(TOOLS, "..", "dashboard")
WEEKS, DAYS, VIEW, MAIN = "test-status-page-weeks.py", "test-status-page-days.py", "test-status-page-view.js", "test-status-page.py"
FAULTS = [   # what, the test that has to find it, file, the text there, what it becomes
    ("the last run of the plan counts as the present one", DAYS, "report.py", 'current = going[-1]["run"] if going else last["run"] if found else 0', 'current = max([x["run"] for x in steps if x.get("start")], default=0)'),
    ("a step is called quiet while its program runs", DAYS, "report.py", 'if busy or r["alive"] and (tools.cores', 'if busy or False and (tools.cores'),
    ("a stuck step is never quiet", DAYS, "report.py", "(tools.cores >= 0.05 or soon)", "True"),
    ("what comes after a full build is left out", DAYS, "report.py", 'r["after"] = chain.upcoming(r.get("whole_run") if r["state"] == "working" else None)', "pass"),
    ("a name that comes again is the first one", DAYS, "report.py", "if k == 0 and len(found) < len(whole):", "if False:"),
    ("a long break drops the steps before it", DAYS, "report.py", "> quiet and not together:", "> quiet:"),
    ("the count of steps", DAYS, "report.py", 'sum(x["state"] not in ("todo", "now") for x in steps)', 'sum(x["state"] == "failed" for x in steps)'),
    ("the count of tested patches", DAYS, "report.py", 'elif m := re.match(r"=== published \\[\\S+\\] (\\S+) ", line):', 'elif m := re.match(r"=== published \\[1\\S+\\] (\\S+) ", line):'),
    ("a step's start", DAYS, "report.py", 'steps[i].update(state="now", start=at, end=None)', 'steps[i].update(state="now", start=at - 300, end=None)'),
    ("a damaged line takes the card away", DAYS, "report.py", "if IMPOSSIBLE.search(text):", "if False:"),
    ("a record's run that was killed seems to go on", DAYS, "report.py", 'worker.lives(x.get("owner"))]', "True]"),
    ("a step by hand takes the run's place", DAYS, "report.py", 'key=lambda x: (bool(works(x)), not x.get("by_hand"), x["begun"])', 'key=lambda x: (bool(works(x)), x["begun"])'),
    ("a run that waits isn't in “Up next”", DAYS, "report.py", "return [self.line(x) for x in waiting] + ", "return "),
    ("the check isn't run", DAYS, "report.py", "watcher = checker.Watcher(cfg) if checker else None", "watcher = None"),
    ("the check warns at once", DAYS, "check.py", "EVERY, LASTS = 60, 150", "EVERY, LASTS = 60, 0"),
    ("the check never warns", DAYS, "check.py", "if now - self.since[kind] >= LASTS", "if False"),
    ("the check doesn't read the log", DAYS, "check.py", "out += written_steps(", "written_steps("),
    ("the check doesn't read the records", DAYS, "check.py", "out += found + records", "out += found"),
    ("the check doesn't look at the programs", DAYS, "check.py", "out += programs_say(", "programs_say("),
    ("the check doesn't look at the card itself", DAYS, "check.py", '    out = shape(r, r.get("log") == "steps.log")\n', "    out = []\n"),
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
    ("the steps left over are lost", DAYS, "report.py", "return self.waiting + [x for x in self.after if x not in over]", "return [x for x in self.after if x not in over]"),
    ("a step that waits is quiet", DAYS, "report.py", "or waits and soon is not False:", "or False:"),
    ("12 AM is noon", "test-status-page.py", "report.py", "hour=int(hour) % 12 + 12", "hour=int(hour) + 12 * (int(hour) < 12) - 12 * (int(hour) < 12) + 12"),
    ("the end leaves out a wait", "test-status-page.py", "server.py", "low, high = max(low, begins) + short, max(high, begins) + long", "low, high = low + short, high + long"),
    ("another program with the same number is the run", DAYS, "steps.py", 'mark(owner.get("pid")) == owner["mark"]', 'bool(mark(owner.get("pid")))'),
    ("a step that can't be done in time begins", DAYS, "steps.py", 'begins + x["minutes"] * 60 > rec.r["until"]', 'begins > rec.r["until"]'),
    ("a run is lost behind newer ones", DAYS, "steps.py", 'sorted((x for x in found if x["ended"]), key=lambda x: x["ended"])', 'sorted(found, key=lambda x: x["ended"] or x["made"])'),
    ("a sign that the screen doesn't know stops the work", DAYS, "steps.py", 'stream.reconfigure(errors="replace")', "pass"),
    ("a script's changed plan isn't taken", DAYS, "steps.py", "        rec.take_change()\n        x = rec", "        x = rec"),
    ("the check misses a run that waits", DAYS, "check.py", 'if not x["ended"] and not x["begun"] and now', "if False and now"),
    ("the check misses what was planned on an idle card", DAYS, "check.py", "if (not working or beside) and places and age(plan_file) < 86400:", "if False:"),
    ("a stopped step of a later run isn't to come", DAYS, "report.py", 'if x["run"] > current and x["state"] in ("done", "failed", "now")}', 'if x["run"] > current and x.get("start")}'),
    ("a wait for a time ends the list", DAYS, "report.py", "or found[i][0] in begins)", "or False)"),
    ("another run's steps are lost", DAYS, "report.py", "for x in [x for x in going if x is not run]:", "for x in []:"),
    ("a run that waits hides other work", DAYS, "report.py", 'and not own or not works(run)):', 'and not own):'),
    ("a step by hand loses what comes next", DAYS, "report.py", "else self.last(over)   #", "else None   #"),
    ("a passed time is the next night's", DAYS, "report.py", 'time.time() - 12 * 3600) if works', 'time.time()) if works'),
    ("an error in a batch isn't shown", DAYS, "report.py", 'if r.get("error"):', "if False:"),
    ("a set end is the end of everything", DAYS, "server.py", 'and not rest.get("exact") and', "and"),
    ("what doesn't fit is to come", DAYS, "report.py", 'if run.get("until") and ends > run["until"]:', "if False:"),
    ("the check doesn't see programs beside an idle card", DAYS, "check.py", "cores >= 0.5 and any(now - start > 600", "cores >= 5 and any(now - start > 600"),
    ("the check misses another run's steps", DAYS, "check.py", 'if r.get("log") != x["id"] and r.get("state") == "working":', "if False:"),
    ("a step that was running is done", DAYS, "steps.py", 'if x["state"] == "now":\n                x.update(state="stopped"', 'if x["state"] == "now":\n                x.update(state="done"'),
    ("what a command started goes on", DAYS, "steps.py", "ours = family(p.pid)", "ours = {p.pid: mark(p.pid)}"),
    ("a full disk stops the work", DAYS, "steps.py", "    except (OSError, ValueError):\n        try:   # and", "    except ZeroDivisionError:\n        try:   # and"),
    ("a strange card stops the page", VIEW, "page.html", "try { return computer(c); } catch (e) {", "return computer(c); try {} catch (e) {"),
    ("late isn't said", VIEW, "page.html", "e.eta < now - 300;", "false;"),
    ("what an interrupted run still has is lost", DAYS, "report.py", "for name, label in mine[ran[-1] + 1:]]", "for name, label in []]"),
    ("a longer step from before is lost", DAYS, "report.py", "and self.programs.older(f[3], top):", "and False:"),
    ("a step beside a full build is lost", DAYS, "report.py", 'r["also"] = [x["label"] for x in begun if x["state"] == "now"]', "pass"),
    ("two times of day in one night", DAYS, "report.py", 'if x["from"] < before or', "if"),
    ("a time that had long passed", DAYS, "report.py", 'ends - x["from"] > 12 * 3600', 'ends - x["from"] > 99 * 3600'),
    ("work that was killed yesterday is forgotten", DAYS, "report.py", 'note="was cut off")\n                self', 'note="ended")\n                self'),
    ("a failed build hides what failed later", DAYS, "report.py", 'or final["start"] > (r.get("ended") or r.get("active") or last)', "or False"),
    ("60 mins isn't read", DAYS, "report.py", "min(?:ute)?s?)?$", "min)?$"),
    ("a test of line breaks waits", DAYS, "report.py", "break($| (for|until|of|at)", "break( |$| (for|until|of|at)"),
    ("a run that was cut off is forgotten", DAYS, "report.py", 'or (x["ended"] or goes_on) and not bad or', "or not bad or"),
    ("a cut-off run's start is its end", DAYS, "report.py", 'return x["ended"] or max([x["begun"], x.get("touched") or 0]', 'return x["ended"] or max([x["begun"]]'),
    ("the check misses how a step ended", DAYS, "check.py", 'x["state"] != ran[2] or', ""),
    ("the check misses a killed full build", DAYS, "check.py", "if programs is not None and not runs and age(path) > 900", "if False"),
    ("the check misses a killed step", DAYS, "check.py", "if now - step[\"start\"] > max(1800, 2 * planned)", "if False"),
    ("the check takes another step's file", DAYS, "check.py", "            continue   # it's that one's", "            pass"),
    ("a length from 20 min to 1 h", VIEW, "page.html", "round(high) < 3600", "high < 3570"),
    ("the server's speed from before a restart", DAYS, "server.py", ' or done < pace.get("last", pace["done"])', ""),
    ("the day isn't said", VIEW, "page.html", "day(s) === day(now) ? time(s)", "Math.abs(now - s) < 86400 ? time(s)"),
    ("only the first batch counts", MAIN, "report.py", 'done |= {n for p in parts if p["done"]', 'done |= {n for p in parts[:1] if p["done"]'),
    ("a step that the card doesn't have takes it away", DAYS, "report.py", "steps.index(last) if last in steps else len(steps)", "steps.index(last)"),
    ("a stopped step is an error", DAYS, "report.py", 'state = "stopped" if "stopped" in rest else "done" if', 'state = "done" if'),
    ("a break beside a longer step", DAYS, "report.py", "together = together or any(f[1]", "together = together or False and any(f[1]"),
    ("a run that goes on after another", DAYS, "report.py", "together = together or any(section", "together = together or False and any(section"),
    ("a step from before a full build is lost", DAYS, "report.py", "if proven:   # it still goes on beside that", "if False:"),
    ("a run that went first comes again", DAYS, "report.py", 'x["state"] == "todo" and x["name"] in ran)', "False)"),
    ("two steps wait for the same time", DAYS, "report.py", 'if x["from"] < before or', 'if x["from"] <= before or'),
    ("a longer step beside the last one isn't in the end", DAYS, "report.py", 'for x in steps if x["state"] == "now" and x is not now and x.get("about")]', "for x in []]"),
    ("a finished run takes the older plan away", DAYS, "report.py", '        planned = r.get("after")\n', "        planned = None\n"),
    ("a run that waits loses its length", DAYS, "report.py", "if key not in out or len(x) > len(out[key]):", "if key not in out:"),
    ("what doesn't fit in another run is to come", DAYS, "report.py", 'if run.get("until") and ends > run["until"]:\n                late', 'if run.get("until") and ends > run["until"] + 9999:\n                late'),
    ("steps.py begins what doesn't fit", DAYS, "steps.py", 'begins + x["minutes"] * 60 > rec.r["until"]', 'begins > rec.r["until"]'),
    ("a change during a step that fails is lost", DAYS, "steps.py", "        self.take_change()   # one", "        # one"),
    ("a closed terminal leaves the command running", DAYS, "steps.py", '"SIGINT", "SIGHUP")', '"SIGINT")'),
    ("a closed screen stops the work", DAYS, "steps.py", "        if stream:\n", "        if True:\n"),
    ("a long run is forgotten", DAYS, "steps.py", 'if x["ended"]), key=lambda x: x["ended"])', 'if x["ended"]), key=lambda x: x["id"])'),
    ("the check doesn't compare a record", DAYS, "check.py", "out += same_steps(r, x, now, os.path.exists(path[:-5] + \".change\"))", "pass"),
    ("the check misses the headline", DAYS, "check.py", 'if now_on and r.get("headline") not in now_on:', "if False:"),
    ("a full build that goes on is a false alarm", DAYS, "check.py", 'resumed = "=== going on with the run" in log', "resumed = False"),
    ("a computer's last minutes are called live", VIEW, "page.html", "now - c.received > 75)", "now - c.received > 750)"),
    ("an off computer's work was done", VIEW, "page.html", 'begun.some(s => s.state !== "done")', "false"),
    ("other work before the run is counted", DAYS, "report.py", "            found = found[at_:]\n", "            pass\n"),
    ("a background run that ended comes again", DAYS, "report.py", 'for f in everything if f[1] == "END" and "stopped" not in f[2]}', 'for f in everything[len(found):] if f[1] == "END" and "stopped" not in f[2]}'),
    ("9 AM after 6 PM is this morning", DAYS, "report.py", 'before = max(before, coming(', 'max(before, coming('),
    ("9 AM in an afternoon's plan", DAYS, "report.py", "or x[\"from\"] < min(self.began - 3600, mtime(self.plan))", ""),
    ("what failed is hidden", DAYS, "report.py", 'r["failures"] = (r.get("failures") or []) + bad', "pass"),
    ("the check misses what failed", DAYS, "check.py", 'not in [f.get("name") for f in r.get("failures") or []]:', "in []:"),
    ("a running step begins again", DAYS, "report.py", '[x["start"] + (x.get("minutes") or 0) * 60 for x in run["steps"]', '[time.time() + (x.get("minutes") or 0) * 60 for x in run["steps"]'),
    ("the nightly run is to come while it runs", DAYS, "report.py", "if x not in over] if age", "] if age"),
    ("a killed script ended hours ago", DAYS, "report.py", 'self.seen.get(x["id"], 0))}', "0)}"),
    ("the check misses another run's next", DAYS, "check.py", 'if not x.get("by_hand") and not dropped(s, x) and not listed_as(s, up)]', "if False]"),
    ("the check misses a run that is over", DAYS, "check.py", 'if working and r.get("log") == x["id"]:', "if False:"),
    ("the check misses what still fits", DAYS, "check.py", 'if abs(ends - x["until"]) > 60 and', "if False and"),
    ("two lines with other times are one", DAYS, "report.py", "and key not in twice]", "and not re.search(' 6 am', key)]"),
    ("a run that waited a day is gone", DAYS, "report.py", "< 14 * 86400]", "< 86400]"),
    ("an id that steps.py refuses", DAYS, "steps.py", '[:40].strip("-")', '.strip("-")[:40]'),
    ("two by hand at once are one", DAYS, "steps.py", '(f"-{os.getpid()}" if more.get("by_hand") else "")', '""'),
    ("the next job has the last one's speed", DAYS, "server.py", 'pace["key"] != key or', 'pace["key"][1:] != key[1:] or'),
    ("hours without a report count", DAYS, "server.py", 'now - (old.get("received") or now) > 600 or', ""),
    ("it lost touch on another day", VIEW, "page.html", "at(last / 1000)}", "time(last / 1000)}"),
    ("made-up weeks: a running step begins again", WEEKS, "report.py", '[x["start"] + (x.get("minutes") or 0) * 60 for x in run["steps"]', '[time.time() + (x.get("minutes") or 0) * 60 for x in run["steps"]'),
    ("made-up weeks: what failed is hidden", WEEKS, "report.py", 'r["failures"] = (r.get("failures") or []) + bad', "pass"),
    ("made-up weeks: the wrong run is on the card", WEEKS, "report.py", '(bool(works(x)), not x.get("by_hand"), x["begun"])', '(not x.get("by_hand"), x["begun"])'),
    ("made-up weeks: a wait isn't in the end", WEEKS, "server.py", "max(high, begins) + long", "high + long"),
    ("made-up weeks: a change that waits is a false alarm", WEEKS, "check.py", 'x["changing"] = True', "pass"),
    ("a later step hides the one that failed", DAYS, "report.py", 'r["failures"] = (r.get("failures") or []) + broke', "pass"),
    ("a stopped try clears a failure", DAYS, "report.py", 'return not halted and', 'return'),
    ("a failure beside the card's run is hidden", DAYS, "report.py", "self.troubles(over + going, going, on_card)", "self.troubles(over, going, on_card)"),
    ("a quick run takes a waiting one away", DAYS, "steps.py", "            waiting = None\n", "            pass\n"),
    ("the check misses a hidden failure of an older script", DAYS, "check.py", '    for n, x in ends.items():', '    for n, x in ():'),
    ("a computer that is off hides what is planned", VIEW, "page.html", "if (planned.length) out.push", "if (false) out.push"),
    ("steps wait for another run's", DAYS, "report.py", "for apart, x in long if not apart] + ", "for apart, x in long] + "),
    ("the end of the speed checks' queue", MAIN, "report.py", 'last["state"] != "stopped" and not re.search(r"^=== end\\b", text, re.M)', 'last["state"] != "stopped"'),
    ("a log that is proven to go on", MAIN, "report.py", 'if r["state"] == "working" and not r.get("proven") and (r.get("job")', 'if r["state"] == "working" and (r.get("job")'),
    ("a planned step without a program is quiet at once", VIEW, "page.html", "now < s.start + s.about[1]", "false"),
    ("a dead old step hides a step by hand", DAYS, "report.py", "                unproven(r)\n                r.pop", "                r.pop"),
    ("a record's own programs prove an old step", DAYS, "report.py", "not self.owners & started and self.step_did(lines, began)", "self.step_did(lines, began)"),
    ("the check misses a hidden failure beside a record", DAYS, "check.py", "        out += lost_failures(r, steps_log(log), plan_lines(plan)[0])", "        pass"),
    ("any later run clears a failure", DAYS, "report.py", 'return not halted and {z["label"] for z in bad} <=', 'return not halted or {z["label"] for z in bad} <='),
    ("what was taken away is still to come", DAYS, "report.py", 'if at > ((run or {}).get("begun") or 0)}', "if False}"),
    ("work by hand empties “Up next”", DAYS, "report.py", 'if "after" not in r:\n', 'if "after" not in r and r["state"] != "working":\n'),
    ("a step by hand and its own build are two jobs", DAYS, "report.py", 'run.get("by_hand") and not own or', 'run.get("by_hand") or'),
    ("a build by hand gives a run's step its bar", DAYS, "report.py", "and step and whose else {", "and step else {"),
    ("another step's build gives this one its bar", DAYS, "report.py", 'and x["start"] <= inner["since"] + 60 for x in begun)', "and False for x in begun)"),
    ("other work gives an older step its bar", DAYS, "report.py", "if inner and not self.by_record and self.others_do(", "if False and self.others_do("),
    ("work beside the card isn't said", DAYS, "report.py", 'r["also"] = (r.get("also") or []) + more', "pass"),
    ("a killed step hides other work", DAYS, "report.py", "and self.others_do(r, now[\"start\"]):", "and False:"),
    ("any program proves a step", DAYS, "report.py", 'and self.programs.mine(began=now["start"], others=True) is not False', ""),
    ("two steps by hand, and the wrong card", DAYS, "report.py", "and run not in does:", "and False:"),
    ("a script in an open window loses its bar", DAYS, "report.py", "(None if any(INTERPRETERS.match(", "(False if any(INTERPRETERS.match("),
    ("what a step works under is forgotten", DAYS, "report.py", "found = self.homes.setdefault(began, set())", "found = set()"),
    ("a shell that somebody typed in isn't remembered", DAYS, "report.py", '.lstrip("-")', ""),
    ("a script that waits for the full build is one", DAYS, "report.py", 'return "-c" not in argv[1:3] and', "return"),
    ("a step by hand is two jobs when nobody knows", DAYS, "report.py", 'if own is None and run.get("by_hand"):', "if False:"),
    ("an alert has a step's name", DAYS, "alerts.py", 'str(text))[0])', 'str(text)) and str(text))'),
    ("a short mistake is over at once", DAYS, "alerts.py", "now - at < CALM", "now - at < 1"),
    ("alerts without an end", DAYS, "alerts.py", " or len(self.pushes) >= MOST", ""),
    ("the alerts use the clone's own index", DAYS, "alerts.py", 'own = {"GIT_INDEX_FILE": os.path.join(folder, "index")}', "own = {}"),
    ("a computer that's off gives alerts", DAYS, "alerts.py", 'not r.get("off")', "True"),
    ("a build in another folder has no bar", "test-status-page-system.py", "report.py", "live.elsewhere = tools.build_folders()", "pass"),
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


part = re.fullmatch(r"(\d+)/(\d+)", sys.argv[1] if len(sys.argv) > 1 else "")
chosen = FAULTS[int(part[1]) - 1::int(part[2])] if part else [f for f in FAULTS if len(sys.argv) < 2 or sys.argv[1] in f[0]]
with ThreadPoolExecutor(os.cpu_count() or 2) as pool:
    missed = [(what, why) for what, why in pool.map(try_one, chosen) if why]
for what, why in missed:
    print(f"MISSED {what}: {why}")
print(f"{len(chosen) - len(missed)} of {len(chosen)} faults found")
sys.exit(bool(missed))
