// TrueType and OpenType fonts: the tables a rasterizer needs (head, hhea,
// maxp, hmtx, cmap, and loca and glyf or CFF), read straight from the file's
// bytes as stb_truetype does. Glyph outlines come out as moves, lines and
// curves in font units, y up; raster.bi turns them into coverage bitmaps.
//
// Not read: kerning (kern, GPOS), hinting, variable fonts. parse checks the
// table directory. Bytes past the end of the file read as 0, so a damaged
// font draws wrong or empty glyphs and never stops the program.

enum FontError {
    BadFont(str why),
}

// Font is a parsed font file. Glyphs are numbered by the font (glyph
// indices); glyphIndex maps a Unicode code point to one, 0 when missing.
struct Font {
    List<u8> data;
    int numGlyphs;
    int unitsPerEm;
    int ascent;           // hhea, font units above the baseline
    int descent;          // negative: below the baseline
    int lineGap;
    priv int loca;
    priv int glyf;
    priv int hmtx;
    priv int numHMetrics;
    priv int locaFormat;
    priv int cmap;        // the Unicode subtable used
    priv int cmapFormat;  // 4 or 12
    priv CffFont? cff = null;     // an .otf font's glyphs, in place of loca and glyf
}

enum VtxKind { Move, Line, Quad, Cubic }

// Vtx is one step of an outline: Move starts a contour at (x, y), the
// others continue it to (x, y), Quad through the control point (cx, cy) and
// Cubic (only in .otf fonts) through (cx, cy) and (cx2, cy2).
struct Vtx {
    VtxKind kind;
    f32 x;
    f32 y;
    f32 cx = 0.0;
    f32 cy = 0.0;
    f32 cx2 = 0.0;
    f32 cy2 = 0.0;
}

// GlyphBox is a glyph's bounding box in font units, from its glyf header or,
// in an .otf font, around the points of its outline.
struct GlyphBox {
    int x0;
    int y0;
    int x1;
    int y1;
}

// The most glyphs a composite glyph is made of, with those of its parts, and
// the most steps of its outline before no part is added; a damaged font can
// have a glyph hold itself many times over.
const MAX_PARTS = 1000;
const MAX_STEPS = 100000;

// boxOf is the box around an outline's points and control points.
priv fn boxOf(view List<Vtx> outline) : GlyphBox? {
    if outline.isEmpty() { return null; }
    var lo = vec2(outline[0].x, outline[0].y);
    var hi = lo;
    for v in outline {
        lo = lo.min(vec2(v.x, v.y));
        hi = hi.max(vec2(v.x, v.y));
        if v.kind == VtxKind.Quad || v.kind == VtxKind.Cubic {
            lo = lo.min(vec2(v.cx, v.cy));
            hi = hi.max(vec2(v.cx, v.cy));
        }
        if v.kind == VtxKind.Cubic {
            lo = lo.min(vec2(v.cx2, v.cy2));
            hi = hi.max(vec2(v.cx2, v.cy2));
        }
    }
    GlyphBox { x0: unit(lo.x.floor()), y0: unit(lo.y.floor()), x1: unit(hi.x.ceil()), y1: unit(hi.y.ceil()) }
}

// unit is a coordinate as a whole number; a glyph's lie far inside the limits.
priv fn unit(f32 v) : int { int(v.clampTo(-65536.0, 65536.0)) }

impl Font {
    // parse reads a font (the bytes of a .ttf or .otf file, or the first
    // font of a collection's).
    fn parse(List<u8> data) : Font ! FontError {
        var f = Font {
            data: data, numGlyphs: 0, unitsPerEm: 0, ascent: 0, descent: 0, lineGap: 0,
            loca: 0, glyf: 0, hmtx: 0, numHMetrics: 0, locaFormat: 0, cmap: 0, cmapFormat: 0,
        };
        var base = 0;
        if f.data.len() < 12 { return FontError.BadFont("too short"); }
        if f.tag(0) == "ttcf" { base = f.u32At(12); }
        if base + 12 > f.data.len() { return FontError.BadFont("too short"); }
        let tag = f.u32At(base);
        if tag != 0x00010000 && tag != 0x74727565 && tag != 0x4f54544f {
            return FontError.BadFont("not a TrueType or OpenType font");
        }
        let head = f.table(base, "head");
        let hhea = f.table(base, "hhea");
        let maxp = f.table(base, "maxp");
        let hmtx = f.table(base, "hmtx");
        let loca = f.table(base, "loca");
        let glyf = f.table(base, "glyf");
        let cmap = f.table(base, "cmap");
        if head == 0 || hhea == 0 || maxp == 0 || hmtx == 0 || cmap == 0 {
            return FontError.BadFont("missing a table (head, hhea, maxp, hmtx or cmap)");
        }
        if loca == 0 || glyf == 0 {
            let cff = f.table(base, "CFF ");
            if cff == 0 { return FontError.BadFont("no outlines (loca and glyf, or CFF)"); }
            f.cff = f.cffParse(cff);
            if f.cff == null { return FontError.BadFont("no glyphs in its CFF table"); }
        }
        f.unitsPerEm = f.u16At(head + 18);
        f.locaFormat = f.i16At(head + 50);
        f.ascent = f.i16At(hhea + 4);
        f.descent = f.i16At(hhea + 6);
        f.lineGap = f.i16At(hhea + 8);
        f.numHMetrics = f.u16At(hhea + 34);
        f.numGlyphs = f.u16At(maxp + 4);
        f.hmtx = hmtx;
        f.loca = loca;
        f.glyf = glyf;
        // the Unicode cmap: full repertoire (format 12) first, then the BMP
        let n = f.u16At(cmap + 2);
        var best = 0;
        var bestRank = 0;
        for i in 0..n {
            let rec = cmap + 4 + i * 8;
            let platform = f.u16At(rec);
            let enc = f.u16At(rec + 2);
            let sub = cmap + f.u32At(rec + 4);
            if sub + 16 > f.data.len() { continue; }
            let format = f.u16At(sub);
            var rank = 0;
            if format == 12 && (platform == 3 && enc == 10 || platform == 0) { rank = 3; }
            if format == 4 && (platform == 3 && enc == 1 || platform == 0) { rank = 2; }
            if rank > bestRank {
                best = sub;
                bestRank = rank;
            }
        }
        if best == 0 { return FontError.BadFont("no Unicode cmap (format 4 or 12)"); }
        f.cmap = best;
        f.cmapFormat = f.u16At(best);
        if f.unitsPerEm == 0 || f.numGlyphs == 0 { return FontError.BadFont("empty font"); }
        f
    }

    fn u8At(view self, int o) : int { o >= 0 && o < self.data.len() ? int(self.data[o]) : 0 }
    fn u16At(view self, int o) : int { (self.u8At(o) << 8) | self.u8At(o + 1) }
    fn i16At(view self, int o) : int {
        let v = self.u16At(o);
        v >= 0x8000 ? v - 0x10000 : v
    }
    fn u32At(view self, int o) : int { (self.u16At(o) << 16) | self.u16At(o + 2) }

    priv fn tag(view self, int o) : str {
        var b = StrBuf.new();
        for i in 0..4 { ref b.writeByte(u8(self.u8At(o + i))); }
        ref b.take()
    }

    // table finds a table in the directory at base; 0 when it is missing
    // or runs past the end of the file.
    priv fn table(view self, int base, str name) : int {
        let n = self.u16At(base + 4);
        if base + 12 + n * 16 > self.data.len() { return 0; }
        for i in 0..n {
            let rec = base + 12 + i * 16;
            if self.tag(rec) == name {
                let at = self.u32At(rec + 8);
                return at + self.u32At(rec + 12) <= self.data.len() ? at : 0;
            }
        }
        0
    }

    // scaleForPixelHeight is the scale from font units to pixels that makes
    // ascent - descent span px pixels (stb_truetype's convention).
    fn scaleForPixelHeight(view self, f32 px) : f32 {
        let span = self.ascent - self.descent;
        px / f32(span > 0 ? span : self.unitsPerEm)
    }

    // glyphIndex maps a code point to a glyph index; 0 (.notdef) when the
    // font has no glyph for it.
    fn glyphIndex(view self, int cp) : int {
        let t = self.cmap;
        if self.cmapFormat == 4 {
            if cp > 0xffff { return 0; }
            let segs = self.u16At(t + 6) / 2;
            let ends = t + 14;
            let starts = ends + segs * 2 + 2;
            let deltas = starts + segs * 2;
            let ranges = deltas + segs * 2;
            // binary search for the first segment ending at or after cp
            var lo = 0;
            var hi = segs;
            while lo < hi {
                let mid = (lo + hi) / 2;
                if self.u16At(ends + mid * 2) < cp { lo = mid + 1; } else { hi = mid; }
            }
            if lo >= segs { return 0; }
            let start = self.u16At(starts + lo * 2);
            if cp < start { return 0; }
            let delta = self.i16At(deltas + lo * 2);
            let ro = self.u16At(ranges + lo * 2);
            if ro == 0 { return (cp + delta) & 0xffff; }
            let g = self.u16At(ranges + lo * 2 + ro + (cp - start) * 2);
            return g == 0 ? 0 : (g + delta) & 0xffff;
        }
        // format 12: sorted groups of (first code, last code, first glyph)
        let groups = self.u32At(t + 12);
        var lo = 0;
        var hi = groups;
        while lo < hi {
            let mid = (lo + hi) / 2;
            let g = t + 16 + mid * 12;
            if cp < self.u32At(g) {
                hi = mid;
            } else if cp > self.u32At(g + 4) {
                lo = mid + 1;
            } else {
                return self.u32At(g + 8) + cp - self.u32At(g);
            }
        }
        0
    }

    // advance is a glyph's advance width in font units.
    fn advance(view self, int glyph) : int {
        let i = glyph < self.numHMetrics ? glyph : self.numHMetrics - 1;
        self.u16At(self.hmtx + i * 4)
    }

    // leftBearing is a glyph's left side bearing in font units.
    fn leftBearing(view self, int glyph) : int {
        if glyph < self.numHMetrics { return self.i16At(self.hmtx + glyph * 4 + 2); }
        self.i16At(self.hmtx + self.numHMetrics * 4 + (glyph - self.numHMetrics) * 2)
    }

    // glyphOffset is where a glyph's glyf data starts; -1 for an empty
    // glyph (a space) or an index out of range.
    priv fn glyphOffset(view self, int glyph) : int {
        if glyph < 0 || glyph >= self.numGlyphs { return -1; }
        var a = 0;
        var b = 0;
        if self.locaFormat == 0 {
            a = self.u16At(self.loca + glyph * 2) * 2;
            b = self.u16At(self.loca + glyph * 2 + 2) * 2;
        } else {
            a = self.u32At(self.loca + glyph * 4);
            b = self.u32At(self.loca + glyph * 4 + 4);
        }
        a == b ? -1 : self.glyf + a
    }

    // box is a glyph's bounding box, null for an empty glyph.
    fn box(view self, int glyph) : GlyphBox? {
        let cff = self.cff;
        if cff != null { return boxOf(self.cffOutline(cff, glyph)); }
        let g = self.glyphOffset(glyph);
        if g < 0 { return null; }
        GlyphBox { x0: self.i16At(g + 2), y0: self.i16At(g + 4), x1: self.i16At(g + 6), y1: self.i16At(g + 8) }
    }

    // outline is a glyph's contours in font units; empty for an empty glyph.
    fn outline(view self, int glyph) : List<Vtx> {
        let cff = self.cff;
        if cff != null { return self.cffOutline(cff, glyph); }
        var out = List<Vtx>();
        var parts = 0;
        self.appendOutline(ref out, ref parts, glyph, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0);
        out
    }

    // appendOutline adds a glyph's contours, transformed by the matrix
    // (a b; c d) and offset (dx, dy) as composite glyphs place their parts:
    // x' = a*x + c*y + dx, y' = b*x + d*y + dy.
    priv fn appendOutline(view self, ref List<Vtx> out, ref int parts, int glyph, f32 a, f32 b, f32 c, f32 d, f32 dx, f32 dy, int depth) {
        let g = self.glyphOffset(glyph);
        parts += 1;
        if g < 0 || depth > 8 || parts > MAX_PARTS || out.len() > MAX_STEPS { return; }
        let contours = self.i16At(g);
        if contours >= 0 {
            self.simpleOutline(ref out, g, contours, a, b, c, d, dx, dy);
            return;
        }
        // composite: parts placed by offsets and 2x2 transforms
        var p = g + 10;
        var more = true;
        while more && parts <= MAX_PARTS && out.len() <= MAX_STEPS {
            let flags = self.u16At(p);
            let part = self.u16At(p + 2);
            p += 4;
            var f32 ox = 0.0;
            var f32 oy = 0.0;
            if flags & 1 != 0 {
                if flags & 2 != 0 {
                    ox = f32(self.i16At(p));
                    oy = f32(self.i16At(p + 2));
                }
                p += 4;
            } else {
                if flags & 2 != 0 {
                    ox = f32(i8.wrap(self.u8At(p)));
                    oy = f32(i8.wrap(self.u8At(p + 1)));
                }
                p += 2;
            }
            // flags & 2 clear means the offset matches points of the parts,
            // which no font made in this century uses: placed at 0, 0
            var f32 ma = 1.0;
            var f32 mb = 0.0;
            var f32 mc = 0.0;
            var f32 md = 1.0;
            if flags & 8 != 0 {
                ma = self.f2dot14(p);
                md = ma;
                p += 2;
            } else if flags & 0x40 != 0 {
                ma = self.f2dot14(p);
                md = self.f2dot14(p + 2);
                p += 4;
            } else if flags & 0x80 != 0 {
                ma = self.f2dot14(p);
                mb = self.f2dot14(p + 2);
                mc = self.f2dot14(p + 4);
                md = self.f2dot14(p + 6);
                p += 8;
            }
            // compose: the part's transform, then this glyph's
            let na = a * ma + c * mb;
            let nb = b * ma + d * mb;
            let nc = a * mc + c * md;
            let nd = b * mc + d * md;
            let ndx = a * ox + c * oy + dx;
            let ndy = b * ox + d * oy + dy;
            self.appendOutline(ref out, ref parts, part, na, nb, nc, nd, ndx, ndy, depth + 1);
            more = flags & 0x20 != 0;
        }
    }

    priv fn f2dot14(view self, int o) : f32 { f32(self.i16At(o)) / 16384.0 }

    priv fn simpleOutline(view self, ref List<Vtx> out, int g, int contours, f32 a, f32 b, f32 c, f32 d, f32 dx, f32 dy) {
        if contours == 0 { return; }
        let ends = g + 10;
        let n = self.u16At(ends + (contours - 1) * 2) + 1;
        let insLen = self.u16At(ends + contours * 2);
        var p = ends + contours * 2 + 2 + insLen;
        // flags, with repeats
        var flags = List<u8>.withCapacity(n);
        while flags.len() < n {
            let fl = u8(self.u8At(p));
            p += 1;
            ref flags.push(fl);
            if fl & 8 != 0 {
                let rep = self.u8At(p);
                p += 1;
                for k in 0..rep { ref flags.push(fl); }
            }
        }
        // x then y coordinates, as deltas: short (1 byte, sign in the flag),
        // same as the previous (no bytes) or long (2 bytes)
        var xs = List<f32>.withCapacity(n);
        var v = 0;
        for i in 0..n {
            let fl = flags[i];
            if fl & 2 != 0 {
                let dv = self.u8At(p);
                p += 1;
                v += fl & 16 != 0 ? dv : -dv;
            } else if fl & 16 == 0 {
                v += self.i16At(p);
                p += 2;
            }
            ref xs.push(f32(v));
        }
        var ys = List<f32>.withCapacity(n);
        v = 0;
        for i in 0..n {
            let fl = flags[i];
            if fl & 4 != 0 {
                let dv = self.u8At(p);
                p += 1;
                v += fl & 32 != 0 ? dv : -dv;
            } else if fl & 32 == 0 {
                v += self.i16At(p);
                p += 2;
            }
            ref ys.push(f32(v));
        }
        // transform into place
        for i in 0..n {
            let x = xs[i];
            let y = ys[i];
            xs[i] = a * x + c * y + dx;
            ys[i] = b * x + d * y + dy;
        }
        var start = 0;
        for k in 0..contours {
            let end = self.u16At(ends + k * 2);
            if end >= start && end < n {
                emitContour(ref out, flags, xs, ys, start, end);
            }
            start = end + 1;
        }
    }
}

// emitContour turns the points start..=end of one contour into a move and
// lines and curves. Two off-curve points in a row have an implied on-curve
// point halfway between them.
priv fn emitContour(ref List<Vtx> out, view List<u8> flags, view List<f32> xs, view List<f32> ys, int start, int end) {
    let n = end - start + 1;
    let firstOn = flags[start] & 1 != 0;
    let lastOn = flags[end] & 1 != 0;
    var f32 sx = xs[start];
    var f32 sy = ys[start];
    var from = start + 1;
    var to = end;
    if !firstOn {
        if lastOn {
            sx = xs[end];
            sy = ys[end];
            from = start;
            to = end - 1;
        } else {
            sx = (xs[start] + xs[end]) * 0.5;
            sy = (ys[start] + ys[end]) * 0.5;
            from = start;
        }
    }
    ref out.push(Vtx { kind: VtxKind.Move, x: sx, y: sy });
    var haveCtrl = false;
    var f32 cx = 0.0;
    var f32 cy = 0.0;
    var i = from;
    while i <= to && n > 1 {
        let x = xs[i];
        let y = ys[i];
        if flags[i] & 1 != 0 {
            if haveCtrl {
                ref out.push(Vtx { kind: VtxKind.Quad, x: x, y: y, cx: cx, cy: cy });
            } else {
                ref out.push(Vtx { kind: VtxKind.Line, x: x, y: y });
            }
            haveCtrl = false;
        } else {
            if haveCtrl {
                ref out.push(Vtx { kind: VtxKind.Quad, x: (cx + x) * 0.5, y: (cy + y) * 0.5, cx: cx, cy: cy });
            }
            cx = x;
            cy = y;
            haveCtrl = true;
        }
        i += 1;
    }
    if haveCtrl {
        ref out.push(Vtx { kind: VtxKind.Quad, x: sx, y: sy, cx: cx, cy: cy });
    } else {
        ref out.push(Vtx { kind: VtxKind.Line, x: sx, y: sy });
    }
}
