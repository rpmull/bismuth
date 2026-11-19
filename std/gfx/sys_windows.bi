// gfx on Windows: Vulkan through VK_KHR_win32_surface, else Direct3D 11
// (d3d11_windows.bi), which every Windows 10/11 machine has, falling back
// to the WARP software rasterizer without a GPU.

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

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError -> unsafe {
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

fn sysOpen(*DevState s, window.Native n) : void ! GfxError -> unsafe {
    match s[0].backend {
        Auto => {
            s[0].backend = Backend.Vulkan;
            match vkOpen(s, n) { Ok => { return; }, Err(e) => {} }
            s[0].backend = Backend.D3D11;
            d3dOpen(s, n)
        },
        Vulkan => vkOpen(s, n),
        D3D11 => d3dOpen(s, n),
        Metal => GfxError.Unavailable("Metal is not available on Windows"),
    }
}

fn sysBegin(*DevState s, Color c) : bool -> unsafe { s[0].backend == Backend.Vulkan ? vkBegin(s, c) : d3dBegin(s, c) };
fn sysEnd(*DevState s) -> unsafe { if s[0].backend == Backend.Vulkan { vkEnd(s); } else { d3dEnd(s); } };
fn sysCommit(*DevState s) -> unsafe { if s[0].backend == Backend.Vulkan { vkCommit(s); } else { d3dCommit(s); } };
fn sysClose(*DevState s) -> unsafe { if s[0].backend == Backend.Vulkan { vkClose(s); } else { d3dClose(s); } };
