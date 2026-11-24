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

    fn writeRepeat(ref self, u8 b, int n) {
        var i = 0;
        while i < n {
            ref self.writeByte(b);
            i += 1;
        }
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
        if n > 65536 {
            writeAll(1, core.strData(s), n);
            unlockStdout(locked);
            return;
        }
        if o[0].cap == 0 {
            o[0].data = malloc(65536);
            o[0].cap = 65536;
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
        if m == 0 { return from <= n ? from : null; }
        var i = from < 0 ? 0 : from;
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

    fn toUpper(view self) : str {
        var b = StrBuf.withCapacity(core.strLen(self));
        var i = 0;
        while i < core.strLen(self) {
            let c = self.byteAt(i);
            ref b.writeByte(c >= 97 && c <= 122 ? c - 32 : c);
            i += 1;
        }
        ref b.take()
    }

    fn toLower(view self) : str {
        var b = StrBuf.withCapacity(core.strLen(self));
        var i = 0;
        while i < core.strLen(self) {
            let c = self.byteAt(i);
            ref b.writeByte(c >= 65 && c <= 90 ? c + 32 : c);
            i += 1;
        }
        ref b.take()
    }

    fn replace(view self, view str from, view str to) : str {
        if core.strLen(from) == 0 { return self; }
        var b = StrBuf.new();
        var start = 0;
        loop {
            let at = self.find(from, start);
            if at == null {
                ref b.write(self.sub(start, core.strLen(self)));
                return ref b.take();
            }
            ref b.write(self.sub(start, at));
            ref b.write(to);
            start = at + core.strLen(from);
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
    fn toUpper(self) : char { self.isLower() ? char(u32(self) - 32) : self }
    fn toLower(self) : char { self.isUpper() ? char(u32(self) + 32) : self }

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
