#!/usr/bin/env python3
"""Puts Google's prebuilt content_shell, without our patches, in out/<name> of a Chromium checkout, so that
daily/repeat-flaky.ps1 -PlainTarget <name> can compare with plain Chromium without a second build.

  python3 tools/get-plain-shell.py --chromium ~/src/chromium/src --base <commit> [--name Plain]

It takes the snapshot of the base commit, or the nearest one, at most --near commits away. Everything else that the test
runner needs (image_diff, fonts, graphics libraries) is linked from out/Default; none of our patches change those.
plain.json in the folder says which Chromium it is. Run it again after moving to another Chromium: it replaces its own folder.
"""
import argparse, json, os, re, shutil, stat, subprocess, sys, tempfile, urllib.request, zipfile

BUCKET = os.environ.get('INCUBATOR_SNAPSHOTS', 'https://storage.googleapis.com/chromium-browser-snapshots')
LIST = os.environ.get('INCUBATOR_SNAPSHOT_LIST', 'https://storage.googleapis.com/storage/v1/b/chromium-browser-snapshots/o')
OURS = 'plain.json'
WINDOWS = sys.platform == 'win32'
FOLDER, EXE = ('Win_x64', '.exe') if WINDOWS else ('Linux_x64', '')


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('--chromium', default=os.environ.get('INCUBATOR_CHROMIUM'))
    a.add_argument('--base', required=True)
    a.add_argument('--name', default='Plain')
    a.add_argument('--near', type=int, default=20)
    o = a.parse_args()
    if not o.chromium:
        a.error('name the checkout with --chromium')
    if not re.fullmatch('[A-Za-z][A-Za-z0-9_-]*', o.name) or o.name in ('Default', 'Asan'):
        a.error('--name should be a new folder name, not Default or Asan')
    out = os.path.join(os.path.abspath(os.path.expanduser(o.chromium)), 'out')
    default, plain = os.path.join(out, 'Default'), os.path.join(out, o.name)
    if not os.path.exists(os.path.join(default, 'image_diff' + EXE)):
        sys.exit(f'{default} has no image_diff; build it first')
    if os.path.lexists(plain) and not os.path.exists(os.path.join(plain, OURS)):
        sys.exit(f"{plain} is there already and isn't from this script")
    text = subprocess.run(['git', '-C', o.chromium, 'log', '-1', '--format=%H%n%B', o.base + '^{commit}'],
                          check=True, capture_output=True, text=True).stdout
    base = text.split('\n')[0]
    # The last one: a revert quotes the position of the commit that it reverts.
    found = re.findall(r'^Cr-Commit-Position: refs/heads/main@\{#(\d+)\}$', text, re.M)
    if not found:
        sys.exit(f"{o.base} isn't a commit from Chromium's main")
    want = int(found[-1])
    near = nearest(want, o.near)
    new = plain + '.new'
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    try:
        with tempfile.TemporaryFile() as f:
            with urllib.request.urlopen(f'{BUCKET}/{FOLDER}/{near}/content-shell.zip', timeout=120) as r:
                shutil.copyfileobj(r, f)
            with zipfile.ZipFile(f) as z:
                z.extractall(new)
        unpacked = os.path.join(new, 'content-shell')
        for x in os.listdir(unpacked):
            os.rename(os.path.join(unpacked, x), os.path.join(new, x))
        os.rmdir(unpacked)
        shell = os.path.join(new, 'content_shell' + EXE)
        os.chmod(shell, os.stat(shell).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        for x in os.listdir(default):
            if x not in ('layout-test-results', 'obj') and not os.path.lexists(os.path.join(new, x)):
                link(os.path.join(default, x), os.path.join(new, x))
        with open(os.path.join(new, OURS), 'w') as f:
            json.dump({'base': base, 'base_position': want, 'snapshot': near}, f)
    except BaseException:
        shutil.rmtree(new, ignore_errors=True)
        raise
    shutil.rmtree(plain, ignore_errors=True)
    os.rename(new, plain)
    print(f'{plain}: Chromium {near}, {abs(near - want)} commits from {base[:10]} ({want})')


def link(there, here):
    # Windows lets only administrators make symbolic links, so there it's a hard link, or a junction for a folder.
    if not WINDOWS:
        os.symlink(there, here)
    elif os.path.isdir(there):
        import _winapi
        _winapi.CreateJunction(there, here)
    else:
        os.link(there, here)


def nearest(want, near):
    """The snapshot closest to this position that has a content-shell.zip."""
    have = set()
    for prefix in {str(n)[:-2] for n in (want - near, want, want + near)}:
        page = ''
        while page is not None:
            url = f'{LIST}?prefix={FOLDER}/{prefix}&fields=items(name),nextPageToken&pageToken={page}'
            with urllib.request.urlopen(url, timeout=60) as r:
                got = json.load(r)
            have |= {int(m[1]) for i in got.get('items', []) if (m := re.fullmatch(FOLDER + r'/(\d+)/content-shell\.zip', i['name']))}
            page = got.get('nextPageToken')
    close = sorted((abs(n - want), n) for n in have if abs(n - want) <= near)
    if not close:
        sys.exit(f'No snapshot within {near} commits of {want}')
    return close[0][1]


main()
