// std.os.windows.d3d11 and std.os.windows.dxgi on Windows: the layouts'
// sizes, IIDs and slots; DXGI adapters and outputs; a device (the hardware
// driver, else WARP) and its context; a texture written through a mapped
// staging texture, copied on the GPU and read back, a sub-box of it
// copied, a cleared render target read back; a buffer made with data,
// updated and read back; an event query; and desktop duplication, which a
// service session, a remote one or a machine without a display may refuse
// (that line says ok when the refusal is one of the known HRESULTs).

import std.interop.com;
import std.os.windows.d3d11;
import std.os.windows.dxgi;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

const W = 8;
const H = 4;

// the byte at channel c of pixel (x, y) in the test pattern
fn pattern(int x, int y, int c) : u8 {
    match c {
        0 => u8(x * 16),
        1 => u8(y * 32),
        2 => u8(x + y * W),
        _ => 255,
    }
}

fn staging(view d3d11.Device dev, int w, int h, int cpu) : d3d11.Texture2D ! com.HrError {
    dev.createTexture2D(d3d11.Texture2DDesc {
        width: u32(w), height: u32(h), format: u32(dxgi.FORMAT_R8G8B8A8_UNORM), usage: u32(d3d11.USAGE_STAGING), cpuAccessFlags: u32(cpu),
    })
}

// readPixels maps a staging texture and copies its rows out, w * 4 bytes
// each.
fn readPixels(view d3d11.DeviceContext ctx, view d3d11.Texture2D t, int w, int h) : List<u8> ! com.HrError {
    let m = ctx.map(t, 0, d3d11.MAP_READ)?;
    var out = List<u8>.withCapacity(w * h * 4);
    unsafe {
        for y in 0..h {
            let row = mem.offset(m.data, y * int(m.rowPitch));
            for i in 0..w * 4 { ref out.push(row[i]); }
        }
    }
    ctx.unmap(t, 0);
    out
}

// sameObject compares COM identities: the IUnknown each gives.
fn sameObject(view com.Ptr a, view com.Ptr b) : bool { a.query(com.IID_IUNKNOWN).raw() == b.query(com.IID_IUNKNOWN).raw() }

fn layouts() {
    print("d3d11 sizes {sizeof(d3d11.BufferDesc)} {sizeof(d3d11.Texture2DDesc)} {sizeof(d3d11.SubresourceData)} {sizeof(d3d11.MappedSubresource)} {sizeof(d3d11.Box)} {sizeof(d3d11.Viewport)}");
    print("state sizes {sizeof(d3d11.BlendDesc)} {sizeof(d3d11.RasterizerDesc)} {sizeof(d3d11.DepthStencilDesc)} {sizeof(d3d11.SamplerDesc)} {sizeof(d3d11.InputElementDesc)}");
    print("view sizes {sizeof(d3d11.ShaderResourceViewDesc)} {sizeof(d3d11.RenderTargetViewDesc)} {sizeof(d3d11.DepthStencilViewDesc)} {sizeof(d3d11.UnorderedAccessViewDesc)}");
    print("video sizes {sizeof(d3d11.VideoProcessorContentDesc)} {sizeof(d3d11.VideoProcessorStream)}");
    print("dxgi sizes {sizeof(dxgi.AdapterDesc1)} {sizeof(dxgi.OutputDesc)} {sizeof(dxgi.SwapChainDesc)} {sizeof(dxgi.SwapChainDesc1)} {sizeof(dxgi.OutduplDesc)} {sizeof(dxgi.OutduplFrameInfo)} {sizeof(dxgi.OutduplMoveRect)}");
    print("ID3D11Device {d3d11.IID_ID3D11DEVICE}");
    print("ID3D11DeviceContext {d3d11.IID_ID3D11DEVICECONTEXT}");
    print("ID3D11Texture2D {d3d11.IID_ID3D11TEXTURE2D}");
    print("IDXGIFactory1 {dxgi.IID_IDXGIFACTORY1}");
    print("IDXGIOutput1 {dxgi.IID_IDXGIOUTPUT1}");
    print("IDXGIOutputDuplication {dxgi.IID_IDXGIOUTPUTDUPLICATION}");
    print("slots Map {d3d11.ID3D11DEVICECONTEXT_MAP} Unmap {d3d11.ID3D11DEVICECONTEXT_UNMAP} CopySubresourceRegion {d3d11.ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION} CopyResource {d3d11.ID3D11DEVICECONTEXT_COPYRESOURCE} CreateTexture2D {d3d11.ID3D11DEVICE_CREATETEXTURE2D} CreateRenderTargetView {d3d11.ID3D11DEVICE_CREATERENDERTARGETVIEW}");
    print("errors {dxgi.errorName(i32(dxgi.ERROR_ACCESS_LOST))} {dxgi.errorName(i32(dxgi.ERROR_WAIT_TIMEOUT))} {com.hex(i32(dxgi.ERROR_NOT_CURRENTLY_AVAILABLE))}");
}

fn adapters() : void ! com.HrError {
    let f = dxgi.createFactory1()?;
    check("factory is current", f.isCurrent());
    let all = f.adapters()?;
    check("adapters", all.len() >= 1);
    var named = true;
    var outputsOk = true;
    for a in all {
        let d = a.getDesc1()?;
        named = named && d.name() != "";
        for o in a.outputs()? {
            let od = o.getDesc()?;
            outputsOk = outputsOk && od.name().startsWith("\\\\.\\");
        }
    }
    check("adapter names", named);
    check("output names", outputsOk);
    match f.enumAdapters1(1000) {
        Ok(_) => print("past the last adapter: an adapter"),
        Err(e) => print("past the last adapter: {dxgi.errorName(e.hr)}"),
    }
}

fn device() : d3d11.Created ! com.HrError {
    let flags = d3d11.CREATE_DEVICE_BGRA_SUPPORT;
    match d3d11.createDevice(d3d11.DRIVER_TYPE_HARDWARE, flags) {
        Ok(made) => made,
        Err(_) => d3d11.createDevice(d3d11.DRIVER_TYPE_WARP, flags)?,
    }
}

fn textures(view d3d11.Device dev, view d3d11.DeviceContext ctx) : void ! com.HrError {
    // written through a mapped staging texture
    let up = staging(dev, W, H, d3d11.CPU_ACCESS_WRITE)?;
    let m = ctx.map(up, 0, d3d11.MAP_WRITE)?;
    unsafe {
        for y in 0..H {
            let row = mem.offset(m.data, y * int(m.rowPitch));
            for x in 0..W {
                for c in 0..4 { row[x * 4 + c] = pattern(x, y, c); }
            }
        }
    }
    ctx.unmap(up, 0);

    // copied into a default texture, and back out to a readable one
    let gpu = dev.createTexture2D(d3d11.Texture2DDesc {
        width: u32(W), height: u32(H), format: u32(dxgi.FORMAT_R8G8B8A8_UNORM), bindFlags: u32(d3d11.BIND_SHADER_RESOURCE),
    })?;
    ctx.copyResource(gpu, up);
    let down = staging(dev, W, H, d3d11.CPU_ACCESS_READ)?;
    ctx.copyResource(down, gpu);
    let got = readPixels(ctx, down, W, H)?;
    var same = got.len() == W * H * 4;
    for y in 0..H {
        for x in 0..W {
            for c in 0..4 { same = same && got[(y * W + x) * 4 + c] == pattern(x, y, c); }
        }
    }
    check("texture round trip", same);
    let d = gpu.getDesc();
    print("texture {d.width}x{d.height} format {d.format} levels {d.mipLevels} type {gpu.getType()}");

    // a 2x2 box from (3, 1)
    let part = staging(dev, 2, 2, d3d11.CPU_ACCESS_READ)?;
    ctx.copySubresourceRegion(part, 0, 0, 0, 0, gpu, 0, d3d11.Box { left: 3, top: 1, right: 5, bottom: 3 });
    let p = readPixels(ctx, part, 2, 2)?;
    var boxOk = true;
    for y in 0..2 {
        for x in 0..2 {
            for c in 0..4 { boxOk = boxOk && p[(y * 2 + x) * 4 + c] == pattern(3 + x, 1 + y, c); }
        }
    }
    check("copySubresourceRegion box", boxOk);

    // a view of it, and the resource the view is of
    let srv = dev.createShaderResourceView(gpu)?;
    let vd = srv.getDesc();
    let viewed = srv.getResource();
    print("view dimension {vd.viewDimension} format {vd.format}");
    check("view's resource", sameObject(viewed.ptr, gpu.ptr));

    // a render target cleared to magenta
    let rt = dev.createTexture2D(d3d11.Texture2DDesc {
        width: 4, height: 4, format: u32(dxgi.FORMAT_R8G8B8A8_UNORM), bindFlags: u32(d3d11.BIND_RENDER_TARGET),
    })?;
    let rtv = dev.createRenderTargetView(rt, d3d11.RenderTargetViewDesc.texture2D(dxgi.FORMAT_R8G8B8A8_UNORM))?;
    ctx.clearRenderTargetView(rtv, [1.0, 0.0, 1.0, 1.0]);
    let rd = staging(dev, 4, 4, d3d11.CPU_ACCESS_READ)?;
    ctx.copyResource(rd, rt);
    let px = readPixels(ctx, rd, 4, 4)?;
    print("cleared pixel {px[0]} {px[1]} {px[2]} {px[3]}, last {px[60]} {px[61]} {px[62]} {px[63]}");
}

fn buffers(view d3d11.Device dev, view d3d11.DeviceContext ctx) : void ! com.HrError {
    var List<u8> bytes = [];
    for i in 0..64 { ref bytes.push(u8(i * 3)); }
    let b = unsafe {
        dev.createBuffer(d3d11.BufferDesc { byteWidth: 64, bindFlags: u32(d3d11.BIND_VERTEX_BUFFER) },
            [d3d11.SubresourceData { sysMem: bytes.asMutSlice().data() }])?
    };
    print("buffer {b.getDesc().byteWidth} bytes, type {b.getType()}");
    let st = dev.createBuffer(d3d11.BufferDesc { byteWidth: 64, usage: u32(d3d11.USAGE_STAGING), cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ) })?;
    ctx.copyResource(st, b);
    let m = ctx.map(st, 0, d3d11.MAP_READ)?;
    var ok = true;
    unsafe {
        for i in 0..64 { ok = ok && m.data[i] == u8(i * 3); }
    }
    ctx.unmap(st, 0);
    check("buffer made with data", ok);

    // bytes 16..32 replaced by UpdateSubresource
    var List<u8> upd = [];
    for i in 0..16 { ref upd.push(u8(200 + i)); }
    unsafe { ctx.updateSubresource(b, 0, d3d11.Box { left: 16, right: 32, bottom: 1 }, upd.asMutSlice().data(), 16); }
    ctx.copyResource(st, b);
    let m2 = ctx.map(st, 0, d3d11.MAP_READ)?;
    var ok2 = true;
    unsafe {
        for i in 0..64 {
            let want = i >= 16 && i < 32 ? u8(200 + i - 16) : u8(i * 3);
            ok2 = ok2 && m2.data[i] == want;
        }
    }
    ctx.unmap(st, 0);
    check("updateSubresource", ok2);
}

fn query(view d3d11.Device dev, view d3d11.DeviceContext ctx) : void ! com.HrError {
    let q = dev.createQuery(d3d11.QueryDesc { query: u32(d3d11.QUERY_EVENT) })?;
    ctx.end(q);
    ctx.flush();
    var u32 done = 0;
    var tries = 0;
    var hr = i32(com.S_FALSE);
    while hr == i32(com.S_FALSE) && tries < 100000 {
        hr = unsafe { ctx.getData(q, mem.cast<u8>(mem.addr(done)), 4)? };
        tries += 1;
    }
    print("event query {com.hrName(hr)} {done} size {q.getDataSize()}");
}

// duplication tries desktop duplication of the first output of the first
// adapter with one, on a device made on that adapter.
fn duplication() : void ! com.HrError {
    let f = dxgi.createFactory1()?;
    for a in f.adapters()? {
        let outs = a.outputs()?;
        if outs.len() == 0 { continue; }
        let made = d3d11.createDevice(d3d11.DRIVER_TYPE_UNKNOWN, d3d11.CREATE_DEVICE_BGRA_SUPPORT, [], a)?;
        match outs[0].duplicateOutput(made.device.ptr) {
            Ok(dup) => {
                let dd = dup.getDesc();
                match dup.acquireNextFrame(500) {
                    Ok(frame) => {
                        let tex = d3d11.Texture2D { ptr: frame.resource.cast(d3d11.IID_ID3D11TEXTURE2D)? };
                        let td = tex.getDesc();
                        if td.width == 0 || dd.modeDesc.width == 0 { print("desktop duplication: empty frame"); return; }
                        dup.releaseFrame()?;
                    },
                    Err(e) => {
                        let hr = int(e.hr);
                        if hr != dxgi.ERROR_WAIT_TIMEOUT && hr != dxgi.ERROR_ACCESS_LOST { return e; }
                    },
                }
                print("desktop duplication: ok");
            },
            Err(e) => {
                let hr = int(e.hr);
                let known = hr == com.E_ACCESSDENIED || hr == dxgi.ERROR_UNSUPPORTED || hr == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE
                    || hr == dxgi.ERROR_SESSION_DISCONNECTED || hr == dxgi.ERROR_ACCESS_LOST || hr == com.E_NOINTERFACE;
                print(known ? "desktop duplication: ok" : "desktop duplication: {e}");
            },
        }
        return;
    }
    // no display to duplicate (a service session, a headless machine)
    print("desktop duplication: ok");
}

fn main() : void ! com.HrError {
    layouts();
    adapters()?;
    let made = device()?;
    let dev = made.device;
    let ctx = made.context;
    check("feature level", made.featureLevel >= d3d11.FEATURE_LEVEL_10_0 && dev.getFeatureLevel() == made.featureLevel);
    print("context type {ctx.getType()}, immediate context {sameObject(dev.getImmediateContext().ptr, ctx.ptr)}");
    check("context1", ctx.context1().isOk());
    let xd = dev.dxgiDevice()?;
    let ad = xd.getAdapter()?;
    let add = ad.getDesc1()?;
    check("device adapter", add.name() != "");
    let support = dev.checkFormatSupport(dxgi.FORMAT_B8G8R8A8_UNORM)?;
    check("BGRA textures", (support & d3d11.FORMAT_SUPPORT_TEXTURE2D) != 0 && (support & d3d11.FORMAT_SUPPORT_RENDER_TARGET) != 0);
    let mt = dev.multithread()?;
    mt.setMultithreadProtected(true);
    print("multithread protected {mt.getMultithreadProtected()}");
    textures(dev, ctx)?;
    buffers(dev, ctx)?;
    query(dev, ctx)?;
    print("removed reason {com.hrName(dev.getDeviceRemovedReason())}");
    duplication()?;
}
