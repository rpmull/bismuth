#!/usr/bin/env python3
"""Generates std/text/unicode/normtables.bi: the canonical combining classes
and decomposition mappings that std.text.unicode normalizes with (NFC, NFD,
NFKC, NFKD), from Python's unicodedata, as tools/genunicode.py does (its
Unicode version is written into the file).

    python3 tools/gennormalize.py > std/text/unicode/normtables.bi

CCC_RANGES is one string of fixed-width records, "LLLLLLHHHHHHCC": the first
and last code point of a run with the same nonzero combining class, six hex
digits each, then the class in two. MARK_RANGES lists the combining marks
(general categories Mn, Mc and Me) the same way, without the class.

DECOMP holds every decomposition mapping but the Hangul syllables' (which
are arithmetic), one level deep as UnicodeData.txt gives them, sorted by
code point. An entry is the code point (as UTF-8), a tag byte and the
mapping's code points (as UTF-8): tag 'P' is a canonical pair whose
composite NFC recomposes (a primary composite), '1' and '2' a canonical
mapping of that many code points that NFC leaves decomposed (a singleton,
a non-starter decomposition or a composition exclusion), and 'a' to 'r' a
compatibility mapping of 1 to 18 code points. The module builds its lookup
tables from these on first use: the full decompositions, the composition
pairs and the quick-check properties all follow from them.

The script checks what the module will derive against unicodedata (each
code point's quick-check answer and its normal forms) before printing."""
import sys
import unicodedata as ud

S_BASE, S_COUNT = 0xAC00, 11172


def hangul(cp):
    return S_BASE <= cp < S_BASE + S_COUNT


def mappings():
    out = {}
    for cp in range(0x110000):
        if hangul(cp):
            continue
        d = ud.decomposition(chr(cp))
        if not d:
            continue
        parts = d.split()
        compat = parts[0].startswith('<')
        if compat:
            parts = parts[1:]
        out[cp] = (compat, [int(p, 16) for p in parts])
    return out


def tag(cp, compat, m):
    if compat:
        assert 1 <= len(m) <= 18, hex(cp)
        return chr(ord('a') + len(m) - 1)
    # a primary composite is a canonical decomposable that NFC gives back
    if len(m) == 2 and ud.normalize('NFC', chr(cp)) == chr(cp):
        return 'P'
    assert len(m) in (1, 2), hex(cp)
    return str(len(m))


def lit(cps):
    s = []
    for c in cps:
        if c < 0x80:
            ch = chr(c)
            assert 0x20 <= c < 0x7f, hex(c)
            s.append('\\' + ch if ch in '"\\{}' else ch)
        else:
            s.append(f'\\u{{{c:x}}}')
    return ''.join(s)


def ccc_runs():
    runs = []
    for cp in range(0x110000):
        k = ud.combining(chr(cp))
        if not k:
            continue
        if runs and runs[-1][1] == cp - 1 and runs[-1][2] == k:
            runs[-1][1] = cp
        else:
            runs.append([cp, cp, k])
    return runs


def mark_ranges():
    out = []
    for cp in range(0x110000):
        if ud.category(chr(cp)) in ('Mn', 'Mc', 'Me'):
            if out and out[-1][1] == cp - 1:
                out[-1][1] = cp
            else:
                out.append([cp, cp])
    return out


def check(maps):
    """Derives the quick-check answers as the module does and compares them
    with unicodedata, and the full decompositions with its NFD and NFKD."""
    def full(cp, compat):
        if hangul(cp):
            return list(map(ord, ud.normalize('NFD', chr(cp))))
        e = maps.get(cp)
        if e is None or (e[0] and not compat):
            return [cp]
        return [x for c in e[1] for x in full(c, compat)]

    seconds = {m[1] for cp, (compat, m) in maps.items() if not compat and tag(cp, compat, m) == 'P'}
    seconds |= set(range(0x1161, 0x1176)) | set(range(0x11A8, 0x11C3))
    for cp in range(0x110000):
        if 0xD800 <= cp < 0xE000:
            continue
        c = chr(cp)
        e = maps.get(cp)
        canon = e is not None and not e[0]
        nfc_no = canon and tag(cp, False, e[1]) != 'P'
        nfkc_no = nfc_no or full(cp, True) != full(cp, False)
        for form, no in (('NFC', nfc_no), ('NFKC', nfkc_no)):
            if ud.is_normalized(form, c) == no:
                sys.exit(f"gennormalize: {form} quick check of U+{cp:04X} disagrees")
            if no and cp in seconds and form == 'NFC':
                sys.exit(f"gennormalize: U+{cp:04X} is both No and Maybe")
        if ''.join(map(chr, full(cp, False))) != ud.normalize('NFD', c):
            sys.exit(f"gennormalize: NFD of U+{cp:04X} disagrees")
        if ''.join(map(chr, full(cp, True))) != ud.normalize('NFKD', c):
            sys.exit(f"gennormalize: NFKD of U+{cp:04X} disagrees")


def main():
    maps = mappings()
    check(maps)
    runs = ccc_runs()
    # the module's lookup table stops at TABLE_LIMIT
    assert max(maps) < 0x30000 and max(b for a, b, k in runs) < 0x30000
    entries = []
    for cp in sorted(maps):
        compat, m = maps[cp]
        entries.append(lit([cp]) + tag(cp, compat, m) + lit(m))
    print("// Code generated by tools/gennormalize.py from Unicode "
          f"{ud.unidata_version}; DO NOT EDIT.")
    print("//")
    print("// CCC_RANGES: runs of code points with one nonzero canonical combining")
    print("// class, as records of 14 hex digits, \"LLLLLLHHHHHHCC\". MARK_RANGES: the")
    print("// combining marks (Mn Mc Me) as records of 12, \"LLLLLLHHHHHH\". DECOMP: every")
    print("// decomposition mapping but Hangul's, one level deep, sorted: the code")
    print("// point, a tag ('P' a canonical pair NFC recomposes, '1' or '2' a canonical")
    print("// mapping NFC leaves decomposed, 'a' to 'r' a compatibility mapping of 1 to")
    print("// 18 code points), then the mapping. See tools/gennormalize.py.")
    print()
    print(f'const NORM_UNICODE_VERSION = "{ud.unidata_version}";')
    print()
    print(f"const CCC_COUNT = {len(runs)};")
    print()
    print(f"// canonical combining classes: {len(runs)} runs.")
    body = "".join(f"{a:06x}{b:06x}{k:02x}" for a, b, k in runs)
    print(f'const CCC_RANGES = "{body}";')
    print()
    marks = mark_ranges()
    print(f"const MARK_COUNT = {len(marks)};")
    print()
    print(f"// combining marks, general categories Mn Mc Me: {len(marks)} ranges.")
    print(f'const MARK_RANGES = "{"".join(f"{a:06x}{b:06x}" for a, b in marks)}";')
    print()
    print(f"const DECOMP_COUNT = {len(entries)};")
    print()
    print(f"// decomposition mappings: {len(entries)} entries.")
    print(f'const DECOMP = "{"".join(entries)}";')


main()
