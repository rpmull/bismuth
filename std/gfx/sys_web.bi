// gfx on the web (--target web): WebGPU, through the runtime (bic's
// runtime.js), which keeps the GPU objects in a handle table. An object's
// be holds its handle. A pass is translated here, as the native backends
// translate theirs, into one command list (WEB_* commands) and the
// pass's uniform data, which the runtime replays into a GPURenderPass or
// GPUComputePass. A frame's passes and copies are submitted together, at
// commit or before a write, a destroy or a readback that comes after them;
// their uniforms go through one ring buffer bound with dynamic offsets.
// Stages run as the WGSL bic shader made for them
// (ShaderCode.wgsl); bind group g of a pipeline is its stages' descriptor
// set g. Waits (the device, pipelines, readbacks, the next animation
// frame at commit) suspend the program, which needs JavaScript Promise
// Integration (Chrome 137 or later).

extern c fn __bi_gpu_open(i32 windowed, i32 samples, *u8 out) : i32;
extern c fn __bi_gpu_text(*u8 buf, i32 cap) : i32;
extern c fn __bi_gpu_supports(i32 format, i32 target) : i32;
extern c fn __bi_gpu_buffer(i32 size, i32 usage, *u8 data, i32 n) : i32;
extern c fn __bi_gpu_buffer_write(i32 h, i32 offset, *u8 data, i32 n);
extern c fn __bi_gpu_destroy(i32 h);
extern c fn __bi_gpu_texture(i32 w, i32 h, i32 format, i32 flags, i32 mips, i32 samples, i32 kind, i32 layers) : i32;
extern c fn __bi_gpu_texture_write(i32 h, i32 x, i32 y, i32 w, i32 hh, i32 level, i32 layer, i32 layers, i32 rowBytes, i32 rows, *u8 data, i32 n);
extern c fn __bi_gpu_sampler(i32 minF, i32 magF, i32 mipF, i32 wu, i32 wv, i32 ww, i32 cmp, i32 aniso, f32 lodMin, f32 lodMax) : i32;
extern c fn __bi_gpu_shader(*u8 code, i32 n) : i32;
extern c fn __bi_gpu_pipeline(*u8 words, i32 n) : i32;
extern c fn __bi_gpu_pipeline_ready(i32 h) : i32;
extern c fn __bi_gpu_pass(*u8 desc, i32 nd, *u8 cmds, i32 nc, *u8 unif, i32 nu);
extern c fn __bi_gpu_present(i32 windowed, i32 timing);
extern c fn __bi_gpu_ms() : f64;
extern c fn __bi_gpu_finish();
extern c fn __bi_gpu_read(i32 kind, *u8 words, i32 n, *u8 out) : i32;
extern c fn __bi_gpu_readback(i32 kind, *u8 words, i32 n) : i32;
extern c fn __bi_gpu_readback_ready(i32 h) : i32;
extern c fn __bi_gpu_readback_take(i32 h, *u8 out) : i32;
extern c fn __bi_gpu_copy_texture(i32 a, i32 ax, i32 ay, i32 al, i32 alayer, i32 b, i32 bx, i32 by, i32 bl, i32 blayer, i32 w, i32 h);
extern c fn __bi_gpu_mipmaps(i32 h);
extern c fn __bi_gpu_close(i32 windowed);
extern c fn __bi_gpu_limit(i32 which) : i32;

// vulkan.bi is built on every target; the web has no Vulkan.
const VK_LIB = "";
const VK_SURFACE_EXT = "";
fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError { GfxError.Unavailable("the web has no Vulkan") }

// The commands of a pass's list, as the runtime replays them.
const WEB_PIPELINE = 1;        // handle
const WEB_GROUP = 2;           // group, n, then n entries: binding, kind (WEB_RES_*), handle, offset, size
const WEB_OFFSETS = 3;         // group, n, then n dynamic offsets: sets the group
const WEB_VERTEX = 4;          // slot, handle, offset
const WEB_INDEX = 5;           // handle, 32-bit, offset
const WEB_DRAW = 6;            // vertices, instances, first vertex, first instance
const WEB_DRAW_INDEXED = 7;    // indices, instances, first index, base vertex, first instance
const WEB_DISPATCH = 8;        // x, y, z
const WEB_SCISSOR = 9;         // x, y, w, h
const WEB_VIEWPORT = 10;       // x, y, w, h
const WEB_BLEND = 11;          // r, g, b, a (f32 bits)
const WEB_DRAW_INDIRECT = 12;  // handle, offset
const WEB_DRAW_INDEXED_INDIRECT = 13;
const WEB_DISPATCH_INDIRECT = 14;

const WEB_RES_UNIFORM = 0;     // the uniform ring, at a dynamic offset
const WEB_RES_BUFFER = 1;
const WEB_RES_TEXTURE = 2;
const WEB_RES_SAMPLER = 3;
const WEB_RES_STORAGE_IMAGE = 4;

// WebGfx is the backend's state (DevState.be).
struct WebGfx {
    List<u32> cmds;      // the pass being translated
    List<u32> desc;
    *u8 unif;            // its uniform data
    int unifCap;
    bool windowed;
}

fn webState(*DevState s) : *WebGfx unsafe { mem.cast<WebGfx>(s[0].be) }

// an object's be: a cell holding its runtime handle
fn beNew(int h) : *u8 unsafe {
    let p = mem.alloc<i32>(1);
    p[0] = i32(h);
    mem.cast<u8>(p)
}

fn beH(*u8 be) : u32 unsafe { mem.isNull(be) ? 0 : u32(mem.cast<i32>(be)[0]) }

fn beFree(*u8 be) unsafe {
    if mem.isNull(be) { return; }
    __bi_gpu_destroy(i32(beH(be)));
    mem.free(mem.cast<i32>(be));
}

// webText is the runtime's last message (an error, or the adapter's name).
fn webText() : str unsafe {
    let buf = mem.alloc<u8>(2048);
    defer mem.free(buf);
    let n = int(__bi_gpu_text(buf, 2048));
    strFromBytes(buf, n)
}

fn webBytes(view List<u32> w) : *u8 unsafe { mem.cast<u8>(w.asSlice().data()) }

fn sysOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match s[0].backend {
        Auto => { s[0].backend = Backend.WebGPU; },
        WebGPU => {},
        _ => { return GfxError.Unavailable("{s[0].backend} is not available on the web; use WebGPU"); },
    }
    let windowed = n.kind == window.NATIVE_WEB;
    let out = mem.alloc<i32>(2);
    defer mem.free(out);
    if __bi_gpu_open(windowed ? 1 : 0, i32(s[0].samples), mem.cast<u8>(out)) != 0 { return GfxError.Unavailable(webText()); }
    s[0].adapter = webText();
    s[0].swapFormat = out[0] == 2 ? PixelFormat.Rgba8 : PixelFormat.Bgra8;
    let w = mem.alloc<WebGfx>(1);
    mem.write(w, 0, WebGfx { cmds: List<u32>(), desc: List<u32>(), unif: mem.null<u8>(), unifCap: 0, windowed: windowed });
    s[0].be = mem.cast<u8>(w);
}

fn sysClose(*DevState s) unsafe {
    let w = webState(s);
    if mem.isNull(mem.cast<u8>(w)) { return; }
    for i in 0..s[0].pipelines.used {
        let id = s[0].pipelines.idAt(i);
        if id != 0 { sysDropPipeline(s, s[0].pipelines.get(id)); }
    }
    for i in 0..s[0].shaders.used {
        let id = s[0].shaders.idAt(i);
        if id != 0 { sysDropShader(s, s[0].shaders.get(id)); }
    }
    for i in 0..s[0].samplers.used {
        let id = s[0].samplers.idAt(i);
        if id != 0 { sysDropSampler(s, s[0].samplers.get(id)); }
    }
    for i in 0..s[0].images.used {
        let id = s[0].images.idAt(i);
        if id != 0 { sysDropImage(s, s[0].images.get(id)); }
    }
    for i in 0..s[0].buffers.used {
        let id = s[0].buffers.idAt(i);
        if id != 0 { sysDropBuffer(s, s[0].buffers.get(id)); }
    }
    __bi_gpu_close(w[0].windowed ? 1 : 0);
    if !mem.isNull(w[0].unif) { mem.free(w[0].unif); }
    mem.drop(w, 0);
    mem.free(w);
    s[0].be = mem.null<u8>();
}

// webFormat is a PixelFormat's number in the runtime's table.
fn webFormat(PixelFormat f) : int {
    match f {
        Default => 0, None => 1, Rgba8 => 2, Bgra8 => 3, R8 => 4, Rgba16F => 5, Rgba32F => 6, Depth32F => 7,
        R16F => 8, Rg16F => 9, R32F => 10, Rg32F => 11, Rgba16 => 12, Rgba8Srgb => 13, Bgra8Srgb => 14,
        Depth16 => 15, Depth24Stencil8 => 16, R32U => 17, Bc1 => 18, Bc3 => 19, Bc5 => 20, Bc7 => 21,
    }
}

fn sysSupports(*DevState s, PixelFormat f, bool target) : bool unsafe { __bi_gpu_supports(i32(webFormat(f)), target ? 1 : 0) != 0 }

// ---------------------------------------------------------------- buffers

fn sysBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    var usage = match o.usage { Vertex => 1, Index => 2, Storage => 4 };
    if o.storage { usage = usage | 4; }
    if o.indirect { usage = usage | 8; }
    let h = int(__bi_gpu_buffer(i32(o.size), i32(usage), mem.cast<u8>(data.data()), i32(data.len())));
    if h == 0 { return GfxError.Failed("WebGPU buffer of {o.size} bytes: {webText()}"); }
    if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
    o.be = beNew(h);
}

// sysUpdate writes through the queue: the passes submitted before it
// read the old contents, the ones after it the new.
fn sysUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    __bi_gpu_buffer_write(i32(beH(o[0].be)), 0, mem.cast<u8>(data.data()), i32(data.len()));
    if data.len() > o[0].size { o[0].size = data.len(); }
}

fn sysImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError {
    GfxError.Unavailable("importBuffer: WebGPU can't use the program's memory in place")
}

fn sysHostImport(*DevState s) : HostImport {
    HostImport { supported: false, why: "WebGPU can't use the program's memory in place", alignment: 0, maxSize: 0 }
}

fn sysStorageLimits(*DevState s) : StorageLimits { StorageLimits { offsetAlignment: 256, maxRange: 134217728 } }

fn sysDropBuffer(*DevState s, *BufferObj o) unsafe { beFree(o[0].be); }

// ---------------------------------------------------------------- images

fn webKind(ImageKind k) : int { match k { D2 => 0, Cube => 1, D2Array => 2 } }

fn sysImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let flags = (o.renderTarget ? 1 : 0) | (o.storage ? 2 : 0);
    let h = int(__bi_gpu_texture(i32(o.width), i32(o.height), i32(webFormat(o.format)), i32(flags), i32(o.mipLevels),
        i32(o.samples), i32(webKind(o.kind)), i32(o.layers)));
    if h == 0 { return GfxError.Failed("WebGPU texture {o.width}x{o.height} {o.format}: {webText()}"); }
    o.be = beNew(h);
    if data.len() > 0 { webWriteLayers(mem.addr(o), data); }
}

fn webWriteLayers(*ImageObj o, Slice<u8> data) unsafe {
    let f = o[0].format;
    __bi_gpu_texture_write(i32(beH(o[0].be)), 0, 0, i32(o[0].width), i32(o[0].height), 0, 0, i32(o[0].layers),
        i32(rowBytes(f, o[0].width)), i32(rowCount(f, o[0].height)), mem.cast<u8>(data.data()), i32(data.len()));
}

fn sysUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe { webWriteLayers(o, data); }

fn sysUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    let f = o[0].format;
    __bi_gpu_texture_write(i32(beH(o[0].be)), i32(r.x), i32(r.y), i32(r.width), i32(r.height), i32(r.level), i32(r.layer), 1,
        i32(rowBytes(f, r.width)), i32(rowCount(f, r.height)), mem.cast<u8>(data.data()), i32(data.len()));
}

fn sysCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    __bi_gpu_copy_texture(i32(beH(a[0].be)), i32(r.x), i32(r.y), i32(r.level), i32(r.layer),
        i32(beH(b[0].be)), i32(t.x), i32(t.y), i32(t.level), i32(t.layer), i32(r.width), i32(r.height));
}

fn sysDropImage(*DevState s, *ImageObj o) unsafe { beFree(o[0].be); }

fn sysGenerateMipmaps(*DevState s, *ImageObj o) unsafe { __bi_gpu_mipmaps(i32(beH(o[0].be))); }

// ---------------------------------------------------------------- readback

// webRegionWords are a readback of an image region: handle, x, y, width,
// height, level, layer, layers, row bytes and rows.
fn webRegionWords(*ImageObj o, ImageRegion r, int layers) : List<u32> unsafe {
    let f = o[0].format;
    [beH(o[0].be), u32(r.x), u32(r.y), u32(r.width), u32(r.height), u32(r.level), u32(r.layer), u32(layers),
        u32(rowBytes(f, r.width)), u32(rowCount(f, r.height))]
}

fn webRead(int kind, view List<u32> w, int n) : List<u8> ! GfxError unsafe {
    var out = List<u8>.withCapacity(n);
    for k in 0..n { ref out.push(0); }
    if n > 0 && __bi_gpu_read(i32(kind), webBytes(w), i32(w.len()), mem.cast<u8>(out.asMutSlice().data())) != 0 {
        return GfxError.Failed("WebGPU readback: {webText()}");
    }
    out
}

fn sysReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    let List<u32> w = [beH(o[0].be), 0, u32(o[0].size)];
    webRead(0, w, o[0].size)
}

fn sysReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    let r = ImageRegion { width: o[0].width, height: o[0].height };
    webRead(1, webRegionWords(o, r, o[0].layers), imageBytes(o[0].format, o[0].width, o[0].height) * o[0].layers)
}

fn sysReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    let w = webRegionWords(o, r, 1);
    rb.be = beNew(int(__bi_gpu_readback(1, webBytes(w), i32(w.len()))));
}

fn sysReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    let List<u32> w = [beH(o[0].be), u32(offset), u32(n)];
    rb.be = beNew(int(__bi_gpu_readback(0, webBytes(w), i32(w.len()))));
}

fn sysFinish(*DevState s) : void ! GfxError unsafe { __bi_gpu_finish(); }

fn sysReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe { __bi_gpu_readback_ready(i32(beH(o[0].be))) != 0 }

fn sysReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    let n = o[0].size;
    var out = List<u8>.withCapacity(n);
    for k in 0..n { ref out.push(0); }
    if n > 0 && __bi_gpu_readback_take(i32(beH(o[0].be)), mem.cast<u8>(out.asMutSlice().data())) != 0 {
        return GfxError.Failed("WebGPU readback: {webText()}");
    }
    out
}

fn sysDropReadback(*DevState s, *ReadbackObj o) unsafe { beFree(o[0].be); }

// ---------------------------------------------------------------- samplers, shaders, pipelines

fn webWrap(Wrap w) : int { match w { Clamp => 0, Repeat => 1, Mirror => 2, Border => 3 } }

fn webCompare(Compare c) : int {
    match c { Never => 0, Less => 1, Equal => 2, LessEqual => 3, Greater => 4, NotEqual => 5, GreaterEqual => 6, Always => 7 }
}

fn sysSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let d = o.desc;
    let lod = d.lodRange();
    let mip = match d.mipFilter { None => 0, Nearest => 1, Linear => 2 };
    let h = __bi_gpu_sampler(d.minF() == Filter.Linear ? 1 : 0, d.magF() == Filter.Linear ? 1 : 0, i32(mip),
        i32(webWrap(d.u())), i32(webWrap(d.v())), i32(webWrap(d.w())), i32(webCompare(d.compare)), i32(d.anisotropy()), lod[0], lod[1]);
    o.be = beNew(int(h));
}

fn sysDropSampler(*DevState s, *SamplerObj o) unsafe { beFree(o[0].be); }

// webStub is why a stage has no WebGPU code: "" when it has some.
fn webStub(view ShaderCode c) : str {
    if c.wgsl == "" { return "{c.name} has no WGSL: build it with this bic for --target web"; }
    if !c.wgsl.contains("bi_error:") { return ""; }
    // the stub's first line says why: "// shader X can't run on WebGPU: why"
    let first = c.wgsl.lines()[0];
    let at = first.find(": ") ?? -1;
    at >= 0 ? "{c.name} can't run on WebGPU: {first.sub(at + 2, first.len())}" : "{c.name} can't run on WebGPU"
}

fn sysShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    let why = webStub(o.code);
    if why != "" { return GfxError.Unavailable(why); }
    let h = __bi_gpu_shader(o.code.wgsl.cstr(), i32(o.code.wgsl.len()));
    o.be = beNew(int(h));
}

fn sysDropShader(*DevState s, *ShaderObj o) unsafe { beFree(o[0].be); }

fn webBlendFactor(BlendFactor f) : u32 {
    match f {
        Zero => 0, One => 1, SrcColor => 2, OneMinusSrcColor => 3, SrcAlpha => 4, OneMinusSrcAlpha => 5, DstColor => 6,
        OneMinusDstColor => 7, DstAlpha => 8, OneMinusDstAlpha => 9, SrcAlphaSaturated => 10, Constant => 11, OneMinusConstant => 12,
    }
}

fn webBlendOp(BlendOp o) : u32 { match o { Add => 0, Subtract => 1, ReverseSubtract => 2, Min => 3, Max => 4 } }

fn fbits(f32 x) : u32 { core.bitcast<u32>(x) }

fn sysPipelineReady(*PipelineObj o) : bool ! GfxError unsafe {
    let r = __bi_gpu_pipeline_ready(i32.wrap(beH(o[0].be)));
    if r < 0 { return GfxError.Failed("WebGPU pipeline ({o[0].desc.vertex.name}, {o[0].desc.fragment.name}): {webText()}"); }
    r != 0
}

fn sysPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let d = o.desc;
    var w = List<u32>();
    if o.compute {
        ref w.push(1);
        ref w.push(beH(s[0].shaders.get(o.vs.id)[0].be));
    } else {
        ref w.push(d.background ? 2 : 0);
        ref w.push(beH(s[0].shaders.get(o.vs.id)[0].be));
        ref w.push(beH(s[0].shaders.get(o.fs.id)[0].be));
        ref w.push(match d.primitive { Triangles => 0, TriangleStrip => 1, Lines => 2, LineStrip => 3, Points => 4 });
        ref w.push(d.indexType == IndexType.U16 ? 0 : 1);
        ref w.push(match d.cull { None => 0, Back => 1, Front => 2 });
        ref w.push(d.frontFace == Winding.Ccw ? 0 : 1);
        ref w.push(u32(webFormat(d.depthFormat)));
        ref w.push(d.depthWrite ? 1 : 0);
        ref w.push(u32(webCompare(d.depthCompare)));
        ref w.push(fbits(d.depthBias));
        ref w.push(fbits(d.depthBiasSlope));
        ref w.push(fbits(d.depthBiasClamp));
        ref w.push(u32(d.samples < 1 ? 1 : d.samples));
        ref w.push(d.alphaToCoverage ? 1 : 0);
        ref w.push(u32(o.ntargets));
        for t in 0..o.ntargets {
            let x = o.targets[t];
            let b = x.state;
            ref w.push(u32(webFormat(x.format)));
            ref w.push(x.blend ? 1 : 0);
            ref w.push(webBlendFactor(b.srcColor));
            ref w.push(webBlendFactor(b.dstColor));
            ref w.push(webBlendOp(b.opColor));
            ref w.push(webBlendFactor(b.srcAlpha));
            ref w.push(webBlendFactor(b.dstAlpha));
            ref w.push(webBlendOp(b.opAlpha));
            ref w.push(u32(x.writeMask));
        }
        let vs = d.vertex;
        ref w.push(u32(int(vs.bufferCount)));
        for i in 0..int(vs.bufferCount) {
            ref w.push(u32(int(vs.buffers[i].stride)));
            ref w.push(vs.buffers[i].instance ? 1 : 0);
        }
        ref w.push(u32(int(vs.attrCount)));
        for i in 0..int(vs.attrCount) {
            let a = vs.attrs[i];
            ref w.push(u32(int(a.location)));
            ref w.push(u32(int(a.buffer)));
            ref w.push(u32(int(a.offset)));
            ref w.push(u32(webVertexFormat(a.format)));
        }
    }
    let h = int(__bi_gpu_pipeline(webBytes(w), i32(w.len())));
    if h == 0 {
        let names = o.compute ? d.vertex.name : "{d.vertex.name}, {d.fragment.name}";
        return GfxError.Failed("WebGPU pipeline ({names}): {webText()}");
    }
    o.be = beNew(h);
}

fn webVertexFormat(ShaderVertexFormat f) : int {
    match f {
        None => 0, Float => 1, Float2 => 2, Float3 => 3, Float4 => 4, Int => 5, Int2 => 6, Int3 => 7, Int4 => 8,
        Uint => 9, Uint2 => 10, Uint3 => 11, Uint4 => 12, Unorm8x4 => 13, Unorm8x2 => 14, Snorm8x2 => 15, Snorm8x4 => 16,
        Uint8x2 => 17, Uint8x4 => 18, Sint8x2 => 19, Sint8x4 => 20, Unorm16x2 => 21, Unorm16x4 => 22, Snorm16x2 => 23,
        Snorm16x4 => 24, Uint16x2 => 25, Uint16x4 => 26, Sint16x2 => 27, Sint16x4 => 28, Half2 => 29, Half4 => 30,
        Unorm1010102 => 31,
    }
}

fn sysDropPipeline(*DevState s, *PipelineObj o) unsafe { beFree(o[0].be); }

// sysComputeFeatures: WGSL has no 8- or 16-bit types, subgroups or
// cooperative matrices here; the device's workgroup limits
fn sysComputeFeatures(*DevState s) : ComputeFeatures? unsafe {
    ComputeFeatures { maxWorkgroupBytes: int(__bi_gpu_limit(0)), maxWorkgroupInvocations: int(__bi_gpu_limit(1)) }
}

fn sysBindings(*DevState s, ref BindingsObj o) : void ! GfxError {}
fn sysDropBindings(*DevState s, *BindingsObj o) {}

// occlusion queries: not yet on the web
fn sysQueryInit(*DevState s) : void ! GfxError { GfxError.Unavailable("occlusion queries are not on the web yet") }
fn sysQueryPoll(*DevState s) {}

// ---------------------------------------------------------------- passes

fn sysBegin(*DevState s, ref PassRec rec) : bool { true }

fn sysEnd(*DevState s, *PassRec rec) unsafe {
    let w = webState(s);
    let desc = rec[0].desc;
    ref w[0].cmds.clear();
    ref w[0].desc.clear();
    let need = passUniformBytes(s, rec) + 256;
    if need > w[0].unifCap {
        if !mem.isNull(w[0].unif) { mem.free(w[0].unif); }
        var cap = w[0].unifCap < 65536 ? 65536 : w[0].unifCap;
        while cap < need { cap *= 2; }
        w[0].unif = mem.alloc<u8>(cap);
        w[0].unifCap = cap;
    }
    ref w[0].desc.push(rec[0].compute ? 1 : 0);
    if !rec[0].compute {
        // the color targets: images, or the window (-1); none for a depth-only pass
        var ncolors = 0;
        if rec[0].colors[0].id != 0 { ncolors = rec[0].ncolors; } else if !depthOnly(desc) { ncolors = 1; }
        ref w[0].desc.push(u32(ncolors));
        for k in 0..ncolors {
            let id = rec[0].colors[k].id;
            if id == 0 {
                ref w[0].desc.push(u32.wrap(-1));
                ref w[0].desc.push(0);
                ref w[0].desc.push(0);
            } else {
                let io = s[0].images.get(id);
                ref w[0].desc.push(beH(io[0].be));
                ref w[0].desc.push(u32(targetLayer(io, desc)));
                ref w[0].desc.push(k == 0 && desc.resolve.id != 0 ? beH(s[0].images.get(desc.resolve.id)[0].be) : 0);
            }
            ref w[0].desc.push(desc.action == LoadAction.Load ? 1 : 0);
            let c = passClear(desc, k);
            ref w[0].desc.push(fbits(c.r));
            ref w[0].desc.push(fbits(c.g));
            ref w[0].desc.push(fbits(c.b));
            ref w[0].desc.push(fbits(c.a));
        }
        // depth: an image, the window's own (-1), or none (0)
        if desc.depth.id != 0 {
            let io = s[0].images.get(desc.depth.id);
            ref w[0].desc.push(beH(io[0].be));
            ref w[0].desc.push(u32(targetLayer(io, desc)));
        } else if rec[0].colors[0].id == 0 && rec[0].depthFormat != PixelFormat.None {
            ref w[0].desc.push(u32.wrap(-1));
            ref w[0].desc.push(0);
        } else {
            ref w[0].desc.push(0);
            ref w[0].desc.push(0);
        }
        ref w[0].desc.push(depthLoad(desc) == LoadAction.Load ? 1 : 0);
        ref w[0].desc.push(fbits(desc.clearDepth));
        ref w[0].desc.push(u32(webFormat(rec[0].depthFormat)));
    }
    var at = 0;
    for k in 0..passStreams(rec) {
        let e = passStream(s, rec, k);
        webReplay(s, w, rec, e, at);
        at += e[0].uniformBytes;
    }
    __bi_gpu_pass(webBytes(w[0].desc), i32(w[0].desc.len()), webBytes(w[0].cmds), i32(w[0].cmds.len()), w[0].unif, i32(at));
}

fn push4(*WebGfx w, u32 a, u32 b, u32 c, u32 d) unsafe {
    ref w[0].cmds.push(a);
    ref w[0].cmds.push(b);
    ref w[0].cmds.push(c);
    ref w[0].cmds.push(d);
}

// webReplay translates one stream of the pass into w's command list, its
// uniform blocks into w's uniform data from at.
fn webReplay(*DevState s, *WebGfx w, *PassRec rec, *EncState e, int ringAt) unsafe {
    let compute = rec[0].compute;
    let tw = rec[0].width;
    let th = rec[0].height;
    var po = mem.null<PipelineObj>();
    var u32 pipeId = 0;
    var bo = mem.null<BindingsObj>();
    var u32 bindId = 0;
    var unifDirty = true;
    var groupsDirty = true;
    var indexDirty = true;
    var [16]int unif;
    var [16]int usz;
    var bx = noBindings();
    var overridden = false;
    var at = ringAt;
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH || op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT {
            let isDispatch = op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT;
            if isDispatch && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if !isDispatch && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            if groupsDirty {
                webGroups(s, w, po, bo);
                groupsDirty = false;
                unifDirty = true;
            }
            if unifDirty {
                checkUniforms(po, mem.cast<int>(mem.addr(usz)));
                webOffsets(w, po, mem.cast<int>(mem.addr(unif)));
                unifDirty = false;
            }
            let indexed = op == OP_DRAW_INDEXED || (op == OP_DRAW_INDIRECT && (words[i] & 256) != 0);
            if indexed && indexDirty {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                let ib = s[0].buffers.get(bo[0].index.id);
                if mem.isNull(ib) { panic("gfx: bindings use a destroyed index buffer"); }
                push4(w, WEB_INDEX, beH(ib[0].be), po[0].desc.indexType == IndexType.U16 ? 0 : 1, u32(bo[0].indexOffset));
                indexDirty = false;
            }
            if op == OP_DRAW {
                ref w[0].cmds.push(WEB_DRAW);
                push4(w, words[i + 2], words[i + 3], words[i + 1], words[i + 4]);
                i += 5;
            } else if op == OP_DRAW_INDEXED {
                ref w[0].cmds.push(WEB_DRAW_INDEXED);
                push4(w, words[i + 1], words[i + 4], words[i + 2], words[i + 3]);
                ref w[0].cmds.push(words[i + 5]);
                i += 6;
            } else if op == OP_DISPATCH {
                push4(w, WEB_DISPATCH, words[i + 1], words[i + 2], words[i + 3]);
                i += 4;
            } else if op == OP_DISPATCH_INDIRECT {
                let ab = argsBuffer(s, mem.offset(words, i));
                ref w[0].cmds.push(WEB_DISPATCH_INDIRECT);
                ref w[0].cmds.push(beH(ab[0].be));
                ref w[0].cmds.push(words[i + 2]);
                i += 3;
            } else {
                let ab = argsBuffer(s, mem.offset(words, i));
                for k in 0..int(words[i + 3]) {
                    ref w[0].cmds.push(indexed ? WEB_DRAW_INDEXED_INDIRECT : WEB_DRAW_INDIRECT);
                    ref w[0].cmds.push(beH(ab[0].be));
                    ref w[0].cmds.push(u32(int(words[i + 2]) + k * int(words[i + 4])));
                }
                i += 5;
            }
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            mem.copy(mem.offset(w[0].unif, at), mem.cast<u8>(mem.offset(words, i + 2)), size);
            if slot < 16 {
                unif[slot] = at;
                usz[slot] = size;
            }
            at += (size + 255) & -256;
            unifDirty = true;
            i += 2 + (size + 3) / 4;
        } else if op == OP_PIPELINE {
            let id = words[i + 1];
            if id != pipeId {
                po = s[0].pipelines.get(id);
                if mem.isNull(po) { panic("gfx: setPipeline with a destroyed pipeline"); }
                if po[0].compute != compute {
                    panic(compute ? "gfx: a render pipeline in a compute pass" : "gfx: a compute pipeline in a render pass");
                }
                if !compute && pipelineFits(po, rec) != "" { panic("gfx: {pipelineFits(po, rec)}"); }
                pipeId = id;
                ref w[0].cmds.push(WEB_PIPELINE);
                ref w[0].cmds.push(beH(po[0].be));
                groupsDirty = true;
                indexDirty = true;
            }
            i += 2;
        } else if op == OP_BINDINGS {
            let id = words[i + 1];
            if id != bindId || overridden {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                overridden = false;
                if !compute { webVertexBuffers(s, w, bo); }
                groupsDirty = true;
                indexDirty = true;
            }
            i += 2;
        } else if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER {
            if !overridden {
                bx = mem.isNull(bo) ? noBindings() : bo[0];
                overridden = true;
            }
            if op == OP_VERTEX_BUFFER { overrideVertex(s, ref bx, mem.offset(words, i)); } else { overrideIndex(s, ref bx, mem.offset(words, i)); }
            bo = mem.addr(bx);
            if op == OP_VERTEX_BUFFER && !compute { webVertexBuffers(s, w, bo); }
            if op == OP_INDEX_BUFFER { indexDirty = true; }
            i += 3;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), tw, th);
                ref w[0].cmds.push(WEB_SCISSOR);
                push4(w, u32(r.x), u32(r.y), u32(r.w), u32(r.h));
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                let r = wordRect(words, i);
                ref w[0].cmds.push(WEB_VIEWPORT);
                push4(w, u32.wrap(r.x), u32.wrap(r.y), u32(r.w), u32(r.h));
            }
            i += 5;
        } else if op == OP_BLEND_CONSTANT {
            if !compute {
                let c = wordColor(words, i);
                ref w[0].cmds.push(WEB_BLEND);
                push4(w, fbits(c[0]), fbits(c[1]), fbits(c[2]), fbits(c[3]));
            }
            i += 5;
        } else if op == OP_SORT_KEY || op == OP_BEGIN_QUERY {
            i += 2;
        } else if op == OP_END_QUERY {
            i += 1;
        } else {
            panic("gfx: corrupt command stream (op {op})");
        }
    }
}

fn webVertexBuffers(*DevState s, *WebGfx w, *BindingsObj bo) unsafe {
    for k in 0..bo[0].nvertex {
        let b = s[0].buffers.get(bo[0].vertex[k].id);
        if mem.isNull(b) { panic("gfx: bindings use a destroyed vertex buffer"); }
        push4(w, WEB_VERTEX, u32(k), beH(b[0].be), u32(bo[0].vertexOffsets[k]));
    }
}

// webOrder is the stage's bindings in binding order: a group's entries,
// and its dynamic offsets, are listed that way.
fn webOrder(view ShaderCode code) : [16]int {
    var [16]int ord;
    let n = int(code.bindingCount);
    for i in 0..n { ord[i] = i; }
    for i in 1..n {
        var j = i;
        while j > 0 && code.bindings[ord[j - 1]].binding > code.bindings[ord[j]].binding {
            let t = ord[j];
            ord[j] = ord[j - 1];
            ord[j - 1] = t;
            j -= 1;
        }
    }
    ord
}

// webGroups lists the bind group of each stage of po (its descriptor
// set) with what bo binds.
fn webGroups(*DevState s, *WebGfx w, *PipelineObj po, *BindingsObj bo) unsafe {
    for stage in 0..po[0].stageCount() {
        let code = po[0].stageCode(stage);
        let n = int(code.bindingCount);
        if n == 0 { continue; }
        let ord = webOrder(code);
        // the storage buffers count in parameter order, not binding order
        var [16]int storeIndex;
        var nstore = 0;
        for i in 0..n {
            let b = code.bindings[i];
            if b.kind == ShaderBindingKind.Storage || b.kind == ShaderBindingKind.StorageReadOnly {
                storeIndex[i] = nstore;
                nstore += 1;
            }
        }
        ref w[0].cmds.push(WEB_GROUP);
        ref w[0].cmds.push(u32(int(code.bindings[0].set)));
        ref w[0].cmds.push(u32(n));
        for j in 0..n {
            let b = code.bindings[ord[j]];
            ref w[0].cmds.push(u32(int(b.binding)));
            if b.kind == ShaderBindingKind.Uniform {
                push4(w, WEB_RES_UNIFORM, 0, 0, u32(max(16, (int(b.size) + 15) & -16)));
            } else if b.kind == ShaderBindingKind.Texture {
                let io = boundImage(s, bo, code, b);
                push4(w, WEB_RES_TEXTURE, beH(io[0].be), 0, 0);
            } else if b.kind == ShaderBindingKind.StorageImage {
                let io = boundStorageImage(s, bo, code, b);
                push4(w, WEB_RES_STORAGE_IMAGE, beH(io[0].be), 0, 0);
            } else if b.kind == ShaderBindingKind.Sampler {
                let k = int(b.slot);
                if mem.isNull(bo) || k >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {k}, and the bindings have no sampler {k}"); }
                let so = s[0].samplers.get(bo[0].samplers[k].id);
                if mem.isNull(so) { panic("gfx: bindings use a destroyed sampler"); }
                push4(w, WEB_RES_SAMPLER, beH(so[0].be), 0, 0);
            } else {
                let x = storeIndex[ord[j]];
                let sb = storageBuffer(s, bo, x, b.kind == ShaderBindingKind.Storage, code.name);
                push4(w, WEB_RES_BUFFER, beH(sb[0].be), u32(bo[0].storageOffsets[x]), u32(bo[0].storageSizes[x]));
            }
        }
    }
}

// webOffsets sets each stage's group at its uniform blocks' offsets.
fn webOffsets(*WebGfx w, *PipelineObj po, *int unif) unsafe {
    for stage in 0..po[0].stageCount() {
        let code = po[0].stageCode(stage);
        let n = int(code.bindingCount);
        if n == 0 { continue; }
        let ord = webOrder(code);
        var nu = 0;
        for i in 0..n {
            if code.bindings[i].kind == ShaderBindingKind.Uniform { nu += 1; }
        }
        ref w[0].cmds.push(WEB_OFFSETS);
        ref w[0].cmds.push(u32(int(code.bindings[0].set)));
        ref w[0].cmds.push(u32(nu));
        for j in 0..n {
            let b = code.bindings[ord[j]];
            if b.kind == ShaderBindingKind.Uniform { ref w[0].cmds.push(u32(unif[int(b.slot)])); }
        }
    }
}

fn sysCommit(*DevState s) unsafe {
    let w = webState(s);
    __bi_gpu_present(w[0].windowed ? 1 : 0, s[0].timing ? 1 : 0);
    if s[0].timing { s[0].gpuMs = __bi_gpu_ms(); }
    core.webTurn();
}

// vkCopyFormat is the byte order of memory a Vulkan device copies its
// frames into (openPixels): B, G, R, A.
fn vkCopyFormat() : PixelFormat { PixelFormat.Bgra8 }
