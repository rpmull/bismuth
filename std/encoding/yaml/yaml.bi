// yaml: YAML 1.2 (https://yaml.org/spec/1.2.2/): parsing, a streaming
// event API, a value tree, typed encoding of structs and an emitter.
//
//   let doc = yaml.parse(text)?;                      // the first document, as a Value
//   let image = doc["services"]["web"]["image"].str() ?? "";
//   for d in yaml.parseAll(text)? { ... }             // every document of a stream
//
//   let cfg = yaml.decode<Compose>(text)?;            // straight into structs, as json.decode
//   print(yaml.encode(cfg));                          // block style YAML
//
//   var p = yaml.Parser.new(text);                    // events, as libyaml gives them
//   loop { let e = ref p.next()?; ... if e.kind == yaml.EventKind.StreamEnd { break; } }
//
// The whole language is read: block and flow collections, every scalar
// style (plain, single and double quoted with escapes, literal | and
// folded > with chomping and indentation indicators), multi-document
// streams, comments, directives, anchors and aliases, tags (!!str,
// !local, verbatim !<...>, %TAG handles) and complex keys. Plain scalars
// are resolved with the YAML 1.2 core schema (null, true/false, ints in
// decimal, 0o and 0x, floats with .inf and .nan); merge keys (<<) are
// applied. Aliases are shared, not copied, while parsing; expanding them
// into a tree is capped (Options.maxAliasNodes) against billion-laughs
// documents. Errors carry the line and column where they happened.

// YamlError is a syntax error, or (from decode) a document that doesn't
// fit the type; line and column are 1-based, the column in characters.
enum YamlError {
    Syntax(int line, int col, str message),
    Mismatch(int line, int col, str message),
}

impl YamlError {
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

    // message is "line:col: what".
    fn message(view self) : str {
        match self {
            Syntax(l, c, m) => "{l}:{c}: {m}",
            Mismatch(l, c, m) => "{l}:{c}: {m}",
        }
    }
}

// Options tune reading.
struct Options {
    int maxAliasNodes = 1000000;     // nodes aliases may add when a tree is built
    int maxDepth = 1000;             // nesting of collections
}

// ---------------------------------------------------------------- events

enum EventKind {
    StreamStart,
    StreamEnd,
    DocumentStart,
    DocumentEnd,
    Alias,
    Scalar,
    SequenceStart,
    SequenceEnd,
    MappingStart,
    MappingEnd,
}

// ScalarStyle is how a scalar was (or is to be) written; Any lets the
// emitter choose.
enum ScalarStyle { Any, Plain, SingleQuoted, DoubleQuoted, Literal, Folded }

// TagDirective is a %TAG directive: handle ("!e!") and prefix.
struct TagDirective {
    str handle;
    str prefix;
}

// Event is one parsing event, as libyaml's: what the event is, and the
// parts that kind has.
struct Event {
    EventKind kind;
    str anchor = "";        // Scalar, SequenceStart, MappingStart: &anchor; Alias: the name
    str tag = "";           // the resolved tag ("tag:yaml.org,2002:str", "!local"), "" for none
    str value = "";         // Scalar: the text
    ScalarStyle style = ScalarStyle.Any;
    bool flow = false;      // SequenceStart, MappingStart: [ ] or { } rather than block style
    bool implicit = true;   // DocumentStart/End: no --- / ... ; Scalar: plain with no tag
    bool quotedImplicit = false;   // Scalar: quoted (or block) with no tag
    str version = "";       // DocumentStart: the %YAML version, if given
    List<TagDirective> tags = List<TagDirective>();   // DocumentStart: %TAG directives
    int line = 0;
    int col = 0;
}

impl Event {
    fn format(view self, ref StrBuf b, str spec) {
        ref b.write(eventText(self));
    }
}

// eventText writes an event as the yaml-test-suite's event files do:
// "+MAP {} &a <tag>", "=VAL :plain", "=ALI *a", "-DOC ...".
fn eventText(view Event e) : str {
    var b = StrBuf.new();
    match e.kind {
        StreamStart => ref b.write("+STR"),
        StreamEnd => ref b.write("-STR"),
        DocumentStart => {
            ref b.write("+DOC");
            if !e.implicit { ref b.write(" ---"); }
        },
        DocumentEnd => {
            ref b.write("-DOC");
            if !e.implicit { ref b.write(" ..."); }
        },
        Alias => ref b.write("=ALI *{e.anchor}"),
        SequenceStart => {
            ref b.write("+SEQ");
            if e.flow { ref b.write(" []"); }
        },
        SequenceEnd => ref b.write("-SEQ"),
        MappingStart => {
            ref b.write("+MAP");
            if e.flow { ref b.write(" \{\}"); }
        },
        MappingEnd => ref b.write("-MAP"),
        Scalar => ref b.write("=VAL"),
    }
    if e.kind == EventKind.Scalar || e.kind == EventKind.SequenceStart || e.kind == EventKind.MappingStart {
        if !e.anchor.isEmpty() { ref b.write(" &{e.anchor}"); }
        if !e.tag.isEmpty() { ref b.write(" <{e.tag}>"); }
    }
    if e.kind == EventKind.Scalar {
        let ind = match e.style {
            SingleQuoted => " '",
            DoubleQuoted => " \"",
            Literal => " |",
            Folded => " >",
            _ => " :",
        };
        ref b.write(ind);
        for c in e.value.chars() {
            if c == '\\' { ref b.write("\\\\"); }
            else if c == '\n' { ref b.write("\\n"); }
            else if c == '\t' { ref b.write("\\t"); }
            else if c == '\r' { ref b.write("\\r"); }
            else if c == '\u{8}' { ref b.write("\\b"); }
            else { ref b.writeChar(c); }
        }
    }
    ref b.take()
}

// parseEvents reads a whole stream as events.
fn parseEvents(view str text) : List<Event> ! YamlError {
    var p = Parser.new(text);
    var out = List<Event>();
    loop {
        let e = ref p.next()?;
        let end = e.kind == EventKind.StreamEnd;
        ref out.push(e);
        if end { break; }
    }
    out
}

// ---------------------------------------------------------------- values

// Value is a YAML node as data: scalars resolved by the core schema (or
// their explicit tags), sequences and mappings. Mappings keep their keys
// in order; keys may be any value. A node with a tag outside the core
// schema ("!Ref x", "!reference [a, b]") is Tagged, holding the tag and,
// as its one item, the value it would be without the tag.
enum Value {
    Null,
    Bool(bool b),
    Int(int i),
    Float(f64 f),
    Str(str s),
    Seq(List<Value> items),
    Map(List<Entry> entries),
    Tagged(str tag, List<Value> inner),
}

// Entry is one key and value of a mapping.
struct Entry {
    Value key;
    Value value;
}

// nullSlot is what v["missing"] points at.
fn nullSlot() : *Value unsafe {
    let p = core.static<Value>("yaml.null");
    mem.write(p, 0, Value.Null);
    p
}

fn mapping() : Value { Value.Map(List<Entry>()) }
fn sequence() : Value { Value.Seq(List<Value>()) }

impl Value {
    // v[i] is item i of a sequence (the value of entry i of a mapping);
    // Null when there is none, so lookups chain.
    fn slot(view self, int i) : *Value unsafe {
        match self {
            Seq(items) => {
                if i < 0 || i >= items.len { return nullSlot(); }
                mem.offset(items.asSlice().data(), i)
            },
            Map(es) => {
                if i < 0 || i >= es.len { return nullSlot(); }
                mem.addr(es.asSlice().data()[i].value)
            },
            Tagged(t, inner) => inner[0].slot(i),
            _ => nullSlot(),
        }
    }

    // v["key"] is the value of the entry whose key is the string key.
    fn slot(view self, view str key) : *Value unsafe {
        match self {
            Map(es) => {
                let p = es.asSlice().data();
                var i = es.len - 1;
                while i >= 0 {
                    if (p[i].key.str() ?? "") == key && p[i].key.isStr() { return mem.addr(p[i].value); }
                    i -= 1;
                }
                nullSlot()
            },
            Tagged(t, inner) => inner[0].slot(key),
            _ => nullSlot(),
        }
    }

    fn len(view self) : int {
        match self {
            Seq(items) => items.len,
            Map(es) => es.len,
            Tagged(t, inner) => inner[0].len(),
            _ => 0,
        }
    }

    fn has(view self, view str key) : bool {
        match self {
            Map(es) => {
                for e in es.asSlice() { if (e.key.str() ?? "") == key && e.key.isStr() { return true; } }
                false
            },
            Tagged(t, inner) => inner[0].has(key),
            _ => false,
        }
    }

    fn isNull(view self) : bool { match self { Null => true, _ => false } }
    fn isBool(view self) : bool { match self { Bool(b) => true, _ => false } }
    fn isInt(view self) : bool { match self { Int(i) => true, _ => false } }
    fn isFloat(view self) : bool { match self { Float(f) => true, _ => false } }
    fn isStr(view self) : bool { match self { Str(s) => true, _ => false } }
    fn isSeq(view self) : bool { match self { Seq(s) => true, _ => false } }
    fn isMap(view self) : bool { match self { Map(m) => true, _ => false } }
    fn isTagged(view self) : bool { match self { Tagged(t, i) => true, _ => false } }

    // kind is "null", "bool", "int", "float", "str", "seq", "map" or "tagged".
    fn kind(view self) : str {
        match self {
            Null => "null",
            Bool(b) => "bool",
            Int(i) => "int",
            Float(f) => "float",
            Str(s) => "str",
            Seq(s) => "seq",
            Map(m) => "map",
            Tagged(t, i) => "tagged",
        }
    }

    fn bool(view self) : bool? { match self { Bool(b) => b, _ => null } }

    fn int(view self) : int? {
        match self {
            Int(i) => i,
            Float(f) => {
                if f != f || f < -9223372036854775808.0 || f >= 9223372036854775808.0 { return null; }
                let i = int(f);
                if f64(i) != f { return null; }
                i
            },
            _ => null,
        }
    }

    fn float(view self) : f64? {
        match self {
            Int(i) => f64(i),
            Float(f) => f,
            _ => null,
        }
    }

    fn str(view self) : str? { match self { Str(s) => s, _ => null } }

    // tag is a Tagged value's tag ("" for others).
    fn tag(view self) : str { match self { Tagged(t, i) => t, _ => "" } }

    // untagged is a Tagged value's inner value (the value itself for others).
    fn untagged(view self) : Value {
        match self {
            Tagged(t, inner) => inner[0],
            _ => self,
        }
    }

    fn items(view self) : Slice<Value> unsafe {
        match self {
            Seq(a) => a.asSlice(),
            _ => Slice<Value>.fromRaw(mem.null<Value>(), 0),
        }
    }

    fn entries(view self) : Slice<Entry> unsafe {
        match self {
            Map(es) => es.asSlice(),
            _ => Slice<Entry>.fromRaw(mem.null<Entry>(), 0),
        }
    }

    // keys lists a mapping's string keys in order.
    fn keys(view self) : List<str> {
        var r = List<str>();
        for e in self.entries() {
            let k = e.key.str();
            if k != null { ref r.push(k); }
        }
        r
    }

    // set replaces the value of the string key, or adds it at the end.
    fn set(ref self, str key, Value v) unsafe {
        match self {
            Map(es) => {
                let lp = mem.addr(es);
                let p = es.asSlice().data();
                var i = 0;
                while i < es.len {
                    if (p[i].key.str() ?? "") == key && p[i].key.isStr() {
                        p[i].value = mem.take(v);
                        return;
                    }
                    i += 1;
                }
                ref lp[0].push(Entry { key: Value.Str(mem.take(key)), value: mem.take(v) });
            },
            _ => {},
        }
    }

    // push appends to a sequence.
    fn push(ref self, Value v) unsafe {
        match self {
            Seq(items) => {
                let lp = mem.addr(items);
                ref lp[0].push(mem.take(v));
            },
            _ => {},
        }
    }

    // equals compares deeply; mappings as sets of entries, numbers by value.
    fn equals(view self, view Value o) : bool {
        match self {
            Null => o.isNull(),
            Bool(b) => match o { Bool(c) => b == c, _ => false },
            Int(i) => match o {
                Int(j) => i == j,
                Float(g) => f64(i) == g,
                _ => false,
            },
            Float(f) => match o {
                Float(g) => f == g || (f != f && g != g),
                Int(j) => f == f64(j),
                _ => false,
            },
            Str(s) => match o { Str(t) => s == t, _ => false },
            Seq(a) => match o {
                Seq(b) => {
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
            Map(es) => match o {
                Map(fs) => {
                    if es.len != fs.len { return false; }
                    for e in es.asSlice() {
                        var found = false;
                        for f in fs.asSlice() {
                            if !found && e.key.equals(f.key) {
                                if !e.value.equals(f.value) { return false; }
                                found = true;
                            }
                        }
                        if !found { return false; }
                    }
                    true
                },
                _ => false,
            },
            Tagged(t, inner) => match o {
                Tagged(u, inner2) => t == u && inner[0].equals(inner2[0]),
                _ => false,
            },
        }
    }

    // serialize writes the value to any core.serialize writer (a Value
    // field of a struct that yaml.encode or json.encode writes).
    fn serialize<W>(view self, ref W w) {
        match self {
            Null => ref w.writeNull(),
            Bool(b) => ref w.writeBool(b),
            Int(i) => ref w.writeInt(i),
            Float(f) => ref w.writeFloat(f, false),
            Str(s) => ref w.writeStr(s),
            Seq(items) => {
                ref w.beginArray(items.len);
                for x in items.asSlice() { x.serialize(ref w); }
                ref w.endArray();
            },
            Map(es) => {
                ref w.beginObject(es.len);
                for e in es.asSlice() {
                    let k = e.key.str();
                    if k != null {
                        ref w.key(k);
                    } else {
                        ref w.key(stringifyFlow(e.key));
                    }
                    e.value.serialize(ref w);
                }
                ref w.endObject();
            },
            Tagged(t, inner) => inner[0].serialize(ref w),
        }
    }

    // deserialize reads any value from a core.deserialize reader.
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
            out = Value.Seq(items);
            return true;
        }
        if k == KIND_OBJECT {
            if !ref r.beginObject() { return false; }
            var es = List<Entry>();
            while ref r.nextKey() {
                let key = r.key();
                var x = Value.Null;
                if !Value.deserialize(ref r, ref x) { return false; }
                ref es.push(Entry { key: Value.Str(key), value: x });
            }
            if !ref r.ok() { return false; }
            out = Value.Map(es);
            return true;
        }
        ref r.skipValue();
        ref r.ok()
    }
}

// What a reader's peekKind says comes next (as std.encoding.json's).
const KIND_NULL = 0;
const KIND_BOOL = 1;
const KIND_INT = 2;
const KIND_FLOAT = 3;
const KIND_STR = 4;
const KIND_ARRAY = 5;
const KIND_OBJECT = 6;

// ---------------------------------------------------------------- the API

// parse reads the first document of text (Null for an empty stream).
fn parse(view str text, Options opts = Options {}) : Value ! YamlError {
    var docs = load(text, opts)?;
    if docs.len == 0 { return Value.Null; }
    docs[0].toValue(opts)
}

// parseAll reads every document of a stream.
fn parseAll(view str text, Options opts = Options {}) : List<Value> ! YamlError {
    let docs = load(text, opts)?;
    var out = List<Value>();
    for d in docs.asSlice() { ref out.push(d.toValue(opts)?); }
    out
}

// stringify writes a value as a block-style document.
fn stringify(view Value v) : str {
    var e = Emitter.new();
    ref e.value(v);
    ref e.take()
}

// stringifyAll writes values as a stream of documents.
fn stringifyAll(view List<Value> vs) : str {
    var e = Emitter.new();
    for v in vs.asSlice() { ref e.value(v); }
    ref e.take()
}

// stringifyFlow writes a value on one line, in flow style.
fn stringifyFlow(view Value v) : str {
    var e = Emitter.new();
    e.flowOnly = true;
    ref e.value(v);
    let s = ref e.take();
    s.endsWith("\n") ? s.sub(0, s.len() - 1) : s
}
