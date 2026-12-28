// srcfmt: the Bismuth source formatter behind `bic fmt` and the language
// server's document formatting (a port of format/format.go and
// format/scan.go, and of cmd/bic/fmt.go's command line as fmtMain).
//
// It normalizes layout and never changes tokens:
//
//   - each line is indented by its bracket nesting, one level per line that
//     opened brackets, with closing brackets at the start of a line dedented
//     to match their opener;
//   - a line that continues an expression (it starts with `.`, `?.` or a
//     binary operator, or the previous line ended with one, `=`, `->` or
//     `=>`) gets one extra level;
//   - trailing whitespace goes (but not a string's: a line that ends
//     inside a multi-line string keeps it), runs of blank lines collapse to one,
//     the file starts with code and ends with exactly one newline.
//
// Spacing inside a line is left as written, so aligned columns in struct
// fields and match arms stay aligned. The inside of multi-line strings and
// block comments is never touched.

import minstall.osys;
import fixarrows;
import std.os;
import std.io.fs;
import std.io.stdin;

// FmtOptions controls indentation.
struct FmtOptions {
    int tabSize;    // spaces per level (default 4)
    bool useTabs;   // indent with one tab per level instead of spaces
}

// FmtResult is Format's result: the formatted source, or a refusal at a
// 1-based line (Go's *Error).
struct FmtResult {
    str out;
    bool ok;
    int line;
    str msg;
}

fn fmtErr(int line, str msg) : FmtResult { FmtResult { out: "", ok: false, line: line, msg: msg } }

// errorText is Go's Error.Error().
fn errorText(view FmtResult r) : str { "line {r.line}: {r.msg}" }

// source formats src with default options.
fn source(view str src) : FmtResult { formatSrc(src, FmtOptions { tabSize: 0, useTabs: false }) }

struct LineInfo {
    str text;
    // verbatim: the line starts inside a block comment or string, so it is
    // copied unchanged.
    bool verbatim;
    // strEnd: the line ends inside a string, so its trailing white space is
    // the string's and stays
    bool strEnd;
    bool blank;
    // commentOnly: nothing but a comment on the line
    bool commentOnly;
    // where the // comment after the line's code starts (0: none)
    int note;
    // leading closing brackets before any other code
    int leadClose;
    // first and last code tokens (outside comments)
    str first;
    str last;
    // bracket events: opens and the bracket characters
    List<bool> evOpen;
    List<int> evCh;
}

// formatSrc formats src (Go's Format).
fn formatSrc(view str src0, view FmtOptions o) : FmtResult {
    var tabSize = o.tabSize;
    if tabSize <= 0 { tabSize = 4; }
    let ncrlf = countStr(src0, "\r\n");
    let crlf = ncrlf > 0 && ncrlf == countByte(src0, 10);
    let src = replaceAll(src0, "\r\n", "\n");
    var sc = newScanner(src);
    if !scan(ref sc) { return fmtErr(sc.errLine, sc.errMsg); }
    var unit = repeatStr(" ", tabSize);
    if o.useTabs { unit = "\t"; }

    // the open brackets: character, opening line, that line's level
    var stCh = List<int>();
    var stLine = List<int>();
    var stLevel = List<int>();
    var stChain = List<int>();
    var out = List<str>();
    var prevCode = -1; // index of the previous line with code
    // the columns the previous line's trailing comment is at in the source
    // and as written, for lines that go on with it below (-1: none)
    var noteFrom = -1;
    var noteTo = -1;
    // the line each line's statement starts on, through continuation lines
    // and brackets opened on earlier lines
    var chain = List<int>();
    // the level each line was written at
    var lineLevel = List<int>();
    var blankRun = 0;
    var i = 0;
    while i < sc.lines.len() {
        ref chain.push(i);
        ref lineLevel.push(0);
        // the level this line's own brackets open at
        var level = 0;
        // a wrapped statement or declaration header's block opens at the
        // statement's level
        var headerBlock = false;
        // the line ends with a `{` that is not a lambda's (`=> {`)
        var endsBlock = false;
        if sc.lines[i].verbatim {
            // inside a string or block comment: unchanged, but for the white
            // space after the code that ends it
            ref out.push(sc.lines[i].strEnd ? sc.lines[i].text : trimRight(sc.lines[i].text));
            blankRun = 0;
            noteFrom = -1;
            if stCh.len() > 0 { level = stLevel[stLevel.len() - 1] + 1; }
        } else {
            let trimmed = sc.lines[i].strEnd ? trimLeft(sc.lines[i].text) : trimSpace(sc.lines[i].text);
            if trimmed == "" {
                blankRun += 1;
                noteFrom = -1;
                i += 1;
                continue;
            }
            // blank lines: at most one in a row, none at the start
            if blankRun > 0 && out.len() > 0 { ref out.push(""); }
            blankRun = 0;
            let lc = sc.lines[i].leadClose;
            if lc > 0 && lc <= stCh.len() {
                // a closing bracket lines up with the line that opened it
                level = stLevel[stLevel.len() - lc];
            } else if stCh.len() > 0 {
                level = stLevel[stLevel.len() - 1] + 1;
            }
            endsBlock = sc.lines[i].last == "\{" && !trimSpace(trimmed.sub(0, trimmed.len() - 1)).endsWith("=>");
            if !sc.lines[i].commentOnly && lc == 0 && sc.lines[i].first != "\{" && prevCode >= 0 && continues(sc.lines[prevCode], sc.lines[i]) {
                level += 1;
                chain[i] = chain[prevCode];
                headerBlock = endsBlock && isHeader(sc.lines[chain[i]].text);
            }
            let indent = sc.lines[i].text.len() - trimLeft(sc.lines[i].text).len();
            if sc.lines[i].commentOnly && noteFrom > 0 && indent == noteFrom && trimmed.startsWith("//") {
                // the next line of a trailing comment stays under it (#863)
                ref out.push("{repeatStr(" ", noteTo)}{trimmed}");
            } else {
                ref out.push("{repeatStr(unit, level)}{trimmed}");
                noteFrom = -1;
                if sc.lines[i].note > 0 && !o.useTabs && !sc.lines[i].text.contains("\t") {
                    noteFrom = sc.lines[i].note;
                    noteTo = noteFrom - indent + repeatStr(unit, level).len();
                }
            }
        }
        lineLevel[i] = level;
        // a bracket opened after this line closed one from an earlier line
        // belongs to that line: `"C"] {` ending a list that began on the
        // for line opens the for's body at the for's level (#247); so does
        // the block at the end of a wrapped if, while or for header, or of
        // a fn, impl, struct or enum declaration (#261):
        //     if a ||
        //         b {
        //         body
        //     }
        // The statement's level is its first line's, however deep the
        // header's last line sits: one that closes brackets opened on a
        // continuation line is two levels in (#772):
        //     if a ||
        //         f(b,
        //             c) {
        //         body
        //     }
        var openLevel = if headerBlock { level - 1 } else { level };
        var k = 0;
        while k < sc.lines[i].evOpen.len() {
            let ch = sc.lines[i].evCh[k];
            if sc.lines[i].evOpen[k] {
                var at = openLevel;
                if ch == 123 && endsBlock && k == sc.lines[i].evOpen.len() - 1 && chain[i] != i && lineLevel[chain[i]] < at &&
                    isHeader(sc.lines[chain[i]].text) {
                    at = lineLevel[chain[i]];
                }
                ref stCh.push(ch);
                ref stLine.push(i);
                ref stLevel.push(at);
                ref stChain.push(chain[i]);
                k += 1;
                continue;
            }
            if stCh.len() == 0 { return fmtErr(i + 1, "unmatched '{byteStr(ch)}'"); }
            let top = stCh.len() - 1;
            if closer(stCh[top]) != ch {
                return fmtErr(i + 1, "'{byteStr(ch)}' closes '{byteStr(stCh[top])}' opened on line {stLine[top] + 1}");
            }
            if stLine[top] < i && stLevel[top] < openLevel { openLevel = stLevel[top]; }
            // a line that closes a bracket from an earlier line goes on with
            // that line's statement: `b) ||` in `if f(a,` / `b) ||` / `c {`
            if stLine[top] < i { chain[i] = stChain[top]; }
            ref stCh.pop();
            ref stLine.pop();
            ref stLevel.pop();
            ref stChain.pop();
            k += 1;
        }
        if !sc.lines[i].commentOnly && !sc.lines[i].blank { prevCode = i; }
        i += 1;
    }
    if stCh.len() > 0 {
        let top = stCh.len() - 1;
        return fmtErr(stLine[top] + 1, "'{byteStr(stCh[top])}' is never closed");
    }
    var b = StrBuf.new();
    var j = 0;
    while j < out.len() {
        if j > 0 { ref b.writeByte(10); }
        ref b.write(out[j]);
        j += 1;
    }
    var res = "{trimRightNL(b.str())}\n";
    if trimSpace(res) == "" { res = ""; }
    if crlf { res = replaceAll(res, "\n", "\r\n"); }
    FmtResult { out: res, ok: true, line: 0, msg: "" }
}

fn closer(int c) : int {
    if c == 40 { return 41; }
    if c == 91 { return 93; }
    125
}

fn contStart(view str s) : bool {
    s == "?." || s == "." || s == "&&" || s == "||" || s == "??" || s == "=>" || s == "->" || s == "..=" || s == ".." || s == "==" ||
        s == "!=" || s == "<=" || s == ">=" || s == "+" || s == "/" || s == "%" || s == "?" || s == ":" || s == "|" || s == "^"
}

fn contEnd(view str s) : bool {
    s == "&&" || s == "||" || s == "??" || s == "=>" || s == "->" || s == "==" || s == "!=" || s == "<=" || s == ">=" || s == "+=" ||
        s == "-=" || s == "*=" || s == "/=" || s == "%=" || s == "&=" || s == "|=" || s == "^=" || s == "<<=" || s == "=" || s == "+" ||
        s == "-" || s == "*" || s == "/" || s == "%" || s == "|" || s == "^" || s == "&" || s == ":" || s == "." || s == "?" || s == "<<"
}

// isHeader reports whether line text starts a statement or declaration
// whose block a `{` at the end of its wrapped header opens (if, else if,
// while, for, match; fn, impl, struct, enum, with any attributes and
// modifiers). In an expression the `{` opens a lambda body or
// a struct literal.
fn isHeader(view str text) : bool {
    var s = trimSpace(text);
    while s.startsWith("\}") { s = trimSpace(s.sub(1, s.len())); }
    if s.startsWith("else ") { s = trimSpace(s.sub(5, s.len())); }
    if s.startsWith("parallel ") { s = trimSpace(s.sub(9, s.len())); }
    if s.startsWith("if ") || s.startsWith("while ") || s.startsWith("for ") || s.startsWith("match ") { return true; }
    // attributes (@name, @name(...)) and modifiers before a declaration
    loop {
        if s.startsWith("@") {
            var k = 1;
            while k < s.len() && isIdentB(int(s.byteAt(k))) { k += 1; }
            if k < s.len() && s.byteAt(k) == 40 {
                var depth = 0;
                while k < s.len() {
                    let c = s.byteAt(k);
                    k += 1;
                    if c == 40 { depth += 1; }
                    if c == 41 {
                        depth -= 1;
                        if depth == 0 { break; }
                    }
                }
            }
            s = trimSpace(s.sub(k, s.len()));
            continue;
        }
        var stripped = false;
        for m in ["pub ", "priv ", "async ", "unsafe ", "virtual ", "export ", "extern ", "c ", "static ", "comptime "] {
            if s.startsWith(m) {
                s = trimSpace(s.sub(m.len(), s.len()));
                stripped = true;
            }
        }
        if !stripped { break; }
    }
    s.startsWith("fn ") || s.startsWith("impl ") || s.startsWith("impl<") || s.startsWith("struct ") || s.startsWith("enum ")
}

// continues reports whether ln continues the expression of prev.
fn continues(view LineInfo prev, view LineInfo ln) : bool {
    // `.other` or `.Ok(v)` after a line that ended a statement or opened a
    // block is an enum variant starting the next one, not a method chain
    if ln.first == "." && (prev.last == ";" || prev.last == "\{" || prev.last == "\}" || prev.last == ",") { return false; }
    if contStart(ln.first) { return true; }
    // `name:` alone is a goto mark, a statement of its own (#799)
    if prev.last == ":" && isLabelLine(prev.text) { return false; }
    if contEnd(prev.last) {
        // `x?` at the end of a statement-less line is taken as a try;
        // it only continues when the next line looks like an expression
        if prev.last == "?" && ln.first != "." && ln.first != "?." { return false; }
        return true;
    }
    false
}

// isLabelLine reports whether text is only a label (`done:`).
fn isLabelLine(view str text) : bool {
    let t = text.trim();
    if t.len() < 2 || t.byteAt(t.len() - 1) != 58 { return false; }
    var i = 0;
    while i < t.len() - 1 {
        let c = t.byteAt(i);
        let ok = c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (i > 0 && c >= 48 && c <= 57);
        if !ok { return false; }
        i += 1;
    }
    true
}

// ---------------------------------------------------------------- scanning

// puncts in the order the scanner tries them
fn punctAt(view str src, int i) : int {
    let n = src.len();
    let c = int(src.byteAt(i));
    let c1 = if i + 1 < n { int(src.byteAt(i + 1)) } else { 0 };
    let c2 = if i + 2 < n { int(src.byteAt(i + 2)) } else { 0 };
    // "...", "..=", "<<="
    if c == 46 && c1 == 46 && (c2 == 46 || c2 == 61) { return 3; }
    if c == 60 && c1 == 60 && c2 == 61 { return 3; }
    // two-byte puncts
    if c1 != 0 {
        let two = src.sub(i, i + 2);
        if two == "=>" || two == "->" || two == "==" || two == "!=" || two == "<=" || two == ">=" || two == "&&" || two == "||" ||
            two == "??" || two == "?." || two == ".." || two == "::" || two == "+=" || two == "-=" || two == "*=" || two == "/=" ||
            two == "%=" || two == "&=" || two == "|=" || two == "^=" || two == "<<" {
            return 2;
        }
    }
    // one-byte puncts
    if c == 43 || c == 45 || c == 42 || c == 47 || c == 37 || c == 61 || c == 60 || c == 62 || c == 33 || c == 63 || c == 46 ||
        c == 44 || c == 59 || c == 58 || c == 40 || c == 41 || c == 123 || c == 125 || c == 91 || c == 93 || c == 38 || c == 124 ||
        c == 94 || c == 126 || c == 64 {
        return 1;
    }
    0
}

fn isIdentB(int c) : bool { c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c >= 128 }
fn isDigitB(int c) : bool { c >= 48 && c <= 57 }

struct Scanner {
    str src;
    List<LineInfo> lines;
    int ln;
    bool code;      // a code token was seen on the current line
    bool comment;   // a comment was seen on the current line
    bool leading;   // only closing brackets so far on the current line
    int errLine;
    str errMsg;
}

fn newScanner(view str src) : Scanner {
    var lines = List<LineInfo>();
    for t in splitNL(src) {
        ref lines.push(LineInfo {
            text: t, verbatim: false, strEnd: false, blank: trimSpace(t) == "", commentOnly: false, note: 0, leadClose: 0, first: "", last: "",
            evOpen: List<bool>(), evCh: List<int>(),
        });
    }
    Scanner { src: "{src}", lines: lines, ln: 0, code: false, comment: false, leading: true, errLine: 0, errMsg: "" }
}

impl Scanner {
    fn finish(ref self) { self.lines[self.ln].commentOnly = self.comment && !self.code; }

    fn newline(ref self, bool inside) {
        ref self.finish();
        self.ln += 1;
        self.code = false;
        self.comment = false;
        self.leading = true;
        if self.ln < self.lines.len() { self.lines[self.ln].verbatim = inside; }
    }

    fn tok(ref self, str s) {
        if !(s == ")" || s == "]" || s == "}") { self.leading = false; }
        if !self.code { self.lines[self.ln].first = s; }
        self.lines[self.ln].last = s;
        self.code = true;
    }

    fn bracket(ref self, int c) {
        let open = c == 40 || c == 91 || c == 123;
        if !open && self.leading { self.lines[self.ln].leadClose += 1; }
        ref self.lines[self.ln].evOpen.push(open);
        ref self.lines[self.ln].evCh.push(c);
        ref self.tok(byteStr(c));
    }

    fn fail(ref self, int line, str msg) : bool {
        self.errLine = line;
        self.errMsg = msg;
        false
    }
}

// scan splits the source into lines and records, per line, the code tokens
// and brackets outside strings and comments, following the bic lexer's
// rules (nestable block comments, interpolated and raw strings). It
// reports false with the error in sc.
fn scan(ref Scanner sc) : bool {
    let src = sc.src;
    let n = src.len();
    var i = 0;
    while i < n {
        let c = int(src.byteAt(i));
        let c1 = if i + 1 < n { int(src.byteAt(i + 1)) } else { -1 };
        if c == 10 {
            ref sc.newline(false);
            i += 1;
        } else if c == 32 || c == 9 || c == 13 {
            i += 1;
        } else if c == 47 && c1 == 47 {
            sc.comment = true;
            if sc.code {
                var at = i;
                while at > 0 && src.byteAt(at - 1) != 10 { at -= 1; }
                // its column in characters, not bytes
                var col = 0;
                for j in at..i {
                    if src.byteAt(j) & 0xc0 != 0x80 { col += 1; }
                }
                sc.lines[sc.ln].note = col;
            }
            while i < n && src.byteAt(i) != 10 { i += 1; }
        } else if c == 47 && c1 == 42 {
            sc.comment = true;
            let start = sc.ln;
            var depth = 0;
            loop {
                if i >= n { return ref sc.fail(start + 1, "unterminated block comment"); }
                let d = int(src.byteAt(i));
                let d1 = if i + 1 < n { int(src.byteAt(i + 1)) } else { -1 };
                if d == 47 && d1 == 42 {
                    depth += 1;
                    i += 2;
                } else if d == 42 && d1 == 47 {
                    depth -= 1;
                    i += 2;
                    if depth == 0 { break; }
                } else if d == 10 {
                    ref sc.newline(true);
                    sc.comment = true;
                    i += 1;
                } else {
                    i += 1;
                }
            }
        } else if c == 114 && c1 == 34 && (i == 0 || !isIdentB(int(src.byteAt(i - 1)))) {
            ref sc.tok("\"");
            let start = sc.ln;
            i += 2;
            loop {
                if i >= n { return ref sc.fail(start + 1, "unterminated raw string"); }
                if src.byteAt(i) == 34 {
                    i += 1;
                    break;
                }
                if src.byteAt(i) == 10 {
                    sc.lines[sc.ln].strEnd = true;
                    ref sc.newline(true);
                    sc.code = true;
                }
                i += 1;
            }
        } else if c == 34 {
            ref sc.tok("\"");
            let start = sc.ln;
            var err = "";
            i = skipString(ref sc, i, ref err);
            if err != "" { return ref sc.fail(start + 1, err); }
        } else if c == 39 {
            ref sc.tok("'");
            i += 1;
            if i < n && src.byteAt(i) == 92 {
                i += 2;
                while i < n && src.byteAt(i) != 39 && src.byteAt(i) != 10 { i += 1; }
            } else {
                while i < n && src.byteAt(i) != 39 && src.byteAt(i) != 10 { i += 1; }
            }
            if i >= n || src.byteAt(i) != 39 { return ref sc.fail(sc.ln + 1, "unterminated char literal"); }
            i += 1;
        } else if isDigitB(c) {
            let start = i;
            i += 1;
            while i < n {
                let d = int(src.byteAt(i));
                if isIdentB(d) {
                    if (d == 101 || d == 69) && i + 1 < n && (src.byteAt(i + 1) == 45 || src.byteAt(i + 1) == 43) && !src.sub(start, n).startsWith("0x") {
                        i += 2;
                        continue;
                    }
                    i += 1;
                } else if d == 46 && i + 1 < n && isDigitB(int(src.byteAt(i + 1))) {
                    i += 1;
                } else {
                    break;
                }
            }
            ref sc.tok(src.sub(start, i));
        } else if isIdentB(c) {
            let start = i;
            while i < n && isIdentB(int(src.byteAt(i))) { i += 1; }
            ref sc.tok(src.sub(start, i));
        } else if c == 40 || c == 41 || c == 91 || c == 93 || c == 123 || c == 125 {
            ref sc.bracket(c);
            i += 1;
        } else {
            let pl = punctAt(src, i);
            if pl > 0 {
                ref sc.tok(src.sub(i, i + pl));
                i += pl;
            } else {
                ref sc.tok(byteStr(c));
                i += 1;
            }
        }
    }
    ref sc.finish();
    true
}

// skipString skips the string literal starting at src[i] == '"', with its
// interpolations, and returns the index after the closing quote; newlines
// inside it start verbatim lines. An error is left in err.
fn skipString(ref Scanner sc, int i0, ref str err) : int {
    let src = sc.src;
    let n = src.len();
    var i = i0 + 1;
    loop {
        if i >= n {
            err = "unterminated string literal";
            return i;
        }
        let c = int(src.byteAt(i));
        if c == 34 { return i + 1; }
        if c == 92 {
            i += 2;
            if i - 1 < n && src.byteAt(i - 1) == 10 {
                sc.lines[sc.ln].strEnd = true;
                ref sc.newline(true);
                sc.code = true;
            }
        } else if c == 123 && i + 1 < n && src.byteAt(i + 1) == 123 {
            i += 2;
        } else if c == 123 {
            // interpolation: up to the matching '}' on the same line
            i += 1;
            var depth = 0;
            while i < n && src.byteAt(i) != 10 {
                let ch = int(src.byteAt(i));
                if ch == 34 {
                    i = skipString(ref sc, i, ref err);
                    if err != "" { return i; }
                    continue;
                }
                // a char literal or block comment: its quotes and braces
                // are not the interpolation's
                let k = skipCharOrComment(src, i);
                if k != i {
                    i = k;
                    continue;
                }
                if ch == 123 {
                    depth += 1;
                } else if ch == 125 {
                    if depth == 0 { break; }
                    depth -= 1;
                }
                i += 1;
            }
            if i < n && src.byteAt(i) == 125 { i += 1; }
        } else if c == 10 {
            sc.lines[sc.ln].strEnd = true;
            ref sc.newline(true);
            sc.code = true;
            i += 1;
        } else {
            i += 1;
        }
    }
    i
}

// skipCharOrComment is the index after the char literal or one-line block
// comment at src[i] inside an interpolation, or i when there is none there
// (the lexer's skipNested, within the interpolation's line).
fn skipCharOrComment(view str src, int i) : int {
    let n = src.len();
    let c = int(src.byteAt(i));
    if c == 39 {
        var j = i + 1;
        if j < n && src.byteAt(j) == 92 { j += 2; }
        while j < n && src.byteAt(j) != 39 && src.byteAt(j) != 10 { j += 1; }
        if j < n && src.byteAt(j) == 39 { return j + 1; }
        return i;
    }
    if c == 47 && i + 1 < n && src.byteAt(i + 1) == 42 {
        var depth = 0;
        var j = i;
        while j < n && src.byteAt(j) != 10 {
            let d = int(src.byteAt(j));
            let d1 = if j + 1 < n { int(src.byteAt(j + 1)) } else { 0 };
            if d == 47 && d1 == 42 {
                depth += 1;
                j += 2;
            } else if d == 42 && d1 == 47 {
                depth -= 1;
                j += 2;
                if depth == 0 { return j; }
            } else {
                j += 1;
            }
        }
        return i;
    }
    i
}

// ---------------------------------------------------------------- strings

fn byteStr(int c) : str {
    var b = StrBuf.new();
    ref b.writeByte(u8(c));
    b.str()
}

fn repeatStr(view str s, int n) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < n {
        ref b.write(s);
        i += 1;
    }
    b.str()
}

fn countByte(view str s, int c) : int {
    var k = 0;
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == c { k += 1; }
        i += 1;
    }
    k
}

// countStr is strings.Count for a non-empty separator.
fn countStr(view str s, view str sep) : int {
    var k = 0;
    var i = 0;
    let m = sep.len();
    while i + m <= s.len() {
        if s.sub(i, i + m) == sep {
            k += 1;
            i += m;
        } else {
            i += 1;
        }
    }
    k
}

fn replaceAll(view str s, view str old, view str with) : str {
    var b = StrBuf.new();
    var i = 0;
    let m = old.len();
    while i < s.len() {
        if i + m <= s.len() && s.byteAt(i) == old.byteAt(0) && s.sub(i, i + m) == old {
            ref b.write(with);
            i += m;
        } else {
            ref b.writeByte(s.byteAt(i));
            i += 1;
        }
    }
    b.str()
}

// splitNL is strings.Split(s, "\n").
fn splitNL(view str s) : List<str> {
    var out = List<str>();
    var start = 0;
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 10 {
            ref out.push(s.sub(start, i));
            start = i + 1;
        }
        i += 1;
    }
    ref out.push(s.sub(start, s.len()));
    out
}

fn trimRightNL(view str s) : str {
    var e = s.len();
    while e > 0 && s.byteAt(e - 1) == 10 { e -= 1; }
    s.sub(0, e)
}

// spaceLen is the length of the Unicode white space (unicode.IsSpace)
// encoded at s[i], or 0.
fn spaceLen(view str s, int i) : int {
    let c = int(s.byteAt(i));
    if c == 32 || (c >= 9 && c <= 13) { return 1; }
    if c < 128 { return 0; }
    let n = s.len();
    let c1 = if i + 1 < n { int(s.byteAt(i + 1)) } else { 0 };
    let c2 = if i + 2 < n { int(s.byteAt(i + 2)) } else { 0 };
    // U+0085, U+00A0
    if c == 194 && (c1 == 133 || c1 == 160) { return 2; }
    // U+1680
    if c == 225 && c1 == 154 && c2 == 128 { return 3; }
    // U+2000..U+200A, U+2028, U+2029, U+202F, U+205F
    if c == 226 && c1 == 128 && ((c2 >= 128 && c2 <= 138) || c2 == 168 || c2 == 169 || c2 == 175) { return 3; }
    if c == 226 && c1 == 129 && c2 == 159 { return 3; }
    // U+3000
    if c == 227 && c1 == 128 && c2 == 128 { return 3; }
    0
}

// spaceEndLen is the length of the white space rune ending just before
// s[e], or 0.
fn spaceEndLen(view str s, int e) : int {
    if e >= 1 && spaceLen(s, e - 1) == 1 { return 1; }
    if e >= 2 && int(s.byteAt(e - 2)) >= 192 && spaceLen(s, e - 2) == 2 { return 2; }
    if e >= 3 && int(s.byteAt(e - 3)) >= 224 && spaceLen(s, e - 3) == 3 { return 3; }
    0
}

// trimLeft drops the white space a line starts with.
fn trimLeft(view str s) : str {
    var a = 0;
    while a < s.len() {
        let k = spaceLen(s, a);
        if k == 0 { break; }
        a += k;
    }
    s.sub(a, s.len())
}

// trimRight drops the white space a line ends with.
fn trimRight(view str s) : str {
    var e = s.len();
    while e > 0 {
        let k = spaceEndLen(s, e);
        if k == 0 { break; }
        e -= k;
    }
    s.sub(0, e)
}

// trimSpace is strings.TrimSpace.
fn trimSpace(view str s) : str {
    var a = 0;
    while a < s.len() {
        let k = spaceLen(s, a);
        if k == 0 { break; }
        a += k;
    }
    var e = s.len();
    while e > a {
        let k = spaceEndLen(s, e);
        if k == 0 { break; }
        e -= k;
    }
    s.sub(a, e)
}

// ---------------------------------------------------------------- the command line

fn fmtUsage() : str {
    var b = StrBuf.new();
    ref b.write("usage: bic fmt [flags] [path ...]\n\n");
    ref b.write("Formats Bismuth source: indentation by nesting, continuation lines, trailing\n");
    ref b.write("whitespace and blank lines. Spacing inside lines is kept. Directories are\n");
    ref b.write("searched for .bi files. Without paths, formats stdin to stdout.\n\n");
    ref b.write("flags:\n");
    ref b.write("  -w        write the result back to each file\n");
    ref b.write("  -l        list files whose formatting differs\n");
    ref b.write("  --check   like -l, and exit with status 1 if any file differs\n");
    ref b.write("  --fix     first rewrite old syntax: function bodies after -> become\n");
    ref b.write("            fn f() : T \{ ... }, fn f() : T unsafe \{ ... } and \{ expr },\n");
    ref b.write("            and Rc<T> becomes Shared<T>\n");
    ref b.write("  --tabs    indent with tabs\n");
    ref b.write("  --indent  spaces per level (default 4)\n");
    b.str()
}

fn ewrite(view str s) unsafe {
    core.flushStdout();
    core.writeAll(2, s.cstr(), s.len());
}

// flagError prints a flag error and the usage, as Go's flag package does.
fn flagError(view str msg) : int {
    ewrite("{msg}\n");
    ewrite(fmtUsage());
    2
}

// fmtMain runs `bic fmt args...` and returns the exit code.
fn fmtMain(view List<str> args) : int {
    var write = false;
    var list = false;
    var check = false;
    var tabs = false;
    var indent = 4;
    var fix = false;
    // Go's flag package: flags end at the first non-flag argument or "--"
    var i = 0;
    while i < args.len() {
        let a = args[i];
        if a == "--" {
            i += 1;
            break;
        }
        if !a.startsWith("-") || a == "-" { break; }
        i += 1;
        var name = a.sub(1, a.len());
        if name.startsWith("-") { name = name.sub(1, name.len()); }
        if name == "" || name.startsWith("-") || name.startsWith("=") { return flagError("bad flag syntax: {a}"); }
        var value = "";
        var hasValue = false;
        let eq = name.find("=");
        if eq != null {
            value = name.sub(eq + 1, name.len());
            name = name.sub(0, eq);
            hasValue = true;
        }
        if name == "h" || name == "help" {
            ewrite(fmtUsage());
            return 2;
        }
        if name == "w" || name == "l" || name == "check" || name == "tabs" || name == "fix" {
            var v = true;
            if hasValue {
                let pb = parseBool(value);
                if pb < 0 { return flagError("invalid boolean value \"{value}\" for -{name}: parse error"); }
                v = pb == 1;
            }
            if name == "w" { write = v; }
            else if name == "l" { list = v; }
            else if name == "check" { check = v; }
            else if name == "tabs" { tabs = v; }
            else { fix = v; }
            continue;
        }
        if name == "indent" {
            if !hasValue {
                if i >= args.len() { return flagError("flag needs an argument: -{name}"); }
                value = args[i];
                i += 1;
            }
            var ok = false;
            let v = parseIntFlag(value, ref ok);
            if !ok { return flagError("invalid value \"{value}\" for flag -{name}: parse error"); }
            indent = v;
            continue;
        }
        return flagError("flag provided but not defined: -{name}");
    }
    var paths = List<str>();
    while i < args.len() {
        ref paths.push(args[i]);
        i += 1;
    }
    let opt = FmtOptions { tabSize: indent, useTabs: tabs };
    if paths.len() == 0 {
        let src = stdin.readAll();
        var input = src;
        if fix {
            var n = 0;
            var err = "";
            input = fixarrows.fixArrows("<stdin>", input, ref n, ref err);
            if err != "" {
                ewrite("bic fmt: {err}\n");
                return 1;
            }
            input = fixarrows.fixRenames("<stdin>", input, ref n);
        }
        let r = formatSrc(input, opt);
        if !r.ok {
            ewrite("<stdin>:{r.line}: {r.msg}\n");
            return 1;
        }
        if check || list {
            if r.out != src {
                print("<stdin>");
                if check { return 1; }
            }
            return 0;
        }
        printRaw(r.out);
        return 0;
    }
    var files = List<str>();
    for p in paths {
        let kind = pathKind(p);
        if kind < 0 {
            ewrite("bic fmt: stat {p}: no such file or directory\n");
            return 1;
        }
        if kind == 0 {
            ref files.push(p);
            continue;
        }
        walkDir(p, p, ref files);
    }
    var status = 0;
    for f in files {
        var src = "";
        match fs.readText(f) {
            Ok(t) => { src = t; },
            Err(e) => {
                ewrite("bic fmt: open {f}: {e}\n");
                status = 1;
                continue;
            },
        }
        var input = src;
        if fix {
            var n = 0;
            var err = "";
            input = fixarrows.fixArrows(f, input, ref n, ref err);
            if err != "" {
                ewrite("bic fmt: {err}\n");
                status = 1;
                continue;
            }
            if n > 0 && write { ewrite("{f}: rewrote {n} function body(ies)\n"); }
            input = fixarrows.fixRenames(f, input, ref n);
            if n > 0 && write { ewrite("{f}: renamed Rc to Shared {n} time(s)\n"); }
        }
        let r = formatSrc(input, opt);
        if !r.ok {
            ewrite("{f}:{r.line}: {r.msg}\n");
            status = 1;
            continue;
        }
        let changed = r.out != src;
        if write {
            if changed {
                match fs.write(f, r.out) {
                    Ok(x) => {},
                    Err(e) => {
                        ewrite("bic fmt: open {f}: {e}\n");
                        status = 1;
                    },
                }
            }
        } else if list || check {
            if changed {
                print(f);
                if check { status = 1; }
            }
        } else {
            printRaw(r.out);
        }
    }
    status
}

// parseBool is strconv.ParseBool: 1 true, 0 false, -1 an error.
fn parseBool(view str s) : int {
    if s == "1" || s == "t" || s == "T" || s == "true" || s == "TRUE" || s == "True" { return 1; }
    if s == "0" || s == "f" || s == "F" || s == "false" || s == "FALSE" || s == "False" { return 0; }
    -1
}

// parseIntFlag is strconv.ParseInt(s, 0, 64) for an int flag.
fn parseIntFlag(view str s, ref bool ok) : int {
    ok = false;
    var i = 0;
    var neg = false;
    if s.len() > 0 && (s.byteAt(0) == 43 || s.byteAt(0) == 45) {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    var base = 10;
    if s.len() - i >= 2 && s.byteAt(i) == 48 && (s.byteAt(i + 1) == 120 || s.byteAt(i + 1) == 88) {
        base = 16;
        i += 2;
    } else if s.len() - i >= 2 && s.byteAt(i) == 48 {
        base = 8;
        i += 1;
    }
    if i >= s.len() { return 0; }
    var v = 0;
    while i < s.len() {
        let c = int(s.byteAt(i)) | 32;
        var d = 99;
        if c >= 48 && c <= 57 { d = c - 48; } else if c >= 97 && c <= 102 { d = c - 87; }
        if d >= base { return 0; }
        v = v * base + d;
        i += 1;
    }
    ok = true;
    if neg { return -v; }
    v
}

// pathKind is -1 for a missing path, 1 for a directory, 0 otherwise
// (following symbolic links, as os.Stat does).
fn pathKind(view str p) : int {
    if !fs.exists(p) { return -1; }
    match fs.listDir(p) {
        Ok(names) => { return 1; },
        Err(e) => { return 0; },
    }
}

fn isSymlink(view str p) : bool { osys.isSymlink(p) }

// joinPath is filepath.Join(dir, name).
fn joinPath(view str dir, view str name) : str { cleanPath("{dir}/{name}") }

// cleanPath is filepath.Clean.
fn cleanPath(view str p) : str {
    if p == "" { return "."; }
    let rooted = p.byteAt(0) == 47;
    var parts = List<str>();
    var dotdot = 0;
    for e in p.split("/") {
        if e == "" || e == "." { continue; }
        if e == ".." {
            if parts.len() > dotdot {
                ref parts.pop();
            } else if !rooted {
                ref parts.push("..");
                dotdot += 1;
            }
            continue;
        }
        ref parts.push(e);
    }
    var b = StrBuf.new();
    if rooted { ref b.write("/"); }
    var i = 0;
    while i < parts.len() {
        if i > 0 { ref b.write("/"); }
        ref b.write(parts[i]);
        i += 1;
    }
    if b.len() == 0 { return "."; }
    b.str()
}

// walkDir is filepath.WalkDir collecting .bi files: entries in name
// order, directories starting with "." skipped (except the root), and
// symbolic links not followed.
fn walkDir(view str root, view str path, ref List<str> files) {
    match fs.listDir(path) {
        Ok(names) => {
            for n in names {
                let full = joinPath(path, n);
                var isDir = false;
                if !isSymlink(full) && pathKind(full) == 1 { isDir = true; }
                if isDir {
                    if n.startsWith(".") { continue; }
                    walkDir(root, full, ref files);
                } else if full.endsWith(".bi") {
                    ref files.push(full);
                }
            }
        },
        Err(e) => {},
    }
}
