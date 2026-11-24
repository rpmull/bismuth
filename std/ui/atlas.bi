// The glyph atlas: one single-channel texture holding every glyph drawn so
// far, plus a small white block that solid shapes sample, so a frame's
// shapes and text all use one texture and batch into few draws.

// Atlas is a coverage texture, packed in shelves (rows of glyphs as tall
// as their tallest). It grows taller when full; version changes whenever
// its pixels do, so a renderer knows to upload it again.
struct Atlas {
    int width;
    int height;
    List<u8> pixels;     // width x height bytes, row by row: 0 transparent, 255 opaque
    int version;
    // colours, 3 bytes (RGB) a texel, for coloured icons (svg.bi); empty,
    // meaning all white, until one is baked
    List<u8> colors = List<u8>();
    priv int shelfX;
    priv int shelfY;
    priv int shelfH;
}

impl Atlas {
    fn new(int width, int height) : Atlas {
        var px = List<u8>.withCapacity(width * height);
        for i in 0..width * height { ref px.push(0); }
        var a = Atlas { width: width, height: height, pixels: px, version: 1, shelfX: 0, shelfY: 0, shelfH: 0 };
        // a 3 x 3 white block: its middle texel is white under any filter
        let at = ref a.alloc(3, 3);
        for y in 0..3 {
            for x in 0..3 { a.pixels[(int(at.y) + y) * width + int(at.x) + x] = 255; }
        }
        a
    }

    // blank is an atlas of no texels, for a Typeface that bakes its
    // glyphs into another's (a context's faces share one).
    fn blank() : Atlas {
        Atlas { width: 0, height: 0, pixels: List<u8>(), version: 0, shelfX: 0, shelfY: 0, shelfH: 0 }
    }

    // alloc reserves a w x h area (with a texel of space around it, so
    // linear filtering never bleeds a neighbour in) and returns its corner.
    fn alloc(ref self, int w, int h) : ivec2 {
        if self.width == 0 || self.height == 0 { panic("ui: a glyph baked into a blank atlas"); }
        if w + 1 > self.width { ref self.widen(w + 1); }
        if self.shelfX + w + 1 > self.width {
            self.shelfY += self.shelfH + 1;
            self.shelfX = 0;
            self.shelfH = 0;
        }
        while self.shelfY + h + 1 > self.height { ref self.grow(); }
        let at = ivec2(i32(self.shelfX), i32(self.shelfY));
        self.shelfX += w + 1;
        if h > self.shelfH { self.shelfH = h; }
        self.version += 1;
        at
    }

    // grow doubles the height, keeping the pixels where they are, so texel
    // positions stay valid (uvs are normalized only at the end of a frame).
    priv fn grow(ref self) {
        let more = self.width * self.height;
        for i in 0..more { ref self.pixels.push(0); }
        if !self.colors.isEmpty() {
            for i in 0..more * 3 { ref self.colors.push(255); }
        }
        self.height *= 2;
        self.version += 1;
    }

    // widen doubles the width until it is at least w (a glyph wider than
    // the atlas, from a large face), keeping texels where they are.
    priv fn widen(ref self, int w) {
        var nw = self.width;
        while nw < w { nw *= 2; }
        var px = List<u8>.withCapacity(nw * self.height);
        for y in 0..self.height {
            for x in 0..nw { ref px.push(x < self.width ? self.pixels[y * self.width + x] : 0); }
        }
        self.pixels = px;
        if !self.colors.isEmpty() {
            var cs = List<u8>.withCapacity(nw * self.height * 3);
            for y in 0..self.height {
                for x in 0..nw * 3 { ref cs.push(x < self.width * 3 ? self.colors[y * self.width * 3 + x] : 255); }
            }
            self.colors = cs;
        }
        self.width = nw;
        self.version += 1;
    }

    // blit copies a glyph's coverage to (x, y).
    fn blit(ref self, int x, int y, view GlyphBitmap g) {
        for row in 0..g.h {
            for col in 0..g.w { self.pixels[(y + row) * self.width + x + col] = g.pixels[row * g.w + col]; }
        }
        self.version += 1;
    }

    // blitRgba copies a w x h RGBA8 image (straight alpha, row by row) to
    // (x, y): its alpha as the coverage, its colours into the colour plane
    // (made, all white, the first time one isn't white).
    fn blitRgba(ref self, int x, int y, int w, int h, view List<u8> rgba) {
        if self.colors.isEmpty() {
            var white = true;
            for i in 0..w * h {
                if rgba[i * 4 + 3] != 0 && (rgba[i * 4] != 255 || rgba[i * 4 + 1] != 255 || rgba[i * 4 + 2] != 255) { white = false; }
            }
            if !white {
                var cs = List<u8>.withCapacity(self.pixels.len() * 3);
                for i in 0..self.pixels.len() * 3 { ref cs.push(255); }
                self.colors = cs;
            }
        }
        let coloured = !self.colors.isEmpty();
        for row in 0..h {
            for col in 0..w {
                let t = (y + row) * self.width + x + col;
                let s = (row * w + col) * 4;
                self.pixels[t] = rgba[s + 3];
                if coloured {
                    self.colors[t * 3] = rgba[s];
                    self.colors[t * 3 + 1] = rgba[s + 1];
                    self.colors[t * 3 + 2] = rgba[s + 2];
                }
            }
        }
        self.version += 1;
    }

    // texel is texel i (y * width + x) as a GPU samples it: its colour
    // (white but for coloured icons) with the coverage as alpha.
    fn texel(view self, int i) : vec4 {
        let a = f32(self.pixels[i]) / 255.0;
        if self.colors.isEmpty() { return vec4(1.0, 1.0, 1.0, a); }
        vec4(f32(self.colors[i * 3]) / 255.0, f32(self.colors[i * 3 + 1]) / 255.0, f32(self.colors[i * 3 + 2]) / 255.0, a)
    }

    // rgba is the atlas as RGBA8 texels, white (or an icon's colours) with
    // the coverage as alpha: what a GPU texture holds, since uiFs
    // multiplies the vertex color by it.
    fn rgba(view self) : List<u8> {
        var out = List<u8>.withCapacity(self.pixels.len() * 4);
        let coloured = !self.colors.isEmpty();
        for i, p in self.pixels {
            ref out.push(coloured ? self.colors[i * 3] : 255);
            ref out.push(coloured ? self.colors[i * 3 + 1] : 255);
            ref out.push(coloured ? self.colors[i * 3 + 2] : 255);
            ref out.push(p);
        }
        out
    }

    // checksum is an FNV-1a hash of the size and pixels, for tests.
    fn checksum(view self) : u64 {
        var u64 h = 1469598103934665603;
        h = (h ^ u64(self.width)) * 1099511628211;
        h = (h ^ u64(self.height)) * 1099511628211;
        for p in self.pixels { h = (h ^ u64(p)) * 1099511628211; }
        for c in self.colors { h = (h ^ u64(c)) * 1099511628211; }
        h
    }
}

// Glyph is a glyph in the atlas: its bitmap's size and its offset from the
// pen (on the baseline, y down), where it sits in the atlas, and how far it
// moves the pen.
struct Glyph {
    int cp;
    int index;      // in the font
    int x0;
    int y0;
    int w;
    int h;
    int ax;
    int ay;
    f32 advance;    // pixels
}

// Typeface is a font at one pixel size, with its glyphs baked into an atlas
// as text first uses them.
struct Typeface {
    Font font;
    f32 size;          // pixels from the highest ascender to the lowest descender
    f32 scale;         // font units to pixels
    int ascent;        // pixels above the baseline, rounded
    int lineHeight;    // pixels from one baseline to the next
    Atlas atlas;
    priv Map<int, Glyph> glyphs;
    bool pixel = false;   // a pixel font: outlines, advances and metrics on whole pixels
}

impl Typeface {
    // new bakes the printable ASCII range at once; other characters are
    // baked when first drawn or measured. pixel is for a pixel font (a
    // bitmap face such as ProggyClean, at its size or a whole multiple):
    // its outlines, advances and metrics are snapped to whole pixels so
    // it draws crisp.
    fn new(Font font, f32 size, bool pixel = false) : Typeface {
        // wide enough for any glyph, and for a few rows of them at once
        var width = 256;
        while f32(width) < size * 8.0 { width *= 2; }
        var t = Typeface.bare(font, size, pixel, Atlas.new(width, 64));
        for cp in 32..127 { ref t.glyph(cp); }
        t
    }

    // bare is a typeface with no glyphs baked, baking into atlas.
    fn bare(Font font, f32 size, bool pixel, Atlas atlas) : Typeface {
        let scale = font.scaleForPixelHeight(size);
        var asc = int((f32(font.ascent) * scale).ceil());
        var desc = int((f32(-font.descent) * scale).ceil());
        if pixel {
            asc = int((f32(font.ascent) * scale).round());
            desc = int((f32(-font.descent) * scale).round());
        }
        let gap = int((f32(font.lineGap) * scale + 0.5).floor());
        Typeface {
            font: font, size: size, scale: scale, ascent: asc, lineHeight: asc + desc + gap,
            atlas: atlas, glyphs: Map<int, Glyph>(), pixel: pixel,
        }
    }

    // glyph returns a character's glyph, baking it first if needed. A
    // character the font lacks draws as its .notdef glyph (often a box).
    fn glyph(ref self, int cp) : Glyph {
        let have = self.glyphs.get(cp);
        if have != null { return have; }
        let index = self.font.glyphIndex(cp);
        let bm = rasterize(self.font, index, self.scale, self.pixel);
        let adv = f32(self.font.advance(index)) * self.scale;
        var g = Glyph {
            cp: cp, index: index, x0: bm.x0, y0: bm.y0, w: bm.w, h: bm.h, ax: 0, ay: 0,
            advance: self.pixel ? adv.round() : adv,
        };
        if bm.w > 0 && bm.h > 0 {
            let at = ref self.atlas.alloc(bm.w, bm.h);
            ref self.atlas.blit(int(at.x), int(at.y), bm);
            g.ax = int(at.x);
            g.ay = int(at.y);
        }
        ref self.glyphs.set(cp, g);
        g
    }

    // measure is the width of a line of text in pixels.
    fn measure(ref self, view str text) : f32 {
        var f32 w = 0.0;
        var i = 0;
        while i < text.len() {
            let (cp, n) = utf8Decode(text, i);
            let g = ref self.glyph(cp);
            w += g.advance;
            i += n;
        }
        w
    }

    // glyphCount is how many glyphs are baked.
    fn glyphCount(view self) : int { self.glyphs.len() }
}
