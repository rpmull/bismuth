// core.stackAlloc: memory of the calling function's own stack frame,
// released when it returns (C's alloca; bic c2bi writes it for one). The
// stack pointer moves, so the function's locals and its calls' stack
// arguments must still be found, and a loop of calls must not run out of
// stack.
@noinline
fn many(int a, int b, int c, int d, int e, int f, int g, int h, int i) : int { a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + h * 8 + i * 9 }

fn fill(int n, int salt) : int unsafe {
    var local = [1, 2, 3, 4];
    let p = core.stackAlloc(n * 8);
    let q = mem.cast<i64>(p);
    var i = 0;
    while i < n {
        q[i] = i * 3 + salt;
        i += 1;
    }
    // a call with stack arguments, below the memory just taken
    let m = many(q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[n - 1]);
    let p2 = core.stackAlloc(24);
    let q2 = mem.cast<i64>(p2);
    q2[0] = m;
    q2[1] = local[3];
    q2[2] = many(1, 2, 3, 4, 5, 6, 7, 8, 9);
    var s = 0;
    i = 0;
    while i < n {
        s += q[i];
        i += 1;
    }
    local[0] = s;
    local[0] + q2[0] + q2[1] + q2[2] + (core.bitcast<int>(p) & 15) + (core.bitcast<int>(p2) & 15)
}

fn rec(int depth) : int unsafe {
    if depth == 0 { return 0; }
    let p = mem.cast<i64>(core.stackAlloc(64));
    p[0] = depth;
    let r = rec(depth - 1);
    p[0] + r
}

// big: a frame of more slots than a short offset reaches, floats that live
// across the calls, and memory taken in a loop
fn big(int n) : f64 unsafe {
    var [600]int table = [0; 600];
    var x = 0.5f64;
    var y = 1.25f64;
    var *int last = mem.null<int>();
    for i in 0..n {
        let p = mem.cast<int>(core.stackAlloc(8 + i * 24));
        p[0] = mem.isNull(last) ? i : last[0] + i;
        last = p;
        table[(i * 7) % 600] += many(i, 1, 2, 3, 4, 5, 6, 7, p[0]);
        x += y * f64(table[(i * 7) % 600] % 13);
        y += x / 1024.0;
    }
    var s = 0;
    for v in table { s += v; }
    x + y + f64(s) + f64(last[0])
}

fn main() {
    var total = 0;
    // 2 million calls of 800 bytes each: 1.6 GB if the stack were not released
    for k in 0..2000000 { total += fill(100, k & 7); }
    print("{total} {fill(8, 1)} {rec(1000)} {big(100):.6}");
}
