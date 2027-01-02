#!/usr/bin/env python3
"""Tells the thread that looks after the status page when a card can't be trusted. server.py starts it if its settings have

  "alerts": { "repo": "~/incubator-results", "as": { "Server": "linux-1", "Cloud": "linux-2" } }

It writes alerts/now.json on the branch "status-alerts" of that private repository, whose workflow turns it into a mark on a pull request
that stays open. "as" has the neutral name of each computer; one without it is left out. Nothing else leaves this computer: no step's name,
no folder, only which kind of mistake it is. The clone's own files and branch aren't touched. Needs git and Python 3.9 or later.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time

BRANCH, FILE = "status-alerts", "alerts/now.json"
EVERY, CALM, MOST = 30, 600, 24   # seconds between two looks; seconds without a difference before it counts as over; pushes in a day
WHO = {f"GIT_{x}_{k}": v for x in ("AUTHOR", "COMMITTER") for k, v in (("NAME", "Status page"), ("EMAIL", "status-page@example.com"))}


def kind(text):
    """A difference without the names in it: what comes before the first colon, quote or bracket, and without numbers."""
    return re.sub(r"\s*\d+", "", re.split(r"[:“\"(/\\]", str(text))[0]).strip()[:80]


def wrong(reports, names, now):
    """{neutral name: the kinds of differences} of the cards that can't be trusted now."""
    out = {}
    for name, r in reports.items():
        if names.get(name) and r.get("doubt") and not r.get("off") and now - (r.get("received") or 0) < 300:
            out[names[name]] = sorted({kind(x) for x in r["doubt"]})
    return out


class Alerts:
    def __init__(self, repo, names, send=None):
        self.repo, self.names, self.seen, self.sent, self.pushes = os.path.expanduser(repo), names, {}, None, []
        self.send = send or self.push

    def look(self, reports, now):
        """Sends what changed: a new mistake at once, and that it's over once there has been none for ten minutes."""
        for name, kinds in wrong(reports, self.names, now).items():
            known = self.seen.setdefault(name, {})
            known.update({k: now for k in kinds})
        for name, known in list(self.seen.items()):
            self.seen[name] = {k: at for k, at in known.items() if now - at < CALM}
        says = {name: sorted(known) for name, known in sorted(self.seen.items()) if known}
        self.pushes = [t for t in self.pushes if now - t < 86400]
        if says == self.sent or len(self.pushes) >= MOST:
            return False
        self.pushes.append(now)
        self.send(says, now)
        self.sent = says
        return True

    def git(self, *args, more=None, data=None):
        r = subprocess.run(["git", "-C", self.repo, *args], input=data, capture_output=True, text=True, errors="replace", timeout=60, env={**os.environ, **WHO, "GIT_TERMINAL_PROMPT": "0", **(more or {})})
        if r.returncode:
            raise OSError(f"git {args[0]} failed")
        return r.stdout.strip()

    def push(self, says, now):
        self.git("fetch", "-q", "origin", f"+refs/heads/{BRANCH}:refs/remotes/origin/{BRANCH}")
        before = self.git("rev-parse", f"refs/remotes/origin/{BRANCH}")
        there = subprocess.run(["git", "-C", self.repo, "show", f"{before}:{FILE}"], capture_output=True, text=True, timeout=60).stdout
        try:
            if json.loads(there)["wrong"] == says:   # after a restart of this program
                return
        except (ValueError, KeyError, TypeError):
            pass
        blob = self.git("hash-object", "-w", "--stdin", data=json.dumps({"at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)), "wrong": says}, indent=1) + "\n")
        with tempfile.TemporaryDirectory() as folder:   # an index of its own: the clone is another script's
            own = {"GIT_INDEX_FILE": os.path.join(folder, "index")}
            self.git("read-tree", before, more=own)
            self.git("update-index", "--add", "--cacheinfo", f"100644,{blob},{FILE}", more=own)
            tree = self.git("write-tree", more=own)
        commit = self.git("commit-tree", tree, "-p", before, "-m", "Cards to look at: " + (", ".join(says) or "none"))
        self.git("push", "-q", "origin", f"{commit}:refs/heads/{BRANCH}")


def run(settings, reports):
    """For a thread of the server. reports() gives the latest reports. Whatever goes wrong here, the page goes on."""
    try:
        alerts = Alerts(settings["repo"], settings["as"])
    except (KeyError, TypeError, AttributeError) as e:
        return print(f"no alerts: {type(e).__name__}", file=sys.stderr, flush=True)
    while True:
        time.sleep(EVERY)
        try:
            alerts.look(reports(), time.time())
        except Exception as e:
            print(f"an alert wasn't sent: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
            time.sleep(600)
