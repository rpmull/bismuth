// The glyph rasterizer: exact area coverage, as in font-rs and
// stb_truetype's second rasterizer. Each line segment adds, to the cells
// it crosses, the signed area it covers to its right; a running sum along
// the rows then gives every pixel's coverage, which is anti-aliased with no
// supersampling. Quadratic curves are flattened into lines first, finer
// the more they bend.

// drawable: whether a segment's ends are numbers a slope can be made of. A
// damaged path can have any, and none so far out is a shape's.
priv fn drawable(f32 x0, f32 y0, f32 x1, f32 y1) : bool { x0.abs() + y0.abs() + x1.abs() + y1.abs() < 1.0e15 }

// PixelBox is a part of an image, in pixels.
struct PixelBox {
    int x = 0;
    int y = 0;
    int w = 0;
    int h = 0;
}

// Raster takes the lines of a w x h image and keeps the cells of box, the
// part of it they can touch: a small shape of a large image then costs what
// its own box does, and its pixels are the ones the whole image would have.
struct Raster {
    int w;
    int h;
    PixelBox box;
    priv List<f32> acc;
}

impl Raster {
    fn new(int w, int h) : Raster { Raster.part(w, h, PixelBox { w: w, h: h }) }

    // part keeps only box, inside the image, which must hold everything
    // drawn: what crosses the box's edges counts at them.
    fn part(int w, int h, PixelBox box) : Raster {
        let n = box.w * box.h + box.w + 2;
        var acc = List<f32>.withCapacity(n);
        for i in 0..n { ref acc.push(0.0); }
        Raster { w: w, h: h, box: box, acc: acc }
    }

    // line adds the segment (x0, y0)-(x1, y1), in pixels with y down.
    fn line(ref self, f32 x0, f32 y0, f32 x1, f32 y1) {
        if y0 == y1 || !drawable(x0, y0, x1, y1) { return; }
        var f32 dir = 1.0;
        var ax = x0;
        var ay = y0;
        var bx = x1;
        var by = y1;
        if y0 > y1 {
            dir = -1.0;
            ax = x1;
            ay = y1;
            bx = x0;
            by = y0;
        }
        // wholly above or below; what is left has ends an int can hold
        let top = f32(self.box.y);
        let bottom = f32(self.box.y + self.box.h);
        if by <= top || ay >= bottom { return; }
        let dxdy = (bx - ax) / (by - ay);
        if dxdy.abs() > 1.0e30 { return; }       // as good as level
        var x = ax;
        if ay < top { x += (top - ay) * dxdy; }
        var y = ay < top ? self.box.y : int(ay);
        let yEnd = int(min(by.ceil(), bottom));
        let left = f32(self.box.x);
        let right = f32(self.box.x + self.box.w);
        while y < yEnd {
            let row = (y - self.box.y) * self.box.w - self.box.x;
            let dy = min(f32(y + 1), by) - max(f32(y), ay);
            let xnext = x + dxdy * dy;
            let d = dy * dir;
            // the row's ends, kept inside the box: x steps from row to row
            // and can round a hair past an edge the segment ends on (to -1e-8,
            // or w + 1e-6; far more where the shape is huge), and a piece
            // dropped or written a cell too far would leave the row's
            // contributions not summing to zero, and the running sum would
            // carry the difference into the pixels and rows after it
            let xa = x.clampTo(left, right);
            let xb = xnext.clampTo(left, right);
            let lo = min(xa, xb);
            let hi = max(xa, xb);
            let lof = lo.floor();
            let loi = int(lof);
            let hic = hi.ceil();
            let hii = int(hic);
            if loi >= 0 {
                if hii <= loi + 1 {
                    // within one cell: split by where the segment's middle is
                    let xm = 0.5 * (xa + xb) - lof;
                    self.acc[row + loi] += d - d * xm;
                    self.acc[row + loi + 1] += d * xm;
                } else {
                    let s = 1.0 / (hi - lo);
                    let x0f = lo - lof;
                    let a0 = 0.5 * s * (1.0 - x0f) * (1.0 - x0f);
                    let x1f = hi - hic + 1.0;
                    let am = 0.5 * s * x1f * x1f;
                    self.acc[row + loi] += d * a0;
                    if hii == loi + 2 {
                        self.acc[row + loi + 1] += d * (1.0 - a0 - am);
                    } else {
                        let a1 = s * (1.5 - x0f);
                        self.acc[row + loi + 1] += d * (a1 - a0);
                        var xi = loi + 2;
                        while xi < hii - 1 {
                            self.acc[row + xi] += d * s;
                            xi += 1;
                        }
                        let a2 = a1 + f32(hii - loi - 3) * s;
                        self.acc[row + hii - 1] += d * (1.0 - a2 - am);
                    }
                    self.acc[row + hii] += d * am;
                }
            }
            x = xnext;
            y += 1;
        }
    }

    // quad adds a quadratic curve from (x0, y0) through the control point
    // (cx, cy) to (x1, y1), as about as many lines as it needs to stay within
    // a fraction of a pixel of the curve.
    fn quad(ref self, f32 x0, f32 y0, f32 cx, f32 cy, f32 x1, f32 y1) {
        let devx = x0 - 2.0 * cx + x1;
        let devy = y0 - 2.0 * cy + y1;
        let devsq = devx * devx + devy * devy;
        if devsq < 0.333 {
            ref self.line(x0, y0, x1, y1);
            return;
        }
        let n = 1 + int((3.0 * devsq).sqrt().sqrt());
        let step = 1.0 / f32(n);
        var px = x0;
        var py = y0;
        var f32 t = 0.0;
        for i in 1..n {
            t += step;
            let u = 1.0 - t;
            let qx = u * u * x0 + 2.0 * u * t * cx + t * t * x1;
            let qy = u * u * y0 + 2.0 * u * t * cy + t * t * y1;
            ref self.line(px, py, qx, qy);
            px = qx;
            py = qy;
        }
        ref self.line(px, py, x1, y1);
    }

    // cubic adds a cubic curve from (x0, y0) through the control points
    // (ax, ay) and (bx, by) to (x1, y1), as lines within a tenth of a pixel.
    fn cubic(ref self, f32 x0, f32 y0, f32 ax, f32 ay, f32 bx, f32 by, f32 x1, f32 y1) {
        let bend = max(vec2(x0 - 2.0 * ax + bx, y0 - 2.0 * ay + by).length, vec2(ax - 2.0 * bx + x1, ay - 2.0 * by + y1).length);
        if !(bend < 1.0e6) { return; }
        let n = 1 + int((7.5 * bend).sqrt());
        var px = x0;
        var py = y0;
        for i in 1..n {
            let t = f32(i) / f32(n);
            let u = 1.0 - t;
            let qx = u * u * u * x0 + 3.0 * u * u * t * ax + 3.0 * u * t * t * bx + t * t * t * x1;
            let qy = u * u * u * y0 + 3.0 * u * u * t * ay + 3.0 * u * t * t * by + t * t * t * y1;
            ref self.line(px, py, qx, qy);
            px = qx;
            py = qy;
        }
        ref self.line(px, py, x1, y1);
    }

    // coverage sums the cells into one byte per pixel of box (0 empty, 255 full).
    // Overlapping contours count once, as nonzero filling would.
    fn coverage(view self) : List<u8> {
        var out = List<u8>.withCapacity(self.box.w * self.box.h);
        var f32 sum = 0.0;
        for i in 0..self.box.w * self.box.h {
            sum += self.acc[i];
            let a = sum.abs().min(1.0);
            ref out.push(u8.clamp(a * 255.0 + 0.5));
        }
        out
    }

    // cover is each pixel's coverage from 0 to 1, by the nonzero rule (as
    // coverage) or, evenOdd, the even-odd rule: a pixel inside two
    // overlapping contours is outside again.
    fn cover(view self, bool evenOdd) : List<f32> {
        var out = List<f32>.withCapacity(self.box.w * self.box.h);
        var f32 sum = 0.0;
        for i in 0..self.box.w * self.box.h {
            sum += self.acc[i];
            var a = sum.abs();
            if evenOdd {
                a = a - 2.0 * (a * 0.5).floor();
                if a > 1.0 { a = 2.0 - a; }
            } else if a > 1.0 {
                a = 1.0;
            }
            ref out.push(a);
        }
        out
    }

    // clippedLine is line for a segment that may cross the left or right
    // edge: what lies left of the raster counts at its left edge (it
    // covers the whole row to its right) and what lies right of it at its
    // right edge (it covers none of the row), so a shape larger than the
    // raster fills it as it should.
    fn clippedLine(ref self, f32 x0, f32 y0, f32 x1, f32 y1) {
        if !drawable(x0, y0, x1, y1) { return; }
        let fw = f32(self.w);
        if x0 >= 0.0 && x1 >= 0.0 && x0 <= fw && x1 <= fw {
            ref self.line(x0, y0, x1, y1);
            return;
        }
        // split where the segment crosses x = 0 and x = w, in order along it
        var List<f32> ts = [0.0];
        let dx = x1 - x0;
        if dx != 0.0 {
            let ta = (0.0 - x0) / dx;
            let tb = (fw - x0) / dx;
            let lo = min(ta, tb);
            let hi = max(ta, tb);
            if lo > 0.0 && lo < 1.0 { ref ts.push(lo); }
            if hi > 0.0 && hi < 1.0 { ref ts.push(hi); }
        }
        ref ts.push(1.0);
        for k in 0..ts.len() - 1 {
            let t0 = ts[k];
            let t1 = ts[k + 1];
            let ax = (x0 + dx * t0).clampTo(0.0, fw);
            let bx = (x0 + dx * t1).clampTo(0.0, fw);
            ref self.line(ax, y0 + (y1 - y0) * t0, bx, y0 + (y1 - y0) * t1);
        }
    }
}

// GlyphBitmap is a glyph's coverage: w x h bytes, row by row, placed at
// (x0, y0) pixels from the pen position on the baseline (y down).
struct GlyphBitmap {
    int x0;
    int y0;
    int w;
    int h;
    List<u8> pixels;
}

// rasterize draws a glyph at a scale from font units to pixels (see
// Font.scaleForPixelHeight). snap puts every point of the outline on a
// whole pixel: a pixel font (a bitmap face's squares as outlines) then
// fills whole pixels, crisp, with no grey from rounding errors. fit
// (Font.fit at the same scale) makes small text sharp from top to bottom.
fn rasterize(view Font font, int glyph, f32 scale, bool snap = false, view GlyphFit fit = GlyphFit {}) : GlyphBitmap {
    let outline = font.outline(glyph);
    let b = font.cff == null ? font.box(glyph) : boxOf(outline);
    if b == null { return GlyphBitmap { x0: 0, y0: 0, w: 0, h: 0, pixels: List<u8>() }; }
    // the box in pixels, y down
    var ix0 = int((f32(b.x0) * scale).floor());
    var iy0 = int((-fit.at(f32(b.y1), scale)).floor());
    var ix1 = int((f32(b.x1) * scale).ceil());
    var iy1 = int((-fit.at(f32(b.y0), scale)).ceil());
    if snap {
        ix0 = int((f32(b.x0) * scale).round());
        iy0 = int((-fit.at(f32(b.y1), scale)).round());
        ix1 = int((f32(b.x1) * scale).round());
        iy1 = int((-fit.at(f32(b.y0), scale)).round());
    }
    let w = ix1 - ix0;
    let h = iy1 - iy0;
    if w <= 0 || h <= 0 { return GlyphBitmap { x0: ix0, y0: iy0, w: 0, h: 0, pixels: List<u8>() }; }
    var r = Raster.new(w, h);
    let origin = vec2(f32(ix0), f32(iy0));
    let place = (f32 x, f32 y) => vec2(snapTo(x * scale, snap), snapTo(-fit.at(y, scale), snap)) - origin;
    var pen = vec2(0.0, 0.0);
    for v in outline {
        let p = place(v.x, v.y);
        match v.kind {
            Move => {},
            Line => ref r.line(pen.x, pen.y, p.x, p.y),
            Quad => {
                let c = place(v.cx, v.cy);
                ref r.quad(pen.x, pen.y, c.x, c.y, p.x, p.y);
            },
            Cubic => {
                let c = place(v.cx, v.cy);
                let d = place(v.cx2, v.cy2);
                ref r.cubic(pen.x, pen.y, c.x, c.y, d.x, d.y, p.x, p.y);
            },
        }
        pen = p;
    }
    GlyphBitmap { x0: ix0, y0: iy0, w: w, h: h, pixels: r.coverage() }
}

priv fn snapTo(f32 v, bool snap) : f32 { snap ? v.round() : v }
