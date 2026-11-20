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
    print("hex {hex.decode("00ff7F80").expect("hex")} {hex.decode("").expect("hex")} odd {hex.decode("abc").isErr()} bad {hex.decode("0g").isErr()} {hex.decode("0x12").err()}");
}
