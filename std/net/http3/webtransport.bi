// WebTransport over HTTP/3 (draft-ietf-webtrans-http3, as browsers
// speak it): a session is an extended CONNECT request with :protocol
// webtransport; its bidirectional streams start with 0x41 and the
// session ID, its unidirectional ones with stream type 0x54 and the
// session ID, its datagrams are HTTP datagrams (RFC 9297) prefixed with
// the session ID divided by four. The session ends when its CONNECT
// stream does.

const WT_SESSION_GONE = 0x170d7b68;    // WEBTRANSPORT_SESSION_GONE: streams of a session that ended
const WT_MAX_QUEUED = 256;             // streams or datagrams waiting for the application, per session

// SessionBox is one session's shared state, guarded by its connection's lock.
struct SessionBox {
    int rc;
    int id;                            // the CONNECT stream's ID
    *Box b;
    http.Request request;
    quic.Stream connect;
    List<quic.Stream> bidi = List<quic.Stream>();
    List<quic.Stream> uni = List<quic.Stream>();
    List<List<u8>> datagrams = List<List<u8>>();
    bool closed = false;
}

fn sessionRetain(*SessionBox s) unsafe { core.atomicAdd(mem.addr(s[0].rc), 1); }

fn sessionRelease(*SessionBox s) unsafe {
    if core.atomicAdd(mem.addr(s[0].rc), -1) == 1 {
        let b = s[0].b;
        mem.drop(s, 0);
        mem.free(s);
        boxRelease(b);
    }
}

// sessionHandle makes a Session for the application.
fn sessionHandle(*SessionBox s) : Session unsafe {
    sessionRetain(s);
    handleRetain(s[0].b);
    Session { s: s }
}

// newSession registers a session for a CONNECT stream; the connection's
// table holds the reference returned.
fn newSession(*Box b, view quic.Stream connect, http.Request req) : *SessionBox unsafe {
    let s = mem.alloc<SessionBox>(1);
    boxRetain(b);
    mem.write(s, 0, SessionBox { rc: 1, id: connect.id, b: b, request: req, connect: connect });
    lockBox(b);
    ref b[0].sessions.set(connect.id, s);
    core.taskSyncNotify(b[0].sync);
    unlockBox(b);
    s
}

// endSession closes a session: queued streams are reset, waits end.
fn endSession(*SessionBox s) unsafe {
    let b = s[0].b;
    lockBox(b);
    if s[0].closed {
        unlockBox(b);
        return;
    }
    s[0].closed = true;
    let bidi = s[0].bidi;
    let uni = s[0].uni;
    ref s[0].bidi.clear();
    ref s[0].uni.clear();
    ref s[0].datagrams.clear();
    let removed = ref b[0].sessions.remove(s[0].id);
    core.taskSyncNotify(b[0].sync);
    unlockBox(b);
    for x in bidi {
        x.reset(WT_SESSION_GONE);
        x.stopSending(WT_SESSION_GONE);
    }
    for x in uni { x.stopSending(WT_SESSION_GONE); }
    if removed != null { sessionRelease(s); }
}

// findSession waits briefly for a session's CONNECT to be seen: its
// streams may arrive first.
fn findSession(*Box b, int id) : *SessionBox unsafe {
    let deadline = core.nowNanos() + 2000000000;
    lockBox(b);
    loop {
        let s = b[0].sessions.get(id);
        if s != null {
            sessionRetain(s);
            unlockBox(b);
            return s;
        }
        if b[0].closed || core.nowNanos() >= deadline || core.taskCancelled() { break; }
        let w = quic.waitSlice(b[0].sync, 0);
    }
    unlockBox(b);
    mem.null<SessionBox>()
}

// webtransportBidi hands a bidirectional stream (its 0x41 read) to its session.
async fn webtransportBidi(*Box b, quic.Stream st) : void ! H3Error unsafe {
    let id = (await readVarintExact(st))?;
    if id == null { return; }
    queueStream(b, st, id, false);
}

// webtransportUni hands a unidirectional stream (its type read) to its session.
async fn webtransportUni(*Box b, quic.Stream st) : void ! H3Error unsafe {
    let id = (await readVarintExact(st))?;
    if id == null { return; }
    queueStream(b, st, id, true);
}

fn queueStream(*Box b, quic.Stream st, int id, bool uni) unsafe {
    let s = findSession(b, id);
    if mem.isNull(s) {
        if !uni { st.reset(WT_SESSION_GONE); }
        st.stopSending(WT_SESSION_GONE);
        return;
    }
    lockBox(b);
    let q = uni ? s[0].uni.len() : s[0].bidi.len();
    let ok = !s[0].closed && q < WT_MAX_QUEUED;
    if ok {
        if uni { ref s[0].uni.push(st); } else { ref s[0].bidi.push(st); }
        core.taskSyncNotify(b[0].sync);
    }
    unlockBox(b);
    if !ok {
        if !uni { st.reset(WT_SESSION_GONE); }
        st.stopSending(WT_SESSION_GONE);
    }
    sessionRelease(s);
}

// datagramLoop hands HTTP datagrams to their sessions.
async fn datagramLoop(*Box b) unsafe {
    defer boxRelease(b);
    loop {
        let d = match await b[0].qc.recvDatagram() {
            Ok(d) => d,
            Err(e) => { return; },
        };
        var r = tls.Rd.over(d);
        let q = quic.getVarint(ref r);
        if r.bad { continue; }
        let payload = d.asSlice().sub(r.pos, d.len()).toList();
        lockBox(b);
        let s = b[0].sessions.get(q * 4);
        if s != null && !s[0].closed {
            if s[0].datagrams.len() >= WT_MAX_QUEUED { ref s[0].datagrams.remove(0); }
            ref s[0].datagrams.push(payload);
            core.taskSyncNotify(b[0].sync);
        }
        unlockBox(b);
    }
}

// watchConnect reads a session's CONNECT stream (capsules, unused) until
// it ends, which ends the session.
async fn watchConnect(*SessionBox s, Reader r0) unsafe {
    defer sessionRelease(s);
    var r = r0;
    var buf = List<u8>();
    loop {
        ref buf.clear();
        if r.have() > 0 {
            r.pos = r.buf.len();
            continue;
        }
        let more = match ref r.fill() {
            Ok(m) => m,
            Err(e) => false,
        };
        if !more { break; }
        r.pos = r.buf.len();
    }
    endSession(s);
}

// serveWebTransport answers an extended CONNECT for WebTransport and runs
// the session's handler.
fn serveWebTransport(Server srv, *Box b, ref ServerRequest sr) : void ! H3Error unsafe {
    var handler = mem.null<WtRoute>();
    var params = List<http.Header>();
    var routes = srv.wt;
    for i in 0..routes.len() {
        var ps = List<http.Header>();
        if http.matchPath(routes[i].pattern, sr.head.path, ref ps) {
            handler = routes.slot(i);
            params = ps;
            break;
        }
    }
    if mem.isNull(handler) || !b[0].opts.webtransport {
        return ref sr.send(http.Response.text(404, "no WebTransport endpoint here\n"));
    }
    var req = sr.head;
    req.params = params;
    let admit = handler[0].admit;
    let status = admit(req);
    if status < 200 || status > 299 {
        // refused: the stream ends with the status, and no session starts
        return ref sr.send(http.Response.new(status >= 300 && status <= 599 ? status : 500));
    }
    var h = http.Headers.new();
    ref h.set("sec-webtransport-http3-draft", "draft02");
    (ref sr.respond(status, h))?;
    let s = newSession(b, sr.r.s, req);
    // one reference for the watcher, one for this function: the watcher
    // may end the session (and drop the table's) before the handler returns
    sessionRetain(s);
    sessionRetain(s);
    let watcher = spawn watchConnect(s, sr.r);
    let f = handler[0].handler;
    f(sessionHandle(s));
    endSession(s);
    sessionRelease(s);
    sr.finished = true;
    let fin = await sr.r.s.finish();
    sr.r.s.stopSending(H3_NO_ERROR);
    watcher.cancel();
}

// Session is a WebTransport session. Copies share it.
struct Session {
    priv *SessionBox s;

    // id is the session ID (its CONNECT stream's).
    fn id(view self) : int unsafe { self.s[0].id }

    // request is the CONNECT request (path, headers, route parameters).
    fn request(view self) : http.Request unsafe { self.s[0].request }

    // connection is the QUIC connection the session runs on (its stats,
    // congestion controller, datagram queue and address), shared with the
    // HTTP/3 connection's other requests and sessions.
    fn connection(view self) : quic.Connection unsafe { self.s[0].b[0].qc.clone() }

    // acceptStream waits for the peer to open a bidirectional stream.
    async fn acceptStream(view self, Duration timeout = 0.s) : quic.Stream ! H3Error { self.accept(false, timeout) }

    // acceptUniStream waits for the peer to open a unidirectional stream.
    async fn acceptUniStream(view self, Duration timeout = 0.s) : quic.Stream ! H3Error { self.accept(true, timeout) }

    priv fn accept(view self, bool uni, Duration timeout) : quic.Stream ! H3Error unsafe {
        let s = self.s;
        let b = s[0].b;
        let deadline = timeout.nanos > 0 ? core.nowNanos() + timeout.nanos : 0;
        lockBox(b);
        loop {
            let q = uni ? s[0].uni.len() : s[0].bidi.len();
            if q > 0 {
                let st = uni ? (ref s[0].uni.remove(0)) : (ref s[0].bidi.remove(0));
                unlockBox(b);
                return st;
            }
            if s[0].closed || b[0].closed {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Closed);
            }
            if core.taskCancelled() {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Cancelled);
            }
            if deadline != 0 && core.nowNanos() >= deadline {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Timeout);
            }
            let w = quic.waitSlice(b[0].sync, 0);
        }
    }

    // openStream opens a bidirectional stream of the session.
    async fn openStream(view self) : quic.Stream ! H3Error unsafe {
        if self.isClosed() { return H3Error.QuicError(quic.QuicError.Closed); }
        let st = await self.s[0].b[0].qc.openStream()?;
        var head = varintBytes(WT_BIDI_SIGNAL);
        ref head.append(varintBytes(self.s[0].id));
        await st.writeAll(head)?;
        st
    }

    // openUniStream opens a unidirectional stream of the session.
    async fn openUniStream(view self) : quic.Stream ! H3Error unsafe {
        if self.isClosed() { return H3Error.QuicError(quic.QuicError.Closed); }
        let st = await self.s[0].b[0].qc.openUniStream()?;
        var head = varintBytes(STREAM_WEBTRANSPORT);
        ref head.append(varintBytes(self.s[0].id));
        await st.writeAll(head)?;
        st
    }

    // sendDatagram sends an unreliable datagram of the session: data is
    // copied once, into the QUIC connection's send queue, behind the
    // session's prefix (as quic.Connection.sendDatagram, a full queue drops
    // its oldest datagrams).
    fn sendDatagram(view self, view List<u8> data) : void ! H3Error unsafe {
        if self.isClosed() { return H3Error.QuicError(quic.QuicError.Closed); }
        // the prefix, the quarter stream ID, is built on the stack
        var u64 head = 0;
        let q = self.s[0].id / 4;
        let n = quic.varintLen(q);
        let hp = mem.cast<u8>(mem.addr(head));
        quic.writeVarint(hp, q, n);
        self.s[0].b[0].qc.sendDatagramParts(Slice<u8>.fromRaw(hp, n), data.asSlice())?;
    }

    // recvDatagram waits for the session's next datagram.
    async fn recvDatagram(view self, Duration timeout = 0.s) : List<u8> ! H3Error unsafe {
        let s = self.s;
        let b = s[0].b;
        let deadline = timeout.nanos > 0 ? core.nowNanos() + timeout.nanos : 0;
        lockBox(b);
        loop {
            if s[0].datagrams.len() > 0 {
                let d = ref s[0].datagrams.remove(0);
                unlockBox(b);
                return d;
            }
            if s[0].closed || b[0].closed {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Closed);
            }
            if core.taskCancelled() {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Cancelled);
            }
            if deadline != 0 && core.nowNanos() >= deadline {
                unlockBox(b);
                return H3Error.QuicError(quic.QuicError.Timeout);
            }
            let w = quic.waitSlice(b[0].sync, 0);
        }
    }

    // maxDatagramSize is the largest datagram sendDatagram takes now.
    fn maxDatagramSize(view self) : int unsafe {
        max(0, self.s[0].b[0].qc.maxDatagramSize() - quic.varintLen(self.s[0].id / 4))
    }

    fn isClosed(view self) : bool unsafe {
        lockBox(self.s[0].b);
        let c = self.s[0].closed || self.s[0].b[0].closed;
        unlockBox(self.s[0].b);
        c
    }

    // close ends the session: its CONNECT stream is finished.
    fn close(view self) unsafe {
        endSession(self.s);
        let ignored = await self.s[0].connect.finish();
    }

    fn clone(view self) : Session unsafe { sessionHandle(self.s) }

    fn drop(ref self) unsafe {
        let s = self.s;
        handleRelease(s[0].b);
        sessionRelease(s);
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("http3.Session({self.id()})"); }
}

// ---------------------------------------------------------------- clients

impl Client {
    // webtransport opens a WebTransport session at path on the server (the
    // connection must have been made with Options.webtransport).
    async fn webtransport(view self, str path, http.Headers headers = http.Headers.new()) : Session ! H3Error unsafe {
        let b = self.b;
        if !b[0].opts.webtransport { return H3Error.Unsupported("WebTransport (connect with Options.webtransport)"); }
        if !waitSettings(b, 5.s) { return H3Error.Protocol(H3_MISSING_SETTINGS, "no SETTINGS from the server"); }
        lockBox(b);
        let peer = b[0].peer;
        unlockBox(b);
        if !peer.webtransport || !peer.connectProtocol { return H3Error.Unsupported("WebTransport (the server does not offer it)"); }
        let st = await b[0].qc.openStream()?;
        var List<http.Header> fields = [
            http.Header { name: ":method", value: "CONNECT" },
            http.Header { name: ":protocol", value: "webtransport" },
            http.Header { name: ":scheme", value: "https" },
            http.Header { name: ":authority", value: self.authority },
            http.Header { name: ":path", value: path },
            http.Header { name: "sec-webtransport-http3-draft02", value: "1" },
        ];
        ref fields.append(lowerFields(headers));
        await st.writeAll(headersFrame(fields))?;
        var r = Reader.new(st);
        let head = (await readMessageHead(b, ref r))?;
        if head == null { return H3Error.Message("the CONNECT response ended before its headers"); }
        let (p, h) = splitFields(head, false)?;
        let status = p.status.parseInt().or(0);
        if status == 404 { return H3Error.NotFound; }
        if status < 200 || status > 299 { return H3Error.Refused(status); }
        var req = http.Request { method: "CONNECT", url: path, path: path, headers: h };
        let s = newSession(b, st, req);
        sessionRetain(s);
        let watcher = spawn watchConnect(s, r);
        addTask(b, watcher);
        sessionHandle(s)
    }
}

// clientBidiLoop accepts the server's bidirectional streams: only
// WebTransport streams are allowed.
async fn clientBidiLoop(*Box b) unsafe {
    defer boxRelease(b);
    loop {
        let st = match await b[0].qc.acceptStream() {
            Ok(s) => s,
            Err(e) => { return; },
        };
        let first = match await readVarintExact(st) {
            Ok(v) => v,
            Err(e) => { continue; },
        };
        if first == null { continue; }
        if first != WT_BIDI_SIGNAL {
            fail(b, H3_STREAM_CREATION_ERROR, "a server-initiated bidirectional stream");
            return;
        }
        let id = match await readVarintExact(st) {
            Ok(v) => v,
            Err(e) => { continue; },
        };
        if id == null { continue; }
        queueStream(b, st, id, false);
    }
}
