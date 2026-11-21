// rpc: JSON-RPC 2.0 framing for the language server and JSON text as Go's
// encoding/json writes it (a port of lsp/jsonrpc.go).
//
// Results are built as JSON text: objects from Go structs keep their field
// order, objects from Go maps have their keys sorted, as encoding/json
// writes them.

import std.encoding.json;

@cname("read") extern c fn c_read(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn c_write(i32 fd, *u8 buf, int n) : int;
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;

// error codes
const CODE_PARSE_ERROR = -32700;
const CODE_INVALID_REQUEST = -32600;
const CODE_METHOD_NOT_FOUND = -32601;
const CODE_INVALID_PARAMS = -32602;
const CODE_INTERNAL_ERROR = -32603;
const CODE_NOT_INITIALIZED = -32002;
const CODE_REQUEST_FAILED = -32803;

// Reader reads framed messages from a file descriptor.
struct Reader {
    int fd;
    List<u8> buf;
    int pos;
    bool eof;
}

fn newReader(int fd) : Reader { Reader { fd: fd, buf: List<u8>(), pos: 0, eof: false } }

impl Reader {
    // buffered reports whether unread bytes are buffered.
    fn buffered(view self) : bool { self.pos < self.buf.len() }

    // fill reads more input; false at the end of it.
    fn fill(ref self) : bool unsafe {
        if self.eof { return false; }
        if self.pos > 0 && self.pos == self.buf.len() {
            self.buf = List<u8>();
            self.pos = 0;
        }
        var [65536]u8 tmp;
        let n = c_read(i32.wrap(self.fd), mem.cast<u8>(mem.addr(tmp)), 65536);
        if n <= 0 {
            self.eof = true;
            return false;
        }
        var i = 0;
        while i < n {
            ref self.buf.push(tmp[i]);
            i += 1;
        }
        true
    }

    // waitReadable waits up to ms milliseconds (-1: forever) for input and
    // reports whether there is some.
    fn waitReadable(ref self, int ms) : bool unsafe {
        if self.buffered() || self.eof { return true; }
        var [8]u8 pfd;
        let p = mem.cast<u8>(mem.addr(pfd));
        mem.cast<i32>(p)[0] = i32.wrap(self.fd);
        mem.cast<i16>(mem.offset(p, 4))[0] = i16.wrap(1);
        mem.cast<i16>(mem.offset(p, 6))[0] = i16.wrap(0);
        var t = ms;
        if t > 2000000000 { t = 2000000000; }
        let r = c_poll(p, u64.wrap(1), i32.wrap(t));
        r > 0
    }

    // line reads one header line without its line ending; ok is false at
    // the end of input.
    fn line(ref self, ref bool ok) : str {
        var b = StrBuf.new();
        loop {
            if self.pos >= self.buf.len() {
                if !ref self.fill() {
                    ok = b.len() > 0;
                    return b.str();
                }
            }
            let c = self.buf[self.pos];
            self.pos += 1;
            if c == 10 { break; }
            ref b.writeByte(c);
        }
        ok = true;
        var s = b.str();
        if s.endsWith("\r") { s = s.sub(0, s.len() - 1); }
        s
    }

    // body reads n bytes; ok is false when the input ends first.
    fn body(ref self, int n, ref bool ok) : str {
        var b = StrBuf.new();
        while b.len() < n {
            if self.pos >= self.buf.len() {
                if !ref self.fill() {
                    ok = false;
                    return b.str();
                }
            }
            ref b.writeByte(self.buf[self.pos]);
            self.pos += 1;
        }
        ok = true;
        b.str()
    }
}

// Message is one decoded JSON-RPC message.
struct Message {
    json.Value v;
    str id;         // the id as JSON text ("" for none)
    str method;
    bool parseError;
    str errMsg;
}

// readMessage reads one Content-Length framed message; it returns 0 for a
// message, 1 at the end of input and 2 for an unreadable header (the
// error in m.errMsg).
fn readMessage(ref Reader r, ref Message m) : int {
    var length = -1;
    var lenText = "";
    var any = false;
    loop {
        var ok = false;
        let l = ref r.line(ref ok);
        if !ok { return 1; }
        if l == "" {
            if any { break; }
            continue;
        }
        any = true;
        let colon = l.find(":");
        if colon == null { continue; }
        let key = l.sub(0, colon).trim().toLower();
        if key == "content-length" {
            lenText = l.sub(colon + 1, l.len()).trim();
            length = atoiStrict(lenText);
        }
    }
    if length < 0 {
        m.errMsg = "bad Content-Length {goQuote(lenText)}";
        return 2;
    }
    var ok = false;
    let body = ref r.body(length, ref ok);
    if !ok { return 1; }
    match json.parse(body) {
        Ok(v) => {
            m.v = v;
            m.parseError = false;
            m.method = v["method"].str() ?? "";
            m.id = if v.has("id") { rawId(v["id"]) } else { "" };
        },
        Err(e) => {
            m.parseError = true;
            m.errMsg = e.message();
            m.method = "";
            m.id = "";
        },
    }
    0
}

fn atoiStrict(view str s) : int {
    if s.len() == 0 { return -1; }
    var v = 0;
    var i = 0;
    var neg = false;
    if s.byteAt(0) == 43 || s.byteAt(0) == 45 {
        neg = s.byteAt(0) == 45;
        i = 1;
        if s.len() == 1 { return -1; }
    }
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return -1; }
        v = v * 10 + c - 48;
        i += 1;
    }
    if neg { return -1; }
    v
}

// rawId is a request id as the JSON text it came as ("" when absent or
// null).
fn rawId(view json.Value v) : str {
    if v.isNull() { return "null"; }
    match v {
        Int(i) => "{i}",
        Float(f) => json.stringify(v),
        Str(s) => jstr(s),
        _ => json.stringify(v),
    }
}

// writeMessage writes one framed message.
fn writeMessage(view str body) unsafe {
    let head = "Content-Length: {body.len()}\r\n\r\n";
    writeAll(head);
    writeAll(body);
}

fn writeAll(view str s) unsafe {
    var off = 0;
    while off < s.len() {
        let n = c_write(i32.wrap(1), mem.offset(s.cstr(), off), s.len() - off);
        if n <= 0 { return; }
        off += n;
    }
}

// ---------------------------------------------------------------- JSON text

// jstr is s as encoding/json writes a string: HTML-safe, with invalid
// UTF-8 replaced.
fn jstr(view str s) : str {
    var b = StrBuf.new();
    ref b.writeByte(34);
    let hexd = "0123456789abcdef";
    var i = 0;
    let n = s.len();
    while i < n {
        let c = int(s.byteAt(i));
        if c < 128 {
            if c == 34 { ref b.write("\\\""); }
            else if c == 92 { ref b.write("\\\\"); }
            else if c == 10 { ref b.write("\\n"); }
            else if c == 13 { ref b.write("\\r"); }
            else if c == 9 { ref b.write("\\t"); }
            else if c < 32 || c == 60 || c == 62 || c == 38 {
                ref b.write("\\u00");
                ref b.write(hexd.sub(c >> 4, (c >> 4) + 1));
                ref b.write(hexd.sub(c & 15, (c & 15) + 1));
            } else {
                ref b.writeByte(u8(c));
            }
            i += 1;
            continue;
        }
        let w = utf8Width(s, i);
        if w == 0 {
            ref b.write("\\ufffd");
            i += 1;
            continue;
        }
        // U+2028 and U+2029
        if w == 3 && c == 226 && int(s.byteAt(i + 1)) == 128 && (int(s.byteAt(i + 2)) == 168 || int(s.byteAt(i + 2)) == 169) {
            if int(s.byteAt(i + 2)) == 168 { ref b.write("\\u2028"); } else { ref b.write("\\u2029"); }
            i += 3;
            continue;
        }
        var k = 0;
        while k < w {
            ref b.writeByte(s.byteAt(i + k));
            k += 1;
        }
        i += w;
    }
    ref b.writeByte(34);
    b.str()
}

// utf8Width is the length of the valid UTF-8 sequence at s[i], or 0.
fn utf8Width(view str s, int i) : int {
    let n = s.len();
    let c = int(s.byteAt(i));
    if c < 128 { return 1; }
    var w = 0;
    var min = 0;
    var r = 0;
    if c >= 194 && c <= 223 {
        w = 2;
        r = c & 31;
        min = 128;
    } else if c >= 224 && c <= 239 {
        w = 3;
        r = c & 15;
        min = 2048;
    } else if c >= 240 && c <= 244 {
        w = 4;
        r = c & 7;
        min = 65536;
    } else {
        return 0;
    }
    if i + w > n { return 0; }
    var k = 1;
    while k < w {
        let d = int(s.byteAt(i + k));
        if d < 128 || d > 191 { return 0; }
        r = (r << 6) | (d & 63);
        k += 1;
    }
    if r < min || r > 1114111 || (r >= 55296 && r <= 57343) { return 0; }
    w
}

fn jbool(bool b) : str { if b { "true" } else { "false" } }

// goQuote is strconv.Quote for ASCII text.
fn goQuote(view str s) : str {
    var b = StrBuf.new();
    ref b.writeByte(34);
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c == 34 || c == 92 {
            ref b.writeByte(92);
            ref b.writeByte(u8(c));
        } else if c == 10 {
            ref b.write("\\n");
        } else if c == 9 {
            ref b.write("\\t");
        } else if c == 13 {
            ref b.write("\\r");
        } else if c < 32 || c == 127 {
            let hexd = "0123456789abcdef";
            ref b.write("\\x");
            ref b.write(hexd.sub(c >> 4, (c >> 4) + 1));
            ref b.write(hexd.sub(c & 15, (c & 15) + 1));
        } else {
            ref b.writeByte(u8(c));
        }
        i += 1;
    }
    ref b.writeByte(34);
    b.str()
}

// jlist joins JSON values into an array; nil arrays are "null" (Go's nil
// slices), so callers pass orNull for those.
fn jarr(view List<str> items) : str {
    var b = StrBuf.new();
    ref b.writeByte(91);
    var i = 0;
    while i < items.len() {
        if i > 0 { ref b.writeByte(44); }
        ref b.write(items[i]);
        i += 1;
    }
    ref b.writeByte(93);
    b.str()
}

// jarrNil is a Go slice that is nil when empty.
fn jarrNil(view List<str> items) : str {
    if items.len() == 0 { return "null"; }
    jarr(items)
}

fn jints(view List<int> xs) : str {
    var b = StrBuf.new();
    ref b.writeByte(91);
    var i = 0;
    while i < xs.len() {
        if i > 0 { ref b.writeByte(44); }
        ref b.write("{xs[i]}");
        i += 1;
    }
    ref b.writeByte(93);
    b.str()
}
