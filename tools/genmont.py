#!/usr/bin/env python3
"""Generates std/crypto/montgen.bi: 256-bit Montgomery multiplication over
five 52-bit limbs (R = 2^260) written out as straight-line code, once for
any modulus and once for the P-256 field prime with its limbs as
constants, plus P-256 field addition and subtraction.

A product of two limbs is split into its bits from 52 up, core.mulHi(a
<< 12, b), and the rest; a column's products are summed with plain adds
(no carry flags): the high halves into H and the products mod 2^64 into
L, and the column is H 2^52 + (L - H 2^52 mod 2^64), the second term
being below 2^64 for up to 4096 products.

    python3 tools/genmont.py > std/crypto/montgen.bi"""
import sys

P256 = 2**256 - 2**224 + 2**192 + 2**96 - 1
M52 = 2**52 - 1
o = []
w = o.append


def limbs(x):
    return [(x >> (52 * i)) & M52 for i in range(5)]


def lit(v):
    return f"{v:#x}" if v > 9 else str(v)


def naf(v):
    """v as a sum of at most two signed powers of two [(sign, e)], or None."""
    terms = []
    e = 0
    while v:
        if v & 1:
            d = 2 - (v & 3)    # 1 or -1
            terms.append((d, e))
            v -= d
        v >>= 1
        e += 1
    return terms if len(terms) <= 2 else None


def mont(name, mod, doc, square=False):
    for line in doc:
        w(line)
    sig = "view U256 a" + ("" if square else ", view U256 b") + ("" if mod else ", view Modulus md")
    w(f"fn {name}({sig}) : U256 {{")
    for i in range(5):
        w(f"    let a{i} = a.v[{i}];")
    for i in range(5):
        w(f"    let a{i}s = a{i} << 12;")
    if square:
        for i in range(4):
            w(f"    let a{i}x2 = a{i} * 2;")
    else:
        for i in range(5):
            w(f"    let b{i} = b.v[{i}];")
    if mod is None:
        for i in range(5):
            w(f"    let m{i} = md.m.v[{i}];")
        w("    let m0inv = md.m0inv;")
        m = [f"m{i}" for i in range(5)]
        ml = None
    else:
        ml = limbs(mod)
        m = [lit(v) for v in ml]
    # per column: products (x, y) with x's "s" form x << 12, and extra
    # terms below 2^52 for the low and high parts
    prods = [[] for _ in range(11)]
    lo = [[] for _ in range(11)]
    hi = [[] for _ in range(11)]
    for i in range(5):
        for j in range(5):
            if not square:
                prods[i + j].append((f"a{i}", f"b{j}"))
            elif i == j:
                prods[i + j].append((f"a{i}", f"a{i}"))
            elif i < j:
                # a_i a_j + a_j a_i
                prods[i + j].append((f"a{j}", f"a{i}x2"))
    done = {}

    def terms(ts):
        return "".join(f" + {t}" if sg > 0 else f" - {t}" for sg, t in ts)

    # with negative terms the column sums are signed: carry with an
    # arithmetic shift
    signed = ml is not None and any(t and any(sg < 0 for sg, _ in t) for t in map(naf, ml[1:]))

    def shr52(x):
        return f"u64.wrap(i64.wrap({x}) >> 52)" if signed else f"({x} >> 52)"

    def column(k):
        """Emits column k's sums once; returns the names of H and R (None
        for zero)."""
        if k in done:
            return done[k]
        h = r = None
        if prods[k]:
            w(f"    let hp{k} = " + " + ".join(f"core.mulHi({x}s, {y})" for x, y in prods[k]) + ";")
            r = f"r{k}"
            w(f"    let {r} = " + " + ".join(f"{x} * {y}" for x, y in prods[k]) + f" - (hp{k} << 52)" + terms(lo[k]) + ";")
            h = f"hp{k}"
        elif lo[k]:
            r = f"r{k}"
            w(f"    let {r} = 0" + terms(lo[k]) + ";")
        if hi[k]:
            w(f"    let h{k} = " + (h if h else "0") + terms(hi[k]) + ";")
            h = f"h{k}"
        done[k] = (h, r)
        return done[k]

    def total(k, cy):
        parts = [column(k)[1]]
        if k > 0:
            parts.append(column(k - 1)[0])
        parts.append(cy)
        parts = [x for x in parts if x]
        w(f"    let x{k} = " + " + ".join(parts) + ";")
        return f"x{k}"

    cy = None
    for k in range(5):
        x = total(k, cy)
        q = f"q{k}"
        if mod is None:
            w(f"    let {q} = ({x} * m0inv) & M52;")
        else:
            assert (-pow(mod, -1, 2**52)) % 2**52 == 1
            w(f"    let {q} = {x} & M52;")
        if mod is None:
            w(f"    let {q}s = {q} << 12;")
        else:
            assert ml[0] == M52 and all(v == 0 or naf(v) for v in ml[1:])
        # x + q m0 is a multiple of 2^52; cy is the rest of it, shifted
        if ml is not None and ml[0] == M52:
            # x + q (2^52 - 1) = x - q + q 2^52, and x - q = (x >> 52) 2^52
            w(f"    let cy{k} = {shr52(x)} + {q};")
        else:
            w(f"    let hq{k} = core.mulHi({q}s, {m[0]});")
            w(f"    let cy{k} = (({x} + ({q} * {m[0]} - (hq{k} << 52))) >> 52) + hq{k};")
        cy = f"cy{k}"
        for j in range(1, 5):
            if ml is not None and ml[j] == 0:
                continue
            if ml is not None and naf(ml[j]):
                # q m_j = sum of +-q 2^e: shifts, split at bit 52
                for sg, e in naf(ml[j]):
                    lo[k + j].append((sg, f"(({q} << {e}) & M52)" if e else q))
                    if e:
                        hi[k + j].append((sg, f"({q} >> {52 - e})"))
            else:
                prods[k + j].append((q, m[j]))
    v = []
    for k in range(5, 10):
        x = total(k, cy)
        if k < 9:
            w(f"    let v{k - 5} = {x} & M52;")
            w(f"    let cy{k} = {shr52(x)};")
            cy = f"cy{k}"
            v.append(f"v{k - 5}")
        else:
            # the result is below 2m < 2^260: nothing carries out of here
            v.append(x)
    # t - m when t >= m
    wb = "0"
    d = []
    for j in range(5):
        w(f"    let e{j} = {v[j]} - {m[j]} - {wb};")
        wb = f"(e{j} >> 63)"
        d.append(f"(e{j} & M52)")
    w(f"    let keep = 0 - ({wb} ^ 1);   // all ones: take t - m")
    w("    var r = u256Zero();")
    for j in range(5):
        w(f"    r.v[{j}] = {v[j]} ^ (({v[j]} ^ {d[j]}) & keep);")
    w("    r")
    w("}")
    w("")


w("// Code generated by tools/genmont.py. DO NOT EDIT.")
w("//")
w("// 256-bit Montgomery multiplication over five 52-bit limbs (R = 2^260)")
w("// written out, so the limbs stay in registers: montMul and montSq for")
w("// any odd modulus below 2^256, fpMul and fpSq for the P-256 field prime")
w("// with its limbs as constants (its -1/p mod 2^52 is 1, and each limb is")
w("// 0 or one or two signed powers of two, so multiplying by it is shifts,")
w("// with signed column sums and arithmetic shifts for their carries). A")
w("// product's high half is core.mulHi (MUL on x86-64, UMULH on arm64) of a")
w("// limb shifted left 12; a column adds the high halves and the products")
w("// mod 2^64 separately, with no carry flags, and the low 52 bits come out")
w("// as their difference. No branches depend on the values.")
w("")
mont("montMul", None, ["// montMul is a * b / R mod m, for a below 2^256 and b below m."])
mont("montSq", None, ["// montSq is a * a / R mod m, for a below m: montMul with the products", "// a_i a_j and a_j a_i taken once, doubled."], True)
mont("fpMul", P256, ["// fpMul is a * b / R mod p for P-256's field prime p."])
mont("fpSq", P256, ["// fpSq is a * a / R mod p for P-256's field prime p."], True)

pl = [lit(v) for v in limbs(P256)]
w("// fpAdd is a + b mod p, for a and b below p: the sum and the sum less p")
w("// are carried side by side (the second with signed carries), and the")
w("// sign of the second picks one.")
w("fn fpAdd(view U256 a, view U256 b) : U256 {")
for j in range(5):
    w(f"    let s{j} = a.v[{j}] + b.v[{j}];")
w("    let y0 = s0 - " + pl[0] + ";")
w("    let n0 = s0 & M52;")
w("    let c0 = s0 >> 52;")
for j in range(1, 5):
    w(f"    let n{j}x = s{j} + c{j - 1};")
    w(f"    let n{j} = n{j}x & M52;")
    w(f"    let c{j} = n{j}x >> 52;")
for j in range(1, 5):
    w(f"    let y{j} = s{j} - {pl[j]} + u64.wrap(i64.wrap(y{j - 1}) >> 52);")
w("    // y4 < 0: a + b < p")
w("    let keep = (y4 >> 63) - 1;   // all ones: take a + b - p")
w("    var r = u256Zero();")
for j in range(5):
    w(f"    r.v[{j}] = n{j} ^ ((n{j} ^ (y{j} & M52)) & keep);")
w("    r")
w("}")
w("")
w("// fpSub is a - b mod p, for a and b below p: a - b and a - b + p are")
w("// carried side by side, with signed carries, and the sign of the first")
w("// picks one.")
w("fn fpSub(view U256 a, view U256 b) : U256 {")
for j in range(5):
    w(f"    let d{j} = a.v[{j}] - b.v[{j}];")
w("    let y0 = d0;")
w(f"    let z0 = d0 + {pl[0]};")
for j in range(1, 5):
    w(f"    let y{j} = d{j} + u64.wrap(i64.wrap(y{j - 1}) >> 52);")
    z = f"d{j} + {pl[j]}" if pl[j] != "0" else f"d{j}"
    w(f"    let z{j} = {z} + u64.wrap(i64.wrap(z{j - 1}) >> 52);")
w("    let keep = 0 - (y4 >> 63);   // all ones: a < b, take a - b + p")
w("    var r = u256Zero();")
for j in range(5):
    w(f"    r.v[{j}] = (y{j} & M52) ^ (((y{j} ^ z{j}) & M52) & keep);")
w("    r")
w("}")
sys.stdout.write("\n".join(o) + "\n")
