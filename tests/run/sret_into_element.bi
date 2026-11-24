// A struct returned by a call and assigned to a list element (or through a
// ref parameter) is written by the callee straight into the element when
// the callee only reads its arguments: the element's address is computed
// before the call, and when it overlaps what the callee reads (the element
// passed to the call itself) the result goes through a temporary as
// before. Every case must keep its values at every optimization level.

struct Xf {
    vec3 pos;
    vec3 scl;
    f32 ang;

    @noinline
    fn localMatrix(view self) : mat4 {
        mat4.translate(self.pos) * mat4.rotateZ(self.ang.rad) * mat4.scale(self.scl)
    }
}

struct Pair {
    int a;
    int b;
    int c;
    int d;
    int e;
}

// reads all of its argument, writing its result column by column
@noinline
fn scaled(view mat4 m, f32 k) : mat4 {
    var r = mat4.identity();
    for i in 0..16 { r.m[i] = m.m[15 - i] * k + m.m[i]; }
    r
}

// reads no memory
@noinline
fn diag(f32 x) : mat4 {
    var r = mat4.identity();
    r.m[0] = x;
    r.m[5] = x + 1.0;
    r.m[10] = x + 2.0;
    r
}

@noinline
fn swapped(view Pair p) : Pair { Pair { a: p.e, b: p.d, c: p.c, d: p.b, e: p.a } }

struct Mats {
    List<mat4> local;
}

@noinline
fn refresh(ref Mats ms, view List<Xf> xs) {
    for i in 0..xs.len() {
        ms.local[i] = xs[i].localMatrix();
    }
}

@noinline
fn scaleAll(ref List<mat4> ms, int from) {
    for i in from..ms.len() {
        ms[i] = scaled(ms[i], 2.0);
    }
}

@noinline
fn scaleNext(ref List<mat4> ms) {
    for i in 0..ms.len() - 1 {
        ms[i + 1] = scaled(ms[i], 0.5);
    }
}

@noinline
fn diagAll(ref List<mat4> ms) {
    for i in 0..ms.len() {
        ms[i] = diag(f32(i));
    }
}

@noinline
fn swapEach(ref List<Pair> ps) {
    for i in 0..ps.len() {
        ps[i] = swapped(ps[i]);
    }
    ps[0] = swapped(ps[ps.len() - 1]);
}

@noinline
fn into(ref mat4 out, view Xf x) { out = x.localMatrix(); }

fn sum(view mat4 m) : f32 {
    var s = 0.0;
    for x in m.m { s += x; }
    s
}

fn main() {
    var ms = Mats { local: List<mat4>() };
    var List<Xf> xs = [];
    for i in 0..4 {
        ref ms.local.push(mat4.identity());
        ref xs.push(Xf { pos: vec3(f32(i), 1.0, 2.0), scl: vec3(1.0, 2.0, f32(i + 1)), ang: 0.25 * f32(i) });
    }
    refresh(ref ms, xs);
    for m in ms.local { print("{sum(m):.3} {m.m[12]:.1} {m.m[0]:.3}"); }
    scaleAll(ref ms.local, 1);
    for m in ms.local { print("{sum(m):.3}"); }
    scaleNext(ref ms.local);
    for m in ms.local { print("{sum(m):.3}"); }
    diagAll(ref ms.local);
    for m in ms.local { print("{sum(m):.1}"); }
    var List<Pair> ps = [];
    for i in 0..3 { ref ps.push(Pair { a: i, b: i * 10, c: i * 100, d: i * 1000, e: i * 10000 }); }
    swapEach(ref ps);
    print("{ps}");
    var one = mat4.identity();
    into(ref one, xs[3]);
    print("{sum(one):.3}");
    into(ref ms.local[2], xs[1]);
    print("{sum(ms.local[2]):.3}");
}
