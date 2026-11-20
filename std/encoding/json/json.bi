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

// Member is one key and value of an object.
struct Member {
    str key;
    Value value;
}

// JsonError says what went wrong and where: line and column are 1-based,
// the column counted in characters.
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

    // message is "line:col: what", as compilers print it.
    fn message(view self) : str {
        match self {
            Syntax(l, c, m) => "{l}:{c}: {m}",
            Mismatch(l, c, m) => "{l}:{c}: {m}",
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

    // toJson is stringify(self).
    fn toJson(view self) : str { stringify(self) }
}

fn floatToInt(f64 f) : int? {
    // 2^63 is exact as an f64; anything at or past it doesn't fit
    if f != f || f < -9223372036854775808.0 || f >= 9223372036854775808.0 { return null; }
    let i = int(f);
    if f64(i) != f { return null; }
    i
}
