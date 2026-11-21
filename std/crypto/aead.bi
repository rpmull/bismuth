// ChaCha20-Poly1305 (RFC 8439) and XChaCha20-Poly1305
// (draft-irtf-cfrg-xchacha): authenticated encryption with associated
// data. seal appends a 16-byte tag; open checks it in constant time
// before returning any plaintext.
//
//   let aead = crypto.ChaCha20Poly1305.new(key)?;           // 32-byte key
//   let sealed = aead.seal(nonce, plaintext, aad)?;          // 12-byte nonce, never reused
//   let plain = aead.open(nonce, sealed, aad)?;              // CryptoError.Auth if tampered

const AEAD_TAG = 16;

// ChaCha20Poly1305 seals and opens messages under one 32-byte key with
// 12-byte nonces. A nonce must never be used twice with the same key;
// random nonces are safe only for a modest number of messages, so prefer
// a counter, or XChaCha20Poly1305 for random ones.
struct ChaCha20Poly1305 {
    priv [32]u8 key;

    fn new(view List<u8> key) : ChaCha20Poly1305 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("chacha20-poly1305: key is {key.len} bytes, not 32"); }
        var [32]u8 k;
        core.memcpy(mem.cast<u8>(mem.addr(k)), dataOf(key), 32);
        ChaCha20Poly1305 { key: k }
    }

    fn nonceSize(view self) : int { 12 }
    fn tagSize(view self) : int { AEAD_TAG }

    // seal encrypts plaintext and authenticates it with aad, returning the
    // ciphertext followed by the 16-byte tag.
    fn seal(view self, view List<u8> nonce, view List<u8> plaintext, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len != 12 { return CryptoError.Invalid("chacha20-poly1305: nonce is {nonce.len} bytes, not 12"); }
        let n = plaintext.len;
        let out = mem.alloc<u8>(n + AEAD_TAG);
        ref self.sealRaw(dataOf(nonce), dataOf(plaintext), n, dataOf(aad), aad.len, out);
        List<u8>.fromRaw(out, n + AEAD_TAG, n + AEAD_TAG)
    }

    // open checks and decrypts what seal returned, or returns
    // CryptoError.Auth.
    fn open(view self, view List<u8> nonce, view List<u8> sealed, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len != 12 { return CryptoError.Invalid("chacha20-poly1305: nonce is {nonce.len} bytes, not 12"); }
        if sealed.len < AEAD_TAG { return CryptoError.Auth; }
        let n = sealed.len - AEAD_TAG;
        let out = mem.alloc<u8>(max(n, 1));
        if !self.openRaw(dataOf(nonce), dataOf(sealed), sealed.len, dataOf(aad), aad.len, out) {
            mem.free(out);
            return CryptoError.Auth;
        }
        List<u8>.fromRaw(out, n, max(n, 1))
    }

    // sealRaw seals the n bytes at src with the 12-byte nonce at nonce,
    // writing n + 16 bytes to dst (which may be src).
    unsafe fn sealRaw(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) {
        aeadSeal(mem.cast<u8>(mem.addr(self.key)), nonce, src, n, aad, aadLen, dst);
    }

    // openRaw opens the n bytes at src (ciphertext and tag), writing
    // n - 16 bytes of plaintext to dst (which may be src) only when the
    // tag is right.
    unsafe fn openRaw(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) : bool {
        aeadOpen(mem.cast<u8>(mem.addr(self.key)), nonce, src, n, aad, aadLen, dst)
    }
}

// XChaCha20Poly1305 is ChaCha20Poly1305 with 24-byte nonces, long enough
// to choose at random for every message.
struct XChaCha20Poly1305 {
    priv [32]u8 key;

    fn new(view List<u8> key) : XChaCha20Poly1305 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("xchacha20-poly1305: key is {key.len} bytes, not 32"); }
        var [32]u8 k;
        core.memcpy(mem.cast<u8>(mem.addr(k)), dataOf(key), 32);
        XChaCha20Poly1305 { key: k }
    }

    fn nonceSize(view self) : int { 24 }
    fn tagSize(view self) : int { AEAD_TAG }

    fn seal(view self, view List<u8> nonce, view List<u8> plaintext, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len != 24 { return CryptoError.Invalid("xchacha20-poly1305: nonce is {nonce.len} bytes, not 24"); }
        let n = plaintext.len;
        let out = mem.alloc<u8>(n + AEAD_TAG);
        ref self.sealRaw(dataOf(nonce), dataOf(plaintext), n, dataOf(aad), aad.len, out);
        List<u8>.fromRaw(out, n + AEAD_TAG, n + AEAD_TAG)
    }

    fn open(view self, view List<u8> nonce, view List<u8> sealed, view List<u8> aad) : List<u8> ! CryptoError unsafe {
        if nonce.len != 24 { return CryptoError.Invalid("xchacha20-poly1305: nonce is {nonce.len} bytes, not 24"); }
        if sealed.len < AEAD_TAG { return CryptoError.Auth; }
        let n = sealed.len - AEAD_TAG;
        let out = mem.alloc<u8>(max(n, 1));
        if !self.openRaw(dataOf(nonce), dataOf(sealed), sealed.len, dataOf(aad), aad.len, out) {
            mem.free(out);
            return CryptoError.Auth;
        }
        List<u8>.fromRaw(out, n, max(n, 1))
    }

    unsafe fn sealRaw(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) {
        var [32]u8 sub;
        var [12]u8 n12;
        let sp = mem.cast<u8>(mem.addr(sub));
        let np = mem.cast<u8>(mem.addr(n12));
        xchachaSubkey(mem.cast<u8>(mem.addr(self.key)), nonce, sp, np);
        aeadSeal(sp, np, src, n, aad, aadLen, dst);
        wipe(sp, 32);
    }

    unsafe fn openRaw(view self, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) : bool {
        var [32]u8 sub;
        var [12]u8 n12;
        let sp = mem.cast<u8>(mem.addr(sub));
        let np = mem.cast<u8>(mem.addr(n12));
        xchachaSubkey(mem.cast<u8>(mem.addr(self.key)), nonce, sp, np);
        let ok = aeadOpen(sp, np, src, n, aad, aadLen, dst);
        wipe(sp, 32);
        ok
    }
}

// xchachaSubkey turns a key and a 24-byte nonce into the ChaCha20 key and
// 12-byte nonce XChaCha20 runs on.
fn xchachaSubkey(*u8 key, *u8 nonce, *u8 sub, *u8 n12) unsafe {
    hchachaRaw(key, nonce, sub);
    core.memset(n12, 0, 4);
    core.memcpy(mem.offset(n12, 4), mem.offset(nonce, 16), 8);
}

// aeadMac computes RFC 8439's tag over aad and the n bytes of ciphertext
// at ct, with the one-time key from block 0, into tag.
fn aeadMac(*u8 key, *u8 nonce, *u8 aad, int aadLen, *u8 ct, int n, *u8 tag) unsafe {
    var [64]u8 block;
    let bp = mem.cast<u8>(mem.addr(block));
    core.memset(bp, 0, 64);
    chachaXorRaw(key, nonce, 0, bp, bp, 64);
    var m = Poly1305.newRaw(bp);
    wipe(bp, 64);
    ref m.updateRaw(aad, aadLen);
    ref m.padTo16();
    ref m.updateRaw(ct, n);
    ref m.padTo16();
    var [16]u8 lens;
    let lp = mem.cast<u8>(mem.addr(lens));
    putLe64(lp, 0, u64(aadLen));
    putLe64(lp, 8, u64(n));
    ref m.updateRaw(lp, 16);
    ref m.finishInto(tag);
}

fn aeadSeal(*u8 key, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) unsafe {
    chachaXorRaw(key, nonce, 1, src, dst, n);
    aeadMac(key, nonce, aad, aadLen, dst, n, mem.offset(dst, n));
}

fn aeadOpen(*u8 key, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) : bool unsafe {
    if n < AEAD_TAG { return false; }
    let m = n - AEAD_TAG;
    var [16]u8 tag;
    let tp = mem.cast<u8>(mem.addr(tag));
    aeadMac(key, nonce, aad, aadLen, src, m, tp);
    if !ctEqualRaw(tp, mem.offset(src, m), AEAD_TAG) { return false; }
    chachaXorRaw(key, nonce, 1, src, dst, m);
    true
}
