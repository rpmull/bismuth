fn main() {
    let n = 200;
    let mut a = Vec::with_capacity(n * n);
    let mut b = Vec::with_capacity(n * n);
    let mut c = vec![0.0f64; n * n];
    for i in 0..n {
        for j in 0..n {
            a.push(((i * 31 + j * 17) % 101) as f64 / 101.0 - 0.5);
            b.push(((i * 13 + j * 29) % 97) as f64 / 97.0 - 0.5);
        }
    }
    let mut sum = 0.0f64;
    for r in 0..50 {
        for x in c.iter_mut() { *x = 0.0; }
        for i in 0..n {
            for k in 0..n {
                let aik = a[i * n + k];
                for j in 0..n { c[i * n + j] += aik * b[k * n + j]; }
            }
        }
        for i in 0..n * n { sum += c[i]; }
        b[r * (n + 1)] += 1.0;
    }
    println!("{:.6} {:.6} {:.6}", sum, c[0], c[n * n - 1]);
}
