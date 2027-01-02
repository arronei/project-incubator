#!/usr/bin/env python3
"""Stands in for Chromium's run_web_tests.py in test-flaky.ps1: same switches, same results files, made-up results.

scenario.json (FAKE_SCENARIO) maps a test to its results on each side: on, off, own or plain. "FAIL PASS" is what the first
attempts give, in turn, and the last one repeats; "10%" fails one run in ten, evenly. "expected" is Chromium's expectation,
"message" the failure's message (or one per side). Like the real one, it retries unexpected failures 3 times when
given folders, virtual suites or a --test-list, and not at all when every test is named on the command line.

A crash says "says" at "line" (each per side) of the file "site", or nothing with "site": null.

"among" is what a test gives on each side, in place of the above, when another test ran before it in the same browser.

"leaked" is what stays in memory on each side, and "after" the same when another test ran before it in the same browser: not in a retry,
not with several iterations unless --restart-shell-between-tests=never, not as the first in its folder, and not after a leak, which restarts the browser.

A test with "names" lists the build's features, as Chromium's webexposed tests do: names maps a feature to what the test
prints while it's on, and "file" is the features whose names its expected file has. It fails unless they match, and then
gives the results of its side, "some" when only some proposals are on. Only such a test may be run with only some on.

Copied as run_wpt_tests.py, it's that runner: only external/wpt, a leak is a crash with a leak log, every attempt is in
full_results.json with its files, and there are no run histories.
"""
import argparse, json, os, re, subprocess, sys

p = argparse.ArgumentParser()
p.add_argument('-t'); p.add_argument('--no-show-results', action='store_true'); p.add_argument('--enable-leak-detection', action='store_true')
p.add_argument('--results-directory', default=''); p.add_argument('--write-run-histories-to')
p.add_argument('--additional-driver-flag', action='append', default=[]); p.add_argument('--child-processes', type=int, default=4)
p.add_argument('--iterations', type=int, default=1); p.add_argument('--num-retries', type=int)
p.add_argument('--fully-parallel', action='store_true'); p.add_argument('--exit-after-n-failures', type=int); p.add_argument('--exit-after-n-crashes-or-timeouts', type=int)
p.add_argument('--restart-shell-between-tests')
p.add_argument('--zero-tests-executed-ok', action='store_true')
p.add_argument('--test-launcher-filter-file', action='append', default=[]); p.add_argument('--inverted-test-launcher-filter-file', action='append', default=[])
p.add_argument('--timeout-multiplier' if os.path.basename(sys.argv[0]) == 'run_wpt_tests.py' else '--timeout-ms', type=int); p.add_argument('--test-list'); p.add_argument('paths', nargs='*')
a = p.parse_args()   # an unknown switch, or an empty path, stops here
if a.test_list: a.paths += [x.split('#')[0].strip() for x in open(a.test_list).read().splitlines()]
if not a.paths or any(not x.strip() for x in a.paths): sys.exit('empty path')
scenario = json.load(open(os.environ['FAKE_SCENARIO']))
suites = {s['prefix']: s for s in json.load(open('third_party/blink/web_tests/VirtualTestSuites')) if isinstance(s, dict)}
with open(os.environ['FAKE_SCENARIO'] + '.log', 'a') as f: f.write(json.dumps(sys.argv[1:] + (a.paths if a.test_list else [])) + '\n')

pattern = eval(re.search(r"FATAL_MESSAGE_RE = re.compile\(\s*(r'.*'),", open('third_party/blink/tools/blinkpy/web_tests/models/test_failures.py').read())[1])
experimental = re.findall(r'name: "(\w+)"', open('third_party/blink/renderer/platform/runtime_enabled_features.json5').read())
def snake(name):
    return re.sub('([A-Z])', r'_\1', name).lower()[1:]


def on_now(flags):
    off = ([f.split('=', 1)[1].split(',') for f in flags if f.startswith('--disable-blink-features=')] or [[]])[-1]
    return [] if a.t.startswith('Plain') else [f for f in experimental if f not in off]
def side(flags):
    def last(switch): return ([f.split('=', 1)[1].split(',') for f in flags if f.startswith(switch + '=')] or [[]])[-1]   # Chrome keeps the last
    on, off = last('--enable-blink-features'), last('--disable-blink-features')
    for f in flags:
        if not f.startswith('--'): sys.exit('bad flag ' + f)
    need = scenario.get('_always_off')
    if need and need not in off: return 'unfair'
    if a.t.startswith('Plain'): return 'plain'
    left = [f for f in experimental if f not in off]   # the real one turns on every experimental feature
    if any(f in left for f in on): return 'own' if len(left) == 1 else 'on' if len(left) == len(experimental) else 'some'
    return 'off' if not left else 'another proposal still on'

tests = []   # (name, base name, side, features on)
def expand(path): return [t for t in scenario if not t.startswith('_') and (t == path or t.startswith(path.rstrip('/') + '/'))]
for path in a.paths:
    if path.startswith('virtual/'):
        s = suites[path.split('/')[1]]
        found = [(f'virtual/{s["prefix"]}/{t}', t, side(s['args'] + a.additional_driver_flag), on_now(s['args'] + a.additional_driver_flag)) for b in s['bases'] for t in expand(b)]
    else: found = [(t, t, side(a.additional_driver_flag), on_now(a.additional_driver_flag)) for t in expand(path)]
    tests += [t for t in found if t not in tests]
wpt = os.path.basename(sys.argv[0]) == 'run_wpt_tests.py'
if wpt: tests = [t for t in tests if t[1].startswith('external/wpt/')]
def matches(name, line): return name.startswith(line[:-1]) if line.endswith('*') else name == line
for f in a.test_launcher_filter_file:   # only lists of what to leave out are used
    out = {x[1:] for x in open(f).read().splitlines()}; tests = [t for t in tests if t[0] not in out]
for f in a.inverted_test_launcher_filter_file:
    out = [x.split('#')[0].strip() for x in open(f).read().splitlines()]; tests = [t for t in tests if not any(x and matches(t[0], x) for x in out)]
if not tests and (wpt or a.test_launcher_filter_file) and not a.zero_tests_executed_ok: sys.exit('No tests to run.')
retries = a.num_retries if a.num_retries is not None else (3 if a.test_list or len(a.paths) < len(tests) else 0)
counts_file = os.environ['FAKE_SCENARIO'] + '.counts'
counts = json.load(open(counts_file)) if os.path.exists(counts_file) else {}

last = {}   # folder -> the browser there has run a test before
def attempt(name, base, sd, now, retry):
    if sd not in ('on', 'off', 'own', 'plain') + (('some',) if 'names' in scenario[base] else ()): sys.exit(f'{base}: wrong switches: {sd}')
    t = scenario[base]; spec = t.get(sd, t.get('off' if sd == 'plain' else 'on', 'PASS'))
    if isinstance(spec, dict): spec = spec.get(a.t, 'PASS')
    folder = os.path.dirname(name); before = last.get(folder) and not (a.iterations > 1 and a.restart_shell_between_tests != 'never') and not retry
    if before and sd in t.get('among', {}): spec = t['among'][sd]
    key = f'{a.t}|{base}|{sd}'; n = counts.get(key, 0); counts[key] = n + 1
    if spec.endswith('%'):
        rate = float(spec[:-1]) / 100; kind = 'FAIL' if int((n + 1) * rate) > int(n * rate) else 'PASS'
    else: seq = spec.split(); kind = seq[min(n, len(seq) - 1)]
    names = t.get('names', {}); printed = [f for f in names if f in now]
    if set(printed) != set(t.get('file', [])):
        kind = 'FAIL'; diff = [f'+{names[f]}' for f in printed if f not in t['file']] + [f'-{names[f]}' for f in t['file'] if f not in printed]
        file = os.path.join(a.results_directory or f'out/{a.t}', 'layout-test-results', os.path.splitext(name)[0] + '-diff.txt')
        os.makedirs(os.path.dirname(file), exist_ok=True); open(file, 'w').write('\n'.join(['--- expected', '+++ actual', '@@ -1 +1 @@', ' other'] + diff) + '\n')
    if kind == 'FAIL' and sd in t.get('prints', {}):   # what the test prints on that side
        file = os.path.join(a.results_directory or f'out/{a.t}', 'layout-test-results', os.path.splitext(name)[0] + t.get('to', '-actual.txt'))
        os.makedirs(os.path.dirname(file), exist_ok=True); open(file, 'w').write('\n'.join(t['prints'][sd]) + '\n')
    if kind == 'NOSCREEN':   # the browser didn't start: a crash with no place, and the reason only in the output
        kind = 'CRASH'; t = dict(t, site=None)
        print('12:00:00.000 1 The content_shell process crashed while starting (exit code -6): \n"b\'[1:1:ERROR:ozone_platform_x11.cc:259] Missing X server or $DISPLAY\\n[1:1:FATAL:web_test_browser_main_runner.cc:328] DCHECK failed\'"', file=sys.stderr)
    message = t.get('message', '[FAIL] it works'); message = message.get(sd, '') if isinstance(message, dict) else message
    last[folder] = kind not in ('LEAK', 'CRASH', 'TIMEOUT')
    if kind == 'LEAK' and before and sd in t.get('after', {}): t = dict(t, leaked=t['after'])
    failures = [] if kind == 'PASS' else [{'message': 'leak detected: ' + json.dumps(t.get('leaked', {}).get(sd, {'numberOfLiveNodes': [4, 9]}), separators=(',', ':'))}] if kind == 'LEAK' else [{'message': 'test timed out' if kind == 'TIMEOUT' else 'asserts failed'}]
    r = {'test_name': name, 'type': 'FAIL' if kind == 'LEAK' else kind, 'worker_number': len(counts) % a.child_processes, 'total_run_time': 0.25,
         'crash_site': None, 'retry_attempt': retry, 'expected_results': t.get('expected', 'PASS').split()}
    if failures: r['failures'] = failures
    if kind == 'CRASH' and t.get('site', 1):   # what the browser printed, read with Chromium's own pattern as it is in the tree now
        line = t.get('line', {}).get(sd, 12 if sd == 'plain' else 15)   # patch one adds three lines above the check
        m = re.search(pattern, f"[1:2:1230/1.5:FATAL:{t.get('site', 'content/foo.cc')}:{line}] {t.get('says', {}).get(sd, 'DCHECK failed: a == b (1 vs. 2).')}", re.M)
        if m: r['failure_reason'] = {'primary_error_message': f'{m[1]}: {m[2].strip()}'}
    if kind == 'FAIL': r['failure_reason'] = {'primary_error_message': f'{message} at 0x{n:012x} after {n} ms'}
    return r

history = []; tree = {}; bad = 0
runs = {t[0]: [] for t in tests}
for _ in range(a.iterations):
    for t in tests: runs[t[0]].append(attempt(*t, 0))
for t in tests:
    e = scenario[t[1]].get('expected', 'PASS').split()
    for k in range(retries):
        if runs[t[0]][-1]['type'] in e: break
        runs[t[0]].append(attempt(*t, k + 1))
    actual = [r['type'] for r in runs[t[0]]]; ok = [x in e for x in actual]
    item = {'expected': ' '.join(e), 'actual': ' '.join(actual)}
    if any(ok) and not all(ok): item['is_flaky'] = True
    if not ok[-1]: item['is_unexpected'] = True; bad += 1
    node = tree; parts = t[0].split('/')
    for x in parts[:-1]: node = node.setdefault(x, {})
    node[parts[-1]] = item; history += runs[t[0]]
out = os.path.join(a.results_directory or f'out/{a.t}', 'layout-test-results'); os.makedirs(out, exist_ok=True)
if wpt:
    for name, *_ in tests:
        node = tree
        for x in name.split('/'): node = node[x]
        def file(n, kind, end, content):
            parts = ['layout-test-results'] + ([f'retry_{n}'] if n else []) + [os.path.splitext(name)[0] + end]
            path = os.path.join(a.results_directory, *parts); os.makedirs(os.path.dirname(path), exist_ok=True); open(path, 'w').write(content)
            node.setdefault('artifacts', {}).setdefault(kind, []).append('/'.join(parts))
        kinds = []
        for n, r in enumerate(runs[name]):
            message = r.get('failures', [{}])[0].get('message', '')
            if message.startswith('leak'):
                kinds.append('CRASH'); file(n, 'crash_log', '-crash-log.txt', 'a message')
                file(n, 'leak_log', '-leak-log.txt', 'Some DOM objects are still alive:\n' + ''.join(f'  {snake(k[8:])}: Expected {v[0]}, got {v[1]}\n' for k, v in json.loads(message[15:]).items()))
            else:
                kinds.append(r['type'])
                if r['type'] == 'FAIL': file(n, 'actual_text', '-actual.txt', '[PASS] another\n' + r['failure_reason']['primary_error_message'] + '\n')
        node['actual'] = ' '.join(kinds)
if not os.environ.get('FAKE_NO_RESULTS'): json.dump({'tests': tree, 'interrupted': bool(os.environ.get('FAKE_INTERRUPTED'))}, open(os.path.join(out, 'full_results.json'), 'w'))
if a.write_run_histories_to and not wpt: json.dump({'version': 1, 'run_histories': history}, open(a.write_run_histories_to, 'w'))
json.dump(counts, open(counts_file, 'w'))
print(f'{len(tests) - bad} tests ran as expected, {bad} didn\'t:' if bad else f'All {len(tests)} tests ran as expected.')
# Like a test browser that hangs on exit: it still holds this run's output when the run is over.
if os.environ.get('FAKE_HUNG'):
    hung = subprocess.Popen([sys.executable, '-c', f'import time; time.sleep({float(os.environ["FAKE_HUNG"])})'], close_fds=False)
    with open(os.environ['FAKE_SCENARIO'] + '.hung', 'a') as f: f.write(f'{hung.pid}\n')
sys.stdout.flush(); sys.exit(bad)
