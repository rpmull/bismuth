// Building certificates and certificate requests (what rcgen does): a
// Template describes the certificate, and selfSigned or issue signs it
// with an Ed25519, P-256 or RSA key (RSA signs PKCS#1 v1.5 with SHA-256).
// csr makes a PKCS#10 request (RFC 2986), as ACME's finalize step takes.
//
//   let caKey = crypto.PrivateKey.P256(crypto.P256Key.generate()?);
//   let ca = x509.selfSigned({ subject: x509.Name.cn("Test CA"), isCa: true }, caKey)?;
//   let key = crypto.PrivateKey.P256(crypto.P256Key.generate()?);
//   let leaf = x509.issue({ subject: x509.Name.cn("localhost"), dnsNames: ["localhost"],
//                           ipAddresses: ["127.0.0.1"] }, key.publicKey(), ca, caKey)?;

const OID_EXTENSION_REQUEST = "1.2.840.113549.1.9.14";

// Template describes a certificate to build. Every field but subject has
// a default.
struct Template {
    Name subject;
    List<u8> serial = List<u8>();         // big-endian; default: 16 random bytes
    int notBefore = 0;                    // Unix seconds; default: an hour ago
    int notAfter = 0;                     // default: 90 days after notBefore
    List<str> dnsNames = List<str>();     // subjectAltName entries
    List<str> ipAddresses = List<str>();  // as text: "127.0.0.1", "::1"
    List<str> emails = List<str>();
    List<str> uris = List<str>();
    bool isCa = false;
    int pathLen = -1;                     // a CA's pathLenConstraint; -1 for none
    int keyUsage = -1;                    // KU_* bits; default: keyCertSign and cRLSign for a CA, digitalSignature otherwise
    List<str> extKeyUsage = List<str>();  // EKU_* OIDs; none by default
    List<Subtree> permitted = List<Subtree>();   // name constraints (a CA)
    List<Subtree> excluded = List<Subtree>();
}

// selfSigned builds a certificate for key, signed by key itself (the
// issuer is the subject).
fn selfSigned(view Template t, view crypto.PrivateKey key) : Certificate ! X509Error {
    let pub = key.publicKey();
    let spki = pub.encodeSpki();
    let kid = keyId(spki);
    build(t, spki, t.subject.raw, kid, key)
}

// issue builds a certificate for subjectKey signed by the CA certificate
// issuer with its private key issuerKey.
fn issue(view Template t, view crypto.PublicKey subjectKey, view Certificate issuer, view crypto.PrivateKey issuerKey) : Certificate ! X509Error {
    let issuerKid = issuer.subjectKeyId.len() > 0 ? issuer.subjectKeyId : keyId(issuer.spki);
    build(t, subjectKey.encodeSpki(), issuer.subject.raw, issuerKid, issuerKey)
}

// keyId is a subject key identifier for an encoded public key: the first
// 20 bytes of its SHA-256 digest (RFC 7093's first method).
fn keyId(view List<u8> spki) : List<u8> { crypto.sha256(spki).asSlice().sub(0, 20).toList() }

// signatureAlgorithm is the AlgorithmIdentifier key signs with.
fn writeSigAlg(ref der.Writer w, view crypto.PrivateKey key) : void ! X509Error {
    ref w.begin(der.SEQUENCE);
    match key {
        Ed25519(k) => ref w.writeOid(OID_ED25519),
        P256(k) => ref w.writeOid(OID_ECDSA_SHA256),
        Rsa(k) => {
            ref w.writeOid(OID_SHA256_RSA);
            ref w.writeNull();
        },
        X25519(k) => { return X509Error.UnsupportedSignature("X25519 keys cannot sign"); },
    }
    ref w.end();
}

// signWith signs data with key, in the form an X.509 signature takes.
fn signWith(view crypto.PrivateKey key, view List<u8> data) : List<u8> ! X509Error {
    match key {
        Ed25519(k) => k.sign(data),
        P256(k) => k.signDer(data),
        Rsa(k) => match k.signPkcs1v15(crypto.Hash.Sha256, data) {
            Ok(s) => s,
            Err(e) => X509Error.UnsupportedSignature("rsa: {e}"),
        },
        X25519(k) => X509Error.UnsupportedSignature("X25519 keys cannot sign"),
    }
}

fn build(view Template t, view List<u8> spki, view List<u8> issuerName, view List<u8> issuerKid, view crypto.PrivateKey signer) : Certificate ! X509Error {
    var serial = t.serial;
    if serial.len() == 0 {
        serial = match crypto.randomBytes(16) {
            Ok(b) => b,
            Err(e) => { return X509Error.Malformed("no random serial: {e}"); },
        };
        serial[0] = (serial[0] & 0x7f) | 0x40;
    }
    let nb = t.notBefore != 0 ? t.notBefore : now() - 3600;
    let na = t.notAfter != 0 ? t.notAfter : nb + 90 * 86400;
    var w = der.Writer.new();
    ref w.begin(der.SEQUENCE);
    ref w.begin(der.explicit(0));
    ref w.writeInt(2);
    ref w.end();
    ref w.writeUnsigned(serial);
    ref writeSigAlg(ref w, signer)?;
    ref w.writeElement(issuerName);
    ref w.begin(der.SEQUENCE);
    ref writeTime(ref w, nb);
    ref writeTime(ref w, na);
    ref w.end();
    ref w.writeElement(t.subject.raw);
    ref w.writeElement(spki);
    ref w.begin(der.explicit(3));
    ref w.begin(der.SEQUENCE);
    writeExtensions(ref w, t, keyId(spki), issuerKid, signer)?;
    ref w.end();
    ref w.end();
    ref w.end();
    let tbs = ref w.take();
    let sig = signWith(signer, tbs)?;
    var c = der.Writer.new();
    ref c.begin(der.SEQUENCE);
    ref c.writeElement(tbs);
    ref writeSigAlg(ref c, signer)?;
    ref c.writeBitString(sig);
    ref c.end();
    parse(ref c.take())
}

// extension writes one Extension around the encoded value.
fn extension(ref der.Writer w, str oid, bool critical, view List<u8> value) {
    ref w.begin(der.SEQUENCE);
    ref w.writeOid(oid);
    if critical { ref w.writeBool(true); }
    ref w.writeOctetString(value);
    ref w.end();
}

fn writeExtensions(ref der.Writer w, view Template t, view List<u8> kid, view List<u8> issuerKid, view crypto.PrivateKey signer) : void ! X509Error {
    // basicConstraints, critical
    var bc = der.Writer.new();
    ref bc.begin(der.SEQUENCE);
    if t.isCa {
        ref bc.writeBool(true);
        if t.pathLen >= 0 { ref bc.writeInt(t.pathLen); }
    }
    ref bc.end();
    extension(ref w, OID_BASIC_CONSTRAINTS, true, ref bc.take());
    // keyUsage, critical
    let ku = t.keyUsage >= 0 ? t.keyUsage : (t.isCa ? KU_KEY_CERT_SIGN | KU_CRL_SIGN | KU_DIGITAL_SIGNATURE : KU_DIGITAL_SIGNATURE);
    if ku > 0 {
        var kw = der.Writer.new();
        ref kw.writeRaw(der.BIT_STRING, namedBits(ku));
        extension(ref w, OID_KEY_USAGE, true, ref kw.take());
    }
    if t.extKeyUsage.len() > 0 {
        var ew = der.Writer.new();
        ref ew.begin(der.SEQUENCE);
        for oid in t.extKeyUsage { ref ew.writeOid(oid); }
        ref ew.end();
        extension(ref w, OID_EXT_KEY_USAGE, false, ref ew.take());
    }
    let san = sanValue(t)?;
    if san.len() > 0 { extension(ref w, OID_SAN, t.subject.attrs.len() == 0, san); }
    if t.permitted.len() > 0 || t.excluded.len() > 0 {
        var nw = der.Writer.new();
        ref nw.begin(der.SEQUENCE);
        if t.permitted.len() > 0 { writeSubtrees(ref nw, 0, t.permitted); }
        if t.excluded.len() > 0 { writeSubtrees(ref nw, 1, t.excluded); }
        ref nw.end();
        extension(ref w, OID_NAME_CONSTRAINTS, true, ref nw.take());
    }
    var sk = der.Writer.new();
    ref sk.writeOctetString(kid);
    extension(ref w, OID_SUBJECT_KEY_ID, false, ref sk.take());
    var ak = der.Writer.new();
    ref ak.begin(der.SEQUENCE);
    ref ak.writeRaw(der.implicit(0), issuerKid);
    ref ak.end();
    extension(ref w, OID_AUTHORITY_KEY_ID, false, ref ak.take());
}

// namedBits encodes KU_* bits as a DER named BIT STRING's contents: the
// unused-bit count, then the bytes without trailing zero bits.
fn namedBits(int bits) : List<u8> {
    var top = 0;
    for i in 0..16 {
        if (bits & (1 << i)) != 0 { top = i; }
    }
    let nbytes = top / 8 + 1;
    var out = List<u8>();
    ref out.push(u8.wrap(7 - top % 8));
    for b in 0..nbytes {
        var v = 0;
        for j in 0..8 {
            if (bits & (1 << (b * 8 + j))) != 0 { v = v | (0x80 >> j); }
        }
        ref out.push(u8.wrap(v));
    }
    out
}

// sanValue is the subjectAltName extension's value, or empty when the
// template has no alternative names.
fn sanValue(view Template t) : List<u8> ! X509Error {
    if t.dnsNames.len() + t.ipAddresses.len() + t.emails.len() + t.uris.len() == 0 { return List<u8>(); }
    var w = der.Writer.new();
    ref w.begin(der.SEQUENCE);
    for d in t.dnsNames { ref w.writeRaw(0x82, d.bytes()); }
    for a in t.ipAddresses {
        let ip = parseIp(a);
        if ip == null { return X509Error.Malformed("not an IP address: {a}"); }
        ref w.writeRaw(0x87, ip);
    }
    for e in t.emails { ref w.writeRaw(0x81, e.bytes()); }
    for u in t.uris { ref w.writeRaw(0x86, u.bytes()); }
    ref w.end();
    ref w.take()
}

fn writeSubtrees(ref der.Writer w, int n, view List<Subtree> trees) {
    ref w.begin(der.CONTEXT | der.CONSTRUCTED | n);
    for s in trees {
        ref w.begin(der.SEQUENCE);
        if s.ip.len() > 0 {
            var b = s.ip;
            ref b.append(s.mask);
            ref w.writeRaw(0x87, b);
        } else {
            ref w.writeRaw(0x82, s.dns.bytes());
        }
        ref w.end();
    }
    ref w.end();
}

// writeTime writes t as UTCTime for 1950 to 2049 and GeneralizedTime
// otherwise, as RFC 5280 requires.
fn writeTime(ref der.Writer w, int t) {
    let (y, mo, d, h, mi, s) = civil(t);
    let rest = "{pad2(mo)}{pad2(d)}{pad2(h)}{pad2(mi)}{pad2(s)}Z";
    if y >= 1950 && y < 2050 {
        ref w.writeRaw(der.UTC_TIME, "{pad2(y % 100)}{rest}".bytes());
    } else {
        ref w.writeRaw(der.GENERALIZED_TIME, "{y}{rest}".bytes());
    }
}

fn pad2(int v) : str { v < 10 ? "0{v}" : "{v}" }

// civil splits Unix seconds into year, month, day, hour, minute and
// second (UTC; Howard Hinnant's civil_from_days).
fn civil(int t) : (int, int, int, int, int, int) {
    var days = t / 86400;
    var secs = t % 86400;
    if secs < 0 {
        secs += 86400;
        days -= 1;
    }
    let z = days + 719468;
    let era = (z >= 0 ? z : z - 146096) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp < 10 ? mp + 3 : mp - 9;
    let y = yoe + era * 400 + (m <= 2 ? 1 : 0);
    (y, m, d, secs / 3600, (secs / 60) % 60, secs % 60)
}

// csr makes a PKCS#10 certification request (DER) for subject and the
// DNS names, signed by key, as ACME's finalize takes it (base64url).
fn csr(view Name subject, view List<str> dnsNames, view crypto.PrivateKey key) : List<u8> ! X509Error {
    var w = der.Writer.new();
    ref w.begin(der.SEQUENCE);
    ref w.writeInt(0);
    ref w.writeElement(subject.raw);
    ref w.writeElement(key.publicKey().encodeSpki());
    ref w.begin(der.CONTEXT | der.CONSTRUCTED | 0);
    if dnsNames.len() > 0 {
        ref w.begin(der.SEQUENCE);
        ref w.writeOid(OID_EXTENSION_REQUEST);
        ref w.begin(der.SET);
        ref w.begin(der.SEQUENCE);
        let san = sanValue(Template { subject: subject, dnsNames: dnsNames })?;
        extension(ref w, OID_SAN, false, san);
        ref w.end();
        ref w.end();
        ref w.end();
    }
    ref w.end();
    ref w.end();
    let info = ref w.take();
    let sig = signWith(key, info)?;
    var c = der.Writer.new();
    ref c.begin(der.SEQUENCE);
    ref c.writeElement(info);
    ref writeSigAlg(ref c, key)?;
    ref c.writeBitString(sig);
    ref c.end();
    ref c.take()
}

// CertificateRequest is a parsed PKCS#10 request whose signature has been
// checked.
struct CertificateRequest {
    Name subject;
    List<u8> spki;
    List<str> dnsNames;
}

// parseCsr reads a DER PKCS#10 request and checks its self-signature.
fn parseCsr(view List<u8> data) : CertificateRequest ! X509Error {
    let (req, info, alg, params, sig) = match csrRead(data) {
        Ok(v) => v,
        Err(e) => { return malformed("certificate request", e); },
    };
    let key = match crypto.PublicKey.parseSpki(req.spki) {
        Ok(k) => k,
        Err(e) => { return X509Error.Malformed("public key: {e}"); },
    };
    if !verifySignature(key, alg, params, info, sig, false)? { return X509Error.BadSignature(req.subject.str()); }
    req
}

fn csrRead(view List<u8> data) : (CertificateRequest, List<u8>, str, List<u8>, List<u8>) ! der.DerError {
    var top = der.Reader.new(data);
    var outer = ref top.readSequence()?;
    top.finish()?;
    let infoEl = ref outer.expect(der.SEQUENCE)?;
    let (alg, params) = ref readAlg(ref outer)?;
    let sig = ref outer.readBitString()?;
    outer.finish()?;
    var r = infoEl.reader();
    let v = ref r.readInt()?;
    if v != 0 { return der.DerError.Malformed(infoEl.offset, "request version {v}"); }
    let subject = ref readName(ref r)?;
    let spki = ref r.expect(der.SEQUENCE)?;
    var names = List<str>();
    var attrs = ref r.readExplicit(0)?;
    if attrs != null {
        while !attrs.isEmpty() {
            var a = ref attrs.readSequence()?;
            let oid = ref a.readOid()?;
            if oid != OID_EXTENSION_REQUEST { continue; }
            var vals = ref a.readSet()?;
            var exts = ref vals.readSequence()?;
            while !exts.isEmpty() {
                var e = ref exts.readSequence()?;
                let eoid = ref e.readOid()?;
                if e.peekTag() == der.BOOLEAN { let crit = ref e.readBool()?; }
                let value = ref e.readOctetString()?;
                if eoid == OID_SAN {
                    var tmp = Certificate {
                        raw: List<u8>(), tbs: List<u8>(), version: 3, serial: List<u8>(), sigAlg: "",
                        sigParams: List<u8>(), signature: List<u8>(), issuer: subject, subject: subject,
                        notBefore: 0, notAfter: 0, spki: List<u8>(), dnsNames: List<str>(),
                        ipAddresses: List<List<u8>>(), emails: List<str>(), uris: List<str>(),
                        hasBasicConstraints: false, isCa: false, pathLen: -1, keyUsage: -1,
                        extKeyUsage: List<str>(), hasExtKeyUsage: false, subjectKeyId: List<u8>(),
                        authorityKeyId: List<u8>(), hasNameConstraints: false, permitted: List<Subtree>(),
                        excluded: List<Subtree>(), unhandledCritical: List<str>(),
                    };
                    ref readExtension(ref tmp, eoid, false, value, e.offset())?;
                    names = tmp.dnsNames;
                }
            }
        }
    }
    r.finish()?;
    (CertificateRequest { subject: subject, spki: spki.raw(), dnsNames: names }, infoEl.raw(), alg, params, sig)
}
