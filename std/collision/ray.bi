// Rays. A ray need not have a unit direction: hit distances t are in
// units of dir's length, and the hit point is ray.at(t). Every cast takes
// an optional maxT and reports only hits with 0 <= t <= maxT. A ray that
// starts inside a solid shape hits it at t = 0 with a zero normal.

const NO_LIMIT = 3.4e38;

struct Ray2 {
    vec2 origin;
    vec2 dir;
}

struct Ray3 {
    vec3 origin;
    vec3 dir;
}

// Hit2 is where a 2D ray hit: at origin + dir * t, on a surface facing normal.
struct Hit2 {
    f32 t;
    vec2 normal;
}

// Hit3 is where a 3D ray hit. For triangles u and v are the barycentric
// coordinates of the hit (the point is a + (b - a) u + (c - a) v).
struct Hit3 {
    f32 t;
    vec3 normal;
    f32 u = 0.0;
    f32 v = 0.0;
}

// slab clips [tmin, tmax] to one axis's slab [lo, hi]. It returns false
// when the ray misses the slab, and marks the axis that set tmin.
priv fn slab(f32 o, f32 d, f32 lo, f32 hi, ref f32 tmin, ref f32 tmax, ref f32 sign) : bool {
    if d == 0.0 { return o >= lo && o <= hi; }
    let inv = 1.0 / d;
    var t1 = (lo - o) * inv;
    var t2 = (hi - o) * inv;
    var f32 s = -1.0;
    if d < 0.0 {
        let t = t1;
        t1 = t2;
        t2 = t;
        s = 1.0;
    }
    if t1 > tmin {
        tmin = t1;
        sign = s;
    }
    if t2 < tmax { tmax = t2; }
    tmin <= tmax
}

impl Ray2 {
    fn new(vec2 origin, vec2 dir) : Ray2 { Ray2 { origin: origin, dir: dir } }

    fn at(self, f32 t) : vec2 { self.origin + self.dir * t }

    // cast against a box: the slab method.
    fn cast(self, Aabb2 b, f32 maxT = NO_LIMIT) : Hit2? {
        var f32 tmin = 0.0;
        var tmax = maxT;
        var f32 sx = 0.0;
        var f32 sy = 0.0;
        if !slab(self.origin.x, self.dir.x, b.min.x, b.max.x, ref tmin, ref tmax, ref sx) { return null; }
        let tx = tmin;
        if !slab(self.origin.y, self.dir.y, b.min.y, b.max.y, ref tmin, ref tmax, ref sy) { return null; }
        if tmin == 0.0 { return Hit2 { t: 0.0, normal: vec2(0) }; }
        if tmin > tx { return Hit2 { t: tmin, normal: vec2(0, sy) }; }
        Hit2 { t: tmin, normal: vec2(sx, 0) }
    }

    fn cast(self, Circle c, f32 maxT = NO_LIMIT) : Hit2? {
        let m = self.origin - c.center;
        let cc = m.dot(m) - c.radius * c.radius;
        if cc <= 0.0 { return Hit2 { t: 0.0, normal: vec2(0) }; }
        let a = self.dir.dot(self.dir);
        let b = m.dot(self.dir);
        if b > 0.0 || a == 0.0 { return null; }
        let disc = b * b - a * cc;
        if disc < 0.0 { return null; }
        let t = (-b - core.fsqrt(disc)) / a;
        if t > maxT { return null; }
        Hit2 { t: t, normal: (self.at(t) - c.center) / c.radius }
    }

    // cast against a segment; the normal faces the ray.
    fn cast(self, Segment2 s, f32 maxT = NO_LIMIT) : Hit2? {
        let e = s.b - s.a;
        let denom = perpDot(self.dir, e);
        if denom == 0.0 { return null; }
        let qp = s.a - self.origin;
        let t = perpDot(qp, e) / denom;
        let u = perpDot(qp, self.dir) / denom;
        if t < 0.0 || t > maxT || u < 0.0 || u > 1.0 { return null; }
        var n = vec2(-e.y, e.x).normalized;
        if n.dot(self.dir) > 0.0 { n = -n; }
        Hit2 { t: t, normal: n }
    }
}

impl Ray3 {
    fn new(vec3 origin, vec3 dir) : Ray3 { Ray3 { origin: origin, dir: dir } }

    fn at(self, f32 t) : vec3 { self.origin + self.dir * t }

    // cast against a box: the slab method.
    fn cast(self, Aabb3 b, f32 maxT = NO_LIMIT) : Hit3? {
        var f32 tmin = 0.0;
        var tmax = maxT;
        var f32 sx = 0.0;
        var f32 sy = 0.0;
        var f32 sz = 0.0;
        if !slab(self.origin.x, self.dir.x, b.min.x, b.max.x, ref tmin, ref tmax, ref sx) { return null; }
        let tx = tmin;
        if !slab(self.origin.y, self.dir.y, b.min.y, b.max.y, ref tmin, ref tmax, ref sy) { return null; }
        let ty = tmin;
        if !slab(self.origin.z, self.dir.z, b.min.z, b.max.z, ref tmin, ref tmax, ref sz) { return null; }
        if tmin == 0.0 { return Hit3 { t: 0.0, normal: vec3(0) }; }
        if tmin > ty { return Hit3 { t: tmin, normal: vec3(0, 0, sz) }; }
        if ty > tx { return Hit3 { t: tmin, normal: vec3(0, sy, 0) }; }
        Hit3 { t: tmin, normal: vec3(sx, 0, 0) }
    }

    fn cast(self, Sphere s, f32 maxT = NO_LIMIT) : Hit3? {
        let m = self.origin - s.center;
        let cc = m.dot(m) - s.radius * s.radius;
        if cc <= 0.0 { return Hit3 { t: 0.0, normal: vec3(0) }; }
        let a = self.dir.dot(self.dir);
        let b = m.dot(self.dir);
        if b > 0.0 || a == 0.0 { return null; }
        let disc = b * b - a * cc;
        if disc < 0.0 { return null; }
        let t = (-b - core.fsqrt(disc)) / a;
        if t > maxT { return null; }
        Hit3 { t: t, normal: (self.at(t) - s.center) / s.radius }
    }

    // cast against a plane, from either side; the normal faces the ray.
    fn cast(self, Plane p, f32 maxT = NO_LIMIT) : Hit3? {
        let denom = p.normal.dot(self.dir);
        if denom == 0.0 { return null; }
        let t = (p.d - p.normal.dot(self.origin)) / denom;
        if t < 0.0 || t > maxT { return null; }
        Hit3 { t: t, normal: denom < 0.0 ? p.normal : -p.normal }
    }

    // cast against a triangle, from either side (Moller-Trumbore); the
    // normal faces the ray.
    fn cast(self, Triangle tri, f32 maxT = NO_LIMIT) : Hit3? {
        let e1 = tri.b - tri.a;
        let e2 = tri.c - tri.a;
        let p = self.dir.cross(e2);
        let det = e1.dot(p);
        if det == 0.0 { return null; }
        let inv = 1.0 / det;
        let s = self.origin - tri.a;
        let u = s.dot(p) * inv;
        if u < 0.0 || u > 1.0 { return null; }
        let q = s.cross(e1);
        let v = self.dir.dot(q) * inv;
        if v < 0.0 || u + v > 1.0 { return null; }
        let t = e2.dot(q) * inv;
        if t < 0.0 || t > maxT { return null; }
        var n = e1.cross(e2).normalized;
        if n.dot(self.dir) > 0.0 { n = -n; }
        Hit3 { t: t, normal: n, u: u, v: v }
    }
}
