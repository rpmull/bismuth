// Configuration: client Options (trust anchors, verifiers, ALPN, client
// certificates), CertifiedKey, and ServerConfig, whose settings can be
// swapped while it serves (certificate rotation without a restart).

enum Version { Tls12, Tls13 }

fn versionNumber(Version v) : int {
    match v {
        Tls12 => VERSION_12,
        Tls13 => VERSION_13,
    }
}

// CertifiedKey is a certificate chain, leaf first, with the leaf's
// private key (Ed25519, P-256 or RSA).
struct CertifiedKey {
    List<x509.Certificate> chain;
    crypto.PrivateKey key;

    // fromPem reads a PEM certificate chain and a PEM private key (PKCS#8,
    // SEC1 or PKCS#1), checking that the key belongs to the leaf.
    fn fromPem(view str certPem, view str keyPem) : CertifiedKey ! net.NetError {
        let chain = match x509.parsePemAll(certPem) {
            Ok(c) => c,
            Err(e) => { return tlsError("cannot read the certificate chain: {e.message()}"); },
        };
        let key = match crypto.PrivateKey.parsePem(keyPem) {
            Ok(k) => k,
            Err(e) => { return tlsError("cannot read the private key: {e}"); },
        };
        CertifiedKey.new(chain, key)
    }

    // new pairs a chain (leaf first) with the leaf's key.
    fn new(List<x509.Certificate> chain, crypto.PrivateKey key) : CertifiedKey ! net.NetError {
        if chain.len() == 0 { return tlsError("no certificate in the chain"); }
        if !sameBytes(chain[0].spki, key.publicKey().encodeSpki()) {
            return tlsError("the private key does not match the certificate {chain[0].subject.str()}");
        }
        if signSchemes(key, false).len() == 0 { return tlsError("the private key cannot sign"); }
        CertifiedKey { chain: chain, key: key }
    }

    // load reads the chain and key from PEM files (keyFile may be
    // certFile).
    fn load(str certFile, str keyFile) : CertifiedKey ! net.NetError {
        let cert = match fs.readText(certFile) {
            Ok(t) => t,
            Err(e) => { return tlsError("cannot load certificate {certFile}"); },
        };
        let key = match fs.readText(keyFile) {
            Ok(t) => t,
            Err(e) => { return tlsError("cannot load private key {keyFile}"); },
        };
        CertifiedKey.fromPem(cert, key)
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("CertifiedKey({self.chain[0].subject.str()})"); }
}

// PeerInfo is what a custom verifier is given: the peer's chain as sent
// (leaf first) and the name the client asked for.
struct PeerInfo {
    List<x509.Certificate> chain;
    str serverName;
}

enum VerifyMode { Standard, Custom, Pinned, None }

fn acceptAll(view PeerInfo p) : void ! str {}

// Verifier decides whether a client trusts a server's certificates:
// standard() checks the chain against the trust anchors and the name,
// pinned(spkiSha256s) accepts a leaf whose SubjectPublicKeyInfo has one of
// the SHA-256 digests (Certificate.spkiSha256(); mesh peers with
// self-signed certificates), custom(f) runs f instead (an error text
// rejects the peer), none() accepts anything (tests only). Lambdas
// capture local variables by reference, so a custom check must capture
// nothing that dies before the connection is made.
struct Verifier {
    VerifyMode mode = .Standard;
    fn(view PeerInfo) : void ! str check = acceptAll;
    List<List<u8>> pins = List<List<u8>>();

    fn standard() : Verifier { Verifier {} }

    fn none() : Verifier { Verifier { mode: .None } }

    fn custom(fn(view PeerInfo) : void ! str f) : Verifier { Verifier { mode: .Custom, check: f } }

    fn pinned(List<List<u8>> spkiSha256) : Verifier { Verifier { mode: .Pinned, pins: spkiSha256 } }
}

// Options for a TLS client. Every field has a default.
struct Options {
    bool verify = true;          // verify the server's certificate chain and name (false: Verifier.none())
    str caFile = "";             // PEM file of CAs to trust instead of the system's
    str caDir = "";              // directory of PEM CA certificates, likewise
    x509.Roots roots = x509.Roots.new();   // CAs to trust, in memory, likewise
    bool systemRoots = false;    // trust the system's CAs as well as caFile, caDir and roots
    Verifier verifier = {};      // a custom check instead of the standard one
    str serverName = "";         // name for SNI and verification; default: the host
    List<str> alpn = List<str>();          // ALPN protocols to offer ("h2", "http/1.1")
    str certFile = "";           // client certificate chain (PEM), for servers that ask
    str keyFile = "";            // its private key (PEM)
    CertifiedKey? clientCert = null;       // or the client certificate in memory
    Version minVersion = .Tls12;
    Version maxVersion = .Tls13;
    List<int> cipherSuites = List<int>();  // to offer, preferred first (TLS_AES_128_GCM_SHA256, ...); empty: all
    List<int> groups = List<int>();        // to offer (GROUP_X25519, GROUP_SECP256R1), the first with a key share; empty: both
    Duration timeout = 10.s;     // for connecting and for the handshake
}

// ClientAuth is whether a server asks for client certificates.
enum ClientAuth { None, Optional, Required }

// Hello is what a certificate resolver sees of a ClientHello.
struct Hello {
    str serverName;              // SNI, "" without
    List<int> sigSchemes;        // the client's signature_algorithms
    List<str> alpn;              // the protocols the client offers
}

fn noResolve(view Hello h) : CertifiedKey? { null }

// ServerOptions configure a server. certs holds the certificates to
// serve: among those valid for the client's SNI name (all of them when
// none is), the first whose key signs in a way the client accepts. resolve, when given, chooses instead (returning null falls
// back to certs); like a custom verifier, it must not capture locals that
// die while the server runs.
struct ServerOptions {
    List<CertifiedKey> certs = List<CertifiedKey>();
    fn(view Hello) : CertifiedKey? resolve = noResolve;
    List<str> alpn = List<str>();          // in preference order; a client offering none of them is refused
    ClientAuth clientAuth = .None;
    x509.Roots clientRoots = x509.Roots.new();   // anchors for client certificates
    Version minVersion = .Tls12;
    Version maxVersion = .Tls13;
    List<int> cipherSuites = List<int>();  // to accept, preferred first; empty: all
    List<int> groups = List<int>();        // likewise for key exchange groups
}

struct ServerBox {
    int rc;
    Mutex<Shared<ServerOptions>> cur;
}

// ServerConfig holds a server's settings. Copies share them, and update
// (or setCertificate) replaces them for every later handshake while
// connections in progress keep the ones they started with.
struct ServerConfig {
    priv *ServerBox b;

    fn new(ServerOptions opts) : ServerConfig ! net.NetError unsafe {
        checkServerOptions(opts)?;
        let b = mem.alloc<ServerBox>(1);
        mem.write(b, 0, ServerBox { rc: 1, cur: Mutex<Shared<ServerOptions>>.new(Shared<ServerOptions>.new(opts)) });
        ServerConfig { b: b }
    }

    // options is a snapshot of the current settings.
    fn options(view self) : Shared<ServerOptions> unsafe { self.b[0].cur.get() }

    // update replaces the settings for later handshakes.
    fn update(view self, ServerOptions opts) : void ! net.NetError unsafe {
        checkServerOptions(opts)?;
        self.b[0].cur.set(Shared<ServerOptions>.new(opts));
    }

    // setCertificate replaces the served certificates with one (a renewed
    // certificate, say), keeping the other settings.
    fn setCertificate(view self, CertifiedKey ck) {
        let cur = self.options();
        var o = ServerOptions {
            certs: [ck], resolve: cur.resolve, alpn: cur.alpn, clientAuth: cur.clientAuth,
            clientRoots: cur.clientRoots, minVersion: cur.minVersion, maxVersion: cur.maxVersion,
            cipherSuites: cur.cipherSuites, groups: cur.groups,
        };
        unsafe { self.b[0].cur.set(Shared<ServerOptions>.new(o)); }
    }

    fn clone(view self) : ServerConfig unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        ServerConfig { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) == 1 {
            mem.drop(self.b, 0);
            mem.free(self.b);
        }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("ServerConfig"); }
}

fn checkServerOptions(view ServerOptions o) : void ! net.NetError {
    for id in o.cipherSuites {
        if suiteOf(id) == null { return tlsError("unsupported cipher suite 0x{id:x}"); }
    }
    for g in o.groups {
        if !groups().contains(g) { return tlsError("unsupported group 0x{g:x}"); }
    }
    if versionNumber(o.minVersion) > versionNumber(o.maxVersion) { return tlsError("minVersion is above maxVersion"); }
}

// serverConfig loads a PEM certificate chain and its private key (keyFile
// may be the same file as certFile).
fn serverConfig(str certFile, str keyFile) : ServerConfig ! net.NetError {
    ServerConfig.new({ certs: [CertifiedKey.load(certFile, keyFile)?] })
}

// serverConfigPem is serverConfig for PEM text in memory.
fn serverConfigPem(str certPem, str keyPem) : ServerConfig ! net.NetError {
    ServerConfig.new({ certs: [CertifiedKey.fromPem(certPem, keyPem)?] })
}
