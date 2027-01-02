#!/usr/bin/env python3
"""Makes up weeks of work with steps.py's records, and compares the private status page's card with what is true at thousands of moments:

  python3 tools/test-status-page-weeks.py [first week] [number of weeks] [moments in each]

One to three runs go on at a time: by steps.py, by a script or by hand, with waits for a time, set ends, failures, stops, kills, changes of
the plan, and runs that wait or are taken away. The truth comes only from the made-up week, never from report.py's rules, and the card's own
check has to agree with every right card. An independent reviewer wrote the first version. Linux only.
"""
import json
import os
import random
import re
import sys
import tempfile
import time
import types
from collections import Counter
from datetime import datetime

os.environ["TZ"] = "America/Los_Angeles"
time.tzset()
sys.dont_write_bytecode = True
HERE = os.environ.get("STATUS_PAGE_DIR") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dashboard")
sys.path.insert(0, HERE)
import report as R
import steps as S
import check as C

MIN, HOUR, DAY = 60, 3600, 86400
clock = types.SimpleNamespace(now=0)
fake = types.SimpleNamespace(time=lambda: clock.now, sleep=lambda s: None)
R.time = C.time = fake
R.started_up = lambda: 0
server = {"time": fake}
with open(os.path.join(HERE, "server.py"), encoding="utf-8") as f:
    exec("def estimate" + f.read().split("def estimate")[1].split("class Handler")[0], server)
BEGIN = datetime(2027, 1, 4).timestamp()
LIVE, DEAD = S.me(), {"pid": 999999, "mark": "x"}


# ---- a made-up week

def make(rng, i, begins, kind):
    """A run as somebody plans it: each step's planned and real length, and what will happen to it."""
    steps = []
    for j in range(1 if kind == "hand" else rng.randint(1, 6)):
        planned = rng.choice([5, 10, 20, 45, 90, 150, 240])
        steps.append({"name": f"r{i}s{j}", "label": f"Hand job {i}" if kind == "hand" else f"Work {i} part {j}", "minutes": planned, "takes": planned * rng.choice([.3, .7, .95, 1, 1.05, 1.3]),
                      "rc": rng.choice([0] * 7 + [2]), "from": begins + rng.choice([1, 3, 6, 10]) * HOUR + j * HOUR if kind != "hand" and rng.random() < .2 else None, "go on": rng.random() < .5})
    run = {"i": i, "name": steps[0]["label"] if kind == "hand" else f"Run {i} {kind}", "kind": kind, "begins": begins, "steps": steps, "until": None, "stop": None, "kill": None, "change": None, "made": begins, "drop": None,
           "then": [] if kind == "hand" else rng.choice([[], ["Nightly run at 6:00 PM"], [f"Later thing {i}"], ["Common work", f"Later thing {i}"]])}
    if kind == "steps":
        if rng.random() < .35:
            run["until"] = begins + rng.uniform(.6, 1.3) * sum(s["minutes"] for s in steps) * MIN + rng.choice([0, 0, 4 * HOUR])
        if rng.random() < .35:
            new = [{"name": f"r{i}c{j}", "label": f"Work {i} new {j}", "minutes": rng.choice([10, 45, 90]), "takes": rng.choice([10, 45, 70]), "rc": 0, "from": None, "go on": False} for j in range(rng.randint(1, 3))]
            run["change"] = (begins + rng.uniform(0, 6) * HOUR, new, [f"Changed thing {i}"])
        if rng.random() < .25:
            run["made"] = begins - rng.uniform(.5, 20) * HOUR
    what = rng.random()
    if what < .24:
        run["stop" if what < .12 else "kill"] = begins + rng.uniform(0, 8) * HOUR
    return run


def play(run, t):
    """What the run has done by then."""
    out = {"run": run, "state": "going", "done": [], "todo": [dict(s) for s in run["steps"]], "then": run["then"], "now": None, "end": None, "why": None, "pending": None}
    if t < run["begins"]:
        out["state"] = "waits" if t >= run["made"] else "none"
        return out
    change, at = run["change"], run["begins"]
    ending = min(((run[k], k) for k in ("stop", "kill") if run[k]), default=(float("inf"), ""))

    def take_change():
        nonlocal change
        out["todo"], out["then"], change = [dict(s) for s in change[1]], change[2], None

    def interrupted(until):
        if ending[0] <= min(until, t):
            out.update(state="over", why=ending[1], end=ending[0])
            if x := out["now"]:
                x.update(state="stopped" if ending[1] == "stop" else "now", end=ending[0] if ending[1] == "stop" else None)
                out["done"].append(x)
                out["now"] = None
        elif until <= t:
            return False
        if change and change[0] <= (out["end"] or t):
            if out["why"] == "stop":
                take_change()
            else:
                out["pending"] = change   # the program takes it over only before its next step
        return True

    while True:
        if change and change[0] <= at:
            take_change()
        if not out["todo"]:
            out.update(state="over", why="end", end=at)
            return out
        x = out["todo"][0]
        begins = max(at, x["from"] or 0)
        if run["until"] and begins + x["minutes"] * MIN > run["until"]:
            x["state"] = "left out"
            out["done"].append(out["todo"].pop(0))
            continue
        if begins > at:
            until = min([begins] + ([change[0]] if change else []))
            if interrupted(until):
                return out
            at = until
            continue
        out["now"] = out["todo"].pop(0)
        x.update(start=at, state="now")
        if interrupted(at + x["takes"] * MIN):
            return out
        at += x["takes"] * MIN
        x.update(end=at, state="failed" if x["rc"] else "done")
        out["done"].append(x)
        out["now"] = None
        if x["rc"] and not x["go on"]:
            if change and change[0] <= at:
                take_change()
            out.update(state="over", why="fail", end=at)
            return out


def plan_of(o):
    """(steps, then) as they are now, with a change that the program hasn't taken over yet."""
    return (o["pending"][1], o["pending"][2]) if o["pending"] else (o["todo"], o["then"])


def name_of(run):
    return datetime.fromtimestamp(run["made"]).strftime("%Y%m%d-%H%M%S-") + re.sub("[^a-z0-9]+", "-", run["name"].lower()) + f"-{run['i']}"


def write(folder, o, t):
    """The files that steps.py would have left."""
    run, ended = o["run"], o["end"] if o["why"] in ("end", "fail", "stop") else None
    result = {"fail": "the script ended before it" if run["kind"] == "script" else "a step before it failed", "stop": "it was stopped"}.get(o["why"], "") if o["todo"] or o["why"] == "stop" else ""
    step = lambda s, state: {**{k: s[k] for k in ("name", "label", "minutes", "from")}, "state": state, **({"start": s["start"], "end": s.get("end")} if s.get("start") else {})}
    r = {"format": 1, "id": name_of(run), "name": run["name"], "only_here": None, "until": run["until"], "then": o["then"], "made": run["made"], "begun": None if o["state"] == "waits" else run["begins"], "ended": ended, "result": result,
         "owner": LIVE if o["state"] == "going" else DEAD, **({"by_hand": True} if run["kind"] == "hand" else {}),
         "steps": [step(s, s["state"]) for s in o["done"]] + ([step(o["now"], "now")] if o["now"] else []) + [step(s, "left out" if ended else "todo") for s in o["todo"]]}
    path = os.path.join(folder, "steps", r["id"] + ".json")
    with open(path, "w") as f:
        json.dump(r, f)
    os.utime(path, (o["end"] or t,) * 2)
    if o["pending"]:
        with open(path[:-5] + ".change", "w") as f:
            json.dump({**r, "steps": [step(s, "todo") for s in o["pending"][1]], "then": o["pending"][2]}, f)


def week(seed):
    rng, runs = random.Random(seed), []
    for _ in range(rng.randint(1, 3)):
        t = BEGIN + rng.uniform(0, 20) * HOUR
        while t < BEGIN + 7 * DAY:
            run = make(rng, len(runs), round(t), rng.choice(["steps", "steps", "script", "hand"]))
            runs.append(run)
            t = play(run, float("1e10"))["end"] + rng.choice([2 * MIN, 10 * MIN, HOUR, 7 * HOUR, 20 * HOUR])
    for _ in range(2):   # these wait, and are taken away
        run = make(rng, len(runs), BEGIN + 30 * DAY, "steps")
        run.update(made=BEGIN + rng.uniform(0, 5) * DAY, until=None, change=None)
        run["drop"] = run["made"] + rng.uniform(1, 40) * HOUR
        runs.append(run)
    return rng, runs


# ---- the card, and what is true

def card(folder):
    tools = R.Programs()
    tools.now, tools.cores, tools.look, tools.line_up = {}, 0, lambda: None, lambda pid: []
    sources, steps = R.standard(folder)
    r = R.card(R.Sources(sources, {}, tools), R.Chain(steps), R.Steps(), tools, R.Records(folder, steps))
    r.update(name="One", hand={})
    R.unproven(r), R.beside(r, tools)
    server["estimate"](r, {}, clock.now), server["overall"](r, clock.now)
    return r, C.differences(r, folder, {}, 0, 0, alive=S.lives)


def to_come(o, t):
    """What it still does if every step takes as long as planned: (steps, what there's no time for, its end)"""
    x, at, fits, late = o["now"], t, [], []
    if x:
        at = max(t, x["start"] + x["minutes"] * MIN)
    for s in plan_of(o)[0]:
        ends = max(at, s["from"] or 0) + s["minutes"] * MIN
        if o["run"]["until"] and ends > o["run"]["until"]:
            late.append(s["label"])
        else:
            fits.append(s["label"])
            at = ends
    return fits, late, at


def over_by(line, since, t):
    """"Nightly run at 6:00 PM" isn't to come any more once that time has passed."""
    if "6:00 PM" not in line:
        return False
    at = datetime.fromtimestamp(since).replace(hour=18, minute=0, second=0, microsecond=0).timestamp()
    past = t - (at if at >= since else at + DAY) - 600
    return None if abs(past) < MIN else past > 0


def compare(all_, t, r):
    """Every way in which the card isn't what's true."""
    out, up = [], [x["label"] for x in r.get("after") or []]
    going, waits, over = ([o for o in all_ if o["state"] == s] for s in ("going", "waits", "over"))
    bad = [o for o in over if t - o["end"] < DAY and (o["why"] == "kill" or any(s["state"] == "failed" for s in o["done"]))]
    need, may = [o["run"]["name"] for o in waits], [x for o in over if o["pending"] for x in o["pending"][2]]

    def last_says():
        last = max((o for o in over if o["run"]["kind"] != "hand" and t - o["end"] < DAY), key=lambda o: o["end"], default=None)
        for x in last["then"] if last else []:
            ends = over_by(x, last["end"], t) if last["why"] != "kill" else None
            (may if ends is None or ends else need).append(x)
            if last["pending"]:
                may.extend(need[-1:]), need.remove(x) if x in need else None

    if going:
        on = next((o for o in going if name_of(o["run"]) == r.get("log")), None)
        if r["state"] != "working" or not on:
            return [("it works", r["state"], r.get("log"))]
        fits, late, end = to_come(on, t)
        x = on["now"]
        want = [(s["label"], s["state"], s["start"], s["end"]) for s in on["done"] if s["state"] != "left out"] + ([(x["label"], "now", x["start"], None)] if x else []) + [(s, "todo", None, None) for s in fits]
        got = [(s["label"], s["state"], s.get("start"), s.get("end")) for s in r["steps"]]
        if want != got:
            out.append(("its steps", want, got))
        if any(o["now"] for o in going) and not x:
            out.append(("one that waits is on the card", on["run"]["name"]))
        if x and (r["headline"], r["since"]) != (x["label"], x["start"]):
            out.append(("the step that runs", r["headline"], r["since"]))
        if (fits or x and x["start"] + x["minutes"] * MIN > t) and abs((r.get("eta") or 0) - end) > MIN:
            out.append(("when all is done", r.get("eta"), end))
        if {s["label"] for s in r.get("later") or []} != {*late, *(s["label"] for s in on["done"] if s["state"] == "left out")}:
            out.append(("what there's no time for", r.get("later")))
        if sorted(r.get("also") or []) != sorted(o["now"]["label"] for o in going if o["now"] and o is not on):
            out.append(("what runs beside it", r.get("also")))
        bad += [o for o in going if o is not on and any(s["state"] == "failed" and t - s["end"] < DAY for s in o["done"])]
        for o in going:
            need += plan_of(o)[1] + (to_come(o, t)[0] if o is not on else [])
        if on["run"]["kind"] == "hand":
            last_says()
    else:
        if r["state"] != "idle":
            out.append(("nothing runs", r["headline"]))
        if over:
            last = max(over, key=lambda o: o["end"])
            how = "cut off" if last["why"] == "kill" else "error" if any(s["state"] == "failed" for s in last["done"]) else "stopped before" if last["why"] == "stop" else "ran to its end"
            if last["run"]["name"] not in r["note"] or how not in r["note"] or abs(r["ended"] - last["end"]) > 5:
                out.append(("the last job", r["note"], r["ended"], last["run"]["name"], how, last["end"]))
            bad = [o for o in bad if o is not last]
            last_says()
    for x in need:
        if x not in up:
            out.append(("up next", x, up))
    out += [("up next has more", x) for x in up if x not in need + may]
    if sorted(o["run"]["name"] for o in bad) != sorted(x["name"] for x in r.get("failures") or []):
        out.append(("to look at", [o["run"]["name"] for o in bad], r.get("failures")))
    return out


first, weeks, moments = [int(x) for x in sys.argv[1:4]] + [0, 30, 40][len(sys.argv[1:4]):]
wrong, count, kinds = Counter(), 0, Counter()
for seed in range(first, first + weeks):
    rng, runs = week(seed)
    for _ in range(moments):
        clock.now = t = BEGIN + rng.uniform(.5, 7) * DAY
        all_ = [o for o in (play(run, t) for run in runs) if o["state"] != "none" and not (o["run"]["drop"] and o["run"]["drop"] <= t)]
        with tempfile.TemporaryDirectory() as folder:
            os.mkdir(os.path.join(folder, "steps"))
            for o in all_:
                write(folder, o, t)
            r, found = card(folder)
        count += 1
        kinds[r["state"]] += 1
        for x in compare(all_, t, r) + [("the check has a false alarm", x) for x in found]:
            wrong[x[0]] += 1
            if sum(wrong.values()) <= 12:
                print(f"WRONG week {seed}, {datetime.fromtimestamp(t):%a %H:%M:%S}: {str(x)[:600]}", flush=True)
            if os.environ.get("FIRST"):
                sys.exit(1)
print(f"{count} moments of {weeks} weeks: {dict(kinds)}, {sum(wrong.values())} mistakes {dict(wrong) if wrong else ''}")
sys.exit(1 if wrong or len(kinds) < 2 else 0)
