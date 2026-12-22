// gfx on Linux: Vulkan, drawing into the window's Wayland surface through
// VK_KHR_wayland_surface, or its X11 window through VK_KHR_xcb_surface
// (vulkan.bi asks the instance for the one the window's kind needs).

const VK_LIB = "libvulkan.so.1";
const VK_SURFACE_EXT = "VK_KHR_xcb_surface";

struct VkXcbSurfaceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *u8 connection;
    u32 window;
}

struct VkWaylandSurfaceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *u8 display;
    *u8 surface;
}

type VkCreateXcbSurface = extern c fn(*u8, *VkXcbSurfaceCreateInfo, *u8, *u64) : i32;
type VkCreateWaylandSurface = extern c fn(*u8, *VkWaylandSurfaceCreateInfo, *u8, *u64) : i32;

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError unsafe {
    if n.kind == window.NATIVE_WAYLAND { return vkWaylandSurface(v, n); }
    if n.kind != window.NATIVE_XCB { return GfxError.Unavailable("Vulkan needs an X11 or Wayland window here"); }
    var missing = "";
    let VkCreateXcbSurface create = vkInst(v, v[0].instance, "vkCreateXcbSurfaceKHR", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan lacks {missing}"); }
    var ci = VkXcbSurfaceCreateInfo { sType: 1000005000, next: mem.null<u8>(), flags: 0, connection: n.display, window: u32.wrap(core.bitcast<int>(n.window)) };
    var u64 sf = 0;
    let r = create(v[0].instance, mem.addr(ci), mem.null<u8>(), mem.addr(sf));
    if r != 0 { return GfxError.Failed("vkCreateXcbSurfaceKHR failed (VkResult {r})"); }
    sf
}

fn vkWaylandSurface(*Vk v, window.Native n) : u64 ! GfxError unsafe {
    var missing = "";
    let VkCreateWaylandSurface create = vkInst(v, v[0].instance, "vkCreateWaylandSurfaceKHR", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan lacks {missing}"); }
    var ci = VkWaylandSurfaceCreateInfo { sType: 1000006000, next: mem.null<u8>(), flags: 0, display: n.display, surface: n.window };
    var u64 sf = 0;
    let r = create(v[0].instance, mem.addr(ci), mem.null<u8>(), mem.addr(sf));
    if r != 0 { return GfxError.Failed("vkCreateWaylandSurfaceKHR failed (VkResult {r})"); }
    sf
}

fn sysOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match s[0].backend {
        Auto => { s[0].backend = Backend.Vulkan; vkOpen(s, n) },
        Vulkan => vkOpen(s, n),
        _ => GfxError.Unavailable("{s[0].backend} is not available on Linux; use Vulkan"),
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
// Intel's driver (ANV) takes memory the process may not write, then the
// kernel can't pin it and the first submit loses the device: refused here
fn sysImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError unsafe {
    if vkState(s)[0].vendor == 0x8086 && !writablePages(core.bitcast<int>(host.data()), host.len()) {
        return GfxError.Failed("importBuffer: Intel's Vulkan driver imports only memory the process may write, not read-only pages or a read-only file mapping (read the file into anonymous memory and import that)");
    }
    vkImportBuffer(s, ref o, host)
}

// writablePages says whether [addr, addr + size) is all mapped writable,
// as /proc/self/maps lists it (ascending "lo-hi perms ..." lines).
fn writablePages(int addr, int size) : bool {
    let maps = fs.readText("/proc/self/maps").or("");
    var at = addr;
    for line in maps.lines() {
        let dash = line.find("-") ?? -1;
        let sp = line.find(" ") ?? -1;
        if dash <= 0 || sp <= dash || line.len() < sp + 3 { continue; }
        let lo = hexNumber(line.sub(0, dash));
        let hi = hexNumber(line.sub(dash + 1, sp));
        if hi <= at { continue; }
        if lo > at || line.byteAt(sp + 2) != u8(119) { return false; }   // a gap, or no 'w'
        at = hi;
        if at >= addr + size { return true; }
    }
    false
}

fn hexNumber(str t) : int {
    var n = 0;
    for b in t.bytes() {
        let d = int(b);
        n = n * 16 + (d <= 57 ? d - 48 : d >= 97 ? d - 87 : d - 55);
    }
    n
}
fn sysHostImport(*DevState s) : HostImport { vkHostImport(s) }
fn sysStorageLimits(*DevState s) : StorageLimits { vkStorageLimits(s) }

// sysComputeFeatures is for the web's backend (sys_web.bi); compute.bi asks
// Vulkan itself.
fn sysComputeFeatures(*DevState s) : ComputeFeatures? { null }

// vkCopyFormat is the byte order of memory a Vulkan device copies its
// frames into (openPixels): B, G, R, A.
fn vkCopyFormat() : PixelFormat { PixelFormat.Bgra8 }
