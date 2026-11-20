// Matrix and quaternion helpers the loaders and steps share: TRS compose
// and decompose, inverse, slerp and Euler angles in any order.

// RotationOrder is the order Euler angles apply in: Xyz rotates about x
// first, then y, then z (R = Rz * Ry * Rx), FBX's default.
enum RotationOrder { Xyz, Xzy, Yzx, Yxz, Zxy, Zyx, SphericXyz }

// transformPoint applies m to a point.
fn transformPoint(view mat4 m, vec3 p) : vec3 {
    vec3(
        m.m[0] * p.x + m.m[4] * p.y + m.m[8] * p.z + m.m[12],
        m.m[1] * p.x + m.m[5] * p.y + m.m[9] * p.z + m.m[13],
        m.m[2] * p.x + m.m[6] * p.y + m.m[10] * p.z + m.m[14],
    )
}

// transformVector applies m's linear part to a direction.
fn transformVector(view mat4 m, vec3 v) : vec3 {
    vec3(
        m.m[0] * v.x + m.m[4] * v.y + m.m[8] * v.z,
        m.m[1] * v.x + m.m[5] * v.y + m.m[9] * v.z,
        m.m[2] * v.x + m.m[6] * v.y + m.m[10] * v.z,
    )
}

// normalMatrix is the inverse transpose of m's linear part, which
// carries normals as m carries points.
fn normalMatrix(view mat4 m) : mat4 {
    var r = inverse(m).transposed();
    r.m[3] = 0.0;
    r.m[7] = 0.0;
    r.m[11] = 0.0;
    r.m[12] = 0.0;
    r.m[13] = 0.0;
    r.m[14] = 0.0;
    r.m[15] = 1.0;
    r
}

// determinant3 is the determinant of m's linear part: negative when m
// mirrors.
fn determinant3(view mat4 m) : f32 {
    m.m[0] * (m.m[5] * m.m[10] - m.m[9] * m.m[6]) - m.m[4] * (m.m[1] * m.m[10] - m.m[9] * m.m[2]) + m.m[8] * (m.m[1] * m.m[6] - m.m[5] * m.m[2])
}

// inverse inverts m (a general 4x4 inverse); a singular m gives the
// identity.
fn inverse(view mat4 m) : mat4 {
    let a = m.m;
    var inv = mat4.new(0.0);
    inv.m[0] = a[5] * a[10] * a[15] - a[5] * a[11] * a[14] - a[9] * a[6] * a[15] + a[9] * a[7] * a[14] + a[13] * a[6] * a[11] - a[13] * a[7] * a[10];
    inv.m[4] = -a[4] * a[10] * a[15] + a[4] * a[11] * a[14] + a[8] * a[6] * a[15] - a[8] * a[7] * a[14] - a[12] * a[6] * a[11] + a[12] * a[7] * a[10];
    inv.m[8] = a[4] * a[9] * a[15] - a[4] * a[11] * a[13] - a[8] * a[5] * a[15] + a[8] * a[7] * a[13] + a[12] * a[5] * a[11] - a[12] * a[7] * a[9];
    inv.m[12] = -a[4] * a[9] * a[14] + a[4] * a[10] * a[13] + a[8] * a[5] * a[14] - a[8] * a[6] * a[13] - a[12] * a[5] * a[10] + a[12] * a[6] * a[9];
    inv.m[1] = -a[1] * a[10] * a[15] + a[1] * a[11] * a[14] + a[9] * a[2] * a[15] - a[9] * a[3] * a[14] - a[13] * a[2] * a[11] + a[13] * a[3] * a[10];
    inv.m[5] = a[0] * a[10] * a[15] - a[0] * a[11] * a[14] - a[8] * a[2] * a[15] + a[8] * a[3] * a[14] + a[12] * a[2] * a[11] - a[12] * a[3] * a[10];
    inv.m[9] = -a[0] * a[9] * a[15] + a[0] * a[11] * a[13] + a[8] * a[1] * a[15] - a[8] * a[3] * a[13] - a[12] * a[1] * a[11] + a[12] * a[3] * a[9];
    inv.m[13] = a[0] * a[9] * a[14] - a[0] * a[10] * a[13] - a[8] * a[1] * a[14] + a[8] * a[2] * a[13] + a[12] * a[1] * a[10] - a[12] * a[2] * a[9];
    inv.m[2] = a[1] * a[6] * a[15] - a[1] * a[7] * a[14] - a[5] * a[2] * a[15] + a[5] * a[3] * a[14] + a[13] * a[2] * a[7] - a[13] * a[3] * a[6];
    inv.m[6] = -a[0] * a[6] * a[15] + a[0] * a[7] * a[14] + a[4] * a[2] * a[15] - a[4] * a[3] * a[14] - a[12] * a[2] * a[7] + a[12] * a[3] * a[6];
    inv.m[10] = a[0] * a[5] * a[15] - a[0] * a[7] * a[13] - a[4] * a[1] * a[15] + a[4] * a[3] * a[13] + a[12] * a[1] * a[7] - a[12] * a[3] * a[5];
    inv.m[14] = -a[0] * a[5] * a[14] + a[0] * a[6] * a[13] + a[4] * a[1] * a[14] - a[4] * a[2] * a[13] - a[12] * a[1] * a[6] + a[12] * a[2] * a[5];
    inv.m[3] = -a[1] * a[6] * a[11] + a[1] * a[7] * a[10] + a[5] * a[2] * a[11] - a[5] * a[3] * a[10] - a[9] * a[2] * a[7] + a[9] * a[3] * a[6];
    inv.m[7] = a[0] * a[6] * a[11] - a[0] * a[7] * a[10] - a[4] * a[2] * a[11] + a[4] * a[3] * a[10] + a[8] * a[2] * a[7] - a[8] * a[3] * a[6];
    inv.m[11] = -a[0] * a[5] * a[11] + a[0] * a[7] * a[9] + a[4] * a[1] * a[11] - a[4] * a[3] * a[9] - a[8] * a[1] * a[7] + a[8] * a[3] * a[5];
    inv.m[15] = a[0] * a[5] * a[10] - a[0] * a[6] * a[9] - a[4] * a[1] * a[10] + a[4] * a[2] * a[9] + a[8] * a[1] * a[6] - a[8] * a[2] * a[5];
    let det = a[0] * inv.m[0] + a[1] * inv.m[4] + a[2] * inv.m[8] + a[3] * inv.m[12];
    if det == 0.0 || det.isNan() { return mat4.identity(); }
    let k = 1.0 / det;
    for i in 0..16 { inv.m[i] = inv.m[i] * k; }
    inv
}

// quatMatrix is the rotation matrix of a unit quaternion.
fn quatMatrix(quat q) : mat4 {
    let x = q.x;
    let y = q.y;
    let z = q.z;
    let w = q.w;
    var r = mat4.identity();
    r.m[0] = 1.0 - 2.0 * (y * y + z * z);
    r.m[1] = 2.0 * (x * y + z * w);
    r.m[2] = 2.0 * (x * z - y * w);
    r.m[4] = 2.0 * (x * y - z * w);
    r.m[5] = 1.0 - 2.0 * (x * x + z * z);
    r.m[6] = 2.0 * (y * z + x * w);
    r.m[8] = 2.0 * (x * z + y * w);
    r.m[9] = 2.0 * (y * z - x * w);
    r.m[10] = 1.0 - 2.0 * (x * x + y * y);
    r
}

// matrixQuat is the rotation of a matrix with orthonormal columns.
fn matrixQuat(view mat4 m) : quat {
    let m00 = m.m[0];
    let m11 = m.m[5];
    let m22 = m.m[10];
    let tr = m00 + m11 + m22;
    if tr > 0.0 {
        let s = (tr + 1.0).sqrt() * 2.0;
        return quat.new((m.m[6] - m.m[9]) / s, (m.m[8] - m.m[2]) / s, (m.m[1] - m.m[4]) / s, 0.25 * s).normalized;
    }
    if m00 > m11 && m00 > m22 {
        let s = (1.0 + m00 - m11 - m22).sqrt() * 2.0;
        return quat.new(0.25 * s, (m.m[4] + m.m[1]) / s, (m.m[8] + m.m[2]) / s, (m.m[6] - m.m[9]) / s).normalized;
    }
    if m11 > m22 {
        let s = (1.0 + m11 - m00 - m22).sqrt() * 2.0;
        return quat.new((m.m[4] + m.m[1]) / s, 0.25 * s, (m.m[9] + m.m[6]) / s, (m.m[8] - m.m[2]) / s).normalized;
    }
    let s = (1.0 + m22 - m00 - m11).sqrt() * 2.0;
    quat.new((m.m[8] + m.m[2]) / s, (m.m[9] + m.m[6]) / s, 0.25 * s, (m.m[1] - m.m[4]) / s).normalized
}

// compose is translate(t) * rotate(r) * scale(s).
fn compose(vec3 t, quat r, vec3 s) : mat4 {
    var m = quatMatrix(r);
    for i in 0..3 {
        m.m[i] = m.m[i] * s.x;
        m.m[4 + i] = m.m[4 + i] * s.y;
        m.m[8 + i] = m.m[8 + i] * s.z;
    }
    m.m[12] = t.x;
    m.m[13] = t.y;
    m.m[14] = t.z;
    m
}

// decompose splits an affine matrix into translation, rotation and
// scale (a mirror shows as a negative x scale).
fn decompose(view mat4 m) : (vec3, quat, vec3) {
    let t = vec3(m.m[12], m.m[13], m.m[14]);
    var sx = vec3(m.m[0], m.m[1], m.m[2]).length;
    let sy = vec3(m.m[4], m.m[5], m.m[6]).length;
    let sz = vec3(m.m[8], m.m[9], m.m[10]).length;
    if determinant3(m) < 0.0 { sx = -sx; }
    var r = mat4.identity();
    for i in 0..3 {
        r.m[i] = sx != 0.0 ? m.m[i] / sx : 0.0;
        r.m[4 + i] = sy != 0.0 ? m.m[4 + i] / sy : 0.0;
        r.m[8 + i] = sz != 0.0 ? m.m[8 + i] / sz : 0.0;
    }
    (t, matrixQuat(r), vec3(sx, sy, sz))
}

// slerp interpolates rotations along the shorter arc.
fn slerp(quat a, quat b, f32 t) : quat {
    var bx = b.x;
    var by = b.y;
    var bz = b.z;
    var bw = b.w;
    var c = a.x * bx + a.y * by + a.z * bz + a.w * bw;
    if c < 0.0 {
        c = -c;
        bx = -bx;
        by = -by;
        bz = -bz;
        bw = -bw;
    }
    var k0 = 1.0 - t;
    var k1 = t;
    if 1.0 - c > 0.0001 {
        let omega = acos(c.clampTo(-1.0, 1.0));
        let so = sin(omega);
        k0 = sin(omega * (1.0 - t)) / so;
        k1 = sin(omega * t) / so;
    }
    quat.new(a.x * k0 + bx * k1, a.y * k0 + by * k1, a.z * k0 + bz * k1, a.w * k0 + bw * k1).normalized
}

// eulerMatrix is the rotation of Euler angles in degrees applied in the
// given order.
fn eulerMatrix(vec3 deg, RotationOrder order) : mat4 {
    let rx = mat4.rotateX(deg.x.deg);
    let ry = mat4.rotateY(deg.y.deg);
    let rz = mat4.rotateZ(deg.z.deg);
    match order {
        Xyz => rz * ry * rx,
        SphericXyz => rz * ry * rx,
        Xzy => ry * rz * rx,
        Yzx => rx * rz * ry,
        Yxz => rz * rx * ry,
        Zxy => ry * rx * rz,
        Zyx => rx * ry * rz,
    }
}

// lookAtMatrix is a right-handed view matrix.
fn lookAtMatrix(vec3 eye, vec3 target, vec3 up) : mat4 {
    let f = (target - eye).normalized;
    let s = f.cross(up).normalized;
    let u = s.cross(f);
    var r = mat4.identity();
    r.m[0] = s.x;
    r.m[4] = s.y;
    r.m[8] = s.z;
    r.m[1] = u.x;
    r.m[5] = u.y;
    r.m[9] = u.z;
    r.m[2] = -f.x;
    r.m[6] = -f.y;
    r.m[10] = -f.z;
    r.m[12] = -s.dot(eye);
    r.m[13] = -u.dot(eye);
    r.m[14] = f.dot(eye);
    r
}

// isIdentity says m is the identity within eps.
fn isIdentity(view mat4 m, f32 eps = 0.00001) : bool {
    for i in 0..16 {
        let want = i % 5 == 0 ? 1.0 : 0.0;
        if (m.m[i] - want).abs() > eps { return false; }
    }
    true
}

fn finite(f32 x) : bool { x == x && x - x == 0.0 }
fn finite3(vec3 v) : bool { finite(v.x) && finite(v.y) && finite(v.z) }
