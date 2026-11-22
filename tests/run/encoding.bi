// std.encoding.hex and std.encoding.base64: RFC 4648's test vectors in
// the four base64 forms, round trips over every byte value, and the
// inputs decode must refuse.
import std.encoding.base64;
import std.encoding.hex;

fn main() {
    for s in ["", "f", "fo", "foo", "foob", "fooba", "foobar"] {
        let b = s.bytes();
        print("[{s}] [{base64.encode(b)}] [{base64.encodeRaw(b)}] [{hex.encode(b)}] [{hex.encodeUpper(b)}]");
    }
    let List<u8> tricky = [0xfb, 0xff, 0xbf, 0x3e, 0x00];
    print("std {base64.encode(tricky)} url {base64.encodeUrl(tricky)} url raw {base64.encodeUrlRaw(tricky)} raw {base64.encodeRaw(tricky)}");
    print("lengths {base64.encodedLen(5)} {base64.encodedLen(5, pad: false)} {base64.encodedLen(0)}");

    var all = List<u8>();
    for i in 0..256 { ref all.push(u8.wrap(i)); }
    var ok = true;
    for n in 0..=256 {
        let part = all.asSlice().sub(0, n).toList();
        for text in [base64.encode(part), base64.encodeRaw(part), base64.encodeUrl(part), base64.encodeUrlRaw(part)] {
            let back = base64.decode(text).expect("own encoding");
            if back.len != n || hex.encode(back) != hex.encode(part) { ok = false; }
            if text.len() != base64.encodedLen(n, pad: text.endsWith("=") || n % 3 == 0) { ok = false; }
        }
        let h = hex.decode(hex.encode(part)).expect("own hex");
        let u = hex.decode(hex.encodeUpper(part)).expect("own hex");
        if hex.encode(h) != hex.encode(part) || hex.encode(u) != hex.encode(part) { ok = false; }
    }
    print("round trips {ok}");

    print("wrapped {base64.decode("Zm9v\r\nYmFy\n").expect("wrapped")} padded url {base64.decode("-_-_vz4A").expect("url")}");
    for bad in ["Zm9v!", "Z", "Zm9vY", "Zg=", "Zg===", "Zg==Zg==", "=Zg", "Zm9v="] {
        print("bad [{bad}] {base64.decode(bad).isErr()}");
    }
    // the branch-free character classes against the obvious ones, every byte
    var same = true;
    for i in 0..256 {
        let c = u8.wrap(i);
        var want = -1;
        if c >= 65 && c <= 90 { want = i - 65; }
        if c >= 97 && c <= 122 { want = i - 71; }
        if c >= 48 && c <= 57 { want = i + 4; }
        if c == 43 || c == 45 { want = 62; }
        if c == 47 || c == 95 { want = 63; }
        if base64.value(c) != want { same = false; print("value({i}) = {base64.value(c)}, want {want}"); }
    }
    print("character values {same}");
    let stdAlpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let urlAlpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let whole = base64.decode(stdAlpha).expect("alphabet");
    print("alphabet: std {base64.encode(whole) == stdAlpha} url {base64.encodeUrl(whole) == urlAlpha} url decodes {hex.encode(base64.decode(urlAlpha).expect("url")) == hex.encode(whole)}");
    print("spaced {base64.decode(" Zm9v\tYmE =\n").expect("spaced")} {base64.decode("Zg= =").expect("split pad")} not ascii {base64.decode("Zm9vYé==").isErr()} nul {base64.decode("Zm9v\0").isErr()}");
    print("hex {hex.decode("00ff7F80").expect("hex")} {hex.decode("").expect("hex")} odd {hex.decode("abc").isErr()} bad {hex.decode("0g").isErr()} {hex.decode("0x12").err()}");
}
