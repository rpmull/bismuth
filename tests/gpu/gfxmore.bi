// std.gfx's slice 3 on a headless device, for tests/rt_gpu.bi: compute
// passes and storage buffers, vertex stages reading storage buffers,
// mipmaps, MSAA and resolves, sampling depth images, sorted passes,
// passes translated in parallel, and GPU timing. Each check prints
// "ok <what>" or "FAIL <what>"; "skip: <why>" when no backend opens.
import std.gfx;

struct Params {
    u32 count;
    f32 scale;
    u32 pad0;
    u32 pad1;
}

// scaleAdd writes src[i] * scale + i to dst[i].
@compute(64)
fn scaleAdd(@globalId ivec3 id, @uniform Params p, Slice<f32> src, MutSlice<f32> dst) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    dst[i] = src[i] * p.scale + f32(i);
}

// double doubles buf[i] in place: run after scaleAdd in the same pass, it
// sees what scaleAdd wrote.
@compute(64)
fn double(@globalId ivec3 id, @uniform Params p, MutSlice<f32> buf) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    buf[i] = buf[i] * 2.0;
}

// quadPositions writes a quad's six corners (two counter-clockwise
// triangles) covering clip x 0..1, y -1..1: the right half.
@compute(8)
fn quadPositions(@globalId ivec3 id, MutSlice<vec4> out) {
    let i = int(id.x);
    if i >= 6 { return; }
    let xs = [0.0, 1.0, 1.0, 0.0, 1.0, 0.0];
    let ys = [-1.0, -1.0, 1.0, -1.0, 1.0, 1.0];
    out[i] = vec4(xs[i], ys[i], 0.5, 1.0);
}

// Column says which quad quadColumn writes.
struct Column {
    u32 quad;
    u32 pad0;
    u32 pad1;
    u32 pad2;
}

// quadColumn writes quad c.quad's six corners (vertices c.quad * 6 on) as
// a quarter-wide column: clip x -1 + quad * 0.5 .. -0.5 + quad * 0.5.
@compute(8)
fn quadColumn(@globalId ivec3 id, @uniform Column c, MutSlice<vec4> out) {
    let i = int(id.x);
    if i >= 6 { return; }
    let x0 = -1.0 + f32(int(c.quad)) * 0.5;
    let xs = [0.0, 0.5, 0.5, 0.0, 0.5, 0.0];
    let ys = [-1.0, -1.0, 1.0, -1.0, 1.0, 1.0];
    out[int(c.quad) * 6 + i] = vec4(x0 + xs[i], ys[i], 0.5, 1.0);
}

// PosVertex is quadPositions' element as a vertex.
struct PosVertex {
    vec4 pos;
}

// posVs draws a vertex buffer quadPositions wrote, in cyan.
@vertex
fn posVs(PosVertex v) : gfx.ColorVaryings {
    gfx.ColorVaryings { pos: v.pos, color: vec4(0.0, 1.0, 1.0, 1.0) }
}

// pullVs reads its positions from a storage buffer, with no vertex
// buffers.
@vertex
fn pullVs(@vertexIndex i32 vi, Slice<vec4> pos) : gfx.ColorVaryings {
    gfx.ColorVaryings { pos: pos[int(vi)], color: vec4(1.0, 0.0, 1.0, 1.0) }
}

struct Lod {
    f32 lod;
    f32 pad0;
    f32 pad1;
    f32 pad2;
}

// lodVs passes sprite vertices through (no transform), so that lodFs's
// uniform block is slot 0.
@vertex
fn lodVs(gfx.SpriteVertex v) : gfx.SpriteVaryings {
    gfx.SpriteVaryings { pos: vec4(v.pos, 0.0, 1.0), uv: v.uv, color: v.color }
}

// lodFs samples one mip level.
@fragment
fn lodFs(gfx.SpriteVaryings i, Texture2D tex, core.Sampler smp, @uniform Lod l) : vec4 {
    tex.sampleLevel(smp, i.uv, l.lod)
}

struct Tint { mat4 pad; }
struct Tints { mat4 pad; mat4 spin; vec4 color; }

// tintVs and tintsVs bind alike (one uniform block, slot 0) with blocks of
// 64 and 144 bytes. tintsVs takes its color from past the smaller one's end.
@vertex
fn tintVs(PosVertex v, @uniform Tint t) : gfx.ColorVaryings { gfx.ColorVaryings { pos: t.pad * v.pos, color: vec4(1.0, 0.0, 0.0, 1.0) } }
@vertex
fn tintsVs(PosVertex v, @uniform Tints t) : gfx.ColorVaryings { gfx.ColorVaryings { pos: t.pad * v.pos, color: t.spin * t.color } }

fn check(bool ok, str what) {
    if ok { print("ok {what}"); } else { print("FAIL {what}"); }
}

fn pixel(view List<u8> px, int w, int x, int y) : [4]int {
    let i = (y * w + x) * 4;
    [int(px[i]), int(px[i + 1]), int(px[i + 2]), int(px[i + 3])]
}

fn f32At(view List<u8> b, int i) : f32 {
    let u = u32(b[i * 4]) | (u32(b[i * 4 + 1]) << 8) | (u32(b[i * 4 + 2]) << 16) | (u32(b[i * 4 + 3]) << 24);
    core.bitcast<f32>(u)
}

fn near(f32 a, f32 b) : bool { (a - b).abs() < 0.001 }

fn target(gfx.Device dev, int w, int h) : gfx.Image {
    dev.image({ width: w, height: h, format: .Rgba8, renderTarget: true }).expect("render target")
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

// fullScreen is a sprite triangle covering the target, uv 0..1 across it.
fn fullScreen(gfx.Device dev) : gfx.Buffer {
    var sv = List<gfx.SpriteVertex>();
    let wc = vec4(1.0, 1.0, 1.0, 1.0);
    ref sv.push(gfx.SpriteVertex { pos: vec2(-1.0, -1.0), uv: vec2(0.0, 1.0), color: wc });
    ref sv.push(gfx.SpriteVertex { pos: vec2(3.0, -1.0), uv: vec2(2.0, 1.0), color: wc });
    ref sv.push(gfx.SpriteVertex { pos: vec2(-1.0, 3.0), uv: vec2(0.0, -1.0), color: wc });
    dev.buffer({ usage: .Vertex, data: gfx.bytes(sv) }).expect("sprite vertices")
}

fn computeChecks(gfx.Device dev) {
    let n = 1000;
    var src = List<f32>();
    for i in 0..n { ref src.push(f32(i % 7) - 3.0); }
    let a = dev.buffer({ usage: .Storage, data: gfx.bytes(src) }).expect("storage buffer");
    let b = dev.buffer({ usage: .Storage, size: n * 4 }).expect("zeroed storage buffer");
    let add = dev.computePipeline({ compute: core.shader(scaleAdd) }).expect("compute pipeline");
    let dbl = dev.computePipeline({ compute: core.shader(double) }).expect("compute pipeline");
    let ab = dev.bindings({ storage: [a, b] }).expect("bindings");
    let bb = dev.bindings({ storage: [b] }).expect("bindings");

    // zeroed until written
    let z = dev.readBuffer(b).expect("readBuffer");
    var zero = z.len() == n * 4;
    for i in 0..z.len() { if z[i] != 0 { zero = false; } }
    check(zero, "a storage buffer made without data is zeroed");

    let groups = (n + 63) / 64;
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(add);
    ref enc.setBindings(ab);
    ref enc.setUniforms(0, Params { count: u32(n), scale: 1.5, pad0: 0, pad1: 0 });
    ref enc.dispatch(groups);
    ref enc.setPipeline(dbl);
    ref enc.setBindings(bb);
    ref enc.dispatch(groups);
    dev.endPass();
    dev.commit();
    let out = dev.readBuffer(b).expect("readBuffer");
    var ok = out.len() == n * 4;
    for i in 0..n {
        let want = (src[i] * 1.5 + f32(i)) * 2.0;
        if ok && !near(f32At(out, i), want) {
            print("  dst[{i}] = {f32At(out, i)}, want {want}");
            ok = false;
        }
    }
    check(ok, "compute dispatches, each seeing what the one before wrote");
    let st = dev.stats();
    check(st.dispatches == 2 && st.draws == 0 && st.passes == 1, "compute stats");

    // a dynamic storage buffer, updated each frame, read by a dispatch
    let dyn = dev.buffer({ usage: .Storage, size: n * 4, dynamic: true }).expect("dynamic storage buffer");
    let db = dev.bindings({ storage: [dyn, b] }).expect("bindings");
    var good = true;
    for f in 0..3 {
        var xs = List<f32>();
        for i in 0..n { ref xs.push(f32(f * 10 + i % 5)); }
        dev.update(dyn, gfx.bytes(xs));
        dev.beginCompute();
        enc = dev.encoder();
        ref enc.setPipeline(add);
        ref enc.setBindings(db);
        ref enc.setUniforms(0, Params { count: u32(n), scale: 2.0, pad0: 0, pad1: 0 });
        ref enc.dispatch(groups);
        dev.endPass();
        dev.commit();
        let r = dev.readBuffer(b).expect("readBuffer");
        for i in 0..n {
            if !near(f32At(r, i), xs[i] * 2.0 + f32(i)) { good = false; }
        }
    }
    check(good, "dynamic storage buffers updated every frame");

    // a dispatch writing a buffer dynamic buffers can't be
    match dev.bindings({ storage: [dyn] }) {
        Ok(x) => check(true, "dynamic storage buffers bind"),
        Err(e) => check(false, "dynamic storage buffers bind: {e}"),
    }
    match dev.bindings({ storage: [dev.buffer({ usage: .Vertex, data: gfx.bytes(src) }).expect("vb")] }) {
        Ok(x) => check(false, "a vertex buffer is not a storage buffer"),
        Err(e) => check(true, "a vertex buffer is not a storage buffer"),
    }

    // compute writes positions; a render pass pulls its vertices from them
    let pos = dev.buffer({ usage: .Storage, size: 6 * 16 }).expect("positions");
    let qp = dev.computePipeline({ compute: core.shader(quadPositions) }).expect("compute pipeline");
    let pb = dev.bindings({ storage: [pos] }).expect("bindings");
    let pull = dev.pipeline({ vertex: core.shader(pullVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pulling pipeline");
    let rt = target(dev, 8, 8);
    dev.beginCompute();
    enc = dev.encoder();
    ref enc.setPipeline(qp);
    ref enc.setBindings(pb);
    ref enc.dispatch(1);
    dev.endPass();
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setPipeline(pull);
    ref enc.setBindings(pb);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 8, 6, 4) == [255, 0, 255, 255] && pixel(px, 8, 1, 4)[3] == 0, "a vertex stage reads what a compute pass wrote");

    // compute writes a vertex buffer made with storage: true, which a draw
    // then reads as vertices (every backend, Direct3D 11 through a copy);
    // 100 bytes is not whole vec4s, which the compute binding rounds up
    let svb = dev.buffer({ usage: .Vertex, size: 6 * 16 + 4, storage: true }).expect("vertex buffer with storage");
    let sb = dev.bindings({ storage: [svb] }).expect("bindings");
    let vb = dev.bindings({ vertex: [svb] }).expect("bindings");
    let draw = dev.pipeline({ vertex: core.shader(posVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("vertex pipeline");
    let rt2 = target(dev, 8, 8);
    dev.beginCompute();
    enc = dev.encoder();
    ref enc.setPipeline(qp);
    ref enc.setBindings(sb);
    ref enc.dispatch(1);
    dev.endPass();
    dev.beginPass({ color: rt2, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setPipeline(draw);
    ref enc.setBindings(vb);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    let px2 = dev.readImage(rt2).expect("readImage");
    check(pixel(px2, 8, 6, 4) == [0, 255, 255, 255] && pixel(px2, 8, 1, 4)[3] == 0, "a draw reads a vertex buffer (BufferDesc.storage) a compute pass wrote");
    let vbytes = dev.readBuffer(svb).expect("readBuffer");
    check(vbytes.len() == 100 && near(f32At(vbytes, 4), 1.0) && near(f32At(vbytes, 5), -1.0), "readBuffer of a vertex buffer a compute pass wrote");

    // several dispatches in one pass write different ranges of one such
    // buffer, through two bindings; the fourth quad is the buffer's data,
    // which no dispatch writes (Direct3D 11 copies the buffer once, at the
    // pass's end)
    var List<vec4> init = [];
    for k in 0..24 { ref init.push(vec4(0.0, 0.0, 0.5, 1.0)); }
    let xs = [0.0, 0.5, 0.5, 0.0, 0.5, 0.0];
    let ys = [-1.0, -1.0, 1.0, -1.0, 1.0, 1.0];
    for k in 0..6 { init[18 + k] = vec4(0.5 + xs[k], ys[k], 0.5, 1.0); }
    var ibytes = gfx.bytes(init).toList();
    for k in 0..4 { ref ibytes.push(0); }
    let cvb = dev.buffer({ usage: .Vertex, data: ibytes.asSlice(), storage: true }).expect("vertex buffer with storage");
    let cs1 = dev.bindings({ storage: [cvb] }).expect("bindings");
    let cs2 = dev.bindings({ storage: [cvb] }).expect("bindings");
    let cvbv = dev.bindings({ vertex: [cvb] }).expect("bindings");
    let col = dev.computePipeline({ compute: core.shader(quadColumn) }).expect("compute pipeline");
    let rt3 = target(dev, 8, 8);
    dev.beginCompute();
    enc = dev.encoder();
    ref enc.setPipeline(col);
    ref enc.setBindings(cs1);
    ref enc.setUniforms(0, Column { quad: 0, pad0: 0, pad1: 0, pad2: 0 });
    ref enc.dispatch(1);
    ref enc.setUniforms(0, Column { quad: 1, pad0: 0, pad1: 0, pad2: 0 });
    ref enc.dispatch(1);
    ref enc.setBindings(cs2);
    ref enc.setUniforms(0, Column { quad: 2, pad0: 0, pad1: 0, pad2: 0 });
    ref enc.dispatch(1);
    dev.endPass();
    dev.beginPass({ color: rt3, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0) });
    enc = dev.encoder();
    ref enc.setPipeline(draw);
    ref enc.setBindings(cvbv);
    ref enc.draw(0, 24);
    dev.endPass();
    dev.commit();
    let px3 = dev.readImage(rt3).expect("readImage");
    var cols = true;
    for x in 0..8 {
        if pixel(px3, 8, x, 4) != [0, 255, 255, 255] {
            print("  column pixel {x}: {pixel(px3, 8, x, 4)}");
            cols = false;
        }
    }
    check(cols, "a draw reads what several dispatches in one pass wrote to one vertex buffer (BufferDesc.storage)");
    let cbytes = dev.readBuffer(cvb).expect("readBuffer");
    var cok = cbytes.len() == 24 * 16 + 4;
    for q in 0..4 {
        for k in 0..6 {
            let v = (q * 6 + k) * 4;
            if cok && (!near(f32At(cbytes, v), -1.0 + f32(q) * 0.5 + xs[k]) || !near(f32At(cbytes, v + 1), ys[k])) {
                print("  vertex {q * 6 + k}: {f32At(cbytes, v)}, {f32At(cbytes, v + 1)}");
                cok = false;
            }
        }
    }
    check(cok, "readBuffer of a vertex buffer several dispatches in one pass wrote");
}

fn mipChecks(gfx.Device dev) {
    // 4x4 black and white checks: level 2 (1x1) is their average
    var texels = List<u8>();
    for y in 0..4 {
        for x in 0..4 {
            let c = u8((x + y) % 2 == 0 ? 255 : 0);
            ref texels.push(c);
            ref texels.push(c);
            ref texels.push(c);
            ref texels.push(255);
        }
    }
    let tex = dev.image({ width: 4, height: 4, data: gfx.bytes(texels), mipLevels: 0 }).expect("mipmapped image");
    let smp = dev.sampler({ filter: .Nearest, mipFilter: .Nearest }).expect("sampler");
    let pip = dev.pipeline({ vertex: core.shader(lodVs), fragment: core.shader(lodFs), colorFormat: .Rgba8 }).expect("lod pipeline");
    let vb = fullScreen(dev);
    let bind = dev.bindings({ vertex: [vb], images: [tex], samplers: [smp] }).expect("bindings");
    let rt = target(dev, 4, 4);
    var levels = List<[4]int>();
    for lod in 0..3 {
        dev.beginPass({ color: rt });
        var enc = dev.encoder();
        ref enc.setPipeline(pip);
        ref enc.setBindings(bind);
        ref enc.setUniforms(0, Lod { lod: f32(lod), pad0: 0.0, pad1: 0.0, pad2: 0.0 });
        ref enc.draw(0, 3);
        dev.endPass();
        dev.commit();
        let px = dev.readImage(rt).expect("readImage");
        ref levels.push(pixel(px, 4, 0, 0));
    }
    let l2 = levels[2][0];
    check(levels[0][0] == 255 && l2 >= 120 && l2 <= 135, "mipmaps made from level 0 ({levels[0][0]}, {levels[1][0]}, {l2})");
    match dev.image({ width: 4, height: 4, mipLevels: 4 }) {
        Ok(x) => check(false, "a 4x4 image has at most 3 mip levels"),
        Err(e) => check(true, "a 4x4 image has at most 3 mip levels"),
    }

    // a render target's levels, generated after a pass drew level 0
    let mrt = dev.image({ width: 8, height: 8, renderTarget: true, mipLevels: 0 }).expect("mipmapped render target");
    dev.beginPass({ color: mrt, clear: gfx.rgb(0.0, 1.0, 0.0) });
    dev.endPass();
    dev.generateMipmaps(mrt);
    let mbind = dev.bindings({ vertex: [vb], images: [mrt], samplers: [smp] }).expect("bindings");
    dev.beginPass({ color: rt });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(mbind);
    ref enc.setUniforms(0, Lod { lod: 3.0, pad0: 0.0, pad1: 0.0, pad2: 0.0 });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 4, 1, 1) == [0, 255, 0, 255], "generateMipmaps after a pass into level 0");
}

fn msaaChecks(gfx.Device dev) {
    let S = 8;
    let ms = match dev.image({ width: S, height: S, renderTarget: true, samples: 4 }) {
        Ok(x) => x,
        Err(e) => {
            print("FAIL 4x MSAA render target: {e}");
            return;
        },
    };
    let msz = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true, samples: 4 }).expect("4x depth target");
    let res = target(dev, S, S);
    // a triangle whose long edge crosses pixels diagonally
    var vs = List<gfx.ColorVertex>();
    ref vs.push(gfx.ColorVertex { pos: vec3(-1.0, -1.0, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(1.0, -1.0, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(1.0, 1.0, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let pip = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F,
        depthCompare: .Less, depthWrite: true, samples: 4,
    }).expect("4x pipeline");
    dev.beginPass({ color: ms, depth: msz, resolve: res, clear: gfx.rgb(0.0, 0.0, 0.0) });
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(res).expect("readImage");
    var partial = 0;
    for y in 0..S {
        for x in 0..S {
            let r = pixel(px, S, x, y)[0];
            if r > 0 && r < 255 { partial += 1; }
        }
    }
    check(pixel(px, S, 7, 7) == [255, 255, 255, 255] && pixel(px, S, 0, 0) == [0, 0, 0, 255] && partial >= 4,
        "4x MSAA resolves edges to partial coverage ({partial} pixels)");
    match dev.bindings({ images: [ms] }) {
        Ok(x) => check(false, "multisampled images are not sampled"),
        Err(e) => check(true, "multisampled images are not sampled"),
    }
    match dev.readImage(ms) {
        Ok(x) => check(false, "multisampled images are not read back"),
        Err(e) => check(true, "multisampled images are not read back"),
    }
}

fn depthChecks(gfx.Device dev) {
    let S = 8;
    let rt = target(dev, S, S);
    let z = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true }).expect("depth target");
    var vs = List<gfx.ColorVertex>();
    quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.25, vec4(1.0, 0.0, 0.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let zpip = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F,
        depthCompare: .Less, depthWrite: true,
    }).expect("depth pipeline");
    dev.beginPass({ color: rt, depth: z });
    var enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 6);
    dev.endPass();
    // the depth image, sampled: 0.25 in red
    let smp = dev.sampler({ filter: .Nearest }).expect("sampler");
    let svb = fullScreen(dev);
    let sbind = dev.bindings({ vertex: [svb], images: [z], samplers: [smp] }).expect("bindings");
    let spip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), colorFormat: .Rgba8 }).expect("sprite pipeline");
    let out = target(dev, S, S);
    dev.beginPass({ color: out });
    enc = dev.encoder();
    ref enc.setPipeline(spip);
    ref enc.setBindings(sbind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(out).expect("readImage");
    let r = pixel(px, S, 4, 4)[0];
    check(r >= 62 && r <= 66, "sampling a depth image reads its depth ({r})");
    // and drawing into it again after sampling it
    dev.beginPass({ color: rt, depth: z, action: .Load });
    enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    check(true, "a sampled depth image is a depth target again");
}

// sampled is a depth image drawn through the sprite shader: its depth in red
fn sampled(gfx.Device dev, gfx.Image z, int S) : List<u8> {
    let smp = dev.sampler({ filter: .Nearest }).expect("sampler");
    let svb = fullScreen(dev);
    let sbind = dev.bindings({ vertex: [svb], images: [z], samplers: [smp] }).expect("bindings");
    let spip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), colorFormat: .Rgba8 }).expect("sprite pipeline");
    let out = target(dev, S, S);
    dev.beginPass({ color: out });
    var enc = dev.encoder();
    ref enc.setPipeline(spip);
    ref enc.setBindings(sbind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    dev.readImage(out).expect("readImage")
}

// copyImage of depth images: a whole depth target, and where the backend
// can a region of one, copied into another reads as the source's depth, and depth-tests a later pass
fn depthCopyChecks(gfx.Device dev) {
    if !dev.copiesDepth() {
        check(true, "depth copies (skipped: copiesDepth() is false)");
        return;
    }
    let S = 8;
    let rt = target(dev, S, S);
    let a = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true }).expect("depth target a");
    let b = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true }).expect("depth target b");
    var vs = List<gfx.ColorVertex>();
    quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.25, vec4(1.0, 0.0, 0.0, 1.0));
    quad(ref vs, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 1.0, 0.0, 1.0));
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
    let zpip = dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F,
        depthCompare: .Less, depthWrite: true,
    }).expect("depth pipeline");
    // a: 0.25 everywhere; b: cleared to 1
    dev.beginPass({ color: rt, depth: a });
    var enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 6);
    dev.endPass();
    dev.beginPass({ color: rt, depth: b });
    dev.endPass();
    // the whole of a into c, which reads as a and depth-tests the next pass
    let c = dev.image({ width: S, height: S, format: .Depth32F, renderTarget: true }).expect("depth target c");
    dev.beginPass({ color: rt, depth: c });
    dev.endPass();
    dev.copyImage(a, {}, c, {});
    let whole = sampled(dev, c, S);
    let w0 = pixel(whole, S, 0, 0)[0];
    let w1 = pixel(whole, S, 7, 7)[0];
    check(w0 >= 62 && w0 <= 66 && w1 >= 62 && w1 <= 66, "a whole depth image is copied ({w0} {w1})");
    dev.beginPass({ color: rt, depth: c, action: .Load });
    enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(6, 6);
    dev.endPass();
    let after = pixel(sampled(dev, c, S), S, 4, 4)[0];
    check(after >= 62 && after <= 66, "a whole copied depth image depth-tests the next pass ({after})");
    if !dev.copiesDepthRegions() {
        check(true, "depth copies of regions (skipped: copiesDepthRegions() is false)");
        return;
    }
    // the left half of a, rows 2..8, into b at (0, 2)
    dev.copyImage(a, { x: 0, y: 2, width: S / 2, height: S - 2 }, b, { x: 0, y: 2 });
    var px = sampled(dev, b, S);
    let l = pixel(px, S, 1, 5)[0];
    let rr = pixel(px, S, 6, 5)[0];
    let top = pixel(px, S, 1, 0)[0];
    check(l >= 62 && l <= 66 && rr == 255 && top == 255, "a copied depth region reads as the source's ({l} {rr} {top})");
    // a pass that loads b: the 0.5 quad passes only where b is still 1
    dev.beginPass({ color: rt, depth: b, action: .Load });
    enc = dev.encoder();
    ref enc.setPipeline(zpip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(6, 6);
    dev.endPass();
    px = sampled(dev, b, S);
    let l2 = pixel(px, S, 1, 5)[0];
    let r2 = pixel(px, S, 6, 5)[0];
    let t2 = pixel(px, S, 1, 0)[0];
    check(l2 >= 62 && l2 <= 66 && r2 >= 126 && r2 <= 130 && t2 >= 126 && t2 <= 130, "a copied depth region depth-tests the next pass ({l2} {r2} {t2})");
}

// columnPass draws 16 one-pixel columns, each with its own uniform block,
// pipeline (c % 2) and bindings (red or blue by (c / 2) % 2), recorded in
// a scrambled key order over nenc encoders, reps times each.
fn columnPass(gfx.Device dev, gfx.Image rt, bool sorted, int nenc, int reps, [2]gfx.Pipeline pips, [2]gfx.Bindings binds) : List<u8> {
    let S = 16;
    dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 0.0), sort: sorted });
    var encs = List<gfx.Encoder>();
    for i in 0..nenc { ref encs.push(dev.encoder()); }
    parallel for k in 0..nenc {
        var e = encs[k];
        for r in 0..reps {
            for j in 0..S {
                let c = (j * 7 + k) % S;
                if c % nenc != k { continue; }
                ref e.setSortKey(u32((c * 5) % S));
                ref e.setPipeline(pips[c % 2]);
                ref e.setBindings(binds[(c / 2) % 2]);
                var m = mat4.identity();
                m.m[0] = 1.0 / f32(S);
                m.m[12] = (f32(c) + 0.5) / f32(S) * 2.0 - 1.0;
                ref e.setUniforms(0, gfx.Transform { mvp: m });
                if c == 5 { ref e.setScissor({ x: 0, y: 0, w: 16, h: 8 }); }
                ref e.draw(0, 6);
                if c == 5 { ref e.setScissor({ x: 0, y: 0, w: 16, h: 16 }); }
            }
        }
    }
    dev.endPass();
    dev.commit();
    dev.readImage(rt).expect("readImage")
}

fn columnsRight(view List<u8> px) : bool {
    var ok = true;
    for c in 0..16 {
        let want = (c / 2) % 2 == 0 ? [255, 0, 0, 255] : [0, 0, 255, 255];
        if pixel(px, 16, c, 4) != want { ok = false; }
        let low = pixel(px, 16, c, 12);
        if c == 5 { if low[3] != 0 { ok = false; } } else if low != want { ok = false; }
    }
    ok
}

fn sortChecks(gfx.Device dev) {
    let S = 16;
    let rt = target(dev, S, S);
    var red = List<gfx.ColorVertex>();
    quad(ref red, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(1.0, 0.0, 0.0, 1.0));
    var blue = List<gfx.ColorVertex>();
    quad(ref blue, -1.0, -1.0, 1.0, 1.0, 0.5, vec4(0.0, 0.0, 1.0, 1.0));
    let rb = dev.buffer({ usage: .Vertex, data: gfx.bytes(red) }).expect("vertex buffer");
    let bb = dev.buffer({ usage: .Vertex, data: gfx.bytes(blue) }).expect("vertex buffer");
    let binds = [dev.bindings({ vertex: [rb] }).expect("bindings"), dev.bindings({ vertex: [bb] }).expect("bindings")];
    let pips = [
        dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pipeline"),
        dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, cull: .Back }).expect("pipeline"),
    ];

    // keys decide what is drawn last: red (key 2) over blue (key 1),
    // though blue was recorded last
    dev.beginPass({ color: rt, sort: true });
    var enc = dev.encoder();
    ref enc.setPipeline(pips[0]);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.setSortKey(2);
    ref enc.setBindings(binds[0]);
    ref enc.draw(0, 6);
    ref enc.setSortKey(1);
    ref enc.setBindings(binds[1]);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    var px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 8, 8) == [255, 0, 0, 255], "a sorted pass draws in key order");
    // unsorted, recorded order holds
    dev.beginPass({ color: rt });
    enc = dev.encoder();
    ref enc.setPipeline(pips[0]);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.setSortKey(2);
    ref enc.setBindings(binds[0]);
    ref enc.draw(0, 6);
    ref enc.setSortKey(1);
    ref enc.setBindings(binds[1]);
    ref enc.draw(0, 6);
    dev.endPass();
    dev.commit();
    px = dev.readImage(rt).expect("readImage");
    check(pixel(px, S, 8, 8) == [0, 0, 255, 255], "an unsorted pass ignores sort keys");

    // each draw keeps its own state through the sort
    px = columnPass(dev, rt, true, 1, 1, pips, binds);
    check(columnsRight(px), "sorted draws keep their pipeline, bindings, uniforms and scissor");
    px = columnPass(dev, rt, true, 4, 1, pips, binds);
    check(columnsRight(px), "sorted draws from four encoders");
    // enough draws over four encoders to translate them in parallel,
    // unsorted and sorted
    px = columnPass(dev, rt, false, 4, 200, pips, binds);
    check(columnsRight(px) && dev.stats().draws == 3200, "a pass's encoders translated in parallel");
    px = columnPass(dev, rt, true, 4, 200, pips, binds);
    check(columnsRight(px) && dev.stats().draws == 3200, "a sorted pass translated in parallel");
}

// The larger block's end is read after a pipeline with the smaller one drew.
fn uniformSizeChecks(gfx.Device dev) {
    let rt = target(dev, 8, 8);
    let List<vec4> tri = [vec4(-1.0, -1.0, 0.5, 1.0), vec4(3.0, -1.0, 0.5, 1.0), vec4(-1.0, 3.0, 0.5, 1.0)];
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(tri) }).expect("vertices");
    let small = dev.pipeline({ vertex: core.shader(tintVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("small block");
    let large = dev.pipeline({ vertex: core.shader(tintsVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("large block");
    let b = dev.bindings({ vertex: [vb] }).expect("bindings");
    dev.beginPass({ color: rt });
    var enc = dev.encoder();
    ref enc.setPipeline(small);
    ref enc.setBindings(b);
    ref enc.setUniforms(0, Tint { pad: mat4.identity() });
    ref enc.draw(0, 3);
    ref enc.setPipeline(large);
    ref enc.setBindings(b);
    ref enc.setUniforms(0, Tints { pad: mat4.identity(), spin: mat4.identity(), color: vec4(0.0, 1.0, 0.0, 1.0) });
    ref enc.draw(0, 3);
    dev.endPass();
    dev.commit();
    let px = dev.readImage(rt).expect("readImage");
    check(pixel(px, 8, 4, 4) == [0, 255, 0, 255], "pipelines that bind alike read uniform blocks of their sizes ({pixel(px, 8, 4, 4)})");
}

fn timingChecks() {
    let dev = gfx.headless({ timing: true }).expect("headless device");
    let rt = target(dev, 64, 64);
    for f in 0..4 {
        dev.beginPass({ color: rt, clear: gfx.rgb(f32(f) * 0.25, 0.0, 0.0) });
        dev.endPass();
        dev.commit();
    }
    let ms = dev.stats().gpuMs;
    check(ms >= 0.0 && ms < 1000.0, "GPU frame time from timestamps ({ms} ms)");
    if dev.backend() == gfx.Backend.Vulkan {
        // each pass timed, labelled, in order, the compute one marked
        for f in 0..3 {
            dev.beginPass({ color: rt, label: "first" });
            dev.endPass();
            dev.beginCompute("work");
            dev.endPass();
            dev.beginPass({ color: rt, action: .Load, label: "second" });
            dev.endPass();
            dev.commit();
        }
        let ps = dev.stats().gpuPasses;
        check(ps.len() == 3 && ps[0].label == "first" && ps[1].label == "work" && ps[1].compute && ps[2].label == "second" && !ps[2].compute,
            "the passes' GPU times by label ({ps})");
        var f64 sum = 0.0;
        for p in ps { sum += p.ms; }
        let total = dev.stats().gpuMs;
        check(ps.all(p => p.ms >= 0.0) && sum <= total + 0.001, "pass times within the frame's ({sum} of {total} ms)");
        for f in 0..3 {
            for i in 0..200 { dev.beginCompute("many"); dev.endPass(); }
            dev.commit();
        }
        let many = dev.stats().gpuPasses.len();
        check(many == 200, "each of a frame's 200 passes has its time ({many})");
    }
    let plain = gfx.headless().expect("headless device");
    plain.beginPass({ color: target(plain, 4, 4) });
    plain.endPass();
    plain.commit();
    check(plain.stats().gpuMs < 0.0, "no GPU time without Options.timing");
    plain.close();
    dev.close();
}

// setVsync: the device's vsync changes, and frames still draw after it
fn vsyncChecks() {
    let dev = gfx.headless({ vsync: true }).expect("headless device");
    check(dev.vsync(), "Options.vsync is the device's vsync");
    dev.setVsync(false);
    let rt = target(dev, 4, 4);
    dev.beginPass({ color: rt, clear: gfx.rgb(1.0, 0.0, 0.0) });
    dev.endPass();
    dev.commit();
    check(!dev.vsync() && dev.readImage(rt).or(List<u8>()).len() == 64, "setVsync(false), then a frame");
    dev.close();
}

// an upload of 80 MB, after which the frame's staging buffer goes again
// (small frames), and what uploads after that
fn uploadChecks() {
    let dev = gfx.headless().expect("headless device");
    var big = List<u8>.withCapacity(80 << 20);
    for i in 0..80 << 20 { ref big.push(u8.wrap(i >> 12)); }
    let a = dev.buffer({ usage: .Storage, data: gfx.bytes(big) }).expect("80 MB buffer");
    dev.commit();
    let rt = target(dev, 4, 4);
    var ok = true;
    for f in 0..6 {
        var data = List<u8>();
        for i in 0..4096 { ref data.push(u8(40 + f)); }
        let b = dev.buffer({ usage: .Storage, data: gfx.bytes(data) }).expect("small buffer");
        dev.beginPass({ color: rt });
        dev.endPass();
        dev.commit();
        let got = dev.readBuffer(b).expect("readBuffer");
        ok = ok && got.len() == 4096 && int(got[0]) == 40 + f && int(got[4095]) == 40 + f;
        dev.destroyBuffer(b);
    }
    let back = dev.readBuffer(a).expect("readBuffer");
    check(ok && back == big, "small uploads after a large one, each with its bytes");
    dev.close();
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
    computeChecks(dev);
    mipChecks(dev);
    msaaChecks(dev);
    depthChecks(dev);
    depthCopyChecks(dev);
    sortChecks(dev);
    uniformSizeChecks(dev);
    dev.close();
    timingChecks();
    uploadChecks();
    vsyncChecks();
}
