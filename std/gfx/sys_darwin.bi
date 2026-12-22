// gfx on macOS: Metal, drawing into a CAMetalLayer set on the window's
// content view (or with no window, into images only). Vulkan (MoltenVK)
// can join later through vulkan.bi.
//
// Buffers and the uniform ring are shared-storage MTLBuffers written
// directly (dynamic buffers have a copy per frame in flight); images are
// textures filled with replaceRegion; a pipeline is an
// MTLRenderPipelineState from the stages' MSL, compiled at load, with a
// vertex descriptor whose buffers sit at index 16 + i, plus a depth
// stencil state. Each frame is one command buffer; before a frame slot is
// reused, the command buffer that last used it is waited for.
//
// Compute pipelines are MTLComputePipelineStates, dispatched in a compute
// encoder (serial dispatch: Metal orders the dispatches' writes) with the
// stage's threadgroup size; storage buffers sit in the buffer table at
// their bindings' indices, beside uniforms. Mip levels come from a blit
// encoder's generateMipmapsForTexture:, MSAA targets are resolved by the
// pass's store action (StoreAndMultisampleResolve), and Options.timing
// reads the command buffers' GPUStartTime and GPUEndTime. A pass with
// enough draws over several streams is encoded in a parallel render
// command encoder, a subordinate encoder per stream on the parallel for
// pool.
//
// Pipelines are kept between runs in an MTLBinaryArchive (macOS 11 and
// later) in the shader cache, BISMUTH_SHADER_CACHE or
// ~/Library/Caches/bismuth/shader-cache: a pipeline is made from the
// archive when it is there (MTLPipelineOptionFailOnBinaryArchiveMiss),
// else made and added, and the archive is written at close. MSL with no
// precompiled library is still compiled at load (newLibraryWithSource;
// Metal keeps its own cache of those compiles).
//
// Untested: written and compiled, but not yet run on a Mac (#26).

import std.interop.objc;
import std.interop.dl;
import std.io.fs;
import std.os;

const VK_LIB = "libvulkan.1.dylib";
const VK_SURFACE_EXT = "VK_EXT_metal_surface";
const MTL_FRAMES = 2;
const MTL_PARALLEL_DRAWS = 1024;

@cname("rename") extern c fn crename(*u8 from, *u8 to) : i32;
@cname("getpagesize") extern c fn cGetpagesize() : i32;

struct CGSize { f64 w; f64 h; }
struct MTLClearColor { f64 r; f64 g; f64 b; f64 a; }
struct MTLViewport { f64 x; f64 y; f64 w; f64 h; f64 znear; f64 zfar; }
struct MTLScissorRect { u64 x; u64 y; u64 w; u64 h; }
struct MTLOrigin { u64 x; u64 y; u64 z; }
struct MTLSize { u64 w; u64 h; u64 d; }
struct MTLRegion { MTLOrigin origin; MTLSize size; }

// selectors used per draw, looked up once
struct MtlSel {
    *u8 setPipeline;
    *u8 setDepth;
    *u8 setCull;
    *u8 setWinding;
    *u8 setVertexBuffer;
    *u8 setFragmentBuffer;
    *u8 setVertexOffset;
    *u8 setFragmentOffset;
    *u8 setVertexTexture;
    *u8 setFragmentTexture;
    *u8 setVertexSampler;
    *u8 setFragmentSampler;
    *u8 setViewport;
    *u8 setScissor;
    *u8 draw;
    *u8 drawIndexed;
    *u8 setComputePipeline;
    *u8 setComputeBuffer;
    *u8 setComputeTexture;
    *u8 setComputeSampler;
    *u8 dispatch;
}

struct MtlMem {
    *u8 buf;
    *u8 map;
    int size;
}

struct MtlDoomed {
    int kind;      // 1 release an object, 2 free a block
    *u8 p;
}

struct Mtl {
    *u8 device;
    *u8 queue;
    *u8 layer;
    *u8 pool;           // the frame's autorelease pool
    *u8 drawable;
    *u8 cmd;            // the frame's command buffer, retained
    [2]*u8 last;        // each slot's last command buffer, retained
    int slot;
    bool open;
    *u8 depthTex;       // the window's depth buffer, with Options.depth
    *u8 msaaTex;        // the window's multisampled target, with Options.samples > 1
    f64 gpuMs;
    *u8 archive;        // the pipeline cache, or null
    str archivePath;
    bool archiveDirty;  // pipelines were added: write it at close
    MtlMem ring;
    int ringRegion;
    int ringUsed;
    [2]List<MtlDoomed> doomed;
    MtlSel sel;
    [2]MtlMem occBuf;      // occlusion queries: a visibility result buffer per frame in flight, made with the first Query
    [2]QueryUses occ;      // each frame slot's begins, at 8 bytes each
    *DevState ds;          // the device, for harvesting query results
}

struct MtlBuf {
    [2]MtlMem copies;
    int active;
}

struct MtlPipe {
    *u8 state;          // a render or compute pipeline state
    *u8 depth;
    MTLSize group;      // a compute stage's threadgroup size
    u64 primitive;
    u64 indexType;
    u64 cull;
    u64 winding;
    f32 depthBias;      // setDepthBias:slopeScale:clamp:
    f32 depthBiasSlope;
    f32 depthBiasClamp;
}

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError { GfxError.Unavailable("Vulkan on macOS (MoltenVK) is not wired up yet") }

fn mtlState(*DevState s) : *Mtl unsafe { mem.cast<Mtl>(s[0].be) }

fn sysOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match s[0].backend {
        Auto => { s[0].backend = Backend.Metal; },
        Metal => {},
        _ => { return GfxError.Unavailable("{s[0].backend} is not available on macOS; use Metal"); },
    }
    if !s[0].headless && n.kind != window.NATIVE_COCOA { return GfxError.Unavailable("Metal needs a Cocoa window"); }
    if !objc.load() { return GfxError.Unavailable("no Objective-C runtime"); }
    let metal = objc.framework("Metal");
    if metal == null { return GfxError.Unavailable("Metal.framework is not there"); }
    if objc.framework("QuartzCore") == null { return GfxError.Unavailable("QuartzCore.framework is not there"); }
    let createp = metal.sym("MTLCreateSystemDefaultDevice");
    if mem.isNull(createp) { return GfxError.Unavailable("Metal has no MTLCreateSystemDefaultDevice"); }
    let device = core.bitcast<extern c fn() : *u8>(createp)();
    if mem.isNull(device) { return GfxError.Unavailable("no Metal device"); }
    if s[0].samples > 1 && objc.send<extern c fn(*u8, *u8, u64) : i8>()(device, objc.sel("supportsTextureSampleCount:"), u64(s[0].samples)) == 0 {
        objc.call(device, "release");
        return GfxError.Invalid("this Metal device has no {s[0].samples}-sample textures (Options.samples)");
    }
    let pool = objc.poolPush();
    let m = mem.cast<Mtl>(calloc(1, sizeof(Mtl)));
    mem.write(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), 0, List<MtlDoomed>());
    mem.write(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), 1, List<MtlDoomed>());
    m[0].ds = s;
    m[0].device = device;
    m[0].queue = objc.call(device, "newCommandQueue");
    s[0].adapter = objc.toStr(objc.call(device, "name"));
    m[0].sel = MtlSel {
        setPipeline: objc.sel("setRenderPipelineState:"),
        setDepth: objc.sel("setDepthStencilState:"),
        setCull: objc.sel("setCullMode:"),
        setWinding: objc.sel("setFrontFacingWinding:"),
        setVertexBuffer: objc.sel("setVertexBuffer:offset:atIndex:"),
        setFragmentBuffer: objc.sel("setFragmentBuffer:offset:atIndex:"),
        setVertexOffset: objc.sel("setVertexBufferOffset:atIndex:"),
        setFragmentOffset: objc.sel("setFragmentBufferOffset:atIndex:"),
        setVertexTexture: objc.sel("setVertexTexture:atIndex:"),
        setFragmentTexture: objc.sel("setFragmentTexture:atIndex:"),
        setVertexSampler: objc.sel("setVertexSamplerState:atIndex:"),
        setFragmentSampler: objc.sel("setFragmentSamplerState:atIndex:"),
        setViewport: objc.sel("setViewport:"),
        setScissor: objc.sel("setScissorRect:"),
        draw: objc.sel("drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:"),
        drawIndexed: objc.sel("drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:"),
        setComputePipeline: objc.sel("setComputePipelineState:"),
        setComputeBuffer: objc.sel("setBuffer:offset:atIndex:"),
        setComputeTexture: objc.sel("setTexture:atIndex:"),
        setComputeSampler: objc.sel("setSamplerState:atIndex:"),
        dispatch: objc.sel("dispatchThreadgroups:threadsPerThreadgroup:"),
    };
    m[0].gpuMs = -1.0;
    s[0].be = mem.cast<u8>(m);
    mem.write(mem.addr(m[0].archivePath), 0, "");
    mtlOpenArchive(s, m);
    if s[0].headless {
        s[0].swapFormat = PixelFormat.Rgba8;
    } else {
        s[0].swapFormat = PixelFormat.Bgra8;
        let layer = objc.call(objc.cls("CAMetalLayer"), "layer");
        objc.call(layer, "retain");
        objc.msg1(layer, objc.sel("setDevice:"), device);
        objc.msgU(layer, objc.sel("setPixelFormat:"), 80);            // MTLPixelFormatBGRA8Unorm
        objc.msgB(layer, objc.sel("setFramebufferOnly:"), true);
        objc.msgB(layer, objc.sel("setDisplaySyncEnabled:"), s[0].vsync);
        let k = objc.msgRetF(n.display, objc.sel("backingScaleFactor"));
        objc.send<extern c fn(*u8, *u8, f64)>()(layer, objc.sel("setContentsScale:"), k);
        m[0].layer = layer;
        mtlSize(s, m);
        objc.msgB(n.window, objc.sel("setWantsLayer:"), true);
        objc.msg1(n.window, objc.sel("setLayer:"), layer);
    }
    objc.poolPop(pool);
    match mtlGrowRing(m, 1 << 20) {
        Ok => {},
        Err(e) => {
            sysClose(s);
            s[0].be = mem.null<u8>();
            return e;
        },
    }
}

// mtlCacheDir is where pipelines are kept between runs:
// BISMUTH_SHADER_CACHE, else ~/Library/Caches/bismuth/shader-cache; ""
// when there is nowhere, or BISMUTH_SHADER_CACHE=off.
fn mtlCacheDir() : str {
    let env = os.env("BISMUTH_SHADER_CACHE") ?? "";
    if env == "off" { return ""; }
    if env != "" {
        if !fs.exists(env) { mtlTryMakeDir(env); }
        return fs.exists(env) ? env : "";
    }
    let home = os.env("HOME") ?? "";
    if home == "" { return ""; }
    var dir = "{home}/Library/Caches";
    for part in ["bismuth", "shader-cache"] {
        dir = "{dir}/{part}";
        if !fs.exists(dir) { mtlTryMakeDir(dir); }
    }
    fs.exists(dir) ? dir : ""
}

fn mtlTryMakeDir(str d) { match fs.makeDir(d) { Ok(_) => {}, Err(_) => {} } }

// mtlOpenArchive opens the device's pipeline archive, or starts an empty
// one where there is none (or it is from another OS version).
fn mtlOpenArchive(*DevState s, *Mtl m) unsafe {
    let respond = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    if respond(m[0].device, objc.sel("respondsToSelector:"), objc.sel("newBinaryArchiveWithDescriptor:error:")) == 0 { return; }
    let dir = mtlCacheDir();
    if dir == "" { return; }
    // one archive per GPU: FNV-1a of its name
    var u64 h = 14695981039346656037;
    let name = s[0].adapter;
    for i in 0..name.len() {
        h ^= u64(name.byteAt(i));
        h *= 1099511628211;
    }
    let path = "{dir}/metal-{h:hex}.binarchive";
    let make = objc.send<extern c fn(*u8, *u8, *u8, **u8) : *u8>();
    let sel = objc.sel("newBinaryArchiveWithDescriptor:error:");
    let ad = objc.call(objc.call(objc.cls("MTLBinaryArchiveDescriptor"), "alloc"), "init");
    defer objc.call(ad, "release");
    var err = mem.null<u8>();
    var archive = mem.null<u8>();
    if fs.exists(path) {
        objc.msg1(ad, objc.sel("setUrl:"), objc.msg1(objc.cls("NSURL"), objc.sel("fileURLWithPath:"), objc.nsString(path)));
        archive = make(m[0].device, sel, ad, mem.addr(err));
        if mem.isNull(archive) { objc.msg1(ad, objc.sel("setUrl:"), mem.null<u8>()); }
    }
    if mem.isNull(archive) { archive = make(m[0].device, sel, ad, mem.addr(err)); }
    m[0].archive = archive;
    m[0].archivePath = path;
}

// mtlSaveArchive writes the archive back when pipelines were added: to a
// file of this process's, then renamed over the old one, so that another
// process (or a crash) never sees half a file.
fn mtlSaveArchive(*Mtl m) unsafe {
    if mem.isNull(m[0].archive) || !m[0].archiveDirty { return; }
    let pool = objc.poolPush();
    let tmp = "{m[0].archivePath}.{os.pid()}.tmp";
    let url = objc.msg1(objc.cls("NSURL"), objc.sel("fileURLWithPath:"), objc.nsString(tmp));
    var err = mem.null<u8>();
    let ok = objc.send<extern c fn(*u8, *u8, *u8, **u8) : i8>()(m[0].archive, objc.sel("serializeToURL:error:"), url, mem.addr(err));
    if ok != 0 { crename(tmp.cstr(), m[0].archivePath.cstr()); }
    objc.poolPop(pool);
    m[0].archiveDirty = false;
}

// mtlArchived makes a pipeline state from a descriptor, from the archive
// when it holds it, else compiled and added to it. make is
// newRenderPipelineStateWithDescriptor:options:reflection:error: or the
// compute one, add is addRender/ComputePipelineFunctionsWithDescriptor:error:.
fn mtlArchived(*Mtl m, *u8 desc, str make, str add, **u8 err) : *u8 unsafe {
    let create = objc.send<extern c fn(*u8, *u8, *u8, u64, *u8, **u8) : *u8>();
    let makeSel = objc.sel(make);
    if mem.isNull(m[0].archive) { return create(m[0].device, makeSel, desc, 0, mem.null<u8>(), err); }
    objc.msg1(desc, objc.sel("setBinaryArchives:"), objc.msg1(objc.cls("NSArray"), objc.sel("arrayWithObject:"), m[0].archive));
    // MTLPipelineOptionFailOnBinaryArchiveMiss
    var miss = mem.null<u8>();
    let hit = create(m[0].device, makeSel, desc, 4, mem.null<u8>(), mem.addr(miss));
    if !mem.isNull(hit) { return hit; }
    let state = create(m[0].device, makeSel, desc, 0, mem.null<u8>(), err);
    if !mem.isNull(state) {
        var aerr = mem.null<u8>();
        if objc.send<extern c fn(*u8, *u8, *u8, **u8) : i8>()(m[0].archive, objc.sel(add), desc, mem.addr(aerr)) != 0 { m[0].archiveDirty = true; }
    }
    state
}

fn mtlSize(*DevState s, *Mtl m) unsafe {
    let size = CGSize { w: f64(s[0].width), h: f64(s[0].height) };
    objc.send<extern c fn(*u8, *u8, CGSize)>()(m[0].layer, objc.sel("setDrawableSize:"), size);
    s[0].resized = false;
    if s[0].depth {
        mtlDoomObj(m, m[0].depthTex);
        m[0].depthTex = mtlTexture(m, s[0].width, s[0].height, PixelFormat.Depth32F, true, 1, s[0].samples).or(mem.null<u8>());
    }
    if s[0].samples > 1 {
        mtlDoomObj(m, m[0].msaaTex);
        m[0].msaaTex = mtlTexture(m, s[0].width, s[0].height, PixelFormat.Bgra8, true, 1, s[0].samples).or(mem.null<u8>());
    }
}

// mtlDoomList is where an object destroyed now waits: the open frame's
// slot, else the last submitted one's (as in vulkan.bi)
fn mtlDoomList(*Mtl m) : *List<MtlDoomed> unsafe {
    let f = m[0].open ? m[0].slot : (m[0].slot + MTL_FRAMES - 1) % MTL_FRAMES;
    mem.offset(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), f)
}

fn mtlDoomObj(*Mtl m, *u8 obj) unsafe {
    if mem.isNull(obj) { return; }
    ref mtlDoomList(m)[0].push(MtlDoomed { kind: 1, p: obj });
}

fn mtlDoomFree(*Mtl m, *u8 p) unsafe {
    ref mtlDoomList(m)[0].push(MtlDoomed { kind: 2, p: p });
}

fn mtlKillSlot(*Mtl m, int f) unsafe {
    let l = mem.offset(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), f);
    for x in l[0] {
        if x.kind == 1 { objc.call(x.p, "release"); } else { free(x.p); }
    }
    ref l[0].clear();
}

// mtlFrame starts the frame's command buffer, after the slot's last one.
fn mtlFrame(*Mtl m) unsafe {
    if m[0].open { return; }
    let f = m[0].slot;
    if !mem.isNull(m[0].last[f]) {
        let last = m[0].last[f];
        objc.call(last, "waitUntilCompleted");
        mtlHarvestQueries(m, f);
        let t0 = objc.msgRetF(last, objc.sel("GPUStartTime"));
        let t1 = objc.msgRetF(last, objc.sel("GPUEndTime"));
        if t1 >= t0 && t0 > 0.0 { m[0].gpuMs = (t1 - t0) * 1000.0; }
        objc.call(last, "release");
        m[0].last[f] = mem.null<u8>();
    }
    mtlKillSlot(m, f);
    m[0].ringUsed = 0;
    m[0].pool = objc.poolPush();
    m[0].cmd = objc.call(objc.call(m[0].queue, "commandBuffer"), "retain");
    m[0].open = true;
}

fn mtlOcc(*Mtl m, int f) : *QueryUses unsafe { mem.offset(mem.cast<QueryUses>(mem.addr(m[0].occ)), f) }

// mtlQueryInit makes the visibility result buffers, zeroed, the first
// time a Query is made.
fn mtlQueryInit(*DevState s) : void ! GfxError unsafe {
    let m = mtlState(s);
    if !mem.isNull(m[0].occBuf[0].buf) { return; }
    for f in 0..MTL_FRAMES {
        let b = mtlBuffer(m, MAX_QUERY_BEGINS * 8, noBytes(), true)?;
        mem.zero(b.map, MAX_QUERY_BEGINS * 8);
        m[0].occBuf[f] = b;
    }
}

// mtlHarvestQueries reads the visibility results of the queries frame
// slot f began, once its command buffer has completed, into their
// results, and zeroes them for the slot's next frame.
fn mtlHarvestQueries(*Mtl m, int f) unsafe {
    let qu = mtlOcc(m, f);
    let n = qu[0].n;
    if n == 0 { return; }
    let data = mem.cast<i64>(m[0].occBuf[f].map);
    queryHarvest(m[0].ds, qu, data);
    mem.zero(m[0].occBuf[f].map, n * 8);
}

// mtlQueryPoll harvests the slots whose command buffers have completed,
// without waiting, the older first.
fn mtlQueryPoll(*DevState s) unsafe {
    let m = mtlState(s);
    if mem.isNull(m[0].occBuf[0].buf) { return; }
    for k in 0..MTL_FRAMES {
        let f = (m[0].slot + k) % MTL_FRAMES;
        // a slot recording now has harvested what it committed before
        if m[0].open && f == m[0].slot { continue; }
        if mtlOcc(m, f)[0].n > 0 && !mem.isNull(m[0].last[f]) && mtlStatus(m[0].last[f]) >= 4 { mtlHarvestQueries(m, f); }
    }
}

fn sysQueryInit(*DevState s) : void ! GfxError { mtlQueryInit(s) }
fn sysQueryPoll(*DevState s) { mtlQueryPoll(s) }

// mtlBuffer makes a shared-storage buffer: write-combined, as the CPU
// only writes it, unless cached (storage buffers, which readBuffer reads).
fn mtlBuffer(*Mtl m, int size, Slice<u8> data, bool cached = false) : MtlMem ! GfxError unsafe {
    let opts = u64(cached ? 0 : 1);
    var buf = mem.null<u8>();
    if data.len() > 0 {
        buf = objc.send<extern c fn(*u8, *u8, *u8, u64, u64) : *u8>()(m[0].device, objc.sel("newBufferWithBytes:length:options:"), data.data(), u64(data.len()), opts);
    } else {
        buf = objc.send<extern c fn(*u8, *u8, u64, u64) : *u8>()(m[0].device, objc.sel("newBufferWithLength:options:"), u64(size), opts);
    }
    if mem.isNull(buf) { return GfxError.Failed("newBuffer of {size} bytes failed"); }
    MtlMem { buf: buf, map: objc.call(buf, "contents"), size: size }
}

fn mtlGrowRing(*Mtl m, int size) : void ! GfxError unsafe {
    var region = m[0].ringRegion * 2;
    if region < size { region = size; }
    let nb = mtlBuffer(m, region * MTL_FRAMES, noBytes())?;
    mtlDoomObj(m, m[0].ring.buf);
    m[0].ring = nb;
    m[0].ringRegion = region;
}

fn mtlFormat(PixelFormat f) : u64 {
    match f {
        Rgba8 => 70, Bgra8 => 80, R8 => 10, Rgba16F => 115, Rgba32F => 125, Depth32F => 252,
        R16F => 25, Rg16F => 65, R32F => 55, Rg32F => 105, Rgba16 => 110, Rgba8Srgb => 71, Bgra8Srgb => 81,
        Depth16 => 250, Depth24Stencil8 => 255, R32U => 53, Bc1 => 130, Bc3 => 134, Bc5 => 142, Bc7 => 152,
        _ => 0,
    }
}

// mtlAsks sends a BOOL-returning selector, false where the object lacks it.
fn mtlAsks(*u8 obj, str sel) : bool unsafe {
    let s = objc.sel(sel);
    if objc.send<extern c fn(*u8, *u8, *u8) : i8>()(obj, objc.sel("respondsToSelector:"), s) == 0 { return false; }
    objc.send<extern c fn(*u8, *u8) : i8>()(obj, s) != 0
}

// sysSupports: Metal has every format but Depth24Stencil8 (Intel and AMD
// Macs only) and the BC formats (macOS 11 and later on Apple GPUs).
fn sysSupports(*DevState s, PixelFormat f, bool target) : bool unsafe {
    let m = mtlState(s);
    if f == PixelFormat.Depth24Stencil8 { return mtlAsks(m[0].device, "isDepth24Stencil8PixelFormatSupported"); }
    if isCompressed(f) {
        let bc = objc.sel("supportsBCTextureCompression");
        if objc.send<extern c fn(*u8, *u8, *u8) : i8>()(m[0].device, objc.sel("respondsToSelector:"), bc) == 0 { return true; }   // before macOS 11: Intel and AMD, which have them
        return mtlAsks(m[0].device, "supportsBCTextureCompression");
    }
    true
}

fn mtlVertexFormat(ShaderVertexFormat f) : u64 {
    match f {
        Float => 28, Float2 => 29, Float3 => 30, Float4 => 31, Int => 32, Int2 => 33, Int3 => 34, Int4 => 35,
        Uint => 36, Uint2 => 37, Uint3 => 38, Uint4 => 39, Unorm8x4 => 9, None => 0,
        Unorm8x2 => 7, Snorm8x2 => 10, Snorm8x4 => 12, Uint8x2 => 1, Uint8x4 => 3, Sint8x2 => 4, Sint8x4 => 6,
        Unorm16x2 => 19, Unorm16x4 => 21, Snorm16x2 => 22, Snorm16x4 => 24, Uint16x2 => 13, Uint16x4 => 15, Sint16x2 => 16, Sint16x4 => 18,
        Half2 => 25, Half4 => 27, Unorm1010102 => 41,
    }
}

fn mtlTexture(*Mtl m, int w, int h, PixelFormat f, bool target, int mips, int samples, ImageKind kind = ImageKind.D2, int layers = 1, bool storage = false) : *u8 ! GfxError unsafe {
    let td = objc.send<extern c fn(*u8, *u8, u64, u64, u64, i8) : *u8>()(objc.cls("MTLTextureDescriptor"),
        objc.sel("texture2DDescriptorWithPixelFormat:width:height:mipmapped:"), mtlFormat(f), u64(w), u64(h), 0);
    var usage = u64(1);                      // ShaderRead
    if target { usage = usage | 4; }         // RenderTarget
    if storage { usage = usage | 2; }        // ShaderWrite
    if storage && f == PixelFormat.R32U { usage = usage | 32; }      // ShaderAtomic (macOS 14), for atomic_fetch_add
    if samples > 1 {
        let ok = objc.send<extern c fn(*u8, *u8, u64) : i8>()(m[0].device, objc.sel("supportsTextureSampleCount:"), u64(samples));
        if ok == 0 { return GfxError.Invalid("this Metal device has no {samples}-sample textures"); }
        usage = 4;
        objc.msgU(td, objc.sel("setTextureType:"), 4);         // MTLTextureType2DMultisample
        objc.msgU(td, objc.sel("setSampleCount:"), u64(samples));
    }
    if kind == ImageKind.Cube { objc.msgU(td, objc.sel("setTextureType:"), 5); }        // MTLTextureTypeCube
    if kind == ImageKind.D2Array {
        objc.msgU(td, objc.sel("setTextureType:"), 3);                                   // MTLTextureType2DArray
        objc.msgU(td, objc.sel("setArrayLength:"), u64(layers));
    }
    if mips > 1 { objc.msgU(td, objc.sel("setMipmapLevelCount:"), u64(mips)); }
    objc.msgU(td, objc.sel("setUsage:"), usage);
    if isDepth(f) || samples > 1 { objc.msgU(td, objc.sel("setStorageMode:"), 2); }      // Private
    let tex = objc.msg1(m[0].device, objc.sel("newTextureWithDescriptor:"), td);
    if mem.isNull(tex) { return GfxError.Failed("newTextureWithDescriptor ({w}x{h} {f}, {mips} levels, {samples} samples) failed"); }
    tex
}

// mtlReplace writes data into level 0 of each of the texture's layers
// (cube faces), one after another.
fn mtlReplace(*u8 tex, int w, int h, PixelFormat f, int layers, Slice<u8> data) unsafe {
    let region = MTLRegion { origin: MTLOrigin { x: 0, y: 0, z: 0 }, size: MTLSize { w: u64(w), h: u64(h), d: 1 } };
    let size = imageBytes(f, w, h);
    for k in 0..layers {
        objc.send<extern c fn(*u8, *u8, MTLRegion, u64, u64, *u8, u64, u64)>()(tex,
            objc.sel("replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:"),
            region, 0, u64(k), mem.offset(data.data(), k * size), u64(rowBytes(f, w)), u64(size));
    }
}

// ---------------------------------------------------------------- objects

fn sysBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    let m = mtlState(s);
    let b = mem.cast<MtlBuf>(calloc(1, sizeof(MtlBuf)));
    let copies = o.dynamic ? 2 : 1;
    for i in 0..copies {
        // made at its full size, data first, the rest zeroed
        match mtlBuffer(m, o.size, noBytes(), isStorage(o)) {
            Ok(x) => { b[0].copies[i] = x; },
            Err(e) => {
                if i == 1 { objc.call(b[0].copies[0].buf, "release"); }
                free(mem.cast<u8>(b));
                return e;
            },
        }
        let p = b[0].copies[i].map;
        if i == 0 { mem.copy(p, data.data(), data.len()); }
        var k = i == 0 ? data.len() : 0;
        while k < o.size {
            p[k] = 0;
            k += 1;
        }
    }
    if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
    o.be = mem.cast<u8>(b);
}

fn sysUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    let m = mtlState(s);
    mtlFrame(m);
    let b = mem.cast<MtlBuf>(o[0].be);
    let next = 1 - b[0].active;
    if data.len() > b[0].copies[next].size {
        var size = b[0].copies[next].size * 2;
        while size < data.len() { size *= 2; }
        mtlDoomObj(m, b[0].copies[next].buf);
        b[0].copies[next] = mtlBuffer(m, size, noBytes(), isStorage(o[0])).expect("gfx: growing a Metal buffer");
        if size > o[0].size { o[0].size = size; }
    }
    mem.copy(b[0].copies[next].map, data.data(), data.len());
    b[0].active = next;
}

// sysImportBuffer makes a buffer over host memory with
// newBufferWithBytesNoCopy (page-aligned start and length), which the GPU
// reads in place.
fn sysImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError unsafe {
    let m = mtlState(s);
    let buf = objc.send<extern c fn(*u8, *u8, *u8, u64, u64, *u8) : *u8>()(m[0].device,
        objc.sel("newBufferWithBytesNoCopy:length:options:deallocator:"), mem.cast<u8>(host.data()), u64(host.len()), 0, mem.null<u8>());
    if mem.isNull(buf) { return GfxError.Failed("importBuffer: newBufferWithBytesNoCopy of {host.len()} bytes failed"); }
    let b = mem.cast<MtlBuf>(calloc(1, sizeof(MtlBuf)));
    b[0].copies[0] = MtlMem { buf: buf, map: mem.cast<u8>(host.data()), size: host.len() };
    o.be = mem.cast<u8>(b);
}

fn sysHostImport(*DevState s) : HostImport unsafe {
    let m = mtlState(s);
    let most = objc.send<extern c fn(*u8, *u8) : u64>()(m[0].device, objc.sel("maxBufferLength"));
    HostImport { supported: true, why: "", alignment: int(cGetpagesize()), maxSize: int(most) }
}

fn sysStorageLimits(*DevState s) : StorageLimits { StorageLimits { offsetAlignment: 16, maxRange: 0 } }

fn sysDropBuffer(*DevState s, *BufferObj o) unsafe {
    let m = mtlState(s);
    let b = mem.cast<MtlBuf>(o[0].be);
    if o[0].imported && mem.isNull(m[0].drawable) {
        // the program unmaps the memory once destroyBuffer returns
        mtlFinish(m);
        objc.call(b[0].copies[0].buf, "release");
        free(o[0].be);
        return;
    }
    mtlDoomObj(m, b[0].copies[0].buf);
    mtlDoomObj(m, b[0].copies[1].buf);
    mtlDoomFree(m, o[0].be);
}

fn sysImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let m = mtlState(s);
    let tex = mtlTexture(m, o.width, o.height, o.format, o.renderTarget, o.mipLevels, o.samples, o.kind, o.layers, o.storage)?;
    if data.len() > 0 { mtlReplace(tex, o.width, o.height, o.format, o.layers, data); }
    o.be = tex;
}

fn sysUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    // replaceRegion is immediate: wait for the frames that may sample it
    let m = mtlState(s);
    for f in 0..MTL_FRAMES {
        if !mem.isNull(m[0].last[f]) { objc.call(m[0].last[f], "waitUntilCompleted"); }
    }
    mtlReplace(o[0].be, o[0].width, o[0].height, o[0].format, o[0].layers, data);
}

fn sysDropImage(*DevState s, *ImageObj o) unsafe { mtlDoomObj(mtlState(s), o[0].be); }

fn sysGenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    let m = mtlState(s);
    mtlFrame(m);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    objc.msg1(blit, objc.sel("generateMipmapsForTexture:"), o[0].be);
    objc.call(blit, "endEncoding");
}

// mtlFinish commits the frame so far and waits for it (reading back).
fn mtlFinish(*Mtl m) unsafe {
    mtlFrame(m);
    let cmd = m[0].cmd;
    objc.call(cmd, "commit");
    objc.call(cmd, "waitUntilCompleted");
    let f = m[0].slot;
    if !mem.isNull(m[0].last[f]) { objc.call(m[0].last[f], "release"); }
    m[0].last[f] = cmd;
    m[0].cmd = mem.null<u8>();
    m[0].open = false;
    objc.poolPop(m[0].pool);
}

fn sysReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    let m = mtlState(s);
    if !mem.isNull(m[0].drawable) { return GfxError.Invalid("readBuffer after a pass into the window: commit() first"); }
    if !o[0].dynamic { mtlFinish(m); }
    let b = mem.cast<MtlBuf>(o[0].be);
    let p = b[0].copies[b[0].active].map;
    var out = List<u8>.withCapacity(o[0].size);
    for k in 0..o[0].size { ref out.push(p[k]); }
    out
}

fn sysReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    let m = mtlState(s);
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    if !mem.isNull(m[0].drawable) { return GfxError.Invalid("readImage after a pass into the window: commit() first"); }
    mtlFrame(m);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    objc.msg1(blit, objc.sel("synchronizeResource:"), o[0].be);
    objc.call(blit, "endEncoding");
    mtlFinish(m);
    let row = rowBytes(o[0].format, o[0].width);
    let size = imageBytes(o[0].format, o[0].width, o[0].height);
    let n = size * o[0].layers;
    let buf = calloc(n, 1);
    defer free(buf);
    let region = MTLRegion { origin: MTLOrigin { x: 0, y: 0, z: 0 }, size: MTLSize { w: u64(o[0].width), h: u64(o[0].height), d: 1 } };
    for k in 0..o[0].layers {
        objc.send<extern c fn(*u8, *u8, *u8, u64, u64, MTLRegion, u64, u64)>()(o[0].be,
            objc.sel("getBytes:bytesPerRow:bytesPerImage:fromRegion:mipmapLevel:slice:"), mem.offset(buf, k * size), u64(row), u64(size), region, 0, u64(k));
    }
    var out = List<u8>.withCapacity(n);
    for i in 0..n { ref out.push(buf[i]); }
    out
}

fn mtlOrigin(ImageRegion r) : MTLOrigin { MTLOrigin { x: u64(r.x), y: u64(r.y), z: 0 } }
fn mtlSizeOf(ImageRegion r) : MTLSize { MTLSize { w: u64(r.width), h: u64(r.height), d: 1 } }

// sysUpdateRegion copies data into the region from a staging buffer in a
// blit encoder, in order with the frame's passes.
fn sysUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    let m = mtlState(s);
    let staging = mtlBuffer(m, data.len(), data).expect("gfx: Metal staging buffer");
    mtlFrame(m);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    let row = rowBytes(o[0].format, r.width);
    objc.send<extern c fn(*u8, *u8, *u8, u64, u64, u64, MTLSize, *u8, u64, u64, MTLOrigin)>()(blit,
        objc.sel("copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:"),
        staging.buf, 0, u64(row), u64(data.len()), mtlSizeOf(r), o[0].be, u64(r.layer), u64(r.level), mtlOrigin(r));
    objc.call(blit, "endEncoding");
    mtlDoomObj(m, staging.buf);
}

fn sysCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    let m = mtlState(s);
    mtlFrame(m);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    objc.send<extern c fn(*u8, *u8, *u8, u64, u64, MTLOrigin, MTLSize, *u8, u64, u64, MTLOrigin)>()(blit,
        objc.sel("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:"),
        a[0].be, u64(r.layer), u64(r.level), mtlOrigin(r), mtlSizeOf(r), b[0].be, u64(t.layer), u64(t.level), mtlOrigin(t));
    objc.call(blit, "endEncoding");
}

// MtlReadback is a readback: a shared buffer a blit copies into, and the
// command buffer (retained) that does it.
struct MtlReadback {
    *u8 buf;
    *u8 cmd;
}

fn mtlNewReadback(*Mtl m, ref ReadbackObj rb, *u8 buf) unsafe {
    let x = mem.cast<MtlReadback>(calloc(1, sizeof(MtlReadback)));
    x[0] = MtlReadback { buf: buf, cmd: objc.call(m[0].cmd, "retain") };
    rb.be = mem.cast<u8>(x);
}

fn sysReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    let m = mtlState(s);
    let buf = mtlBuffer(m, rb.size, noBytes())?;
    mtlFrame(m);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    objc.send<extern c fn(*u8, *u8, *u8, u64, u64, MTLOrigin, MTLSize, *u8, u64, u64, u64)>()(blit,
        objc.sel("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:"),
        o[0].be, u64(r.layer), u64(r.level), mtlOrigin(r), mtlSizeOf(r), buf.buf, 0, u64(rowBytes(o[0].format, r.width)), u64(rb.size));
    objc.call(blit, "endEncoding");
    mtlNewReadback(m, ref rb, buf.buf);
}

fn sysReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    let m = mtlState(s);
    let buf = mtlBuffer(m, n, noBytes())?;
    mtlFrame(m);
    let b = mem.cast<MtlBuf>(o[0].be);
    let blit = objc.call(m[0].cmd, "blitCommandEncoder");
    objc.send<extern c fn(*u8, *u8, *u8, u64, *u8, u64, u64)>()(blit, objc.sel("copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:"),
        b[0].copies[b[0].active].buf, u64(offset), buf.buf, 0, u64(n));
    objc.call(blit, "endEncoding");
    mtlNewReadback(m, ref rb, buf.buf);
}

fn sysFinish(*DevState s) : void ! GfxError unsafe {
    let m = mtlState(s);
    if m[0].open {
        if !mem.isNull(m[0].drawable) { return GfxError.Invalid("reading back after a pass into the window: commit() first"); }
        mtlFinish(m);
    }
    for f in 0..MTL_FRAMES {
        if !mem.isNull(m[0].last[f]) { objc.call(m[0].last[f], "waitUntilCompleted"); }
    }
}

// mtlStatus is a command buffer's MTLCommandBufferStatus: 2 committed,
// 4 completed.
fn mtlStatus(*u8 cmd) : u64 unsafe { objc.send<extern c fn(*u8, *u8) : u64>()(cmd, objc.sel("status")) }

fn sysReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe { mtlStatus(mem.cast<MtlReadback>(o[0].be)[0].cmd) >= 4 }

fn sysReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    let x = mem.cast<MtlReadback>(o[0].be);
    if mtlStatus(x[0].cmd) < 2 { return GfxError.Invalid("takeReadback before the frame that copies it is committed: commit() first"); }
    objc.call(x[0].cmd, "waitUntilCompleted");
    let p = objc.call(x[0].buf, "contents");
    var out = List<u8>.withCapacity(o[0].size);
    for k in 0..o[0].size { ref out.push(p[k]); }
    out
}

fn sysDropReadback(*DevState s, *ReadbackObj o) unsafe {
    let m = mtlState(s);
    let x = mem.cast<MtlReadback>(o[0].be);
    objc.call(x[0].cmd, "release");
    mtlDoomObj(m, x[0].buf);
    free(o[0].be);
}

fn sysSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let m = mtlState(s);
    let sd = objc.call(objc.call(objc.cls("MTLSamplerDescriptor"), "alloc"), "init");
    let d = o.desc;
    objc.msgU(sd, objc.sel("setMinFilter:"), d.minF() == Filter.Linear ? 1 : 0);
    objc.msgU(sd, objc.sel("setMagFilter:"), d.magF() == Filter.Linear ? 1 : 0);
    objc.msgU(sd, objc.sel("setMipFilter:"), match d.mipFilter { None => 0, Nearest => 1, Linear => 2 });     // NotMipmapped, Nearest, Linear
    objc.msgU(sd, objc.sel("setSAddressMode:"), mtlWrap(d.u()));
    objc.msgU(sd, objc.sel("setTAddressMode:"), mtlWrap(d.v()));
    objc.msgU(sd, objc.sel("setRAddressMode:"), mtlWrap(d.w()));
    objc.msgU(sd, objc.sel("setBorderColor:"), match d.border { TransparentBlack => 0, OpaqueBlack => 1, OpaqueWhite => 2 });
    objc.msgU(sd, objc.sel("setMaxAnisotropy:"), u64(d.anisotropy()));
    let lod = d.lodRange();
    let setF = objc.send<extern c fn(*u8, *u8, f32)>();
    setF(sd, objc.sel("setLodMinClamp:"), lod[0]);
    setF(sd, objc.sel("setLodMaxClamp:"), lod[1]);
    // Metal has no LOD bias on a sampler state; shaders would apply it (lodBias is ignored here)
    if o.desc.compare != Compare.Never { objc.msgU(sd, objc.sel("setCompareFunction:"), mtlCompare(o.desc.compare)); }
    let smp = objc.msg1(m[0].device, objc.sel("newSamplerStateWithDescriptor:"), sd);
    objc.call(sd, "release");
    if mem.isNull(smp) { return GfxError.Failed("newSamplerStateWithDescriptor failed"); }
    o.be = smp;
}

fn sysDropSampler(*DevState s, *SamplerObj o) unsafe { mtlDoomObj(mtlState(s), o[0].be); }

fn sysShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    let m = mtlState(s);
    let pool = objc.poolPush();
    defer objc.poolPop(pool);
    var lib = mtlLibraryFromData(m[0].device, o.code);
    if mem.isNull(lib) {
        let src = cz(o.code.msl);
        defer free(src);
        let ns = objc.msg1(objc.cls("NSString"), objc.sel("stringWithUTF8String:"), src);
        var err = mem.null<u8>();
        // a stage with @precise code (its MSL turns contraction off) compiles without fast math
        var opts = mem.null<u8>();
        if o.code.msl.contains("#pragma clang fp contract(off)") {
            opts = objc.call(objc.call(objc.cls("MTLCompileOptions"), "alloc"), "init");
            objc.msgB(opts, objc.sel("setFastMathEnabled:"), false);
        }
        lib = objc.send<extern c fn(*u8, *u8, *u8, *u8, **u8) : *u8>()(m[0].device, objc.sel("newLibraryWithSource:options:error:"),
            ns, opts, mem.addr(err));
        if !mem.isNull(opts) { objc.call(opts, "release"); }
        if mem.isNull(lib) {
            let why = mem.isNull(err) ? "" : objc.toStr(objc.call(err, "localizedDescription"));
            return GfxError.Failed("compiling {o.code.name}'s MSL failed: {why}");
        }
        s[0].sourceCompiles += 1;
    }
    let name = cz(o.code.entry);
    defer free(name);
    let fname = objc.msg1(objc.cls("NSString"), objc.sel("stringWithUTF8String:"), name);
    let func = objc.msg1(lib, objc.sel("newFunctionWithName:"), fname);
    objc.call(lib, "release");
    if mem.isNull(func) { return GfxError.Failed("{o.code.name}'s Metal library has no function {o.code.entry}"); }
    o.be = func;
}

type DispatchDataCreate = extern c fn(*u8, u64, *u8, *u8) : *u8;
type DispatchRelease = extern c fn(*u8);

// mtlLibraryFromData loads the stage's precompiled Metal library (bic made
// one where it ran on macOS), or returns null to compile its MSL: there is
// none, BISMUTH_SHADER_BINARIES=0, or this device refuses it (a library
// built for a newer Metal).
fn mtlLibraryFromData(*u8 device, view ShaderCode c) : *u8 unsafe {
    if c.metallib.len() == 0 || (os.env("BISMUTH_SHADER_BINARIES") ?? "") == "0" { return mem.null<u8>(); }
    let sys = dl.open("/usr/lib/libSystem.B.dylib");
    if sys == null { return mem.null<u8>(); }
    let create = sys.sym("dispatch_data_create");
    let rel = sys.sym("dispatch_release");
    if mem.isNull(create) || mem.isNull(rel) { return mem.null<u8>(); }
    // a null destructor (DISPATCH_DATA_DESTRUCTOR_DEFAULT) copies the bytes
    let data = core.bitcast<DispatchDataCreate>(create)(core.strData(c.metallib), u64(c.metallib.len()), mem.null<u8>(), mem.null<u8>());
    if mem.isNull(data) { return mem.null<u8>(); }
    var err = mem.null<u8>();
    let lib = objc.send<extern c fn(*u8, *u8, *u8, **u8) : *u8>()(device, objc.sel("newLibraryWithData:error:"), data, mem.addr(err));
    core.bitcast<DispatchRelease>(rel)(data);
    lib
}

fn sysDropShader(*DevState s, *ShaderObj o) unsafe { mtlDoomObj(mtlState(s), o[0].be); }

fn mtlBlendFactor(BlendFactor f) : u64 {
    match f {
        Zero => 0, One => 1, SrcColor => 2, OneMinusSrcColor => 3, SrcAlpha => 4, OneMinusSrcAlpha => 5, DstColor => 6, OneMinusDstColor => 7,
        DstAlpha => 8, OneMinusDstAlpha => 9, SrcAlphaSaturated => 10, Constant => 11, OneMinusConstant => 12,
    }
}

fn mtlWrap(Wrap w) : u64 { match w { Clamp => 0, Repeat => 2, Mirror => 3, Border => 5 } }

fn mtlCompare(Compare c) : u64 { match c { Never => 0, Less => 1, Equal => 2, LessEqual => 3, Greater => 4, NotEqual => 5, GreaterEqual => 6, Always => 7 } }

fn mtlLoadAction(LoadAction a) : u64 { match a { Clear => 2, Load => 1, DontCare => 0 } }

fn mtlBlendOp(BlendOp o) : u64 { match o { Add => 0, Subtract => 1, ReverseSubtract => 2, Min => 3, Max => 4 } }

// mtlWriteMask is a MTLColorWriteMask: red is bit 3, alpha bit 0.
fn mtlWriteMask(u8 m) : u64 {
    var u64 r = 0;
    if (m & WRITE_RED) != 0 { r = r | 8; }
    if (m & WRITE_GREEN) != 0 { r = r | 4; }
    if (m & WRITE_BLUE) != 0 { r = r | 2; }
    if (m & WRITE_ALPHA) != 0 { r = r | 1; }
    r
}

fn sysPipelineReady(*PipelineObj o) : bool ! GfxError { true }

fn sysPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let m = mtlState(s);
    let d = o.desc;
    let pool = objc.poolPush();
    defer objc.poolPop(pool);
    if o.compute {
        let cd = objc.call(objc.call(objc.cls("MTLComputePipelineDescriptor"), "alloc"), "init");
        defer objc.call(cd, "release");
        objc.msg1(cd, objc.sel("setComputeFunction:"), s[0].shaders.get(o.vs.id)[0].be);
        var err = mem.null<u8>();
        let state = mtlArchived(m, cd, "newComputePipelineStateWithDescriptor:options:reflection:error:",
            "addComputePipelineFunctionsWithDescriptor:error:", mem.addr(err));
        if mem.isNull(state) {
            let why = mem.isNull(err) ? "" : objc.toStr(objc.call(err, "localizedDescription"));
            return GfxError.Failed("newComputePipelineState ({d.vertex.name}) failed: {why}");
        }
        let p = mem.cast<MtlPipe>(calloc(1, sizeof(MtlPipe)));
        p[0].state = state;
        p[0].group = MTLSize { w: u64(int(d.vertex.groupX)), h: u64(int(d.vertex.groupY)), d: u64(int(d.vertex.groupZ)) };
        o.be = mem.cast<u8>(p);
        return;
    }
    let pd = objc.call(objc.call(objc.cls("MTLRenderPipelineDescriptor"), "alloc"), "init");
    defer objc.call(pd, "release");
    objc.msg1(pd, objc.sel("setVertexFunction:"), s[0].shaders.get(o.vs.id)[0].be);
    objc.msg1(pd, objc.sel("setFragmentFunction:"), s[0].shaders.get(o.fs.id)[0].be);
    for t in 0..o.ntargets {
        let x = o.targets[t];
        let ca = objc.msgU(objc.call(pd, "colorAttachments"), objc.sel("objectAtIndexedSubscript:"), u64(t));
        objc.msgU(ca, objc.sel("setPixelFormat:"), mtlFormat(x.format));
        objc.msgU(ca, objc.sel("setWriteMask:"), mtlWriteMask(x.writeMask));
        if x.blend {
            let b = x.state;
            objc.msgB(ca, objc.sel("setBlendingEnabled:"), true);
            objc.msgU(ca, objc.sel("setSourceRGBBlendFactor:"), mtlBlendFactor(b.srcColor));
            objc.msgU(ca, objc.sel("setDestinationRGBBlendFactor:"), mtlBlendFactor(b.dstColor));
            objc.msgU(ca, objc.sel("setRgbBlendOperation:"), mtlBlendOp(b.opColor));
            objc.msgU(ca, objc.sel("setSourceAlphaBlendFactor:"), mtlBlendFactor(b.srcAlpha));
            objc.msgU(ca, objc.sel("setDestinationAlphaBlendFactor:"), mtlBlendFactor(b.dstAlpha));
            objc.msgU(ca, objc.sel("setAlphaBlendOperation:"), mtlBlendOp(b.opAlpha));
        }
    }
    if d.alphaToCoverage { objc.msgB(pd, objc.sel("setAlphaToCoverageEnabled:"), true); }
    if d.depthFormat != PixelFormat.None { objc.msgU(pd, objc.sel("setDepthAttachmentPixelFormat:"), mtlFormat(d.depthFormat)); }
    objc.msgU(pd, objc.sel("setRasterSampleCount:"), u64(d.samples));
    let vd = objc.call(objc.cls("MTLVertexDescriptor"), "vertexDescriptor");
    let attrs = objc.call(vd, "attributes");
    for i in 0..int(d.vertex.attrCount) {
        let a = d.vertex.attrs[i];
        let x = objc.msgU(attrs, objc.sel("objectAtIndexedSubscript:"), u64(int(a.location)));
        objc.msgU(x, objc.sel("setFormat:"), mtlVertexFormat(a.format));
        objc.msgU(x, objc.sel("setOffset:"), u64(int(a.offset)));
        objc.msgU(x, objc.sel("setBufferIndex:"), u64(16 + int(a.buffer)));
    }
    let layouts = objc.call(vd, "layouts");
    for i in 0..int(d.vertex.bufferCount) {
        let b = d.vertex.buffers[i];
        let x = objc.msgU(layouts, objc.sel("objectAtIndexedSubscript:"), u64(16 + i));
        if b.stride == 0 {
            // every vertex reads the same element: a constant step
            objc.msgU(x, objc.sel("setStride:"), 4);
            objc.msgU(x, objc.sel("setStepFunction:"), 0);
            objc.msgU(x, objc.sel("setStepRate:"), 0);
        } else {
            objc.msgU(x, objc.sel("setStride:"), u64(int(b.stride)));
            objc.msgU(x, objc.sel("setStepFunction:"), b.instance ? 2 : 1);
        }
    }
    objc.msg1(pd, objc.sel("setVertexDescriptor:"), vd);
    var err = mem.null<u8>();
    let state = mtlArchived(m, pd, "newRenderPipelineStateWithDescriptor:options:reflection:error:",
        "addRenderPipelineFunctionsWithDescriptor:error:", mem.addr(err));
    if mem.isNull(state) {
        let why = mem.isNull(err) ? "" : objc.toStr(objc.call(err, "localizedDescription"));
        return GfxError.Failed("newRenderPipelineState ({d.vertex.name}, {d.fragment.name}) failed: {why}");
    }
    let dd = objc.call(objc.call(objc.cls("MTLDepthStencilDescriptor"), "alloc"), "init");
    let test = d.depthFormat != PixelFormat.None && (d.depthCompare != Compare.Always || d.depthWrite);
    let cmp = mtlCompare(d.depthCompare);
    objc.msgU(dd, objc.sel("setDepthCompareFunction:"), test ? cmp : 7);
    objc.msgB(dd, objc.sel("setDepthWriteEnabled:"), test && d.depthWrite);
    let ds = objc.msg1(m[0].device, objc.sel("newDepthStencilStateWithDescriptor:"), dd);
    objc.call(dd, "release");
    let p = mem.cast<MtlPipe>(calloc(1, sizeof(MtlPipe)));
    p[0].state = state;
    p[0].depth = ds;
    p[0].primitive = match d.primitive { Points => 0, Lines => 1, LineStrip => 2, Triangles => 3, TriangleStrip => 4 };
    p[0].indexType = d.indexType == IndexType.U16 ? 0 : 1;
    p[0].cull = match d.cull { None => 0, Front => 1, Back => 2 };
    p[0].winding = d.frontFace == Winding.Ccw ? 1 : 0;
    p[0].depthBias = d.depthBias;
    p[0].depthBiasSlope = d.depthBiasSlope;
    p[0].depthBiasClamp = d.depthBiasClamp;
    o.be = mem.cast<u8>(p);
}

fn sysDropPipeline(*DevState s, *PipelineObj o) unsafe {
    let m = mtlState(s);
    let p = mem.cast<MtlPipe>(o[0].be);
    mtlDoomObj(m, p[0].state);
    if !mem.isNull(p[0].depth) { mtlDoomObj(m, p[0].depth); }
    mtlDoomFree(m, o[0].be);
}

fn sysBindings(*DevState s, ref BindingsObj o) : void ! GfxError {}
fn sysDropBindings(*DevState s, *BindingsObj o) {}

// ---------------------------------------------------------------- passes

fn sysBegin(*DevState s, ref PassRec rec) : bool unsafe {
    let m = mtlState(s);
    mtlFrame(m);
    if rec.compute || rec.colors[0].id != 0 || rec.desc.depth.id != 0 || !mem.isNull(m[0].drawable) { return true; }
    if s[0].resized { mtlSize(s, m); }
    if s[0].vsyncChanged {
        s[0].vsyncChanged = false;
        objc.msgB(m[0].layer, objc.sel("setDisplaySyncEnabled:"), s[0].vsync);
    }
    let d = objc.call(m[0].layer, "nextDrawable");
    if mem.isNull(d) { return false; }
    m[0].drawable = objc.call(d, "retain");
    true
}

fn sysEnd(*DevState s, *PassRec rec) unsafe {
    let m = mtlState(s);
    let desc = rec[0].desc;
    let need = passUniformBytes(s, rec);
    if m[0].ringUsed + need > m[0].ringRegion { mtlGrowRing(m, m[0].ringUsed + need).expect("gfx: Metal uniform ring"); }
    let nstreams = passStreams(rec);
    if rec[0].compute {
        let enc = objc.call(m[0].cmd, "computeCommandEncoder");
        var at = m[0].ringUsed;
        for k in 0..nstreams {
            let e = passStream(s, rec, k);
            mtlReplay(s, m, enc, rec, e, at);
            at += e[0].uniformBytes;
        }
        m[0].ringUsed = at;
        objc.call(enc, "endEncoding");
        return;
    }

    let rp = objc.call(objc.cls("MTLRenderPassDescriptor"), "renderPassDescriptor");
    var target = mem.null<u8>();
    var resolve = mem.null<u8>();
    var depth = mem.null<u8>();
    if rec[0].colors[0].id != 0 {
        target = s[0].images.get(rec[0].colors[0].id)[0].be;
        if desc.resolve.id != 0 { resolve = s[0].images.get(desc.resolve.id)[0].be; }
    } else if depthOnly(desc) {
        // no color attachment
    } else if s[0].samples > 1 {
        target = m[0].msaaTex;
        resolve = objc.call(m[0].drawable, "texture");
        depth = m[0].depthTex;
    } else {
        target = objc.call(m[0].drawable, "texture");
        depth = m[0].depthTex;
    }
    if desc.depth.id != 0 { depth = s[0].images.get(desc.depth.id)[0].be; }
    // where the pass's occlusion queries count
    if !mem.isNull(m[0].occBuf[0].buf) { objc.msg1(rp, objc.sel("setVisibilityResultBuffer:"), m[0].occBuf[m[0].slot].buf); }
    let ntargets = mem.isNull(target) ? 0 : rec[0].colors[0].id != 0 ? rec[0].ncolors : 1;
    for k in 0..ntargets {
        let ca = objc.msgU(objc.call(rp, "colorAttachments"), objc.sel("objectAtIndexedSubscript:"), u64(k));
        let tex = k == 0 ? target : s[0].images.get(rec[0].colors[k].id)[0].be;
        objc.msg1(ca, objc.sel("setTexture:"), tex);
        if rec[0].colors[k].id != 0 { objc.msgU(ca, objc.sel("setSlice:"), u64(targetLayer(s[0].images.get(rec[0].colors[k].id), desc))); }
        objc.msgU(ca, objc.sel("setLoadAction:"), mtlLoadAction(desc.action));
        if k > 0 || mem.isNull(resolve) {
            objc.msgU(ca, objc.sel("setStoreAction:"), 1);              // Store
        } else {
            objc.msg1(ca, objc.sel("setResolveTexture:"), resolve);
            objc.msgU(ca, objc.sel("setStoreAction:"), 3);              // StoreAndMultisampleResolve
        }
        let c = passClear(desc, k);
        let cc = MTLClearColor { r: f64(c.r), g: f64(c.g), b: f64(c.b), a: f64(c.a) };
        objc.send<extern c fn(*u8, *u8, MTLClearColor)>()(ca, objc.sel("setClearColor:"), cc);
    }
    if !mem.isNull(depth) {
        let da = objc.call(rp, "depthAttachment");
        objc.msg1(da, objc.sel("setTexture:"), depth);
        if desc.depth.id != 0 { objc.msgU(da, objc.sel("setSlice:"), u64(targetLayer(s[0].images.get(desc.depth.id), desc))); }
        objc.msgU(da, objc.sel("setLoadAction:"), mtlLoadAction(depthLoad(desc)));
        objc.msgU(da, objc.sel("setStoreAction:"), 1);
        objc.send<extern c fn(*u8, *u8, f64)>()(da, objc.sel("setClearDepth:"), f64(desc.clearDepth));
    }
    if s[0].parallel && nstreams >= 2 && passDraws(s, rec) >= MTL_PARALLEL_DRAWS {
        mtlEncodeParallel(s, m, rp, rec);
        return;
    }
    let enc = objc.msg1(m[0].cmd, objc.sel("renderCommandEncoderWithDescriptor:"), rp);
    var at = m[0].ringUsed;
    for k in 0..nstreams {
        let e = passStream(s, rec, k);
        mtlReplay(s, m, enc, rec, e, at);
        at += e[0].uniformBytes;
    }
    m[0].ringUsed = at;
    objc.call(enc, "endEncoding");
}

// mtlEncodeParallel encodes the pass's streams in a parallel render
// command encoder: its subordinate encoders, made here in order (which is
// the order they run in), are encoded on the parallel for pool.
fn mtlEncodeParallel(*DevState s, *Mtl m, *u8 rp, *PassRec rec) unsafe {
    let n = passStreams(rec);
    let par = objc.msg1(m[0].cmd, objc.sel("parallelRenderCommandEncoderWithDescriptor:"), rp);
    let encs = mem.alloc<*u8>(n);
    let bases = mem.alloc<int>(n);
    var at = m[0].ringUsed;
    for k in 0..n {
        encs[k] = objc.call(par, "renderCommandEncoder");
        bases[k] = at;
        at += passStream(s, rec, k)[0].uniformBytes;
    }
    m[0].ringUsed = at;
    parallel(chunk: 1) for k in 0..n {
        mtlEncodeStream(s, m, rec, k, encs[k], bases[k]);
    }
    objc.call(par, "endEncoding");
    mem.free(encs);
    mem.free(bases);
}

fn mtlEncodeStream(*DevState s, *Mtl m, *PassRec rec, int k, *u8 enc, int ringAt) unsafe {
    let pool = objc.poolPush();
    mtlReplay(s, m, enc, rec, passStream(s, rec, k), ringAt);
    objc.call(enc, "endEncoding");
    objc.poolPop(pool);
}

fn mtlReplay(*DevState s, *Mtl m, *u8 enc, *PassRec rec, *EncState e, int ringAt) unsafe {
    let sl = m[0].sel;
    let compute = rec[0].compute;
    let w = rec[0].width;
    let h = rec[0].height;
    let setPtr = objc.send<extern c fn(*u8, *u8, *u8)>();
    let setU = objc.send<extern c fn(*u8, *u8, u64)>();
    let setBuf = objc.send<extern c fn(*u8, *u8, *u8, u64, u64)>();
    let setViewport = objc.send<extern c fn(*u8, *u8, MTLViewport)>();
    let setScissor = objc.send<extern c fn(*u8, *u8, MTLScissorRect)>();
    let draw = objc.send<extern c fn(*u8, *u8, u64, u64, u64, u64, u64)>();
    let drawIdx = objc.send<extern c fn(*u8, *u8, u64, u64, u64, *u8, u64, u64, i64, u64)>();
    let dispatch = objc.send<extern c fn(*u8, *u8, MTLSize, MTLSize)>();
    let setBlendColor = objc.send<extern c fn(*u8, *u8, f32, f32, f32, f32)>();
    let blendColorSel = objc.sel("setBlendColorRed:green:blue:alpha:");
    let setDepthBias = objc.send<extern c fn(*u8, *u8, f32, f32, f32)>();
    let depthBiasSel = objc.sel("setDepthBias:slopeScale:clamp:");
    if !compute {
        setViewport(enc, sl.setViewport, MTLViewport { x: 0.0, y: 0.0, w: f64(w), h: f64(h), znear: 0.0, zfar: 1.0 });
        setScissor(enc, sl.setScissor, MTLScissorRect { x: 0, y: 0, w: u64(w), h: u64(h) });
        setBlendColor(enc, blendColorSel, 0.0, 0.0, 0.0, 0.0);
    }

    var po = mem.null<PipelineObj>();
    var p = mem.null<MtlPipe>();
    var u32 pipeId = 0;
    var bo = mem.null<BindingsObj>();
    var u32 bindId = 0;
    var unifDirty = true;
    var texDirty = true;
    var [16]u64 unif;
    var [16]int usz;          // the bytes set, by slot
    var bx = noBindings();    // the bindings with setVertexBuffer/setIndexBuffer's buffers in place
    var overridden = false;   // bo is bx
    let ring = m[0].ring;
    let regionBase = m[0].slot * m[0].ringRegion;
    var at = ringAt;
    var u32 query = 0;        // the query counting
    let setVisibility = objc.send<extern c fn(*u8, *u8, u64, u64)>();
    let visibilitySel = objc.sel("setVisibilityResultMode:offset:");
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_BEGIN_QUERY {
            let k = queryBegin(s, mem.offset(words, i), ref query, compute, mtlOcc(m, m[0].slot));
            setVisibility(enc, visibilitySel, 2, u64(k * 8));      // MTLVisibilityResultModeCounting
            i += 2;
            continue;
        }
        if op == OP_END_QUERY {
            queryEnd(ref query);
            setVisibility(enc, visibilitySel, 0, 0);                // Disabled
            i += 1;
            continue;
        }
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH || op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT {
            let isDispatch = op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT;
            if isDispatch && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if !isDispatch && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            if unifDirty {
                checkUniforms(po, mem.cast<int>(mem.addr(usz)));
                for k in 0..po[0].nuniforms {
                    let u = po[0].uniforms[k];
                    let sel = compute ? sl.setComputeBuffer : u.stage == 0 ? sl.setVertexBuffer : sl.setFragmentBuffer;
                    setBuf(enc, sel, ring.buf, unif[u.slot], u64(u.metal));
                }
                unifDirty = false;
            }
            if texDirty {
                mtlBindTextures(s, enc, sl, po, bo);
                texDirty = false;
            }
            if op == OP_DRAW {
                draw(enc, sl.draw, p[0].primitive, u64(words[i + 1]), u64(words[i + 2]), u64(words[i + 3]), u64(words[i + 4]));
                i += 5;
            } else if op == OP_DISPATCH {
                dispatch(enc, sl.dispatch, MTLSize { w: u64(words[i + 1]), h: u64(words[i + 2]), d: u64(words[i + 3]) }, p[0].group);
                i += 4;
            } else if op == OP_DISPATCH_INDIRECT {
                objc.send<extern c fn(*u8, *u8, *u8, u64, MTLSize)>()(enc, objc.sel("dispatchThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerThreadgroup:"),
                    mtlArgs(s, mem.offset(words, i)), u64(words[i + 2]), p[0].group);
                i += 3;
            } else if op == OP_DRAW_INDIRECT && (words[i] & 256) == 0 {
                let ab = mtlArgs(s, mem.offset(words, i));
                for k in 0..int(words[i + 3]) {
                    objc.send<extern c fn(*u8, *u8, u64, *u8, u64)>()(enc, objc.sel("drawPrimitives:indirectBuffer:indirectBufferOffset:"),
                        p[0].primitive, ab, u64(int(words[i + 2]) + k * int(words[i + 4])));
                }
                i += 5;
            } else {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                let ib = s[0].buffers.get(bo[0].index.id);
                if mem.isNull(ib) { panic("gfx: bindings use a destroyed index buffer"); }
                let x = mem.cast<MtlBuf>(ib[0].be);
                let isz = p[0].indexType == 0 ? 2 : 4;
                if op == OP_DRAW_INDIRECT {
                    // the arguments' firstIndex counts from the bindings' index offset
                    let ab = mtlArgs(s, mem.offset(words, i));
                    for k in 0..int(words[i + 3]) {
                        objc.send<extern c fn(*u8, *u8, u64, u64, *u8, u64, *u8, u64)>()(enc,
                            objc.sel("drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:"),
                            p[0].primitive, p[0].indexType, x[0].copies[x[0].active].buf, u64(bo[0].indexOffset), ab, u64(int(words[i + 2]) + k * int(words[i + 4])));
                    }
                    i += 5;
                } else {
                    let off = u64(bo[0].indexOffset + int(words[i + 2]) * isz);
                    drawIdx(enc, sl.drawIndexed, p[0].primitive, u64(words[i + 1]), p[0].indexType, x[0].copies[x[0].active].buf, off,
                        u64(words[i + 4]), i64(int(i32.wrap(int(words[i + 3])))), u64(words[i + 5]));
                    i += 6;
                }
            }
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            mem.copy(mem.offset(ring.map, regionBase + at), mem.cast<u8>(mem.offset(words, i + 2)), size);
            if slot < 16 {
                unif[slot] = u64(regionBase + at);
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
                p = mem.cast<MtlPipe>(po[0].be);
                pipeId = id;
                if compute {
                    setPtr(enc, sl.setComputePipeline, p[0].state);
                } else {
                    if pipelineFits(po, rec) != "" {
                        panic("gfx: {pipelineFits(po, rec)}");
                    }
                    setPtr(enc, sl.setPipeline, p[0].state);
                    setPtr(enc, sl.setDepth, p[0].depth);
                    setU(enc, sl.setCull, p[0].cull);
                    setU(enc, sl.setWinding, p[0].winding);
                    setDepthBias(enc, depthBiasSel, p[0].depthBias, p[0].depthBiasSlope, p[0].depthBiasClamp);
                }
                unifDirty = true;
                texDirty = true;
            }
            i += 2;
        } else if op == OP_BINDINGS {
            let id = words[i + 1];
            if id != bindId || overridden {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                overridden = false;
                if !compute { mtlBindVertexBuffers(s, enc, sl, bo); }
                texDirty = true;
            }
            i += 2;
        } else if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER {
            if !overridden {
                bx = mem.isNull(bo) ? noBindings() : bo[0];
                overridden = true;
            }
            if op == OP_VERTEX_BUFFER { overrideVertex(s, ref bx, mem.offset(words, i)); } else { overrideIndex(s, ref bx, mem.offset(words, i)); }
            bo = mem.addr(bx);
            if op == OP_VERTEX_BUFFER && !compute { mtlBindVertexBuffers(s, enc, sl, bo); }
            i += 3;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), w, h);
                setScissor(enc, sl.setScissor, MTLScissorRect { x: u64(r.x), y: u64(r.y), w: u64(r.w), h: u64(r.h) });
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                let r = wordRect(words, i);
                setViewport(enc, sl.setViewport, MTLViewport { x: f64(r.x), y: f64(r.y), w: f64(r.w), h: f64(r.h), znear: 0.0, zfar: 1.0 });
            }
            i += 5;
        } else if op == OP_BLEND_CONSTANT {
            if !compute {
                let c = wordColor(words, i);
                setBlendColor(enc, blendColorSel, c[0], c[1], c[2], c[3]);
            }
            i += 5;
        } else if op == OP_SORT_KEY {
            i += 2;
        } else {
            panic("gfx: corrupt command stream (op {op})");
        }
    }
    queryStreamEnd(query);
}

// mtlBindTextures binds the images, samplers and storage buffers each
// stage reads (or a compute stage writes), at their Metal indices.
// mtlArgs is the MTLBuffer an indirect command at w reads its arguments from.
fn mtlArgs(*DevState s, *u32 w) : *u8 unsafe {
    let b = mem.cast<MtlBuf>(argsBuffer(s, w)[0].be);
    b[0].copies[b[0].active].buf
}

fn mtlBindVertexBuffers(*DevState s, *u8 enc, MtlSel sl, *BindingsObj bo) unsafe {
    let setBuf = objc.send<extern c fn(*u8, *u8, *u8, u64, u64)>();
    for k in 0..bo[0].nvertex {
        let b = s[0].buffers.get(bo[0].vertex[k].id);
        if mem.isNull(b) { panic("gfx: bindings use a destroyed vertex buffer"); }
        let x = mem.cast<MtlBuf>(b[0].be);
        setBuf(enc, sl.setVertexBuffer, x[0].copies[x[0].active].buf, u64(bo[0].vertexOffsets[k]), u64(16 + k));
    }
}

fn mtlBindTextures(*DevState s, *u8 enc, MtlSel sl, *PipelineObj po, *BindingsObj bo) unsafe {
    let setAt = objc.send<extern c fn(*u8, *u8, *u8, u64)>();
    let setBuf = objc.send<extern c fn(*u8, *u8, *u8, u64, u64)>();
    let compute = po[0].compute;
    for stage in 0..po[0].stageCount() {
        let code = po[0].stageCode(stage);
        var nstore = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            let k = int(b.slot);
            if b.kind == ShaderBindingKind.Texture {
                let io = boundImage(s, bo, code, b);
                let sel = compute ? sl.setComputeTexture : stage == 0 ? sl.setVertexTexture : sl.setFragmentTexture;
                setAt(enc, sel, io[0].be, u64(int(b.metal)));
            } else if b.kind == ShaderBindingKind.StorageImage {
                let io = boundStorageImage(s, bo, code, b);
                setAt(enc, sl.setComputeTexture, io[0].be, u64(int(b.metal)));
            } else if b.kind == ShaderBindingKind.Sampler {
                if mem.isNull(bo) || k >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {k}, and the bindings have no sampler {k}"); }
                let so = s[0].samplers.get(bo[0].samplers[k].id);
                if mem.isNull(so) { panic("gfx: bindings use a destroyed sampler"); }
                let sel = compute ? sl.setComputeSampler : stage == 0 ? sl.setVertexSampler : sl.setFragmentSampler;
                setAt(enc, sel, so[0].be, u64(int(b.metal)));
            } else if b.kind == ShaderBindingKind.Storage || b.kind == ShaderBindingKind.StorageReadOnly {
                let sb = storageBuffer(s, bo, nstore, b.kind == ShaderBindingKind.Storage, code.name);
                let x = mem.cast<MtlBuf>(sb[0].be);
                let sel = compute ? sl.setComputeBuffer : stage == 0 ? sl.setVertexBuffer : sl.setFragmentBuffer;
                setBuf(enc, sel, x[0].copies[x[0].active].buf, u64(bo[0].storageOffsets[nstore]), u64(int(b.metal)));
                nstore += 1;
            }
        }
    }
}

fn sysCommit(*DevState s) unsafe {
    let m = mtlState(s);
    if !m[0].open { return; }
    if s[0].timing { s[0].gpuMs = m[0].gpuMs; }
    if !mem.isNull(m[0].drawable) {
        objc.msg1(m[0].cmd, objc.sel("presentDrawable:"), m[0].drawable);
        objc.call(m[0].drawable, "release");
        m[0].drawable = mem.null<u8>();
    }
    objc.call(m[0].cmd, "commit");
    let f = m[0].slot;
    if !mem.isNull(m[0].last[f]) { objc.call(m[0].last[f], "release"); }
    m[0].last[f] = m[0].cmd;
    m[0].cmd = mem.null<u8>();
    m[0].open = false;
    objc.poolPop(m[0].pool);
    m[0].slot = (f + 1) % MTL_FRAMES;
}

fn sysClose(*DevState s) unsafe {
    let m = mtlState(s);
    if mem.isNull(mem.cast<u8>(m)) { return; }
    if m[0].open { sysCommit(s); }
    for f in 0..MTL_FRAMES {
        if !mem.isNull(m[0].last[f]) {
            objc.call(m[0].last[f], "waitUntilCompleted");
            objc.call(m[0].last[f], "release");
        }
    }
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
    mtlKillSlot(m, 0);
    mtlKillSlot(m, 1);
    mtlSaveArchive(m);
    if !mem.isNull(m[0].archive) { objc.call(m[0].archive, "release"); }
    mem.drop(mem.addr(m[0].archivePath), 0);
    if !mem.isNull(m[0].ring.buf) { objc.call(m[0].ring.buf, "release"); }
    for f in 0..MTL_FRAMES {
        if !mem.isNull(m[0].occBuf[f].buf) { objc.call(m[0].occBuf[f].buf, "release"); }
        queryFree(mtlOcc(m, f));
    }
    if !mem.isNull(m[0].depthTex) { objc.call(m[0].depthTex, "release"); }
    if !mem.isNull(m[0].msaaTex) { objc.call(m[0].msaaTex, "release"); }
    if !mem.isNull(m[0].layer) { objc.call(m[0].layer, "release"); }
    objc.call(m[0].queue, "release");
    objc.call(m[0].device, "release");
    mem.drop(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), 0);
    mem.drop(mem.cast<List<MtlDoomed>>(mem.addr(m[0].doomed)), 1);
    free(mem.cast<u8>(m));
}

// sysComputeFeatures is for the web's backend (sys_web.bi); compute.bi asks
// Metal itself.
fn sysComputeFeatures(*DevState s) : ComputeFeatures? { null }

// vkCopyFormat is the byte order of memory a Vulkan device copies its
// frames into (openPixels): B, G, R, A.
fn vkCopyFormat() : PixelFormat { PixelFormat.Bgra8 }
