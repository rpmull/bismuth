// a local moved out at its last use has no drop where the move dominates
// it (#507), and keeps it where a path skips the move: each case must free
// exactly what it allocated
@allocator
struct Counting {
    fn alloc(int size) : *u8 unsafe { core.atomicAdd(live(), 1); cMalloc(size) }
    fn allocZeroed(int size) : *u8 unsafe { core.atomicAdd(live(), 1); cCalloc(1, size) }
    fn realloc(*u8 p, int size) : *u8 unsafe {
        if mem.isNull(p) { core.atomicAdd(live(), 1); }
        cRealloc(p, size)
    }
    fn free(*u8 p) unsafe {
        if !mem.isNull(p) { core.atomicAdd(live(), -1); }
        cFree(p);
    }
}

fn live() : *int unsafe { core.static<int>("moved.live") }

fn liveNow() : int unsafe { core.atomicAdd(live(), 0) }

struct H { List<int> xs; str name; }

fn mk(int n) : List<int> {
    var xs = List<int>();
    for i in 0..n { ref xs.push(i); }
    xs
}

fn take(List<int> xs) : bool { xs.len() > 1 }

enum E { Bad }

fn fails(bool f) : int ! E {
    if f { return E.Bad; }
    1
}

fn keep(List<int> xs, int k) : int { xs.len() + k }

fn straight(int n) : int {
    var a = mk(n);
    var h = H { xs: List<int>(), name: "" };
    h.xs = a;
    let b = mk(n + 1);
    h.xs.len() + b.len()
}

fn ternary(bool c) : int {
    var a = mk(3);
    let ys = c ? a : mk(1);
    ys.len()
}

fn andAlso(bool c) : int {
    var a = mk(3);
    let r = c && take(a);
    if r { 1 } else { 0 }
}

fn matchArm(int k) : int {
    var a = mk(3);
    let ys = match k {
        0 => a,
        _ => mk(1),
    };
    ys.len()
}

fn earlyReturn(bool early) : int {
    var a = mk(4);
    if early { return 0; }
    var h = H { xs: List<int>(), name: "" };
    h.xs = a;
    h.xs.len()
}

fn tryAfter(bool f) : int ! E {
    var a = mk(4);
    let n = keep(a, fails(f)?);
    n
}

fn tryAfterCopy(bool f) : int ! E {
    var a = mk(4);
    let n = keep(a, fails(f)?);
    n + a.len()
}

fn inLoop(int n) : int {
    var total = 0;
    for i in 0..n {
        var a = mk(i);
        var h = H { xs: List<int>(), name: "" };
        h.xs = a;
        if i == 2 { continue; }
        total += h.xs.len();
    }
    total
}

fn tail(bool c) : List<int> {
    var a = mk(2);
    var b = mk(5);
    if c { a } else { b }
}

fn named(bool c) : H {
    let s = "name {c}";
    var xs = mk(2);
    H { xs: xs, name: s }
}

fn check(str what, int before) {
    let after = unsafe { liveNow() };
    assert(after == before, "{what}: {after - before} allocations left");
}

fn main() {
    let base = unsafe { liveNow() };
    var sum = 0;
    sum += straight(3);
    check("straight", base);
    sum += ternary(true) + ternary(false);
    check("ternary", base);
    sum += andAlso(true) + andAlso(false);
    check("andAlso", base);
    sum += matchArm(0) + matchArm(1);
    check("matchArm", base);
    sum += earlyReturn(true) + earlyReturn(false);
    check("earlyReturn", base);
    sum += tryAfter(false).or(-100);
    check("tryAfter ok", base);
    sum += inLoop(5);
    check("inLoop", base);
    sum += tail(true).len() + tail(false).len();
    check("tail", base);
    sum += named(true).xs.len();
    check("named", base);
    print("sum {sum}");
}
