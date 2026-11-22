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

// encodeWith encodes with alphabet. STD and URL are encoded without a
// table: see below.
fn encodeWith(view List<u8> data, str alphabet, bool pad) : str unsafe {
    let n = data.len;
    var b = StrBuf.withCapacity(encodedLen(n, pad));
    let p = data.asSlice().data();
    let a = alphabet.cstr();
    let ct = alphabet == STD || alphabet == URL;
    let url = alphabet == URL;
    var i = 0;
    while i < n {
        let left = n - i;
        var v = int(p[i]) << 16;
        if left > 1 { v |= int(p[i + 1]) << 8; }
        if left > 2 { v |= int(p[i + 2]); }
        let k = left >= 3 ? 4 : left + 1;
        for j in 0..k {
            let six = (v >> (18 - 6 * j)) & 63;
            ref b.writeByte(ct ? encodeChar(six, url) : a[six]);
        }
        if pad { for j in k..4 { ref b.writeByte(61); } }
        i += 3;
    }
    ref b.take()
}

// Private keys go through here (PEM), so the standard and URL alphabets
// are encoded and decoded with arithmetic on masks instead of branches or
// table lookups on the bytes: the time taken depends on the length and
// layout of the input (where whitespace and padding fall), not on the
// values of the bytes, as with Go's and BoringSSL's constant-time base64.

// lt is 1 when a < b, else 0 (a and b well within the int range).
priv fn lt(int a, int b) : int { ((a - b) >> 63) & 1 }

// eq is 1 when a == b, else 0 (a and b nonnegative).
priv fn eq(int a, int b) : int { (((a ^ b) - 1) >> 63) & 1 }

// within is 1 when lo <= c <= hi, else 0.
priv fn within(int c, int lo, int hi) : int { lt(c, hi + 1) & (1 - lt(c, lo)) }

// encodeChar is the character for the 6-bit value v: A-Z, a-z, 0-9, then
// + / (or - _ for URL).
priv fn encodeChar(int v, bool url) : u8 {
    var d = 65;
    d += -lt(25, v) & 6;                    // a-z
    d -= -lt(51, v) & 75;                   // 0-9
    d -= -lt(61, v) & (url ? 13 : 15);      // + or -
    d += -lt(62, v) & (url ? 49 : 3);       // / or _
    u8.wrap(v + d)
}

// value is the 6-bit value of a base64 character in either alphabet, or -1.
fn value(u8 c) : int {
    let x = int(c);
    let upper = within(x, 65, 90);
    let lower = within(x, 97, 122);
    let digit = within(x, 48, 57);
    let v62 = eq(x, 43) | eq(x, 45);        // + and -
    let v63 = eq(x, 47) | eq(x, 95);        // / and _
    let ok = upper | lower | digit | v62 | v63;
    let v = (-upper & (x - 65)) | (-lower & (x - 71)) | (-digit & (x + 4)) | (-v62 & 62) | (-v63 & 63);
    (-ok & v) | (ok - 1)
}

// decode reads standard or URL-safe base64, padded or not. Whitespace is
// skipped (MIME and PEM wrap lines). Padding, when present, must complete
// the last group, and nothing but whitespace may follow it.
fn decode(str text) : List<u8> ! ParseError unsafe {
    let n = text.len();
    let p = text.cstr();
    // each step writes the group so far at o, kept once the group is full
    let cap = n / 4 * 3 + 3;
    let buf = mem.alloc<u8>(cap);
    var o = 0;
    var acc = 0;
    var chars = 0;      // base64 characters read
    var pads = 0;
    var bad = 0;
    var i = 0;
    while i < n {
        let c = p[i];
        i += 1;
        let x = int(c);
        let v = value(c);
        let isData = 1 - ((v >> 63) & 1);   // v is -1 for anything else
        let isPad = eq(x, 61);
        let isSpace = eq(x, 32) | eq(x, 10) | eq(x, 13) | eq(x, 9);
        // anything else, or base64 after padding, is an error
        bad |= (1 - (isData | isPad | isSpace)) | (isData & (1 - eq(pads, 0)));
        pads += isPad;
        acc = (-isData & ((acc << 6) | (v & 63))) | ((isData - 1) & acc);
        chars += isData;
        buf[o] = u8.wrap(acc >> 16);
        buf[o + 1] = u8.wrap(acc >> 8);
        buf[o + 2] = u8.wrap(acc);
        let full = isData & eq(chars & 3, 0);
        o += -full & 3;
        acc &= full - 1;
    }
    let rest = chars % 4;
    if bad != 0 || rest == 1 || (pads > 0 && (rest == 0 || rest + pads != 4)) {
        mem.free(buf);
        return ParseError.Invalid(text);
    }
    if rest == 2 {
        buf[o] = u8.wrap(acc >> 4);
        o += 1;
    } else if rest == 3 {
        buf[o] = u8.wrap(acc >> 10);
        buf[o + 1] = u8.wrap(acc >> 2);
        o += 2;
    }
    List<u8>.fromRaw(buf, o, cap)
}
