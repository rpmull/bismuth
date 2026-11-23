// url: URLs as the WHATWG URL Standard (https://url.spec.whatwg.org)
// defines them, which is what browsers, fetch and Node do: parsing against
// a base, serializing, the getters and setters of the URL API, hosts
// (domains through IDNA, IPv4, IPv6, opaque hosts), percent-encoding with
// the standard's encode sets, and application/x-www-form-urlencoded
// query parameters.
//
//   let u = url.parse("HTTP://Example.COM:80/a/./b/../c?x=1#top")?;
//   print(u.href());                       // http://example.com/a/c?x=1#top
//   let next = u.join("../d?y=2")?;        // http://example.com/d?y=2
//   print(u.param("x") ?? "-");            // 1
//   ref u.setParam("x", "a b&c");          // ?x=a+b%26c
//
// Parsing is the standard's state machine over the input's bytes: every
// byte that is not ASCII is percent-encoded where it lands (as the UTF-8
// of its code point would be), so no code point list is built. Parsing
// normalizes as the standard does: the scheme and domains are lowercased,
// a port that is the scheme's default is dropped, "." and ".." path
// segments are resolved, "\" is "/" in special URLs, and characters each
// component can't hold are percent-encoded (existing %XX escapes are kept
// as they are, as browsers keep them).

import std.text.unicode;

// UrlError is why a string is not a URL.
enum UrlError {
    MissingScheme,          // no scheme, and no base to resolve against
    MissingHost,            // a special URL ("http:", ...) with no host, or "user@" and no host
    BadPort(str port),      // not digits, or past 65535
    BadHost(str host, str why),
}

impl UrlError {
    fn message(view self) : str {
        match self {
            MissingScheme => "relative URL without a base",
            MissingHost => "missing host",
            BadPort(p) => "invalid port \"{p}\"",
            BadHost(h, w) => "invalid host \"{h}\": {w}",
        }
    }
}

// HostKind says what a URL's host is. None is no host at all (mailto:x),
// Empty the empty host of file:///path.
enum HostKind { None, Empty, Domain, Ipv4, Ipv6, Opaque }

// EncodeSet names the standard's percent-encode sets, each a superset of
// the one before it (SpecialQuery adds ' to Query). Form is the
// application/x-www-form-urlencoded set; percentEncode with it also turns
// spaces into "+".
enum EncodeSet { C0Control, Fragment, Query, SpecialQuery, Path, Userinfo, Component, Form }

// Param is one name=value pair of a query.
struct Param {
    str name;
    str value;
}

// The encode sets as bitmasks over ASCII (bit c of LO for c < 64, bit
// c - 64 of HI); bytes past 0x7E are in every set.
const u64 C0_LO = 0x00000000FFFFFFFF;
const u64 C0_HI = 0x8000000000000000;
const u64 FRAGMENT_LO = 0x50000005FFFFFFFF;
const u64 FRAGMENT_HI = 0x8000000100000000;
const u64 QUERY_LO = 0x5000000DFFFFFFFF;
const u64 QUERY_HI = 0x8000000000000000;
const u64 SPECIAL_QUERY_LO = 0x5000008DFFFFFFFF;
const u64 SPECIAL_QUERY_HI = 0x8000000000000000;
const u64 PATH_LO = 0xD000000DFFFFFFFF;
const u64 PATH_HI = 0xA800000140000000;
const u64 USERINFO_LO = 0xFC00800DFFFFFFFF;
const u64 USERINFO_HI = 0xB800000178000001;
const u64 COMPONENT_LO = 0xFC00987DFFFFFFFF;
const u64 COMPONENT_HI = 0xB800000178000001;
const u64 FORM_LO = 0xFC009BFFFFFFFFFF;
const u64 FORM_HI = 0xF800000178000001;
// forbidden host code points, and those plus C0 controls, % and DEL for domains
const u64 FORBIDDEN_HOST_LO = 0xD400800900002601;
const u64 FORBIDDEN_HOST_HI = 0x1000000078000001;
const u64 FORBIDDEN_DOMAIN_LO = 0xD4008029FFFFFFFF;
const u64 FORBIDDEN_DOMAIN_HI = 0x9000000078000001;

fn inSet(u8 c, u64 lo, u64 hi) : bool {
    if c >= 128 { return true; }
    if c < 64 { return (lo >> u64(c)) & 1 != 0; }
    (hi >> u64(c - 64)) & 1 != 0
}

fn isAlpha(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
fn isDigit(u8 c) : bool { c >= 48 && c <= 57 }
fn isHex(u8 c) : bool { isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
fn lower(u8 c) : u8 { (c >= 65 && c <= 90) ? c + 32 : c }

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

const HEX_UPPER = "0123456789ABCDEF";

// encodeByte appends c, percent-encoded when it is in the set.
fn encodeByte(ref StrBuf b, u8 c, u64 lo, u64 hi) unsafe {
    if !inSet(c, lo, hi) {
        ref b.writeByte(c);
        return;
    }
    let h = core.strData(HEX_UPPER);
    ref b.writeByte(37);
    ref b.writeByte(h[int(c >> 4)]);
    ref b.writeByte(h[int(c & 15)]);
}

// encodeInto appends n bytes at p, percent-encoding those in the set;
// runs that need nothing are copied in one go.
fn encodeInto(ref StrBuf b, *u8 p, int n, u64 lo, u64 hi) unsafe {
    var start = 0;
    var i = 0;
    while i < n {
        if inSet(p[i], lo, hi) {
            if i > start { ref b.writeBytes(mem.offset(p, start), i - start); }
            encodeByte(ref b, p[i], lo, hi);
            start = i + 1;
        }
        i += 1;
    }
    if n > start { ref b.writeBytes(mem.offset(p, start), n - start); }
}

fn setMasks(EncodeSet set) : (u64, u64) {
    match set {
        C0Control => (C0_LO, C0_HI),
        Fragment => (FRAGMENT_LO, FRAGMENT_HI),
        Query => (QUERY_LO, QUERY_HI),
        SpecialQuery => (SPECIAL_QUERY_LO, SPECIAL_QUERY_HI),
        Path => (PATH_LO, PATH_HI),
        Userinfo => (USERINFO_LO, USERINFO_HI),
        Component => (COMPONENT_LO, COMPONENT_HI),
        Form => (FORM_LO, FORM_HI),
    }
}

// percentEncode encodes the bytes of s that are in set as %XX (uppercase
// hex). With EncodeSet.Form, spaces become "+". Component is what
// JavaScript's encodeURIComponent encodes, except that it leaves ! ' ( ) ~ alone too.
fn percentEncode(view str s, EncodeSet set = EncodeSet.Component) : str unsafe {
    let (lo, hi) = setMasks(set);
    let p = core.strData(s);
    let n = core.strLen(s);
    var b = StrBuf.withCapacity(n + 8);
    if set == EncodeSet.Form {
        var i = 0;
        while i < n {
            if p[i] == 32 { ref b.writeByte(43); } else { encodeByte(ref b, p[i], lo, hi); }
            i += 1;
        }
    } else {
        encodeInto(ref b, p, n, lo, hi);
    }
    ref b.take()
}

// percentDecodeBytes turns each %XX into its byte; a % not followed by two
// hex digits stays as it is.
fn percentDecodeBytes(view str s) : List<u8> unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    var out = List<u8>.withCapacity(n);
    var i = 0;
    while i < n {
        let c = p[i];
        if c == 37 && i + 2 < n && isHex(p[i + 1]) && isHex(p[i + 2]) {
            ref out.push(u8.wrap(hexVal(p[i + 1]) * 16 + hexVal(p[i + 2])));
            i += 3;
        } else {
            ref out.push(c);
            i += 1;
        }
    }
    out
}

// percentDecode decodes into a str; with plusSpace, "+" is a space (as in
// form data). The bytes are kept as they are, valid UTF-8 or not.
fn percentDecode(view str s, bool plusSpace = false) : str unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    var b = StrBuf.withCapacity(n);
    var start = 0;
    var i = 0;
    while i < n {
        let c = p[i];
        if c == 37 && i + 2 < n && isHex(p[i + 1]) && isHex(p[i + 2]) {
            if i > start { ref b.writeBytes(mem.offset(p, start), i - start); }
            ref b.writeByte(u8.wrap(hexVal(p[i + 1]) * 16 + hexVal(p[i + 2])));
            i += 3;
            start = i;
        } else if c == 43 && plusSpace {
            if i > start { ref b.writeBytes(mem.offset(p, start), i - start); }
            ref b.writeByte(32);
            i += 1;
            start = i;
        } else {
            i += 1;
        }
    }
    if n > start { ref b.writeBytes(mem.offset(p, start), n - start); }
    ref b.take()
}

// ---------------------------------------------------------------- forms

// formDecode splits application/x-www-form-urlencoded text ("a=1&b=x+y")
// into decoded pairs. Empty pieces are skipped; a piece without "=" has
// an empty value.
fn formDecode(view str s) : List<Param> unsafe {
    var out = List<Param>();
    let p = core.strData(s);
    let n = core.strLen(s);
    var start = 0;
    while start <= n {
        var end = start;
        while end < n && p[end] != 38 { end += 1; }
        if end > start {
            var eq = start;
            while eq < end && p[eq] != 61 { eq += 1; }
            let name = percentDecode(strFromBytes(mem.offset(p, start), eq - start), true);
            var value = "";
            if eq < end { value = percentDecode(strFromBytes(mem.offset(p, eq + 1), end - eq - 1), true); }
            ref out.push(Param { name: name, value: value });
        }
        start = end + 1;
    }
    out
}

// formEncode writes pairs as application/x-www-form-urlencoded text.
fn formEncode(view List<Param> pairs) : str {
    var b = StrBuf.new();
    formEncodeInto(ref b, pairs);
    ref b.take()
}

fn formEncodeInto(ref StrBuf b, view List<Param> pairs) unsafe {
    var first = true;
    for pr in pairs.asSlice() {
        if !first { ref b.writeByte(38); }
        first = false;
        formEncodePart(ref b, pr.name);
        ref b.writeByte(61);
        formEncodePart(ref b, pr.value);
    }
}

fn formEncodePart(ref StrBuf b, view str s) unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    var i = 0;
    while i < n {
        if p[i] == 32 { ref b.writeByte(43); } else { encodeByte(ref b, p[i], FORM_LO, FORM_HI); }
        i += 1;
    }
}

// ---------------------------------------------------------------- schemes

// defaultPort is the port a special scheme implies (-1 for none).
fn defaultPort(view str scheme) : int {
    if scheme == "http" || scheme == "ws" { return 80; }
    if scheme == "https" || scheme == "wss" { return 443; }
    if scheme == "ftp" { return 21; }
    -1
}

// isSpecial: http, https, ws, wss, ftp and file, whose URLs always have
// a host (but file) and a hierarchical path, and where "\" is "/".
fn isSpecial(view str scheme) : bool {
    scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss" || scheme == "ftp" || scheme == "file"
}

// ---------------------------------------------------------------- the URL

// Url is a parsed URL. Its parts are read with the URL API's getters
// (href, protocol, host, pathname, search, hash, ...) and changed with
// its setters, which reparse the part as the standard says, so a Url is
// always what parsing its href() would give.
struct Url {
    priv str sch = "";
    priv str user = "";
    priv str pass = "";
    priv HostKind hk = HostKind.None;
    priv str hostText = "";       // the serialized host: "[::1]" for IPv6
    priv int portNum = -1;        // -1: none (or the scheme's default)
    priv bool opaque = false;     // an opaque path, as in mailto: and data:
    priv str opath = "";
    priv List<str> segs = List<str>();
    priv str? q = null;
    priv str? frag = null;
}

// parse parses an absolute URL (or, with a base, a relative one against it).
fn parse(view str input) : Url ! UrlError {
    let none = Url {};
    var u = Url {};
    var ps = Parser.new(input, true);
    let r = ref ps.run(ref u, none, false, 0);
    if r != 0 { return ps.error(r); }
    u
}

// parseWith parses input against base, as new URL(input, base) does.
fn parseWith(view str input, view Url base) : Url ! UrlError {
    var u = Url {};
    var ps = Parser.new(input, true);
    let r = ref ps.run(ref u, base, true, 0);
    if r != 0 { return ps.error(r); }
    u
}

// resolve parses input against the URL in base, both as text.
fn resolve(view str base, view str input) : Url ! UrlError {
    let b = parse(base)?;
    parseWith(input, b)
}

// canParse reports whether input is a valid URL (against base when one is given).
fn canParse(view str input, view str base = "") : bool {
    if base.isEmpty() { return parse(input).isOk(); }
    resolve(base, input).isOk()
}

// normalize is the href of the parsed URL: the standard's normal form.
fn normalize(view str input) : str ! UrlError {
    let u = parse(input)?;
    u.href()
}

impl Url {
    // href is the whole URL, serialized.
    fn href(view self) : str {
        var b = StrBuf.withCapacity(64);
        self.serializeInto(ref b, false);
        ref b.take()
    }

    // hrefNoFragment is the URL without its fragment, as HTTP sends it.
    fn hrefNoFragment(view self) : str {
        var b = StrBuf.withCapacity(64);
        self.serializeInto(ref b, true);
        ref b.take()
    }

    priv fn serializeInto(view self, ref StrBuf b, bool noFragment) {
        ref b.write(self.sch);
        ref b.writeByte(58);
        if self.hk != HostKind.None {
            ref b.write("//");
            if !self.user.isEmpty() || !self.pass.isEmpty() {
                ref b.write(self.user);
                if !self.pass.isEmpty() {
                    ref b.writeByte(58);
                    ref b.write(self.pass);
                }
                ref b.writeByte(64);
            }
            ref b.write(self.hostText);
            if self.portNum >= 0 { ref b.write(":{self.portNum}"); }
        } else if !self.opaque && self.segs.len > 1 && self.segs[0].isEmpty() {
            // "web+demo:/.//not-a-host/" keeps its path from reading as a host
            ref b.write("/.");
        }
        self.pathInto(ref b);
        let q = self.q;
        if q != null {
            ref b.writeByte(63);
            ref b.write(q);
        }
        let fr = self.frag;
        if !noFragment && fr != null {
            ref b.writeByte(35);
            ref b.write(fr);
        }
    }

    priv fn pathInto(view self, ref StrBuf b) {
        if self.opaque {
            ref b.write(self.opath);
            return;
        }
        for s in self.segs.asSlice() {
            ref b.writeByte(47);
            ref b.write(s);
        }
    }

    // format makes "{u}" print the href.
    fn format(view self, ref StrBuf b, str spec) { self.serializeInto(ref b, false); }

    // scheme is the scheme in lowercase, without ":" ("https").
    fn scheme(view self) : str { self.sch }

    // protocol is the scheme with its ":" ("https:").
    fn protocol(view self) : str { "{self.sch}:" }

    fn username(view self) : str { self.user }
    fn password(view self) : str { self.pass }

    // hostname is the host alone: "example.com", "192.168.0.1", "[::1]".
    fn hostname(view self) : str { self.hostText }

    // host is the hostname with ":port" when the URL has a port.
    fn host(view self) : str {
        if self.hk == HostKind.None { return ""; }
        if self.portNum >= 0 { return "{self.hostText}:{self.portNum}"; }
        self.hostText
    }

    fn hostKind(view self) : HostKind { self.hk }
    fn hasHost(view self) : bool { self.hk != HostKind.None }

    // port is the port written in the URL; a scheme's default port is
    // never kept, so "http://a:80/" has none.
    fn port(view self) : int? {
        if self.portNum < 0 { return null; }
        self.portNum
    }

    // portOrDefault is the port, or the scheme's default (80 for http).
    fn portOrDefault(view self) : int? {
        if self.portNum >= 0 { return self.portNum; }
        let d = defaultPort(self.sch);
        if d < 0 { return null; }
        d
    }

    // pathname is the path ("/a/b", or an opaque path such as "x@y.z" in mailto:x@y.z).
    fn pathname(view self) : str {
        var b = StrBuf.new();
        self.pathInto(ref b);
        ref b.take()
    }

    // segments are the path's segments, still percent-encoded (empty for
    // an opaque path).
    fn segments(view self) : List<str> { self.segs }

    fn hasOpaquePath(view self) : bool { self.opaque }

    // query is the text after "?" (null when there is no "?").
    fn query(view self) : str? { self.q }

    // search is "?" and the query, or "" when the query is empty or missing.
    fn search(view self) : str {
        let q = self.q ?? "";
        if q.isEmpty() { return ""; }
        "?{q}"
    }

    // fragment is the text after "#" (null when there is no "#").
    fn fragment(view self) : str? { self.frag }

    // hash is "#" and the fragment, or "" when it is empty or missing.
    fn hash(view self) : str {
        let fr = self.frag ?? "";
        if fr.isEmpty() { return ""; }
        "#{fr}"
    }

    // origin is "scheme://host[:port]" for http, https, ws, wss and ftp,
    // the origin of the inner URL for blob:, and "null" otherwise.
    fn origin(view self) : str {
        if self.sch == "blob" {
            match parse(self.pathname()) {
                Ok(inner) => {
                    if inner.sch == "http" || inner.sch == "https" { return inner.origin(); }
                },
                Err(e) => {},
            }
            return "null";
        }
        if self.sch == "http" || self.sch == "https" || self.sch == "ws" || self.sch == "wss" || self.sch == "ftp" {
            if self.portNum >= 0 { return "{self.sch}://{self.hostText}:{self.portNum}"; }
            return "{self.sch}://{self.hostText}";
        }
        "null"
    }

    fn isSpecial(view self) : bool { isSpecial(self.sch) }

    // join resolves a relative reference against this URL ("../x", "?q",
    // "//host/p", or an absolute URL, which replaces it).
    fn join(view self, view str input) : Url ! UrlError { parseWith(input, self) }

    // equals compares the serializations, optionally without fragments.
    fn equals(view self, view Url o, bool excludeFragments = false) : bool {
        if excludeFragments { return self.hrefNoFragment() == o.hrefNoFragment(); }
        self.href() == o.href()
    }

    // ------------------------------------------------------------ setters
    //
    // The URL API's setters: each runs the parser on the new value from
    // the state for its part, and ignores values that don't fit (as
    // browsers do), except setHref, which reports a parse failure.

    fn setHref(ref self, view str value) : void ! UrlError {
        let u = parse(value)?;
        self = u;
    }

    // setProtocol changes the scheme; a special scheme can't become a
    // non-special one, nor the other way round.
    fn setProtocol(ref self, view str value) {
        ref self.runOverride("{value}:", S_SCHEME_START);
    }

    fn setUsername(ref self, view str value) {
        if self.cannotHaveCredentials() { return; }
        self.user = percentEncode(value, EncodeSet.Userinfo);
    }

    fn setPassword(ref self, view str value) {
        if self.cannotHaveCredentials() { return; }
        self.pass = percentEncode(value, EncodeSet.Userinfo);
    }

    // setHost sets the host and, when the value has one, the port ("a.com:8080").
    fn setHost(ref self, view str value) {
        if self.opaque { return; }
        ref self.runOverride(value, S_HOST);
    }

    fn setHostname(ref self, view str value) {
        if self.opaque { return; }
        ref self.runOverride(value, S_HOSTNAME);
    }

    // setPort takes digits (what follows them is ignored); "" removes the port.
    fn setPort(ref self, view str value) {
        if self.cannotHaveCredentials() { return; }
        if value.isEmpty() {
            self.portNum = -1;
            return;
        }
        ref self.runOverride(value, S_PORT);
    }

    fn setPathname(ref self, view str value) {
        if self.opaque { return; }
        ref self.segs.clear();
        ref self.runOverride(value, S_PATH_START);
    }

    // setSearch sets the query ("?" in front is optional); "" removes it.
    fn setSearch(ref self, view str value) {
        if value.isEmpty() {
            self.q = null;
            ref self.stripOpaqueSpaces();
            return;
        }
        let v = value.startsWith("?") ? value.sub(1, value.len()) : value;
        self.q = "";
        ref self.runOverride(v, S_QUERY);
    }

    // setHash sets the fragment ("#" in front is optional); "" removes it.
    fn setHash(ref self, view str value) {
        if value.isEmpty() {
            self.frag = null;
            ref self.stripOpaqueSpaces();
            return;
        }
        let v = value.startsWith("#") ? value.sub(1, value.len()) : value;
        self.frag = "";
        ref self.runOverride(v, S_FRAGMENT);
    }

    // setQuery sets the query from text that is already encoded, or removes it with null.
    fn setQuery(ref self, str? value) {
        if value == null {
            self.q = null;
            ref self.stripOpaqueSpaces();
            return;
        }
        self.q = "";
        ref self.runOverride(value, S_QUERY);
    }

    // setFragment is setQuery for the fragment.
    fn setFragment(ref self, str? value) {
        if value == null {
            self.frag = null;
            ref self.stripOpaqueSpaces();
            return;
        }
        self.frag = "";
        ref self.runOverride(value, S_FRAGMENT);
    }

    priv fn cannotHaveCredentials(view self) : bool {
        self.hk == HostKind.None || self.hk == HostKind.Empty || self.sch == "file"
    }

    priv fn stripOpaqueSpaces(ref self) unsafe {
        if !self.opaque || self.frag != null || self.q != null { return; }
        let p = core.strData(self.opath);
        var n = core.strLen(self.opath);
        while n > 0 && p[n - 1] == 32 { n -= 1; }
        if n != core.strLen(self.opath) { self.opath = strFromBytes(p, n); }
    }

    priv fn runOverride(ref self, view str value, int state) {
        let none = Url {};
        var ps = Parser.new(value, false);
        var u = self;
        // as in the standard, what the parser set before it gave up stays
        ref ps.run(ref u, none, false, state);
        self = u;
    }

    // ------------------------------------------------------------ query parameters
    //
    // The query read and written as application/x-www-form-urlencoded
    // pairs, as URLSearchParams does. Writing re-encodes the whole query.

    // params lists the query's pairs, decoded.
    fn params(view self) : List<Param> {
        let q = self.q;
        if q == null { return List<Param>(); }
        formDecode(q)
    }

    // param is the value of the first pair named name.
    fn param(view self, view str name) : str? {
        let ps = self.params();
        for pr in ps.asSlice() { if pr.name == name { return pr.value; } }
        null
    }

    // paramAll lists the values of every pair named name.
    fn paramAll(view self, view str name) : List<str> {
        var out = List<str>();
        let ps = self.params();
        for pr in ps.asSlice() { if pr.name == name { ref out.push(pr.value); } }
        out
    }

    fn hasParam(view self, view str name) : bool { self.param(name) != null }

    // setParams replaces the query with pairs (none: no query at all).
    fn setParams(ref self, view List<Param> pairs) {
        if pairs.len == 0 {
            self.q = null;
            ref self.stripOpaqueSpaces();
            return;
        }
        self.q = formEncode(pairs);
    }

    // setParam sets the first pair named name to value and removes the
    // others, or appends the pair when there is none.
    fn setParam(ref self, view str name, view str value) {
        var ps = self.params();
        var out = List<Param>();
        var found = false;
        for pr in ps.asSlice() {
            if pr.name == name {
                if !found { ref out.push(Param { name: pr.name, value: value }); }
                found = true;
            } else {
                ref out.push(pr);
            }
        }
        if !found { ref out.push(Param { name: name, value: value }); }
        ref self.setParams(out);
    }

    // appendParam adds a pair at the end.
    fn appendParam(ref self, view str name, view str value) {
        var ps = self.params();
        ref ps.push(Param { name: name, value: value });
        ref self.setParams(ps);
    }

    // deleteParam removes every pair named name.
    fn deleteParam(ref self, view str name) {
        let ps = self.params();
        var out = List<Param>();
        for pr in ps.asSlice() { if pr.name != name { ref out.push(pr); } }
        ref self.setParams(out);
    }

    // sortParams orders the pairs by name, keeping pairs of one name in order.
    fn sortParams(ref self) {
        var ps = self.params();
        // insertion sort is stable; queries are short
        var i = 1;
        while i < ps.len {
            var j = i;
            while j > 0 && utf16Less(ps[j].name, ps[j - 1].name) {
                let t = ps[j];
                ps[j] = ps[j - 1];
                ps[j - 1] = t;
                j -= 1;
            }
            i += 1;
        }
        ref self.setParams(ps);
    }
}

// utf16Less orders names by their UTF-16 code units, as URLSearchParams.sort does.
fn utf16Less(view str a, view str b) : bool {
    let ua = utf16Units(a);
    let ub = utf16Units(b);
    var i = 0;
    while i < ua.len && i < ub.len {
        if ua[i] != ub[i] { return ua[i] < ub[i]; }
        i += 1;
    }
    ua.len < ub.len
}

fn utf16Units(view str s) : List<u32> {
    var out = List<u32>();
    for c in s.chars() {
        let u = u32(c);
        if u >= 0x10000 {
            ref out.push(0xD800 + ((u - 0x10000) >> 10));
            ref out.push(0xDC00 + ((u - 0x10000) & 0x3FF));
        } else {
            ref out.push(u);
        }
    }
    out
}

// ---------------------------------------------------------------- the parser

const S_SCHEME_START = 1;
const S_SCHEME = 2;
const S_NO_SCHEME = 3;
const S_SPECIAL_REL_OR_AUTH = 4;
const S_PATH_OR_AUTH = 5;
const S_RELATIVE = 6;
const S_RELATIVE_SLASH = 7;
const S_SPECIAL_AUTH_SLASHES = 8;
const S_SPECIAL_AUTH_IGNORE = 9;
const S_AUTHORITY = 10;
const S_HOST = 11;
const S_HOSTNAME = 12;
const S_PORT = 13;
const S_FILE = 14;
const S_FILE_SLASH = 15;
const S_FILE_HOST = 16;
const S_PATH_START = 17;
const S_PATH = 18;
const S_OPAQUE = 19;
const S_QUERY = 20;
const S_FRAGMENT = 21;

// results of run: 0 is success
const R_SCHEME = 1;
const R_HOST_MISSING = 2;
const R_PORT = 3;
const R_HOST = 4;
const R_OVERRIDE = 5;   // a setter's value that doesn't fit: ignored

struct Parser {
    priv str text;      // the input without tabs and newlines (and trimmed)
    priv *u8 p;
    priv int n;
    priv StrBuf buf;
    priv str badHost;
    priv str why;
    priv str badPort;
}

fn isWinLetterAt(*u8 p, int i, int n, bool normalizedOnly) : bool unsafe {
    if i + 1 >= n || !isAlpha(p[i]) { return false; }
    let c = p[i + 1];
    c == 58 || (!normalizedOnly && c == 124)
}

// startsWithWinLetter: two code points that are a drive letter ("c:" or
// "c|"), followed by the end or one of / \ ? #.
fn startsWithWinLetter(*u8 p, int i, int n) : bool unsafe {
    if !isWinLetterAt(p, i, n, false) { return false; }
    if i + 2 == n { return true; }
    let c = p[i + 2];
    c == 47 || c == 92 || c == 63 || c == 35
}

fn isWinLetter(view str s, bool normalizedOnly) : bool unsafe {
    core.strLen(s) == 2 && isWinLetterAt(core.strData(s), 0, 2, normalizedOnly)
}

fn isSingleDot(view str s) : bool {
    s == "." || s == "%2e" || s == "%2E"
}

fn isDoubleDot(view str s) : bool {
    if s == ".." { return true; }
    if s.len() == 4 { let l = s.toLower(); return l == ".%2e" || l == "%2e."; }
    if s.len() == 6 { return s.toLower() == "%2e%2e"; }
    false
}

impl Parser {
    // new copies input without ASCII tabs and newlines, and, for a whole
    // URL, without leading and trailing C0 controls and spaces.
    fn new(view str input, bool trim) : Parser unsafe {
        let ip = core.strData(input);
        var a = 0;
        var e = core.strLen(input);
        if trim {
            while a < e && ip[a] <= 32 { a += 1; }
            while e > a && ip[e - 1] <= 32 { e -= 1; }
        }
        var clean = true;
        var i = a;
        while i < e {
            let c = ip[i];
            if c == 9 || c == 10 || c == 13 { clean = false; }
            i += 1;
        }
        var text = "";
        if clean && a == 0 && e == core.strLen(input) {
            text = input;
        } else {
            var b = StrBuf.withCapacity(e - a);
            i = a;
            while i < e {
                let c = ip[i];
                if c != 9 && c != 10 && c != 13 { ref b.writeByte(c); }
                i += 1;
            }
            text = ref b.take();
        }
        Parser { text: text, p: core.strData(text), n: core.strLen(text), buf: StrBuf.new(), badHost: "", why: "", badPort: "" }
    }

    fn error(view self, int r) : UrlError {
        if r == R_SCHEME { return UrlError.MissingScheme; }
        if r == R_HOST_MISSING { return UrlError.MissingHost; }
        if r == R_PORT { return UrlError.BadPort(self.badPort); }
        UrlError.BadHost(self.badHost, self.why)
    }

    priv fn at(view self, int i) : int unsafe {
        if i < 0 || i >= self.n { return -1; }
        int(self.p[i])
    }

    priv fn hostFail(ref self, view str h, view str why) : int {
        self.badHost = h;
        self.why = why;
        R_HOST
    }

    // shortenPath drops the last segment, except a file URL's lone drive letter.
    priv fn shortenPath(view self, ref Url u) {
        if u.sch == "file" && u.segs.len == 1 && isWinLetter(u.segs[0], true) { return; }
        if u.segs.len > 0 { ref u.segs.pop(); }
    }

    // parseHostInto parses the buffer as a host into u.
    priv fn parseHostInto(ref self, ref Url u, bool special) : int {
        let h = ref self.buf.take();
        var hp = HostParse { kind: HostKind.None, text: "", why: "" };
        if !ref hp.parse(h, !special) { return ref self.hostFail(h, hp.why); }
        u.hk = hp.kind;
        u.hostText = hp.text;
        0
    }

    // run is the basic URL parser: it parses the text into u, from the
    // state override (a setter's) or from the start.
    fn run(ref self, ref Url u, view Url base, bool hasBase, int override) : int unsafe {
        let p = self.p;
        let n = self.n;
        var state = override != 0 ? override : S_SCHEME_START;
        var atSignSeen = false;
        var insideBrackets = false;
        var passwordTokenSeen = false;
        var i = 0;
        ref self.buf.clear();
        while i <= n {
            let c = i < n ? int(p[i]) : -1;
            let special = isSpecial(u.sch);
            if state == S_SCHEME_START {
                if c >= 0 && isAlpha(u8.wrap(c)) {
                    ref self.buf.writeByte(lower(u8.wrap(c)));
                    state = S_SCHEME;
                } else if override == 0 {
                    state = S_NO_SCHEME;
                    i -= 1;
                } else {
                    return R_OVERRIDE;
                }
            } else if state == S_SCHEME {
                if c >= 0 && (isAlpha(u8.wrap(c)) || isDigit(u8.wrap(c)) || c == 43 || c == 45 || c == 46) {
                    ref self.buf.writeByte(lower(u8.wrap(c)));
                } else if c == 58 {
                    let s = self.buf.str();
                    if override != 0 {
                        if isSpecial(u.sch) != isSpecial(s) { return R_OVERRIDE; }
                        if (!u.user.isEmpty() || !u.pass.isEmpty() || u.portNum >= 0) && s == "file" { return R_OVERRIDE; }
                        if u.sch == "file" && u.hk == HostKind.Empty { return R_OVERRIDE; }
                    }
                    u.sch = s;
                    if override != 0 {
                        if u.portNum == defaultPort(u.sch) { u.portNum = -1; }
                        return 0;
                    }
                    ref self.buf.clear();
                    if u.sch == "file" {
                        state = S_FILE;
                    } else if isSpecial(u.sch) && hasBase && base.sch == u.sch {
                        state = S_SPECIAL_REL_OR_AUTH;
                    } else if isSpecial(u.sch) {
                        state = S_SPECIAL_AUTH_SLASHES;
                    } else if self.at(i + 1) == 47 {
                        state = S_PATH_OR_AUTH;
                        i += 1;
                    } else {
                        u.opaque = true;
                        u.opath = "";
                        state = S_OPAQUE;
                    }
                } else if override == 0 {
                    ref self.buf.clear();
                    state = S_NO_SCHEME;
                    i = -1;
                } else {
                    return R_OVERRIDE;
                }
            } else if state == S_NO_SCHEME {
                if !hasBase || (base.opaque && c != 35) { return R_SCHEME; }
                if base.opaque && c == 35 {
                    u.sch = base.sch;
                    u.opaque = true;
                    u.opath = base.opath;
                    u.q = base.q;
                    u.frag = "";
                    state = S_FRAGMENT;
                } else if base.sch != "file" {
                    state = S_RELATIVE;
                    i -= 1;
                } else {
                    state = S_FILE;
                    i -= 1;
                }
            } else if state == S_SPECIAL_REL_OR_AUTH {
                if c == 47 && self.at(i + 1) == 47 {
                    state = S_SPECIAL_AUTH_IGNORE;
                    i += 1;
                } else {
                    state = S_RELATIVE;
                    i -= 1;
                }
            } else if state == S_PATH_OR_AUTH {
                if c == 47 {
                    state = S_AUTHORITY;
                } else {
                    state = S_PATH;
                    i -= 1;
                }
            } else if state == S_RELATIVE {
                u.sch = base.sch;
                if c == 47 || (isSpecial(u.sch) && c == 92) {
                    state = S_RELATIVE_SLASH;
                } else {
                    u.user = base.user;
                    u.pass = base.pass;
                    u.hk = base.hk;
                    u.hostText = base.hostText;
                    u.portNum = base.portNum;
                    u.segs = base.segs;
                    u.q = base.q;
                    if c == 63 {
                        u.q = "";
                        state = S_QUERY;
                    } else if c == 35 {
                        u.frag = "";
                        state = S_FRAGMENT;
                    } else if c >= 0 {
                        u.q = null;
                        self.shortenPath(ref u);
                        state = S_PATH;
                        i -= 1;
                    }
                }
            } else if state == S_RELATIVE_SLASH {
                if special && (c == 47 || c == 92) {
                    state = S_SPECIAL_AUTH_IGNORE;
                } else if c == 47 {
                    state = S_AUTHORITY;
                } else {
                    u.user = base.user;
                    u.pass = base.pass;
                    u.hk = base.hk;
                    u.hostText = base.hostText;
                    u.portNum = base.portNum;
                    state = S_PATH;
                    i -= 1;
                }
            } else if state == S_SPECIAL_AUTH_SLASHES {
                if c == 47 && self.at(i + 1) == 47 {
                    state = S_SPECIAL_AUTH_IGNORE;
                    i += 1;
                } else {
                    state = S_SPECIAL_AUTH_IGNORE;
                    i -= 1;
                }
            } else if state == S_SPECIAL_AUTH_IGNORE {
                if c != 47 && c != 92 {
                    state = S_AUTHORITY;
                    i -= 1;
                }
            } else if state == S_AUTHORITY {
                if c == 64 {
                    let b = ref self.buf.take();
                    var userB = StrBuf.new();
                    var passB = StrBuf.new();
                    if atSignSeen { ref passB.write(u.pass); ref userB.write(u.user); }
                    // a second @ is part of the credentials
                    if atSignSeen {
                        if passwordTokenSeen { ref passB.write("%40"); } else { ref userB.write("%40"); }
                    }
                    atSignSeen = true;
                    let bp = core.strData(b);
                    let bn = core.strLen(b);
                    var k = 0;
                    while k < bn {
                        let ch = bp[k];
                        if ch == 58 && !passwordTokenSeen {
                            passwordTokenSeen = true;
                        } else if passwordTokenSeen {
                            encodeByte(ref passB, ch, USERINFO_LO, USERINFO_HI);
                        } else {
                            encodeByte(ref userB, ch, USERINFO_LO, USERINFO_HI);
                        }
                        k += 1;
                    }
                    u.user = ref userB.take();
                    u.pass = ref passB.take();
                } else if c < 0 || c == 47 || c == 63 || c == 35 || (special && c == 92) {
                    if atSignSeen && self.buf.len() == 0 { return R_HOST_MISSING; }
                    i -= self.buf.len() + 1;
                    ref self.buf.clear();
                    state = S_HOST;
                } else {
                    ref self.buf.writeByte(u8.wrap(c));
                }
            } else if state == S_HOST || state == S_HOSTNAME {
                if override != 0 && u.sch == "file" {
                    i -= 1;
                    state = S_FILE_HOST;
                } else if c == 58 && !insideBrackets {
                    if self.buf.len() == 0 { return R_HOST_MISSING; }
                    if override == S_HOSTNAME { return R_OVERRIDE; }
                    let r = ref self.parseHostInto(ref u, special);
                    if r != 0 { return r; }
                    state = S_PORT;
                } else if c < 0 || c == 47 || c == 63 || c == 35 || (special && c == 92) {
                    i -= 1;
                    if special && self.buf.len() == 0 { return R_HOST_MISSING; }
                    if override != 0 && self.buf.len() == 0 && (!u.user.isEmpty() || !u.pass.isEmpty() || u.portNum >= 0) {
                        return R_OVERRIDE;
                    }
                    let r = ref self.parseHostInto(ref u, special);
                    if r != 0 { return r; }
                    state = S_PATH_START;
                    if override != 0 { return 0; }
                } else {
                    if c == 91 { insideBrackets = true; }
                    if c == 93 { insideBrackets = false; }
                    ref self.buf.writeByte(u8.wrap(c));
                }
            } else if state == S_PORT {
                if c >= 0 && isDigit(u8.wrap(c)) {
                    ref self.buf.writeByte(u8.wrap(c));
                } else if c < 0 || c == 47 || c == 63 || c == 35 || (special && c == 92) || override != 0 {
                    if self.buf.len() != 0 {
                        let digits = ref self.buf.take();
                        let dp = core.strData(digits);
                        var port = 0;
                        var k = 0;
                        while k < core.strLen(digits) {
                            port = port * 10 + int(dp[k] - 48);
                            if port > 65535 {
                                self.badPort = digits;
                                return R_PORT;
                            }
                            k += 1;
                        }
                        u.portNum = port == defaultPort(u.sch) ? -1 : port;
                        if override != 0 { return 0; }
                    }
                    if override != 0 { return R_OVERRIDE; }
                    state = S_PATH_START;
                    i -= 1;
                } else {
                    var pb = StrBuf.new();
                    ref pb.write(self.buf.str());
                    var k = i;
                    while k < n && p[k] != 47 && p[k] != 63 && p[k] != 35 { ref pb.writeByte(p[k]); k += 1; }
                    self.badPort = ref pb.take();
                    return R_PORT;
                }
            } else if state == S_FILE {
                u.sch = "file";
                u.hk = HostKind.Empty;
                u.hostText = "";
                if c == 47 || c == 92 {
                    state = S_FILE_SLASH;
                } else if hasBase && base.sch == "file" {
                    u.hk = base.hk;
                    u.hostText = base.hostText;
                    u.segs = base.segs;
                    u.q = base.q;
                    if c == 63 {
                        u.q = "";
                        state = S_QUERY;
                    } else if c == 35 {
                        u.frag = "";
                        state = S_FRAGMENT;
                    } else if c >= 0 {
                        u.q = null;
                        if !startsWithWinLetter(p, i, n) {
                            self.shortenPath(ref u);
                        } else {
                            ref u.segs.clear();
                        }
                        state = S_PATH;
                        i -= 1;
                    }
                } else {
                    state = S_PATH;
                    i -= 1;
                }
            } else if state == S_FILE_SLASH {
                if c == 47 || c == 92 {
                    state = S_FILE_HOST;
                } else {
                    if hasBase && base.sch == "file" {
                        u.hk = base.hk;
                        u.hostText = base.hostText;
                        if !startsWithWinLetter(p, i, n) && base.segs.len > 0 && isWinLetter(base.segs[0], true) {
                            ref u.segs.push(base.segs[0]);
                        }
                    }
                    state = S_PATH;
                    i -= 1;
                }
            } else if state == S_FILE_HOST {
                if c < 0 || c == 47 || c == 92 || c == 63 || c == 35 {
                    i -= 1;
                    if override == 0 && isWinLetter(self.buf.str(), false) {
                        // a drive letter: the buffer is the path's first segment
                        state = S_PATH;
                    } else if self.buf.len() == 0 {
                        u.hk = HostKind.Empty;
                        u.hostText = "";
                        if override != 0 { return 0; }
                        state = S_PATH_START;
                    } else {
                        let r = ref self.parseHostInto(ref u, true);
                        if r != 0 { return r; }
                        if u.hostText == "localhost" {
                            u.hk = HostKind.Empty;
                            u.hostText = "";
                        }
                        if override != 0 { return 0; }
                        state = S_PATH_START;
                    }
                } else {
                    ref self.buf.writeByte(u8.wrap(c));
                }
            } else if state == S_PATH_START {
                if special {
                    state = S_PATH;
                    if c != 47 && c != 92 { i -= 1; }
                } else if override == 0 && c == 63 {
                    u.q = "";
                    state = S_QUERY;
                } else if override == 0 && c == 35 {
                    u.frag = "";
                    state = S_FRAGMENT;
                } else if c >= 0 {
                    state = S_PATH;
                    if c != 47 { i -= 1; }
                } else if override != 0 && u.hk == HostKind.None {
                    ref u.segs.push("");
                }
            } else if state == S_PATH {
                let slash = c == 47 || (special && c == 92);
                if c < 0 || slash || (override == 0 && (c == 63 || c == 35)) {
                    let seg = ref self.buf.take();
                    if isDoubleDot(seg) {
                        self.shortenPath(ref u);
                        if !slash { ref u.segs.push(""); }
                    } else if isSingleDot(seg) {
                        if !slash { ref u.segs.push(""); }
                    } else {
                        if u.sch == "file" && u.segs.len == 0 && isWinLetter(seg, false) {
                            ref u.segs.push("{seg.sub(0, 1)}:");
                        } else {
                            ref u.segs.push(seg);
                        }
                    }
                    if c == 63 {
                        u.q = "";
                        state = S_QUERY;
                    } else if c == 35 {
                        u.frag = "";
                        state = S_FRAGMENT;
                    }
                } else {
                    encodeByte(ref self.buf, u8.wrap(c), PATH_LO, PATH_HI);
                }
            } else if state == S_OPAQUE {
                // read the whole opaque path at once
                var b = StrBuf.new();
                ref b.write(u.opath);
                var k = i;
                while k < n && p[k] != 63 && p[k] != 35 {
                    let ch = p[k];
                    if ch == 32 {
                        let nx = k + 1 < n ? p[k + 1] : u8(0);
                        if nx == 63 || nx == 35 { ref b.write("%20"); } else { ref b.writeByte(32); }
                    } else {
                        encodeByte(ref b, ch, C0_LO, C0_HI);
                    }
                    k += 1;
                }
                u.opath = ref b.take();
                i = k;
                if k < n && p[k] == 63 {
                    u.q = "";
                    state = S_QUERY;
                } else if k < n && p[k] == 35 {
                    u.frag = "";
                    state = S_FRAGMENT;
                }
            } else if state == S_QUERY {
                var k = i;
                while k < n && (override != 0 || p[k] != 35) { k += 1; }
                var b = StrBuf.new();
                ref b.write(u.q ?? "");
                if isSpecial(u.sch) {
                    encodeInto(ref b, mem.offset(p, i), k - i, SPECIAL_QUERY_LO, SPECIAL_QUERY_HI);
                } else {
                    encodeInto(ref b, mem.offset(p, i), k - i, QUERY_LO, QUERY_HI);
                }
                u.q = ref b.take();
                i = k;
                if k < n {
                    u.frag = "";
                    state = S_FRAGMENT;
                }
            } else if state == S_FRAGMENT {
                var b = StrBuf.new();
                ref b.write(u.frag ?? "");
                encodeInto(ref b, mem.offset(p, i), n - i, FRAGMENT_LO, FRAGMENT_HI);
                u.frag = ref b.take();
                i = n;
            }
            i += 1;
        }
        0
    }
}

// ---------------------------------------------------------------- hosts

// HostParse is the host parser's result.
struct HostParse {
    HostKind kind;
    str text;
    str why;
}

impl HostParse {
    // parse parses input as a host: "[IPv6]", an opaque host (for
    // non-special URLs) or a domain, which may turn out to be IPv4.
    fn parse(ref self, view str input, bool isOpaque) : bool unsafe {
        let p = core.strData(input);
        let n = core.strLen(input);
        if n > 0 && p[0] == 91 {
            if p[n - 1] != 93 { return ref self.fail("unclosed IPv6 address"); }
            var [8]u16 a;
            if !parseIpv6(mem.offset(p, 1), n - 2, ref a) { return ref self.fail("invalid IPv6 address"); }
            self.kind = HostKind.Ipv6;
            self.text = "[{ipv6Text(a)}]";
            return true;
        }
        if isOpaque {
            var i = 0;
            while i < n {
                let c = p[i];
                if c < 128 && c != 37 && inSet(c, FORBIDDEN_HOST_LO, FORBIDDEN_HOST_HI) {
                    return ref self.fail("forbidden code point in host");
                }
                i += 1;
            }
            var b = StrBuf.withCapacity(n);
            encodeInto(ref b, p, n, C0_LO, C0_HI);
            self.kind = n == 0 ? HostKind.Empty : HostKind.Opaque;
            self.text = ref b.take();
            return true;
        }
        let domain = percentDecode(input);
        let ascii = domainToAscii(domain, false);
        if ascii == null { return ref self.fail("invalid domain"); }
        let ap = core.strData(ascii);
        let an = core.strLen(ascii);
        var i = 0;
        while i < an {
            if inSet(ap[i], FORBIDDEN_DOMAIN_LO, FORBIDDEN_DOMAIN_HI) && ap[i] < 128 {
                return ref self.fail("forbidden code point in domain");
            }
            i += 1;
        }
        if endsInNumber(ascii) {
            let v = parseIpv4(ascii);
            if v < 0 { return ref self.fail("invalid IPv4 address"); }
            self.kind = HostKind.Ipv4;
            self.text = ipv4Text(u32.wrap(v));
            return true;
        }
        self.kind = HostKind.Domain;
        self.text = ascii;
        true
    }

    priv fn fail(ref self, str why) : bool {
        self.why = why;
        false
    }
}

// parseHost parses a host as a special URL's host would be: a domain
// (to ASCII), an IPv4 address in any of its forms, or a bracketed IPv6
// address. It gives the serialized host.
fn parseHost(view str input) : str ! UrlError {
    if input.isEmpty() { return UrlError.MissingHost; }
    var hp = HostParse { kind: HostKind.None, text: "", why: "" };
    if !ref hp.parse(input, false) { return UrlError.BadHost(input, hp.why); }
    hp.text
}

// endsInNumber: the last label (after a trailing dot) is digits or a 0x number.
fn endsInNumber(view str s) : bool unsafe {
    let p = core.strData(s);
    var e = core.strLen(s);
    if e > 0 && p[e - 1] == 46 {
        if e == 1 { return false; }
        e -= 1;
    }
    var a = e;
    while a > 0 && p[a - 1] != 46 { a -= 1; }
    if a == e { return false; }
    var allDigits = true;
    var i = a;
    while i < e {
        if !isDigit(p[i]) { allDigits = false; }
        i += 1;
    }
    if allDigits { return true; }
    ipv4Number(p, a, e) >= 0
}

// ipv4Number parses one part of an IPv4 address: decimal, 0x hex or
// 0-prefixed octal; -1 when it is none of them. Values are capped at 2^40.
fn ipv4Number(*u8 p, int a0, int e) : int unsafe {
    var a = a0;
    if a == e { return -1; }
    var radix = 10;
    if e - a >= 2 && p[a] == 48 && (p[a + 1] == 120 || p[a + 1] == 88) {
        radix = 16;
        a += 2;
    } else if e - a >= 2 && p[a] == 48 {
        radix = 8;
        a += 1;
    }
    var v = 0;
    while a < e {
        let c = p[a];
        var d = -1;
        if radix == 16 { d = hexVal(c); } else if isDigit(c) { d = int(c) - 48; }
        if d < 0 || d >= radix { return -1; }
        if v < 1099511627776 { v = v * radix + d; }
        a += 1;
    }
    v
}

// parseIpv4 parses 1 to 4 dotted parts ("127.1", "0x7f.0.0.1") into an
// address, or -1.
fn parseIpv4(view str s) : int unsafe {
    let p = core.strData(s);
    var n = core.strLen(s);
    if n > 0 && p[n - 1] == 46 { n -= 1; }
    var [4]int nums;
    var count = 0;
    var a = 0;
    while a <= n {
        var e = a;
        while e < n && p[e] != 46 { e += 1; }
        if count == 4 { return -1; }
        let v = ipv4Number(p, a, e);
        if v < 0 { return -1; }
        nums[count] = v;
        count += 1;
        a = e + 1;
    }
    var i = 0;
    while i < count - 1 {
        if nums[i] > 255 { return -1; }
        i += 1;
    }
    let last = nums[count - 1];
    var limit = 1;
    var k = 0;
    while k < 5 - count {
        limit *= 256;
        k += 1;
    }
    if last >= limit { return -1; }
    var v = last;
    i = 0;
    while i < count - 1 {
        v += nums[i] << (8 * (3 - i));
        i += 1;
    }
    v
}

fn ipv4Text(u32 v) : str {
    "{v >> 24}.{(v >> 16) & 255}.{(v >> 8) & 255}.{v & 255}"
}

// parseIpv6 parses the text between the brackets into eight pieces.
fn parseIpv6(*u8 p, int n, ref [8]u16 out) : bool unsafe {
    var [8]int a;
    var piece = 0;
    var compress = -1;
    var i = 0;
    if n > 0 && p[0] == 58 {
        if n < 2 || p[1] != 58 { return false; }
        i = 2;
        piece = 1;
        compress = 1;
    }
    while i < n {
        if piece == 8 { return false; }
        if p[i] == 58 {
            if compress >= 0 { return false; }
            i += 1;
            piece += 1;
            compress = piece;
            continue;
        }
        var value = 0;
        var length = 0;
        while length < 4 && i < n && isHex(p[i]) {
            value = value * 16 + hexVal(p[i]);
            i += 1;
            length += 1;
        }
        if i < n && p[i] == 46 {
            if length == 0 { return false; }
            i -= length;
            if piece > 6 { return false; }
            var seen = 0;
            while i < n {
                var v4 = -1;
                if seen > 0 {
                    if p[i] == 46 && seen < 4 { i += 1; } else { return false; }
                }
                if i >= n || !isDigit(p[i]) { return false; }
                while i < n && isDigit(p[i]) {
                    let d = int(p[i]) - 48;
                    if v4 < 0 {
                        v4 = d;
                    } else if v4 == 0 {
                        return false;
                    } else {
                        v4 = v4 * 10 + d;
                    }
                    if v4 > 255 { return false; }
                    i += 1;
                }
                a[piece] = a[piece] * 256 + v4;
                seen += 1;
                if seen == 2 || seen == 4 { piece += 1; }
            }
            if seen != 4 { return false; }
            break;
        } else if i < n && p[i] == 58 {
            i += 1;
            if i >= n { return false; }
        } else if i < n {
            return false;
        }
        a[piece] = value;
        piece += 1;
    }
    if compress >= 0 {
        var swaps = piece - compress;
        piece = 7;
        while piece != 0 && swaps > 0 {
            let t = a[piece];
            a[piece] = a[compress + swaps - 1];
            a[compress + swaps - 1] = t;
            piece -= 1;
            swaps -= 1;
        }
    } else if piece != 8 {
        return false;
    }
    var k = 0;
    while k < 8 {
        out[k] = u16.wrap(a[k]);
        k += 1;
    }
    true
}

// ipv6Text writes eight pieces as RFC 5952 text: lowercase hex, the first
// longest run of two or more zero pieces as "::".
fn ipv6Text(view [8]u16 a) : str {
    var best = -1;
    var bestLen = 1;
    var i = 0;
    while i < 8 {
        if a[i] == 0 {
            var j = i;
            while j < 8 && a[j] == 0 { j += 1; }
            if j - i > bestLen {
                best = i;
                bestLen = j - i;
            }
            i = j;
        } else {
            i += 1;
        }
    }
    var b = StrBuf.new();
    var ignore0 = false;
    i = 0;
    while i < 8 {
        if ignore0 && a[i] == 0 {
            i += 1;
            continue;
        }
        ignore0 = false;
        if i == best {
            ref b.write(i == 0 ? "::" : ":");
            ignore0 = true;
            i += 1;
            continue;
        }
        ref b.write("{a[i]:x}");
        if i != 7 { ref b.writeByte(58); }
        i += 1;
    }
    ref b.take()
}

// ---------------------------------------------------------------- IDNA

// domainToAscii is UTS #46 ToASCII as the URL standard runs it
// (non-transitional, no STD3 rules, no DNS length check): an ASCII domain
// is lowercased; otherwise each code point goes through the IDNA mapping
// table (case folding, compatibility forms, ignored code points dropped,
// disallowed ones failing), the mapped text is put in NFC (so "e\u{301}"
// and "\u{e9}" give the same host), and each label with non-ASCII
// characters is written as "xn--" and its Punycode; an xn-- label beside
// them must decode to valid code points in NFC. Not done: the bidi rule of
// RFC 5893. Null when the domain is invalid.
fn domainToAscii(view str domain, bool strict = false) : str? unsafe {
    let p = core.strData(domain);
    let n = core.strLen(domain);
    // fast path: ASCII with no xn-- label is just lowercased
    var ascii = true;
    var i = 0;
    while i < n {
        if p[i] >= 128 { ascii = false; }
        i += 1;
    }
    if ascii {
        var b = StrBuf.withCapacity(n);
        i = 0;
        while i < n {
            ref b.writeByte(lower(p[i]));
            i += 1;
        }
        let s = ref b.take();
        if s.isEmpty() { return null; }
        return s;
    }
    // map the code points
    var mapped = List<u32>();
    var k = 0;
    while k < n {
        let (cp, len) = decodeUtf8(p, k, n);
        if len == 0 { return null; }
        k += len;
        if !mapCodePoint(cp, ref mapped) { return null; }
    }
    nfcInPlace(ref mapped);
    // split into labels and convert each
    var out = StrBuf.new();
    var start = 0;
    var j = 0;
    while j <= mapped.len {
        if j == mapped.len || mapped[j] == 46 {
            if j > start || j < mapped.len {
                if !convertLabel(mapped, start, j, ref out) { return null; }
            }
            if j < mapped.len { ref out.writeByte(46); }
            start = j + 1;
        }
        j += 1;
    }
    let s = ref out.take();
    if s.isEmpty() { return null; }
    s
}

// convertLabel writes label [a, e) of the mapped code points as ASCII.
fn convertLabel(view List<u32> cps, int a, int e, ref StrBuf out) : bool {
    var ascii = true;
    var i = a;
    while i < e {
        if cps[i] >= 128 { ascii = false; }
        i += 1;
    }
    if ascii {
        var b = StrBuf.new();
        i = a;
        while i < e {
            ref b.writeByte(u8.wrap(cps[i]));
            i += 1;
        }
        let label = ref b.take();
        if label.len() >= 4 && label.sub(0, 4) == "xn--" {
            // an A-label beside non-ASCII ones: it must decode to valid code points
            let dec = punycodeDecode(label.sub(4, label.len()));
            if dec == null { return false; }
            for c in dec.asSlice() { if !validMapped(c) { return false; } }
            if needsNfc(dec) && !unicode.isNormalized(cpsText(dec), unicode.Form.Nfc) { return false; }
        }
        ref out.write(label);
        return true;
    }
    if e - a >= 4 && cps[a] == 120 && cps[a + 1] == 110 && cps[a + 2] == 45 && cps[a + 3] == 45 { return false; }
    i = a;
    while i < e {
        let c = cps[i];
        if (c == 0x200C || c == 0x200D) && (i == a || !isVirama(cps[i - 1])) {
            // a non-joiner may also stand between joining letters (Arabic,
            // Syriac, N'Ko, Mongolian), approximated by their blocks
            if c == 0x200D || i == a || i + 1 >= e || !isJoining(cps[i - 1]) || !isJoining(cps[i + 1]) { return false; }
        }
        i += 1;
    }
    var label = List<u32>();
    i = a;
    while i < e {
        ref label.push(cps[i]);
        i += 1;
    }
    let enc = punycodeEncode(label);
    if enc == null { return false; }
    ref out.write("xn--");
    ref out.write(enc);
    true
}

// needsNfc: whether cps has a code point at or past U+0300. Below it every
// code point is a starter that nothing composes with, so the text is NFC.
fn needsNfc(view List<u32> cps) : bool {
    for c in cps.asSlice() { if c >= 0x300 { return true; } }
    false
}

// cpsText is the UTF-8 text of the code points.
fn cpsText(view List<u32> cps) : str {
    var b = StrBuf.withCapacity(cps.len * 2);
    for c in cps.asSlice() { ref b.writeChar(char(c)); }
    ref b.take()
}

// nfcInPlace puts the mapped code points in NFC, the second step of
// UTS #46 processing: text with nothing at or past U+0300 (ASCII, Latin-1
// and Latin Extended) is left alone, and other text is only rewritten when
// normalizing changes it.
fn nfcInPlace(ref List<u32> cps) unsafe {
    if !needsNfc(cps) { return; }
    let s = cpsText(cps);
    let t = unicode.nfc(s);
    if t == s { return; }
    ref cps.clear();
    let p = core.strData(t);
    let n = core.strLen(t);
    var k = 0;
    while k < n {
        let (cp, len) = decodeUtf8(p, k, n);
        if len == 0 { break; }
        ref cps.push(cp);
        k += len;
    }
}

// validMapped: a code point that mapping leaves as it is.
fn validMapped(u32 c) : bool {
    var tmp = List<u32>();
    if !mapCodePoint(c, ref tmp) { return false; }
    tmp.len == 1 && tmp[0] == c
}

fn hexAt(*u8 p, int at, int n) : int unsafe {
    var v = 0;
    var k = 0;
    while k < n {
        v = v * 16 + hexVal(p[at + k]);
        k += 1;
    }
    v
}

// mapCodePoint applies the UTS #46 mapping (idna_table.bi) to c: false
// when c is disallowed.
fn mapCodePoint(u32 c, ref List<u32> out) : bool unsafe {
    if c < 128 {
        if c >= 65 && c <= 90 { ref out.push(c + 32); } else { ref out.push(c); }
        return true;
    }
    let r = core.strData(IDNA_RANGES);
    let ci = int(c);
    var lo = 0;
    var hi = IDNA_COUNT - 1;
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        if hexAt(r, mid * 13, 6) <= ci { lo = mid; } else { hi = mid - 1; }
    }
    let at = lo * 13;
    let kind = r[at + 6];
    if kind == 86 {         // V
        ref out.push(c);
        return true;
    }
    if kind == 73 { return true; }      // I
    if kind == 88 { return false; }     // X
    if kind == 82 || kind == 80 {       // R, P
        if kind == 80 && (ci - hexAt(r, at, 6)) % 2 == 1 {
            ref out.push(c);
            return true;
        }
        ref out.push(u32.wrap(ci + hexAt(r, at + 7, 6) - 0x800000));
        return true;
    }
    // M: a UTF-8 string in IDNA_MAPPED
    let m = core.strData(IDNA_MAPPED);
    let off = hexAt(r, at + 7, 4);
    let end = off + hexAt(r, at + 11, 2);
    var k = off;
    while k < end {
        let (cp, len) = decodeUtf8(m, k, end);
        ref out.push(cp);
        k += len;
    }
    true
}

// isJoining: a letter of a script whose letters join (an approximation of
// Joining_Type D, L, R or T by block).
fn isJoining(u32 c) : bool {
    (c >= 0x620 && c <= 0x74F) || (c >= 0x750 && c <= 0x77F) || (c >= 0x7C0 && c <= 0x7FF) || (c >= 0x860 && c <= 0x8FF) ||
        (c >= 0x1800 && c <= 0x18AF) || (c >= 0xA840 && c <= 0xA87F) || (c >= 0x10AC0 && c <= 0x10AFF) || (c >= 0x10F30 && c <= 0x10F6F)
}

// isVirama: the code points of canonical combining class 9, which may
// precede a zero width joiner or non-joiner (RFC 5892 CONTEXTJ).
fn isVirama(u32 c) : bool {
    if c >= 0x94D && c <= 0xD4D && (c & 0x7F) == 0x4D { return true; }
    c == 0xDCA || c == 0xE3A || c == 0xF84 || c == 0x1039 || c == 0x103A || c == 0x1714 || c == 0x1715 || c == 0x1734 ||
        c == 0x17D2 || c == 0x1A60 || c == 0x1B44 || c == 0x1BAA || c == 0x1BAB || c == 0x1BF2 || c == 0x1BF3 || c == 0x2D7F ||
        c == 0xA806 || c == 0xA82C || c == 0xA8C4 || c == 0xA953 || c == 0xA9C0 || c == 0xAAF6 || c == 0xABED || c == 0x10A3F ||
        c == 0x11046 || c == 0x11070 || c == 0x1107F || c == 0x110B9 || c == 0x11133 || c == 0x11134 || c == 0x111C0 ||
        c == 0x11235 || c == 0x112EA || c == 0x1134D || c == 0x11442 || c == 0x114C2 || c == 0x115BF || c == 0x1163F ||
        c == 0x116B6 || c == 0x1172B || c == 0x11839 || c == 0x1193D || c == 0x1193E || c == 0x119E0 || c == 0x11A34 ||
        c == 0x11A47 || c == 0x11A99 || c == 0x11C3F || c == 0x11D44 || c == 0x11D45 || c == 0x11D97
}

// decodeUtf8 decodes the code point at p[i] and its length (0 when invalid).
fn decodeUtf8(*u8 p, int i, int n) : (u32, int) unsafe {
    let c = p[i];
    if c < 0x80 { return (u32(c), 1); }
    if c < 0xC2 { return (0, 0); }
    if c < 0xE0 {
        if i + 1 >= n || p[i + 1] & 0xC0 != 0x80 { return (0, 0); }
        return ((u32(c & 0x1F) << 6) | u32(p[i + 1] & 0x3F), 2);
    }
    if c < 0xF0 {
        if i + 2 >= n || p[i + 1] & 0xC0 != 0x80 || p[i + 2] & 0xC0 != 0x80 { return (0, 0); }
        let v = (u32(c & 0x0F) << 12) | (u32(p[i + 1] & 0x3F) << 6) | u32(p[i + 2] & 0x3F);
        if v < 0x800 { return (0, 0); }
        return (v, 3);
    }
    if c < 0xF5 {
        if i + 3 >= n || p[i + 1] & 0xC0 != 0x80 || p[i + 2] & 0xC0 != 0x80 || p[i + 3] & 0xC0 != 0x80 { return (0, 0); }
        let v = (u32(c & 0x07) << 18) | (u32(p[i + 1] & 0x3F) << 12) | (u32(p[i + 2] & 0x3F) << 6) | u32(p[i + 3] & 0x3F);
        if v < 0x10000 || v > 0x10FFFF { return (0, 0); }
        return (v, 4);
    }
    (0, 0)
}

// ---------------------------------------------------------------- Punycode (RFC 3492)

const PUNY_BASE = 36;
const PUNY_TMIN = 1;
const PUNY_TMAX = 26;
const PUNY_SKEW = 38;
const PUNY_DAMP = 700;

fn punyAdapt(int delta0, int numPoints, bool first) : int {
    var delta = first ? delta0 / PUNY_DAMP : delta0 / 2;
    delta += delta / numPoints;
    var k = 0;
    while delta > ((PUNY_BASE - PUNY_TMIN) * PUNY_TMAX) / 2 {
        delta /= PUNY_BASE - PUNY_TMIN;
        k += PUNY_BASE;
    }
    k + (PUNY_BASE - PUNY_TMIN + 1) * delta / (delta + PUNY_SKEW)
}

fn punyDigit(int d) : u8 { d < 26 ? u8.wrap(97 + d) : u8.wrap(22 + d) }

// punycodeEncode encodes code points as Punycode (without "xn--"); null on overflow.
fn punycodeEncode(view List<u32> input) : str? {
    var b = StrBuf.new();
    var basic = 0;
    for c in input.asSlice() {
        if c < 128 {
            ref b.writeByte(u8.wrap(c));
            basic += 1;
        }
    }
    var h = basic;
    if basic > 0 { ref b.writeByte(45); }
    var nn = 128;
    var delta = 0;
    var bias = 72;
    while h < input.len {
        var m = 0x7FFFFFFF;
        for c in input.asSlice() { if int(c) >= nn && int(c) < m { m = int(c); } }
        if (m - nn) > (0x7FFFFFFF - delta) / (h + 1) { return null; }
        delta += (m - nn) * (h + 1);
        nn = m;
        for c in input.asSlice() {
            if int(c) < nn {
                delta += 1;
                if delta > 0x7FFFFFFF { return null; }
            }
            if int(c) == nn {
                var q = delta;
                var k = PUNY_BASE;
                loop {
                    let t = k <= bias ? PUNY_TMIN : (k >= bias + PUNY_TMAX ? PUNY_TMAX : k - bias);
                    if q < t { break; }
                    ref b.writeByte(punyDigit(t + (q - t) % (PUNY_BASE - t)));
                    q = (q - t) / (PUNY_BASE - t);
                    k += PUNY_BASE;
                }
                ref b.writeByte(punyDigit(q));
                bias = punyAdapt(delta, h + 1, h == basic);
                delta = 0;
                h += 1;
            }
        }
        delta += 1;
        nn += 1;
    }
    ref b.take()
}

// punycodeDecode decodes Punycode (without "xn--") to code points; null
// when it is not valid Punycode.
fn punycodeDecode(view str s) : List<u32>? unsafe {
    let p = core.strData(s);
    let n = core.strLen(s);
    var out = List<u32>();
    var last = -1;
    var i = 0;
    while i < n {
        if p[i] == 45 { last = i; }
        i += 1;
    }
    var start = 0;
    if last > 0 {
        i = 0;
        while i < last {
            if p[i] >= 128 { return null; }
            ref out.push(u32(p[i]));
            i += 1;
        }
        start = last + 1;
    } else if last == 0 {
        start = 1;
    }
    var nn = 128;
    var bias = 72;
    var idx = 0;
    var at = start;
    if at == n && last >= 0 && n > 0 && last == n - 1 && out.len == 0 { return null; }
    while at < n {
        let oldi = idx;
        var w = 1;
        var k = PUNY_BASE;
        loop {
            if at >= n { return null; }
            let c = p[at];
            at += 1;
            var d = -1;
            if c >= 97 && c <= 122 { d = int(c) - 97; }
            if c >= 65 && c <= 90 { d = int(c) - 65; }
            if c >= 48 && c <= 57 { d = int(c) - 22; }
            if d < 0 { return null; }
            if d > (0x7FFFFFFF - idx) / w { return null; }
            idx += d * w;
            let t = k <= bias ? PUNY_TMIN : (k >= bias + PUNY_TMAX ? PUNY_TMAX : k - bias);
            if d < t { break; }
            if w > 0x7FFFFFFF / (PUNY_BASE - t) { return null; }
            w *= PUNY_BASE - t;
            k += PUNY_BASE;
        }
        let count = out.len + 1;
        bias = punyAdapt(idx - oldi, count, oldi == 0);
        if idx / count > 0x7FFFFFFF - nn { return null; }
        nn += idx / count;
        idx %= count;
        if nn > 0x10FFFF || (nn >= 0xD800 && nn <= 0xDFFF) { return null; }
        ref out.insert(idx, u32(nn));
        idx += 1;
    }
    out
}

// domainToUnicode turns the xn-- labels of an ASCII domain back into
// Unicode (labels that don't decode are left as they are).
fn domainToUnicode(view str domain) : str {
    var b = StrBuf.new();
    var first = true;
    for label in domain.split(".") {
        if !first { ref b.writeByte(46); }
        first = false;
        if label.len() > 4 && label.sub(0, 4).toLower() == "xn--" {
            let dec = punycodeDecode(label.sub(4, label.len()));
            if dec != null {
                for c in dec.asSlice() { ref b.writeChar(char(c)); }
                continue;
            }
        }
        ref b.write(label);
    }
    ref b.take()
}
