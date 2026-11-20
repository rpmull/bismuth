// hex: bytes as hexadecimal text and back.
//
//   let text = hex.encode(digest);         // "ba7816bf..."
//   let bytes = hex.decode("BA7816bf")?;   // either case

const LOWER = "0123456789abcdef";
const UPPER = "0123456789ABCDEF";

// encode writes each byte as two lowercase hex digits.
fn encode(view List<u8> data) : str { encodeWith(data, LOWER) }

// encodeUpper writes each byte as two uppercase hex digits.
fn encodeUpper(view List<u8> data) : str { encodeWith(data, UPPER) }

fn encodeWith(view List<u8> data, str digits) : str unsafe {
    let n = data.len;
    var b = StrBuf.withCapacity(n * 2);
    let p = data.asSlice().data();
    let d = digits.cstr();
    var i = 0;
    while i < n {
        let x = p[i];
        ref b.writeByte(d[int(x >> 4)]);
        ref b.writeByte(d[int(x & 15)]);
        i += 1;
    }
    ref b.take()
}

// decode reads hex digits in either case, two per byte; anything else,
// or an odd count, is an error.
fn decode(str text) : List<u8> ! ParseError unsafe {
    let n = text.len();
    if n % 2 != 0 { return ParseError.Invalid(text); }
    var out = List<u8>.withCapacity(n / 2);
    let p = text.cstr();
    var i = 0;
    while i < n {
        let hi = digit(p[i]);
        let lo = digit(p[i + 1]);
        if hi < 0 || lo < 0 { return ParseError.Invalid(text); }
        ref out.push(u8.wrap((hi << 4) | lo));
        i += 2;
    }
    out
}

// digit is the value of one hex digit, or -1.
fn digit(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}
