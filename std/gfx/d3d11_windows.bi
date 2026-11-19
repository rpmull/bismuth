// The Direct3D 11 backend: d3d11.dll loaded at run time, COM methods
// called through their vtable slots as `extern c fn` values (the object
// pointer first, as COM's x64 convention is the C one). A flip-model
// swapchain (FLIP_DISCARD, two BGRA8 buffers); the hardware driver first,
// then WARP, the software rasterizer every Windows has.

import dl;

struct Guid {
    u32 a;
    u16 b;
    u16 c;
    [8]u8 d;
}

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

struct D3D {
    *u8 device;
    *u8 ctx;
    *u8 swap;
    *u8 rtv;
    bool warp;
}

type D3DCreate = extern c fn(*u8, i32, *u8, u32, *i32, u32, u32, *DxgiSwapDesc, **u8, **u8, *i32, **u8) : i32;
type ComRelease = extern c fn(*u8) : u32;
type ComQuery = extern c fn(*u8, *Guid, **u8) : i32;
type ComGetAdapter = extern c fn(*u8, **u8) : i32;
type ComGetDesc = extern c fn(*u8, *u8) : i32;
type SwapPresent = extern c fn(*u8, u32, u32) : i32;
type SwapGetBuffer = extern c fn(*u8, u32, *Guid, **u8) : i32;
type SwapResize = extern c fn(*u8, u32, u32, u32, u32, u32) : i32;
type DevCreateRtv = extern c fn(*u8, *u8, *u8, **u8) : i32;
type CtxSetTargets = extern c fn(*u8, u32, **u8, *u8);
type CtxClearRtv = extern c fn(*u8, *u8, *Color);
type CtxClearState = extern c fn(*u8);

@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 s, i32 n, *u8 out, i32 cap, *u8 def, *u8 used) : i32;

// com returns method i of a COM object's vtable.
fn com<T>(*u8 obj, int i) : T -> unsafe {
    let vtbl = mem.cast<*u8>(obj)[0];
    core.bitcast<T>(mem.cast<*u8>(vtbl)[i])
}

fn release(*u8 obj) -> unsafe {
    if mem.isNull(obj) { return; }
    let ComRelease f = com(obj, 2);
    f(obj);
}

fn guid(u32 a, u16 b, u16 c, u8 d0, u8 d1, u8 d2, u8 d3, u8 d4, u8 d5, u8 d6, u8 d7) : Guid -> {
    Guid { a: a, b: b, c: c, d: [d0, d1, d2, d3, d4, d5, d6, d7] }
}

// IID_ID3D11Texture2D {6f15aaf2-d208-4e89-9ab4-489535d34f9c}
fn iidTexture2D() : Guid -> guid(1863690994, 53768, 20105, 154, 180, 72, 149, 53, 211, 79, 156);
// IID_IDXGIDevice {54ec77fa-1377-44e6-8c32-88fd5f44c84c}
fn iidDxgiDevice() : Guid -> guid(1424783354, 4983, 17638, 140, 50, 136, 253, 95, 68, 200, 76);

fn d3dOpen(*DevState s, window.Native n) : void ! GfxError -> unsafe {
    if n.kind != window.NATIVE_WIN32 { return GfxError.Unavailable("D3D11 needs a Win32 window"); }
    let libm = dl.open("d3d11.dll");
    if libm == null { return GfxError.Unavailable("d3d11.dll is not there"); }
    let lib = libm;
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
    var [2]i32 levels;
    levels[0] = 45056;              // D3D_FEATURE_LEVEL_11_0
    levels[1] = 40960;              // D3D_FEATURE_LEVEL_10_0
    let none = mem.null<u8>();
    var swap = none;
    var dev = none;
    var ctx = none;
    var i32 got = 0;
    var warp = false;
    // D3D_DRIVER_TYPE_HARDWARE, then WARP; BGRA support
    var hr = create(none, 1, none, 32, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(desc),
        mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx));
    if hr < 0 {
        warp = true;
        hr = create(none, 5, none, 32, mem.cast<i32>(mem.addr(levels)), 2, 7, mem.addr(desc),
            mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx));
    }
    if hr == -2005270494 {          // DXGI_ERROR_NOT_CURRENTLY_AVAILABLE
        return GfxError.Unavailable("D3D11 cannot present here (HRESULT 0x887a0022): a service or ssh session has no desktop");
    }
    if hr < 0 { return GfxError.Failed("D3D11CreateDeviceAndSwapChain failed (HRESULT 0x{u32.wrap(hr):hex})"); }
    let d = mem.cast<D3D>(calloc(1, sizeof(D3D)));
    d[0].device = dev;
    d[0].ctx = ctx;
    d[0].swap = swap;
    d[0].warp = warp;
    s[0].be = mem.cast<u8>(d);
    s[0].adapter = d3dAdapterName(dev, warp);
    match d3dTarget(d) {
        Ok => {},
        Err(e) => {
            d3dClose(s);
            s[0].be = none;
            return e;
        },
    }
}

// d3dAdapterName asks DXGI for the adapter's description.
fn d3dAdapterName(*u8 dev, bool warp) : str -> unsafe {
    let fallback = warp ? "Microsoft Basic Render Driver (WARP)" : "Direct3D 11 device";
    var iid = iidDxgiDevice();
    var dx = mem.null<u8>();
    let ComQuery qi = com(dev, 0);
    if qi(dev, mem.addr(iid), mem.addr(dx)) < 0 { return fallback; }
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
    var [512]u8 buf;
    let n = WideCharToMultiByte(65001, 0, mem.cast<u16>(desc), -1, mem.cast<u8>(mem.addr(buf)), 512, mem.null<u8>(), mem.null<u8>());
    if n <= 1 { return fallback; }
    core.strFromBytes(mem.cast<u8>(mem.addr(buf)), int(n) - 1)
}

// d3dTarget makes the render target view of the swapchain's back buffer.
fn d3dTarget(*D3D d) : void ! GfxError -> unsafe {
    var iid = iidTexture2D();
    var buf = mem.null<u8>();
    let SwapGetBuffer gb = com(d[0].swap, 9);
    let hr = gb(d[0].swap, 0, mem.addr(iid), mem.addr(buf));
    if hr < 0 { return GfxError.Failed("IDXGISwapChain::GetBuffer failed (HRESULT 0x{u32.wrap(hr):hex})"); }
    var rtv = mem.null<u8>();
    let DevCreateRtv cr = com(d[0].device, 9);
    let hr2 = cr(d[0].device, buf, mem.null<u8>(), mem.addr(rtv));
    release(buf);
    if hr2 < 0 { return GfxError.Failed("CreateRenderTargetView failed (HRESULT 0x{u32.wrap(hr2):hex})"); }
    d[0].rtv = rtv;
}

fn d3dBegin(*DevState s, Color clear) : bool -> unsafe {
    let d = mem.cast<D3D>(s[0].be);
    if s[0].resized {
        s[0].resized = false;
        let CtxSetTargets cs = com(d[0].ctx, 33);
        cs(d[0].ctx, 0, mem.null<*u8>(), mem.null<u8>());
        release(d[0].rtv);
        d[0].rtv = mem.null<u8>();
        let SwapResize rs = com(d[0].swap, 13);
        if rs(d[0].swap, 0, u32.wrap(s[0].width), u32.wrap(s[0].height), 0, 0) < 0 { return false; }
        match d3dTarget(d) { Ok => {}, Err(e) => { return false; } }
    }
    if mem.isNull(d[0].rtv) { return false; }
    // flip-model presents unbind the target: bind it every frame
    var rtv = d[0].rtv;
    let CtxSetTargets st = com(d[0].ctx, 33);
    st(d[0].ctx, 1, mem.addr(rtv), mem.null<u8>());
    var c = clear;
    let CtxClearRtv cl = com(d[0].ctx, 50);
    cl(d[0].ctx, d[0].rtv, mem.addr(c));
    true
}

fn d3dEnd(*DevState s) -> {}

fn d3dCommit(*DevState s) -> unsafe {
    let d = mem.cast<D3D>(s[0].be);
    let SwapPresent p = com(d[0].swap, 8);
    p(d[0].swap, s[0].vsync ? 1 : 0, 0);
}

fn d3dClose(*DevState s) -> unsafe {
    let d = mem.cast<D3D>(s[0].be);
    if mem.isNull(mem.cast<u8>(d)) { return; }
    if !mem.isNull(d[0].ctx) {
        let CtxClearState cs = com(d[0].ctx, 110);
        cs(d[0].ctx);
    }
    release(d[0].rtv);
    release(d[0].swap);
    release(d[0].ctx);
    release(d[0].device);
    free(mem.cast<u8>(d));
}
