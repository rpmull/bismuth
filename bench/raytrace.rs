#[derive(Clone, Copy)]
struct V3 { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy)]
struct Sphere { center: V3, radius: f32, color: V3, refl: f32 }
#[derive(Clone, Copy)]
struct Hit { t: f32, idx: i64 } // idx: a sphere, -2 the floor plane, -1 nothing
fn v3(x: f32, y: f32, z: f32) -> V3 { V3 { x, y, z } }
fn add(a: V3, b: V3) -> V3 { v3(a.x + b.x, a.y + b.y, a.z + b.z) }
fn sub(a: V3, b: V3) -> V3 { v3(a.x - b.x, a.y - b.y, a.z - b.z) }
fn mul(a: V3, s: f32) -> V3 { v3(a.x * s, a.y * s, a.z * s) }
fn dvs(a: V3, s: f32) -> V3 { v3(a.x / s, a.y / s, a.z / s) }
fn dot(a: V3, b: V3) -> f32 { a.x * b.x + a.y * b.y + a.z * b.z }
fn normalized(a: V3) -> V3 { let l = dot(a, a).sqrt(); if l > 0.0 { dvs(a, l) } else { a } }
fn sphere_t(s: &Sphere, o: V3, d: V3) -> f32 {
    let oc = sub(o, s.center);
    let b = dot(oc, d);
    let c = dot(oc, oc) - s.radius * s.radius;
    let disc = b * b - c;
    if disc < 0.0 { return -1.0; }
    let sq = disc.sqrt();
    let mut t = -b - sq;
    if t < 0.001 { t = -b + sq; }
    t
}
fn nearest(ss: &[Sphere], o: V3, d: V3) -> Hit {
    let mut h = Hit { t: 1.0e30, idx: -1 };
    if d.y < 0.0 {
        let t = -o.y / d.y;
        if t > 0.001 { h = Hit { t, idx: -2 }; }
    }
    for (i, s) in ss.iter().enumerate() {
        let t = sphere_t(s, o, d);
        if t > 0.001 && t < h.t { h = Hit { t, idx: i as i64 }; }
    }
    h
}
fn occluded(ss: &[Sphere], o: V3, d: V3) -> bool {
    for s in ss {
        if sphere_t(s, o, d) > 0.001 { return true; }
    }
    false
}
fn clamp01(x: f32) -> f32 { if x < 0.0 { 0.0 } else if x > 1.0 { 1.0 } else { x } }
fn trace(ss: &[Sphere], light: V3, o0: V3, d0: V3) -> V3 {
    let (mut o, mut d) = (o0, d0);
    let mut col = v3(0.0, 0.0, 0.0);
    let mut weight = 1.0f32;
    for _ in 0..4 {
        let h = nearest(ss, o, d);
        if h.idx == -1 {
            let sky = mul(v3(0.5, 0.7, 1.0), d.y * 0.5 + 0.5);
            col = add(col, mul(sky, weight));
            break;
        }
        let p = add(o, mul(d, h.t));
        let mut nrm = v3(0.0, 1.0, 0.0);
        let mut color = v3(0.8, 0.8, 0.8);
        let mut refl = 0.3f32;
        if h.idx == -2 {
            let cx = p.x.floor() as i64;
            let cz = p.z.floor() as i64;
            if ((cx + cz) & 1) != 0 { color = v3(0.2, 0.2, 0.2); }
        } else {
            let s = ss[h.idx as usize];
            nrm = dvs(sub(p, s.center), s.radius);
            color = s.color;
            refl = s.refl;
        }
        let q = add(p, mul(nrm, 0.001));
        let mut lambert = dot(nrm, light);
        if lambert < 0.0 { lambert = 0.0; }
        if lambert > 0.0 && occluded(ss, q, light) { lambert = 0.0; }
        let shade = mul(color, 0.1 + 0.9 * lambert);
        col = add(col, mul(shade, weight * (1.0 - refl)));
        weight = weight * refl;
        if weight < 0.01 { break; }
        d = normalized(sub(d, mul(nrm, 2.0 * dot(d, nrm))));
        o = q;
    }
    col
}
fn main() {
    let (w, h) = (384, 384);
    let mut ss = Vec::new();
    for gz in 0..3 {
        for gx in 0..3 {
            let k = gz * 3 + gx;
            let c = v3(0.3 + 0.2 * gx as f32, 0.3 + 0.2 * gz as f32, 0.9 - 0.15 * (k % 4) as f32);
            ss.push(Sphere { center: v3(gx as f32 * 2.0 - 2.0, 0.5, -4.0 - gz as f32 * 2.5), radius: 0.5, color: c, refl: 0.1 * (k % 3) as f32 });
        }
    }
    ss.push(Sphere { center: v3(0.0, 1.5, -12.0), radius: 1.5, color: v3(0.9, 0.9, 0.9), refl: 0.8 });
    ss.push(Sphere { center: v3(-3.5, 1.0, -9.0), radius: 1.0, color: v3(0.9, 0.3, 0.2), refl: 0.4 });
    let light = normalized(v3(1.0, 2.0, 1.0));
    let eye = v3(0.0, 1.5, 2.0);
    let mut hash: u64 = 0;
    let mut total: i64 = 0;
    for py in 0..h {
        for px in 0..w {
            let mut sum = v3(0.0, 0.0, 0.0);
            for sy in 0..2 {
                for sx in 0..2 {
                    let u = (px as f32 + (sx as f32 + 0.5) * 0.5) / w as f32 * 2.0 - 1.0;
                    let v = 1.0 - (py as f32 + (sy as f32 + 0.5) * 0.5) / h as f32 * 2.0;
                    let d = normalized(v3(u, v - 0.2, -1.5));
                    sum = add(sum, trace(&ss, light, eye, d));
                }
            }
            let c = mul(sum, 0.25);
            let r = (clamp01(c.x) * 255.0 + 0.5) as i64;
            let g = (clamp01(c.y) * 255.0 + 0.5) as i64;
            let b = (clamp01(c.z) * 255.0 + 0.5) as i64;
            hash = hash.wrapping_mul(31).wrapping_add(r as u64);
            hash = hash.wrapping_mul(31).wrapping_add(g as u64);
            hash = hash.wrapping_mul(31).wrapping_add(b as u64);
            total += r + g + b;
        }
    }
    println!("{} {}", total, hash);
}
