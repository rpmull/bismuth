struct Sphere {
    vec3 center;
    f32  radius;
    vec3 color;
    f32  refl;
}

struct Hit {
    f32 t;
    int idx;   // a sphere, -2 the floor plane, -1 nothing
}

fn sphereT(view Sphere s, vec3 o, vec3 d) : f32 {
    let oc = o - s.center;
    let b = oc.dot(d);
    let c = oc.dot(oc) - s.radius * s.radius;
    let disc = b * b - c;
    if disc < 0.0 { return -1.0; }
    let sq = core.fsqrt(disc);
    var t = -b - sq;
    if t < 0.001 { t = -b + sq; }
    t
}

fn nearest(view List<Sphere> ss, vec3 o, vec3 d) : Hit {
    var h = Hit { t: 1.0e30, idx: -1 };
    if d.y < 0.0 {
        let t = -o.y / d.y;
        if t > 0.001 { h = Hit { t: t, idx: -2 }; }
    }
    for i, s in ss {
        let t = sphereT(s, o, d);
        if t > 0.001 && t < h.t { h = Hit { t: t, idx: i }; }
    }
    h
}

fn occluded(view List<Sphere> ss, vec3 o, vec3 d) : bool {
    for s in ss {
        if sphereT(s, o, d) > 0.001 { return true; }
    }
    false
}

fn clamp01(f32 x) : f32 { x < 0.0 ? 0.0 : (x > 1.0 ? 1.0 : x) }

fn trace(view List<Sphere> ss, vec3 light, vec3 o0, vec3 d0) : vec3 {
    var o = o0;
    var d = d0;
    var col = vec3(0, 0, 0);
    var weight = 1.0;
    for bounce in 0..4 {
        let h = nearest(ss, o, d);
        if h.idx == -1 {
            let sky = vec3(0.5, 0.7, 1.0) * (d.y * 0.5 + 0.5);
            col = col + sky * weight;
            break;
        }
        let p = o + d * h.t;
        var nrm = vec3(0, 1, 0);
        var color = vec3(0.8, 0.8, 0.8);
        var refl = 0.3;
        if h.idx == -2 {
            let cx = int(p.x.floor());
            let cz = int(p.z.floor());
            if ((cx + cz) & 1) != 0 { color = vec3(0.2, 0.2, 0.2); }
        } else {
            let s = ss[h.idx];
            nrm = (p - s.center) / s.radius;
            color = s.color;
            refl = s.refl;
        }
        let q = p + nrm * 0.001;
        var lambert = nrm.dot(light);
        if lambert < 0.0 { lambert = 0.0; }
        if lambert > 0.0 && occluded(ss, q, light) { lambert = 0.0; }
        let shade = color * (0.1 + 0.9 * lambert);
        col = col + shade * (weight * (1.0 - refl));
        weight = weight * refl;
        if weight < 0.01 { break; }
        d = (d - nrm * (2.0 * d.dot(nrm))).normalized;
        o = q;
    }
    col
}

fn main() {
    let w = 384;
    let h = 384;
    var ss = List<Sphere>();
    for gz in 0..3 {
        for gx in 0..3 {
            let k = gz * 3 + gx;
            let c = vec3(0.3 + 0.2 * f32(gx), 0.3 + 0.2 * f32(gz), 0.9 - 0.15 * f32(k % 4));
            ref ss.push(Sphere { center: vec3(f32(gx) * 2.0 - 2.0, 0.5, -4.0 - f32(gz) * 2.5), radius: 0.5, color: c, refl: 0.1 * f32(k % 3) });
        }
    }
    ref ss.push(Sphere { center: vec3(0.0, 1.5, -12.0), radius: 1.5, color: vec3(0.9, 0.9, 0.9), refl: 0.8 });
    ref ss.push(Sphere { center: vec3(-3.5, 1.0, -9.0), radius: 1.0, color: vec3(0.9, 0.3, 0.2), refl: 0.4 });
    let light = vec3(1.0, 2.0, 1.0).normalized;
    let eye = vec3(0.0, 1.5, 2.0);
    var u64 hash = 0;
    var total = 0;
    for py in 0..h {
        for px in 0..w {
            var sum = vec3(0, 0, 0);
            for sy in 0..2 {
                for sx in 0..2 {
                    let u = (f32(px) + (f32(sx) + 0.5) * 0.5) / f32(w) * 2.0 - 1.0;
                    let v = 1.0 - (f32(py) + (f32(sy) + 0.5) * 0.5) / f32(h) * 2.0;
                    let d = vec3(u, v - 0.2, -1.5).normalized;
                    sum = sum + trace(ss, light, eye, d);
                }
            }
            let c = sum * 0.25;
            let r = int(clamp01(c.x) * 255.0 + 0.5);
            let g = int(clamp01(c.y) * 255.0 + 0.5);
            let b = int(clamp01(c.z) * 255.0 + 0.5);
            hash = hash * 31 + u64.wrap(r);
            hash = hash * 31 + u64.wrap(g);
            hash = hash * 31 + u64.wrap(b);
            total += r + g + b;
        }
    }
    print("{total} {hash}");
}
