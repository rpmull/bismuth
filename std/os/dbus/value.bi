// Values: one D-Bus value of any type, with the helpers that build and
// read them. A Value knows its own signature (sig), so a message body is
// just a list of them:
//
//   let List<dbus.Value> body = [dbus.Value.Str("org.freedesktop.Notifications"), dbus.Value.Uint32(0)];
//   var opts = dbus.VarDict.new();
//   ref opts.set("handle_token", dbus.Value.Str("t1"));
//   let arg = opts.value();                     // a{sv}
//
// Reading, the as... accessors look through variants, so a property read
// with Get or a value out of an a{sv} needs no unwrapping:
//
//   let n = reply.body[0].asU32() ?? 0;
//   let types = results.get("types")?.asU32();

// Value is one D-Bus value. Arrays carry their element signature, so an
// empty one still has a type; an array of bytes (ay) is kept as Bytes,
// and an array of dict entries (a{kv}) as Dict.
enum Value {
    Byte(u8 v),                 // y
    Bool(bool v),               // b
    Int16(i16 v),               // n
    Uint16(u16 v),              // q
    Int32(i32 v),               // i
    Uint32(u32 v),              // u
    Int64(i64 v),               // x
    Uint64(u64 v),              // t
    Double(f64 v),              // d
    Str(str s),                 // s
    ObjectPath(str s),          // o
    Signature(str s),           // g
    Fd(i32 fd),                 // h: a Unix file descriptor, passed beside the message
    Bytes(List<u8> data),       // ay
    Array(str elem, List<Value> items),             // a<elem>
    Dict(str key, str val, List<Entry> entries),    // a{<key><val>}
    Struct(List<Value> fields), // (...)
    Variant(Shared<Boxed> b),   // v: any value with its signature
}

// Entry is one key and value of a Dict.
struct Entry {
    Value key;
    Value value;
}

// Boxed holds a variant's value (an enum can't hold itself directly).
struct Boxed {
    Value value;
}

// variant wraps v as a variant (v).
fn variant(Value v) : Value { Value.Variant(new Boxed { value: v }) }

// array makes an array of items whose signature is elem ("s", "(ii)", ...).
fn array(str elem, List<Value> items) : Value { Value.Array(elem, items) }

// strs is an array of strings (as).
fn strs(view List<str> xs) : Value {
    var items = List<Value>.withCapacity(xs.len);
    for x in xs { ref items.push(Value.Str(x)); }
    Value.Array("s", items)
}

// paths is an array of object paths (ao).
fn paths(view List<str> xs) : Value {
    var items = List<Value>.withCapacity(xs.len);
    for x in xs { ref items.push(Value.ObjectPath(x)); }
    Value.Array("o", items)
}

// dict makes a dictionary a{key val} from its entries.
fn dict(str key, str val, List<Entry> entries) : Value { Value.Dict(key, val, entries) }

// entry is one dictionary entry.
fn entry(Value key, Value value) : Entry { Entry { key: key, value: value } }

// VarDict builds the a{sv} dictionaries D-Bus APIs take their options in:
// each value is wrapped in a variant as it is set.
struct VarDict {
    List<Entry> entries;

    fn new() : VarDict { VarDict { entries: List<Entry>() } }

    // set adds key (or replaces its value) with value as a variant.
    fn set(ref self, str key, Value value) {
        let v = variant(value);
        var i = 0;
        while i < self.entries.len {
            let k = self.entries[i].key.asStr();
            if k != null && k == key {
                self.entries[i].value = v;
                return;
            }
            i += 1;
        }
        ref self.entries.push(Entry { key: Value.Str(key), value: v });
    }

    fn len(view self) : int { self.entries.len }

    // value is the dictionary as an a{sv} Value.
    fn value(view self) : Value { Value.Dict("s", "v", self.entries) }
}

impl Value {
    // sig is the value's signature ("s", "a{sv}", "(ii)", ...).
    fn sig(view self) : str {
        var b = StrBuf.new();
        ref self.sigInto(ref b);
        ref b.take()
    }

    fn sigInto(view self, ref StrBuf b) {
        match self {
            Byte(x) => { ref b.writeByte(T_BYTE); },
            Bool(x) => { ref b.writeByte(T_BOOL); },
            Int16(x) => { ref b.writeByte(T_INT16); },
            Uint16(x) => { ref b.writeByte(T_UINT16); },
            Int32(x) => { ref b.writeByte(T_INT32); },
            Uint32(x) => { ref b.writeByte(T_UINT32); },
            Int64(x) => { ref b.writeByte(T_INT64); },
            Uint64(x) => { ref b.writeByte(T_UINT64); },
            Double(x) => { ref b.writeByte(T_DOUBLE); },
            Str(s) => { ref b.writeByte(T_STRING); },
            ObjectPath(s) => { ref b.writeByte(T_PATH); },
            Signature(s) => { ref b.writeByte(T_SIG); },
            Fd(f) => { ref b.writeByte(T_FD); },
            Bytes(d) => { ref b.write("ay"); },
            Array(elem, items) => {
                ref b.writeByte(T_ARRAY);
                ref b.write(elem);
            },
            Dict(k, v, es) => {
                ref b.write("a\{");
                ref b.write(k);
                ref b.write(v);
                ref b.writeByte(T_DICT_END);
            },
            Struct(fields) => {
                ref b.writeByte(T_STRUCT);
                for f in fields { f.sigInto(ref b); }
                ref b.writeByte(T_STRUCT_END);
            },
            Variant(x) => { ref b.writeByte(T_VARIANT); },
        }
    }

    // inner is the value with any variant layers taken off.
    fn inner(view self) : Value {
        match self {
            Variant(b) => b.value.inner(),
            _ => self,
        }
    }

    fn isVariant(view self) : bool { match self { Variant(b) => true, _ => false } }

    fn asBool(view self) : bool? {
        match self {
            Bool(x) => x,
            Variant(b) => b.value.asBool(),
            _ => null,
        }
    }

    fn asByte(view self) : u8? {
        match self {
            Byte(x) => x,
            Variant(b) => b.value.asByte(),
            _ => null,
        }
    }

    fn asI16(view self) : i16? {
        match self {
            Int16(x) => x,
            Variant(b) => b.value.asI16(),
            _ => null,
        }
    }

    fn asU16(view self) : u16? {
        match self {
            Uint16(x) => x,
            Variant(b) => b.value.asU16(),
            _ => null,
        }
    }

    fn asI32(view self) : i32? {
        match self {
            Int32(x) => x,
            Variant(b) => b.value.asI32(),
            _ => null,
        }
    }

    fn asU32(view self) : u32? {
        match self {
            Uint32(x) => x,
            Variant(b) => b.value.asU32(),
            _ => null,
        }
    }

    fn asI64(view self) : i64? {
        match self {
            Int64(x) => x,
            Variant(b) => b.value.asI64(),
            _ => null,
        }
    }

    fn asU64(view self) : u64? {
        match self {
            Uint64(x) => x,
            Variant(b) => b.value.asU64(),
            _ => null,
        }
    }

    fn asF64(view self) : f64? {
        match self {
            Double(x) => x,
            Variant(b) => b.value.asF64(),
            _ => null,
        }
    }

    // asInt is any integer type (y n q i u x t) as an int; null for other
    // values and for a uint64 past the largest int.
    fn asInt(view self) : int? {
        match self {
            Byte(x) => int(x),
            Int16(x) => int(x),
            Uint16(x) => int(x),
            Int32(x) => int(x),
            Uint32(x) => int(x),
            Int64(x) => int(x),
            Uint64(x) => x > 9223372036854775807 ? null : int(x),
            Variant(b) => b.value.asInt(),
            _ => null,
        }
    }

    // asStr is a string, object path or signature.
    fn asStr(view self) : str? {
        match self {
            Str(s) => s,
            ObjectPath(s) => s,
            Signature(s) => s,
            Variant(b) => b.value.asStr(),
            _ => null,
        }
    }

    fn asFd(view self) : i32? {
        match self {
            Fd(f) => f,
            Variant(b) => b.value.asFd(),
            _ => null,
        }
    }

    // asBytes is an ay's bytes.
    fn asBytes(view self) : List<u8>? {
        match self {
            Bytes(d) => d,
            Variant(b) => b.value.asBytes(),
            _ => null,
        }
    }

    // asStrs is an array of strings, object paths or signatures.
    fn asStrs(view self) : List<str>? {
        match self {
            Array(elem, items) => {
                var out = List<str>.withCapacity(items.len);
                for it in items {
                    let s = it.asStr();
                    if s == null { return null; }
                    ref out.push(s);
                }
                out
            },
            Variant(b) => b.value.asStrs(),
            _ => null,
        }
    }

    // items are an array's elements or a struct's fields (each byte of
    // Bytes as a Byte); empty for other values.
    fn items(view self) : List<Value> {
        match self {
            Array(elem, xs) => xs,
            Struct(fs) => fs,
            Bytes(d) => {
                var out = List<Value>.withCapacity(d.len);
                for x in d { ref out.push(Value.Byte(x)); }
                out
            },
            Variant(b) => b.value.items(),
            _ => List<Value>(),
        }
    }

    // entries are a dictionary's entries; empty for other values.
    fn entries(view self) : List<Entry> {
        match self {
            Dict(k, v, es) => es,
            Variant(b) => b.value.entries(),
            _ => List<Entry>(),
        }
    }

    // get is the value for a string key of a dictionary (a{s...}, a{o...}),
    // or null. A variant's value comes back as the variant; the as...
    // accessors see through it.
    fn get(view self, view str key) : Value? {
        match self {
            Dict(k, v, es) => {
                for e in es {
                    let s = e.key.asStr();
                    if s != null && s == key { return e.value; }
                }
                null
            },
            Variant(b) => b.value.get(key),
            _ => null,
        }
    }

    // len is the number of elements, entries, fields or bytes (0 for
    // other values).
    fn len(view self) : int {
        match self {
            Bytes(d) => d.len,
            Array(e, xs) => xs.len,
            Dict(k, v, es) => es.len,
            Struct(fs) => fs.len,
            Variant(b) => b.value.len(),
            _ => 0,
        }
    }

    // equals compares type and contents (variants by what they hold).
    fn equals(view self, view Value o) : bool {
        match self {
            Byte(x) => match o { Byte(y) => x == y, _ => false },
            Bool(x) => match o { Bool(y) => x == y, _ => false },
            Int16(x) => match o { Int16(y) => x == y, _ => false },
            Uint16(x) => match o { Uint16(y) => x == y, _ => false },
            Int32(x) => match o { Int32(y) => x == y, _ => false },
            Uint32(x) => match o { Uint32(y) => x == y, _ => false },
            Int64(x) => match o { Int64(y) => x == y, _ => false },
            Uint64(x) => match o { Uint64(y) => x == y, _ => false },
            Double(x) => match o { Double(y) => x == y, _ => false },
            Str(x) => match o { Str(y) => x == y, _ => false },
            ObjectPath(x) => match o { ObjectPath(y) => x == y, _ => false },
            Signature(x) => match o { Signature(y) => x == y, _ => false },
            Fd(x) => match o { Fd(y) => x == y, _ => false },
            Bytes(x) => match o { Bytes(y) => bytesEqual(x, y), _ => false },
            Array(e, xs) => match o {
                Array(f, ys) => e == f && listEquals(xs, ys),
                _ => false,
            },
            Dict(k, v, es) => match o {
                Dict(k2, v2, fs) => {
                    if k != k2 || v != v2 || es.len != fs.len { return false; }
                    var i = 0;
                    while i < es.len {
                        if !es[i].key.equals(fs[i].key) || !es[i].value.equals(fs[i].value) { return false; }
                        i += 1;
                    }
                    true
                },
                _ => false,
            },
            Struct(xs) => match o { Struct(ys) => listEquals(xs, ys), _ => false },
            Variant(b) => match o { Variant(c) => b.value.equals(c.value), _ => false },
        }
    }

    // str is the value in GVariant's text form, as gdbus prints values:
    // 'text', uint32 7, [1, 2], {'key': <true>}, (1, 'x'), <5>,
    // objectpath '/a', @as [] for an empty array.
    fn str(view self) : str {
        var b = StrBuf.new();
        self.format(ref b, "");
        ref b.take()
    }

    // format writes str()'s text.
    fn format(view self, ref StrBuf b, str spec) {
        match self {
            Byte(x) => { ref b.write("byte {x}"); },
            Bool(x) => { ref b.write(x ? "true" : "false"); },
            Int16(x) => { ref b.write("int16 {x}"); },
            Uint16(x) => { ref b.write("uint16 {x}"); },
            Int32(x) => { ref b.write("{x}"); },
            Uint32(x) => { ref b.write("uint32 {x}"); },
            Int64(x) => { ref b.write("int64 {x}"); },
            Uint64(x) => { ref b.write("uint64 {x}"); },
            Double(x) => { ref b.write("{x}"); },
            Str(s) => { quoteInto(ref b, s); },
            ObjectPath(s) => {
                ref b.write("objectpath ");
                quoteInto(ref b, s);
            },
            Signature(s) => {
                ref b.write("signature ");
                quoteInto(ref b, s);
            },
            Fd(f) => { ref b.write("handle {f}"); },
            Bytes(d) => {
                if d.len == 0 {
                    ref b.write("@ay []");
                } else {
                    ref b.write("[byte ");
                    var i = 0;
                    for x in d {
                        if i > 0 { ref b.write(", "); }
                        ref b.write("0x");
                        ref b.writeByte(hexDigit(int(x) >> 4));
                        ref b.writeByte(hexDigit(int(x) & 15));
                        i += 1;
                    }
                    ref b.write("]");
                }
            },
            Array(elem, items) => {
                if items.len == 0 { ref b.write("@a{elem} "); }
                ref b.write("[");
                var i = 0;
                for x in items {
                    if i > 0 { ref b.write(", "); }
                    x.format(ref b, spec);
                    i += 1;
                }
                ref b.write("]");
            },
            Dict(k, v, es) => {
                if es.len == 0 { ref b.write("@a\{{k}{v}\} "); }
                ref b.write("\{");
                var i = 0;
                for e in es {
                    if i > 0 { ref b.write(", "); }
                    e.key.format(ref b, spec);
                    ref b.write(": ");
                    e.value.format(ref b, spec);
                    i += 1;
                }
                ref b.write("}");
            },
            Struct(fs) => {
                ref b.write("(");
                var i = 0;
                for f in fs {
                    if i > 0 { ref b.write(", "); }
                    f.format(ref b, spec);
                    i += 1;
                }
                if fs.len == 1 { ref b.write(","); }
                ref b.write(")");
            },
            Variant(x) => {
                ref b.write("<");
                x.value.format(ref b, spec);
                ref b.write(">");
            },
        }
    }
}

fn listEquals(view List<Value> a, view List<Value> b) : bool {
    if a.len != b.len { return false; }
    var i = 0;
    while i < a.len {
        if !a[i].equals(b[i]) { return false; }
        i += 1;
    }
    true
}

fn bytesEqual(view List<u8> a, view List<u8> b) : bool unsafe {
    a.len == b.len && (a.len == 0 || core.memcmp(mem.cast<u8>(a.asSlice().data()), mem.cast<u8>(b.asSlice().data()), a.len) == 0)
}

fn hexDigit(int v) : u8 { u8.wrap(v < 10 ? 48 + v : 87 + v) }

// quoteInto writes s in single quotes, escaping quotes and backslashes.
fn quoteInto(ref StrBuf b, view str s) unsafe {
    ref b.writeByte(39);
    let p = s.cstr();
    var i = 0;
    while i < s.len {
        let c = p[i];
        if c == 39 || c == 92 { ref b.writeByte(92); }
        ref b.writeByte(c);
        i += 1;
    }
    ref b.writeByte(39);
}
