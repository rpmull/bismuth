// f32.trunc and f64.trunc: round toward zero, staying a float.
fn main() {
    let List<f64> xs = [2.7, -2.7, 2.5, -2.5, 0.4, -0.4, 3.0, 1e15 + 0.5];
    for x in xs {
        let t = x.trunc();
        print("{x == t} {t == x.floor() || t == x.ceil()} {int(t)}");
    }
    let f64 huge = -1e300;
    print("{huge.trunc() == huge}");
    let f64 neg = -0.4;
    print("{neg.trunc() == 0.0} {neg.trunc().isNan()}");
    let f32 a = 9.99;
    let f32 b = -9.99;
    print("{a.trunc() == 9.0} {b.trunc() == -9.0} {int(a.trunc())} {int(b.trunc())}");
    let nan = f64(0.0) / f64(0.0);
    print("{nan.trunc().isNan()}");
}
