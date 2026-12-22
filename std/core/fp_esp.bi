// Arithmetic the ESP32 chips have no instructions for, under the names
// GCC's runtime library gives it: 64-bit integer division, f64 (every
// chip), and f32 (all but the ESP32 and the ESP32-S3, whose unit adds and
// multiplies but does not divide). Results are correctly rounded, to even.
//
// The functions work on the numbers' bits: an operation on f64 here would
// call itself.

// ---------------------------------------------------------------- integers

@cname("__bi_clz32") export c fn espClz32(u32 x0) : i32 {
    var x = x0;
    if x == 0 { return 32; }
    var n = 0;
    if x >> 16 == 0 {
        n += 16;
        x = x << 16;
    }
    if x >> 24 == 0 {
        n += 8;
        x = x << 8;
    }
    if x >> 28 == 0 {
        n += 4;
        x = x << 4;
    }
    if x >> 30 == 0 {
        n += 2;
        x = x << 2;
    }
    if x >> 31 == 0 { n += 1; }
    i32(n)
}

fn clz64(u64 x) : int {
    let h = u32.wrap(x >> 32);
    if h != 0 { return int(espClz32(h)); }
    32 + int(espClz32(u32.wrap(x)))
}

// divLong is h * 2^32 + l divided by v (h < v), and the remainder:
// schoolbook division by digits of 16 bits.
fn divLong(u32 h, u32 l, u32 v0, ref u32 rem) : u32 {
    if v0 == 0 { return 0; }
    let s = u32.wrap(int(espClz32(v0)));
    let v = v0 << s;
    let v1 = v >> 16;
    let v2 = v & 0xFFFF;
    if v1 == 0 { return 0; }
    let n32 = s == 0 ? h : (h << s) | (l >> (32 - s));
    let n10 = l << s;
    var q1 = n32 / v1;
    var r = n32 - q1 * v1;
    while q1 > 0xFFFF || q1 * v2 > ((r << 16) | (n10 >> 16)) {
        q1 -= 1;
        r += v1;
        if r > 0xFFFF { break; }
    }
    let n21 = ((n32 << 16) | (n10 >> 16)) - q1 * v;
    var q0 = n21 / v1;
    r = n21 - q0 * v1;
    while q0 > 0xFFFF || q0 * v2 > ((r << 16) | (n10 & 0xFFFF)) {
        q0 -= 1;
        r += v1;
        if r > 0xFFFF { break; }
    }
    rem = (((n21 << 16) | (n10 & 0xFFFF)) - q0 * v) >> s;
    (q1 << 16) | q0
}

fn divMod64(u64 a, u64 b, ref u64 rem) : u64 {
    let bh = u32.wrap(b >> 32);
    let bl = u32.wrap(b);
    let ah = u32.wrap(a >> 32);
    let al = u32.wrap(a);
    if bh == 0 {
        if bl == 0 { return 0; }
        if ah == 0 {
            rem = u64(al % bl);
            return u64(al / bl);
        }
        var u32 r = 0;
        let q1 = ah / bl;
        let q0 = divLong(ah - q1 * bl, al, bl, ref r);
        rem = u64(r);
        return (u64(q1) << 32) | u64(q0);
    }
    if a < b {
        rem = a;
        return 0;
    }
    let n = u32.wrap(int(espClz32(bh)));
    let v1 = u32.wrap((b << u64(n)) >> 32);
    let u1 = a >> 1;
    var u32 r = 0;
    let h = u32.wrap(u1 >> 32);
    // v1 has its top bit and h does not: h < v1
    var q = (u64(divLong(h, u32.wrap(u1), v1, ref r)) << u64(n)) >> 31;
    if q != 0 { q -= 1; }
    var left = a - q * b;
    if left >= b {
        left -= b;
        q += 1;
    }
    rem = left;
    q
}

@cname("__udivdi3") export c fn espUdiv(u64 a, u64 b) : u64 {
    var u64 r = 0;
    divMod64(a, b, ref r)
}

@cname("__umoddi3") export c fn espUmod(u64 a, u64 b) : u64 {
    var u64 r = 0;
    divMod64(a, b, ref r);
    r
}

fn magnitude(i64 x) : u64 { x < 0 ? u64(0) - core.bitcast<u64>(x) : core.bitcast<u64>(x) }

@cname("__divdi3") export c fn espDiv(i64 a, i64 b) : i64 {
    var u64 r = 0;
    let q = divMod64(magnitude(a), magnitude(b), ref r);
    core.bitcast<i64>((a < 0) != (b < 0) ? u64(0) - q : q)
}

@cname("__moddi3") export c fn espMod(i64 a, i64 b) : i64 {
    var u64 r = 0;
    divMod64(magnitude(a), magnitude(b), ref r);
    core.bitcast<i64>(a < 0 ? u64(0) - r : r)
}

// the high 64 bits of a * b
@cname("__bi_umulh64") export c fn espUmulh(u64 a, u64 b) : u64 {
    let u64 mask = 0xFFFFFFFF;
    let al = a & mask;
    let ah = a >> 32;
    let bl = b & mask;
    let bh = b >> 32;
    let ll = al * bl;
    let hl = ah * bl + (ll >> 32);
    let lh = al * bh + (hl & mask);
    ah * bh + (hl >> 32) + (lh >> 32)
}

// ---------------------------------------------------------------- f64

const u64 D_SIGN = 0x8000000000000000;
const u64 D_INF = 0x7FF0000000000000;
const u64 D_NAN = 0x7FF8000000000000;
const u64 D_ONE = 0x0010000000000000;     // the bit above the fraction
const u64 D_FRAC = 0x000FFFFFFFFFFFFF;

// shiftSticky shifts x right by n, the bits it loses gathered in the last
fn shiftSticky(u64 x, int n) : u64 {
    if n <= 0 { return x; }
    if n >= 64 { return x != 0 ? 1 : 0; }
    let lost = x << u64.wrap(64 - n);
    (x >> u64.wrap(n)) | (lost != 0 ? 1 : 0)
}

// packD rounds the number m * 2^(e - 1086) with m's top bit at 62 (or m
// zero) to an f64's bits: e is the exponent field it has with that bit as
// the leading one.
fn packD(u64 sign, int e0, u64 m0) : u64 {
    var e = e0;
    var m = m0;
    if m == 0 { return sign; }
    if e >= 2047 { return sign | D_INF; }
    if e <= 0 {
        // too small for a leading one
        m = shiftSticky(m, 1 - e);
        e = 0;
    }
    // ten bits below the fraction
    let low = m & 1023;
    m = m >> 10;
    if low > 512 || (low == 512 && m & 1 != 0) { m += 1; }
    // a carry out of the fraction raises the exponent, also from 0
    if e > 0 { m += u64.wrap(e - 1) << 52; }
    sign | m
}

// norm moves m's top bit to 62, and e with it
fn packNorm(u64 sign, int e, u64 m) : u64 {
    if m == 0 { return sign; }
    let n = clz64(m);
    if n == 0 { return packD(sign, e + 1, shiftSticky(m, 1)); }
    packD(sign, e - (n - 1), m << u64.wrap(n - 1))
}

@cname("__adddf3") export c fn espAddD(u64 a0, u64 b0) : u64 {
    var a = a0;
    var b = b0;
    // the larger first
    if (a & ~D_SIGN) < (b & ~D_SIGN) {
        a = b0;
        b = a0;
    }
    let sign = a & D_SIGN;
    var ea = int.wrap((a >> 52) & 2047);
    var eb = int.wrap((b >> 52) & 2047);
    var ma = a & D_FRAC;
    var mb = b & D_FRAC;
    if ea == 2047 {
        if ma != 0 { return a | D_NAN; }
        // infinity less infinity
        if eb == 2047 && (a ^ b) & D_SIGN != 0 { return D_NAN; }
        return a;
    }
    if ea != 0 { ma = ma | D_ONE; } else { ea = 1; }
    if eb != 0 { mb = mb | D_ONE; } else { eb = 1; }
    if mb == 0 {
        if ma == 0 { return a & b; }
        return a;
    }
    ma = ma << 10;
    mb = shiftSticky(mb << 10, ea - eb);
    if (a ^ b) & D_SIGN == 0 { return packNorm(sign, ea, ma + mb); }
    let m = ma - mb;
    if m == 0 { return 0; }
    packNorm(sign, ea, m)
}

@cname("__subdf3") export c fn espSubD(u64 a, u64 b) : u64 {
    if (b & ~D_SIGN) > D_INF { return b | D_NAN; }
    espAddD(a, b ^ D_SIGN)
}

@cname("__muldf3") export c fn espMulD(u64 a, u64 b) : u64 {
    let sign = (a ^ b) & D_SIGN;
    let xa = a & ~D_SIGN;
    let xb = b & ~D_SIGN;
    if xa > D_INF { return a | D_NAN; }
    if xb > D_INF { return b | D_NAN; }
    if xa == D_INF { return xb == 0 ? D_NAN : sign | D_INF; }
    if xb == D_INF { return xa == 0 ? D_NAN : sign | D_INF; }
    if xa == 0 || xb == 0 { return sign; }
    var ea = int.wrap(xa >> 52);
    var eb = int.wrap(xb >> 52);
    var ma = xa & D_FRAC;
    var mb = xb & D_FRAC;
    if ea != 0 { ma = ma | D_ONE; } else {
        let n = clz64(ma) - 11;
        ma = ma << u64.wrap(n);
        ea = 1 - n;
    }
    if eb != 0 { mb = mb | D_ONE; } else {
        let n = clz64(mb) - 11;
        mb = mb << u64.wrap(n);
        eb = 1 - n;
    }
    // 2^52 * 2^10 by 2^52 * 2^11: the high word has its top bit at 61 or 62
    let x = ma << 10;
    let y = mb << 11;
    let hi = espUmulh(x, y);
    let lo = x * y;
    packNorm(sign, ea + eb - 1022, hi | (lo != 0 ? 1 : 0))
}

@cname("__divdf3") export c fn espDivD(u64 a, u64 b) : u64 {
    let sign = (a ^ b) & D_SIGN;
    let xa = a & ~D_SIGN;
    let xb = b & ~D_SIGN;
    if xa > D_INF { return a | D_NAN; }
    if xb > D_INF { return b | D_NAN; }
    if xa == D_INF { return xb == D_INF ? D_NAN : sign | D_INF; }
    if xb == D_INF { return sign; }
    if xb == 0 { return xa == 0 ? D_NAN : sign | D_INF; }
    if xa == 0 { return sign; }
    var ea = int.wrap(xa >> 52);
    var eb = int.wrap(xb >> 52);
    var ma = xa & D_FRAC;
    var mb = xb & D_FRAC;
    if ea != 0 { ma = ma | D_ONE; } else {
        let n = clz64(ma) - 11;
        ma = ma << u64.wrap(n);
        ea = 1 - n;
    }
    if eb != 0 { mb = mb | D_ONE; } else {
        let n = clz64(mb) - 11;
        mb = mb << u64.wrap(n);
        eb = 1 - n;
    }
    // the quotient's leading bit at 62, then 11 bits at a time
    var r = ma;
    var e = ea - eb + 1023;
    if r < mb {
        r = r << 1;
        e -= 1;
    }
    var u64 q = 1;
    r -= mb;
    var bits = 0;
    while bits < 62 {
        let step = bits + 11 <= 62 ? 11 : 62 - bits;
        r = r << u64.wrap(step);
        var u64 rem = 0;
        let d = divMod64(r, mb, ref rem);
        q = (q << u64.wrap(step)) | d;
        r = rem;
        bits += step;
    }
    packNorm(sign, e, q | (r != 0 ? 1 : 0))
}

// the sign of a - b; nan when they don't compare
fn cmpD(u64 a, u64 b, i32 nan) : i32 {
    let xa = a & ~D_SIGN;
    let xb = b & ~D_SIGN;
    if xa > D_INF || xb > D_INF { return nan; }
    if xa | xb == 0 || a == b { return 0; }
    if a & D_SIGN != 0 {
        if b & D_SIGN == 0 { return -1; }
        return xa > xb ? -1 : 1;
    }
    if b & D_SIGN != 0 { return 1; }
    xa < xb ? -1 : 1
}

@cname("__eqdf2") export c fn espEqD(u64 a, u64 b) : i32 { cmpD(a, b, 1) }
@cname("__nedf2") export c fn espNeD(u64 a, u64 b) : i32 { cmpD(a, b, 1) }
@cname("__ltdf2") export c fn espLtD(u64 a, u64 b) : i32 { cmpD(a, b, 1) }
@cname("__ledf2") export c fn espLeD(u64 a, u64 b) : i32 { cmpD(a, b, 1) }
@cname("__gtdf2") export c fn espGtD(u64 a, u64 b) : i32 { cmpD(a, b, -1) }
@cname("__gedf2") export c fn espGeD(u64 a, u64 b) : i32 { cmpD(a, b, -1) }
@cname("__unorddf2") export c fn espUnordD(u64 a, u64 b) : i32 { (a & ~D_SIGN) > D_INF || (b & ~D_SIGN) > D_INF ? 1 : 0 }

// truncD is the integer part of |x|, or 2^64 - 1 when that doesn't fit
fn truncD(u64 x) : u64 {
    let e = int.wrap((x >> 52) & 2047) - 1023;
    if e < 0 { return 0; }
    if e > 63 { return 0xFFFFFFFFFFFFFFFF; }
    let m = (x & D_FRAC) | D_ONE;
    e >= 52 ? m << u64.wrap(e - 52) : m >> u64.wrap(52 - e)
}

@cname("__fixdfdi") export c fn espFixD(u64 x) : i64 {
    let v = truncD(x);
    // what x86-64 gives for a number that doesn't fit
    if v >= D_SIGN { return i64.min; }
    x & D_SIGN != 0 ? -core.bitcast<i64>(v) : core.bitcast<i64>(v)
}

@cname("__fixdfsi") export c fn espFixDS(u64 x) : i32 {
    let v = espFixD(x);
    if v > 2147483647 || v < -2147483648 { return i32.min; }
    i32.wrap(v)
}

@cname("__fixunsdfdi") export c fn espFixuD(u64 x) : u64 {
    if x & D_SIGN != 0 { return core.bitcast<u64>(espFixD(x)); }
    truncD(x)
}

@cname("__fixunsdfsi") export c fn espFixuDS(u64 x) : u32 {
    if x & D_SIGN != 0 { return u32.wrap(espFixD(x)); }
    let v = truncD(x);
    v > 0xFFFFFFFF ? 0xFFFFFFFF : u32.wrap(v)
}

@cname("__floatundidf") export c fn espFloatuD(u64 x) : u64 { packNorm(0, 1085, x) }
@cname("__floatdidf") export c fn espFloatD(i64 x) : u64 { packNorm(x < 0 ? D_SIGN : 0, 1085, magnitude(x)) }
@cname("__floatunsidf") export c fn espFloatuDS(u32 x) : u64 { packNorm(0, 1085, u64(x)) }
@cname("__floatsidf") export c fn espFloatDS(i32 x) : u64 { espFloatD(i64(x)) }

@cname("__bi_sqrt64") export c fn espSqrtD(u64 x) : u64 {
    if x & ~D_SIGN == 0 { return x; }
    if x & ~D_SIGN > D_INF { return x | D_NAN; }
    if x & D_SIGN != 0 { return D_NAN; }
    if x == D_INF { return x; }
    var e = int.wrap(x >> 52);
    var m = x & D_FRAC;
    if e != 0 { m = m | D_ONE; } else {
        let n = clz64(m) - 11;
        m = m << u64.wrap(n);
        e = 1 - n;
    }
    // an even power of two outside
    e -= 1023;
    if e & 1 != 0 {
        m = m << 1;
        e -= 1;
    }
    // a bit of the root at a time: 52 + 2 of them, the rest is sticky
    var u64 root = 0;
    var u64 rest = 0;
    // m < 2^54: 27 pairs of bits, then zeros
    var i = 0;
    while i < 55 {
        let pair = i < 27 ? (m >> u64.wrap(52 - 2 * i)) & 3 : 0;
        rest = (rest << 2) | pair;
        let t = (root << 2) | 1;
        root = root << 1;
        if rest >= t {
            rest -= t;
            root = root | 1;
        }
        i += 1;
    }
    // the root's leading bit is at 54
    packNorm(0, e / 2 + 1023, (root << 8) | (rest != 0 ? 1 : 0))
}

// ---------------------------------------------------------------- f32

const u32 S_SIGN = 0x80000000;
const u32 S_INF = 0x7F800000;
const u32 S_NAN = 0x7FC00000;
const u32 S_ONE = 0x00800000;
const u32 S_FRAC = 0x007FFFFF;

fn shiftSticky32(u32 x, int n) : u32 {
    if n <= 0 { return x; }
    if n >= 32 { return x != 0 ? 1 : 0; }
    let lost = x << u32.wrap(32 - n);
    (x >> u32.wrap(n)) | (lost != 0 ? 1 : 0)
}

// packS rounds m with its top bit at 30 (or zero), as packD
fn packS(u32 sign, int e0, u32 m0) : u32 {
    var e = e0;
    var m = m0;
    if e >= 255 { return sign | S_INF; }
    if e <= 0 {
        m = shiftSticky32(m, 1 - e);
        e = 0;
    }
    let low = m & 127;
    m = m >> 7;
    if low > 64 || (low == 64 && m & 1 != 0) { m += 1; }
    if e > 0 { m += u32.wrap(e - 1) << 23; }
    sign | m
}

fn packNorm32(u32 sign, int e, u32 m) : u32 {
    if m == 0 { return sign; }
    let n = int(espClz32(m));
    if n == 0 { return packS(sign, e + 1, shiftSticky32(m, 1)); }
    packS(sign, e - (n - 1), m << u32.wrap(n - 1))
}

@cname("__addsf3") export c fn espAddS(u32 a0, u32 b0) : u32 {
    var a = a0;
    var b = b0;
    if (a & ~S_SIGN) < (b & ~S_SIGN) {
        a = b0;
        b = a0;
    }
    let sign = a & S_SIGN;
    var ea = int((a >> 23) & 255);
    var eb = int((b >> 23) & 255);
    var ma = a & S_FRAC;
    var mb = b & S_FRAC;
    if ea == 255 {
        if ma != 0 { return a | S_NAN; }
        if eb == 255 && (a ^ b) & S_SIGN != 0 { return S_NAN; }
        return a;
    }
    if ea != 0 { ma = ma | S_ONE; } else { ea = 1; }
    if eb != 0 { mb = mb | S_ONE; } else { eb = 1; }
    if mb == 0 {
        if ma == 0 { return a & b; }
        return a;
    }
    ma = ma << 7;
    mb = shiftSticky32(mb << 7, ea - eb);
    if (a ^ b) & S_SIGN == 0 { return packNorm32(sign, ea, ma + mb); }
    let m = ma - mb;
    if m == 0 { return 0; }
    packNorm32(sign, ea, m)
}

@cname("__subsf3") export c fn espSubS(u32 a, u32 b) : u32 {
    if (b & ~S_SIGN) > S_INF { return b | S_NAN; }
    espAddS(a, b ^ S_SIGN)
}

@cname("__mulsf3") export c fn espMulS(u32 a, u32 b) : u32 {
    let sign = (a ^ b) & S_SIGN;
    let xa = a & ~S_SIGN;
    let xb = b & ~S_SIGN;
    if xa > S_INF { return a | S_NAN; }
    if xb > S_INF { return b | S_NAN; }
    if xa == S_INF { return xb == 0 ? S_NAN : sign | S_INF; }
    if xb == S_INF { return xa == 0 ? S_NAN : sign | S_INF; }
    if xa == 0 || xb == 0 { return sign; }
    var ea = int(xa >> 23);
    var eb = int(xb >> 23);
    var ma = xa & S_FRAC;
    var mb = xb & S_FRAC;
    if ea != 0 { ma = ma | S_ONE; } else {
        let n = int(espClz32(ma)) - 8;
        ma = ma << u32.wrap(n);
        ea = 1 - n;
    }
    if eb != 0 { mb = mb | S_ONE; } else {
        let n = int(espClz32(mb)) - 8;
        mb = mb << u32.wrap(n);
        eb = 1 - n;
    }
    let p = u64(ma << 7) * u64(mb << 8);
    packNorm32(sign, ea + eb - 126, u32.wrap(p >> 32) | (u32.wrap(p) != 0 ? 1 : 0))
}

@cname("__divsf3") export c fn espDivS(u32 a, u32 b) : u32 {
    let sign = (a ^ b) & S_SIGN;
    let xa = a & ~S_SIGN;
    let xb = b & ~S_SIGN;
    if xa > S_INF { return a | S_NAN; }
    if xb > S_INF { return b | S_NAN; }
    if xa == S_INF { return xb == S_INF ? S_NAN : sign | S_INF; }
    if xb == S_INF { return sign; }
    if xb == 0 { return xa == 0 ? S_NAN : sign | S_INF; }
    if xa == 0 { return sign; }
    var ea = int(xa >> 23);
    var eb = int(xb >> 23);
    var ma = xa & S_FRAC;
    var mb = xb & S_FRAC;
    if ea != 0 { ma = ma | S_ONE; } else {
        let n = int(espClz32(ma)) - 8;
        ma = ma << u32.wrap(n);
        ea = 1 - n;
    }
    if eb != 0 { mb = mb | S_ONE; } else {
        let n = int(espClz32(mb)) - 8;
        mb = mb << u32.wrap(n);
        eb = 1 - n;
    }
    // ma * 2^30 / mb: between 2^29 and 2^31
    var u32 r = 0;
    let q = divLong(ma >> 2, ma << 30, mb, ref r);
    packNorm32(sign, ea - eb + 127, q | (r != 0 ? 1 : 0))
}

fn cmpS(u32 a, u32 b, i32 nan) : i32 {
    let xa = a & ~S_SIGN;
    let xb = b & ~S_SIGN;
    if xa > S_INF || xb > S_INF { return nan; }
    if xa | xb == 0 || a == b { return 0; }
    if a & S_SIGN != 0 {
        if b & S_SIGN == 0 { return -1; }
        return xa > xb ? -1 : 1;
    }
    if b & S_SIGN != 0 { return 1; }
    xa < xb ? -1 : 1
}

@cname("__eqsf2") export c fn espEqS(u32 a, u32 b) : i32 { cmpS(a, b, 1) }
@cname("__nesf2") export c fn espNeS(u32 a, u32 b) : i32 { cmpS(a, b, 1) }
@cname("__ltsf2") export c fn espLtS(u32 a, u32 b) : i32 { cmpS(a, b, 1) }
@cname("__lesf2") export c fn espLeS(u32 a, u32 b) : i32 { cmpS(a, b, 1) }
@cname("__gtsf2") export c fn espGtS(u32 a, u32 b) : i32 { cmpS(a, b, -1) }
@cname("__gesf2") export c fn espGeS(u32 a, u32 b) : i32 { cmpS(a, b, -1) }
@cname("__unordsf2") export c fn espUnordS(u32 a, u32 b) : i32 { (a & ~S_SIGN) > S_INF || (b & ~S_SIGN) > S_INF ? 1 : 0 }

// widen is an f32's bits as an f64's
fn widenS(u32 x) : u64 {
    let sign = u64(x & S_SIGN) << 32;
    let e = int((x >> 23) & 255);
    let m = u64(x & S_FRAC);
    if e == 255 { return sign | (m != 0 ? D_NAN | (m << 29) : D_INF); }
    if e != 0 { return sign | (u64.wrap(e + 896) << 52) | (m << 29); }
    if m == 0 { return sign; }
    // a denormal is a normal f64
    let n = clz64(m) - 11;
    sign | (u64.wrap(926 - n) << 52) | ((m << u64.wrap(n)) & D_FRAC)
}

// narrowD rounds an f64's bits to an f32's
fn narrowD(u64 x) : u32 {
    let sign = u32.wrap(x >> 32) & S_SIGN;
    let e = int.wrap((x >> 52) & 2047);
    let m = x & D_FRAC;
    if e == 2047 { return sign | (m != 0 ? S_NAN | (u32.wrap(m >> 29) & S_FRAC) : S_INF); }
    if e == 0 { return sign; }   // far below the least f32
    // the leading one at 52 goes to 30
    packS(sign, e - 896, u32.wrap(shiftSticky(m | D_ONE, 22)))
}

fn floatS(u32 sign, u64 v) : u32 {
    if v == 0 { return 0; }
    let n = clz64(v);
    let m = n == 0 ? shiftSticky(v, 1) : v << u64.wrap(n - 1);
    packS(sign, 189 - (n - 1), u32.wrap(shiftSticky(m, 32)))
}

fn sqrtS(u32 x) : u32 {
    if x & ~S_SIGN == 0 { return x; }
    if x & ~S_SIGN > S_INF { return x | S_NAN; }
    if x & S_SIGN != 0 { return S_NAN; }
    if x == S_INF { return x; }
    var e = int(x >> 23);
    var m = x & S_FRAC;
    if e != 0 { m = m | S_ONE; } else {
        let n = int(espClz32(m)) - 8;
        m = m << u32.wrap(n);
        e = 1 - n;
    }
    e -= 127;
    if e & 1 == 0 {
        m = m << 1;
    } else {
        m = m << 2;
        e -= 1;
    }
    // m * 2^-24 is in [1, 4): 26 bits of root, two of m at a time
    var u32 root = 0;
    var u32 rest = 0;
    var i = 0;
    while i < 26 {
        let pair = i < 13 ? (m >> u32.wrap(24 - 2 * i)) & 3 : 0;
        rest = (rest << 2) | pair;
        let t = (root << 2) | 1;
        root = root << 1;
        if rest >= t {
            rest -= t;
            root = root | 1;
        }
        i += 1;
    }
    // the leading bit is at 25
    packNorm32(0, e / 2 + 127, (root << 5) | (rest != 0 ? 1 : 0))
}

@cname("__extendsfdf2") export c fn espWiden(u32 x) : u64 { widenS(x) }
@cname("__truncdfsf2") export c fn espNarrow(u64 x) : u32 { narrowD(x) }
@cname("__fixsfdi") export c fn espFixS(u32 x) : i64 { espFixD(widenS(x)) }
@cname("__fixsfsi") export c fn espFixSS(u32 x) : i32 { espFixDS(widenS(x)) }
@cname("__fixunssfdi") export c fn espFixuS(u32 x) : u64 { espFixuD(widenS(x)) }
@cname("__fixunssfsi") export c fn espFixuSS(u32 x) : u32 { espFixuDS(widenS(x)) }
@cname("__floatundisf") export c fn espFloatuS(u64 x) : u32 { floatS(0, x) }
@cname("__floatdisf") export c fn espFloatS(i64 x) : u32 { floatS(x < 0 ? S_SIGN : 0, magnitude(x)) }
@cname("__floatunsisf") export c fn espFloatuSS(u32 x) : u32 { floatS(0, u64(x)) }
@cname("__floatsisf") export c fn espFloatSS(i32 x) : u32 { espFloatS(i64(x)) }
@cname("__bi_sqrt32") export c fn espSqrtS(u32 x) : u32 { sqrtS(x) }
