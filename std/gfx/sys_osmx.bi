// gfx on OSMX (--target osmx): Vulkan through a driver the program links
// in and names with gfx.provideVulkan (OSMX has no Vulkan loader; with no
// driver open says so), drawing into the window's shared-memory surface:
// a window has no WSI surface, so each frame is drawn into an image of the
// device's own, and commit() copies it into the window's pixels and
// presents them (vulkan.bi, vkCopyTargets). The driver is typically a
// Venus client reaching the host's GPU through the gpu service (OSMX's
// user/gpud); any driver with a vkGetInstanceProcAddr will do.

import std.os.osmx;

const VK_LIB = "";            // no loader: provideVulkan names the driver
const VK_SURFACE_EXT = "";

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError {
    GfxError.Unavailable("OSMX windows have no Vulkan surface: gfx copies frames into them")
}

// vkCopyFormat is the window surface's byte order: the screen's
fn vkCopyFormat() : PixelFormat unsafe {
    let sc = osmx.screen();
    if sc != null && !sc.bgr { return PixelFormat.Rgba8; }
    PixelFormat.Bgra8
}

fn sysOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    if !s[0].headless && n.kind != window.NATIVE_OSMX { return GfxError.Unavailable("gfx on OSMX draws into an OSMX window"); }
    match s[0].backend {
        Auto => { s[0].backend = Backend.Vulkan; vkOpen(s, n) },
        Vulkan => vkOpen(s, n),
        _ => GfxError.Unavailable("{s[0].backend} is not available on OSMX; use Vulkan, with a driver linked in (gfx.provideVulkan)"),
    }
}

fn sysBegin(*DevState s, ref PassRec rec) : bool { vkBegin(s, ref rec) }
fn sysEnd(*DevState s, *PassRec rec) { vkEnd(s, rec) }
fn sysCommit(*DevState s) { vkCommit(s) }
fn sysClose(*DevState s) { vkClose(s) }
fn sysBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError { vkBuffer(s, ref o, data) }
fn sysImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError { vkImage(s, ref o, data) }
fn sysSupports(*DevState s, PixelFormat f, bool target) : bool { vkSupports(s, f, target) }
fn sysSampler(*DevState s, ref SamplerObj o) : void ! GfxError { vkSampler(s, ref o) }
fn sysShader(*DevState s, ref ShaderObj o) : void ! GfxError { vkShader(s, ref o) }
fn sysPipelineReady(*PipelineObj o) : bool ! GfxError { true }
fn sysPipeline(*DevState s, ref PipelineObj o) : void ! GfxError { vkPipeline(s, ref o) }
fn sysBindings(*DevState s, ref BindingsObj o) : void ! GfxError { vkBindings(s, ref o) }
fn sysUpdate(*DevState s, *BufferObj o, Slice<u8> data) { vkUpdate(s, o, data) }
fn sysUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) { vkUpdateImage(s, o, data) }
fn sysReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError { vkReadImage(s, o) }
fn sysReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError { vkReadBuffer(s, o) }
fn sysUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) { vkUpdateRegion(s, o, r, data) }
fn sysCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) { vkCopyImage(s, a, r, b, t) }
fn sysReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError { vkReadImageAsync(s, ref rb, o, r) }
fn sysReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError { vkReadBufferAsync(s, ref rb, o, offset, n) }
fn sysFinish(*DevState s) : void ! GfxError { vkFinish(s) }
fn sysReadbackReady(*DevState s, *ReadbackObj o) : bool { vkReadbackReady(s, o) }
fn sysReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError { vkReadbackTake(s, o) }
fn sysDropReadback(*DevState s, *ReadbackObj o) { vkDropReadback(s, o) }
fn sysGenerateMipmaps(*DevState s, *ImageObj o) { vkGenerateMipmaps(s, o) }
fn sysDropBuffer(*DevState s, *BufferObj o) { vkDropBuffer(s, o) }
fn sysDropImage(*DevState s, *ImageObj o) { vkDropImage(s, o) }
fn sysDropSampler(*DevState s, *SamplerObj o) { vkDropSampler(s, o) }
fn sysDropShader(*DevState s, *ShaderObj o) { vkDropShader(s, o) }
fn sysDropPipeline(*DevState s, *PipelineObj o) { vkDropPipeline(s, o) }
fn sysDropBindings(*DevState s, *BindingsObj o) { vkDropBindings(s, o) }
fn sysQueryInit(*DevState s) : void ! GfxError { vkQueryInit(s) }
fn sysQueryPoll(*DevState s) { vkQueryPoll(s) }
fn sysImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError unsafe { vkImportBuffer(s, ref o, host) }
fn sysHostImport(*DevState s) : HostImport { vkHostImport(s) }
fn sysStorageLimits(*DevState s) : StorageLimits { vkStorageLimits(s) }

// sysComputeFeatures is for the web's backend (sys_web.bi); compute.bi asks
// Vulkan itself.
fn sysComputeFeatures(*DevState s) : ComputeFeatures? { null }
