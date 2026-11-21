// der: ASN.1 DER (X.690), the encoding of keys, certificates and
// signatures. Reader walks an encoding; Writer builds one, filling in
// constructed lengths as they close.
//
//   var r = der.Reader.new(bytes);
//   var seq = ref r.readSequence()?;
//   let version = ref seq.readInt()?;
//   var alg = ref seq.readSequence()?;
//   let oid = ref alg.readOid()?;                     // "1.2.840.10045.2.1"
//
//   var w = der.Writer.new();
//   ref w.begin(der.SEQUENCE);
//   ref w.writeInt(1);
//   ref w.writeOid("1.3.101.112");
//   ref w.end();
//   let out = ref w.take();
//
// A Reader keeps its own copy of the bytes, so it may outlive them.
// Reading is strict DER: definite, minimal lengths, minimal integers,
// low tag numbers only (below 31, which is all X.509 and PKCS use).

// Universal tags, and the class and constructed bits.
const BOOLEAN = 0x01;
const INTEGER = 0x02;
const BIT_STRING = 0x03;
const OCTET_STRING = 0x04;
const NULL = 0x05;
const OID = 0x06;
const ENUMERATED = 0x0a;
const UTF8_STRING = 0x0c;
const PRINTABLE_STRING = 0x13;
const T61_STRING = 0x14;
const IA5_STRING = 0x16;
const UTC_TIME = 0x17;
const GENERALIZED_TIME = 0x18;
const BMP_STRING = 0x1e;
const SEQUENCE = 0x30;
const SET = 0x31;
const CONSTRUCTED = 0x20;
const CONTEXT = 0x80;

// explicit is the tag of an explicitly tagged (constructed) context field
// [n]; implicit is a primitive implicitly tagged one.
fn explicit(int n) : int { CONTEXT | CONSTRUCTED | n }
fn implicit(int n) : int { CONTEXT | n }

// DerError says what is wrong and where: offset is from the start of the
// bytes the outermost Reader was made from.
enum DerError {
    Malformed(int offset, str why),
}

impl DerError {
    fn message(view self) : str {
        match self {
            Malformed(o, w) => "der: {w} at byte {o}",
        }
    }
}

// DerBytes is the encoding the readers of one document share.
struct DerBytes {
    List<u8> data;
}

// Element is one tag-length-value read by Reader.read: its tag and where
// its contents lie. It shares the reader's copy of the bytes.
struct Element {
    int tag;
    int offset;             // of the tag byte
    priv Shared<DerBytes> buf;
    priv int bodyStart;
    priv int end;

    // len is the length of the contents.
    fn len(view self) : int { self.end - self.bodyStart }

    // bytes is a copy of the contents.
    fn bytes(view self) : List<u8> { self.buf.data.asSlice().sub(self.bodyStart, self.end).toList() }

    // raw is a copy of the whole encoding, tag and length included (what a
    // certificate's signature covers).
    fn raw(view self) : List<u8> { self.buf.data.asSlice().sub(self.offset, self.end).toList() }

    // reader reads the contents of a constructed element.
    fn reader(view self) : Reader { Reader { buf: self.buf, end: self.end, pos: self.bodyStart } }
}

// Reader reads a DER encoding element by element. It keeps one copy of
// the bytes, shared by the readers and elements made from it.
struct Reader {
    priv Shared<DerBytes> buf;
    priv int end;      // the window this reader reads ends here
    priv int pos;

    fn new(view List<u8> data) : Reader { Reader { buf: new DerBytes { data: data }, end: data.len(), pos: 0 } }

    fn isEmpty(view self) : bool { self.pos >= self.end }

    // remaining is the number of bytes not read yet.
    fn remaining(view self) : int { self.end - self.pos }

    // offset is the position of the next element in the bytes.
    fn offset(view self) : int { self.pos }

    // peekTag is the next element's tag, or -1 at the end.
    fn peekTag(view self) : int {
        if self.pos >= self.end { return -1; }
        int(self.buf.data[self.pos])
    }

    priv fn fail(view self, int at, str why) : DerError { DerError.Malformed(at, why) }

    // read reads the next element, whatever its tag.
    fn read(ref self) : Element ! DerError unsafe {
        let p = self.buf.data.asSlice().data();
        let n = self.end;
        let start = self.pos;
        if start >= n { return self.fail(start, "unexpected end of data"); }
        let tag = int(p[start]);
        if (tag & 0x1f) == 0x1f { return self.fail(start, "high tag numbers are not supported"); }
        if start + 1 >= n { return self.fail(start, "truncated length"); }
        var at = start + 1;
        var len = int(p[at]);
        at += 1;
        if len >= 0x80 {
            let k = len & 0x7f;
            if k == 0 { return self.fail(start, "indefinite length is not DER"); }
            if k > 4 { return self.fail(start, "length too large"); }
            if at + k > n { return self.fail(start, "truncated length"); }
            if p[at] == 0 { return self.fail(start, "length not minimal"); }
            len = 0;
            for i in 0..k { len = (len << 8) | int(p[at + i]); }
            at += k;
            if len < 0x80 { return self.fail(start, "length not minimal"); }
        }
        if len > n - at { return self.fail(start, "element runs past the end"); }
        self.pos = at + len;
        Element { tag: tag, offset: start, buf: self.buf, bodyStart: at, end: at + len }
    }

    // expect reads the next element, which must have the given tag.
    fn expect(ref self, int tag) : Element ! DerError {
        let at = self.pos;
        let got = self.peekTag();
        if got != tag { return self.fail(at, "expected tag {tagName(tag)}, found {tagName(got)}"); }
        ref self.read()
    }

    // readConstructed reads an element with the given tag and returns a
    // reader over its contents.
    fn readConstructed(ref self, int tag) : Reader ! DerError {
        let e = ref self.expect(tag)?;
        e.reader()
    }

    fn readSequence(ref self) : Reader ! DerError { ref self.readConstructed(SEQUENCE) }

    fn readSet(ref self) : Reader ! DerError { ref self.readConstructed(SET) }

    // readOptional reads the next element when it has the given tag (an
    // OPTIONAL or DEFAULT field), and returns null otherwise.
    fn readOptional(ref self, int tag) : Element? ! DerError {
        if self.peekTag() != tag { return null; }
        let e = ref self.read()?;
        e
    }

    // readExplicit reads an explicitly tagged field [n] when present and
    // returns a reader over what it wraps.
    fn readExplicit(ref self, int n) : Reader? ! DerError {
        if self.peekTag() != explicit(n) { return null; }
        let e = ref self.read()?;
        e.reader()
    }

    // body is the contents of e as a pointer and length, valid while e's
    // bytes are alive.
    priv unsafe fn body(view self, view Element e) : *u8 { mem.offset(self.buf.data.asSlice().data(), e.bodyStart) }

    // readUnsigned reads a non-negative INTEGER as its big-endian
    // magnitude, without the sign's leading zero byte (zero is one byte 0).
    fn readUnsigned(ref self) : List<u8> ! DerError unsafe {
        let e = ref self.expect(INTEGER)?;
        let p = self.body(e);
        let n = e.len();
        if n == 0 { return self.fail(e.offset, "empty integer"); }
        if (p[0] & 0x80) != 0 { return self.fail(e.offset, "negative integer"); }
        if n > 1 && p[0] == 0 && (p[1] & 0x80) == 0 { return self.fail(e.offset, "integer not minimal"); }
        if n > 1 && p[0] == 0 { return bytesAt(mem.offset(p, 1), n - 1); }
        bytesAt(p, n)
    }

    // readInt reads an INTEGER that fits in an int.
    fn readInt(ref self) : int ! DerError unsafe {
        let e = ref self.expect(INTEGER)?;
        let p = self.body(e);
        let n = e.len();
        if n == 0 { return self.fail(e.offset, "empty integer"); }
        if n > 8 { return self.fail(e.offset, "integer too large"); }
        if n > 1 && ((p[0] == 0 && (p[1] & 0x80) == 0) || (p[0] == 0xff && (p[1] & 0x80) != 0)) {
            return self.fail(e.offset, "integer not minimal");
        }
        var u64 v = (p[0] & 0x80) != 0 ? 0xffffffffffffffff : 0;
        for i in 0..n { v = (v << 8) | u64(p[i]); }
        i64.wrap(v)
    }

    fn readBool(ref self) : bool ! DerError unsafe {
        let e = ref self.expect(BOOLEAN)?;
        let p = self.body(e);
        if e.len() != 1 || (p[0] != 0 && p[0] != 0xff) { return self.fail(e.offset, "bad boolean"); }
        p[0] == 0xff
    }

    fn readNull(ref self) : void ! DerError {
        let e = ref self.expect(NULL)?;
        if e.len() != 0 { return self.fail(e.offset, "NULL with contents"); }
    }

    fn readOctetString(ref self) : List<u8> ! DerError {
        let e = ref self.expect(OCTET_STRING)?;
        e.bytes()
    }

    // readBitString reads a BIT STRING of whole bytes (no unused bits), as
    // keys and signatures use.
    fn readBitString(ref self) : List<u8> ! DerError unsafe {
        let e = ref self.expect(BIT_STRING)?;
        let p = self.body(e);
        if e.len() == 0 { return self.fail(e.offset, "empty bit string"); }
        if p[0] != 0 { return self.fail(e.offset, "bit string with unused bits"); }
        bytesAt(mem.offset(p, 1), e.len() - 1)
    }

    // readBits reads any BIT STRING: its bytes and how many bits of the
    // last byte are unused (key usage flags have some).
    fn readBits(ref self) : (List<u8>, int) ! DerError unsafe {
        let e = ref self.expect(BIT_STRING)?;
        let p = self.body(e);
        if e.len() == 0 { return self.fail(e.offset, "empty bit string"); }
        let unused = int(p[0]);
        if unused > 7 || (unused > 0 && e.len() == 1) { return self.fail(e.offset, "bad bit string"); }
        (bytesAt(mem.offset(p, 1), e.len() - 1), unused)
    }

    // readOid reads an OBJECT IDENTIFIER in dotted form, "1.2.840.113549".
    fn readOid(ref self) : str ! DerError unsafe {
        let e = ref self.expect(OID)?;
        let s = oidText(self.body(e), e.len());
        if s == null { return self.fail(e.offset, "bad object identifier"); }
        s
    }

    // readString reads any of the string types (UTF8String,
    // PrintableString, IA5String, T61String) as text; BMPString is
    // converted from UTF-16.
    fn readString(ref self) : str ! DerError unsafe {
        let at = self.pos;
        let e = ref self.read()?;
        let t = e.tag;
        if t == BMP_STRING { return bmpText(self.body(e), e.len()); }
        if t != UTF8_STRING && t != PRINTABLE_STRING && t != IA5_STRING && t != T61_STRING {
            return self.fail(at, "expected a string, found {tagName(t)}");
        }
        core.strFromBytes(self.body(e), e.len())
    }

    // skip passes over the next element.
    fn skip(ref self) : void ! DerError { let e = ref self.read()?; }

    // finish fails unless everything has been read.
    fn finish(view self) : void ! DerError {
        if self.pos != self.end { return self.fail(self.pos, "unexpected trailing data"); }
    }
}

fn bytesAt(*u8 p, int n) : List<u8> unsafe { Slice<u8>.fromRaw(p, n).toList() }

// tagName is a tag's ASN.1 name, for error messages.
fn tagName(int tag) : str {
    match tag {
        -1 => "end of data",
        0x01 => "BOOLEAN",
        0x02 => "INTEGER",
        0x03 => "BIT STRING",
        0x04 => "OCTET STRING",
        0x05 => "NULL",
        0x06 => "OBJECT IDENTIFIER",
        0x0c => "UTF8String",
        0x13 => "PrintableString",
        0x16 => "IA5String",
        0x17 => "UTCTime",
        0x18 => "GeneralizedTime",
        0x30 => "SEQUENCE",
        0x31 => "SET",
        _ => (tag & 0xc0) == 0x80 ? "[{tag & 0x1f}]" : "tag {tag}",
    }
}

// oidText is the dotted form of an OBJECT IDENTIFIER's contents, or null
// when they are not a minimal encoding.
fn oidText(*u8 p, int n) : str? unsafe {
    if n == 0 || (p[n - 1] & 0x80) != 0 { return null; }
    var out = StrBuf.new();
    var u64 v = 0;
    var first = true;
    var fresh = true;    // at the start of a subidentifier
    for i in 0..n {
        if fresh && p[i] == 0x80 { return null; }
        if v > 0x00ffffffffffffff { return null; }
        v = (v << 7) | u64(p[i] & 0x7f);
        fresh = (p[i] & 0x80) == 0;
        if fresh {
            if first {
                let a = v < 40 ? 0 : (v < 80 ? 1 : 2);
                ref out.write("{a}.{v - u64(a) * 40}");
                first = false;
            } else {
                ref out.write(".{v}");
            }
            v = 0;
        }
    }
    ref out.take()
}

// oidBytes encodes a dotted OBJECT IDENTIFIER's contents, or null when
// the text is not one.
fn oidBytes(view str oid) : List<u8>? {
    let parts = oid.split(".");
    if parts.len() < 2 { return null; }
    var List<u64> arcs = List<u64>();
    for part in parts {
        if part.len() == 0 || part.len() > 18 { return null; }
        var u64 v = 0;
        for i in 0..part.len() {
            let c = part.byteAt(i);
            if c < 48 || c > 57 { return null; }
            v = v * 10 + u64(c - 48);
        }
        ref arcs.push(v);
    }
    if arcs[0] > 2 || (arcs[0] < 2 && arcs[1] >= 40) { return null; }
    var out = List<u8>();
    for i in 1..arcs.len() {
        // the first two arcs share a subidentifier; each is base 128,
        // most significant group first, continuation bits set
        let v = i == 1 ? arcs[0] * 40 + arcs[1] : arcs[i];
        var [10]u8 tmp;
        var k = 0;
        var x = v;
        loop {
            tmp[k] = u8.wrap(x & 0x7f);
            k += 1;
            x = x >> 7;
            if x == 0 { break; }
        }
        while k > 0 {
            k -= 1;
            ref out.push(k > 0 ? tmp[k] | 0x80 : tmp[k]);
        }
    }
    out
}

// bmpText converts a BMPString (UTF-16, big-endian) to text.
fn bmpText(*u8 p, int n) : str unsafe {
    var out = StrBuf.new();
    var i = 0;
    while i + 1 < n {
        let c = (int(p[i]) << 8) | int(p[i + 1]);
        ref out.writeChar(char(c));
        i += 2;
    }
    ref out.take()
}

// Writer builds a DER encoding. begin opens a constructed element (a
// SEQUENCE, SET or explicit tag) and end closes the innermost one.
struct Writer {
    priv List<u8> out;
    priv List<int> open;   // content starts of the open elements

    fn new() : Writer { Writer { out: List<u8>(), open: List<int>() } }

    fn begin(ref self, int tag) {
        ref self.out.push(u8.wrap(tag));
        ref self.out.push(0);
        ref self.open.push(self.out.len());
    }

    // end closes the innermost open element, writing its length.
    fn end(ref self) unsafe {
        let start = ref self.open.pop() ?? panic("der: Writer.end without begin");
        let len = self.out.len() - start;
        if len < 0x80 {
            self.out[start - 1] = u8.wrap(len);
            return;
        }
        var k = 0;
        var x = len;
        while x > 0 {
            k += 1;
            x = x >> 8;
        }
        // make room for k more length bytes
        for i in 0..k { ref self.out.push(0); }
        let p = self.out.asSlice().data();
        core.memmove(mem.offset(p, start + k), mem.offset(p, start), len);
        p[start - 1] = u8.wrap(0x80 | k);
        for i in 0..k { p[start + i] = u8.wrap(len >> ((k - 1 - i) * 8)); }
    }

    // writeRaw writes one element with the given tag and contents.
    fn writeRaw(ref self, int tag, view List<u8> body) unsafe { ref self.writeRawPtr(tag, body.asSlice().data(), body.len()); }

    unsafe fn writeRawPtr(ref self, int tag, *u8 p, int n) {
        ref self.out.push(u8.wrap(tag));
        if n < 0x80 {
            ref self.out.push(u8.wrap(n));
        } else {
            var k = 0;
            var x = n;
            while x > 0 {
                k += 1;
                x = x >> 8;
            }
            ref self.out.push(u8.wrap(0x80 | k));
            var i = k - 1;
            while i >= 0 {
                ref self.out.push(u8.wrap(n >> (i * 8)));
                i -= 1;
            }
        }
        for i in 0..n { ref self.out.push(p[i]); }
    }

    // writeElement copies an encoded element (or several) as they are.
    fn writeElement(ref self, view List<u8> encoded) { ref self.out.append(encoded); }

    // writeUnsigned writes a non-negative INTEGER from its big-endian
    // magnitude (leading zeros are dropped, and a zero byte is added when
    // the top bit is set).
    fn writeUnsigned(ref self, view List<u8> magnitude) {
        var i = 0;
        while i < magnitude.len() - 1 && magnitude[i] == 0 { i += 1; }
        var body = List<u8>();
        if magnitude.len() == 0 {
            ref body.push(0);
        } else {
            if (magnitude[i] & 0x80) != 0 { ref body.push(0); }
            for j in i..magnitude.len() { ref body.push(magnitude[j]); }
        }
        ref self.writeRaw(INTEGER, body);
    }

    fn writeInt(ref self, int v) {
        var body = List<u8>();
        var k = 8;
        // drop leading bytes that only repeat the sign
        while k > 1 {
            let top = (v >> ((k - 1) * 8)) & 0xff;
            let next = (v >> ((k - 2) * 8)) & 0x80;
            if (top == 0 && next == 0) || (top == 0xff && next != 0) { k -= 1; } else { break; }
        }
        var i = k - 1;
        while i >= 0 {
            ref body.push(u8.wrap(v >> (i * 8)));
            i -= 1;
        }
        ref self.writeRaw(INTEGER, body);
    }

    fn writeBool(ref self, bool v) {
        var body = List<u8>();
        ref body.push(v ? 0xff : 0);
        ref self.writeRaw(BOOLEAN, body);
    }

    fn writeNull(ref self) { ref self.writeRaw(NULL, List<u8>()); }

    fn writeOctetString(ref self, view List<u8> b) { ref self.writeRaw(OCTET_STRING, b); }

    // writeBitString writes whole bytes as a BIT STRING.
    fn writeBitString(ref self, view List<u8> b) {
        var body = List<u8>();
        ref body.push(0);
        ref body.append(b);
        ref self.writeRaw(BIT_STRING, body);
    }

    // writeOid writes a dotted OBJECT IDENTIFIER; it panics on text that
    // is not one, which is a bug in the caller.
    fn writeOid(ref self, view str oid) {
        let b = oidBytes(oid);
        if b == null { panic("der: bad object identifier {oid}"); }
        ref self.writeRaw(OID, b);
    }

    fn writeUtf8(ref self, view str s) { ref self.writeRaw(UTF8_STRING, s.bytes()); }

    fn writePrintable(ref self, view str s) { ref self.writeRaw(PRINTABLE_STRING, s.bytes()); }

    fn len(view self) : int { self.out.len() }

    // bytes is a copy of what has been written; take hands it over.
    fn bytes(view self) : List<u8> { self.out }

    fn take(ref self) : List<u8> {
        if self.open.len() != 0 { panic("der: Writer.take with {self.open.len()} elements open"); }
        let out = self.out;
        self.out = List<u8>();
        out
    }
}
