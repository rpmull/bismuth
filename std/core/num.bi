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
}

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

impl f32 {
    fn abs(self) : f32 { core.fabs(self) }
    fn sqrt(self) : f32 { core.fsqrt(self) }
    fn floor(self) : f32 { cfloorf(self) }
    fn ceil(self) : f32 { cceilf(self) }
    fn round(self) : f32 { croundf(self) }
    // trunc rounds toward zero (-2.7 is -2.0), staying a float
    fn trunc(self) : f32 { ctruncf(self) }
    fn pow(self, f32 e) : f32 { cpowf(self, e) }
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
    fn floor(self) : f64 { cfloor(self) }
    fn ceil(self) : f64 { cceil(self) }
    fn round(self) : f64 { cround(self) }
    // trunc rounds toward zero (-2.7 is -2.0), staying a float
    fn trunc(self) : f64 { ctrunc(self) }
    fn pow(self, f64 e) : f64 { cpow(self, e) }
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
fn lerp<T>(T a, T b, f32 t) : T { a + (b - a) * t }
fn swap<T>(ref T a, ref T b) {
    let t = mem.take(a);
    a = mem.take(b);
    b = t;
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
