// mgo.lexer: Go source -> tokens, with Go's automatic semicolon insertion.
// Comments are kept apart (with their lines) so the parser can attach doc
// comments to declarations and statements.

const TK_EOF = 0;
const TK_IDENT = 1;
const TK_INT = 2;
const TK_FLOAT = 3;
const TK_CHAR = 4;
const TK_STRING = 5;
const TK_OP = 6;
const TK_KEYWORD = 7;
const TK_SEMI = 8;
const TK_IMAG = 9;

struct Token {
    int kind = 0;
    str text = "";
    int line = 0;
    int col = 0;
    bool auto = false;
}

struct Comment {
    int line = 0;
    int endLine = 0;
    str text = "";
}

struct LexResult {
    List<Token> tokens = List<Token>();
    List<Comment> comments = List<Comment>();
    List<str> errors = List<str>();
}

fn isKeyword(view str s) : bool {
    match s {
        "break" | "case" | "chan" | "const" | "continue" | "default" | "defer" | "else" | "fallthrough" | "for" | "func" | "go" | "goto" | "if" | "import" | "interface" | "map" | "package" | "range" | "return" | "select" | "struct" | "switch" | "type" | "var" => true,
        _ => false,
    }
}

fn isLetter(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128 }

fn isDigitB(u8 c) : bool { c >= 48 && c <= 57 }

fn isHexB(u8 c) : bool { isDigitB(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }

// needsSemi says whether a newline after this token ends the statement.
fn needsSemi(view Token t) : bool {
    if t.kind == TK_IDENT || t.kind == TK_INT || t.kind == TK_FLOAT || t.kind == TK_CHAR || t.kind == TK_STRING || t.kind == TK_IMAG { return true; }
    if t.kind == TK_KEYWORD { return t.text == "break" || t.text == "continue" || t.text == "fallthrough" || t.text == "return"; }
    if t.kind == TK_OP { return t.text == "++" || t.text == "--" || t.text == ")" || t.text == "]" || t.text == "}"; }
    false
}

const OPS3 = ["<<=", ">>=", "&^=", "...", "&&=", "||="];
const OPS2 = ["<<", ">>", "&^", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "&&", "||", "<-", "++", "--", "==", "!=", "<=", ">=", ":="];

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    0
}

fn appendRune(ref StrBuf b, int cp) {
    if cp < 0 || cp > 0x10FFFF { ref b.writeChar(char(0xFFFD)); return; }
    ref b.writeChar(char(i32(cp)));
}

// unescape decodes the escapes of a Go interpreted string or rune body.
fn unescape(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c != 92 || i + 1 >= s.len() {
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        let e = s.byteAt(i + 1);
        i += 2;
        match e {
            110 => { ref b.writeByte(10); },
            116 => { ref b.writeByte(9); },
            114 => { ref b.writeByte(13); },
            97 => { ref b.writeByte(7); },
            98 => { ref b.writeByte(8); },
            102 => { ref b.writeByte(12); },
            118 => { ref b.writeByte(11); },
            92 => { ref b.writeByte(92); },
            39 => { ref b.writeByte(39); },
            34 => { ref b.writeByte(34); },
            120 => {
                var v = 0;
                var k = 0;
                while k < 2 && i < s.len() && isHexB(s.byteAt(i)) {
                    v = v * 16 + hexVal(s.byteAt(i));
                    i += 1;
                    k += 1;
                }
                ref b.writeByte(u8.wrap(v));
            },
            117 | 85 => {
                let n = e == 117 ? 4 : 8;
                var v = 0;
                var k = 0;
                while k < n && i < s.len() && isHexB(s.byteAt(i)) {
                    v = v * 16 + hexVal(s.byteAt(i));
                    i += 1;
                    k += 1;
                }
                appendRune(ref b, v);
            },
            _ => {
                if e >= 48 && e <= 55 {
                    var v = int(e) - 48;
                    var k = 0;
                    while k < 2 && i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 55 {
                        v = v * 8 + int(s.byteAt(i)) - 48;
                        i += 1;
                        k += 1;
                    }
                    ref b.writeByte(u8.wrap(v));
                } else {
                    ref b.writeByte(e);
                }
            },
        }
    }
    b.str()
}

fn lexGo(view str src) : LexResult {
    var r = LexResult {};
    var i = 0;
    var line = 1;
    var lineStart = 0;
    let n = src.len();
    loop {
        // whitespace, newlines (with semicolon insertion) and comments
        var sawNewline = false;
        loop {
            if i >= n { break; }
            let c = src.byteAt(i);
            if c == 10 {
                sawNewline = true;
                i += 1;
                line += 1;
                lineStart = i;
                if r.tokens.len() > 0 && needsSemi(r.tokens[r.tokens.len() - 1]) {
                    ref r.tokens.push(Token { kind: TK_SEMI, text: ";", line: line - 1, auto: true });
                }
            } else if c == 32 || c == 9 || c == 13 {
                i += 1;
            } else if c == 47 && i + 1 < n && src.byteAt(i + 1) == 47 {
                let s = i + 2;
                while i < n && src.byteAt(i) != 10 { i += 1; }
                ref r.comments.push(Comment { line: line, endLine: line, text: src.sub(s, i).trimEnd() });
            } else if c == 47 && i + 1 < n && src.byteAt(i + 1) == 42 {
                let startLine = line;
                let s = i + 2;
                i += 2;
                var hadNl = false;
                while i + 1 < n && !(src.byteAt(i) == 42 && src.byteAt(i + 1) == 47) {
                    if src.byteAt(i) == 10 {
                        line += 1;
                        lineStart = i + 1;
                        hadNl = true;
                    }
                    i += 1;
                }
                let e = i;
                i = i + 2 > n ? n : i + 2;
                ref r.comments.push(Comment { line: startLine, endLine: line, text: src.sub(s, e) });
                if hadNl && r.tokens.len() > 0 && needsSemi(r.tokens[r.tokens.len() - 1]) {
                    ref r.tokens.push(Token { kind: TK_SEMI, text: ";", line: startLine, auto: true });
                }
            } else {
                break;
            }
        }
        if i >= n {
            if r.tokens.len() > 0 && needsSemi(r.tokens[r.tokens.len() - 1]) {
                ref r.tokens.push(Token { kind: TK_SEMI, text: ";", line: line, auto: true });
            }
            ref r.tokens.push(Token { kind: TK_EOF, text: "", line: line });
            break;
        }
        let col = i - lineStart + 1;
        let c = src.byteAt(i);
        if isLetter(c) {
            let s = i;
            while i < n && (isLetter(src.byteAt(i)) || isDigitB(src.byteAt(i))) { i += 1; }
            let w = src.sub(s, i);
            ref r.tokens.push(Token { kind: isKeyword(w) ? TK_KEYWORD : TK_IDENT, text: w, line: line, col: col });
            continue;
        }
        if isDigitB(c) || (c == 46 && i + 1 < n && isDigitB(src.byteAt(i + 1))) {
            let s = i;
            var isFloat = false;
            if c == 48 && i + 1 < n && (src.byteAt(i + 1) == 120 || src.byteAt(i + 1) == 88 || src.byteAt(i + 1) == 98 || src.byteAt(i + 1) == 66 || src.byteAt(i + 1) == 111 || src.byteAt(i + 1) == 79) {
                i += 2;
                while i < n && (isHexB(src.byteAt(i)) || src.byteAt(i) == 95) { i += 1; }
            } else {
                while i < n && (isDigitB(src.byteAt(i)) || src.byteAt(i) == 95) { i += 1; }
                if i < n && src.byteAt(i) == 46 {
                    isFloat = true;
                    i += 1;
                    while i < n && (isDigitB(src.byteAt(i)) || src.byteAt(i) == 95) { i += 1; }
                }
                if i < n && (src.byteAt(i) == 101 || src.byteAt(i) == 69) {
                    isFloat = true;
                    i += 1;
                    if i < n && (src.byteAt(i) == 43 || src.byteAt(i) == 45) { i += 1; }
                    while i < n && isDigitB(src.byteAt(i)) { i += 1; }
                }
            }
            var kind = isFloat ? TK_FLOAT : TK_INT;
            if i < n && src.byteAt(i) == 105 {
                i += 1;
                kind = TK_IMAG;
            }
            var text = src.sub(s, i).replace("_", "");
            // Go's legacy octal 0755 -> 0o755
            if kind == TK_INT && text.len() > 1 && text.byteAt(0) == 48 && isDigitB(text.byteAt(1)) {
                text = "0o{text.sub(1, text.len())}";
            }
            if text.startsWith("0O") { text = "0o{text.sub(2, text.len())}"; }
            if text.startsWith(".") { text = "0{text}"; }
            if text.endsWith(".") { text = "{text}0"; }
            ref r.tokens.push(Token { kind: kind, text: text, line: line, col: col });
            continue;
        }
        if c == 34 {
            let s = i + 1;
            i += 1;
            while i < n && src.byteAt(i) != 34 && src.byteAt(i) != 10 {
                if src.byteAt(i) == 92 { i += 1; }
                i += 1;
            }
            let body = src.sub(s, i > n ? n : i);
            if i >= n || src.byteAt(i) != 34 { ref r.errors.push("{line}:{col}: string literal not terminated"); }
            i += 1;
            ref r.tokens.push(Token { kind: TK_STRING, text: unescape(body), line: line, col: col });
            continue;
        }
        if c == 96 {
            let s = i + 1;
            let startLine = line;
            i += 1;
            while i < n && src.byteAt(i) != 96 {
                if src.byteAt(i) == 10 {
                    line += 1;
                    lineStart = i + 1;
                }
                i += 1;
            }
            let body = src.sub(s, i > n ? n : i).replace("\r", "");
            if i >= n { ref r.errors.push("{startLine}:{col}: raw string literal not terminated"); }
            i += 1;
            ref r.tokens.push(Token { kind: TK_STRING, text: body, line: startLine, col: col });
            continue;
        }
        if c == 39 {
            let s = i + 1;
            i += 1;
            while i < n && src.byteAt(i) != 39 && src.byteAt(i) != 10 {
                if src.byteAt(i) == 92 { i += 1; }
                i += 1;
            }
            let body = src.sub(s, i > n ? n : i);
            if i >= n || src.byteAt(i) != 39 { ref r.errors.push("{line}:{col}: rune literal not terminated"); }
            i += 1;
            ref r.tokens.push(Token { kind: TK_CHAR, text: unescape(body), line: line, col: col });
            continue;
        }
        var op = "";
        if i + 3 <= n {
            let three = src.sub(i, i + 3);
            for o in OPS3 {
                if o == three { op = three; }
            }
        }
        if op == "" && i + 2 <= n {
            let two = src.sub(i, i + 2);
            for o in OPS2 {
                if o == two { op = two; }
            }
        }
        if op == "" { op = src.sub(i, i + 1); }
        i += op.len();
        if op == ";" {
            ref r.tokens.push(Token { kind: TK_SEMI, text: ";", line: line, col: col });
        } else {
            ref r.tokens.push(Token { kind: TK_OP, text: op, line: line, col: col });
        }
    }
    r
}
