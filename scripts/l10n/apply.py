#!/usr/bin/env python3
"""Merge translations from scripts/l10n/en/*.json into the string catalogs.

Each JSON file maps a catalog key (Russian source, format specifiers like %lld / %@ kept) to either
  "English text"
or, for plurals, {"en": {"one": "...", "other": "..."}, "ru": {"one": "...", "few": "...", "many": "...", "other": "..."}}
Plural forms keep the same format specifiers as the key. Reports keys without English.
"""
import glob, json, os, sys
root = os.path.join(os.path.dirname(__file__), '..', '..')
tr = {}
for f in sorted(glob.glob(os.path.join(os.path.dirname(__file__), 'en', '*.json'))):
    tr.update(json.load(open(f, encoding='utf-8')))

def unit(v): return {"stringUnit": {"state": "translated", "value": v}}
def plural(forms): return {"variations": {"plural": {k: unit(v) for k, v in forms.items()}}}

for cat in ['App/Resources/Localizable.xcstrings', 'FinderMenu/Localizable.xcstrings']:
    p = os.path.join(root, cat)
    if not os.path.exists(p): continue
    d = json.load(open(p, encoding='utf-8'))
    missing = []
    for k, e in d['strings'].items():
        if e.get('shouldTranslate') is False: continue
        t = tr.get(k)
        loc = e.setdefault('localizations', {})
        if t is None:
            if not any('Ѐ' <= ch <= 'ӿ' for ch in k): continue   # no Russian → nothing to translate
            if 'en' not in loc: missing.append(k)
            continue
        if isinstance(t, str):
            loc['en'] = unit(t)
        else:
            loc['en'] = plural(t['en'])
            if 'ru' in t: loc['ru'] = plural(t['ru'])
    json.dump(d, open(p, 'w', encoding='utf-8'), ensure_ascii=False, indent=2, sort_keys=True)
    print(f'{cat}: {len(d["strings"])} keys, missing en: {len(missing)}')
    if '-v' in sys.argv:
        for k in missing: print('  ', k)
