// std.text.regex: the API around a match: captures by number and name,
// replace with $n and ${name}, split, escape, the iterators, and text
// that is not valid UTF-8.

import std.text.regex;

fn spans(view regex.Regex re, str hay) : str {
    var b = StrBuf.new();
    for m in re.findAll(hay) { ref b.write("[{m.start},{m.end}]"); }
    ref b.take()
}

fn main() {
    let re = regex.compile(r"(?<user>[\w.]+)@(?<host>\w+)\.(com|org)").unwrap();
    let text = "mail ryan@example.com or a.lex@site.org";
    print("pattern {re.pattern()}, {re.groupCount()} groups: {re.groupNames()}");
    print("host is group {re.groupIndex("host") ?? -1}, nope is {re.groupIndex("nope") ?? -1}");
    print("isMatch {re.isMatch(text)} {re.isMatch("nobody here")}");

    let m = re.find(text);
    if m != null { print("find {m.start}..{m.end} len {m.len()} '{m.text()}' as {m}"); }
    let m2 = re.findAt(text, 10);
    if m2 != null { print("findAt 10: {m2.start}..{m2.end} {m2.text()}"); }
    print("findAt past the end: {re.findAt(text, 100) == null}");

    let c = re.captures(text);
    if c != null {
        print("{c.len()} groups: '{c.text(0)}' user '{c.text(1)}' host '{c.name("host")?.text() ?? "?"}' tld '{c.text(3)}'");
        print("user at {c.start(1)}..{c.end(1)}, group 9: {c.get(9) == null} '{c.text(9)}', name x: {c.name("x") == null}");
        var b = StrBuf.new();
        c.expand(r"$user at $host ($3) $$5 ${9}[$0]", ref b);
        print("expand: {b.str()}");
    }
    for cs in re.capturesAll(text) { print("each: {cs.text(1)} / {cs.text(2)}"); }

    // optional groups that take no part
    let opt = regex.compile(r"(a)|(b)").unwrap();
    let oc = opt.captures("xb");
    if oc != null { print("(a)|(b) on xb: 1 {oc.get(1) == null} {oc.start(1)}, 2 '{oc.text(2)}'"); }

    // replace
    let date = regex.compile(r"(?P<y>\d{4})-(?P<m>\d\d)-(?P<d>\d\d)").unwrap();
    let days = "from 2026-11-20 to 2026-12-24";
    print(date.replace(days, r"${d}/${m}/${y}"));
    print(date.replaceAll(days, r"$3.$2.$1"));
    print(date.replaceN(days, "<date>", 1));
    print(date.replaceAll(days, r"$$y"));
    print(date.replaceAll("no dates", "x"));
    print(date.replaceAllWith(days, x => x.text(1).concat("y")));
    let ws = regex.compile(r"\s+").unwrap();
    print("[{ws.replaceAll("  a  b\t\nc ", " ")}]");
    let empty = regex.compile(r"x*").unwrap();
    print(empty.replaceAll("abc", "-"));
    print(regex.compile(r"é").unwrap().replaceAll("éte été", "e"));

    // split
    let comma = regex.compile(r"\s*,\s*").unwrap();
    print("{comma.split("a , b,c ,,d")}");
    print("{comma.split("")} {comma.split(",")} {comma.split("abc")}");
    print("{comma.splitN("a,b,c,d", 2)} {comma.splitN("a,b", 0)} {comma.splitN("a,b", 5)}");
    print("{regex.compile("").unwrap().split("abc")}");

    // findAll and empty matches
    print("a* on baaac: {spans(regex.compile(r"a*").unwrap(), "baaac")}");
    print("\\b on 'ab cd': {spans(regex.compile(r"\b").unwrap(), "ab cd")}");
    print("empty on 'é日': {spans(regex.compile("").unwrap(), "é日")}");
    var n = 0;
    for w in regex.compile(r"\w+").unwrap().findAll("the quick brown fox") { n += w.len(); }
    print("letters: {n}");

    // escape
    let lit = regex.escape("1+1=2? (yes) [x] {{y} a|b ^$ \\ .*");
    print(lit);
    print("escaped matches itself: {regex.compile(lit).unwrap().isMatch("so 1+1=2? (yes) [x] {{y} a|b ^$ \\ .*!")}");

    // text that is not valid UTF-8: bad bytes match no class, not even .
    var bad = StrBuf.new();
    ref bad.write("a");
    ref bad.writeByte(255);
    ref bad.write("b");
    ref bad.writeByte(0xC3);
    let badText = ref bad.take();
    print("dots: {spans(regex.compile(r".").unwrap(), badText)}, negated: {spans(regex.compile(r"[^x]").unwrap(), badText)}");
    print("literal b: {spans(regex.compile(r"b").unwrap(), badText)}, empty: {spans(regex.compile("").unwrap(), badText)}");

    // escapes for code points
    print("{spans(regex.compile(r"é\x{65e5}\x41").unwrap(), "xé日A")}");

    // copies share the compiled program; fresh() makes an independent one
    let copy = re;
    let other = re.fresh();
    print("copy {copy.isMatch(text)}, fresh {other.find(text)?.text() ?? "none"}");

    // a long text: the leftmost match, then all of them
    let long = "x".repeat(100000).concat("needle 42 haystack needle 7");
    let num = regex.compile(r"needle (\d+)").unwrap();
    let lc = num.captures(long);
    if lc != null { print("long: {lc.start(0)}..{lc.end(0)} = {lc.text(1)}"); }
    var total = 0;
    for x in num.capturesAll(long) { total += x.text(1).parseInt().or(0); }
    print("sum {total}");
}
