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
