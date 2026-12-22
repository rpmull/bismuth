// AES and GHASH with the CPU's instructions: x86-64's AES-NI and
// PCLMULQDQ (aeshw_amd64.bi) and arm64's AES and PMULL (aeshw_arm64.bi),
// each where the CPU running the program has them (aesHwDetect, asked
// once per process), else the bitsliced, table-free software of aes.bi
// and gcm.bi. Both compute the same cipher and the same GHASH.
//
// GHASH here works on blocks with their bytes reversed, so that a 128-bit
// register holds the field element with x^0 at bit 127 (the low 64-bit
// lane is Ghash's y0, the high y1). The carry-less product of two such
// values is the 255-bit reflected product; with the key's powers stored
// times x^-1 (gcmHwTable: H shifted left by one, reduced) it comes out as
// the 256-bit reflected product itself, which ghashHw reduces modulo
// x^128 + x^7 + x^2 + x + 1 with shifts. Four blocks are multiplied by
// H^4, H^3, H^2 and H, summed and reduced once, each product in three
// carry-less multiplies (Karatsuba).

// aesHwOn reports whether AES and AES-GCM use the CPU's instructions:
// asked of the CPU once, kept in a static word (0 not asked yet, 1 no, 2
// yes).
fn aesHwOn() : bool unsafe {
    if core.smallMemory() { return false; } // known here, the code for them is left out
    let cell = mem.cast<int>(core.static<[1]int>("crypto.aes.hw"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        // racing callers store the same answer
        w = if aesHwDetect() { 2 } else { 1 };
        core.atomicStore(cell, w);
    }
    w == 2
}

// useAesInstructions turns AES's and AES-GCM's use of the CPU's AES and
// carry-less multiply instructions on, where the CPU has them, or off
// (the bitsliced software): for tests and benchmarks of both. It returns
// whether they are on.
fn useAesInstructions(bool on) : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("crypto.aes.hw"));
    core.atomicStore(cell, if on && aesHwDetect() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}

// aesInstructions reports whether AES-GCM runs on the CPU's AES
// instructions (useAesInstructions has not turned them off): TLS and QUIC
// then prefer AES-128-GCM to ChaCha20-Poly1305.
fn aesInstructions() : bool unsafe { aesHwOn() }

// gcmHwShift stores the GHASH key power (h0, h1) (Ghash's halves) times
// x^-1 at p, with p + 16 holding the xor of its halves for Karatsuba's
// middle product: the reflected value shifted left by one bit, and where
// a bit fell off the top, 0xc2000000000000000000000000000001 (x^-1 =
// x^127 + x^6 + x + 1 mod the polynomial) added.
fn gcmHwShift(u64 h0, u64 h1, *u64 p) unsafe {
    let m = 0 - (h1 >> 63);
    let n1 = ((h1 << 1) | (h0 >> 63)) ^ (m & 0xc200000000000000);
    let n0 = (h0 << 1) ^ (m & 1);
    p[0] = n0;
    p[1] = n1;
    p[2] = n0 ^ n1;
    p[3] = 0;
}

// ghashHw absorbs count 16-byte blocks at p into the GHASH state at y (y[0]
// and y[1] Ghash's y0 and y1) under the key powers at tab (gcmHwTable):
// four at a time while there are four, then one at a time.
@noinline
fn ghashHw(*u64 tab, *u64 y, *u8 p, int count) unsafe {
    let tb = mem.cast<u8>(tab);
    let rev = u8x16.fromArray([15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]).asU32x4();
    var acc = core.simdLoad<u32x4>(mem.cast<u8>(y));
    let h1 = core.simdLoad<u32x4>(tb);
    let k1 = core.simdLoad<u32x4>(mem.offset(tb, 16));
    var at = 0;
    var left = count;
    if left >= 4 {
        let h2 = core.simdLoad<u32x4>(mem.offset(tb, 32));
        let k2 = core.simdLoad<u32x4>(mem.offset(tb, 48));
        let h3 = core.simdLoad<u32x4>(mem.offset(tb, 64));
        let k3 = core.simdLoad<u32x4>(mem.offset(tb, 80));
        let h4 = core.simdLoad<u32x4>(mem.offset(tb, 96));
        let k4 = core.simdLoad<u32x4>(mem.offset(tb, 112));
        while left >= 4 {
            let x0 = core.simdXor(acc, core.simdShuffle8(core.simdLoad<u32x4>(mem.offset(p, at)), rev));
            let x1 = core.simdShuffle8(core.simdLoad<u32x4>(mem.offset(p, at + 16)), rev);
            let x2 = core.simdShuffle8(core.simdLoad<u32x4>(mem.offset(p, at + 32)), rev);
            let x3 = core.simdShuffle8(core.simdLoad<u32x4>(mem.offset(p, at + 48)), rev);
            var lo = core.simdXor(core.simdXor(core.simdClmulLo(x0, h4), core.simdClmulLo(x1, h3)), core.simdXor(core.simdClmulLo(x2, h2), core.simdClmulLo(x3, h1)));
            var hi = core.simdXor(core.simdXor(core.simdClmulHi(x0, h4), core.simdClmulHi(x1, h3)), core.simdXor(core.simdClmulHi(x2, h2), core.simdClmulHi(x3, h1)));
            let m0 = core.simdClmulLo(core.simdXor(x0, core.simdHi64(x0, x0)), k4);
            let m1 = core.simdClmulLo(core.simdXor(x1, core.simdHi64(x1, x1)), k3);
            let m2 = core.simdClmulLo(core.simdXor(x2, core.simdHi64(x2, x2)), k2);
            let m3 = core.simdClmulLo(core.simdXor(x3, core.simdHi64(x3, x3)), k1);
            let mid = core.simdXor(core.simdXor(core.simdXor(m0, m1), core.simdXor(m2, m3)), core.simdXor(lo, hi));
            lo = core.simdXor(lo, core.simdShlBytes(mid, 8));
            hi = core.simdXor(hi, core.simdShrBytes(mid, 8));
            // reduce the 256 bits hi:lo
            let t = core.simdXor(core.simdXor(core.simdShl64(lo, 63), core.simdShl64(lo, 62)), core.simdShl64(lo, 57));
            let l2 = core.simdXor(lo, core.simdShlBytes(t, 8));
            let u = core.simdXor(core.simdXor(core.simdShr64(l2, 1), core.simdShr64(l2, 2)), core.simdXor(core.simdShr64(l2, 7), core.simdShrBytes(t, 8)));
            acc = core.simdXor(core.simdXor(hi, l2), u);
            at += 64;
            left -= 4;
        }
    }
    while left > 0 {
        let x0 = core.simdXor(acc, core.simdShuffle8(core.simdLoad<u32x4>(mem.offset(p, at)), rev));
        var lo = core.simdClmulLo(x0, h1);
        var hi = core.simdClmulHi(x0, h1);
        let mid = core.simdXor(core.simdClmulLo(core.simdXor(x0, core.simdHi64(x0, x0)), k1), core.simdXor(lo, hi));
        lo = core.simdXor(lo, core.simdShlBytes(mid, 8));
        hi = core.simdXor(hi, core.simdShrBytes(mid, 8));
        let t = core.simdXor(core.simdXor(core.simdShl64(lo, 63), core.simdShl64(lo, 62)), core.simdShl64(lo, 57));
        let l2 = core.simdXor(lo, core.simdShlBytes(t, 8));
        let u = core.simdXor(core.simdXor(core.simdShr64(l2, 1), core.simdShr64(l2, 2)), core.simdXor(core.simdShr64(l2, 7), core.simdShrBytes(t, 8)));
        acc = core.simdXor(core.simdXor(hi, l2), u);
        at += 16;
        left -= 1;
    }
    core.simdStore(mem.cast<u8>(y), acc);
}
