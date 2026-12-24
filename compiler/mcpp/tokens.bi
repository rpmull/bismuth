// mcpp.tokens: C++17/20 lexer and lightweight preprocessor.
// Tokenizes C/C++ source files into a flat token stream while recording
// #include directives, #define macros, and leading doc comments, and
// resolving conditional compilation branches so braces stay balanced.

const TK_EOF = 0;
const TK_IDENT = 1;
const TK_INT = 2;
const TK_FLOAT = 3;
const TK_STR = 4;
const TK_RAW_STR = 5;
const TK_CHAR = 6;
const TK_PUNCT = 7;
const TK_KEYWORD = 8;

struct Token {
    int kind = 0;
    str text = "";
    int line = 1;
    int col = 1;
    str doc = "";
}

struct IncludeInfo {
    str path = "";
    bool isSystem = false;
    int line = 1;
}

struct MacroDef {
    str name = "";
    str body = "";
    bool isFuncLike = false;
    List<str> params = List<str>();
    int line = 1;
}

struct LexResult {
    List<Token> tokens = List<Token>();
    List<IncludeInfo> includes = List<IncludeInfo>();
    List<MacroDef> macros = List<MacroDef>();
    List<str> notes = List<str>();
}

fn isAlpha(int c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
fn isDigit(int c) : bool { c >= 48 && c <= 57 }
fn isHex(int c) : bool { isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
fn isAlnum(int c) : bool { isAlpha(c) || isDigit(c) }
fn isSpace(int c) : bool { c == 32 || c == 9 || c == 13 || c == 11 || c == 12 }

fn isCppKeyword(view str s) : bool {
    if s == "namespace" || s == "using" || s == "typedef" || s == "struct" || s == "class" || s == "enum" || s == "union" { return true; }
    if s == "public" || s == "private" || s == "protected" || s == "friend" || s == "virtual" || s == "override" || s == "final" { return true; }
    if s == "template" || s == "typename" || s == "const" || s == "constexpr" || s == "consteval" || s == "constinit" { return true; }
    if s == "static" || s == "inline" || s == "extern" || s == "explicit" || s == "mutable" || s == "volatile" || s == "noexcept" { return true; }
    if s == "if" || s == "else" || s == "for" || s == "while" || s == "do" || s == "switch" || s == "case" || s == "default" { return true; }
    if s == "break" || s == "continue" || s == "return" || s == "try" || s == "catch" || s == "throw" || s == "goto" { return true; }
    if s == "new" || s == "delete" || s == "sizeof" || s == "alignof" || s == "decltype" || s == "operator" || s == "this" { return true; }
    if s == "true" || s == "false" || s == "nullptr" || s == "NULL" || s == "auto" { return true; }
    if s == "static_cast" || s == "dynamic_cast" || s == "const_cast" || s == "reinterpret_cast" { return true; }
    if s == "void" || s == "bool" || s == "char" || s == "short" || s == "int" || s == "long" || s == "float" || s == "double" { return true; }
    if s == "signed" || s == "unsigned" || s == "wchar_t" || s == "char8_t" || s == "char16_t" || s == "char32_t" { return true; }
    if s == "concept" || s == "requires" || s == "co_await" || s == "co_return" || s == "co_yield" { return true; }
    false
}

struct LexerState {
    str src = "";
    str file = "";
    int i = 0;
    int line = 1;
    int lineStart = 0;
    Map<str, int> defined = Map<str, int>();
    List<bool> condStack = List<bool>();
    List<bool> condTaken = List<bool>();
    bool seenCode = false;
    str pendingGuard = "";
    str pendingDoc = "";
    // Lower-case object-like macros (`#define s (*ps)`) alias an expression, not a
    // constant: their uses are expanded in place until `#undef`.
    Map<str, str> aliases = Map<str, str>();
}

impl LexerState {
    fn at(view self, int k) : int {
        let p = self.i + k;
        if p < 0 || p >= self.src.len() { return -1; }
        int(self.src.byteAt(p))
    }

    fn eof(view self) : bool { self.i >= self.src.len() }
    fn col(view self) : int { self.i - self.lineStart + 1 }

    fn active(view self) : bool {
        for b in self.condStack {
            if !b { return false; }
        }
        true
    }

    fn bump(ref self) {
        if self.i >= self.src.len() { return; }
        if self.src.byteAt(self.i) == 10 {
            self.line += 1;
            self.lineStart = self.i + 1;
        }
        self.i += 1;
    }

    fn skipLineSpaces(ref self) {
        while !self.eof() && isSpace(self.at(0)) { ref self.bump(); }
    }
}

// cleanDocComment strips leading comment markers (`///`, `//!`, `//`, `*`)
// from each line of a comment block so it renders cleanly in Bismuth.
fn cleanDocComment(view str raw, bool isBlock) : str {
    var out = List<str>();
    let lines = raw.split("\n");
    for l0 in lines {
        var l = l0.trim();
        if isBlock {
            if l.startsWith("/**") { l = l.sub(3, l.len()).trim(); } else if l.startsWith("/*") { l = l.sub(2, l.len()).trim(); }
            if l.endsWith("*/") { l = l.sub(0, l.len() - 2).trim(); }
            if l.startsWith("*") { l = l.sub(1, l.len()).trim(); }
        } else {
            if l.startsWith("///") { l = l.sub(3, l.len()).trim(); } else if l.startsWith("//!") { l = l.sub(3, l.len()).trim(); } else if l.startsWith("//") { l = l.sub(2, l.len()).trim(); }
        }
        if l != "" { ref out.push(l); }
    }
    out.join("\n")
}

// readLogicalLine reads from the current position to the end of the physical
// line, joining backslash-escaped continuations (`\`).
fn readLogicalLine(ref LexerState st) : str {
    var b = StrBuf.new();
    while !st.eof() {
        let c = st.at(0);
        if c == 10 {
            ref st.bump();
            break;
        }
        if c == 92 {
            // backslash before optional \r then \n continues the directive
            if st.at(1) == 10 {
                ref st.bump();
                ref st.bump();
                ref b.writeByte(32);
                continue;
            }
            if st.at(1) == 13 && st.at(2) == 10 {
                ref st.bump();
                ref st.bump();
                ref st.bump();
                ref b.writeByte(32);
                continue;
            }
        }
        if c == 47 && st.at(1) == 47 {
            while !st.eof() && st.at(0) != 10 { ref st.bump(); }
            continue;
        }
        if c == 47 && st.at(1) == 42 {
            ref st.bump();
            ref st.bump();
            while !st.eof() && !(st.at(0) == 42 && st.at(1) == 47) { ref st.bump(); }
            if !st.eof() {
                ref st.bump();
                ref st.bump();
            }
            ref b.writeByte(32);
            continue;
        }
        if c != 13 { ref b.writeByte(u8(c)); }
        ref st.bump();
    }
    b.str().trim()
}

fn evalIfExpr(view LexerState st, view str expr0) : bool {
    let e = expr0.trim();
    if e == "0" || e == "false" { return false; }
    if e == "1" || e == "true" { return true; }
    if e.contains("__cplusplus") { return !e.startsWith("!"); }
    if e.startsWith("defined(") && e.endsWith(")") {
        let name = e.sub(8, e.len() - 1).trim();
        return st.defined.has(name);
    }
    if e.startsWith("!defined(") && e.endsWith(")") {
        let name = e.sub(9, e.len() - 1).trim();
        return !st.defined.has(name);
    }
    if e.startsWith("!") {
        let name = e.sub(1, e.len()).trim();
        if st.defined.has(name) { return false; }
    }
    // Default for unknown platform/feature #if conditions: take the primary
    // branch so code inside headers stays visible and balanced.
    true
}

fn parseDefine(view str rest, int line, ref MacroDef out) : bool {
    let s = rest.trim();
    if s == "" { return false; }
    var i = 0;
    while i < s.len() && isAlnum(int(s.byteAt(i))) { i += 1; }
    if i == 0 { return false; }
    let name = s.sub(0, i);
    out = MacroDef { name: name, line: line };
    if i < s.len() && s.byteAt(i) == 40 {
        // Function-like macro: #define FOO(a, b) body
        out.isFuncLike = true;
        i += 1;
        let pStart = i;
        while i < s.len() && s.byteAt(i) != 41 { i += 1; }
        let pStr = s.sub(pStart, i);
        for p0 in pStr.split(",") {
            let p = p0.trim();
            if p != "" { ref out.params.push(p); }
        }
        if i < s.len() && s.byteAt(i) == 41 { i += 1; }
    }
    out.body = s.sub(i, s.len()).trim();
    true
}

fn handleDirective(ref LexerState st, int line, ref LexResult res) {
    let raw = readLogicalLine(ref st);
    var i = 0;
    while i < raw.len() && isSpace(int(raw.byteAt(i))) { i += 1; }
    var j = i;
    while j < raw.len() && isAlnum(int(raw.byteAt(j))) { j += 1; }
    let dir = raw.sub(i, j);
    let rest = raw.sub(j, raw.len()).trim();

    if dir == "if" {
        let take = st.active() && evalIfExpr(st, rest);
        ref st.condStack.push(take);
        ref st.condTaken.push(take);
        return;
    }
    if dir == "ifdef" {
        var name = rest;
        let sp = name.find(" ");
        if sp != null { name = name.sub(0, sp); }
        let take = st.active() && (name == "__cplusplus" || st.defined.has(name));
        ref st.condStack.push(take);
        ref st.condTaken.push(take);
        return;
    }
    if dir == "ifndef" {
        var name = rest;
        let sp = name.find(" ");
        if sp != null { name = name.sub(0, sp); }
        // Heuristic: an #ifndef at the very top of a file before any code is
        // usually an include guard, so always enter it and remember the guard.
        let isGuard = !st.seenCode && st.condStack.len() == 0 && !st.defined.has(name);
        if isGuard { st.pendingGuard = name; }
        let take = st.active() && !st.defined.has(name);
        ref st.condStack.push(take);
        ref st.condTaken.push(take);
        return;
    }
    if dir == "elif" {
        if st.condStack.len() > 0 {
            let n = st.condStack.len() - 1;
            let parentActive = true;
            var k = 0;
            while k < n {
                if !st.condStack[k] {
                    // inactive parent
                    st.condStack[n] = false;
                    return;
                }
                k += 1;
            }
            if parentActive && !st.condTaken[n] && evalIfExpr(st, rest) {
                st.condStack[n] = true;
                st.condTaken[n] = true;
            } else {
                st.condStack[n] = false;
            }
        }
        return;
    }
    if dir == "else" {
        if st.condStack.len() > 0 {
            let n = st.condStack.len() - 1;
            var parentActive = true;
            for k in 0..n {
                if !st.condStack[k] { parentActive = false; }
            }
            let take = parentActive && !st.condTaken[n];
            st.condStack[n] = take;
            if take { st.condTaken[n] = true; }
        }
        return;
    }
    if dir == "endif" {
        if st.condStack.len() > 0 {
            ref st.condStack.pop();
            ref st.condTaken.pop();
        }
        return;
    }

    if !st.active() { return; }

    if dir == "include" {
        if rest.startsWith("\"") {
            let endq = rest.find("\"", 1);
            if endq != null {
                ref res.includes.push(IncludeInfo { path: rest.sub(1, endq), isSystem: false, line: line });
            }
        } else if rest.startsWith("<") {
            let endg = rest.find(">", 1);
            if endg != null {
                ref res.includes.push(IncludeInfo { path: rest.sub(1, endg), isSystem: true, line: line });
            }
        }
        return;
    }
    if dir == "define" {
        var md = MacroDef {};
        if parseDefine(rest, line, ref md) {
            ref st.defined.set(md.name, 1);
            // Ignore empty include-guard #defines (e.g. `#define FOOBAR_H`).
            if md.name == st.pendingGuard && md.body == "" && !md.isFuncLike {
                st.pendingGuard = "";
                return;
            }
            st.pendingGuard = "";
            if !md.isFuncLike && md.body != "" && md.name.byteAt(0) >= 97 && md.name.byteAt(0) <= 122 {
                ref st.aliases.set(md.name, md.body);
                return;
            }
            ref res.macros.push(md);
        }
        return;
    }
    if dir == "undef" {
        let nm = rest.trim();
        if st.aliases.has(nm) { ref st.aliases.remove(nm); }
        return;
    }
    // #pragma, #error, #line, etc. are ignored silently (pragma once is handled).
}

fn readString(ref LexerState st) : str {
    // Assumes st.at(0) == '"'
    var b = StrBuf.new();
    ref st.bump();
    while !st.eof() {
        let c = st.at(0);
        if c == 34 {
            ref st.bump();
            break;
        }
        if c == 92 {
            ref b.writeByte(u8(c));
            ref st.bump();
            if !st.eof() {
                ref b.writeByte(u8(st.at(0)));
                ref st.bump();
            }
            continue;
        }
        if c == 10 { break; }
        ref b.writeByte(u8(c));
        ref st.bump();
    }
    b.str()
}

fn readRawString(ref LexerState st) : str {
    // Assumes st.at(0) == 'R' and st.at(1) == '"'
    ref st.bump();
    ref st.bump();
    var delim = StrBuf.new();
    while !st.eof() && st.at(0) != 40 && st.at(0) != 10 {
        ref delim.writeByte(u8(st.at(0)));
        ref st.bump();
    }
    if st.at(0) == 40 { ref st.bump(); }
    let closeSeq = "){delim.str()}\"";
    var body = StrBuf.new();
    while !st.eof() {
        if st.src.sub(st.i, st.src.len()).startsWith(closeSeq) {
            for _ in 0..closeSeq.len() { ref st.bump(); }
            break;
        }
        ref body.writeByte(u8(st.at(0)));
        ref st.bump();
    }
    body.str()
}

fn readCharLit(ref LexerState st) : str {
    var b = StrBuf.new();
    ref st.bump();
    while !st.eof() {
        let c = st.at(0);
        if c == 39 {
            ref st.bump();
            break;
        }
        if c == 92 {
            ref b.writeByte(u8(c));
            ref st.bump();
            if !st.eof() {
                ref b.writeByte(u8(st.at(0)));
                ref st.bump();
            }
            continue;
        }
        if c == 10 { break; }
        ref b.writeByte(u8(c));
        ref st.bump();
    }
    b.str()
}

// stripIntSuffix strips C++ integer suffixes (u, l, ll, ul, ull, z, uz) and
// digit separators (') and converts `'` to `_` for Bismuth.
fn cleanNumber(view str raw, bool isFloat) : str {
    var s = raw.replace("'", "_");
    if isFloat {
        if s.endsWith("f") || s.endsWith("F") || s.endsWith("l") || s.endsWith("L") {
            s = s.sub(0, s.len() - 1);
        }
        if s.startsWith(".") { s = "0{s}"; }
        if s.endsWith(".") { s = "{s}0"; }
        // Handle `1.e-5` -> `1.0e-5`
        s = s.replace(".e", ".0e").replace(".E", ".0E");
        return s;
    }
    // Strip trailing u/l/z suffixes (case-insensitive)
    while s.len() > 0 {
        let c = s.byteAt(s.len() - 1);
        if c == 117 || c == 85 || c == 108 || c == 76 || c == 122 || c == 90 {
            s = s.sub(0, s.len() - 1);
        } else {
            break;
        }
    }
    if s == "" { return "0"; }
    s
}

fn isExportMacroName(view str s) : bool {
    if s == "FORCEINLINE" || s == "__forceinline" || s == "__inline" || s == "__restrict" || s == "__restrict__" { return true; }
    if s.endsWith("_API") || s.endsWith("_EXPORT") { return true; }
    // Windows calling conventions: one convention for Bismuth on each target
    // (DXVK: HRESULT STDMETHODCALLTYPE Cls::QueryInterface(...))
    if s == "STDMETHODCALLTYPE" || s == "STDAPICALLTYPE" || s == "STDMETHODVCALLTYPE" || s == "WINAPI" ||
        s == "WINAPIV" || s == "APIENTRY" || s == "CALLBACK" || s == "__stdcall" || s == "_stdcall" ||
        s == "__cdecl" || s == "_cdecl" || s == "__fastcall" || s == "__thiscall" || s == "__vectorcall" {
        return true;
    }
    false
}

fn lexCpp(view str src, view str file) : LexResult {
    var st = LexerState { src: "{src}", file: "{file}" };
    ref st.defined.set("__cplusplus", 1);
    var res = LexResult {};
    var atLineStart = true;

    while !st.eof() {
        let c = st.at(0);
        if c == 10 {
            ref st.bump();
            atLineStart = true;
            continue;
        }
        if isSpace(c) {
            ref st.bump();
            continue;
        }

        // Preprocessor directive at start of line
        if atLineStart && c == 35 {
            let line = st.line;
            ref st.bump();
            handleDirective(ref st, line, ref res);
            atLineStart = true;
            continue;
        }
        atLineStart = false;

        // Line comment
        if c == 47 && st.at(1) == 47 {
            let start = st.i;
            while !st.eof() && st.at(0) != 10 { ref st.bump(); }
            if st.active() {
                let txt = st.src.sub(start, st.i);
                let cleaned = cleanDocComment(txt, false);
                if cleaned != "" {
                    st.pendingDoc = st.pendingDoc == "" ? cleaned : "{st.pendingDoc}\n{cleaned}";
                }
            }
            continue;
        }

        // Block comment
        if c == 47 && st.at(1) == 42 {
            let start = st.i;
            ref st.bump();
            ref st.bump();
            while !st.eof() && !(st.at(0) == 42 && st.at(1) == 47) { ref st.bump(); }
            if !st.eof() {
                ref st.bump();
                ref st.bump();
            }
            if st.active() {
                let txt = st.src.sub(start, st.i);
                let cleaned = cleanDocComment(txt, true);
                if cleaned != "" && (txt.startsWith("/**") || txt.startsWith("/*!")) {
                    st.pendingDoc = st.pendingDoc == "" ? cleaned : "{st.pendingDoc}\n{cleaned}";
                }
            }
            continue;
        }

        if !st.active() {
            // Skip tokens in inactive #if branches cleanly (skipping strings/chars so quotes don't confuse directives)
            if c == 34 {
                readString(ref st);
            } else if c == 39 {
                readCharLit(ref st);
            } else {
                ref st.bump();
            }
            continue;
        }

        st.seenCode = true;
        let tokLine = st.line;
        let tokCol = st.col();

        // Raw string literal R"delim(...)delim" (or u8R"..." etc.)
        if c == 82 && st.at(1) == 34 {
            let raw = readRawString(ref st);
            ref res.tokens.push(Token { kind: TK_RAW_STR, text: raw, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }
        if (c == 117 || c == 85 || c == 76) && st.at(1) == 82 && st.at(2) == 34 {
            ref st.bump();
            let raw = readRawString(ref st);
            ref res.tokens.push(Token { kind: TK_RAW_STR, text: raw, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }
        if c == 117 && st.at(1) == 56 && st.at(2) == 82 && st.at(3) == 34 {
            ref st.bump();
            ref st.bump();
            let raw = readRawString(ref st);
            ref res.tokens.push(Token { kind: TK_RAW_STR, text: raw, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }

        // Prefixed normal string literal u8"...", u"...", U"...", L"..."
        if ((c == 117 || c == 85 || c == 76) && st.at(1) == 34) || (c == 117 && st.at(1) == 56 && st.at(2) == 34) {
            if st.at(1) == 56 { ref st.bump(); }
            ref st.bump();
            let s = readString(ref st);
            if res.tokens.len() > 0 && res.tokens[res.tokens.len() - 1].kind == TK_STR {
                let last = res.tokens.len() - 1;
                res.tokens[last].text = "{res.tokens[last].text}{s}";
            } else {
                ref res.tokens.push(Token { kind: TK_STR, text: s, line: tokLine, col: tokCol, doc: st.pendingDoc });
                st.pendingDoc = "";
            }
            continue;
        }

        // Normal string literal
        if c == 34 {
            let s = readString(ref st);
            if res.tokens.len() > 0 && res.tokens[res.tokens.len() - 1].kind == TK_STR {
                let last = res.tokens.len() - 1;
                res.tokens[last].text = "{res.tokens[last].text}{s}";
            } else {
                ref res.tokens.push(Token { kind: TK_STR, text: s, line: tokLine, col: tokCol, doc: st.pendingDoc });
                st.pendingDoc = "";
            }
            continue;
        }

        // Char literal
        if c == 39 {
            let ch = readCharLit(ref st);
            ref res.tokens.push(Token { kind: TK_CHAR, text: ch, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }

        // Number literal (including leading `.` like `.5f`)
        if isDigit(c) || (c == 46 && isDigit(st.at(1))) {
            let start = st.i;
            var isFloat = c == 46;
            if c == 48 && (st.at(1) == 120 || st.at(1) == 88) {
                ref st.bump();
                ref st.bump();
                while !st.eof() && (isHex(st.at(0)) || st.at(0) == 39) { ref st.bump(); }
            } else if c == 48 && (st.at(1) == 98 || st.at(1) == 66) {
                ref st.bump();
                ref st.bump();
                while !st.eof() && (st.at(0) == 48 || st.at(0) == 49 || st.at(0) == 39) { ref st.bump(); }
            } else {
                while !st.eof() && (isDigit(st.at(0)) || st.at(0) == 39) { ref st.bump(); }
                if st.at(0) == 46 && st.at(1) != 46 {
                    isFloat = true;
                    ref st.bump();
                    while !st.eof() && (isDigit(st.at(0)) || st.at(0) == 39) { ref st.bump(); }
                }
                if st.at(0) == 101 || st.at(0) == 69 {
                    isFloat = true;
                    ref st.bump();
                    if st.at(0) == 43 || st.at(0) == 45 { ref st.bump(); }
                    while !st.eof() && (isDigit(st.at(0)) || st.at(0) == 39) { ref st.bump(); }
                }
            }
            // Suffixes like f, F, u, l, ll, ull, uz
            if isFloat && (st.at(0) == 102 || st.at(0) == 70 || st.at(0) == 108 || st.at(0) == 76) {
                ref st.bump();
            } else if !isFloat {
                while !st.eof() && isAlnum(st.at(0)) { ref st.bump(); }
            }
            let raw = st.src.sub(start, st.i);
            let cleaned = cleanNumber(raw, isFloat);
            ref res.tokens.push(Token {
                kind: isFloat ? TK_FLOAT : TK_INT,
                text: cleaned,
                line: tokLine,
                col: tokCol,
                doc: st.pendingDoc,
            });
            st.pendingDoc = "";
            continue;
        }

        // Identifiers and keywords
        if isAlpha(c) {
            let start = st.i;
            while !st.eof() && isAlnum(st.at(0)) { ref st.bump(); }
            let word = st.src.sub(start, st.i);
            // Strip __declspec(...) / __attribute__((...))
            if word == "__declspec" || word == "__attribute__" {
                ref st.skipLineSpaces();
                if st.at(0) == 40 {
                    var depth = 0;
                    while !st.eof() {
                        if st.at(0) == 40 { depth += 1; } else if st.at(0) == 41 {
                            depth -= 1;
                            if depth == 0 {
                                ref st.bump();
                                break;
                            }
                        }
                        ref st.bump();
                    }
                }
                continue;
            }
            if isExportMacroName(word) { continue; }
            let alias = st.aliases.get(word);
            if alias != null {
                let sub = lexCpp(alias, st.file);
                for t in sub.tokens {
                    if t.kind == TK_EOF { continue; }
                    ref res.tokens.push(Token { kind: t.kind, text: t.text, line: tokLine, col: tokCol, doc: "" });
                }
                continue;
            }
            let kind = isCppKeyword(word) ? TK_KEYWORD : TK_IDENT;
            ref res.tokens.push(Token { kind: kind, text: word, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }

        // Skip C++ attributes [[ ... ]]
        if c == 91 && st.at(1) == 91 {
            var depth = 0;
            while !st.eof() {
                if st.at(0) == 91 { depth += 1; } else if st.at(0) == 93 {
                    depth -= 1;
                    if depth <= 0 {
                        ref st.bump();
                        break;
                    }
                }
                ref st.bump();
            }
            continue;
        }

        // 3-char punctuators
        let c1 = st.at(1);
        let c2 = st.at(2);
        var p3 = "";
        if c == 46 && c1 == 46 && c2 == 46 { p3 = "..."; } else if c == 60 && c1 == 61 && c2 == 62 { p3 = "<=>"; } else if c == 60 && c1 == 60 && c2 == 61 { p3 = "<<="; } else if c == 62 && c1 == 62 && c2 == 61 { p3 = ">>="; } else if c == 45 && c1 == 62 && c2 == 42 { p3 = "->*"; }
        if p3 != "" {
            ref st.bump();
            ref st.bump();
            ref st.bump();
            ref res.tokens.push(Token { kind: TK_PUNCT, text: p3, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }

        // 2-char punctuators
        var p2 = "";
        if c == 58 && c1 == 58 { p2 = "::"; } else if c == 45 && c1 == 62 { p2 = "->"; } else if c == 46 && c1 == 42 { p2 = ".*"; } else if c == 60 && c1 == 61 { p2 = "<="; } else if c == 62 && c1 == 61 { p2 = ">="; } else if c == 61 && c1 == 61 { p2 = "=="; } else if c == 33 && c1 == 61 { p2 = "!="; } else if c == 38 && c1 == 38 { p2 = "&&"; } else if c == 124 && c1 == 124 { p2 = "||"; } else if c == 60 && c1 == 60 { p2 = "<<"; } else if c == 62 && c1 == 62 { p2 = ">>"; } else if c == 43 && c1 == 61 { p2 = "+="; } else if c == 45 && c1 == 61 { p2 = "-="; } else if c == 42 && c1 == 61 { p2 = "*="; } else if c == 47 && c1 == 61 { p2 = "/="; } else if c == 37 && c1 == 61 { p2 = "%="; } else if c == 38 && c1 == 61 { p2 = "&="; } else if c == 124 && c1 == 61 { p2 = "|="; } else if c == 94 && c1 == 61 { p2 = "^="; } else if c == 43 && c1 == 43 { p2 = "++"; } else if c == 45 && c1 == 45 { p2 = "--"; }
        if p2 != "" {
            ref st.bump();
            ref st.bump();
            ref res.tokens.push(Token { kind: TK_PUNCT, text: p2, line: tokLine, col: tokCol, doc: st.pendingDoc });
            st.pendingDoc = "";
            continue;
        }

        // 1-char punctuator
        let p1 = st.src.sub(st.i, st.i + 1);
        ref st.bump();
        ref res.tokens.push(Token { kind: TK_PUNCT, text: p1, line: tokLine, col: tokCol, doc: st.pendingDoc });
        st.pendingDoc = "";
    }

    ref res.tokens.push(Token { kind: TK_EOF, text: "", line: st.line, col: st.col() });
    res
}
