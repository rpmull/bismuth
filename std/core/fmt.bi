// Formatting used by string interpolation: "{value:spec}".
//
// spec := [[fill]align][+][#][0][width][.precision][kind]
//   align: < left, > right, ^ center
//   kind:  d (decimal), x / X (hex), b (binary), o (octal), e (exponent),
//          f (fixed), g (general), % (percent), hex (bytes as hex), ? (debug/quoted)

struct Spec {
    u8   fill = 32;
    u8   align = 0;     // 0 default, '<', '>', '^'
    bool plus = false;
    bool alt = false;
    bool zero = false;
    int  width = 0;
    int  prec = -1;
    u8   kind = 0;      // 0 none, else the kind letter; 'h' for "hex"
}

fn parseSpec(view str s) : Spec {
    var sp = Spec {};
    let n = s.len;
    if n == 0 { return sp; }
    var i = 0;
    if s == "hex" { sp.kind = 104; return sp; }
    if s == "?" { sp.kind = 63; return sp; }
    // fill + align
    if n >= 2 && isAlign(s.byteAt(1)) {
        sp.fill = s.byteAt(0);
        sp.align = s.byteAt(1);
        i = 2;
    } else if isAlign(s.byteAt(0)) {
        sp.align = s.byteAt(0);
        i = 1;
    }
    if i < n && s.byteAt(i) == 43 { sp.plus = true; i += 1; }
    if i < n && s.byteAt(i) == 35 { sp.alt = true; i += 1; }
    if i < n && s.byteAt(i) == 48 { sp.zero = true; i += 1; }
    while i < n && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        sp.width = sp.width * 10 + int(s.byteAt(i) - 48);
        i += 1;
    }
    if i < n && s.byteAt(i) == 46 {
        i += 1;
        sp.prec = 0;
        while i < n && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
            sp.prec = sp.prec * 10 + int(s.byteAt(i) - 48);
            i += 1;
        }
    }
    if i < n {
        if s.sub(i, n) == "hex" { sp.kind = 104; } else { sp.kind = s.byteAt(i); }
    }
    sp
}

fn isAlign(u8 c) : bool { c == 60 || c == 62 || c == 94 }

// pad writes piece into b honoring width/fill/align. numeric pieces
// default to right alignment.
fn writePadded(ref StrBuf b, view Spec sp, view str piece, bool numeric) {
    let len = piece.charCount();
    if sp.width <= len {
        ref b.write(piece);
        return;
    }
    let padN = sp.width - len;
    var align = sp.align;
    if align == 0 { align = numeric ? 62 : 60; }
    if sp.zero && numeric && sp.align == 0 {
        // zero padding goes after the sign
        var start = 0;
        if piece.len > 0 && (piece.byteAt(0) == 45 || piece.byteAt(0) == 43) {
            ref b.writeByte(piece.byteAt(0));
            start = 1;
        }
        // and after a # prefix (0x, 0b, 0o)
        if sp.alt && piece.len >= start + 2 && piece.byteAt(start) == 48 {
            let p = piece.byteAt(start + 1);
            if p == 120 || p == 88 || p == 98 || p == 111 {
                ref b.write(piece.sub(start, start + 2));
                start += 2;
            }
        }
        ref b.writeRepeat(48, padN);
        ref b.write(piece.sub(start, piece.len));
        return;
    }
    if align == 60 {
        ref b.write(piece);
        ref b.writeRepeat(sp.fill, padN);
    } else if align == 62 {
        ref b.writeRepeat(sp.fill, padN);
        ref b.write(piece);
    } else {
        let left = padN / 2;
        ref b.writeRepeat(sp.fill, left);
        ref b.write(piece);
        ref b.writeRepeat(sp.fill, padN - left);
    }
}

// decimalLen is the number of decimal digits of v (at least 1).
fn decimalLen(u64 v) : int {
    var n = 1;
    var x = v;
    while x >= 10000 { x = x / 10000; n += 4; }
    if x >= 100 { n += 2; x = x / 100; }
    if x >= 10 { n += 1; }
    n
}

// decimalInto appends v in decimal: the digits are written straight into
// the buffer from the end, two at a time from a table, and every division
// is by a constant (a multiply).
fn decimalInto(u64 v, ref StrBuf b) unsafe {
    let n = decimalLen(v);
    if b.len + n > b.cap { ref b.reserve(n); }
    let pairs = core.strData("00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899");
    let out = mem.offset(b.data, b.len);
    var i = n;
    var x = v;
    while x >= 100 {
        let r = int(x % 100) * 2;
        x = x / 100;
        i -= 2;
        out[i] = pairs[r];
        out[i + 1] = pairs[r + 1];
    }
    if x >= 10 {
        let r = int(x) * 2;
        out[i - 2] = pairs[r];
        out[i - 1] = pairs[r + 1];
    } else {
        out[i - 1] = 48 + u8.wrap(x);
    }
    b.len += n;
}

fn digitsOf(u64 v, u64 base, bool upper, ref StrBuf b) unsafe {
    if base == 10 {
        decimalInto(v, ref b);
        return;
    }
    var [64]u8 buf;
    var i = 64;
    var x = v;
    if x == 0 {
        ref b.writeByte(48);
        return;
    }
    while x > 0 {
        let d = u8.wrap(x % base);
        i -= 1;
        if d < 10 { buf[i] = 48 + d; } else { buf[i] = (upper ? 55 : 87) + d; }
        x = x / base;
    }
    ref b.writeBytes(mem.offset(mem.cast<u8>(mem.addr(buf)), i), 64 - i);
}

fn fmtInt(ref StrBuf b, int v, view str spec) {
    if spec.len == 0 {
        if v < 0 {
            ref b.writeByte(45);
            digitsOf(u64.wrap(0 - v), 10, false, ref b);
        } else {
            digitsOf(u64.wrap(v), 10, false, ref b);
        }
        return;
    }
    let sp = parseSpec(spec);
    if sp.kind == 101 || sp.kind == 102 || sp.kind == 103 || sp.kind == 37 {
        fmtFloat(ref b, f64(v), spec, false);
        return;
    }
    var t = StrBuf.new();
    var mag = v < 0 ? u64.wrap(0 - v) : u64.wrap(v);
    if v < 0 { ref t.writeByte(45); } else if sp.plus { ref t.writeByte(43); }
    writeDigitsKind(ref t, mag, sp);
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

fn writeDigitsKind(ref StrBuf t, u64 mag, view Spec sp) {
    if sp.kind == 120 || sp.kind == 104 {
        if sp.alt { ref t.write("0x"); }
        digitsOf(mag, 16, false, ref t);
    } else if sp.kind == 88 {
        if sp.alt { ref t.write("0X"); }
        digitsOf(mag, 16, true, ref t);
    } else if sp.kind == 98 {
        if sp.alt { ref t.write("0b"); }
        digitsOf(mag, 2, false, ref t);
    } else if sp.kind == 111 {
        if sp.alt { ref t.write("0o"); }
        digitsOf(mag, 8, false, ref t);
    } else {
        digitsOf(mag, 10, false, ref t);
    }
}

fn fmtUint(ref StrBuf b, u64 v, view str spec, int bits) {
    if spec.len == 0 {
        digitsOf(v, 10, false, ref b);
        return;
    }
    let sp = parseSpec(spec);
    if sp.kind == 101 || sp.kind == 102 || sp.kind == 103 || sp.kind == 37 {
        fmtFloat(ref b, f64(v), spec, false);
        return;
    }
    var t = StrBuf.new();
    if sp.plus { ref t.writeByte(43); }
    writeDigitsKind(ref t, v, sp);
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

fn fmtBool(ref StrBuf b, bool v, view str spec) {
    let s = v ? "true" : "false";
    if spec.len == 0 {
        ref b.write(s);
        return;
    }
    writePadded(ref b, parseSpec(spec), s, false);
}

fn fmtChar(ref StrBuf b, char c, view str spec, bool quoted) {
    // the debug form (in a struct, list or with ?) is the char's literal
    if quoted || spec == "?" {
        ref b.writeByte(39);
        if c == '\'' { ref b.write("\\'"); }
        else if c == '\\' { ref b.write("\\\\"); }
        else if c == '\n' { ref b.write("\\n"); }
        else if c == '\t' { ref b.write("\\t"); }
        else if c == '\r' { ref b.write("\\r"); }
        else if c == '\0' { ref b.write("\\0"); }
        else { ref b.writeChar(c); }
        ref b.writeByte(39);
        return;
    }
    if spec.len == 0 {
        ref b.writeChar(c);
        return;
    }
    var t = StrBuf.new();
    ref t.writeChar(c);
    let piece = ref t.take();
    writePadded(ref b, parseSpec(spec), piece, false);
}

fn fmtStr(ref StrBuf b, view str s, view str spec, bool quoted) {
    if quoted || spec == "?" {
        ref b.writeByte(34);
        var i = 0;
        while i < s.len {
            let c = s.byteAt(i);
            if c == 34 { ref b.write("\\\""); }
            else if c == 92 { ref b.write("\\\\"); }
            else if c == 10 { ref b.write("\\n"); }
            else if c == 9 { ref b.write("\\t"); }
            else if c == 13 { ref b.write("\\r"); }
            else { ref b.writeByte(c); }
            i += 1;
        }
        ref b.writeByte(34);
        return;
    }
    if spec.len == 0 {
        ref b.write(s);
        return;
    }
    let sp = parseSpec(spec);
    if sp.prec >= 0 && sp.prec < s.len {
        // precision counts characters: cut after the prec-th, never inside one
        var i = 0;
        var chars = 0;
        while i < s.len && chars < sp.prec {
            i += 1;
            while i < s.len && (s.byteAt(i) & 192) == 128 { i += 1; }
            chars += 1;
        }
        writePadded(ref b, sp, s.sub(0, i), false);
        return;
    }
    writePadded(ref b, sp, s, false);
}

// fmtName writes a plain enum's name or null, padded as spec says (the
// debug spec ? leaves it unquoted).
fn fmtName(ref StrBuf b, view str s, view str spec) {
    if spec.len == 0 || spec == "?" {
        ref b.write(s);
        return;
    }
    fmtStr(ref b, s, spec, false);
}

fn fmtPtr(ref StrBuf b, *u8 p) {
    ref b.write("0x");
    digitsOf(u64(core.bitcast<int>(p)), 16, false, ref b);
}

fn fmtBytes(ref StrBuf b, *u8 p, int n, view str spec) unsafe {
    if spec == "hex" || spec == "x" {
        var i = 0;
        while i < n {
            let v = p[i];
            let hi = v >> 4;
            let lo = v & 15;
            ref b.writeByte(hi < 10 ? 48 + hi : 87 + hi);
            ref b.writeByte(lo < 10 ? 48 + lo : 87 + lo);
            i += 1;
        }
        return;
    }
    ref b.writeByte(91);
    var i = 0;
    while i < n {
        if i > 0 { ref b.write(", "); }
        fmtUint(ref b, u64(p[i]), spec, 8);
        i += 1;
    }
    ref b.writeByte(93);
}

// fmtFloat formats a float. With no precision it prints the shortest
// representation that reads back as the same value, always with a
// fractional part or exponent (1.0, 0.1, 1e+30).
fn fmtFloat(ref StrBuf b, f64 v, view str spec, bool is32) unsafe {
    var [64]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    if spec.len == 0 {
        writeShortestFloat(ref b, v, is32);
        return;
    }
    let sp = parseSpec(spec);
    var prec = sp.prec;
    var kind = sp.kind;
    var val = v;
    var pct = false;
    if kind == 37 {
        val = v * 100.0;
        pct = true;
        kind = 102;
    }
    var t = StrBuf.new();
    // the sign bit, not >= 0.0: -0.0 prints its own minus, and NaN no sign
    if sp.plus && val == val && core.bitcast<int>(val) >= 0 { ref t.writeByte(43); }
    if val != val {
        // C prints a NaN with its sign bit (-nan); NaN has no sign
        ref t.write("nan");
    } else if (kind == 0 || kind == 63) && prec < 0 {
        writeShortestFloat(ref t, val, is32);
    } else {
        if kind == 0 { kind = 102; }
        if prec < 0 { prec = 6; }
        var fmt = "%.*f";
        if kind == 101 { fmt = "%.*e"; }
        if kind == 103 { fmt = "%.*g"; }
        let n = int(fmtFloatC(bp, 64, core.strData(fmt), i32(prec), val));
        if n < 0 {
            ref t.write("?");
        } else if n < 64 {
            ref t.writeBytes(bp, n);
        } else {
            // snprintf returned the length it needed: 1e100 or a long precision
            let big = mem.alloc<u8>(n + 1);
            fmtFloatC(big, n + 1, core.strData(fmt), i32(prec), val);
            ref t.writeBytes(big, n);
            mem.free(big);
        }
    }
    if pct { ref t.writeByte(37); }
    let piece = ref t.take();
    writePadded(ref b, sp, piece, true);
}

fn writeShortestFloat(ref StrBuf b, f64 v, bool is32) unsafe {
    var [64]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    if v != v {
        ref b.write("nan");
        return;
    }
    if v > 1.7976931348623157e308 {
        ref b.write("inf");
        return;
    }
    if v < -1.7976931348623157e308 {
        ref b.write("-inf");
        return;
    }
    // shortest significant digits that read back as the same value
    var p = 1;
    var n = i32(0);
    while p <= 17 {
        n = fmtFloatC(bp, 64, core.strData("%.*e"), i32(p - 1), v);
        let back = strtod(bp, mem.null<u8>());
        if is32 {
            if f32(back) == f32(v) { break; }
        } else if back == v {
            break;
        }
        p += 1;
    }
    // exponent from the %e form
    var e = 0;
    var k = 0;
    while k < int(n) && bp[k] != 101 { k += 1; }
    if k < int(n) {
        var j = k + 1;
        var neg = false;
        if bp[j] == 45 { neg = true; }
        j += 1;
        while j < int(n) {
            e = e * 10 + int(bp[j] - 48);
            j += 1;
        }
        if neg { e = -e; }
    }
    if e >= -5 && e < 17 {
        var decimals = p - 1 - e;
        if decimals < 1 { decimals = 1; }
        n = fmtFloatC(bp, 64, core.strData("%.*f"), i32(decimals), v);
    }
    // make sure it reads as a float
    var hasDot = false;
    var i = 0;
    while i < int(n) {
        let c = bp[i];
        if c == 46 || c == 101 || c == 110 || c == 105 { hasDot = true; }
        i += 1;
    }
    ref b.writeBytes(bp, int(n));
    if !hasDot { ref b.write(".0"); }
}
