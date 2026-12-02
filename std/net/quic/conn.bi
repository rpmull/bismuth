// Core is one connection's protocol state, without I/O: datagrams go in
// (recvDatagram), datagrams come out (pollDatagram), timers fire
// (onTimeout at nextTimeout()). The endpoint (endpoint.bi) feeds it from
// its socket under the connection's lock; the handshake task talks to it
// through the TLS hooks; streams and datagrams are read and written by
// the application's tasks.

const ST_HANDSHAKE = 0;
const ST_ESTABLISHED = 1;
const ST_CLOSING = 2;              // CONNECTION_CLOSE sent, waiting out 3 PTOs
const ST_DRAINING = 3;             // CONNECTION_CLOSE received, waiting out 3 PTOs
const ST_CLOSED = 4;

const CID_LEN = 8;                 // the length of every connection ID this side issues
const MIN_INITIAL_SIZE = 1200;     // datagrams carrying Initial packets are padded to this
const MAX_HELD = 32;               // packets kept until their keys (or the handshake's end) arrive
const CRYPTO_BUFFER_LIMIT = 131072;

// Frame types (RFC 9000 19, RFC 9221 4).
const FT_PADDING = 0x00;
const FT_PING = 0x01;
const FT_ACK = 0x02;
const FT_ACK_ECN = 0x03;
const FT_RESET_STREAM = 0x04;
const FT_STOP_SENDING = 0x05;
const FT_CRYPTO = 0x06;
const FT_NEW_TOKEN = 0x07;
const FT_STREAM = 0x08;
const FT_MAX_DATA = 0x10;
const FT_MAX_STREAM_DATA = 0x11;
const FT_MAX_STREAMS_BIDI = 0x12;
const FT_MAX_STREAMS_UNI = 0x13;
const FT_DATA_BLOCKED = 0x14;
const FT_STREAM_DATA_BLOCKED = 0x15;
const FT_STREAMS_BLOCKED_BIDI = 0x16;
const FT_STREAMS_BLOCKED_UNI = 0x17;
const FT_NEW_CONNECTION_ID = 0x18;
const FT_RETIRE_CONNECTION_ID = 0x19;
const FT_PATH_CHALLENGE = 0x1a;
const FT_PATH_RESPONSE = 0x1b;
const FT_CONNECTION_CLOSE = 0x1c;
const FT_CONNECTION_CLOSE_APP = 0x1d;
const FT_HANDSHAKE_DONE = 0x1e;
const FT_DATAGRAM = 0x30;
const FT_DATAGRAM_LEN = 0x31;

// Long header packet types.
const PT_INITIAL = 0;
const PT_ZERO_RTT = 1;
const PT_HANDSHAKE = 2;
const PT_RETRY = 3;

// ConnError is a connection error found while processing a packet: the
// transport error code, the frame type it was in, and why.
struct ConnError {
    int code;
    int frame = 0;
    str reason = "";
}

fn connErr(int code, int frame, str reason) : ConnError { ConnError { code: code, frame: frame, reason: reason } }

// Cid is a connection ID: one this side issued, or one the peer did.
struct Cid {
    int seq;
    List<u8> id;
    List<u8> resetToken;
    bool retired = false;
}

// Options are the transport settings of an endpoint's connections.
struct Options {
    Duration idleTimeout = 30.s;       // close a connection silent this long (the smaller of both sides')
    Duration keepAlive = 0.s;          // send a PING after this long without sending (0: never)
    Duration handshakeTimeout = 10.s;
    int maxStreamsBidi = 100;          // bidirectional streams the peer may have open at once
    int maxStreamsUni = 100;           // and unidirectional ones
    int streamWindow = 1048576;        // the receive window of each stream, in bytes
    int connectionWindow = 8388608;    // and of the connection as a whole
    int sendBuffer = 1048576;          // bytes a stream buffers before a write waits
    int maxDatagramSize = 65535;       // the largest DATAGRAM frame accepted; 0: none (not advertised)
    int datagramQueue = 256;           // received datagrams kept unread before the oldest is dropped
    int datagramSendBuffer = 1048576;  // bytes of datagrams queued to send before the oldest are dropped
    bool mtuDiscovery = true;          // probe for 1452-byte datagrams once connected
    Duration initialRtt = 333.ms;      // the RTT assumed until the first sample (RFC 9002 6.2.2)
    fn(time.Instant, int) : Shared<Controller> congestion = newReno;   // makes each connection's congestion controller (now, mtu)
}

// Core is the state of one connection.
struct Core {
    bool server;
    int state = ST_HANDSHAKE;
    Options opts;
    Params local = Params {};
    Params peer = Params {};
    bool havePeerParams = false;
    QuicError? err = null;             // why the connection ended (or is ending)

    // connection IDs and the path
    List<u8> scid;                     // this side's first ID
    List<u8> dcid;                     // the peer's ID packets go to
    List<u8> odcid;                    // the client's first destination ID
    List<u8> peerScid = List<u8>();    // the peer's first source ID
    List<u8> retryScid = List<u8>();
    bool retried = false;              // client: a Retry was accepted
    List<u8> token = List<u8>();       // client: the token Initials carry
    bool gotPeerScid = false;
    List<Cid> ourCids = List<Cid>();
    int ourCidSeq = 0;
    List<Cid> peerCids = List<Cid>();
    int peerCidSeq = 0;                // the sequence number of dcid
    int peerRetirePriorTo = 0;
    List<int> newCidPending = List<int>();
    List<int> retirePending = List<int>();
    List<u64> cidsAdded = List<u64>();     // for the endpoint's routing table
    List<u64> cidsRemoved = List<u64>();
    List<u8> resetKey;                 // the endpoint's key for stateless reset tokens
    net.Addr peerAddr;
    bool addrValidated = false;        // server: the client proved its address
    int bytesIn = 0;                   // before validation: datagram bytes received
    int bytesOut = 0;                  // and sent (3x limit)
    List<List<u8>> pathResponses = List<List<u8>>();

    // packet number spaces
    List<Space> spaces;
    List<Held> held = List<Held>();
    // 1-RTT key updates
    int keyPhase = 0;                  // the key phase bit of both directions' current keys
    Keys rxNext = Keys.none();
    Keys rxPrev = Keys.none();
    int rxPrevUntil = 0;
    int phaseRecvFirst = -1;           // the first packet received with the current keys
    int phaseStartPn = 0;              // the first packet sent with the current keys
    int phasePackets = 0;
    int keyUpdates = 0;
    int txGen = 0;                     // bumped whenever the 1-RTT sending keys change
    // 1-RTT packets left for the caller to seal (endpoint.bi transmitFrom):
    // while deferGen is txGen, seal frames them and lists them here
    int deferGen = -1;
    List<Deferred> deferred = List<Deferred>();

    // the handshake
    bool hsComplete = false;
    bool hsConfirmed = false;
    bool handshakeDonePending = false;
    str alpn = "";
    tls.Info tlsInfo = tls.Info { version: "", cipherSuite: "", alpn: "", serverName: "", peerCertificates: List<x509.Certificate>() };

    // flow control
    int maxData = 0;                   // the peer's limit on what this side sends
    int dataSent = 0;
    int localMaxData = 0;              // this side's limit on what the peer sends
    int dataRecv = 0;
    int dataRead = 0;
    bool maxDataPending = false;
    bool dataBlockedPending = false;

    // streams
    Map<int, *Strm> streams = Map<int, *Strm>();
    int nextBidi = 0;                  // streams this side opened, per kind
    int nextUni = 0;
    int peerMaxBidi = 0;               // how many the peer allows this side
    int peerMaxUni = 0;
    int localMaxBidi = 0;              // how many this side allows the peer
    int localMaxUni = 0;
    int peerBidi = 0;                  // how many the peer opened
    int peerUni = 0;
    int closedPeerBidi = 0;
    int closedPeerUni = 0;
    bool maxStreamsBidiPending = false;
    bool maxStreamsUniPending = false;
    List<int> acceptBidi = List<int>();
    List<int> acceptUni = List<int>();
    List<int> sendable = List<int>();  // streams with something to send, round robin
    List<int> ctlPending = List<int>();    // streams with control frames to send

    // datagrams (RFC 9221)
    List<List<u8>> dgIn = List<List<u8>>();
    DgQueue dgOut = DgQueue {};
    int dgDropped = 0;                 // received ones dropped unread
    int dgSendDropped = 0;             // queued ones dropped: the queue was full, or they no longer fit a packet

    // recovery (RFC 9002)
    int latestRtt = 333000000;         // before the first sample, all three are the initial RTT (as quinn's)
    int smoothedRtt = 333000000;
    int rttVar = 166500000;
    int minRtt = 333000000;
    bool rttSampled = false;
    int ptoCount = 0;
    int lossTimer = 0;
    int mds = 1200;                    // max datagram size in use
    Shared<Controller> cc;             // congestion control (congestion.bi)
    int cwnd = 12000;                  // cc's window, as of its last call
    int paceRate = 0;                  // and its pacing rate
    bool appLimited = false;           // the last send ran out of data while cc and the pacer had room
    bool ccBlocked = false;            // this send found data that cc or the pacer held back
    int inFlight = 0;
    int mtuProbePn = -1;
    int mtuProbes = 0;
    List<int> ackRanges = List<int>(); // recvAck's scratch: an ACK frame's ranges
    int paceTokens = 0;                // bytes the pacer lets go now
    int paceLast = 0;
    int paceAt = 0;                    // when the pacer allows the next packet, 0: not waiting

    // timers
    int idleNs = 0;
    int idleDeadline = 0;
    int closeDeadline = 0;
    int lastSendAe = 0;
    bool pingPending = false;
    bool sawPing = false;              // the packet being read had a PING (a probe): ACK it at once

    // closing
    int closeCode = 0;
    int closeFrame = 0;
    str closeReason = "";
    bool closeApp = false;
    bool closePending = false;

    // stats
    int packetsSent = 0;
    int packetsRecv = 0;
    int packetsLost = 0;
    int sentPastWindow = 0;            // ack-eliciting packets the window had no room for, probes aside
    int bytesSentTotal = 0;
    int bytesRecvTotal = 0;
}

// newCore makes a connection: a client's to peer (dcid its random first
// destination ID), or a server's for a client's first Initial.
fn newCore(bool server, Options opts, view net.Addr peer, List<u8> scid, List<u8> dcid, List<u8> odcid, view List<u8> resetKey, int now) : Core {
    var spaces = List<Space>();
    for l in 0..3 { ref spaces.push(Space.new(l)); }
    let build = opts.congestion;
    let cc = build(time.Instant { nanos: now }, 1200);
    var c = Core {
        server: server, opts: opts, scid: scid, dcid: dcid, odcid: odcid, resetKey: resetKey, peerAddr: peer, spaces: spaces, cc: cc,
    };
    let (ck, sk) = initialKeys(odcid);
    unsafe {
        let sp = c.spaces.slot(LEVEL_INITIAL);
        sp[0].rx = server ? ck : sk;
        sp[0].tx = server ? sk : ck;
    }
    ref c.ourCids.push(Cid { seq: 0, id: scid, resetToken: resetToken(resetKey, scid) });
    c.ourCidSeq = 1;
    ref c.cidsAdded.push(cidKey(scid));
    c.localMaxData = opts.connectionWindow;
    c.localMaxBidi = opts.maxStreamsBidi;
    c.localMaxUni = opts.maxStreamsUni;
    ref c.ccSync();
    if opts.initialRtt.nanos > 0 {
        c.smoothedRtt = opts.initialRtt.nanos;
        c.rttVar = opts.initialRtt.nanos / 2;
        c.latestRtt = opts.initialRtt.nanos;
        c.minRtt = opts.initialRtt.nanos;
    }
    c.idleNs = opts.idleTimeout.nanos;
    c.idleDeadline = now + (opts.handshakeTimeout.nanos > 0 ? opts.handshakeTimeout.nanos : 10000000000);
    c.local = Params {
        maxIdleTimeout: opts.idleTimeout.nanos / 1000000,
        maxUdpPayloadSize: 1472,
        initialMaxData: opts.connectionWindow,
        initialMaxStreamDataBidiLocal: opts.streamWindow,
        initialMaxStreamDataBidiRemote: opts.streamWindow,
        initialMaxStreamDataUni: opts.streamWindow,
        initialMaxStreamsBidi: opts.maxStreamsBidi,
        initialMaxStreamsUni: opts.maxStreamsUni,
        activeConnectionIdLimit: 4,
        maxAckDelay: 10,
        initialScid: scid,
        maxDatagramFrameSize: opts.maxDatagramSize > 0 ? opts.maxDatagramSize : -1,
    };
    if server {
        c.local.originalDcid = odcid;
        c.local.statelessResetToken = resetToken(resetKey, scid);
    }
    c
}

// cidKey is a connection ID of this side's (8 bytes) as the endpoint's
// routing key.
fn cidKey(view List<u8> id) : u64 {
    var u64 k = 0;
    for i in 0..min(8, id.len()) { k = (k << 8) | u64(id[i]); }
    k
}

// resetToken is the stateless reset token for one of this side's
// connection IDs: an HMAC under the endpoint's key, so the endpoint can
// make it again without the connection.
fn resetToken(view List<u8> key, view List<u8> cid) : List<u8> {
    var t = crypto.hmac(crypto.Hash.Sha256, key, cid);
    ref t.truncate(16);
    t
}

fn randomBytes(int n) : List<u8> { crypto.randomBytes(n).expect("quic: no random bytes") }

impl Core {
    fn isClosed(view self) : bool { self.state >= ST_CLOSING }

    // peerClosed: the connection ended with the peer's CONNECTION_CLOSE
    // (or a stateless reset).
    fn peerClosed(view self) : bool {
        let e = self.err;
        if e == null { return false; }
        match e {
            ConnectionClosed(c, r) => true,
            ApplicationClosed(c, r) => true,
            _ => false,
        }
    }

    // fail closes the connection for a protocol error found here.
    fn fail(ref self, view ConnError e) {
        if self.state >= ST_CLOSING { return; }
        ref self.startClose(e.code, e.frame, e.reason, false);
        self.err = QuicError.Transport(e.code, e.reason);
    }

    // startClose sends CONNECTION_CLOSE and enters the closing state.
    fn startClose(ref self, int code, int frame, str reason, bool app) {
        if self.state >= ST_CLOSING { return; }
        self.closeCode = code;
        self.closeFrame = frame;
        self.closeReason = reason;
        self.closeApp = app;
        self.closePending = true;
        self.state = ST_CLOSING;
        self.closeDeadline = core.nowNanos() + 3 * self.ptoBase();
        ref self.dropStreams();
    }

    // drain enters the draining state: the peer closed, nothing more is sent.
    fn drain(ref self, QuicError why) {
        if self.state >= ST_DRAINING { return; }
        if self.err == null { self.err = why; }
        self.state = ST_DRAINING;
        self.closePending = false;
        self.closeDeadline = core.nowNanos() + 3 * self.ptoBase();
        ref self.dropStreams();
    }

    // terminate ends the connection at once (idle timeout, endpoint gone).
    fn terminate(ref self, QuicError why) {
        if self.err == null { self.err = why; }
        self.state = ST_CLOSED;
        self.closePending = false;
        ref self.dropStreams();
    }

    // dropStreams wakes everything waiting on streams; their state stays
    // for reads of data already received.
    fn dropStreams(ref self) {
        ref self.sendable.clear();
        ref self.dgOut.clear();
    }

    // ---------------------------------------------------------------- receiving

    // recvDatagram processes one UDP datagram from the peer.
    fn recvDatagram(ref self, *u8 data, int n, view net.Addr from, int now) unsafe {
        if self.state == ST_DRAINING || self.state == ST_CLOSED { return; }
        self.bytesRecvTotal += n;
        if !self.addrValidated { self.bytesIn += n; }
        if self.state == ST_CLOSING {
            // answer with CONNECTION_CLOSE again
            self.closePending = true;
            return;
        }
        var off = 0;
        while off < n && self.state < ST_CLOSING {
            let used = ref self.recvPacket(mem.offset(data, off), n - off, from, now, false);
            if used <= 0 { break; }
            off += used;
        }
    }

    // recvPacket processes the packet at the start of p (len bytes left in
    // the datagram) and returns its length (0: drop the rest).
    fn recvPacket(ref self, *u8 p, int len, view net.Addr from, int now, bool fromHeld) : int unsafe {
        let b0 = int(p[0]);
        var level = LEVEL_APP;
        var pnOff = 0;
        var pktLen = len;
        if (b0 & 0x80) != 0 {
            if len < 7 { return 0; }
            let version = (int(p[1]) << 24) | (int(p[2]) << 16) | (int(p[3]) << 8) | int(p[4]);
            if version == 0 {
                if !self.server && !fromHeld { ref self.versionNegotiation(p, len); }
                return 0;
            }
            if version != QUIC_V1 || (b0 & 0x40) == 0 { return 0; }
            var r = tls.Rd.of(p, len);
            ref r.skip(5);
            let dcid = ref r.vec8();
            let scid = ref r.vec8();
            if r.bad || dcid.len() > 20 || scid.len() > 20 { return 0; }
            let typ = (b0 >> 4) & 3;
            if typ == PT_RETRY {
                if !self.server { ref self.retry(p, len, scid); }
                return 0;
            }
            if typ == PT_INITIAL {
                let tokenLen = getVarint(ref r);
                ref r.skip(tokenLen);
                level = LEVEL_INITIAL;
            } else if typ == PT_HANDSHAKE {
                level = LEVEL_HANDSHAKE;
            }
            let length = getVarint(ref r);
            if r.bad || r.pos + length > len { return 0; }
            pnOff = r.pos;
            pktLen = r.pos + length;
            if typ == PT_ZERO_RTT { return pktLen; }
            // the client takes the server's ID from its first packet
            if !self.server && !self.gotPeerScid {
                if typ != PT_INITIAL { return pktLen; }
            }
            if !self.gotPeerScid {
                // remembered after the packet authenticates
                self.peerScid = scid;
            } else if !self.server && !sameBytes(scid, self.peerScid) {
                return pktLen;
            }
        } else {
            if (b0 & 0x40) == 0 { return 0; }
            pnOff = 1 + CID_LEN;
            if len < pnOff + 1 { return 0; }
        }
        let sp = self.spaces.slot(level);
        if sp[0].discarded { return pktLen; }
        // 1-RTT packets wait for the handshake to end, when the peer's
        // transport parameters are known (RFC 9001 5.7)
        if !sp[0].rx.ready() || (level == LEVEL_APP && !self.hsComplete) {
            if !fromHeld && self.held.len() < MAX_HELD && !self.hsConfirmed {
                ref self.held.push(Held { level: level, data: Slice<u8>.fromRaw(p, pktLen).toList() });
            }
            return pktLen;
        }
        let pnLen = sp[0].rx.unprotectHeader(p, pktLen, pnOff);
        if pnLen == 0 { return pktLen; }
        var trunc = 0;
        for i in 0..pnLen { trunc = (trunc << 8) | int(p[pnOff + i]); }
        let pn = decodePn(sp[0].largestRecv, trunc, pnLen);
        let hdrLen = pnOff + pnLen;
        let b1 = int(p[0]);
        var flipped = false;
        var ok = false;
        if level == LEVEL_APP {
            let phase = (b1 >> 2) & 1;
            if self.rxPrev.ready() && now > self.rxPrevUntil { self.rxPrev = Keys.none(); }
            if phase == self.keyPhase {
                ok = sp[0].rx.open(p, hdrLen, pn, pktLen - hdrLen);
                if ok && self.phaseRecvFirst < 0 { self.phaseRecvFirst = pn; }
            } else if self.rxPrev.ready() && (self.phaseRecvFirst < 0 || pn < self.phaseRecvFirst) {
                ok = self.rxPrev.open(p, hdrLen, pn, pktLen - hdrLen);
            } else {
                if !self.rxNext.ready() { self.rxNext = nextKeys(sp[0].rx); }
                ok = self.rxNext.open(p, hdrLen, pn, pktLen - hdrLen);
                flipped = ok;
            }
        } else {
            ok = sp[0].rx.open(p, hdrLen, pn, pktLen - hdrLen);
        }
        if !ok {
            if level == LEVEL_APP { ref self.checkStatelessReset(p, len); }
            return pktLen;
        }
        // authenticated from here on
        let reserved = (b1 & 0x80) != 0 ? (b1 & 0x0c) : (b1 & 0x18);
        if reserved != 0 {
            ref self.fail(connErr(PROTOCOL_VIOLATION, 0, "reserved header bits set"));
            return 0;
        }
        if flipped { ref self.peerKeyUpdate(pn, now); }
        if sp[0].recvd.contains(pn) { return pktLen; }
        if level != LEVEL_INITIAL || self.server { self.addrValidated = self.addrValidated || level == LEVEL_HANDSHAKE; }
        if (b0 & 0x80) != 0 && !self.gotPeerScid {
            self.gotPeerScid = true;
            if !self.server { self.dcid = self.peerScid; }
        }
        // a server is done with Initial keys once the client sends Handshake packets
        if self.server && level == LEVEL_HANDSHAKE { ref self.discardSpace(LEVEL_INITIAL); }
        // a server follows a client that moved (NAT rebinding)
        if self.server && level == LEVEL_APP && pn > sp[0].largestRecv && !sameAddr(from, self.peerAddr) {
            self.peerAddr = from;
        }
        self.packetsRecv += 1;
        let payload = mem.offset(p, hdrLen);
        let plen = pktLen - hdrLen - TAG_LEN;
        if plen <= 0 {
            ref self.fail(connErr(PROTOCOL_VIOLATION, 0, "a packet without frames"));
            return 0;
        }
        let r = ref self.recvFrames(level, payload, plen, now);
        let ae = match r {
            Ok(v) => v,
            Err(e) => {
                ref self.fail(e);
                return 0;
            },
        };
        let s2 = self.spaces.slot(level);
        ref s2[0].recvd.add(pn, pn + 1);
        ref s2[0].recvd.dropOldest(32);
        let inOrder = pn == s2[0].largestRecv + 1;
        if pn > s2[0].largestRecv {
            s2[0].largestRecv = pn;
            s2[0].largestRecvTime = now;
        }
        if ae {
            s2[0].unacked += 1;
            // at once for the handshake, every second packet, a packet out
            // of order or a probe; else within a quarter of the RTT (at most
            // max_ack_delay), so a small window is not held up
            if level != LEVEL_APP || s2[0].unacked >= 2 || !inOrder || self.sawPing {
                s2[0].ackNow = true;
            } else if s2[0].ackDeadline == 0 {
                s2[0].ackDeadline = now + max(K_GRANULARITY, min(self.local.maxAckDelay * 1000000, self.smoothedRtt / 4));
            }
        }
        if self.state < ST_CLOSING { self.idleDeadline = now + self.idleTimeoutNs(); }
        pktLen
    }

    fn idleTimeoutNs(view self) : int {
        let t = self.idleLimitNs();
        t == 0 ? 1000000000 * 3600 * 24 * 365 : t
    }

    // idleLimitNs is the idle timeout in effect (0: none): the smaller of
    // both sides', the handshake timeout until the handshake is done, and
    // never shorter than three probe timeouts (RFC 9000 10.1), so a slow
    // RTT sample lengthens it.
    fn idleLimitNs(view self) : int {
        var t = self.idleNs;
        if self.havePeerParams && self.peer.maxIdleTimeout > 0 {
            let p = self.peer.maxIdleTimeout * 1000000;
            if t == 0 || p < t { t = p; }
        }
        if !self.hsComplete {
            let h = self.opts.handshakeTimeout.nanos;
            if h > 0 { t = h; }
        }
        // never shorter than three probe timeouts
        if t > 0 { t = max(t, 3 * self.ptoBase()); }
        t
    }

    // processHeld retries the packets that waited for keys.
    fn processHeld(ref self, int now) unsafe {
        if self.held.len() == 0 { return; }
        let list = self.held;
        self.held = List<Held>();
        for h in list {
            if self.state >= ST_CLOSING { return; }
            let hs = self.spaces.slot(h.level);
            if !hs[0].rx.ready() || (h.level == LEVEL_APP && !self.hsComplete) {
                if !hs[0].discarded { ref self.held.push(h); }
                continue;
            }
            var d = h.data;
            ref self.recvPacket(d.asSlice().data(), d.len(), self.peerAddr, now, true);
        }
    }

    // checkStatelessReset: a datagram that does not decrypt may be a
    // stateless reset, which ends with one of the peer's tokens.
    fn checkStatelessReset(ref self, *u8 p, int len) unsafe {
        if len < 21 { return; }
        let tail = Slice<u8>.fromRaw(mem.offset(p, len - 16), 16).toList();
        let pt = self.peer.statelessResetToken;
        var hit = pt != null && self.havePeerParams && crypto.constantTimeEqual(pt, tail);
        for c in self.peerCids {
            if !c.retired && crypto.constantTimeEqual(c.resetToken, tail) { hit = true; }
        }
        if hit { ref self.drain(QuicError.ConnectionClosed(NO_ERROR, "stateless reset")); }
    }

    // versionNegotiation: the server speaks none of this client's
    // versions (only version 1 is spoken, so any valid list ends it).
    fn versionNegotiation(ref self, *u8 p, int len) unsafe {
        if self.gotPeerScid || self.state != ST_HANDSHAKE { return; }
        var r = tls.Rd.of(p, len);
        ref r.skip(5);
        let dcid = ref r.vec8();
        let scid = ref r.vec8();
        if r.bad || !sameBytes(dcid, self.scid) || !sameBytes(scid, self.odcid) { return; }
        var versions = List<str>();
        while r.left() >= 4 {
            let v = get32(ref r);
            if v == QUIC_V1 { return; }
            ref versions.push("0x{v:x}");
        }
        ref self.terminate(QuicError.Refused("the server speaks only QUIC versions {versions.join(", ")}"));
    }

    // retry handles a Retry packet (RFC 9000 17.2.5): start again with the
    // token, to the server's new ID, once.
    fn retry(ref self, *u8 p, int len, view List<u8> scid) unsafe {
        if self.retried || self.gotPeerScid || len < 16 + 7 { return; }
        let tag = Slice<u8>.fromRaw(mem.offset(p, len - 16), 16).toList();
        if !crypto.constantTimeEqual(retryTag(self.odcid, p, len - 16), tag) { return; }
        var r = tls.Rd.of(p, len - 16);
        ref r.skip(5);
        let d = ref r.vec8();
        let s = ref r.vec8();
        let token = ref r.bytes(r.left());
        if r.bad || token.len() == 0 || sameBytes(s, self.odcid) { return; }
        self.retried = true;
        self.retryScid = s;
        self.token = token;
        self.dcid = s;
        let (ck, sk) = initialKeys(s);
        let sp = self.spaces.slot(LEVEL_INITIAL);
        sp[0].rx = sk;
        sp[0].tx = ck;
        // everything sent so far is gone: the ClientHello goes again
        ref self.forgetSent(LEVEL_INITIAL);
        sp[0].cryptoNext = 0;
        ref sp[0].cryptoRetx.clear();
    }

    // ---------------------------------------------------------------- frames

    // recvFrames processes a packet's frames and reports whether any is
    // ack-eliciting.
    fn recvFrames(ref self, int level, *u8 p, int n, int now) : bool ! ConnError unsafe {
        var r = tls.Rd.of(p, n);
        var ae = false;
        self.sawPing = false;
        while !r.isEmpty() {
            let typ = getVarint(ref r);
            if r.bad { return connErr(FRAME_ENCODING_ERROR, 0, "a truncated frame type"); }
            if typ == FT_PADDING {
                while r.pos < r.end && r.p[r.pos] == 0 { r.pos += 1; }
                continue;
            }
            if level != LEVEL_APP && typ != FT_PING && typ != FT_ACK && typ != FT_ACK_ECN && typ != FT_CRYPTO && typ != FT_CONNECTION_CLOSE {
                return connErr(PROTOCOL_VIOLATION, typ, "frame 0x{typ:x} outside 1-RTT packets");
            }
            if typ != FT_ACK && typ != FT_ACK_ECN && typ != FT_CONNECTION_CLOSE && typ != FT_CONNECTION_CLOSE_APP { ae = true; }
            if typ == FT_PING {
                self.sawPing = true;
            } else if typ == FT_ACK || typ == FT_ACK_ECN {
                ref self.recvAck(level, ref r, typ == FT_ACK_ECN, now)?;
            } else if typ == FT_CRYPTO {
                let off = getVarint(ref r);
                let len = getVarint(ref r);
                if r.bad || len > r.left() { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed CRYPTO frame"); }
                let data = mem.offset(r.p, r.pos);
                r.pos += len;
                ref self.recvCrypto(level, off, data, len)?;
            } else if typ >= FT_STREAM && typ <= 0x0f {
                let id = getVarint(ref r);
                let off = (typ & 4) != 0 ? getVarint(ref r) : 0;
                let len = (typ & 2) != 0 ? getVarint(ref r) : r.left();
                if r.bad || len > r.left() || off + len > VARINT_MAX { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed STREAM frame"); }
                let data = mem.offset(r.p, r.pos);
                r.pos += len;
                ref self.recvStream(id, off, data, len, (typ & 1) != 0)?;
            } else if typ == FT_RESET_STREAM {
                let id = getVarint(ref r);
                let code = getVarint(ref r);
                let size = getVarint(ref r);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed RESET_STREAM frame"); }
                ref self.recvReset(id, code, size)?;
            } else if typ == FT_STOP_SENDING {
                let id = getVarint(ref r);
                let code = getVarint(ref r);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed STOP_SENDING frame"); }
                ref self.recvStopSending(id, code)?;
            } else if typ == FT_NEW_TOKEN {
                let len = getVarint(ref r);
                ref r.skip(len);
                if r.bad || len == 0 { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed NEW_TOKEN frame"); }
                if self.server { return connErr(PROTOCOL_VIOLATION, typ, "NEW_TOKEN from a client"); }
            } else if typ == FT_MAX_DATA {
                let v = getVarint(ref r);
                ref self.setMaxData(v);
            } else if typ == FT_MAX_STREAM_DATA {
                let id = getVarint(ref r);
                let v = getVarint(ref r);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed MAX_STREAM_DATA frame"); }
                ref self.recvMaxStreamData(id, v)?;
            } else if typ == FT_MAX_STREAMS_BIDI || typ == FT_MAX_STREAMS_UNI {
                let v = getVarint(ref r);
                if v > MAX_STREAMS_LIMIT { return connErr(FRAME_ENCODING_ERROR, typ, "MAX_STREAMS {v}"); }
                if typ == FT_MAX_STREAMS_BIDI { self.peerMaxBidi = max(self.peerMaxBidi, v); } else { self.peerMaxUni = max(self.peerMaxUni, v); }
            } else if typ == FT_DATA_BLOCKED || typ == FT_STREAMS_BLOCKED_BIDI || typ == FT_STREAMS_BLOCKED_UNI {
                let v = getVarint(ref r);
            } else if typ == FT_STREAM_DATA_BLOCKED {
                let id = getVarint(ref r);
                let v = getVarint(ref r);
            } else if typ == FT_NEW_CONNECTION_ID {
                ref self.recvNewCid(ref r)?;
            } else if typ == FT_RETIRE_CONNECTION_ID {
                let seq = getVarint(ref r);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed RETIRE_CONNECTION_ID frame"); }
                ref self.recvRetireCid(seq)?;
            } else if typ == FT_PATH_CHALLENGE {
                let data = ref r.bytes(8);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed PATH_CHALLENGE frame"); }
                if self.pathResponses.len() < 4 { ref self.pathResponses.push(data); }
            } else if typ == FT_PATH_RESPONSE {
                // no challenges are sent: nothing to match
                ref r.skip(8);
            } else if typ == FT_CONNECTION_CLOSE || typ == FT_CONNECTION_CLOSE_APP {
                let code = getVarint(ref r);
                if typ == FT_CONNECTION_CLOSE { let ft = getVarint(ref r); }
                let rl = getVarint(ref r);
                let reason = ref r.bytes(rl);
                if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed CONNECTION_CLOSE frame"); }
                let text = core.strFromBytes(reason.asSlice().data(), reason.len());
                let why = typ == FT_CONNECTION_CLOSE ? QuicError.ConnectionClosed(code, text) : QuicError.ApplicationClosed(code, text);
                ref self.drain(why);
                return ae;
            } else if typ == FT_HANDSHAKE_DONE {
                if self.server { return connErr(PROTOCOL_VIOLATION, typ, "HANDSHAKE_DONE from a client"); }
                ref self.confirmHandshake();
            } else if typ == FT_DATAGRAM || typ == FT_DATAGRAM_LEN {
                let len = typ == FT_DATAGRAM_LEN ? getVarint(ref r) : r.left();
                if r.bad || len > r.left() { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed DATAGRAM frame"); }
                if self.opts.maxDatagramSize <= 0 || len > self.opts.maxDatagramSize {
                    return connErr(PROTOCOL_VIOLATION, typ, "a DATAGRAM frame of {len} bytes");
                }
                let data = ref r.bytes(len);
                if self.dgIn.len() >= max(1, self.opts.datagramQueue) {
                    ref self.dgIn.remove(0);
                    self.dgDropped += 1;
                }
                ref self.dgIn.push(data);
            } else {
                return connErr(FRAME_ENCODING_ERROR, typ, "unknown frame type 0x{typ:x}");
            }
            if r.bad { return connErr(FRAME_ENCODING_ERROR, typ, "a malformed frame 0x{typ:x}"); }
        }
        ae
    }

    // recvCrypto takes CRYPTO data at a level for the handshake.
    fn recvCrypto(ref self, int level, int off, *u8 data, int len) : void ! ConnError unsafe {
        let sp = self.spaces.slot(level);
        if off + len > sp[0].cryptoReasm.next + CRYPTO_BUFFER_LIMIT {
            return connErr(CRYPTO_BUFFER_EXCEEDED, FT_CRYPTO, "too much CRYPTO data ahead");
        }
        ref sp[0].cryptoReasm.add(off, data, len, ref sp[0].cryptoIn);
        if level == LEVEL_APP && self.hsComplete {
            // after the handshake only NewSessionTicket comes, and is not used
            while sp[0].cryptoIn.len() >= 4 {
                let h = sp[0].cryptoIn.at(0);
                let mlen = (int(h[1]) << 16) | (int(h[2]) << 8) | int(h[3]);
                if sp[0].cryptoIn.len() < 4 + mlen { break; }
                if int(h[0]) != tls.HS_NEW_SESSION_TICKET || self.server {
                    return connErr(PROTOCOL_VIOLATION, FT_CRYPTO, "handshake message {h[0]} after the handshake");
                }
                ref sp[0].cryptoIn.consume(4 + mlen);
            }
        }
    }

    // ---------------------------------------------------------------- connection IDs

    fn recvNewCid(ref self, ref tls.Rd r) : void ! ConnError unsafe {
        let seq = getVarint(ref r);
        let prior = getVarint(ref r);
        let len = ref r.get8();
        let id = ref r.bytes(len);
        let token = ref r.bytes(16);
        if r.bad || len < 1 || len > 20 || prior > seq { return connErr(FRAME_ENCODING_ERROR, FT_NEW_CONNECTION_ID, "a malformed NEW_CONNECTION_ID frame"); }
        if self.dcid.len() == 0 { return connErr(PROTOCOL_VIOLATION, FT_NEW_CONNECTION_ID, "NEW_CONNECTION_ID with a zero-length connection ID"); }
        var known = false;
        for c in self.peerCids {
            if c.seq == seq {
                if !sameBytes(c.id, id) { return connErr(PROTOCOL_VIOLATION, FT_NEW_CONNECTION_ID, "connection ID {seq} changed"); }
                known = true;
            }
        }
        if !known && seq >= self.peerRetirePriorTo {
            ref self.peerCids.push(Cid { seq: seq, id: id, resetToken: token });
        } else if !known {
            ref self.retirePending.push(seq);
        }
        if prior > self.peerRetirePriorTo {
            self.peerRetirePriorTo = prior;
            var i = 0;
            while i < self.peerCids.len() {
                if self.peerCids[i].seq < prior {
                    ref self.retirePending.push(self.peerCids[i].seq);
                    ref self.peerCids.remove(i);
                } else {
                    i += 1;
                }
            }
            if self.peerCidSeq < prior {
                // move to the lowest ID still active
                if self.peerCids.len() == 0 { return connErr(PROTOCOL_VIOLATION, FT_NEW_CONNECTION_ID, "every connection ID retired"); }
                var best = 0;
                for i in 0..self.peerCids.len() {
                    if self.peerCids[i].seq < self.peerCids[best].seq { best = i; }
                }
                ref self.retirePending.push(self.peerCidSeq);
                self.peerCidSeq = self.peerCids[best].seq;
                self.dcid = self.peerCids[best].id;
            }
        }
        if self.peerCids.len() > self.local.activeConnectionIdLimit {
            return connErr(CONNECTION_ID_LIMIT_ERROR, FT_NEW_CONNECTION_ID, "more connection IDs than allowed");
        }
    }

    fn recvRetireCid(ref self, int seq) : void ! ConnError {
        if seq >= self.ourCidSeq { return connErr(PROTOCOL_VIOLATION, FT_RETIRE_CONNECTION_ID, "retiring connection ID {seq}, never issued"); }
        for i in 0..self.ourCids.len() {
            if self.ourCids[i].seq == seq && !self.ourCids[i].retired {
                self.ourCids[i].retired = true;
                ref self.cidsRemoved.push(cidKey(self.ourCids[i].id));
                // keep the peer supplied
                ref self.issueCids();
            }
        }
    }

    // issueCids offers the peer new connection IDs up to its limit.
    fn issueCids(ref self) {
        if !self.havePeerParams || self.state >= ST_CLOSING { return; }
        var active = 0;
        for c in self.ourCids { if !c.retired { active += 1; } }
        let want = min(self.peer.activeConnectionIdLimit, 4);
        while active < want {
            let id = randomBytes(CID_LEN);
            let seq = self.ourCidSeq;
            self.ourCidSeq += 1;
            ref self.ourCids.push(Cid { seq: seq, id: id, resetToken: resetToken(self.resetKey, id) });
            ref self.cidsAdded.push(cidKey(id));
            ref self.newCidPending.push(seq);
            active += 1;
        }
    }

    // ---------------------------------------------------------------- the handshake

    // installSecret takes a traffic secret from TLS.
    fn installSecret(ref self, int level, bool write, int suite, view List<u8> secret, int now) unsafe {
        if self.state >= ST_CLOSING { return; }
        let k = packetKeys(suite, secret);
        let sp = self.spaces.slot(level);
        if write {
            sp[0].tx = k;
            self.txGen += 1;
        } else {
            sp[0].rx = k;
        }
        if !write { ref self.processHeld(now); }
    }

    // handshakeDone is called when TLS finished: the peer's transport
    // parameters are checked and the connection is established.
    fn handshakeDone(ref self, view List<u8> peerParams, view tls.Info info, int now) : void ! ConnError unsafe {
        let p = match decodeParams(peerParams, !self.server) {
            Ok(v) => v,
            Err(e) => { return connErr(TRANSPORT_PARAMETER_ERROR, 0, e); },
        };
        // the IDs both sides saw must be the ones the peer declares (RFC 9000 7.3)
        let is = p.initialScid;
        if is == null || !sameBytes(is, self.peerScid) { return connErr(TRANSPORT_PARAMETER_ERROR, 0, "initial_source_connection_id does not match"); }
        if !self.server {
            let od = p.originalDcid;
            if od == null || !sameBytes(od, self.odcid) { return connErr(TRANSPORT_PARAMETER_ERROR, 0, "original_destination_connection_id does not match"); }
            let rs = p.retryScid;
            if self.retried {
                if rs == null || !sameBytes(rs, self.retryScid) { return connErr(TRANSPORT_PARAMETER_ERROR, 0, "retry_source_connection_id does not match"); }
            } else if rs != null {
                return connErr(TRANSPORT_PARAMETER_ERROR, 0, "retry_source_connection_id without a Retry");
            }
            let tok = p.statelessResetToken;
            if tok != null { ref self.peerCids.push(Cid { seq: 0, id: self.dcid, resetToken: tok }); }
        } else {
            ref self.peerCids.push(Cid { seq: 0, id: self.dcid, resetToken: List<u8>() });
        }
        self.peer = p;
        self.havePeerParams = true;
        self.maxData = p.initialMaxData;
        self.peerMaxBidi = p.initialMaxStreamsBidi;
        self.peerMaxUni = p.initialMaxStreamsUni;
        self.hsComplete = true;
        self.alpn = info.alpn;
        self.tlsInfo = info;
        if self.state == ST_HANDSHAKE { self.state = ST_ESTABLISHED; }
        if self.server {
            // the server's handshake is confirmed once it completes (RFC 9001 4.1.2)
            self.handshakeDonePending = true;
            ref self.confirmHandshake();
        }
        ref self.issueCids();
        self.idleDeadline = now + self.idleTimeoutNs();
        ref self.processHeld(now);
    }

    // confirmHandshake drops the Handshake keys: neither side needs them.
    fn confirmHandshake(ref self) {
        if self.hsConfirmed { return; }
        self.hsConfirmed = true;
        ref self.discardSpace(LEVEL_INITIAL);
        ref self.discardSpace(LEVEL_HANDSHAKE);
        ref self.held.clear();
    }

    // discardSpace drops a level's keys and what it had in flight (RFC
    // 9001 4.9, RFC 9002 6.4).
    fn discardSpace(ref self, int level) unsafe {
        let sp = self.spaces.slot(level);
        if sp[0].discarded { return; }
        ref self.forgetSent(level);
        sp[0].discarded = true;
        sp[0].rx = Keys.none();
        sp[0].tx = Keys.none();
        self.txGen += 1;
        sp[0].ackNow = false;
        sp[0].unacked = 0;
        ref sp[0].cryptoOut.clear();
        sp[0].cryptoNext = 0;
        ref sp[0].cryptoRetx.clear();
        ref sp[0].cryptoIn.clear();
        self.ptoCount = 0;
        ref self.setLossTimer(core.nowNanos());
    }

    // forgetSent drops a space's packets in flight without declaring them lost.
    fn forgetSent(ref self, int level) unsafe {
        let sp = self.spaces.slot(level);
        for i in 0..sp[0].sent.len() {
            let pk = sp[0].sent.at(i);
            if pk[0].state == PKT_INFLIGHT && pk[0].inFlight { self.inFlight -= pk[0].size; }
        }
        sp[0].sentBase += sp[0].sent.len();
        ref sp[0].sent.clear();
        sp[0].aeInFlight = 0;
        sp[0].lossTime = 0;
        sp[0].probes = 0;
        if self.inFlight < 0 { self.inFlight = 0; }
    }

    // ---------------------------------------------------------------- key update

    // peerKeyUpdate: packet pn decrypted with the next keys, so the peer
    // updated; this side's sending keys follow (RFC 9001 6.2).
    fn peerKeyUpdate(ref self, int pn, int now) unsafe {
        let sp = self.spaces.slot(LEVEL_APP);
        self.rxPrev = sp[0].rx;
        self.rxPrevUntil = now + 3 * self.ptoBase();
        sp[0].rx = self.rxNext;
        self.rxNext = Keys.none();
        sp[0].tx = nextKeys(sp[0].tx);
        self.txGen += 1;
        self.keyPhase = 1 - self.keyPhase;
        self.phaseRecvFirst = pn;
        self.phaseStartPn = sp[0].nextPn;
        self.phasePackets = 0;
        self.keyUpdates += 1;
    }

    // canUpdateKeys: the handshake is confirmed and a packet sent with the
    // current keys was acknowledged (RFC 9001 6.1).
    fn canUpdateKeys(view self) : bool unsafe {
        let sp = self.spaces.slot(LEVEL_APP);
        self.hsConfirmed && sp[0].tx.ready() && sp[0].largestAcked >= self.phaseStartPn
    }

    // startKeyUpdate moves both directions to the next keys: this side
    // sends with them now and expects the peer to answer with them.
    fn startKeyUpdate(ref self, int now) unsafe {
        if !self.canUpdateKeys() { return; }
        let sp = self.spaces.slot(LEVEL_APP);
        sp[0].tx = nextKeys(sp[0].tx);
        self.txGen += 1;
        self.rxPrev = sp[0].rx;
        self.rxPrevUntil = now + 3 * self.ptoBase();
        sp[0].rx = self.rxNext.ready() ? self.rxNext : nextKeys(sp[0].rx);
        self.rxNext = Keys.none();
        self.keyPhase = 1 - self.keyPhase;
        self.phaseRecvFirst = -1;
        self.phaseStartPn = sp[0].nextPn;
        self.phasePackets = 0;
        self.keyUpdates += 1;
    }
}

fn sameBytes(view List<u8> a, view List<u8> b) : bool { tls.sameBytes(a, b) }

fn sameAddr(view net.Addr a, view net.Addr b) : bool unsafe {
    a.len == b.len && core.memcmp(mem.cast<u8>(mem.addr(a.bytes)), mem.cast<u8>(mem.addr(b.bytes)), int(a.len)) == 0
}
