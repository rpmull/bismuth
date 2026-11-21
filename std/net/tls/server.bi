// The server side of the handshake: TLS 1.3 (with a HelloRetryRequest
// when the client's key share is for a group it does not prefer) and
// TLS 1.2, certificate selection by SNI or a resolver, ALPN, and
// optional client certificates.

// ClientHelloMsg is a parsed ClientHello.
struct ClientHelloMsg {
    int legacyVersion;
    List<u8> random;
    List<u8> sid;
    List<int> suites = List<int>();
    str serverName = "";
    List<int> versions = List<int>();
    List<int> groups = List<int>();
    bool hasGroups = false;
    List<int> schemes = List<int>();
    bool hasSchemes = false;
    List<int> shareGroups = List<int>();
    List<List<u8>> shareKeys = List<List<u8>>();
    bool hasKeyShare = false;
    List<str> alpn = List<str>();
    bool ems = false;
    bool renegInfo = false;
    int recordLimit = -1;
    List<u8> cookie = List<u8>();
    bool hasPointFormats = false;
    bool uncompressedPoints = false;
    bool earlyData = false;
    List<u8> quicParams = List<u8>();
    bool hasQuicParams = false;
}

fn parseClientHello(ref Conn c, view List<u8> msg) : ClientHelloMsg ! net.NetError unsafe {
    var r = bodyOf(msg);
    let legacy = ref r.get16();
    let random = ref r.bytes(32);
    let sid = ref r.vec8();
    var ch = ClientHelloMsg { legacyVersion: legacy, random: random, sid: sid };
    if sid.len() > 32 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a session id of {sid.len()} bytes"); }
    var cs = ref r.sub16();
    while cs.left() >= 2 { ref ch.suites.push(ref cs.get16()); }
    let comps = ref r.vec8();
    if !comps.contains(0) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the client offers no null compression"); }
    if !cs.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ClientHello"); }
    if !r.isEmpty() {
        var ex = ref r.sub16();
        var seen = List<int>();
        while !ex.isEmpty() {
            let typ = ref ex.get16();
            var d = ref ex.sub16();
            if seen.contains(typ) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "extension {typ} twice in ClientHello"); }
            ref seen.push(typ);
            if typ == EXT_SERVER_NAME {
                var l = ref d.sub16();
                while !l.isEmpty() {
                    let kind = ref l.get8();
                    let name = ref l.vec16();
                    if kind == 0 && ch.serverName == "" { ch.serverName = core.strFromBytes(name.asSlice().data(), name.len()); }
                }
                if !l.done() { d.bad = true; }
            } else if typ == EXT_SUPPORTED_VERSIONS {
                var l = ref d.sub8();
                while l.left() >= 2 { ref ch.versions.push(ref l.get16()); }
                if !l.done() { d.bad = true; }
            } else if typ == EXT_SUPPORTED_GROUPS {
                ch.hasGroups = true;
                var l = ref d.sub16();
                while l.left() >= 2 { ref ch.groups.push(ref l.get16()); }
                if !l.done() { d.bad = true; }
            } else if typ == EXT_SIGNATURE_ALGORITHMS {
                ch.hasSchemes = true;
                ch.schemes = readSchemes(ref d);
            } else if typ == EXT_KEY_SHARE {
                ch.hasKeyShare = true;
                var l = ref d.sub16();
                while !l.isEmpty() {
                    let g = ref l.get16();
                    let k = ref l.vec16();
                    if ch.shareGroups.contains(g) { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "two key shares for group {g}"); }
                    ref ch.shareGroups.push(g);
                    ref ch.shareKeys.push(k);
                }
                if !l.done() { d.bad = true; }
            } else if typ == EXT_ALPN {
                var l = ref d.sub16();
                while !l.isEmpty() {
                    let proto = ref l.vec8();
                    if proto.len() == 0 { d.bad = true; }
                    ref ch.alpn.push(core.strFromBytes(proto.asSlice().data(), proto.len()));
                }
                if !l.done() || ch.alpn.len() == 0 { d.bad = true; }
            } else if typ == EXT_EXTENDED_MASTER_SECRET {
                ch.ems = true;
            } else if typ == EXT_RENEGOTIATION_INFO {
                let ri = ref d.vec8();
                if ri.len() != 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "a renegotiation_info with data on a new connection"); }
                ch.renegInfo = true;
            } else if typ == EXT_RECORD_SIZE_LIMIT {
                ch.recordLimit = ref d.get16();
                if ch.recordLimit < 64 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "record_size_limit {ch.recordLimit}"); }
            } else if typ == EXT_COOKIE {
                ch.cookie = ref d.vec16();
            } else if typ == EXT_EC_POINT_FORMATS {
                ch.hasPointFormats = true;
                ch.uncompressedPoints = (ref d.vec8()).contains(0);
            } else if typ == EXT_EARLY_DATA {
                ch.earlyData = true;
            } else if typ == EXT_QUIC_TRANSPORT_PARAMETERS {
                ch.quicParams = ref d.bytes(d.left());
                ch.hasQuicParams = true;
            } else if typ == EXT_PRE_SHARED_KEY {
                // not resumed (no tickets are issued); it must come last
                if !ex.isEmpty() { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "pre_shared_key is not the last extension"); }
                ref d.skip(d.left());
            } else {
                ref d.skip(d.left());
            }
            if !d.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ClientHello extension {typ}"); }
        }
        if !ex.done() { return ref c.fail(ALERT_DECODE_ERROR, "malformed ClientHello extensions"); }
    }
    if !r.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ClientHello"); }
    if ch.suites.contains(TLS_EMPTY_RENEGOTIATION_INFO_SCSV) { ch.renegInfo = true; }
    ch
}

// serverSuites and serverGroups are the server's choices, in
// preference order.
fn serverSuites(view ServerOptions o) : List<int> { o.cipherSuites.len() > 0 ? o.cipherSuites : allSuites() }

fn serverGroups(view ServerOptions o) : List<int> { o.groups.len() > 0 ? o.groups : groups() }

// chooseCert picks the certificate to serve for a ClientHello: the
// resolver's, else among those valid for the SNI name (all of them when
// none is) the first whose key signs in a way the client accepts (an
// ECDSA and an RSA certificate for one name serve every client), else the
// first.
fn chooseCert(view ServerOptions o, view ClientHelloMsg ch, bool tls13) : CertifiedKey? {
    let resolve = o.resolve;
    let picked = resolve(Hello { serverName: ch.serverName, sigSchemes: ch.schemes, alpn: ch.alpn });
    if picked != null { return picked; }
    if o.certs.len() == 0 { return null; }
    var named = List<int>();
    if ch.serverName != "" {
        for i in 0..o.certs.len() {
            if x509.verifyName(o.certs[i].chain[0], ch.serverName).isOk() { ref named.push(i); }
        }
    }
    if named.len() == 0 {
        for i in 0..o.certs.len() { ref named.push(i); }
    }
    for i in named {
        let key = o.certs[i].key;
        if pickScheme(key, ch.schemes, tls13, ch.hasSchemes) < 0 { continue; }
        if !tls13 && !offersSuiteFor(o, ch, keyKx(key)) { continue; }
        return o.certs[i];
    }
    o.certs[named[0]]
}

// keyKx is the TLS 1.2 key exchange a key's certificate takes.
fn keyKx(view crypto.PrivateKey key) : int {
    match key {
        Rsa(k) => KX_ECDHE_RSA,
        _ => KX_ECDHE_ECDSA,
    }
}

// offersSuiteFor: the client and the server share a TLS 1.2 suite for
// the key exchange kx.
fn offersSuiteFor(view ServerOptions o, view ClientHelloMsg ch, int kx) : bool {
    for id in serverSuites(o) {
        let s = suiteOf(id);
        if s != null && !s.tls13 && s.kx == kx && ch.suites.contains(id) { return true; }
    }
    false
}

// chooseAlpn picks the server's first protocol the client offers; ""
// when either side has none, null when they share none.
fn chooseAlpn(view ServerOptions o, view ClientHelloMsg ch) : str? {
    if o.alpn.len() == 0 || ch.alpn.len() == 0 { return ""; }
    for proto in o.alpn {
        if ch.alpn.contains(proto) { return proto; }
    }
    null
}

fn serverHandshake(ref Conn c, view ServerOptions o) : void ! net.NetError unsafe {
    let msg = ref c.readHandshake()?;
    if msgType(msg) != HS_CLIENT_HELLO { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ClientHello, got message {msgType(msg)}"); }
    let ch = ref parseClientHello(ref c, msg)?;
    let maxV = versionNumber(o.maxVersion);
    let minV = versionNumber(o.minVersion);
    c.serverName = ch.serverName;
    if c.quicMode {
        // QUIC is TLS 1.3 only, without the compatibility mode (RFC 9001 4.2, 8.4)
        if !ch.versions.contains(VERSION_13) || maxV < VERSION_13 { return ref c.fail(ALERT_PROTOCOL_VERSION, "the client does not offer TLS 1.3"); }
        if ch.sid.len() != 0 { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a legacy_session_id in a QUIC ClientHello"); }
        if !ch.hasQuicParams { return ref c.fail(ALERT_MISSING_EXTENSION, "the client sent no QUIC transport parameters"); }
        c.quicPeerParams = ch.quicParams;
    }
    if ch.versions.contains(VERSION_13) && maxV >= VERSION_13 {
        return ref server13(ref c, o, ch, msg);
    }
    let offers12 = ch.versions.len() > 0 ? ch.versions.contains(VERSION_12) : ch.legacyVersion >= VERSION_12;
    if !offers12 || minV > VERSION_12 { return ref c.fail(ALERT_PROTOCOL_VERSION, "the client offers no protocol version this server speaks"); }
    if ch.suites.contains(TLS_FALLBACK_SCSV) && maxV >= VERSION_13 {
        return ref c.fail(ALERT_INAPPROPRIATE_FALLBACK, "the client fell back from TLS 1.3");
    }
    ref server12(ref c, o, ch, msg, maxV >= VERSION_13)
}

// serverHello builds a ServerHello (or, with hrrGroup >= 0, a
// HelloRetryRequest) for TLS 1.3.
fn serverHello13(view List<u8> random, view List<u8> sid, int suite, int hrrGroup, view KxKey? share) : List<u8> {
    var b = Buf.new();
    ref b.put16(VERSION_12);
    ref b.bytes(random);
    ref b.vec8(sid);
    ref b.put16(suite);
    ref b.put8(0);
    let ex = ref b.open16();
    ref b.put16(EXT_SUPPORTED_VERSIONS);
    ref b.put16(2);
    ref b.put16(VERSION_13);
    ref b.put16(EXT_KEY_SHARE);
    let k = ref b.open16();
    if hrrGroup >= 0 {
        ref b.put16(hrrGroup);
    } else if share != null {
        ref b.put16(kxGroup(share));
        ref b.vec16(kxPublic(share));
    }
    ref b.close16(k);
    ref b.close16(ex);
    message(HS_SERVER_HELLO, b)
}

// pickShare finds the client's key share for the first of the server's
// groups it sent one for: (index, group), or (-1, group to ask for in a
// HelloRetryRequest), or (-1, -1).
fn pickShare(view ClientHelloMsg ch, view List<int> mine) : (int, int) {
    for g in mine {
        let i = ch.shareGroups.indexOf(g);
        if i != null { return (i, g); }
    }
    for g in mine {
        if ch.groups.contains(g) { return (-1, g); }
    }
    (-1, -1)
}

fn server13(ref Conn c, view ServerOptions o, ClientHelloMsg ch0, view List<u8> chMsg) : void ! net.NetError unsafe {
    var ch = ch0;
    c.version = VERSION_13;
    var suiteId = -1;
    for s in serverSuites(o) {
        if isTls13Suite(s) && ch.suites.contains(s) {
            suiteId = s;
            break;
        }
    }
    if suiteId < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client offers no TLS 1.3 cipher suite this server speaks"); }
    let s = suiteOf(suiteId) ?? panic("tls: suite");
    let h = s.hash;
    c.suite = s;
    c.hash = h;
    if !ch.hasSchemes { return ref c.fail(ALERT_MISSING_EXTENSION, "the client sent no signature_algorithms"); }
    if !ch.hasKeyShare || !ch.hasGroups { return ref c.fail(ALERT_MISSING_EXTENSION, "the client sent no key_share or supported_groups"); }
    let ck = chooseCert(o, ch, true);
    if ck == null { return ref c.fail(ALERT_UNRECOGNIZED_NAME, "no certificate for {ch.serverName}"); }
    let scheme = pickScheme(ck.key, ch.schemes, true, true);
    if scheme < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client accepts no signature this server's key makes"); }
    let alpn = chooseAlpn(o, ch);
    if alpn == null || (c.quicMode && alpn == "") { return ref c.fail(ALERT_NO_APPLICATION_PROTOCOL, "the client offers no ALPN protocol this server speaks"); }
    c.alpn = alpn;

    var tr = Buf.new();
    ref tr.bytes(chMsg);
    var sentCcs = false;
    var (idx, group) = pickShare(ch, serverGroups(o));
    if idx < 0 {
        if group < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client offers no group this server speaks"); }
        // HelloRetryRequest
        let hrr = serverHello13(hrrRandom(), ch.sid, suiteId, group, null);
        var tr2 = Buf.new();
        ref tr2.put8(HS_MESSAGE_HASH);
        ref tr2.put24(h.size());
        ref tr2.bytes(hashBuf(h, tr));
        ref tr2.bytes(hrr);
        tr = tr2;
        ref c.queueHandshake(hrr);
        if ch.sid.len() > 0 {
            ref c.queueCcs();
            sentCcs = true;
        }
        ref c.flush()?;
        let m2 = ref c.readHandshake()?;
        if msgType(m2) != HS_CLIENT_HELLO { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ClientHello, got message {msgType(m2)}"); }
        let ch2 = ref parseClientHello(ref c, m2)?;
        if !sameBytes(ch2.random, ch.random) || !sameBytes(ch2.sid, ch.sid) || !ch2.suites.contains(suiteId) || !ch2.versions.contains(VERSION_13) {
            return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the second ClientHello does not match the first");
        }
        if ch2.shareGroups.len() != 1 || ch2.shareGroups[0] != group { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the second ClientHello has no key share for group {group}"); }
        ref tr.bytes(m2);
        ch = ch2;
        idx = 0;
    }
    let mine = kxGenerate(group)?;
    let shared = kxShared(mine, ch.shareKeys[idx]);
    if shared == null { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a bad key share from the client"); }
    if ch.recordLimit > 0 { c.maxSend = min(MAX_PLAIN, ch.recordLimit - 1); }

    // ServerHello, then under the handshake key everything else
    let random = randomList(32)?;
    let sh = serverHello13(random, ch.sid, suiteId, -1, mine);
    ref c.queueHandshake(sh);
    ref tr.bytes(sh);
    if !sentCcs && ch.sid.len() > 0 { ref c.queueCcs(); }
    let sched = Schedule13.withShared(h, shared);
    let th = hashBuf(h, tr);
    let cHs = deriveSecret(h, sched.handshakeSecret, "c hs traffic", th);
    let sHs = deriveSecret(h, sched.handshakeSecret, "s hs traffic", th);
    ref c.useWriteSecret(s, sHs);
    ref c.useReadSecret(s, cHs)?;
    // early data is never accepted (no tickets are issued): skip what a
    // client sends with a ticket from another server for this name
    if ch.earlyData { c.skipEarly = 131072; }

    var ee = Buf.new();
    let ex = ref ee.open16();
    if alpn != "" {
        ref ee.put16(EXT_ALPN);
        let a = ref ee.open16();
        let l = ref ee.open16();
        ref ee.vec8(alpn.bytes());
        ref ee.close16(l);
        ref ee.close16(a);
    }
    if ch.recordLimit > 0 && !c.quicMode {
        ref ee.put16(EXT_RECORD_SIZE_LIMIT);
        ref ee.put16(2);
        ref ee.put16(MAX_PLAIN + 1);
    }
    if c.quicMode {
        ref ee.put16(EXT_QUIC_TRANSPORT_PARAMETERS);
        ref ee.vec16(c.quicLocalParams);
    }
    ref ee.close16(ex);
    let eeMsg = message(HS_ENCRYPTED_EXTENSIONS, ee);
    ref c.queueHandshake(eeMsg);
    ref tr.bytes(eeMsg);
    let askCert = o.clientAuth != ClientAuth.None;
    if askCert {
        var cr = Buf.new();
        ref cr.put8(0);
        let cx = ref cr.open16();
        ref cr.put16(EXT_SIGNATURE_ALGORITHMS);
        let sa = ref cr.open16();
        let sl = ref cr.open16();
        for x in verifySchemes() { ref cr.put16(x); }
        ref cr.close16(sl);
        ref cr.close16(sa);
        ref cr.close16(cx);
        let crMsg = message(HS_CERTIFICATE_REQUEST, cr);
        ref c.queueHandshake(crMsg);
        ref tr.bytes(crMsg);
    }
    let cm = certificateMessage(ck.chain, true, List<u8>());
    ref c.queueHandshake(cm);
    ref tr.bytes(cm);
    let sig = signScheme(scheme, ck.key, cvContent(true, hashBuf(h, tr)))?;
    var cvb = Buf.new();
    ref cvb.put16(scheme);
    ref cvb.vec16(sig);
    let cv = message(HS_CERTIFICATE_VERIFY, cvb);
    ref c.queueHandshake(cv);
    ref tr.bytes(cv);
    var fb = Buf.new();
    ref fb.bytes(finishedData(h, sHs, hashBuf(h, tr)));
    let fin = message(HS_FINISHED, fb);
    ref c.queueHandshake(fin);
    ref tr.bytes(fin);
    ref c.flush()?;
    let th2 = hashBuf(h, tr);
    let cAp = deriveSecret(h, sched.masterSecret, "c ap traffic", th2);
    let sAp = deriveSecret(h, sched.masterSecret, "s ap traffic", th2);
    ref c.useWriteSecret(s, sAp);

    // the client's flight
    if askCert {
        let m = ref c.readHandshake()?;
        if msgType(m) != HS_CERTIFICATE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Certificate, got message {msgType(m)}"); }
        let chain = ref readCertificates(ref c, m, true)?;
        ref tr.bytes(m);
        if chain.len() == 0 {
            if o.clientAuth == ClientAuth.Required { return ref c.fail(ALERT_CERTIFICATE_REQUIRED, "the client sent no certificate"); }
        } else {
            ref verifyClient(ref c, o, chain)?;
            let cvm = ref c.readHandshake()?;
            if msgType(cvm) != HS_CERTIFICATE_VERIFY { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected CertificateVerify, got message {msgType(cvm)}"); }
            ref checkCertificateVerify(ref c, cvm, chain[0], hashBuf(h, tr), false)?;
            ref tr.bytes(cvm);
            c.peerCerts = chain;
        }
    }
    let cf = ref c.readHandshake()?;
    if msgType(cf) != HS_FINISHED { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Finished, got message {msgType(cf)}"); }
    let want = finishedData(h, cHs, hashBuf(h, tr));
    var fr = bodyOf(cf);
    if !crypto.constantTimeEqual(want, ref fr.bytes(cf.len() - 4)) { return ref c.fail(ALERT_DECRYPT_ERROR, "the client's Finished does not verify"); }
    ref c.useReadSecret(s, cAp)?;
    c.readSecret = cAp;
    c.writeSecret = sAp;
}

// verifyClient checks a client's certificate chain against the server's
// client anchors.
fn verifyClient(ref Conn c, view ServerOptions o, view List<x509.Certificate> chain) : void ! net.NetError unsafe {
    match x509.verify(chain[0], chain, o.clientRoots, { purpose: .ClientAuth }) {
        Ok(path) => {},
        Err(e) => { return ref c.fail(certAlert(e), "client certificate verify failed: {e.message()}"); },
    }
}

fn server12(ref Conn c, view ServerOptions o, view ClientHelloMsg ch, view List<u8> chMsg, bool can13) : void ! net.NetError unsafe {
    c.version = VERSION_12;
    let ck = chooseCert(o, ch, false);
    if ck == null { return ref c.fail(ALERT_UNRECOGNIZED_NAME, "no certificate for {ch.serverName}"); }
    let kx = keyKx(ck.key);
    var suiteId = -1;
    for sid in serverSuites(o) {
        let cand = suiteOf(sid) ?? panic("tls: suite");
        if !cand.tls13 && cand.kx == kx && ch.suites.contains(sid) {
            suiteId = sid;
            break;
        }
    }
    if suiteId < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client offers no TLS 1.2 cipher suite for this server's key"); }
    let s = suiteOf(suiteId) ?? panic("tls: suite");
    let h = s.hash;
    c.suite = s;
    var group = -1;
    for g in serverGroups(o) {
        if (ch.hasGroups && ch.groups.contains(g)) || (!ch.hasGroups && g == GROUP_SECP256R1) {
            group = g;
            break;
        }
    }
    if group < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client offers no group this server speaks"); }
    if ch.hasPointFormats && !ch.uncompressedPoints { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "the client does not accept uncompressed points"); }
    let scheme = pickScheme(ck.key, ch.schemes, false, ch.hasSchemes);
    if scheme < 0 { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client accepts no signature this server's key makes"); }
    let alpn = chooseAlpn(o, ch);
    if alpn == null { return ref c.fail(ALERT_NO_APPLICATION_PROTOCOL, "the client offers no ALPN protocol this server speaks"); }
    c.alpn = alpn;
    c.ems = ch.ems;
    if ch.recordLimit > 0 { c.maxSend = min(MAX_PLAIN, ch.recordLimit); }

    var tr = Buf.new();
    ref tr.bytes(chMsg);
    var random = randomList(32)?;
    if can13 {
        let marker = downgradeMarker();
        for i in 0..8 { random[24 + i] = marker[i]; }
    }
    var b = Buf.new();
    ref b.put16(VERSION_12);
    ref b.bytes(random);
    ref b.put8(0);
    ref b.put16(suiteId);
    ref b.put8(0);
    let ex = ref b.open16();
    if ch.renegInfo {
        ref b.put16(EXT_RENEGOTIATION_INFO);
        ref b.put16(1);
        ref b.put8(0);
    }
    if c.ems {
        ref b.put16(EXT_EXTENDED_MASTER_SECRET);
        ref b.put16(0);
    }
    if ch.hasPointFormats {
        ref b.put16(EXT_EC_POINT_FORMATS);
        ref b.put16(2);
        ref b.put8(1);
        ref b.put8(0);
    }
    if alpn != "" {
        ref b.put16(EXT_ALPN);
        let a = ref b.open16();
        let l = ref b.open16();
        ref b.vec8(alpn.bytes());
        ref b.close16(l);
        ref b.close16(a);
    }
    if ch.recordLimit > 0 {
        ref b.put16(EXT_RECORD_SIZE_LIMIT);
        ref b.put16(2);
        ref b.put16(MAX_PLAIN);
    }
    ref b.close16(ex);
    let sh = message(HS_SERVER_HELLO, b);
    ref c.queueHandshake(sh);
    ref tr.bytes(sh);
    let cm = certificateMessage(ck.chain, false, List<u8>());
    ref c.queueHandshake(cm);
    ref tr.bytes(cm);

    let mine = kxGenerate(group)?;
    var params = Buf.new();
    ref params.put8(3);
    ref params.put16(group);
    ref params.vec8(kxPublic(mine));
    var signed = Buf.new();
    ref signed.bytes(ch.random);
    ref signed.bytes(random);
    ref signed.buf(params);
    let sig = signScheme(scheme, ck.key, signed.toList())?;
    var ske = params;
    ref ske.put16(scheme);
    ref ske.vec16(sig);
    let skeMsg = message(HS_SERVER_KEY_EXCHANGE, ske);
    ref c.queueHandshake(skeMsg);
    ref tr.bytes(skeMsg);
    let askCert = o.clientAuth != ClientAuth.None;
    if askCert {
        var cr = Buf.new();
        ref cr.put8(2);
        ref cr.put8(1);     // rsa_sign
        ref cr.put8(64);    // ecdsa_sign
        let sl = ref cr.open16();
        for x in verifySchemes() { ref cr.put16(x); }
        ref cr.close16(sl);
        ref cr.put16(0);
        let crMsg = message(HS_CERTIFICATE_REQUEST, cr);
        ref c.queueHandshake(crMsg);
        ref tr.bytes(crMsg);
    }
    let done = message(HS_SERVER_HELLO_DONE, Buf.new());
    ref c.queueHandshake(done);
    ref tr.bytes(done);
    ref c.flush()?;

    // the client's flight
    var m = ref c.readHandshake()?;
    var clientChain = List<x509.Certificate>();
    if askCert {
        if msgType(m) != HS_CERTIFICATE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Certificate, got message {msgType(m)}"); }
        clientChain = ref readCertificates(ref c, m, false)?;
        ref tr.bytes(m);
        if clientChain.len() == 0 {
            if o.clientAuth == ClientAuth.Required { return ref c.fail(ALERT_HANDSHAKE_FAILURE, "the client sent no certificate"); }
        } else {
            ref verifyClient(ref c, o, clientChain)?;
        }
        m = ref c.readHandshake()?;
    }
    if msgType(m) != HS_CLIENT_KEY_EXCHANGE { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected ClientKeyExchange, got message {msgType(m)}"); }
    var kr = bodyOf(m);
    let point = ref kr.vec8();
    if !kr.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed ClientKeyExchange"); }
    let pms = kxShared(mine, point);
    if pms == null { return ref c.fail(ALERT_ILLEGAL_PARAMETER, "a bad key share from the client"); }
    ref tr.bytes(m);
    let master = c.ems
        ? prf12(h, pms, "extended master secret", hashBuf(h, tr), 48)
        : prf12(h, pms, "master secret", concat(ch.random, random), 48);
    if clientChain.len() > 0 {
        let cvm = ref c.readHandshake()?;
        if msgType(cvm) != HS_CERTIFICATE_VERIFY { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected CertificateVerify, got message {msgType(cvm)}"); }
        var vr = bodyOf(cvm);
        let cscheme = ref vr.get16();
        let csig = ref vr.vec16();
        if !vr.done() { return ref c.fail(ALERT_DECODE_ERROR, "a malformed CertificateVerify"); }
        let key = match clientChain[0].publicKey() {
            Ok(k) => k,
            Err(e) => { return ref c.fail(ALERT_UNSUPPORTED_CERTIFICATE, "the client's key: {e.message()}"); },
        };
        if !verifySchemes().contains(cscheme) || !verifyScheme(cscheme, key, tr.toList(), csig) {
            return ref c.fail(ALERT_DECRYPT_ERROR, "the client's CertificateVerify does not verify");
        }
        ref tr.bytes(cvm);
        c.peerCerts = clientChain;
    }
    let (clientC, serverC) = keys12(s, master, ch.random, random);
    ref c.expectCcs()?;
    ref c.setReadKey(clientC)?;
    let cf = ref c.readHandshake()?;
    if msgType(cf) != HS_FINISHED { return ref c.fail(ALERT_UNEXPECTED_MESSAGE, "expected Finished, got message {msgType(cf)}"); }
    let want = prf12(h, master, "client finished", hashBuf(h, tr), 12);
    var fr = bodyOf(cf);
    if !crypto.constantTimeEqual(want, ref fr.bytes(cf.len() - 4)) { return ref c.fail(ALERT_DECRYPT_ERROR, "the client's Finished does not verify"); }
    ref tr.bytes(cf);
    ref c.queueCcs();
    ref c.setWriteKey(serverC);
    var fb = Buf.new();
    ref fb.bytes(prf12(h, master, "server finished", hashBuf(h, tr), 12));
    ref c.queueHandshake(message(HS_FINISHED, fb));
    ref c.flush()?;
}
