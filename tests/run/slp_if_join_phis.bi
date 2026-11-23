// The vectorizer took the phis of an if's join block (two predecessors,
// like a loop header) as a loop's phi seed: the tree of the negated
// lanes never reached them, and bic -O2 crashed (index 2 out of range for
// length 2) on this slerp, once it had two call sites.
@link("m") extern c fn acosf(f32 x) : f32;
@link("m") extern c fn sinf(f32 x) : f32;

fn slerp(quat x, quat y, f32 a) : quat {
    var z = y;
    var cosTheta = (x.w * y.w + x.x * y.x) + (x.y * y.y + x.z * y.z);
    if cosTheta < 0.0 {
        z = quat { x: -y.x, y: -y.y, z: -y.z, w: -y.w };
        cosTheta = -cosTheta;
    }
    if cosTheta > 1.0 - 1.1920928955078125e-07 {
    }
    let angle = acosf(cosTheta);
    let s0 = sinf((1.0 - a) * angle);
    let s1 = sinf(a * angle);
    let sa = sinf(angle);
    quat { w: (s0 * x.w + s1 * z.w) / sa, x: (s0 * x.x + s1 * z.x) / sa, y: (s0 * x.y + s1 * z.y) / sa, z: (s0 * x.z + s1 * z.z) / sa }
}

fn main() {
    let q0 = quat.identity();
    let half = slerp(q0, quat { w: 0.0, x: 0.0, y: 1.0, z: 0.0 }, 0.5);
    let neg = slerp(q0, quat { w: -0.6, x: 0.0, y: -0.8, z: 0.0 }, 0.5);
    print("{half.w:.4} {half.x:.4} {half.y:.4} {half.z:.4}");
    print("{neg.w:.4} {neg.x:.4} {neg.y:.4} {neg.z:.4}");
}
