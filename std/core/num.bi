// Numbers: methods on the primitive types, generic helpers and units.

@cname("sin") @link("libm.so.6") extern c fn csin(f64 x) : f64;
@cname("cos") @link("libm.so.6") extern c fn ccos(f64 x) : f64;
@cname("tan") @link("libm.so.6") extern c fn ctan(f64 x) : f64;
@cname("asin") @link("libm.so.6") extern c fn casin(f64 x) : f64;
@cname("acos") @link("libm.so.6") extern c fn cacos(f64 x) : f64;
@cname("atan") @link("libm.so.6") extern c fn catan(f64 x) : f64;
@cname("atan2") @link("libm.so.6") extern c fn catan2(f64 y, f64 x) : f64;
@cname("exp") @link("libm.so.6") extern c fn cexp(f64 x) : f64;
@cname("log") @link("libm.so.6") extern c fn clog(f64 x) : f64;
@cname("log2") @link("libm.so.6") extern c fn clog2(f64 x) : f64;
@cname("log10") @link("libm.so.6") extern c fn clog10(f64 x) : f64;
@cname("pow") @link("libm.so.6") extern c fn cpow(f64 x, f64 y) : f64;
@cname("floor") @link("libm.so.6") extern c fn cfloor(f64 x) : f64;
@cname("ceil") @link("libm.so.6") extern c fn cceil(f64 x) : f64;
@cname("round") @link("libm.so.6") extern c fn cround(f64 x) : f64;
@cname("trunc") @link("libm.so.6") extern c fn ctrunc(f64 x) : f64;
@cname("sinf") @link("libm.so.6") extern c fn csinf(f32 x) : f32;
@cname("cosf") @link("libm.so.6") extern c fn ccosf(f32 x) : f32;
@cname("tanf") @link("libm.so.6") extern c fn ctanf(f32 x) : f32;
@cname("floorf") @link("libm.so.6") extern c fn cfloorf(f32 x) : f32;
@cname("ceilf") @link("libm.so.6") extern c fn cceilf(f32 x) : f32;
@cname("roundf") @link("libm.so.6") extern c fn croundf(f32 x) : f32;
@cname("powf") @link("libm.so.6") extern c fn cpowf(f32 x, f32 y) : f32;

const PI  = 3.14159265358979323846;
const TAU = 6.28318530717958647692;
const E   = 2.71828182845904523536;

// ---------------------------------------------------------------- integers

impl<T: Int> T {
    fn abs(self) : T { self < T(0) ? T(0) - self : self }
    fn min(self, T o) : T { self < o ? self : o }
    fn max(self, T o) : T { self > o ? self : o }
    fn clampTo(self, T lo, T hi) : T { self < lo ? lo : (self > hi ? hi : self) }
    fn sign(self) : T { self > T(0) ? T(1) : (self < T(0) ? T(0) - T(1) : T(0)) }
    fn isEven(self) : bool { self % T(2) == T(0) }
    fn isOdd(self) : bool { self % T(2) != T(0) }
    fn pow(self, int e) : T {
        var r = T(1);
        var b = self;
        var n = e;
        while n > 0 {
            if n % 2 == 1 { r = r * b; }
            b = b * b;
            n = n / 2;
        }
        r
    }

    // leadingZeros and trailingZeros count the zero bits above the highest
    // one bit and below the lowest (the type's width for 0); swapBytes
    // reverses the bytes (an endianness swap). Each is an instruction or
    // two: bsr or bsf with a cmov and bswap on x86-64, clz, rbit and clz,
    // and rev on arm64.
    fn leadingZeros(self) : int { core.clz(self) }
    fn trailingZeros(self) : int { core.ctz(self) }
    fn swapBytes(self) : T { core.bswap(self) }

    // Machine-exact forms (#805), none of which panics in any build. +, -
    // and * (and unary - on signed types) wrap in two's complement on
    // every target; wrapAdd, wrapSub, wrapMul and wrapNeg are them by name.
    fn wrapAdd(self, T o) : T { self + o }
    fn wrapSub(self, T o) : T { self - o }
    fn wrapMul(self, T o) : T { self * o }
    fn wrapNeg(self) : T { T(0) - self }
    // wrapDiv and wrapRem divide with a result for every divisor: by zero
    // the quotient is 0 and the remainder self (self == q * o + r still
    // holds), and MIN / -1 is MIN with remainder 0, as / and % give it.
    fn wrapDiv(self, T o) : T { o == T(0) ? T(0) : self / o }
    fn wrapRem(self, T o) : T { o == T(0) ? self : self % o }
    // shlWide and shrWide shift by any count n, where << and >> take n
    // modulo the width: from the width up (or below 0) a left shift and an
    // unsigned right shift give 0 and a signed right shift the sign (0 or
    // -1), as PowerPC's slw, srw and sraw.
    fn shlWide(self, int n) : T {
        if n < 0 || n >= intBits<T>() { return T(0); }
        self << T.wrap(n)
    }
    fn shrWide(self, int n) : T {
        let w = intBits<T>();
        if n < 0 || n >= w { return self >> T.wrap(w - 1) >> T(1); }
        self >> T.wrap(n)
    }
}

// intBits is integer type T's width in bits.
fn intBits<T>() : int unsafe { mem.size<T>() * 8 }

// units on integer literals: 4.mb, 90.deg, 2.s
impl int {
    fn kb(self) : int { self * 1024 }
    fn mb(self) : int { self * 1024 * 1024 }
    fn gb(self) : int { self * 1024 * 1024 * 1024 }
    fn deg(self) : Angle { Angle { radians: f32(self) * 0.017453292519943295 } }
    fn rad(self) : Angle { Angle { radians: f32(self) } }
    fn ns(self) : Duration { Duration { nanos: self } }
    fn us(self) : Duration { Duration { nanos: self * 1000 } }
    fn ms(self) : Duration { Duration { nanos: self * 1000000 } }
    fn s(self) : Duration { Duration { nanos: self * 1000000000 } }
    fn minutes(self) : Duration { Duration { nanos: self * 60000000000 } }
}

// ---------------------------------------------------------------- floats

// Rounding without libm: x86-64's baseline (SSE2) has no roundss/roundsd,
// so floor, ceil, round, trunc and roundEven are computed here. For
// 0 <= a < 2^23 (f32) or 2^52 (f64), (a + 2^k) - 2^k is a rounded to the
// nearest integer, halves to even (the default rounding mode); the rest
// steps by one and restores the sign (so -0.3 floors to -1.0 and truncs to
// -0.0). Values past that, infinities and NaNs are already integral or
// stay as they are. Bit for bit what C's floor/ceil/round/trunc/rint give.
fn rintAbs32(f32 a) : f32 { (a + 8388608.0) - 8388608.0 }
fn rintAbs64(f64 a) : f64 { (a + 4503599627370496.0) - 4503599627370496.0 }
fn copySign32(f32 mag, f32 s) : f32 { core.bitcast<f32>(core.bitcast<u32>(mag) | (core.bitcast<u32>(s) & 0x80000000)) }
fn copySign64(f64 mag, f64 s) : f64 { core.bitcast<f64>(core.bitcast<u64>(mag) | (core.bitcast<u64>(s) & 0x8000000000000000)) }

impl f32 {
    fn abs(self) : f32 { core.fabs(self) }
    fn sqrt(self) : f32 { core.fsqrt(self) }
    fn floor(self) : f32 {
        let a = core.fabs(self);
        if !(a < 8388608.0) { return self; }
        var r = rintAbs32(a);
        if self >= 0.0 { if r > a { r -= 1.0; } } else if r < a { r += 1.0; }
        copySign32(r, self)
    }
    fn ceil(self) : f32 {
        let a = core.fabs(self);
        if !(a < 8388608.0) { return self; }
        var r = rintAbs32(a);
        if self >= 0.0 { if r < a { r += 1.0; } } else if r > a { r -= 1.0; }
        copySign32(r, self)
    }
    // round: halves away from zero (2.5 is 3.0, -2.5 is -3.0)
    fn round(self) : f32 {
        let a = core.fabs(self);
        if !(a < 8388608.0) { return self; }
        var r = rintAbs32(a);
        if r > a { r -= 1.0; }
        if a - r >= 0.5 { r += 1.0; }
        copySign32(r, self)
    }
    // roundEven: halves to the even neighbour (2.5 is 2.0, 3.5 is 4.0), as
    // C's rint and C#'s Math.Round
    fn roundEven(self) : f32 {
        let a = core.fabs(self);
        if !(a < 8388608.0) { return self; }
        copySign32(rintAbs32(a), self)
    }
    // trunc rounds toward zero (-2.7 is -2.0), staying a float
    fn trunc(self) : f32 {
        let a = core.fabs(self);
        if !(a < 8388608.0) { return self; }
        var r = rintAbs32(a);
        if r > a { r -= 1.0; }
        copySign32(r, self)
    }
    fn pow(self, f32 e) : f32 { cpowf(self, e) }
    // fma is self * y + z rounded once, the same bits on every target
    fn fma(self, f32 y, f32 z) : f32 { fma32(self, y, z) }
    fn min(self, f32 o) : f32 { self < o ? self : o }
    fn max(self, f32 o) : f32 { self > o ? self : o }
    fn clampTo(self, f32 lo, f32 hi) : f32 { self < lo ? lo : (self > hi ? hi : self) }
    fn isNan(self) : bool { self != self }
    fn deg(self) : Angle { Angle { radians: self * 0.017453292519943295 } }
    fn rad(self) : Angle { Angle { radians: self } }
    fn s(self) : Duration { Duration { nanos: int(f64(self) * 1000000000.0) } }
    fn ms(self) : Duration { Duration { nanos: int(f64(self) * 1000000.0) } }
}

impl f64 {
    fn abs(self) : f64 { core.fabs(self) }
    fn sqrt(self) : f64 { core.fsqrt(self) }
    fn floor(self) : f64 {
        let a = core.fabs(self);
        if !(a < 4503599627370496.0) { return self; }
        var r = rintAbs64(a);
        if self >= 0.0 { if r > a { r -= 1.0; } } else if r < a { r += 1.0; }
        copySign64(r, self)
    }
    fn ceil(self) : f64 {
        let a = core.fabs(self);
        if !(a < 4503599627370496.0) { return self; }
        var r = rintAbs64(a);
        if self >= 0.0 { if r < a { r += 1.0; } } else if r > a { r -= 1.0; }
        copySign64(r, self)
    }
    // round: halves away from zero (2.5 is 3.0, -2.5 is -3.0)
    fn round(self) : f64 {
        let a = core.fabs(self);
        if !(a < 4503599627370496.0) { return self; }
        var r = rintAbs64(a);
        if r > a { r -= 1.0; }
        if a - r >= 0.5 { r += 1.0; }
        copySign64(r, self)
    }
    // roundEven: halves to the even neighbour (2.5 is 2.0, 3.5 is 4.0), as
    // C's rint and C#'s Math.Round
    fn roundEven(self) : f64 {
        let a = core.fabs(self);
        if !(a < 4503599627370496.0) { return self; }
        copySign64(rintAbs64(a), self)
    }
    // trunc rounds toward zero (-2.7 is -2.0), staying a float
    fn trunc(self) : f64 {
        let a = core.fabs(self);
        if !(a < 4503599627370496.0) { return self; }
        var r = rintAbs64(a);
        if r > a { r -= 1.0; }
        copySign64(r, self)
    }
    fn pow(self, f64 e) : f64 { cpow(self, e) }
    // fma is self * y + z rounded once, the same bits on every target
    fn fma(self, f64 y, f64 z) : f64 { fma64(self, y, z) }
    fn min(self, f64 o) : f64 { self < o ? self : o }
    fn max(self, f64 o) : f64 { self > o ? self : o }
    fn clampTo(self, f64 lo, f64 hi) : f64 { self < lo ? lo : (self > hi ? hi : self) }
    fn isNan(self) : bool { self != self }
    fn exp(self) : f64 { cexp(self) }
    fn ln(self) : f64 { clog(self) }
    fn log2(self) : f64 { clog2(self) }
    fn log10(self) : f64 { clog10(self) }
    fn deg(self) : Angle { Angle { radians: f32(self * 0.017453292519943295) } }
    fn rad(self) : Angle { Angle { radians: f32(self) } }
    fn s(self) : Duration { Duration { nanos: int(self * 1000000000.0) } }
    fn ms(self) : Duration { Duration { nanos: int(self * 1000000.0) } }
}

// ---------------------------------------------------------------- generic helpers

fn min<T: Ord>(T a, T b) : T { a < b ? a : b }
fn max<T: Ord>(T a, T b) : T { a > b ? a : b }
fn clamp<T: Ord>(T x, T lo, T hi) : T { x < lo ? lo : (x > hi ? hi : x) }
fn abs<T: Num>(T x) : T { x.abs() }
fn sqrt<T: Float>(T x) : T { x.sqrt() }
// fma is a * b + c rounded once (fused multiply-add), bit for bit the same
// on every target; a plain a * b + c is never fused
fn fma<T: Float>(T a, T b, T c) : T { a.fma(b, c) }
fn lerp<T>(T a, T b, f32 t) : T { a + (b - a) * t }
// swap only moves memory, whatever T holds: t is taken out as well, since
// a plain `b = t` copies t (a last-use move skips types holding a Shared
// handle or with clone hooks of their own), and a list of such would be
// cloned element by element and the original dropped (#809)
fn swap<T>(ref T a, ref T b) {
    var t = mem.take(a);
    a = mem.take(b);
    b = mem.take(t);
}

// ---------------------------------------------------------------- fused multiply-add

// fma64 is x*y+z rounded once, bit for bit what an FMA instruction gives,
// computed with 128-bit integer arithmetic (Go's math.FMA): the same bits
// on every target, the web included, which has no fused instruction.
fn fma64(f64 x, f64 y, f64 z) : f64 {
    let bx = core.bitcast<u64>(x);
    let by = core.bitcast<u64>(y);
    let bz = core.bitcast<u64>(z);
    let u64 inf = 0x7FF0000000000000;
    // a zero, infinity or NaN among them: at most one rounding happens
    if x == 0.0 || y == 0.0 || (bx & inf) == inf || (by & inf) == inf { return x * y + z; }
    // z zero and the product not: the product rounded once, keeping its
    // sign when it underflows to zero (x * y + 0.0 would make that +0.0)
    if z == 0.0 { return x * y; }
    // x and y finite and z infinite: z
    if (bz & inf) == inf { return z; }
    let (xs, xe, xm) = fmaSplit(bx);
    let (ys, ye, ym) = fmaSplit(by);
    var (zs, ze, zm1) = fmaSplit(bz);
    // the product as sign, exponent and a two-word significand, its top bit
    // at bit 62 or 61 of the high word
    var pe = xe + ye - 1023 + 1;
    var (pm1, pm2) = fmaMul64(xm << 10, ym << 11);
    zm1 = zm1 << 10;
    var u64 zm2 = 0;
    var ps = xs ^ ys;
    // normalize to bit 62
    if (pm1 >> 62) & 1 == 0 {
        let (a, b) = fmaShl(pm1, pm2, 1);
        pm1 = a;
        pm2 = b;
        pe -= 1;
    }
    // so that |p| >= |z|
    if pe < ze || (pe == ze && pm1 < zm1) {
        let (ts, te, t1, t2) = (ps, pe, pm1, pm2);
        ps = zs;
        pe = ze;
        pm1 = zm1;
        pm2 = zm2;
        zs = ts;
        ze = te;
        zm1 = t1;
        zm2 = t2;
    }
    // p == -z: +0, as neither is zero
    if ps != zs && pe == ze && pm1 == zm1 && pm2 == zm2 { return 0.0; }
    let (a1, a2) = fmaShrCompress(zm1, zm2, pe - ze);
    zm1 = a1;
    zm2 = a2;
    var u64 m = 0;
    if ps == zs {
        let lo = pm2 + zm2;
        let u64 c = lo < pm2 ? 1 : 0;
        pm1 = pm1 + zm1 + c;
        pm2 = lo;
        let top = int(pm1 >> 63);
        pe -= 1 - top;
        let (r1, r2) = fmaShrCompress(pm1, pm2, 64 + top);
        pm1 = r1;
        m = r2;
    } else {
        let u64 c = pm2 < zm2 ? 1 : 0;
        pm2 = pm2 - zm2;
        pm1 = pm1 - zm1 - c;
        var nz = pm1.leadingZeros();
        if nz == 64 { nz += pm2.leadingZeros(); }
        pe -= nz;
        let (r1, r2) = fmaShl(pm1, pm2, nz - 1);
        m = r1 | fmaNonzero(r2);
    }
    // round, ties to even
    if pe > 1022 + 1023 || (pe == 1022 + 1023 && (m + 512) >> 63 == 1) {
        return core.bitcast<f64>((ps << 63) | inf);
    }
    if pe < 0 {
        let n = -pe;
        m = n >= 64 ? fmaNonzero(m) : (m >> n) | fmaNonzero(m & ((u64(1) << n) - 1));
        pe = 0;
    }
    let tie = ((m & 1023) ^ 512) == 0;
    m = (m + 512) >> 10;
    if tie { m = m & ~u64(1); }
    if m == 0 { pe = 0; }
    core.bitcast<f64>((ps << 63) + (u64(pe) << 52) + m)
}

// fma32 is x*y+z rounded once to f32. The product is exact in f64 and the
// sum is rounded to odd there (its last bit set when it was inexact), so
// rounding that to f32 rounds once: f64's 53 bits are more than twice f32's
// 24 plus two.
fn fma32(f32 x, f32 y, f32 z) : f32 {
    let p = f64(x) * f64(y);
    let c = f64(z);
    let s = p + c;
    let bs = core.bitcast<u64>(s);
    if (bs & 0x7FF0000000000000) == 0x7FF0000000000000 || s == 0.0 { return f32(s); }
    // the sum's rounding error, exactly (TwoSum)
    let bv = s - p;
    let err = (p - (s - bv)) + (c - bv);
    if err != 0.0 && bs & 1 == 0 {
        // to odd: one step away from zero when the error points that way
        let away = (err > 0.0) == (s > 0.0);
        return f32(core.bitcast<f64>(away ? bs + 1 : bs - 1));
    }
    f32(s)
}

fn fmaSplit(u64 b) : (u64, int, u64) {
    let sign = b >> 63;
    var exp = int((b >> 52) & 0x7FF);
    var mant = b & 0xFFFFFFFFFFFFF;
    if exp == 0 {
        // subnormal: normalize
        let shift = mant.leadingZeros() - 11;
        mant = mant << shift;
        exp = 1 - shift;
    } else {
        mant = mant | 0x10000000000000;
    }
    (sign, exp, mant)
}

// fmaMul64 is the 128-bit product of x and y as (high, low).
fn fmaMul64(u64 x, u64 y) : (u64, u64) {
    let u64 mask = 0xFFFFFFFF;
    let x0 = x & mask;
    let x1 = x >> 32;
    let y0 = y & mask;
    let y1 = y >> 32;
    let w0 = x0 * y0;
    let t = x1 * y0 + (w0 >> 32);
    var w1 = t & mask;
    let w2 = t >> 32;
    w1 += x0 * y1;
    (x1 * y1 + w2 + (w1 >> 32), x * y)
}

fn fmaNonzero(u64 x) : u64 { x != 0 ? 1 : 0 }

// fmaShl and fmaShr shift the two-word value u1:u2 by n bits (0 to 127).
fn fmaShl(u64 u1, u64 u2, int n) : (u64, u64) {
    if n == 0 { return (u1, u2); }
    if n < 64 { return ((u1 << n) | (u2 >> (64 - n)), u2 << n); }
    if n < 128 { return (u2 << (n - 64), 0); }
    (0, 0)
}

fn fmaShr(u64 u1, u64 u2, int n) : (u64, u64) {
    if n == 0 { return (u1, u2); }
    if n < 64 { return (u1 >> n, (u2 >> n) | (u1 << (64 - n))); }
    if n < 128 { return (0, u1 >> (n - 64)); }
    (0, 0)
}

// fmaShrCompress is u1:u2 shifted right by n with the bits shifted out
// folded into the lowest bit (sticky).
fn fmaShrCompress(u64 u1, u64 u2, int n) : (u64, u64) {
    if n == 0 { return (u1, u2); }
    if n == 64 { return (0, u1 | fmaNonzero(u2)); }
    if n >= 128 { return (0, fmaNonzero(u1 | u2)); }
    let (r1, r2) = fmaShr(u1, u2, n);
    if n < 64 { return (r1, r2 | fmaNonzero(u2 & ((u64(1) << n) - 1))); }
    (r1, r2 | fmaNonzero((u1 & ((u64(1) << (n - 64)) - 1)) | u2))
}

// ---------------------------------------------------------------- Angle

// Angle keeps degrees and radians apart: 90.deg, 1.57.rad.
struct Angle {
    f32 radians;
}

impl Angle {
    fn new(f32 radians) : Angle { Angle { radians: radians } }
    fn degrees(self) : f32 { self.radians * 57.29577951308232 }
    fn opAdd(self, Angle o) : Angle { Angle { radians: self.radians + o.radians } }
    fn opSub(self, Angle o) : Angle { Angle { radians: self.radians - o.radians } }
    fn opMul(self, f32 k) : Angle { Angle { radians: self.radians * k } }
    fn opRMul(self, f32 k) : Angle { Angle { radians: self.radians * k } }
    fn opDiv(self, f32 k) : Angle { Angle { radians: self.radians / k } }
    fn opNeg(self) : Angle { Angle { radians: -self.radians } }
    fn opCmp(self, Angle o) : int { self.radians < o.radians ? -1 : (self.radians > o.radians ? 1 : 0) }
    fn format(view self, ref StrBuf b, str spec) {
        core.fmt(ref b, self.degrees(), spec);
        ref b.write("deg");
    }
}

fn sin(Angle a) : f32 { csinf(a.radians) }
fn cos(Angle a) : f32 { ccosf(a.radians) }
fn tan(Angle a) : f32 { ctanf(a.radians) }
fn asin(f32 x) : Angle { Angle { radians: f32(casin(f64(x))) } }
fn acos(f32 x) : Angle { Angle { radians: f32(cacos(f64(x))) } }
fn atan2(f32 y, f32 x) : Angle { Angle { radians: f32(catan2(f64(y), f64(x))) } }

// ---------------------------------------------------------------- Duration

// Duration is a span of time with nanosecond resolution: 2.s, 16.ms.
struct Duration {
    int nanos;
}

impl Duration {
    fn new(int nanos) : Duration { Duration { nanos: nanos } }
    fn secs(self) : f64 { f64(self.nanos) / 1000000000.0 }
    fn millis(self) : int { self.nanos / 1000000 }
    fn opAdd(self, Duration o) : Duration { Duration { nanos: self.nanos + o.nanos } }
    fn opSub(self, Duration o) : Duration { Duration { nanos: self.nanos - o.nanos } }
    fn opMul(self, int k) : Duration { Duration { nanos: self.nanos * k } }
    fn opDiv(self, int k) : Duration { Duration { nanos: self.nanos / k } }
    fn opCmp(self, Duration o) : int { self.nanos < o.nanos ? -1 : (self.nanos > o.nanos ? 1 : 0) }
    fn format(view self, ref StrBuf b, str spec) {
        let n = self.nanos;
        let a = n < 0 ? -n : n;
        if a >= 1000000000 {
            core.fmt(ref b, f64(n) / 1000000000.0, spec);
            ref b.write("s");
        } else if a >= 1000000 {
            core.fmt(ref b, f64(n) / 1000000.0, spec);
            ref b.write("ms");
        } else if a >= 1000 {
            core.fmt(ref b, f64(n) / 1000.0, spec);
            ref b.write("us");
        } else {
            core.fmt(ref b, n, spec);
            ref b.write("ns");
        }
    }
}
