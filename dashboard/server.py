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
            if r.get("bye"):
                latest.setdefault(name, {"name": name})["off"] = now
            else:
                r["received"] = now   # this computer's clock, so ages don't depend on the others' clocks
                latest[name] = r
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
    server.serve_forever()
