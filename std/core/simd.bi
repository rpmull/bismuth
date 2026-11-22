// u32x4: four u32 lanes that the compiler keeps in one SIMD register (SSE2
// on x86-64; arm64 splits them into four scalars, core.simdNative() is
// false there). Every operation works lane by lane, with u32's wrapping
// arithmetic; the methods are the core.simd* intrinsics.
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
// without AVX2; arm64, where native() is false, runs the lanes as
// scalars). The operations are u32x4's; zipLo, zipHi, lo64 and hi64 work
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
    // the OS saves its registers): CPUID and XGETBV, asked each call, so
    // callers keep the answer.
    fn native() : bool {
        if !core.simdNative() || core.cpuid(0, 0, 0) < 7 { return false; }
        // leaf 1 ecx: OSXSAVE (27) and AVX (28); XCR0: the xmm and ymm
        // state (bits 1 and 2); leaf 7 ebx: AVX2 (5)
        let c1 = core.cpuid(1, 0, 2);
        if (c1 >> 27) & 3 != 3 || core.xgetbv(0) & 6 != 6 { return false; }
        (core.cpuid(7, 0, 1) >> 5) & 1 == 1
    }

    // load reads 32 bytes at p as eight little-endian u32s; store writes
    // them back.
    @inline
    unsafe fn load(*u8 p) : u32x8 { core.simdLoad<u32x8>(p) }
    @inline
    unsafe fn store(self, *u8 p) { core.simdStore(p, self); }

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
