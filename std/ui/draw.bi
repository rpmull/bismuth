// Draw lists: what a frame of GUI becomes. Vertices (gfx.UiVertex: pixel
// position, atlas uv, 8-bit color), 32-bit indices into them, three per
// triangle, and commands that each draw a run of indices with one clip
// rectangle and one texture, as Dear ImGui's ImDrawList. Shapes and text
// all sample the font atlas (shapes its white texel), so commands change
// only when the clip rectangle does.

// Rect is an axis-aligned rectangle in pixels from the top-left corner.
struct Rect {
    f32 x;
    f32 y;
    f32 w;
    f32 h;
}

impl Rect {
    fn new(f32 x, f32 y, f32 w, f32 h) : Rect { Rect { x: x, y: y, w: w, h: h } }
    fn right(view self) : f32 { self.x + self.w }
    fn bottom(view self) : f32 { self.y + self.h }
    fn contains(view self, vec2 p) : bool { p.x >= self.x && p.y >= self.y && p.x < self.x + self.w && p.y < self.y + self.h }

    // intersect is the part of both rectangles (zero-sized when they don't meet).
    fn intersect(view self, view Rect o) : Rect {
        let x0 = max(self.x, o.x);
        let y0 = max(self.y, o.y);
        let x1 = min(self.right(), o.right());
        let y1 = min(self.bottom(), o.bottom());
        Rect { x: x0, y: y0, w: max(x1 - x0, 0.0), h: max(y1 - y0, 0.0) }
    }

    fn overlaps(view self, view Rect o) : bool {
        self.x < o.right() && o.x < self.right() && self.y < o.bottom() && o.y < self.bottom()
    }

    // shrink moves every edge inwards by d.
    fn shrink(view self, f32 d) : Rect { Rect { x: self.x + d, y: self.y + d, w: max(self.w - 2.0 * d, 0.0), h: max(self.h - 2.0 * d, 0.0) } }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("{int(self.x)},{int(self.y)} {int(self.w)}x{int(self.h)}");
    }
}

// DrawCmd draws indexCount indices from indexOffset with a scissor
// rectangle and a texture: 0 is the font atlas, others the program's
// images (drawImage), each renderer told which image an id is (Gpu's
// setTexture, renderFrameWith's map).
struct DrawCmd {
    Rect clip;
    int texture;
    int indexOffset;
    int indexCount;
}

// DrawList collects one layer's shapes (a window's, or the background's).
// Uvs are in atlas texels until the frame ends, so the atlas can grow
// mid-frame.
struct DrawList {
    List<gfx.UiVertex> vertices;
    List<u32> indices;
    List<DrawCmd> cmds;
    priv List<Rect> clips;
    priv List<int> rawUvs;      // vertex ranges [from, to) whose uvs are 0 to 1 already (images)
}

// white is the middle of the white block at the atlas's top-left corner,
// in texels: shapes sample it.
priv fn white() : vec2 { vec2(1.5, 1.5) }

priv fn vtx(f32 x, f32 y, f32 u, f32 v, Rgba8 c) : gfx.UiVertex { gfx.UiVertex { pos: vec2(x, y), uv: vec2(u, v), color: c } }

impl DrawList {
    fn new() : DrawList {
        DrawList { vertices: List<gfx.UiVertex>(), indices: List<u32>(), cmds: List<DrawCmd>(), clips: List<Rect>(), rawUvs: List<int>() }
    }

    // reset empties the list for a new frame, keeping its memory.
    fn reset(ref self, Rect clip) {
        ref self.vertices.clear();
        ref self.indices.clear();
        ref self.cmds.clear();
        ref self.clips.clear();
        ref self.rawUvs.clear();
        ref self.clips.push(clip);
    }

    fn clip(view self) : Rect { self.clips[self.clips.len() - 1] }

    // pushClip narrows drawing to r (within the current clip).
    fn pushClip(ref self, Rect r) {
        let c = self.clip().intersect(r);
        ref self.clips.push(c);
    }

    fn popClip(ref self) {
        if self.clips.len() > 1 { ref self.clips.pop(); }
    }

    // setClip limits drawing to r, not narrowed by the current clip (a
    // window's menu bar, outside its content), until popClip.
    fn setClip(ref self, Rect r) { ref self.clips.push(r); }

    // reserve starts or continues the command for the current clip and
    // texture, and returns the index of the next vertex.
    priv fn reserve(ref self, int idx, int texture = 0) : u32 {
        let c = self.clip();
        let n = self.cmds.len();
        if n == 0 || self.cmds[n - 1].clip != c || self.cmds[n - 1].texture != texture {
            ref self.cmds.push(DrawCmd { clip: c, texture: texture, indexOffset: self.indices.len(), indexCount: 0 });
        }
        self.cmds[self.cmds.len() - 1].indexCount += idx;
        u32(self.vertices.len())
    }

    // quad adds a rectangle with uvs from (u0, v0) to (u1, v1).
    fn quad(ref self, f32 x0, f32 y0, f32 x1, f32 y1, f32 u0, f32 v0, f32 u1, f32 v1, Rgba8 c) {
        let b = ref self.reserve(6);
        ref self.vertices.push(vtx(x0, y0, u0, v0, c));
        ref self.vertices.push(vtx(x1, y0, u1, v0, c));
        ref self.vertices.push(vtx(x1, y1, u1, v1, c));
        ref self.vertices.push(vtx(x0, y1, u0, v1, c));
        ref self.indices.push(b);
        ref self.indices.push(b + 1);
        ref self.indices.push(b + 2);
        ref self.indices.push(b);
        ref self.indices.push(b + 2);
        ref self.indices.push(b + 3);
    }

    // sprite draws the w x h texels of the atlas at (ax, ay) with their
    // top-left corner at (x, y), texel for texel, colour c multiplying them
    // (an icon baked into the atlas: icons.bi).
    fn sprite(ref self, f32 x, f32 y, int ax, int ay, int w, int h, Rgba8 c) {
        if w <= 0 || h <= 0 || c.a == 0 { return; }
        let fw = f32(w);
        let fh = f32(h);
        if !Rect.new(x, y, fw, fh).overlaps(self.clip()) { return; }
        let u = f32(ax);
        let v = f32(ay);
        ref self.quad(x, y, x + fw, y + fh, u, v, u + fw, v + fh, c);
    }

    // image draws texture (a program's image, not 0) over r: uv0 is the
    // texture coordinate at r's top-left corner and uv1 at its
    // bottom-right, 0 to 1 across the image; tint multiplies its colors.
    fn image(ref self, int texture, Rect r, vec2 uv0, vec2 uv1, Rgba8 tint) {
        if r.w <= 0.0 || r.h <= 0.0 || tint.a == 0 || !r.overlaps(self.clip()) { return; }
        ref self.imageQuad(texture, [vec2(r.x, r.y), vec2(r.right(), r.y), vec2(r.right(), r.bottom()), vec2(r.x, r.bottom())],
            [uv0, vec2(uv1.x, uv0.y), uv1, vec2(uv0.x, uv1.y)], tint);
    }

    // imageQuad draws texture over any four corners p (in order around the
    // quad), corner k showing uv[k] (ImGui's AddImageQuad): a turned,
    // mirrored or sheared picture.
    fn imageQuad(ref self, int texture, [4]vec2 p, [4]vec2 uv, Rgba8 tint) {
        if tint.a == 0 { return; }
        let lo = vec2(min(min(p[0].x, p[1].x), min(p[2].x, p[3].x)), min(min(p[0].y, p[1].y), min(p[2].y, p[3].y)));
        let hi = vec2(max(max(p[0].x, p[1].x), max(p[2].x, p[3].x)), max(max(p[0].y, p[1].y), max(p[2].y, p[3].y)));
        if !Rect.new(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y).overlaps(self.clip()) { return; }
        let b = ref self.reserve(6, texture);
        let at = self.vertices.len();
        for k in 0..4 { ref self.vertices.push(vtx(p[k].x, p[k].y, uv[k].x, uv[k].y, tint)); }
        ref self.indices.push(b);
        ref self.indices.push(b + 1);
        ref self.indices.push(b + 2);
        ref self.indices.push(b);
        ref self.indices.push(b + 2);
        ref self.indices.push(b + 3);
        let n = self.rawUvs.len();
        if n > 0 && self.rawUvs[n - 1] == at {
            self.rawUvs[n - 1] = at + 4;
        } else {
            ref self.rawUvs.push(at);
            ref self.rawUvs.push(at + 4);
        }
    }

    // placeholder adds a quad that is drawn here, under what follows, but
    // placed and coloured later by setQuad (a table row's background, whose
    // height is known once its cells are laid out). Until then it is empty
    // and draws nothing. It returns the quad's first vertex.
    fn placeholder(ref self) : int {
        let b = ref self.reserve(6);
        let w = white();
        let none = rgba(0, 0, 0, 0);
        for k in 0..4 { ref self.vertices.push(vtx(0.0, 0.0, w.x, w.y, none)); }
        ref self.indices.push(b);
        ref self.indices.push(b + 1);
        ref self.indices.push(b + 2);
        ref self.indices.push(b);
        ref self.indices.push(b + 2);
        ref self.indices.push(b + 3);
        int(b)
    }

    // setQuad places a placeholder's quad over r in colour c.
    fn setQuad(ref self, int at, Rect r, Rgba8 c) {
        self.vertices[at].pos = vec2(r.x, r.y);
        self.vertices[at + 1].pos = vec2(r.right(), r.y);
        self.vertices[at + 2].pos = vec2(r.right(), r.bottom());
        self.vertices[at + 3].pos = vec2(r.x, r.bottom());
        for k in 0..4 { self.vertices[at + k].color = c; }
    }

    // rect fills a rectangle; nothing for an empty one or one outside the clip.
    fn rect(ref self, Rect r, Rgba8 c) {
        if r.w <= 0.0 || r.h <= 0.0 || c.a == 0 || !r.overlaps(self.clip()) { return; }
        let w = white();
        ref self.quad(r.x, r.y, r.right(), r.bottom(), w.x, w.y, w.x, w.y, c);
    }

    // border outlines a rectangle with lines t pixels thick, inside it.
    fn border(ref self, Rect r, Rgba8 c, f32 t) {
        ref self.rect(Rect.new(r.x, r.y, r.w, t), c);
        ref self.rect(Rect.new(r.x, r.bottom() - t, r.w, t), c);
        ref self.rect(Rect.new(r.x, r.y + t, t, r.h - 2.0 * t), c);
        ref self.rect(Rect.new(r.right() - t, r.y + t, t, r.h - 2.0 * t), c);
    }

    fn triangle(ref self, vec2 a, vec2 b, vec2 c, Rgba8 col) {
        let base = ref self.reserve(3);
        let w = white();
        ref self.vertices.push(vtx(a.x, a.y, w.x, w.y, col));
        ref self.vertices.push(vtx(b.x, b.y, w.x, w.y, col));
        ref self.vertices.push(vtx(c.x, c.y, w.x, w.y, col));
        ref self.indices.push(base);
        ref self.indices.push(base + 1);
        ref self.indices.push(base + 2);
    }

    // line draws a segment t pixels wide (a quad along it).
    fn line(ref self, vec2 a, vec2 b, Rgba8 col, f32 t) {
        let d = b - a;
        let len = d.length;
        if len <= 0.0 { return; }
        let n = vec2(-d.y, d.x) * (t * 0.5 / len);
        let base = ref self.reserve(6);
        let w = white();
        ref self.vertices.push(vtx(a.x + n.x, a.y + n.y, w.x, w.y, col));
        ref self.vertices.push(vtx(b.x + n.x, b.y + n.y, w.x, w.y, col));
        ref self.vertices.push(vtx(b.x - n.x, b.y - n.y, w.x, w.y, col));
        ref self.vertices.push(vtx(a.x - n.x, a.y - n.y, w.x, w.y, col));
        ref self.indices.push(base);
        ref self.indices.push(base + 1);
        ref self.indices.push(base + 2);
        ref self.indices.push(base);
        ref self.indices.push(base + 2);
        ref self.indices.push(base + 3);
    }

    // text draws a line of text with its top-left corner at (x, y), each
    // glyph on whole pixels so that it maps texel for texel onto the atlas.
    // It returns the pen's final x.
    fn text(ref self, ref Typeface face, f32 x, f32 y, view str s, Rgba8 c) : f32 {
        let clip = self.clip();
        let base = (y + f32(face.ascent)).floor();
        var pen = x;
        var i = 0;
        while i < s.len() {
            let (cp, n) = utf8Decode(s, i);
            i += n;
            let g = ref face.glyph(cp);
            if g.w > 0 {
                let gx = (pen + 0.5).floor() + f32(g.x0);
                let gy = base + f32(g.y0);
                let gw = f32(g.w);
                let gh = f32(g.h);
                if gx < clip.right() && gx + gw > clip.x && gy < clip.bottom() && gy + gh > clip.y {
                    let u = f32(g.ax);
                    let v = f32(g.ay);
                    ref self.quad(gx, gy, gx + gw, gy + gh, u, v, u + gw, v + gh, c);
                }
            }
            pen += g.advance;
        }
        pen
    }
}

// DrawData is a whole frame: the layers' lists joined back to front, with
// uvs normalized to the atlas's size and runs that share a clip rectangle
// and texture merged into one command. Draw cmds in order, each as
// drawIndexed(indexCount, firstIndex: indexOffset) with its scissor rect.
struct DrawData {
    int width;
    int height;
    List<gfx.UiVertex> vertices;
    List<u32> indices;
    List<DrawCmd> cmds;
    int atlasWidth;
    int atlasHeight;
    int atlasVersion;
}

impl DrawData {
    fn new(int width, int height) : DrawData {
        DrawData {
            width: width, height: height, vertices: List<gfx.UiVertex>(), indices: List<u32>(), cmds: List<DrawCmd>(),
            atlasWidth: 1, atlasHeight: 1, atlasVersion: 0,
        }
    }

    // append adds a layer on top of what is there.
    fn append(ref self, view DrawList l) {
        let base = self.vertices.len();
        let ibase = self.indices.len();
        let sx = 1.0 / f32(self.atlasWidth);
        let sy = 1.0 / f32(self.atlasHeight);
        for v in l.vertices {
            ref self.vertices.push(gfx.UiVertex { pos: v.pos, uv: vec2(v.uv.x * sx, v.uv.y * sy), color: v.color });
        }
        // images' uvs are their own, not the atlas's
        var k = 0;
        while k + 1 < l.rawUvs.len() {
            for i in l.rawUvs[k]..l.rawUvs[k + 1] { self.vertices[base + i].uv = l.vertices[i].uv; }
            k += 2;
        }
        for i in l.indices { ref self.indices.push(i + u32(base)); }
        for c in l.cmds {
            let n = self.cmds.len();
            let off = c.indexOffset + ibase;
            var merge = false;
            if n > 0 {
                let last = self.cmds[n - 1];
                merge = last.clip == c.clip && last.texture == c.texture && last.indexOffset + last.indexCount == off;
            }
            if merge {
                self.cmds[n - 1].indexCount += c.indexCount;
            } else {
                ref self.cmds.push(DrawCmd { clip: c.clip, texture: c.texture, indexOffset: off, indexCount: c.indexCount });
            }
        }
    }

    fn triangleCount(view self) : int { self.indices.len() / 3 }

    // checksum is an FNV-1a hash of the vertices, indices and commands, for
    // tests: positions and uvs at 1/64 pixel or texel.
    fn checksum(view self) : u64 {
        var u64 h = 1469598103934665603;
        for v in self.vertices {
            h = fnvInt(h, int((v.pos.x * 64.0).round()));
            h = fnvInt(h, int((v.pos.y * 64.0).round()));
            h = fnvInt(h, int((v.uv.x * f32(self.atlasWidth) * 64.0).round()));
            h = fnvInt(h, int((v.uv.y * f32(self.atlasHeight) * 64.0).round()));
            h = fnvInt(h, (int(v.color.r) << 24) | (int(v.color.g) << 16) | (int(v.color.b) << 8) | int(v.color.a));
        }
        for i in self.indices { h = fnvInt(h, int(i)); }
        for c in self.cmds {
            h = fnvInt(h, int(c.clip.x));
            h = fnvInt(h, int(c.clip.y));
            h = fnvInt(h, int(c.clip.w));
            h = fnvInt(h, int(c.clip.h));
            h = fnvInt(h, c.indexOffset);
            h = fnvInt(h, c.indexCount);
            if c.texture != 0 { h = fnvInt(h, c.texture); }
        }
        h
    }
}

priv fn fnvInt(u64 h, int v) : u64 {
    var x = h;
    var u = u64.wrap(v);
    for k in 0..8 {
        x = (x ^ (u & 0xff)) * 1099511628211;
        u = u >> 8;
    }
    x
}
