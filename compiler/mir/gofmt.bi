// gofmt: the parts of Go's fmt and strconv packages the IR interpreter
// (interp.bi) uses to model printf, snprintf and strtod, ported so its
// output matches the Go interpreter byte for byte: fmt's flag, width and
// precision handling (fmtInteger, fmtFloat, pad), strconv.FormatFloat
// ('e', 'f', 'g' with a precision or shortest) and strconv.ParseFloat's
// syntax and range check.
//
// Values are canonical bits in an int, as in eval.bi; float arguments are
// f64 bit patterns.

import util;
import mir.eval;

// Flags is Go's fmt.fmtFlags plus width and precision.
struct Flags {
    bool sharp;
    bool zero;
    bool plus;
    bool minus;
    bool space;
    int wid;
    bool widPresent;
    int prec;
    bool precPresent;
}

fn noFlags() : Flags {
    Flags { sharp: false, zero: false, plus: false, minus: false, space: false, wid: 0, widPresent: false, prec: 0, precPresent: false }
}

// flagChars sets the flags named by the characters of s ("-+ #0").
fn flagChars(ref Flags f, view str s) {
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 35 { f.sharp = true; }
        if c == 48 { f.zero = true; }
        if c == 43 { f.plus = true; }
        if c == 45 { f.minus = true; }
        if c == 32 { f.space = true; }
        i += 1;
    }
}

// widthText applies the width written as strconv.Itoa(w) after the flags
// of a format ("%-5d": a negative width reads as the '-' flag; "%0d": a
// zero width reads as the '0' flag and no width).
fn widthText(ref Flags f, int w) {
    if w < 0 {
        f.minus = true;
        f.wid = -w;
        f.widPresent = true;
    } else if w == 0 {
        f.zero = true;
    } else {
        f.wid = w;
        f.widPresent = true;
    }
}

// widthArg applies a width taken from an argument ("%*d").
fn widthArg(ref Flags f, int w) {
    f.wid = w;
    f.widPresent = true;
    if w < 0 {
        f.wid = -w;
        f.minus = true;
        f.zero = false;
    }
}

// withoutZero is s without '0' characters.
fn withoutZero(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) != 48 { ref b.writeByte(s.byteAt(i)); }
        i += 1;
    }
    b.str()
}

// ---------------------------------------------------------------- padding

fn writePadding(ref StrBuf b, view Flags f, int n) {
    if n <= 0 { return; }
    var c = u8(32);
    if f.zero && !f.minus { c = u8(48); }
    ref b.writeRepeat(c, n);
}

// runeCount is utf8.RuneCountInString (an invalid byte counts as one).
fn runeCount(view str s) : int {
    var n = 0;
    var i = 0;
    let l = s.len();
    while i < l {
        let c = int(s.byteAt(i));
        n += 1;
        if c < 128 {
            i += 1;
            continue;
        }
        i += utf8Width(s, i);
    }
    n
}

// utf8Width is the length of the valid UTF-8 sequence at s[i], or 1.
fn utf8Width(view str s, int i) : int {
    let l = s.len();
    let c = int(s.byteAt(i));
    var need = 0;
    var lo = 128;
    var hi = 191;
    if c >= 194 && c <= 223 {
        need = 1;
    } else if c >= 224 && c <= 239 {
        need = 2;
        if c == 224 { lo = 160; }
        if c == 237 { hi = 159; }
    } else if c >= 240 && c <= 244 {
        need = 3;
        if c == 240 { lo = 144; }
        if c == 244 { hi = 143; }
    } else {
        return 1;
    }
    if i + need >= l { return 1; }
    let c1 = int(s.byteAt(i + 1));
    if c1 < lo || c1 > hi { return 1; }
    var k = 2;
    while k <= need {
        let ck = int(s.byteAt(i + k));
        if ck < 128 || ck > 191 { return 1; }
        k += 1;
    }
    need + 1
}

// pad writes s padded to the width (Go's fmt.pad).
fn pad(ref StrBuf b, view Flags f, view str s) {
    if !f.widPresent || f.wid == 0 {
        ref b.write(s);
        return;
    }
    let width = f.wid - runeCount(s);
    if !f.minus {
        writePadding(ref b, f, width);
        ref b.write(s);
    } else {
        ref b.write(s);
        writePadding(ref b, f, width);
    }
}

// ---------------------------------------------------------------- integers

// fmtInteger is Go's fmt.fmtInteger for bases 10, 8 and 16.
fn fmtInteger(ref StrBuf b, view Flags f0, int x, int base, bool isSigned, bool upper) {
    var f = f0;
    let negative = isSigned && x < 0;
    var u = core.bitcast<u64>(x);
    if negative { u = core.bitcast<u64>(0 - x); }
    var prec = 0;
    if f.precPresent {
        prec = f.prec;
        if prec == 0 && u == u64(0) {
            f.zero = false;
            writePadding(ref b, f, f.wid);
            return;
        }
    } else if f.zero && !f.minus && f.widPresent {
        prec = f.wid;
        if negative || f.plus || f.space { prec -= 1; }
    }
    // digits, right to left
    var ds = List<u8>();
    let ub = u64(base);
    while u >= ub {
        let d = int(u % ub);
        ref ds.push(digitChar(d, upper));
        u = u / ub;
    }
    ref ds.push(digitChar(int(u), upper));
    while ds.len() < prec { ref ds.push(48); }
    if f.sharp {
        if base == 8 {
            if ds[ds.len() - 1] != u8(48) { ref ds.push(48); }
        } else if base == 16 {
            ref ds.push(if upper { u8(88) } else { u8(120) });
            ref ds.push(48);
        }
    }
    if negative {
        ref ds.push(45);
    } else if f.plus {
        ref ds.push(43);
    } else if f.space {
        ref ds.push(32);
    }
    var t = StrBuf.new();
    var i = ds.len() - 1;
    while i >= 0 {
        ref t.writeByte(ds[i]);
        i -= 1;
    }
    f.zero = false;
    pad(ref b, f, t.str());
}

fn digitChar(int d, bool upper) : u8 {
    if d < 10 { return u8(48 + d); }
    if upper { return u8(55 + d); }
    u8(87 + d)
}

// fmtC is Go's fmt.fmtC: the rune c in UTF-8, padded.
fn fmtC(ref StrBuf b, view Flags f, int c) {
    var t = StrBuf.new();
    var r = c;
    if c < 0 || c > 1114111 || (c >= 55296 && c <= 57343) { r = 65533; }
    ref t.writeChar(char(u32(r)));
    pad(ref b, f, t.str());
}

// ---------------------------------------------------------------- strconv.FormatFloat

// Digits is strconv's decimalSlice: digit values, count and point.
struct Digits {
    List<int> d;
    int dp;
}

fn digitAt(view Digits d, int i) : u8 { u8(48 + d.d[i]) }

// formatFloat is strconv.FormatFloat(f, fmt, prec, 64) of the f64 with
// bits x, for fmt 'e', 'E', 'f', 'g', 'G'.
fn formatFloat(int x, u8 fmtc, int prec0) : str {
    var prec = prec0;
    let neg = x < 0;
    var exp = (x >> 52) & 2047;
    var mant = x & 4503599627370495;
    if exp == 2047 {
        if mant != 0 { return "NaN"; }
        return if neg { "-Inf" } else { "+Inf" };
    }
    if exp == 0 { exp += 1; } else { mant = mant | 4503599627370496; }
    exp += -1023;
    var d = util.newDecimal();
    ref d.assign(mant);
    ref d.shift(exp - 52);
    let shortest = prec < 0;
    if shortest {
        util.roundShortest(ref d, mant, exp, 52, -1023);
        let nd = d.d.len();
        if fmtc == u8(101) || fmtc == u8(69) {
            prec = nd - 1;
        } else if fmtc == u8(102) {
            prec = if nd - d.dp > 0 { nd - d.dp } else { 0 };
        } else {
            prec = nd;
        }
    } else if fmtc == u8(101) || fmtc == u8(69) {
        ref d.round(prec + 1);
    } else if fmtc == u8(102) {
        ref d.round(d.dp + prec);
    } else {
        if prec == 0 { prec = 1; }
        ref d.round(prec);
    }
    let digs = Digits { d: d.d.clone(), dp: d.dp };
    var b = StrBuf.new();
    formatDigits(ref b, shortest, neg, digs, prec, fmtc);
    b.str()
}

fn formatDigits(ref StrBuf b, bool shortest, bool neg, view Digits digs, int prec0, u8 fmtc) {
    var prec = prec0;
    if fmtc == u8(101) || fmtc == u8(69) {
        fmtE(ref b, neg, digs, prec, fmtc);
        return;
    }
    if fmtc == u8(102) {
        fmtF(ref b, neg, digs, prec);
        return;
    }
    let nd = digs.d.len();
    var eprec = prec;
    if eprec > nd && nd >= digs.dp { eprec = nd; }
    if shortest { eprec = 6; }
    let exp = digs.dp - 1;
    if exp < -4 || exp >= eprec {
        if prec > nd { prec = nd; }
        fmtE(ref b, neg, digs, prec - 1, u8(int(fmtc) + 101 - 103));
        return;
    }
    if prec > digs.dp { prec = nd; }
    fmtF(ref b, neg, digs, if prec - digs.dp > 0 { prec - digs.dp } else { 0 });
}

fn fmtE(ref StrBuf b, bool neg, view Digits d, int prec, u8 fmtc) {
    if neg { ref b.writeByte(45); }
    let nd = d.d.len();
    var ch = u8(48);
    if nd != 0 { ch = digitAt(d, 0); }
    ref b.writeByte(ch);
    if prec > 0 {
        ref b.writeByte(46);
        var i = 1;
        let m = if nd < prec + 1 { nd } else { prec + 1 };
        while i < m {
            ref b.writeByte(digitAt(d, i));
            i += 1;
        }
        while i <= prec {
            ref b.writeByte(48);
            i += 1;
        }
    }
    ref b.writeByte(fmtc);
    var exp = d.dp - 1;
    if nd == 0 { exp = 0; }
    if exp < 0 {
        ref b.writeByte(45);
        exp = -exp;
    } else {
        ref b.writeByte(43);
    }
    if exp < 10 {
        ref b.writeByte(48);
        ref b.writeByte(u8(48 + exp));
    } else if exp < 100 {
        ref b.writeByte(u8(48 + exp / 10));
        ref b.writeByte(u8(48 + exp % 10));
    } else {
        ref b.writeByte(u8(48 + exp / 100));
        ref b.writeByte(u8(48 + (exp / 10) % 10));
        ref b.writeByte(u8(48 + exp % 10));
    }
}

fn fmtF(ref StrBuf b, bool neg, view Digits d, int prec) {
    if neg { ref b.writeByte(45); }
    let nd = d.d.len();
    if d.dp > 0 {
        var m = if nd < d.dp { nd } else { d.dp };
        var i = 0;
        while i < m {
            ref b.writeByte(digitAt(d, i));
            i += 1;
        }
        while m < d.dp {
            ref b.writeByte(48);
            m += 1;
        }
    } else {
        ref b.writeByte(48);
    }
    if prec > 0 {
        ref b.writeByte(46);
        var i = 1;
        while i <= prec {
            var ch = u8(48);
            let j = d.dp + i - 1;
            if j >= 0 && j < nd { ch = digitAt(d, j); }
            ref b.writeByte(ch);
            i += 1;
        }
    }
}

// ---------------------------------------------------------------- fmt floats

// fmtFloat is Go's fmt.fmtFloat for a float64 with bits x and an explicit
// precision (verb 'e', 'E', 'f', 'g', 'G').
fn fmtFloat(ref StrBuf b, view Flags f0, int x, u8 verb, int prec) {
    var f = f0;
    // num[0] is the sign ('+' when positive)
    var s = formatFloat(x, verb, prec);
    var num = StrBuf.new();
    if s.byteAt(0) == u8(45) || s.byteAt(0) == u8(43) {
        ref num.write(s);
    } else {
        ref num.writeByte(43);
        ref num.write(s);
    }
    var n = num.str();
    if f.space && n.byteAt(0) == u8(43) && !f.plus {
        let rest = n.sub(1, n.len());
        n = " {rest}";
    }
    let c1 = n.byteAt(1);
    if c1 == u8(73) || c1 == u8(78) {
        f.zero = false;
        if c1 == u8(78) && !f.space && !f.plus { n = n.sub(1, n.len()); }
        pad(ref b, f, n);
        return;
    }
    if f.sharp {
        var digits = 0;
        if verb == u8(103) || verb == u8(71) {
            digits = prec;
            if digits == -1 { digits = 6; }
        }
        var tail = "";
        var hasPoint = false;
        var sawNonzero = false;
        var i = 1;
        while i < n.len() {
            let c = n.byteAt(i);
            if c == u8(46) {
                hasPoint = true;
            } else if c == u8(101) || c == u8(69) {
                tail = n.sub(i, n.len());
                n = n.sub(0, i);
            } else {
                if c != u8(48) { sawNonzero = true; }
                if sawNonzero { digits -= 1; }
            }
            i += 1;
        }
        var t = StrBuf.new();
        ref t.write(n);
        if !hasPoint {
            if n.len() == 2 && n.byteAt(1) == u8(48) { digits -= 1; }
            ref t.writeByte(46);
        }
        while digits > 0 {
            ref t.writeByte(48);
            digits -= 1;
        }
        ref t.write(tail);
        n = t.str();
    }
    if f.plus || n.byteAt(0) != u8(43) {
        if f.zero && !f.minus && f.widPresent && f.wid > n.len() {
            ref b.writeByte(n.byteAt(0));
            writePadding(ref b, f, f.wid - n.len());
            ref b.write(n.sub(1, n.len()));
            return;
        }
        pad(ref b, f, n);
        return;
    }
    pad(ref b, f, n.sub(1, n.len()));
}

// ---------------------------------------------------------------- strconv.ParseFloat

// Parsed is strconv.ParseFloat(s, 64)'s result: ok is a nil error, bits
// the value (also for a range error, which gives +-Inf).
struct Parsed {
    bool ok;
    int bits;
}

fn lowerByte(int c) : int { c | 32 }

// prefixFold is the length of the common prefix of s[i:] and the lower
// case word w, ignoring case.
fn prefixFold(view str s, int i, view str w) : int {
    var n = 0;
    while n < w.len() && i + n < s.len() {
        if lowerByte(int(s.byteAt(i + n))) != int(w.byteAt(n)) { break; }
        n += 1;
    }
    n
}

// parseFloat is strconv.ParseFloat(s, 64) for decimal syntax, infinities
// and NaN. Hexadecimal floats are not modelled.
fn parseFloat(view str s) : Parsed {
    let n = s.len();
    if n == 0 { return Parsed { ok: false, bits: 0 }; }
    // special values
    var i = 0;
    var neg = false;
    if s.byteAt(0) == u8(43) || s.byteAt(0) == u8(45) {
        neg = s.byteAt(0) == u8(45);
        i = 1;
    }
    if i < n {
        let c = lowerByte(int(s.byteAt(i)));
        if c == 105 {
            var k = prefixFold(s, i, "infinity");
            if k > 3 && k < 8 { k = 3; }
            if (k == 3 || k == 8) && i + k == n {
                return Parsed { ok: true, bits: if neg { -4503599627370496 } else { 9218868437227405312 } };
            }
            return Parsed { ok: false, bits: 0 };
        }
        if c == 110 {
            if prefixFold(s, i, "nan") == 3 && i + 3 == n { return Parsed { ok: true, bits: 9221120237041090561 }; }
            return Parsed { ok: false, bits: 0 };
        }
    }
    // readFloat: digits, '.', exponent; underscores between digits
    var sawdot = false;
    var sawdigits = false;
    var underscores = false;
    var j = i;
    var clean = StrBuf.new();
    if neg { ref clean.writeByte(45); }
    while j < n {
        let c = s.byteAt(j);
        if c == u8(95) {
            underscores = true;
            j += 1;
            continue;
        }
        if c == u8(46) {
            if sawdot { break; }
            sawdot = true;
            ref clean.writeByte(c);
            j += 1;
            continue;
        }
        if c >= u8(48) && c <= u8(57) {
            sawdigits = true;
            ref clean.writeByte(c);
            j += 1;
            continue;
        }
        break;
    }
    if !sawdigits { return Parsed { ok: false, bits: 0 }; }
    if j < n && lowerByte(int(s.byteAt(j))) == 101 {
        ref clean.writeByte(101);
        j += 1;
        if j >= n { return Parsed { ok: false, bits: 0 }; }
        if s.byteAt(j) == u8(43) {
            j += 1;
        } else if s.byteAt(j) == u8(45) {
            ref clean.writeByte(45);
            j += 1;
        }
        if j >= n || s.byteAt(j) < u8(48) || s.byteAt(j) > u8(57) { return Parsed { ok: false, bits: 0 }; }
        while j < n && ((s.byteAt(j) >= u8(48) && s.byteAt(j) <= u8(57)) || s.byteAt(j) == u8(95)) {
            if s.byteAt(j) == u8(95) {
                underscores = true;
            } else {
                ref clean.writeByte(s.byteAt(j));
            }
            j += 1;
        }
    }
    if j != n { return Parsed { ok: false, bits: 0 }; }
    if underscores && !underscoreOK(s) { return Parsed { ok: false, bits: 0 }; }
    let bits = util.parseFloat(clean.str(), false);
    if (bits & 9223372036854775807) == 9218868437227405312 { return Parsed { ok: false, bits: bits }; }
    Parsed { ok: true, bits: bits }
}

// underscoreOK is strconv.underscoreOK.
fn underscoreOK(view str s0) : bool {
    var s = s0.sub(0, s0.len());
    var saw = 94;
    var i = 0;
    if s.len() >= 1 && (s.byteAt(0) == u8(45) || s.byteAt(0) == u8(43)) { s = s.sub(1, s.len()); }
    var hex = false;
    if s.len() >= 2 && s.byteAt(0) == u8(48) {
        let c = lowerByte(int(s.byteAt(1)));
        if c == 98 || c == 111 || c == 120 {
            i = 2;
            saw = 48;
            hex = c == 120;
        }
    }
    while i < s.len() {
        let c = int(s.byteAt(i));
        if (c >= 48 && c <= 57) || (hex && lowerByte(c) >= 97 && lowerByte(c) <= 102) {
            saw = 48;
            i += 1;
            continue;
        }
        if c == 95 {
            if saw != 48 { return false; }
            saw = 95;
            i += 1;
            continue;
        }
        if saw == 95 { return false; }
        saw = 33;
        i += 1;
    }
    saw != 95
}

// isSpaceAt reports the length of a Unicode space at s[i] (0 if none),
// for the spaces strings.TrimSpace removes in ASCII and Latin-1.
fn isSpaceAt(view str s, int i) : int {
    let c = int(s.byteAt(i));
    if c == 32 || (c >= 9 && c <= 13) { return 1; }
    if c == 194 && i + 1 < s.len() {
        let d = int(s.byteAt(i + 1));
        if d == 133 || d == 160 { return 2; }
    }
    0
}

// trimSpace is strings.TrimSpace for ASCII and Latin-1 spaces.
fn trimSpace(view str s) : str {
    var a = 0;
    while a < s.len() {
        let k = isSpaceAt(s, a);
        if k == 0 { break; }
        a += k;
    }
    var e = s.len();
    while e > a {
        let c = int(s.byteAt(e - 1));
        if c == 32 || (c >= 9 && c <= 13) {
            e -= 1;
        } else if e - 2 >= a && int(s.byteAt(e - 2)) == 194 && (c == 133 || c == 160) {
            e -= 2;
        } else {
            break;
        }
    }
    s.sub(a, e)
}

// hexU is fmt's %#x of the unsigned value x.
fn hexU(int x) : str {
    var b = StrBuf.new();
    fmtInteger(ref b, Flags { sharp: true, zero: false, plus: false, minus: false, space: false, wid: 0, widPresent: false, prec: 0, precPresent: false }, x, 16, false, false);
    b.str()
}
