// AES-GCM (NIST SP 800-38D): AES in counter mode with a GHASH tag, the
// AEAD of TLS 1.3 and QUIC beside ChaCha20-Poly1305. GHASH multiplies in
// GF(2^128) with integer multiplications of bit-sparse words (BearSSL's
// ghash_ctmul64), so it too runs without tables; where the CPU has AES and
// carry-less multiply instructions both run on them (aeshw.bi).
//
//   let gcm = crypto.AesGcm.new(key)?;                  // 16, 24 or 32-byte key
//   let sealed = gcm.seal(nonce, plaintext, aad)?;       // 12-byte nonce, never reused
//   let plain = gcm.open(nonce, sealed, aad)?;           // CryptoError.Auth if tampered

// bmul64 is the low 64 bits of the carry-less product of x and y: each
// operand split into four words with bits 4 apart, so the integer
// products' carries land in bits that are masked off.
fn bmul64(u64 x, u64 y) : u64 {
    let x0 = x & 0x1111111111111111;
    let x1 = x & 0x2222222222222222;
    let x2 = x & 0x4444444444444444;
    let x3 = x & 0x8888888888888888;
    let y0 = y & 0x1111111111111111;
    let y1 = y & 0x2222222222222222;
    let y2 = y & 0x4444444444444444;
    let y3 = y & 0x8888888888888888;
    let z0 = (x0 * y0) ^ (x1 * y3) ^ (x2 * y2) ^ (x3 * y1);
    let z1 = (x0 * y1) ^ (x1 * y0) ^ (x2 * y3) ^ (x3 * y2);
    let z2 = (x0 * y2) ^ (x1 * y1) ^ (x2 * y0) ^ (x3 * y3);
    let z3 = (x0 * y3) ^ (x1 * y2) ^ (x2 * y1) ^ (x3 * y0);
    (z0 & 0x1111111111111111) | (z1 & 0x2222222222222222) | (z2 & 0x4444444444444444) | (z3 & 0x8888888888888888)
}

// rev64 reverses the bits of x.
fn rev64(u64 x) : u64 {
    var v = x;
    v = ((v & 0x5555555555555555) << 1) | ((v >> 1) & 0x5555555555555555);
    v = ((v & 0x3333333333333333) << 2) | ((v >> 2) & 0x3333333333333333);
    v = ((v & 0x0f0f0f0f0f0f0f0f) << 4) | ((v >> 4) & 0x0f0f0f0f0f0f0f0f);
    v = ((v & 0x00ff00ff00ff00ff) << 8) | ((v >> 8) & 0x00ff00ff00ff00ff);
    v = ((v & 0x0000ffff0000ffff) << 16) | ((v >> 16) & 0x0000ffff0000ffff);
    (v << 32) | (v >> 32)
}

// Ghash accumulates GHASH under a hash key H: y = (y ^ block) * H per
// 16-byte block. y1 and h1 are the high (first) halves.
struct Ghash {
    u64 y0;
    u64 y1;
    u64 h0;
    u64 h1;

    // blocks absorbs count 16-byte blocks at p.
    @noinline
    unsafe fn blocks(ref self, *u8 p, int count) {
        let h0 = self.h0;
        let h1 = self.h1;
        let h2 = h0 ^ h1;
        let h0r = rev64(h0);
        let h1r = rev64(h1);
        let h2r = h0r ^ h1r;
        var y0 = self.y0;
        var y1 = self.y1;
        var at = 0;
        var left = count;
        while left > 0 {
            y1 = y1 ^ be64(p, at);
            y0 = y0 ^ be64(p, at + 8);
            let y0r = rev64(y0);
            let y1r = rev64(y1);
            let y2 = y0 ^ y1;
            let y2r = y0r ^ y1r;
            let z0 = bmul64(y0, h0);
            let z1 = bmul64(y1, h1);
            var z2 = bmul64(y2, h2);
            var z0h = bmul64(y0r, h0r);
            var z1h = bmul64(y1r, h1r);
            var z2h = bmul64(y2r, h2r);
            z2 = z2 ^ z0 ^ z1;
            z2h = z2h ^ z0h ^ z1h;
            z0h = rev64(z0h) >> 1;
            z1h = rev64(z1h) >> 1;
            z2h = rev64(z2h) >> 1;
            var v0 = z0;
            var v1 = z0h ^ z2;
            var v2 = z1 ^ z2h;
            var v3 = z1h;
            v3 = (v3 << 1) | (v2 >> 63);
            v2 = (v2 << 1) | (v1 >> 63);
            v1 = (v1 << 1) | (v0 >> 63);
            v0 = v0 << 1;
            // reduce modulo x^128 + x^7 + x^2 + x + 1
            v2 = v2 ^ v0 ^ (v0 >> 1) ^ (v0 >> 2) ^ (v0 >> 7);
            v1 = v1 ^ (v0 << 63) ^ (v0 << 62) ^ (v0 << 57);
            v3 = v3 ^ v1 ^ (v1 >> 1) ^ (v1 >> 2) ^ (v1 >> 7);
            v2 = v2 ^ (v1 << 63) ^ (v1 << 62) ^ (v1 << 57);
            y0 = v2;
            y1 = v3;
            at += 16;
            left -= 1;
        }
        self.y0 = y0;
        self.y1 = y1;
    }

    // update absorbs n bytes at p, the last partial block padded with
    // zeros (GCM pads the associated data and the ciphertext separately).
    unsafe fn update(ref self, *u8 p, int n) {
        let whole = n >> 4;
        if whole > 0 { ref self.blocks(p, whole); }
        let rest = n & 15;
        if rest > 0 {
            var [16]u8 buf;
            let bp = mem.cast<u8>(mem.addr(buf));
            core.memset(bp, 0, 16);
            core.memcpy(bp, mem.offset(p, whole * 16), rest);
            ref self.blocks(bp, 1);
        }
    }
}

// AesGcm seals and opens messages under one AES key. Nonces are 12 bytes
// (other lengths, from 1 byte, are accepted as the standard allows) and
// must never repeat under one key; the tag is 16 bytes.
struct AesGcm {
    priv Aes aes;
    priv u64 h0;
    priv u64 h1;
    priv [16]u64 htab;  // H to H^4 for ghashHw (gcmHwTable)

    // new takes a 16, 24 or 32-byte key: AES-128-GCM, AES-192-GCM or
    // AES-256-GCM.
    fn new(view List<u8> key) : AesGcm ! CryptoError unsafe {
        let aes = Aes.new(key)?;
        var [64]u8 zero;
        let zp = mem.cast<u8>(mem.addr(zero));
        core.memset(zp, 0, 64);
        aes.encrypt4(zp, zp);
        let h0 = be64(zp, 8);
        let h1 = be64(zp, 0);
        var [16]u64 tab;
        gcmHwTable(h0, h1, mem.cast<u64>(mem.addr(tab)));
        AesGcm { aes: aes, h0: h0, h1: h1, htab: tab }
    }

    fn nonceSize(view self) : int { 12 }
    fn tagSize(view self) : int { AEAD_TAG }

    // seal encrypts plaintext and authenticates it with aad, returning the
    // ciphertext followed by the 16-byte tag.
    fn seal(view self, view List<u8> nonce, view List<u8> plaintext, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len < 1 { return CryptoError.Invalid("aes-gcm: empty nonce"); }
        let n = plaintext.len;
        let out = mem.alloc<u8>(n + AEAD_TAG);
        ref self.sealRaw(dataOf(nonce), nonce.len, dataOf(plaintext), n, dataOf(aad), aad.len, out);
        List<u8>.fromRaw(out, n + AEAD_TAG, n + AEAD_TAG)
    }

    // open checks and decrypts what seal returned, or returns
    // CryptoError.Auth.
    fn open(view self, view List<u8> nonce, view List<u8> sealed, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len < 1 { return CryptoError.Invalid("aes-gcm: empty nonce"); }
        if sealed.len < AEAD_TAG { return CryptoError.Auth; }
        let n = sealed.len - AEAD_TAG;
        let out = mem.alloc<u8>(max(n, 1));
        if !self.openRaw(dataOf(nonce), nonce.len, dataOf(sealed), sealed.len, dataOf(aad), aad.len, out) {
            mem.free(out);
            return CryptoError.Auth;
        }
        List<u8>.fromRaw(out, n, max(n, 1))
    }

    // sealRaw seals the n bytes at src with the nonceLen-byte nonce,
    // writing n + 16 bytes to dst (which may be src).
    unsafe fn sealRaw(view self, *u8 nonce, int nonceLen, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) {
        var [16]u8 j0;
        let jp = mem.cast<u8>(mem.addr(j0));
        ref self.counter0(nonce, nonceLen, jp);
        if aesHwOn() {
            aesCtrHw(mem.cast<u8>(mem.addr(self.aes.rk)), self.aes.rounds, jp, src, dst, n);
            ref self.tagHw(jp, aad, aadLen, dst, n, mem.offset(dst, n));
            return;
        }
        ref self.ctr(jp, src, dst, n);
        ref self.tag(jp, aad, aadLen, dst, n, mem.offset(dst, n));
    }

    // openRaw opens the n bytes at src (ciphertext and tag), writing
    // n - 16 bytes of plaintext to dst (which may be src) only when the
    // tag is right.
    unsafe fn openRaw(view self, *u8 nonce, int nonceLen, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) : bool {
        if n < AEAD_TAG { return false; }
        let m = n - AEAD_TAG;
        var [16]u8 j0;
        let jp = mem.cast<u8>(mem.addr(j0));
        ref self.counter0(nonce, nonceLen, jp);
        var [16]u8 t;
        let tp = mem.cast<u8>(mem.addr(t));
        let hw = aesHwOn();
        if hw { ref self.tagHw(jp, aad, aadLen, src, m, tp); } else { ref self.tag(jp, aad, aadLen, src, m, tp); }
        if !ctEqualRaw(tp, mem.offset(src, m), AEAD_TAG) { return false; }
        if hw { aesCtrHw(mem.cast<u8>(mem.addr(self.aes.rk)), self.aes.rounds, jp, src, dst, m); } else { ref self.ctr(jp, src, dst, m); }
        true
    }

    // counter0 writes the pre-counter block J0 for a nonce.
    priv unsafe fn counter0(view self, *u8 nonce, int nonceLen, *u8 j0) {
        if nonceLen == 12 {
            core.memcpy(j0, nonce, 12);
            putBe32(j0, 12, 1);
            return;
        }
        var g = Ghash { y0: 0, y1: 0, h0: self.h0, h1: self.h1 };
        ref g.update(nonce, nonceLen);
        var [16]u8 lens;
        let lp = mem.cast<u8>(mem.addr(lens));
        putBe64(lp, 0, 0);
        putBe64(lp, 8, u64(nonceLen) * 8);
        ref g.blocks(lp, 1);
        putBe64(j0, 0, g.y1);
        putBe64(j0, 8, g.y0);
    }

    // ctr xors n bytes of keystream, from counter inc32(J0) on, into src,
    // writing dst.
    priv unsafe fn ctr(view self, *u8 j0, *u8 src, *u8 dst, int n) {
        var [64]u8 ks;
        let kp = mem.cast<u8>(mem.addr(ks));
        var ctr = be32(j0, 12);
        var at = 0;
        while at < n {
            for b in 0..4 {
                core.memcpy(mem.offset(kp, b * 16), j0, 12);
                ctr += 1;
                putBe32(kp, b * 16 + 12, ctr);
            }
            self.aes.encrypt4(kp, kp);
            if n - at >= 64 {
                for i in 0..8 { putLe64(dst, at + i * 8, le64(src, at + i * 8) ^ le64(kp, i * 8)); }
                at += 64;
            } else {
                let rest = n - at;
                for i in 0..rest { dst[at + i] = src[at + i] ^ ks[i]; }
                at = n;
            }
        }
        wipe(kp, 64);
    }

    // tagHw is tag with the CPU's instructions (aeshw.bi).
    priv unsafe fn tagHw(view self, *u8 j0, *u8 aad, int aadLen, *u8 ct, int n, *u8 out) {
        let tab = mem.cast<u64>(mem.addr(self.htab));
        var [2]u64 y;
        let yp = mem.cast<u64>(mem.addr(y));
        yp[0] = 0;
        yp[1] = 0;
        ghashHwBytes(tab, yp, aad, aadLen);
        ghashHwBytes(tab, yp, ct, n);
        var [16]u8 lens;
        let lp = mem.cast<u8>(mem.addr(lens));
        putBe64(lp, 0, u64(aadLen) * 8);
        putBe64(lp, 8, u64(n) * 8);
        ghashHw(tab, yp, lp, 1);
        var [16]u8 ek;
        let ep = mem.cast<u8>(mem.addr(ek));
        aesEncryptHw(mem.cast<u8>(mem.addr(self.aes.rk)), self.aes.rounds, j0, ep, 1);
        putBe64(out, 0, yp[1] ^ be64(ep, 0));
        putBe64(out, 8, yp[0] ^ be64(ep, 8));
    }

    // tag computes GHASH(aad, ciphertext, lengths) xor E(J0) into out.
    priv unsafe fn tag(view self, *u8 j0, *u8 aad, int aadLen, *u8 ct, int n, *u8 out) {
        var g = Ghash { y0: 0, y1: 0, h0: self.h0, h1: self.h1 };
        ref g.update(aad, aadLen);
        ref g.update(ct, n);
        var [16]u8 lens;
        let lp = mem.cast<u8>(mem.addr(lens));
        putBe64(lp, 0, u64(aadLen) * 8);
        putBe64(lp, 8, u64(n) * 8);
        ref g.blocks(lp, 1);
        var [64]u8 ek;
        let ep = mem.cast<u8>(mem.addr(ek));
        core.memset(ep, 0, 64);
        core.memcpy(ep, j0, 16);
        self.aes.encrypt4(ep, ep);
        putBe64(out, 0, g.y1 ^ be64(ep, 0));
        putBe64(out, 8, g.y0 ^ be64(ep, 8));
    }
}

// gcmHwTable writes the GHASH key powers H, H^2, H^3 and H^4 (H = (h0,
// h1), Ghash's halves) for ghashHw at tab, each times x^-1 with its
// halves' xor (gcmHwShift): 16 words. The powers are Ghash's own
// multiplications.
fn gcmHwTable(u64 h0, u64 h1, *u64 tab) unsafe {
    var g = Ghash { y0: h0, y1: h1, h0: h0, h1: h1 };
    gcmHwShift(h0, h1, tab);
    var [16]u8 zero;
    let zp = mem.cast<u8>(mem.addr(zero));
    core.memset(zp, 0, 16);
    for i in 1..4 {
        // y = (y ^ 0) * H
        ref g.blocks(zp, 1);
        gcmHwShift(g.y0, g.y1, mem.offset(tab, i * 4));
    }
}

// ghashHwBytes absorbs n bytes at p into the GHASH state at y with
// ghashHw, the last partial block padded with zeros.
fn ghashHwBytes(*u64 tab, *u64 y, *u8 p, int n) unsafe {
    let whole = n >> 4;
    if whole > 0 { ghashHw(tab, y, p, whole); }
    let rest = n & 15;
    if rest > 0 {
        var [16]u8 buf;
        let bp = mem.cast<u8>(mem.addr(buf));
        core.memset(bp, 0, 16);
        core.memcpy(bp, mem.offset(p, whole * 16), rest);
        ghashHw(tab, y, bp, 1);
    }
}
