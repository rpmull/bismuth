// std.gfx drawing on a headless device, for tests/rt_gpu.bi.
//
// "color:" and "ui:" draw the same triangles as draw.bi into 8x8 RGBA8
// render targets and print their pixels in the same form, so the test
// compares them with draw.bi's CPU rasterizer: the color pass with a
// uniform block and an immutable vertex buffer, the GUI pass with a
// dynamic vertex buffer, an index buffer, a texture and a sampler (and
// no blending, as the CPU writes the fragment stage's result). The checks after them print "ok <what>" or "FAIL <what>":
// scissor rectangles, depth testing, culling and winding, encoders
// translated in the order they were made (recorded on other threads),
// uniforms changing per draw, updateImage, and stale handles; then
// shaders loaded from the .bishader packages `bic shader` wrote to
// $BISMUTH_TEST_SHADERS (from draw.bi), and none compiled from source
// where bic precompiled them for this backend. It prints "source
// compiles: <n>" (Device.sourceCompiles), which check-gui.sh reads.
import std.gfx;
import std.os;

const W = 8;
const H = 8;

fn target(gfx.Device dev, int w, int h) : gfx.Image {
    dev.image({ width: w, height: h, format: .Rgba8, renderTarget: true }).expect("render target")
}

fn printImage(view List<u8> px, int w, int h) {
    for y in 0..h {
        for x in 0..w {
            let i = (y * w + x) * 4;
            print("{x} {y} {px[i]} {px[i + 1]} {px[i + 2]} {px[i + 3]}");
        }
    }
}

fn colorPass(gfx.Device dev) {
    let pip = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8,
    }).expect("color pipeline");
    var vs = List<gfx.ColorVertex>();
    ref vs.push(gfx.ColorVertex { pos: vec3(-0.95, 0.9, 0.0), color: vec4(1.0, 0.0, 0.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(0.85, 0.95, 0.0), color: vec4(0.0, 1.0, 0.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(-0.9, -0.7, 0.0), color: vec4(0.0, 0.0, 1.0, 0.5) });
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    var xf = mat4.identity();
    xf.m[12] = 0.05;
    xf.m[13] = -0.05;
    let rt = target(dev, W, H);
    if !dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) }) { panic("beginPass"); }
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: xf });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    print("color:");
    printImage(px, W, H);
}

fn uiPass(gfx.Device dev) {
    let pip = dev.pipeline({
        vertex: core.shader(gfx.uiVs), fragment: core.shader(gfx.uiFs), colorFormat: .Rgba8,
    }).expect("ui pipeline");
    let white = Rgba8.new(255, 255, 255, 255);
    let half = Rgba8.new(255, 255, 255, 128);
    var corners = List<gfx.UiVertex>();
    ref corners.push(gfx.UiVertex { pos: vec2(1.0, 1.0), uv: vec2(0.0, 0.0), color: white });
    ref corners.push(gfx.UiVertex { pos: vec2(7.0, 1.0), uv: vec2(1.0, 0.0), color: white });
    ref corners.push(gfx.UiVertex { pos: vec2(7.0, 7.0), uv: vec2(1.0, 1.0), color: half });
    ref corners.push(gfx.UiVertex { pos: vec2(1.0, 7.0), uv: vec2(0.0, 1.0), color: half });
    let List<u32> indices = [0, 1, 2, 0, 2, 3];
    let vb = dev.buffer({ usage: .Vertex, size: 16, dynamic: true }).expect("dynamic vertex buffer");
    let ib = dev.buffer({ usage: .Index, data: gfx.bytes(indices) }).expect("index buffer");
    let List<u8> texels = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128];
    let tex = dev.image({ width: 2, height: 2, data: gfx.bytes(texels) }).expect("texture");
    let smp = dev.sampler({ filter: .Nearest }).expect("sampler");
    let bind = dev.bindings({ vertex: [vb], index: ib, images: [tex], samplers: [smp] }).expect("bindings");
    let rt = target(dev, W, H);
    dev.update(vb, gfx.bytes(corners));     // grows the buffer from 16 bytes
    if !dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) }) { panic("beginPass"); }
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.UiUniforms.forScreen(f32(W), f32(H)));
    ref enc.drawIndexed(6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    print("ui:");
    printImage(px, W, H);
}

fn check(bool ok, str what) {
    if ok { print("ok {what}"); } else { print("FAIL {what}"); }
}

fn pixel(view List<u8> px, int w, int x, int y) : [4]int {
    let i = (y * w + x) * 4;
    [int(px[i]), int(px[i + 1]), int(px[i + 2]), int(px[i + 3])]
}

// quad is two triangles covering clip rect [x0, x1] x [y0, y1] at depth z,
// counter-clockwise on screen.
fn quad(ref List<gfx.ColorVertex> vs, f32 x0, f32 y0, f32 x1, f32 y1, f32 z, vec4 c) {
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y1, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y1, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y1, z), color: c });
}

fn checks(gfx.Device dev) {
    let S = 16;
    let id = gfx.Transform { mvp: mat4.identity() };
    var vs = List<gfx.ColorVertex>();
    quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 0.0, 0.0, 1.0));     // 0: red, whole target, z 0.5
    quad(ref vs, -1.0, -1.0, 0.0, 1.0, 0.25, vec4(0.0, 1.0, 0.0, 1.0));    // 6: green, left half, nearer
    quad(ref vs, 0.0, -1.0, 1.0, 1.0, 0.75, vec4(0.0, 0.0, 1.0, 1.0));     // 12: blue, right half, farther
    // 18: a clockwise (on screen) triangle over the whole target
    ref vs.push(gfx.ColorVertex { pos: vec3(-1.0, -1.0, 0.0), color: vec4(1.0, 1.0, 0.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(-1.0, 3.0, 0.0), color: vec4(1.0, 1.0, 0.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(3.0, -1.0, 0.0), color: vec4(1.0, 1.0, 0.0, 1.0) });
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pipeline");
    let rt = target(dev, S, S);

    // scissor: only the top-left 4x4 pixels are drawn
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, id);
    ref enc.setScissor({ x: 0, y: 0, w: 4, h: 4 });
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    var px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 3, 3) == [255, 0, 0, 255] && pixel(px, S, 4, 3)[3] == 0 && pixel(px, S, 3, 4)[3] == 0, "scissor");

    // depth: green (nearer) wins over red on the left; red over blue (farther) on the right
    let depth = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true }).expect("depth target");
    let zpip = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F,
        depthCompare: .Less, depthWrite: true,
    }).expect("depth pipeline");
    dev.beginPass({ color: rt, depth: depth });
    enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, id);
    ref enc.draw(0, 6);
    ref enc.draw(6, 6);
    ref enc.draw(12, 6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 2, 8) == [0, 255, 0, 255] && pixel(px, S, 13, 8) == [255, 0, 0, 255], "depth test");

    // culling: back faces culled with counter-clockwise front faces drops
    // the clockwise triangle and keeps the counter-clockwise quad
    let cull = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, cull: .Back,
    }).expect("cull pipeline");
    dev.beginPass({ color: rt });
    enc = dev.encoder();
    ref enc.setPipeline(cull);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, id);
    ref enc.draw(18, 3);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 8, 8) == [0, 0, 0, 255], "a clockwise triangle is a back face");
    dev.beginPass({ color: rt });
    enc = dev.encoder();
    ref enc.setPipeline(cull);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, id);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 8, 8) == [255, 0, 0, 255], "a counter-clockwise quad is a front face");

    // encoders made in order and recorded on other threads: each covers
    // the target in its own color, so the last one made shows
    dev.beginPass({ color: rt });
    var encs = List<gfx.Encoder>();
    for i in 0..4 { ref encs.push(dev.encoder()); }
    parallel for i in 0..4 {
        var e = encs[i];
        ref e.setPipeline(pip);
        ref e.setBindings(bind);
        var m = mat4.identity();
        m.m[0] = 1.0 - f32(i) * 0.2;    // nested quads, the first made widest
        ref e.setUniforms(0, gfx.Transform { mvp: m });
        ref e.draw(i == 3 ? 12 : 0, 6);
    }
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 9, 8) == [0, 0, 255, 255] && pixel(px, S, 0, 8) == [255, 0, 0, 255], "encoders in the order they were made");

    // a uniform per draw: 16 one-pixel-wide columns
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    for c in 0..S {
        var m = mat4.identity();
        m.m[0] = 1.0 / f32(S);                              // the quad is one pixel wide
        m.m[12] = (f32(c) + 0.5) / f32(S) * 2.0 - 1.0;     // centered on column c
        ref enc.setUniforms(0, gfx.Transform { mvp: m });
        ref enc.draw(c % 2 == 0 ? 0 : 12, 6);
    }
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    var cols = true;
    for c in 0..S {
        let want = c % 2 == 0 ? [255, 0, 0, 255] : [0, 0, 255, 255];
        if pixel(px, S, c, 5) != want { cols = false; }
    }
    check(cols, "uniforms per draw");

    // updateImage replaces a texture's pixels
    let tpip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), colorFormat: .Rgba8 }).expect("sprite pipeline");
    var sv = List<gfx.SpriteVertex>();
    let wc = vec4(1.0, 1.0, 1.0, 1.0);
    ref sv.push(gfx.SpriteVertex { pos: vec2(-1.0, -1.0), uv: vec2(0.0, 1.0), color: wc });
    ref sv.push(gfx.SpriteVertex { pos: vec2(3.0, -1.0), uv: vec2(2.0, 1.0), color: wc });
    ref sv.push(gfx.SpriteVertex { pos: vec2(-1.0, 3.0), uv: vec2(0.0, -1.0), color: wc });
    let svb = dev.buffer({ usage: .Vertex, data: gfx.bytes(sv) }).expect("sprite vertices");
    let List<u8> one = [10, 20, 30, 255];
    let tex = dev.image({ width: 1, height: 1, data: gfx.bytes(one) }).expect("texture");
    let smp = dev.sampler({}).expect("sampler");
    let tbind = dev.bindings({ vertex: [svb], images: [tex], samplers: [smp] }).expect("bindings");
    let List<u8> other = [200, 100, 50, 255];
    dev.updateImage(tex, gfx.bytes(other));
    dev.beginPass({ color: rt });
    enc = dev.encoder();
    ref enc.setPipeline(tpip);
    ref enc.setBindings(tbind);
    ref enc.setUniforms(0, id);
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 7, 7) == [200, 100, 50, 255], "updateImage");

    // blending: half-transparent white over opaque black
    let blend = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), colorFormat: .Rgba8, blend: .Alpha }).expect("blend pipeline");
    let List<u8> halfWhite = [255, 255, 255, 128];
    let htex = dev.image({ width: 1, height: 1, data: gfx.bytes(halfWhite) }).expect("texture");
    let hbind = dev.bindings({ vertex: [svb], images: [htex], samplers: [smp] }).expect("bindings");
    dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setPipeline(blend);
    ref enc.setBindings(hbind);
    ref enc.setUniforms(0, id);
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    let bp = pixel(px, S, 7, 7);
    check(bp[0] >= 127 && bp[0] <= 129 && bp[1] == bp[0] && bp[3] == 255, "alpha blending");
    dev.destroyBindings(hbind);

    // a destroyed buffer's handle goes stale, and its slot's next one differs
    dev.destroyBindings(tbind);
    dev.destroyBuffer(svb);
    let again = dev.buffer({ usage: .Vertex, data: gfx.bytes(sv) }).expect("vertex buffer");
    check(again.id != svb.id && (again.id & 65535) == (svb.id & 65535), "generational handles");
    match dev.bindings({ vertex: [svb] }) {
        Ok(b) => check(false, "a stale handle is refused"),
        Err(e) => check(true, "a stale handle is refused"),
    }
    // objects destroyed right after the frames that used them were
    // committed stay alive until those frames are done
    for f in 0..8 {
        let fvb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
        let fbind = dev.bindings({ vertex: [fvb] }).expect("bindings");
        let fpip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pipeline");
        dev.beginPass({ color: rt });
        enc = dev.encoder();
        ref enc.setPipeline(fpip);
        ref enc.setBindings(fbind);
        ref enc.setUniforms(0, id);
        for k in 0..200 { ref enc.draw(0, 6); }
        dev.endPass();
        dev.commit();
        dev.destroyBindings(fbind);
        dev.destroyBuffer(fvb);
        dev.destroyPipeline(fpip);
    }
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 8, 8) == [255, 0, 0, 255], "destroying objects the frames in flight use");
    // 16-bit indices: a quad over the whole target from four corners
    let List<u16> idx16 = [0, 1, 2, 0, 2, 3];
    var corners = List<gfx.ColorVertex>();
    for c in [vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0)] {
        ref corners.push(gfx.ColorVertex { pos: vec3(c.x, c.y, 0.0), color: vec4(0.0, 1.0, 0.0, 1.0) });
    }
    let cvb = dev.buffer({ usage: .Vertex, data: gfx.bytes(corners) }).expect("vertex buffer");
    let ib16 = dev.buffer({ usage: .Index, data: gfx.bytes(idx16) }).expect("16-bit index buffer");
    let bind16 = dev.bindings({ vertex: [cvb], index: ib16 }).expect("bindings");
    let pip16 = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, indexType: .U16 }).expect("pipeline");
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setBindings(bind16);       // before the pipeline: the index type comes from it
    ref enc.setPipeline(pip16);
    ref enc.setUniforms(0, id);
    ref enc.drawIndexed(6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 1, 1) == [0, 255, 0, 255] && pixel(px, S, 14, 14) == [0, 255, 0, 255], "16-bit indices");

    let st = dev.stats();
    check(st.passes == 1 && st.draws == 1 && st.encoders == 1, "stats");
}

// sameShader compares a loaded package with the stage this program was
// compiled with; DXBC and Metal libraries are not compared, as the
// compilers need not make the same bytes twice.
fn sameShader(view ShaderCode a, view ShaderCode b) : bool {
    if a.stage != b.stage || a.name != b.name || a.entry != b.entry || a.spirv != b.spirv || a.msl != b.msl || a.hlsl != b.hlsl { return false; }
    if a.bufferCount != b.bufferCount || a.attrCount != b.attrCount || a.bindingCount != b.bindingCount { return false; }
    for i in 0..int(a.bufferCount) {
        if a.buffers[i].stride != b.buffers[i].stride || a.buffers[i].instance != b.buffers[i].instance { return false; }
    }
    for i in 0..int(a.attrCount) {
        let x = a.attrs[i];
        let y = b.attrs[i];
        if x.location != y.location || x.buffer != y.buffer || x.offset != y.offset || x.format != y.format { return false; }
    }
    for i in 0..int(a.bindingCount) {
        let x = a.bindings[i];
        let y = b.bindings[i];
        if x.kind != y.kind || x.slot != y.slot || x.size != y.size || x.set != y.set || x.binding != y.binding || x.metal != y.metal || x.hlsl != y.hlsl { return false; }
    }
    true
}

fn packages(gfx.Device dev) {
    let dir = os.env("BISMUTH_TEST_SHADERS") ?? "";
    if dir == "" {
        print("FAIL shader packages: BISMUTH_TEST_SHADERS is not set");
        return;
    }
    let lv = gfx.loadShader("{dir}/colorVs.bishader").expect("colorVs.bishader");
    let lf = gfx.loadShader("{dir}/colorFs.bishader").expect("colorFs.bishader");
    check(sameShader(lv, core.shader(gfx.colorVs)) && sameShader(lf, core.shader(gfx.colorFs)), "shader packages hold what core.shader gives");
    var vs = List<gfx.ColorVertex>();
    quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 1.0, 0.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let pip = dev.pipeline({ vertex: lv, fragment: lf, colorFormat: .Rgba8 }).expect("pipeline from packages");
    let rt = target(dev, 4, 4);
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 2, 2) == [0, 255, 0, 255], "drawing with shaders from packages");
}

// precompiled checks that no shader was compiled from source where bic
// gave this backend a binary: SPIR-V for Vulkan always, DXBC when bic ran
// on Windows, a Metal library when it ran on a Mac with Xcode.
fn precompiled(gfx.Device dev) {
    let n = dev.sourceCompiles();
    print("source compiles: {n}");
    let c = core.shader(gfx.colorVs);
    let b = dev.backend();
    let have = (os.env("BISMUTH_SHADER_BINARIES") ?? "") != "0" && (b == gfx.Backend.Vulkan
            || ((b == gfx.Backend.D3D11 || b == gfx.Backend.D3D12) && c.dxbc.len() > 0)
            || (b == gfx.Backend.Metal && c.metallib.len() > 0));
    check(!have || n == 0, "no shader compiled from source where bic precompiled it ({n} were)");
}

fn main() {
    let dev = match gfx.headless() {
        Ok(d) => d,
        Err(e) => {
            print("skip: {e}");
            return;
        },
    };
    eprint("adapter: {dev.adapter()}");
    colorPass(dev);
    uiPass(dev);
    checks(dev);
    packages(dev);
    precompiled(dev);
    dev.close();
}
