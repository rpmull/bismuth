// Trust anchors on Linux: the first CA bundle file that exists (the
// paths openssl-probe knows, for Debian, Fedora, RHEL, SUSE, Alpine and
// others), else the certificate directories.

fn pathListSep() : str { ":" }

fn osRoots(ref Roots roots) : void ! X509Error {
    let files = [
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/pki/tls/certs/ca-bundle.crt",
        "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
        "/etc/ssl/ca-bundle.pem",
        "/etc/pki/tls/cacert.pem",
        "/etc/ssl/cert.pem",
        "/usr/local/share/certs/ca-root-nss.crt",
        "/opt/etc/ssl/certs/ca-certificates.crt",
    ];
    for f in files {
        if addPemFile(ref roots, f) && !roots.isEmpty() { return; }
    }
    for d in ["/etc/ssl/certs", "/etc/pki/tls/certs", "/system/etc/security/cacerts"] { addPemDir(ref roots, d); }
}

// osVerify: no verifier of the system's beyond its anchors here.
fn osVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool { false }
