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

fn keywords() : util.StrMap {
    var m = util.StrMap.new();
    ref m.put("let", K_LET);
    ref m.put("var", K_VAR);
    ref m.put("const", K_CONST);
    ref m.put("fn", K_FN);
    ref m.put("struct", K_STRUCT);
    ref m.put("enum", K_ENUM);
    ref m.put("impl", K_IMPL);
    ref m.put("type", K_TYPE);
    ref m.put("match", K_MATCH);
    ref m.put("if", K_IF);
    ref m.put("else", K_ELSE);
    ref m.put("for", K_FOR);
    ref m.put("while", K_WHILE);
    ref m.put("in", K_IN);
    ref m.put("return", K_RETURN);
    ref m.put("break", K_BREAK);
    ref m.put("continue", K_CONTINUE);
    ref m.put("import", K_IMPORT);
    ref m.put("true", K_TRUE);
    ref m.put("false", K_FALSE);
    ref m.put("self", K_SELF);
    ref m.put("ref", K_REF);
    ref m.put("view", K_VIEW);
    ref m.put("new", K_NEW);
    ref m.put("null", K_NULL);
    ref m.put("defer", K_DEFER);
    ref m.put("unsafe", K_UNSAFE);
    ref m.put("loop", K_LOOP);
    ref m.put("async", K_ASYNC);
    ref m.put("await", K_AWAIT);
    ref m.put("spawn", K_SPAWN);
    ref m.put("comptime", K_COMPTIME);
    m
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
    util.StrMap kw;
    // soft: errors are recorded (the first in errOff, errMsg) instead of
    // ending the program
    bool soft;
    bool bad;
    int errOff;
    str errMsg;
}

impl Lexer {
    fn at(view self, int k) : int {
        let j = self.i + k;
        if j < self.src.len() { int(self.src.byteAt(j)) } else { 0 }
    }

    fn fail(ref self, int off, str msg) {
        if !self.soft { util.die("{self.name}:{util.lineCol(self.src, off)}: error: {msg}"); }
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
                // in hex, a suffix starts with i or u; f is a digit
                if d < 0 || d >= base { break; }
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
    // strings nested in the expression.
    fn skipInterp(ref self, int open) {
        self.i += 1;
        var depth = 0;
        var inStr = false;
        let n = self.src.len();
        while true {
            if self.i >= n {
                ref self.fail(open, "unterminated interpolation");
                return;
            }
            let ch = self.at(0);
            if inStr {
                if ch == 92 { self.i += 1; } else if ch == 34 { inStr = false; }
            } else if ch == 34 {
                inStr = true;
            } else if ch == 123 {
                depth += 1;
            } else if ch == 125 {
                if depth == 0 {
                    self.i += 1;
                    return;
                }
                depth -= 1;
            }
            self.i += 1;
        }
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
            ref self.fail(s, "unexpected character");
            self.i += 1;
            return;
        }
        self.i += w;
        ref self.add(k, s, self.i, 0);
    }

    fn run(ref self, bool allowTicks) {
        let n = self.src.len();
        while true {
            ref self.skipSpace();
            if self.i >= n { break; }
            let c = self.at(0);
            if c == 114 && self.at(1) == 34 {
                self.i += 1;
                ref self.str(34, T_RAW);
            } else if isIdentStart(c) {
                let s = self.i;
                while isIdentChar(self.at(0)) { self.i += 1; }
                let k = self.kw.get(self.src.sub(s, self.i));
                if k >= 0 { ref self.add(k, s, self.i, 0); } else { ref self.add(T_IDENT, s, self.i, 0); }
            } else if isDigit(c) {
                ref self.number();
            } else if c == 34 {
                ref self.str(34, T_STR);
            } else if c == 39 {
                ref self.str(39, T_CHAR);
            } else if c == 96 && allowTicks {
                ref self.str(96, T_TICK);
            } else {
                ref self.punct();
            }
        }
        ref self.add(T_EOF, n, n, 0);
    }
}

fn lex(str name, str src, bool allowTicks) : Tokens {
    var lx = newLexer(name, src, false);
    ref lx.run(allowTicks);
    lx.toks
}

fn newLexer(str name, str src, bool soft) : Lexer {
    Lexer {
        src: src,
        name: name,
        i: 0,
        toks: Tokens { kind: List<int>(), start: List<int>(), end: List<int>(), ival: List<int>(), at: List<int>() },
        kw: keywords(),
        soft: soft, bad: false, errOff: 0, errMsg: "",
    }
}

// lexSoft lexes like lex but records the first error in err and errOff
// instead of ending the program (err is "" without one).
fn lexSoft(str name, str src, bool allowTicks, ref str err, ref int errOff) : Tokens {
    var lx = newLexer(name, src, true);
    ref lx.run(allowTicks);
    err = lx.errMsg;
    errOff = lx.errOff;
    lx.toks
}
