fn a(int i, int j) : f64 { 1.0 / f64((i + j) * (i + j + 1) / 2 + i + 1) }

fn mulAv(view List<f64> v, ref List<f64> av) {
    let n = v.len;
    for i in 0..n {
        var f64 s = 0.0;
        for j in 0..n { s += a(i, j) * v[j]; }
        av[i] = s;
    }
}

fn mulAtv(view List<f64> v, ref List<f64> atv) {
    let n = v.len;
    for i in 0..n {
        var f64 s = 0.0;
        for j in 0..n { s += a(j, i) * v[j]; }
        atv[i] = s;
    }
}

fn mulAtAv(view List<f64> v, ref List<f64> out, ref List<f64> tmp) {
    mulAv(v, ref tmp);
    mulAtv(tmp, ref out);
}

fn main() {
    let n = 1500;
    var u = List<f64>.withCapacity(n);
    var v = List<f64>.withCapacity(n);
    var tmp = List<f64>.withCapacity(n);
    for i in 0..n {
        ref u.push(1.0);
        ref v.push(0.0);
        ref tmp.push(0.0);
    }
    for i in 0..10 {
        mulAtAv(u, ref v, ref tmp);
        mulAtAv(v, ref u, ref tmp);
    }
    var f64 vbv = 0.0;
    var f64 vv = 0.0;
    for i in 0..n {
        vbv += u[i] * v[i];
        vv += v[i] * v[i];
    }
    print("{(vbv / vv).sqrt():.9}");
}
