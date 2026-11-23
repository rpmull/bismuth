// The client: requests on a QUIC connection to one server, each on a
// bidirectional stream of its own, sent whole (send) or streamed (open).

// ClientConfig is what a client connection needs. ALPN "h3" is offered
// whatever tls.alpn says.
struct ClientConfig {
    tls.Options tls = {};
    quic.Options transport = {};
    Options http = {};
}

// connect opens an HTTP/3 connection to "host:port" (443 when the port
// is left out).
async fn connect(str addr, ClientConfig cfg = {}) : Client ! H3Error unsafe {
    let target = addr.rfind(":") == null || addr.endsWith("]") ? "{addr}:443" : addr;
    var c = cfg;
    c.tls.alpn = ["h3"];
    let qc = await quic.connect(target, { tls: c.tls, transport: c.transport })?;
    let b = await startConn(qc, false, c.http)?;
    b[0].handles = 1;
    let (host, port) = net.splitHostPort(target).or(("", ""));
    Client { b: b, authority: port == "443" ? host : target }
}

// Client is an HTTP/3 connection to a server. Copies share it; requests
// may run on many tasks at once.
struct Client {
    priv *Box b;
    str authority;

    // send sends a request (its url absolute, or a path on this server)
    // with its whole body (or its bodyReader's, as it is read) and returns
    // the response with its whole body.
    async fn send(view self, http.Request req) : http.Response ! H3Error unsafe {
        var x = await self.open(req)?;
        let src = req.bodyReader;
        if src != null {
            var buf = List<u8>();
            loop {
                ref buf.clear();
                let k = match await src.read(ref buf, 65536) {
                    Ok(k) => k,
                    Err(e) => {
                        x.r.s.reset(H3_REQUEST_CANCELLED);
                        return H3Error.Message("the request body failed: {e}");
                    },
                };
                if k == 0 { break; }
                await x.write(buf)?;
            }
        } else if req.body.len > 0 {
            await x.writeText(req.body)?;
        }
        await x.finish()?;
        var resp = (ref x.response())?;
        let body = (ref x.readAll(self.b[0].opts.maxBodyBytes))?;
        resp.body = bytesToStr(body);
        resp
    }

    async fn get(view self, str url) : http.Response ! H3Error { await self.send({ url: url }) }

    async fn post(view self, str url, str body, str contentType = "application/octet-stream") : http.Response ! H3Error {
        var r = http.Request { method: "POST", url: url, body: body };
        ref r.headers.set("Content-Type", contentType);
        await self.send(r)
    }

    // open starts a request: its method, url and headers go out now; the
    // body is written to the Exchange, and the response read from it.
    async fn open(view self, http.Request req) : Exchange ! H3Error unsafe {
        let b = self.b;
        let p = target(req.url, self.authority)?;
        lockBox(b);
        let goaway = b[0].goaway;
        unlockBox(b);
        let s = await b[0].qc.openStream(req.timeout)?;
        if goaway >= 0 && s.id >= goaway {
            s.reset(H3_REQUEST_CANCELLED);
            return H3Error.GoAway;
        }
        var List<http.Header> fields = [
            http.Header { name: ":method", value: req.method },
            http.Header { name: ":scheme", value: p.scheme },
            http.Header { name: ":authority", value: p.authority },
            http.Header { name: ":path", value: p.path },
        ];
        ref fields.append(lowerFields(req.headers));
        if !req.headers.has("user-agent") { ref fields.push(http.Header { name: "user-agent", value: "bismuth" }); }
        let src = req.bodyReader;
        let srcLen = src == null ? -1 : src.sendLength();
        if srcLen >= 0 && !req.headers.has("content-length") {
            ref fields.push(http.Header { name: "content-length", value: "{srcLen}" });
        } else if src == null && req.body.len > 0 && !req.headers.has("content-length") {
            ref fields.push(http.Header { name: "content-length", value: "{req.body.len}" });
        }
        await s.writeAll(headersFrame(fields))?;
        handleRetain(b);
        Exchange { b: b, r: Reader.new(s), url: req.url }
    }

    // connection is the QUIC connection underneath.
    fn connection(view self) : quic.Connection unsafe { self.b[0].qc.clone() }

    // close closes the connection (H3_NO_ERROR).
    fn close(view self) unsafe { shutdown(self.b, H3_NO_ERROR, ""); }

    fn clone(view self) : Client unsafe {
        handleRetain(self.b);
        Client { b: self.b, authority: self.authority }
    }

    fn drop(ref self) unsafe { handleRelease(self.b); }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("http3.Client({self.authority})"); }
}

// Target is where a request goes: :scheme, :authority and :path.
struct Target {
    str scheme;
    str authority;
    str path;
}

fn target(str url, str authority) : Target ! H3Error {
    if url.startsWith("/") { return Target { scheme: "https", authority: authority, path: url }; }
    let u = match http.parseUrl(url) {
        Ok(u) => u,
        Err(e) => { return H3Error.BadUrl(url); },
    };
    if u.scheme != "https" { return H3Error.BadUrl(url); }
    let path = u.target();
    Target { scheme: "https", authority: u.authority(), path: path == "" ? "/" : path }
}

// bodyResult is the outcome of writing a request body: a server that
// stopped reading it with H3_NO_ERROR needs no more of it.
fn bodyResult(void ! H3Error r) : void ! H3Error {
    match r {
        Ok(v) => {},
        Err(e) => match e {
            QuicError(q) => { if !stoppedCleanly(q) { return e; } },
            _ => { return e; },
        },
    }
}

fn stoppedCleanly(view quic.QuicError e) : bool {
    match e {
        StopSending(code) => code == H3_NO_ERROR,
        _ => false,
    }
}

// Exchange is one request in flight: write its body, then read the
// response.
struct Exchange {
    priv *Box b;
    priv Reader r;
    str url;
    priv bool headDone = false;
    priv bool finished = false;

    // write sends part of the request body. Once the server has answered
    // and stopped reading the body (STOP_SENDING with H3_NO_ERROR, RFC
    // 9114 4.1.2), the rest is dropped and the response still read.
    async fn write(view self, view List<u8> data) : void ! H3Error { bodyResult(await writeData(self.r.s, data)) }

    async fn writeText(view self, str text) : void ! H3Error { bodyResult(await writeData(self.r.s, text.bytes())) }

    // finish ends the request body.
    async fn finish(view self) : void ! H3Error {
        match await self.r.s.finish() {
            Ok(v) => {},
            Err(e) => { if !stoppedCleanly(e) { return e; } },
        }
    }

    // response waits for the response's status and header fields (1xx
    // responses are skipped); its body is left to read.
    fn response(ref self) : http.Response ! H3Error unsafe {
        loop {
            let fields = (await readMessageHead(self.b, ref self.r))?;
            if fields == null { return H3Error.Message("the response ended before its headers"); }
            let (p, h) = splitFields(fields, false)?;
            let status = p.status.parseInt().or(-1);
            if status < 100 || status > 999 { return H3Error.Message("status {p.status}"); }
            if status < 200 { continue; }
            self.headDone = true;
            var resp = http.Response { status: status, fields: h, url: self.url, reason: http.statusText(status) };
            for f in h.list { ref resp.headers.push("{f.name}: {f.value}"); }
            return resp;
        }
    }

    // read appends at most max bytes of the response body to buf; 0 at
    // its end.
    fn read(ref self, ref List<u8> buf, int max = 65536) : int ! H3Error {
        if !self.headDone { let ignored = (ref self.response())?; }
        ref self.r.data(ref buf, max, self.b)
    }

    // readAll reads the rest of the response body (at most limit bytes).
    fn readAll(ref self, int limit = 1073741824) : List<u8> ! H3Error {
        var out = List<u8>();
        loop {
            let n = (ref self.read(ref out, 65536))?;
            if n == 0 { return out; }
            if out.len() > limit { return H3Error.Message("a body over {limit} bytes"); }
        }
    }

    // cancel abandons the request (H3_REQUEST_CANCELLED).
    fn cancel(view self) {
        self.r.s.reset(H3_REQUEST_CANCELLED);
        self.r.s.stopSending(H3_REQUEST_CANCELLED);
    }

    fn drop(ref self) unsafe { handleRelease(self.b); }

    fn clone(view self) : Exchange unsafe {
        handleRetain(self.b);
        Exchange { b: self.b, r: self.r, url: self.url, headDone: self.headDone, finished: self.finished }
    }
}
