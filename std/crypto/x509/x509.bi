// x509: X.509 certificates (RFC 5280): parsing, chain verification to
// trust anchors, host name and IP address checks (RFC 6125), building and
// signing certificates and certificate requests, and the operating
// system's trust store. Written in Bismuth on std.crypto and
// std.encoding.der, as webpki and rcgen are in Rust.
//
//   let chain = x509.parsePemAll(fs.readText("chain.pem")?)?;
//   let roots = x509.systemRoots()?;                       // or x509.Roots.fromPem(text)
//   let path = x509.verify(chain[0], chain, roots, { name: "example.com" })?;
//
//   var t = x509.Template { subject: x509.Name.cn("localhost"), dnsNames: ["localhost"] };
//   let cert = x509.selfSigned(t, key)?;                   // key: a crypto.PrivateKey
//
// Parsing keeps the encoding and decodes what verification needs: names,
// validity, the public key's SubjectPublicKeyInfo (decoded on demand, so
// loading a trust store of hundreds of RSA roots stays cheap) and the
// extensions below. An extension marked critical that is not understood
// fails verification, as RFC 5280 requires.

import std.crypto;
import std.encoding.der;
import std.encoding.pem;

// X509Error says why a certificate failed to parse or verify.
enum X509Error {
    Malformed(str why),              // not a DER certificate this module reads
    Expired(str subject),            // the current time is after notAfter
    NotYetValid(str subject),        // the current time is before notBefore
    UnknownIssuer(str subject),      // no path to a trust anchor
    BadSignature(str subject),       // a signature does not verify
    UnsupportedSignature(str alg),   // a signature algorithm or key this module does not check
    NotCa(str subject),              // an issuer that is not a CA (basicConstraints, keyUsage)
    PathTooLong(str subject),        // a pathLenConstraint or the depth limit exceeded
    NameMismatch(str name),          // the certificate is not for this name or address
    UsageMismatch(str subject),      // the extended key usage does not allow the purpose
    UnhandledCritical(str oid),      // a critical extension that is not understood
    NameConstraints(str why),        // a name outside an issuer's name constraints
    Io(str why),                     // a trust store that could not be read
}

impl X509Error {
    fn message(view self) : str {
        match self {
            Malformed(w) => "malformed certificate: {w}",
            Expired(s) => "certificate expired: {s}",
            NotYetValid(s) => "certificate not yet valid: {s}",
            UnknownIssuer(s) => "unknown issuer: no path from {s} to a trusted root",
            BadSignature(s) => "bad signature on {s}",
            UnsupportedSignature(a) => "unsupported signature algorithm {a}",
            NotCa(s) => "issuer is not a CA: {s}",
            PathTooLong(s) => "certificate path too long at {s}",
            NameMismatch(n) => "certificate is not valid for {n}",
            UsageMismatch(s) => "extended key usage of {s} does not allow this purpose",
            UnhandledCritical(o) => "unhandled critical extension {o}",
            NameConstraints(w) => "name constraints: {w}",
            Io(w) => "trust store: {w}",
        }
    }
}

fn malformed(str what, der.DerError e) : X509Error { X509Error.Malformed("{what}: {e.message()}") }

// Object identifiers this module knows.
const OID_CN = "2.5.4.3";
const OID_SAN = "2.5.29.17";
const OID_BASIC_CONSTRAINTS = "2.5.29.19";
const OID_KEY_USAGE = "2.5.29.15";
const OID_EXT_KEY_USAGE = "2.5.29.37";
const OID_NAME_CONSTRAINTS = "2.5.29.30";
const OID_SUBJECT_KEY_ID = "2.5.29.14";
const OID_AUTHORITY_KEY_ID = "2.5.29.35";
const OID_CERT_POLICIES = "2.5.29.32";
const OID_POLICY_MAPPINGS = "2.5.29.33";
const OID_POLICY_CONSTRAINTS = "2.5.29.36";
const OID_INHIBIT_ANY_POLICY = "2.5.29.54";
const OID_CRL_DP = "2.5.29.31";
const OID_AIA = "1.3.6.1.5.5.7.1.1";
const OID_SCT_LIST = "1.3.6.1.4.1.11129.2.4.2";

// Extended key usages.
const EKU_ANY = "2.5.29.37.0";
const EKU_SERVER_AUTH = "1.3.6.1.5.5.7.3.1";
const EKU_CLIENT_AUTH = "1.3.6.1.5.5.7.3.2";
const EKU_CODE_SIGNING = "1.3.6.1.5.5.7.3.3";
const EKU_EMAIL = "1.3.6.1.5.5.7.3.4";
const EKU_TIME_STAMPING = "1.3.6.1.5.5.7.3.8";
const EKU_OCSP_SIGNING = "1.3.6.1.5.5.7.3.9";

// Key usage bits, as Certificate.keyUsage holds them (bit n of the
// extension's BIT STRING is 1 << n).
const KU_DIGITAL_SIGNATURE = 1;
const KU_NON_REPUDIATION = 2;
const KU_KEY_ENCIPHERMENT = 4;
const KU_DATA_ENCIPHERMENT = 8;
const KU_KEY_AGREEMENT = 16;
const KU_KEY_CERT_SIGN = 32;
const KU_CRL_SIGN = 64;
const KU_ENCIPHER_ONLY = 128;
const KU_DECIPHER_ONLY = 256;

// Signature algorithms.
const OID_SHA1_RSA = "1.2.840.113549.1.1.5";
const OID_SHA256_RSA = "1.2.840.113549.1.1.11";
const OID_SHA384_RSA = "1.2.840.113549.1.1.12";
const OID_SHA512_RSA = "1.2.840.113549.1.1.13";
const OID_RSA_PSS = "1.2.840.113549.1.1.10";
const OID_ECDSA_SHA256 = "1.2.840.10045.4.3.2";
const OID_ECDSA_SHA384 = "1.2.840.10045.4.3.3";
const OID_ECDSA_SHA512 = "1.2.840.10045.4.3.4";
const OID_ED25519 = "1.3.101.112";
const OID_MGF1 = "1.2.840.113549.1.1.8";
const OID_SHA256 = "2.16.840.1.101.3.4.2.1";
const OID_SHA384 = "2.16.840.1.101.3.4.2.2";
const OID_SHA512 = "2.16.840.1.101.3.4.2.3";

// Attribute is one attribute of a distinguished name: its type's OID and
// its value as text.
struct Attribute {
    str oid;
    str value;
}

// Name is a distinguished name: its encoding (which issuer matching
// compares) and its attributes in order.
struct Name {
    List<u8> raw;
    List<Attribute> attrs;

    // cn is a name with just a common name, for building certificates.
    fn cn(str commonName) : Name { Name.of([Attribute { oid: OID_CN, value: commonName }]) }

    // of is a name with the given attributes, one per RDN, encoded as
    // UTF8String (PrintableString for country names, as RFC 5280 asks).
    fn of(List<Attribute> attrs) : Name {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        for a in attrs {
            ref w.begin(der.SET);
            ref w.begin(der.SEQUENCE);
            ref w.writeOid(a.oid);
            if a.oid == "2.5.4.6" { ref w.writePrintable(a.value); } else { ref w.writeUtf8(a.value); }
            ref w.end();
            ref w.end();
        }
        ref w.end();
        Name { raw: ref w.take(), attrs: attrs }
    }

    // get is the first value of the attribute with this OID.
    fn get(view self, str oid) : str? {
        for a in self.attrs {
            if a.oid == oid { return a.value; }
        }
        null
    }

    // commonName is the CN attribute, or "".
    fn commonName(view self) : str { self.get(OID_CN) ?? "" }

    // str is the name in RFC 4514's order and style, most significant
    // last: "CN=example.com, O=Example, C=US".
    fn str(view self) : str {
        var b = StrBuf.new();
        var i = self.attrs.len() - 1;
        while i >= 0 {
            let a = self.attrs[i];
            if b.len() > 0 { ref b.write(", "); }
            ref b.write("{attrName(a.oid)}={a.value}");
            i -= 1;
        }
        ref b.take()
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.str()); }
}

// attrName is the short name of a distinguished name attribute.
fn attrName(view str oid) : str {
    match oid {
        "2.5.4.3" => "CN",
        "2.5.4.6" => "C",
        "2.5.4.7" => "L",
        "2.5.4.8" => "ST",
        "2.5.4.10" => "O",
        "2.5.4.11" => "OU",
        "2.5.4.5" => "serialNumber",
        "2.5.4.9" => "street",
        "0.9.2342.19200300.100.1.25" => "DC",
        "0.9.2342.19200300.100.1.1" => "UID",
        "1.2.840.113549.1.9.1" => "emailAddress",
        _ => oid,
    }
}

// Subtree is one name constraint: a DNS name suffix ("example.com"
// covers itself and its subdomains, ".example.com" only subdomains), or
// an IP address range (address and mask, 4 or 16 bytes each).
struct Subtree {
    str dns = "";
    List<u8> ip = List<u8>();
    List<u8> mask = List<u8>();
    bool other = false;      // a name form this module does not check (email, URI, directory name)
}

// Certificate is a parsed X.509 certificate.
struct Certificate {
    List<u8> raw;                 // the whole DER encoding
    List<u8> tbs;                 // tbsCertificate, what the signature covers
    int version;                  // 1, 2 or 3
    List<u8> serial;              // big-endian, as encoded
    str sigAlg;                   // the signature algorithm's OID
    List<u8> sigParams;           // its parameters' encoding (RSASSA-PSS), else empty
    List<u8> signature;
    Name issuer;
    Name subject;
    int notBefore;                // Unix seconds
    int notAfter;
    List<u8> spki;                // SubjectPublicKeyInfo, DER
    List<str> dnsNames;           // subjectAltName dNSName entries
    List<List<u8>> ipAddresses;   // subjectAltName iPAddress entries (4 or 16 bytes)
    List<str> emails;             // rfc822Name entries
    List<str> uris;               // uniformResourceIdentifier entries (SPIFFE IDs)
    bool hasBasicConstraints;
    bool isCa;
    int pathLen;                  // pathLenConstraint, -1 when absent
    int keyUsage;                 // KU_* bits, -1 when the extension is absent
    List<str> extKeyUsage;        // EKU OIDs; empty when absent
    bool hasExtKeyUsage;
    List<u8> subjectKeyId;
    List<u8> authorityKeyId;
    bool hasNameConstraints;
    List<Subtree> permitted;
    List<Subtree> excluded;
    List<str> unhandledCritical;  // critical extensions not understood

    // publicKey decodes the subject's public key: Ed25519, X25519, P-256,
    // P-384 or RSA.
    fn publicKey(view self) : crypto.PublicKey ! X509Error {
        match crypto.PublicKey.parseSpki(self.spki) {
            Ok(k) => k,
            Err(e) => X509Error.Malformed("public key: {e}"),
        }
    }

    // spkiSha256 is the SHA-256 digest of the SubjectPublicKeyInfo, the
    // usual key pin (HPKP, `openssl ... | sha256`).
    fn spkiSha256(view self) : List<u8> { crypto.sha256(self.spki) }

    // fingerprint is the SHA-256 digest of the whole certificate.
    fn fingerprint(view self) : List<u8> { crypto.sha256(self.raw) }

    // isSelfIssued: the subject and issuer names are the same.
    fn isSelfIssued(view self) : bool { bytesEqual(self.subject.raw, self.issuer.raw) }

    // validAt reports whether the Unix time t is within notBefore and
    // notAfter (inclusive).
    fn validAt(view self, int t) : bool { t >= self.notBefore && t <= self.notAfter }

    // encodePem is the certificate as a "CERTIFICATE" PEM block.
    fn encodePem(view self) : str { pem.encode("CERTIFICATE", self.raw) }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Certificate({self.subject.str()})"); }
}

// parse reads a DER certificate.
fn parse(view List<u8> data) : Certificate ! X509Error {
    match certRead(data) {
        Ok(c) => c,
        Err(e) => malformed("certificate", e),
    }
}

// parsePem reads the first "CERTIFICATE" PEM block in text.
fn parsePem(view str text) : Certificate ! X509Error {
    let all = parsePemAll(text)?;
    if all.len() == 0 { return X509Error.Malformed("no CERTIFICATE PEM block"); }
    all[0]
}

// parsePemAll reads every "CERTIFICATE" block in text, in order (a chain
// file, leaf first); other blocks are skipped.
fn parsePemAll(view str text) : List<Certificate> ! X509Error {
    let blocks = match pem.decodeAll(text) {
        Ok(b) => b,
        Err(e) => { return X509Error.Malformed("pem: {e}"); },
    };
    var out = List<Certificate>();
    for b in blocks {
        if b.label == "CERTIFICATE" || b.label == "TRUSTED CERTIFICATE" || b.label == "X509 CERTIFICATE" {
            ref out.push(parse(b.bytes)?);
        }
    }
    out
}

fn bytesEqual(view List<u8> a, view List<u8> b) : bool unsafe {
    if a.len() != b.len() { return false; }
    if a.len() == 0 { return true; }
    core.memcmp(a.asSlice().data(), b.asSlice().data(), a.len()) == 0
}

fn certRead(view List<u8> data) : Certificate ! der.DerError {
    var top = der.Reader.new(data);
    let whole = ref top.expect(der.SEQUENCE)?;
    top.finish()?;
    var c = whole.reader();
    let tbsEl = ref c.expect(der.SEQUENCE)?;
    var (sigAlg, sigParams) = ref readAlg(ref c)?;
    let sigAt = c.offset();
    let (sigBits, unused) = ref c.readBits()?;
    if unused != 0 { return der.DerError.Malformed(sigAt, "signature with unused bits"); }
    c.finish()?;

    var t = tbsEl.reader();
    var version = 1;
    var vr = ref t.readExplicit(0)?;
    if vr != null {
        let at = vr.offset();
        let v = ref vr.readInt()?;
        vr.finish()?;
        if v < 0 || v > 2 { return der.DerError.Malformed(at, "version {v + 1}"); }
        if v == 0 { return der.DerError.Malformed(at, "explicit default version"); }
        version = int(v) + 1;
    }
    let serialEl = ref t.expect(der.INTEGER)?;
    let serial = serialEl.bytes();
    if serial.len() == 0 || serial.len() > 21 { return der.DerError.Malformed(serialEl.offset, "serial number of {serial.len()} bytes"); }
    let (innerAlg, innerParams) = ref readAlg(ref t)?;
    if innerAlg != sigAlg || !bytesEqual(innerParams, sigParams) {
        return der.DerError.Malformed(tbsEl.offset, "signature algorithms differ inside and outside tbsCertificate");
    }
    let issuer = ref readName(ref t)?;
    var validity = ref t.readSequence()?;
    let notBefore = ref readTime(ref validity)?;
    let notAfter = ref readTime(ref validity)?;
    validity.finish()?;
    let subject = ref readName(ref t)?;
    let spkiEl = ref t.expect(der.SEQUENCE)?;
    var cert = Certificate {
        raw: data, tbs: tbsEl.raw(), version: version, serial: serial, sigAlg: sigAlg,
        sigParams: sigParams, signature: sigBits, issuer: issuer, subject: subject,
        notBefore: notBefore, notAfter: notAfter, spki: spkiEl.raw(),
        dnsNames: List<str>(), ipAddresses: List<List<u8>>(), emails: List<str>(), uris: List<str>(),
        hasBasicConstraints: false, isCa: false, pathLen: -1, keyUsage: -1,
        extKeyUsage: List<str>(), hasExtKeyUsage: false, subjectKeyId: List<u8>(),
        authorityKeyId: List<u8>(), hasNameConstraints: false, permitted: List<Subtree>(),
        excluded: List<Subtree>(), unhandledCritical: List<str>(),
    };
    // issuerUniqueID [1] and subjectUniqueID [2] (v2 and v3) are skipped
    let iu = ref t.readOptional(der.implicit(1))?;
    let su = ref t.readOptional(der.implicit(2))?;
    var exts = ref t.readExplicit(3)?;
    t.finish()?;
    if exts != null {
        if version != 3 { return der.DerError.Malformed(tbsEl.offset, "extensions in a version {version} certificate"); }
        var list = ref exts.readSequence()?;
        exts.finish()?;
        if list.isEmpty() { return der.DerError.Malformed(tbsEl.offset, "empty extensions"); }
        var seen = List<str>();
        while !list.isEmpty() {
            var ext = ref list.readSequence()?;
            let at = ext.offset();
            let oid = ref ext.readOid()?;
            var critical = false;
            if ext.peekTag() == der.BOOLEAN {
                critical = ref ext.readBool()?;
                if !critical { return der.DerError.Malformed(at, "explicit default critical"); }
            }
            let value = ref ext.readOctetString()?;
            ext.finish()?;
            if seen.contains(oid) { return der.DerError.Malformed(at, "duplicate extension {oid}"); }
            ref seen.push(oid);
            ref readExtension(ref cert, oid, critical, value, at)?;
        }
    }
    cert
}

// readAlg reads an AlgorithmIdentifier: its OID and the encoding of its
// parameters (empty when absent).
fn readAlg(ref der.Reader r) : (str, List<u8>) ! der.DerError {
    var alg = ref r.readSequence()?;
    let oid = ref alg.readOid()?;
    var params = List<u8>();
    while !alg.isEmpty() {
        let e = ref alg.read()?;
        ref params.append(e.raw());
    }
    (oid, params)
}

fn readName(ref der.Reader r) : Name ! der.DerError {
    let el = ref r.expect(der.SEQUENCE)?;
    var rdns = el.reader();
    var attrs = List<Attribute>();
    while !rdns.isEmpty() {
        var set = ref rdns.readSet()?;
        while !set.isEmpty() {
            var atv = ref set.readSequence()?;
            let oid = ref atv.readOid()?;
            let at = atv.offset();
            let tag = atv.peekTag();
            var value = "";
            if tag == der.UTF8_STRING || tag == der.PRINTABLE_STRING || tag == der.IA5_STRING || tag == der.T61_STRING || tag == der.BMP_STRING {
                value = ref atv.readString()?;
            } else {
                // UniversalString and other forms are kept as hex
                let e = ref atv.read()?;
                value = "#{e.raw():hex}";
            }
            atv.finish()?;
            ref attrs.push(Attribute { oid: oid, value: value });
        }
    }
    Name { raw: el.raw(), attrs: attrs }
}

// readTime reads a UTCTime or GeneralizedTime as Unix seconds. Both
// must be in UTC ("Z") with seconds, as RFC 5280 requires.
fn readTime(ref der.Reader r) : int ! der.DerError unsafe {
    let at = r.offset();
    let e = ref r.read()?;
    let b = e.bytes();
    var year = 0;
    var i = 0;
    if e.tag == der.UTC_TIME {
        if b.len() != 13 { return der.DerError.Malformed(at, "UTCTime of {b.len()} bytes"); }
        let yy = digits(b, 0, 2);
        if yy < 0 { return der.DerError.Malformed(at, "bad UTCTime"); }
        year = yy < 50 ? 2000 + yy : 1900 + yy;
        i = 2;
    } else if e.tag == der.GENERALIZED_TIME {
        if b.len() != 15 { return der.DerError.Malformed(at, "GeneralizedTime of {b.len()} bytes"); }
        year = digits(b, 0, 4);
        if year < 0 { return der.DerError.Malformed(at, "bad GeneralizedTime"); }
        i = 4;
    } else {
        return der.DerError.Malformed(at, "expected a time, found {der.tagName(e.tag)}");
    }
    let month = digits(b, i, 2);
    let day = digits(b, i + 2, 2);
    let hour = digits(b, i + 4, 2);
    let minute = digits(b, i + 6, 2);
    let second = digits(b, i + 8, 2);
    if b[b.len() - 1] != 90 || month < 1 || month > 12 || day < 1 || day > daysIn(year, month) || hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 {
        return der.DerError.Malformed(at, "bad time");
    }
    unixTime(year, month, day, hour, minute, second)
}

fn digits(view List<u8> b, int at, int n) : int {
    var v = 0;
    for i in at..at + n {
        let c = b[i];
        if c < 48 || c > 57 { return -1; }
        v = v * 10 + int(c - 48);
    }
    v
}

fn daysIn(int year, int month) : int {
    if month == 2 { return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28; }
    if month == 4 || month == 6 || month == 9 || month == 11 { return 30; }
    31
}

// unixTime is the Unix time of a UTC date and time (days from civil,
// Howard Hinnant's algorithm).
fn unixTime(int year, int month, int day, int hour, int minute, int second) : int {
    let y = month <= 2 ? year - 1 : year;
    let era = (y >= 0 ? y : y - 399) / 400;
    let yoe = y - era * 400;
    let mp = month > 2 ? month - 3 : month + 9;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    days * 86400 + hour * 3600 + minute * 60 + second
}

fn readExtension(ref Certificate c, view str oid, bool critical, view List<u8> value, int at) : void ! der.DerError {
    var top = der.Reader.new(value);
    if oid == OID_SAN {
        var names = ref top.readSequence()?;
        top.finish()?;
        if names.isEmpty() { return der.DerError.Malformed(at, "empty subjectAltName"); }
        while !names.isEmpty() {
            let e = ref names.read()?;
            if e.tag == 0x82 {
                ref c.dnsNames.push(asciiOf(e.bytes()));
            } else if e.tag == 0x87 {
                let ip = e.bytes();
                if ip.len() != 4 && ip.len() != 16 { return der.DerError.Malformed(e.offset, "an IP address of {ip.len()} bytes"); }
                ref c.ipAddresses.push(ip);
            } else if e.tag == 0x81 {
                ref c.emails.push(asciiOf(e.bytes()));
            } else if e.tag == 0x86 {
                ref c.uris.push(asciiOf(e.bytes()));
            }
        }
        return;
    }
    if oid == OID_BASIC_CONSTRAINTS {
        var bc = ref top.readSequence()?;
        top.finish()?;
        c.hasBasicConstraints = true;
        if bc.peekTag() == der.BOOLEAN {
            c.isCa = ref bc.readBool()?;
            if !c.isCa { return der.DerError.Malformed(at, "explicit default cA"); }
        }
        if bc.peekTag() == der.INTEGER {
            let n = ref bc.readInt()?;
            if n < 0 || n > 255 { return der.DerError.Malformed(at, "pathLenConstraint {n}"); }
            c.pathLen = int(n);
        }
        bc.finish()?;
        return;
    }
    if oid == OID_KEY_USAGE {
        let (bits, unused) = ref top.readBits()?;
        top.finish()?;
        if unused > 7 || (bits.len() == 0 && unused > 0) { return der.DerError.Malformed(at, "bad keyUsage"); }
        if bits.len() > 0 && unused > 0 {
            let last = bits[bits.len() - 1];
            if (last & u8.wrap((1 << unused) - 1)) != 0 { return der.DerError.Malformed(at, "non-zero unused keyUsage bits"); }
        }
        let total = bits.len() * 8 - unused;
        let limit = min(total, 16);
        var ku = 0;
        var bit = 0;
        while bit < limit {
            if (bits[bit / 8] & u8.wrap(0x80 >> (bit % 8))) != 0 { ku = ku | (1 << bit); }
            bit += 1;
        }
        c.keyUsage = ku;
        return;
    }
    if oid == OID_EXT_KEY_USAGE {
        var seq = ref top.readSequence()?;
        top.finish()?;
        c.hasExtKeyUsage = true;
        while !seq.isEmpty() { ref c.extKeyUsage.push(ref seq.readOid()?); }
        if c.extKeyUsage.len() == 0 { return der.DerError.Malformed(at, "empty extKeyUsage"); }
        return;
    }
    if oid == OID_SUBJECT_KEY_ID {
        c.subjectKeyId = ref top.readOctetString()?;
        top.finish()?;
        return;
    }
    if oid == OID_AUTHORITY_KEY_ID {
        var seq = ref top.readSequence()?;
        top.finish()?;
        let kid = ref seq.readOptional(der.implicit(0))?;
        if kid != null { c.authorityKeyId = kid.bytes(); }
        return;
    }
    if oid == OID_NAME_CONSTRAINTS {
        var seq = ref top.readSequence()?;
        top.finish()?;
        c.hasNameConstraints = true;
        let p = ref seq.readOptional(der.CONTEXT | der.CONSTRUCTED | 0)?;
        if p != null { c.permitted = ref readSubtrees(p.reader())?; }
        let x = ref seq.readOptional(der.CONTEXT | der.CONSTRUCTED | 1)?;
        if x != null { c.excluded = ref readSubtrees(x.reader())?; }
        seq.finish()?;
        return;
    }
    // understood well enough to ignore: policies, CRL and OCSP locations,
    // certificate transparency
    if oid == OID_CERT_POLICIES || oid == OID_CRL_DP || oid == OID_AIA || oid == OID_SCT_LIST {
        return;
    }
    if critical { ref c.unhandledCritical.push(oid); }
}

fn readSubtrees(der.Reader r) : List<Subtree> ! der.DerError {
    var rd = r;
    var out = List<Subtree>();
    while !rd.isEmpty() {
        var st = ref rd.readSequence()?;
        let e = ref st.read()?;
        // minimum and maximum (always 0 and absent in practice) are skipped
        if e.tag == 0x82 {
            ref out.push(Subtree { dns: asciiOf(e.bytes()).toLower() });
        } else if e.tag == 0x87 {
            let b = e.bytes();
            if b.len() != 8 && b.len() != 32 { return der.DerError.Malformed(e.offset, "an IP constraint of {b.len()} bytes"); }
            let half = b.len() / 2;
            ref out.push(Subtree { ip: b.asSlice().sub(0, half).toList(), mask: b.asSlice().sub(half, b.len()).toList() });
        } else {
            ref out.push(Subtree { other: true });
        }
    }
    out
}

fn asciiOf(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len()) }
