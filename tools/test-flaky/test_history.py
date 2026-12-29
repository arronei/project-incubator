#!/usr/bin/env python3
"""Stands in for Chromium's public test history in test-flaky.ps1. Prints its port, then answers until its input closes.

A test's file name says what Chromium's computers saw: "leak-chromium" fails now and then where leaks are looked for,
"leak-anywhere" fails as often without the leak check, "leak-unread" can't be read, and any other test passes.
Every question goes to the file named in argv[1], one line each.
"""
import http.server, json, sys, threading

class History(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        ask = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        builder = ask['predicate']['variantPredicate']['contains']['def']['builder']
        with open(sys.argv[1], 'a') as f: f.write(f"{builder} {ask['testId']} {ask['pageToken']}\n")
        if 'leak-unread' in ask['testId']: return self.answer(400, b'no')
        fails = 'leak-anywhere' in ask['testId'] or 'leak-chromium' in ask['testId'] and builder == 'linux-blink-leak-rel'
        # Two pages: the second one has the failures.
        if not ask['pageToken']: data = {'groups': [{'verdictCounts': {'passed': 60, 'skipped': 60}}], 'nextPageToken': 'more'}
        elif fails: data = {'groups': [{'verdictCounts': {'passed': 10, 'flaky': 20}}, {'verdictCounts': {'failed': 10, 'failedExonerated': 10}}]}
        else: data = {'groups': [{'verdictCounts': {'passed': 40}}]}
        if 'headless_shell_wpt' in ask['testId'] and 'in-the-other-suite' in ask['testId']: data = {}
        self.answer(200, b")]}'\n" + json.dumps(data).encode())
    def answer(self, code, body):
        self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), History)
threading.Thread(target=server.serve_forever, daemon=True).start()
print(server.server_port, flush=True)
sys.stdin.read()
