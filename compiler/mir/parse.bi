// parse: reads a module in the text format print produces (a port of
// compiler/ir/parse.go). Value and block ids are those of the text; ids
// that do not occur are values and blocks outside every block. Errors
// panic with the line number ("ir.Parse: line N: ...").

import util;
import mir.ir;

struct Parser {
    List<str> lines;
    int i;
    int ln;
}

// lex is a lexer over one line.
struct Lex {
    str s;
    int i;
}

fn fail(view Parser p, str msg) { panic("ir.Parse: line {p.ln}: {msg}"); }

// parseModule reads a module (Go's Parse).
fn parseModule(view str src) : ir.Module {
    var p = Parser { lines: splitLines(src), i: 0, ln: 0 };
    var m = ir.newModule();
    while true {
        let line = ref p.next();
        if p.i > p.lines.len() || line == "" { break; }
        var l = Lex { s: line, i: 0 };
        let kw = ref l.word();
        if kw == "entry" {
            let w = ref l.word();
            m.entry = trimPrefix(w, "@");
        } else if kw == "lib" {
            let s = ref l.quoted(p);
            ref m.libs.push(s);
        } else if kw == "global" {
            let g = parseGlobal(p, ref l);
            ref m.addGlobal(g);
        } else if kw == "import" {
            let w = ref l.word();
            if w != "func" { fail(p, "expected func after import, got \"{w}\""); }
            let f = funcHeader(p, ref l, true);
            let id = m.funcs.len();
            ref m.funcIdx.put(f.name, id);
            ref m.funcs.push(f);
        } else if kw == "func" {
            var f = funcHeader(p, ref l, false);
            funcBody(ref p, ref m, ref f);
            let id = m.funcs.len();
            ref m.funcIdx.put(f.name, id);
            ref m.funcs.push(f);
        } else {
            fail(p, "unexpected \"{kw}\"");
        }
    }
    m
}

fn splitLines(view str src) : List<str> {
    var out = List<str>();
    var st = 0;
    var i = 0;
    while i < src.len() {
        if src.byteAt(i) == 10 {
            ref out.push(src.sub(st, i));
            st = i + 1;
        }
        i += 1;
    }
    ref out.push(src.sub(st, src.len()));
    out
}

fn isSpace(int c) : bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }

fn trimSpace(view str s) : str {
    var a = 0;
    var b = s.len();
    while a < b && isSpace(int(s.byteAt(a))) { a += 1; }
    while b > a && isSpace(int(s.byteAt(b - 1))) { b -= 1; }
    s.sub(a, b)
}

fn hasPrefix(view str s, view str p) : bool { s.len() >= p.len() && s.sub(0, p.len()) == p }
fn hasSuffix(view str s, view str p) : bool { s.len() >= p.len() && s.sub(s.len() - p.len(), s.len()) == p }
fn trimPrefix(view str s, view str p) : str { if hasPrefix(s, p) { s.sub(p.len(), s.len()) } else { s } }

fn indexByte(view str s, int c) : int {
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == c { return i; }
        i += 1;
    }
    -1
}

fn lastIndexByte(view str s, int c) : int {
    var i = s.len() - 1;
    while i >= 0 {
        if int(s.byteAt(i)) == c { return i; }
        i -= 1;
    }
    -1
}

fn index(view str s, view str sub) : int {
    var i = 0;
    while i + sub.len() <= s.len() {
        if s.sub(i, i + sub.len()) == sub { return i; }
        i += 1;
    }
    -1
}

fn lastIndex(view str s, view str sub) : int {
    var i = s.len() - sub.len();
    while i >= 0 {
        if s.sub(i, i + sub.len()) == sub { return i; }
        i -= 1;
    }
    -1
}

// atoi parses a decimal integer with an optional sign; ok is false for
// anything else (Go's strconv.Atoi / ParseInt base 10).
struct IntRes {
    int v;
    bool ok;
}

fn atoi(view str s) : IntRes {
    var i = 0;
    var neg = false;
    if s.len() > 0 && (s.byteAt(0) == 45 || s.byteAt(0) == 43) {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    if i >= s.len() { return IntRes { v: 0, ok: false }; }
    var v = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return IntRes { v: 0, ok: false }; }
        v = v * 10 + (c - 48);
        i += 1;
    }
    if neg { v = -v; }
    IntRes { v: v, ok: true }
}

fn mustInt(view Parser p, view str s) : int {
    let r = atoi(s);
    if !r.ok { fail(p, "strconv: invalid syntax \"{s}\""); }
    r.v
}

impl Parser {
    // next returns the next non-blank, non-comment line, trimmed ("" with
    // i past the end at the end of the input).
    fn next(ref self) : str {
        while self.i < self.lines.len() {
            let l = self.lines[self.i];
            self.i += 1;
            self.ln = self.i;
            let t = trimSpace(l);
            if t == "" || hasPrefix(t, "#") || hasPrefix(t, "//") { continue; }
            return t;
        }
        self.i = self.lines.len() + 1;
        ""
    }
}

impl Lex {
    fn skip(ref self) {
        while self.i < self.s.len() && (self.s.byteAt(self.i) == 32 || self.s.byteAt(self.i) == 9) { self.i += 1; }
    }

    fn eof(ref self) : bool {
        ref self.skip();
        self.i >= self.s.len()
    }

    fn peek(ref self) : int {
        ref self.skip();
        if self.i < self.s.len() { return int(self.s.byteAt(self.i)); }
        0
    }

    // word reads a token up to whitespace or one of "(),[]".
    fn word(ref self) : str {
        ref self.skip();
        let st = self.i;
        while self.i < self.s.len() {
            let c = int(self.s.byteAt(self.i));
            if c == 32 || c == 9 || c == 40 || c == 41 || c == 44 || c == 91 || c == 93 { break; }
            if c == 34 {
                let end = quotedEnd(self.s, self.i);
                if end < 0 {
                    self.i = self.s.len();
                    break;
                }
                self.i = end;
                continue;
            }
            self.i += 1;
        }
        self.s.sub(st, self.i)
    }

    fn expect(ref self, view Parser p, int c) {
        if ref self.peek() != c { fail(p, "expected '{c}' at \"{self.s.sub(self.i, self.s.len())}\""); }
        self.i += 1;
    }

    fn quoted(ref self, view Parser p) : str {
        ref self.skip();
        let end = quotedEnd(self.s, self.i);
        if end < 0 { fail(p, "bad string"); }
        let q = self.s.sub(self.i, end);
        self.i = end;
        unquoteStr(p, q)
    }
}

// quotedEnd returns the index just after the quoted string starting at i
// (-1 if there is none).
fn quotedEnd(view str s, int i) : int {
    if i >= s.len() || s.byteAt(i) != 34 { return -1; }
    var j = i + 1;
    while j < s.len() {
        let c = s.byteAt(j);
        if c == 92 {
            j += 2;
            continue;
        }
        if c == 34 { return j + 1; }
        j += 1;
    }
    -1
}

fn hexDigit(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}

fn pushRune(ref List<u8> out, int r) {
    if r < 128 {
        ref out.push(u8(r));
    } else if r < 2048 {
        ref out.push(u8(192 | (r >> 6)));
        ref out.push(u8(128 | (r & 63)));
    } else if r < 65536 {
        ref out.push(u8(224 | (r >> 12)));
        ref out.push(u8(128 | ((r >> 6) & 63)));
        ref out.push(u8(128 | (r & 63)));
    } else {
        ref out.push(u8(240 | (r >> 18)));
        ref out.push(u8(128 | ((r >> 12) & 63)));
        ref out.push(u8(128 | ((r >> 6) & 63)));
        ref out.push(u8(128 | (r & 63)));
    }
}

// unquote decodes a Go double-quoted string literal (strconv.Unquote).
fn unquote(view Parser p, view str q) : List<u8> {
    if q.len() < 2 || q.byteAt(0) != 34 || q.byteAt(q.len() - 1) != 34 { fail(p, "invalid syntax {q}"); }
    var out = List<u8>();
    var i = 1;
    let n = q.len() - 1;
    while i < n {
        let c = int(q.byteAt(i));
        if c != 92 {
            ref out.push(u8(c));
            i += 1;
            continue;
        }
        i += 1;
        let e = int(q.byteAt(i));
        i += 1;
        if e == 97 { ref out.push(u8(7)); }
        else if e == 98 { ref out.push(u8(8)); }
        else if e == 102 { ref out.push(u8(12)); }
        else if e == 110 { ref out.push(u8(10)); }
        else if e == 114 { ref out.push(u8(13)); }
        else if e == 116 { ref out.push(u8(9)); }
        else if e == 118 { ref out.push(u8(11)); }
        else if e == 92 { ref out.push(u8(92)); }
        else if e == 34 { ref out.push(u8(34)); }
        else if e == 39 { ref out.push(u8(39)); }
        else if e == 120 {
            ref out.push(u8(hexDigit(int(q.byteAt(i))) * 16 + hexDigit(int(q.byteAt(i + 1)))));
            i += 2;
        } else if e == 117 || e == 85 {
            let nd = if e == 117 { 4 } else { 8 };
            var r = 0;
            var k = 0;
            while k < nd {
                r = r * 16 + hexDigit(int(q.byteAt(i + k)));
                k += 1;
            }
            i += nd;
            pushRune(ref out, r);
        } else if e >= 48 && e <= 55 {
            let r = (e - 48) * 64 + (int(q.byteAt(i)) - 48) * 8 + (int(q.byteAt(i + 1)) - 48);
            i += 2;
            ref out.push(u8(r));
        } else {
            fail(p, "invalid escape in {q}");
        }
    }
    out
}

fn unquoteStr(view Parser p, view str q) : str {
    let bs = unquote(p, q);
    var sb = StrBuf.new();
    for b in bs { ref sb.writeByte(b); }
    sb.str()
}

fn parseType(view Parser p, view str s) : int {
    var t = 0;
    while t < ir.TYPE_COUNT {
        if ir.typeName(t) == s { return t; }
        t += 1;
    }
    fail(p, "unknown type \"{s}\"");
    ir.VOID
}

fn parseGlobal(view Parser p, ref Lex l) : ir.Global {
    var g = ir.newGlobal("", 0, 0);
    let name = ref l.word();
    if !hasPrefix(name, "@") { fail(p, "bad global name \"{name}\""); }
    g.name = name.sub(1, name.len());
    while !(ref l.eof()) {
        let w = ref l.word();
        if hasPrefix(w, "size=") {
            g.size = mustInt(p, w.sub(5, w.len()));
        } else if hasPrefix(w, "align=") {
            g.align = mustInt(p, w.sub(6, w.len()));
        } else if w == "ro" {
            g.readOnly = true;
        } else if w == "import" {
            g.linkage = ir.LINK_IMPORT;
        } else if hasPrefix(w, "lib=") {
            g.lib = unquoteStr(p, w.sub(4, w.len()));
        } else if hasPrefix(w, "data=") {
            g.data = unquote(p, w.sub(5, w.len()));
            g.hasData = true;
        } else if hasPrefix(w, "reloc=") {
            let r = w.sub(6, w.len());
            let colon = indexByte(r, 58);
            let plus = lastIndexByte(r, 43);
            if colon < 0 || plus < colon || r.byteAt(colon + 1) != 64 { fail(p, "bad reloc \"{w}\""); }
            ref g.relOff.push(mustInt(p, r.sub(0, colon)));
            ref g.relSym.push(r.sub(colon + 2, plus));
            ref g.relAddend.push(mustInt(p, r.sub(plus + 1, r.len())));
        } else {
            fail(p, "unexpected \"{w}\" in global");
        }
    }
    g
}

// sigHead parses "(t, t) ret".
fn sigHead(view Parser p, ref Lex l) : ir.Sig {
    var ps = List<int>();
    ref l.expect(p, 40);
    while ref l.peek() != 41 {
        let w = ref l.word();
        ref ps.push(parseType(p, w));
        if ref l.peek() == 44 { l.i += 1; }
    }
    l.i += 1;
    let w = ref l.word();
    let rt = parseType(p, w);
    ir.newSig(ps, rt)
}

fn parseClass(view Parser p, view str s, int i) : int {
    if s.len() != 2 { fail(p, "bad classes \"{s}\""); }
    int(s.byteAt(i)) - 48
}

// indexedAttr reports whether w is pre, an argument index and "=".
fn indexedAttr(view str w, view str pre) : bool {
    let eq = indexByte(w, 61);
    if !hasPrefix(w, pre) || eq <= pre.len() { return false; }
    var i = pre.len();
    while i < eq {
        let c = w.byteAt(i);
        if c < 48 || c > 57 { return false; }
        i += 1;
    }
    true
}

// Hfa is a parsed HFA (count, element type, 4 member offsets).
struct Hfa {
    int n;
    int elem;
    List<int> off;
}

// parseHFA parses hfaString's format.
fn parseHFA(view Parser p, view str w) : Hfa {
    let x = indexByte(w, 120);
    if x < 0 { fail(p, "bad hfa \"{w}\""); }
    let nr = atoi(w.sub(0, x));
    let n = nr.v;
    if !nr.ok || n < 1 || n > 4 { fail(p, "bad hfa \"{w}\""); }
    var rest = w.sub(x + 1, w.len());
    var offs = "";
    let at = indexByte(rest, 64);
    if at >= 0 {
        offs = rest.sub(at + 1, rest.len());
        rest = rest.sub(0, at);
    }
    let t = parseType(p, rest);
    if !ir.isFloat(t) { fail(p, "bad hfa \"{w}\""); }
    var h = Hfa { n: n, elem: t, off: util.ints(4, 0) };
    var i = 0;
    while i < n {
        h.off[i] = i * ir.size(t);
        i += 1;
    }
    if offs != "" {
        var parts = List<str>();
        var st = 0;
        var j = 0;
        while j <= offs.len() {
            if j == offs.len() || offs.byteAt(j) == 46 {
                ref parts.push(offs.sub(st, j));
                st = j + 1;
            }
            j += 1;
        }
        if parts.len() != n { fail(p, "bad hfa \"{w}\""); }
        i = 0;
        while i < n {
            let o = atoi(parts[i]);
            if !o.ok || o.v < 0 || o.v > 65535 { fail(p, "bad hfa \"{w}\""); }
            h.off[i] = o.v;
            i += 1;
        }
    }
    h
}

// setArgInfo replaces parameter idx's C ABI information.
fn setArgInfo(ref ir.Sig s, int idx, int class, int sz, int c0, int c1) {
    s.aiClass[idx] = class;
    s.aiSize[idx] = sz;
    s.aiC0[idx] = c0;
    s.aiC1[idx] = c1;
    s.aiAlign[idx] = 0;
    s.aiHfaN[idx] = 0;
    s.aiHfaElem[idx] = ir.VOID;
    var k = 0;
    while k < 4 {
        s.aiHfaOff[4 * idx + k] = 0;
        k += 1;
    }
}

// sigAttr tries to apply one signature suffix word; it reports false if w
// is not a signature attribute.
fn sigAttr(view Parser p, ref ir.Sig s, view str w) : bool {
    if w == "cabi" {
        s.cabi = true;
    } else if w == "variadic" {
        s.variadic = true;
    } else if w == "retmem" {
        s.retMem = true;
    } else if hasPrefix(w, "retmem=") {
        s.retMem = true;
        s.retSize = mustInt(p, w.sub(7, w.len()));
    } else if hasPrefix(w, "rethfa=") {
        let h = parseHFA(p, w.sub(7, w.len()));
        s.retHfaN = h.n;
        s.retHfaElem = h.elem;
        s.retHfaOff = h.off;
    } else if indexedAttr(w, "hfa") || indexedAttr(w, "align") {
        let eq = indexByte(w, 61);
        var pre = "hfa";
        if w.byteAt(0) == 97 { pre = "align"; }
        let ir0 = atoi(w.sub(pre.len(), eq));
        let idx = ir0.v;
        if !ir0.ok || idx < 0 || idx >= s.aiClass.len() { fail(p, "bad \"{w}\" (it follows its arg{idx}=)"); }
        if pre == "hfa" {
            let h = parseHFA(p, w.sub(eq + 1, w.len()));
            s.aiHfaN[idx] = h.n;
            s.aiHfaElem[idx] = h.elem;
            var k = 0;
            while k < 4 {
                s.aiHfaOff[4 * idx + k] = h.off[k];
                k += 1;
            }
        } else {
            s.aiAlign[idx] = mustInt(p, w.sub(eq + 1, w.len()));
        }
    } else if hasPrefix(w, "retstruct=") {
        let r = w.sub(10, w.len());
        let i = indexByte(r, 58);
        if i < 0 { fail(p, "bad \"{w}\""); }
        let cs = r.sub(i + 1, r.len());
        s.retStruct = true;
        s.retSize = mustInt(p, r.sub(0, i));
        s.retC0 = parseClass(p, cs, 0);
        s.retC1 = parseClass(p, cs, 1);
    } else if hasPrefix(w, "arg") && indexByte(w, 61) >= 0 {
        let eq = indexByte(w, 61);
        let ar = atoi(w.sub(3, eq));
        if !ar.ok { return false; }
        let idx = ar.v;
        let rest = w.sub(eq + 1, w.len());
        var parts = List<str>();
        var st = 0;
        var j = 0;
        while j <= rest.len() {
            if j == rest.len() || rest.byteAt(j) == 58 {
                ref parts.push(rest.sub(st, j));
                st = j + 1;
            }
            j += 1;
        }
        var class = 0;
        var sz = 0;
        var c0 = 0;
        var c1 = 0;
        if parts[0] == "regs" && parts.len() == 3 {
            class = ir.ARG_STRUCTREGS;
            sz = mustInt(p, parts[1]);
            c0 = parseClass(p, parts[2], 0);
            c1 = parseClass(p, parts[2], 1);
        } else if parts[0] == "mem" && parts.len() == 2 {
            class = ir.ARG_STRUCTMEM;
            sz = mustInt(p, parts[1]);
        } else {
            fail(p, "bad \"{w}\"");
        }
        var want = s.params.len();
        if idx + 1 > want { want = idx + 1; }
        while s.aiClass.len() < want { ref s.addArgInfo(ir.ARG_SCALAR, 0, 0, 0, 0, 0, ir.VOID, List<int>()); }
        setArgInfo(ref s, idx, class, sz, c0, c1);
    } else {
        return false;
    }
    true
}

fn funcHeader(view Parser p, ref Lex l, bool imp) : ir.Func {
    let name = ref l.word();
    if !hasPrefix(name, "@") { fail(p, "bad function name \"{name}\""); }
    var sig = sigHead(p, ref l);
    var f = ir.emptyFunc(name.sub(1, name.len()), sig.params, sig.ret);
    if imp {
        f.linkage = ir.LINK_IMPORT;
        f.abi = ir.ABI_C;
    }
    while !(ref l.eof()) {
        if ref l.peek() == 123 && !imp {
            l.i += 1;
            break;
        }
        let w = ref l.word();
        if sigAttr(p, ref sig, w) { continue; }
        if w == "export" {
            f.linkage = ir.LINK_EXPORT;
        } else if w == "noreturn" {
            f.noReturn = true;
        } else if w == "inline" {
            f.inlineHint = true;
        } else if w == "noinline" {
            f.noInline = true;
        } else if hasPrefix(w, "lib=") {
            f.lib = unquoteStr(p, w.sub(4, w.len()));
        } else {
            fail(p, "unexpected \"{w}\" in function header");
        }
    }
    if sig.cabi { f.abi = ir.ABI_C; }
    f.sig = sig;
    f
}

fn parseRef(view str w, int pre) : int {
    if w.len() < 2 || int(w.byteAt(0)) != pre { return -1; }
    let r = atoi(w.sub(1, w.len()));
    if !r.ok || r.v < 0 || w.byteAt(1) == 43 || w.byteAt(1) == 45 { return -1; }
    r.v
}

// a value being parsed: its fields, filled into the function at the end
struct PVal {
    int id;
    int block;
    int op;
    int t;
    int auxInt;
    f64 auxFloat;
    int aux2;
    str sym;
    int sig;
    int pos;
    List<int> args;
}

// a block being parsed
struct PBlock {
    int id;
    int kind;
    List<int> vals;
    List<int> ctrls;
    List<int> preds;
    List<int> succs;
    List<int> switchVals;
    int likely;
}

fn funcBody(ref Parser p, ref ir.Module m, ref ir.Func f) {
    var pvs = List<PVal>();
    var pbs = List<PBlock>();
    var maxV = -1;
    var maxB = -1;
    var vdef = util.IntMap.new();
    var bdef = util.IntMap.new();
    var bref = List<int>();
    while true {
        let line = ref p.next();
        if p.i > p.lines.len() { fail(p, "missing }"); }
        if line == "}" { break; }
        var l = Lex { s: line, i: 0 };
        let first = ref l.word();
        // block header "bN:" with optional "<- bP ..."
        if hasSuffix(first, ":") && hasPrefix(first, "b") {
            let id = parseRef(first.sub(0, first.len() - 1), 98);
            if id < 0 { fail(p, "bad block label \"{first}\""); }
            if bdef.get(id) >= 0 { fail(p, "duplicate block b{id}"); }
            ref bdef.put(id, pbs.len());
            if id > maxB { maxB = id; }
            var pb = PBlock { id: id, kind: 0, vals: List<int>(), ctrls: List<int>(), preds: List<int>(), succs: List<int>(), switchVals: List<int>(), likely: 0 };
            if !(ref l.eof()) {
                let w = ref l.word();
                if w != "<-" { fail(p, "unexpected \"{w}\" after block label"); }
                while !(ref l.eof()) {
                    let pw = ref l.word();
                    let pid = parseRef(pw, 98);
                    if pid < 0 { fail(p, "bad pred list"); }
                    ref pb.preds.push(pid);
                    ref bref.push(pid);
                }
            }
            ref pbs.push(pb);
            continue;
        }
        if pbs.len() == 0 { fail(p, "value outside a block"); }
        let cur = pbs.len() - 1;
        // value "vN:type = Op ..."
        if hasPrefix(first, "v") && indexByte(first, 58) >= 0 {
            let c = indexByte(first, 58);
            let id = parseRef(first.sub(0, c), 118);
            if id < 0 { fail(p, "bad value \"{first}\""); }
            let t = parseType(p, first.sub(c + 1, first.len()));
            if ref l.word() != "=" { fail(p, "expected = in value"); }
            if vdef.get(id) >= 0 { fail(p, "duplicate value v{id}"); }
            ref vdef.put(id, pvs.len());
            if id > maxV { maxV = id; }
            var pv = PVal { id: id, block: pbs[cur].id, op: 0, t: t, auxInt: 0, auxFloat: 0.0, aux2: 0, sym: "", sig: -1, pos: 0, args: List<int>() };
            parseValueRest(p, ref m, ref f, ref l, ref pv);
            ref pbs[cur].vals.push(id);
            ref pvs.push(pv);
            continue;
        }
        // terminator
        var kind = -1;
        var k = 0;
        while k <= ir.BLOCK_SWITCH {
            if ir.blockKindName(k) == first { kind = k; }
            k += 1;
        }
        if kind < 0 { fail(p, "unexpected \"{first}\""); }
        pbs[cur].kind = kind;
        while !(ref l.eof()) {
            if ref l.peek() == 91 {
                l.i += 1;
                let nw = ref l.word();
                let n = mustInt(p, nw);
                ref l.expect(p, 93);
                ref pbs[cur].switchVals.push(n);
                continue;
            }
            let w = ref l.word();
            if w == "->" {
                while !(ref l.eof()) {
                    let sw = ref l.word();
                    if hasPrefix(sw, "likely=") {
                        pbs[cur].likely = mustInt(p, sw.sub(7, sw.len()));
                        continue;
                    }
                    let sid = parseRef(sw, 98);
                    if sid < 0 { fail(p, "bad successor \"{sw}\""); }
                    ref pbs[cur].succs.push(sid);
                    ref bref.push(sid);
                }
                break;
            }
            if hasPrefix(w, "likely=") {
                pbs[cur].likely = mustInt(p, w.sub(7, w.len()));
                continue;
            }
            let id = parseRef(w, 118);
            if id < 0 { fail(p, "bad control \"{w}\""); }
            ref pbs[cur].ctrls.push(id);
        }
    }
    // resolve
    for b in bref {
        if bdef.get(b) < 0 { fail(p, "block b{b} referenced but not defined"); }
    }
    if pbs.len() == 0 { fail(p, "no blocks"); }
    for pv in pvs {
        for a in pv.args {
            if vdef.get(a) < 0 { fail(p, "v{pv.id} uses undefined v{a}"); }
        }
    }
    for pb in pbs {
        for c in pb.ctrls {
            if vdef.get(c) < 0 { fail(p, "b{pb.id} control uses undefined v{c}"); }
        }
    }
    // build the function: ids 0..maxV and 0..maxB, the defined ones placed
    var i = 0;
    while i <= maxV {
        ref f.newValue0(ir.OP_INVALID, ir.VOID);
        i += 1;
    }
    i = 0;
    while i <= maxB {
        ref f.newBlock(ir.BLOCK_PLAIN);
        i += 1;
    }
    f.blocks = List<int>();
    for pv in pvs {
        let v = pv.id;
        f.vOp[v] = pv.op;
        f.vType[v] = pv.t;
        f.vAuxInt[v] = pv.auxInt;
        f.vAuxFloat[v] = pv.auxFloat;
        f.vAux2[v] = pv.aux2;
        f.vSym[v] = pv.sym;
        f.vSig[v] = pv.sig;
        f.vPos[v] = pv.pos;
        f.vBlock[v] = pv.block;
        f.vArgs[v] = pv.args;
    }
    for pb in pbs {
        let b = pb.id;
        ref f.blocks.push(b);
        f.bKind[b] = pb.kind;
        f.bValues[b] = pb.vals;
        f.bControls[b] = pb.ctrls;
        f.bPreds[b] = pb.preds;
        f.bSuccs[b] = pb.succs;
        f.bSwitchVals[b] = pb.switchVals;
        f.bLikely[b] = pb.likely;
    }
    f.paramValues = util.ints(f.params.len(), -1);
    for v in f.bValues[f.blocks[0]] {
        if f.vOp[v] == ir.OP_PARAM && f.vAuxInt[v] >= 0 && f.vAuxInt[v] < f.paramValues.len() { f.paramValues[f.vAuxInt[v]] = v; }
    }
    ref f.computeUses();
}

// parseFloatText is strconv.ParseFloat(w, 64) for the formats print uses.
fn parseFloatText(view str w) : f64 {
    if w == "+Inf" || w == "Inf" { return core.bitcast<f64>(9218868437227405312); }
    if w == "-Inf" { return core.bitcast<f64>(-4503599627370496); }
    if w == "NaN" { return core.bitcast<f64>(9221120237041090561); }
    core.bitcast<f64>(util.parseFloat(w, false))
}

// parseValueRest parses "Op [aux] @sym sig... vA vB ; pos".
fn parseValueRest(view Parser p, ref ir.Module m, ref ir.Func f, ref Lex l, ref PVal v) {
    let opName = ref l.word();
    let op = ir.opByName(opName);
    if op == ir.OP_INVALID { fail(p, "unknown op \"{opName}\""); }
    v.op = op;
    // position comment
    let k = index(l.s.sub(l.i, l.s.len()), " ; ");
    if k >= 0 {
        v.pos = parsePos(ref m, l.s.sub(l.i + k + 3, l.s.len()));
        l.s = l.s.sub(0, l.i + k);
    }
    if op == ir.OP_CONST || op == ir.OP_PARAM || op == ir.OP_ICMP || op == ir.OP_FCMP || op == ir.OP_ALLOCA || op == ir.OP_VEXTRACT || op == ir.OP_VSHUFFLE || op == ir.OP_CPUID || op == ir.OP_VOP {
        ref l.expect(p, 91);
        let w = ref l.word();
        if op == ir.OP_CONST {
            if ir.isFloat(v.t) { v.auxFloat = parseFloatText(w); } else { v.auxInt = mustInt(p, w); }
        } else if op == ir.OP_PARAM || op == ir.OP_VEXTRACT || op == ir.OP_VSHUFFLE || op == ir.OP_CPUID || op == ir.OP_VOP {
            v.auxInt = mustInt(p, w);
        } else if op == ir.OP_ICMP || op == ir.OP_FCMP {
            let pr = ir.predByName(w);
            if pr < 0 { fail(p, "unknown predicate \"{w}\""); }
            v.auxInt = pr;
        } else {
            v.auxInt = mustInt(p, w);
            ref l.expect(p, 44);
            let aw = ref l.word();
            v.aux2 = mustInt(p, aw);
        }
        ref l.expect(p, 93);
    } else if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        let w = ref l.word();
        if !hasPrefix(w, "@") { fail(p, "expected symbol"); }
        v.sym = w.sub(1, w.len());
    } else if op == ir.OP_CALL || op == ir.OP_CALLIND {
        if op == ir.OP_CALL {
            let w = ref l.word();
            if !hasPrefix(w, "@") { fail(p, "expected callee symbol"); }
            v.sym = w.sub(1, w.len());
        }
        var s = sigHead(p, ref l);
        while !(ref l.eof()) {
            let save = l.i;
            let w = ref l.word();
            if parseRef(w, 118) >= 0 {
                l.i = save;
                break;
            }
            if !sigAttr(p, ref s, w) { fail(p, "unexpected \"{w}\" in call"); }
        }
        v.sig = ref f.addSig(s);
    }
    while !(ref l.eof()) {
        let w = ref l.word();
        let id = parseRef(w, 118);
        if id < 0 { fail(p, "bad argument \"{w}\""); }
        ref v.args.push(id);
    }
}

// parsePos reads a position as posString prints it: file:line:col with an
// optional " inl=N". Text it can't read becomes a position in a file of
// that name (line 0).
fn parsePos(ref ir.Module m, view str s0) : int {
    var s = s0;
    var inl = 0;
    let k = lastIndex(s, " inl=");
    if k >= 0 {
        let n = atoi(s.sub(k + 5, s.len()));
        if n.ok {
            inl = n.v;
            s = s.sub(0, k);
        }
    }
    let c2 = lastIndexByte(s, 58);
    if c2 >= 0 {
        let c1 = lastIndexByte(s.sub(0, c2), 58);
        if c1 >= 0 {
            let line = atoi(s.sub(c1 + 1, c2));
            let col = atoi(s.sub(c2 + 1, s.len()));
            if line.ok && col.ok {
                let file = ref m.fileIndex(s.sub(0, c1));
                return ir.mkPos(file, line.v, col.v, inl);
            }
        }
    }
    let file = ref m.fileIndex(s);
    ir.mkPos(file, 0, 0, inl)
}
