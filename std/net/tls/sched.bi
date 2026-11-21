// The cryptography of the handshake and the records: TLS 1.3's key
// schedule (RFC 8446 section 7), TLS 1.2's PRF and key block (RFC 5246,
// RFC 7627's extended master secret), record protection with AES-GCM and
// ChaCha20-Poly1305, ECDHE over X25519 and P-256, and the signature
// schemes of CertificateVerify and ServerKeyExchange.

// expand is HKDF-Expand for lengths TLS never gets wrong.
fn expand(crypto.Hash h, view List<u8> prk, view List<u8> info, int len) : List<u8> {
    match crypto.hkdfExpand(h, prk, info, len) {
        Ok(v) => v,
        Err(e) => panic("tls: hkdf: {e}"),
    }
}

// hkdfExpandLabel is RFC 8446's HKDF-Expand-Label.
fn hkdfExpandLabel(crypto.Hash h, view List<u8> secret, str label, view List<u8> context, int len) : List<u8> {
    var info = Buf.new();
    ref info.put16(len);
    ref info.put8(6 + label.len());
    ref info.bytes("tls13 ".bytes());
    ref info.bytes(label.bytes());
    ref info.vec8(context);
    expand(h, secret, info.toList(), len)
}

// deriveSecret is Derive-Secret(secret, label, messages) for a transcript
// hash already computed.
fn deriveSecret(crypto.Hash h, view List<u8> secret, str label, view List<u8> thash) : List<u8> {
    hkdfExpandLabel(h, secret, label, thash, h.size())
}

// emptyHash is the hash of no bytes (Derive-Secret's "derived" context).
fn emptyHash(crypto.Hash h) : List<u8> { crypto.hash(h, List<u8>()) }

// Schedule13 walks TLS 1.3's key schedule without a PSK.
struct Schedule13 {
    crypto.Hash h;
    List<u8> handshakeSecret = List<u8>();
    List<u8> masterSecret = List<u8>();

    // withShared computes the handshake secret from the (EC)DHE secret.
    fn withShared(crypto.Hash h, view List<u8> shared) : Schedule13 {
        let early = crypto.hkdfExtract(h, zeros(h.size()), zeros(h.size()));
        let derived = deriveSecret(h, early, "derived", emptyHash(h));
        let hs = crypto.hkdfExtract(h, shared, derived);
        let derived2 = deriveSecret(h, hs, "derived", emptyHash(h));
        let ms = crypto.hkdfExtract(h, zeros(h.size()), derived2);
        Schedule13 { h: h, handshakeSecret: hs, masterSecret: ms }
    }
}

// finishedData is a Finished message's verify_data: HMAC over the
// transcript hash with the key from a traffic secret.
fn finishedData(crypto.Hash h, view List<u8> secret, view List<u8> thash) : List<u8> {
    let key = hkdfExpandLabel(h, secret, "finished", List<u8>(), h.size());
    crypto.hmac(h, key, thash)
}

// nextSecret is a KeyUpdate's next traffic secret.
fn nextSecret(crypto.Hash h, view List<u8> secret) : List<u8> { hkdfExpandLabel(h, secret, "traffic upd", List<u8>(), h.size()) }

// ---------------------------------------------------------------- TLS 1.2

// prf12 is TLS 1.2's PRF: P_hash(secret, label + seed).
fn prf12(crypto.Hash h, view List<u8> secret, str label, view List<u8> seed, int len) : List<u8> {
    let full = concat(label.bytes(), seed);
    let base = crypto.Hmac.new(h, secret);
    var out = List<u8>.withCapacity(len + h.size());
    var a = full;
    while out.len() < len {
        var m = base;
        ref m.update(a);
        a = m.finish();
        var m2 = base;
        ref m2.update(a);
        ref m2.update(full);
        ref out.append(m2.finish());
    }
    ref out.truncate(len);
    out
}

// ---------------------------------------------------------------- record protection

enum Aead {
    None,
    Gcm(crypto.AesGcm a),
    ChaCha(crypto.ChaCha20Poly1305 c),
}

const MODE_PLAIN = 0;
const MODE_TLS13 = 13;
const MODE_TLS12_GCM = 12;       // 4-byte salt, 8-byte explicit nonce in the record
const MODE_TLS12_CHACHA = 120;   // RFC 7905: the IV xored with the sequence number

// Cipher protects one direction of records.
struct Cipher {
    Aead aead = .None;
    [12]u8 iv;
    u64 seq = 0;
    int mode = MODE_PLAIN;
    int legacyMinor = 3;     // the record version's minor byte for plaintext records

    fn plain() : Cipher {
        var [12]u8 iv;
        Cipher { aead: .None, iv: iv }
    }

    // make builds a cipher for an AEAD with key and IV (12 bytes, or the
    // 4-byte salt of TLS 1.2 GCM).
    fn make(int aead, view List<u8> key, view List<u8> iv, int mode) : Cipher {
        var c = Cipher.plain();
        c.mode = mode;
        for i in 0..iv.len() { c.iv[i] = iv[i]; }
        c.aead = aead == AEAD_CHACHA20_POLY1305
            ? Aead.ChaCha(crypto.ChaCha20Poly1305.new(key).expect("tls: chacha key"))
            : Aead.Gcm(crypto.AesGcm.new(key).expect("tls: aes key"));
        c
    }

    fn active(view self) : bool { self.mode != MODE_PLAIN }

    // nonce writes the per-record nonce for sequence number seq.
    unsafe fn nonce(view self, *u8 out) {
        for i in 0..12 { out[i] = self.iv[i]; }
        if self.mode == MODE_TLS12_GCM {
            for i in 0..8 { out[4 + i] = u8.wrap(self.seq >> u64(56 - 8 * i)); }
        } else {
            for i in 0..8 { out[4 + i] = out[4 + i] ^ u8.wrap(self.seq >> u64(56 - 8 * i)); }
        }
    }

    unsafe fn sealAt(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen) {
        match self.aead {
            Gcm(a) => a.sealRaw(nonce, 12, src, n, aad, aadLen, src),
            ChaCha(c) => c.sealRaw(nonce, src, n, aad, aadLen, src),
            None => {},
        }
    }

    unsafe fn openAt(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen) : bool {
        match self.aead {
            Gcm(a) => a.openRaw(nonce, 12, src, n, aad, aadLen, src),
            ChaCha(c) => c.openRaw(nonce, src, n, aad, aadLen, src),
            None => false,
        }
    }

    // seal appends one record of type ct holding the n bytes at p.
    unsafe fn seal(ref self, int ct, *u8 p, int n, ref Buf out) {
        if self.mode == MODE_PLAIN {
            let q = ref out.grow(5 + n);
            q[0] = u8.wrap(ct);
            q[1] = 3;
            q[2] = u8.wrap(self.legacyMinor);
            q[3] = u8.wrap(n >> 8);
            q[4] = u8.wrap(n);
            if n > 0 { core.memcpy(mem.offset(q, 5), p, n); }
            return;
        }
        var [12]u8 nb;
        let np = mem.cast<u8>(mem.addr(nb));
        self.nonce(np);
        if self.mode == MODE_TLS13 {
            let len = n + 1 + 16;
            let q = ref out.grow(5 + len);
            q[0] = CT_APPLICATION_DATA;
            q[1] = 3;
            q[2] = 3;
            q[3] = u8.wrap(len >> 8);
            q[4] = u8.wrap(len);
            if n > 0 { core.memcpy(mem.offset(q, 5), p, n); }
            q[5 + n] = u8.wrap(ct);
            self.sealAt(np, mem.offset(q, 5), n + 1, q, 5);
        } else {
            let explicit = self.mode == MODE_TLS12_GCM ? 8 : 0;
            let len = explicit + n + 16;
            let q = ref out.grow(5 + len);
            q[0] = u8.wrap(ct);
            q[1] = 3;
            q[2] = 3;
            q[3] = u8.wrap(len >> 8);
            q[4] = u8.wrap(len);
            for i in 0..explicit { q[5 + i] = np[4 + i]; }
            let body = mem.offset(q, 5 + explicit);
            if n > 0 { core.memcpy(body, p, n); }
            var [13]u8 aad;
            let ap = mem.cast<u8>(mem.addr(aad));
            aad12(ap, self.seq, ct, n);
            self.sealAt(np, body, n, ap, 13);
        }
        self.seq += 1;
    }

    // open decrypts the record whose 5-byte header is at hdr and body at
    // body (len bytes) in place. It returns the plaintext's offset in the
    // body, its length and (TLS 1.3) its inner content type, or a
    // negative offset when the record does not authenticate.
    unsafe fn open(ref self, *u8 hdr, *u8 body, int len) : (int, int, int) {
        let ct = int(hdr[0]);
        if self.mode == MODE_PLAIN { return (0, len, ct); }
        var [12]u8 nb;
        let np = mem.cast<u8>(mem.addr(nb));
        if self.mode == MODE_TLS13 {
            if len < 17 { return (-1, 0, 0); }
            self.nonce(np);
            if !self.openAt(np, body, len, hdr, 5) { return (-1, 0, 0); }
            self.seq += 1;
            // the content type is the last non-zero byte
            var k = len - 17;
            while k >= 0 && body[k] == 0 { k -= 1; }
            if k < 0 { return (-2, 0, 0); }
            return (0, k, int(body[k]));
        }
        let explicit = self.mode == MODE_TLS12_GCM ? 8 : 0;
        if len < explicit + 16 { return (-1, 0, 0); }
        self.nonce(np);
        for i in 0..explicit { np[4 + i] = body[i]; }
        let n = len - explicit - 16;
        var [13]u8 aad;
        let ap = mem.cast<u8>(mem.addr(aad));
        aad12(ap, self.seq, ct, n);
        if !self.openAt(np, mem.offset(body, explicit), len - explicit, ap, 13) { return (-1, 0, 0); }
        self.seq += 1;
        (explicit, n, ct)
    }
}

// aad12 writes TLS 1.2's additional data: sequence number, type, version
// and plaintext length.
fn aad12(*u8 p, u64 seq, int ct, int n) unsafe {
    for i in 0..8 { p[i] = u8.wrap(seq >> u64(56 - 8 * i)); }
    p[8] = u8.wrap(ct);
    p[9] = 3;
    p[10] = 3;
    p[11] = u8.wrap(n >> 8);
    p[12] = u8.wrap(n);
}

// cipher13 is the record protection for a TLS 1.3 traffic secret.
fn cipher13(view Suite s, view List<u8> secret) : Cipher {
    let key = hkdfExpandLabel(s.hash, secret, "key", List<u8>(), s.keyLen());
    let iv = hkdfExpandLabel(s.hash, secret, "iv", List<u8>(), 12);
    Cipher.make(s.aead, key, iv, MODE_TLS13)
}

// keys12 splits a TLS 1.2 key block: the client's and the server's
// ciphers.
fn keys12(view Suite s, view List<u8> master, view List<u8> clientRandom, view List<u8> serverRandom) : (Cipher, Cipher) {
    let kl = s.keyLen();
    let ivl = s.aead == AEAD_CHACHA20_POLY1305 ? 12 : 4;
    let block = prf12(s.hash, master, "key expansion", concat(serverRandom, clientRandom), 2 * kl + 2 * ivl);
    let sl = block.asSlice();
    let mode = s.aead == AEAD_CHACHA20_POLY1305 ? MODE_TLS12_CHACHA : MODE_TLS12_GCM;
    let client = Cipher.make(s.aead, sl.sub(0, kl).toList(), sl.sub(2 * kl, 2 * kl + ivl).toList(), mode);
    let server = Cipher.make(s.aead, sl.sub(kl, 2 * kl).toList(), sl.sub(2 * kl + ivl, 2 * kl + 2 * ivl).toList(), mode);
    (client, server)
}

// ---------------------------------------------------------------- key exchange

enum KxKey {
    X25519(crypto.X25519Key k),
    P256(crypto.P256Key k),
}

fn kxGenerate(int group) : KxKey ! net.NetError {
    if group == GROUP_X25519 {
        return match crypto.X25519Key.generate() {
            Ok(k) => KxKey.X25519(k),
            Err(e) => net.NetError.Tls("key generation failed: {e}"),
        };
    }
    match crypto.P256Key.generate() {
        Ok(k) => KxKey.P256(k),
        Err(e) => net.NetError.Tls("key generation failed: {e}"),
    }
}

fn kxGroup(view KxKey k) : int {
    match k {
        X25519(x) => GROUP_X25519,
        P256(x) => GROUP_SECP256R1,
    }
}

// kxPublic is the key share as sent: 32 bytes (X25519) or an
// uncompressed point (P-256).
fn kxPublic(view KxKey k) : List<u8> {
    match k {
        X25519(x) => x.publicKey(),
        P256(x) => x.publicKey().encode(),
    }
}

// kxShared is the ECDHE secret with the peer's share, or null when the
// share is malformed or of small order.
fn kxShared(view KxKey k, view List<u8> peer) : List<u8>? {
    match k {
        X25519(x) => {
            if peer.len() != 32 { return null; }
            match x.sharedSecret(peer) {
                Ok(s) => s,
                Err(e) => null,
            }
        },
        P256(x) => {
            // only uncompressed points are allowed in TLS
            if peer.len() != 65 { return null; }
            let pub = match crypto.P256PublicKey.decode(peer) {
                Ok(p) => p,
                Err(e) => { return null; },
            };
            match x.sharedSecret(pub) {
                Ok(s) => s,
                Err(e) => null,
            }
        },
    }
}

// ---------------------------------------------------------------- signatures

// schemeHash is the hash a signature scheme signs with.
fn schemeHash(int scheme) : crypto.Hash {
    match scheme {
        0x0501 => crypto.Hash.Sha384,
        0x0503 => crypto.Hash.Sha384,
        0x0805 => crypto.Hash.Sha384,
        0x0601 => crypto.Hash.Sha512,
        0x0806 => crypto.Hash.Sha512,
        _ => crypto.Hash.Sha256,
    }
}

// verifyScheme checks a TLS signature (CertificateVerify or
// ServerKeyExchange) made with scheme by key over message.
fn verifyScheme(int scheme, view crypto.PublicKey key, view List<u8> message, view List<u8> sig) : bool {
    let h = schemeHash(scheme);
    match scheme {
        0x0807 => match key {
            Ed25519(k) => crypto.ed25519Verify(k, message, sig),
            _ => false,
        },
        0x0403 => match key {
            P256(k) => k.verifyDer(message, sig),
            _ => false,
        },
        0x0503 => match key {
            P384(k) => k.verifyDer(h, message, sig),
            _ => false,
        },
        0x0804 => verifyRsa(key, true, h, message, sig),
        0x0805 => verifyRsa(key, true, h, message, sig),
        0x0806 => verifyRsa(key, true, h, message, sig),
        0x0401 => verifyRsa(key, false, h, message, sig),
        0x0501 => verifyRsa(key, false, h, message, sig),
        0x0601 => verifyRsa(key, false, h, message, sig),
        _ => false,
    }
}

fn verifyRsa(view crypto.PublicKey key, bool pss, crypto.Hash h, view List<u8> message, view List<u8> sig) : bool {
    match key {
        Rsa(k) => pss ? k.verifyPss(h, message, sig) : k.verifyPkcs1v15(h, message, sig),
        _ => false,
    }
}

// signSchemes are the schemes key can sign with, best first. TLS 1.3
// signs with RSA only as PSS.
fn signSchemes(view crypto.PrivateKey key, bool tls13) : List<int> {
    match key {
        Ed25519(k) => [SIG_ED25519],
        P256(k) => [SIG_ECDSA_P256_SHA256],
        Rsa(k) => tls13
            ? [SIG_RSA_PSS_SHA256, SIG_RSA_PSS_SHA384, SIG_RSA_PSS_SHA512]
            : [SIG_RSA_PSS_SHA256, SIG_RSA_PSS_SHA384, SIG_RSA_PSS_SHA512, SIG_RSA_PKCS1_SHA256, SIG_RSA_PKCS1_SHA384, SIG_RSA_PKCS1_SHA512],
        X25519(k) => List<int>(),
    }
}

// pickScheme is the first scheme key signs with that the peer offered;
// -1 when there is none. A peer that sent no list (TLS 1.2 without
// signature_algorithms) gets SHA-256.
fn pickScheme(view crypto.PrivateKey key, view List<int> offered, bool tls13, bool offeredAny) : int {
    let mine = signSchemes(key, tls13);
    if !offeredAny && !tls13 {
        for s in mine {
            if s == SIG_ECDSA_P256_SHA256 || s == SIG_RSA_PKCS1_SHA256 || s == SIG_ED25519 { return s; }
        }
    }
    for s in mine {
        if offered.contains(s) { return s; }
    }
    -1
}

fn signScheme(int scheme, view crypto.PrivateKey key, view List<u8> message) : List<u8> ! net.NetError {
    let h = schemeHash(scheme);
    let r = match key {
        Ed25519(k) => k.sign(message),
        P256(k) => k.signDer(message),
        Rsa(k) => {
            let pss = scheme == SIG_RSA_PSS_SHA256 || scheme == SIG_RSA_PSS_SHA384 || scheme == SIG_RSA_PSS_SHA512;
            let s = pss ? k.signPss(h, message) : k.signPkcs1v15(h, message);
            match s {
                Ok(v) => v,
                Err(e) => { return net.NetError.Tls("signing failed: {e}"); },
            }
        },
        X25519(k) => { return net.NetError.Tls("an X25519 key cannot sign"); },
    };
    r
}

// cvContent is what a TLS 1.3 CertificateVerify signs: 64 spaces, the
// context string, a zero byte and the transcript hash.
fn cvContent(bool server, view List<u8> thash) : List<u8> {
    var b = Buf.withCapacity(64 + 34 + thash.len());
    for i in 0..64 { ref b.put8(32); }
    ref b.bytes((server ? "TLS 1.3, server CertificateVerify" : "TLS 1.3, client CertificateVerify").bytes());
    ref b.put8(0);
    ref b.bytes(thash);
    b.toList()
}
