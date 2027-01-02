#!/usr/bin/env python3
"""Do work step by step, and keep the record of it that the private status page shows. Nothing else writes that record, so
what the page shows is what really runs. Needs only Python's standard library (3.9 or later).

  python3 steps.py check PLAN                      say what is wrong with a plan, and do nothing
  python3 steps.py run PLAN                        do the work of a plan, one step after the other
  python3 steps.py add PLAN                        put a plan under "Up next". "run" with the same plan starts it later
  python3 steps.py change RUN PLAN                 replace the steps of a run that haven't begun
  python3 steps.py do "What it is" 10 -- COMMAND   one step by hand, of about 10 minutes. Ends with the command's exit code
  python3 steps.py drop RUN                        take a run that waits away
  python3 steps.py show                            what the record says now

A script that does its work itself writes its steps with these. They never stop the script: they say what went wrong, and end well.

  python3 steps.py begin PLAN --pid PID            prints the run's name. PID is the script's own process
  python3 steps.py start RUN STEP
  python3 steps.py end RUN STEP EXIT-CODE [WHY]    WHY is "stopped" when it was stopped on purpose
  python3 steps.py finish RUN

The records are in the folder "steps" of the work folder: --work FOLDER, or $INCUBATOR_STEPS. A plan is a JSON file:

  {"name": "Speed checks", "only_here": "needs a quiet PC", "until": "2027-01-04T07:00", "then": ["Nightly run at 6:00 PM"],
   "steps": [{"name": "toasts", "label": "toasts: speed check", "minutes": 120, "run": ["pwsh", "check.ps1", "toasts"]},
             {"name": "lines", "label": "lines: speed check", "minutes": 90, "from": "2027-01-03T22:00", "if_failed": "go on", "run": ["pwsh", "check.ps1", "lines"]}]}

"then" says what comes after the run, and has to be there: [] when nothing is planned. "minutes" is a rough length. Times are this computer's own.
A step that fails ends the run, unless "if_failed" is "go on". A step that wouldn't be done by "until" is left out.
"""
import ctypes
import json
import os
import re
import signal
import subprocess
import sys
import time
from datetime import datetime

WINDOWS = os.name == "nt"
OPEN = ("todo", "now")   # the other states: done, failed, stopped, left out
NAME = re.compile(r"[A-Za-z0-9](?:[\w./-]*[A-Za-z0-9])?")


# ---------------------------------------------------------------- a process, and whether it's still the same one

def mark(pid):
    """Something that no other process with this number ever has, or "" when it doesn't run."""
    try:
        if not WINDOWS:
            with open(f"/proc/{int(pid)}/stat") as f:
                x = f.read().rsplit(")", 1)[1].split()
            with open("/proc/sys/kernel/random/boot_id") as f:
                return "" if x[0] in "ZX" else f"{f.read().strip()} {x[19]}"
        k = ctypes.WinDLL("kernel32", use_last_error=True)
        k.OpenProcess.restype = ctypes.c_void_p
        k.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
        handle = k.OpenProcess(0x1000, 0, int(pid))   # the least that allows the question
        if not handle:
            return ""
        try:
            code, t = ctypes.c_uint32(), [ctypes.c_uint64() for _ in range(4)]
            k.GetExitCodeProcess.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
            k.GetProcessTimes.argtypes = [ctypes.c_void_p] * 5
            if not k.GetExitCodeProcess(handle, ctypes.byref(code)) or code.value != 259 or not k.GetProcessTimes(handle, *[ctypes.byref(x) for x in t]):
                return ""   # 259: it still runs
            return f"windows {t[0].value}"
        finally:
            k.CloseHandle.argtypes = [ctypes.c_void_p]
            k.CloseHandle(handle)
    except (OSError, IndexError, ValueError, TypeError, AttributeError):
        return ""


def lives(owner):
    return bool(owner and owner.get("mark")) and mark(owner.get("pid")) == owner["mark"]


# ---------------------------------------------------------------- the plan

def moment(text, what, wrong):
    if text is None:
        return None
    try:
        return datetime.fromisoformat(re.sub(r"Z$", "+00:00", text)).timestamp()
    except (TypeError, ValueError):
        wrong.append(f'{what} should be a day and a time, such as "2027-01-04T07:00", not {text!r}')


def text_wrong(text, what):
    """Why a text can't go on the page, or None."""
    if not isinstance(text, str) or len(re.findall(r"\w", text)) < 3:
        return f"{what} has no text that says what it is"
    if text != text.strip() or "  " in text or re.search(r"[:,(~-]$", text) or "\n" in text or re.search(r"\$|\{\}|%s|~ ?min\b|\bNone\b|\bundefined\b", text):
        return f"{what} looks unfinished: {text!r}"
    if len(text) > 140:
        return f"{what} is longer than 140 characters"


def look_over(plan, can_run=True, begun=()):
    """Returns (the plan as a record's fields, what is wrong with it). begun: names of steps that the run has already."""
    wrong = []
    if not isinstance(plan, dict):
        return None, ["the plan should be a JSON object"]
    if extra := plan.keys() - {"name", "only_here", "until", "then", "steps"}:
        wrong.append(f"unknown: {', '.join(sorted(extra))}")
    wrong += filter(None, [text_wrong(plan.get("name"), "the run's name")])
    if plan.get("only_here") is not None:
        wrong += filter(None, [text_wrong(plan["only_here"], '"only_here"')])
    then = plan.get("then")
    if not isinstance(then, list):
        wrong.append('"then" has to say what comes after this run: a list of texts, or [] when nothing is planned')
        then = []
    wrong += filter(None, [text_wrong(x, 'a line of "then"') for x in then])
    if len({str(x).lower() for x in then}) < len(then):
        wrong.append('"then" has a line twice')
    until = moment(plan.get("until"), '"until"', wrong)
    if until and until < time.time():
        wrong.append('"until" is over already')
    steps, names, labels = [], set(), set()
    if not isinstance(plan.get("steps"), list) or not plan["steps"]:
        wrong.append("the plan has no steps")
    for i, x in enumerate(plan.get("steps") if isinstance(plan.get("steps"), list) else []):
        here = f"step {i + 1}"
        if not isinstance(x, dict):
            wrong.append(f"{here} should be a JSON object")
            continue
        name, label = x.get("name"), x.get("label")
        if extra := x.keys() - {"name", "label", "minutes", "from", "run", "if_failed"}:
            wrong.append(f"{here} has something unknown: {', '.join(sorted(extra))}")
        if not isinstance(name, str) or not NAME.fullmatch(name):
            wrong.append(f"{here} needs a name of letters, digits, dots, dashes or slashes that doesn't end in one of those signs, not {name!r}")
        else:
            here += f" ({name})"
            if name in names:
                wrong.append(f"{here} has the name of an earlier step")
            if name in begun:
                wrong.append(f"{here} has the name of a step that this run has begun already")
            names.add(name)
        if why := text_wrong(label, f"{here}: its label"):
            wrong.append(why)
        elif label.lower() in labels:
            wrong.append(f"{here} has the label of an earlier step: {label!r}")
        else:
            labels.add(label.lower())
        minutes = x.get("minutes")
        if isinstance(minutes, bool) or not isinstance(minutes, (int, float)) or not 0 < minutes <= 10_000:
            wrong.append(f"{here} needs a rough length in minutes")
        command = x.get("run")
        if can_run and not (isinstance(command, list) and command and all(isinstance(y, str) for y in command)):
            wrong.append(f'{here} needs "run", the command and its arguments as a list of texts')
        begins = moment(x.get("from"), f'{here}: "from"', wrong)
        if until and not begins and isinstance(minutes, (int, float)) and time.time() + minutes * 60 > until:
            wrong.append(f'{here} takes longer than there is before "until"')
        if until and begins and isinstance(minutes, (int, float)) and max(begins, time.time()) + minutes * 60 > until:
            wrong.append(f'{here} waits for a time that leaves too little of it before "until"')
        if x.get("if_failed", "stop") not in ("stop", "go on"):
            wrong.append(f'{here}: "if_failed" is "stop" or "go on"')
        steps.append({"name": name, "label": label, "minutes": minutes, "from": begins, "state": "todo",
                      **({"run": command, "if_failed": x.get("if_failed", "stop")} if can_run else {})})
    return {"name": plan.get("name"), "only_here": plan.get("only_here"), "until": until, "then": then, "steps": steps}, wrong


def read_plan(path):
    with (sys.stdin if path == "-" else open(path, encoding="utf-8-sig")) as f:
        return json.load(f)


# ---------------------------------------------------------------- the records

def folder(work):
    return os.path.join(os.path.expanduser(work), "steps")


def shared(path):
    """On Windows, a file that is open the usual way can't be replaced. This lets the writer go on."""
    if not WINDOWS:
        return open(path, "rb")
    import msvcrt
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateFileW.restype = ctypes.c_void_p
    k.CreateFileW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p]
    handle = k.CreateFileW(path, 0x80000000, 7, None, 3, 0x80, None)
    if handle in (None, ctypes.c_void_p(-1).value):
        raise ctypes.WinError(ctypes.get_last_error())
    return os.fdopen(msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY), "rb")


def read(path):
    for _ in range(3):   # another program may be replacing it right now
        try:
            with shared(path) as f:
                r = json.loads(f.read().decode("utf-8"))
            return r if sound(r) else None
        except FileNotFoundError:
            return None
        except (OSError, ValueError):
            time.sleep(0.02)
    return None


def sound(r):
    """A file that was damaged, or comes from something else, doesn't count as a record."""
    number = lambda x: x is None or isinstance(x, (int, float)) and not isinstance(x, bool)
    return (isinstance(r, dict) and r.get("format") == 1 and all(isinstance(r.get(k), str) for k in ("id", "name")) and isinstance(r.get("then"), list)
            and all(number(r.get(k)) for k in ("made", "begun", "ended", "until")) and isinstance(r.get("steps"), list)
            and all(isinstance(x, dict) and isinstance(x.get("name"), str) and isinstance(x.get("label"), str) and isinstance(x.get("state"), str)
                    and all(number(x.get(k)) for k in ("start", "end", "minutes", "from")) for x in r["steps"]))


def write(path, r):
    """All of it or nothing. Windows refuses for a moment while someone reads the file."""
    new = f"{path}.{os.getpid()}.new"
    with open(new, "w", encoding="utf-8") as f:
        json.dump(r, f, indent=1)
    for i in range(100):
        try:
            return os.replace(new, path)
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.01 * (i % 7 + 1))


def changed(r, path):
    """The record with the change that waits for it, if there is one: the program that does the work takes it over before its next step."""
    new = read(path[:-5] + ".change")
    if not new or new["id"] != r["id"] or r.get("ended"):
        return r
    again = {x["name"] for x in new["steps"]}
    begun = [x for x in r["steps"] if x["state"] != "todo" and not (x["state"] == "left out" and x["name"] in again)]
    names = {x["name"] for x in begun}
    return {**r, **{k: new.get(k) for k in ("until", "then", "only_here")}, "steps": begun + [x for x in new["steps"] if x["name"] not in names]}


KNOWN = {}   # {path: (its time and size, the record)}: an ended run is read once


def records(work, count=40):
    """Every run that goes on or waits, and the latest others, the oldest first. And the names of files there that can't be read."""
    here, found, broken = folder(work), [], []
    try:
        names = sorted(n for n in os.listdir(here) if n.endswith(".json"))
    except OSError:
        return [], []
    for n in names:
        path = os.path.join(here, n)
        try:
            s = os.stat(path)
        except OSError:   # moved away right now
            continue
        r = KNOWN[path][1] if KNOWN.get(path, (0,))[0] == (s.st_mtime_ns, s.st_size) else read(path)
        if r and r["id"] + ".json" == n:
            if r["ended"]:
                KNOWN[path] = ((s.st_mtime_ns, s.st_size), r)
            found.append({**changed(r, path), "touched": s.st_mtime})
        else:
            broken.append(n)
    for path in [p for p in KNOWN if os.path.dirname(p) == here and os.path.basename(p) not in names]:
        del KNOWN[path]
    over = [x["id"] for x in sorted((x for x in found if x["ended"]), key=lambda x: x["ended"]) if time.time() - x["ended"] > 86400 or not any(y["state"] == "failed" for y in x["steps"])][:-count]   # what failed today stays
    found, broken = [x for x in found if x["id"] not in over], broken[-count:]
    return sorted(found, key=lambda r: r["made"] or 0), broken   # two can begin in one second


class Record:
    """A run's record. What the program itself knows counts, not the file: when that can't be written, the work goes on."""

    def __init__(self, work, r):
        self.path, self.r, self.said = os.path.join(folder(work), r["id"] + ".json"), r, False

    def save(self):
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            write(self.path, self.r)
            self.said = False
            return True
        except OSError as e:
            if not self.said:
                say(f"steps.py: the record couldn't be written, and the work goes on: {e}", error=True)
            self.said = True
            return False

    def alive(self):
        """The file's time says when the run was last seen, for the page if the computer loses power."""
        try:
            os.utime(self.path)
        except OSError:
            pass

    def take_change(self):
        new = changed(self.r, self.path)
        if new is not self.r:
            self.r = new
            self.save()
            try:
                os.remove(self.path[:-5] + ".change")
            except OSError:
                pass

    def step(self, name):
        return next((x for x in self.r["steps"] if x["name"] == name), None)

    def start(self, x, owner=None):
        x.update(state="now", start=time.time(), end=None, **({"owner": owner} if owner else {}))
        self.save()

    def end(self, x, rc, why=""):
        x.update(state="stopped" if why == "stopped" else "done" if rc == 0 else "failed", end=time.time(), rc=rc)
        if why and why != "stopped":
            x["why"] = why
        self.save()

    def finish(self, result):
        self.take_change()   # one that came during the last step says what didn't begin, and what comes next
        result = result if any(x["state"] in OPEN for x in self.r["steps"]) or result == "it was stopped" else ""
        for x in self.r["steps"]:
            if x["state"] == "now":
                x.update(state="stopped", end=time.time())
            elif x["state"] == "todo":
                x.update(state="left out", why=x.get("why") or result)
        self.r.update(ended=time.time(), result=result)
        self.save()


def put_away(work):
    """Runs that ended more than 30 days ago go to the folder "old", so that looking at the others stays quick."""
    try:
        for n in os.listdir(folder(work)):
            path = os.path.join(folder(work), n)
            if re.match(r"\d{8}-\d{6}-", n) and os.path.isfile(path) and time.time() - os.stat(path).st_mtime > 30 * 86400 and \
                    (not n.endswith(".json") or (read(path) or {}).get("ended")):
                os.makedirs(os.path.join(folder(work), "old"), exist_ok=True)
                os.replace(path, os.path.join(folder(work), "old", n))
    except OSError:
        pass


def fresh(work, fields, **more):
    put_away(work)
    now = time.time()
    base = datetime.fromtimestamp(now).strftime("%Y%m%d-%H%M%S-") + (re.sub(r"[^a-z0-9]+", "-", str(fields["name"]).lower())[:40].strip("-") or "run") + (f"-{os.getpid()}" if more.get("by_hand") else "")   # two by hand can begin at once
    name, n = base, 2
    while os.path.exists(os.path.join(folder(work), name + ".json")):
        name, n = f"{base}-{n}", n + 1
    return Record(work, {"format": 1, "id": name, **fields, "made": now, "begun": None, "ended": None, **more})


def me(pid=None):
    pid = pid or os.getpid()
    return {"pid": pid, "mark": mark(pid)}


# ---------------------------------------------------------------- doing the work

SIGNALS = [getattr(signal, s) for s in ("SIGTERM", "SIGINT", "SIGHUP") if hasattr(signal, s)]   # the last: its terminal was closed


class Stopped(Exception):
    """rc: what the command that ran ended with when it was told to stop."""
    rc = None


def own_code(rc):
    """A command that a signal ended has the number that a shell gives it."""
    return 128 - rc if rc < 0 and not WINDOWS else rc


def halt(*_):
    for s in SIGNALS:   # once is enough: a second one would interrupt the stopping
        signal.signal(s, signal.SIG_IGN)
    raise Stopped


def listen():
    for s in SIGNALS:
        if signal.getsignal(s) != signal.SIG_IGN:   # as with nohup
            signal.signal(s, halt)


def family(pid):
    """A process and all that it started, as far as they still belong to it."""
    parents = {}
    for n in os.listdir("/proc"):
        if n.isdigit():
            try:
                with open(f"/proc/{n}/stat") as f:
                    parents.setdefault(int(f.read().rsplit(")", 1)[1].split()[1]), []).append(int(n))
            except (OSError, IndexError, ValueError):
                pass
    out = [pid]
    for x in out:
        out += parents.get(x, [])
    return {x: mark(x) for x in out}


def stop(p):
    """Ends a command and what it started. Only asks at first, so that each can tidy up."""
    if WINDOWS:
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return p.wait(30)
    ours = family(p.pid)
    for how, seconds in ((signal.SIGTERM, 30), (signal.SIGKILL, 10)):
        for pid, was in ours.items():
            if was and mark(pid) == was:
                try:
                    os.kill(pid, how)
                except OSError:
                    pass
        end = time.time() + seconds
        while time.time() < end:
            if p.poll() is not None and not any(was and mark(pid) == was for pid, was in ours.items()):
                return p.returncode
            time.sleep(0.05)
    return p.poll()


def say(*words, error=False):
    """A message that can't be written, because the disk is full or nobody reads it, mustn't stop the work."""
    stream = sys.stderr if error else sys.stdout
    try:
        print(*words, file=stream, flush=True)
    except (OSError, ValueError):
        try:   # and Python tries again at its end
            os.dup2(os.open(os.devnull, os.O_WRONLY), stream.fileno())
        except (OSError, ValueError):
            pass


def execute(command, output=None, alive=lambda: None):
    """Runs a command and returns its own exit code. When this program is stopped, so is the command. alive is called every minute."""
    try:
        p = subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT if output else None, stdin=subprocess.DEVNULL if output else None)
    except (OSError, ValueError) as e:
        say(f"steps.py: {command[0]} couldn't be started: {e}", error=True)
        return 127
    try:
        while True:
            try:
                return own_code(p.wait(60))
            except subprocess.TimeoutExpired:
                alive()
    except (Stopped, KeyboardInterrupt):
        e, rc = Stopped(), stop(p)
        e.rc = None if rc is None else own_code(rc)
        raise e from None


def work_through(rec):
    """Does the steps in order. Returns the exit code: 0 when every one that began ended well."""
    listen()
    rec.r.update(begun=time.time(), owner=me())
    rec.save()
    good, x = True, None
    try:
        while True:
            rec.take_change()
            x = next((y for y in rec.r["steps"] if y["state"] == "todo"), None)
            if not x:
                break
            begins = max(time.time(), x.get("from") or 0)
            if rec.r.get("until") and begins + x["minutes"] * 60 > rec.r["until"]:
                x.update(state="left out", why="there was no time for it before the end")
                rec.save()
                continue
            if begins > time.time():
                time.sleep(min(20, max(0, begins - time.time())))   # and look for a change of the plan
                rec.alive()
                continue
            say(f"{datetime.now():%F %T} {x['label']}")
            try:
                output = open(f"{rec.path[:-5]}.{rec.r['steps'].index(x) + 1}-{x['name'].replace('/', '_')}.log", "wb")
            except OSError:
                output = None
            rec.start(x)
            rc = execute(x["run"], output, rec.alive)
            if output:
                output.close()
            rec.end(x, rc)
            say(f"{datetime.now():%F %T} ended with exit code {rc}")
            if rc:
                good = False
                if x["if_failed"] == "stop":
                    rec.finish("a step before it failed")
                    return 1
            x = None
    except (Stopped, KeyboardInterrupt):
        if x and x["state"] == "now":
            rec.end(x, None, "stopped")
        rec.finish("it was stopped")
        return 130
    rec.finish("")
    return 0 if good else 1


def find(work, name):
    path = os.path.join(folder(work), name + ".json")
    r = read(path) if NAME.fullmatch(name) else None
    return Record(work, r) if r else None


class Lock:
    """Scripts can write two steps at the same moment. One that was left behind by a killed program lasts ten seconds."""

    def __init__(self, work, name):
        self.path = os.path.join(folder(work), name + ".lock")

    def __enter__(self):
        for _ in range(300):
            try:
                return os.mkdir(self.path)
            except FileExistsError:
                try:
                    if time.time() - os.stat(self.path).st_mtime > 10:
                        os.rmdir(self.path)
                except OSError:
                    pass
                time.sleep(0.05)
            except OSError:
                return   # the folder can't be written; the record says so then

    def __exit__(self, *_):
        try:
            os.rmdir(self.path)
        except OSError:
            pass


def refuse(wrong):
    say("steps.py: this plan can't be used:\n" + "\n".join(f"- {x}" for x in wrong), error=True)
    return 2


def noted(action, args, work):
    """What a script says about its own steps."""
    if action == "begin":
        pid = int(args[args.index("--pid") + 1]) if "--pid" in args else os.getppid()
        fields, wrong = look_over(read_plan(args[0]), can_run=False)
        if wrong:
            return refuse(wrong)
        rec = fresh(work, fields, owner=me(pid))
        rec.r["begun"] = time.time()
        if not rec.r["owner"]["mark"]:
            return refuse([f"no process {pid} runs, so nothing could tell when the work is over"])
        if rec.save():
            say(rec.r["id"])
        return 0
    with Lock(work, args[0]):
        rec = find(work, args[0])
        if not rec or rec.r.get("ended"):
            return refuse([f"no run {args[0]} is going on"])
        if action == "finish":
            rec.finish("the script ended before it")
            return 0
        rec.take_change()
        x = rec.step(args[1])
        if not x:
            return refuse([f"{args[1]} isn't a step of {args[0]}"])
        if action == "start":
            if x["state"] != "todo":
                return refuse([f"{args[1]} has begun before. A step that goes on later needs a name of its own"])
            rec.start(x)
        else:
            if x["state"] != "now":
                return refuse([f"{args[1]} doesn't run now"])
            rec.end(x, int(args[2]), " ".join(args[3:]))
    return 0


def main(argv):
    while (spare := os.open(os.devnull, os.O_RDWR)) < 3:   # started with a closed screen: its number mustn't become a file's
        pass
    os.close(spare)
    for stream in (sys.stdout, sys.stderr):
        if stream:
            stream.reconfigure(errors="replace")   # a sign that this screen or log doesn't know mustn't stop the work
    work = os.environ.get("INCUBATOR_STEPS", "")
    if "--work" in argv[:argv.index("--")] if "--" in argv else "--work" in argv:
        i = argv.index("--work")
        work, argv = argv[i + 1], argv[:i] + argv[i + 2:]
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if argv else 2
    action, args = argv[0], argv[1:]
    if action == "check":
        _, wrong = look_over(read_plan(args[0]), can_run="--script" not in args)
        return refuse(wrong) if wrong else print("The plan is fine.") or 0
    if action == "do":   # the command always runs, whatever is wrong with the record
        i = args.index("--")
        label, minutes, command = args[0], args[1], args[i + 1:]
        try:
            fields, wrong = look_over({"name": label, "then": [], "steps": [{"name": "step", "label": label, "minutes": float(minutes), "run": command}]})
        except ValueError:
            fields, wrong = None, [f"{minutes!r} isn't a number of minutes"]
        if wrong or not work:
            refuse(wrong or ["no work folder: use --work or $INCUBATOR_STEPS"])
            return execute(command)
        listen()
        rec = fresh(work, fields, by_hand=True, owner=me())
        rec.r["begun"], x = time.time(), rec.r["steps"][0]
        rec.start(x)
        try:
            rc = execute(command, alive=rec.alive)
            rec.end(x, rc)
            rec.finish("")
        except (Stopped, KeyboardInterrupt) as e:
            rc = getattr(e, "rc", None)
            rc = 130 if rc is None else rc
            rec.end(x, None, "stopped")
            rec.finish("it was stopped")
        return rc
    if not work:   # a script's own work goes on
        return refuse(["no work folder: use --work or $INCUBATOR_STEPS"]) * (action not in ("begin", "start", "end", "finish"))
    if action in ("begin", "start", "end", "finish"):
        try:
            noted(action, args, work)
        except Exception as e:   # whatever it is, the script's work goes on
            say(f"steps.py: the step couldn't be noted: {type(e).__name__}: {e}", error=True)
        return 0
    if action in ("run", "add"):
        fields, wrong = look_over(read_plan(args[0]))
        if wrong:
            return refuse(wrong)
        waiting = next((r for r in records(work)[0] if not r["begun"] and not r["ended"] and r["name"] == fields["name"]), None)
        if action == "run" and waiting and not {x["name"] for x in waiting["steps"]} & {x["name"] for x in fields["steps"]} and not os.path.exists(os.path.join(work, "steps", waiting["id"] + ".change")):
            say(f"steps.py: {waiting['id']} has the same name and other steps, so it still waits. Take it away with  drop  if this is instead of it", error=True)
            waiting = None
        if action == "add" and waiting:
            return refuse([f"a run with the name {fields['name']!r} waits already: {waiting['id']}"])
        rec = Record(work, {**waiting, **fields}) if waiting else fresh(work, fields)
        if waiting:   # this plan is newer than a change that was made to it while it waited
            try:
                os.remove(rec.path[:-5] + ".change")
            except OSError:
                pass
        if action == "run":
            return work_through(rec)
        if rec.save():
            say(rec.r["id"])
            return 0
        return 1
    if action == "show":
        for r in records(work)[0][-10:]:
            going = "ended" if r["ended"] else "waits" if not r["begun"] else "runs" if lives(r.get("owner")) else "was cut off"
            print(f"{r['id']}  {r['name']}: {going}")
            for x in r["steps"]:
                print(f"  {x['state']:9} {x['name']}: {x['label']}, ~{x['minutes']:g} min")
        return 0
    rec = find(work, args[0]) if args else None
    if action == "change" and rec and rec.r["begun"] and not rec.r["ended"] and not lives(rec.r.get("owner")):
        return refuse([f"{args[0]} was cut off, so nothing would do these steps. Run them as a new plan"])
    if action in ("change", "drop") and (not rec or rec.r["ended"]):
        return refuse([f"no run {args[0] if args else ''} waits or goes on"])
    if action == "change":
        # The names of steps that were begun can't come back: that's how old and new steps got mixed up before.
        fields, wrong = look_over(read_plan(args[1]), can_run="run" in rec.r["steps"][0], begun={x["name"] for x in rec.r["steps"] if x["state"] not in ("todo", "left out")})
        if wrong:
            return refuse(wrong)
        write(rec.path[:-5] + ".change", {**rec.r, **fields, "name": rec.r["name"]})
        return 0
    if action == "drop":
        if rec.r["begun"]:
            return refuse([f"{args[0]} has begun: stop its program instead"])
        rec.finish("it was taken away")
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
