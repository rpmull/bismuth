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
// The client follows redirects (Request.maxRedirects, allowRedirect),
// decodes chunked and Content-Length bodies, gzip and deflate, streams
// bodies both ways (http.open, Response.reader, Request.bodyReader,
// Request.upload), and with a Client keeps connections alive. The server (server.bi) reads requests
// with limits, routes them by method and path pattern through middleware,
// nested routers and WebSocket routes, streams responses (Request.stream,
// Request.sse), hands over the raw connection after a 101 or a CONNECT
// (Request.upgrade, Request.tunnel), and serves each connection on its own
// task with keep-alive and pipelining.

import std.encoding.base64;
import std.encoding.json;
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
    TooLarge,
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
        TooLarge => HttpError.TooLarge,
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
    // a body streamed instead of body: the client sends what it reads (with
    // Content-Length when its sendLength is known, else chunked); on a
    // server route that streams the body, the body as it arrives; a
    // request handed to Server.handle may carry one for its handler
    BodyReader? bodyReader = null;
    // client options
    Duration timeout = 30.s;        // connecting, and each wait for the server
    int maxRedirects = 10;          // 0: return redirects instead of following them
    tls.Options tlsOptions = {};    // for https (its timeout comes from timeout)
    str proxy = "";                 // an HTTP proxy, "http://host:port"; "" for none
    Producer upload = {};           // a body written as it is sent (http.producer); body is not sent then
    Duration connectTimeout = 0.s;  // for connecting; 0: timeout
    Duration totalTimeout = 0.s;    // for the whole exchange, checked before each wait; 0: none
    fn(Url, Url) : bool allowRedirect = anyRedirect; // asked (from, to) before each redirect is followed
    int maxResponseBytes = 1073741824; // a larger response body fails with TooLarge (not for http.open)
    str target = "";                // the request target as sent, if not the URL's ("host:443" for CONNECT)
    // filled in by the server
    str path = "";                  // the decoded path, "/users/7" (routes match it)
    str rawPath = "";               // the path as sent, still percent-encoded
    str query = "";                 // the raw query, after "?"
    str remote = "";                // the client's address
    str version = "";               // "HTTP/1.1"
    List<Header> params = [];       // route parameters: ":id" segments, and "*"
    priv ServerConn? conn = null;   // the connection the request came on
}

fn anyRedirect(Url from, Url to) : bool { true }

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

    // queryPairs is the query, decoded into name/value pairs in order.
    fn queryPairs(view self) : List<Header> { parseQuery(self.query) }

    // queryAs decodes the query into a struct: fields by name, values
    // parsed as the field's type (see http.decodeForm).
    fn queryAs<T>(view self) : T ! FormError { decodeForm<T>(self.query) }

    // form decodes an application/x-www-form-urlencoded body.
    fn form(view self) : List<Header> { parseQuery(self.body) }

    // formAs decodes an application/x-www-form-urlencoded body into a struct.
    fn formAs<T>(view self) : T ! FormError { decodeForm<T>(self.body) }

    // readJson decodes a JSON body.
    fn readJson<T>(view self) : T ! json.JsonError { json.decode<T>(self.body) }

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
    bool written = false;           // server: the handler sent it itself (Request.stream, sse, upgrade, tunnel)
    // a body streamed instead of body: client, the body still on the
    // connection (http.open); server, a handler's response body, sent as
    // it is read (with Content-Length when its sendLength is known, else
    // chunked)
    BodyReader? bodyReader = null;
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

    // jsonOf is a JSON response with value encoded (std.encoding.json).
    fn jsonOf<T>(int status, view T value) : Response { Response.new(status, json.encode(value), "application/json") }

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

    // withReader returns the response with its body streamed from r (see
    // bodyReader) instead of body.
    fn withReader(self, BodyReader r) : Response {
        self.body = "";
        self.bodyReader = r;
        self
    }

    // gzipFor returns the response with its body gzipped when req accepts
    // gzip and the body is long enough (1 KiB) for it to pay (a streamed
    // body is left as it is).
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

    // reader reads the body as it arrives (after http.open or Client.open),
    // or the streamed body a handler gave it (bodyReader); for a body
    // already read, it reads that.
    fn reader(view self) : BodyReader {
        let r = self.bodyReader;
        if r != null { return r; }
        memoryBody(self.body)
    }

    // readJson decodes a JSON body (read whole first, after http.open).
    async fn readJson<T>(view self) : T ! HttpError {
        let r = self.bodyReader;
        var text = self.body;
        if r != null { text = await r.readText()?; }
        match json.decode<T>(text) {
            Ok(v) => v,
            Err(e) => HttpError.BadResponse,
        }
    }
}

fn statusText(int code) : str {
    match code {
        100 => "Continue",
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        205 => "Reset Content",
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
        413 => "Payload Too Large",
        414 => "URI Too Long",
        415 => "Unsupported Media Type",
        416 => "Range Not Satisfiable",
        417 => "Expectation Failed",
        422 => "Unprocessable Entity",
        426 => "Upgrade Required",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        505 => "HTTP Version Not Supported",
        507 => "Insufficient Storage",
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

// readResponseHead reads a response's status line and header fields,
// skipping interim 1xx responses (but not 101); the flag is whether the
// response came as HTTP/1.1 (so keeps the connection by default).
async fn readResponseHead(net.Stream s) : (Response, bool) ! net.NetError {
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
        if codeText.len != 3 || status < 100 || status > 999 { return net.NetError.Decode; }
        var resp = Response { status: status, reason: reason };
        await readHeaders(s, ref resp.fields, ref resp.headers)?;
        if status >= 100 && status < 200 && status != 101 { continue; } // 100 Continue and the like
        return (resp, version == "HTTP/1.1");
    }
}

// keepsAlive reports whether a response leaves the connection open.
fn keepsAlive(view Response r, bool http11) : bool {
    let conn = r.fields.get("connection");
    http11 ? !hasToken(conn, "close") : hasToken(conn, "keep-alive")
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

// Upgraded is the answer to Client.upgrade: the response, and for a 101
// (or a 2xx to CONNECT) the connection, now the caller's to use both ways.
struct Upgraded {
    Response response;
    net.Stream stream;
}

impl Upgraded {
    // ok reports that the server switched protocols (101, or 2xx to CONNECT).
    fn ok(view self) : bool { !self.stream.isClosed() }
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

    // postJson posts value as JSON (std.encoding.json).
    async fn postJson<T>(view self, str url, view T value) : Response ! HttpError {
        await self.send(withBody("POST", url, json.encode(value), "application/json"))
    }

    // getJson fetches url and decodes its JSON body (a non-2xx status is
    // HttpError.BadResponse).
    async fn getJson<T>(view self, str url) : T ! HttpError {
        var req = Request { url: url };
        ref req.headers.set("Accept", "application/json");
        let r = await self.send(req)?;
        if !r.ok() { return HttpError.BadResponse; }
        await r.readJson<T>()
    }

    // send performs a request, following redirects, and reads the whole
    // response body.
    async fn send(view self, Request req) : Response ! HttpError { await self.exchange(req, false) }

    // open performs a request, following redirects, and returns once the
    // response's head has arrived: read its body with resp.reader(), as it
    // comes. The connection is kept for another request once the body has
    // been read to its end.
    async fn open(view self, Request req) : Response ! HttpError { await self.exchange(req, true) }

    // upgrade sends a request that switches protocols (Upgrade, or the
    // CONNECT method with Request.target) and returns the connection after
    // a 101 (or a 2xx to CONNECT), for the caller to use both ways.
    async fn upgrade(view self, Request req) : Upgraded ! HttpError {
        let u = parseUrl(req.url)?;
        let deadline = req.totalTimeout.nanos > 0 ? core.nowNanos() + req.totalTimeout.nanos : 0;
        let s = await self.dial(req, u, deadline)?;
        s.setTimeout(req.timeout);
        let viaProxy = !req.proxy.isEmpty() && u.scheme == "http";
        let head = requestHead(req, u, viaProxy, true);
        if (await s.writeText(head)).isErr() {
            s.close();
            return HttpError.Io;
        }
        if !req.body.isEmpty() && (await s.writeText(req.body)).isErr() {
            s.close();
            return HttpError.Io;
        }
        let (resp, h11) = match await readResponseHead(s) {
            Ok(x) => x,
            Err(e) => {
                s.close();
                return httpErr(e);
            },
        };
        var r = resp;
        r.url = u.str();
        if r.status == 101 || (req.method == "CONNECT" && r.ok()) {
            s.setTimeout(0.s);
            return Upgraded { response: r, stream: s };
        }
        // no switch: read the answer's body, then the connection is done
        match framing(r.fields, true) {
            Ok(fr) => {
                let (mode, length) = fr;
                let body = bodyAlloc(bodyState(s, mode, length));
                r.body = (await body.readText()).or("");
            },
            Err(e) => {},
        }
        s.close();
        Upgraded { response: r, stream: s }
    }

    // close closes the idle connections.
    fn close(view self) {
        self.pool.lock((ref List<PoolConn> l) => {
            for c in l { c.s.close(); }
            ref l.clear();
        });
    }

    priv async fn exchange(view self, Request req, bool stream) : Response ! HttpError {
        let deadline = req.totalTimeout.nanos > 0 ? core.nowNanos() + req.totalTimeout.nanos : 0;
        var cur = req;
        var u = parseUrl(req.url)?;
        var hops = 0;
        loop {
            var resp = await self.roundTrip(cur, u, deadline)?;
            let loc = resp.fields.get("location");
            let st = resp.status;
            let redirect = st == 301 || st == 302 || st == 303 || st == 307 || st == 308;
            var follow = redirect && loc != null && cur.maxRedirects > 0;
            // a streamed upload cannot be sent again for 307 and 308
            let streamedUp = cur.upload.on || cur.bodyReader != null;
            if follow && streamedUp && (st == 307 || st == 308) { follow = false; }
            var next = u;
            if follow {
                if hops >= cur.maxRedirects {
                    resp.reader().close();
                    return HttpError.TooManyRedirects(u.str());
                }
                next = u.resolve(loc ?? "")?;
                if !cur.allowRedirect(u, next) { follow = false; }
            }
            if !follow {
                resp.url = u.str();
                if stream { return resp; }
                let body = resp.reader();
                match await readLimited(body, cur.maxResponseBytes) {
                    Ok(text) => { resp.body = text; },
                    Err(e) => {
                        body.close();
                        return e;
                    },
                }
                resp.bodyReader = null;
                return resp;
            }
            // drop the redirect's body: read a short one so the connection
            // can be kept, else close it
            let rb = resp.reader();
            if !await rb.discard(65536) { rb.close(); }
            hops += 1;
            if (st == 301 || st == 302 || st == 303) && cur.method != "HEAD" && (st == 303 || cur.method == "POST") {
                cur.method = "GET";
                cur.body = "";
                cur.upload = Producer {};
                let src = cur.bodyReader;
                if src != null { src.close(); }
                cur.bodyReader = null;
                ref cur.headers.remove("Content-Type");
                ref cur.headers.remove("Content-Length");
            }
            if next.host != u.host || next.port != u.port || next.scheme != u.scheme {
                ref cur.headers.remove("Authorization");
                ref cur.headers.remove("Cookie");
                ref cur.headers.remove("Proxy-Authorization");
            }
            u = next;
        }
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
    // with TLS for https and wss, within the connect timeout.
    priv async fn dial(view self, view Request req, view Url u, int deadline) : net.Stream ! HttpError {
        var r = req;
        var t = req.connectTimeout.nanos > 0 ? req.connectTimeout : req.timeout;
        if deadline > 0 {
            let left = deadline - core.nowNanos();
            if left <= 0 { return HttpError.Timeout; }
            if t.nanos <= 0 || t.nanos > left { t = Duration { nanos: left }; }
        }
        r.timeout = t;
        await dialUrl(r, u)
    }

    // roundTrip sends one request and reads the response's head; its body
    // is left on the connection, behind resp.reader().
    priv async fn roundTrip(view self, view Request req, view Url u, int deadline) : Response ! HttpError {
        if u.scheme != "http" && u.scheme != "https" { return HttpError.Unsupported("{u.scheme}: URLs"); }
        let key = "{u.scheme}://{u.hostPort()}";
        loop {
            let idle = self.takeIdle(key);
            let reused = idle != null;
            let s = idle ?? await self.dial(req, u, deadline)?;
            s.setTimeout(phaseTimeout(req.timeout, deadline)?);
            let viaProxy = !req.proxy.isEmpty() && u.scheme == "http";
            let head = requestHead(req, u, viaProxy, self.keepAlive);
            if (await s.writeText(head)).isErr() {
                s.close();
                if reused { continue; }
                return HttpError.Io;
            }
            // with Expect: 100-continue the body waits for the server's
            // go-ahead (or a second), and is not sent at all if the server
            // answers first
            let src = req.bodyReader;
            let sendBody = !req.body.isEmpty() || req.upload.on || src != null;
            if sendBody && hasToken(req.headers.get("expect"), "100-continue") {
                match await s.waitReadable(1.s) {
                    Ok(ready) => {
                        if ready {
                            let peek = await s.readLine(MAX_HEADER_LINE);
                            match peek {
                                Ok(line) => {
                                    if line.startsWith("HTTP/1.1 100") || line.startsWith("HTTP/1.0 100") {
                                        var hs = Headers.new();
                                        var raw = List<str>();
                                        if (await readHeaders(s, ref hs, ref raw)).isErr() {
                                            s.close();
                                            return HttpError.BadResponse;
                                        }
                                    } else {
                                        // a final answer: read it with its first line already taken
                                        return await self.finishEarly(s, line, req, key, deadline);
                                    }
                                },
                                Err(e) => {
                                    s.close();
                                    if reused { continue; }
                                    return httpErr(e);
                                },
                            }
                        }
                    },
                    Err(e) => {
                        s.close();
                        return httpErr(e);
                    },
                }
            }
            // a server may answer (413, say) and close before taking the
            // whole body: read its answer even when sending the body fails
            var bodyFailed = false;
            if sendBody {
                if src != null {
                    let n = src.sendLength();
                    let w = writerNew(s, n >= 0 ? W_LENGTH : W_CHUNKED, n);
                    match await copyBody(src, w) {
                        Ok(done) => { bodyFailed = !done; },
                        Err(e) => {
                            s.close();
                            return e;
                        },
                    }
                } else if req.upload.on {
                    let w = writerNew(s, req.upload.length >= 0 ? W_LENGTH : W_CHUNKED, req.upload.length);
                    match req.upload.write(w) {
                        Ok(v) => { bodyFailed = (await w.finish()).isErr(); },
                        Err(e) => {
                            s.close();
                            return e;
                        },
                    }
                } else {
                    bodyFailed = (await s.writeText(req.body)).isErr();
                }
            }
            match await readResponseHead(s) {
                Ok(rk) => {
                    let (got, h11) = rk;
                    return self.withBody(s, got, h11 && !bodyFailed, req, key, deadline);
                },
                Err(e) => {
                    s.close();
                    // a kept-alive connection the server closed meanwhile: retry on a new one
                    if reused && !req.upload.on && (src == null || !src.started()) { continue; }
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

    // finishEarly reads a response whose status line came while the
    // request body was held back; the connection is not kept, as the
    // server expected a body.
    priv async fn finishEarly(view self, net.Stream s, str first, view Request req, str key, int deadline) : Response ! HttpError {
        let sp = first.find(" ");
        let code = sp == null ? -1 : first.sub(sp + 1, first.len).split(" ")[0].parseInt().or(-1);
        if code < 100 || code > 999 {
            s.close();
            return HttpError.BadResponse;
        }
        var resp = Response { status: code };
        let rest = first.sub(sp ?? 0, first.len).trim();
        let sp2 = rest.find(" ");
        resp.reason = sp2 == null ? "" : rest.sub(sp2 + 1, rest.len);
        match await readHeaders(s, ref resp.fields, ref resp.headers) {
            Ok(v) => {},
            Err(e) => {
                s.close();
                return HttpError.BadResponse;
            },
        }
        self.withBody(s, resp, false, req, key, deadline)
    }

    // withBody attaches the body reader for resp, framed by its fields.
    priv fn withBody(view self, net.Stream s, Response resp, bool reusable, view Request req, str key, int deadline) : Response ! HttpError {
        var r = resp;
        let noBody = req.method == "HEAD" || r.status < 200 || r.status == 204 || r.status == 304;
        var mode = MODE_DONE;
        var length = 0;
        if !noBody {
            match framing(r.fields, true) {
                Ok(fr) => {
                    let (m, n) = fr;
                    mode = m;
                    length = n;
                },
                Err(e) => {
                    s.close();
                    return HttpError.BadResponse;
                },
            }
        }
        var st = bodyState(s, mode, length);
        st.pooled = true;
        st.client = self;
        st.key = key;
        st.reusable = reusable && keepsAlive(r, true) && r.status != 101 && mode != MODE_EOF;
        st.deadline = deadline;
        st.timeout = req.timeout;
        if !req.headers.has("Accept-Encoding") && mode != MODE_DONE {
            let enc = (r.fields.get("Content-Encoding") ?? "").trim();
            var fmt = -1;
            if eqFold(enc, "gzip") || eqFold(enc, "x-gzip") { fmt = 0; }
            if eqFold(enc, "deflate") { fmt = 1; }
            if fmt >= 0 {
                st.inflating = true;
                st.inf = deflate.Inflater.new(fmt == 0 ? deflate.Format.Gzip : deflate.Format.Zlib);
                ref r.fields.remove("Content-Encoding");
                ref r.fields.remove("Content-Length");
            }
        }
        if mode == MODE_DONE {
            st.finished = true;
            if st.reusable && self.keepAlive { self.putIdle(key, s); } else { s.close(); }
        }
        r.bodyReader = bodyAlloc(st);
        r
    }
}

// phaseTimeout is the timeout for the next wait: the request's, cut to
// what is left before the deadline.
fn phaseTimeout(Duration t, int deadline) : Duration ! HttpError {
    if deadline == 0 { return t; }
    let left = deadline - core.nowNanos();
    if left <= 0 { return HttpError.Timeout; }
    if t.nanos <= 0 || t.nanos > left { return Duration { nanos: left }; }
    t
}

// readLimited reads a whole body as text, failing past limit bytes.
async fn readLimited(BodyReader body, int limit) : str ! HttpError unsafe {
    var out = StrBuf.new();
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = await body.read(ref buf, READ_CHUNK)?;
        if n == 0 { return ref out.take(); }
        if out.len() + n > limit { return HttpError.TooLarge; }
        ref out.writeBytes(buf.asSlice().data(), n);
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

// cleanValue keeps a header value on one line: CR and LF would let a
// value add fields of its own (header injection), so they become spaces.
fn cleanValue(str v) : str {
    if !v.contains("\r") && !v.contains("\n") { return v; }
    v.replace("\r", " ").replace("\n", " ")
}

// validName reports whether s is a header field name (an RFC 9110 token).
fn validName(view str s) : bool {
    if s.isEmpty() { return false; }
    var i = 0;
    while i < s.len {
        let c = s.byteAt(i);
        let ok = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 33 || (c >= 35 && c <= 39) || c == 42 || c == 43 || c == 45 || c == 46 || c == 94 || c == 95 || c == 96 || c == 124 || c == 126;
        if !ok { return false; }
        i += 1;
    }
    true
}

// requestHead is the request line and header block.
fn requestHead(view Request req, view Url u, bool absolute, bool keepAlive) : str {
    var b = StrBuf.new();
    var target = absolute ? "{u.scheme}://{u.authority()}{u.target()}" : u.target();
    if !req.target.isEmpty() { target = req.target; }
    ref b.write("{req.method} {cleanValue(target).replace(" ", "%20")} HTTP/1.1\r\n");
    if !req.headers.has("Host") { ref b.write("Host: {u.authority()}\r\n"); }
    if !req.headers.has("User-Agent") { ref b.write("User-Agent: bismuth\r\n"); }
    // gzip unless the caller chose encodings; the response reader decodes it
    if !req.headers.has("Accept-Encoding") { ref b.write("Accept-Encoding: gzip\r\n"); }
    if !u.user.isEmpty() && !req.headers.has("Authorization") {
        let colon = u.user.find(":");
        let name = colon == null ? urlDecode(u.user) : urlDecode(u.user.sub(0, colon));
        let pass = colon == null ? "" : urlDecode(u.user.sub(colon + 1, u.user.len));
        ref b.write("Authorization: {basicAuth(name, pass)}\r\n");
    }
    for h in req.headers.list {
        if !validName(h.name) || eqFold(h.name, "Content-Length") || eqFold(h.name, "Transfer-Encoding") { continue; }
        if eqFold(h.name, "Connection") && !hasToken(h.value, "upgrade") { continue; }
        ref b.write("{h.name}: {cleanValue(h.value)}\r\n");
    }
    let m = req.method;
    let src = req.bodyReader;
    if src != null {
        let n = src.sendLength();
        if n >= 0 {
            ref b.write("Content-Length: {n}\r\n");
        } else {
            ref b.write("Transfer-Encoding: chunked\r\n");
        }
    } else if req.upload.on {
        if req.upload.length >= 0 {
            ref b.write("Content-Length: {req.upload.length}\r\n");
        } else {
            ref b.write("Transfer-Encoding: chunked\r\n");
        }
    } else if !req.body.isEmpty() || m == "POST" || m == "PUT" || m == "PATCH" {
        ref b.write("Content-Length: {req.body.len}\r\n");
    }
    if !keepAlive && !req.headers.has("Connection") { ref b.write("Connection: close\r\n"); }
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

// readResponse reads one response, body included; the flag says whether
// the connection may carry another request.
async fn readResponse(net.Stream s, bool isHead) : (Response, bool) ! net.NetError {
    let (head, h11) = await readResponseHead(s)?;
    var resp = head;
    let status = resp.status;
    let noBody = isHead || status < 200 || status == 204 || status == 304;
    var delimited = true;
    if !noBody {
        let (body, d) = await readBody(s, resp.fields, true, 1073741824)?;
        resp.body = body;
        delimited = d;
    }
    var keep = keepsAlive(resp, h11);
    if status == 101 { keep = false; }
    (resp, keep && delimited)
}

// One-shot requests, each on its own connection.

fn oneShot() : Client {
    var c = Client.new();
    c.keepAlive = false;
    c
}

// send performs a request on a new connection, following redirects.
async fn send(Request req) : Response ! HttpError { await oneShot().send(req) }

// open performs a request on a new connection and returns once the
// response's head has arrived; its body is read with resp.reader().
async fn open(Request req) : Response ! HttpError { await oneShot().open(req) }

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

// postJson posts value as JSON on a new connection.
async fn postJson<T>(str url, view T value) : Response ! HttpError {
    await oneShot().send(withBody("POST", url, json.encode(value), "application/json"))
}

// getJson fetches url and decodes its JSON body.
async fn getJson<T>(str url) : T ! HttpError { await oneShot().getJson<T>(url) }

// upgrade sends a request that switches protocols on a new connection
// (see Client.upgrade).
async fn upgrade(Request req) : Upgraded ! HttpError { await oneShot().upgrade(req) }
