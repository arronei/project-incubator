#!/usr/bin/env python3
"""Archives a proposal: one that's no longer relevant, turned out not to be a good idea, or was replaced by a better one.

  python3 tools/archive-proposal.py <proposal> --repo <proposal repo> --reason "Why." [--replaced-by <proposal or URL>] [--push]

Run it on a checkout of the proposal repo's main with nothing uncommitted. It makes one commit that:
- moves the proposal from _data/proposals.yml to _data/archived.json, with the date, the reason and its last commit.
  The home page shows that list as cards in its closed Archived section, the archive page shows it too, and Web Platform Incubator's scripts leave everything in it alone (daily/archived.ps1).
- takes it out of the tables in README.md and tests/README.md,
- marks its README, patch pages and spec as archived, and builds the spec again (needs Bikeshed).
The folder stays where it is, so links keep working. Without --push, check the commit and push it yourself.
Nothing is written until every edit has been worked out, so a proposal the tool can't handle leaves the checkout as it was.
"""
import argparse, datetime, json, re, subprocess, sys
from pathlib import Path


def stop(message):
    sys.exit(f'archive-proposal: {message}')


def git(repo, *args, check=True):
    run = subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True, encoding='utf-8')
    if check and run.returncode:
        stop(f"git {' '.join(args)} failed: {run.stderr.strip()}")
    return run.stdout.strip()


def pacific_today():
    try:
        from zoneinfo import ZoneInfo
        return datetime.datetime.now(ZoneInfo('America/Los_Angeles')).date()
    except Exception:  # Windows without the tzdata package
        return datetime.date.today()


def read(path):
    return path.read_bytes().decode('utf-8').replace('\r\n', '\n')


def indent(line):
    return len(line) - len(line.lstrip(' '))


def block_end(lines, start):
    """The line after the YAML list item that starts at lines[start]."""
    end = start + 1
    while end < len(lines) and (not lines[end].strip() or indent(lines[end]) > indent(lines[start])):
        end += 1
    while not lines[end - 1].strip():
        end -= 1
    return end


def field(lines, name):
    """A field of a list item in proposals.yml: on its own line, or folded (>-) over the next ones."""
    for i, line in enumerate(lines):
        m = re.match(rf'^(\s*(?:- )?){name}:\s*(.*)$', line)
        if not m:
            continue
        if m[2] not in ('>-', '>', '|', '|-'):
            return re.sub(r'''^(['"])(.*)\1$''', r'\2', m[2].strip())
        text = []
        for more in lines[i + 1:]:
            if more.strip() and indent(more) <= len(m[1]):
                break
            text.append(more.strip())
        return ' '.join(t for t in text if t)
    return None


def parts(entry):
    """The smaller proposals in one that is a folder of them. Their links are on its card."""
    found = []
    for i, line in enumerate(entry):
        if line.strip() == 'parts:':
            for more in entry[i + 1:]:
                if more.strip() and indent(more) <= indent(line):
                    break
                m = re.match(r'^\s*(- )?(name|folder): *(.*)$', more)
                if m and m[1]:
                    found.append({})
                if m:
                    found[-1][m[2]] = re.sub(r'''^(['"])(.*)\1$''', r'\2', m[3].strip())
    return found


def find_entry(lines, folder):
    """(start, end, version) of the proposal's item in proposals.yml. version: it's an item in another one's `more` list."""
    for i, line in enumerate(lines):
        m = re.match(r'^(\s+)folder:\s*(\S+)\s*$', line)
        if not m or m[2] != folder:
            continue
        start = i
        while not re.match(r'^\s*- ', lines[start]):
            start -= 1
        if indent(lines[start]) == 4:
            return start, block_end(lines, start), False
        above = start - 1
        while indent(lines[above]) >= indent(lines[start]):
            above -= 1
        if lines[above].strip() == 'more:':
            return start, block_end(lines, start), True
        stop(f'{folder} is one part of a larger proposal; only whole proposals can be archived')
    return None


def remove_entry(text, folder):
    """Takes the proposal out of proposals.yml. Returns the new text, its name, its sentence, its group and its parts."""
    lines = text.split('\n')
    found = find_entry(lines, folder)
    if not found:
        stop(f'{folder} is not in _data/proposals.yml')
    start, end, version = found
    entry = lines[start:end]
    group_at = max(i for i in range(start) if lines[i].startswith('- group:'))
    group = lines[group_at].split(':', 1)[1].strip()
    if version:
        above = start - 1
        while indent(lines[above]) > 4 or not lines[above].startswith('    - '):
            above -= 1
        parent = lines[above:block_end(lines, above)]
        name = f"{field(parent, 'name')}, {field(entry, 'name').lower()}"
        sentence = field(entry, 'text') or field(parent, 'text')
        if lines[start - 1].strip() == 'more:' and (end == len(lines) or indent(lines[end]) < indent(entry[0]) or not lines[end].strip()):
            start -= 1  # it was the only one
    else:
        if any(line.strip() == 'more:' for line in entry):
            stop(f'{folder} has other versions on its card. Archive those first, or give them an entry of their own in '
                 '_data/proposals.yml, README.md and tests/README.md')
        name, sentence = field(entry, 'name'), field(entry, 'text')
    del lines[start:end]
    # A group with nothing left in it goes too.
    after = next((i for i in range(group_at + 1, len(lines)) if lines[i].startswith('- group:')), len(lines))
    if not any(line.startswith('    - ') for line in lines[group_at:after]):
        del lines[group_at:after]
    return '\n'.join(lines).rstrip('\n') + '\n', name, sentence, group, parts(entry)


def remove_row(text, folder, prefix=''):
    """Takes the proposal out of a page's tables: its rows, or its link in the row of the proposal it's a version of."""
    lines = text.split('\n')
    link = re.escape(f'{prefix}{folder}/')
    rows = [i for i, l in enumerate(lines) if re.match(rf'^\| \[[^\]]*\]\({link}[^)]*\)', l)]  # also the parts of a proposal made of smaller ones
    if not rows:
        new, count = re.subn(rf' \(\[[^\]]*\]\({link}\)\)', '', text)
        return new, count
    for i in reversed(rows):
        del lines[i]
        # A table with no rows left goes, with its heading and its link in the page's own menu.
        if lines[i - 1].startswith('| ---') and not (i < len(lines) and lines[i].startswith('|')):
            top = i - 1
            while top and not lines[top].startswith('#'):
                top -= 1
            if all(not l.strip() or l.startswith('|') for l in lines[top + 1:i]):
                title = lines[top].lstrip('# ')
                anchor = re.sub(r'[^\w\- ]', '', title.lower()).replace(' ', '-')
                bottom = i
                while bottom < len(lines) and not lines[bottom].strip():
                    bottom += 1
                del lines[top:bottom]
                item = re.escape(f'[{title}](#{anchor})')
                lines = [re.sub(rf' · {item}|{item} · ', '', l) for l in lines]
    return '\n'.join(lines), len(rows)


def after_title(text, note):
    lines = text.split('\n')
    at = next(i for i, l in enumerate(lines) if l.startswith('# '))
    return '\n'.join(lines[:at + 1] + ['', note] + lines[at + 1:])


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('proposal', help="the proposal's folder, such as relation-attribute")
    p.add_argument('--repo', type=Path, default=Path('.'))
    p.add_argument('--reason', required=True, help='why, in a sentence or two; `code` and [links](https://…) work')
    p.add_argument('--replaced-by', metavar='PROPOSAL_OR_URL')
    p.add_argument('--date', type=datetime.date.fromisoformat, default=None, help='YYYY-MM-DD; today, Pacific time, if left out')
    p.add_argument('--bikeshed', default='bikeshed', help='the command that runs Bikeshed')
    p.add_argument('--push', action='store_true', help='push the commit to main')
    a = p.parse_args()
    repo, folder, date = a.repo.resolve(), a.proposal.strip('/\\'), a.date or pacific_today()
    reason = ' '.join(a.reason.split())
    if not reason:
        stop('give a reason')
    if reason[-1] not in '.!?':
        reason += '.'
    here = repo / folder
    data = repo / '_data/archived.json'
    if not data.exists():
        stop(f'{repo} is not a proposal repo: it has no _data/archived.json')
    if not re.fullmatch(r'[a-z0-9][a-z0-9-]*', folder) or not (here / 'README.md').exists():
        stop(f'there is no proposal {folder} in {repo}')
    if git(repo, 'status', '--porcelain'):
        stop(f'{repo} has uncommitted changes')
    if git(repo, 'rev-parse', '--is-shallow-repository') == 'true':
        stop(f'{repo} is a shallow clone, so its last commit can\'t be found: run git fetch --unshallow')
    if a.push:
        if git(repo, 'branch', '--show-current') != 'main':
            stop('--push needs the main branch checked out')
        git(repo, 'pull', '-q', '--rebase')
    archived = json.loads(read(data))
    if any(e['folder'] == folder for e in archived):
        stop(f'{folder} is already archived')
    gone = {e['folder'] for e in archived}
    users = [m.parent.parent.name for m in sorted(repo.glob('*/patch/patch.json'))
             if m.parent.parent.name not in gone and folder in (json.loads(read(m)).get('depends_on') or [])]
    if users:
        stop(f"the patch of {', '.join(users)} builds on {folder}'s: change that first, or it can't be built anymore")
    site = 'https://github.com/arronei/' + re.sub(r'\.git$', '', git(repo, 'remote', 'get-url', 'origin').rstrip('/').split('/')[-1])
    commit = git(repo, 'log', '-1', '--format=%H', '--', folder)
    day = f'{date:%B} {date.day}, {date.year}'
    changes = {}

    # Work out every edit first.
    before = read(repo / '_data/proposals.yml')
    listed, name, sentence, group, smaller = remove_entry(before, folder)
    changes[repo / '_data/proposals.yml'] = listed
    replaced = None
    if a.replaced_by:
        if '://' in a.replaced_by:
            replaced = {'name': a.replaced_by, 'url': a.replaced_by}
        else:
            other = a.replaced_by.strip('/\\')
            spot = other != folder and find_entry(before.split('\n'), other)
            if not spot:
                stop(f'--replaced-by {other} is not a proposal in _data/proposals.yml')
            title = field(before.split('\n')[spot[0]:spot[1]], 'name')
            if spot[2]:
                title = remove_entry(before, other)[1]
            replaced = {'name': title, 'url': f'{other}/'}
    entry = {'folder': folder, 'name': name, 'text': sentence, 'group': group, 'archived': date.isoformat(), 'reason': reason}
    if smaller:
        entry['parts'] = smaller
    if replaced:
        entry['replaced_by'] = replaced
    entry['commit'] = commit
    changes[data] = json.dumps(archived + [entry], indent=2, ensure_ascii=False) + '\n'

    for page, prefix in (repo / 'README.md', ''), (repo / 'tests/README.md', '../'):
        text, count = remove_row(read(page), folder, prefix)
        if not count and page.parent == repo:
            stop(f'{folder} has no row in README.md')
        changes[page] = text

    last = f'{site}/tree/{commit}/{folder}'

    def note(up, spec=False):
        """The words that say it's archived, for a page `up` from the repo's root."""
        by = ''
        if replaced:
            url = replaced['url'] if '://' in replaced['url'] else up + replaced['url'] + ('spec/' if spec and (repo / replaced['url'] / 'spec').is_dir() else '')
            by = f" It was replaced by [{replaced['name']}]({url})." if replaced['name'] != url else f' It was replaced by [{url}]({url}).'
        return reason + by

    patch = ', and its patch is no longer built or tested' if (here / 'patch').is_dir() else ''
    text = read(here / 'README.md')
    line = (f'**Archived on {day}.** {note("../")} Nothing here is updated anymore{patch}. '
            f'The [last version]({last}) is from commit `{commit[:10]}`. [Other archived proposals](../archive/)')
    text, count = re.subn(r'^\*\*Stage [^\n]*(?:\n(?!\n)[^\n]*)*', lambda _: line, text, count=1, flags=re.M)
    changes[here / 'README.md'] = text if count else after_title(text, line)

    for page in here / 'patch/README.md', here / 'patch/RESULTS.md':
        if page.exists():
            text = after_title(read(page), f'**The proposal was archived on {day}**, so this patch is no longer built, tested or updated. '
                               'What this page says is the last state that was recorded. [Why it was archived](../)')
            changes[page] = text.replace('\nWeb Platform Incubator (WPI) updates the patch every day so that it still applies to the latest Chromium.', '')

    specs = sorted(here.glob('spec/index.bs')) + sorted(here.glob('*/spec/index.bs'))
    for spec in specs:
        up = '../' * len(spec.parent.relative_to(repo).parts)
        text = read(spec)
        m = re.match(r'\s*<pre class=[\'"]?metadata[\'"]?>\n(.*?)</pre>', text, re.S)
        if not m or not re.search(r'^Status: ', m[1], re.M):
            stop(f'{spec} has no metadata this tool can read')
        if re.search(r'^(Warning|Custom Warning|Work Status)', m[1], re.M):
            stop(f'{spec} already has a warning in its metadata: take it out first')
        # Bikeshed has no "archived" status of its own: Work Status records it, the warning says it at the top of the
        # page, and LONGSTATUS is what the line under the title says in place of "Living Document".
        head = re.sub(r'^(Status: [^\n]*)$', lambda s: '\n'.join([
            s[1], 'Work Status: abandoned', 'Text Macro: LONGSTATUS Archived Proposal', 'Warning: custom',
            'Custom Warning Title: This proposal is archived',
            f'Custom Warning Text: **It was archived on {day}, and it is no longer worked on.** {note(up, True)} Do not implement it. '
            f'This is its last version, from commit [{commit[:10]}]({last}). See the [other archived proposals]({up}archive/).']), m[1], count=1, flags=re.M)
        changes[spec] = text[:m.start(1)] + head + text[m.end(1):]

    if specs:
        try:
            subprocess.run([a.bikeshed, '--version'], capture_output=True)
        except OSError:
            stop('Bikeshed is not installed: pip install bikeshed && bikeshed update')

    # Now write.
    for path, text in changes.items():
        path.write_bytes(text.encode('utf-8'))
    for spec in specs:
        run = subprocess.run([a.bikeshed, '--die-on=fatal', 'spec', str(spec), str(spec.with_name('index.html'))], capture_output=True, text=True, encoding='utf-8')
        if run.returncode:
            git(repo, 'checkout', '-q', '--', '.')
            stop(f'Bikeshed could not build {spec}, so nothing was changed:\n{run.stdout[-1500:]}{run.stderr[-1500:]}')
    git(repo, 'add', '-A')
    # The trailer keeps the spec edit from counting as a design change if the proposal comes back (daily/run.ps1).
    git(repo, 'commit', '-q', '-m', f'Archive {folder}', '-m', reason, '-m', 'No-Design-Change: true')
    if a.push:
        git(repo, 'push', '-q', 'origin', 'HEAD:main')
    print(f"Archived {name} ({folder}), last version {commit[:10]}. {'Pushed.' if a.push else 'Committed, not pushed.'}")

    others = [l for l in git(repo, 'grep', '-l', '-E', rf'(^|[^a-z-]){folder}/', '--', '*.md', '*.bs', '*.yml', '*.html', '*.mjs', check=False).split('\n')
              if l and not l.startswith((f'{folder}/', 'archive/')) and not l.endswith('spec/index.html')]
    if others:
        print('These pages still mention it. The links work, but check that the words still fit:\n  ' + '\n  '.join(others))


if __name__ == '__main__':
    main()
