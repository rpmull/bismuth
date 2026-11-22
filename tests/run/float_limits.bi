// f32 and f64 max and min (the most negative finite value) are constants;
// the checker accepted them but lowering had no value and crashed.
fn main() {
    let a = f32.max;
    let f32 half = f32.max / 2.0;
    print("{a} {f32.min} {half}");
    print("{f64.max} {f64.min} {f64.max > 1e308} {-f64.max == f64.min}");
    print("{f32.max:e}");
}
