#!/usr/bin/env python3
"""Has this version of the dashboard passed its tests? The installers ask before they change anything. tested.json has the fingerprints of
the files that passed; GitHub's "Test the status page" job writes it (--write), and nothing else should."""
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FILES = ("alerts.py", "check.py", "page.html", "report.py", "server.py", "steps.py")


def fingerprints(folder=HERE):
    out = {}
    for name in FILES:
        with open(os.path.join(folder, name), "rb") as f:
            out[name] = hashlib.sha256(f.read().replace(b"\r\n", b"\n")).hexdigest()   # Git may have changed the line ends on Windows
    return out


if __name__ == "__main__":
    path = os.path.join(HERE, "tested.json")
    if "--write" in sys.argv:
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(fingerprints(), f, indent=1)
            f.write("\n")
        sys.exit()
    try:
        with open(path, encoding="utf-8") as f:
            passed = json.load(f)
    except (OSError, ValueError):
        passed = {}
    wrong = [name for name, x in fingerprints().items() if passed.get(name) != x]
    if wrong:
        sys.exit(f"Not tested in this version: {', '.join(wrong)}. Wait for GitHub's job \"Test the status page\", then pull again.")
