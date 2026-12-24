// The web backend folds a value used once into its user's expression: a
// load must not move past a call that writes what it reads, nor the call
// past the load, whatever hides them (another folded operand, an
// expression around the call, a select's condition).
import std.os;

@noinline
fn bump(*int p) : int unsafe {
    p[0] = p[0] + 100;
    1
}

@noinline
fn bigger(*int p) : bool unsafe {
    p[0] = p[0] + 100;
    p[0] > 5
}

@noinline
fn loadAfter(*int p) : int unsafe {
    let c = bump(p);
    let x = p[0];
    x - c
}

@noinline
fn loadBefore(*int p) : int unsafe {
    let x = p[0];
    let c = bump(p) + 1;
    x * (c ^ (c << 3))
}

@noinline
fn choice(*int p, int y) : int unsafe {
    let c = bigger(p);
    let x = p[0];
    c ? x : y
}

@noinline
fn choiceVec(*u8 p, u32x4 y, *u8 q) unsafe {
    let c = bigger(mem.cast<int>(p));
    let x = u32x4.load(p);
    (c ? x : y).store(q);
}

fn main() unsafe {
    let p = mem.allocZeroed<int>(2);
    let q = mem.allocZeroed<int>(2);
    p[0] = os.args().len();
    print("{loadAfter(p)} {loadBefore(p)} {choice(p, 7)}");
    choiceVec(mem.cast<u8>(p), u32x4.splat(9), mem.cast<u8>(q));
    print("{q[0]} {p[0]}");
    mem.free(p);
    mem.free(q);
}
