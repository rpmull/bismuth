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
// counter. Where the target has SIMD registers (core.simdNative), whole
// groups of eight blocks go through chachaXor8 when the CPU has AVX2
// (chachaWide), of four through chachaXor4, and two to seven left over
// through one of them into a buffer; the rest run one block at a time.
fn chachaXorBlocks(*u32 s, *u8 src, *u8 dst, int count) unsafe {
    var done = 0;
    if core.simdNative() && count >= 2 {
        let wide = chachaWide();
        let shift = if wide { 3 } else { 2 };
        let groups = count >> shift;
        if groups > 0 {
            if wide { chachaXor8(s, s[12], src, dst, groups); } else { chachaXor4(s, s[12], src, dst, groups); }
            done = groups << shift;
            s[12] += u32.wrap(done);
        }
        if count - done >= 2 {
            chachaXorTail(s, mem.offset(src, done * 64), mem.offset(dst, done * 64), (count - done) * 64);
            done = count;
        }
    }
    if done < count { chachaXorBlocks1(s, mem.offset(src, done * 64), mem.offset(dst, done * 64), count - done); }
}

// chachaXorTail xors n bytes (at most 512, or 256 without chachaWide)
// through chachaXorTail8 or chachaXorTail4: the narrowest that covers
// them.
fn chachaXorTail(*u32 s, *u8 src, *u8 dst, int n) unsafe {
    if n > 256 { chachaXorTail8(s, src, dst, n); } else { chachaXorTail4(s, src, dst, n); }
}

// chachaXorTail8 is chachaXorTail4 with chachaXor8: at most 512 bytes.
fn chachaXorTail8(*u32 s, *u8 src, *u8 dst, int n) unsafe {
    var [64]u64 ks;
    let kp = mem.cast<u8>(mem.addr(ks));
    core.memset(kp, 0, 512);
    chachaXor8(s, s[12], kp, kp, 1);
    xorBytes(src, kp, dst, n);
    s[12] += u32.wrap((n + 63) >> 6);
    wipe(kp, 512);
}

// chachaWide reports whether ChaCha20 runs eight blocks at a time, in
// AVX2's ymm registers: on x86-64 (CHACHA_EIGHT, chacha_amd64.bi) where
// the CPU has them (u32x8.native, asked once), unless useAvx2 turned them
// off.
fn chachaWide() : bool unsafe {
    if core.smallMemory() { return false; } // known here, chachaPoly8 is left out
    let cell = mem.cast<int>(core.static<[1]int>("crypto.chacha.wide"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        core.atomicCas(cell, 0, if CHACHA_EIGHT && u32x8.native() { 2 } else { 1 });
        w = core.atomicLoad(cell);
    }
    w == 2
}

// useAvx2 turns std.crypto's AVX2 code on, where the CPU has AVX2, or
// off: ChaCha20's eight blocks at a time (and so ChaCha20-Poly1305's),
// leaving the four-block SSE2 code, and Poly1305's four blocks at a time
// (polyWide), leaving its 64-bit limbs: for tests and benchmarks of both.
// It returns whether ChaCha20's AVX2 code is on.
fn useAvx2(bool on) : bool unsafe {
    usePolyAvx2(on);
    let cell = mem.cast<int>(core.static<[1]int>("crypto.chacha.wide"));
    core.atomicStore(cell, if on && CHACHA_EIGHT && u32x8.native() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}

// chachaXorTail4 xors n bytes (at most 256) of keystream from the state at
// s into src, writing dst (which may be src), with one chachaXor4 into a
// buffer, and advances s's counter past the blocks it used.
fn chachaXorTail4(*u32 s, *u8 src, *u8 dst, int n) unsafe {
    var [32]u64 ks;
    let kp = mem.cast<u8>(mem.addr(ks));
    core.memset(kp, 0, 256);
    chachaXor4(s, s[12], kp, kp, 1);
    xorBytes(src, kp, dst, n);
    s[12] += u32.wrap((n + 63) >> 6);
    wipe(kp, 256);
}

// xorBytes writes the n bytes of a xor b to dst (which may be a).
fn xorBytes(*u8 a, *u8 b, *u8 dst, int n) unsafe {
    var i = 0;
    while i + 8 <= n {
        mem.cast<u64>(mem.offset(dst, i))[0] = le64(a, i) ^ le64(b, i);
        i += 8;
    }
    while i < n {
        dst[i] = a[i] ^ b[i];
        i += 1;
    }
}

// chachaXor4 xors groups * 256 bytes of keystream into src, writing dst
// (which may be src): blocks ctr, ctr + 1, ... of the key and nonce in
// the state at s (its counter word is not read). Four blocks run at once,
// each u32x4 holding one state word of the four (SSE2 on x86-64, NEON on
// arm64), and a 4x4 transpose takes the words back into blocks.
fn chachaXor4(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups) unsafe {
    chachaPoly4(s, ctr, src, dst, groups, mem.null<u64>(), 0);
}

// chachaPoly4 is chachaXor4 with Poly1305 stitched in, for the AEAD: the
// MAC's scalar multiplies run in the gaps of the vector rounds. poly
// holds the accumulator (h0, h1, h2) and r (r0, r1), as Poly1305 does
// (null for none). While group g's rounds run it absorbs the 16 blocks
// of 256-byte chunk g - lag: of src with lag 0 (opening: the ciphertext,
// read before the group's xor writes dst), of dst with lag 1 (sealing:
// the ciphertext the group before wrote). It leaves the chunks it does
// not reach (the last one with lag 1) to the caller. Where the CPU has
// SSSE3 (chachaBytes) the rotates by 8 and 16 are one pshufb each.
fn chachaPoly4(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups, *u64 poly, int lag) unsafe {
    if chachaBytes() { chachaPoly4Bytes(s, ctr, src, dst, groups, poly, lag); } else { chachaPoly4Shifts(s, ctr, src, dst, groups, poly, lag); }
}

// chachaBytes reports whether chachaPoly4 rotates by whole bytes with
// pshufb: the CPU has SSSE3 (x86-64 only: arm64's rotates are rev32 and
// shl + sri either way; asked once) and useSsse3 has not turned it off.
fn chachaBytes() : bool unsafe {
    if core.smallMemory() { return false; }
    let cell = mem.cast<int>(core.static<[1]int>("crypto.chacha.bytes"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        core.atomicCas(cell, 0, if chachaHasSsse3() { 2 } else { 1 });
        w = core.atomicLoad(cell);
    }
    w == 2
}

fn chachaHasSsse3() : bool unsafe { core.cpuid(0, 0, 0) >= 1 && u8x16.ssse3() }

// useSsse3 turns the SSSE3 byte rotates of ChaCha20's four-block code on,
// where the CPU has SSSE3, or off, leaving SSE2's shifts: for tests and
// benchmarks of both (with useAvx2(false), as the four-block code then
// runs every group). It returns whether they are on.
fn useSsse3(bool on) : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("crypto.chacha.bytes"));
    core.atomicStore(cell, if on && chachaHasSsse3() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}

// chachaPoly4Shifts is chachaPoly4 with SSE2's rotates: two word
// shuffles for 16, two shifts and an or for the rest. Like chachaPoly8 it
// runs the core.simd* intrinsics and transposes the words back into
// blocks itself, rather than through u32x4's methods and a helper, so
// that its speed does not hang on how well those inline (#537).
@noinline
fn chachaPoly4Shifts(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups, *u64 poly, int lag) unsafe {
    let k0 = u32x4.splat(s[0]);
    let k1 = u32x4.splat(s[1]);
    let k2 = u32x4.splat(s[2]);
    let k3 = u32x4.splat(s[3]);
    let k4 = u32x4.splat(s[4]);
    let k5 = u32x4.splat(s[5]);
    let k6 = u32x4.splat(s[6]);
    let k7 = u32x4.splat(s[7]);
    let k8 = u32x4.splat(s[8]);
    let k9 = u32x4.splat(s[9]);
    let k10 = u32x4.splat(s[10]);
    let k11 = u32x4.splat(s[11]);
    let k13 = u32x4.splat(s[13]);
    let k14 = u32x4.splat(s[14]);
    let k15 = u32x4.splat(s[15]);
    var cv = core.simdAdd(u32x4.splat(ctr), u32x4.new(0, 1, 2, 3));
    let four = u32x4.splat(4);
    let mac = !mem.isNull(poly);
    var u64 h0 = 0;
    var u64 h1 = 0;
    var u64 h2 = 0;
    var u64 r0 = 0;
    var u64 r1 = 0;
    if mac {
        h0 = poly[0];
        h1 = poly[1];
        h2 = poly[2];
        r0 = poly[3];
        r1 = poly[4];
    }
    let s1 = r1 + (r1 >> 2);
    let macBase = if lag == 0 { src } else { dst };
    var at = 0;
    var left = groups;
    while left > 0 {
        var pn = 0;
        var mp = macBase;
        if mac && at >= lag * 256 {
            pn = 16;
            mp = mem.offset(macBase, at - lag * 256);
        }
        var pi = 0;
        var x0 = k0;
        var x1 = k1;
        var x2 = k2;
        var x3 = k3;
        var x4 = k4;
        var x5 = k5;
        var x6 = k6;
        var x7 = k7;
        var x8 = k8;
        var x9 = k9;
        var x10 = k10;
        var x11 = k11;
        var x12 = cv;
        var x13 = k13;
        var x14 = k14;
        var x15 = k15;
        var i = 0;
        while i < 10 {
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdRotl(core.simdXor(x12, x0), 16);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 12);
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdRotl(core.simdXor(x12, x0), 8);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 7);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdRotl(core.simdXor(x13, x1), 16);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 12);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdRotl(core.simdXor(x13, x1), 8);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 7);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdRotl(core.simdXor(x14, x2), 16);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 12);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdRotl(core.simdXor(x14, x2), 8);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 7);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdRotl(core.simdXor(x15, x3), 16);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 12);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdRotl(core.simdXor(x15, x3), 8);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 7);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdRotl(core.simdXor(x15, x0), 16);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 12);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdRotl(core.simdXor(x15, x0), 8);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 7);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdRotl(core.simdXor(x12, x1), 16);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 12);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdRotl(core.simdXor(x12, x1), 8);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 7);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdRotl(core.simdXor(x13, x2), 16);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 12);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdRotl(core.simdXor(x13, x2), 8);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 7);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdRotl(core.simdXor(x14, x3), 16);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 12);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdRotl(core.simdXor(x14, x3), 8);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 7);
            if pi < pn {
                polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(mp, pi * 16), 1);
                polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(mp, pi * 16 + 16), 1);
                pi += 2;
            }
            i += 1;
        }
        x0 = core.simdAdd(x0, k0);
        x1 = core.simdAdd(x1, k1);
        x2 = core.simdAdd(x2, k2);
        x3 = core.simdAdd(x3, k3);
        x4 = core.simdAdd(x4, k4);
        x5 = core.simdAdd(x5, k5);
        x6 = core.simdAdd(x6, k6);
        x7 = core.simdAdd(x7, k7);
        x8 = core.simdAdd(x8, k8);
        x9 = core.simdAdd(x9, k9);
        x10 = core.simdAdd(x10, k10);
        x11 = core.simdAdd(x11, k11);
        x12 = core.simdAdd(x12, cv);
        x13 = core.simdAdd(x13, k13);
        x14 = core.simdAdd(x14, k14);
        x15 = core.simdAdd(x15, k15);
        // each four words (lane i of each is block i's) transposed into
        // the blocks' 16 bytes at 64 * i
        let sp = mem.offset(src, at);
        let dp = mem.offset(dst, at);
        {
            let ab0 = core.simdZipLo(x0, x1);
            let cd0 = core.simdZipLo(x2, x3);
            let ab2 = core.simdZipHi(x0, x1);
            let cd2 = core.simdZipHi(x2, x3);
            core.simdStore(dp, core.simdXor(core.simdLoad<u32x4>(sp), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 64)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 128), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 128)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 192), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 192)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x4, x5);
            let cd0 = core.simdZipLo(x6, x7);
            let ab2 = core.simdZipHi(x4, x5);
            let cd2 = core.simdZipHi(x6, x7);
            core.simdStore(mem.offset(dp, 16), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 16)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 80), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 80)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 144), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 144)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 208), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 208)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x8, x9);
            let cd0 = core.simdZipLo(x10, x11);
            let ab2 = core.simdZipHi(x8, x9);
            let cd2 = core.simdZipHi(x10, x11);
            core.simdStore(mem.offset(dp, 32), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 32)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 96), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 96)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 160), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 160)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 224), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 224)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x12, x13);
            let cd0 = core.simdZipLo(x14, x15);
            let ab2 = core.simdZipHi(x12, x13);
            let cd2 = core.simdZipHi(x14, x15);
            core.simdStore(mem.offset(dp, 48), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 48)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 112), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 112)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 176), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 176)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 240), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 240)), core.simdHi64(ab2, cd2)));
        }
        cv = core.simdAdd(cv, four);
        at += 256;
        left -= 1;
    }
    if mac {
        poly[0] = h0;
        poly[1] = h1;
        poly[2] = h2;
    }
}

// chachaPoly4Bytes is chachaPoly4Shifts with SSSE3's pshufb for the
// rotates by 8 and 16 (byte i of each lane takes byte i - 1 or i - 2 of
// the lane, mod 4). It repeats chachaPoly4Shifts rather than share an
// inlined body: the body is past the inliner's bound.
@noinline
fn chachaPoly4Bytes(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups, *u64 poly, int lag) unsafe {
    let k0 = u32x4.splat(s[0]);
    let k1 = u32x4.splat(s[1]);
    let k2 = u32x4.splat(s[2]);
    let k3 = u32x4.splat(s[3]);
    let k4 = u32x4.splat(s[4]);
    let k5 = u32x4.splat(s[5]);
    let k6 = u32x4.splat(s[6]);
    let k7 = u32x4.splat(s[7]);
    let k8 = u32x4.splat(s[8]);
    let k9 = u32x4.splat(s[9]);
    let k10 = u32x4.splat(s[10]);
    let k11 = u32x4.splat(s[11]);
    let k13 = u32x4.splat(s[13]);
    let k14 = u32x4.splat(s[14]);
    let k15 = u32x4.splat(s[15]);
    // pshufb indexes: byte i of each lane takes byte i - 1 (rotate left
    // by 8) or i - 2 (by 16) of the lane, mod 4
    let m8 = u32x4.new(0x02010003, 0x06050407, 0x0a09080b, 0x0e0d0c0f);
    let m16 = u32x4.new(0x01000302, 0x05040706, 0x09080b0a, 0x0d0c0f0e);
    var cv = core.simdAdd(u32x4.splat(ctr), u32x4.new(0, 1, 2, 3));
    let four = u32x4.splat(4);
    let mac = !mem.isNull(poly);
    var u64 h0 = 0;
    var u64 h1 = 0;
    var u64 h2 = 0;
    var u64 r0 = 0;
    var u64 r1 = 0;
    if mac {
        h0 = poly[0];
        h1 = poly[1];
        h2 = poly[2];
        r0 = poly[3];
        r1 = poly[4];
    }
    let s1 = r1 + (r1 >> 2);
    let macBase = if lag == 0 { src } else { dst };
    var at = 0;
    var left = groups;
    while left > 0 {
        var pn = 0;
        var mp = macBase;
        if mac && at >= lag * 256 {
            pn = 16;
            mp = mem.offset(macBase, at - lag * 256);
        }
        var pi = 0;
        var x0 = k0;
        var x1 = k1;
        var x2 = k2;
        var x3 = k3;
        var x4 = k4;
        var x5 = k5;
        var x6 = k6;
        var x7 = k7;
        var x8 = k8;
        var x9 = k9;
        var x10 = k10;
        var x11 = k11;
        var x12 = cv;
        var x13 = k13;
        var x14 = k14;
        var x15 = k15;
        var i = 0;
        while i < 10 {
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdShuffle8(core.simdXor(x12, x0), m16);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 12);
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdShuffle8(core.simdXor(x12, x0), m8);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 7);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdShuffle8(core.simdXor(x13, x1), m16);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 12);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdShuffle8(core.simdXor(x13, x1), m8);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 7);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdShuffle8(core.simdXor(x14, x2), m16);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 12);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdShuffle8(core.simdXor(x14, x2), m8);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 7);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdShuffle8(core.simdXor(x15, x3), m16);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 12);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdShuffle8(core.simdXor(x15, x3), m8);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 7);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdShuffle8(core.simdXor(x15, x0), m16);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 12);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdShuffle8(core.simdXor(x15, x0), m8);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 7);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdShuffle8(core.simdXor(x12, x1), m16);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 12);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdShuffle8(core.simdXor(x12, x1), m8);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 7);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdShuffle8(core.simdXor(x13, x2), m16);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 12);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdShuffle8(core.simdXor(x13, x2), m8);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 7);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdShuffle8(core.simdXor(x14, x3), m16);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 12);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdShuffle8(core.simdXor(x14, x3), m8);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 7);
            if pi < pn {
                polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(mp, pi * 16), 1);
                polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(mp, pi * 16 + 16), 1);
                pi += 2;
            }
            i += 1;
        }
        x0 = core.simdAdd(x0, k0);
        x1 = core.simdAdd(x1, k1);
        x2 = core.simdAdd(x2, k2);
        x3 = core.simdAdd(x3, k3);
        x4 = core.simdAdd(x4, k4);
        x5 = core.simdAdd(x5, k5);
        x6 = core.simdAdd(x6, k6);
        x7 = core.simdAdd(x7, k7);
        x8 = core.simdAdd(x8, k8);
        x9 = core.simdAdd(x9, k9);
        x10 = core.simdAdd(x10, k10);
        x11 = core.simdAdd(x11, k11);
        x12 = core.simdAdd(x12, cv);
        x13 = core.simdAdd(x13, k13);
        x14 = core.simdAdd(x14, k14);
        x15 = core.simdAdd(x15, k15);
        // each four words (lane i of each is block i's) transposed into
        // the blocks' 16 bytes at 64 * i
        let sp = mem.offset(src, at);
        let dp = mem.offset(dst, at);
        {
            let ab0 = core.simdZipLo(x0, x1);
            let cd0 = core.simdZipLo(x2, x3);
            let ab2 = core.simdZipHi(x0, x1);
            let cd2 = core.simdZipHi(x2, x3);
            core.simdStore(dp, core.simdXor(core.simdLoad<u32x4>(sp), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 64)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 128), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 128)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 192), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 192)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x4, x5);
            let cd0 = core.simdZipLo(x6, x7);
            let ab2 = core.simdZipHi(x4, x5);
            let cd2 = core.simdZipHi(x6, x7);
            core.simdStore(mem.offset(dp, 16), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 16)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 80), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 80)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 144), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 144)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 208), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 208)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x8, x9);
            let cd0 = core.simdZipLo(x10, x11);
            let ab2 = core.simdZipHi(x8, x9);
            let cd2 = core.simdZipHi(x10, x11);
            core.simdStore(mem.offset(dp, 32), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 32)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 96), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 96)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 160), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 160)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 224), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 224)), core.simdHi64(ab2, cd2)));
        }
        {
            let ab0 = core.simdZipLo(x12, x13);
            let cd0 = core.simdZipLo(x14, x15);
            let ab2 = core.simdZipHi(x12, x13);
            let cd2 = core.simdZipHi(x14, x15);
            core.simdStore(mem.offset(dp, 48), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 48)), core.simdLo64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 112), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 112)), core.simdHi64(ab0, cd0)));
            core.simdStore(mem.offset(dp, 176), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 176)), core.simdLo64(ab2, cd2)));
            core.simdStore(mem.offset(dp, 240), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 240)), core.simdHi64(ab2, cd2)));
        }
        cv = core.simdAdd(cv, four);
        at += 256;
        left -= 1;
    }
    if mac {
        poly[0] = h0;
        poly[1] = h1;
        poly[2] = h2;
    }
}

// chachaXor8 is chachaXor4 eight blocks at a time, in u32x8s: groups *
// 512 bytes. Only for a CPU with AVX2 (chachaWide).
fn chachaXor8(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups) unsafe {
    chachaPoly8(s, ctr, src, dst, groups, mem.null<u64>(), mem.null<u8>(), 0, 0, 0);
}

// chachaPoly8 is chachaPoly4 eight blocks (512 bytes) a group, with the
// MAC's blocks given apart from the cipher's: while the rounds run it
// absorbs 16-byte blocks from mp on into the Poly1305 at poly (h0, h1, h2,
// r0, r1; null for none), and returns how many: at most cap a group (a
// tenth of them, rounded up, a double round), and in group g only those
// before block min(mn, lead + 32g). The caller sees that each block holds
// its final bytes by then: with lead the blocks written before the call
// and mp at dst's first byte less 16 * lead, group g's limit is the bytes
// the groups before it wrote (sealing); with lead = mn, a group may read
// any of src's blocks the groups before it have not overwritten (group g
// writes dst's bytes 512g..512g+511 after its rounds, which read src's).
// It runs the core.simd* intrinsics rather than u32x8's methods: inlining
// a function's worth of those would pass the inliner's bound on a
// caller's size.
@noinline
fn chachaPoly8(*u32 s, u32 ctr, *u8 src, *u8 dst, int groups, *u64 poly, *u8 mp, int mn, int lead, int cap) : int unsafe {
    let k0 = u32x8.splat(s[0]);
    let k1 = u32x8.splat(s[1]);
    let k2 = u32x8.splat(s[2]);
    let k3 = u32x8.splat(s[3]);
    let k4 = u32x8.splat(s[4]);
    let k5 = u32x8.splat(s[5]);
    let k6 = u32x8.splat(s[6]);
    let k7 = u32x8.splat(s[7]);
    let k8 = u32x8.splat(s[8]);
    let k9 = u32x8.splat(s[9]);
    let k10 = u32x8.splat(s[10]);
    let k11 = u32x8.splat(s[11]);
    let k13 = u32x8.splat(s[13]);
    let k14 = u32x8.splat(s[14]);
    let k15 = u32x8.splat(s[15]);
    var cv = core.simdAdd(u32x8.splat(ctr), u32x8.new(0, 1, 2, 3, 4, 5, 6, 7));
    let eight = u32x8.splat(8);
    let mac = !mem.isNull(poly);
    var u64 h0 = 0;
    var u64 h1 = 0;
    var u64 h2 = 0;
    var u64 r0 = 0;
    var u64 r1 = 0;
    if mac {
        h0 = poly[0];
        h1 = poly[1];
        h2 = poly[2];
        r0 = poly[3];
        r1 = poly[4];
    }
    let s1 = r1 + (r1 >> 2);
    let pr = (cap + 9) / 10;
    var mi = 0;
    var at = 0;
    var left = groups;
    while left > 0 {
        let pn = if mac { min(min(mn, lead + 32 * (groups - left)), mi + cap) } else { 0 };
        var x0 = k0;
        var x1 = k1;
        var x2 = k2;
        var x3 = k3;
        var x4 = k4;
        var x5 = k5;
        var x6 = k6;
        var x7 = k7;
        var x8 = k8;
        var x9 = k9;
        var x10 = k10;
        var x11 = k11;
        var x12 = cv;
        var x13 = k13;
        var x14 = k14;
        var x15 = k15;
        var i = 0;
        while i < 10 {
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdRotl(core.simdXor(x12, x0), 16);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 12);
            x0 = core.simdAdd(x0, x4);
            x12 = core.simdRotl(core.simdXor(x12, x0), 8);
            x8 = core.simdAdd(x8, x12);
            x4 = core.simdRotl(core.simdXor(x4, x8), 7);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdRotl(core.simdXor(x13, x1), 16);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 12);
            x1 = core.simdAdd(x1, x5);
            x13 = core.simdRotl(core.simdXor(x13, x1), 8);
            x9 = core.simdAdd(x9, x13);
            x5 = core.simdRotl(core.simdXor(x5, x9), 7);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdRotl(core.simdXor(x14, x2), 16);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 12);
            x2 = core.simdAdd(x2, x6);
            x14 = core.simdRotl(core.simdXor(x14, x2), 8);
            x10 = core.simdAdd(x10, x14);
            x6 = core.simdRotl(core.simdXor(x6, x10), 7);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdRotl(core.simdXor(x15, x3), 16);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 12);
            x3 = core.simdAdd(x3, x7);
            x15 = core.simdRotl(core.simdXor(x15, x3), 8);
            x11 = core.simdAdd(x11, x15);
            x7 = core.simdRotl(core.simdXor(x7, x11), 7);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdRotl(core.simdXor(x15, x0), 16);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 12);
            x0 = core.simdAdd(x0, x5);
            x15 = core.simdRotl(core.simdXor(x15, x0), 8);
            x10 = core.simdAdd(x10, x15);
            x5 = core.simdRotl(core.simdXor(x5, x10), 7);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdRotl(core.simdXor(x12, x1), 16);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 12);
            x1 = core.simdAdd(x1, x6);
            x12 = core.simdRotl(core.simdXor(x12, x1), 8);
            x11 = core.simdAdd(x11, x12);
            x6 = core.simdRotl(core.simdXor(x6, x11), 7);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdRotl(core.simdXor(x13, x2), 16);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 12);
            x2 = core.simdAdd(x2, x7);
            x13 = core.simdRotl(core.simdXor(x13, x2), 8);
            x8 = core.simdAdd(x8, x13);
            x7 = core.simdRotl(core.simdXor(x7, x8), 7);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdRotl(core.simdXor(x14, x3), 16);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 12);
            x3 = core.simdAdd(x3, x4);
            x14 = core.simdRotl(core.simdXor(x14, x3), 8);
            x9 = core.simdAdd(x9, x14);
            x4 = core.simdRotl(core.simdXor(x4, x9), 7);
            let pe = min(pn, mi + pr);
            while mi < pe {
                polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(mp, mi * 16), 1);
                mi += 1;
            }
            i += 1;
        }
        x0 = core.simdAdd(x0, k0);
        x1 = core.simdAdd(x1, k1);
        x2 = core.simdAdd(x2, k2);
        x3 = core.simdAdd(x3, k3);
        x4 = core.simdAdd(x4, k4);
        x5 = core.simdAdd(x5, k5);
        x6 = core.simdAdd(x6, k6);
        x7 = core.simdAdd(x7, k7);
        x8 = core.simdAdd(x8, k8);
        x9 = core.simdAdd(x9, k9);
        x10 = core.simdAdd(x10, k10);
        x11 = core.simdAdd(x11, k11);
        x12 = core.simdAdd(x12, cv);
        x13 = core.simdAdd(x13, k13);
        x14 = core.simdAdd(x14, k14);
        x15 = core.simdAdd(x15, k15);
        {
            // words 0..7: a 4x4 transpose in each 128-bit half
            // (blocks i and i + 4), then the halves joined
            let ab0 = core.simdZipLo(x0, x1);
            let cd0 = core.simdZipLo(x2, x3);
            let ab2 = core.simdZipHi(x0, x1);
            let cd2 = core.simdZipHi(x2, x3);
            let ef0 = core.simdZipLo(x4, x5);
            let gh0 = core.simdZipLo(x6, x7);
            let ef2 = core.simdZipHi(x4, x5);
            let gh2 = core.simdZipHi(x6, x7);
            let w0 = core.simdLo64(ab0, cd0);
            let w1 = core.simdHi64(ab0, cd0);
            let w2 = core.simdLo64(ab2, cd2);
            let w3 = core.simdHi64(ab2, cd2);
            let v0 = core.simdLo64(ef0, gh0);
            let v1 = core.simdHi64(ef0, gh0);
            let v2 = core.simdLo64(ef2, gh2);
            let v3 = core.simdHi64(ef2, gh2);
            let sp = mem.offset(src, at);
            let dp = mem.offset(dst, at);
            core.simdStore(dp, core.simdXor(core.simdLoad<u32x8>(sp), core.simdLo128(w0, v0)));
            core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 64)), core.simdLo128(w1, v1)));
            core.simdStore(mem.offset(dp, 128), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 128)), core.simdLo128(w2, v2)));
            core.simdStore(mem.offset(dp, 192), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 192)), core.simdLo128(w3, v3)));
            core.simdStore(mem.offset(dp, 256), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 256)), core.simdHi128(w0, v0)));
            core.simdStore(mem.offset(dp, 320), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 320)), core.simdHi128(w1, v1)));
            core.simdStore(mem.offset(dp, 384), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 384)), core.simdHi128(w2, v2)));
            core.simdStore(mem.offset(dp, 448), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 448)), core.simdHi128(w3, v3)));
        }
        {
            // words 8..15: a 4x4 transpose in each 128-bit half
            // (blocks i and i + 4), then the halves joined
            let ab0 = core.simdZipLo(x8, x9);
            let cd0 = core.simdZipLo(x10, x11);
            let ab2 = core.simdZipHi(x8, x9);
            let cd2 = core.simdZipHi(x10, x11);
            let ef0 = core.simdZipLo(x12, x13);
            let gh0 = core.simdZipLo(x14, x15);
            let ef2 = core.simdZipHi(x12, x13);
            let gh2 = core.simdZipHi(x14, x15);
            let w0 = core.simdLo64(ab0, cd0);
            let w1 = core.simdHi64(ab0, cd0);
            let w2 = core.simdLo64(ab2, cd2);
            let w3 = core.simdHi64(ab2, cd2);
            let v0 = core.simdLo64(ef0, gh0);
            let v1 = core.simdHi64(ef0, gh0);
            let v2 = core.simdLo64(ef2, gh2);
            let v3 = core.simdHi64(ef2, gh2);
            let sp = mem.offset(src, at + 32);
            let dp = mem.offset(dst, at + 32);
            core.simdStore(dp, core.simdXor(core.simdLoad<u32x8>(sp), core.simdLo128(w0, v0)));
            core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 64)), core.simdLo128(w1, v1)));
            core.simdStore(mem.offset(dp, 128), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 128)), core.simdLo128(w2, v2)));
            core.simdStore(mem.offset(dp, 192), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 192)), core.simdLo128(w3, v3)));
            core.simdStore(mem.offset(dp, 256), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 256)), core.simdHi128(w0, v0)));
            core.simdStore(mem.offset(dp, 320), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 320)), core.simdHi128(w1, v1)));
            core.simdStore(mem.offset(dp, 384), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 384)), core.simdHi128(w2, v2)));
            core.simdStore(mem.offset(dp, 448), core.simdXor(core.simdLoad<u32x8>(mem.offset(sp, 448)), core.simdHi128(w3, v3)));
        }
        cv = core.simdAdd(cv, eight);
        at += 512;
        left -= 1;
    }
    if mac {
        poly[0] = h0;
        poly[1] = h1;
        poly[2] = h2;
    }
    mi
}

// chachaXorBlocks1 is chachaXorBlocks one block at a time: the rounds run
// in scalar locals, the input words reread from s.
@noinline
fn chachaXorBlocks1(*u32 s, *u8 src, *u8 dst, int count) unsafe {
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
    chachaXorState(sp, src, dst, n);
    wipe(mem.cast<u8>(sp), 64);
}

// chachaXorState xors n bytes of keystream from the state at s, from its
// block counter on, into src, writing dst (which may be src), and
// advances the counter past the blocks it used.
fn chachaXorState(*u32 s, *u8 src, *u8 dst, int n) unsafe {
    var at = 0;
    if core.simdNative() {
        let shift = if chachaWide() { 9 } else { 8 };
        let groups = n >> shift;
        if groups > 0 {
            chachaXorBlocks(s, src, dst, groups << (shift - 6));
            at = groups << shift;
        }
        if n - at > 64 {
            chachaXorTail(s, mem.offset(src, at), mem.offset(dst, at), n - at);
            return;
        }
    }
    let whole = (n - at) >> 6;
    if whole > 0 {
        chachaXorBlocks(s, mem.offset(src, at), mem.offset(dst, at), whole);
        at += whole * 64;
    }
    if at < n {
        var [16]u32 w;
        let wp = mem.cast<u32>(mem.addr(w));
        chachaBlock(s, wp);
        var [64]u8 ks;
        let kp = mem.cast<u8>(mem.addr(ks));
        for j in 0..16 { putLe32(kp, j * 4, wp[j]); }
        xorBytes(mem.offset(src, at), kp, mem.offset(dst, at), n - at);
        wipe(kp, 64);
        wipe(mem.cast<u8>(wp), 64);
    }
}
