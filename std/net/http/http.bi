// http: an HTTP/1.1 client and server on net streams, with https through
// net.tls.
//
//   let r = await http.get("https://example.com/")?;
//   print("{r.status} {r.header("content-type")} {r.body.len}");
//
//   let r = await http.send({ method: "POST", url: "http://localhost:8080/api",
//                             body: "{\"x\": 1}" })?;
//
//   var app = http.Server.new();
//   ref app.get("/hello/:name", req => http.Response.text(200, "hi {req.param("name")}"));
//   await app.listen(":8080")?;
//
// The client follows redirects (Request.maxRedirects), decodes chunked and
// Content-Length bodies, and with a Client keeps connections alive. The
// server parses requests (bodies too), routes them by method and path
// pattern, and serves each connection on its own task.

import std.encoding.base64;
import std.net;
import std.net.tls;
import std.net.ws;
import std.io.compression.deflate;

enum HttpError {
    BadUrl(str url),
    Unsupported(str what),
    Connect(str addr),
    Io,
    BadResponse,
    Timeout,
    Cancelled,
    TooManyRedirects(str url),
    Tls(str message),
}

fn fromNet(net.NetError e, str addr) : HttpError {
    match e {
        BadAddress(a) => HttpError.Connect(addr),
        Refused(a) => HttpError.Connect(addr),
        NotFound(h) => HttpError.Connect(addr),
        Timeout => HttpError.Timeout,
        Cancelled => HttpError.Cancelled,
        Unsupported(w) => HttpError.Unsupported(w),
        Tls(m) => HttpError.Tls(m),
        _ => HttpError.Io,
    }
}

// ---------------------------------------------------------------- text helpers

fn lowerByte(u8 c) : u8 { c >= 65 && c <= 90 ? c + 32 : c }

// eqFold compares ASCII case-insensitively, as header names compare.
fn eqFold(view str a, view str b) : bool {
    if a.len != b.len { return false; }
    var i = 0;
    while i < a.len {
        if lowerByte(a.byteAt(i)) != lowerByte(b.byteAt(i)) { return false; }
        i += 1;
    }
    true
}

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

fn hexDigit(int v) : u8 { u8.wrap(v < 10 ? 48 + v : 55 + v) }

fn isUnreserved(u8 c) : bool {
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 95 || c == 126
}

// urlEncode percent-encodes s for a path segment or query component:
// everything but A-Z a-z 0-9 - . _ ~ becomes %XX.
fn urlEncode(str s) : str {
    var b = StrBuf.withCapacity(s.len);
    var i = 0;
    while i < s.len {
        let c = s.byteAt(i);
        if isUnreserved(c) {
            ref b.writeByte(c);
        } else {
            ref b.writeByte(37);
            ref b.writeByte(hexDigit(int(c >> 4)));
            ref b.writeByte(hexDigit(int(c & 15)));
        }
        i += 1;
    }
    ref b.take()
}

// urlDecode undoes percent-encoding; with plusSpace, "+" is a space (as in
// form-encoded queries). Malformed escapes are kept as they are.
fn urlDecode(str s, bool plusSpace = false) : str {
    if !s.contains("%") && !(plusSpace && s.contains("+")) { return s; }
    var b = StrBuf.withCapacity(s.len);
    var i = 0;
    while i < s.len {
        let c = s.byteAt(i);
        if c == 37 && i + 2 < s.len {
            let hi = hexVal(s.byteAt(i + 1));
            let lo = hexVal(s.byteAt(i + 2));
            if hi >= 0 && lo >= 0 {
                ref b.writeByte(u8.wrap(hi * 16 + lo));
                i += 3;
                continue;
            }
        }
        ref b.writeByte(plusSpace && c == 43 ? 32 : c);
        i += 1;
    }
    ref b.take()
}

// parseQuery splits "a=1&b=x+y" into decoded name/value pairs.
fn parseQuery(str q) : List<Header> {
    var out = List<Header>();
    if q.isEmpty() { return out; }
    for part in q.split("&") {
        if part.isEmpty() { continue; }
        let eq = part.find("=");
        if eq == null {
            ref out.push(Header { name: urlDecode(part, true), value: "" });
        } else {
            ref out.push(Header { name: urlDecode(part.sub(0, eq), true), value: urlDecode(part.sub(eq + 1, part.len), true) });
        }
    }
    out
}

// formEncode joins name/value pairs as "a=1&b=x%20y".
fn formEncode(view List<Header> pairs) : str {
    var b = StrBuf.new();
    for i, p in pairs {
        if i > 0 { ref b.writeByte(38); }
        ref b.write(urlEncode(p.name));
        ref b.writeByte(61);
        ref b.write(urlEncode(p.value));
    }
    ref b.take()
}

// ---------------------------------------------------------------- URLs

// Url is a parsed absolute URL: scheme://user@host:port/path?query#fragment.
struct Url {
    str scheme;           // lowercase: "http", "https", "ws", "wss", ...
    str user = "";        // userinfo before "@", as written
    str host;             // lowercase, without the brackets of an IPv6 address
    int port = 0;         // as written, else the scheme's default (0 if none)
    str path = "/";       // as written (percent-encoded); "/" when empty
    str query = "";       // after "?", without it
    str fragment = "";    // after "#", without it
}

fn defaultPort(str scheme) : int {
    if scheme == "http" || scheme == "ws" { return 80; }
    if scheme == "https" || scheme == "wss" { return 443; }
    0
}

// parseUrl parses an absolute URL.
fn parseUrl(str s) : Url ! HttpError {
    let sep = s.find("://");
    if sep == null || sep == 0 { return HttpError.BadUrl(s); }
    let scheme = s.sub(0, sep).toLower();
    for c in scheme.chars() {
        if !c.isAlnum() && c != '+' && c != '-' && c != '.' { return HttpError.BadUrl(s); }
    }
    var rest = s.sub(sep + 3, s.len);
    var fragment = "";
    let hash = rest.find("#");
    if hash != null {
        fragment = rest.sub(hash + 1, rest.len);
        rest = rest.sub(0, hash);
    }
    var end = rest.len;
    var i = 0;
    while i < rest.len {
        let c = rest.byteAt(i);
        if c == 47 || c == 63 {
            end = i;
            break;
        }
        i += 1;
    }
    var authority = rest.sub(0, end);
    let tail = rest.sub(end, rest.len);
    var user = "";
    let at = authority.rfind("@");
    if at != null {
        user = authority.sub(0, at);
        authority = authority.sub(at + 1, authority.len);
    }
    var host = authority;
    var port = defaultPort(scheme);
    if authority.startsWith("[") {
        let close = authority.find("]");
        if close == null { return HttpError.BadUrl(s); }
        host = authority.sub(1, close);
        let after = authority.sub(close + 1, authority.len);
        if !after.isEmpty() {
            if !after.startsWith(":") { return HttpError.BadUrl(s); }
            port = parsePort(after.sub(1, after.len), s)?;
        }
    } else {
        let colon = authority.rfind(":");
        if colon != null {
            host = authority.sub(0, colon);
            port = parsePort(authority.sub(colon + 1, authority.len), s)?;
        }
    }
    if host.isEmpty() { return HttpError.BadUrl(s); }
    var path = tail;
    var query = "";
    let qm = tail.find("?");
    if qm != null {
        path = tail.sub(0, qm);
        query = tail.sub(qm + 1, tail.len);
    }
    if path.isEmpty() { path = "/"; }
    Url { scheme: scheme, user: user, host: host.toLower(), port: port, path: path, query: query, fragment: fragment }
}

fn parsePort(str p, str url) : int ! HttpError {
    if p.isEmpty() || p.len > 5 { return HttpError.BadUrl(url); }
    for c in p.chars() {
        if !c.isDigit() { return HttpError.BadUrl(url); }
    }
    let n = p.parseInt().or(-1);
    if n < 0 || n > 65535 { return HttpError.BadUrl(url); }
    n
}

impl Url {
    // hostPort is "host:port" for net.tcpConnect, IPv6 hosts in brackets.
    fn hostPort(view self) : str {
        if self.host.contains(":") { return "[{self.host}]:{self.port}"; }
        "{self.host}:{self.port}"
    }

    // authority is the Host header: the port only when it isn't the default.
    fn authority(view self) : str {
        let h = self.host.contains(":") ? "[{self.host}]" : self.host;
        if self.port == defaultPort(self.scheme) || self.port == 0 { return h; }
        "{h}:{self.port}"
    }

    // target is the request target: path and query.
    fn target(view self) : str { self.query.isEmpty() ? self.path : "{self.path}?{self.query}" }

    fn str(view self) : str {
        var b = StrBuf.new();
        ref b.write(self.scheme);
        ref b.write("://");
        if !self.user.isEmpty() {
            ref b.write(self.user);
            ref b.write("@");
        }
        ref b.write(self.authority());
        ref b.write(self.target());
        if !self.fragment.isEmpty() {
            ref b.write("#");
            ref b.write(self.fragment);
        }
        ref b.take()
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.str()); }

    // queryParam is the first value of a query parameter, decoded.
    fn queryParam(view self, str name) : str? {
        for p in parseQuery(self.query) {
            if p.name == name { return p.value; }
        }
        null
    }

    // resolve resolves a reference (a redirect's Location) against this
    // URL: absolute ("https://x/"), scheme-relative ("//x/"),
    // absolute-path ("/a") or relative ("b", "../c", "?q").
    fn resolve(view self, str r) : Url ! HttpError {
        if r.contains("://") { return parseUrl(r); }
        if r.startsWith("//") { return parseUrl("{self.scheme}:{r}"); }
        var u = Url { scheme: self.scheme, user: self.user, host: self.host, port: self.port, path: self.path, query: self.query };
        var rest = r;
        let hash = rest.find("#");
        if hash != null {
            u.fragment = rest.sub(hash + 1, rest.len);
            rest = rest.sub(0, hash);
        }
        if rest.isEmpty() { return u; }
        var path = rest;
        var query = "";
        let qm = rest.find("?");
        if qm != null {
            path = rest.sub(0, qm);
            query = rest.sub(qm + 1, rest.len);
        }
        if path.isEmpty() {
            u.query = query;
            return u;
        }
        if !path.startsWith("/") {
            let slash = self.path.rfind("/");
            let dir = slash == null ? "/" : self.path.sub(0, slash + 1);
            path = "{dir}{path}";
        }
        u.path = removeDots(path);
        u.query = query;
        u
    }
}

// removeDots drops "." and ".." segments (RFC 3986 5.2.4).
fn removeDots(str path) : str {
    if !path.contains(".") { return path; }
    var out = List<str>();
    let segs = path.split("/");
    for i, s in segs {
        if i == 0 { continue; }
        if s == "." || s == ".." {
            if s == ".." { ref out.pop(); }
            if i == segs.len - 1 { ref out.push(""); }
            continue;
        }
        ref out.push(s);
    }
    "/{out.join("/")}"
}

// ---------------------------------------------------------------- headers

struct Header {
    str name;
    str value;
}

// Headers is an ordered list of header fields; names compare without case.
struct Headers {
    List<Header> list = [];
}

impl Headers {
    fn new() : Headers { Headers { list: List<Header>() } }

    // get is the first value of the field, or null.
    fn get(view self, str name) : str? {
        for h in self.list {
            if eqFold(h.name, name) { return h.value; }
        }
        null
    }

    // values lists every value of the field, in order.
    fn values(view self, str name) : List<str> {
        var out = List<str>();
        for h in self.list {
            if eqFold(h.name, name) { ref out.push(h.value); }
        }
        out
    }

    fn has(view self, str name) : bool { self.get(name) != null }

    // set replaces every value of the field with one.
    fn set(ref self, str name, str value) {
        ref self.remove(name);
        ref self.list.push(Header { name: name, value: value });
    }

    // add appends a value, keeping the others.
    fn add(ref self, str name, str value) { ref self.list.push(Header { name: name, value: value }); }

    fn remove(ref self, str name) {
        var i = 0;
        while i < self.list.len {
            if eqFold(self.list[i].name, name) { ref self.list.remove(i); } else { i += 1; }
        }
    }

    fn len(view self) : int { self.list.len }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(123);
        for i, h in self.list {
            if i > 0 { ref b.write(", "); }
            ref b.write("{h.name}: {h.value}");
        }
        ref b.writeByte(125);
    }
}

// hasToken reports whether a comma-separated header value (Connection,
// Transfer-Encoding) lists token.
fn hasToken(str? value, str token) : bool {
    if value == null { return false; }
    for t in value.split(",") {
        if eqFold(t.trim(), token) { return true; }
    }
    false
}

// ---------------------------------------------------------------- messages

// Request is what the client sends, and what a server handler receives.
struct Request {
    str method = "GET";
    str url = "";                   // client: the absolute URL; server: the target as sent
    Headers headers = Headers.new();
    str body = "";
    // client options
    Duration timeout = 30.s;        // connecting, and each wait for the server
    int maxRedirects = 10;          // 0: return redirects instead of following them
    tls.Options tlsOptions = {};    // for https (its timeout comes from timeout)
    str proxy = "";                 // an HTTP proxy, "http://host:port"; "" for none
    // filled in by the server
    str path = "";                  // the decoded path, "/users/7"
    str query = "";                 // the raw query, after "?"
    str remote = "";                // the client's address
    str version = "";               // "HTTP/1.1"
    List<Header> params = [];       // route parameters: ":id" segments, and "*"
}

impl Request {
    fn header(view self, str name) : str? { self.headers.get(name) }

    // param is a route parameter: "id" for a route "/users/:id", "*" for the
    // rest of the path matched by a trailing "*".
    fn param(view self, str name) : str? {
        for p in self.params {
            if p.name == name { return p.value; }
        }
        null
    }

    // queryParam is the first value of a query parameter, decoded.
    fn queryParam(view self, str name) : str? {
        for p in parseQuery(self.query) {
            if p.name == name { return p.value; }
        }
        null
    }

    // form decodes an application/x-www-form-urlencoded body.
    fn form(view self) : List<Header> { parseQuery(self.body) }

    fn bodyBytes(view self) : List<u8> { self.body.bytes() }
}

// Response is what the client receives, and what a server handler returns.
struct Response {
    int status = 200;
    str body = "";
    List<str> headers = [];         // raw "Name: value" lines: as received, or extra lines to send
    str reason = "";                // the status line's text ("OK"); a default when sending
    Headers fields = Headers.new(); // the header fields, parsed
    str url = "";                   // client: the final URL, after redirects
}

impl Response {
    // new is a response with a body and, if given, its Content-Type.
    fn new(int status, str body = "", str contentType = "") : Response {
        var r = Response { status: status, body: body };
        if !contentType.isEmpty() { ref r.fields.set("Content-Type", contentType); }
        r
    }

    fn text(int status, str body) : Response { Response.new(status, body, "text/plain; charset=utf-8") }
    fn html(int status, str body) : Response { Response.new(status, body, "text/html; charset=utf-8") }
    fn json(int status, str body) : Response { Response.new(status, body, "application/json") }

    // redirect sends the client to location (302 Found unless given).
    fn redirect(str location, int status = 302) : Response {
        var r = Response.new(status);
        ref r.fields.set("Location", location);
        r
    }

    // withHeader returns the response with one more header field.
    fn withHeader(self, str name, str value) : Response {
        ref self.fields.add(name, value);
        self
    }

    // gzipFor returns the response with its body gzipped when req accepts
    // gzip and the body is long enough (1 KiB) for it to pay.
    fn gzipFor(self, view Request req) : Response {
        ref self.fields.add("Vary", "Accept-Encoding");
        if self.body.len < 1024 || self.fields.has("Content-Encoding") || !acceptsGzip(req.headers.get("Accept-Encoding")) { return self; }
        self.body = bytesToStr(deflate.compress(self.body.bytes(), 6, deflate.Format.Gzip));
        ref self.fields.set("Content-Encoding", "gzip");
        self
    }

    fn header(view self, str name) : str? { self.fields.get(name) }

    // ok reports a 2xx status.
    fn ok(view self) : bool { self.status >= 200 && self.status < 300 }

    fn bodyBytes(view self) : List<u8> { self.body.bytes() }
}

fn statusText(int code) : str {
    match code {
        100 => "Continue",
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        206 => "Partial Content",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        411 => "Length Required",
        413 => "Content Too Large",
        415 => "Unsupported Media Type",
        426 => "Upgrade Required",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        _ => "Status {code}",
    }
}

// ---------------------------------------------------------------- reading messages

const MAX_HEADER_LINE = 65536;
const MAX_HEADERS = 200;

// readHeaders reads header lines up to the empty line, unfolding
// continuation lines.
async fn readHeaders(net.Stream s, ref Headers h, ref List<str> raw) : void ! net.NetError {
    loop {
        let line = await s.readLine(MAX_HEADER_LINE)?;
        if line.isEmpty() { return; }
        if (line.startsWith(" ") || line.startsWith("\t")) && h.list.len > 0 {
            let last = h.list.len - 1;
            h.list[last].value = "{h.list[last].value} {line.trim()}";
            continue;
        }
        if h.list.len >= MAX_HEADERS { return net.NetError.TooLarge; }
        let colon = line.find(":");
        if colon == null || colon == 0 { continue; }
        ref h.list.push(Header { name: line.sub(0, colon).trim(), value: line.sub(colon + 1, line.len).trim() });
        ref raw.push(line);
    }
}

// readChunked decodes a chunked body (trailer fields are read and dropped).
async fn readChunked(net.Stream s, int limit) : str ! net.NetError {
    var b = StrBuf.new();
    loop {
        let line = await s.readLine(MAX_HEADER_LINE)?;
        var sizeText = line;
        let semi = line.find(";");
        if semi != null { sizeText = line.sub(0, semi); }
        sizeText = sizeText.trim();
        if sizeText.isEmpty() { return net.NetError.Decode; }
        var n = 0;
        var i = 0;
        while i < sizeText.len {
            let d = hexVal(sizeText.byteAt(i));
            if d < 0 || n > 0x7ffffff { return net.NetError.Decode; }
            n = n * 16 + d;
            i += 1;
        }
        if n == 0 {
            var trailers = Headers.new();
            var rawTrailers = List<str>();
            await readHeaders(s, ref trailers, ref rawTrailers)?;
            return ref b.take();
        }
        if b.len() + n > limit { return net.NetError.TooLarge; }
        ref b.write(await s.readExactText(n)?);
        let end = await s.readLine()?;
        if !end.isEmpty() { return net.NetError.Decode; }
    }
}

// readBody reads a message body framed by Transfer-Encoding or
// Content-Length; untilEof reads to the end of the stream otherwise.
// Returns the body and whether the message was delimited (so the
// connection can carry another).
async fn readBody(net.Stream s, view Headers h, bool untilEof, int limit) : (str, bool) ! net.NetError {
    if hasToken(h.get("transfer-encoding"), "chunked") {
        return (await readChunked(s, limit)?, true);
    }
    let cl = h.get("content-length");
    if cl != null {
        let n = cl.parseInt().or(-1);
        if n < 0 { return net.NetError.Decode; }
        if n > limit { return net.NetError.TooLarge; }
        return (await s.readExactText(n)?, true);
    }
    if !untilEof { return ("", true); }
    let all = await s.readText()?;
    if all.len > limit { return net.NetError.TooLarge; }
    (all, false)
}

// ---------------------------------------------------------------- client

struct PoolConn {
    str key;
    net.Stream s;
}

// Client sends requests and keeps connections alive between them (up to
// maxIdle idle connections). Copies share the connections.
struct Client {
    priv Mutex<List<PoolConn>> pool;
    bool keepAlive = true;
    int maxIdle = 8;
}

impl Client {
    fn new() : Client { Client { pool: Mutex<List<PoolConn>>(List<PoolConn>()) } }

    async fn get(view self, str url) : Response ! HttpError { await self.send({ url: url }) }
    async fn head(view self, str url) : Response ! HttpError { await self.send({ method: "HEAD", url: url }) }
    async fn delete(view self, str url) : Response ! HttpError { await self.send({ method: "DELETE", url: url }) }

    async fn post(view self, str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
        await self.send(withBody("POST", url, body, contentType))
    }

    async fn put(view self, str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
        await self.send(withBody("PUT", url, body, contentType))
    }

    async fn patch(view self, str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
        await self.send(withBody("PATCH", url, body, contentType))
    }

    // send performs a request, following redirects.
    async fn send(view self, Request req) : Response ! HttpError {
        var cur = req;
        var u = parseUrl(req.url)?;
        var hops = 0;
        loop {
            var resp = await self.roundTrip(cur, u)?;
            let loc = resp.fields.get("location");
            let st = resp.status;
            let redirect = st == 301 || st == 302 || st == 303 || st == 307 || st == 308;
            if !redirect || loc == null || cur.maxRedirects <= 0 {
                resp.url = u.str();
                return resp;
            }
            if hops >= cur.maxRedirects { return HttpError.TooManyRedirects(u.str()); }
            hops += 1;
            let next = u.resolve(loc)?;
            if (st == 301 || st == 302 || st == 303) && cur.method != "HEAD" && (st == 303 || cur.method == "POST") {
                cur.method = "GET";
                cur.body = "";
                ref cur.headers.remove("Content-Type");
                ref cur.headers.remove("Content-Length");
            }
            if next.host != u.host || next.port != u.port || next.scheme != u.scheme {
                ref cur.headers.remove("Authorization");
                ref cur.headers.remove("Cookie");
            }
            u = next;
        }
    }

    // close closes the idle connections.
    fn close(view self) {
        self.pool.lock((ref List<PoolConn> l) => {
            for c in l { c.s.close(); }
            ref l.clear();
        });
    }

    priv fn takeIdle(view self, str key) : net.Stream? {
        let found = Mutex<net.Stream?>(null);
        self.pool.lock((ref List<PoolConn> l) => {
            var i = l.len - 1;
            while i >= 0 {
                if l[i].key == key {
                    let c = ref l.remove(i);
                    found.set(c.s);
                    return;
                }
                i -= 1;
            }
        });
        found.get()
    }

    priv fn putIdle(view self, str key, net.Stream s) {
        let max = self.maxIdle;
        self.pool.lock((ref List<PoolConn> l) => {
            if l.len >= max {
                let old = ref l.remove(0);
                old.s.close();
            }
            ref l.push(PoolConn { key: key, s: s });
        });
    }

    // dial opens a connection for u: through the proxy if there is one,
    // with TLS for https and wss.
    priv async fn dial(view self, view Request req, view Url u) : net.Stream ! HttpError { await dialUrl(req, u) }

    priv async fn roundTrip(view self, view Request req, view Url u) : Response ! HttpError {
        if u.scheme != "http" && u.scheme != "https" { return HttpError.Unsupported("{u.scheme}: URLs"); }
        let key = "{u.scheme}://{u.hostPort()}";
        loop {
            let idle = self.takeIdle(key);
            let reused = idle != null;
            let s = idle ?? await self.dial(req, u)?;
            s.setTimeout(req.timeout);
            let viaProxy = !req.proxy.isEmpty() && u.scheme == "http";
            let head = requestHead(req, u, viaProxy, self.keepAlive);
            if (await s.writeText(head)).isErr() {
                s.close();
                if reused { continue; }
                return HttpError.Io;
            }
            // a server may answer (413, say) and close before taking the
            // whole body: read its answer even when sending the body fails
            let bodyFailed = !req.body.isEmpty() && (await s.writeText(req.body)).isErr();
            match await readResponse(s, req.method == "HEAD") {
                Ok(rk) => {
                    let (got, reusable) = rk;
                    if reusable && !bodyFailed && self.keepAlive { self.putIdle(key, s); } else { s.close(); }
                    var resp = got;
                    if !req.headers.has("Accept-Encoding") { gunzipBody(ref resp)?; }
                    return resp;
                },
                Err(e) => {
                    s.close();
                    // a kept-alive connection the server closed meanwhile: retry on a new one
                    if reused { continue; }
                    if bodyFailed { return HttpError.Io; }
                    return match e {
                        Timeout => HttpError.Timeout,
                        Cancelled => HttpError.Cancelled,
                        Tls(m) => HttpError.Tls(m),
                        Closed => HttpError.Io,
                        Io(m) => HttpError.Io,
                        _ => HttpError.BadResponse,
                    };
                },
            }
        }
    }
}

// dialUrl connects to u's host: through req.proxy if there is one, with
// TLS for https and wss.
async fn dialUrl(view Request req, view Url u) : net.Stream ! HttpError {
    let secure = u.scheme == "https" || u.scheme == "wss";
    let addr = u.hostPort();
    var opts = req.tlsOptions;
    opts.timeout = req.timeout;
    if req.proxy.isEmpty() {
        if secure {
            return match await net.tls.connect(addr, opts) {
                Ok(s) => s,
                Err(e) => fromNet(e, addr),
            };
        }
        return match await net.tcpConnect(addr, req.timeout) {
            Ok(s) => s,
            Err(e) => fromNet(e, addr),
        };
    }
    let p = parseUrl(req.proxy)?;
    if p.scheme != "http" { return HttpError.Unsupported("{p.scheme} proxies"); }
    let s = match await net.tcpConnect(p.hostPort(), req.timeout) {
        Ok(c) => c,
        Err(e) => { return fromNet(e, p.hostPort()); },
    };
    if !secure && u.scheme != "ws" { return s; }
    s.setTimeout(req.timeout);
    match await tunnel(s, addr) {
        Ok(v) => {},
        Err(e) => { return fromNet(e, addr); },
    }
    if !secure { return s; }
    match await tls.client(s, u.host, opts) {
        Ok(t) => t,
        Err(e) => fromNet(e, addr),
    }
}

// tunnel asks an HTTP proxy to CONNECT to addr.
async fn tunnel(net.Stream s, str addr) : void ! net.NetError {
    await s.writeText("CONNECT {addr} HTTP/1.1\r\nHost: {addr}\r\n\r\n")?;
    let line = await s.readLine(MAX_HEADER_LINE)?;
    var h = Headers.new();
    var raw = List<str>();
    await readHeaders(s, ref h, ref raw)?;
    let parts = line.split(" ");
    if parts.len < 2 || !parts[1].startsWith("2") { return net.NetError.Refused("{addr} (proxy: {line})"); }
}

fn withBody(str method, str url, str body, str contentType) : Request {
    var r = Request { method: method, url: url, body: body };
    ref r.headers.set("Content-Type", contentType);
    r
}

// basicAuth is an Authorization header value for user and password.
fn basicAuth(str user, str password) : str { "Basic {base64.encode("{user}:{password}".bytes())}" }

// requestHead is the request line and header block.
fn requestHead(view Request req, view Url u, bool absolute, bool keepAlive) : str {
    var b = StrBuf.new();
    let target = absolute ? "{u.scheme}://{u.authority()}{u.target()}" : u.target();
    ref b.write("{req.method} {target} HTTP/1.1\r\n");
    if !req.headers.has("Host") { ref b.write("Host: {u.authority()}\r\n"); }
    if !req.headers.has("User-Agent") { ref b.write("User-Agent: bismuth\r\n"); }
    // gzip unless the caller chose encodings; roundTrip decodes it
    if !req.headers.has("Accept-Encoding") { ref b.write("Accept-Encoding: gzip\r\n"); }
    if !u.user.isEmpty() && !req.headers.has("Authorization") {
        let colon = u.user.find(":");
        let name = colon == null ? urlDecode(u.user) : urlDecode(u.user.sub(0, colon));
        let pass = colon == null ? "" : urlDecode(u.user.sub(colon + 1, u.user.len));
        ref b.write("Authorization: {basicAuth(name, pass)}\r\n");
    }
    for h in req.headers.list {
        if eqFold(h.name, "Content-Length") || eqFold(h.name, "Connection") { continue; }
        ref b.write("{h.name}: {h.value}\r\n");
    }
    let m = req.method;
    if !req.body.isEmpty() || m == "POST" || m == "PUT" || m == "PATCH" {
        ref b.write("Content-Length: {req.body.len}\r\n");
    }
    if !keepAlive { ref b.write("Connection: close\r\n"); }
    ref b.write("\r\n");
    ref b.take()
}

// acceptsGzip reports whether an Accept-Encoding value takes gzip (not
// with q=0).
fn acceptsGzip(str? value) : bool {
    if value == null { return false; }
    for t in value.split(",") {
        let parts = t.split(";");
        let name = parts[0].trim();
        if !eqFold(name, "gzip") && !eqFold(name, "x-gzip") { continue; }
        for k in 1..parts.len {
            let p = parts[k].trim();
            if p.startsWith("q=") && p.sub(2, p.len).trim().parseFloat().or(1.0) == 0.0 { return false; }
        }
        return true;
    }
    false
}

fn bytesToStr(view List<u8> b) : str unsafe { strFromBytes(b.asSlice().data(), b.len) }

// gunzipBody decodes a body the server gzipped (or zlib-wrapped, as
// "deflate"), as the client asked for, and drops the encoding's fields.
fn gunzipBody(ref Response r) : void ! HttpError {
    let enc = r.fields.get("Content-Encoding");
    if enc == null { return; }
    let e = enc.trim();
    var format = deflate.Format.Gzip;
    if eqFold(e, "deflate") {
        format = deflate.Format.Zlib;
    } else if !eqFold(e, "gzip") && !eqFold(e, "x-gzip") {
        return;
    }
    match deflate.decompress(r.body.bytes(), format) {
        Ok(b) => { r.body = bytesToStr(b); },
        Err(err) => { return HttpError.BadResponse; },
    }
    ref r.fields.remove("Content-Encoding");
    ref r.fields.remove("Content-Length");
}

// readResponse reads one response; the flag says whether the connection
// may carry another request.
async fn readResponse(net.Stream s, bool isHead) : (Response, bool) ! net.NetError {
    loop {
        let line = await s.readLine(MAX_HEADER_LINE)?;
        if !line.startsWith("HTTP/") { return net.NetError.Decode; }
        let sp = line.find(" ");
        if sp == null { return net.NetError.Decode; }
        let version = line.sub(0, sp);
        let rest = line.sub(sp + 1, line.len);
        let sp2 = rest.find(" ");
        let codeText = sp2 == null ? rest : rest.sub(0, sp2);
        let reason = sp2 == null ? "" : rest.sub(sp2 + 1, rest.len);
        let status = codeText.parseInt().or(-1);
        if status < 100 || status > 999 { return net.NetError.Decode; }
        var resp = Response { status: status, reason: reason };
        await readHeaders(s, ref resp.fields, ref resp.headers)?;
        if status >= 100 && status < 200 && status != 101 { continue; } // 100 Continue and the like
        let noBody = isHead || status < 200 || status == 204 || status == 304;
        var delimited = true;
        if !noBody {
            let (body, d) = await readBody(s, resp.fields, true, 1073741824)?;
            resp.body = body;
            delimited = d;
        }
        let conn = resp.fields.get("connection");
        var keep = version == "HTTP/1.1" ? !hasToken(conn, "close") : hasToken(conn, "keep-alive");
        if status == 101 { keep = false; }
        return (resp, keep && delimited);
    }
}

// One-shot requests, each on its own connection.

fn oneShot() : Client {
    var c = Client.new();
    c.keepAlive = false;
    c
}

// send performs a request on a new connection, following redirects.
async fn send(Request req) : Response ! HttpError { await oneShot().send(req) }

// get fetches a URL with GET.
async fn get(str url) : Response ! HttpError { await oneShot().send({ url: url }) }

async fn head(str url) : Response ! HttpError { await oneShot().send({ method: "HEAD", url: url }) }

async fn delete(str url) : Response ! HttpError { await oneShot().send({ method: "DELETE", url: url }) }

async fn post(str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
    await oneShot().send(withBody("POST", url, body, contentType))
}

async fn put(str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
    await oneShot().send(withBody("PUT", url, body, contentType))
}

async fn patch(str url, str body, str contentType = "application/octet-stream") : Response ! HttpError {
    await oneShot().send(withBody("PATCH", url, body, contentType))
}

// ---------------------------------------------------------------- server

struct Route {
    str method;                     // "GET", ...; "*" for any
    str pattern;                    // "/users/:id", "/static/*"
    fn(Request) : Response handler;
}

struct WsRoute {
    str pattern;
    fn(Request, ws.Socket) handler;
}

// Server routes requests to handlers by method and path. Make one with
// Server.new(), add routes, then listen (or serve on a net.Listener).
struct Server {
    priv List<Route> routes;
    priv List<WsRoute> wsRoutes;
    int maxBodyBytes = 16777216;    // larger request bodies get 413
    int maxConnections = 256;       // connections served at once
    Duration idleTimeout = 30.s;    // a kept-alive connection waits this long for a request
    Duration readTimeout = 30.s;    // for reading a request once it has started
}

impl Server {
    fn new() : Server { Server { routes: List<Route>(), wsRoutes: List<WsRoute>() } }

    // route adds a handler for method ("*": any) and a path pattern:
    // literal segments, ":name" segments (Request.param("name")), and a
    // trailing "*" for the rest of the path (Request.param("*")).
    fn route(ref self, str method, str pattern, fn(Request) : Response handler) {
        ref self.routes.push(Route { method: method.toUpper(), pattern: pattern, handler: handler });
    }

    fn get(ref self, str pattern, fn(Request) : Response handler) { ref self.route("GET", pattern, handler); }
    fn post(ref self, str pattern, fn(Request) : Response handler) { ref self.route("POST", pattern, handler); }
    fn put(ref self, str pattern, fn(Request) : Response handler) { ref self.route("PUT", pattern, handler); }
    fn delete(ref self, str pattern, fn(Request) : Response handler) { ref self.route("DELETE", pattern, handler); }
    fn patch(ref self, str pattern, fn(Request) : Response handler) { ref self.route("PATCH", pattern, handler); }
    fn any(ref self, str pattern, fn(Request) : Response handler) { ref self.route("*", pattern, handler); }

    // websocket accepts WebSocket connections on a path pattern; the
    // handler gets the upgrade request and the socket, and the connection
    // closes when it returns.
    fn websocket(ref self, str pattern, fn(Request, ws.Socket) handler) {
        ref self.wsRoutes.push(WsRoute { pattern: pattern, handler: handler });
    }

    // handle routes one request: 404 when no pattern matches the path, 405
    // (with Allow) when one does but not for this method. HEAD requests use
    // GET routes when there is no HEAD route.
    fn handle(view self, Request req) : Response {
        var allowed = List<str>();
        for pass in 0..2 {
            let want = pass == 0 ? req.method : (req.method == "HEAD" ? "GET" : "");
            if want.isEmpty() { continue; }
            for r in self.routes {
                var params = List<Header>();
                if !matchPath(r.pattern, req.path, ref params) { continue; }
                if r.method == "*" || r.method == want {
                    var q = req;
                    q.params = params;
                    return r.handler(q);
                }
                if pass == 0 && !allowed.contains(r.method) { ref allowed.push(r.method); }
            }
        }
        if allowed.len > 0 {
            return Response.text(405, "method not allowed\n").withHeader("Allow", allowed.join(", "));
        }
        Response.text(404, "not found\n")
    }

    // listen serves on addr (":8080") until the task is cancelled.
    async fn listen(self, str addr) : void ! HttpError {
        let l = match net.tcpListen(addr) {
            Ok(l) => l,
            Err(e) => { return HttpError.Connect(addr); },
        };
        await serveLoop(self, l, null)
    }

    // serve serves connections from l until the task is cancelled.
    async fn serve(self, net.Listener l) : void ! HttpError { await serveLoop(self, l, null) }

    // serveTls serves https: each connection's TLS handshake uses cfg.
    async fn serveTls(self, net.Listener l, tls.ServerConfig cfg) : void ! HttpError { await serveLoop(self, l, cfg) }
}

// serve serves every request on addr with one handler until the task is
// cancelled.
async fn serve(str addr, fn(Request) : Response handler) : void ! HttpError {
    var s = Server.new();
    ref s.any("/*", handler);
    await s.listen(addr)
}

// matchPath matches a path against a route pattern, collecting parameters.
fn matchPath(str pattern, str path, ref List<Header> params) : bool {
    if pattern == path { return true; }
    let ps = pattern.split("/");
    let xs = path.split("/");
    var i = 0;
    while i < ps.len {
        let p = ps[i];
        if p == "*" && i == ps.len - 1 {
            var rest = List<str>();
            var k = i;
            while k < xs.len {
                ref rest.push(xs[k]);
                k += 1;
            }
            ref params.push(Header { name: "*", value: rest.join("/") });
            return true;
        }
        if i >= xs.len { return false; }
        if p.startsWith(":") && p.len > 1 {
            if xs[i].isEmpty() { return false; }
            ref params.push(Header { name: p.sub(1, p.len), value: xs[i] });
        } else if p != xs[i] {
            return false;
        }
        i += 1;
    }
    i == xs.len
}

async fn serveLoop(Server srv, net.Listener l, tls.ServerConfig? cfg) : void ! HttpError {
    var conns = List<Task<void>>();
    loop {
        var i = 0;
        while i < conns.len {
            if conns[i].done() { ref conns.swapRemove(i); } else { i += 1; }
        }
        if conns.len >= srv.maxConnections {
            if !sleep(2.ms) { return; }
            continue;
        }
        match await l.accept(200.ms) {
            Ok(s) => ref conns.push(spawn serveConn(srv, s, cfg)),
            Err(e) => match e {
                Timeout => {},
                Cancelled => { return; },
                Closed => { return HttpError.Io; },
                // a client that went away before accept, or no descriptors
                // left for a moment: keep serving
                _ => { if !sleep(10.ms) { return; } },
            },
        }
    }
}

// serveConn serves the requests of one connection.
async fn serveConn(Server srv, net.Stream raw, tls.ServerConfig? cfg) {
    var s = raw;
    if cfg != null {
        s = match await cfg.accept(raw, srv.readTimeout) {
            Ok(t) => t,
            Err(e) => {
                raw.close();
                return;
            },
        };
    }
    defer s.close();
    let remote = match s.peerAddr() {
        Ok(a) => a.str(),
        Err(e) => "",
    };
    loop {
        // wait for the next request (a kept-alive connection may idle)
        match await s.waitReadable(srv.idleTimeout) {
            Ok(ready) => { if !ready { return; } },
            Err(e) => { return; },
        }
        s.setTimeout(srv.readTimeout);
        var req = match await readRequest(s, srv.maxBodyBytes) {
            Ok(r) => r,
            Err(e) => {
                let resp = match e {
                    Closed => { return; },
                    Cancelled => { return; },
                    Timeout => Response.text(408, "request timeout\n"),
                    TooLarge => Response.text(413, "request too large\n"),
                    _ => Response.text(400, "bad request\n"),
                };
                if (await writeResponse(s, resp, false, true)).isOk() { await lingerClose(s); }
                return;
            },
        };
        req.remote = remote;
        let closeAfter = wantsClose(req);
        if hasToken(req.headers.get("upgrade"), "websocket") {
            for r in srv.wsRoutes {
                var params = List<Header>();
                if matchPath(r.pattern, req.path, ref params) {
                    req.params = params;
                    match await ws.acceptUpgrade(s, req.headers.get("sec-websocket-key")) {
                        Ok(sock) => r.handler(req, sock),
                        Err(e) => {
                            let ignored = await writeResponse(s, Response.text(400, "bad websocket upgrade\n"), false, true);
                        },
                    }
                    return;
                }
            }
        }
        let resp = srv.handle(req);
        if (await writeResponse(s, resp, req.method == "HEAD", closeAfter)).isErr() { return; }
        if closeAfter { return; }
    }
}

// lingerClose ends a connection the server gives up on while the client
// may still be sending: closing with unread input would reset the
// connection and could lose the response, so it shuts down its side and
// reads what is left first (up to 64 MB, while data keeps coming).
async fn lingerClose(net.Stream s) {
    let ignored = s.shutdown(.Write);
    s.setReadTimeout(1.s);
    var buf = List<u8>();
    var total = 0;
    while total < 67108864 {
        ref buf.clear();
        match await s.read(ref buf) {
            Ok(n) => {
                if n == 0 { return; }
                total += n;
            },
            Err(e) => { return; },
        }
    }
}

fn wantsClose(view Request req) : bool {
    let conn = req.headers.get("connection");
    if req.version == "HTTP/1.0" { return !hasToken(conn, "keep-alive"); }
    hasToken(conn, "close")
}

// readRequest reads one request (its body too) from a client.
async fn readRequest(net.Stream s, int maxBody) : Request ! net.NetError {
    var line = await s.readLine(MAX_HEADER_LINE)?;
    while line.isEmpty() { line = await s.readLine(MAX_HEADER_LINE)?; }
    let parts = line.split(" ");
    if parts.len != 3 || !parts[2].startsWith("HTTP/1.") || parts[0].isEmpty() { return net.NetError.Decode; }
    var req = Request { method: parts[0], url: parts[1], version: parts[2] };
    var raw = List<str>();
    await readHeaders(s, ref req.headers, ref raw)?;
    var target = parts[1];
    if target.contains("://") {
        // the absolute form, as sent to proxies
        match parseUrl(target) {
            Ok(u) => { target = u.target(); },
            Err(e) => { return net.NetError.Decode; },
        }
    }
    let qm = target.find("?");
    req.path = urlDecode(qm == null ? target : target.sub(0, qm));
    req.query = qm == null ? "" : target.sub(qm + 1, target.len);
    let te = req.headers.get("transfer-encoding");
    let cl = req.headers.get("content-length");
    if hasToken(req.headers.get("expect"), "100-continue") && (te != null || cl != null) {
        await s.writeText("HTTP/1.1 100 Continue\r\n\r\n")?;
    }
    let (body, d) = await readBody(s, req.headers, false, maxBody)?;
    req.body = body;
    req
}

// writeResponse sends a response; noBody leaves the body out (HEAD) but
// keeps its Content-Length.
async fn writeResponse(net.Stream s, view Response r, bool noBody, bool close) : void ! net.NetError {
    var b = StrBuf.new();
    let reason = r.reason.isEmpty() ? statusText(r.status) : r.reason;
    ref b.write("HTTP/1.1 {r.status} {reason}\r\n");
    for h in r.fields.list {
        if eqFold(h.name, "Content-Length") || eqFold(h.name, "Connection") || eqFold(h.name, "Transfer-Encoding") { continue; }
        ref b.write("{h.name}: {h.value}\r\n");
    }
    for line in r.headers { ref b.write("{line}\r\n"); }
    let bodyless = r.status < 200 || r.status == 204 || r.status == 304;
    if !bodyless {
        if !r.body.isEmpty() && !r.fields.has("Content-Type") { ref b.write("Content-Type: text/plain; charset=utf-8\r\n"); }
        ref b.write("Content-Length: {r.body.len}\r\n");
    }
    if close { ref b.write("Connection: close\r\n"); }
    ref b.write("\r\n");
    if !noBody && !bodyless { ref b.write(r.body); }
    await s.writeText(ref b.take())
}
