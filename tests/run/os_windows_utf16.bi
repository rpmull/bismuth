// std.os.windows's plain-Bismuth part, on every OS: UTF-16 conversion
// (RFC 2781) with invalid input replaced by U+FFFD, and IP address text
// (RFC 5952).

import std.os.windows;

fn hex16(view List<u16> w) : str {
    var b = StrBuf.new();
    for c in w {
        if b.len() > 0 { ref b.writeByte(32); }
        ref b.write("{c:x}");
    }
    ref b.take()
}

fn main() {
    // RFC 2781 section 2.1's example and the edges of each UTF-8 length
    for s in ["", "A", "é", "€", "\u{FFFF}", "\u{10000}", "\u{10437}", "\u{24B62}", "\u{10FFFF}", "a😀b"] {
        let w = windows.toUtf16(s);
        print("{s.len()} bytes -> [{hex16(w)}] -> {windows.fromUtf16(w) == s}");
    }
    let z = windows.wide("ok");
    print("wide: [{hex16(z)}] len {windows.wideLen(z)}");

    // invalid UTF-8: one U+FFFD per maximal part of a sequence that cannot be completed
    print("stray continuation: [{hex16(windows.toUtf16("a\x80b"))}]");
    print("overlong: [{hex16(windows.toUtf16("\xc0\x80"))}]");
    print("encoded surrogate: [{hex16(windows.toUtf16("\xed\xa0\x80"))}]");
    print("past U+10FFFF: [{hex16(windows.toUtf16("\xf4\x90\x80\x80"))}]");
    print("cut short: [{hex16(windows.toUtf16("x\xe2\x82"))}] [{hex16(windows.toUtf16("\xf0\x9f\x98y"))}] [{hex16(windows.toUtf16("\xf0"))}]");
    print("bad leads: [{hex16(windows.toUtf16("\xf5\x80\xff\xfe"))}]");
    // Unicode 3.9's Table 3-8: "\x61\xF1\x80\x80\xE1\x80\xC2\x62\x80\x63\x80\xBF\x64"
    print("table 3-8: [{hex16(windows.toUtf16("a\xf1\x80\x80\xe1\x80\xc2b\x80c\x80\xbfd"))}]");

    // invalid UTF-16: unpaired surrogates become U+FFFD
    let List<u16> lone = [104, 55357, 105, 56832, 55357];
    print("lone surrogates: {windows.fromUtf16(lone)}");
    let List<u16> withNul = [97, 0, 98];
    print("NULs kept: {windows.fromUtf16(withNul).len()} bytes, wideLen {windows.wideLen(withNul)}");

    // RFC 5952 section 4's examples, and IPv4
    let List<List<u8>> addrs = [
        [32, 1, 13, 184, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
        [32, 1, 13, 184, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1],
        [32, 1, 13, 184, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0],
        [32, 1, 13, 184, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1],
        [32, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1],
        [32, 1, 13, 184, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1],
        [32, 1, 13, 184, 170, 170, 187, 187, 204, 204, 221, 221, 238, 238, 255, 255],
        [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
        [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 192, 0, 2, 1],
        [254, 128, 0, 0, 0, 0, 0, 0, 2, 26, 43, 255, 254, 60, 77, 94],
        [10, 0, 0, 1],
        [255, 255, 255, 255],
        [1, 2, 3],
    ];
    for a in addrs { print("\"{windows.ipText(a)}\""); }
}
