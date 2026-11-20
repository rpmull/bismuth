// std.noise: Perlin, OpenSimplex2, value and cellular noise and the
// fractal sums. Values print as integers (ten-thousandths) and grids as
// checksums, so the output is the same on every OS and optimization level.
import std.noise;

fn q(f32 v) : int {
    let s = v * 10000.0;
    int(s < 0.0 ? s - 0.5 : s + 0.5)
}

// scan samples f on a 64 x 64 grid and prints its range, mean and checksum.
fn scan(str name, fn(f32, f32) : f32 f) {
    var f32 lo = 1e9;
    var f32 hi = -1e9;
    var sum = 0;
    var u64 check = 1469598103934665603;
    for j in 0..64 {
        for i in 0..64 {
            let v = f(f32(i) * 0.173 - 5.5, f32(j) * 0.191 + 2.25);
            lo = min(lo, v);
            hi = max(hi, v);
            let k = q(v);
            sum += k;
            check = (check ^ u64.wrap(k)) * 1099511628211;
        }
    }
    print("{name}: min {q(lo)} max {q(hi)} mean {sum / 4096} check {check % 1000000007}");
}

fn main() {
    let n = noise.Noise.new(2024);
    print("perlin: {q(n.perlin(0.5, 0.5))} {q(n.perlin(12.3, -4.56))} {q(n.perlin(1.25, 2.5, 3.75))} at lattice points {q(n.perlin(3.0, 7.0))} {q(n.perlin(vec3(1, 2, 3)))}");
    print("perlin repeats every 256: {n.perlin(1.25, 2.75) == n.perlin(257.25, 2.75)} {n.perlin(1.25, 2.75, 0.5) == n.perlin(1.25, 258.75, 0.5)}");
    print("simplex: {q(n.simplex(0.5, 0.5))} {q(n.simplex(12.3, -4.56))} {q(n.simplex(1.25, 2.5, 3.75))} {q(n.simplexXY(1.25, 2.5, 3.75))} {q(n.simplex(vec2(-7.5, 3.25)))}");
    print("value: {q(n.value(0.5, 0.5))} {q(n.value(12.3, -4.56))} {q(n.value(1.25, 2.5, 3.75))}");
    let c = n.cellular(3.3, 4.4);
    let c3 = n.cellular(vec3(1.5, -2.25, 0.75), noise.Metric.Manhattan, 0.8);
    print("cellular: f1 {q(c.f1)} f2 {q(c.f2)} id {c.id} value {q(c.value())} | 3d manhattan f1 {q(c3.f1)} f2 {q(c3.f2)} id {c3.id}");
    print("same cell, same id: {n.cellular(10.01, 10.01, noise.Metric.Euclidean, 0.0).id == n.cellular(10.4, 10.4, noise.Metric.Euclidean, 0.0).id}");

    scan("perlin2", (x, y) => n.perlin(x, y));
    scan("perlin3", (x, y) => n.perlin(x, y, 0.5 * x - y));
    scan("simplex2", (x, y) => n.simplex(x, y));
    scan("simplex3", (x, y) => n.simplex(x, y, 0.5 * x - y));
    scan("simplexXY", (x, y) => n.simplexXY(x, y, 1.5));
    scan("value2", (x, y) => n.value(x, y));
    scan("value3", (x, y) => n.value(x, y, 0.7));
    scan("cell f1", (x, y) => n.cellular(x, y).f1);
    scan("cell f2-f1", (x, y) => { let k = n.cellular(x, y); k.f2 - k.f1 });
    scan("cell sq", (x, y) => n.cellular(x, y, noise.Metric.EuclideanSq).f1);
    scan("cell manhattan", (x, y) => n.cellular(x, y, noise.Metric.Manhattan, 0.5).f1);
    scan("cell chebyshev", (x, y) => n.cellular(x, y, noise.Metric.Chebyshev).f2);
    scan("cell3 f1", (x, y) => n.cellular(x, y, 0.25 * x).f1);
    scan("fbm", (x, y) => n.fbm(x, y));
    scan("fbm perlin 3d", (x, y) => n.fbm(x, y, 2.0, noise.Fractal { basis: noise.Basis.Perlin, octaves: 4 }));
    scan("ridged", (x, y) => n.ridged(x, y));
    scan("ridged value 3d", (x, y) => n.ridged(x, y, 0.3, noise.Fractal { basis: noise.Basis.Value, gain: 0.6 }));
    scan("turbulence", (x, y) => n.turbulence(x, y, noise.Fractal { lacunarity: 2.5, octaves: 6 }));
    scan("turbulence 3d", (x, y) => n.turbulence(x, y, -1.0));

    // seeds: equal seeds agree, different seeds don't
    let m = noise.Noise.new(2024);
    let o = noise.Noise.new(2025);
    var same = 0;
    var differ = 0;
    for i in 0..100 {
        let x = f32(i) * 0.37 + 0.11;
        let y = f32(i) * 0.21 - 3.0;
        if m.perlin(x, y) == n.perlin(x, y) && m.simplex(x, y, 1.0) == n.simplex(x, y, 1.0) && m.cellular(x, y).f1 == n.cellular(x, y).f1 { same += 1; }
        if o.perlin(x, y) != n.perlin(x, y) && o.simplex(x, y) != n.simplex(x, y) && o.value(x, y) != n.value(x, y) { differ += 1; }
    }
    print("seeds: {same} of 100 equal for one seed, {differ} of 100 differ for another");
}
