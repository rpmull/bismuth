// util: small data structures shared by the self-hosted compiler.

import std.os;

// StrMap maps strings to ints with open addressing. Lookups of a missing
// key return -1, so every stored value must be >= 0.
struct StrMap {
    List<str> keys;
    List<int> vals;
    List<bool> used;
    int count;
    int mask;
}

impl StrMap {
    fn new() : StrMap {
        var m = StrMap { keys: List<str>(), vals: List<int>(), used: List<bool>(), count: 0, mask: 15 };
        var i = 0;
        while i < 16 {
            ref m.keys.push("");
            ref m.vals.push(0);
            ref m.used.push(false);
            i += 1;
        }
        m
    }

    fn get(view self, view str k) : int {
        var i = hashStr(k) & self.mask;
        while self.used[i] {
            if self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        -1
    }

    fn has(view self, view str k) : bool { self.get(k) >= 0 }

    fn put(ref self, str k, int v) {
        if (self.count + 1) * 2 > self.mask { ref self.grow(); }
        var i = hashStr(k) & self.mask;
        while self.used[i] {
            if self.keys[i] == k {
                self.vals[i] = v;
                return;
            }
            i = (i + 1) & self.mask;
        }
        self.used[i] = true;
        self.keys[i] = k;
        self.vals[i] = v;
        self.count += 1;
    }

    fn grow(ref self) {
        let n = (self.mask + 1) * 2;
        var nk = List<str>();
        var nv = List<int>();
        var nu = List<bool>();
        var i = 0;
        while i < n {
            ref nk.push("");
            ref nv.push(0);
            ref nu.push(false);
            i += 1;
        }
        let nm = n - 1;
        var j = 0;
        while j <= self.mask {
            if self.used[j] {
                var h = hashStr(self.keys[j]) & nm;
                while nu[h] { h = (h + 1) & nm; }
                nu[h] = true;
                nk[h] = self.keys[j];
                nv[h] = self.vals[j];
            }
            j += 1;
        }
        self.keys = nk;
        self.vals = nv;
        self.used = nu;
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
    fn new() : IntMap {
        var m = IntMap { keys: List<int>(), vals: List<int>(), count: 0, mask: 15 };
        var i = 0;
        while i < 16 {
            ref m.keys.push(-1);
            ref m.vals.push(0);
            i += 1;
        }
        m
    }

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
        let n = (self.mask + 1) * 2;
        var nk = List<int>();
        var nv = List<int>();
        var i = 0;
        while i < n {
            ref nk.push(-1);
            ref nv.push(0);
            i += 1;
        }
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
        self.keys = nk;
        self.vals = nv;
        self.mask = nm;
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
fn ints(int n, int v) : List<int> {
    var out = List<int>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push(v);
        i += 1;
    }
    out
}

fn bools(int n, bool v) : List<bool> {
    var out = List<bool>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push(v);
        i += 1;
    }
    out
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
