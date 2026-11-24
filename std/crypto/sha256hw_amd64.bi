// SHA-256 on x86-64 (sha256hw.bi): the SHA extensions (SHA-NI:
// sha256rnds2, sha256msg1, sha256msg2) where CPUID says the CPU has them,
// with SSSE3's pshufb and palignr and SSE4.1, which every CPU with them
// has too.

// sha256HwDetect asks CPUID: leaf 7's ebx bit 29 (SHA), leaf 1's ecx bits
// 9 (SSSE3) and 19 (SSE4.1).
fn sha256HwDetect() : bool unsafe {
    if !core.simdNative() || core.cpuid(0, 0, 0) < 7 { return false; }
    let c1 = core.cpuid(1, 0, 2);
    (c1 >> 9) & 1 == 1 && (c1 >> 19) & 1 == 1 && (core.cpuid(7, 0, 1) >> 29) & 1 == 1
}

// sha256BlocksHw is sha256Blocks with the SHA extensions, after Intel's
// reference code: the state as the two registers sha256rnds2 works on,
// (f, e, b, a) and (h, g, d, c), each 16 message words in four registers,
// sha256msg1, palignr and sha256msg2 computing the next four, and two
// sha256rnds2 per four rounds (the second on the high half of w + k).
@noinline
fn sha256BlocksHw(*u32 st, *u8 data, int count) unsafe {
    let sp = mem.cast<u8>(st);
    // each word's bytes reversed (big-endian message words)
    let bswap = u8x16.fromArray([3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12]);
    // (a, b, c, d), (e, f, g, h) -> (f, e, b, a), (h, g, d, c)
    let abcd = u32x4.load(sp);
    let efgh = u32x4.load(mem.offset(sp, 16));
    let badc = abcd.asU8x16().shuffle(u8x16.fromArray([4, 5, 6, 7, 0, 1, 2, 3, 12, 13, 14, 15, 8, 9, 10, 11])).asU32x4();
    let hgfe = efgh.asU8x16().shuffle(u8x16.fromArray([12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3])).asU32x4();
    var s0 = core.simdAlignr(badc, hgfe, 8);
    var s1 = hgfe.lo64(badc.hi64(badc));
    var p = data;
    var left = count;
    while left > 0 {
        let save0 = s0;
        let save1 = s1;
        var w0 = u8x16.load(p).shuffle(bswap).asU32x4();
        var w1 = u8x16.load(mem.offset(p, 16)).shuffle(bswap).asU32x4();
        var w2 = u8x16.load(mem.offset(p, 32)).shuffle(bswap).asU32x4();
        var w3 = u8x16.load(mem.offset(p, 48)).shuffle(bswap).asU32x4();
        let k0 = w0 + u32x4.new(0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5);
        s1 = core.simdSha256Rnds2(s1, s0, k0);
        s0 = core.simdSha256Rnds2(s0, s1, k0.hi64(k0));
        let k1 = w1 + u32x4.new(0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5);
        s1 = core.simdSha256Rnds2(s1, s0, k1);
        s0 = core.simdSha256Rnds2(s0, s1, k1.hi64(k1));
        let k2 = w2 + u32x4.new(0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3);
        s1 = core.simdSha256Rnds2(s1, s0, k2);
        s0 = core.simdSha256Rnds2(s0, s1, k2.hi64(k2));
        let k3 = w3 + u32x4.new(0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174);
        s1 = core.simdSha256Rnds2(s1, s0, k3);
        s0 = core.simdSha256Rnds2(s0, s1, k3.hi64(k3));
        w0 = core.simdSha256Msg2(core.simdSha256Msg1(w0, w1) + core.simdAlignr(w3, w2, 4), w3);
        let k4 = w0 + u32x4.new(0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc);
        s1 = core.simdSha256Rnds2(s1, s0, k4);
        s0 = core.simdSha256Rnds2(s0, s1, k4.hi64(k4));
        w1 = core.simdSha256Msg2(core.simdSha256Msg1(w1, w2) + core.simdAlignr(w0, w3, 4), w0);
        let k5 = w1 + u32x4.new(0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da);
        s1 = core.simdSha256Rnds2(s1, s0, k5);
        s0 = core.simdSha256Rnds2(s0, s1, k5.hi64(k5));
        w2 = core.simdSha256Msg2(core.simdSha256Msg1(w2, w3) + core.simdAlignr(w1, w0, 4), w1);
        let k6 = w2 + u32x4.new(0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7);
        s1 = core.simdSha256Rnds2(s1, s0, k6);
        s0 = core.simdSha256Rnds2(s0, s1, k6.hi64(k6));
        w3 = core.simdSha256Msg2(core.simdSha256Msg1(w3, w0) + core.simdAlignr(w2, w1, 4), w2);
        let k7 = w3 + u32x4.new(0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967);
        s1 = core.simdSha256Rnds2(s1, s0, k7);
        s0 = core.simdSha256Rnds2(s0, s1, k7.hi64(k7));
        w0 = core.simdSha256Msg2(core.simdSha256Msg1(w0, w1) + core.simdAlignr(w3, w2, 4), w3);
        let k8 = w0 + u32x4.new(0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13);
        s1 = core.simdSha256Rnds2(s1, s0, k8);
        s0 = core.simdSha256Rnds2(s0, s1, k8.hi64(k8));
        w1 = core.simdSha256Msg2(core.simdSha256Msg1(w1, w2) + core.simdAlignr(w0, w3, 4), w0);
        let k9 = w1 + u32x4.new(0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85);
        s1 = core.simdSha256Rnds2(s1, s0, k9);
        s0 = core.simdSha256Rnds2(s0, s1, k9.hi64(k9));
        w2 = core.simdSha256Msg2(core.simdSha256Msg1(w2, w3) + core.simdAlignr(w1, w0, 4), w1);
        let k10 = w2 + u32x4.new(0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3);
        s1 = core.simdSha256Rnds2(s1, s0, k10);
        s0 = core.simdSha256Rnds2(s0, s1, k10.hi64(k10));
        w3 = core.simdSha256Msg2(core.simdSha256Msg1(w3, w0) + core.simdAlignr(w2, w1, 4), w2);
        let k11 = w3 + u32x4.new(0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070);
        s1 = core.simdSha256Rnds2(s1, s0, k11);
        s0 = core.simdSha256Rnds2(s0, s1, k11.hi64(k11));
        w0 = core.simdSha256Msg2(core.simdSha256Msg1(w0, w1) + core.simdAlignr(w3, w2, 4), w3);
        let k12 = w0 + u32x4.new(0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5);
        s1 = core.simdSha256Rnds2(s1, s0, k12);
        s0 = core.simdSha256Rnds2(s0, s1, k12.hi64(k12));
        w1 = core.simdSha256Msg2(core.simdSha256Msg1(w1, w2) + core.simdAlignr(w0, w3, 4), w0);
        let k13 = w1 + u32x4.new(0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3);
        s1 = core.simdSha256Rnds2(s1, s0, k13);
        s0 = core.simdSha256Rnds2(s0, s1, k13.hi64(k13));
        w2 = core.simdSha256Msg2(core.simdSha256Msg1(w2, w3) + core.simdAlignr(w1, w0, 4), w1);
        let k14 = w2 + u32x4.new(0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208);
        s1 = core.simdSha256Rnds2(s1, s0, k14);
        s0 = core.simdSha256Rnds2(s0, s1, k14.hi64(k14));
        w3 = core.simdSha256Msg2(core.simdSha256Msg1(w3, w0) + core.simdAlignr(w2, w1, 4), w2);
        let k15 = w3 + u32x4.new(0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2);
        s1 = core.simdSha256Rnds2(s1, s0, k15);
        s0 = core.simdSha256Rnds2(s0, s1, k15.hi64(k15));
        s0 = s0 + save0;
        s1 = s1 + save1;
        p = mem.offset(p, 64);
        left -= 1;
    }
    // (f, e, b, a), (h, g, d, c) -> (a, b, c, d), (e, f, g, h)
    let abef = s0.asU8x16().shuffle(u8x16.fromArray([12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3])).asU32x4();
    let cdgh = s1.asU8x16().shuffle(u8x16.fromArray([12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3])).asU32x4();
    abef.lo64(cdgh).store(sp);
    abef.hi64(cdgh).store(mem.offset(sp, 16));
}
