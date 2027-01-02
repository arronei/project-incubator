#!/usr/bin/env python3
"""The status dashboard: keeps the latest report from each computer and serves the page.

  python3 server.py computers.local.json

Only answers this computer and devices on its Tailscale network, so nothing else on the same Wi-Fi or office network
can open it. The settings file lists the computers to show; see examples/computers.json. Needs only Python's standard
library (3.9 or later).
"""
import ipaddress
import json
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
STORE = os.path.join(HERE, "latest.json")
HISTORY = os.path.join(HERE, "history.jsonl")   # private, like the page: only on this computer
# This computer, and the address ranges that Tailscale gives to every private network.
ALLOWED = [ipaddress.ip_network(n) for n in ("127.0.0.0/8", "::1/128", "100.64.0.0/10", "fd7a:115c:a1e0::/48")]
FILES = {"/": ("page.html", "text/html; charset=utf-8"), "/logo.svg": ("logo.svg", "image/svg+xml")}

if len(sys.argv) != 2:
    sys.exit(__doc__)
with open(sys.argv[1], encoding="utf-8") as f:
    settings = json.load(f)
ABOUT = {c["name"]: c.get("about", "") for c in settings["computers"]}   # in the order the page shows them

lock = threading.Lock()
try:
    with open(STORE) as f:
        latest = json.load(f)
except (OSError, ValueError):
    latest = {}


def save():
    with open(STORE + ".new", "w") as f:
        json.dump(latest, f)
    os.replace(STORE + ".new", STORE)


def remember(name, r, old):
    """Add a line to the history when what a card says changes, so a wrong one can be looked into later."""
    says = lambda x: [x.get("state"), x.get("headline"), (x.get("part") or {}).get("label"), [y.get("what") for y in x.get("unlogged") or []], x.get("busy"), "off" in x and x.get("off") or None,
                      (x.get("note") or "").split(":")[0], [y.get("label") for y in x.get("steps") or [] if y.get("state") == "now"]]
    if says(r) == says(old):
        return
    keep = ("state", "headline", "note", "since", "ended", "active", "alive", "busy", "unlogged", "trouble", "version", "off")
    line = {"at": time.strftime("%Y-%m-%d %H:%M:%S"), "name": name, **{k: r[k] for k in keep if r.get(k) is not None}, "now": says(r)[-1], "eta": (r.get("part") or {}).get("eta") or r.get("eta")}
    try:
        if os.path.exists(HISTORY) and os.path.getsize(HISTORY) > 5_000_000:
            os.replace(HISTORY, HISTORY + ".old")
        with open(HISTORY, "a") as f:
            f.write(json.dumps(line) + "\n")
    except OSError:
        pass


def estimate(r, old, now):
    """Add the time that a bar will be full, from its speed since it was first seen, when the reporter gave none. It is
    done here, so it works for every computer. The steps of a script differ too much in length to go by, but the bar of
    the step that runs now, if it has one, gets a time of its own."""
    part = r.get("part") if (r.get("part") or {}).get("total") else None   # a step without a count has only a time
    p = part or r.get("progress")
    if r.get("state") != "working" or not p or p.get("unit") == "steps":
        return
    show = part or r
    done, key = p["done"], [r.get("headline"), p["unit"], p["total"]]
    pace = old.get("pace")
    if not pace or pace["key"] != key or now - (old.get("received") or now) > 600 or done < pace.get("last", pace["done"]):   # the last: it began again
        # Halfway through an item, nobody knows when it began: then count from the end of that one.
        pace = {"key": key, "at": now, "done": done, "counting": done == 0}
    elif not pace["counting"] and done > pace["done"]:
        pace = {"key": key, "at": now, "done": done, "counting": True}
    r["pace"] = pace = {**pace, "last": done}
    span, more = now - pace["at"], done - pace["done"]
    guess = show.get("guess") and show.get("eta")   # from earlier runs: the speed of this one says more
    if p.get("early") or show.get("eta") and not guess or r.get("trouble") or not pace["counting"] or done >= p["total"]:
        return
    if span >= 300 and more >= 3 and (more >= p["total"] / 20 or span >= 1200):
        note = "Rough estimate for this step, from its speed so far"
        if p["unit"] == "runs each way at most":   # they stop as soon as every test is settled, and can go on to 1,000
            note = f"Rough estimate for {p['total']:,} runs. It ends sooner if every test is clear by then" + (", and can go on to 1,000." if p["total"] < 1000 else ".")
        show.update(eta=now + span / more * (p["total"] - done), eta_from=None, eta_note=note)


def overall(r, now):
    """When all the steps of a script are done: the running step's time and what comes after it. eta_kind: "least" when
    something is left that nobody can tell the length of, "most" when the script stops at a set time."""
    rest, part = r.get("rest"), r.get("part") or {}
    if r.get("state") != "working" or not rest:
        return
    for key in ("eta", "eta_from", "eta_note", "eta_kind"):
        r.pop(key, None)
    latest = max(part.get("eta") or 0, now)
    soonest = max(part.get("eta_from") or latest, now)
    low, high = soonest, latest
    for begins, short, long in rest.get("legs") or [[0, rest["low"], rest["high"]]]:
        low, high = max(low, begins) + short, max(high, begins) + long
    blind = rest["running"] and not part.get("eta")   # nothing says when the running step ends
    if rest.get("until") and not rest.get("exact") and (blind or rest["unknown"] or high >= rest["until"] or not rest["steps"] or r.get("later")):
        r.update(eta=rest["until"], eta_kind="most", eta_note="It stops then, even if something is left. More steps can be added until then.")
    elif blind or rest["unknown"]:
        if low - now >= 300:
            why = (["the step that runs now"] if blind else []) + ([f"{rest['unknown']} of the {rest['steps']} steps after it" if rest["steps"] > 1 else "the step after it"] if rest["unknown"] else [])
            r.update(eta=low, eta_kind="least", eta_note=f"Nothing says yet how long {' and '.join(why)} will take.")
    elif rest["steps"] or part.get("eta"):
        wide = high - low > max(900, 0.15 * (high - now))
        r.update(eta=high, eta_from=low if wide else None, eta_note="All the steps, from the times in the plan and how long steps like them took" if rest["steps"] else part.get("eta_note"))


class Handler(BaseHTTPRequestHandler):
    timeout = 20

    def allowed(self):
        ip = ipaddress.ip_address(self.client_address[0].split("%")[0])
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if any(ip in n for n in ALLOWED if n.version == ip.version):
            return True
        self.answer(403, b"Only for devices on the private network.\n", "text/plain")
        return False

    def answer(self, code, body, kind):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self.allowed():
            return
        path = self.path.split("?")[0]
        if path == "/status.json":
            with lock:
                body = json.dumps({"now": time.time(), "computers": [{**latest.get(n, {}), "name": n, "about": about} for n, about in ABOUT.items()]}).encode()
            return self.answer(200, body, "application/json")
        if path in FILES:
            with open(os.path.join(HERE, FILES[path][0]), "rb") as f:
                return self.answer(200, f.read(), FILES[path][1])
        self.answer(404, b"Not found\n", "text/plain")

    def do_POST(self):
        if not self.allowed():
            return
        size = int(self.headers.get("Content-Length") or 0)
        # A web page in the browser can't send this type here without permission, so it can't fake a report.
        if self.path != "/report" or self.headers.get("Content-Type") != "application/json" or not 0 < size < 500_000:
            return self.answer(400, b"Bad request\n", "text/plain")
        try:
            r = json.loads(self.rfile.read(size))
            name = r["name"]
        except (ValueError, KeyError, TypeError):
            return self.answer(400, b"Bad request\n", "text/plain")
        if name not in ABOUT:
            return self.answer(400, b"Unknown computer\n", "text/plain")
        with lock:
            now = time.time()
            before = dict(latest.get(name, {}))
            if r.get("bye"):
                latest.setdefault(name, {"name": name})["off"] = now
            else:
                r["received"] = now   # this computer's clock, so ages don't depend on the others' clocks
                try:
                    estimate(r, latest.get(name, {}), now)
                    overall(r, now)
                except (AttributeError, KeyError, TypeError):   # a report without the usual numbers still shows, without a time
                    pass
                latest[name] = r
            try:
                remember(name, latest[name], before)
            except (AttributeError, KeyError, TypeError):
                pass
            save()
        self.answer(200, b"ok\n", "text/plain")

    def log_message(self, *_):
        pass


class Server(ThreadingHTTPServer):
    address_family = socket.AF_INET6
    daemon_threads = True

    def server_bind(self):
        if self.address_family == socket.AF_INET6:
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)   # answer IPv4 too
        super().server_bind()


if __name__ == "__main__":
    port = settings.get("port", 8787)
    print(f"Dashboard on port {port}", flush=True)
    try:
        server = Server(("::", port), Handler)
    except OSError:   # no IPv6 here
        Server.address_family = socket.AF_INET
        server = Server(("0.0.0.0", port), Handler)
    if settings.get("alerts"):   # it runs beside the page, which works without it
        try:
            import alerts

            def reports():
                with lock:
                    return json.loads(json.dumps(latest))
            threading.Thread(target=alerts.run, args=(settings["alerts"], reports), daemon=True).start()
        except Exception as e:
            print(f"no alerts: {type(e).__name__}", file=sys.stderr, flush=True)
    server.serve_forever()
