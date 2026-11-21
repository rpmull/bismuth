fn main() {
    let n = 200;
    var a = List<f64>.withCapacity(n * n);
    var b = List<f64>.withCapacity(n * n);
    var c = List<f64>.withCapacity(n * n);
    for i in 0..n {
        for j in 0..n {
            ref a.push(f64((i * 31 + j * 17) % 101) / 101.0 - 0.5);
            ref b.push(f64((i * 13 + j * 29) % 97) / 97.0 - 0.5);
            ref c.push(0.0);
        }
    }
    var f64 sum = 0.0;
    for r in 0..50 {
        for i in 0..n * n { c[i] = 0.0; }
        for i in 0..n {
            for k in 0..n {
                let aik = a[i * n + k];
                for j in 0..n { c[i * n + j] += aik * b[k * n + j]; }
            }
        }
        for i in 0..n * n { sum += c[i]; }
        b[r * (n + 1)] += 1.0;
    }
    print("{sum:.6} {c[0]:.6} {c[n * n - 1]:.6}");
}
