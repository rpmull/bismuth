// mc.lex: tokens of preprocessed C for `bic transpile --lang c`.
//
// The input has been through the C preprocessor (`cc -E`), so there are no
// directives left but line markers (`# 12 "file.c"`), which set the file and
// line the following tokens came from.

const TK_IDENT = 1;
const TK_PUNCT = 2;
const TK_NUM = 3;
const TK_STR = 4;
const TK_CHAR = 5;
const TK_EOF = 6;

struct Token {
    int kind = 0;
    str text = "";
    int file = 0;
    int line = 0;
    // numbers
    bool isFloat = false;
    i64 ival = 0;
    f64 fval = 0.0;
    int numKind = 0;            // mc.ast type kind of the literal (int, long, float, double)
    bool numUnsigned = false;
    // string literals: the bytes, without the terminating 0
    List<u8> bytes = List<u8>();
    int charWidth = 1;          // 1, or 2/4 for u"" U"" L""
}

// PackAt: from token tok on, #pragma pack holds members to align bytes (0: no limit).
struct PackAt {
    int tok = 0;
    int align = 0;
}

struct Lexer {
    List<Token> toks = List<Token>();
    List<PackAt> packs = List<PackAt>();
    List<int> packStack = List<int>();
    List<str> files = List<str>();
    str err = "";
}

fn isIdStart(int c) : bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c == 36 }
fn isIdChar(int c) : bool { isIdStart(c) || (c >= 48 && c <= 57) }
fn isDigit(int c) : bool { c >= 48 && c <= 57 }
fn hexVal(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}

const PUNCTS3 = ["<<=", ">>=", "..."];
const PUNCTS2 = ["==", "!=", "<=", ">=", "->", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "&&", "||", "++", "--", "<<", ">>", "##"];

fn fileIndex(ref Lexer lx, str name) : int {
    for i, f in lx.files {
        if f == name { return i; }
    }
    ref lx.files.push(name);
    lx.files.len() - 1
}

// pragmaPack takes what is between the parentheses of a #pragma pack:
// nothing, n, push, push and n, or pop. A name after push or pop is ignored.
fn pragmaPack(ref Lexer lx, view str args) {
    var align = lx.packs.len() > 0 ? lx.packs[lx.packs.len() - 1].align : 0;
    let words = args.split(",");
    if args.trim() == "" { align = 0; }
    for w0 in words {
        let w = w0.trim();
        if w == "push" { ref lx.packStack.push(align); }
        if w == "pop" { align = ref lx.packStack.pop() ?? 0; }
        if w != "" && isDigit(int(w.byteAt(0))) { align = w.parseInt().or(0); }
    }
    ref lx.packs.push(PackAt { tok: lx.toks.len(), align: align });
}

// tokenize splits preprocessed C into tokens, with a 4-byte wchar_t.
fn tokenize(view str src) : Lexer { tokenizeWith(src, 4) }

// tokenizeWith is tokenize with wchar_t of wcharWidth bytes: 2 for code
// built with -fshort-wchar (Windows code such as Wine), where L"..." holds
// UTF-16 units.
fn tokenizeWith(view str src, int wcharWidth) : Lexer {
    var lx = Lexer {};
    ref lx.files.push("<input>");
    var file = 0;
    var line = 1;
    let n = src.len();
    var i = 0;
    var bol = true;             // at the beginning of a line
    while i < n {
        let c = int(src.byteAt(i));
        if c == 10 {
            line += 1;
            bol = true;
            i += 1;
            continue;
        }
        if c == 32 || c == 9 || c == 13 || c == 12 || c == 11 {
            i += 1;
            continue;
        }
        if c == 35 && bol {
            // line marker: # 12 "file.c" 1 2   or   #line 12 "file.c"
            var j = i + 1;
            while j < n && src.byteAt(j) != 10 { j += 1; }
            var text = src.sub(i + 1, j).trim();
            if text.startsWith("pragma") {
                let p = text.sub(6, text.len()).trim();
                let open = p.find("(");
                let close = p.rfind(")");
                if p.startsWith("pack") && open != null && close != null && p.sub(4, open).trim() == "" {
                    pragmaPack(ref lx, p.sub(open + 1, close));
                }
                i = j;
                continue;
            }
            if text.startsWith("line") { text = text.sub(4, text.len()).trim(); }
            var k = 0;
            var num = 0;
            var got = false;
            while k < text.len() && isDigit(int(text.byteAt(k))) {
                num = num * 10 + int(text.byteAt(k)) - 48;
                k += 1;
                got = true;
            }
            if got {
                let q = text.find("\"", 0);
                if q != null {
                    let q2 = text.find("\"", q + 1);
                    if q2 != null { file = fileIndex(ref lx, text.sub(q + 1, q2)); }
                }
                line = num - 1;     // the newline that ends the marker adds one
            }
            i = j;
            continue;
        }
        bol = false;
        if c == 47 && i + 1 < n && src.byteAt(i + 1) == 47 {
            while i < n && src.byteAt(i) != 10 { i += 1; }
            continue;
        }
        if c == 47 && i + 1 < n && src.byteAt(i + 1) == 42 {
            var j = i + 2;
            while j + 1 < n && !(src.byteAt(j) == 42 && src.byteAt(j + 1) == 47) {
                if src.byteAt(j) == 10 { line += 1; }
                j += 1;
            }
            i = j + 2;
            continue;
        }
        // string and character literals, with an optional prefix
        var pre = 0;
        if (c == 76 || c == 117 || c == 85) && i + 1 < n && (src.byteAt(i + 1) == 34 || src.byteAt(i + 1) == 39) { pre = 1; }
        if c == 117 && i + 2 < n && src.byteAt(i + 1) == 56 && src.byteAt(i + 2) == 34 { pre = 2; }
        let qc = i + pre < n ? int(src.byteAt(i + pre)) : 0;
        if qc == 34 || qc == 39 {
            var width = 1;
            if pre == 1 { width = c == 117 ? 2 : (c == 76 ? wcharWidth : 4); }
            var tok = Token { kind: qc == 34 ? TK_STR : TK_CHAR, file: file, line: line, charWidth: width };
            var j = i + pre + 1;
            var List<int> cps = List<int>();
            while j < n && int(src.byteAt(j)) != qc {
                var v = int(src.byteAt(j));
                if v == 92 {
                    j += 1;
                    let e = int(src.byteAt(j));
                    if e == 110 { v = 10; j += 1; }
                    else if e == 116 { v = 9; j += 1; }
                    else if e == 114 { v = 13; j += 1; }
                    else if e == 48 && !(j + 1 < n && isDigit(int(src.byteAt(j + 1)))) { v = 0; j += 1; }
                    else if e == 97 { v = 7; j += 1; }
                    else if e == 98 { v = 8; j += 1; }
                    else if e == 102 { v = 12; j += 1; }
                    else if e == 118 { v = 11; j += 1; }
                    else if e == 101 { v = 27; j += 1; }
                    else if e == 120 {
                        j += 1;
                        v = 0;
                        while j < n && hexVal(int(src.byteAt(j))) >= 0 { v = v * 16 + hexVal(int(src.byteAt(j))); j += 1; }
                    } else if e == 117 || e == 85 {
                        let cnt = e == 117 ? 4 : 8;
                        j += 1;
                        v = 0;
                        var m = 0;
                        while m < cnt && j < n { v = v * 16 + hexVal(int(src.byteAt(j))); j += 1; m += 1; }
                        v = v | 0x40000000;     // a code point: encode as UTF-8 below
                    } else if e >= 48 && e <= 55 {
                        v = 0;
                        var m = 0;
                        while m < 3 && j < n && int(src.byteAt(j)) >= 48 && int(src.byteAt(j)) <= 55 { v = v * 8 + int(src.byteAt(j)) - 48; j += 1; m += 1; }
                    } else { v = e; j += 1; }
                    ref cps.push(v);
                    continue;
                }
                ref cps.push(v);
                j += 1;
            }
            i = j + 1;
            if qc == 39 {
                var v = 0;
                if cps.len() > 0 { v = cps[0] & 0x3fffffff; }
                if width == 1 && cps.len() > 0 && (cps[0] & 0x40000000) == 0 {
                    // plain char: signed byte; multi-char constants are big-endian ints
                    if cps.len() == 1 {
                        v = cps[0] & 255;
                        if v >= 128 { v -= 256; }
                    } else {
                        v = 0;
                        for x in cps { v = (v << 8) | (x & 255); }
                    }
                }
                tok.ival = v;
                tok.numKind = 5;    // int
                ref lx.toks.push(tok);
                continue;
            }
            for x in cps {
                if (x & 0x40000000) != 0 || width > 1 {
                    let cp = x & 0x3fffffff;
                    if width == 1 {
                        utf8(ref tok.bytes, cp);
                    } else {
                        // wide: little-endian units of charWidth bytes
                        var k = 0;
                        while k < width { ref tok.bytes.push(u8((cp >> (8 * k)) & 255)); k += 1; }
                    }
                } else {
                    ref tok.bytes.push(u8(x & 255));
                }
            }
            // adjacent literals are joined
            let nt = lx.toks.len();
            if nt > 0 && lx.toks[nt - 1].kind == TK_STR {
                let pw = lx.toks[nt - 1].charWidth;
                if pw == tok.charWidth {
                    for b in tok.bytes { ref lx.toks[nt - 1].bytes.push(b); }
                    continue;
                }
                if pw == 1 || tok.charWidth == 1 {
                    // a narrow literal joined to a wide one is wide (C11 6.4.5)
                    let w = pw > tok.charWidth ? pw : tok.charWidth;
                    if pw == 1 {
                        lx.toks[nt - 1].bytes = widen(lx.toks[nt - 1].bytes, w);
                        lx.toks[nt - 1].charWidth = w;
                    }
                    let add = tok.charWidth == 1 ? widen(tok.bytes, w) : tok.bytes;
                    for b in add { ref lx.toks[nt - 1].bytes.push(b); }
                    continue;
                }
            }
            ref lx.toks.push(tok);
            continue;
        }
        if isIdStart(c) {
            var j = i;
            while j < n && isIdChar(int(src.byteAt(j))) { j += 1; }
            ref lx.toks.push(Token { kind: TK_IDENT, text: src.sub(i, j), file: file, line: line });
            i = j;
            continue;
        }
        if isDigit(c) || (c == 46 && i + 1 < n && isDigit(int(src.byteAt(i + 1)))) {
            var j = i;
            loop {
                if j >= n { break; }
                let d = int(src.byteAt(j));
                if isIdChar(d) || d == 46 {
                    j += 1;
                } else if (d == 43 || d == 45) && j > i {
                    let p = int(src.byteAt(j - 1));
                    let hex = src.sub(i, j).startsWith("0x") || src.sub(i, j).startsWith("0X");
                    if (!hex && (p == 101 || p == 69)) || (hex && (p == 112 || p == 80)) { j += 1; } else { break; }
                } else {
                    break;
                }
            }
            var tok = Token { kind: TK_NUM, text: src.sub(i, j), file: file, line: line };
            if !parseNumber(ref tok) { lx.err = "{lx.files[file]}:{line}: bad number {tok.text}"; }
            ref lx.toks.push(tok);
            i = j;
            continue;
        }
        var len = 1;
        if i + 2 < n {
            let s3 = src.sub(i, i + 3);
            for p in PUNCTS3 { if s3 == p { len = 3; } }
        }
        if len == 1 && i + 1 < n {
            let s2 = src.sub(i, i + 2);
            for p in PUNCTS2 { if s2 == p { len = 2; } }
        }
        ref lx.toks.push(Token { kind: TK_PUNCT, text: src.sub(i, i + len), file: file, line: line });
        i += len;
    }
    ref lx.toks.push(Token { kind: TK_EOF, text: "", file: file, line: line });
    lx
}

fn utf8(ref List<u8> out, int cp) {
    if cp < 0x80 {
        ref out.push(u8(cp));
    } else if cp < 0x800 {
        ref out.push(u8(0xc0 | (cp >> 6)));
        ref out.push(u8(0x80 | (cp & 63)));
    } else if cp < 0x10000 {
        ref out.push(u8(0xe0 | (cp >> 12)));
        ref out.push(u8(0x80 | ((cp >> 6) & 63)));
        ref out.push(u8(0x80 | (cp & 63)));
    } else {
        ref out.push(u8(0xf0 | (cp >> 18)));
        ref out.push(u8(0x80 | ((cp >> 12) & 63)));
        ref out.push(u8(0x80 | ((cp >> 6) & 63)));
        ref out.push(u8(0x80 | (cp & 63)));
    }
}

// parseNumber reads an integer or floating literal with its suffix.
fn parseNumber(ref Token t) : bool {
    let s = t.text.toLower();
    let isHex = s.startsWith("0x");
    var isFloat = false;
    if isHex {
        isFloat = s.contains(".") || s.contains("p");
    } else {
        isFloat = s.contains(".") || s.contains("e");
    }
    if isFloat {
        var body = s;
        var kind = 9;           // double
        if body.endsWith("f") { kind = 8; body = body.sub(0, body.len() - 1); }
        else if body.endsWith("l") { body = body.sub(0, body.len() - 1); }
        t.isFloat = true;
        t.numKind = kind;
        if isHex {
            // 0x1.8p3: mantissa digits, then a binary exponent
            var mant = 0.0f64;
            var scale = 0;
            var i = 2;
            var afterDot = false;
            while i < body.len() && body.byteAt(i) != 112 {
                let ch = int(body.byteAt(i));
                if ch == 46 {
                    afterDot = true;
                } else {
                    mant = mant * 16.0 + f64(hexVal(ch));
                    if afterDot { scale -= 4; }
                }
                i += 1;
            }
            var e = 0;
            var neg = false;
            i += 1;
            if i < body.len() && (body.byteAt(i) == 45 || body.byteAt(i) == 43) { neg = body.byteAt(i) == 45; i += 1; }
            while i < body.len() { e = e * 10 + int(body.byteAt(i)) - 48; i += 1; }
            if neg { e = -e; }
            t.fval = ldexp(mant, e + scale);
            return true;
        }
        match body.parseFloat() {
            Ok(v) => { t.fval = v; },
            Err(e) => { return false; },
        }
        return true;
    }
    // integer: digits, then u/l suffixes
    var end = s.len();
    var uns = false;
    var longs = 0;
    while end > 0 {
        let ch = s.byteAt(end - 1);
        if ch == 117 { uns = true; end -= 1; }
        else if ch == 108 { longs += 1; end -= 1; }
        else { break; }
    }
    var u64 v = 0;
    var base = 10;
    var i = 0;
    if isHex { base = 16; i = 2; }
    else if s.startsWith("0b") { base = 2; i = 2; }
    else if s.len() > 1 && s.byteAt(0) == 48 { base = 8; i = 1; }
    while i < end {
        let d = hexVal(int(s.byteAt(i)));
        if d < 0 || d >= base { return false; }
        v = v * u64(base) + u64(d);
        i += 1;
    }
    // C's rules: the first type of the list that holds the value
    var kind = 5;
    if longs > 0 { kind = 6; }
    if kind == 5 {
        if uns {
            if v > 0xffffffff { kind = 6; }
        } else if base == 10 {
            if v > 0x7fffffff { kind = 6; }
        } else {
            if v > 0x7fffffff && v <= 0xffffffff { uns = true; } else if v > 0xffffffff { kind = 6; }
        }
    }
    if kind == 6 && !uns && v > 0x7fffffffffffffff { uns = true; }
    t.numKind = kind;
    t.numUnsigned = uns;
    t.ival = core.bitcast<i64>(v);
    true
}

// ldexp multiplies by a power of two exactly (no overflow handling needed for literals).
fn ldexp(f64 m, int e) : f64 {
    var r = m;
    var k = e;
    while k > 0 { r = r * 2.0; k -= 1; }
    while k < 0 { r = r * 0.5; k += 1; }
    r
}

// widen: the bytes of a narrow string literal as little-endian units of w
// bytes. UTF-8 sequences become one code point each; other bytes stay as
// they are, as an escape such as \xff gives.
fn widen(view List<u8> b, int w) : List<u8> {
    var List<u8> out = List<u8>();
    var i = 0;
    let n = b.len();
    while i < n {
        var cp = int(b[i]);
        var len = 1;
        if cp >= 0xc2 && cp <= 0xdf { len = 2; cp = cp & 0x1f; }
        else if cp >= 0xe0 && cp <= 0xef { len = 3; cp = cp & 0x0f; }
        else if cp >= 0xf0 && cp <= 0xf4 { len = 4; cp = cp & 0x07; }
        var ok = len == 1 || i + len <= n;
        if ok && len > 1 {
            for k in 1..len {
                let c = int(b[i + k]);
                if (c & 0xc0) != 0x80 { ok = false; break; }
                cp = (cp << 6) | (c & 0x3f);
            }
        }
        if !ok {
            cp = int(b[i]);
            len = 1;
        }
        var k = 0;
        while k < w { ref out.push(u8((cp >> (8 * k)) & 255)); k += 1; }
        i += len;
    }
    out
}
