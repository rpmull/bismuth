// u32x4: four u32 lanes that the compiler keeps in one SIMD register (SSE2
// on x86-64, NEON on arm64, simd128 on the web). Every operation works
// lane by lane, with u32's wrapping arithmetic; the methods are the
// core.simd* intrinsics.
// u8x16, i16x8 and i32x4 (below) are the same 16 bytes read as lanes of
// other widths and signedness (as* reinterprets one as another), u32x8,
// u8x32, i16x16 and i32x8 their 32-byte AVX2 forms (on arm64 pairs of
// NEON registers). u64x2 and u64x4 (further down) are two and four u64
// lanes, for multi-limb arithmetic.
//
// The 16-byte types need no CPU check: x86-64's baseline has SSE2, and
// their operations that would need SSSE3 or SSE4.1 are SSE2 sequences,
// all but u8x16.shuffle (pshufb), which runs only where u8x16.ssse3()
// says so; every AArch64 CPU has NEON, and the web's simd128 has them
// all. core.simdNative() is true where they are SIMD instructions (x86-64,
// arm64 and the web) and false where they are scalars, a compile-time
// constant, for code that keeps a scalar version for the latter. The
// 32-byte types need native() (AVX2), which asks CPUID once per process
// (simdFeatures), is always true on arm64 and false on the web.
//
//   var a = u32x4.load(p);                  // 16 bytes at p, any alignment
//   a = (a + b).xor(c).rotl(7);
//   a.store(q);

struct u32x4 {
    u32 x;
    u32 y;
    u32 z;
    u32 w;
}

impl u32x4 {
    fn new(u32 x, u32 y, u32 z, u32 w) : u32x4 { u32x4 { x: x, y: y, z: z, w: w } }
    fn splat(u32 s) : u32x4 { u32x4 { x: s, y: s, z: s, w: s } }

    // load reads 16 bytes at p as four little-endian u32s; store writes
    // them back.
    unsafe fn load(*u8 p) : u32x4 { core.simdLoad<u32x4>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move the 16 bytes down (toward byte 0) or up
    // by n bytes, 0 to 16, shifting in zeros (psrldq, pslldq; ext on
    // arm64): one instruction for a constant n. loadLo reads 8 bytes at p
    // into the low half, the high half zero; storeLo writes the low half's
    // 8 bytes (movq; ldr d and str d on arm64).
    @inline
    fn shrBytes(self, int n) : u32x4 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u32x4 { simdShlBytesBy(self, n) }
    unsafe fn loadLo(*u8 p) : u32x4 { core.simdLoad64<u32x4>(p) }
    unsafe fn storeLo(self, *u8 p) { core.simdStore64(p, self); }

    fn opAdd(self, u32x4 o) : u32x4 { core.simdAdd(self, o) }
    fn opSub(self, u32x4 o) : u32x4 { core.simdSub(self, o) }
    fn and(self, u32x4 o) : u32x4 { core.simdAnd(self, o) }
    fn or(self, u32x4 o) : u32x4 { core.simdOr(self, o) }
    fn xor(self, u32x4 o) : u32x4 { core.simdXor(self, o) }

    // shl, shr and rotl shift or rotate every lane by n bits (n mod 32; a
    // constant n compiles to one instruction per shift).
    fn shl(self, int n) : u32x4 { core.simdShl(self, n) }
    fn shr(self, int n) : u32x4 { core.simdShr(self, n) }
    fn rotl(self, int n) : u32x4 { core.simdRotl(self, n) }

    // zipLo is (a.x, b.x, a.y, b.y), zipHi (a.z, b.z, a.w, b.w), lo64
    // (a.x, a.y, b.x, b.y) and hi64 (a.z, a.w, b.z, b.w): with them four
    // vectors transpose as a 4x4 matrix of u32s.
    fn zipLo(self, u32x4 b) : u32x4 { core.simdZipLo(self, b) }
    fn zipHi(self, u32x4 b) : u32x4 { core.simdZipHi(self, b) }
    fn lo64(self, u32x4 b) : u32x4 { core.simdLo64(self, b) }
    fn hi64(self, u32x4 b) : u32x4 { core.simdHi64(self, b) }

    // * keeps the low 32 bits of each product; hadd adds adjacent lanes:
    // (a0+a1, a2+a3, b0+b1, b2+b3), wrapping (phaddd).
    fn opMul(self, u32x4 o) : u32x4 { core.simdMul32(self, o) }
    fn hadd(self, u32x4 o) : u32x4 { core.simdHadd32(self, o) }

    // eq, gt and lt compare lane by lane (unsigned), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    fn eq(self, u32x4 o) : u32x4 { core.simdEq32(self, o) }
    fn gt(self, u32x4 o) : u32x4 { core.simdGtU32(self, o) }
    fn lt(self, u32x4 o) : u32x4 { core.simdGtU32(o, self) }
    @inline
    fn min(self, u32x4 o) : u32x4 { core.simdMinU32(self, o) }
    @inline
    fn max(self, u32x4 o) : u32x4 { core.simdMaxU32(self, o) }
    fn blend(self, u32x4 o, u32x4 mask) : u32x4 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x16, asI16x8, asI32x4, asU64x2 reinterpret the same bits as
    // other lanes.
    fn asU8x16(self) : u8x16 { core.simdCast<u8x16>(self) }
    fn asI16x8(self) : i16x8 { core.simdCast<i16x8>(self) }
    fn asI32x4(self) : i32x4 { core.simdCast<i32x4>(self) }
    fn asU64x2(self) : u64x2 { core.simdCast<u64x2>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        core.fmt(ref b, self.x, spec);
        ref b.write(", ");
        core.fmt(ref b, self.y, spec);
        ref b.write(", ");
        core.fmt(ref b, self.z, spec);
        ref b.write(", ");
        core.fmt(ref b, self.w, spec);
        ref b.write(")");
    }
}

// u32x8: eight u32 lanes in one 256-bit register: AVX2's ymm on x86-64,
// which a baseline x86-64 CPU need not have, so code that uses it must
// only run when u32x8.native() is true (the instructions fault on a CPU
// without AVX2; on arm64, where native() is true, it is two NEON
// registers). The operations are u32x4's; zipLo, zipHi, lo64 and hi64 work
// within each 128-bit half (as AVX2's unpacks do), and lo128 and hi128
// join halves. The methods are marked inline: a 32-byte struct goes to a
// call through memory.
struct u32x8 {
    u32 a;
    u32 b;
    u32 c;
    u32 d;
    u32 e;
    u32 f;
    u32 g;
    u32 h;
}

impl u32x8 {
    @inline
    fn new(u32 a, u32 b, u32 c, u32 d, u32 e, u32 f, u32 g, u32 h) : u32x8 { u32x8 { a: a, b: b, c: c, d: d, e: e, f: f, g: g, h: h } }
    @inline
    fn splat(u32 s) : u32x8 { u32x8 { a: s, b: s, c: s, d: s, e: s, f: s, g: s, h: s } }

    // native reports whether the CPU running the program has AVX2 (and
    // the OS saves its registers): CPUID and XGETBV, asked once per
    // process (simdFeatures), so a call is a load and a test.
    fn native() : bool { simdFeatures() & SIMD_AVX2 != 0 }

    // load reads 32 bytes at p as eight little-endian u32s; store writes
    // them back.
    @inline
    unsafe fn load(*u8 p) : u32x8 { core.simdLoad<u32x8>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move each 128-bit half's 16 bytes down or up
    // by n bytes, 0 to 16, shifting in zeros (vpsrldq, vpslldq): one
    // instruction for a constant n.
    @inline
    fn shrBytes(self, int n) : u32x8 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u32x8 { simdShlBytesBy(self, n) }

    @inline
    fn opAdd(self, u32x8 o) : u32x8 { core.simdAdd(self, o) }
    @inline
    fn opSub(self, u32x8 o) : u32x8 { core.simdSub(self, o) }
    @inline
    fn and(self, u32x8 o) : u32x8 { core.simdAnd(self, o) }
    @inline
    fn or(self, u32x8 o) : u32x8 { core.simdOr(self, o) }
    @inline
    fn xor(self, u32x8 o) : u32x8 { core.simdXor(self, o) }

    @inline
    fn shl(self, int n) : u32x8 { core.simdShl(self, n) }
    @inline
    fn shr(self, int n) : u32x8 { core.simdShr(self, n) }
    @inline
    fn rotl(self, int n) : u32x8 { core.simdRotl(self, n) }

    // zipLo is (a0 b0 a1 b1 | a4 b4 a5 b5), zipHi (a2 b2 a3 b3 | a6 b6 a7
    // b7), lo64 (a0 a1 b0 b1 | a4 a5 b4 b5), hi64 (a2 a3 b2 b3 | a6 a7 b6
    // b7); lo128 is (a0..a3 | b0..b3) and hi128 (a4..a7 | b4..b7).
    @inline
    fn zipLo(self, u32x8 o) : u32x8 { core.simdZipLo(self, o) }
    @inline
    fn zipHi(self, u32x8 o) : u32x8 { core.simdZipHi(self, o) }
    @inline
    fn lo64(self, u32x8 o) : u32x8 { core.simdLo64(self, o) }
    @inline
    fn hi64(self, u32x8 o) : u32x8 { core.simdHi64(self, o) }
    @inline
    fn lo128(self, u32x8 o) : u32x8 { core.simdLo128(self, o) }
    @inline
    fn hi128(self, u32x8 o) : u32x8 { core.simdHi128(self, o) }

    // * keeps the low 32 bits of each product; hadd adds adjacent lanes
    // within each 128-bit half (vphaddd).
    @inline
    fn opMul(self, u32x8 o) : u32x8 { core.simdMul32(self, o) }
    @inline
    fn hadd(self, u32x8 o) : u32x8 { core.simdHadd32(self, o) }

    // eq, gt and lt compare lane by lane (unsigned), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    @inline
    fn eq(self, u32x8 o) : u32x8 { core.simdEq32(self, o) }
    @inline
    fn gt(self, u32x8 o) : u32x8 { core.simdGtU32(self, o) }
    @inline
    fn lt(self, u32x8 o) : u32x8 { core.simdGtU32(o, self) }
    @inline
    fn min(self, u32x8 o) : u32x8 { core.simdMinU32(self, o) }
    @inline
    fn max(self, u32x8 o) : u32x8 { core.simdMaxU32(self, o) }
    @inline
    fn blend(self, u32x8 o, u32x8 mask) : u32x8 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x32, asI16x16, asI32x8, asU64x4 reinterpret the same bits as
    // other lanes.
    @inline
    fn asU8x32(self) : u8x32 { core.simdCast<u8x32>(self) }
    @inline
    fn asI16x16(self) : i16x16 { core.simdCast<i16x16>(self) }
    @inline
    fn asI32x8(self) : i32x8 { core.simdCast<i32x8>(self) }
    @inline
    fn asU64x4(self) : u64x4 { core.simdCast<u64x4>(self) }

    // lo and hi are the low and high 128-bit halves (hi().store(p) stores
    // one), withLo and withHi replace one, join makes one of two.
    @inline
    fn lo(self) : u32x4 { core.simdGetLo<u32x4>(self) }
    @inline
    fn hi(self) : u32x4 { core.simdGetHi<u32x4>(self) }
    @inline
    fn withLo(self, u32x4 h) : u32x8 { core.simdSetLo(self, h) }
    @inline
    fn withHi(self, u32x4 h) : u32x8 { core.simdSetHi(self, h) }
    @inline
    fn join(u32x4 lo, u32x4 hi) : u32x8 { core.simdJoin<u32x8>(lo, hi) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        core.fmt(ref b, self.a, spec);
        for x in [self.b, self.c, self.d, self.e, self.f, self.g, self.h] {
            ref b.write(", ");
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// simdShrBytesBy and simdShlBytesBy are the types' shrBytes and
// shlBytes: core.simdShrBytes and core.simdShlBytes take the count as
// the instruction's immediate, a constant, so n picks the call; inlined
// with a constant n, they are that one instruction.
@inline
priv fn simdShrBytesBy<T>(T a, int n) : T {
    match n {
        0 => a,
        1 => core.simdShrBytes(a, 1),
        2 => core.simdShrBytes(a, 2),
        3 => core.simdShrBytes(a, 3),
        4 => core.simdShrBytes(a, 4),
        5 => core.simdShrBytes(a, 5),
        6 => core.simdShrBytes(a, 6),
        7 => core.simdShrBytes(a, 7),
        8 => core.simdShrBytes(a, 8),
        9 => core.simdShrBytes(a, 9),
        10 => core.simdShrBytes(a, 10),
        11 => core.simdShrBytes(a, 11),
        12 => core.simdShrBytes(a, 12),
        13 => core.simdShrBytes(a, 13),
        14 => core.simdShrBytes(a, 14),
        15 => core.simdShrBytes(a, 15),
        16 => core.simdShrBytes(a, 16),
        _ => {
            panic("shrBytes: {n} is not a byte count 0..16");
            a
        },
    }
}

@inline
priv fn simdShlBytesBy<T>(T a, int n) : T {
    match n {
        0 => a,
        1 => core.simdShlBytes(a, 1),
        2 => core.simdShlBytes(a, 2),
        3 => core.simdShlBytes(a, 3),
        4 => core.simdShlBytes(a, 4),
        5 => core.simdShlBytes(a, 5),
        6 => core.simdShlBytes(a, 6),
        7 => core.simdShlBytes(a, 7),
        8 => core.simdShlBytes(a, 8),
        9 => core.simdShlBytes(a, 9),
        10 => core.simdShlBytes(a, 10),
        11 => core.simdShlBytes(a, 11),
        12 => core.simdShlBytes(a, 12),
        13 => core.simdShlBytes(a, 13),
        14 => core.simdShlBytes(a, 14),
        15 => core.simdShlBytes(a, 15),
        16 => core.simdShlBytes(a, 16),
        _ => {
            panic("shlBytes: {n} is not a byte count 0..16");
            a
        },
    }
}

// simdB4 packs four bytes into a little-endian word, simdH2 two i16s.
priv fn simdB4(u8 a, u8 b, u8 c, u8 d) : u32 { u32(a) | (u32(b) << 8) | (u32(c) << 16) | (u32(d) << 24) }

priv fn simdH2(i16 a, i16 b) : u32 { (u32.wrap(a) & 65535) | (u32.wrap(b) << 16) }

// simdFeatures is what CPUID says of the SIMD units (SIMD_SSSE3,
// SIMD_AVX2), asked once per process: the answer is kept in a static
// word, with SIMD_KNOWN set so that 0 means not asked yet. On arm64
// (SIMD_NEON, simd_arm64.bi) it is all of them: every AArch64 CPU has
// NEON, which the 16-byte types are, and the 32-byte ones are pairs of
// its registers.
const SIMD_SSSE3 = 1;
const SIMD_AVX2 = 2;
const SIMD_KNOWN = 4;

priv fn simdFeatures() : int unsafe {
    let f = core.atomicLoad(core.static<int>("core.simd.features"));
    if f != 0 { return f; }
    simdDetect()
}

@noinline
priv fn simdDetect() : int unsafe {
    var f = SIMD_KNOWN;
    if SIMD_NEON {
        f = f | SIMD_SSSE3 | SIMD_AVX2;
    } else if core.simdNative() && core.cpuid(0, 0, 0) >= 1 {
        // leaf 1 ecx: SSSE3 (9), OSXSAVE (27) and AVX (28); XCR0: the xmm
        // and ymm state (bits 1 and 2); leaf 7 ebx: AVX2 (5)
        let c1 = core.cpuid(1, 0, 2);
        if (c1 >> 9) & 1 == 1 { f = f | SIMD_SSSE3; }
        if core.cpuid(0, 0, 0) >= 7 && (c1 >> 27) & 3 == 3 && core.xgetbv(0) & 6 == 6 && (core.cpuid(7, 0, 1) >> 5) & 1 == 1 { f = f | SIMD_AVX2; }
    }
    // racing callers store the same answer
    core.atomicStore(core.static<int>("core.simd.features"), f);
    f
}

// u8x16: sixteen u8 lanes in one 128-bit SIMD register, as u32x4 (SSE2
// on x86-64, no CPU check but for shuffle; NEON on arm64): byte i of
// the 16 that load and store move is lane i. Arithmetic wraps unless
// named Sat.
struct u8x16 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
}

impl u8x16 {
    fn splat(u8 s) : u8x16 {
        let w = u32(s) * 16843009;
        u8x16 { w0: w, w1: w, w2: w, w3: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([16]u8 a) : u8x16 {
        u8x16 {
            w0: simdB4(a[0], a[1], a[2], a[3]),
            w1: simdB4(a[4], a[5], a[6], a[7]),
            w2: simdB4(a[8], a[9], a[10], a[11]),
            w3: simdB4(a[12], a[13], a[14], a[15])
        }
    }

    fn toArray(self) : [16]u8 {
        var [16]u8 a;
        let ws = [self.w0, self.w1, self.w2, self.w3];
        for k in 0..4 {
            for j in 0..4 { a[4 * k + j] = u8.wrap(ws[k] >> (8 * j)); }
        }
        a
    }

    fn get(self, int i) : u8 { self.toArray()[i] }

    // load reads 16 bytes at p (any alignment), store writes them.
    unsafe fn load(*u8 p) : u8x16 { core.simdLoad<u8x16>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move the 16 bytes down (toward byte 0) or up
    // by n bytes, 0 to 16, shifting in zeros (psrldq, pslldq; ext on
    // arm64): one instruction for a constant n. loadLo reads 8 bytes at p
    // into the low half, the high half zero; storeLo writes the low half's
    // 8 bytes (movq; ldr d and str d on arm64).
    @inline
    fn shrBytes(self, int n) : u8x16 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u8x16 { simdShlBytesBy(self, n) }
    unsafe fn loadLo(*u8 p) : u8x16 { core.simdLoad64<u8x16>(p) }
    unsafe fn storeLo(self, *u8 p) { core.simdStore64(p, self); }

    fn opAdd(self, u8x16 o) : u8x16 { core.simdAdd8(self, o) }
    fn opSub(self, u8x16 o) : u8x16 { core.simdSub8(self, o) }
    fn and(self, u8x16 o) : u8x16 { core.simdAnd(self, o) }
    fn or(self, u8x16 o) : u8x16 { core.simdOr(self, o) }
    fn xor(self, u8x16 o) : u8x16 { core.simdXor(self, o) }

    // addSat and subSat add and subtract clamping to 0..255; sad is the
    // sum of the absolute differences of each eight bytes: lanes 0 and 2 of
    // the u32x4 hold the sums of bytes 0..7 and 8..15, the other lanes 0.
    fn addSat(self, u8x16 o) : u8x16 { core.simdAddSatU8(self, o) }
    fn subSat(self, u8x16 o) : u8x16 { core.simdSubSatU8(self, o) }
    fn sad(self, u8x16 o) : u32x4 { core.simdCast<u32x4>(core.simdSadU8(self, o)) }

    // zipLo interleaves the low eight bytes of self and o (a0 b0 a1 b1 ...),
    // zipHi the high eight.
    fn zipLo(self, u8x16 o) : u8x16 { core.simdZipLo8(self, o) }
    fn zipHi(self, u8x16 o) : u8x16 { core.simdZipHi8(self, o) }

    // shuffle looks bytes up in self as a 16-entry table: lane i is
    // self[idx[i] & 15], or 0 where idx[i] >= 128 (pshufb). It is SSSE3,
    // which baseline x86-64 need not have: call it only where ssse3() is
    // true. ssse3 asks CPUID once per process; on arm64 (tbl) and wasm32
    // (i8x16.swizzle) it is a compile-time true (SIMD_SHUFFLE).
    fn shuffle(self, u8x16 idx) : u8x16 { core.simdShuffle8(self, idx) }
    fn ssse3() : bool { SIMD_SHUFFLE || !core.simdNative() || simdFeatures() & SIMD_SSSE3 != 0 }

    // widenLo and widenHi zero-extend bytes 0..7 or 8..15 to 16 bits.
    fn widenLo(self) : i16x8 { core.simdCast<i16x8>(core.simdZipLo8(self, u8x16.splat(0))) }
    fn widenHi(self) : i16x8 { core.simdCast<i16x8>(core.simdZipHi8(self, u8x16.splat(0))) }

    // eq, gt and lt compare lane by lane (unsigned), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    fn eq(self, u8x16 o) : u8x16 { core.simdEq8(self, o) }
    fn gt(self, u8x16 o) : u8x16 { core.simdGtU8(self, o) }
    fn lt(self, u8x16 o) : u8x16 { core.simdGtU8(o, self) }
    @inline
    fn min(self, u8x16 o) : u8x16 { core.simdMinU8(self, o) }
    @inline
    fn max(self, u8x16 o) : u8x16 { core.simdMaxU8(self, o) }
    fn blend(self, u8x16 o, u8x16 mask) : u8x16 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asI16x8, asI32x4, asU32x4 reinterpret the same bits as other lanes.
    fn asI16x8(self) : i16x8 { core.simdCast<i16x8>(self) }
    fn asI32x4(self) : i32x4 { core.simdCast<i32x4>(self) }
    fn asU32x4(self) : u32x4 { core.simdCast<u32x4>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// i16x8: eight i16 lanes in one 128-bit SIMD register, as u32x4.
struct i16x8 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
}

impl i16x8 {
    fn new(i16 l0, i16 l1, i16 l2, i16 l3, i16 l4, i16 l5, i16 l6, i16 l7) : i16x8 { i16x8.fromArray([l0, l1, l2, l3, l4, l5, l6, l7]) }

    fn splat(i16 s) : i16x8 {
        let w = (u32.wrap(s) & 65535) * 65537;
        i16x8 { w0: w, w1: w, w2: w, w3: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([8]i16 a) : i16x8 {
        i16x8 {
            w0: simdH2(a[0], a[1]),
            w1: simdH2(a[2], a[3]),
            w2: simdH2(a[4], a[5]),
            w3: simdH2(a[6], a[7])
        }
    }

    fn toArray(self) : [8]i16 {
        var [8]i16 a;
        let ws = [self.w0, self.w1, self.w2, self.w3];
        for k in 0..4 {
            for j in 0..2 { a[2 * k + j] = i16.wrap(ws[k] >> (16 * j)); }
        }
        a
    }

    fn get(self, int i) : i16 { self.toArray()[i] }

    // load reads 16 bytes at p (any alignment), store writes them.
    unsafe fn load(*u8 p) : i16x8 { core.simdLoad<i16x8>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move the 16 bytes down (toward byte 0) or up
    // by n bytes, 0 to 16, shifting in zeros (psrldq, pslldq; ext on
    // arm64): one instruction for a constant n. loadLo reads 8 bytes at p
    // into the low half, the high half zero; storeLo writes the low half's
    // 8 bytes (movq; ldr d and str d on arm64).
    @inline
    fn shrBytes(self, int n) : i16x8 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : i16x8 { simdShlBytesBy(self, n) }
    unsafe fn loadLo(*u8 p) : i16x8 { core.simdLoad64<i16x8>(p) }
    unsafe fn storeLo(self, *u8 p) { core.simdStore64(p, self); }

    fn opAdd(self, i16x8 o) : i16x8 { core.simdAdd16(self, o) }
    fn opSub(self, i16x8 o) : i16x8 { core.simdSub16(self, o) }
    fn and(self, i16x8 o) : i16x8 { core.simdAnd(self, o) }
    fn or(self, i16x8 o) : i16x8 { core.simdOr(self, o) }
    fn xor(self, i16x8 o) : i16x8 { core.simdXor(self, o) }

    // addSat and subSat clamp to -32768..32767; * keeps the low 16 bits
    // of each product, mulHi the high 16 (signed); madd multiplies lanes
    // and adds each pair of products into a 32-bit lane (lane i of the
    // i32x4 is a[2i] * b[2i] + a[2i+1] * b[2i+1]); abs of -32768 is -32768.
    fn addSat(self, i16x8 o) : i16x8 { core.simdAddSatS16(self, o) }
    fn subSat(self, i16x8 o) : i16x8 { core.simdSubSatS16(self, o) }
    fn opMul(self, i16x8 o) : i16x8 { core.simdMul16(self, o) }
    fn mulHi(self, i16x8 o) : i16x8 { core.simdMulHiS16(self, o) }
    fn madd(self, i16x8 o) : i32x4 { core.simdCast<i32x4>(core.simdMadd16(self, o)) }
    @inline
    fn abs(self) : i16x8 { core.simdAbs16(self) }

    // sign is self's lanes negated where o's are negative, 0 where o's are
    // 0, else as they are (psignw); hadd adds adjacent lanes, self's then
    // o's: (a0+a1, a2+a3, a4+a5, a6+a7, b0+b1, ...), wrapping (phaddw).
    fn sign(self, i16x8 o) : i16x8 { core.simdSignS16(self, o) }
    fn hadd(self, i16x8 o) : i16x8 { core.simdHadd16(self, o) }

    // shl, shr (logical) and sra (arithmetic) shift every lane by n bits
    // (n mod 16).
    fn shl(self, int n) : i16x8 { core.simdShl16(self, n) }
    fn shr(self, int n) : i16x8 { core.simdShr16(self, n) }
    fn sra(self, int n) : i16x8 { core.simdSra16(self, n) }

    // packU8 narrows self's lanes, then o's, to bytes, clamping to 0..255;
    // zipLo interleaves the low four lanes of self and o (a0 b0 a1 b1 ...),
    // zipHi the high four.
    fn packU8(self, i16x8 o) : u8x16 { core.simdCast<u8x16>(core.simdPackU16(self, o)) }
    fn zipLo(self, i16x8 o) : i16x8 { core.simdZipLo16(self, o) }
    fn zipHi(self, i16x8 o) : i16x8 { core.simdZipHi16(self, o) }

    // widenLo and widenHi sign-extend lanes 0..3 or 4..7 to 32 bits.
    fn widenLo(self) : i32x4 { core.simdSra(core.simdCast<i32x4>(core.simdZipLo16(self, self)), 16) }
    fn widenHi(self) : i32x4 { core.simdSra(core.simdCast<i32x4>(core.simdZipHi16(self, self)), 16) }

    // eq, gt and lt compare lane by lane (signed), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    fn eq(self, i16x8 o) : i16x8 { core.simdEq16(self, o) }
    fn gt(self, i16x8 o) : i16x8 { core.simdGtS16(self, o) }
    fn lt(self, i16x8 o) : i16x8 { core.simdGtS16(o, self) }
    @inline
    fn min(self, i16x8 o) : i16x8 { core.simdMinS16(self, o) }
    @inline
    fn max(self, i16x8 o) : i16x8 { core.simdMaxS16(self, o) }
    fn blend(self, i16x8 o, i16x8 mask) : i16x8 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x16, asI32x4, asU32x4 reinterpret the same bits as other lanes.
    fn asU8x16(self) : u8x16 { core.simdCast<u8x16>(self) }
    fn asI32x4(self) : i32x4 { core.simdCast<i32x4>(self) }
    fn asU32x4(self) : u32x4 { core.simdCast<u32x4>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// i32x4: four i32 lanes in one 128-bit SIMD register, as u32x4, with
// signed compares, min and max.
struct i32x4 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
}

impl i32x4 {
    fn new(i32 x, i32 y, i32 z, i32 w) : i32x4 { i32x4.fromArray([x, y, z, w]) }

    fn splat(i32 s) : i32x4 {
        let w = u32.wrap(s);
        i32x4 { w0: w, w1: w, w2: w, w3: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([4]i32 a) : i32x4 {
        i32x4 {
            w0: u32.wrap(a[0]),
            w1: u32.wrap(a[1]),
            w2: u32.wrap(a[2]),
            w3: u32.wrap(a[3])
        }
    }

    fn toArray(self) : [4]i32 {
        var [4]i32 a;
        let ws = [self.w0, self.w1, self.w2, self.w3];
        for k in 0..4 { a[k] = i32.wrap(ws[k]); }
        a
    }

    fn get(self, int i) : i32 { self.toArray()[i] }

    // load reads 16 bytes at p (any alignment), store writes them.
    unsafe fn load(*u8 p) : i32x4 { core.simdLoad<i32x4>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move the 16 bytes down (toward byte 0) or up
    // by n bytes, 0 to 16, shifting in zeros (psrldq, pslldq; ext on
    // arm64): one instruction for a constant n. loadLo reads 8 bytes at p
    // into the low half, the high half zero; storeLo writes the low half's
    // 8 bytes (movq; ldr d and str d on arm64).
    @inline
    fn shrBytes(self, int n) : i32x4 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : i32x4 { simdShlBytesBy(self, n) }
    unsafe fn loadLo(*u8 p) : i32x4 { core.simdLoad64<i32x4>(p) }
    unsafe fn storeLo(self, *u8 p) { core.simdStore64(p, self); }

    fn opAdd(self, i32x4 o) : i32x4 { core.simdAdd(self, o) }
    fn opSub(self, i32x4 o) : i32x4 { core.simdSub(self, o) }
    fn and(self, i32x4 o) : i32x4 { core.simdAnd(self, o) }
    fn or(self, i32x4 o) : i32x4 { core.simdOr(self, o) }
    fn xor(self, i32x4 o) : i32x4 { core.simdXor(self, o) }

    // * keeps the low 32 bits of each product; abs of i32.min is i32.min;
    // shl, shr (logical) and sra (arithmetic) shift every lane by n bits
    // (n mod 32).
    fn opMul(self, i32x4 o) : i32x4 { core.simdMul32(self, o) }
    @inline
    fn abs(self) : i32x4 { core.simdAbs32(self) }

    // sign is self's lanes negated where o's are negative, 0 where o's are
    // 0, else as they are (psignd); hadd adds adjacent lanes: (a0+a1,
    // a2+a3, b0+b1, b2+b3), wrapping (phaddd).
    fn sign(self, i32x4 o) : i32x4 { core.simdSignS32(self, o) }
    fn hadd(self, i32x4 o) : i32x4 { core.simdHadd32(self, o) }
    fn shl(self, int n) : i32x4 { core.simdShl(self, n) }
    fn shr(self, int n) : i32x4 { core.simdShr(self, n) }
    fn sra(self, int n) : i32x4 { core.simdSra(self, n) }

    // pack narrows self's lanes, then o's, to 16 bits, clamping to
    // -32768..32767; zipLo is (a0 b0 a1 b1), zipHi (a2 b2 a3 b3).
    fn pack(self, i32x4 o) : i16x8 { core.simdCast<i16x8>(core.simdPackS32(self, o)) }
    fn zipLo(self, i32x4 o) : i32x4 { core.simdZipLo(self, o) }
    fn zipHi(self, i32x4 o) : i32x4 { core.simdZipHi(self, o) }

    // eq, gt and lt compare lane by lane (signed), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    fn eq(self, i32x4 o) : i32x4 { core.simdEq32(self, o) }
    fn gt(self, i32x4 o) : i32x4 { core.simdGtS32(self, o) }
    fn lt(self, i32x4 o) : i32x4 { core.simdGtS32(o, self) }
    @inline
    fn min(self, i32x4 o) : i32x4 { core.simdMinS32(self, o) }
    @inline
    fn max(self, i32x4 o) : i32x4 { core.simdMaxS32(self, o) }
    fn blend(self, i32x4 o, i32x4 mask) : i32x4 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x16, asI16x8, asU32x4 reinterpret the same bits as other lanes.
    fn asU8x16(self) : u8x16 { core.simdCast<u8x16>(self) }
    fn asI16x8(self) : i16x8 { core.simdCast<i16x8>(self) }
    fn asU32x4(self) : u32x4 { core.simdCast<u32x4>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// u8x32: thirty-two u8 lanes in one AVX2 ymm register, as u32x8: only
// for code that runs when native() (u32x8.native) is true. Its zips,
// sad and packs work within each 128-bit half, as AVX2's do.
struct u8x32 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
    priv u32 w4;
    priv u32 w5;
    priv u32 w6;
    priv u32 w7;
}

impl u8x32 {
    @inline
    fn splat(u8 s) : u8x32 {
        let w = u32(s) * 16843009;
        u8x32 { w0: w, w1: w, w2: w, w3: w, w4: w, w5: w, w6: w, w7: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([32]u8 a) : u8x32 {
        u8x32 {
            w0: simdB4(a[0], a[1], a[2], a[3]),
            w1: simdB4(a[4], a[5], a[6], a[7]),
            w2: simdB4(a[8], a[9], a[10], a[11]),
            w3: simdB4(a[12], a[13], a[14], a[15]),
            w4: simdB4(a[16], a[17], a[18], a[19]),
            w5: simdB4(a[20], a[21], a[22], a[23]),
            w6: simdB4(a[24], a[25], a[26], a[27]),
            w7: simdB4(a[28], a[29], a[30], a[31])
        }
    }

    fn toArray(self) : [32]u8 {
        var [32]u8 a;
        let ws = [self.w0, self.w1, self.w2, self.w3, self.w4, self.w5, self.w6, self.w7];
        for k in 0..8 {
            for j in 0..4 { a[4 * k + j] = u8.wrap(ws[k] >> (8 * j)); }
        }
        a
    }

    fn get(self, int i) : u8 { self.toArray()[i] }

    // load reads 32 bytes at p (any alignment), store writes them.
    @inline
    unsafe fn load(*u8 p) : u8x32 { core.simdLoad<u8x32>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move each 128-bit half's 16 bytes down or up
    // by n bytes, 0 to 16, shifting in zeros (vpsrldq, vpslldq): one
    // instruction for a constant n.
    @inline
    fn shrBytes(self, int n) : u8x32 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u8x32 { simdShlBytesBy(self, n) }

    // native reports whether the CPU has AVX2 (u32x8.native); lo and hi
    // are the low and high 128-bit halves, withLo and withHi replace one,
    // join makes one of two.
    fn native() : bool { u32x8.native() }
    @inline
    fn lo(self) : u8x16 { core.simdGetLo<u8x16>(self) }
    @inline
    fn hi(self) : u8x16 { core.simdGetHi<u8x16>(self) }
    @inline
    fn withLo(self, u8x16 h) : u8x32 { core.simdSetLo(self, h) }
    @inline
    fn withHi(self, u8x16 h) : u8x32 { core.simdSetHi(self, h) }
    @inline
    fn join(u8x16 lo, u8x16 hi) : u8x32 { core.simdJoin<u8x32>(lo, hi) }

    @inline
    fn opAdd(self, u8x32 o) : u8x32 { core.simdAdd8(self, o) }
    @inline
    fn opSub(self, u8x32 o) : u8x32 { core.simdSub8(self, o) }
    @inline
    fn and(self, u8x32 o) : u8x32 { core.simdAnd(self, o) }
    @inline
    fn or(self, u8x32 o) : u8x32 { core.simdOr(self, o) }
    @inline
    fn xor(self, u8x32 o) : u8x32 { core.simdXor(self, o) }

    // addSat and subSat add and subtract clamping to 0..255; sad is the
    // sum of the absolute differences of each eight bytes: lanes 0, 2, 4 and 6 of
    // the u32x8 hold the sums of bytes 0..7, 8..15, 16..23 and 24..31, the other lanes 0.
    @inline
    fn addSat(self, u8x32 o) : u8x32 { core.simdAddSatU8(self, o) }
    @inline
    fn subSat(self, u8x32 o) : u8x32 { core.simdSubSatU8(self, o) }
    @inline
    fn sad(self, u8x32 o) : u32x8 { core.simdCast<u32x8>(core.simdSadU8(self, o)) }

    // zipLo interleaves the low eight bytes of self and o (a0 b0 a1 b1 ...),
    // zipHi the high eight (within each 128-bit half).
    @inline
    fn zipLo(self, u8x32 o) : u8x32 { core.simdZipLo8(self, o) }
    @inline
    fn zipHi(self, u8x32 o) : u8x32 { core.simdZipHi8(self, o) }

    // shuffle looks bytes up in each 128-bit half of self as a 16-entry
    // table: lane i is self[16h + (idx[i] & 15)] for i in half h, or 0
    // where idx[i] >= 128 (vpshufb).
    @inline
    fn shuffle(self, u8x32 idx) : u8x32 { core.simdShuffle8(self, idx) }

    // eq, gt and lt compare lane by lane (unsigned), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    @inline
    fn eq(self, u8x32 o) : u8x32 { core.simdEq8(self, o) }
    @inline
    fn gt(self, u8x32 o) : u8x32 { core.simdGtU8(self, o) }
    @inline
    fn lt(self, u8x32 o) : u8x32 { core.simdGtU8(o, self) }
    @inline
    fn min(self, u8x32 o) : u8x32 { core.simdMinU8(self, o) }
    @inline
    fn max(self, u8x32 o) : u8x32 { core.simdMaxU8(self, o) }
    @inline
    fn blend(self, u8x32 o, u8x32 mask) : u8x32 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asI16x16, asI32x8, asU32x8 reinterpret the same bits as other lanes.
    @inline
    fn asI16x16(self) : i16x16 { core.simdCast<i16x16>(self) }
    @inline
    fn asI32x8(self) : i32x8 { core.simdCast<i32x8>(self) }
    @inline
    fn asU32x8(self) : u32x8 { core.simdCast<u32x8>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// i16x16: sixteen i16 lanes in one AVX2 ymm register, as u32x8 (only
// after native() said so); zips, packs and madd within each 128-bit half.
struct i16x16 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
    priv u32 w4;
    priv u32 w5;
    priv u32 w6;
    priv u32 w7;
}

impl i16x16 {
    @inline
    fn splat(i16 s) : i16x16 {
        let w = (u32.wrap(s) & 65535) * 65537;
        i16x16 { w0: w, w1: w, w2: w, w3: w, w4: w, w5: w, w6: w, w7: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([16]i16 a) : i16x16 {
        i16x16 {
            w0: simdH2(a[0], a[1]),
            w1: simdH2(a[2], a[3]),
            w2: simdH2(a[4], a[5]),
            w3: simdH2(a[6], a[7]),
            w4: simdH2(a[8], a[9]),
            w5: simdH2(a[10], a[11]),
            w6: simdH2(a[12], a[13]),
            w7: simdH2(a[14], a[15])
        }
    }

    fn toArray(self) : [16]i16 {
        var [16]i16 a;
        let ws = [self.w0, self.w1, self.w2, self.w3, self.w4, self.w5, self.w6, self.w7];
        for k in 0..8 {
            for j in 0..2 { a[2 * k + j] = i16.wrap(ws[k] >> (16 * j)); }
        }
        a
    }

    fn get(self, int i) : i16 { self.toArray()[i] }

    // load reads 32 bytes at p (any alignment), store writes them.
    @inline
    unsafe fn load(*u8 p) : i16x16 { core.simdLoad<i16x16>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move each 128-bit half's 16 bytes down or up
    // by n bytes, 0 to 16, shifting in zeros (vpsrldq, vpslldq): one
    // instruction for a constant n.
    @inline
    fn shrBytes(self, int n) : i16x16 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : i16x16 { simdShlBytesBy(self, n) }

    // native reports whether the CPU has AVX2 (u32x8.native); lo and hi
    // are the low and high 128-bit halves, withLo and withHi replace one,
    // join makes one of two.
    fn native() : bool { u32x8.native() }
    @inline
    fn lo(self) : i16x8 { core.simdGetLo<i16x8>(self) }
    @inline
    fn hi(self) : i16x8 { core.simdGetHi<i16x8>(self) }
    @inline
    fn withLo(self, i16x8 h) : i16x16 { core.simdSetLo(self, h) }
    @inline
    fn withHi(self, i16x8 h) : i16x16 { core.simdSetHi(self, h) }
    @inline
    fn join(i16x8 lo, i16x8 hi) : i16x16 { core.simdJoin<i16x16>(lo, hi) }

    @inline
    fn opAdd(self, i16x16 o) : i16x16 { core.simdAdd16(self, o) }
    @inline
    fn opSub(self, i16x16 o) : i16x16 { core.simdSub16(self, o) }
    @inline
    fn and(self, i16x16 o) : i16x16 { core.simdAnd(self, o) }
    @inline
    fn or(self, i16x16 o) : i16x16 { core.simdOr(self, o) }
    @inline
    fn xor(self, i16x16 o) : i16x16 { core.simdXor(self, o) }

    // addSat and subSat clamp to -32768..32767; * keeps the low 16 bits
    // of each product, mulHi the high 16 (signed); madd multiplies lanes
    // and adds each pair of products into a 32-bit lane (lane i of the
    // i32x8 is a[2i] * b[2i] + a[2i+1] * b[2i+1]); abs of -32768 is -32768.
    @inline
    fn addSat(self, i16x16 o) : i16x16 { core.simdAddSatS16(self, o) }
    @inline
    fn subSat(self, i16x16 o) : i16x16 { core.simdSubSatS16(self, o) }
    @inline
    fn opMul(self, i16x16 o) : i16x16 { core.simdMul16(self, o) }
    @inline
    fn mulHi(self, i16x16 o) : i16x16 { core.simdMulHiS16(self, o) }
    @inline
    fn madd(self, i16x16 o) : i32x8 { core.simdCast<i32x8>(core.simdMadd16(self, o)) }
    @inline
    fn abs(self) : i16x16 { core.simdAbs16(self) }

    // sign and hadd are i16x8's; hadd within each 128-bit half.
    @inline
    fn sign(self, i16x16 o) : i16x16 { core.simdSignS16(self, o) }
    @inline
    fn hadd(self, i16x16 o) : i16x16 { core.simdHadd16(self, o) }

    // shl, shr (logical) and sra (arithmetic) shift every lane by n bits
    // (n mod 16).
    @inline
    fn shl(self, int n) : i16x16 { core.simdShl16(self, n) }
    @inline
    fn shr(self, int n) : i16x16 { core.simdShr16(self, n) }
    @inline
    fn sra(self, int n) : i16x16 { core.simdSra16(self, n) }

    // packU8 narrows self's lanes, then o's, to bytes, clamping to 0..255 (within each 128-bit half);
    // zipLo interleaves the low four lanes of self and o (a0 b0 a1 b1 ...),
    // zipHi the high four (within each 128-bit half).
    @inline
    fn packU8(self, i16x16 o) : u8x32 { core.simdCast<u8x32>(core.simdPackU16(self, o)) }
    @inline
    fn zipLo(self, i16x16 o) : i16x16 { core.simdZipLo16(self, o) }
    @inline
    fn zipHi(self, i16x16 o) : i16x16 { core.simdZipHi16(self, o) }

    // eq, gt and lt compare lane by lane (signed), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    @inline
    fn eq(self, i16x16 o) : i16x16 { core.simdEq16(self, o) }
    @inline
    fn gt(self, i16x16 o) : i16x16 { core.simdGtS16(self, o) }
    @inline
    fn lt(self, i16x16 o) : i16x16 { core.simdGtS16(o, self) }
    @inline
    fn min(self, i16x16 o) : i16x16 { core.simdMinS16(self, o) }
    @inline
    fn max(self, i16x16 o) : i16x16 { core.simdMaxS16(self, o) }
    @inline
    fn blend(self, i16x16 o, i16x16 mask) : i16x16 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x32, asI32x8, asU32x8 reinterpret the same bits as other lanes.
    @inline
    fn asU8x32(self) : u8x32 { core.simdCast<u8x32>(self) }
    @inline
    fn asI32x8(self) : i32x8 { core.simdCast<i32x8>(self) }
    @inline
    fn asU32x8(self) : u32x8 { core.simdCast<u32x8>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// i32x8: eight i32 lanes in one AVX2 ymm register, as u32x8 (only after
// native() said so).
struct i32x8 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
    priv u32 w4;
    priv u32 w5;
    priv u32 w6;
    priv u32 w7;
}

impl i32x8 {
    @inline
    fn new(i32 l0, i32 l1, i32 l2, i32 l3, i32 l4, i32 l5, i32 l6, i32 l7) : i32x8 { i32x8.fromArray([l0, l1, l2, l3, l4, l5, l6, l7]) }

    @inline
    fn splat(i32 s) : i32x8 {
        let w = u32.wrap(s);
        i32x8 { w0: w, w1: w, w2: w, w3: w, w4: w, w5: w, w6: w, w7: w }
    }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([8]i32 a) : i32x8 {
        i32x8 {
            w0: u32.wrap(a[0]),
            w1: u32.wrap(a[1]),
            w2: u32.wrap(a[2]),
            w3: u32.wrap(a[3]),
            w4: u32.wrap(a[4]),
            w5: u32.wrap(a[5]),
            w6: u32.wrap(a[6]),
            w7: u32.wrap(a[7])
        }
    }

    fn toArray(self) : [8]i32 {
        var [8]i32 a;
        let ws = [self.w0, self.w1, self.w2, self.w3, self.w4, self.w5, self.w6, self.w7];
        for k in 0..8 { a[k] = i32.wrap(ws[k]); }
        a
    }

    fn get(self, int i) : i32 { self.toArray()[i] }

    // load reads 32 bytes at p (any alignment), store writes them.
    @inline
    unsafe fn load(*u8 p) : i32x8 { core.simdLoad<i32x8>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move each 128-bit half's 16 bytes down or up
    // by n bytes, 0 to 16, shifting in zeros (vpsrldq, vpslldq): one
    // instruction for a constant n.
    @inline
    fn shrBytes(self, int n) : i32x8 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : i32x8 { simdShlBytesBy(self, n) }

    // native reports whether the CPU has AVX2 (u32x8.native); lo and hi
    // are the low and high 128-bit halves, withLo and withHi replace one,
    // join makes one of two.
    fn native() : bool { u32x8.native() }
    @inline
    fn lo(self) : i32x4 { core.simdGetLo<i32x4>(self) }
    @inline
    fn hi(self) : i32x4 { core.simdGetHi<i32x4>(self) }
    @inline
    fn withLo(self, i32x4 h) : i32x8 { core.simdSetLo(self, h) }
    @inline
    fn withHi(self, i32x4 h) : i32x8 { core.simdSetHi(self, h) }
    @inline
    fn join(i32x4 lo, i32x4 hi) : i32x8 { core.simdJoin<i32x8>(lo, hi) }

    @inline
    fn opAdd(self, i32x8 o) : i32x8 { core.simdAdd(self, o) }
    @inline
    fn opSub(self, i32x8 o) : i32x8 { core.simdSub(self, o) }
    @inline
    fn and(self, i32x8 o) : i32x8 { core.simdAnd(self, o) }
    @inline
    fn or(self, i32x8 o) : i32x8 { core.simdOr(self, o) }
    @inline
    fn xor(self, i32x8 o) : i32x8 { core.simdXor(self, o) }

    // * keeps the low 32 bits of each product; abs of i32.min is i32.min;
    // shl, shr (logical) and sra (arithmetic) shift every lane by n bits
    // (n mod 32).
    @inline
    fn opMul(self, i32x8 o) : i32x8 { core.simdMul32(self, o) }
    @inline
    fn abs(self) : i32x8 { core.simdAbs32(self) }

    // sign and hadd are i32x4's; hadd within each 128-bit half.
    @inline
    fn sign(self, i32x8 o) : i32x8 { core.simdSignS32(self, o) }
    @inline
    fn hadd(self, i32x8 o) : i32x8 { core.simdHadd32(self, o) }
    @inline
    fn shl(self, int n) : i32x8 { core.simdShl(self, n) }
    @inline
    fn shr(self, int n) : i32x8 { core.simdShr(self, n) }
    @inline
    fn sra(self, int n) : i32x8 { core.simdSra(self, n) }

    // pack narrows self's lanes, then o's, to 16 bits, clamping to
    // -32768..32767 (within each 128-bit half); zipLo is (a0 b0 a1 b1), zipHi (a2 b2 a3 b3) (within each 128-bit half).
    @inline
    fn pack(self, i32x8 o) : i16x16 { core.simdCast<i16x16>(core.simdPackS32(self, o)) }
    @inline
    fn zipLo(self, i32x8 o) : i32x8 { core.simdZipLo(self, o) }
    @inline
    fn zipHi(self, i32x8 o) : i32x8 { core.simdZipHi(self, o) }

    // eq, gt and lt compare lane by lane (signed), giving all ones in the
    // lanes where they hold and zero elsewhere; min and max are lane-wise;
    // blend takes each bit of o where mask has it set, else self's (with
    // a compare's mask, whole lanes).
    @inline
    fn eq(self, i32x8 o) : i32x8 { core.simdEq32(self, o) }
    @inline
    fn gt(self, i32x8 o) : i32x8 { core.simdGtS32(self, o) }
    @inline
    fn lt(self, i32x8 o) : i32x8 { core.simdGtS32(o, self) }
    @inline
    fn min(self, i32x8 o) : i32x8 { core.simdMinS32(self, o) }
    @inline
    fn max(self, i32x8 o) : i32x8 { core.simdMaxS32(self, o) }
    @inline
    fn blend(self, i32x8 o, i32x8 mask) : i32x8 { core.simdXor(self, core.simdAnd(core.simdXor(self, o), mask)) }

    // asU8x32, asI16x16, asU32x8 reinterpret the same bits as other lanes.
    @inline
    fn asU8x32(self) : u8x32 { core.simdCast<u8x32>(self) }
    @inline
    fn asI16x16(self) : i16x16 { core.simdCast<i16x16>(self) }
    @inline
    fn asU32x8(self) : u32x8 { core.simdCast<u32x8>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// ---------------------------------------------------------------- 64-bit lanes
//
// u64x2: two u64 lanes in one 16-byte SIMD register (SSE2 on x86-64, NEON
// on arm64), and u64x4 four in an AVX2 ymm register (only after
// native() said so; on arm64 two NEON registers). They add, subtract and
// shift whole 64-bit lanes (paddq, psubq, psllq, psrlq) and multiply the
// low 32 bits of each lane into its full 64-bit product (mulLo32:
// pmuludq), the operations of vectorized multi-limb arithmetic, as
// Poly1305 in 26-bit limbs:
//
//   let d0 = h0.mulLo32(r0) + h1.mulLo32(s4);   // four 26x29-bit products each
//   let c = d0.shr(26);
//
// The lanes are stored as 32-bit words (low word first), so that they
// pass through the compiler as the 32-bit lane types do; new, splat,
// get and toArray convert. On arm64 the operations are add, sub, shl and
// ushr of .2d, and xtn and umull for mulLo32.

struct u64x2 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
}

impl u64x2 {
    fn new(u64 x, u64 y) : u64x2 { u64x2 { w0: u32.wrap(x), w1: u32.wrap(x >> 32), w2: u32.wrap(y), w3: u32.wrap(y >> 32) } }
    fn splat(u64 s) : u64x2 { u64x2.new(s, s) }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([2]u64 a) : u64x2 { u64x2.new(a[0], a[1]) }
    fn toArray(self) : [2]u64 { [u64(self.w0) | (u64(self.w1) << 32), u64(self.w2) | (u64(self.w3) << 32)] }
    fn get(self, int i) : u64 { self.toArray()[i] }

    // load reads 16 bytes at p (any alignment) as two little-endian u64s;
    // store writes them back.
    unsafe fn load(*u8 p) : u64x2 { core.simdLoad<u64x2>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move the 16 bytes down or up by n bytes, 0 to
    // 16, shifting in zeros (psrldq, pslldq).
    @inline
    fn shrBytes(self, int n) : u64x2 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u64x2 { simdShlBytesBy(self, n) }

    // + and - wrap; mulLo32 is each lane's product of the low 32 bits of
    // self's and o's lanes, all 64 bits of it (the high halves are not
    // read); shl and shr shift every lane by n bits (n mod 64).
    fn opAdd(self, u64x2 o) : u64x2 { core.simdAdd64(self, o) }
    fn opSub(self, u64x2 o) : u64x2 { core.simdSub64(self, o) }
    fn mulLo32(self, u64x2 o) : u64x2 { core.simdMulU32(self, o) }
    fn shl(self, int n) : u64x2 { core.simdShl64(self, n) }
    fn shr(self, int n) : u64x2 { core.simdShr64(self, n) }
    fn and(self, u64x2 o) : u64x2 { core.simdAnd(self, o) }
    fn or(self, u64x2 o) : u64x2 { core.simdOr(self, o) }
    fn xor(self, u64x2 o) : u64x2 { core.simdXor(self, o) }

    // zipLo is (a.x, b.x) and zipHi (a.y, b.y) (punpcklqdq, punpckhqdq).
    fn zipLo(self, u64x2 o) : u64x2 { core.simdLo64(self, o) }
    fn zipHi(self, u64x2 o) : u64x2 { core.simdHi64(self, o) }

    // asU8x16 and asU32x4 reinterpret the same bits as other lanes.
    fn asU8x16(self) : u8x16 { core.simdCast<u8x16>(self) }
    fn asU32x4(self) : u32x4 { core.simdCast<u32x4>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        let a = self.toArray();
        ref b.write("(");
        core.fmt(ref b, a[0], spec);
        ref b.write(", ");
        core.fmt(ref b, a[1], spec);
        ref b.write(")");
    }
}

// u64x4: four u64 lanes in one AVX2 ymm register, as u32x8 (only after
// native() said so). zipLo and zipHi work within each 128-bit half, as
// AVX2's unpacks do; lo128 and hi128 join halves. The methods are marked
// inline, as u32x8's.
struct u64x4 {
    priv u32 w0;
    priv u32 w1;
    priv u32 w2;
    priv u32 w3;
    priv u32 w4;
    priv u32 w5;
    priv u32 w6;
    priv u32 w7;
}

impl u64x4 {
    @inline
    fn new(u64 a, u64 b, u64 c, u64 d) : u64x4 {
        u64x4 {
            w0: u32.wrap(a), w1: u32.wrap(a >> 32), w2: u32.wrap(b), w3: u32.wrap(b >> 32),
            w4: u32.wrap(c), w5: u32.wrap(c >> 32), w6: u32.wrap(d), w7: u32.wrap(d >> 32)
        }
    }
    @inline
    fn splat(u64 s) : u64x4 { u64x4.new(s, s, s, s) }

    // native reports whether the CPU has AVX2 (u32x8.native).
    fn native() : bool { u32x8.native() }

    // fromArray and toArray convert from and to the lanes in order, get
    // reads lane i.
    fn fromArray([4]u64 a) : u64x4 { u64x4.new(a[0], a[1], a[2], a[3]) }
    fn toArray(self) : [4]u64 {
        [u64(self.w0) | (u64(self.w1) << 32), u64(self.w2) | (u64(self.w3) << 32), u64(self.w4) | (u64(self.w5) << 32), u64(self.w6) | (u64(self.w7) << 32)]
    }
    fn get(self, int i) : u64 { self.toArray()[i] }

    // load reads 32 bytes at p (any alignment) as four little-endian u64s;
    // store writes them back.
    @inline
    unsafe fn load(*u8 p) : u64x4 { core.simdLoad<u64x4>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    // shrBytes and shlBytes move each 128-bit half's 16 bytes down or up
    // by n bytes, 0 to 16, shifting in zeros (vpsrldq, vpslldq).
    @inline
    fn shrBytes(self, int n) : u64x4 { simdShrBytesBy(self, n) }
    @inline
    fn shlBytes(self, int n) : u64x4 { simdShlBytesBy(self, n) }

    // u64x2's lane-wise operations: vpaddq, vpsubq, vpmuludq, vpsllq,
    // vpsrlq and the bitwise ops.
    @inline
    fn opAdd(self, u64x4 o) : u64x4 { core.simdAdd64(self, o) }
    @inline
    fn opSub(self, u64x4 o) : u64x4 { core.simdSub64(self, o) }
    @inline
    fn mulLo32(self, u64x4 o) : u64x4 { core.simdMulU32(self, o) }
    @inline
    fn shl(self, int n) : u64x4 { core.simdShl64(self, n) }
    @inline
    fn shr(self, int n) : u64x4 { core.simdShr64(self, n) }
    @inline
    fn and(self, u64x4 o) : u64x4 { core.simdAnd(self, o) }
    @inline
    fn or(self, u64x4 o) : u64x4 { core.simdOr(self, o) }
    @inline
    fn xor(self, u64x4 o) : u64x4 { core.simdXor(self, o) }

    // zipLo is (a0 b0 | a2 b2), zipHi (a1 b1 | a3 b3); lo128 is (a0 a1 |
    // b0 b1) and hi128 (a2 a3 | b2 b3).
    @inline
    fn zipLo(self, u64x4 o) : u64x4 { core.simdLo64(self, o) }
    @inline
    fn zipHi(self, u64x4 o) : u64x4 { core.simdHi64(self, o) }
    @inline
    fn lo128(self, u64x4 o) : u64x4 { core.simdLo128(self, o) }
    @inline
    fn hi128(self, u64x4 o) : u64x4 { core.simdHi128(self, o) }

    // lo and hi are the low and high 128-bit halves, withLo and withHi
    // replace one, join makes one of two.
    @inline
    fn lo(self) : u64x2 { core.simdGetLo<u64x2>(self) }
    @inline
    fn hi(self) : u64x2 { core.simdGetHi<u64x2>(self) }
    @inline
    fn withLo(self, u64x2 h) : u64x4 { core.simdSetLo(self, h) }
    @inline
    fn withHi(self, u64x2 h) : u64x4 { core.simdSetHi(self, h) }
    @inline
    fn join(u64x2 lo, u64x2 hi) : u64x4 { core.simdJoin<u64x4>(lo, hi) }

    // asU8x32 and asU32x8 reinterpret the same bits as other lanes.
    @inline
    fn asU8x32(self) : u8x32 { core.simdCast<u8x32>(self) }
    @inline
    fn asU32x8(self) : u32x8 { core.simdCast<u32x8>(self) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("(");
        for i, x in self.toArray() {
            if i > 0 { ref b.write(", "); }
            core.fmt(ref b, x, spec);
        }
        ref b.write(")");
    }
}

// ---------------------------------------------------------------- float lanes
//
// f32x4: four f32 lanes in one SIMD register (SSE on x86-64, NEON on
// arm64), and f64x2 two f64 lanes. Every operation is the scalar IEEE
// operation lane by lane, computed exactly as the scalar code would (no
// fused multiply-add), so a loop rewritten with them gives the same bits:
//
//   // column c of a * b for 4x4 column-major matrices, as glm computes it
//   let r = a0 * f32x4.splat(b.x) + a1 * f32x4.splat(b.y)
//         + a2 * f32x4.splat(b.z) + a3 * f32x4.splat(b.w);
//
// The methods are the core.simdF* intrinsics; load and store take any
// alignment.

struct f32x4 {
    f32 x;
    f32 y;
    f32 z;
    f32 w;
}

impl f32x4 {
    fn new(f32 x, f32 y, f32 z, f32 w) : f32x4 { f32x4 { x: x, y: y, z: z, w: w } }
    @inline
    fn splat(f32 s) : f32x4 { core.simdFSplat<f32x4>(s) }
    fn zero() : f32x4 { core.simdFSplat<f32x4>(0.0) }

    // load reads 16 bytes at p as four f32s; store writes them back.
    unsafe fn load(*u8 p) : f32x4 { core.simdLoad<f32x4>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    @inline
    fn opAdd(self, f32x4 o) : f32x4 { core.simdFAdd(self, o) }
    @inline
    fn opSub(self, f32x4 o) : f32x4 { core.simdFSub(self, o) }
    @inline
    fn opMul(self, f32x4 o) : f32x4 { core.simdFMul(self, o) }
    @inline
    fn opMul(self, f32 s) : f32x4 { core.simdFMul(self, core.simdFSplat<f32x4>(s)) }
    @inline
    fn opDiv(self, f32x4 o) : f32x4 { core.simdFDiv(self, o) }
    @inline
    fn opDiv(self, f32 s) : f32x4 { core.simdFDiv(self, core.simdFSplat<f32x4>(s)) }
    @inline
    fn opNeg(self) : f32x4 { core.simdFNeg(self) }

    // min and max lane by lane, as the scalar min and max: where o's lane
    // is NaN the result is self's.
    @inline
    fn min(self, f32x4 o) : f32x4 { core.simdFMin(self, o) }
    @inline
    fn max(self, f32x4 o) : f32x4 { core.simdFMax(self, o) }
    @inline
    fn sqrt(self) : f32x4 { core.simdFSqrt(self) }
    @inline
    fn abs(self) : f32x4 { core.simdFAbs(self) }

    // sum is ((x + y) + z) + w; dot the sum of the lane products.
    @inline
    fn sum(self) : f32 { self.x + self.y + self.z + self.w }
    @inline
    fn dot(self, f32x4 o) : f32 { core.simdFMul(self, o).sum() }

    fn fromVec4(vec4 v) : f32x4 { f32x4 { x: v.x, y: v.y, z: v.z, w: v.w } }
    fn toVec4(self) : vec4 { vec4 { x: self.x, y: self.y, z: self.z, w: self.w } }
}

struct f64x2 {
    f64 x;
    f64 y;
}

impl f64x2 {
    fn new(f64 x, f64 y) : f64x2 { f64x2 { x: x, y: y } }
    @inline
    fn splat(f64 s) : f64x2 { core.simdFSplat<f64x2>(s) }
    fn zero() : f64x2 { core.simdFSplat<f64x2>(0.0) }

    unsafe fn load(*u8 p) : f64x2 { core.simdLoad<f64x2>(p) }
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

    @inline
    fn opAdd(self, f64x2 o) : f64x2 { core.simdFAdd(self, o) }
    @inline
    fn opSub(self, f64x2 o) : f64x2 { core.simdFSub(self, o) }
    @inline
    fn opMul(self, f64x2 o) : f64x2 { core.simdFMul(self, o) }
    @inline
    fn opMul(self, f64 s) : f64x2 { core.simdFMul(self, core.simdFSplat<f64x2>(s)) }
    @inline
    fn opDiv(self, f64x2 o) : f64x2 { core.simdFDiv(self, o) }
    @inline
    fn opDiv(self, f64 s) : f64x2 { core.simdFDiv(self, core.simdFSplat<f64x2>(s)) }
    @inline
    fn opNeg(self) : f64x2 { core.simdFNeg(self) }

    @inline
    fn min(self, f64x2 o) : f64x2 { core.simdFMin(self, o) }
    @inline
    fn max(self, f64x2 o) : f64x2 { core.simdFMax(self, o) }
    @inline
    fn sqrt(self) : f64x2 { core.simdFSqrt(self) }
    @inline
    fn abs(self) : f64x2 { core.simdFAbs(self) }

    @inline
    fn sum(self) : f64 { self.x + self.y }
    @inline
    fn dot(self, f64x2 o) : f64 { core.simdFMul(self, o).sum() }
}
