// The HTTP/1.1 server: routes, middleware, nested routers, request
// limits, keep-alive with pipelining, streamed bodies both ways, and
// protocol switches.
//
//   var api = http.Server.new();
//   ref api.get("/users/:id", req => http.Response.jsonOf(200, lookup(req.param("id") ?? "")));
//   var app = http.Server.new();
//   ref app.use((req, next) => req.header("authorization") == null ? http.Response.text(401, "") : next.run(req));
//   ref app.nest("/api", api);
//   ref app.static("/assets", "./public");
//   ref app.get("/events", req => req.sse(sse => { await sse.data("hello")?; }));
//   await app.listen(":8080")?;
//
// A handler runs on the connection's task. Bodies are read whole before it
// runs (up to maxBodyBytes) unless its route streams them (stream,
// routeWith); a handler sends its response itself, as it is produced,
// with Request.stream or Request.sse, or returns one whose bodyReader the
// server sends as it reads it (a file, a pipe a task writes, an upstream
// response), and takes the raw connection after a 101 or a CONNECT with
// Request.upgrade or Request.tunnel. Lambdas capture by reference, so the
// functions these take run before they return, inside the handler.

import std.net.ws;

// ---------------------------------------------------------------- connections

// ConnState is what a server request knows of its connection.
struct ConnState {
    int rc;
    net.Stream s;
    bool head;              // a HEAD request: no body goes out
    bool http10;            // an HTTP/1.0 client: no chunked bodies
    bool closeAfter;        // the connection ends after this response
    bool written;           // the response went out from the handler
    bool broken;            // the connection must end (switched protocols, a body cut short)
    bool streamed;          // the handler reads the body itself
    BodyReader body;
    bool date;              // send a Date field
}

// ServerConn is the connection a server request came on. Copies share it.
struct ServerConn {
    priv *ConnState st;
}

impl ServerConn {
    fn clone(view self) : ServerConn unsafe {
        core.atomicAdd(mem.addr(self.st[0].rc), 1);
        ServerConn { st: self.st }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.st[0].rc), -1) == 1 {
            mem.drop(self.st, 0);
            mem.free(self.st);
        }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("ServerConn"); }
}

fn connNew(ConnState v) : ServerConn unsafe {
    let p = mem.alloc<ConnState>(1);
    mem.write(p, 0, v);
    ServerConn { st: p }
}

// ---------------------------------------------------------------- handlers on the connection

impl Request {
    // reader reads the request body as it arrives, on a route that streams
    // it (Server.stream, routeWith), or the bodyReader a hand-built request
    // carries; otherwise it reads the body already read.
    fn reader(view self) : BodyReader unsafe {
        let r = self.bodyReader;
        if r != null { return r; }
        let c = self.conn;
        if c != null && c.st[0].streamed { return c.st[0].body; }
        memoryBody(self.body)
    }

    // stream sends head (its status and fields) and then a body that
    // produce writes as it goes: with Content-Length when head has one,
    // else chunked (to the end of the connection for HTTP/1.0 clients).
    // Return what it returns from the handler. Outside a server (handle()
    // called directly) the body is collected into the response instead.
    fn stream(view self, Response head, fn(BodyWriter) : void ! HttpError produce) : Response unsafe {
        let c = self.conn;
        if c == null {
            let w = writerNew(null, W_MEMORY, -1);
            var r = head;
            match produce(w) {
                Ok(v) => { r.body = w.memoryBody(); },
                Err(e) => { return Response.text(500, "body failed: {e}\n"); },
            }
            return r;
        }
        let st = c.st;
        if st[0].written { return Response.text(500, "response already sent\n"); }
        let length = parseLength((head.fields.get("content-length") ?? "").trim());
        let w = await openBody(st, head, length);
        if w == null { return Response { status: head.status, fields: head.fields, written: true }; }
        match produce(w) {
            Ok(v) => { if (await w.finish()).isErr() { st[0].broken = true; } },
            Err(e) => { st[0].broken = true; },
        }
        if w.st[0].mode == W_RAW { st[0].broken = true; }
        Response { status: head.status, fields: head.fields, written: true }
    }

    // sse answers with a text/event-stream: produce sends events, each
    // flushed as it goes, until it returns.
    fn sse(view self, fn(SseWriter) : void ! HttpError produce) : Response {
        var head = Response.new(200, "", "text/event-stream");
        ref head.fields.set("Cache-Control", "no-cache");
        ref head.fields.set("X-Accel-Buffering", "no");
        self.stream(head, w => produce(SseWriter { w: w }))
    }

    // upgrade switches protocols: it sends head (a 101 with its Upgrade
    // and Connection fields, as a rule) and runs run with the raw
    // connection, both ways; the connection closes when run returns. Bytes
    // the client sent after the request are already waiting on it.
    fn upgrade(view self, Response head, fn(net.Stream) run) : Response unsafe {
        let c = self.conn;
        if c == null || !self.canUpgrade() { return Response.text(500, "no connection to upgrade\n"); }
        let st = c.st;
        if st[0].written { return Response.text(500, "response already sent\n"); }
        st[0].written = true;
        st[0].broken = true;
        let text = responseHead(head, false, FRAME_NONE, 0, st[0].date);
        if (await st[0].s.writeText(text)).isOk() {
            st[0].s.setTimeout(0.s);
            run(st[0].s);
        }
        Response { status: head.status, fields: head.fields, written: true }
    }

    // canUpgrade reports whether upgrade (and tunnel) can take this
    // request's connection: an HTTP/1.1 connection of a running server
    // (not handle() called directly, nor HTTP/3) with no response sent yet.
    fn canUpgrade(view self) : bool unsafe {
        let c = self.conn;
        if c == null || c.st[0].written { return false; }
        self.version == "HTTP/1.1" || (self.method == "CONNECT" && self.version == "HTTP/1.0")
    }

    // tunnel answers a CONNECT with 200 and runs run with the raw
    // connection (see upgrade); pipe joins it to the upstream.
    fn tunnel(view self, fn(net.Stream) run) : Response {
        var head = Response.new(200);
        head.reason = "Connection Established";
        self.upgrade(head, run)
    }
}

// openBody sends head with the framing for a body of length bytes (-1:
// chunked, or to the end of the connection for an HTTP/1.0 client) and
// returns the writer for the body, which leaves it out for HEAD and for
// statuses without one; null when the head could not be sent (the
// connection is broken then).
async fn openBody(*ConnState st, view Response head, int length) : BodyWriter? unsafe {
    var mode = W_CHUNKED;
    var framing = FRAME_CHUNKED;
    if length >= 0 {
        mode = W_LENGTH;
        framing = FRAME_LENGTH;
    } else if st[0].http10 {
        mode = W_RAW;
        framing = FRAME_EOF;
        st[0].closeAfter = true;
    }
    let bodyless = head.status < 200 || head.status == 204 || head.status == 304;
    if bodyless {
        framing = FRAME_NONE;
        mode = W_DISCARD;
    }
    if st[0].head { mode = W_DISCARD; }
    st[0].written = true;
    let text = responseHead(head, st[0].closeAfter, framing, length, st[0].date);
    if (await st[0].s.writeText(text)).isErr() {
        st[0].broken = true;
        return null;
    }
    writerNew(st[0].s, mode, length)
}

// sendReader sends a handler's response whose body is its bodyReader:
// with Content-Length when the reader knows it (or the response's own
// field says it), else chunked. The first piece is read before the head
// goes out, so a body that cannot be read at all is answered with 502
// instead; one that fails later ends the connection, cutting it short.
// HEAD and statuses without a body only close the reader.
async fn sendReader(*ConnState st, view Response resp, BodyReader src) unsafe {
    var length = src.sendLength();
    if length < 0 { length = parseLength((resp.fields.get("content-length") ?? "").trim()); }
    let bodyless = resp.status < 200 || resp.status == 204 || resp.status == 304;
    var first = List<u8>();
    if !bodyless && !st[0].head {
        match await src.read(ref first, READ_CHUNK) {
            Ok(n) => {},
            Err(e) => {
                src.close();
                let r = Response.text(502, "body failed: {e}\n");
                st[0].written = true;
                if (await writeResponse(st[0].s, r, false, st[0].closeAfter, st[0].date)).isErr() { st[0].broken = true; }
                return;
            },
        }
    }
    var head = resp;
    head.body = "";
    head.bodyReader = null;
    let w0 = await openBody(st, head, length);
    if w0 == null {
        src.close();
        return;
    }
    let w = w0;
    if w.st[0].mode == W_DISCARD {
        src.close();
        if (await w.finish()).isErr() { st[0].broken = true; }
        return;
    }
    if first.len > 0 && (await w.write(first)).isErr() {
        src.close();
        st[0].broken = true;
        return;
    }
    match await copyBody(src, w) {
        Ok(done) => { if !done { st[0].broken = true; } },
        Err(e) => { st[0].broken = true; },
    }
    if w.st[0].mode == W_RAW { st[0].broken = true; }
}

// pipe copies bytes between two streams both ways until each side has
// ended (passing on each end as a half-close), and returns how many went
// a to b and b to a.
async fn pipe(net.Stream a, net.Stream b) : (int, int) {
    let back = spawn copyHalf(b, a);
    let there = await copyHalf(a, b);
    let here = await back;
    (there, here)
}

// copyHalf copies from src to dst until src ends, then ends dst's
// writing side.
async fn copyHalf(net.Stream src, net.Stream dst) : int {
    var total = 0;
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = match await src.read(ref buf, 65536) {
            Ok(k) => k,
            Err(e) => 0,
        };
        if n == 0 { break; }
        if (await dst.writeAll(buf)).isErr() { break; }
        total += n;
    }
    let ignored = dst.shutdown(.Write);
    total
}

// ---------------------------------------------------------------- routes

// Middleware wraps the handlers: it gets the request and the rest of the
// chain, and answers by calling next.run(req) (perhaps with a changed
// request, perhaps changing the response) or by answering itself.
type Middleware = fn(Request, Next) : Response;

// RouteOptions for Server.routeWith.
struct RouteOptions {
    bool streamBody = false;            // the handler reads the body itself (Request.reader)
    List<Middleware> middleware = [];   // run for this route only, after the server's
}

const KIND_HANDLER = 0;
const KIND_WS = 1;
const KIND_DIR = 2;

struct Route {
    str method;                     // "GET", ...; "*" for any
    str pattern;                    // "/users/:id", "/static/*"
    fn(Request) : Response handler;
    bool streamBody = false;
    List<Middleware> mws = [];
    int kind = KIND_HANDLER;
    fn(Request, ws.Socket) wsHandler = noWs;
    ws.ServerOptions wsOpts = {};
    str dir = "";
}

fn noWs(Request req, ws.Socket s) {}
fn noHandler(Request req) : Response { Response.text(404, "not found\n") }

// Server routes requests to handlers by method and path. Make one with
// Server.new(), add routes, then listen (or serve on a net.Listener).
struct Server {
    priv List<Route> routes;
    priv List<Middleware> mws = [];
    priv bool hasFallback = false;
    priv fn(Request) : Response fallbackFn = noHandler;
    int maxBodyBytes = 16777216;    // larger request bodies get 413 (0: no limit)
    int maxConnections = 256;       // connections served at once (0: no limit)
    Duration idleTimeout = 30.s;    // a kept-alive connection waits this long for a request (0.s: no limit)
    Duration readTimeout = 30.s;    // for reading a request once it has started, and each write (0.s: no limit)
    int maxHeaderBytes = 65536;     // request line and header fields; past it 414 (line) or 431
    int maxHeaders = 100;           // more header fields get 431
    bool sendDate = true;           // a Date field on every response
    bool catchPanics = true;        // a handler's panic gives a 500, not the end of the program
    fn(Request, str) onPanic = logPanic; // told of each such panic (default: a line on stderr)
    fn(Request) : Response panicResponse = internalError; // the answer to a request whose handler panicked
}

// internalError is Server.panicResponse's default.
fn internalError(Request req) : Response { Response.text(500, "internal server error\n") }

// logPanic is Server.onPanic's default.
fn logPanic(Request req, str msg) { eprint("http: {req.method} {req.path}: handler panicked: {msg}"); }

impl Server {
    fn new() : Server { Server { routes: List<Route>() } }

    // route adds a handler for method ("*": any) and a path pattern:
    // literal segments, ":name" segments (Request.param("name")), and a
    // trailing "*" for the rest of the path (Request.param("*")).
    fn route(ref self, str method, str pattern, fn(Request) : Response handler) {
        ref self.routes.push(Route { method: method.toUpper(), pattern: pattern, handler: handler });
    }

    // routeWith adds a route with options: a streamed body, middleware of
    // its own.
    fn routeWith(ref self, str method, str pattern, RouteOptions opts, fn(Request) : Response handler) {
        ref self.routes.push(Route { method: method.toUpper(), pattern: pattern, handler: handler, streamBody: opts.streamBody, mws: opts.middleware });
    }

    // stream adds a route whose handler reads the request body itself, as
    // it arrives (Request.reader), instead of getting it read whole; the
    // body is still limited to maxBodyBytes.
    fn stream(ref self, str method, str pattern, fn(Request) : Response handler) {
        ref self.routeWith(method, pattern, { streamBody: true }, handler);
    }

    fn get(ref self, str pattern, fn(Request) : Response handler) { ref self.route("GET", pattern, handler); }
    fn post(ref self, str pattern, fn(Request) : Response handler) { ref self.route("POST", pattern, handler); }
    fn put(ref self, str pattern, fn(Request) : Response handler) { ref self.route("PUT", pattern, handler); }
    fn delete(ref self, str pattern, fn(Request) : Response handler) { ref self.route("DELETE", pattern, handler); }
    fn patch(ref self, str pattern, fn(Request) : Response handler) { ref self.route("PATCH", pattern, handler); }
    fn options(ref self, str pattern, fn(Request) : Response handler) { ref self.route("OPTIONS", pattern, handler); }
    fn any(ref self, str pattern, fn(Request) : Response handler) { ref self.route("*", pattern, handler); }

    // connect handles CONNECT requests (the target, "host:port", is
    // Request.param("*") and Request.path); answer with Request.tunnel.
    fn connect(ref self, fn(Request) : Response handler) { ref self.route("CONNECT", "*", handler); }

    // websocket accepts WebSocket connections on a path pattern; the
    // handler gets the upgrade request and the socket, and the connection
    // closes when it returns.
    fn websocket(ref self, str pattern, fn(Request, ws.Socket) handler) {
        ref self.websocketWith(pattern, {}, handler);
    }

    // websocketWith is websocket with options: subprotocols, size limits,
    // permessage-deflate.
    fn websocketWith(ref self, str pattern, ws.ServerOptions opts, fn(Request, ws.Socket) handler) {
        ref self.routes.push(Route { method: "GET", pattern: pattern, handler: noHandler, kind: KIND_WS, wsHandler: handler, wsOpts: opts });
    }

    // static serves the files under dir at prefix ("/assets" serves
    // dir/app.js as /assets/app.js), with Range requests and index.html for
    // directories; see serveDir.
    fn static(ref self, str prefix, str dir) {
        let p = prefix.endsWith("/") ? prefix.sub(0, prefix.len - 1) : prefix;
        ref self.routes.push(Route { method: "GET", pattern: "{p}/*", handler: noHandler, kind: KIND_DIR, dir: dir });
    }

    // use adds middleware: it runs, in the order added, around every
    // request this server answers (404s and 405s too), after routing.
    fn use(ref self, Middleware mw) { ref self.mws.push(mw); }

    // fallback answers requests no route matches, instead of 404.
    fn fallback(ref self, fn(Request) : Response handler) {
        self.hasFallback = true;
        self.fallbackFn = handler;
    }

    // nest mounts another server's routes under prefix ("/api" + "/users"
    // is "/api/users"), with its middleware around them (inside this
    // server's). It copies them: routes added to sub later are not seen.
    fn nest(ref self, str prefix, view Server sub) {
        let p = prefix.endsWith("/") ? prefix.sub(0, prefix.len - 1) : prefix;
        for r in sub.routes {
            var c = r;
            c.pattern = r.pattern == "/" ? (p.isEmpty() ? "/" : p) : "{p}{r.pattern}";
            var all = List<Middleware>();
            ref all.append(sub.mws);
            ref all.append(r.mws);
            c.mws = all;
            ref self.routes.push(c);
        }
    }

    // handle answers one request without a connection: routing (404 when
    // no pattern matches the path, 405 with Allow when one does but not for
    // this method, HEAD through GET routes), then middleware and handler.
    fn handle(view self, Request req) : Response {
        let m = self.find(req);
        var q = req;
        q.params = m.params;
        self.dispatch(q, m)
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

    // find routes a request: the route's index (-1 for none), its
    // parameters, and the methods allowed on the path otherwise.
    priv fn find(view self, view Request req) : RouteMatch {
        var m = RouteMatch { index: -1, params: List<Header>(), allowed: List<str>(), wsOnly: false };
        let isWs = hasToken(req.headers.get("upgrade"), "websocket");
        // WebSocket upgrades go to WebSocket routes first
        if isWs {
            for i, r in self.routes {
                if r.kind != KIND_WS { continue; }
                var params = List<Header>();
                if matchPath(r.pattern, req.path, ref params) {
                    m.index = i;
                    m.params = params;
                    return m;
                }
            }
        }
        for pass in 0..2 {
            let want = pass == 0 ? req.method : (req.method == "HEAD" ? "GET" : "");
            if want.isEmpty() { continue; }
            for i, r in self.routes {
                var params = List<Header>();
                if !matchPath(r.pattern, req.path, ref params) { continue; }
                if r.kind == KIND_WS {
                    m.wsOnly = true;
                    continue;
                }
                if r.method == "*" || r.method == want {
                    m.index = i;
                    m.params = params;
                    return m;
                }
                if pass == 0 && !m.allowed.contains(r.method) { ref m.allowed.push(r.method); }
            }
        }
        if m.allowed.contains("GET") && !m.allowed.contains("HEAD") { ref m.allowed.push("HEAD"); }
        m
    }

    // dispatch runs the middleware chain around the matched route.
    priv fn dispatch(view self, Request req, view RouteMatch m) : Response unsafe {
        var chain = Chain { srv: mem.addr(self), m: m, mws: List<Middleware>() };
        ref chain.mws.append(self.mws);
        if m.index >= 0 { ref chain.mws.append(self.routes[m.index].mws); }
        let next = Next { c: mem.addr(chain), i: 0 };
        next.run(req)
    }

    // final answers a request once the middleware has passed it on.
    priv fn final(view self, Request req, view RouteMatch m) : Response {
        if m.index < 0 {
            if req.method == "OPTIONS" && m.allowed.len > 0 {
                var r = Response.new(204);
                var all = m.allowed;
                if !all.contains("OPTIONS") { ref all.push("OPTIONS"); }
                ref r.fields.set("Allow", all.join(", "));
                return r;
            }
            if m.allowed.len > 0 {
                return Response.text(405, "method not allowed\n").withHeader("Allow", m.allowed.join(", "));
            }
            if m.wsOnly { return Response.text(426, "this is a WebSocket endpoint\n").withHeader("Upgrade", "websocket"); }
            if self.hasFallback { return self.fallbackFn(req); }
            return Response.text(404, "not found\n");
        }
        let r = self.routes[m.index];
        if r.kind == KIND_WS { return serveWebSocket(req, r.wsOpts, r.wsHandler); }
        if r.kind == KIND_DIR { return serveDir(req, r.dir); }
        r.handler(req)
    }
}

// RouteMatch is what routing found for a request.
struct RouteMatch {
    int index;
    List<Header> params;
    List<str> allowed;
    bool wsOnly;            // only a WebSocket route matched, and this is no upgrade
}

// Chain is one request's middleware, alive while it is dispatched.
struct Chain {
    *Server srv;
    RouteMatch m;
    List<Middleware> mws;
}

// Next is the rest of a middleware chain: run passes the request on.
struct Next {
    priv *Chain c;
    priv int i;
}

impl Next {
    fn run(view self, Request req) : Response unsafe {
        let c = self.c;
        if self.i < c[0].mws.len {
            let mw = c[0].mws[self.i];
            return mw(req, Next { c: c, i: self.i + 1 });
        }
        c[0].srv[0].final(req, c[0].m)
    }
}

// serveWebSocket answers a WebSocket upgrade and runs handler with the
// socket (400 for a bad upgrade request).
fn serveWebSocket(Request req, view ws.ServerOptions opts, fn(Request, ws.Socket) handler) : Response {
    let hs = match ws.negotiate(req, opts) {
        Ok(h) => h,
        Err(e) => { return Response.text(400, "bad websocket upgrade\n"); },
    };
    var head = Response.new(101);
    ref head.fields.add("Upgrade", "websocket");
    ref head.fields.add("Connection", "Upgrade");
    ref head.fields.add("Sec-WebSocket-Accept", hs.accept);
    if !hs.protocol.isEmpty() { ref head.fields.add("Sec-WebSocket-Protocol", hs.protocol); }
    if !hs.extensions.isEmpty() { ref head.fields.add("Sec-WebSocket-Extensions", hs.extensions); }
    req.upgrade(head, s => handler(req, ws.accept(s, hs, opts)))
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

// ---------------------------------------------------------------- serving

// serveLoop accepts connections and serves each on its own task. The
// tasks share srv: they all end (conns is dropped, which cancels and
// waits for them) before it does.
async fn serveLoop(Server srv, net.Listener l, tls.ServerConfig? cfg) : void ! HttpError unsafe {
    let sp = mem.addr(srv);
    var conns = List<Task<void>>();
    loop {
        var i = 0;
        while i < conns.len {
            if conns[i].done() { ref conns.swapRemove(i); } else { i += 1; }
        }
        if srv.maxConnections > 0 && conns.len >= srv.maxConnections {
            if !sleep(2.ms) { return; }
            continue;
        }
        match await l.accept(200.ms) {
            Ok(s) => ref conns.push(spawn serveConn(sp, s, cfg)),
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

// HeadError is why a request's head was refused: the status to answer
// with, or 0 when the connection just ended.
struct HeadError {
    int status;
}

// tlsAccept runs the server side of a TLS handshake, out of line: the
// handshake's state (a TLS Conn is near 3 KiB, copied as it is built and
// handed to the stream) then lives in a frame of its own that ends with
// it, not in serveConn's, which a connection's stack holds for its whole
// life (#470).
@noinline
async fn tlsAccept(view tls.ServerConfig cfg, net.Stream raw, Duration timeout) : net.Stream ! net.NetError {
    await cfg.accept(raw, timeout)
}

// serveConn serves the requests of one connection, one after another
// (pipelined requests wait in its read buffer), for the server at sp.
async fn serveConn(*Server sp, net.Stream raw, tls.ServerConfig? cfg) unsafe {
    var s = raw;
    if cfg != null {
        s = match await tlsAccept(cfg, raw, sp[0].readTimeout) {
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
    let idle = sp[0].idleTimeout;
    let maxBody = sp[0].maxBodyBytes > 0 ? sp[0].maxBodyBytes : -1;
    loop {
        // wait for the next request (a kept-alive connection may idle)
        loop {
            match await s.waitReadable(idle.nanos > 0 ? idle : 3600.s) {
                Ok(ready) => {
                    if ready { break; }
                    if idle.nanos > 0 || core.taskUnwinding() { return; }
                },
                Err(e) => { return; },
            }
        }
        s.setTimeout(sp[0].readTimeout);
        var req = match await readRequestHead(s, sp[0]) {
            Ok(r) => r,
            Err(he) => {
                if he.status > 0 { await refuse(s, he.status, sp[0].sendDate); }
                return;
            },
        };
        req.remote = remote;
        var closeAfter = wantsClose(req);
        // how the body is framed, and whether it may come at all
        let (mode, length) = match framing(req.headers, false) {
            Ok(f) => f,
            Err(e) => {
                await refuse(s, 400, sp[0].sendDate);
                return;
            },
        };
        if mode == MODE_LENGTH && maxBody >= 0 && length > maxBody {
            await refuse(s, 413, sp[0].sendDate);
            return;
        }
        var cont = false;
        let expect = req.headers.get("expect");
        if expect != null {
            if !eqFold(expect.trim(), "100-continue") {
                await refuse(s, 417, sp[0].sendDate);
                return;
            }
            cont = mode != MODE_DONE && req.version == "HTTP/1.1";
        }
        let m = sp[0].find(req);
        req.params = m.params;
        let streamed = m.index >= 0 && sp[0].routes[m.index].streamBody;
        var bst = bodyState(s, mode, length);
        bst.limit = maxBody;
        bst.cont = cont;
        let body = bodyAlloc(bst);
        if streamed { req.bodyReader = body; }
        if !streamed && mode != MODE_DONE {
            match await readLimited(body, maxBody >= 0 ? maxBody : 0x7fffffffffffffff) {
                Ok(text) => { req.body = text; },
                Err(e) => {
                    let code = match e {
                        TooLarge => 413,
                        Timeout => 408,
                        BadResponse => 400,
                        _ => 0,
                    };
                    if code > 0 { await refuse(s, code, sp[0].sendDate); }
                    return;
                },
            }
        }
        let conn = connNew(ConnState {
            rc: 1, s: s, head: req.method == "HEAD", http10: req.version == "HTTP/1.0", closeAfter: closeAfter,
            written: false, broken: false, streamed: streamed, body: body, date: sp[0].sendDate,
        });
        req.conn = conn;
        let resp = sp[0].catchPanics ? dispatchCaught(sp, mem.addr(s), mem.addr(req), m) : sp[0].dispatch(req, m);
        // a handler cancelled at a wait unwound and left a zeroed response:
        // this body is unsafe, so bic places no unwind checks in it, and the
        // calls below would each return at once with zeroed results (a
        // waitReadable that is never ready, so the loop would spin); end
        // the connection here and let the caller go on unwinding
        if core.taskUnwinding() { return; }
        let st = conn.st;
        // a response whose body is a reader is sent as it is read
        let src = resp.bodyReader;
        if src != null {
            if st[0].written || st[0].broken {
                src.close();
            } else {
                await sendReader(st, resp, src);
            }
        }
        if st[0].broken { return; }
        // a handler may end the connection with Connection: close
        closeAfter = st[0].closeAfter || hasToken(resp.fields.get("connection"), "close");
        // a body the handler left unread: drained below if it is short,
        // else the connection ends (and so does one whose client still
        // waits for 100 Continue)
        var drain = false;
        if body.failed() {
            closeAfter = true;
        } else if !body.isDone() {
            if cont && !body.started() {
                closeAfter = true;
            } else if mode == MODE_LENGTH && length - unsafe { body.st[0].total } > 262144 {
                closeAfter = true;
            } else {
                drain = true;
            }
        }
        if !st[0].written {
            if (await writeResponse(s, resp, req.method == "HEAD", closeAfter, sp[0].sendDate)).isErr() { return; }
        }
        if drain && !closeAfter && !await body.discard(262144) { return; }
        if closeAfter {
            if !body.isDone() || body.failed() { await lingerClose(s); }
            return;
        }
    }
}

// dispatchCaught runs the middleware and handler on the connection's own
// task, catching a panic there (core.panicHookSet): connPanicked reports it
// to onPanic, answers with panicResponse and ends the connection, and the
// server goes on. A task of their own for each request cost about a fifth
// of a small request's time (#402).
fn dispatchCaught(*Server sp, *net.Stream s, *Request req, view RouteMatch m) : Response unsafe {
    var ctx = PanicCtx { sp: sp, s: s, req: req };
    let was = core.panicHookSet(connPanicked, mem.cast<u8>(mem.addr(ctx)));
    let resp = sp[0].dispatch(req[0], m);
    core.panicHookClear(was);
    resp
}

// PanicCtx is what connPanicked needs of the request being dispatched:
// serveConn's locals, alive while the hook runs above the panicked frames.
struct PanicCtx {
    *Server sp;
    *net.Stream s;
    *Request req;
}

// connPanicked answers a request whose handler panicked, unless the
// handler had begun its own response, and ends the connection: what the
// handler left (a body half read, a stream half written) cannot be trusted.
// The task then ends, without the defers and drops of its frames, so the
// connection is closed here.
fn connPanicked(*u8 arg, str msg) unsafe {
    let c = mem.cast<PanicCtx>(arg);
    let sp = c[0].sp;
    let req = c[0].req[0];
    let s = c[0].s[0];
    sp[0].onPanic(req, msg);
    let conn = req.conn;
    let answer = conn == null || (!conn.st[0].written && !conn.st[0].broken);
    if answer && (await writeResponse(s, sp[0].panicResponse(req), req.method == "HEAD", true, sp[0].sendDate)).isOk() {
        await lingerClose(s);
    }
    s.close();
}

// refuse answers a request the server will not serve, and ends the
// connection.
async fn refuse(net.Stream s, int status, bool date) {
    var msg = statusText(status).toLower();
    if (await writeResponse(s, Response.text(status, "{msg}\n"), false, true, date)).isOk() { await lingerClose(s); }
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

// isToken reports whether s is an RFC 9110 token (a method).
fn isToken(view str s) : bool { validName(s) }

// readRequestHead reads a request line and its header fields, within the
// server's limits: a line past maxHeaderBytes is 414, the fields past it
// (or more than maxHeaders) 431. Folded lines and malformed fields are 400,
// as RFC 9112 asks of a server.
async fn readRequestHead(net.Stream s, view Server srv) : Request ! HeadError {
    // the work is in readRequestHeadInto, which answers a status: each
    // return of a Request ! HeadError takes a slot of its own in the
    // frame (a kilobyte each, 25 KiB for this function's), and a
    // keep-alive connection waits in this frame between requests, so its
    // stack would hold them all the while (#470)
    var req = Request {};
    let status = await readRequestHeadInto(s, srv, ref req);
    if status >= 0 { return HeadError { status: status }; }
    req
}

// readRequestHeadInto is readRequestHead's work: it fills req and answers
// -1, or the HeadError status.
async fn readRequestHeadInto(net.Stream s, view Server srv, ref Request req) : int {
    var budget = srv.maxHeaderBytes;
    var line = "";
    var blank = 0;
    loop {
        line = match await s.readLine(budget) {
            Ok(l) => l,
            Err(e) => { return headErr(e, 414).status; },
        };
        if line.len > budget { return 414; }
        if !line.isEmpty() { break; }
        // a few empty lines before a request are allowed (RFC 9112 2.2)
        blank += 1;
        if blank > 4 { return 400; }
    }
    budget -= line.len + 2;
    let parts = line.split(" ");
    if parts.len != 3 || !isToken(parts[0]) || parts[1].isEmpty() { return 400; }
    let version = parts[2];
    if version != "HTTP/1.1" && version != "HTTP/1.0" {
        if version.startsWith("HTTP/") && version.len == 8 { return 505; }
        return 400;
    }
    req = Request { method: parts[0], url: parts[1], version: version };
    var count = 0;
    loop {
        if budget <= 0 { return 431; }
        let h = match await s.readLine(budget) {
            Ok(l) => l,
            Err(e) => { return headErr(e, 431).status; },
        };
        budget -= h.len + 2;
        if h.isEmpty() { break; }
        if h.startsWith(" ") || h.startsWith("\t") { return 400; }
        let colon = h.find(":");
        if colon == null { return 400; }
        let name = h.sub(0, colon);
        if !validName(name) { return 400; }
        count += 1;
        if count > srv.maxHeaders { return 431; }
        ref req.headers.list.push(Header { name: name, value: h.sub(colon + 1, h.len).trim() });
    }
    if budget < 0 { return 431; }
    let hosts = req.headers.values("host");
    if hosts.len > 1 || (version == "HTTP/1.1" && hosts.len == 0) { return 400; }
    var target = parts[1];
    if req.method == "CONNECT" {
        // the authority form: "host:port"
        req.path = target;
        req.rawPath = target;
        return -1;
    }
    if target == "*" {
        if req.method != "OPTIONS" { return 400; }
        req.path = "*";
        req.rawPath = "*";
        return -1;
    }
    if target.contains("://") {
        // the absolute form, as sent to proxies
        match parseUrl(target) {
            Ok(u) => { target = u.target(); },
            Err(e) => { return 400; },
        }
    } else if !target.startsWith("/") {
        return 400;
    }
    let qm = target.find("?");
    req.rawPath = qm == null ? target : target.sub(0, qm);
    req.path = urlDecode(req.rawPath);
    req.query = qm == null ? "" : target.sub(qm + 1, target.len);
    -1
}

fn headErr(net.NetError e, int tooLarge) : HeadError {
    let status = match e {
        TooLarge => tooLarge,
        Timeout => 408,
        Decode => 400,
        _ => 0,
    };
    HeadError { status: status }
}

// ---------------------------------------------------------------- writing responses

const FRAME_NONE = 0;       // no body (1xx, 204, 304, a switch of protocols)
const FRAME_LENGTH = 1;
const FRAME_CHUNKED = 2;
const FRAME_EOF = 3;        // the body runs to the end of the connection

// responseHead is the status line and header block of r, with the
// framing fields for its body and the Connection field.
fn responseHead(view Response r, bool close, int framing, int length, bool date) : str {
    var b = StrBuf.new();
    let reason = r.reason.isEmpty() ? statusText(r.status) : cleanValue(r.reason);
    ref b.write("HTTP/1.1 {r.status} {reason}\r\n");
    if date && !r.fields.has("Date") { ref b.write("Date: {httpDate(core.unixNanos() / 1000000000)}\r\n"); }
    let upgrading = r.status == 101 || framing == FRAME_NONE;
    for h in r.fields.list {
        if !validName(h.name) || eqFold(h.name, "Content-Length") || eqFold(h.name, "Transfer-Encoding") { continue; }
        if eqFold(h.name, "Connection") && !upgrading { continue; }
        ref b.write("{h.name}: {cleanValue(h.value)}\r\n");
    }
    for line in r.headers {
        if !line.contains("\r") && !line.contains("\n") { ref b.write("{line}\r\n"); }
    }
    let bodyless = r.status < 200 || r.status == 204 || r.status == 304;
    if !bodyless {
        if framing == FRAME_LENGTH { ref b.write("Content-Length: {length}\r\n"); }
        if framing == FRAME_CHUNKED { ref b.write("Transfer-Encoding: chunked\r\n"); }
    }
    if close && !upgrading { ref b.write("Connection: close\r\n"); }
    ref b.write("\r\n");
    ref b.take()
}

// writeResponse sends a response; noBody leaves the body out (HEAD) but
// keeps its Content-Length.
async fn writeResponse(net.Stream s, view Response r, bool noBody, bool close, bool date = false) : void ! net.NetError {
    let bodyless = r.status < 200 || r.status == 204 || r.status == 304;
    if bodyless {
        await s.writeText(responseHead(r, close, FRAME_NONE, 0, date))?;
        return;
    }
    var resp = r;
    if !r.body.isEmpty() && !r.fields.has("Content-Type") { ref resp.fields.set("Content-Type", "text/plain; charset=utf-8"); }
    // a Content-Length a handler set for HEAD is kept as it is
    var length = r.body.len;
    if noBody && r.body.isEmpty() {
        let cl = parseLength((r.fields.get("content-length") ?? "").trim());
        if cl >= 0 { length = cl; }
    }
    let head = responseHead(resp, close, FRAME_LENGTH, length, date);
    if noBody || r.body.isEmpty() {
        await s.writeText(head)?;
        return;
    }
    if r.body.len <= 16384 {
        await s.writeText("{head}{r.body}")?;
        return;
    }
    await s.writeText(head)?;
    await s.writeText(r.body)?;
}

// httpDate formats Unix seconds as an IMF-fixdate: "Sun, 06 Nov 1994
// 08:49:37 GMT" (RFC 9110 5.6.7).
fn httpDate(int secs) : str {
    let days = secs / 86400;
    let rem = secs - days * 86400;
    let z = days + 719468;
    let era = z / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp < 10 ? mp + 3 : mp - 9;
    let y = m <= 2 ? yoe + era * 400 + 1 : yoe + era * 400;
    let List<str> wd = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"];
    let List<str> mn = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let h = rem / 3600;
    let mi = (rem / 60) % 60;
    let sec = rem % 60;
    "{wd[days % 7]}, {two(d)} {mn[m - 1]} {y} {two(h)}:{two(mi)}:{two(sec)} GMT"
}

fn two(int v) : str { v < 10 ? "0{v}" : "{v}" }
