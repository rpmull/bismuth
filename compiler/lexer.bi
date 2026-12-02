// lexer: turns source text into tokens. Tokens are kept as parallel lists
// (kind, start offset, end offset, integer value); string tokens span their
// contents between the quotes, and the parser decodes them.

import util;

const T_EOF = 0;
const T_IDENT = 1;
const T_INT = 2;
const T_STR = 3;
const T_CHAR = 4;
const T_RAW = 5;
const T_TICK = 6;
const T_FLOAT = 7;

const P_LPAREN = 10;
const P_RPAREN = 11;
const P_LBRACE = 12;
const P_RBRACE = 13;
const P_LBRACK = 14;
const P_RBRACK = 15;
const P_COMMA = 16;
const P_SEMI = 17;
const P_COLON = 18;
const P_DOT = 19;
const P_PLUS = 20;
const P_MINUS = 21;
const P_STAR = 22;
const P_SLASH = 23;
const P_PERCENT = 24;
const P_AMP = 25;
const P_PIPE = 26;
const P_CARET = 27;
const P_BANG = 28;
const P_TILDE = 29;
const P_LT = 30;
const P_GT = 31;
const P_ASSIGN = 32;
const P_QUESTION = 33;
const P_AT = 34;
const P_DOTDOT = 35;
const P_DOTDOTEQ = 36;
const P_ARROW = 37;
const P_EQ = 38;
const P_NE = 39;
const P_LE = 40;
const P_GE = 41;
const P_ANDAND = 42;
const P_OROR = 43;
const P_PLUSEQ = 44;
const P_MINUSEQ = 45;
const P_STAREQ = 46;
const P_SLASHEQ = 47;
const P_PERCENTEQ = 48;
const P_AMPEQ = 49;
const P_PIPEEQ = 50;
const P_CARETEQ = 51;
const P_SHL = 52;
const P_SHLEQ = 53;
const P_ELLIPSIS = 54;
const P_THINARROW = 55;
const P_QQ = 56;
const P_QDOT = 57;
const P_COLONCOLON = 58;

const K_LET = 100;
const K_VAR = 101;
const K_CONST = 102;
const K_FN = 103;
const K_STRUCT = 104;
const K_ENUM = 105;
const K_IMPL = 106;
const K_TYPE = 107;
const K_MATCH = 108;
const K_IF = 109;
const K_ELSE = 110;
const K_FOR = 111;
const K_WHILE = 112;
const K_IN = 113;
const K_RETURN = 114;
const K_BREAK = 115;
const K_CONTINUE = 116;
const K_IMPORT = 117;
const K_TRUE = 118;
const K_FALSE = 119;
const K_SELF = 120;
const K_REF = 121;
const K_VIEW = 122;
const K_NEW = 123;
const K_NULL = 124;
const K_DEFER = 125;
const K_UNSAFE = 126;
const K_LOOP = 127;
const K_OTHER = 128;
const K_ASYNC = 129;
const K_AWAIT = 130;
const K_SPAWN = 131;
const K_COMPTIME = 132;

struct Tokens {
    List<int> kind;
    List<int> start;
    List<int> end;
    List<int> ival;
    List<int> at;
}

fn kwMatch(view str src, int s, view str kw) : bool unsafe {
    let n = kw.len();
    var i = 0;
    let p = core.strData(src);
    let q = core.strData(kw);
    while i < n {
        if p[s + i] != q[i] { return false; }
        i += 1;
    }
    true
}

fn keywordKind(view str src, int s, int e) : int {
    let n = e - s;
    if n < 2 || n > 8 || n == 7 { return -1; }
    let c0 = int(src.byteAt(s));
    if n == 2 {
        if c0 == 102 && src.byteAt(s + 1) == 110 { return K_FN; }
        if c0 == 105 {
            let c1 = int(src.byteAt(s + 1));
            if c1 == 102 { return K_IF; }
            if c1 == 110 { return K_IN; }
        }
        return -1;
    }
    if n == 3 {
        if c0 == 108 && kwMatch(src, s, "let") { return K_LET; }
        if c0 == 118 && kwMatch(src, s, "var") { return K_VAR; }
        if c0 == 102 && kwMatch(src, s, "for") { return K_FOR; }
        if c0 == 114 && kwMatch(src, s, "ref") { return K_REF; }
        if c0 == 110 && kwMatch(src, s, "new") { return K_NEW; }
        return -1;
    }
    if n == 4 {
        if c0 == 101 {
            if kwMatch(src, s, "else") { return K_ELSE; }
            if kwMatch(src, s, "enum") { return K_ENUM; }
        } else if c0 == 105 && kwMatch(src, s, "impl") { return K_IMPL; }
        else if c0 == 116 {
            if kwMatch(src, s, "true") { return K_TRUE; }
            if kwMatch(src, s, "type") { return K_TYPE; }
        } else if c0 == 115 && kwMatch(src, s, "self") { return K_SELF; }
        else if c0 == 118 && kwMatch(src, s, "view") { return K_VIEW; }
        else if c0 == 110 && kwMatch(src, s, "null") { return K_NULL; }
        else if c0 == 108 && kwMatch(src, s, "loop") { return K_LOOP; }
        return -1;
    }
    if n == 5 {
        if c0 == 99 && kwMatch(src, s, "const") { return K_CONST; }
        if c0 == 109 && kwMatch(src, s, "match") { return K_MATCH; }
        if c0 == 119 && kwMatch(src, s, "while") { return K_WHILE; }
        if c0 == 98 && kwMatch(src, s, "break") { return K_BREAK; }
        if c0 == 102 && kwMatch(src, s, "false") { return K_FALSE; }
        if c0 == 100 && kwMatch(src, s, "defer") { return K_DEFER; }
        if c0 == 97 {
            if kwMatch(src, s, "async") { return K_ASYNC; }
            if kwMatch(src, s, "await") { return K_AWAIT; }
        }
        if c0 == 115 && kwMatch(src, s, "spawn") { return K_SPAWN; }
        return -1;
    }
    if n == 6 {
        if c0 == 115 && kwMatch(src, s, "struct") { return K_STRUCT; }
        if c0 == 114 && kwMatch(src, s, "return") { return K_RETURN; }
        if c0 == 105 && kwMatch(src, s, "import") { return K_IMPORT; }
        if c0 == 117 && kwMatch(src, s, "unsafe") { return K_UNSAFE; }
        return -1;
    }
    if c0 == 99 {
        if kwMatch(src, s, "continue") { return K_CONTINUE; }
        if kwMatch(src, s, "comptime") { return K_COMPTIME; }
    }
    -1
}

// Bytes from 128 up belong to UTF-8 encoded letters: identifiers may use them.
fn isIdentStart(int c) : bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c >= 128 }
fn isDigit(int c) : bool { c >= 48 && c <= 57 }
fn isIdentChar(int c) : bool { isIdentStart(c) || isDigit(c) }

fn hexVal(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}

struct Lexer {
    str src;
    str name;
    int i;
    Tokens toks;
    // soft: errors are recorded (the first in errOff, errMsg) instead of
    // ending the program
    bool soft;
    bool bad;
    int errOff;
    str errMsg;
    // every error in soft mode, in order (Go's lexer goes on after each)
    List<int> errOffs;
    List<str> errMsgs;
    bool ticks;
}

impl Lexer {
    fn at(view self, int k) : int {
        let j = self.i + k;
        if j < self.src.len() { int(self.src.byteAt(j)) } else { 0 }
    }

    fn fail(ref self, int off, str msg) {
        if !self.soft { util.die("{self.name}:{util.lineCol(self.src, off)}: error: {msg}"); }
        ref self.errOffs.push(off);
        ref self.errMsgs.push(msg);
        if !self.bad {
            self.bad = true;
            self.errOff = off;
            self.errMsg = msg;
        }
    }

    fn add(ref self, int kind, int s, int e, int v) {
        ref self.toks.kind.push(kind);
        ref self.toks.start.push(s);
        ref self.toks.end.push(e);
        ref self.toks.ival.push(v);
        ref self.toks.at.push(s);
    }

    fn skipSpace(ref self) {
        let n = self.src.len();
        while self.i < n {
            let c = self.at(0);
            if c == 32 || c == 10 || c == 9 || c == 13 {
                self.i += 1;
            } else if c == 47 && self.at(1) == 47 {
                while self.i < n && self.at(0) != 10 { self.i += 1; }
            } else if c == 47 && self.at(1) == 42 {
                let open = self.i;
                var depth = 0;
                while true {
                    if self.i >= n {
                        ref self.fail(open, "unterminated block comment");
                        return;
                    }
                    if self.at(0) == 47 && self.at(1) == 42 {
                        depth += 1;
                        self.i += 2;
                    } else if self.at(0) == 42 && self.at(1) == 47 {
                        depth -= 1;
                        self.i += 2;
                        if depth == 0 { break; }
                    } else {
                        self.i += 1;
                    }
                }
            } else {
                return;
            }
        }
    }

    // number scans an integer or float literal with an optional type
    // suffix (5u8, 2.0f32). An integer's value wraps to 64 bits; the parser
    // reads the suffix from the token's text.
    fn number(ref self) {
        let s = self.i;
        var v = 0;
        var isFloat = false;
        let c1 = self.at(1);
        if self.at(0) == 48 && (c1 == 120 || c1 == 88 || c1 == 98 || c1 == 66 || c1 == 111) {
            let base = if c1 == 120 || c1 == 88 { 16 } else if c1 == 111 { 8 } else { 2 };
            self.i += 2;
            while true {
                let c = self.at(0);
                if c == 95 {
                    self.i += 1;
                    continue;
                }
                let d = hexVal(c);
                // in hex, a suffix starts with i or u; f is a digit (Go's
                // lexer takes every hex digit whatever the base: soft)
                if d < 0 || (d >= base && !self.soft) { break; }
                v = v * base + d;
                self.i += 1;
            }
        } else {
            while isDigit(self.at(0)) || self.at(0) == 95 {
                if self.at(0) != 95 { v = v * 10 + (self.at(0) - 48); }
                self.i += 1;
            }
            // a fraction only when '.' is followed by a digit (4.mb, 0..10)
            if self.at(0) == 46 && isDigit(self.at(1)) {
                isFloat = true;
                self.i += 1;
                while isDigit(self.at(0)) || self.at(0) == 95 { self.i += 1; }
            }
            if self.at(0) == 101 || self.at(0) == 69 {
                var j = 1;
                if self.at(1) == 45 || self.at(1) == 43 { j = 2; }
                if isDigit(self.at(j)) {
                    isFloat = true;
                    self.i += j;
                    while isDigit(self.at(0)) { self.i += 1; }
                }
            }
        }
        // a type suffix: f32, u8, i64
        let sc = self.at(0);
        if (sc == 102 || sc == 105 || sc == 117) && isDigit(self.at(1)) {
            if sc == 102 { isFloat = true; }
            self.i += 1;
            while isDigit(self.at(0)) { self.i += 1; }
        }
        ref self.add(if isFloat { T_FLOAT } else { T_INT }, s, self.i, v);
    }

    // str scans a quoted literal; the token covers the text between the quotes.
    fn str(ref self, int quote, int kind) {
        let open = self.i;
        self.i += 1;
        let s = self.i;
        let n = self.src.len();
        while true {
            if self.i >= n {
                ref self.fail(open, "unterminated literal");
                return;
            }
            let c = self.at(0);
            if c == quote { break; }
            if c == 92 && kind != T_RAW && kind != T_TICK {
                self.i += 2;
            } else if c == 123 && kind == T_STR && self.at(1) != 123 {
                ref self.skipInterp(open);
            } else if c == 123 && kind == T_STR {
                self.i += 2;
            } else {
                self.i += 1;
            }
        }
        ref self.add(kind, s, self.i, 0);
        // the token's position is its opening quote (or the r of r"...")
        self.toks.at[self.toks.at.len() - 1] = if kind == T_RAW { open - 1 } else { open };
        self.i += 1;
    }

    // skipInterp moves past one {expr} of a string literal, including
    // strings, char literals and block comments nested in the expression.
    fn skipInterp(ref self, int open) {
        let n = self.src.len();
        let k = interpClose(self.src, self.i + 1, n, false);
        if k >= n {
            ref self.fail(open, "unterminated interpolation");
            self.i = n;
            return;
        }
        self.i = k + 1;
    }

    fn punct(ref self) {
        let s = self.i;
        let c = self.at(0);
        let d = self.at(1);
        let e = self.at(2);
        var k = -1;
        var w = 1;
        if c == 46 && d == 46 && e == 61 { k = P_DOTDOTEQ; w = 3; }
        else if c == 46 && d == 46 && e == 46 { k = P_ELLIPSIS; w = 3; }
        else if c == 60 && d == 60 && e == 61 { k = P_SHLEQ; w = 3; }
        else if c == 61 && d == 62 { k = P_ARROW; w = 2; }
        else if c == 45 && d == 62 { k = P_THINARROW; w = 2; }
        else if c == 61 && d == 61 { k = P_EQ; w = 2; }
        else if c == 33 && d == 61 { k = P_NE; w = 2; }
        else if c == 60 && d == 61 { k = P_LE; w = 2; }
        else if c == 62 && d == 61 { k = P_GE; w = 2; }
        else if c == 38 && d == 38 { k = P_ANDAND; w = 2; }
        else if c == 124 && d == 124 { k = P_OROR; w = 2; }
        else if c == 63 && d == 63 { k = P_QQ; w = 2; }
        else if c == 63 && d == 46 { k = P_QDOT; w = 2; }
        else if c == 46 && d == 46 { k = P_DOTDOT; w = 2; }
        else if c == 58 && d == 58 { k = P_COLONCOLON; w = 2; }
        else if c == 43 && d == 61 { k = P_PLUSEQ; w = 2; }
        else if c == 45 && d == 61 { k = P_MINUSEQ; w = 2; }
        else if c == 42 && d == 61 { k = P_STAREQ; w = 2; }
        else if c == 47 && d == 61 { k = P_SLASHEQ; w = 2; }
        else if c == 37 && d == 61 { k = P_PERCENTEQ; w = 2; }
        else if c == 38 && d == 61 { k = P_AMPEQ; w = 2; }
        else if c == 124 && d == 61 { k = P_PIPEEQ; w = 2; }
        else if c == 94 && d == 61 { k = P_CARETEQ; w = 2; }
        else if c == 60 && d == 60 { k = P_SHL; w = 2; }
        else {
            k = match c {
                40 => P_LPAREN,
                41 => P_RPAREN,
                123 => P_LBRACE,
                125 => P_RBRACE,
                91 => P_LBRACK,
                93 => P_RBRACK,
                44 => P_COMMA,
                59 => P_SEMI,
                58 => P_COLON,
                46 => P_DOT,
                43 => P_PLUS,
                45 => P_MINUS,
                42 => P_STAR,
                47 => P_SLASH,
                37 => P_PERCENT,
                38 => P_AMP,
                124 => P_PIPE,
                94 => P_CARET,
                33 => P_BANG,
                126 => P_TILDE,
                60 => P_LT,
                62 => P_GT,
                61 => P_ASSIGN,
                63 => P_QUESTION,
                64 => P_AT,
                _ => -1,
            };
        }
        if k < 0 {
            if self.soft {
                // Go: unexpected character 'r', skipping the whole rune
                var w = 0;
                let r = runeAt(self.src, s, ref w);
                ref self.fail(s, "unexpected character {quoteRune(r)}");
                self.i += w;
                // Go then lexes the next token straight after the white
                // space, comments included (its next2)
                while self.i < self.src.len() && (self.at(0) == 32 || self.at(0) == 10 || self.at(0) == 9 || self.at(0) == 13) { self.i += 1; }
                if self.i < self.src.len() { ref self.one(); }
                return;
            }
            ref self.fail(s, "unexpected character");
            self.i += 1;
            return;
        }
        self.i += w;
        ref self.add(k, s, self.i, 0);
    }

    // ---- Go's lexing of literals, for soft mode: the same token extents
    // and errors as the reference lexer (which goes on after an error)

    // goRaw scans r"..." from the r.
    fn goRaw(ref self) {
        let p = self.i;
        self.i += 2;
        let s = self.i;
        let n = self.src.len();
        loop {
            if self.i >= n {
                ref self.fail(p, "unterminated raw string");
                break;
            }
            if self.at(0) == 34 { break; }
            self.i += 1;
        }
        ref self.add(T_RAW, s, self.i, 0);
        self.toks.at[self.toks.at.len() - 1] = p;
        if self.i < n { self.i += 1; }
    }

    // goEscape moves past the escape at a backslash, reporting bad ones
    // (p is the literal's position).
    fn goEscape(ref self, int p) {
        self.i += 1;
        let n = self.src.len();
        if self.i >= n { return; }
        let c = self.at(0);
        if c == 110 || c == 116 || c == 114 || c == 48 || c == 92 || c == 34 || c == 39 || c == 123 || c == 125 {
            self.i += 1;
            return;
        }
        if c == 120 {
            if self.i + 2 < n && hexVal(self.at(1)) >= 0 && hexVal(self.at(2)) >= 0 {
                self.i += 3;
                return;
            }
            ref self.fail(p, "bad \\x escape");
            self.i += 1;
            return;
        }
        if c == 117 {
            if self.at(1) == 123 {
                var end = -1;
                var j = self.i;
                while j < n {
                    if self.src.byteAt(j) == 125 {
                        end = j - self.i;
                        break;
                    }
                    j += 1;
                }
                if end > 0 {
                    self.i += end + 1;
                    return;
                }
            }
            ref self.fail(p, "bad \\u escape, use \\u\{XXXX}");
            self.i += 1;
            return;
        }
        var b = StrBuf.new();
        ref b.writeChar(char(u32(c)));
        ref self.fail(self.i, "unknown escape \\{b.str()}");
        self.i += 1;
    }

    // goStr scans "..." with its interpolations.
    fn goStr(ref self) {
        let p = self.i;
        self.i += 1;
        let s = self.i;
        let n = self.src.len();
        var end = n;
        loop {
            if self.i >= n {
                ref self.fail(p, "unterminated string literal");
                end = n;
                break;
            }
            let c = self.at(0);
            if c == 34 {
                end = self.i;
                self.i += 1;
                break;
            }
            if c == 92 {
                ref self.goEscape(p);
                continue;
            }
            if c == 123 {
                if self.at(1) == 123 {
                    self.i += 2;
                    continue;
                }
                self.i += 1;
                let ep = self.i;
                let start = self.i;
                self.i = interpClose(self.src, start, n, true);
                if self.i > n { self.i = n; }
                let inner = self.src.sub(start, self.i);
                if self.at(0) != 125 {
                    ref self.fail(ep, "unterminated interpolation in string");
                } else {
                    self.i += 1;
                }
                if trimBlank(specExpr(inner)) == "" { ref self.fail(ep, "empty interpolation \{}; write \\\{ and \\\} for literal braces"); }
                continue;
            }
            self.i += 1;
        }
        ref self.add(T_STR, s, end, 0);
        self.toks.at[self.toks.at.len() - 1] = p;
    }

    // goChar scans a char literal: one character or escape, then '.
    fn goChar(ref self) {
        let p = self.i;
        self.i += 1;
        let s = self.i;
        let n = self.src.len();
        if self.i < n && self.at(0) == 92 {
            ref self.goEscape(p);
        } else if self.i < n {
            var w = 0;
            runeAt(self.src, self.i, ref w);
            self.i += w;
        }
        if self.i > n { self.i = n; }
        let e = self.i;
        if self.i >= n || self.at(0) != 39 {
            ref self.fail(p, "unterminated char literal");
        } else {
            self.i += 1;
        }
        ref self.add(T_CHAR, s, e, 0);
        self.toks.at[self.toks.at.len() - 1] = p;
    }

    fn run(ref self, bool allowTicks) {
        let n = self.src.len();
        self.ticks = allowTicks;
        while true {
            ref self.skipSpace();
            if self.i >= n { break; }
            ref self.one();
        }
        ref self.add(T_EOF, n, n, 0);
    }

    // one lexes the token at i.
    fn one(ref self) {
        let c = self.at(0);
        if self.soft && c == 114 && self.at(1) == 34 {
            ref self.goRaw();
        } else if self.soft && c == 34 {
            ref self.goStr();
        } else if self.soft && c == 39 {
            ref self.goChar();
        } else if c == 114 && self.at(1) == 34 {
            self.i += 1;
            ref self.str(34, T_RAW);
        } else if self.soft && c >= 128 {
            // Go: identifiers are Unicode letters and digits
            var w = 0;
            let r = runeAt(self.src, self.i, ref w);
            if !isLetterRune(r) {
                ref self.punct();
                return;
            }
            let s = self.i;
            loop {
                if self.i >= self.src.len() { break; }
                let d = self.at(0);
                if d < 128 {
                    if !isIdentChar(d) { break; }
                    self.i += 1;
                    continue;
                }
                var w2 = 0;
                let r2 = runeAt(self.src, self.i, ref w2);
                if !isLetterRune(r2) && !isDigitRune(r2) { break; }
                self.i += w2;
            }
            let k = keywordKind(self.src, s, self.i);
            if k >= 0 { ref self.add(k, s, self.i, 0); } else { ref self.add(T_IDENT, s, self.i, 0); }
        } else if isIdentStart(c) {
            let s = self.i;
            if self.soft {
                // ASCII start; non-ASCII letters may follow
                loop {
                    if self.i >= self.src.len() { break; }
                    let d = self.at(0);
                    if d < 128 {
                        if !isIdentChar(d) { break; }
                        self.i += 1;
                        continue;
                    }
                    var w2 = 0;
                    let r2 = runeAt(self.src, self.i, ref w2);
                    if !isLetterRune(r2) && !isDigitRune(r2) { break; }
                    self.i += w2;
                }
            } else {
                while isIdentChar(self.at(0)) { self.i += 1; }
            }
            let k = keywordKind(self.src, s, self.i);
            if k >= 0 { ref self.add(k, s, self.i, 0); } else { ref self.add(T_IDENT, s, self.i, 0); }
        } else if isDigit(c) {
            ref self.number();
        } else if c == 34 {
            ref self.str(34, T_STR);
        } else if c == 39 {
            ref self.str(39, T_CHAR);
        } else if c == 96 && self.ticks {
            ref self.str(96, T_TICK);
        } else {
            ref self.punct();
        }
    }
}

fn lex(str name, str src, bool allowTicks) : Tokens {
    var lx = newLexer(name, src, false);
    ref lx.run(allowTicks);
    mem.take(lx.toks)
}

// hasBom reports whether src starts with the UTF-8 byte order mark (EF BB
// BF), which some Windows editors and PowerShell 5 write.
fn hasBom(view str src) : bool { src.len() >= 3 && src.byteAt(0) == 0xEF && src.byteAt(1) == 0xBB && src.byteAt(2) == 0xBF }

// stripBom is src without a leading byte order mark.
fn stripBom(str src) : str { if hasBom(src) { src.sub(3, src.len()) } else { src } }

fn newLexer(str name, str src, bool soft) : Lexer {
    // a leading byte order mark is not part of the program
    let start = hasBom(src) ? 3 : 0;
    Lexer {
        src: src,
        name: name,
        i: start,
        toks: Tokens { kind: List<int>(), start: List<int>(), end: List<int>(), ival: List<int>(), at: List<int>() },
        soft: soft, bad: false, errOff: 0, errMsg: "", errOffs: List<int>(), errMsgs: List<str>(), ticks: false,
    }
}

// lexSoft lexes like lex but records the first error in err and errOff
// instead of ending the program (err is "" without one).
fn lexSoft(str name, str src, bool allowTicks, ref str err, ref int errOff) : Tokens {
    var offs = List<int>();
    var msgs = List<str>();
    let t = lexAll(name, src, allowTicks, ref offs, ref msgs);
    err = if msgs.len() > 0 { msgs[0] } else { "" };
    errOff = if offs.len() > 0 { offs[0] } else { 0 };
    t
}

// lexAll lexes as Go's lexer does, going on after errors, and leaves every
// error in offs and msgs.
fn lexAll(str name, str src, bool allowTicks, ref List<int> offs, ref List<str> msgs) : Tokens {
    var lx = newLexer(name, src, true);
    ref lx.run(allowTicks);
    offs = lx.errOffs;
    msgs = lx.errMsgs;
    mem.take(lx.toks)
}

// runeAt decodes the UTF-8 rune at s[i] (0xFFFD and width 1 for a bad byte).
fn runeAt(view str s, int i, ref int w) : int {
    let c = int(s.byteAt(i));
    w = 1;
    if c < 128 { return c; }
    var n = 0;
    var r = 0;
    var min = 0;
    if c >= 194 && c <= 223 {
        n = 2;
        r = c & 31;
        min = 128;
    } else if c >= 224 && c <= 239 {
        n = 3;
        r = c & 15;
        min = 2048;
    } else if c >= 240 && c <= 244 {
        n = 4;
        r = c & 7;
        min = 65536;
    } else {
        return 65533;
    }
    if i + n > s.len() { return 65533; }
    var k = 1;
    while k < n {
        let d = int(s.byteAt(i + k));
        if d < 128 || d > 191 { return 65533; }
        r = (r << 6) | (d & 63);
        k += 1;
    }
    if r < min || (r >= 55296 && r <= 57343) { return 65533; }
    w = n;
    r
}

// isLetterRune approximates unicode.IsLetter for non-ASCII runes (by
// blocks: letters, except the punctuation, symbol, mark and emoji blocks).
fn isLetterRune(int r) : bool {
    if r < 128 { return (r >= 97 && r <= 122) || (r >= 65 && r <= 90); }
    if r < 192 { return r == 170 || r == 181 || r == 186; }
    if r < 592 { return r != 215 && r != 247; }
    if r < 768 { return r <= 705; }
    if r < 880 { return false; }
    if r < 8192 { return true; }
    if r < 11264 { return false; }
    if r < 11776 { return true; }
    if r < 12352 { return r == 12293 || r == 12294; }
    if r < 55296 { return true; }
    if r < 63744 { return false; }
    if r < 65024 { return true; }
    if r < 65136 { return false; }
    if r < 65280 { return true; }
    if r < 65520 { return (r >= 65313 && r <= 65338) || (r >= 65345 && r <= 65370) || (r >= 65382 && r <= 65500); }
    if r < 65536 { return false; }
    if r < 114688 { return true; }
    if r >= 131072 && r < 262144 { return true; }
    false
}

// isDigitRune approximates unicode.IsDigit for non-ASCII runes.
fn isDigitRune(int r) : bool {
    (r >= 1632 && r <= 1641) || (r >= 1776 && r <= 1785) || (r >= 2406 && r <= 2415) || (r >= 65296 && r <= 65305)
}

// quoteRune is strconv.QuoteRune (Go's %q of a rune).
fn quoteRune(int r) : str {
    if r == 39 { return "'\\''"; }
    if r == 92 { return "'\\\\'"; }
    if r == 7 { return "'\\a'"; }
    if r == 8 { return "'\\b'"; }
    if r == 12 { return "'\\f'"; }
    if r == 10 { return "'\\n'"; }
    if r == 13 { return "'\\r'"; }
    if r == 9 { return "'\\t'"; }
    if r == 11 { return "'\\v'"; }
    let hexd = "0123456789abcdef";
    if r < 32 || r == 127 { return "'\\x{hexd.sub(r >> 4, (r >> 4) + 1)}{hexd.sub(r & 15, (r & 15) + 1)}'"; }
    var b = StrBuf.new();
    ref b.writeChar(char(u32(r)));
    "'{b.str()}'"
}

// skipNested is the index just past the string literal, char literal or
// block comment that starts at s[i] inside an interpolation (looking no
// further than end), so that the quotes and braces in it do not end the
// interpolation; i when s[i] starts none of them. A char literal or block
// comment not closed on its line is left to the expression's own lexing
// to report.
fn skipNested(view str s, int i, int end) : int {
    let c = int(s.byteAt(i));
    if c == 34 {
        var j = i + 1;
        while j < end {
            let d = int(s.byteAt(j));
            if d == 92 {
                j += 2;
            } else if d == 34 {
                return j + 1;
            } else if d == 123 && j + 1 < end && s.byteAt(j + 1) == 123 {
                j += 2;
            } else if d == 123 {
                j = interpClose(s, j + 1, end, false);
                if j < end { j += 1; }
            } else {
                j += 1;
            }
        }
        return end;
    }
    if c == 39 {
        var j = i + 1;
        if j < end && s.byteAt(j) == 92 { j += 2; }
        while j < end && s.byteAt(j) != 39 && s.byteAt(j) != 10 { j += 1; }
        if j < end && s.byteAt(j) == 39 { return j + 1; }
        return i;
    }
    if c == 47 && i + 1 < end && s.byteAt(i + 1) == 42 {
        var depth = 0;
        var j = i;
        while j < end && s.byteAt(j) != 10 {
            let d = int(s.byteAt(j));
            let d1 = if j + 1 < end { int(s.byteAt(j + 1)) } else { 0 };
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

// interpClose is the index of the } that closes the interpolation whose
// text starts at s[i] (just after its {), skipping nested braces, strings,
// char literals and block comments: end when there is none, or with
// stopNl the index of the first newline outside them.
fn interpClose(view str s, int i, int end, bool stopNl) : int {
    var depth = 0;
    var j = i;
    while j < end {
        let k = skipNested(s, j, end);
        if k != j {
            j = k;
            continue;
        }
        let c = int(s.byteAt(j));
        if c == 123 {
            depth += 1;
        } else if c == 125 {
            if depth == 0 { return j; }
            depth -= 1;
        } else if c == 10 && stopNl {
            return j;
        }
        j += 1;
    }
    end
}

// specExpr is the expression part of an interpolation (Go's splitSpec).
fn specExpr(view str s) : str {
    var depth = 0;
    var last = -1;
    var i = 0;
    while i < s.len() {
        let k = skipNested(s, i, s.len());
        if k != i {
            i = k;
            continue;
        }
        let c = int(s.byteAt(i));
        if c == 40 || c == 91 || c == 123 { depth += 1; }
        else if c == 41 || c == 93 || c == 125 { depth -= 1; }
        else if c == 58 && depth == 0 { last = i; }
        i += 1;
    }
    if last < 0 { return "{s}"; }
    let spec = s.sub(last + 1, s.len());
    if spec == "" { return "{s}"; }
    if spec == "hex" || spec == "HEX" || spec == "bin" || spec == "%" || spec == "?" { return s.sub(0, last); }
    var rest = spec;
    if spec.len() >= 2 && (spec.byteAt(1) == 60 || spec.byteAt(1) == 62 || spec.byteAt(1) == 94) && spec.byteAt(0) >= 32 && spec.byteAt(0) <= 126 {
        rest = spec.sub(1, spec.len());
    }
    let chars = "<>^+-#0123456789.xXbBoeEfFgG%sdhcp?";
    var k = 0;
    while k < rest.len() {
        var found = false;
        var q = 0;
        while q < chars.len() {
            if chars.byteAt(q) == rest.byteAt(k) { found = true; }
            q += 1;
        }
        if !found { return "{s}"; }
        k += 1;
    }
    s.sub(0, last)
}

fn trimBlank(view str s) : str {
    var a = 0;
    var e = s.len();
    while a < e && (s.byteAt(a) == 32 || (s.byteAt(a) >= 9 && s.byteAt(a) <= 13)) { a += 1; }
    while e > a && (s.byteAt(e - 1) == 32 || (s.byteAt(e - 1) >= 9 && s.byteAt(e - 1) <= 13)) { e -= 1; }
    s.sub(a, e)
}
