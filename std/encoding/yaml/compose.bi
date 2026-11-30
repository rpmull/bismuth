// Documents as node graphs: the composer builds one Doc per document
// from the events, with aliases pointing at the node their anchor names
// (shared, not copied). Value trees and typed decoding read from a Doc;
// the emitter writes one.

const NK_SCALAR = 0;
const NK_SEQ = 1;
const NK_MAP = 2;

const TAG_PREFIX = "tag:yaml.org,2002:";

// Node is one node of a document.
struct Node {
    int kind;
    str tag = "";           // as written and resolved by the parser ("" when none)
    str value = "";         // a scalar's text
    ScalarStyle style = ScalarStyle.Plain;
    bool flow = false;
    str anchor = "";
    int first = 0;          // children: kids[first .. first + count] (key, value pairs for a mapping)
    int count = 0;
    int line = 0;
    int col = 0;
}

// Doc is one document: its nodes, their children (node indices) and its root.
struct Doc {
    List<Node> nodes = List<Node>();
    List<int> kids = List<int>();
    int root = -1;
    bool explicitStart = false;
    bool explicitEnd = false;
    str version = "";
    List<TagDirective> tags = List<TagDirective>();
}

// load parses every document of a stream into Docs.
fn load(view str text, Options opts = Options {}) : List<Doc> ! YamlError {
    var p = Parser.new(text);
    var docs = List<Doc>();
    var c = Composer { anchors: Map<str, int>(), stack: List<int>(), pending: List<List<int>>() };
    loop {
        let e = ref p.next()?;
        if e.kind == EventKind.StreamEnd { break; }
        if e.kind == EventKind.DocumentStart {
            var d = Doc { explicitStart: !e.implicit, version: e.version, tags: e.tags };
            ref c.anchors.clear();
            ref c.compose(ref p, ref d, opts)?;
            ref docs.push(d);
        }
    }
    docs
}

struct Composer {
    Map<str, int> anchors;
    List<int> stack;
    List<List<int>> pending;    // the children gathered so far, per open collection
}

impl Composer {
    // compose reads one document's events (after its DocumentStart) into d.
    fn compose(ref self, ref Parser p, ref Doc d, view Options opts) : void ! YamlError {
        ref self.stack.clear();
        ref self.pending.clear();
        loop {
            let e = ref p.next()?;
            match e.kind {
                DocumentEnd => {
                    d.explicitEnd = !e.implicit;
                    return;
                },
                StreamEnd => { return; },
                Alias => {
                    let at = self.anchors.get(e.anchor);
                    if at == null { return YamlError.Syntax(e.line, e.col, "found undefined alias *{e.anchor}"); }
                    ref self.attach(ref d, at);
                },
                Scalar => {
                    let ix = d.nodes.len;
                    ref d.nodes.push(Node { kind: NK_SCALAR, tag: e.tag, value: e.value, style: e.style, anchor: e.anchor, line: e.line, col: e.col });
                    if !e.anchor.isEmpty() { ref self.anchors.set(e.anchor, ix); }
                    ref self.attach(ref d, ix);
                },
                SequenceStart => {
                    ref self.open(ref d, NK_SEQ, e, opts)?;
                },
                MappingStart => {
                    ref self.open(ref d, NK_MAP, e, opts)?;
                },
                SequenceEnd => { ref self.close(ref d); },
                MappingEnd => { ref self.close(ref d); },
                _ => {},
            }
        }
    }

    priv fn open(ref self, ref Doc d, int kind, view Event e, view Options opts) : void ! YamlError {
        if self.stack.len >= opts.maxDepth { return YamlError.Syntax(e.line, e.col, "collections nested deeper than {opts.maxDepth}"); }
        let ix = d.nodes.len;
        ref d.nodes.push(Node { kind: kind, tag: e.tag, flow: e.flow, anchor: e.anchor, line: e.line, col: e.col });
        // the anchor is defined from here: an alias inside refers to this node
        if !e.anchor.isEmpty() { ref self.anchors.set(e.anchor, ix); }
        ref self.stack.push(ix);
        ref self.pending.push(List<int>());
    }

    priv fn close(ref self, ref Doc d) {
        let ix = self.stack[self.stack.len - 1];
        ref self.stack.pop();
        let top = self.pending.len - 1;
        d.nodes[ix].first = d.kids.len;
        d.nodes[ix].count = self.pending[top].len;
        for k in self.pending[top].asSlice() { ref d.kids.push(k); }
        ref self.pending.pop();
        ref self.attach(ref d, ix);
    }

    priv fn attach(ref self, ref Doc d, int ix) {
        if self.stack.len == 0 {
            d.root = ix;
            return;
        }
        ref self.pending[self.pending.len - 1].push(ix);
    }
}

// ---------------------------------------------------------------- resolution

// The core schema's types for a scalar.
const R_NULL = 0;
const R_BOOL = 1;
const R_INT = 2;
const R_FLOAT = 3;
const R_STR = 4;

// resolveScalar says what a node's scalar is: by its tag, or for a plain
// scalar without one, by the YAML 1.2 core schema.
fn resolveScalar(view Node n) : int {
    let t = n.tag;
    if !t.isEmpty() {
        if t == "tag:yaml.org,2002:null" { return R_NULL; }
        if t == "tag:yaml.org,2002:bool" { return R_BOOL; }
        if t == "tag:yaml.org,2002:int" { return R_INT; }
        if t == "tag:yaml.org,2002:float" { return R_FLOAT; }
        return R_STR;
    }
    if n.style != ScalarStyle.Plain { return R_STR; }
    resolvePlain(n.value)
}

fn resolvePlain(view str s) : int {
    let n = s.len();
    if n == 0 || s == "~" || s == "null" || s == "Null" || s == "NULL" { return R_NULL; }
    if s == "true" || s == "True" || s == "TRUE" || s == "false" || s == "False" || s == "FALSE" { return R_BOOL; }
    let c = s.byteAt(0);
    if !(c == 43 || c == 45 || c == 46 || (c >= 48 && c <= 57)) { return R_STR; }
    if parseIntText(s) != null { return R_INT; }
    if isFloatText(s) { return R_FLOAT; }
    R_STR
}

// parseIntText reads a core-schema int: [-+]?[0-9]+, 0o[0-7]+, 0x[0-9a-fA-F]+.
fn parseIntText(view str s) : int? unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    if n == 0 { return null; }
    if n > 2 && p[0] == 48 && (p[1] == 111 || p[1] == 120) {
        let radix = p[1] == 111 ? 8 : 16;
        var u64 v = 0;
        var i = 2;
        while i < n {
            let d = hexDigit(int(p[i]));
            if d < 0 || d >= radix { return null; }
            if v > (18446744073709551615 - u64(d)) / u64(radix) { return null; }
            v = v * u64(radix) + u64(d);
            i += 1;
        }
        if v > 9223372036854775807 { return null; }
        return int(v);
    }
    var i = 0;
    var neg = false;
    if p[0] == 43 || p[0] == 45 {
        neg = p[0] == 45;
        i = 1;
    }
    if i >= n { return null; }
    var u64 v = 0;
    while i < n {
        if p[i] < 48 || p[i] > 57 { return null; }
        let d = u64(p[i] - 48);
        if v > (18446744073709551615 - d) / 10 { return null; }
        v = v * 10 + d;
        i += 1;
    }
    if neg {
        if v > 9223372036854775808 { return null; }
        if v == 9223372036854775808 { return -9223372036854775807 - 1; }
        return -int(v);
    }
    if v > 9223372036854775807 { return null; }
    int(v)
}

// isFloatText: [-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?, or
// [-+]?.inf and .nan in their three spellings.
fn isFloatText(view str s) : bool unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    var i = 0;
    if n > 0 && (p[0] == 43 || p[0] == 45) { i = 1; }
    let rest = s.sub(i, n);
    if rest == ".inf" || rest == ".Inf" || rest == ".INF" { return true; }
    if i == 0 && (s == ".nan" || s == ".NaN" || s == ".NAN") { return true; }
    var digits = 0;
    while i < n && p[i] >= 48 && p[i] <= 57 {
        i += 1;
        digits += 1;
    }
    if i < n && p[i] == 46 {
        i += 1;
        while i < n && p[i] >= 48 && p[i] <= 57 {
            i += 1;
            digits += 1;
        }
    }
    if digits == 0 { return false; }
    if i < n && (p[i] == 101 || p[i] == 69) {
        i += 1;
        if i < n && (p[i] == 43 || p[i] == 45) { i += 1; }
        var ed = 0;
        while i < n && p[i] >= 48 && p[i] <= 57 {
            i += 1;
            ed += 1;
        }
        if ed == 0 { return false; }
    }
    i == n
}

// parseFloatText reads a float isFloatText accepts (or an int).
fn parseFloatText(view str s) : f64? {
    let n = s.len();
    var i = 0;
    var neg = false;
    if n > 0 && (s.byteAt(0) == 43 || s.byteAt(0) == 45) {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    let rest = s.sub(i, n).toLower();
    if rest == ".inf" { return neg ? -1.0 / 0.0 : 1.0 / 0.0; }
    if rest == ".nan" { return 0.0 / 0.0; }
    let iv = parseIntText(s);
    if iv != null { return f64(iv); }
    if !isFloatText(s) { return null; }
    var t = s;
    if t.startsWith(".") || t.startsWith("-.") || t.startsWith("+.") { t = t.replace(".", "0."); }
    match t.parseFloat() {
        Ok(f) => f,
        Err(e) => null,
    }
}

// parseBoolText reads true and false (and, for typed decoding, the YAML
// 1.1 spellings yes, no, on, off).
fn parseBoolText(view str s, bool loose) : bool? {
    if s == "true" || s == "True" || s == "TRUE" { return true; }
    if s == "false" || s == "False" || s == "FALSE" { return false; }
    if loose {
        let l = s.toLower();
        if l == "yes" || l == "on" || l == "y" { return true; }
        if l == "no" || l == "off" || l == "n" { return false; }
    }
    null
}

impl Doc {
    fn node(view self, int ix) : Node { self.nodes[ix] }

    fn kid(view self, int ix, int i) : int { self.kids[self.nodes[ix].first + i] }

    // isMergeKey: a mapping key that is <<.
    fn isMergeKey(view self, int k) : bool {
        let n = self.nodes[k];
        n.kind == NK_SCALAR && n.value == "<<" && (n.tag.isEmpty() && n.style == ScalarStyle.Plain || n.tag == "tag:yaml.org,2002:merge")
    }

    // entries lists a mapping's key and value nodes with merge keys
    // applied: the merged mappings' entries first, then the mapping's own,
    // which win over merged ones with the same key (kept where it was).
    fn entries(view self, int ix) : List<int> { self.entriesDepth(ix, 0) }

    priv fn entriesDepth(view self, int ix, int depth) : List<int> {
        let n = self.nodes[ix];
        var out = List<int>();
        var hasMerge = false;
        var i = 0;
        while i + 1 < n.count {
            if self.isMergeKey(self.kid(ix, i)) { hasMerge = true; }
            i += 2;
        }
        if !hasMerge {
            i = 0;
            while i < n.count {
                ref out.push(self.kid(ix, i));
                i += 1;
            }
            return out;
        }
        // merged entries
        i = 0;
        while i + 1 < n.count {
            if self.isMergeKey(self.kid(ix, i)) {
                let v = self.kid(ix, i + 1);
                let vn = self.nodes[v];
                if vn.kind == NK_MAP {
                    self.mergeInto(ref out, v, depth + 1);
                } else if vn.kind == NK_SEQ {
                    var j = 0;
                    while j < vn.count {
                        let m = self.kid(v, j);
                        if self.nodes[m].kind == NK_MAP { self.mergeInto(ref out, m, depth + 1); }
                        j += 1;
                    }
                }
            }
            i += 2;
        }
        // own entries override
        i = 0;
        while i + 1 < n.count {
            let k = self.kid(ix, i);
            if !self.isMergeKey(k) {
                let at = self.findKey(out, k);
                if at >= 0 {
                    out[at + 1] = self.kid(ix, i + 1);
                } else {
                    ref out.push(k);
                    ref out.push(self.kid(ix, i + 1));
                }
            }
            i += 2;
        }
        out
    }

    priv fn mergeInto(view self, ref List<int> out, int m, int depth) {
        if depth > 64 { return; }
        let es = self.entriesDepth(m, depth);
        var i = 0;
        while i + 1 < es.len {
            if self.findKey(out, es[i]) < 0 {
                ref out.push(es[i]);
                ref out.push(es[i + 1]);
            }
            i += 2;
        }
    }

    priv fn findKey(view self, view List<int> es, int k) : int {
        let kn = self.nodes[k];
        var i = 0;
        while i + 1 < es.len {
            let en = self.nodes[es[i]];
            if es[i] == k || (kn.kind == NK_SCALAR && en.kind == NK_SCALAR && en.value == kn.value && resolveScalar(en) == resolveScalar(kn)) { return i; }
            i += 2;
        }
        -1
    }

    // toValue builds the document's value tree, expanding aliases (at most
    // opts.maxAliasNodes nodes through them).
    fn toValue(view self, Options opts = Options {}) : Value ! YamlError {
        if self.root < 0 { return Value.Null; }
        var budget = Budget { left: opts.maxAliasNodes, line: 0, col: 0, over: false };
        let v = self.valueOf(self.root, ref budget, false, 0);
        if budget.over { return YamlError.Syntax(budget.line, budget.col, "aliases expand to more than {opts.maxAliasNodes} nodes"); }
        v
    }

    // valueAt is node ix's value tree (aliases capped at a million nodes).
    fn valueAt(view self, int ix) : Value {
        var budget = Budget { left: 1000000, line: 0, col: 0, over: false };
        self.valueOf(ix, ref budget, false, 0)
    }

    priv fn valueOf(view self, int ix, ref Budget b, bool viaAlias, int depth) : Value {
        if b.over { return Value.Null; }
        let n = self.nodes[ix];
        if viaAlias {
            b.left -= 1;
            if b.left < 0 {
                b.over = true;
                b.line = n.line;
                b.col = n.col;
                return Value.Null;
            }
        }
        if depth > 10000 {
            b.over = true;
            return Value.Null;
        }
        var v = Value.Null;
        if n.kind == NK_SCALAR {
            v = scalarValue(n);
        } else if n.kind == NK_SEQ {
            var items = List<Value>.withCapacity(n.count);
            var i = 0;
            while i < n.count {
                let k = self.kid(ix, i);
                ref items.push(self.valueOf(k, ref b, viaAlias || k < ix, depth + 1));
                i += 1;
            }
            v = Value.Seq(items);
        } else {
            let es = self.entries(ix);
            var out = List<Entry>.withCapacity(es.len / 2);
            var i = 0;
            while i + 1 < es.len {
                let key = self.valueOf(es[i], ref b, viaAlias || es[i] < ix, depth + 1);
                let val = self.valueOf(es[i + 1], ref b, viaAlias || es[i + 1] < ix, depth + 1);
                ref out.push(Entry { key: key, value: val });
                i += 2;
            }
            v = Value.Map(out);
        }
        if !n.tag.isEmpty() && n.tag != "!" && !n.tag.startsWith(TAG_PREFIX) {
            var inner = List<Value>();
            ref inner.push(v);
            return Value.Tagged(n.tag, inner);
        }
        v
    }
}

struct Budget {
    int left;
    int line;
    int col;
    bool over;
}

// scalarValue resolves a scalar node to a Value.
fn scalarValue(view Node n) : Value {
    let r = resolveScalar(n);
    if r == R_NULL { return Value.Null; }
    if r == R_BOOL {
        let b = parseBoolText(n.value, false);
        if b != null { return Value.Bool(b); }
        return Value.Str(n.value);
    }
    if r == R_INT {
        let i = parseIntText(n.value);
        if i != null { return Value.Int(i); }
        let f = parseFloatText(n.value);
        if f != null { return Value.Float(f); }
        return Value.Str(n.value);
    }
    if r == R_FLOAT {
        let f = parseFloatText(n.value);
        if f != null { return Value.Float(f); }
        return Value.Str(n.value);
    }
    Value.Str(n.value)
}
