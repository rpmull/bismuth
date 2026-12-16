// mcpp.parser: resilient recursive-descent C++17/20 cppparse.
// Parses declarations, classes/structs, templates, namespaces, enums,
// functions/methods, statements, and expressions into an arena-indexed CppAst.

import mcpp.tokens;
import mcpp.cppast;

struct ParseUnit {
    cppast.CppAst tree = cppast.CppAst.new();
    List<int> rootDecls = List<int>();
    List<tokens.IncludeInfo> includes = List<tokens.IncludeInfo>();
    List<tokens.MacroDef> macros = List<tokens.MacroDef>();
    List<str> notes = List<str>();
}

struct Parser {
    List<tokens.Token> toks = List<tokens.Token>();
    int pos = 0;
    str file = "";
    cppast.CppAst tree = cppast.CppAst.new();
    List<str> notes = List<str>();
    bool typedefName = false;   // a C `typedef struct { ... } Name;`: the name after the body names the type
    Map<str, bool> typeNames = Map<str, bool>();  // struct, enum and typedef names seen, for casts
}

impl Parser {
    fn eof(view self) : bool {
        self.pos >= self.toks.len() || self.toks[self.pos].kind == tokens.TK_EOF
    }

    fn cur(view self) : tokens.Token {
        if self.pos >= self.toks.len() { return tokens.Token { kind: tokens.TK_EOF, line: 1, col: 1 }; }
        self.toks[self.pos]
    }

    fn peek(view self, int k) : tokens.Token {
        let idx = self.pos + k;
        if idx < 0 || idx >= self.toks.len() { return tokens.Token { kind: tokens.TK_EOF, line: 1, col: 1 }; }
        self.toks[idx]
    }

    // ptext is token i's text for matching syntax: empty for a string or char literal,
    // so a scan that counts `(` and `)` skips `'('`
    fn ptext(view self, int i) : str {
        if i < 0 || i >= self.toks.len() { return ""; }
        let t = self.toks[i];
        if t.kind == tokens.TK_STR || t.kind == tokens.TK_RAW_STR || t.kind == tokens.TK_CHAR { return ""; }
        t.text
    }

    // A string or char literal never matches punctuation: `'-'` is not the operator `-`
    fn at(view self, view str s) : bool {
        if self.eof() { return false; }
        let t = self.cur();
        t.text == s && t.kind != tokens.TK_STR && t.kind != tokens.TK_RAW_STR && t.kind != tokens.TK_CHAR
    }
    fn atKind(view self, int k) : bool { !self.eof() && self.cur().kind == k }

    fn next(ref self) : tokens.Token {
        let t = self.cur();
        if self.pos < self.toks.len() { self.pos += 1; }
        t
    }

    fn nextText(ref self) : str {
        let t = ref self.next();
        t.text
    }

    fn eat(ref self, view str s) : bool {
        if self.at(s) {
            ref self.next();
            return true;
        }
        false
    }

    fn note(ref self, int line, view str msg) {
        ref self.notes.push("{self.file}:{line}: {msg}");
    }

    // joinRange joins token texts from start..end for fallback raw nodes.
    fn joinRange(view self, int start, int end) : str {
        var b = StrBuf.new();
        var i = start;
        while i < end && i < self.toks.len() {
            if i > start { ref b.writeByte(32); }
            let t = self.toks[i];
            if t.kind == tokens.TK_STR {
                ref b.write("\"{t.text}\"");
            } else if t.kind == tokens.TK_CHAR {
                ref b.write("'{t.text}'");
            } else {
                ref b.write(t.text);
            }
            i += 1;
        }
        b.str()
    }

    fn skipBalanced(ref self, view str open, view str close) {
        if !ref self.eat(open) { return; }
        var depth = 1;
        while !self.eof() && depth > 0 {
            if self.at(open) {
                depth += 1;
            } else if self.at(close) {
                depth -= 1;
            }
            ref self.next();
        }
    }

    fn recoverToSemiOrBrace(ref self) {
        var paren = 0;
        var brace = 0;
        while !self.eof() {
            let s = self.ptext(self.pos);
            if s == "(" || s == "[" {
                paren += 1;
                ref self.next();
                continue;
            }
            if s == ")" || s == "]" {
                if paren > 0 { paren -= 1; }
                ref self.next();
                continue;
            }
            if s == "\{" {
                brace += 1;
                ref self.next();
                continue;
            }
            if s == "\}" {
                if brace == 0 { return; }
                brace -= 1;
                ref self.next();
                if brace == 0 { return; }
                continue;
            }
            if s == ";" && paren == 0 && brace == 0 {
                ref self.next();
                return;
            }
            ref self.next();
        }
    }
}

fn isTypeKeyword(view str s) : bool {
    s == "void" || s == "bool" || s == "char" || s == "short" || s == "int" || s == "long" ||
        s == "float" || s == "double" || s == "signed" || s == "unsigned" || s == "auto" ||
        s == "wchar_t" || s == "char8_t" || s == "char16_t" || s == "char32_t" || s == "size_t"
}

fn isDeclQualifier(view str s) : bool {
    s == "const" || s == "volatile" || s == "constexpr" || s == "consteval" || s == "constinit" ||
        s == "static" || s == "inline" || s == "extern" || s == "explicit" || s == "mutable" ||
        s == "virtual" || s == "typename"
}

fn isBuiltinTypeWord(view str s) : bool {
    s == "void" || s == "bool" || s == "char" || s == "short" || s == "int" || s == "long" ||
        s == "float" || s == "double" || s == "signed" || s == "unsigned" || s == "wchar_t" ||
        s == "char8_t" || s == "char16_t" || s == "char32_t"
}

fn isCastKeyword(view str s) : bool {
    s == "static_cast" || s == "dynamic_cast" || s == "const_cast" || s == "reinterpret_cast"
}

// looksLikeTemplateArgs checks with bounded lookahead whether `<` at p.pos
// starts a template argument list (matching `>` followed by `(`, `::`, `)`,
// `,`, `>`, `;`, `{`, `*`, `&`, or an identifier).
fn looksLikeTemplateArgs(view Parser p) : bool {
    if !p.at("<") { return false; }
    var i = p.pos + 1;
    var angle = 1;
    var paren = 0;
    var steps = 0;
    while i < p.toks.len() && steps < 96 {
        let t = p.toks[i];
        if t.kind == tokens.TK_EOF { return false; }
        let s = p.ptext(i);
        if s == "(" || s == "[" { paren += 1; } else if s == ")" || s == "]" {
            if paren == 0 { return false; }
            paren -= 1;
        } else if s == ";" || s == "\{" || s == "\}" {
            return false;
        } else if paren == 0 {
            if s == "<" {
                angle += 1;
            } else if s == ">" {
                angle -= 1;
                if angle == 0 {
                    let nx = i + 1 < p.toks.len() ? p.toks[i + 1].text : "";
                    return nx == "(" || nx == "::" || nx == ")" || nx == "," || nx == ">" ||
                        nx == ">>" || nx == ";" || nx == "\{" || nx == "*" || nx == "&" ||
                        nx == "&&" || nx == "=" || nx == "[" ||
                        (i + 1 < p.toks.len() && (p.toks[i + 1].kind == tokens.TK_IDENT || p.toks[i + 1].text == "const"));
                }
            } else if s == ">>" {
                angle -= 2;
                if angle <= 0 { return true; }
            }
        }
        i += 1;
        steps += 1;
    }
    false
}

// eatCloseAngle consumes one `>` or splits `>>` into one consumed and leaves
// the cursor conceptually after one angle bracket by rewriting token text in place.
fn eatCloseAngle(ref Parser p) : bool {
    if ref p.eat(">") { return true; }
    if p.at(">>") {
        p.toks[p.pos].text = ">";
        return true;
    }
    false
}

fn parseTemplateArgList(ref Parser p, ref List<int> typeArgs, ref List<str> exprArgs) {
    if !ref p.eat("<") { return; }
    while !p.eof() && !p.at(">") && !p.at(">>") {
        // Check if it looks like a numeric/expression non-type template arg
        if p.atKind(tokens.TK_INT) || p.at("true") || p.at("false") || p.at("-") {
            let start = p.pos;
            var depth = 0;
            while !p.eof() {
                let s = p.ptext(p.pos);
                if s == "(" || s == "<" { depth += 1; } else if s == ")" || s == ">" {
                    if depth == 0 { break; }
                    depth -= 1;
                } else if s == ">>" && depth == 0 {
                    break;
                } else if s == "," && depth == 0 {
                    break;
                }
                ref p.next();
            }
            ref exprArgs.push(p.joinRange(start, p.pos));
            ref typeArgs.push(-1);
        } else {
            let tid = parseType(ref p);
            ref typeArgs.push(tid);
            ref exprArgs.push("");
        }
        if !ref p.eat(",") { break; }
    }
    eatCloseAngle(ref p);
}

fn parseType(ref Parser p) : int {
    var ty = cppast.CppType {};
    var donePrefix = false;
    while !p.eof() && !donePrefix {
        let s = p.ptext(p.pos);
        if s == "const" {
            ty.isConst = true;
            ref p.next();
        } else if s == "volatile" || s == "typename" {
            ref p.next();
        } else if s == "struct" || s == "class" || s == "enum" || s == "union" {
            // Elaborated type specifier `struct Foo`
            if p.peek(1).kind == tokens.TK_IDENT {
                ref p.next();
            } else if p.peek(1).text == "\{" {
                // `static const struct { ... } table[] = {...};`: an anonymous row type,
                // left to inference from the initializer
                ref p.next();
                ref p.skipBalanced("\{", "\}");
                ty.name = "auto";
                return ref p.tree.addType(ty);
            } else {
                donePrefix = true;
            }
        } else {
            donePrefix = true;
        }
    }

    if p.at("decltype") {
        let start = p.pos;
        ref p.next();
        ref p.skipBalanced("(", ")");
        ty.name = p.joinRange(start, p.pos);
    } else if isBuiltinTypeWord(p.cur().text) {
        var parts = List<str>();
        while !p.eof() && isBuiltinTypeWord(p.cur().text) {
            ref parts.push(ref p.nextText());
        }
        ty.name = parts.join(" ");
    } else if p.at("auto") {
        ty.name = ref p.nextText();
    } else {
        var nameBuf = StrBuf.new();
        if ref p.eat("::") { ref nameBuf.write("::"); }
        var first = true;
        loop {
            if !p.atKind(tokens.TK_IDENT) && !isTypeKeyword(p.cur().text) { break; }
            if !first { ref nameBuf.write("::"); }
            first = false;
            ref nameBuf.write(ref p.nextText());
            if p.at("<") && looksLikeTemplateArgs(p) {
                parseTemplateArgList(ref p, ref ty.templateArgs, ref ty.templateExprArgs);
            }
            if !ref p.eat("::") { break; }
        }
        ty.name = nameBuf.str();
    }

    // Trailing qualifiers (`const`, `*`, `&`, `&&`)
    loop {
        if ref p.eat("const") {
            ty.isConst = true;
        } else if ref p.eat("volatile") {
            continue;
        } else if ref p.eat("*") {
            ty.ptrDepth += 1;
        } else if ref p.eat("&&") {
            ty.isRValueRef = true;
        } else if ref p.eat("&") {
            ty.isRef = true;
        } else {
            break;
        }
    }

    if ty.name == "" { ty.name = "void"; }
    ref p.tree.addType(ty)
}

fn parseParams(ref Parser p) : List<cppast.CppParam> {
    var ps = List<cppast.CppParam>();
    if !ref p.eat("(") { return ps; }
    while !p.eof() && !p.at(")") {
        if ref p.eat("...") {
            ref ps.push(cppast.CppParam { name: "args", isVariadic: true });
            break;
        }
        let tid = parseType(ref p);
        // Handle `void f(void)`
        if ps.len() == 0 && p.tree.types[tid].name == "void" && p.tree.types[tid].ptrDepth == 0 && p.at(")") {
            break;
        }
        var paramName = "";
        if p.atKind(tokens.TK_IDENT) {
            paramName = ref p.nextText();
        }
        // Array parameter `int arr[]` or `int arr[4]`
        if p.at("[") {
            ref p.skipBalanced("[", "]");
        }
        var defExpr = -1;
        if ref p.eat("=") {
            defExpr = parseExprStop(ref p, true);
        }
        ref ps.push(cppast.CppParam { name: paramName, typeId: tid, defaultExpr: defExpr });
        if !ref p.eat(",") { break; }
    }
    ref p.eat(")");
    ps
}

fn parseTemplateHeader(ref Parser p) : List<str> {
    var tps = List<str>();
    if !ref p.eat("template") { return tps; }
    if !ref p.eat("<") { return tps; }
    while !p.eof() && !p.at(">") && !p.at(">>") {
        var depth = 0;
        var paramName = "";
        while !p.eof() {
            let s = p.ptext(p.pos);
            if s == "<" || s == "(" {
                depth += 1;
            } else if s == ">" {
                if depth == 0 { break; }
                depth -= 1;
            } else if s == ">>" && depth == 0 {
                break;
            } else if s == "," && depth == 0 {
                break;
            } else if s == "=" && depth == 0 {
                // Skip default template argument up to `,` or `>`
                ref p.next();
                var d2 = 0;
                while !p.eof() {
                    let s2 = p.ptext(p.pos);
                    if s2 == "<" || s2 == "(" { d2 += 1; } else if s2 == ">" {
                        if d2 == 0 { break; }
                        d2 -= 1;
                    } else if s2 == ">>" && d2 == 0 {
                        break;
                    } else if s2 == "," && d2 == 0 {
                        break;
                    }
                    ref p.next();
                }
                break;
            } else if depth == 0 && p.atKind(tokens.TK_IDENT) {
                paramName = p.cur().text;
            }
            ref p.next();
        }
        if paramName != "" { ref tps.push(paramName); }
        if !ref p.eat(",") { break; }
    }
    eatCloseAngle(ref p);
    tps
}

// looksLikeDeclStart checks whether a statement inside a block starts a local
// variable declaration rather than an expression statement.
fn looksLikeVarDecl(view Parser p) : bool {
    if p.eof() { return false; }
    let t0 = p.cur();
    let s0 = t0.text;
    if s0 == "const" || s0 == "constexpr" || s0 == "static" || s0 == "auto" || s0 == "mutable" { return true; }
    if isBuiltinTypeWord(s0) || s0 == "struct" || s0 == "enum" || s0 == "using" || s0 == "typedef" { return true; }

    // Scan a putative qualified type `ns::Type<...>*&` followed by an identifier.
    var i = p.pos;
    if i < p.toks.len() && p.toks[i].text == "::" { i += 1; }
    if i >= p.toks.len() || p.toks[i].kind != tokens.TK_IDENT { return false; }
    while i < p.toks.len() {
        if p.toks[i].kind != tokens.TK_IDENT { return false; }
        i += 1;
        if i < p.toks.len() && p.toks[i].text == "<" {
            // Check balanced template angle brackets
            var depth = 1;
            var j = i + 1;
            var ok = false;
            while j < p.toks.len() && j - i < 64 {
                let s = p.ptext(j);
                if s == ";" || s == "\{" || s == "\}" { break; }
                if s == "<" { depth += 1; } else if s == ">" {
                    depth -= 1;
                    if depth == 0 {
                        i = j + 1;
                        ok = true;
                        break;
                    }
                } else if s == ">>" {
                    depth -= 2;
                    if depth <= 0 {
                        i = j + 1;
                        ok = true;
                        break;
                    }
                }
                j += 1;
            }
            if !ok { return false; }
        }
        if i < p.toks.len() && p.toks[i].text == "::" {
            i += 1;
            continue;
        }
        break;
    }
    while i < p.toks.len() {
        let s = p.ptext(i);
        if s == "const" || s == "*" || s == "&" || s == "&&" {
            i += 1;
            continue;
        }
        break;
    }
    if i >= p.toks.len() { return false; }
    let nextTok = p.toks[i];
    // `Type varName ...` (and NOT `Type(args)`, `Type{args}`, or `arr[idx]`)
    nextTok.kind == tokens.TK_IDENT
}

fn parseMemberInitList(ref Parser p) : List<cppast.CppInitItem> {
    var items = List<cppast.CppInitItem>();
    if !ref p.eat(":") { return items; }
    while !p.eof() && !p.at("\{") {
        if !p.atKind(tokens.TK_IDENT) { break; }
        let fname = ref p.nextText();
        var args = List<int>();
        if ref p.eat("(") {
            while !p.eof() && !p.at(")") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat(")");
        } else if ref p.eat("\{") {
            while !p.eof() && !p.at("\}") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat("\}");
        }
        ref items.push(cppast.CppInitItem { fieldName: fname, args: args });
        if !ref p.eat(",") { break; }
    }
    items
}

fn parseClassOrStruct(ref Parser p, bool isClass, view str doc, List<str> tps) : int {
    let line = p.cur().line;
    let td = p.typedefName;
    p.typedefName = false;
    ref p.next(); // struct/class/union
    var name = "";
    if p.atKind(tokens.TK_IDENT) {
        name = ref p.nextText();
    }
    // Forward declaration `struct Foo;`
    if ref p.eat(";") {
        return -1;
    }
    var bases = List<str>();
    if ref p.eat(":") {
        while !p.eof() && !p.at("\{") {
            if ref p.eat("public") || ref p.eat("private") || ref p.eat("protected") || ref p.eat("virtual") {
                continue;
            }
            let bt = parseType(ref p);
            ref bases.push(p.tree.types[bt].name);
            if !ref p.eat(",") { break; }
        }
    }
    if !ref p.eat("\{") {
        // Fallback e.g. `struct Foo varName;`
        ref p.recoverToSemiOrBrace();
        return -1;
    }

    var children = List<int>();
    var curPriv = isClass;
    while !p.eof() && !p.at("\}") {
        if ref p.eat("public") {
            ref p.eat(":");
            curPriv = false;
            continue;
        }
        if ref p.eat("private") || ref p.eat("protected") {
            ref p.eat(":");
            curPriv = true;
            continue;
        }
        if ref p.eat(";") { continue; }
        let cd = parseDecl(ref p, name, curPriv);
        if cd >= 0 { ref children.push(cd); }
    }
    ref p.eat("\}");
    // C's `typedef struct tag { ... } Name;`: the type is Name (and tag, when
    // given, an alias of it, for `struct tag` in its own fields)
    if td && p.atKind(tokens.TK_IDENT) {
        let alias = ref p.nextText();
        if name != "" && name != alias {
            let tid = ref p.tree.addType(cppast.CppType { name: alias });
            ref p.tree.addDecl(cppast.CppDecl { kind: cppast.DK_TYPEDEF, name: name, line: line, typeId: tid });
        }
        name = alias;
    }
    if name != "" { ref p.typeNames.set(name, true); }
    // Optional trailing variable name after struct definition `struct { ... } x;`
    if !ref p.eat(";") {
        while !p.eof() && !p.at(";") && !p.at("\}") { ref p.next(); }
        ref p.eat(";");
    }

    ref p.tree.addDecl(cppast.CppDecl {
        kind: isClass ? cppast.DK_CLASS : cppast.DK_STRUCT,
        name: name,
        doc: "{doc}",
        line: line,
        templateParams: tps,
        baseClasses: bases,
        children: children,
    })
}

fn parseEnum(ref Parser p, view str doc) : int {
    let line = p.cur().line;
    let td = p.typedefName;
    p.typedefName = false;
    ref p.next(); // enum
    var isScoped = false;
    if ref p.eat("class") || ref p.eat("struct") { isScoped = true; }
    var name = "";
    if p.atKind(tokens.TK_IDENT) { name = ref p.nextText(); }
    if ref p.eat(":") {
        // Underlying type e.g. `: uint8_t`
        parseType(ref p);
    }
    if ref p.eat(";") { return -1; }
    if !ref p.eat("\{") {
        ref p.recoverToSemiOrBrace();
        return -1;
    }
    var names = List<str>();
    var vals = List<int>();
    while !p.eof() && !p.at("\}") {
        if !p.atKind(tokens.TK_IDENT) {
            ref p.next();
            continue;
        }
        let vname = ref p.nextText();
        var val = -1;
        if ref p.eat("=") {
            val = parseExprStop(ref p, true);
        }
        ref names.push(vname);
        ref vals.push(val);
        if !ref p.eat(",") { break; }
    }
    ref p.eat("\}");
    if td && p.atKind(tokens.TK_IDENT) { name = ref p.nextText(); }
    if name != "" { ref p.typeNames.set(name, true); }
    while !p.eof() && !p.at(";") && !p.at("\}") { ref p.next(); }
    ref p.eat(";");
    ref p.tree.addDecl(cppast.CppDecl {
        kind: cppast.DK_ENUM,
        name: name,
        doc: "{doc}",
        line: line,
        isScopedEnum: isScoped,
        enumNames: names,
        enumVals: vals,
    })
}

fn parseNamespace(ref Parser p, view str doc) : int {
    let line = p.cur().line;
    ref p.next(); // namespace
    var nameBuf = StrBuf.new();
    var isAnon = false;
    if p.at("\{") {
        isAnon = true;
    } else {
        var first = true;
        loop {
            if !p.atKind(tokens.TK_IDENT) { break; }
            if !first { ref nameBuf.write("::"); }
            first = false;
            ref nameBuf.write(ref p.nextText());
            if !ref p.eat("::") { break; }
        }
    }
    if !ref p.eat("\{") {
        ref p.recoverToSemiOrBrace();
        return -1;
    }
    var children = List<int>();
    while !p.eof() && !p.at("\}") {
        if ref p.eat(";") { continue; }
        let cd = parseDecl(ref p, "", isAnon);
        if cd >= 0 { ref children.push(cd); }
    }
    ref p.eat("\}");
    ref p.tree.addDecl(cppast.CppDecl {
        kind: cppast.DK_NAMESPACE,
        name: nameBuf.str(),
        doc: "{doc}",
        line: line,
        isAnonNs: isAnon,
        isPriv: isAnon,
        children: children,
    })
}

fn parseUsingOrTypedef(ref Parser p, view str doc, bool isPriv) : int {
    let line = p.cur().line;
    if ref p.eat("using") {
        if ref p.eat("namespace") {
            var ns = StrBuf.new();
            var first = true;
            while !p.eof() && !p.at(";") {
                if !first && p.cur().text != "::" && p.peek(-1).text != "::" { ref ns.write(" "); }
                first = false;
                ref ns.write(ref p.nextText());
            }
            ref p.eat(";");
            return ref p.tree.addDecl(cppast.CppDecl { kind: cppast.DK_USING_NS, name: ns.str(), line: line });
        }
        if p.atKind(tokens.TK_IDENT) && p.peek(1).text == "=" {
            let alias = ref p.nextText();
            ref p.eat("=");
            let tid = parseType(ref p);
            ref p.eat(";");
            return ref p.tree.addDecl(cppast.CppDecl {
                kind: cppast.DK_USING,
                name: alias,
                doc: "{doc}",
                line: line,
                isPriv: isPriv,
                typeId: tid,
            });
        }
        // `using ns::Sym;`
        let start = p.pos;
        ref p.recoverToSemiOrBrace();
        return ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_RAW,
            line: line,
            rawText: "using {p.joinRange(start, p.pos)}",
        });
    }
    // typedef Type Alias;
    ref p.eat("typedef");
    // C: typedef struct [tag] { ... } Name;  typedef enum [tag] { ... } Name;
    let agg = p.at("struct") || p.at("union");
    if (agg || p.at("enum")) && (p.peek(1).text == "\{" || (p.peek(1).kind == tokens.TK_IDENT && p.peek(2).text == "\{")) {
        p.typedefName = true;
        if agg { return parseClassOrStruct(ref p, false, doc, List<str>()); }
        return parseEnum(ref p, doc);
    }
    let start = p.pos;
    // Detect simple `typedef Old New;` vs complex function pointer typedef
    var toksBeforeSemi = List<tokens.Token>();
    var paren = 0;
    var angle = 0;
    while !p.eof() {
        if p.at(";") && paren == 0 && angle == 0 { break; }
        let t = p.cur();
        let tp = p.ptext(p.pos);
        if tp == "(" { paren += 1; } else if tp == ")" { paren -= 1; } else if tp == "<" { angle += 1; } else if tp == ">" { angle -= 1; }
        ref toksBeforeSemi.push(ref p.next());
    }
    ref p.eat(";");
    if toksBeforeSemi.len() >= 2 && toksBeforeSemi[toksBeforeSemi.len() - 1].kind == tokens.TK_IDENT && toksBeforeSemi[toksBeforeSemi.len() - 2].text != ")" {
        let alias = toksBeforeSemi[toksBeforeSemi.len() - 1].text;
        ref p.typeNames.set(alias, true);
        let saved = p.pos;
        p.pos = start;
        let tid = parseType(ref p);
        p.pos = saved;
        return ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_TYPEDEF,
            name: alias,
            doc: "{doc}",
            line: line,
            isPriv: isPriv,
            typeId: tid,
        });
    }
    ref p.tree.addDecl(cppast.CppDecl {
        kind: cppast.DK_RAW,
        line: line,
        rawText: "typedef {p.joinRange(start, p.pos)}",
    })
}

fn parseDecl(ref Parser p, view str className, bool defaultPriv) : int {
    if p.eof() { return -1; }
    while ref p.eat(";") { }
    if p.eof() || p.at("\}") { return -1; }

    let startPos = p.pos;
    let doc = p.cur().doc;
    let line = p.cur().line;

    var tps = List<str>();
    if p.at("template") {
        tps = parseTemplateHeader(ref p);
        if p.eof() { return -1; }
    }

    if p.at("namespace") { return parseNamespace(ref p, doc); }
    if p.at("using") || p.at("typedef") { return parseUsingOrTypedef(ref p, doc, defaultPriv); }
    if p.at("static_assert") {
        ref p.recoverToSemiOrBrace();
        return -1;
    }

    var isStatic = false;
    var isConst = false;
    var isConstexpr = false;
    var isVirtual = false;
    var isInline = false;
    var isFriend = false;
    var isExplicit = false;

    while !p.eof() {
        let s = p.ptext(p.pos);
        if s == "static" { isStatic = true; ref p.next(); } else if s == "constexpr" || s == "consteval" || s == "constinit" { isConstexpr = true; isConst = true; ref p.next(); } else if s == "virtual" { isVirtual = true; ref p.next(); } else if s == "inline" { isInline = true; ref p.next(); } else if s == "friend" { isFriend = true; ref p.next(); } else if s == "explicit" { isExplicit = true; ref p.next(); } else if s == "extern" {
            ref p.next();
            if p.atKind(tokens.TK_STR) {
                // `extern "C" { ... }` or `extern "C" fn`
                ref p.next();
                if ref p.eat("\{") {
                    var children = List<int>();
                    while !p.eof() && !p.at("\}") {
                        let d = parseDecl(ref p, className, defaultPriv);
                        if d >= 0 { ref children.push(d); }
                    }
                    ref p.eat("\}");
                    return ref p.tree.addDecl(cppast.CppDecl { kind: cppast.DK_NAMESPACE, name: "", line: line, children: children });
                }
            }
        } else {
            break;
        }
    }
    let _ = isExplicit;

    if (p.at("struct") || p.at("class")) && (p.peek(1).text == "\{" || p.peek(2).text == "\{" || p.peek(2).text == ":" || p.peek(2).text == ";" || (p.peek(1).kind == tokens.TK_IDENT && p.peek(2).text == "\{")) {
        return parseClassOrStruct(ref p, p.at("class"), doc, tps);
    }
    if p.at("enum") && (p.peek(1).text == "class" || p.peek(1).text == "struct" || p.peek(1).text == "\{" || p.peek(2).text == "\{" || p.peek(2).text == ":" || p.peek(2).text == ";") {
        return parseEnum(ref p, doc);
    }

    // Inline destructor `~ClassName()` or out-of-line `ClassName::~ClassName()`
    if p.at("~") || (className != "" && p.at(className) && p.peek(1).text == "(") {
        let isDtor = ref p.eat("~");
        let fnName = ref p.nextText();
        let params = parseParams(ref p);
        while ref p.eat("noexcept") || ref p.eat("override") || ref p.eat("final") {
            if p.at("(") { ref p.skipBalanced("(", ")"); }
        }
        var inits = List<cppast.CppInitItem>();
        if !isDtor && p.at(":") { inits = parseMemberInitList(ref p); }
        var isDef = false;
        var isDel = false;
        var body = -1;
        if ref p.eat("=") {
            if ref p.eat("default") { isDef = true; } else if ref p.eat("delete") { isDel = true; }
            ref p.eat(";");
        } else if p.at("\{") {
            body = parseBlock(ref p);
        } else {
            ref p.eat(";");
        }
        return ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_FUNC,
            name: isDtor ? "~{fnName}" : fnName,
            doc: "{doc}",
            line: line,
            isPriv: defaultPriv,
            isVirtual: isVirtual,
            isCtor: !isDtor,
            isDtor: isDtor,
            isDefaulted: isDef,
            isDeleted: isDel,
            params: params,
            inits: inits,
            bodyStmt: body,
            templateParams: tps,
        });
    }

    // Parse return/variable type
    let retTid = parseType(ref p);

    // Check for out-of-line constructor `Foo::Foo(...)` or destructor `Foo::~Foo(...)`
    // where `parseType` consumed `Foo` and stopped at `(` or `~`.
    let parsedTypeName = p.tree.types[retTid].name;
    if parsedTypeName.contains("::") && (p.at("(") || p.at("~")) {
        let lastSep = parsedTypeName.rfind("::");
        var owner = parsedTypeName;
        var memName = parsedTypeName;
        var isDtor = false;
        if lastSep != null {
            owner = parsedTypeName.sub(0, lastSep);
            memName = parsedTypeName.sub(lastSep + 2, parsedTypeName.len());
        }
        if ref p.eat("~") {
            isDtor = true;
            memName = "~{ref p.nextText()}";
        }
        let params = parseParams(ref p);
        while ref p.eat("noexcept") { if p.at("(") { ref p.skipBalanced("(", ")"); } }
        var inits = List<cppast.CppInitItem>();
        if !isDtor && p.at(":") { inits = parseMemberInitList(ref p); }
        var isDef = false;
        var isDel = false;
        var body = -1;
        if ref p.eat("=") {
            if ref p.eat("default") { isDef = true; } else if ref p.eat("delete") { isDel = true; }
            ref p.eat(";");
        } else if p.at("\{") {
            body = parseBlock(ref p);
        } else {
            ref p.eat(";");
        }
        return ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_FUNC,
            name: memName,
            ownerClass: owner,
            doc: "{doc}",
            line: line,
            isCtor: !isDtor,
            isDtor: isDtor,
            isDefaulted: isDef,
            isDeleted: isDel,
            params: params,
            inits: inits,
            bodyStmt: body,
            templateParams: tps,
        });
    }

    // Parse declarator name (possibly `Owner::Method` or `operator+`)
    var ownerClass = "";
    var declName = "";
    var isOp = false;
    var opSym = "";

    if ref p.eat("operator") {
        isOp = true;
        opSym = readOperatorSymbol(ref p);
        declName = "operator{opSym}";
    } else if p.atKind(tokens.TK_IDENT) {
        var qparts = List<str>();
        ref qparts.push(ref p.nextText());
        ref skipOwnerTemplateArgs(ref p);
        while ref p.eat("::") {
            if ref p.eat("operator") {
                isOp = true;
                opSym = readOperatorSymbol(ref p);
                ownerClass = qparts.join("::");
                declName = "operator{opSym}";
                break;
            }
            if ref p.eat("~") {
                ownerClass = qparts.join("::");
                declName = "~{ref p.nextText()}";
                break;
            }
            if p.atKind(tokens.TK_IDENT) {
                ref qparts.push(ref p.nextText());
                ref skipOwnerTemplateArgs(ref p);
            } else {
                break;
            }
        }
        if declName == "" {
            if qparts.len() > 1 {
                declName = qparts[qparts.len() - 1];
                var o = List<str>();
                for i in 0..qparts.len() - 1 { ref o.push(qparts[i]); }
                ownerClass = o.join("::");
            } else {
                declName = qparts[0];
            }
        }
    } else {
        // Fallback recovery if unexpected token
        ref p.recoverToSemiOrBrace();
        let raw = p.joinRange(startPos, p.pos);
        ref p.note(line, "unparsed declaration: {raw}");
        return ref p.tree.addDecl(cppast.CppDecl { kind: cppast.DK_RAW, line: line, rawText: raw });
    }

    // Function declaration / definition
    if p.at("(") {
        let params = parseParams(ref p);
        var fnConst = false;
        var isOverride = false;
        loop {
            if ref p.eat("const") { fnConst = true; } else if ref p.eat("noexcept") { if p.at("(") { ref p.skipBalanced("(", ")"); } } else if ref p.eat("override") { isOverride = true; } else if ref p.eat("final") { continue; } else { break; }
        }
        var actualRet = retTid;
        if ref p.eat("->") {
            actualRet = parseType(ref p);
        }
        var isPure = false;
        var isDef = false;
        var isDel = false;
        var body = -1;
        if ref p.eat("=") {
            if ref p.eat("0") { isPure = true; } else if ref p.eat("default") { isDef = true; } else if ref p.eat("delete") { isDel = true; }
            ref p.eat(";");
        } else if p.at("\{") {
            body = parseBlock(ref p);
        } else {
            ref p.eat(";");
        }
        return ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_FUNC,
            name: declName,
            ownerClass: ownerClass,
            doc: "{doc}",
            line: line,
            isPriv: defaultPriv,
            isStatic: isStatic,
            isConst: fnConst,
            isConstexpr: isConstexpr,
            isVirtual: isVirtual,
            isPureVirtual: isPure,
            isOverride: isOverride,
            isInline: isInline,
            isFriend: isFriend,
            isDefaulted: isDef,
            isDeleted: isDel,
            isOperator: isOp,
            opSym: opSym,
            retTypeId: actualRet,
            params: params,
            bodyStmt: body,
            templateParams: tps,
        });
    }

    // Variable / field declaration (supports comma-separated declarators `float r = 1.0f, g = 1.0f;`)
    var firstVar = -1;
    loop {
        if p.at("[") {
            // Fixed array size `int arr[16]`
            let startArr = p.pos + 1;
            ref p.skipBalanced("[", "]");
            let sz = p.joinRange(startArr, p.pos - 1);
            var tCopy = p.tree.types[retTid];
            tCopy.arraySize = sz;
            let arrTid = ref p.tree.addType(tCopy);
            // Parse optional init
            var initE = -1;
            if ref p.eat("=") {
                initE = p.at("\{") ? parseInitList(ref p) : parseExprStop(ref p, true);
            } else if p.at("\{") {
                initE = parseInitList(ref p);
            }
            let vd = ref p.tree.addDecl(cppast.CppDecl {
                kind: cppast.DK_VAR,
                name: declName,
                ownerClass: ownerClass,
                doc: "{doc}",
                line: line,
                isPriv: defaultPriv,
                isStatic: isStatic,
                isConst: isConst || p.tree.types[retTid].isConst,
                isConstexpr: isConstexpr,
                typeId: arrTid,
                initExpr: initE,
            });
            if firstVar < 0 { firstVar = vd; }
            break;
        }
        // Optional bitfield `: 4`
        if ref p.eat(":") {
            parseExprStop(ref p, true);
        }
        var initE = -1;
        if ref p.eat("=") {
            // C's `T a[3] = { ... };`, `T s = { .f = 1 };`
            initE = p.at("\{") ? parseInitList(ref p) : parseExprStop(ref p, true);
        } else if p.at("\{") {
            initE = parseInitList(ref p);
        }
        let vd = ref p.tree.addDecl(cppast.CppDecl {
            kind: cppast.DK_VAR,
            name: declName,
            ownerClass: ownerClass,
            doc: "{doc}",
            line: line,
            isPriv: defaultPriv,
            isStatic: isStatic,
            isConst: isConst || p.tree.types[retTid].isConst,
            isConstexpr: isConstexpr,
            typeId: retTid,
            initExpr: initE,
        });
        if firstVar < 0 { firstVar = vd; }
        if !ref p.eat(",") { break; }
        if p.atKind(tokens.TK_IDENT) {
            declName = ref p.nextText();
        } else {
            break;
        }
    }
    ref p.eat(";");
    firstVar
}

fn readOperatorSymbol(ref Parser p) : str {
    if ref p.eat("(") {
        ref p.eat(")");
        return "()";
    }
    if ref p.eat("[") {
        ref p.eat("]");
        return "[]";
    }
    if p.eof() { return ""; }
    ref p.nextText()
}

fn parseBlock(ref Parser p) : int {
    let line = p.cur().line;
    if !ref p.eat("\{") {
        return parseStmt(ref p);
    }
    var stmts = List<int>();
    while !p.eof() && !p.at("\}") {
        let s = parseStmt(ref p);
        if s >= 0 { ref stmts.push(s); }
    }
    ref p.eat("\}");
    ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_BLOCK, line: line, isFlat: true, stmts: stmts })
}

fn parseVarStmt(ref Parser p, bool requireSemi) : int {
    let line = p.cur().line;
    var isStatic = false;
    var isConst = false;
    while !p.eof() {
        if ref p.eat("static") { isStatic = true; } else if ref p.eat("constexpr") { isConst = true; } else { break; }
    }
    let tid = parseType(ref p);
    let ty = p.tree.types[tid];
    isConst = isConst || ty.isConst;

    // Structured binding `auto [a, b] = expr;`
    if ref p.eat("[") {
        var names = List<str>();
        while !p.eof() && !p.at("]") {
            if p.atKind(tokens.TK_IDENT) { ref names.push(ref p.nextText()); }
            if !ref p.eat(",") { break; }
        }
        ref p.eat("]");
        var initE = -1;
        if ref p.eat("=") { initE = parseExprStop(ref p, false); }
        if requireSemi { ref p.eat(";"); }
        return ref p.tree.addStmt(cppast.CppStmt {
            kind: cppast.SK_VAR,
            line: line,
            varNames: names,
            varType: tid,
            isConst: isConst,
            isStatic: isStatic,
            isRef: ty.isRef,
            expr: initE,
        });
    }

    var stmts = List<int>();
    loop {
        if !p.atKind(tokens.TK_IDENT) { break; }
        let vname = ref p.nextText();
        var vTid = tid;
        if p.at("[") {
            let startArr = p.pos + 1;
            ref p.skipBalanced("[", "]");
            var tc = ty;
            tc.arraySize = p.joinRange(startArr, p.pos - 1);
            vTid = ref p.tree.addType(tc);
        }
        var initE = -1;
        if ref p.eat("=") {
            // C's `T a[3] = { ... };`, `T s = { .f = 1 };`
            initE = p.at("\{") ? parseInitList(ref p) : parseExprStop(ref p, true);
        } else if p.at("\{") {
            initE = parseInitList(ref p);
        } else if p.at("(") {
            // Direct constructor call `Foo x(a, b);`
            ref p.next();
            var args = List<int>();
            while !p.eof() && !p.at(")") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat(")");
            let callee = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_IDENT, line: line, text: p.tree.types[vTid].name });
            initE = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_CALL, line: line, lhs: callee, args: args });
        }
        let s = ref p.tree.addStmt(cppast.CppStmt {
            kind: cppast.SK_VAR,
            line: line,
            varName: vname,
            varType: vTid,
            isConst: isConst,
            isStatic: isStatic,
            isRef: ty.isRef,
            expr: initE,
        });
        ref stmts.push(s);
        if !ref p.eat(",") { break; }
    }
    if requireSemi { ref p.eat(";"); }
    if stmts.len() == 1 { return stmts[0]; }
    if stmts.len() == 0 {
        ref p.recoverToSemiOrBrace();
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_EMPTY, line: line });
    }
    ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_BLOCK, line: line, isFlat: true, stmts: stmts })
}

fn parseStmt(ref Parser p) : int {
    if p.eof() { return -1; }
    let line = p.cur().line;
    if ref p.eat(";") { return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_EMPTY, line: line }); }
    if p.at("\{") { return parseBlock(ref p); }
    if ref p.eat("break") {
        ref p.eat(";");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_BREAK, line: line });
    }
    if ref p.eat("continue") {
        ref p.eat(";");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_CONTINUE, line: line });
    }
    if ref p.eat("return") {
        var e = -1;
        if !p.at(";") { e = parseExprStop(ref p, false); }
        ref p.eat(";");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_RETURN, line: line, expr: e });
    }
    if ref p.eat("throw") {
        var e = -1;
        if !p.at(";") { e = parseExprStop(ref p, false); }
        ref p.eat(";");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_THROW, line: line, expr: e });
    }
    if ref p.eat("if") {
        ref p.eat("constexpr");
        ref p.eat("(");
        var initS = -1;
        // Check for C++17 `if (init; cond)`
        var hasSemi = false;
        var k = p.pos;
        var paren = 0;
        while k < p.toks.len() {
            let s = p.ptext(k);
            if s == "(" { paren += 1; } else if s == ")" {
                if paren == 0 { break; }
                paren -= 1;
            } else if s == ";" && paren == 0 {
                hasSemi = true;
                break;
            }
            k += 1;
        }
        if hasSemi {
            initS = looksLikeVarDecl(p) ? parseVarStmt(ref p, true) : parseExprStmt(ref p);
        }
        let cond = parseExprStop(ref p, false);
        ref p.eat(")");
        let thenS = parseStmt(ref p);
        var elseS = -1;
        if ref p.eat("else") { elseS = parseStmt(ref p); }
        return ref p.tree.addStmt(cppast.CppStmt {
            kind: cppast.SK_IF,
            line: line,
            initStmt: initS,
            cond: cond,
            thenStmt: thenS,
            elseStmt: elseS,
        });
    }
    if ref p.eat("while") {
        ref p.eat("(");
        let cond = parseExprStop(ref p, false);
        ref p.eat(")");
        let body = parseStmt(ref p);
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_WHILE, line: line, cond: cond, bodyStmt: body });
    }
    if ref p.eat("do") {
        let body = parseStmt(ref p);
        ref p.eat("while");
        ref p.eat("(");
        let cond = parseExprStop(ref p, false);
        ref p.eat(")");
        ref p.eat(";");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_DOWHILE, line: line, cond: cond, bodyStmt: body });
    }
    if ref p.eat("for") {
        ref p.eat("(");
        // Check whether this is range-based `for (decl : range)` by scanning top-level `:` vs `;`.
        var isRange = false;
        var k = p.pos;
        var paren = 0;
        var tern = 0;  // open `?`: their `:` is not the range-for colon
        while k < p.toks.len() {
            let s = p.ptext(k);
            if s == "(" { paren += 1; } else if s == ")" {
                if paren == 0 { break; }
                paren -= 1;
            } else if s == ";" && paren == 0 {
                break;
            } else if s == "?" && paren == 0 {
                tern += 1;
            } else if s == ":" && paren == 0 && tern > 0 {
                tern -= 1;
            } else if s == ":" && paren == 0 {
                isRange = true;
                break;
            }
            k += 1;
        }
        if isRange {
            let declS = parseVarStmt(ref p, false);
            ref p.eat(":");
            let rangeE = parseExprStop(ref p, false);
            ref p.eat(")");
            let body = parseStmt(ref p);
            return ref p.tree.addStmt(cppast.CppStmt {
                kind: cppast.SK_RANGE_FOR,
                line: line,
                initStmt: declS,
                expr: rangeE,
                bodyStmt: body,
            });
        }
        var initS = -1;
        if !ref p.eat(";") {
            if looksLikeVarDecl(p) {
                initS = parseVarStmt(ref p, true);
            } else {
                let ie = parseExprStop(ref p, false);
                ref p.eat(";");
                initS = ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_EXPR, line: line, expr: ie });
            }
        }
        var condE = -1;
        if !ref p.eat(";") {
            condE = parseExprStop(ref p, false);
            ref p.eat(";");
        }
        var stepE = -1;
        if !p.at(")") {
            stepE = parseExprStop(ref p, false);
        }
        ref p.eat(")");
        let body = parseStmt(ref p);
        return ref p.tree.addStmt(cppast.CppStmt {
            kind: cppast.SK_FOR,
            line: line,
            initStmt: initS,
            cond: condE,
            step: stepE,
            bodyStmt: body,
        });
    }
    if ref p.eat("switch") {
        ref p.eat("(");
        let sel = parseExprStop(ref p, false);
        ref p.eat(")");
        ref p.eat("\{");
        var cases = List<cppast.CppSwitchCase>();
        while !p.eof() && !p.at("\}") {
            var sc = cppast.CppSwitchCase {};
            while p.at("case") || p.at("default") {
                if ref p.eat("case") {
                    ref sc.values.push(parseExprStop(ref p, false));
                    ref p.eat(":");
                } else if ref p.eat("default") {
                    sc.isDefault = true;
                    ref p.eat(":");
                }
            }
            if sc.values.len() == 0 && !sc.isDefault {
                // Stranded statement before first case
                let s = parseStmt(ref p);
                if s >= 0 { ref sc.stmts.push(s); }
                ref cases.push(sc);
                continue;
            }
            while !p.eof() && !p.at("\}") && !p.at("case") && !p.at("default") {
                let s = parseStmt(ref p);
                if s >= 0 { ref sc.stmts.push(s); }
            }
            ref cases.push(sc);
        }
        ref p.eat("\}");
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_SWITCH, line: line, expr: sel, cases: cases });
    }
    if ref p.eat("try") {
        let body = parseBlock(ref p);
        var catchBody = -1;
        var catchParam = "";
        while ref p.eat("catch") {
            let startP = p.pos;
            ref p.skipBalanced("(", ")");
            catchParam = p.joinRange(startP, p.pos);
            let cb = parseBlock(ref p);
            if catchBody < 0 { catchBody = cb; }
        }
        return ref p.tree.addStmt(cppast.CppStmt {
            kind: cppast.SK_TRY,
            line: line,
            bodyStmt: body,
            catchBody: catchBody,
            catchParam: catchParam,
        });
    }

    if p.at("using") || p.at("typedef") {
        ref p.recoverToSemiOrBrace();
        return ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_EMPTY, line: line });
    }

    if looksLikeVarDecl(p) {
        return parseVarStmt(ref p, true);
    }
    parseExprStmt(ref p)
}

fn parseExprStmt(ref Parser p) : int {
    let line = p.cur().line;
    let e = parseExprStop(ref p, false);
    if !ref p.eat(";") {
        ref p.recoverToSemiOrBrace();
    }
    ref p.tree.addStmt(cppast.CppStmt { kind: cppast.SK_EXPR, line: line, expr: e })
}

// ------------------------------------------------------------ Expressions

fn parseExprStop(ref Parser p, bool stopOnComma) : int {
    var lhs = parseAssignExpr(ref p);
    if !stopOnComma {
        while ref p.eat(",") {
            let line = p.cur().line;
            let rhs = parseAssignExpr(ref p);
            lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: ",", lhs: lhs, rhs: rhs });
        }
    }
    lhs
}

fn isAssignOp(view str s) : bool {
    s == "=" || s == "+=" || s == "-=" || s == "*=" || s == "/=" || s == "%=" ||
        s == "&=" || s == "|=" || s == "^=" || s == "<<=" || s == ">>="
}

fn parseAssignExpr(ref Parser p) : int {
    let lhs = parseTernaryExpr(ref p);
    if !p.eof() && isAssignOp(p.cur().text) {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseAssignExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseTernaryExpr(ref Parser p) : int {
    let cond = parseLogOrExpr(ref p);
    if ref p.eat("?") {
        let line = p.cur().line;
        let thenE = parseExprStop(ref p, false);
        ref p.eat(":");
        let elseE = parseTernaryExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_TERNARY, line: line, cond: cond, lhs: thenE, rhs: elseE });
    }
    cond
}

fn parseLogOrExpr(ref Parser p) : int {
    var lhs = parseLogAndExpr(ref p);
    while ref p.eat("||") {
        let line = p.cur().line;
        let rhs = parseLogAndExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: "||", lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseLogAndExpr(ref Parser p) : int {
    var lhs = parseBitOrExpr(ref p);
    while ref p.eat("&&") {
        let line = p.cur().line;
        let rhs = parseBitOrExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: "&&", lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseBitOrExpr(ref Parser p) : int {
    var lhs = parseBitXorExpr(ref p);
    while ref p.eat("|") {
        let line = p.cur().line;
        let rhs = parseBitXorExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: "|", lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseBitXorExpr(ref Parser p) : int {
    var lhs = parseBitAndExpr(ref p);
    while ref p.eat("^") {
        let line = p.cur().line;
        let rhs = parseBitAndExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: "^", lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseBitAndExpr(ref Parser p) : int {
    var lhs = parseEqExpr(ref p);
    while ref p.eat("&") {
        let line = p.cur().line;
        let rhs = parseEqExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: "&", lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseEqExpr(ref Parser p) : int {
    var lhs = parseRelExpr(ref p);
    while p.at("==") || p.at("!=") {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseRelExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseRelExpr(ref Parser p) : int {
    var lhs = parseShiftExpr(ref p);
    while p.at("<") || p.at(">") || p.at("<=") || p.at(">=") || p.at("<=>") {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseShiftExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseShiftExpr(ref Parser p) : int {
    var lhs = parseAddExpr(ref p);
    while p.at("<<") || p.at(">>") {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseAddExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseAddExpr(ref Parser p) : int {
    var lhs = parseMulExpr(ref p);
    while p.at("+") || p.at("-") {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseMulExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn parseMulExpr(ref Parser p) : int {
    var lhs = parseUnaryExpr(ref p);
    while p.at("*") || p.at("/") || p.at("%") {
        let line = p.cur().line;
        let op = ref p.nextText();
        let rhs = parseUnaryExpr(ref p);
        lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BINARY, line: line, op: op, lhs: lhs, rhs: rhs });
    }
    lhs
}

fn looksLikeCStyleCast(view Parser p) : bool {
    if !p.at("(") { return false; }
    var i = p.pos + 1;
    if i >= p.toks.len() { return false; }
    // ( [const] [struct|union|enum] Name [const|*]... )
    var known = false;
    while i < p.toks.len() && (p.toks[i].text == "const" || p.toks[i].text == "volatile") { i += 1; known = true; }
    if i < p.toks.len() && (p.toks[i].text == "struct" || p.toks[i].text == "union" || p.toks[i].text == "enum") { i += 1; known = true; }
    if i >= p.toks.len() { return false; }
    let name = p.toks[i].text;
    if p.toks[i].kind != tokens.TK_IDENT && !isBuiltinTypeWord(name) && !isTypeKeyword(name) { return false; }
    if isBuiltinTypeWord(name) || isTypeKeyword(name) {
        // `unsigned long`, `long long`: the words of one type
        while i + 1 < p.toks.len() && isBuiltinTypeWord(p.toks[i + 1].text) { i += 1; }
        known = true;
    } else if name.endsWith("_t") || p.typeNames.has(name) {
        known = true;
    }
    i += 1;
    // C++ template arguments and qualified names: (Foo<int>), (ns::T)
    var depth = 1;
    var stars = false;
    while i < p.toks.len() && depth > 0 {
        let t = p.ptext(i);
        if t == "(" { depth += 1; } else if t == ")" { depth -= 1; } else if t == "*" { stars = true; } else if t == "<" || t == "::" { known = true; }
        else if stars && p.toks[i].kind == tokens.TK_IDENT && t != "const" && t != "volatile" { return false; }  // (a * b): an expression
        else if t != "const" && t != "volatile" && t != ">" && p.toks[i].kind != tokens.TK_IDENT && !isBuiltinTypeWord(t) { return false; }
        i += 1;
    }
    if depth != 0 || i >= p.toks.len() || !(known || stars) { return false; }
    let nx = p.toks[i];
    nx.kind == tokens.TK_IDENT || nx.kind == tokens.TK_INT || nx.kind == tokens.TK_FLOAT || nx.kind == tokens.TK_STR ||
        nx.kind == tokens.TK_CHAR || nx.text == "(" || nx.text == "-" || nx.text == "!" || nx.text == "~" ||
        nx.text == "&" || nx.text == "\{" || (nx.text == "*" && stars) || (nx.text == "*" && known)
}

fn parseUnaryExpr(ref Parser p) : int {
    let line = p.cur().line;
    if p.at("++") || p.at("--") || p.at("+") || p.at("-") || p.at("!") || p.at("~") || p.at("*") || p.at("&") {
        let op = ref p.nextText();
        let rhs = parseUnaryExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_UNARY, line: line, op: op, rhs: rhs });
    }
    if ref p.eat("sizeof") {
        if ref p.eat("(") {
            let start = p.pos;
            var depth = 1;
            while !p.eof() && depth > 0 {
                if p.at("(") { depth += 1; } else if p.at(")") {
                    depth -= 1;
                    if depth == 0 { break; }
                }
                ref p.next();
            }
            // `sizeof(b->buf)`, `sizeof(arr[0])`, `sizeof x_var`: an expression, not a type
            var isExpr = false;
            for i in start..p.pos {
                let tt = p.toks[i].text;
                if tt == "." || tt == "->" || tt == "[" { isExpr = true; }
            }
            if !isExpr && p.pos == start + 1 && p.toks[start].kind == tokens.TK_IDENT {
                let nm = p.toks[start].text;
                // a lower-case name that no typedef declared is a variable
                if !p.typeNames.has(nm) && !nm.endsWith("_t") && nm.sub(0, 1) != nm.sub(0, 1).toUpper() {
                    isExpr = true;
                }
            }
            if isExpr {
                let end = p.pos;
                p.pos = start;
                let ex = parseAssignExpr(ref p);
                p.pos = end;
                ref p.eat(")");
                return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_SIZEOF, line: line, rhs: ex });
            }
            let txt = p.joinRange(start, p.pos);
            ref p.eat(")");
            return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_SIZEOF, line: line, text: txt });
        }
        let e = parseUnaryExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_SIZEOF, line: line, rhs: e });
    }
    if ref p.eat("new") {
        let tid = parseType(ref p);
        var args = List<int>();
        if ref p.eat("(") {
            while !p.eof() && !p.at(")") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat(")");
        } else if ref p.eat("\{") {
            while !p.eof() && !p.at("\}") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat("\}");
        }
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_NEW, line: line, typeId: tid, args: args });
    }
    if ref p.eat("delete") {
        if ref p.eat("[") { ref p.eat("]"); }
        let e = parseUnaryExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_DELETE, line: line, rhs: e });
    }
    if looksLikeCStyleCast(p) {
        ref p.eat("(");
        let tid = parseType(ref p);
        ref p.eat(")");
        let rhs = parseUnaryExpr(ref p);
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_CAST, line: line, typeId: tid, rhs: rhs });
    }
    parsePostfixExpr(ref p)
}

fn parsePostfixExpr(ref Parser p) : int {
    var lhs = parsePrimaryExpr(ref p);
    loop {
        let line = p.cur().line;
        if ref p.eat("(") {
            var args = List<int>();
            while !p.eof() && !p.at(")") {
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat(")");
            lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_CALL, line: line, lhs: lhs, args: args });
        } else if ref p.eat("\{") {
            // Brace uniform init call e.g. `glm::vec3{0.0f}` or `Variant{t, v}`
            var args = List<int>();
            var fnames = List<str>();
            while !p.eof() && !p.at("\}") {
                if ref p.eat(".") && p.atKind(tokens.TK_IDENT) && p.peek(1).text == "=" {
                    ref fnames.push(ref p.nextText());
                    ref p.eat("=");
                } else {
                    ref fnames.push("");
                }
                ref args.push(parseExprStop(ref p, true));
                if !ref p.eat(",") { break; }
            }
            ref p.eat("\}");
            lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_INIT_LIST, line: line, lhs: lhs, args: args, fieldNames: fnames });
        } else if ref p.eat("[") {
            let idx = parseExprStop(ref p, false);
            ref p.eat("]");
            lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_INDEX, line: line, lhs: lhs, rhs: idx });
        } else if p.at(".") || p.at("->") {
            let isArrow = ref p.nextText() == "->";
            var mem = "";
            if ref p.eat("template") { }
            if p.atKind(tokens.TK_IDENT) || isCppFieldKeyword(p.cur().text) {
                mem = ref p.nextText();
            }
            var targs = List<int>();
            var texps = List<str>();
            if p.at("<") && looksLikeTemplateArgs(p) {
                parseTemplateArgList(ref p, ref targs, ref texps);
            }
            lhs = ref p.tree.addExpr(cppast.CppExpr {
                kind: cppast.EK_MEMBER,
                line: line,
                lhs: lhs,
                text: mem,
                isArrow: isArrow,
                templateArgs: targs,
            });
        } else if p.at("++") || p.at("--") {
            let op = ref p.nextText();
            lhs = ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_UNARY, line: line, op: op, lhs: lhs, isPostfix: true });
        } else {
            break;
        }
    }
    lhs
}

fn isCppFieldKeyword(view str s) : bool {
    s == "default" || s == "delete" || s == "operator"
}

fn parseInitList(ref Parser p) : int {
    let line = p.cur().line;
    ref p.eat("\{");
    var args = List<int>();
    var fnames = List<str>();
    while !p.eof() && !p.at("\}") {
        if ref p.eat(".") && p.atKind(tokens.TK_IDENT) && p.peek(1).text == "=" {
            ref fnames.push(ref p.nextText());
            ref p.eat("=");
        } else {
            ref fnames.push("");
        }
        ref args.push(parseExprStop(ref p, true));
        if !ref p.eat(",") { break; }
    }
    ref p.eat("\}");
    ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_INIT_LIST, line: line, args: args, fieldNames: fnames })
}

fn looksLikeLambda(view Parser p) : bool {
    if !p.at("[") { return false; }
    var i = p.pos + 1;
    var depth = 1;
    while i < p.toks.len() && depth > 0 {
        if p.ptext(i) == "[" { depth += 1; } else if p.ptext(i) == "]" { depth -= 1; }
        i += 1;
    }
    if depth != 0 || i >= p.toks.len() { return false; }
    let nx = p.toks[i].text;
    nx == "(" || nx == "\{" || nx == "mutable" || nx == "->"
}

fn parseLambda(ref Parser p) : int {
    let line = p.cur().line;
    ref p.skipBalanced("[", "]");
    var params = List<cppast.CppParam>();
    if p.at("(") { params = parseParams(ref p); }
    while ref p.eat("mutable") || ref p.eat("constexpr") || ref p.eat("noexcept") {
        if p.at("(") { ref p.skipBalanced("(", ")"); }
    }
    var retTid = -1;
    if ref p.eat("->") { retTid = parseType(ref p); }
    let body = parseBlock(ref p);
    ref p.tree.addExpr(cppast.CppExpr {
        kind: cppast.EK_LAMBDA,
        line: line,
        lambdaParams: params,
        lambdaRet: retTid,
        lambdaBody: body,
    })
}

fn parsePrimaryExpr(ref Parser p) : int {
    if p.eof() { return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_RAW, line: 1, text: "" }); }
    let t = p.cur();
    let line = t.line;

    if t.kind == tokens.TK_INT {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_INT, line: line, text: t.text });
    }
    if t.kind == tokens.TK_FLOAT {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_FLOAT, line: line, text: t.text });
    }
    if t.kind == tokens.TK_STR {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_STR, line: line, text: t.text });
    }
    if t.kind == tokens.TK_RAW_STR {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_RAW_STR, line: line, text: t.text });
    }
    if t.kind == tokens.TK_CHAR {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_CHAR, line: line, text: t.text });
    }
    if t.text == "true" || t.text == "false" {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_BOOL, line: line, text: t.text });
    }
    // a braced list where a value goes: C's compound literal `(T){ ... }`
    // (the cast gives its type) or an initializer
    if t.text == "\{" { return parseInitList(ref p); }
    if t.text == "nullptr" || t.text == "NULL" {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_NULL, line: line, text: "null" });
    }
    if t.text == "this" {
        ref p.next();
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_THIS, line: line, text: "self" });
    }
    if t.text == "\{" {
        return parseInitList(ref p);
    }
    if t.text == "[" && looksLikeLambda(p) {
        return parseLambda(ref p);
    }
    if ref p.eat("(") {
        let e = parseExprStop(ref p, false);
        ref p.eat(")");
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_PAREN, line: line, rhs: e });
    }
    if isCastKeyword(t.text) {
        ref p.next();
        ref p.eat("<");
        let tid = parseType(ref p);
        eatCloseAngle(ref p);
        ref p.eat("(");
        let e = parseExprStop(ref p, false);
        ref p.eat(")");
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_CAST, line: line, typeId: tid, rhs: e });
    }
    if isBuiltinTypeWord(t.text) {
        let tid = parseType(ref p);
        let nm = p.tree.types[tid].name;
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_IDENT, line: line, text: nm });
    }
    if t.kind == tokens.TK_IDENT || t.text == "::" {
        var nameBuf = StrBuf.new();
        if ref p.eat("::") { ref nameBuf.write("::"); }
        var first = true;
        var targs = List<int>();
        loop {
            if !p.atKind(tokens.TK_IDENT) && !isTypeKeyword(p.cur().text) { break; }
            if !first { ref nameBuf.write("::"); }
            first = false;
            ref nameBuf.write(ref p.nextText());
            if p.at("<") && looksLikeTemplateArgs(p) {
                var texps = List<str>();
                parseTemplateArgList(ref p, ref targs, ref texps);
            }
            if !ref p.eat("::") { break; }
        }
        return ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_IDENT, line: line, text: nameBuf.str(), templateArgs: targs });
    }

    let tok = ref p.next();
    ref p.tree.addExpr(cppast.CppExpr { kind: cppast.EK_RAW, line: line, text: tok.text })
}

// promoteSimpleMacros turns simple `#define NAME VALUE` object-like macros
// into DK_MACRO_CONST declarations (skipping include guards and empty macros).
fn promoteSimpleMacros(ref Parser p, view List<tokens.MacroDef> macros) {
    for m in macros {
        if m.isFuncLike || m.body == "" { continue; }
        // Only promote literal numbers, strings, or simple expressions without `#`
        if m.body.contains("#") || m.body.contains("\\") { continue; }
        let subLex = tokens.lexCpp(m.body, p.file);
        if subLex.tokens.len() < 2 { continue; }
        var subP = Parser { toks: subLex.tokens, file: p.file, tree: p.tree };
        let e = parseExprStop(ref subP, false);
        p.tree = subP.tree;
        if subP.eof() {
            ref p.tree.addDecl(cppast.CppDecl {
                kind: cppast.DK_MACRO_CONST,
                name: m.name,
                line: m.line,
                initExpr: e,
            });
        }
    }
}

fn parseCpp(view str src, view str file) : ParseUnit {
    let lexed = tokens.lexCpp(src, file);
    var p = Parser { toks: lexed.tokens, file: "{file}" };
    var roots = List<int>();
    while !p.eof() {
        let before = p.pos;
        let d = parseDecl(ref p, "", false);
        if d >= 0 { ref roots.push(d); }
        // Guarantee forward progress on any pathological input
        if p.pos == before && !p.eof() { ref p.next(); }
    }
    let beforeMacros = p.tree.decls.len();
    promoteSimpleMacros(ref p, lexed.macros);
    var i = beforeMacros;
    while i < p.tree.decls.len() {
        ref roots.push(i);
        i += 1;
    }
    ParseUnit {
        tree: p.tree,
        rootDecls: roots,
        includes: lexed.includes,
        macros: lexed.macros,
        notes: p.notes,
    }
}

// skipOwnerTemplateArgs skips the template arguments of a class that owns an
// out-of-line member (`Cls<T>::Method`, `Outer<A, B>::Inner<C>::f`): they
// repeat the template's own parameters, which the declaration already has.
// Only arguments followed by `::` are skipped.
fn skipOwnerTemplateArgs(ref Parser p) {
    if !p.at("<") { return; }
    var depth = 0;
    var i = p.pos;
    while i < p.toks.len() {
        let t = p.toks[i].text;
        if t == "<" { depth += 1; }
        else if t == ">" { depth -= 1; }
        else if t == ">>" { depth -= 2; }
        else if t == ";" || t == "\{" || t == "\}" { return; }
        i += 1;
        if depth <= 0 { break; }
    }
    if depth != 0 || i >= p.toks.len() || p.toks[i].text != "::" { return; }
    p.pos = i;
}
