// mrust.rslexer: tokens of Rust source (comments dropped, doc comments kept
// beside the next token, attributes as `#` punctuation, lifetimes as their
// own kind, raw and byte strings decoded).

const TK_EOF = 0;
const TK_IDENT = 1;
const TK_INT = 2;
const TK_FLOAT = 3;
const TK_STR = 4;
const TK_CHAR = 5;
const TK_PUNCT = 6;
const TK_LIFETIME = 7;
const TK_BYTE_STR = 8;

struct Token {
    int kind = 0;
    str text = "";
    str suffix = "";      // numeric suffix (i32, u8, f64, usize, ...)
    int line = 0;
    int col = 0;
    bool spaceBefore = false;
    str doc = "";         // `///` doc comment lines before this token
}

struct LexResult {
    List<Token> tokens = List<Token>();
    List<str> notes = List<str>();
}

fn isIdStart(int c) : bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c >= 128 }
fn isIdPart(int c) : bool { isIdStart(c) || (c >= 48 && c <= 57) }
fn isDigit(int c) : bool { c >= 48 && c <= 57 }
fn isHex(int c) : bool { isDigit(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }

const PUNCT3 = ["<<=", ">>=", "...", "..="];
const PUNCT2 = ["::", "->", "=>", "==", "!=", "<=", "&&", "||", "+=", "-=", "*=", "/=", "%=", "^=", "&=", "|=", "..", "<<"];

struct Lexer {
    str src;
    int i = 0;
    int line = 1;
    int lineStart = 0;
}

impl Lexer {
    fn peek(view self, int k) : int {
        let j = self.i + k;
        if j < self.src.len() { int(self.src.byteAt(j)) } else { -1 }
    }

    fn bump(ref self) {
        if self.i < self.src.len() && self.src.byteAt(self.i) == 10 {
            self.line += 1;
            self.lineStart = self.i + 1;
        }
        self.i += 1;
    }
}

// escapeChar decodes one escape after a backslash at lx.i (pointing at the
// character after `\`) and appends the decoded text to b.
fn readEscape(ref Lexer lx, ref StrBuf b) {
    let c = lx.peek(0);
    lx.i += 1;
    if c == 110 { ref b.writeChar('\n'); return; }
    if c == 116 { ref b.writeChar('\t'); return; }
    if c == 114 { ref b.writeChar('\r'); return; }
    if c == 48 { ref b.writeChar('\0'); return; }
    if c == 92 { ref b.writeChar('\\'); return; }
    if c == 39 { ref b.writeChar('\''); return; }
    if c == 34 { ref b.writeChar('"'); return; }
    if c == 120 {
        // \xNN
        let h = lx.src.sub(lx.i, min(lx.i + 2, lx.src.len()));
        lx.i += 2;
        let v = "0x{h}".parseInt().or(63);
        ref b.writeChar(char(u32(v)));
        return;
    }
    if c == 117 {
        // \u{XXXX}
        if lx.peek(0) == 123 {
            lx.i += 1;
            let start = lx.i;
            while lx.i < lx.src.len() && lx.src.byteAt(lx.i) != 125 { lx.i += 1; }
            let h = lx.src.sub(start, lx.i).replace("_", "");
            lx.i += 1;
            let v = "0x{h}".parseInt().or(63);
            ref b.writeChar(char(u32(v)));
        }
        return;
    }
    if c == 10 {
        // line continuation: skip the newline and leading whitespace
        lx.line += 1;
        lx.lineStart = lx.i;
        while lx.i < lx.src.len() {
            let d = lx.src.byteAt(lx.i);
            if d == 32 || d == 9 || d == 13 || d == 10 {
                if d == 10 {
                    lx.line += 1;
                    lx.lineStart = lx.i + 1;
                }
                lx.i += 1;
            } else {
                break;
            }
        }
        return;
    }
    ref b.writeByte(u8(c));
}

fn lexRust(view str src) : LexResult {
    var res = LexResult {};
    var lx = Lexer { src: src };
    var space = true;
    var doc = StrBuf.new();
    // shebang
    if src.startsWith("#!") && !src.startsWith("#![") {
        while lx.i < src.len() && src.byteAt(lx.i) != 10 { lx.i += 1; }
    }
    while lx.i < src.len() {
        let c = int(src.byteAt(lx.i));
        if c == 32 || c == 9 || c == 13 || c == 10 {
            ref lx.bump();
            space = true;
            continue;
        }
        if c == 47 && lx.peek(1) == 47 {
            // line comment; `///` (not `////`) is a doc comment
            let isDoc = lx.peek(2) == 47 && lx.peek(3) != 47;
            let isInnerDoc = lx.peek(2) == 33;
            let start = lx.i + 3;
            while lx.i < src.len() && src.byteAt(lx.i) != 10 { lx.i += 1; }
            if isDoc {
                var t = src.sub(start, lx.i);
                if t.startsWith(" ") { t = t.sub(1, t.len()); }
                ref doc.write(t);
                ref doc.writeChar('\n');
            } else if isInnerDoc {
                // module docs: dropped
            }
            space = true;
            continue;
        }
        if c == 47 && lx.peek(1) == 42 {
            var depth = 0;
            loop {
                if lx.i >= src.len() { break; }
                if lx.peek(0) == 47 && lx.peek(1) == 42 {
                    depth += 1;
                    lx.i += 2;
                } else if lx.peek(0) == 42 && lx.peek(1) == 47 {
                    depth -= 1;
                    lx.i += 2;
                    if depth == 0 { break; }
                } else {
                    ref lx.bump();
                }
            }
            space = true;
            continue;
        }
        var tok = Token { line: lx.line, col: lx.i - lx.lineStart + 1, spaceBefore: space };
        if doc.len() > 0 {
            tok.doc = doc.str();
            doc = StrBuf.new();
        }
        space = false;
        let start = lx.i;

        // raw strings r"..." r#"..."#, byte strings b"..", br"..", byte chars b'x'
        if (c == 114 && (lx.peek(1) == 34 || (lx.peek(1) == 35 && (lx.peek(2) == 34 || lx.peek(2) == 35))))
            || (c == 98 && lx.peek(1) == 114 && (lx.peek(2) == 34 || lx.peek(2) == 35)) {
            lx.i += c == 98 ? 2 : 1;
            var hashes = 0;
            while lx.peek(0) == 35 {
                hashes += 1;
                lx.i += 1;
            }
            lx.i += 1; // opening quote
            let bodyStart = lx.i;
            loop {
                if lx.i >= src.len() { break; }
                if src.byteAt(lx.i) == 34 {
                    var k = 0;
                    while k < hashes && lx.peek(1 + k) == 35 { k += 1; }
                    if k == hashes { break; }
                }
                ref lx.bump();
            }
            tok.text = src.sub(bodyStart, min(lx.i, src.len()));
            lx.i += 1 + hashes;
            tok.kind = c == 98 ? TK_BYTE_STR : TK_STR;
            ref res.tokens.push(tok);
            continue;
        }
        if c == 34 || (c == 98 && lx.peek(1) == 34) {
            if c == 98 { lx.i += 1; }
            lx.i += 1;
            var b = StrBuf.new();
            while lx.i < src.len() && src.byteAt(lx.i) != 34 {
                let d = src.byteAt(lx.i);
                if d == 92 {
                    lx.i += 1;
                    readEscape(ref lx, ref b);
                } else {
                    if d == 10 {
                        lx.line += 1;
                        lx.lineStart = lx.i + 1;
                    }
                    ref b.writeByte(d);
                    lx.i += 1;
                }
            }
            lx.i += 1;
            tok.text = b.str();
            tok.kind = c == 98 ? TK_BYTE_STR : TK_STR;
            ref res.tokens.push(tok);
            continue;
        }
        if c == 39 || (c == 98 && lx.peek(1) == 39) {
            // char literal or lifetime
            let off = c == 98 ? 1 : 0;
            let c1 = lx.peek(off + 1);
            let isChar = c1 == 92 || lx.peek(off + 2) == 39 || (c1 >= 128 && !isIdStart(lx.peek(off + 2)));
            if isChar || c == 98 {
                lx.i += off + 1;
                var b = StrBuf.new();
                if src.byteAt(lx.i) == 92 {
                    lx.i += 1;
                    readEscape(ref lx, ref b);
                } else {
                    // one UTF-8 character
                    let d = int(src.byteAt(lx.i));
                    var n = 1;
                    if d >= 240 { n = 4; } else if d >= 224 { n = 3; } else if d >= 192 { n = 2; }
                    ref b.write(src.sub(lx.i, min(lx.i + n, src.len())));
                    lx.i += n;
                }
                if lx.peek(0) == 39 { lx.i += 1; }
                tok.text = b.str();
                tok.kind = TK_CHAR;
                if c == 98 { tok.suffix = "u8"; }
                ref res.tokens.push(tok);
                continue;
            }
            lx.i += 1;
            let ls = lx.i;
            while lx.i < src.len() && isIdPart(int(src.byteAt(lx.i))) { lx.i += 1; }
            tok.text = src.sub(ls, lx.i);
            tok.kind = TK_LIFETIME;
            ref res.tokens.push(tok);
            continue;
        }
        if isIdStart(c) {
            // raw identifiers r#name
            if c == 114 && lx.peek(1) == 35 && isIdStart(lx.peek(2)) { lx.i += 2; }
            let is0 = lx.i;
            while lx.i < src.len() && isIdPart(int(src.byteAt(lx.i))) { lx.i += 1; }
            tok.text = src.sub(is0, lx.i);
            tok.kind = TK_IDENT;
            ref res.tokens.push(tok);
            continue;
        }
        if isDigit(c) {
            var isFloat = false;
            if c == 48 && (lx.peek(1) == 120 || lx.peek(1) == 111 || lx.peek(1) == 98) {
                lx.i += 2;
                while lx.i < src.len() && (isHex(int(src.byteAt(lx.i))) || src.byteAt(lx.i) == 95) {
                    // `b` of a 0b literal's suffix can't be hex-digit confused: suffixes start with i/u
                    lx.i += 1;
                }
            } else {
                while lx.i < src.len() && (isDigit(int(src.byteAt(lx.i))) || src.byteAt(lx.i) == 95) { lx.i += 1; }
                // fraction: `1.5` but not `1..2` nor `1.foo()`
                if lx.peek(0) == 46 && lx.peek(1) != 46 && !isIdStart(lx.peek(1)) {
                    isFloat = true;
                    lx.i += 1;
                    while lx.i < src.len() && (isDigit(int(src.byteAt(lx.i))) || src.byteAt(lx.i) == 95) { lx.i += 1; }
                }
                if lx.peek(0) == 101 || lx.peek(0) == 69 {
                    let k = lx.peek(1) == 43 || lx.peek(1) == 45 ? 2 : 1;
                    if isDigit(lx.peek(k)) {
                        isFloat = true;
                        lx.i += k;
                        while lx.i < src.len() && (isDigit(int(src.byteAt(lx.i))) || src.byteAt(lx.i) == 95) { lx.i += 1; }
                    }
                }
            }
            var num = src.sub(start, lx.i);
            // suffix
            if lx.i < src.len() && isIdStart(int(src.byteAt(lx.i))) {
                let ss = lx.i;
                while lx.i < src.len() && isIdPart(int(src.byteAt(lx.i))) { lx.i += 1; }
                tok.suffix = src.sub(ss, lx.i);
                if tok.suffix == "f32" || tok.suffix == "f64" { isFloat = true; }
            }
            if num.endsWith("_") { num = num.sub(0, num.len() - 1); }
            tok.text = num;
            tok.kind = isFloat ? TK_FLOAT : TK_INT;
            ref res.tokens.push(tok);
            continue;
        }
        // punctuation
        var p = "";
        if lx.i + 3 <= src.len() {
            let s3 = src.sub(lx.i, lx.i + 3);
            for q in PUNCT3 {
                if q == s3 { p = q; }
            }
        }
        if p == "" && lx.i + 2 <= src.len() {
            let s2 = src.sub(lx.i, lx.i + 2);
            for q in PUNCT2 {
                if q == s2 { p = q; }
            }
        }
        if p == "" { p = src.sub(lx.i, lx.i + 1); }
        // `>>`, `>=`, `>>=` are lexed as separate `>` so generics close; the
        // parser joins adjacent ones. `<<=` likewise stays whole.
        lx.i += p.len();
        tok.text = p;
        tok.kind = TK_PUNCT;
        ref res.tokens.push(tok);
    }
    ref res.tokens.push(Token { kind: TK_EOF, line: lx.line, spaceBefore: true });
    res
}
