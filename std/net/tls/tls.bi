// tls: TLS 1.3 and 1.2 for net.Stream, written in Bismuth on std.crypto
// and std.crypto.x509: no OpenSSL or other library is loaded, and the
// same code runs on Linux, macOS and Windows. Peers are verified by
// default: the chain against the system's trust store (or Options' CAs),
// the name with SNI and host name (or IP address) checks.
//
//   let s = await net.tls.connect("example.com:443")?;
//   await s.writeText("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n")?;
//
//   let cfg = tls.serverConfig("cert.pem", "key.pem")?;
//   let secure = await cfg.accept(await listener.accept()?)?;
//
// Clients offer TLS 1.3 and 1.2 with X25519 and P-256, ChaCha20-Poly1305
// and AES-GCM, and verify Ed25519, ECDSA (P-256, P-384) and RSA (PSS,
// PKCS#1 v1.5 for TLS 1.2) signatures; servers sign with Ed25519, P-256
// or RSA keys. Options.verifier replaces the standard check (a pinned key,
// say); ServerConfig picks a certificate by SNI or a resolver, negotiates
// ALPN, can ask for client certificates, and can be updated while it
// serves. Not supported: session resumption and 0-RTT, TLS 1.1 and older,
// RSA key exchange, DHE and CBC suites, renegotiation (refused).

import std.net;
import std.crypto;
import std.crypto.x509;
import std.io.fs;

// available reports whether TLS can be used: always, as nothing is
// loaded at run time.
fn available() : bool { true }

// version names the implementation.
fn version() : str { "Bismuth TLS (TLS 1.3, TLS 1.2)" }

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

// clientParams resolves Options for a connection to host.
fn clientParams(view Options opts, str host) : ClientParams ! net.NetError unsafe {
    let name = opts.serverName != "" ? opts.serverName : host;
    let mode = opts.verify ? opts.verifier.mode : VerifyMode.None;
    var custom = opts.roots;
    if opts.caFile != "" {
        let text = match fs.readText(opts.caFile) {
            Ok(t) => t,
            Err(e) => { return tlsError("cannot load CA certificates from {opts.caFile}"); },
        };
        match ref custom.addPem(text) {
            Ok(v) => {},
            Err(e) => { return tlsError("cannot load CA certificates from {opts.caFile}: {e.message()}"); },
        }
        if custom.isEmpty() { return tlsError("no CA certificates in {opts.caFile}"); }
    }
    if opts.caDir != "" { x509.addPemDir(ref custom, opts.caDir); }
    let useCustom = opts.caFile != "" || opts.caDir != "" || !opts.roots.isEmpty();
    var system = mem.null<x509.Roots>();
    if mode == VerifyMode.Standard && (!useCustom || opts.systemRoots) {
        system = match x509.systemRootsRef() {
            Ok(p) => p,
            Err(e) => {
                if !useCustom { return tlsError("cannot load the system's CA certificates: {e.message()}"); }
                mem.null<x509.Roots>()
            },
        };
    }
    var clientCert = opts.clientCert;
    if clientCert == null && opts.certFile != "" {
        clientCert = CertifiedKey.load(opts.certFile, opts.keyFile == "" ? opts.certFile : opts.keyFile)?;
    }
    var suites = List<int>();
    for id in opts.cipherSuites.len() > 0 ? opts.cipherSuites : allSuites() {
        if suiteOf(id) == null { return tlsError("unsupported cipher suite 0x{id:x}"); }
        ref suites.push(id);
    }
    let grps = opts.groups.len() > 0 ? opts.groups : groups();
    for g in grps {
        if !groups().contains(g) { return tlsError("unsupported group 0x{g:x}"); }
    }
    var minV = versionNumber(opts.minVersion);
    var maxV = versionNumber(opts.maxVersion);
    // a version without suites is not offered
    if !suites.asSlice().any(x => isTls13Suite(x)) { maxV = min(maxV, VERSION_12); }
    if !suites.asSlice().any(x => !isTls13Suite(x)) { minV = max(minV, VERSION_13); }
    ClientParams {
        name: name, sni: name != "" && !isIpLiteral(name), minVersion: minV, maxVersion: maxV, alpn: opts.alpn,
        mode: mode, check: opts.verifier.check, pins: opts.verifier.pins, system: system, custom: custom, useCustom: useCustom,
        clientCert: clientCert, suites: suites, groups: grps,
    }
}

// connect opens a TLS stream to "host:port".
async fn connect(str addr, Options opts = {}) : net.Stream ! net.NetError {
    let (host, port) = net.splitHostPort(addr)?;
    let s = await net.tcpConnect(addr, opts.timeout)?;
    await client(s, host, opts)
}

// client starts TLS as the client on a connected stream (after a proxy's
// CONNECT, or STARTTLS) and returns it; host is the name to verify.
async fn client(net.Stream s, str host, Options opts = {}) : net.Stream ! net.NetError unsafe {
    if s.isTls() { return tlsError("the stream already uses TLS"); }
    let p = clientParams(opts, host)?;
    if p.minVersion > p.maxVersion { return tlsError("no protocol version to offer (minVersion, maxVersion and cipherSuites)"); }
    let fd = s.acquireFd();
    if fd < 0 { return net.NetError.Closed; }
    defer s.releaseFd();
    var c = connNew(fd, false);
    c.closing = s.closingFlag();
    c.deadline = deadlineOf(opts.timeout);
    c.serverName = p.name;
    ref clientHandshake(ref c, p)?;
    attach(s, c);
    s
}

// attach hands a finished connection to the stream, which frees it. It
// changes its own copy of c rather than copying it once more: a Conn is
// near 3 KiB, and this lands in the frame of a server's connection loop
// for the connection's life (#470).
fn attach(view net.Stream s, Conn c) unsafe {
    c.done = true;
    let p = mem.alloc<Conn>(1);
    mem.write(p, 0, c);
    s.attachSsl(mem.cast<u8>(p));
}

impl ServerConfig {
    // accept runs the server side of the handshake on an accepted stream.
    async fn accept(view self, net.Stream s, Duration timeout = 10.s) : net.Stream ! net.NetError unsafe {
        if s.isTls() { return tlsError("the stream already uses TLS"); }
        let o = self.options();
        let fd = s.acquireFd();
        if fd < 0 { return net.NetError.Closed; }
        defer s.releaseFd();
        var c = connNew(fd, true);
        c.closing = s.closingFlag();
        c.deadline = deadlineOf(timeout);
        ref serverHandshake(ref c, o.deref()[0])?;
        attach(s, c);
        s
    }
}

// Info describes a TLS stream's connection.
struct Info {
    str version;                         // "TLSv1.3" or "TLSv1.2"; "" for a plain stream
    str cipherSuite;                     // "TLS_AES_128_GCM_SHA256", ...
    str alpn;                            // the negotiated protocol, "" for none
    str serverName;                      // what the client asked for (SNI)
    List<x509.Certificate> peerCertificates;   // the peer's chain as sent (a server's, or a client's when asked for)
}

// info describes the TLS connection of s.
fn info(view net.Stream s) : Info unsafe {
    let h = s.sslHandle();
    if mem.isNull(h) { return Info { version: "", cipherSuite: "", alpn: "", serverName: "", peerCertificates: List<x509.Certificate>() }; }
    let c = mem.cast<Conn>(h);
    Info {
        version: sslVersion(h), cipherSuite: c[0].suite.name(), alpn: c[0].alpn, serverName: c[0].serverName,
        peerCertificates: c[0].peerCerts,
    }
}

// keyUpdate moves a TLS 1.3 stream to fresh traffic keys (KeyUpdate),
// asking the peer to do the same when requestPeer. Records are rekeyed
// automatically long before AES-GCM's limits; this is for policies that
// want it sooner.
fn keyUpdate(view net.Stream s, bool requestPeer = false) : void ! net.NetError unsafe {
    let h = s.sslHandle();
    if mem.isNull(h) { return tlsError("not a TLS stream"); }
    let c = mem.cast<Conn>(h);
    if c[0].version != VERSION_13 { return tlsError("KeyUpdate needs TLS 1.3"); }
    ref c[0].lockWrite();
    let r = ref c[0].sendKeyUpdate(requestPeer);
    ref c[0].unlockWrite();
    r
}

// ---------------------------------------------------------------- for net.Stream

// sslRead reads at most n bytes; 0 at the end of the stream.
fn sslRead(*u8 ssl, i32 fd, *u8 p, int n, int timeoutNs) : int ! net.NetError unsafe {
    let c = mem.cast<Conn>(ssl);
    c[0].readTimeout = timeoutNs;
    ref c[0].appRead(p, n)
}

// sslWrite writes all n bytes and returns n.
fn sslWrite(*u8 ssl, i32 fd, *u8 p, int n, int timeoutNs) : int ! net.NetError unsafe {
    let c = mem.cast<Conn>(ssl);
    c[0].writeTimeout = timeoutNs;
    ref c[0].appWrite(p, n)
}

fn sslPending(*u8 ssl) : int unsafe { mem.cast<Conn>(ssl)[0].pending() }

fn sslVersion(*u8 ssl) : str unsafe {
    let v = mem.cast<Conn>(ssl)[0].version;
    v == VERSION_13 ? "TLSv1.3" : (v == VERSION_12 ? "TLSv1.2" : "")
}

// shutdownSsl sends close_notify (once, without waiting for the peer's).
fn shutdownSsl(*u8 ssl) unsafe { ref mem.cast<Conn>(ssl)[0].closeNotify(); }

// closeNotifyNow sends close_notify unless a write is in progress.
fn closeNotifyNow(*u8 ssl) unsafe { ref mem.cast<Conn>(ssl)[0].closeNotifyNow(); }

// closeSsl sends close_notify if it can and frees the connection.
fn closeSsl(*u8 ssl) unsafe {
    let c = mem.cast<Conn>(ssl);
    ref c[0].closeNotify();
    mem.drop(c, 0);
    mem.free(c);
}
