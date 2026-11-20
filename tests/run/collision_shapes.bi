// std.collision: overlap tests, closest points, ray casts, segments,
// point-in-polygon and SAT. Results print as integers (thousandths) so
// the output is the same on every OS and optimization level.
import std.collision;

fn q(f32 v) : int {
    let s = v * 1000.0;
    int(s < 0.0 ? s - 0.5 : s + 0.5)
}

fn v2(vec2 v) : str { "({q(v.x)}, {q(v.y)})" }
fn v3(vec3 v) : str { "({q(v.x)}, {q(v.y)}, {q(v.z)})" }

fn hit2(collision.Hit2? h) : str {
    if h == null { return "miss"; }
    "t {q(h.t)} n {v2(h.normal)}"
}

fn hit3(collision.Hit3? h) : str {
    if h == null { return "miss"; }
    "t {q(h.t)} n {v3(h.normal)} uv {q(h.u)} {q(h.v)}"
}

fn moved(List<vec2> poly, vec2 by) : List<vec2> {
    var List<vec2> out = [];
    for p in poly { ref out.push(p + by); }
    out
}

fn main() {
    // 2D overlaps
    let box = collision.Aabb2.new(vec2(0, 0), vec2(4, 2));
    let c1 = collision.Circle.new(vec2(5, 1), 1.0);
    let c2 = collision.Circle.new(vec2(5.5, 3), 1.0);
    let cap = collision.Capsule2.new(vec2(-1, 4), vec2(6, 4), 0.5);
    print("aabb: overlaps {box.overlaps(collision.Aabb2.new(vec2(4, 2), vec2(5, 3)))} {box.overlaps(collision.Aabb2.new(vec2(4.1, 0), vec2(5, 1)))} contains {box.contains(vec2(1, 1))} {box.contains(collision.Aabb2.new(vec2(1, 1), vec2(5, 1)))}");
    print("aabb: center {v2(box.center())} half {v2(box.half())} area {q(box.area())} perimeter {q(box.perimeter())} closest {v2(box.closestPoint(vec2(7, -3)))}");
    print("circle: box {c1.overlaps(box)} {c2.overlaps(box)} circle {c1.overlaps(c2)} capsule {c2.overlaps(cap)} {c1.overlaps(cap)}");
    print("circle: closest {v2(c1.closestPoint(vec2(9, 1)))} bounds {v2(c1.bounds().min)} {v2(c1.bounds().max)}");
    let cap2 = collision.Capsule2.new(vec2(2, 6), vec2(2, 4.9), 0.5);
    let cap3 = collision.Capsule2.new(vec2(3, 6), vec2(3, 5.1), 0.5);
    print("capsule2: {cap.overlaps(cap2)} {cap.overlaps(cap3)} contains {cap.contains(vec2(-1.3, 4.3))} {cap.contains(vec2(-1.4, 4.4))}");

    // 3D overlaps
    let b3 = collision.Aabb3.new(vec3(-1), vec3(1));
    let s1 = collision.Sphere.new(vec3(1.5, 1.5, 0), 0.8);
    let s2 = collision.Sphere.new(vec3(1.6, 1.6, 1.6), 1.0);
    let k1 = collision.Capsule3.new(vec3(-2, 0, 3), vec3(2, 0, 3), 0.5);
    let k2 = collision.Capsule3.new(vec3(0, -2, 4.2), vec3(0, 2, 4.2), 0.6);
    let k3 = collision.Capsule3.new(vec3(0, -2, 4.2), vec3(0, 2, 4.2), 0.7);
    print("sphere: box {s1.overlaps(b3)} {s2.overlaps(b3)} sphere {s1.overlaps(s2)} capsule {k1.overlaps(k2)} {k1.overlaps(k3)} {k1.overlaps(collision.Sphere.new(vec3(3, 0.3, 3), 0.6))}");
    print("aabb3: volume {q(b3.volume())} area {q(b3.surfaceArea())} closest {v3(b3.closestPoint(vec3(0.5, 3, -9)))}");
    let pl = collision.Plane.new(vec3(0, 2, 0), vec3(0, 1, 0));
    print("plane: d {q(pl.d)} dist {q(pl.distance(vec3(3, 4, 5)))} closest {v3(pl.closestPoint(vec3(3, 4, 5)))} sphere {pl.overlaps(s1)} {pl.overlaps(collision.Sphere.new(vec3(0, 3, 0), 1.5))} box {pl.overlaps(b3)} {pl.overlaps(collision.Aabb3.new(vec3(0, 1.5, 0), vec3(1, 2, 1)))}");
    let tp = collision.Plane.through(vec3(0, 0, 0), vec3(1, 0, 0), vec3(0, 1, 0));
    print("plane through: n {v3(tp.normal)} d {q(tp.d)}");

    // closest points on a triangle, one per Voronoi region
    let tri = collision.Triangle.new(vec3(0, 0, 0), vec3(4, 0, 0), vec3(0, 4, 0));
    let probes = [vec3(-1, -1, 1), vec3(5, -1, 0), vec3(-1, 5, 2), vec3(2, -3, 0), vec3(-2, 2, 0), vec3(3, 3, 1), vec3(1, 1, 5)];
    var StrBuf sb = StrBuf.new();
    for p in probes { ref sb.write(v3(tri.closestPoint(p))); ref sb.write(" "); }
    print("triangle: {ref sb.take()}normal {v3(tri.normal())}");

    // segments
    let sa = collision.Segment2.new(vec2(0, 0), vec2(4, 4));
    let pts = [
        sa.intersect(collision.Segment2.new(vec2(0, 4), vec2(4, 0))),
        sa.intersect(collision.Segment2.new(vec2(0, 4), vec2(1, 3))),
        sa.intersect(collision.Segment2.new(vec2(1, 0), vec2(5, 4))),
        sa.intersect(collision.Segment2.new(vec2(3, 3), vec2(6, 6))),
        sa.intersect(collision.Segment2.new(vec2(-2, -2), vec2(-1, -1))),
        sa.intersect(collision.Segment2.new(vec2(4, 4), vec2(5, 0))),
    ];
    var StrBuf sp = StrBuf.new();
    for p in pts {
        if p == null { ref sp.write("none "); } else { ref sp.write(v2(p)); ref sp.write(" "); }
    }
    print("segment intersect: {ref sp.take()}");
    let (p1, p2) = collision.Segment3.new(vec3(0, 0, 0), vec3(2, 0, 0)).closestPoints(collision.Segment3.new(vec3(1, 1, 1), vec3(1, 3, 1)));
    let (p3, p4) = sa.closestPoints(collision.Segment2.new(vec2(5, 0), vec2(6, -2)));
    print("segment closest: {v3(p1)} {v3(p2)} {v2(p3)} {v2(p4)} point {v2(sa.closestPoint(vec2(4, 0)))}");

    // rays in 2D
    let r = collision.Ray2.new(vec2(-2, 1), vec2(1, 0));
    print("ray2 box: {hit2(r.cast(box))} | down {hit2(collision.Ray2.new(vec2(1, 5), vec2(0, -2)).cast(box))} | inside {hit2(collision.Ray2.new(vec2(1, 1), vec2(1, 1)).cast(box))} | away {hit2(collision.Ray2.new(vec2(-2, 1), vec2(-1, 0)).cast(box))} | short {hit2(r.cast(box, 1.5))}");
    print("ray2 circle: {hit2(r.cast(c1))} | miss {hit2(collision.Ray2.new(vec2(-2, 3), vec2(1, 0)).cast(c1))} | segment {hit2(r.cast(collision.Segment2.new(vec2(1, -1), vec2(2, 3))))}");

    // rays in 3D
    let r3 = collision.Ray3.new(vec3(-5, 0.5, 0.25), vec3(1, 0, 0));
    print("ray3 box: {hit3(r3.cast(b3))} | diagonal {hit3(collision.Ray3.new(vec3(3, 3, 3), vec3(-1, -1, -1)).cast(b3))} | miss {hit3(collision.Ray3.new(vec3(-5, 2, 0), vec3(1, 0, 0)).cast(b3))}");
    print("ray3 sphere: {hit3(r3.cast(collision.Sphere.new(vec3(0, 0, 0), 1.0)))} | inside {hit3(collision.Ray3.new(vec3(0), vec3(0, 1, 0)).cast(collision.Sphere.new(vec3(0), 1.0)))}");
    print("ray3 plane: {hit3(collision.Ray3.new(vec3(0, 5, 0), vec3(0, -2, 0)).cast(pl))} | parallel {hit3(collision.Ray3.new(vec3(0, 5, 0), vec3(1, 0, 0)).cast(pl))} | behind {hit3(collision.Ray3.new(vec3(0, 5, 0), vec3(0, 1, 0)).cast(pl))}");
    print("ray3 triangle: {hit3(collision.Ray3.new(vec3(1, 1, 5), vec3(0, 0, -1)).cast(tri))} | back {hit3(collision.Ray3.new(vec3(1, 2, -5), vec3(0, 0, 1)).cast(tri))} | outside {hit3(collision.Ray3.new(vec3(3, 3, 5), vec3(0, 0, -1)).cast(tri))} | too far {hit3(collision.Ray3.new(vec3(1, 1, 5), vec3(0, 0, -1)).cast(tri, 4.0))}");

    // polygons
    let List<vec2> star = [vec2(0, 0), vec2(4, 0), vec2(4, 4), vec2(2, 1), vec2(0, 4)];
    print("polygon: {collision.pointInPolygon(star, vec2(1, 1))} {collision.pointInPolygon(star, vec2(2, 3))} {collision.pointInPolygon(star, vec2(3.5, 3))} {collision.pointInPolygon(star, vec2(5, 1))} closest {v2(collision.closestPointOnPolygon(star, vec2(2, 3)))}");
    let List<vec2> sq = [vec2(0, 0), vec2(2, 0), vec2(2, 2), vec2(0, 2)];
    let List<vec2> tri2 = [vec2(1.5, 1), vec2(4, 0), vec2(4, 3)];
    let List<vec2> inner = [vec2(0.5, 0.2), vec2(1, 0.2), vec2(1, 0.7)];
    let cases = [moved(sq, vec2(1.5, 0.5)), moved(sq, vec2(2, 0)), moved(sq, vec2(0.25, -1.8)), tri2, inner, moved(sq, vec2(-1.9, 1.9))];
    for c in cases {
        let ct = collision.sat(sq, c);
        if ct == null {
            print("sat: apart");
        } else {
            // moving the first polygon by the MTV must leave them touching, not overlapping
            let after = collision.sat(moved(sq, ct.mtv() * 1.001), c);
            print("sat: normal {v2(ct.normal)} depth {q(ct.depth)} mtv {v2(ct.mtv())} separated after {after == null}");
        }
    }
}
