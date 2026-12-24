// Document is a parsed document held flat, for reading: parse builds a
// tree of Values, a heap block per array, object and string, which every
// bind and match copies; parseDocument builds one tape of 16-byte slots
// instead, a slot per value and per key, with a container's elements (an
// object's keys and values, alternating) side by side. Strings without
// escapes stay where they are in the text, which the document keeps;
// strings with escapes are decoded into one buffer. So a document is a few
// heap blocks whatever its size, freed together, and a Node, one of its
// values, is a handle to the document and an index: passing one around,
// or walking the document, copies nothing.
//
//   let doc = json.parseDocument(text)?;
//   let root = doc.root();
//   let name = root.get("users").at(0).get("name").str() ?? "-";
//   for u in root.get("users").items() { print("{u.get("id").int() ?? 0}"); }
//   for m in root.members() { print("{m.key()}: {m.value.kind()}"); }
//   let v = root.get("config").toValue();       // an owned Value, to change
//
// Parsing reads the text as parse does, with the same errors, numbers,
// depth limit and repeated keys (both kept, lookups find the last).

// Slot is one value or key on a document's tape: tag holds the kind (low
// four bits) and a count (the rest): a string's length in bytes, a
// container's elements or members. x is an Int, a Float's bits, a Bool,
// where a string's bytes start (in the text, or for KIND_ESC in the
// buffer of decoded strings), or where a container's slots start.
priv struct Slot {
    u64 tag;
    i64 x;
}

const KIND_ESC = 7;   // a string decoded into the document's buffer

// Slots is a growable run of slots (List<Slot> has no way to append a
// range of another list without allocating).
priv struct Slots {
    *Slot p;
    int n;
    int cap;

    fn push(ref self, u64 tag, i64 x) unsafe {
        if self.n == self.cap { ref self.grow(1); }
        mem.write(self.p, self.n, Slot { tag: tag, x: x });
        self.n += 1;
    }

    fn grow(ref self, int extra) unsafe {
        let need = self.n + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < 16 { c = 16; }
        if c < need { c = need; }
        self.p = mem.realloc(self.p, c);
        self.cap = c;
    }

    // moveFrom appends k slots of from, starting at a.
    fn moveFrom(ref self, view Slots from, int a, int k) unsafe {
        if k == 0 { return; }
        ref self.grow(k);
        memcpy(mem.cast<u8>(mem.offset(self.p, self.n)), mem.cast<u8>(mem.offset(from.p, a)), k * 16);
        self.n += k;
    }

    // fit gives back the room grow left beyond n.
    fn fit(ref self) unsafe {
        if self.cap > self.n && self.n > 0 {
            self.p = mem.realloc(self.p, self.n);
            self.cap = self.n;
        }
    }

    fn drop(ref self) unsafe {
        if !mem.isNull(self.p) { mem.free(self.p); }
        self.p = mem.null<Slot>();
        self.n = 0;
        self.cap = 0;
    }
}

fn newSlots() : Slots unsafe { Slots { p: mem.null<Slot>(), n: 0, cap: 0 } }

// Tape is what a Document and its Nodes share.
priv struct Tape {
    str text;      // the text parsed: unescaped strings are read from it
    Slots slots;
    StrBuf esc;    // strings that had escapes, decoded, one after another
    int root;
}

impl Tape {
    fn tag(view self, int i) : u64 unsafe { self.slots.p[i].tag }
    fn x(view self, int i) : i64 unsafe { self.slots.p[i].x }
    fn kind(view self, int i) : int unsafe { i < 0 ? KIND_NULL : int(self.slots.p[i].tag & 15) }
    fn count(view self, int i) : int unsafe { int(self.slots.p[i].tag >> 4) }

    // bytes is where the string at slot i starts.
    fn bytes(view self, int i) : *u8 unsafe {
        let s = self.slots.p[i];
        if (s.tag & 15) == u64(KIND_ESC) { return mem.offset(self.esc.rawData(), s.x); }
        mem.offset(core.strData(self.text), s.x)
    }

    fn strIs(view self, int i, view str s) : bool unsafe {
        let n = core.strLen(s);
        n == self.count(i) && (n == 0 || memcmp(self.bytes(i), core.strData(s), n) == 0)
    }

    fn strAt(view self, int i) : str unsafe { strFromBytes(self.bytes(i), self.count(i)) }

    // member is the slot of the value of key in the object at slot o (the
    // last member with it), or -1.
    fn member(view self, int o, view str key) : int unsafe {
        if self.kind(o) != KIND_OBJECT { return -1; }
        let first = int(self.x(o));
        var j = self.count(o) - 1;
        while j >= 0 {
            if self.strIs(first + 2 * j, key) { return first + 2 * j + 1; }
            j -= 1;
        }
        -1
    }

    // element is the slot of element i of an array (the value of member i
    // of an object), or -1.
    fn element(view self, int c, int i) : int unsafe {
        let k = self.kind(c);
        if k != KIND_ARRAY && k != KIND_OBJECT { return -1; }
        if i < 0 || i >= self.count(c) { return -1; }
        k == KIND_ARRAY ? int(self.x(c)) + i : int(self.x(c)) + 2 * i + 1
    }

    fn value(view self, int i) : Value unsafe {
        let k = self.kind(i);
        if k == KIND_NULL { return Value.Null; }
        if k == KIND_BOOL { return Value.Bool(self.x(i) != 0); }
        if k == KIND_INT { return Value.Int(self.x(i)); }
        if k == KIND_FLOAT { return Value.Float(core.bitcast<f64>(self.x(i))); }
        if k == KIND_ARRAY {
            let n = self.count(i);
            let first = int(self.x(i));
            var items = List<Value>.withCapacity(n);
            for j in 0..n { ref items.push(self.value(first + j)); }
            return Value.Array(mem.take(items));
        }
        if k == KIND_OBJECT {
            let n = self.count(i);
            let first = int(self.x(i));
            var ms = List<Member>.withCapacity(n);
            for j in 0..n {
                ref ms.push(Member { key: self.strAt(first + 2 * j), value: self.value(first + 2 * j + 1) });
            }
            return Value.Object(mem.take(ms));
        }
        Value.Str(self.strAt(i))
    }

    fn write(view self, ref Writer w, int i) unsafe {
        let k = self.kind(i);
        if k == KIND_NULL {
            ref w.writeNull();
        } else if k == KIND_BOOL {
            ref w.writeBool(self.x(i) != 0);
        } else if k == KIND_INT {
            ref w.writeInt(self.x(i));
        } else if k == KIND_FLOAT {
            ref w.writeFloat(core.bitcast<f64>(self.x(i)));
        } else if k == KIND_ARRAY {
            let n = self.count(i);
            let first = int(self.x(i));
            ref w.beginArray(n);
            for j in 0..n { self.write(ref w, first + j); }
            ref w.endArray();
        } else if k == KIND_OBJECT {
            let n = self.count(i);
            let first = int(self.x(i));
            ref w.beginObject(n);
            for j in 0..n {
                ref w.before();
                quoteInto(ref w.out, self.bytes(first + 2 * j), self.count(first + 2 * j));
                ref w.out.writeByte(58);
                if w.indent > 0 { ref w.out.writeByte(32); }
                w.afterKey = true;
                self.write(ref w, first + 2 * j + 1);
            }
            ref w.endObject();
        } else {
            ref w.before();
            quoteInto(ref w.out, self.bytes(i), self.count(i));
            w.needComma = true;
        }
    }
}

// Document owns a parsed document (see parseDocument). Its memory is
// freed at once when the Document and every Node taken from it are gone.
struct Document {
    priv Shared<Tape> t;

    // root is the document's value.
    fn root(view self) : Node { Node { t: self.t, i: self.t.root } }

    // toValue copies the whole document into a Value.
    fn toValue(view self) : Value unsafe { self.t.value(self.t.root) }

    // slots is the number of slots on the tape: one per value and per key.
    fn slots(view self) : int unsafe { self.t.slots.n }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.root().toJson()); }
}

// Node is a value of a Document: a handle to it and a place on its tape.
// It keeps the document alive, so it can't dangle. A lookup that finds
// nothing (a missing key, an index out of range, a key of something that
// is no object) gives a Null node, as v["key"] and v[i] do on a Value,
// so lookups chain: root.get("nodes").at(0).get("mesh").int() ?? -1.
struct Node {
    priv Shared<Tape> t;
    priv int i;   // the slot, -1 for the Null a lookup that found nothing gives

    fn isNull(view self) : bool unsafe { self.t.kind(self.i) == KIND_NULL }
    fn isBool(view self) : bool unsafe { self.t.kind(self.i) == KIND_BOOL }
    fn isInt(view self) : bool unsafe { self.t.kind(self.i) == KIND_INT }
    fn isNumber(view self) : bool unsafe {
        let k = self.t.kind(self.i);
        k == KIND_INT || k == KIND_FLOAT
    }
    fn isStr(view self) : bool unsafe {
        let k = self.t.kind(self.i);
        k == KIND_STR || k == KIND_ESC
    }
    fn isArray(view self) : bool unsafe { self.t.kind(self.i) == KIND_ARRAY }
    fn isObject(view self) : bool unsafe { self.t.kind(self.i) == KIND_OBJECT }

    // kind names the value's type as Value.kind does: "null", "bool",
    // "int", "float", "string", "array" or "object".
    fn kind(view self) : str unsafe {
        let k = self.t.kind(self.i);
        if k == KIND_NULL { return "null"; }
        if k == KIND_BOOL { return "bool"; }
        if k == KIND_INT { return "int"; }
        if k == KIND_FLOAT { return "float"; }
        if k == KIND_ARRAY { return "array"; }
        if k == KIND_OBJECT { return "object"; }
        "string"
    }

    fn bool(view self) : bool? unsafe {
        if self.t.kind(self.i) != KIND_BOOL { return null; }
        self.t.x(self.i) != 0
    }

    // int is an Int, or a Float with an exact integer value in range.
    fn int(view self) : int? unsafe {
        let k = self.t.kind(self.i);
        if k == KIND_INT { return self.t.x(self.i); }
        if k == KIND_FLOAT { return floatToInt(core.bitcast<f64>(self.t.x(self.i))); }
        null
    }

    // float is any number as f64.
    fn float(view self) : f64? unsafe {
        let k = self.t.kind(self.i);
        if k == KIND_INT { return f64(self.t.x(self.i)); }
        if k == KIND_FLOAT { return core.bitcast<f64>(self.t.x(self.i)); }
        null
    }

    // str copies a string out (the one allocation reading a document makes).
    fn str(view self) : str? unsafe {
        if !self.isStr() { return null; }
        self.t.strAt(self.i)
    }

    // strIs compares a string with s in place, without copying it out;
    // false for other values.
    fn strIs(view self, view str s) : bool unsafe { self.isStr() && self.t.strIs(self.i, s) }

    // len is the number of elements or members (0 for other values; a
    // string's length is str().len()).
    fn len(view self) : int unsafe {
        let k = self.t.kind(self.i);
        if k == KIND_ARRAY || k == KIND_OBJECT { return self.t.count(self.i); }
        0
    }

    fn has(view self, view str key) : bool unsafe { self.t.member(self.i, key) >= 0 }

    // get is the value of key (the last member with it), and Null when
    // this is no object or has no such key.
    fn get(view self, view str key) : Node unsafe { Node { t: self.t, i: self.t.member(self.i, key) } }

    // at is element i of an array (the value of member i of an object),
    // and Null when i is out of range or this holds neither.
    fn at(view self, int i) : Node unsafe { Node { t: self.t, i: self.t.element(self.i, i) } }

    // keyAt is the key of member i of an object, or null.
    fn keyAt(view self, int i) : str? unsafe {
        if self.t.kind(self.i) != KIND_OBJECT || i < 0 || i >= self.t.count(self.i) { return null; }
        self.t.strAt(int(self.t.x(self.i)) + 2 * i)
    }

    // keys lists an object's keys in order.
    fn keys(view self) : List<str> unsafe {
        var r = List<str>();
        if self.t.kind(self.i) != KIND_OBJECT { return r; }
        let first = int(self.t.x(self.i));
        for j in 0..self.t.count(self.i) { ref r.push(self.t.strAt(first + 2 * j)); }
        r
    }

    // items goes through an array's elements (none for other values):
    // for x in n.items().
    fn items(view self) : NodeItems unsafe {
        if self.t.kind(self.i) != KIND_ARRAY { return NodeItems { t: self.t, at: 0, end: 0 }; }
        let first = int(self.t.x(self.i));
        NodeItems { t: self.t, at: first, end: first + self.t.count(self.i) }
    }

    // members goes through an object's members in order (none for other
    // values): for m in n.members() { m.key(), m.value }.
    fn members(view self) : NodeMembers unsafe {
        if self.t.kind(self.i) != KIND_OBJECT { return NodeMembers { t: self.t, at: 0, end: 0 }; }
        let first = int(self.t.x(self.i));
        NodeMembers { t: self.t, at: first, end: first + 2 * self.t.count(self.i) }
    }

    // pointer follows an RFC 6901 JSON Pointer, as Value.pointer does, or
    // gives null. "" is this node.
    fn pointer(view self, view str ptr) : Node? unsafe {
        if ptr.isEmpty() { return self; }
        if !ptr.startsWith("/") { return null; }
        var cur = self.i;
        var first = true;
        for raw in ptr.split("/") {
            if first {
                first = false;
                continue;
            }
            let tok = raw.replace("~1", "/").replace("~0", "~");
            let k = self.t.kind(cur);
            if k == KIND_OBJECT {
                cur = self.t.member(cur, tok);
                if cur < 0 { return null; }
            } else if k == KIND_ARRAY {
                let ix = tok.parseInt().or(-1);
                if ix < 0 || ix >= self.t.count(cur) || (tok.len() > 1 && tok.startsWith("0")) { return null; }
                cur = self.t.element(cur, ix);
            } else {
                return null;
            }
        }
        Node { t: self.t, i: cur }
    }

    // toValue copies this value, and everything in it, into a Value.
    fn toValue(view self) : Value unsafe { self.t.value(self.i) }

    // toJson writes the value as compact JSON, as stringify does.
    fn toJson(view self) : str unsafe {
        var w = Writer.new();
        self.t.write(ref w, self.i);
        ref w.take()
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.toJson()); }
}

// NodeItems goes through an array's elements.
struct NodeItems {
    priv Shared<Tape> t;
    priv int at;
    priv int end;

    fn next(ref self) : Node? {
        if self.at >= self.end { return null; }
        self.at += 1;
        Node { t: self.t, i: self.at - 1 }
    }
}

// NodeMember is one member of an object: key() copies its key out,
// keyIs compares it in place.
struct NodeMember {
    priv int k;
    Node value;

    fn key(view self) : str unsafe { self.value.t.strAt(self.k) }
    fn keyIs(view self, view str s) : bool unsafe { self.value.t.strIs(self.k, s) }
}

// NodeMembers goes through an object's members.
struct NodeMembers {
    priv Shared<Tape> t;
    priv int at;
    priv int end;

    fn next(ref self) : NodeMember? {
        if self.at >= self.end { return null; }
        self.at += 2;
        NodeMember { k: self.at - 2, value: Node { t: self.t, i: self.at - 1 } }
    }
}

// parseDocument parses text, as parse does, into a Document. The document
// keeps text (a str is shared without a copy) and reads its strings from it.
fn parseDocument(view str text) : Document ! JsonError unsafe {
    var b = Builder {
        r: Reader.raw(core.strData(text), core.strLen(text)),
        tape: newSlots(),
        stack: newSlots(),
        esc: StrBuf.new(),
    };
    ref b.value();
    if !b.r.failed { ref b.r.finish(); }
    if b.r.failed { return b.r.error(); }
    // the root is the one slot left on the stack
    ref b.tape.moveFrom(b.stack, 0, 1);
    ref b.tape.fit();
    let root = b.tape.n - 1;
    Document { t: new Tape { text: text, slots: mem.take(b.tape), esc: mem.take(b.esc), root: root } }
}

// parseDocumentBytes parses a document held in bytes (from fs.read, a
// socket); the document keeps a copy of them.
fn parseDocumentBytes(view List<u8> data) : Document ! JsonError unsafe {
    parseDocument(strFromBytes(mem.cast<u8>(data.asSlice().data()), data.len))
}

// Builder parses with a Reader's scanning (strings, numbers, errors) and
// lays the values out on a tape. Each value is pushed on stack as it is
// read; when a container ends, its elements, the top of the stack, move
// to the tape side by side, and the container's own slot, pointing at
// them, takes their place on the stack.
priv struct Builder {
    Reader r;
    Slots tape;
    Slots stack;
    StrBuf esc;
}

impl Builder {
    fn value(ref self) unsafe {
        ref self.r.skipWs();
        if self.r.i >= self.r.n {
            ref self.r.fail("unexpected end of input");
            return;
        }
        let c = self.r.p[self.r.i];
        if c == 34 {
            if ref self.r.scanStr() { ref self.scanned(); }
            return;
        }
        if c == 123 {
            ref self.object();
            return;
        }
        if c == 91 {
            ref self.array();
            return;
        }
        if c == 45 || isDigit(c) {
            let v = ref self.r.parseNumber();
            match v {
                Int(i) => ref self.stack.push(u64(KIND_INT), i),
                Float(f) => ref self.stack.push(u64(KIND_FLOAT), core.bitcast<i64>(f)),
                _ => {},
            }
            return;
        }
        if c == 116 {
            if ref self.r.word("true") {
                ref self.stack.push(u64(KIND_BOOL), 1);
                return;
            }
            ref self.r.fail("invalid literal (expected true)");
        } else if c == 102 {
            if ref self.r.word("false") {
                ref self.stack.push(u64(KIND_BOOL), 0);
                return;
            }
            ref self.r.fail("invalid literal (expected false)");
        } else if c == 110 {
            if ref self.r.word("null") {
                ref self.stack.push(u64(KIND_NULL), 0);
                return;
            }
            ref self.r.fail("invalid literal (expected null)");
        } else {
            ref self.r.unexpected();
        }
    }

    // scanned pushes the string the reader just scanned.
    fn scanned(ref self) unsafe {
        if self.r.sEsc {
            let at = self.esc.len();
            let n = self.r.sBuf.len();
            ref self.esc.writeBytes(self.r.sBuf.rawData(), n);
            ref self.stack.push(u64(KIND_ESC) | (u64(n) << 4), at);
        } else {
            ref self.stack.push(u64(KIND_STR) | (u64(self.r.sLen) << 4), self.r.sAt);
        }
    }

    // close moves the slots of a container's elements, from base up, to
    // the tape and pushes the container's slot.
    fn close(ref self, int kind, int base, int n) unsafe {
        let first = self.tape.n;
        let k = self.stack.n - base;
        ref self.tape.moveFrom(self.stack, base, k);
        self.stack.n = base;
        ref self.stack.push(u64(kind) | (u64(n) << 4), first);
    }

    fn array(ref self) unsafe {
        if !ref self.r.enter() { return; }
        let base = self.stack.n;
        ref self.r.skipWs();
        if self.r.i < self.r.n && self.r.p[self.r.i] == 93 {
            self.r.i += 1;
            self.r.depth -= 1;
            ref self.close(KIND_ARRAY, base, 0);
            return;
        }
        loop {
            ref self.value();
            if self.r.failed { return; }
            ref self.r.skipWs();
            if self.r.i < self.r.n {
                let c = self.r.p[self.r.i];
                if c == 44 {
                    self.r.i += 1;
                    continue;
                }
                if c == 93 {
                    self.r.i += 1;
                    break;
                }
            }
            if self.r.i >= self.r.n {
                ref self.r.fail("unexpected end of input: expected ',' or ']'");
            } else {
                ref self.r.fail("expected ',' or ']'");
            }
            return;
        }
        self.r.depth -= 1;
        ref self.close(KIND_ARRAY, base, self.stack.n - base);
    }

    fn object(ref self) unsafe {
        if !ref self.r.enter() { return; }
        let base = self.stack.n;
        ref self.r.skipWs();
        if self.r.i < self.r.n && self.r.p[self.r.i] == 125 {
            self.r.i += 1;
            self.r.depth -= 1;
            ref self.close(KIND_OBJECT, base, 0);
            return;
        }
        loop {
            if !ref self.r.memberKey() { return; }
            ref self.scanned();
            ref self.value();
            if self.r.failed { return; }
            ref self.r.skipWs();
            if self.r.i < self.r.n {
                let c = self.r.p[self.r.i];
                if c == 44 {
                    self.r.i += 1;
                    continue;
                }
                if c == 125 {
                    self.r.i += 1;
                    break;
                }
            }
            if self.r.i >= self.r.n {
                ref self.r.fail("unexpected end of input: expected ',' or '}'");
            } else {
                ref self.r.fail("expected ',' or '}'");
            }
            return;
        }
        self.r.depth -= 1;
        ref self.close(KIND_OBJECT, base, (self.stack.n - base) / 2);
    }
}
