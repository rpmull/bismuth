// The server: each connection's request streams served on tasks of
// their own, by a streaming handler or by an http.Server's routes, and
// extended CONNECT requests for WebTransport handed to its handlers.

// ServerConfig is what a server needs.
struct ServerConfig {
    tls.ServerConfig tls;              // certificates; its ServerOptions.alpn must offer "h3"
    quic.Options transport = {};
    Options http = {};
    bool retry = false;                // make clients prove their address first (QUIC Retry)
    int maxConnections = 10000;
}

fn noHandler(ref ServerRequest r) { let ignored = ref r.send(http.Response.text(404, "not found\n")); }

// admitAll accepts every WebTransport session (Server.webtransport's default).
fn admitAll(view http.Request req) : int { 200 }

struct WtRoute {
    str pattern;
    fn(Session) handler;
    fn(view http.Request) : int admit = admitAll;
}

// Server serves HTTP/3 requests. Make one with new (a streaming handler)
// or routes (an http.Server's routes), add WebTransport endpoints, then
// listen or serve.
struct Server {
    priv fn(ref ServerRequest) handler = noHandler;
    priv http.Server? app = null;
    priv List<WtRoute> wt = List<WtRoute>();
    int maxRequests = 256;             // requests served at once per connection

    // new serves every request with a streaming handler.
    fn new(fn(ref ServerRequest) handler) : Server { Server { handler: handler } }

    // routes serves requests with an http.Server's routes: each request's
    // body is read whole first, and the response sent whole.
    fn routes(http.Server app) : Server { Server { app: app } }

    // webtransport accepts WebTransport sessions on a path pattern (as
    // http.Server's: literal segments, ":name", a trailing "*"); the
    // session ends when the handler returns. admit decides each CONNECT
    // first, from its request (path, query, headers, route parameters):
    // a 2xx status accepts it, one from 300 to 599 refuses it with that
    // status (403 for a bad ticket, 429 when busy; others refuse with 500)
    // and the handler is not called. It
    // turns on WebTransport in the settings of later connections.
    fn webtransport(ref self, str pattern, fn(Session) handler, fn(view http.Request) : int admit = admitAll) {
        ref self.wt.push(WtRoute { pattern: pattern, handler: handler, admit: admit });
    }

    // listen serves on addr (":443") until the task is cancelled.
    async fn listen(self, str addr, ServerConfig cfg) : void ! H3Error {
        let o = cfg.tls.options();
        if !o.alpn.contains("h3") { return H3Error.Unsupported("a server config without ALPN h3"); }
        let ep = quic.listen(addr, { tls: cfg.tls, transport: cfg.transport, retry: cfg.retry, maxConnections: cfg.maxConnections })?;
        await self.serve(ep, cfg.http)
    }

    // serve serves the connections of a QUIC endpoint (its ALPN "h3").
    async fn serve(self, quic.Endpoint ep, Options opts = {}) : void ! H3Error {
        var o = opts;
        if self.wt.len() > 0 { o.webtransport = true; }
        var conns = List<Task<void>>();
        loop {
            var i = 0;
            while i < conns.len() {
                if conns[i].done() { ref conns.swapRemove(i); } else { i += 1; }
            }
            match await ep.accept(250.ms) {
                Ok(c) => ref conns.push(spawn serveConn(self, c, o)),
                Err(e) => match e {
                    Timeout => {},
                    Cancelled => { return; },
                    _ => { return H3Error.QuicError(e); },
                },
            }
        }
    }
}

// serveConn serves one connection's requests until it ends.
async fn serveConn(Server srv, quic.Connection qc, Options opts) unsafe {
    let b = match await startConn(qc, true, opts) {
        Ok(b) => b,
        Err(e) => {
            qc.close(H3_INTERNAL_ERROR, "");
            return;
        },
    };
    var lastId = -1;
    loop {
        let s = match await qc.acceptStream() {
            Ok(s) => s,
            Err(e) => { break; },
        };
        lastId = max(lastId, s.id);
        if core.taskCancelled() { break; }
        lockBox(b);
        var busy = 0;
        for t in b[0].tasks { if !t.done() { busy += 1; } }
        unlockBox(b);
        if busy >= srv.maxRequests + 4 {
            s.reset(H3_REQUEST_REJECTED);
            s.stopSending(H3_REQUEST_REJECTED);
            continue;
        }
        boxRetain(b);
        let t = spawn serveStream(srv, b, s);
        addTask(b, t);
    }
    // being stopped: tell the client what was not served, then close
    if core.taskCancelled() { sendGoaway(b, lastId + 4); }
    shutdown(b, H3_NO_ERROR, "");
    boxRelease(b);
}

// serveStream serves one bidirectional stream: a request, or a stream of
// a WebTransport session.
async fn serveStream(Server srv, *Box b, quic.Stream s) unsafe {
    defer boxRelease(b);
    // a WebTransport stream starts with its signal, a request with HEADERS
    let first = match await readVarintExact(s) {
        Ok(v) => v,
        Err(e) => { return; },
    };
    if first == null { return; }
    if first == WT_BIDI_SIGNAL {
        let r = await webtransportBidi(b, s);
        return;
    }
    var r = Reader.new(s);
    match ref serveRequest(srv, b, ref r, first) {
        Ok(v) => {},
        Err(e) => {
            match e {
                Protocol(c, why) => fail(b, c, why),
                Message(why) => {
                    s.reset(H3_MESSAGE_ERROR);
                    s.stopSending(H3_MESSAGE_ERROR);
                },
                _ => {
                    s.reset(H3_INTERNAL_ERROR);
                    s.stopSending(H3_REQUEST_CANCELLED);
                },
            }
        },
    }
}

// serveRequest reads a request whose first frame type was read already,
// and answers it.
fn serveRequest(Server srv, *Box b, ref Reader r, int firstType) : void ! H3Error unsafe {
    if firstType != FRAME_HEADERS {
        if firstType == FRAME_DATA || isControlFrame(firstType) { return H3Error.Protocol(H3_FRAME_UNEXPECTED, "a request starts with frame 0x{firstType:x}"); }
        return H3Error.Message("a request starts with frame 0x{firstType:x}");
    }
    let len = (ref r.varint())?;
    if len == null { return H3Error.Message("a truncated HEADERS frame"); }
    if len > b[0].opts.maxFieldSectionSize { return H3Error.Message("a header block of {len} bytes"); }
    let block = (ref r.exact(len))?;
    let fields = decodeBlock(b, block, r.s.id)?;
    let (p, h) = splitFields(fields, true)?;
    if p.method == "" { return H3Error.Message("no :method"); }
    let connect = p.method == "CONNECT";
    if connect && p.protocol == "" {
        if p.authority == "" || p.scheme != "" || p.path != "" { return H3Error.Message("a malformed CONNECT"); }
    } else {
        if p.scheme == "" || p.path == "" { return H3Error.Message("no :scheme or :path"); }
        if p.protocol != "" && !connect { return H3Error.Message(":protocol without CONNECT"); }
    }
    var req = http.Request {
        method: p.method, url: p.path, headers: h, version: "HTTP/3", remote: b[0].qc.remoteAddr().str(),
    };
    let q = p.path.find("?");
    req.rawPath = q == null ? p.path : p.path.sub(0, q);
    req.path = http.urlDecode(req.rawPath);
    req.query = q == null ? "" : p.path.sub(q + 1, p.path.len);
    if p.authority != "" && !req.headers.has("host") { ref req.headers.add("host", p.authority); }
    var sr = ServerRequest { head: req, b: b, r: r, protocol: p.protocol };
    if connect && p.protocol == "webtransport" {
        return ref serveWebTransport(srv, b, ref sr);
    }
    if connect {
        (ref sr.send(http.Response.text(501, "CONNECT is not served\n")))?;
        return;
    }
    // an http.Server holds functions, so its nullable is matched, not compared
    match srv.app {
        null => {
            let handler = srv.handler;
            handler(ref sr);
            if !sr.finished {
                if !sr.responded {
                    (ref sr.send(http.Response.text(500, "no response\n")))?;
                } else {
                    (ref sr.finish())?;
                }
            }
        },
        app => {
            let body = (ref sr.readAll(b[0].opts.maxBodyBytes))?;
            var full = sr.head;
            full.body = bytesToStr(body);
            let resp = app.handle(full);
            (ref sr.send(resp))?;
        },
    }
    // what the client may still send of a body nobody read is refused
    if !sr.r.eof { r.s.stopSending(H3_NO_ERROR); }
    r = sr.r;
}

// ServerRequest is one request as a streaming handler sees it: its head
// (method, path, query, headers, remote address; its body is read with
// read), and the response written with respond, write and finish, or
// send.
struct ServerRequest {
    http.Request head;
    priv *Box b;
    priv Reader r;
    str protocol = "";                 // extended CONNECT's :protocol
    priv bool responded = false;
    priv bool finished = false;

    // read appends at most max bytes of the request body to buf; 0 at its end.
    fn read(ref self, ref List<u8> buf, int max = 65536) : int ! H3Error { ref self.r.data(ref buf, max, self.b) }

    // readAll reads the rest of the body (at most limit bytes).
    fn readAll(ref self, int limit = 16777216) : List<u8> ! H3Error {
        var out = List<u8>();
        loop {
            let n = (ref self.read(ref out, 65536))?;
            if n == 0 { return out; }
            if out.len() > limit { return H3Error.Message("a body over {limit} bytes"); }
        }
    }

    // respond sends the status and header fields.
    fn respond(ref self, int status, view http.Headers headers) : void ! H3Error {
        if self.responded { return H3Error.Message("responded twice"); }
        var List<http.Header> fields = [http.Header { name: ":status", value: "{status}" }];
        ref fields.append(lowerFields(headers));
        await self.r.s.writeAll(headersFrame(fields))?;
        self.responded = true;
    }

    // write sends part of the response body (responding 200 first if no
    // status went out yet).
    fn write(ref self, view List<u8> data) : void ! H3Error {
        if !self.responded { (ref self.respond(200, http.Headers.new()))?; }
        await writeData(self.r.s, data)
    }

    fn writeText(ref self, str text) : void ! H3Error { ref self.write(text.bytes()) }

    // finish ends the response.
    fn finish(ref self) : void ! H3Error {
        if self.finished { return; }
        if !self.responded { (ref self.respond(200, http.Headers.new()))?; }
        self.finished = true;
        await self.r.s.finish()?;
    }

    // send sends a whole response and ends it (no body for HEAD). A
    // response with a bodyReader has its body sent as it is read; a body
    // that fails part way resets the stream (H3_INTERNAL_ERROR).
    fn send(ref self, view http.Response resp) : void ! H3Error {
        var h = resp.fields;
        let src = resp.bodyReader;
        if src != null {
            defer src.close();
            let n = src.sendLength();
            if n >= 0 { ref h.set("content-length", "{n}"); }
            (ref self.respond(resp.status, h))?;
            let bodyless = resp.status < 200 || resp.status == 204 || resp.status == 304;
            if self.head.method != "HEAD" && !bodyless {
                var buf = List<u8>();
                loop {
                    ref buf.clear();
                    let k = match await src.read(ref buf, 65536) {
                        Ok(k) => k,
                        Err(e) => {
                            self.finished = true;
                            self.r.s.reset(H3_INTERNAL_ERROR);
                            return H3Error.Message("the response body failed: {e}");
                        },
                    };
                    if k == 0 { break; }
                    await writeData(self.r.s, buf)?;
                }
            }
            return ref self.finish();
        }
        if !h.has("content-length") { ref h.set("content-length", "{resp.body.len}"); }
        (ref self.respond(resp.status, h))?;
        if self.head.method != "HEAD" && resp.body.len > 0 { await writeData(self.r.s, resp.body.bytes())?; }
        ref self.finish()
    }

    // stream is the QUIC stream underneath.
    fn stream(view self) : quic.Stream { self.r.s }
}
