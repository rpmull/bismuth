// A vector accumulated in a loop and read lane by lane after it: the lanes
// are taken once after the loop (from a vector phi), including when the
// loop runs no times and the lanes are the starting vector's, and when an
// early exit leaves with a different vector.

@noinline
fn sum4(view List<u32> xs, int n) : u32x4 {
    var acc = u32x4.new(1, 2, 3, 4);
    for i in 0..n {
        let j = (i * 4) % xs.len();
        acc = acc + u32x4.new(xs[j], xs[(j + 1) % xs.len()], xs[(j + 2) % xs.len()], xs[(j + 3) % xs.len()]).shl(1);
    }
    acc
}

@noinline
fn splatStart(int n) : u32x4 {
    var acc = u32x4.splat(7);
    for i in 0..n { acc = acc.xor(u32x4.splat(u32.wrap(i * 2654435761))).rotl(5); }
    acc
}

@noinline
fn earlyExit(int n, u32 stop) : (u32, u32) {
    var acc = u32x4.splat(0);
    var i = 0;
    while i < n {
        acc = acc + u32x4.new(u32.wrap(i), 1, 2, 3);
        if acc.x > stop { return (acc.x, acc.w); }
        i += 1;
    }
    (acc.y, acc.z)
}

@noinline
fn floats(int n) : f32 {
    var acc = vec4(0.5, 0.5, 0.5, 0.5);
    for i in 0..n { acc = acc + vec4(1.0, 0.5, 0.25, 0.125) * f32(i); }
    acc.x + acc.y + acc.z + acc.w
}

fn main() {
    let List<u32> xs = [3, 9, 27, 81, 243, 729, 2187];
    for n in [0, 1, 5, 100] {
        let s = sum4(xs, n);
        let t = splatStart(n);
        print("{n}: {s.x} {s.y} {s.z} {s.w} | {t.x:x} {t.y:x} {t.z:x} {t.w:x} | {earlyExit(n, 40)} {earlyExit(n, 1_000_000)} | {floats(n)}");
    }
}
