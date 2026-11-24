// lists: the BiMakeLists.txt language, which is CMake's: a file is a
// sequence of command invocations, name(arg arg ...), with # comments,
// "quoted" and [[bracket]] arguments and ${var} references. This module
// splits a file into commands; eval.bi runs them.

// how an argument was written: unquoted arguments split into a list at
// their semicolons once expanded, quoted ones stay one argument, and
// bracket arguments are taken as written (no escapes, no ${})
enum ArgKind { Unquoted, Quoted, Bracket }

struct Arg {
    str text = "";           // as written, between its quotes or brackets
    ArgKind kind = .Unquoted;
}

struct Command {
    str name = "";           // lower case: command names ignore case
    List<Arg> args = List<Arg>();
    str file = "";
    int line = 0;
    int col = 0;
}

struct Diag {
    str file = "";
    int line = 0;
    int col = 0;
    str msg = "";
    bool warn = false;

    // format is the compiler's form, file:line:col: error: msg, so an
    // editor's problem matcher reads both
    fn text(view self) : str {
        let kind = self.warn ? "warning" : "error";
        if self.line <= 0 { return "{self.file}: {kind}: {self.msg}"; }
        "{self.file}:{self.line}:{self.col}: {kind}: {self.msg}"
    }
}

struct Lexer {
    str src = "";
    str file = "";
    int i = 0;
    int line = 1;
    int lineStart = 0;

    fn col(view self) : int { self.i - self.lineStart + 1 }
    fn at(view self, int k) : int { self.i + k < self.src.len() ? int(self.src.byteAt(self.i + k)) : -1 }
    fn eof(view self) : bool { self.i >= self.src.len() }

    fn bump(ref self) {
        if self.src.byteAt(self.i) == 10 {
            self.line += 1;
            self.lineStart = self.i + 1;
        }
        self.i += 1;
    }

    // bracketOpen is the length of a [==[ opener at the cursor (its = count
    // in eq), or 0
    fn bracketOpen(view self, ref int eq) : int {
        if self.at(0) != 91 { return 0; }
        var k = 1;
        while self.at(k) == 61 { k += 1; }
        if self.at(k) != 91 { return 0; }
        eq = k - 1;
        k + 1
    }

    // bracketBody reads a bracket's text up to its ]==] closer
    fn bracketBody(ref self, int eq, ref List<Diag> diags) : str {
        let start = self.i;
        let line = self.line;
        while !self.eof() {
            if self.at(0) == 93 {
                var k = 1;
                while k <= eq && self.at(k) == 61 { k += 1; }
                if k == eq + 1 && self.at(k) == 93 {
                    var text = self.src.sub(start, self.i);
                    for _ in 0..(eq + 2) { ref self.bump(); }
                    // a newline right after the opener is not part of the text
                    if text.startsWith("\r\n") { text = text.sub(2, text.len()); } else if text.startsWith("\n") { text = text.sub(1, text.len()); }
                    return text;
                }
            }
            ref self.bump();
        }
        ref diags.push(Diag { file: self.file, line: line, col: 1, msg: "unterminated bracket: no closing ]{"=".repeat(eq)}]" });
        self.src.sub(start, self.i)
    }

    // skipSpace skips blanks, newlines and comments
    fn skipSpace(ref self, ref List<Diag> diags) {
        while !self.eof() {
            let c = self.at(0);
            if c == 32 || c == 9 || c == 10 || c == 13 {
                ref self.bump();
            } else if c == 35 {
                ref self.bump();
                var eq = 0;
                let n = self.bracketOpen(ref eq);
                if n > 0 {
                    for _ in 0..n { ref self.bump(); }
                    ref self.bracketBody(eq, ref diags);
                } else {
                    while !self.eof() && self.at(0) != 10 { ref self.bump(); }
                }
            } else {
                return;
            }
        }
    }
}

fn isIdentStart(int c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
fn isIdent(int c) : bool { isIdentStart(c) || (c >= 48 && c <= 57) }

// parse splits a BiMakeLists.txt into its commands; syntax errors go to
// diags and end the parse.
fn parse(view str src, view str file, ref List<Diag> diags) : List<Command> {
    var out = List<Command>();
    var lx = Lexer { src: "{src}", file: "{file}" };
    // a byte order mark at the start is not text
    if src.startsWith("\u{feff}") { lx.i = 3; }
    loop {
        ref lx.skipSpace(ref diags);
        if lx.eof() { break; }
        let line = lx.line;
        let col = lx.col();
        if !isIdentStart(lx.at(0)) {
            ref diags.push(Diag { file: "{file}", line: line, col: col, msg: "expected a command name, found {char(u32(lx.at(0)))}" });
            return out;
        }
        let start = lx.i;
        while !lx.eof() && isIdent(lx.at(0)) { ref lx.bump(); }
        let name = src.sub(start, lx.i).toAsciiLower();
        while lx.at(0) == 32 || lx.at(0) == 9 { ref lx.bump(); }
        if lx.at(0) != 40 {
            ref diags.push(Diag { file: "{file}", line: line, col: col, msg: "expected ( after {name}" });
            return out;
        }
        ref lx.bump();
        var args = List<Arg>();
        var depth = 0;
        var closed = false;
        while !closed {
            ref lx.skipSpace(ref diags);
            if lx.eof() {
                ref diags.push(Diag { file: "{file}", line: line, col: col, msg: "{name}( has no closing )" });
                return out;
            }
            let c = lx.at(0);
            if c == 41 {
                ref lx.bump();
                if depth == 0 {
                    closed = true;
                } else {
                    depth -= 1;
                    ref args.push(Arg { text: ")" });
                }
            } else if c == 40 {
                // nested parentheses are arguments of their own, as if() groups with them
                ref lx.bump();
                depth += 1;
                ref args.push(Arg { text: "(" });
            } else if c == 34 {
                ref lx.bump();
                let qline = lx.line;
                var b = StrBuf.new();
                var done = false;
                while !lx.eof() && !done {
                    let q = lx.at(0);
                    if q == 92 && lx.at(1) >= 0 {
                        // keep escapes for expansion, except a line continuation
                        if lx.at(1) == 10 {
                            ref lx.bump();
                            ref lx.bump();
                        } else if lx.at(1) == 13 && lx.at(2) == 10 {
                            ref lx.bump();
                            ref lx.bump();
                            ref lx.bump();
                        } else {
                            ref b.writeByte(92);
                            ref lx.bump();
                            ref b.writeByte(lx.src.byteAt(lx.i));
                            ref lx.bump();
                        }
                    } else if q == 34 {
                        ref lx.bump();
                        done = true;
                    } else {
                        ref b.writeByte(lx.src.byteAt(lx.i));
                        ref lx.bump();
                    }
                }
                if !done {
                    ref diags.push(Diag { file: "{file}", line: qline, col: 1, msg: "unterminated quoted argument" });
                    return out;
                }
                ref args.push(Arg { text: b.str(), kind: .Quoted });
            } else {
                var eq = 0;
                let n = lx.bracketOpen(ref eq);
                if n > 0 {
                    for _ in 0..n { ref lx.bump(); }
                    let text = ref lx.bracketBody(eq, ref diags);
                    ref args.push(Arg { text: text, kind: .Bracket });
                } else {
                    // unquoted: up to a blank, a parenthesis, a quote or a comment;
                    // ${...} may hold any of those but a blank
                    var b = StrBuf.new();
                    var refDepth = 0;
                    while !lx.eof() {
                        let u = lx.at(0);
                        if u == 92 && lx.at(1) >= 0 {
                            ref b.writeByte(92);
                            ref lx.bump();
                            ref b.writeByte(lx.src.byteAt(lx.i));
                            ref lx.bump();
                            continue;
                        }
                        if u == 36 && lx.at(1) == 123 { refDepth += 1; }
                        if u == 125 && refDepth > 0 { refDepth -= 1; }
                        if u == 32 || u == 9 || u == 10 || u == 13 { break; }
                        if refDepth == 0 && (u == 40 || u == 41 || u == 35 || (u == 34 && b.len() == 0)) { break; }
                        ref b.writeByte(lx.src.byteAt(lx.i));
                        ref lx.bump();
                    }
                    ref args.push(Arg { text: b.str() });
                }
            }
        }
        ref out.push(Command { name: name, args: args, file: "{file}", line: line, col: col });
    }
    out
}
