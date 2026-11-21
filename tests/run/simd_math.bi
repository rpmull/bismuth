// Float math the SLP vectorizer packs into SIMD vectors (vec2, the xy of
// vec3, vec4, mat4 * vec4, f64 pairs, dot products) and patterns it must
// leave alone (stores that may alias the loads). Every result is printed
// with its exact bits: the vectors compute exactly what the scalars did.

struct Particle {
    vec3 pos;
    vec3 vel;
    f32 mass;
}

struct Pair {
    f64 a;
    f64 b;
}

fn bits32(f32 x) : str { "{core.bitcast<u32>(x):x}" }
fn bits64(f64 x) : str { "{core.bitcast<u64>(x):x}" }

@noinline
fn integrate(ref List<Particle> ps, f32 dt) {
    let n = ps.len;
    for i in 0..n {
        var j = i + 1;
        while j < n {
            let d = ps[i].pos - ps[j].pos;
            let d2 = d.dot(d) + 0.01;
            let mag = dt / (d2 * core.fsqrt(d2));
            let mi = ps[i].mass;
            let mj = ps[j].mass;
            ps[i].vel -= d * (mj * mag);
            ps[j].vel += d * (mi * mag);
            j += 1;
        }
    }
    for p in ref ps { p.pos += p.vel * dt; }
}

@noinline
fn blend(ref List<vec4> out, view List<vec4> a, view List<vec4> b, f32 t) {
    for i in 0..out.len {
        let x = a[i];
        let y = b[i];
        out[i] = vec4 { x: x.x + (y.x - x.x) * t, y: x.y + (y.y - x.y) * t, z: x.z + (y.z - x.z) * t, w: x.w + (y.w - x.w) * t };
    }
}

@noinline
fn transform(ref List<vec4> vs, view mat4 m) {
    for i in 0..vs.len { vs[i] = m * vs[i]; }
}

@noinline
fn scale2(ref List<vec2> vs, vec2 s, vec2 o) {
    for i in 0..vs.len {
        let v = vs[i];
        vs[i] = vec2 { x: v.x * s.x - o.x, y: v.y * s.y - o.y };
    }
}

@noinline
fn pairs(ref List<Pair> ps, f64 k) : f64 {
    var acc = 0.0f64;
    for i in 0..ps.len {
        let p = ps[i];
        let q = Pair { a: core.fsqrt(p.a * p.a + k) / k, b: core.fsqrt(p.b * p.b + k) / k };
        ps[i] = q;
        acc += q.a * q.b;
    }
    acc
}

@noinline
fn minmax(ref List<vec4> vs, vec4 lo, vec4 hi) {
    for i in 0..vs.len {
        let v = vs[i];
        vs[i] = v.max(lo).min(hi) * 2.0 - v;
    }
}

@noinline
fn negabs(ref List<vec2> vs) {
    for i in 0..vs.len {
        let v = vs[i];
        vs[i] = vec2 { x: -core.fabs(v.x), y: -core.fabs(v.y) };
    }
}

// shifted copies overlap their source: the stores may alias the loads
@noinline
fn shift(ref List<f32> xs, int from, int to, f32 s) {
    var i = 0;
    while i + 1 < xs.len - from && i + 1 < xs.len - to {
        xs[to + i] = xs[from + i] * s;
        xs[to + i + 1] = xs[from + i + 1] * s;
        i += 2;
    }
}

fn main() {
    var ps = List<Particle>();
    for k in 0..6 {
        let f = f32(k);
        ref ps.push(Particle { pos: vec3(f, f * 0.5 - 1.0, -f * 0.25), vel: vec3(0.01 * f, -0.02, 0.03 * f), mass: 1.0 + f * 0.125 });
    }
    for s in 0..200 { integrate(ref ps, 0.01); }
    for p in ps { print("p {bits32(p.pos.x)} {bits32(p.pos.y)} {bits32(p.pos.z)} {bits32(p.vel.x)} {bits32(p.vel.y)} {bits32(p.vel.z)}"); }

    var a = List<vec4>();
    var b = List<vec4>();
    var o = List<vec4>();
    for k in 0..5 {
        let f = f32(k);
        ref a.push(vec4(f, f * 2.0, -f, 0.5));
        ref b.push(vec4(1.0 / (f + 1.0), f * f, 3.0, -f));
        ref o.push(vec4(0.0));
    }
    blend(ref o, a, b, 0.3);
    for v in o { print("blend {bits32(v.x)} {bits32(v.y)} {bits32(v.z)} {bits32(v.w)}"); }
    let m = mat4.translate(vec3(1.0, -2.0, 0.5)) * mat4.rotateZ(30.deg) * mat4.scale(vec3(2.0, 0.5, 1.5));
    transform(ref o, m);
    for v in o { print("xf {bits32(v.x)} {bits32(v.y)} {bits32(v.z)} {bits32(v.w)}"); }
    minmax(ref o, vec4(-0.5), vec4(0.75));
    for v in o { print("mm {bits32(v.x)} {bits32(v.y)} {bits32(v.z)} {bits32(v.w)}"); }

    var v2 = List<vec2>();
    for k in 0..7 { ref v2.push(vec2(f32(k) * 0.7 - 2.0, 1.0 - f32(k) * 0.3)); }
    scale2(ref v2, vec2(1.5, -0.25), vec2(0.1, 0.2));
    negabs(ref v2);
    for v in v2 { print("v2 {bits32(v.x)} {bits32(v.y)}"); }

    var pr = List<Pair>();
    for k in 0..4 { ref pr.push(Pair { a: f64(k) * 1.1, b: 2.0 - f64(k) * 0.4 }); }
    let acc = pairs(ref pr, 0.75);
    for p in pr { print("pair {bits64(p.a)} {bits64(p.b)}"); }
    print("acc {bits64(acc)}");

    var xs = List<f32>();
    for k in 0..12 { ref xs.push(f32(k) + 0.5); }
    shift(ref xs, 0, 1, 2.0);
    shift(ref xs, 3, 2, 0.5);
    var sb = StrBuf.new();
    for x in xs { ref sb.write(" {bits32(x)}"); }
    print("shift{sb.str()}");
}
