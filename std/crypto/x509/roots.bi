// The operating system's trust anchors, as rustls-native-certs finds
// them: SSL_CERT_FILE and SSL_CERT_DIR when set (on every OS), else the
// distribution's CA bundle on Linux, the system and admin anchors of
// Security.framework on macOS (loaded at run time), and the ROOT
// certificate store on Windows (crypt32). Loaded once per process.

import std.encoding.der;
import std.encoding.pem;
import std.io.fs;
import std.os;

// systemRoots returns the OS's trust anchors. Certificates the store
// holds that this module cannot parse are skipped; finding none at all is
// X509Error.Io.
fn systemRoots() : Roots ! X509Error unsafe {
    let p = systemRootsRef()?;
    p[0]
}

// systemRootsRef is the process's shared copy of systemRoots, loaded on
// first use. It is never freed.
fn systemRootsRef() : *Roots ! X509Error unsafe {
    let cell = mem.cast<int>(core.static<[4]int>("x509.roots"));
    loop {
        let st = core.atomicLoad(mem.addr(cell[0]));
        if st == 2 { return mem.cast<Roots>(core.bitcast<*u8>(cell[1])); }
        if st == 0 && core.atomicCas(mem.addr(cell[0]), 0, 1) {
            let r = match loadSystemRoots() {
                Ok(v) => v,
                Err(e) => {
                    // let a later call try again (the store may appear)
                    core.atomicStore(mem.addr(cell[0]), 0);
                    return e;
                },
            };
            let p = mem.alloc<Roots>(1);
            mem.write(p, 0, r);
            cell[1] = core.bitcast<int>(p);
            core.atomicStore(mem.addr(cell[0]), 2);
            continue;
        }
        core.sleepRaw(100000);
    }
}

// systemVerify asks the operating system's own verifier about chain (the
// leaf first) for name, where it can trust more than systemRoots holds:
// Windows fetches a root it has not stored yet as it builds the chain.
// False elsewhere, and when SSL_CERT_FILE or SSL_CERT_DIR choose the
// anchors. Use it after verify fails with UnknownIssuer against
// systemRoots, which checked the rest.
fn systemVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool {
    if os.env("SSL_CERT_FILE") != null || os.env("SSL_CERT_DIR") != null { return false; }
    osVerify(chain, name, purpose)
}

fn loadSystemRoots() : Roots ! X509Error {
    var roots = Roots.new();
    let file = os.env("SSL_CERT_FILE");
    let dir = os.env("SSL_CERT_DIR");
    if file != null || dir != null {
        if file != null { addPemFile(ref roots, file); }
        if dir != null {
            for d in dir.split(pathListSep()) { addPemDir(ref roots, d); }
        }
        if roots.isEmpty() { return X509Error.Io("no certificates in SSL_CERT_FILE or SSL_CERT_DIR"); }
        return roots;
    }
    osRoots(ref roots)?;
    if roots.isEmpty() { return X509Error.Io("the system's trust store is empty"); }
    roots
}

// addPemFile adds the certificates of a PEM file, skipping blocks that do
// not parse; false when the file cannot be read.
fn addPemFile(ref Roots roots, view str path) : bool {
    let text = match fs.readText(path) {
        Ok(t) => t,
        Err(e) => { return false; },
    };
    addPemText(ref roots, text);
    true
}

fn addPemText(ref Roots roots, view str text) {
    let blocks = match pem.decodeAll(text) {
        Ok(b) => b,
        Err(e) => { return; },
    };
    for b in blocks {
        if b.label != "CERTIFICATE" && b.label != "TRUSTED CERTIFICATE" { continue; }
        // OpenSSL's TRUSTED CERTIFICATE appends trust settings after the
        // certificate; parse reads the certificate alone
        match parseLeading(b.bytes) {
            Ok(c) => ref roots.add(c),
            Err(e) => {},
        }
    }
}

// parseLeading parses the certificate at the start of data, ignoring
// what follows it.
fn parseLeading(view List<u8> data) : Certificate ! X509Error {
    var r = der.Reader.new(data);
    let el = match ref r.read() {
        Ok(e) => e,
        Err(e) => { return malformed("certificate", e); },
    };
    parse(el.raw())
}

// addPemDir adds the certificates of every PEM file in a directory (the
// hashed links of c_rehash and the .pem and .crt files beside them).
fn addPemDir(ref Roots roots, view str dir) {
    let names = match fs.listDir(dir) {
        Ok(n) => n,
        Err(e) => { return; },
    };
    for n in names {
        if n.startsWith(".") { continue; }
        if !(n.endsWith(".pem") || n.endsWith(".crt") || isHashName(n)) { continue; }
        addPemFile(ref roots, "{dir}/{n}");
    }
}

// isHashName matches c_rehash's "5ad8a5d6.0" names.
fn isHashName(view str n) : bool {
    if n.len() < 10 || n.byteAt(8) != 46 { return false; }
    for i in 0..8 {
        if hexDigit(n.byteAt(i)) < 0 { return false; }
    }
    for i in 9..n.len() {
        let c = n.byteAt(i);
        if c < 48 || c > 57 { return false; }
    }
    true
}
