// std.core's f32x4 and f64x2: every lane-wise operation must give exactly
// the scalar operation's bits, through registers and through memory, at
// every optimization level; and a 4x4 matrix product in glm's column order
// must match the scalar product bit for bit.

fn b32(f32 x) : u32 { unsafe { core.bitcast<u32>(x) } }
fn b64(f64 x) : u64 { unsafe { core.bitcast<u64>(x) } }

fn same4(f32x4 v, f32 x, f32 y, f32 z, f32 w) : bool {
    b32(v.x) == b32(x) && b32(v.y) == b32(y) && b32(v.z) == b32(z) && b32(v.w) == b32(w)
}

fn same2(f64x2 v, f64 x, f64 y) : bool { b64(v.x) == b64(x) && b64(v.y) == b64(y) }

@noinline
fn col(view mat4 a, int c) : f32x4 { f32x4.new(a.m[c * 4], a.m[c * 4 + 1], a.m[c * 4 + 2], a.m[c * 4 + 3]) }

@noinline
fn mulPacked(view mat4 a, view mat4 b) : mat4 {
    let a0 = col(a, 0);
    let a1 = col(a, 1);
    let a2 = col(a, 2);
    let a3 = col(a, 3);
    var r = mat4.new(0.0);
    for c in 0..4 {
        let v = a0 * f32x4.splat(b.m[c * 4]) + a1 * f32x4.splat(b.m[c * 4 + 1])
            + a2 * f32x4.splat(b.m[c * 4 + 2]) + a3 * f32x4.splat(b.m[c * 4 + 3]);
        r.m[c * 4] = v.x;
        r.m[c * 4 + 1] = v.y;
        r.m[c * 4 + 2] = v.z;
        r.m[c * 4 + 3] = v.w;
    }
    r
}

fn setCol3(ref mat4 m, int c, f32x4 v, f32 w) {
    m.m[c * 4] = v.x;
    m.m[c * 4 + 1] = v.y;
    m.m[c * 4 + 2] = v.z;
    m.m[c * 4 + 3] = w;
}

// the affine product through a helper that takes each column by value (a
// stack temporary whose lanes are read back one by one)
@noinline
fn mulAffineInto(view mat4 a, view mat4 b, ref mat4 out) {
    let a0 = col(a, 0);
    let a1 = col(a, 1);
    let a2 = col(a, 2);
    for c in 0..3 {
        setCol3(ref out, c, a0 * f32x4.splat(b.m[c * 4]) + a1 * f32x4.splat(b.m[c * 4 + 1]) + a2 * f32x4.splat(b.m[c * 4 + 2]), 0.0);
    }
    setCol3(ref out, 3, a0 * f32x4.splat(b.m[12]) + a1 * f32x4.splat(b.m[13]) + a2 * f32x4.splat(b.m[14]) + col(a, 3), 1.0);
}

@noinline
fn mulScalar(view mat4 a, view mat4 b) : mat4 {
    var r = mat4.new(0.0);
    for c in 0..4 {
        for row in 0..4 {
            r.m[c * 4 + row] = a.m[row] * b.m[c * 4] + a.m[4 + row] * b.m[c * 4 + 1]
                + a.m[8 + row] * b.m[c * 4 + 2] + a.m[12 + row] * b.m[c * 4 + 3];
        }
    }
    r
}

fn main() {
    let xs = [1.5, -2.0, 3.25, 0.1, 1.0e-30, -0.0, 7.0e20, 0.333];
    var ok = 0;
    var bad = 0;
    for i in 0..4 {
        let a = f32x4.new(xs[i], xs[i + 1], xs[i + 2], xs[i + 3]);
        let b = f32x4.new(xs[i + 4], xs[(i + 5) % 8], xs[(i + 6) % 8], xs[(i + 7) % 8]);
        let checks = [
            same4(a + b, a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w),
            same4(a - b, a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w),
            same4(a * b, a.x * b.x, a.y * b.y, a.z * b.z, a.w * b.w),
            same4(a / b, a.x / b.x, a.y / b.y, a.z / b.z, a.w / b.w),
            same4(a * 3.0, a.x * 3.0, a.y * 3.0, a.z * 3.0, a.w * 3.0),
            same4(-a, -a.x, -a.y, -a.z, -a.w),
            same4(a.abs(), a.x.abs(), a.y.abs(), a.z.abs(), a.w.abs()),
            same4(a.abs().sqrt(), a.x.abs().sqrt(), a.y.abs().sqrt(), a.z.abs().sqrt(), a.w.abs().sqrt()),
            same4(a.min(b), min(a.x, b.x), min(a.y, b.y), min(a.z, b.z), min(a.w, b.w)),
            same4(a.max(b), max(a.x, b.x), max(a.y, b.y), max(a.z, b.z), max(a.w, b.w)),
            b32(a.dot(b)) == b32(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w),
        ];
        for c in checks { if c { ok += 1; } else { bad += 1; } }
        let p = f64x2.new(f64(xs[i]), f64(xs[i + 2]));
        let q = f64x2.new(f64(xs[i + 1]), 3.0);
        let dchecks = [
            same2(p + q, p.x + q.x, p.y + q.y),
            same2(p * q - p / q, p.x * q.x - p.x / q.x, p.y * q.y - p.y / q.y),
            same2(p.abs().sqrt(), p.x.abs().sqrt(), p.y.abs().sqrt()),
        ];
        for c in dchecks { if c { ok += 1; } else { bad += 1; } }
    }
    print("lane-wise ops: {ok} exact, {bad} differ");

    // through memory, unaligned
    var List<f32> buf = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0];
    unsafe {
        let v = f32x4.load(core.bitcast<*u8>(buf.slot(1)));
        (v * f32x4.splat(0.5) + f32x4.splat(1.0)).store(core.bitcast<*u8>(buf.slot(2)));
    }
    print("{buf}");

    var a = mat4.identity();
    var b = mat4.identity();
    for k in 0..16 {
        a.m[k] = 0.1 * f32(k * 7 % 13) - 0.37;
        b.m[k] = 1.3 / f32(k + 2) + 0.01 * f32(k);
    }
    let pm = mulPacked(a, b);
    let sm = mulScalar(a, b);
    var same = true;
    for k in 0..16 { if b32(pm.m[k]) != b32(sm.m[k]) { same = false; } }
    print("mat4 product: packed equals scalar {same}");
    var ta = mat4.translate(vec3(1.5, -2.0, 0.25)) * mat4.rotateY(30.deg);
    var tb = mat4.rotateX(-15.deg) * mat4.scale(vec3(2.0, 0.5, 1.25));
    var aff = mat4.new(0.0);
    mulAffineInto(ta, tb, ref aff);
    let want = mulScalar(ta, tb);
    var affSame = true;
    for k in 0..16 { if aff.m[k] != want.m[k] { affSame = false; } }
    print("affine product through a by-value helper: equal {affSame}");
    print("{f32x4.splat(2.5)} {f64x2.splat(-1.0).sum()} {f32x4.zero().sum()}");
}
