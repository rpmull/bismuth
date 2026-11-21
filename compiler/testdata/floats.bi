struct P {
    f64 x;
    f64 y;
}

fn dist2(P a, P b) : f64 {
    let dx = a.x - b.x;
    let dy = a.y - b.y;
    dx * dx + dy * dy
}

fn many(f64 a, int i, f64 b, f64 c, int j, f64 d, f64 e, f64 f, f64 g, f64 h, f64 k, f64 l) : f64 {
    a + b * 2.0 + c * 3.0 + d * 4.0 + e * 5.0 + f * 6.0 + g * 7.0 + h * 8.0 + k * 9.0 + l * 10.0 + f64(i + j)
}

fn clampf(f64 v) : f64 {
    if v < 0.0 { 0.0 } else if v > 1.0 { 1.0 } else { v }
}

fn main() {
    let p = P { x: 1.5, y: 2.25 };
    let q = P { x: -0.5, y: 0.25 };
    print("{int(dist2(p, q) * 1000.0)}");
    var f64 acc = 0.0;
    var i = 0;
    while i < 1000 {
        acc += f64(i) * 0.5;
        i += 1;
    }
    print("{int(acc)}");
    print("{int(many(1.0, 2, 3.0, 4.0, 5, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0))}");
    var xs = List<f64>();
    for k in 0..10 { ref xs.push(f64(k) / 4.0); }
    var f64 s = 0.0;
    for x in xs { s += clampf(x - 0.5); }
    print("{int(s * 100.0)}");
    let f64 a1 = 0.1;
    let f64 a2 = 0.2;
    let f64 a3 = 0.3;
    let f64 h1 = 1e300;
    let f64 h2 = 1e10;
    let f64 h3 = 1e308;
    let f64 neg = -2.75;
    print("{int(neg)} {a1 + a2 == a3} {h1 * h2 > h3}");
    let f64 big = 123456789.987654321;
    print("{int(big * 10.0)}");
    let f64 tiny = 4.9e-324;
    let f64 z = 0.0;
    let f64 nz = -0.0;
    print("{tiny > z} {tiny / 2.0 == z} {a1 + a2 != a3} {nz == z}");
    var f64 m = 1.0;
    var n = 0;
    while m != m + 1.0 {
        m *= 2.0;
        n += 1;
    }
    print("{n}");
}
