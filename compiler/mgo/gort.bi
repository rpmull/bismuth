// mgo.gort: Go runtime helpers that transpiled code may need. mgo.runtime
// embeds this file (core.includeStr) and copies only the sections a program
// uses (`// @helper name [deps...]` to the next marker) into the output.
// It is checked on its own: bic check compiler/mgo/gort.bi.

// @helper goFmtFloat goFmtShortest
// goFmtFloat formats an f64 as Go's %v (strconv 'g', shortest) does.
fn goFmtFloat(f64 x) : str {
    if x.isNan() { return "NaN"; }
    if x > 1.7976931348623157e308 { return "+Inf"; }
    if x < -1.7976931348623157e308 { return "-Inf"; }
    goFmtShortest("{x}")
}

// @helper goFmtFloat32 goFmtShortest
fn goFmtFloat32(f32 x) : str {
    if x.isNan() { return "NaN"; }
    goFmtShortest("{x}")
}

// @helper goFmtShortest
// goFmtShortest re-renders Bismuth's shortest float text the way Go does:
// exponent form below 1e-4 and from 1e+06, with at least two exponent digits.
fn goFmtShortest(view str s0) : str {
    var s = s0;
    var neg = false;
    if s.startsWith("-") {
        neg = true;
        s = s.sub(1, s.len());
    }
    if s == "inf" { return neg ? "-Inf" : "+Inf"; }
    var mant = s;
    var e10 = 0;
    let ei = s.find("e");
    if ei != null {
        mant = s.sub(0, ei);
        e10 = s.sub(ei + 1, s.len()).replace("+", "").parseInt().or(0);
    }
    var digits = StrBuf.new();
    var dp = -1;
    for i in 0..mant.len() {
        let c = mant.byteAt(i);
        if c == 46 {
            dp = digits.len();
        } else {
            ref digits.writeByte(c);
        }
    }
    var d = digits.str();
    if dp < 0 { dp = d.len(); }
    dp += e10;
    var lead = 0;
    while lead < d.len() && d.byteAt(lead) == 48 { lead += 1; }
    if lead == d.len() { return neg ? "-0" : "0"; }
    d = d.sub(lead, d.len());
    dp -= lead;
    var end = d.len();
    while end > 1 && d.byteAt(end - 1) == 48 { end -= 1; }
    d = d.sub(0, end);
    let sign = neg ? "-" : "";
    let exp = dp - 1;
    if exp < -4 || exp >= 21 || (exp >= 6) {
        let frac = d.len() > 1 ? ".{d.sub(1, d.len())}" : "";
        let es = exp < 0 ? "-" : "+";
        let ea = exp < 0 ? -exp : exp;
        let ed = ea < 10 ? "0{ea}" : "{ea}";
        return "{sign}{d.sub(0, 1)}{frac}e{es}{ed}";
    }
    if dp <= 0 { return "{sign}0.{"0".repeat(-dp)}{d}"; }
    if dp >= d.len() { return "{sign}{d}{"0".repeat(dp - d.len())}"; }
    "{sign}{d.sub(0, dp)}.{d.sub(dp, d.len())}"
}

// @helper goAtoi
// goAtoi is strconv.Atoi, with Go's error text.
fn goAtoi(view str s) : int ! str {
    var i = 0;
    if s.startsWith("-") || s.startsWith("+") { i = 1; }
    if i >= s.len() { return "strconv.Atoi: parsing {s:?}: invalid syntax"; }
    while i < s.len() {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return "strconv.Atoi: parsing {s:?}: invalid syntax"; }
        i += 1;
    }
    match s.replace("+", "").parseInt() {
        Ok(n) => n,
        Err(e) => "strconv.Atoi: parsing {s:?}: value out of range",
    }
}

// @helper goParseFloat
fn goParseFloat(view str s) : f64 ! str {
    match s.parseFloat() {
        Ok(f) => f,
        Err(e) => "strconv.ParseFloat: parsing {s:?}: invalid syntax",
    }
}

// @helper goParseBool
fn goParseBool(view str s) : bool ! str {
    match s {
        "1" | "t" | "T" | "true" | "TRUE" | "True" => true,
        "0" | "f" | "F" | "false" | "FALSE" | "False" => false,
        _ => "strconv.ParseBool: parsing {s:?}: invalid syntax",
    }
}

// @helper goFormatInt
fn goFormatInt(int n, int base) : str {
    match base {
        16 => "{n:x}",
        8 => "{n:o}",
        2 => "{n:b}",
        _ => "{n}",
    }
}

// @helper goFields
// goFields is strings.Fields: the words between runs of white space.
fn goFields(view str s) : List<str> {
    var out = List<str>();
    var start = -1;
    for i in 0..s.len() {
        let c = s.byteAt(i);
        let space = c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12;
        if space {
            if start >= 0 {
                ref out.push(s.sub(start, i));
                start = -1;
            }
        } else if start < 0 {
            start = i;
        }
    }
    if start >= 0 { ref out.push(s.sub(start, s.len())); }
    out
}

// @helper goTrimLeft
fn goTrimLeft(view str s, view str cut) : str {
    var i = 0;
    while i < s.len() && cut.contains(s.sub(i, i + 1)) { i += 1; }
    s.sub(i, s.len())
}

// @helper goTrimRight
fn goTrimRight(view str s, view str cut) : str {
    var j = s.len();
    while j > 0 && cut.contains(s.sub(j - 1, j)) { j -= 1; }
    s.sub(0, j)
}

// @helper goTrim goTrimLeft goTrimRight
fn goTrim(view str s, view str cut) : str { goTrimRight(goTrimLeft(s, cut), cut) }

// @helper goTrimPrefix
fn goTrimPrefix(view str s, view str p) : str { s.startsWith(p) ? s.sub(p.len(), s.len()) : s }

// @helper goTrimSuffix
fn goTrimSuffix(view str s, view str p) : str { s.endsWith(p) ? s.sub(0, s.len() - p.len()) : s }

// @helper goCount
fn goCount(view str s, view str sub) : int {
    if sub == "" { return s.charCount() + 1; }
    var n = 0;
    var i = 0;
    loop {
        let j = s.find(sub, i);
        if j == null { break; }
        n += 1;
        i = j + sub.len();
    }
    n
}

// @helper goTitle
fn goTitle(view str s) : str {
    var b = StrBuf.new();
    var up = true;
    for c in s.chars() {
        if up && c.isLetter() {
            ref b.writeChar(c.toUpper());
        } else {
            ref b.writeChar(c);
        }
        up = c.isWhitespace();
    }
    b.str()
}

// @helper goMake
// goMake is make([]T, n): n copies of the zero value.
fn goMake<T>(int n, T zero) : List<T> {
    var xs = List<T>.withCapacity(n);
    for i in 0..n { ref xs.push(zero); }
    xs
}

// @helper goAppend
// goAppend is append(xs, x) whose result goes somewhere other than xs.
fn goAppend<T>(List<T> xs, T x) : List<T> {
    ref xs.push(x);
    xs
}

// @helper goConcat
fn goConcat<T>(List<T> xs, view List<T> ys) : List<T> {
    for y in ys { ref xs.push(y); }
    xs
}

// @helper goCopy
// goCopy is copy(dst, src): the elements both have room for.
fn goCopy<T>(ref List<T> dst, view List<T> src) : int {
    let n = min(dst.len(), src.len());
    for i in 0..n { dst[i] = src[i]; }
    n
}

// @helper goMap
// goMap builds a map from a Go map literal's pairs.
fn goMap<K, V>(List<(K, V)> pairs) : Map<K, V> {
    var m = Map<K, V>();
    for p in pairs { ref m.set(p.0, p.1); }
    m
}

// @helper goFmtMap
// goFmtMap formats a map as Go's %v does: map[k:v ...], keys sorted.
fn goFmtMap<K: Ord, V>(view Map<K, V> m, fn(K) : str fk, fn(V) : str fv) : str {
    var keys = m.keys();
    ref keys.sort();
    var b = StrBuf.new();
    ref b.write("map[");
    for i, k in keys {
        if i > 0 { ref b.write(" "); }
        ref b.write(fk(k));
        ref b.write(":");
        ref b.write(fv(m.get(k)!));
    }
    ref b.write("]");
    b.str()
}

// @helper goRunes
// goRunes is []rune(s).
fn goRunes(view str s) : List<char> {
    var out = List<char>();
    for c in s.chars() { ref out.push(c); }
    out
}

// @helper goRunesStr
// goRunesStr is string(runes).
fn goRunesStr(view List<char> rs) : str {
    var b = StrBuf.new();
    for c in rs { ref b.writeChar(c); }
    b.str()
}

// @helper goBytesStr
// goBytesStr is string(bytes).
fn goBytesStr(view List<u8> bs) : str {
    var b = StrBuf.new();
    for c in bs { ref b.writeByte(c); }
    b.str()
}

// @helper goHex
// goHex is %x of a string or byte slice.
fn goHex(view str s) : str {
    var b = StrBuf.new();
    for c in s.bytes() { ref b.write("{c:02x}"); }
    b.str()
}

// @helper goErrIs
// goErrIs is errors.Is for errors kept as text: the same text, or wrapping it.
fn goErrIs(str? err, view str target) : bool {
    if err == null { return false; }
    err == target || err.endsWith(": {target}")
}

// @helper goContainsRune
fn goContainsRune(view str s, char r) : bool { s.contains("{r}") }

// @helper goIndexByte
fn goIndexOf(view str s, view str sub) : int { s.find(sub) ?? -1 }

// @helper goSplitN
fn goSplitN(view str s, view str sep, int n) : List<str> {
    if n < 0 { return s.split(sep); }
    var out = List<str>();
    if n == 0 { return out; }
    var rest = s;
    while out.len() < n - 1 {
        let j = rest.find(sep);
        if j == null { break; }
        ref out.push(rest.sub(0, j));
        rest = rest.sub(j + sep.len(), rest.len());
    }
    ref out.push(rest);
    out
}

// @helper goReplaceN
fn goReplaceN(view str s, view str old, view str rep, int n) : str {
    if n < 0 { return s.replace(old, rep); }
    var b = StrBuf.new();
    var rest = s;
    var k = 0;
    while k < n {
        let j = rest.find(old);
        if j == null { break; }
        ref b.write(rest.sub(0, j));
        ref b.write(rep);
        rest = rest.sub(j + old.len(), rest.len());
        k += 1;
    }
    ref b.write(rest);
    b.str()
}

// @helper goReverse
fn goReverse<T>(ref List<T> xs) { ref xs.reverse(); }

// @helper goInf
fn goInf(int sign) : f64 { sign >= 0 ? 1.0e308 * 10.0 : -1.0e308 * 10.0 }

// @helper goMod
fn goMod(f64 a, f64 b) : f64 { a - (a / b).trunc() * b }

// @helper goSin
fn goSin(f64 x) : f64 { core.csin(x) }

// @helper goCos
fn goCos(f64 x) : f64 { core.ccos(x) }

// @helper goTan
fn goTan(f64 x) : f64 { core.ctan(x) }

// @helper goAtan2
fn goAtan2(f64 y, f64 x) : f64 { core.catan2(y, x) }

// @helper goAtan
fn goAtan(f64 x) : f64 { core.catan(x) }

// @helper goAsin
fn goAsin(f64 x) : f64 { core.casin(x) }

// @helper goAcos
fn goAcos(f64 x) : f64 { core.cacos(x) }

// @helper goPad
// goPad is %*v: s padded with spaces to width w (on the right when left).
fn goPad(view str s, int w, bool left) : str {
    let n = s.charCount();
    if n >= w { return s; }
    left ? "{s}{" ".repeat(w - n)}" : "{" ".repeat(w - n)}{s}"
}

// @helper goList
// goList gives a slice literal its List type where nothing else does.
fn goList<T>(List<T> xs) : List<T> { xs }

// @helper goEnd
