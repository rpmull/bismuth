// The Direct3D 11 backend: d3d11.dll loaded at run time, COM methods
// called through their vtable slots as `extern c fn` values (the object
// pointer first, as COM's x64 convention is the C one). A flip-model
// swapchain (FLIP_DISCARD, three BGRA8 buffers); the hardware driver first,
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
// Structured buffers cannot be vertex or index buffers, so a vertex or
// index buffer made with BufferDesc.storage is two here: the structured
// buffer shaders read and write (made on its first bind, as a Storage
// buffer's, its size rounded up to whole elements) and a DEFAULT vertex
// or index buffer draws read, which each dispatch that writes the
// structured one copies it into, and update() writes as well. Mip levels come from GenerateMips, MSAA
// targets are resolved with ResolveSubresource at the pass's end, and
// depth images are R32_TYPELESS, so that they can be sampled as R32_FLOAT.
//
// The layouts, constants, IIDs and vtable slots are std.os.windows.d3d11's
// and std.os.windows.dxgi's: the interface pointers here are raw (in
// calloc'd state, released by hand), so the calls go through those
// modules' function types and slot constants with com(), not their
// wrappers.

// DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING and DXGI_PRESENT_ALLOW_TEARING: a
// windowed flip-model swap chain presents at the display's rate even with
// sync interval 0 unless it may tear (Windows 10 1607 and later)
const u32 D11_SWAP_ALLOW_TEARING = 2048;
const u32 D11_PRESENT_ALLOW_TEARING = 512;

struct D3D11 {
    *u8 device;
    u32 swapFlags;      // the swap chain's flags (ResizeBuffers passes them again)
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
    bool stampDue;         // the frame's first timestamp waits for its first pass
    [2]**u8 occQueries;    // occlusion queries: MAX_QUERY_BEGINS per frame in flight, each made on its first begin
    [2]QueryUses occ;      // each frame slot's begins
    [16]*u8 written;       // the D3D11Bufs of BufferDesc.storage buffers the bound compute bindings write
    int nwritten;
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
    *u8 args;            // an indirect buffer's arguments, copied here before each indirect draw (RESOURCE_MISC_DRAWINDIRECT_ARGS)
    *u8 ia;              // a BufferDesc.storage vertex or index buffer's: the buffer draws read (buf is its structured buffer)
    bool stale;          // a dispatch wrote buf since ia was last copied from it
}

// d3dIa is the D3D11 buffer draws read of a vertex or index buffer. A
// BufferDesc.storage buffer's is brought up to date here, on its first
// read since a dispatch wrote its structured buffer: one copy however
// many dispatches wrote it, and none for one only shaders read.
fn d3dIa(*D3D11 d, *u8 be) : *u8 unsafe {
    let x = mem.cast<D3D11Buf>(be);
    if mem.isNull(x[0].ia) { return x[0].buf; }
    if x[0].stale {
        // d3dStorage made the two the same size
        let d3d11.CopyResourceFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYRESOURCE);
        cp(d[0].ctx, x[0].ia, x[0].buf);
        x[0].stale = false;
    }
    x[0].ia
}

struct D3D11Img {
    *u8 tex;
    *u8 srv;
    *u8 rtv;
    *u8 dsv;
    int layers;
    **u8 lviews;         // a layered render target's: an RTV (or DSV) of each layer's level 0
    *u8 uav;             // a storage image's unordered access view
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

fn d3d11State(*DevState s) : *D3D11 unsafe { mem.cast<D3D11>(s[0].be) }

fn d3dOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    if !s[0].headless && n.kind != window.NATIVE_WIN32 { return GfxError.Unavailable("D3D11 needs a Win32 window"); }
    let libm = dl.open("d3d11.dll");
    if libm == null { return GfxError.Unavailable("d3d11.dll is not there"); }
    let lib = libm;
    var [2]i32 levels;
    levels[0] = i32(d3d11.FEATURE_LEVEL_11_0);
    levels[1] = i32(d3d11.FEATURE_LEVEL_10_0);
    let none = mem.null<u8>();
    var swap = none;
    var dev = none;
    var ctx = none;
    var i32 got = 0;
    var warp = false;
    var u32 swapFlags = 0;
    // BGRA support, and the debug layer when asked for (it needs the SDK
    // layers). SINGLETHREADED drops the device's own locking: std.gfx
    // calls D3D11 from one thread at a time (objects, passes and commit;
    // encoders never call it, and passes are replayed on one thread), as
    // bgfx's device does. With a thread-safe device, creating and
    // releasing a 4 KB buffer took 23 us on a Ryzen 5600U's Radeon
    // driver, against 5 us without (#587).
    var u32 flags = u32(d3d11.CREATE_DEVICE_BGRA_SUPPORT | d3d11.CREATE_DEVICE_SINGLETHREADED);
    if s[0].debug { flags = flags | u32(d3d11.CREATE_DEVICE_DEBUG); }
    var res = 0;
    if s[0].headless {
        let createp = lib.sym("D3D11CreateDevice");
        if mem.isNull(createp) { return GfxError.Unavailable("d3d11.dll has no D3D11CreateDevice"); }
        let create = core.bitcast<d3d11.CreateDeviceFn>(createp);
        res = int(create(none, i32(d3d11.DRIVER_TYPE_HARDWARE), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        if res < 0 && (flags & u32(d3d11.CREATE_DEVICE_DEBUG)) != 0 {
            flags = flags & ~u32(d3d11.CREATE_DEVICE_DEBUG);
            res = int(create(none, i32(d3d11.DRIVER_TYPE_HARDWARE), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        if res < 0 {
            warp = true;
            res = int(create(none, i32(d3d11.DRIVER_TYPE_WARP), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
    } else {
        let createp = lib.sym("D3D11CreateDeviceAndSwapChain");
        if mem.isNull(createp) { return GfxError.Unavailable("d3d11.dll has no D3D11CreateDeviceAndSwapChain"); }
        let create = core.bitcast<d3d11.CreateDeviceAndSwapChainFn>(createp);
        var desc = dxgi.SwapChainDesc {
            bufferDesc: dxgi.ModeDesc {
                width: u32.wrap(s[0].width), height: u32.wrap(s[0].height), refreshRate: dxgi.Rational { numerator: 0, denominator: 1 },
                format: u32(dxgi.FORMAT_B8G8R8A8_UNORM), scanlineOrdering: 0, scaling: 0,
            },
            sampleDesc: dxgi.SampleDesc { count: 1, quality: 0 },
            bufferUsage: u32(dxgi.USAGE_RENDER_TARGET_OUTPUT),
            bufferCount: 3, outputWindow: n.window, windowed: 1,
            swapEffect: u32(dxgi.SWAP_EFFECT_FLIP_DISCARD),
            flags: D11_SWAP_ALLOW_TEARING,
        };
        // D3D_DRIVER_TYPE_HARDWARE, then WARP
        res = int(create(none, i32(d3d11.DRIVER_TYPE_HARDWARE), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(desc),
            mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        if res < 0 {
            // a system without tearing support refuses the flag: without it
            desc.flags = 0;
            res = int(create(none, i32(d3d11.DRIVER_TYPE_HARDWARE), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(desc),
                mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        if res < 0 && (flags & u32(d3d11.CREATE_DEVICE_DEBUG)) != 0 {
            flags = flags & ~u32(d3d11.CREATE_DEVICE_DEBUG);
            res = int(create(none, i32(d3d11.DRIVER_TYPE_HARDWARE), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(desc),
                mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        if res < 0 {
            warp = true;
            res = int(create(none, i32(d3d11.DRIVER_TYPE_WARP), none, flags, mem.cast<i32>(mem.addr(levels)), 2, u32(d3d11.SDK_VERSION), mem.addr(desc),
                mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx)));
        }
        swapFlags = desc.flags;
    }
    if res == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
        return GfxError.Unavailable("D3D11 cannot present here (HRESULT 0x887a0022): a service or ssh session has no desktop");
    }
    if res < 0 { return GfxError.Failed("D3D11CreateDevice failed (HRESULT {hr(i32.wrap(res))})"); }
    let d = mem.cast<D3D11>(calloc(1, sizeof(D3D11)));
    d[0].device = dev;
    d[0].ctx = ctx;
    d[0].swap = swap;
    d[0].warp = warp;
    d[0].swapFlags = swapFlags;
    s[0].be = mem.cast<u8>(d);
    s[0].swapFormat = s[0].headless ? PixelFormat.Rgba8 : PixelFormat.Bgra8;
    s[0].adapter = d3dAdapterName(dev, warp);
    d[0].ctx1 = query(ctx, d3d11.IID_ID3D11DEVICECONTEXT1);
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
    var qd = d3d11.QueryDesc { query: u32(d3d11.QUERY_EVENT), miscFlags: 0 };
    let d3d11.CreateQueryFn cq = com(d[0].device, d3d11.ID3D11DEVICE_CREATEQUERY);
    for f in 0..2 {
        let h = cq(d[0].device, mem.addr(qd), mem.addr(d[0].frameQueries[f]));
        if h < 0 { return GfxError.Failed("CreateQuery (event) failed ({hr(h)})"); }
    }
    if s[0].timing {
        var dq = d3d11.QueryDesc { query: u32(d3d11.QUERY_TIMESTAMP_DISJOINT), miscFlags: 0 };
        var tq = d3d11.QueryDesc { query: u32(d3d11.QUERY_TIMESTAMP), miscFlags: 0 };
        for f in 0..2 {
            let h = cq(d[0].device, mem.addr(dq), mem.addr(d[0].disjoint[f]));
            if h < 0 { return GfxError.Failed("CreateQuery (timestamp disjoint) failed ({hr(h)})"); }
        }
        for k in 0..4 {
            let h = cq(d[0].device, mem.addr(tq), mem.addr(d[0].stamps[k]));
            if h < 0 { return GfxError.Failed("CreateQuery (timestamp) failed ({hr(h)})"); }
        }
        d3dStartTiming(d);
    }
    if !s[0].headless { d3dTarget(s, d)?; }
}

// d3dStartTiming opens the GPU timing of the frame now starting; its
// first timestamp waits for the frame's first pass (d3dStamp).
fn d3dStartTiming(*D3D11 d) unsafe {
    if mem.isNull(d[0].disjoint[0]) { return; }
    let f = d[0].slot;
    let d3d11.SetObjectFn begin = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_BEGIN);
    begin(d[0].ctx, d[0].disjoint[f]);
    d[0].stampDue = true;
}

// d3dStamp writes the frame's first timestamp, before its first pass (or
// at the commit of a frame with none). Written when the frame started, it
// ran as soon as the GPU finished the frame before whenever the driver
// flushed the immediate context ahead of the passes, so a CPU-bound
// frame's time held the GPU's wait for them: its CPU time (cobalt's crowd,
// #682: 19.7 ms, of which the passes took 14.4). Vulkan's and Direct3D 12's
// timestamps are in the frame's command list, submitted at commit, and
// leave that wait out as this does. Updates and copies outside passes
// that run before the first pass are not counted.
fn d3dStamp(*D3D11 d) unsafe {
    if !d[0].stampDue { return; }
    d[0].stampDue = false;
    let d3d11.SetObjectFn end = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_END);
    end(d[0].ctx, d[0].stamps[d[0].slot * 2]);
}

// d3dReadTiming reads slot f's frame time once the GPU is done with it.
fn d3dReadTiming(*DevState s, *D3D11 d, int f) unsafe {
    if !d[0].timed[f] { return; }
    d[0].timed[f] = false;
    let d3d11.GetDataFn gd = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_GETDATA);
    var dj = d3d11.QueryDataTimestampDisjoint {};
    while gd(d[0].ctx, d[0].disjoint[f], mem.cast<u8>(mem.addr(dj)), 16, 0) == 1 {}
    var u64 t0 = 0;
    var u64 t1 = 0;
    while gd(d[0].ctx, d[0].stamps[f * 2], mem.cast<u8>(mem.addr(t0)), 8, 0) == 1 {}
    while gd(d[0].ctx, d[0].stamps[f * 2 + 1], mem.cast<u8>(mem.addr(t1)), 8, 0) == 1 {}
    if dj.disjoint != 0 || dj.frequency == 0 || t1 < t0 { return; }
    s[0].gpuMs = f64(t1 - t0) * 1000.0 / f64(dj.frequency);
}

// d3dAdapterName asks DXGI for the adapter's description.
fn d3dAdapterName(*u8 dev, bool warp) : str unsafe {
    let fallback = warp ? "Microsoft Basic Render Driver (WARP)" : "Direct3D 11 device";
    let dx = query(dev, dxgi.IID_IDXGIDEVICE);
    if mem.isNull(dx) { return fallback; }
    var ad = mem.null<u8>();
    let dxgi.GetAdapterFn ga = com(dx, dxgi.IDXGIDEVICE_GETADAPTER);
    let ok = ga(dx, mem.addr(ad)) >= 0;
    release(dx);
    if !ok { return fallback; }
    // zeroed past the struct, so a Description of all 128 WCHARs still ends
    let desc = mem.cast<dxgi.AdapterDesc>(calloc(1, 512));
    defer free(mem.cast<u8>(desc));
    let dxgi.AdapterGetDescFn gd = com(ad, dxgi.IDXGIADAPTER_GETDESC);
    let got = gd(ad, desc) >= 0;
    release(ad);
    if !got { return fallback; }
    wideStr(mem.cast<u16>(desc), fallback)
}

fn d3dGrowUniforms(*D3D11 d, int size) : void ! GfxError unsafe {
    var n = d[0].cbSize * 2;
    if n < size { n = size; }
    if n > 65536 * 16 * 16 { n = n; }
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(n), usage: u32(d3d11.USAGE_DYNAMIC), bindFlags: u32(d3d11.BIND_CONSTANT_BUFFER), cpuAccessFlags: u32(d3d11.CPU_ACCESS_WRITE),
        miscFlags: 0, structureByteStride: 0,
    };
    var b = mem.null<u8>();
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(b));
    if h < 0 { return GfxError.Failed("CreateBuffer (uniforms, {n} bytes) failed ({hr(h)})"); }
    release(d[0].cb);
    d[0].cb = b;
    d[0].cbSize = n;
}

// d3dTarget makes the render target view of the swapchain's back buffer,
// and the window's depth buffer.
fn d3dTarget(*DevState s, *D3D11 d) : void ! GfxError unsafe {
    var iid = d3d11.IID_ID3D11TEXTURE2D;
    var buf = mem.null<u8>();
    let dxgi.GetBufferFn gb = com(d[0].swap, dxgi.IDXGISWAPCHAIN_GETBUFFER);
    let h = gb(d[0].swap, 0, mem.addr(iid), mem.addr(buf));
    if h < 0 { return GfxError.Failed("IDXGISwapChain::GetBuffer failed ({hr(h)})"); }
    var rtv = mem.null<u8>();
    let d3d11.CreateRenderTargetViewFn cr = com(d[0].device, d3d11.ID3D11DEVICE_CREATERENDERTARGETVIEW);
    let h2 = cr(d[0].device, buf, mem.null<d3d11.RenderTargetViewDesc>(), mem.addr(rtv));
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
    let d3d11.OmSetRenderTargetsFn cs = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_OMSETRENDERTARGETS);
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
    if o.storage {
        // the structured buffer waits for its first bind (as a Storage
        // buffer's); the vertex or index buffer is made now
        let x = mem.cast<D3D11Buf>(calloc(1, sizeof(D3D11Buf)));
        x[0].size = o.size;
        x[0].data = calloc(o.size, 1);
        mem.copy(x[0].data, data.data(), data.len());
        match d3dIaBuffer(d, o.usage, o.size, x[0].data) {
            Ok(b) => { x[0].ia = b; },
            Err(e) => {
                free(x[0].data);
                free(mem.cast<u8>(x));
                return e;
            },
        }
        o.be = mem.cast<u8>(x);
        if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
        return;
    }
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
    let bind = u32(o.usage == BufferUsage.Vertex ? d3d11.BIND_VERTEX_BUFFER : d3d11.BIND_INDEX_BUFFER);
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(o.size), usage: u32(o.dynamic ? d3d11.USAGE_DYNAMIC : d3d11.USAGE_IMMUTABLE), bindFlags: bind,
        cpuAccessFlags: u32(o.dynamic ? d3d11.CPU_ACCESS_WRITE : 0), miscFlags: 0, structureByteStride: 0,
    };
    var init = d3d11.SubresourceData { sysMem: data.data(), sysMemPitch: 0, sysMemSlicePitch: 0 };
    var b = mem.null<u8>();
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    // an immutable buffer's data must cover it
    var padded = mem.null<u8>();
    if !o.dynamic && data.len() < o.size {
        padded = calloc(o.size, 1);
        mem.copy(padded, data.data(), data.len());
        init.sysMem = padded;
    }
    let h = cb(d[0].device, mem.addr(desc), o.dynamic && data.len() == 0 ? mem.null<d3d11.SubresourceData>() : mem.addr(init), mem.addr(b));
    if !mem.isNull(padded) { free(padded); }
    if h < 0 { return GfxError.Failed("CreateBuffer ({o.size} bytes) failed ({hr(h)})"); }
    let x = mem.cast<D3D11Buf>(calloc(1, sizeof(D3D11Buf)));
    x[0].buf = b;
    x[0].size = o.size;
    o.be = mem.cast<u8>(x);
    if o.dynamic && data.len() > 0 { o.frameUpdated = s[0].frame; }
}

// d3dIaBuffer makes a BufferDesc.storage buffer's vertex or index buffer
// (DEFAULT: copies and UpdateSubresource write it) of size bytes from init.
fn d3dIaBuffer(*D3D11 d, BufferUsage u, int size, *u8 init) : *u8 ! GfxError unsafe {
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(size), usage: u32(d3d11.USAGE_DEFAULT),
        bindFlags: u32(u == BufferUsage.Vertex ? d3d11.BIND_VERTEX_BUFFER : d3d11.BIND_INDEX_BUFFER),
        cpuAccessFlags: 0, miscFlags: 0, structureByteStride: 0,
    };
    var sd = d3d11.SubresourceData { sysMem: init, sysMemPitch: 0, sysMemSlicePitch: 0 };
    var b = mem.null<u8>();
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.addr(sd), mem.addr(b));
    if h < 0 { return GfxError.Failed("CreateBuffer ({u} buffer with storage, {size} bytes) failed ({hr(h)})"); }
    b
}

// d3dMarkWritten marks the BufferDesc.storage buffers the bound compute
// bindings write, after a dispatch: their buffers draws read are copied
// from them on their next read (d3dIa).
fn d3dMarkWritten(*D3D11 d) unsafe {
    for k in 0..d[0].nwritten {
        mem.cast<D3D11Buf>(d[0].written[k])[0].stale = true;
    }
}

// d3dCopyHead copies a buffer's first n bytes into dst (a staging or
// arguments buffer of n bytes): a BufferDesc.storage buffer's from the
// buffer draws read, which may be larger.
fn d3dCopyHead(*D3D11 d, *u8 dst, *BufferObj o, int n) unsafe {
    var box = d3d11.Box { left: 0, top: 0, front: 0, right: u32.wrap(n), bottom: 1, back: 1 };
    let d3d11.CopySubresourceRegionFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
    cp(d[0].ctx, dst, 0, 0, 0, 0, d3dIa(d, o[0].be), 0, mem.addr(box));
}

fn d3dUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Buf>(o[0].be);
    if o[0].usage == BufferUsage.Storage || o[0].storage {
        if data.len() > x[0].size {
            // a larger buffer, made again on its next bind
            var size = x[0].size * 2;
            while size < data.len() { size *= 2; }
            d3dDropStorage(x);
            if !mem.isNull(x[0].data) { free(x[0].data); }
            x[0].data = calloc(size, 1);
            x[0].size = size;
            o[0].size = size;
            if o[0].storage {
                release(x[0].ia);
                x[0].ia = d3dIaBuffer(d, o[0].usage, size, x[0].data).expect("gfx: growing a D3D11 buffer");
                x[0].stale = false;
            }
        }
        if o[0].storage {
            // what dispatches wrote first, then the update over it
            d3dIa(d, o[0].be);
            var box = d3d11.Box { left: 0, top: 0, front: 0, right: u32.wrap(data.len()), bottom: 1, back: 1 };
            let d3d11.UpdateSubresourceFn up = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UPDATESUBRESOURCE);
            up(d[0].ctx, x[0].ia, 0, mem.addr(box), data.data(), 0, 0);
        }
        if mem.isNull(x[0].buf) {
            mem.copy(x[0].data, data.data(), data.len());
            return;
        }
    } else if data.len() > x[0].size {
        var size = x[0].size * 2;
        while size < data.len() { size *= 2; }
        let bind = u32(o[0].usage == BufferUsage.Vertex ? d3d11.BIND_VERTEX_BUFFER : d3d11.BIND_INDEX_BUFFER);
        var desc = d3d11.BufferDesc {
            byteWidth: u32.wrap(size), usage: u32(d3d11.USAGE_DYNAMIC), bindFlags: bind, cpuAccessFlags: u32(d3d11.CPU_ACCESS_WRITE),
            miscFlags: 0, structureByteStride: 0,
        };
        var b = mem.null<u8>();
        let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
        let h = cb(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(b));
        if h < 0 { panic("gfx: growing a D3D11 buffer to {size} bytes failed ({hr(h)})"); }
        release(x[0].buf);
        x[0].buf = b;
        x[0].size = size;
        o[0].size = size;
    }
    var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let d3d11.MapFn map = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
    let h = map(d[0].ctx, x[0].buf, 0, u32(d3d11.MAP_WRITE_DISCARD), 0, mem.addr(m));
    if h < 0 { panic("gfx: Map of a D3D11 buffer failed ({hr(h)})"); }
    mem.copy(m.data, data.data(), data.len());
    let d3d11.UnmapFn unmap = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
    unmap(d[0].ctx, x[0].buf, 0);
}

fn d3dDropBuffer(*DevState s, *BufferObj o) unsafe {
    let x = mem.cast<D3D11Buf>(o[0].be);
    d3dDropStorage(x);
    release(x[0].buf);
    release(x[0].args);
    release(x[0].ia);
    if !mem.isNull(x[0].data) { free(x[0].data); }
    free(o[0].be);
}

// d3dDropStorage releases a storage buffer's D3D11 buffer and views.
// d3dArgs copies the arguments of the indirect command at w into its
// buffer's args buffer and returns that: D3D11 reads them only from a
// buffer made for it, which a structured (storage) buffer cannot be.
fn d3dArgs(*DevState s, *D3D11 d, *u32 w) : *u8 unsafe {
    let o = argsBuffer(s, w);
    let x = mem.cast<D3D11Buf>(o[0].be);
    if mem.isNull(x[0].args) {
        var desc = d3d11.BufferDesc {
            byteWidth: u32.wrap(x[0].size), usage: u32(d3d11.USAGE_DEFAULT), bindFlags: 0, cpuAccessFlags: 0,
            miscFlags: u32(d3d11.RESOURCE_MISC_DRAWINDIRECT_ARGS), structureByteStride: 0,
        };
        let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
        let h = cb(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(x[0].args));
        if h < 0 { panic("gfx: CreateBuffer (indirect arguments, {x[0].size} bytes) failed ({hr(h)})"); }
    }
    if mem.isNull(x[0].buf) {
        // a storage buffer no pass has bound yet: its bytes are here
        let d3d11.UpdateSubresourceFn up = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UPDATESUBRESOURCE);
        up(d[0].ctx, x[0].args, 0, mem.null<d3d11.Box>(), x[0].data, 0, 0);
    } else {
        d3dCopyHead(d, x[0].args, o, x[0].size);
    }
    x[0].args
}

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
    // a vertex or index buffer's size need not be whole elements: its
    // structured buffer is rounded up (the copy to the buffer draws read
    // takes its size)
    if !o[0].storage && x[0].size % stride != 0 { panic("gfx: a {x[0].size}-byte storage buffer is not a whole number of {who}'s {stride}-byte elements"); }
    let bytes = (x[0].size + stride - 1) / stride * stride;
    let dynamic = o[0].dynamic;
    // DYNAMIC (CPU write) and SHADER_RESOURCE, or DEFAULT with UNORDERED_ACCESS too; BUFFER_STRUCTURED
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(bytes), usage: u32(dynamic ? d3d11.USAGE_DYNAMIC : d3d11.USAGE_DEFAULT),
        bindFlags: u32(dynamic ? d3d11.BIND_SHADER_RESOURCE : d3d11.BIND_SHADER_RESOURCE | d3d11.BIND_UNORDERED_ACCESS),
        cpuAccessFlags: u32(dynamic ? d3d11.CPU_ACCESS_WRITE : 0), miscFlags: u32(d3d11.RESOURCE_MISC_BUFFER_STRUCTURED), structureByteStride: u32.wrap(stride),
    };
    var padded = mem.null<u8>();
    if bytes != x[0].size {
        padded = calloc(bytes, 1);
        mem.copy(padded, x[0].data, x[0].size);
    }
    var init = d3d11.SubresourceData { sysMem: mem.isNull(padded) ? x[0].data : padded, sysMemPitch: 0, sysMemSlicePitch: 0 };
    var b = mem.null<u8>();
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.addr(init), mem.addr(b));
    if h < 0 { panic("gfx: CreateBuffer (structured, {bytes} bytes of {stride}) failed ({hr(h)})"); }
    if !mem.isNull(padded) && !mem.isNull(x[0].ia) {
        // D3D11 copies a structured buffer in whole elements: the buffer
        // draws read is made as large (it holds data until a dispatch)
        release(x[0].ia);
        x[0].ia = d3dIaBuffer(d, o[0].usage, bytes, padded).expect("gfx: a D3D11 vertex or index buffer with storage");
    }
    if !mem.isNull(padded) { free(padded); }
    let count = u32.wrap(bytes / stride);
    var vd = d3d11.ShaderResourceViewDesc.buffer(0, int(count));
    let d3d11.CreateShaderResourceViewFn sv = com(d[0].device, d3d11.ID3D11DEVICE_CREATESHADERRESOURCEVIEW);
    let h2 = sv(d[0].device, b, mem.addr(vd), mem.addr(x[0].srv));
    if h2 < 0 { panic("gfx: CreateShaderResourceView (structured buffer) failed ({hr(h2)})"); }
    if !dynamic {
        var ud = d3d11.UnorderedAccessViewDesc.buffer(0, int(count));
        let d3d11.CreateUnorderedAccessViewFn uv = com(d[0].device, d3d11.ID3D11DEVICE_CREATEUNORDEREDACCESSVIEW);
        let h3 = uv(d[0].device, b, mem.addr(ud), mem.addr(x[0].uav));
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
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(x[0].size), usage: u32(d3d11.USAGE_STAGING), bindFlags: 0, cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ),
        miscFlags: 0, structureByteStride: 0,
    };
    var st = mem.null<u8>();
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(st));
    if h < 0 { return GfxError.Failed("CreateBuffer (staging) failed ({hr(h)})"); }
    defer release(st);
    d3dCopyHead(d, st, o, x[0].size);
    var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let d3d11.MapFn map = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
    let r = map(d[0].ctx, st, 0, u32(d3d11.MAP_READ), 0, mem.addr(m));
    if r < 0 { return GfxError.Failed("Map (staging) failed ({hr(r)})"); }
    var out = List<u8>.withCapacity(n);
    for k in 0..n { ref out.push(m.data[k]); }
    let d3d11.UnmapFn unmap = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
    unmap(d[0].ctx, st, 0);
    out
}

// d3dTexture makes a 2D texture (a cube's six faces, or an array of
// layers) with the views its use needs. A single-sample depth texture is
// R32_TYPELESS, viewed as D32_FLOAT to draw into and R32_FLOAT to sample;
// a texture with mips can be a render target, for GenerateMips, and gets
// level 0 of data (GenerateMips makes the rest). A layered render target
// gets a view of each layer to draw into.
fn d3dTexture(*D3D11 d, int w, int h, PixelFormat f, bool target, int mips, int samples, Slice<u8> data, ImageKind kind = ImageKind.D2, int layers = 1, bool storage = false) : D3D11Img ! GfxError unsafe {
    let depth = isDepth(f);
    let ms = samples > 1;
    var bind = u32(depth ? d3d11.BIND_DEPTH_STENCIL : d3d11.BIND_SHADER_RESOURCE);
    if depth && !ms { bind = bind | u32(d3d11.BIND_SHADER_RESOURCE); }      // sampled depth
    if ms && !depth { bind = 0; }
    let genMips = mips > 1 && canGenerateMips(f);
    if (target || genMips) && !depth { bind = bind | u32(d3d11.BIND_RENDER_TARGET); }
    if storage { bind = bind | u32(d3d11.BIND_UNORDERED_ACCESS); }
    var format = dxgiFormat(f);
    if depth && !ms { format = dxgiDepthTypeless(f); }
    if ms {
        var u32 levels = 0;
        let d3d11.CheckMultisampleQualityLevelsFn cm = com(d[0].device, d3d11.ID3D11DEVICE_CHECKMULTISAMPLEQUALITYLEVELS);
        if cm(d[0].device, dxgiFormat(f), u32.wrap(samples), mem.addr(levels)) < 0 || levels == 0 {
            return GfxError.Invalid("this D3D11 device has no {samples}-sample {f} textures");
        }
    }
    var misc = u32(genMips ? d3d11.RESOURCE_MISC_GENERATE_MIPS : 0);
    if kind == ImageKind.Cube { misc = misc | u32(d3d11.RESOURCE_MISC_TEXTURECUBE); }
    var desc = d3d11.Texture2DDesc {
        width: u32.wrap(w), height: u32.wrap(h), mipLevels: u32.wrap(mips), arraySize: u32.wrap(layers), format: format,
        sampleDesc: dxgi.SampleDesc { count: u32.wrap(samples), quality: 0 },
        usage: u32(d3d11.USAGE_DEFAULT), bindFlags: bind, cpuAccessFlags: 0, miscFlags: misc,
    };
    // initial data: level 0 of each layer (subresource layer * mips)
    let layerBytes = imageBytes(f, w, h);
    let withData = data.len() > 0 && mips == 1;
    let init = mem.cast<d3d11.SubresourceData>(calloc(layers, sizeof(d3d11.SubresourceData)));
    defer free(mem.cast<u8>(init));
    if withData {
        for k in 0..layers {
            init[k] = d3d11.SubresourceData { sysMem: mem.offset(data.data(), k * layerBytes), sysMemPitch: u32.wrap(rowBytes(f, w)), sysMemSlicePitch: 0 };
        }
    }
    var tex = mem.null<u8>();
    let d3d11.CreateTexture2DFn ct = com(d[0].device, d3d11.ID3D11DEVICE_CREATETEXTURE2D);
    let r = ct(d[0].device, mem.addr(desc), withData ? init : mem.null<d3d11.SubresourceData>(), mem.addr(tex));
    if r < 0 { return GfxError.Failed("CreateTexture2D ({w}x{h} {f}, {kind} of {layers}, {mips} levels, {samples} samples) failed ({hr(r)})"); }
    if data.len() > 0 && mips > 1 { d3dUpload(d, tex, f, w, layerBytes, mips, layers, data); }
    var img = D3D11Img { tex: tex, srv: mem.null<u8>(), rtv: mem.null<u8>(), dsv: mem.null<u8>(), layers: layers, lviews: mem.null<*u8>(), uav: mem.null<u8>() };
    if storage {
        // the whole texture (one level) in its own format
        let d3d11.CreateUnorderedAccessViewFn uv = com(d[0].device, d3d11.ID3D11DEVICE_CREATEUNORDEREDACCESSVIEW);
        let ru = uv(d[0].device, tex, mem.null<d3d11.UnorderedAccessViewDesc>(), mem.addr(img.uav));
        if ru < 0 { release(tex); return GfxError.Failed("CreateUnorderedAccessView ({w}x{h} {f}) failed ({hr(ru)})"); }
    }
    // the view shaders read: 2D, cube or array
    let srvFormat = depth ? int(dxgiDepthSrv(f)) : int(dxgiFormat(f));
    var sd = match kind {
        D2 => d3d11.ShaderResourceViewDesc.texture2D(srvFormat, 0, -1),
        Cube => d3d11.ShaderResourceViewDesc.textureCube(srvFormat, 0, -1),
        D2Array => d3d11.ShaderResourceViewDesc.texture2DArray(srvFormat, 0, -1, 0, layers),
    };
    let d3d11.CreateShaderResourceViewFn sv = com(d[0].device, d3d11.ID3D11DEVICE_CREATESHADERRESOURCEVIEW);
    if depth {
        if kind == ImageKind.D2 {
            var dd = d3d11.DepthStencilViewDesc.texture2D(int(dxgiFormat(f)), 0, ms);
            let d3d11.CreateDepthStencilViewFn cv = com(d[0].device, d3d11.ID3D11DEVICE_CREATEDEPTHSTENCILVIEW);
            let r2 = cv(d[0].device, tex, mem.addr(dd), mem.addr(img.dsv));
            if r2 < 0 { release(tex); return GfxError.Failed("CreateDepthStencilView failed ({hr(r2)})"); }
        }
        if !ms {
            let r3 = sv(d[0].device, tex, mem.addr(sd), mem.addr(img.srv));
            if r3 < 0 {
                release(img.dsv);
                release(tex);
                return GfxError.Failed("CreateShaderResourceView (depth) failed ({hr(r3)})");
            }
        }
    } else {
        if !ms {
            let r3 = sv(d[0].device, tex, kind == ImageKind.D2 ? mem.null<d3d11.ShaderResourceViewDesc>() : mem.addr(sd), mem.addr(img.srv));
            if r3 < 0 { release(tex); return GfxError.Failed("CreateShaderResourceView failed ({hr(r3)})"); }
        }
        if target && kind == ImageKind.D2 {
            let d3d11.CreateRenderTargetViewFn rv = com(d[0].device, d3d11.ID3D11DEVICE_CREATERENDERTARGETVIEW);
            let r4 = rv(d[0].device, tex, mem.null<d3d11.RenderTargetViewDesc>(), mem.addr(img.rtv));
            if r4 < 0 {
                release(img.srv);
                release(tex);
                return GfxError.Failed("CreateRenderTargetView failed ({hr(r4)})");
            }
        }
    }
    if target && kind != ImageKind.D2 {
        // a pass draws into one layer: a view of each
        img.lviews = mem.cast<*u8>(calloc(layers, 8));
        for k in 0..layers {
            var r5 = 0;
            if depth {
                var dd = d3d11.DepthStencilViewDesc.texture2DArray(int(dxgiFormat(f)), 0, k, 1);
                let d3d11.CreateDepthStencilViewFn cv = com(d[0].device, d3d11.ID3D11DEVICE_CREATEDEPTHSTENCILVIEW);
                r5 = int(cv(d[0].device, tex, mem.addr(dd), mem.offset(img.lviews, k)));
            } else {
                var rd = d3d11.RenderTargetViewDesc.texture2DArray(int(dxgiFormat(f)), 0, k, 1);
                let d3d11.CreateRenderTargetViewFn rv = com(d[0].device, d3d11.ID3D11DEVICE_CREATERENDERTARGETVIEW);
                r5 = int(rv(d[0].device, tex, mem.addr(rd), mem.offset(img.lviews, k)));
            }
            if r5 < 0 {
                d3dReleaseImg(ref img);
                return GfxError.Failed("CreateRenderTargetView (layer {k}) failed ({hr(i32.wrap(r5))})");
            }
        }
    }
    img
}

// d3dUpload writes data, level 0 of each layer in turn, into texture tex
// (UpdateSubresource of subresource layer * mips).
fn d3dUpload(*D3D11 d, *u8 tex, PixelFormat f, int w, int layerBytes, int mips, int layers, Slice<u8> data) unsafe {
    let d3d11.UpdateSubresourceFn up = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UPDATESUBRESOURCE);
    for k in 0..layers {
        up(d[0].ctx, tex, u32.wrap(k * mips), mem.null<d3d11.Box>(), mem.offset(data.data(), k * layerBytes), u32.wrap(rowBytes(f, w)), 0);
    }
}

// d3dReleaseImg releases a texture and its views.
fn d3dReleaseImg(ref D3D11Img x) unsafe {
    if !mem.isNull(x.lviews) {
        for k in 0..x.layers { release(x.lviews[k]); }
        free(mem.cast<u8>(x.lviews));
        x.lviews = mem.null<*u8>();
    }
    release(x.uav);
    release(x.srv);
    release(x.rtv);
    release(x.dsv);
    release(x.tex);
}

// d3dTargetView is the view a pass draws into for image o: its RTV (or
// DSV when depth is set), or its layer's for a layered image.
fn d3dTargetView(*ImageObj o, view PassDesc d, bool depth) : *u8 unsafe {
    let x = mem.cast<D3D11Img>(o[0].be);
    if !mem.isNull(x[0].lviews) { return x[0].lviews[targetLayer(o, d)]; }
    depth ? x[0].dsv : x[0].rtv
}

fn d3dImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let img = d3dTexture(d, o.width, o.height, o.format, o.renderTarget, o.mipLevels, o.samples, data, o.kind, o.layers, o.storage)?;
    let x = mem.cast<D3D11Img>(calloc(1, sizeof(D3D11Img)));
    x[0] = img;
    o.be = mem.cast<u8>(x);
}

fn d3dUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Img>(o[0].be);
    d3dUpload(d, x[0].tex, o[0].format, o[0].width, imageBytes(o[0].format, o[0].width, o[0].height), o[0].mipLevels, o[0].layers, data);
}

fn d3dGenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    let d = d3d11State(s);
    let d3d11.SetObjectFn gm = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_GENERATEMIPS);
    gm(d[0].ctx, mem.cast<D3D11Img>(o[0].be)[0].srv);
}

fn d3dDropImage(*DevState s, *ImageObj o) unsafe {
    let x = mem.cast<D3D11Img>(o[0].be);
    d3dReleaseImg(ref x[0]);
    free(o[0].be);
}

fn d3dReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    let d = d3d11State(s);
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    let x = mem.cast<D3D11Img>(o[0].be);
    var desc = d3d11.Texture2DDesc {
        width: u32.wrap(o[0].width), height: u32.wrap(o[0].height), mipLevels: 1, arraySize: u32.wrap(o[0].layers), format: dxgiFormat(o[0].format),
        sampleDesc: dxgi.SampleDesc { count: 1, quality: 0 }, usage: u32(d3d11.USAGE_STAGING), bindFlags: 0,
        cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ), miscFlags: 0,
    };
    var st = mem.null<u8>();
    let d3d11.CreateTexture2DFn ct = com(d[0].device, d3d11.ID3D11DEVICE_CREATETEXTURE2D);
    let r = ct(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(st));
    if r < 0 { return GfxError.Failed("CreateTexture2D (staging) failed ({hr(r)})"); }
    defer release(st);
    // level 0 of each layer (CopyResource needs the same mip count)
    let d3d11.CopySubresourceRegionFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
    for k in 0..o[0].layers { cp(d[0].ctx, st, u32.wrap(k), 0, 0, 0, x[0].tex, u32.wrap(k * o[0].mipLevels), mem.null<d3d11.Box>()); }
    let row = rowBytes(o[0].format, o[0].width);
    var out = List<u8>.withCapacity(row * o[0].height * o[0].layers);
    let d3d11.MapFn map = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
    let d3d11.UnmapFn unmap = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
    for k in 0..o[0].layers {
        var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
        let r2 = map(d[0].ctx, st, u32.wrap(k), u32(d3d11.MAP_READ), 0, mem.addr(m));
        if r2 < 0 { return GfxError.Failed("Map (staging) failed ({hr(r2)})"); }
        for y in 0..rowCount(o[0].format, o[0].height) {
            let p = mem.offset(m.data, y * int(m.rowPitch));
            for i in 0..row { ref out.push(p[i]); }
        }
        unmap(d[0].ctx, st, u32.wrap(k));
    }
    out
}

// d3dRegionBox is region r of an image as a box, in whole blocks for a
// compressed format: D3D11 drops a copy whose box ends inside a block
// without a word, and the mip level stays empty.
fn d3dRegionBox(PixelFormat f, ImageRegion r) : d3d11.Box {
    d3d11.Box {
        left: u32.wrap(r.x), top: u32.wrap(r.y), front: 0,
        right: u32.wrap(r.x + wholeBlocks(f, r.width)), bottom: u32.wrap(r.y + wholeBlocks(f, r.height)), back: 1,
    }
}

fn d3dSub(ImageRegion r, int mips) : u32 { u32.wrap(r.level + r.layer * mips) }

fn d3dUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Img>(o[0].be);
    var b = d3dRegionBox(o[0].format, r);
    let d3d11.UpdateSubresourceFn up = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UPDATESUBRESOURCE);
    up(d[0].ctx, x[0].tex, d3dSub(r, o[0].mipLevels), mem.addr(b), data.data(), u32.wrap(rowBytes(o[0].format, r.width)), 0);
}

fn d3dCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    let d = d3d11State(s);
    // a depth image is copied whole, without a box: D3D11 drops the copy
    // of a depth resource that has one
    var box = d3dRegionBox(a[0].format, r);
    let from = isDepth(a[0].format) ? mem.null<d3d11.Box>() : mem.addr(box);
    let d3d11.CopySubresourceRegionFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
    cp(d[0].ctx, mem.cast<D3D11Img>(b[0].be)[0].tex, d3dSub(t, b[0].mipLevels), u32.wrap(t.x), u32.wrap(t.y), 0,
        mem.cast<D3D11Img>(a[0].be)[0].tex, d3dSub(r, a[0].mipLevels), from);
}

// D3D11Readback is a readback: a staging resource the copy went into
// (rows of row bytes, rows of them, at the mapped pitch), or the bytes
// themselves when there was nothing on the GPU to copy.
struct D3D11Readback {
    *u8 staging;
    int row;
    int rows;
    *u8 bytes;
}

fn d3dReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    let d = d3d11State(s);
    var desc = d3d11.Texture2DDesc {
        width: u32.wrap(wholeBlocks(o[0].format, r.width)), height: u32.wrap(wholeBlocks(o[0].format, r.height)), mipLevels: 1, arraySize: 1, format: dxgiFormat(o[0].format),
        sampleDesc: dxgi.SampleDesc { count: 1, quality: 0 }, usage: u32(d3d11.USAGE_STAGING), bindFlags: 0,
        cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ), miscFlags: 0,
    };
    var st = mem.null<u8>();
    let d3d11.CreateTexture2DFn ct = com(d[0].device, d3d11.ID3D11DEVICE_CREATETEXTURE2D);
    let h = ct(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(st));
    if h < 0 { return GfxError.Failed("CreateTexture2D (staging, {r.width}x{r.height}) failed ({hr(h)})"); }
    var box = d3dRegionBox(o[0].format, r);
    let d3d11.CopySubresourceRegionFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
    cp(d[0].ctx, st, 0, 0, 0, 0, mem.cast<D3D11Img>(o[0].be)[0].tex, d3dSub(r, o[0].mipLevels), mem.addr(box));
    let x = mem.cast<D3D11Readback>(calloc(1, sizeof(D3D11Readback)));
    x[0] = D3D11Readback { staging: st, row: rowBytes(o[0].format, r.width), rows: rowCount(o[0].format, r.height), bytes: mem.null<u8>() };
    rb.be = mem.cast<u8>(x);
}

fn d3dReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let b = mem.cast<D3D11Buf>(o[0].be);
    let x = mem.cast<D3D11Readback>(calloc(1, sizeof(D3D11Readback)));
    x[0] = D3D11Readback { staging: mem.null<u8>(), row: n, rows: 1, bytes: mem.null<u8>() };
    rb.be = mem.cast<u8>(x);
    if mem.isNull(b[0].buf) {
        // a storage buffer no pass has bound yet: its bytes are here
        x[0].bytes = calloc(n, 1);
        mem.copy(x[0].bytes, mem.offset(b[0].data, offset), n);
        return;
    }
    var desc = d3d11.BufferDesc {
        byteWidth: u32.wrap(n), usage: u32(d3d11.USAGE_STAGING), bindFlags: 0, cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ), miscFlags: 0, structureByteStride: 0,
    };
    let d3d11.CreateBufferFn cb = com(d[0].device, d3d11.ID3D11DEVICE_CREATEBUFFER);
    let h = cb(d[0].device, mem.addr(desc), mem.null<d3d11.SubresourceData>(), mem.addr(x[0].staging));
    if h < 0 {
        free(rb.be);
        rb.be = mem.null<u8>();
        return GfxError.Failed("CreateBuffer (staging, {n} bytes) failed ({hr(h)})");
    }
    var box = d3d11.Box { left: u32.wrap(offset), top: 0, front: 0, right: u32.wrap(offset + n), bottom: 1, back: 1 };
    let d3d11.CopySubresourceRegionFn cp = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
    cp(d[0].ctx, x[0].staging, 0, 0, 0, 0, d3dIa(d, o[0].be), 0, mem.addr(box));
}

// d3dReadbackReady maps the staging resource without waiting
// (MAP_FLAG_DO_NOT_WAIT fails while the GPU is still copying).
fn d3dReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Readback>(o[0].be);
    if mem.isNull(x[0].staging) { return true; }
    var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let d3d11.MapFn map = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
    if map(d[0].ctx, x[0].staging, 0, u32(d3d11.MAP_READ), u32(d3d11.MAP_FLAG_DO_NOT_WAIT), mem.addr(m)) < 0 { return false; }
    let d3d11.UnmapFn unmap = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
    unmap(d[0].ctx, x[0].staging, 0);
    true
}

fn d3dReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    let d = d3d11State(s);
    let x = mem.cast<D3D11Readback>(o[0].be);
    var out = List<u8>.withCapacity(o[0].size);
    if mem.isNull(x[0].staging) {
        for k in 0..o[0].size { ref out.push(x[0].bytes[k]); }
        return out;
    }
    var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
    let d3d11.MapFn map = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
    let r = map(d[0].ctx, x[0].staging, 0, u32(d3d11.MAP_READ), 0, mem.addr(m));
    if r < 0 { return GfxError.Failed("Map (staging) failed ({hr(r)})"); }
    for y in 0..x[0].rows {
        let p = mem.offset(m.data, y * int(m.rowPitch));
        for i in 0..x[0].row { ref out.push(p[i]); }
    }
    let d3d11.UnmapFn unmap = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
    unmap(d[0].ctx, x[0].staging, 0);
    out
}

fn d3dDropReadback(*DevState s, *ReadbackObj o) unsafe {
    let x = mem.cast<D3D11Readback>(o[0].be);
    release(x[0].staging);
    if !mem.isNull(x[0].bytes) { free(x[0].bytes); }
    free(o[0].be);
}

fn d3dSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let d = d3d11State(s);
    var desc = d3dSamplerDesc(o.desc);
    var smp = mem.null<u8>();
    let d3d11.CreateSamplerStateFn cs = com(d[0].device, d3d11.ID3D11DEVICE_CREATESAMPLERSTATE);
    let r = cs(d[0].device, mem.addr(desc), mem.addr(smp));
    if r < 0 { return GfxError.Failed("CreateSamplerState failed ({hr(r)})"); }
    o.be = smp;
}

fn d3dDropSampler(*DevState s, *SamplerObj o) unsafe { release(o[0].be); }

fn d3dShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    o.be = mem.cast<u8>(d3dCode(s, o.code)?);
}

fn d3dDropShader(*DevState s, *ShaderObj o) unsafe { d3dFreeCode(mem.cast<D3DCode>(o[0].be)); }

// d3dSamplerDesc is a sampler's D3D11_SAMPLER_DESC, which D3D12_SAMPLER_DESC
// shares.
fn d3dSamplerDesc(view SamplerDesc s) : d3d11.SamplerDesc {
    // D3D11_FILTER: bit 0 mip linear, bit 2 mag linear, bit 4 min linear,
    // ANISOTROPIC (0x55) for all three; bit 7 makes it a comparison filter
    let aniso = s.anisotropy() > 1;
    var filter = aniso ? 85 : ((s.mipFilter == MipFilter.Linear ? 1 : 0) | (s.magF() == Filter.Linear ? 4 : 0) | (s.minF() == Filter.Linear ? 16 : 0));
    let cmp = s.compare != Compare.Never;
    if cmp { filter = filter | 128; }
    let lod = s.lodRange();
    let f32 border = s.border == BorderColor.OpaqueWhite ? 1.0 : 0.0;
    let f32 borderA = s.border == BorderColor.TransparentBlack ? 0.0 : 1.0;
    d3d11.SamplerDesc {
        filter: u32(filter), addressU: d3dWrap(s.u()), addressV: d3dWrap(s.v()), addressW: d3dWrap(s.w()), mipLodBias: s.lodBias,
        maxAnisotropy: u32.wrap(aniso ? s.anisotropy() : 1),
        comparisonFunc: cmp ? d3dCompare(s.compare) : u32(d3d11.COMPARISON_ALWAYS),
        borderColor: [border, border, border, borderA], minLod: lod[0], maxLod: s.mipFilter == MipFilter.None ? 0.0 : lod[1],
    }
}

fn d3dWrap(Wrap w) : u32 {
    u32(match w {
        Clamp => d3d11.TEXTURE_ADDRESS_CLAMP,
        Repeat => d3d11.TEXTURE_ADDRESS_WRAP,
        Mirror => d3d11.TEXTURE_ADDRESS_MIRROR,
        Border => d3d11.TEXTURE_ADDRESS_BORDER,
    })
}

fn d3dSupports(*DevState s, PixelFormat f, bool target) : bool unsafe {
    let d = d3d11State(s);
    var u32 got = 0;
    let d3d11.CheckFormatSupportFn cf = com(d[0].device, d3d11.ID3D11DEVICE_CHECKFORMATSUPPORT);
    if cf(d[0].device, dxgiFormat(f), mem.addr(got)) < 0 { return false; }
    let want = d3dFormatWant(f, target);
    (got & want) == want
}

// d3dBlendDesc is a color target's D3D11_RENDER_TARGET_BLEND_DESC, which
// D3D12_RENDER_TARGET_BLEND_DESC shares the values of.
fn d3dBlendDesc(view TargetState t) : d3d11.RenderTargetBlendDesc {
    let b = t.state;
    d3d11.RenderTargetBlendDesc {
        blendEnable: t.blend ? 1 : 0, srcBlend: d3dBlendFactor(b.srcColor, false), destBlend: d3dBlendFactor(b.dstColor, false), blendOp: d3dBlendOp(b.opColor),
        srcBlendAlpha: d3dBlendFactor(b.srcAlpha, true), destBlendAlpha: d3dBlendFactor(b.dstAlpha, true), blendOpAlpha: d3dBlendOp(b.opAlpha),
        renderTargetWriteMask: t.writeMask,
    }
}

// d3dBlendFactor is a D3D11_BLEND (D3D12_BLEND has the same values). An
// alpha factor may not name a color, so the color ones become their alpha
// counterparts there, which is what they read in alpha anyway.
fn d3dBlendFactor(BlendFactor f, bool alpha) : u32 {
    u32(match f {
        Zero => d3d11.BLEND_ZERO,
        One => d3d11.BLEND_ONE,
        SrcColor => alpha ? d3d11.BLEND_SRC_ALPHA : d3d11.BLEND_SRC_COLOR,
        OneMinusSrcColor => alpha ? d3d11.BLEND_INV_SRC_ALPHA : d3d11.BLEND_INV_SRC_COLOR,
        SrcAlpha => d3d11.BLEND_SRC_ALPHA,
        OneMinusSrcAlpha => d3d11.BLEND_INV_SRC_ALPHA,
        DstColor => alpha ? d3d11.BLEND_DEST_ALPHA : d3d11.BLEND_DEST_COLOR,
        OneMinusDstColor => alpha ? d3d11.BLEND_INV_DEST_ALPHA : d3d11.BLEND_INV_DEST_COLOR,
        DstAlpha => d3d11.BLEND_DEST_ALPHA,
        OneMinusDstAlpha => d3d11.BLEND_INV_DEST_ALPHA,
        SrcAlphaSaturated => d3d11.BLEND_SRC_ALPHA_SAT,
        Constant => d3d11.BLEND_BLEND_FACTOR,
        OneMinusConstant => d3d11.BLEND_INV_BLEND_FACTOR,
    })
}

fn d3dBlendOp(BlendOp o) : u32 {
    u32(match o {
        Add => d3d11.BLEND_OP_ADD,
        Subtract => d3d11.BLEND_OP_SUBTRACT,
        ReverseSubtract => d3d11.BLEND_OP_REV_SUBTRACT,
        Min => d3d11.BLEND_OP_MIN,
        Max => d3d11.BLEND_OP_MAX,
    })
}

// d3dDepthBias is DepthBias: an integer count of the depth format's
// smallest steps, as Vulkan's and Metal's constant factor is.
fn d3dDepthBias(view PipelineDesc d) : i32 { i32.clamp(int(d.depthBias.round())) }

fn d3dCompare(Compare c) : u32 {
    u32(match c {
        Never => d3d11.COMPARISON_NEVER,
        Less => d3d11.COMPARISON_LESS,
        Equal => d3d11.COMPARISON_EQUAL,
        LessEqual => d3d11.COMPARISON_LESS_EQUAL,
        Greater => d3d11.COMPARISON_GREATER,
        NotEqual => d3d11.COMPARISON_NOT_EQUAL,
        GreaterEqual => d3d11.COMPARISON_GREATER_EQUAL,
        Always => d3d11.COMPARISON_ALWAYS,
    })
}

fn d3dTopology(Primitive p) : u32 {
    u32(match p {
        Points => d3d11.PRIMITIVE_TOPOLOGY_POINTLIST,
        Lines => d3d11.PRIMITIVE_TOPOLOGY_LINELIST,
        LineStrip => d3d11.PRIMITIVE_TOPOLOGY_LINESTRIP,
        Triangles => d3d11.PRIMITIVE_TOPOLOGY_TRIANGLELIST,
        TriangleStrip => d3d11.PRIMITIVE_TOPOLOGY_TRIANGLESTRIP,
    })
}

// d3dDepthDesc is a pipeline's D3D11_DEPTH_STENCIL_DESC, which
// D3D12_DEPTH_STENCIL_DESC shares.
fn d3dDepthDesc(view PipelineDesc d) : d3d11.DepthStencilDesc {
    let keep = d3dKeepStencil();
    let test = d.depthFormat != PixelFormat.None && (d.depthCompare != Compare.Always || d.depthWrite);
    d3d11.DepthStencilDesc {
        depthEnable: test ? 1 : 0, depthWriteMask: u32(test && d.depthWrite ? d3d11.DEPTH_WRITE_MASK_ALL : d3d11.DEPTH_WRITE_MASK_ZERO),
        depthFunc: d3dCompare(d.depthCompare), stencilEnable: 0, stencilReadMask: 255, stencilWriteMask: 255, frontFace: keep, backFace: keep,
    }
}

// d3dKeepStencil is a stencil that keeps every value and always passes.
fn d3dKeepStencil() : d3d11.DepthStencilOpDesc {
    let k = u32(d3d11.STENCIL_OP_KEEP);
    d3d11.DepthStencilOpDesc { stencilFailOp: k, stencilDepthFailOp: k, stencilPassOp: k, stencilFunc: u32(d3d11.COMPARISON_ALWAYS) }
}

fn d3dPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let d = d3d11State(s);
    let dev = d[0].device;
    let desc = o.desc;
    let p = mem.cast<D3D11Pipe>(calloc(1, sizeof(D3D11Pipe)));
    defer if mem.isNull(o.be) { d3dFreePipe(p); }
    let vs = mem.cast<D3DCode>(s[0].shaders.get(o.vs.id)[0].be);
    if o.compute {
        let d3d11.CreateShaderFn ccs = com(dev, d3d11.ID3D11DEVICE_CREATECOMPUTESHADER);
        let r0 = ccs(dev, vs[0].code, vs[0].size, mem.null<u8>(), mem.addr(p[0].cs));
        if r0 < 0 { return GfxError.Failed("CreateComputeShader ({desc.vertex.name}) failed ({hr(r0)})"); }
        o.be = mem.cast<u8>(p);
        return;
    }
    let fs = mem.cast<D3DCode>(s[0].shaders.get(o.fs.id)[0].be);
    let d3d11.CreateShaderFn cvs = com(dev, d3d11.ID3D11DEVICE_CREATEVERTEXSHADER);
    let r1 = cvs(dev, vs[0].code, vs[0].size, mem.null<u8>(), mem.addr(p[0].vs));
    if r1 < 0 { return GfxError.Failed("CreateVertexShader ({desc.vertex.name}) failed ({hr(r1)})"); }
    let d3d11.CreateShaderFn cps = com(dev, d3d11.ID3D11DEVICE_CREATEPIXELSHADER);
    let r2 = cps(dev, fs[0].code, fs[0].size, mem.null<u8>(), mem.addr(p[0].ps));
    if r2 < 0 { return GfxError.Failed("CreatePixelShader ({desc.fragment.name}) failed ({hr(r2)})"); }
    if desc.vertex.attrCount > 0 {
        var [16]d3d11.InputElementDesc elems;
        let n = d3dInputLayout(desc.vertex, mem.cast<d3d11.InputElementDesc>(mem.addr(elems)));
        let d3d11.CreateInputLayoutFn cl = com(dev, d3d11.ID3D11DEVICE_CREATEINPUTLAYOUT);
        let r3 = cl(dev, mem.cast<d3d11.InputElementDesc>(mem.addr(elems)), u32.wrap(n), vs[0].code, vs[0].size, mem.addr(p[0].layout));
        if r3 < 0 { return GfxError.Failed("CreateInputLayout ({desc.vertex.name}) failed ({hr(r3)})"); }
    }
    var bd = d3d11.BlendDesc { alphaToCoverageEnable: desc.alphaToCoverage ? 1 : 0, independentBlendEnable: o.ntargets > 1 ? 1 : 0 };
    for t in 0..o.ntargets { bd.renderTarget[t] = d3dBlendDesc(o.targets[t]); }
    let d3d11.CreateBlendStateFn cb = com(dev, d3d11.ID3D11DEVICE_CREATEBLENDSTATE);
    let r4 = cb(dev, mem.addr(bd), mem.addr(p[0].blend));
    if r4 < 0 { return GfxError.Failed("CreateBlendState failed ({hr(r4)})"); }
    var rd = d3d11.RasterizerDesc {
        fillMode: u32(d3d11.FILL_SOLID), cullMode: u32(match desc.cull { None => d3d11.CULL_NONE, Front => d3d11.CULL_FRONT, Back => d3d11.CULL_BACK }),
        frontCounterClockwise: desc.frontFace == Winding.Ccw ? 1 : 0, depthBias: d3dDepthBias(desc), depthBiasClamp: desc.depthBiasClamp,
        slopeScaledDepthBias: desc.depthBiasSlope, depthClipEnable: 1,
        scissorEnable: 1, multisampleEnable: desc.samples > 1 ? 1 : 0, antialiasedLineEnable: 0,
    };
    let d3d11.CreateRasterizerStateFn cr = com(dev, d3d11.ID3D11DEVICE_CREATERASTERIZERSTATE);
    let r5 = cr(dev, mem.addr(rd), mem.addr(p[0].raster));
    if r5 < 0 { return GfxError.Failed("CreateRasterizerState failed ({hr(r5)})"); }
    var dd = d3dDepthDesc(desc);
    let d3d11.CreateDepthStencilStateFn cd = com(dev, d3d11.ID3D11DEVICE_CREATEDEPTHSTENCILSTATE);
    let r6 = cd(dev, mem.addr(dd), mem.addr(p[0].depth));
    if r6 < 0 { return GfxError.Failed("CreateDepthStencilState failed ({hr(r6)})"); }
    p[0].topology = d3dTopology(desc.primitive);
    p[0].indexFormat = u32(desc.indexType == IndexType.U16 ? dxgi.FORMAT_R16_UINT : dxgi.FORMAT_R32_UINT);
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
    if rec.compute || rec.colors[0].id != 0 || rec.desc.depth.id != 0 { return true; }
    if s[0].resized && s[0].width > 0 && s[0].height > 0 {
        d3dDropTarget(d);
        let dxgi.ResizeBuffersFn rs = com(d[0].swap, dxgi.IDXGISWAPCHAIN_RESIZEBUFFERS);
        // a failed resize (or its target) is tried again next frame
        if rs(d[0].swap, 0, u32.wrap(s[0].width), u32.wrap(s[0].height), 0, d[0].swapFlags) < 0 { return false; }
        match d3dTarget(s, d) {
            Ok => {},
            Err(e) => {
                d3dDropTarget(d);
                return false;
            },
        }
        s[0].resized = false;
    }
    if mem.isNull(d[0].rtv) {
        s[0].resized = true;
        return false;
    }
    true
}

fn d3dEnd(*DevState s, *PassRec rec) unsafe {
    let d = d3d11State(s);
    let ctx = d[0].ctx;
    d3dStamp(d);
    let desc = rec[0].desc;
    // unbind textures first: a target may have been sampled, or a storage
    // buffer read by an earlier stage may be written now
    var [16]*u8 nulls;
    let d3d11.SetSlotsFn psr = com(ctx, d3d11.ID3D11DEVICECONTEXT_PSSETSHADERRESOURCES);
    psr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let d3d11.SetSlotsFn vsr = com(ctx, d3d11.ID3D11DEVICECONTEXT_VSSETSHADERRESOURCES);
    vsr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let d3d11.SetSlotsFn csr = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETSHADERRESOURCES);
    csr(ctx, 0, 16, mem.cast<*u8>(mem.addr(nulls)));
    let d3d11.OmSetRenderTargetsFn st = com(ctx, d3d11.ID3D11DEVICECONTEXT_OMSETRENDERTARGETS);
    var [8]*u8 rtvs;
    rtvs[0] = d[0].rtv;
    var nrtv = 1;
    var dsv = d[0].dsv;
    var resolveFrom = mem.null<u8>();
    var resolveTo = mem.null<u8>();
    var u32 resolveFormat = 0;
    if rec[0].compute {
        st(ctx, 0, mem.null<*u8>(), mem.null<u8>());
    } else {
        if rec[0].colors[0].id != 0 {
            nrtv = rec[0].ncolors;
            for k in 0..nrtv { rtvs[k] = d3dTargetView(s[0].images.get(rec[0].colors[k].id), desc, false); }
            dsv = mem.null<u8>();
            if desc.resolve.id != 0 {
                let co = s[0].images.get(rec[0].colors[0].id);
                resolveFrom = mem.cast<D3D11Img>(co[0].be)[0].tex;
                resolveTo = mem.cast<D3D11Img>(s[0].images.get(desc.resolve.id)[0].be)[0].tex;
                resolveFormat = dxgiFormat(co[0].format);
            }
        } else if depthOnly(desc) {
            nrtv = 0;
            dsv = mem.null<u8>();
        } else if s[0].samples > 1 {
            rtvs[0] = d[0].msaaRtv;
            resolveFrom = d[0].msaaTex;
            resolveTo = d[0].backTex;
            resolveFormat = u32(dxgi.FORMAT_B8G8R8A8_UNORM);
        }
        if desc.depth.id != 0 { dsv = d3dTargetView(s[0].images.get(desc.depth.id), desc, true); }
        st(ctx, u32.wrap(nrtv), nrtv > 0 ? mem.cast<*u8>(mem.addr(rtvs)) : mem.null<*u8>(), dsv);
        if desc.action == LoadAction.Clear {
            let d3d11.ClearRenderTargetViewFn cl = com(ctx, d3d11.ID3D11DEVICECONTEXT_CLEARRENDERTARGETVIEW);
            for k in 0..nrtv {
                var c = passClear(desc, k);
                cl(ctx, rtvs[k], mem.cast<f32>(mem.addr(c)));
            }
        }
        if depthLoad(desc) == LoadAction.Clear && !mem.isNull(dsv) {
            let d3d11.ClearDepthStencilViewFn cz = com(ctx, d3d11.ID3D11DEVICECONTEXT_CLEARDEPTHSTENCILVIEW);
            cz(ctx, dsv, u32(d3d11.CLEAR_DEPTH), desc.clearDepth, 0);
        }
    }

    // the pass's uniforms, copied in one write-discard map before the
    // draws that read them
    let need = passUniformBytes(s, rec);
    if need > 0 {
        if need > d[0].cbSize { d3dGrowUniforms(d, need).expect("gfx: D3D11 uniform buffer"); }
        var m = d3d11.MappedSubresource { data: mem.null<u8>(), rowPitch: 0, depthPitch: 0 };
        let d3d11.MapFn map = com(ctx, d3d11.ID3D11DEVICECONTEXT_MAP);
        let r = map(ctx, d[0].cb, 0, u32(d3d11.MAP_WRITE_DISCARD), 0, mem.addr(m));
        if r < 0 { panic("gfx: Map of the D3D11 uniform buffer failed ({hr(r)})"); }
        var at = 0;
        for k in 0..passStreams(rec) { at = copyUniforms(passStream(s, rec, k), m.data, at, 256); }
        let d3d11.UnmapFn unmap = com(ctx, d3d11.ID3D11DEVICECONTEXT_UNMAP);
        unmap(ctx, d[0].cb, 0);
    }
    var used = 0;
    for k in 0..passStreams(rec) {
        d3dReplay(s, d, rec, passStream(s, rec, k), ref used);
    }
    if rec[0].compute {
        // what the dispatches wrote may be bound as vertex buffers or read next
        let d3d11.CsSetUnorderedAccessViewsFn su = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS);
        su(ctx, 0, 8, mem.cast<*u8>(mem.addr(nulls)), mem.null<u32>());
    }
    if !mem.isNull(resolveFrom) {
        let d3d11.ResolveSubresourceFn rs = com(ctx, d3d11.ID3D11DEVICECONTEXT_RESOLVESUBRESOURCE);
        rs(ctx, resolveTo, 0, resolveFrom, 0, resolveFormat);
    }
}

// d3dReplay replays a stream's commands on the immediate context; its
// uniforms are in the uniform buffer from offset used on.
fn d3dReplay(*DevState s, *D3D11 d, *PassRec rec, *EncState e, ref int used) unsafe {
    let ctx = d[0].ctx;
    let compute = rec[0].compute;
    d[0].nwritten = 0;
    let w = rec[0].width;
    let h = rec[0].height;
    let d3d11.RsSetViewportsFn sv = com(ctx, d3d11.ID3D11DEVICECONTEXT_RSSETVIEWPORTS);
    let d3d11.RsSetScissorRectsFn ss = com(ctx, d3d11.ID3D11DEVICECONTEXT_RSSETSCISSORRECTS);
    if !compute {
        var vp = d3d11.Viewport { topLeftX: 0.0, topLeftY: 0.0, width: f32(w), height: f32(h), minDepth: 0.0, maxDepth: 1.0 };
        sv(ctx, 1, mem.addr(vp));
        var sc = d3d11.Rect { left: 0, top: 0, right: i32.wrap(w), bottom: i32.wrap(h) };
        ss(ctx, 1, mem.addr(sc));
    }

    let d3d11.SetConstantBuffers1Fn vcb = com(d[0].ctx1, d3d11.ID3D11DEVICECONTEXT1_VSSETCONSTANTBUFFERS1);
    let d3d11.SetConstantBuffers1Fn pcb = com(d[0].ctx1, d3d11.ID3D11DEVICECONTEXT1_PSSETCONSTANTBUFFERS1);
    let d3d11.SetConstantBuffers1Fn ccb = com(d[0].ctx1, d3d11.ID3D11DEVICECONTEXT1_CSSETCONSTANTBUFFERS1);
    let d3d11.DrawInstancedFn draw = com(ctx, d3d11.ID3D11DEVICECONTEXT_DRAWINSTANCED);
    let d3d11.DrawIndexedInstancedFn drawIdx = com(ctx, d3d11.ID3D11DEVICECONTEXT_DRAWINDEXEDINSTANCED);
    let d3d11.DispatchFn dispatch = com(ctx, d3d11.ID3D11DEVICECONTEXT_DISPATCH);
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
    var [16]int usz;        // the bytes set
    var bx = noBindings();  // the bindings with setVertexBuffer/setIndexBuffer's buffers in place
    var overridden = false; // bo is bx
    var [4]f32 blendConst;  // OMSetBlendState's factor: (0, 0, 0, 0) at the pass's start
    var cb = d[0].cb;
    var u32 query = 0;            // the query counting
    var occ = mem.null<u8>();     // its query object
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_BEGIN_QUERY {
            let k = queryBegin(s, mem.offset(words, i), ref query, compute, d3dOcc(d, d[0].slot));
            occ = d3dOccQuery(d, d[0].slot, k);
            let d3d11.SetObjectFn begin = com(ctx, d3d11.ID3D11DEVICECONTEXT_BEGIN);
            begin(ctx, occ);
            i += 2;
            continue;
        }
        if op == OP_END_QUERY {
            queryEnd(ref query);
            let d3d11.SetObjectFn end = com(ctx, d3d11.ID3D11DEVICECONTEXT_END);
            end(ctx, occ);
            i += 1;
            continue;
        }
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH || op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT {
            let isDispatch = op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT;
            if isDispatch && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if !isDispatch && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            // the arguments, copied before anything is bound for the draw
            let args = op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT ? d3dArgs(s, d, mem.offset(words, i)) : mem.null<u8>();
            if unifDirty {
                checkUniforms(po, mem.cast<int>(mem.addr(usz)));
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
                // SV_InstanceID starts at 0 whatever firstInstance is
                draw(ctx, words[i + 2], words[i + 3], words[i + 1], words[i + 4]);
                i += 5;
            } else if op == OP_DISPATCH {
                dispatch(ctx, words[i + 1], words[i + 2], words[i + 3]);
                d3dMarkWritten(d);
                i += 4;
            } else if op == OP_DISPATCH_INDIRECT {
                let d3d11.IndirectFn di = com(ctx, d3d11.ID3D11DEVICECONTEXT_DISPATCHINDIRECT);
                di(ctx, args, words[i + 2]);
                d3dMarkWritten(d);
                i += 3;
            } else if op == OP_DRAW_INDIRECT && (words[i] & 256) == 0 {
                let d3d11.IndirectFn dr = com(ctx, d3d11.ID3D11DEVICECONTEXT_DRAWINSTANCEDINDIRECT);
                for k in 0..int(words[i + 3]) { dr(ctx, args, u32.wrap(int(words[i + 2]) + k * int(words[i + 4]))); }
                i += 5;
            } else {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                if ibDirty {
                    let ib = s[0].buffers.get(bo[0].index.id);
                    if mem.isNull(ib) { panic("gfx: bindings use a destroyed index buffer"); }
                    let d3d11.IaSetIndexBufferFn sib = com(ctx, d3d11.ID3D11DEVICECONTEXT_IASETINDEXBUFFER);
                    sib(ctx, d3dIa(d, ib[0].be), p[0].indexFormat, u32.wrap(bo[0].indexOffset));
                    ibDirty = false;
                }
                if op == OP_DRAW_INDIRECT {
                    let d3d11.IndirectFn dr = com(ctx, d3d11.ID3D11DEVICECONTEXT_DRAWINDEXEDINSTANCEDINDIRECT);
                    for k in 0..int(words[i + 3]) { dr(ctx, args, u32.wrap(int(words[i + 2]) + k * int(words[i + 4]))); }
                    i += 5;
                } else {
                    drawIdx(ctx, words[i + 1], words[i + 4], words[i + 2], i32.wrap(int(words[i + 3])), words[i + 5]);
                    i += 6;
                }
            }
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            let padded = (size + 255) & -256;
            if slot < 16 {
                unif[slot] = u32.wrap(used / 16);
                unifSize[slot] = u32.wrap(padded / 16);
                usz[slot] = size;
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
                    let d3d11.SetShaderFn scs = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETSHADER);
                    scs(ctx, p[0].cs, mem.null<*u8>(), 0);
                } else {
                    if pipelineFits(po, rec) != "" {
                        panic("gfx: {pipelineFits(po, rec)}");
                    }
                    let d3d11.SetShaderFn svs = com(ctx, d3d11.ID3D11DEVICECONTEXT_VSSETSHADER);
                    svs(ctx, p[0].vs, mem.null<*u8>(), 0);
                    let d3d11.SetShaderFn sps = com(ctx, d3d11.ID3D11DEVICECONTEXT_PSSETSHADER);
                    sps(ctx, p[0].ps, mem.null<*u8>(), 0);
                    let d3d11.SetObjectFn sl = com(ctx, d3d11.ID3D11DEVICECONTEXT_IASETINPUTLAYOUT);
                    sl(ctx, p[0].layout);
                    let d3d11.SetU32Fn tp = com(ctx, d3d11.ID3D11DEVICECONTEXT_IASETPRIMITIVETOPOLOGY);
                    tp(ctx, p[0].topology);
                    let d3d11.OmSetBlendStateFn sb = com(ctx, d3d11.ID3D11DEVICECONTEXT_OMSETBLENDSTATE);
                    sb(ctx, p[0].blend, mem.cast<f32>(mem.addr(blendConst)), 4294967295);
                    let d3d11.OmSetDepthStencilStateFn sd = com(ctx, d3d11.ID3D11DEVICECONTEXT_OMSETDEPTHSTENCILSTATE);
                    sd(ctx, p[0].depth, 0);
                    let d3d11.SetObjectFn sr = com(ctx, d3d11.ID3D11DEVICECONTEXT_RSSETSTATE);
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
            if id != bindId || overridden {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                overridden = false;
                if !mem.isNull(p) && !compute { d3dBindVertexBuffers(s, d, p, bo); }
                texDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER {
            if !overridden {
                bx = mem.isNull(bo) ? noBindings() : bo[0];
                overridden = true;
            }
            if op == OP_VERTEX_BUFFER { overrideVertex(s, ref bx, mem.offset(words, i)); } else { overrideIndex(s, ref bx, mem.offset(words, i)); }
            bo = mem.addr(bx);
            if op == OP_VERTEX_BUFFER && !mem.isNull(p) && !compute { d3dBindVertexBuffers(s, d, p, bo); }
            ibDirty = true;
            i += 3;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), w, h);
                var x = d3d11.Rect { left: i32.wrap(r.x), top: i32.wrap(r.y), right: i32.wrap(r.x + r.w), bottom: i32.wrap(r.y + r.h) };
                ss(ctx, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                let r = wordRect(words, i);
                var x = d3d11.Viewport { topLeftX: f32(r.x), topLeftY: f32(r.y), width: f32(r.w), height: f32(r.h), minDepth: 0.0, maxDepth: 1.0 };
                sv(ctx, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_BLEND_CONSTANT {
            blendConst = wordColor(words, i);
            if !compute && !mem.isNull(p) {
                let d3d11.OmSetBlendStateFn sb = com(ctx, d3d11.ID3D11DEVICECONTEXT_OMSETBLENDSTATE);
                sb(ctx, p[0].blend, mem.cast<f32>(mem.addr(blendConst)), 4294967295);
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
        bufs[k] = d3dIa(d, b[0].be);
        strides[k] = p[0].strides[k];
        offs[k] = u32.wrap(bo[0].vertexOffsets[k]);
    }
    let d3d11.IaSetVertexBuffersFn sv = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_IASETVERTEXBUFFERS);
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
        let d3d11.CsSetUnorderedAccessViewsFn su = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS);
        su(ctx, 0, 8, mem.cast<*u8>(mem.addr(nulls)), mem.null<u32>());
        d[0].nwritten = 0;
    }
    for stage in 0..po[0].stageCount() {
        let code = po[0].stageCode(stage);
        let srvSlot = po[0].compute
            ? d3d11.ID3D11DEVICECONTEXT_CSSETSHADERRESOURCES
            : stage == 0 ? d3d11.ID3D11DEVICECONTEXT_VSSETSHADERRESOURCES : d3d11.ID3D11DEVICECONTEXT_PSSETSHADERRESOURCES;
        let smpSlot = po[0].compute
            ? d3d11.ID3D11DEVICECONTEXT_CSSETSAMPLERS
            : stage == 0 ? d3d11.ID3D11DEVICECONTEXT_VSSETSAMPLERS : d3d11.ID3D11DEVICECONTEXT_PSSETSAMPLERS;
        var nstore = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            let k = int(b.slot);
            if b.kind == ShaderBindingKind.Texture {
                let io = boundImage(s, bo, code, b);
                var srv = mem.cast<D3D11Img>(io[0].be)[0].srv;
                let d3d11.SetSlotsFn set = com(ctx, srvSlot);
                set(ctx, u32.wrap(b.hlsl), 1, mem.addr(srv));
            } else if b.kind == ShaderBindingKind.StorageImage {
                let io = boundStorageImage(s, bo, code, b);
                var uav = mem.cast<D3D11Img>(io[0].be)[0].uav;
                let d3d11.CsSetUnorderedAccessViewsFn su = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS);
                su(ctx, u32.wrap(b.hlsl), 1, mem.addr(uav), mem.null<u32>());
            } else if b.kind == ShaderBindingKind.Sampler {
                if mem.isNull(bo) || k >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {k}, and the bindings have no sampler {k}"); }
                let so = s[0].samplers.get(bo[0].samplers[k].id);
                if mem.isNull(so) { panic("gfx: bindings use a destroyed sampler"); }
                var smp = so[0].be;
                let d3d11.SetSlotsFn set = com(ctx, smpSlot);
                set(ctx, u32.wrap(b.hlsl), 1, mem.addr(smp));
            } else if b.kind == ShaderBindingKind.Storage || b.kind == ShaderBindingKind.StorageReadOnly {
                let write = b.kind == ShaderBindingKind.Storage;
                let bo2 = storageBuffer(s, bo, nstore, write, code.name);
                let x = d3dStorage(s, d, bo2, int(b.size), code.name);
                if write {
                    var uav = x[0].uav;
                    let d3d11.CsSetUnorderedAccessViewsFn su = com(ctx, d3d11.ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS);
                    su(ctx, u32.wrap(b.hlsl), 1, mem.addr(uav), mem.null<u32>());
                    // a vertex or index buffer: its draws read a copy, made on their first read after a dispatch
                    if !mem.isNull(x[0].ia) && !mem.isNull(uav) && d[0].nwritten < 16 {
                        d[0].written[d[0].nwritten] = mem.cast<u8>(x);
                        d[0].nwritten += 1;
                    }
                } else {
                    var srv = x[0].srv;
                    let d3d11.SetSlotsFn set = com(ctx, srvSlot);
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
    let d3d11.GetDataFn gd = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_GETDATA);
    var u32 done = 0;
    while gd(d[0].ctx, d[0].frameQueries[f], mem.cast<u8>(mem.addr(done)), 4, 0) == 1 {}
    d[0].queried[f] = false;
}

fn d3dCommit(*DevState s) unsafe {
    let d = d3d11State(s);
    let f = d[0].slot;
    let d3d11.SetObjectFn end = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_END);
    if !mem.isNull(d[0].disjoint[0]) {
        d3dStamp(d);
        end(d[0].ctx, d[0].stamps[f * 2 + 1]);
        end(d[0].ctx, d[0].disjoint[f]);
        d[0].timed[f] = true;
    }
    end(d[0].ctx, d[0].frameQueries[f]);
    // Submit the frame now, so that the GPU works on it while the CPU
    // makes the next one: without a swapchain nothing else flushes, and
    // the frame went to the GPU only when d3dThrottle waited for it a
    // frame later, so the wait was the frame's whole GPU time (3.8 ms a
    // frame of 1k buffer creations on d6, #587).
    let d3d11.VoidFn flush = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_FLUSH);
    if mem.isNull(d[0].swap) { flush(d[0].ctx); }
    d[0].queried[f] = true;
    d[0].slot = 1 - f;
    if !mem.isNull(d[0].swap) {
        let dxgi.PresentFn p = com(d[0].swap, dxgi.IDXGISWAPCHAIN_PRESENT);
        let tear = !s[0].vsync && (d[0].swapFlags & D11_SWAP_ALLOW_TEARING) != 0;
        p(d[0].swap, s[0].vsync ? 1 : 0, tear ? D11_PRESENT_ALLOW_TEARING : 0);
    }
    d3dThrottle(d);
    // the slot's frame is done: its query begins are numbered anew
    d3dHarvestQueries(s, d, d[0].slot, true);
    d3dReadTiming(s, d, d[0].slot);
    d3dStartTiming(d);
}

fn d3dOcc(*D3D11 d, int f) : *QueryUses unsafe { mem.offset(mem.cast<QueryUses>(mem.addr(d[0].occ)), f) }

// d3dQueryInit makes room for the occlusion queries, the first time a
// Query is made; each query object is made on its first begin.
fn d3dQueryInit(*DevState s) : void ! GfxError unsafe {
    let d = d3d11State(s);
    if !mem.isNull(d[0].occQueries[0]) { return; }
    for f in 0..2 { d[0].occQueries[f] = mem.cast<*u8>(calloc(MAX_QUERY_BEGINS, 8)); }
}

// d3dOccQuery is frame slot f's query object for begin k.
fn d3dOccQuery(*D3D11 d, int f, int k) : *u8 unsafe {
    let qs = d[0].occQueries[f];
    if mem.isNull(qs[k]) {
        var qd = d3d11.QueryDesc { query: u32(d3d11.QUERY_OCCLUSION), miscFlags: 0 };
        let d3d11.CreateQueryFn cq = com(d[0].device, d3d11.ID3D11DEVICE_CREATEQUERY);
        let h = cq(d[0].device, mem.addr(qd), mem.offset(qs, k));
        if h < 0 { panic("gfx: CreateQuery (occlusion) failed ({hr(h)})"); }
    }
    qs[k]
}

// d3dHarvestQueries reads the occlusion queries frame slot f began into
// their results: waiting for them when wait is set (the frame is done),
// else only when every one has its data.
fn d3dHarvestQueries(*DevState s, *D3D11 d, int f, bool wait) unsafe {
    let qu = d3dOcc(d, f);
    let n = qu[0].n;
    if n == 0 { return; }
    let d3d11.GetDataFn gd = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_GETDATA);
    let data = mem.alloc<i64>(n);
    defer mem.free(data);
    for k in 0..n {
        var u64 samples = 0;
        let q = d[0].occQueries[f][k];
        if wait {
            while gd(d[0].ctx, q, mem.cast<u8>(mem.addr(samples)), 8, 0) == 1 {}
        } else if gd(d[0].ctx, q, mem.cast<u8>(mem.addr(samples)), 8, u32(d3d11.ASYNC_GETDATA_DONOTFLUSH)) != 0 {
            return;
        }
        data[k] = i64.wrap(samples);
    }
    queryHarvest(s, qu, data);
}

// d3dQueryPoll harvests the previous frame's occlusion queries when
// they are all done, without waiting.
fn d3dQueryPoll(*DevState s) unsafe {
    let d = d3d11State(s);
    if mem.isNull(d[0].occQueries[0]) { return; }
    d3dHarvestQueries(s, d, 1 - d[0].slot, false);
}

fn d3dClose(*DevState s) unsafe {
    let d = d3d11State(s);
    if mem.isNull(mem.cast<u8>(d)) { return; }
    d3dDropAll(s);
    if !mem.isNull(d[0].ctx) {
        let d3d11.VoidFn cs = com(d[0].ctx, d3d11.ID3D11DEVICECONTEXT_CLEARSTATE);
        cs(d[0].ctx);
    }
    release(d[0].cb);
    release(d[0].frameQueries[0]);
    release(d[0].frameQueries[1]);
    for k in 0..2 { release(d[0].disjoint[k]); }
    for k in 0..4 { release(d[0].stamps[k]); }
    for f in 0..2 {
        if !mem.isNull(d[0].occQueries[f]) {
            for k in 0..MAX_QUERY_BEGINS { release(d[0].occQueries[f][k]); }
            free(mem.cast<u8>(d[0].occQueries[f]));
        }
        queryFree(d3dOcc(d, f));
    }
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
