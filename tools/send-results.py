#!/usr/bin/env python3
"""Send one patch's test results from a computer that tests to the results repo. GitHub publishes them from there
(daily/publish-results.ps1), so this computer needs no access to the proposal repos.

  send-results.py --family HTML --proposal toasts --gates toasts.json --patch toasts.patch --tested <commit>
                  --chromium <commit> --built-on linux-1 [--ran <time>] [--dry-run]

--gates     the checks that ran, as daily/gates.ps1 returns them: {"works": {"ok", "detail", "passed", "total", "items"}, ...}.
            Any of works, memory, regressions and performance. The security review is taken from patch.json, not from here.
--patch     the exact patch file that was built. Its version is worked out here, so results can't end up on another one.
--tested    the proposal repo's commit that the proposal's tests came from.
--built-on  a neutral label for this computer, linux-1 or linux-2, because the results are public.
--ran       when the tests finished (default: what the checks say, or else when the gates file was last written). Repeating a
            run's unsteady tests is no new run: then it's still the run's time, with --repeated, the time of the repeats.

The results repo's checkout is $INCUBATOR_RESULTS (default ~/incubator-results). Files are only ever added, one for each
run, so two computers never change the same file, and a push that's refused only needs the other's commit first.
The clone is made once, with a key that can write to that repo and no other, and GitHub's host keys from
https://api.github.com/meta in ~/.ssh/known_hosts.github (the ssh command goes on one line):

  git clone -c core.sshCommand="ssh -i ~/.ssh/incubator-results -o IdentitiesOnly=yes -o IdentityAgent=none
    -o UserKnownHostsFile=~/.ssh/known_hosts.github -o StrictHostKeyChecking=yes" \
    git@github.com:arronei/incubator-results.git ~/incubator-results

The results repo is private, but what's published comes from it. tools/send-results.local.json, which git ignores, lists what must never get there:
{"private": ["the computer's name", "its network name and addresses", "its folders"]}. Nothing is sent without that file, or
if a result or a commit has one of them, the computer's name or the home folder in it. Home folder paths are first cut to ~.

A result that can't be pushed now stays committed here (exit code 3) and goes out with the next one, or with: send-results.py --push

  send-results.py --add <path> ... --message <text>

sends files that daily/send.ps1 wrote in the checkout: the run's status, the records of the attempts and so on. The same rules
hold: home folder paths are cut to ~, and a file with a private name in it is left out. With $INCUBATOR_SEND=trial, results go
into the trial folder, which nothing publishes from.
"""
import argparse, datetime, hashlib, json, os, re, socket, subprocess, sys, time

CHECKS = ('works', 'memory', 'regressions', 'performance')
NAME = {'NAME': 'Arron Eicholz', 'EMAIL': '4141737+arronei@users.noreply.github.com'}
KINDS = ('status', 'attempts', 'confirmed', 'regressions')
ITEM = ('test', 'status', 'expected', 'actual', 'reason', 'log', 'features')


def patch_version(path):
    """The same as Get-PatchVersion in daily/flaky.ps1."""
    text = open(path, encoding='utf-8-sig', errors='replace', newline='').read()
    lines = [l for l in re.split(r'\r\n|\r|\n', text)
             if re.match(r'diff --git |[+-]', l, re.I) and not re.match(r'(\+\+\+|---) ', l)]
    if not lines:
        sys.exit(f'{path} has no changes in it')
    # The project's new name doesn't make another version (Get-OldName there).
    text = re.sub(r'Web Platform Incubator|(?<![A-Za-z0-9_])WPI(?![A-Za-z0-9_])', 'Project Incubator', '\n'.join(lines))
    text = re.sub(r'Web Platform([ \t]*"?\r?\n[+ -]?[ \t]*(?://+|#|\*|")?[ \t]*)Incubator', r'Project\1Incubator', text)
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def private():
    """What must not be sent, in lower case."""
    path = os.environ.get('INCUBATOR_PRIVATE') or os.path.join(os.path.dirname(os.path.abspath(__file__)), 'send-results.local.json')
    try:
        listed = json.load(open(path, encoding='utf-8-sig'))['private']
    except (OSError, ValueError, KeyError, TypeError) as e:
        sys.exit(f'Nothing sent: {path} must list the names to keep private ({e!r})')
    if not isinstance(listed, list) or not listed or not all(isinstance(x, str) and x.strip() for x in listed):
        sys.exit(f'Nothing sent: "private" in {path} must be a list of names')
    host = socket.gethostname()
    # A very short computer name would be found inside ordinary words; the list has to name it in full.
    return [x.strip().lower() for x in [*listed, os.path.expanduser('~'), *([host] if len(host) > 5 else [])]]


def find_private(text):
    text = text.lower()
    plain = re.sub(r'\\(u[0-9a-f]{4}|.)', ' ', text)  # JSON's \n and such
    # A Windows folder can be written with \, with / or, in JSON, with \\.
    slashes = lambda s: re.sub(r'[\\/]+', '/', s)
    same = slashes(text)
    return [x for x in private() if x in text or x in plain or slashes(x) in same]


def cut_home(text):
    """The home folder as ~, however its slashes are written."""
    home = os.path.expanduser('~')
    if '\\' not in home:
        return text.replace(home, '~')
    return re.sub(r'[\\/]+'.join(map(re.escape, re.split(r'[\\/]+', home))), '~', text, flags=re.I)


def refuse_private(text, what):
    found = find_private(text)
    if found:
        sys.exit(f'Nothing sent: {what} has {", ".join(found)} in it, which must stay private')


def git(repo, *args, check=True):
    # Never git's own guess, which has the user's and the computer's name in it.
    me = {f'GIT_{who}_{k}': v for who in ('AUTHOR', 'COMMITTER') for k, v in NAME.items()}
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, text=True, errors='replace', env={**os.environ, **me})
    if check and r.returncode:
        sys.exit(f'git {" ".join(args)} failed: {r.stderr.strip()}')
    return r


def push(repo):
    for wait in (0, 5, 20, 60, 180):
        time.sleep(wait)
        if git(repo, 'pull', '-q', '--rebase', 'origin', 'main', check=False).returncode:
            git(repo, 'rebase', '--abort', check=False)
            continue
        # Git's own author lines, without the identity that every commit here has: a computer can have the same name as
        # that public address. In messages and files, the address isn't left out.
        who = git(repo, 'log', '--format=%an <%ae>%n%cn <%ce>', 'origin/main..HEAD').stdout.splitlines()
        who = [x for x in who if x != f"{NAME['NAME']} <{NAME['EMAIL']}>"]
        refuse_private('\n'.join(who) + '\n' + git(repo, 'log', '-p', '--format=%H%n%B', 'origin/main..HEAD').stdout, 'a commit that waits here')
        if not git(repo, 'push', '-q', 'origin', 'HEAD:main', check=False).returncode:
            print('sent')
            return
    print("Couldn't push. It's kept here and goes out with the next one.")
    sys.exit(3)


def add(repo, paths, message):
    good = []
    for p in paths:
        kind = p.removeprefix('trial/').split('/')[0]
        if kind not in KINDS or '..' in p.split('/'):
            sys.exit(f"Nothing sent: {p} isn't one of the folders {', '.join(KINDS)}")
        if not os.path.exists(os.path.join(repo, p)) and not git(repo, 'ls-files', '--', p).stdout:
            continue
        for line in git(repo, '-c', 'core.quotePath=false', 'status', '--porcelain', '-uall', '--', p).stdout.splitlines():
            name = line[3:].strip('"')
            full = os.path.join(repo, name)
            if os.path.isfile(full):
                text = open(full, encoding='utf-8').read()
                cut = cut_home(text)
                found = find_private(name + '\n' + cut)
                if found:
                    print(f'left out: {name} has {", ".join(found)} in it, which must stay private')
                    continue
                if cut != text:
                    with open(full, 'w', encoding='utf-8', newline='\n') as f:
                        f.write(cut)
            good.append(name)
    refuse_private(message, 'the message')
    if good:
        subprocess.run(['git', '-C', repo, 'add', '-A', '--pathspec-from-file=-', '--pathspec-file-nul'],
                       input='\0'.join(good), text=True, check=True)
        git(repo, 'commit', '-q', '-m', message)
    push(repo)


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('--family', choices=('HTML', 'CSS', 'JavaScript'))
    for x in ('proposal', 'gates', 'patch', 'tested', 'chromium', 'ran'):
        a.add_argument('--' + x)
    a.add_argument('--built-on', choices=('linux-1', 'linux-2'), default=os.environ.get('INCUBATOR_BUILT_ON'))
    a.add_argument('--repeated', metavar='TIME', help='when unsteady tests of this run were repeated, after it was sent')
    a.add_argument('--corrects', metavar='WHY', help="this result is a correction of the one with exactly this --ran time, which was wrong because of WHY (one sentence, shown on the page)")
    a.add_argument('--dry-run', action='store_true', help='write the file, but commit and push nothing')
    a.add_argument('--add', nargs='+', metavar='PATH', help='send these files of the checkout, written by daily/send.ps1')
    a.add_argument('--message', default='Status', help='the commit message for --add')
    a.add_argument('--push', action='store_true', help='only push what waits here')
    o = a.parse_args()
    repo = os.path.expanduser(os.environ.get('INCUBATOR_RESULTS', '~/incubator-results'))
    if o.push:
        return push(repo)
    if o.add:
        return add(repo, o.add, o.message)
    missing = [x for x in ('family', 'proposal', 'gates', 'patch', 'tested', 'chromium', 'built_on') if not getattr(o, x)]
    if missing:
        a.error('missing: ' + ', '.join(missing))
    for x in ('tested', 'chromium'):
        if not re.fullmatch('[0-9a-f]{40}', getattr(o, x)):
            a.error(f'--{x} needs a full 40-character commit')
    if o.repeated and not o.ran:
        a.error('--repeated needs --ran: the time of the run whose tests were repeated')
    if o.corrects is not None and (not o.ran or not o.corrects.strip()):
        a.error("--corrects needs a reason, and --ran: the time of the result that it corrects")
    given = json.load(open(o.gates, encoding='utf-8-sig'))
    gates = {}
    for k in CHECKS:
        if not given.get(k):
            continue
        g = given[k]
        gates[k] = {x: g[x] for x in ('ok', 'detail', 'minutes', 'passed', 'total', 'summary', 'suites', 'chromium_fixes') if g.get(x) is not None}
        gates[k].setdefault('ok', None)
        gates[k]['items'] = [{x: i.get(x) for x in ITEM if x != 'features' or i.get(x)} for i in g.get('items') or []]
    if not gates:
        sys.exit(f'{o.gates} has no checks in it')
    utc = datetime.timezone.utc
    def parse(text, what):
        t = datetime.datetime.fromisoformat(text.replace('Z', '+00:00'))
        if not t.tzinfo:
            a.error(f'{what} needs a time zone, such as 2026-12-26T14:00:00Z')
        return t.astimezone(utc)
    times = [given[k]['ran'] for k in gates if given[k].get('ran')]
    if o.ran:
        ran = parse(o.ran, '--ran')
    elif len(times) == len(gates):
        ran = max(parse(t, 'ran in the gates file') for t in times)
    else:
        ran = datetime.datetime.fromtimestamp(os.path.getmtime(o.gates), utc)
    result = {'format': 1, 'family': o.family, 'proposal': o.proposal, 'built_on': o.built_on,
              'ran': ran.strftime('%Y-%m-%dT%H:%M:%SZ'), 'chromium_revision': o.chromium, 'tested': o.tested,
              'patch_version': patch_version(o.patch), 'gates': gates}
    judged = parse(o.repeated, '--repeated') if o.repeated else None
    if judged:
        result['judged'] = judged.strftime('%Y-%m-%dT%H:%M:%SZ')
    if o.corrects:
        result['corrects'] = o.corrects.strip()
    text = json.dumps(result, indent=1, ensure_ascii=False) + '\n'
    text = cut_home(text)
    path = f'{"trial/" if os.environ.get("INCUBATOR_SEND") == "trial" else ""}results/{o.family}/{o.proposal}/{ran:%Y%m%dT%H%M%SZ}-{o.built_on}-{"-".join(gates)}{"-corrected" if o.corrects else ""}{f"-repeated-{judged:%Y%m%dT%H%M%SZ}" if judged else ""}.json'
    refuse_private(path + '\n' + text, 'the result')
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
