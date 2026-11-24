// The CPU reference renderer: draws a frame's DrawData into an image the
// way the GPU path will (docs/graphics.md, "std ui on the renderer"). It
// runs the same shaders, gfx.uiVs and gfx.uiFs, on the CPU, rasterizes
// with the GPU rules (pixel centers, 1/16-pixel vertex snapping, top-left
// fill rule, scissor rectangles) in integers, and blends with
// src * a + dst * (1 - a). Tests check its pixels; tools can use it to
// draw a GUI with no GPU at all.

// renderFrame draws d over img, sampling atlas (the Typeface's, same size as
// when the frame ended). Images (drawImage) need renderFrameWith.
fn renderFrame(view DrawData d, view Atlas atlas, ref image.Image img) {
    renderFrameWith(d, atlas, Map<int, image.Image>(), ref img);
}

// renderFrameWith is renderFrame with the program's images: textures
// maps each texture id drawImage and image were given to the image it
// names, sampled with bilinear filtering as the Gpu does (commands with an
// id it lacks are skipped).
fn renderFrameWith(view DrawData d, view Atlas atlas, view Map<int, image.Image> textures, ref image.Image img) {
    // the textures a GPU would sample: Atlas.rgba's texels, and each image's
    var texels = List<List<vec4>>();
    var atlasTexels = List<vec4>.withCapacity(atlas.width * atlas.height);
    for p in atlas.pixels { ref atlasTexels.push(vec4(1.0, 1.0, 1.0, f32(p) / 255.0)); }
    ref texels.push(atlasTexels);
    var List<int> ids = [0];
    var List<ivec2> sizes = [ivec2(i32(atlas.width), i32(atlas.height))];
    for c in d.cmds {
        if ids.contains(c.texture) { continue; }
        let src = textures.get(c.texture);
        if src == null { continue; }
        var t = List<vec4>.withCapacity(src.w * src.h);
        for y in 0..src.h {
            for x in 0..src.w {
                let p = src[x, y];
                ref t.push(vec4(f32(p.r) / 255.0, f32(p.g) / 255.0, f32(p.b) / 255.0, f32(p.a) / 255.0));
            }
        }
        ref texels.push(t);
        ref ids.push(c.texture);
        ref sizes.push(ivec2(i32(src.w), i32(src.h)));
    }
    let nearest = Sampler { filter: SamplerFilter.Nearest };
    let linear = Sampler { filter: SamplerFilter.Linear };
    let u = gfx.UiUniforms.forScreen(f32(d.width), f32(d.height));
    for c in d.cmds {
        let ti = ids.indexOf(c.texture);
        if ti == null { continue; }
        let tex = Texture2D.new(sizes[ti].x, sizes[ti].y, texels[ti].asSlice());
        let smp = c.texture == 0 ? nearest : linear;
        // the scissor rectangle, in whole pixels inside the image
        let x0 = max(int(c.clip.x.floor()), 0);
        let y0 = max(int(c.clip.y.floor()), 0);
        let x1 = min(int(c.clip.right().ceil()), img.w);
        let y1 = min(int(c.clip.bottom().ceil()), img.h);
        if x0 >= x1 || y0 >= y1 { continue; }
        let scissor = ScissorBox { x0: x0, y0: y0, x1: x1, y1: y1 };
        var k = c.indexOffset;
        while k + 3 <= c.indexOffset + c.indexCount {
            let a = gfx.uiVs(d.vertices[int(d.indices[k])], u);
            let b = gfx.uiVs(d.vertices[int(d.indices[k + 1])], u);
            let e = gfx.uiVs(d.vertices[int(d.indices[k + 2])], u);
            drawTriangle(ref img, scissor, a, b, e, d.width, d.height, tex, smp);
            k += 3;
        }
    }
}

struct ScissorBox {
    int x0;
    int y0;
    int x1;
    int y1;
}

// snap is a clip-space position's window position in 1/16 pixels.
priv fn snap(vec4 p, int width, int height) : ivec2 {
    let x = (f64(p.x) + 1.0) * 0.5 * f64(width) * 16.0;
    let y = (1.0 - f64(p.y)) * 0.5 * f64(height) * 16.0;
    ivec2(i32(x.round()), i32(y.round()))
}

// edge is twice the signed area of (a, b, p): positive on the inside.
priv fn edge(ivec2 a, ivec2 b, int px, int py) : int {
    (int(b.x) - int(a.x)) * (py - int(a.y)) - (int(b.y) - int(a.y)) * (px - int(a.x))
}

// topLeft reports whether pixels exactly on edge a -> b are inside: those
// on a top edge (flat, the inside below) or a left edge (going up, y down).
priv fn topLeft(ivec2 a, ivec2 b) : bool { (a.y == b.y && b.x > a.x) || b.y < a.y }

priv fn floor16(int v) : int { v >= 0 ? v / 16 : -((-v + 15) / 16) }

priv fn drawTriangle(ref image.Image img, ScissorBox s, gfx.UiVaryings va, gfx.UiVaryings vb0, gfx.UiVaryings vc0, int width, int height, view Texture2D tex, Sampler smp) {
    let a = snap(va.pos, width, height);
    var b = snap(vb0.pos, width, height);
    var c = snap(vc0.pos, width, height);
    var vb = vb0;
    var vc = vc0;
    var area = edge(a, b, int(c.x), int(c.y));
    if area == 0 { return; }
    if area < 0 {
        // both windings draw: make it positive
        let t = b;
        b = c;
        c = t;
        let tv = vb;
        vb = vc;
        vc = tv;
        area = -area;
    }
    let bias0 = topLeft(b, c) ? 0 : 1;
    let bias1 = topLeft(c, a) ? 0 : 1;
    let bias2 = topLeft(a, b) ? 0 : 1;
    let minX = max(floor16(min(int(a.x), min(int(b.x), int(c.x)))), s.x0);
    let minY = max(floor16(min(int(a.y), min(int(b.y), int(c.y)))), s.y0);
    let maxX = min(floor16(max(int(a.x), max(int(b.x), int(c.x)))), s.x1 - 1);
    let maxY = min(floor16(max(int(a.y), max(int(b.y), int(c.y)))), s.y1 - 1);
    let inv = 1.0 / f64(area);
    var y = minY;
    while y <= maxY {
        let py = y * 16 + 8;
        var x = minX;
        while x <= maxX {
            let px = x * 16 + 8;
            let w0 = edge(b, c, px, py);
            let w1 = edge(c, a, px, py);
            let w2 = edge(a, b, px, py);
            if w0 >= bias0 && w1 >= bias1 && w2 >= bias2 {
                let l0 = f32(f64(w0) * inv);
                let l1 = f32(f64(w1) * inv);
                let l2 = f32(f64(w2) * inv);
                let frag = gfx.UiVaryings {
                    pos: vec4(f32(x) + 0.5, f32(y) + 0.5, 0.0, 1.0),
                    uv: va.uv * l0 + vb.uv * l1 + vc.uv * l2,
                    color: va.color * l0 + vb.color * l1 + vc.color * l2,
                };
                let src = gfx.uiFs(frag, tex, smp);
                blend(ref img, x, y, src);
            }
            x += 1;
        }
        y += 1;
    }
}

// blend mixes src over the pixel at (x, y): straight (not premultiplied)
// alpha, as the GPU pipeline's SrcAlpha, OneMinusSrcAlpha blend state.
priv fn blend(ref image.Image img, int x, int y, vec4 src) {
    let a = src.w.clampTo(0.0, 1.0);
    if a <= 0.0 { return; }
    let d = img[x, y];
    let k = 1.0 - a;
    img[x, y] = image.Color {
        r: u8.clamp((src.x * a + f32(d.r) / 255.0 * k) * 255.0 + 0.5),
        g: u8.clamp((src.y * a + f32(d.g) / 255.0 * k) * 255.0 + 0.5),
        b: u8.clamp((src.z * a + f32(d.b) / 255.0 * k) * 255.0 + 0.5),
        a: u8.clamp((a + f32(d.a) / 255.0 * k) * 255.0 + 0.5),
    };
}

// imageChecksum is an FNV-1a hash of every channel of every pixel, alpha
// included (image.Image's own checksum skips alpha).
fn imageChecksum(view image.Image img) : u64 {
    var u64 h = 1469598103934665603;
    for y in 0..img.h {
        for x in 0..img.w {
            let c = img[x, y];
            h = (h ^ u64(c.r)) * 1099511628211;
            h = (h ^ u64(c.g)) * 1099511628211;
            h = (h ^ u64(c.b)) * 1099511628211;
            h = (h ^ u64(c.a)) * 1099511628211;
        }
    }
    h
}
