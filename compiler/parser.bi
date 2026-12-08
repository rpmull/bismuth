// parser: recursive descent from tokens to the syntax tree, for the whole
// language (a port of the reference compiler's parser.go). Errors are
// recorded rather than fatal, so speculative parses (type arguments, typed
// let bindings) can back out; parseFile reports the first error.

import lexer;
import ast;
import util;

struct Parser {
    lexer.Tokens t;
    int p;
    str src;
    int file;
    int base;
    int noStruct;
    bool bad;
    int errOff;
    str errMsg;
    bool specOk;
    bool patIsChar;
    int arrows;
    int arrowOff;
    bool nested;
    // function bodies written the old way, `-> ...` (Go's ArrowBody), for
    // bic fmt --fix: the arrow's offset, ARROW_*, the ';' after the body
    // (-1 for none), an expression body's last token and whether it spans
    // lines
    List<int> arrowAt;
    List<int> arrowKind;
    List<int> arrowSemi;
    List<int> arrowEnd;
    List<bool> arrowMulti;
    // every error, in order (soft mode reports them all, as Go's parser
    // does; the first is also in bad, errOff and errMsg)
    List<int> errOffs;
    List<str> errMsgs;
    // soft: lexing errors (escapes, interpolations) were reported by the
    // lexer, as Go's lexer reports them
    bool soft;
    // rel: the positions of a string nested in an interpolation are
    // relative to the enclosing interpolation's text, as in Go (relLine,
    // relCol: where this text starts in it, from 0; see REL_POS)
    bool rel;
    int relLine;
    int relCol;
}

const ARROW_BLOCK = 0;   // -> { ... }
const ARROW_UNSAFE = 1;  // -> unsafe { ... }
const ARROW_EXPR = 2;    // -> expr;

// precedence levels, as in the reference compiler
const PREC_COALESCE = 1;
const PREC_OR = 2;
const PREC_AND = 3;
const PREC_CMP = 4;
const PREC_RANGE = 5;
const PREC_BITOR = 6;
const PREC_BITXOR = 7;
const PREC_BITAND = 8;
const PREC_SHIFT = 9;
const PREC_ADD = 10;
const PREC_MUL = 11;

// binary operator codes stored in N_BINARY.a (lexer punct kinds, plus SHR)
const OP_SHR = 200;
// x >>= n: the lexer gives '>' then '>=' (so generics can close with >>)
const OP_SHREQ = 201;

impl Parser {
    // ---------------------------------------------------------------- tokens

    fn kind(view self) : int { self.t.kind[self.p] }
    fn kindAt(view self, int k) : int {
        let j = self.p + k;
        if j < self.t.kind.len() { self.t.kind[j] } else { lexer.T_EOF }
    }
    fn pos(view self) : int { self.file * 4294967296 + self.offOf(self.t.at[self.p]) }

    // offOf is the position offset of source offset at.
    fn offOf(view self, int at) : int {
        if !self.rel { return self.base + at; }
        var l = 0;
        var c = 0;
        var i = 0;
        while i < at && i < self.src.len() {
            if self.src.byteAt(i) == 10 {
                l += 1;
                c = 0;
            } else {
                c += 1;
            }
            i += 1;
        }
        if l == 0 { return ast.REL_POS + self.relLine * 65536 + self.relCol + c; }
        ast.REL_POS + (self.relLine + l) * 65536 + c
    }
    fn text(view self) : str { self.src.sub(self.t.start[self.p], self.t.end[self.p]) }
    fn textAt(view self, int k) : str {
        let j = self.p + k;
        if j >= self.t.kind.len() { return ""; }
        self.src.sub(self.t.start[j], self.t.end[j])
    }
    fn adv(ref self) {
        if self.p < self.t.kind.len() - 1 { self.p += 1; }
    }

    fn fail(ref self, str msg) { ref self.failAt(self.offOf(self.t.at[self.p]), msg); }

    fn failAt(ref self, int off, str msg) {
        ref self.errOffs.push(off);
        ref self.errMsgs.push(msg);
        if !self.bad {
            self.bad = true;
            self.errOff = off;
            self.errMsg = msg;
        }
    }

    // errCount and restoreErrors back speculative parses out.
    fn errCount(view self) : int { self.errOffs.len() }

    fn restoreErrors(ref self, int n) {
        while self.errOffs.len() > n {
            ref self.errOffs.pop();
            ref self.errMsgs.pop();
        }
        if n == 0 { self.bad = false; }
    }

    // nodeOff is the source offset of a node's position.
    fn nodeOff(view self, view ast.Ast tr, int n) : int { tr.pos[n] % 4294967296 }

    fn describe(view self) : str {
        let k = self.kind();
        if k == lexer.T_EOF { return "end of file"; }
        if k == lexer.T_STR || k == lexer.T_RAW { return "string literal"; }
        if k == lexer.T_CHAR { return "char literal"; }
        "'{self.text()}'"
    }

    // errExpected records an error and skips a token, so loops progress.
    fn errExpected(ref self, str what) {
        ref self.fail("expected {what}, found {self.describe()}");
        if self.kind() != lexer.T_EOF { ref self.adv(); }
    }

    fn expect(ref self, int k, str what) {
        if self.kind() == k {
            ref self.adv();
        } else {
            ref self.errExpected(what);
        }
    }

    fn accept(ref self, int k) : bool {
        if self.kind() == k {
            ref self.adv();
            return true;
        }
        false
    }

    fn isIdentText(view self, str s) : bool { self.kind() == lexer.T_IDENT && self.text() == s }
    fn isIdentAt(view self, int k, str s) : bool { self.kindAt(k) == lexer.T_IDENT && self.textAt(k) == s }

    // ident reads an identifier.
    fn ident(ref self) : str {
        if self.kind() == lexer.T_IDENT {
            let s = self.text();
            ref self.adv();
            return s;
        }
        ref self.errExpected("identifier");
        "_error"
    }

    // name reads an identifier or a keyword used as a name (after '.').
    fn name(ref self) : str {
        let k = self.kind();
        if k == lexer.T_IDENT || k >= 100 {
            let s = self.text();
            ref self.adv();
            return s;
        }
        ref self.errExpected("identifier");
        "_error"
    }

    fn errNode(ref self, ref ast.Ast tr) : int { ref tr.node(ast.N_ERROR, self.pos()) }

    // ---------------------------------------------------------------- files

    fn parseModule(ref self, ref ast.Ast tr, str name) : int {
        let m = ref tr.node(ast.N_MODULE, self.pos());
        tr.s[m] = name;
        var decls = List<int>();
        while self.kind() != lexer.T_EOF {
            let start = self.p;
            ref self.item(ref tr, ref decls);
            if self.p == start { ref self.errExpected("declaration"); }
        }
        ref tr.setList(m, decls);
        m
    }

    fn attrs(ref self, ref ast.Ast tr) : List<int> {
        var out = List<int>();
        while self.kind() == lexer.P_AT {
            let a = ref tr.node(ast.N_ATTR, self.pos());
            ref self.adv();
            var sb = StrBuf.new();
            ref sb.write(ref self.ident());
            while self.kind() == lexer.P_DOT {
                ref self.adv();
                ref sb.write(".");
                ref sb.write(ref self.ident());
            }
            tr.s[a] = sb.str();
            var args = List<int>();
            if ref self.accept(lexer.P_LPAREN) {
                while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                    if self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_COLON {
                        let fi = ref tr.node(ast.N_FIELDINIT, self.pos());
                        tr.s[fi] = ref self.ident();
                        ref self.adv();
                        tr.a[fi] = ref self.expr(ref tr);
                        ref args.push(fi);
                    } else {
                        ref args.push(ref self.expr(ref tr));
                    }
                    if !ref self.accept(lexer.P_COMMA) { break; }
                }
                ref self.expect(lexer.P_RPAREN, "')'");
            }
            ref tr.setList(a, args);
            ref out.push(a);
        }
        out
    }

    fn item(ref self, ref ast.Ast tr, ref List<int> decls) {
        let attrs = ref self.attrs(ref tr);
        var priv = false;
        if self.isIdentText("priv") {
            priv = true;
            ref self.adv();
        }
        let k = self.kind();
        if k == lexer.K_IMPORT {
            ref decls.push(ref self.importDecl(ref tr));
        } else if k == lexer.K_FN || k == lexer.K_ASYNC || k == lexer.K_UNSAFE || self.isIdentText("export") || self.isIdentText("extern") {
            let fd = ref self.fnDecl(ref tr, attrs);
            if priv { tr.f[fd] = tr.f[fd] | ast.FN_PRIV; }
            ref decls.push(fd);
        } else if k == lexer.K_STRUCT {
            ref decls.push(ref self.structDecl(ref tr, attrs));
        } else if k == lexer.K_ENUM {
            ref decls.push(ref self.enumDecl(ref tr, attrs));
        } else if k == lexer.K_IMPL {
            ref decls.push(ref self.implDecl(ref tr));
        } else if k == lexer.K_TYPE || self.isIdentText("distinct") {
            ref decls.push(ref self.typeDecl(ref tr, attrs));
        } else if k == lexer.K_CONST {
            ref decls.push(ref self.constDecl(ref tr));
        } else if k == lexer.K_COMPTIME {
            ref decls.push(ref self.comptimeAssert(ref tr));
        } else {
            ref self.fail("expected a declaration (fn, struct, enum, impl, type, const, import), found {self.describe()}");
            ref self.adv();
            while self.kind() != lexer.T_EOF {
                let k2 = self.kind();
                if k2 == lexer.K_FN || k2 == lexer.K_STRUCT || k2 == lexer.K_ENUM || k2 == lexer.K_IMPL || k2 == lexer.K_CONST || k2 == lexer.K_IMPORT || k2 == lexer.P_AT { break; }
                ref self.adv();
            }
        }
    }

    fn importDecl(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_IMPORT, self.pos());
        ref self.adv();
        if self.isIdentText("c") && self.kindAt(1) == lexer.T_STR {
            ref self.adv();
            tr.f[n] = 1;
            tr.a[n] = ref self.primary(ref tr);
            if self.isIdentText("as") {
                ref self.adv();
                ref tr.s2.set(n, ref self.ident());
            }
            var links = List<int>();
            if self.isIdentText("link") {
                ref self.adv();
                ref links.push(ref self.primary(ref tr));
                while ref self.accept(lexer.P_COMMA) { ref links.push(ref self.primary(ref tr)); }
            }
            ref tr.setList(n, links);
            ref self.expect(lexer.P_SEMI, "';'");
            return n;
        }
        var sb = StrBuf.new();
        var last = ref self.ident();
        ref sb.write(last);
        while self.kind() == lexer.P_DOT {
            ref self.adv();
            last = ref self.ident();
            ref sb.write(".");
            ref sb.write(last);
        }
        tr.s[n] = sb.str();
        ref tr.s2.set(n, last);
        if self.isIdentText("as") {
            ref self.adv();
            ref tr.s2.set(n, ref self.ident());
        }
        ref self.expect(lexer.P_SEMI, "';'");
        n
    }

    fn typeParams(ref self, ref ast.Ast tr) : int {
        if self.kind() != lexer.P_LT { return -1; }
        let holder = ref tr.node(ast.N_TYPEPARAM, self.pos());
        ref self.adv();
        var tps = List<int>();
        while self.kind() != lexer.P_GT && self.kind() != lexer.T_EOF {
            let tp = ref tr.node(ast.N_TYPEPARAM, self.pos());
            tr.s[tp] = ref self.ident();
            var bounds = List<int>();
            if ref self.accept(lexer.P_COLON) {
                while true {
                    let b = ref tr.node(ast.N_NAME, self.pos());
                    tr.s[b] = ref self.ident();
                    ref bounds.push(b);
                    if !ref self.accept(lexer.P_PLUS) { break; }
                }
            }
            ref tr.setList(tp, bounds);
            ref tps.push(tp);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(lexer.P_GT, "'>'");
        ref tr.setList(holder, tps);
        holder
    }

    fn fnDecl(ref self, ref ast.Ast tr, view List<int> attrs) : int {
        let n = ref tr.node(ast.N_FN, self.pos());
        tr.c[n] = ast.M_NONE;
        var flags = 0;
        while true {
            if self.isIdentText("export") {
                ref self.adv();
                if self.isIdentText("c") { ref self.adv(); }
                flags = flags | ast.FN_EXPORTC;
            } else if self.isIdentText("extern") {
                ref self.adv();
                if self.isIdentText("c") { ref self.adv(); }
                flags = flags | ast.FN_EXTERNC;
            } else if self.kind() == lexer.K_ASYNC {
                ref self.adv();
                flags = flags | ast.FN_ASYNC;
            } else if self.kind() == lexer.K_UNSAFE {
                ref self.adv();
                flags = flags | ast.FN_UNSAFE;
            } else if self.isIdentText("virtual") {
                ref self.adv();
                flags = flags | ast.FN_VIRTUAL;
            } else {
                break;
            }
        }
        ref self.expect(lexer.K_FN, "'fn'");
        tr.pos[n] = self.pos();
        if self.kind() == lexer.K_NEW {
            ref self.adv();
            tr.s[n] = "new";
        } else {
            tr.s[n] = ref self.ident();
        }
        ref tr.e.set(n, ref self.typeParams(ref tr));
        ref self.expect(lexer.P_LPAREN, "'('");
        var params = List<int>();
        var hasSelf = false;
        while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
            let pp = self.pos();
            if self.kind() == lexer.P_ELLIPSIS {
                ref self.adv();
                flags = flags | ast.FN_VARIADIC;
                break;
            }
            let pattrs = ref self.attrs(ref tr);
            var mode = ast.M_VALUE;
            if ref self.accept(lexer.K_REF) { mode = ast.M_REF; } else if ref self.accept(lexer.K_VIEW) { mode = ast.M_VIEW; }
            if self.kind() == lexer.K_SELF {
                ref self.adv();
                if params.len() > 0 || hasSelf { ref self.fail("self must be the first parameter"); }
                hasSelf = true;
                tr.c[n] = mode;
            } else {
                let pn = ref tr.node(ast.N_PARAM, pp);
                tr.b[pn] = mode;
                tr.a[pn] = ref self.typ(ref tr);
                tr.s[pn] = ref self.ident();
                if ref self.accept(lexer.P_ASSIGN) { tr.c[pn] = ref self.expr(ref tr); }
                ref tr.setList2(pn, pattrs);
                ref params.push(pn);
            }
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(lexer.P_RPAREN, "')'");
        ref tr.setList(n, params);
        ref tr.setList2(n, attrs);
        if ref self.accept(lexer.P_COLON) { tr.a[n] = ref self.typ(ref tr); }
        for at in attrs {
            if tr.s[at] == "hot" { flags = flags | ast.FN_HOT; }
            if tr.s[at] == "test" { flags = flags | ast.FN_TEST; }
        }
        if (flags & (ast.FN_EXTERNC | ast.FN_VIRTUAL)) != 0 && self.kind() == lexer.P_SEMI {
            ref self.adv();
            tr.f[n] = flags;
            ref tr.d.set(n, tr.kind.len());
            return n;
        }
        if self.kind() == lexer.P_LBRACE {
            tr.b[n] = ref self.parseBlock(ref tr);
        } else if self.kind() == lexer.K_UNSAFE && self.kindAt(1) == lexer.P_LBRACE {
            // fn f() : T unsafe { ... }: safe to call, its body unsafe
            let u = ref tr.node(ast.N_UNSAFE, self.pos());
            ref self.adv();
            tr.a[u] = ref self.parseBlock(ref tr);
            tr.b[n] = u;
        } else if self.kind() == lexer.P_THINARROW {
            // one error per file, at the first arrow: the fix is the same for all
            if self.arrows == 0 { self.arrowOff = self.base + self.t.at[self.p]; }
            self.arrows += 1;
            tr.b[n] = ref self.arrowBody(ref tr);
        } else {
            ref self.errExpected("a function body \{ ... }");
        }
        tr.f[n] = flags;
        ref tr.d.set(n, tr.kind.len());
        n
    }

    // arrowBody reads a function body written the way Bismuth used to,
    // after `->`: a block, an unsafe block, or an expression ending in `;`
    // (or in a brace, with the `;` left out), and records it.
    fn arrowBody(ref self, ref ast.Ast tr) : int {
        let arrow = self.base + self.t.at[self.p];
        var kind = ARROW_EXPR;
        var semi = -1;
        var end = -1;
        var multi = false;
        var body = -1;
        ref self.adv();
        if self.kind() == lexer.P_LBRACE {
            kind = ARROW_BLOCK;
            body = ref self.parseBlock(ref tr);
        } else if self.kind() == lexer.K_UNSAFE && self.kindAt(1) == lexer.P_LBRACE {
            kind = ARROW_UNSAFE;
            body = ref tr.node(ast.N_UNSAFE, self.pos());
            ref self.adv();
            tr.a[body] = ref self.parseBlock(ref tr);
            if self.kind() == lexer.P_SEMI {
                semi = self.base + self.t.at[self.p];
                ref self.adv();
            }
        } else {
            let start = self.base + self.t.at[self.p];
            body = ref self.expr(ref tr);
            end = self.base + self.t.at[self.p - 1];
            multi = hasNewline(self.src, start - self.base, end - self.base);
            // a brace-ended body (match x { }) may omit the ';'
            let bk = tr.kind[body];
            let blockLike = bk == ast.N_IF || bk == ast.N_MATCH || bk == ast.N_BLOCK || bk == ast.N_UNSAFE;
            if !blockLike || self.kind() == lexer.P_SEMI {
                semi = self.base + self.t.at[self.p];
                ref self.expect(lexer.P_SEMI, "';'");
            }
        }
        ref self.arrowAt.push(arrow);
        ref self.arrowKind.push(kind);
        ref self.arrowSemi.push(semi);
        ref self.arrowEnd.push(end);
        ref self.arrowMulti.push(multi);
        body
    }

    // methodAhead reports whether a struct body continues with a method
    // rather than a field.
    fn methodAhead(view self) : bool {
        var i = 0;
        if self.isIdentAt(0, "priv") { i = 1; }
        while true {
            let k = self.kindAt(i);
            if k == lexer.K_FN {
                let k2 = self.kindAt(i + 1);
                return k2 == lexer.T_IDENT || k2 == lexer.K_NEW;
            }
            if k == lexer.K_ASYNC || k == lexer.K_UNSAFE || self.isIdentAt(i, "virtual") {
                i += 1;
            } else {
                return false;
            }
        }
        false
    }

    fn structDecl(ref self, ref ast.Ast tr, view List<int> attrs) : int {
        let n = ref tr.node(ast.N_STRUCT, self.pos());
        ref self.adv();
        tr.pos[n] = self.pos();
        tr.s[n] = ref self.ident();
        ref tr.e.set(n, ref self.typeParams(ref tr));
        if ref self.accept(lexer.P_COLON) { tr.a[n] = ref self.typ(ref tr); }
        if self.isIdentText("packed") {
            ref self.adv();
            tr.f[n] = ast.ST_PACKED;
            if ref self.accept(lexer.P_LPAREN) {
                let en = ref self.ident();
                if en != "be" && en != "le" { ref self.fail("packed byte order must be be or le"); }
                ref tr.s2.set(n, en);
                ref self.expect(lexer.P_RPAREN, "')'");
            }
        }
        ref self.expect(lexer.P_LBRACE, "'\{'");
        var members = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let fp = self.pos();
            let fattrs = ref self.attrs(ref tr);
            if self.methodAhead() {
                var priv = false;
                if self.isIdentText("priv") {
                    ref self.adv();
                    priv = true;
                }
                let m = ref self.fnDecl(ref tr, fattrs);
                tr.f[m] = tr.f[m] | ast.FN_INSTRUCT;
                if priv { tr.f[m] = tr.f[m] | ast.FN_PRIV; }
                ref members.push(m);
                continue;
            }
            let fd = ref tr.node(ast.N_FIELDDECL, fp);
            ref tr.setList2(fd, fattrs);
            var isPad = false;
            for at in fattrs {
                if tr.s[at] == "align" && tr.count(at) > 0 { tr.c[fd] = tr.a[tr.kid(at, 0)]; }
                if tr.s[at] == "pad" && tr.count(at) > 0 {
                    ref tr.d.set(fd, tr.a[tr.kid(at, 0)]);
                    isPad = true;
                }
            }
            if isPad && self.kind() == lexer.P_SEMI {
                ref self.adv();
                ref members.push(fd);
                continue;
            }
            if self.isIdentText("priv") {
                ref self.adv();
                tr.f[fd] = ast.FD_PRIV;
            }
            tr.pos[fd] = self.pos();
            tr.a[fd] = ref self.typ(ref tr);
            tr.s[fd] = ref self.ident();
            if ref self.accept(lexer.P_ASSIGN) { tr.b[fd] = ref self.expr(ref tr); }
            ref self.expect(lexer.P_SEMI, "';'");
            ref members.push(fd);
        }
        ref self.expect(lexer.P_RBRACE, "'\}'");
        ref tr.setList(n, members);
        ref tr.setList2(n, attrs);
        n
    }

    fn enumDecl(ref self, ref ast.Ast tr, view List<int> attrs) : int {
        let n = ref tr.node(ast.N_ENUM, self.pos());
        ref self.adv();
        tr.pos[n] = self.pos();
        tr.s[n] = ref self.ident();
        ref tr.e.set(n, ref self.typeParams(ref tr));
        ref self.expect(lexer.P_LBRACE, "'\{'");
        var vs = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let vattrs = ref self.attrs(ref tr);
            let v = ref tr.node(ast.N_VARIANT, self.pos());
            ref tr.setList2(v, vattrs);
            var fields = List<int>();
            if self.isIdentText("from") {
                ref self.adv();
                let ft = ref self.typ(ref tr);
                tr.a[v] = ft;
                tr.s[v] = tr.s[ft];
                let dot = util.lastByte(tr.s[ft], 46);
                if dot >= 0 { tr.s[v] = tr.s[ft].sub(dot + 1, tr.s[ft].len()); }
            } else {
                tr.s[v] = ref self.ident();
                if ref self.accept(lexer.P_LPAREN) {
                    while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                        // a value's own attributes: @serde(skipIfNull) str? note
                        let pattrs = ref self.attrs(ref tr);
                        let pn = ref tr.node(ast.N_PARAM, self.pos());
                        ref tr.setList2(pn, pattrs);
                        tr.a[pn] = ref self.typ(ref tr);
                        if self.kind() == lexer.T_IDENT { tr.s[pn] = ref self.ident(); }
                        ref fields.push(pn);
                        if !ref self.accept(lexer.P_COMMA) { break; }
                    }
                    ref self.expect(lexer.P_RPAREN, "')'");
                }
            }
            ref tr.setList(v, fields);
            ref vs.push(v);
            if !ref self.accept(lexer.P_COMMA) {
                if self.kind() == lexer.P_SEMI {
                    ref self.fail("enum variants are separated by ',', not ';'");
                    ref self.adv();
                    continue;
                }
                break;
            }
        }
        ref self.expect(lexer.P_RBRACE, "'\}'");
        ref tr.setList(n, vs);
        ref tr.setList2(n, attrs);
        n
    }

    fn implDecl(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_IMPL, self.pos());
        ref self.adv();
        ref tr.e.set(n, ref self.typeParams(ref tr));
        let tt = ref self.typ(ref tr);
        tr.a[n] = tt;
        tr.s[n] = tr.s[tt];
        if tr.kind[tt] == ast.N_TLIST { tr.s[n] = "List"; }
        ref self.expect(lexer.P_LBRACE, "'\{'");
        var fns = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let attrs = ref self.attrs(ref tr);
            var priv = false;
            if self.isIdentText("priv") {
                ref self.adv();
                priv = true;
            }
            let k = self.kind();
            if !(k == lexer.K_FN || k == lexer.K_ASYNC || k == lexer.K_UNSAFE || self.isIdentText("extern") || self.isIdentText("virtual")) {
                ref self.errExpected("fn in impl block");
                continue;
            }
            let fd = ref self.fnDecl(ref tr, attrs);
            if priv { tr.f[fd] = tr.f[fd] | ast.FN_PRIV; }
            ref fns.push(fd);
        }
        ref self.expect(lexer.P_RBRACE, "'\}'");
        ref tr.setList(n, fns);
        n
    }

    fn typeDecl(ref self, ref ast.Ast tr, view List<int> attrs) : int {
        let n = ref tr.node(ast.N_TYPEDECL, self.pos());
        ref tr.setList2(n, attrs);
        if self.isIdentText("distinct") {
            ref self.adv();
            tr.f[n] = 1;
        }
        ref self.expect(lexer.K_TYPE, "'type'");
        tr.pos[n] = self.pos();
        tr.s[n] = ref self.ident();
        // type Pair<T> = (T, T); a generic alias, expanded where it is used
        ref tr.e.set(n, ref self.typeParams(ref tr));
        ref self.expect(lexer.P_ASSIGN, "'='");
        tr.a[n] = ref self.typ(ref tr);
        if ref self.accept(lexer.K_IN) {
            let r = ref self.binary(ref tr, PREC_RANGE);
            if tr.kind[r] == ast.N_RANGE {
                tr.b[n] = tr.a[r];
                tr.c[n] = tr.b[r];
                ref tr.d.set(n, tr.c[r]);
            } else {
                ref self.failAt(self.nodeOff(tr, r), "expected a range like 0..=100");
            }
        }
        ref self.expect(lexer.P_SEMI, "';'");
        n
    }

    fn constDecl(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_CONST, self.pos());
        ref self.adv();
        if !(self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_ASSIGN) {
            tr.a[n] = ref self.typ(ref tr);
        }
        tr.pos[n] = self.pos();
        tr.s[n] = ref self.ident();
        ref self.expect(lexer.P_ASSIGN, "'='");
        tr.b[n] = ref self.expr(ref tr);
        ref self.expect(lexer.P_SEMI, "';'");
        n
    }

    fn comptimeAssert(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_ASSERT, self.pos());
        tr.f[n] = 1;
        ref self.adv();
        if self.isIdentText("assert") { ref self.adv(); } else { ref self.errExpected("assert after comptime"); }
        tr.a[n] = ref self.expr(ref tr);
        if ref self.accept(lexer.P_COMMA) { tr.b[n] = ref self.expr(ref tr); }
        ref self.expect(lexer.P_SEMI, "';'");
        n
    }

    // ---------------------------------------------------------------- types

    fn typ(ref self, ref ast.Ast tr) : int {
        let t = ref self.typeAtomPost(ref tr);
        if self.kind() == lexer.P_BANG && self.kindAt(1) != lexer.P_ASSIGN {
            let n = ref tr.node(ast.N_TRESULT, self.pos());
            ref self.adv();
            tr.a[n] = t;
            tr.b[n] = ref self.typeAtomPost(ref tr);
            return n;
        }
        t
    }

    fn typeAtomPost(ref self, ref ast.Ast tr) : int {
        var t = ref self.typeAtom(ref tr);
        while self.kind() == lexer.P_QUESTION {
            let n = ref tr.node(ast.N_TNULL, self.pos());
            tr.a[n] = t;
            t = n;
            ref self.adv();
        }
        t
    }

    fn typeAtom(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.P_STAR {
            ref self.adv();
            let n = ref tr.node(ast.N_TPTR, ps);
            tr.a[n] = ref self.typeAtom(ref tr);
            return n;
        }
        if k == lexer.P_LPAREN {
            ref self.adv();
            var elems = List<int>();
            while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                ref elems.push(ref self.typ(ref tr));
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(lexer.P_RPAREN, "')'");
            if elems.len() == 1 { return elems[0]; }
            let n = ref tr.node(ast.N_TTUPLE, ps);
            ref tr.setList(n, elems);
            return n;
        }
        if k == lexer.P_LBRACK {
            ref self.adv();
            let n = ref tr.node(ast.N_TARRAY, ps);
            tr.a[n] = ref self.expr(ref tr);
            ref self.expect(lexer.P_RBRACK, "']'");
            tr.b[n] = ref self.typeAtom(ref tr);
            return n;
        }
        if k == lexer.K_FN || (self.isIdentText("extern") && self.kindAt(1) == lexer.T_IDENT && (self.textAt(1) == "c" || self.textAt(1) == "com") && self.kindAt(2) == lexer.K_FN) {
            let n = ref tr.node(ast.N_TFN, ps);
            var flags = 0;
            if self.isIdentText("extern") {
                ref self.adv();
                if self.text() == "com" { flags = flags | ast.FT_COM; }
                ref self.adv();
                flags = flags | ast.FT_C;
            }
            ref self.adv();
            ref self.expect(lexer.P_LPAREN, "'('");
            var params = List<int>();
            while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                if self.kind() == lexer.P_ELLIPSIS {
                    ref self.adv();
                    flags = flags | ast.FT_VARIADIC;
                    break;
                }
                let pn = ref tr.node(ast.N_TPARAM, self.pos());
                tr.b[pn] = ast.M_VALUE;
                if ref self.accept(lexer.K_REF) { tr.b[pn] = ast.M_REF; } else if ref self.accept(lexer.K_VIEW) { tr.b[pn] = ast.M_VIEW; }
                tr.a[pn] = ref self.typ(ref tr);
                // an optional parameter name
                if self.kind() == lexer.T_IDENT && (self.kindAt(1) == lexer.P_COMMA || self.kindAt(1) == lexer.P_RPAREN) { ref self.adv(); }
                ref params.push(pn);
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(lexer.P_RPAREN, "')'");
            ref tr.setList(n, params);
            if ref self.accept(lexer.P_COLON) {
                var r = ref self.typeAtomPost(ref tr);
                if self.kind() == lexer.P_BANG && self.kindAt(1) != lexer.P_ASSIGN {
                    let rn = ref tr.node(ast.N_TRESULT, self.pos());
                    ref self.adv();
                    tr.a[rn] = r;
                    tr.b[rn] = ref self.typeAtomPost(ref tr);
                    r = rn;
                }
                tr.a[n] = r;
            }
            tr.f[n] = flags;
            return n;
        }
        if k == lexer.K_SELF {
            ref self.adv();
            let n = ref tr.node(ast.N_TNAME, ps);
            tr.s[n] = "Self";
            return n;
        }
        if k != lexer.T_IDENT {
            ref self.errExpected("type");
            let n = ref tr.node(ast.N_TNAME, ps);
            tr.s[n] = "_error";
            return n;
        }
        let nm = ref self.ident();
        var full = nm;
        if self.kind() == lexer.P_DOT && self.kindAt(1) == lexer.T_IDENT {
            ref self.adv();
            full = "{nm}.{ref self.ident()}";
        }
        var args = List<int>();
        if self.kind() == lexer.P_LT {
            ref self.adv();
            args = ref self.typeArgsRest(ref tr);
        }
        if full == "List" && args.len() == 1 {
            let n = ref tr.node(ast.N_TLIST, ps);
            tr.a[n] = args[0];
            return n;
        }
        let n = ref tr.node(ast.N_TNAME, ps);
        tr.s[n] = full;
        ref tr.setList2(n, args);
        n
    }

    // typeArgsRest parses after '<' up to and including '>'.
    fn typeArgsRest(ref self, ref ast.Ast tr) : List<int> {
        var args = List<int>();
        while self.kind() != lexer.P_GT && self.kind() != lexer.T_EOF {
            ref args.push(ref self.typ(ref tr));
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(lexer.P_GT, "'>'");
        args
    }

    fn looksLikeTypeStart(view self) : bool {
        let k = self.kind();
        k == lexer.T_IDENT || k == lexer.P_STAR || k == lexer.P_LPAREN || k == lexer.P_LBRACK || k == lexer.K_FN || k == lexer.K_SELF || self.isIdentText("extern")
    }

    // tryTypeArgs speculatively parses <T, U>; it succeeds only when the
    // next token is '(' or '.', or '{' starting a struct literal. On
    // failure the position and errors are restored and ok is false.
    fn tryTypeArgs(ref self, ref ast.Ast tr) : List<int> {
        var args = List<int>();
        self.specOk = false;
        if self.kind() != lexer.P_LT { return args; }
        let save = self.p;
        let saveN = self.errCount();
        ref self.adv();
        var ok = true;
        while self.kind() != lexer.P_GT {
            if self.kind() == lexer.T_EOF || !self.looksLikeTypeStart() {
                ok = false;
                break;
            }
            ref args.push(ref self.typ(ref tr));
            if self.errCount() != saveN {
                ok = false;
                break;
            }
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        if ok && self.kind() == lexer.P_GT {
            ref self.adv();
            let k = self.kind();
            if k == lexer.P_LPAREN || k == lexer.P_DOT {
                self.specOk = true;
                return args;
            }
            if k == lexer.P_LBRACE && (self.noStruct == 0 || self.fieldInitAhead()) {
                self.specOk = true;
                return args;
            }
        }
        self.p = save;
        ref self.restoreErrors(saveN);
        List<int>()
    }

    // ---------------------------------------------------------------- statements

    fn parseBlock(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_BLOCK, self.pos());
        ref self.expect(lexer.P_LBRACE, "'\{'");
        let saved = self.noStruct;
        self.noStruct = 0;
        var stmts = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let start = self.p;
            let s = ref self.parseStmt(ref tr);
            if s < -1 {
                // an expression without ';': the block's value if last
                let e = -s - 2;
                if tr.kind[e] == ast.N_IF && tr.c[e] < 0 {
                    // an if without else has no value
                    ref stmts.push(e);
                } else if self.kind() == lexer.P_RBRACE {
                    tr.a[n] = e;
                } else {
                    ref stmts.push(e);
                }
            } else if s >= 0 {
                ref stmts.push(s);
            }
            if self.p == start { ref self.adv(); }
        }
        ref self.expect(lexer.P_RBRACE, "'\}'");
        self.noStruct = saved;
        ref tr.setList(n, stmts);
        n
    }

    // parseStmt returns a statement node, -1 for nothing (a lone ';'), or
    // -(expr + 2) for an expression without ';' (a possible block value).
    fn parseStmt(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.P_SEMI {
            ref self.adv();
            return -1;
        }
        if k == lexer.K_LET || k == lexer.K_VAR { return ref self.letStmt(ref tr); }
        // name: before a loop or a block labels it for break name and
        // continue name; before anything else (or the block's end) it is a
        // mark that goto name jumps forward to
        if k == lexer.T_IDENT && self.kindAt(1) == lexer.P_COLON {
            let n = ref tr.node(ast.N_LABELED, ps);
            tr.s[n] = self.text();
            ref self.adv();
            ref self.adv();
            let k2 = self.kind();
            let par = self.isIdentText("parallel") && self.kindAt(1) == lexer.K_FOR;
            if k2 == lexer.K_FOR || k2 == lexer.K_WHILE || k2 == lexer.K_LOOP || par {
                let st = ref self.parseStmt(ref tr);
                tr.a[n] = if st < -1 { -st - 2 } else { st };
            } else if k2 == lexer.P_LBRACE {
                tr.a[n] = ref self.parseBlock(ref tr);
                ref self.accept(lexer.P_SEMI);
            }
            return n;
        }
        if self.isIdentText("goto") && self.kindAt(1) == lexer.T_IDENT && self.kindAt(2) == lexer.P_SEMI {
            let n = ref tr.node(ast.N_GOTO, ps);
            ref self.adv();
            tr.s[n] = self.text();
            ref self.adv();
            ref self.adv();
            return n;
        }
        if k == lexer.K_RETURN {
            let n = ref tr.node(ast.N_RETURN, ps);
            ref self.adv();
            if self.kind() != lexer.P_SEMI && self.kind() != lexer.P_RBRACE { tr.a[n] = ref self.expr(ref tr); }
            ref self.expect(lexer.P_SEMI, "';'");
            return n;
        }
        if k == lexer.K_BREAK || k == lexer.K_CONTINUE {
            let n = ref tr.node(if k == lexer.K_BREAK { ast.N_BREAK } else { ast.N_CONTINUE }, ps);
            ref self.adv();
            // break name / continue name: the labelled loop or block
            if self.kind() == lexer.T_IDENT { tr.s[n] = ref self.ident(); }
            ref self.expect(lexer.P_SEMI, "';'");
            return n;
        }
        if k == lexer.K_DEFER {
            ref self.adv();
            let n = ref tr.node(ast.N_DEFER, ps);
            if self.kind() == lexer.P_LBRACE {
                tr.a[n] = ref self.parseBlock(ref tr);
            } else {
                let s = ref self.parseStmt(ref tr);
                tr.a[n] = if s < -1 { -s - 2 } else { s };
            }
            return n;
        }
        if k == lexer.K_WHILE {
            let n = ref tr.node(ast.N_WHILE, ps);
            ref self.adv();
            self.noStruct += 1;
            tr.a[n] = ref self.expr(ref tr);
            self.noStruct -= 1;
            tr.b[n] = ref self.parseBlock(ref tr);
            return n;
        }
        if k == lexer.K_LOOP {
            let n = ref tr.node(ast.N_WHILE, ps);
            ref self.adv();
            let t = ref tr.node(ast.N_BOOL, ps);
            tr.a[t] = 1;
            tr.a[n] = t;
            tr.b[n] = ref self.parseBlock(ref tr);
            return n;
        }
        if k == lexer.K_FOR { return ref self.forStmt(ref tr, false, List<int>()); }
        if self.isIdentText("parallel") && (self.kindAt(1) == lexer.K_FOR || (self.kindAt(1) == lexer.P_LPAREN && self.parenThenFor())) {
            ref self.adv();
            var opts = List<int>();
            if ref self.accept(lexer.P_LPAREN) {
                opts = ref self.parOpts(ref tr);
                ref self.expect(lexer.P_RPAREN, "')'");
            }
            return ref self.forStmt(ref tr, true, opts);
        }
        if k == lexer.K_COMPTIME { return ref self.comptimeAssert(ref tr); }
        if k == lexer.P_LBRACE {
            let b = ref self.parseBlock(ref tr);
            return -b - 2;
        }
        if k == lexer.K_IF {
            let e = ref self.parseIf(ref tr);
            ref self.accept(lexer.P_SEMI);
            return -e - 2;
        }
        if k == lexer.K_MATCH {
            let e = ref self.parseMatch(ref tr);
            if ref self.accept(lexer.P_SEMI) {
                let n = ref tr.node(ast.N_EXPRSTMT, ps);
                tr.a[n] = e;
                return n;
            }
            return -e - 2;
        }
        if k == lexer.K_UNSAFE && self.kindAt(1) == lexer.P_LBRACE {
            ref self.adv();
            let u = ref tr.node(ast.N_UNSAFE, ps);
            tr.a[u] = ref self.parseBlock(ref tr);
            if ref self.accept(lexer.P_SEMI) {
                let n = ref tr.node(ast.N_EXPRSTMT, ps);
                tr.a[n] = u;
                return n;
            }
            return -u - 2;
        }
        let e = ref self.expr(ref tr);
        var op = self.kind();
        if self.shrEqAt() {
            op = OP_SHREQ;
            ref self.adv();
        }
        if op == lexer.P_ASSIGN || (op >= lexer.P_PLUSEQ && op <= lexer.P_CARETEQ) || op == lexer.P_SHLEQ || op == OP_SHREQ {
            let n = ref tr.node(ast.N_ASSIGN, ps);
            ref self.adv();
            tr.a[n] = op;
            tr.b[n] = e;
            tr.c[n] = ref self.expr(ref tr);
            ref self.expect(lexer.P_SEMI, "';'");
            return n;
        }
        if ref self.accept(lexer.P_SEMI) {
            let n = ref tr.node(ast.N_EXPRSTMT, ps);
            tr.a[n] = e;
            return n;
        }
        let ek = tr.kind[e];
        if ek == ast.N_IF || ek == ast.N_MATCH || ek == ast.N_BLOCK || ek == ast.N_UNSAFE || self.kind() == lexer.P_RBRACE { return -e - 2; }
        ref self.errExpected("';'");
        let n = ref tr.node(ast.N_EXPRSTMT, ps);
        tr.a[n] = e;
        n
    }

    fn parenThenFor(view self) : bool {
        var depth = 0;
        var k = 1;
        while true {
            let t = self.kindAt(k);
            if t == lexer.P_LPAREN { depth += 1; }
            else if t == lexer.P_RPAREN {
                depth -= 1;
                if depth == 0 { return self.kindAt(k + 1) == lexer.K_FOR; }
            } else if t == lexer.T_EOF { return false; }
            k += 1;
        }
        false
    }

    fn parOpts(ref self, ref ast.Ast tr) : List<int> {
        var opts = List<int>();
        while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
            let fi = ref tr.node(ast.N_FIELDINIT, self.pos());
            let nm = ref self.ident();
            tr.s[fi] = nm;
            ref self.expect(lexer.P_COLON, "':'");
            if nm == "tile" {
                // 16x16 lexes as an int then the identifier x16
                if self.kind() == lexer.T_INT && self.kindAt(1) == lexer.T_IDENT && self.textAt(1).byteAt(0) == 120 {
                    let w = self.text();
                    ref self.adv();
                    let h = self.text();
                    ref self.adv();
                    let sn = ref tr.node(ast.N_STR, tr.pos[fi]);
                    tr.s[sn] = "{w}{h}";
                    tr.a[fi] = sn;
                } else {
                    ref self.errExpected("tile size like 16x16");
                }
            } else {
                tr.a[fi] = ref self.expr(ref tr);
            }
            ref opts.push(fi);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        opts
    }

    fn forStmt(ref self, ref ast.Ast tr, bool parallel, view List<int> opts) : int {
        let ps = self.pos();
        ref self.adv();
        var flags = 0;
        if parallel { flags = flags | ast.FOR_PARALLEL; }
        if ref self.accept(lexer.K_AWAIT) { flags = flags | ast.FOR_AWAIT; }
        var iters = List<int>();
        var index = "";
        // for (k, v) in pairs: each tuple pattern is a hidden loop variable
        // that a let (k, v) at the top of the body unpacks
        var unpacks = List<int>();
        while true {
            let it = ref tr.node(ast.N_FORITER, self.pos());
            var nm = "";
            if self.kind() == lexer.P_LPAREN {
                nm = ref self.forTuple(ref tr, ref unpacks);
            } else {
                nm = ref self.ident();
                if !parallel && self.kind() == lexer.P_COMMA && (self.kindAt(1) == lexer.T_IDENT && self.kindAt(2) == lexer.K_IN || self.tuplePatternAt(1)) {
                    // for i, x in xs; for i, (a, b) in xs
                    ref self.adv();
                    index = nm;
                    if self.kind() == lexer.P_LPAREN {
                        nm = ref self.forTuple(ref tr, ref unpacks);
                    } else {
                        nm = ref self.ident();
                    }
                }
            }
            ref self.expect(lexer.K_IN, "'in'");
            if ref self.accept(lexer.K_REF) {
                flags = flags | ast.FOR_REF;
                if unpacks.len() > 0 { ref self.failAt(self.nodeOff(tr, unpacks[0]), "for ref cannot unpack a tuple; bind the element and unpack it in the body"); }
            }
            self.noStruct += 1;
            tr.a[it] = ref self.expr(ref tr);
            self.noStruct -= 1;
            tr.s[it] = nm;
            ref iters.push(it);
            if self.kind() == lexer.P_COMMA && (self.kindAt(1) == lexer.T_IDENT && self.kindAt(2) == lexer.K_IN || self.tuplePatternAt(1)) {
                ref self.adv();
                continue;
            }
            break;
        }
        var extras = List<int>();
        for o in opts { ref extras.push(o); }
        while self.isIdentText("reduce") {
            ref self.adv();
            while true {
                ref self.expect(lexer.P_LPAREN, "'('");
                let rs = ref tr.node(ast.N_REDUCE, self.pos());
                tr.a[rs] = self.kind();
                ref tr.s2.set(rs, self.text());
                ref self.adv();
                ref self.expect(lexer.P_RPAREN, "')'");
                tr.s[rs] = ref self.ident();
                ref self.expect(lexer.P_ASSIGN, "'='");
                self.noStruct += 1;
                tr.b[rs] = ref self.expr(ref tr);
                self.noStruct -= 1;
                ref extras.push(rs);
                if self.kind() == lexer.P_COMMA && self.kindAt(1) == lexer.P_LPAREN {
                    ref self.adv();
                    continue;
                }
                break;
            }
        }
        let body = ref self.parseBlock(ref tr);
        if unpacks.len() > 0 {
            var stmts = List<int>();
            for u in unpacks { ref stmts.push(u); }
            var j = 0;
            while j < tr.count(body) {
                ref stmts.push(tr.kid(body, j));
                j += 1;
            }
            ref tr.setList(body, stmts);
        }
        let first = iters[0];
        let x = tr.a[first];
        var n = -1;
        var rest = List<int>();
        var i = 1;
        while i < iters.len() {
            ref rest.push(iters[i]);
            i += 1;
        }
        if tr.kind[x] == ast.N_RANGE {
            n = ref tr.node(ast.N_FORRANGE, ps);
            tr.a[n] = tr.a[x];
            tr.b[n] = tr.b[x];
            tr.c[n] = body;
            ref tr.d.set(n, tr.c[x]);
            // the range operator's position (Go's RangeExpr), kept negative
            // so that walks do not take it for a child node
            ref tr.e.set(n, -(tr.pos[x] + 2));
        } else {
            n = ref tr.node(ast.N_FORIN, ps);
            tr.a[n] = x;
            tr.b[n] = body;
        }
        tr.s[n] = tr.s[first];
        ref tr.s2.set(n, index);
        tr.f[n] = flags;
        ref tr.setList(n, rest);
        ref tr.setList2(n, extras);
        n
    }

    // tuplePatternAt reports whether the tokens from k on are a tuple
    // pattern followed by in: ( name, name, ... ) in
    fn tuplePatternAt(view self, int k) : bool {
        if self.kindAt(k) != lexer.P_LPAREN { return false; }
        var j = k + 1;
        while self.kindAt(j) == lexer.T_IDENT {
            j += 1;
            if self.kindAt(j) == lexer.P_RPAREN { return self.kindAt(j + 1) == lexer.K_IN; }
            if self.kindAt(j) != lexer.P_COMMA { return false; }
            j += 1;
        }
        false
    }

    // forTuple parses a for loop's tuple pattern (a, b, ...), adds to
    // unpacks the let that unpacks it, and returns the hidden name of the
    // loop variable it unpacks (one no source can spell).
    fn forTuple(ref self, ref ast.Ast tr, ref List<int> unpacks) : str {
        let n = ref tr.node(ast.N_LET, self.pos());
        let hidden = "_for({self.p})";
        ref self.adv();
        var names = List<int>();
        while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
            let nn = ref tr.node(ast.N_NAME, self.pos());
            tr.s[nn] = ref self.ident();
            ref names.push(nn);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(lexer.P_RPAREN, "')'");
        if names.len() < 2 { ref self.failAt(self.nodeOff(tr, n), "a tuple pattern needs at least two names"); }
        ref tr.setList(n, names);
        tr.f[n] = 1;
        let v = ref tr.node(ast.N_NAME, tr.pos[n]);
        tr.s[v] = hidden;
        tr.b[n] = v;
        ref unpacks.push(n);
        hidden
    }

    fn letStmt(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_LET, self.pos());
        tr.c[n] = if self.kind() == lexer.K_VAR { 1 } else { 0 };
        ref self.adv();
        // `let (A, B) name = ...` is a typed binding with a tuple (or
        // parenthesised) type; `let (a, b) = ...` unpacks a tuple
        var tupleType = false;
        if self.kind() == lexer.P_LPAREN {
            let save = self.p;
            let saveN = self.errCount();
            let t = ref self.typ(ref tr);
            tupleType = self.errCount() == saveN && self.kind() == lexer.T_IDENT && (self.kindAt(1) == lexer.P_ASSIGN || self.kindAt(1) == lexer.P_SEMI);
            self.p = save;
            ref self.restoreErrors(saveN);
        }
        if self.kind() == lexer.P_LPAREN && !tupleType {
            // tuple destructuring
            ref self.adv();
            var names = List<int>();
            while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                let nn = ref tr.node(ast.N_NAME, self.pos());
                tr.s[nn] = ref self.ident();
                ref names.push(nn);
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(lexer.P_RPAREN, "')'");
            ref tr.setList(n, names);
            tr.f[n] = 1;
        } else {
            // a typed binding: Type name (= | ;)
            let save = self.p;
            let saveN = self.errCount();
            var typed = false;
            if self.looksLikeTypeStart() && !(self.kind() == lexer.T_IDENT && (self.kindAt(1) == lexer.P_ASSIGN || self.kindAt(1) == lexer.P_SEMI)) {
                let t = ref self.typ(ref tr);
                if self.errCount() == saveN && self.kind() == lexer.T_IDENT && (self.kindAt(1) == lexer.P_ASSIGN || self.kindAt(1) == lexer.P_SEMI) {
                    tr.a[n] = t;
                    typed = true;
                }
            }
            if !typed {
                self.p = save;
                ref self.restoreErrors(saveN);
            }
            tr.s[n] = ref self.ident();
        }
        if ref self.accept(lexer.P_ASSIGN) {
            tr.b[n] = ref self.expr(ref tr);
        } else if tr.c[n] == 0 {
            ref self.failAt(self.nodeOff(tr, n), "let binding needs a value");
        }
        ref self.expect(lexer.P_SEMI, "';'");
        n
    }

    fn parseIf(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_IF, self.pos());
        ref self.adv();
        self.noStruct += 1;
        tr.a[n] = ref self.expr(ref tr);
        self.noStruct -= 1;
        tr.b[n] = ref self.parseBlock(ref tr);
        if ref self.accept(lexer.K_ELSE) {
            if self.kind() == lexer.K_IF {
                tr.c[n] = ref self.parseIf(ref tr);
            } else {
                tr.c[n] = ref self.parseBlock(ref tr);
            }
        }
        n
    }

    fn parseMatch(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_MATCH, self.pos());
        ref self.adv();
        self.noStruct += 1;
        tr.a[n] = ref self.expr(ref tr);
        self.noStruct -= 1;
        ref self.expect(lexer.P_LBRACE, "'\{'");
        let saved = self.noStruct;
        self.noStruct = 0;
        var arms = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let arm = ref tr.node(ast.N_ARM, self.pos());
            var pats = List<int>();
            while true {
                ref pats.push(ref self.parsePattern(ref tr));
                if !ref self.accept(lexer.P_PIPE) { break; }
            }
            if ref self.accept(lexer.K_IF) { ref tr.e.set(arm, ref self.guardExpr(ref tr)); }
            ref self.expect(lexer.P_ARROW, "'=>'");
            ref tr.setList(arm, pats);
            var isBlock = false;
            if self.kind() == lexer.P_LBRACE {
                tr.a[arm] = ref self.parseBlock(ref tr);
                isBlock = true;
            } else {
                tr.a[arm] = ref self.expr(ref tr);
            }
            ref arms.push(arm);
            if !ref self.accept(lexer.P_COMMA) {
                if self.kind() == lexer.P_SEMI {
                    ref self.fail("match arms are separated by ',', not ';'");
                    ref self.adv();
                    continue;
                }
                if !isBlock || self.kind() == lexer.P_RBRACE { break; }
            }
        }
        ref self.expect(lexer.P_RBRACE, "'\}'");
        self.noStruct = saved;
        ref tr.setList(n, arms);
        n
    }

    // literalValue reads an integer, negative integer, char or bool for a
    // pattern; it returns false (leaving the position) for anything else.
    fn patValue(ref self, ref ast.Ast tr) : int {
        let k = self.kind();
        if k == lexer.T_INT || (k == lexer.P_MINUS && self.kindAt(1) == lexer.T_INT) {
            var neg = false;
            if ref self.accept(lexer.P_MINUS) { neg = true; }
            var v = self.t.ival[self.p];
            if neg { v = -v; }
            ref self.adv();
            self.patIsChar = false;
            return v;
        }
        if k == lexer.T_CHAR {
            let v = decodeChar(self.text());
            ref self.adv();
            self.patIsChar = true;
            return v;
        }
        ref self.errExpected("a constant");
        0
    }

    fn parsePattern(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.T_IDENT && self.text() == "_" {
            ref self.adv();
            return ref tr.node(ast.N_PWILD, ps);
        }
        if k == lexer.K_NULL {
            ref self.adv();
            return ref tr.node(ast.N_PNULL, ps);
        }
        if k == lexer.T_INT || k == lexer.T_CHAR || (k == lexer.P_MINUS && self.kindAt(1) == lexer.T_INT) {
            // the value, and (in e, and d for a range's low bound) the
            // literal as the expression Go parses
            let lo = ref self.unary(ref tr);
            let v = patNodeValue(tr, lo);
            let isChar = tr.kind[lo] == ast.N_CHAR;
            if self.kind() == lexer.P_DOTDOT || self.kind() == lexer.P_DOTDOTEQ {
                let n = ref tr.node(ast.N_PRANGE, ps);
                tr.c[n] = if self.kind() == lexer.P_DOTDOTEQ { 1 } else { 0 };
                ref self.adv();
                tr.a[n] = v;
                let hi = ref self.unary(ref tr);
                tr.b[n] = patNodeValue(tr, hi);
                ref tr.d.set(n, lo);
                ref tr.e.set(n, hi);
                tr.f[n] = if isChar { 1 } else { 0 };
                return n;
            }
            let n = ref tr.node(ast.N_PINT, ps);
            tr.a[n] = v;
            ref tr.e.set(n, lo);
            tr.f[n] = if isChar { 1 } else { 0 };
            return n;
        }
        if k == lexer.T_STR || k == lexer.T_RAW {
            let e = ref self.primary(ref tr);
            if tr.kind[e] != ast.N_STR {
                // a literal pattern that is no constant: the checker says so
                let pl = ref tr.node(ast.N_PLIT, ps);
                tr.a[pl] = e;
                return pl;
            }
            let n = ref tr.node(ast.N_PSTR, ps);
            tr.s[n] = tr.s[e];
            return n;
        }
        if k == lexer.T_FLOAT {
            let n = ref tr.node(ast.N_PLIT, ps);
            tr.a[n] = ref self.primary(ref tr);
            return n;
        }
        if k == lexer.K_TRUE || k == lexer.K_FALSE {
            ref self.adv();
            let n = ref tr.node(ast.N_PINT, ps);
            tr.a[n] = if k == lexer.K_TRUE { 1 } else { 0 };
            tr.b[n] = 1;
            return n;
        }
        ref self.accept(lexer.P_DOT);
        if k != lexer.T_IDENT && self.kind() != lexer.T_IDENT {
            ref self.errExpected("pattern");
            return ref tr.node(ast.N_PWILD, ps);
        }
        let n = ref tr.node(ast.N_PNAME, ps);
        var nm = ref self.ident();
        if ref self.accept(lexer.P_DOT) {
            ref tr.s2.set(n, nm);
            nm = ref self.ident();
        }
        tr.s[n] = nm;
        var binds = List<int>();
        if ref self.accept(lexer.P_LPAREN) {
            tr.f[n] = 1;
            while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
                let bn = ref tr.node(ast.N_NAME, self.pos());
                tr.s[bn] = ref self.ident();
                ref binds.push(bn);
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(lexer.P_RPAREN, "')'");
        }
        ref tr.setList(n, binds);
        n
    }

    // ---------------------------------------------------------------- expressions

    fn expr(ref self, ref ast.Ast tr) : int {
        let l = ref self.tryLambda(ref tr);
        if l >= 0 { return l; }
        ref self.ternaryExpr(ref tr)
    }

    // guardExpr is a match arm's guard: an expression that is never a
    // lambda, so `"a" if ok => 1` and `if (ok) =>` end the guard at the
    // arm's => instead of reading `ok => 1` as a lambda (#259).
    fn guardExpr(ref self, ref ast.Ast tr) : int { ref self.ternaryExpr(ref tr) }

    fn ternaryExpr(ref self, ref ast.Ast tr) : int {
        let c = ref self.binary(ref tr, PREC_COALESCE);
        if self.kind() == lexer.P_QUESTION {
            let n = ref tr.node(ast.N_TERNARY, self.pos());
            ref self.adv();
            tr.a[n] = c;
            tr.b[n] = ref self.expr(ref tr);
            ref self.expect(lexer.P_COLON, "':'");
            tr.c[n] = ref self.expr(ref tr);
            return n;
        }
        c
    }

    // shrEqAt reports whether the next tokens are '>' '>=' with nothing between: >>=
    fn shrEqAt(view self) : bool {
        self.kind() == lexer.P_GT && self.kindAt(1) == lexer.P_GE && self.t.start[self.p + 1] == self.t.end[self.p]
    }

    fn binPrec(view self) : int {
        let k = self.kind();
        if k == lexer.P_QQ { return PREC_COALESCE; }
        if k == lexer.P_OROR { return PREC_OR; }
        if k == lexer.P_ANDAND { return PREC_AND; }
        if k == lexer.P_EQ || k == lexer.P_NE || k == lexer.P_LT || k == lexer.P_LE || k == lexer.P_GE { return PREC_CMP; }
        if k == lexer.P_GT {
            if self.shrEqAt() { return -1; }
            if self.kindAt(1) == lexer.P_GT && self.t.start[self.p + 1] == self.t.end[self.p] { return PREC_SHIFT; }
            return PREC_CMP;
        }
        if k == lexer.P_DOTDOT || k == lexer.P_DOTDOTEQ { return PREC_RANGE; }
        if k == lexer.P_PIPE { return PREC_BITOR; }
        if k == lexer.P_CARET { return PREC_BITXOR; }
        if k == lexer.P_AMP { return PREC_BITAND; }
        if k == lexer.P_SHL { return PREC_SHIFT; }
        if k == lexer.P_PLUS || k == lexer.P_MINUS { return PREC_ADD; }
        if k == lexer.P_STAR || k == lexer.P_SLASH || k == lexer.P_PERCENT { return PREC_MUL; }
        -1
    }

    fn binary(ref self, ref ast.Ast tr, int minPrec) : int {
        var l = ref self.unary(ref tr);
        while true {
            if (self.isIdentText("is") || self.isIdentText("as")) && PREC_CMP >= minPrec && self.kindAt(1) == lexer.T_IDENT && self.textAt(1) != "is" && self.textAt(1) != "as" {
                // x is Spinner, x as Spinner: binds like a comparison
                let n = ref tr.node(ast.N_TYPETEST, self.pos());
                tr.c[n] = if self.isIdentText("as") { 1 } else { 0 };
                ref self.adv();
                tr.a[n] = l;
                tr.b[n] = ref self.typeAtom(ref tr);
                l = n;
                continue;
            }
            let prec = self.binPrec();
            if prec < minPrec || prec < 0 { break; }
            let ps = self.pos();
            var op = self.kind();
            if op == lexer.P_GT && prec == PREC_SHIFT {
                op = OP_SHR;
                ref self.adv();
            }
            ref self.adv();
            if op == lexer.P_DOTDOT || op == lexer.P_DOTDOTEQ {
                let n = ref tr.node(ast.N_RANGE, ps);
                tr.a[n] = l;
                tr.b[n] = ref self.binary(ref tr, prec + 1);
                tr.c[n] = if op == lexer.P_DOTDOTEQ { 1 } else { 0 };
                l = n;
                continue;
            }
            // ?? is right-associative
            let r = if op == lexer.P_QQ { ref self.binary(ref tr, prec) } else { ref self.binary(ref tr, prec + 1) };
            let n = ref tr.node(ast.N_BINARY, ps);
            tr.a[n] = op;
            tr.b[n] = l;
            tr.c[n] = r;
            l = n;
        }
        l
    }

    fn unary(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.P_MINUS || k == lexer.P_BANG || k == lexer.P_TILDE || k == lexer.P_STAR || k == lexer.P_AMP {
            ref self.adv();
            let x = ref self.unary(ref tr);
            let n = ref tr.node(ast.N_UNARY, ps);
            tr.a[n] = k;
            tr.b[n] = x;
            return n;
        }
        if k == lexer.K_REF {
            ref self.adv();
            let x = ref self.unary(ref tr);
            // `ref f.write(x)?` marks the call; ? and ! bind outside the ref
            var outer = -1;
            var inner = x;
            var parent = -1;
            while tr.kind[inner] == ast.N_TRY || tr.kind[inner] == ast.N_UNWRAP {
                if outer < 0 { outer = x; }
                parent = inner;
                inner = tr.a[inner];
            }
            if tr.kind[inner] == ast.N_CALL {
                tr.f[inner] = 1;
                if outer >= 0 {
                    let r = ref tr.node(ast.N_REF, ps);
                    tr.a[r] = inner;
                    tr.a[parent] = r;
                    return outer;
                }
            }
            let n = ref tr.node(ast.N_REF, ps);
            tr.a[n] = x;
            return n;
        }
        if k == lexer.K_AWAIT {
            ref self.adv();
            let n = ref tr.node(ast.N_AWAIT, ps);
            // await ref obj.method(): an async method that changes its receiver
            let isRef = ref self.accept(lexer.K_REF);
            var x = -1;
            if !isRef && self.kind() == lexer.K_SPAWN {
                // await spawn f(): start a task and wait for it; a ? after
                // the call applies to the awaited result
                let sps = self.pos();
                ref self.adv();
                x = ref tr.node(ast.N_SPAWN, sps);
                let p0 = ref self.primary(ref tr);
                tr.a[x] = ref self.postfix(ref tr, p0, true);
            } else {
                let p0 = ref self.primary(ref tr);
                x = ref self.postfix(ref tr, p0, true);
            }
            if isRef {
                if tr.kind[x] == ast.N_CALL {
                    tr.f[x] = 1;
                } else {
                    ref self.failAt(ps % 4294967296, "`await ref` must be followed by a call: await ref obj.method()");
                }
            }
            tr.a[n] = x;
            return ref self.postfix(ref tr, n, false);
        }
        if k == lexer.K_SPAWN {
            ref self.adv();
            let n = ref tr.node(ast.N_SPAWN, ps);
            let p0 = ref self.primary(ref tr);
            tr.a[n] = ref self.postfix(ref tr, p0, false);
            return n;
        }
        if k == lexer.K_NEW {
            ref self.adv();
            let p0 = ref self.primary(ref tr);
            let x = ref self.postfix(ref tr, p0, false);
            if tr.kind[x] == ast.N_STRUCTLIT {
                tr.f[x] = 1;
            } else {
                ref self.failAt(ps % 4294967296, "new must be followed by a struct literal: new T \{ ... }");
            }
            return x;
        }
        let p0 = ref self.primary(ref tr);
        ref self.postfix(ref tr, p0, false)
    }

    // typeTestAt reports whether tokens k and k + 1 are `is` or `as` and a
    // type's name: what binary() takes as a type test of the operand before.
    fn typeTestAt(view self, int k) : bool {
        if self.kindAt(k) != lexer.T_IDENT || self.kindAt(k + 1) != lexer.T_IDENT { return false; }
        let w = self.textAt(k);
        let n = self.textAt(k + 1);
        (w == "is" || w == "as") && n != "is" && n != "as"
    }

    // canStartExprAt reports whether token k could start an operand: it
    // tells a postfix ? (error propagation) from a ternary.
    fn canStartExprAt(view self, int k) : bool {
        let t = self.kindAt(k);
        if t == lexer.T_IDENT || t == lexer.T_INT || t == lexer.T_FLOAT || t == lexer.T_STR || t == lexer.T_RAW || t == lexer.T_CHAR { return true; }
        if t == lexer.K_SELF || t == lexer.K_NULL || t == lexer.K_TRUE || t == lexer.K_FALSE || t == lexer.K_NEW || t == lexer.K_MATCH || t == lexer.K_IF || t == lexer.K_AWAIT || t == lexer.K_SPAWN || t == lexer.K_UNSAFE || t == lexer.K_REF { return true; }
        t == lexer.P_LPAREN || t == lexer.P_MINUS || t == lexer.P_BANG || t == lexer.P_TILDE || t == lexer.P_LBRACK
    }

    // shortEnumAfter reports whether the '?' at p starts a ternary whose
    // branch is a shorthand enum value (`c ? .A : .B`): a '.' and a name
    // after a gap on the same line. `x?.f` lexes as '?.', and `x?` with
    // `.f()` on the next line stays a try followed by a method chain.
    fn shortEnumAfter(view self) : bool {
        if self.kindAt(1) != lexer.P_DOT || self.kindAt(2) != lexer.T_IDENT { return false; }
        let a = self.t.end[self.p];
        let b = self.t.start[self.p + 1];
        if b <= a { return false; }
        for i in a..b {
            if self.src.byteAt(i) == 10 { return false; }
        }
        true
    }

    // dotted renders a name chain (a.b.C) as a string, or "" if e is not one.
    fn dotted(view self, view ast.Ast tr, int e) : str {
        if tr.kind[e] == ast.N_NAME { return tr.s[e]; }
        if tr.kind[e] == ast.N_FIELD && tr.kind[tr.a[e]] == ast.N_NAME { return "{tr.s[tr.a[e]]}.{tr.s[e]}"; }
        ""
    }

    fn fieldInitAhead(view self) : bool {
        let k1 = self.kindAt(1);
        (k1 == lexer.T_IDENT) && self.kindAt(2) == lexer.P_COLON
    }

    fn structLitAhead(view self) : bool { self.kindAt(1) == lexer.P_RBRACE || self.fieldInitAhead() }

    fn postfix(ref self, ref ast.Ast tr, int start, bool stopAtTry) : int {
        var x = start;
        while true {
            let k = self.kind();
            let ps = self.pos();
            if k == lexer.P_DOT {
                ref self.adv();
                if self.kind() == lexer.T_INT {
                    // tuple field .0
                    let n = ref tr.node(ast.N_FIELD, ps);
                    tr.a[n] = x;
                    tr.s[n] = self.text();
                    ref self.adv();
                    x = n;
                    continue;
                }
                if self.kind() == lexer.T_FLOAT {
                    // x.0.1 lexes as x . 0.1
                    let txt = self.text();
                    let dot = util.lastByte(txt, 46);
                    ref self.adv();
                    let n1 = ref tr.node(ast.N_FIELD, ps);
                    tr.a[n1] = x;
                    tr.s[n1] = txt.sub(0, dot);
                    let n2 = ref tr.node(ast.N_FIELD, ps);
                    tr.a[n2] = n1;
                    tr.s[n2] = txt.sub(dot + 1, txt.len());
                    x = n2;
                    continue;
                }
                let n = ref tr.node(ast.N_FIELD, ps);
                tr.a[n] = x;
                tr.s[n] = ref self.name();
                x = n;
            } else if k == lexer.P_QDOT {
                ref self.adv();
                let n = ref tr.node(ast.N_FIELD, ps);
                tr.a[n] = x;
                tr.f[n] = 1;
                if self.kind() == lexer.T_INT {
                    tr.s[n] = self.text();
                    ref self.adv();
                } else {
                    tr.s[n] = ref self.ident();
                }
                x = n;
            } else if k == lexer.P_LPAREN {
                x = ref self.call(ref tr, x, List<int>());
            } else if k == lexer.P_LT {
                let xk = tr.kind[x];
                if xk != ast.N_NAME && xk != ast.N_FIELD { return x; }
                let args = ref self.tryTypeArgs(ref tr);
                if !self.specOk { return x; }
                if self.kind() == lexer.P_LPAREN {
                    x = ref self.call(ref tr, x, args);
                } else if self.kind() == lexer.P_LBRACE {
                    let nm = self.dotted(tr, x);
                    if nm == "" {
                        ref self.fail("expected a type name before '\{'");
                        return x;
                    }
                    let tp = tyNamePos(tr, x);
                    let tn = ref self.typeNode(ref tr, nm, args, tp);
                    x = ref self.structLit(ref tr, tn, tp);
                } else {
                    let nm = self.dotted(tr, x);
                    if nm == "" {
                        ref self.fail("expected a type name");
                        return x;
                    }
                    let tn = ref self.typeNode(ref tr, nm, args, tyNamePos(tr, x));
                    let n = ref tr.node(ast.N_TYPEEXPR, ps);
                    tr.a[n] = tn;
                    x = n;
                }
            } else if k == lexer.P_LBRACK {
                ref self.adv();
                let saved = self.noStruct;
                self.noStruct = 0;
                let n = ref tr.node(ast.N_INDEX, ps);
                tr.a[n] = x;
                var idx = List<int>();
                while self.kind() != lexer.P_RBRACK && self.kind() != lexer.T_EOF {
                    ref idx.push(ref self.expr(ref tr));
                    if !ref self.accept(lexer.P_COMMA) { break; }
                }
                ref self.expect(lexer.P_RBRACK, "']'");
                self.noStruct = saved;
                if idx.len() > 0 { tr.b[n] = idx[0]; }
                ref tr.setList(n, idx);
                x = n;
            } else if k == lexer.P_QUESTION {
                if stopAtTry || self.canStartExprAt(1) || self.shortEnumAfter() { return x; }
                ref self.adv();
                let n = ref tr.node(ast.N_TRY, ps);
                tr.a[n] = x;
                x = n;
            } else if k == lexer.P_BANG &&
                (!self.canStartExprAt(1) || self.kindAt(1) == lexer.P_LBRACK || self.kindAt(1) == lexer.P_MINUS || self.typeTestAt(1)) {
                // x!, x![i], x! - 1, x! is T, x! as T: no expression follows a binary !
                ref self.adv();
                let n = ref tr.node(ast.N_UNWRAP, ps);
                tr.a[n] = x;
                x = n;
            } else if k == lexer.P_LBRACE && ((self.noStruct == 0 && self.structLitAhead()) || (self.noStruct > 0 && self.fieldInitAhead())) {
                let nm = self.dotted(tr, x);
                if nm == "" { return x; }
                let tp = tyNamePos(tr, x);
                let tn = ref self.typeNode(ref tr, nm, List<int>(), tp);
                x = ref self.structLit(ref tr, tn, tp);
            } else {
                return x;
            }
        }
        x
    }

    fn typeNode(ref self, ref ast.Ast tr, str nm, view List<int> args, int ps) : int {
        if nm == "List" && args.len() == 1 {
            let n = ref tr.node(ast.N_TLIST, ps);
            tr.a[n] = args[0];
            return n;
        }
        let n = ref tr.node(ast.N_TNAME, ps);
        tr.s[n] = nm;
        ref tr.setList2(n, args);
        n
    }

    fn structLit(ref self, ref ast.Ast tr, int tn, int ps) : int {
        let n = ref tr.node(ast.N_STRUCTLIT, ps);
        tr.a[n] = tn;
        ref self.expect(lexer.P_LBRACE, "'\{'");
        let saved = self.noStruct;
        self.noStruct = 0;
        var inits = List<int>();
        while self.kind() != lexer.P_RBRACE && self.kind() != lexer.T_EOF {
            let fi = ref tr.node(ast.N_FIELDINIT, self.pos());
            tr.s[fi] = ref self.ident();
            ref self.expect(lexer.P_COLON, "':'");
            tr.a[fi] = ref self.expr(ref tr);
            ref inits.push(fi);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        self.noStruct = saved;
        ref self.expect(lexer.P_RBRACE, "'\}'");
        ref tr.setList(n, inits);
        n
    }

    fn call(ref self, ref ast.Ast tr, int callee, view List<int> targs) : int {
        var ps = self.pos();
        if tr.kind[callee] == ast.N_FIELD { ps = tr.pos[callee]; }
        let n = ref tr.node(ast.N_CALL, ps);
        tr.a[n] = callee;
        ref self.expect(lexer.P_LPAREN, "'('");
        let saved = self.noStruct;
        self.noStruct = 0;
        var args = List<int>();
        while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
            if self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_COLON {
                let na = ref tr.node(ast.N_NAMEDARG, self.pos());
                tr.s[na] = ref self.ident();
                ref self.adv();
                tr.a[na] = ref self.expr(ref tr);
                ref args.push(na);
            } else {
                ref args.push(ref self.expr(ref tr));
            }
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        self.noStruct = saved;
        ref self.expect(lexer.P_RPAREN, "')'");
        ref tr.setList(n, args);
        ref tr.setList2(n, targs);
        n
    }

    // tryLambda parses x => ... or (params) => ...; it returns -1 when the
    // tokens are not a lambda.
    fn tryLambda(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        if self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_ARROW {
            let pn = ref tr.node(ast.N_PARAM, ps);
            tr.s[pn] = ref self.ident();
            tr.b[pn] = ast.M_VALUE;
            ref self.adv();
            var params = List<int>();
            ref params.push(pn);
            return ref self.lambdaBody(ref tr, ps, params);
        }
        if self.kind() != lexer.P_LPAREN { return -1; }
        var depth = 0;
        var k = 0;
        while true {
            let t = self.kindAt(k);
            if t == lexer.P_LPAREN { depth += 1; }
            else if t == lexer.P_RPAREN {
                depth -= 1;
                if depth == 0 { break; }
            } else if t == lexer.T_EOF { return -1; }
            k += 1;
        }
        if self.kindAt(k + 1) != lexer.P_ARROW { return -1; }
        ref self.adv();
        var params = List<int>();
        while self.kind() != lexer.P_RPAREN && self.kind() != lexer.T_EOF {
            let pn = ref tr.node(ast.N_PARAM, self.pos());
            tr.b[pn] = ast.M_VALUE;
            if ref self.accept(lexer.K_REF) { tr.b[pn] = ast.M_REF; } else if ref self.accept(lexer.K_VIEW) { tr.b[pn] = ast.M_VIEW; }
            if self.kind() == lexer.T_IDENT && (self.kindAt(1) == lexer.P_COMMA || self.kindAt(1) == lexer.P_RPAREN) {
                tr.s[pn] = ref self.ident();
            } else {
                tr.a[pn] = ref self.typ(ref tr);
                tr.s[pn] = ref self.ident();
            }
            ref params.push(pn);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(lexer.P_RPAREN, "')'");
        ref self.expect(lexer.P_ARROW, "'=>'");
        ref self.lambdaBody(ref tr, ps, params)
    }

    fn lambdaBody(ref self, ref ast.Ast tr, int ps, view List<int> params) : int {
        let n = ref tr.node(ast.N_LAMBDA, ps);
        ref tr.setList(n, params);
        if self.kind() == lexer.P_LBRACE {
            let saved = self.noStruct;
            self.noStruct = 0;
            tr.a[n] = ref self.parseBlock(ref tr);
            self.noStruct = saved;
        } else {
            tr.a[n] = ref self.expr(ref tr);
        }
        ref tr.d.set(n, tr.kind.len());
        n
    }

    fn primary(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.T_INT {
            if !intLitValid(self.text()) { ref self.fail("invalid integer literal {self.text()}"); }
            let n = ref tr.node(ast.N_INT, ps);
            tr.a[n] = self.t.ival[self.p];
            tr.s[n] = intSuffix(self.text());
            ref tr.s2.set(n, self.text());
            ref self.adv();
            return n;
        }
        if k == lexer.T_FLOAT {
            let fs = floatSuffix(self.text());
            if fs != "" && fs != "f32" && fs != "f64" { ref self.fail("invalid float suffix {fs}"); }
            let n = ref tr.node(ast.N_FLOAT, ps);
            tr.s[n] = self.text();
            ref self.adv();
            return n;
        }
        if k == lexer.T_STR {
            let n = ref self.parseString(ref tr);
            ref self.adv();
            return n;
        }
        if k == lexer.T_RAW || k == lexer.T_TICK {
            let n = ref tr.node(ast.N_STR, ps);
            tr.s[n] = self.text();
            tr.f[n] = 1;
            ref self.adv();
            return n;
        }
        if k == lexer.T_CHAR {
            let n = ref tr.node(ast.N_CHAR, ps);
            tr.a[n] = decodeChar(self.text());
            ref self.adv();
            return n;
        }
        if k == lexer.T_IDENT {
            let txt = self.text();
            if (txt == "sizeof" || txt == "alignof") && self.kindAt(1) == lexer.P_LPAREN {
                ref self.adv();
                ref self.adv();
                let n = ref tr.node(if txt == "sizeof" { ast.N_SIZEOF } else { ast.N_ALIGNOF }, ps);
                tr.a[n] = ref self.typ(ref tr);
                ref self.expect(lexer.P_RPAREN, "')'");
                return n;
            }
            if txt == "offsetof" && self.kindAt(1) == lexer.P_LPAREN {
                ref self.adv();
                ref self.adv();
                let n = ref tr.node(ast.N_OFFSETOF, ps);
                tr.a[n] = ref self.typ(ref tr);
                ref self.expect(lexer.P_COMMA, "','");
                tr.s[n] = ref self.ident();
                ref self.expect(lexer.P_RPAREN, "')'");
                return n;
            }
            let n = ref tr.node(ast.N_NAME, ps);
            tr.s[n] = txt;
            ref self.adv();
            return n;
        }
        if k == lexer.K_TRUE || k == lexer.K_FALSE {
            let n = ref tr.node(ast.N_BOOL, ps);
            tr.a[n] = if k == lexer.K_TRUE { 1 } else { 0 };
            ref self.adv();
            return n;
        }
        if k == lexer.K_NULL {
            ref self.adv();
            return ref tr.node(ast.N_NULL, ps);
        }
        if k == lexer.K_SELF {
            ref self.adv();
            return ref tr.node(ast.N_SELF, ps);
        }
        if k == lexer.K_IF { return ref self.parseIf(ref tr); }
        if k == lexer.K_MATCH { return ref self.parseMatch(ref tr); }
        if k == lexer.K_UNSAFE {
            ref self.adv();
            let n = ref tr.node(ast.N_UNSAFE, ps);
            tr.a[n] = ref self.parseBlock(ref tr);
            return n;
        }
        if k == lexer.P_LPAREN {
            ref self.adv();
            let saved = self.noStruct;
            self.noStruct = 0;
            if ref self.accept(lexer.P_RPAREN) {
                self.noStruct = saved;
                return ref tr.node(ast.N_TUPLE, ps);
            }
            let e = ref self.expr(ref tr);
            if self.kind() == lexer.P_COMMA {
                var elems = List<int>();
                ref elems.push(e);
                while ref self.accept(lexer.P_COMMA) {
                    if self.kind() == lexer.P_RPAREN { break; }
                    ref elems.push(ref self.expr(ref tr));
                }
                ref self.expect(lexer.P_RPAREN, "')'");
                self.noStruct = saved;
                let n = ref tr.node(ast.N_TUPLE, ps);
                ref tr.setList(n, elems);
                return n;
            }
            ref self.expect(lexer.P_RPAREN, "')'");
            self.noStruct = saved;
            let n = ref tr.node(ast.N_PAREN, ps);
            tr.a[n] = e;
            return n;
        }
        if k == lexer.P_LBRACE {
            if self.structLitAhead() { return ref self.structLit(ref tr, -1, ps); }
            let saved = self.noStruct;
            self.noStruct = 0;
            let b = ref self.parseBlock(ref tr);
            self.noStruct = saved;
            return b;
        }
        if k == lexer.P_DOT && self.kindAt(1) == lexer.T_IDENT {
            ref self.adv();
            let n = ref tr.node(ast.N_ENUMSHORT, ps);
            tr.s[n] = ref self.ident();
            return n;
        }
        if k == lexer.P_LBRACK {
            ref self.adv();
            let saved = self.noStruct;
            self.noStruct = 0;
            var items = List<int>();
            while self.kind() != lexer.P_RBRACK && self.kind() != lexer.T_EOF {
                ref items.push(ref self.expr(ref tr));
                if items.len() == 1 && ref self.accept(lexer.P_SEMI) {
                    // [value; count], a fixed array of count copies of value
                    let n = ref tr.node(ast.N_REPEATLIT, ps);
                    tr.a[n] = items[0];
                    tr.b[n] = ref self.expr(ref tr);
                    ref self.expect(lexer.P_RBRACK, "']'");
                    self.noStruct = saved;
                    return n;
                }
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(lexer.P_RBRACK, "']'");
            self.noStruct = saved;
            let n = ref tr.node(ast.N_LISTLIT, ps);
            ref tr.setList(n, items);
            return n;
        }
        ref self.errExpected("expression");
        ref self.errNode(ref tr)
    }

    // parseString decodes the current string token into N_STR, or N_INTERP
    // when it interpolates expressions (each N_FMT when it has a spec).
    fn parseString(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let s0 = self.t.start[self.p];
        let e0 = self.t.end[self.p];
        var parts = List<int>();
        var sb = StrBuf.new();
        var i = s0;
        while i < e0 {
            let c = int(self.src.byteAt(i));
            let d = if i + 1 < e0 { int(self.src.byteAt(i + 1)) } else { 0 };
            if c == 92 {
                i = ref self.escape(ref sb, i, e0);
            } else if c == 123 && d == 123 {
                ref sb.writeByte(123);
                i += 2;
            } else if c == 125 && d == 125 {
                ref sb.writeByte(125);
                i += 2;
            } else if c == 123 {
                if sb.len() > 0 {
                    let lit = ref tr.node(ast.N_STR, ps);
                    tr.s[lit] = sb.str();
                    ref sb.clear();
                    ref parts.push(lit);
                }
                let j = i + 1;
                let k = lexer.interpClose(self.src, j, e0, true);
                let inner = self.src.sub(j, k);
                let cut = splitSpec(inner);
                let exprText = if cut >= 0 { inner.sub(0, cut) } else { inner };
                var lexOffs = List<int>();
                var lexMsgs = List<str>();
                var toks = lexer.Tokens { kind: List<int>(), start: List<int>(), end: List<int>(), ival: List<int>(), at: List<int>() };
                if self.soft {
                    toks = lexer.lexAll(tr.fileNames[self.file], exprText, false, ref lexOffs, ref lexMsgs);
                } else {
                    toks = lexer.lex(tr.fileNames[self.file], exprText, false);
                }
                // Go positions the interpolations of a string that is itself inside
                // an interpolation relative to the enclosing interpolation's text
                // (from line 1, column 1): kept for identical positions
                let subBase = self.base + j;
                // where the nested text starts in this one (from 0)
                var rl = 0;
                var rc = 0;
                if self.nested {
                    var q = 0;
                    while q < j && q < self.src.len() {
                        if self.src.byteAt(q) == 10 {
                            rl += 1;
                            rc = 0;
                        } else {
                            rc += 1;
                        }
                        q += 1;
                    }
                }
                var sub = Parser { t: mem.take(toks), p: 0, src: exprText, file: self.file, base: subBase, noStruct: 0, bad: false, errOff: 0, errMsg: "", specOk: false, patIsChar: false, arrows: 0, arrowOff: 0, nested: true, arrowAt: List<int>(), arrowKind: List<int>(), arrowSemi: List<int>(), arrowEnd: List<int>(), arrowMulti: List<bool>(), errOffs: List<int>(), errMsgs: List<str>(), soft: self.soft, rel: self.nested, relLine: rl, relCol: rc };
                // the interpolation's lexing errors, at their place in the
                // source (sub positions its text as its tokens are)
                var k2 = 0;
                while k2 < lexOffs.len() {
                    ref self.failAt(sub.offOf(lexOffs[k2]), lexMsgs[k2]);
                    k2 += 1;
                }
                if sub.t.kind.len() == 1 && !self.soft { ref self.fail("empty interpolation \{}; write \\\{ and \\\} for literal braces"); }
                var e = ref sub.expr(ref tr);
                if sub.kind() != lexer.T_EOF { ref sub.fail("unexpected {sub.describe()} in interpolation"); }
                k2 = 0;
                while k2 < sub.errOffs.len() {
                    ref self.failAt(sub.errOffs[k2], sub.errMsgs[k2]);
                    k2 += 1;
                }
                if cut >= 0 {
                    let fm = ref tr.node(ast.N_FMT, tr.pos[e]);
                    tr.a[fm] = e;
                    tr.s[fm] = inner.sub(cut + 1, inner.len());
                    e = fm;
                }
                ref parts.push(e);
                i = if k < e0 && self.src.byteAt(k) == 125 { k + 1 } else { k };
            } else {
                ref sb.writeByte(u8(c));
                i += 1;
            }
        }
        if parts.len() == 0 {
            let n = ref tr.node(ast.N_STR, ps);
            tr.s[n] = sb.str();
            return n;
        }
        if sb.len() > 0 {
            let lit = ref tr.node(ast.N_STR, ps);
            tr.s[lit] = sb.str();
            ref parts.push(lit);
        }
        let n = ref tr.node(ast.N_INTERP, ps);
        ref tr.setList(n, parts);
        n
    }

    // escape decodes the escape at i (a backslash) into sb and returns the
    // index after it.
    fn escape(ref self, ref StrBuf sb, int i, int end) : int {
        let d = if i + 1 < end { int(self.src.byteAt(i + 1)) } else { 0 };
        if d == 110 { ref sb.writeByte(10); }
        else if d == 116 { ref sb.writeByte(9); }
        else if d == 114 { ref sb.writeByte(13); }
        else if d == 48 { ref sb.writeByte(0); }
        else if d == 92 || d == 34 || d == 39 || d == 123 || d == 125 { ref sb.writeByte(u8(d)); }
        else if d == 120 {
            let h1 = if i + 2 < end { lexer.hexVal(int(self.src.byteAt(i + 2))) } else { -1 };
            let h2 = if i + 3 < end { lexer.hexVal(int(self.src.byteAt(i + 3))) } else { -1 };
            if h1 < 0 || h2 < 0 {
                if !self.soft { ref self.fail("bad \\x escape"); }
                return i + 2;
            }
            ref sb.writeByte(u8(h1 * 16 + h2));
            return i + 4;
        } else if d == 117 && i + 2 < end && self.src.byteAt(i + 2) == 123 {
            var k = i + 3;
            var v = 0;
            while k < end && self.src.byteAt(k) != 125 {
                let h = lexer.hexVal(int(self.src.byteAt(k)));
                if h < 0 { break; }
                v = v * 16 + h;
                k += 1;
            }
            if k >= end || self.src.byteAt(k) != 125 {
                if self.soft {
                    // Go takes everything up to the next '}' (its leading hex
                    // digits are the value), or goes on after the u
                    var q = k;
                    while q < end && self.src.byteAt(q) != 125 { q += 1; }
                    if q < end {
                        writeUtf8(ref sb, v);
                        return q + 1;
                    }
                    return i + 2;
                }
                ref self.fail("bad \\u escape, use \\u\{XXXX}");
                return i + 2;
            }
            writeUtf8(ref sb, v);
            return k + 1;
        } else {
            if !self.soft { ref self.fail("unknown escape \\{self.src.sub(i + 1, i + 2)}"); }
        }
        i + 2
    }
}

const MIN_INT = -9223372036854775807 - 1;

// intLitValid reports whether an integer literal's digits fit 64 bits in
// its base (Go's parseIntLit).
fn intLitValid(view str s) : bool {
    var body = "{s}";
    let low = s.toLower();
    var start = 0;
    var base = 10;
    if low.startsWith("0x") || low.startsWith("0b") || low.startsWith("0o") {
        start = 2;
        base = if low.startsWith("0x") { 16 } else if low.startsWith("0b") { 2 } else { 8 };
    }
    var k = start;
    while k < s.len() && s.byteAt(k) != 105 && s.byteAt(k) != 117 { k += 1; }
    body = s.sub(start, k);
    var n = 0;
    var digits = 0;
    let cutoff = int.wrap(u64(18446744073709551615) / u64(base)) + 1;
    var i = 0;
    while i < body.len() {
        let c = int(body.byteAt(i)) | 32;
        i += 1;
        if c == 127 { continue; } // '_' | 32
        var d = 99;
        if c >= 48 && c <= 57 { d = c - 48; } else if c >= 97 && c <= 122 { d = c - 87; }
        if d >= base { return false; }
        if !((n ^ MIN_INT) < (cutoff ^ MIN_INT)) { return false; }
        n = n * base;
        let n1 = n + d;
        if (n1 ^ MIN_INT) < (n ^ MIN_INT) { return false; }
        n = n1;
        digits += 1;
    }
    digits > 0
}

// floatSuffix is a float literal's suffix from its first 'f'.
fn floatSuffix(view str s) : str {
    var k = 0;
    while k < s.len() && s.byteAt(k) != 102 { k += 1; }
    s.sub(k, s.len())
}

// intSuffix gives an integer literal's type suffix (u8, i32), or "".
fn intSuffix(view str s) : str {
    let hex = s.len() > 1 && s.byteAt(0) == 48 && (s.byteAt(1) == 120 || s.byteAt(1) == 88);
    var i = if hex { 2 } else { 0 };
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 105 || c == 117 { return s.sub(i, s.len()); }
        i += 1;
    }
    ""
}

fn writeUtf8(ref StrBuf sb, int v) {
    if v < 128 {
        ref sb.writeByte(u8(v));
    } else if v < 2048 {
        ref sb.writeByte(u8(192 | (v >> 6)));
        ref sb.writeByte(u8(128 | (v & 63)));
    } else if v < 65536 {
        ref sb.writeByte(u8(224 | (v >> 12)));
        ref sb.writeByte(u8(128 | ((v >> 6) & 63)));
        ref sb.writeByte(u8(128 | (v & 63)));
    } else {
        ref sb.writeByte(u8(240 | (v >> 18)));
        ref sb.writeByte(u8(128 | ((v >> 12) & 63)));
        ref sb.writeByte(u8(128 | ((v >> 6) & 63)));
        ref sb.writeByte(u8(128 | (v & 63)));
    }
}

// decodeChar gives the code point of a char literal's text (between the quotes).
fn decodeChar(view str s) : int {
    if s.len() == 0 { return 0; }
    let c = int(s.byteAt(0));
    if c == 92 && s.len() >= 2 {
        let d = int(s.byteAt(1));
        if d == 110 { return 10; }
        if d == 116 { return 9; }
        if d == 114 { return 13; }
        if d == 48 { return 0; }
        if d == 120 && s.len() >= 4 { return lexer.hexVal(int(s.byteAt(2))) * 16 + lexer.hexVal(int(s.byteAt(3))); }
        if d == 117 {
            var v = 0;
            var k = 3;
            while k < s.len() && s.byteAt(k) != 125 {
                v = v * 16 + lexer.hexVal(int(s.byteAt(k)));
                k += 1;
            }
            return v;
        }
        return d;
    }
    if c < 128 { return c; }
    // UTF-8
    if c < 224 { return ((c & 31) << 6) | (int(s.byteAt(1)) & 63); }
    if c < 240 { return ((c & 15) << 12) | ((int(s.byteAt(1)) & 63) << 6) | (int(s.byteAt(2)) & 63); }
    ((c & 7) << 18) | ((int(s.byteAt(1)) & 63) << 12) | ((int(s.byteAt(2)) & 63) << 6) | (int(s.byteAt(3)) & 63)
}

// splitSpec finds the colon that starts a format spec in "expr:spec" (the
// last one outside brackets, strings, char literals and comments, when
// what follows looks like a spec), or -1.
fn splitSpec(view str s) : int {
    var depth = 0;
    var last = -1;
    var i = 0;
    while i < s.len() {
        let k = lexer.skipNested(s, i, s.len());
        if k != i {
            i = k;
            continue;
        }
        let c = int(s.byteAt(i));
        if c == 40 || c == 91 || c == 123 {
            depth += 1;
        } else if c == 41 || c == 93 || c == 125 {
            depth -= 1;
        } else if c == 58 && depth == 0 {
            last = i;
        }
        i += 1;
    }
    if last < 0 || last == s.len() - 1 { return -1; }
    let spec = s.sub(last + 1, s.len());
    if spec == "hex" || spec == "HEX" || spec == "bin" || spec == "%" || spec == "?" { return last; }
    let chars = "<>^+-#0123456789.xXbBoeEfFgG%sdhcp?";
    var start = 0;
    if spec.len() >= 2 {
        let c1 = int(spec.byteAt(1));
        let c0 = int(spec.byteAt(0));
        if (c1 == 60 || c1 == 62 || c1 == 94) && c0 >= 32 && c0 <= 126 { start = 1; }
    }
    var j = start;
    while j < spec.len() {
        var found = false;
        var q = 0;
        while q < chars.len() {
            if chars.byteAt(q) == spec.byteAt(j) { found = true; }
            q += 1;
        }
        if !found { return -1; }
        j += 1;
    }
    last
}

// parseFile parses one source file into an N_MODULE node, or reports the
// first error and exits.
fn parseFile(ref ast.Ast tr, str modName, str fileName, str src0, bool allowTicks) : int {
    let src = lexer.stripBom(src0);
    var pe = newParseErrors();
    let m = parseFileE(ref tr, modName, fileName, src, allowTicks, false, ref pe);
    if pe.bad { util.die("{fileName}:{ast.lineColOf(src, pe.errOff)}: error: {pe.errMsg}"); }
    if pe.arrows > 0 { util.die("{fileName}:{ast.lineColOf(src, pe.arrowOff)}: error: {arrowMessage(pe.arrows)}"); }
    m
}

// arrowMessage is the error for a file with n old function bodies.
fn arrowMessage(int n) : str {
    "functions no longer use ->: write the body in braces, fn name(...) : T \{ ... }, or fn name(...) : T unsafe \{ ... } ({n} function(s) in this file; bic fmt --fix -w rewrites them)"
}

// ParseErrors is what a parse found wrong: the first lexing or syntax
// error, and the old function bodies (see Parser.arrowBody).
struct ParseErrors {
    bool bad;
    int errOff;
    str errMsg;
    // every error, lexing errors first (soft mode)
    List<int> errOffs;
    List<str> errMsgs;
    int arrows;
    int arrowOff;
    List<int> arrowAt;
    List<int> arrowKind;
    List<int> arrowSemi;
    List<int> arrowEnd;
    List<bool> arrowMulti;
}

fn newParseErrors() : ParseErrors {
    ParseErrors {
        bad: false, errOff: 0, errMsg: "", errOffs: List<int>(), errMsgs: List<str>(), arrows: 0, arrowOff: 0, arrowAt: List<int>(), arrowKind: List<int>(), arrowSemi: List<int>(),
        arrowEnd: List<int>(), arrowMulti: List<bool>(),
    }
}

// parseFileE parses one source file into an N_MODULE node and leaves what
// went wrong in pe; with soft, lexing errors are recorded there too
// instead of ending the program.
fn parseFileE(ref ast.Ast tr, str modName, str fileName, str src0, bool allowTicks, bool soft, ref ParseErrors pe) : int {
    // positions count from the first character after a byte order mark
    let src = lexer.stripBom(src0);
    let file = ref tr.addFile(fileName, src);
    var lexErr = "";
    var lexOff = 0;
    var lexOffs = List<int>();
    var lexMsgs = List<str>();
    var toks = lexer.Tokens { kind: List<int>(), start: List<int>(), end: List<int>(), ival: List<int>(), at: List<int>() };
    if soft {
        toks = lexer.lexAll(fileName, src, allowTicks, ref lexOffs, ref lexMsgs);
        if lexMsgs.len() > 0 {
            lexErr = lexMsgs[0];
            lexOff = lexOffs[0];
        }
    } else {
        toks = lexer.lex(fileName, src, allowTicks);
    }
    var p = Parser {
        t: mem.take(toks), p: 0, src: src, file: file, base: 0, noStruct: 0, bad: false, errOff: 0, errMsg: "", specOk: false, patIsChar: false,
        arrows: 0, arrowOff: 0, nested: false, arrowAt: List<int>(), arrowKind: List<int>(), arrowSemi: List<int>(), arrowEnd: List<int>(),
        arrowMulti: List<bool>(), errOffs: List<int>(), errMsgs: List<str>(), soft: soft, rel: false, relLine: 0, relCol: 0,
    };
    let m = ref p.parseModule(ref tr, modName);
    pe.errOffs = lexOffs;
    pe.errMsgs = lexMsgs;
    var k = 0;
    while k < p.errOffs.len() {
        ref pe.errOffs.push(p.errOffs[k]);
        ref pe.errMsgs.push(p.errMsgs[k]);
        k += 1;
    }
    pe.bad = p.bad;
    pe.errOff = p.errOff;
    pe.errMsg = p.errMsg;
    if lexErr != "" && (!p.bad || lexOff <= p.errOff) {
        pe.bad = true;
        pe.errOff = lexOff;
        pe.errMsg = lexErr;
    }
    pe.arrows = p.arrows;
    pe.arrowOff = p.arrowOff;
    pe.arrowAt = p.arrowAt;
    pe.arrowKind = p.arrowKind;
    pe.arrowSemi = p.arrowSemi;
    pe.arrowEnd = p.arrowEnd;
    pe.arrowMulti = p.arrowMulti;
    m
}

fn hasNewline(view str src, int a, int b) : bool {
    var i = a;
    while i < b && i < src.len() {
        if src.byteAt(i) == 10 { return true; }
        i += 1;
    }
    false
}

// patNodeValue is the value of a pattern literal: an integer, a negated
// integer or a character.
fn patNodeValue(view ast.Ast tr, int n) : int {
    let k = tr.kind[n];
    if k == ast.N_INT || k == ast.N_CHAR { return tr.a[n]; }
    if k == ast.N_UNARY && tr.a[n] == lexer.P_MINUS && tr.kind[tr.b[n]] == ast.N_INT { return -tr.a[tr.b[n]]; }
    0
}

// tyNamePos is the position of the type name an expression stands for:
// a qualified name (mod.T) is at its module name, as in Go.
fn tyNamePos(view ast.Ast tr, int x) : int {
    if tr.kind[x] == ast.N_FIELD && tr.kind[tr.a[x]] == ast.N_NAME { return tr.pos[tr.a[x]]; }
    tr.pos[x]
}
