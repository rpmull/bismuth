// The client side of the handshake: TLS 1.3 (RFC 8446) with a
// HelloRetryRequest when the server wants another group, and TLS 1.2
// (RFC 5246 with RFC 8422's ECDHE, RFC 7627's extended master secret and
// RFC 5746's renegotiation_info) when the server does not speak 1.3.

// ClientParams is what the handshake needs from Options, resolved once.
struct ClientParams {
    str name;                    // for SNI and verification
    bool sni;                    // name is a host name, not an IP address
    int minVersion;
    int maxVersion;
    List<str> alpn;
    VerifyMode mode;
    fn(view PeerInfo) : void ! str check;
    List<List<u8>> pins;
    *x509.Roots system;          // the system's anchors, or null
    x509.Roots custom;
    bool useCustom;
    CertifiedKey? clientCert;
    List<int> suites;            // offered cipher suites, both versions
    List<int> groups;            // offered groups, the first gets a key share
    bool quic = false;           // a QUIC handshake (quic.bi)
    List<u8> quicParams = List<u8>();   // its transport parameters
}

// hashBuf is the digest of a buffer's bytes.
fn hashBuf(crypto.Hash h, view Buf b) : List<u8> unsafe {
    var x = crypto.Hasher.new(h);
    ref x.updateRaw(b.data(), b.len());
    x.finish()
}

// message wraps a handshake body with its type and length.
fn message(int typ, view Buf body) : List<u8> {
    var m = Buf.withCapacity(body.len() + 4);
    ref m.put8(typ);
    ref m.put24(body.len());
    ref m.buf(body);
    m.toList()
}

// msgType is a whole handshake message's type.
fn msgType(view List<u8> msg) : int { int(msg[0]) }

// bodyOf reads a whole handshake message's body.
fn bodyOf(view List<u8> msg) : Rd unsafe { Rd.of(mem.offset(msg.asSlice().data(), 4), msg.len() - 4) }

// isIpLiteral: an IPv4 dotted quad or anything with a colon (IPv6).
fn isIpLiteral(str host) : bool { x509.parseIp(host) != null }

fn randomList(int n) : List<u8> ! net.NetError {
    match crypto.randomBytes(n) {
        Ok(b) => b,
        Err(e) => tlsError("no random bytes: {e}"),
    }
}

// clientHello builds a ClientHello.
fn clientHello(view ClientParams p, view List<u8> random, view List<u8> sid, view List<KxKey> shares, view List<u8> cookie) : List<u8> {
    let tls13 = p.maxVersion >= VERSION_13;
    let tls12 = p.minVersion <= VERSION_12;
    var b = Buf.new();
    ref b.put16(VERSION_12);
    ref b.bytes(random);
    ref b.vec8(sid);
    let cs = ref b.open16();
    if tls13 {
        for s in p.suites { if isTls13Suite(s) { ref b.put16(s); } }
    }
    if tls12 {
        for s in p.suites { if !isTls13Suite(s) { ref b.put16(s); } }
    }
    ref b.close16(cs);
    ref b.put8(1);
    ref b.put8(0);
    let ex = ref b.open16();
    if p.sni {
        ref b.put16(EXT_SERVER_NAME);
        let a = ref b.open16();
        let l = ref b.open16();
        ref b.put8(0);
        ref b.vec16(p.name.bytes());
        ref b.close16(l);
        ref b.close16(a);
    }
    if tls12 {
        ref b.put16(EXT_EC_POINT_FORMATS);
        ref b.put16(2);
        ref b.put8(1);
        ref b.put8(0);
        ref b.put16(EXT_EXTENDED_MASTER_SECRET);
        ref b.put16(0);
        ref b.put16(EXT_RENEGOTIATION_INFO);
        ref b.put16(1);
        ref b.put8(0);
    }
    ref b.put16(EXT_SUPPORTED_GROUPS);
    let g = ref b.open16();
    let gl = ref b.open16();
    for x in p.groups { ref b.put16(x); }
    ref b.close16(gl);
    ref b.close16(g);
    ref b.put16(EXT_SIGNATURE_ALGORITHMS);
    let sa = ref b.open16();
    let sl = ref b.open16();
    for s in verifySchemes() { ref b.put16(s); }
    ref b.close16(sl);
    ref b.close16(sa);
    if p.alpn.len() > 0 {
        ref b.put16(EXT_ALPN);
        let a = ref b.open16();
        let l = ref b.open16();
        for proto in p.alpn { ref b.vec8(proto.bytes()); }
        ref b.close16(l);
        ref b.close16(a);
    }
    if tls13 {
        ref b.put16(EXT_SUPPORTED_VERSIONS);
        let v = ref b.open16();
        let vl = ref b.open8();
        ref b.put16(VERSION_13);
        if tls12 { ref b.put16(VERSION_12); }
        ref b.close8(vl);
        ref b.close16(v);
        ref b.put16(EXT_KEY_SHARE);
        let k = ref b.open16();
        let kl = ref b.open16();
        for sh in shares {
            ref b.put16(kxGroup(sh));
            ref b.vec16(kxPublic(sh));
        }
        ref b.close16(kl);
        ref b.close16(k);
        if cookie.len() > 0 {
            ref b.put16(EXT_COOKIE);
            let c = ref b.open16();
            ref b.vec16(cookie);
            ref b.close16(c);
        }
    }
    if p.quic {
        ref b.put16(EXT_QUIC_TRANSPORT_PARAMETERS);
        ref b.vec16(p.quicParams);
    }
    ref b.close16(ex);
    message(HS_CLIENT_HELLO, b)
}

// ServerHello is a parsed ServerHello (or HelloRetryRequest).
struct ServerHello {
    List<u8> random;
    List<u8> sid;
    int suite;
    int version;            // from supported_versions, else the legacy version
    int shareGroup = -1;
    List<u8> share = List<u8>();
    List<u8> cookie = List<u8>();
    bool ems = false;
    bool renegInfo = false;
    str alpn = "";
    bool hrr = false;
}

fn parseServerHello(ref Conn c, view List<u8> msg) : ServerHello ! net.NetError unsafe {
    var r = bodyOf(msg);
    let legacy = ref r.get16();
    let random = ref r.bytes(32);
    let sid = ref r.vec8();
    let suite = ref r.get16();
    let comp = ref r.get8();
    var sh = ServerHello { random: random, sid: sid, suite: suite, version: legacy };
    sh.hrr = sameBytes(random, hrrRandom());
    if comp != 0 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose compression"); }
    if !r.isEmpty() {
        var ex = ref r.sub16();
        var seen = List<int>();
        while !ex.isEmpty() {
            let typ = ref ex.get16();
            var d = ref ex.sub16();
            if seen.contains(typ) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "extension {typ} twice in ServerHello"); }
            ref seen.push(typ);
            if typ == EXT_SUPPORTED_VERSIONS {
                sh.version = ref d.get16();
            } else if typ == EXT_KEY_SHARE {
                sh.shareGroup = ref d.get16();
                if !sh.hrr { sh.share = ref d.vec16(); }
            } else if typ == EXT_COOKIE {
                sh.cookie = ref d.vec16();
                if sh.cookie.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "an empty cookie"); }
            } else if typ == EXT_EXTENDED_MASTER_SECRET {
                sh.ems = true;
            } else if typ == EXT_RENEGOTIATION_INFO {
                let ri = ref d.vec8();
                if ri.len() != 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "a renegotiation_info with data on a new connection"); }
                sh.renegInfo = true;
            } else if typ == EXT_ALPN {
                var l = ref d.sub16();
                let proto = ref l.vec8();
                if !l.done() || proto.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ALPN extension"); }
                sh.alpn = core.strFromBytes(proto.asSlice().data(), proto.len());
            } else if typ == EXT_EC_POINT_FORMATS || typ == EXT_SERVER_NAME || typ == EXT_SESSION_TICKET || typ == EXT_RECORD_SIZE_LIMIT {
                ref d.skip(d.left());
            } else {
                return ref c.fail(ALERT_UNSUPPORTED_EXTENSION, "the server sent extension {typ}, which was not offered");
            }
            if !d.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ServerHello extension {typ}"); }
        }
        if !ex.done() { return ref c.fail(ALERT_DECODE_ERROR, "malformed ServerHello extensions"); }
    }
    if !r.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ServerHello"); }
    sh
}

// clientHandshake runs the client side of the handshake on c.
fn clientHandshake(ref Conn c, view ClientParams p) : void ! net.NetError unsafe {
    let tls13 = p.maxVersion >= VERSION_13;
    let random = randomList(32)?;
    // QUIC has no middlebox compatibility mode (RFC 9001 8.4)
    let sid = tls13 && !p.quic ? randomList(32)? : List<u8>();
    var shares = List<KxKey>();
    if tls13 { ref shares.push(kxGenerate(p.groups[0])?); }
    let ch = clientHello(p, random, sid, shares, List<u8>());
    var tr = Buf.new();
    ref tr.bytes(ch);
    // the first ClientHello's record says TLS 1.0, as most clients do
    c.wr.legacyMinor = 1;
    ref c.queueHandshake(ch);
    ref c.sealHandshake();
    c.wr.legacyMinor = 3;
    ref c.flush()?;
    var msg = ref c.readHandshake()?;
    if msgType(msg) != HS_SERVER_HELLO { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ServerHello, got message {msgType(msg)}"); }
    var sh = ref parseServerHello(ref c, msg)?;
    if sh.hrr {
        // HelloRetryRequest: the transcript starts again from a hash of
        // the first ClientHello
        if !tls13 || sh.version != VERSION_13 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a HelloRetryRequest outside TLS 1.3"); }
        let s = suiteOf(sh.suite);
        if s == null || !s.tls13 || !p.suites.contains(sh.suite) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose cipher suite {sh.suite}"); }
        if !sameBytes(sh.sid, sid) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server did not echo the session id"); }
        if sh.shareGroup < 0 && sh.cookie.len() == 0 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a HelloRetryRequest that changes nothing"); }
        if sh.shareGroup >= 0 {
            if !p.groups.contains(sh.shareGroup) || sh.shareGroup == kxGroup(shares[0]) {
                return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server asked for group {sh.shareGroup}");
            }
            shares = [kxGenerate(sh.shareGroup)?];
        }
        c.version = VERSION_13;
        let h = s.hash;
        var tr2 = Buf.new();
        ref tr2.put8(HS_MESSAGE_HASH);
        ref tr2.put24(h.size());
        ref tr2.bytes(hashBuf(h, tr));
        ref tr2.bytes(msg);
        let ch2 = clientHello(p, random, sid, shares, sh.cookie);
        ref tr2.bytes(ch2);
        tr = tr2;
        let hrrSuite = sh.suite;
        // the compatibility change_cipher_spec goes before the second
        // ClientHello
        ref c.queueCcs();
        ref c.queueHandshake(ch2);
        ref c.flush()?;
        msg = ref c.readHandshake()?;
        if msgType(msg) != HS_SERVER_HELLO { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ServerHello, got message {msgType(msg)}"); }
        sh = ref parseServerHello(ref c, msg)?;
        if sh.hrr { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "a second HelloRetryRequest"); }
        if sh.suite != hrrSuite || sh.version != VERSION_13 || !sameBytes(sh.sid, sid) {
            return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the ServerHello differs from the HelloRetryRequest");
        }
        ref tr.bytes(msg);
        return ref client13(ref c, p, sh, shares[0], tr, false);
    }
    ref tr.bytes(msg);
    if sh.version == VERSION_13 {
        if !tls13 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose TLS 1.3, which was not offered"); }
        if !sameBytes(sh.sid, sid) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server did not echo the session id"); }
        return ref client13(ref c, p, sh, shares[0], tr, sid.len() > 0);
    }
    if sh.version != VERSION_12 || p.minVersion > VERSION_12 {
        return ref c.fail(ALERT_PROTOCOL_VERSION, "the server chose protocol version 0x{sh.version:x}");
    }
    // a TLS 1.2 server resuming the session id this client made up for
    // TLS 1.3's compatibility mode would skip authentication
    if sid.len() > 0 && sameBytes(sh.sid, sid) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server resumes a session that does not exist"); }
    if tls13 && sameBytes(sh.random.asSlice().sub(24, 32).toList(), downgradeMarker()) {
        return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server signals a downgrade from TLS 1.3");
    }
    ref client12(ref c, p, sh, random, tr)
}

// verifyPeer checks the server's (or client's) certificate chain as p
// says.
fn verifyPeer(ref Conn c, view ClientParams p, view List<x509.Certificate> chain) : void ! net.NetError unsafe {
    if p.mode == VerifyMode.None { return; }
    if p.mode == VerifyMode.Pinned {
        let got = chain[0].spkiSha256();
        for want in p.pins {
            if sameBytes(got, want) { return; }
        }
        return ref c.fail(ALERT_BAD_CERTIFICATE, "certificate verify failed: the certificate's key is not pinned");
    }
    if p.mode == VerifyMode.Custom {
        let check = p.check;
        match check(PeerInfo { chain: chain, serverName: p.name }) {
            Ok(v) => { return; },
            Err(e) => { return ref c.fail(ALERT_BAD_CERTIFICATE, "certificate verify failed: {e}"); },
        }
    }
    let opts = x509.VerifyOptions { name: p.name, purpose: .ServerAuth };
    var r = x509.X509Error.UnknownIssuer(chain[0].subject.str());
    if p.useCustom {
        r = match x509.verify(chain[0], chain, p.custom, opts) {
            Ok(path) => { return; },
            Err(e) => e,
        };
    }
    if !mem.isNull(p.system) {
        r = match x509.verify(chain[0], chain, p.system[0], opts) {
            Ok(path) => { return; },
            Err(e) => e,
        };
        // no path to a root the system's store holds: Windows may trust a
        // root it fetches only when its own chain building needs it (#317)
        let unknown = match r {
            UnknownIssuer(s) => true,
            _ => false,
        };
        if unknown && x509.systemVerify(chain, p.name, .ServerAuth) { return; }
    }
    ref c.fail(certAlert(r), "certificate verify failed: {r.message()}")
}

// certAlert is the alert for a certificate that does not verify.
fn certAlert(view x509.X509Error e) : int {
    match e {
        Expired(s) => ALERT_CERTIFICATE_EXPIRED,
        NotYetValid(s) => ALERT_CERTIFICATE_EXPIRED,
        UnknownIssuer(s) => ALERT_UNKNOWN_CA,
        UnsupportedSignature(s) => ALERT_UNSUPPORTED_CERTIFICATE,
        UnhandledCritical(s) => ALERT_UNSUPPORTED_CERTIFICATE,
        _ => ALERT_BAD_CERTIFICATE,
    }
}

// readCertificates parses a Certificate message's chain (TLS 1.3 when
// tls13, with request context and per-certificate extensions).
fn readCertificates(ref Conn c, view List<u8> msg, bool tls13) : List<x509.Certificate> ! net.NetError unsafe {
    var r = bodyOf(msg);
    if tls13 {
        let ctx = ref r.vec8();
        if ctx.len() != 0 && !c.server { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a certificate request context from the server"); }
    }
    var list = ref r.sub24();
    var out = List<x509.Certificate>();
    while !list.isEmpty() {
        let der = ref list.vec24();
        if tls13 { let exts = ref list.vec16(); }
        if list.bad { break; }
        match x509.parse(der) {
            Ok(cert) => ref out.push(cert),
            Err(e) => { return ref c.fail(ALERT_BAD_CERTIFICATE, "cannot parse the peer's certificate: {e.message()}"); },
        }
    }
    if !list.done() || !r.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed Certificate message"); }
    out
}

// certificateMessage builds a Certificate message for a chain (empty
// for no certificate).
fn certificateMessage(view List<x509.Certificate> chain, bool tls13, view List<u8> context) : List<u8> {
    var b = Buf.new();
    if tls13 { ref b.vec8(context); }
    let l = ref b.open24();
    for cert in chain {
        ref b.vec24(cert.raw);
        if tls13 { ref b.put16(0); }
    }
    ref b.close24(l);
    message(HS_CERTIFICATE, b)
}

fn readSchemes(ref Rd r) : List<int> {
    var l = ref r.sub16();
    var out = List<int>();
    while l.left() >= 2 { ref out.push(ref l.get16()); }
    if !l.done() { r.bad = true; }
    out
}

// client13 finishes a TLS 1.3 handshake after the ServerHello; tr0 is
// the transcript through it. sendCcs sends the compatibility
// change_cipher_spec (RFC 8446 D.4) before the client's flight.
fn client13(ref Conn c, view ClientParams p, view ServerHello sh, view KxKey share, Buf tr0, bool sendCcs) : void ! net.NetError unsafe {
    var tr = tr0;
    let s = suiteOf(sh.suite);
    if s == null || !s.tls13 || !p.suites.contains(sh.suite) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose cipher suite {sh.suite}"); }
    if sh.shareGroup != kxGroup(share) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server's key share is for group {sh.shareGroup}"); }
    if sh.ems || sh.renegInfo || sh.alpn != "" { return ref c.fail(ALERT_UNSUPPORTED_EXTENSION, "TLS 1.2 extensions in a TLS 1.3 ServerHello"); }
    let shared = kxShared(share, sh.share);
    if shared == null { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a bad key share from the server"); }
    c.version = VERSION_13;
    c.suite = s;
    c.hash = s.hash;
    let h = s.hash;
    let sched = Schedule13.withShared(h, shared);
    let th = hashBuf(h, tr);
    let cHs = deriveSecret(h, sched.handshakeSecret, "c hs traffic", th);
    let sHs = deriveSecret(h, sched.handshakeSecret, "s hs traffic", th);
    ref c.useReadSecret(s, sHs)?;

    // EncryptedExtensions
    let ee = ref c.readHandshake()?;
    if msgType(ee) != HS_ENCRYPTED_EXTENSIONS { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected EncryptedExtensions, got message {msgType(ee)}"); }
    var r = bodyOf(ee);
    var ex = ref r.sub16();
    var gotParams = false;
    while !ex.isEmpty() {
        let typ = ref ex.get16();
        var d = ref ex.sub16();
        if typ == EXT_ALPN {
            var l = ref d.sub16();
            let proto = ref l.vec8();
            if !l.done() || proto.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ALPN extension"); }
            c.alpn = core.strFromBytes(proto.asSlice().data(), proto.len());
            if !p.alpn.contains(c.alpn) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose ALPN protocol {c.alpn}, which was not offered"); }
        } else if typ == EXT_RECORD_SIZE_LIMIT {
            let lim = ref d.get16();
            if lim < 64 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "record_size_limit {lim}"); }
            c.maxSend = min(MAX_PLAIN, lim - 1);
        } else if typ == EXT_SERVER_NAME || typ == EXT_SUPPORTED_GROUPS {
            ref d.skip(d.left());
        } else if typ == EXT_QUIC_TRANSPORT_PARAMETERS && p.quic {
            c.quicPeerParams = ref d.bytes(d.left());
            gotParams = true;
        } else {
            return ref c.fail(ALERT_UNSUPPORTED_EXTENSION, "the server sent extension {typ}, which was not offered");
        }
        if !d.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed extension {typ}"); }
    }
    if !ex.done() || !r.done() { return ref c.fail(ALERT_DECODE_ERROR, "malformed EncryptedExtensions"); }
    if p.quic {
        if !gotParams { return ref c.fail(ALERT_MISSING_EXTENSION, "the server sent no QUIC transport parameters"); }
        if c.alpn == "" { return ref c.fail(ALERT_NO_APPLICATION_PROTOCOL, "the server chose no ALPN protocol"); }
    }
    ref tr.bytes(ee);

    // CertificateRequest, Certificate, CertificateVerify
    var msg = ref c.readHandshake()?;
    var certReq = false;
    var reqContext = List<u8>();
    var reqSchemes = List<int>();
    if msgType(msg) == HS_CERTIFICATE_REQUEST {
        certReq = true;
        var cr = bodyOf(msg);
        reqContext = ref cr.vec8();
        var cx = ref cr.sub16();
        while !cx.isEmpty() {
            let typ = ref cx.get16();
            var d = ref cx.sub16();
            if typ == EXT_SIGNATURE_ALGORITHMS { reqSchemes = readSchemes(ref d); } else { ref d.skip(d.left()); }
            if !d.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed CertificateRequest"); }
        }
        if !cx.done() || !cr.done() || reqSchemes.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "a malformed CertificateRequest"); }
        ref tr.bytes(msg);
        msg = ref c.readHandshake()?;
    }
    if msgType(msg) != HS_CERTIFICATE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Certificate, got message {msgType(msg)}"); }
    let chain = ref readCertificates(ref c, msg, true)?;
    if chain.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "the server sent no certificate"); }
    ref tr.bytes(msg);
    ref verifyPeer(ref c, p, chain)?;
    c.peerCerts = chain;
    let cv = ref c.readHandshake()?;
    if msgType(cv) != HS_CERTIFICATE_VERIFY { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected CertificateVerify, got message {msgType(cv)}"); }
    ref checkCertificateVerify(ref c, cv, chain[0], hashBuf(h, tr), true)?;
    ref tr.bytes(cv);

    // Finished
    let fin = ref c.readHandshake()?;
    if msgType(fin) != HS_FINISHED { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Finished, got message {msgType(fin)}"); }
    let want = finishedData(h, sHs, hashBuf(h, tr));
    var fr = bodyOf(fin);
    let got = ref fr.bytes(fin.len() - 4);
    if !crypto.constantTimeEqual(want, got) { return ref c.fail(ALERT_DECRYPT_ERROR, "the server's Finished does not verify"); }
    ref tr.bytes(fin);
    let th2 = hashBuf(h, tr);
    let cAp = deriveSecret(h, sched.masterSecret, "c ap traffic", th2);
    let sAp = deriveSecret(h, sched.masterSecret, "s ap traffic", th2);
    ref c.useReadSecret(s, sAp)?;

    // our flight: a compatibility change_cipher_spec, then under the
    // handshake key the client certificate if asked for and Finished
    if sendCcs { ref c.queueCcs(); }
    ref c.useWriteSecret(s, cHs);
    if certReq {
        var ck = p.clientCert;
        var scheme = -1;
        if ck != null {
            scheme = pickScheme(ck.key, reqSchemes, true, true);
            if scheme < 0 { ck = null; }
        }
        let empty = List<x509.Certificate>();
        let cm = certificateMessage(ck != null ? ck.chain : empty, true, reqContext);
        ref c.queueHandshake(cm);
        ref tr.bytes(cm);
        if ck != null {
            let content = cvContent(false, hashBuf(h, tr));
            let sig = signScheme(scheme, ck.key, content)?;
            var b = Buf.new();
            ref b.put16(scheme);
            ref b.vec16(sig);
            let m = message(HS_CERTIFICATE_VERIFY, b);
            ref c.queueHandshake(m);
            ref tr.bytes(m);
        }
    }
    var fb = Buf.new();
    ref fb.bytes(finishedData(h, cHs, hashBuf(h, tr)));
    ref c.queueHandshake(message(HS_FINISHED, fb));
    ref c.useWriteSecret(s, cAp);
    ref c.flush()?;
    c.readSecret = sAp;
    c.writeSecret = cAp;
}

// checkCertificateVerify checks a TLS 1.3 CertificateVerify from the
// server (fromServer) or the client against the transcript hash.
fn checkCertificateVerify(ref Conn c, view List<u8> cv, view x509.Certificate leaf, view List<u8> thash, bool fromServer) : void ! net.NetError unsafe {
    var r = bodyOf(cv);
    let scheme = ref r.get16();
    let sig = ref r.vec16();
    if !r.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed CertificateVerify"); }
    // PKCS#1 v1.5 is for certificates only in TLS 1.3
    if !verifySchemes().contains(scheme) || scheme == SIG_RSA_PKCS1_SHA256 || scheme == SIG_RSA_PKCS1_SHA384 || scheme == SIG_RSA_PKCS1_SHA512 {
        return ref c.fail(ALERT_ILLEGAL_PARAMETER, "signature scheme 0x{scheme:x} in CertificateVerify");
    }
    let key = match leaf.publicKey() {
        Ok(k) => k,
        Err(e) => { return ref c.fail(ALERT_UNSUPPORTED_CERTIFICATE, "the peer's key: {e.message()}"); },
    };
    if !verifyScheme(scheme, key, cvContent(fromServer, thash), sig) {
        return ref c.fail(ALERT_DECRYPT_ERROR, "the CertificateVerify signature does not verify");
    }
}

fn client12(ref Conn c, view ClientParams p, view ServerHello sh, view List<u8> clientRandom, Buf tr0) : void ! net.NetError unsafe {
    var tr = tr0;
    let s = suiteOf(sh.suite);
    if s == null || s.tls13 || !p.suites.contains(sh.suite) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose cipher suite {sh.suite}"); }
    if sh.alpn != "" && !p.alpn.contains(sh.alpn) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose ALPN protocol {sh.alpn}, which was not offered"); }
    c.version = VERSION_12;
    c.suite = s;
    c.alpn = sh.alpn;
    c.ems = sh.ems;
    let h = s.hash;

    // Certificate
    var msg = ref c.readHandshake()?;
    if msgType(msg) != HS_CERTIFICATE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Certificate, got message {msgType(msg)}"); }
    let chain = ref readCertificates(ref c, msg, false)?;
    if chain.len() == 0 { return ref c.fail(ALERT_DECODE_ERROR, "the server sent no certificate"); }
    ref tr.bytes(msg);
    ref verifyPeer(ref c, p, chain)?;
    c.peerCerts = chain;
    let leafKey = match chain[0].publicKey() {
        Ok(k) => k,
        Err(e) => { return ref c.fail(ALERT_UNSUPPORTED_CERTIFICATE, "the server's key: {e.message()}"); },
    };
    let keyOk = match leafKey {
        Rsa(k) => s.kx == KX_ECDHE_RSA,
        P256(k) => s.kx == KX_ECDHE_ECDSA,
        P384(k) => s.kx == KX_ECDHE_ECDSA,
        Ed25519(k) => s.kx == KX_ECDHE_ECDSA,
        _ => false,
    };
    if !keyOk { return ref c.fail(ALERT_UNSUPPORTED_CERTIFICATE, "the server's key does not suit {s.name()}"); }

    // ServerKeyExchange
    let ske = ref c.readHandshake()?;
    if msgType(ske) != HS_SERVER_KEY_EXCHANGE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ServerKeyExchange, got message {msgType(ske)}"); }
    var r = bodyOf(ske);
    let curveType = ref r.get8();
    let group = ref r.get16();
    let point = ref r.vec8();
    let paramsLen = r.pos;
    let scheme = ref r.get16();
    let sig = ref r.vec16();
    if !r.done() || curveType != 3 { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ServerKeyExchange"); }
    if !p.groups.contains(group) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the server chose group {group}"); }
    if !verifySchemes().contains(scheme) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "signature scheme 0x{scheme:x} in ServerKeyExchange"); }
    var signed = Buf.new();
    ref signed.bytes(clientRandom);
    ref signed.bytes(sh.random);
    ref signed.raw(mem.offset(ske.asSlice().data(), 4), paramsLen);
    if !verifyScheme(scheme, leafKey, signed.toList(), sig) { return ref c.fail(ALERT_DECRYPT_ERROR, "the ServerKeyExchange signature does not verify"); }
    ref tr.bytes(ske);

    // CertificateRequest, ServerHelloDone
    msg = ref c.readHandshake()?;
    var certReq = false;
    var reqSchemes = List<int>();
    if msgType(msg) == HS_CERTIFICATE_REQUEST {
        certReq = true;
        var cr = bodyOf(msg);
        let types = ref cr.vec8();
        reqSchemes = readSchemes(ref cr);
        let cas = ref cr.vec16();
        if !cr.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed CertificateRequest"); }
        ref tr.bytes(msg);
        msg = ref c.readHandshake()?;
    }
    if msgType(msg) != HS_SERVER_HELLO_DONE || msg.len() != 4 { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ServerHelloDone, got message {msgType(msg)}"); }
    ref tr.bytes(msg);

    // our flight
    let mine = kxGenerate(group)?;
    let pms = kxShared(mine, point);
    if pms == null { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a bad key share from the server"); }
    var ck = p.clientCert;
    var cscheme = -1;
    if certReq {
        if ck != null {
            cscheme = pickScheme(ck.key, reqSchemes, false, true);
            if cscheme < 0 { ck = null; }
        }
        let empty = List<x509.Certificate>();
        let cm = certificateMessage(ck != null ? ck.chain : empty, false, List<u8>());
        ref c.queueHandshake(cm);
        ref tr.bytes(cm);
    }
    var kb = Buf.new();
    ref kb.vec8(kxPublic(mine));
    let cke = message(HS_CLIENT_KEY_EXCHANGE, kb);
    ref c.queueHandshake(cke);
    ref tr.bytes(cke);
    let master = c.ems
        ? prf12(h, pms, "extended master secret", hashBuf(h, tr), 48)
        : prf12(h, pms, "master secret", concat(clientRandom, sh.random), 48);
    if certReq && ck != null {
        let sigv = signScheme(cscheme, ck.key, tr.toList())?;
        var b = Buf.new();
        ref b.put16(cscheme);
        ref b.vec16(sigv);
        let m = message(HS_CERTIFICATE_VERIFY, b);
        ref c.queueHandshake(m);
        ref tr.bytes(m);
    }
    let (clientC, serverC) = keys12(s, master, clientRandom, sh.random);
    ref c.queueCcs();
    ref c.setWriteKey(clientC);
    var fb = Buf.new();
    ref fb.bytes(prf12(h, master, "client finished", hashBuf(h, tr), 12));
    let fin = message(HS_FINISHED, fb);
    ref c.queueHandshake(fin);
    ref tr.bytes(fin);
    ref c.flush()?;

    // the server's change_cipher_spec and Finished
    ref c.expectCcs()?;
    ref c.setReadKey(serverC)?;
    let sfin = ref c.readHandshake()?;
    if msgType(sfin) != HS_FINISHED { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Finished, got message {msgType(sfin)}"); }
    let want = prf12(h, master, "server finished", hashBuf(h, tr), 12);
    var sr = bodyOf(sfin);
    if !crypto.constantTimeEqual(want, ref sr.bytes(sfin.len() - 4)) { return ref c.fail(ALERT_DECRYPT_ERROR, "the server's Finished does not verify"); }
}
