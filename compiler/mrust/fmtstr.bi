// mrust.fmtstr: Rust format strings (println!, format!, write!) split into
// literal text and placeholders, so the emitter can write Bismuth
// interpolation: "{} is {:>5.2}" with args (a, b) -> "{a} is {b:>5.2}".

struct Piece {
    bool isArg = false;
    str text = "";        // literal text (decoded)
    str argName = "";     // named / inline argument (`{x}`), "" for positional
    int argIndex = -1;    // positional index (explicit or implicit)
    str spec = "";        // Bismuth format spec (without the leading `:`)
    bool debug = false;   // `?` or `#?`
    bool hasSpec = false;
    bool hasPrecision = false;
    str width = "";
}

// parse splits a Rust format string. Implicit `{}` placeholders count up
// from 0, as Rust's do.
fn parse(view str fmt) : List<Piece> {
    var out = List<Piece>();
    var lit = StrBuf.new();
    var next = 0;
    var i = 0;
    while i < fmt.len() {
        let c = fmt.byteAt(i);
        if c == 123 {
            if i + 1 < fmt.len() && fmt.byteAt(i + 1) == 123 {
                ref lit.writeByte(123);
                i += 2;
                continue;
            }
            // placeholder
            if lit.len() > 0 {
                ref out.push(Piece { text: lit.str() });
                lit = StrBuf.new();
            }
            let close = fmt.find("\}", i);
            let end = close ?? fmt.len();
            let inner = fmt.sub(i + 1, end);
            i = end + 1;
            var p = Piece { isArg: true };
            let colon = inner.find(":");
            var argPart = inner;
            var spec = "";
            if colon != null {
                argPart = inner.sub(0, colon);
                spec = inner.sub(colon + 1, inner.len());
            }
            argPart = argPart.trim();
            if argPart == "" {
                p.argIndex = next;
                next += 1;
            } else if argPart.byteAt(0) >= 48 && argPart.byteAt(0) <= 57 {
                p.argIndex = argPart.parseInt().or(0);
            } else {
                p.argName = argPart;
            }
            if spec.endsWith("?") {
                p.debug = true;
                spec = spec.sub(0, spec.len() - 1);
                if spec.endsWith("#") { spec = spec.sub(0, spec.len() - 1); }
            }
            // a width taken from an argument (`{:>w$}`, `{:>1$}`): kept apart
            let dl = spec.find("$");
            if dl != null {
                var s0 = dl;
                while s0 > 0 && (isWordByte(spec.byteAt(s0 - 1))) { s0 -= 1; }
                p.width = spec.sub(s0, dl);
                spec = "{spec.sub(0, s0)}{spec.sub(dl + 1, spec.len())}";
            }
            if spec.contains("$") || spec.contains("*") {
                spec = "";
            }
            p.hasPrecision = spec.contains(".");
            p.hasSpec = spec != "";
            p.spec = spec;
            ref out.push(p);
            continue;
        }
        if c == 125 && i + 1 < fmt.len() && fmt.byteAt(i + 1) == 125 {
            ref lit.writeByte(125);
            i += 2;
            continue;
        }
        ref lit.writeByte(c);
        i += 1;
    }
    if lit.len() > 0 { ref out.push(Piece { text: lit.str() }); }
    out
}

// escapeLit writes text as the inside of a Bismuth string literal.
fn escapeLit(view str s) : str {
    var b = StrBuf.new();
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c == 92 { ref b.write("\\\\"); }
        else if c == 34 { ref b.write("\\\""); }
        else if c == 123 { ref b.write("\\\{"); }
        else if c == 125 { ref b.write("\\\}"); }
        else if c == 10 { ref b.write("\\n"); }
        else if c == 13 { ref b.write("\\r"); }
        else if c == 9 { ref b.write("\\t"); }
        else if c == 0 { ref b.write("\\0"); }
        else { ref b.writeByte(c); }
    }
    b.str()
}

fn quote(view str s) : str { "\"{escapeLit(s)}\"" }

fn isWordByte(byte c) : bool { c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 95 }
