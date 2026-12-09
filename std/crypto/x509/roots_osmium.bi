// Trust anchors on Osmium OS.

fn pathListSep() : str { ":" }

fn osRoots(ref Roots roots) : void ! X509Error {
    let files = [
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/ssl/cert.pem",
    ];
    for f in files {
        if addPemFile(ref roots, f) && !roots.isEmpty() { return; }
    }
    addPemDir(ref roots, "/etc/ssl/certs");
}

fn osVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool { false }
