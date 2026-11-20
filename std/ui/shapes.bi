// Shapes: what a theme or a custom widget draws with, as Dear ImGui's
// ImDrawList does. Rounded rectangles (any corners), outlines, gradients,
// circles, polylines, convex polygons and drop shadows, all as triangles
// with per-vertex colour, so they draw the same on the GPU and the CPU.
//
// Edges are anti-aliased the way ImGui's are: a shape's outline gets a
// one-pixel fringe whose outer edge is transparent, and the rasterizer
// blends across it. Soft shadows are rings that fade outward. Plain
// rectangles (no rounding) stay exact quads, pixel for pixel.
//
// Arcs use this file's own sine and cosine, in plain arithmetic, so the
// same frame gives the same pixels on every platform.

// Corners picks which corners of a rectangle are rounded.
struct Corners {
    bool topLeft = true;
    bool topRight = true;
    bool bottomRight = true;
    bool bottomLeft = true;
}

impl Corners {
    fn all() : Corners { Corners {} }
    fn none() : Corners { Corners { topLeft: false, topRight: false, bottomRight: false, bottomLeft: false } }
    fn top() : Corners { Corners { bottomRight: false, bottomLeft: false } }
    fn bottom() : Corners { Corners { topLeft: false, topRight: false } }
    fn left() : Corners { Corners { topRight: false, bottomRight: false } }
    fn right() : Corners { Corners { topLeft: false, bottomLeft: false } }
    fn any(view self) : bool { self.topLeft || self.topRight || self.bottomRight || self.bottomLeft }
}

// hex is a colour written 0xRRGGBB, with an alpha from 0 to 1:
// ui.hex(0x6f8fe6), ui.hex(0x000000, 0.5).
fn hex(int rgb, f32 alpha = 1.0) : Rgba8 {
    rgba((rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff, int((alpha * 255.0).round()))
}

// mixColor is a + (b - a) * t, alpha included.
fn mixColor(Rgba8 a, Rgba8 b, f32 t) : Rgba8 {
    rgba(mixByte(a.r, b.r, t), mixByte(a.g, b.g, t), mixByte(a.b, b.b, t), mixByte(a.a, b.a, t))
}

// withAlpha is c with its alpha set to a, from 0 to 1.
fn withAlpha(Rgba8 c, f32 a) : Rgba8 { Rgba8.new(c.r, c.g, c.b, u8.clamp(int((a * 255.0).round()))) }

priv fn mixByte(u8 a, u8 b, f32 t) : int { int((f32(a) + (f32(b) - f32(a)) * t).round()) }

priv fn faded(Rgba8 c) : Rgba8 { Rgba8.new(c.r, c.g, c.b, 0) }

priv fn scaledAlpha(Rgba8 c, f32 k) : Rgba8 { Rgba8.new(c.r, c.g, c.b, u8.clamp(int((f32(c.a) * k).round()))) }

// at is a shape's vertex at p, snapped to the 1/16-pixel grid: the
// coarsest that GPUs rasterize on (Vulkan's minimum subpixel precision)
// and the CPU renderer's. A fringe vertex off the grid would put an
// anti-aliased edge a little differently on each, and on the grid they
// all draw the same pixels.
priv fn at(vec2 p, Rgba8 c) : gfx.UiVertex {
    let w = white();
    vtx((p.x * 16.0).round() / 16.0, (p.y * 16.0).round() / 16.0, w.x, w.y, c)
}

// sinQ and cosQ are sine and cosine for 0 <= x <= pi/2, as polynomials
// in f64 (error below 1e-9 there).
priv fn sinQ(f64 x) : f64 {
    let x2 = x * x;
    x * (1.0 - x2 / 6.0 * (1.0 - x2 / 20.0 * (1.0 - x2 / 42.0 * (1.0 - x2 / 72.0 * (1.0 - x2 / 110.0 * (1.0 - x2 / 156.0))))))
}

priv fn cosQ(f64 x) : f64 {
    let x2 = x * x;
    1.0 - x2 / 2.0 * (1.0 - x2 / 12.0 * (1.0 - x2 / 30.0 * (1.0 - x2 / 56.0 * (1.0 - x2 / 90.0 * (1.0 - x2 / 132.0)))))
}

// arcSegments is how many straight pieces a quarter circle of radius r
// takes for the curve to stay within a fifth of a pixel.
fn arcSegments(f32 r) : int {
    if r <= 0.0 { return 1; }
    clamp(int((1.25 * r.sqrt()).ceil()), 2, 64)
}

// roundRectPath is the outline of r with rounded corners, clockwise on
// screen from the top-left corner's left end. A corner that is not
// rounded is one point. With segs > 0 every corner has segs + 1 points
// even when its radius is 0, so outlines of different sizes pair up
// point for point (for shadow rings).
fn roundRectPath(Rect r, f32 rounding, Corners corners, int segs = 0) : List<vec2> {
    var rad = min(rounding, min(r.w, r.h) * 0.5);
    if rad < 0.0 { rad = 0.0; }
    let n = segs > 0 ? segs : arcSegments(rad);
    var pts = List<vec2>();
    let x0 = r.x;
    let y0 = r.y;
    let x1 = r.right();
    let y1 = r.bottom();
    for c in 0..4 {
        let round = match c {
            0 => corners.topLeft,
            1 => corners.topRight,
            2 => corners.bottomRight,
            _ => corners.bottomLeft,
        };
        let cr = round ? rad : 0.0;
        // the corner's centre
        let cx = c == 0 || c == 3 ? x0 + cr : x1 - cr;
        let cy = c == 0 || c == 1 ? y0 + cr : y1 - cr;
        if cr <= 0.0 && segs <= 0 {
            ref pts.push(vec2(cx, cy));
            continue;
        }
        for k in 0..(n + 1) {
            let u = f64(k) / f64(n) * (PI * 0.5);
            let cu = f32(cosQ(u)) * cr;
            let su = f32(sinQ(u)) * cr;
            let p = match c {
                0 => vec2(cx - cu, cy - su),        // left to top
                1 => vec2(cx + su, cy - cu),        // top to right
                2 => vec2(cx + cu, cy + su),        // right to bottom
                _ => vec2(cx - su, cy + cu),        // bottom to left
            };
            ref pts.push(p);
        }
    }
    pts
}

// circlePath is a circle's outline, clockwise on screen.
fn circlePath(vec2 center, f32 radius) : List<vec2> {
    roundRectPath(Rect.new(center.x - radius, center.y - radius, 2.0 * radius, 2.0 * radius), radius, Corners {})
}

// tidy is the indices of the points of a path to keep: repeated points
// (and a last point equal to the first) dropped, and a closed path made
// clockwise on screen.
priv fn tidy(view List<vec2> pts, bool closed) : List<int> {
    var out = List<int>();
    for i in 0..pts.len() {
        let n = out.len();
        if n == 0 || (pts[i] - pts[out[n - 1]]).lengthSq > 1e-6 { ref out.push(i); }
    }
    if closed && out.len() > 1 && (pts[out[0]] - pts[out[out.len() - 1]]).lengthSq <= 1e-6 { ref out.pop(); }
    if closed && out.len() >= 3 {
        var area = 0.0;
        for k in 0..out.len() {
            let a = pts[out[k]];
            let b = pts[out[(k + 1) % out.len()]];
            area += a.x * b.y - b.x * a.y;
        }
        if area < 0.0 {
            var rev = List<int>();
            var k = out.len() - 1;
            while k >= 0 {
                ref rev.push(out[k]);
                k -= 1;
            }
            return rev;
        }
    }
    out
}

priv fn pick(view List<vec2> pts, view List<int> idx) : List<vec2> {
    var out = List<vec2>();
    for i in idx { ref out.push(pts[i]); }
    out
}

// edgeNormal is the outward normal of edge a -> b of a clockwise path.
priv fn edgeNormal(vec2 a, vec2 b) : vec2 {
    let d = b - a;
    let len = d.length;
    len <= 0.0 ? vec2(0.0, 0.0) : vec2(d.y / len, -d.x / len)
}

// miters are the vertex normals of a path, scaled so an offset of 1
// moves each edge out by 1 (ImGui's, capped at sharp corners).
priv fn miters(view List<vec2> p, bool closed) : List<vec2> {
    let n = p.len();
    var edges = List<vec2>();
    let ne = closed ? n : n - 1;
    for i in 0..ne { ref edges.push(edgeNormal(p[i], p[(i + 1) % n])); }
    var out = List<vec2>();
    for i in 0..n {
        var n0 = vec2(0.0, 0.0);
        var n1 = vec2(0.0, 0.0);
        if closed {
            n0 = edges[(i + ne - 1) % ne];
            n1 = edges[i];
        } else {
            n0 = edges[i == 0 ? 0 : i - 1];
            n1 = edges[i == ne ? ne - 1 : i];
        }
        var dm = (n0 + n1) * 0.5;
        let d2 = dm.lengthSq;
        if d2 > 0.000001 { dm = dm * min(1.0 / d2, 100.0); }
        ref out.push(dm);
    }
    out
}

impl DrawList {
    // quadColors adds a rectangle with a colour at each corner, clockwise
    // from the top left: a gradient with no rounding.
    fn quadColors(ref self, Rect r, Rgba8 tl, Rgba8 tr, Rgba8 br, Rgba8 bl) {
        if r.w <= 0.0 || r.h <= 0.0 || !r.overlaps(self.clip()) { return; }
        let w = white();
        let b = ref self.reserve(6);
        ref self.vertices.push(vtx(r.x, r.y, w.x, w.y, tl));
        ref self.vertices.push(vtx(r.right(), r.y, w.x, w.y, tr));
        ref self.vertices.push(vtx(r.right(), r.bottom(), w.x, w.y, br));
        ref self.vertices.push(vtx(r.x, r.bottom(), w.x, w.y, bl));
        ref self.indices.push(b);
        ref self.indices.push(b + 1);
        ref self.indices.push(b + 2);
        ref self.indices.push(b);
        ref self.indices.push(b + 2);
        ref self.indices.push(b + 3);
    }

    // fillPolyColors fills a convex polygon with an anti-aliased edge, a
    // colour per point (the same length as pts).
    fn fillPolyColors(ref self, view List<vec2> pts, view List<Rgba8> cols) {
        if pts.len() < 3 { return; }
        let idx = tidy(pts, true);
        let n = idx.len();
        if n < 3 { return; }
        let p = pick(pts, idx);
        var c = List<Rgba8>();
        for i in idx { ref c.push(cols[i]); }
        let dm = miters(p, true);
        let w = white();
        let base = ref self.reserve(3 * (n - 2) + 6 * n);
        for i in 0..n {
            let q = p[i] - dm[i] * 0.5;
            ref self.vertices.push(at(q, c[i]));
        }
        for i in 0..n {
            let q = p[i] + dm[i] * 0.5;
            ref self.vertices.push(at(q, faded(c[i])));
        }
        let un = u32(n);
        for i in 1..(n - 1) {
            ref self.indices.push(base);
            ref self.indices.push(base + u32(i));
            ref self.indices.push(base + u32(i + 1));
        }
        for i in 0..n {
            let j = u32((i + 1) % n);
            let a = u32(i);
            ref self.indices.push(base + a);
            ref self.indices.push(base + j);
            ref self.indices.push(base + un + j);
            ref self.indices.push(base + a);
            ref self.indices.push(base + un + j);
            ref self.indices.push(base + un + a);
        }
    }

    // fillPoly fills a convex polygon, edges anti-aliased.
    fn fillPoly(ref self, view List<vec2> pts, Rgba8 c) {
        if c.a == 0 { return; }
        var cols = List<Rgba8>();
        for p in pts { ref cols.push(c); }
        ref self.fillPolyColors(pts, cols);
    }

    // stroke draws a polyline thickness pixels wide, anti-aliased; closed
    // joins the last point to the first.
    fn stroke(ref self, view List<vec2> pts, Rgba8 c, f32 thickness = 1.0, bool closed = false) {
        if c.a == 0 || thickness <= 0.0 { return; }
        let p = pick(pts, tidy(pts, closed));
        let n = p.len();
        if n < 2 { return; }
        let dm = miters(p, closed);
        let w = white();
        let ne = closed ? n : n - 1;
        // a line thinner than a pixel is a pixel-wide line, fainter
        let col = thickness < 1.0 ? scaledAlpha(c, thickness) : c;
        let half = max(thickness - 1.0, 0.0) * 0.5;
        let clear = faded(col);
        // per point: outer left, core left, core right, outer right
        let base = ref self.reserve(ne * 18);
        for i in 0..n {
            let a = p[i] + dm[i] * (half + 1.0);
            let b = p[i] + dm[i] * half;
            let e = p[i] - dm[i] * half;
            let f = p[i] - dm[i] * (half + 1.0);
            ref self.vertices.push(at(a, clear));
            ref self.vertices.push(at(b, col));
            ref self.vertices.push(at(e, col));
            ref self.vertices.push(at(f, clear));
        }
        for i in 0..ne {
            let s = base + u32(i * 4);
            let t = base + u32(((i + 1) % n) * 4);
            for k in 0..3 {
                let uk = u32(k);
                ref self.indices.push(s + uk);
                ref self.indices.push(t + uk);
                ref self.indices.push(t + uk + 1);
                ref self.indices.push(s + uk);
                ref self.indices.push(t + uk + 1);
                ref self.indices.push(s + uk + 1);
            }
        }
    }

    // fillRect fills r with rounded corners, anti-aliased; with no
    // rounding it is the exact quad of rect.
    fn fillRect(ref self, Rect r, Rgba8 c, f32 rounding = 0.0, Corners corners = Corners {}) {
        if rounding < 0.5 || !corners.any() {
            ref self.rect(r, c);
            return;
        }
        if r.w <= 0.0 || r.h <= 0.0 || c.a == 0 || !r.shrink(-1.0).overlaps(self.clip()) { return; }
        ref self.fillPoly(roundRectPath(r, rounding, corners), c);
    }

    // strokeRect outlines r inside its edge, thickness pixels wide; with no
    // rounding it is the exact border.
    fn strokeRect(ref self, Rect r, Rgba8 c, f32 rounding = 0.0, f32 thickness = 1.0, Corners corners = Corners {}) {
        if rounding < 0.5 || !corners.any() {
            ref self.border(r, c, thickness);
            return;
        }
        if r.w <= 0.0 || r.h <= 0.0 || c.a == 0 || !r.shrink(-1.0).overlaps(self.clip()) { return; }
        let h = thickness * 0.5;
        ref self.stroke(roundRectPath(r.shrink(h), max(rounding - h, 0.0), corners), c, thickness, true);
    }

    // fillRectGradient fills r from one colour to another, top to bottom
    // (or left to right), with rounded corners.
    fn fillRectGradient(ref self, Rect r, Rgba8 from, Rgba8 to, bool horizontal = false, f32 rounding = 0.0, Corners corners = Corners {}) {
        if rounding < 0.5 || !corners.any() {
            if horizontal { ref self.quadColors(r, from, to, to, from); } else { ref self.quadColors(r, from, from, to, to); }
            return;
        }
        if r.w <= 0.0 || r.h <= 0.0 || !r.shrink(-1.0).overlaps(self.clip()) { return; }
        let pts = roundRectPath(r, rounding, corners);
        var cols = List<Rgba8>();
        for p in pts {
            let t = horizontal ? (p.x - r.x) / r.w : (p.y - r.y) / r.h;
            ref cols.push(mixColor(from, to, t.clampTo(0.0, 1.0)));
        }
        ref self.fillPolyColors(pts, cols);
    }

    fn fillCircle(ref self, vec2 center, f32 radius, Rgba8 c) {
        if radius <= 0.0 { return; }
        ref self.fillPoly(circlePath(center, radius), c);
    }

    // strokeCircle outlines a circle, the line centred on its radius.
    fn strokeCircle(ref self, vec2 center, f32 radius, Rgba8 c, f32 thickness = 1.0) {
        if radius <= 0.0 { return; }
        ref self.stroke(circlePath(center, radius), c, thickness, true);
    }

    // shadow draws a drop shadow for a box r: offset by (dx, dy), grown by
    // spread, and blurred over blur pixels (0 for a hard shadow), with the
    // box's corner rounding. hollow leaves out the shadow's solid middle,
    // for a see-through box: only its blurred edge shows through.
    fn shadow(ref self, Rect r, Rgba8 c, f32 blur = 8.0, f32 dx = 0.0, f32 dy = 0.0, f32 rounding = 0.0, f32 spread = 0.0, bool hollow = false) {
        if c.a == 0 { return; }
        let box = Rect.new(r.x + dx - spread, r.y + dy - spread, r.w + 2.0 * spread, r.h + 2.0 * spread);
        let rad = rounding > 0.0 ? rounding + spread : 0.0;
        if blur <= 0.0 {
            if !hollow { ref self.fillRect(box, c, rad); }
            return;
        }
        if !box.shrink(-blur).overlaps(self.clip()) { return; }
        // rings from blur/2 inside the edge to blur/2 outside, fading out
        // along a smoothstep, each a rounded outline with the same points;
        // hollow leaves out the solid middle, so a see-through box shows
        // only the shadow's edge through it
        let steps = clamp(int((blur * 0.5).ceil()), 2, 8);
        let segs = arcSegments(rad + blur * 0.5);
        let w = white();
        var rings = List<List<vec2>>();
        var alphas = List<f32>();
        for k in 0..(steps + 1) {
            let e = -blur * 0.5 + blur * f32(k) / f32(steps);
            let rr = Rect.new(box.x - e, box.y - e, max(box.w + 2.0 * e, 0.0), max(box.h + 2.0 * e, 0.0));
            ref rings.push(roundRectPath(rr, max(rad + e, 0.0), Corners {}, segs));
            let t = f32(k) / f32(steps);
            ref alphas.push(1.0 - t * t * (3.0 - 2.0 * t));
        }
        let np = rings[0].len();
        let ni = (hollow ? 0 : 3 * (np - 2)) + 6 * np * steps;
        let base = ref self.reserve(ni);
        for k in 0..(steps + 1) {
            let col = scaledAlpha(c, alphas[k]);
            for p in rings[k] { ref self.vertices.push(at(p, col)); }
        }
        if !hollow {
            for i in 1..(np - 1) {
                ref self.indices.push(base);
                ref self.indices.push(base + u32(i));
                ref self.indices.push(base + u32(i + 1));
            }
        }
        for k in 0..steps {
            let s = base + u32(k * np);
            let t = base + u32((k + 1) * np);
            for i in 0..np {
                let a = u32(i);
                let b = u32((i + 1) % np);
                ref self.indices.push(s + a);
                ref self.indices.push(s + b);
                ref self.indices.push(t + b);
                ref self.indices.push(s + a);
                ref self.indices.push(t + b);
                ref self.indices.push(t + a);
            }
        }
    }
}
