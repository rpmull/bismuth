// Constant float conversions give what the same conversion gives at run
// time: u64 above 2^63, truncation toward zero, and rounding to f32.
const M = u64(18446744073709549568.0);
const G = f64(f32(0.1));
const N = i8(-128.9);
const H = u8(255.99);
fn idf(f64 x) : f64 { x }
fn main() {
    print("{M} {u64(idf(18446744073709549568.0))}");
    print("{G == f64(f32(idf(0.1)))} {N} {H} {int(-3.7)}");
}
