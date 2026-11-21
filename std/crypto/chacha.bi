// ChaCha20 (RFC 8439), HChaCha20 and XChaCha20 (draft-irtf-cfrg-xchacha),
// the stream cipher under ChaCha20-Poly1305. Add, rotate and xor only, so
// it runs in constant time with no tables.
//
//   let ct = crypto.chacha20(key, nonce, 1, plaintext)?;   // 32-byte key, 12-byte nonce
//   let pt = crypto.chacha20(key, nonce, 1, ct)?;          // the same call decrypts

// chachaRounds runs ChaCha's 20 rounds over the 16 words at s, in place,
// without the final addition of the input.
@noinline
fn chachaRounds(*u32 s) unsafe {
    var x0 = s[0];
    var x1 = s[1];
    var x2 = s[2];
    var x3 = s[3];
    var x4 = s[4];
    var x5 = s[5];
    var x6 = s[6];
    var x7 = s[7];
    var x8 = s[8];
    var x9 = s[9];
    var x10 = s[10];
    var x11 = s[11];
    var x12 = s[12];
    var x13 = s[13];
    var x14 = s[14];
    var x15 = s[15];
    var i = 0;
    while i < 10 {
        x0 += x4;
        x12 = x12 ^ x0;
        x12 = (x12 << 16) | (x12 >> 16);
        x8 += x12;
        x4 = x4 ^ x8;
        x4 = (x4 << 12) | (x4 >> 20);
        x0 += x4;
        x12 = x12 ^ x0;
        x12 = (x12 << 8) | (x12 >> 24);
        x8 += x12;
        x4 = x4 ^ x8;
        x4 = (x4 << 7) | (x4 >> 25);
        x1 += x5;
        x13 = x13 ^ x1;
        x13 = (x13 << 16) | (x13 >> 16);
        x9 += x13;
        x5 = x5 ^ x9;
        x5 = (x5 << 12) | (x5 >> 20);
        x1 += x5;
        x13 = x13 ^ x1;
        x13 = (x13 << 8) | (x13 >> 24);
        x9 += x13;
        x5 = x5 ^ x9;
        x5 = (x5 << 7) | (x5 >> 25);
        x2 += x6;
        x14 = x14 ^ x2;
        x14 = (x14 << 16) | (x14 >> 16);
        x10 += x14;
        x6 = x6 ^ x10;
        x6 = (x6 << 12) | (x6 >> 20);
        x2 += x6;
        x14 = x14 ^ x2;
        x14 = (x14 << 8) | (x14 >> 24);
        x10 += x14;
        x6 = x6 ^ x10;
        x6 = (x6 << 7) | (x6 >> 25);
        x3 += x7;
        x15 = x15 ^ x3;
        x15 = (x15 << 16) | (x15 >> 16);
        x11 += x15;
        x7 = x7 ^ x11;
        x7 = (x7 << 12) | (x7 >> 20);
        x3 += x7;
        x15 = x15 ^ x3;
        x15 = (x15 << 8) | (x15 >> 24);
        x11 += x15;
        x7 = x7 ^ x11;
        x7 = (x7 << 7) | (x7 >> 25);
        x0 += x5;
        x15 = x15 ^ x0;
        x15 = (x15 << 16) | (x15 >> 16);
        x10 += x15;
        x5 = x5 ^ x10;
        x5 = (x5 << 12) | (x5 >> 20);
        x0 += x5;
        x15 = x15 ^ x0;
        x15 = (x15 << 8) | (x15 >> 24);
        x10 += x15;
        x5 = x5 ^ x10;
        x5 = (x5 << 7) | (x5 >> 25);
        x1 += x6;
        x12 = x12 ^ x1;
        x12 = (x12 << 16) | (x12 >> 16);
        x11 += x12;
        x6 = x6 ^ x11;
        x6 = (x6 << 12) | (x6 >> 20);
        x1 += x6;
        x12 = x12 ^ x1;
        x12 = (x12 << 8) | (x12 >> 24);
        x11 += x12;
        x6 = x6 ^ x11;
        x6 = (x6 << 7) | (x6 >> 25);
        x2 += x7;
        x13 = x13 ^ x2;
        x13 = (x13 << 16) | (x13 >> 16);
        x8 += x13;
        x7 = x7 ^ x8;
        x7 = (x7 << 12) | (x7 >> 20);
        x2 += x7;
        x13 = x13 ^ x2;
        x13 = (x13 << 8) | (x13 >> 24);
        x8 += x13;
        x7 = x7 ^ x8;
        x7 = (x7 << 7) | (x7 >> 25);
        x3 += x4;
        x14 = x14 ^ x3;
        x14 = (x14 << 16) | (x14 >> 16);
        x9 += x14;
        x4 = x4 ^ x9;
        x4 = (x4 << 12) | (x4 >> 20);
        x3 += x4;
        x14 = x14 ^ x3;
        x14 = (x14 << 8) | (x14 >> 24);
        x9 += x14;
        x4 = x4 ^ x9;
        x4 = (x4 << 7) | (x4 >> 25);
        i += 1;
    }
    s[0] = x0;
    s[1] = x1;
    s[2] = x2;
    s[3] = x3;
    s[4] = x4;
    s[5] = x5;
    s[6] = x6;
    s[7] = x7;
    s[8] = x8;
    s[9] = x9;
    s[10] = x10;
    s[11] = x11;
    s[12] = x12;
    s[13] = x13;
    s[14] = x14;
    s[15] = x15;
}

// chachaInit fills the 16 words at s: the constants, the 8 key words at
// key, the block counter and the 3 nonce words at nonce.
fn chachaInit(*u32 s, *u8 key, u32 counter, *u8 nonce) unsafe {
    s[0] = 0x61707865;
    s[1] = 0x3320646e;
    s[2] = 0x79622d32;
    s[3] = 0x6b206574;
    for i in 0..8 { s[4 + i] = le32(key, i * 4); }
    s[12] = counter;
    s[13] = le32(nonce, 0);
    s[14] = le32(nonce, 4);
    s[15] = le32(nonce, 8);
}

// chachaBlock writes the keystream block for the state at s to the 16
// words at w, and advances s's counter.
fn chachaBlock(*u32 s, *u32 w) unsafe {
    core.memcpy(mem.cast<u8>(w), mem.cast<u8>(s), 64);
    chachaRounds(w);
    for j in 0..16 { w[j] += s[j]; }
    s[12] += 1;
}

// chachaXorBlocks xors count whole 64-byte blocks of keystream from the
// state at s into src, writing dst (which may be src), and advances s's
// counter. The rounds run in locals, the input words reread from s.
@noinline
fn chachaXorBlocks(*u32 s, *u8 src, *u8 dst, int count) unsafe {
    var ctr = s[12];
    var at = 0;
    var left = count;
    while left > 0 {
        var x0 = s[0];
        var x1 = s[1];
        var x2 = s[2];
        var x3 = s[3];
        var x4 = s[4];
        var x5 = s[5];
        var x6 = s[6];
        var x7 = s[7];
        var x8 = s[8];
        var x9 = s[9];
        var x10 = s[10];
        var x11 = s[11];
        var x12 = ctr;
        var x13 = s[13];
        var x14 = s[14];
        var x15 = s[15];
        var i = 0;
        while i < 10 {
            x0 += x4;
            x12 = x12 ^ x0;
            x12 = (x12 << 16) | (x12 >> 16);
            x8 += x12;
            x4 = x4 ^ x8;
            x4 = (x4 << 12) | (x4 >> 20);
            x0 += x4;
            x12 = x12 ^ x0;
            x12 = (x12 << 8) | (x12 >> 24);
            x8 += x12;
            x4 = x4 ^ x8;
            x4 = (x4 << 7) | (x4 >> 25);
            x1 += x5;
            x13 = x13 ^ x1;
            x13 = (x13 << 16) | (x13 >> 16);
            x9 += x13;
            x5 = x5 ^ x9;
            x5 = (x5 << 12) | (x5 >> 20);
            x1 += x5;
            x13 = x13 ^ x1;
            x13 = (x13 << 8) | (x13 >> 24);
            x9 += x13;
            x5 = x5 ^ x9;
            x5 = (x5 << 7) | (x5 >> 25);
            x2 += x6;
            x14 = x14 ^ x2;
            x14 = (x14 << 16) | (x14 >> 16);
            x10 += x14;
            x6 = x6 ^ x10;
            x6 = (x6 << 12) | (x6 >> 20);
            x2 += x6;
            x14 = x14 ^ x2;
            x14 = (x14 << 8) | (x14 >> 24);
            x10 += x14;
            x6 = x6 ^ x10;
            x6 = (x6 << 7) | (x6 >> 25);
            x3 += x7;
            x15 = x15 ^ x3;
            x15 = (x15 << 16) | (x15 >> 16);
            x11 += x15;
            x7 = x7 ^ x11;
            x7 = (x7 << 12) | (x7 >> 20);
            x3 += x7;
            x15 = x15 ^ x3;
            x15 = (x15 << 8) | (x15 >> 24);
            x11 += x15;
            x7 = x7 ^ x11;
            x7 = (x7 << 7) | (x7 >> 25);
            x0 += x5;
            x15 = x15 ^ x0;
            x15 = (x15 << 16) | (x15 >> 16);
            x10 += x15;
            x5 = x5 ^ x10;
            x5 = (x5 << 12) | (x5 >> 20);
            x0 += x5;
            x15 = x15 ^ x0;
            x15 = (x15 << 8) | (x15 >> 24);
            x10 += x15;
            x5 = x5 ^ x10;
            x5 = (x5 << 7) | (x5 >> 25);
            x1 += x6;
            x12 = x12 ^ x1;
            x12 = (x12 << 16) | (x12 >> 16);
            x11 += x12;
            x6 = x6 ^ x11;
            x6 = (x6 << 12) | (x6 >> 20);
            x1 += x6;
            x12 = x12 ^ x1;
            x12 = (x12 << 8) | (x12 >> 24);
            x11 += x12;
            x6 = x6 ^ x11;
            x6 = (x6 << 7) | (x6 >> 25);
            x2 += x7;
            x13 = x13 ^ x2;
            x13 = (x13 << 16) | (x13 >> 16);
            x8 += x13;
            x7 = x7 ^ x8;
            x7 = (x7 << 12) | (x7 >> 20);
            x2 += x7;
            x13 = x13 ^ x2;
            x13 = (x13 << 8) | (x13 >> 24);
            x8 += x13;
            x7 = x7 ^ x8;
            x7 = (x7 << 7) | (x7 >> 25);
            x3 += x4;
            x14 = x14 ^ x3;
            x14 = (x14 << 16) | (x14 >> 16);
            x9 += x14;
            x4 = x4 ^ x9;
            x4 = (x4 << 12) | (x4 >> 20);
            x3 += x4;
            x14 = x14 ^ x3;
            x14 = (x14 << 8) | (x14 >> 24);
            x9 += x14;
            x4 = x4 ^ x9;
            x4 = (x4 << 7) | (x4 >> 25);
            i += 1;
        }
        putLe32(dst, at + 0, le32(src, at + 0) ^ (x0 + s[0]));
        putLe32(dst, at + 4, le32(src, at + 4) ^ (x1 + s[1]));
        putLe32(dst, at + 8, le32(src, at + 8) ^ (x2 + s[2]));
        putLe32(dst, at + 12, le32(src, at + 12) ^ (x3 + s[3]));
        putLe32(dst, at + 16, le32(src, at + 16) ^ (x4 + s[4]));
        putLe32(dst, at + 20, le32(src, at + 20) ^ (x5 + s[5]));
        putLe32(dst, at + 24, le32(src, at + 24) ^ (x6 + s[6]));
        putLe32(dst, at + 28, le32(src, at + 28) ^ (x7 + s[7]));
        putLe32(dst, at + 32, le32(src, at + 32) ^ (x8 + s[8]));
        putLe32(dst, at + 36, le32(src, at + 36) ^ (x9 + s[9]));
        putLe32(dst, at + 40, le32(src, at + 40) ^ (x10 + s[10]));
        putLe32(dst, at + 44, le32(src, at + 44) ^ (x11 + s[11]));
        putLe32(dst, at + 48, le32(src, at + 48) ^ (x12 + ctr));
        putLe32(dst, at + 52, le32(src, at + 52) ^ (x13 + s[13]));
        putLe32(dst, at + 56, le32(src, at + 56) ^ (x14 + s[14]));
        putLe32(dst, at + 60, le32(src, at + 60) ^ (x15 + s[15]));
        ctr += 1;
        at += 64;
        left -= 1;
    }
    s[12] = ctr;
}

// hchachaRaw is HChaCha20: a 32-byte subkey at out from the key at key
// and the 16-byte nonce at nonce.
fn hchachaRaw(*u8 key, *u8 nonce, *u8 out) unsafe {
    var [16]u32 s;
    let sp = mem.cast<u32>(mem.addr(s));
    chachaInit(sp, key, le32(nonce, 0), mem.offset(nonce, 4));
    chachaRounds(sp);
    for i in 0..4 {
        putLe32(out, i * 4, sp[i]);
        putLe32(out, 16 + i * 4, sp[12 + i]);
    }
    core.memset(mem.cast<u8>(sp), 0, 64);
}

// ChaCha20 is the cipher as a stream: each xor continues where the last
// one stopped. It takes a 12-byte nonce (RFC 8439, a 32-bit block
// counter) or a 24-byte one (XChaCha20). Running the counter past 2^32
// blocks (256 GiB) panics rather than repeat the keystream.
struct ChaCha20 {
    priv [16]u32 st;    // constants, key, block counter, nonce
    priv [64]u8 ks;     // the current keystream block
    priv int used;      // bytes of ks already used; 64 when none are left
    priv u32 start;     // the first block's counter, to see a wrap
    priv bool spent;    // the counter has wrapped

    fn new(view List<u8> key, view List<u8> nonce, u32 counter = 0) : ChaCha20 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("chacha20: key is {key.len} bytes, not 32"); }
        var [16]u32 st;
        var [64]u8 ks;
        let sp = mem.cast<u32>(mem.addr(st));
        if nonce.len == 12 {
            chachaInit(sp, dataOf(key), counter, dataOf(nonce));
        } else if nonce.len == 24 {
            var [32]u8 sub;
            let subp = mem.cast<u8>(mem.addr(sub));
            hchachaRaw(dataOf(key), dataOf(nonce), subp);
            var [12]u8 n2;
            let np = mem.cast<u8>(mem.addr(n2));
            core.memcpy(mem.offset(np, 4), mem.offset(dataOf(nonce), 16), 8);
            chachaInit(sp, subp, counter, np);
            wipe(subp, 32);
        } else {
            return CryptoError.Invalid("chacha20: nonce is {nonce.len} bytes, not 12 or 24");
        }
        ChaCha20 { st: st, ks: ks, used: 64, start: counter, spent: false }
    }

    // xor returns data xored with the next data.len bytes of keystream:
    // encryption and decryption are the same.
    fn xor(ref self, view List<u8> data) : List<u8> unsafe {
        let n = data.len;
        let out = mem.alloc<u8>(max(n, 1));
        ref self.xorRaw(dataOf(data), out, n);
        List<u8>.fromRaw(out, n, max(n, 1))
    }

    // xorInPlace xors the next data.len bytes of keystream into data.
    fn xorInPlace(ref self, ref List<u8> data) unsafe { ref self.xorRaw(dataOf(data), dataOf(data), data.len); }

    // xorRaw xors n bytes of keystream into src, writing dst, which may be
    // src.
    unsafe fn xorRaw(ref self, *u8 src, *u8 dst, int n) {
        let ks = mem.cast<u8>(mem.addr(self.ks));
        let sp = mem.cast<u32>(mem.addr(self.st));
        var at = 0;
        while at < n && self.used < 64 {
            dst[at] = src[at] ^ ks[self.used];
            self.used += 1;
            at += 1;
        }
        let whole = (n - at) >> 6;
        if whole > 0 {
            ref self.advance(whole);
            chachaXorBlocks(sp, mem.offset(src, at), mem.offset(dst, at), whole);
            at += whole * 64;
        }
        if at < n {
            ref self.advance(1);
            chachaBlock(sp, mem.cast<u32>(ks));
            for j in 0..16 { putLe32(ks, j * 4, mem.cast<u32>(ks)[j]); }
            self.used = 0;
            while at < n {
                dst[at] = src[at] ^ ks[self.used];
                self.used += 1;
                at += 1;
            }
        }
    }

    // advance claims count more blocks of the counter, panicking when that
    // would reuse keystream.
    priv fn advance(ref self, int count) {
        let blocks = u64(self.st[12] - self.start) + u64(count);
        if self.spent || blocks > 0x100000000 { panic("chacha20: the block counter ran out"); }
        if blocks == 0x100000000 { self.spent = true; }
    }
}

// chacha20 xors data with ChaCha20's keystream from block counter on:
// it encrypts and decrypts. The key is 32 bytes and the nonce 12 (RFC
// 8439) or 24 (XChaCha20).
fn chacha20(view List<u8> key, view List<u8> nonce, u32 counter, view List<u8> data) : List<u8> ! CryptoError {
    var c = ChaCha20.new(key, nonce, counter)?;
    ref c.xor(data)
}

// hchacha20 derives a 32-byte subkey from a 32-byte key and a 16-byte
// nonce, the first step of XChaCha20 (and of NaCl's XSalsa-style
// constructions over ChaCha).
fn hchacha20(view List<u8> key, view List<u8> nonce) : List<u8> ! CryptoError unsafe {
    if key.len != 32 { return CryptoError.Invalid("hchacha20: key is {key.len} bytes, not 32"); }
    if nonce.len != 16 { return CryptoError.Invalid("hchacha20: nonce is {nonce.len} bytes, not 16"); }
    var [32]u8 out;
    hchachaRaw(dataOf(key), dataOf(nonce), mem.cast<u8>(mem.addr(out)));
    bytesOf(mem.cast<u8>(mem.addr(out)), 32)
}

// chachaXorRaw xors n bytes of keystream for the 32-byte key at key and
// the 12-byte nonce at nonce, from block counter on, into src, writing
// dst (which may be src).
fn chachaXorRaw(*u8 key, *u8 nonce, u32 counter, *u8 src, *u8 dst, int n) unsafe {
    var [16]u32 s;
    let sp = mem.cast<u32>(mem.addr(s));
    chachaInit(sp, key, counter, nonce);
    let whole = n >> 6;
    if whole > 0 { chachaXorBlocks(sp, src, dst, whole); }
    let at = whole * 64;
    if at < n {
        var [16]u32 w;
        let wp = mem.cast<u32>(mem.addr(w));
        chachaBlock(sp, wp);
        var [64]u8 ks;
        let kp = mem.cast<u8>(mem.addr(ks));
        for j in 0..16 { putLe32(kp, j * 4, wp[j]); }
        for i in 0..n - at { dst[at + i] = src[at + i] ^ ks[i]; }
        wipe(kp, 64);
        wipe(mem.cast<u8>(wp), 64);
    }
    wipe(mem.cast<u8>(sp), 64);
}
