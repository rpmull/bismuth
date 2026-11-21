// Key encodings: PKCS#8 private keys (RFC 5208, RFC 8410 for Ed25519 and
// X25519), SEC1 EC private keys (RFC 5915), SubjectPublicKeyInfo (RFC
// 5280, RFC 8410), PKCS#1 RSA public and private keys (RFC 8017), their
// PEM forms, and ECDSA signatures as DER.
//
//   let key = crypto.PrivateKey.parsePem(fs.readText("key.pem")?)?;     // PRIVATE KEY, EC or RSA PRIVATE KEY
//   match key { Ed25519(k) => ..., X25519(k) => ..., P256(k) => ..., Rsa(k) => ... }
//   let pub = crypto.PublicKey.parsePem(text)?;                          // PUBLIC KEY or RSA PUBLIC KEY
//   let spki = pub.encodeSpki();

import std.encoding.der;
import std.encoding.pem;

const OID_ED25519 = "1.3.101.112";
const OID_X25519 = "1.3.101.110";
const OID_EC_PUBLIC_KEY = "1.2.840.10045.2.1";
const OID_P256 = "1.2.840.10045.3.1.7";
const OID_P384 = "1.3.132.0.34";
const OID_RSA = "1.2.840.113549.1.1.1";
const OID_RSA_PSS = "1.2.840.113549.1.1.10";

// derFail turns a DER error into CryptoError.Encoding, naming what was
// being read.
fn derFail(str what, der.DerError e) : CryptoError { CryptoError.Encoding("{what}: {e.message()}") }

// PrivateKey is a private key of any kind std.crypto can parse.
enum PrivateKey {
    Ed25519(Ed25519Key key),
    X25519(X25519Key key),
    P256(P256Key key),
    Rsa(RsaPrivateKey key),
}

impl PrivateKey {
    // parsePkcs8 reads a PKCS#8 PrivateKeyInfo (or RFC 5958's
    // OneAsymmetricKey) holding an Ed25519, X25519, P-256 or RSA key.
    fn parsePkcs8(view List<u8> data) : PrivateKey ! CryptoError {
        match pkcs8Read(data) {
            Ok(k) => k,
            Err(e) => derFail("pkcs8", e),
        }
    }

    // parsePem reads a "PRIVATE KEY" (PKCS#8), "EC PRIVATE KEY" (SEC1) or
    // "RSA PRIVATE KEY" (PKCS#1) PEM block.
    fn parsePem(view str text) : PrivateKey ! CryptoError {
        let block = pemBlock(text)?;
        if block.label == "PRIVATE KEY" { return PrivateKey.parsePkcs8(block.bytes); }
        if block.label == "EC PRIVATE KEY" { return PrivateKey.P256(P256Key.parseSec1(block.bytes)?); }
        if block.label == "RSA PRIVATE KEY" { return PrivateKey.Rsa(RsaPrivateKey.parsePkcs1(block.bytes)?); }
        CryptoError.Encoding("pem: a {block.label} block is not a private key std.crypto reads")
    }

    fn publicKey(view self) : PublicKey {
        match self {
            Ed25519(k) => PublicKey.Ed25519(k.publicKey()),
            X25519(k) => PublicKey.X25519(k.publicKey()),
            P256(k) => PublicKey.P256(k.publicKey()),
            Rsa(k) => PublicKey.Rsa(k.publicKey()),
        }
    }

    // encodePkcs8 is the key as PKCS#8 DER, as OpenSSL writes it.
    fn encodePkcs8(view self) : List<u8> {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.writeInt(0);
        ref w.begin(der.SEQUENCE);
        match self {
            Ed25519(k) => {
                ref w.writeOid(OID_ED25519);
                ref w.end();
                ref w.writeOctetString(octetString(k.seed()));
            },
            X25519(k) => {
                ref w.writeOid(OID_X25519);
                ref w.end();
                ref w.writeOctetString(octetString(k.bytes()));
            },
            P256(k) => {
                ref w.writeOid(OID_EC_PUBLIC_KEY);
                ref w.writeOid(OID_P256);
                ref w.end();
                ref w.writeOctetString(k.sec1(false));
            },
            Rsa(k) => {
                ref w.writeOid(OID_RSA);
                ref w.writeNull();
                ref w.end();
                ref w.writeOctetString(k.encodePkcs1());
            },
        }
        ref w.end();
        ref w.take()
    }

    fn encodePem(view self) : str { pem.encode("PRIVATE KEY", self.encodePkcs8()) }
}

// octetString is b wrapped as a DER OCTET STRING.
fn octetString(view List<u8> b) : List<u8> {
    var w = der.Writer.new();
    ref w.writeOctetString(b);
    ref w.take()
}

fn pemBlock(view str text) : pem.Block ! CryptoError {
    match pem.decode(text) {
        Ok(b) => b,
        Err(e) => CryptoError.Encoding("pem: no valid PEM block"),
    }
}

// algorithm reads an AlgorithmIdentifier: the OID and the parameters'
// reader (empty when absent).
fn readAlgorithm(ref der.Reader r) : (str, der.Reader) ! der.DerError {
    var alg = ref r.readSequence()?;
    let oid = ref alg.readOid()?;
    (oid, alg)
}

fn pkcs8Read(view List<u8> data) : PrivateKey ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let at = r.offset();
    let version = ref r.readInt()?;
    if version != 0 && version != 1 { return der.DerError.Malformed(at, "PKCS#8 version {version}"); }
    var (oid, params) = ref readAlgorithm(ref r)?;
    let keyAt = r.offset();
    let body = ref r.readOctetString()?;
    // attributes [0] and (version 1) the public key [1] may follow; they
    // are not used
    let attrs = ref r.readOptional(der.CONTEXT | der.CONSTRUCTED)?;
    if version == 1 { let pub = ref r.readOptional(der.implicit(1))?; }
    r.finish()?;
    if oid == OID_ED25519 || oid == OID_X25519 {
        if !params.isEmpty() { return der.DerError.Malformed(keyAt, "parameters on {oid}"); }
        var inner = der.Reader.new(body);
        let k = ref inner.readOctetString()?;
        inner.finish()?;
        if k.len() != 32 { return der.DerError.Malformed(keyAt, "a {k.len()}-byte key"); }
        if oid == OID_ED25519 {
            let key = Ed25519Key.fromSeed(k);
            if key.isErr() { return der.DerError.Malformed(keyAt, "bad Ed25519 key"); }
            return PrivateKey.Ed25519(key.unwrap());
        }
        let key = X25519Key.fromBytes(k);
        if key.isErr() { return der.DerError.Malformed(keyAt, "bad X25519 key"); }
        return PrivateKey.X25519(key.unwrap());
    }
    if oid == OID_EC_PUBLIC_KEY {
        let curve = ref params.readOid()?;
        if curve != OID_P256 { return der.DerError.Malformed(keyAt, "EC curve {curve} (only P-256 is supported)"); }
        let key = sec1Read(body, true)?;
        return PrivateKey.P256(key);
    }
    if oid == OID_RSA {
        let key = rsaPrivateRead(body, keyAt)?;
        return PrivateKey.Rsa(key);
    }
    der.DerError.Malformed(keyAt, "unsupported key algorithm {oid}")
}

// sec1Read reads an ECPrivateKey (RFC 5915). In PKCS#8 the curve comes
// from the algorithm and the [0] parameters may be left out.
fn sec1Read(view List<u8> data, bool inPkcs8) : P256Key ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let at = r.offset();
    let version = ref r.readInt()?;
    if version != 1 { return der.DerError.Malformed(at, "ECPrivateKey version {version}"); }
    let dAt = r.offset();
    let d = ref r.readOctetString()?;
    var params = ref r.readExplicit(0)?;
    if params != null {
        let curve = ref params.readOid()?;
        if curve != OID_P256 { return der.DerError.Malformed(dAt, "EC curve {curve} (only P-256 is supported)"); }
    } else if !inPkcs8 {
        return der.DerError.Malformed(dAt, "ECPrivateKey without its curve");
    }
    var pubPart = ref r.readExplicit(1)?;
    r.finish()?;
    // a scalar shorter than 32 bytes is left-padded (some encoders drop
    // leading zeros)
    if d.len() > 32 || d.len() == 0 { return der.DerError.Malformed(dAt, "a {d.len()}-byte P-256 key"); }
    var padded = List<u8>();
    for i in 0..32 - d.len() { ref padded.push(0); }
    ref padded.append(d);
    let key = P256Key.fromBytes(padded);
    if key.isErr() { return der.DerError.Malformed(dAt, "P-256 key out of range"); }
    let k = key.unwrap();
    if pubPart != null {
        let pubAt = pubPart.offset();
        let point = ref pubPart.readBitString()?;
        if !constantTimeEqual(point, k.publicKey().encode()) && !constantTimeEqual(point, k.publicKey().encodeCompressed()) {
            return der.DerError.Malformed(pubAt, "the public key does not match the private key");
        }
    }
    k
}

impl P256Key {
    // parseSec1 reads an RFC 5915 ECPrivateKey ("EC PRIVATE KEY") for
    // P-256.
    fn parseSec1(view List<u8> data) : P256Key ! CryptoError {
        match sec1Read(data, false) {
            Ok(k) => k,
            Err(e) => derFail("sec1", e),
        }
    }

    // encodeSec1 is the key as an RFC 5915 ECPrivateKey, with its curve
    // and public key.
    fn encodeSec1(view self) : List<u8> { self.sec1(true) }

    priv fn sec1(view self, bool withCurve) : List<u8> {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.writeInt(1);
        ref w.writeOctetString(self.bytes());
        if withCurve {
            ref w.begin(der.explicit(0));
            ref w.writeOid(OID_P256);
            ref w.end();
        }
        ref w.begin(der.explicit(1));
        ref w.writeBitString(self.publicKey().encode());
        ref w.end();
        ref w.end();
        ref w.take()
    }

    // signDer is sign with the signature as a DER ECDSA-Sig-Value, as TLS
    // and X.509 carry it.
    fn signDer(view self, view List<u8> message) : List<u8> { ecdsaSignatureToDer(self.sign(message)) }
}

impl P256PublicKey {
    // verifyDer is verify for a DER ECDSA-Sig-Value signature.
    fn verifyDer(view self, view List<u8> message, view List<u8> sig) : bool {
        match ecdsaSignatureFromDer(sig) {
            Ok(raw) => self.verify(message, raw),
            Err(e) => false,
        }
    }
}

// ecdsaSignatureToDer converts a P-256 signature from r || s (64 bytes,
// JWS and raw form) to a DER SEQUENCE of two INTEGERs.
fn ecdsaSignatureToDer(view List<u8> raw) : List<u8> {
    let half = raw.len() / 2;
    var w = der.Writer.new();
    ref w.begin(der.SEQUENCE);
    ref w.writeUnsigned(raw.asSlice().sub(0, half).toList());
    ref w.writeUnsigned(raw.asSlice().sub(half, raw.len()).toList());
    ref w.end();
    ref w.take()
}

// ecdsaSignatureFromDer converts a DER P-256 signature to r || s.
fn ecdsaSignatureFromDer(view List<u8> data) : List<u8> ! CryptoError {
    match ecdsaDerRead(data) {
        Ok(raw) => raw,
        Err(e) => derFail("ecdsa signature", e),
    }
}

fn ecdsaDerRead(view List<u8> data) : List<u8> ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let at = r.offset();
    let a = ref r.readUnsigned()?;
    let b = ref r.readUnsigned()?;
    r.finish()?;
    if a.len() > 32 || b.len() > 32 { return der.DerError.Malformed(at, "a P-256 signature integer over 32 bytes"); }
    var out = List<u8>();
    for i in 0..32 - a.len() { ref out.push(0); }
    ref out.append(a);
    for i in 0..32 - b.len() { ref out.push(0); }
    ref out.append(b);
    out
}

// PublicKey is a public key of any kind std.crypto can parse.
enum PublicKey {
    Ed25519(List<u8> key),     // 32 bytes
    X25519(List<u8> key),      // 32 bytes
    P256(P256PublicKey key),
    P384(P384PublicKey key),   // verification only
    Rsa(RsaPublicKey key),
}

impl PublicKey {
    // parseSpki reads a SubjectPublicKeyInfo: Ed25519, X25519, P-256,
    // P-384 or RSA (rsaEncryption, or RSASSA-PSS with any parameters).
    fn parseSpki(view List<u8> data) : PublicKey ! CryptoError {
        match spkiRead(data) {
            Ok(k) => k,
            Err(e) => derFail("spki", e),
        }
    }

    // parsePem reads a "PUBLIC KEY" (SubjectPublicKeyInfo) or "RSA PUBLIC
    // KEY" (PKCS#1) PEM block.
    fn parsePem(view str text) : PublicKey ! CryptoError {
        let block = pemBlock(text)?;
        if block.label == "PUBLIC KEY" { return PublicKey.parseSpki(block.bytes); }
        if block.label == "RSA PUBLIC KEY" { return PublicKey.Rsa(RsaPublicKey.parsePkcs1(block.bytes)?); }
        CryptoError.Encoding("pem: a {block.label} block is not a public key std.crypto reads")
    }

    // encodeSpki is the key as SubjectPublicKeyInfo DER.
    fn encodeSpki(view self) : List<u8> {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.begin(der.SEQUENCE);
        match self {
            Ed25519(k) => {
                ref w.writeOid(OID_ED25519);
                ref w.end();
                ref w.writeBitString(k);
            },
            X25519(k) => {
                ref w.writeOid(OID_X25519);
                ref w.end();
                ref w.writeBitString(k);
            },
            P256(k) => {
                ref w.writeOid(OID_EC_PUBLIC_KEY);
                ref w.writeOid(OID_P256);
                ref w.end();
                ref w.writeBitString(k.encode());
            },
            P384(k) => {
                ref w.writeOid(OID_EC_PUBLIC_KEY);
                ref w.writeOid(OID_P384);
                ref w.end();
                ref w.writeBitString(k.encode());
            },
            Rsa(k) => {
                ref w.writeOid(OID_RSA);
                ref w.writeNull();
                ref w.end();
                ref w.writeBitString(k.encodePkcs1());
            },
        }
        ref w.end();
        ref w.take()
    }

    fn encodePem(view self) : str { pem.encode("PUBLIC KEY", self.encodeSpki()) }
}

fn spkiRead(view List<u8> data) : PublicKey ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    var (oid, params) = ref readAlgorithm(ref r)?;
    let keyAt = r.offset();
    let bits = ref r.readBitString()?;
    r.finish()?;
    if oid == OID_ED25519 || oid == OID_X25519 {
        if !params.isEmpty() { return der.DerError.Malformed(keyAt, "parameters on {oid}"); }
        if bits.len() != 32 { return der.DerError.Malformed(keyAt, "a {bits.len()}-byte key"); }
        return oid == OID_ED25519 ? PublicKey.Ed25519(bits) : PublicKey.X25519(bits);
    }
    if oid == OID_EC_PUBLIC_KEY {
        let curve = ref params.readOid()?;
        if curve == OID_P384 {
            let k = P384PublicKey.decode(bits);
            if k.isErr() { return der.DerError.Malformed(keyAt, "not a P-384 point"); }
            return PublicKey.P384(k.unwrap());
        }
        if curve != OID_P256 { return der.DerError.Malformed(keyAt, "EC curve {curve} (only P-256 and P-384 are supported)"); }
        let k = P256PublicKey.decode(bits);
        if k.isErr() { return der.DerError.Malformed(keyAt, "not a P-256 point"); }
        return PublicKey.P256(k.unwrap());
    }
    if oid == OID_RSA || oid == OID_RSA_PSS {
        let k = rsaPkcs1Read(bits, keyAt)?;
        return PublicKey.Rsa(k);
    }
    der.DerError.Malformed(keyAt, "unsupported key algorithm {oid}")
}

impl RsaPublicKey {
    // parsePkcs1 reads a PKCS#1 RSAPublicKey: SEQUENCE { n, e }.
    fn parsePkcs1(view List<u8> data) : RsaPublicKey ! CryptoError {
        match rsaPkcs1Read(data, 0) {
            Ok(k) => k,
            Err(e) => derFail("pkcs1", e),
        }
    }

    // encodePkcs1 is the key as a PKCS#1 RSAPublicKey.
    fn encodePkcs1(view self) : List<u8> {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.writeUnsigned(self.modulus());
        ref w.writeUnsigned(self.exponentBytes());
        ref w.end();
        ref w.take()
    }

    fn encodePem(view self) : str { pem.encode("RSA PUBLIC KEY", self.encodePkcs1()) }
}

fn rsaPkcs1Read(view List<u8> data, int base) : RsaPublicKey ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let n = ref r.readUnsigned()?;
    let e = ref r.readUnsigned()?;
    r.finish()?;
    match RsaPublicKey.new(n, e) {
        Ok(k) => k,
        Err(err) => der.DerError.Malformed(base, "{err}"),
    }
}

impl RsaPrivateKey {
    // parsePkcs1 reads a PKCS#1 RSAPrivateKey ("RSA PRIVATE KEY"), two
    // primes only.
    fn parsePkcs1(view List<u8> data) : RsaPrivateKey ! CryptoError {
        match rsaPrivateRead(data, 0) {
            Ok(k) => k,
            Err(e) => derFail("pkcs1", e),
        }
    }

    // encodePkcs1 is the key as a PKCS#1 RSAPrivateKey.
    fn encodePkcs1(view self) : List<u8> {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.writeInt(0);
        for part in self.parts { ref w.writeUnsigned(part); }
        ref w.end();
        ref w.take()
    }

    fn encodePem(view self) : str { pem.encode("RSA PRIVATE KEY", self.encodePkcs1()) }
}

fn rsaPrivateRead(view List<u8> data, int base) : RsaPrivateKey ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let at = r.offset();
    let version = ref r.readInt()?;
    if version != 0 { return der.DerError.Malformed(base + at, "RSAPrivateKey version {version} (multi-prime keys are not supported)"); }
    var parts = List<List<u8>>();
    for i in 0..8 { ref parts.push(ref r.readUnsigned()?); }
    r.finish()?;
    match RsaPrivateKey.fromParts(parts) {
        Ok(k) => k,
        Err(err) => der.DerError.Malformed(base, "{err}"),
    }
}
