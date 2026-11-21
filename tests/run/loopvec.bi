// Loops the loop vectorizer turns into packed SIMD code (two f64 or four
// f32 per instruction) and loops it must leave scalar: the results must be
// the same bits at every optimization level, for every length, odd ones
// included, and when a list is read and written in place or at an offset.

fn saxpy(f64 a, view List<f64> x, ref List<f64> y) {
    for i in 0..x.len() { y[i] += a * x[i]; }
}

fn saxpy32(f32 a, view List<f32> x, ref List<f32> y) {
    for i in 0..x.len() { y[i] = a * x[i] + y[i]; }
}

fn scale(ref List<f64> v, f64 s) {
    for i in 0..v.len() { v[i] = v[i] * s; }
}

fn scale32(ref List<f32> v, f32 s) {
    for i in 0..v.len() { v[i] = -(v[i] * s); }
}

fn combine(view List<f64> a, view List<f64> b, ref List<f64> c) {
    for i in 0..c.len() { c[i] = core.fsqrt(core.fabs(a[i] - b[i])) / (a[i] * a[i] + 2.0); }
}

// a[i+1] depends on a[i] written the iteration before: a recurrence
fn shiftUp(ref List<f64> a) {
    for i in 0..a.len() - 1 { a[i + 1] = a[i] * 0.5 + 1.0; }
}

// reads ahead of what it writes
fn shiftDown(ref List<f64> a) {
    for i in 0..a.len() - 1 { a[i] = a[i + 1] * 0.5 - a[i]; }
}

// an offset known only at run time: k = 1 overlaps, larger ones do not
fn offset(ref List<f64> a, int k) {
    for i in 0..a.len() - k { a[i + k] = a[i] + a[i + k] * 0.25; }
}

fn fill32(ref List<f32> a, int lo, int hi, f32 v) {
    for i in lo..=hi { a[i] = v; }
}

// a reduction stays scalar (no reassociation)
fn total(view List<f64> a) : f64 {
    var f64 s = 0.0;
    for i in 0..a.len() { s += a[i]; }
    s
}

fn total32(view List<f32> a) : f64 {
    var f64 s = 0.0;
    for i in 0..a.len() { s += f64(a[i]); }
    s
}

fn matmul(int n, view List<f64> a, view List<f64> b, ref List<f64> c) {
    for i in 0..n {
        for k in 0..n {
            let aik = a[i * n + k];
            for j in 0..n { c[i * n + j] += aik * b[k * n + j]; }
        }
    }
}

fn values(int n, int seed) : List<f64> {
    var v = List<f64>.withCapacity(n);
    for i in 0..n { ref v.push(f64((i * 7 + seed) % 11) / 4.0 - 1.0); }
    v
}

fn values32(int n, int seed) : List<f32> {
    var v = List<f32>.withCapacity(n);
    for i in 0..n { ref v.push(f32((i * 5 + seed) % 13) / 8.0 - 0.75); }
    v
}

fn main() {
    for n in [0, 1, 2, 3, 4, 5, 7, 8, 9, 17, 33] {
        let x = values(n, 1);
        var y = values(n, 4);
        saxpy(1.5, x, ref y);
        var z = values(n, 2);
        saxpy(0.5, z.clone(), ref z);
        scale(ref y, -0.75);
        var c = values(n, 0);
        combine(x, y, ref c);
        let x32 = values32(n, 3);
        var y32 = values32(n, 6);
        saxpy32(1.25, x32, ref y32);
        scale32(ref y32, 0.5);
        var up = values(n + 1, 5);
        shiftUp(ref up);
        var down = values(n + 1, 6);
        shiftDown(ref down);
        var o1 = values(n + 1, 7);
        offset(ref o1, 1);
        var o5 = values(n + 5, 8);
        offset(ref o5, 5);
        var f = values32(n + 2, 9);
        fill32(ref f, 1, n, 2.5);
        print("n={n}: {total(y)} {total(z)} {total(c)} {total32(y32)} {total(up)} {total(down)} {total(o1)} {total(o5)} {total32(f)}");
        if n > 0 { print("  {y[n - 1]} {c[0]} {y32[n - 1]} {up[n]} {down[0]} {o1[n]} {o5[n + 4]} {f[n]}"); }
    }
    let m = 13;
    let a = values(m * m, 3);
    let b = values(m * m, 5);
    var c = values(m * m, 0);
    matmul(m, a, b, ref c);
    print("matmul: {total(c)} {c[0]} {c[m * m - 1]}");
}
