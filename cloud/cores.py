#!/usr/bin/env python3
"""How busy the build machine's cores are in each step of the nightly run, to see whether a smaller machine could run the tests.
cloud/night.sh runs it beside the nightly script.

cores.py watch <folder with the logs> <file>     writes a line a minute until it's stopped: the time, how busy the cores were, the step
cores.py sum <file>                              prints the night as JSON: minutes and percent for each step, and the core count
"""
import collections, glob, json, os, re, sys, time


def ticks(path='/proc/stat'):
    n = [int(x) for x in open(path).readline().split()[1:9]]   # user nice system idle iowait irq softirq steal
    return sum(n), n[3] + n[4]


def step(folder, since):
    """The last step that the newest log of this night names: "=== build Default 2026-..." is "build Default"."""
    logs = [f for f in glob.glob(f'{folder}/full-*.log') + glob.glob(f'{folder}/repeat-*.log') if os.path.getmtime(f) >= since]
    if not logs:
        return 'before'
    newest = max(logs, key=os.path.getmtime)
    if os.path.basename(newest).startswith('repeat-'):
        return 'repeats'
    with open(newest, 'rb') as f:
        f.seek(max(0, os.path.getsize(newest) - 2_000_000)); text = f.read().decode(errors='replace')
    # Only steps with a known form: other lines that begin like one can name anything.
    found = re.findall(r'^=== (sync|build \w+|stack|fast pass|(?:Default|Asan) (?:on|off|own|listed)|published|full build|done)\b', text, re.M)
    return found[-1] if found else 'before'


def watch(folder, file, every=60):
    since = time.time() - 60; was = ticks()
    while True:
        time.sleep(every)
        now = ticks(); total, idle = now[0] - was[0], now[1] - was[1]; was = now
        with open(file, 'a') as f:
            f.write(f'{int(time.time())} {100 * (total - idle) / max(total, 1):.0f} {step(folder, since)}\n')


def summary(file):
    steps = collections.OrderedDict()
    for line in open(file):
        _, busy, name = line.rstrip('\n').split(' ', 2); steps.setdefault(name, []).append(int(busy))
    every = [b for s in steps.values() for b in s]
    return {'format': 1, 'cores': os.cpu_count(), 'minutes': len(every), 'busy': round(sum(every) / len(every)) if every else None,
            'steps': [{'step': k, 'minutes': len(v), 'busy': round(sum(v) / len(v))} for k, v in steps.items()]}


if __name__ == '__main__':
    if sys.argv[1] == 'watch':
        watch(sys.argv[2], sys.argv[3], float(os.environ.get('CORES_EVERY', 60)))
    else:
        print(json.dumps(summary(sys.argv[2]), indent=2))
