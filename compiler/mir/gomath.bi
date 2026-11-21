// gomath: the functions of Go's math package the IR interpreter
// (interp.bi) gives programs for libc's sin, exp, pow ..., ported so that
// results match the Go interpreter bit for bit: the pure Go algorithms of
// sin.go, tan.go, asin.go, atan.go, atan2.go, pow.go, mod.go, log10.go,
// frexp.go, ldexp.go and modf.go, and the amd64 assembly of Exp (its FMA
// variant, computed with an exact software fma) and Log. Floor, Ceil,
// Trunc, Round, Abs and Sqrt are exact.
//
// Constants are written as their f64 bit patterns.

import mir.eval;

// one-argument functions (math1)
const M_SQRT = 0;
const M_SIN = 1;
const M_COS = 2;
const M_TAN = 3;
const M_EXP = 4;
const M_LOG = 5;
const M_FLOOR = 6;
const M_CEIL = 7;
const M_FABS = 8;
const M_ROUND = 9;
const M_TRUNC = 10;
const M_ASIN = 11;
const M_ACOS = 12;
const M_ATAN = 13;
const M_LOG2 = 14;
const M_LOG10 = 15;
// two-argument functions (math2)
const M_POW = 0;
const M_FMOD = 1;
const M_ATAN2 = 2;

fn math1Id(view str name) : int {
    if name == "sqrt" { return M_SQRT; }
    if name == "sin" { return M_SIN; }
    if name == "cos" { return M_COS; }
    if name == "tan" { return M_TAN; }
    if name == "exp" { return M_EXP; }
    if name == "log" { return M_LOG; }
    if name == "floor" { return M_FLOOR; }
    if name == "ceil" { return M_CEIL; }
    if name == "fabs" { return M_FABS; }
    if name == "round" { return M_ROUND; }
    if name == "trunc" { return M_TRUNC; }
    if name == "asin" { return M_ASIN; }
    if name == "acos" { return M_ACOS; }
    if name == "atan" { return M_ATAN; }
    if name == "log2" { return M_LOG2; }
    if name == "log10" { return M_LOG10; }
    -1
}

fn math2Id(view str name) : int {
    if name == "pow" { return M_POW; }
    if name == "fmod" { return M_FMOD; }
    if name == "atan2" { return M_ATAN2; }
    -1
}

fn math1(int id, f64 x) : f64 {
    if id == M_SQRT { return core.fsqrt(x); }
    if id == M_SIN { return sin(x); }
    if id == M_COS { return cos(x); }
    if id == M_TAN { return tan(x); }
    if id == M_EXP { return exp(x); }
    if id == M_LOG { return log(x); }
    if id == M_FLOOR { return floor(x); }
    if id == M_CEIL { return ceil(x); }
    if id == M_FABS { return abs(x); }
    if id == M_ROUND { return round(x); }
    if id == M_TRUNC { return eval.ftrunc(x); }
    if id == M_ASIN { return asin(x); }
    if id == M_ACOS { return acos(x); }
    if id == M_ATAN { return atan(x); }
    if id == M_LOG2 { return log2(x); }
    log10(x)
}

fn math2(int id, f64 x, f64 y) : f64 {
    if id == M_POW { return pow(x, y); }
    if id == M_FMOD { return mod(x, y); }
    atan2(x, y)
}

// ---------------------------------------------------------------- constants

const PI = 4614256656552045848;
const PI2 = 4609753056924675352;
const PI4 = 4605249457297304856;
const PI34 = 4612488097114038738;
const FOUR_PI = 4608412980311869571;
const INV_LN10 = 4601495173785380110;
const INV_LN2 = 4609176140021203710;
const PI4A = 4605249456957292544;
const PI4B = 4495793288086814720;
const PI4C = 4388835458085048688;
const SIN0 = 4460209587652500685;
const SIN1 = -4730215684050968739;
const SIN2 = 4523617212962785441;
const SIN3 = -4671919876305068285;
const SIN4 = 4575957461383575504;
const SIN5 = -4628199217061079736;
const COS0 = -4780295810321081701;
const COS1 = 4477121864728985349;
const COS2 = -4714566980010751034;
const COS3 = 4537941361668146421;
const COS4 = -4659324094485803119;
const COS5 = 4586165620538955083;
const TANP0 = -4554948088169545928;
const TANP1 = 4697705128000265693;
const TANP2 = -4507786658595630730;
const TANQ1 = 4668746986536789362;
const TANQ2 = -4524948035713975146;
const TANQ3 = 4717478346167605487;
const TANQ4 = -4500872974953457103;
const AP0 = -4617314969783425644;
const AP1 = -4598130876769140614;
const AP2 = -4588393361894276493;
const AP3 = -4585024239382971867;
const AP4 = -4589108191443751794;
const AQ0 = 4627690253511319612;
const AQ1 = 4640010388282866213;
const AQ2 = 4646322940342877755;
const AQ3 = 4647246694406179306;
const AQ4 = 4641049159275471596;
const MOREBITS = 4364452196894661639;
const HALF_MOREBITS = 4359948597267291143;
const TAN3PIO8 = 4612618744449965542;
const LOG2E = 4609176140021203710;
const LN2U = 4604418534313439232;
const LN2L = 4419120210296499430;
const OVERFLOW = 4649454530587146735;
const EXPD0 = 4602678819172646912;
const EXPD1 = 4607182418800017408;
const EXPD2 = 4611686018427387904;
const EXPD3 = 4595172819793696085;
const EXPD4 = 4586165620538955093;
const EXPD5 = 4575957461383581969;
const EXPD6 = 4564047942368979991;
const EXPD7 = 4551452160554016794;
const EXPD8 = 4537941361671905306;
const HSQRT2 = 4604544271217802189;
const LN2HI = 4604418534311723008;
const LN2LO = 4461442080421002358;
const L1 = 4604180019048437139;
const L2 = 4600877379321592324;
const L3 = 4598818590951641945;
const L4 = 4597174411056806063;
const L5 = 4595719342595441630;
const L6 = 4594685411790997151;
const L7 = 4594499633228436036;

const INF_BITS = 9218868437227405312;
const NAN_BITS = 9221120237041090561;
const MIN_INT = -9223372036854775807 - 1;

fn c(int bits) : f64 { core.bitcast<f64>(bits) }
fn bitsOf(f64 x) : int { core.bitcast<int>(x) }
fn nan() : f64 { c(NAN_BITS) }
fn inf(int sign) : f64 { if sign >= 0 { c(INF_BITS) } else { c(INF_BITS | MIN_INT) } }
fn isNaN(f64 x) : bool { x != x }
fn isInf(f64 x, int sign) : bool {
    let b = bitsOf(x);
    if sign > 0 { return b == INF_BITS; }
    if sign < 0 { return b == (INF_BITS | MIN_INT); }
    (b & 9223372036854775807) == INF_BITS
}
fn signbit(f64 x) : bool { bitsOf(x) < 0 }
fn abs(f64 x) : f64 { c(bitsOf(x) & 9223372036854775807) }
fn copysign(f64 x, f64 y) : f64 { c((bitsOf(x) & 9223372036854775807) | (bitsOf(y) & MIN_INT)) }

// ---------------------------------------------------------------- exact functions

fn floor(f64 x) : f64 {
    if x == 0.0 || isNaN(x) || isInf(x, 0) { return x; }
    let t = eval.ftrunc(x);
    if t > x { return t - 1.0; }
    t
}

fn ceil(f64 x) : f64 { -floor(-x) }

// round is Go's math.Round (half away from zero).
fn round(f64 x) : f64 {
    var b = bitsOf(x);
    var e = (b >> 52) & 2047;
    if e < 1023 {
        b = b & MIN_INT;
        if e == 1022 { b = b | 4607182418800017408; }
    } else if e < 1023 + 52 {
        let half = 1 << 51;
        e -= 1023;
        b += half >> e;
        b = b & ~(4503599627370495 >> e);
    }
    c(b)
}

// ---------------------------------------------------------------- frexp, ldexp, modf

fn normalizeExp(f64 x) : int {
    if abs(x) < c(4503599627370496) { return -52; }
    0
}

// frexp is math.Frexp; the exponent is in frexpExp.
struct FrExp {
    f64 frac;
    int exp;
}

fn frexp(f64 f0) : FrExp {
    if f0 == 0.0 || isInf(f0, 0) || isNaN(f0) { return FrExp { frac: f0, exp: 0 }; }
    var f = f0;
    var exp = 0;
    if abs(f) < c(4503599627370496) {
        f = f * 4503599627370496.0;
        exp = -52;
    }
    var x = bitsOf(f);
    exp += ((x >> 52) & 2047) - 1023 + 1;
    x = x & ~(2047 << 52);
    x = x | (1022 << 52);
    FrExp { frac: c(x), exp: exp }
}

fn ldexp(f64 frac0, int exp0) : f64 {
    if frac0 == 0.0 || isInf(frac0, 0) || isNaN(frac0) { return frac0; }
    var frac = frac0;
    var exp = exp0;
    if abs(frac) < c(4503599627370496) {
        frac = frac * 4503599627370496.0;
        exp -= 52;
    }
    var x = bitsOf(frac);
    exp += ((x >> 52) & 2047) - 1023;
    if exp < -1075 { return copysign(0.0, frac); }
    if exp > 1023 {
        if frac < 0.0 { return inf(-1); }
        return inf(1);
    }
    var f64 m = 1.0;
    if exp < -1022 {
        exp += 53;
        m = c(4368491638549381120);
    }
    x = x & ~(2047 << 52);
    x = x | ((exp + 1023) << 52);
    m * c(x)
}

// modf is math.Modf; the result is the integer part, modfFrac the fraction.
fn modfInt(f64 f) : f64 {
    if f < 1.0 {
        if f < 0.0 { return -modfInt(-f); }
        if f == 0.0 { return f; }
        return 0.0;
    }
    var x = bitsOf(f);
    let e = ((x >> 52) & 2047) - 1023;
    if e < 64 - 12 { x = x & ~((1 << (64 - 12 - e)) - 1); }
    c(x)
}

fn modfFrac(f64 f) : f64 {
    if f < 1.0 {
        if f < 0.0 { return -modfFrac(-f); }
        return f;
    }
    f - modfInt(f)
}

// ---------------------------------------------------------------- sin, cos, tan

// 128-bit products for trigReduce (bits.Mul64)
fn mulHi(int x, int y) : int {
    let x0 = x & 4294967295;
    let x1 = eval.lshr(x, 32);
    let y0 = y & 4294967295;
    let y1 = eval.lshr(y, 32);
    let w0 = x0 * y0;
    let t = x1 * y0 + eval.lshr(w0, 32);
    var w1 = t & 4294967295;
    let w2 = eval.lshr(t, 32);
    w1 = w1 + x0 * y1;
    x1 * y1 + w2 + eval.lshr(w1, 32)
}

fn leadingZeros(int x) : int {
    if x == 0 { return 64; }
    var n = 0;
    var y = x;
    while y > 0 {
        y = y << 1;
        n += 1;
    }
    n
}

fn mPi4(int i) : int {
    match i {
        0 => 1,
        1 => 5040379952546458195,
        2 => -554312585572664447,
        3 => -5276763892624187261,
        4 => -242412250269775165,
        5 => 7946843935494350272,
        6 => 905889640498799673,
        7 => -271387810574676355,
        8 => -3385462365541201655,
        9 => -3226582509936509822,
        10 => 8296664548579374057,
        11 => 4109744767560208502,
        12 => 4607516669194743839,
        13 => -2423460969061230018,
        14 => -2707510419574615186,
        15 => -7022098299024845734,
        16 => -1562901285013036298,
        17 => 8795094592981902804,
        18 => -2884908082597807600,
        _ => -6051042886442100905,
    }
}

// trigReduce is Payne-Hanek reduction for x >= 1<<29: the octant j is in
// trigJ.
struct Trig {
    int j;
    f64 z;
}

fn trigReduce(f64 x) : Trig {
    if x < c(PI4) { return Trig { j: 0, z: x }; }
    var ix = bitsOf(x);
    let exp = ((ix >> 52) & 2047) - 1023 - 52;
    ix = ix & ~(2047 << 52);
    ix = ix | (1 << 52);
    let digit = (exp + 61) / 64;
    let bitshift = (exp + 61) % 64;
    let z0 = eval.shl(mPi4(digit), bitshift) | eval.lshr(mPi4(digit + 1), 64 - bitshift);
    let z1 = eval.shl(mPi4(digit + 1), bitshift) | eval.lshr(mPi4(digit + 2), 64 - bitshift);
    let z2 = eval.shl(mPi4(digit + 2), bitshift) | eval.lshr(mPi4(digit + 3), 64 - bitshift);
    let z2hi = mulHi(z2, ix);
    let z1hi = mulHi(z1, ix);
    let z1lo = z1 * ix;
    let z0lo = z0 * ix;
    let lo = z1lo + z2hi;
    let carry = if eval.ult(lo, z1lo) { 1 } else { 0 };
    var hi = z0lo + z1hi + carry;
    var j = eval.lshr(hi, 61);
    hi = (hi << 3) | eval.lshr(lo, 61);
    let lz = leadingZeros(hi);
    let e = 1023 - (lz + 1);
    hi = eval.shl(hi, lz + 1) | eval.lshr(lo, 64 - (lz + 1));
    hi = eval.lshr(hi, 64 - 52);
    hi = hi | (e << 52);
    var z = c(hi);
    if (j & 1) == 1 {
        j += 1;
        j = j & 7;
        z = z - 1.0;
    }
    Trig { j: j, z: z * c(PI4) }
}

fn sinPoly(f64 z, f64 zz) : f64 {
    z + z * zz * ((((((c(SIN0) * zz) + c(SIN1)) * zz + c(SIN2)) * zz + c(SIN3)) * zz + c(SIN4)) * zz + c(SIN5))
}

fn cosPoly(f64 zz) : f64 {
    1.0 - 0.5 * zz + zz * zz * ((((((c(COS0) * zz) + c(COS1)) * zz + c(COS2)) * zz + c(COS3)) * zz + c(COS4)) * zz + c(COS5))
}

// reduce is the shared argument reduction of sin, cos and tan for x >= 0.
fn reduce(f64 x, bool octant) : Trig {
    if x >= 536870912.0 { return trigReduce(x); }
    var j = int(x * c(FOUR_PI));
    var y = f64(j);
    if (j & 1) == 1 {
        j += 1;
        y += 1.0;
    }
    if octant { j = j & 7; }
    let z = ((x - y * c(PI4A)) - y * c(PI4B)) - y * c(PI4C);
    Trig { j: j, z: z }
}

fn sin(f64 x0) : f64 {
    if x0 == 0.0 || isNaN(x0) { return x0; }
    if isInf(x0, 0) { return nan(); }
    var x = x0;
    var sign = false;
    if x < 0.0 {
        x = -x;
        sign = true;
    }
    let r = reduce(x, true);
    var j = r.j;
    let z = r.z;
    if j > 3 {
        sign = !sign;
        j -= 4;
    }
    let zz = z * z;
    var y = if j == 1 || j == 2 { cosPoly(zz) } else { sinPoly(z, zz) };
    if sign { y = -y; }
    y
}

fn cos(f64 x0) : f64 {
    if isNaN(x0) || isInf(x0, 0) { return nan(); }
    var sign = false;
    let x = abs(x0);
    let r = reduce(x, true);
    var j = r.j;
    let z = r.z;
    if j > 3 {
        j -= 4;
        sign = !sign;
    }
    if j > 1 { sign = !sign; }
    let zz = z * z;
    var y = if j == 1 || j == 2 { sinPoly(z, zz) } else { cosPoly(zz) };
    if sign { y = -y; }
    y
}

fn tan(f64 x0) : f64 {
    if x0 == 0.0 || isNaN(x0) { return x0; }
    if isInf(x0, 0) { return nan(); }
    var x = x0;
    var sign = false;
    if x < 0.0 {
        x = -x;
        sign = true;
    }
    let r = reduce(x, false);
    let j = r.j;
    let z = r.z;
    let zz = z * z;
    var y = z;
    if zz > c(4397347889687374747) {
        y = z + z * (zz * (((c(TANP0) * zz) + c(TANP1)) * zz + c(TANP2)) / ((((zz + c(TANQ1)) * zz + c(TANQ2)) * zz + c(TANQ3)) * zz + c(TANQ4)));
    }
    if (j & 2) == 2 { y = -1.0 / y; }
    if sign { y = -y; }
    y
}

// ---------------------------------------------------------------- asin, acos, atan, atan2

fn xatan(f64 x) : f64 {
    var z = x * x;
    z = z * ((((c(AP0) * z + c(AP1)) * z + c(AP2)) * z + c(AP3)) * z + c(AP4)) / (((((z + c(AQ0)) * z + c(AQ1)) * z + c(AQ2)) * z + c(AQ3)) * z + c(AQ4));
    x * z + x
}

fn satan(f64 x) : f64 {
    if x <= c(4604119971053405471) { return xatan(x); }
    if x > c(TAN3PIO8) { return c(PI2) - xatan(1.0 / x) + c(MOREBITS); }
    c(PI4) + xatan((x - 1.0) / (x + 1.0)) + c(HALF_MOREBITS)
}

fn atan(f64 x) : f64 {
    if x == 0.0 { return x; }
    if x > 0.0 { return satan(x); }
    -satan(-x)
}

fn asin(f64 x0) : f64 {
    if x0 == 0.0 { return x0; }
    var x = x0;
    var sign = false;
    if x < 0.0 {
        x = -x;
        sign = true;
    }
    if x > 1.0 { return nan(); }
    var temp = core.fsqrt(1.0 - x * x);
    if x > c(4604480259023595110) {
        temp = c(PI2) - satan(temp / x);
    } else {
        temp = satan(x / temp);
    }
    if sign { temp = -temp; }
    temp
}

fn acos(f64 x) : f64 { c(PI2) - asin(x) }

fn atan2(f64 y, f64 x) : f64 {
    if isNaN(y) || isNaN(x) { return nan(); }
    if y == 0.0 {
        if x >= 0.0 && !signbit(x) { return copysign(0.0, y); }
        return copysign(c(PI), y);
    }
    if x == 0.0 { return copysign(c(PI2), y); }
    if isInf(x, 0) {
        if isInf(x, 1) {
            if isInf(y, 0) { return copysign(c(PI4), y); }
            return copysign(0.0, y);
        }
        if isInf(y, 0) { return copysign(c(PI34), y); }
        return copysign(c(PI), y);
    }
    if isInf(y, 0) { return copysign(c(PI2), y); }
    let q = atan(y / x);
    if x < 0.0 {
        if q <= 0.0 { return q + c(PI); }
        return q - c(PI);
    }
    q
}

// ---------------------------------------------------------------- exp, log (amd64 assembly)

// cvtsd2sl is CVTSD2SL: round to nearest even, 0x80000000 when out of range.
fn cvtsd2sl(f64 x) : int {
    if isNaN(x) || x >= c(4746794007246405632) || x < c(-4476578029605224448) { return -2147483648; }
    let t = eval.ftrunc(x);
    var r = int(t);
    let d = x - t;
    if d > 0.5 || (d == 0.5 && (r & 1) != 0) { r += 1; }
    if d < -0.5 || (d == -0.5 && (r & 1) != 0) { r -= 1; }
    r
}

fn exp(f64 x) : f64 {
    let bx = bitsOf(x);
    if (bx & 9223372036854775807) >= INF_BITS {
        if bx == (INF_BITS | MIN_INT) { return 0.0; }
        return x;
    }
    if x > c(OVERFLOW) { return inf(1); }
    var bxi = cvtsd2sl(c(LOG2E) * x);
    let k = f64(bxi);
    var x0 = fma(-c(LN2U), k, x);
    x0 = fma(-c(LN2L), k, x0);
    x0 = x0 * 0.0625;
    var x1 = c(EXPD8);
    x1 = fma(x1, x0, c(EXPD7));
    x1 = fma(x1, x0, c(EXPD6));
    x1 = fma(x1, x0, c(EXPD5));
    x1 = fma(x1, x0, c(EXPD4));
    x1 = fma(x1, x0, c(EXPD3));
    x1 = fma(x1, x0, c(EXPD0));
    x1 = fma(x1, x0, c(EXPD1));
    x0 = x0 * x1;
    x1 = x0 + 2.0;
    x0 = x0 * x1;
    x1 = x0 + 2.0;
    x0 = x0 * x1;
    x1 = x0 + 2.0;
    x0 = x0 * x1;
    x1 = x0 + 2.0;
    x0 = fma(x0, x1, 1.0);
    // return fr * 2**exponent
    bxi += 1023;
    if bxi <= 0 {
        if bxi < -52 { return 0.0; }
        bxi += 1022;
        x0 = x0 * c(bxi << 52);
        bxi = 1;
    } else if bxi >= 2047 {
        return inf(1);
    }
    x0 * c(bxi << 52)
}

fn log(f64 x) : f64 {
    let bx = bitsOf(x);
    if (bx & 9223372036854775807) == 0 { return inf(-1); }
    if bx < 0 { return nan(); }
    if bx >= INF_BITS { return x; }
    var f1 = c((bx & 4503599627370495) | 4602678819172646912);
    var k = f64(((bx >> 52) & 2047) - 1022);
    if !(c(HSQRT2) < f1) {
        k = k - 1.0;
        f1 = f1 * 2.0;
    } else {
        f1 = f1 * 1.0;
    }
    let f = f1 - 1.0;
    let s = f / (2.0 + f);
    let s2 = s * s;
    let s4 = s2 * s2;
    let t1 = s2 * (((c(L7) * s4 + c(L5)) * s4 + c(L3)) * s4 + c(L1));
    let t2 = s4 * ((c(L6) * s4 + c(L4)) * s4 + c(L2));
    let r = t1 + t2;
    let hfsq = 0.5 * f * f;
    let x3 = s * (hfsq + r) + c(LN2LO) * k;
    let x0 = (hfsq - x3) - f;
    k * c(LN2HI) - x0
}

fn log10(f64 x) : f64 { log(x) * c(INV_LN10) }

fn log2(f64 x) : f64 {
    let fe = frexp(x);
    if fe.frac == 0.5 { return f64(fe.exp - 1); }
    log(fe.frac) * c(INV_LN2) + f64(fe.exp)
}

// ---------------------------------------------------------------- pow, mod

fn isOddInt(f64 x) : bool {
    if abs(x) >= 9007199254740992.0 { return false; }
    let xi = modfInt(x);
    let xf = modfFrac(x);
    xf == 0.0 && (int(xi) & 1) == 1
}

fn pow(f64 x, f64 y) : f64 {
    if y == 0.0 || x == 1.0 { return 1.0; }
    if y == 1.0 { return x; }
    if isNaN(x) || isNaN(y) { return nan(); }
    if x == 0.0 {
        if y < 0.0 {
            if signbit(x) && isOddInt(y) { return inf(-1); }
            return inf(1);
        }
        if y > 0.0 {
            if signbit(x) && isOddInt(y) { return x; }
            return 0.0;
        }
    } else if isInf(y, 0) {
        if x == -1.0 { return 1.0; }
        if (abs(x) < 1.0) == isInf(y, 1) { return 0.0; }
        return inf(1);
    } else if isInf(x, 0) {
        if isInf(x, -1) { return pow(1.0 / x, -y); }
        if y < 0.0 { return 0.0; }
        if y > 0.0 { return inf(1); }
    } else if y == 0.5 {
        return core.fsqrt(x);
    } else if y == -0.5 {
        return 1.0 / core.fsqrt(x);
    }
    var yi = modfInt(abs(y));
    var yf = modfFrac(abs(y));
    if yf != 0.0 && x < 0.0 { return nan(); }
    if yi >= 9223372036854775808.0 {
        if x == -1.0 { return 1.0; }
        if (abs(x) < 1.0) == (y > 0.0) { return 0.0; }
        return inf(1);
    }
    var f64 a1 = 1.0;
    var ae = 0;
    if yf != 0.0 {
        if yf > 0.5 {
            yf = yf - 1.0;
            yi = yi + 1.0;
        }
        a1 = exp(yf * log(x));
    }
    let fe = frexp(x);
    var x1 = fe.frac;
    var xe = fe.exp;
    var i = int(yi);
    while i != 0 {
        if xe < -4096 || 4096 < xe {
            ae += xe;
            break;
        }
        if (i & 1) == 1 {
            a1 = a1 * x1;
            ae += xe;
        }
        x1 = x1 * x1;
        xe = xe << 1;
        if x1 < 0.5 {
            x1 = x1 + x1;
            xe -= 1;
        }
        i = i >> 1;
    }
    if y < 0.0 {
        a1 = 1.0 / a1;
        ae = -ae;
    }
    ldexp(a1, ae)
}

fn mod(f64 x, f64 y0) : f64 {
    if y0 == 0.0 || isInf(x, 0) || isNaN(x) || isNaN(y0) { return nan(); }
    let y = abs(y0);
    let yfe = frexp(y);
    var r = x;
    if x < 0.0 { r = -x; }
    while r >= y {
        let rfe = frexp(r);
        var rexp = rfe.exp;
        if rfe.frac < yfe.frac { rexp -= 1; }
        r = r - ldexp(y, rexp - yfe.exp);
    }
    if x < 0.0 { r = -r; }
    r
}

// ---------------------------------------------------------------- fma

// fma is x*y+z rounded once (math.FMA, the VFMADD instructions), computed
// exactly with big integers.
fn fma(f64 x, f64 y, f64 z) : f64 {
    let bx = bitsOf(x);
    let by = bitsOf(y);
    let bz = bitsOf(z);
    if x == 0.0 || y == 0.0 || z == 0.0 || (bx & INF_BITS) == INF_BITS || (by & INF_BITS) == INF_BITS { return x * y + z; }
    if (bz & INF_BITS) == INF_BITS { return z; }
    let ex = mantExp(bx);
    let ey = mantExp(by);
    let ez = mantExp(bz);
    var p = bigMul(bigOf(mantOf(bx)), bigOf(mantOf(by)));
    let ep = ex + ey;
    var q = bigOf(mantOf(bz));
    let e0 = if ep < ez { ep } else { ez };
    p = bigShl(p, ep - e0);
    q = bigShl(q, ez - e0);
    let sp = (bx < 0) != (by < 0);
    let sz = bz < 0;
    var m = List<int>();
    var neg = sp;
    if sp == sz {
        m = bigAdd(p, q);
    } else {
        let cmp = bigCmp(p, q);
        if cmp == 0 { return 0.0; }
        if cmp > 0 {
            m = bigSub(p, q);
        } else {
            m = bigSub(q, p);
            neg = sz;
        }
    }
    // round m * 2^e0 to 53 bits
    let l = bigBitLen(m);
    var shift = l - 53;
    if e0 + shift < -1074 { shift = -1074 - e0; }
    var mant = 0;
    var e = e0 + shift;
    if shift <= 0 {
        mant = bigLow(bigShl(m, -shift));
    } else {
        mant = bigLow(bigShr(m, shift));
        let half = bigBit(m, shift - 1);
        let sticky = bigAnyBelow(m, shift - 1);
        if half && (sticky || (mant & 1) == 1) { mant += 1; }
        if mant == 9007199254740992 {
            mant = mant >> 1;
            e += 1;
        }
    }
    var bits = 0;
    if mant >= 4503599627370496 {
        let biased = e + 1075;
        if biased >= 2047 {
            bits = INF_BITS;
        } else {
            bits = (biased << 52) | (mant & 4503599627370495);
        }
    } else {
        bits = mant;
    }
    if neg { bits = bits | MIN_INT; }
    c(bits)
}

fn mantOf(int b) : int {
    let e = (b >> 52) & 2047;
    let m = b & 4503599627370495;
    if e == 0 { return m; }
    m | 4503599627370496
}

// mantExp is the exponent of the unit of mantOf(b).
fn mantExp(int b) : int {
    var e = (b >> 52) & 2047;
    if e == 0 { e = 1; }
    e - 1075
}

// big integers: little-endian 32-bit limbs
fn bigOf(int v) : List<int> {
    var l = List<int>();
    var x = v;
    while x != 0 {
        ref l.push(x & 4294967295);
        x = eval.lshr(x, 32);
    }
    l
}

fn bigMul(view List<int> a, view List<int> b) : List<int> {
    var r = List<int>();
    var i = 0;
    while i < a.len() + b.len() + 1 {
        ref r.push(0);
        i += 1;
    }
    i = 0;
    while i < a.len() {
        var carry = 0;
        var j = 0;
        while j < b.len() {
            let t = a[i] * b[j];
            // t < 2^64: add in two halves to stay exact
            let lo = (t & 4294967295) + r[i + j] + carry;
            r[i + j] = lo & 4294967295;
            carry = eval.lshr(t, 32) + eval.lshr(lo, 32);
            j += 1;
        }
        var k = i + b.len();
        while carry != 0 {
            let s = r[k] + carry;
            r[k] = s & 4294967295;
            carry = eval.lshr(s, 32);
            k += 1;
        }
        i += 1;
    }
    bigTrim(ref r);
    r
}

fn bigTrim(ref List<int> a) {
    var n = a.len();
    while n > 0 && a[n - 1] == 0 { n -= 1; }
    ref a.truncate(n);
}

fn bigShl(view List<int> a, int k) : List<int> {
    var r = List<int>();
    let limbs = k / 32;
    let bits = k % 32;
    var i = 0;
    while i < limbs {
        ref r.push(0);
        i += 1;
    }
    var carry = 0;
    for x in a {
        let v = (x << bits) | carry;
        ref r.push(v & 4294967295);
        carry = eval.lshr(v, 32);
    }
    if carry != 0 { ref r.push(carry); }
    bigTrim(ref r);
    r
}

fn bigShr(view List<int> a, int k) : List<int> {
    var r = List<int>();
    let limbs = k / 32;
    let bits = k % 32;
    var i = limbs;
    while i < a.len() {
        var v = eval.lshr(a[i], bits);
        if i + 1 < a.len() && bits > 0 { v = v | ((a[i + 1] << (32 - bits)) & 4294967295); }
        ref r.push(v);
        i += 1;
    }
    bigTrim(ref r);
    r
}

fn bigLow(view List<int> a) : int {
    var v = 0;
    if a.len() > 0 { v = a[0]; }
    if a.len() > 1 { v = v | (a[1] << 32); }
    v
}

fn bigAdd(view List<int> a, view List<int> b) : List<int> {
    var r = List<int>();
    var carry = 0;
    var i = 0;
    while i < a.len() || i < b.len() || carry != 0 {
        var s = carry;
        if i < a.len() { s += a[i]; }
        if i < b.len() { s += b[i]; }
        ref r.push(s & 4294967295);
        carry = eval.lshr(s, 32);
        i += 1;
    }
    bigTrim(ref r);
    r
}

// bigSub is a - b for a >= b.
fn bigSub(view List<int> a, view List<int> b) : List<int> {
    var r = List<int>();
    var borrow = 0;
    var i = 0;
    while i < a.len() {
        var s = a[i] - borrow;
        if i < b.len() { s -= b[i]; }
        if s < 0 {
            s += 4294967296;
            borrow = 1;
        } else {
            borrow = 0;
        }
        ref r.push(s);
        i += 1;
    }
    bigTrim(ref r);
    r
}

fn bigCmp(view List<int> a, view List<int> b) : int {
    if a.len() != b.len() { return if a.len() < b.len() { -1 } else { 1 }; }
    var i = a.len() - 1;
    while i >= 0 {
        if a[i] != b[i] { return if a[i] < b[i] { -1 } else { 1 }; }
        i -= 1;
    }
    0
}

fn bigBitLen(view List<int> a) : int {
    if a.len() == 0 { return 0; }
    let top = a[a.len() - 1];
    (a.len() - 1) * 32 + (64 - leadingZeros(top))
}

fn bigBit(view List<int> a, int i) : bool {
    let l = i / 32;
    if l >= a.len() { return false; }
    ((a[l] >> (i % 32)) & 1) == 1
}

// bigAnyBelow reports whether a bit below bit i is set.
fn bigAnyBelow(view List<int> a, int i) : bool {
    var k = 0;
    while k < i {
        if bigBit(a, k) { return true; }
        k += 1;
    }
    false
}
