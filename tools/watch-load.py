#!/usr/bin/env python3
"""Writes what other programs use on this Linux computer while a speed check runs, so that a disturbed one isn't used.

  watch-load.py --mine <process id> --tree <folder> --out load.jsonl [--every 10] [--part 600]
      Until it's told to end (SIGTERM), or that process ends: one line for each --part seconds, { "at", "seconds", "programs": { name: % of one core } }.
      The speed check's own programs don't count: that process, whatever it started, and whatever runs from --tree.
  watch-load.py --judge load.jsonl [--jump 10] [--most 60]
      Says what disturbed the check, and exits with 1; or "quiet". A steady program is the same for both sides, so a program disturbs
      when one part has over --jump points more of it than the quietest part. So does everything together over --most.
"""
import argparse, collections, json, os, signal, sys, threading, time

TICK = os.sysconf('SC_CLK_TCK')


def programs():
    """process id and its start -> (name, parent, CPU seconds, path of the program)"""
    found = {}
    for pid in filter(str.isdigit, os.listdir('/proc')):
        try:
            text = open(f'/proc/{pid}/stat').read()
        except OSError:
            continue   # it ended
        name, rest = text[text.index('(') + 1:text.rindex(')')], text[text.rindex(')') + 2:].split()
        try:
            path = os.readlink(f'/proc/{pid}/exe')
        except OSError:
            path = ''
        found[int(pid), rest[19]] = (name, int(rest[1]), (int(rest[11]) + int(rest[12])) / TICK, path)
    return found


def watch(a):
    tree = os.path.realpath(a.tree) + '/'
    own, last, began, used = {os.getpid(), a.mine}, None, time.time(), collections.Counter()
    stop, lines = threading.Event(), 0
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    ours = set()   # kept: a browser's helper loses its parent when that ends first
    with open(a.out, 'a') as out:
        while True:
            now = programs()
            grew = True
            while grew:
                more = {k for k, (_, parent, _, path) in now.items() if k not in ours and
                        (k[0] in own or path.startswith(tree) or any(o[0] == parent for o in ours))}
                grew = bool(more); ours |= more
            ours &= set(now)
            if last is not None:
                for k, (name, _, cpu, _) in now.items():
                    if k not in ours:
                        used[name] += cpu - (last[k][2] if k in last else 0)
            last, seconds = now, time.time() - began
            over = stop.is_set() or not any(k[0] == a.mine for k in now)
            # A short rest at the end says little, unless it's all there is.
            if seconds >= a.part or (over and seconds > 0 and (seconds > a.part / 4 or not lines)):
                share = {n: round(100 * s / seconds, 1) for n, s in used.most_common() if s / seconds >= 0.001}
                print(json.dumps({'at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'seconds': round(seconds), 'programs': share}), file=out, flush=True)
                lines += 1
                began, used = time.time(), collections.Counter()
            if over:
                return
            stop.wait(a.every)


def judge(a):
    try:
        parts = [json.loads(line)['programs'] for line in open(a.judge)]
    except OSError:
        parts = []
    if not parts:
        print('no records of what else was running'); sys.exit(1)
    said = []
    for name in sorted({n for p in parts for n in p}):
        share = [p.get(name, 0) for p in parts]
        if max(share) - min(share) > a.jump:
            said.append(f'{name} went from {min(share):g} to {max(share):g}% of a core')
    most = max(sum(p.values()) for p in parts)
    if most > a.most:
        said.append(f'other programs used {most:.0f}% of a core together')
    print('; '.join(said) or 'quiet')
    sys.exit(bool(said))


p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument('--mine', type=int); p.add_argument('--tree'); p.add_argument('--out'); p.add_argument('--judge')
p.add_argument('--every', type=float, default=10); p.add_argument('--part', type=float, default=600)
p.add_argument('--jump', type=float, default=10); p.add_argument('--most', type=float, default=60)
a = p.parse_args()
if a.judge:
    judge(a)
elif a.mine and a.tree and a.out:
    watch(a)
else:
    p.error('either --judge, or --mine, --tree and --out')
