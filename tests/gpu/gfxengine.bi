// std.gfx features an engine renderer needs (bgfx's state, for
// Claymore), on a headless device, for tests/rt_gpu.bi: blend factors,
// operations, write masks, blend constants and alpha to coverage;
// depth-only passes, separate depth load actions and depth bias;
// screen-space derivatives; comparison samplers; several color targets;
// more pixel formats and sampler state; cube and array images; image
// region updates, copies and readbacks, sync and async; explicit vertex
// layouts; uniform bytes and slots, firstInstance, and vertex and index
// buffers at byte offsets; indirect draws and dispatches; storage images
// and shader atomics; occlusion queries. Each check prints "ok <what>" or
// "FAIL <what>"; "skip: <why>" when no backend opens.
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

struct Tint {
    vec4 c;
}

struct Shift {
    vec4 by;
}

// shiftVs moves color vertices by its slot 0 block (and drops their color
// for black).
@vertex
fn shiftVs(gfx.ColorVertex v, @uniform(slot: 0) Shift sh) : gfx.ColorVaryings {
    gfx.ColorVaryings { pos: vec4(v.pos, 1.0) + sh.by, color: vec4(0.0, 0.0, 0.0, 1.0) }
}

// tintFs writes its slot 1 block, whatever the varyings.
@fragment
fn tintFs(gfx.ColorVaryings i, @uniform(slot: 1) Tint t) : vec4 {
    t.c + i.color * 0.0
}

struct InstColor {
    vec4 tint;
}

// instVs colors each instance from a per-instance buffer.
@vertex
fn instVs(gfx.ColorVertex v, @instance InstColor ic) : gfx.ColorVaryings {
    gfx.ColorVaryings { pos: vec4(v.pos, 1.0), color: ic.tint }
}

// writeArgs writes the DrawArgs of the second quad of a buffer of two.
@compute(1)
fn writeArgs(@globalId ivec3 id, MutSlice<u32> args) {
    args[0] = 6u32;
    args[1] = 1u32;
    args[2] = 6u32;
    args[3] = 0u32;
}

// mark writes 7 into its buffer.
@compute(1)
fn mark(@globalId ivec3 id, MutSlice<u32> out) {
    out[0] = 7u32;
}

// countBlades counts its invocations in texel (0, 0) of a u32 image, as
// Claymore's grass claims instance slots, writes its id + 1 into the slot
// it got, stores x / 2 into an f32 image, and adds 2 to a buffer's tally.
@compute(4)
fn countBlades(@globalId ivec3 id, StorageImage2D<u32> counter, MutSlice<u32> slots, StorageImage2D<f32> xs, MutSlice<u32> tally) {
    let slot = counter.atomicAdd(ivec2(0, 0), 1u32);
    slots[int(slot)] = u32(id.x) + 1u32;
    xs.store(ivec2(id.x, 0), f32(id.x) * 0.5);
    tally.atomicAdd(0, 2u32);
}

// finishBlades loads the count and texel 3 of the f32 image (1.5), and
// writes the count, the color image's size and a color scaled by that.
@compute(1)
fn finishBlades(@globalId ivec3 id, StorageImage2D<u32> counter, StorageImage2D<f32> xs, StorageImage2D<vec4> color, MutSlice<u32> out) {
    out[1] = counter.load(ivec2(0, 0));
    let size = color.size();
    out[2] = u32(size.x * 100 + size.y);
    color.store(ivec2(1, 0), vec4(1.0, 0.5, 0.25, 1.0) * (xs.load(ivec2(3, 0)) / 1.5));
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

// solid is w x h texels of color c, rows of stride bytes (0: tight).
fn solid(int w, int h, [4]int c, int stride = 0) : List<u8> {
    let pitch = stride == 0 ? w * 4 : stride;
    var b = List<u8>();
    for y in 0..h {
        rgba8(ref b, w, c);
        for i in (w * 4)..pitch { ref b.push(0); }
    }
    b
}

fn regionChecks(gfx.Device dev) {
    let red = [255, 0, 0, 255];
    let blue = [0, 0, 255, 255];
    let black = [0, 0, 0, 255];
    let a = dev.image({ width: 4, height: 4, data: solid(4, 4, black).asSlice() }).expect("image");
    let padded = solid(2, 2, red, 12);
    dev.updateImageRegion(a, { x: 1, y: 1, width: 2, height: 2 }, padded.asSlice(), 12);
    let px = dev.readImage(a).expect("readImage");
    check(pixel(px, 4, 0, 0) == black && pixel(px, 4, 1, 1) == red && pixel(px, 4, 2, 2) == red && pixel(px, 4, 3, 3) == black && pixel(px, 4, 3, 1) == black,
        "updateImageRegion writes its rectangle, rows stride bytes apart");
    let part = dev.readImageRegion(a, { x: 1, y: 1, width: 2, height: 2 }).expect("readImageRegion");
    check(part.len() == 16 && pixel(part, 2, 0, 0) == red && pixel(part, 2, 1, 1) == red, "readImageRegion reads its rectangle");

    let b = dev.image({ width: 4, height: 4, data: solid(4, 4, blue).asSlice() }).expect("image");
    dev.copyImage(a, { x: 1, y: 1, width: 2, height: 2 }, b, { x: 0, y: 2 });
    let bp = dev.readImage(b).expect("readImage");
    check(pixel(bp, 4, 0, 2) == red && pixel(bp, 4, 1, 3) == red && pixel(bp, 4, 2, 2) == blue && pixel(bp, 4, 0, 1) == blue, "copyImage copies a rectangle between images");

    var layers = solid(2, 2, red);
    for x in solid(2, 2, blue) { ref layers.push(x); }
    let arr = dev.image({ width: 2, height: 2, kind: .D2Array, layers: 2, data: layers.asSlice() }).expect("array image");
    dev.copyImage(arr, { width: 1, height: 1, layer: 0 }, arr, { x: 1, y: 1, layer: 1 });
    let l1 = dev.readImageRegion(arr, { layer: 1 }).expect("readImageRegion");
    check(pixel(l1, 2, 1, 1) == red && pixel(l1, 2, 0, 0) == blue, "copyImage between layers of one image");

    let mipped = dev.image({ width: 4, height: 4, mipLevels: 3, data: solid(4, 4, black).asSlice() }).expect("mipmapped image");
    dev.updateImageRegion(mipped, { level: 1 }, solid(2, 2, blue).asSlice());
    let m1 = dev.readImageRegion(mipped, { level: 1 }).expect("readImageRegion");
    let m0 = dev.readImageRegion(mipped, { width: 1, height: 1 }).expect("readImageRegion");
    check(m1.len() == 16 && pixel(m1, 2, 1, 1) == blue && pixel(m0, 1, 0, 0) == black, "updateImageRegion and readImageRegion of a mip level");

    // asynchronous readback of a render target a pass cleared
    let rt = target(dev, 4, 4);
    dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 1.0, 0.0) });
    dev.endPass();
    let rb = dev.readImageAsync(rt, { x: 2, y: 2 }).expect("readImageAsync");
    dev.commit();
    var frames = 0;
    while !dev.readbackReady(rb) && frames < 1000 {
        dev.commit();
        frames += 1;
    }
    let got = dev.takeReadback(rb).expect("takeReadback");
    check(got.len() == 16 && pixel(got, 2, 1, 1) == [0, 255, 0, 255], "readImageAsync arrives after commit ({frames} more frames)");
    check(dev.takeReadback(rb).isErr() && !dev.readbackReady(rb), "a readback is taken once");

    let rb2 = dev.readImageAsync(a).expect("readImageAsync");
    dev.commit();
    let all = dev.takeReadback(rb2).expect("takeReadback");
    check(all.len() == 64 && pixel(all, 4, 1, 1) == red, "takeReadback waits for the GPU");

    var words = List<u32>();
    for i in 0..8 { ref words.push(u32(i * 10)); }
    let sb = dev.buffer({ usage: .Storage, data: gfx.bytes(words) }).expect("storage buffer");
    let rb3 = dev.readBufferAsync(sb, 8, 12).expect("readBufferAsync");
    dev.commit();
    let bytes = dev.takeReadback(rb3).expect("takeReadback");
    check(bytes.len() == 12 && bytes[0] == 20 && bytes[4] == 30 && bytes[8] == 40, "readBufferAsync reads a range of a buffer");

    // a readback each frame, of another colour and size each time: the
    // buffers are used again, and never with a frame before's bytes. Some
    // are let go unread, some before their frame is committed
    let wide = target(dev, 96, 64);
    var wrong = "";
    for i in 0..24 {
        let r = i % 3 == 0 ? 1.0 : 0.0;
        let g = i % 2 == 0 ? 1.0 : 0.0;
        dev.beginPass({ color: wide, clear: gfx.rgb(r, g, 1.0) });
        dev.endPass();
        let w = 96 - (i * 7) % 60;
        let h = 64 - (i * 5) % 40;
        let rbi = dev.readImageAsync(wide, { width: w, height: h }).expect("readImageAsync");
        if i % 8 == 5 { dev.destroyReadback(rbi); dev.commit(); continue; }
        dev.commit();
        if i % 8 == 7 { dev.destroyReadback(rbi); continue; }
        let bs = dev.takeReadback(rbi).expect("takeReadback");
        let want = [r > 0.5 ? 255 : 0, g > 0.5 ? 255 : 0, 255, 255];
        if bs.len() != w * h * 4 || pixel(bs, w, 0, 0) != want || pixel(bs, w, w - 1, h - 1) != want { wrong = "{wrong} {i}"; }
    }
    check(wrong == "", "readbacks of every frame have that frame's bytes{wrong == "" ? "" : ": not frames"}{wrong}");
    dev.destroyImage(wide);

    check(dev.readImageRegion(a, { x: 3, y: 3, width: 2, height: 1 }).isErr() && dev.readImageRegion(a, { level: 1 }).isErr()
            && dev.readImageAsync(a, { layer: 1 }).isErr() && dev.readBufferAsync(sb, 0, 64).isErr(), "regions outside the image or buffer are refused");
    for img in [a, b, arr, mipped, rt] { dev.destroyImage(img); }
    dev.destroyBuffer(sb);
}

fn le16(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v));
    ref b.push(u8.wrap(v >> 8));
}

fn le32(ref List<u8> b, int v) {
    le16(ref b, v & 65535);
    le16(ref b, (v >> 16) & 65535);
}

// drawLayout draws the two triangles of a full-target quad from vertex
// buffers laid out by l (corners in quad()'s order) into a 2x2 target
// and returns its pixel (1, 1).
fn drawLayout(gfx.Device dev, view gfx.VertexLayout l, view List<List<u8>> datas) : [4]int {
    let pip = dev.pipeline({ vertex: core.shader(passVs), fragment: fsc(), colorFormat: .Rgba8, vertexLayout: l }).expect("pipeline");
    var bufs = List<gfx.Buffer>();
    for d in datas { ref bufs.push(dev.buffer({ usage: .Vertex, data: d.asSlice() }).expect("vertex buffer")); }
    let bind = dev.bindings({ vertex: bufs }).expect("bindings");
    let rt = target(dev, 2, 2);
    dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 0.0, 0.0) });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    dev.destroyBindings(bind);
    for b in bufs { dev.destroyBuffer(b); }
    dev.destroyImage(rt);
    dev.destroyPipeline(pip);
    pixel(px, 2, 1, 1)
}

fn vertexChecks(gfx.Device dev) {
    // the quad's corners: (-1,-1) (1,-1) (1,1) (-1,-1) (1,1) (-1,1)
    let List<int> xs = [-1, 1, 1, -1, 1, -1];
    let List<int> ys = [-1, -1, 1, -1, 1, 1];
    // 8-byte vertices: Snorm16x2 position, Unorm8x4 color
    var a = List<u8>();
    for i in 0..6 {
        le16(ref a, xs[i] * 32767);
        le16(ref a, ys[i] * 32767);
        for c in [255, 128, 0, 255] { ref a.push(u8(c)); }
    }
    let la = gfx.VertexLayout {
        buffers: [gfx.VertexBufferLayout { stride: 8 }],
        attrs: [gfx.VertexAttr { location: 0, format: .Snorm16x2 }, gfx.VertexAttr { location: 1, offset: 4, format: .Unorm8x4 }],
    };
    let pa = drawLayout(dev, la, [a]);
    check(near(pa, [255, 128, 0, 255]), "a vertex layout of Snorm16x2 positions and Unorm8x4 colors: {pa}");

    // Half2 positions in one buffer, one Unorm1010102 color for every vertex in another (stride 0)
    var hb = List<u8>();
    for i in 0..6 {
        le16(ref hb, xs[i] > 0 ? 0x3C00 : 0xBC00);
        le16(ref hb, ys[i] > 0 ? 0x3C00 : 0xBC00);
    }
    var cb = List<u8>();
    le32(ref cb, 1023 | (512 << 20) | (3 << 30));
    let lb = gfx.VertexLayout {
        buffers: [gfx.VertexBufferLayout { stride: 4 }, gfx.VertexBufferLayout { stride: 0 }],
        attrs: [gfx.VertexAttr { location: 0, format: .Half2 }, gfx.VertexAttr { location: 1, buffer: 1, format: .Unorm1010102 }],
    };
    let pb = drawLayout(dev, lb, [hb, cb]);
    check(near(pb, [255, 0, 128, 255]), "Half2 positions and a stride-0 Unorm1010102 color in a second buffer: {pb}");

    let vs = core.shader(passVs);
    let List<gfx.VertexBufferLayout> one = [gfx.VertexBufferLayout { stride: 8 }];
    let asUint = gfx.VertexLayout { buffers: one, attrs: [gfx.VertexAttr { location: 0, format: .Snorm16x2 }, gfx.VertexAttr { location: 1, offset: 4, format: .Uint8x4 }] };
    let missing = gfx.VertexLayout { buffers: one, attrs: [gfx.VertexAttr { location: 0, format: .Snorm16x2 }] };
    let misplaced = gfx.VertexLayout { buffers: one, attrs: [gfx.VertexAttr { location: 0, format: .Snorm16x2 }, gfx.VertexAttr { location: 1, offset: 6, format: .Unorm8x4 }] };
    check(dev.pipeline({ vertex: vs, fragment: fsc(), colorFormat: .Rgba8, vertexLayout: asUint }).isErr()
            && dev.pipeline({ vertex: vs, fragment: fsc(), colorFormat: .Rgba8, vertexLayout: missing }).isErr()
            && dev.pipeline({ vertex: vs, fragment: fsc(), colorFormat: .Rgba8, vertexLayout: misplaced }).isErr(),
        "vertex layouts that give a float an integer, miss an attribute or overrun an element are refused");
}

fn f32Bytes(view List<f32> xs) : List<u8> {
    var b = List<u8>();
    for x in xs { le32(ref b, int(core.bitcast<u32>(x))); }
    b
}

fn drawChecks(gfx.Device dev) {
    // uniform bytes into the fragment stage's slot 1, the vertex stage's slot 0 a block of its own
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let pip = dev.pipeline({ vertex: core.shader(shiftVs), fragment: core.shader(tintFs), colorFormat: .Rgba8 }).expect("pipeline");
    let rt = target(dev, 4, 4);
    dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 0.0, 0.0) });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, Shift { by: vec4(1.0, 0.0, 0.0, 0.0) });
    let List<f32> green = [0.0, 1.0, 0.0, 1.0];
    ref enc.setUniformBytes(1, f32Bytes(green).asSlice());
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    var px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 3, 1) == [0, 255, 0, 255] && pixel(px, 4, 0, 1) == [0, 0, 0, 255],
        "setUniformBytes into @uniform(slot: 1), with the vertex stage's slot 0 block apart");
    dev.destroyPipeline(pip);
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);

    // firstInstance: per-instance colors from instance 2 on (and 1 on, indexed)
    var one = List<gfx.ColorVertex>();
    ref quad(ref one, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 1.0, 1.0, 1.0));
    let qb = dev.buffer({ usage: .Vertex, data: gfx.bytes(one) }).expect("vertex buffer");
    let List<InstColor> tints = [InstColor { tint: vec4(1.0, 0.0, 0.0, 1.0) }, InstColor { tint: vec4(0.0, 1.0, 0.0, 1.0) }, InstColor { tint: vec4(0.0, 0.0, 1.0, 1.0) }];
    let ib = dev.buffer({ usage: .Vertex, data: gfx.bytes(tints) }).expect("instance buffer");
    let List<u32> idx = [0, 1, 2, 3, 4, 5];
    let xb = dev.buffer({ usage: .Index, data: gfx.bytes(idx) }).expect("index buffer");
    let ibind = dev.bindings({ vertex: [qb, ib], index: xb }).expect("bindings");
    let ipip = colorPipeline(dev, { vertex: core.shader(instVs), fragment: fsc(), colorFormat: .Rgba8 });
    for indexed in [false, true] {
        dev.beginPass({ color: rt });
        var e2 = dev.encoder();
        ref e2.setPipeline(ipip);
        ref e2.setBindings(ibind);
        if indexed { ref e2.drawIndexed(6, 0, 0, 1, 1); } else { ref e2.draw(0, 6, 1, 2); }
        dev.endPass();
        dev.commit();
        px = dev.readImage(rt).expect("readImage");
        let want = indexed ? [0, 255, 0, 255] : [0, 0, 255, 255];
        check(pixel(px, 4, 1, 1) == want, "{indexed ? "drawIndexed" : "draw"} from firstInstance {indexed ? 1 : 2}: {pixel(px, 4, 1, 1)}");
    }

    // setVertexBuffer and setIndexBuffer at byte offsets: two quads in one
    // buffer, indices after six that are out of range; sorted or not
    var two = List<gfx.ColorVertex>();
    ref quad(ref two, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 0.0, 0.0, 1.0));
    ref quad(ref two, 0.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 0.0, 1.0, 1.0));
    let tb = dev.buffer({ usage: .Vertex, data: gfx.bytes(two) }).expect("vertex buffer");
    let List<u32> idx2 = [99, 99, 99, 99, 99, 99, 0, 1, 2, 3, 4, 5];
    let jb = dev.buffer({ usage: .Index, data: gfx.bytes(idx2) }).expect("index buffer");
    let pp = colorPipeline(dev, { vertex: core.shader(passVs), fragment: fsc(), colorFormat: .Rgba8 });
    let stride = sizeof(gfx.ColorVertex);
    for sorted in [false, true] {
        dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 0.0, 0.0), sort: sorted });
        var e3 = dev.encoder();
        ref e3.setPipeline(pp);
        ref e3.setSortKey(1);
        ref e3.setVertexBuffer(0, tb, 0);
        ref e3.draw(0, 6);
        ref e3.setSortKey(0);
        ref e3.setVertexBuffer(0, tb, 6 * stride);
        ref e3.setIndexBuffer(jb, 24);
        ref e3.drawIndexed(6);
        dev.endPass();
        dev.commit();
        px = dev.readImage(rt).expect("readImage");
        check(pixel(px, 4, 0, 1) == [255, 0, 0, 255] && pixel(px, 4, 3, 1) == [0, 0, 255, 255],
            "setVertexBuffer and setIndexBuffer at byte offsets{sorted ? ", in a sorted pass" : ""}: {pixel(px, 4, 0, 1)} {pixel(px, 4, 3, 1)}");
    }
    dev.destroyPipeline(pp);
    dev.destroyPipeline(ipip);
    dev.destroyBindings(ibind);
    for b in [qb, ib, xb, tb, jb] { dev.destroyBuffer(b); }
    dev.destroyImage(rt);
}

fn indirectChecks(gfx.Device dev) {
    var two = List<gfx.ColorVertex>();
    ref quad(ref two, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 0.0, 0.0, 1.0));
    ref quad(ref two, 0.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 0.0, 1.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(two) }).expect("vertex buffer");
    let List<u32> idx = [6, 7, 8, 9, 10, 11];
    let ib = dev.buffer({ usage: .Index, data: gfx.bytes(idx) }).expect("index buffer");
    let bind = dev.bindings({ vertex: [vb], index: ib }).expect("bindings");
    let pip = colorPipeline(dev, { vertex: core.shader(passVs), fragment: fsc(), colorFormat: .Rgba8 });
    let rt = target(dev, 4, 4);
    let List<gfx.DrawArgs> both = [gfx.DrawArgs { vertexCount: 6, instanceCount: 1, firstVertex: 0, firstInstance: 0 }, gfx.DrawArgs { vertexCount: 6, instanceCount: 1, firstVertex: 6, firstInstance: 0 }];
    let a1 = dev.buffer({ usage: .Vertex, data: gfx.bytes(both), indirect: true }).expect("indirect buffer");
    let List<gfx.DrawIndexedArgs> one = [gfx.DrawIndexedArgs { indexCount: 6, instanceCount: 1, firstIndex: 0, baseVertex: -6, firstInstance: 0 }];
    let a2 = dev.buffer({ usage: .Vertex, data: gfx.bytes(one), indirect: true }).expect("indirect buffer");
    // compute writes a third's arguments
    let a3 = dev.buffer({ usage: .Storage, size: 16, indirect: true }).expect("indirect storage buffer");
    let cp = dev.computePipeline({ compute: core.shader(writeArgs) }).expect("compute pipeline");
    let cbind = dev.bindings({ storage: [a3] }).expect("bindings");
    for k in 0..3 {
        if k == 2 {
            dev.beginCompute();
            var ce = dev.encoder();
            ref ce.setPipeline(cp);
            ref ce.setBindings(cbind);
            ref ce.dispatch(1);
            dev.endPass();
        }
        dev.beginPass({ color: rt, clear: gfx.rgb(0.0, 0.0, 0.0) });
        var enc = dev.encoder();
        ref enc.setPipeline(pip);
        ref enc.setBindings(bind);
        if k == 0 { ref enc.drawIndirect(a1, 0, 2); }
        if k == 1 { ref enc.drawIndexedIndirect(a2); }
        if k == 2 { ref enc.drawIndirect(a3); }
        dev.endPass();
        dev.commit();
        let px = dev.readImage(rt).expect("readImage");
        let left = pixel(px, 4, 0, 1);
        let right = pixel(px, 4, 3, 1);
        if k == 0 { check(left == [255, 0, 0, 255] && right == [0, 0, 255, 255], "drawIndirect of two draws: {left} {right}"); }
        if k == 1 { check(left == [255, 0, 0, 255] && right == [0, 0, 0, 255], "drawIndexedIndirect: {left} {right}"); }
        if k == 2 { check(left == [0, 0, 0, 255] && right == [0, 0, 255, 255], "drawIndirect with arguments a compute pass wrote: {left} {right}"); }
    }

    let List<gfx.DispatchArgs> groups = [gfx.DispatchArgs { x: 1, y: 1, z: 1 }];
    let a4 = dev.buffer({ usage: .Vertex, data: gfx.bytes(groups), indirect: true }).expect("indirect buffer");
    let out = dev.buffer({ usage: .Storage, size: 16 }).expect("storage buffer");
    let mp = dev.computePipeline({ compute: core.shader(mark) }).expect("compute pipeline");
    let mbind = dev.bindings({ storage: [out] }).expect("bindings");
    dev.beginCompute();
    var me = dev.encoder();
    ref me.setPipeline(mp);
    ref me.setBindings(mbind);
    ref me.dispatchIndirect(a4);
    dev.endPass();
    dev.commit();
    let got = dev.readBuffer(out).expect("readBuffer");
    check(got[0] == 7, "dispatchIndirect: {got[0]}");
    for p in [pip, cp, mp] { dev.destroyPipeline(p); }
    for b in [bind, cbind, mbind] { dev.destroyBindings(b); }
    for b in [vb, ib, a1, a2, a3, a4, out] { dev.destroyBuffer(b); }
    dev.destroyImage(rt);
}

fn u32At(view List<u8> b, int i) : u32 { u32(b[i]) | (u32(b[i + 1]) << 8) | (u32(b[i + 2]) << 16) | (u32(b[i + 3]) << 24) }

fn storageChecks(gfx.Device dev) {
    let bad = dev.image({ width: 2, height: 2, format: .Bgra8, storage: true }).isErr() && dev.image({ width: 4, height: 4, format: .R32U, storage: true, mipLevels: 2 }).isErr();
    check(bad, "storage images are of a format shaders store to, with one level");
    let counter = dev.image({ width: 1, height: 1, format: .R32U, storage: true }).expect("counter image");
    let xs = dev.image({ width: 8, height: 1, format: .R32F, storage: true }).expect("f32 image");
    let color = dev.image({ width: 2, height: 1, format: .Rgba8, storage: true }).expect("color image");
    let slots = dev.buffer({ usage: .Storage, size: 32 }).expect("slots buffer");
    let out = dev.buffer({ usage: .Storage, size: 16 }).expect("out buffer");
    let count = dev.computePipeline({ compute: core.shader(countBlades) }).expect("count pipeline");
    let finish = dev.computePipeline({ compute: core.shader(finishBlades) }).expect("finish pipeline");
    // storage images count with the textures: images[k]
    let b1 = dev.bindings({ images: [counter, xs], storage: [slots, out] }).expect("bindings");
    let b2 = dev.bindings({ images: [counter, xs, color], storage: [out] }).expect("bindings");
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(count);
    ref enc.setBindings(b1);
    ref enc.dispatch(2);
    ref enc.setPipeline(finish);
    ref enc.setBindings(b2);
    ref enc.dispatch(1);
    dev.endPass();
    dev.commit();
    let n = u32At(dev.readImage(counter).expect("readImage"), 0);
    check(n == 8, "atomicAdd on a storage image (R32U, zeroed when made) counts 8 invocations: {n}");
    let sb = dev.readBuffer(slots).expect("readBuffer");
    var seen = 0;
    for k in 0..8 {
        let v = int(u32At(sb, 4 * k));
        if v >= 1 && v <= 8 { seen = seen | (1 << (v - 1)); }
    }
    check(seen == 255, "each invocation claimed a slot of its own: {seen:b}");
    let ob = dev.readBuffer(out).expect("readBuffer");
    check(u32At(ob, 0) == 16, "atomicAdd on a storage buffer: {u32At(ob, 0)}");
    check(u32At(ob, 4) == 8 && u32At(ob, 8) == 201, "a later dispatch loads the count and sees the image's size: {u32At(ob, 4)} {u32At(ob, 8)}");
    let xp = dev.readImage(xs).expect("readImage");
    check(f32At(xp, 0) == 0.0 && f32At(xp, 12) == 1.5 && f32At(xp, 28) == 3.5, "stores into an R32F storage image: {f32At(xp, 12)} {f32At(xp, 28)}");
    let cp = dev.readImage(color).expect("readImage");
    check(near(pixel(cp, 2, 1, 0), [255, 128, 64, 255]) && pixel(cp, 2, 0, 0) == [0, 0, 0, 0], "a store into an Rgba8 storage image: {pixel(cp, 2, 1, 0)}");
    let pip = dev.pipeline({ vertex: core.shader(passVs), fragment: core.shader(probeFs), colorFormat: .Rgba8 }).expect("probe pipeline");
    let got = probe(dev, pip, color, { filter: .Nearest, mipFilter: .None }, 0.75, 0.5, 0.0);
    check(near(got, [255, 128, 64, 255]), "a storage image is sampled as a texture after a dispatch wrote it: {got}");
    // updateImage starts the count over
    let List<u8> zero = [0, 0, 0, 0];
    dev.updateImage(counter, gfx.bytes(zero));
    dev.beginCompute();
    var again = dev.encoder();
    ref again.setPipeline(count);
    ref again.setBindings(b1);
    ref again.dispatch(2);
    dev.endPass();
    dev.commit();
    let m = u32At(dev.readImage(counter).expect("readImage"), 0);
    check(m == 8, "updateImage resets a storage image: {m}");

    // the same stages on the CPU
    var List<u32> cc = [0];
    var List<u32> cs = [0, 0, 0, 0, 0, 0, 0, 0];
    var List<f32> cx = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
    var List<u32> ct = [0, 0, 0, 0];
    var List<vec4> ccol = [vec4(0.0), vec4(0.0)];
    let ci = StorageImage2D<u32>.new(1, 1, cc.asMutSlice());
    let cxi = StorageImage2D<f32>.new(8, 1, cx.asMutSlice());
    for i in 0..8 { countBlades(ivec3(i32(i), 0, 0), ci, cs.asMutSlice(), cxi, ct.asMutSlice()); }
    finishBlades(ivec3(0, 0, 0), ci, cxi, StorageImage2D<vec4>.new(2, 1, ccol.asMutSlice()), ct.asMutSlice());
    check(cc[0] == 8 && cs[3] == 4 && ct[0] == 16 && ct[1] == 8 && ct[2] == 201 && cx[3] == 1.5 && ccol[1] == vec4(1.0, 0.5, 0.25, 1.0),
        "the stages on the CPU: {cc} {cs} {ct} {cx} {ccol}");
    // 32-bit atomics on the CPU go through 8-byte words: they wrap, and
    // leave the neighbours alone
    var List<u32> w = [7, u32.max, 9];
    let o1 = w.asMutSlice().atomicAdd(1, 2u32);
    var List<i32> sg = [1, -5, 3];
    let o2 = sg.asMutSlice().atomicAdd(1, i32.min);
    let neighbours = w[0] == 7u32 && w[2] == 9u32 && sg[0] == 1i32 && sg[2] == 3i32;
    check(o1 == u32.max && w[1] == 1u32 && o2 == -5i32 && sg[1] == 2147483643i32 && neighbours, "32-bit atomicAdd on the CPU: {w} {sg}");

    for p in [count, finish, pip] { dev.destroyPipeline(p); }
    for b in [b1, b2] { dev.destroyBindings(b); }
    for b in [slots, out] { dev.destroyBuffer(b); }
    for i in [counter, xs, color] { dev.destroyImage(i); }
}

fn queryChecks(gfx.Device dev) {
    let rt = target(dev, 4, 4);
    let z = target(dev, 4, 4, .Depth32F);
    let occluder = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, depthFormat: .Depth32F, depthCompare: .Always, depthWrite: true });
    let tester = colorPipeline(dev, { vertex: vsc(), fragment: fsc(), colorFormat: .Rgba8, depthFormat: .Depth32F, depthCompare: .Less, writeMask: 0 });
    var vs = List<gfx.ColorVertex>();
    ref quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.25, vec4(1.0, 1.0, 1.0, 1.0));   // 0: the occluder, everywhere
    ref quad(ref vs, -1.0, -1.0, 0.0, 1.0, 0.5, vec4(1.0, 0.0, 0.0, 1.0));    // 6: the left half, behind it
    ref quad(ref vs, -1.0, -1.0, 0.0, 1.0, 0.1, vec4(0.0, 1.0, 0.0, 1.0));    // 12: the left half, in front
    ref quad(ref vs, 0.0, -1.0, 1.0, 1.0, 0.1, vec4(0.0, 0.0, 1.0, 1.0));     // 18: the right half, in front
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let hidden = dev.occlusionQuery().expect("occlusion query");
    let shown = dev.occlusionQuery().expect("occlusion query");
    let twice = dev.occlusionQuery().expect("occlusion query");
    let sorted = dev.occlusionQuery().expect("occlusion query");
    check(dev.queryResult(shown) == null, "a query has no result before a frame that began it is done");
    dev.beginPass({ color: rt, depth: z, clearDepth: 1.0 });
    var enc = dev.encoder();
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.setPipeline(occluder);
    ref enc.draw(0, 6);
    ref enc.setPipeline(tester);
    ref enc.beginQuery(hidden);
    ref enc.draw(6, 6);
    ref enc.endQuery();
    ref enc.beginQuery(shown);
    ref enc.draw(12, 6);
    ref enc.endQuery();
    ref enc.beginQuery(twice);
    ref enc.draw(12, 6);
    ref enc.endQuery();
    dev.endPass();
    // a sorted pass: the right half (key 1) goes first, outside the queries
    dev.beginPass({ color: rt, depth: z, action: .Load, sort: true });
    var e2 = dev.encoder();
    ref e2.setBindings(bind);
    ref e2.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref e2.setPipeline(tester);
    ref e2.setSortKey(5);
    ref e2.beginQuery(sorted);
    ref e2.draw(12, 6);
    ref e2.endQuery();
    ref e2.setSortKey(3);
    ref e2.beginQuery(twice);
    ref e2.draw(12, 6);
    ref e2.endQuery();
    ref e2.setSortKey(1);
    ref e2.draw(18, 6);
    dev.endPass();
    dev.commit();
    dev.readImage(rt).expect("readImage");      // waits for the GPU
    let hv = dev.queryResult(hidden) ?? -1;
    let sv = dev.queryResult(shown) ?? -1;
    let tv = dev.queryResult(twice) ?? -1;
    let so = dev.queryResult(sorted) ?? -1;
    check(hv == 0 && sv > 0 && sv <= 16, "an occluded draw counts no samples, a visible one its samples: {hv} {sv}");
    check(tv == 2 * sv, "a query begun in two passes counts both: {tv}, {sv} each");
    check(so == sv, "a query in a sorted pass counts the draws recorded in it: {so}");
    // a frame that begins none keeps the results
    dev.beginPass({ color: rt });
    dev.endPass();
    dev.commit();
    dev.readImage(rt).expect("readImage");
    let again = dev.queryResult(shown) ?? -1;
    check(again == sv, "a frame that does not begin a query keeps its result: {again}");
    dev.destroyQuery(hidden);
    check(dev.queryResult(hidden) == null && dev.queryResult(gfx.Query {}) == null, "a destroyed query has no result");
    for q in [shown, twice, sorted] { dev.destroyQuery(q); }
    for p in [occluder, tester] { dev.destroyPipeline(p); }
    dev.destroyBindings(bind);
    dev.destroyBuffer(vb);
    dev.destroyImage(rt);
    dev.destroyImage(z);
}

// blockChecks: the mip levels of a compressed image whose sides are no
// multiples of 4 take their data by region like the others.
fn blockChecks(gfx.Device dev) {
    var wrong = List<int>();
    let img = dev.image({ width: 148, height: 132, format: .Bc7, mipLevels: 8 }).expect("BC7 image");
    for level in 0..8 {
        let r = gfx.ImageRegion { width: max(1, 148 >> level), height: max(1, 132 >> level), level: level };
        var d = List<u8>();
        for i in 0..gfx.imageBytes(gfx.PixelFormat.Bc7, r.width, r.height) { ref d.push(u8.wrap(i * 7 + level * 13 + 1)); }
        dev.updateImageRegion(img, r, d.asSlice());
        if dev.readImageRegion(img, r).expect("readImageRegion") != d { ref wrong.push(level); }
    }
    check(wrong.len() == 0, "a BC7 image's small mip levels keep what was written (wrong: {wrong})");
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
    regionChecks(dev);
    blockChecks(dev);
    vertexChecks(dev);
    drawChecks(dev);
    indirectChecks(dev);
    storageChecks(dev);
    queryChecks(dev);
    dev.close();
}
