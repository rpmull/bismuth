// obj_xml: a small XML tokenizer for the object file tests (the part of
// Go's encoding/xml Decoder.Token they use, strict): start elements with
// namespace-resolved names and attributes, character data with entities
// decoded, end elements; comments, processing instructions and doctypes
// are skipped. Malformed XML (unbalanced or mismatched tags, a bad entity,
// a stray '<' or '&') is an error.

const TOK_START = 0;
const TOK_END = 1;
const TOK_CHARS = 2;

struct Tok {
    int kind;
    str space;
    str local;
    List<str> attrLocal;
    List<str> attrVal;
    str text;
}

fn tok(int kind, str space, str local, str text) : Tok {
    Tok { kind: kind, space: space, local: local, attrLocal: List<str>(), attrVal: List<str>(), text: text }
}

fn isNameByte(int c) : bool {
    (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95 || c == 45 || c == 46 || c == 58 || c >= 128
}

fn isSpace(int c) : bool { c == 32 || c == 9 || c == 10 || c == 13 }

// unescape decodes entity and character references (err on a bad one or
// a stray '<').
fn unescape(view str s, ref str err) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c == 60 {
            err = "unexpected <";
            return "";
        }
        if c != 38 {
            ref b.writeByte(s.byteAt(i));
            i += 1;
            continue;
        }
        let semi = s.find(";", i) ?? -1;
        if semi < 0 {
            err = "invalid character entity";
            return "";
        }
        let name = s.sub(i + 1, semi);
        if name == "amp" { ref b.write("&"); }
        else if name == "lt" { ref b.write("<"); }
        else if name == "gt" { ref b.write(">"); }
        else if name == "quot" { ref b.write("\""); }
        else if name == "apos" { ref b.write("'"); }
        else if name.startsWith("#") {
            var r = 0;
            var j = 1;
            var base = 10;
            if name.len() > 1 && (name.byteAt(1) == u8(120)) {
                base = 16;
                j = 2;
            }
            if j >= name.len() {
                err = "invalid character entity &{name};";
                return "";
            }
            while j < name.len() {
                let d = int(name.byteAt(j));
                var v = -1;
                if d >= 48 && d <= 57 { v = d - 48; }
                else if base == 16 && d >= 97 && d <= 102 { v = d - 87; }
                else if base == 16 && d >= 65 && d <= 70 { v = d - 55; }
                if v < 0 {
                    err = "invalid character entity &{name};";
                    return "";
                }
                r = r * base + v;
                j += 1;
            }
            writeRune(ref b, r);
        } else {
            err = "invalid character entity &{name};";
            return "";
        }
        i = semi + 1;
    }
    b.str()
}

fn writeRune(ref StrBuf b, int r) {
    if r < 128 {
        ref b.writeByte(u8(r));
    } else if r < 2048 {
        ref b.writeByte(u8(192 | (r >> 6)));
        ref b.writeByte(u8(128 | (r & 63)));
    } else if r < 65536 {
        ref b.writeByte(u8(224 | (r >> 12)));
        ref b.writeByte(u8(128 | ((r >> 6) & 63)));
        ref b.writeByte(u8(128 | (r & 63)));
    } else {
        ref b.writeByte(u8(240 | (r >> 18)));
        ref b.writeByte(u8(128 | ((r >> 12) & 63)));
        ref b.writeByte(u8(128 | ((r >> 6) & 63)));
        ref b.writeByte(u8(128 | (r & 63)));
    }
}

// Scope is one element's namespace declarations.
struct Scope {
    List<str> prefix;
    List<str> uri;
    str raw;
}

fn resolve(view List<Scope> stack, view str prefix) : str {
    var i = stack.len() - 1;
    while i >= 0 {
        var k = stack[i].prefix.len() - 1;
        while k >= 0 {
            if stack[i].prefix[k] == prefix { return stack[i].uri[k]; }
            k -= 1;
        }
        i -= 1;
    }
    if prefix == "xmlns" { return "xmlns"; }
    prefix
}

fn splitName(view str n, ref str prefix) : str {
    let c = n.find(":") ?? -1;
    if c < 0 {
        prefix = "";
        return n;
    }
    prefix = n.sub(0, c);
    n.sub(c + 1, n.len())
}

// tokens tokenizes src; err is "" or why it is not well formed.
fn tokens(view str s, ref str err) : List<Tok> {
    err = "";
    var out = List<Tok>();
    var stack = List<Scope>();
    var i = 0;
    let n = s.len();
    while i < n {
        if s.byteAt(i) != u8(60) {
            var j = i;
            while j < n && s.byteAt(j) != u8(60) { j += 1; }
            let text = unescape(s.sub(i, j), ref err);
            if err != "" { return out; }
            ref out.push(tok(TOK_CHARS, "", "", text));
            i = j;
            continue;
        }
        let rest = s.sub(i, n);
        if rest.startsWith("<?") {
            let e = s.find("?>", i) ?? -1;
            if e < 0 {
                err = "unterminated <?";
                return out;
            }
            i = e + 2;
            continue;
        }
        if rest.startsWith("<!--") {
            let e = s.find("-->", i) ?? -1;
            if e < 0 {
                err = "unterminated comment";
                return out;
            }
            i = e + 3;
            continue;
        }
        if rest.startsWith("<!") {
            let e = s.find(">", i) ?? -1;
            if e < 0 {
                err = "unterminated <!";
                return out;
            }
            i = e + 1;
            continue;
        }
        if rest.startsWith("</") {
            var j = i + 2;
            while j < n && isNameByte(int(s.byteAt(j))) { j += 1; }
            let name = s.sub(i + 2, j);
            while j < n && isSpace(int(s.byteAt(j))) { j += 1; }
            if j >= n || s.byteAt(j) != u8(62) {
                err = "invalid end tag";
                return out;
            }
            if stack.len() == 0 || stack[stack.len() - 1].raw != name {
                err = "unexpected end element </{name}>";
                return out;
            }
            var prefix = "";
            let local = splitName(name, ref prefix);
            ref out.push(tok(TOK_END, resolve(stack, prefix), local, ""));
            ref stack.truncate(stack.len() - 1);
            i = j + 1;
            continue;
        }
        // start tag
        var j = i + 1;
        while j < n && isNameByte(int(s.byteAt(j))) { j += 1; }
        let name = s.sub(i + 1, j);
        if name == "" {
            err = "expected element name after <";
            return out;
        }
        var sc = Scope { prefix: List<str>(), uri: List<str>(), raw: name };
        var anames = List<str>();
        var avals = List<str>();
        var selfClose = false;
        loop {
            while j < n && isSpace(int(s.byteAt(j))) { j += 1; }
            if j >= n {
                err = "unexpected EOF";
                return out;
            }
            if s.byteAt(j) == u8(62) {
                j += 1;
                break;
            }
            if s.byteAt(j) == u8(47) {
                if j + 1 >= n || s.byteAt(j + 1) != u8(62) {
                    err = "expected /> in element";
                    return out;
                }
                selfClose = true;
                j += 2;
                break;
            }
            let a0 = j;
            while j < n && isNameByte(int(s.byteAt(j))) { j += 1; }
            let an = s.sub(a0, j);
            if an == "" || j >= n || s.byteAt(j) != u8(61) {
                err = "attribute name without = in element";
                return out;
            }
            j += 1;
            if j >= n || (s.byteAt(j) != u8(34) && s.byteAt(j) != u8(39)) {
                err = "unquoted or missing attribute value in element";
                return out;
            }
            let q = s.sub(j, j + 1);
            let e = s.find(q, j + 1) ?? -1;
            if e < 0 {
                err = "unterminated attribute value";
                return out;
            }
            let v = unescape(s.sub(j + 1, e), ref err);
            if err != "" { return out; }
            j = e + 1;
            ref anames.push(an);
            ref avals.push(v);
            if an == "xmlns" {
                ref sc.prefix.push("");
                ref sc.uri.push(v);
            } else if an.startsWith("xmlns:") {
                ref sc.prefix.push(an.sub(6, an.len()));
                ref sc.uri.push(v);
            }
        }
        ref stack.push(sc);
        var prefix = "";
        let local = splitName(name, ref prefix);
        var t = tok(TOK_START, resolve(stack, prefix), local, "");
        var k = 0;
        while k < anames.len() {
            var ap = "";
            ref t.attrLocal.push(splitName(anames[k], ref ap));
            ref t.attrVal.push(avals[k]);
            k += 1;
        }
        ref out.push(t);
        if selfClose {
            ref out.push(tok(TOK_END, resolve(stack, prefix), local, ""));
            ref stack.truncate(stack.len() - 1);
        }
        i = j;
    }
    if stack.len() > 0 { err = "unexpected EOF"; }
    out
}
