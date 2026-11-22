// SSH keys: the public key blobs of RFC 4253 section 6.6 (ssh-rsa), RFC
// 5656 (ecdsa-sha2-nistp256) and RFC 8709 (ssh-ed25519); their signatures,
// with RSA as rsa-sha2-256 and rsa-sha2-512 (RFC 8332) or SHA-1 ssh-rsa;
// the one-line text form of authorized_keys and *.pub files; SHA-256
// fingerprints; and private keys in OpenSSH's own format
// (openssh-key-v1, PROTOCOL.key) or as PEM (PKCS#8, SEC1, PKCS#1).

const ALG_ED25519 = "ssh-ed25519";
const ALG_ECDSA_P256 = "ecdsa-sha2-nistp256";
const ALG_RSA = "ssh-rsa";
const ALG_RSA_SHA256 = "rsa-sha2-256";
const ALG_RSA_SHA512 = "rsa-sha2-512";

const OPENSSH_MAGIC = "openssh-key-v1";

// PublicKey is an SSH public key. Kinds std.crypto has no use for
// (DSA, security keys, certificates) are kept as Other, so lists of keys
// such as known_hosts read whole; they never verify anything.
enum PublicKey {
    Ed25519(List<u8> key),
    EcdsaP256(crypto.P256PublicKey key),
    Rsa(crypto.RsaPublicKey key),
    Other(str algorithm, List<u8> blob),
}

impl PublicKey {
    // decode reads a public key blob (the wire form).
    fn decode(view List<u8> blob) : PublicKey ! SshError unsafe {
        var r = Reader.over(blob);
        let kind = ref r.text()?;
        if kind == ALG_ED25519 {
            let k = ref r.string()?;
            r.finish("ssh-ed25519 key")?;
            if k.len() != 32 { return SshError.Key("an ssh-ed25519 key is 32 bytes, not {k.len()}"); }
            return PublicKey.Ed25519(k);
        }
        if kind == ALG_ECDSA_P256 {
            let curve = ref r.text()?;
            let q = ref r.string()?;
            r.finish("ecdsa key")?;
            if curve != "nistp256" { return SshError.Key("ecdsa curve {curve} is not nistp256"); }
            return match crypto.P256PublicKey.decode(q) {
                Ok(k) => PublicKey.EcdsaP256(k),
                Err(e) => SshError.Key("bad P-256 point"),
            };
        }
        if kind == ALG_RSA {
            let e = ref r.mpint()?;
            let n = ref r.mpint()?;
            r.finish("ssh-rsa key")?;
            return match crypto.RsaPublicKey.new(n, e) {
                Ok(k) => PublicKey.Rsa(k),
                Err(err) => SshError.Key("bad RSA key: {cryptoWhy(err)}"),
            };
        }
        if kind.isEmpty() { return SshError.Key("empty key type"); }
        PublicKey.Other(kind, blob)
    }

    // parse reads the text form "type base64 [comment]" of authorized_keys
    // and .pub files.
    fn parse(view str text) : PublicKey ! SshError {
        let fields = splitFields(text.trim());
        if fields.len() < 2 { return SshError.Key("expected \"type base64\""); }
        let blob = match base64.decode(fields[1]) {
            Ok(b) => b,
            Err(e) => { return SshError.Key("bad base64 in public key"); },
        };
        let k = PublicKey.decode(blob)?;
        if k.algorithm() != fields[0] { return SshError.Key("key type {fields[0]} does not match its blob ({k.algorithm()})"); }
        k
    }

    // fromCrypto converts a std.crypto public key (Ed25519, P-256 or RSA).
    // P-384 (ecdsa-sha2-nistp384) is not an SSH key type std.net.ssh
    // implements yet.
    fn fromCrypto(view crypto.PublicKey k) : PublicKey ! SshError {
        match k {
            Ed25519(b) => PublicKey.Ed25519(b),
            P256(p) => PublicKey.EcdsaP256(p),
            Rsa(r) => PublicKey.Rsa(r),
            P384(p) => SshError.Key("P-384 keys (ecdsa-sha2-nistp384) are not supported"),
            X25519(b) => SshError.Key("X25519 keys do not sign"),
        }
    }

    // algorithm is the key's type name.
    fn algorithm(view self) : str {
        match self {
            Ed25519(k) => ALG_ED25519,
            EcdsaP256(k) => ALG_ECDSA_P256,
            Rsa(k) => ALG_RSA,
            Other(a, b) => a,
        }
    }

    // encode is the key's blob (the wire form).
    fn encode(view self) : List<u8> {
        match self {
            Ed25519(k) => {
                var w = Writer.new();
                ref w.text(ALG_ED25519);
                ref w.string(k);
                w.bytes()
            },
            EcdsaP256(k) => {
                var w = Writer.new();
                ref w.text(ALG_ECDSA_P256);
                ref w.text("nistp256");
                ref w.string(k.encode());
                w.bytes()
            },
            Rsa(k) => {
                var w = Writer.new();
                ref w.text(ALG_RSA);
                ref w.mpint(k.exponentBytes());
                ref w.mpint(k.modulus());
                w.bytes()
            },
            Other(a, b) => b,
        }
    }

    // text is the one-line form, as in authorized_keys.
    fn text(view self, view str comment = "") : str {
        let body = "{self.algorithm()} {base64.encode(self.encode())}";
        comment.isEmpty() ? body : "{body} {comment}"
    }

    // fingerprint is "SHA256:" and the unpadded base64 of the blob's
    // SHA-256, as ssh-keygen -l shows it.
    fn fingerprint(view self) : str { "SHA256:{base64.encodeRaw(crypto.sha256(self.encode()))}" }

    // equals compares two keys by their blobs.
    fn equals(view self, view PublicKey other) : bool { sameBytes(self.encode(), other.encode()) }

    // bits is the key's size: 256 for Ed25519 and P-256, the modulus
    // length for RSA, 0 for others.
    fn bits(view self) : int {
        match self {
            Ed25519(k) => 256,
            EcdsaP256(k) => 256,
            Rsa(k) => k.bits(),
            Other(a, b) => 0,
        }
    }

    // verify checks a signature blob (string algorithm, string signature)
    // over data. RSA keys take rsa-sha2-512, rsa-sha2-256 and ssh-rsa.
    fn verify(view self, view List<u8> data, view List<u8> sig) : bool unsafe {
        var r = Reader.over(sig);
        let alg = match ref r.text() {
            Ok(a) => a,
            Err(e) => { return false; },
        };
        let raw = match ref r.string() {
            Ok(s) => s,
            Err(e) => { return false; },
        };
        if !r.isEmpty() { return false; }
        match self {
            Ed25519(k) => alg == ALG_ED25519 && raw.len() == 64 && crypto.ed25519Verify(k, data, raw),
            EcdsaP256(k) => {
                if alg != ALG_ECDSA_P256 { return false; }
                let rs = ecdsaRaw(raw);
                if rs == null { return false; }
                k.verify(data, rs)
            },
            Rsa(k) => {
                let h = rsaHash(alg);
                if h == null || raw.len() > k.size() { return false; }
                k.verifyPkcs1v15(h, data, leftPad(raw, k.size()))
            },
            Other(a, b) => false,
        }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.algorithm()} {self.fingerprint()}"); }
}

// rsaHash is the hash an RSA signature algorithm uses.
fn rsaHash(view str alg) : crypto.Hash? {
    if alg == ALG_RSA_SHA256 { return crypto.Hash.Sha256; }
    if alg == ALG_RSA_SHA512 { return crypto.Hash.Sha512; }
    if alg == ALG_RSA { return crypto.Hash.Sha1; }
    null
}

// ecdsaRaw turns RFC 5656's signature (mpint r, mpint s) into the 64-byte
// r || s std.crypto verifies.
fn ecdsaRaw(view List<u8> blob) : List<u8>? unsafe {
    var r = Reader.over(blob);
    let rr = match ref r.mpint() {
        Ok(v) => v,
        Err(e) => { return null; },
    };
    let ss = match ref r.mpint() {
        Ok(v) => v,
        Err(e) => { return null; },
    };
    if !r.isEmpty() || rr.len() > 32 || ss.len() > 32 { return null; }
    var out = leftPad(rr, 32);
    ref out.append(leftPad(ss, 32));
    out
}

// leftPad pads b with leading zeros to n bytes.
fn leftPad(view List<u8> b, int n) : List<u8> {
    var out = List<u8>.withCapacity(n);
    for i in 0..n - b.len() { ref out.push(0); }
    ref out.append(b);
    out
}

fn cryptoWhy(view crypto.CryptoError e) : str {
    match e {
        Invalid(w) => w,
        Random(w) => w,
        Auth => "authentication failed",
        Encoding(w) => w,
    }
}

// splitFields splits on runs of spaces and tabs.
fn splitFields(view str s) : List<str> {
    var out = List<str>();
    var i = 0;
    let n = s.len();
    while i < n {
        while i < n && (s.byteAt(i) == 32 || s.byteAt(i) == 9) { i += 1; }
        if i >= n { break; }
        let start = i;
        while i < n && s.byteAt(i) != 32 && s.byteAt(i) != 9 { i += 1; }
        ref out.push(s.sub(start, i));
    }
    out
}

// PrivateKey is a key pair that signs: Ed25519, ECDSA P-256 or RSA.
enum PrivateKey {
    Ed25519(crypto.Ed25519Key key),
    EcdsaP256(crypto.P256Key key),
    Rsa(crypto.RsaPrivateKey key),
}

impl PrivateKey {
    // parse reads a private key: OpenSSH's format ("OPENSSH PRIVATE KEY",
    // also encrypted with a passphrase) or PEM ("PRIVATE KEY", "EC
    // PRIVATE KEY", "RSA PRIVATE KEY"). An encrypted key without a
    // passphrase gives SshError.KeyEncrypted, a wrong passphrase
    // SshError.BadPassphrase.
    fn parse(view str text, view str passphrase = "") : PrivateKey ! SshError {
        let block = match pem.decode(text) {
            Ok(b) => b,
            Err(e) => { return SshError.Key("no PEM block in the key"); },
        };
        if block.label == "OPENSSH PRIVATE KEY" { return parseOpenssh(block.bytes, passphrase); }
        if block.label == "ENCRYPTED PRIVATE KEY" { return SshError.KeyEncrypted; }
        match crypto.PrivateKey.parsePem(text) {
            Ok(k) => PrivateKey.fromCrypto(k),
            Err(e) => SshError.Key(cryptoWhy(e)),
        }
    }

    // load reads a private key file.
    fn load(view str path, view str passphrase = "") : PrivateKey ! SshError {
        let text = match fs.readText(path) {
            Ok(t) => t,
            Err(e) => { return SshError.Key("cannot read {path}"); },
        };
        PrivateKey.parse(text, passphrase)
    }

    // fromCrypto takes a std.crypto key (not X25519, which does not sign).
    fn fromCrypto(view crypto.PrivateKey k) : PrivateKey ! SshError {
        match k {
            Ed25519(x) => PrivateKey.Ed25519(x),
            P256(x) => PrivateKey.EcdsaP256(x),
            Rsa(x) => PrivateKey.Rsa(x),
            X25519(x) => SshError.Key("X25519 keys do not sign"),
        }
    }

    // generateEd25519 and generateP256 make new keys from the OS's random
    // generator.
    fn generateEd25519() : PrivateKey ! SshError {
        match crypto.Ed25519Key.generate() {
            Ok(k) => PrivateKey.Ed25519(k),
            Err(e) => SshError.Key(cryptoWhy(e)),
        }
    }

    fn generateP256() : PrivateKey ! SshError {
        match crypto.P256Key.generate() {
            Ok(k) => PrivateKey.EcdsaP256(k),
            Err(e) => SshError.Key(cryptoWhy(e)),
        }
    }

    fn publicKey(view self) : PublicKey {
        match self {
            Ed25519(k) => PublicKey.Ed25519(k.publicKey()),
            EcdsaP256(k) => PublicKey.EcdsaP256(k.publicKey()),
            Rsa(k) => PublicKey.Rsa(k.publicKey()),
        }
    }

    // algorithms are the signature algorithms the key can make, best
    // first.
    fn algorithms(view self) : List<str> {
        match self {
            Ed25519(k) => [ALG_ED25519],
            EcdsaP256(k) => [ALG_ECDSA_P256],
            Rsa(k) => [ALG_RSA_SHA512, ALG_RSA_SHA256, ALG_RSA],
        }
    }

    // sign signs data with algorithm alg (one of algorithms()) and returns
    // the signature blob.
    fn sign(view self, view str alg, view List<u8> data) : List<u8> ! SshError {
        var w = Writer.new();
        match self {
            Ed25519(k) => {
                if alg != ALG_ED25519 { return SshError.Key("an Ed25519 key cannot sign {alg}"); }
                ref w.text(alg);
                ref w.string(k.sign(data));
            },
            EcdsaP256(k) => {
                if alg != ALG_ECDSA_P256 { return SshError.Key("a P-256 key cannot sign {alg}"); }
                let rs = k.sign(data);
                var inner = Writer.new();
                ref inner.mpint(rs.asSlice().sub(0, 32).toList());
                ref inner.mpint(rs.asSlice().sub(32, 64).toList());
                ref w.text(alg);
                ref w.string(inner.bytes());
            },
            Rsa(k) => {
                let h = rsaHash(alg);
                if h == null { return SshError.Key("an RSA key cannot sign {alg}"); }
                let sig = match k.signPkcs1v15(h, data) {
                    Ok(s) => s,
                    Err(e) => { return SshError.Key(cryptoWhy(e)); },
                };
                ref w.text(alg);
                ref w.string(sig);
            },
        }
        w.bytes()
    }

    // encodeOpenssh writes the key in OpenSSH's format, unencrypted, as
    // ssh-keygen does.
    fn encodeOpenssh(view self, view str comment = "") : str unsafe {
        let pub = self.publicKey().encode();
        var priv = Writer.new();
        let check = int(crypto.randomU64().or(0x5eed) & 0xffffffff);
        ref priv.uint32(check);
        ref priv.uint32(check);
        match self {
            Ed25519(k) => {
                ref priv.text(ALG_ED25519);
                ref priv.string(k.publicKey());
                var both = k.seed();
                ref both.append(k.publicKey());
                ref priv.string(both);
            },
            EcdsaP256(k) => {
                ref priv.text(ALG_ECDSA_P256);
                ref priv.text("nistp256");
                ref priv.string(k.publicKey().encode());
                ref priv.mpint(k.bytes());
            },
            Rsa(k) => {
                let parts = rsaParts(k);
                ref priv.text(ALG_RSA);
                ref priv.mpint(parts[0]);   // n
                ref priv.mpint(parts[1]);   // e
                ref priv.mpint(parts[2]);   // d
                ref priv.mpint(parts[7]);   // iqmp
                ref priv.mpint(parts[3]);   // p
                ref priv.mpint(parts[4]);   // q
            },
        }
        ref priv.text(comment);
        var pad = 1;
        while priv.len() % 8 != 0 {
            ref priv.byte(pad);
            pad += 1;
        }
        var w = Writer.new();
        ref w.rawPtr(OPENSSH_MAGIC.cstr(), OPENSSH_MAGIC.len());
        ref w.byte(0);
        ref w.text("none");
        ref w.text("none");
        ref w.text("");
        ref w.uint32(1);
        ref w.string(pub);
        ref w.string(priv.bytes());
        // ssh-keygen wraps the base64 at 70 columns
        let b64 = base64.encode(w.bytes());
        var out = StrBuf.new();
        ref out.write("-----BEGIN OPENSSH PRIVATE KEY-----\n");
        var i = 0;
        while i < b64.len() {
            let j = min(i + 70, b64.len());
            ref out.write(b64.sub(i, j));
            ref out.write("\n");
            i = j;
        }
        ref out.write("-----END OPENSSH PRIVATE KEY-----\n");
        ref out.take()
    }
}

// rsaParts are an RSA key's eight PKCS#1 integers: n, e, d, p, q, dp,
// dq, qinv.
fn rsaParts(view crypto.RsaPrivateKey k) : List<List<u8>> {
    var out = List<List<u8>>();
    var r = der.Reader.new(k.encodePkcs1());
    match ref r.readSequence() {
        Ok(s) => {
            var seq = s;
            let ignored = ref seq.readInt();
            for i in 0..8 {
                match ref seq.readUnsigned() {
                    Ok(v) => ref out.push(v),
                    Err(e) => ref out.push(List<u8>()),
                }
            }
        },
        Err(e) => {},
    }
    while out.len() < 8 { ref out.push(List<u8>()); }
    out
}

// parseOpenssh reads the body of an "OPENSSH PRIVATE KEY" block,
// decrypting it with the passphrase when it is encrypted (bcrypt_pbkdf,
// then aes128/192/256-ctr or aes128/256-gcm@openssh.com).
fn parseOpenssh(view List<u8> data, view str passphrase) : PrivateKey ! SshError unsafe {
    let ml = OPENSSH_MAGIC.len();
    if data.len() < ml + 1 || core.memcmp(dataOf(data), OPENSSH_MAGIC.cstr(), ml) != 0 || data[ml] != 0 {
        return SshError.Key("not an openssh-key-v1 key");
    }
    var r = Reader.new(mem.offset(dataOf(data), ml + 1), data.len() - ml - 1);
    let cipher = ref r.text()?;
    let kdf = ref r.text()?;
    let kdfOpts = ref r.string()?;
    let count = ref r.uint32()?;
    if count != 1 { return SshError.Key("{count} keys in one file"); }
    let pubBlob = ref r.string()?;
    let sealed = ref r.string()?;
    let tag = ref r.rest();
    var plain = sealed;
    if cipher != "none" || kdf != "none" {
        if passphrase.isEmpty() { return SshError.KeyEncrypted; }
        plain = decryptPrivate(cipher, kdf, kdfOpts, passphrase, sealed, tag)?;
    }
    let key = match opensshPrivate(plain) {
        Ok(k) => k,
        Err(e) => {
            if cipher != "none" { return SshError.BadPassphrase; }
            return e;
        },
    };
    if !sameBytes(key.publicKey().encode(), pubBlob) { return SshError.Key("the private key does not match its public key"); }
    key
}

// decryptPrivate decrypts an openssh-key-v1 private section.
fn decryptPrivate(view str cipher, view str kdf, view List<u8> kdfOpts, view str passphrase, view List<u8> sealed, view List<u8> tag) : List<u8> ! SshError unsafe {
    if kdf != "bcrypt" { return SshError.Key("unsupported key derivation {kdf}"); }
    var o = Reader.over(kdfOpts);
    let salt = ref o.string()?;
    let rounds = ref o.uint32()?;
    var keyLen = 0;
    var ivLen = 16;
    var gcm = false;
    if cipher == "aes128-ctr" { keyLen = 16; }
    if cipher == "aes192-ctr" { keyLen = 24; }
    if cipher == "aes256-ctr" { keyLen = 32; }
    if cipher == "aes128-gcm@openssh.com" || cipher == "aes256-gcm@openssh.com" {
        keyLen = cipher == "aes128-gcm@openssh.com" ? 16 : 32;
        ivLen = 12;
        gcm = true;
    }
    if keyLen == 0 { return SshError.Key("unsupported key cipher {cipher}"); }
    if rounds < 1 || rounds > 100000 { return SshError.Key("bcrypt_pbkdf with {rounds} rounds"); }
    let km = bcryptPbkdf(passphrase, salt, keyLen + ivLen, rounds)?;
    let key = km.asSlice().sub(0, keyLen).toList();
    let iv = km.asSlice().sub(keyLen, keyLen + ivLen).toList();
    if gcm {
        if tag.len() != 16 { return SshError.Key("an aes-gcm key without its tag"); }
        var both = sealed.clone();
        ref both.append(tag);
        let g = crypto.AesGcm.new(key).expect("aes-gcm key");
        return match g.open(iv, both, List<u8>()) {
            Ok(p) => p,
            Err(e) => SshError.BadPassphrase,
        };
    }
    if sealed.len() % 16 != 0 { return SshError.Key("encrypted key length {sealed.len()} is not whole blocks"); }
    // AES-CTR: the keystream from the counter block iv
    let aes = crypto.Aes.newRaw(dataOf(key), keyLen);
    var out = sealed.clone();
    let p = dataOf(out);
    var ctr = iv.clone();
    let cp = dataOf(ctr);
    var [64]u8 ks;
    let kp = mem.cast<u8>(mem.addr(ks));
    var at = 0;
    while at < out.len() {
        for b in 0..4 {
            core.memcpy(mem.offset(kp, b * 16), cp, 16);
            var i = 15;
            while i >= 0 {
                cp[i] = cp[i] + 1;
                if cp[i] != 0 { break; }
                i -= 1;
            }
        }
        aes.encrypt4(kp, kp);
        let n = min(64, out.len() - at);
        for i in 0..n { p[at + i] = p[at + i] ^ ks[i]; }
        at += n;
    }
    out
}

// opensshPrivate reads the (decrypted) private section of an
// openssh-key-v1 key.
fn opensshPrivate(view List<u8> sec) : PrivateKey ! SshError unsafe {
    var r = Reader.over(sec);
    let c1 = ref r.uint32()?;
    let c2 = ref r.uint32()?;
    if c1 != c2 { return SshError.Key("check bytes differ (a wrong passphrase?)"); }
    let kind = ref r.text()?;
    if kind == ALG_ED25519 {
        let pub = ref r.string()?;
        let both = ref r.string()?;
        if pub.len() != 32 || both.len() != 64 { return SshError.Key("bad ssh-ed25519 private key"); }
        let k = match crypto.Ed25519Key.fromSeed(both.asSlice().sub(0, 32).toList()) {
            Ok(x) => x,
            Err(e) => { return SshError.Key(cryptoWhy(e)); },
        };
        if !sameBytes(k.publicKey(), pub) { return SshError.Key("ssh-ed25519 seed and public key differ"); }
        return PrivateKey.Ed25519(k);
    }
    if kind == ALG_ECDSA_P256 {
        let curve = ref r.text()?;
        let q = ref r.string()?;
        let d = ref r.mpint()?;
        if curve != "nistp256" || d.len() > 32 { return SshError.Key("bad ecdsa private key"); }
        let k = match crypto.P256Key.fromBytes(leftPad(d, 32)) {
            Ok(x) => x,
            Err(e) => { return SshError.Key(cryptoWhy(e)); },
        };
        if !sameBytes(k.publicKey().encode(), q) { return SshError.Key("ecdsa private and public keys differ"); }
        return PrivateKey.EcdsaP256(k);
    }
    if kind == ALG_RSA {
        let n = ref r.mpint()?;
        let e = ref r.mpint()?;
        let d = ref r.mpint()?;
        let iqmp = ref r.mpint()?;
        let p = ref r.mpint()?;
        let q = ref r.mpint()?;
        var parts = List<List<u8>>();
        ref parts.push(n);
        ref parts.push(e);
        ref parts.push(d);
        ref parts.push(p);
        ref parts.push(q);
        ref parts.push(bigMod(d, bigSubOne(p)));
        ref parts.push(bigMod(d, bigSubOne(q)));
        ref parts.push(iqmp);
        return match crypto.RsaPrivateKey.fromParts(parts) {
            Ok(k) => PrivateKey.Rsa(k),
            Err(err) => SshError.Key(cryptoWhy(err)),
        };
    }
    SshError.Key("unsupported private key type {kind}")
}

// bigSubOne is m - 1 for a big-endian m > 0.
fn bigSubOne(view List<u8> m) : List<u8> {
    var out = m.clone();
    var i = out.len() - 1;
    while i >= 0 {
        if out[i] != 0 {
            out[i] = out[i] - 1;
            break;
        }
        out[i] = 255;
        i -= 1;
    }
    out
}

// bigMod is a mod m for big-endian magnitudes, by binary long division
// with a masked subtraction per bit, so the time depends only on the
// lengths (a is a secret exponent).
fn bigMod(view List<u8> a, view List<u8> m) : List<u8> unsafe {
    let k = (m.len() + 3) / 4 + 1;
    let buf = mem.alloc<u64>(3 * k);
    defer mem.free(mem.cast<u8>(buf));
    let mm = buf;
    let r = mem.offset(buf, k);
    let t = mem.offset(buf, 2 * k);
    for j in 0..3 * k { buf[j] = 0; }
    let ml = m.len();
    for i in 0..ml { mm[i / 4] = mm[i / 4] | (u64(m[ml - 1 - i]) << u64((i % 4) * 8)); }
    for i in 0..a.len() {
        let byte = u64(a[i]);
        var bit = 7;
        while bit >= 0 {
            // r = 2 r + bit
            var u64 c = (byte >> u64(bit)) & 1;
            for j in 0..k {
                let v = (r[j] << 1) | c;
                r[j] = v & 0xffffffff;
                c = v >> 32;
            }
            // t = r - m; keep t when there was no borrow
            var u64 borrow = 0;
            for j in 0..k {
                let v = r[j] - mm[j] - borrow;
                t[j] = v & 0xffffffff;
                borrow = (v >> 63) & 1;
            }
            let keep = 0 - (1 - borrow);
            for j in 0..k { r[j] = (t[j] & keep) | (r[j] & ~keep); }
            bit -= 1;
        }
    }
    var out = List<u8>.withCapacity(ml);
    var i = ml - 1;
    while i >= 0 {
        ref out.push(u8.wrap(r[i / 4] >> u64((i % 4) * 8)));
        i -= 1;
    }
    for j in 0..3 * k { buf[j] = 0; }
    out
}
