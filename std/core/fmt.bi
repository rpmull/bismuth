// Formatting used by string interpolation: "{value:spec}".
//
// spec := [[fill]align][+][#][0][width][.precision][kind]
//   align: < left, > right, ^ center
//   kind:  d (decimal), x / X (hex), b (binary), o (octal), e (exponent),
//          f (fixed), g (general), % (percent), hex (bytes as hex), ? (debug/quoted)

struct Spec {
    u8   fill = 32;
    u8   align = 0;     // 0 default, '<', '>', '^'
    bool plus = false;
    bool alt = false;
    bool zero = false;
    int  width = 0;
    int  prec = -1;
    u8   kind = 0;      // 0 none, else the kind letter; 'h' for "hex"
}

fn parseSpec(view str s) : Spec {
    var sp = Spec {};
    let n = s.len;
    if n == 0 { return sp; }
    var i = 0;
    if s == "hex" { sp.kind = 104; return sp; }
    if s == "?" { sp.kind = 63; return sp; }
    // fill + align
    if n >= 2 && isAlign(s.byteAt(1)) {
        sp.fill = s.byteAt(0);
        sp.align = s.byteAt(1);
        i = 2;
    } else if isAlign(s.byteAt(0)) {
        sp.align = s.byteAt(0);
        i = 1;
    }
    if i < n && s.byteAt(i) == 43 { sp.plus = true; i += 1; }
    if i < n && s.byteAt(i) == 35 { sp.alt = true; i += 1; }
    if i < n && s.byteAt(i) == 48 { sp.zero = true; i += 1; }
    while i < n && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        sp.width = sp.width * 10 + int(s.byteAt(i) - 48);
        i += 1;
    }
    if i < n && s.byteAt(i) == 46 {
        i += 1;
        sp.prec = 0;
        while i < n && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
            sp.prec = sp.prec * 10 + int(s.byteAt(i) - 48);
            i += 1;
        }
    }
    if i < n {
        if s.sub(i, n) == "hex" { sp.kind = 104; } else { sp.kind = s.byteAt(i); }
    }
    sp
}

fn isAlign(u8 c) : bool { c == 60 || c == 62 || c == 94 }

// pad writes piece into b honoring width/fill/align. numeric pieces
// default to right alignment.
fn writePadded(ref StrBuf b, view Spec sp, view str piece, bool numeric) {
    let len = piece.charCount();
    if sp.width <= len {
        ref b.write(piece);
        return;
    }
    let padN = sp.width - len;
    var align = sp.align;
    if align == 0 { align = numeric ? 62 : 60; }
    if sp.zero && numeric && sp.align == 0 {
        // zero padding goes after the sign
        var start = 0;
        if piece.len > 0 && (piece.byteAt(0) == 45 || piece.byteAt(0) == 43) {
            ref b.writeByte(piece.byteAt(0));
            start = 1;
        }
        // and after a # prefix (0x, 0b, 0o)
        if sp.alt && piece.len >= start + 2 && piece.byteAt(start) == 48 {
            let p = piece.byteAt(start + 1);
            if p == 120 || p == 88 || p == 98 || p == 111 {
                ref b.write(piece.sub(start, start + 2));
                start += 2;
            }
        }
        ref b.writeRepeat(48, padN);
        ref b.write(piece.sub(start, piece.len));
        return;
    }
    if align == 60 {
        ref b.write(piece);
        ref b.writeRepeat(sp.fill, padN);
    } else if align == 62 {
        ref b.writeRepeat(sp.fill, padN);
        ref b.write(piece);
    } else {
        let left = padN / 2;
        ref b.writeRepeat(sp.fill, left);
        ref b.write(piece);
        ref b.writeRepeat(sp.fill, padN - left);
    }
}

// decimalLen is the number of decimal digits of v (at least 1).
fn decimalLen(u64 v) : int {
    var n = 1;
    var x = v;
    while x >= 10000 { x = x / 10000; n += 4; }
    if x >= 100 { n += 2; x = x / 100; }
    if x >= 10 { n += 1; }
    n
}

// decimalInto appends v in decimal: the digits are written straight into
// the buffer from the end, two at a time from a table, and every division
// is by a constant (a multiply).
fn decimalInto(u64 v, ref StrBuf b) unsafe {
    let n = decimalLen(v);
    if b.len + n > b.cap { ref b.reserve(n); }
    let pairs = core.strData("00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899");
    let out = mem.offset(b.data, b.len);
    var i = n;
    var x = v;
    while x >= 100 {
        let r = int(x % 100) * 2;
        x = x / 100;
        i -= 2;
        out[i] = pairs[r];
        out[i + 1] = pairs[r + 1];
    }
    if x >= 10 {
        let r = int(x) * 2;
        out[i - 2] = pairs[r];
        out[i - 1] = pairs[r + 1];
    } else {
        out[i - 1] = 48 + u8.wrap(x);
    }
    b.len += n;
}

fn digitsOf(u64 v, u64 base, bool upper, ref StrBuf b) unsafe {
    if base == 10 {
        decimalInto(v, ref b);
        return;
    }
    var [64]u8 buf;
    var i = 64;
    var x = v;
    if x == 0 {
        ref b.writeByte(48);
        return;
    }
    while x > 0 {
        let d = u8.wrap(x % base);
        i -= 1;
        if d < 10 { buf[i] = 48 + d; } else { buf[i] = (upper ? 55 : 87) + d; }
        x = x / base;
    }
    ref b.writeBytes(mem.offset(mem.cast<u8>(mem.addr(buf)), i), 64 - i);
}

// fmtIntPlain and fmtUintPlain are fmtInt and fmtUint with an empty spec.
// The compiler calls them for a "\{x\}" written without one, so a program
// that formats no number with a spec does not link the spec parser, the
// padding or (through the e, f, g and % kinds) the float formatter. They
// stay calls (@noinline), as fmtInt and fmtUint were at those places.
@noinline
fn fmtIntPlain(ref StrBuf b, int v) {
    if v < 0 {
        ref b.writeByte(45);
        digitsOf(u64.wrap(0 - v), 10, false, ref b);
    } else {
        digitsOf(u64.wrap(v), 10, false, ref b);
    }
}

@noinline
fn fmtUintPlain(ref StrBuf b, u64 v) { digitsOf(v, 10, false, ref b); }

// fmtStrPlain is fmtStr with an empty spec, unquoted.
@noinline
fn fmtStrPlain(ref StrBuf b, view str s) { ref b.write(s); }

fn fmtInt(ref StrBuf b, int v, view str spec) {
    if spec.len == 0 {
        fmtIntPlain(ref b, v);
        return;
    }
    let sp = parseSpec(spec);
    if sp.kind == 101 || sp.kind == 102 || sp.kind == 103 || sp.kind == 37 {
        fmtFloat(ref b, f64(v), spec, false);
        return;
    }
    var t = StrBuf.new();
    var mag = v < 0 ? u64.wrap(0 - v) : u64.wrap(v);
    if v < 0 { ref t.writeByte(45); } else if sp.plus { ref t.writeByte(43); }
    writeDigitsKind(ref t, mag, sp);
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

fn writeDigitsKind(ref StrBuf t, u64 mag, view Spec sp) {
    if sp.kind == 120 || sp.kind == 104 {
        if sp.alt { ref t.write("0x"); }
        digitsOf(mag, 16, false, ref t);
    } else if sp.kind == 88 {
        if sp.alt { ref t.write("0X"); }
        digitsOf(mag, 16, true, ref t);
    } else if sp.kind == 98 {
        if sp.alt { ref t.write("0b"); }
        digitsOf(mag, 2, false, ref t);
    } else if sp.kind == 111 {
        if sp.alt { ref t.write("0o"); }
        digitsOf(mag, 8, false, ref t);
    } else {
        digitsOf(mag, 10, false, ref t);
    }
}

fn fmtUint(ref StrBuf b, u64 v, view str spec, int bits) {
    if spec.len == 0 {
        digitsOf(v, 10, false, ref b);
        return;
    }
    let sp = parseSpec(spec);
    if sp.kind == 101 || sp.kind == 102 || sp.kind == 103 || sp.kind == 37 {
        fmtFloat(ref b, f64(v), spec, false);
        return;
    }
    var t = StrBuf.new();
    if sp.plus { ref t.writeByte(43); }
    writeDigitsKind(ref t, v, sp);
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

fn fmtBool(ref StrBuf b, bool v, view str spec) {
    let s = v ? "true" : "false";
    if spec.len == 0 {
        ref b.write(s);
        return;
    }
    writePadded(ref b, parseSpec(spec), s, false);
}

fn fmtChar(ref StrBuf b, char c, view str spec, bool quoted) {
    // the debug form (in a struct, list or with ?) is the char's literal
    if quoted || spec == "?" {
        ref b.writeByte(39);
        if c == '\'' { ref b.write("\\'"); }
        else if c == '\\' { ref b.write("\\\\"); }
        else if c == '\n' { ref b.write("\\n"); }
        else if c == '\t' { ref b.write("\\t"); }
        else if c == '\r' { ref b.write("\\r"); }
        else if c == '\0' { ref b.write("\\0"); }
        else { ref b.writeChar(c); }
        ref b.writeByte(39);
        return;
    }
    if spec.len == 0 {
        ref b.writeChar(c);
        return;
    }
    var t = StrBuf.new();
    ref t.writeChar(c);
    let piece = ref t.take();
    writePadded(ref b, parseSpec(spec), piece, false);
}

fn fmtStr(ref StrBuf b, view str s, view str spec, bool quoted) {
    if quoted || spec == "?" {
        ref b.writeByte(34);
        var i = 0;
        while i < s.len {
            let c = s.byteAt(i);
            if c == 34 { ref b.write("\\\""); }
            else if c == 92 { ref b.write("\\\\"); }
            else if c == 10 { ref b.write("\\n"); }
            else if c == 9 { ref b.write("\\t"); }
            else if c == 13 { ref b.write("\\r"); }
            else { ref b.writeByte(c); }
            i += 1;
        }
        ref b.writeByte(34);
        return;
    }
    if spec.len == 0 {
        ref b.write(s);
        return;
    }
    let sp = parseSpec(spec);
    if sp.prec >= 0 && sp.prec < s.len {
        // precision counts characters: cut after the prec-th, never inside one
        var i = 0;
        var chars = 0;
        while i < s.len && chars < sp.prec {
            i += 1;
            while i < s.len && (s.byteAt(i) & 192) == 128 { i += 1; }
            chars += 1;
        }
        writePadded(ref b, sp, s.sub(0, i), false);
        return;
    }
    writePadded(ref b, sp, s, false);
}

// fmtName writes a plain enum's name or null, padded as spec says (the
// debug spec ? leaves it unquoted).
fn fmtName(ref StrBuf b, view str s, view str spec) {
    if spec.len == 0 || spec == "?" {
        ref b.write(s);
        return;
    }
    fmtStr(ref b, s, spec, false);
}

fn fmtPtr(ref StrBuf b, *u8 p) {
    ref b.write("0x");
    digitsOf(u64(core.bitcast<int>(p)), 16, false, ref b);
}

fn fmtBytes(ref StrBuf b, *u8 p, int n, view str spec) unsafe {
    if spec == "hex" || spec == "x" {
        var i = 0;
        while i < n {
            let v = p[i];
            let hi = v >> 4;
            let lo = v & 15;
            ref b.writeByte(hi < 10 ? 48 + hi : 87 + hi);
            ref b.writeByte(lo < 10 ? 48 + lo : 87 + lo);
            i += 1;
        }
        return;
    }
    ref b.writeByte(91);
    var i = 0;
    while i < n {
        if i > 0 { ref b.write(", "); }
        fmtUint(ref b, u64(p[i]), spec, 8);
        i += 1;
    }
    ref b.writeByte(93);
}

// fmtFloat formats a float. With no precision it prints the shortest
// representation that reads back as the same value, always with a
// fractional part or exponent (1.0, 0.1, 1e+30).
fn fmtFloat(ref StrBuf b, f64 v, view str spec, bool is32) unsafe {
    var [64]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    if spec.len == 0 {
        writeShortestFloat(ref b, v, is32);
        return;
    }
    let sp = parseSpec(spec);
    var prec = sp.prec;
    var kind = sp.kind;
    var val = v;
    var pct = false;
    if kind == 37 {
        val = v * 100.0;
        pct = true;
        kind = 102;
    }
    var t = StrBuf.new();
    // the sign bit, not >= 0.0: -0.0 prints its own minus, and NaN no sign
    if sp.plus && val == val && core.bitcast<int>(val) >= 0 { ref t.writeByte(43); }
    if val != val {
        // C prints a NaN with its sign bit (-nan); NaN has no sign
        ref t.write("nan");
    } else if (kind == 0 || kind == 63) && prec < 0 {
        writeShortestFloat(ref t, val, is32);
    } else {
        if kind == 0 { kind = 102; }
        if prec < 0 { prec = 6; }
        var fmt = "%.*f";
        if kind == 101 { fmt = "%.*e"; }
        if kind == 103 { fmt = "%.*g"; }
        let n = int(fmtFloatC(bp, 64, core.strData(fmt), i32(prec), val));
        if n < 0 {
            ref t.write("?");
        } else if n < 64 {
            ref t.writeBytes(bp, n);
        } else {
            // snprintf returned the length it needed: 1e100 or a long precision
            let big = mem.alloc<u8>(n + 1);
            fmtFloatC(big, n + 1, core.strData(fmt), i32(prec), val);
            ref t.writeBytes(big, n);
            mem.free(big);
        }
    }
    if pct { ref t.writeByte(37); }
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

// writeShortestFloat writes the fewest significant digits p (up to 17)
// whose correctly rounded form, %.{p-1}e, reads back as v (as an f32 for
// is32), in %f form for exponents -5 to 16 (an integer exactly, as %.1f
// prints it) and in %e form otherwise.
//
// The digits come from Ryu (Ulf Adams, PLDI 2018): the shortest digits in
// the interval that rounds to v, the closest to v among them. Where the
// interval is symmetric (every float but a power of two) those are the
// correctly rounded p digits, so the text is the one a search with
// snprintf and strtod finds. A power of two's interval is narrower below:
// Ryu could take a shorter form there that is not the rounded one, so
// those few values search with snprintf, from 15 digits (6 for f32): when
// 15 rounded digits read back, the shortest form is them with trailing
// zeros dropped. An f32 read back through an f64, as the search did,
// rounds twice: a decimal whose f64 is one end of the f32's interval
// exactly may read back differently from what the interval says, so an
// f32 whose interval ends have such a decimal of 9 digits or fewer
// (f32Straddles) searches too. A value exactly halfway between two shortest forms takes
// the one the C library's printf takes, as the search did: the even last
// digit with glibc and macOS, the larger with Windows' ucrt.
fn writeShortestFloat(ref StrBuf b, f64 v, bool is32) unsafe {
    if v != v {
        ref b.write("nan");
        return;
    }
    if v > 1.7976931348623157e308 {
        ref b.write("inf");
        return;
    }
    if v < -1.7976931348623157e308 {
        ref b.write("-inf");
        return;
    }
    let neg = core.bitcast<int>(v) < 0;
    let a = neg ? 0.0 - v : v;
    if neg { ref b.writeByte(45); }
    // an integer below 2^53 (2^24 for f32): its own digits are the
    // shortest, and %.1f prints it exactly
    if a < (is32 ? 16777216.0 : 9007199254740992.0) && f64(int(a)) == a {
        decimalInto(u64(int(a)), ref b);
        ref b.write(".0");
        return;
    }
    let (digits, exp10) = shortestDigits(a, is32);
    // the digits, then where the point goes
    var [24]u8 dbuf;
    let dp = mem.cast<u8>(mem.addr(dbuf));
    var p = 0;
    var x = digits;
    while x > 0 {
        p += 1;
        x = x / 10;
    }
    x = digits;
    var i = p;
    while i > 0 {
        i -= 1;
        dp[i] = u8.wrap(48 + x % 10);
        x = x / 10;
    }
    let e = exp10 + p - 1;
    if e >= -5 && e < 17 {
        if p - 1 - e < 1 {
            // all the digits are left of the point: an integer, below 10^17
            decimalInto(u64(int(a)), ref b);
            ref b.write(".0");
        } else if e >= 0 {
            ref b.writeBytes(dp, e + 1);
            ref b.writeByte(46);
            ref b.writeBytes(mem.offset(dp, e + 1), p - e - 1);
        } else {
            ref b.write("0.");
            var z = -e - 1;
            while z > 0 {
                ref b.writeByte(48);
                z -= 1;
            }
            ref b.writeBytes(dp, p);
        }
        return;
    }
    ref b.writeByte(dp[0]);
    if p > 1 {
        ref b.writeByte(46);
        ref b.writeBytes(mem.offset(dp, 1), p - 1);
    }
    ref b.write(e < 0 ? "e-" : "e+");
    let ae = e < 0 ? -e : e;
    if ae < 10 { ref b.writeByte(48); }
    decimalInto(u64(ae), ref b);
}

// shortestDigits is the positive finite non-zero a's fewest significant
// digits whose correctly rounded form reads back as a (as an f32 for
// is32), as (digits, exponent) for digits * 10^exponent: the digits
// writeShortestFloat prints (see there for how), which std.encoding.json
// lays out its own way.
fn shortestDigits(f64 a, bool is32) : (u64, int) unsafe {
    var u64 mant = 0;
    var ex = 0;
    var e2 = 0;
    var u64 m2 = 0;
    if is32 {
        let fb = u64(core.bitcast<u32>(f32(a)));
        mant = fb & 0x7fffff;
        ex = int(fb >> 23);
        e2 = (ex == 0 ? 1 : ex) - 127 - 23 - 2;
        m2 = ex == 0 ? mant : mant | 0x800000;
    } else {
        let db = core.bitcast<u64>(a);
        mant = db & 0xfffffffffffff;
        ex = int(db >> 52);
        e2 = (ex == 0 ? 1 : ex) - 1023 - 52 - 2;
        m2 = ex == 0 ? mant : mant | 0x10000000000000;
    }
    if (mant == 0 && ex > 1) || (is32 && f32Straddles(a, e2)) {
        return shortestByC(a, is32, (is32 && ex == 0) ? 1 : 0);
    }
    ryuShortest(m2, e2, ex <= 1 || mant != 0)
}

// shortestByC finds v's (positive) shortest digits with snprintf and
// strtod, as (digits, exponent) for digits * 10^exponent: the first of
// from, from + 1, ... 17 rounded digits that reads back as v, without
// trailing zeros. from 0 means 15 (6 for f32), right for a normal float:
// when that many rounded digits read back, a shorter form that does is
// them with zeros at the end.
fn shortestByC(f64 v, bool is32, int from) : (u64, int) unsafe {
    var [64]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    var p = from > 0 ? from : is32 ? 6 : 15;
    var n = 0;
    while p <= 17 {
        n = int(fmtFloatC(bp, 64, core.strData("%.*e"), i32(p - 1), v));
        let back = strtod(bp, mem.null<u8>());
        if is32 {
            if f32(back) == f32(v) { break; }
        } else if back == v {
            break;
        }
        p += 1;
    }
    var u64 digits = 0;
    var nd = 0;
    var k = 0;
    while k < n && bp[k] != 101 {
        let c = bp[k];
        if c >= 48 && c <= 57 {
            digits = digits * 10 + u64(c - 48);
            nd += 1;
        }
        k += 1;
    }
    var e = 0;
    var neg = false;
    k += 1;
    if k < n && bp[k] == 45 { neg = true; }
    k += 1;
    while k < n {
        e = e * 10 + int(bp[k] - 48);
        k += 1;
    }
    if neg { e = -e; }
    var exp10 = e - (nd - 1);
    while digits != 0 && digits % 10 == 0 {
        digits = digits / 10;
        exp10 += 1;
    }
    (digits, exp10)
}

// f32Straddles reports whether a decimal of 9 digits or fewer reads as
// an f64 that is exactly one end of the f32 a's rounding interval (a is
// m2 * 2^(e2 + 2), not a power of two above the smallest normal): there
// strtod then f32() can disagree with the interval. The ends are a plus
// and minus half an ulp, f64s whose own shortest forms tell.
fn f32Straddles(f64 a, int e2) : bool unsafe {
    let h = core.bitcast<f64>(u64(e2 + 1 + 1023) << 52);
    f64ShortLen(a + h) <= 9 || f64ShortLen(a - h) <= 9
}

// f64ShortLen is the number of digits of the positive normal x's shortest
// form; 0 for a power of two, whose interval this does not work out.
fn f64ShortLen(f64 x) : int unsafe {
    let db = core.bitcast<u64>(x);
    let mant = db & 0xfffffffffffff;
    let ex = int(db >> 52);
    if mant == 0 || ex == 0 { return 0; }
    let r = ryuShortest(mant | 0x10000000000000, ex - 1023 - 52 - 2, true);
    var n = 0;
    var d = r.0;
    while d > 0 {
        n += 1;
        d = d / 10;
    }
    n
}

// ---------------------------------------------------------------- Ryu

const RYU_POW5_INV_BITS = 125;
const RYU_POW5_BITS = 125;
const RYU_INV_COUNT = 342;          // 2^k / 5^i for i below this
const RYU_POW_COUNT = 326;          // 5^i for i below this

fn ryuPow5Bits(int e) : int { ((e * 1217359) >> 19) + 1 }
fn ryuLog10Pow2(int e) : int { (e * 78913) >> 18 }
fn ryuLog10Pow5(int e) : int { (e * 732923) >> 20 }

fn ryuMultipleOfPow5(u64 v, int p) : bool {
    var x = v;
    var c = 0;
    while x != 0 && x % 5 == 0 {
        x = x / 5;
        c += 1;
    }
    c >= p
}

fn ryuMultipleOfPow2(u64 v, int p) : bool { (v & ((u64(1) << u64(p)) - 1)) == 0 }

// ryuMulShift is (m * mul) >> j for the 128-bit mul (lo, hi), j >= 64.
fn ryuMulShift(u64 m, u64 lo, u64 hi, int j) : u64 {
    let (h0, l0) = core.mulWide(m, lo);
    let (h2, l2) = core.mulWide(m, hi);
    let sl = l2 + h0;
    let sh = h2 + (sl < h0 ? u64(1) : u64(0));
    let s = j - 64;
    if s == 0 { return sl; }
    if s < 64 { return (sl >> u64(s)) | (sh << u64(64 - s)); }
    sh >> u64(s - 64)
}

// ryuTables is Ryu's two tables of 125-bit numbers as (lo, hi) pairs:
// floor(2^(bits(5^i) - 1 + 125) / 5^i) + 1 for i below RYU_INV_COUNT,
// then 5^i scaled to 125 bits for i below RYU_POW_COUNT. They are worked
// out on first use, in 32-bit limbs (two threads racing here write the
// same values), along with ryuTiesAway; an ESP32 has them in its flash.
fn ryuTables() : *u64 unsafe {
    if RT_SMALL { return ryuFixed(); }
    let t = mem.cast<u64>(core.static<[1336]u64>("rt.fmt.ryu"));
    let ready = core.static<int>("rt.fmt.ryuReady");
    if core.atomicLoad(ready) == 2 { return t; }
    if !core.atomicCas(ready, 0, 1) {
        while core.atomicLoad(ready) != 2 { sysYield(); }
        return t;
    }
    var [34]u64 limbs = [0; 34];
    let big = mem.cast<u64>(mem.addr(limbs));
    // 5^i, by repeated multiplication
    big[0] = 1;
    var nl = 1;
    let pw = mem.offset(t, 2 * RYU_INV_COUNT);
    for i in 0..RYU_POW_COUNT {
        var top = big[nl - 1];
        var bl = (nl - 1) * 32;
        while top != 0 {
            bl += 1;
            top = top >> 1;
        }
        if bl >= RYU_POW5_BITS {
            ryuWindow(big, nl, bl - RYU_POW5_BITS, mem.offset(pw, 2 * i));
        } else {
            ryuWindow(big, nl, 0, mem.offset(pw, 2 * i));
            let sh = RYU_POW5_BITS - bl;
            let lo = pw[2 * i];
            let hi = pw[2 * i + 1];
            if sh >= 64 {
                pw[2 * i + 1] = lo << u64(sh - 64);
                pw[2 * i] = 0;
            } else {
                pw[2 * i + 1] = (hi << u64(sh)) | (lo >> u64(64 - sh));
                pw[2 * i] = lo << u64(sh);
            }
        }
        var u64 c = 0;
        for k in 0..nl {
            let y = big[k] * 5 + c;
            big[k] = y & 0xffffffff;
            c = y >> 32;
        }
        if c != 0 {
            big[nl] = c;
            nl += 1;
        }
    }
    // floor(2^1024 / 5^i), by repeated division
    for k in 0..34 { big[k] = 0; }
    big[32] = 1;
    for i in 0..RYU_INV_COUNT {
        let j = ryuPow5Bits(i) - 1 + RYU_POW5_INV_BITS;
        let out = mem.offset(t, 2 * i);
        ryuWindow(big, 33, 1024 - j, out);
        out[0] = out[0] + 1;
        if out[0] == 0 { out[1] = out[1] + 1; }
        var u64 r = 0;
        var k = 32;
        while k >= 0 {
            let y = (r << 32) | big[k];
            big[k] = y / 5;
            r = y % 5;
            k -= 1;
        }
    }
    // how printf rounds an exact tie: 2.5 to "2e+00" (to even) or "3e+00"
    var [16]u8 probe;
    let pp = mem.cast<u8>(mem.addr(probe));
    fmtFloatC(pp, 16, core.strData("%.*e"), i32(0), 2.5);
    core.static<int>("rt.fmt.ryuTiesAway")[0] = pp[0] == 51 ? 1 : 0;
    core.atomicStore(ready, 2);
    t
}

// ryuWindow writes bits s to s + 127 of the number in nl 32-bit limbs to
// out as (lo, hi).
fn ryuWindow(*u64 big, int nl, int s, *u64 out) unsafe {
    var [4]u64 w;
    for j in 0..4 {
        let pos = s + 32 * j;
        let idx = pos >> 5;
        let off = pos & 31;
        var u64 x = 0;
        if idx < nl { x = big[idx] >> u64(off); }
        if off != 0 && idx + 1 < nl { x = x | (big[idx + 1] << u64(32 - off)); }
        w[j] = x & 0xffffffff;
    }
    out[0] = w[0] | (w[1] << 32);
    out[1] = w[2] | (w[3] << 32);
}

// ryuShortest is Ryu's d2d for the positive float m2 * 2^e2: the
// shortest digits in its rounding interval, the closest to it among
// them, as (digits, exponent) for digits * 10^exponent. m2 is even when
// the interval's ends round to it; mmShift is false when the interval is
// narrower below (a power of two above the smallest normal).
fn ryuShortest(u64 m2, int e2, bool mmShift) : (u64, int) unsafe {
    let t = ryuTables();
    let tiesAway = core.static<int>("rt.fmt.ryuTiesAway")[0] != 0;
    let acceptBounds = (m2 & 1) == 0;
    let mv = 4 * m2;
    let u64 mmS = mmShift ? 1 : 0;
    var u64 vr = 0;
    var u64 vp = 0;
    var u64 vm = 0;
    var e10 = 0;
    var vmIsTrailingZeros = false;
    var vrIsTrailingZeros = false;
    if e2 >= 0 {
        let q = ryuLog10Pow2(e2) - (e2 > 3 ? 1 : 0);
        e10 = q;
        let k = RYU_POW5_INV_BITS + ryuPow5Bits(q) - 1;
        let i = -e2 + q + k;
        let lo = t[2 * q];
        let hi = t[2 * q + 1];
        vr = ryuMulShift(mv, lo, hi, i);
        vp = ryuMulShift(mv + 2, lo, hi, i);
        vm = ryuMulShift(mv - 1 - mmS, lo, hi, i);
        if q <= 21 {
            // only one of mp, mv and mm can be a multiple of 5, if any
            if mv % 5 == 0 {
                vrIsTrailingZeros = ryuMultipleOfPow5(mv, q);
            } else if acceptBounds {
                vmIsTrailingZeros = ryuMultipleOfPow5(mv - 1 - mmS, q);
            } else if ryuMultipleOfPow5(mv + 2, q) {
                vp -= 1;
            }
        }
    } else {
        let q = ryuLog10Pow5(-e2) - (-e2 > 1 ? 1 : 0);
        e10 = q + e2;
        let i = -e2 - q;
        let k = ryuPow5Bits(i) - RYU_POW5_BITS;
        let j = q - k;
        let pw = mem.offset(t, 2 * RYU_INV_COUNT);
        let lo = pw[2 * i];
        let hi = pw[2 * i + 1];
        vr = ryuMulShift(mv, lo, hi, j);
        vp = ryuMulShift(mv + 2, lo, hi, j);
        vm = ryuMulShift(mv - 1 - mmS, lo, hi, j);
        if q <= 1 {
            // mv has at least q trailing zero bits: vr's digits are exact
            vrIsTrailingZeros = true;
            if acceptBounds {
                vmIsTrailingZeros = mmShift;
            } else {
                vp -= 1;
            }
        } else if q < 63 {
            vrIsTrailingZeros = ryuMultipleOfPow2(mv, q);
        }
    }
    var removed = 0;
    var u64 last = 0;
    var u64 output = 0;
    if vmIsTrailingZeros || vrIsTrailingZeros {
        // the general case, rarely taken
        while vp / 10 > vm / 10 {
            vmIsTrailingZeros = vmIsTrailingZeros && vm % 10 == 0;
            vrIsTrailingZeros = vrIsTrailingZeros && last == 0;
            last = vr % 10;
            vr = vr / 10;
            vp = vp / 10;
            vm = vm / 10;
            removed += 1;
        }
        if vmIsTrailingZeros {
            while vm % 10 == 0 {
                vrIsTrailingZeros = vrIsTrailingZeros && last == 0;
                last = vr % 10;
                vr = vr / 10;
                vp = vp / 10;
                vm = vm / 10;
                removed += 1;
            }
        }
        // an exact tie (....50..0) rounds to even, or up as printf does
        // where it rounds ties away from zero
        if vrIsTrailingZeros && last == 5 && vr % 2 == 0 && !tiesAway { last = 4; }
        let up = (vr == vm && (!acceptBounds || !vmIsTrailingZeros)) || last >= 5;
        output = vr + (up ? u64(1) : u64(0));
    } else {
        var roundUp = false;
        if vp / 100 > vm / 100 {
            roundUp = vr % 100 >= 50;
            vr = vr / 100;
            vp = vp / 100;
            vm = vm / 100;
            removed += 2;
        }
        while vp / 10 > vm / 10 {
            roundUp = vr % 10 >= 5;
            vr = vr / 10;
            vp = vp / 10;
            vm = vm / 10;
            removed += 1;
        }
        output = vr + ((vr == vm || roundUp) ? u64(1) : u64(0));
    }
    (output, e10 + removed)
}

// ---------------------------------------------------------------- Eisel-Lemire

// Decimal text to the nearest f64 (ties to even) without strtod: the
// algorithm of Eisel and Lemire (Lemire, "Number Parsing at a Gigabyte per
// Second", SPE 2021; Mushtak and Lemire, "Fast Number Parsing Without
// Fallback", SPE 2023) as fast_float has it. Up to 19 significant digits w
// and the power of ten q give w * 10^q; w, normalized, times a 128-bit
// approximation of 5^q holds the result's 53 bits and how to round them.
// Text it does not handle (hex floats, inf, nan) and the rare product it
// cannot decide go to strtod, so results are strtod's, only faster and the
// same on every C library.

const EL_MIN_Q = -342;
const EL_MAX_Q = 308;
const EL_COUNT = 651;               // EL_MAX_Q - EL_MIN_Q + 1

// elTable is fast_float's table of 128-bit powers of five as (lo, hi)
// pairs, q from EL_MIN_Q: for q >= 0 the top 128 bits of 5^q; for q < 0,
// with z the bit length of 5^-q, the top 128 bits of
// floor(2^b / 5^-q) + 1, b = z + 127 for q >= -27 and 2z + 128 below.
// Worked out on first use in 32-bit limbs, as Ryu's tables are.
fn elTable() : *u64 unsafe {
    let t = mem.cast<u64>(core.static<[1302]u64>("rt.fmt.el"));
    let ready = core.static<int>("rt.fmt.elReady");
    if core.atomicLoad(ready) == 2 { return t; }
    if !core.atomicCas(ready, 0, 1) {
        while core.atomicLoad(ready) != 2 { sysYield(); }
        return t;
    }
    // 5^q for q >= 0, by repeated multiplication (5^308 has 716 bits)
    var [26]u64 pl = [0; 26];
    let big = mem.cast<u64>(mem.addr(pl));
    big[0] = 1;
    var nl = 1;
    for q in 0..=EL_MAX_Q {
        elTop128(big, nl, mem.offset(t, 2 * (q - EL_MIN_Q)));
        var u64 c = 0;
        for k in 0..nl {
            let y = big[k] * 5 + c;
            big[k] = y & 0xffffffff;
            c = y >> 32;
        }
        if c != 0 {
            big[nl] = c;
            nl += 1;
        }
    }
    // floor(2^2048 / 5^n) for n = -q, by repeated division by 5
    var [66]u64 xl = [0; 66];
    let x = mem.cast<u64>(mem.addr(xl));
    x[64] = 1;
    var [66]u64 yl = [0; 66];
    let y = mem.cast<u64>(mem.addr(yl));
    for n in 1..=(0 - EL_MIN_Q) {
        var u64 r = 0;
        var k = 64;
        while k >= 0 {
            let v = (r << 32) | x[k];
            x[k] = v / 5;
            r = v % 5;
            k -= 1;
        }
        let z = ryuPow5Bits(n);
        let b = n <= 27 ? z + 127 : 2 * z + 128;
        // y = (x >> (2048 - b)) + 1 = floor(2^b / 5^n) + 1
        let s = 2048 - b;
        let ws = s >> 5;
        let bs = s & 31;
        var ny = 0;
        for j in 0..66 {
            let i = j + ws;
            var u64 w = 0;
            if i < 65 { w = x[i] >> u64(bs); }
            if bs != 0 && i + 1 < 65 { w = w | (x[i + 1] << u64(32 - bs)); }
            y[j] = w & 0xffffffff;
            if y[j] != 0 { ny = j + 1; }
        }
        var j = 0;
        var u64 carry = 1;
        while carry != 0 {
            let v = y[j] + carry;
            y[j] = v & 0xffffffff;
            carry = v >> 32;
            j += 1;
        }
        if j > ny { ny = j; }
        elTop128(y, ny, mem.offset(t, 2 * (0 - n - EL_MIN_Q)));
    }
    core.atomicStore(ready, 2);
    t
}

// elTop128 writes the top 128 bits of the number in nl 32-bit limbs to
// out as (lo, hi), shifted up so the highest one bit is bit 127.
fn elTop128(*u64 big, int nl, *u64 out) unsafe {
    var top = big[nl - 1];
    var bl = (nl - 1) * 32;
    while top != 0 {
        bl += 1;
        top = top >> 1;
    }
    if bl >= 128 {
        ryuWindow(big, nl, bl - 128, out);
        return;
    }
    ryuWindow(big, nl, 0, out);
    let sh = 128 - bl;
    let lo = out[0];
    let hi = out[1];
    if sh >= 64 {
        out[1] = lo << u64(sh - 64);
        out[0] = 0;
    } else {
        out[1] = (hi << u64(sh)) | (lo >> u64(64 - sh));
        out[0] = lo << u64(sh);
    }
}

// eiselLemire sets out to the f64 nearest w * 10^q (w > 0), ties to even,
// and reports whether it could tell; false only for a product too close to
// call, which never happens for q in -27..=55.
fn eiselLemire(u64 w, int q, ref f64 out) : bool unsafe {
    if q < EL_MIN_Q {
        out = 0.0;
        return true;
    }
    if q > EL_MAX_Q {
        out = core.bitcast<f64>(0x7ff0000000000000u64);
        return true;
    }
    let lz = w.leadingZeros();
    let wn = w << u64(lz);
    let t = elTable();
    let ti = 2 * (q - EL_MIN_Q);
    var (hi, lo) = core.mulWide(wn, t[ti + 1]);
    // the lower half of 5^q only matters when the bits below the 55 kept
    // ones are all ones
    if (hi & 0x1ff) == 0x1ff {
        let (h2, l2) = core.mulWide(wn, t[ti]);
        let nlo = lo + h2;
        if nlo < h2 { hi += 1; }
        lo = nlo;
        if lo == 0xffffffffffffffffu64 && (q < -27 || q > 55) { return false; }
    }
    let upper = int(hi >> 63);
    var mant = hi >> u64(upper + 9);
    var p2 = (((152170 + 65536) * q) >> 16) + 63 + upper - lz + 1023;
    if p2 <= 0 {
        // subnormal, or zero
        if 1 - p2 >= 64 {
            out = 0.0;
            return true;
        }
        mant = mant >> u64(1 - p2);
        mant += mant & 1;
        mant = mant >> 1;
        p2 = mant < (u64(1) << 52) ? 0 : 1;
        out = core.bitcast<f64>((u64(p2) << 52) | mant);
        return true;
    }
    // exactly halfway between two f64s: round to even, not up
    if lo <= 1 && q >= -4 && q <= 23 && (mant & 3) == 1 && (mant << u64(upper + 9)) == hi {
        mant = mant & ~u64(1);
    }
    mant += mant & 1;
    mant = mant >> 1;
    if mant >= (u64(2) << 52) {
        mant = u64(1) << 52;
        p2 += 1;
    }
    mant = mant & ~(u64(1) << 52);
    if p2 >= 0x7ff {
        out = core.bitcast<f64>(0x7ff0000000000000u64);
        return true;
    }
    out = core.bitcast<f64>((u64(p2) << 52) | mant);
    true
}

// parseF64 reads the n bytes at p as a decimal number
// ([+-]digits[.digits][(e|E)[+-]digits], with a digit before or after the
// point) into out and reports whether it could; false means other text, or
// a value only strtod can settle (more than 19 digits that leave it
// between two f64s, or a product eiselLemire can't call).
fn parseF64(*u8 p, int n, ref f64 out) : bool unsafe {
    var i = 0;
    var neg = false;
    if i < n && (p[i] == 45 || p[i] == 43) {
        neg = p[i] == 45;
        i += 1;
    }
    var u64 m = 0;
    var nd = 0;
    var e10 = 0;
    var truncated = false;
    var any = false;
    while i < n && p[i] >= 48 && p[i] <= 57 {
        let d = u64(p[i] - 48);
        any = true;
        if nd < 19 {
            if m != 0 || d != 0 {
                m = m * 10 + d;
                nd += 1;
            }
        } else {
            e10 += 1;
            if d != 0 { truncated = true; }
        }
        i += 1;
    }
    if i < n && p[i] == 46 {
        i += 1;
        while i < n && p[i] >= 48 && p[i] <= 57 {
            let d = u64(p[i] - 48);
            any = true;
            if nd < 19 {
                if m != 0 || d != 0 {
                    m = m * 10 + d;
                    nd += 1;
                }
                e10 -= 1;
            } else if d != 0 {
                truncated = true;
            }
            i += 1;
        }
    }
    if !any { return false; }
    if i < n && (p[i] == 101 || p[i] == 69) {
        i += 1;
        var eneg = false;
        if i < n && (p[i] == 45 || p[i] == 43) {
            eneg = p[i] == 45;
            i += 1;
        }
        if i >= n || p[i] < 48 || p[i] > 57 { return false; }
        var e = 0;
        while i < n && p[i] >= 48 && p[i] <= 57 {
            if e < 100000 { e = e * 10 + int(p[i] - 48); }
            i += 1;
        }
        e10 += eneg ? 0 - e : e;
    }
    if i != n { return false; }
    var f64 r = 0.0;
    if m == 0 {
        r = 0.0;
    } else if !truncated && m <= 9007199254740992 && e10 >= -22 && e10 <= 22 {
        // Clinger's fast path: both are exact f64s, one rounding
        r = f64(m);
        var f64 pw = 1.0;
        var k = e10 < 0 ? 0 - e10 : e10;
        while k > 0 {
            pw *= 10.0;
            k -= 1;
        }
        r = e10 < 0 ? r / pw : r * pw;
    } else {
        if !eiselLemire(m, e10, ref r) { return false; }
        if truncated {
            // the digits dropped put it between m and m + 1
            var f64 r2 = 0.0;
            if !eiselLemire(m + 1, e10, ref r2) || r2 != r { return false; }
        }
    }
    out = neg ? -r : r;
    true
}
