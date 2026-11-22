// ChaCha20-Poly1305 (RFC 8439) and XChaCha20-Poly1305
// (draft-irtf-cfrg-xchacha): authenticated encryption with associated
// data. seal appends a 16-byte tag; open checks it in constant time
// before returning any plaintext.
//
//   let aead = crypto.ChaCha20Poly1305.new(key)?;           // 32-byte key
//   let sealed = aead.seal(nonce, plaintext, aad)?;          // 12-byte nonce, never reused
//   let plain = aead.open(nonce, sealed, aad)?;              // CryptoError.Auth if tampered
//
//   aead.sealInPlace(nonce, ref packet, aad)?;               // no allocation: the tag
//   aead.openInPlace(nonce, ref packet, aad)?;               // goes on the end and comes off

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

    // sealInPlace encrypts buf where it is and appends the 16-byte tag,
    // allocating nothing once buf has room for the tag.
    fn sealInPlace(view self, view List<u8> nonce, ref List<u8> buf, view List<u8> aad) : void ! CryptoError unsafe {
        if nonce.len != 12 { return CryptoError.Invalid("chacha20-poly1305: nonce is {nonce.len} bytes, not 12"); }
        let n = growForTag(ref buf);
        ref self.sealRaw(dataOf(nonce), dataOf(buf), n, dataOf(aad), aad.len, dataOf(buf));
    }

    // openInPlace checks and decrypts what sealInPlace made, where it is,
    // and drops the tag; on CryptoError.Auth buf is left as it was.
    fn openInPlace(view self, view List<u8> nonce, ref List<u8> buf, view List<u8> aad) : void ! CryptoError unsafe {
        if nonce.len != 12 { return CryptoError.Invalid("chacha20-poly1305: nonce is {nonce.len} bytes, not 12"); }
        if buf.len < AEAD_TAG || !self.openRaw(dataOf(nonce), dataOf(buf), buf.len, dataOf(aad), aad.len, dataOf(buf)) { return CryptoError.Auth; }
        ref buf.truncate(buf.len - AEAD_TAG);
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

    // sealInPlace and openInPlace are ChaCha20Poly1305's, with 24-byte
    // nonces.
    fn sealInPlace(view self, view List<u8> nonce, ref List<u8> buf, view List<u8> aad) : void ! CryptoError unsafe {
        if nonce.len != 24 { return CryptoError.Invalid("xchacha20-poly1305: nonce is {nonce.len} bytes, not 24"); }
        let n = growForTag(ref buf);
        ref self.sealRaw(dataOf(nonce), dataOf(buf), n, dataOf(aad), aad.len, dataOf(buf));
    }

    fn openInPlace(view self, view List<u8> nonce, ref List<u8> buf, view List<u8> aad) : void ! CryptoError unsafe {
        if nonce.len != 24 { return CryptoError.Invalid("xchacha20-poly1305: nonce is {nonce.len} bytes, not 24"); }
        if buf.len < AEAD_TAG || !self.openRaw(dataOf(nonce), dataOf(buf), buf.len, dataOf(aad), aad.len, dataOf(buf)) { return CryptoError.Auth; }
        ref buf.truncate(buf.len - AEAD_TAG);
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

// growForTag appends room for a tag to buf and returns its length
// before.
fn growForTag(ref List<u8> buf) : int {
    let n = buf.len;
    for i in 0..AEAD_TAG { ref buf.push(0); }
    n
}

// aeadMac computes RFC 8439's tag over aad and the n bytes of ciphertext
// at ct, with the one-time key from block 0, into tag.
fn aeadMac(*u8 key, *u8 nonce, *u8 aad, int aadLen, *u8 ct, int n, *u8 tag) unsafe {
    var [64]u8 block;
    let bp = mem.cast<u8>(mem.addr(block));
    core.memset(bp, 0, 64);
    chachaXorRaw(key, nonce, 0, bp, bp, 64);
    aeadMacWith(bp, aad, aadLen, ct, n, tag);
    wipe(bp, 64);
}

// aeadMacWith is aeadMac with the 32-byte one-time key at otk.
fn aeadMacWith(*u8 otk, *u8 aad, int aadLen, *u8 ct, int n, *u8 tag) unsafe {
    var m = Poly1305.newRaw(otk);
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

// aeadStart makes the first keystream for the key and nonce: the state
// goes to s and the keystream to the 512 bytes at ks, block 0 (the
// Poly1305 key) first. With SIMD registers it is blocks 0 to 3, from one
// chachaXor4 (0 to 7, from one chachaXor8, with chachaWide), and the
// data's first 192 (448) bytes of keystream follow the key's block (the
// number returned; 0 without); s's counter is past them.
fn aeadStart(*u8 key, *u8 nonce, *u32 s, *u8 ks) : int unsafe {
    chachaInit(s, key, 0, nonce);
    if core.simdNative() && chachaWide() {
        core.memset(ks, 0, 512);
        chachaXor8(s, 0, ks, ks, 1);
        s[12] = 8;
        return 448;
    }
    core.memset(ks, 0, 256);
    if core.simdNative() {
        chachaXor4(s, 0, ks, ks, 1);
        s[12] = 4;
        return 192;
    }
    chachaXorBlocks1(s, ks, ks, 1);
    0
}

// aeadCrypt xors the n bytes at src with the data keystream, writing dst
// (which may be src): the pre bytes aeadStart left at ks + 64, then the
// state's.
fn aeadCrypt(*u32 s, *u8 ks, int pre, *u8 src, *u8 dst, int n) unsafe {
    let first = min(n, pre);
    if first > 0 { xorBytes(src, mem.offset(ks, 64), dst, first); }
    if n > first { chachaXorState(s, mem.offset(src, first), mem.offset(dst, first), n - first); }
}

// aeadMacStart keys a Poly1305 with the one-time key at otk and absorbs
// the associated data, padded.
fn aeadMacStart(*u8 otk, *u8 aad, int aadLen) : Poly1305 unsafe {
    var m = Poly1305.newRaw(otk);
    ref m.updateRaw(aad, aadLen);
    ref m.padTo16();
    m
}

// aeadMacFinish pads the ciphertext's n bytes, absorbs the lengths and
// writes the tag.
fn aeadMacFinish(ref Poly1305 m, int aadLen, int n, *u8 tag) unsafe {
    ref m.padTo16();
    var [16]u8 lens;
    let lp = mem.cast<u8>(mem.addr(lens));
    putLe64(lp, 0, u64(aadLen));
    putLe64(lp, 8, u64(n));
    ref m.updateRaw(lp, 16);
    ref m.finishInto(tag);
}

// aeadStitch runs the middle of a message, from byte 192 (aeadStart's
// keystream covers the bytes before), through chachaPoly4: whole
// 256-byte chunks have their ChaCha20 and their Poly1305 interleaved,
// lag 1 when sealing (the MAC reads dst, a chunk behind) and 0 when
// opening (it reads src). m has absorbed everything before byte 192.
// It returns where the chunks end, the MAC caught up with them.
fn aeadStitch(*u32 s, ref Poly1305 m, *u8 src, *u8 dst, int n, int lag) : int unsafe {
    let groups = (n - 192) >> 8;
    if groups <= 0 { return 192; }
    var [5]u64 st;
    let sp = mem.cast<u64>(mem.addr(st));
    sp[0] = m.h0;
    sp[1] = m.h1;
    sp[2] = m.h2;
    sp[3] = m.r0;
    sp[4] = m.r1;
    chachaPoly4(s, s[12], mem.offset(src, 192), mem.offset(dst, 192), groups, sp, lag);
    s[12] += u32.wrap(groups * 4);
    m.h0 = sp[0];
    m.h1 = sp[1];
    m.h2 = sp[2];
    let end = 192 + groups * 256;
    if lag == 1 { ref m.updateRaw(mem.offset(dst, end - 256), 256); }
    end
}

// polyState and polySet move a Poly1305's accumulator and r to and from
// the five words chachaPoly8 takes.
fn polyState(view Poly1305 m, *u64 p) unsafe {
    p[0] = m.h0;
    p[1] = m.h1;
    p[2] = m.h2;
    p[3] = m.r0;
    p[4] = m.r1;
}

fn polySet(ref Poly1305 m, *u64 p) unsafe {
    m.h0 = p[0];
    m.h1 = p[1];
    m.h2 = p[2];
}

// aeadSeal8 seals with chachaWide's eight-block ChaCha20, after
// aeadStart's keystream for the first 448 bytes: then whole 512-byte
// groups, then what is left through a buffer. The MAC runs in the
// groups' rounds, behind the ciphertext (in group g, on the bytes before
// the group's own, which the groups before it wrote), and in the
// buffer's group on what it has not reached; only the last bytes' runs on
// its own.
fn aeadSeal8(*u32 sp, *u8 kp, ref Poly1305 m, *u8 src, int n, *u8 dst) unsafe {
    let first = min(n, 448);
    xorBytes(src, mem.offset(kp, 64), dst, first);
    var [5]u64 st;
    let stp = mem.cast<u64>(mem.addr(st));
    polyState(m, stp);
    var at = first;
    var macAt = 0;
    let groups = (n - at) >> 9;
    if groups > 0 {
        let ready = first >> 4;
        macAt = 16 * chachaPoly8(sp, sp[12], mem.offset(src, at), mem.offset(dst, at), groups, stp, dst, ready + 32 * groups, ready, 60);
        sp[12] += u32.wrap(groups * 8);
        at += groups * 512;
    }
    if n - at > 64 {
        var [64]u64 tb;
        let tp = mem.cast<u8>(mem.addr(tb));
        core.memset(tp, 0, 512);
        let mn = (at - macAt) >> 4;
        macAt += 16 * chachaPoly8(sp, sp[12], tp, tp, 1, stp, mem.offset(dst, macAt), mn, mn, mn);
        xorBytes(mem.offset(src, at), tp, mem.offset(dst, at), n - at);
        wipe(tp, 512);
    } else if n > at {
        chachaXorState(sp, mem.offset(src, at), mem.offset(dst, at), n - at);
    }
    polySet(ref m, stp);
    ref m.updateRaw(mem.offset(dst, macAt), n - macAt);
}

// aeadOpen8 is aeadSeal8's opening, which writes the tag it computes to
// tag and dst's plaintext only when the tag at src + n matches. The MAC
// reads the ciphertext, ahead of the groups that overwrite it: 60 blocks
// (960 bytes) a group, from byte 0, stays past the bytes each group's
// predecessors overwrote (from byte 448 on); the buffer's group takes the
// rest. The tag is checked before the first 448 bytes and the last are
// decrypted; a wrong one re-encrypts the groups (dst holds the ciphertext
// again, never unchecked plaintext).
fn aeadOpen8(*u32 sp, *u8 kp, ref Poly1305 m, *u8 src, int n, *u8 dst, int aadLen, *u8 tag) : bool unsafe {
    let first = min(n, 448);
    var [5]u64 st;
    let stp = mem.cast<u64>(mem.addr(st));
    polyState(m, stp);
    let all = n >> 4;
    var at = first;
    var macAt = 0;
    let groups = (n - at) >> 9;
    if groups > 0 {
        macAt = 16 * chachaPoly8(sp, sp[12], mem.offset(src, at), mem.offset(dst, at), groups, stp, src, all, all, 60);
        sp[12] += u32.wrap(groups * 8);
        at += groups * 512;
    }
    var [64]u64 tb;
    let tp = mem.cast<u8>(mem.addr(tb));
    let buffered = n - at > 64;
    if buffered {
        core.memset(tp, 0, 512);
        let mn = all - macAt / 16;
        macAt += 16 * chachaPoly8(sp, sp[12], tp, tp, 1, stp, mem.offset(src, macAt), mn, mn, mn);
    }
    polySet(ref m, stp);
    ref m.updateRaw(mem.offset(src, macAt), n - macAt);
    aeadMacFinish(ref m, aadLen, n, tag);
    let ok = ctEqualRaw(tag, mem.offset(src, n), AEAD_TAG);
    if ok {
        if buffered {
            xorBytes(mem.offset(src, at), tp, mem.offset(dst, at), n - at);
        } else if n > at {
            chachaXorState(sp, mem.offset(src, at), mem.offset(dst, at), n - at);
        }
        xorBytes(src, mem.offset(kp, 64), dst, first);
    } else if groups > 0 {
        sp[12] = 8;
        chachaXorState(sp, mem.offset(dst, 448), mem.offset(dst, 448), at - 448);
    }
    if buffered { wipe(tp, 512); }
    ok
}

fn aeadSeal(*u8 key, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) unsafe {
    var [16]u32 st;
    var [64]u64 ksb;
    let sp = mem.cast<u32>(mem.addr(st));
    let kp = mem.cast<u8>(mem.addr(ksb));
    let pre = aeadStart(key, nonce, sp, kp);
    var m = aeadMacStart(kp, aad, aadLen);
    if pre == 448 {
        aeadSeal8(sp, kp, ref m, src, n, dst);
        aeadMacFinish(ref m, aadLen, n, mem.offset(dst, n));
        wipe(kp, 512);
        wipe(mem.cast<u8>(sp), 64);
        return;
    }
    var at = 0;
    if pre > 0 && n >= 192 + 256 {
        // SIMD: the first 192 bytes from aeadStart's keystream, then the
        // stitched chunks, then the rest
        xorBytes(src, mem.offset(kp, 64), dst, 192);
        ref m.updateRaw(dst, 192);
        at = aeadStitch(sp, ref m, src, dst, n, 1);
        chachaXorState(sp, mem.offset(src, at), mem.offset(dst, at), n - at);
    } else {
        aeadCrypt(sp, kp, pre, src, dst, n);
    }
    ref m.updateRaw(mem.offset(dst, at), n - at);
    aeadMacFinish(ref m, aadLen, n, mem.offset(dst, n));
    wipe(kp, 256);
    wipe(mem.cast<u8>(sp), 64);
}

fn aeadOpen(*u8 key, *u8 nonce, *u8 src, int n, *u8 aad, int aadLen, *u8 dst) : bool unsafe {
    if n < AEAD_TAG { return false; }
    let m = n - AEAD_TAG;
    var [16]u32 st;
    var [64]u64 ksb;
    let sp = mem.cast<u32>(mem.addr(st));
    let kp = mem.cast<u8>(mem.addr(ksb));
    let pre = aeadStart(key, nonce, sp, kp);
    var mac = aeadMacStart(kp, aad, aadLen);
    var [16]u8 tag;
    let tp = mem.cast<u8>(mem.addr(tag));
    var ok = false;
    if pre == 448 {
        ok = aeadOpen8(sp, kp, ref mac, src, m, dst, aadLen, tp);
        wipe(kp, 512);
        wipe(mem.cast<u8>(sp), 64);
        return ok;
    }
    if pre > 0 && m >= 192 + 256 {
        // SIMD: the stitched chunks decrypt as their MAC runs; the tag is
        // checked before the rest decrypts, and a wrong one re-encrypts
        // the chunks (dst holds the ciphertext again, never unchecked
        // plaintext)
        ref mac.updateRaw(src, 192);
        let at = aeadStitch(sp, ref mac, src, dst, m, 0);
        ref mac.updateRaw(mem.offset(src, at), m - at);
        aeadMacFinish(ref mac, aadLen, m, tp);
        ok = ctEqualRaw(tp, mem.offset(src, m), AEAD_TAG);
        if ok {
            chachaXorState(sp, mem.offset(src, at), mem.offset(dst, at), m - at);
            xorBytes(src, mem.offset(kp, 64), dst, 192);
        } else {
            sp[12] = 4;
            chachaXorState(sp, mem.offset(dst, 192), mem.offset(dst, 192), at - 192);
        }
    } else {
        ref mac.updateRaw(src, m);
        aeadMacFinish(ref mac, aadLen, m, tp);
        ok = ctEqualRaw(tp, mem.offset(src, m), AEAD_TAG);
        if ok { aeadCrypt(sp, kp, pre, src, dst, m); }
    }
    wipe(kp, 256);
    wipe(mem.cast<u8>(sp), 64);
    ok
}
