// "{x}" for floats: the fewest digits that read back as the same value,
// in fixed form for exponents -5 to 16 and in exponent form outside, at
// the edges: zeros, infinities, NaN, subnormals, the extremes, powers of
// ten and of two and their neighbours, integers near 2^53 and 10^17, the
// same for f32, and f32s exactly halfway between two shortest forms.

fn bump(f64 x, int d) : f64 { core.bitcast<f64>(u64.wrap(int(core.bitcast<u64>(x)) + d)) }

fn bump32(f32 x, int d) : f32 { core.bitcast<f32>(u32.wrap(int(core.bitcast<u32>(x)) + d)) }

fn main() {
    let f64 zero = 0.0;
    let List<f64> xs = [
        0.0, -0.0, 1.0 / zero, -1.0 / zero, zero / zero,
        5e-324, 1e-323, 2.2250738585072009e-308, 2.2250738585072014e-308, 4.9406564584124654e-320,
        1.7976931348623157e308, -1.7976931348623157e308, 8.98846567431158e307,
        0.1, 0.2, 0.3, 1.0 / 3.0, 2.0 / 3.0, 3.141592653589793, 2.718281828459045, 1e23, 5e-310,
        0.00001, 0.000012345, 0.000001, 123456.789, 1e15, 1e16, 9.999999999999999e16, 1e17, 1.5e17,
        9007199254740991.0, 9007199254740992.0, 9007199254740994.0, 98765432109876544.0, 123456789012345680.0,
    ];
    for x in xs { print("{x} {-x} {x:?}"); }
    // powers of ten with their neighbours
    var line = StrBuf.new();
    for e in -25..=25 {
        let p = "1e{e}".parseFloat().or(0.0);
        ref line.write("{bump(p, -1)} {p} {bump(p, 1)}\n");
    }
    printRaw(ref line.take());
    // powers of two (whose rounding interval is narrower below) with theirs
    var f64 x = 1.0;
    for i in 0..30 { x = x / 1024.0; }
    for i in 0..70 {
        ref line.write("{bump(x, -1)} {x} {bump(x, 1)}\n");
        x = x * f64(1099511627776.0);   // 2^40
    }
    printRaw(ref line.take());
    let List<f32> fs = [0.0, -0.0, 1e-45, 1.1754942e-38, 1.17549435e-38, 3.4028235e38, 0.1, 0.3, 16777216.0, 16777218.0, 33554436.0, 1e10, 1.0 / 3.0, 3.1415927];
    for f in fs { print("{f} {-f} {f:?}"); }
    // exactly halfway between two shortest forms: the C library's printf
    // rounds these to even with glibc and macOS, away from zero on Windows
    let List<f32> ties = [6180.78125, 1341.90625, 42810.5625, 0.0001220703125];
    for f in ties { print("{f} {-f}"); }
    var f = 1.0;
    for i in 0..13 { f = f / 1024.0; }
    for i in 0..26 {
        ref line.write("{bump32(f, -1)} {f} {bump32(f, 1)}\n");
        f = f * 32.0;
    }
    for e in -12..=12 {
        let p = f32("1e{e}".parseFloat().or(0.0));
        ref line.write("{bump32(p, -1)} {p} {bump32(p, 1)}\n");
    }
    printRaw(ref line.take());
}
