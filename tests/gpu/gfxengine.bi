// std.gfx features an engine renderer needs (bgfx's state, for
// Claymore), on a headless device, for tests/rt_gpu.bi: blend factors,
// operations, write masks, blend constants and alpha to coverage;
// depth-only passes, separate depth load actions and depth bias;
// screen-space derivatives; comparison samplers; several color targets.
// Each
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
    dev.close();
}
