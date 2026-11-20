// UTF-8: strings are bytes, and text fields move their caret and delete by
// whole code points. Malformed bytes read as U+FFFD, one byte each, so
// every index the functions return is still inside the string.

// utf8Decode reads the code point starting at byte i: the code point and
// how many bytes it takes.
fn utf8Decode(view str s, int i) : (int, int) {
    let n = s.len();
    let b0 = int(s.byteAt(i));
    if b0 < 0x80 { return (b0, 1); }
    var need = 0;
    var cp = 0;
    var lowest = 0;
    if b0 & 0xe0 == 0xc0 {
        need = 1;
        cp = b0 & 0x1f;
        lowest = 0x80;
    } else if b0 & 0xf0 == 0xe0 {
        need = 2;
        cp = b0 & 0x0f;
        lowest = 0x800;
    } else if b0 & 0xf8 == 0xf0 {
        need = 3;
        cp = b0 & 0x07;
        lowest = 0x10000;
    } else {
        return (0xfffd, 1);
    }
    if i + need >= n { return (0xfffd, 1); }
    for k in 1..need + 1 {
        let b = int(s.byteAt(i + k));
        if b & 0xc0 != 0x80 { return (0xfffd, 1); }
        cp = (cp << 6) | (b & 0x3f);
    }
    if cp < lowest || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) { return (0xfffd, 1); }
    (cp, need + 1)
}

// utf8Next is the index after the code point at i.
fn utf8Next(view str s, int i) : int {
    if i >= s.len() { return s.len(); }
    let (cp, n) = utf8Decode(s, i);
    i + n
}

// utf8Prev is the index of the code point that ends at i.
fn utf8Prev(view str s, int i) : int {
    if i <= 0 { return 0; }
    // back over at most three continuation bytes, then check that the
    // lead byte really spans up to i
    var j = i - 1;
    var k = 0;
    while j > 0 && k < 3 && int(s.byteAt(j)) & 0xc0 == 0x80 {
        j -= 1;
        k += 1;
    }
    let (cp, n) = utf8Decode(s, j);
    j + n == i ? j : i - 1
}

// utf8Write appends a code point.
fn utf8Write(ref StrBuf b, int cp) {
    if cp < 0x80 {
        ref b.writeByte(u8(cp));
    } else if cp < 0x800 {
        ref b.writeByte(u8(0xc0 | (cp >> 6)));
        ref b.writeByte(u8(0x80 | (cp & 0x3f)));
    } else if cp < 0x10000 {
        ref b.writeByte(u8(0xe0 | (cp >> 12)));
        ref b.writeByte(u8(0x80 | ((cp >> 6) & 0x3f)));
        ref b.writeByte(u8(0x80 | (cp & 0x3f)));
    } else {
        ref b.writeByte(u8(0xf0 | (cp >> 18)));
        ref b.writeByte(u8(0x80 | ((cp >> 12) & 0x3f)));
        ref b.writeByte(u8(0x80 | ((cp >> 6) & 0x3f)));
        ref b.writeByte(u8(0x80 | (cp & 0x3f)));
    }
}

// utf8Count is the number of code points in s.
fn utf8Count(view str s) : int {
    var i = 0;
    var n = 0;
    while i < s.len() {
        i = utf8Next(s, i);
        n += 1;
    }
    n
}
