// Unicode case mapping: str.toUpper and toLower in full (SpecialCasing's
// unconditional mappings, no final-sigma context), char.toUpper and
// toLower by the simple mapping, the ASCII-only forms, and bytes that are
// not UTF-8 kept. The checksums over U+0000..U+1FFFF are Python 3.13's
// (Unicode 15.1, the tables' version) of the same mappings.

fn mix(u32 acc, u32 x) : u32 { (acc * 1000003) ^ x }

fn main() {
    var List<str> samples = ["straße", "İstanbul", "ΑΣ σοφός", "Ǆemal ǅ ǆ", "ﬁne ﬀ", "Ὀδυσσεύς", "ÀÉÎÕÜ àéîõü", "Ꭰ ꭰ", "𐐀 𐐨", "Kelvin K Å", "mixed ASCII 123"];
    for s in samples {
        print(s.toUpper());
        print(s.toLower());
    }
    print("ascii only: {"straße ÀÉ abc".toAsciiUpper()} {"STRASSE ÀÉ ABC".toAsciiLower()}");
    print("chars: {'ß'.toUpper()} {'é'.toUpper()} {'Σ'.toLower()} {'ǅ'.toLower()} {'ǅ'.toUpper()} {'İ'.toLower()} {'a'.toUpper()} {'Z'.toLower()} {'é'.toAsciiUpper()}");
    // bytes that are not UTF-8: a lone continuation byte, a cut sequence, an
    // overlong form; around them the text is mapped
    let List<u8> raw = [97, 0x80, 98, 0xC3, 0xA9, 0xE2, 0x82, 99, 0xC0, 0xAF, 0xC3];
    var sb = StrBuf.new();
    for x in raw { ref sb.writeByte(x); }
    let s = sb.str();
    print("not UTF-8: {s.toUpper().bytes()}");
    var cl = u32(0);
    var cu = u32(0);
    var fl = u32(0);
    var fu = u32(0);
    for cp in 0..0x20000 {
        if cp >= 0xD800 && cp <= 0xDFFF { continue; }
        let c = char(u32(cp));
        cl = mix(cl, u32(c.toLower()));
        cu = mix(cu, u32(c.toUpper()));
        var b = StrBuf.new();
        ref b.writeChar(c);
        let one = b.str();
        for x in one.toLower().bytes() { fl = mix(fl, u32(x)); }
        for x in one.toUpper().bytes() { fu = mix(fu, u32(x)); }
    }
    print("simple lower {cl == 2820253283} upper {cu == 1119252372}; full lower {fl == 1835880337} upper {fu == 2075081909}");
}
