// a local moved out at its last use has no drop where the move dominates
// it (#507), and keeps it where a path skips the move: each case must free
// exactly what it allocated. A by-value argument (moved or copied) is
// freed when a later argument's ? returns early (#515), as are the fields,
// payload or buffer of a struct literal, variant or interpolated string
// built before a later part's ? (#521).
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

fn three(List<int> a, List<int> b, int k) : int { a.len() + b.len() + k }

impl H {
    fn grab(self, int k) : int { self.xs.len() + k }
}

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

fn tryTemps(bool f) : int ! E { three(mk(1), mk(2), fails(f)?) }

fn tryNested(bool f) : int ! E {
    let a = mk(3);
    let n = keep(mk(2), keep(a, fails(f)?) + fails(f)?);
    n + a.len()
}

fn tryRecv(bool f) : int ! E {
    let h = H { xs: mk(3), name: "x" };
    h.grab(fails(f)?)
}

enum Sh { Two(List<int> a, int b) }

fn nm(bool f) : str ! E {
    if f { return E.Bad; }
    "n"
}

fn tryLit(bool f) : int ! E {
    let h = H { xs: mk(3), name: nm(f)? };
    h.xs.len()
}

fn tryVariant(bool f) : int ! E {
    let a = mk(3);
    let s = Sh.Two(a, fails(f)?);
    match s {
        Two(xs, b) => xs.len() + b,
    }
}

fn tryInterp(bool f) : int ! E {
    let s = "{mk(3)} and {fails(f)?}";
    s.len()
}

fn breakArg(int n) : int {
    var t = 0;
    for i in 0..n {
        let a = mk(i);
        t += keep(a, if i == 2 { break; } else { i });
    }
    t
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
    var bad = 0;
    for i in 0..3 {
        bad += tryAfter(true).or(0);
        check("tryAfter err", base);
        bad += tryAfterCopy(true).or(0);
        check("tryAfterCopy err", base);
        bad += tryTemps(true).or(0);
        check("tryTemps err", base);
        bad += tryNested(true).or(0);
        check("tryNested err", base);
        bad += tryRecv(true).or(0);
        check("tryRecv err", base);
        bad += tryLit(true).or(0);
        check("tryLit err", base);
        bad += tryVariant(true).or(0);
        check("tryVariant err", base);
        bad += tryInterp(true).or(0);
        check("tryInterp err", base);
    }
    assert(bad == 0, "the error paths returned {bad}");
    sum += tryLit(false).or(0) + tryVariant(false).or(0) + tryInterp(false).or(0) - 22;
    check("try ok", base);
    sum += breakArg(4) - 2;
    check("breakArg", base);
    sum += inLoop(5);
    check("inLoop", base);
    sum += tail(true).len() + tail(false).len();
    check("tail", base);
    sum += named(true).xs.len();
    check("named", base);
    print("sum {sum}");
}
