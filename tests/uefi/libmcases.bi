// libmcases: every C math function of the osmx and uefi targets
// (std/core/math_uefi.bi) against musl's, bit for bit: a hash of the results
// over special values and six classes of random inputs must be what
// tools/libm/check.c printed with musl 1.2.5 (libmhashes.bi).
import libmhashes;

@cname("trunc") @link("libm.so.6") extern c fn cTrunc(f64 x) : f64;
@cname("floor") @link("libm.so.6") extern c fn cFloor(f64 x) : f64;
@cname("ceil") @link("libm.so.6") extern c fn cCeil(f64 x) : f64;
@cname("round") @link("libm.so.6") extern c fn cRound(f64 x) : f64;
@cname("exp") @link("libm.so.6") extern c fn cExp(f64 x) : f64;
@cname("exp2") @link("libm.so.6") extern c fn cExp2(f64 x) : f64;
@cname("expm1") @link("libm.so.6") extern c fn cExpm1(f64 x) : f64;
@cname("log") @link("libm.so.6") extern c fn cLog(f64 x) : f64;
@cname("log2") @link("libm.so.6") extern c fn cLog2(f64 x) : f64;
@cname("log10") @link("libm.so.6") extern c fn cLog10(f64 x) : f64;
@cname("log1p") @link("libm.so.6") extern c fn cLog1p(f64 x) : f64;
@cname("sin") @link("libm.so.6") extern c fn cSin(f64 x) : f64;
@cname("cos") @link("libm.so.6") extern c fn cCos(f64 x) : f64;
@cname("tan") @link("libm.so.6") extern c fn cTan(f64 x) : f64;
@cname("asin") @link("libm.so.6") extern c fn cAsin(f64 x) : f64;
@cname("acos") @link("libm.so.6") extern c fn cAcos(f64 x) : f64;
@cname("atan") @link("libm.so.6") extern c fn cAtan(f64 x) : f64;
@cname("sinh") @link("libm.so.6") extern c fn cSinh(f64 x) : f64;
@cname("cosh") @link("libm.so.6") extern c fn cCosh(f64 x) : f64;
@cname("tanh") @link("libm.so.6") extern c fn cTanh(f64 x) : f64;
@cname("asinh") @link("libm.so.6") extern c fn cAsinh(f64 x) : f64;
@cname("acosh") @link("libm.so.6") extern c fn cAcosh(f64 x) : f64;
@cname("atanh") @link("libm.so.6") extern c fn cAtanh(f64 x) : f64;
@cname("cbrt") @link("libm.so.6") extern c fn cCbrt(f64 x) : f64;
@cname("fmod") @link("libm.so.6") extern c fn cFmod(f64 x, f64 y) : f64;
@cname("pow") @link("libm.so.6") extern c fn cPow(f64 x, f64 y) : f64;
@cname("atan2") @link("libm.so.6") extern c fn cAtan2(f64 x, f64 y) : f64;
@cname("hypot") @link("libm.so.6") extern c fn cHypot(f64 x, f64 y) : f64;
@cname("truncf") @link("libm.so.6") extern c fn cTruncf(f32 x) : f32;
@cname("floorf") @link("libm.so.6") extern c fn cFloorf(f32 x) : f32;
@cname("ceilf") @link("libm.so.6") extern c fn cCeilf(f32 x) : f32;
@cname("roundf") @link("libm.so.6") extern c fn cRoundf(f32 x) : f32;
@cname("expf") @link("libm.so.6") extern c fn cExpf(f32 x) : f32;
@cname("exp2f") @link("libm.so.6") extern c fn cExp2f(f32 x) : f32;
@cname("logf") @link("libm.so.6") extern c fn cLogf(f32 x) : f32;
@cname("log2f") @link("libm.so.6") extern c fn cLog2f(f32 x) : f32;
@cname("sinf") @link("libm.so.6") extern c fn cSinf(f32 x) : f32;
@cname("cosf") @link("libm.so.6") extern c fn cCosf(f32 x) : f32;
@cname("tanf") @link("libm.so.6") extern c fn cTanf(f32 x) : f32;
@cname("fmodf") @link("libm.so.6") extern c fn cFmodf(f32 x, f32 y) : f32;
@cname("powf") @link("libm.so.6") extern c fn cPowf(f32 x, f32 y) : f32;
@cname("hypotf") @link("libm.so.6") extern c fn cHypotf(f32 x, f32 y) : f32;

// 0, 1, 2, 10, 1e17, the edges of exp, of the subnormals, pi / 2, infinity, ...
const [40]u64 SPECIAL = [
    0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff0000000000000,
    0x3fe0000000000000, 0xbfe0000000000000, 0x4000000000000000, 0xc000000000000000,
    0x4008000000000000, 0x4024000000000000, 0x4202a05f20000000, 0x4376345785d8a000,
    0x7e37e43c8800759c, 0xfe37e43c8800759c, 0x40862d999999999a, 0x40862e51eb851eb8,
    0xc08749999999999a, 0xc087500000000000, 0x408ffc0000000000, 0x4090000000000000,
    0xc090c80000000000, 0xc090ce0000000000, 0x0010000000000000, 0x0000000000000001,
    0x8000000000000001, 0x7fefffffffffffff, 0x3e45798ee2308c3a, 0x3fe921fb54442d18,
    0x3ff921fb54442d18, 0x400921fb54442d18, 0x401921fb54442d18, 0x4036000000000000,
    0x4480f0cf064dd592, 0x432fffffffffffff, 0x4340000000000000, 0x3fd5555555555555,
    0xc008000000000000, 0xc01c000000000000, 0x7ff0000000000000, 0xfff0000000000000,
];

const [40]u32 SPECIAL32 = [
    0x00000000, 0x80000000, 0x3f800000, 0xbf800000, 0x3f000000, 0xbf000000, 0x40000000, 0xc0000000,
    0x40400000, 0x41200000, 0x501502f9, 0x5bb1a2bc, 0x7f800000, 0xff800000, 0x44316ccd, 0x4431728f,
    0xc43a4ccd, 0xc43a8000, 0x447fe000, 0x44800000, 0xc4864000, 0xc4867000, 0x00000000, 0x00000000,
    0x80000000, 0x7f800000, 0x322bcc77, 0x3f490fdb, 0x3fc90fdb, 0x40490fdb, 0x40c90fdb, 0x41b00000,
    0x64078678, 0x59800000, 0x5a000000, 0x3eaaaaab, 0xc0400000, 0xc0e00000, 0x7f800000, 0xff800000,
];

struct Rng {
    u64 s;

    fn next(ref self) : u64 {
        self.s += 0x9e3779b97f4a7c15;
        var z = self.s;
        z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
        z ^ (z >> 31)
    }

    // f64 is an input of class k: 0 any bits, 1 2^-30 to 2^2, 2 2^-4 to
    // 2^12, 3 small integers and halves, 4 near 1, 5 large
    fn double(ref self, int k) : f64 {
        let r = ref self.next();
        let m = r & 0x800fffffffffffff;
        let e = (ref self.next()) >> 32;
        if k == 0 { return core.bitcast<f64>(r); }
        if k == 1 { return core.bitcast<f64>(m | ((993 + e % 32) << 52)); }
        if k == 2 { return core.bitcast<f64>(m | ((1019 + e % 16) << 52)); }
        if k == 3 { return f64(i64(r % 4097) - 2048) * 0.5; }
        if k == 4 { return core.bitcast<f64>(0x3ff0000000000000u64 + (r >> 20) - (1u64 << 43)); }
        core.bitcast<f64>(m | ((1063 + e % 900) << 52))
    }

    fn single(ref self, int k) : f32 {
        let r = ref self.next();
        let m = u32.wrap(r) & 0x807fffff;
        let e = u32((ref self.next()) >> 32);
        if k == 0 { return core.bitcast<f32>(u32.wrap(r)); }
        if k == 1 { return core.bitcast<f32>(m | ((97 + e % 32) << 23)); }
        if k == 2 { return core.bitcast<f32>(m | ((123 + e % 12) << 23)); }
        if k == 3 { return f32(i64(r % 4097) - 2048) * 0.5; }
        if k == 4 { return core.bitcast<f32>(0x3f800000u32 + u32(r >> 44) - (1u32 << 19)); }
        core.bitcast<f32>(m | ((147 + e % 100) << 23))
    }
}

struct Sum {
    u64 h = 0;

    fn mix(ref self, u64 v) {
        self.h = (self.h ^ v) * 0x100000001b3;
        self.h ^= self.h >> 29;
    }

    // every NaN is one: their bits differ between processors
    fn double(ref self, f64 x) { ref self.mix(x != x ? 0x7ff8000000000000u64 : core.bitcast<u64>(x)); }
    fn single(ref self, f32 x) { ref self.mix(x != x ? 0x7fc00000u64 : u64(core.bitcast<u32>(x))); }
}

fn one(fn(f64) : f64 f, int k, int n) : u64 {
    var h = Sum {};
    if k < 0 {
        for b in SPECIAL { ref h.double(f(core.bitcast<f64>(b))); }
        return h.h;
    }
    var r = Rng { s: u64(1234 + k) };
    for i in 0..n { ref h.double(f(ref r.double(k))); }
    h.h
}

fn two(fn(f64, f64) : f64 f, int k, int n) : u64 {
    var h = Sum {};
    if k < 0 {
        for a in SPECIAL {
            for b in SPECIAL { ref h.double(f(core.bitcast<f64>(a), core.bitcast<f64>(b))); }
        }
        return h.h;
    }
    var r = Rng { s: u64(1234 + k) };
    for i in 0..n {
        let x = ref r.double(k);
        let y = ref r.double((i & 1) != 0 ? k : 2);
        ref h.double(f(x, y));
    }
    h.h
}

fn one32(fn(f32) : f32 f, int k, int n) : u64 {
    var h = Sum {};
    if k < 0 {
        for b in SPECIAL32 { ref h.single(f(core.bitcast<f32>(b))); }
        return h.h;
    }
    var r = Rng { s: u64(1234 + k) };
    for i in 0..n { ref h.single(f(ref r.single(k))); }
    h.h
}

fn two32(fn(f32, f32) : f32 f, int k, int n) : u64 {
    var h = Sum {};
    if k < 0 {
        for a in SPECIAL32 {
            for b in SPECIAL32 { ref h.single(f(core.bitcast<f32>(a), core.bitcast<f32>(b))); }
        }
        return h.h;
    }
    var r = Rng { s: u64(1234 + k) };
    for i in 0..n {
        let x = ref r.single(k);
        let y = ref r.single((i & 1) != 0 ? k : 2);
        ref h.single(f(x, y));
    }
    h.h
}

struct Run {
    int at = 0;
    int bad = 0;

    // check takes one function's seven hashes (the special values, then the
    // classes) and prints the ones that are not musl's
    fn check(ref self, str name, fn(int) : u64 hash) {
        for k in -1..6 {
            let h = hash(k);
            if h != libmhashes.HASHES[self.at] {
                print("{name} class {k}: {h:x}, musl's is {libmhashes.HASHES[self.at]:x}");
                self.bad += 1;
            }
            self.at += 1;
        }
    }
}

// run checks every function and reports whether all are musl's.
fn run() : bool {
    let n = libmhashes.INPUTS;
    var r = Run {};
    ref r.check("trunc", k => one(x => cTrunc(x), k, n));
    ref r.check("floor", k => one(x => cFloor(x), k, n));
    ref r.check("ceil", k => one(x => cCeil(x), k, n));
    ref r.check("round", k => one(x => cRound(x), k, n));
    ref r.check("exp", k => one(x => cExp(x), k, n));
    ref r.check("exp2", k => one(x => cExp2(x), k, n));
    ref r.check("expm1", k => one(x => cExpm1(x), k, n));
    ref r.check("log", k => one(x => cLog(x), k, n));
    ref r.check("log2", k => one(x => cLog2(x), k, n));
    ref r.check("log10", k => one(x => cLog10(x), k, n));
    ref r.check("log1p", k => one(x => cLog1p(x), k, n));
    ref r.check("sin", k => one(x => cSin(x), k, n));
    ref r.check("cos", k => one(x => cCos(x), k, n));
    ref r.check("tan", k => one(x => cTan(x), k, n));
    ref r.check("asin", k => one(x => cAsin(x), k, n));
    ref r.check("acos", k => one(x => cAcos(x), k, n));
    ref r.check("atan", k => one(x => cAtan(x), k, n));
    ref r.check("sinh", k => one(x => cSinh(x), k, n));
    ref r.check("cosh", k => one(x => cCosh(x), k, n));
    ref r.check("tanh", k => one(x => cTanh(x), k, n));
    ref r.check("asinh", k => one(x => cAsinh(x), k, n));
    ref r.check("acosh", k => one(x => cAcosh(x), k, n));
    ref r.check("atanh", k => one(x => cAtanh(x), k, n));
    ref r.check("cbrt", k => one(x => cCbrt(x), k, n));
    ref r.check("fmod", k => two((x, y) => cFmod(x, y), k, n));
    ref r.check("pow", k => two((x, y) => cPow(x, y), k, n));
    ref r.check("atan2", k => two((x, y) => cAtan2(x, y), k, n));
    ref r.check("hypot", k => two((x, y) => cHypot(x, y), k, n));
    ref r.check("truncf", k => one32(x => cTruncf(x), k, n));
    ref r.check("floorf", k => one32(x => cFloorf(x), k, n));
    ref r.check("ceilf", k => one32(x => cCeilf(x), k, n));
    ref r.check("roundf", k => one32(x => cRoundf(x), k, n));
    ref r.check("expf", k => one32(x => cExpf(x), k, n));
    ref r.check("exp2f", k => one32(x => cExp2f(x), k, n));
    ref r.check("logf", k => one32(x => cLogf(x), k, n));
    ref r.check("log2f", k => one32(x => cLog2f(x), k, n));
    ref r.check("sinf", k => one32(x => cSinf(x), k, n));
    ref r.check("cosf", k => one32(x => cCosf(x), k, n));
    ref r.check("tanf", k => one32(x => cTanf(x), k, n));
    ref r.check("fmodf", k => two32((x, y) => cFmodf(x, y), k, n));
    ref r.check("powf", k => two32((x, y) => cPowf(x, y), k, n));
    ref r.check("hypotf", k => two32((x, y) => cHypotf(x, y), k, n));
    print("libm: {r.at - r.bad} of {r.at} the same as musl's");
    r.bad == 0
}
