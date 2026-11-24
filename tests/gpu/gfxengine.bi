// std.gfx features an engine renderer needs (bgfx's state, for
// Claymore), on a headless device, for tests/rt_gpu.bi: blend factors,
// operations, write masks, blend constants and alpha to coverage. Each
// check prints "ok <what>" or "FAIL <what>"; "skip: <why>" when no
// backend opens.
import std.gfx;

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
    dev.close();
}
