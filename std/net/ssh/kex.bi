// Algorithm negotiation and key exchange (RFC 4253 sections 7 and 8):
// KEXINIT, curve25519-sha256 (RFC 8731, and its older name
// curve25519-sha256@libssh.org) and ecdh-sha2-nistp256 (RFC 5656), the
// exchange hash and the derivation of keys from it. All three use
// SHA-256.

const KEX_CURVE25519 = "curve25519-sha256";
const KEX_CURVE25519_LIBSSH = "curve25519-sha256@libssh.org";
const KEX_ECDH_P256 = "ecdh-sha2-nistp256";
const KEX_STRICT_C = "kex-strict-c-v00@openssh.com";
const KEX_STRICT_S = "kex-strict-s-v00@openssh.com";
const EXT_INFO_C = "ext-info-c";
const EXT_INFO_S = "ext-info-s";

// Algorithms are preference lists, best first; an empty list means the
// default (defaultKex(), defaultHostKeyAlgorithms(), defaultCiphers(),
// defaultMacs()).
struct Algorithms {
    List<str> kex = [];
    List<str> hostKeys = [];
    List<str> ciphers = [];
    List<str> macs = [];
}

fn defaultKex() : List<str> { [KEX_CURVE25519, KEX_CURVE25519_LIBSSH, KEX_ECDH_P256] }

fn defaultHostKeyAlgorithms() : List<str> { [ALG_ED25519, ALG_ECDSA_P256, ALG_RSA_SHA512, ALG_RSA_SHA256, ALG_RSA] }

fn defaultCiphers() : List<str> {
    ["chacha20-poly1305@openssh.com", "aes128-gcm@openssh.com", "aes256-gcm@openssh.com", "aes128-ctr", "aes192-ctr", "aes256-ctr"]
}

fn defaultMacs() : List<str> {
    ["hmac-sha2-256-etm@openssh.com", "hmac-sha2-512-etm@openssh.com", "hmac-sha2-256", "hmac-sha2-512", "hmac-sha1-etm@openssh.com", "hmac-sha1"]
}

fn orDefault(view List<str> l, view List<str> def) : List<str> { l.len() > 0 ? l : def }

// KexInit is a parsed SSH_MSG_KEXINIT and the bytes it came in.
struct KexInit {
    List<u8> payload;
    List<str> kex;
    List<str> hostKeys;
    List<str> encC2S;
    List<str> encS2C;
    List<str> macC2S;
    List<str> macS2C;
    List<str> compC2S;
    List<str> compS2C;
    bool firstFollows;
}

fn parseKexInit(view List<u8> payload) : KexInit ! SshError unsafe {
    var r = Reader.over(payload);
    ref r.skip(17)?;   // type, cookie
    let kex = ref r.nameList()?;
    let hk = ref r.nameList()?;
    let ec = ref r.nameList()?;
    let es = ref r.nameList()?;
    let mc = ref r.nameList()?;
    let ms = ref r.nameList()?;
    let cc = ref r.nameList()?;
    let cs = ref r.nameList()?;
    ref r.nameList()?;
    ref r.nameList()?;
    let follows = ref r.boolean()?;
    ref r.uint32()?;
    KexInit {
        payload: payload, kex: kex, hostKeys: hk, encC2S: ec, encS2C: es, macC2S: mc, macS2C: ms,
        compC2S: cc, compS2C: cs, firstFollows: follows,
    }
}

// buildKexInit makes a KEXINIT with a random cookie.
fn buildKexInit(view List<str> kex, view List<str> hostKeys, view List<str> ciphers, view List<str> macs) : List<u8> ! SshError {
    var w = Writer.msg(MSG_KEXINIT);
    let cookie = randomOr(16)?;
    ref w.raw(cookie);
    ref w.nameList(kex);
    ref w.nameList(hostKeys);
    ref w.nameList(ciphers);
    ref w.nameList(ciphers);
    ref w.nameList(macs);
    ref w.nameList(macs);
    ref w.text("none");
    ref w.text("none");
    ref w.text("");
    ref w.text("");
    ref w.boolean(false);
    ref w.uint32(0);
    w.bytes()
}

fn randomOr(int n) : List<u8> ! SshError {
    match crypto.randomBytes(n) {
        Ok(b) => b,
        Err(e) => SshError.Kex("no random bytes from the OS"),
    }
}

// Negotiated is what both sides agreed on. mac* are "" with an AEAD.
struct Negotiated {
    str kex = "";
    str hostKey = "";
    str encC2S = "";
    str encS2C = "";
    str macC2S = "";
    str macS2C = "";
}

// pick is the first name of the client's list that the server lists too.
fn pick(view List<str> client, view List<str> server) : str? {
    for c in client {
        if hasName(server, c) { return c; }
    }
    null
}

fn negotiate(view KexInit c, view KexInit s) : Negotiated ! SshError {
    let kex = pick(c.kex, s.kex);
    if kex == null || kex == EXT_INFO_C || kex == KEX_STRICT_C { return SshError.Kex("no common key exchange algorithm (client: {c.kex.asSlice().join(",")}; server: {s.kex.asSlice().join(",")})"); }
    let hk = pick(c.hostKeys, s.hostKeys);
    if hk == null { return SshError.Kex("no common host key algorithm (client: {c.hostKeys.asSlice().join(",")}; server: {s.hostKeys.asSlice().join(",")})"); }
    let ec = pick(c.encC2S, s.encC2S);
    let es = pick(c.encS2C, s.encS2C);
    if ec == null || es == null { return SshError.Kex("no common cipher (client: {c.encC2S.asSlice().join(",")}; server: {s.encC2S.asSlice().join(",")})"); }
    var n = Negotiated { kex: kex, hostKey: hk, encC2S: ec, encS2C: es };
    let specC = cipherSpec(ec);
    let specS = cipherSpec(es);
    if specC == null || specS == null { return SshError.Kex("unsupported cipher"); }
    if !specC.aead {
        let m = pick(c.macC2S, s.macC2S);
        if m == null { return SshError.Kex("no common MAC (client: {c.macC2S.asSlice().join(",")}; server: {s.macC2S.asSlice().join(",")})"); }
        n.macC2S = m;
    }
    if !specS.aead {
        let m = pick(c.macS2C, s.macS2C);
        if m == null { return SshError.Kex("no common MAC (client: {c.macS2C.asSlice().join(",")}; server: {s.macS2C.asSlice().join(",")})"); }
        n.macS2C = m;
    }
    if !hasName(c.compC2S, "none") || !hasName(s.compC2S, "none") || !hasName(c.compS2C, "none") || !hasName(s.compS2C, "none") {
        return SshError.Kex("no common compression (only none is supported)");
    }
    n
}

// Ephemeral is one side's short-lived key for an exchange.
struct Ephemeral {
    str kex = "";
    List<u8> pub = [];
    priv List<u8> secret = [];
}

fn newEphemeral(view str kex) : Ephemeral ! SshError {
    if kex == KEX_CURVE25519 || kex == KEX_CURVE25519_LIBSSH {
        let k = match crypto.X25519Key.generate() {
            Ok(x) => x,
            Err(e) => { return SshError.Kex(cryptoWhy(e)); },
        };
        return Ephemeral { kex: kex, pub: k.publicKey(), secret: k.bytes() };
    }
    if kex == KEX_ECDH_P256 {
        let k = match crypto.P256Key.generate() {
            Ok(x) => x,
            Err(e) => { return SshError.Kex(cryptoWhy(e)); },
        };
        return Ephemeral { kex: kex, pub: k.publicKey().encode(), secret: k.bytes() };
    }
    SshError.Kex("unsupported key exchange {kex}")
}

// sharedSecret is K, as the big-endian magnitude the exchange hash takes
// as an mpint.
fn sharedSecret(view Ephemeral e, view List<u8> peer) : List<u8> ! SshError {
    if e.kex == KEX_ECDH_P256 {
        if peer.len() != 65 { return SshError.Kex("the peer's P-256 point is {peer.len()} bytes, not 65"); }
        let k = match crypto.P256Key.fromBytes(e.secret) {
            Ok(x) => x,
            Err(err) => { return SshError.Kex(cryptoWhy(err)); },
        };
        let pt = match crypto.P256PublicKey.decode(peer) {
            Ok(p) => p,
            Err(err) => { return SshError.Kex("bad P-256 point from the peer"); },
        };
        return match k.sharedSecret(pt) {
            Ok(s) => s,
            Err(err) => SshError.Kex(cryptoWhy(err)),
        };
    }
    if peer.len() != 32 { return SshError.Kex("the peer's X25519 key is {peer.len()} bytes, not 32"); }
    match crypto.x25519(e.secret, peer) {
        Ok(s) => s,
        Err(err) => SshError.Kex("the peer's X25519 key gives a zero secret"),
    }
}

// exchangeHash is H for the ECDH exchanges (RFC 5656 section 4, RFC 8731
// section 3).
fn exchangeHash(view str vc, view str vs, view List<u8> ic, view List<u8> is, view List<u8> ks, view List<u8> qc, view List<u8> qs, view List<u8> k) : List<u8> unsafe {
    var w = Writer.withCapacity(1024 + ic.len() + is.len() + ks.len());
    ref w.text(vc);
    ref w.text(vs);
    ref w.string(ic);
    ref w.string(is);
    ref w.string(ks);
    ref w.string(qc);
    ref w.string(qs);
    ref w.mpint(k);
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    ref h.updateRaw(w.rawData(), w.len());
    h.finish()
}

// deriveKey is RFC 4253 section 7.2's key for letter ('A' to 'F'),
// extended to need bytes.
fn deriveKey(view List<u8> k, view List<u8> h, int letter, view List<u8> sessionId, int need) : List<u8> {
    let km = mpintOf(k);
    var first = crypto.Hasher.new(crypto.Hash.Sha256);
    ref first.update(km);
    ref first.update(h);
    var l = List<u8>();
    ref l.push(u8.wrap(letter));
    ref first.update(l);
    ref first.update(sessionId);
    var out = first.finish();
    while out.len() < need {
        var more = crypto.Hasher.new(crypto.Hash.Sha256);
        ref more.update(km);
        ref more.update(h);
        ref more.update(out);
        ref out.append(more.finish());
    }
    out
}

// makeCiphers derives both directions' ciphers; the first is
// client-to-server.
fn makeCiphers(view Negotiated alg, view List<u8> k, view List<u8> h, view List<u8> sid) : (PacketCipher, PacketCipher) ! SshError {
    let c2s = cipherSpec(alg.encC2S);
    let s2c = cipherSpec(alg.encS2C);
    if c2s == null || s2c == null { return SshError.Kex("unsupported cipher"); }
    let mc = macSpec(alg.macC2S);
    let ms = macSpec(alg.macS2C);
    let mcLen = mc == null ? 0 : mc.keyLen;
    let msLen = ms == null ? 0 : ms.keyLen;
    let a = newCipher(alg.encC2S, alg.macC2S, deriveKey(k, h, 67, sid, c2s.keyLen), deriveKey(k, h, 65, sid, c2s.ivLen), deriveKey(k, h, 69, sid, mcLen))?;
    let b = newCipher(alg.encS2C, alg.macS2C, deriveKey(k, h, 68, sid, s2c.keyLen), deriveKey(k, h, 66, sid, s2c.ivLen), deriveKey(k, h, 70, sid, msLen))?;
    (a, b)
}

// hostKeyType is the key type a host key algorithm takes.
fn hostKeyType(view str alg) : str {
    if alg == ALG_RSA_SHA256 || alg == ALG_RSA_SHA512 { return ALG_RSA; }
    alg
}
