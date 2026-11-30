// Conn is one TLS connection's state: the socket (or, for tests, an
// in-memory transport), the record layer in both directions, the
// handshake message buffer and what the handshake decided. net.Stream
// holds a pointer to it once the handshake is done (its "ssl" field) and
// reads and writes through appRead and appWrite.
//
// Reading and writing may run on different tasks at once: they use
// separate state, and the read side takes the write side's lock for the
// records it must send itself (KeyUpdate replies, alerts).

const MAX_PLAIN = 16384;
const READ_CHUNK = 16384 + 2048 + 5;

struct Conn {
    i32 fd;                       // the socket, or -1 for the memory transport
    *int closing;                 // the stream's closing flag (net.waitFdUnless), or null
    bool server;
    int version = 0;              // VERSION_12 or VERSION_13 once known
    int deadline = 0;             // the handshake's deadline (core.nowNanos), 0 for none
    int readTimeout = 0;          // per wait after the handshake, ns (0: none)
    int writeTimeout = 0;
    bool noWait = false;          // closing: send what the socket takes now, no more
    bool done = false;            // the handshake finished
    Buf inBuf;                    // bytes received and not yet consumed as records
    int inUsed = 0;               // bytes of inBuf the last record took
    Cipher rd;
    Buf plain;                    // application data decrypted and not yet read
    int plainPos = 0;
    Buf hs;                       // handshake bytes not yet consumed
    bool peerClosed = false;      // close_notify (or the end of the stream) arrived
    str readFailure = "";         // a fatal error; every later read reports it
    int warnings = 0;
    Cipher wr;
    Buf out;                      // records waiting to be sent
    Buf hsOut;                    // handshake messages waiting to be sealed together
    bool sentClose = false;
    bool writeFailed = false;
    int maxSend = MAX_PLAIN;      // the largest plaintext record to send
    int lock = 0;
    crypto.Hash hash = .Sha256;   // TLS 1.3: the suite's hash, for KeyUpdate
    Suite suite = Suite { id: 0, aead: 0, hash: crypto.Hash.Sha256, tls13: true, kx: 0 };
    List<u8> readSecret = List<u8>();
    List<u8> writeSecret = List<u8>();
    Buf memIn;                    // the memory transport (fd < 0)
    int memPos = 0;
    Buf memOut;
    str alpn = "";
    str serverName = "";
    List<x509.Certificate> peerCerts = List<x509.Certificate>();
    bool ems = false;             // TLS 1.2: extended master secret in use
    int skipEarly = 0;            // bytes of rejected 0-RTT records still to skip
    bool quicMode = false;        // QUIC (quic.bi): no records, CRYPTO frames through quic
    QuicHooks quic = quicNone();
    int quicRead = 0;             // QUIC: the encryption level messages are read at
    int quicWrite = 0;            // and written at
    List<u8> quicLocalParams = List<u8>();   // QUIC: this side's transport parameters
    List<u8> quicPeerParams = List<u8>();    // and the peer's, from the handshake
}

fn connNew(i32 fd, bool server) : Conn {
    Conn {
        fd: fd, closing: mem.null<int>(), server: server, inBuf: Buf.withCapacity(READ_CHUNK), rd: Cipher.plain(), plain: Buf.new(),
        hs: Buf.new(), wr: Cipher.plain(), out: Buf.withCapacity(4096), hsOut: Buf.new(), memIn: Buf.new(), memOut: Buf.new(),
    }
}

// tlsError is the error every TLS failure becomes.
fn tlsError(str msg) : net.NetError { net.NetError.Tls(msg) }

fn leftUntil(int deadline) : int ! net.NetError {
    if deadline == 0 { return 0; }
    let left = deadline - core.nowNanos();
    if left <= 0 { return net.NetError.Timeout; }
    left
}

impl Conn {
    // waitNs is how long one wait for the socket may take now.
    fn waitNs(view self, bool write) : int ! net.NetError {
        if !self.done && self.deadline != 0 { return leftUntil(self.deadline); }
        write ? self.writeTimeout : self.readTimeout
    }

    // recv reads at most n bytes into p, waiting for some; 0 at the end of
    // the stream.
    unsafe fn recv(ref self, *u8 p, int n) : int ! net.NetError {
        if self.fd < 0 {
            let k = min(n, self.memIn.len() - self.memPos);
            if k > 0 {
                core.memcpy(p, mem.offset(self.memIn.data(), self.memPos), k);
                self.memPos += k;
            }
            return k;
        }
        loop {
            let r = net.c_recv(self.fd, p, n, 0);
            if r >= 0 { return r; }
            if !net.errWouldBlock(net.sockErr()) { return net.NetError.Closed; }
            net.waitFdUnless(self.fd, false, self.waitNs(false)?, self.closing)?;
        }
    }

    // sendAll writes the n bytes at p.
    unsafe fn sendAll(ref self, *u8 p, int n) : void ! net.NetError {
        if self.fd < 0 {
            ref self.memOut.raw(p, n);
            return;
        }
        var off = 0;
        while off < n {
            let w = net.c_send(self.fd, mem.offset(p, off), n - off, net.MSG_NOSIGNAL);
            if w > 0 {
                off += w;
                continue;
            }
            if w < 0 && !net.errWouldBlock(net.sockErr()) { return net.NetError.Closed; }
            if self.noWait { return net.NetError.Closed; }
            net.waitFdUnless(self.fd, true, self.waitNs(true)?, self.closing)?;
        }
    }

    // flush sends the records queued in out.
    fn flush(ref self) : void ! net.NetError unsafe {
        if self.quicMode { return ref self.quicFlush(); }
        ref self.sealHandshake();
        if self.out.len() == 0 { return; }
        let r = ref self.sendAll(self.out.data(), self.out.len());
        ref self.out.clear();
        if r.isErr() { self.writeFailed = true; }
        r
    }

    // queue adds records of type ct carrying the n bytes at p, split to
    // maxSend bytes each, to out.
    unsafe fn queue(ref self, int ct, *u8 p, int n) {
        if ct != CT_HANDSHAKE { ref self.sealHandshake(); }
        if n == 0 {
            ref self.wr.seal(ct, p, 0, ref self.out);
            return;
        }
        var off = 0;
        while off < n {
            let k = min(self.maxSend, n - off);
            ref self.wr.seal(ct, mem.offset(p, off), k, ref self.out);
            off += k;
        }
    }

    // queueCcs queues a change_cipher_spec record.
    fn queueCcs(ref self) unsafe {
        if self.quicMode { return; }
        var u8 one = 1;
        ref self.queue(CT_CHANGE_CIPHER_SPEC, mem.addr(one), 1);
    }

    fn queueList(ref self, int ct, view List<u8> b) unsafe { ref self.queue(ct, b.asSlice().data(), b.len()); }

    // queueHandshake queues one handshake message (whole: type, length,
    // body). The messages of a flight share records.
    fn queueHandshake(ref self, view List<u8> msg) {
        if self.quicMode {
            ref self.quicSend(msg);
            return;
        }
        ref self.hsOut.bytes(msg);
    }

    // sealHandshake seals the queued handshake messages into records.
    fn sealHandshake(ref self) unsafe {
        if self.hsOut.len() == 0 { return; }
        ref self.queue(CT_HANDSHAKE, self.hsOut.data(), self.hsOut.len());
        ref self.hsOut.clear();
    }

    // alert sends an alert now, ignoring failures (the connection is
    // usually being torn down).
    fn alert(ref self, int desc, bool fatal) unsafe {
        if self.writeFailed || self.sentClose { return; }
        if self.quicMode {
            // QUIC has no alerts but the fatal one its CONNECTION_CLOSE carries
            if fatal {
                ref self.quicAlert(desc);
                self.sentClose = true;
            }
            return;
        }
        var [2]u8 a;
        a[0] = fatal ? 2 : 1;
        a[1] = u8.wrap(desc);
        ref self.queue(CT_ALERT, mem.cast<u8>(mem.addr(a)), 2);
        let r = ref self.flush();
        if fatal || desc == ALERT_CLOSE_NOTIFY { self.sentClose = true; }
    }

    // fail sends a fatal alert and returns the error to report.
    fn fail(ref self, int desc, str msg) : net.NetError {
        ref self.alert(desc, true);
        tlsError(msg)
    }

    fn lockWrite(ref self) unsafe {
        while !core.atomicCas(mem.addr(self.lock), 0, 1) { core.sleepRaw(1000); }
    }

    fn unlockWrite(ref self) unsafe { core.atomicStore(mem.addr(self.lock), 0); }

    // readRecord reads and decrypts the next record. It returns its
    // content type and where its plaintext lies in inBuf (valid until the
    // next call), or type -1 at the end of the stream.
    fn readRecord(ref self) : (int, int, int) ! net.NetError {
        loop {
            let (ct, at, n) = ref self.readRecordOnce()?;
            if ct != -3 { return (ct, at, n); }
        }
    }

    // readRecordOnce is readRecord, with type -3 for a record skipped as
    // rejected early data.
    fn readRecordOnce(ref self) : (int, int, int) ! net.NetError unsafe {
        if self.inUsed > 0 {
            ref self.inBuf.consume(self.inUsed);
            self.inUsed = 0;
        }
        var need = 5;
        loop {
            let have = self.inBuf.len();
            if have >= 5 {
                let p = self.inBuf.data();
                let ct = int(p[0]);
                if ct < CT_CHANGE_CIPHER_SPEC || ct > CT_APPLICATION_DATA || p[1] != 3 {
                    return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "the peer is not speaking TLS (a record of type {ct})");
                }
                let len = (int(p[3]) << 8) | int(p[4]);
                let limit = self.rd.active() ? (self.rd.mode == MODE_TLS13 ? MAX_PLAIN + 256 : MAX_PLAIN + 2048) : MAX_PLAIN;
                if len > limit { return ref self.fail(ALERT_RECORD_OVERFLOW, "a record of {len} bytes"); }
                need = 5 + len;
                if have >= need { break; }
            }
            let space = max(READ_CHUNK, need - have);
            let dst = ref self.inBuf.spare(space);
            let n = ref self.recv(dst, space)?;
            if n == 0 {
                if have > 0 { return ref self.fail(ALERT_DECODE_ERROR, "the connection ended inside a record"); }
                return (-1, 0, 0);
            }
            ref self.inBuf.commit(n);
        }
        let p = self.inBuf.data();
        let len = need - 5;
        self.inUsed = need;
        let outer = int(p[0]);
        // TLS 1.3 never protects change_cipher_spec, and a peer that fails
        // during the handshake may send a plaintext alert; once the handshake
        // is done, every alert must be protected.
        let protect = self.rd.active() && !(self.rd.mode == MODE_TLS13 && !self.done && (outer == CT_CHANGE_CIPHER_SPEC || outer == CT_ALERT));
        if !protect {
            if self.rd.mode == MODE_TLS13 && outer != CT_APPLICATION_DATA && outer != CT_CHANGE_CIPHER_SPEC && outer != CT_ALERT {
                return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "an unprotected record of type {outer}");
            }
            return (outer, 5, len);
        }
        if self.rd.mode == MODE_TLS13 && outer != CT_APPLICATION_DATA {
            return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a protected record of type {outer}");
        }
        let (off, n, ct) = ref self.rd.open(p, mem.offset(p, 5), len);
        if off == -2 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a record of only padding"); }
        if off < 0 {
            // 0-RTT data sent with a ticket this server cannot use: skip
            // it, as RFC 8446 4.2.10 says, up to a budget
            if self.skipEarly >= len {
                self.skipEarly -= len;
                return (-3, 0, 0);
            }
            return ref self.fail(ALERT_BAD_RECORD_MAC, "a record failed authentication (bad_record_mac)");
        }
        self.skipEarly = 0;
        if n > MAX_PLAIN { return ref self.fail(ALERT_RECORD_OVERFLOW, "a record of {n} bytes of plaintext"); }
        (ct, 5 + off, n)
    }

    // gotAlert handles an alert record's two bytes: close_notify ends the
    // stream (returns false), other warnings of TLS 1.2 are skipped
    // (true), anything else is an error.
    fn gotAlert(ref self, int at, int n) : bool ! net.NetError unsafe {
        if n != 2 { return ref self.fail(ALERT_DECODE_ERROR, "a malformed alert"); }
        let p = self.inBuf.data();
        let level = int(p[at]);
        let desc = int(p[at + 1]);
        if desc == ALERT_CLOSE_NOTIFY {
            self.peerClosed = true;
            return false;
        }
        if desc == ALERT_USER_CANCELED || (level == 1 && self.version != VERSION_13) {
            self.warnings += 1;
            if self.warnings > 16 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "too many warning alerts"); }
            return true;
        }
        self.sentClose = true;
        tlsError("the peer sent the alert {alertName(desc)}")
    }

    // readHandshake returns the next handshake message, whole (type,
    // length, body). TLS 1.3's compatibility change_cipher_spec records
    // are skipped.
    fn readHandshake(ref self) : List<u8> ! net.NetError unsafe {
        if self.quicMode { return ref self.quicReadHandshake(); }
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
            let (ct, at, n) = ref self.readRecord()?;
            if ct == -1 { return tlsError("handshake failed: the peer closed the connection"); }
            if ct == CT_HANDSHAKE {
                if n == 0 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "an empty handshake record"); }
                ref self.hs.raw(mem.offset(self.inBuf.data(), at), n);
                continue;
            }
            if ct == CT_ALERT {
                if !ref self.gotAlert(at, n)? { return tlsError("handshake failed: the peer closed the connection"); }
                continue;
            }
            if ct == CT_CHANGE_CIPHER_SPEC && self.version != VERSION_12 && !self.done {
                let p = self.inBuf.data();
                if n != 1 || p[at] != 1 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a malformed change_cipher_spec"); }
                continue;
            }
            return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a record of type {ct} during the handshake");
        }
    }

    // expectCcs reads TLS 1.2's ChangeCipherSpec, which must come on a
    // message boundary.
    fn expectCcs(ref self) : void ! net.NetError unsafe {
        if self.hs.len() != 0 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "change_cipher_spec inside a handshake message"); }
        loop {
            let (ct, at, n) = ref self.readRecord()?;
            if ct == -1 { return tlsError("handshake failed: the peer closed the connection"); }
            if ct == CT_ALERT {
                if !ref self.gotAlert(at, n)? { return tlsError("handshake failed: the peer closed the connection"); }
                continue;
            }
            if ct != CT_CHANGE_CIPHER_SPEC { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "expected change_cipher_spec, got a record of type {ct}"); }
            let p = self.inBuf.data();
            if n != 1 || p[at] != 1 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a malformed change_cipher_spec"); }
            return;
        }
    }

    // setReadKey and setWriteKey switch a direction to new protection; a
    // key change must fall on a record boundary.
    fn setReadKey(ref self, Cipher c) : void ! net.NetError {
        if self.hs.len() != 0 { return ref self.fail(ALERT_UNEXPECTED_MESSAGE, "a handshake message spans a key change"); }
        self.rd = c;
    }

    fn setWriteKey(ref self, Cipher c) {
        ref self.sealHandshake();
        self.wr = c;
    }

    // appRead reads application data into p (at most n bytes); 0 at the
    // end of the stream.
    fn appRead(ref self, *u8 p, int n) : int ! net.NetError unsafe {
        if self.readFailure != "" { return tlsError(self.readFailure); }
        loop {
            let avail = self.plain.len() - self.plainPos;
            if avail > 0 {
                let k = min(avail, n);
                core.memcpy(p, mem.offset(self.plain.data(), self.plainPos), k);
                self.plainPos += k;
                if self.plainPos == self.plain.len() {
                    ref self.plain.clear();
                    self.plainPos = 0;
                }
                return k;
            }
            if self.peerClosed { return 0; }
            let r = ref self.readRecord();
            let (ct, at, len) = match r {
                Ok(v) => v,
                Err(e) => {
                    match e {
                        Tls(m) => { self.readFailure = m; },
                        _ => {},
                    }
                    return e;
                },
            };
            if ct == -1 {
                // the end of the stream without close_notify: the end, as
                // for plain TCP
                self.peerClosed = true;
                return 0;
            }
            if ct == CT_APPLICATION_DATA {
                if len == 0 { continue; }
                let src = mem.offset(self.inBuf.data(), at);
                let k = min(len, n);
                core.memcpy(p, src, k);
                if k < len { ref self.plain.raw(mem.offset(src, k), len - k); }
                return k;
            }
            match ref self.postHandshake(ct, at, len) {
                Ok(v) => {},
                Err(e) => {
                    match e {
                        Tls(m) => { self.readFailure = m; },
                        _ => {},
                    }
                    return e;
                },
            }
        }
    }

    // postHandshake handles a record other than application data after
    // the handshake.
    fn postHandshake(ref self, int ct, int at, int len) : void ! net.NetError unsafe {
        if ct == CT_ALERT {
            ref self.gotAlert(at, len)?;
            return;
        }
        if ct != CT_HANDSHAKE { return ref self.failLocked(ALERT_UNEXPECTED_MESSAGE, "a record of type {ct} after the handshake"); }
        ref self.hs.raw(mem.offset(self.inBuf.data(), at), len);
        while self.hs.len() >= 4 {
            let p = self.hs.data();
            let mlen = (int(p[1]) << 16) | (int(p[2]) << 8) | int(p[3]);
            if mlen > 65536 { return ref self.failLocked(ALERT_DECODE_ERROR, "a handshake message of {mlen} bytes"); }
            if self.hs.len() < 4 + mlen { return; }
            let typ = int(p[0]);
            let body = self.hs.list(4, 4 + mlen);
            ref self.hs.consume(4 + mlen);
            if self.version == VERSION_13 {
                if typ == HS_NEW_SESSION_TICKET && !self.server { continue; }
                if typ == HS_KEY_UPDATE {
                    if body.len() != 1 || body[0] > 1 { return ref self.failLocked(ALERT_DECODE_ERROR, "a malformed KeyUpdate"); }
                    if self.hs.len() != 0 { return ref self.failLocked(ALERT_UNEXPECTED_MESSAGE, "a message after KeyUpdate in its record"); }
                    self.readSecret = nextSecret(self.hash, self.readSecret);
                    self.rd = cipher13(self.suite, self.readSecret);
                    if body[0] == 1 {
                        ref self.lockWrite();
                        let r = ref self.sendKeyUpdate(false);
                        ref self.unlockWrite();
                        r?;
                    }
                    continue;
                }
                return ref self.failLocked(ALERT_UNEXPECTED_MESSAGE, "handshake message {typ} after the handshake");
            }
            // TLS 1.2: renegotiation is refused (RFC 5746 allows a
            // warning and going on)
            if (typ == HS_HELLO_REQUEST && !self.server) || (typ == HS_CLIENT_HELLO && self.server) {
                ref self.lockWrite();
                ref self.alert(ALERT_NO_RENEGOTIATION, false);
                ref self.unlockWrite();
                continue;
            }
            return ref self.failLocked(ALERT_UNEXPECTED_MESSAGE, "handshake message {typ} after the handshake");
        }
    }

    fn failLocked(ref self, int desc, str msg) : net.NetError unsafe {
        ref self.lockWrite();
        let e = ref self.fail(desc, msg);
        ref self.unlockWrite();
        e
    }

    // sendKeyUpdate sends a TLS 1.3 KeyUpdate and moves to the next write
    // key. The caller holds the write lock.
    fn sendKeyUpdate(ref self, bool requestPeer) : void ! net.NetError {
        var m = Buf.new();
        ref m.put8(HS_KEY_UPDATE);
        ref m.put24(1);
        ref m.put8(requestPeer ? 1 : 0);
        ref self.queueHandshake(m.toList());
        ref self.flush()?;
        self.writeSecret = nextSecret(self.hash, self.writeSecret);
        self.wr = cipher13(self.suite, self.writeSecret);
    }

    // appWrite sends all n bytes at p as application data.
    fn appWrite(ref self, *u8 p, int n) : int ! net.NetError unsafe {
        ref self.lockWrite();
        let r = ref self.appWriteLocked(p, n);
        ref self.unlockWrite();
        r
    }

    fn appWriteLocked(ref self, *u8 p, int n) : int ! net.NetError unsafe {
        if self.sentClose || self.writeFailed { return net.NetError.Closed; }
        // refresh the key long before AES-GCM's record limit (RFC 8446 5.5)
        if self.version == VERSION_13 && self.wr.seq > 0x800000 { ref self.sendKeyUpdate(false)?; }
        var off = 0;
        while off < n {
            // a flight of up to 64 KiB per send
            let k = min(n - off, 4 * MAX_PLAIN);
            ref self.queue(CT_APPLICATION_DATA, mem.offset(p, off), k);
            ref self.flush()?;
            off += k;
        }
        n
    }

    // closeNotify sends close_notify once, without waiting for a socket
    // that cannot take it now.
    fn closeNotify(ref self) unsafe {
        ref self.lockWrite();
        self.noWait = true;
        if self.done && !self.sentClose { ref self.alert(ALERT_CLOSE_NOTIFY, false); }
        self.sentClose = true;
        ref self.unlockWrite();
    }

    // closeNotifyNow sends close_notify unless another task is writing
    // (it may be stuck on a full socket): for closing while calls run.
    fn closeNotifyNow(ref self) unsafe {
        if !core.atomicCas(mem.addr(self.lock), 0, 1) { return; }
        self.noWait = true;
        if self.done && !self.sentClose { ref self.alert(ALERT_CLOSE_NOTIFY, false); }
        self.sentClose = true;
        ref self.unlockWrite();
    }

    // pending is the number of bytes a read can return without waiting
    // (1 for a record that may hold more).
    fn pending(view self) : int {
        let k = self.plain.len() - self.plainPos;
        if k > 0 { return k; }
        self.inBuf.len() > self.inUsed ? 1 : 0
    }
}
