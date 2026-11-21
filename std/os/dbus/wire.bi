// The wire format (the D-Bus specification's "Marshaling" section):
// values are written at their natural alignment counted from the start
// of the message, in the byte order the message's first byte names ('l'
// little-endian, 'B' big-endian). This side always writes little-endian
// and reads both.
//
//   y byte         1   b boolean (u32 0 or 1)   4   n/q int16/uint16  2
//   i/u int32      4   x/t int64/uint64         8   d double          8
//   h unix fd      4   (an index into the fds sent with the message)
//   s/o string, object path: u32 length, bytes, NUL                   4
//   g signature: u8 length, bytes, NUL                                1
//   a array: u32 byte length, padding to the element's alignment, elements  4
//   ( struct, { dict entry: padded to 8, then the fields               8
//   v variant: a signature, then one value of that type                1
//
// marshal and unmarshal turn a body (a list of values) into bytes and
// back, without a message around it; Message.encode and decodeMessage
// (message.bi) do whole messages.

const T_BYTE = 121;        // y
const T_BOOL = 98;         // b
const T_INT16 = 110;       // n
const T_UINT16 = 113;      // q
const T_INT32 = 105;       // i
const T_UINT32 = 117;      // u
const T_INT64 = 120;       // x
const T_UINT64 = 116;      // t
const T_DOUBLE = 100;      // d
const T_STRING = 115;      // s
const T_PATH = 111;        // o
const T_SIG = 103;         // g
const T_FD = 104;          // h
const T_ARRAY = 97;        // a
const T_VARIANT = 118;     // v
const T_STRUCT = 40;       // (
const T_STRUCT_END = 41;   // )
const T_DICT = 123;        // {
const T_DICT_END = 125;    // }

const MAX_ARRAY = 67108864;     // 64 MiB, the longest array
const MAX_MESSAGE = 134217728;  // 128 MiB, the longest message
const MAX_DEPTH = 32;           // arrays, and structs, nested at most this deep
const MAX_SIG = 255;

// ---------------------------------------------------------------- signatures

fn isBasic(u8 c) : bool {
    c == T_BYTE || c == T_BOOL || c == T_INT16 || c == T_UINT16 || c == T_INT32 || c == T_UINT32 ||
        c == T_INT64 || c == T_UINT64 || c == T_DOUBLE || c == T_STRING || c == T_PATH || c == T_SIG || c == T_FD
}

// alignOf is the alignment of values whose signature starts with c.
fn alignOf(u8 c) : int {
    if c == T_BYTE || c == T_SIG || c == T_VARIANT { return 1; }
    if c == T_INT16 || c == T_UINT16 { return 2; }
    if c == T_INT64 || c == T_UINT64 || c == T_DOUBLE || c == T_STRUCT || c == T_DICT { return 8; }
    4
}

// typeEnd is the index just past the single complete type that starts at
// sig[i], or -1 when there is none there. arrays and structs count the
// containers it is already inside, for the nesting limits.
fn typeEnd(*u8 sig, int n, int i, int arrays, int structs) : int unsafe {
    if i >= n { return -1; }
    let c = sig[i];
    if isBasic(c) || c == T_VARIANT { return i + 1; }
    if c == T_ARRAY {
        if arrays >= MAX_DEPTH || i + 1 >= n { return -1; }
        if sig[i + 1] == T_DICT {
            // a{kv}: a basic key, one value
            if i + 2 >= n || !isBasic(sig[i + 2]) || structs >= MAX_DEPTH { return -1; }
            let v = typeEnd(sig, n, i + 3, arrays + 1, structs + 1);
            if v < 0 || v >= n || sig[v] != T_DICT_END { return -1; }
            return v + 1;
        }
        return typeEnd(sig, n, i + 1, arrays + 1, structs);
    }
    if c == T_STRUCT {
        if structs >= MAX_DEPTH { return -1; }
        var j = i + 1;
        if j < n && sig[j] == T_STRUCT_END { return -1; } // () is not a type
        while j < n && sig[j] != T_STRUCT_END {
            j = typeEnd(sig, n, j, arrays, structs + 1);
            if j < 0 { return -1; }
        }
        if j >= n { return -1; }
        return j + 1;
    }
    -1
}

// sigEnd is typeEnd on a str.
fn sigEnd(view str sig, int i) : int unsafe { typeEnd(sig.cstr(), sig.len, i, 0, 0) }

// validSignature says whether sig is a signature: any number of complete
// types, at most 255 bytes, nesting within the limits.
fn validSignature(view str sig) : bool {
    if sig.len > MAX_SIG { return false; }
    var i = 0;
    while i < sig.len {
        i = sigEnd(sig, i);
        if i < 0 { return false; }
    }
    true
}

// isSingleType says whether sig is exactly one complete type, as a
// variant's signature must be.
fn isSingleType(view str sig) : bool { sig.len > 0 && sig.len <= MAX_SIG && sigEnd(sig, 0) == sig.len }

// splitSignature splits a signature into its complete types ("sa{sv}u"
// into "s", "a{sv}", "u"), or returns null when it is not valid.
fn splitSignature(view str sig) : List<str>? {
    if !validSignature(sig) { return null; }
    var out = List<str>();
    var i = 0;
    while i < sig.len {
        let e = sigEnd(sig, i);
        ref out.push(sig.sub(i, e));
        i = e;
    }
    out
}

// ---------------------------------------------------------------- names

fn isAlpha(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
fn isDigit(u8 c) : bool { c >= 48 && c <= 57 }

// validObjectPath: "/" or "/" followed by slash-separated elements of
// [A-Za-z0-9_], none empty, no trailing slash.
fn validObjectPath(view str p) : bool unsafe {
    let n = p.len;
    if n == 0 || p.byteAt(0) != 47 { return false; }
    if n == 1 { return true; }
    let s = p.cstr();
    var prevSlash = true;
    var i = 1;
    while i < n {
        let c = s[i];
        if c == 47 {
            if prevSlash { return false; }
            prevSlash = true;
        } else if isAlpha(c) || isDigit(c) {
            prevSlash = false;
        } else {
            return false;
        }
        i += 1;
    }
    !prevSlash
}

// validInterface: two or more dot-separated elements of [A-Za-z0-9_], none
// starting with a digit, at most 255 bytes. Error names follow the same rules.
fn validInterface(view str name) : bool { dottedName(name, false, false) }

fn validErrorName(view str name) : bool { dottedName(name, false, false) }

// validMember: one element of [A-Za-z0-9_], not starting with a digit.
fn validMember(view str name) : bool unsafe {
    let n = name.len;
    if n == 0 || n > 255 || isDigit(name.byteAt(0)) { return false; }
    let s = name.cstr();
    var i = 0;
    while i < n {
        if !isAlpha(s[i]) && !isDigit(s[i]) { return false; }
        i += 1;
    }
    true
}

// validBusName: a unique name (":1.42") or a well-known name
// ("org.freedesktop.DBus"); elements may hold '-' too.
fn validBusName(view str name) : bool {
    if name.len > 0 && name.byteAt(0) == 58 { return dottedName(name.sub(1, name.len), true, true); }
    dottedName(name, true, false)
}

fn dottedName(view str name, bool dash, bool digitsFirst) : bool unsafe {
    let n = name.len;
    if n == 0 || n > 255 { return false; }
    let s = name.cstr();
    var elems = 1;
    var start = true;
    var i = 0;
    while i < n {
        let c = s[i];
        if c == 46 {
            if start { return false; }
            elems += 1;
            start = true;
        } else if isAlpha(c) || (dash && c == 45) {
            start = false;
        } else if isDigit(c) {
            if start && !digitsFirst { return false; }
            start = false;
        } else {
            return false;
        }
        i += 1;
    }
    !start && elems >= 2
}

// validUtf8 says whether n bytes at p are well-formed UTF-8 with no NUL
// (strings on the wire may not hold one).
fn validUtf8(*u8 p, int n) : bool unsafe {
    var i = 0;
    while i < n {
        let c = p[i];
        if c < 0x80 {
            if c == 0 { return false; }
            i += 1;
            continue;
        }
        let k = utf8Len(p, i, n);
        if k == 0 { return false; }
        i += k;
    }
    true
}

fn isCont(u8 c) : bool { (c & 0xC0) == 0x80 }

// utf8Len is the length of the well-formed sequence at p[i], or 0
// (overlong forms, surrogates and code points past U+10FFFF are not).
fn utf8Len(*u8 p, int i, int n) : int unsafe {
    let c = p[i];
    if c < 0xC2 { return 0; }
    if c < 0xE0 {
        if i + 1 < n && isCont(p[i + 1]) { return 2; }
        return 0;
    }
    if c < 0xF0 {
        if i + 2 >= n { return 0; }
        let c1 = p[i + 1];
        if c == 0xE0 && c1 < 0xA0 { return 0; }
        if c == 0xED && c1 > 0x9F { return 0; }
        if isCont(c1) && isCont(p[i + 2]) { return 3; }
        return 0;
    }
    if c < 0xF5 {
        if i + 3 >= n { return 0; }
        let c1 = p[i + 1];
        if c == 0xF0 && c1 < 0x90 { return 0; }
        if c == 0xF4 && c1 > 0x8F { return 0; }
        if isCont(c1) && isCont(p[i + 2]) && isCont(p[i + 3]) { return 4; }
        return 0;
    }
    0
}

// ---------------------------------------------------------------- writing

// Encoder writes values little-endian into buf, aligning from the start
// of buf (the start of the message). Fd values are collected in fds and
// written as their index there.
struct Encoder {
    StrBuf buf;
    List<i32> fds;

    fn new() : Encoder { Encoder { buf: StrBuf.new(), fds: List<i32>() } }

    fn pad(ref self, int a) {
        let r = self.buf.len() & (a - 1);
        if r != 0 { ref self.buf.writeRepeat(0, a - r); }
    }

    fn u8(ref self, u8 v) { ref self.buf.writeByte(v); }

    fn u16(ref self, u16 v) unsafe {
        ref self.pad(2);
        var x = v;
        ref self.buf.writeBytes(mem.cast<u8>(mem.addr(x)), 2);
    }

    fn u32(ref self, u32 v) unsafe {
        ref self.pad(4);
        var x = v;
        ref self.buf.writeBytes(mem.cast<u8>(mem.addr(x)), 4);
    }

    fn u64(ref self, u64 v) unsafe {
        ref self.pad(8);
        var x = v;
        ref self.buf.writeBytes(mem.cast<u8>(mem.addr(x)), 8);
    }

    // patch32 overwrites the u32 at offset at (a length written before
    // what it measures).
    fn patch32(ref self, int at, u32 v) unsafe { mem.cast<u32>(mem.offset(self.buf.rawData(), at))[0] = v; }

    fn string(ref self, view str s) unsafe {
        ref self.u32(u32.wrap(s.len));
        ref self.buf.writeBytes(s.cstr(), s.len);
        ref self.buf.writeByte(0);
    }

    fn signature(ref self, view str s) unsafe {
        ref self.buf.writeByte(u8.wrap(s.len));
        ref self.buf.writeBytes(s.cstr(), s.len);
        ref self.buf.writeByte(0);
    }

    // value writes v as the complete type at sig[i] and returns the index
    // just past that type, or a Marshal error when v doesn't have it.
    fn value(ref self, view Value v, view str sig, int i) : int ! DbusError unsafe {
        if i >= sig.len { return mismatch(v, sig, i); }
        let c = sig.byteAt(i);
        match v {
            Byte(x) => {
                if c != T_BYTE { return mismatch(v, sig, i); }
                ref self.buf.writeByte(x);
            },
            Bool(x) => {
                if c != T_BOOL { return mismatch(v, sig, i); }
                ref self.u32(x ? 1 : 0);
            },
            Int16(x) => {
                if c != T_INT16 { return mismatch(v, sig, i); }
                ref self.u16(u16.wrap(x));
            },
            Uint16(x) => {
                if c != T_UINT16 { return mismatch(v, sig, i); }
                ref self.u16(x);
            },
            Int32(x) => {
                if c != T_INT32 { return mismatch(v, sig, i); }
                ref self.u32(u32.wrap(x));
            },
            Uint32(x) => {
                if c != T_UINT32 { return mismatch(v, sig, i); }
                ref self.u32(x);
            },
            Int64(x) => {
                if c != T_INT64 { return mismatch(v, sig, i); }
                ref self.u64(u64.wrap(x));
            },
            Uint64(x) => {
                if c != T_UINT64 { return mismatch(v, sig, i); }
                ref self.u64(x);
            },
            Double(x) => {
                if c != T_DOUBLE { return mismatch(v, sig, i); }
                ref self.u64(core.bitcast<u64>(x));
            },
            Str(s) => {
                if c != T_STRING { return mismatch(v, sig, i); }
                if !validUtf8(s.cstr(), s.len) { return DbusError.Marshal("string is not UTF-8 or holds a NUL byte"); }
                ref self.string(s);
            },
            ObjectPath(s) => {
                if c != T_PATH { return mismatch(v, sig, i); }
                if !validObjectPath(s) { return DbusError.Marshal("bad object path '{s}'"); }
                ref self.string(s);
            },
            Signature(s) => {
                if c != T_SIG { return mismatch(v, sig, i); }
                if !validSignature(s) { return DbusError.Marshal("bad signature '{s}'"); }
                ref self.signature(s);
            },
            Fd(f) => {
                if c != T_FD { return mismatch(v, sig, i); }
                ref self.u32(u32.wrap(self.fds.len));
                ref self.fds.push(f);
            },
            Bytes(d) => {
                if c != T_ARRAY || i + 1 >= sig.len || sig.byteAt(i + 1) != T_BYTE { return mismatch(v, sig, i); }
                if d.len > MAX_ARRAY { return DbusError.Marshal("array longer than 64 MiB"); }
                ref self.u32(u32.wrap(d.len));
                ref self.buf.writeBytes(mem.cast<u8>(d.asSlice().data()), d.len);
                return i + 2;
            },
            Array(elem, items) => {
                if c != T_ARRAY { return mismatch(v, sig, i); }
                let end = sigEnd(sig, i);
                if end < 0 { return DbusError.Marshal("bad signature '{sig}'"); }
                ref self.u32(0);
                let at = self.buf.len() - 4;
                ref self.pad(alignOf(sig.byteAt(i + 1)));
                let start = self.buf.len();
                for x in items { ref self.value(x, sig, i + 1)?; }
                let n = self.buf.len() - start;
                if n > MAX_ARRAY { return DbusError.Marshal("array longer than 64 MiB"); }
                ref self.patch32(at, u32.wrap(n));
                return end;
            },
            Dict(k, vs, es) => {
                if c != T_ARRAY || i + 2 >= sig.len || sig.byteAt(i + 1) != T_DICT { return mismatch(v, sig, i); }
                let end = sigEnd(sig, i);
                if end < 0 { return DbusError.Marshal("bad signature '{sig}'"); }
                ref self.u32(0);
                let at = self.buf.len() - 4;
                ref self.pad(8);
                let start = self.buf.len();
                for e in es {
                    ref self.pad(8);
                    let j = ref self.value(e.key, sig, i + 2)?;
                    ref self.value(e.value, sig, j)?;
                }
                let n = self.buf.len() - start;
                if n > MAX_ARRAY { return DbusError.Marshal("array longer than 64 MiB"); }
                ref self.patch32(at, u32.wrap(n));
                return end;
            },
            Struct(fields) => {
                if c != T_STRUCT || fields.len == 0 { return mismatch(v, sig, i); }
                ref self.pad(8);
                var j = i + 1;
                for f in fields { j = ref self.value(f, sig, j)?; }
                if j >= sig.len || sig.byteAt(j) != T_STRUCT_END { return mismatch(v, sig, i); }
                return j + 1;
            },
            Variant(b) => {
                if c != T_VARIANT { return mismatch(v, sig, i); }
                let s = b.value.sig();
                if !isSingleType(s) { return DbusError.Marshal("bad variant signature '{s}'"); }
                ref self.signature(s);
                ref self.value(b.value, s, 0)?;
            },
        }
        i + 1
    }
}

fn mismatch(view Value v, view str sig, int i) : DbusError {
    DbusError.Marshal("a {v.sig()} value where signature '{sig}' wants '{i < sig.len ? sig.sub(i, i + 1) : ""}' at {i}")
}

// bodySignature is the signature of a list of values.
fn bodySignature(view List<Value> values) : str {
    var b = StrBuf.new();
    for v in values { v.sigInto(ref b); }
    ref b.take()
}

// marshal writes values one after another, little-endian, as a message
// body: the bytes, and the file descriptors that go beside them.
fn marshal(view List<Value> values) : (List<u8>, List<i32>) ! DbusError unsafe {
    let sig = bodySignature(values);
    if !validSignature(sig) { return DbusError.Marshal("body signature '{sig}' is too long or too deep"); }
    var e = Encoder.new();
    var i = 0;
    for v in values { i = ref e.value(v, sig, i)?; }
    (bytesFrom(e.buf.rawData(), e.buf.len()), e.fds)
}

// ---------------------------------------------------------------- reading

// Decoder reads values from n bytes at p, aligning from p, in either byte
// order. Fd values are looked up in fds by their index.
struct Decoder {
    *u8 p;
    int n;
    int pos;
    bool big;
    List<i32> fds;
    int variants;     // variants nested around the current value

    fn at(*u8 p, int n, bool big) : Decoder { Decoder { p: p, n: n, pos: 0, big: big, fds: List<i32>(), variants: 0 } }

    fn align(ref self, int a) : void ! DbusError unsafe {
        let r = self.pos & (a - 1);
        if r == 0 { return; }
        let to = self.pos + a - r;
        if to > self.n { return truncated(); }
        while self.pos < to {
            if self.p[self.pos] != 0 { return DbusError.Protocol("padding byte is not zero"); }
            self.pos += 1;
        }
    }

    fn need(view self, int k) : void ! DbusError {
        if k > self.n - self.pos { return truncated(); }
    }

    fn u8(ref self) : u8 ! DbusError unsafe {
        self.need(1)?;
        let v = self.p[self.pos];
        self.pos += 1;
        v
    }

    fn u16(ref self) : u16 ! DbusError unsafe {
        ref self.align(2)?;
        self.need(2)?;
        let v = mem.cast<u16>(mem.offset(self.p, self.pos))[0];
        self.pos += 2;
        self.big ? swap16(v) : v
    }

    fn u32(ref self) : u32 ! DbusError unsafe {
        ref self.align(4)?;
        self.need(4)?;
        let v = mem.cast<u32>(mem.offset(self.p, self.pos))[0];
        self.pos += 4;
        self.big ? swap32(v) : v
    }

    fn u64(ref self) : u64 ! DbusError unsafe {
        ref self.align(8)?;
        self.need(8)?;
        let v = mem.cast<u64>(mem.offset(self.p, self.pos))[0];
        self.pos += 8;
        self.big ? swap64(v) : v
    }

    fn string(ref self) : str ! DbusError unsafe {
        let len = int(ref self.u32()?);
        if len > self.n - self.pos - 1 { return truncated(); }
        let s = mem.offset(self.p, self.pos);
        if s[len] != 0 { return DbusError.Protocol("string not followed by NUL"); }
        if !validUtf8(s, len) { return DbusError.Protocol("string is not UTF-8 or holds a NUL byte"); }
        self.pos += len + 1;
        core.strFromBytes(s, len)
    }

    fn signature(ref self) : str ! DbusError unsafe {
        let len = int(ref self.u8()?);
        if len > self.n - self.pos - 1 { return truncated(); }
        let s = mem.offset(self.p, self.pos);
        if s[len] != 0 { return DbusError.Protocol("signature not followed by NUL"); }
        self.pos += len + 1;
        let sig = core.strFromBytes(s, len);
        if !validSignature(sig) { return DbusError.Protocol("bad signature '{sig}'"); }
        sig
    }

    // value reads the complete type at sig[i] and moves i past it. sig
    // must be valid (validSignature).
    fn value(ref self, view str sig, ref int i) : Value ! DbusError unsafe {
        let c = sig.byteAt(i);
        i += 1;
        if c == T_BYTE { return Value.Byte(ref self.u8()?); }
        if c == T_BOOL {
            let b = ref self.u32()?;
            if b > 1 { return DbusError.Protocol("boolean is {b}, not 0 or 1"); }
            return Value.Bool(b == 1);
        }
        if c == T_INT16 { return Value.Int16(i16.wrap(ref self.u16()?)); }
        if c == T_UINT16 { return Value.Uint16(ref self.u16()?); }
        if c == T_INT32 { return Value.Int32(i32.wrap(ref self.u32()?)); }
        if c == T_UINT32 { return Value.Uint32(ref self.u32()?); }
        if c == T_INT64 { return Value.Int64(i64.wrap(ref self.u64()?)); }
        if c == T_UINT64 { return Value.Uint64(ref self.u64()?); }
        if c == T_DOUBLE { return Value.Double(core.bitcast<f64>(ref self.u64()?)); }
        if c == T_STRING { return Value.Str(ref self.string()?); }
        if c == T_PATH {
            let s = ref self.string()?;
            if !validObjectPath(s) { return DbusError.Protocol("bad object path '{s}'"); }
            return Value.ObjectPath(s);
        }
        if c == T_SIG { return Value.Signature(ref self.signature()?); }
        if c == T_FD {
            let k = int(ref self.u32()?);
            if k >= self.fds.len { return DbusError.Protocol("fd index {k} but {self.fds.len} fds came with the message"); }
            return Value.Fd(self.fds[k]);
        }
        if c == T_VARIANT {
            let s = ref self.signature()?;
            if !isSingleType(s) { return DbusError.Protocol("variant signature '{s}' is not one type"); }
            if self.variants >= 64 { return DbusError.Protocol("variants nested too deep"); }
            self.variants += 1;
            var j = 0;
            let inner = ref self.value(s, ref j)?;
            self.variants -= 1;
            return variant(inner);
        }
        if c == T_STRUCT {
            ref self.align(8)?;
            var fields = List<Value>();
            while sig.byteAt(i) != T_STRUCT_END { ref fields.push(ref self.value(sig, ref i)?); }
            i += 1;
            return Value.Struct(fields);
        }
        // an array
        let len = int(ref self.u32()?);
        if len > MAX_ARRAY { return DbusError.Protocol("array of {len} bytes"); }
        let e = sig.byteAt(i);
        ref self.align(alignOf(e))?;
        self.need(len)?;
        let end = self.pos + len;
        if e == T_BYTE {
            i += 1;
            let d = bytesFrom(mem.offset(self.p, self.pos), len);
            self.pos = end;
            return Value.Bytes(d);
        }
        let elemStart = i;
        let elemEnd = sigEnd(sig, i - 1); // where the array's type ends
        if e == T_DICT {
            let keySig = sig.sub(i + 1, i + 2);
            let valSig = sig.sub(i + 2, elemEnd - 1);
            var es = List<Entry>();
            while self.pos < end {
                ref self.align(8)?;
                var j = i + 1;
                let k = ref self.value(sig, ref j)?;
                let v = ref self.value(sig, ref j)?;
                ref es.push(Entry { key: k, value: v });
            }
            if self.pos != end { return DbusError.Protocol("array length doesn't match its elements"); }
            i = elemEnd;
            return Value.Dict(keySig, valSig, es);
        }
        var items = List<Value>();
        while self.pos < end {
            var j = elemStart;
            ref items.push(ref self.value(sig, ref j)?);
        }
        if self.pos != end { return DbusError.Protocol("array length doesn't match its elements"); }
        i = elemEnd;
        Value.Array(sig.sub(elemStart, elemEnd), items)
    }
}

// bytesFrom copies n bytes at p into a new list.
fn bytesFrom(*u8 p, int n) : List<u8> unsafe {
    if n <= 0 { return List<u8>(); }
    let d = mem.alloc<u8>(n);
    core.memcpy(d, p, n);
    List<u8>.fromRaw(d, n, n)
}

fn truncated() : DbusError { DbusError.Protocol("message truncated") }

fn swap16(u16 v) : u16 { (v << 8) | (v >> 8) }

fn swap32(u32 v) : u32 { (v << 24) | ((v & 0xff00) << 8) | ((v >> 8) & 0xff00) | (v >> 24) }

fn swap64(u64 v) : u64 { (u64(swap32(u32.wrap(v))) << 32) | u64(swap32(u32.wrap(v >> 32))) }

// unmarshal reads a body of the given signature from bytes in the byte
// order big says, with the fds that came beside it.
fn unmarshal(view List<u8> bytes, view str sig, bool big = false, List<i32> fds = []) : List<Value> ! DbusError unsafe {
    if !validSignature(sig) { return DbusError.Protocol("bad signature '{sig}'"); }
    var d = Decoder.at(mem.cast<u8>(bytes.asSlice().data()), bytes.len, big);
    d.fds = fds;
    var out = List<Value>();
    var i = 0;
    while i < sig.len { ref out.push(ref d.value(sig, ref i)?); }
    if d.pos != d.n { return DbusError.Protocol("{d.n - d.pos} bytes left after the values"); }
    out
}
