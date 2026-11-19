fn main() {
    let w = 1600;
    let h = 1200;
    var count = 0;
    for py in 0..h {
        for px in 0..w {
            let cx = f64(px) / f64(w) * 3.5 - 2.5;
            let cy = f64(py) / f64(h) * 2.0 - 1.0;
            var zx = 0.0f64;
            var zy = 0.0f64;
            var k = 0;
            while k < 200 && zx * zx + zy * zy < 4.0 {
                let t = zx * zx - zy * zy + cx;
                zy = 2.0 * zx * zy + cy;
                zx = t;
                k += 1;
            }
            if k == 200 { count += 1; }
        }
    }
    print("{count}");
}
