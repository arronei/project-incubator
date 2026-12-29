#!/usr/bin/env python3
"""Add a family's chrome://flags switch (Enable HTML Additions or Enable CSS Additions) to a Chromium checkout.

Usage, from Chromium's src folder:  python3 add-switch.py HTML|CSS|JavaScript [--feature Name --comment "..." --url URL]
       add-switch.py HTML|CSS|JavaScript --permit-only   just the flag-never-expire-list.json entry, for older patches

Every patch of a family carries this switch, byte for byte the same, so patches stack (see CLAUDE.md). It edits
about_flags.cc, flag_descriptions.h, flag-metadata.json, flag-never-expire-list.json and runtime_enabled_features.json5, and enums.xml (the entries
generate_flag_enums.py would add). Running it twice changes nothing.

With --feature, it also adds the proposal's own runtime feature, implied by the family's umbrella feature, in
alphabetical order, as its own hunk.
"""
import argparse
import ctypes
import hashlib
import re
import struct
import sys

FAMILIES = {
    'HTML': dict(
        what='new HTML "\n    "elements and attributes being explored by Web Platform Incubator.',
        about_anchor='    {"enable-experimental-web-platform-features",\n',
        about_after=True,
        desc_anchor='inline constexpr char kExperimentalWebPlatformFeaturesDescription[] =\n'
                    '    "Enables experimental Web Platform features that are in development.";\n\n',
        umbrella_before='    // Extra steps in HTML Agency Adoption algorithm to remove elements from the\n'),
    'CSS': dict(
        what='new CSS "\n    "properties, values, selectors and at-rules being explored by Web Platform "\n    "Incubator.',
        about_anchor='    {"enable-experimental-web-platform-features",\n',
        about_after=False,
        desc_anchor='inline constexpr char kExperimentalWebPlatformFeaturesName[] =',
        umbrella_before='    {\n      // Ship in M152, should be removed in M154.\n'
                        '      // https://drafts.csswg.org/css-color-5/#relative-alpha\n'),
    # Anchored away from the HTML and CSS entries, so the three switches never touch the same lines.
    'JavaScript': dict(
        what='new "\n    "JavaScript APIs being explored by Web Platform Incubator.',
        about_anchor='    {"enable-javascript-harmony", flag_descriptions::kJavascriptHarmonyName,\n',
        about_after=False,
        desc_anchor='inline constexpr char kJavascriptHarmonyName[] =',
        umbrella_before='    {\n      name: "JavaScriptCompileHintsPerFunctionMagicRuntime",\n'),
}
FEATURES = 'third_party/blink/renderer/platform/runtime_enabled_features.json5'


def read(path):
    return open(path, encoding='utf-8', newline='').read()


def write(path, text):
    open(path, 'w', encoding='utf-8', newline='').write(text)


def insert(path, anchor, block, after=False, done=None):
    text = read(path)
    if (done or block) in text:
        return
    if text.count(anchor) != 1:
        sys.exit(f'{path}: expected one "{anchor.strip()[:60]}", found {text.count(anchor)}')
    at = text.index(anchor) + (len(anchor) if after else 0)
    write(path, text[:at] + block + text[at:])


def switch(family):
    f = FAMILIES[family]
    lower, url = family.lower(), f'https://arronei.github.io/{family}-Additions/'
    # The HTML switch's text was written first; the CSS one follows its words.
    if family == 'HTML':
        desc = (f'inline constexpr char k{family}AdditionsName[] = "Enable {family} Additions";\n'
                f'inline constexpr char k{family}AdditionsDescription[] =\n'
                f'    "Turns on the {family} Additions proposals patched into this build: {f["what"]} See "\n'
                f'    "{url}";\n\n')
    else:
        desc = (f'inline constexpr char k{family}AdditionsName[] = "Enable {family} Additions";\n'
                f'inline constexpr char k{family}AdditionsDescription[] =\n'
                f'    "Turns on the {family} Additions proposals patched into this build: {f["what"]} See {url}";\n\n')
    entry = (f'    {{"enable-{lower}-additions", flag_descriptions::k{family}AdditionsName,\n'
             f'     flag_descriptions::k{family}AdditionsDescription, kOsAll,\n'
             f'     FEATURE_VALUE_TYPE(blink::features::k{family}Additions)}},\n')
    insert('chrome/browser/about_flags.cc', f['about_anchor'], entry, after=False)
    if f['about_after']:
        # The HTML entry goes after the experimental-web-platform-features entry: move it past that entry's lines.
        text = read('chrome/browser/about_flags.cc')
        if text.count(entry + f['about_anchor']) == 1:
            start = text.index(entry + f['about_anchor']) + len(entry)
            end = text.index('},\n', start) + 3
            text = text[:start - len(entry)] + text[start:end] + entry + text[end:]
            write('chrome/browser/about_flags.cc', text)
    insert('chrome/browser/flag_descriptions.h', f['desc_anchor'], desc, after=f['about_after'], done=f'k{family}AdditionsName[]')
    meta = read('chrome/browser/flag-metadata.json')
    name = f'enable-{lower}-additions'
    after = next(n for n in re.findall(r'^    "name": "([^"]+)",', meta, re.M) if n > name)
    insert('chrome/browser/flag-metadata.json', f'  {{\n    "name": "{after}",',
           f'  {{\n    "name": "{name}",\n'
           '    "owners": [ "//third_party/blink/renderer/OWNERS" ],\n'
           f'    // WPI: turns on the {family} Additions proposals patched into\n'
           '    // this build. Never upstreamed, so it doesn\'t expire.\n'
           '    "expiry_milestone": -1\n  },\n', done=f'"name": "{name}"')
    permit(family)
    insert(FEATURES, f['umbrella_before'],
           f'    // WPI: the Enable {family} Additions switch in chrome://flags.\n'
           f'    // Turns on every {family} Additions proposal patched into this build.\n'
           f'    // {url}\n'
           f'    {{\n      name: "{family}Additions",\n      status: "experimental",\n    }},\n',
           done=f'name: "{family}Additions",')
    add_enums(f'{family}Additions')


def permit(family):
    """AboutFlagsTest.OnlyPermittedFlagsNeverExpire: a flag with expiry_milestone -1 must be in this list, which another
    test wants in alphabetical order. The three switches land in different gaps, so they never conflict."""
    path = 'chrome/browser/flag-never-expire-list.json'
    name = f'enable-{family.lower()}-additions'
    after = next(n for n in re.findall(r'^  "([^"]+)"', read(path), re.M) if n > name)
    insert(path, f'  "{after}"', f'  "{name}",\n', done=f'  "{name}"')


def add_enums(feature):
    """The LoginCustomFlags entries generate_flag_enums.py would add, without needing the rest of the tree: the value
    is the low 32 bits of the MD5-based HashName in //tools/metrics/common/codegen_shared.py, as a signed int, and the
    entries are kept in numeric order."""
    path = 'tools/metrics/histograms/enums.xml'
    text = read(path)
    start = text.index('<enum name="LoginCustomFlags">')
    end = text.index('</enum>', start)
    for suffix in ('disabled', 'enabled'):
        label = f'{feature}:{suffix}'
        if f'label="{label}"' in text:
            continue
        value = ctypes.c_int32(struct.unpack('>Q', hashlib.md5(label.encode()).digest()[:8])[0]).value
        at = next((m.start() for m in re.finditer(r'^  <int value="(-?\d+)"', text[start:end], re.M)
                   if int(m.group(1)) > value), None)
        at = start + at if at is not None else end
        text = text[:at] + f'  <int value="{value}" label="{label}"/>\n' + text[at:]
        end = text.index('</enum>', start)
    write(path, text)

def feature(family, name, comment, url):
    text = read(FEATURES)
    if f'name: "{name}",' in text:
        return
    block = (f'    // WPI: {comment}\n    // {url}\n'
             f'    {{\n      name: "{name}",\n      status: "experimental",\n'
             f'      implied_by: ["{family}Additions"],\n    }},\n')
    # Before the first entry whose name sorts after ours, at the start of that entry's block (its comments included).
    names = [(m.start(), m.group(1)) for m in re.finditer(r'^      name: "([^"]+)",', text, re.M)]
    at = next(pos for pos, n in names if n.lower() > name.lower() and not n.endswith('Additions'))
    at = text.rindex('    {\n', 0, at)
    while text.rfind('\n', 0, at - 1) != -1 and text[text.rfind('\n', 0, at - 1) + 1:at].startswith('    //'):
        at = text.rfind('\n', 0, at - 1) + 1
    write(FEATURES, text[:at] + block + text[at:])


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('family', choices=FAMILIES)
    parser.add_argument('--feature')
    parser.add_argument('--comment', default='')
    parser.add_argument('--url', default='')
    parser.add_argument('--permit-only', action='store_true')
    args = parser.parse_args()
    if args.permit_only:
        permit(args.family)
        sys.exit()
    switch(args.family)
    if args.feature:
        feature(args.family, args.feature, args.comment, args.url)
