// A float literal that its type cannot hold is an error, as an integer
// literal is: it would silently be infinity or zero.
// error: 1e40 does not fit in f32
// error: 1e39 does not fit in f32
// error: 1e-50 is too small for f32
// error: 4e38f32 does not fit in f32
fn main() {
    let f32 a = 1e40;
    let b = 1e39;
    let f32 c = 1e-50;
    let d = 4e38f32;
    let f64 ok1 = 1e40;
    let ok2 = f64(1e300);
    let f32 ok3 = 3.4028234e38;
    print("{a} {b} {c} {d} {ok1} {ok2} {ok3}");
}
