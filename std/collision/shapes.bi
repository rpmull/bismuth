// collision: shapes, overlap tests, closest points, ray casts, SAT and
// broadphases, in 2D and 3D, on the prelude's vec2 and vec3.
//
// Shapes are plain structs passed by copy. Overlap tests count touching
// as overlapping. Nothing here allocates except the broadphases' own
// storage, which they reuse.

// ---------------------------------------------------------------- 2D shapes

// Aabb2 is an axis-aligned box from min to max.
struct Aabb2 {
    vec2 min;
    vec2 max;
}

// Circle is a disc: every point within radius of center.
struct Circle {
    vec2 center;
    f32 radius;
}

// Capsule2 is every point within radius of the segment from a to b.
struct Capsule2 {
    vec2 a;
    vec2 b;
    f32 radius;
}

// Segment2 is the line segment from a to b.
struct Segment2 {
    vec2 a;
    vec2 b;
}

// ---------------------------------------------------------------- 3D shapes

struct Aabb3 {
    vec3 min;
    vec3 max;
}

struct Sphere {
    vec3 center;
    f32 radius;
}

struct Capsule3 {
    vec3 a;
    vec3 b;
    f32 radius;
}

struct Segment3 {
    vec3 a;
    vec3 b;
}

struct Triangle {
    vec3 a;
    vec3 b;
    vec3 c;
}

// Plane is every point p with dot(normal, p) == d; normal is unit length.
struct Plane {
    vec3 normal;
    f32 d;
}

// ---------------------------------------------------------------- Aabb2

impl Aabb2 {
    fn new(vec2 min, vec2 max) : Aabb2 { Aabb2 { min: min, max: max } }

    // around is the box of half-size half around center.
    fn around(vec2 center, vec2 half) : Aabb2 { Aabb2 { min: center - half, max: center + half } }

    // of is the smallest box holding every point (empty list: a box at 0).
    fn of(view List<vec2> points) : Aabb2 {
        if points.len == 0 { return Aabb2 { min: vec2(0), max: vec2(0) }; }
        var lo = points[0];
        var hi = points[0];
        for p in points {
            lo = lo.min(p);
            hi = hi.max(p);
        }
        Aabb2 { min: lo, max: hi }
    }

    fn center(self) : vec2 { (self.min + self.max) * 0.5 }
    fn half(self) : vec2 { (self.max - self.min) * 0.5 }
    fn size(self) : vec2 { self.max - self.min }
    fn area(self) : f32 { (self.max.x - self.min.x) * (self.max.y - self.min.y) }
    fn perimeter(self) : f32 { 2.0 * ((self.max.x - self.min.x) + (self.max.y - self.min.y)) }

    // cost is what AabbTree minimizes when it inserts: the perimeter.
    fn cost(self) : f32 { (self.max.x - self.min.x) + (self.max.y - self.min.y) }

    fn contains(self, vec2 p) : bool {
        p.x >= self.min.x && p.x <= self.max.x && p.y >= self.min.y && p.y <= self.max.y
    }

    fn contains(self, Aabb2 o) : bool {
        o.min.x >= self.min.x && o.max.x <= self.max.x && o.min.y >= self.min.y && o.max.y <= self.max.y
    }

    fn overlaps(self, Aabb2 o) : bool {
        self.min.x <= o.max.x && o.min.x <= self.max.x && self.min.y <= o.max.y && o.min.y <= self.max.y
    }

    fn overlaps(self, Circle c) : bool { c.overlaps(self) }

    fn union(self, Aabb2 o) : Aabb2 { Aabb2 { min: self.min.min(o.min), max: self.max.max(o.max) } }

    // grown is the box with m added on every side.
    fn grown(self, f32 m) : Aabb2 { Aabb2 { min: self.min - m, max: self.max + m } }

    fn closestPoint(self, vec2 p) : vec2 { p.max(self.min).min(self.max) }

    // cellSpan is the range of grid cells (of size 1 / inv) the box touches.
    fn cellSpan(self, f32 inv) : (ivec3, ivec3) {
        (ivec3(i32(floorInt(self.min.x * inv)), i32(floorInt(self.min.y * inv)), 0),
            ivec3(i32(floorInt(self.max.x * inv)), i32(floorInt(self.max.y * inv)), 0))
    }
}

// ---------------------------------------------------------------- Circle

impl Circle {
    fn new(vec2 center, f32 radius) : Circle { Circle { center: center, radius: radius } }

    fn contains(self, vec2 p) : bool { (p - self.center).lengthSq <= self.radius * self.radius }

    fn overlaps(self, Circle o) : bool {
        let r = self.radius + o.radius;
        (o.center - self.center).lengthSq <= r * r
    }

    fn overlaps(self, Aabb2 b) : bool {
        (b.closestPoint(self.center) - self.center).lengthSq <= self.radius * self.radius
    }

    fn overlaps(self, Capsule2 c) : bool { c.overlaps(self) }

    fn bounds(self) : Aabb2 { Aabb2 { min: self.center - self.radius, max: self.center + self.radius } }

    // closestPoint is the point of the disc nearest p (p itself inside).
    fn closestPoint(self, vec2 p) : vec2 {
        let d = p - self.center;
        let l2 = d.lengthSq;
        if l2 <= self.radius * self.radius { return p; }
        self.center + d * (self.radius / core.fsqrt(l2))
    }
}

// ---------------------------------------------------------------- Capsule2

impl Capsule2 {
    fn new(vec2 a, vec2 b, f32 radius) : Capsule2 { Capsule2 { a: a, b: b, radius: radius } }

    fn segment(self) : Segment2 { Segment2 { a: self.a, b: self.b } }

    fn overlaps(self, Capsule2 o) : bool {
        let (p, q) = self.segment().closestPoints(o.segment());
        let r = self.radius + o.radius;
        (q - p).lengthSq <= r * r
    }

    fn overlaps(self, Circle c) : bool {
        let r = self.radius + c.radius;
        (self.segment().closestPoint(c.center) - c.center).lengthSq <= r * r
    }

    fn contains(self, vec2 p) : bool {
        (self.segment().closestPoint(p) - p).lengthSq <= self.radius * self.radius
    }

    fn bounds(self) : Aabb2 {
        Aabb2 { min: self.a.min(self.b) - self.radius, max: self.a.max(self.b) + self.radius }
    }
}

// ---------------------------------------------------------------- Segment2

impl Segment2 {
    fn new(vec2 a, vec2 b) : Segment2 { Segment2 { a: a, b: b } }

    fn closestPoint(self, vec2 p) : vec2 {
        let ab = self.b - self.a;
        let l2 = ab.lengthSq;
        if l2 <= 0.0 { return self.a; }
        self.a + ab * ((p - self.a).dot(ab) / l2).clampTo(0.0, 1.0)
    }

    // closestPoints is the pair of points, one on each segment, nearest
    // each other (the crossing point twice when they cross).
    fn closestPoints(self, Segment2 o) : (vec2, vec2) {
        let (s, t) = segmentParams(self.b - self.a, o.b - o.a, self.a - o.a);
        (self.a + (self.b - self.a) * s, o.a + (o.b - o.a) * t)
    }

    // intersect is where the segments meet, or null. Collinear segments
    // that overlap meet at the overlap's point nearest a.
    fn intersect(self, Segment2 o) : vec2? {
        let r = self.b - self.a;
        let s = o.b - o.a;
        let qp = o.a - self.a;
        let denom = perpDot(r, s);
        if denom == 0.0 {
            if perpDot(qp, r) != 0.0 { return null; }    // parallel, apart
            let rr = r.dot(r);
            if rr == 0.0 {
                return o.closestPoint(self.a) == self.a ? self.a : null;
            }
            let t0 = qp.dot(r) / rr;
            let t1 = t0 + s.dot(r) / rr;
            let lo = max(0.0, min(t0, t1));
            let hi = min(1.0, max(t0, t1));
            if lo > hi { return null; }
            return self.a + r * lo;
        }
        let t = perpDot(qp, s) / denom;
        let u = perpDot(qp, r) / denom;
        if t < 0.0 || t > 1.0 || u < 0.0 || u > 1.0 { return null; }
        self.a + r * t
    }
}

// perpDot is the 2D cross product: positive when b is counterclockwise of a.
fn perpDot(vec2 a, vec2 b) : f32 { a.x * b.y - a.y * b.x }

// segmentParams finds s and t in [0, 1] minimizing |(p1 + d1 s) - (p2 + d2 t)|,
// given r = p1 - p2 (Ericson, Real-Time Collision Detection 5.1.9).
priv fn segmentParams<V>(V d1, V d2, V r) : (f32, f32) {
    let a = d1.dot(d1);
    let e = d2.dot(d2);
    let f = d2.dot(r);
    if a <= 0.0 && e <= 0.0 { return (0.0, 0.0); }
    if a <= 0.0 { return (0.0, (f / e).clampTo(0.0, 1.0)); }
    let c = d1.dot(r);
    if e <= 0.0 { return ((-c / a).clampTo(0.0, 1.0), 0.0); }
    let b = d1.dot(d2);
    let denom = a * e - b * b;
    var f32 s = 0.0;
    if denom != 0.0 { s = ((b * f - c * e) / denom).clampTo(0.0, 1.0); }
    var t = (b * s + f) / e;
    if t < 0.0 {
        t = 0.0;
        s = (-c / a).clampTo(0.0, 1.0);
    } else if t > 1.0 {
        t = 1.0;
        s = ((b - c) / a).clampTo(0.0, 1.0);
    }
    (s, t)
}

// ---------------------------------------------------------------- Aabb3

impl Aabb3 {
    fn new(vec3 min, vec3 max) : Aabb3 { Aabb3 { min: min, max: max } }
    fn around(vec3 center, vec3 half) : Aabb3 { Aabb3 { min: center - half, max: center + half } }

    fn of(view List<vec3> points) : Aabb3 {
        if points.len == 0 { return Aabb3 { min: vec3(0), max: vec3(0) }; }
        var lo = points[0];
        var hi = points[0];
        for p in points {
            lo = lo.min(p);
            hi = hi.max(p);
        }
        Aabb3 { min: lo, max: hi }
    }

    fn center(self) : vec3 { (self.min + self.max) * 0.5 }
    fn half(self) : vec3 { (self.max - self.min) * 0.5 }
    fn size(self) : vec3 { self.max - self.min }
    fn volume(self) : f32 { (self.max.x - self.min.x) * (self.max.y - self.min.y) * (self.max.z - self.min.z) }

    fn surfaceArea(self) : f32 {
        let s = self.max - self.min;
        2.0 * (s.x * s.y + s.y * s.z + s.z * s.x)
    }

    // cost is what AabbTree minimizes when it inserts: half the surface area.
    fn cost(self) : f32 {
        let s = self.max - self.min;
        s.x * s.y + s.y * s.z + s.z * s.x
    }

    fn contains(self, vec3 p) : bool {
        p.x >= self.min.x && p.x <= self.max.x && p.y >= self.min.y && p.y <= self.max.y && p.z >= self.min.z && p.z <= self.max.z
    }

    fn contains(self, Aabb3 o) : bool {
        o.min.x >= self.min.x && o.max.x <= self.max.x && o.min.y >= self.min.y && o.max.y <= self.max.y
            && o.min.z >= self.min.z && o.max.z <= self.max.z
    }

    fn overlaps(self, Aabb3 o) : bool {
        self.min.x <= o.max.x && o.min.x <= self.max.x && self.min.y <= o.max.y && o.min.y <= self.max.y
            && self.min.z <= o.max.z && o.min.z <= self.max.z
    }

    fn overlaps(self, Sphere s) : bool { s.overlaps(self) }

    fn union(self, Aabb3 o) : Aabb3 { Aabb3 { min: self.min.min(o.min), max: self.max.max(o.max) } }
    fn grown(self, f32 m) : Aabb3 { Aabb3 { min: self.min - m, max: self.max + m } }
    fn closestPoint(self, vec3 p) : vec3 { p.max(self.min).min(self.max) }

    fn cellSpan(self, f32 inv) : (ivec3, ivec3) {
        (ivec3(i32(floorInt(self.min.x * inv)), i32(floorInt(self.min.y * inv)), i32(floorInt(self.min.z * inv))),
            ivec3(i32(floorInt(self.max.x * inv)), i32(floorInt(self.max.y * inv)), i32(floorInt(self.max.z * inv))))
    }
}

// ---------------------------------------------------------------- Sphere

impl Sphere {
    fn new(vec3 center, f32 radius) : Sphere { Sphere { center: center, radius: radius } }

    fn contains(self, vec3 p) : bool { (p - self.center).lengthSq <= self.radius * self.radius }

    fn overlaps(self, Sphere o) : bool {
        let r = self.radius + o.radius;
        (o.center - self.center).lengthSq <= r * r
    }

    fn overlaps(self, Aabb3 b) : bool {
        (b.closestPoint(self.center) - self.center).lengthSq <= self.radius * self.radius
    }

    fn overlaps(self, Capsule3 c) : bool { c.overlaps(self) }

    fn bounds(self) : Aabb3 { Aabb3 { min: self.center - self.radius, max: self.center + self.radius } }

    fn closestPoint(self, vec3 p) : vec3 {
        let d = p - self.center;
        let l2 = d.lengthSq;
        if l2 <= self.radius * self.radius { return p; }
        self.center + d * (self.radius / core.fsqrt(l2))
    }
}

// ---------------------------------------------------------------- Capsule3

impl Capsule3 {
    fn new(vec3 a, vec3 b, f32 radius) : Capsule3 { Capsule3 { a: a, b: b, radius: radius } }

    fn segment(self) : Segment3 { Segment3 { a: self.a, b: self.b } }

    fn overlaps(self, Capsule3 o) : bool {
        let (p, q) = self.segment().closestPoints(o.segment());
        let r = self.radius + o.radius;
        (q - p).lengthSq <= r * r
    }

    fn overlaps(self, Sphere s) : bool {
        let r = self.radius + s.radius;
        (self.segment().closestPoint(s.center) - s.center).lengthSq <= r * r
    }

    fn contains(self, vec3 p) : bool {
        (self.segment().closestPoint(p) - p).lengthSq <= self.radius * self.radius
    }

    fn bounds(self) : Aabb3 {
        Aabb3 { min: self.a.min(self.b) - self.radius, max: self.a.max(self.b) + self.radius }
    }
}

// ---------------------------------------------------------------- Segment3

impl Segment3 {
    fn new(vec3 a, vec3 b) : Segment3 { Segment3 { a: a, b: b } }

    fn closestPoint(self, vec3 p) : vec3 {
        let ab = self.b - self.a;
        let l2 = ab.lengthSq;
        if l2 <= 0.0 { return self.a; }
        self.a + ab * ((p - self.a).dot(ab) / l2).clampTo(0.0, 1.0)
    }

    fn closestPoints(self, Segment3 o) : (vec3, vec3) {
        let (s, t) = segmentParams(self.b - self.a, o.b - o.a, self.a - o.a);
        (self.a + (self.b - self.a) * s, o.a + (o.b - o.a) * t)
    }
}

// ---------------------------------------------------------------- Triangle

impl Triangle {
    fn new(vec3 a, vec3 b, vec3 c) : Triangle { Triangle { a: a, b: b, c: c } }

    // normal is the unit normal, counterclockwise winding facing it.
    fn normal(self) : vec3 { (self.b - self.a).cross(self.c - self.a).normalized }

    fn bounds(self) : Aabb3 {
        Aabb3 { min: self.a.min(self.b).min(self.c), max: self.a.max(self.b).max(self.c) }
    }

    // closestPoint is the point of the triangle nearest p, found by the
    // Voronoi region p is in (Ericson 5.1.5).
    fn closestPoint(self, vec3 p) : vec3 {
        let ab = self.b - self.a;
        let ac = self.c - self.a;
        let ap = p - self.a;
        let d1 = ab.dot(ap);
        let d2 = ac.dot(ap);
        if d1 <= 0.0 && d2 <= 0.0 { return self.a; }
        let bp = p - self.b;
        let d3 = ab.dot(bp);
        let d4 = ac.dot(bp);
        if d3 >= 0.0 && d4 <= d3 { return self.b; }
        let vc = d1 * d4 - d3 * d2;
        if vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0 { return self.a + ab * (d1 / (d1 - d3)); }
        let cp = p - self.c;
        let d5 = ab.dot(cp);
        let d6 = ac.dot(cp);
        if d6 >= 0.0 && d5 <= d6 { return self.c; }
        let vb = d5 * d2 - d1 * d6;
        if vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0 { return self.a + ac * (d2 / (d2 - d6)); }
        let va = d3 * d6 - d5 * d4;
        if va <= 0.0 && d4 - d3 >= 0.0 && d5 - d6 >= 0.0 {
            return self.b + (self.c - self.b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)));
        }
        let k = 1.0 / (va + vb + vc);
        self.a + ab * (vb * k) + ac * (vc * k)
    }
}

// ---------------------------------------------------------------- Plane

impl Plane {
    // new makes the plane through point with the given normal.
    fn new(vec3 normal, vec3 point) : Plane {
        let n = normal.normalized;
        Plane { normal: n, d: n.dot(point) }
    }

    // through is the plane of a triangle, its normal by counterclockwise winding.
    fn through(vec3 a, vec3 b, vec3 c) : Plane {
        let n = (b - a).cross(c - a).normalized;
        Plane { normal: n, d: n.dot(a) }
    }

    // distance is signed: positive on the side the normal points to.
    fn distance(self, vec3 p) : f32 { self.normal.dot(p) - self.d }

    fn closestPoint(self, vec3 p) : vec3 { p - self.normal * self.distance(p) }

    fn overlaps(self, Sphere s) : bool { core.fabs(self.distance(s.center)) <= s.radius }

    fn overlaps(self, Aabb3 b) : bool {
        let c = b.center();
        let e = b.half();
        let r = e.x * core.fabs(self.normal.x) + e.y * core.fabs(self.normal.y) + e.z * core.fabs(self.normal.z);
        core.fabs(self.distance(c)) <= r
    }
}

// floorInt is floor(x) as an int; x must fit in one.
priv fn floorInt(f32 x) : int {
    let i = int(x);
    f32(i) > x ? i - 1 : i
}
