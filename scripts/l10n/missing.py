#!/usr/bin/env python3
"""List catalog keys that still lack English, grouped by source file (from the build's .stringsdata).

Usage: missing.py [PATH_PREFIX ...]   — only keys used in files under these prefixes (relative to repo).
       missing.py --check             — catalogs only, no build needed: exit 1 if any key lacks English (CI).
Output: one block per key: the key (JSON-quoted), comment if any, and file:line where it is used.
"""
import glob, json, os, plistlib, subprocess, sys
root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
check = '--check' in sys.argv[1:]
prefixes = [os.path.join(root, p) for p in sys.argv[1:] if p != '--check'] or [root]
cat = json.load(open(os.path.join(root, 'App/Resources/Localizable.xcstrings'), encoding='utf-8'))['strings']
fm = os.path.join(root, 'FinderMenu/Localizable.xcstrings')
if os.path.exists(fm): cat.update(json.load(open(fm, encoding='utf-8'))['strings'])
if check:
    missing = sorted(k for k, e in cat.items()
                     if 'en' not in e.get('localizations', {}) and any('Ѐ' <= ch <= 'ӿ' for ch in k))
    for k in missing: print(json.dumps(k, ensure_ascii=False))
    print(f'# {len(missing)} keys without English, {len(cat)} checked')
    sys.exit(1 if missing else 0)
tr = {}
for f in glob.glob(os.path.join(os.path.dirname(__file__), 'en', '*.json')): tr.update(json.load(open(f, encoding='utf-8')))
uses = {}
for f in glob.glob(os.path.join(root, 'build/DerivedData/Build/Intermediates.noindex/**/Debug/**/*.stringsdata'), recursive=True):
    if 'GRDB' in f or 'KeyboardShortcuts' in f: continue
    try:
        d = json.loads(subprocess.run(['plutil', '-convert', 'json', '-o', '-', f], capture_output=True, text=True).stdout)
    except Exception: continue
    src = d.get('source', '')
    for table in d.get('tables', {}).values():
        for e in table:
            uses.setdefault(e['key'], set()).add((src, e.get('location', {}).get('startingLine', 0)))
out = []
for k, e in cat.items():
    if k in tr or 'en' in e.get('localizations', {}): continue
    if not any('Ѐ' <= ch <= 'ӿ' for ch in k): continue
    locs = sorted(uses.get(k, []))
    mine = [l for l in locs if any(l[0].startswith(p) for p in prefixes)]
    if not mine: continue
    out.append((mine[0], k, e.get('comment', '')))
for (src, line), k, c in sorted(out):
    print(json.dumps(k, ensure_ascii=False) + (f'   // comment: {c}' if c else '') + f'   @ {os.path.relpath(src, root)}:{line}')
print(f'# {len(out)} keys', file=sys.stderr)
