struct Particle {
    vec3 pos;
    vec3 vel;
}

fn rnd(ref u64 s) : f32 {
    s = s ^ (s << 13); s = s ^ (s >> 7); s = s ^ (s << 17);
    f32(int(s >> 40)) / 16777216.0
}

fn main() {
    let n = 4096;
    var u64 s = 88172645463325252;
    var ps = List<Particle>.withCapacity(n);
    for i in 0..n {
        let px = rnd(ref s) * 20.0 - 10.0;
        let py = rnd(ref s) * 20.0;
        let pz = rnd(ref s) * 20.0 - 10.0;
        let vx = rnd(ref s) * 10.0 - 5.0;
        let vy = rnd(ref s) * 10.0 - 5.0;
        let vz = rnd(ref s) * 10.0 - 5.0;
        ref ps.push(Particle { pos: vec3(px, py, pz), vel: vec3(vx, vy, vz) });
    }
    let gravity = vec3(0, -9.8, 0);
    let dt = 0.002;
    let damping = 0.9995;
    let bounce = 0.8;
    var bounces = 0;
    for step in 0..8000 {
        for p in ref ps {
            p.vel = (p.vel + gravity * dt) * damping;
            p.pos = p.pos + p.vel * dt;
            if p.pos.y < 0.0 {
                p.pos.y = -p.pos.y;
                p.vel.y = -p.vel.y * bounce;
                bounces += 1;
            }
        }
    }
    var f64 sx = 0.0;
    var f64 sy = 0.0;
    var f64 sz = 0.0;
    var f64 ke = 0.0;
    for p in ps {
        sx += f64(p.pos.x);
        sy += f64(p.pos.y);
        sz += f64(p.pos.z);
        ke += f64(p.vel.dot(p.vel));
    }
    print("{sx:.4} {sy:.4} {sz:.4} {ke:.4} {bounces}");
}
