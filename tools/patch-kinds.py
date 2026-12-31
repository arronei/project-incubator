#!/usr/bin/env python3
"""Make a proposal's two other Chromium patches from the published one.

Usage:  patch-kinds.py --chromium DIR [--check] [--out DIR] <proposal repo> [<proposal> ...]

The published patch, <proposal>/patch/<proposal>.patch, has a runtime feature that the family's own chrome://flags entry
("Enable HTML Additions") turns on. From it this writes, beside it:

  <proposal>-no-flag.patch       the same change with no runtime feature: always on, for a browser vendor.
  <proposal>-experimental.patch  the same change behind Chromium's own Experimental Web Platform features flag: the runtime
                                 feature stays, with status "experimental", and the family's chrome://flags entry is gone.

and records each in patch.json under kinds.<id>: the revision, when it was written, and made_from, the version of the
published patch it came from (Get-PatchVersion in daily/flaky.ps1). Results of a kind (gates, verified, tests) are dropped
when its patch changes. Nothing else in patch.json changes, so the published patch keeps its results and marks. A kind that
is up to date isn't made again. With no proposal named, it does every one that has a patch and isn't archived.

--chromium is a git repository to read Chromium's files from. Any checkout that has the revision works. An empty or missing
folder becomes a small one that fetches only the files it needs. --check writes nothing and fails if a kind is out of date.

It works on the files as the patch leaves them, not on the patch's text. C++ is parsed (tree-sitter), each test of the
feature becomes true, and what that decides is folded: `if (On() && x)` becomes `if (x)`, an else branch that can't run goes,
and so does code after a return that is now always reached. It stops with an error on anything it doesn't know, and when the
feature's name is still in the code. Then the last good files are deleted, so that no download is out of date. Words that
only a person can put right (a comment that mentions the feature) are in config/patch-kinds.json under fixes; publish there
lists the kinds to write. --out writes both. templates/patch-kinds-caller.yml has GitHub run it in each proposal repo. Needs:
  pip install tree-sitter tree-sitter-cpp clang-format
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

KINDS = {'no-flag': '-no-flag', 'experimental': '-experimental'}
FEATURES = 'third_party/blink/renderer/platform/runtime_enabled_features.json5'
CHROMIUM = 'https://chromium.googlesource.com/chromium/src'
FAMILY = r'(?:HTML|CSS|JavaScript)Additions'
VERSION = 1   # Raise it when a change here should remake every patch.
TOOLS = os.path.dirname(os.path.abspath(__file__))


class Unknown(Exception):
    """The patch does something this script doesn't know how to convert."""


class Trouble(Exception):
    """Something other than the patch, such as the network: the files there are stay."""


def git(*args, cwd, data=None, env=None):
    r = subprocess.run(['git', '-c', 'core.autocrlf=false', '-c', 'core.abbrev=13', *args], cwd=cwd, input=data,
                       capture_output=True, env={**os.environ, **(env or {})})
    if r.returncode:
        raise Trouble(f"git {' '.join(args[:3])}: {r.stderr.decode(errors='replace').strip()[:600]}")
    return r.stdout


# ---------------------------------------------------------------- Chromium's files

class Chromium:
    def __init__(self, path):
        self.path = path
        if not os.path.isdir(path) or not os.listdir(path):
            os.makedirs(path, exist_ok=True)
            git('init', '-q', cwd=path)
            git('remote', 'add', 'origin', CHROMIUM, cwd=path)
            for k, v in (('extensions.partialClone', 'origin'), ('remote.origin.promisor', 'true'),
                         ('remote.origin.partialclonefilter', 'blob:none')):
                git('config', k, v, cwd=path)
        self.partial = subprocess.run(['git', 'config', 'extensions.partialClone'], cwd=path, capture_output=True).returncode == 0

    def files(self, revision, paths):
        """{path: bytes} for those of the paths that exist at the revision."""
        if subprocess.run(['git', 'cat-file', '-e', revision], cwd=self.path, capture_output=True,
                          env={**os.environ, 'GIT_NO_LAZY_FETCH': '1'}).returncode:
            if not self.partial:
                raise Trouble(f'{self.path} does not have Chromium {revision}')
            git('fetch', '-q', '--depth', '1', '--filter=blob:none', 'origin', revision, cwd=self.path)
        blobs = {}
        for line in git('ls-tree', '-z', revision, '--', *paths, cwd=self.path).split(b'\0'):
            if line:
                info, path = line.split(b'\t', 1)
                blobs[path.decode()] = info.split()[2].decode()
        if self.partial and blobs:   # All at once: git would otherwise ask for them one by one.
            have = set(git('cat-file', '--batch-all-objects', '--batch-check=%(objectname)', cwd=self.path).decode().split())
            missing = sorted(set(blobs.values()) - have)
            if missing:
                git('-c', 'fetch.negotiationAlgorithm=noop', 'fetch', '-q', 'origin', '--no-tags', '--no-write-fetch-head',
                    '--recurse-submodules=no', '--filter=blob:none', '--stdin', cwd=self.path, data='\n'.join(missing).encode())
        data, out, at = git('cat-file', '--batch', cwd=self.path, data=''.join(b + '\n' for b in blobs.values()).encode()), {}, 0
        for path in blobs:
            head = data.index(b'\n', at)
            size = int(data[at:head].split()[2])
            out[path], at = data[head + 1:head + 1 + size], head + size + 2
        return out


# ---------------------------------------------------------------- C++

_parser = None


def errors(source):
    count, stack = 0, [parse(source).root_node]
    while stack:
        n = stack.pop()
        if n.has_error:
            count += n.is_error or n.is_missing
            stack.extend(n.children)
    return count


def parse(source):
    global _parser
    if _parser is None:
        import tree_sitter
        import tree_sitter_cpp
        _parser = tree_sitter.Parser(tree_sitter.Language(tree_sitter_cpp.language()))
    return _parser.parse(source)


def text(node):
    return node.text.decode()


def line_span(src, start, end):
    """The span widened to whole lines, when nothing else is on them."""
    a = src.rfind(b'\n', 0, start) + 1
    b = src.find(b'\n', end)
    b = len(src) if b < 0 else b + 1
    return (a, b) if not src[a:start].strip() and not src[end:b].strip() else (start, end)


def comments_before(src, start, chromium):
    """Where the // comment lines directly above a line begin. Chromium's own (its lines: `chromium`) aren't ours to delete."""
    while True:
        a = src.rfind(b'\n', 0, max(start - 1, 0)) + 1
        if a >= start or not src[a:start].strip().startswith(b'//') or src[a:start].strip() in chromium:
            return start
        start = a


GETTER = re.compile(r'(?:Is|Has|Get|FastHas|FastGet|Should|Can|Contains|To|DynamicTo|May|Effective|Supports|Equal)(?:[A-Z]\w*)?|Is[AB]|'
                    r'empty|size|contains|value|IsEmpty|[A-Z]\w*Enabled')


def pure(node):
    """Whether evaluating it can be skipped: names, members, getters and operators, no assignment, no unknown call."""
    bad = {'assignment_expression', 'update_expression', 'new_expression', 'delete_expression', 'lambda_expression'}
    stack = [node]
    while stack:
        n = stack.pop()
        if n.type in bad:
            return False
        if n.type == 'call_expression':
            name = re.sub(r'<.*>$', '', text(n.child_by_field_name('function')), flags=re.S)
            if not GETTER.fullmatch(re.split(r'::|\.|->', name)[-1].strip()):
                return False
        stack.extend(n.children)
    return True


SCOPES = re.compile(r'Scope|Guard|Lock|Allow|Disallow|Forbid|AutoReset|Timer')


class Folder:
    def __init__(self, src, features, path, old=b''):
        self.src, self.path = src, path
        self.old = old
        self.chromium = {l.strip() for l in old.split(b'\n')}
        names = '|'.join(sorted(map(re.escape, features), key=len, reverse=True))
        self.call = re.compile(rf'^(?:blink::)?RuntimeEnabledFeatures::(?:{names})Enabled\(\)$'.encode())
        self.pointer = re.compile(rf'(?<!&)&\s*RuntimeEnabledFeatures::(?:{names})Enabled\b(?!\s*\()'.encode())
        self.quick = re.compile(rf'(?:{names})Enabled\b'.encode())
        self.touched = []     # Byte offsets of edits, for clang-format; kept in terms of the current source.
        self.removed = b''    # Code that went, to look for what nothing uses any more.

    def fail(self, node, why):
        raise Unknown(f'{self.path}:{node.start_point[0] + 1}: {why}: {text(node)[:160]!r}')

    def edit(self, start, end, new):
        old = self.src[start:end]
        self.src = self.src[:start] + new + self.src[end:]
        shift = len(new) - len(old)
        self.touched = [(a if a <= start else max(start, a + shift), b if b <= start else max(start, b + shift))
                        for a, b in self.touched] + [(start, start + len(new))]
        self.removed += b'\n' + old

    def run(self):
        self.src = self.pointer.sub(b'nullptr', self.src)
        while True:
            while self.quick.search(self.src):
                node = self.find(parse(self.src).root_node)
                if node is None:
                    break
                self.fold(node, True)
            # A helper of this file that only asked for the feature: bool FooEnabled() { return true; }
            helper = self.removed and re.search(rb'(?m)^((?://.*\n)*)(?:static |inline )*bool (\w+)\(\) \{\s*return true;\s*\}\n\n?', self.src)
            if not helper or b'bool ' + helper[2] + b'() {' in self.old:
                return self.src
            name = helper[2]
            self.edit(helper.start(), helper.end(), b'')
            self.call = re.compile(rb'^' + name + rb'\(\)$')
            self.quick = re.compile(rb'\b' + name + rb'\b')

    def find(self, root):
        for m in self.quick.finditer(self.src):
            node = root.descendant_for_byte_range(m.start(), m.end())
            while node is not None and node.type != 'call_expression':
                node = node.parent
            if node is not None and self.call.match(re.sub(rb'\s+', b'', node.text)):
                return node
        return None

    def fold(self, node, value):
        """The expression `node` is always `value`: rewrite the smallest thing around it that this decides."""
        parent = node.parent
        kind = parent.type
        if kind == 'parenthesized_expression' or (kind == 'condition_clause' and parent.named_child_count == 1):
            return self.fold(parent, value)
        if kind == 'unary_expression' and parent.child_by_field_name('operator').type in ('!', 'not'):
            return self.fold(parent, not value)
        if kind == 'binary_expression':
            op = parent.child_by_field_name('operator').type
            left, right = parent.child_by_field_name('left'), parent.child_by_field_name('right')
            if op in ('&&', '||') and node in (left, right):
                other = right if node == left else left
                if value == (op == '&&'):            # true && x, false || x: x
                    return self.replace(parent, other)
                if node == right and not pure(left):
                    self.fail(parent, 'the left side may do something')
                return self.fold(parent, value)      # false && x, true || x
            self.fail(parent, 'unknown operator')
        if kind == 'conditional_expression' and node == parent.child_by_field_name('condition'):
            return self.replace(parent, parent.child_by_field_name('consequence' if value else 'alternative'))
        if kind == 'if_statement' and node == parent.child_by_field_name('condition'):
            return self.fold_if(parent, value)
        if kind == 'argument_list':
            call = parent.parent
            name = text(call.child_by_field_name('function')) if call.type == 'call_expression' else ''
            if name in ('DCHECK', 'CHECK') and value and parent.named_child_count == 1 and call.parent.type == 'expression_statement':
                return self.drop(call.parent)
        elif kind == 'init_declarator':
            return self.fold_variable(parent, value)
        elif kind == 'return_statement':
            pass
        else:
            self.fail(parent, f'unknown use ({kind})')
        self.edit(node.start_byte, node.end_byte, b'true' if value else b'false')

    def replace(self, whole, part):
        """`whole` becomes `part`, one of its operands. Parentheses that no longer do anything go."""
        a, b = part.start_byte, part.end_byte
        if whole.type == 'conditional_expression' and part.type != 'parenthesized_expression' and \
                whole.parent.type in ('binary_expression', 'unary_expression'):
            self.fail(whole, 'needs parentheses')
        outer = whole.parent
        if part.type == 'parenthesized_expression' and outer.type in ('condition_clause', 'parenthesized_expression',
                                                                     'return_statement', 'init_declarator', 'argument_list'):
            a, b = a + 1, b - 1
        elif outer.type == 'parenthesized_expression' and outer.parent.type != 'condition_clause' and (
                part.type in ('call_expression', 'identifier', 'field_expression', 'unary_expression') or
                (part.type == 'binary_expression' and part.child_by_field_name('operator').type in ('==', '!=', '<', '>', '<=', '>=')
                 and outer.parent.type == 'binary_expression' and outer.parent.child_by_field_name('operator').type in ('&&', '||'))):
            whole = outer                             # (true && x) -> x
        # `(true && a && b) && c`, `x || (true && y)`: the parentheses stay, which is always right.
        self.edit(whole.start_byte, whole.end_byte, self.src[a:b])

    def drop(self, node):
        """Delete a statement, with its lines and the comment right above when it stood for that statement alone."""
        a, b = line_span(self.src, node.start_byte, node.end_byte)
        self.edit(a, b, b'')

    def names_in(self, node, declared_only=False):
        out, stack = set(), [node]
        while stack:
            n = stack.pop()
            if n.type == 'identifier':
                out.add(text(n))
            stack.extend(n.children)
        return out

    def ends(self, node):
        """Whether control never comes out of the end of this statement."""
        if node.type in ('return_statement', 'break_statement', 'continue_statement', 'throw_statement', 'goto_statement'):
            return True
        if node.type == 'compound_statement':
            kids = [c for c in node.named_children if c.type != 'comment']
            return bool(kids) and self.ends(kids[-1])
        if node.type == 'expression_statement' and re.match(r'NOTREACHED\(\)', text(node)):
            return True
        if node.type == 'if_statement':
            alt = node.child_by_field_name('alternative')
            return alt is not None and self.ends(node.child_by_field_name('consequence')) and \
                self.ends([c for c in alt.named_children if c.type != 'comment'][-1])
        return False

    def fold_if(self, node, value):
        if any(c.type in ('constexpr', 'init_statement') for c in node.children):
            self.fail(node, 'unknown kind of if')
        then = node.child_by_field_name('consequence')
        alt = node.child_by_field_name('alternative')
        body = then if value else ([c for c in alt.named_children if c.type != 'comment'][-1] if alt is not None else None)
        # tree-sitter reads `if (x) [[unlikely]] {` as an attributed statement around the body.
        if body is not None and body.type == 'attributed_statement':
            body = body.named_children[-1]
        outer = node.parent
        if outer.type == 'else_clause':               # } else if (On()) {...} else {...}
            if body is None:                          #   nothing left of it
                start = outer.start_byte
                while self.src[start - 1:start] in (b' ', b'\n'):
                    start -= 1
                return self.edit(start, outer.end_byte, b'')
            return self.edit(node.start_byte, node.end_byte, body.text)
        if outer.type not in ('compound_statement', 'case_statement'):
            self.fail(node, f'an if in a {outer.type}')
        if body is None:
            a, b = line_span(self.src, node.start_byte, node.end_byte)
            # The comment above explained the code that went.
            return self.edit(comments_before(self.src, a, self.chromium), b, b'')
        rest = [c for c in outer.named_children if c.start_byte >= node.end_byte]
        if self.ends(body):                           # What follows can't be reached any more.
            code = [c for c in rest if c.type != 'comment']
            if any(c.type in ('labeled_statement', 'case_statement') or b'#if' in c.text[:4] for c in code):
                self.fail(node, 'a label or #if after code that always returns')
            if code:
                a, b = line_span(self.src, rest[0].start_byte, rest[-1].end_byte)
                self.edit(a, b, b'')
        new = body.text
        if body.type == 'compound_statement':
            inner = [c for c in body.named_children]
            declared = [c for c in inner if c.type == 'declaration']
            names = set()
            for d in declared:
                names |= {text(x) for x in self.declared(d)}
            clash = names & set().union(*[self.names_in(c) for c in outer.named_children if c != node], set())
            clash |= names & self.parameters(outer)
            keep = clash or any(SCOPES.search(text(d).split('=')[0]) for d in declared) or \
                (outer.type == 'case_statement' and declared) or any(c.type == 'using_declaration' for c in inner)
            if not keep:
                new = body.text[1:-1].strip(b'\n')
                new = new.rstrip().lstrip(b' ') if new.strip() else b''
                # One level out: both branches of the source are indented by two.
                lines = new.split(b'\n')
                new = b'\n'.join([lines[0]] + [l[2:] if l.startswith(b'  ') and not l.startswith(b'#') else l for l in lines[1:]])
                if not new:
                    return self.drop(node)
        if outer.type == 'compound_statement' and outer.parent.type == 'function_definition' and self.ends(body):
            # `return;` as the last thing in a function does nothing, and would cut off what another patch adds after it.
            new = re.sub(rb'(?:^|(?<=\n)|(?<=[ {]))[ ]*return;\s*(?=\}?$)', b'', new).rstrip()
            if not new or new == b'{':
                return self.drop(node)
        self.edit(node.start_byte, node.end_byte, new)

    def declared(self, declaration):
        out = []
        for c in declaration.children_by_field_name('declarator'):
            while c is not None and c.type != 'identifier':
                c = c.child_by_field_name('declarator') or next((x for x in c.named_children if x.type == 'identifier' or
                                                                 x.type.endswith('declarator')), None)
            if c is not None:
                out.append(c)
        return out

    def parameters(self, node):
        while node is not None and node.type not in ('function_definition', 'lambda_expression'):
            node = node.parent
        d = node.child_by_field_name('declarator') if node is not None else None
        return self.names_in(d) if d is not None else set()

    def fold_variable(self, init, value):
        """const bool on = true: every use of the variable is a constant too, and the variable goes."""
        declaration = init.parent
        name = init.child_by_field_name('declarator')
        if declaration.type != 'declaration' or not re.match(r'(static )?const(expr)? bool ', text(declaration)) or \
                len(declaration.children_by_field_name('declarator')) != 1 or name.type != 'identifier' or declaration.parent.type != 'compound_statement':
            self.fail(declaration, 'a variable that may change')
        scope, wanted = declaration.parent, text(name)
        start = declaration.start_byte
        self.drop(declaration)
        while True:
            root = parse(self.src).root_node
            scope = root.descendant_for_byte_range(start - 1, start)
            while scope.type != 'compound_statement':
                scope = scope.parent
            stack, use = [scope], None
            while stack and use is None:
                n = stack.pop()
                if n.type == 'identifier' and text(n) == wanted and n.start_byte >= start:
                    use = n
                stack.extend(n.children)
            if use is None:
                return
            self.fold(use, value)


def fold_cpp(src, features, path, old=b''):
    f = Folder(src, features, path, old)
    out = f.run()
    if out == src:
        return src
    if errors(out) > errors(src):
        raise Unknown(f'{path}: the result is not C++ any more')
    if f.touched:
        out = clang_format(out, sorted({(out.count(b'\n', 0, a) + 1, out.count(b'\n', 0, max(a, b - 1)) + 1) for a, b in f.touched}), path)
    if b'RuntimeEnabledFeatures' not in out:         # An #include only the feature's own name needed.
        out = out.replace(b'#include "third_party/blink/renderer/platform/runtime_enabled_features.h"\n', b'')
    return out


def unused(src):
    """(function, name) of locals and file-local functions that nothing uses, which Chromium's build doesn't allow."""
    root, out, defined = parse(src).root_node, set(), []
    words = {}
    def count(node, into):
        stack = [node]
        while stack:
            n = stack.pop()
            if n.type in ('identifier', 'field_identifier', 'type_identifier', 'preproc_arg') or not n.children:
                for w in re.findall(r'\w+', text(n)):
                    into[w] = into.get(w, 0) + 1
            else:
                stack.extend(n.children)
    count(root, words)
    stack = [(root, False)]
    while stack:
        n, local = stack.pop()
        if n.type == 'namespace_definition':
            local = local or n.child_by_field_name('name') is None
        if n.type == 'function_definition':
            d = n.child_by_field_name('declarator')
            while d is not None and d.type != 'function_declarator':
                d = d.child_by_field_name('declarator') or next((x for x in d.named_children if x.type.endswith('declarator')), None)
            name = text(d.child_by_field_name('declarator')) if d is not None else '?'
            if (local or text(n).startswith('static ')) and re.fullmatch(r'\w+', name) and words.get(name) == 1:
                out.add(('', name))
            inside = {}
            count(n, inside)
            todo = [n]
            while todo:
                x = todo.pop()
                if x.type == 'declaration' and x.parent.type in ('compound_statement', 'case_statement'):
                    for v in Folder.declared(None, x):
                        if inside.get(text(v)) == 1 and not SCOPES.search(text(x)) and 'maybe_unused' not in text(x):
                            out.add((name, text(v)))
                todo.extend(x.children)
            continue
        stack.extend((c, local) for c in n.children)
    return out


def clang_format(src, ranges, path):
    lines = [f'--lines={a}:{b}' for a, b in ranges]
    r = subprocess.run(['clang-format', '--style=Chromium', f'--assume-filename={os.path.basename(path)}', '--sort-includes=0', *lines],
                       input=src, capture_output=True)
    if r.returncode:
        raise Unknown(f'clang-format: {r.stderr.decode()[:300]}')
    return r.stdout


# ---------------------------------------------------------------- the other files

def json5_blocks(src):
    """(start, end, text) of each { ... } entry of the "data" list, with the comment lines right above it."""
    for m in re.finditer(r'(?m)^    \{\n(?:.*\n)*?    \},?\n', src):
        start = m.start()
        while (up := src.rfind('\n', 0, start - 1) + 1) < start and src[up:start].startswith('    //'):
            start = up
        yield start, m.end(), src[m.start():m.end()]


def features_of(src):
    """The proposal features in runtime_enabled_features.json5: those a family switch turns on."""
    return [re.search(r'(?m)^      name: "(\w+)"', b)[1] for _, _, b in json5_blocks(src) if re.search(rf'implied_by: \["{FAMILY}"\]', b)]


def cut(src, start, end):
    return src[:start] + src[end:]


def convert_features(src, features, kind):
    for start, end, block in reversed(list(json5_blocks(src))):
        name = re.search(r'(?m)^      name: "(\w+)"', block)
        name = name[1] if name else ''
        if re.fullmatch(FAMILY, name) or (kind == 'no-flag' and name in features):
            src = cut(src, start, end)
        elif kind == 'experimental':
            new = re.sub(rf'(?m)^      implied_by: \["{FAMILY}"\],\n', '', block)
            if name in features and (new == block or 'implied_by' in new or '      status: "experimental",\n' not in new):
                raise Unknown(f'{FEATURES}: {name} would not be turned on by Experimental Web Platform features alone')
            src = src[:end - len(block)] + new + src[end:]
        elif any(re.search(rf'implied_by: \[.*"{f}"', block) for f in features):
            # A Chromium feature that ours turns on: with ours always on, it has to be on too.
            new = re.sub(r'(?m)^(?:      // .*\n)*(?=      implied_by: \["\w+"\],\n)', '', block)
            new, n = re.subn(rf'(?m)^      implied_by: \["(?:{"|".join(features)})"\],\n', '', new)
            new, m = re.subn(r'(?m)^      status: "experimental",\n', '      status: "stable",\n', new)
            if n != 1 or m != 1:
                raise Unknown(f'{FEATURES}: {name} is implied by the feature in a way this script does not know')
            src = src[:end - len(block)] + new + src[end:]
    return src


def no_flag_json5(src, features):
    names = '|'.join(features)
    src = re.sub(rf'(?m)^\s*(?:runtime_flag|runtimeEnabled): "(?:{names})",?\n', '', src)
    src = re.sub(rf'(,\s*|\{{\s*)(?:runtime_flag|runtimeEnabled): "(?:{names})"(?=\s*[,}}])', lambda m: m[1] if m[1][0] == '{' else '', src)
    src = re.sub(rf'(?m)^\s*depends_on: \["(?:{names})"\],?\n', '', src)
    # Keywords behind a feature, Feature: ["keyword", ...], join the property's own list, after the ones it has.
    for start, end, block in reversed(list(json5_blocks(src))):
        m = re.search(r'(?m)((?:^ *//.*\n)*)^      runtime_enabled_keywords: \{\n((?:.*\n)*?)^      \},?\n', block)
        if not m or not re.search(rf'\b(?:{names}):', m[2]):
            continue
        entry = rf'(?m)((?:^ *//.*\n)*)^ *(?:{names}): \[([^\]]*)\],?\n'
        words = [w for e in re.finditer(entry, m[2]) for w in re.findall(r'"([^"]+)"', e[2])]
        rest = re.sub(entry, '', m[2])
        notes = '' if rest.strip() else m[1]
        notes += ''.join(re.sub(r'(?m)^ *', '      ', e[1]) for e in re.finditer(entry, m[2]) if e[1]).rstrip(' ')
        new = block.replace(m[0], m[0].replace(m[2], rest) if rest.strip() else '')
        k = re.search(r'(?m)^      keywords: \[([^\]]*)\],?\n', new)
        if not k or not words or len(re.findall(r'(?m)^      keywords: ', new)) != 1:
            raise Unknown('css_properties.json5: a property with a keyword of the feature has no list of keywords')
        every = re.findall(r'"([^"]+)"', k[1])
        every += [w for w in words if w not in every]
        one = '      keywords: [' + ', '.join(f'"{w}"' for w in every) + '],\n'
        if len(one) > 81:
            lines = ['       ']
            for w in every:
                if len(lines[-1]) + len(w) + 4 > 80:
                    lines.append('       ')
                lines[-1] += f' "{w}",'
            one = '      keywords: [\n' + '\n'.join(lines) + '\n      ],\n'
        new = new[:k.start()] + notes + one + new[k.end():]
        src = src[:end - len(block)] + new + src[end:]
    return src


def no_flag_idl(src, features):
    names = '|'.join(features)
    use = rf'RuntimeEnabled\s*=\s*(?:{names})\b'
    src = re.sub(rf'(?m)^\s*\[\s*{use}\s*\]\s*\n', '', src)                # alone on its line
    src = re.sub(rf'\[\s*{use}\s*\]\s*', '', src)
    src = re.sub(rf'(?m)^\s*{use},?[ \t]*\n', '', src)                     # one attribute a line
    src = re.sub(rf'{use}\s*,\s*', '', src)
    src = re.sub(rf',\s*{use}(?=\s*[,\]])', '', src)
    src = re.sub(r',(\s*\n\s*\](?=\s*(?:partial |callback )?(?:interface|dictionary|namespace)))', r'\1', src)
    return re.sub(r'(?m)^\[\s*\]\s*', '', src)


def css(src, features, kind):
    names = '|'.join(features)
    if kind == 'experimental':
        return re.sub(rf'(blink-feature\((?:{names})\)) or blink-feature\({FAMILY}\)', r'\1', src)
    out = src
    while m := re.search(rf'(?m)^([ \t]*)@supports blink-feature\((?:{names})\)(?: or blink-feature\({FAMILY}\))? \{{\n', out):
        depth, at = 1, m.end()                       # The block's own }, past any in a comment or a string.
        for t in re.compile(r'/\*.*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[{}]', re.S).finditer(out, at):
            depth += {'{': 1, '}': -1}.get(t[0], 0)
            if not depth:
                break
        if depth or out[t.end():t.end() + 1] != '\n' or out[t.start() - 1] not in '\n ':
            raise Unknown('an @supports block in a style sheet does not end as expected')
        body = out[m.end():out.rindex('\n', 0, t.end()) + 1]
        lines = body.split('\n')
        if all(not l or l.startswith(m[1] + '  ') for l in lines):
            body = '\n'.join(l[2:] for l in lines)
        out = out[:m.start()] + body + out[t.end() + 1:]
    return out


def switch_free(path, old, new):
    """A file of the family's chrome://flags entry, without that entry."""
    if path.endswith('histograms/enums.xml'):
        return re.sub(rf'(?m)^  <int value="-?\d+" label="{FAMILY}:(?:en|dis)abled"/>\n', '', new)
    if path.startswith('chrome/browser/') and os.path.basename(path) in (
            'about_flags.cc', 'flag_descriptions.h', 'flag-metadata.json', 'flag-never-expire-list.json'):
        out = re.sub(r'(?m)^  "enable-(?:html|css|javascript)-additions",\n', '', new)
        out = re.sub(r'(?m)^  \{\n    "name": "enable-(?:html|css|javascript)-additions",\n(?:    .*\n)*?  \},\n', '', out)
        out = re.sub(rf'(?m)^inline constexpr char k{FAMILY}Name\[\] = .*\ninline constexpr char k{FAMILY}Description\[\] =\n(?:    ".*\n)+\n', '', out)
        out = re.sub(r'(?m)^    \{"enable-(?:html|css|javascript)-additions", .*\n(?:     .*\n)+', '', out)
        return out
    return new


def twin(path):
    return path.replace('/web_tests/webexposed/', '/web_tests/virtual/stable/webexposed/')


def listing(s):
    """A webexposed listing as [(block, line)]. A line at the left starts a block (an interface, an element); its members are
    indented. A block is known by its section too, a line in [brackets]: <common> is in the HTML and the SVG one."""
    out, section, head = [], '', ''
    for l in s.split('\n'):
        if l.startswith('['):
            section, head = l, l
        elif l and not l[0].isspace():
            head = l
        out.append(((section, head), l))
    return out


def add_listed(before, after, stable):
    """The lines a patch adds to a webexposed listing, added to the listing of the stable features too."""
    import difflib
    a, b, s = listing(before), listing(after), listing(stable)
    ops = difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes()
    if any(tag in ('delete', 'replace') for tag, *_ in ops):
        raise Unknown('a webexposed listing loses lines')
    for tag, _, _, j1, j2 in ops:
        for j in range(j1, j2) if tag == 'insert' else ():
            block, line = b[j]
            if b[j] in s:
                continue
            first = next(i for i, x in enumerate(b) if x[0] == block)
            if (block, block[1]) in s:               # After the nearest member above it that is in the stable block too.
                above = next(x for x in reversed(b[first:j]) if x in s)
                if s.count(above) != 1:
                    raise Unknown(f'two places for {line.strip()!r} in the stable webexposed listing')
                s.insert(s.index(above) + 1, b[j])
                continue
            # The whole block is new there: ours, or one of a Chromium feature that ours makes stable.
            whole = [x for x in b if x[0] == block]
            above = next((x[0] for x in reversed(b[:first]) if x[0][0] == block[0] and x in s), None)
            if above is None:
                raise Unknown(f'no place for {block[1]!r} in the stable webexposed listing')
            at = max(i for i, x in enumerate(s) if x[0] == above) + 1
            s[at:at] = whole
    return '\n'.join(l for _, l in s)


def convert(kind, before, after, features, fixes, warn):
    """The files a patch leaves, as this kind of patch would leave them. before/after: {path: bytes}."""
    out = {}
    names = '|'.join(features)
    for path, data in after.items():
        old = before.get(path)
        if data == old:
            out[path] = data
            continue
        ext = os.path.splitext(path)[1]
        try:
            s = data.decode()
        except UnicodeDecodeError:
            out[path] = data
            continue
        tests = '/web_tests/' in path
        s = switch_free(path, old, s)
        if path == FEATURES:
            s = convert_features(s, features, kind)
        elif tests:
            pass
        elif ext == '.css':
            s = css(s, features, kind)
        elif kind == 'no-flag':
            if ext == '.json5':
                s = no_flag_json5(s, features)
            elif ext == '.idl':
                s = no_flag_idl(s, features)
            elif ext in ('.cc', '.h', '.mm'):
                s = fold_cpp(s.encode(), features, path, old or b'').decode()
        for fix in fixes:
            if fix['file'] == os.path.basename(path) and kind in fix.get('kinds', ['no-flag']):
                if fix['old'] in s:
                    s = s.replace(fix['old'], fix['new'])
                elif fix.get('own', True) and any(l.strip() and not re.match(r'\s*(?://|/?\*)', l) for l in fix['old'].split('\n')[:-1]):
                    raise Unknown(f"{path}: config/patch-kinds.json no longer matches: {fix['old'][:70]!r}")
                elif fix.get('own', True):
                    warn(f"{path}: config/patch-kinds.json no longer matches: {fix['old'][:70]!r}")
        if kind == 'no-flag' and ext in ('.cc', '.h', '.mm') and not tests and s != data.decode():
            for function, name in sorted(unused(s.encode()) - unused(data)):
                raise Unknown(f'{path}: nothing uses {name} any more' + (f' in {function}' if function else ''))
        # Nothing of the family's switch may be left, and in the patch with no flag nothing of the feature.
        def line_of(m):
            return f'{path}:{s.count(chr(10), 0, m.start()) + 1}'
        if m := re.search(rf'\b{FAMILY}\b(?!/)|enable-(?:html|css|javascript)-additions', s):
            raise Unknown(f'{line_of(m)}: still has the family switch')
        if kind == 'no-flag' and not tests:
            code = re.sub(r'(?m)(?:^|(?<=\s))//.*$', '', s) if ext != '.css' else re.sub(r'/\*.*?\*/', lambda c: '\n' * c[0].count('\n'), s, flags=re.S)
            if m := re.search(rf'RuntimeEnabledFeatures::\s*(?:Set)?(?:{names})Enabled|features::k(?:{names})\b|RuntimeEnabled\s*=\s*(?:{names})\b|'
                              rf'Scoped(?:{names})ForTest|blink-feature\((?:{names})\)|'
                              rf'(?:runtime_flag|runtimeEnabled|depends_on|implied_by): *(?:\[[^\]]*)?"(?:{names})"|^ *(?:{names}): \[', code, re.M):
                raise Unknown(f'{path}:{code.count(chr(10), 0, m.start()) + 1}: still has the feature: {m[0]!r}')
            # Comments that may still talk about the flag: for a person to look at.
            known = {l.strip() for l in (old or b'').decode().split('\n')}
            for m in re.finditer(r'(?m)(?:^[ \t]*//.*\n)+|/\*.*?\*/|/\*(?:.*\n)*?.*?\*/', s):
                if all(l.strip() in known for l in m[0].split('\n')):
                    continue
                words = re.sub(r'\s*\n\s*(?://+|\*)?\s*', ' ', m[0])
                words = re.sub(r'https?://\S+', '', words)
                if re.search(rf'RuntimeEnabledFeatures|(?:{names})Enabled|\b(?-i:{names})\b[^.]*\b(?:enabled|disabled|feature|flag|on|off|only|parses)\b|'
                             rf'\b(?:with|without|unless|when|while|only|behind|by|if|either)\b[^.]*(?:\b(?-i:{names})\b|\b(?:the|either|this) (?:runtime )?feature\b)|'
                             r'runtime (?:feature|flag)|behind a flag|feature (?:is |are )?(?:on|off|enabled|disabled)\b', words, re.I):
                    warn(f'{line_of(m)}: comment: {words.strip()[:300]}')
        out[path] = s.encode()
    if kind == 'no-flag':
        for path in [p for p in after if '/web_tests/webexposed/' in p and after[p] != before.get(p)]:
            t = twin(path)
            if t in after:
                out[t] = add_listed(before[path].decode(), after[path].decode(), after[t].decode()).encode()
    return out


# ---------------------------------------------------------------- one proposal

def patch_paths(patch):
    return sorted(set(re.findall(r'(?m)^diff --git a/(\S+) b/', patch)) | set(re.findall(r'(?m)^diff --git a/\S+ b/(\S+)$', patch)))


def patch_version(patch):
    """The same as Get-PatchTextVersion in daily/flaky.ps1."""
    lines = [l for l in re.split(r'\r\n|\n|\r', patch) if re.match(r'(diff --git |[+-])', l) and not re.match(r'(\+\+\+|---) ', l)]
    s = '\n'.join(lines)
    s = re.sub(r'Web Platform Incubator|(?<![A-Za-z0-9_])WPI(?![A-Za-z0-9_])', 'Project Incubator', s)
    s = re.sub(r'Web Platform([ \t]*"?\r?\n[+ -]?[ \t]*(?://+|#|\*|")?[ \t]*)Incubator', r'Project\1Incubator', s)
    return hashlib.sha256(s.encode()).hexdigest()[:16]


NOTE = {'no-flag': 'This version has no runtime flag: the feature is always on.',
        'experimental': "Behind the {f} runtime feature, which Chromium's\nExperimental Web Platform features flag turns on."}


def message(patch, kind, features, fixes=()):
    """The published patch's commit message, with this kind's flag in place of the sentence about the family's."""
    head = patch.split('\n---\n', 1)[0]
    subject = re.search(r'(?m)^Subject: (.*(?:\n[ \t].*)*)', head)[1]
    subject = re.sub(r'\n[ \t]', ' ', subject)
    subject = re.sub(r'^\[PATCH\] ', '', subject)
    body = head.split('\n\n', 1)[1] if '\n\n' in head else ''
    names = '|'.join(features)
    about = rf'(?:runtime\s+(?:feature|flag)|[Gg]ated|[Bb]ehind|implied\s+by|\b(?:{names})\b|chrome://flags)'
    keep = []
    for paragraph in re.split(r'\n{2,}', body.strip('\n')):
        parts = re.split(r'(?<=[.])(?=\s+[A-Z*-])|(?<=\)\.)(?=\s+[a-z])|(?<=/)(?=\n[A-Z])', paragraph)
        # Only a sentence that is about nothing but the flag goes; one that also describes the change loses that clause.
        kept = []
        for p in parts:
            q = p.strip()
            if re.match(rf'(?:- )?(?:(?:All |It is |It\'s )?(?:[Gg]ated|[Bb]ehind)\b|(?:{names})\b[^.]*(?:feature|implied))', q):
                tail = re.search(r'; (?!(?:stacked|with it off)).*', q, re.S)
                if tail:
                    rest = tail[0][2:]
                    kept.append((p[:len(p) - len(p.lstrip())] or '') + rest[0].upper() + rest[1:])
                continue
            q2 = re.sub(rf',?\s*(?:gated\s+on|behind)\s+(?:the\s+)?(?:{names})(?:\s+runtime)?(?:\s+(?:feature|flag))?(?:,?\s*\(?implied\s+by[^).:]*(?:switch|Additions)\)?)?(?=[.:]|$)', '', p)
            kept.append(q2)
        t = ''.join(kept).strip('\n')
        if t.strip():
            keep.append(t.lstrip(' '))
    body = '\n\n'.join(keep)
    for fix in fixes:
        if fix['file'] == 'COMMIT_MSG' and fix.get('own', True) and kind in fix.get('kinds', ['no-flag']):
            if fix['old'] not in body:
                raise Unknown(f"the commit message: config/patch-kinds.json no longer matches: {fix['old'][:70]!r}")
            body = body.replace(fix['old'], fix['new'])
    if re.search(rf'\b{FAMILY}\b(?!/)', body) or (kind == 'no-flag' and re.search(r'runtime\s+(?:feature|flag)|chrome://flags', body)):
        raise Unknown('the commit message still describes the flag: ' + body[-300:])
    return f"{subject}\n\n{body}\n\n{NOTE[kind].format(f=' and '.join(features))}\n"


def write_tree(folder, files, previous):
    for p in previous:
        if p not in files:
            os.remove(os.path.join(folder, p))
    for p, data in files.items():
        if previous.get(p) != data:
            full = os.path.join(folder, p)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, 'wb') as f:
                f.write(data)


def read_tree(folder, paths):
    out = {}
    for p in paths:
        full = os.path.join(folder, p)
        if os.path.isfile(full):
            with open(full, 'rb') as f:
                out[p] = f.read()
    return out


def make(chromium, chain, revision, fixes, warn):
    """{kind: patch text}. chain: [(name, patch text)], the patches it builds on first, this one last."""
    paths = sorted({p for _, t in chain for p in patch_paths(t)})
    base = chromium.files(revision, sorted(set(paths) | {twin(p) for p in paths}) + ['.gitattributes'])
    who = {'GIT_AUTHOR_NAME': 'x', 'GIT_AUTHOR_EMAIL': 'x@x', 'GIT_COMMITTER_NAME': 'x', 'GIT_COMMITTER_EMAIL': 'x@x',
           'GIT_AUTHOR_DATE': '2026-01-01T00:00:00Z', 'GIT_COMMITTER_DATE': '2026-01-01T00:00:00Z'}
    made = {}
    with tempfile.TemporaryDirectory() as tmp:
        git('init', '-q', cwd=tmp)
        write_tree(tmp, base, {})
        everything = sorted(set(paths) | set(base))
        stages = [base]
        # A patch can need another one only to be used (tooltip-template). If it applies alone, it's converted alone.
        if len(chain) > 1 and not subprocess.run(['git', 'apply', '--check', '-'], cwd=tmp, input=chain[-1][1].encode(), capture_output=True).returncode:
            chain = chain[-1:]
        for name, patch in chain:
            r = subprocess.run(['git', 'apply', '--whitespace=nowarn', '-'], cwd=tmp, input=patch.encode(), capture_output=True)
            if r.returncode:
                raise Unknown(f'{name} does not apply to {revision[:10]}: {r.stderr.decode()[:300]}')
            stages.append(read_tree(tmp, everything))
        for kind in KINDS:
            # Each patch in turn, as this kind leaves it. The features of the ones below are folded in this one too.
            features, tree, below = [], base, base
            for before, after in zip(stages, stages[1:]):
                features = features_of(after[FEATURES].decode()) if FEATURES in after else []
                if not features:
                    raise Unknown('found no feature that the family switch turns on')
                below, tree = tree, convert(kind, base, after, features, fixes, warn if after is stages[-1] else lambda _: None)
            own = [f for f in features if f not in features_of(stages[-2].get(FEATURES, b'').decode())] or features
            head = chain[-1][1].split('\n\n', 1)[0]
            author = re.search(r'(?m)^From: (.*) <(.*)>$', head)
            date = re.search(r'(?m)^Date: (.*)$', head)[1]
            env = {**who, 'GIT_AUTHOR_NAME': author[1], 'GIT_AUTHOR_EMAIL': author[2], 'GIT_AUTHOR_DATE': date,
                   'GIT_COMMITTER_NAME': author[1], 'GIT_COMMITTER_EMAIL': author[2], 'GIT_COMMITTER_DATE': date}
            work = os.path.join(tmp, '.kinds-' + kind)
            os.mkdir(work)
            git('init', '-q', cwd=work)
            write_tree(work, below, {})
            git('add', '-A', '-f', cwd=work)
            git('commit', '-q', '-m', 'base', cwd=work, env=who)
            write_tree(work, tree, below)
            git('add', '-A', '-f', cwd=work)
            git('commit', '-q', '-F', '-', cwd=work, data=message(chain[-1][1], kind, own, fixes).encode(), env=env)
            git('diff', '--check', 'HEAD~1', 'HEAD', '--', '*.cc', '*.h', '*.idl', '*.json5', '*.css', cwd=work)
            text_ = git('format-patch', '-1', '--stdout', '--binary', '--no-signature', cwd=work).decode()
            made[kind] = text_
    return made


def load(path):
    with open(path, encoding='utf-8-sig') as f:
        return json.load(f)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--chromium', required=True)
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--out', help='write the patches here, and leave the repository alone')
    parser.add_argument('--force', action='store_true', help='make them again even when they are up to date')
    parser.add_argument('repo')
    parser.add_argument('proposal', nargs='*')
    o = parser.parse_args()
    config = load(os.path.join(TOOLS, '../config/patch-kinds.json'))
    fixes = config['fixes']
    kinds = {k: s for k, s in KINDS.items() if o.out or k in config['publish']}
    archived = {a['folder'] if isinstance(a, dict) and 'folder' in a else a.get('name') if isinstance(a, dict) else a
                for a in load(os.path.join(o.repo, '_data/archived.json'))} if os.path.exists(os.path.join(o.repo, '_data/archived.json')) else set()
    names = o.proposal or sorted(n for n in os.listdir(o.repo) if os.path.exists(f'{o.repo}/{n}/patch/{n}.patch') and n not in archived)
    chromium, bad = Chromium(os.path.abspath(o.chromium)), 0
    def find(name):
        for root in [o.repo, *[os.path.join(os.path.dirname(os.path.abspath(o.repo)), d) for d in ('HTML-Additions', 'CSS-Additions', 'JavaScript-Additions')]]:
            f = f'{root}/{name}/patch/{name}.patch'
            if os.path.exists(f):
                return f
        raise Trouble(f'needs {name}, which is not here')
    def read(path):
        with open(path, encoding='utf-8', newline='') as f:
            return f.read()
    for name in names:
        folder = f'{o.repo}/{name}/patch'
        meta, patch = load(f'{folder}/patch.json'), read(f'{folder}/{name}.patch')
        warnings = []
        def warn(w):
            if w not in warnings:
                warnings.append(w)
        try:
            chain, todo = [(name, patch)], list(meta.get('depends_on') or [])
            while todo:
                need = todo.pop()
                file = find(need)
                chain.insert(0, (need, read(file)))
                todo += load(os.path.dirname(file) + '/patch.json').get('depends_on') or []
            version = '+'.join(patch_version(t) for _, t in reversed(chain))
            own = {k: v for k, v in fixes.items() if k in [n for n, _ in chain]}
            stamp = hashlib.sha256((str(VERSION) + json.dumps(own, sort_keys=True)).encode()).hexdigest()[:8]
            fresh = all((meta.get('kinds') or {}).get(k, {}).get('made_from') == version and meta['kinds'][k].get('made_by') == stamp
                        and meta['kinds'][k].get('chromium_revision') == meta['chromium_revision']
                        and os.path.exists(f'{folder}/{name}{s}.patch') for k, s in kinds.items())
            if fresh and not o.force and not o.out:
                continue
            if o.check:
                print(f'{name}: out of date')
                bad += 1
                continue
            made = make(chromium, chain, meta['chromium_revision'], [{**f, 'own': n == name} for n, _ in chain for f in fixes.get(n, [])], warn)
        except (Unknown, Trouble) as e:
            bad += 1
            print(f'{name}: FAILED {e}')
            if isinstance(e, Unknown) and not o.out and not o.check:
                for k, s in kinds.items():
                    if os.path.exists(f'{folder}/{name}{s}.patch'):
                        os.remove(f'{folder}/{name}{s}.patch')
                if any([(meta.get('kinds') or {}).pop(k, None) for k in kinds]):   # not a Firefox patch's, which is written by hand
                    if not meta['kinds']:
                        del meta['kinds']
                    save(f'{folder}/patch.json', meta)
            continue
        for w in warnings:
            print(f'{name}: note: {w}')
        for kind, s in kinds.items():
            target = f'{o.out or folder}/{name}{s}.patch'
            changed = not os.path.exists(target) or patch_version(read(target)) != patch_version(made[kind])
            with open(target, 'w', encoding='utf-8', newline='') as f:
                f.write(made[kind])
            if not o.out:
                if 'kinds' not in meta:              # Near the top, away from the lines that every test run changes.
                    first, *rest = meta.items()
                    meta = dict([first, ('kinds', {}), *rest])
                entry = meta['kinds'].get(kind, {})
                if changed or 'written' not in entry or entry.get('chromium_revision') != meta['chromium_revision']:
                    built = {} if changed or 'built' not in entry else {'built': entry['built']}   # the same code on another Chromium
                    entry = {**built, 'written': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}
                entry.update(chromium_revision=meta['chromium_revision'], made_from=version, made_by=stamp)
                meta['kinds'][kind] = entry
        if not o.out:
            save(f'{folder}/patch.json', meta)
        print(f'{name}: made')
    sys.exit(1 if bad else 0)


def save(path, meta):
    with open(path, 'w', encoding='utf-8', newline='') as f:
        f.write(json.dumps(meta, indent=2, ensure_ascii=False) + '\n')


if __name__ == '__main__':
    main()
