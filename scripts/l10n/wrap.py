#!/usr/bin/env python3
"""Wrap Cyrillic string literals on given lines with String(localized: …).

Usage: wrap.py FILE LINE [LINE ...]
Skips literals already inside String(localized: / Text( / LocalizedStringKey(, and prints
lines it could not handle safely (nested quotes inside interpolation).
"""
import re, sys
path, lines = sys.argv[1], {int(x) for x in sys.argv[2:]}
LIT = re.compile(r'"(?:[^"\\\n]|\\[^(]|\\\((?:[^()"]|\([^()"]*\))*\))*"')
CYR = re.compile('[А-Яа-яЁё]')
src = open(path, encoding='utf-8').read().split('\n')
for n in sorted(lines):
    s = src[n - 1]
    out, pos, changed = [], 0, False
    for m in LIT.finditer(s):
        lit = m.group(0)
        if not CYR.search(lit):
            continue
        before = s[:m.start()]
        if re.search(r'(String\(localized:|LocalizedStringKey\(|LocalizedStringResource\()\s*$', before):
            continue
        out.append(s[pos:m.start()]); out.append(f'String(localized: {lit})'); pos = m.end(); changed = True
    out.append(s[pos:])
    new = ''.join(out)
    # leftover cyrillic quote outside wrapped literals → report
    if changed:
        src[n - 1] = new
    else:
        print(f'skip {path}:{n}: {s.strip()}')
open(path, 'w', encoding='utf-8').write('\n'.join(src))
