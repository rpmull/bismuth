// Reader parses JSON text in one pass. parse and parseBytes build a Value
// with it; json.decode<T> calls its read methods from code the compiler
// generates for T (core.deserialize), so a struct is filled straight
// from the text with no Value in between.
//
// Errors are recorded once, at the byte where they happen; line and column
// are worked out from that offset only when the error is reported.

const MAX_DEPTH = 512;

struct Reader {
    priv *u8 p;
    priv int n;
    priv int i;
    priv int depth;
    priv bool fresh;     // just after [ or {: no comma before the first element
    priv bool failed;
    priv bool mismatch;  // the error is a type mismatch, not a syntax error
    priv int errAt;
    priv str errMsg;
    // the last string scanned: bytes [sAt, sAt + sLen) of the input, or
    // sBuf when it had escapes
    priv int sAt;
    priv int sLen;
    priv bool sEsc;
    priv StrBuf sBuf;
    priv int strAt;      // where that string's opening quote is
    // serde: type mismatches are worded as Rust's serde_json words them
    // (fromValue), and reported without a line and column
    priv bool serde;
    priv int arrAt;      // serde: where the innermost array read with beginArray starts
}

fn isDigit(u8 c) : bool { c >= 48 && c <= 57 }
fn isCont(u8 c) : bool { (c & 0xC0) == 0x80 }

// utf8Len is the length of the well-formed UTF-8 sequence at p[i], or 0
// (overlong forms, surrogates and code points past U+10FFFF are not).
fn utf8Len(*u8 p, int i, int n) : int unsafe {
    let c = p[i];
    if c < 0xC2 { return 0; }
    if c < 0xE0 {
        if i + 1 < n && isCont(p[i + 1]) { return 2; }
        return 0;
    }
    if c < 0xF0 {
        if i + 2 >= n { return 0; }
        let c1 = p[i + 1];
        if c == 0xE0 && c1 < 0xA0 { return 0; }
        if c == 0xED && c1 > 0x9F { return 0; }
        if isCont(c1) && isCont(p[i + 2]) { return 3; }
        return 0;
    }
    if c < 0xF5 {
        if i + 3 >= n { return 0; }
        let c1 = p[i + 1];
        if c == 0xF0 && c1 < 0x90 { return 0; }
        if c == 0xF4 && c1 > 0x8F { return 0; }
        if isCont(c1) && isCont(p[i + 2]) && isCont(p[i + 3]) { return 4; }
        return 0;
    }
    0
}

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

fn pow10(int e) : f64 {
    var f64 r = 1.0;
    var k = 0;
    while k < e {
        r *= 10.0;
        k += 1;
    }
    r
}

impl Reader {
    // raw reads n bytes at p, which must stay alive and unchanged while
    // the reader is used.
    unsafe fn raw(*u8 p, int n) : Reader {
        Reader {
            p: p, n: n, i: 0, depth: 0, fresh: false, failed: false, mismatch: false,
            errAt: 0, errMsg: "", sAt: 0, sLen: 0, sEsc: false, sBuf: StrBuf.new(), strAt: 0, serde: false, arrAt: 0,
        }
    }

    // ok is false once an error has been recorded.
    fn ok(view self) : bool { !self.failed }

    // offset is the byte offset reached.
    fn offset(view self) : int { self.i }

    // fail records a syntax error at the current byte (the first error wins).
    fn fail(ref self, str msg) {
        if self.failed { return; }
        self.failed = true;
        self.errAt = self.i;
        self.errMsg = msg;
    }

    // mismatched records a type mismatch at the current byte.
    fn mismatched(ref self, str msg) {
        if self.failed { return; }
        ref self.fail(msg);
        self.mismatch = true;
    }

    // serdeWording makes type mismatches read as serde_json's (for
    // fromValue): "invalid type: integer `5`, expected a string", "missing
    // field `name`", reported with line and column 0.
    fn serdeWording(ref self) { self.serde = true; }

    // error turns the recorded error into a JsonError with its line and column.
    fn error(view self) : JsonError unsafe {
        if self.serde && self.mismatch { return JsonError.Mismatch(0, 0, self.errMsg); }
        var line = 1;
        var col = 1;
        var k = 0;
        let end = self.errAt < self.n ? self.errAt : self.n;
        while k < end {
            let c = self.p[k];
            if c == 10 {
                line += 1;
                col = 1;
            } else if !isCont(c) {
                col += 1;
            }
            k += 1;
        }
        let msg = self.failed ? self.errMsg : "invalid JSON";
        if self.mismatch { return JsonError.Mismatch(line, col, msg); }
        JsonError.Syntax(line, col, msg)
    }

    fn skipWs(ref self) unsafe {
        let p = self.p;
        var i = self.i;
        while i < self.n {
            let c = p[i];
            if c != 32 && c != 10 && c != 13 && c != 9 { break; }
            i += 1;
        }
        self.i = i;
    }

    priv fn unexpected(ref self) unsafe {
        if self.i >= self.n {
            ref self.fail("unexpected end of input");
            return;
        }
        let c = self.p[self.i];
        if c >= 32 && c < 127 {
            ref self.fail("unexpected character '{char(u32(c))}'");
        } else {
            ref self.fail("unexpected byte 0x{c:02x}");
        }
    }

    // finish checks that only whitespace follows the document.
    fn finish(ref self) : bool unsafe {
        ref self.skipWs();
        if self.i < self.n {
            ref self.fail("unexpected text after the document");
            return false;
        }
        !self.failed
    }

    fn parseDocument(ref self) : Value ! JsonError unsafe {
        let v = ref self.parseValue();
        if !self.failed { ref self.finish(); }
        if self.failed { return self.error(); }
        v
    }

    // parseValue parses the value at the current byte.
    fn parseValue(ref self) : Value unsafe {
        ref self.skipWs();
        if self.i >= self.n {
            ref self.fail("unexpected end of input");
            return Value.Null;
        }
        let c = self.p[self.i];
        if c == 34 { return Value.Str(ref self.takeStr()); }
        if c == 123 { return ref self.parseObject(); }
        if c == 91 { return ref self.parseArray(); }
        if c == 45 || isDigit(c) { return ref self.parseNumber(); }
        if c == 116 {
            if ref self.word("true") { return Value.Bool(true); }
            ref self.fail("invalid literal (expected true)");
        } else if c == 102 {
            if ref self.word("false") { return Value.Bool(false); }
            ref self.fail("invalid literal (expected false)");
        } else if c == 110 {
            if ref self.word("null") { return Value.Null; }
            ref self.fail("invalid literal (expected null)");
        } else {
            ref self.unexpected();
        }
        Value.Null
    }

    priv fn word(ref self, view str w) : bool unsafe {
        let k = core.strLen(w);
        if self.i + k <= self.n && memcmp(mem.offset(self.p, self.i), core.strData(w), k) == 0 {
            self.i += k;
            return true;
        }
        false
    }

    priv fn enter(ref self) : bool {
        if self.depth >= MAX_DEPTH {
            ref self.fail("nesting deeper than {MAX_DEPTH}");
            return false;
        }
        self.depth += 1;
        self.i += 1;
        true
    }

    priv fn parseArray(ref self) : Value unsafe {
        if !ref self.enter() { return Value.Null; }
        var items = List<Value>();
        ref self.skipWs();
        if self.i < self.n && self.p[self.i] == 93 {
            self.i += 1;
            self.depth -= 1;
            return Value.Array(mem.take(items));
        }
        loop {
            ref items.push(ref self.parseValue());
            if self.failed { return Value.Null; }
            ref self.skipWs();
            if self.i < self.n {
                let c = self.p[self.i];
                if c == 44 {
                    self.i += 1;
                    continue;
                }
                if c == 93 {
                    self.i += 1;
                    break;
                }
            }
            if self.i >= self.n {
                ref self.fail("unexpected end of input: expected ',' or ']'");
            } else {
                ref self.fail("expected ',' or ']'");
            }
            return Value.Null;
        }
        self.depth -= 1;
        Value.Array(mem.take(items))
    }

    priv fn parseObject(ref self) : Value unsafe {
        if !ref self.enter() { return Value.Null; }
        var ms = List<Member>();
        ref self.skipWs();
        if self.i < self.n && self.p[self.i] == 125 {
            self.i += 1;
            self.depth -= 1;
            return Value.Object(mem.take(ms));
        }
        loop {
            if !ref self.memberKey() { return Value.Null; }
            let k = ref self.takeScanned();
            ref ms.push(Member { key: k, value: ref self.parseValue() });
            if self.failed { return Value.Null; }
            ref self.skipWs();
            if self.i < self.n {
                let c = self.p[self.i];
                if c == 44 {
                    self.i += 1;
                    continue;
                }
                if c == 125 {
                    self.i += 1;
                    break;
                }
            }
            if self.i >= self.n {
                ref self.fail("unexpected end of input: expected ',' or '}'");
            } else {
                ref self.fail("expected ',' or '}'");
            }
            return Value.Null;
        }
        self.depth -= 1;
        Value.Object(mem.take(ms))
    }

    // memberKey scans `"key" :` into the string slot.
    priv fn memberKey(ref self) : bool unsafe {
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 34 {
            if self.i >= self.n {
                ref self.fail("unexpected end of input: expected a string key");
            } else {
                ref self.fail("expected a string key");
            }
            return false;
        }
        if !ref self.scanStr() { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 58 {
            ref self.fail("expected ':' after the key");
            return false;
        }
        self.i += 1;
        true
    }

    // scanStr scans the string starting at the current byte (a '"') into
    // the string slot. A string without escapes stays where it is in the
    // input; one with escapes is decoded into sBuf.
    fn scanStr(ref self) : bool unsafe {
        let p = self.p;
        let n = self.n;
        self.strAt = self.i;
        var i = self.i + 1;
        let start = i;
        while i < n {
            let c = p[i];
            if c == 34 {
                self.sAt = start;
                self.sLen = i - start;
                self.sEsc = false;
                self.i = i + 1;
                return true;
            }
            if c == 92 { break; }
            if c < 32 {
                self.i = i;
                ref self.fail("control character in a string (escape it)");
                return false;
            }
            if c >= 128 {
                let k = utf8Len(p, i, n);
                if k == 0 {
                    self.i = i;
                    ref self.fail("invalid UTF-8 in a string");
                    return false;
                }
                i += k;
            } else {
                i += 1;
            }
        }
        if i >= n {
            self.i = n;
            ref self.fail("unterminated string");
            return false;
        }
        // escapes: decode from here into sBuf
        ref self.sBuf.clear();
        ref self.sBuf.writeBytes(mem.offset(p, start), i - start);
        var run = i;
        while i < n {
            let c = p[i];
            if c == 34 {
                ref self.sBuf.writeBytes(mem.offset(p, run), i - run);
                self.sEsc = true;
                self.i = i + 1;
                return true;
            }
            if c == 92 {
                ref self.sBuf.writeBytes(mem.offset(p, run), i - run);
                if i + 1 >= n { break; }
                let e = p[i + 1];
                i += 2;
                if e == 34 || e == 92 || e == 47 {
                    ref self.sBuf.writeByte(e);
                } else if e == 110 {
                    ref self.sBuf.writeByte(10);
                } else if e == 116 {
                    ref self.sBuf.writeByte(9);
                } else if e == 114 {
                    ref self.sBuf.writeByte(13);
                } else if e == 98 {
                    ref self.sBuf.writeByte(8);
                } else if e == 102 {
                    ref self.sBuf.writeByte(12);
                } else if e == 117 {
                    var cp = self.hex4(i);
                    if cp < 0 {
                        self.i = i - 2;
                        ref self.fail("\\u needs four hex digits");
                        return false;
                    }
                    i += 4;
                    if cp >= 0xD800 && cp <= 0xDBFF {
                        // a high surrogate: the low half must follow
                        var lo = -1;
                        if i + 1 < n && p[i] == 92 && p[i + 1] == 117 { lo = self.hex4(i + 2); }
                        if lo < 0xDC00 || lo > 0xDFFF {
                            self.i = i - 6;
                            ref self.fail("unpaired surrogate in \\u escape");
                            return false;
                        }
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        i += 6;
                    } else if cp >= 0xDC00 && cp <= 0xDFFF {
                        self.i = i - 6;
                        ref self.fail("unpaired surrogate in \\u escape");
                        return false;
                    }
                    ref self.sBuf.writeChar(char(u32(cp)));
                } else {
                    self.i = i - 2;
                    ref self.fail("invalid escape '\\{char(u32(e))}'");
                    return false;
                }
                run = i;
                continue;
            }
            if c < 32 {
                self.i = i;
                ref self.fail("control character in a string (escape it)");
                return false;
            }
            if c >= 128 {
                let k = utf8Len(p, i, n);
                if k == 0 {
                    self.i = i;
                    ref self.fail("invalid UTF-8 in a string");
                    return false;
                }
                i += k;
            } else {
                i += 1;
            }
        }
        self.i = n;
        ref self.fail("unterminated string");
        false
    }

    priv fn hex4(view self, int at) : int unsafe {
        if at + 4 > self.n { return -1; }
        var v = 0;
        var k = 0;
        while k < 4 {
            let h = hexVal(self.p[at + k]);
            if h < 0 { return -1; }
            v = v * 16 + h;
            k += 1;
        }
        v
    }

    // takeScanned makes a str of the string slot.
    priv fn takeScanned(ref self) : str unsafe {
        if self.sEsc { return ref self.sBuf.take(); }
        strFromBytes(mem.offset(self.p, self.sAt), self.sLen)
    }

    priv fn takeStr(ref self) : str unsafe {
        if !ref self.scanStr() { return ""; }
        ref self.takeScanned()
    }

    // parseNumber parses a number: an Int when it has no fraction or
    // exponent and fits, else a Float.
    priv fn parseNumber(ref self) : Value unsafe {
        let p = self.p;
        let n = self.n;
        let start = self.i;
        var i = self.i;
        var neg = false;
        if p[i] == 45 {
            neg = true;
            i += 1;
        }
        if i >= n || !isDigit(p[i]) {
            self.i = i;
            ref self.fail("expected a digit");
            return Value.Null;
        }
        var u64 m = 0;      // up to 19 significant digits
        var digits = 0;
        var truncated = false;
        var exp10 = 0;      // value = m * 10^exp10 (before the exponent part)
        if p[i] == 48 {
            i += 1;
            if i < n && isDigit(p[i]) {
                self.i = i - 1;
                ref self.fail("leading zero in a number");
                return Value.Null;
            }
        } else {
            while i < n && isDigit(p[i]) {
                if digits < 19 {
                    m = m * 10 + u64(p[i] - 48);
                    digits += 1;
                } else {
                    exp10 += 1;
                    if p[i] != 48 { truncated = true; }
                }
                i += 1;
            }
        }
        var isFloat = false;
        if i < n && p[i] == 46 {
            isFloat = true;
            i += 1;
            if i >= n || !isDigit(p[i]) {
                self.i = i;
                ref self.fail("expected a digit after '.'");
                return Value.Null;
            }
            while i < n && isDigit(p[i]) {
                let d = p[i] - 48;
                if m == 0 && d == 0 {
                    exp10 -= 1;     // leading zeros add no precision
                } else if digits < 19 {
                    m = m * 10 + u64(d);
                    digits += 1;
                    exp10 -= 1;
                } else if d != 0 {
                    truncated = true;
                }
                i += 1;
            }
        }
        if i < n && (p[i] == 101 || p[i] == 69) {
            isFloat = true;
            i += 1;
            var eneg = false;
            if i < n && (p[i] == 43 || p[i] == 45) {
                eneg = p[i] == 45;
                i += 1;
            }
            if i >= n || !isDigit(p[i]) {
                self.i = i;
                ref self.fail("expected a digit in the exponent");
                return Value.Null;
            }
            var e = 0;
            while i < n && isDigit(p[i]) {
                if e < 100000 { e = e * 10 + int(p[i] - 48); }
                i += 1;
            }
            exp10 += eneg ? -e : e;
        }
        self.i = i;
        // (digits past the 19th that were zeros leave exp10 above 0: not an int)
        if !isFloat && !truncated && exp10 == 0 {
            if !neg && m <= 9223372036854775807 { return Value.Int(int(m)); }
            if neg && m <= 9223372036854775808 {
                if m == 0 { return Value.Int(0); }
                return Value.Int(-int(m - 1) - 1);
            }
        }
        // exact when the digits and the power of ten are both exact f64s
        if !truncated && m <= 9007199254740992 && exp10 >= -22 && exp10 <= 22 {
            var f = f64(m);
            if exp10 < 0 { f = f / pow10(-exp10); } else { f = f * pow10(exp10); }
            return Value.Float(neg ? -f : f);
        }
        let f = slowFloat(mem.offset(p, start), i - start);
        if f > 1.7976931348623157e308 || f < -1.7976931348623157e308 {
            self.i = start;
            ref self.fail("number out of range");
            return Value.Null;
        }
        Value.Float(f)
    }

    // ---------------------------------------------------------- typed decoding
    //
    // What core.deserialize calls. Each read returns false once there is an
    // error; the first error is kept.

    // readNull consumes a null if one comes next.
    fn readNull(ref self) : bool unsafe {
        ref self.skipWs();
        if self.i < self.n && self.p[self.i] == 110 && ref self.word("null") { return true; }
        false
    }

    priv fn expected(ref self, str what) : bool unsafe { ref self.expectedAs(what, serdeName(what)) }

    // expectedAs reports the value at the current byte as not what was
    // wanted: what, or serdeWhat in serde's wording.
    priv fn expectedAs(ref self, str what, str serdeWhat) : bool unsafe {
        ref self.skipWs();
        if self.i >= self.n {
            ref self.fail("unexpected end of input");
            return false;
        }
        let c = self.p[self.i];
        var got = "a number";
        if c == 34 { got = "a string"; }
        if c == 123 { got = "an object"; }
        if c == 91 { got = "an array"; }
        if c == 116 || c == 102 { got = "a bool"; }
        if c == 110 { got = "null"; }
        if c != 45 && !isDigit(c) && got == "a number" {
            ref self.unexpected();
            return false;
        }
        if self.serde {
            let d = ref self.describe();
            ref self.mismatched("invalid type: {d}, expected {serdeWhat}");
            return false;
        }
        ref self.mismatched("expected {what}, got {got}");
        false
    }

    // describe is the value at the current byte as serde_json's Unexpected
    // shows it: null, boolean `true`, integer `5`, floating point `1.5`,
    // string "text", sequence or map. It leaves the position as it was.
    priv fn describe(ref self) : str unsafe {
        ref self.skipWs();
        if self.i >= self.n { return "end of input"; }
        let at = self.i;
        let c = self.p[at];
        if c == 110 { return "null"; }
        if c == 116 { return "boolean `true`"; }
        if c == 102 { return "boolean `false`"; }
        if c == 91 { return "sequence"; }
        if c == 123 { return "map"; }
        if c == 34 {
            let was = self.failed;
            let txt = ref self.takeStr();
            self.i = at;
            self.failed = was;
            return "string {debugStr(txt)}";
        }
        let v = ref self.parseNumber();
        self.i = at;
        match v {
            Int(x) => "integer `{x}`",
            _ => "floating point `{stringify(v)}`",
        }
    }

    fn readBool(ref self, ref bool out) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i < self.n {
            let c = self.p[self.i];
            if c == 116 && ref self.word("true") {
                out = true;
                return true;
            }
            if c == 102 && ref self.word("false") {
                out = false;
                return true;
            }
        }
        ref self.expected("a bool")
    }

    priv fn atNumber(ref self) : bool unsafe {
        ref self.skipWs();
        self.i < self.n && (self.p[self.i] == 45 || isDigit(self.p[self.i]))
    }

    // readInt reads an integer in lo..=hi (a number with a fraction or
    // exponent counts when its value is a whole number).
    fn readInt(ref self, ref int out, int lo, int hi) : bool unsafe {
        if self.failed { return false; }
        if !ref self.atNumber() { return ref self.expectedAs("an integer", intName(lo, hi)); }
        let at = self.i;
        let v = ref self.parseNumber();
        if self.failed { return false; }
        let x = v.int();
        if x == null {
            self.i = at;
            if self.serde {
                ref self.mismatched("invalid type: floating point `{stringify(v)}`, expected {intName(lo, hi)}");
            } else {
                ref self.mismatched("expected an integer, got {stringify(v)}");
            }
            return false;
        }
        if x < lo || x > hi {
            self.i = at;
            if self.serde {
                ref self.mismatched("invalid value: integer `{x}`, expected {intName(lo, hi)}");
            } else {
                ref self.mismatched("{x} is out of range {lo}..={hi}");
            }
            return false;
        }
        out = x;
        true
    }

    // readUint reads an integer in the range of u64.
    fn readUint(ref self, ref u64 out) : bool unsafe {
        if self.failed { return false; }
        if !ref self.atNumber() { return ref self.expectedAs("an integer", "u64"); }
        let at = self.i;
        var i = self.i;
        var u64 m = 0;
        var ok = isDigit(self.p[i]);
        if ok && self.p[i] == 48 && i + 1 < self.n && isDigit(self.p[i + 1]) { ok = false; }
        while ok && i < self.n && isDigit(self.p[i]) {
            let d = u64(self.p[i] - 48);
            if m > (18446744073709551615 - d) / 10 { ok = false; }
            if ok { m = m * 10 + d; }
            i += 1;
        }
        if ok && i < self.n && (self.p[i] == 46 || self.p[i] == 101 || self.p[i] == 69) { ok = false; }
        if ok {
            self.i = i;
            out = m;
            return true;
        }
        // not plain digits: a whole non-negative number in another form
        let v = ref self.parseNumber();
        if self.failed { return false; }
        let x = v.int();
        if x == null || x < 0 {
            self.i = at;
            if self.serde && x != null {
                ref self.mismatched("invalid value: integer `{x}`, expected u64");
            } else if self.serde {
                ref self.mismatched("invalid type: floating point `{stringify(v)}`, expected u64");
            } else {
                ref self.mismatched("expected an integer in 0..={u64.max}, got {stringify(v)}");
            }
            return false;
        }
        out = u64(x);
        true
    }

    fn readFloat(ref self, ref f64 out) : bool unsafe {
        if self.failed { return false; }
        if !ref self.atNumber() { return ref self.expected("a number"); }
        let v = ref self.parseNumber();
        if self.failed { return false; }
        out = v.float() ?? 0.0;
        true
    }

    fn readStr(ref self, ref str out) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 34 { return ref self.expected("a string"); }
        if !ref self.scanStr() { return false; }
        out = ref self.takeScanned();
        true
    }

    fn readChar(ref self, ref char out) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        let at = self.i;
        var s = "";
        if !ref self.readStr(ref s) { return false; }
        if s.charCount() != 1 {
            self.i = at;
            if self.serde {
                ref self.mismatched("invalid value: string {debugStr(s)}, expected a character");
            } else {
                ref self.mismatched("expected a one-character string");
            }
            return false;
        }
        for c in s.chars() { out = c; }
        true
    }

    // beginArray consumes '['; then more() before each element.
    fn beginArray(ref self) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 91 { return ref self.expected("an array"); }
        self.arrAt = self.i;
        if !ref self.enter() { return false; }
        self.fresh = true;
        true
    }

    // more reports whether another element follows, consuming the ','
    // before it, or the ']' that ends the array.
    fn more(ref self) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i < self.n {
            let c = self.p[self.i];
            if c == 93 {
                self.i += 1;
                self.depth -= 1;
                self.fresh = false;
                return false;
            }
            if self.fresh {
                self.fresh = false;
                return true;
            }
            if c == 44 {
                self.i += 1;
                return true;
            }
        }
        if self.i >= self.n {
            ref self.fail("unexpected end of input: expected ',' or ']'");
        } else {
            ref self.fail("expected ',' or ']'");
        }
        false
    }

    // wrongLen reports an array of the wrong length for a tuple or a
    // fixed-size array.
    fn wrongLen(ref self, int want) : bool unsafe {
        if self.serde {
            // as serde: too few is the count there is, too many the whole
            // array's; just after a ']' the array ended short
            let short = self.i > 0 && self.p[self.i - 1] == 93;
            let k = ref self.countElems(self.arrAt);
            if short {
                ref self.mismatched("invalid length {k}, expected a tuple of size {want}");
            } else {
                ref self.mismatched("invalid length {k}, expected fewer elements in array");
            }
            return false;
        }
        ref self.mismatched("expected an array of {want} elements");
        false
    }

    // countElems counts the elements of the array whose '[' is at at, and
    // leaves the position where it was.
    priv fn countElems(ref self, int at) : int unsafe {
        let i0 = self.i;
        let d0 = self.depth;
        self.i = at + 1;
        var k = 0;
        loop {
            ref self.skipWs();
            if self.i >= self.n || self.p[self.i] == 93 { break; }
            if !ref self.skipAny() { break; }
            k += 1;
            ref self.skipWs();
            if self.i < self.n && self.p[self.i] == 44 { self.i += 1; }
        }
        self.i = i0;
        self.depth = d0;
        k
    }

    // beginObject consumes '{'; then nextKey() before each member.
    fn beginObject(ref self) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 123 { return ref self.expected("an object"); }
        if !ref self.enter() { return false; }
        self.fresh = true;
        true
    }

    // nextKey reads the next member's key and its ':', and reports whether
    // there was one (false at the '}' that ends the object).
    fn nextKey(ref self) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i < self.n {
            let c = self.p[self.i];
            if c == 125 {
                self.i += 1;
                self.depth -= 1;
                self.fresh = false;
                return false;
            }
            if self.fresh {
                self.fresh = false;
                return ref self.memberKey();
            }
            if c == 44 {
                self.i += 1;
                return ref self.memberKey();
            }
        }
        if self.i >= self.n {
            ref self.fail("unexpected end of input: expected ',' or '}'");
        } else {
            ref self.fail("expected ',' or '}'");
        }
        false
    }

    // keyIs compares the last key read (or tag) with name, without copying it.
    fn keyIs(view self, view str name) : bool unsafe {
        let k = core.strLen(name);
        if self.sEsc {
            return self.sBuf.len() == k && memcmp(self.sBuf.rawData(), core.strData(name), k) == 0;
        }
        self.sLen == k && memcmp(mem.offset(self.p, self.sAt), core.strData(name), k) == 0
    }

    // key copies the last key read.
    fn key(view self) : str unsafe {
        if self.sEsc { return self.sBuf.str(); }
        strFromBytes(mem.offset(self.p, self.sAt), self.sLen)
    }

    // skipValue reads a value and drops it (a member the type has no field for).
    fn skipValue(ref self) : bool {
        if self.failed { return false; }
        ref self.skipAny()
    }

    // skipAny checks the value at the current byte and passes over it,
    // building nothing.
    priv fn skipAny(ref self) : bool unsafe {
        ref self.skipWs();
        if self.i >= self.n {
            ref self.fail("unexpected end of input");
            return false;
        }
        let c = self.p[self.i];
        if c == 34 { return ref self.scanStr(); }
        if c == 123 || c == 91 {
            let close = c == 123 ? u8(125) : u8(93);
            if !ref self.enter() { return false; }
            ref self.skipWs();
            if self.i < self.n && self.p[self.i] == close {
                self.i += 1;
                self.depth -= 1;
                return true;
            }
            loop {
                if c == 123 && !ref self.memberKey() { return false; }
                if !ref self.skipAny() { return false; }
                ref self.skipWs();
                if self.i < self.n && self.p[self.i] == 44 {
                    self.i += 1;
                    continue;
                }
                if self.i < self.n && self.p[self.i] == close {
                    self.i += 1;
                    break;
                }
                if c == 123 { ref self.fail("expected ',' or '}'"); } else { ref self.fail("expected ',' or ']'"); }
                return false;
            }
            self.depth -= 1;
            return true;
        }
        ref self.parseValue();
        !self.failed
    }

    fn missing(ref self, view str field) : bool {
        if self.serde {
            ref self.mismatched("missing field `{field}`");
        } else {
            ref self.mismatched("missing field \"{field}\"");
        }
        false
    }

    fn duplicate(ref self, view str field) : bool {
        if self.serde {
            ref self.mismatched("duplicate field `{field}`");
        } else {
            ref self.mismatched("duplicate field \"{field}\"");
        }
        false
    }

    // readTag reads the string naming an enum variant; keyIs tests it.
    fn readTag(ref self) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 34 { return ref self.expectedAs("a string", "string or map"); }
        ref self.scanStr()
    }

    // ------------------------------------------------ for Value, RawValue and enums with data

    // peekKind says what comes next without reading it: KIND_NULL,
    // KIND_BOOL, KIND_INT, KIND_FLOAT, KIND_STR, KIND_ARRAY or KIND_OBJECT
    // (-1 for anything else).
    fn peekKind(ref self) : int unsafe {
        if self.failed { return -1; }
        ref self.skipWs();
        if self.i >= self.n { return -1; }
        let c = self.p[self.i];
        if c == 110 { return KIND_NULL; }
        if c == 116 || c == 102 { return KIND_BOOL; }
        if c == 34 { return KIND_STR; }
        if c == 91 { return KIND_ARRAY; }
        if c == 123 { return KIND_OBJECT; }
        if c == 45 || isDigit(c) {
            let at = self.i;
            let v = ref self.parseNumber();
            self.i = at;
            if self.failed {
                self.failed = false;
                return KIND_FLOAT;
            }
            return v.isInt() ? KIND_INT : KIND_FLOAT;
        }
        -1
    }

    // mark is the place before the next value, for reset.
    fn mark(ref self) : int {
        ref self.skipWs();
        (self.i << 10) | self.depth
    }

    // reset goes back to a mark and forgets the error since (an untagged
    // enum trying its next variant).
    fn reset(ref self, int m) {
        self.i = m >> 10;
        self.depth = m & 1023;
        self.failed = false;
        self.mismatch = false;
        self.fresh = false;
        self.errMsg = "";
    }

    // findTag looks through the object that comes next for the member
    // named tag, whose value must be a string, and leaves that string for
    // keyIs, without consuming anything: an internally tagged enum learns
    // its variant before it reads the object.
    fn findTag(ref self, view str tag) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        if self.i >= self.n || self.p[self.i] != 123 { return ref self.expected("an object"); }
        let start = self.i;
        let depth0 = self.depth;
        if !ref self.enter() { return false; }
        ref self.skipWs();
        if self.i < self.n && self.p[self.i] == 125 {
            self.i = start;
            self.depth = depth0;
            return ref self.missing(tag);
        }
        loop {
            if !ref self.memberKey() { return false; }
            if self.keyIs(tag) {
                ref self.skipWs();
                if self.i >= self.n || self.p[self.i] != 34 { return ref self.expected("a string"); }
                if !ref self.scanStr() { return false; }
                self.i = start;
                self.depth = depth0;
                return true;
            }
            if !ref self.skipAny() { return false; }
            ref self.skipWs();
            if self.i < self.n && self.p[self.i] == 44 {
                self.i += 1;
                continue;
            }
            if self.i < self.n && self.p[self.i] == 125 { break; }
            ref self.fail("expected ',' or '}'");
            return false;
        }
        self.i = start;
        self.depth = depth0;
        ref self.missing(tag)
    }

    // unknownField reports the member just read as one the type doesn't
    // have (@serde(denyUnknownFields)).
    fn unknownField(ref self) : bool {
        let k = self.key();
        self.i = self.strAt;
        if self.serde {
            ref self.mismatched("unknown field `{k}`");
        } else {
            ref self.mismatched("unknown field \"{k}\"");
        }
        false
    }

    // readRaw reads the next value as its JSON text, unchanged.
    fn readRaw(ref self, ref str out) : bool unsafe {
        if self.failed { return false; }
        ref self.skipWs();
        let start = self.i;
        if !ref self.skipAny() { return false; }
        out = strFromBytes(mem.offset(self.p, start), self.i - start);
        true
    }

    fn badTag(ref self, view str enumName) : bool {
        let k = self.key();
        self.i = self.strAt;
        if self.serde {
            ref self.mismatched("unknown variant `{k}`");
        } else {
            ref self.mismatched("\"{k}\" is not a {enumName}");
        }
        false
    }
}

// serdeName is serde's name for what a read wanted.
fn serdeName(str what) : str {
    match what {
        "a bool" => "a boolean",
        "an integer" => "i64",
        "a number" => "f64",
        "an array" => "a sequence",
        "an object" => "a map",
        _ => what,
    }
}

// intName is the Rust name of the integer type whose range is lo..=hi,
// as serde names what it expected.
fn intName(int lo, int hi) : str {
    if lo == -128 && hi == 127 { return "i8"; }
    if lo == -32768 && hi == 32767 { return "i16"; }
    if lo == -2147483648 && hi == 2147483647 { return "i32"; }
    if lo == int.min && hi == int.max { return "i64"; }
    if lo == 0 && hi == 255 { return "u8"; }
    if lo == 0 && hi == 65535 { return "u16"; }
    if lo == 0 && hi == 4294967295 { return "u32"; }
    "an integer in {lo}..={hi}"
}

// debugStr quotes s as Rust's Debug for str does: "\"", "\\", "\n", "\r",
// "\t", "\0" and "\u{1b}" for other control characters.
fn debugStr(view str s) : str unsafe {
    var b = StrBuf.withCapacity(s.len + 2);
    ref b.writeChar('"');
    let p = core.strData(s);
    var i = 0;
    var from = 0;
    let n = s.len;
    while i < n {
        let c = p[i];
        var esc = "";
        if c == 34 { esc = "\\\""; }
        if c == 92 { esc = "\\\\"; }
        if c == 10 { esc = "\\n"; }
        if c == 13 { esc = "\\r"; }
        if c == 9 { esc = "\\t"; }
        if c == 0 { esc = "\\0"; }
        if esc.isEmpty() && (c < 32 || c == 127) { esc = "\\u\{{c:x}\}"; }
        if !esc.isEmpty() {
            ref b.writeBytes(mem.offset(p, from), i - from);
            ref b.write(esc);
            from = i + 1;
        }
        i += 1;
    }
    ref b.writeBytes(mem.offset(p, from), n - from);
    ref b.writeChar('"');
    ref b.take()
}

// slowFloat reads a number's text with Eisel-Lemire (parseF64), or with
// strtod for the rare value that needs it; both round correctly.
fn slowFloat(*u8 p, int n) : f64 unsafe {
    var f64 fast = 0.0;
    if parseF64(p, n, ref fast) { return fast; }
    var [64]u8 buf;
    if n < 64 {
        let b = mem.cast<u8>(mem.addr(buf));
        memcpy(b, p, n);
        b[n] = 0;
        return strtod(b, mem.null<u8>());
    }
    let s = strFromBytes(p, n);
    strtod(core.strData(s), mem.null<u8>())
}
