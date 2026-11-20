// parser: recursive descent from tokens to the syntax tree.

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
}

// precedence levels, as in the reference compiler
const PREC_OR = 2;
const PREC_AND = 3;
const PREC_CMP = 4;
const PREC_BITOR = 6;
const PREC_BITXOR = 7;
const PREC_BITAND = 8;
const PREC_SHIFT = 9;
const PREC_ADD = 10;
const PREC_MUL = 11;

// binary operator codes stored in N_BINARY.a (lexer punct kinds, plus SHR)
const OP_SHR = 200;

impl Parser {
    fn kind(view self) : int { self.t.kind[self.p] }
    fn kindAt(view self, int k) : int {
        let j = self.p + k;
        if j < self.t.kind.len() { self.t.kind[j] } else { lexer.T_EOF }
    }
    fn pos(view self) : int { self.file * 4294967296 + self.base + self.t.start[self.p] }
    fn text(view self) : str { self.src.sub(self.t.start[self.p], self.t.end[self.p]) }
    fn textAt(view self, int k) : str { self.src.sub(self.t.start[self.p + k], self.t.end[self.p + k]) }
    fn adv(ref self) { self.p += 1; }

    fn fail(view self, view ast.Ast tr, str msg) : int {
        let off = self.base + self.t.start[self.p];
        util.die("{tr.fileNames[self.file]}:{ast.lineColOf(tr.fileSrcs[self.file], off)}: error: {msg}");
        -1
    }

    fn expect(ref self, view ast.Ast tr, int k, str what) {
        if self.kind() != k { self.fail(tr, "expected {what}"); }
        self.p += 1;
    }

    fn accept(ref self, int k) : bool {
        if self.kind() == k {
            self.p += 1;
            return true;
        }
        false
    }

    // ident accepts an identifier or a keyword used as a name (after '.').
    fn ident(ref self, view ast.Ast tr) : str {
        let k = self.kind();
        if k != lexer.T_IDENT && k < 100 { self.fail(tr, "expected a name"); }
        let s = self.text();
        self.p += 1;
        s
    }

    fn isIdentText(view self, str s) : bool { self.kind() == lexer.T_IDENT && self.text() == s }

    // ---------------------------------------------------------------- files

    fn parseModule(ref self, ref ast.Ast tr, str name) : int {
        let m = ref tr.node(ast.N_MODULE, self.pos());
        tr.s[m] = name;
        var decls = List<int>();
        while self.kind() != lexer.T_EOF {
            if self.isIdentText("priv") { ref self.adv(); }
            let k = self.kind();
            if k == lexer.K_IMPORT {
                let n = ref tr.node(ast.N_IMPORT, self.pos());
                ref self.adv();
                var sb = StrBuf.new();
                ref sb.write(ref self.ident(tr));
                while ref self.accept(lexer.P_DOT) {
                    ref sb.write(".");
                    ref sb.write(ref self.ident(tr));
                }
                if self.isIdentText("as") { self.fail(tr, "import ... as is not supported"); }
                tr.s[n] = sb.str();
                ref self.expect(tr, lexer.P_SEMI, "';'");
                ref decls.push(n);
            } else if k == lexer.K_CONST {
                ref decls.push(ref self.parseConst(ref tr));
            } else if k == lexer.K_FN {
                ref decls.push(ref self.parseFn(ref tr));
            } else if k == lexer.K_STRUCT {
                ref decls.push(ref self.parseStruct(ref tr));
            } else if k == lexer.K_ENUM {
                ref decls.push(ref self.parseEnum(ref tr));
            } else if k == lexer.K_IMPL {
                ref decls.push(ref self.parseImpl(ref tr));
            } else {
                self.fail(tr, "expected a declaration (fn, struct, enum, impl, const, import)");
            }
        }
        ref tr.setList(m, decls);
        m
    }

    fn parseConst(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_CONST, self.pos());
        ref self.adv();
        if !(self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_ASSIGN) {
            tr.a[n] = ref self.parseType(ref tr);
        }
        tr.s[n] = ref self.ident(tr);
        ref self.expect(tr, lexer.P_ASSIGN, "'='");
        tr.b[n] = ref self.expr(ref tr);
        ref self.expect(tr, lexer.P_SEMI, "';'");
        n
    }

    fn parseType(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        if self.isIdentText("List") && self.kindAt(1) == lexer.P_LT {
            ref self.adv();
            ref self.adv();
            let n = ref tr.node(ast.N_TLIST, ps);
            tr.a[n] = ref self.parseType(ref tr);
            ref self.expect(tr, lexer.P_GT, "'>'");
            return n;
        }
        let n = ref tr.node(ast.N_TNAME, ps);
        var sb = StrBuf.new();
        ref sb.write(ref self.ident(tr));
        while self.kind() == lexer.P_DOT && self.kindAt(1) == lexer.T_IDENT {
            ref self.adv();
            ref sb.write(".");
            ref sb.write(ref self.ident(tr));
        }
        tr.s[n] = sb.str();
        if self.kind() == lexer.P_QUESTION { self.fail(tr, "nullable types are not supported"); }
        if self.kind() == lexer.P_LT { self.fail(tr, "generic types other than List are not supported"); }
        n
    }

    fn parseFn(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_FN, self.pos());
        ref self.adv();
        tr.s[n] = ref self.ident(tr);
        tr.c[n] = ast.M_NONE;
        if self.kind() == lexer.P_LT { self.fail(tr, "generic functions are not supported"); }
        ref self.expect(tr, lexer.P_LPAREN, "'('");
        var params = List<int>();
        var first = true;
        while self.kind() != lexer.P_RPAREN {
            var mode = ast.M_VALUE;
            if ref self.accept(lexer.K_REF) { mode = ast.M_REF; } else if ref self.accept(lexer.K_VIEW) { mode = ast.M_VIEW; }
            if first && self.kind() == lexer.K_SELF {
                ref self.adv();
                tr.c[n] = mode;
            } else {
                let pn = ref tr.node(ast.N_PARAM, self.pos());
                tr.b[pn] = mode;
                tr.a[pn] = ref self.parseType(ref tr);
                tr.s[pn] = ref self.ident(tr);
                if self.kind() == lexer.P_ASSIGN { self.fail(tr, "default arguments are not supported"); }
                ref params.push(pn);
            }
            first = false;
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(tr, lexer.P_RPAREN, "')'");
        ref tr.setList(n, params);
        if ref self.accept(lexer.P_COLON) {
            tr.a[n] = ref self.parseType(ref tr);
        }
        if self.kind() == lexer.K_UNSAFE { self.fail(tr, "unsafe is not supported"); }
        tr.b[n] = ref self.parseBlock(ref tr);
        tr.d[n] = tr.kind.len();
        n
    }

    fn parseStruct(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_STRUCT, self.pos());
        ref self.adv();
        tr.s[n] = ref self.ident(tr);
        if self.kind() != lexer.P_LBRACE { self.fail(tr, "expected '\{' (generic, packed and derived structs are not supported)"); }
        ref self.adv();
        var members = List<int>();
        while self.kind() != lexer.P_RBRACE {
            if self.isIdentText("priv") { ref self.adv(); }
            if self.kind() == lexer.K_FN {
                ref members.push(ref self.parseFn(ref tr));
            } else {
                let f = ref tr.node(ast.N_FIELDDECL, self.pos());
                tr.a[f] = ref self.parseType(ref tr);
                tr.s[f] = ref self.ident(tr);
                if ref self.accept(lexer.P_ASSIGN) { tr.b[f] = ref self.expr(ref tr); }
                ref self.expect(tr, lexer.P_SEMI, "';'");
                ref members.push(f);
            }
        }
        ref self.adv();
        ref tr.setList(n, members);
        n
    }

    fn parseEnum(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_ENUM, self.pos());
        ref self.adv();
        tr.s[n] = ref self.ident(tr);
        ref self.expect(tr, lexer.P_LBRACE, "'\{'");
        var vs = List<int>();
        while self.kind() != lexer.P_RBRACE {
            let v = ref tr.node(ast.N_VARIANT, self.pos());
            tr.s[v] = ref self.ident(tr);
            if self.kind() == lexer.P_LPAREN { self.fail(tr, "enum variants with data are not supported"); }
            ref vs.push(v);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(tr, lexer.P_RBRACE, "'\}'");
        ref tr.setList(n, vs);
        n
    }

    fn parseImpl(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_IMPL, self.pos());
        ref self.adv();
        if self.kind() == lexer.P_LT { self.fail(tr, "generic impl blocks are not supported"); }
        tr.s[n] = ref self.ident(tr);
        ref self.expect(tr, lexer.P_LBRACE, "'\{'");
        var fns = List<int>();
        while self.kind() != lexer.P_RBRACE {
            if self.isIdentText("priv") { ref self.adv(); }
            if self.kind() != lexer.K_FN { self.fail(tr, "expected fn"); }
            ref fns.push(ref self.parseFn(ref tr));
        }
        ref self.adv();
        ref tr.setList(n, fns);
        n
    }

    // ---------------------------------------------------------------- statements

    fn parseBlock(ref self, ref ast.Ast tr) : int {
        let n = ref tr.node(ast.N_BLOCK, self.pos());
        ref self.expect(tr, lexer.P_LBRACE, "'\{'");
        let saved = self.noStruct;
        self.noStruct = 0;
        var stmts = List<int>();
        while self.kind() != lexer.P_RBRACE {
            let k = self.kind();
            if k == lexer.K_IF || k == lexer.K_MATCH || k == lexer.P_LBRACE {
                var s = -1;
                if k == lexer.K_IF { s = ref self.parseIf(ref tr); }
                else if k == lexer.K_MATCH { s = ref self.parseMatch(ref tr); }
                else { s = ref self.parseBlock(ref tr); }
                if self.kind() == lexer.P_RBRACE {
                    tr.a[n] = s;
                } else if self.kind() == lexer.P_DOT || self.kind() == lexer.P_SEMI && false {
                    self.fail(tr, "unexpected '.' after a block");
                } else {
                    ref self.accept(lexer.P_SEMI);
                    ref stmts.push(s);
                }
            } else {
                let s = ref self.parseStmt(ref tr);
                if s < 0 {
                    // a tail expression: the block's value
                    tr.a[n] = -s - 2;
                    if self.kind() != lexer.P_RBRACE { self.fail(tr, "expected ';'"); }
                } else {
                    ref stmts.push(s);
                }
            }
        }
        ref self.adv();
        self.noStruct = saved;
        ref tr.setList(n, stmts);
        n
    }

    // parseStmt returns a statement node, or -(expr + 2) for an expression
    // left without ';' before the block's closing brace.
    fn parseStmt(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.K_LET || k == lexer.K_VAR {
            let n = ref tr.node(ast.N_LET, ps);
            tr.c[n] = if k == lexer.K_VAR { 1 } else { 0 };
            ref self.adv();
            if !(self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_ASSIGN) {
                tr.a[n] = ref self.parseType(ref tr);
            }
            tr.s[n] = ref self.ident(tr);
            ref self.expect(tr, lexer.P_ASSIGN, "'=' (every variable needs an initial value)");
            tr.b[n] = ref self.expr(ref tr);
            ref self.expect(tr, lexer.P_SEMI, "';'");
            return n;
        }
        if k == lexer.K_RETURN {
            let n = ref tr.node(ast.N_RETURN, ps);
            ref self.adv();
            if self.kind() != lexer.P_SEMI { tr.a[n] = ref self.expr(ref tr); }
            ref self.expect(tr, lexer.P_SEMI, "';'");
            return n;
        }
        if k == lexer.K_BREAK || k == lexer.K_CONTINUE {
            let n = ref tr.node(if k == lexer.K_BREAK { ast.N_BREAK } else { ast.N_CONTINUE }, ps);
            ref self.adv();
            ref self.expect(tr, lexer.P_SEMI, "';'");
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
        if k == lexer.K_FOR {
            ref self.adv();
            let name = ref self.ident(tr);
            ref self.expect(tr, lexer.K_IN, "'in'");
            if self.kind() == lexer.K_REF { self.fail(tr, "for ... in ref is not supported"); }
            self.noStruct += 1;
            let lo = ref self.binary(ref tr, PREC_BITOR);
            var n = -1;
            if self.kind() == lexer.P_DOTDOT || self.kind() == lexer.P_DOTDOTEQ {
                n = ref tr.node(ast.N_FORRANGE, ps);
                tr.d[n] = if self.kind() == lexer.P_DOTDOTEQ { 1 } else { 0 };
                ref self.adv();
                tr.a[n] = lo;
                tr.b[n] = ref self.binary(ref tr, PREC_BITOR);
                self.noStruct -= 1;
                tr.c[n] = ref self.parseBlock(ref tr);
            } else {
                n = ref tr.node(ast.N_FORIN, ps);
                tr.a[n] = lo;
                self.noStruct -= 1;
                tr.b[n] = ref self.parseBlock(ref tr);
            }
            tr.s[n] = name;
            return n;
        }
        if k == lexer.K_DEFER || k == lexer.K_LOOP || k == lexer.K_UNSAFE {
            return self.fail(tr, "this statement is not supported");
        }
        let e = ref self.expr(ref tr);
        let op = self.kind();
        if op == lexer.P_ASSIGN || (op >= lexer.P_PLUSEQ && op <= lexer.P_CARETEQ) || op == lexer.P_SHLEQ {
            let n = ref tr.node(ast.N_ASSIGN, ps);
            ref self.adv();
            tr.a[n] = op;
            tr.b[n] = e;
            tr.c[n] = ref self.expr(ref tr);
            ref self.expect(tr, lexer.P_SEMI, "';'");
            return n;
        }
        if self.kind() == lexer.P_RBRACE { return -e - 2; }
        ref self.expect(tr, lexer.P_SEMI, "';'");
        let n = ref tr.node(ast.N_EXPRSTMT, ps);
        tr.a[n] = e;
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
        ref self.expect(tr, lexer.P_LBRACE, "'\{'");
        let saved = self.noStruct;
        self.noStruct = 0;
        var arms = List<int>();
        while self.kind() != lexer.P_RBRACE {
            let arm = ref tr.node(ast.N_ARM, self.pos());
            var pats = List<int>();
            while true {
                ref pats.push(ref self.parsePattern(ref tr));
                if !ref self.accept(lexer.P_PIPE) { break; }
            }
            if self.kind() == lexer.K_IF { self.fail(tr, "match guards are not supported"); }
            ref self.expect(tr, lexer.P_ARROW, "'=>'");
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
                if !isBlock || self.kind() == lexer.P_RBRACE { break; }
            }
        }
        ref self.expect(tr, lexer.P_RBRACE, "'\}'");
        self.noStruct = saved;
        ref tr.setList(n, arms);
        n
    }

    fn parsePattern(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.T_IDENT && self.text() == "_" {
            ref self.adv();
            return ref tr.node(ast.N_PWILD, ps);
        }
        if k == lexer.T_INT || k == lexer.P_MINUS {
            var neg = false;
            if ref self.accept(lexer.P_MINUS) { neg = true; }
            if self.kind() != lexer.T_INT { return self.fail(tr, "expected an integer"); }
            var v = self.t.ival[self.p];
            if neg { v = -v; }
            ref self.adv();
            if self.kind() == lexer.P_DOTDOT || self.kind() == lexer.P_DOTDOTEQ {
                let n = ref tr.node(ast.N_PRANGE, ps);
                tr.c[n] = if self.kind() == lexer.P_DOTDOTEQ { 1 } else { 0 };
                ref self.adv();
                var neg2 = false;
                if ref self.accept(lexer.P_MINUS) { neg2 = true; }
                if self.kind() != lexer.T_INT { return self.fail(tr, "expected an integer"); }
                var w = self.t.ival[self.p];
                if neg2 { w = -w; }
                ref self.adv();
                tr.a[n] = v;
                tr.b[n] = w;
                return n;
            }
            let n = ref tr.node(ast.N_PINT, ps);
            tr.a[n] = v;
            return n;
        }
        if k == lexer.T_STR {
            let e = ref self.primary(ref tr);
            if tr.kind[e] != ast.N_STR { return self.fail(tr, "interpolated strings cannot be patterns"); }
            let n = ref tr.node(ast.N_PSTR, ps);
            tr.s[n] = tr.s[e];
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
        var name = ref self.ident(tr);
        while ref self.accept(lexer.P_DOT) { name = ref self.ident(tr); }
        if self.kind() == lexer.P_LPAREN { return self.fail(tr, "variant bindings are not supported"); }
        let n = ref tr.node(ast.N_PNAME, ps);
        tr.s[n] = name;
        n
    }

    // ---------------------------------------------------------------- expressions

    fn expr(ref self, ref ast.Ast tr) : int {
        let e = ref self.binary(ref tr, PREC_OR);
        if self.kind() == lexer.P_QUESTION { return self.fail(tr, "'?' is not supported"); }
        if self.kind() == lexer.P_QQ { return self.fail(tr, "'??' is not supported"); }
        e
    }

    fn binPrec(view self) : int {
        let k = self.kind();
        if k == lexer.P_OROR { return PREC_OR; }
        if k == lexer.P_ANDAND { return PREC_AND; }
        if k == lexer.P_EQ || k == lexer.P_NE || k == lexer.P_LT || k == lexer.P_LE || k == lexer.P_GE { return PREC_CMP; }
        if k == lexer.P_GT {
            if self.kindAt(1) == lexer.P_GT && self.t.start[self.p + 1] == self.t.end[self.p] { return PREC_SHIFT; }
            return PREC_CMP;
        }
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
            let prec = self.binPrec();
            if prec < minPrec || prec < 0 { break; }
            let ps = self.pos();
            var op = self.kind();
            if op == lexer.P_GT && prec == PREC_SHIFT {
                op = OP_SHR;
                ref self.adv();
            }
            ref self.adv();
            let r = ref self.binary(ref tr, prec + 1);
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
        if k == lexer.P_MINUS || k == lexer.P_BANG || k == lexer.P_TILDE {
            ref self.adv();
            let x = ref self.unary(ref tr);
            if k == lexer.P_MINUS && tr.kind[x] == ast.N_INT {
                tr.a[x] = -tr.a[x];
                return x;
            }
            let n = ref tr.node(ast.N_UNARY, ps);
            tr.a[n] = k;
            tr.b[n] = x;
            return n;
        }
        if k == lexer.K_REF {
            ref self.adv();
            let n = ref tr.node(ast.N_REF, ps);
            tr.a[n] = ref self.unary(ref tr);
            return n;
        }
        let p = ref self.primary(ref tr);
        ref self.postfix(ref tr, p)
    }

    // dotted renders a name chain (a.b.C) as a string, or "" if e is not one.
    fn dotted(view self, view ast.Ast tr, int e) : str {
        if tr.kind[e] == ast.N_NAME { return tr.s[e]; }
        if tr.kind[e] == ast.N_FIELD {
            let l = self.dotted(tr, tr.a[e]);
            if l == "" { return ""; }
            return "{l}.{tr.s[e]}";
        }
        ""
    }

    fn structLitAhead(view self) : bool {
        if self.kind() != lexer.P_LBRACE { return false; }
        let k1 = self.kindAt(1);
        if (k1 == lexer.T_IDENT || k1 >= 100) && self.kindAt(2) == lexer.P_COLON { return true; }
        k1 == lexer.P_RBRACE && self.noStruct == 0
    }

    fn postfix(ref self, ref ast.Ast tr, int start) : int {
        var e = start;
        while true {
            let k = self.kind();
            let ps = self.pos();
            if k == lexer.P_DOT {
                ref self.adv();
                let n = ref tr.node(ast.N_FIELD, ps);
                tr.a[n] = e;
                tr.s[n] = ref self.ident(tr);
                e = n;
            } else if k == lexer.P_LPAREN {
                ref self.adv();
                let saved = self.noStruct;
                self.noStruct = 0;
                var args = List<int>();
                while self.kind() != lexer.P_RPAREN {
                    if self.kind() == lexer.T_IDENT && self.kindAt(1) == lexer.P_COLON {
                        return self.fail(tr, "named arguments are not supported");
                    }
                    ref args.push(ref self.expr(ref tr));
                    if !ref self.accept(lexer.P_COMMA) { break; }
                }
                ref self.expect(tr, lexer.P_RPAREN, "')'");
                self.noStruct = saved;
                let n = ref tr.node(ast.N_CALL, ps);
                tr.a[n] = e;
                ref tr.setList(n, args);
                e = n;
            } else if k == lexer.P_LBRACK {
                ref self.adv();
                let saved = self.noStruct;
                self.noStruct = 0;
                let n = ref tr.node(ast.N_INDEX, ps);
                tr.a[n] = e;
                tr.b[n] = ref self.expr(ref tr);
                ref self.expect(tr, lexer.P_RBRACK, "']'");
                self.noStruct = saved;
                e = n;
            } else if k == lexer.P_LBRACE && self.structLitAhead() {
                let name = self.dotted(tr, e);
                if name == "" { break; }
                let last = tr.s[e];
                let c0 = int(last.byteAt(0));
                if c0 < 65 || c0 > 90 { break; }
                e = ref self.structLit(ref tr, name, tr.pos[e]);
            } else if k == lexer.P_QDOT || k == lexer.P_BANG && self.kindAt(1) != lexer.P_ASSIGN && false {
                return self.fail(tr, "'?.' is not supported");
            } else {
                break;
            }
        }
        e
    }

    fn structLit(ref self, ref ast.Ast tr, str name, int ps) : int {
        let n = ref tr.node(ast.N_STRUCTLIT, ps);
        let tn = ref tr.node(ast.N_TNAME, ps);
        tr.s[tn] = name;
        tr.a[n] = tn;
        ref self.adv();
        let saved = self.noStruct;
        self.noStruct = 0;
        var inits = List<int>();
        while self.kind() != lexer.P_RBRACE {
            let fi = ref tr.node(ast.N_FIELDINIT, self.pos());
            tr.s[fi] = ref self.ident(tr);
            ref self.expect(tr, lexer.P_COLON, "':'");
            tr.a[fi] = ref self.expr(ref tr);
            ref inits.push(fi);
            if !ref self.accept(lexer.P_COMMA) { break; }
        }
        ref self.expect(tr, lexer.P_RBRACE, "'\}'");
        self.noStruct = saved;
        ref tr.setList(n, inits);
        n
    }

    fn primary(ref self, ref ast.Ast tr) : int {
        let ps = self.pos();
        let k = self.kind();
        if k == lexer.T_INT {
            let n = ref tr.node(ast.N_INT, ps);
            tr.a[n] = self.t.ival[self.p];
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
            ref self.adv();
            return n;
        }
        if k == lexer.T_CHAR { return self.fail(tr, "char literals are not supported"); }
        if k == lexer.K_TRUE || k == lexer.K_FALSE {
            let n = ref tr.node(ast.N_BOOL, ps);
            tr.a[n] = if k == lexer.K_TRUE { 1 } else { 0 };
            ref self.adv();
            return n;
        }
        if k == lexer.K_SELF {
            ref self.adv();
            return ref tr.node(ast.N_SELF, ps);
        }
        if k == lexer.T_IDENT {
            if self.text() == "List" && self.kindAt(1) == lexer.P_LT {
                let n = ref tr.node(ast.N_NEWLIST, ps);
                let ty = ref self.parseType(ref tr);
                tr.a[n] = tr.a[ty];
                if self.kind() == lexer.P_DOT {
                    // List<T>.withCapacity(n)
                    ref self.adv();
                    if ref self.ident(tr) != "withCapacity" { return self.fail(tr, "the only List function supported is withCapacity"); }
                    ref self.expect(tr, lexer.P_LPAREN, "'('");
                    tr.b[n] = ref self.expr(ref tr);
                    ref self.expect(tr, lexer.P_RPAREN, "')'");
                    return n;
                }
                ref self.expect(tr, lexer.P_LPAREN, "'('");
                ref self.expect(tr, lexer.P_RPAREN, "')'");
                return n;
            }
            let n = ref tr.node(ast.N_NAME, ps);
            tr.s[n] = self.text();
            ref self.adv();
            return n;
        }
        if k == lexer.P_LPAREN {
            ref self.adv();
            let saved = self.noStruct;
            self.noStruct = 0;
            let e = ref self.expr(ref tr);
            if self.kind() == lexer.P_COMMA { return self.fail(tr, "tuples are not supported"); }
            ref self.expect(tr, lexer.P_RPAREN, "')'");
            self.noStruct = saved;
            return e;
        }
        if k == lexer.P_LBRACK {
            ref self.adv();
            let saved = self.noStruct;
            self.noStruct = 0;
            var items = List<int>();
            while self.kind() != lexer.P_RBRACK {
                ref items.push(ref self.expr(ref tr));
                if !ref self.accept(lexer.P_COMMA) { break; }
            }
            ref self.expect(tr, lexer.P_RBRACK, "']'");
            self.noStruct = saved;
            let n = ref tr.node(ast.N_LISTLIT, ps);
            ref tr.setList(n, items);
            return n;
        }
        if k == lexer.K_IF { return ref self.parseIf(ref tr); }
        if k == lexer.K_MATCH { return ref self.parseMatch(ref tr); }
        self.fail(tr, "expected an expression")
    }

    // parseString decodes the current string token into N_STR, or N_INTERP
    // when it interpolates expressions.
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
                if d == 110 { ref sb.writeByte(10); }
                else if d == 116 { ref sb.writeByte(9); }
                else if d == 114 { ref sb.writeByte(13); }
                else if d == 48 { ref sb.writeByte(0); }
                else if d == 92 || d == 34 || d == 39 || d == 123 || d == 125 { ref sb.writeByte(u8(d)); }
                else if d == 120 {
                    let h1 = lexer.hexVal(int(self.src.byteAt(i + 2)));
                    let h2 = lexer.hexVal(int(self.src.byteAt(i + 3)));
                    if h1 < 0 || h2 < 0 { return self.fail(tr, "bad \\x escape"); }
                    ref sb.writeByte(u8(h1 * 16 + h2));
                    i += 2;
                } else {
                    return self.fail(tr, "unsupported escape in string");
                }
                i += 2;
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
                var k = j;
                var depth = 0;
                var inStr = false;
                while true {
                    let ch = int(self.src.byteAt(k));
                    if inStr {
                        if ch == 92 { k += 1; } else if ch == 34 { inStr = false; }
                    } else if ch == 34 {
                        inStr = true;
                    } else if ch == 123 {
                        depth += 1;
                    } else if ch == 125 {
                        if depth == 0 { break; }
                        depth -= 1;
                    }
                    k += 1;
                }
                let inner = self.src.sub(j, k);
                let toks = lexer.lex(tr.fileNames[self.file], inner, false);
                var sub = Parser { t: toks, p: 0, src: inner, file: self.file, base: self.base + j, noStruct: 0 };
                let e = ref sub.expr(ref tr);
                if sub.kind() != lexer.T_EOF { return sub.fail(tr, "format specs and extra tokens in interpolations are not supported"); }
                ref parts.push(e);
                i = k + 1;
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
}

// parseFile parses one source file into an N_MODULE node.
fn parseFile(ref ast.Ast tr, str modName, str fileName, str src, bool allowTicks) : int {
    let file = tr.fileNames.len();
    ref tr.fileNames.push(fileName);
    ref tr.fileSrcs.push(src);
    let toks = lexer.lex(fileName, src, allowTicks);
    var p = Parser { t: toks, p: 0, src: src, file: file, base: 0, noStruct: 0 };
    ref p.parseModule(ref tr, modName)
}
