// The application's handles: Endpoint, Connection and Stream. Each is a
// reference: copies share the object, and the last one going away
// closes it (an endpoint stops; a connection closes with code 0; a
// stream that was neither finished nor reset is finished, and a reader
// that stopped early sends STOP_SENDING).

// listen opens a server endpoint on "host:port" (":4433" for every
// interface, port 0 for any free one).
fn listen(str addr, ServerConfig cfg) : Endpoint ! QuicError unsafe {
    let o = cfg.tls.options();
    if o.alpn.len() == 0 { return QuicError.Tls("a QUIC server needs ALPN protocols (ServerOptions.alpn)"); }
    Endpoint { b: newEndpoint(addr, cfg, cfg.socket)? }
}

// endpoint opens a client endpoint (":0": any free port), which can make
// many connections from one socket.
fn endpoint(str addr = ":0", SocketOptions socket = {}) : Endpoint ! QuicError unsafe { Endpoint { b: newEndpoint(addr, null, socket)? } }

// connect opens a connection to "host:port" from an endpoint of its own
// (its socket sized by cfg.socket).
async fn connect(str addr, ClientConfig cfg = {}) : Connection ! QuicError unsafe {
    let ep = newEndpoint(":0", null, cfg.socket)?;
    let r = await connectOn(ep, addr, cfg);
    // the connection holds the endpoint now
    epRelease(ep);
    r
}

// Endpoint is a UDP socket with its connections.
struct Endpoint {
    priv *EpBox b;

    // connect opens a connection to "host:port" and waits for its handshake.
    async fn connect(view self, str addr, ClientConfig cfg = {}) : Connection ! QuicError { await connectOn(self.b, addr, cfg) }

    // accept waits (at most timeout; 0.s: no limit) for a client whose
    // handshake is done.
    async fn accept(view self, Duration timeout = 0.s) : Connection ! QuicError unsafe {
        let ep = self.b;
        if ep[0].server == null { return QuicError.Io("accept on a client endpoint"); }
        let deadline = deadlineOf(timeout);
        core.taskSyncLock(ep[0].sync);
        loop {
            if ep[0].closed {
                core.taskSyncUnlock(ep[0].sync);
                return QuicError.Closed;
            }
            if ep[0].acceptQ.len() > 0 {
                let c = ref ep[0].acceptQ.remove(0);
                core.taskSyncUnlock(ep[0].sync);
                let conn = connectionOf(c);
                connRelease(c);
                return conn;
            }
            let w = waitSlice(ep[0].sync, deadline);
            if w != 0 {
                core.taskSyncUnlock(ep[0].sync);
                return waitError(w);
            }
        }
    }

    // port is the bound UDP port.
    fn port(view self) : int unsafe { self.b[0].sock.port() }

    fn localAddr(view self) : net.Addr ! QuicError unsafe {
        match self.b[0].sock.localAddr() {
            Ok(a) => a,
            Err(e) => fromNet(e),
        }
    }

    // recvBufferSize and sendBufferSize are the UDP socket's kernel
    // buffers as the system granted them (SocketOptions asks; Linux caps
    // the request at net.core.rmem_max and wmem_max and reports twice what
    // it set aside, counting its bookkeeping).
    fn recvBufferSize(view self) : int ! QuicError unsafe {
        match self.b[0].sock.recvBufferSize() {
            Ok(n) => n,
            Err(e) => fromNet(e),
        }
    }

    fn sendBufferSize(view self) : int ! QuicError unsafe {
        match self.b[0].sock.sendBufferSize() {
            Ok(n) => n,
            Err(e) => fromNet(e),
        }
    }

    // connectionCount is the number of connections the endpoint has.
    fn connectionCount(view self) : int unsafe {
        core.taskSyncLock(self.b[0].sync);
        let n = self.b[0].conns.len();
        core.taskSyncUnlock(self.b[0].sync);
        n
    }

    fn clone(view self) : Endpoint unsafe {
        epRetain(self.b);
        Endpoint { b: self.b }
    }

    fn drop(ref self) unsafe { epRelease(self.b); }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("quic.Endpoint({self.port()})"); }
}

// connectionOf makes a handle for a connection.
fn connectionOf(*ConnBox c) : Connection unsafe {
    connRetain(c);
    epRetain(c[0].ep);
    core.atomicAdd(mem.addr(c[0].users), 1);
    Connection { c: c }
}

// releaseUser drops a Connection's or Stream's hold on a connection; the
// last one closes it.
fn releaseUser(*ConnBox c) unsafe {
    let ep = c[0].ep;
    if core.atomicAdd(mem.addr(c[0].users), -1) == 1 {
        lock(c);
        if c[0].core.state < ST_CLOSING { ref c[0].core.startClose(NO_ERROR, 0, "", true); }
        unlock(c);
        transmit(c);
        wake(c);
    }
    connRelease(c);
    epRelease(ep);
}

// Stats describe a connection's path and traffic.
struct Stats {
    Duration rtt;                  // the smoothed round-trip time
    Duration minRtt;
    int cwnd;                      // the congestion window, in bytes (the controller's window)
    int bytesInFlight;             // sent, not yet acknowledged or lost
    int pacingRate;                // the controller's pacing rate in bytes per second (0: derived from the window)
    int mtu;                       // the datagram size in use
    int packetsSent;
    int packetsReceived;
    int packetsLost;
    int sentPastWindow;            // packets that took bytes in flight past the window, other than probe timeout probes (RFC 9002 7.5): always 0
    int bytesSent;
    int bytesReceived;
    int keyUpdates;
    int datagramsDropped;          // queued datagrams dropped unsent (the queue was full, or the path shrank)
    bool retried;                  // client: the server asked for a Retry first
    Duration idleTimeout;          // the idle timeout in effect (0: none): the smaller of both sides', at least three probe timeouts
}

// Connection is one QUIC connection.
struct Connection {
    priv *ConnBox c;

    // openStream opens a bidirectional stream, waiting while the peer
    // allows no more (at most timeout; 0.s: no limit).
    async fn openStream(view self, Duration timeout = 0.s) : Stream ! QuicError { self.open(true, timeout) }

    // openUniStream opens a unidirectional (send-only) stream.
    async fn openUniStream(view self, Duration timeout = 0.s) : Stream ! QuicError { self.open(false, timeout) }

    priv fn open(view self, bool bidi, Duration timeout) : Stream ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        lock(c);
        loop {
            if c[0].core.state != ST_ESTABLISHED {
                let e = c[0].core.endError();
                unlock(c);
                return e;
            }
            let id = ref c[0].core.openStream(bidi);
            if id >= 0 {
                let s = streamOf(c, id);
                unlock(c);
                return s;
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return w == 1 ? QuicError.StreamLimit : QuicError.Cancelled;
            }
        }
    }

    // acceptStream waits for the peer to open a bidirectional stream.
    async fn acceptStream(view self, Duration timeout = 0.s) : Stream ! QuicError { self.accept(true, timeout) }

    // acceptUniStream waits for the peer to open a unidirectional stream
    // (receive-only on this side).
    async fn acceptUniStream(view self, Duration timeout = 0.s) : Stream ! QuicError { self.accept(false, timeout) }

    priv fn accept(view self, bool bidi, Duration timeout) : Stream ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        lock(c);
        loop {
            let q = bidi ? c[0].core.acceptBidi.len() : c[0].core.acceptUni.len();
            if q > 0 {
                let id = bidi ? (ref c[0].core.acceptBidi.remove(0)) : (ref c[0].core.acceptUni.remove(0));
                let st = c[0].core.streams.get(id);
                if st == null { continue; }
                st[0].opened = true;
                let s = streamOf(c, id);
                unlock(c);
                return s;
            }
            if c[0].core.state != ST_ESTABLISHED {
                let e = c[0].core.endError();
                unlock(c);
                return e;
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return waitError(w);
            }
        }
    }

    // sendDatagram sends data as one unreliable DATAGRAM frame (RFC 9221):
    // it may be lost, and is never sent twice. It waits in a queue of at
    // most Options.datagramSendBuffer bytes for congestion control to let
    // it go; a full queue drops its oldest datagrams to make room
    // (sendDatagramWait waits for room instead). TooLarge past
    // maxDatagramSize().
    fn sendDatagram(view self, view List<u8> data) : void ! QuicError unsafe {
        self.sendParts(mem.null<u8>(), 0, data.asSlice().data(), data.len(), 0, false)
    }

    // sendDatagramParts sends head followed by body as one datagram,
    // copied once into the send queue, so a protocol's prefix (HTTP/3's
    // quarter stream ID) needs no joined copy first.
    fn sendDatagramParts(view self, Slice<u8> head, Slice<u8> body) : void ! QuicError unsafe {
        self.sendParts(head.data(), head.len(), body.data(), body.len(), 0, false)
    }

    // sendDatagramWait is sendDatagram waiting for room in the send queue
    // (at most timeout; 0.s: no limit) rather than dropping older
    // datagrams.
    async fn sendDatagramWait(view self, view List<u8> data, Duration timeout = 0.s) : void ! QuicError unsafe {
        self.sendParts(mem.null<u8>(), 0, data.asSlice().data(), data.len(), deadlineOf(timeout), true)
    }

    // sendParts queues a datagram of hn bytes at head and bn at body;
    // wait: for room until deadline (0: no limit), else dropping the oldest.
    priv fn sendParts(view self, *u8 head, int hn, *u8 body, int bn, int deadline, bool wait) : void ! QuicError unsafe {
        let c = self.c;
        lock(c);
        loop {
            match c[0].core.checkDatagram(hn + bn) {
                Ok(v) => {},
                Err(e) => {
                    unlock(c);
                    return e;
                },
            }
            if !wait || c[0].core.datagramRoom(hn + bn) { break; }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return waitError(w);
            }
        }
        ref c[0].core.queueDatagram(head, hn, body, bn);
        unlock(c);
        transmit(c);
    }

    // datagramSendBufferSpace is how many bytes of datagrams the send queue
    // takes now without dropping any.
    fn datagramSendBufferSpace(view self) : int unsafe {
        lock(self.c);
        let n = max(0, self.c[0].core.opts.datagramSendBuffer - self.c[0].core.dgOut.bytes);
        unlock(self.c);
        n
    }

    // datagramBytesQueued is the bytes of datagrams waiting to be sent.
    fn datagramBytesQueued(view self) : int unsafe {
        lock(self.c);
        let n = self.c[0].core.dgOut.bytes;
        unlock(self.c);
        n
    }

    // recvDatagram waits for the next datagram from the peer.
    async fn recvDatagram(view self, Duration timeout = 0.s) : List<u8> ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        lock(c);
        loop {
            if c[0].core.dgIn.len() > 0 {
                let d = ref c[0].core.dgIn.remove(0);
                unlock(c);
                return d;
            }
            if c[0].core.state != ST_ESTABLISHED {
                let e = c[0].core.endError();
                unlock(c);
                return e;
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return waitError(w);
            }
        }
    }

    // maxDatagramSize is the largest datagram sendDatagram takes now; 0
    // when the peer accepts none.
    fn maxDatagramSize(view self) : int unsafe {
        lock(self.c);
        let n = self.c[0].core.peer.maxDatagramFrameSize < 0 ? 0 : self.c[0].core.maxDatagramPayload();
        unlock(self.c);
        n
    }

    // close closes the connection with an application error code and
    // reason; streams and waits on it end.
    fn close(view self, int code = 0, str reason = "") unsafe {
        let c = self.c;
        lock(c);
        if c[0].core.state < ST_CLOSING {
            ref c[0].core.startClose(code, 0, reason, true);
            c[0].core.err = QuicError.Closed;
        }
        unlock(c);
        transmit(c);
        wake(c);
    }

    // closed waits until the connection has ended and says why.
    async fn closed(view self, Duration timeout = 0.s) : QuicError ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        lock(c);
        loop {
            if c[0].core.state >= ST_CLOSING {
                let e = c[0].core.endError();
                unlock(c);
                return .Ok(e);
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return .Err(waitError(w)); // a timeout is the call's error
            }
        }
    }

    fn isClosed(view self) : bool unsafe {
        lock(self.c);
        let r = self.c[0].core.state >= ST_CLOSING;
        unlock(self.c);
        r
    }

    // remoteAddr is the peer's address.
    fn remoteAddr(view self) : net.Addr unsafe {
        lock(self.c);
        let a = self.c[0].core.peerAddr;
        unlock(self.c);
        a
    }

    // alpn is the protocol the handshake agreed on.
    fn alpn(view self) : str unsafe {
        lock(self.c);
        let a = self.c[0].core.alpn;
        unlock(self.c);
        a
    }

    // info describes the handshake (cipher suite, ALPN, SNI, the peer's
    // certificates).
    fn info(view self) : tls.Info unsafe {
        lock(self.c);
        let i = self.c[0].core.tlsInfo;
        unlock(self.c);
        i
    }

    fn stats(view self) : Stats unsafe {
        lock(self.c);
        let k = mem.addr(self.c[0].core);
        ref k[0].ccSync();
        let s = Stats {
            rtt: Duration { nanos: k[0].smoothedRtt }, minRtt: Duration { nanos: k[0].minRtt }, cwnd: k[0].cwnd,
            bytesInFlight: k[0].inFlight, pacingRate: k[0].paceRate, mtu: k[0].mds,
            packetsSent: k[0].packetsSent, packetsReceived: k[0].packetsRecv, packetsLost: k[0].packetsLost, sentPastWindow: k[0].sentPastWindow,
            bytesSent: k[0].bytesSentTotal, bytesReceived: k[0].bytesRecvTotal, keyUpdates: k[0].keyUpdates,
            datagramsDropped: k[0].dgSendDropped, retried: k[0].retried, idleTimeout: Duration { nanos: k[0].idleLimitNs() },
        };
        unlock(self.c);
        s
    }

    // withController calls f with the connection's congestion controller
    // (Options.congestion), under the connection's lock: what f reads or
    // changes is consistent, as long as f neither waits nor calls the
    // connection. `as` gives a controller of your own type back. The
    // window and pacing rate it leaves take effect at once: the
    // connection takes them again, restarts the pacer's wait and sends
    // what they allow. readController is the one for reading.
    fn withController(view self, fn(Shared<Controller>) f) unsafe {
        let c = self.c;
        lock(c);
        f(c[0].core.cc);
        ref c[0].core.ccSync();
        c[0].core.paceAt = 0;
        unlock(c);
        transmit(c);
    }

    // readController calls f with a view of the connection's congestion
    // controller when it is a T (quic.Controller: any), under the
    // connection's lock, and is false when it is not; f must neither wait
    // nor call the connection. It only reads, as quinn's
    // congestion_state(): the window and pacing rate are not taken again,
    // the pacer is left alone and nothing is sent.
    //
    //   let ok = c.readController((view Flow f) => print("window {f.bytes}"));
    fn readController<T: Controller>(view self, fn(view T) f) : bool unsafe {
        let c = self.c;
        lock(c);
        let cc = c[0].core.cc as T;
        let found = cc != null;
        if cc != null { f(cc); }
        unlock(c);
        found
    }

    // keyUpdate moves the connection to new packet protection keys (RFC
    // 9001 6); false when it cannot now (before the handshake is
    // confirmed, or while the last update is not yet acknowledged). Keys
    // are also updated by themselves every few million packets.
    fn keyUpdate(view self) : bool unsafe {
        let c = self.c;
        lock(c);
        let ok = c[0].core.canUpdateKeys();
        if ok {
            ref c[0].core.startKeyUpdate(core.nowNanos());
            c[0].core.pingPending = true;
        }
        unlock(c);
        transmit(c);
        ok
    }

    fn clone(view self) : Connection unsafe { connectionOf(self.c) }

    fn drop(ref self) unsafe { releaseUser(self.c); }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("quic.Connection({self.remoteAddr()})"); }
}

// streamOf makes a handle for a stream; the connection's lock is held.
fn streamOf(*ConnBox c, int id) : Stream unsafe {
    connRetain(c);
    epRetain(c[0].ep);
    core.atomicAdd(mem.addr(c[0].users), 1);
    let st = c[0].core.streams.get(id);
    if st != null { st[0].handles += 1; }
    Stream { c: c, id: id }
}

// Stream is one QUIC stream: bidirectional, or one direction of a
// unidirectional one.
struct Stream {
    priv *ConnBox c;
    int id;
    Duration readTimeout = 0.s;
    Duration writeTimeout = 0.s;

    fn isUni(view self) : bool { isUniId(self.id) }

    // read appends at most max bytes to buf, waiting until some arrive,
    // and returns how many: 0 at the end of the stream. StreamReset when
    // the peer reset it.
    async fn read(view self, ref List<u8> buf, int max = 65536) : int ! QuicError unsafe {
        if max <= 0 { return 0; }
        let c = self.c;
        let deadline = deadlineOf(self.readTimeout);
        let len = buf.len();
        ref buf.reserve(max);
        let dst = mem.offset(buf.asSlice().data(), len);
        lock(c);
        loop {
            let r = ref c[0].core.streamRead(self.id, dst, max);
            match r {
                Ok(n) => {
                    if n >= 0 {
                        let credit = c[0].core.maxDataPending || c[0].core.ctlPending.len() > 0;
                        unlock(c);
                        if n > 0 { mem.write(mem.addr(buf), 0, List<u8>.fromRaw(buf.asSlice().data(), len + n, buf.capacity())); }
                        if credit { transmit(c); }
                        return n;
                    }
                },
                Err(e) => {
                    unlock(c);
                    return e;
                },
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return waitError(w);
            }
        }
    }

    // readAll reads until the end of the stream.
    async fn readAll(view self, int limit = 1073741824) : List<u8> ! QuicError {
        var out = List<u8>();
        loop {
            let n = await self.read(ref out, 65536)?;
            if n == 0 { return out; }
            if out.len() > limit { return QuicError.TooLarge; }
        }
    }

    // readExact reads exactly n bytes; Closed if the stream ends first.
    async fn readExact(view self, int n) : List<u8> ! QuicError {
        var out = List<u8>.withCapacity(n);
        while out.len() < n {
            if await self.read(ref out, n - out.len())? == 0 { return QuicError.Closed; }
        }
        out
    }

    // readText reads until the end of the stream, as text.
    async fn readText(view self) : str ! QuicError unsafe {
        let b = await self.readAll()?;
        core.strFromBytes(b.asSlice().data(), b.len())
    }

    // write sends all of data, waiting while the stream's buffer is full
    // (the peer's flow control and the congestion window drain it).
    async fn write(view self, view List<u8> data) : int ! QuicError unsafe {
        self.writeRaw(data.asSlice().data(), data.len())?;
        data.len()
    }

    async fn writeAll(view self, view List<u8> data) : void ! QuicError unsafe { self.writeRaw(data.asSlice().data(), data.len()) }

    async fn writeText(view self, str s) : void ! QuicError unsafe { self.writeRaw(s.cstr(), s.len) }

    // writeRaw sends the n bytes at p.
    fn writeRaw(view self, *u8 p, int n) : void ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(self.writeTimeout);
        var off = 0;
        while off < n {
            lock(c);
            loop {
                let k = ref c[0].core.streamWrite(self.id, mem.offset(p, off), n - off);
                match k {
                    Ok(v) => {
                        if v > 0 {
                            off += v;
                            break;
                        }
                    },
                    Err(e) => {
                        unlock(c);
                        return e;
                    },
                }
                let w = waitSlice(c[0].sync, deadline);
                if w != 0 {
                    unlock(c);
                    return waitError(w);
                }
            }
            unlock(c);
            transmit(c);
        }
    }

    // finish ends the stream: the peer reads to the end of what was
    // written. It does not wait (see flush).
    async fn finish(view self) : void ! QuicError unsafe {
        let c = self.c;
        lock(c);
        let r = ref c[0].core.streamFinish(self.id);
        unlock(c);
        r?;
        transmit(c);
    }

    // flush waits until the peer has acknowledged everything written (and
    // the end, once finished).
    async fn flush(view self, Duration timeout = 0.s) : void ! QuicError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        lock(c);
        loop {
            if c[0].core.streamFlushed(self.id) {
                unlock(c);
                return;
            }
            if c[0].core.state != ST_ESTABLISHED {
                let e = c[0].core.endError();
                unlock(c);
                return e;
            }
            let w = waitSlice(c[0].sync, deadline);
            if w != 0 {
                unlock(c);
                return waitError(w);
            }
        }
    }

    // reset abandons sending (RESET_STREAM with an application code).
    fn reset(view self, int code = 0) unsafe {
        let c = self.c;
        lock(c);
        ref c[0].core.resetStream(self.id, code);
        unlock(c);
        transmit(c);
        wake(c);
    }

    // stopSending tells the peer this side reads no more (STOP_SENDING).
    fn stopSending(view self, int code = 0) unsafe {
        let c = self.c;
        lock(c);
        ref c[0].core.stopStream(self.id, code);
        unlock(c);
        transmit(c);
        wake(c);
    }

    fn setReadTimeout(ref self, Duration d) { self.readTimeout = d; }
    fn setWriteTimeout(ref self, Duration d) { self.writeTimeout = d; }

    // connection is the stream's connection.
    fn connection(view self) : Connection unsafe { connectionOf(self.c) }

    fn clone(view self) : Stream unsafe {
        let c = self.c;
        lock(c);
        var s = streamOf(c, self.id);
        unlock(c);
        s.readTimeout = self.readTimeout;
        s.writeTimeout = self.writeTimeout;
        s
    }

    fn drop(ref self) unsafe {
        let c = self.c;
        lock(c);
        let st = c[0].core.streams.get(self.id);
        if st != null {
            st[0].handles -= 1;
            if st[0].handles == 0 && c[0].core.state == ST_ESTABLISHED {
                // a stream left behind ends: written data is finished, and
                // what was not read is refused
                if st[0].canSend && !st[0].fin && st[0].resetCode < 0 { let ignored = ref c[0].core.streamFinish(self.id); }
                if st[0].canRecv && !st[0].readDone { ref c[0].core.stopStream(self.id, 0); }
            }
            ref c[0].core.maybeRemoveStream(self.id);
        }
        unlock(c);
        transmit(c);
        releaseUser(c);
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("quic.Stream({self.id})"); }
}
