// Float compares that feed branches and selects, and an f32x4 carried
// around a loop (#536): the answers, NaNs and infinities included, are the
// same whether the compares become jumps, blends or bytes.

fn isFinite(f32 x) : bool { x - x == 0.0 }

// planes read once, their sign tests made before the loop
@noinline
fn cull(view [3]vec4 planes, view List<vec3> lo, view List<vec3> hi, ref List<bool> vis) {
    let p0 = planes[0];
    let p1 = planes[1];
    let p2 = planes[2];
    for i in 0..lo.len() {
        let a = lo[i];
        let b = hi[i];
        if !isFinite(a.x) || !isFinite(a.y) || !isFinite(a.z) || !isFinite(b.x) || !isFinite(b.y) || !isFinite(b.z) {
            vis[i] = true;
            continue;
        }
        let x0 = p0.x >= 0.0 ? b.x : a.x;
        let y0 = p0.y >= 0.0 ? b.y : a.y;
        let x1 = p1.x >= 0.0 ? b.x : a.x;
        let y1 = p1.y >= 0.0 ? b.y : a.y;
        let x2 = p2.x >= 0.0 ? b.x : a.x;
        let y2 = p2.y >= 0.0 ? b.y : a.y;
        vis[i] = !(p0.x * x0 + p0.y * y0 + p0.w < 0.0 || p1.x * x1 + p1.y * y1 + p1.w < 0.0 || p2.x * x2 + p2.y * y2 + p2.w < 0.0);
    }
}

@noinline
fn minOf(view List<f32x4> xs, f32x4 scale) : f32x4 {
    var m = f32x4.splat(1.0e30);
    for k in 0..xs.len() {
        m = m.min(xs[k] * scale);
    }
    m
}

@noinline
fn anyNear(view List<f32> xs, f32 lo, f32 hi) : int {
    var n = 0;
    for x in xs {
        if x == lo || x != x || x >= hi { n += 1; }
    }
    n
}

fn main() {
    let nan = 0.0 / 0.0;
    let inf = 1.0 / 0.0;
    let planes = [vec4(1.0, 0.5, 0.0, 2.0), vec4(-1.0, 0.25, 0.0, 3.0), vec4(0.5, -1.0, 0.0, 1.5)];
    var List<vec3> lo = List<vec3>();
    var List<vec3> hi = List<vec3>();
    var List<bool> vis = List<bool>();
    let List<f32> xs = [-6.0, -3.0, -1.0, 0.0, 1.0, 2.5, 4.0, nan, inf, -inf];
    for x in xs {
        for y in xs {
            ref lo.push(vec3(x, y, 0.0));
            ref hi.push(vec3(x + 1.0, y + 0.5, 1.0));
            ref vis.push(false);
        }
    }
    cull(planes, lo, hi, ref vis);
    var b = StrBuf.new();
    for v in vis { ref b.write(v ? "1" : "0"); }
    print(b.str());

    var List<f32x4> vs = List<f32x4>();
    ref vs.push(f32x4.new(3.0, nan, -2.0, 7.0));
    ref vs.push(f32x4.new(1.0, 4.0, nan, -inf));
    ref vs.push(f32x4.new(-5.0, 2.0, 6.0, 0.5));
    print("{minOf(vs, f32x4.splat(2.0)).toVec4()}");
    print("{minOf(List<f32x4>(), f32x4.splat(2.0)).toVec4()}");
    print("{anyNear(xs, 0.0, 2.0)} {anyNear(xs, nan, inf)} {anyNear(xs, -inf, nan)}");
}
