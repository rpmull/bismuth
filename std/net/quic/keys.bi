// Packet protection (RFC 9001 5): the keys of an encryption level from
// its TLS traffic secret, AEAD protection of a packet's payload with its
// header as associated data, header protection with AES or ChaCha20, the
// Initial secrets from the client's first destination connection ID, the
// Retry integrity tag and key updates.

const QUIC_V1 = 1;

// The levels (and packet number spaces): Initial, Handshake, 1-RTT.
const LEVEL_INITIAL = 0;
const LEVEL_HANDSHAKE = 1;
const LEVEL_APP = 2;

const TAG_LEN = 16;

// initialSalt is QUIC version 1's salt for the Initial secrets.
fn initialSalt() : List<u8> {
    [0x38, 0x76, 0x2c, 0xf7, 0xf5, 0x59, 0x34, 0xb3, 0x4d, 0x17, 0x9a, 0xe6, 0xa4, 0xc8, 0x0c, 0xad, 0xcc, 0xbb, 0x7f, 0x0a]
}

// Hp is a header protection key.
enum Hp {
    None,
    Aes(crypto.Aes a),
    ChaCha(List<u8> key),
}

// Keys protect packets in one direction at one level.
struct Keys {
    tls.Aead aead = .None;
    [12]u8 iv;
    Hp hp = .None;
    int suite = 0;
    List<u8> secret = List<u8>();   // kept for key updates (1-RTT)

    fn none() : Keys {
        var [12]u8 iv;
        Keys { iv: iv }
    }

    fn ready(view self) : bool { self.suite != 0 }
}

fn suiteOfId(int id) : tls.Suite { tls.suiteOf(id) ?? panic("quic: cipher suite 0x{id:x}") }

// packetKeys derives a level's keys from a TLS traffic secret: "quic key",
// "quic iv" and "quic hp" (RFC 9001 5.1).
fn packetKeys(int suiteId, view List<u8> secret) : Keys {
    let s = suiteOfId(suiteId);
    var k = aeadKeys(suiteId, secret);
    let hpKey = tls.hkdfExpandLabel(s.hash, secret, "quic hp", List<u8>(), s.keyLen());
    k.hp = s.aead == tls.AEAD_CHACHA20_POLY1305
        ? Hp.ChaCha(hpKey)
        : Hp.Aes(crypto.Aes.new(hpKey).expect("quic: hp key"));
    k
}

// aeadKeys derives the AEAD key and IV only (a key update keeps the
// header protection key).
fn aeadKeys(int suiteId, view List<u8> secret) : Keys {
    let s = suiteOfId(suiteId);
    let key = tls.hkdfExpandLabel(s.hash, secret, "quic key", List<u8>(), s.keyLen());
    let iv = tls.hkdfExpandLabel(s.hash, secret, "quic iv", List<u8>(), 12);
    var k = Keys.none();
    for i in 0..12 { k.iv[i] = iv[i]; }
    k.aead = s.aead == tls.AEAD_CHACHA20_POLY1305
        ? tls.Aead.ChaCha(crypto.ChaCha20Poly1305.new(key).expect("quic: chacha key"))
        : tls.Aead.Gcm(crypto.AesGcm.new(key).expect("quic: aes key"));
    k.suite = suiteId;
    k.secret = secret;
    k
}

// nextKeys are the keys after a key update ("quic ku", RFC 9001 6), with
// the same header protection key.
fn nextKeys(view Keys k) : Keys {
    let s = suiteOfId(k.suite);
    let secret = tls.hkdfExpandLabel(s.hash, k.secret, "quic ku", List<u8>(), s.hash.size());
    var n = aeadKeys(k.suite, secret);
    n.hp = k.hp;
    n
}

// initialSecrets are the client's and the server's Initial secrets for
// the client's first destination connection ID (RFC 9001 5.2).
fn initialSecrets(view List<u8> dcid) : (List<u8>, List<u8>) {
    let h = crypto.Hash.Sha256;
    let initial = crypto.hkdfExtract(h, dcid, initialSalt());
    let client = tls.hkdfExpandLabel(h, initial, "client in", List<u8>(), 32);
    let server = tls.hkdfExpandLabel(h, initial, "server in", List<u8>(), 32);
    (client, server)
}

// initialKeys are (client, server) Initial keys.
fn initialKeys(view List<u8> dcid) : (Keys, Keys) {
    let (c, s) = initialSecrets(dcid);
    (packetKeys(tls.TLS_AES_128_GCM_SHA256, c), packetKeys(tls.TLS_AES_128_GCM_SHA256, s))
}

impl Keys {
    // nonce writes the AEAD nonce of packet number pn: the IV xored with
    // pn, big-endian, in its last 8 bytes.
    unsafe fn nonce(view self, int pn, *u8 out) {
        for i in 0..12 { out[i] = self.iv[i]; }
        for i in 0..8 { out[4 + i] = out[4 + i] ^ u8.wrap(pn >> (56 - 8 * i)); }
    }

    // mask is header protection's 5-byte mask for the 16-byte sample.
    unsafe fn mask(view self, *u8 sample, *u8 out) {
        match self.hp {
            Aes(a) => {
                var [64]u8 blk;
                let bp = mem.cast<u8>(mem.addr(blk));
                core.memcpy(bp, sample, 16);
                a.encrypt4(bp, bp);
                for i in 0..5 { out[i] = bp[i]; }
            },
            ChaCha(key) => {
                let counter = u32(sample[0]) | (u32(sample[1]) << 8) | (u32(sample[2]) << 16) | (u32(sample[3]) << 24);
                for i in 0..5 { out[i] = 0; }
                crypto.chachaXorRaw(key.asSlice().data(), mem.offset(sample, 4), counter, out, out, 5);
            },
            None => { for i in 0..5 { out[i] = 0; } },
        }
    }

    // seal protects a packet in place: hdrLen bytes of header (ending in
    // the pnLen-byte packet number), then n bytes of payload followed by
    // room for the 16-byte tag. Header protection covers the first byte's
    // low bits (4 for a long header, 5 for a short one) and the packet
    // number.
    unsafe fn seal(view self, *u8 pkt, int hdrLen, int pnLen, int pn, int n) {
        var [12]u8 nb;
        let np = mem.cast<u8>(mem.addr(nb));
        self.nonce(pn, np);
        let body = mem.offset(pkt, hdrLen);
        match self.aead {
            Gcm(a) => a.sealRaw(np, 12, body, n, pkt, hdrLen, body),
            ChaCha(c) => c.sealRaw(np, body, n, pkt, hdrLen, body),
            None => {},
        }
        let pnOff = hdrLen - pnLen;
        var [5]u8 m;
        let mp = mem.cast<u8>(mem.addr(m));
        self.mask(mem.offset(pkt, pnOff + 4), mp);
        let long = (pkt[0] & 0x80) != 0;
        pkt[0] = pkt[0] ^ (mp[0] & (long ? 0x0f : 0x1f));
        for i in 0..pnLen { pkt[pnOff + i] = pkt[pnOff + i] ^ mp[1 + i]; }
    }

    // unprotectHeader removes header protection from the packet at pkt
    // (len bytes, the packet number at pnOff) in place and returns the
    // packet number's length, or 0 when the packet is too short.
    unsafe fn unprotectHeader(view self, *u8 pkt, int len, int pnOff) : int {
        if pnOff + 4 + 16 > len { return 0; }
        var [5]u8 m;
        let mp = mem.cast<u8>(mem.addr(m));
        self.mask(mem.offset(pkt, pnOff + 4), mp);
        let long = (pkt[0] & 0x80) != 0;
        pkt[0] = pkt[0] ^ (mp[0] & (long ? 0x0f : 0x1f));
        let pnLen = int(pkt[0] & 3) + 1;
        for i in 0..pnLen { pkt[pnOff + i] = pkt[pnOff + i] ^ mp[1 + i]; }
        pnLen
    }

    // open decrypts a payload in place: hdrLen bytes of (unprotected)
    // header, then n bytes of ciphertext and tag. False when it does not
    // authenticate.
    unsafe fn open(view self, *u8 pkt, int hdrLen, int pn, int n) : bool {
        if n < TAG_LEN { return false; }
        var [12]u8 nb;
        let np = mem.cast<u8>(mem.addr(nb));
        self.nonce(pn, np);
        let body = mem.offset(pkt, hdrLen);
        match self.aead {
            Gcm(a) => a.openRaw(np, 12, body, n, pkt, hdrLen, body),
            ChaCha(c) => c.openRaw(np, body, n, pkt, hdrLen, body),
            None => false,
        }
    }
}

// decodePn recovers a full packet number from its truncated form (RFC
// 9000 A.3), given the largest packet number received in the space.
fn decodePn(int largest, int truncated, int pnLen) : int {
    let expected = largest + 1;
    let win = 1 << (pnLen * 8);
    let hwin = win / 2;
    let mask = win - 1;
    let candidate = (expected & ~mask) | truncated;
    if candidate <= expected - hwin && candidate < (1 << 62) - win { return candidate + win; }
    if candidate > expected + hwin && candidate >= win { return candidate - win; }
    candidate
}

// pnLength is how many bytes to send packet number pn in, given the
// largest packet number the peer has acknowledged (-1 for none): enough
// for twice the unacknowledged range (RFC 9000 A.2).
fn pnLength(int pn, int largestAcked) : int {
    let unacked = largestAcked < 0 ? pn + 1 : pn - largestAcked;
    if unacked < 128 { return 1; }
    if unacked < 32768 { return 2; }
    if unacked < 8388608 { return 3; }
    4
}

// ---------------------------------------------------------------- Retry

fn retryKey() : List<u8> { [0xbe, 0x0c, 0x69, 0x0b, 0x9f, 0x66, 0x57, 0x5a, 0x1d, 0x76, 0x6b, 0x54, 0xe3, 0x68, 0xc8, 0x4e] }
fn retryNonce() : List<u8> { [0x46, 0x15, 0x99, 0xd3, 0x5d, 0x63, 0x2b, 0xf2, 0x23, 0x98, 0x25, 0xbb] }

// retryTag is a Retry packet's integrity tag (RFC 9001 5.8): AES-128-GCM
// over the Retry pseudo-packet, the original destination connection ID
// followed by the packet without its tag.
fn retryTag(view List<u8> odcid, *u8 pkt, int n) : List<u8> unsafe {
    var pseudo = tls.Buf.withCapacity(1 + odcid.len() + n);
    ref pseudo.vec8(odcid);
    ref pseudo.raw(pkt, n);
    let g = crypto.AesGcm.new(retryKey()).expect("quic: retry key");
    g.seal(retryNonce(), List<u8>(), pseudo.toList()).expect("quic: retry tag")
}
