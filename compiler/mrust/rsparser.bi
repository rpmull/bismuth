// mrust.rsparser: recursive-descent parser for Rust source (items, types,
// patterns, and expressions with Rust's precedence), into mrust.ast.

import mrust.rslexer as lexer;
import mrust.rsast as ast;

struct ParseResult {
    ast.Ast tree = ast.Ast {};
    List<int> items = List<int>();
    List<str> notes = List<str>();
}

struct Attrs {
    List<str> derives = List<str>();
    bool isTest = false;
    str pathAttr = "";
    str doc = "";
}

struct Parser {
    List<lexer.Token> toks;
    int pos = 0;
    ast.Ast tree = ast.Ast {};
    List<str> notes = List<str>();
    bool noStruct = false;
    str file = "";
}

const FORMAT_MACROS = ["println", "print", "eprintln", "eprint", "format", "write", "writeln", "panic", "assert", "assert_eq", "assert_ne", "debug_assert", "debug_assert_eq", "debug_assert_ne", "unreachable", "todo", "unimplemented", "dbg", "vec", "matches", "format_args"];

fn isFormatMacro(view str name) : bool {
    for m in FORMAT_MACROS {
        if m == name { return true; }
    }
    false
}

impl Parser {
    fn tok(view self) : lexer.Token { self.toks[self.pos] }

    fn peekTok(view self, int k) : lexer.Token {
        let j = self.pos + k;
        if j < self.toks.len() { self.toks[j] } else { self.toks[self.toks.len() - 1] }
    }

    fn text(view self) : str { self.toks[self.pos].text }

    fn peekText(view self, int k) : str { self.peekTok(k).text }

    fn kind(view self) : int { self.toks[self.pos].kind }

    fn atEof(view self) : bool { self.toks[self.pos].kind == lexer.TK_EOF }

    // at reports whether the current token is punctuation or a keyword/ident `s`.
    fn at(view self, view str s) : bool {
        let t = self.toks[self.pos];
        (t.kind == lexer.TK_PUNCT || t.kind == lexer.TK_IDENT) && t.text == s
    }

    fn peekAt(view self, int k, view str s) : bool {
        let t = self.peekTok(k);
        (t.kind == lexer.TK_PUNCT || t.kind == lexer.TK_IDENT) && t.text == s
    }

    fn advance(ref self) {
        if self.pos < self.toks.len() - 1 { self.pos += 1; }
    }

    fn eat(ref self, view str s) : bool {
        if self.at(s) {
            ref self.advance();
            return true;
        }
        false
    }

    fn expect(ref self, view str s) {
        if !ref self.eat(s) {
            let t = self.tok();
            ref self.notes.push("{self.file}:{t.line}: parse: expected `{s}`, found `{t.text}`");
            // recover: skip one token so loops make progress
            if !self.atEof() { ref self.advance(); }
        }
    }

    fn line(view self) : int { self.toks[self.pos].line }

    fn addExpr(ref self, ast.Expr e) : int { ref self.tree.addExpr(e) }

    fn addPat(ref self, ast.Pat p) : int { ref self.tree.addPat(p) }

    fn addType(ref self, ast.RType t) : int { ref self.tree.addType(t) }

    // skipBalanced skips a delimited group starting at an opening ( [ {
    // and returns its tokens' text joined with spaces.
    fn skipBalanced(ref self) : str {
        var depth = 0;
        var b = StrBuf.new();
        loop {
            if self.atEof() { break; }
            let t = self.tok();
            if t.kind == lexer.TK_PUNCT && (t.text == "(" || t.text == "[" || t.text == "\{") { depth += 1; }
            if t.kind == lexer.TK_PUNCT && (t.text == ")" || t.text == "]" || t.text == "\}") { depth -= 1; }
            if b.len() > 0 && t.spaceBefore { ref b.writeChar(' '); }
            if t.kind == lexer.TK_STR {
                ref b.write("\"{t.text}\"");
            } else {
                ref b.write(t.text);
            }
            ref self.advance();
            if depth <= 0 { break; }
        }
        b.str()
    }

    // ------------------------------------------------------------ attributes

    fn parseAttrs(ref self) : Attrs {
        var at = Attrs {};
        loop {
            if self.tok().doc != "" && at.doc == "" { at.doc = self.tok().doc; }
            if !self.at("#") { break; }
            ref self.advance();
            ref self.eat("!");
            if !self.at("[") { break; }
            ref self.advance();
            let name = self.text();
            ref self.advance();
            if name == "derive" && self.at("(") {
                ref self.advance();
                while !self.at(")") && !self.atEof() {
                    if self.kind() == lexer.TK_IDENT {
                        let nm = self.text();
                        // derive paths like serde::Serialize: keep the last segment
                        if !self.peekAt(1, "::") { ref at.derives.push(nm); }
                    }
                    ref self.advance();
                }
                ref self.expect(")");
            } else if name == "test" {
                at.isTest = true;
            } else if name == "cfg" && self.at("(") {
                let inner = ref self.skipBalanced();
                if inner.contains("test") && !inner.contains("not") { at.isTest = true; }
            } else if name == "path" && self.at("=") {
                ref self.advance();
                at.pathAttr = self.text();
                ref self.advance();
            }
            // skip the rest of the attribute
            var depth = 1;
            while depth > 0 && !self.atEof() {
                if self.at("[") { depth += 1; }
                if self.at("]") { depth -= 1; }
                ref self.advance();
            }
        }
        at
    }

    // ------------------------------------------------------------ items

    fn parseItems(ref self, bool untilBrace) : List<int> {
        var items = List<int>();
        loop {
            if self.atEof() { break; }
            if untilBrace && self.at("\}") { break; }
            if self.at(";") {
                ref self.advance();
                continue;
            }
            let before = self.pos;
            let id = ref self.parseItem();
            if id >= 0 { ref items.push(id); }
            if self.pos == before { ref self.advance(); }
        }
        items
    }

    fn parseVis(ref self) : bool {
        if self.at("pub") {
            ref self.advance();
            if self.at("(") { ref self.skipBalanced(); }
            return true;
        }
        false
    }

    fn isItemStart(view self) : bool {
        let s = self.text();
        if self.kind() != lexer.TK_IDENT { return self.at("#"); }
        if s == "fn" || s == "struct" || s == "enum" || s == "impl" || s == "trait" || s == "mod" || s == "use" || s == "static" || s == "macro_rules" || s == "extern" || s == "pub" || s == "union" {
            return true;
        }
        if s == "type" { return self.peekTok(1).kind == lexer.TK_IDENT; }
        if s == "const" { return self.peekTok(1).kind == lexer.TK_IDENT && (self.peekAt(2, ":") || self.peekText(1) == "fn" || self.peekText(1) == "unsafe"); }
        if s == "async" { return self.peekAt(1, "fn"); }
        if s == "unsafe" { return self.peekAt(1, "fn") || self.peekAt(1, "impl") || self.peekAt(1, "trait"); }
        false
    }

    fn parseItem(ref self) : int {
        let at = ref self.parseAttrs();
        let line = self.line();
        let isPub = ref self.parseVis();
        // qualifiers
        var isAsync = false;
        loop {
            if self.at("async") { isAsync = true; ref self.advance(); continue; }
            if self.at("unsafe") || self.at("default") { ref self.advance(); continue; }
            if self.at("const") && (self.peekAt(1, "fn") || self.peekAt(1, "unsafe") || self.peekAt(1, "async")) { ref self.advance(); continue; }
            if self.at("extern") && self.peekTok(1).kind == lexer.TK_STR {
                ref self.advance();
                ref self.advance();
                continue;
            }
            break;
        }
        var it = ast.Item { line: line, isPub: isPub, isTest: at.isTest, derives: at.derives, doc: at.doc, pathAttr: at.pathAttr, isAsync: isAsync };
        let kw = self.text();
        if kw == "fn" {
            ref self.parseFn(ref it);
        } else if kw == "struct" || kw == "union" {
            ref self.parseStruct(ref it);
        } else if kw == "enum" {
            ref self.parseEnum(ref it);
        } else if kw == "impl" {
            ref self.parseImpl(ref it);
        } else if kw == "trait" {
            ref self.parseTrait(ref it);
        } else if kw == "const" || kw == "static" {
            it.kind = kw == "const" ? ast.IK_CONST : ast.IK_STATIC;
            ref self.advance();
            ref self.eat("mut");
            it.name = self.text();
            ref self.advance();
            if ref self.eat(":") { it.ty = ref self.parseType(); }
            if ref self.eat("=") { it.init = ref self.parseExpr(); }
            ref self.expect(";");
        } else if kw == "mod" {
            it.kind = ast.IK_MOD;
            ref self.advance();
            it.name = self.text();
            ref self.advance();
            if ref self.eat("\{") {
                it.items = ref self.parseItems(true);
                ref self.expect("\}");
            } else {
                it.external = true;
                ref self.expect(";");
            }
        } else if kw == "use" {
            it.kind = ast.IK_USE;
            ref self.advance();
            var prefix = List<str>();
            ref self.parseUseTree(prefix, ref it.uses);
            ref self.expect(";");
        } else if kw == "type" {
            it.kind = ast.IK_TYPE;
            ref self.advance();
            it.name = self.text();
            ref self.advance();
            it.generics = ref self.parseGenerics();
            if ref self.eat("=") { it.ty = ref self.parseType(); }
            ref self.expect(";");
        } else if kw == "macro_rules" {
            it.kind = ast.IK_MACRO_RULES;
            ref self.advance();
            ref self.eat("!");
            it.name = self.text();
            ref self.advance();
            it.raw = ref self.skipBalanced();
            ref self.eat(";");
        } else if kw == "extern" && self.peekAt(1, "crate") {
            it.kind = ast.IK_OTHER;
            while !self.at(";") && !self.atEof() { ref self.advance(); }
            ref self.eat(";");
            return -1;
        } else if self.kind() == lexer.TK_IDENT && self.peekAt(1, "!") {
            // item-position macro invocation
            it.kind = ast.IK_OTHER;
            it.name = self.text();
            ref self.advance();
            ref self.advance();
            if self.kind() == lexer.TK_IDENT { ref self.advance(); }
            it.raw = "{it.name}!{ref self.skipBalanced()}";
            ref self.eat(";");
        } else {
            let t = self.tok();
            ref self.notes.push("{self.file}:{t.line}: parse: unexpected `{t.text}` at item level");
            ref self.advance();
            return -1;
        }
        ref self.tree.addItem(it)
    }

    fn parseUseTree(ref self, List<str> prefix, ref List<ast.UseEntry> out) {
        var path = prefix;
        ref self.eat("::");
        loop {
            if self.at("\{") {
                ref self.advance();
                while !self.at("\}") && !self.atEof() {
                    ref self.parseUseTree(path, ref out);
                    if !ref self.eat(",") { break; }
                }
                ref self.expect("\}");
                return;
            }
            if self.at("*") {
                ref self.advance();
                ref out.push(ast.UseEntry { path: path, glob: true });
                return;
            }
            let seg = self.text();
            ref self.advance();
            ref path.push(seg);
            if ref self.eat("::") { continue; }
            var alias = "";
            if ref self.eat("as") {
                alias = self.text();
                ref self.advance();
            }
            ref out.push(ast.UseEntry { path: path, alias: alias });
            return;
        }
    }

    fn parseGenerics(ref self) : List<ast.Generic> {
        var gs = List<ast.Generic>();
        if !self.at("<") { return gs; }
        ref self.advance();
        while !self.at(">") && !self.atEof() {
            var g = ast.Generic {};
            if self.kind() == lexer.TK_LIFETIME {
                g.isLifetime = true;
                g.name = self.text();
                ref self.advance();
                if ref self.eat(":") {
                    while self.kind() == lexer.TK_LIFETIME || self.at("+") { ref self.advance(); }
                }
            } else {
                if ref self.eat("const") { g.isConst = true; }
                g.name = self.text();
                ref self.advance();
                if ref self.eat(":") {
                    if g.isConst {
                        ref self.parseType();
                    } else {
                        g.bounds = ref self.parseBounds();
                    }
                }
                if ref self.eat("=") { ref self.parseType(); }
            }
            ref gs.push(g);
            if !ref self.eat(",") { break; }
        }
        ref self.expect(">");
        gs
    }

    // parseBounds reads `A + B<T> + 'a + ?Sized + Fn(X) -> Y` and returns the
    // trait names (last path segment), Fn bounds as "Fn".
    fn parseBounds(ref self) : List<str> {
        var bs = List<str>();
        loop {
            if self.kind() == lexer.TK_LIFETIME {
                ref self.advance();
            } else if self.at("?") {
                ref self.advance();
                ref self.parseType();
            } else if self.at("(") {
                ref self.skipBalanced();
            } else {
                let t = ref self.parseType();
                if t >= 0 && self.tree.types[t].kind == ast.TY_FN {
                    // the signature rides along: "Fn#<type id>"
                    ref bs.push("Fn#{t}");
                } else if t >= 0 && self.tree.types[t].segs.len() > 0 {
                    let segs = self.tree.types[t].segs;
                    ref bs.push(segs[segs.len() - 1]);
                }
            }
            if !ref self.eat("+") { break; }
        }
        bs
    }

    fn parseWhere(ref self, ref List<ast.Generic> gs) {
        if !ref self.eat("where") { return; }
        loop {
            if self.at("\{") || self.at(";") || self.atEof() { break; }
            if self.kind() == lexer.TK_LIFETIME {
                ref self.advance();
                ref self.eat(":");
                while self.kind() == lexer.TK_LIFETIME || self.at("+") { ref self.advance(); }
            } else {
                let t = ref self.parseType();
                ref self.expect(":");
                let bs = ref self.parseBounds();
                if t >= 0 && self.tree.types[t].segs.len() == 1 {
                    let nm = self.tree.types[t].segs[0];
                    for i in 0..gs.len() {
                        if gs[i].name == nm {
                            for b in bs { ref gs[i].bounds.push(b); }
                        }
                    }
                }
            }
            if !ref self.eat(",") { break; }
        }
    }

    fn parseFn(ref self, ref ast.Item it) {
        it.kind = ast.IK_FN;
        ref self.expect("fn");
        it.name = self.text();
        ref self.advance();
        it.generics = ref self.parseGenerics();
        ref self.expect("(");
        var first = true;
        while !self.at(")") && !self.atEof() {
            ref self.parseAttrs();
            if first {
                // receivers
                var k = 0;
                var isRef = false;
                var isMut = false;
                if self.peekAt(k, "&") {
                    isRef = true;
                    k += 1;
                    if self.peekTok(k).kind == lexer.TK_LIFETIME { k += 1; }
                }
                if self.peekAt(k, "mut") {
                    isMut = true;
                    k += 1;
                }
                if self.peekAt(k, "self") {
                    self.pos += k + 1;
                    if isRef {
                        it.selfKind = isMut ? ast.SELF_MUT : ast.SELF_REF;
                    } else {
                        it.selfKind = ast.SELF_VALUE;
                        it.selfMut = isMut;
                    }
                    if ref self.eat(":") {
                        let st = ref self.parseType();
                        if st >= 0 && self.tree.types[st].kind == ast.TY_REF {
                            it.selfKind = self.tree.types[st].mutable ? ast.SELF_MUT : ast.SELF_REF;
                        }
                    }
                    first = false;
                    if !ref self.eat(",") { break; }
                    continue;
                }
            }
            first = false;
            let p = ref self.parsePatNoOr();
            var ty = -1;
            if ref self.eat(":") { ty = ref self.parseType(); }
            ref it.params.push(ast.Param { pat: p, ty: ty });
            if !ref self.eat(",") { break; }
        }
        ref self.expect(")");
        if ref self.eat("->") { it.ret = ref self.parseType(); }
        ref self.parseWhere(ref it.generics);
        if self.at("\{") {
            it.body = ref self.parseBlock();
        } else {
            ref self.expect(";");
        }
    }

    fn parseStruct(ref self, ref ast.Item it) {
        it.kind = ast.IK_STRUCT;
        ref self.advance();
        it.name = self.text();
        ref self.advance();
        it.generics = ref self.parseGenerics();
        ref self.parseWhere(ref it.generics);
        if ref self.eat(";") {
            it.structKind = 2;
            return;
        }
        if self.at("(") {
            it.structKind = 1;
            ref self.advance();
            var i = 0;
            while !self.at(")") && !self.atEof() {
                ref self.parseAttrs();
                let pb = ref self.parseVis();
                ref it.fieldNames.push("f{i}");
                ref it.fieldTypes.push(ref self.parseType());
                ref it.fieldPub.push(pb);
                i += 1;
                if !ref self.eat(",") { break; }
            }
            ref self.expect(")");
            ref self.parseWhere(ref it.generics);
            ref self.expect(";");
            return;
        }
        ref self.expect("\{");
        while !self.at("\}") && !self.atEof() {
            ref self.parseAttrs();
            let pb = ref self.parseVis();
            ref it.fieldNames.push(self.text());
            ref self.advance();
            ref self.expect(":");
            ref it.fieldTypes.push(ref self.parseType());
            ref it.fieldPub.push(pb);
            if !ref self.eat(",") { break; }
        }
        ref self.expect("\}");
    }

    fn parseEnum(ref self, ref ast.Item it) {
        it.kind = ast.IK_ENUM;
        ref self.advance();
        it.name = self.text();
        ref self.advance();
        it.generics = ref self.parseGenerics();
        ref self.parseWhere(ref it.generics);
        ref self.expect("\{");
        while !self.at("\}") && !self.atEof() {
            let at = ref self.parseAttrs();
            var v = ast.Variant { name: self.text(), doc: at.doc };
            ref self.advance();
            if self.at("(") {
                v.kind = 1;
                ref self.advance();
                var i = 0;
                while !self.at(")") && !self.atEof() {
                    ref self.parseAttrs();
                    ref v.fieldNames.push("v{i}");
                    ref v.fieldTypes.push(ref self.parseType());
                    i += 1;
                    if !ref self.eat(",") { break; }
                }
                ref self.expect(")");
            } else if self.at("\{") {
                v.kind = 2;
                ref self.advance();
                while !self.at("\}") && !self.atEof() {
                    ref self.parseAttrs();
                    ref self.parseVis();
                    ref v.fieldNames.push(self.text());
                    ref self.advance();
                    ref self.expect(":");
                    ref v.fieldTypes.push(ref self.parseType());
                    if !ref self.eat(",") { break; }
                }
                ref self.expect("\}");
            }
            if ref self.eat("=") { v.disc = ref self.parseExpr(); }
            ref it.variants.push(v);
            if !ref self.eat(",") { break; }
        }
        ref self.expect("\}");
    }

    fn parseImpl(ref self, ref ast.Item it) {
        it.kind = ast.IK_IMPL;
        ref self.advance();
        if self.at("<") { it.generics = ref self.parseGenerics(); }
        ref self.eat("!");
        let t1 = ref self.parseType();
        if ref self.eat("for") {
            let t = self.tree.types[t1];
            it.traitSegs = t.segs;
            it.traitArgs = t.args;
            it.selfTy = ref self.parseType();
        } else {
            it.selfTy = t1;
        }
        ref self.parseWhere(ref it.generics);
        ref self.expect("\{");
        it.items = ref self.parseItems(true);
        ref self.expect("\}");
    }

    fn parseTrait(ref self, ref ast.Item it) {
        it.kind = ast.IK_TRAIT;
        ref self.advance();
        it.name = self.text();
        ref self.advance();
        it.generics = ref self.parseGenerics();
        if ref self.eat(":") {
            let supers = ref self.parseBounds();
            for s in supers { ref it.traitSegs.push(s); }
        }
        ref self.parseWhere(ref it.generics);
        ref self.expect("\{");
        it.items = ref self.parseItems(true);
        ref self.expect("\}");
    }

    // ------------------------------------------------------------ types

    fn parseGenericArgs(ref self) : List<int> {
        var args = List<int>();
        ref self.expect("<");
        while !self.at(">") && !self.atEof() {
            if self.kind() == lexer.TK_LIFETIME {
                ref self.advance();
            } else if self.kind() == lexer.TK_IDENT && self.peekAt(1, "=") && !self.peekAt(2, "=") {
                // associated type binding Item = T: keep T
                ref self.advance();
                ref self.advance();
                ref args.push(ref self.parseType());
            } else if self.kind() == lexer.TK_INT || self.at("\{") || self.at("-") {
                // const generic argument
                let e = ref self.parsePrimary();
                ref args.push(ref self.addType(ast.RType { kind: ast.TY_INFER, lenExpr: e }));
            } else {
                ref args.push(ref self.parseType());
            }
            if !ref self.eat(",") { break; }
        }
        ref self.expect(">");
        args
    }

    fn parseType(ref self) : int {
        if self.at("&") || self.at("&&") {
            let double = self.at("&&");
            ref self.advance();
            if self.kind() == lexer.TK_LIFETIME { ref self.advance(); }
            let m = ref self.eat("mut");
            let inner = ref self.parseType();
            let r = ref self.addType(ast.RType { kind: ast.TY_REF, args: [inner], mutable: m });
            if double { return ref self.addType(ast.RType { kind: ast.TY_REF, args: [r] }); }
            return r;
        }
        if self.at("*") {
            ref self.advance();
            let m = self.at("mut");
            if self.at("const") || self.at("mut") { ref self.advance(); }
            let inner = ref self.parseType();
            return ref self.addType(ast.RType { kind: ast.TY_PTR, args: [inner], mutable: m });
        }
        if self.at("(") {
            ref self.advance();
            var args = List<int>();
            var trailingComma = false;
            while !self.at(")") && !self.atEof() {
                ref args.push(ref self.parseType());
                trailingComma = false;
                if !ref self.eat(",") { break; }
                trailingComma = true;
            }
            ref self.expect(")");
            if args.len() == 1 && !trailingComma { return args[0]; }
            return ref self.addType(ast.RType { kind: ast.TY_TUPLE, args: args });
        }
        if self.at("[") {
            ref self.advance();
            let el = ref self.parseType();
            if ref self.eat(";") {
                let n = ref self.parseExpr();
                ref self.expect("]");
                return ref self.addType(ast.RType { kind: ast.TY_ARRAY, args: [el], lenExpr: n });
            }
            ref self.expect("]");
            return ref self.addType(ast.RType { kind: ast.TY_SLICE, args: [el] });
        }
        if self.at("!") {
            ref self.advance();
            return ref self.addType(ast.RType { kind: ast.TY_NEVER });
        }
        if self.at("_") {
            ref self.advance();
            return ref self.addType(ast.RType { kind: ast.TY_INFER });
        }
        if self.at("impl") || self.at("dyn") {
            let k = self.at("impl") ? ast.TY_IMPL : ast.TY_DYN;
            ref self.advance();
            var first = -1;
            loop {
                if self.kind() == lexer.TK_LIFETIME {
                    ref self.advance();
                } else if self.at("?") {
                    ref self.advance();
                    ref self.parseType();
                } else {
                    let t = ref self.parseType();
                    if first < 0 { first = t; }
                }
                if !ref self.eat("+") { break; }
            }
            var rt = ast.RType { kind: k };
            if first >= 0 {
                let ft = self.tree.types[first];
                rt.segs = ft.segs;
                rt.args = ft.args;
                rt.ret = ft.ret;
                if ft.kind == ast.TY_FN {
                    rt.segs = ["Fn"];
                    rt.args = ft.args;
                }
            }
            return ref self.addType(rt);
        }
        if self.at("fn") || self.at("unsafe") || self.at("extern") {
            while self.at("unsafe") || self.at("extern") || self.kind() == lexer.TK_STR { ref self.advance(); }
            ref self.expect("fn");
            ref self.expect("(");
            var args = List<int>();
            while !self.at(")") && !self.atEof() {
                if self.kind() == lexer.TK_IDENT && self.peekAt(1, ":") && !self.peekAt(2, ":") {
                    ref self.advance();
                    ref self.advance();
                }
                ref args.push(ref self.parseType());
                if !ref self.eat(",") { break; }
            }
            ref self.expect(")");
            var ret = -1;
            if ref self.eat("->") { ret = ref self.parseType(); }
            return ref self.addType(ast.RType { kind: ast.TY_FN, args: args, ret: ret });
        }
        if self.kind() == lexer.TK_LIFETIME {
            ref self.advance();
            return ref self.addType(ast.RType { kind: ast.TY_INFER });
        }
        // path
        var segs = List<str>();
        var args = List<int>();
        ref self.eat("::");
        loop {
            if self.kind() != lexer.TK_IDENT { break; }
            ref segs.push(self.text());
            ref self.advance();
            let last = segs[segs.len() - 1];
            if (last == "Fn" || last == "FnMut" || last == "FnOnce") && self.at("(") {
                ref self.advance();
                var ps = List<int>();
                while !self.at(")") && !self.atEof() {
                    ref ps.push(ref self.parseType());
                    if !ref self.eat(",") { break; }
                }
                ref self.expect(")");
                var ret = -1;
                if ref self.eat("->") { ret = ref self.parseType(); }
                return ref self.addType(ast.RType { kind: ast.TY_FN, args: ps, ret: ret, segs: segs });
            }
            if self.at("<") || (self.at("::") && self.peekAt(1, "<")) {
                ref self.eat("::");
                args = ref self.parseGenericArgs();
            }
            if self.at("::") && self.peekTok(1).kind == lexer.TK_IDENT {
                ref self.advance();
                continue;
            }
            break;
        }
        if segs.len() == 0 {
            let t = self.tok();
            ref self.notes.push("{self.file}:{t.line}: parse: expected a type, found `{t.text}`");
            ref self.advance();
            return ref self.addType(ast.RType { kind: ast.TY_INFER });
        }
        ref self.addType(ast.RType { kind: ast.TY_PATH, segs: segs, args: args })
    }

    // ------------------------------------------------------------ patterns

    fn parsePat(ref self) : int {
        ref self.eat("|");
        let first = ref self.parsePatNoOr();
        if !self.at("|") { return first; }
        var subs = List<int>();
        ref subs.push(first);
        while ref self.eat("|") { ref subs.push(ref self.parsePatNoOr()); }
        ref self.addPat(ast.Pat { kind: ast.PK_OR, subs: subs })
    }

    fn parsePatList(ref self, view str close) : List<int> {
        var subs = List<int>();
        while !self.at(close) && !self.atEof() {
            ref subs.push(ref self.parsePat());
            if !ref self.eat(",") { break; }
        }
        ref self.expect(close);
        subs
    }

    fn litPatExpr(ref self) : int {
        let t = self.tok();
        if self.at("-") {
            ref self.advance();
            let inner = ref self.parsePrimary();
            return ref self.addExpr(ast.Expr { kind: ast.EK_UNARY, op: "-", a: inner, line: t.line });
        }
        ref self.parsePrimary()
    }

    fn maybeRange(ref self, int loExpr) : int {
        if self.at("..=") || self.at("...") || (self.at("..") && !self.peekAt(1, ",") && !self.peekAt(1, ")") && !self.peekAt(1, "]")) {
            let incl = !self.at("..");
            ref self.advance();
            var hi = -1;
            if !self.at("=>") && !self.at(",") && !self.at(")") && !self.at("|") && !self.at("]") && !self.at("if") {
                hi = ref self.litPatOrPath();
            }
            return ref self.addPat(ast.Pat { kind: ast.PK_RANGE, lo: loExpr, hi: hi, inclusive: incl });
        }
        if self.at("..") {
            ref self.advance();
            return ref self.addPat(ast.Pat { kind: ast.PK_RANGE, lo: loExpr, hi: -1 });
        }
        -1
    }

    fn litPatOrPath(ref self) : int {
        if self.kind() == lexer.TK_IDENT {
            var segs = List<str>();
            loop {
                ref segs.push(self.text());
                ref self.advance();
                if !ref self.eat("::") { break; }
            }
            return ref self.addExpr(ast.Expr { kind: ast.EK_PATH, segs: segs });
        }
        ref self.litPatExpr()
    }

    fn parsePatNoOr(ref self) : int {
        let t = self.tok();
        if self.at("_") {
            ref self.advance();
            return ref self.addPat(ast.Pat { kind: ast.PK_WILD });
        }
        if self.at("..") {
            ref self.advance();
            return ref self.addPat(ast.Pat { kind: ast.PK_REST });
        }
        if self.at("&") || self.at("&&") {
            ref self.advance();
            ref self.eat("mut");
            let s = ref self.parsePatNoOr();
            return ref self.addPat(ast.Pat { kind: ast.PK_REF, subs: [s] });
        }
        if self.at("(") {
            ref self.advance();
            var subs = List<int>();
            var trailing = false;
            while !self.at(")") && !self.atEof() {
                ref subs.push(ref self.parsePat());
                trailing = false;
                if !ref self.eat(",") { break; }
                trailing = true;
            }
            ref self.expect(")");
            if subs.len() == 1 && !trailing { return subs[0]; }
            return ref self.addPat(ast.Pat { kind: ast.PK_TUPLE, subs: subs });
        }
        if self.at("[") {
            ref self.advance();
            let subs = ref self.parsePatList("]");
            return ref self.addPat(ast.Pat { kind: ast.PK_SLICE, subs: subs });
        }
        if t.kind == lexer.TK_INT || t.kind == lexer.TK_FLOAT || t.kind == lexer.TK_STR || t.kind == lexer.TK_CHAR || t.kind == lexer.TK_BYTE_STR || self.at("-") || self.at("true") || self.at("false") {
            let e = ref self.litPatExpr();
            let r = ref self.maybeRange(e);
            if r >= 0 { return r; }
            return ref self.addPat(ast.Pat { kind: ast.PK_LIT, expr: e });
        }
        if self.at("ref") || self.at("mut") {
            var p = ast.Pat { kind: ast.PK_IDENT };
            if ref self.eat("ref") { p.byRef = true; }
            if ref self.eat("mut") { p.mutable = true; }
            p.name = self.text();
            ref self.advance();
            if ref self.eat("@") { p.sub = ref self.parsePatNoOr(); }
            return ref self.addPat(p);
        }
        if t.kind == lexer.TK_IDENT {
            var segs = List<str>();
            ref self.eat("::");
            loop {
                ref segs.push(self.text());
                ref self.advance();
                if self.at("::") && self.peekAt(1, "<") {
                    ref self.advance();
                    ref self.parseGenericArgs();
                }
                if self.at("<") && segs.len() > 0 {
                    // generic args in a pattern path: skip
                    let save = self.pos;
                    ref self.parseGenericArgs();
                    if !self.at("::") && !self.at("(") && !self.at("\{") { self.pos = save; }
                }
                if !ref self.eat("::") { break; }
            }
            if self.at("(") {
                ref self.advance();
                let subs = ref self.parsePatList(")");
                return ref self.addPat(ast.Pat { kind: ast.PK_TUPLE_STRUCT, segs: segs, subs: subs });
            }
            if self.at("\{") {
                ref self.advance();
                var p = ast.Pat { kind: ast.PK_STRUCT, segs: segs };
                while !self.at("\}") && !self.atEof() {
                    if ref self.eat("..") {
                        p.hasRest = true;
                        continue;
                    }
                    var byRef = false;
                    var isMut = false;
                    if ref self.eat("ref") { byRef = true; }
                    if ref self.eat("mut") { isMut = true; }
                    let fname = self.text();
                    ref self.advance();
                    ref p.names.push(fname);
                    if ref self.eat(":") {
                        ref p.subs.push(ref self.parsePat());
                    } else {
                        ref p.subs.push(ref self.addPat(ast.Pat { kind: ast.PK_IDENT, name: fname, byRef: byRef, mutable: isMut }));
                    }
                    if !ref self.eat(",") { break; }
                }
                ref self.expect("\}");
                return ref self.addPat(p);
            }
            let first = segs[0];
            let isBinding = segs.len() == 1 && first != "None" && first != "Self" && !(first.byteAt(0) >= 65 && first.byteAt(0) <= 90 && first.len() > 1 && first != first.toUpper() && false);
            if isBinding && (first.byteAt(0) < 65 || first.byteAt(0) > 90) {
                var p = ast.Pat { kind: ast.PK_IDENT, name: first };
                if ref self.eat("@") { p.sub = ref self.parsePatNoOr(); }
                return ref self.addPat(p);
            }
            // path: unit variant / const, possibly a range lower bound
            let pe = ref self.addExpr(ast.Expr { kind: ast.EK_PATH, segs: segs, line: t.line });
            let r = ref self.maybeRange(pe);
            if r >= 0 { return r; }
            return ref self.addPat(ast.Pat { kind: ast.PK_PATH, segs: segs });
        }
        ref self.notes.push("{self.file}:{t.line}: parse: unexpected `{t.text}` in a pattern");
        ref self.advance();
        ref self.addPat(ast.Pat { kind: ast.PK_WILD })
    }

    // ------------------------------------------------------------ expressions

    fn canStartExpr(view self) : bool {
        if self.atEof() { return false; }
        let t = self.tok();
        if t.kind != lexer.TK_PUNCT { return !(t.kind == lexer.TK_IDENT && (t.text == "else" || t.text == "as")); }
        let s = t.text;
        !(s == ";" || s == "\}" || s == ")" || s == "]" || s == "," || s == "=>" || s == "=" || s == "\{" && self.noStruct)
    }

    fn parseExpr(ref self) : int {
        let lhs = ref self.parseRange();
        let t = self.tok();
        if t.kind == lexer.TK_PUNCT {
            var op = t.text;
            var n = 1;
            // `>>=` arrives as `>` `>` `=`
            if op == ">" && self.peekAt(1, ">") && !self.peekTok(1).spaceBefore && self.peekAt(2, "=") && !self.peekTok(2).spaceBefore {
                op = ">>=";
                n = 3;
            }
            if op == "=" || op == "+=" || op == "-=" || op == "*=" || op == "/=" || op == "%=" || op == "^=" || op == "&=" || op == "|=" || op == "<<=" || op == ">>=" {
                self.pos += n;
                let rhs = ref self.parseExpr();
                return ref self.addExpr(ast.Expr { kind: ast.EK_ASSIGN, op: op, a: lhs, b: rhs, line: t.line });
            }
        }
        lhs
    }

    fn parseRange(ref self) : int {
        let line = self.line();
        if self.at("..") || self.at("..=") {
            let incl = self.at("..=");
            ref self.advance();
            var hi = -1;
            if self.canStartExpr() { hi = ref self.parseBin(0); }
            return ref self.addExpr(ast.Expr { kind: ast.EK_RANGE, a: -1, b: hi, flag: incl, line: line });
        }
        let lo = ref self.parseBin(0);
        if self.at("..") || self.at("..=") {
            let incl = self.at("..=");
            ref self.advance();
            var hi = -1;
            if self.canStartExpr() { hi = ref self.parseBin(0); }
            return ref self.addExpr(ast.Expr { kind: ast.EK_RANGE, a: lo, b: hi, flag: incl, line: line });
        }
        lo
    }

    // binOp returns the operator at the current position, its token count and precedence.
    fn binOp(view self) : (str, int, int) {
        let t = self.tok();
        if t.kind != lexer.TK_PUNCT { return ("", 0, -1); }
        let s = t.text;
        if s == ">" {
            let n1 = self.peekTok(1);
            if n1.kind == lexer.TK_PUNCT && !n1.spaceBefore {
                if n1.text == ">" {
                    let n2 = self.peekTok(2);
                    if n2.kind == lexer.TK_PUNCT && n2.text == "=" && !n2.spaceBefore { return ("", 0, -1); }
                    return (">>", 2, 8);
                }
                if n1.text == "=" { return (">=", 2, 4); }
                if n1.text == "==" { return (">=", 1, 4); }
            }
            return (">", 1, 4);
        }
        match s {
            "||" => ("||", 1, 1),
            "&&" => ("&&", 1, 2),
            "==" => ("==", 1, 4),
            "!=" => ("!=", 1, 4),
            "<" => ("<", 1, 4),
            "<=" => ("<=", 1, 4),
            "|" => ("|", 1, 5),
            "^" => ("^", 1, 6),
            "&" => ("&", 1, 7),
            "<<" => ("<<", 1, 8),
            "+" => ("+", 1, 9),
            "-" => ("-", 1, 9),
            "*" => ("*", 1, 10),
            "/" => ("/", 1, 10),
            "%" => ("%", 1, 10),
            _ => ("", 0, -1),
        }
    }

    fn parseBin(ref self, int minPrec) : int {
        var lhs = ref self.parseUnary();
        loop {
            if self.at("as") {
                let line = self.line();
                ref self.advance();
                let ty = ref self.parseTypeNoBounds();
                lhs = ref self.addExpr(ast.Expr { kind: ast.EK_CAST, a: lhs, ty: ty, line: line });
                continue;
            }
            let (op, n, prec) = self.binOp();
            if prec < 0 || prec <= minPrec - 1 || prec < minPrec { break; }
            let line = self.line();
            self.pos += n;
            let rhs = ref self.parseBin(prec + 1);
            lhs = ref self.addExpr(ast.Expr { kind: ast.EK_BINARY, op: op, a: lhs, b: rhs, line: line });
        }
        lhs
    }

    fn parseTypeNoBounds(ref self) : int { ref self.parseType() }

    fn parseUnary(ref self) : int {
        let line = self.line();
        if self.at("-") || self.at("!") || self.at("*") {
            let op = self.text();
            ref self.advance();
            let a = ref self.parseUnary();
            return ref self.addExpr(ast.Expr { kind: ast.EK_UNARY, op: op, a: a, line: line });
        }
        if self.at("&") || self.at("&&") {
            let double = self.at("&&");
            ref self.advance();
            let m = ref self.eat("mut");
            let a = ref self.parseUnary();
            let r = ref self.addExpr(ast.Expr { kind: ast.EK_REF, a: a, flag: m, line: line });
            if double { return ref self.addExpr(ast.Expr { kind: ast.EK_REF, a: r, line: line }); }
            return r;
        }
        let p = ref self.parsePrimary();
        ref self.parsePostfix(p)
    }

    fn parseArgs(ref self, view str close) : List<int> {
        var args = List<int>();
        let saveNs = self.noStruct;
        self.noStruct = false;
        while !self.at(close) && !self.atEof() {
            ref args.push(ref self.parseExpr());
            if !ref self.eat(",") { break; }
        }
        ref self.expect(close);
        self.noStruct = saveNs;
        args
    }

    fn parsePostfix(ref self, int e0) : int {
        var e = e0;
        loop {
            let line = self.line();
            if self.at("?") {
                ref self.advance();
                e = ref self.addExpr(ast.Expr { kind: ast.EK_TRY, a: e, line: line });
                continue;
            }
            if self.at("(") {
                ref self.advance();
                let args = ref self.parseArgs(")");
                e = ref self.addExpr(ast.Expr { kind: ast.EK_CALL, a: e, list: args, line: line });
                continue;
            }
            if self.at("[") {
                ref self.advance();
                let saveNs = self.noStruct;
                self.noStruct = false;
                let idx = ref self.parseExpr();
                self.noStruct = saveNs;
                ref self.expect("]");
                e = ref self.addExpr(ast.Expr { kind: ast.EK_INDEX, a: e, b: idx, line: line });
                continue;
            }
            if self.at(".") {
                ref self.advance();
                let t = self.tok();
                if t.kind == lexer.TK_IDENT && t.text == "await" {
                    ref self.advance();
                    e = ref self.addExpr(ast.Expr { kind: ast.EK_AWAIT, a: e, line: line });
                    continue;
                }
                if t.kind == lexer.TK_INT {
                    ref self.advance();
                    e = ref self.addExpr(ast.Expr { kind: ast.EK_FIELD, a: e, text: t.text, line: line });
                    continue;
                }
                if t.kind == lexer.TK_FLOAT {
                    // t.0.1 lexes `0.1` as one float
                    ref self.advance();
                    let parts = t.text.split(".");
                    for p in parts {
                        e = ref self.addExpr(ast.Expr { kind: ast.EK_FIELD, a: e, text: p, line: line });
                    }
                    continue;
                }
                let name = t.text;
                ref self.advance();
                var targs = List<int>();
                if self.at("::") && self.peekAt(1, "<") {
                    ref self.advance();
                    targs = ref self.parseGenericArgs();
                }
                if self.at("(") {
                    ref self.advance();
                    let args = ref self.parseArgs(")");
                    e = ref self.addExpr(ast.Expr { kind: ast.EK_METHOD, a: e, text: name, list: args, types: targs, line: line });
                } else {
                    e = ref self.addExpr(ast.Expr { kind: ast.EK_FIELD, a: e, text: name, line: line });
                }
                continue;
            }
            break;
        }
        e
    }

    fn parseBlock(ref self) : int {
        let line = self.line();
        ref self.expect("\{");
        let saveNs = self.noStruct;
        self.noStruct = false;
        var stmts = List<int>();
        var tail = -1;
        while !self.at("\}") && !self.atEof() {
            if ref self.eat(";") { continue; }
            let before = self.pos;
            if self.isItemStart() && !(self.at("#") && !self.attrIsItem()) {
                let it = ref self.parseItem();
                if it >= 0 { ref stmts.push(ref self.addExpr(ast.Expr { kind: ast.EK_ITEM, c: it, line: line })); }
                if self.pos == before { ref self.advance(); }
                continue;
            }
            if self.at("#") {
                ref self.parseAttrs();
                continue;
            }
            if self.at("let") {
                let l = self.line();
                ref self.advance();
                let p = ref self.parsePat();
                var ty = -1;
                if ref self.eat(":") { ty = ref self.parseType(); }
                var init = -1;
                var els = -1;
                if ref self.eat("=") {
                    init = ref self.parseExpr();
                    if self.at("else") {
                        ref self.advance();
                        els = ref self.parseBlock();
                    }
                }
                ref self.expect(";");
                ref stmts.push(ref self.addExpr(ast.Expr { kind: ast.EK_LET, pat: p, ty: ty, a: init, b: els, line: l }));
                continue;
            }
            let l = self.line();
            let blockLike = self.isBlockLikeStart();
            var e = -1;
            if blockLike {
                e = ref self.parsePrimary();
                if self.at(".") || self.at("?") {
                    e = ref self.parsePostfix(e);
                    // a method call on a block-like expression may continue as a binary expression
                }
            } else {
                e = ref self.parseExpr();
            }
            if ref self.eat(";") {
                ref stmts.push(ref self.addExpr(ast.Expr { kind: ast.EK_SEMI, a: e, line: l }));
            } else if self.at("\}") {
                tail = e;
            } else if blockLike {
                ref stmts.push(ref self.addExpr(ast.Expr { kind: ast.EK_SEMI, a: e, line: l }));
            } else {
                let t = self.tok();
                ref self.notes.push("{self.file}:{t.line}: parse: expected `;` or `}`, found `{t.text}`");
                ref stmts.push(ref self.addExpr(ast.Expr { kind: ast.EK_SEMI, a: e, line: l }));
                if self.pos == before { ref self.advance(); }
            }
        }
        ref self.expect("\}");
        self.noStruct = saveNs;
        ref self.addExpr(ast.Expr { kind: ast.EK_BLOCK, list: stmts, a: tail, line: line })
    }

    fn attrIsItem(view self) : bool {
        // after attributes, does an item follow?
        var k = 0;
        loop {
            if !self.peekAt(k, "#") { break; }
            k += 1;
            if self.peekAt(k, "!") { k += 1; }
            if !self.peekAt(k, "[") { return false; }
            var depth = 0;
            loop {
                let t = self.peekTok(k);
                if t.kind == lexer.TK_EOF { return false; }
                if t.kind == lexer.TK_PUNCT && t.text == "[" { depth += 1; }
                if t.kind == lexer.TK_PUNCT && t.text == "]" {
                    depth -= 1;
                    if depth == 0 {
                        k += 1;
                        break;
                    }
                }
                k += 1;
            }
        }
        let t = self.peekTok(k);
        if t.kind != lexer.TK_IDENT { return false; }
        let s = t.text;
        s == "fn" || s == "struct" || s == "enum" || s == "impl" || s == "trait" || s == "mod" || s == "use" || s == "static" || s == "const" || s == "pub" || s == "type"
    }

    fn isBlockLikeStart(view self) : bool {
        if self.at("\{") || self.at("if") || self.at("match") || self.at("loop") || self.at("while") || self.at("for") { return true; }
        if self.at("unsafe") && self.peekAt(1, "\{") { return true; }
        if self.kind() == lexer.TK_LIFETIME && self.peekAt(1, ":") { return true; }
        false
    }

    fn parseCond(ref self) : int {
        let save = self.noStruct;
        self.noStruct = true;
        let e = ref self.parseExpr();
        self.noStruct = save;
        e
    }

    fn parseIf(ref self) : int {
        let line = self.line();
        ref self.expect("if");
        if ref self.eat("let") {
            let p = ref self.parsePat();
            ref self.expect("=");
            let scrut = ref self.parseCond();
            let thenB = ref self.parseBlock();
            var els = -1;
            if ref self.eat("else") {
                els = self.at("if") ? ref self.parseIf() : ref self.parseBlock();
            }
            return ref self.addExpr(ast.Expr { kind: ast.EK_IF_LET, pat: p, a: scrut, b: thenB, c: els, line: line });
        }
        let cond = ref self.parseCond();
        let thenB = ref self.parseBlock();
        var els = -1;
        if ref self.eat("else") {
            els = self.at("if") ? ref self.parseIf() : ref self.parseBlock();
        }
        ref self.addExpr(ast.Expr { kind: ast.EK_IF, a: cond, b: thenB, c: els, line: line })
    }

    fn parseClosure(ref self) : int {
        let line = self.line();
        let mv = ref self.eat("move");
        var pats = List<int>();
        var types = List<int>();
        if ref self.eat("||") {
            // no parameters
        } else {
            ref self.expect("|");
            while !self.at("|") && !self.atEof() {
                ref pats.push(ref self.parsePatNoOr());
                var ty = -1;
                if ref self.eat(":") { ty = ref self.parseType(); }
                ref types.push(ty);
                if !ref self.eat(",") { break; }
            }
            ref self.expect("|");
        }
        var ret = -1;
        if ref self.eat("->") { ret = ref self.parseType(); }
        let body = ref self.parseExpr();
        ref self.addExpr(ast.Expr { kind: ast.EK_CLOSURE, pats: pats, types: types, ty: ret, a: body, flag: mv, line: line })
    }

    fn parseMacro(ref self, str name, int line) : int {
        // at the opening delimiter
        var e = ast.Expr { kind: ast.EK_MACRO, text: name, line: line };
        if !isFormatMacro(name) || !(self.at("(") || self.at("[") || self.at("\{")) {
            ref e.names.push(ref self.skipBalanced());
            return ref self.addExpr(e);
        }
        let open = self.text();
        let close = open == "(" ? ")" : (open == "[" ? "]" : "\}");
        ref self.advance();
        let saveNs = self.noStruct;
        self.noStruct = false;
        if name == "matches" {
            e.a = ref self.parseExpr();
            ref self.expect(",");
            e.pat = ref self.parsePat();
            if ref self.eat("if") { e.b = ref self.parseExpr(); }
            ref self.eat(",");
            ref self.expect(close);
            self.noStruct = saveNs;
            return ref self.addExpr(e);
        }
        while !self.at(close) && !self.atEof() {
            ref e.list.push(ref self.parseExpr());
            if name == "vec" && ref self.eat(";") {
                e.flag = true;
                ref e.list.push(ref self.parseExpr());
                break;
            }
            if !ref self.eat(",") { break; }
        }
        ref self.expect(close);
        self.noStruct = saveNs;
        ref self.addExpr(e)
    }

    fn parsePrimary(ref self) : int {
        let t = self.tok();
        let line = t.line;
        if t.kind == lexer.TK_INT {
            ref self.advance();
            return ref self.addExpr(ast.Expr { kind: ast.EK_INT, text: t.text, suffix: t.suffix, line: line });
        }
        if t.kind == lexer.TK_FLOAT {
            ref self.advance();
            return ref self.addExpr(ast.Expr { kind: ast.EK_FLOAT, text: t.text, suffix: t.suffix, line: line });
        }
        if t.kind == lexer.TK_STR {
            ref self.advance();
            return ref self.addExpr(ast.Expr { kind: ast.EK_STR, text: t.text, line: line });
        }
        if t.kind == lexer.TK_BYTE_STR {
            ref self.advance();
            return ref self.addExpr(ast.Expr { kind: ast.EK_BYTE_STR, text: t.text, line: line });
        }
        if t.kind == lexer.TK_CHAR {
            ref self.advance();
            return ref self.addExpr(ast.Expr { kind: ast.EK_CHAR, text: t.text, suffix: t.suffix, line: line });
        }
        if t.kind == lexer.TK_LIFETIME {
            // labeled loop
            let label = t.text;
            ref self.advance();
            ref self.expect(":");
            let inner = ref self.parsePrimary();
            if inner >= 0 { self.tree.exprs[inner].text = label; }
            return inner;
        }
        if t.kind == lexer.TK_PUNCT {
            if t.text == "(" {
                ref self.advance();
                let saveNs = self.noStruct;
                self.noStruct = false;
                var elems = List<int>();
                var trailing = false;
                while !self.at(")") && !self.atEof() {
                    ref elems.push(ref self.parseExpr());
                    trailing = false;
                    if !ref self.eat(",") { break; }
                    trailing = true;
                }
                ref self.expect(")");
                self.noStruct = saveNs;
                if elems.len() == 1 && !trailing { return ref self.addExpr(ast.Expr { kind: ast.EK_PAREN, a: elems[0], line: line }); }
                return ref self.addExpr(ast.Expr { kind: ast.EK_TUPLE, list: elems, line: line });
            }
            if t.text == "[" {
                ref self.advance();
                let saveNs = self.noStruct;
                self.noStruct = false;
                var elems = List<int>();
                while !self.at("]") && !self.atEof() {
                    ref elems.push(ref self.parseExpr());
                    if ref self.eat(";") {
                        let n = ref self.parseExpr();
                        ref self.expect("]");
                        self.noStruct = saveNs;
                        return ref self.addExpr(ast.Expr { kind: ast.EK_ARRAY_REPEAT, a: elems[0], b: n, line: line });
                    }
                    if !ref self.eat(",") { break; }
                }
                ref self.expect("]");
                self.noStruct = saveNs;
                return ref self.addExpr(ast.Expr { kind: ast.EK_ARRAY, list: elems, line: line });
            }
            if t.text == "\{" { return ref self.parseBlock(); }
            if t.text == "|" || t.text == "||" { return ref self.parseClosure(); }
        }
        if t.kind == lexer.TK_IDENT {
            let s = t.text;
            if s == "true" || s == "false" {
                ref self.advance();
                return ref self.addExpr(ast.Expr { kind: ast.EK_BOOL, text: s, line: line });
            }
            if s == "if" { return ref self.parseIf(); }
            if s == "unsafe" {
                ref self.advance();
                let b = ref self.parseBlock();
                self.tree.exprs[b].flag = true;
                return b;
            }
            if s == "async" && (self.peekAt(1, "\{") || self.peekAt(1, "move")) {
                ref self.advance();
                ref self.eat("move");
                ref self.notes.push("{self.file}:{line}: async block translated as a plain block");
                return ref self.parseBlock();
            }
            if s == "move" && (self.peekAt(1, "|") || self.peekAt(1, "||")) { return ref self.parseClosure(); }
            if s == "match" {
                ref self.advance();
                let scrut = ref self.parseCond();
                ref self.expect("\{");
                let saveNs = self.noStruct;
                self.noStruct = false;
                var arms = List<int>();
                while !self.at("\}") && !self.atEof() {
                    ref self.parseAttrs();
                    let p = ref self.parsePat();
                    var guard = -1;
                    if ref self.eat("if") { guard = ref self.parseExpr(); }
                    ref self.expect("=>");
                    let body = ref self.parseExpr();
                    ref arms.push(ref self.tree.addArm(ast.Arm { pat: p, guard: guard, body: body }));
                    let bk = self.tree.exprs[body].kind;
                    let blockBody = bk == ast.EK_BLOCK || bk == ast.EK_IF || bk == ast.EK_MATCH || bk == ast.EK_LOOP || bk == ast.EK_WHILE || bk == ast.EK_FOR || bk == ast.EK_IF_LET;
                    if !ref self.eat(",") && !blockBody && !self.at("\}") { break; }
                }
                ref self.expect("\}");
                self.noStruct = saveNs;
                return ref self.addExpr(ast.Expr { kind: ast.EK_MATCH, a: scrut, list: arms, line: line });
            }
            if s == "loop" {
                ref self.advance();
                let body = ref self.parseBlock();
                return ref self.addExpr(ast.Expr { kind: ast.EK_LOOP, b: body, line: line });
            }
            if s == "while" {
                ref self.advance();
                if ref self.eat("let") {
                    let p = ref self.parsePat();
                    ref self.expect("=");
                    let scrut = ref self.parseCond();
                    let body = ref self.parseBlock();
                    return ref self.addExpr(ast.Expr { kind: ast.EK_WHILE_LET, pat: p, a: scrut, b: body, line: line });
                }
                let cond = ref self.parseCond();
                let body = ref self.parseBlock();
                return ref self.addExpr(ast.Expr { kind: ast.EK_WHILE, a: cond, b: body, line: line });
            }
            if s == "for" {
                ref self.advance();
                let p = ref self.parsePat();
                ref self.expect("in");
                let it = ref self.parseCond();
                let body = ref self.parseBlock();
                return ref self.addExpr(ast.Expr { kind: ast.EK_FOR, pat: p, a: it, b: body, line: line });
            }
            if s == "return" {
                ref self.advance();
                var v = -1;
                if self.canStartExpr() { v = ref self.parseExpr(); }
                return ref self.addExpr(ast.Expr { kind: ast.EK_RETURN, a: v, line: line });
            }
            if s == "break" {
                ref self.advance();
                var label = "";
                if self.kind() == lexer.TK_LIFETIME {
                    label = self.text();
                    ref self.advance();
                }
                var v = -1;
                if self.canStartExpr() { v = ref self.parseExpr(); }
                return ref self.addExpr(ast.Expr { kind: ast.EK_BREAK, text: label, a: v, line: line });
            }
            if s == "continue" {
                ref self.advance();
                var label = "";
                if self.kind() == lexer.TK_LIFETIME {
                    label = self.text();
                    ref self.advance();
                }
                return ref self.addExpr(ast.Expr { kind: ast.EK_CONTINUE, text: label, line: line });
            }
            // path expression
            var segs = List<str>();
            var targs = List<int>();
            loop {
                if self.kind() != lexer.TK_IDENT { break; }
                ref segs.push(self.text());
                ref self.advance();
                if self.at("::") && self.peekAt(1, "<") {
                    ref self.advance();
                    targs = ref self.parseGenericArgs();
                }
                if self.at("::") && self.peekTok(1).kind == lexer.TK_IDENT {
                    ref self.advance();
                    continue;
                }
                break;
            }
            // macro
            if self.at("!") && segs.len() >= 1 && (self.peekAt(1, "(") || self.peekAt(1, "[") || self.peekAt(1, "\{")) {
                ref self.advance();
                return ref self.parseMacro(segs[segs.len() - 1], line);
            }
            // struct literal
            if self.at("\{") && !self.noStruct && self.looksLikeStructLit() {
                ref self.advance();
                var e = ast.Expr { kind: ast.EK_STRUCT, segs: segs, types: targs, line: line };
                while !self.at("\}") && !self.atEof() {
                    if ref self.eat("..") {
                        e.b = ref self.parseExpr();
                        break;
                    }
                    let fname = self.text();
                    ref self.advance();
                    ref e.names.push(fname);
                    if ref self.eat(":") {
                        ref e.list.push(ref self.parseExpr());
                    } else {
                        ref e.list.push(ref self.addExpr(ast.Expr { kind: ast.EK_PATH, segs: [fname], line: line }));
                    }
                    if !ref self.eat(",") { break; }
                }
                ref self.expect("\}");
                return ref self.addExpr(e);
            }
            return ref self.addExpr(ast.Expr { kind: ast.EK_PATH, segs: segs, types: targs, line: line });
        }
        ref self.notes.push("{self.file}:{t.line}: parse: unexpected `{t.text}` in an expression");
        ref self.advance();
        ref self.addExpr(ast.Expr { kind: ast.EK_RAW, text: t.text, line: line })
    }

    // looksLikeStructLit: at `{` after a path; `{ }`, `{ ident:`, `{ ident,`,
    // `{ ident }` and `{ ..` start a struct literal.
    fn looksLikeStructLit(view self) : bool {
        let t1 = self.peekTok(1);
        if t1.kind == lexer.TK_PUNCT && (t1.text == "\}" || t1.text == "..") { return true; }
        if t1.kind != lexer.TK_IDENT { return false; }
        let t2 = self.peekTok(2);
        t2.kind == lexer.TK_PUNCT && (t2.text == ":" || t2.text == "," || t2.text == "\}")
    }
}

fn parseRust(view str src, view str file) : ParseResult {
    let lx = lexer.lexRust(src);
    var p = Parser { toks: lx.tokens, file: file };
    let items = ref p.parseItems(false);
    ParseResult { tree: p.tree, items: items, notes: p.notes }
}
