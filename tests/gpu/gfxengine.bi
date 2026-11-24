// std.gfx features an engine renderer needs (bgfx's state, for
// Claymore), on a headless device, for tests/rt_gpu.bi: blend factors,
// operations, write masks, blend constants and alpha to coverage;
// depth-only passes, separate depth load actions and depth bias;
// screen-space derivatives; comparison samplers; several color targets;
// more pixel formats and sampler state; cube and array images. Each
// check prints "ok <what>" or "FAIL <what>"; "skip: <why>" when no
// backend opens.
import std.gfx;

// slopeFs writes the derivatives of the fragment's window position: 1
// per pixel across (ddx of x) and down (ddy of y), and fwidth of x halved.
@fragment
fn slopeFs(gfx.ColorVaryings i) : vec4 {
    vec4(ddx(i.pos.x), ddy(i.pos.y), fwidth(i.pos.xy).x * 0.5, 1.0)
}

// passVs passes color vertices through, so that a fragment stage's
// uniform block is slot 0.
@vertex
fn passVs(gfx.ColorVertex v) : gfx.ColorVaryings {
    gfx.ColorVaryings { pos: vec4(v.pos, 1.0), color: v.color }
}

struct ShadowParams {
    vec4 p;    // x: added to u; y: the reference depth
}

// shadowFs compares the reference depth with the shadow map at the
// pixel's position (shifted by p.x) into red and blue, and loads its
// depth into green.
@fragment
fn shadowFs(gfx.ColorVaryings i, DepthTexture2D shadow, SamplerCmp smp, @uniform ShadowParams sp) : vec4 {
    let size = shadow.size();
    let uv = i.pos.xy / vec2(f32(size.x), f32(size.y)) + vec2(sp.p.x, 0.0);
    let v = shadow.sampleCompare(smp, uv, sp.p.y);
    vec4(v, shadow.load(ivec2(i32(i.pos.x), i32(i.pos.y))), v, 1.0)
}

struct Two {
    vec4 a;
    vec4 b;
}

// twoFs writes two color targets: the vertex color, and half green.
@fragment
fn twoFs(gfx.ColorVaryings i) : Two {
    Two { a: i.color, b: vec4(0.0, 0.5, 0.0, 1.0) }
}

// probeFs samples its texture at the vertex color's (x, y), at level z.
@fragment
fn probeFs(gfx.ColorVaryings i, Texture2D t, Sampler s) : vec4 {
    t.sampleLevel(s, i.color.xy, i.color.z)
}

// cubeFs samples its cube image in the direction the vertex color
// gives (each channel 0..1 mapped to -1..1).
@fragment
fn cubeFs(gfx.ColorVaryings i, TextureCube t, Sampler s) : vec4 {
    t.sampleLevel(s, i.color.xyz * 2.0 - vec3(1.0, 1.0, 1.0), 0.0)
}

// layerFs samples its array image at the vertex color's (x, y), in layer
// z * 4 at level w * 4, and writes the layer count / 4 into alpha.
@fragment
fn layerFs(gfx.ColorVaryings i, Texture2DArray t, Sampler s) : vec4 {
    let c = t.sampleLevel(s, i.color.xy, i32(i.color.z * 4.0), i.color.w * 4.0);
    vec4(c.xyz, f32(t.size().z) / 4.0)
}

fn check(bool ok, str what) {
    if ok { print("ok {what}"); } else { print("FAIL {what}"); }
}

fn pixel(view List<u8> px, int w, int x, int y) : [4]int {
    let i = (y * w + x) * 4;
    [int(px[i]), int(px[i + 1]), int(px[i + 2]), int(px[i + 3])]
}

// near reports whether each channel of a pixel is within 2 of want.
fn near(view [4]int got, view [4]int want) : bool {
    for k in 0..4 {
        if (got[k] - want[k]).abs() > 2 { return false; }
    }
    true
}

fn target(gfx.Device dev, int w, int h, gfx.PixelFormat f = gfx.PixelFormat.Rgba8) : gfx.Image {
    dev.image({ width: w, height: h, format: f, renderTarget: true }).expect("render target")
}

// quad is two counter-clockwise triangles covering clip rect [x0, x1] x [y0, y1] at depth z.
fn quad(ref List<gfx.ColorVertex> vs, f32 x0, f32 y0, f32 x1, f32 y1, f32 z, vec4 c) {
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y1, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y0, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x1, y1, z), color: c });
    ref vs.push(gfx.ColorVertex { pos: vec3(x0, y1, z), color: c });
}

fn vsc() : ShaderCode { core.shader(gfx.colorVs) }
fn fsc() : ShaderCode { core.shader(gfx.colorFs) }

fn colorPipeline(gfx.Device dev, view gfx.PipelineDesc d) : gfx.Pipeline { dev.pipeline(d).expect("pipeline") }

// fill clears rt to clear, then draws one quad over it in color c with
// pip (after setting the blend constant k, when given), and reads rt back.
fn fill(gfx.Device dev, gfx.Pipeline pip, gfx.Image rt, gfx.Color clear, vec4 c, gfx.Color? k = null) : List<u8> {
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, c);
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    dev.beginPass({ color: rt, clear: clear });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    if k != null { ref enc.setBlendConstant(k); }
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);
    px
}

fn blendChecks(gfx.Device dev) {
    let rt = target(dev, 4, 4);
    let dst = gfx.rgba(0.5, 1.0, 0.25, 1.0);

    // multiply: dst * src
    let mul = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState { srcColor: .DstColor, dstColor: .Zero, srcAlpha: .DstAlpha, dstAlpha: .Zero } });
    var px = fill(dev, mul, rt, dst, vec4(0.5, 0.5, 1.0, 1.0));
    check(near(pixel(px, 4, 1, 1), [64, 128, 64, 255]), "multiply blending (DstColor, Zero): {pixel(px, 4, 1, 1)}");

    // bgfx's BLEND_ALPHA blends alpha with the source alpha too; Blend.Alpha adds it
    let a = vec4(1.0, 1.0, 1.0, 0.5);
    let straight = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState.alpha() });
    px = fill(dev, straight, rt, gfx.rgba(0.0, 0.0, 0.0, 1.0), a);
    check(near(pixel(px, 4, 2, 2), [128, 128, 128, 191]), "BlendState.alpha() blends alpha as color: {pixel(px, 4, 2, 2)}");
    let preset = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blend: .Alpha });
    px = fill(dev, preset, rt, gfx.rgba(0.0, 0.0, 0.0, 1.0), a);
    check(near(pixel(px, 4, 2, 2), [128, 128, 128, 255]), "Blend.Alpha adds the source alpha: {pixel(px, 4, 2, 2)}");

    // operations
    let mx = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState { opColor: .Max, opAlpha: .Min } });
    px = fill(dev, mx, rt, gfx.rgba(0.5, 0.5, 0.5, 0.5), vec4(0.25, 1.0, 0.5, 1.0));
    check(near(pixel(px, 4, 0, 0), [128, 255, 128, 128]), "Max and Min blend operations: {pixel(px, 4, 0, 0)}");
    let sub = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState { dstColor: .One, opColor: .ReverseSubtract } });
    px = fill(dev, sub, rt, gfx.rgba(1.0, 0.5, 0.25, 1.0), vec4(0.25, 0.25, 0.25, 1.0));
    check(near(pixel(px, 4, 3, 3), [191, 64, 0, 255]), "ReverseSubtract: dst - src: {pixel(px, 4, 3, 3)}");
    let sub2 = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState { dstColor: .One, opColor: .Subtract } });
    px = fill(dev, sub2, rt, gfx.rgba(0.25, 0.5, 0.25, 1.0), vec4(1.0, 0.75, 0.25, 1.0));
    check(near(pixel(px, 4, 3, 3), [191, 64, 0, 255]), "Subtract: src - dst: {pixel(px, 4, 3, 3)}");

    // the blend constant
    let kp = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, blendState: gfx.BlendState { srcColor: .Constant, dstColor: .OneMinusConstant } });
    px = fill(dev, kp, rt, gfx.rgba(0.0, 0.0, 0.0, 1.0), vec4(1.0, 1.0, 1.0, 1.0), gfx.rgba(0.5, 0.25, 1.0, 1.0));
    check(near(pixel(px, 4, 1, 2), [128, 64, 255, 255]), "the blend constant: {pixel(px, 4, 1, 2)}");
    px = fill(dev, kp, rt, gfx.rgba(1.0, 1.0, 1.0, 1.0), vec4(0.0, 0.0, 0.0, 1.0));
    check(near(pixel(px, 4, 1, 2), [255, 255, 255, 255]), "a pass starts with a zero blend constant: {pixel(px, 4, 1, 2)}");

    // write masks
    let rgb = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, writeMask: gfx.WRITE_RGB });
    px = fill(dev, rgb, rt, gfx.rgba(0.0, 0.0, 0.0, 0.5), vec4(1.0, 0.5, 0.25, 1.0));
    check(near(pixel(px, 4, 1, 1), [255, 128, 64, 128]), "WRITE_RGB keeps alpha: {pixel(px, 4, 1, 1)}");
    let gonly = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, writeMask: gfx.WRITE_GREEN, blend: .Additive });
    px = fill(dev, gonly, rt, gfx.rgba(0.25, 0.25, 0.25, 0.25), vec4(1.0, 0.5, 1.0, 1.0));
    check(near(pixel(px, 4, 1, 1), [64, 191, 64, 64]), "a write mask with blending: {pixel(px, 4, 1, 1)}");
    let none = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, writeMask: 0 });
    px = fill(dev, none, rt, gfx.rgba(0.0, 1.0, 0.0, 1.0), vec4(1.0, 0.0, 0.0, 1.0));
    check(near(pixel(px, 4, 2, 1), [0, 255, 0, 255]), "a zero write mask writes nothing");

    // sorted passes keep each draw's blend constant
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    ref quad(ref vs, 0.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0), sort: true });
    var enc = dev.encoder();
    ref enc.setPipeline(kp);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.setSortKey(2);
    ref enc.setBlendConstant(gfx.rgba(1.0, 0.0, 0.0, 1.0));
    ref enc.draw(0, 6);
    ref enc.setSortKey(1);
    ref enc.setBlendConstant(gfx.rgba(0.0, 0.0, 1.0, 1.0));
    ref enc.draw(6, 6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(near(pixel(px, 4, 0, 1), [255, 0, 0, 255]) && near(pixel(px, 4, 3, 1), [0, 0, 255, 255]), "sorted draws keep their blend constants");

    // alpha to coverage: half the samples of a 4x target, resolved to half intensity
    let ms = dev.image({ width: 4, height: 4, format: .Rgba8, renderTarget: true, samples: 4 }).expect("multisampled target");
    let a2c = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, samples: 4, alphaToCoverage: true });
    var qv = List<gfx.ColorVertex>();
    ref quad(ref qv, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 0.5));
    let qb = dev.buffer({ usage: .Vertex, data: gfx.bytes(qv) }).expect("vertex buffer");
    let qbind = dev.bindings({ vertex: [qb] }).expect("bindings");
    dev.beginPass({ color: ms, resolve: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) });
    enc = dev.encoder();
    ref enc.setPipeline(a2c);
    ref enc.setBindings(qbind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    let r = pixel(px, 4, 1, 1)[0];
    check(r > 32 && r < 224, "alpha to coverage covers part of the samples ({r})");
}

// drawQuads draws one pass of quads (each covering x0..x1 at depth z, in
// color c) with pip, and reads rt back when it is set.
fn drawQuads(gfx.Device dev, gfx.Pipeline pip, view gfx.PassDesc pass, view List<gfx.ColorVertex> vs) {
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    dev.beginPass(pass);
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, vs.len());
    dev.endPass();
    dev.commit();
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);
}

fn depthChecks(gfx.Device dev) {
    let rt = target(dev, 4, 4);
    let z = target(dev, 4, 4, .Depth32F);
    let white = vec4(1.0, 1.0, 1.0, 1.0);
    let red = gfx.rgba(1.0, 0.0, 0.0, 1.0);

    // a depth-only pass (no color target) writes depth 0.25 on the left half
    let zonly = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: .Depth32F, depthCompare: .Less, depthWrite: true });
    var left = List<gfx.ColorVertex>();
    ref quad(ref left, -1.0, -1.0, 0.0, 1.0, 0.25, white);
    drawQuads(dev, zonly, { depth: z, clearDepth: 1.0 }, left);

    // then a pass that clears color but loads depth: the full quad at 0.5
    // is hidden on the left
    let test = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, depthFormat: .Depth32F, depthCompare: .Less });
    var full = List<gfx.ColorVertex>();
    ref quad(ref full, -1.0, -1.0, 1.0, 1.0, 0.5, white);
    drawQuads(dev, test, { color: rt, depth: z, clear: red, action: .Clear, depthAction: .Load }, full);
    var px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 0, 1) == [255, 0, 0, 255] && pixel(px, 4, 3, 1) == [255, 255, 255, 255],
        "a depth-only pass's depth, loaded by a pass that clears color: {pixel(px, 4, 0, 1)} {pixel(px, 4, 3, 1)}");

    // the reverse: color loaded, depth cleared, the right half drawn
    var right = List<gfx.ColorVertex>();
    ref quad(ref right, 0.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 0.0, 1.0, 1.0));
    drawQuads(dev, test, { color: rt, depth: z, action: .Load, depthAction: .Clear, clearDepth: 1.0 }, right);
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 0, 1) == [255, 0, 0, 255] && pixel(px, 4, 3, 1) == [0, 0, 255, 255],
        "a pass that loads color and clears depth: {pixel(px, 4, 0, 1)} {pixel(px, 4, 3, 1)}");

    // depth bias: 2^20 steps of a float depth at 0.5 (2^-24 each) is 0.0625
    let biased = colorPipeline(dev, {
        vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: .Depth32F, depthCompare: .Always, depthWrite: true, depthBias: 1048576.0,
    });
    drawQuads(dev, biased, { depth: z, clearDepth: 1.0 }, full);
    var near = List<gfx.ColorVertex>();
    ref quad(ref near, -1.0, -1.0, 1.0, 1.0, 0.55, vec4(0.0, 1.0, 0.0, 1.0));
    drawQuads(dev, test, { color: rt, depth: z, clear: red, depthAction: .Load }, near);
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 2, 2) == [0, 255, 0, 255], "depth bias moves the written depth: {pixel(px, 4, 2, 2)}");
    let plain = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: .Depth32F, depthCompare: .Always, depthWrite: true });
    drawQuads(dev, plain, { depth: z, clearDepth: 1.0 }, full);
    drawQuads(dev, test, { color: rt, depth: z, clear: red, depthAction: .Load }, near);
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 2, 2) == [255, 0, 0, 255], "no depth bias by default: {pixel(px, 4, 2, 2)}");

    check(dev.pipeline({ vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: .None }).isErr(), "a pipeline with no target is refused");
}

fn derivativeChecks(gfx.Device dev) {
    let rt = target(dev, 4, 4);
    let pip = dev.pipeline({ vertex: vsc(), fragment: core.shader(slopeFs), colorFormat: .Rgba8 }).expect("derivative pipeline");
    let px = fill(dev, pip, rt, gfx.rgba(0.0, 0.0, 0.0, 0.0), vec4(1.0, 1.0, 1.0, 1.0));
    check(near(pixel(px, 4, 1, 2), [255, 255, 128, 255]), "ddx, ddy and fwidth of the fragment position: {pixel(px, 4, 1, 2)}");
    check(ddx(1.5) == 0.0 && fwidth(vec2(1.0, 2.0)) == vec2(0.0, 0.0), "derivatives are 0 on the CPU");
}

fn compareChecks(gfx.Device dev) {
    let rt = target(dev, 4, 4);
    let z = target(dev, 4, 4, .Depth32F);
    // the shadow map: 0.25 on the left half, 1 on the right
    let zonly = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: .Depth32F, depthCompare: .Always, depthWrite: true });
    var left = List<gfx.ColorVertex>();
    ref quad(ref left, -1.0, -1.0, 0.0, 1.0, 0.25, vec4(1.0, 1.0, 1.0, 1.0));
    drawQuads(dev, zonly, { depth: z, clearDepth: 1.0 }, left);

    let pip = dev.pipeline({ vertex: core.shader(passVs), fragment: core.shader(shadowFs), colorFormat: .Rgba8 }).expect("shadow pipeline");
    let cmpLinear = dev.sampler({ compare: .LessEqual }).expect("comparison sampler");
    let cmpNearest = dev.sampler({ compare: .LessEqual, filter: .Nearest }).expect("comparison sampler");
    var full = List<gfx.ColorVertex>();
    ref quad(ref full, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(full) }).expect("vertex buffer");
    var px = List<u8>();
    for k in 0..2 {
        let bind = dev.bindings({ vertex: [vb], images: [z], samplers: [k == 0 ? cmpNearest : cmpLinear] }).expect("bindings");
        dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
        var enc = dev.encoder();
        ref enc.setPipeline(pip);
        ref enc.setBindings(bind);
        // nearest: at each texel's center; linear: a quarter texel to the right
        ref enc.setUniforms(0, ShadowParams { p: vec4(k == 0 ? 0.0 : 0.125, 0.5, 0.0, 0.0) });
        ref enc.draw(0, 6);
        dev.endPass();
        dev.commit();
        px = dev.readImage(rt).expect("readImage");
        dev.destroyBindings(bind);
        if k == 0 {
            check(near(pixel(px, 4, 1, 1), [0, 64, 0, 255]) && near(pixel(px, 4, 2, 1), [255, 255, 255, 255]),
                "sampleCompare with a nearest comparison sampler, and load of a depth texture: {pixel(px, 4, 1, 1)} {pixel(px, 4, 2, 1)}");
        }
    }
    check(near(pixel(px, 4, 0, 2), [0, 64, 0, 255]) && near(pixel(px, 4, 1, 2), [128, 64, 128, 255]) && near(pixel(px, 4, 3, 2), [255, 255, 255, 255]),
        "sampleCompare filters the comparisons bilinearly: {pixel(px, 4, 0, 2)} {pixel(px, 4, 1, 2)} {pixel(px, 4, 3, 2)}");

    // the CPU implementation agrees
    let List<f32> ds = [0.25, 0.25, 1.0, 1.0];
    let t = DepthTexture2D.new(4, 1, ds.asSlice());
    let c = t.sampleCompare(SamplerCmp {}, vec2(0.5, 0.5), 0.5);
    let n = t.sampleCompare(SamplerCmp { filter: .Nearest }, vec2(0.6, 0.5), 0.5);
    check(c > 0.49 && c < 0.51 && n == 1.0 && t.load(ivec2(0, 0)) == 0.25, "sampleCompare on the CPU ({c}, {n})");
}

fn mrtChecks(gfx.Device dev) {
    let a = target(dev, 4, 4);
    let b = target(dev, 4, 4);
    let pip = dev.pipeline({
        vertex: vsc(), fragment: core.shader(twoFs),
        colorTargets: [gfx.ColorTarget { format: .Rgba8 }, gfx.ColorTarget { format: .Rgba8, blend: .Additive }],
    }).expect("MRT pipeline");
    var left = List<gfx.ColorVertex>();
    ref quad(ref left, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    drawQuads(dev, pip, { colors: [a, b], clears: [gfx.rgba(1.0, 0.0, 0.0, 1.0), gfx.rgba(0.0, 0.0, 0.5, 1.0)] }, left);
    let pa = dev.readImage(a).expect("readImage");
    let pb = dev.readImage(b).expect("readImage");
    check(pixel(pa, 4, 0, 1) == [255, 255, 255, 255] && pixel(pa, 4, 3, 1) == [255, 0, 0, 255],
        "MRT: target 0 gets the first result, and its own clear: {pixel(pa, 4, 0, 1)} {pixel(pa, 4, 3, 1)}");
    check(near(pixel(pb, 4, 0, 1), [0, 128, 128, 255]) && near(pixel(pb, 4, 3, 1), [0, 0, 128, 255]),
        "MRT: target 1 gets the second result, blended its own way, and its own clear: {pixel(pb, 4, 0, 1)} {pixel(pb, 4, 3, 1)}");
    check(dev.pipeline({ vertex: vsc(), fragment: core.shader(twoFs), colorTargets: [gfx.ColorTarget { format: .Depth32F }] }).isErr(),
        "a depth format is not a color target");
}

fn f32At(view List<u8> b, int i) : f32 {
    core.bitcast<f32>(u32(b[i]) | (u32(b[i + 1]) << 8) | (u32(b[i + 2]) << 16) | (u32(b[i + 3]) << 24))
}

// probe samples img through a sampler made from sd at (u, v), level lod,
// into a 1x1 target and returns the pixel.
fn probe(gfx.Device dev, gfx.Pipeline pip, gfx.Image img, view gfx.SamplerDesc sd, f32 u, f32 v, f32 lod) : [4]int {
    let rt = target(dev, 1, 1);
    let smp = dev.sampler(sd).expect("sampler");
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(u, v, lod, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb], images: [img], samplers: [smp] }).expect("bindings");
    dev.beginPass({ color: rt });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);
    dev.destroySampler(smp);
    dev.destroyImage(rt);
    pixel(px, 1, 0, 0)
}

fn formatChecks(gfx.Device dev) {
    check(dev.supports(.Rgba8, true) && !dev.supports(.Bc1, true) && !dev.supports(.None), "supports: Rgba8 render targets, no compressed ones");
    // float render targets read back as written
    for f in [gfx.PixelFormat.R32F, gfx.PixelFormat.Rg32F] {
        if !dev.supports(f, true) {
            print("ok {f} render targets: not on this device");
            continue;
        }
        let rt = target(dev, 2, 2, f);
        dev.beginPass({ color: rt, clear: gfx.rgba(0.25, -2.0, 0.0, 1.0) });
        dev.endPass();
        dev.commit();
        let px = dev.readImage(rt).expect("readImage");
        let n = f == gfx.PixelFormat.R32F ? 4 : 8;
        check(px.len() == 2 * 2 * n && f32At(px, 0) == 0.25 && (n == 4 || f32At(px, 4) == -2.0), "{f} render targets clear and read back");
    }
    // an sRGB target encodes, an sRGB texture decodes
    let srgb = target(dev, 1, 1, .Rgba8Srgb);
    dev.beginPass({ color: srgb, clear: gfx.rgba(0.5, 0.5, 0.5, 1.0) });
    dev.endPass();
    dev.commit();
    let sp = dev.readImage(srgb).expect("readImage");
    check((int(sp[0]) - 188).abs() <= 2, "an Rgba8Srgb target stores sRGB ({sp[0]})");
    let pip = dev.pipeline({ vertex: core.shader(passVs), fragment: core.shader(probeFs), colorFormat: .Rgba8 }).expect("probe pipeline");
    let List<u8> half = [188, 188, 188, 255];
    let stex = dev.image({ width: 1, height: 1, format: .Rgba8Srgb, data: gfx.bytes(half) }).expect("sRGB texture");
    let got = probe(dev, pip, stex, {}, 0.5, 0.5, 0.0);
    check(near(got, [128, 128, 128, 255]), "an Rgba8Srgb texture is sampled linear: {got}");
    // a BC1 block of solid red (color0 = color1 = 0xF800, every index 0)
    if dev.supports(.Bc1) {
        let List<u8> block = [0, 248, 0, 248, 0, 0, 0, 0];
        let bc = dev.image({ width: 4, height: 4, format: .Bc1, data: gfx.bytes(block) }).expect("BC1 image");
        let r = probe(dev, pip, bc, {}, 0.5, 0.5, 0.0);
        check(near(r, [255, 0, 0, 255]), "a BC1 image is sampled: {r}");
    } else {
        print("ok BC1 images: not on this device");
    }
    check(dev.image({ width: 6, height: 4, format: .Bc7 }).isErr(), "a compressed image is whole blocks");
    // depth-only passes into each depth format the device has
    for f in [gfx.PixelFormat.Depth16, gfx.PixelFormat.Depth24Stencil8] {
        if !dev.supports(f, true) {
            print("ok {f} depth targets: not on this device");
            continue;
        }
        let z = target(dev, 4, 4, f);
        let rt = target(dev, 4, 4);
        let zonly = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .None, depthFormat: f, depthCompare: .Always, depthWrite: true });
        var left = List<gfx.ColorVertex>();
        ref quad(ref left, -1.0, -1.0, 0.0, 1.0, 0.25, vec4(1.0, 1.0, 1.0, 1.0));
        drawQuads(dev, zonly, { depth: z, clearDepth: 1.0 }, left);
        let ztest = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, depthFormat: f, depthCompare: .Less });
        var full = List<gfx.ColorVertex>();
        ref quad(ref full, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
        drawQuads(dev, ztest, { color: rt, depth: z, clear: gfx.rgba(1.0, 0.0, 0.0, 1.0), depthAction: .Load }, full);
        let px = dev.readImage(rt).expect("readImage");
        check(pixel(px, 4, 0, 1) == [255, 0, 0, 255] && pixel(px, 4, 3, 1) == [255, 255, 255, 255], "{f} depth targets");
    }
}

fn samplerChecks(gfx.Device dev) {
    let pip = dev.pipeline({ vertex: core.shader(passVs), fragment: core.shader(probeFs), colorFormat: .Rgba8 }).expect("probe pipeline");
    // a 2x2 image: red, green / blue, white; level 1 is their average
    let List<u8> px = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255];
    let img = dev.image({ width: 2, height: 2, data: gfx.bytes(px), mipLevels: 0 }).expect("image");
    let near0 = gfx.SamplerDesc { filter: .Nearest, mipFilter: .Nearest };
    check(near(probe(dev, pip, img, near0, 1.25, 0.25, 0.0), [0, 255, 0, 255]), "Clamp");
    check(near(probe(dev, pip, img, { filter: .Nearest, wrap: .Repeat }, 1.25, 0.25, 0.0), [255, 0, 0, 255]), "Repeat");
    let border = probe(dev, pip, img, { filter: .Nearest, wrap: .Border, border: .OpaqueWhite }, 1.5, 0.25, 0.0);
    check(near(border, [255, 255, 255, 255]), "Border with an opaque white border: {border}");
    let mixed = probe(dev, pip, img, { filter: .Nearest, wrapU: .Repeat, wrapV: .Border, border: .OpaqueBlack }, 1.25, 1.5, 0.0);
    check(near(mixed, [0, 0, 0, 255]), "wrap per axis: {mixed}");
    let mixedIn = probe(dev, pip, img, { filter: .Nearest, wrapU: .Repeat, wrapV: .Border }, 1.25, 0.25, 0.0);
    check(near(mixedIn, [255, 0, 0, 255]), "wrap per axis, inside on v: {mixedIn}");
    let mag = probe(dev, pip, img, { filter: .Nearest, magFilter: .Linear }, 0.5, 0.25, 0.0);
    check(near(mag, [128, 128, 0, 255]), "a linear magnification filter with nearest minification: {mag}");
    let magN = probe(dev, pip, img, { filter: .Linear, magFilter: .Nearest }, 0.5, 0.25, 0.0);
    check(near(magN, [255, 0, 0, 255]) || near(magN, [0, 255, 0, 255]), "a nearest magnification filter with linear minification: {magN}");
    let l1 = probe(dev, pip, img, near0, 0.25, 0.25, 1.0);
    check(near(l1, [128, 128, 128, 255]), "level 1 through a nearest mip filter: {l1}");
    let clamped = probe(dev, pip, img, { filter: .Nearest, mipFilter: .Nearest, maxLod: 0.0 }, 0.25, 0.25, 1.0);
    check(near(clamped, [255, 0, 0, 255]), "maxLod 0 keeps level 0: {clamped}");
    let raised = probe(dev, pip, img, { filter: .Nearest, mipFilter: .Nearest, minLod: 1.0 }, 0.25, 0.25, 0.0);
    check(near(raised, [128, 128, 128, 255]), "minLod 1 reads level 1: {raised}");
    check(dev.sampler({ maxAnisotropy: 16 }).isOk(), "an anisotropic sampler");
}

// sampleAt draws one quad of color c with pip, reading img through a
// nearest sampler, into a 1x1 target and returns the pixel.
fn sampleAt(gfx.Device dev, gfx.Pipeline pip, gfx.Image img, vec4 c) : [4]int {
    let rt = target(dev, 1, 1);
    let smp = dev.sampler({ filter: .Nearest, mipFilter: .Nearest }).expect("sampler");
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, c);
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb], images: [img], samplers: [smp] }).expect("bindings");
    dev.beginPass({ color: rt });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);
    dev.destroySampler(smp);
    dev.destroyImage(rt);
    pixel(px, 1, 0, 0)
}

// rgba8 is n texels of one color.
fn rgba8(ref List<u8> b, int n, [4]int c) {
    for i in 0..n {
        for k in 0..4 { ref b.push(u8(c[k])); }
    }
}

fn layerChecks(gfx.Device dev) {
    // a 1x1 cube, each face its own color: +X red, -X green, +Y blue, -Y
    // yellow, +Z magenta, -Z cyan
    let List<[4]int> faces = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 0, 255], [255, 0, 255, 255], [0, 255, 255, 255]];
    var data = List<u8>();
    for f in faces { rgba8(ref data, 1, f); }
    let cube = dev.image({ width: 1, height: 1, kind: .Cube, data: data.asSlice() }).expect("cube image");
    let cubePip = colorPipeline(dev, { vertex: core.shader(passVs), fragment: core.shader(cubeFs), colorFormat: .Rgba8 });
    let List<vec4> dirs = [vec4(1.0, 0.5, 0.5, 1.0), vec4(0.0, 0.5, 0.5, 1.0), vec4(0.5, 1.0, 0.5, 1.0), vec4(0.5, 0.0, 0.5, 1.0), vec4(0.5, 0.5, 1.0, 1.0), vec4(0.5, 0.5, 0.0, 1.0)];
    var got = List<[4]int>();
    for d in dirs { ref got.push(sampleAt(dev, cubePip, cube, d)); }
    var same = true;
    for k in 0..6 {
        if got[k] != faces[k] { same = false; }
    }
    check(same, "a cube image is sampled by direction, face by face: {got}");
    check(dev.readImage(cube).expect("readImage").len() == 6 * 4, "readImage reads every face");

    // a 2x2 array of 3 layers with mips: layer k is all one color
    let List<[4]int> colors = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]];
    var adata = List<u8>();
    for c in colors { rgba8(ref adata, 4, c); }
    let arr = dev.image({ width: 2, height: 2, kind: .D2Array, layers: 3, mipLevels: 0, data: adata.asSlice() }).expect("array image");
    let arrPip = colorPipeline(dev, { vertex: core.shader(passVs), fragment: core.shader(layerFs), colorFormat: .Rgba8 });
    let l0 = sampleAt(dev, arrPip, arr, vec4(0.25, 0.25, 0.0, 0.0));
    let l2 = sampleAt(dev, arrPip, arr, vec4(0.75, 0.75, 0.5, 0.0));
    check(l0 == [255, 0, 0, 191] && l2 == [0, 0, 255, 191], "an array image is sampled by layer, and size() counts its layers: {l0} {l2}");
    let m1 = sampleAt(dev, arrPip, arr, vec4(0.5, 0.5, 0.25, 0.25));
    check(m1 == [0, 255, 0, 191], "each layer gets its own mip levels: {m1}");

    // drawing into one face of a cube render target, with a D2 depth image beside it
    let rtCube = dev.image({ width: 2, height: 2, kind: .Cube, renderTarget: true }).expect("cube render target");
    let z = dev.image({ width: 2, height: 2, format: .Depth32F, renderTarget: true }).expect("depth target");
    for f in 0..6 {
        dev.beginPass({ color: rtCube, clear: gfx.rgb(0.0, 0.0, 0.0), layer: f });
        dev.endPass();
    }
    dev.beginPass({ color: rtCube, depth: z, clear: gfx.rgb(1.0, 1.0, 1.0), layer: 3 });
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rtCube).expect("readImage");
    check(px.len() == 6 * 16 && pixel(px, 2, 1, 1 + 3 * 2) == [255, 255, 255, 255] && pixel(px, 2, 1, 1 + 2 * 2) == [0, 0, 0, 255],
        "a pass draws into the face PassDesc.layer names");
    let arrRt = dev.image({ width: 2, height: 2, kind: .D2Array, layers: 2, renderTarget: true }).expect("array render target");
    dev.beginPass({ color: arrRt, clear: gfx.rgb(0.0, 1.0, 0.0), layer: 1 });
    dev.endPass();
    dev.commit();
    let apx = dev.readImage(arrRt).expect("readImage");
    check(apx.len() == 2 * 16 && pixel(apx, 2, 0, 2) == [0, 255, 0, 255], "a pass draws into an array image's layer");

    check(dev.image({ width: 2, height: 1, kind: .Cube }).isErr(), "a cube image's faces are square");
    check(dev.image({ width: 2, height: 2, layers: 2 }).isErr() && dev.image({ width: 2, height: 2, kind: .D2Array, layers: 0 }).isErr(),
        "layers are for D2Array images, 1 or more");
    check(dev.image({ width: 1, height: 1, kind: .Cube, data: gfx.bytes(colors) }).isErr(), "a cube image's data has six faces");
    check(dev.image({ width: 2, height: 2, kind: .D2Array, layers: 2, samples: 4, renderTarget: true }).isErr(), "layered images are not multisampled");
    for img in [cube, arr, rtCube, z, arrRt] { dev.destroyImage(img); }
    dev.destroyPipeline(cubePip);
    dev.destroyPipeline(arrPip);

    // the CPU implementations
    var List<vec4> texels = [];
    for f in 0..6 { ref texels.push(vec4(f32(f), 0.0, 0.0, 1.0)); }
    let tc = TextureCube.new(1, texels.asSlice());
    let smp = Sampler { filter: SamplerFilter.Nearest };
    check(tc.sample(smp, vec3(-2.0, 0.5, 0.1)).x == 1.0 && tc.sample(smp, vec3(0.0, 0.0, -1.0)).x == 5.0 && tc.sample(smp, vec3(0.1, 3.0, 0.0)).x == 2.0,
        "TextureCube on the CPU picks faces");
    let ta = Texture2DArray.new(1, 2, 3, texels.asSlice());
    check(ta.sample(smp, vec2(0.5, 0.75), 2).x == 5.0 && ta.load(ivec2(0, 0), 1).x == 2.0 && ta.size() == ivec3(1, 2, 3), "Texture2DArray on the CPU");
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
    blendChecks(dev);
    depthChecks(dev);
    derivativeChecks(dev);
    compareChecks(dev);
    mrtChecks(dev);
    formatChecks(dev);
    samplerChecks(dev);
    layerChecks(dev);
    dev.close();
}
