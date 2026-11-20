// uuid: UUIDs (RFC 9562). Version 4 is random; version 7 starts with the
// Unix time in milliseconds, so newer ones sort after older ones, which
// keeps database indexes compact.
//
//   let id = uuid.v7();
//   print("{id}");                       // 019372a0-7c4e-7b3d-9f1a-3c5e2d8b4a61
//   let back = uuid.parse(id.str())?;    // also braces, urn:uuid: and bare hex
//   let same = back == id;
//
// Both take their random bits from the OS (crypto.randomBytes) and panic
// if it has none, which no supported OS does.

import std.crypto;

// Uuid is 16 bytes, compared, hashed and ordered bytewise.
struct Uuid {
    priv [16]u8 b;

    // fromBytes makes a Uuid of exactly 16 bytes.
    fn fromBytes(view List<u8> bytes) : Uuid ! ParseError {
        if bytes.len != 16 { return ParseError.Invalid("{bytes.len} bytes, not 16"); }
        var [16]u8 b;
        for i in 0..16 { b[i] = bytes[i]; }
        Uuid { b: b }
    }

    fn bytes(view self) : List<u8> {
        var out = List<u8>.withCapacity(16);
        for i in 0..16 { ref out.push(self.b[i]); }
        out
    }

    // version is the version field: 4 or 7 for the ones made here, 0 for nil.
    fn version(view self) : int { int(self.b[6] >> 4) }

    fn isNil(view self) : bool {
        var u8 acc = 0;
        for i in 0..16 { acc = acc | self.b[i]; }
        acc == 0
    }

    // unixMillis is a version 7 UUID's timestamp, or null for other versions.
    fn unixMillis(view self) : int? {
        if self.version() != 7 { return null; }
        var t = 0;
        for i in 0..6 { t = (t << 8) | int(self.b[i]); }
        t
    }

    // str is the canonical form: 36 characters, lowercase, with hyphens.
    fn str(view self) : str {
        var b = StrBuf.withCapacity(36);
        self.writeTo(ref b, false);
        ref b.take()
    }

    // format writes the canonical form; {id:X} writes it in uppercase.
    fn format(view self, ref StrBuf b, str spec) { self.writeTo(ref b, spec == "X"); }

    fn opCmp(self, Uuid o) : int {
        for i in 0..16 {
            if self.b[i] != o.b[i] { return self.b[i] < o.b[i] ? -1 : 1; }
        }
        0
    }

    priv fn writeTo(view self, ref StrBuf b, bool upper) {
        let digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
        for i in 0..16 {
            if i == 4 || i == 6 || i == 8 || i == 10 { ref b.writeByte(45); }
            ref b.writeByte(digits.byteAt(int(self.b[i] >> 4)));
            ref b.writeByte(digits.byteAt(int(self.b[i] & 15)));
        }
    }
}

// nil is the all-zero UUID.
fn nil() : Uuid {
    var [16]u8 b;
    Uuid { b: b }
}

// max is the all-ones UUID.
fn max() : Uuid {
    var [16]u8 b;
    for i in 0..16 { b[i] = 255; }
    Uuid { b: b }
}

fn randomInto(ref [16]u8 b) unsafe {
    if !crypto.osRandom(mem.cast<u8>(mem.addr(b)), 16) { panic("uuid: the OS random generator failed"); }
}

// v4 makes a random UUID: 122 random bits.
fn v4() : Uuid {
    var [16]u8 b;
    unsafe { randomInto(ref b); }
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    Uuid { b: b }
}

// v7 makes a time-ordered UUID: 48 bits of Unix milliseconds, then 12
// bits that order UUIDs made in the same millisecond by this process
// (RFC 9562 §6.2, method 1, seeded randomly), then 62 random bits. Each
// is greater than the one before it from this process, even when the
// clock steps back.
fn v7() : Uuid unsafe {
    var [16]u8 b;
    randomInto(ref b);
    // last is (milliseconds << 12) | counter of the newest UUID made
    let last = mem.cast<int>(core.static<[1]int>("uuid.v7.last"));
    let seed = ((int(b[6]) << 8) | int(b[7])) & 0x7ff;   // leaves room to count up
    let start = ((core.unixNanos() / 1000000) << 12) | seed;
    var t = 0;
    loop {
        let old = core.atomicLoad(last);
        t = start > old ? start : old + 1;
        if core.atomicCas(last, old, t) { break; }
    }
    let ms = t >> 12;
    for i in 0..6 { b[i] = u8.wrap(ms >> ((5 - i) * 8)); }
    b[6] = u8.wrap(0x70 | ((t >> 8) & 0x0f));
    b[7] = u8.wrap(t);
    b[8] = (b[8] & 0x3f) | 0x80;
    Uuid { b: b }
}

// parse reads a UUID as 32 hex digits in either case: with hyphens
// (8-4-4-4-12), without, in braces, or after urn:uuid:.
fn parse(str text) : Uuid ! ParseError {
    var s = text;
    if s.len() == 45 && s.sub(0, 9).toLower() == "urn:uuid:" {
        s = s.sub(9, 45);
    } else if s.len() == 38 && s.byteAt(0) == 123 && s.byteAt(37) == 125 {
        s = s.sub(1, 37);
    }
    let hyphens = s.len() == 36;
    if !hyphens && s.len() != 32 { return ParseError.Invalid(text); }
    var [16]u8 b;
    var at = 0;
    for i in 0..16 {
        if hyphens && (i == 4 || i == 6 || i == 8 || i == 10) {
            if s.byteAt(at) != 45 { return ParseError.Invalid(text); }
            at += 1;
        }
        let hi = hexDigit(s.byteAt(at));
        let lo = hexDigit(s.byteAt(at + 1));
        if hi < 0 || lo < 0 { return ParseError.Invalid(text); }
        b[i] = u8.wrap((hi << 4) | lo);
        at += 2;
    }
    Uuid { b: b }
}

fn hexDigit(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}
