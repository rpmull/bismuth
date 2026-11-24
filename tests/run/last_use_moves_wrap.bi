// a local returned from a function whose result is T? or T ! E moves into
// the result as it does into a plain T result (#570): `return v;`, the
// tail `v`, a return inside a loop or branch, and an if's branches each
// allocate only what building v did, and free everything they allocate.
// A local a pending defer still reads, or one read after it is wrapped,
// is copied.
@allocator
struct Counting {
    fn alloc(int size) : *u8 unsafe { count(); cMalloc(size) }
    fn allocZeroed(int size) : *u8 unsafe { count(); cCalloc(1, size) }
    fn realloc(*u8 p, int size) : *u8 unsafe {
        if mem.isNull(p) { count(); }
        cRealloc(p, size)
    }
    fn free(*u8 p) unsafe {
        if !mem.isNull(p) { core.atomicAdd(live(), -1); }
        cFree(p);
    }
}

fn count() unsafe {
    core.atomicAdd(live(), 1);
    core.atomicAdd(total(), 1);
}

fn live() : *int unsafe { core.static<int>("wrap.live") }

fn total() : *int unsafe { core.static<int>("wrap.total") }

fn liveNow() : int unsafe { core.atomicAdd(live(), 0) }

fn totalNow() : int unsafe { core.atomicAdd(total(), 0) }

struct H { List<int> xs; str name; }

enum E { Bad }

fn mk(int n) : List<int> {
    var xs = List<int>();
    for i in 0..n { ref xs.push(i); }
    xs
}

fn retNullable(int n) : List<int>? {
    let v = mk(n);
    return v;
}

fn tailNullable(int n) : List<int>? {
    let v = mk(n);
    v
}

fn loopNullable(int n) : List<int>? {
    for i in 0..10 {
        let v = mk(n);
        if i == 0 { return v; }
    }
    null
}

fn outerInLoop(int n) : List<int>? {
    let v = mk(n);
    for i in 0..10 {
        if i == 2 { return v; }
    }
    null
}

fn branchNullable(bool c, int n) : List<int>? {
    var a = mk(n);
    if c { return a; }
    null
}

fn ifTail(bool c, int n) : List<int>? {
    let v = mk(n);
    if c { v } else { null }
}

fn structNullable(int n) : H? {
    let h = H { xs: mk(n), name: "h" };
    return h;
}

fn paramNullable(List<int> xs) : List<int>? { return xs; }

fn retResult(int n) : List<int> ! E {
    let v = mk(n);
    return v;
}

fn tailResult(int n) : List<int> ! E {
    let v = mk(n);
    v
}

fn loopResult(int n) : List<int> ! E {
    let v = mk(n);
    for i in 0..10 {
        if i == 3 { return v; }
    }
    E.Bad
}

fn errLocal(int n) : int ! List<int> {
    let v = mk(n);
    return v;
}

fn deferred(int n) : List<int>? {
    let v = mk(n);
    defer assert(v.len() == n, "the defer reads v");
    return v;
}

// built is how many allocations building mk(5) takes; a call that copies
// its result makes more
fn built() : *int unsafe { core.static<int>("wrap.built") }

fn check(str what, int base, int allocs) {
    // both read before an assert's message allocates
    let made = unsafe { totalNow() } - allocs;
    let after = unsafe { liveNow() };
    let want = unsafe { *built() };
    assert(after == base, "{what}: {after - base} allocations left");
    assert(made == want, "{what}: {made} allocations, want {want} (no copy)");
}

fn mark() : int { unsafe { totalNow() } }

// a wrap that is not the local's last use copies it
fn wrapThenRead(int n) : int {
    let v = mk(n);
    let List<int>? w = v;
    nlen(w) + v.len()
}

// a last use wrapped into a field or argument moves too
fn wrapField(int n) : int {
    let v = mk(n);
    let List<int>? w = v;
    nlen(w)
}

// the length of a result, read in place (?. and .or on a temporary copy
// the value they read)
fn nlen(view List<int>? xs) : int {
    if xs == null { return 0; }
    xs.len()
}

fn hlen(view H? h) : int {
    if h == null { return 0; }
    h.xs.len()
}

fn rlen(view List<int> ! E r) : int {
    match r {
        Ok(xs) => xs.len(),
        Err(e) => 0,
    }
}

fn main() {
    let base = unsafe { liveNow() };
    var sum = 0;
    var t = mark();
    sum += mk(5).len();
    unsafe { *built() = totalNow() - t; }
    t = mark();
    sum += nlen(retNullable(5));
    check("retNullable", base, t);
    t = mark();
    sum += nlen(tailNullable(5));
    check("tailNullable", base, t);
    t = mark();
    sum += nlen(loopNullable(5));
    check("loopNullable", base, t);
    t = mark();
    sum += nlen(outerInLoop(5));
    check("outerInLoop", base, t);
    t = mark();
    sum += nlen(branchNullable(true, 5));
    check("branchNullable", base, t);
    t = mark();
    sum += nlen(branchNullable(false, 5));
    check("branchNullable null", base, t);
    t = mark();
    sum += nlen(ifTail(true, 5));
    check("ifTail", base, t);
    t = mark();
    sum += nlen(ifTail(false, 5));
    check("ifTail null", base, t);
    t = mark();
    sum += hlen(structNullable(5));
    check("structNullable", base, t);
    t = mark();
    sum += nlen(paramNullable(mk(5)));
    check("paramNullable", base, t);
    t = mark();
    sum += rlen(retResult(5));
    check("retResult", base, t);
    t = mark();
    sum += rlen(tailResult(5));
    check("tailResult", base, t);
    t = mark();
    sum += rlen(loopResult(5));
    check("loopResult", base, t);
    t = mark();
    sum += match errLocal(5) {
        Ok(x) => x,
        Err(xs) => xs.len(),
    };
    check("errLocal", base, t);
    t = mark();
    sum += wrapField(5);
    check("wrapField", base, t);
    sum += wrapThenRead(5);
    let d = deferred(5);
    sum += nlen(d);
    print("sum {sum}");
}
