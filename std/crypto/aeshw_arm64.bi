// AES on arm64 (aeshw.bi): the cryptographic extension's aese, aesmc and
// pmull where the CPU has them (aesHwDetect, by OS: aeshw_linux_arm64.bi,
// ...). aese xors the round key in before SubBytes and ShiftRows, so a
// round is aese with key r and aesmc, and the last key is xored after the
// last aese, as the cores fuse aese + aesmc pairs.

// aesEncryptHw encrypts count (1 to 4) 16-byte blocks at src to dst
// (which may be src) under the round keys at rk (rounds + 1 of them, in
// FIPS 197's byte order), the blocks' rounds interleaved.
@noinline
fn aesEncryptHw(*u8 rk, int rounds, *u8 src, *u8 dst, int count) unsafe {
    var s0 = core.simdLoad<u32x4>(src);
    var s1 = if count > 1 { core.simdLoad<u32x4>(mem.offset(src, 16)) } else { s0 };
    var s2 = if count > 2 { core.simdLoad<u32x4>(mem.offset(src, 32)) } else { s0 };
    var s3 = if count > 3 { core.simdLoad<u32x4>(mem.offset(src, 48)) } else { s0 };
    var r = 0;
    while r < rounds - 1 {
        let k = core.simdLoad<u32x4>(mem.offset(rk, r * 16));
        s0 = core.simdAesmc(core.simdAese(s0, k));
        s1 = core.simdAesmc(core.simdAese(s1, k));
        s2 = core.simdAesmc(core.simdAese(s2, k));
        s3 = core.simdAesmc(core.simdAese(s3, k));
        r += 1;
    }
    let kn = core.simdLoad<u32x4>(mem.offset(rk, (rounds - 1) * 16));
    let kl = core.simdLoad<u32x4>(mem.offset(rk, rounds * 16));
    core.simdStore(dst, core.simdXor(core.simdAese(s0, kn), kl));
    if count > 1 { core.simdStore(mem.offset(dst, 16), core.simdXor(core.simdAese(s1, kn), kl)); }
    if count > 2 { core.simdStore(mem.offset(dst, 32), core.simdXor(core.simdAese(s2, kn), kl)); }
    if count > 3 { core.simdStore(mem.offset(dst, 48), core.simdXor(core.simdAese(s3, kn), kl)); }
}

// aesCtrHw xors n bytes of GCM's keystream into src, writing dst (which
// may be src): the blocks of counters inc32(J0), inc32(J0) + 1, ... (the
// last 4 bytes of the J0 at j0 a big-endian counter, wrapping), eight
// blocks at a time while there are eight.
@noinline
fn aesCtrHw(*u8 rk, int rounds, *u8 j0, *u8 src, *u8 dst, int n) unsafe {
    // the nonce with the counter's lane cleared; the counter as an
    // integer in lane 3, its bytes reversed into place with tbl
    let nonce = core.simdAnd(core.simdLoad<u32x4>(j0), u32x4.new(0xffffffff, 0xffffffff, 0xffffffff, 0));
    let swap = u8x16.fromArray([128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 15, 14, 13, 12]).asU32x4();
    let one = u32x4.new(0, 0, 0, 1);
    var ctr = u32x4.new(0, 0, 0, be32(j0, 12));
    let kn = core.simdLoad<u32x4>(mem.offset(rk, (rounds - 1) * 16));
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
        var s0 = core.simdXor(nonce, core.simdShuffle8(c1, swap));
        var s1 = core.simdXor(nonce, core.simdShuffle8(c2, swap));
        var s2 = core.simdXor(nonce, core.simdShuffle8(c3, swap));
        var s3 = core.simdXor(nonce, core.simdShuffle8(c4, swap));
        var s4 = core.simdXor(nonce, core.simdShuffle8(c5, swap));
        var s5 = core.simdXor(nonce, core.simdShuffle8(c6, swap));
        var s6 = core.simdXor(nonce, core.simdShuffle8(c7, swap));
        var s7 = core.simdXor(nonce, core.simdShuffle8(c8, swap));
        var r = 0;
        while r < rounds - 1 {
            let k = core.simdLoad<u32x4>(mem.offset(rk, r * 16));
            s0 = core.simdAesmc(core.simdAese(s0, k));
            s1 = core.simdAesmc(core.simdAese(s1, k));
            s2 = core.simdAesmc(core.simdAese(s2, k));
            s3 = core.simdAesmc(core.simdAese(s3, k));
            s4 = core.simdAesmc(core.simdAese(s4, k));
            s5 = core.simdAesmc(core.simdAese(s5, k));
            s6 = core.simdAesmc(core.simdAese(s6, k));
            s7 = core.simdAesmc(core.simdAese(s7, k));
            r += 1;
        }
        let sp = mem.offset(src, at);
        let dp = mem.offset(dst, at);
        core.simdStore(dp, core.simdXor(core.simdLoad<u32x4>(sp), core.simdXor(core.simdAese(s0, kn), kl)));
        core.simdStore(mem.offset(dp, 16), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 16)), core.simdXor(core.simdAese(s1, kn), kl)));
        core.simdStore(mem.offset(dp, 32), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 32)), core.simdXor(core.simdAese(s2, kn), kl)));
        core.simdStore(mem.offset(dp, 48), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 48)), core.simdXor(core.simdAese(s3, kn), kl)));
        core.simdStore(mem.offset(dp, 64), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 64)), core.simdXor(core.simdAese(s4, kn), kl)));
        core.simdStore(mem.offset(dp, 80), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 80)), core.simdXor(core.simdAese(s5, kn), kl)));
        core.simdStore(mem.offset(dp, 96), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 96)), core.simdXor(core.simdAese(s6, kn), kl)));
        core.simdStore(mem.offset(dp, 112), core.simdXor(core.simdLoad<u32x4>(mem.offset(sp, 112)), core.simdXor(core.simdAese(s7, kn), kl)));
        at += 128;
    }
    while at < n {
        ctr = core.simdAdd(ctr, one);
        var s = core.simdXor(nonce, core.simdShuffle8(ctr, swap));
        var r = 0;
        while r < rounds - 1 {
            s = core.simdAesmc(core.simdAese(s, core.simdLoad<u32x4>(mem.offset(rk, r * 16))));
            r += 1;
        }
        s = core.simdXor(core.simdAese(s, kn), kl);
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
