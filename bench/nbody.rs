#[derive(Clone, Copy)]
struct V3 { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy)]
struct Body { pos: V3, vel: V3, mass: f32 }
fn dot(a: V3, b: V3) -> f32 { a.x * b.x + a.y * b.y + a.z * b.z }
fn sub(a: V3, b: V3) -> V3 { V3 { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z } }
fn energy(bs: &[Body]) -> f32 {
    let mut e = 0.0f32;
    for i in 0..bs.len() {
        e += 0.5 * bs[i].mass * dot(bs[i].vel, bs[i].vel);
        for j in i + 1..bs.len() { let d = sub(bs[i].pos, bs[j].pos); e -= bs[i].mass * bs[j].mass / dot(d, d).sqrt(); }
    }
    e
}
fn step(bs: &mut Vec<Body>, dt: f32) {
    let n = bs.len();
    for i in 0..n {
        for j in i + 1..n {
            let d = sub(bs[i].pos, bs[j].pos);
            let d2 = dot(d, d);
            let mag = dt / (d2 * d2.sqrt());
            let (mi, mj) = (bs[i].mass, bs[j].mass);
            bs[i].vel.x -= d.x * (mj * mag); bs[i].vel.y -= d.y * (mj * mag); bs[i].vel.z -= d.z * (mj * mag);
            bs[j].vel.x += d.x * (mi * mag); bs[j].vel.y += d.y * (mi * mag); bs[j].vel.z += d.z * (mi * mag);
        }
    }
    for b in bs.iter_mut() { b.pos.x += b.vel.x * dt; b.pos.y += b.vel.y * dt; b.pos.z += b.vel.z * dt; }
}
fn main() {
    let mut bs = Vec::new();
    for k in 0..5 {
        let f = k as f32;
        bs.push(Body { pos: V3 { x: f, y: f * 0.5, z: -f }, vel: V3 { x: 0.01 * f, y: 0.0, z: 0.02 }, mass: 1.0 + f * 0.1 });
    }
    println!("{:.6}", energy(&bs));
    for _ in 0..5000000 { step(&mut bs, 0.001); }
    println!("{:.6}", energy(&bs));
}
