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

fn sysBegin(*DevState s, Color c) : bool { vkBegin(s, c) }
fn sysEnd(*DevState s) { vkEnd(s) }
fn sysCommit(*DevState s) { vkCommit(s) }
fn sysClose(*DevState s) { vkClose(s) }
