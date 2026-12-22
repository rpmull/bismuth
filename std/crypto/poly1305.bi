// Poly1305 (RFC 8439), the one-time authenticator of ChaCha20-Poly1305,
// in base 2^64: the accumulator is two 64-bit limbs and a few bits above
// them, each block takes four 64x64->128-bit products (core.mulWide) and
// two small ones, and the reduction mod 2^130 - 5 stays partial until the
// end, as in OpenSSL's 64-bit code. On x86-64 with AVX2, long runs of
// blocks go four at a time in 26-bit limbs instead (polyBlocks4). No
// branches or table lookups depend on the key or the message.
//
//   let tag = crypto.poly1305(oneTimeKey, message)?;   // 32-byte key, 16-byte tag

// Poly1305 computes a tag incrementally: update as often as needed, then
// finish. A key must authenticate only one message.
struct Poly1305 {
    priv u64 r0; priv u64 r1;               // r, clamped
    priv u64 h0; priv u64 h1; priv u64 h2;  // the accumulator; h2 holds a few bits
    priv u64 s0; priv u64 s1;               // s, the key's second half
    priv [16]u8 buf;    // a partial block
    priv int n;         // bytes in buf

    fn new(view List<u8> key) : Poly1305 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("poly1305: key is {key.len} bytes, not 32"); }
        Poly1305.newRaw(dataOf(key))
    }

    // newRaw keys a Poly1305 with the 32 bytes at k.
    unsafe fn newRaw(*u8 k) : Poly1305 {
        var [16]u8 buf;
        Poly1305 {
            r0: le64(k, 0) & 0x0ffffffc0fffffff,
            r1: le64(k, 8) & 0x0ffffffc0ffffffc,
            h0: 0, h1: 0, h2: 0,
            s0: le64(k, 16), s1: le64(k, 24),
            buf: buf, n: 0,
        }
    }

    fn update(ref self, view List<u8> data) unsafe { ref self.updateRaw(dataOf(data), data.len); }

    // updateRaw authenticates the n bytes at p.
    unsafe fn updateRaw(ref self, *u8 p, int n) {
        if n <= 0 { return; }
        let buf = mem.cast<u8>(mem.addr(self.buf));
        var at = p;
        var left = n;
        if self.n > 0 {
            let take = min(16 - self.n, left);
            core.memcpy(mem.offset(buf, self.n), at, take);
            self.n += take;
            if self.n < 16 { return; }
            ref self.blocks(buf, 1, 1);
            self.n = 0;
            at = mem.offset(at, take);
            left -= take;
        }
        let whole = left >> 4;
        if whole > 0 {
            ref self.blocks(at, whole, 1);
            at = mem.offset(at, whole * 16);
            left -= whole * 16;
        }
        if left > 0 {
            core.memcpy(buf, at, left);
            self.n = left;
        }
    }

    // padTo16 feeds zero bytes up to the next 16-byte boundary, as the
    // AEAD construction pads its parts.
    fn padTo16(ref self) unsafe {
        if self.n == 0 { return; }
        let buf = mem.cast<u8>(mem.addr(self.buf));
        core.memset(mem.offset(buf, self.n), 0, 16 - self.n);
        ref self.blocks(buf, 1, 1);
        self.n = 0;
    }

    // blocks absorbs count 16-byte blocks at p, each with hibit added at
    // bit 128 (1; 0 for a final block that carries its own padding byte).
    // Where the CPU has AVX2 (polyWide), runs of POLY_WIDE_MIN blocks or
    // more go four at a time through polyBlocks4, the rest one at a time.
    @noinline
    priv unsafe fn blocks(ref self, *u8 p, int count, u64 hibit) {
        let r0 = self.r0;
        let r1 = self.r1;
        let s1 = r1 + (r1 >> 2);
        var at = 0;
        var left = count;
        if left >= POLY_WIDE_MIN && hibit == 1 && polyWide() {
            let n = left & ~3;
            var [5]u64 st;
            let sp = mem.cast<u64>(mem.addr(st));
            polyState(self, sp);
            polyBlocks4(sp, p, n);
            polySet(ref self, sp);
            at = 16 * n;
            left -= n;
        }
        var h0 = self.h0;
        var h1 = self.h1;
        var h2 = self.h2;
        while left > 0 {
            polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(p, at), hibit);
            at += 16;
            left -= 1;
        }
        self.h0 = h0;
        self.h1 = h1;
        self.h2 = h2;
    }

    // finish returns the 16-byte tag.
    fn finish(self) : List<u8> unsafe {
        let out = mem.alloc<u8>(16);
        ref self.finishInto(out);
        List<u8>.fromRaw(out, 16, 16)
    }

    // finishInto writes the 16-byte tag to out and spends the Poly1305.
    unsafe fn finishInto(ref self, *u8 out) {
        if self.n > 0 {
            let buf = mem.cast<u8>(mem.addr(self.buf));
            buf[self.n] = 1;
            if self.n + 1 < 16 { core.memset(mem.offset(buf, self.n + 1), 0, 15 - self.n); }
            ref self.blocks(buf, 1, 0);
            self.n = 0;
        }
        // h < 2p here: h + 5 - 2^130 is h mod p when it does not go
        // negative, that is when h + 5 reaches 2^130
        let (g0, c0) = core.addCarry(self.h0, 5, 0);
        let (g1, c1) = core.addCarry(self.h1, 0, c0);
        let keepG = ctMask64((self.h2 + c1) >> 2);
        let m0 = (self.h0 & ~keepG) | (g0 & keepG);
        let m1 = (self.h1 & ~keepG) | (g1 & keepG);
        // h mod 2^128, plus s
        let (t0, c2) = core.addCarry(m0, self.s0, 0);
        putLe64(out, 0, t0);
        putLe64(out, 8, m1 + self.s1 + c2);
        self.h0 = 0;
        self.h1 = 0;
        self.h2 = 0;
        self.s0 = 0;
        self.s1 = 0;
    }
}

// polyBlock absorbs the 16-byte block at p, with hibit added at bit 128,
// into the accumulator (h0, h1, h2) under r = (r0, r1); s1 is r1 + r1/4:
// 2^130 = 5 (mod p) and r1's low two bits are clear, so the part of
// h1 * r1 at 2^128 folds back down as h1 * s1. (chachaPoly4 calls it
// between ChaCha20's rounds too.)
@inline
fn polyBlock(ref u64 h0, ref u64 h1, ref u64 h2, u64 r0, u64 r1, u64 s1, *u8 p, u64 hibit) unsafe {
    // h += m
    let (a0, c0) = core.addCarry(h0, le64(p, 0), 0);
    let (a1, c1) = core.addCarry(h1, le64(p, 8), c0);
    let g2 = h2 + c1 + hibit;
    // h *= r, partially reduced: d0 + d1 * 2^64 + g2 * r0 * 2^128
    let (p0h, p0l) = core.mulWide(a0, r0);
    let (p1h, p1l) = core.mulWide(a1, s1);
    let (p2h, p2l) = core.mulWide(a0, r1);
    let (p3h, p3l) = core.mulWide(a1, r0);
    let (d0l, e0) = core.addCarry(p0l, p1l, 0);
    let d0h = p0h + p1h + e0;
    let (d1a, e1) = core.addCarry(p2l, p3l, 0);
    let (d1b, e2) = core.addCarry(d1a, g2 * s1, 0);
    let (d1l, e3) = core.addCarry(d1b, d0h, 0);
    let top = g2 * r0 + p2h + p3h + e1 + e2 + e3;
    // the bits from 2^130 up come back in times 5
    let q = top >> 2;
    let (b0, f0) = core.addCarry(d0l, q + (q << 2), 0);
    let (b1, f1) = core.addCarry(d1l, 0, f0);
    h0 = b0;
    h1 = b1;
    h2 = (top & 3) + f1;
}

// POLY_WIDE_MIN is the fewest blocks Poly1305.blocks hands polyBlocks4:
// below it r's powers cost more than the four-way blocks save.
const POLY_WIDE_MIN = 36;

// polyWide reports whether Poly1305 runs four blocks at a time in AVX2's
// ymm registers: on x86-64 (POLY_WIDE, poly1305_amd64.bi) where the CPU
// has them (u64x4.native, asked once), unless useAvx2 turned them off.
fn polyWide() : bool unsafe {
    if core.smallMemory() { return false; } // known here, polyBlocks4 is left out
    let cell = mem.cast<int>(core.static<[1]int>("crypto.poly1305.wide"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        core.atomicCas(cell, 0, if POLY_WIDE && u64x4.native() { 2 } else { 1 });
        w = core.atomicLoad(cell);
    }
    w == 2
}

// usePolyAvx2 is useAvx2's switch for Poly1305: it turns the four-block
// AVX2 code on, where the CPU has AVX2, or off, and returns whether it is
// on.
priv fn usePolyAvx2(bool on) : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("crypto.poly1305.wide"));
    core.atomicStore(cell, if on && POLY_WIDE && u64x4.native() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}

// POLY_M26 masks a 26-bit limb.
const POLY_M26 = 0x3ffffffu64;

// polyLimbs writes the 130-bit number lo + hi * 2^64 + top * 2^128 as
// five 26-bit limbs (the last takes top's bits, unmasked) to out[0],
// out[step], ... out[4 * step].
fn polyLimbs(u64 lo, u64 hi, u64 top, *u64 out, int step) unsafe {
    out[0] = lo & POLY_M26;
    out[step] = (lo >> 26) & POLY_M26;
    out[2 * step] = ((lo >> 52) | (hi << 12)) & POLY_M26;
    out[3 * step] = (hi >> 14) & POLY_M26;
    out[4 * step] = (hi >> 40) | (top << 24);
}

// polyMul26 writes a * b mod 2^130 - 5 in 26-bit limbs (a's and b's each
// below 2^27 or so) to out, carried so that every limb is below 2^26 but
// the second, which may pass it by a little: r's powers for polyBlocks4.
fn polyMul26(*u64 a, *u64 b, *u64 out) unsafe {
    let a0 = a[0];
    let a1 = a[1];
    let a2 = a[2];
    let a3 = a[3];
    let a4 = a[4];
    let b0 = b[0];
    let b1 = b[1];
    let b2 = b[2];
    let b3 = b[3];
    let b4 = b[4];
    let s1 = b1 * 5;
    let s2 = b2 * 5;
    let s3 = b3 * 5;
    let s4 = b4 * 5;
    var d0 = a0 * b0 + a1 * s4 + a2 * s3 + a3 * s2 + a4 * s1;
    var d1 = a0 * b1 + a1 * b0 + a2 * s4 + a3 * s3 + a4 * s2;
    var d2 = a0 * b2 + a1 * b1 + a2 * b0 + a3 * s4 + a4 * s3;
    var d3 = a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0 + a4 * s4;
    var d4 = a0 * b4 + a1 * b3 + a2 * b2 + a3 * b1 + a4 * b0;
    d1 += d0 >> 26;
    d0 &= POLY_M26;
    d2 += d1 >> 26;
    d1 &= POLY_M26;
    d3 += d2 >> 26;
    d2 &= POLY_M26;
    d4 += d3 >> 26;
    d3 &= POLY_M26;
    d0 += (d4 >> 26) * 5;
    d4 &= POLY_M26;
    d1 += d0 >> 26;
    d0 &= POLY_M26;
    out[0] = d0;
    out[1] = d1;
    out[2] = d2;
    out[3] = d3;
    out[4] = d4;
}

// polyTable lays out what polyBlocks4 loads, four u64 lanes a vector, at
// tb (92 words), from the Poly1305 state at st: from word 0, r^4's five
// 26-bit limbs, each in every lane, then (word 20) its limbs 1 to 4 times
// 5; from word 36 the last group's multipliers, limb by limb the lanes
// r^4, r^2, r^3 and r (blocks 0 to 3 of a group sit in lanes 0, 2, 1,
// 3), then (word 56) limbs 1 to 4 of those times 5; from word 72 the
// accumulator's limbs in lane 0, the other lanes 0.
@noinline
fn polyTable(*u64 st, *u64 tb) unsafe {
    var [20]u64 pw;
    let p1 = mem.cast<u64>(mem.addr(pw));
    let p2 = mem.offset(p1, 5);
    let p3 = mem.offset(p1, 10);
    let p4 = mem.offset(p1, 15);
    polyLimbs(st[3], st[4], 0, p1, 1);
    polyMul26(p1, p1, p2);
    polyMul26(p2, p1, p3);
    polyMul26(p2, p2, p4);
    for i in 0..5 {
        for j in 0..4 { tb[4 * i + j] = p4[i]; }
        tb[36 + 4 * i] = p4[i];
        tb[37 + 4 * i] = p2[i];
        tb[38 + 4 * i] = p3[i];
        tb[39 + 4 * i] = p1[i];
        if i > 0 {
            for j in 0..4 {
                tb[16 + 4 * i + j] = 5 * tb[4 * i + j];
                tb[52 + 4 * i + j] = 5 * tb[36 + 4 * i + j];
            }
        }
    }
    core.memset(mem.cast<u8>(mem.offset(tb, 72)), 0, 160);
    polyLimbs(st[0], st[1], st[2], mem.offset(tb, 72), 4);
}

// polyBlocks4 absorbs count 16-byte blocks at p (a multiple of four, each
// with the 2^128 bit added) into the Poly1305 state at st (h0, h1, h2,
// r0, r1, as polyState leaves it) four at a time, in AVX2's ymm
// registers, as OpenSSL's and RustCrypto's AVX2 code do: the accumulator
// is five 26-bit limbs, each a u64x4 of four lanes, lane j summing the
// blocks 4i + j times r^4 per group past theirs, so that a group of four
// blocks costs 25 vpmuludq (h * r^4) and a carry; the last group's lanes
// are multiplied by r^4, r^3, r^2 and r instead (polyTable), and the
// lanes summed. Only for a CPU with AVX2 (polyWide).
@noinline
fn polyBlocks4(*u64 st, *u8 p, int count) unsafe {
    var [92]u64 tbw;
    let tw = mem.cast<u64>(mem.addr(tbw));
    polyTable(st, tw);
    let tb = mem.cast<u8>(tw);
    let mask = u64x4.splat(POLY_M26);
    let hib = u64x4.splat(1u64 << 24);
    var r0 = core.simdLoad<u64x4>(tb);
    var r1 = core.simdLoad<u64x4>(mem.offset(tb, 32));
    var r2 = core.simdLoad<u64x4>(mem.offset(tb, 64));
    var r3 = core.simdLoad<u64x4>(mem.offset(tb, 96));
    var r4 = core.simdLoad<u64x4>(mem.offset(tb, 128));
    var s1 = core.simdLoad<u64x4>(mem.offset(tb, 160));
    var s2 = core.simdLoad<u64x4>(mem.offset(tb, 192));
    var s3 = core.simdLoad<u64x4>(mem.offset(tb, 224));
    var s4 = core.simdLoad<u64x4>(mem.offset(tb, 256));
    // the accumulator joins lane 0, the first group's first block
    var h0 = core.simdLoad<u64x4>(mem.offset(tb, 576));
    var h1 = core.simdLoad<u64x4>(mem.offset(tb, 608));
    var h2 = core.simdLoad<u64x4>(mem.offset(tb, 640));
    var h3 = core.simdLoad<u64x4>(mem.offset(tb, 672));
    var h4 = core.simdLoad<u64x4>(mem.offset(tb, 704));
    let groups = count >> 2;
    var g = 0;
    while g < groups {
        // the group's blocks 0, 2, 1, 3: their low and high 8 bytes in
        // 26-bit limbs, with 2^128
        let q = mem.offset(p, 64 * g);
        let a = core.simdLoad<u64x4>(q);
        let b = core.simdLoad<u64x4>(mem.offset(q, 32));
        let lo = core.simdLo64(a, b);
        let hi = core.simdHi64(a, b);
        h0 = core.simdAdd64(h0, core.simdAnd(lo, mask));
        h1 = core.simdAdd64(h1, core.simdAnd(core.simdShr64(lo, 26), mask));
        h2 = core.simdAdd64(h2, core.simdAnd(core.simdOr(core.simdShr64(lo, 52), core.simdShl64(hi, 12)), mask));
        h3 = core.simdAdd64(h3, core.simdAnd(core.simdShr64(hi, 14), mask));
        h4 = core.simdAdd64(h4, core.simdOr(core.simdShr64(hi, 40), hib));
        if g == groups - 1 {
            // the last group: lane by lane the power of r its blocks
            // still take
            r0 = core.simdLoad<u64x4>(mem.offset(tb, 288));
            r1 = core.simdLoad<u64x4>(mem.offset(tb, 320));
            r2 = core.simdLoad<u64x4>(mem.offset(tb, 352));
            r3 = core.simdLoad<u64x4>(mem.offset(tb, 384));
            r4 = core.simdLoad<u64x4>(mem.offset(tb, 416));
            s1 = core.simdLoad<u64x4>(mem.offset(tb, 448));
            s2 = core.simdLoad<u64x4>(mem.offset(tb, 480));
            s3 = core.simdLoad<u64x4>(mem.offset(tb, 512));
            s4 = core.simdLoad<u64x4>(mem.offset(tb, 544));
        }
        // h *= r: 26x29-bit products, sums below 2^60
        var d0 = core.simdMulU32(h0, r0);
        var d1 = core.simdMulU32(h0, r1);
        var d2 = core.simdMulU32(h0, r2);
        var d3 = core.simdMulU32(h0, r3);
        var d4 = core.simdMulU32(h0, r4);
        d0 = core.simdAdd64(d0, core.simdMulU32(h1, s4));
        d1 = core.simdAdd64(d1, core.simdMulU32(h1, r0));
        d2 = core.simdAdd64(d2, core.simdMulU32(h1, r1));
        d3 = core.simdAdd64(d3, core.simdMulU32(h1, r2));
        d4 = core.simdAdd64(d4, core.simdMulU32(h1, r3));
        d0 = core.simdAdd64(d0, core.simdMulU32(h2, s3));
        d1 = core.simdAdd64(d1, core.simdMulU32(h2, s4));
        d2 = core.simdAdd64(d2, core.simdMulU32(h2, r0));
        d3 = core.simdAdd64(d3, core.simdMulU32(h2, r1));
        d4 = core.simdAdd64(d4, core.simdMulU32(h2, r2));
        d0 = core.simdAdd64(d0, core.simdMulU32(h3, s2));
        d1 = core.simdAdd64(d1, core.simdMulU32(h3, s3));
        d2 = core.simdAdd64(d2, core.simdMulU32(h3, s4));
        d3 = core.simdAdd64(d3, core.simdMulU32(h3, r0));
        d4 = core.simdAdd64(d4, core.simdMulU32(h3, r1));
        d0 = core.simdAdd64(d0, core.simdMulU32(h4, s1));
        d1 = core.simdAdd64(d1, core.simdMulU32(h4, s2));
        d2 = core.simdAdd64(d2, core.simdMulU32(h4, s3));
        d3 = core.simdAdd64(d3, core.simdMulU32(h4, s4));
        d4 = core.simdAdd64(d4, core.simdMulU32(h4, r0));
        // a partial carry, two chains interleaved (OpenSSL's): every limb
        // below 2^26 but d1 and d4, which pass it by a little
        var c = core.simdShr64(d3, 26);
        d3 = core.simdAnd(d3, mask);
        d4 = core.simdAdd64(d4, c);
        c = core.simdShr64(d0, 26);
        d0 = core.simdAnd(d0, mask);
        d1 = core.simdAdd64(d1, c);
        c = core.simdShr64(d4, 26);
        d4 = core.simdAnd(d4, mask);
        d0 = core.simdAdd64(d0, core.simdAdd64(c, core.simdShl64(c, 2)));
        c = core.simdShr64(d1, 26);
        d1 = core.simdAnd(d1, mask);
        d2 = core.simdAdd64(d2, c);
        c = core.simdShr64(d0, 26);
        d0 = core.simdAnd(d0, mask);
        d1 = core.simdAdd64(d1, c);
        c = core.simdShr64(d2, 26);
        d2 = core.simdAnd(d2, mask);
        d3 = core.simdAdd64(d3, c);
        c = core.simdShr64(d3, 26);
        d3 = core.simdAnd(d3, mask);
        d4 = core.simdAdd64(d4, c);
        h0 = d0;
        h1 = d1;
        h2 = d2;
        h3 = d3;
        h4 = d4;
        g += 1;
    }
    // the lanes summed, then carried all the way round, back to base 2^64
    var l0 = polyLaneSum(h0);
    var l1 = polyLaneSum(h1);
    var l2 = polyLaneSum(h2);
    var l3 = polyLaneSum(h3);
    var l4 = polyLaneSum(h4);
    l1 += l0 >> 26;
    l0 &= POLY_M26;
    l2 += l1 >> 26;
    l1 &= POLY_M26;
    l3 += l2 >> 26;
    l2 &= POLY_M26;
    l4 += l3 >> 26;
    l3 &= POLY_M26;
    l0 += (l4 >> 26) * 5;
    l4 &= POLY_M26;
    l1 += l0 >> 26;
    l0 &= POLY_M26;
    l2 += l1 >> 26;
    l1 &= POLY_M26;
    l3 += l2 >> 26;
    l2 &= POLY_M26;
    l4 += l3 >> 26;
    l3 &= POLY_M26;
    st[0] = l0 | (l1 << 26) | (l2 << 52);
    st[1] = (l2 >> 12) | (l3 << 14) | (l4 << 40);
    st[2] = l4 >> 24;
}

// polyLaneSum is the sum of v's four lanes.
fn polyLaneSum(u64x4 v) : u64 unsafe {
    var [4]u64 a;
    let ap = mem.cast<u64>(mem.addr(a));
    core.simdStore(mem.cast<u8>(ap), v);
    ap[0] + ap[1] + ap[2] + ap[3]
}

// poly1305 returns the 16-byte tag of data under a 32-byte one-time key.
fn poly1305(view List<u8> key, view List<u8> data) : List<u8> ! CryptoError {
    var m = Poly1305.new(key)?;
    ref m.update(data);
    m.finish()
}
