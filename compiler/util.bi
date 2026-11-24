// util: small data structures shared by the self-hosted compiler.

import std.os;

// StrMap maps strings to ints with open addressing. Lookups of a missing
// key return -1, so every stored value must be >= 0.
struct StrMap {
    List<str> keys;
    List<int> vals;
    List<bool> used;
    // hashStr of each used slot's key, compared before the key itself
    List<int> hs;
    int count;
    int mask;
}

impl StrMap {
    // new makes an empty map, which allocates nothing until its first put
    // (the checker makes two per scope, most of which stay empty).
    fn new() : StrMap {
        StrMap { keys: List<str>(), vals: List<int>(), used: List<bool>(), hs: List<int>(), count: 0, mask: -1 }
    }

    // withSize makes a map that holds n keys without growing.
    fn withSize(int n) : StrMap {
        var size = 16;
        while size < n * 2 + 3 { size *= 2; }
        StrMap { keys: strs(size), vals: ints(size, 0), used: bools(size, false), hs: ints(size, 0), count: 0, mask: size - 1 }
    }

    fn get(view self, view str k) : int {
        if self.count == 0 { return -1; }
        let h = hashStr(k);
        var i = h & self.mask;
        while self.used[i] {
            if self.hs[i] == h && self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        -1
    }

    fn has(view self, view str k) : bool { self.get(k) >= 0 }

    fn put(ref self, str k, int v) {
        if (self.count + 1) * 2 > self.mask { ref self.grow(); }
        let h = hashStr(k);
        var i = h & self.mask;
        while self.used[i] {
            if self.hs[i] == h && self.keys[i] == k {
                self.vals[i] = v;
                return;
            }
            i = (i + 1) & self.mask;
        }
        self.used[i] = true;
        self.hs[i] = h;
        self.keys[i] = k;
        self.vals[i] = v;
        self.count += 1;
    }

    fn grow(ref self) {
        let n = if self.mask < 0 { 16 } else { (self.mask + 1) * 2 };
        var nk = strs(n);
        var nv = ints(n, 0);
        var nu = bools(n, false);
        var nh = ints(n, 0);
        let nm = n - 1;
        var j = 0;
        while j <= self.mask {
            if self.used[j] {
                var i = self.hs[j] & nm;
                while nu[i] { i = (i + 1) & nm; }
                nu[i] = true;
                nh[i] = self.hs[j];
                nk[i] = mem.take(self.keys[j]);
                nv[i] = self.vals[j];
            }
            j += 1;
        }
        self.keys = mem.take(nk);
        self.vals = mem.take(nv);
        self.used = mem.take(nu);
        self.hs = mem.take(nh);
        self.mask = nm;
    }
}

fn hashStr(view str s) : int {
    var h = 5381;
    var i = 0;
    let n = s.len();
    while i < n {
        h = ((h * 33) + int(s.byteAt(i))) & 268435455;
        i += 1;
    }
    h
}

// IntMap maps non-negative ints to ints; missing keys read as -1.
struct IntMap {
    List<int> keys;
    List<int> vals;
    int count;
    int mask;
}

impl IntMap {
    fn new() : IntMap { IntMap { keys: ints(16, -1), vals: ints(16, 0), count: 0, mask: 15 } }

    // withSize makes a map that holds n keys without growing.
    fn withSize(int n) : IntMap {
        var size = 16;
        while size < n * 2 { size *= 2; }
        IntMap { keys: ints(size, -1), vals: ints(size, 0), count: 0, mask: size - 1 }
    }

    fn get(view self, int k) : int {
        var i = hashInt(k) & self.mask;
        while self.keys[i] >= 0 {
            if self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        -1
    }

    // find is get with def for a missing key, for maps that store -1
    fn find(view self, int k, int def) : int {
        var i = hashInt(k) & self.mask;
        while self.keys[i] >= 0 {
            if self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        def
    }

    fn put(ref self, int k, int v) {
        if (self.count + 1) * 2 > self.mask { ref self.grow(); }
        var i = hashInt(k) & self.mask;
        while self.keys[i] >= 0 {
            if self.keys[i] == k {
                self.vals[i] = v;
                return;
            }
            i = (i + 1) & self.mask;
        }
        self.keys[i] = k;
        self.vals[i] = v;
        self.count += 1;
    }

    fn grow(ref self) {
        let n = if self.mask < 0 { 16 } else { (self.mask + 1) * 2 };
        var nk = ints(n, -1);
        var nv = ints(n, 0);
        let nm = n - 1;
        var j = 0;
        while j <= self.mask {
            let k = self.keys[j];
            if k >= 0 {
                var h = hashInt(k) & nm;
                while nk[h] >= 0 { h = (h + 1) & nm; }
                nk[h] = k;
                nv[h] = self.vals[j];
            }
            j += 1;
        }
        self.keys = mem.take(nk);
        self.vals = mem.take(nv);
        self.mask = nm;
    }
}

// SparseInts is a column of ints by id (an AST node) that few ids set:
// get gives def for an id set never stored, and those ids cost nothing
// (the checker's per-node columns are most of what bic holds; #513).
struct SparseInts {
    IntMap m;
    int def;
}

impl SparseInts {
    fn new(int def) : SparseInts { SparseInts { m: IntMap.new(), def: def } }

    fn get(view self, int k) : int { self.m.find(k, self.def) }

    fn set(ref self, int k, int v) {
        if v == self.def && self.m.find(k, v) == v { return; }
        ref self.m.put(k, v);
    }
}

// SparseStrs is SparseInts for strings, "" where none was stored.
struct SparseStrs {
    IntMap idx;
    List<str> vals;
}

impl SparseStrs {
    fn new() : SparseStrs { SparseStrs { idx: IntMap.new(), vals: List<str>() } }

    fn get(view self, int k) : str {
        let i = self.idx.get(k);
        if i < 0 { "" } else { self.vals[i] }
    }

    fn set(ref self, int k, str v) {
        let i = self.idx.get(k);
        if i >= 0 {
            self.vals[i] = v;
        } else if v != "" {
            ref self.idx.put(k, self.vals.len());
            ref self.vals.push(v);
        }
    }
}

fn hashInt(int k) : int { ((k & 268435455) * 40503 + (k >> 28)) & 1073741823 }

// lastByte gives the index of the last byte b in s, or -1.
fn lastByte(view str s, int b) : int {
    var i = s.len() - 1;
    while i >= 0 {
        if int(s.byteAt(i)) == b { return i; }
        i -= 1;
    }
    -1
}

// lineCol renders an offset into src as "line:col".
fn lineCol(view str src, int off) : str {
    var line = 1;
    var col = 1;
    var i = 0;
    while i < off && i < src.len() {
        if src.byteAt(i) == 10 {
            line += 1;
            col = 1;
        } else {
            col += 1;
        }
        i += 1;
    }
    "{line}:{col}"
}

// ints makes a list of n copies of v.
// (filled in place: the compiler makes these tables per block and value
// in every pass, and a push per element showed in profiles)
fn ints(int n, int v) : List<int> unsafe {
    if n <= 0 { return List<int>.new(); }
    let d = mem.alloc<int>(n);
    if v == 0 {
        core.memset(mem.cast<u8>(d), 0, n * 8);
    } else {
        var i = 0;
        while i < n {
            d[i] = v;
            i += 1;
        }
    }
    List<int>.fromRaw(d, n, n)
}

fn strs(int n) : List<str> {
    var out = List<str>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push("");
        i += 1;
    }
    out
}

fn bools(int n, bool v) : List<bool> unsafe {
    if n <= 0 { return List<bool>.new(); }
    let d = mem.alloc<bool>(n);
    if !v {
        core.memset(mem.cast<u8>(d), 0, n);
    } else {
        var i = 0;
        while i < n {
            d[i] = v;
            i += 1;
        }
    }
    List<bool>.fromRaw(d, n, n)
}

fn die(str msg) {
    eprint(msg);
    os.exit(1);
}

// ---------------------------------------------------------------- floats

// Decimal is a decimal number with digits d (values 0-9), the decimal
// point dp digits from the left, as in Go's strconv: shifts by powers of
// two are exact, which makes conversion correctly rounded.
struct Decimal {
    List<int> d;
    int dp;
    bool neg;
    bool trunc;
}

const DEC_MAX = 800;
const DEC_SHIFT = 56;

impl Decimal {
    fn trim(ref self) {
        var n = self.d.len();
        while n > 0 && self.d[n - 1] == 0 { n -= 1; }
        ref self.d.truncate(n);
        if n == 0 { self.dp = 0; }
    }

    fn rightShift(ref self, int k) {
        var r = 0;
        var w = 0;
        var n = 0;
        let nd = self.d.len();
        while n >> k == 0 {
            if r >= nd {
                if n == 0 {
                    ref self.d.clear();
                    self.dp = 0;
                    return;
                }
                while n >> k == 0 {
                    n = n * 10;
                    r += 1;
                }
                break;
            }
            n = n * 10 + self.d[r];
            r += 1;
        }
        self.dp -= r - 1;
        let mask = (1 << k) - 1;
        while r < nd {
            let c = self.d[r];
            let dig = n >> k;
            n = n & mask;
            self.d[w] = dig;
            w += 1;
            n = n * 10 + c;
            r += 1;
        }
        ref self.d.truncate(w);
        while n > 0 {
            let dig = n >> k;
            n = n & mask;
            if w < DEC_MAX {
                ref self.d.push(dig);
                w += 1;
            } else if dig > 0 {
                self.trunc = true;
            }
            n = n * 10;
        }
        ref self.trim();
    }

    fn leftShift(ref self, int k) {
        // multiply by 2^k, collecting digits from the right
        var out = List<int>();
        var n = 0;
        var r = self.d.len() - 1;
        while r >= 0 {
            n += self.d[r] << k;
            let q = n / 10;
            ref out.push(n - 10 * q);
            n = q;
            r -= 1;
        }
        while n > 0 {
            let q = n / 10;
            ref out.push(n - 10 * q);
            n = q;
        }
        let added = out.len() - self.d.len();
        ref self.d.clear();
        var i = out.len() - 1;
        while i >= 0 {
            if self.d.len() < DEC_MAX { ref self.d.push(out[i]); } else if out[i] != 0 { self.trunc = true; }
            i -= 1;
        }
        self.dp += added;
        ref self.trim();
    }

    fn shift(ref self, int k0) {
        if self.d.len() == 0 { return; }
        var k = k0;
        if k > 0 {
            while k > DEC_SHIFT {
                ref self.leftShift(DEC_SHIFT);
                k -= DEC_SHIFT;
            }
            ref self.leftShift(k);
        } else if k < 0 {
            while k < -DEC_SHIFT {
                ref self.rightShift(DEC_SHIFT);
                k += DEC_SHIFT;
            }
            ref self.rightShift(-k);
        }
    }

    fn shouldRoundUp(view self, int nd) : bool {
        if nd < 0 || nd >= self.d.len() { return false; }
        if self.d[nd] == 5 && nd + 1 == self.d.len() {
            if self.trunc { return true; }
            return nd > 0 && self.d[nd - 1] % 2 != 0;
        }
        self.d[nd] >= 5
    }

    fn roundedInteger(view self) : int {
        var n = 0;
        var i = 0;
        while i < self.dp && i < self.d.len() {
            n = n * 10 + self.d[i];
            i += 1;
        }
        while i < self.dp {
            n *= 10;
            i += 1;
        }
        if self.shouldRoundUp(self.dp) { n += 1; }
        n
    }

    // floatBits converts to the bits of an IEEE float with the given
    // mantissa bits, exponent bits and bias (52, 11, -1023 for f64).
    fn floatBits(ref self, int mantbits, int expbits, int bias) : int {
        var exp = 0;
        var mant = 0;
        let expMax = (1 << expbits) - 1;
        var overflow = false;
        if self.d.len() == 0 || self.dp < -330 {
            exp = bias;
        } else if self.dp > 310 {
            overflow = true;
        } else {
            while self.dp > 0 {
                let n = powStep(self.dp);
                ref self.shift(-n);
                exp += n;
            }
            while self.dp < 0 || (self.dp == 0 && self.d[0] < 5) {
                let n = powStep(-self.dp);
                ref self.shift(n);
                exp -= n;
            }
            exp -= 1;
            if exp < bias + 1 {
                let n = bias + 1 - exp;
                ref self.shift(-n);
                exp += n;
            }
            if exp - bias >= expMax {
                overflow = true;
            } else {
                ref self.shift(1 + mantbits);
                mant = self.roundedInteger();
                if mant == 2 << mantbits {
                    mant = mant >> 1;
                    exp += 1;
                    if exp - bias >= expMax { overflow = true; }
                }
                if mant & (1 << mantbits) == 0 { exp = bias; }
            }
        }
        if overflow {
            mant = 0;
            exp = expMax + bias;
        }
        var bits = mant & ((1 << mantbits) - 1);
        bits = bits | (((exp - bias) & expMax) << mantbits);
        if self.neg { bits = bits | (1 << (mantbits + expbits)); }
        bits
    }
}

fn powStep(int n) : int {
    match n {
        0 => 1,
        1 => 3,
        2 => 6,
        3 => 9,
        4 => 13,
        5 => 16,
        6 => 19,
        7 => 23,
        8 => 26,
        _ => 27,
    }
}

// parseFloat converts decimal float text (digits, '.', 'e', '_') to the
// bits of the nearest f64, or of the nearest f32 when f32 is set.
fn parseFloat(view str s, bool f32) : int {
    var dec = Decimal { d: List<int>(), dp: 0, neg: false, trunc: false };
    var i = 0;
    let n = s.len();
    if i < n && s.byteAt(i) == 45 {
        dec.neg = true;
        i += 1;
    }
    var sawDot = false;
    var nd = 0;
    while i < n {
        let c = int(s.byteAt(i));
        if c == 95 {
            i += 1;
            continue;
        }
        if c == 46 {
            sawDot = true;
            dec.dp = nd;
            i += 1;
            continue;
        }
        if c < 48 || c > 57 { break; }
        if c == 48 && dec.d.len() == 0 {
            // leading zeros
            if sawDot { dec.dp -= 1; }
            i += 1;
            continue;
        }
        nd += 1;
        if dec.d.len() < DEC_MAX { ref dec.d.push(c - 48); } else if c != 48 { dec.trunc = true; }
        i += 1;
    }
    if !sawDot { dec.dp = nd; }
    if i < n && (s.byteAt(i) == 101 || s.byteAt(i) == 69) {
        i += 1;
        var esign = 1;
        if i < n && (s.byteAt(i) == 43 || s.byteAt(i) == 45) {
            if s.byteAt(i) == 45 { esign = -1; }
            i += 1;
        }
        var e = 0;
        while i < n {
            let c = int(s.byteAt(i));
            if c >= 48 && c <= 57 { if e < 10000 { e = e * 10 + (c - 48); } }
            else if c != 95 { break; }
            i += 1;
        }
        dec.dp += esign * e;
    }
    ref dec.trim();
    if f32 { return ref dec.floatBits(23, 8, -127); }
    ref dec.floatBits(52, 11, -1023)
}

// ---------------------------------------------------------------- float formatting

impl Decimal {
    // assign sets the decimal to the non-negative integer v.
    fn assign(ref self, int v0) {
        var v = v0;
        var buf = List<int>();
        while v > 0 {
            let q = v / 10;
            ref buf.push(v - 10 * q);
            v = q;
        }
        ref self.d.clear();
        var i = buf.len() - 1;
        while i >= 0 {
            ref self.d.push(buf[i]);
            i -= 1;
        }
        self.dp = buf.len();
        ref self.trim();
    }

    fn roundDown(ref self, int nd) {
        if nd < 0 || nd >= self.d.len() { return; }
        ref self.d.truncate(nd);
        ref self.trim();
    }

    fn roundUp(ref self, int nd) {
        if nd < 0 || nd >= self.d.len() { return; }
        var i = nd - 1;
        while i >= 0 {
            if self.d[i] < 9 {
                self.d[i] += 1;
                ref self.d.truncate(i + 1);
                return;
            }
            i -= 1;
        }
        ref self.d.truncate(1);
        self.d[0] = 1;
        self.dp += 1;
    }

    fn round(ref self, int nd) {
        if self.shouldRoundUp(nd) { ref self.roundUp(nd); } else { ref self.roundDown(nd); }
    }
}

fn newDecimal() : Decimal { Decimal { d: List<int>(), dp: 0, neg: false, trunc: false } }

// roundShortest trims d (the exact value mant * 2^(exp - mantbits)) to the
// shortest decimal that still reads back as the same float (Go's
// strconv.roundShortest).
fn roundShortest(ref Decimal d, int mant, int exp, int mantbits, int bias) {
    if mant == 0 {
        ref d.d.clear();
        return;
    }
    let minexp = bias + 1;
    if exp > minexp && 332 * (d.dp - d.d.len()) >= 100 * (exp - mantbits) { return; }
    var upper = newDecimal();
    ref upper.assign(mant * 2 + 1);
    ref upper.shift(exp - mantbits - 1);
    var mantlo = 0;
    var explo = 0;
    if mant > (1 << mantbits) || exp == minexp {
        mantlo = mant - 1;
        explo = exp;
    } else {
        mantlo = mant * 2 - 1;
        explo = exp - 1;
    }
    var lower = newDecimal();
    ref lower.assign(mantlo * 2 + 1);
    ref lower.shift(explo - mantbits - 1);
    let inclusive = mant % 2 == 0;
    var upperdelta = 0;
    var ui = 0;
    while true {
        let mi = ui - upper.dp + d.dp;
        if mi >= d.d.len() { break; }
        let li = ui - upper.dp + lower.dp;
        var l = 0;
        if li >= 0 && li < lower.d.len() { l = lower.d[li]; }
        var m = 0;
        if mi >= 0 { m = d.d[mi]; }
        var u = 0;
        if ui < upper.d.len() { u = upper.d[ui]; }
        let okdown = l != m || (inclusive && li + 1 == lower.d.len());
        if upperdelta == 0 && m + 1 < u {
            upperdelta = 2;
        } else if upperdelta == 0 && m != u {
            upperdelta = 1;
        } else if upperdelta == 1 && (m != 9 || u != 0) {
            upperdelta = 2;
        }
        let okup = upperdelta > 0 && (inclusive || upperdelta > 1 || ui + 1 < upper.d.len());
        if okdown && okup {
            ref d.round(mi + 1);
            return;
        }
        if okdown {
            ref d.roundDown(mi + 1);
            return;
        }
        if okup {
            ref d.roundUp(mi + 1);
            return;
        }
        ui += 1;
    }
}

// formatFloatG formats the f64 with bits b as Go's
// strconv.FormatFloat(f, 'g', -1, 64) does.
fn formatFloatG(int b) : str {
    let neg = b < 0;
    var exp = (b >> 52) & 2047;
    var mant = b & 4503599627370495;
    if exp == 2047 {
        if mant != 0 { return "NaN"; }
        return if neg { "-Inf" } else { "+Inf" };
    }
    if exp == 0 { exp += 1; } else { mant = mant | 4503599627370496; }
    exp += -1023;
    formatShortestG(neg, mant, exp, 52, -1023)
}

// formatFloat32G is strconv.FormatFloat(f, 'g', -1, 32) of float32 bits.
fn formatFloat32G(int b) : str {
    let neg = (b & 2147483648) != 0;
    var exp = (b >> 23) & 255;
    var mant = b & 8388607;
    if exp == 255 {
        if mant != 0 { return "NaN"; }
        return if neg { "-Inf" } else { "+Inf" };
    }
    if exp == 0 { exp += 1; } else { mant = mant | 8388608; }
    exp += -127;
    formatShortestG(neg, mant, exp, 23, -127)
}

fn formatShortestG(bool neg, int mant, int exp, int mantbits, int bias) : str {
    var d = newDecimal();
    ref d.assign(mant);
    ref d.shift(exp - mantbits);
    roundShortest(ref d, mant, exp, mantbits, bias);
    var sb = StrBuf.new();
    if neg { ref sb.write("-"); }
    let nd = d.d.len();
    var eprec = 6;
    let x = d.dp - 1;
    if x < -4 || x >= eprec {
        // %e with nd - 1 fraction digits
        ref sb.writeByte(u8(48 + (if nd == 0 { 0 } else { d.d[0] })));
        if nd > 1 {
            ref sb.write(".");
            var i = 1;
            while i < nd {
                ref sb.writeByte(u8(48 + d.d[i]));
                i += 1;
            }
        }
        ref sb.write("e");
        var e = if nd == 0 { 0 } else { d.dp - 1 };
        if e < 0 {
            ref sb.write("-");
            e = -e;
        } else {
            ref sb.write("+");
        }
        if e < 10 { ref sb.write("0"); }
        ref sb.write("{e}");
        return sb.str();
    }
    // %f with max(nd - dp, 0) fraction digits
    if d.dp > 0 {
        var i = 0;
        while i < d.dp {
            ref sb.writeByte(u8(48 + (if i < nd { d.d[i] } else { 0 })));
            i += 1;
        }
    } else {
        ref sb.write("0");
    }
    let prec = if nd - d.dp > 0 { nd - d.dp } else { 0 };
    if prec > 0 {
        ref sb.write(".");
        var i = 0;
        while i < prec {
            let j = d.dp + i;
            ref sb.writeByte(u8(48 + (if j >= 0 && j < nd { d.d[j] } else { 0 })));
            i += 1;
        }
    }
    sb.str()
}

// quoteBytes renders bytes as Go's strconv.Quote does for a string.
fn quoteBytes(view List<u8> s) : str {
    var sb = StrBuf.new();
    ref sb.writeByte(34);
    var i = 0;
    let n = s.len();
    while i < n {
        let c = int(s[i]);
        if c < 128 {
            if c == 34 { ref sb.write("\\\""); }
            else if c == 92 { ref sb.write("\\\\"); }
            else if c >= 32 && c < 127 { ref sb.writeByte(u8(c)); }
            else if c == 7 { ref sb.write("\\a"); }
            else if c == 8 { ref sb.write("\\b"); }
            else if c == 12 { ref sb.write("\\f"); }
            else if c == 10 { ref sb.write("\\n"); }
            else if c == 13 { ref sb.write("\\r"); }
            else if c == 9 { ref sb.write("\\t"); }
            else if c == 11 { ref sb.write("\\v"); }
            else { ref sb.write("\\x{hex2(c)}"); }
            i += 1;
            continue;
        }
        // a UTF-8 sequence: printable runes stay, invalid bytes are escaped
        let w = utf8Len(s, i);
        if w == 0 {
            ref sb.write("\\x{hex2(c)}");
            i += 1;
            continue;
        }
        let r = utf8Rune(s, i, w);
        if !isPrintRune(r) {
            if r <= 65535 { ref sb.write("\\u{hex4(r)}"); } else { ref sb.write("\\U00{hex4(r >> 16)}{hex4(r & 65535)}"); }
        } else {
            var k = 0;
            while k < w {
                ref sb.writeByte(s[i + k]);
                k += 1;
            }
        }
        i += w;
    }
    ref sb.writeByte(34);
    sb.str()
}

fn hex2(int v) : str {
    let ds = "0123456789abcdef";
    "{ds.sub((v >> 4) & 15, ((v >> 4) & 15) + 1)}{ds.sub(v & 15, (v & 15) + 1)}"
}

fn hex4(int v) : str { "{hex2((v >> 8) & 255)}{hex2(v & 255)}" }

// utf8Len is the length of the valid UTF-8 sequence at i (0 if invalid).
fn utf8Len(view List<u8> s, int i) : int {
    let c = int(s[i]);
    var w = 0;
    if c >= 194 && c <= 223 { w = 2; } else if c >= 224 && c <= 239 { w = 3; } else if c >= 240 && c <= 244 { w = 4; }
    if w == 0 || i + w > s.len() { return 0; }
    var k = 1;
    while k < w {
        if int(s[i + k]) & 192 != 128 { return 0; }
        k += 1;
    }
    let r = utf8Rune(s, i, w);
    if (w == 3 && r < 2048) || (w == 4 && (r < 65536 || r > 1114111)) || (r >= 55296 && r <= 57343) { return 0; }
    w
}

fn utf8Rune(view List<u8> s, int i, int w) : int {
    let c = int(s[i]);
    var r = if w == 2 { c & 31 } else if w == 3 { c & 15 } else { c & 7 };
    var k = 1;
    while k < w {
        r = (r << 6) | (int(s[i + k]) & 63);
        k += 1;
    }
    r
}

// isPrintRune approximates Go's strconv.IsPrint for runes above U+007F:
// controls, format characters, separators other than space, surrogates
// and private use are not printable.
fn isPrintRune(int r) : bool {
    if r < 161 { return false; }
    if r == 173 { return false; }
    if r >= 1536 && r <= 1541 { return false; }
    if r == 1564 || r == 1757 || r == 1807 || r == 2192 || r == 2193 || r == 2274 || r == 6158 { return false; }
    if r >= 8192 && r <= 8202 { return false; }
    if r >= 8203 && r <= 8207 { return false; }
    if r >= 8232 && r <= 8239 { return false; }
    if r == 8287 { return false; }
    if r >= 8288 && r <= 8303 { return false; }
    if r == 12288 { return false; }
    if r >= 55296 && r <= 63743 { return false; }
    if r == 65279 { return false; }
    if r >= 65520 && r <= 65531 { return false; }
    if r == 65534 || r == 65535 { return false; }
    if r >= 917504 { return false; }
    true
}

// f64ToF32Bits is math.Float32bits(float32(x)) (round to nearest even).
fn f64ToF32Bits(f64 x) : int { f64BitsToF32Bits(core.bitcast<int>(x)) }

// f32BitsToF64 is float64(math.Float32frombits(b)).
fn f32BitsToF64(int b) : f64 { core.bitcast<f64>(f32BitsToF64Bits(b)) }

fn f64BitsToF32Bits(int b) : int {
    let sign = (b >> 63) & 1;
    let e = (b >> 52) & 2047;
    let m = b & 4503599627370495;
    if e == 2047 {
        return (sign << 31) | 2139095040 | (if m != 0 { 4194304 | (m >> 29) } else { 0 });
    }
    if e == 0 && m == 0 { return sign << 31; }
    var exp = e - 1023 + 127;
    let mant = if e == 0 { m << 1 } else { m | 4503599627370496 };
    var shift = 29;
    if exp <= 0 {
        shift = 29 + 1 - exp;
        exp = 0;
    }
    if shift > 60 { return sign << 31; }
    let keep = mant >> shift;
    let rest = mant & ((1 << shift) - 1);
    let half = 1 << (shift - 1);
    var r = keep;
    if rest > half || (rest == half && (keep & 1) == 1) { r += 1; }
    if exp == 0 { return (sign << 31) | r; }
    if r >= 16777216 {
        r = r >> 1;
        exp += 1;
    }
    if exp >= 255 { return (sign << 31) | 2139095040; }
    (sign << 31) | (exp << 23) | (r & 8388607)
}
fn f32BitsToF64Bits(int b) : int {
    let sign = (b >> 31) & 1;
    let e = (b >> 23) & 255;
    var m = b & 8388607;
    if e == 255 { return (sign << 63) | (2047 << 52) | (m << 29); }
    if e == 0 {
        if m == 0 { return sign << 63; }
        // subnormal: normalize
        var exp = -126;
        while m & 8388608 == 0 {
            m = m << 1;
            exp -= 1;
        }
        m = m & 8388607;
        return (sign << 63) | ((exp + 1023) << 52) | (m << 29);
    }
    (sign << 63) | ((e - 127 + 1023) << 52) | (m << 29)
}
