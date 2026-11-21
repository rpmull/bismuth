// Packet protection, one PacketCipher per direction: none (before the
// first key exchange), chacha20-poly1305@openssh.com, aes128-gcm and
// aes256-gcm@openssh.com (RFC 5647 as OpenSSH does it), and aes128-ctr,
// aes192-ctr and aes256-ctr (RFC 4344) with HMAC-SHA2 (RFC 6668) or
// HMAC-SHA1, in the encrypt-and-MAC order of RFC 4253 or OpenSSH's
// encrypt-then-MAC (-etm@openssh.com).
//
// chacha20-poly1305@openssh.com (OpenSSH's PROTOCOL.chacha20poly1305) has
// a 64-byte key: K_2 (the first 32 bytes) encrypts the payload from block
// counter 1 and gives the Poly1305 key from block 0; K_1 encrypts the
// 4-byte length. The nonce is the packet's sequence number, so std.crypto's
// RFC 8439 ChaCha20 runs it with the 12-byte nonce 0 || seq (big-endian).

const CIPHER_NONE = 0;
const CIPHER_CHACHA = 1;
const CIPHER_GCM = 2;
const CIPHER_CTR = 3;

const MAC_NONE = 0;
const MAC_SHA256 = 1;
const MAC_SHA512 = 2;
const MAC_SHA1 = 3;

// CipherSpec says what a cipher name needs from the key exchange.
struct CipherSpec {
    int kind;
    int keyLen;
    int ivLen;
    int block;
    bool aead;
}

fn cipherSpec(view str name) : CipherSpec? {
    if name == "chacha20-poly1305@openssh.com" { return CipherSpec { kind: CIPHER_CHACHA, keyLen: 64, ivLen: 0, block: 8, aead: true }; }
    if name == "aes128-gcm@openssh.com" { return CipherSpec { kind: CIPHER_GCM, keyLen: 16, ivLen: 12, block: 16, aead: true }; }
    if name == "aes256-gcm@openssh.com" { return CipherSpec { kind: CIPHER_GCM, keyLen: 32, ivLen: 12, block: 16, aead: true }; }
    if name == "aes128-ctr" { return CipherSpec { kind: CIPHER_CTR, keyLen: 16, ivLen: 16, block: 16, aead: false }; }
    if name == "aes192-ctr" { return CipherSpec { kind: CIPHER_CTR, keyLen: 24, ivLen: 16, block: 16, aead: false }; }
    if name == "aes256-ctr" { return CipherSpec { kind: CIPHER_CTR, keyLen: 32, ivLen: 16, block: 16, aead: false }; }
    null
}

// MacSpec is a MAC name's hash, key and tag length, and whether it is
// encrypt-then-MAC.
struct MacSpec {
    int kind;
    int keyLen;
    int len;
    bool etm;
}

fn macSpec(view str name) : MacSpec? {
    if name == "hmac-sha2-256" { return MacSpec { kind: MAC_SHA256, keyLen: 32, len: 32, etm: false }; }
    if name == "hmac-sha2-512" { return MacSpec { kind: MAC_SHA512, keyLen: 64, len: 64, etm: false }; }
    if name == "hmac-sha2-256-etm@openssh.com" { return MacSpec { kind: MAC_SHA256, keyLen: 32, len: 32, etm: true }; }
    if name == "hmac-sha2-512-etm@openssh.com" { return MacSpec { kind: MAC_SHA512, keyLen: 64, len: 64, etm: true }; }
    if name == "hmac-sha1" { return MacSpec { kind: MAC_SHA1, keyLen: 20, len: 20, etm: false }; }
    if name == "hmac-sha1-etm@openssh.com" { return MacSpec { kind: MAC_SHA1, keyLen: 20, len: 20, etm: true }; }
    null
}

fn macHash(int kind) : crypto.Hash {
    if kind == MAC_SHA512 { return crypto.Hash.Sha512; }
    if kind == MAC_SHA1 { return crypto.Hash.Sha1; }
    crypto.Hash.Sha256
}

// PacketCipher protects the packets of one direction.
struct PacketCipher {
    int kind;
    int block;       // the padding aligns to this
    int tagLen;      // AEAD tag or MAC bytes after each packet
    bool lenClear;   // the length is outside the alignment (AEAD and EtM)
    priv [64]u8 key;     // chacha: K_2 then K_1
    priv [16]u8 iv;      // gcm: 4 fixed bytes and an 8-byte counter; ctr: the counter block
    priv [64]u8 ks;      // ctr: keystream not used yet
    priv int ksPos;
    priv crypto.Aes aes;
    priv crypto.AesGcm gcm;
    priv int mac;
    priv bool etm;
    priv crypto.Hmac hmac;  // keyed; each packet works on a copy
}

fn zeroKey(int n) : List<u8> {
    var k = List<u8>.withCapacity(n);
    for i in 0..n { ref k.push(0); }
    k
}

// noCipher is the cipher before the first key exchange.
fn noCipher() : PacketCipher unsafe {
    var [64]u8 z;
    var [16]u8 iv;
    let zk = zeroKey(16);
    PacketCipher {
        kind: CIPHER_NONE, block: 8, tagLen: 0, lenClear: false, key: z, iv: iv, ks: z, ksPos: 64,
        aes: crypto.Aes.newRaw(dataOf(zk), 16), gcm: crypto.AesGcm.new(zk).expect("aes-gcm"),
        mac: MAC_NONE, etm: false, hmac: crypto.Hmac.new(crypto.Hash.Sha256, zk),
    }
}

// newCipher makes a direction's cipher from its negotiated names and the
// key, IV and MAC key the exchange derived.
fn newCipher(view str cipher, view str macName, view List<u8> key, view List<u8> iv, view List<u8> macKey) : PacketCipher ! SshError unsafe {
    let spec = cipherSpec(cipher);
    if spec == null { return SshError.Kex("unsupported cipher {cipher}"); }
    var c = noCipher();
    c.kind = spec.kind;
    c.block = spec.block;
    if key.len() < spec.keyLen || iv.len() < spec.ivLen { return SshError.Kex("short key material for {cipher}"); }
    if spec.kind == CIPHER_CHACHA {
        core.memcpy(mem.cast<u8>(mem.addr(c.key)), dataOf(key), 64);
        c.tagLen = 16;
        c.lenClear = true;
        return c;
    }
    if spec.kind == CIPHER_GCM {
        c.gcm = crypto.AesGcm.new(key.asSlice().sub(0, spec.keyLen).toList()).expect("aes-gcm key");
        core.memcpy(mem.cast<u8>(mem.addr(c.iv)), dataOf(iv), 12);
        c.tagLen = 16;
        c.lenClear = true;
        return c;
    }
    c.aes = crypto.Aes.newRaw(dataOf(key), spec.keyLen);
    core.memcpy(mem.cast<u8>(mem.addr(c.iv)), dataOf(iv), 16);
    c.ksPos = 64;
    let ms = macSpec(macName);
    if ms == null { return SshError.Kex("unsupported MAC {macName}"); }
    if macKey.len() < ms.keyLen { return SshError.Kex("short MAC key for {macName}"); }
    c.mac = ms.kind;
    c.etm = ms.etm;
    c.tagLen = ms.len;
    c.lenClear = ms.etm;
    c.hmac = crypto.Hmac.newRaw(macHash(ms.kind), dataOf(macKey), ms.keyLen);
    c
}

impl PacketCipher {
    // firstLen is how many bytes must be read to learn a packet's length.
    fn firstLen(view self) : int { self.kind == CIPHER_CTR && !self.etm ? 16 : 4 }

    // packetLength reads the length from the firstLen() bytes at p. For
    // CTR without EtM this decrypts that first block in place.
    unsafe fn packetLength(ref self, int seq, *u8 p) : int {
        if self.kind == CIPHER_CHACHA {
            var [4]u8 l;
            let lp = mem.cast<u8>(mem.addr(l));
            var [12]u8 nonce;
            let np = mem.cast<u8>(mem.addr(nonce));
            seqNonce(np, seq);
            crypto.chachaXorRaw(mem.offset(mem.cast<u8>(mem.addr(self.key)), 32), np, 0, p, lp, 4);
            return be32At(lp);
        }
        if self.kind == CIPHER_CTR && !self.etm { ref self.ctrXor(p, 16); }
        be32At(p)
    }

    // open checks and decrypts a packet in place: total bytes at p, the
    // 4-byte length first and the tag or MAC last. For CTR without EtM
    // the first 16 bytes were decrypted by packetLength.
    unsafe fn open(ref self, int seq, *u8 p, int total) : bool {
        let body = total - self.tagLen;
        if self.kind == CIPHER_NONE { return true; }
        if self.kind == CIPHER_CHACHA {
            var [12]u8 nonce;
            let np = mem.cast<u8>(mem.addr(nonce));
            seqNonce(np, seq);
            let k2 = mem.cast<u8>(mem.addr(self.key));
            var [16]u8 tag;
            let tp = mem.cast<u8>(mem.addr(tag));
            chachaPolyTag(k2, np, p, body, tp);
            if !crypto.ctEqualRaw(tp, mem.offset(p, body), 16) { return false; }
            crypto.chachaXorRaw(k2, np, 1, mem.offset(p, 4), mem.offset(p, 4), body - 4);
            return true;
        }
        if self.kind == CIPHER_GCM {
            let ivp = mem.cast<u8>(mem.addr(self.iv));
            let ok = self.gcm.openRaw(ivp, 12, mem.offset(p, 4), total - 4, p, 4, mem.offset(p, 4));
            gcmNext(ivp);
            return ok;
        }
        // CTR with a MAC
        var [64]u8 mac;
        let mp = mem.cast<u8>(mem.addr(mac));
        if self.etm {
            ref self.macInto(seq, p, body, mp);
            if !crypto.ctEqualRaw(mp, mem.offset(p, body), self.tagLen) { return false; }
            ref self.ctrXor(mem.offset(p, 4), body - 4);
            return true;
        }
        ref self.ctrXor(mem.offset(p, 16), body - 16);
        ref self.macInto(seq, p, body, mp);
        crypto.ctEqualRaw(mp, mem.offset(p, body), self.tagLen)
    }

    // seal encrypts the n-byte packet at p in place (length first) and
    // writes the tag or MAC after it: there must be room for tagLen more.
    unsafe fn seal(ref self, int seq, *u8 p, int n) {
        if self.kind == CIPHER_NONE { return; }
        if self.kind == CIPHER_CHACHA {
            var [12]u8 nonce;
            let np = mem.cast<u8>(mem.addr(nonce));
            seqNonce(np, seq);
            let k2 = mem.cast<u8>(mem.addr(self.key));
            crypto.chachaXorRaw(mem.offset(k2, 32), np, 0, p, p, 4);
            crypto.chachaXorRaw(k2, np, 1, mem.offset(p, 4), mem.offset(p, 4), n - 4);
            chachaPolyTag(k2, np, p, n, mem.offset(p, n));
            return;
        }
        if self.kind == CIPHER_GCM {
            let ivp = mem.cast<u8>(mem.addr(self.iv));
            self.gcm.sealRaw(ivp, 12, mem.offset(p, 4), n - 4, p, 4, mem.offset(p, 4));
            gcmNext(ivp);
            return;
        }
        if self.etm {
            ref self.ctrXor(mem.offset(p, 4), n - 4);
            ref self.macInto(seq, p, n, mem.offset(p, n));
            return;
        }
        ref self.macInto(seq, p, n, mem.offset(p, n));
        ref self.ctrXor(p, n);
    }

    // macInto writes HMAC(seq || the n bytes at p) to out.
    priv unsafe fn macInto(view self, int seq, *u8 p, int n, *u8 out) {
        var m = self.hmac;
        var [4]u8 s;
        let sp = mem.cast<u8>(mem.addr(s));
        putBe32(sp, seq);
        ref m.updateRaw(sp, 4);
        ref m.updateRaw(p, n);
        ref m.finishInto(out);
    }

    // ctrXor xors n bytes of AES-CTR keystream into p, continuing the
    // stream.
    priv unsafe fn ctrXor(ref self, *u8 p, int n) {
        let ks = mem.cast<u8>(mem.addr(self.ks));
        var at = 0;
        while at < n {
            if self.ksPos == 64 {
                ref self.refill();
                if n - at >= 64 {
                    // whole blocks straight from the fresh keystream
                    let q = mem.cast<u64>(mem.offset(p, at));
                    let k = mem.cast<u64>(ks);
                    for i in 0..8 { q[i] = q[i] ^ k[i]; }
                    at += 64;
                    continue;
                }
                self.ksPos = 0;
            }
            p[at] = p[at] ^ ks[self.ksPos];
            self.ksPos += 1;
            at += 1;
        }
    }

    // refill makes the next 64 bytes of keystream (four counter blocks)
    // and leaves ksPos at 64 for the caller to use whole or reset.
    priv unsafe fn refill(ref self) {
        let ks = mem.cast<u8>(mem.addr(self.ks));
        let ivp = mem.cast<u8>(mem.addr(self.iv));
        for b in 0..4 {
            core.memcpy(mem.offset(ks, b * 16), ivp, 16);
            var i = 15;
            while i >= 0 {
                ivp[i] = ivp[i] + 1;
                if ivp[i] != 0 { break; }
                i -= 1;
            }
        }
        self.aes.encrypt4(ks, ks);
    }
}

// seqNonce writes the 12-byte RFC 8439 nonce for OpenSSH's 64-bit one:
// four zero bytes, then the sequence number as a big-endian u64.
fn seqNonce(*u8 n, int seq) unsafe {
    core.memset(n, 0, 8);
    putBe32(mem.offset(n, 8), seq);
}

// chachaPolyTag computes the Poly1305 tag of the n bytes at p under the
// key from K_2's block 0.
fn chachaPolyTag(*u8 k2, *u8 nonce, *u8 p, int n, *u8 out) unsafe {
    var [64]u8 block;
    let bp = mem.cast<u8>(mem.addr(block));
    core.memset(bp, 0, 64);
    crypto.chachaXorRaw(k2, nonce, 0, bp, bp, 32);
    var m = crypto.Poly1305.newRaw(bp);
    core.memset(bp, 0, 64);
    ref m.updateRaw(p, n);
    ref m.finishInto(out);
}

// gcmNext advances the invocation counter, the IV's last 8 bytes.
fn gcmNext(*u8 iv) unsafe {
    var i = 11;
    while i >= 4 {
        iv[i] = iv[i] + 1;
        if iv[i] != 0 { return; }
        i -= 1;
    }
}
