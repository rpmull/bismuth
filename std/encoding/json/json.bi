// json: JSON (RFC 8259) values, parsing and writing, and typed encoding
// of structs.
//
//   let doc = json.parse(text)?;                  // Value ! JsonError
//   let mesh = doc["nodes"][0]["mesh"].int() ?? -1;
//   print(json.stringify(doc));                    // compact; json.pretty(doc) indents
//
//   let text = json.encode(player);                // any struct, List, Map<str, V>, ...
//   let back = json.decode<Player>(text)?;
//
// json.parseDocument(text) reads into a Document instead (doc.bi): one flat
// tape of the values, no heap block per node, Nodes that copy nothing.
//
// Parsing is one pass over the bytes. Numbers without a fraction or an
// exponent that fit in an int are Int, other numbers Float. Objects keep
// their keys in the order they came.

// Value is a JSON value. Objects are lists of members in insertion order.
enum Value {
    Null,
    Bool(bool b),
    Int(int i),
    Float(f64 f),
    Str(str s),
    Array(List<Value> items),
    Object(List<Member> members),
}

// What a reader's peekKind says comes next; the compiler's code for enums
// with data relies on KIND_STR being 4.
const KIND_NULL = 0;
const KIND_BOOL = 1;
const KIND_INT = 2;
const KIND_FLOAT = 3;
const KIND_STR = 4;
const KIND_ARRAY = 5;
const KIND_OBJECT = 6;

// Member is one key and value of an object.
struct Member {
    str key;
    Value value;
}

// JsonError says what went wrong and where: line and column are 1-based,
// the column counted in characters, and both 0 for an error with no text
// to point into (fromValue's).
enum JsonError {
    Syntax(int line, int col, str message),     // not JSON (or not UTF-8)
    Mismatch(int line, int col, str message),   // JSON that doesn't fit the type decoded
}

impl JsonError {
    fn line(view self) : int {
        match self {
            Syntax(l, c, m) => l,
            Mismatch(l, c, m) => l,
        }
    }

    fn col(view self) : int {
        match self {
            Syntax(l, c, m) => c,
            Mismatch(l, c, m) => c,
        }
    }

    // message is "line:col: what", as compilers print it, or only what
    // when there is no position (fromValue).
    fn message(view self) : str {
        match self {
            Syntax(l, c, m) => l > 0 ? "{l}:{c}: {m}" : m,
            Mismatch(l, c, m) => l > 0 ? "{l}:{c}: {m}" : m,
        }
    }
}

// parse parses one JSON document: a value with only whitespace around it.
fn parse(view str text) : Value ! JsonError unsafe {
    var r = Reader.raw(core.strData(text), core.strLen(text));
    ref r.parseDocument()
}

// parseBytes parses a document held in bytes (from fs.read, a socket).
fn parseBytes(view List<u8> data) : Value ! JsonError unsafe {
    var r = Reader.raw(mem.cast<u8>(data.asSlice().data()), data.len);
    ref r.parseDocument()
}

// stringify writes v as compact JSON.
fn stringify(view Value v) : str {
    var w = Writer.new();
    ref w.value(v);
    ref w.take()
}

// pretty writes v with each element on its own line, indented by indent spaces.
fn pretty(view Value v, int indent = 2) : str {
    var w = Writer.pretty(indent);
    ref w.value(v);
    ref w.take()
}

// object and array make empty containers to fill with set and push.
fn object() : Value { Value.Object(List<Member>()) }
fn array() : Value { Value.Array(List<Value>()) }

// nullSlot is what v["missing"] and v[99] point at: a Null outside every
// document. Writing through it is reset by the next lookup.
fn nullSlot() : *Value unsafe {
    let p = core.static<Value>("json.null");
    mem.write(p, 0, Value.Null);
    p
}

impl Value {
    // v[i] is element i of an array (the value of member i of an object),
    // and Null when i is out of range or v holds neither, so lookups
    // chain: doc["nodes"][0]["mesh"]. With len, it makes `for x in v` go
    // through an array's elements.
    fn slot(view self, int i) : *Value unsafe {
        match self {
            Array(items) => {
                if i < 0 || i >= items.len { return nullSlot(); }
                mem.offset(items.asSlice().data(), i)
            },
            Object(ms) => {
                if i < 0 || i >= ms.len { return nullSlot(); }
                mem.addr(ms.asSlice().data()[i].value)
            },
            _ => nullSlot(),
        }
    }

    // v["key"] is the member's value, and Null when v is no object or has
    // no such key. The last member with the key wins, as in JavaScript.
    fn slot(view self, view str key) : *Value unsafe {
        match self {
            Object(ms) => {
                let p = ms.asSlice().data();
                var i = ms.len - 1;
                while i >= 0 {
                    if strEq(p[i].key, key) { return mem.addr(p[i].value); }
                    i -= 1;
                }
                nullSlot()
            },
            _ => nullSlot(),
        }
    }

    // len is the number of elements or members (0 for other values).
    fn len(view self) : int {
        match self {
            Array(items) => items.len,
            Object(ms) => ms.len,
            _ => 0,
        }
    }

    fn has(view self, view str key) : bool {
        match self {
            Object(ms) => {
                for m in ms.asSlice() { if m.key == key { return true; } }
                false
            },
            _ => false,
        }
    }

    fn isNull(view self) : bool { match self { Null => true, _ => false } }
    fn isBool(view self) : bool { match self { Bool(b) => true, _ => false } }
    fn isInt(view self) : bool { match self { Int(i) => true, _ => false } }
    fn isNumber(view self) : bool { match self { Int(i) => true, Float(f) => true, _ => false } }
    fn isStr(view self) : bool { match self { Str(s) => true, _ => false } }
    fn isArray(view self) : bool { match self { Array(a) => true, _ => false } }
    fn isObject(view self) : bool { match self { Object(o) => true, _ => false } }

    // kind names the value's type: "null", "bool", "int", "float", "string",
    // "array" or "object".
    fn kind(view self) : str {
        match self {
            Null => "null",
            Bool(b) => "bool",
            Int(i) => "int",
            Float(f) => "float",
            Str(s) => "string",
            Array(a) => "array",
            Object(o) => "object",
        }
    }

    fn bool(view self) : bool? { match self { Bool(b) => b, _ => null } }

    // int is an Int, or a Float with an exact integer value in range.
    fn int(view self) : int? {
        match self {
            Int(i) => i,
            Float(f) => floatToInt(f),
            _ => null,
        }
    }

    // float is any number as f64.
    fn float(view self) : f64? {
        match self {
            Int(i) => f64(i),
            Float(f) => f,
            _ => null,
        }
    }

    fn str(view self) : str? { match self { Str(s) => s, _ => null } }

    // items are an array's elements (empty for other values): for x in v.items().
    fn items(view self) : Slice<Value> unsafe {
        match self {
            Array(a) => a.asSlice(),
            _ => Slice<Value>.fromRaw(mem.null<Value>(), 0),
        }
    }

    // members are an object's members in order (empty for other values).
    fn members(view self) : Slice<Member> unsafe {
        match self {
            Object(ms) => ms.asSlice(),
            _ => Slice<Member>.fromRaw(mem.null<Member>(), 0),
        }
    }

    // keys lists an object's keys in order.
    fn keys(view self) : List<str> {
        var r = List<str>();
        for m in self.members() { ref r.push(m.key); }
        r
    }

    // set replaces the value of key, or adds key at the end. It does
    // nothing to a value that is not an object.
    fn set(ref self, str key, Value v) unsafe {
        match self {
            Object(ms) => {
                // the binding is the payload in place; mutate it through its address
                let lp = mem.addr(ms);
                let p = ms.asSlice().data();
                var i = ms.len - 1;
                while i >= 0 {
                    if strEq(p[i].key, key) {
                        p[i].value = mem.take(v);
                        return;
                    }
                    i -= 1;
                }
                ref lp[0].push(Member { key: mem.take(key), value: mem.take(v) });
            },
            _ => {},
        }
    }

    // push appends to an array. It does nothing to other values.
    fn push(ref self, Value v) unsafe {
        match self {
            Array(items) => {
                let lp = mem.addr(items);
                ref lp[0].push(mem.take(v));
            },
            _ => {},
        }
    }

    // remove takes key out of an object, reporting whether it was there.
    fn remove(ref self, view str key) : bool unsafe {
        match self {
            Object(ms) => {
                let lp = mem.addr(ms);
                var i = 0;
                while i < ms.len {
                    if ms[i].key == key {
                        ref lp[0].remove(i);
                        return true;
                    }
                    i += 1;
                }
                false
            },
            _ => false,
        }
    }

    // take moves the whole value out, leaving Null: a parsed tree (or a
    // subtree, through a slot) passed on without copying it.
    fn take(ref self) : Value { mem.take(self) }

    // takeKey moves the value of key out of an object, removing the member
    // (the last one with the key, as v["key"] reads), or null if there is
    // none.
    fn takeKey(ref self, view str key) : Value? unsafe {
        match self {
            Object(ms) => {
                let lp = mem.addr(ms);
                let p = ms.asSlice().data();
                var i = ms.len - 1;
                while i >= 0 {
                    if strEq(p[i].key, key) {
                        var v = mem.take(p[i].value);
                        ref lp[0].remove(i);
                        return mem.take(v);
                    }
                    i -= 1;
                }
                null
            },
            _ => null,
        }
    }

    // takeAt moves element i of an array (the value of member i of an
    // object) out, leaving Null in its place so the others keep their
    // places, or null when i is out of range or v holds neither.
    fn takeAt(ref self, int i) : Value? unsafe {
        match self {
            Array(items) => {
                if i < 0 || i >= items.len { return null; }
                mem.take(mem.offset(items.asSlice().data(), i)[0])
            },
            Object(ms) => {
                if i < 0 || i >= ms.len { return null; }
                mem.take(ms.asSlice().data()[i].value)
            },
            _ => null,
        }
    }

    // takeItems moves an array's elements out, leaving it empty (and
    // other values as they are, with an empty list returned).
    fn takeItems(ref self) : List<Value> unsafe {
        match self {
            Array(items) => mem.take(mem.addr(items)[0]),
            _ => List<Value>(),
        }
    }

    // takeMembers moves an object's members out, leaving it empty.
    fn takeMembers(ref self) : List<Member> unsafe {
        match self {
            Object(ms) => mem.take(mem.addr(ms)[0]),
            _ => List<Member>(),
        }
    }

    // toJson is stringify(self).
    fn toJson(view self) : str { stringify(self) }

    // equals compares deeply, as JSON means it: numbers by value (1 and
    // 1.0 are equal), objects as sets of members whatever their order
    // (with a repeated key, the last one counts), arrays element by element.
    fn equals(view self, view Value o) : bool unsafe {
        match self {
            Null => o.isNull(),
            Bool(b) => match o { Bool(c) => b == c, _ => false },
            Int(i) => match o {
                Int(j) => i == j,
                Float(g) => f64(i) == g && (floatToInt(g) ?? (i == 0 ? 1 : 0)) == i,
                _ => false,
            },
            Float(f) => match o {
                Float(g) => f == g,
                Int(j) => f64(j) == f && (floatToInt(f) ?? (j == 0 ? 1 : 0)) == j,
                _ => false,
            },
            Str(s) => match o { Str(t) => s == t, _ => false },
            Array(a) => match o {
                Array(b) => {
                    if a.len != b.len { return false; }
                    var i = 0;
                    while i < a.len {
                        if !a[i].equals(b[i]) { return false; }
                        i += 1;
                    }
                    true
                },
                _ => false,
            },
            Object(ms) => match o {
                Object(ns) => {
                    // every key of each side, with the last value, matches on the other
                    for m in ms.asSlice() {
                        if !o.has(m.key) || !self.slot(m.key)[0].equals(o.slot(m.key)[0]) { return false; }
                    }
                    for m in ns.asSlice() { if !self.has(m.key) { return false; } }
                    true
                },
                _ => false,
            },
        }
    }

    // get is a copy of the member key, or null when there is none.
    fn get(view self, view str key) : Value? unsafe {
        if !self.has(key) { return null; }
        self.slot(key)[0]
    }

    // pointer follows an RFC 6901 JSON Pointer ("/nodes/0/name", with ~1
    // for "/" and ~0 for "~" in keys) and gives a copy of what it names,
    // or null. "" is the whole value.
    fn pointer(view self, view str ptr) : Value? unsafe {
        if ptr.isEmpty() { return self; }
        if !ptr.startsWith("/") { return null; }
        var cur = mem.addr(self);
        var first = true;
        for raw in ptr.split("/") {
            if first {
                first = false;
                continue;
            }
            let tok = raw.replace("~1", "/").replace("~0", "~");
            if cur[0].isObject() {
                if !cur[0].has(tok) { return null; }
                cur = cur[0].slot(tok);
            } else if cur[0].isArray() {
                let ix = tok.parseInt().or(-1);
                if ix < 0 || ix >= cur[0].len() || (tok.len() > 1 && tok.startsWith("0")) { return null; }
                cur = cur[0].slot(ix);
            } else {
                return null;
            }
        }
        cur[0]
    }

    // serialize writes the value to any core.serialize writer, so a Value
    // can be a field of a struct that encode writes (any JSON goes there).
    fn serialize<W>(view self, ref W w) {
        match self {
            Null => ref w.writeNull(),
            Bool(b) => ref w.writeBool(b),
            Int(i) => ref w.writeInt(i),
            Float(f) => ref w.writeFloat(f, false),
            Str(s) => ref w.writeStr(s),
            Array(items) => {
                ref w.beginArray(items.len);
                for x in items.asSlice() { x.serialize(ref w); }
                ref w.endArray();
            },
            Object(ms) => {
                ref w.beginObject(ms.len);
                for m in ms.asSlice() {
                    ref w.key(m.key);
                    m.value.serialize(ref w);
                }
                ref w.endObject();
            },
        }
    }

    // deserialize reads any value from a core.deserialize reader: a Value
    // field takes whatever JSON its member holds.
    fn deserialize<R>(ref R r, ref Value out) : bool {
        let k = ref r.peekKind();
        if k == KIND_NULL {
            if !ref r.readNull() { return false; }
            out = Value.Null;
            return true;
        }
        if k == KIND_BOOL {
            var b = false;
            if !ref r.readBool(ref b) { return false; }
            out = Value.Bool(b);
            return true;
        }
        if k == KIND_INT {
            var i = 0;
            if !ref r.readInt(ref i, -9223372036854775807 - 1, 9223372036854775807) { return false; }
            out = Value.Int(i);
            return true;
        }
        if k == KIND_FLOAT {
            var f64 f = 0.0;
            if !ref r.readFloat(ref f) { return false; }
            out = Value.Float(f);
            return true;
        }
        if k == KIND_STR {
            var s = "";
            if !ref r.readStr(ref s) { return false; }
            out = Value.Str(s);
            return true;
        }
        if k == KIND_ARRAY {
            if !ref r.beginArray() { return false; }
            var items = List<Value>();
            while ref r.more() {
                var x = Value.Null;
                if !Value.deserialize(ref r, ref x) { return false; }
                ref items.push(x);
            }
            if !ref r.ok() { return false; }
            out = Value.Array(items);
            return true;
        }
        if k == KIND_OBJECT {
            if !ref r.beginObject() { return false; }
            var ms = List<Member>();
            while ref r.nextKey() {
                let key = r.key();
                var x = Value.Null;
                if !Value.deserialize(ref r, ref x) { return false; }
                ref ms.push(Member { key: key, value: x });
            }
            if !ref r.ok() { return false; }
            out = Value.Object(ms);
            return true;
        }
        ref r.skipValue();
        ref r.ok()
    }
}

// RawValue is JSON text kept as it is. A RawValue field is written out
// verbatim by encode, and decode stores the member's text in it without
// parsing it into anything, to be decoded later or passed on unchanged.
struct RawValue {
    str text = "null";

    // value parses the text.
    fn value(view self) : Value ! JsonError { parse(self.text) }

    fn serialize<W>(view self, ref W w) { ref w.writeRaw(self.text); }

    fn deserialize<R>(ref R r, ref RawValue out) : bool { ref r.readRaw(ref out.text) }
}

// toValue turns anything encode can write into a Value.
fn toValue<T>(view T value) : Value {
    parse(encode(value)).or(Value.Null)
}

// fromValue reads a T out of a Value, as decode reads it from text. A
// Value that doesn't fit T is a Mismatch worded as Rust's
// serde_json::from_value words it ("missing field `name`", "invalid type:
// string \"x\", expected i64"), with line and column 0, as a Value has
// no text to point into.
fn fromValue<T>(view Value v) : T ! JsonError unsafe {
    let text = stringify(v);
    var r = Reader.raw(core.strData(text), core.strLen(text));
    ref r.serdeWording();
    readDocument<T>(ref r)
}

fn floatToInt(f64 f) : int? {
    // 2^63 is exact as an f64; anything at or past it doesn't fit
    if f != f || f < -9223372036854775808.0 || f >= 9223372036854775808.0 { return null; }
    let i = int(f);
    if f64(i) != f { return null; }
    i
}
