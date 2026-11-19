// tls: TLS for net.Stream, through the system's OpenSSL (libssl 3 or 1.1)
// loaded at run time with dl, so programs build without it and only need
// it when they open a TLS connection. Peers are verified by default: the
// chain against the system's CA store (or Options.caFile), the name with
// SNI and hostname (or IP address) checks.
//
//   let s = await net.tls.connect("example.com:443")?;
//   await s.writeText("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n")?;
//
//   let cfg = tls.serverConfig("cert.pem", "key.pem")?;
//   let secure = await cfg.accept(await listener.accept()?)?;
//
// Which library files are tried is per OS (tls_linux.bi, tls_darwin.bi,
// tls_windows.bi); BISMUTH_LIBSSL (and BISMUTH_LIBCRYPTO) name one
// explicitly. Without OpenSSL, connect and serverConfig return
// NetError.Unsupported. On Windows OpenSSL has no default CA store: give
// Options.caFile or set SSL_CERT_FILE.

import std.net;
import std.interop.dl;
import std.os;

// Options for a TLS client. Every field has a default.
struct Options {
    bool verify = true;          // verify the server's certificate chain and name
    str caFile = "";             // PEM file of CAs to trust instead of the system's
    str caDir = "";              // directory of hashed CA certificates, likewise
    str serverName = "";         // name for SNI and verification; default: the host
    str certFile = "";           // client certificate chain (PEM), for servers that ask
    str keyFile = "";            // its private key (PEM)
    Duration timeout = 10.s;     // for connecting and for the handshake
}

type SslFnV = extern c fn() : *u8;
type SslFnP = extern c fn(*u8) : *u8;
type SslFnPI = extern c fn(*u8) : i32;
type SslFnPV = extern c fn(*u8);
type SslFnPII = extern c fn(*u8, i32) : i32;
type SslFnPIP = extern c fn(*u8, i32, *u8);
type SslFnPP = extern c fn(*u8, *u8) : i32;
type SslFnPPP = extern c fn(*u8, *u8, *u8) : i32;
type SslFnPPI = extern c fn(*u8, *u8, i32) : i32;
type SslFnCtrl = extern c fn(*u8, i32, int, *u8) : int;
type SslFnOpts = extern c fn(*u8, u64) : u64;
type SslFnErr = extern c fn() : u32;
type SslFnErrStr = extern c fn(u64, *u8, u64);
type SslFnVoid = extern c fn();
type SslFnStr = extern c fn(i32) : *u8;
type SslFnLStr = extern c fn(int) : *u8;

// Api is the OpenSSL functions this module calls, looked up once.
struct Api {
    *u8 libssl;
    *u8 libcrypto;
    SslFnV clientMethod;      // TLS_client_method
    SslFnV serverMethod;      // TLS_server_method
    SslFnP ctxNew;            // SSL_CTX_new
    SslFnPV ctxFree;          // SSL_CTX_free
    SslFnPI ctxUpRef;         // SSL_CTX_up_ref
    SslFnPI defaultPaths;     // SSL_CTX_set_default_verify_paths
    SslFnPIP setVerify;       // SSL_CTX_set_verify
    SslFnPPP loadVerify;      // SSL_CTX_load_verify_locations
    SslFnPP useChain;         // SSL_CTX_use_certificate_chain_file
    SslFnPPI useKey;          // SSL_CTX_use_PrivateKey_file
    SslFnPI checkKey;         // SSL_CTX_check_private_key
    SslFnOpts setOptions;     // SSL_CTX_set_options
    SslFnCtrl ctxCtrl;        // SSL_CTX_ctrl
    SslFnP sslNew;            // SSL_new
    SslFnPV sslFree;          // SSL_free
    SslFnPII setFd;           // SSL_set_fd
    SslFnCtrl ctrl;           // SSL_ctrl (SNI is the SSL_set_tlsext_host_name macro over it)
    SslFnPP set1Host;         // SSL_set1_host
    SslFnP get0Param;         // SSL_get0_param
    SslFnPP setIpAsc;         // X509_VERIFY_PARAM_set1_ip_asc
    SslFnPI connect;          // SSL_connect
    SslFnPI accept;           // SSL_accept
    SslFnPPI read;            // SSL_read
    SslFnPPI write;           // SSL_write
    SslFnPI shutdown;         // SSL_shutdown
    SslFnPII getError;        // SSL_get_error
    SslFnPI pending;          // SSL_pending
    SslFnPI verifyResult;     // SSL_get_verify_result (a long; codes fit an i32)
    SslFnP getVersion;        // SSL_get_version
    SslFnErr errGet;          // ERR_get_error
    SslFnErrStr errString;    // ERR_error_string_n
    SslFnVoid errClear;       // ERR_clear_error
    SslFnStr version;         // OpenSSL_version
    SslFnLStr verifyErrString; // X509_verify_cert_error_string
}

const SSL_VERIFY_NONE = 0;
const SSL_VERIFY_PEER = 1;
const SSL_FILETYPE_PEM = 1;
const SSL_ERROR_SSL = 1;
const SSL_ERROR_WANT_READ = 2;
const SSL_ERROR_WANT_WRITE = 3;
const SSL_ERROR_SYSCALL = 5;
const SSL_ERROR_ZERO_RETURN = 6;
const SSL_CTRL_SET_TLSEXT_HOSTNAME = 55;
const SSL_CTRL_SET_MIN_PROTO_VERSION = 123;
const TLS1_2_VERSION = 771;
// SSL_OP_IGNORE_UNEXPECTED_EOF (OpenSSL 3): a peer closing without
// close_notify is the end of the stream, as for plain TCP
const SSL_OP_IGNORE_UNEXPECTED_EOF = 128;

// apiCell: [0] state (0 untried, 1 loading, 2 ready, 3 unavailable),
// [1] the Api, [2] the shared default client context.
fn apiCell() : *int unsafe { mem.cast<int>(core.static<[4]int>("tls.api")) }

fn symOf<T>(*u8 lib, str name, ref str missing) : T unsafe {
    let p = dl.Lib { handle: lib }.sym(name);
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn libsslNames() : List<str> {
    let env = os.env("BISMUTH_LIBSSL");
    if env != null { return [env]; }
    sslLibNames()
}

fn libcryptoFor(str ssl) : str {
    let env = os.env("BISMUTH_LIBCRYPTO");
    if env != null { return env; }
    ssl.replace("libssl", "libcrypto")
}

// loadApi opens libssl and libcrypto and looks up every function, or
// returns null if a library or a function is missing.
fn loadApi() : *Api unsafe {
    for name in libsslNames() {
        // libcrypto first: on Windows libssl finds its dependency loaded
        // already, even from a directory the search path does not cover
        let cl = dl.open(libcryptoFor(name));
        if cl == null { continue; }
        let sl = dl.open(name);
        if sl == null {
            cl.close();
            continue;
        }
        let s = sl.handle;
        let c = cl.handle;
        let a = mem.cast<Api>(core.calloc(1, sizeof(Api)));
        a[0].libssl = s;
        a[0].libcrypto = c;
        var missing = "";
        a[0].clientMethod = symOf(s, "TLS_client_method", ref missing);
        a[0].serverMethod = symOf(s, "TLS_server_method", ref missing);
        a[0].ctxNew = symOf(s, "SSL_CTX_new", ref missing);
        a[0].ctxFree = symOf(s, "SSL_CTX_free", ref missing);
        a[0].ctxUpRef = symOf(s, "SSL_CTX_up_ref", ref missing);
        a[0].defaultPaths = symOf(s, "SSL_CTX_set_default_verify_paths", ref missing);
        a[0].setVerify = symOf(s, "SSL_CTX_set_verify", ref missing);
        a[0].loadVerify = symOf(s, "SSL_CTX_load_verify_locations", ref missing);
        a[0].useChain = symOf(s, "SSL_CTX_use_certificate_chain_file", ref missing);
        a[0].useKey = symOf(s, "SSL_CTX_use_PrivateKey_file", ref missing);
        a[0].checkKey = symOf(s, "SSL_CTX_check_private_key", ref missing);
        a[0].setOptions = symOf(s, "SSL_CTX_set_options", ref missing);
        a[0].ctxCtrl = symOf(s, "SSL_CTX_ctrl", ref missing);
        a[0].sslNew = symOf(s, "SSL_new", ref missing);
        a[0].sslFree = symOf(s, "SSL_free", ref missing);
        a[0].setFd = symOf(s, "SSL_set_fd", ref missing);
        a[0].ctrl = symOf(s, "SSL_ctrl", ref missing);
        a[0].set1Host = symOf(s, "SSL_set1_host", ref missing);
        a[0].get0Param = symOf(s, "SSL_get0_param", ref missing);
        a[0].connect = symOf(s, "SSL_connect", ref missing);
        a[0].accept = symOf(s, "SSL_accept", ref missing);
        a[0].read = symOf(s, "SSL_read", ref missing);
        a[0].write = symOf(s, "SSL_write", ref missing);
        a[0].shutdown = symOf(s, "SSL_shutdown", ref missing);
        a[0].getError = symOf(s, "SSL_get_error", ref missing);
        a[0].pending = symOf(s, "SSL_pending", ref missing);
        a[0].verifyResult = symOf(s, "SSL_get_verify_result", ref missing);
        a[0].getVersion = symOf(s, "SSL_get_version", ref missing);
        a[0].setIpAsc = symOf(c, "X509_VERIFY_PARAM_set1_ip_asc", ref missing);
        a[0].errGet = symOf(c, "ERR_get_error", ref missing);
        a[0].errString = symOf(c, "ERR_error_string_n", ref missing);
        a[0].errClear = symOf(c, "ERR_clear_error", ref missing);
        a[0].version = symOf(c, "OpenSSL_version", ref missing);
        a[0].verifyErrString = symOf(c, "X509_verify_cert_error_string", ref missing);
        if missing == "" {
            ignoreSigpipe();
            return a;
        }
        core.free(mem.cast<u8>(a));
        cl.close();
        sl.close();
    }
    mem.null<Api>()
}

// api returns the loaded OpenSSL functions, loading them on first use.
fn api() : *Api ! net.NetError unsafe {
    let cell = apiCell();
    loop {
        let st = core.atomicLoad(mem.addr(cell[0]));
        if st == 2 { return mem.cast<Api>(core.bitcast<*u8>(cell[1])); }
        if st == 3 { return net.NetError.Unsupported("TLS needs OpenSSL, which was not found (tried {libsslNames().join(", ")})"); }
        if st == 0 && core.atomicCas(mem.addr(cell[0]), 0, 1) {
            let a = loadApi();
            if mem.isNull(a) {
                core.atomicStore(mem.addr(cell[0]), 3);
            } else {
                cell[1] = core.bitcast<int>(a);
                core.atomicStore(mem.addr(cell[0]), 2);
            }
            continue;
        }
        core.sleepRaw(100000);
    }
}

// available reports whether OpenSSL could be loaded.
fn available() : bool { api().isOk() }

// version is the loaded OpenSSL's version text ("OpenSSL 3.0.13 30 Jan
// 2024"), or "" without one.
fn version() : str unsafe {
    match api() {
        Ok(a) => cText(a[0].version(0)),
        Err(e) => "",
    }
}

fn cText(*u8 p) : str unsafe { mem.isNull(p) ? "" : core.strFromBytes(p, core.strlen(p)) }

// lastError describes OpenSSL's most recent error on this thread.
fn lastError(*Api a, str what) : str unsafe { errText(a, a[0].errGet(), what) }

fn errText(*Api a, u32 e, str what) : str unsafe {
    if e == 0 { return what; }
    var [256]u8 buf;
    a[0].errString(u64(e), mem.cast<u8>(mem.addr(buf)), 256);
    a[0].errClear();
    "{what}: {cText(mem.cast<u8>(mem.addr(buf)))}"
}

fn tlsErr(*Api a, str what) : net.NetError { net.NetError.Tls(unsafe { lastError(a, what) }) }

fn newCtx(*Api a, bool server) : *u8 ! net.NetError unsafe {
    let ctx = a[0].ctxNew(server ? a[0].serverMethod() : a[0].clientMethod());
    if mem.isNull(ctx) { return tlsErr(a, "SSL_CTX_new failed"); }
    a[0].ctxCtrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, mem.null<u8>());
    a[0].setOptions(ctx, SSL_OP_IGNORE_UNEXPECTED_EOF);
    ctx
}

fn isDefault(view Options o) : bool { o.verify && o.caFile == "" && o.caDir == "" && o.certFile == "" && o.keyFile == "" }

// clientCtx returns a context for opts and whether the caller owns it
// (the default one, verifying against the system's CAs, is shared).
fn clientCtx(*Api a, view Options opts) : (*u8, bool) ! net.NetError unsafe {
    let cell = apiCell();
    if isDefault(opts) {
        let have = core.atomicLoad(mem.addr(cell[2]));
        if have != 0 { return (core.bitcast<*u8>(have), false); }
    }
    let ctx = newCtx(a, false)?;
    if opts.verify {
        a[0].setVerify(ctx, SSL_VERIFY_PEER, mem.null<u8>());
        if opts.caFile != "" || opts.caDir != "" {
            let f = opts.caFile == "" ? mem.null<u8>() : opts.caFile.cstr();
            let d = opts.caDir == "" ? mem.null<u8>() : opts.caDir.cstr();
            if a[0].loadVerify(ctx, f, d) != 1 {
                a[0].ctxFree(ctx);
                return tlsErr(a, "cannot load CA certificates from {opts.caFile}{opts.caDir}");
            }
        } else if a[0].defaultPaths(ctx) != 1 {
            a[0].ctxFree(ctx);
            return tlsErr(a, "cannot load the system's CA certificates");
        }
    } else {
        a[0].setVerify(ctx, SSL_VERIFY_NONE, mem.null<u8>());
    }
    if opts.certFile != "" {
        useCertKey(a, ctx, opts.certFile, opts.keyFile == "" ? opts.certFile : opts.keyFile)?;
    }
    if isDefault(opts) {
        if core.atomicCas(mem.addr(cell[2]), 0, core.bitcast<int>(ctx)) { return (ctx, false); }
        a[0].ctxFree(ctx);
        return (core.bitcast<*u8>(core.atomicLoad(mem.addr(cell[2]))), false);
    }
    (ctx, true)
}

fn useCertKey(*Api a, *u8 ctx, str certFile, str keyFile) : void ! net.NetError unsafe {
    if a[0].useChain(ctx, certFile.cstr()) != 1 {
        a[0].ctxFree(ctx);
        return tlsErr(a, "cannot load certificate {certFile}");
    }
    if a[0].useKey(ctx, keyFile.cstr(), SSL_FILETYPE_PEM) != 1 {
        a[0].ctxFree(ctx);
        return tlsErr(a, "cannot load private key {keyFile}");
    }
    if a[0].checkKey(ctx) != 1 {
        a[0].ctxFree(ctx);
        return tlsErr(a, "private key {keyFile} does not match certificate {certFile}");
    }
}

// isIpLiteral: an IPv4 dotted quad or anything with a colon (IPv6).
fn isIpLiteral(str host) : bool {
    if host.contains(":") { return true; }
    let parts = host.split(".");
    if parts.len != 4 { return false; }
    for p in parts {
        if p.isEmpty() || p.len > 3 { return false; }
        for c in p.chars() {
            if !c.isDigit() { return false; }
        }
    }
    true
}

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

fn leftUntil(int deadline) : int ! net.NetError {
    if deadline == 0 { return 0; }
    let left = deadline - core.nowNanos();
    if left <= 0 { return net.NetError.Timeout; }
    left
}

// handshake runs SSL_connect or SSL_accept to completion on a
// non-blocking socket.
fn handshake(*Api a, *u8 ssl, i32 fd, bool server, int deadline) : void ! net.NetError unsafe {
    loop {
        a[0].errClear();
        let r = server ? a[0].accept(ssl) : a[0].connect(ssl);
        if r == 1 { return; }
        let e = a[0].getError(ssl, r);
        if e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE {
            net.waitFd(fd, e == SSL_ERROR_WANT_WRITE, leftUntil(deadline)?)?;
            continue;
        }
        let vr = a[0].verifyResult(ssl);
        if !server && vr != 0 {
            a[0].errClear();
            return net.NetError.Tls("certificate verify failed: {cText(a[0].verifyErrString(int(vr)))}");
        }
        let code = a[0].errGet();
        if e == SSL_ERROR_SYSCALL && code == 0 {
            return net.NetError.Tls("handshake failed: the peer closed the connection");
        }
        return net.NetError.Tls(errText(a, code, "handshake failed"));
    }
}

// connect opens a TLS stream to "host:port".
async fn connect(str addr, Options opts = {}) : net.Stream ! net.NetError {
    let (host, port) = net.splitHostPort(addr)?;
    api()?; // fail before connecting when there is no OpenSSL
    let s = await net.tcpConnect(addr, opts.timeout)?;
    await client(s, host, opts)
}

// client starts TLS as the client on a connected stream (after a proxy's
// CONNECT, or STARTTLS) and returns it; host is the name to verify.
async fn client(net.Stream s, str host, Options opts = {}) : net.Stream ! net.NetError unsafe {
    let a = api()?;
    if s.isTls() { return net.NetError.Tls("the stream already uses TLS"); }
    let (ctx, owned) = clientCtx(a, opts)?;
    let ssl = a[0].sslNew(ctx);
    if owned { a[0].ctxFree(ctx); }
    if mem.isNull(ssl) { return tlsErr(a, "SSL_new failed"); }
    let name = opts.serverName != "" ? opts.serverName : host;
    a[0].setFd(ssl, s.rawFd());
    let ip = isIpLiteral(name);
    if !ip && name != "" { a[0].ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, 0, name.cstr()); }
    if opts.verify && name != "" {
        let ok = ip ? a[0].setIpAsc(a[0].get0Param(ssl), name.cstr()) : a[0].set1Host(ssl, name.cstr());
        if ok != 1 {
            a[0].sslFree(ssl);
            return net.NetError.Tls("cannot verify the name {name}");
        }
    }
    match handshake(a, ssl, s.rawFd(), false, deadlineOf(opts.timeout)) {
        Ok(v) => {},
        Err(e) => {
            a[0].sslFree(ssl);
            return e;
        },
    }
    s.attachSsl(ssl);
    s
}

// ServerConfig holds a server's certificate and key. Copies share them.
struct ServerConfig {
    priv *u8 ctx;
}

// serverConfig loads a PEM certificate chain and its private key (keyFile
// may be the same file as certFile).
fn serverConfig(str certFile, str keyFile) : ServerConfig ! net.NetError unsafe {
    let a = api()?;
    let ctx = newCtx(a, true)?;
    useCertKey(a, ctx, certFile, keyFile)?;
    ServerConfig { ctx: ctx }
}

impl ServerConfig {
    // accept runs the server side of the handshake on an accepted stream.
    async fn accept(view self, net.Stream s, Duration timeout = 10.s) : net.Stream ! net.NetError unsafe {
        let a = api()?;
        let ssl = a[0].sslNew(self.ctx);
        if mem.isNull(ssl) { return tlsErr(a, "SSL_new failed"); }
        a[0].setFd(ssl, s.rawFd());
        match handshake(a, ssl, s.rawFd(), true, deadlineOf(timeout)) {
            Ok(v) => {},
            Err(e) => {
                a[0].sslFree(ssl);
                return e;
            },
        }
        s.attachSsl(ssl);
        s
    }

    fn clone(view self) : ServerConfig unsafe {
        match api() {
            Ok(a) => a[0].ctxUpRef(self.ctx),
            Err(e) => 0,
        };
        ServerConfig { ctx: self.ctx }
    }

    fn drop(ref self) unsafe {
        match api() {
            Ok(a) => a[0].ctxFree(self.ctx),
            Err(e) => {},
        }
    }
}

// ---------------------------------------------------------------- for net.Stream

// sslRead reads at most n bytes; 0 at the end of the stream.
fn sslRead(*u8 ssl, i32 fd, *u8 p, int n, int timeoutNs) : int ! net.NetError unsafe {
    let a = api()?;
    let want = i32.wrap(n < 1073741824 ? n : 1073741824);
    loop {
        a[0].errClear();
        let r = a[0].read(ssl, p, want);
        if r > 0 { return int(r); }
        let e = a[0].getError(ssl, r);
        if e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE {
            net.waitFd(fd, e == SSL_ERROR_WANT_WRITE, timeoutNs)?;
            continue;
        }
        if e == SSL_ERROR_ZERO_RETURN { return 0; }
        let code = a[0].errGet();
        if e == SSL_ERROR_SYSCALL && code == 0 { return 0; }
        return net.NetError.Tls(errText(a, code, "read failed"));
    }
}

// sslWrite writes all n bytes (SSL_write's default) and returns n.
fn sslWrite(*u8 ssl, i32 fd, *u8 p, int n, int timeoutNs) : int ! net.NetError unsafe {
    let a = api()?;
    let want = i32.wrap(n < 1073741824 ? n : 1073741824);
    loop {
        a[0].errClear();
        let r = a[0].write(ssl, p, want);
        if r > 0 { return int(r); }
        let e = a[0].getError(ssl, r);
        if e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE {
            net.waitFd(fd, e == SSL_ERROR_WANT_WRITE, timeoutNs)?;
            continue;
        }
        if e == SSL_ERROR_ZERO_RETURN || e == SSL_ERROR_SYSCALL { return net.NetError.Closed; }
        return tlsErr(a, "write failed");
    }
}

fn sslPending(*u8 ssl) : int unsafe {
    match api() {
        Ok(a) => int(a[0].pending(ssl)),
        Err(e) => 0,
    }
}

fn sslVersion(*u8 ssl) : str unsafe {
    match api() {
        Ok(a) => cText(a[0].getVersion(ssl)),
        Err(e) => "",
    }
}

// shutdownSsl sends close_notify (once, without waiting for the peer's).
fn shutdownSsl(*u8 ssl) unsafe {
    match api() {
        Ok(a) => {
            a[0].shutdown(ssl);
            a[0].errClear();
        },
        Err(e) => {},
    }
}

// closeSsl sends close_notify if it can and frees the session.
fn closeSsl(*u8 ssl) unsafe {
    match api() {
        Ok(a) => {
            a[0].shutdown(ssl);
            a[0].errClear();
            a[0].sslFree(ssl);
        },
        Err(e) => {},
    }
}
