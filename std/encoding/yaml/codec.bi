// Typed encoding, as std.encoding.json's: the compiler generates the code
// that walks a type (core.serialize and core.deserialize), Writer builds
// a document from it and Reader reads one, node by node, straight from
// the parsed document. The same rules hold, @serde attributes included:
// a struct is a mapping of its fields, List<T> and tuples sequences,
// Map<str, V> a mapping, T? null or the T.
//
// Reading, scalars are taken for what the field needs where YAML allows
// it: a str field takes any scalar's text ("3.8" and "yes" are strings
// there), a bool field also takes yes/no/on/off, and an empty value (null)
// is an empty str, List or Map. Merge keys are applied to mappings.

// encode writes value as a block-style YAML document.
fn encode<T>(view T value) : str {
    var w = Writer.new();
    core.serialize(value, ref w);
    ref w.take()
}

// decode reads a T from the first document of text.
fn decode<T>(view str text, Options opts = Options {}) : T ! YamlError {
    var docs = load(text, opts)?;
    if docs.len == 0 { return YamlError.Mismatch(1, 1, "expected a document"); }
    decodeDoc<T>(docs[0], opts)
}

// decodeAll reads a T from every document of text.
fn decodeAll<T>(view str text, Options opts = Options {}) : List<T> ! YamlError {
    let docs = load(text, opts)?;
    var out = List<T>();
    for d in docs.asSlice() { ref out.push(decodeDoc<T>(d, opts)?); }
    out
}

// decodeValue reads a T out of a Value.
fn decodeValue<T>(view Value v) : T ! YamlError {
    var b = DocBuilder {};
    ref b.value(v);
    decodeDoc<T>(b.doc, Options {})
}

fn decodeDoc<T>(view Doc d, view Options opts) : T ! YamlError unsafe {
    var r = Reader.new(d, opts);
    var res = core.deserialize<T>(ref r);
    let p = okAt(res);
    if !r.ok() || mem.isNull(p) { return r.error(); }
    let v = mem.read(p, 0);
    mem.forget(mem.take(res));
    v
}

unsafe fn okAt<T, E>(view (T ! E) res) : *T {
    match res {
        Ok(v) => mem.addr(v),
        Err(e) => mem.null<T>(),
    }
}

// ---------------------------------------------------------------- Reader

struct Frame {
    int node;
    bool map;
    List<int> items;
    int pos;
}

struct Saved {
    int cur;
    List<Frame> frames;
    str key;
}

// Reader reads a document for core.deserialize.
struct Reader {
    priv Doc d;
    priv int cur;              // the node to read next (-1: read)
    priv int last;             // the node read last, for error positions
    priv List<Frame> frames;
    priv str keyText;
    priv bool failed;
    priv YamlError err;
    priv int visits;
    priv int maxVisits;
    priv List<Saved> marks;
}

impl Reader {
    fn new(view Doc d, view Options opts) : Reader {
        Reader {
            d: d, cur: d.root, last: d.root, frames: List<Frame>(), keyText: "", failed: false,
            err: YamlError.Mismatch(1, 1, ""), visits: 0, maxVisits: d.nodes.len + opts.maxAliasNodes, marks: List<Saved>(),
        }
    }

    fn ok(view self) : bool { !self.failed }

    fn error(view self) : YamlError {
        if self.failed { return self.err; }
        YamlError.Mismatch(1, 1, "invalid document")
    }

    // mismatched records that the node read doesn't fit the type.
    fn mismatched(ref self, str msg) : bool {
        if self.failed { return false; }
        self.failed = true;
        var line = 1;
        var col = 1;
        let at = self.cur >= 0 ? self.cur : self.last;
        if at >= 0 {
            line = self.d.nodes[at].line;
            col = self.d.nodes[at].col;
        }
        self.err = YamlError.Mismatch(line, col, msg);
        false
    }

    // node is the node to read, or -1 (with an error) when there is none.
    priv fn node(ref self) : int {
        if self.failed { return -1; }
        if self.cur < 0 {
            ref self.mismatched("no value to read");
            return -1;
        }
        self.cur
    }

    priv fn consume(ref self) {
        self.last = self.cur;
        self.cur = -1;
    }

    priv fn what(view self, int ix) : str {
        let n = self.d.nodes[ix];
        if n.kind == NK_SEQ { return "a sequence"; }
        if n.kind == NK_MAP { return "a mapping"; }
        let r = resolveScalar(n);
        if r == R_NULL { return "null"; }
        "\"{n.value}\""
    }

    // scalar is the node to read when it is a scalar (else an error).
    priv fn scalar(ref self, view str want) : int {
        let ix = ref self.node();
        if ix < 0 { return -1; }
        if self.d.nodes[ix].kind != NK_SCALAR {
            ref self.mismatched("expected {want}, got {self.what(ix)}");
            return -1;
        }
        ix
    }

    fn readNull(ref self) : bool {
        if self.failed || self.cur < 0 { return false; }
        let n = self.d.nodes[self.cur];
        if n.kind == NK_SCALAR && resolveScalar(n) == R_NULL {
            ref self.consume();
            return true;
        }
        false
    }

    fn readBool(ref self, ref bool out) : bool {
        let ix = ref self.scalar("a bool");
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        let b = parseBoolText(n.value, n.tag.isEmpty() || n.tag == "tag:yaml.org,2002:bool");
        if b == null || (n.style != ScalarStyle.Plain && n.tag.isEmpty()) { return ref self.mismatched("expected a bool, got {self.what(ix)}"); }
        out = b;
        ref self.consume();
        true
    }

    fn readInt(ref self, ref int out, int lo, int hi) : bool {
        let ix = ref self.scalar("an integer");
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        var v = parseIntText(n.value);
        if v == null {
            let f = parseFloatText(n.value);
            if f != null && f == f && f >= -9223372036854775808.0 && f < 9223372036854775808.0 && f64(int(f)) == f { v = int(f); }
        }
        if v == null || (n.style != ScalarStyle.Plain && n.tag.isEmpty()) { return ref self.mismatched("expected an integer, got {self.what(ix)}"); }
        if v < lo || v > hi { return ref self.mismatched("{v} is out of range {lo}..={hi}"); }
        out = v;
        ref self.consume();
        true
    }

    fn readUint(ref self, ref u64 out) : bool unsafe {
        let ix = ref self.scalar("an integer");
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        let s = n.value;
        var u64 m = 0;
        var good = s.len() > 0 && (n.style == ScalarStyle.Plain || !n.tag.isEmpty());
        var i = 0;
        if good && s.startsWith("+") { i = 1; }
        if i >= s.len() { good = false; }
        while good && i < s.len() {
            let c = s.byteAt(i);
            if c < 48 || c > 57 {
                good = false;
                break;
            }
            let d = u64(c - 48);
            if m > (18446744073709551615 - d) / 10 {
                good = false;
                break;
            }
            m = m * 10 + d;
            i += 1;
        }
        if !good {
            let v = parseIntText(s);
            if v == null || v < 0 { return ref self.mismatched("expected an integer in 0..={u64.max}, got {self.what(ix)}"); }
            m = u64(v);
        }
        out = m;
        ref self.consume();
        true
    }

    fn readFloat(ref self, ref f64 out) : bool {
        let ix = ref self.scalar("a number");
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        let f = parseFloatText(n.value);
        if f == null || (n.style != ScalarStyle.Plain && n.tag.isEmpty()) { return ref self.mismatched("expected a number, got {self.what(ix)}"); }
        out = f;
        ref self.consume();
        true
    }

    fn readStr(ref self, ref str out) : bool {
        let ix = ref self.scalar("a string");
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        if resolveScalar(n) == R_NULL && n.tag.isEmpty() && !n.value.isEmpty() {
            return ref self.mismatched("expected a string, got null");
        }
        out = n.value;
        ref self.consume();
        true
    }

    fn readChar(ref self, ref char out) : bool {
        let ix = ref self.scalar("a character");
        if ix < 0 { return false; }
        let s = self.d.nodes[ix].value;
        if s.charCount() != 1 { return ref self.mismatched("expected a one-character string"); }
        for c in s.chars() { out = c; }
        ref self.consume();
        true
    }

    priv fn visit(ref self) : bool {
        self.visits += 1;
        if self.visits > self.maxVisits { return ref self.mismatched("aliases expand to too many nodes"); }
        true
    }

    // beginArray starts reading a sequence (null reads as an empty one).
    fn beginArray(ref self) : bool {
        let ix = ref self.node();
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        var items = List<int>();
        if n.kind == NK_SEQ {
            var i = 0;
            while i < n.count {
                ref items.push(self.d.kid(ix, i));
                i += 1;
            }
        } else if !(n.kind == NK_SCALAR && resolveScalar(n) == R_NULL) {
            return ref self.mismatched("expected a sequence, got {self.what(ix)}");
        }
        ref self.consume();
        ref self.frames.push(Frame { node: ix, map: false, items: items, pos: 0 });
        true
    }

    fn more(ref self) : bool {
        if self.failed || self.frames.len == 0 { return false; }
        let top = self.frames.len - 1;
        let f = self.frames[top];
        if f.pos < f.items.len {
            self.cur = f.items[f.pos];
            self.frames[top].pos += 1;
            return ref self.visit();
        }
        self.last = f.node;
        ref self.frames.pop();
        false
    }

    fn wrongLen(ref self, int want) : bool {
        if self.cur < 0 && self.frames.len > 0 { self.cur = self.frames[self.frames.len - 1].node; }
        ref self.mismatched("expected a sequence of {want} items")
    }

    // beginObject starts reading a mapping (null reads as an empty one).
    fn beginObject(ref self) : bool {
        let ix = ref self.node();
        if ix < 0 { return false; }
        let n = self.d.nodes[ix];
        var items = List<int>();
        if n.kind == NK_MAP {
            items = self.d.entries(ix);
        } else if !(n.kind == NK_SCALAR && resolveScalar(n) == R_NULL) {
            return ref self.mismatched("expected a mapping, got {self.what(ix)}");
        }
        ref self.consume();
        ref self.frames.push(Frame { node: ix, map: true, items: items, pos: 0 });
        true
    }

    fn nextKey(ref self) : bool {
        if self.failed || self.frames.len == 0 { return false; }
        let top = self.frames.len - 1;
        let f = self.frames[top];
        if f.pos + 1 < f.items.len {
            let k = f.items[f.pos];
            let kn = self.d.nodes[k];
            if kn.kind == NK_SCALAR {
                self.keyText = kn.value;
            } else {
                self.keyText = stringifyFlow(self.d.valueAt(k));
            }
            self.last = k;
            self.cur = f.items[f.pos + 1];
            self.frames[top].pos += 2;
            return ref self.visit();
        }
        self.last = f.node;
        ref self.frames.pop();
        false
    }

    fn keyIs(view self, view str name) : bool { self.keyText == name }

    fn key(view self) : str { self.keyText }

    fn skipValue(ref self) : bool {
        if self.failed { return false; }
        ref self.consume();
        true
    }

    fn missing(ref self, view str field) : bool {
        if self.cur < 0 && self.last >= 0 { self.cur = self.last; }
        ref self.mismatched("missing field \"{field}\"")
    }

    fn duplicate(ref self, view str field) : bool {
        self.cur = self.last;
        ref self.mismatched("duplicate field \"{field}\"")
    }

    fn unknownField(ref self) : bool {
        self.cur = self.last;
        ref self.mismatched("unknown field \"{self.keyText}\"")
    }

    // readTag reads the scalar naming an enum variant; keyIs tests it.
    fn readTag(ref self) : bool {
        let ix = ref self.scalar("a string");
        if ix < 0 { return false; }
        self.keyText = self.d.nodes[ix].value;
        ref self.consume();
        true
    }

    fn badTag(ref self, view str enumName) : bool {
        if self.cur < 0 { self.cur = self.last; }
        ref self.mismatched("\"{self.keyText}\" is not a {enumName}")
    }

    // peekKind says what the next node is (as json's KIND_* constants).
    fn peekKind(ref self) : int {
        if self.failed || self.cur < 0 { return -1; }
        let n = self.d.nodes[self.cur];
        if n.kind == NK_SEQ { return KIND_ARRAY; }
        if n.kind == NK_MAP { return KIND_OBJECT; }
        let r = resolveScalar(n);
        if r == R_NULL { return KIND_NULL; }
        if r == R_BOOL { return KIND_BOOL; }
        if r == R_INT { return parseIntText(n.value) != null ? KIND_INT : KIND_FLOAT; }
        if r == R_FLOAT { return KIND_FLOAT; }
        KIND_STR
    }

    // findTag finds the string under key tag in the mapping to read next,
    // reading nothing.
    fn findTag(ref self, view str tag) : bool {
        let ix = ref self.node();
        if ix < 0 { return false; }
        if self.d.nodes[ix].kind != NK_MAP { return ref self.mismatched("expected a mapping, got {self.what(ix)}"); }
        let es = self.d.entries(ix);
        var i = 0;
        while i + 1 < es.len {
            let k = self.d.nodes[es[i]];
            if k.kind == NK_SCALAR && k.value == tag {
                let v = self.d.nodes[es[i + 1]];
                if v.kind != NK_SCALAR {
                    self.cur = es[i + 1];
                    return ref self.mismatched("expected a string");
                }
                self.keyText = v.value;
                return true;
            }
            i += 2;
        }
        ref self.mismatched("missing field \"{tag}\"")
    }

    fn mark(ref self) : int {
        ref self.marks.push(Saved { cur: self.cur, frames: self.frames, key: self.keyText });
        self.marks.len - 1
    }

    fn reset(ref self, int m) {
        let s = self.marks[m];
        self.cur = s.cur;
        self.frames = s.frames;
        self.keyText = s.key;
        self.failed = false;
    }
}

// ---------------------------------------------------------------- Writer

// Writer builds a document for core.serialize; take() writes it.
struct Writer {
    priv DocBuilder b;
}

impl Writer {
    fn new() : Writer { Writer { b: DocBuilder {} } }

    // take writes the document built and starts a new one.
    fn take(ref self) : str {
        var e = Emitter.new();
        ref e.doc(self.b.doc);
        self.b = DocBuilder {};
        ref e.take()
    }

    // doc hands over the document built, for an Emitter.
    fn doc(ref self) : Doc {
        let d = self.b.doc;
        self.b = DocBuilder {};
        d
    }

    fn writeNull(ref self) { ref self.b.scalar("null", ScalarStyle.Plain); }
    fn writeBool(ref self, bool v) { ref self.b.scalar(v ? "true" : "false", ScalarStyle.Plain); }
    fn writeInt(ref self, int v) { ref self.b.scalar("{v}", ScalarStyle.Plain); }
    fn writeUint(ref self, u64 v) { ref self.b.scalar("{v}", ScalarStyle.Plain); }

    fn writeFloat(ref self, f64 v, bool is32 = false) unsafe {
        if is32 && v == v && v < 1.7976931348623157e308 && v > -1.7976931348623157e308 {
            var sb = StrBuf.new();
            writeShortestFloat(ref sb, v, true);
            var s = ref sb.take();
            if !s.contains(".") && !s.contains("e") { s = "{s}.0"; }
            ref self.b.scalar(s, ScalarStyle.Plain);
            return;
        }
        ref self.b.scalar(floatText(v), ScalarStyle.Plain);
    }

    fn writeStr(ref self, view str s) { ref self.b.scalar(s, ScalarStyle.Any); }

    fn writeChar(ref self, char c) {
        var sb = StrBuf.new();
        ref sb.writeChar(c);
        ref self.b.scalar(ref sb.take(), ScalarStyle.Any);
    }

    fn beginArray(ref self, int n) { ref self.b.begin(NK_SEQ); }
    fn endArray(ref self) { ref self.b.end(); }
    fn beginObject(ref self, int n) { ref self.b.begin(NK_MAP); }
    fn endObject(ref self) { ref self.b.end(); }
    fn key(ref self, view str k) { ref self.b.scalar(k, ScalarStyle.Any); }
}
