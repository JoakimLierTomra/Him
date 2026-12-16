#!/usr/bin/env python3
"""Copy Helix's grammar list and queries into him's runtime/.

Usage: dev/sync-helix-runtime.py HELIX_CHECKOUT

A maintainer tool (ADR grammar-setup): users never need Helix. It writes
  runtime/grammars.toml          every [[grammar]] of Helix's languages.toml with a
                                 git source: one table per grammar (git, rev,
                                 subpath), the revisions Helix's queries are written for
  runtime/queries/*/highlights.scm, textobjects.scm, indents.scm
                                 (highlighting, text objects, indentation)
  runtime/queries/LICENSE        Helix's licence (MPL-2.0), which covers both
  runtime/themes/*.toml          Helix's themes (ADR helix-themes), except those
                                 under the GPL and those inheriting one
  runtime/themes/LICENSE         Helix's licence again, for the themes without their own
  runtime/themes/licenses/*      the licences of the themes that have their own
and records the Helix commit they came from in runtime/HELIX-VERSION.
They are MPL-2.0 files (a few themes MIT or Unlicense) inside a BSD-3-Clause
project: they keep their licences, and changes to them are under those too.
GPL themes are left out: built into the binary, they would make him GPL.
"""
import os
import re
import shutil
import subprocess
import sys
import tomllib

KEY_SAFE = set('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-')


def quote(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'


def key(s):
    return s if s and set(s) <= KEY_SAFE else quote(s)


# The queries him uses, per language.
QUERY_FILES = ['highlights.scm', 'textobjects.scm', 'indents.scm']

# Licence files named after the upstream project rather than the theme.
LICENCE_ALIASES = {'serika-dark': 'serika-syntax.LICENSE', 'serika-light': 'serika-syntax.LICENSE'}


def upstream(text):
    """Where a theme says it was adapted from (`# Adapted from URL`)."""
    m = re.search(r'^#.*adapted from\s+(\S+)', text, re.I | re.M)
    return m and m.group(1).rstrip(',.')


def is_gpl(text):
    return re.search(r'GNU (GENERAL PUBLIC LICENSE|GPL)|\bGPL', text, re.I) is not None


def copy_themes(helix, runtime):
    """The themes whose licence lets them be built into him, and their licences.
    A theme is left out when its own licence file or its `# License:` line is
    the GPL, when it was adapted from the same upstream theme as one of those
    (modus_operandi has no licence file, but modus_vivendi's says the Modus
    themes are GPL), or when it inherits a theme that is left out."""
    src = os.path.join(helix, 'runtime', 'themes')
    licences = os.path.join(src, 'licenses')
    by_theme = {os.path.splitext(f)[0].lower(): f for f in os.listdir(licences)}
    themes = {}
    for f in sorted(os.listdir(src)):
        if f.endswith('.toml'):
            with open(os.path.join(src, f), encoding='utf-8') as h:
                themes[f[:-5]] = h.read()

    def licence_file(name):
        if name in LICENCE_ALIASES:
            return LICENCE_ALIASES[name]
        # modus_vivendi_tinted.toml is covered by modus_vivendi_tinted.LICENSE;
        # a theme's variants (akari-dawn) by the family's file (akari).
        best = None
        for key, f in by_theme.items():
            if name.lower() == key or name.lower().startswith(key + '-') or name.lower().startswith(key + '_'):
                if best is None or len(key) > len(best[0]):
                    best = (key, f)
        return best and best[1]

    def own_gpl(name):
        line = re.search(r'^#\s*licen[sc]e:(.*)$', themes[name], re.I | re.M)
        if line and is_gpl(line.group(1)):
            return True
        lf = licence_file(name)
        if lf:
            with open(os.path.join(licences, lf), encoding='utf-8') as h:
                return is_gpl(h.read())
        return False

    def parent(name):
        m = re.search(r'^inherits\s*=\s*"([^"]+)"', themes[name], re.M)
        return m and m.group(1)

    gpl_upstreams = {upstream(themes[n]) for n in themes if own_gpl(n)} - {None}

    def excluded(name, depth=0):
        if own_gpl(name) or upstream(themes[name]) in gpl_upstreams:
            return True
        p = parent(name)
        return depth < 10 and p is not None and p != name and p in themes and excluded(p, depth + 1)

    out = os.path.join(runtime, 'themes')
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(os.path.join(out, 'licenses'))
    kept, left_out, used = [], [], set()
    for name in themes:
        if excluded(name):
            left_out.append(name)
            continue
        kept.append(name)
        shutil.copyfile(os.path.join(src, name + '.toml'), os.path.join(out, name + '.toml'))
        lf = licence_file(name)
        if lf:
            used.add(lf)
    for lf in sorted(used):
        shutil.copyfile(os.path.join(licences, lf), os.path.join(out, 'licenses', lf))
    shutil.copyfile(os.path.join(helix, 'LICENSE'), os.path.join(out, 'LICENSE'))
    return kept, left_out


def main(helix):
    him = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    runtime = os.path.join(him, 'runtime')
    rev = subprocess.run(['git', '-C', helix, 'rev-parse', 'HEAD'],
                         capture_output=True, text=True, check=True).stdout.strip()
    with open(os.path.join(helix, 'languages.toml'), 'rb') as f:
        langs = tomllib.load(f)

    grammars = sorted((g for g in langs['grammar'] if 'git' in g['source']), key=lambda g: g['name'])
    out = [
        '# Tree-sitter grammars him can fetch and build (him --grammar fetch / build).',
        f'# From Helix\'s languages.toml at {rev} (MPL-2.0, see queries/LICENSE);',
        '# regenerate with dev/sync-helix-runtime.py, do not edit by hand.',
        '',
    ]
    for g in grammars:
        s = g['source']
        out.append(f'[{key(g["name"])}]')
        out.append(f'git = {quote(s["git"])}')
        out.append(f'rev = {quote(s["rev"])}')
        if 'subpath' in s:
            out.append(f'subpath = {quote(s["subpath"])}')
        out.append('')
    os.makedirs(runtime, exist_ok=True)
    with open(os.path.join(runtime, 'grammars.toml'), 'w') as f:
        f.write('\n'.join(out))

    queries = os.path.join(runtime, 'queries')
    shutil.rmtree(queries, ignore_errors=True)
    src = os.path.join(helix, 'runtime', 'queries')
    copied = 0
    for lang in sorted(os.listdir(src)):
        for kind in QUERY_FILES:
            q = os.path.join(src, lang, kind)
            if os.path.isfile(q):
                os.makedirs(os.path.join(queries, lang), exist_ok=True)
                shutil.copyfile(q, os.path.join(queries, lang, kind))
                copied += 1
    shutil.copyfile(os.path.join(helix, 'LICENSE'), os.path.join(queries, 'LICENSE'))
    themes, left_out = copy_themes(helix, runtime)
    with open(os.path.join(runtime, 'HELIX-VERSION'), 'w') as f:
        f.write(rev + '\n')
    # A new query directory or theme is not a dependency of Him.Embedded yet: rebuild it.
    os.utime(os.path.join(him, 'src', 'Him', 'Embedded.hs'))
    print(f'{len(grammars)} grammars, {copied} queries, {len(themes)} themes, from Helix {rev}')
    print(f'left out (GPL): {", ".join(left_out) or "none"}')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
