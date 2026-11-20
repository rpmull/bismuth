// FBX documents: the tree of named records with typed values that both
// FBX encodings hold, read from binary (any version, 32- or 64-bit record
// headers, zlib-compressed arrays) or ASCII files.

import std.io.compression.zlib;

// FbxValue is one value of a record.
enum FbxValue {
    Int(int v),               // Y C I L, and ASCII integers
    Float(f64 v),             // F D, and ASCII decimals
    Str(str v),               // S, and ASCII strings and bare words
    Raw(List<u8> v),          // R
    Ints(List<int> v),        // i l b arrays
    Floats(List<f64> v),      // f d arrays
}

// FbxNode is a record: a name, values and child records.
struct FbxNode {
    str name;
    List<FbxValue> props = List<FbxValue>();
    List<int> children = List<int>();
}

// FbxDoc is a whole file; nodes[0] holds the top-level records.
struct FbxDoc {
    List<FbxNode> nodes = List<FbxNode>();
    int version = 0;
    bool binary = false;
}

impl FbxDoc {
    // child is the first child of n named name.
    fn child(view self, int n, view str name) : int? {
        if n < 0 { return null; }
        for c in self.nodes[n].children {
            if self.nodes[c].name == name { return c; }
        }
        null
    }

    // childrenNamed lists the children of n named name.
    fn childrenNamed(view self, int n, view str name) : List<int> {
        var out = List<int>();
        if n < 0 { return out; }
        for c in self.nodes[n].children {
            if self.nodes[c].name == name { ref out.push(c); }
        }
        out
    }

    fn propCount(view self, int n) : int { self.nodes[n].props.len }

    fn intAt(view self, int n, int i) : int? {
        if n < 0 || i >= self.nodes[n].props.len { return null; }
        match self.nodes[n].props[i] {
            Int(v) => v,
            Float(v) => int(v),
            Str(v) => {
                // bare words: T/Y are true, others false
                if v == "T" || v == "Y" { return 1; }
                if v == "F" || v == "N" { return 0; }
                null
            },
            _ => null,
        }
    }

    fn floatAt(view self, int n, int i) : f64? {
        if n < 0 || i >= self.nodes[n].props.len { return null; }
        match self.nodes[n].props[i] {
            Int(v) => f64(v),
            Float(v) => v,
            _ => null,
        }
    }

    fn strAt(view self, int n, int i) : str? {
        if n < 0 || i >= self.nodes[n].props.len { return null; }
        match self.nodes[n].props[i] {
            Str(v) => v,
            _ => null,
        }
    }

    fn rawAt(view self, int n, int i) : List<u8>? {
        if n < 0 || i >= self.nodes[n].props.len { return null; }
        match self.nodes[n].props[i] {
            Raw(v) => v,
            _ => null,
        }
    }

    // ints is value i of n as integers: an array, or the plain values
    // from i on (old files write arrays as plain lists).
    fn ints(view self, int n, int i = 0) : List<int> {
        var out = List<int>();
        if n < 0 || i >= self.nodes[n].props.len { return out; }
        match self.nodes[n].props[i] {
            Ints(v) => { return v; },
            Floats(v) => {
                for x in v { ref out.push(int(x)); }
                return out;
            },
            _ => { },
        }
        for k in i..self.nodes[n].props.len {
            match self.nodes[n].props[k] {
                Int(v) => { ref out.push(v); },
                Float(v) => { ref out.push(int(v)); },
                _ => { },
            }
        }
        out
    }

    // floats is value i of n as numbers, as ints does.
    fn floats(view self, int n, int i = 0) : List<f64> {
        var out = List<f64>();
        if n < 0 || i >= self.nodes[n].props.len { return out; }
        match self.nodes[n].props[i] {
            Floats(v) => { return v; },
            Ints(v) => {
                for x in v { ref out.push(f64(x)); }
                return out;
            },
            _ => { },
        }
        for k in i..self.nodes[n].props.len {
            match self.nodes[n].props[k] {
                Int(v) => { ref out.push(f64(v)); },
                Float(v) => { ref out.push(v); },
                _ => { },
            }
        }
        out
    }

    // childInts is the integers of the first child of n named name.
    fn childInts(view self, int n, view str name) : List<int> {
        let c = self.child(n, name);
        if c == null { return List<int>(); }
        self.ints(c, 0)
    }

    fn childFloats(view self, int n, view str name) : List<f64> {
        let c = self.child(n, name);
        if c == null { return List<f64>(); }
        self.floats(c, 0)
    }

    fn childStr(view self, int n, view str name) : str? {
        let c = self.child(n, name);
        if c == null { return null; }
        self.strAt(c, 0)
    }

    fn childInt(view self, int n, view str name) : int? {
        let c = self.child(n, name);
        if c == null { return null; }
        self.intAt(c, 0)
    }

    fn childFloat(view self, int n, view str name) : f64? {
        let c = self.child(n, name);
        if c == null { return null; }
        self.floatAt(c, 0)
    }

    fn add(ref self, int parent, str name) : int {
        let i = self.nodes.len;
        ref self.nodes.push(FbxNode { name: name });
        ref self.nodes[parent].children.push(i);
        i
    }
}

// ---------------------------------------------------------------- binary

fn parseFbx(view List<u8> data) : FbxDoc ! ModelError unsafe {
    let p = data.asSlice().data();
    let n = data.len;
    var doc = FbxDoc {};
    ref doc.nodes.push(FbxNode { name: "" });
    if n >= 27 && startsWithBytes(p, n, "Kaydara FBX Binary  ") {
        doc.binary = true;
        doc.version = rdU32(p, 23);
        var pos = 27;
        while pos < n {
            let more = fbxRecord(ref doc, p, n, ref pos, 0)?;
            if !more { break; }
        }
    } else {
        doc.binary = false;
        fbxAscii(ref doc, p, n)?;
        let hdr = doc.child(0, "FBXHeaderExtension");
        if hdr != null { doc.version = doc.childInt(hdr, "FBXVersion") ?? 0; }
    }
    doc
}

fn fbxBad(view str msg) : ModelError { ModelError.BadData("FBX", msg) }

// fbxRecord reads one record at pos into parent; false at a null record
// (the end of a list of children).
fn fbxRecord(ref FbxDoc doc, *u8 p, int n, ref int pos, int parent) : bool ! ModelError unsafe {
    let wide = doc.version >= 7500;
    let hsize = wide ? 25 : 13;
    if pos + hsize > n { return fbxBad("the file ends inside a record header"); }
    var end = 0;
    var count = 0;
    var plen = 0;
    if wide {
        end = rdI64(p, pos);
        count = rdI64(p, pos + 8);
        plen = rdI64(p, pos + 16);
    } else {
        end = rdU32(p, pos);
        count = rdU32(p, pos + 4);
        plen = rdU32(p, pos + 8);
    }
    let nameLen = int(p[pos + hsize - 1]);
    if end == 0 {
        pos += hsize;
        return false;
    }
    if end < pos || end > n { return fbxBad("a record ends at {end}, outside the file"); }
    if pos + hsize + nameLen > n { return fbxBad("the file ends inside a record name"); }
    let name = core.strFromBytes(mem.offset(p, pos + hsize), nameLen);
    let me = ref doc.add(parent, name);
    var q = pos + hsize + nameLen;
    let propEnd = q + plen;
    if propEnd > end { return fbxBad("the values of {name} run past its end"); }
    for k in 0..count {
        if q >= propEnd { return fbxBad("{name} has fewer values than it says"); }
        let v = fbxValue(p, propEnd, ref q, name)?;
        ref doc.nodes[me].props.push(v);
    }
    q = propEnd;
    // children until a null record, or the record's end
    while q < end {
        if end - q == hsize {
            var zero = true;
            for k in 0..hsize { if p[q + k] != 0 { zero = false; } }
            if zero {
                q = end;
                break;
            }
        }
        let more = fbxRecord(ref doc, p, end, ref q, me)?;
        if !more { break; }
    }
    pos = end;
    true
}

fn fbxValue(*u8 p, int end, ref int q, view str owner) : FbxValue ! ModelError unsafe {
    let t = p[q];
    q += 1;
    let left = end - q;
    if t == 89 {                       // Y: i16
        if left < 2 { return fbxBad("{owner}: a value is cut short"); }
        let v = rdU16(p, q);
        q += 2;
        return FbxValue.Int(v >= 32768 ? v - 65536 : v);
    }
    if t == 67 {                       // C: bool or byte
        if left < 1 { return fbxBad("{owner}: a value is cut short"); }
        let v = int(p[q]);
        q += 1;
        return FbxValue.Int(v);
    }
    if t == 73 {                       // I: i32
        if left < 4 { return fbxBad("{owner}: a value is cut short"); }
        let v = rdI32(p, q);
        q += 4;
        return FbxValue.Int(v);
    }
    if t == 76 {                       // L: i64
        if left < 8 { return fbxBad("{owner}: a value is cut short"); }
        let v = rdI64(p, q);
        q += 8;
        return FbxValue.Int(v);
    }
    if t == 70 {                       // F: f32
        if left < 4 { return fbxBad("{owner}: a value is cut short"); }
        let v = rdF32(p, q);
        q += 4;
        return FbxValue.Float(f64(v));
    }
    if t == 68 {                       // D: f64
        if left < 8 { return fbxBad("{owner}: a value is cut short"); }
        let v = rdF64(p, q);
        q += 8;
        return FbxValue.Float(v);
    }
    if t == 83 || t == 82 {            // S: string, R: raw bytes
        if left < 4 { return fbxBad("{owner}: a value is cut short"); }
        let len = rdU32(p, q);
        q += 4;
        if len > end - q { return fbxBad("{owner}: a string runs past its record"); }
        if t == 82 {
            let raw = bytesOf(mem.offset(p, q), len);
            q += len;
            return FbxValue.Raw(raw);
        }
        let s = fbxName(core.strFromBytes(mem.offset(p, q), len));
        q += len;
        return FbxValue.Str(s);
    }
    if t == 102 || t == 100 || t == 108 || t == 105 || t == 98 {    // f d l i b arrays
        if left < 12 { return fbxBad("{owner}: an array header is cut short"); }
        let count = rdU32(p, q);
        let enc = rdU32(p, q + 4);
        let clen = rdU32(p, q + 8);
        q += 12;
        if clen > end - q { return fbxBad("{owner}: an array runs past its record"); }
        let size = t == 98 ? 1 : (t == 102 || t == 105 ? 4 : 8);
        var bytes = bytesOf(mem.offset(p, q), clen);
        q += clen;
        if enc == 1 {
            bytes = match zlib.decompress(bytes) {
                Ok(b) => b,
                Err(e) => { return fbxBad("{owner}: a compressed array does not inflate"); },
            };
        } else if enc != 0 {
            return fbxBad("{owner}: unknown array encoding {enc}");
        }
        if bytes.len < count * size { return fbxBad("{owner}: an array holds {bytes.len} bytes for {count} values"); }
        let b = bytes.asSlice().data();
        if t == 102 || t == 100 {
            var out = List<f64>.withCapacity(count);
            for i in 0..count { ref out.push(t == 102 ? f64(rdF32(b, 4 * i)) : rdF64(b, 8 * i)); }
            return FbxValue.Floats(out);
        }
        var out = List<int>.withCapacity(count);
        for i in 0..count {
            if t == 98 { ref out.push(int(b[i])); }
            else if t == 105 { ref out.push(rdI32(b, 4 * i)); }
            else { ref out.push(rdI64(b, 8 * i)); }
        }
        return FbxValue.Ints(out);
    }
    return fbxBad("{owner}: unknown value type {t}");
}

// bytesOf copies n bytes into a List.
fn bytesOf(*u8 p, int n) : List<u8> unsafe {
    if n <= 0 { return List<u8>(); }
    let d = mem.alloc<u8>(n);
    mem.copy(d, p, n);
    List<u8>.fromRaw(d, n, n)
}

// fbxName turns binary FBX's "Name\0\1Class" into ASCII FBX's
// "Class::Name".
fn fbxName(str s) : str {
    let n = s.len;
    for i in 0..n - 1 {
        if s.byteAt(i) == 0 && s.byteAt(i + 1) == 1 { return "{s.sub(i + 2, n)}::{s.sub(0, i)}"; }
    }
    s
}

// ---------------------------------------------------------------- ASCII

// fbxAscii reads "Name: value, value { children }" records; ";" starts a
// comment; "*N { a: ... }" is an array.
fn fbxAscii(ref FbxDoc doc, *u8 p, int n) : void ! ModelError unsafe {
    var sc = Scan.over(p, n);
    var stack = List<int>();
    ref stack.push(0);
    while true {
        fbxSkip(ref sc);
        if sc.atEnd() { break; }
        let c = sc.peek();
        if c == 125 {                   // }
            sc.i += 1;
            if stack.len <= 1 { return ModelError.Syntax("FBX", sc.line, "unbalanced }"); }
            ref stack.pop();
            continue;
        }
        // a key: letters up to ':'
        let start = sc.i;
        while sc.i < n && p[sc.i] != 58 && p[sc.i] != 10 && p[sc.i] != 123 && p[sc.i] != 125 { sc.i += 1; }
        if sc.i >= n || p[sc.i] != 58 { return ModelError.Syntax("FBX", sc.line, "expected Name:"); }
        var kend = sc.i;
        while kend > start && (p[kend - 1] == 32 || p[kend - 1] == 9) { kend -= 1; }
        let key = core.strFromBytes(mem.offset(p, start), kend - start);
        sc.i += 1;
        let parent = stack[stack.len - 1];
        let me = ref doc.add(parent, key);
        // values: separated by commas, which may end a line
        ref sc.skipBlanks();
        if sc.peek() == 42 {            // *N { a: ... }
            sc.i += 1;
            ref sc.integer();
            fbxSkip(ref sc);
            if sc.peek() != 123 { return ModelError.Syntax("FBX", sc.line, "expected \{ after an array size"); }
            sc.i += 1;
            fbxSkip(ref sc);
            var vals = List<f64>();
            var isFloat = false;
            if sc.peek() == 97 {        // a:
                sc.i += 1;
                ref sc.skipBlanks();
                if sc.peek() == 58 { sc.i += 1; }
                while true {
                    fbxSkip(ref sc);
                    let at = sc.i;
                    let v = (ref sc.number());
                    if v == null { break; }
                    for k in at..sc.i { let b = p[k]; if b == 46 || b == 101 || b == 69 { isFloat = true; } }
                    ref vals.push(v);
                    fbxSkip(ref sc);
                    if sc.peek() == 44 { sc.i += 1; } else { break; }
                }
            }
            fbxSkip(ref sc);
            if sc.peek() != 125 { return ModelError.Syntax("FBX", sc.line, "expected \} to end an array"); }
            sc.i += 1;
            if isFloat {
                ref doc.nodes[me].props.push(FbxValue.Floats(vals));
            } else {
                var ints = List<int>.withCapacity(vals.len);
                for v in vals { ref ints.push(int(v)); }
                ref doc.nodes[me].props.push(FbxValue.Ints(ints));
            }
            ref sc.skipBlanks();
            if sc.peek() == 123 {
                sc.i += 1;
                ref stack.push(me);
            }
            continue;
        }
        while true {
            ref sc.skipBlanks();
            let ch = sc.peek();
            if sc.atEnd() || ch == 10 || ch == 13 || ch == 123 || ch == 125 || ch == 59 { break; }
            if ch == 44 {
                // an empty value ("Content: ,"): more follow
                sc.i += 1;
                fbxSkip(ref sc);
                continue;
            }
            if ch == 34 {                // "string"
                sc.i += 1;
                let s0 = sc.i;
                while sc.i < n && p[sc.i] != 34 {
                    if p[sc.i] == 10 { sc.line += 1; }
                    sc.i += 1;
                }
                let s = core.strFromBytes(mem.offset(p, s0), sc.i - s0).replace("&quot;", "\"");
                if sc.i < n { sc.i += 1; }
                ref doc.nodes[me].props.push(FbxValue.Str(s));
            } else {
                let at = sc.i;
                let v = (ref sc.number());
                if v != null {
                    var isFloat = false;
                    for k in at..sc.i { let b = p[k]; if b == 46 || b == 101 || b == 69 || b == 110 || b == 105 { isFloat = true; } }
                    ref doc.nodes[me].props.push(isFloat ? FbxValue.Float(v) : FbxValue.Int(int(v)));
                } else {
                    // a bare word (T, Y, a flag)
                    let w0 = sc.i;
                    while sc.i < n && p[sc.i] != 44 && p[sc.i] != 10 && p[sc.i] != 13 && p[sc.i] != 123 && p[sc.i] != 125 && p[sc.i] != 32 && p[sc.i] != 9 { sc.i += 1; }
                    if sc.i == w0 { return ModelError.Syntax("FBX", sc.line, "unexpected character in a value"); }
                    ref doc.nodes[me].props.push(FbxValue.Str(core.strFromBytes(mem.offset(p, w0), sc.i - w0)));
                }
            }
            ref sc.skipBlanks();
            if sc.peek() == 44 {
                sc.i += 1;
                // a trailing comma continues on the next line
                fbxSkip(ref sc);
            } else {
                break;
            }
        }
        ref sc.skipBlanks();
        if sc.peek() == 123 {
            sc.i += 1;
            ref stack.push(me);
        }
    }
    if stack.len > 1 { return ModelError.Syntax("FBX", sc.line, "the file ends inside {doc.nodes[stack[stack.len - 1]].name}"); }
}

// fbxSkip skips whitespace and ; comments.
fn fbxSkip(ref Scan sc) unsafe {
    while true {
        ref sc.skipSpace();
        if sc.peek() == 59 && !sc.atEnd() {
            ref sc.nextLine();
        } else {
            break;
        }
    }
}
