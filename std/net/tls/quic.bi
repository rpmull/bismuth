// TLS 1.3 under QUIC (RFC 9001). The handshake is the same state machine
// as over TCP, but there is no record layer: handshake messages travel in
// QUIC's CRYPTO frames at one of three encryption levels (Initial,
// Handshake, 1-RTT), and each traffic secret is handed to the QUIC
// connection, which derives its own packet protection keys from it.
// There is no middlebox compatibility mode (an empty legacy_session_id,
// no change_cipher_spec), no KeyUpdate message (QUIC has its own key
// update), and a fatal alert becomes a CONNECTION_CLOSE carrying it. Both
// sides carry their transport parameters in the quic_transport_parameters
// extension, and ALPN is required.
//
// std.net.quic sets Conn.quic to its hooks and runs quicClientHandshake
// or quicServerHandshake on a task of its own; the hooks wait for and
// queue CRYPTO bytes on the QUIC connection.

const EXT_QUIC_TRANSPORT_PARAMETERS = 0x39;

// The encryption levels, in the order the handshake moves through them.
const LEVEL_INITIAL = 0;
const LEVEL_HANDSHAKE = 1;
const LEVEL_APP = 2;

fn quicNoRecv(*u8 ctx, int level, int deadline, ref Buf into) : void ! net.NetError { tlsError("no QUIC connection") }
fn quicNoSend(*u8 ctx, int level, *u8 p, int n) {}
fn quicNoFlush(*u8 ctx) : void ! net.NetError {}
fn quicNoSecret(*u8 ctx, int level, bool write, int suite, view List<u8> secret) {}
fn quicNoAlert(*u8 ctx, int desc) {}

// QuicHooks connect a handshake to a QUIC connection. Each gets ctx back.
struct QuicHooks {
    *u8 ctx;
    // recv waits (until deadline, 0: none) for more CRYPTO bytes at a
    // level and appends them to into.
    fn(*u8, int, int, ref Buf) : void ! net.NetError recv = quicNoRecv;
    // send queues handshake bytes to go out at a level.
    fn(*u8, int, *u8, int) send = quicNoSend;
    // flush sends what was queued: a flight is complete.
    fn(*u8) : void ! net.NetError flush = quicNoFlush;
    // secret hands over the traffic secret of a level and direction
    // (write true: this side's), for the cipher suite.
    fn(*u8, int, bool, int, view List<u8>) secret = quicNoSecret;
    // alert reports the fatal alert the handshake ends with; QUIC closes
    // the connection with the error 0x100 + desc.
    fn(*u8, int) alert = quicNoAlert;
}

fn quicNone() : QuicHooks unsafe { QuicHooks { ctx: mem.null<u8>() } }

impl Conn {
    // quicReadHandshake is readHandshake under QUIC: the next whole
    // message from the CRYPTO stream of the current read level.
    fn quicReadHandshake(ref self) : List<u8> ! net.NetError unsafe {
        let q = self.quic;
        loop {
            let have = self.hs.len();
            if have >= 4 {
                let p = self.hs.data();
                let len = (int(p[1]) << 16) | (int(p[2]) << 8) | int(p[3]);
                if len > 65536 + 4096 { return ref self.fail(ALERT_DECODE_ERROR, "a handshake message of {len} bytes"); }
                if have >= 4 + len {
                    let msg = self.hs.list(0, 4 + len);
                    ref self.hs.consume(4 + len);
                    return msg;
                }
            }
            let recv = q.recv;
            recv(q.ctx, self.quicRead, self.deadline, ref self.hs)?;
        }
    }

    // quicSend hands one handshake message to the connection.
    fn quicSend(ref self, view List<u8> msg) unsafe {
        let q = self.quic;
        let send = q.send;
        send(q.ctx, self.quicWrite, msg.asSlice().data(), msg.len());
    }

    fn quicFlush(ref self) : void ! net.NetError {
        let q = self.quic;
        let flush = q.flush;
        flush(q.ctx)
    }

    fn quicAlert(ref self, int desc) {
        let q = self.quic;
        let alert = q.alert;
        alert(q.ctx, desc);
    }

    // useReadSecret and useWriteSecret move a direction to a TLS 1.3
    // traffic secret: new record protection over TCP; under QUIC, the
    // next encryption level, whose secret goes to the connection.
    fn useReadSecret(ref self, view Suite s, view List<u8> secret) : void ! net.NetError {
        if !self.quicMode { return ref self.setReadKey(cipher13(s, secret)); }
        let q = self.quic;
        if self.hs.len() != 0 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a handshake message spans a key change"); }
        self.quicRead += 1;
        let f = q.secret;
        f(q.ctx, self.quicRead, false, s.id, secret);
    }

    fn useWriteSecret(ref self, view Suite s, view List<u8> secret) {
        if !self.quicMode {
            ref self.setWriteKey(cipher13(s, secret));
            return;
        }
        let q = self.quic;
        self.quicWrite += 1;
        let f = q.secret;
        f(q.ctx, self.quicWrite, true, s.id, secret);
    }
}

// quicConn makes a connection whose handshake runs over QUIC through
// hooks, with this side's encoded transport parameters.
fn quicConn(bool server, QuicHooks hooks, List<u8> params, Duration timeout) : Conn {
    var c = connNew(-1, server);
    c.quicMode = true;
    c.quic = hooks;
    c.quicLocalParams = params;
    c.deadline = deadlineOf(timeout);
    c
}

// quicClientHandshake runs the client's side of a QUIC handshake with
// host as the name to verify; opts.alpn must not be empty.
fn quicClientHandshake(ref Conn c, view Options opts, str host) : void ! net.NetError {
    if opts.alpn.len() == 0 { return tlsError("QUIC needs an ALPN protocol"); }
    var p = clientParams(opts, host)?;
    // TLS 1.3 only, and only its suites
    var suites = List<int>();
    for s in p.suites { if isTls13Suite(s) { ref suites.push(s); } }
    if suites.len() == 0 { return tlsError("no TLS 1.3 cipher suite to offer"); }
    p.suites = suites;
    p.minVersion = VERSION_13;
    p.maxVersion = VERSION_13;
    p.quic = true;
    p.quicParams = c.quicLocalParams;
    c.serverName = p.name;
    ref clientHandshake(ref c, p)
}

// quicServerHandshake runs the server's side of a QUIC handshake. The
// options must name ALPN protocols.
fn quicServerHandshake(ref Conn c, view ServerConfig cfg) : void ! net.NetError unsafe {
    let o = cfg.options();
    if o.alpn.len() == 0 { return tlsError("QUIC needs an ALPN protocol"); }
    ref serverHandshake(ref c, o.deref()[0])
}

// quicInfo describes a QUIC connection's handshake once it is done.
fn quicInfo(view Conn c) : Info {
    Info {
        version: "TLSv1.3", cipherSuite: c.suite.name(), alpn: c.alpn, serverName: c.serverName,
        peerCertificates: c.peerCerts,
    }
}
