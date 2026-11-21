// The Direct3D 11 backend: d3d11.dll loaded at run time, COM methods
// called through their vtable slots as `extern c fn` values (the object
// pointer first, as COM's x64 convention is the C one). A flip-model
// swapchain (FLIP_DISCARD, two BGRA8 buffers); the hardware driver first,
// then WARP, the software rasterizer every Windows has.
//
// D3D11 renames dynamic resources itself, so there is no frame
// bookkeeping here: dynamic buffers are DYNAMIC and written with
// Map(WRITE_DISCARD), immutable ones are IMMUTABLE with their data, and
// objects are released when destroyed. Uniforms go into one dynamic
// constant buffer, mapped with WRITE_DISCARD once per pass, and each
// draw binds its blocks at 256-byte offsets with VSSetConstantBuffers1
// (ID3D11DeviceContext1, Windows 8 and later). The command stream is
// replayed on the immediate context, on one thread.
//
// Storage buffers are structured buffers, whose element stride D3D11 fixes
// when the buffer is made: a storage buffer's D3D11 buffer is made when a
// pass first binds it, with that binding's stride (its data waits in
// memory until then), and binding it with another stride later panics.
// Structured buffers cannot be vertex or index buffers here, so
// BufferDesc.storage is refused. Mip levels come from GenerateMips, MSAA
// targets are resolved with ResolveSubresource at the pass's end, and
// depth images are R32_TYPELESS, so that they can be sampled as R32_FLOAT.

// DXGI_SWAP_CHAIN_DESC
struct DxgiSwapDesc {
    u32 width;
    u32 height;
    u32 refreshNum;
    u32 refreshDen;
    u32 format;
    u32 scanline;
    u32 scaling;
    u32 sampleCount;
    u32 sampleQuality;
    u32 usage;
    u32 bufferCount;
    *u8 window;
    i32 windowed;
    u32 swapEffect;
    u32 flags;
}

struct D3D11BufferDesc {
    u32 size;
    u32 usage;
    u32 bind;
    u32 cpu;
    u32 misc;
    u32 stride;
}

struct D3D11Init {
    *u8 data;
    u32 pitch;
    u32 slicePitch;
}

struct D3D11TexDesc {
    u32 width;
    u32 height;
    u32 mips;
    u32 arraySize;
    u32 format;
    u32 sampleCount;
    u32 sampleQuality;
    u32 usage;
    u32 bind;
    u32 cpu;
    u32 misc;
}

struct D3D11Mapped {
    *u8 data;
    u32 rowPitch;
    u32 depthPitch;
}

struct D3D11RtBlend {
    i32 enable;
    u32 src;
    u32 dst;
    u32 op;
    u32 srcAlpha;
    u32 dstAlpha;
    u32 opAlpha;
    u8 writeMask;
}

struct D3D11BlendDesc {
    i32 alphaToCoverage;
    i32 independent;
    [8]D3D11RtBlend rt;
}

struct D3D11RasterDesc {
    u32 fill;
    u32 cull;
    i32 frontCcw;
    i32 depthBias;
    f32 depthBiasClamp;
    f32 slopeBias;
    i32 depthClip;
    i32 scissor;
    i32 multisample;
    i32 aaLines;
}

struct D3DStencilOp {
    u32 fail;
    u32 depthFail;
    u32 pass;
    u32 func;
}

struct D3DDepthDesc {
    i32 depthEnable;
    u32 writeMask;
    u32 func;
    i32 stencilEnable;
    u8 readMask;
    u8 stencilWriteMask;
    D3DStencilOp front;
    D3DStencilOp back;
}

struct D3D11SamplerDesc {
    u32 filter;
    u32 u;
    u32 v;
    u32 w;
    f32 lodBias;
    u32 anisotropy;
    u32 compare;
    [4]f32 border;
    f32 minLod;
    f32 maxLod;
}

struct D3DViewport {
    f32 x;
    f32 y;
    f32 width;
    f32 height;
    f32 minDepth;
    f32 maxDepth;
}

struct D3DRect {
    i32 left;
    i32 top;
    i32 right;
    i32 bottom;
}

// D3D11_SHADER_RESOURCE_VIEW_DESC, D3D11_UNORDERED_ACCESS_VIEW_DESC and
// D3D11_DEPTH_STENCIL_VIEW_DESC: a format, a dimension, then the union's
// words (first element and count for buffers; mip slice or most detailed
// mip and count for textures).
struct D3D11ViewDesc {
    u32 format;
    u32 dim;
    [4]u32 u;
}

struct D3D11 {
    *u8 device;
    *u8 ctx;
    *u8 ctx1;           // ID3D11DeviceContext1
    *u8 swap;
    *u8 rtv;
    *u8 depthTex;       // the window's depth buffer, with Options.depth
    *u8 dsv;
    *u8 cb;             // the uniform buffer
    int cbSize;
    bool warp;
    [2]*u8 frameQueries;   // an event query per frame in flight
    [2]bool queried;
    int slot;
    *u8 msaaTex;           // the window's multisampled target, with Options.samples > 1
    *u8 msaaRtv;
    *u8 backTex;           // the swapchain's buffer, which the target resolves into
    [2]*u8 disjoint;       // with Options.timing: a disjoint query and two timestamps per frame in flight
    [4]*u8 stamps;
    [2]bool timed;
}

// D3D11Buf is a buffer. A storage buffer's buf is made on its first bind
// (stride 0 until then), from data.
struct D3D11Buf {
    *u8 buf;
    int size;
    int stride;          // a storage buffer's element stride, once made
    *u8 data;            // a storage buffer's bytes until it is made
    *u8 srv;             // its structured views
    *u8 uav;
}

struct D3D11Img {
    *u8 tex;
    *u8 srv;
    *u8 rtv;
    *u8 dsv;
}

struct D3D11Pipe {
    *u8 vs;
    *u8 ps;
    *u8 cs;
    *u8 layout;
    *u8 blend;
    *u8 raster;
    *u8 depth;
    u32 topology;
    u32 indexFormat;
    [8]u32 strides;
    int nbuffers;
}

type D3DCreate = extern c fn(*u8, i32, *u8, u32, *i32, u32, u32, *DxgiSwapDesc, **u8, **u8, *i32, **u8) : i32;
type D3DCreateDevice = extern c fn(*u8, i32, *u8, u32, *i32, u32, u32, **u8, *i32, **u8) : i32;
type ComGetAdapter = extern c fn(*u8, **u8) : i32;
type ComGetDesc = extern c fn(*u8, *u8) : i32;
type SwapPresent = extern c fn(*u8, u32, u32) : i32;
type SwapGetBuffer = extern c fn(*u8, u32, *Guid, **u8) : i32;
type SwapResize = extern c fn(*u8, u32, u32, u32, u32, u32) : i32;
type DevCreateBuffer = extern c fn(*u8, *D3D11BufferDesc, *D3D11Init, **u8) : i32;
type DevCreateTex2D = extern c fn(*u8, *D3D11TexDesc, *D3D11Init, **u8) : i32;
type DevCreateView = extern c fn(*u8, *u8, *u8, **u8) : i32;
type DevCreateLayout = extern c fn(*u8, *D3DInputElement, u32, *u8, u64, **u8) : i32;
type DevCreateShader = extern c fn(*u8, *u8, u64, *u8, **u8) : i32;
type DevCreateState = extern c fn(*u8, *u8, **u8) : i32;
type CtxSetTargets = extern c fn(*u8, u32, **u8, *u8);
type CtxClearRtv = extern c fn(*u8, *u8, *Color);
type CtxClearDsv = extern c fn(*u8, *u8, u32, f32, u8);
type CtxClearState = extern c fn(*u8);
type CtxSetViews = extern c fn(*u8, u32, u32, **u8);
type CtxSetShader = extern c fn(*u8, *u8, **u8, u32);
type CtxSetPtr = extern c fn(*u8, *u8);
type CtxSetU32 = extern c fn(*u8, u32);
type CtxSetVbs = extern c fn(*u8, u32, u32, **u8, *u32, *u32);
type CtxSetIb = extern c fn(*u8, *u8, u32, u32);
type CtxDrawInst = extern c fn(*u8, u32, u32, u32, u32);
type CtxDrawIdxInst = extern c fn(*u8, u32, u32, u32, i32, u32);
type CtxMap = extern c fn(*u8, *u8, u32, u32, u32, *D3D11Mapped) : i32;
type CtxUnmap = extern c fn(*u8, *u8, u32);
type CtxSetBlend = extern c fn(*u8, *u8, *f32, u32);
type CtxSetDepth = extern c fn(*u8, *u8, u32);
type CtxSetViewports = extern c fn(*u8, u32, *D3DViewport);
type CtxSetScissors = extern c fn(*u8, u32, *D3DRect);
type CtxUpdate = extern c fn(*u8, *u8, u32, *u8, *u8, u32, u32);
type CtxCopy = extern c fn(*u8, *u8, *u8);
type CtxCopyRegion = extern c fn(*u8, *u8, u32, u32, u32, u32, *u8, u32, *u8);
type CtxSetCbs1 = extern c fn(*u8, u32, u32, **u8, *u32, *u32);

// ID3D11Device slots
const D11_CREATE_BUFFER = 3;
const D11_CREATE_TEX2D = 5;
const D11_CREATE_SRV = 7;
const D11_CREATE_UAV = 8;
const D11_CREATE_CS = 18;
const D11_CHECK_MSAA = 30;
const D11_CREATE_RTV = 9;
const D11_CREATE_DSV = 10;
const D11_CREATE_LAYOUT = 11;
const D11_CREATE_VS = 12;
const D11_CREATE_PS = 15;
const D11_CREATE_BLEND = 20;
const D11_CREATE_DEPTH = 21;
const D11_CREATE_RASTER = 22;
const D11_CREATE_SAMPLER = 23;
// ID3D11DeviceContext slots
const C11_PS_SRV = 8;
const C11_PS_SHADER = 9;
const C11_PS_SAMPLERS = 10;
const C11_VS_SHADER = 11;
const C11_MAP = 14;
const C11_UNMAP = 15;
const C11_IA_LAYOUT = 17;
const C11_IA_VBS = 18;
const C11_IA_IB = 19;
const C11_DRAW_INDEXED_INSTANCED = 20;
const C11_DRAW_INSTANCED = 21;
const C11_IA_TOPOLOGY = 24;
const C11_VS_SRV = 25;
const C11_VS_SAMPLERS = 26;
const C11_OM_TARGETS = 33;
const C11_OM_BLEND = 35;
const C11_OM_DEPTH = 36;
const C11_RS_STATE = 43;
const C11_RS_VIEWPORTS = 44;
const C11_RS_SCISSORS = 45;
const C11_DISPATCH = 41;
const C11_COPY_REGION = 46;
const C11_COPY_RESOURCE = 47;
const C11_UPDATE = 48;
const C11_CLEAR_RTV = 50;
const C11_CLEAR_DSV = 53;
const C11_GENERATE_MIPS = 54;
const C11_RESOLVE = 57;
const C11_CS_SRV = 67;
const C11_CS_UAV = 68;
const C11_CS_SHADER = 69;
const C11_CS_SAMPLERS = 70;
const C11_CLEAR_STATE = 110;
const C11_VS_CBS1 = 119;
const C11_PS_CBS1 = 123;
const C11_CS_CBS1 = 124;

type CtxDispatch = extern c fn(*u8, u32, u32, u32);
type CtxSetUavs = extern c fn(*u8, u32, u32, **u8, *u32);
type CtxResolve = extern c fn(*u8, *u8, u32, *u8, u32, u32);
type DevCheckMsaa = extern c fn(*u8, u32, u32, *u32) : i32;
type DevCreateViewDesc = extern c fn(*u8, *u8, *D3D11ViewDesc, **u8) : i32;

const D11_CREATE_QUERY = 24;
const C11_BEGIN = 27;
const C11_END = 28;
const C11_GET_DATA = 29;

type DevCreateQuery = extern c fn(*u8, *u32, **u8) : i32;
type CtxGetData = extern c fn(*u8, *u8, *u8, u32, u32) : i32;

// IID_ID3D11DeviceContext1 {bb2c6faa-b5fb-4082-8e6b-388b8cfa90e1}
fn iidContext1() : Guid { guid(0xbb2c6faa, 0xb5fb, 0x4082, 0x8e, 0x6b, 0x38, 0x8b, 0x8c, 0xfa, 0x90, 0xe1) }

fn d3d11State(*DevState s) : *D3D11 unsafe { mem.cast<D3D11>(s[0].be) }

fn d3dOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    if !s[0].headless && n.kind != window.NATIVE_WIN32 { return GfxError.Unavailable("D3D11 needs a Win32 window"); }
    let libm = dl.open("d3d11.dll");
    if libm == null { return GfxError.Unavailable("d3d11.dll is not there"); }
    let lib = libm;
    var [2]i32 levels;
    levels[0] = 45056;              // D3D_FEATURE_LEVEL_11_0
    levels[1] = 40960;              // D3D_FEATURE_LEVEL_10_0
    let none = mem.null<u8>();
    var swap = none;
    var dev = none;
    var ctx = none;
    var i32 got = 0;
    var warp = false;
    // BGRA support, and the debug layer when asked for (it needs the SDK layers)
    var u32 flags = 32;
    if s[0].debug { flags = flags | 2; }
    var res = 0;
    if s[0].headless {
        let createp = lib.sym("D3D11CreateDevice");
        if mem.isNull(createp) { return GfxError.Unavailable("d3d11.dll has no D3D11CreateDevice"); }
        let create = core.bitcast<D3DCreateDevice>(createp);
        res = int(create(none, 1, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        if res < 0 && (flags & 2) != 0 {
            flags = 32;
            res = int(create(none, 1, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        if res < 0 {
            warp = true;
            res = int(create(none, 5, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
    } else {
        let createp = lib.sym("D3D11CreateDeviceAndSwapChain");
        if mem.isNull(createp) { return GfxError.Unavailable("d3d11.dll has no D3D11CreateDeviceAndSwapChain"); }
        let create = core.bitcast<D3DCreate>(createp);
        var desc = DxgiSwapDesc {
            width: u32.wrap(s[0].width), height: u32.wrap(s[0].height), refreshNum: 0, refreshDen: 1,
            format: 87,                 // DXGI_FORMAT_B8G8R8A8_UNORM
            scanline: 0, scaling: 0, sampleCount: 1, sampleQuality: 0,
            usage: 32,                  // DXGI_USAGE_RENDER_TARGET_OUTPUT
            bufferCount: 2, window: n.window, windowed: 1,
            swapEffect: 4,              // DXGI_SWAP_EFFECT_FLIP_DISCARD
            flags: 0,
        };
        // D3D_DRIVER_TYPE_HARDWARE, then WARP
        res = int(create(none, 1, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(desc),
            mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        if res < 0 && (flags & 2) != 0 {
            flags = 32;
            res = int(create(none, 1, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(desc),
                mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        if res < 0 {
            warp = true;
            res = int(create(none, 5, none, flags, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(desc),
                mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
    }
    if res == -2005270494 {          // DXGI_ERROR_NOT_CURRENTLY_AVAILABLE
        return GfxError.Unavailable("D3D11 cannot present here (HRESULT 0x887a0022): a service or ssh session has no desktop");
    }
    if res < 0 { return GfxError.Failed("D3D11CreateDevice failed (HRESULT {hr(i32.wrap(res))})"); }
    let d = mem.cast<D3D11>(calloc(1, sizeof(D3D11)));
    d[0].device = dev;
    d[0].ctx = ctx;
    d[0].swap = swap;
    d[0].warp = warp;
    s[0].be = mem.cast<u8>(d);
    s[0].swapFormat = s[0].headless ? PixelFormat.Rgba8 : PixelFormat.Bgra8;
    s[0].adapter = d3dAdapterName(dev, warp);
    d[0].ctx1 = query(ctx, iidContext1());
    if mem.isNull(d[0].ctx1) {
        d3dClose(s);
        s[0].be = none;
        return GfxError.Unavailable("no ID3D11DeviceContext1 (Direct3D 11.1, Windows 8 and later)");
    }
    match d3dSetup(s, d) {
        Ok => {},
        Err(e) => {
            d3dClose(s);
            s[0].be = none;
            return e;
        },
    }
}

fn d3dSetup(*DevState s, *D3D11 d) : void ! GfxError unsafe {
    d3dGrowUniforms(d, 1 << 20)?;
    // D3D11_QUERY_DESC { D3D11_QUERY_EVENT, 0 }
    var [2]u32 qd;
    let DevCreateQuery cq = com(d[0].device, D11_CREATE_QUERY);
    for f in 0..2 {
        let h = cq(d[0].device, mem.cast<u32>(mem.addr(qd)), mem.addr(d[0].frameQueries[f]));
        if h < 0 { return GfxError.Failed("CreateQuery (event) failed ({hr(h)})"); }
    }
    if s[0].timing {
        // D3D11_QUERY_TIMESTAMP_DISJOINT and D3D11_QUERY_TIMESTAMP
        var [2]u32 dq;
        dq[0] = 3;
        var [2]u32 tq;
        tq[0] = 2;
        for f in 0..2 {
            let h = cq(d[0].device, mem.cast<u32>(mem.addr(dq)), mem.addr(d[0].disjoint[f]));
            if h < 0 { return GfxError.Failed("CreateQuery (timestamp disjoint) failed ({hr(h)})"); }
        }
        for k in 0..4 {
            let h = cq(d[0].device, mem.cast<u32>(mem.addr(tq)), mem.addr(d[0].stamps[k]));
            if h < 0 { return GfxError.Failed("CreateQuery (timestamp) failed ({hr(h)})"); }
        }
        d3dStartTiming(d);
    }
    if !s[0].headless { d3dTarget(s, d)?; }
}

// d3dStartTiming opens the GPU timing of the frame now starting.
fn d3dStartTiming(*D3D11 d) unsafe {
    if mem.isNull(d[0].disjoint[0]) { return; }
    let f = d[0].slot;
    let CtxSetPtr begin = com(d[0].ctx, C11_BEGIN);
    begin(d[0].ctx, d[0].disjoint[f]);
    let CtxSetPtr end = com(d[0].ctx, C11_END);
    end(d[0].ctx, d[0].stamps[f * 2]);
}

// d3dReadTiming reads slot f's frame time once the GPU is done with it.
fn d3dReadTiming(*DevState s, *D3D11 d, int f) unsafe {
    if !d[0].timed[f] { return; }
    d[0].timed[f] = false;
    let CtxGetData gd = com(d[0].ctx, C11_GET_DATA);
    var [2]u64 dj;       // D3D11_QUERY_DATA_TIMESTAMP_DISJOINT: frequency, then a BOOL
    while gd(d[0].ctx, d[0].disjoint[f], mem.cast<u8>(mem.addr(dj)), 16, 0) == 1 {}
    var u64 t0 = 0;
    var u64 t1 = 0;
    while gd(d[0].ctx, d[0].stamps[f * 2], mem.cast<u8>(mem.addr(t0)), 8, 0) == 1 {}
    while gd(d[0].ctx, d[0].stamps[f * 2 + 1], mem.cast<u8>(mem.addr(t1)), 8, 0) == 1 {}
    if (dj[1] & 4294967295) != 0 || dj[0] == 0 || t1 < t0 { return; }
    s[0].gpuMs = f64(t1 - t0) * 1000.0 / f64(dj[0]);
}

// d3dAdapterName asks DXGI for the adapter's description.
fn d3dAdapterName(*u8 dev, bool warp) : str unsafe {
    let fallback = warp ? "Microsoft Basic Render Driver (WARP)" : "Direct3D 11 device";
    let dx = query(dev, iidDxgiDevice());
    if mem.isNull(dx) { return fallback; }
    var ad = mem.null<u8>();
    let ComGetAdapter ga = com(dx, 7);
    let ok = ga(dx, mem.addr(ad)) >= 0;
    release(dx);
    if !ok { return fallback; }
    let desc = calloc(1, 512);       // DXGI_ADAPTER_DESC; Description (WCHAR[128]) first
    defer free(desc);
    let ComGetDesc gd = com(ad, 8);
    let got = gd(ad, desc) >= 0;
    release(ad);
    if !got { return fallback; }
    wideStr(mem.cast<u16>(desc), fallback)
}

fn d3dGrowUniforms(*D3D11 d, int size) : void ! GfxError unsafe {
    var n = d[0].cbSize * 2;
    if n < size { n = size; }
    if n > 65536 * 16 * 16 { n = n; }
    var desc = D3D11BufferDesc { size: u32.wrap(n), usage: 2, bind: 4, cpu: 65536, misc: 0, stride: 0 };   // DYNAMIC, CONSTANT, CPU write
    var b = mem.null<u8>();
    let DevCreateBuffer cb = com(d[0].device, D11_CREATE_BUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.null<D3D11Init>(), mem.addr(b));
    if h < 0 { return GfxError.Failed("CreateBuffer (uniforms, {n} bytes) failed ({hr(h)})"); }
    release(d[0].cb);
    d[0].cb = b;
    d[0].cbSize = n;
}

// d3dTarget makes the render target view of the swapchain's back buffer,
// and the window's depth buffer.
fn d3dTarget(*DevState s, *D3D11 d) : void ! GfxError unsafe {
    var iid = iidTexture2D();
    var buf = mem.null<u8>();
    let SwapGetBuffer gb = com(d[0].swap, 9);
    let h = gb(d[0].swap, 0, mem.addr(iid), mem.addr(buf));
    if h < 0 { return GfxError.Failed("IDXGISwapChain::GetBuffer failed ({hr(h)})"); }
    var rtv = mem.null<u8>();
    let DevCreateView cr = com(d[0].device, D11_CREATE_RTV);
    let h2 = cr(d[0].device, buf, mem.null<u8>(), mem.addr(rtv));
    if h2 < 0 {
        release(buf);
        return GfxError.Failed("CreateRenderTargetView failed ({hr(h2)})");
    }
    d[0].rtv = rtv;
    d[0].backTex = buf;
    if s[0].depth {
        let z = d3dTexture(d, s[0].width, s[0].height, PixelFormat.Depth32F, true, 1, s[0].samples, noBytes())?;
        d[0].depthTex = z.tex;
        d[0].dsv = z.dsv;
        release(z.srv);
    }
    if s[0].samples > 1 {
        let m = d3dTexture(d, s[0].width, s[0].height, PixelFormat.Bgra8, true, 1, s[0].samples, noBytes())?;
        d[0].msaaTex = m.tex;
        d[0].msaaRtv = m.rtv;
    }
}

fn d3dDropTarget(*D3D11 d) unsafe {
    let CtxSetTargets cs = com(d[0].ctx, C11_OM_TARGETS);
    cs(d[0].ctx, 0, mem.null<*u8>(), mem.null<u8>());
    release(d[0].rtv);
    release(d[0].dsv);
    release(d[0].depthTex);
    release(d[0].msaaRtv);
    release(d[0].msaaTex);
    release(d[0].backTex);
    d[0].rtv = mem.null<u8>();
    d[0].dsv = mem.null<u8>();
    d[0].depthTex = mem.null<u8>();
    d[0].msaaRtv = mem.null<u8>();
    d[0].msaaTex = mem.null<u8>();
    d[0].backTex = mem.null<u8>();
}

// ---------------------------------------------------------------- objects

fn d3dBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    let d = d3d11State(s);
    if o.storage { return GfxError.Unavailable("D3D11 cannot bind a vertex or index buffer as a storage buffer (BufferDesc.storage): use a Storage buffer, or Vulkan or D3D12"); }
    if o.usage == BufferUsage.Storage {
        // made on its first bind, with the binding's stride
        let x = mem.cast<D3D11Buf>(calloc(1, sizeof(D3D11Buf)));
        x[0].size = o.size;
        x[0].data = calloc(o.size, 1);
        mem.copy(x[0].data, data.data(), data.len());
        o.be = mem.cast<u8>(x);
        if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
        return;
    }
    let bind = u32(o.usage == BufferUsage.Vertex ? 1 : 2);
    var desc = D3D11BufferDesc { size: u32.wrap(o.size), usage: o.dynamic ? 2 : 1, bind: bind, cpu: o.dynamic ? 65536 : 0, misc: 0, stride: 0 };
    var init = D3D11Init { data: data.data(), pitch: 0, slicePitch: 0 };
    var b = mem.null<u8>();
    let DevCreateBuffer cb = com(d[0].device, D11_CREATE_BUFFER);
    // an immutable buffer's data must cover it
    var padded = mem.null<u8>();
    if !o.dynamic && data.len() < o.size {
        padded = calloc(o.size, 1);
        mem.copy(padded, data.data(), data.len());
        init.data = padded;
    }
    let h = cb(d[0].device, mem.addr(desc), o.dynamic && data.len() == 0 ? mem.null<D3D11Init>() : mem.addr(init), mem.addr(b));
    if !mem.isNull(padded) { free(padded); }
    if h < 0 { return GfxError.Failed("CreateBuffer ({o.size} bytes) failed ({hr(h)})"); }
    let x = mem.cast<D3D11Buf>(calloc(1, sizeof(D3D11Buf)));
    x[0].buf = b;
    x[0].size = o.size;
    o.be = mem.cast<u8>(x);
    if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
}

fn d3dUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Buf>(o[0].be);
    if o[0].usage == BufferUsage.Storage {
        if data.len() > x[0].size {
            // a larger buffer, made again on its next bind
            var size = x[0].size * 2;
            while size < data.len() { size *= 2; }
            d3dDropStorage(x);
            if !mem.isNull(x[0].data) { free(x[0].data); }
            x[0].data = calloc(size, 1);
            x[0].size = size;
            o[0].size = size;
        }
        if mem.isNull(x[0].buf) {
            mem.copy(x[0].data, data.data(), data.len());
            return;
        }
    } else if data.len() > x[0].size {
        var size = x[0].size * 2;
        while size < data.len() { size *= 2; }
        let bind = u32(o[0].usage == BufferUsage.Vertex ? 1 : 2);
        var desc = D3D11BufferDesc { size: u32.wrap(size), usage: 2, bind: bind, cpu: 65536, misc: 0, stride: 0 };
        var b = mem.null<u8>();
        let DevCreateBuffer cb = com(d[0].device, D11_CREATE_BUFFER);
        let h = cb(d[0].device, mem.addr(desc), mem.null<D3D11Init>(), mem.addr(b));
        if h < 0 { panic("gfx: growing a D3D11 buffer to {size} bytes failed ({hr(h)})"); }
        release(x[0].buf);
        x[0].buf = b;
        x[0].size = size;
        o[0].size = size;
    }
    var m = D3D11Mapped { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let CtxMap map = com(d[0].ctx, C11_MAP);
    let h = map(d[0].ctx, x[0].buf, 0, 4, 0, mem.addr(m));        // WRITE_DISCARD
    if h < 0 { panic("gfx: Map of a D3D11 buffer failed ({hr(h)})"); }
    mem.copy(m.data, data.data(), data.len());
    let CtxUnmap unmap = com(d[0].ctx, C11_UNMAP);
    unmap(d[0].ctx, x[0].buf, 0);
}

fn d3dDropBuffer(*DevState s, *BufferObj o) unsafe {
    let x = mem.cast<D3D11Buf>(o[0].be);
    d3dDropStorage(x);
    release(x[0].buf);
    if !mem.isNull(x[0].data) { free(x[0].data); }
    free(o[0].be);
}

// d3dDropStorage releases a storage buffer's D3D11 buffer and views.
fn d3dDropStorage(*D3D11Buf x) unsafe {
    release(x[0].srv);
    release(x[0].uav);
    if x[0].stride > 0 { release(x[0].buf); }
    x[0].srv = mem.null<u8>();
    x[0].uav = mem.null<u8>();
    if x[0].stride > 0 { x[0].buf = mem.null<u8>(); }
    x[0].stride = 0;
}

// d3dStorage returns a storage buffer made with the stride a binding
// reads it with: a structured buffer with a shader resource view, and an
// unordered access view unless it is dynamic.
fn d3dStorage(*DevState s, *D3D11 d, *BufferObj o, int stride, str who) : *D3D11Buf unsafe {
    let x = mem.cast<D3D11Buf>(o[0].be);
    if x[0].stride == stride { return x; }
    if x[0].stride != 0 {
        panic("gfx: {who} reads a storage buffer with {stride}-byte elements; D3D11 made it for {x[0].stride}-byte ones (one element type per storage buffer on D3D11)");
    }
    if x[0].size % stride != 0 { panic("gfx: a {x[0].size}-byte storage buffer is not a whole number of {who}'s {stride}-byte elements"); }
    let dynamic = o[0].dynamic;
    // DYNAMIC (CPU write) and SHADER_RESOURCE, or DEFAULT with UNORDERED_ACCESS too; BUFFER_STRUCTURED
    var desc = D3D11BufferDesc {
        size: u32.wrap(x[0].size), usage: dynamic ? 2 : 0, bind: dynamic ? 8 : 136, cpu: dynamic ? 65536 : 0, misc: 64, stride: u32.wrap(stride),
    };
    var init = D3D11Init { data: x[0].data, pitch: 0, slicePitch: 0 };
    var b = mem.null<u8>();
    let DevCreateBuffer cb = com(d[0].device, D11_CREATE_BUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.addr(init), mem.addr(b));
    if h < 0 { panic("gfx: CreateBuffer (structured, {x[0].size} bytes of {stride}) failed ({hr(h)})"); }
    let count = u32.wrap(x[0].size / stride);
    var vd = D3D11ViewDesc { format: 0, dim: 1, u: [0, count, 0, 0] };      // BUFFER: elements 0..count
    let DevCreateViewDesc sv = com(d[0].device, D11_CREATE_SRV);
    let h2 = sv(d[0].device, b, mem.addr(vd), mem.addr(x[0].srv));
    if h2 < 0 { panic("gfx: CreateShaderResourceView (structured buffer) failed ({hr(h2)})"); }
    if !dynamic {
        let DevCreateViewDesc uv = com(d[0].device, D11_CREATE_UAV);
        let h3 = uv(d[0].device, b, mem.addr(vd), mem.addr(x[0].uav));
        if h3 < 0 { panic("gfx: CreateUnorderedAccessView (structured buffer) failed ({hr(h3)})"); }
    }
    x[0].buf = b;
    x[0].stride = stride;
    if !dynamic {
        free(x[0].data);
        x[0].data = mem.null<u8>();
    }
    x
}

fn d3dReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Buf>(o[0].be);
    let n = o[0].size;
    if mem.isNull(x[0].buf) {
        // a storage buffer no pass has bound yet
        var out = List<u8>.withCapacity(n);
        for k in 0..n { ref out.push(x[0].data[k]); }
        return out;
    }
    var desc = D3D11BufferDesc { size: u32.wrap(x[0].size), usage: 3, bind: 0, cpu: 131072, misc: 0, stride: 0 };     // STAGING, CPU read
    var st = mem.null<u8>();
    let DevCreateBuffer cb = com(d[0].device, D11_CREATE_BUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.null<D3D11Init>(), mem.addr(st));
    if h < 0 { return GfxError.Failed("CreateBuffer (staging) failed ({hr(h)})"); }
    defer release(st);
    let CtxCopy cp = com(d[0].ctx, C11_COPY_RESOURCE);
    cp(d[0].ctx, st, x[0].buf);
    var m = D3D11Mapped { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let CtxMap map = com(d[0].ctx, C11_MAP);
    let r = map(d[0].ctx, st, 0, 1, 0, mem.addr(m));       // READ
    if r < 0 { return GfxError.Failed("Map (staging) failed ({hr(r)})"); }
    var out = List<u8>.withCapacity(n);
    for k in 0..n { ref out.push(m.data[k]); }
    let CtxUnmap unmap = com(d[0].ctx, C11_UNMAP);
    unmap(d[0].ctx, st, 0);
    out
}

// d3dTexture makes a 2D texture with the views its use needs. A
// single-sample depth texture is R32_TYPELESS, viewed as D32_FLOAT to
// draw into and R32_FLOAT to sample; a texture with mips can be a render
// target, for GenerateMips, and gets level 0 of data (GenerateMips makes
// the rest).
fn d3dTexture(*D3D11 d, int w, int h, PixelFormat f, bool target, int mips, int samples, Slice<u8> data) : D3D11Img ! GfxError unsafe {
    let depth = isDepth(f);
    let ms = samples > 1;
    var bind = u32(depth ? 64 : 8);                    // DEPTH_STENCIL, or SHADER_RESOURCE
    if depth && !ms { bind = bind | 8; }               // sampled depth
    if ms && !depth { bind = 0; }
    if (target || mips > 1) && !depth { bind = bind | 32; }    // RENDER_TARGET
    var format = dxgiFormat(f);
    if depth && !ms { format = 39; }                   // R32_TYPELESS
    if ms {
        var u32 levels = 0;
        let DevCheckMsaa cm = com(d[0].device, D11_CHECK_MSAA);
        if cm(d[0].device, dxgiFormat(f), u32.wrap(samples), mem.addr(levels)) < 0 || levels == 0 {
            return GfxError.Invalid("this D3D11 device has no {samples}-sample {f} textures");
        }
    }
    var desc = D3D11TexDesc {
        width: u32.wrap(w), height: u32.wrap(h), mips: u32.wrap(mips), arraySize: 1, format: format, sampleCount: u32.wrap(samples), sampleQuality: 0,
        usage: 0, bind: bind, cpu: 0, misc: mips > 1 ? 1 : 0,       // GENERATE_MIPS
    };
    var init = D3D11Init { data: data.data(), pitch: u32.wrap(w * formatSize(f)), slicePitch: 0 };
    var tex = mem.null<u8>();
    let DevCreateTex2D ct = com(d[0].device, D11_CREATE_TEX2D);
    let withData = data.len() > 0 && mips == 1;
    let r = ct(d[0].device, mem.addr(desc), withData ? mem.addr(init) : mem.null<D3D11Init>(), mem.addr(tex));
    if r < 0 { return GfxError.Failed("CreateTexture2D ({w}x{h} {f}, {mips} levels, {samples} samples) failed ({hr(r)})"); }
    if data.len() > 0 && mips > 1 {
        let CtxUpdate up = com(d[0].ctx, C11_UPDATE);
        up(d[0].ctx, tex, 0, mem.null<u8>(), data.data(), u32.wrap(w * formatSize(f)), 0);
    }
    var img = D3D11Img { tex: tex, srv: mem.null<u8>(), rtv: mem.null<u8>(), dsv: mem.null<u8>() };
    if depth {
        var dd = D3D11ViewDesc { format: 40, dim: ms ? 5 : 3, u: [0, 0, 0, 0] };     // D32_FLOAT, TEXTURE2D (3) or TEXTURE2DMS (5)
        let DevCreateViewDesc cv = com(d[0].device, D11_CREATE_DSV);
        let r2 = cv(d[0].device, tex, mem.addr(dd), mem.addr(img.dsv));
        if r2 < 0 { release(tex); return GfxError.Failed("CreateDepthStencilView failed ({hr(r2)})"); }
        if !ms {
            var sd = D3D11ViewDesc { format: 41, dim: 4, u: [0, 1, 0, 0] };         // R32_FLOAT, TEXTURE2D, mip 0, 1 level
            let DevCreateViewDesc sv = com(d[0].device, D11_CREATE_SRV);
            let r3 = sv(d[0].device, tex, mem.addr(sd), mem.addr(img.srv));
            if r3 < 0 {
                release(img.dsv);
                release(tex);
                return GfxError.Failed("CreateShaderResourceView (depth) failed ({hr(r3)})");
            }
        }
        return img;
    }
    if !ms {
        let DevCreateView sv = com(d[0].device, D11_CREATE_SRV);
        let r3 = sv(d[0].device, tex, mem.null<u8>(), mem.addr(img.srv));
        if r3 < 0 { release(tex); return GfxError.Failed("CreateShaderResourceView failed ({hr(r3)})"); }
    }
    if target {
        let DevCreateView rv = com(d[0].device, D11_CREATE_RTV);
        let r4 = rv(d[0].device, tex, mem.null<u8>(), mem.addr(img.rtv));
        if r4 < 0 {
            release(img.srv);
            release(tex);
            return GfxError.Failed("CreateRenderTargetView failed ({hr(r4)})");
        }
    }
    img
}

fn d3dImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let img = d3dTexture(d, o.width, o.height, o.format, o.renderTarget, o.mipLevels, o.samples, data)?;
    let x = mem.cast<D3D11Img>(calloc(1, sizeof(D3D11Img)));
    x[0] = img;
    o.be = mem.cast<u8>(x);
}

fn d3dUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Img>(o[0].be);
    let CtxUpdate up = com(d[0].ctx, C11_UPDATE);
    up(d[0].ctx, x[0].tex, 0, mem.null<u8>(), data.data(), u32.wrap(o[0].width * formatSize(o[0].format)), 0);
}

fn d3dGenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    let d = d3d11State(s);
    let CtxSetPtr gm = com(d[0].ctx, C11_GENERATE_MIPS);
    gm(d[0].ctx, mem.cast<D3D11Img>(o[0].be)[0].srv);
}

fn d3dDropImage(*DevState s, *ImageObj o) unsafe {
    let x = mem.cast<D3D11Img>(o[0].be);
    release(x[0].srv);
    release(x[0].rtv);
    release(x[0].dsv);
    release(x[0].tex);
    free(o[0].be);
}

fn d3dReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    let d = d3d11State(s);
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    let x = mem.cast<D3D11Img>(o[0].be);
    var desc = D3D11TexDesc {
        width: u32.wrap(o[0].width), height: u32.wrap(o[0].height), mips: 1, arraySize: 1, format: dxgiFormat(o[0].format),
        sampleCount: 1, sampleQuality: 0, usage: 3, bind: 0, cpu: 131072, misc: 0,      // STAGING, CPU read
    };
    var st = mem.null<u8>();
    let DevCreateTex2D ct = com(d[0].device, D11_CREATE_TEX2D);
    let r = ct(d[0].device, mem.addr(desc), mem.null<D3D11Init>(), mem.addr(st));
    if r < 0 { return GfxError.Failed("CreateTexture2D (staging) failed ({hr(r)})"); }
    defer release(st);
    // level 0 (CopyResource needs the same mip count)
    let CtxCopyRegion cp = com(d[0].ctx, C11_COPY_REGION);
    cp(d[0].ctx, st, 0, 0, 0, 0, x[0].tex, 0, mem.null<u8>());
    var m = D3D11Mapped { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let CtxMap map = com(d[0].ctx, C11_MAP);
    let r2 = map(d[0].ctx, st, 0, 1, 0, mem.addr(m));       // READ
    if r2 < 0 { return GfxError.Failed("Map (staging) failed ({hr(r2)})"); }
    let row = o[0].width * formatSize(o[0].format);
    var out = List<u8>.withCapacity(row * o[0].height);
    for y in 0..o[0].height {
        let p = mem.offset(m.data, y * int(m.rowPitch));
        for i in 0..row { ref out.push(p[i]); }
    }
    let CtxUnmap unmap = com(d[0].ctx, C11_UNMAP);
    unmap(d[0].ctx, st, 0);
    out
}

fn d3dSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let wrap = u32(match o.desc.wrap { Clamp => 3, Repeat => 1, Mirror => 2 });
    // MIN_MAG_MIP_POINT 0, MIN_MAG_POINT_MIP_LINEAR 1, MIN_MAG_LINEAR_MIP_POINT 20, MIN_MAG_MIP_LINEAR 21
    let mipLinear = o.desc.mipFilter == MipFilter.Linear;
    let u32 filter = o.desc.filter == Filter.Linear ? (mipLinear ? 21 : 20) : (mipLinear ? 1 : 0);
    var desc = D3D11SamplerDesc {
        filter: filter, u: wrap, v: wrap, w: wrap, lodBias: 0.0, anisotropy: 1, compare: 8,
        border: [0.0, 0.0, 0.0, 0.0], minLod: 0.0, maxLod: o.desc.mipFilter == MipFilter.None ? 0.0 : 3.402823e38,
    };
    var smp = mem.null<u8>();
    let DevCreateState cs = com(d[0].device, D11_CREATE_SAMPLER);
    let r = cs(d[0].device, mem.cast<u8>(mem.addr(desc)), mem.addr(smp));
    if r < 0 { return GfxError.Failed("CreateSamplerState failed ({hr(r)})"); }
    o.be = smp;
}

fn d3dDropSampler(*DevState s, *SamplerObj o) unsafe { release(o[0].be); }

fn d3dShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    o.be = mem.cast<u8>(d3dCode(s, o.code)?);
}

fn d3dDropShader(*DevState s, *ShaderObj o) unsafe { d3dFreeCode(mem.cast<D3DCode>(o[0].be)); }

fn d3dBlendDesc(Blend b) : D3D11RtBlend {
    // ZERO 1, ONE 2, SRC_ALPHA 5, INV_SRC_ALPHA 6; ADD 1
    match b {
        None => D3D11RtBlend { enable: 0, src: 2, dst: 1, op: 1, srcAlpha: 2, dstAlpha: 1, opAlpha: 1, writeMask: 15 },
        Alpha => D3D11RtBlend { enable: 1, src: 5, dst: 6, op: 1, srcAlpha: 2, dstAlpha: 6, opAlpha: 1, writeMask: 15 },
        Premultiplied => D3D11RtBlend { enable: 1, src: 2, dst: 6, op: 1, srcAlpha: 2, dstAlpha: 6, opAlpha: 1, writeMask: 15 },
        Additive => D3D11RtBlend { enable: 1, src: 5, dst: 2, op: 1, srcAlpha: 2, dstAlpha: 2, opAlpha: 1, writeMask: 15 },
    }
}

fn d3dCompare(Compare c) : u32 {
    match c { Never => 1, Less => 2, Equal => 3, LessEqual => 4, Greater => 5, NotEqual => 6, GreaterEqual => 7, Always => 8 }
}

fn d3dTopology(Primitive p) : u32 {
    match p { Points => 1, Lines => 2, LineStrip => 3, Triangles => 4, TriangleStrip => 5 }
}

fn d3dDepthDesc(view PipelineDesc d) : D3DDepthDesc {
    let keep = D3DStencilOp { fail: 1, depthFail: 1, pass: 1, func: 8 };
    let test = d.depthFormat != PixelFormat.None && (d.depthCompare != Compare.Always || d.depthWrite);
    D3DDepthDesc {
        depthEnable: test ? 1 : 0, writeMask: test && d.depthWrite ? 1 : 0, func: d3dCompare(d.depthCompare), stencilEnable: 0,
        readMask: 255, stencilWriteMask: 255, front: keep, back: keep,
    }
}

fn d3dPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let dev = d[0].device;
    let desc = o.desc;
    let p = mem.cast<D3D11Pipe>(calloc(1, sizeof(D3D11Pipe)));
    defer if mem.isNull(o.be) { d3dFreePipe(p); }
    let vs = mem.cast<D3DCode>(s[0].shaders.get(o.vs.id)[0].be);
    if o.compute {
        let DevCreateShader ccs = com(dev, D11_CREATE_CS);
        let r0 = ccs(dev, vs[0].code, vs[0].size, mem.null<u8>(), mem.addr(p[0].cs));
        if r0 < 0 { return GfxError.Failed("CreateComputeShader ({desc.vertex.name}) failed ({hr(r0)})"); }
        o.be = mem.cast<u8>(p);
        return;
    }
    let fs = mem.cast<D3DCode>(s[0].shaders.get(o.fs.id)[0].be);
    let DevCreateShader cvs = com(dev, D11_CREATE_VS);
    let r1 = cvs(dev, vs[0].code, vs[0].size, mem.null<u8>(), mem.addr(p[0].vs));
    if r1 < 0 { return GfxError.Failed("CreateVertexShader ({desc.vertex.name}) failed ({hr(r1)})"); }
    let DevCreateShader cps = com(dev, D11_CREATE_PS);
    let r2 = cps(dev, fs[0].code, fs[0].size, mem.null<u8>(), mem.addr(p[0].ps));
    if r2 < 0 { return GfxError.Failed("CreatePixelShader ({desc.fragment.name}) failed ({hr(r2)})"); }
    if desc.vertex.attrCount > 0 {
        var [16]D3DInputElement elems;
        let n = d3dInputLayout(desc.vertex, mem.cast<D3DInputElement>(mem.addr(elems)));
        let DevCreateLayout cl = com(dev, D11_CREATE_LAYOUT);
        let r3 = cl(dev, mem.cast<D3DInputElement>(mem.addr(elems)), u32.wrap(n), vs[0].code, vs[0].size, mem.addr(p[0].layout));
        if r3 < 0 { return GfxError.Failed("CreateInputLayout ({desc.vertex.name}) failed ({hr(r3)})"); }
    }
    var [8]D3D11RtBlend rts;
    rts[0] = d3dBlendDesc(desc.blend);
    var bd = D3D11BlendDesc { alphaToCoverage: 0, independent: 0, rt: rts };
    let DevCreateState cb = com(dev, D11_CREATE_BLEND);
    let r4 = cb(dev, mem.cast<u8>(mem.addr(bd)), mem.addr(p[0].blend));
    if r4 < 0 { return GfxError.Failed("CreateBlendState failed ({hr(r4)})"); }
    var rd = D3D11RasterDesc {
        fill: 3, cull: match desc.cull { None => 1, Front => 2, Back => 3 }, frontCcw: desc.frontFace == Winding.Ccw ? 1 : 0,
        depthBias: 0, depthBiasClamp: 0.0, slopeBias: 0.0, depthClip: 1, scissor: 1, multisample: desc.samples > 1 ? 1 : 0, aaLines: 0,
    };
    let DevCreateState cr = com(dev, D11_CREATE_RASTER);
    let r5 = cr(dev, mem.cast<u8>(mem.addr(rd)), mem.addr(p[0].raster));
    if r5 < 0 { return GfxError.Failed("CreateRasterizerState failed ({hr(r5)})"); }
    var dd = d3dDepthDesc(desc);
    let DevCreateState cd = com(dev, D11_CREATE_DEPTH);
    let r6 = cd(dev, mem.cast<u8>(mem.addr(dd)), mem.addr(p[0].depth));
    if r6 < 0 { return GfxError.Failed("CreateDepthStencilState failed ({hr(r6)})"); }
    p[0].topology = d3dTopology(desc.primitive);
    p[0].indexFormat = desc.indexType == IndexType.U16 ? 57 : 42;
    p[0].nbuffers = int(desc.vertex.bufferCount);
    for i in 0..p[0].nbuffers { p[0].strides[i] = u32.wrap(desc.vertex.buffers[i].stride); }
    o.be = mem.cast<u8>(p);
}

fn d3dFreePipe(*D3D11Pipe p) unsafe {
    release(p[0].vs);
    release(p[0].ps);
    release(p[0].cs);
    release(p[0].layout);
    release(p[0].blend);
    release(p[0].raster);
    release(p[0].depth);
    free(mem.cast<u8>(p));
}

fn d3dDropPipeline(*DevState s, *PipelineObj o) unsafe { d3dFreePipe(mem.cast<D3D11Pipe>(o[0].be)); }

fn d3dBindings(*DevState s, ref BindingsObj o) : void ! GfxError {}
fn d3dDropBindings(*DevState s, *BindingsObj o) {}

// ---------------------------------------------------------------- passes

fn d3dBegin(*DevState s, ref PassRec rec) : bool unsafe {
    let d = d3d11State(s);
    if rec.compute || rec.desc.color.id != 0 { return true; }
    if s[0].resized {
        s[0].resized = false;
        d3dDropTarget(d);
        let SwapResize rs = com(d[0].swap, 13);
        if rs(d[0].swap, 0, u32.wrap(s[0].width), u32.wrap(s[0].height), 0, 0) < 0 { return false; }
        match d3dTarget(s, d) { Ok => {}, Err(e) => { return false; } }
    }
    !mem.isNull(d[0].rtv)
}

fn d3dEnd(*DevState s, *PassRec rec) unsafe {
    let d = d3d11State(s);
    let ctx = d[0].ctx;
    let desc = rec[0].desc;
    // unbind textures first: a target may have been sampled, or a storage
    // buffer read by an earlier stage may be written now
    var [16]*u8 nulls;
    let CtxSetViews psr = com(ctx, C11_PS_SRV);
    psr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let CtxSetViews vsr = com(ctx, C11_VS_SRV);
    vsr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let CtxSetViews csr = com(ctx, C11_CS_SRV);
    csr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let CtxSetTargets st = com(ctx, C11_OM_TARGETS);
    var rtv = d[0].rtv;
    var dsv = d[0].dsv;
    var resolveFrom = mem.null<u8>();
    var resolveTo = mem.null<u8>();
    var u32 resolveFormat = 0;
    if rec[0].compute {
        st(ctx, 0, mem.null<*u8>(), mem.null<u8>());
    } else {
        if desc.color.id != 0 {
            let co = s[0].images.get(desc.color.id);
            rtv = mem.cast<D3D11Img>(co[0].be)[0].rtv;
            dsv = mem.null<u8>();
            if desc.resolve.id != 0 {
                resolveFrom = mem.cast<D3D11Img>(co[0].be)[0].tex;
                resolveTo = mem.cast<D3D11Img>(s[0].images.get(desc.resolve.id)[0].be)[0].tex;
                resolveFormat = dxgiFormat(co[0].format);
            }
        } else if s[0].samples > 1 {
            rtv = d[0].msaaRtv;
            resolveFrom = d[0].msaaTex;
            resolveTo = d[0].backTex;
            resolveFormat = 87;
        }
        if desc.depth.id != 0 { dsv = mem.cast<D3D11Img>(s[0].images.get(desc.depth.id)[0].be)[0].dsv; }
        var target = rtv;
        st(ctx, 1, mem.addr(target), dsv);
        if desc.action == LoadAction.Clear {
            var c = desc.clear;
            let CtxClearRtv cl = com(ctx, C11_CLEAR_RTV);
            cl(ctx, rtv, mem.addr(c));
            if !mem.isNull(dsv) {
                let CtxClearDsv cz = com(ctx, C11_CLEAR_DSV);
                cz(ctx, dsv, 1, desc.clearDepth, 0);
            }
        }
    }

    // the pass's uniforms, copied in one write-discard map before the
    // draws that read them
    let need = passUniformBytes(s, rec);
    if need > 0 {
        if need > d[0].cbSize { d3dGrowUniforms(d, need).expect("gfx: D3D11 uniform buffer"); }
        var m = D3D11Mapped { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
        let CtxMap map = com(ctx, C11_MAP);
        let r = map(ctx, d[0].cb, 0, 4, 0, mem.addr(m));
        if r < 0 { panic("gfx: Map of the D3D11 uniform buffer failed ({hr(r)})"); }
        var at = 0;
        for k in 0..passStreams(rec) { at = copyUniforms(passStream(s, rec, k), m.data, at, 256); }
        let CtxUnmap unmap = com(ctx, C11_UNMAP);
        unmap(ctx, d[0].cb, 0);
    }
    var used = 0;
    for k in 0..passStreams(rec) {
        d3dReplay(s, d, rec, passStream(s, rec, k), ref used);
    }
    if rec[0].compute {
        // what the dispatches wrote may be bound as vertex buffers or read next
        let CtxSetUavs su = com(ctx, C11_CS_UAV);
        su(ctx, 0, 8, mem.cast<*u8>(mem.addr(nulls)), mem.null<u32>());
    }
    if !mem.isNull(resolveFrom) {
        let CtxResolve rs = com(ctx, C11_RESOLVE);
        rs(ctx, resolveTo, 0, resolveFrom, 0, resolveFormat);
    }
}

// d3dReplay replays a stream's commands on the immediate context; its
// uniforms are in the uniform buffer from offset used on.
fn d3dReplay(*DevState s, *D3D11 d, *PassRec rec, *EncState e, ref int used) unsafe {
    let ctx = d[0].ctx;
    let compute = rec[0].compute;
    let w = rec[0].width;
    let h = rec[0].height;
    let CtxSetViewports sv = com(ctx, C11_RS_VIEWPORTS);
    let CtxSetScissors ss = com(ctx, C11_RS_SCISSORS);
    if !compute {
        var vp = D3DViewport { x: 0.0, y: 0.0, width: f32(w), height: f32(h), minDepth: 0.0, maxDepth: 1.0 };
        sv(ctx, 1, mem.addr(vp));
        var sc = D3DRect { left: 0, top: 0, right: i32.wrap(w), bottom: i32.wrap(h) };
        ss(ctx, 1, mem.addr(sc));
    }

    let CtxSetCbs1 vcb = com(d[0].ctx1, C11_VS_CBS1);
    let CtxSetCbs1 pcb = com(d[0].ctx1, C11_PS_CBS1);
    let CtxSetCbs1 ccb = com(d[0].ctx1, C11_CS_CBS1);
    let CtxDrawInst draw = com(ctx, C11_DRAW_INSTANCED);
    let CtxDrawIdxInst drawIdx = com(ctx, C11_DRAW_INDEXED_INSTANCED);
    let CtxDispatch dispatch = com(ctx, C11_DISPATCH);
    var po = mem.null<PipelineObj>();
    var p = mem.null<D3D11Pipe>();
    var u32 pipeId = 0;
    var bo = mem.null<BindingsObj>();
    var u32 bindId = 0;
    var unifDirty = true;
    var texDirty = true;
    var ibDirty = true;
    var [16]u32 unif;       // in 16-byte constants
    var [16]u32 unifSize;
    var cb = d[0].cb;
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH {
            if op == OP_DISPATCH && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if op != OP_DISPATCH && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            if unifDirty {
                for k in 0..po[0].nuniforms {
                    let u = po[0].uniforms[k];
                    var first = unif[u.slot];
                    var count = unifSize[u.slot];
                    if compute { ccb(ctx, u32.wrap(u.hlsl), 1, mem.addr(cb), mem.addr(first), mem.addr(count)); }
                    else if u.stage == 0 { vcb(ctx, u32.wrap(u.hlsl), 1, mem.addr(cb), mem.addr(first), mem.addr(count)); }
                    else { pcb(ctx, u32.wrap(u.hlsl), 1, mem.addr(cb), mem.addr(first), mem.addr(count)); }
                }
                unifDirty = false;
            }
            if texDirty {
                d3dBindTextures(s, d, po, bo);
                texDirty = false;
            }
            if op == OP_DRAW {
                draw(ctx, words[i + 2], words[i + 3], words[i + 1], 0);
                i += 4;
            } else if op == OP_DISPATCH {
                dispatch(ctx, words[i + 1], words[i + 2], words[i + 3]);
                i += 4;
            } else {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                if ibDirty {
                    let ib = s[0].buffers.get(bo[0].index.id);
                    if mem.isNull(ib) { panic("gfx: bindings use a destroyed index buffer"); }
                    let CtxSetIb sib = com(ctx, C11_IA_IB);
                    sib(ctx, mem.cast<D3D11Buf>(ib[0].be)[0].buf, p[0].indexFormat, u32.wrap(bo[0].indexOffset));
                    ibDirty = false;
                }
                drawIdx(ctx, words[i + 1], words[i + 4], words[i + 2], i32.wrap(int(words[i + 3])), 0);
                i += 5;
            }
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            let padded = (size + 255) & -256;
            if slot < 16 {
                unif[slot] = u32.wrap(used / 16);
                unifSize[slot] = u32.wrap(padded / 16);
            }
            used += padded;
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
                p = mem.cast<D3D11Pipe>(po[0].be);
                pipeId = id;
                if compute {
                    let CtxSetShader scs = com(ctx, C11_CS_SHADER);
                    scs(ctx, p[0].cs, mem.null<*u8>(), 0);
                } else {
                    if po[0].desc.colorFormat != rec[0].colorFormat || po[0].desc.depthFormat != rec[0].depthFormat {
                        panic("gfx: the pipeline draws {po[0].desc.colorFormat}/{po[0].desc.depthFormat}; the pass has {rec[0].colorFormat}/{rec[0].depthFormat}");
                    }
                    if po[0].desc.samples != rec[0].samples {
                        panic("gfx: the pipeline draws with {po[0].desc.samples} samples; the pass has {rec[0].samples}");
                    }
                    let CtxSetShader svs = com(ctx, C11_VS_SHADER);
                    svs(ctx, p[0].vs, mem.null<*u8>(), 0);
                    let CtxSetShader sps = com(ctx, C11_PS_SHADER);
                    sps(ctx, p[0].ps, mem.null<*u8>(), 0);
                    let CtxSetPtr sl = com(ctx, C11_IA_LAYOUT);
                    sl(ctx, p[0].layout);
                    let CtxSetU32 tp = com(ctx, C11_IA_TOPOLOGY);
                    tp(ctx, p[0].topology);
                    let CtxSetBlend sb = com(ctx, C11_OM_BLEND);
                    sb(ctx, p[0].blend, mem.null<f32>(), 4294967295);
                    let CtxSetDepth sd = com(ctx, C11_OM_DEPTH);
                    sd(ctx, p[0].depth, 0);
                    let CtxSetPtr sr = com(ctx, C11_RS_STATE);
                    sr(ctx, p[0].raster);
                    if !mem.isNull(bo) { d3dBindVertexBuffers(s, d, p, bo); }
                }
                unifDirty = true;
                texDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_BINDINGS {
            let id = words[i + 1];
            if id != bindId {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                if !mem.isNull(p) && !compute { d3dBindVertexBuffers(s, d, p, bo); }
                texDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), w, h);
                var x = D3DRect { left: i32.wrap(r.x), top: i32.wrap(r.y), right: i32.wrap(r.x + r.w), bottom: i32.wrap(r.y + r.h) };
                ss(ctx, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                let r = wordRect(words, i);
                var x = D3DViewport { x: f32(r.x), y: f32(r.y), width: f32(r.w), height: f32(r.h), minDepth: 0.0, maxDepth: 1.0 };
                sv(ctx, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_SORT_KEY {
            i += 2;
        } else {
            panic("gfx: corrupt command stream (op {op})");
        }
    }
}

// d3dBindVertexBuffers binds the bindings' vertex buffers with the
// pipeline's strides.
fn d3dBindVertexBuffers(*DevState s, *D3D11 d, *D3D11Pipe p, *BindingsObj bo) unsafe {
    let n = bo[0].nvertex;
    if n == 0 { return; }
    var [8]*u8 bufs;
    var [8]u32 strides;
    var [8]u32 offs;
    for k in 0..n {
        let b = s[0].buffers.get(bo[0].vertex[k].id);
        if mem.isNull(b) { panic("gfx: bindings use a destroyed vertex buffer"); }
        bufs[k] = mem.cast<D3D11Buf>(b[0].be)[0].buf;
        strides[k] = p[0].strides[k];
        offs[k] = u32.wrap(bo[0].vertexOffsets[k]);
    }
    let CtxSetVbs sv = com(d[0].ctx, C11_IA_VBS);
    sv(d[0].ctx, 0, u32.wrap(n), mem.cast<*u8>(mem.addr(bufs)), mem.cast<u32>(mem.addr(strides)), mem.cast<u32>(mem.addr(offs)));
}

// d3dBindTextures binds the images, samplers and storage buffers each
// stage reads (and a compute stage writes), at their registers.
fn d3dBindTextures(*DevState s, *D3D11 d, *PipelineObj po, *BindingsObj bo) unsafe {
    let ctx = d[0].ctx;
    if po[0].compute {
        // a buffer an earlier dispatch wrote may be read now: D3D11 nulls
        // a shader resource view whose buffer is still bound for writing
        var [8]*u8 nulls;
        let CtxSetUavs su = com(ctx, C11_CS_UAV);
        su(ctx, 0, 8, mem.cast<*u8>(mem.addr(nulls)), mem.null<u32>());
    }
    for stage in 0..po[0].stageCount() {
        let code = po[0].stageCode(stage);
        let srvSlot = po[0].compute ? C11_CS_SRV : stage == 0 ? C11_VS_SRV : C11_PS_SRV;
        let smpSlot = po[0].compute ? C11_CS_SAMPLERS : stage == 0 ? C11_VS_SAMPLERS : C11_PS_SAMPLERS;
        var nstore = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            let k = int(b.slot);
            if b.kind == ShaderBindingKind.Texture {
                if mem.isNull(bo) || k >= bo[0].nimages { panic("gfx: {code.name} reads texture {k}, and the bindings have no image {k}"); }
                let io = s[0].images.get(bo[0].images[k].id);
                if mem.isNull(io) { panic("gfx: bindings use a destroyed image"); }
                var srv = mem.cast<D3D11Img>(io[0].be)[0].srv;
                let CtxSetViews set = com(ctx, srvSlot);
                set(ctx, u32.wrap(b.hlsl), 1, mem.addr(srv));
            } else if b.kind == ShaderBindingKind.Sampler {
                if mem.isNull(bo) || k >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {k}, and the bindings have no sampler {k}"); }
                let so = s[0].samplers.get(bo[0].samplers[k].id);
                if mem.isNull(so) { panic("gfx: bindings use a destroyed sampler"); }
                var smp = so[0].be;
                let CtxSetViews set = com(ctx, smpSlot);
                set(ctx, u32.wrap(b.hlsl), 1, mem.addr(smp));
            } else if b.kind == ShaderBindingKind.Storage || b.kind == ShaderBindingKind.StorageReadOnly {
                let write = b.kind == ShaderBindingKind.Storage;
                let bo2 = storageBuffer(s, bo, nstore, write, code.name);
                let x = d3dStorage(s, d, bo2, int(b.size), code.name);
                if write {
                    var uav = x[0].uav;
                    let CtxSetUavs su = com(ctx, C11_CS_UAV);
                    su(ctx, u32.wrap(b.hlsl), 1, mem.addr(uav), mem.null<u32>());
                } else {
                    var srv = x[0].srv;
                    let CtxSetViews set = com(ctx, srvSlot);
                    set(ctx, u32.wrap(b.hlsl), 1, mem.addr(srv));
                }
                nstore += 1;
            }
        }
    }
}

// d3dThrottle keeps two frames in flight, as the other backends do: a
// device with no swapchain has nothing else holding the CPU back, and
// the driver would queue frames (and rename the uniform buffer) without
// end.
fn d3dThrottle(*D3D11 d) unsafe {
    let f = d[0].slot;
    if !d[0].queried[f] { return; }
    let CtxGetData gd = com(d[0].ctx, C11_GET_DATA);
    var u32 done = 0;
    while gd(d[0].ctx, d[0].frameQueries[f], mem.cast<u8>(mem.addr(done)), 4, 0) == 1 {}
    d[0].queried[f] = false;
}

fn d3dCommit(*DevState s) unsafe {
    let d = d3d11State(s);
    let f = d[0].slot;
    let CtxSetPtr end = com(d[0].ctx, C11_END);
    if !mem.isNull(d[0].disjoint[0]) {
        end(d[0].ctx, d[0].stamps[f * 2 + 1]);
        end(d[0].ctx, d[0].disjoint[f]);
        d[0].timed[f] = true;
    }
    end(d[0].ctx, d[0].frameQueries[f]);
    d[0].queried[f] = true;
    d[0].slot = 1 - f;
    if !mem.isNull(d[0].swap) {
        let SwapPresent p = com(d[0].swap, 8);
        p(d[0].swap, s[0].vsync ? 1 : 0, 0);
    }
    d3dThrottle(d);
    d3dReadTiming(s, d, d[0].slot);
    d3dStartTiming(d);
}

fn d3dClose(*DevState s) unsafe {
    let d = d3d11State(s);
    if mem.isNull(mem.cast<u8>(d)) { return; }
    d3dDropAll(s);
    if !mem.isNull(d[0].ctx) {
        let CtxClearState cs = com(d[0].ctx, C11_CLEAR_STATE);
        cs(d[0].ctx);
    }
    release(d[0].cb);
    release(d[0].frameQueries[0]);
    release(d[0].frameQueries[1]);
    for k in 0..2 { release(d[0].disjoint[k]); }
    for k in 0..4 { release(d[0].stamps[k]); }
    release(d[0].msaaRtv);
    release(d[0].msaaTex);
    release(d[0].backTex);
    release(d[0].rtv);
    release(d[0].dsv);
    release(d[0].depthTex);
    release(d[0].swap);
    release(d[0].ctx1);
    release(d[0].ctx);
    release(d[0].device);
    free(mem.cast<u8>(d));
}

fn d3dDropAll(*DevState s) unsafe {
    if mem.isNull(s[0].be) { return; }
    for i in 0..s[0].pipelines.used {
        let id = s[0].pipelines.idAt(i);
        if id != 0 { d3dDropPipeline(s, s[0].pipelines.get(id)); }
    }
    for i in 0..s[0].shaders.used {
        let id = s[0].shaders.idAt(i);
        if id != 0 { d3dDropShader(s, s[0].shaders.get(id)); }
    }
    for i in 0..s[0].samplers.used {
        let id = s[0].samplers.idAt(i);
        if id != 0 { d3dDropSampler(s, s[0].samplers.get(id)); }
    }
    for i in 0..s[0].images.used {
        let id = s[0].images.idAt(i);
        if id != 0 { d3dDropImage(s, s[0].images.get(id)); }
    }
    for i in 0..s[0].buffers.used {
        let id = s[0].buffers.idAt(i);
        if id != 0 { d3dDropBuffer(s, s[0].buffers.get(id)); }
    }
}
