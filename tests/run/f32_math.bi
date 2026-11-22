// f32 math through the C library's f32 functions (fmodf, sqrtf, sinf,
// atan2f, ...): natively, and in the IR interpreter, which once knew them
// only when running bic itself.
fn main() {
    let float a = 7.5;
    let float b = 2.0;
    print("{a % b} {(-a) % b} {a.sqrt()} {a.floor()} {a.ceil()} {a.round()} {(-a).abs()}");
    print("{sin(a.rad):.4} {cos(a.rad):.4} {a.pow(b)} {atan2(a, b)}");
    let f64 c = 7.5;
    print("{c % 2.0} {c.sqrt():.6}");
}
