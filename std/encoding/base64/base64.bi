// base64: the base64 encodings of RFC 4648, standard (+ /) and URL-safe
// (- _), with or without = padding.
//
//   let s = base64.encode(bytes);         // "Zm9vYmE="
//   let u = base64.encodeUrlRaw(bytes);   // "Zm9vYmE", for URLs and JWTs
//   let back = base64.decode(s)?;         // any of the four forms

const STD = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

// encode is standard base64 with padding.
fn encode(view List<u8> data) : str { encodeWith(data, STD, true) }

// encodeRaw is standard base64 without padding.
fn encodeRaw(view List<u8> data) : str { encodeWith(data, STD, false) }

// encodeUrl is URL-safe base64 with padding.
fn encodeUrl(view List<u8> data) : str { encodeWith(data, URL, true) }

// encodeUrlRaw is URL-safe base64 without padding.
fn encodeUrlRaw(view List<u8> data) : str { encodeWith(data, URL, false) }

// encodedLen is the length of the encoding of n bytes.
fn encodedLen(int n, bool pad = true) : int { pad ? (n + 2) / 3 * 4 : (n * 4 + 2) / 3 }

fn encodeWith(view List<u8> data, str alphabet, bool pad) : str unsafe {
    let n = data.len;
    var b = StrBuf.withCapacity(encodedLen(n, pad));
    let p = data.asSlice().data();
    let a = alphabet.cstr();
    var i = 0;
    while i + 2 < n {
        let v = (u32(p[i]) << 16) | (u32(p[i + 1]) << 8) | u32(p[i + 2]);
        ref b.writeByte(a[int(v >> 18)]);
        ref b.writeByte(a[int((v >> 12) & 63)]);
        ref b.writeByte(a[int((v >> 6) & 63)]);
        ref b.writeByte(a[int(v & 63)]);
        i += 3;
    }
    let left = n - i;
    if left == 1 {
        let v = u32(p[i]) << 16;
        ref b.writeByte(a[int(v >> 18)]);
        ref b.writeByte(a[int((v >> 12) & 63)]);
        if pad { ref b.write("=="); }
    } else if left == 2 {
        let v = (u32(p[i]) << 16) | (u32(p[i + 1]) << 8);
        ref b.writeByte(a[int(v >> 18)]);
        ref b.writeByte(a[int((v >> 12) & 63)]);
        ref b.writeByte(a[int((v >> 6) & 63)]);
        if pad { ref b.writeByte(61); }
    }
    ref b.take()
}

// value is the 6-bit value of a base64 character in either alphabet, or -1.
fn value(u8 c) : int {
    if c >= 65 && c <= 90 { return int(c) - 65; }
    if c >= 97 && c <= 122 { return int(c) - 71; }
    if c >= 48 && c <= 57 { return int(c) + 4; }
    if c == 43 || c == 45 { return 62; }   // + and -
    if c == 47 || c == 95 { return 63; }   // / and _
    -1
}

// decode reads standard or URL-safe base64, padded or not. Whitespace is
// skipped (MIME and PEM wrap lines). Padding, when present, must complete
// the last group, and nothing but whitespace may follow it.
fn decode(str text) : List<u8> ! ParseError unsafe {
    let n = text.len();
    let p = text.cstr();
    var out = List<u8>.withCapacity(n / 4 * 3 + 2);
    var u32 acc = 0;
    var chars = 0;      // base64 characters read
    var pads = 0;
    var i = 0;
    while i < n {
        let c = p[i];
        i += 1;
        if c == 32 || c == 10 || c == 13 || c == 9 { continue; }
        if c == 61 {
            pads += 1;
            continue;
        }
        let v = value(c);
        if v < 0 || pads > 0 { return ParseError.Invalid(text); }
        acc = (acc << 6) | u32(v);
        chars += 1;
        if chars % 4 == 0 {
            ref out.push(u8.wrap(acc >> 16));
            ref out.push(u8.wrap(acc >> 8));
            ref out.push(u8.wrap(acc));
            acc = 0;
        }
    }
    let rest = chars % 4;
    if rest == 1 { return ParseError.Invalid(text); }
    if pads > 0 && (rest == 0 || rest + pads != 4) { return ParseError.Invalid(text); }
    if rest == 2 {
        ref out.push(u8.wrap(acc >> 4));
    } else if rest == 3 {
        ref out.push(u8.wrap(acc >> 10));
        ref out.push(u8.wrap(acc >> 2));
    }
    out
}
