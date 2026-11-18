struct Body {
    vec3 pos;
    vec3 vel;
    f32  mass;
}

fn energy(view List<Body> bs) : f32 -> {
    var e = 0.0;
    for i, b in bs {
        e += 0.5 * b.mass * b.vel.dot(b.vel);
        var j = i + 1;
        while j < bs.len {
            let d = b.pos - bs[j].pos;
            e -= b.mass * bs[j].mass / d.length;
            j += 1;
        }
    }
    e
}

fn step(ref List<Body> bs, f32 dt) -> {
    let n = bs.len;
    for i in 0..n {
        var j = i + 1;
        while j < n {
            let d = bs[i].pos - bs[j].pos;
            let d2 = d.dot(d);
            let mag = dt / (d2 * core.fsqrt(d2));
            let mi = bs[i].mass;
            let mj = bs[j].mass;
            bs[i].vel -= d * (mj * mag);
            bs[j].vel += d * (mi * mag);
            j += 1;
        }
    }
    for b in ref bs { b.pos += b.vel * dt; }
}

fn main() -> {
    var bs = List<Body>();
    for k in 0..5 {
        let f = f32(k);
        ref bs.push(Body { pos: vec3(f, f * 0.5, -f), vel: vec3(0.01 * f, 0, 0.02), mass: 1.0 + f * 0.1 });
    }
    print("{energy(bs):.6}");
    for s in 0..5000000 { step(ref bs, 0.001); }
    print("{energy(bs):.6}");
}
