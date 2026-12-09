// Exact float formatting and parsing for UEFI, which has no C library:
// printf's %.*e, %.*f and %.*g and strtod, as glibc does them (the exact
// value rounded half to even), on big integers in base 10^9.

// ---------------------------------------------------------------- big integers

// A Big is little-endian limbs below EFI_BASE; no limbs is zero.
const EFI_BASE = 1000000000;

fn bigOf(int v) : List<int> {
    var List<int> b = [];
    var x = v;
    while x > 0 {
        ref b.push(x % EFI_BASE);
        x = x / EFI_BASE;
    }
    b
}

// bigMulSmall multiplies b by m (0 <= m < 2^31).
fn bigMulSmall(ref List<int> b, int m) {
    var carry = 0;
    var i = 0;
    while i < b.len() {
        let t = b[i] * m + carry;
        b[i] = t % EFI_BASE;
        carry = t / EFI_BASE;
        i += 1;
    }
    while carry > 0 {
        ref b.push(carry % EFI_BASE);
        carry = carry / EFI_BASE;
    }
}

fn bigMulPow2(ref List<int> b, int n) {
    var k = n;
    while k >= 30 {
        bigMulSmall(ref b, 1 << 30);
        k -= 30;
    }
    if k > 0 { bigMulSmall(ref b, 1 << k); }
}

fn bigMulPow5(ref List<int> b, int n) {
    var k = n;
    while k >= 13 {
        bigMulSmall(ref b, 1220703125);
        k -= 13;
    }
    var m = 1;
    for i in 0..k { m *= 5; }
    if m > 1 { bigMulSmall(ref b, m); }
}

fn bigMulPow10(ref List<int> b, int n) {
    if b.len() == 0 { return; }
    var k = n;
    var whole = k / 9;
    if whole > 0 {
        var List<int> z = [];
        for i in 0..whole { ref z.push(0); }
        for x in b { ref z.push(x); }
        b = z;
        k -= whole * 9;
    }
    var m = 1;
    for i in 0..k { m *= 10; }
    if m > 1 { bigMulSmall(ref b, m); }
}

fn bigCmp(view List<int> a, view List<int> b) : int {
    var na = a.len();
    var nb = b.len();
    while na > 0 && a[na - 1] == 0 { na -= 1; }
    while nb > 0 && b[nb - 1] == 0 { nb -= 1; }
    if na != nb { return na < nb ? -1 : 1; }
    var i = na - 1;
    while i >= 0 {
        if a[i] != b[i] { return a[i] < b[i] ? -1 : 1; }
        i -= 1;
    }
    0
}

// bigDigits is b's decimal digits ("0" for zero).
fn bigDigits(view List<int> b) : str {
    var n = b.len();
    while n > 0 && b[n - 1] == 0 { n -= 1; }
    if n == 0 { return "0"; }
    var sb = StrBuf.new();
    ref sb.write("{b[n - 1]}");
    var i = n - 2;
    while i >= 0 {
        ref sb.write("{b[i]:09}");
        i -= 1;
    }
    sb.str()
}

// bigFromDigits reads a string of decimal digits.
fn bigFromDigits(view str d) : List<int> {
    var List<int> b = [];
    var end = d.len();
    while end > 0 {
        let start = end >= 9 ? end - 9 : 0;
        var v = 0;
        var i = start;
        while i < end {
            v = v * 10 + (int(d.byteAt(i)) - 48);
            i += 1;
        }
        ref b.push(v);
        end = start;
    }
    b
}

// ---------------------------------------------------------------- formatting

// efiDecimal is |v|'s exact digits and the power of ten of the last one:
// |v| = digits * 10^exp. v is finite.
fn efiDecimal(f64 v, ref int exp) : str {
    let bits = core.bitcast<int>(v);
    let e = (bits >> 52) & 2047;
    let frac = bits & 4503599627370495;
    var m = frac;
    var k = -1074;
    if e != 0 {
        m = frac | 4503599627370496;
        k = e - 1075;
    }
    if m == 0 {
        exp = 0;
        return "0";
    }
    var b = bigOf(m);
    if k >= 0 {
        bigMulPow2(ref b, k);
        exp = 0;
    } else {
        // m / 2^-k = m * 5^-k / 10^-k
        bigMulPow5(ref b, -k);
        exp = k;
    }
    bigDigits(b)
}

// efiRound keeps the first keep digits of d, rounded half to even on the
// exact value, and returns them; e (the power of ten of d's first digit)
// goes up by one when the rounding carries into a new digit.
fn efiRound(view str d, int keep, ref int e) : str {
    let n = d.len();
    if keep >= n { return "{d}"; }
    if keep < 0 { return ""; }
    let at = int(d.byteAt(keep)) - 48;
    var up = false;
    if at > 5 {
        up = true;
    } else if at == 5 {
        var rest = false;
        var i = keep + 1;
        while i < n && !rest {
            if d.byteAt(i) != u8(48) { rest = true; }
            i += 1;
        }
        // a tie rounds to the even digit (the one before; none counts as 0)
        up = rest || (keep > 0 && (int(d.byteAt(keep - 1)) - 48) % 2 == 1);
    }
    var List<u8> out = [];
    for i in 0..keep { ref out.push(d.byteAt(i)); }
    if !up { return efiStrOf(out); }
    var i = keep - 1;
    while i >= 0 {
        if out[i] == u8(57) {
            out[i] = u8(48);
            i -= 1;
        } else {
            out[i] = u8(int(out[i]) + 1);
            return efiStrOf(out);
        }
    }
    // all nines, or nothing kept: a 1 in front
    e += 1;
    var List<u8> one = [u8(49)];
    for x in out { ref one.push(x); }
    efiStrOf(one)
}

fn efiStrOf(view List<u8> b) : str {
    var sb = StrBuf.new();
    for x in b { ref sb.writeChar(char(int(x))); }
    sb.str()
}

// digitAt is the digit of r (first digit at 10^e) at 10^p, '0' outside.
fn digitAt(view str r, int e, int p) : u8 {
    let i = e - p;
    if i < 0 || i >= r.len() { return u8(48); }
    r.byteAt(i)
}

fn efiFmtF(view str d, int e0, int prec) : str {
    var e = e0;
    let r = efiRound(d, e + 1 + prec, ref e);
    var sb = StrBuf.new();
    if e >= 0 {
        var p = e;
        while p >= 0 {
            ref sb.writeChar(char(int(digitAt(r, e, p))));
            p -= 1;
        }
    } else {
        ref sb.write("0");
    }
    if prec > 0 {
        ref sb.write(".");
        for j in 1..=prec { ref sb.writeChar(char(int(digitAt(r, e, -j)))); }
    }
    sb.str()
}

fn efiFmtE(view str d, int e0, int prec) : str {
    var e = e0;
    var r = efiRound(d, prec + 1, ref e);
    if d == "0" { e = 0; }
    var sb = StrBuf.new();
    ref sb.writeChar(char(int(digitAt(r, 0, 0))));
    if prec > 0 {
        ref sb.write(".");
        for j in 1..=prec { ref sb.writeChar(char(int(digitAt(r, 0, -j)))); }
    }
    let ae = e < 0 ? -e : e;
    ref sb.write(e < 0 ? "e-" : "e+");
    if ae < 10 { ref sb.write("0"); }
    ref sb.write("{ae}");
    sb.str()
}

// efiTrimZeros drops a fraction's trailing zeros, and the point if none
// are left (%g without #); an exponent stays.
fn efiTrimZeros(view str s) : str {
    var mant = s;
    var tail = "";
    let ep = s.find("e");
    if ep != null {
        mant = s.sub(0, ep);
        tail = s.sub(ep, s.len());
    }
    if mant.find(".") == null { return "{s}"; }
    var n = mant.len();
    while n > 0 && mant.byteAt(n - 1) == u8(48) { n -= 1; }
    if n > 0 && mant.byteAt(n - 1) == u8(46) { n -= 1; }
    "{mant.sub(0, n)}{tail}"
}

// efiFormatFloat is printf's %.<prec><conv> of v (conv 'f', 'e' or 'g').
fn efiFormatFloat(f64 v, int prec0, int conv) : str {
    let bits = core.bitcast<int>(v);
    let neg = bits < 0;
    let sign = neg ? "-" : "";
    let prec = prec0 < 0 ? 6 : prec0;
    if ((bits >> 52) & 2047) == 2047 {
        if (bits & 4503599627370495) != 0 { return "{sign}nan"; }
        return "{sign}inf";
    }
    var dexp = 0;
    let d = efiDecimal(v, ref dexp);
    // the power of ten of d's first digit
    let e = d == "0" ? 0 : d.len() - 1 + dexp;
    if conv == 102 { return "{sign}{efiFmtF(d, e, prec)}"; }
    if conv == 101 { return "{sign}{efiFmtE(d, e, prec)}"; }
    // %g: P significant digits, %e's exponent after rounding to them
    let pp = prec == 0 ? 1 : prec;
    var x = e;
    let rounded = efiRound(d, pp, ref x);
    if rounded == "" { x = e; }
    if d == "0" { x = 0; }
    if x < pp && x >= -4 { return "{sign}{efiTrimZeros(efiFmtF(d, e, pp - 1 - x))}"; }
    "{sign}{efiTrimZeros(efiFmtE(d, e, pp - 1))}"
}

// ---------------------------------------------------------------- parsing

const EFI_MAX_DIGITS = 800;

fn efiLower(int c) : int { c >= 65 && c <= 90 ? c + 32 : c }

// efiMatch reports whether s at i starts with word (lowercase ASCII),
// ignoring case.
fn efiMatch(*u8 s, int i, view str word) : bool unsafe {
    var k = 0;
    while k < word.len() {
        if efiLower(int(s[i + k])) != int(word.byteAt(k)) { return false; }
        k += 1;
    }
    true
}

// efiParseFloat is strtod's value of the text at s, correctly rounded;
// used is how many bytes it read (0 when there is no number).
fn efiParseFloat(*u8 s, ref int used) : f64 unsafe {
    var i = 0;
    while s[i] == u8(32) || (s[i] >= u8(9) && s[i] <= u8(13)) { i += 1; }
    var neg = false;
    if s[i] == u8(45) || s[i] == u8(43) {
        neg = s[i] == u8(45);
        i += 1;
    }
    let signBits = neg ? -9223372036854775807 - 1 : 0;
    if efiMatch(s, i, "inf") {
        used = i + (efiMatch(s, i, "infinity") ? 8 : 3);
        return core.bitcast<f64>(signBits | 9218868437227405312);
    }
    if efiMatch(s, i, "nan") {
        used = i + 3;
        return core.bitcast<f64>(signBits | 9221120237041090560);
    }
    var sb = StrBuf.new();
    var nd = 0;
    var dexp = 0;
    var sticky = false;
    var any = false;
    var seenPoint = false;
    loop {
        let c = int(s[i]);
        if c == 46 && !seenPoint {
            seenPoint = true;
            i += 1;
            continue;
        }
        if c < 48 || c > 57 { break; }
        any = true;
        if nd == 0 && c == 48 {
            if seenPoint { dexp -= 1; }
        } else if nd < EFI_MAX_DIGITS {
            ref sb.writeChar(char(c));
            nd += 1;
            if seenPoint { dexp -= 1; }
        } else {
            if c != 48 { sticky = true; }
            if !seenPoint { dexp += 1; }
        }
        i += 1;
    }
    if !any {
        used = 0;
        return 0.0;
    }
    if s[i] == u8(101) || s[i] == u8(69) {
        var j = i + 1;
        var eneg = false;
        if s[j] == u8(45) || s[j] == u8(43) {
            eneg = s[j] == u8(45);
            j += 1;
        }
        if s[j] >= u8(48) && s[j] <= u8(57) {
            var ev = 0;
            while s[j] >= u8(48) && s[j] <= u8(57) {
                if ev < 100000 { ev = ev * 10 + int(s[j]) - 48; }
                j += 1;
            }
            dexp += eneg ? -ev : ev;
            i = j;
        }
    }
    used = i;
    var digits = sb.str();
    if nd == 0 { return core.bitcast<f64>(signBits); }
    // dropped digits that weren't all zero: one more digit, beyond every
    // midpoint's, stands for them
    if sticky {
        digits = "{digits}1";
        dexp -= 1;
    }
    let top = digits.len() + dexp;
    if top > 310 {
        errnoPtr()[0] = i32(34);
        return core.bitcast<f64>(signBits | 9218868437227405312);
    }
    if top < -326 {
        errnoPtr()[0] = i32(34);
        return core.bitcast<f64>(signBits);
    }
    var b = efiEstimate(digits, dexp);
    let x = bigFromDigits(digits);
    // walk to the nearest double: past the midpoint above, up; below the
    // one beneath, down (ties to even)
    var steps = 0;
    while steps < 4000 {
        steps += 1;
        if b < 9218868437227405312 {
            let c = efiCmpMid(x, dexp, b);
            if c > 0 || (c == 0 && (b & 1) == 1) {
                b += 1;
                continue;
            }
        }
        if b > 0 {
            let c = efiCmpMid(x, dexp, b - 1);
            if c < 0 || (c == 0 && (b & 1) == 1) {
                b -= 1;
                continue;
            }
        }
        break;
    }
    if b >= 9218868437227405312 { errnoPtr()[0] = i32(34); }
    core.bitcast<f64>(signBits | b)
}

// efiEstimate is a double near digits * 10^dexp, as bits: within a few
// steps of the answer, which efiParseFloat walks to.
fn efiEstimate(view str digits, int dexp) : int {
    var lead = 0;
    var n = 0;
    while n < digits.len() && n < 18 {
        lead = lead * 10 + int(digits.byteAt(n)) - 48;
        n += 1;
    }
    var f64 v = f64(lead);
    var p = dexp + digits.len() - n;
    while p >= 22 {
        v = v * 1e22;
        p -= 22;
    }
    while p <= -22 {
        v = v / 1e22;
        p += 22;
    }
    var f64 t = 1.0;
    var q = p < 0 ? -p : p;
    while q > 0 {
        t = t * 10.0;
        q -= 1;
    }
    v = p < 0 ? v / t : v * t;
    let bits = core.bitcast<int>(v);
    if bits >= 9218868437227405312 { return 9218868437227405311; }
    bits
}

// efiCmpMid compares x * 10^dexp with the midpoint between the double of
// bits b and the next one up: (2m + 1) * 2^(k - 1).
fn efiCmpMid(view List<int> x, int dexp, int b) : int {
    let e = (b >> 52) & 2047;
    let frac = b & 4503599627370495;
    var m = frac;
    var k = -1074;
    if e != 0 {
        m = frac | 4503599627370496;
        k = e - 1075;
    }
    var mb = bigOf(2 * m + 1);
    let kk = k - 1;
    var xb = x.clone();
    if dexp > 0 { bigMulPow10(ref xb, dexp); }
    if dexp < 0 { bigMulPow10(ref mb, -dexp); }
    if kk > 0 { bigMulPow2(ref mb, kk); }
    if kk < 0 { bigMulPow2(ref xb, -kk); }
    bigCmp(xb, mb)
}
