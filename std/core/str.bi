// Strings. A str is an immutable, NUL-terminated byte string (UTF-8 by
// convention). Literals live in read-only data; built strings share a
// reference-counted buffer, so copying a str is a counter increment.

// allocStr returns a buffer block for n bytes: [rc i64][cap i64][data n+1].
// The data starts 16 bytes into the block.
fn allocStrBlock(int cap) : *u8 unsafe {
    let block = malloc(16 + cap + 1);
    if mem.isNull(block) { panic("out of memory"); }
    let hdr = mem.cast<i64>(block);
    hdr[0] = 1;
    hdr[1] = cap;
    block
}

// strFromBytes copies n bytes into a new str.
fn strFromBytes(*u8 p, int n) : str unsafe {
    if n == 0 { return ""; }
    let block = allocStrBlock(n);
    let data = mem.offset(block, 16);
    memcpy(data, p, n);
    data[n] = 0;
    core.makeStr(data, n, block)
}

fn strEq(view str a, view str b) : bool unsafe {
    let n = core.strLen(a);
    if n != core.strLen(b) { return false; }
    let pa = core.strData(a);
    let pb = core.strData(b);
    if core.bitcast<int>(pa) == core.bitcast<int>(pb) { return true; }
    memcmp(pa, pb, n) == 0
}

// bytesEq: the n bytes at a and at b are the same (what the generated ==
// of a long run of integer fields or elements calls)
fn bytesEq(*u8 a, *u8 b, int n) : bool unsafe { memcmp(a, b, n) == 0 }

fn strCmp(view str a, view str b) : int unsafe {
    let na = core.strLen(a);
    let nb = core.strLen(b);
    let n = na < nb ? na : nb;
    let c = n == 0 ? i32(0) : memcmp(core.strData(a), core.strData(b), n);
    if c != 0 { return int(c); }
    na < nb ? -1 : (na > nb ? 1 : 0)
}

fn strHash(view str s) : u64 unsafe { hashBytes(core.strData(s), core.strLen(s)) }

// ---------------------------------------------------------------- StrBuf

// unaligned little-endian stores (every target bic builds for is
// little-endian and takes unaligned scalar accesses)
priv fn writeLe16(*u8 p, u16 v) unsafe { mem.cast<u16>(p)[0] = v; }
priv fn writeLe32(*u8 p, u32 v) unsafe { mem.cast<u32>(p)[0] = v; }
priv fn writeLe64(*u8 p, u64 v) unsafe { mem.cast<u64>(p)[0] = v; }

// StrBuf builds strings without intermediate allocations.
@zeroIsEmpty
struct StrBuf {
    priv *u8 data;  // points 16 bytes into a str block
    priv int len;
    priv int cap;
}

impl StrBuf {
    fn new() : StrBuf { StrBuf { data: mem.null<u8>(), len: 0, cap: 0 } }

    fn withCapacity(int n) : StrBuf {
        var b = StrBuf.new();
        ref b.reserve(n);
        b
    }

    fn len(view self) : int { self.len }
    fn isEmpty(view self) : bool { self.len == 0 }

    fn reserve(ref self, int extra) unsafe {
        let need = self.len + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < 23 { c = 23; }
        if c < need { c = need; }
        // 16 header bytes, the text and its NUL fill a malloc chunk (sizes
        // 16k + 8 usable): 23 bytes take a 48-byte chunk where 32 took 64
        c = (c + 8) / 16 * 16 + 7;
        if mem.isNull(self.data) {
            let block = allocStrBlock(c);
            self.data = mem.offset(block, 16);
        } else {
            let block = realloc(mem.offset(self.data, -16), 16 + c + 1);
            if mem.isNull(block) { panic("out of memory"); }
            mem.cast<i64>(block)[1] = c;
            self.data = mem.offset(block, 16);
        }
        self.cap = c;
    }

    fn writeBytes(ref self, *u8 p, int n) unsafe {
        if n <= 0 { return; }
        if self.len + n > self.cap { ref self.reserve(n); }
        memcpy(mem.offset(self.data, self.len), p, n);
        self.len += n;
    }

    fn write(ref self, view str s) unsafe {
        ref self.writeBytes(core.strData(s), core.strLen(s));
    }

    fn writeByte(ref self, u8 b) unsafe {
        if self.len + 1 > self.cap { ref self.reserve(1); }
        self.data[self.len] = b;
        self.len += 1;
    }

    // grow makes room for n more bytes and gives where they go; write at
    // most n there, then advance by what was written (binary encoders: one
    // capacity check for a varint or a record instead of one per byte)
    @inline
    fn grow(ref self, int n) : *u8 unsafe {
        if self.len + n > self.cap { ref self.reserve(n); }
        mem.offset(self.data, self.len)
    }

    // advance counts n bytes written after a grow of at least n (unsafe:
    // n is not checked against the room grow made)
    @inline
    fn advance(ref self, int n) unsafe { self.len += n; }

    // little-endian fixed-width writes, one store each
    fn writeU16Le(ref self, u16 v) unsafe {
        if self.len + 2 > self.cap { ref self.reserve(2); }
        writeLe16(mem.offset(self.data, self.len), v);
        self.len += 2;
    }
    fn writeU32Le(ref self, u32 v) unsafe {
        if self.len + 4 > self.cap { ref self.reserve(4); }
        writeLe32(mem.offset(self.data, self.len), v);
        self.len += 4;
    }
    fn writeU64Le(ref self, u64 v) unsafe {
        if self.len + 8 > self.cap { ref self.reserve(8); }
        writeLe64(mem.offset(self.data, self.len), v);
        self.len += 8;
    }

    fn writeChar(ref self, char c) {
        let u = u32(c);
        if u < 0x80 {
            ref self.writeByte(u8.wrap(u));
        } else if u < 0x800 {
            ref self.writeByte(u8.wrap(0xC0 | (u >> 6)));
            ref self.writeByte(u8.wrap(0x80 | (u & 0x3F)));
        } else if u < 0x10000 {
            ref self.writeByte(u8.wrap(0xE0 | (u >> 12)));
            ref self.writeByte(u8.wrap(0x80 | ((u >> 6) & 0x3F)));
            ref self.writeByte(u8.wrap(0x80 | (u & 0x3F)));
        } else {
            ref self.writeByte(u8.wrap(0xF0 | (u >> 18)));
            ref self.writeByte(u8.wrap(0x80 | ((u >> 12) & 0x3F)));
            ref self.writeByte(u8.wrap(0x80 | ((u >> 6) & 0x3F)));
            ref self.writeByte(u8.wrap(0x80 | (u & 0x3F)));
        }
    }

    fn writeRepeat(ref self, u8 b, int n) unsafe {
        if n <= 0 { return; }
        if self.len + n > self.cap { ref self.reserve(n); }
        memset(mem.offset(self.data, self.len), i32(b), n);
        self.len += n;
    }

    // take moves the contents into a str and leaves the buffer empty.
    fn take(ref self) : str unsafe {
        if self.len == 0 {
            return "";
        }
        let data = self.data;
        let n = self.len;
        data[n] = 0;
        self.data = mem.null<u8>();
        self.len = 0;
        self.cap = 0;
        core.makeStr(data, n, mem.offset(data, -16))
    }

    // str copies the contents.
    fn str(view self) : str unsafe { strFromBytes(self.data, self.len) }

    fn clear(ref self) { self.len = 0; }

    fn byteAt(view self, int i) : u8 unsafe { self.data[core.checkIndex(i, self.len)] }

    // truncate keeps the first n bytes (all of them when n >= len).
    fn truncate(ref self, int n) {
        if n < 0 { panic("StrBuf.truncate: negative length {n}"); }
        if n < self.len { self.len = n; }
    }

    fn rawData(view self) : *u8 { self.data }

    fn drop(ref self) unsafe {
        if !mem.isNull(self.data) { free(mem.offset(self.data, -16)); }
    }

    fn clone(view self) : StrBuf unsafe {
        var b = StrBuf.new();
        ref b.writeBytes(self.data, self.len);
        b
    }
}

// ---------------------------------------------------------------- stdout

struct OutBuf {
    *u8 data;
    int len;
    int cap;
    int tty; // 0 unknown, 1 tty, 2 not a tty
}

fn stdoutState() : *OutBuf unsafe { core.static<OutBuf>("rt.stdout") }
fn stdoutLock() : *u8 unsafe { mem.cast<u8>(core.static<[64]u8>("rt.stdout.lock")) }

// lockStdout takes the stdout lock once the program has more than one
// thread; before that nothing can contend for it.
fn lockStdout() : bool unsafe {
    if core.static<int>("rt.threaded")[0] == 0 { return false; }
    rawLock(stdoutLock());
    true
}

fn unlockStdout(bool locked) unsafe {
    if locked { rawUnlock(stdoutLock()); }
}

fn stdoutWrite(view str s) unsafe {
    let o = stdoutState();
    let locked = lockStdout();
    if o[0].tty == 0 {
        o[0].tty = isatty(1) != 0 ? 1 : 2;
    }
    let n = core.strLen(s);
    if o[0].len + n > o[0].cap {
        flushLocked(o);
        if n > OUT_CAP {
            writeAll(1, core.strData(s), n);
            unlockStdout(locked);
            return;
        }
        if o[0].cap == 0 {
            o[0].data = malloc(OUT_CAP);
            o[0].cap = OUT_CAP;
        }
    }
    memcpy(mem.offset(o[0].data, o[0].len), core.strData(s), n);
    o[0].len += n;
    if o[0].tty == 1 {
        flushLocked(o);
    }
    unlockStdout(locked);
}

fn flushLocked(*OutBuf o) unsafe {
    if o[0].len > 0 {
        writeAll(1, o[0].data, o[0].len);
        o[0].len = 0;
    }
}

fn flushStdout() unsafe {
    let locked = lockStdout();
    flushLocked(stdoutState());
    unlockStdout(locked);
}

// ---------------------------------------------------------------- str methods

impl str {
    fn len(view self) : int { core.strLen(self) }
    fn isEmpty(view self) : bool { core.strLen(self) == 0 }

    // raw pointer to the NUL-terminated bytes (for C interop)
    fn cstr(view self) : *u8 { core.strData(self) }

    fn byteAt(view self, int i) : u8 unsafe { core.strData(self)[core.checkIndex(i, core.strLen(self))] }

    // sub copies bytes [a, b).
    fn sub(view self, int a, int b) : str unsafe {
        let n = core.strLen(self);
        var lo = a < 0 ? 0 : a;
        var hi = b > n ? n : b;
        if hi <= lo { return ""; }
        strFromBytes(mem.offset(core.strData(self), lo), hi - lo)
    }

    fn find(view self, view str needle, int from = 0) : int? unsafe {
        let n = core.strLen(self);
        let m = core.strLen(needle);
        let p = core.strData(self);
        let q = core.strData(needle);
        var i = from < 0 ? 0 : from;
        if m == 0 { return i <= n ? i : null; }
        while i + m <= n {
            if p[i] == q[0] && memcmp(mem.offset(p, i), q, m) == 0 { return i; }
            i += 1;
        }
        null
    }

    fn rfind(view self, view str needle) : int? unsafe {
        let n = core.strLen(self);
        let m = core.strLen(needle);
        if m > n { return null; }
        var i = n - m;
        while i >= 0 {
            if memcmp(mem.offset(core.strData(self), i), core.strData(needle), m) == 0 { return i; }
            i -= 1;
        }
        null
    }

    fn contains(view self, view str needle) : bool { self.find(needle) != null }

    fn startsWith(view self, view str p) : bool unsafe {
        let m = core.strLen(p);
        m <= core.strLen(self) && memcmp(core.strData(self), core.strData(p), m) == 0
    }

    fn endsWith(view self, view str p) : bool unsafe {
        let m = core.strLen(p);
        let n = core.strLen(self);
        m <= n && memcmp(mem.offset(core.strData(self), n - m), core.strData(p), m) == 0
    }

    fn split(view self, view str sep) : List<str> {
        var out = List<str>.new();
        let n = core.strLen(self);
        let m = core.strLen(sep);
        if m == 0 {
            ref out.push(self);
            return out;
        }
        var start = 0;
        loop {
            let at = self.find(sep, start);
            if at == null {
                ref out.push(self.sub(start, n));
                return out;
            }
            ref out.push(self.sub(start, at));
            start = at + m;
        }
    }

    fn lines(view self) : List<str> {
        var out = List<str>.new();
        let n = core.strLen(self);
        var start = 0;
        var i = 0;
        while i < n {
            if self.byteAt(i) == 10 {
                var end = i;
                if end > start && self.byteAt(end - 1) == 13 { end -= 1; }
                ref out.push(self.sub(start, end));
                start = i + 1;
            }
            i += 1;
        }
        if start < n { ref out.push(self.sub(start, n)); }
        out
    }

    fn trimStart(view self) : str {
        let n = core.strLen(self);
        var i = 0;
        while i < n && isSpaceByte(self.byteAt(i)) { i += 1; }
        self.sub(i, n)
    }

    fn trimEnd(view self) : str {
        var n = core.strLen(self);
        while n > 0 && isSpaceByte(self.byteAt(n - 1)) { n -= 1; }
        self.sub(0, n)
    }

    fn trim(view self) : str {
        let n = core.strLen(self);
        var a = 0;
        while a < n && isSpaceByte(self.byteAt(a)) { a += 1; }
        var b = n;
        while b > a && isSpaceByte(self.byteAt(b - 1)) { b -= 1; }
        self.sub(a, b)
    }

    // toUpper and toLower map every character to its uppercase or
    // lowercase by Unicode's case mappings (UnicodeData and SpecialCasing's
    // unconditional ones: "straße" becomes "STRASSE"; no locale or context,
    // so a final sigma lowers to σ). Bytes that are not UTF-8 stay as they
    // are. toAsciiUpper and toAsciiLower change a..z and A..Z only, for
    // protocol tokens.
    fn toUpper(view self) : str unsafe { strCase(self, true) }
    fn toLower(view self) : str unsafe { strCase(self, false) }

    fn toAsciiUpper(view self) : str {
        var b = StrBuf.withCapacity(core.strLen(self));
        var i = 0;
        while i < core.strLen(self) {
            let c = self.byteAt(i);
            ref b.writeByte(c >= 97 && c <= 122 ? c - 32 : c);
            i += 1;
        }
        ref b.take()
    }

    fn toAsciiLower(view self) : str {
        var b = StrBuf.withCapacity(core.strLen(self));
        var i = 0;
        while i < core.strLen(self) {
            let c = self.byteAt(i);
            ref b.writeByte(c >= 65 && c <= 90 ? c + 32 : c);
            i += 1;
        }
        ref b.take()
    }

    fn replace(view self, view str from, view str to) : str unsafe {
        let m = core.strLen(from);
        if m == 0 { return self; }
        let first = self.find(from, 0);
        if first == null { return self; }
        let n = core.strLen(self);
        let p = core.strData(self);
        var b = StrBuf.withCapacity(n);
        var start = 0;
        var pos = first;
        loop {
            ref b.writeBytes(mem.offset(p, start), pos - start);
            ref b.write(to);
            start = pos + m;
            let next = self.find(from, start);
            if next == null {
                ref b.writeBytes(mem.offset(p, start), n - start);
                return ref b.take();
            }
            pos = next;
        }
    }

    fn repeat(view self, int n) : str {
        var b = StrBuf.withCapacity(core.strLen(self) * n);
        var i = 0;
        while i < n {
            ref b.write(self);
            i += 1;
        }
        ref b.take()
    }

    fn concat(view self, view str other) : str {
        var b = StrBuf.withCapacity(core.strLen(self) + core.strLen(other));
        ref b.write(self);
        ref b.write(other);
        ref b.take()
    }

    fn chars(view self) : StrChars { StrChars { s: self, i: 0 } }

    fn charCount(view self) : int {
        var n = 0;
        for c in self.chars() { n += 1; }
        n
    }

    // bytes copies the text's UTF-8 bytes into a new list (one memcpy).
    fn bytes(view self) : List<u8> unsafe {
        let n = core.strLen(self);
        if n == 0 { return List<u8>(); }
        let p = mem.alloc<u8>(n);
        core.memcpy(p, core.strData(self), n);
        List<u8>.fromRaw(p, n, n)
    }

    fn parseInt(view self) : int ! ParseError unsafe {
        let t = self.trim();
        if t.isEmpty() { return ParseError.Empty; }
        let n = core.strLen(t);
        var i = 0;
        var neg = false;
        if t.byteAt(0) == 45 { neg = true; i = 1; } else if t.byteAt(0) == 43 { i = 1; }
        if i >= n { return ParseError.Invalid(self); }
        var base = 10;
        if i + 1 < n && t.byteAt(i) == 48 && (t.byteAt(i + 1) == 120 || t.byteAt(i + 1) == 88) { base = 16; i += 2; }
        else if i + 1 < n && t.byteAt(i) == 48 && (t.byteAt(i + 1) == 98 || t.byteAt(i + 1) == 66) { base = 2; i += 2; }
        // the magnitude, which must fit: up to int's maximum (its minimum
        // when negative) in decimal, and 64 bits in hex and binary, which
        // write bit patterns ("0xFFFFFFFFFFFFFFFF" is -1)
        var u64 v = 0;
        let u64 limit = if base != 10 { 18446744073709551615 } else if neg { 9223372036854775808 } else { 9223372036854775807 };
        let u64 ub = u64(base);
        var any = false;
        while i < n {
            let c = int(t.byteAt(i));
            var d = -1;
            if c >= 48 && c <= 57 { d = c - 48; }
            else if c >= 97 && c <= 102 { d = c - 87; }
            else if c >= 65 && c <= 70 { d = c - 55; }
            else if c == 95 { i += 1; continue; }
            if d < 0 || d >= base { return ParseError.Invalid(self); }
            let u64 ud = u64(d);
            if v > (limit - ud) / ub { return ParseError.Invalid(self); }
            v = v * ub + ud;
            any = true;
            i += 1;
        }
        if !any { return ParseError.Invalid(self); }
        let r = core.bitcast<int>(v);
        neg ? 0 - r : r
    }

    fn parseFloat(view self) : f64 ! ParseError unsafe {
        let t = self.trim();
        if t.isEmpty() { return ParseError.Empty; }
        // plain decimals without strtod (fmt.bi's parseF64); the rest
        // (hex floats, inf, nan) and the rare undecided value with it
        var f64 fast = 0.0;
        if parseF64(core.strData(t), core.strLen(t), ref fast) { return fast; }
        var end = mem.null<u8>();
        let v = strtod(core.strData(t), mem.cast<u8>(mem.addr(end)));
        if core.bitcast<int>(end) != core.bitcast<int>(core.strData(t)) + core.strLen(t) {
            return ParseError.Invalid(self);
        }
        v
    }
}

fn isSpaceByte(u8 c) : bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }

// Iterates the UTF-8 characters of a str.
struct StrChars {
    priv str s;
    priv int i;
}

impl StrChars {
    fn next(ref self) : char? {
        let n = core.strLen(self.s);
        if self.i >= n { return null; }
        let b0 = u32(self.s.byteAt(self.i));
        if b0 < 0x80 {
            self.i += 1;
            return char(b0);
        }
        var need = 0;
        var cp = 0u32;
        if b0 >= 0xF0 { need = 3; cp = b0 & 0x07; }
        else if b0 >= 0xE0 { need = 2; cp = b0 & 0x0F; }
        else if b0 >= 0xC0 { need = 1; cp = b0 & 0x1F; }
        else { self.i += 1; return char(0xFFFD); }
        if self.i + need >= n { self.i = n; return char(0xFFFD); }
        var k = 1;
        while k <= need {
            cp = (cp << 6) | (u32(self.s.byteAt(self.i + k)) & 0x3F);
            k += 1;
        }
        self.i += need + 1;
        char(cp)
    }
}

impl char {
    fn code(self) : int { int(self) }
    fn isDigit(self) : bool { self >= '0' && self <= '9' }
    fn isAlpha(self) : bool { (self >= 'a' && self <= 'z') || (self >= 'A' && self <= 'Z') }
    fn isAlnum(self) : bool { self.isDigit() || self.isAlpha() }
    fn isSpace(self) : bool { self == ' ' || self == '\t' || self == '\n' || self == '\r' }
    fn isUpper(self) : bool { self >= 'A' && self <= 'Z' }
    fn isLower(self) : bool { self >= 'a' && self <= 'z' }

    // toUpper and toLower are the character's simple Unicode case mapping
    // (a character whose mapping is several, as ß's "SS", stays itself:
    // str.toUpper maps those in full); toAsciiUpper and toAsciiLower
    // change a..z and A..Z only.
    fn toUpper(self) : char unsafe {
        let c = int(self);
        if c < 128 { return self.toAsciiUpper(); }
        char(u32(caseRun(c, true)))
    }
    fn toLower(self) : char unsafe {
        let c = int(self);
        if c < 128 { return self.toAsciiLower(); }
        char(u32(caseRun(c, false)))
    }
    fn toAsciiUpper(self) : char { self.isLower() ? char(u32(self) - 32) : self }
    fn toAsciiLower(self) : char { self.isUpper() ? char(u32(self) + 32) : self }

    // isLetter reports a Unicode letter (general category L: Lu Ll Lt Lm
    // Lo), isNumber a Unicode number (N: Nd Nl No), isAlphanumeric either:
    // isAlpha and isDigit are ASCII only.
    fn isLetter(self) : bool {
        let c = int(self);
        if c < 128 { return self.isAlpha(); }
        inRanges(LETTER_RANGES, c)
    }
    fn isNumber(self) : bool {
        let c = int(self);
        if c < 128 { return self.isDigit(); }
        inRanges(NUMBER_RANGES, c)
    }
    fn isAlphanumeric(self) : bool { self.isLetter() || self.isNumber() }

    // isWhitespace reports Unicode's White_Space property (isSpace is the
    // four ASCII ones).
    fn isWhitespace(self) : bool {
        let c = int(self);
        if c <= 32 { return c == 32 || (c >= 9 && c <= 13); }
        c == 0x85 || c == 0xA0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200A) || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000
    }
}

// inRanges binary-searches a table of unicode.bi: records of 12 hex
// digits, the first and last code point of each range, in order.
fn inRanges(view str t, int c) : bool {
    var lo = 0;
    var hi = t.len / 12;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if c < hexField(t, mid * 12) {
            hi = mid;
        } else if c > hexField(t, mid * 12 + 6) {
            lo = mid + 1;
        } else {
            return true;
        }
    }
    false
}

// strCase is str.toUpper (upper) or toLower: ASCII bytes changed in
// place, each other UTF-8 character decoded, mapped (caseChar) and
// encoded again; a byte that does not start a whole UTF-8 character is
// copied as it is.
fn strCase(view str s, bool upper) : str unsafe {
    let n = core.strLen(s);
    let p = core.strData(s);
    var b = StrBuf.withCapacity(n);
    var i = 0;
    while i < n {
        // a run of ASCII
        var j = i;
        if upper {
            while j < n && p[j] < 128 {
                let c = p[j];
                ref b.writeByte(c >= 97 && c <= 122 ? c - 32 : c);
                j += 1;
            }
        } else {
            while j < n && p[j] < 128 {
                let c = p[j];
                ref b.writeByte(c >= 65 && c <= 90 ? c + 32 : c);
                j += 1;
            }
        }
        i = j;
        if i >= n { break; }
        let c = p[i];
        let k = utf8Len(s, i);
        if k == 0 {
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        var cp = int(c) & (k == 2 ? 0x1F : k == 3 ? 0x0F : 0x07);
        for q in 1..k { cp = (cp << 6) | (int(p[i + q]) & 0x3F); }
        caseChar(ref b, cp, upper);
        i += k;
    }
    ref b.take()
}

// The case tables decoded from unicode.bi's text on first use (two
// threads racing here write the same values): per direction, the runs as
// (first, last, stride, delta) and the full mappings as (code point,
// count, three code points).
const CASE_RUNS_MAX = 256;
const CASE_SPECIAL_MAX = 128;

fn caseTables() : *int unsafe {
    let t = mem.cast<int>(core.static<[3328]int>("rt.case"));
    let ready = mem.cast<int>(core.static<[1]int>("rt.caseReady"));
    if core.atomicLoad(ready) == 2 { return t; }
    if !core.atomicCas(ready, 0, 1) {
        while core.atomicLoad(ready) != 2 { sysYield(); }
        return t;
    }
    for d in 0..2 {
        let runs = d == 1 ? UPPER_RUNS : LOWER_RUNS;
        let base = d * 4 * CASE_RUNS_MAX;
        let nr = runs.len / 19;
        if nr > CASE_RUNS_MAX { panic("unicode.bi: {nr} case runs"); }
        t[3320 + d] = nr;
        for r in 0..nr {
            var delta = hexField(runs, r * 19 + 13);
            if delta >= 0x800000 { delta -= 0x1000000; }
            t[base + 4 * r] = hexField(runs, r * 19);
            t[base + 4 * r + 1] = hexField(runs, r * 19 + 6);
            t[base + 4 * r + 2] = hexDigit(runs, r * 19 + 12);
            t[base + 4 * r + 3] = delta;
        }
        let sp = d == 1 ? UPPER_SPECIAL : LOWER_SPECIAL;
        let sbase = 8 * CASE_RUNS_MAX + d * 5 * CASE_SPECIAL_MAX;
        let ns = sp.len / 25;
        if ns > CASE_SPECIAL_MAX { panic("unicode.bi: {ns} special case mappings"); }
        t[3322 + d] = ns;
        for r in 0..ns {
            t[sbase + 5 * r] = hexField(sp, r * 25);
            t[sbase + 5 * r + 1] = hexDigit(sp, r * 25 + 6);
            for q in 0..3 { t[sbase + 5 * r + 2 + q] = hexField(sp, r * 25 + 7 + 6 * q); }
        }
    }
    // code points below U+0800 (two UTF-8 bytes: Latin, Greek, Cyrillic,
    // ...) mapped directly, -1 for a full mapping of several
    let small = caseSmall();
    for d in 0..2 {
        for c in 0..2048 {
            small[d * 2048 + c] = i32.wrap(caseRunIn(t, c, d == 1));
        }
        let sbase = 8 * CASE_RUNS_MAX + d * 5 * CASE_SPECIAL_MAX;
        for r in 0..t[3322 + d] {
            let c = t[sbase + 5 * r];
            if c < 2048 { small[d * 2048 + c] = -1; }
        }
    }
    core.atomicStore(ready, 2);
    t
}

fn caseSmall() : *i32 unsafe { mem.cast<i32>(core.static<[4096]i32>("rt.caseSmall")) }

// caseRun maps the code point c by the runs of one direction: the last run
// starting at or before c, if c is in it.
fn caseRun(int c, bool upper) : int unsafe {
    if RT_SMALL { return caseRunText(c, upper); }
    let t = caseTables();
    if c < 2048 {
        let m = int(caseSmall()[(upper ? 2048 : 0) + c]);
        if m >= 0 { return m; }
    }
    caseRunIn(t, c, upper)
}

fn caseRunIn(*int t, int c, bool upper) : int unsafe {
    let base = upper ? 4 * CASE_RUNS_MAX : 0;
    var lo = 0;
    var hi = t[3320 + (upper ? 1 : 0)];
    while lo < hi {
        let mid = (lo + hi) / 2;
        if t[base + 4 * mid] <= c { lo = mid + 1; } else { hi = mid; }
    }
    if lo == 0 { return c; }
    let r = base + 4 * (lo - 1);
    if c > t[r + 1] || (c - t[r]) % t[r + 2] != 0 { return c; }
    c + t[r + 3]
}

// caseChar writes the code point c mapped in full: by its special
// mapping if it has one, else by its runs.
fn caseChar(ref StrBuf b, int c, bool upper) unsafe {
    if RT_SMALL {
        caseCharText(ref b, c, upper);
        return;
    }
    let t = caseTables();
    if c < 2048 {
        let m = int(caseSmall()[(upper ? 2048 : 0) + c]);
        if m >= 0 {
            ref b.writeChar(char(u32(m)));
            return;
        }
    }
    let sbase = 8 * CASE_RUNS_MAX + (upper ? 5 * CASE_SPECIAL_MAX : 0);
    var lo = 0;
    var hi = t[3322 + (upper ? 1 : 0)];
    while lo < hi {
        let mid = (lo + hi) / 2;
        let x = t[sbase + 5 * mid];
        if x == c {
            let r = sbase + 5 * mid;
            for q in 0..t[r + 1] { ref b.writeChar(char(u32(t[r + 2 + q]))); }
            return;
        }
        if x < c { lo = mid + 1; } else { hi = mid; }
    }
    ref b.writeChar(char(u32(caseRun(c, upper))));
}

// caseRunText and caseCharText are caseRun and caseChar without the
// tables, searching unicode.bi's text itself, for a small memory
// (RT_SMALL).
fn caseRunText(int c, bool upper) : int {
    let runs = upper ? UPPER_RUNS : LOWER_RUNS;
    var lo = 0;
    var hi = runs.len / 19;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if hexField(runs, mid * 19) <= c { lo = mid + 1; } else { hi = mid; }
    }
    if lo == 0 { return c; }
    let r = 19 * (lo - 1);
    if c > hexField(runs, r + 6) || (c - hexField(runs, r)) % hexDigit(runs, r + 12) != 0 { return c; }
    let delta = hexField(runs, r + 13);
    c + (delta >= 0x800000 ? delta - 0x1000000 : delta)
}

fn caseCharText(ref StrBuf b, int c, bool upper) {
    let sp = upper ? UPPER_SPECIAL : LOWER_SPECIAL;
    var lo = 0;
    var hi = sp.len / 25;
    while lo < hi {
        let mid = (lo + hi) / 2;
        let x = hexField(sp, mid * 25);
        if x == c {
            for q in 0..hexDigit(sp, mid * 25 + 6) { ref b.writeChar(char(u32(hexField(sp, mid * 25 + 7 + 6 * q)))); }
            return;
        }
        if x < c { lo = mid + 1; } else { hi = mid; }
    }
    ref b.writeChar(char(u32(caseRunText(c, upper))));
}

// smallMemory tells std's other modules of RT_SMALL.
fn smallMemory() : bool { RT_SMALL }

// utf8Len is the length of the well-formed UTF-8 character at s[i] (a
// byte 0x80 or more), or 0 if there is none there.
fn utf8Len(view str s, int i) : int {
    let n = core.strLen(s);
    let c = int(s.byteAt(i));
    let k = c >= 0xF0 && c <= 0xF4 ? 4 : c >= 0xE0 && c < 0xF0 ? 3 : c >= 0xC2 && c < 0xE0 ? 2 : 0;
    if k == 0 || i + k > n { return 0; }
    for j in 1..k {
        if int(s.byteAt(i + j)) & 0xC0 != 0x80 { return 0; }
    }
    let b1 = int(s.byteAt(i + 1));
    // overlong forms, surrogates and code points past U+10FFFF
    if (c == 0xE0 && b1 < 0xA0) || (c == 0xED && b1 >= 0xA0) || (c == 0xF0 && b1 < 0x90) || (c == 0xF4 && b1 >= 0x90) { return 0; }
    k
}

fn hexDigit(view str t, int at) : int {
    let b = int(t.byteAt(at));
    b <= 57 ? b - 48 : b - 87
}

fn hexField(view str t, int at) : int {
    var v = 0;
    var i = 0;
    while i < 6 {
        let b = int(t.byteAt(at + i));
        v = v * 16 + (b <= 57 ? b - 48 : b - 87);
        i += 1;
    }
    v
}
