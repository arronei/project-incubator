#!/usr/bin/env python3
"""Joins the results of Chromium's two test runners, for Invoke-TestRunner in web-tests.ps1.

run_wpt_tests.py runs most of external/wpt in headless_shell through WebDriver, as Chromium's bots do; run_web_tests.py runs the
rest in content_shell. Both give full_results.json, but only the second writes every attempt to run_histories.json.

  webdriver-results.py ran WEB FILTER      lists the tests that the first runner ran, for the second one to leave out
  webdriver-results.py merge WEB RESULTS   adds the first runner's results and files to the second one's, and prints a summary

WEB and RESULTS are layout-test-results folders. Every test is in one of the two: whatever the first runner skipped, or
can't be named in a filter, is the second one's.
"""
import json, os, re, sys

FULL = 'full_results.json'; HISTORIES = 'run_histories.json'


def leaves(node, path=''):
    for name, value in node.items():
        if isinstance(value.get('actual'), str): yield path + name, value
        else: yield from leaves(value, f'{path}{name}/')


def read_full(folder):
    text = open(os.path.join(folder, FULL), encoding='utf-8').read()
    return json.loads(text[text.index('{'):text.rindex('}') + 1])


def ran(web):
    """The tests that ran there, by name. In a filter, * is a wildcard and # starts a comment."""
    return {name: r for name, r in leaves(read_full(web)['tests']) if set(r['actual'].split()) - {'SKIP'} and not re.search(r'[*#\\\s]', name)}


def text(web, path):
    try: return open(os.path.join(web, *path), encoding='utf-8', errors='replace').read()
    except OSError: return ''


def artifacts(result, attempt):
    """This attempt's files: kind -> path inside the results folder. The first attempt's are at the top, later ones in retry_<n>."""
    found = {}
    for kind, paths in result.get('artifacts', {}).items():
        for p in paths:
            parts = p.replace('\\', '/').split('/')[1:]   # without layout-test-results/
            m = re.fullmatch(r'retry_(\d+)', parts[0]) if parts else None
            if parts and (int(m[1]) if m else 0) == attempt: found[kind] = parts
    return found


def leaked(log):
    """'live_documents: Expected 1, got 2' is what content_shell calls "numberOfLiveDocuments":[1,2]."""
    return {'numberOf' + ''.join(w.capitalize() for w in name.split('_')): [int(a), int(b)]
            for name, a, b in re.findall(r'^\s+(\w+): Expected (-?\d+), got (-?\d+)', log, re.M)}


def first_difference(web, files):
    """What tells this failure from another: the first line that isn't expected, with its message, or else the first expected one that's missing."""
    lines = text(web, files.get('actual_text', ['-'])).splitlines(); wanted = text(web, files.get('expected_text', ['-'])).splitlines()
    for n, line in enumerate(lines):
        if not line.strip() or line in wanted or line.startswith(('[PASS]', 'This is a testharness.js-based test', 'All subtests passed', 'Found ')): continue
        return ' '.join([line.strip()] + [x.strip() for x in lines[n + 1:n + 2] if x.startswith(' ')])
    for line in wanted:
        if line.startswith('[') and line not in lines: return 'Missing: ' + line.strip()
    if 'actual_image' in files or 'image_diff' in files: return 'reference mismatch'
    return ' '.join(text(web, files.get('crash_log', ['-'])).split('\n')[:2]).strip() or 'failed without a message'


def attempts(web, name, result):
    """The result's attempts as run_web_tests.py writes them. A leak is a failure there and a crash here, so it's put right in the result too."""
    kinds = result['actual'].split(); history = []; n = -1
    for i, kind in enumerate(kinds):
        n += 1; files = artifacts(result, n)
        r = {'test_name': name, 'type': kind, 'runner': 'webdriver', 'expected_results': result['expected'].split(), 'retry_attempt': n, 'worker_number': None,
             'total_run_time': result.get('time', 0) if n == 0 else 0, 'crash_site': None}   # where it crashed isn't known, so it's never taken for another crash
        log = files.get('leak_log')
        if kind == 'CRASH' and log:
            counts = json.dumps(leaked(text(web, log)), separators=(',', ':'))
            kinds[i] = r['type'] = 'FAIL'; r['failures'] = [{'message': 'leak detected: ' + counts}]
            with open(os.path.join(web, *log), 'w', encoding='utf-8') as f: f.write(f'({counts})\n')
        elif kind == 'FAIL':
            message = first_difference(web, files); r['failures'] = [{'message': message}]; r['failure_reason'] = {'primary_error_message': message}
        elif kind in ('CRASH', 'TIMEOUT'): r['failures'] = [{'message': 'crashed' if kind == 'CRASH' else 'timed out'}]
        # This runner puts any message in a "crash log".
        if r['type'] != 'CRASH' and 'crash_log' in files:
            path = os.path.join(web, *files['crash_log'])
            if os.path.exists(path): os.replace(path, path.replace('-crash-log.txt', '-message.txt'))
        history.append(r)
    result['actual'] = ' '.join(kinds)
    return history


def merge(web, results):
    full = read_full(results); path = os.path.join(results, HISTORIES)
    histories = json.load(open(path, encoding='utf-8'))
    for name, result in ran(web).items():
        histories['run_histories'] += attempts(web, name, result)
        result.pop('artifacts', None); result['runner'] = 'webdriver'
        node = full['tests']; *folders, last = name.split('/')
        for f in folders: node = node.setdefault(f, {})
        if last in node: sys.exit(f'Both runners ran {name}')
        node[last] = result
    for folder, _, files in os.walk(web):
        for f in files:
            if folder == web: continue   # the runner's own files; tests are all in folders
            to = os.path.join(results, os.path.relpath(folder, web)); os.makedirs(to, exist_ok=True); os.replace(os.path.join(folder, f), os.path.join(to, f))
    for file, data in (path, histories), (os.path.join(results, FULL), full):
        with open(file, 'w', encoding='utf-8') as f: json.dump(data, f)
    done = [r for _, r in leaves(full['tests']) if set(r['actual'].split()) - {'SKIP'}]
    bad = sum(bool(r.get('is_unexpected') or r.get('is_flaky')) for r in done)
    print(f"{len(done) - bad} tests ran as expected, {bad} didn't:" if bad else f'All {len(done)} tests ran as expected.')


if __name__ == '__main__':
    what, web, to = sys.argv[1:]
    if what == 'ran':
        names = ran(web)
        with open(to, 'w', encoding='utf-8', newline='\n') as f: f.writelines(f'-{n}\n' for n in names)
        print(len(names))
    elif what == 'merge': merge(web, to)
    else: sys.exit(f'Unknown: {what}')
