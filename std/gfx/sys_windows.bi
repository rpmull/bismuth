// gfx on Windows: Vulkan through VK_KHR_win32_surface, else Direct3D 12
// (d3d12_windows.bi), else Direct3D 11 (d3d11_windows.bi), which every
// Windows 10/11 machine has, falling back to the WARP software rasterizer
// without a GPU.

const VK_LIB = "vulkan-1.dll";
const VK_SURFACE_EXT = "VK_KHR_win32_surface";

struct VkWin32SurfaceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *u8 hinstance;
    *u8 hwnd;
}

type VkCreateWin32Surface = extern c fn(*u8, *VkWin32SurfaceCreateInfo, *u8, *u64) : i32;

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError unsafe {
    if n.kind != window.NATIVE_WIN32 { return GfxError.Unavailable("Vulkan needs a Win32 window here"); }
    var missing = "";
    let VkCreateWin32Surface create = vkInst(v, v[0].instance, "vkCreateWin32SurfaceKHR", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan lacks {missing}"); }
    var ci = VkWin32SurfaceCreateInfo { sType: 1000009000, next: mem.null<u8>(), flags: 0, hinstance: n.display, hwnd: n.window };
    var u64 sf = 0;
    let r = create(v[0].instance, mem.addr(ci), mem.null<u8>(), mem.addr(sf));
    if r != 0 { return GfxError.Failed("vkCreateWin32SurfaceKHR failed (VkResult {r})"); }
    sf
}

fn sysOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match s[0].backend {
        Auto => {
            // Vulkan, then Direct3D 12, then Direct3D 11 (with WARP, it always works)
            s[0].backend = Backend.Vulkan;
            match vkOpen(s, n) { Ok => { return; }, Err(e) => {} }
            s[0].backend = Backend.D3D12;
            match d12Open(s, n) { Ok => { return; }, Err(e) => {} }
            s[0].backend = Backend.D3D11;
            d3dOpen(s, n)
        },
        Vulkan => vkOpen(s, n),
        D3D12 => d12Open(s, n),
        D3D11 => d3dOpen(s, n),
        Metal => GfxError.Unavailable("Metal is not available on Windows"),
        WebGPU => GfxError.Unavailable("WebGPU is the web's (--target web); use Vulkan, D3D12 or D3D11"),
    }
}

fn sysPipelineReady(*PipelineObj o) : bool ! GfxError { true }

fn sysBegin(*DevState s, ref PassRec rec) : bool unsafe {
    match s[0].backend { Vulkan => vkBegin(s, ref rec), D3D12 => d12Begin(s, ref rec), _ => d3dBegin(s, ref rec) }
}
fn sysEnd(*DevState s, *PassRec rec) unsafe {
    match s[0].backend { Vulkan => vkEnd(s, rec), D3D12 => d12End(s, rec), _ => d3dEnd(s, rec) }
}
fn sysCommit(*DevState s) unsafe {
    match s[0].backend { Vulkan => vkCommit(s), D3D12 => d12Commit(s), _ => d3dCommit(s) }
}
fn sysClose(*DevState s) unsafe {
    match s[0].backend { Vulkan => vkClose(s), D3D12 => d12Close(s), _ => d3dClose(s) }
}
fn sysBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkBuffer(s, ref o, data), D3D12 => d12Buffer(s, ref o, data), _ => d3dBuffer(s, ref o, data) }
}
fn sysImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkImage(s, ref o, data), D3D12 => d12Image(s, ref o, data), _ => d3dImage(s, ref o, data) }
}
fn sysSupports(*DevState s, PixelFormat f, bool target) : bool unsafe {
    match s[0].backend { Vulkan => vkSupports(s, f, target), D3D12 => d12Supports(s, f, target), _ => d3dSupports(s, f, target) }
}
fn sysSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkSampler(s, ref o), D3D12 => d12Sampler(s, ref o), _ => d3dSampler(s, ref o) }
}
fn sysShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkShader(s, ref o), D3D12 => d12Shader(s, ref o), _ => d3dShader(s, ref o) }
}
fn sysPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkPipeline(s, ref o), D3D12 => d12Pipeline(s, ref o), _ => d3dPipeline(s, ref o) }
}
fn sysBindings(*DevState s, ref BindingsObj o) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkBindings(s, ref o), D3D12 => d12Bindings(s, ref o), _ => d3dBindings(s, ref o) }
}
fn sysUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    match s[0].backend { Vulkan => vkUpdate(s, o, data), D3D12 => d12Update(s, o, data), _ => d3dUpdate(s, o, data) }
}
fn sysUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    match s[0].backend { Vulkan => vkUpdateImage(s, o, data), D3D12 => d12UpdateImage(s, o, data), _ => d3dUpdateImage(s, o, data) }
}
fn sysReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    match s[0].backend { Vulkan => vkReadImage(s, o), D3D12 => d12ReadImage(s, o), _ => d3dReadImage(s, o) }
}
fn sysReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    match s[0].backend { Vulkan => vkReadBuffer(s, o), D3D12 => d12ReadBuffer(s, o), _ => d3dReadBuffer(s, o) }
}
fn sysUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    match s[0].backend { Vulkan => vkUpdateRegion(s, o, r, data), D3D12 => d12UpdateRegion(s, o, r, data), _ => d3dUpdateRegion(s, o, r, data) }
}
fn sysCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    match s[0].backend { Vulkan => vkCopyImage(s, a, r, b, t), D3D12 => d12CopyImage(s, a, r, b, t), _ => d3dCopyImage(s, a, r, b, t) }
}
fn sysReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkReadImageAsync(s, ref rb, o, r), D3D12 => d12ReadImageAsync(s, ref rb, o, r), _ => d3dReadImageAsync(s, ref rb, o, r) }
}
fn sysReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    match s[0].backend {
        Vulkan => vkReadBufferAsync(s, ref rb, o, offset, n),
        D3D12 => d12ReadBufferAsync(s, ref rb, o, offset, n),
        _ => d3dReadBufferAsync(s, ref rb, o, offset, n),
    }
}
fn sysFinish(*DevState s) : void ! GfxError unsafe {
    // Direct3D 11 waits in Map
    match s[0].backend { Vulkan => vkFinish(s), D3D12 => d12Finish(s), _ => {} }
}
fn sysReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe {
    match s[0].backend { Vulkan => vkReadbackReady(s, o), D3D12 => d12ReadbackReady(s, o), _ => d3dReadbackReady(s, o) }
}
fn sysReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    match s[0].backend { Vulkan => vkReadbackTake(s, o), D3D12 => d12ReadbackTake(s, o), _ => d3dReadbackTake(s, o) }
}
fn sysDropReadback(*DevState s, *ReadbackObj o) unsafe {
    match s[0].backend { Vulkan => vkDropReadback(s, o), D3D12 => d12DropReadback(s, o), _ => d3dDropReadback(s, o) }
}
fn sysGenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    match s[0].backend { Vulkan => vkGenerateMipmaps(s, o), D3D12 => d12GenerateMipmaps(s, o), _ => d3dGenerateMipmaps(s, o) }
}
fn sysDropBuffer(*DevState s, *BufferObj o) unsafe {
    match s[0].backend { Vulkan => vkDropBuffer(s, o), D3D12 => d12DropBuffer(s, o), _ => d3dDropBuffer(s, o) }
}
fn sysDropImage(*DevState s, *ImageObj o) unsafe {
    match s[0].backend { Vulkan => vkDropImage(s, o), D3D12 => d12DropImage(s, o), _ => d3dDropImage(s, o) }
}
fn sysDropSampler(*DevState s, *SamplerObj o) unsafe {
    match s[0].backend { Vulkan => vkDropSampler(s, o), D3D12 => d12DropSampler(s, o), _ => d3dDropSampler(s, o) }
}
fn sysDropShader(*DevState s, *ShaderObj o) unsafe {
    match s[0].backend { Vulkan => vkDropShader(s, o), D3D12 => d12DropShader(s, o), _ => d3dDropShader(s, o) }
}
fn sysDropPipeline(*DevState s, *PipelineObj o) unsafe {
    match s[0].backend { Vulkan => vkDropPipeline(s, o), D3D12 => d12DropPipeline(s, o), _ => d3dDropPipeline(s, o) }
}
fn sysDropBindings(*DevState s, *BindingsObj o) unsafe {
    match s[0].backend { Vulkan => vkDropBindings(s, o), D3D12 => d12DropBindings(s, o), _ => d3dDropBindings(s, o) }
}
fn sysQueryInit(*DevState s) : void ! GfxError unsafe {
    match s[0].backend { Vulkan => vkQueryInit(s), D3D12 => d12QueryInit(s), _ => d3dQueryInit(s) }
}
fn sysQueryPoll(*DevState s) unsafe {
    match s[0].backend { Vulkan => vkQueryPoll(s), D3D12 => d12QueryPoll(s), _ => d3dQueryPoll(s) }
}
fn sysImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError unsafe {
    match s[0].backend {
        Vulkan => vkImportBuffer(s, ref o, host),
        _ => GfxError.Unavailable("{s[0].backend} does not import host memory; Vulkan does"),
    }
}
fn sysHostImport(*DevState s) : HostImport unsafe {
    match s[0].backend {
        Vulkan => vkHostImport(s),
        // D3D12 could through OpenExistingHeapFromAddress; std.gfx does not yet
        _ => HostImport { supported: false, why: "{s[0].backend} does not import host memory; Vulkan does", alignment: 0, maxSize: 0 },
    }
}
fn sysStorageLimits(*DevState s) : StorageLimits unsafe {
    // D3D12 binds storage buffers as root views at an address: 16-byte steps
    // keep them aligned for every element type
    match s[0].backend { Vulkan => vkStorageLimits(s), D3D12 => StorageLimits { offsetAlignment: 16, maxRange: 0 }, _ => StorageLimits { offsetAlignment: 16, maxRange: 0 } }
}

// sysComputeFeatures is for the web's backend (sys_web.bi); compute.bi asks
// Vulkan and Direct3D itself.
fn sysComputeFeatures(*DevState s) : ComputeFeatures? { null }

// vkCopyFormat is the byte order of memory a Vulkan device copies its
// frames into (openPixels): B, G, R, A.
fn vkCopyFormat() : PixelFormat { PixelFormat.Bgra8 }
