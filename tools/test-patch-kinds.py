#!/usr/bin/env python3
"""Checks tools/patch-kinds.py on small pieces of code. Needs the same packages, and no Chromium."""
import difflib
import importlib.util
import os
import sys

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('kinds', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'patch-kinds.py'))
k = importlib.util.module_from_spec(spec)
spec.loader.exec_module(k)
bad = 0


def same(what, got, want):
    global bad
    if got != want:
        bad += 1
        print(f'FAILED {what}\n--- got\n{got}\n--- want\n{want}')


def cpp(body, old=''):
    return k.fold_cpp(('void F() {\n' + body + '}\n').encode(), ['Foo'], 'a.cc', ('void F() {\n' + old + '}\n').encode()).decode()[11:-2]


def stops(what, call):
    global bad
    try:
        call()
    except k.Unknown:
        return
    bad += 1
    print(f'FAILED {what}: should have stopped')


ON = 'RuntimeEnabledFeatures::FooEnabled()'
same('and', cpp(f'  if ({ON} && x) {{\n    A();\n  }}\n'), '  if (x) {\n    A();\n  }\n')
same('not or', cpp(f'  if (!{ON} || x) {{\n    return;\n  }}\n  A();\n'), '  if (x) {\n    return;\n  }\n  A();\n')
same('or drops the test', cpp(f'  if (x || {ON}) {{\n    A();\n  }}\n'), '  A();\n')
same('else', cpp(f'  if ({ON}) {{\n    A();\n  }} else {{\n    B();\n  }}\n'), '  A();\n')
same('code after a return', cpp(f'  if ({ON}) {{\n    return A();\n  }}\n  return B();\n'), '  return A();\n')
same('a last return', cpp(f'  if ({ON}) {{\n    A();\n    return;\n  }}\n  // Theirs.\n', '  // Theirs.\n'), '  A();\n  // Theirs.\n')
same('early out', cpp(f'  // Ours.\n  if (!{ON}) {{\n    return;\n  }}\n  A();\n'), '  A();\n')
same("Chromium's comment stays", cpp(f'  // Theirs.\n  if (!{ON}) {{\n    return;\n  }}\n  A();\n', '  // Theirs.\n  A();\n'), '  // Theirs.\n  A();\n')
same('variable', cpp(f'  const bool on = {ON};\n  A(on && x);\n'), '  A(x);\n')
same('names that clash keep their block', cpp(f'  int a = 1;\n  if ({ON}) {{\n    int a = 2;\n    A(a);\n  }}\n  A(a);\n'),
     '  int a = 1;\n  {\n    int a = 2;\n    A(a);\n  }\n  A(a);\n')
same('helper', k.fold_cpp(('namespace {\nbool FooOn() {\n  return ' + ON + ';\n}\n\nint g;\n}  // namespace\nvoid F() {\n  if (!FooOn() || x) {\n    A();\n  }\n}\n').encode(), ['Foo'], 'a.cc').decode(),
     'namespace {\nint g;\n}  // namespace\nvoid F() {\n  if (x) {\n    A();\n  }\n}\n')
stops('a call that may do something', lambda: cpp(f'  if (Change() || {ON}) {{\n    A();\n  }}\n'))
stops('a variable that may change', lambda: cpp(f'  bool on = {ON};\n  on = x;\n'))
same('unused', k.unused(b'namespace {\nvoid G() {}\n}\nvoid F() {\n  int a = 1;\n  int b = 2;\n  A(b);\n}\n'), {('', 'G'), ('F', 'a')})

PROPERTY = '''    {
      name: "float",
      keywords: ["none", "left"],
%s      typedom_types: ["Keyword"],
    },
'''
same('keywords', k.no_flag_json5(PROPERTY % '      // Ours.\n      runtime_enabled_keywords: {\n        Foo: ["note"],\n      },\n', ['Foo']),
     (PROPERTY % '').replace('      keywords: ["none", "left"]', '      // Ours.\n      keywords: ["none", "left", "note"]'))
same("Chromium's own keywords stay", k.no_flag_json5(PROPERTY % '      runtime_enabled_keywords: {\n        Bar: ["x"],\n        Foo: ["note"],\n      },\n', ['Foo']),
     (PROPERTY % '      runtime_enabled_keywords: {\n        Bar: ["x"],\n      },\n').replace('"left"', '"left", "note"'))

LIST = '[HTML]\nnamespace h\n<common>\n    a\n    c\nhtml element x\n    b\n[SVG]\nnamespace s\n<common>\n    a\n    c'
NEW = LIST.replace('    a\n    c', '    a\n    ab\n    c').replace('html element x', 'html element n\n    q\nhtml element x')
same('listing', k.add_listed(LIST, NEW, LIST.replace('    c\n', '')), NEW.replace('    c\n', ''))

ENTRY = '    {\n      name: "%s",\n      status: "experimental",\n%s    },\n'
FILE = '  data: [\n' + ENTRY % ('Foo', '      implied_by: ["HTMLAdditions"],\n') + ENTRY % ('HTMLAdditions', '') + ENTRY % ('Theirs', '      implied_by: ["Foo"],\n') + '  ],\n'
same('features', k.features_of(FILE), ['Foo'])
same('experimental', k.convert_features(FILE, ['Foo'], 'experimental'),
     '  data: [\n' + ENTRY % ('Foo', '') + ENTRY % ('Theirs', '      implied_by: ["Foo"],\n') + '  ],\n')
same('no flag', k.convert_features(FILE, ['Foo'], 'no-flag'), '  data: [\n' + (ENTRY % ('Theirs', '')).replace('experimental', 'stable') + '  ],\n')

# A patch that applies alone is converted alone, also when it needs another one to be used. Both add the same family switch.
class Files:
    def files(self, revision, paths):
        return {k.FEATURES: ('  data: [\n' + ENTRY % ('Theirs', '') + '  ],\n').encode()}


def patch(name):
    before = Files().files('', [])[k.FEATURES].decode()
    after = before.replace('  ],\n', ENTRY % ('HTMLAdditions', '') + ENTRY % (name, '      implied_by: ["HTMLAdditions"],\n') + '  ],\n')
    diff = ''.join(difflib.unified_diff(before.splitlines(True), after.splitlines(True), f'a/{k.FEATURES}', f'b/{k.FEATURES}'))
    return (f'From 0 Mon Sep 17 00:00:00 2001\nFrom: A <a@a>\nDate: Thu, 24 Dec 2026 03:58:59 -0800\nSubject: [PATCH] [WPI] {name}\n\n---\n\n'
            f'diff --git a/{k.FEATURES} b/{k.FEATURES}\nindex 1..2 100644\n{diff}'
            f'diff --git a/{name}.css b/{name}.css\nnew file mode 100644\nindex 0..1\n--- /dev/null\n+++ b/{name}.css\n@@ -0,0 +1 @@\n+a {{}}\n-- \n2.0\n')


one, two = patch('One'), patch('Two')
alone = k.make(Files(), [('two', two)], 'r' * 40, [], print)
same('needs another patch, applies alone', k.make(Files(), [('one', one), ('two', two)], 'r' * 40, [], print), alone)
print('FAILED' if bad else 'All passed')
sys.exit(1 if bad else 0)
