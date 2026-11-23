// Whole-struct copies: a mat4 returned from a call and assigned on to list
// elements and copies through a temporary (swaps, a self-assignment) must
// keep their values at every optimization level, however the copies are
// forwarded or turned into vector moves.

struct Xf {
    vec3 pos;
    vec3 scl;
    f32 ang;

    @noinline
    fn localMatrix(view self) : mat4 {
        mat4.translate(self.pos) * mat4.rotateZ(self.ang.rad) * mat4.scale(self.scl)
    }
}

struct Mats {
    List<mat4> local;
    List<mat4> world;
}

@noinline
fn refresh(ref Mats ms, List<Xf> xs) {
    for i in 0..xs.len() {
        var local = ms.local[i];
        local = xs[i].localMatrix();
        ms.local[i] = local;
        ms.world[i] = local;
    }
}

@noinline
fn swapThrough(ref List<mat4> ms, int i, int j) {
    let t = ms[i];
    ms[i] = ms[j];
    ms[j] = t;
}

fn sum(view mat4 m) : f32 {
    var s = 0.0;
    for x in m.m { s += x; }
    s
}

fn main() {
    var ms = Mats { local: List<mat4>(), world: List<mat4>() };
    var List<Xf> xs = [];
    for i in 0..4 {
        ref ms.local.push(mat4.identity());
        ref ms.world.push(mat4.identity());
        ref xs.push(Xf { pos: vec3(f32(i), 2.0, 3.0), scl: vec3(2.0, 1.0, 0.5), ang: 0.0 });
    }
    refresh(ref ms, xs);
    print("refresh: {ms.world[3].m[12]} {ms.local[3].m[0]} {ms.local[2].m[5]} {sum(ms.world[1])}");

    swapThrough(ref ms.world, 0, 3);
    print("swap: {ms.world[0].m[12]} {ms.world[3].m[12]}");
    swapThrough(ref ms.world, 2, 2);
    print("self swap: {ms.world[2].m[12]}");
}
