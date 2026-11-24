// AES on x86-64 (aeshw.bi): AES-NI (aesenc, aesenclast) and PCLMULQDQ
// where CPUID says the CPU has them, with SSSE3's pshufb, which every CPU
// with them has too.

// aesHwDetect asks CPUID: leaf 1's ecx bits 1 (PCLMULQDQ), 9 (SSSE3) and
// 25 (AES).
fn aesHwDetect() : bool unsafe {
    if !core.simdNative() || core.cpuid(0, 0, 0) < 1 { return false; }
    let c1 = core.cpuid(1, 0, 2);
    (c1 >> 1) & 1 == 1 && (c1 >> 9) & 1 == 1 && (c1 >> 25) & 1 == 1
}

// aesEncryptHw encrypts count (1 to 4) 16-byte blocks at src to dst
// (which may be src) under the round keys at rk (rounds + 1 of them, in
// FIPS 197's byte order), the blocks' rounds interleaved.
@noinline
fn aesEncryptHw(*u8 rk, int rounds, *u8 src, *u8 dst, int count) unsafe {
    let k0 = core.simdLoad<u32x4>(rk);
    var s0 = core.simdXor(core.simdLoad<u32x4>(src), k0);
    var s1 = if count > 1 { core.simdXor(core.simdLoad<u32x4>(mem.offset(src, 16)), k0) } else { s0 };
    var s2 = if count > 2 { core.simdXor(core.simdLoad<u32x4>(mem.offset(src, 32)), k0) } else { s0 };
    var s3 = if count > 3 { core.simdXor(core.simdLoad<u32x4>(mem.offset(src, 48)), k0) } else { s0 };
    var r = 1;
    while r < rounds {
        let k = core.simdLoad<u32x4>(mem.offset(rk, r * 16));
        s0 = core.simdAesEnc(s0, k);
        s1 = core.simdAesEnc(s1, k);
        s2 = core.simdAesEnc(s2, k);
        s3 = core.simdAesEnc(s3, k);
        r += 1;
    }
    let kl = core.simdLoad<u32x4>(mem.offset(rk, rounds * 16));
    core.simdStore(dst, core.simdAesEncLast(s0, kl));
    if count > 1 { core.simdStore(mem.offset(dst, 16), core.simdAesEncLast(s1, kl)); }
    if count > 2 { core.simdStore(mem.offset(dst, 32), core.simdAesEncLast(s2, kl)); }
    if count > 3 { core.simdStore(mem.offset(dst, 48), core.simdAesEncLast(s3, kl)); }
}

// aesCtrHw xors n bytes of GCM's keystream into src, writing dst (which
// may be src): the blocks of counters inc32(J0), inc32(J0) + 1, ... (the
// last 4 bytes of the J0 at j0 a big-endian counter, wrapping), eight
// blocks at a time while there are eight.
@noinline
fn aesCtrHw(*u8 rk, int rounds, *u8 j0, *u8 src, *u8 dst, int n) unsafe {
    // the nonce with the counter's lane cleared; the counter as an
    // integer in lane 3, its bytes reversed into place with pshufb
    let nonce = core.simdAnd(core.simdLoad<u32x4>(j0), u32x4.new(0xffffffff, 0xffffffff, 0xffffffff, 0));
    let swap = u8x16.fromArray([128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 15, 14, 13, 12]).asU32x4();
    let one = u32x4.new(0, 0, 0, 1);
    var ctr = u32x4.new(0, 0, 0, be32(j0, 12));
    let k0 = core.simdLoad<u32x4>(rk);
    let kl = core.simdLoad<u32x4>(mem.offset(rk, rounds * 16));
    var at = 0;
    while n - at >= 128 {
        let c1 = core.simdAdd(ctr, one);
        let c2 = core.simdAdd(c1, one);
        let c3 = core.simdAdd(c2, one);
        let c4 = core.simdAdd(c3, one);
        let c5 = core.simdAdd(c4, one);
        let c6 = core.simdAdd(c5, one);
        let c7 = core.simdAdd(c6, one);
        let c8 = core.simdAdd(c7, one);
        ctr = c8;
        var s0 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c1, swap)), k0);
        var s1 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c2, swap)), k0);
        var s2 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c3, swap)), k0);
        var s3 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c4, swap)), k0);
        var s4 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c5, swap)), k0);
        var s5 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c6, swap)), k0);
        var s6 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c7, swap)), k0);
        var s7 = core.simdXor(core.simdXor(nonce, core.simdShuffle8(c8, swap)), k0);
        var r = 1;
        while r < rounds {
            let k = core.simdLoad<u32x4>(mem.offset(rk, r * 16));
            s0 = core.simdAesEnc(s0, k);
            s1 = core.simdAesEnc(s1, k);
            s2 = core.simdAesEnc(s2, k);
            s3 = core.simdAesEnc(s3, k);
            s4 = core.simdAesEnc(s4, k);
            s5 = core.simdAesEnc(s5, k);
            s6 = core.simdAesEnc(s6, k);
            s7 = core.simdAesEnc(s7, k);
            r += 1;
        }
        let sp = mem.offset(src, at);
        let dp = mem.offset(dst, at);
        core.simdStore(dp, core.simdXor(core.simdLoad<u32x4>(sp), core.simdAesEncLast(s0, kl)));
        core.simdStore(mem.offset(dp, 16), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 16)), core.simdAesEncLast(s1, kl)));
        core.simdStore(mem.offset(dp, 32), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 32)), core.simdAesEncLast(s2, kl)));
        core.simdStore(mem.offset(dp, 48), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 48)), core.simdAesEncLast(s3, kl)));
        core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 64)), core.simdAesEncLast(s4, kl)));
        core.simdStore(mem.offset(dp, 80), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 80)), core.simdAesEncLast(s5, kl)));
        core.simdStore(mem.offset(dp, 96), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 96)), core.simdAesEncLast(s6, kl)));
        core.simdStore(mem.offset(dp, 112), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 112)), core.simdAesEncLast(s7, kl)));
        at += 128;
    }
    while at < n {
        ctr = core.simdAdd(ctr, one);
        var s = core.simdXor(core.simdXor(nonce, core.simdShuffle8(ctr, swap)), k0);
        var r = 1;
        while r < rounds {
            s = core.simdAesEnc(s, core.simdLoad<u32x4>(mem.offset(rk, r * 16)));
            r += 1;
        }
        s = core.simdAesEncLast(s, kl);
        if n - at >= 16 {
            core.simdStore(mem.offset(dst, at), core.simdXor(core.simdLoad<u32x4>(mem.offset(src, at)), s));
            at += 16;
        } else {
            var [16]u8 ks;
            let kp = mem.cast<u8>(mem.addr(ks));
            core.simdStore(kp, s);
            xorBytes(mem.offset(src, at), kp, mem.offset(dst, at), n - at);
            wipe(kp, 16);
            at = n;
        }
    }
}
