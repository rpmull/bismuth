// Byte-level text scanning for the text formats (OBJ, MTL, ASCII STL,
// ASCII FBX): no string per token, and numbers parsed in place.

// Scan walks the bytes of a text file a line at a time. p stays valid as
// long as the List it came from.
struct Scan {
    *u8 p;
    int n;
    int i = 0;
    int line = 1;
}

impl Scan {
    unsafe fn over(*u8 p, int n) : Scan { Scan { p: p, n: n } }

    fn atEnd(view self) : bool { self.i >= self.n }

    fn peek(view self) : u8 unsafe { self.i < self.n ? self.p[self.i] : 0 }

    // skipBlanks skips spaces and tabs (not line ends); a backslash before
    // a line end joins the lines, as OBJ allows.
    fn skipBlanks(ref self) unsafe {
        while self.i < self.n {
            let c = self.p[self.i];
            if c == 32 || c == 9 || c == 11 || c == 12 {
                self.i += 1;
            } else if c == 92 && self.i + 1 < self.n && (self.p[self.i + 1] == 10 || self.p[self.i + 1] == 13) {
                self.i += 1;
                if self.p[self.i] == 13 && self.i + 1 < self.n && self.p[self.i + 1] == 10 { self.i += 1; }
                self.i += 1;
                self.line += 1;
            } else {
                break;
            }
        }
    }

    // skipSpace skips all whitespace, line ends included.
    fn skipSpace(ref self) unsafe {
        while self.i < self.n {
            let c = self.p[self.i];
            if c == 10 {
                self.line += 1;
                self.i += 1;
            } else if c == 32 || c == 9 || c == 13 || c == 11 || c == 12 {
                self.i += 1;
            } else {
                break;
            }
        }
    }

    // atLineEnd says only blanks remain on this line.
    fn atLineEnd(ref self) : bool unsafe {
        ref self.skipBlanks();
        self.i >= self.n || self.p[self.i] == 10 || self.p[self.i] == 13
    }

    // nextLine moves past the end of the current line.
    fn nextLine(ref self) unsafe {
        while self.i < self.n && self.p[self.i] != 10 { self.i += 1; }
        if self.i < self.n {
            self.i += 1;
            self.line += 1;
        }
    }

    // word reads the next run of non-blank bytes on this line.
    fn word(ref self) : str unsafe {
        ref self.skipBlanks();
        let start = self.i;
        while self.i < self.n {
            let c = self.p[self.i];
            if c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 { break; }
            self.i += 1;
        }
        core.strFromBytes(mem.offset(self.p, start), self.i - start)
    }

    // isWord says the next word is w, and moves past it if so.
    fn isWord(ref self, view str w) : bool unsafe {
        ref self.skipBlanks();
        let k = w.len;
        if self.i + k > self.n { return false; }
        for j in 0..k { if self.p[self.i + j] != w.byteAt(j) { return false; } }
        if self.i + k < self.n {
            let c = self.p[self.i + k];
            if !(c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12) { return false; }
        }
        self.i += k;
        true
    }

    // rest reads the rest of the line, trimmed.
    fn rest(ref self) : str unsafe {
        ref self.skipBlanks();
        let start = self.i;
        while self.i < self.n && self.p[self.i] != 10 && self.p[self.i] != 13 { self.i += 1; }
        var end = self.i;
        while end > start && (self.p[end - 1] == 32 || self.p[end - 1] == 9) { end -= 1; }
        core.strFromBytes(mem.offset(self.p, start), end - start)
    }

    // number reads a decimal number on this line (sign, digits, fraction,
    // exponent, or nan/inf), or null with the position unchanged.
    fn number(ref self) : f64? unsafe {
        ref self.skipBlanks();
        var j = self.i;
        let v = parseNumber(self.p, self.n, ref j);
        if v == null { return null; }
        self.i = j;
        v
    }

    // float reads a number as f32.
    fn float(ref self) : f32? unsafe {
        let v = (ref self.number());
        if v == null { return null; }
        f32(v)
    }

    // integer reads an optionally signed decimal integer.
    fn integer(ref self) : int? unsafe {
        ref self.skipBlanks();
        var j = self.i;
        var neg = false;
        if j < self.n && (self.p[j] == 45 || self.p[j] == 43) {
            neg = self.p[j] == 45;
            j += 1;
        }
        let d0 = j;
        var v = 0;
        while j < self.n && self.p[j] >= 48 && self.p[j] <= 57 {
            v = v * 10 + int(self.p[j] - 48);
            j += 1;
        }
        if j == d0 { return null; }
        self.i = j;
        neg ? -v : v
    }
}

// POW10 holds the exactly representable powers of ten.
fn pow10(int e) : f64 {
    match e {
        0 => 1.0, 1 => 10.0, 2 => 100.0, 3 => 1000.0, 4 => 10000.0, 5 => 100000.0,
        6 => 1000000.0, 7 => 10000000.0, 8 => 100000000.0, 9 => 1000000000.0,
        10 => 10000000000.0, 11 => 100000000000.0, 12 => 1000000000000.0,
        13 => 10000000000000.0, 14 => 100000000000000.0, 15 => 1000000000000000.0,
        16 => 10000000000000000.0, 17 => 100000000000000000.0, 18 => 1000000000000000000.0,
        19 => 10000000000000000000.0, 20 => 100000000000000000000.0,
        21 => 1000000000000000000000.0, 22 => 10000000000000000000000.0,
        _ => tenTo(e),
    }
}

fn tenTo(int e) : f64 {
    let f64 ten = 10.0;
    ten.pow(f64(e))
}

fn isDigitByte(u8 c) : bool { c >= 48 && c <= 57 }

// lowerByte folds ASCII letters to lower case.
fn lowerByte(u8 c) : u8 { c >= 65 && c <= 90 ? c + 32 : c }

// parseNumber parses a number at p[i..n], moving i past it. It takes
// what C's strtod takes in decimal: a sign, digits with an optional
// fraction and exponent, "nan", "inf" and "infinity" (any case), and
// returns null (i unchanged) when there is no number.
unsafe fn parseNumber(*u8 p, int n, ref int i) : f64? {
    var j = i;
    var neg = false;
    if j < n && (p[j] == 45 || p[j] == 43) {
        neg = p[j] == 45;
        j += 1;
    }
    if j + 3 <= n {
        let a = lowerByte(p[j]);
        let b = lowerByte(p[j + 1]);
        let c = lowerByte(p[j + 2]);
        if a == 110 && b == 97 && c == 110 {           // nan
            j += 3;
            if j < n && p[j] == 40 { while j < n && p[j] != 41 { j += 1; } if j < n { j += 1; } }
            i = j;
            let z = 0.0f64;
            return z / z;
        }
        if a == 105 && b == 110 && c == 102 {           // inf, infinity
            j += 3;
            if j + 5 <= n && lowerByte(p[j]) == 105 && lowerByte(p[j + 1]) == 110 && lowerByte(p[j + 2]) == 105 && lowerByte(p[j + 3]) == 116 && lowerByte(p[j + 4]) == 121 { j += 5; }
            i = j;
            let inf = 1.0f64 / 0.0f64;
            return neg ? -inf : inf;
        }
    }
    var mant = u64(0);
    var digits = 0;          // significant digits kept in mant
    var dropped = 0;         // integer digits past what mant holds
    var exp = 0;
    var any = false;
    while j < n && isDigitByte(p[j]) {
        any = true;
        if digits < 19 {
            if mant != 0 || p[j] != 48 { digits += 1; }
            mant = mant * 10 + u64(p[j] - 48);
        } else {
            dropped += 1;
        }
        j += 1;
    }
    if j < n && p[j] == 46 {
        j += 1;
        while j < n && isDigitByte(p[j]) {
            any = true;
            if digits < 19 {
                if mant != 0 || p[j] != 48 { digits += 1; }
                mant = mant * 10 + u64(p[j] - 48);
                exp -= 1;
            }
            j += 1;
        }
    }
    if !any { return null; }
    exp += dropped;
    if j < n && (p[j] == 101 || p[j] == 69) {
        var k = j + 1;
        var eneg = false;
        if k < n && (p[k] == 45 || p[k] == 43) {
            eneg = p[k] == 45;
            k += 1;
        }
        if k < n && isDigitByte(p[k]) {
            var e = 0;
            while k < n && isDigitByte(p[k]) {
                if e < 100000 { e = e * 10 + int(p[k] - 48); }
                k += 1;
            }
            exp += eneg ? -e : e;
            j = k;
        }
    }
    i = j;
    var v = f64(mant);
    if exp > 0 {
        while exp > 22 {
            v = v * 1e22;
            exp -= 22;
        }
        v = v * pow10(exp);
    } else if exp < 0 {
        var e = -exp;
        while e > 22 {
            v = v / 1e22;
            e -= 22;
        }
        v = v / pow10(e);
    }
    neg ? -v : v
}

// parseNum parses a whole str as a number.
fn parseNum(view str s) : f64? unsafe {
    let t = s.trim();
    var i = 0;
    let v = parseNumber(core.strData(t), t.len, ref i);
    if v == null || i != t.len { return null; }
    v
}

// ---------------------------------------------------------------- little endian reads

fn rdU16(*u8 p, int i) : int unsafe { int(p[i]) | (int(p[i + 1]) << 8) }
fn rdU32(*u8 p, int i) : int unsafe { int(p[i]) | (int(p[i + 1]) << 8) | (int(p[i + 2]) << 16) | (int(p[i + 3]) << 24) }
fn rdI32(*u8 p, int i) : int unsafe { int(i32.wrap(rdU32(p, i))) }
fn rdI64(*u8 p, int i) : int unsafe { core.bitcast<int>(u64(rdU32(p, i)) | (u64(rdU32(p, i + 4)) << 32)) }
fn rdF32(*u8 p, int i) : f32 unsafe { core.bitcast<f32>(u32(rdU32(p, i))) }
fn rdF64(*u8 p, int i) : f64 unsafe { core.bitcast<f64>(rdI64(p, i)) }
