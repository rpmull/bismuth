// std.text.unicode against the Unicode conformance test of the tables'
// version (testdata/unicode/NormalizationTest.txt, Unicode 15.1.0, every
// part): each line's five invariants, then that every code point Part 1
// does not list is left alone by all four forms; then the quick checks,
// combining classes, combining marks, Hangul and bytes that are not UTF-8.
import std.io.fs;
import std.text.unicode;

fn ch(int c) : char { char(u32(c)) }

fn text(view str hexes) : str {
    var b = StrBuf.new();
    for h in hexes.trim().split(" ") {
        if h.isEmpty() { continue; }
        ref b.writeChar(ch("0x{h}".parseInt().expect("hex code point")));
    }
    ref b.take()
}

fn codes(view str s) : str {
    var parts = List<str>();
    for c in s.chars() { ref parts.push("{int(c):04X}"); }
    parts.join(" ")
}

fn main() : void ! fs.IoError {
    let file = fs.readText("testdata/unicode/NormalizationTest.txt")?;
    var part = -1;
    var counts = List<int>();
    var failures = 0;
    var inPart1 = List<bool>();
    for k in 0..0x110000 { ref inPart1.push(false); }
    for line in file.lines() {
        if line.startsWith("@Part") {
            part += 1;
            ref counts.push(0);
            continue;
        }
        if line.startsWith("#") || line.trim().isEmpty() { continue; }
        let cols = line.split(";");
        let c1 = text(cols[0]);
        let c2 = text(cols[1]);
        let c3 = text(cols[2]);
        let c4 = text(cols[3]);
        let c5 = text(cols[4]);
        counts[part] = counts[part] + 1;
        if part == 1 { inPart1["0x{cols[0].trim()}".parseInt().expect("hex code point")] = true; }
        var ok = c2 == unicode.nfc(c1) && c2 == unicode.nfc(c2) && c2 == unicode.nfc(c3);
        ok = ok && c4 == unicode.nfc(c4) && c4 == unicode.nfc(c5);
        ok = ok && c3 == unicode.nfd(c1) && c3 == unicode.nfd(c2) && c3 == unicode.nfd(c3);
        ok = ok && c5 == unicode.nfd(c4) && c5 == unicode.nfd(c5);
        for c in [c1, c2, c3, c4, c5] {
            ok = ok && c4 == unicode.nfkc(c) && c5 == unicode.nfkd(c);
        }
        ok = ok && unicode.isNormalized(c2, unicode.Form.Nfc) && unicode.isNormalized(c3, unicode.Form.Nfd);
        ok = ok && unicode.isNormalized(c4, unicode.Form.Nfkc) && unicode.isNormalized(c5, unicode.Form.Nfkd);
        ok = ok && unicode.isNormalized(c1, unicode.Form.Nfd) == (c1 == c3);
        ok = ok && unicode.isNormalized(c1, unicode.Form.Nfc) == (c1 == c2);
        if !ok {
            failures += 1;
            if failures <= 10 {
                print("FAIL part {part}: {line}");
                print("  nfc {codes(unicode.nfc(c1))}, nfd {codes(unicode.nfd(c1))}, nfkc {codes(unicode.nfkc(c1))}, nfkd {codes(unicode.nfkd(c1))}");
            }
        }
    }
    for i, n in counts { print("part {i}: {n} lines"); }
    print("failures: {failures}");

    // every other code point is its own normal form
    var unchanged = 0;
    var changed = 0;
    for cp in 0..0x110000 {
        if (cp >= 0xD800 && cp < 0xE000) || inPart1[cp] { continue; }
        var b = StrBuf.new();
        ref b.writeChar(ch(cp));
        let x = ref b.take();
        if unicode.nfc(x) == x && unicode.nfd(x) == x && unicode.nfkc(x) == x && unicode.nfkd(x) == x {
            unchanged += 1;
        } else {
            changed += 1;
            if changed <= 10 { print("FAIL U+{cp:04X} is changed"); }
        }
    }
    print("other code points unchanged: {unchanged}, changed: {changed}");

    // the rest of the API
    print("version {unicode.UNICODE_VERSION}");
    print("classes: {unicode.combiningClass(ch(0x301))} {unicode.combiningClass(ch(0x327))} {unicode.combiningClass(ch(0x5B0))} {unicode.combiningClass('a')} {unicode.combiningClass(ch(0x1E94A))}");
    print("marks: {unicode.isCombiningMark(ch(0x301))} {unicode.isCombiningMark(ch(0x903))} {unicode.isCombiningMark(ch(0x20DD))} {unicode.isCombiningMark('a')} {unicode.isCombiningMark(ch(0xE9))} {unicode.isCombiningMark(ch(0xE01EF))}");
    // what Sulfur's sort keys do: decompose, then drop the marks
    let name = "Cr\u{e8}me Br\u{fb}l\u{e9}e \u{c5}ngstr\u{f6}m";
    var base = StrBuf.new();
    for c in unicode.nfd(name).chars() {
        if !unicode.isCombiningMark(c) { ref base.writeChar(c); }
    }
    print("without marks: {base.str()}");
    print("nfd: {codes(unicode.nfd("\u{e9}\u{1e0b}\u{323}"))}");
    print("nfc: {codes(unicode.nfc("e\u{301}d\u{307}\u{323}"))}");
    print("nfkc: {unicode.nfkc("\u{fb01}\u{2075}\u{ff21}\u{2460}")} {codes(unicode.nfkc("\u{1e9b}\u{323}"))}");
    print("hangul: {codes(unicode.nfd("\u{ac01}"))} -> {codes(unicode.nfc("\u{1100}\u{1161}\u{11a8}"))}, {codes(unicode.nfc("\u{ac00}\u{11a8}"))}");
    print("decompose: {codes(unicode.decompose(ch(0x1E09)))} {codes(unicode.decompose(ch(0xFB01), true))} {codes(unicode.decompose(ch(0xFB01)))}");
    print("quick checks: {unicode.quickCheck("abc", unicode.Form.Nfc)} {unicode.quickCheck("\u{e9}", unicode.Form.Nfd)} {unicode.quickCheck("e\u{301}", unicode.Form.Nfc)} {unicode.quickCheck("\u{fb01}", unicode.Form.Nfkc)} {unicode.quickCheck("a\u{323}\u{301}", unicode.Form.Nfd)} {unicode.quickCheck("a\u{301}\u{323}", unicode.Form.Nfd)}");
    print("isNormalized: {unicode.isNormalized("e\u{301}", unicode.Form.Nfc)} {unicode.isNormalized("\u{e9}", unicode.Form.Nfc)} {unicode.isNormalized("\u{300}", unicode.Form.Nfc)}");
    // text already normalized comes back as it was; bytes that are not
    // UTF-8 are kept
    let ascii = "plain ASCII text";
    assert(unicode.nfkd(ascii) == ascii, "ascii");
    var bad = StrBuf.new();
    ref bad.write("a\u{301}");
    ref bad.writeByte(0xFF);
    ref bad.write("e\u{301}");
    ref bad.writeByte(0xC3);
    let raw = ref bad.take();
    let fixed = unicode.nfc(raw);
    var bytes = List<str>();
    for x in fixed.bytes() { ref bytes.push("{x:02x}"); }
    print("not UTF-8: {bytes.join(" ")}; nfd back {unicode.nfd(fixed) == unicode.nfd(raw)}");
}
