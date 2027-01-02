"""Compares the card that report.py made with what really runs: the scripts' raw logs, the plan as it was written, the records of steps.py
and the programs. It shares no code with what makes the card, so one mistake can't be in both. When they differ for a while, the card
says that it can't be trusted. It only reads."""
import json
import os
import re
import time
from datetime import datetime
from glob import glob

EVERY, LASTS = 60, 150   # seconds: how often to look, and for how long they have to differ. A log can be a moment ahead of the card


def text(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace").replace("\r\n", "\n")
    except OSError:
        return ""


def age(path):
    try:
        return time.time() - os.stat(path).st_mtime
    except OSError:
        return float("inf")


def moment(stamp):
    """0 for one that a damaged line has."""
    try:
        return datetime.fromisoformat(stamp).timestamp()
    except (ValueError, OverflowError, OSError):
        return 0


def unfinished(label):
    return not isinstance(label, str) or len(re.findall(r"\w", label)) < 2 or re.search(r"[:,(~-]\s*$|~ ?min\b|\bNone\b|\bundefined\b|\$\{?\w|%s", label)


def shape(r, written=False):
    """What is wrong with the card on its own. written: its steps are of a plan that can have a line more than once."""
    out, now = [], time.time()
    steps, working = r.get("steps") or [], r.get("state") == "working"
    if r.get("state") not in ("working", "idle", "failed", "unknown"):
        out.append(("state", "It has no state"))
    for x in [{"label": r.get("headline")}, *steps, *(r.get("after") or []), *(r.get("later") or [])]:
        if unfinished(x.get("label")):
            out.append(("label", f"One of its texts is unfinished: “{x.get('label') or ''}”"))
    if re.search(r"~ ?min\b|:\s*\.(\s|$)|:  ", r.get("note") or ""):
        out.append(("label", f"Its note is unfinished: “{r['note']}”"))
    for where, labels in (("a step that waits", [x.get("label") for x in steps if x.get("state") == "todo"] if not written else []), ("a line of what comes next", [x.get("label") for x in r.get("after") or []])):
        if twice := next((x for x in labels if labels.count(x) > 1), None):
            out.append(("twice", f"It has {where} twice: {twice}"))
    bar = r.get("progress") or {}
    if working and bar.get("unit") == "steps" and steps:
        done = sum(x.get("state") not in ("todo", "now") for x in steps)
        if (bar.get("done"), bar.get("total")) != (done, len(steps)):
            out.append(("count", f"It counts {bar.get('done')} of {bar.get('total')} steps, and its list has {done} of {len(steps)}"))
    for b in (bar, r.get("part") or {}):
        if "total" in b and not 0 <= (b.get("done") or 0) <= (b["total"] or 0):
            out.append(("count", f"It counts {b.get('done')} of {b['total']}"))
    for x in steps:
        start, end = x.get("start"), x.get("end")
        if x.get("state") == "now" and not start and x.get("name") and bar.get("unit") == "steps" or start and start > now + 90 or end and (end > now + 90 or start and end < start - 1):
            out.append(("times", f"The times of a step can't be right: {x.get('label')}"))
    if working and (r.get("since") or 0) > now + 90 or any((e or 0) > now + 60 * 86400 for e in (r.get("eta"), (r.get("part") or {}).get("eta"))):
        out.append(("times", "Its times can't be right"))
    return out


def steps_log(path):
    """Every line of a steps log that says something, in order: (name, START or END, rest, time)."""
    out = []
    for line in text(path).splitlines():
        m = re.fullmatch(r"STEP (.+?) (START|END)(.*) (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)Z", line)
        if m and (at := moment(m[4] + "+00:00")):
            out.append((m[1], m[2], m[3], at))
    return out


def plan_lines(path):
    """The plan as it was written: [(name, label, the title of its run)] and what comes after everything."""
    plan, after, title, section = [], [], None, 0
    for line in text(path).splitlines():
        if m := re.match(r"#\s*new run\b\s*:?\s*(.*)", line, re.I):
            title, section = m[1].strip(), section + 1
        elif m := re.match(r"#\s*after\s*:\s*(\S.*)", line, re.I):
            after.append(m[1].strip())
        elif "=" in line and not line.startswith("#"):
            name, label = (x.strip() for x in line.split("=", 1))
            label = re.sub(r"\s*~\s*\d[\d.]* ?(h\w*|min\w*)?( ?\d+ ?min\w*)?$", "", label)
            plan.append((name, re.sub(r",? from \d{1,2}(:\d\d)? ?[AP]M$", "", label, flags=re.I).replace(" > ", ": "), title, section))
    return plan, after


def written_steps(r, log, plan_file, booted, programs, full):
    """Work that scripts note in steps.log and steps-plan.txt."""
    out, now, lines = [], time.time(), steps_log(log)
    (plan, after), steps = plan_lines(plan_file), r.get("steps") or []
    next_up = [x.get("label") for x in r.get("after") or []]
    next_up += [re.sub(r" at \d.*| \(only here.*", "", str(x)) for x in next_up]   # a record can say more about it than the plan
    working = r.get("state") == "working"
    chain = bool(steps) and all(x.get("name") for x in steps)   # the card is of steps.log
    beside = working and not chain   # a full build, or work that was started by hand: the plan says what comes after it
    if working and chain or age(plan_file) < 86400:
        for x in after:
            if x not in next_up and not ((not working or beside) and over_by_now(x, os.stat(plan_file).st_mtime, now)):
                out.append(("after", f"“Up next” doesn't have what the plan says: {x}"))
    if not lines:
        return out
    last = {}   # the last line of each name
    for x in lines:
        last[x[0]] = x
    shown = {x.get("name") for x in steps if x.get("state") == "now"}
    for x in steps if chain and working else ():
        line = last.get(x["name"])
        if x["state"] == "now" and (not line or line[1] == "END"):
            out.append(("ended", f"It shows a step that has ended: {x['label']}"))
        if x["state"] == "todo" and sum(y["label"] == x["label"] and y["state"] == "todo" for y in steps) > max(1, sum(y[1] == x["label"] for y in plan)):
            out.append(("twice", f"It has a step twice: {x['label']}"))
        if x["state"] == "todo" and sum(y[0] == x["name"] for y in plan) < 2 and line and line[1] == "END" and re.search(r"rc=0$", line[2]) and line[3] > ((r.get("ran") or [now])[0] or now):
            out.append(("done", f"It shows a step as waiting that has run: {x['label']}"))
    if chain and working:
        out += states(r, lines, {x[0]: x[3] for x in plan})
    if r.get("state") == "idle" and abs((r.get("ended") or 0) - lines[-1][3]) < 5 and lines[-1][1] == "END":
        if "ran to its end" in (r.get("note") or "") and not re.search(r"rc=0$", lines[-1][2]):
            out.append(("result", "It says that the last job ran to its end, and the log has an error"))
    out += lost_failures(r, lines, plan)
    name, kind, _, begun = next(x for x in reversed(lines) if x[1] == "START")
    places = [i for i, x in enumerate(plan) if x[0] == name]
    if (not working or beside) and places and age(plan_file) < 86400:   # nothing that the plan still has may be lost
        for n, label, title, section in plan[places[-1] + 1:]:
            if n not in last and (title if section > plan[places[-1]][3] and title else label) not in next_up and label not in next_up + list(r.get("also") or []):
                out.append(("after", f"“Up next” doesn't have what the plan says: {title or label}"))
    if last[name][1] == "END" or begun < booted or now - begun > 86400 or full and full > begun:
        return out
    # A step runs, by the log's last start.
    busy = any(not p[0].startswith("other: ") and p[1] >= begun - 5 for p in (programs or {}).values())
    if not working:
        if busy or now - begun < 3000 and not re.match(r"(nothing|none|idle)\b", (r.get("hand") or {}).get("now") or "", re.I):
            out.append(("idle", f"It says that nothing runs, and the log has a step that goes on: {name}"))
        return out
    if not chain:   # a whole full build, and the step is beside it
        label = next((x[1] for x in reversed(plan) if x[0] == name), name)
        if full and any(not p[0].startswith("other: ") and abs(p[1] - begun) < 60 for p in (programs or {}).values()) and label not in (r.get("also") or []):
            out.append(("step", f"It doesn't show a step that runs beside it: {label}"))
        return out
    if name not in shown:
        out.append(("step", f"It doesn't show the step that runs: {name}"))
    elif (r.get("since") or 0) and abs(next(x for x in steps if x["name"] == name and x["state"] == "now")["start"] - begun) > 90:
        out.append(("since", f"It has the wrong start for {name}"))
    if name in shown and (abs((r.get("since") or begun) - begun) > 90 and sum(x.get("state") == "now" for x in steps) == 1):
        out.append(("since", f"It says the wrong start for {name}"))
    now_on = [x["label"] for x in steps if x.get("state") == "now"]
    if now_on and r.get("headline") not in now_on:
        out.append(("step", f"Its headline isn't the step that runs: {r.get('headline')}"))
    if name in shown and places and not any(x.get("label") == y[1] for x in steps if x["name"] == name for y in plan if y[0] == name):
        out.append(("step", f"It has another text for {name}"))
    if not places:
        out.append(("plan", f"The step that runs isn't in the plan: {name}"))
        return out
    here = plan[places[-1]]
    later, listed = [x.get("label") for x in r.get("later") or []], {x.get("name") for x in steps}
    for i, (n, label, title, section) in enumerate(plan):
        if section < here[3] and n not in last:
            mine = [x[0] for x in plan if x[3] == section]
            if any(x in last for x in mine) and not any(x in last for x in mine[mine.index(n):]) and not {title, label} & set(next_up):
                out.append(("after", f"“Up next” doesn't have what the plan says: {title or label}"))   # another run interrupted that one
        if section < here[3] and title and not any(x[0] in last for x in plan if x[3] == section):
            if title not in next_up:   # a run above the present one, and nothing of it has run
                out.append(("after", f"“Up next” doesn't have what the plan says: {title}"))
            continue
        if i <= places[-1] and section <= here[3]:
            continue
        if n in shown or n in last and last[n][3] > begun or n in last and last[n][1] == "END" and "stopped" not in last[n][2]:
            continue   # it has run
        elif section == here[3]:
            if n not in listed and label not in later:
                out.append(("missing", f"It doesn't show a step of the plan: {label}"))
        elif (title or label) not in next_up and not (label in next_up and any(x[3] == section and x[0] in shown for x in plan)):
            out.append(("after", f"“Up next” doesn't have what the plan says: {title or label}"))
    return out


def lost_failures(r, lines, plan):
    """What failed in a script's log in the last day, and that the card doesn't say anywhere."""
    out, now = [], time.time()
    called = lambda n: next((y[1] for y in reversed(plan) if y[0] == n), n)
    said = [f.get("name") for f in r.get("failures") or []] + [x.get("label") for x in r.get("steps") or [] if x.get("state") == "failed"]
    ends = {x[0]: x for x in lines if x[1] == "END" and "stopped" not in x[2]}   # each one's last
    for n, x in ends.items():
        if re.search(r"rc=0$", x[2]) or not now - 85000 < x[3] < now - 60 or called(n) in said or called(n) in (r.get("note") or ""):
            continue
        if not any(y[3] > x[3] and (called(m) == called(n) or re.fullmatch(re.escape(n) + r"-\d+", m)) for m, y in ends.items()):
            out.append(("failures", f"It doesn't say what went wrong: {called(n)}"))
    return out


def states(r, lines, sections):
    """How each step on the card ended, against the log."""
    out, tries = [], {}   # name: [start, end, how] of each time that it ran
    for name, kind, rest, at in lines:
        if kind == "START":
            tries.setdefault(name, []).append([at, None, None])
        elif tries.get(name) and not tries[name][-1][1]:
            tries[name][-1][1:] = at, "stopped" if "stopped" in rest else "done" if re.search(r"rc=0$", rest) else "failed"
    since = (r.get("ran") or [0])[0] or 0
    steps = r.get("steps") or []
    for x in steps:
        if x.get("state") not in ("done", "failed", "stopped"):
            continue
        ran = next((y for y in tries.get(x["name"], []) if abs(y[0] - (x.get("start") or 0)) < 5), None)
        if not ran:
            out.append(("state", f"The log doesn't have a step that it shows as over: {x['label']}"))
        elif ran[1] and (x["state"] != ran[2] or abs((x.get("end") or 0) - ran[1]) > 5) and not (x["state"] == "stopped" and x.get("end", 0) < ran[1]):
            out.append(("state", f"It shows a wrong end for {x['label']}"))
    here = {sections.get(max((x for x in steps if x.get("state") == "now"), key=lambda x: x.get("start") or 0, default={}).get("name") or next(x[0] for x in reversed(lines) if x[1] == "START"))}   # the others are of a run that takes turns with this one
    for name, all_ in tries.items():
        if sections.get(name) not in here:
            continue
        good = [y for y in all_ if y[2] == "done" and y[0] >= since - 1]
        if since and good and not any(x["name"] == name for x in steps):
            out.append(("lost", f"It doesn't show a step that ran: {name}"))
    return out


def over_by_now(line, since, now):
    """A line such as "Nightly run at 6:00 PM", when that time has come since it was written."""
    m = re.search(r" at (\d{1,2})(?::(\d\d))? ?([ap])m\b", line, re.I)
    if not m:
        return False
    begun = datetime.fromtimestamp(since)
    minutes = (int(m[1]) % 12 + 12 * (m[3].lower() == "p")) * 60 + int(m[2] or 0) - begun.hour * 60 - begun.minute
    return now > since + (minutes % 1440) * 60 - 60


def listed_as(say, up):
    """Is it under "Up next"? One line can say more than the other: the time, or why it can't move."""
    plain = lambda s: re.sub(r" (at \d{1,2}(:\d\d)? ?[ap]m|\(only here).*", "", s.lower())
    time_in = lambda s: re.findall(r" at (\d{1,2})(:\d\d)? ?([ap]m)", s.lower())
    return any(y.lower() == say.lower() or plain(y) == plain(say) and (not time_in(y) or not time_in(say) or time_in(y) == time_in(say)) or y.lower().endswith(": " + say.lower()) for y in up)


def all_records(r, runs, alive, now):
    """What only shows when all the records are seen together."""
    out, up = [], [str(y.get("label")) for y in r.get("after") or []]
    said, working = r.get("note") or "", r.get("state") == "working"
    live = [x for x in runs if x["begun"] and not x["ended"] and alive(x["owner"])]
    over = [x for x in runs if x["begun"] and x not in live]
    waits = [x for x in runs if not x["begun"] and not x["ended"] and now - x["made"] < 13 * 86400]
    for x in over:
        since = x["ended"] or max([x["begun"]] + [s.get("end") or s.get("start") or 0 for s in x["steps"]])
        if working and r.get("log") == x["id"]:
            out.append(("over", f"It shows a run that is over: {x['name']}"))
        begun = [s for s in x["steps"] if s.get("start")]
        badly = not x["ended"] or x.get("result") == "it was stopped" or any(s["state"] == "failed" for s in begun)
        failed = {s["label"] for s in begun if s["state"] == "failed"}
        whole = lambda y: y.get("result") != "it was stopped" and not (y["ended"] and [s["state"] for s in y["steps"] if s.get("start")][-1:] == ["stopped"])
        newest = not any(y["name"] == x["name"] and y["begun"] > x["begun"] and whole(y) and failed <= {s["label"] for s in y["steps"] if s["state"] != "left out"} for y in runs if y["begun"])
        # Two runs of one name can go on at once: the card is of the one that ended last.
        on_card = not working and said.startswith(f"Last job: {x['name']}.") and not any(y["name"] == x["name"] and y["ended"] and y["ended"] > since for y in over)
        if on_card and badly and said.startswith(f"Last job: {x['name']}. It ran to its end."):
            out.append(("result", "It says that the last job ran to its end, and its record says something else"))
        if on_card and x["ended"] and abs(x["ended"] - (r.get("ended") or 0)) > 5:
            out.append(("times", f"It has the wrong end for {x['name']}"))
        if newest and not on_card and now - since < 85000 and (not x["ended"] or any(s["state"] == "failed" for s in begun)) and x["name"] not in [f.get("name") for f in r.get("failures") or []]:
            out.append(("failures", f"It doesn't say what went wrong: {x['name']}"))
    dropped = lambda name, run: any(x.get("result") == "it was taken away" and x["name"].lower() == name.lower() and (x["ended"] or 0) > run["begun"] for x in runs)
    for x in runs:
        if x.get("result") == "it was taken away" and x["name"] in up and not any(listed_as(x["name"], [y["name"]] + y["then"]) for y in waits) and not any(listed_as(x["name"], y["then"]) and not dropped(x["name"], y) for y in live + over):
            out.append(("after", f"“Up next” has a run that was taken away: {x['name']}"))
    for x in live:
        if r.get("log") != x["id"] and not x.get("changing"):
            out += [("after", f"“Up next” doesn't have what the plan says: {s}") for s in x["then"] if not x.get("by_hand") and not dropped(s, x) and not listed_as(s, up)]
    last = max((x for x in over if x["ended"] and not x.get("by_hand") and x.get("result") != "it was taken away"), key=lambda x: x["ended"], default=None)
    if not live and last and now - last["ended"] < 85000:
        out += [("after", f"“Up next” doesn't have what the last run said: {s}") for s in last["then"] if not dropped(s, last) and not listed_as(s, up) and not over_by_now(s, last["ended"], now)
                and all(x["ended"] for x in over)]   # one that was cut off later has its own
    return out


def same_steps(r, x, now, changed):
    """The card's list against the record that it's of. What changed in the last minute doesn't count."""
    out, listed = [], r.get("steps") or []
    waiting = [s for s in x["steps"] if s["state"] == "todo"] if not changed else []   # its plan is about to be another one
    for s in waiting:
        if any(y.get("label") == s["label"] and y.get("state") != "todo" for y in listed) and sum(y["label"] == s["label"] for y in x["steps"]) == 1:
            out.append(("state", f"It shows a step as begun that waits: {s['label']}"))
    order = [y.get("label") for y in listed if y.get("state") == "todo"]
    if sorted(order) == sorted(s["label"] for s in waiting) and order != [s["label"] for s in waiting]:
        out.append(("state", "The steps that wait are in another order"))
    # What still fits before the end that was set, going by the plan's minutes.
    at = max([now] + [s["start"] + s["minutes"] * 60 for s in x["steps"] if s["state"] == "now"])
    for s in waiting if x.get("until") else []:
        ends = max(at, s.get("from") or 0) + s["minutes"] * 60
        late = s["label"] in [y.get("label") for y in r.get("later") or []]
        if abs(ends - x["until"]) > 60 and late != (ends > x["until"]):
            out.append(("fits", f"It's wrong about whether there is time for {s['label']}"))
        at = ends if ends <= x["until"] else at
    shown = {(s.get("label"), round(s.get("start") or 0)) if s.get("start") else (s.get("label"), 0): s for s in listed if s.get("state") != "todo"}
    for s in x["steps"]:
        at = s.get("end") or s.get("start") or 0
        if s["state"] in ("todo", "left out") or now - at < 60:
            continue
        y = shown.pop((s["label"], round(s["start"])), None) or next((shown.pop(k) for k in list(shown) if k[0] == s["label"]), None)
        if not y:
            out.append(("lost", f"It doesn't show a step that ran: {s['label']}"))
        elif y.get("state") != s["state"] or abs((y.get("start") or 0) - s["start"]) > 5 or abs((y.get("end") or 0) - (s.get("end") or 0)) > 5:
            out.append(("state", f"It shows something else than the record for {s['label']}"))
    known = {s["label"] for s in x["steps"]}
    out += [("state", f"The record doesn't have a step that it shows: {s}") for (s, _), y in shown.items() if s not in known]
    now_on = [s for s in x["steps"] if s["state"] == "now" and now - s["start"] > 60]
    if len(now_on) == 1 and (r.get("headline") != now_on[0]["label"] or abs((r.get("since") or 0) - now_on[0]["start"]) > 5):
        out.append(("step", f"Its headline isn't the step that runs: {r.get('headline')}"))
    return out


def recorded(r, folder, alive):
    """Work whose record steps.py writes."""
    out, now, runs = [], time.time(), []
    up = [str(y.get("label")) for y in r.get("after") or []]
    for path in sorted(glob(os.path.join(folder, "*.json"))):
        try:
            x = json.loads(text(path))
            if x["ended"] and now - x["ended"] > 2 * 86400:
                continue
            x = {"owner": None, **x}   # one that waits has none
            runs.append(x)
            if not x["ended"] and not x["begun"] and now - x["made"] < 13 * 86400 and not any(y == x["name"] or y.startswith(x["name"] + " (only here") for y in up):
                out.append(("after", f"“Up next” doesn't have a run that waits: {x['name']}"))
            if x["ended"] and r.get("state") == "idle" and abs(x["ended"] - (r.get("ended") or 0)) < 1 and f"Last job: {x['name']}. It ran to its end." in (r.get("note") or "") and any(s["state"] == "failed" for s in x["steps"]):
                out.append(("result", "It says that the last job ran to its end, and its record has an error"))
            if x["ended"] or not x["begun"] or not alive(x["owner"]):
                continue
            if r.get("log") == x["id"] and r.get("state") == "working":
                out += same_steps(r, x, now, os.path.exists(path[:-5] + ".change"))
            running = [s["label"] for s in x["steps"] if s["state"] == "now" and now - s["start"] > 60]
            waiting = [s["label"] for s in x["steps"] if s["state"] == "todo"]
        except (ValueError, KeyError, TypeError):
            continue   # the card says itself when it can't read one
        seen = [s.get("label") for s in r.get("steps") or [] if s.get("state") == "now"] + list(r.get("also") or [])
        if r.get("state") != "working":
            out.append(("idle", f"It says that nothing runs, and a program does its work: {x['name']}"))
        out += [("step", f"It doesn't show the step that runs: {s}") for s in running if r.get("state") == "working" and s not in seen]
        if os.path.exists(path[:-5] + ".change"):
            x["changing"] = True   # its plan is about to be another one
        elif r.get("log") != x["id"] and r.get("state") == "working":
            out += [("missing", f"It doesn't show a step of a run that goes on: {s}") for s in waiting if not x.get("until") and s.lower() not in [y.lower() for y in up] and not any(y.lower().endswith(": " + s.lower()) for y in up)]
        if r.get("log") == x["id"] and not os.path.exists(path[:-5] + ".change"):
            listed = [s.get("label") for s in (r.get("steps") or []) + (r.get("later") or [])]
            out += [("missing", f"It doesn't show a step of the plan: {s}") for s in waiting if s not in listed]
            out += [("after", f"“Up next” doesn't have what the plan says: {s}") for s in x["then"] if not listed_as(s, up)]
    try:
        return out + all_records(r, runs, alive, now)
    except (ValueError, KeyError, TypeError):
        return out


def last_done(log):
    return re.findall(r"^=== (\w+)", log, re.M)[-1:] == ["done"]


def full_build(r, path, programs):
    """A full build's own log against the card. Returns (problems, when it began if it still goes on)."""
    log = text(path)
    at = log.rfind("=== full build ")
    if at < 0:
        return [], None
    log = log[at:log.rfind("\n") + 1]
    begun = moment(log[15:34])
    now = time.time()
    if last_done(log) and r.get("state") == "failed" and r.get("log") == os.path.basename(path):
        return [("state", "It says that the full build failed, and its log says that it's done")], None
    marks = re.findall(r"^=== (build \w+|fast pass|published|done|paused|nothing)\b", log, re.M)
    last, out = marks[-1] if marks else "", []
    runs = any(re.match(r"run-full", p[0]) for p in (programs or {}).values())
    grows = age(path) < 240 and last not in ("done", "paused", "nothing") and "nothing was started" not in log
    resumed = "=== going on with the run" in log   # then the tested ones before it are in an earlier log
    if (runs and last not in ("done", "paused", "nothing") and "nothing was started" not in log or grows) and r.get("state") not in ("working", "failed"):
        out.append(("idle", "It says that nothing runs, and a full build goes on"))
    if r.get("state") == "working" and r.get("log") == os.path.basename(path):
        bar, tested = r.get("progress") or {}, len(set(re.findall(r"^=== published \[\S+\] (\S+)", log, re.M)))
        if bar.get("unit") == "patches tested" and bar["done"] < tested:
            out.append(("count", f"It counts {bar['done']} tested patches, and the log has {tested}"))
        total = re.search(r"^=== stack (\d+) patches", log, re.M)
        if bar.get("unit") == "patches tested" and total and not resumed and bar.get("total") != int(total[1]):
            out.append(("count", f"It has {bar.get('total')} patches, and the log {total[1]}"))
        if bar.get("unit") == "patches tested" and not resumed and bar["done"] > tested + 12:   # the batch that runs can have some that aren't published yet
            out.append(("count", f"It counts {bar['done']} tested patches, and the log has {tested}"))
        wide = re.findall(r"^=== build (\w+)", log, re.M)
        if wide and (m := re.match(r"Building (Default|Asan)\b", r["headline"])) and m[1].lower() != wide[-1].lower():
            out.append(("step", f"It says “{r['headline']}”, and the log builds {wide[-1]}"))
        if programs is not None and not runs and age(path) > 900 and now - (r.get("active") or 0) < 300:
            out.append(("over", "It shows a full build that goes on, and its script doesn't run"))
        last = next((x for x in reversed(marks) if x.startswith(("build", "fast"))), "")
        if last == "fast pass" and not r["headline"].startswith(("Testing", "Between")) or last.startswith("build") and not r["headline"].startswith(("Building", "Between", "Preparing")):
            out.append(("step", f"It says “{r['headline']}”, and the log's last line is about something else"))
    return out, begun if runs or (marks or [""])[-1] not in ("done", "paused", "nothing") and age(path) < 7200 else None


def programs_say(r, programs, cores, watched):
    """The programs that run, and the files that grow."""
    out, now = [], time.time()
    ours = [(name, start) for name, start, _ in (programs or {}).values() if not name.startswith("other: ")]
    if r.get("state") == "working" and now - (r.get("active") or now) > 1200 and ours and cores >= 0.05 and not all(re.search(r"content_shell|headless_shell|unittests", x[0]) and now - x[1] > 180 for x in ours):   # an old test browser hangs
        out.append(("quiet", f"It looks as if nothing goes on, and {ours[0][0].split('/')[-1]} is at work"))
    step = next((x for x in r.get("steps") or [] if x.get("state") == "now" and x.get("start") and x.get("name")), None)
    if r.get("state") == "working" and r.get("log") == "steps.log" and step and programs == {} and now - (r.get("active") or 0) < 300 and cores < 0.05:
        planned, waits = (step.get("about") or [0, 0])[1], re.search(r"\b(waits?|waiting|paused?|break)\b", step["label"], re.I)
        if now - step["start"] > max(1800, 2 * planned) and not (waits and not planned) and not any(age(f) < 600 for f in watched):
            out.append(("over", f"It shows a step that goes on, and no program does it: {step['label']}"))
    if r.get("state") in ("idle", "unknown") and not r.get("busy") and not r.get("unlogged") and cores >= 0.5 and any(now - start > 600 for _, start in ours):
        out.append(("idle", "It says that nothing runs, and build or test programs are at work"))
    todo = [x for x in r.get("steps") or [] if x.get("state") == "todo" and x.get("name")]
    for path in watched:
        stem = os.path.basename(path).split(".")[0]
        if any(x.get("state") == "now" and str(x.get("name")).endswith(stem) for x in r.get("steps") or []):
            continue   # it's that one's
        if len(stem) > 3 and age(path) < 180:
            out += [("done", f"It shows a step as waiting, and its file grows: {x['label']}") for x in todo if x["name"].endswith(stem)]
    return out


def differences(r, work, programs, cores=0, booted=0, log=None, plan=None, watch=(), alive=lambda owner: False):
    """All that's wrong with a card, as (kind, sentence)."""
    at = lambda *names: os.path.join(os.path.expanduser(work), *names)
    out = shape(r, r.get("log") == "steps.log")
    if r.get("state") == "unknown":
        return out   # it says itself that it couldn't read the logs
    logs = [f for f in glob(at("full*.log")) if text(f)[:4000].find("=== full build ") >= 0]
    found, full = full_build(r, max(logs, key=lambda f: -age(f)), programs) if logs else ([], None)
    records = recorded(r, at("steps"), alive)
    out += found + records
    log, plan = log or at("steps.log"), plan or at("steps-plan.txt")
    if not re.fullmatch(r"\d{8}-\d{6}-.*", r.get("log") or ""):
        out += written_steps(r, log, plan, booted, programs, full)
    else:
        out += lost_failures(r, steps_log(log), plan_lines(plan)[0])
    if not re.fullmatch(r"\d{8}-\d{6}-.*", r.get("log") or ""):
        pass
    elif (lines := steps_log(log)) and lines[-1][1] == "START" and not full and any(not p[0].startswith("other: ") and abs(p[1] - lines[-1][3]) < 15 for p in (programs or {}).values()):
        # The card is of a record, and an older script's step goes on beside it.
        label = next((x[1] for x in reversed(plan_lines(plan)[0]) if x[0] == lines[-1][0]), lines[-1][0])
        if label not in [x.get("label") for x in r.get("steps") or []] + list(r.get("also") or []):
            out.append(("step", f"It doesn't show a step that runs beside it: {label}"))
    out += programs_say(r, programs, cores, [f for g in watch for f in glob(os.path.expanduser(g))])
    return list(dict.fromkeys(out))


class Watcher:
    def __init__(self, cfg):
        self.cfg, self.at, self.since, self.said, self.plan = cfg, 0, {}, [], []

    def look(self, r, tools, booted=0, alive=None):
        now = time.time()
        if now - self.at >= EVERY or now < self.at:
            self.at, steps = now, self.cfg.get("steps") or {}
            path = lambda key: os.path.expanduser(steps[key]) if steps.get(key) else None
            found = differences(r, self.cfg["work"], tools.now, tools.cores, booted, path("log"), path("plan"), [*steps.get("watch", []), *steps.get("runs", [])],
                                alive or (lambda owner: False)) if self.cfg.get("work") else shape(r)
            # The same kind of difference, not the same words: a count or a name in it can change meanwhile.
            self.since = {kind: self.since.get(kind, now) for kind, _ in found}
            self.said = [(kind, say) for kind, say in found if now - self.since[kind] >= LASTS]
            # A step that the plan doesn't have is shown right, only without its text. Who wrote the plan should know, and the card is fine.
            self.plan, self.said = [say for kind, say in self.said if kind == "plan"], [x for x in self.said if x[0] != "plan"]
        r["checked"] = self.at
        if self.plan:
            r["plan_notes"] = self.plan
        if self.said:
            r["doubt"], r["doubt_kinds"] = [say for _, say in self.said], sorted({kind for kind, _ in self.said})
