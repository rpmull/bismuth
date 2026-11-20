// Distributions, weighted choice and random points, on Rng.

// WeightError is why Weighted.new refused a list of weights.
enum WeightError {
    Empty,                // no weights
    Invalid(int index),   // a weight that is negative, NaN or infinite
    ZeroTotal,            // the weights add up to 0
}

impl Rng {
    // normal returns a normally distributed float (Marsaglia's polar form
    // of Box-Muller). Values come in pairs; the second is kept for the
    // next call.
    fn normal(ref self, f64 mean = 0.0, f64 sd = 1.0) : f64 {
        if self.hasSpare {
            self.hasSpare = false;
            return mean + sd * self.spare;
        }
        var f64 u = 0.0;
        var f64 v = 0.0;
        var f64 s = 0.0;
        while true {
            u = 2.0 * ref self.float() - 1.0;
            v = 2.0 * ref self.float() - 1.0;
            s = u * u + v * v;
            if s < 1.0 && s > 0.0 { break; }
        }
        let m = core.fsqrt(-2.0 * ln(s) / s);
        self.spare = v * m;
        self.hasSpare = true;
        mean + sd * (u * m)
    }

    // exponential returns an exponentially distributed float with the
    // given rate (mean 1 / rate).
    fn exponential(ref self, f64 rate = 1.0) : f64 {
        -ln(1.0 - ref self.float()) / rate
    }

    // poisson returns how many events happen in an interval where mean
    // are expected: Knuth's product method below 10, Hormann's
    // transformed rejection (PTRS) from 10 up.
    fn poisson(ref self, f64 mean) : int {
        if mean < 0.0 || mean != mean { panic("Rng.poisson: mean {mean} is not >= 0"); }
        if mean == 0.0 { return 0; }
        if mean < 10.0 {
            let limit = exp(-mean);
            var k = 0;
            var p = ref self.float();
            while p > limit {
                k += 1;
                p = p * ref self.float();
            }
            return k;
        }
        let slam = core.fsqrt(mean);
        let loglam = ln(mean);
        let f64 b = 0.931 + 2.53 * slam;
        let f64 a = -0.059 + 0.02483 * b;
        let f64 invalpha = 1.1239 + 1.1328 / (b - 3.4);
        let f64 vr = 0.9277 - 3.6224 / (b - 2.0);
        while true {
            let u = ref self.float() - 0.5;
            let v = ref self.float();
            let us = 0.5 - core.fabs(u);
            if us <= 0.0 { continue; }
            let kf = floor64((2.0 * a / us + b) * u + mean + 0.43);
            if us >= 0.07 && v <= vr { return int(kf); }
            if kf < 0.0 || kf > 4.0e18 || (us < 0.013 && v > us) { continue; }
            let k = int(kf);
            if ln(v) + ln(invalpha) - ln(a / (us * us) + b) <= -mean + kf * loglam - logGamma(kf + 1.0) {
                return k;
            }
        }
        0
    }

    // inCircle returns a uniform point inside the circle (the disc) of
    // radius r around the origin.
    fn inCircle(ref self, f32 r = 1.0) : vec2 {
        while true {
            let x = 2.0 * ref self.float32() - 1.0;
            let y = 2.0 * ref self.float32() - 1.0;
            if x * x + y * y < 1.0 { return vec2(x * r, y * r); }
        }
        vec2(0)
    }

    // onCircle returns a uniform point on the circle of radius r.
    fn onCircle(ref self, f32 r = 1.0) : vec2 {
        while true {
            let x = 2.0 * ref self.float32() - 1.0;
            let y = 2.0 * ref self.float32() - 1.0;
            let s = x * x + y * y;
            if s < 1.0 && s > 0.0001 {
                let k = r / core.fsqrt(s);
                return vec2(x * k, y * k);
            }
        }
        vec2(0)
    }

    // inSphere returns a uniform point inside the ball of radius r.
    fn inSphere(ref self, f32 r = 1.0) : vec3 {
        while true {
            let x = 2.0 * ref self.float32() - 1.0;
            let y = 2.0 * ref self.float32() - 1.0;
            let z = 2.0 * ref self.float32() - 1.0;
            if x * x + y * y + z * z < 1.0 { return vec3(x * r, y * r, z * r); }
        }
        vec3(0)
    }

    // onSphere returns a uniform point on the sphere of radius r
    // (Marsaglia 1972: no trigonometry).
    fn onSphere(ref self, f32 r = 1.0) : vec3 {
        while true {
            let u = 2.0 * ref self.float32() - 1.0;
            let v = 2.0 * ref self.float32() - 1.0;
            let s = u * u + v * v;
            if s < 1.0 {
                let f = 2.0 * core.fsqrt(1.0 - s);
                return vec3(u * f * r, v * f * r, (1.0 - 2.0 * s) * r);
            }
        }
        vec3(0)
    }

    // inDisc returns a uniform point on the flat disc of radius r around
    // center, facing normal.
    fn inDisc(ref self, vec3 center, vec3 normal, f32 r = 1.0) : vec3 {
        let n = normal.normalized;
        let f32 sign = n.z >= 0.0 ? 1.0 : -1.0;
        let a = -1.0 / (sign + n.z);
        let b = n.x * n.y * a;
        let t = vec3(1.0 + sign * n.x * n.x * a, sign * b, -sign * n.x);
        let bt = vec3(b, sign + n.y * n.y * a, -n.y);
        let p = ref self.inCircle(r);
        center + t * p.x + bt * p.y
    }
}

// Weighted picks indices with probabilities proportional to their
// weights, in O(1) per pick (Vose's alias method). Building it is O(n).
struct Weighted {
    priv List<f64> prob;
    priv List<int> alias;
}

impl Weighted {
    fn new(view List<f64> weights) : Weighted ! WeightError {
        let n = weights.len;
        if n == 0 { return WeightError.Empty; }
        var f64 total = 0.0;
        for i in 0..n {
            let w = weights[i];
            if w != w || w < 0.0 || w - w != 0.0 { return WeightError.Invalid(i); }
            total += w;
        }
        if total <= 0.0 { return WeightError.ZeroTotal; }
        if total - total != 0.0 { return WeightError.Invalid(0); }
        var scaled = List<f64>.withCapacity(n);
        var prob = List<f64>.withCapacity(n);
        var alias = List<int>.withCapacity(n);
        var small = List<int>();
        var large = List<int>();
        let k = f64(n) / total;
        for i in 0..n {
            let p = weights[i] * k;
            ref scaled.push(p);
            ref prob.push(1.0);
            ref alias.push(i);
            if p < 1.0 { ref small.push(i); } else { ref large.push(i); }
        }
        while small.len > 0 && large.len > 0 {
            let l = ref small.pop() ?? 0;
            let g = ref large.pop() ?? 0;
            prob[l] = scaled[l];
            alias[l] = g;
            let rest = (scaled[g] + scaled[l]) - 1.0;
            scaled[g] = rest;
            if rest < 1.0 { ref small.push(g); } else { ref large.push(g); }
        }
        // what is left has probability 1 up to rounding
        Weighted { prob: prob, alias: alias }
    }

    fn len(view self) : int { self.prob.len }

    // sample returns an index i with probability weights[i] / total.
    fn sample(view self, ref Rng r) : int {
        let i = int(ref r.below(u64(self.prob.len)));
        let u = ref r.float();
        u < self.prob[i] ? i : self.alias[i]
    }
}

// ---------------------------------------------------------------- math

// ln and exp are fdlibm's algorithms (e_log.c, e_exp.c), written out so
// that results don't depend on the C library's.

priv fn hiWord(f64 x) : int { int(i32.wrap(core.bitcast<u64>(x) >> 32)) }

priv fn withHiWord(f64 x, int hi) : f64 {
    let bits = core.bitcast<u64>(x);
    core.bitcast<f64>((u64.wrap(hi) << 32) | (bits & 0xffffffff))
}

// ln is the natural logarithm.
priv fn ln(f64 xin) : f64 {
    let f64 ln2Hi = 6.93147180369123816490e-01;
    let f64 ln2Lo = 1.90821492927058770002e-10;
    let f64 lg1 = 6.666666666666735130e-01;
    let f64 lg2 = 3.999999999940941908e-01;
    let f64 lg3 = 2.857142874366239149e-01;
    let f64 lg4 = 2.222219843214978396e-01;
    let f64 lg5 = 1.818357216161805012e-01;
    let f64 lg6 = 1.531383769920937332e-01;
    let f64 lg7 = 1.479819860511658591e-01;
    var x = xin;
    if x != x { return x; }
    if x < 0.0 { return (x - x) / 0.0; }
    if x == 0.0 { return -1.0 / 0.0; }
    var hx = hiWord(x);
    var k = 0;
    if hx < 0x00100000 {
        // subnormal: scale up by 2^54
        k -= 54;
        x = x * 18014398509481984.0;
        hx = hiWord(x);
    }
    if hx >= 0x7ff00000 { return x + x; }
    k += (hx >> 20) - 1023;
    hx = hx & 0x000fffff;
    let i = (hx + 0x95f64) & 0x100000;
    x = withHiWord(x, hx | (i ^ 0x3ff00000));
    k += i >> 20;
    let f = x - 1.0;
    let dk = f64(k);
    if (0x000fffff & (2 + hx)) < 3 {
        if f == 0.0 { return k == 0 ? 0.0 : dk * ln2Hi + dk * ln2Lo; }
        let r = f * f * (0.5 - 0.33333333333333333 * f);
        return k == 0 ? f - r : dk * ln2Hi - ((r - dk * ln2Lo) - f);
    }
    let s = f / (2.0 + f);
    let z = s * s;
    let w = z * z;
    let t1 = w * (lg2 + w * (lg4 + w * lg6));
    let t2 = z * (lg1 + w * (lg3 + w * (lg5 + w * lg7)));
    let r = t2 + t1;
    if ((hx - 0x6147a) | (0x6b851 - hx)) > 0 {
        let hfsq = 0.5 * f * f;
        if k == 0 { return f - (hfsq - s * (hfsq + r)); }
        return dk * ln2Hi - ((hfsq - (s * (hfsq + r) + dk * ln2Lo)) - f);
    }
    if k == 0 { return f - s * (f - r); }
    dk * ln2Hi - ((s * (f - r) - dk * ln2Lo) - f)
}

// exp is e to the power x.
priv fn exp(f64 x) : f64 {
    let f64 ln2Hi = 6.93147180369123816490e-01;
    let f64 ln2Lo = 1.90821492927058770002e-10;
    let f64 invLn2 = 1.44269504088896338700e+00;
    let f64 p1 = 1.66666666666666019037e-01;
    let f64 p2 = -2.77777777770155933842e-03;
    let f64 p3 = 6.61375632143793436117e-05;
    let f64 p4 = -1.65339022054652515390e-06;
    let f64 p5 = 4.13813679705723846039e-08;
    if x != x { return x; }
    if x > 709.782712893383973096 { return 1.0 / 0.0; }
    if x < -745.13321910194110842 { return 0.0; }
    if core.fabs(x) < 3.7252902984e-09 { return 1.0 + x; }
    let k = int(x * invLn2 + (x < 0.0 ? -0.5 : 0.5));
    let dk = f64(k);
    let hi = x - dk * ln2Hi;
    let lo = dk * ln2Lo;
    let r = hi - lo;
    let t = r * r;
    let c = r - t * (p1 + t * (p2 + t * (p3 + t * (p4 + t * p5))));
    let y = 1.0 - ((lo - (r * c) / (2.0 - c)) - hi);
    if k >= -1021 {
        return core.bitcast<f64>(u64.wrap(i64.wrap(core.bitcast<u64>(y)) + k * 4503599627370496));
    }
    // the result is subnormal: scale in two steps
    let yb = core.bitcast<f64>(u64.wrap(i64.wrap(core.bitcast<u64>(y)) + (k + 1000) * 4503599627370496));
    yb * 9.3326361850321887899e-302
}

// floor64 rounds down to a whole number; x must fit in an int.
priv fn floor64(f64 x) : f64 {
    let t = f64(int(x));
    t > x ? t - 1.0 : t
}

// logGamma is ln(Gamma(x)) for x >= 1 (Stirling's series, shifted up to 7
// for small x), as numpy's random_loggam.
priv fn logGamma(f64 x) : f64 {
    if x == 1.0 || x == 2.0 { return 0.0; }
    var n = 0;
    if x < 7.0 { n = int(7.0 - x); }
    var x0 = x + f64(n);
    let x2 = (1.0 / x0) * (1.0 / x0);
    var f64 gl0 = -1.39243221690590e+00;
    gl0 = gl0 * x2 + 1.796443723688307e-01;
    gl0 = gl0 * x2 - 2.955065359477124e-02;
    gl0 = gl0 * x2 + 6.410256410256410e-03;
    gl0 = gl0 * x2 - 1.917526917526918e-03;
    gl0 = gl0 * x2 + 8.417508417508418e-04;
    gl0 = gl0 * x2 - 5.952380952380952e-04;
    gl0 = gl0 * x2 + 7.936507936507937e-04;
    gl0 = gl0 * x2 - 2.777777777777778e-03;
    gl0 = gl0 * x2 + 8.333333333333333e-02;
    var gl = gl0 / x0 + 0.5 * 1.8378770664093453 + (x0 - 0.5) * ln(x0) - x0;
    for i in 0..n {
        gl -= ln(x0 - 1.0);
        x0 -= 1.0;
    }
    gl
}
