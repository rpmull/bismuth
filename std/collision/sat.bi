// Polygons: point-in-polygon and the separating axis test.

// Contact2 is how two convex polygons overlap: normal is a unit vector
// pointing from the first toward the second, and depth how far they
// interpenetrate along it. Moving the first by -normal * depth (or the
// second by normal * depth) separates them: the minimum translation vector.
struct Contact2 {
    vec2 normal;
    f32 depth;
}

impl Contact2 {
    // mtv is the translation that moves the first polygon out of the second.
    fn mtv(self) : vec2 { self.normal * -self.depth }
}

// pointInPolygon reports whether p is inside the polygon (any winding,
// convex or not; self-intersecting ones by the even-odd rule). Points
// exactly on an edge may go either way.
fn pointInPolygon(view List<vec2> poly, vec2 p) : bool {
    let n = poly.len;
    if n < 3 { return false; }
    var inside = false;
    var j = n - 1;
    for i in 0..n {
        let a = poly[i];
        let b = poly[j];
        if (a.y > p.y) != (b.y > p.y) {
            let x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y);
            if p.x < x { inside = !inside; }
        }
        j = i;
    }
    inside
}

// sat tests two convex polygons with the separating axis theorem: null
// when some edge normal separates them (touching counts as apart), else
// the contact along the axis of least penetration.
fn sat(view List<vec2> a, view List<vec2> b) : Contact2? {
    if a.len < 2 || b.len < 2 { return null; }
    var best = Contact2 { normal: vec2(0), depth: 3.4e38 };
    if !satAxes(a, a, b, ref best) { return null; }
    if !satAxes(b, a, b, ref best) { return null; }
    best
}

// satAxes tries the edge normals of poly as separating axes for a and b,
// keeping the shallowest overlap in best. It returns false on a gap.
priv fn satAxes(view List<vec2> poly, view List<vec2> a, view List<vec2> b, ref Contact2 best) : bool {
    let n = poly.len;
    var j = n - 1;
    for i in 0..n {
        let e = poly[i] - poly[j];
        j = i;
        let l2 = e.lengthSq;
        if l2 == 0.0 { continue; }
        let axis = vec2(-e.y, e.x) / core.fsqrt(l2);
        let (amin, amax) = project(a, axis);
        let (bmin, bmax) = project(b, axis);
        if amax <= bmin || bmax <= amin { return false; }
        // a can leave b toward -axis or +axis; take the shorter way, which
        // also handles one polygon inside the other
        let depth = min(amax - bmin, bmax - amin);
        if depth < best.depth {
            best.depth = depth;
            best.normal = amax - bmin < bmax - amin ? axis : -axis;
        }
    }
    true
}

priv fn project(view List<vec2> poly, vec2 axis) : (f32, f32) {
    var lo = poly[0].dot(axis);
    var hi = lo;
    for i in 1..poly.len {
        let d = poly[i].dot(axis);
        lo = min(lo, d);
        hi = max(hi, d);
    }
    (lo, hi)
}

// closestPointOnPolygon is the point on the polygon's boundary nearest p.
fn closestPointOnPolygon(view List<vec2> poly, vec2 p) : vec2 {
    let n = poly.len;
    if n == 0 { return p; }
    var best = poly[0];
    var bd = (best - p).lengthSq;
    var j = n - 1;
    for i in 0..n {
        let q = Segment2 { a: poly[j], b: poly[i] }.closestPoint(p);
        let d = (q - p).lengthSq;
        if d < bd {
            bd = d;
            best = q;
        }
        j = i;
    }
    best
}
