// Freestanding libm functions for UEFI and Osmium targets: pure Bismuth
// IEEE-754 implementations exported under their C names so std math calls
// (sin, cos, pow, floor, fmod, ...) link with zero C library imports.

const f64 M_PI = 3.14159265358979323846;
const f64 M_TAU = 6.28318530717958647692;
const f64 M_HALF_PI = 1.57079632679489661923;
const f64 M_LN2 = 0.69314718055994530942;
const f64 M_LN10 = 2.30258509299404568402;

fn efiAbs64(f64 x) : f64 { x < 0.0 ? -x : x }

@cname("trunc") export c fn efiTrunc(f64 x) : f64 {
    if x != x || efiAbs64(x) >= 4503599627370496.0 { return x; }
    let i = i64(x);
    f64(i)
}

@cname("floor") export c fn efiFloor(f64 x) : f64 {
    let t = efiTrunc(x);
    if x < t { return t - 1.0; }
    t
}

@cname("ceil") export c fn efiCeil(f64 x) : f64 {
    let t = efiTrunc(x);
    if x > t { return t + 1.0; }
    t
}

@cname("round") export c fn efiMathRound(f64 x) : f64 {
    if x != x || efiAbs64(x) >= 4503599627370496.0 { return x; }
    x >= 0.0 ? efiFloor(x + 0.5) : efiCeil(x - 0.5)
}

@cname("fmod") export c fn efiFmod(f64 x, f64 y) : f64 {
    if x != x || y != y || y == 0.0 { return 0.0 / 0.0; }
    let q = efiTrunc(x / y);
    x - q * y
}

// hypot: the larger side scaled to 1 first, so squares neither overflow nor underflow
@cname("hypot") export c fn efiHypot(f64 x, f64 y) : f64 {
    let ax = efiAbs64(x);
    let ay = efiAbs64(y);
    if ax == 1.0 / 0.0 || ay == 1.0 / 0.0 { return 1.0 / 0.0; }
    if ax != ax || ay != ay { return ax + ay; }
    let big = ax > ay ? ax : ay;
    let small = ax > ay ? ay : ax;
    if big == 0.0 { return 0.0; }
    let r = small / big;
    big * (1.0 + r * r).sqrt()
}

@cname("fmodf") export c fn efiFmodf(f32 x, f32 y) : f32 { f32(efiFmod(f64(x), f64(y))) }
@cname("hypotf") export c fn efiHypotf(f32 x, f32 y) : f32 { f32(efiHypot(f64(x), f64(y))) }
@cname("floorf") export c fn efiFloorf(f32 x) : f32 { f32(efiFloor(f64(x))) }
@cname("ceilf") export c fn efiCeilf(f32 x) : f32 { f32(efiCeil(f64(x))) }
@cname("roundf") export c fn efiMathRoundf(f32 x) : f32 { f32(efiMathRound(f64(x))) }
@cname("truncf") export c fn efiTruncf(f32 x) : f32 { f32(efiTrunc(f64(x))) }

fn efiReduceAngle(f64 x) : f64 {
    var r = efiFmod(x, M_TAU);
    if r > M_PI { r -= M_TAU; }
    if r < -M_PI { r += M_TAU; }
    r
}

@cname("sin") export c fn efiSin(f64 x) : f64 {
    if x != x { return x; }
    var a = efiReduceAngle(x);
    var f64 sign = 1.0;
    if a < 0.0 { a = -a; sign = -1.0; }
    if a > M_HALF_PI { a = M_PI - a; }
    let x2 = a * a;
    var term = a;
    var sum = a;
    var k = 1;
    while k <= 10 {
        term = -term * x2 / f64((2 * k) * (2 * k + 1));
        sum += term;
        k += 1;
    }
    sign * sum
}

@cname("cos") export c fn efiCos(f64 x) : f64 { efiSin(x + M_HALF_PI) }

@cname("tan") export c fn efiTan(f64 x) : f64 {
    let c = efiCos(x);
    efiSin(x) / c
}

@cname("sinf") export c fn efiSinf(f32 x) : f32 { f32(efiSin(f64(x))) }
@cname("cosf") export c fn efiCosf(f32 x) : f32 { f32(efiCos(f64(x))) }
@cname("tanf") export c fn efiTanf(f32 x) : f32 { f32(efiTan(f64(x))) }

fn efiSqrt64(f64 x) : f64 {
    if x <= 0.0 { return x == 0.0 ? 0.0 : 0.0 / 0.0; }
    var g = x > 1.0 ? x * 0.5 : 1.0;
    for i in 0..40 {
        let next = 0.5 * (g + x / g);
        if next == g { break; }
        g = next;
    }
    g
}

@cname("atan") export c fn efiAtan(f64 x) : f64 {
    if x != x { return x; }
    var neg = false;
    var a = x;
    if a < 0.0 { neg = true; a = -a; }
    var inv = false;
    if a > 1.0 { a = 1.0 / a; inv = true; }
    // half-angle reduction twice so |t| <= tan(pi/16) ~ 0.199 for fast Taylor convergence
    var t = a / (1.0 + efiSqrt64(1.0 + a * a));
    t = t / (1.0 + efiSqrt64(1.0 + t * t));
    let t2 = t * t;
    var term = t;
    var sum = t;
    var k = 1;
    while k <= 12 {
        term = -term * t2;
        sum += term / f64(2 * k + 1);
        k += 1;
    }
    var r = 4.0 * sum;
    if inv { r = M_HALF_PI - r; }
    neg ? -r : r
}

@cname("atan2") export c fn efiAtan2(f64 y, f64 x) : f64 {
    if x > 0.0 { return efiAtan(y / x); }
    if x < 0.0 {
        if y >= 0.0 { return efiAtan(y / x) + M_PI; }
        return efiAtan(y / x) - M_PI;
    }
    if y > 0.0 { return M_HALF_PI; }
    if y < 0.0 { return -M_HALF_PI; }
    0.0
}

@cname("asin") export c fn efiAsin(f64 x) : f64 {
    if x < -1.0 || x > 1.0 { return 0.0 / 0.0; }
    if x == 1.0 { return M_HALF_PI; }
    if x == -1.0 { return -M_HALF_PI; }
    efiAtan(x / efiSqrt64(1.0 - x * x))
}

@cname("acos") export c fn efiAcos(f64 x) : f64 { M_HALF_PI - efiAsin(x) }

@cname("exp") export c fn efiExp(f64 x) : f64 {
    if x != x { return x; }
    if x > 709.78 { return 1.0 / 0.0; }
    if x < -745.0 { return 0.0; }
    let k = i64(efiMathRound(x / M_LN2));
    let r = x - f64(k) * M_LN2;
    var f64 term = 1.0;
    var f64 sum = 1.0;
    var i = 1;
    while i <= 20 {
        term = term * r / f64(i);
        sum += term;
        i += 1;
    }
    var f64 scale = 1.0;
    var n = k;
    if n > 0 {
        while n > 0 { scale *= 2.0; n -= 1; }
    } else if n < 0 {
        while n < 0 { scale *= 0.5; n += 1; }
    }
    sum * scale
}

@cname("log") export c fn efiLog(f64 x) : f64 {
    if x != x || x < 0.0 { return 0.0 / 0.0; }
    if x == 0.0 { return -1.0 / 0.0; }
    var m = x;
    var e = 0;
    while m >= 2.0 { m *= 0.5; e += 1; }
    while m < 1.0 { m *= 2.0; e -= 1; }
    // m in [1, 2): atanh series ln(m) = 2 * (y + y^3/3 + y^5/5 + ...)
    let y = (m - 1.0) / (m + 1.0);
    let y2 = y * y;
    var term = y;
    var sum = y;
    var k = 1;
    while k <= 16 {
        term = term * y2;
        sum += term / f64(2 * k + 1);
        k += 1;
    }
    2.0 * sum + f64(e) * M_LN2
}

@cname("log2") export c fn efiLog2(f64 x) : f64 { efiLog(x) / M_LN2 }
@cname("log10") export c fn efiLog10(f64 x) : f64 { efiLog(x) / M_LN10 }

@cname("pow") export c fn efiPow(f64 x, f64 y) : f64 {
    if y == 0.0 { return 1.0; }
    if x == 1.0 { return 1.0; }
    if x == 0.0 { return y > 0.0 ? 0.0 : 1.0 / 0.0; }
    let iy = efiTrunc(y);
    if iy == y && efiAbs64(y) < 1000000.0 {
        var n = i64(iy);
        var neg = false;
        if n < 0 { neg = true; n = -n; }
        var base = x;
        var f64 res = 1.0;
        while n > 0 {
            if (n & 1) != 0 { res *= base; }
            base *= base;
            n = n >> 1;
        }
        return neg ? 1.0 / res : res;
    }
    if x < 0.0 { return 0.0 / 0.0; }
    efiExp(y * efiLog(x))
}

@cname("powf") export c fn efiPowf(f32 x, f32 y) : f32 { f32(efiPow(f64(x), f64(y))) }

fn efiKeepMath() unsafe {
    let k = mem.cast<int>(core.static<[25]int>("rt.efimathkeep"));
    k[0] = core.bitcast<int>(core.fnAddr(efiTrunc));
    k[1] = core.bitcast<int>(core.fnAddr(efiFloor));
    k[2] = core.bitcast<int>(core.fnAddr(efiCeil));
    k[3] = core.bitcast<int>(core.fnAddr(efiMathRound));
    k[4] = core.bitcast<int>(core.fnAddr(efiFmod));
    k[5] = core.bitcast<int>(core.fnAddr(efiFmodf));
    k[6] = core.bitcast<int>(core.fnAddr(efiFloorf));
    k[7] = core.bitcast<int>(core.fnAddr(efiCeilf));
    k[8] = core.bitcast<int>(core.fnAddr(efiMathRoundf));
    k[9] = core.bitcast<int>(core.fnAddr(efiTruncf));
    k[10] = core.bitcast<int>(core.fnAddr(efiSin));
    k[11] = core.bitcast<int>(core.fnAddr(efiCos));
    k[12] = core.bitcast<int>(core.fnAddr(efiTan));
    k[13] = core.bitcast<int>(core.fnAddr(efiSinf));
    k[14] = core.bitcast<int>(core.fnAddr(efiCosf));
    k[15] = core.bitcast<int>(core.fnAddr(efiTanf));
    k[16] = core.bitcast<int>(core.fnAddr(efiAtan));
    k[17] = core.bitcast<int>(core.fnAddr(efiAtan2));
    k[18] = core.bitcast<int>(core.fnAddr(efiAsin));
    k[19] = core.bitcast<int>(core.fnAddr(efiAcos));
    k[20] = core.bitcast<int>(core.fnAddr(efiExp));
    k[21] = core.bitcast<int>(core.fnAddr(efiLog));
    k[22] = core.bitcast<int>(core.fnAddr(efiLog2));
    k[23] = core.bitcast<int>(core.fnAddr(efiLog10));
    k[24] = core.bitcast<int>(core.fnAddr(efiPow));
    let k2 = mem.cast<int>(core.static<[3]int>("rt.efimathkeep2"));
    k2[0] = core.bitcast<int>(core.fnAddr(efiPowf));
    k2[1] = core.bitcast<int>(core.fnAddr(efiHypot));
    k2[2] = core.bitcast<int>(core.fnAddr(efiHypotf));
}
