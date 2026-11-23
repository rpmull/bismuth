// Whole-struct copies and vectors passed through inlined helpers: a mat4
// returned from a call and assigned on to list elements, copies through a
// temporary (swaps, a self-assignment, a parent that is the element
// itself), f32x4 columns stored by a by-value helper and constant vectors
// in a loop must keep their values at every optimization level, however
// the copies are forwarded or turned into vector moves.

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

fn setCol(ref mat4 a, int c, f32x4 v) {
    unsafe { v.store(mem.cast<u8>(mem.offset(mem.cast<f32>(mem.addr(a.m)), c * 4))); }
}

fn col(view mat4 a, int c) : f32x4 {
    unsafe { f32x4.load(mem.cast<u8>(mem.offset(mem.cast<f32>(mem.addr(a.m)), c * 4))) }
}

fn mulInto(ref mat4 out, view mat4 a, view mat4 b) {
    let a0 = col(a, 0);
    let a1 = col(a, 1);
    let a2 = col(a, 2);
    let a3 = col(a, 3);
    for c in 0..4 {
        setCol(ref out, c, a0 * f32x4.splat(b.m[c * 4]) + a1 * f32x4.splat(b.m[c * 4 + 1]) + a2 * f32x4.splat(b.m[c * 4 + 2]) + a3 * f32x4.splat(b.m[c * 4 + 3]));
    }
}

@noinline
fn propagate(ref List<mat4> world, view List<mat4> local, view List<int> parent) {
    let flip = f32x4.new(-1.0, 2.0, -0.5, 1.0);
    for i in 0..world.len() {
        let pm = world[parent[i]];
        mulInto(ref world[i], pm, local[i]);
        setCol(ref world[i], 3, col(world[i], 3) * flip + f32x4.new(-0.0, -0.0, -0.0, 0.5));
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

    var List<mat4> world = [];
    var List<mat4> local = [];
    var List<int> parent = [];
    for i in 0..5 {
        ref world.push(mat4.scale(vec3(2.0, 2.0, 2.0)));
        ref local.push(mat4.translate(vec3(f32(i), 1.0, -1.0)));
        // element 0 is its own parent: read before it is written
        ref parent.push(if i == 0 { 0 } else { i - 1 });
    }
    propagate(ref world, local, parent);
    for i in 0..5 {
        let m = world[i];
        print("world[{i}]: {m.m[0]} {m.m[5]} {m.m[12]} {m.m[13]} {m.m[14]} {m.m[15]}");
    }
}
