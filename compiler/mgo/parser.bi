// mgo.parser: Go tokens -> mgo.goast nodes (Go 1.22 syntax, generics included).

import mgo.lexer;
import mgo.goast;

struct Parser {
    List<lexer.Token> toks;
    List<lexer.Comment> comments;
    int pos = 0;
    int noLit = 0;
    int commentAt = 0;
    goast.Tree tree = goast.Tree {};
    List<str> errors = List<str>();

    fn tok(view self) : lexer.Token { self.toks[self.pos] }

    fn peekAt(view self, int k) : lexer.Token {
        let i = self.pos + k;
        if i < self.toks.len() { return self.toks[i]; }
        self.toks[self.toks.len() - 1]
    }

    fn isOp(view self, view str op) : bool {
        let t = self.toks[self.pos];
        t.kind == lexer.TK_OP && t.text == op
    }

    fn isKw(view self, view str kw) : bool {
        let t = self.toks[self.pos];
        t.kind == lexer.TK_KEYWORD && t.text == kw
    }

    fn isSemi(view self) : bool { self.toks[self.pos].kind == lexer.TK_SEMI }

    fn atEnd(view self) : bool { self.toks[self.pos].kind == lexer.TK_EOF }

    fn next(ref self) : lexer.Token {
        let t = self.toks[self.pos];
        if self.pos < self.toks.len() - 1 { self.pos += 1; }
        t
    }

    fn line(view self) : int { self.toks[self.pos].line }

    fn fail(ref self, view str msg) {
        let t = self.toks[self.pos];
        if self.errors.len() < 50 { ref self.errors.push("line {t.line}:{t.col}: {msg} (at '{t.text}')"); }
    }

    fn expectOp(ref self, view str op) {
        if self.isOp(op) {
            ref self.next();
        } else {
            ref self.fail("expected '{op}'");
            if !self.atEnd() { ref self.next(); }
        }
    }

    fn skipSemis(ref self) {
        while self.isSemi() { ref self.next(); }
    }

    fn optSemi(ref self) {
        if self.isSemi() { ref self.next(); }
    }

    fn ident(ref self) : str {
        let t = self.tok();
        if t.kind == lexer.TK_IDENT {
            ref self.next();
            return t.text;
        }
        ref self.fail("expected identifier");
        if !self.atEnd() { ref self.next(); }
        "_"
    }

    fn add(ref self, int kind, str text, int line) : int { ref self.tree.add(kind, text, line) }

    fn push(ref self, int n, int kid) { ref self.tree.nodes[n].kids.push(kid); }

    // docBefore takes the comment block that ends on the line before `line`.
    fn docBefore(ref self, int line) : str {
        var end = -1;
        var k = self.commentAt;
        while k < self.comments.len() && self.comments[k].endLine < line {
            k += 1;
        }
        // comments[commentAt..k) are all before line
        if k == self.commentAt { return ""; }
        var j = k - 1;
        if self.comments[j].endLine != line - 1 {
            self.commentAt = k;
            return "";
        }
        end = j;
        while j > self.commentAt && self.comments[j - 1].endLine == self.comments[j].line - 1 { j -= 1; }
        var b = StrBuf.new();
        for q in j..=end {
            if q > j { ref b.write("\n"); }
            ref b.write(self.comments[q].text);
        }
        self.commentAt = k;
        b.str()
    }

    // ---- types ----

    fn startsType(view self) : bool {
        let t = self.tok();
        if t.kind == lexer.TK_IDENT { return true; }
        if t.kind == lexer.TK_KEYWORD { return t.text == "map" || t.text == "chan" || t.text == "func" || t.text == "struct" || t.text == "interface"; }
        if t.kind == lexer.TK_OP { return t.text == "[" || t.text == "*" || t.text == "(" || t.text == "<-"; }
        false
    }

    fn parseType(ref self) : int {
        let t = self.tok();
        let ln = t.line;
        if t.kind == lexer.TK_IDENT {
            ref self.next();
            var name = t.text;
            if self.isOp(".") {
                ref self.next();
                let sub = ref self.ident();
                name = "{name}.{sub}";
            }
            let n = ref self.add(goast.T_NAME, name, ln);
            if self.isOp("[") && self.noLit >= 0 {
                // generic instantiation T[A, B]
                ref self.next();
                while !self.isOp("]") && !self.atEnd() {
                    let a = ref self.parseType();
                    ref self.push(n, a);
                    if self.isOp(",") { ref self.next(); }
                }
                ref self.expectOp("]");
            }
            return n;
        }
        if t.kind == lexer.TK_OP {
            if t.text == "*" {
                ref self.next();
                let e = ref self.parseType();
                let n = ref self.add(goast.T_PTR, "", ln);
                ref self.push(n, e);
                return n;
            }
            if t.text == "(" {
                ref self.next();
                let e = ref self.parseType();
                ref self.expectOp(")");
                return e;
            }
            if t.text == "[" {
                ref self.next();
                if self.isOp("]") {
                    ref self.next();
                    let e = ref self.parseType();
                    let n = ref self.add(goast.T_SLICE, "", ln);
                    ref self.push(n, e);
                    return n;
                }
                var lenE = -1;
                if self.isOp("...") {
                    ref self.next();
                    lenE = ref self.add(goast.E_IDENT, "...", ln);
                } else {
                    lenE = ref self.parseExpr();
                }
                ref self.expectOp("]");
                let e = ref self.parseType();
                let n = ref self.add(goast.T_ARRAY, "", ln);
                ref self.push(n, lenE);
                ref self.push(n, e);
                return n;
            }
            if t.text == "<-" {
                ref self.next();
                if self.isKw("chan") { ref self.next(); }
                let e = ref self.parseType();
                let n = ref self.add(goast.T_CHAN, "recv", ln);
                ref self.push(n, e);
                return n;
            }
            if t.text == "..." {
                ref self.next();
                let e = ref self.parseType();
                let n = ref self.add(goast.T_ELLIPSIS, "", ln);
                ref self.push(n, e);
                return n;
            }
            if t.text == "~" {
                ref self.next();
                return ref self.parseType();
            }
        }
        if t.kind == lexer.TK_KEYWORD {
            if t.text == "map" {
                ref self.next();
                ref self.expectOp("[");
                let k = ref self.parseType();
                ref self.expectOp("]");
                let v = ref self.parseType();
                let n = ref self.add(goast.T_MAP, "", ln);
                ref self.push(n, k);
                ref self.push(n, v);
                return n;
            }
            if t.text == "chan" {
                ref self.next();
                var dir = "";
                if self.isOp("<-") {
                    ref self.next();
                    dir = "send";
                }
                let e = ref self.parseType();
                let n = ref self.add(goast.T_CHAN, dir, ln);
                ref self.push(n, e);
                return n;
            }
            if t.text == "func" {
                ref self.next();
                return ref self.parseSignature(ln);
            }
            if t.text == "struct" { return ref self.parseStructType(); }
            if t.text == "interface" { return ref self.parseInterfaceType(); }
        }
        ref self.fail("expected type");
        if !self.atEnd() { ref self.next(); }
        ref self.add(goast.T_NAME, "any", ln)
    }

    fn parseStructType(ref self) : int {
        let ln = self.line();
        ref self.next();
        let n = ref self.add(goast.T_STRUCT, "", ln);
        ref self.expectOp("\{");
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            let fl = self.line();
            let doc = ref self.docBefore(fl);
            // embedded: T, *T, pkg.T ; named: a, b T
            var names = List<str>();
            var embedded = false;
            if self.isOp("*") {
                embedded = true;
            } else {
                let t = self.tok();
                let nx = self.peekAt(1);
                if t.kind == lexer.TK_IDENT && (nx.kind == lexer.TK_SEMI || (nx.kind == lexer.TK_OP && (nx.text == "." || nx.text == "\}")) || nx.kind == lexer.TK_STRING) {
                    embedded = true;
                }
            }
            if embedded {
                let ty = ref self.parseType();
                let f = ref self.add(goast.P_FIELD, "", fl);
                self.tree.nodes[f].doc = doc;
                ref self.push(f, ty);
                ref self.push(n, f);
            } else {
                ref names.push(ref self.ident());
                while self.isOp(",") {
                    ref self.next();
                    ref names.push(ref self.ident());
                }
                let ty = ref self.parseType();
                for nm in names {
                    let f = ref self.add(goast.P_FIELD, nm, fl);
                    self.tree.nodes[f].doc = doc;
                    ref self.push(f, ty);
                    ref self.push(n, f);
                }
            }
            if self.tok().kind == lexer.TK_STRING { ref self.next(); }
            ref self.skipSemis();
        }
        ref self.expectOp("\}");
        n
    }

    fn parseInterfaceType(ref self) : int {
        let ln = self.line();
        ref self.next();
        let n = ref self.add(goast.T_INTERFACE, "", ln);
        ref self.expectOp("\{");
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            let t = self.tok();
            let nx = self.peekAt(1);
            if t.kind == lexer.TK_IDENT && nx.kind == lexer.TK_OP && nx.text == "(" {
                let ml = self.line();
                let doc = ref self.docBefore(ml);
                ref self.next();
                let sig = ref self.parseSignature(ml);
                let m = ref self.add(goast.P_METHOD, t.text, ml);
                self.tree.nodes[m].doc = doc;
                ref self.push(m, sig);
                ref self.push(n, m);
            } else {
                // embedded interface or type-set union
                let u = ref self.add(goast.T_UNION, "", self.line());
                ref self.push(u, ref self.parseType());
                while self.isOp("|") {
                    ref self.next();
                    ref self.push(u, ref self.parseType());
                }
                if self.tree.nodes[u].kids.len() == 1 {
                    ref self.push(n, self.tree.nodes[u].kids[0]);
                } else {
                    ref self.push(n, u);
                }
            }
            ref self.skipSemis();
        }
        ref self.expectOp("\}");
        n
    }

    // parseSignature parses `(params) results` after `func` (and a name).
    fn parseSignature(ref self, int ln) : int {
        let params = ref self.parseParams();
        var results = ref self.add(goast.P_PARAMS, "", ln);
        if self.isOp("(") {
            results = ref self.parseParams();
        } else if self.startsType() && !self.isOp("(") {
            let ty = ref self.parseType();
            let p = ref self.add(goast.P_PARAM, "", ln);
            ref self.push(p, ty);
            ref self.push(results, p);
        }
        let f = ref self.add(goast.T_FUNC, "", ln);
        ref self.push(f, params);
        ref self.push(f, results);
        f
    }

    fn parseParams(ref self) : int {
        let ln = self.line();
        let n = ref self.add(goast.P_PARAMS, "", ln);
        ref self.expectOp("(");
        var names = List<str>();
        var types = List<int>();
        var anyNamed = false;
        ref self.skipSemis();
        while !self.isOp(")") && !self.atEnd() {
            let t = self.tok();
            let nx = self.peekAt(1);
            let nameFirst = t.kind == lexer.TK_IDENT && !(nx.kind == lexer.TK_OP && (nx.text == "," || nx.text == ")" || nx.text == ".")) && nx.kind != lexer.TK_SEMI;
            if nameFirst {
                ref self.next();
                ref names.push(t.text);
                ref types.push(ref self.parseType());
                anyNamed = true;
            } else {
                ref names.push("");
                ref types.push(ref self.parseType());
            }
            if self.isOp(",") { ref self.next(); }
            ref self.skipSemis();
        }
        ref self.expectOp(")");
        if anyNamed {
            // `a, b int`: a bare type name before a named entry is a name
            var k = types.len() - 1;
            var cur = -1;
            while k >= 0 {
                if names[k] != "" {
                    cur = types[k];
                } else if self.tree.kindOf(types[k]) == goast.T_NAME && cur >= 0 {
                    names[k] = self.tree.textOf(types[k]);
                    types[k] = cur;
                }
                k -= 1;
            }
        }
        for k in 0..types.len() {
            let p = ref self.add(goast.P_PARAM, names[k], ln);
            ref self.push(p, types[k]);
            ref self.push(n, p);
        }
        n
    }

    fn parseTypeParams(ref self) : int {
        let ln = self.line();
        let n = ref self.add(goast.P_TYPEPARAMS, "", ln);
        ref self.expectOp("[");
        while !self.isOp("]") && !self.atEnd() {
            var names = List<str>();
            ref names.push(ref self.ident());
            while self.isOp(",") {
                ref self.next();
                ref names.push(ref self.ident());
            }
            var c = ref self.add(goast.T_UNION, "", self.line());
            ref self.push(c, ref self.parseType());
            while self.isOp("|") {
                ref self.next();
                ref self.push(c, ref self.parseType());
            }
            if self.tree.nodes[c].kids.len() == 1 { c = self.tree.nodes[c].kids[0]; }
            for nm in names {
                let p = ref self.add(goast.P_PARAM, nm, ln);
                ref self.push(p, c);
                ref self.push(n, p);
            }
            if self.isOp(",") { ref self.next(); }
        }
        ref self.expectOp("]");
        n
    }

    // ---- expressions ----

    fn parseExpr(ref self) : int { ref self.parseBinary(1) }

    fn precOf(view self) : int {
        let t = self.tok();
        if t.kind != lexer.TK_OP { return 0; }
        match t.text {
            "||" => 1,
            "&&" => 2,
            "==" | "!=" | "<" | "<=" | ">" | ">=" => 3,
            "+" | "-" | "|" | "^" => 4,
            "*" | "/" | "%" | "<<" | ">>" | "&" | "&^" => 5,
            _ => 0,
        }
    }

    fn parseBinary(ref self, int minPrec) : int {
        var x = ref self.parseUnary();
        loop {
            let p = self.precOf();
            if p < minPrec || p == 0 { break; }
            let op = ref self.next();
            let y = ref self.parseBinary(p + 1);
            let n = ref self.add(goast.E_BINARY, op.text, op.line);
            ref self.push(n, x);
            ref self.push(n, y);
            x = n;
        }
        x
    }

    fn parseUnary(ref self) : int {
        let t = self.tok();
        if t.kind == lexer.TK_OP {
            if t.text == "+" || t.text == "-" || t.text == "!" || t.text == "^" || t.text == "&" || t.text == "<-" {
                ref self.next();
                if t.text == "<-" && self.isKw("chan") {
                    // <-chan T as a type in expression position
                    ref self.next();
                    let e = ref self.parseType();
                    let n = ref self.add(goast.T_CHAN, "recv", t.line);
                    ref self.push(n, e);
                    return ref self.parsePrimarySuffix(n);
                }
                let x = ref self.parseUnary();
                let n = ref self.add(goast.E_UNARY, t.text, t.line);
                ref self.push(n, x);
                return n;
            }
            if t.text == "*" {
                ref self.next();
                let x = ref self.parseUnary();
                let n = ref self.add(goast.E_STAR, "", t.line);
                ref self.push(n, x);
                return n;
            }
        }
        ref self.parsePrimary()
    }

    fn parseOperand(ref self) : int {
        let t = self.tok();
        let ln = t.line;
        if t.kind == lexer.TK_INT {
            ref self.next();
            return ref self.add(goast.E_INT, t.text, ln);
        }
        if t.kind == lexer.TK_FLOAT {
            ref self.next();
            return ref self.add(goast.E_FLOAT, t.text, ln);
        }
        if t.kind == lexer.TK_IMAG {
            ref self.next();
            return ref self.add(goast.E_IMAG, t.text, ln);
        }
        if t.kind == lexer.TK_STRING {
            ref self.next();
            return ref self.add(goast.E_STR, t.text, ln);
        }
        if t.kind == lexer.TK_CHAR {
            ref self.next();
            return ref self.add(goast.E_CHAR, t.text, ln);
        }
        if t.kind == lexer.TK_IDENT {
            ref self.next();
            return ref self.add(goast.E_IDENT, t.text, ln);
        }
        if t.kind == lexer.TK_OP && t.text == "(" {
            ref self.next();
            let saved = self.noLit;
            self.noLit = 0;
            let x = ref self.parseExprOrType();
            self.noLit = saved;
            ref self.expectOp(")");
            let n = ref self.add(goast.E_PAREN, "", ln);
            ref self.push(n, x);
            return n;
        }
        if t.kind == lexer.TK_KEYWORD && t.text == "func" {
            ref self.next();
            let sig = ref self.parseSignature(ln);
            if self.isOp("\{") {
                let saved = self.noLit;
                self.noLit = 0;
                let body = ref self.parseBlock();
                self.noLit = saved;
                let n = ref self.add(goast.E_FUNCLIT, "", ln);
                ref self.push(n, sig);
                ref self.push(n, body);
                return n;
            }
            return sig;
        }
        if self.startsType() { return ref self.parseType(); }
        ref self.fail("expected expression");
        if !self.atEnd() { ref self.next(); }
        ref self.add(goast.E_IDENT, "_", ln)
    }

    fn parseExprOrType(ref self) : int {
        if self.isOp("[") || self.isKw("map") || self.isKw("chan") || self.isKw("struct") || self.isKw("interface") {
            let ty = ref self.parseType();
            return ref self.parsePrimarySuffix(ty);
        }
        ref self.parseExpr()
    }

    fn isTypeLike(view self, int n) : bool {
        let k = self.tree.kindOf(n);
        if k == goast.E_IDENT || k == goast.T_NAME || k == goast.T_SLICE || k == goast.T_ARRAY || k == goast.T_MAP || k == goast.T_STRUCT { return true; }
        if k == goast.E_SEL { return self.tree.kindOf(self.tree.kid(n, 0)) == goast.E_IDENT; }
        if k == goast.E_INDEX { return self.isTypeLike(self.tree.kid(n, 0)); }
        false
    }

    fn parsePrimary(ref self) : int {
        let x = ref self.parseOperand();
        ref self.parsePrimarySuffix(x)
    }

    fn parsePrimarySuffix(ref self, int x0) : int {
        var x = x0;
        loop {
            let t = self.tok();
            if t.kind != lexer.TK_OP { break; }
            if t.text == "." {
                ref self.next();
                if self.isOp("(") {
                    ref self.next();
                    var ty = -1;
                    if self.isKw("type") {
                        ref self.next();
                    } else {
                        ty = ref self.parseType();
                    }
                    ref self.expectOp(")");
                    let n = ref self.add(goast.E_TYPEASSERT, "", t.line);
                    ref self.push(n, x);
                    ref self.push(n, ty);
                    x = n;
                    continue;
                }
                let name = ref self.ident();
                let n = ref self.add(goast.E_SEL, name, t.line);
                ref self.push(n, x);
                x = n;
                continue;
            }
            if t.text == "[" {
                ref self.next();
                let saved = self.noLit;
                self.noLit = 0;
                var lo = -1;
                if !self.isOp(":") { lo = ref self.parseExprOrType(); }
                if self.isOp(":") {
                    ref self.next();
                    var hi = -1;
                    var mx = -1;
                    if !self.isOp("]") && !self.isOp(":") { hi = ref self.parseExpr(); }
                    if self.isOp(":") {
                        ref self.next();
                        mx = ref self.parseExpr();
                    }
                    ref self.expectOp("]");
                    self.noLit = saved;
                    let n = ref self.add(goast.E_SLICE, "", t.line);
                    ref self.push(n, x);
                    ref self.push(n, lo);
                    ref self.push(n, hi);
                    ref self.push(n, mx);
                    x = n;
                    continue;
                }
                let n = ref self.add(goast.E_INDEX, "", t.line);
                ref self.push(n, x);
                ref self.push(n, lo);
                while self.isOp(",") {
                    ref self.next();
                    if self.isOp("]") { break; }
                    ref self.push(n, ref self.parseExprOrType());
                }
                ref self.expectOp("]");
                self.noLit = saved;
                x = n;
                continue;
            }
            if t.text == "(" {
                ref self.next();
                let saved = self.noLit;
                self.noLit = 0;
                let n = ref self.add(goast.E_CALL, "", t.line);
                ref self.push(n, x);
                ref self.skipSemis();
                while !self.isOp(")") && !self.atEnd() {
                    ref self.push(n, ref self.parseExprOrType());
                    if self.isOp("...") {
                        ref self.next();
                        self.tree.nodes[n].text = "...";
                    }
                    if self.isOp(",") { ref self.next(); }
                    ref self.skipSemis();
                }
                ref self.expectOp(")");
                self.noLit = saved;
                x = n;
                continue;
            }
            if t.text == "\{" && self.isTypeLike(x) && (self.noLit == 0 || !self.isBareName(x)) {
                x = ref self.parseCompositeBody(x);
                continue;
            }
            break;
        }
        x
    }

    fn isBareName(view self, int n) : bool {
        let k = self.tree.kindOf(n);
        k == goast.E_IDENT || k == goast.E_SEL || k == goast.T_NAME || k == goast.E_INDEX
    }

    fn parseCompositeBody(ref self, int ty) : int {
        let ln = self.line();
        let n = ref self.add(goast.E_COMPOSITE, "", ln);
        ref self.push(n, ty);
        ref self.expectOp("\{");
        let saved = self.noLit;
        self.noLit = 0;
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            var e = ref self.parseElement();
            if self.isOp(":") {
                ref self.next();
                let v = ref self.parseElement();
                let kv = ref self.add(goast.E_KV, "", ln);
                ref self.push(kv, e);
                ref self.push(kv, v);
                e = kv;
            }
            ref self.push(n, e);
            if self.isOp(",") { ref self.next(); }
            ref self.skipSemis();
        }
        ref self.expectOp("\}");
        self.noLit = saved;
        n
    }

    fn parseElement(ref self) : int {
        if self.isOp("\{") { return ref self.parseCompositeBody(-1); }
        ref self.parseExprOrType()
    }

    // ---- statements ----

    fn parseBlock(ref self) : int {
        let ln = self.line();
        let n = ref self.add(goast.S_BLOCK, "", ln);
        ref self.expectOp("\{");
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            let s = ref self.parseStmt();
            if s >= 0 { ref self.push(n, s); }
            ref self.skipSemis();
        }
        ref self.expectOp("\}");
        n
    }

    fn parseExprList(ref self) : int {
        let n = ref self.add(goast.P_LIST, "", self.line());
        ref self.push(n, ref self.parseExprOrType());
        while self.isOp(",") {
            ref self.next();
            ref self.push(n, ref self.parseExprOrType());
        }
        n
    }

    // parseSimple parses a simple statement; with rangeOk, `k, v := range x`.
    fn parseSimple(ref self, bool rangeOk) : int {
        let ln = self.line();
        if rangeOk && self.isKw("range") {
            ref self.next();
            let x = ref self.parseExpr();
            let n = ref self.add(goast.S_RANGE, "", ln);
            ref self.push(n, -1);
            ref self.push(n, -1);
            ref self.push(n, x);
            return n;
        }
        let lhs = ref self.parseExprList();
        let t = self.tok();
        if t.kind == lexer.TK_OP {
            if t.text == ":=" || t.text == "=" || (t.text.len() >= 2 && t.text.endsWith("=") && t.text != "==" && t.text != "!=" && t.text != "<=" && t.text != ">=") {
                ref self.next();
                if rangeOk && self.isKw("range") {
                    ref self.next();
                    let x = ref self.parseExpr();
                    let n = ref self.add(goast.S_RANGE, t.text, ln);
                    ref self.push(n, self.tree.kid(lhs, 0));
                    ref self.push(n, self.tree.kid(lhs, 1));
                    ref self.push(n, x);
                    return n;
                }
                let rhs = ref self.parseExprList();
                let n = ref self.add(goast.S_ASSIGN, t.text, ln);
                ref self.push(n, lhs);
                ref self.push(n, rhs);
                return n;
            }
            if t.text == "++" || t.text == "--" {
                ref self.next();
                let n = ref self.add(goast.S_INCDEC, t.text, ln);
                ref self.push(n, self.tree.kid(lhs, 0));
                return n;
            }
            if t.text == "<-" {
                ref self.next();
                let v = ref self.parseExpr();
                let n = ref self.add(goast.S_SEND, "", ln);
                ref self.push(n, self.tree.kid(lhs, 0));
                ref self.push(n, v);
                return n;
            }
            if t.text == ":" && self.tree.kindOf(self.tree.kid(lhs, 0)) == goast.E_IDENT && !rangeOk {
                ref self.next();
                ref self.skipSemis();
                let n = ref self.add(goast.S_LABELED, self.tree.textOf(self.tree.kid(lhs, 0)), ln);
                if self.isOp("\}") {
                    ref self.push(n, ref self.add(goast.S_EMPTY, "", ln));
                } else {
                    ref self.push(n, ref self.parseStmt());
                }
                return n;
            }
        }
        let n = ref self.add(goast.S_EXPR, "", ln);
        ref self.push(n, self.tree.kid(lhs, 0));
        n
    }

    fn parseStmt(ref self) : int {
        let t = self.tok();
        let ln = t.line;
        let doc = ref self.docBefore(ln);
        let s = ref self.parseStmtInner();
        if s >= 0 && doc != "" { self.tree.nodes[s].doc = doc; }
        s
    }

    fn parseStmtInner(ref self) : int {
        let t = self.tok();
        let ln = t.line;
        if t.kind == lexer.TK_KEYWORD {
            match t.text {
                "var" => { return ref self.parseDeclGroup(goast.S_VAR); },
                "const" => { return ref self.parseDeclGroup(goast.S_CONST); },
                "type" => { return ref self.parseDeclGroup(goast.S_TYPE); },
                "return" => {
                    ref self.next();
                    let n = ref self.add(goast.S_RETURN, "", ln);
                    if !self.isSemi() && !self.isOp("\}") {
                        let l = ref self.parseExprList();
                        self.tree.nodes[n].kids = self.tree.nodes[l].kids;
                    }
                    return n;
                },
                "if" => { return ref self.parseIf(); },
                "for" => { return ref self.parseFor(); },
                "switch" => { return ref self.parseSwitch(); },
                "select" => { return ref self.parseSelect(); },
                "go" | "defer" => {
                    ref self.next();
                    let x = ref self.parseExpr();
                    let n = ref self.add(t.text == "go" ? goast.S_GO : goast.S_DEFER, "", ln);
                    ref self.push(n, x);
                    return n;
                },
                "break" | "continue" | "goto" => {
                    ref self.next();
                    var label = "";
                    if self.tok().kind == lexer.TK_IDENT { label = ref self.ident(); }
                    let k = t.text == "break" ? goast.S_BREAK : (t.text == "continue" ? goast.S_CONTINUE : goast.S_GOTO);
                    return ref self.add(k, label, ln);
                },
                "fallthrough" => {
                    ref self.next();
                    return ref self.add(goast.S_FALLTHROUGH, "", ln);
                },
                "func" => {},
                "struct" | "map" | "chan" | "interface" => {},
                _ => {
                    ref self.fail("unexpected keyword");
                    ref self.next();
                    return -1;
                },
            }
        }
        if t.kind == lexer.TK_OP && t.text == "\{" { return ref self.parseBlock(); }
        if t.kind == lexer.TK_SEMI { return ref self.add(goast.S_EMPTY, "", ln); }
        ref self.parseSimple(false)
    }

    fn parseIf(ref self) : int {
        let ln = self.line();
        ref self.next();
        let saved = self.noLit;
        self.noLit = 1;
        var init = -1;
        var cond = -1;
        let s = ref self.parseSimple(false);
        if self.isSemi() {
            ref self.next();
            init = s;
            let c = ref self.parseSimple(false);
            cond = self.tree.kid(c, 0);
        } else {
            cond = self.tree.kid(s, 0);
        }
        self.noLit = saved;
        let body = ref self.parseBlock();
        var els = -1;
        if self.isKw("else") {
            ref self.next();
            if self.isKw("if") {
                els = ref self.parseIf();
            } else {
                els = ref self.parseBlock();
            }
        }
        let n = ref self.add(goast.S_IF, "", ln);
        ref self.push(n, init);
        ref self.push(n, cond);
        ref self.push(n, body);
        ref self.push(n, els);
        n
    }

    fn parseFor(ref self) : int {
        let ln = self.line();
        ref self.next();
        let saved = self.noLit;
        self.noLit = 1;
        var init = -1;
        var cond = -1;
        var post = -1;
        if self.isOp("\{") {
            self.noLit = saved;
            let body = ref self.parseBlock();
            let n = ref self.add(goast.S_FOR, "", ln);
            ref self.push(n, -1);
            ref self.push(n, -1);
            ref self.push(n, -1);
            ref self.push(n, body);
            return n;
        }
        var first = -1;
        if !self.isSemi() { first = ref self.parseSimple(true); }
        if first >= 0 && self.tree.kindOf(first) == goast.S_RANGE {
            self.noLit = saved;
            let body = ref self.parseBlock();
            ref self.push(first, body);
            return first;
        }
        if self.isSemi() {
            ref self.next();
            init = first;
            if !self.isSemi() {
                let c = ref self.parseSimple(false);
                cond = self.tree.kid(c, 0);
            }
            if self.isSemi() { ref self.next(); }
            if !self.isOp("\{") { post = ref self.parseSimple(false); }
        } else if first >= 0 {
            cond = self.tree.kid(first, 0);
        }
        self.noLit = saved;
        let body = ref self.parseBlock();
        let n = ref self.add(goast.S_FOR, "", ln);
        ref self.push(n, init);
        ref self.push(n, cond);
        ref self.push(n, post);
        ref self.push(n, body);
        n
    }

    fn parseCaseBody(ref self, int c) {
        while !self.isKw("case") && !self.isKw("default") && !self.isOp("\}") && !self.atEnd() {
            let s = ref self.parseStmt();
            if s >= 0 { ref self.push(c, s); }
            ref self.skipSemis();
        }
    }

    fn parseSwitch(ref self) : int {
        let ln = self.line();
        ref self.next();
        let saved = self.noLit;
        self.noLit = 1;
        var init = -1;
        var tag = -1;
        if !self.isOp("\{") {
            var s = -1;
            if !self.isSemi() { s = ref self.parseSimple(false); }
            if self.isSemi() {
                ref self.next();
                init = s;
                if !self.isOp("\{") { tag = ref self.parseSimple(false); }
            } else {
                tag = s;
            }
        }
        self.noLit = saved;
        // type switch?
        var isType = false;
        var bind = "";
        var subject = -1;
        if tag >= 0 {
            if self.tree.kindOf(tag) == goast.S_ASSIGN {
                let rhs0 = self.tree.kid(self.tree.kid(tag, 1), 0);
                if self.tree.kindOf(rhs0) == goast.E_TYPEASSERT && self.tree.kid(rhs0, 1) < 0 {
                    isType = true;
                    bind = self.tree.textOf(self.tree.kid(self.tree.kid(tag, 0), 0));
                    subject = self.tree.kid(rhs0, 0);
                }
            } else {
                let x = self.tree.kid(tag, 0);
                if self.tree.kindOf(x) == goast.E_TYPEASSERT && self.tree.kid(x, 1) < 0 {
                    isType = true;
                    subject = self.tree.kid(x, 0);
                }
            }
        }
        let n = ref self.add(isType ? goast.S_TYPESWITCH : goast.S_SWITCH, bind, ln);
        ref self.push(n, init);
        ref self.push(n, isType ? subject : (tag >= 0 ? self.tree.kid(tag, 0) : -1));
        ref self.expectOp("\{");
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            let cl = self.line();
            let c = ref self.add(goast.P_CASE, "", cl);
            let lst = ref self.add(goast.P_LIST, "", cl);
            if self.isKw("default") {
                ref self.next();
                self.tree.nodes[c].text = "default";
            } else {
                ref self.next();
                if isType {
                    ref self.push(lst, ref self.parseType());
                    while self.isOp(",") {
                        ref self.next();
                        ref self.push(lst, ref self.parseType());
                    }
                } else {
                    let l = ref self.parseExprList();
                    self.tree.nodes[lst].kids = self.tree.nodes[l].kids;
                }
            }
            ref self.expectOp(":");
            ref self.skipSemis();
            ref self.push(c, lst);
            ref self.parseCaseBody(c);
            ref self.push(n, c);
        }
        ref self.expectOp("\}");
        n
    }

    fn parseSelect(ref self) : int {
        let ln = self.line();
        ref self.next();
        let n = ref self.add(goast.S_SELECT, "", ln);
        ref self.expectOp("\{");
        ref self.skipSemis();
        while !self.isOp("\}") && !self.atEnd() {
            let cl = self.line();
            let c = ref self.add(goast.P_CASE, "", cl);
            if self.isKw("default") {
                ref self.next();
                self.tree.nodes[c].text = "default";
                ref self.push(c, -1);
            } else {
                ref self.next();
                ref self.push(c, ref self.parseSimple(false));
            }
            ref self.expectOp(":");
            ref self.skipSemis();
            ref self.parseCaseBody(c);
            ref self.push(n, c);
        }
        ref self.expectOp("\}");
        n
    }

    // parseDeclGroup parses var/const/type with one spec or a ( ... ) group.
    fn parseDeclGroup(ref self, int kind) : int {
        let ln = self.line();
        ref self.next();
        let n = ref self.add(kind, "", ln);
        if self.isOp("(") {
            ref self.next();
            ref self.skipSemis();
            var iota = 0;
            var prevType = -1;
            var prevVals = List<int>();
            while !self.isOp(")") && !self.atEnd() {
                let sl = self.line();
                let doc = ref self.docBefore(sl);
                let sp = ref self.parseSpec(kind, iota, ref prevType, ref prevVals);
                self.tree.nodes[sp].doc = doc;
                ref self.push(n, sp);
                iota += 1;
                ref self.skipSemis();
            }
            ref self.expectOp(")");
            self.tree.nodes[n].text = "group";
        } else {
            var pt = -1;
            var pv = List<int>();
            ref self.push(n, ref self.parseSpec(kind, 0, ref pt, ref pv));
        }
        n
    }

    fn parseSpec(ref self, int kind, int iota, ref int prevType, ref List<int> prevVals) : int {
        let ln = self.line();
        if kind == goast.S_TYPE {
            let name = ref self.ident();
            var tparams = -1;
            if self.isOp("[") {
                // generic type T[P any] vs array type T [N]int
                let nx = self.peekAt(1);
                let nx2 = self.peekAt(2);
                if nx.kind == lexer.TK_IDENT && !(nx2.kind == lexer.TK_OP && nx2.text == "]") {
                    tparams = ref self.parseTypeParams();
                }
            }
            var alias = "";
            if self.isOp("=") {
                ref self.next();
                alias = "alias";
            }
            let ty = ref self.parseType();
            let sp = ref self.add(goast.P_SPEC, name, ln);
            self.tree.nodes[sp].aux = alias;
            ref self.push(sp, ty);
            ref self.push(sp, tparams);
            return sp;
        }
        var names = List<str>();
        ref names.push(ref self.ident());
        while self.isOp(",") {
            ref self.next();
            ref names.push(ref self.ident());
        }
        var ty = -1;
        if !self.isOp("=") && !self.isSemi() && !self.isOp(")") { ty = ref self.parseType(); }
        var vals = List<int>();
        if self.isOp("=") {
            ref self.next();
            let l = ref self.parseExprList();
            vals = self.tree.nodes[l].kids;
        }
        if kind == goast.S_CONST {
            if vals.len() == 0 && ty < 0 {
                ty = prevType;
                vals = prevVals;
            } else {
                prevType = ty;
                prevVals = vals;
            }
        }
        var joined = StrBuf.new();
        for i, nm in names {
            if i > 0 { ref joined.write(","); }
            ref joined.write(nm);
        }
        let sp = ref self.add(goast.P_SPEC, joined.str(), ln);
        self.tree.nodes[sp].aux = "{iota}";
        ref self.push(sp, ty);
        for v in vals { ref self.push(sp, v); }
        sp
    }

    fn parseFuncDecl(ref self) : int {
        let ln = self.line();
        let doc = ref self.docBefore(ln);
        ref self.next();
        var recv = -1;
        if self.isOp("(") { recv = ref self.parseParams(); }
        let name = ref self.ident();
        var tparams = -1;
        if self.isOp("[") { tparams = ref self.parseTypeParams(); }
        let sig = ref self.parseSignature(ln);
        var body = -1;
        if self.isOp("\{") { body = ref self.parseBlock(); }
        let n = ref self.add(goast.D_FUNC, name, ln);
        self.tree.nodes[n].doc = doc;
        ref self.push(n, recv);
        ref self.push(n, tparams);
        ref self.push(n, sig);
        ref self.push(n, body);
        n
    }
}

// parseFile parses one Go source file into tree; returns its File.
fn parseFile(view str src, view str path, ref goast.Tree tree) : goast.File {
    let lx = lexer.lexGo(src);
    var p = Parser { toks: lx.tokens, comments: lx.comments, tree: tree };
    var f = goast.File { path: path };
    for e in lx.errors { ref f.errors.push(e); }
    ref p.skipSemis();
    if p.isKw("package") {
        ref p.next();
        f.pkg = ref p.ident();
    }
    ref p.skipSemis();
    while p.isKw("import") {
        ref p.next();
        if p.isOp("(") {
            ref p.next();
            ref p.skipSemis();
            while !p.isOp(")") && !p.atEnd() {
                ref f.imports.push(parseImportSpec(ref p));
                ref p.skipSemis();
            }
            ref p.expectOp(")");
        } else {
            ref f.imports.push(parseImportSpec(ref p));
        }
        ref p.skipSemis();
    }
    while !p.atEnd() {
        let t = p.tok();
        if t.kind == lexer.TK_KEYWORD && t.text == "func" {
            ref f.decls.push(ref p.parseFuncDecl());
        } else if t.kind == lexer.TK_KEYWORD && (t.text == "var" || t.text == "const" || t.text == "type") {
            let doc = ref p.docBefore(t.line);
            let k = t.text == "var" ? goast.S_VAR : (t.text == "const" ? goast.S_CONST : goast.S_TYPE);
            let d = ref p.parseDeclGroup(k);
            p.tree.nodes[d].doc = doc;
            ref f.decls.push(d);
        } else {
            ref p.fail("unexpected token at top level");
            ref p.next();
        }
        ref p.skipSemis();
    }
    for e in p.errors { ref f.errors.push("{path}: {e}"); }
    tree = p.tree;
    f
}

fn parseImportSpec(ref Parser p) : int {
    let ln = p.line();
    var alias = "";
    if p.tok().kind == lexer.TK_IDENT || p.isOp(".") {
        alias = p.tok().text;
        ref p.next();
    }
    let t = p.tok();
    var path = "";
    if t.kind == lexer.TK_STRING {
        path = t.text;
        ref p.next();
    } else {
        ref p.fail("expected import path");
        ref p.next();
    }
    let n = ref p.add(goast.D_IMPORT, path, ln);
    p.tree.nodes[n].aux = alias;
    n
}
