#[derive(Clone, Copy)]
struct V3 { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy)]
struct Particle { pos: V3, vel: V3 }
fn add(a: V3, b: V3) -> V3 { V3 { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z } }
fn scale(a: V3, s: f32) -> V3 { V3 { x: a.x * s, y: a.y * s, z: a.z * s } }
fn dot(a: V3, b: V3) -> f32 { a.x * b.x + a.y * b.y + a.z * b.z }
fn rnd(s: &mut u64) -> f32 {
    *s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17;
    (*s >> 40) as i64 as f32 / 16777216.0
}
fn main() {
    let n = 4096;
    let mut s: u64 = 88172645463325252;
    let mut ps = Vec::with_capacity(n);
    for _ in 0..n {
        let px = rnd(&mut s) * 20.0 - 10.0;
        let py = rnd(&mut s) * 20.0;
        let pz = rnd(&mut s) * 20.0 - 10.0;
        let vx = rnd(&mut s) * 10.0 - 5.0;
        let vy = rnd(&mut s) * 10.0 - 5.0;
        let vz = rnd(&mut s) * 10.0 - 5.0;
        ps.push(Particle { pos: V3 { x: px, y: py, z: pz }, vel: V3 { x: vx, y: vy, z: vz } });
    }
    let gravity = V3 { x: 0.0, y: -9.8, z: 0.0 };
    let (dt, damping, bounce) = (0.002f32, 0.9995f32, 0.8f32);
    let mut bounces = 0i64;
    for _ in 0..8000 {
        for p in ps.iter_mut() {
            p.vel = scale(add(p.vel, scale(gravity, dt)), damping);
            p.pos = add(p.pos, scale(p.vel, dt));
            if p.pos.y < 0.0 {
                p.pos.y = -p.pos.y;
                p.vel.y = -p.vel.y * bounce;
                bounces += 1;
            }
        }
    }
    let (mut sx, mut sy, mut sz, mut ke) = (0.0f64, 0.0f64, 0.0f64, 0.0f64);
    for p in ps.iter() {
        sx += p.pos.x as f64;
        sy += p.pos.y as f64;
        sz += p.pos.z as f64;
        ke += dot(p.vel, p.vel) as f64;
    }
    println!("{:.4} {:.4} {:.4} {:.4} {}", sx, sy, sz, ke, bounces);
}
