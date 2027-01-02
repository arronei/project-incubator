#!/usr/bin/env python3
"""The parts of the status page that depend on the system, on Windows as well as Linux: a process and whether it's still the same one,
records that are written while others read them, a run that is killed, and the real reporter's card of it all.

  python tools/test-status-page-system.py
"""
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

sys.dont_write_bytecode = True
HERE = os.environ.get("STATUS_PAGE_DIR") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dashboard")
sys.path.insert(0, HERE)
import steps as S

PY, work, bad = sys.executable, tempfile.mkdtemp(), 0
settings = os.path.join(work, "r.json")
with open(settings, "w", encoding="utf-8") as f:
    json.dump({"name": "One", "server": "http://127.0.0.1:9", "work": work}, f)


def check(what, got, want=True):
    global bad
    if got != want:
        bad += 1
    print(("FAILED " if got != want else "ok     ") + what + (f"\n   got  {got!r}\n   want {want!r}" if got != want else ""), flush=True)


def steps(*args, plan=None):
    return subprocess.run([PY, os.path.join(HERE, "steps.py"), "--work", work, *args], input=json.dumps(plan) if plan else None, capture_output=True, text=True, timeout=60)


def card():
    x = subprocess.run([PY, os.path.join(HERE, "report.py"), settings, "--once"], capture_output=True, text=True, timeout=60)
    return json.loads(x.stdout)


def wait_for(what, until=30):
    end = time.time() + until
    while time.time() < end and not (x := what()):
        time.sleep(0.05)
    return bool(x)


sleeper = [PY, "-c", "import time; time.sleep(60)"]
p = subprocess.Popen(sleeper)
owner = S.me(p.pid)
check("a process lives", (bool(owner["mark"]), S.lives(owner), S.mark(p.pid) == owner["mark"]), (True, True, True))
check("another one with its number isn't it", S.lives({**owner, "mark": owner["mark"] + "1"}), False)
p.kill(), p.wait()
check("and when it has ended, it doesn't", S.lives(owner), False)
check("nor does one that never ran", (S.mark(0x7FFFFFF0), S.lives(None), S.lives({})), ("", False, False))

plan = {"name": "A run", "then": ["Nightly run at 6:00 PM"], "steps": [{"name": "ok", "label": "A step that ends well", "minutes": 1, "run": [PY, "-c", "print('out')"]},
                                                                      {"name": "bad", "label": "A step that fails", "minutes": 1, "run": [PY, "-c", "raise SystemExit(5)"]}]}
x = steps("run", "-", plan=plan)
check("a run", (x.returncode, [(y["state"], y["rc"]) for y in S.records(work)[0][-1]["steps"]]), (1, [("done", 0), ("failed", 5)]))
check("a command by hand keeps its exit code", steps("do", "By hand, on this system", "2", "--", PY, "-c", "raise SystemExit(7)").returncode, 7)

p = subprocess.Popen([PY, os.path.join(HERE, "steps.py"), "--work", work, "run", "-"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
p.stdin.write(json.dumps({**plan, "name": "A long run", "steps": [{"name": "long", "label": "A long step", "minutes": 9, "run": sleeper}]}))
p.stdin.close()
find = lambda: next((y for y in S.records(work)[0] if y["name"] == "A long run"), None)
check("a long run begins", wait_for(lambda: (r := find()) and r["steps"][0]["state"] == "now"))
r = card()
check("its card", (r["state"], r["headline"], r["alive"], [y["label"] for y in r["after"]], r.get("doubt")), ("working", "A long step", True, ["Nightly run at 6:00 PM"], None))
p.kill(), p.wait()
r = card()
check("its card when it was killed", (r["state"], r["note"]), ("idle", "Last job: A long run. It was cut off."))

# A build outside the usual folders, which only its own program can tell the place of.
if os.name != "nt":
    class Siso(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200), self.end_headers()
            self.wfile.write(b'{"done": 930, "total": 1601}')

        def log_message(self, *_):
            pass
    web, other = http.server.HTTPServer(("127.0.0.1", 0), Siso), tempfile.mkdtemp()
    threading.Thread(target=web.serve_forever, daemon=True).start()
    os.makedirs(os.path.join(other, "view", "out", "Default"))
    with open(os.path.join(other, "view", "out", "Default", ".siso_port"), "w") as f:
        f.write(f"127.0.0.1:{web.server_port}")
    with open(settings, "w", encoding="utf-8") as f:
        json.dump({"name": "One", "server": "http://127.0.0.1:9", "work": work, "source": {"kind": "jobs", "out": os.path.join(work, "out")}}, f)
    for where in ("out/Default", os.path.join(other, "view", "out", "Default")):
        p = subprocess.Popen(["siso", "-c", "import time; time.sleep(60)", "ninja", "-C", where], executable=sys.executable, cwd=os.path.join(other, "view"))
        r = card()
        check(f"the bar of a build in another folder ({where[:3]})", (r["headline"], r.get("progress", {}).get("done"), r.get("progress", {}).get("total")), ("Building Chromium in out/Default", 930, 1601))
        p.kill(), p.wait()

# One program writes while another reads, as the reporter does: no write fails, and no reader gets half a file.
rec, stop, half = S.fresh(work, {"name": "Busy", "only_here": None, "until": None, "then": [], "steps": [{"name": f"s{i}", "label": f"Step {i}", "minutes": 1, "state": "todo"} for i in range(50)]}), [], []


def reader():
    while not stop:
        if os.path.exists(rec.path) and not S.read(rec.path):
            half.append(1)
        time.sleep(0.003)   # the reporter reads it every 15 seconds


rec.save()
threads = [threading.Thread(target=reader) for _ in range(3)]
[t.start() for t in threads]
good = all(rec.save() for _ in range(300))
stop.append(1)
[t.join() for t in threads]
check("written while it's read", (good, len(half)), (True, 0))
print("FAILED" if bad else "All passed")
sys.exit(bool(bad))
