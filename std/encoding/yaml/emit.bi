// The emitter writes documents as YAML text. Values and typed data are
// written in block style; documents read with load, or built from events,
// keep their scalar styles, flow collections, anchors, aliases and tags,
// so parsing what the emitter writes gives the same events back (comments
// and the exact spacing are not kept).
//
//   var e = yaml.Emitter.new();
//   ref e.emit(yaml.Event { kind: yaml.EventKind.StreamStart });
//   ... DocumentStart, MappingStart, Scalar, ..., DocumentEnd, StreamEnd
//   let text = ref e.take();

// DocBuilder builds a Doc from scalars and collection starts and ends.
struct DocBuilder {
    Doc doc = Doc {};
    List<int> stack = List<int>();
    List<List<int>> pending = List<List<int>>();
    Map<str, int> anchors = Map<str, int>();
}

impl DocBuilder {
    fn scalar(ref self, str text, ScalarStyle style, str tag = "", str anchor = "") {
        let ix = self.doc.nodes.len;
        ref self.doc.nodes.push(Node { kind: NK_SCALAR, value: text, style: style, tag: tag, anchor: anchor });
        if !anchor.isEmpty() { ref self.anchors.set(anchor, ix); }
        ref self.attach(ix);
    }

    fn begin(ref self, int kind, bool flow = false, str tag = "", str anchor = "") {
        let ix = self.doc.nodes.len;
        ref self.doc.nodes.push(Node { kind: kind, flow: flow, tag: tag, anchor: anchor });
        if !anchor.isEmpty() { ref self.anchors.set(anchor, ix); }
        ref self.stack.push(ix);
        ref self.pending.push(List<int>());
    }

    fn end(ref self) {
        if self.stack.len == 0 { return; }
        let ix = self.stack[self.stack.len - 1];
        ref self.stack.pop();
        let top = self.pending.len - 1;
        let count = self.pending[top].len;
        self.doc.nodes[ix].first = self.doc.kids.len;
        self.doc.nodes[ix].count = count;
        // an empty collection can only be written in flow style
        if count == 0 { self.doc.nodes[ix].flow = true; }
        for k in self.pending[top].asSlice() { ref self.doc.kids.push(k); }
        ref self.pending.pop();
        ref self.attach(ix);
    }

    // alias refers to the node the anchor was last put on (false if none).
    fn alias(ref self, view str anchor) : bool {
        let at = self.anchors.get(anchor);
        if at == null { return false; }
        ref self.attach(at);
        true
    }

    priv fn attach(ref self, int ix) {
        if self.stack.len == 0 {
            self.doc.root = ix;
            return;
        }
        ref self.pending[self.pending.len - 1].push(ix);
    }

    // value adds a Value.
    fn value(ref self, view Value v) {
        match v {
            Null => ref self.scalar("null", ScalarStyle.Plain),
            Bool(b) => ref self.scalar(b ? "true" : "false", ScalarStyle.Plain),
            Int(i) => ref self.scalar("{i}", ScalarStyle.Plain),
            Float(f) => ref self.scalar(floatText(f), ScalarStyle.Plain),
            Str(s) => ref self.scalar(s, ScalarStyle.Any),
            Seq(items) => {
                ref self.begin(NK_SEQ, items.len == 0);
                for x in items.asSlice() { ref self.value(x); }
                ref self.end();
            },
            Map(es) => {
                ref self.begin(NK_MAP, es.len == 0);
                for e in es.asSlice() {
                    ref self.value(e.key);
                    ref self.value(e.value);
                }
                ref self.end();
            },
            Tagged(t, inner) => {
                let before = self.doc.nodes.len;
                ref self.value(inner[0]);
                // the inner value's own node takes the tag
                if before < self.doc.nodes.len { self.doc.nodes[before].tag = t; }
            },
        }
    }
}

// floatText writes a float so that it reads back as the same float.
fn floatText(f64 f) : str unsafe {
    if f != f { return ".nan"; }
    if f > 1.7976931348623157e308 { return ".inf"; }
    if f < -1.7976931348623157e308 { return "-.inf"; }
    var b = StrBuf.new();
    writeShortestFloat(ref b, f, false);
    let s = ref b.take();
    if s.contains(".") || s.contains("e") || s.contains("E") { return s; }
    "{s}.0"
}

// Emitter writes documents; take() hands the text over.
struct Emitter {
    StrBuf out = StrBuf.new();
    int docs = 0;               // documents written
    bool lastOpen = false;      // the last document ended without "..."
    bool flowOnly = false;      // write every collection in flow style
    int indentStep = 2;
    // the document being written
    priv Doc d = Doc {};
    priv List<int> refs = List<int>();      // how often each node is reached
    priv List<bool> written = List<bool>();
    priv Map<str, bool> usedAnchors = Map<str, bool>();
    priv List<str> anchorOf = List<str>();
    priv int nextAnchor = 1;
    priv bool atRoot = false;               // writing a document's root node
    // building from events
    priv DocBuilder b = DocBuilder {};
    priv bool inDoc = false;
    priv Event docStart = Event { kind: EventKind.DocumentStart };
}

impl Emitter {
    fn new() : Emitter { Emitter {} }

    // take hands over what has been written.
    fn take(ref self) : str { ref self.out.take() }

    // value writes a Value as a document.
    fn value(ref self, view Value v) {
        var b = DocBuilder {};
        ref b.value(v);
        ref self.doc(b.doc);
    }

    // emit takes one event; a document is written once its DocumentEnd comes.
    fn emit(ref self, view Event e) : bool {
        match e.kind {
            StreamStart => {},
            StreamEnd => {},
            DocumentStart => {
                self.b = DocBuilder {};
                self.docStart = e;
                self.inDoc = true;
            },
            DocumentEnd => {
                self.b.doc.explicitStart = !self.docStart.implicit;
                self.b.doc.explicitEnd = !e.implicit;
                self.b.doc.version = self.docStart.version;
                self.b.doc.tags = self.docStart.tags;
                ref self.doc(self.b.doc);
                self.inDoc = false;
            },
            Alias => { return ref self.b.alias(e.anchor); },
            Scalar => ref self.b.scalar(e.value, e.style, e.tag, e.anchor),
            SequenceStart => ref self.b.begin(NK_SEQ, e.flow, e.tag, e.anchor),
            MappingStart => ref self.b.begin(NK_MAP, e.flow, e.tag, e.anchor),
            SequenceEnd => ref self.b.end(),
            MappingEnd => ref self.b.end(),
        }
        true
    }

    // doc writes a document.
    fn doc(ref self, view Doc d) {
        self.d = d;
        let n = d.nodes.len;
        self.refs = List<int>.withCapacity(n);
        self.written = List<bool>.withCapacity(n);
        self.anchorOf = List<str>.withCapacity(n);
        var k = 0;
        while k < n {
            ref self.refs.push(0);
            ref self.written.push(false);
            ref self.anchorOf.push(d.nodes[k].anchor);
            k += 1;
        }
        ref self.usedAnchors.clear();
        for nd in d.nodes.asSlice() { if !nd.anchor.isEmpty() { ref self.usedAnchors.set(nd.anchor, true); } }
        if d.root >= 0 { ref self.countRefs(d.root, 0); }
        // a shared node with no anchor gets one
        k = 0;
        while k < n {
            if self.refs[k] > 1 && self.anchorOf[k].isEmpty() {
                loop {
                    let a = "id{self.nextAnchor:03}";
                    self.nextAnchor += 1;
                    if !self.usedAnchors.has(a) {
                        self.anchorOf[k] = a;
                        ref self.usedAnchors.set(a, true);
                        break;
                    }
                }
            }
            k += 1;
        }
        let directives = !d.version.isEmpty() || d.tags.len > 0;
        if directives && self.lastOpen { ref self.out.write("...\n"); }
        if !d.version.isEmpty() { ref self.out.write("%YAML {d.version}\n"); }
        for t in d.tags.asSlice() { ref self.out.write("%TAG {t.handle} {t.prefix}\n"); }
        let marker = d.explicitStart || directives || self.docs > 0 || d.root < 0;
        if marker { ref self.out.write("---"); }
        if d.root >= 0 && self.isBlockColl(d.root) {
            let withProps = self.hasProps(d.root);
            if withProps && !marker { ref self.out.write("---"); }
            if withProps {
                ref self.out.writeByte(32);
                ref self.props(d.root);
            } else {
                self.written[d.root] = true;
            }
            if marker || withProps { ref self.out.writeByte(10); }
            ref self.block(d.root, 0);
        } else if d.root >= 0 {
            if marker { ref self.out.writeByte(32); }
            self.atRoot = true;
            ref self.inline(d.root, self.indentStep, false);
            self.atRoot = false;
            ref self.out.writeByte(10);
        } else {
            ref self.out.writeByte(10);
        }
        if d.explicitEnd {
            ref self.out.write("...\n");
            self.lastOpen = false;
        } else {
            self.lastOpen = true;
        }
        self.docs += 1;
    }

    priv fn countRefs(ref self, int ix, int depth) {
        self.refs[ix] += 1;
        if self.refs[ix] > 1 || depth > 10000 { return; }
        let nd = self.d.nodes[ix];
        var i = 0;
        while i < nd.count {
            ref self.countRefs(self.d.kids[nd.first + i], depth + 1);
            i += 1;
        }
    }

    priv fn hasProps(view self, int ix) : bool {
        !self.anchorOf[ix].isEmpty() || !self.d.nodes[ix].tag.isEmpty()
    }

    // props writes "&anchor !tag" (and marks the node written); true when
    // it was an alias, written as *anchor instead.
    priv fn props(ref self, int ix) : bool {
        if self.written[ix] && !self.anchorOf[ix].isEmpty() {
            ref self.out.write("*{self.anchorOf[ix]}");
            return true;
        }
        let blockColl = self.isBlockColl(ix);
        self.written[ix] = true;
        var any = false;
        if !self.anchorOf[ix].isEmpty() {
            ref self.out.write("&{self.anchorOf[ix]}");
            any = true;
        }
        let t = self.d.nodes[ix].tag;
        if !t.isEmpty() {
            if any { ref self.out.writeByte(32); }
            ref self.out.write(self.tagText(t));
            any = true;
        }
        // content follows after a space, unless it is an empty plain scalar
        let nd = self.d.nodes[ix];
        if any && !(nd.kind == NK_SCALAR && nd.value.isEmpty() && nd.style == ScalarStyle.Plain) && !blockColl { ref self.out.writeByte(32); }
        false
    }

    priv fn tagText(view self, view str t) : str {
        if t == "!" { return "!"; }
        for td in self.d.tags.asSlice() {
            if t.startsWith(td.prefix) && t.len() > td.prefix.len() && td.prefix != "!" {
                return "{td.handle}{tagSuffix(t.sub(td.prefix.len(), t.len()))}";
            }
        }
        if t.startsWith(TAG_PREFIX) && t.len() > TAG_PREFIX.len() { return "!!{tagSuffix(t.sub(TAG_PREFIX.len(), t.len()))}"; }
        if t.startsWith("!") && !t.sub(1, t.len()).contains("!") && tagSuffix(t.sub(1, t.len())) == t.sub(1, t.len()) { return t; }
        "!<{t}>"
    }

    priv fn pad(ref self, int n) { ref self.out.writeRepeat(32, n); }

    // isBlockColl: a node written in block style over several lines.
    priv fn isBlockColl(view self, int ix) : bool {
        let nd = self.d.nodes[ix];
        nd.kind != NK_SCALAR && !nd.flow && !self.flowOnly && nd.count > 0 && !(self.written[ix] && !self.anchorOf[ix].isEmpty())
    }

    // block writes a block collection at indent, starting at the current
    // position (the caller has written the indentation of its first line).
    priv fn block(ref self, int ix, int indent) {
        let nd = self.d.nodes[ix];
        if nd.kind == NK_SEQ {
            var i = 0;
            while i < nd.count {
                if i > 0 { ref self.pad(indent); }
                ref self.out.write("-");
                ref self.item(self.d.kids[nd.first + i], indent + self.indentStep, true);
                i += 1;
            }
            return;
        }
        var es2 = List<int>();
        // keep merge keys as they were written, not merged
        var i = 0;
        while i < nd.count {
            ref es2.push(self.d.kids[nd.first + i]);
            i += 1;
        }
        i = 0;
        while i + 1 < es2.len {
            if i > 0 { ref self.pad(indent); }
            ref self.entry(es2[i], es2[i + 1], indent);
            i += 2;
        }
    }

    // item writes what follows a "-" (or a "?" or ":" of a complex key).
    priv fn item(ref self, int ix, int indent, bool dash) {
        if self.isBlockColl(ix) {
            if self.hasProps(ix) && !self.written[ix] {
                ref self.out.writeByte(32);
                ref self.props(ix);
                ref self.out.writeByte(10);
                ref self.pad(indent);
                ref self.block(ix, indent);
                return;
            }
            self.written[ix] = true;
            ref self.out.writeByte(32);
            ref self.block(ix, indent);
            return;
        }
        ref self.out.writeByte(32);
        ref self.inline(ix, indent, false);
        ref self.out.writeByte(10);
    }

    // entry writes "key: value" at indent.
    priv fn entry(ref self, int k, int v, int indent) {
        if self.simpleKey(k) {
            let alias = self.keyNeedsSpace(k);
            ref self.inline(k, indent, true);
            // an alias name runs up to a space: "*a :"
            if alias { ref self.out.writeByte(32); }
            ref self.out.writeByte(58);
        } else {
            ref self.out.write("?");
            ref self.item(k, indent + self.indentStep, false);
            ref self.pad(indent);
            ref self.out.write(":");
        }
        if self.isBlockColl(v) {
            if self.hasProps(v) && !self.written[v] {
                ref self.out.writeByte(32);
                ref self.props(v);
            } else {
                self.written[v] = true;
            }
            ref self.out.writeByte(10);
            ref self.pad(indent + self.indentStep);
            ref self.block(v, indent + self.indentStep);
            return;
        }
        ref self.out.writeByte(32);
        ref self.inline(v, indent + self.indentStep, false);
        ref self.out.writeByte(10);
    }

    // keyNeedsSpace: a key that ends with an alias name or a tag (an empty
    // scalar with properties), which a ':' right after would run into.
    priv fn keyNeedsSpace(view self, int k) : bool {
        if self.written[k] && !self.anchorOf[k].isEmpty() { return true; }
        let nd = self.d.nodes[k];
        nd.kind == NK_SCALAR && nd.value.isEmpty() && nd.style == ScalarStyle.Plain && self.hasProps(k)
    }

    // simpleKey: a key that can be written as "key:" on one line.
    priv fn simpleKey(view self, int k) : bool {
        let nd = self.d.nodes[k];
        if self.written[k] && !self.anchorOf[k].isEmpty() { return true; }
        if nd.kind == NK_SCALAR {
            if nd.value.len() > 1000 { return false; }
            let st = self.scalarStyle(nd, true, true);
            return st != ScalarStyle.Literal && st != ScalarStyle.Folded && !nd.value.contains("\n");
        }
        // a flow collection on one line
        (nd.flow || self.flowOnly || nd.count == 0) && self.flowLen(k, 0) < 200
    }

    priv fn flowLen(view self, int ix, int depth) : int {
        let nd = self.d.nodes[ix];
        if depth > 20 { return 1000; }
        if nd.kind == NK_SCALAR { return nd.value.len() + 2; }
        var n = 2;
        var i = 0;
        while i < nd.count {
            n += self.flowLen(self.d.kids[nd.first + i], depth + 1) + 2;
            if n > 1000 { return n; }
            i += 1;
        }
        n
    }

    // inline writes a scalar, an alias or a flow collection on the current line.
    priv fn inline(ref self, int ix, int indent, bool key) {
        if ref self.props(ix) { return; }
        let nd = self.d.nodes[ix];
        if nd.kind == NK_SCALAR {
            ref self.scalar(nd, indent, key, false);
            return;
        }
        ref self.flowColl(ix, indent);
    }

    priv fn flowColl(ref self, int ix, int indent) {
        let nd = self.d.nodes[ix];
        let seq = nd.kind == NK_SEQ;
        ref self.out.writeByte(seq ? u8(91) : u8(123));
        var i = 0;
        while i < nd.count {
            if i > 0 { ref self.out.write(", "); }
            let c = self.d.kids[nd.first + i];
            if seq {
                ref self.flowItem(c, indent, false);
            } else {
                let alias = self.keyNeedsSpace(c);
                ref self.flowItem(c, indent, true);
                if alias { ref self.out.writeByte(32); }
                ref self.out.write(":");
                let v = self.d.kids[nd.first + i + 1];
                let vn = self.d.nodes[v];
                if !(vn.kind == NK_SCALAR && vn.value.isEmpty() && vn.tag.isEmpty() && self.anchorOf[v].isEmpty() && vn.style == ScalarStyle.Plain) {
                    ref self.out.writeByte(32);
                    ref self.flowItem(v, indent, false);
                }
                i += 1;
            }
            i += 1;
        }
        ref self.out.writeByte(seq ? u8(93) : u8(125));
    }

    priv fn flowItem(ref self, int ix, int indent, bool key) {
        if ref self.props(ix) { return; }
        let nd = self.d.nodes[ix];
        if nd.kind == NK_SCALAR {
            ref self.scalar(nd, indent, key, true);
            return;
        }
        ref self.flowColl(ix, indent);
    }

    // scalarStyle picks how a scalar is written.
    priv fn scalarStyle(view self, view Node nd, bool key, bool flow) : ScalarStyle {
        let s = nd.value;
        let st = nd.style;
        if st == ScalarStyle.Plain {
            // written plain before: plain again where that still reads the same
            // (an empty one is written as nothing)
            if s.isEmpty() || plainOk(s, flow || self.flowOnly, key) { return ScalarStyle.Plain; }
            return printable(s) && !s.contains("\n") ? ScalarStyle.SingleQuoted : ScalarStyle.DoubleQuoted;
        }
        let blockOk = !key && !flow && !self.flowOnly && blockScalarOk(s);
        if (st == ScalarStyle.Literal || st == ScalarStyle.Folded) && blockOk { return st; }
        if st == ScalarStyle.SingleQuoted && printable(s) && !s.contains("\n") { return st; }
        if st == ScalarStyle.Any {
            // a string: plain when it reads back as the same string
            let resolvesStr = !nd.tag.isEmpty() || resolvePlain(s) == R_STR;
            if resolvesStr && plainOk(s, flow || self.flowOnly, key) && !ambiguous11(s) { return ScalarStyle.Plain; }
            if s.contains("\n") && blockOk { return ScalarStyle.Literal; }
            if printable(s) && !s.contains("\n") { return ScalarStyle.SingleQuoted; }
            return ScalarStyle.DoubleQuoted;
        }
        ScalarStyle.DoubleQuoted
    }

    priv fn scalar(ref self, view Node nd, int indent, bool key, bool flow) {
        let st = self.scalarStyle(nd, key, flow);
        let s = nd.value;
        if st == ScalarStyle.Plain {
            ref self.out.write(s);
        } else if st == ScalarStyle.SingleQuoted {
            ref self.out.writeByte(39);
            ref self.out.write(s.replace("'", "''"));
            ref self.out.writeByte(39);
        } else if st == ScalarStyle.DoubleQuoted {
            ref doubleQuoted(ref self.out, s);
        } else {
            ref self.blockScalar(s, st == ScalarStyle.Folded, indent);
        }
    }

    // blockScalar writes | or > with its indicators, then the lines at
    // indent (the caller writes the line break after it).
    priv fn blockScalar(ref self, view str s, bool folded, int indent0) {
        let indent = indent0 < 1 ? 1 : indent0;
        ref self.out.writeByte(folded ? u8(62) : u8(124));
        // the indentation indicator counts from the parent's indentation, -1 at the root
        if s.startsWith(" ") || s.startsWith("\n") { ref self.out.write("{self.atRoot ? indent + 1 : self.indentStep}"); }
        var trailing = 0;
        var k = s.len();
        while k > 0 && s.byteAt(k - 1) == 10 {
            trailing += 1;
            k -= 1;
        }
        if trailing == 0 { ref self.out.writeByte(45); }
        if trailing > 1 || (trailing == 1 && k == 0) { ref self.out.writeByte(43); }
        let lines = s.sub(0, k).split("\n");
        // folded: a line break between two lines of text needs an empty
        // line after it, or it would read back as a space
        var lastNormal = false;
        for line in lines {
            let normal = !line.isEmpty() && !line.startsWith(" ") && !line.startsWith("\t");
            if folded && lastNormal && normal { ref self.out.writeByte(10); }
            ref self.out.writeByte(10);
            if !line.isEmpty() {
                ref self.pad(indent);
                ref self.out.write(line);
                lastNormal = normal;
            }
        }
        // kept trailing line breaks past the first
        var t = 1;
        while t < trailing {
            ref self.out.writeByte(10);
            t += 1;
        }
    }
}

// tagSuffix percent-encodes what a tag shorthand can't hold.
fn tagSuffix(view str s) : str {
    var b = StrBuf.new();
    for c in s.chars() {
        let u = u32(c);
        if u > 126 || u <= 32 || c == '!' || c == ',' || c == '[' || c == ']' || c == '\{' || c == '\}' || c == '%' {
            var tmp = StrBuf.new();
            ref tmp.writeChar(c);
            let bs = tmp.str();
            var i = 0;
            while i < bs.len() {
                ref b.write("%{bs.byteAt(i):02X}");
                i += 1;
            }
        } else {
            ref b.writeChar(c);
        }
    }
    ref b.take()
}

// printable: no control characters but tab, no line separators.
fn printable(view str s) : bool {
    for c in s.chars() {
        let u = u32(c);
        if (u < 32 && u != 9 && u != 10) || u == 127 || (u >= 0x80 && u < 0xA0) || u == 0x2028 || u == 0x2029 || u == 0xFEFF || u == 0xFFFE || u == 0xFFFF {
            return false;
        }
    }
    true
}

// blockScalarOk: text a literal or folded scalar can hold as it is.
fn blockScalarOk(view str s) : bool {
    if s.trim().isEmpty() || !printable(s) || s.contains("\r") { return false; }
    // a line of only spaces before the first content line would confuse
    // the indentation; so would trailing spaces on a line of a folded one
    for line in s.split("\n") {
        if !line.isEmpty() && line.trim().isEmpty() { return false; }
    }
    true
}

// plainOk: s written plain reads back as the same text.
fn plainOk(view str s, bool flow, bool key) : bool {
    let n = s.len();
    if n == 0 { return false; }
    let c = s.byteAt(0);
    if c == 32 || c == 9 || s.byteAt(n - 1) == 32 || s.byteAt(n - 1) == 9 { return false; }
    if s.startsWith("---") || s.startsWith("...") { return false; }
    let ind = c == 44 || c == 91 || c == 93 || c == 123 || c == 125 || c == 35 || c == 38 || c == 42 || c == 33 ||
        c == 124 || c == 62 || c == 39 || c == 34 || c == 37 || c == 64 || c == 96;
    if ind { return false; }
    if c == 45 || c == 63 || c == 58 {
        if n == 1 { return false; }
        let d = s.byteAt(1);
        if d == 32 || d == 9 || (flow && (d == 44 || d == 91 || d == 93 || d == 123 || d == 125)) { return false; }
    }
    var i = 0;
    while i < n {
        let b = s.byteAt(i);
        if b < 32 || b == 127 { return false; }
        if b == 58 && (i + 1 == n || s.byteAt(i + 1) == 32 || (flow && isFlowInd(int(s.byteAt(i + 1))))) { return false; }
        if b == 35 && i > 0 && s.byteAt(i - 1) == 32 { return false; }
        if flow && (b == 44 || b == 91 || b == 93 || b == 123 || b == 125) { return false; }
        i += 1;
    }
    if !printable(s) { return false; }
    if key && s == "<<" { return false; }
    true
}

// ambiguous11: plain text YAML 1.1 readers (PyYAML, older libraries)
// would take for something other than a string.
fn ambiguous11(view str s) : bool {
    let l = s.toLower();
    if l == "y" || l == "n" || l == "yes" || l == "no" || l == "on" || l == "off" || l == "=" { return true; }
    let c = s.byteAt(0);
    if (c >= 48 && c <= 57) || c == 43 || c == 45 || c == 46 {
        // sexagesimal, binary, underscores and the like
        for ch in s.chars() {
            let hex = (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F');
            let numeric = ch.isDigit() || ch == '_' || ch == ':' || ch == '.' || ch == '+' || ch == '-' || ch == 'x' || ch == 'o';
            if !hex && !numeric { return false; }
        }
        return true;
    }
    false
}

// doubleQuoted writes s in double quotes with escapes.
fn doubleQuoted(ref StrBuf b, view str s) {
    ref b.writeByte(34);
    for c in s.chars() {
        let u = u32(c);
        if c == '"' { ref b.write("\\\""); }
        else if c == '\\' { ref b.write("\\\\"); }
        else if u == 0 { ref b.write("\\0"); }
        else if u == 7 { ref b.write("\\a"); }
        else if u == 8 { ref b.write("\\b"); }
        else if u == 9 { ref b.write("\\t"); }
        else if u == 10 { ref b.write("\\n"); }
        else if u == 11 { ref b.write("\\v"); }
        else if u == 12 { ref b.write("\\f"); }
        else if u == 13 { ref b.write("\\r"); }
        else if u == 27 { ref b.write("\\e"); }
        else if u == 0x85 { ref b.write("\\N"); }
        else if u == 0xA0 { ref b.write("\\_"); }
        else if u == 0x2028 { ref b.write("\\L"); }
        else if u == 0x2029 { ref b.write("\\P"); }
        else if u < 32 || u == 127 || (u >= 0x80 && u < 0xA0) { ref b.write("\\x{u:02X}"); }
        else if u == 0xFEFF || u == 0xFFFE || u == 0xFFFF { ref b.write("\\u{u:04X}"); }
        else { ref b.writeChar(c); }
    }
    ref b.writeByte(34);
}
