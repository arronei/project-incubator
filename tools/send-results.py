#!/usr/bin/env python3
"""Send one patch's test results from a computer that tests to the results repo. GitHub publishes them from there
(daily/publish-results.ps1), so this computer needs no access to the proposal repos.

  send-results.py --family HTML --proposal toasts --gates toasts.json --patch toasts.patch --tested <commit>
                  --chromium <commit> --built-on Remote [--ran <time>] [--dry-run]

--gates     the checks that ran, as daily/gates.ps1 returns them: {"works": {"ok", "detail", "passed", "total", "items"}, ...}.
            Any of works, memory, regressions and performance. The security review is taken from patch.json, not from here.
--patch     the exact patch file that was built. Its version is worked out here, so results can't end up on another one.
--tested    the proposal repo's commit that the proposal's tests came from.
--ran       when the tests finished (default: when the gates file was last written).

The results repo's checkout is $INCUBATOR_RESULTS (default ~/incubator-results). Files are only ever added, one for each
run, so two computers never change the same file, and a push that's refused only needs the other's commit first.
A result that can't be pushed now stays committed here and goes out with the next one, or with: send-results.py --push
"""
import argparse, datetime, hashlib, json, os, re, subprocess, sys, time

CHECKS = ('works', 'memory', 'regressions', 'performance')
ITEM = ('test', 'status', 'expected', 'actual', 'reason', 'log')


def patch_version(path):
    """The same as Get-PatchVersion in daily/flaky.ps1."""
    text = open(path, encoding='utf-8-sig', errors='replace', newline='').read()
    lines = [l for l in re.split(r'\r\n|\r|\n', text)
             if re.match(r'diff --git |[+-]', l, re.I) and not re.match(r'(\+\+\+|---) ', l)]
    if not lines:
        sys.exit(f'{path} has no changes in it')
    return hashlib.sha256('\n'.join(lines).encode()).hexdigest()[:16]


def git(repo, *args, check=True):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f'git {" ".join(args)} failed: {r.stderr.strip()}')
    return r


def push(repo):
    for wait in (0, 5, 20, 60, 180):
        time.sleep(wait)
        if git(repo, 'pull', '-q', '--rebase', 'origin', 'main', check=False).returncode:
            git(repo, 'rebase', '--abort', check=False)
            continue
        if not git(repo, 'push', '-q', 'origin', 'HEAD:main', check=False).returncode:
            print('sent')
            return
    sys.exit("Couldn't push. The result is kept here and goes out with the next one.")


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('--family', choices=('HTML', 'CSS', 'JavaScript'))
    for x in ('proposal', 'gates', 'patch', 'tested', 'chromium', 'ran'):
        a.add_argument('--' + x)
    a.add_argument('--built-on', choices=('Cloud', 'Remote'), default=os.environ.get('INCUBATOR_BUILT_ON'))
    a.add_argument('--dry-run', action='store_true', help='write the file, but commit and push nothing')
    a.add_argument('--push', action='store_true', help='only push what waits here')
    o = a.parse_args()
    repo = os.path.expanduser(os.environ.get('INCUBATOR_RESULTS', '~/incubator-results'))
    if o.push:
        return push(repo)
    missing = [x for x in ('family', 'proposal', 'gates', 'patch', 'tested', 'chromium', 'built_on') if not getattr(o, x)]
    if missing:
        a.error('missing: ' + ', '.join(missing))
    for x in ('tested', 'chromium'):
        if not re.fullmatch('[0-9a-f]{40}', getattr(o, x)):
            a.error(f'--{x} needs a full 40-character commit')
    given = json.load(open(o.gates, encoding='utf-8-sig'))
    gates = {}
    for k in CHECKS:
        if not given.get(k):
            continue
        g = given[k]
        gates[k] = {x: g[x] for x in ('ok', 'detail', 'minutes', 'passed', 'total', 'summary') if g.get(x) is not None}
        gates[k].setdefault('ok', None)
        gates[k]['items'] = [{x: i.get(x) for x in ITEM} for i in g.get('items') or []]
    if not gates:
        sys.exit(f'{o.gates} has no checks in it')
    utc = datetime.timezone.utc
    if o.ran:
        ran = datetime.datetime.fromisoformat(o.ran.replace('Z', '+00:00'))
        if not ran.tzinfo:
            a.error('--ran needs a time zone, such as 2026-12-26T14:00:00Z')
        ran = ran.astimezone(utc)
    else:
        ran = datetime.datetime.fromtimestamp(os.path.getmtime(o.gates), utc)
    result = {'format': 1, 'family': o.family, 'proposal': o.proposal, 'built_on': o.built_on,
              'ran': ran.strftime('%Y-%m-%dT%H:%M:%SZ'), 'chromium_revision': o.chromium, 'tested': o.tested,
              'patch_version': patch_version(o.patch), 'gates': gates}
    text = json.dumps(result, indent=1, ensure_ascii=False) + '\n'
    # Results are public. A path in a log would show the computer's user name.
    text = text.replace(os.path.expanduser('~'), '~')
    path = f'results/{o.family}/{o.proposal}/{ran:%Y%m%dT%H%M%SZ}-{o.built_on}-{"-".join(gates)}.json'
    full = os.path.join(repo, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    if os.path.exists(full) and open(full, encoding='utf-8').read() != text:
        sys.exit(f'{path} is already there with other results')
    with open(full, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)
    print(path)
    if o.dry_run:
        return
    git(repo, 'add', path)
    if git(repo, 'diff', '--cached', '--quiet', check=False).returncode:
        git(repo, 'commit', '-q', '-m', f'{o.proposal}: {", ".join(gates)}')
    push(repo)


main()
