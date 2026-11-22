// Scalar float, f64, conversion, compare and u32x4 code in a function that
// also uses a u32x8 (so its SSE instructions are VEX-encoded) must give the
// same results as the same code in a function without one.

@noinline
fn plain(f64 a, f32 b, int n, u32x4 v) : str {
    var acc = 0.0f32;
    var acc64 = f64(0.0);
    var cnt = 0;
    var u = v;
    for i in 0..n {
        let fi = f32(i) * b + 0.5;
        acc += sqrt(fi) / (fi + 1.0);
        acc64 = acc64 + f64(fi) * a - sqrt(a + f64(i));
        if fi > 3.25 && f64(fi) < a * 40.0 { cnt += 1; }
        acc = min(acc, 1000.0) + max(fi, 0.25) * 0.001;
        let k = int(acc64 * 3.0) % 97;
        let k32 = i32(fi * 7.0);
        acc64 = acc64 + f64(k) + f64(k32) * 0.5 - f64(f32(acc64 * 0.25));
        u = u + u32x4.splat(u32.wrap(k)).xor(u.shl(3)).shr(1);
    }
    let a1 = -acc;
    let a2 = abs(a1);
    "{acc:.4} {acc64:.4} {cnt} {a2:.3} {u.x} {u.y} {u.z} {u.w} {(acc64 * 0.001).floor()} {acc.round()}"
}

@noinline
fn wide(f64 a, f32 b, int n, u32x4 v, *u8 p) : str unsafe {
    let w = u32x8.load(p) + u32x8.splat(1);
    w.store(p);
    var acc = 0.0f32;
    var acc64 = f64(0.0);
    var cnt = 0;
    var u = v;
    for i in 0..n {
        let fi = f32(i) * b + 0.5;
        acc += sqrt(fi) / (fi + 1.0);
        acc64 = acc64 + f64(fi) * a - sqrt(a + f64(i));
        if fi > 3.25 && f64(fi) < a * 40.0 { cnt += 1; }
        acc = min(acc, 1000.0) + max(fi, 0.25) * 0.001;
        let k = int(acc64 * 3.0) % 97;
        let k32 = i32(fi * 7.0);
        acc64 = acc64 + f64(k) + f64(k32) * 0.5 - f64(f32(acc64 * 0.25));
        u = u + u32x4.splat(u32.wrap(k)).xor(u.shl(3)).shr(1);
    }
    let a1 = -acc;
    let a2 = abs(a1);
    "{acc:.4} {acc64:.4} {cnt} {a2:.3} {u.x} {u.y} {u.z} {u.w} {(acc64 * 0.001).floor()} {acc.round()}"
}

fn main() {
    if !u32x8.native() { print("same"); return; }
    let v = u32x4.new(1, 2, 3, 4);
    var List<str> got = [];
    unsafe {
        let p = mem.alloc<u8>(64);
        for i in 0..64 { mem.offset(p, i)[0] = u8.wrap(i); }
        ref got.push(plain(1.25, 0.75, 500, v));
        ref got.push(wide(1.25, 0.75, 500, v, p));
        mem.free(p);
    }
    if got[0] == got[1] { print("same"); } else { print("differ\n{got[0]}\n{got[1]}"); }
}
