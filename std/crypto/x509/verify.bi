// Chain verification (RFC 5280 path validation, as webpki does it),
// signature checks, and host name and IP address matching (RFC 6125).

// Purpose is what the leaf certificate will be used for, checked
// against its extended key usage.
enum Purpose { ServerAuth, ClientAuth, Any }

// VerifyOptions say what to check besides the chain itself.
struct VerifyOptions {
    str name = "";                  // a DNS name or IP address the leaf must be valid for; "" skips the check
    int time = 0;                   // Unix seconds to check validity at; 0: now
    Purpose purpose = .ServerAuth;
    int maxIntermediates = 6;
}

// Roots is a set of trust anchors.
struct Roots {
    List<Certificate> certs;

    fn new() : Roots { Roots { certs: List<Certificate>() } }

    // fromPem reads every certificate in text (a CA bundle).
    fn fromPem(view str text) : Roots ! X509Error { Roots { certs: parsePemAll(text)? } }

    fn add(ref self, Certificate c) {
        for have in self.certs {
            if bytesEqual(have.raw, c.raw) { return; }
        }
        ref self.certs.push(c);
    }

    // addPem adds every certificate in text.
    fn addPem(ref self, view str text) : void ! X509Error {
        for c in parsePemAll(text)? { ref self.add(c); }
    }

    // addAll adds the anchors of other.
    fn addAll(ref self, view Roots other) {
        for c in other.certs { ref self.add(c); }
    }

    fn len(view self) : int { self.certs.len() }
    fn isEmpty(view self) : bool { self.certs.len() == 0 }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Roots({self.certs.len()})"); }
}

// now is the current Unix time in seconds.
fn now() : int { core.unixNanos() / 1000000000 }

// verify checks that leaf chains to one of roots through the
// intermediates (the certificates a TLS peer sent; the leaf may be among
// them), that every certificate on the path is valid now, correctly
// signed, a CA where it must be and within its issuers' name constraints,
// and that the leaf allows opts.purpose and opts.name. It returns the
// path, leaf first and the trust anchor last.
fn verify(view Certificate leaf, view List<Certificate> intermediates, view Roots roots, VerifyOptions opts) : List<Certificate> ! X509Error {
    let t = opts.time != 0 ? opts.time : now();
    let subject = leaf.subject.str();
    if leaf.unhandledCritical.len() > 0 { return X509Error.UnhandledCritical(leaf.unhandledCritical[0]); }
    if t < leaf.notBefore { return X509Error.NotYetValid(subject); }
    if t > leaf.notAfter { return X509Error.Expired(subject); }
    if !allowsPurpose(leaf, opts.purpose) { return X509Error.UsageMismatch(subject); }
    if opts.name != "" { verifyName(leaf, opts.name)?; }
    var path = List<Certificate>();
    ref path.push(leaf);
    // a leaf that is itself a trust anchor (a pinned self-signed
    // certificate) is trusted as it is
    for r in roots.certs {
        if bytesEqual(r.raw, leaf.raw) {
            ref path.push(r);
            return path;
        }
    }
    var X509Error last = X509Error.UnknownIssuer(subject);
    if buildPath(ref path, intermediates, roots, opts.purpose, t, opts.maxIntermediates, ref last) { return path; }
    last
}

// buildPath extends path (whose last certificate still needs an issuer)
// to a trust anchor, depth first, trying every candidate issuer.
fn buildPath(ref List<Certificate> path, view List<Certificate> pool, view Roots roots, Purpose purpose, int t, int maxInter, ref X509Error last) : bool {
    let cert = path[path.len() - 1];
    let below = path.len() - 1;      // intermediates under the issuer we look for (the leaf not counted)
    for r in roots.certs {
        if !bytesEqual(r.subject.raw, cert.issuer.raw) { continue; }
        if !keyIdsAgree(cert, r) { continue; }
        let key = match anchorKey(r) {
            Ok(k) => k,
            Err(e) => {
                last = e;
                continue;
            },
        };
        match checkSignatureWith(cert, key) {
            Ok(v) => {},
            Err(e) => {
                last = e;
                continue;
            },
        }
        ref path.push(r);
        match checkNameConstraints(path) {
            Ok(v) => { return true; },
            Err(e) => { last = e; },
        }
        ref path.pop();
    }
    if below >= maxInter {
        last = X509Error.PathTooLong(cert.subject.str());
        return false;
    }
    for cand in pool {
        if !bytesEqual(cand.subject.raw, cert.issuer.raw) { continue; }
        if !keyIdsAgree(cert, cand) { continue; }
        var loops = false;
        for p in path {
            if bytesEqual(p.raw, cand.raw) { loops = true; }
        }
        if loops { continue; }
        match checkIssuer(cand, below, purpose, t) {
            Ok(v) => {},
            Err(e) => {
                last = e;
                continue;
            },
        }
        match checkSignature(cert, cand) {
            Ok(v) => {},
            Err(e) => {
                last = e;
                continue;
            },
        }
        ref path.push(cand);
        if buildPath(ref path, pool, roots, purpose, t, maxInter, ref last) { return true; }
        ref path.pop();
    }
    false
}

// keyIdsAgree: when both carry key identifiers, the child's authority
// key identifier names the issuer's subject key identifier.
fn keyIdsAgree(view Certificate child, view Certificate issuer) : bool {
    if child.authorityKeyId.len() == 0 || issuer.subjectKeyId.len() == 0 { return true; }
    bytesEqual(child.authorityKeyId, issuer.subjectKeyId)
}

// checkIssuer checks an intermediate CA certificate that has `below`
// intermediates under it on the path (the leaf not counted).
fn checkIssuer(view Certificate c, int below, Purpose purpose, int t) : void ! X509Error {
    let subject = c.subject.str();
    if c.unhandledCritical.len() > 0 { return X509Error.UnhandledCritical(c.unhandledCritical[0]); }
    if t < c.notBefore { return X509Error.NotYetValid(subject); }
    if t > c.notAfter { return X509Error.Expired(subject); }
    if !c.hasBasicConstraints || !c.isCa { return X509Error.NotCa(subject); }
    if c.keyUsage >= 0 && (c.keyUsage & KU_KEY_CERT_SIGN) == 0 { return X509Error.NotCa(subject); }
    if c.pathLen >= 0 && below > c.pathLen { return X509Error.PathTooLong(subject); }
    if !allowsPurpose(c, purpose) { return X509Error.UsageMismatch(subject); }
}

// allowsPurpose: no extended key usage, or one that includes the purpose
// (or anyExtendedKeyUsage).
fn allowsPurpose(view Certificate c, Purpose purpose) : bool {
    if !c.hasExtKeyUsage { return true; }
    let want = match purpose {
        ServerAuth => EKU_SERVER_AUTH,
        ClientAuth => EKU_CLIENT_AUTH,
        Any => "",
    };
    if want == "" { return true; }
    c.extKeyUsage.contains(want) || c.extKeyUsage.contains(EKU_ANY)
}

// checkSignature checks that issuer's key signed c.
fn checkSignature(view Certificate c, view Certificate issuer) : void ! X509Error { checkSignatureWith(c, issuer.publicKey()?) }

fn checkSignatureWith(view Certificate c, view crypto.PublicKey key) : void ! X509Error {
    if !verifySignature(key, c.sigAlg, c.sigParams, c.tbs, c.signature, true)? {
        return X509Error.BadSignature(c.subject.str());
    }
}

// anchorKey is a trust anchor's public key, decoded once per process: an
// RSA key's Montgomery constants take a fraction of a millisecond, which
// every handshake would pay again. Up to 1024 keys are kept.
fn anchorKey(view Certificate c) : crypto.PublicKey ! X509Error unsafe {
    let cell = mem.cast<int>(core.static<[4]int>("x509.anchorkeys"));
    loop {
        let st = core.atomicLoad(mem.addr(cell[0]));
        if st == 2 { break; }
        if st == 0 && core.atomicCas(mem.addr(cell[0]), 0, 1) {
            let p = mem.alloc<Mutex<Map<str, crypto.PublicKey>>>(1);
            mem.write(p, 0, Mutex<Map<str, crypto.PublicKey>>.new(Map<str, crypto.PublicKey>.new()));
            cell[1] = core.bitcast<int>(p);
            core.atomicStore(mem.addr(cell[0]), 2);
            break;
        }
        core.sleepRaw(1000);
    }
    let cache = mem.cast<Mutex<Map<str, crypto.PublicKey>>>(core.bitcast<*u8>(cell[1]));
    let id = core.strFromBytes(c.spki.asSlice().data(), c.spki.len());
    var crypto.PublicKey? found = null;
    cache[0].lock((ref Map<str, crypto.PublicKey> m) => { found = m.get(id); });
    let have = found;
    if have != null { return have; }
    let key = c.publicKey()?;
    cache[0].lock((ref Map<str, crypto.PublicKey> m) => {
        if m.len() >= 1024 { ref m.clear(); }
        ref m.set(id, key);
    });
    key
}

// verifySignature checks a signature made with one of the X.509
// signature algorithms (alg is its OID, params its parameters' encoding)
// over message. strict refuses SHA-1 and RSA keys under 2048 bits, as
// for certificates on a path. An algorithm or key this module does not
// support is an error rather than false.
fn verifySignature(view crypto.PublicKey key, view str alg, view List<u8> params, view List<u8> message, view List<u8> sig, bool strict) : bool ! X509Error {
    if alg == OID_ED25519 {
        return match key {
            Ed25519(k) => crypto.ed25519Verify(k, message, sig),
            _ => false,
        };
    }
    if alg == OID_ECDSA_SHA256 || alg == OID_ECDSA_SHA384 || alg == OID_ECDSA_SHA512 {
        let h = alg == OID_ECDSA_SHA256 ? crypto.Hash.Sha256 : (alg == OID_ECDSA_SHA384 ? crypto.Hash.Sha384 : crypto.Hash.Sha512);
        if params.len() != 0 { return false; }
        return match key {
            P256(k) => match crypto.ecdsaSignatureFromDer(sig) {
                Ok(raw) => k.verifyDigest(crypto.hash(h, message), raw),
                Err(e) => false,
            },
            P384(k) => k.verifyDer(h, message, sig),
            _ => false,
        };
    }
    if alg == OID_SHA256_RSA || alg == OID_SHA384_RSA || alg == OID_SHA512_RSA || alg == OID_SHA1_RSA {
        if strict && alg == OID_SHA1_RSA { return X509Error.UnsupportedSignature("sha1WithRSAEncryption"); }
        let h = rsaHash(alg);
        return match key {
            Rsa(k) => {
                if strict && k.bits() < 2048 { return X509Error.UnsupportedSignature("RSA with a {k.bits()}-bit key"); }
                k.verifyPkcs1v15(h, message, sig)
            },
            _ => false,
        };
    }
    if alg == OID_RSA_PSS {
        let (h, salt) = pssParams(params)?;
        return match key {
            Rsa(k) => {
                if strict && k.bits() < 2048 { return X509Error.UnsupportedSignature("RSA with a {k.bits()}-bit key"); }
                k.verifyPss(h, message, sig, salt)
            },
            _ => false,
        };
    }
    X509Error.UnsupportedSignature(alg)
}

fn rsaHash(view str alg) : crypto.Hash {
    match alg {
        "1.2.840.113549.1.1.5" => crypto.Hash.Sha1,
        "1.2.840.113549.1.1.12" => crypto.Hash.Sha384,
        "1.2.840.113549.1.1.13" => crypto.Hash.Sha512,
        _ => crypto.Hash.Sha256,
    }
}

fn hashOfOid(view str oid) : crypto.Hash? {
    match oid {
        "2.16.840.1.101.3.4.2.1" => crypto.Hash.Sha256,
        "2.16.840.1.101.3.4.2.2" => crypto.Hash.Sha384,
        "2.16.840.1.101.3.4.2.3" => crypto.Hash.Sha512,
        _ => null,
    }
}

// pssParams reads RSASSA-PSS-params: the hash (SHA-256, -384 or -512),
// which MGF1 must use too, and the salt length. Omitted fields default
// to SHA-1, which is refused.
fn pssParams(view List<u8> params) : (crypto.Hash, int) ! X509Error {
    match pssRead(params) {
        Ok(v) => v,
        Err(e) => X509Error.UnsupportedSignature("RSASSA-PSS parameters: {e.message()}"),
    }
}

fn pssRead(view List<u8> params) : (crypto.Hash, int) ! der.DerError {
    var top = der.Reader.new(params);
    var seq = ref top.readSequence()?;
    top.finish()?;
    var hr = ref seq.readExplicit(0)?;
    if hr == null { return der.DerError.Malformed(0, "SHA-1 (the default hash)"); }
    let (hoid, hp) = ref readAlg(ref hr)?;
    let h = hashOfOid(hoid);
    if h == null { return der.DerError.Malformed(0, "hash {hoid}"); }
    var mr = ref seq.readExplicit(1)?;
    if mr == null { return der.DerError.Malformed(0, "MGF1 with SHA-1 (the default)"); }
    let (moid, mp) = ref readAlg(ref mr)?;
    if moid != OID_MGF1 { return der.DerError.Malformed(0, "mask generation {moid}"); }
    var mpr = der.Reader.new(mp);
    let (mhoid, mhp) = ref readAlg(ref mpr)?;
    if mhoid != hoid { return der.DerError.Malformed(0, "MGF1 over another hash"); }
    var salt = 20;
    var sr = ref seq.readExplicit(2)?;
    if sr != null { salt = int(ref sr.readInt()?); }
    var tr = ref seq.readExplicit(3)?;
    if tr != null {
        let tf = ref tr.readInt()?;
        if tf != 1 { return der.DerError.Malformed(0, "trailer field {tf}"); }
    }
    seq.finish()?;
    if salt < 0 { return der.DerError.Malformed(0, "negative salt length"); }
    (h, salt)
}

// ---------------------------------------------------------------- names

// verifyName checks that c is valid for name: a DNS name matched against
// its subjectAltName dNSName entries (with wildcards as RFC 6125 allows
// them: "*" as the whole leftmost label, matching exactly one label), or
// an IPv4 or IPv6 address matched against its iPAddress entries. The
// subject's common name is not used, as in browsers.
fn verifyName(view Certificate c, view str name) : void ! X509Error {
    let ip = parseIp(name);
    if ip != null {
        for a in c.ipAddresses {
            if bytesEqual(a, ip) { return; }
        }
        return X509Error.NameMismatch(name);
    }
    let want = normalizeDns(name);
    if want == "" { return X509Error.NameMismatch(name); }
    for d in c.dnsNames {
        if matchDns(d, want) { return; }
    }
    X509Error.NameMismatch(name)
}

// normalizeDns lowercases a reference DNS name and drops one trailing
// dot; "" when it is not a valid host name.
fn normalizeDns(view str name) : str {
    var n = name.toLower();
    if n.endsWith(".") { n = n.sub(0, n.len() - 1); }
    if n.len() == 0 || n.len() > 253 { return ""; }
    for label in n.split(".") {
        if label.len() == 0 || label.len() > 63 { return ""; }
        for i in 0..label.len() {
            let ch = label.byteAt(i);
            let ok = (ch >= 97 && ch <= 122) || (ch >= 48 && ch <= 57) || ch == 45 || ch == 95;
            if !ok { return ""; }
        }
    }
    n
}

// matchDns matches a presented dNSName against a normalized reference
// name.
fn matchDns(view str presented, view str want) : bool {
    var p = presented.toLower();
    if p.endsWith(".") { p = p.sub(0, p.len() - 1); }
    if p.len() == 0 { return false; }
    if !p.startsWith("*.") { return p == want; }
    let rest = p.sub(2, p.len());
    // "*.com" is too broad, and the wildcard covers one whole label
    if !rest.contains(".") || rest.contains("*") { return false; }
    let dot = want.find(".");
    if dot == null || dot == 0 { return false; }
    want.sub(dot + 1, want.len()) == rest
}

// parseIp reads an IPv4 dotted quad or an IPv6 address (optionally in
// brackets) as 4 or 16 bytes; null when name is neither.
fn parseIp(view str name) : List<u8>? {
    var s = name;
    if s.startsWith("[") && s.endsWith("]") { s = s.sub(1, s.len() - 1); }
    if s.contains(":") { return parseIp6(s); }
    parseIp4(s)
}

fn parseIp4(view str s) : List<u8>? {
    let parts = s.split(".");
    if parts.len() != 4 { return null; }
    var out = List<u8>();
    for p in parts {
        if p.len() == 0 || p.len() > 3 || (p.len() > 1 && p.byteAt(0) == 48) { return null; }
        var v = 0;
        for i in 0..p.len() {
            let ch = p.byteAt(i);
            if ch < 48 || ch > 57 { return null; }
            v = v * 10 + int(ch - 48);
        }
        if v > 255 { return null; }
        ref out.push(u8.wrap(v));
    }
    out
}

fn parseIp6(view str text) : List<u8>? {
    var s = text;
    let pct = s.find("%");
    if pct != null { s = s.sub(0, pct); }     // a zone index is not part of the address
    var head = List<u8>();
    var tail = List<u8>();
    var gap = false;
    var parts = List<str>();
    let dbl = s.find("::");
    if dbl != null {
        gap = true;
        let a = s.sub(0, dbl);
        let b = s.sub(dbl + 2, s.len());
        if b.contains("::") { return null; }
        if !groups6(a, ref head, false) { return null; }
        if !groups6(b, ref tail, true) { return null; }
    } else {
        if !groups6(s, ref head, true) { return null; }
    }
    let total = head.len() + tail.len();
    if gap ? total > 14 : total != 16 { return null; }
    var out = head;
    while out.len() + tail.len() < 16 { ref out.push(0); }
    ref out.append(tail);
    out
}

// groups6 appends the bytes of colon-separated hex groups; the last may
// be a dotted IPv4 address when allowV4.
fn groups6(view str s, ref List<u8> out, bool allowV4) : bool {
    if s.len() == 0 { return true; }
    let parts = s.split(":");
    for i in 0..parts.len() {
        let p = parts[i];
        if i == parts.len() - 1 && allowV4 && p.contains(".") {
            let v4 = parseIp4(p);
            if v4 == null { return false; }
            ref out.append(v4);
            return true;
        }
        if p.len() == 0 || p.len() > 4 { return false; }
        var v = 0;
        for j in 0..p.len() {
            let d = hexDigit(p.byteAt(j));
            if d < 0 { return false; }
            v = v * 16 + d;
        }
        ref out.push(u8.wrap(v >> 8));
        ref out.push(u8.wrap(v));
    }
    true
}

fn hexDigit(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

// ---------------------------------------------------------------- name constraints

// checkNameConstraints applies the name constraints of every CA on path
// (leaf first) to the names of the certificates below it.
fn checkNameConstraints(view List<Certificate> path) : void ! X509Error {
    for i in 1..path.len() {
        let ca = path[i];
        if !ca.hasNameConstraints { continue; }
        for j in 0..i {
            let c = path[j];
            for d in c.dnsNames {
                var name = d.toLower();
                if name.endsWith(".") { name = name.sub(0, name.len() - 1); }
                let bare = name.startsWith("*.") ? name.sub(2, name.len()) : name;
                if !dnsAllowed(bare, ca) { return X509Error.NameConstraints("{d} is outside the constraints of {ca.subject.str()}"); }
            }
            for a in c.ipAddresses {
                if !ipAllowed(a, ca) { return X509Error.NameConstraints("an IP address is outside the constraints of {ca.subject.str()}"); }
            }
        }
    }
}

fn dnsInSubtree(view str name, view str base0) : bool {
    var base = base0;
    if base.endsWith(".") { base = base.sub(0, base.len() - 1); }
    if base.len() == 0 { return true; }
    if base.startsWith(".") { return name.endsWith(base); }
    name == base || name.endsWith(".{base}")
}

fn dnsAllowed(view str name, view Certificate ca) : bool {
    for s in ca.excluded {
        if !s.other && s.ip.len() == 0 && dnsInSubtree(name, s.dns) { return false; }
    }
    var any = false;
    for s in ca.permitted {
        if s.other || s.ip.len() != 0 { continue; }
        any = true;
        if dnsInSubtree(name, s.dns) { return true; }
    }
    !any
}

fn ipInSubtree(view List<u8> ip, view Subtree s) : bool {
    if s.ip.len() != ip.len() { return false; }
    for i in 0..ip.len() {
        if (ip[i] & s.mask[i]) != (s.ip[i] & s.mask[i]) { return false; }
    }
    true
}

fn ipAllowed(view List<u8> ip, view Certificate ca) : bool {
    for s in ca.excluded {
        if ipInSubtree(ip, s) { return false; }
    }
    var any = false;
    for s in ca.permitted {
        if s.ip.len() != ip.len() { continue; }
        any = true;
        if ipInSubtree(ip, s) { return true; }
    }
    !any
}
