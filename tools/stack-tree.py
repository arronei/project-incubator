#!/usr/bin/env python3
"""Put a stack of patches in a Chromium checkout, writing only the files whose contents change.

Chromium's build tool (siso) goes by file times: a file written again with the same contents recompiles everything that
includes it. Going back to main and applying every patch again does that to element.h, css_selector.h and the rest, so
one dropped patch cost a rebuild of most of Blink. This script stacks the patches in a scratch worktree instead, makes
one commit of the result, and moves the checkout from the commit it's on straight to that one.

From Chromium's src folder:

  stack-tree.py make --base main [--absent proposal ...] [--local tree.diff ...] a.patch b.patch ...
      Stack the patches, in the order given, on --base. Prints the commit, also kept as refs/incubator/next. The
      checkout isn't touched. --absent leaves one of the listed patches out of the build: only its entries in the shared
      name lists (NAME_LISTS) go in, so those lists don't change. --local adds a diff from config/local-tree.
      The corrected Chromium tests in config/test-tree and the fixes for Chromium's own bugs in config/chromium-fixes always go in;
      one that doesn't apply any more is left out. --no-fixes leaves the fixes for Chromium's bugs out.
      The commit's message names the fixes in it, with a hash of each.
  stack-tree.py cost [commit]
      What moving the checkout to that commit (default refs/incubator/next) recompiles, about, and which files cause it.
  stack-tree.py switch [commit]
      Move the checkout there. Stops if the checkout has uncommitted changes.
  stack-tree.py rebase --base main [--needs other.patch ...] a.patch
      Move one patch to a new base, on its own. Prints its commit; the checkout isn't touched. --needs names a patch it
      builds on, which becomes its parent. A chrome://flags switch written before add-switch.py listed it in
      flag-never-expire-list.json gets that entry.
  stack-tree.py who file:line ...
      Which proposals' patches wrote those lines of the last stack, for compile errors. Upstream lines name nobody.
  stack-tree.py built --base main a.patch b.patch ...
      Remember these patches as the last ones that built on that Chromium.
  stack-tree.py last-built --base main <proposal>
      Print the path of the version of a proposal's patch that last built on that Chromium, to use while its new
      version doesn't build.

The patches are applied by apply-patches.py, unchanged, and stay ordinary patches that each apply alone.
"""
import argparse
import collections
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
NEXT = 'refs/incubator/next'
TEST_FIXES = os.path.join(HERE, '..', 'config', 'test-tree')
BUG_FIXES = os.path.join(HERE, '..', 'config', 'chromium-fixes')
WEB_TESTS, TEST_BROWSER = 'third_party/blink/web_tests/', 'content/test/'
STACK = 'refs/incubator/stack'   # the last stack, one commit per patch, holding only the files they touch
CORE = 'third_party/blink/renderer/core/'
BLINK = 'third_party/blink/renderer/'

# Lists of plain names. An entry nothing uses does no harm, so a left-out patch's entries can stay, and the header
# generated from the list doesn't change. Lists whose entries need code (css_properties.json5, html_tag_names.json5,
# computed_style_extra_fields.json5, any .h) aren't here: without the patch's code they don't compile.
NAME_LISTS = {
    BLINK + 'platform/runtime_enabled_features.json5': [
        BLINK + 'platform/runtime_enabled_features.h', 'third_party/blink/public/common/features_generated.h'],
    CORE + 'html/html_attribute_names.json5': [CORE + 'html_names.h'],
    CORE + 'css/css_value_keywords.json5': [CORE + 'css_value_keywords.h'],
    CORE + 'html/keywords.json5': [CORE + 'keywords.h'],
    CORE + 'events/event_type_names.json5': [CORE + 'event_type_names.h'],
    CORE + 'css/media_feature_names.json5': [CORE + 'css/media_feature_names.h'],
    CORE + 'html/shadow/shadow_element_names.json5': [CORE + 'html/shadow/shadow_element_names.h'],
}
# Other lists that headers are generated from, for the cost estimate.
GENERATED = {
    **NAME_LISTS,
    CORE + 'html/html_tag_names.json5': [
        CORE + 'html_names.h', CORE + 'element_type_enum.h', CORE + 'html_element_type_helpers.h'],
    CORE + 'css/css_properties.json5': [
        CORE + 'css/css_property_names.h', CORE + 'css/properties/css_property_instances.h',
        CORE + 'css/properties/longhands.h', CORE + 'style/computed_style_base.h',
        CORE + 'style/computed_style_base_constants.h'],
    CORE + 'style/computed_style_extra_fields.json5': [
        CORE + 'style/computed_style_base.h', CORE + 'style/computed_style_initial_values.h'],
    CORE + 'html/forms/input_type_names.json5': [CORE + 'input_type_names.h'],
    CORE + 'frame/settings.json5': [CORE + 'settings_base.h'],
    'third_party/blink/public/devtools_protocol/domains/DOM.pdl': [CORE + 'inspector/protocol/dom.h'],
    'third_party/blink/public/mojom/use_counter/metrics/css_property_id.mojom': [
        f'third_party/blink/public/mojom/use_counter/metrics/css_property_id.mojom{s}.h'
        for s in ('-blink', '-blink-forward', '-shared')],
}


# The chrome://flags switch an older patch carries, and the list its flag was missing from (see add-switch.py).
SWITCH = re.compile(r'^\+ +"name": "enable-(html|css|javascript)-additions"', re.M)
PERMITTED = 'chrome/browser/flag-never-expire-list.json'
FAMILIES = {'html': 'HTML', 'css': 'CSS', 'javascript': 'JavaScript'}

IDENTITY = {**os.environ, **{f'GIT_{role}_{key}': value for role in ('AUTHOR', 'COMMITTER') for key, value in (
    ('NAME', 'Project Incubator'), ('EMAIL', 'incubator@localhost'), ('DATE', '2026-01-01T00:00:00Z'))}}
# For `git am`, which stops, and can't be aborted either, without a committer on a computer that has no git name set. It takes the author from the patch.
COMMITTER = {**os.environ, **{k: IDENTITY[k] for k in ('GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL')}}


def git(*args, cwd=None, check=True, input=None, env=None):
    # Bytes in and out: in text mode, Python on Windows would send git \r\n.
    r = subprocess.run(['git', *args], cwd=cwd, env=env, capture_output=True,
                       input=None if input is None else input.encode('utf-8', 'surrogateescape'))
    r.stdout, r.stderr = (x.decode('utf-8', 'replace').replace('\r\n', '\n') for x in (r.stdout, r.stderr))
    if check and r.returncode:
        sys.exit(f'git {" ".join(args[:4])} failed: {r.stderr.strip()[-800:]}')
    return r.stdout.strip() if check else r


def state_dir():
    """Beside the repo's own data, so nothing shows up in the checkout."""
    d = os.path.join(os.path.abspath(git('rev-parse', '--git-common-dir')), 'incubator')
    os.makedirs(d, exist_ok=True)
    return d


def read(path):
    with open(path, encoding='utf-8', errors='surrogateescape', newline='') as f:
        return f.read()


def write(path, text):
    with open(path, 'w', encoding='utf-8', errors='surrogateescape', newline='') as f:
        f.write(text)


def split_patch(text):
    """(mail header, [(path, that file's diff)], signature) of a git format-patch file."""
    parts = re.split(r'^(?=diff --git a/)', text, flags=re.M)
    head, diffs, tail = parts[0], parts[1:], ''
    if diffs:
        m = re.search(r'^-- \r?\n[^\n]*\n*\Z', diffs[-1], re.M)
        if m:
            diffs[-1], tail = diffs[-1][:m.start()], m.group(0)
    return head, [(re.match(r'diff --git a/(\S+)', d).group(1), d) for d in diffs], tail


def only_additions(diff):
    """Drops the hunks that remove or rewrite a line: a left-out patch must not change existing entries."""
    head, *hunks = re.split(r'^(?=@@ )', diff, flags=re.M)
    keep = [h for h in hunks if not re.search(r'^-', h, re.M)]
    return head + ''.join(keep) if keep else ''


def names_patch(patch, out_dir, additions_only):
    """Writes the part of a patch that edits NAME_LISTS. Returns its path, or None when there's nothing."""
    head, diffs, tail = split_patch(read(patch))
    kept = [only_additions(d) if additions_only else d for path, d in diffs if path in NAME_LISTS]
    if not any(kept):
        return None
    # The mail header ends with a summary of every file; git ignores it.
    out = os.path.join(out_dir, os.path.basename(patch))
    write(out, head + ''.join(kept) + tail)
    return out


def with_index(index, *args, **kw):
    return git(*args, env={**os.environ, 'GIT_INDEX_FILE': index}, **kw)


def scratch(base, files, tmp):
    """A worktree, beside the checkout's git data, of a commit that holds only the files the patches touch: with
    Chromium's half a million files in the index, each `git am` takes seconds. Returns it and that commit."""
    index = os.path.join(tmp, 'small-index')
    # The whole list, filtered here: naming the files would overrun Windows' command line.
    entries = [e for e in git('ls-tree', '-r', base).splitlines() if e.split('\t', 1)[1] in files]
    with_index(index, 'update-index', '--add', '--index-info', input=''.join(e + '\n' for e in entries))
    small = git('commit-tree', with_index(index, 'write-tree', '--missing-ok'), '-m', 'Only the files the patches touch', env=IDENTITY)
    tree = os.path.join(state_dir(), 'tree')
    if os.path.exists(os.path.join(tree, '.git')):
        git('am', '--abort', cwd=tree, check=False, env=COMMITTER)
        git('checkout', '-q', '--force', '--detach', small, cwd=tree)
        git('clean', '-qfdx', cwd=tree)
    else:
        git('worktree', 'prune')
        git('worktree', 'add', '-q', '--force', '--detach', tree, small)
    return tree, small


def apply(tree, patches):
    if not patches:
        return
    r = subprocess.run([sys.executable, os.path.join(HERE, 'apply-patches.py'), *patches], cwd=tree, capture_output=True,
                       text=True, encoding='utf-8', errors='replace', env=COMMITTER)
    sys.stderr.write(r.stdout + r.stderr)
    if r.returncode:
        git('am', '--abort', cwd=tree, check=False, env=COMMITTER)
        sys.exit('The patches don\'t apply together. The checkout is unchanged.')


def permit_switch(tree, patch):
    """Adds the list entry to the patch just applied, when it brings a switch without one."""
    for family in SWITCH.findall(read(patch)):
        r = subprocess.run([sys.executable, os.path.join(HERE, 'add-switch.py'), FAMILIES[family], '--permit-only'], cwd=tree)
        if r.returncode:
            sys.exit(f'{PERMITTED} couldn\'t be updated.')
    if git('status', '--porcelain', '--untracked-files=no', cwd=tree):
        git('commit', '-q', '--amend', '--no-edit', '--no-verify', '-a', cwd=tree, env=COMMITTER)


def full_tree(tmp, base, small, changed):
    """The base's whole tree with the files that differ between the two small trees put on top."""
    index = os.path.join(tmp, 'index')
    with_index(index, 'read-tree', base)
    raw = git('diff-tree', '-r', '--no-renames', small, changed)
    info = ''.join(f'{mode} {blob}\t{path}\n' for mode, blob, path in
                   re.findall(r'^:\d+ (\d+) \w+ (\w+) \w\t(.*)$', raw, re.M))
    if info:
        with_index(index, 'update-index', '--add', '--index-info', input=info)
    return with_index(index, 'write-tree', '--missing-ok')   # a partial clone needn't fetch every file


def rebase(args):
    base = git('rev-parse', '--verify', args.base + '^{commit}')
    patches = [os.path.abspath(p) for p in [*args.needs, args.patch]]
    with tempfile.TemporaryDirectory() as tmp:
        tree, small = scratch(base, {PERMITTED, *(path for p in patches for path, _ in split_patch(read(p))[1])}, tmp)
        for p in patches:
            apply(tree, [p])
            permit_switch(tree, p)
        parent = base
        for commit in git('rev-list', '--reverse', f'{small}..HEAD', cwd=tree).split():
            name, email, date = git('log', '-1', '--format=%an%n%ae%n%aI', commit).split('\n')
            parent = git('commit-tree', full_tree(tmp, base, small, commit), '-p', parent, '-F', '-',
                         input=git('log', '-1', '--format=%B', commit) + '\n',
                         env={**COMMITTER, 'GIT_AUTHOR_NAME': name, 'GIT_AUTHOR_EMAIL': email, 'GIT_AUTHOR_DATE': date})
    print(parent)


def diffs_in(folder):
    return sorted(os.path.join(folder, n) for n in os.listdir(folder) if n.endswith('.diff')) if os.path.isdir(folder) else []


def fix_name(path):
    """name@hash, as Get-ChromiumFixes in daily/flaky.ps1 has it."""
    with open(path, 'rb') as f:
        digest = hashlib.sha256(f.read().replace(b'\r', b'')).hexdigest()   # not inside the f-string: Python before 3.12 refuses a backslash there
    return f"{os.path.basename(path)[:-len('.diff')]}@{digest[:12]}"


def make(args):
    base = git('rev-parse', '--verify', args.base + '^{commit}')
    everything = [os.path.abspath(p) for p in args.patches]
    stem = lambda p: os.path.basename(p)[:-len('.patch')]
    unknown = set(args.absent) - {stem(p) for p in everything}
    if unknown or len({stem(p) for p in everything}) != len(everything):
        sys.exit(f'--absent names no patch in the list: {", ".join(sorted(unknown))}' if unknown else 'A patch is listed twice.')
    absent = [p for p in everything if stem(p) in args.absent]
    patches = [p for p in everything if p not in absent]
    local = [os.path.abspath(p) for p in args.local]
    fixes = diffs_in(TEST_FIXES)
    bug_fixes = [] if args.no_fixes else diffs_in(BUG_FIXES)
    for fix in fixes:
        if any(not path.startswith((WEB_TESTS, TEST_BROWSER)) or path.startswith(WEB_TESTS + 'wpt_internal/') for path, _ in split_patch(read(fix))[1]):
            sys.exit(f'{fix} may only change Chromium\'s own web tests and its test browser.')
    files = {path for p in everything + local + fixes + bug_fixes for path, _ in split_patch(read(p))[1]}
    with tempfile.TemporaryDirectory() as tmp:
        tree, small = scratch(base, files, tmp)
        names = {}
        if absent:
            # The lists as they are with every patch in, in the same order, so leaving one out changes nothing in them.
            cut = [names_patch(p, tmp, p in absent) for p in everything]
            apply(tree, [p for p in cut if p])
            for path in NAME_LISTS:
                if path in files:
                    names[path] = git('rev-parse', f'HEAD:{path}', cwd=tree)
            git('checkout', '-q', '--force', '--detach', small, cwd=tree)
        apply(tree, patches)
        # Which commit is whose, for `who`.
        git('update-ref', STACK, git('rev-parse', 'HEAD', cwd=tree))
        commits = git('rev-list', '--reverse', f'{small}..{STACK}').split()
        with open(os.path.join(state_dir(), 'stack.json'), 'w', encoding='utf-8') as f:
            json.dump(dict(zip(commits, (stem(p) for p in patches))), f)
        for path, blob in names.items():
            git('update-index', '--cacheinfo', f'100644,{blob},{path}', cwd=tree)
        for diff in local:
            git('apply', '--cached', '--whitespace=nowarn', diff, cwd=tree)
        with_fixes = []
        for fix in fixes + bug_fixes:
            r = subprocess.run(['git', 'apply', '--cached', '--whitespace=nowarn', fix], cwd=tree, capture_output=True, text=True)
            if r.returncode:
                print(f"{'Test correction' if fix in fixes else 'Chromium fix'} left out, it does not apply: {os.path.basename(fix)}", file=sys.stderr)
            elif fix in bug_fixes:
                with_fixes.append(fix_name(fix))
        result = full_tree(tmp, base, small, git('write-tree', cwd=tree))
        message = 'All patches together\n\n' + '\n'.join(stem(p) for p in patches)
        if absent:
            message += '\n\nNames only: ' + ', '.join(stem(p) for p in absent)
        if with_fixes:
            message += '\n\nChromium fixes: ' + ', '.join(with_fixes)
        commit = git('commit-tree', result, '-p', base, '-m', message, env=IDENTITY)
    git('update-ref', NEXT, commit)
    print(commit)


# daily/web-tests.ps1 changes one line of this file while tests run (Use-CrashMessages), and a run that was killed leaves it changed.
RUNNER, RUNNER_CHANGE = 'third_party/blink/tools/blinkpy/web_tests/models/test_failures.py', '|:[0-9]+))\\]? (.*)$'


def restore_runner():
    """Only that change: whatever else is in the checkout still stops the switch."""
    now = os.path.join(git('rev-parse', '--show-toplevel').strip(), RUNNER)
    if not os.path.exists(now) or subprocess.run(['git', 'cat-file', '-e', 'HEAD:' + RUNNER], capture_output=True).returncode:
        return
    with open(now, encoding='utf-8', newline='') as f:
        ours = f.read().replace('\r\n', '\n').strip().split('\n')
    theirs = git('show', 'HEAD:' + RUNNER).split('\n')
    different = [a for a, b in zip(ours, theirs) if a != b]
    if len(ours) == len(theirs) and len(different) == 1 and RUNNER_CHANGE in different[0]:
        git('checkout', '-q', '--', ':/' + RUNNER)


def switch(args):
    restore_runner()
    dirty = git('status', '--porcelain', '--untracked-files=no', '--ignore-submodules=all')
    if dirty:
        sys.exit('The checkout has uncommitted changes. Nothing was moved:\n' + dirty)
    before = git('rev-parse', 'HEAD')
    target = git('rev-parse', '--verify', args.commit + '^{commit}')
    changed = git('diff', '--name-only', '--no-renames', before, target).splitlines()
    git('checkout', '-q', '--detach', target)   # git writes only the files that differ between the two commits
    print(f'{len(changed)} files changed.')


def include_graph():
    """Who includes each header, from the #include lines in Blink's source."""
    users = collections.defaultdict(set)
    total = 0
    for top in ('third_party/blink/renderer', 'third_party/blink/common', 'third_party/blink/public'):
        for folder, _, names in os.walk(top):
            for name in names:
                if name.endswith(('.h', '.cc', '.inc')):
                    path = f'{folder}/{name}'.replace('\\', '/')
                    total += name.endswith('.cc')
                    for header in re.findall(r'^\s*#\s*include\s+"([^"]+)"', read(path), re.M):
                        users[header].add(path)
    return users, total


def compiled(users, path):
    """The .cc files that compile again when path changes."""
    if path.endswith('.cc'):
        return {path}
    start = GENERATED.get(path) or ([path] if path.endswith(('.h', '.inc')) else [])
    if path.endswith('.idl'):
        start = [BLINK + f'bindings/core/v8/v8_{os.path.basename(path)[:-4]}.h']
    seen, todo, out = set(start), list(start), set()
    while todo:
        for user in users.get(todo.pop(), ()):
            if user not in seen:
                seen.add(user)
                (out.add if user.endswith('.cc') else todo.append)(user)
    return out


def cost(args):
    changed = [f for f in git('diff', '--name-only', '--no-renames', args.start, args.commit).splitlines() if '/web_tests/' not in f]
    users, total = include_graph()
    each = {f: compiled(users, f) for f in changed}
    again = set().union(*each.values()) if each else set()
    for f in sorted(each, key=lambda f: -len(each[f]))[:args.top]:
        print(f'{len(each[f]):6}  {f}')
    print(f'About {len(again)} C++ files compile again (Blink has {total}). {len(changed)} files changed, tests aside.')


def who(args):
    with open(os.path.join(state_dir(), 'stack.json'), encoding='utf-8') as f:
        proposals = json.load(f)
    found = set()
    for place in args.places:
        path, line = place.replace('\\', '/').rsplit(':', 1)
        r = git('blame', '-s', '-l', f'-L{line},{line}', STACK, '--', path, check=False)
        if r.returncode == 0 and r.stdout:
            found.add(proposals.get(r.stdout.split()[0]))
    print('\n'.join(sorted(found - {None})))


def built(args):
    """Kept by base: a patch that built on last week's Chromium says nothing about this week's."""
    d = os.path.join(state_dir(), 'built')
    base = git('rev-parse', '--verify', args.base + '^{commit}')
    if os.path.isdir(d) and os.listdir(d) != [base]:
        shutil.rmtree(d)
    os.makedirs(os.path.join(d, base), exist_ok=True)
    for p in args.patches:
        shutil.copyfile(p, os.path.join(d, base, os.path.basename(p)))


def last_built(args):
    base = git('rev-parse', '--verify', args.base + '^{commit}')
    p = os.path.join(state_dir(), 'built', base, args.proposal + '.patch')
    if not os.path.exists(p):
        sys.exit(f'{args.proposal} hasn\'t built on this Chromium.')
    print(p)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(required=True)
    p = sub.add_parser('make')
    p.add_argument('--base', default='main')
    p.add_argument('--absent', action='append', default=[], metavar='PROPOSAL')
    p.add_argument('--local', action='append', default=[], metavar='DIFF')
    p.add_argument('--no-fixes', action='store_true')
    p.add_argument('patches', nargs='*')
    p.set_defaults(run=make)
    p = sub.add_parser('rebase')
    p.add_argument('--base', default='main')
    p.add_argument('--needs', action='append', default=[], metavar='PATCH')
    p.add_argument('patch')
    p.set_defaults(run=rebase)
    p = sub.add_parser('cost')
    p.add_argument('--start', default='HEAD', help='the commit to compare with, instead of the one checked out')
    p.add_argument('commit', nargs='?', default=NEXT)
    p.add_argument('--top', type=int, default=12)
    p.set_defaults(run=cost)
    p = sub.add_parser('switch')
    p.add_argument('commit', nargs='?', default=NEXT)
    p.set_defaults(run=switch)
    p = sub.add_parser('who')
    p.add_argument('places', nargs='+', metavar='file:line')
    p.set_defaults(run=who)
    p = sub.add_parser('built')
    p.add_argument('--base', default='main')
    p.add_argument('patches', nargs='+')
    p.set_defaults(run=built)
    p = sub.add_parser('last-built')
    p.add_argument('--base', default='main')
    p.add_argument('proposal')
    p.set_defaults(run=last_built)
    args = parser.parse_args()
    args.run(args)
