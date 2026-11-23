// std.net.url: the Url type's getters, setters and query parameters,
// joining relative references, percent-encoding with each encode set,
// form encoding, hosts, IDNA and Punycode (RFC 3492 section 7.1 samples).
import std.net.url;

fn show(view str input) {
    match url.parse(input) {
        Ok(u) => print("{input} -> {u}"),
        Err(e) => print("{input} -> error: {e.message()}"),
    }
}

fn cps(view str s) : List<u32> {
    var out = List<u32>();
    for c in s.chars() { ref out.push(u32(c)); }
    out
}

fn main() {
    // normalization
    show("HTTP://Example.COM:80/a/./b/../c?x=1#top");
    show("https://EXAMPLE.com:443");
    show("http://example.com:8080/%7Efoo/a%2fb/../c");
    show("http://user:p@ss@host/");
    show("http://[2001:DB8:0:0:0:0:0:1]:81/");
    show("http://[::ffff:192.168.0.1]/");
    show("http://0x7f.1/");
    show("http://3232235521/");
    show("https://b\u{fc}cher.example/");
    show("https://xn--bcher-kva.example/");
    show("https://cafe\u{301}.example/");
    show("https://caf\u{e9}.example/");
    show("http://ex ample.com/");
    show("http://example.com:99999/");
    show("http://example.com:8o/");
    show("http:///");
    show("/relative");
    show("file:///C:/Users/../Windows/./x.txt");
    show("mailto:Someone@Example.com");
    show("data:text/plain,hello world");

    let u = url.parse("https://ryan:secret@api.example.com:8443/v1/users/../items?page=2&sort=name#list").expect("u");
    print("href {u.href()}");
    print("protocol {u.protocol()} scheme {u.scheme()} user {u.username()} pass {u.password()}");
    print("host {u.host()} hostname {u.hostname()} port {u.port() ?? -1} default {u.portOrDefault() ?? -1} kind {u.hostKind()}");
    print("pathname {u.pathname()} segments {u.segments()} search {u.search()} hash {u.hash()}");
    print("query {u.query() ?? "-"} fragment {u.fragment() ?? "-"} origin {u.origin()}");
    print("no fragment {u.hrefNoFragment()}");
    print("plain port {url.parse("http://a/").expect("a").portOrDefault() ?? -1} {url.parse("foo://a/").expect("a").portOrDefault() ?? -1}");

    // joining (RFC 3986 section 5.4.1 examples)
    let base = url.parse("http://a/b/c/d;p?q").expect("base");
    for r in ["g:h", "g", "./g", "g/", "/g", "//g", "?y", "g?y", "#s", "g#s", "g?y#s", ";x", "g;x", "", ".", "./", "..", "../", "../g", "../..", "../../", "../../g", "../../../g", "/./g", "/../g", "g.", ".g", "g..", "..g", "./../g", "./g/.", "g/./h", "g/../h", "g;x=1/./y", "g;x=1/../y"] {
        match base.join(r) {
            Ok(j) => print("join \"{r}\" -> {j}"),
            Err(e) => print("join \"{r}\" -> {e.message()}"),
        }
    }
    print("resolve {url.resolve("https://h/a/b", "../c").expect("r")}");
    print("canParse {url.canParse("https://h")} {url.canParse("nope")} {url.canParse("x", "https://h/")}");
    print("normalize {url.normalize("HTTPS://H:443/./a/%2E%2E/b").expect("n")}");
    print("equals {u.equals(url.parse("https://ryan:secret@API.example.com:8443/v1/items?page=2&sort=name").expect("e"), true)}");

    // setters
    var s = url.parse("http://example.com/path?a=1#f").expect("s");
    ref s.setProtocol("https");
    ref s.setHost("Other.Example:8080");
    ref s.setPathname("/new path/x");
    ref s.setUsername("me@home");
    ref s.setPassword("p:w");
    print("set {s}");
    ref s.setPort("443");
    ref s.setSearch("?q=a b");
    ref s.setHash("frag ment");
    print("set {s}");
    ref s.setPort("");
    ref s.setSearch("");
    ref s.setHash("");
    ref s.setProtocol("mailto");
    print("set {s} (a special scheme stays special)");
    ref s.setQuery("raw=%41");
    ref s.setFragment(null);
    print("set {s}");
    match ref s.setHref("not a url") {
        Ok(x) => print("setHref ok"),
        Err(e) => print("setHref error: {e.message()}"),
    }

    // query parameters
    var q = url.parse("https://h/search?q=caf%C3%A9+au+lait&tag=a&tag=b&empty=&flag").expect("q");
    print("params {q.params()}");
    print("q {q.param("q") ?? "-"} tag {q.param("tag") ?? "-"} all {q.paramAll("tag")} empty [{q.param("empty") ?? "-"}] flag [{q.param("flag") ?? "-"}] missing {q.param("missing") ?? "-"} has {q.hasParam("flag")}");
    ref q.setParam("tag", "c&d=e");
    print("setParam {q}");
    ref q.appendParam("z", "1 2");
    ref q.appendParam("a", "\u{1f600}");
    print("appendParam {q}");
    ref q.deleteParam("q");
    ref q.sortParams();
    print("sorted {q}");
    ref q.deleteParam("a");
    ref q.deleteParam("tag");
    ref q.deleteParam("z");
    ref q.deleteParam("empty");
    ref q.deleteParam("flag");
    print("emptied {q}");
    var List<url.Param> ps = [url.Param { name: "name", value: "Ryan O'Neil" }, url.Param { name: "x y", value: "1+1=2" }];
    let form = url.formEncode(ps);
    print("formEncode {form}");
    print("formDecode {url.formDecode(form)}");
    print("formDecode {url.formDecode("&a=1&&b=%zz&=c&d")}");

    // percent-encoding with each set
    let all = " \"#$%&'()*+,/:;<=>?@[\\]^`\{|}~\u{e9}";
    for set in [url.EncodeSet.C0Control, url.EncodeSet.Fragment, url.EncodeSet.Query, url.EncodeSet.SpecialQuery, url.EncodeSet.Path, url.EncodeSet.Userinfo, url.EncodeSet.Component, url.EncodeSet.Form] {
        print("{set}: {url.percentEncode(all, set)}");
    }
    print("decode {url.percentDecode("a%20b%2Fc%zz%4")} {url.percentDecode("a+b%2B", true)} bytes {url.percentDecodeBytes("%FF%00x")}");

    // hosts
    for h in ["EXAMPLE.com", "192.168.0.1", "0300.0250.0.1", "1.2.3", "[::]", "[1:0:0:2:0:0:0:3]", "[::1:2:0:0:0]", "[fe80::1%25eth0]", "a..b", "1.2.3.4.5", "256.0.0.1", "\u{ff21}\u{ff22}.com", "ex\u{e4}mple.org", "\u{d55c}\u{ad6d}.kr", "xn--a.\u{df}", "CAFE\u{301}.example", "=\u{338}", "xn--e-xbb.\u{fc}", "xn--9ca.\u{fc}"] {
        match url.parseHost(h) {
            Ok(t) => print("host {h} -> {t}"),
            Err(e) => print("host {h} -> {e.message()}"),
        }
    }
    print("toUnicode {url.domainToUnicode("xn--bcher-kva.xn--3e0b707e.example")}");
    // UTS #46 puts the mapped domain in NFC: decomposed and precomposed agree
    let decomposed = url.domainToAscii("cafe\u{301}.example") ?? "-";
    let precomposed = url.domainToAscii("caf\u{e9}.example") ?? "-";
    print("nfc {decomposed} {precomposed} {decomposed == precomposed}");

    // Punycode, RFC 3492 section 7.1
    let samples = [
        ("\u{644}\u{64a}\u{647}\u{645}\u{627}\u{628}\u{62a}\u{643}\u{644}\u{645}\u{648}\u{634}\u{639}\u{631}\u{628}\u{64a}\u{61f}", "egbpdaj6bu4bxfgehfvwxn"),
        ("\u{4ed6}\u{4eec}\u{4e3a}\u{4ec0}\u{4e48}\u{4e0d}\u{8bf4}\u{4e2d}\u{6587}", "ihqwcrb4cv8a8dqg056pqjye"),
        ("Pro\u{10d}prost\u{11b}nemluv\u{ed}\u{10d}esky", "Proprostnemluvesky-uyb24dma41a"),
        ("\u{3058}\u{3083}\u{306a}\u{304f}\u{3066}\u{3082}\u{3044}\u{3044}\u{3088}\u{3046}\u{306b}", "n8jag7a6b3e0an7rg5d"),
    ];
    for sample in samples {
        let (plain, coded) = sample;
        let enc = url.punycodeEncode(cps(plain)) ?? "?";
        let dec = url.punycodeDecode(coded) ?? List<u32>();
        var b = StrBuf.new();
        for c in dec.asSlice() { ref b.writeChar(char(c)); }
        print("punycode {enc == coded} {enc} back {b.str() == plain}");
    }
    print("bad punycode {url.punycodeDecode("a-!") == null} {url.punycodeDecode("99999999999") == null}");
}
