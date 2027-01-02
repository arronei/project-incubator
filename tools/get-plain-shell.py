#!/usr/bin/env python3
"""Puts Google's prebuilt content_shell, without our patches, in out/<name> of a Chromium checkout, so that
daily/repeat-flaky.ps1 can compare with plain Chromium without a second build.

  python3 tools/get-plain-shell.py --chromium ~/src/chromium/src --base <commit> [--name Plain]          for -PlainTarget
  python3 tools/get-plain-shell.py --chromium ~/src/chromium/src --base <commit> --asan [--name PlainAsan]   for -PlainAsanTarget
  python3 tools/get-plain-shell.py --chromium ~/src/chromium/src --base <commit> --keep-built --name PlainAsanOwn   from out/Asan, see below
  python3 tools/get-plain-shell.py --chromium ~/src/chromium/src --base <commit> --own --name PlainAsanOwn          for -PlainAsanTarget

It takes the snapshot of the base commit, or the nearest one, at most --near commits away. Everything else that the test
runner needs (image_diff, fonts, graphics libraries) is linked from out/Default; none of our patches change those.
With --asan it's the AddressSanitizer build that Google makes for fuzzing, and the rest comes from out/Asan. That archive is 2 to 4 GB
with Chrome, V8 and debug symbols in it, so only the parts for content_shell are downloaded: about 0.4 GB on Windows, 0.8 GB on Linux.
The last two make the same from our own build. Google's has no debug checks, so it's faster than out/Asan, and a test that only slow builds
fail passes there. run-full3.ps1 builds content_shell in out/Asan before any patch goes in, and --keep-built copies it, with what it needs to
run, to out/<name>.built. --own makes the folder of it, later, when the build with the patches has made the rest.
plain.json in the folder says which Chromium it is. With --keep, a folder that's already for this commit stays as it is.
Run it again after moving to another Chromium: it replaces its own folder.
"""
import argparse, collections, io, json, os, re, shutil, stat, subprocess, sys, time, urllib.request, zipfile

STORAGE = os.environ.get('INCUBATOR_SNAPSHOTS', 'https://storage.googleapis.com')
OURS = 'plain.json'
WINDOWS = sys.platform == 'win32'
EXE = '.exe' if WINDOWS else ''
Source = collections.namedtuple('Source', 'bucket name rest')   # name: with the commit's position as {}
PLAIN = Source('chromium-browser-snapshots', ('Win_x64' if WINDOWS else 'Linux_x64') + '/{}/content-shell.zip', 'Default')
ASAN = Source('chromium-browser-asan', ('win32-release_x64/asan-win32-release_x64-{}.zip' if WINDOWS else 'linux-release/asan-linux-release-{}.zip'), 'Asan')
# In the ASan archive's build folder: other programs, debug symbols and generated files that content_shell doesn't need.
NOT_NEEDED = re.compile(r'(chrome(?!_\d00_percent\.pak|_crashpad_handler$)|d8|v8_shell|pdfium_test|filter_fuzz|elevat|notification_helper|eventlog|msdia|args\.gn$)|.*\.(pdb|runtime_deps|info|manifest)$')
FOLDERS = ('angledata', 'locales', 'resources', 'test_fonts')


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('--chromium', default=os.environ.get('INCUBATOR_CHROMIUM'))
    a.add_argument('--base', required=True)
    a.add_argument('--asan', action='store_true')
    a.add_argument('--keep-built', action='store_true')
    a.add_argument('--own', action='store_true')
    a.add_argument('--name')
    a.add_argument('--near', type=int, default=20)
    a.add_argument('--keep', action='store_true')
    o = a.parse_args()
    mine = o.own or o.keep_built
    if mine and (o.asan or not o.name):
        a.error('--own and --keep-built need a --name, and not --asan')
    source = ASAN if o.asan or mine else PLAIN
    o.name = o.name or ('PlainAsan' if o.asan else 'Plain')
    if not o.chromium:
        a.error('name the checkout with --chromium')
    if not re.fullmatch('[A-Za-z][A-Za-z0-9_-]*', o.name) or o.name.lower() in ('default', 'asan'):
        a.error('--name should be a new folder name, not Default or Asan')
    out = os.path.join(os.path.abspath(os.path.expanduser(o.chromium)), 'out')
    ours, plain = os.path.join(out, source.rest), os.path.join(out, o.name)
    if not os.path.exists(os.path.join(ours, 'image_diff' + EXE)):
        sys.exit(f'{ours} has no image_diff; build it first')
    if os.path.lexists(plain) and not os.path.exists(os.path.join(plain, OURS)):
        sys.exit(f"{plain} is there already and isn't from this script")
    text = subprocess.run(['git', '-C', o.chromium, 'log', '-1', '--format=%H%n%B', o.base + '^{commit}'],
                          check=True, capture_output=True, text=True, encoding='utf-8').stdout
    base = text.split('\n')[0]
    if o.keep_built:
        keep_built(o.chromium, ours, plain + '.built', base)
        return
    if o.keep and os.path.exists(plain):
        there = facts(plain)
        if there.get('base') == base and there.get('asan', False) == (o.asan or o.own) and there.get('own', False) == o.own:
            print(f'{plain} is already for {base[:10]}')
            return
    if o.own:
        built = plain + '.built'
        if facts(built).get('base') != base:
            sys.exit(f'{built} has no build of {base[:10]}')
        link_rest(ours, built)
        shutil.rmtree(plain, ignore_errors=True)
        os.rename(built, plain)
        print(f'{plain}: our own build of {base[:10]} without patches')
        return
    # The last one: a revert quotes the position of the commit that it reverts.
    found = re.findall(r'^Cr-Commit-Position: refs/heads/main@\{#(\d+)\}$', text, re.M)
    if not found:
        sys.exit(f"{o.base} isn't a commit from Chromium's main")
    want = int(found[-1])
    near = nearest(source, want, o.near)
    new = plain + '.new'
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    try:
        with zipfile.ZipFile(io.BufferedReader(Remote(f'{STORAGE}/{source.bucket}/{source.name.format(near)}'), 16 << 20)) as z:
            unpack(z, new, o.asan)
        shell = os.path.join(new, 'content_shell' + EXE)
        for x in os.listdir(new):   # content_shell, and on Linux its crash handler
            p = os.path.join(new, x)
            if os.path.isfile(p) and '.' not in x or p == shell:
                os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        for x in os.listdir(ours):
            if x not in ('layout-test-results', 'obj') and not os.path.lexists(os.path.join(new, x)):
                link(os.path.join(ours, x), os.path.join(new, x))
        with open(os.path.join(new, OURS), 'w') as f:
            json.dump({'base': base, 'base_position': want, 'snapshot': near, 'asan': o.asan}, f)
    except BaseException:
        shutil.rmtree(new, ignore_errors=True)
        raise
    shutil.rmtree(plain, ignore_errors=True)
    os.rename(new, plain)
    print(f'{plain}: Chromium {near}, {abs(near - want)} commits from {base[:10]} ({want})')


def facts(folder):
    try:
        with open(os.path.join(folder, OURS)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def keep_built(chromium, ours, built, base):
    """Copies content_shell and what it needs to run. Copies, not links: the next build writes over these files."""
    gn = shutil.which('gn')
    if not gn:
        sys.exit("gn isn't on the PATH")
    needs = subprocess.run([gn, 'desc', os.path.relpath(ours, chromium), '//content/shell:content_shell', 'runtime_deps'], cwd=chromium,
                           check=True, capture_output=True, text=True).stdout.splitlines()
    needs.append('content_shell.exe.pdb')   # names the functions in a crash report
    shutil.rmtree(built, ignore_errors=True)
    os.makedirs(built)
    for x in needs:
        x = os.path.normpath(x.strip())
        # Files of the source tree stay there, and what the build generates for the tests comes from out/Asan, as for Google's.
        if x in ('.', '') or os.path.isabs(x) or x.replace(os.sep, '/').split('/')[0] in ('..', 'gen'):
            continue
        there, here = os.path.join(ours, x), os.path.join(built, x)
        os.makedirs(os.path.dirname(here), exist_ok=True)
        if os.path.isdir(there):
            shutil.copytree(there, here, dirs_exist_ok=True)
        elif os.path.exists(there):
            shutil.copy2(there, here)
    if not os.path.exists(os.path.join(built, 'content_shell' + EXE)):
        sys.exit(f'{ours} has no content_shell, or gn doesn\'t name it')
    with open(os.path.join(built, OURS), 'w') as f:   # last: without it, the copy isn't complete
        # The fixes for Chromium's own bugs in this build, which the stack's commit names (stack-tree.py).
        said = subprocess.run(['git', '-C', chromium, 'log', '-1', '--format=%B'], check=True, capture_output=True, text=True).stdout
        fixes = re.search(r'^Chromium fixes: (.+)$', said, re.M)
        json.dump({'base': base, 'asan': True, 'own': True, 'chromium_fixes': fixes.group(1).split(', ') if fixes else []}, f)
    print(f'{built}: content_shell of {base[:10]} without patches')


def link_rest(ours, new):
    """Everything else, also in folders that were copied in part."""
    for x in os.listdir(ours):
        there, here = os.path.join(ours, x), os.path.join(new, x)
        if x in ('layout-test-results', 'obj'):
            continue
        if not os.path.lexists(here):
            link(there, here)
        elif os.path.isdir(there) and os.path.isdir(here) and not os.path.islink(here):
            link_rest(there, here)


def unpack(z, new, asan):
    """The archive's build folder, without the folder itself."""
    names = z.namelist()
    shell = [n for n in names if re.fullmatch(r'(out/[^/]+|content-shell)/content_shell' + re.escape(EXE), n)]
    if len(shell) != 1:
        sys.exit(f'The archive has no content_shell{EXE}')
    root = shell[0].rpartition('/')[0] + '/'
    for info in z.infolist():
        rest = info.filename[len(root):]
        if info.is_dir() or not info.filename.startswith(root):
            continue
        if asan and (rest.split('/')[0] not in FOLDERS if '/' in rest else NOT_NEEDED.match(rest)):
            continue
        there = os.path.abspath(os.path.join(new, rest))
        if not there.startswith(os.path.join(new, '')):
            sys.exit(f'The archive has a path outside its folder: {info.filename}')
        os.makedirs(os.path.dirname(there), exist_ok=True)
        with z.open(info) as f, open(there, 'wb') as g:   # zipfile checks each file's CRC
            shutil.copyfileobj(f, g, 1 << 20)


class Remote(io.RawIOBase):
    """A file on a server, read in pieces, so that only the wanted parts of an archive are downloaded."""
    def __init__(self, url):
        self.url, self.at = url, 0
        with urllib.request.urlopen(urllib.request.Request(url, method='HEAD'), timeout=60) as r:
            self.size = int(r.headers['Content-Length'])

    def seekable(self): return True
    def readable(self): return True
    def tell(self): return self.at

    def seek(self, offset, whence=0):
        self.at = offset + (0, self.at, self.size)[whence]
        return self.at

    def readinto(self, b):
        n = min(len(b), self.size - self.at)
        if n <= 0:
            return 0
        q = urllib.request.Request(self.url, headers={'Range': f'bytes={self.at}-{self.at + n - 1}'})
        for wait in (1, 5, 20, 60, None):
            try:
                with urllib.request.urlopen(q, timeout=120) as r:
                    if r.status != 206:
                        sys.exit(f'{self.url} can\'t be read in parts')
                    d = r.read()
                if len(d) != n:
                    raise OSError(f'got {len(d)} bytes of {n}')
                break
            except OSError:
                if wait is None:
                    raise
                time.sleep(wait)
        b[:n] = d
        self.at += n
        return n


def link(there, here):
    # Windows lets only administrators make symbolic links, so there it's a hard link, or a junction for a folder.
    if not WINDOWS:
        os.symlink(there, here)
    elif os.path.isdir(there):
        import _winapi
        _winapi.CreateJunction(there, here)
    else:
        os.link(there, here)


def nearest(source, want, near):
    """The build closest to this position."""
    have = set()
    before, after = source.name.split('{}')
    for prefix in {str(n)[:-2] for n in (want - near, want, want + near)}:
        page = ''
        while page is not None:
            url = f'{STORAGE}/storage/v1/b/{source.bucket}/o?prefix={before}{prefix}&fields=items(name),nextPageToken&pageToken={page}'
            with urllib.request.urlopen(url, timeout=60) as r:
                got = json.load(r)
            have |= {int(m[1]) for i in got.get('items', []) if (m := re.fullmatch(re.escape(before) + r'(\d+)' + re.escape(after), i['name']))}
            page = got.get('nextPageToken')
    close = sorted((abs(n - want), n) for n in have if abs(n - want) <= near)
    if not close:
        sys.exit(f'No build within {near} commits of {want}')
    return close[0][1]


main()
