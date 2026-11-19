// The Vulkan backend: libvulkan (vulkan-1.dll on Windows) loaded at run
// time, its functions reached through vkGetInstanceProcAddr and
// vkGetDeviceProcAddr into a dispatch table of `extern c fn` fields.
//
// Frames: two in flight, each with a command buffer, a fence and an
// "image acquired" semaphore; a "rendering done" semaphore per swapchain
// image. This first slice clears the swapchain image with a transfer
// (vkCmdClearColorImage) between barriers; render passes with pipelines
// replace that when draws arrive. The window surface comes from
// vkSurface (surface_<os>.bi).

import std.interop.dl;

const VK_SUCCESS = 0;
const VK_SUBOPTIMAL = 1000001003;
const VK_ERROR_OUT_OF_DATE = -1000001004;
const VK_FRAMES = 2;

struct VkApplicationInfo {
    i32 sType;
    *u8 next;
    *u8 appName;
    u32 appVersion;
    *u8 engineName;
    u32 engineVersion;
    u32 apiVersion;
}

struct VkInstanceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *VkApplicationInfo app;
    u32 layerCount;
    **u8 layers;
    u32 extensionCount;
    **u8 extensions;
}

struct VkDeviceQueueCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 family;
    u32 count;
    *f32 priorities;
}

struct VkDeviceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 queueInfoCount;
    *VkDeviceQueueCreateInfo queueInfos;
    u32 layerCount;
    **u8 layers;
    u32 extensionCount;
    **u8 extensions;
    *u8 features;
}

struct VkExtent2D {
    u32 width;
    u32 height;
}

struct VkSurfaceCapabilities {
    u32 minImageCount;
    u32 maxImageCount;
    VkExtent2D currentExtent;
    VkExtent2D minImageExtent;
    VkExtent2D maxImageExtent;
    u32 maxImageArrayLayers;
    u32 supportedTransforms;
    u32 currentTransform;
    u32 supportedCompositeAlpha;
    u32 supportedUsageFlags;
}

struct VkSwapchainCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 surface;
    u32 minImageCount;
    i32 imageFormat;
    i32 imageColorSpace;
    VkExtent2D imageExtent;
    u32 imageArrayLayers;
    u32 imageUsage;
    i32 imageSharingMode;
    u32 queueFamilyIndexCount;
    *u32 queueFamilyIndices;
    u32 preTransform;
    u32 compositeAlpha;
    i32 presentMode;
    u32 clipped;
    u64 oldSwapchain;
}

struct VkCommandPoolCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 family;
}

struct VkCommandBufferAllocateInfo {
    i32 sType;
    *u8 next;
    u64 pool;
    i32 level;
    u32 count;
}

struct VkCommandBufferBeginInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *u8 inheritance;
}

struct VkFlagsCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
}

struct VkImageSubresourceRange {
    u32 aspectMask;
    u32 baseMipLevel;
    u32 levelCount;
    u32 baseArrayLayer;
    u32 layerCount;
}

struct VkImageMemoryBarrier {
    i32 sType;
    *u8 next;
    u32 srcAccess;
    u32 dstAccess;
    i32 oldLayout;
    i32 newLayout;
    u32 srcFamily;
    u32 dstFamily;
    u64 image;
    VkImageSubresourceRange range;
}

struct VkSubmitInfo {
    i32 sType;
    *u8 next;
    u32 waitCount;
    *u64 waitSemaphores;
    *u32 waitStages;
    u32 commandBufferCount;
    **u8 commandBuffers;
    u32 signalCount;
    *u64 signalSemaphores;
}

struct VkPresentInfo {
    i32 sType;
    *u8 next;
    u32 waitCount;
    *u64 waitSemaphores;
    u32 swapchainCount;
    *u64 swapchains;
    *u32 imageIndices;
    *i32 results;
}

// Vk is the backend state: the dispatch table, then the objects.
struct Vk {
    *u8 lib;
    extern c fn(*u8, *u8) : *u8 getInstanceProcAddr;
    extern c fn(*u8, *u8) : *u8 getDeviceProcAddr;
    extern c fn(*VkInstanceCreateInfo, *u8, **u8) : i32 createInstance;
    extern c fn(*u8, *u8) destroyInstance;
    extern c fn(*u8, *u32, **u8) : i32 enumeratePhysicalDevices;
    extern c fn(*u8, *u8) getPhysicalDeviceProperties;
    extern c fn(*u8, *u32, *u8) getQueueFamilyProperties;
    extern c fn(*u8, u32, u64, *u32) : i32 getSurfaceSupport;
    extern c fn(*u8, u64, *VkSurfaceCapabilities) : i32 getSurfaceCapabilities;
    extern c fn(*u8, u64, *u32, *i32) : i32 getSurfaceFormats;
    extern c fn(*u8, u64, *u32, *i32) : i32 getSurfacePresentModes;
    extern c fn(*u8, u64, *u8) destroySurface;
    extern c fn(*u8, *VkDeviceCreateInfo, *u8, **u8) : i32 createDevice;
    extern c fn(*u8, *u8) destroyDevice;
    extern c fn(*u8, u32, u32, **u8) getDeviceQueue;
    extern c fn(*u8) : i32 deviceWaitIdle;
    extern c fn(*u8, *VkSwapchainCreateInfo, *u8, *u64) : i32 createSwapchain;
    extern c fn(*u8, u64, *u8) destroySwapchain;
    extern c fn(*u8, u64, *u32, *u64) : i32 getSwapchainImages;
    extern c fn(*u8, u64, u64, u64, u64, *u32) : i32 acquireNextImage;
    extern c fn(*u8, *VkPresentInfo) : i32 queuePresent;
    extern c fn(*u8, *VkCommandPoolCreateInfo, *u8, *u64) : i32 createCommandPool;
    extern c fn(*u8, u64, *u8) destroyCommandPool;
    extern c fn(*u8, *VkCommandBufferAllocateInfo, **u8) : i32 allocateCommandBuffers;
    extern c fn(*u8, *VkCommandBufferBeginInfo) : i32 beginCommandBuffer;
    extern c fn(*u8) : i32 endCommandBuffer;
    extern c fn(*u8, u32) : i32 resetCommandBuffer;
    extern c fn(*u8, u32, u32, u32, u32, *u8, u32, *u8, u32, *VkImageMemoryBarrier) cmdPipelineBarrier;
    extern c fn(*u8, u64, i32, *Color, u32, *VkImageSubresourceRange) cmdClearColorImage;
    extern c fn(*u8, u32, *VkSubmitInfo, u64) : i32 queueSubmit;
    extern c fn(*u8, *VkFlagsCreateInfo, *u8, *u64) : i32 createSemaphore;
    extern c fn(*u8, u64, *u8) destroySemaphore;
    extern c fn(*u8, *VkFlagsCreateInfo, *u8, *u64) : i32 createFence;
    extern c fn(*u8, u64, *u8) destroyFence;
    extern c fn(*u8, u32, *u64, u32, u64) : i32 waitForFences;
    extern c fn(*u8, u32, *u64) : i32 resetFences;

    *u8 instance;
    *u8 physical;
    *u8 device;
    *u8 queue;
    u32 family;
    u64 surface;
    u64 swapchain;
    i32 format;
    i32 colorSpace;
    i32 presentMode;
    u32 compositeAlpha;
    u32 imageCount;
    u32 imageIndex;
    [8]u64 images;
    [8]u64 renderDone;      // per swapchain image
    u64 pool;
    [2]*u8 cmd;
    [2]u64 acquired;        // per frame in flight
    [2]u64 fences;
    int frame;
}

fn vkNull<T>() : T unsafe { core.bitcast<T>(mem.null<u8>()) }

// vkSym looks a function up through getInstanceProcAddr (or the device's
// table), as the loader wants; a missing one names itself in the error.
fn vkInst<T>(*Vk v, *u8 inst, str name, ref str missing) : T unsafe {
    let p = v[0].getInstanceProcAddr(inst, name.cstr());
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn vkDev<T>(*Vk v, str name, ref str missing) : T unsafe {
    let p = v[0].getDeviceProcAddr(v[0].device, name.cstr());
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn vkCheck(i32 r, str what) : void ! GfxError {
    if r != 0 { return GfxError.Failed("{what} failed (VkResult {r})"); }
}

// fnOk reports whether a dispatch table entry was loaded.
fn fnOk<T>(T f) : bool unsafe { !mem.isNull(core.bitcast<*u8>(f)) }

// vkOpen sets up the device, or frees what it made and leaves be null.
fn vkOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match vkOpenIn(s, n) {
        Ok => {},
        Err(e) => {
            if !mem.isNull(s[0].be) { vkDestroy(mem.cast<Vk>(s[0].be)); }
            s[0].be = mem.null<u8>();
            return e;
        },
    }
}

fn vkOpenIn(*DevState s, window.Native n) : void ! GfxError unsafe {
    let libm = dl.open(VK_LIB);
    if libm == null { return GfxError.Unavailable("{VK_LIB} is not installed (no Vulkan driver)"); }
    let lib = libm;
    let gipa = lib.sym("vkGetInstanceProcAddr");
    if mem.isNull(gipa) { return GfxError.Unavailable("{VK_LIB} has no vkGetInstanceProcAddr"); }
    let v = mem.cast<Vk>(calloc(1, sizeof(Vk)));
    v[0].lib = lib.handle;
    v[0].getInstanceProcAddr = core.bitcast<extern c fn(*u8, *u8) : *u8>(gipa);
    s[0].be = mem.cast<u8>(v);
    var missing = "";
    let none = mem.null<u8>();

    // instance with the surface extensions this OS needs
    v[0].createInstance = vkInst(v, none, "vkCreateInstance", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan loader lacks {missing}"); }
    var app = VkApplicationInfo {
        sType: 0, next: none, appName: "bismuth".cstr(), appVersion: 1,
        engineName: "bismuth gfx".cstr(), engineVersion: 1, apiVersion: 4198400,   // VK_API_VERSION_1_1
    };
    // the OS's surface extension; on Linux the window's kind picks it
    let surfaceExt = n.kind == window.NATIVE_WAYLAND ? "VK_KHR_wayland_surface" : VK_SURFACE_EXT;
    var [2]*u8 exts;
    exts[0] = "VK_KHR_surface".cstr();
    exts[1] = surfaceExt.cstr();
    var ici = VkInstanceCreateInfo {
        sType: 1, next: none, flags: 0, app: mem.addr(app), layerCount: 0, layers: mem.null<*u8>(),
        extensionCount: 2, extensions: mem.cast<*u8>(mem.addr(exts)),
    };
    var inst = none;
    let r = v[0].createInstance(mem.addr(ici), none, mem.addr(inst));
    if r != 0 { return GfxError.Unavailable("vkCreateInstance failed (VkResult {r}): no driver with {surfaceExt}"); }
    v[0].instance = inst;
    v[0].destroyInstance = vkInst(v, inst, "vkDestroyInstance", ref missing);
    v[0].enumeratePhysicalDevices = vkInst(v, inst, "vkEnumeratePhysicalDevices", ref missing);
    v[0].getPhysicalDeviceProperties = vkInst(v, inst, "vkGetPhysicalDeviceProperties", ref missing);
    v[0].getQueueFamilyProperties = vkInst(v, inst, "vkGetPhysicalDeviceQueueFamilyProperties", ref missing);
    v[0].getSurfaceSupport = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceSupportKHR", ref missing);
    v[0].getSurfaceCapabilities = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", ref missing);
    v[0].getSurfaceFormats = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceFormatsKHR", ref missing);
    v[0].getSurfacePresentModes = vkInst(v, inst, "vkGetPhysicalDeviceSurfacePresentModesKHR", ref missing);
    v[0].destroySurface = vkInst(v, inst, "vkDestroySurfaceKHR", ref missing);
    v[0].createDevice = vkInst(v, inst, "vkCreateDevice", ref missing);
    v[0].getDeviceProcAddr = vkInst(v, inst, "vkGetDeviceProcAddr", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan instance lacks {missing}"); }

    match vkSurface(v, n) {
        Ok(sf) => { v[0].surface = sf; },
        Err(e) => { return e; },
    }

    // a GPU with a queue family that draws and presents to the surface;
    // discrete GPUs first, then integrated, then anything (lavapipe)
    var u32 count = 0;
    v[0].enumeratePhysicalDevices(inst, mem.addr(count), mem.null<*u8>());
    if count == 0 { return GfxError.Unavailable("no Vulkan devices"); }
    if count > 16 { count = 16; }
    var [16]*u8 pds;
    v[0].enumeratePhysicalDevices(inst, mem.addr(count), mem.cast<*u8>(mem.addr(pds)));
    let props = calloc(1, 1024);
    defer free(props);
    var best = -1;
    var bestScore = -1;
    var u32 bestFamily = 0;
    var i = 0;
    while i < int(count) {
        v[0].getPhysicalDeviceProperties(pds[i], props);
        let kind = mem.cast<i32>(props)[4];        // deviceType
        let score = kind == 2 ? 3 : kind == 1 ? 2 : 1;
        let fam = vkFindFamily(v, pds[i]);
        if fam >= 0 && score > bestScore {
            best = i;
            bestScore = score;
            bestFamily = u32.wrap(fam);
        }
        i += 1;
    }
    if best < 0 { return GfxError.Unavailable("no Vulkan device can present to this window"); }
    v[0].physical = pds[best];
    v[0].family = bestFamily;
    v[0].getPhysicalDeviceProperties(v[0].physical, props);
    let namep = mem.offset(props, 20);
    s[0].adapter = core.strFromBytes(namep, core.strlen(namep));

    // device and queue
    var f32 prio = 1.0;
    var qci = VkDeviceQueueCreateInfo { sType: 2, next: none, flags: 0, family: bestFamily, count: 1, priorities: mem.addr(prio) };
    var [1]*u8 dexts;
    dexts[0] = "VK_KHR_swapchain".cstr();
    var dci = VkDeviceCreateInfo {
        sType: 3, next: none, flags: 0, queueInfoCount: 1, queueInfos: mem.addr(qci),
        layerCount: 0, layers: mem.null<*u8>(), extensionCount: 1, extensions: mem.cast<*u8>(mem.addr(dexts)), features: none,
    };
    var dev = none;
    let rd = v[0].createDevice(v[0].physical, mem.addr(dci), none, mem.addr(dev));
    if rd != 0 { return GfxError.Failed("vkCreateDevice failed (VkResult {rd})"); }
    v[0].device = dev;
    v[0].destroyDevice = vkDev(v, "vkDestroyDevice", ref missing);
    v[0].getDeviceQueue = vkDev(v, "vkGetDeviceQueue", ref missing);
    v[0].deviceWaitIdle = vkDev(v, "vkDeviceWaitIdle", ref missing);
    v[0].createSwapchain = vkDev(v, "vkCreateSwapchainKHR", ref missing);
    v[0].destroySwapchain = vkDev(v, "vkDestroySwapchainKHR", ref missing);
    v[0].getSwapchainImages = vkDev(v, "vkGetSwapchainImagesKHR", ref missing);
    v[0].acquireNextImage = vkDev(v, "vkAcquireNextImageKHR", ref missing);
    v[0].queuePresent = vkDev(v, "vkQueuePresentKHR", ref missing);
    v[0].createCommandPool = vkDev(v, "vkCreateCommandPool", ref missing);
    v[0].destroyCommandPool = vkDev(v, "vkDestroyCommandPool", ref missing);
    v[0].allocateCommandBuffers = vkDev(v, "vkAllocateCommandBuffers", ref missing);
    v[0].beginCommandBuffer = vkDev(v, "vkBeginCommandBuffer", ref missing);
    v[0].endCommandBuffer = vkDev(v, "vkEndCommandBuffer", ref missing);
    v[0].resetCommandBuffer = vkDev(v, "vkResetCommandBuffer", ref missing);
    v[0].cmdPipelineBarrier = vkDev(v, "vkCmdPipelineBarrier", ref missing);
    v[0].cmdClearColorImage = vkDev(v, "vkCmdClearColorImage", ref missing);
    v[0].queueSubmit = vkDev(v, "vkQueueSubmit", ref missing);
    v[0].createSemaphore = vkDev(v, "vkCreateSemaphore", ref missing);
    v[0].destroySemaphore = vkDev(v, "vkDestroySemaphore", ref missing);
    v[0].createFence = vkDev(v, "vkCreateFence", ref missing);
    v[0].destroyFence = vkDev(v, "vkDestroyFence", ref missing);
    v[0].waitForFences = vkDev(v, "vkWaitForFences", ref missing);
    v[0].resetFences = vkDev(v, "vkResetFences", ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan device lacks {missing}"); }
    var q = none;
    v[0].getDeviceQueue(dev, bestFamily, 0, mem.addr(q));
    v[0].queue = q;

    // surface format: BGRA8 UNORM as on D3D11 and Metal, else the first
    var u32 nf = 0;
    v[0].getSurfaceFormats(v[0].physical, v[0].surface, mem.addr(nf), mem.null<i32>());
    if nf == 0 { return GfxError.Failed("the surface has no formats"); }
    if nf > 64 { nf = 64; }
    var [128]i32 fmts;
    v[0].getSurfaceFormats(v[0].physical, v[0].surface, mem.addr(nf), mem.cast<i32>(mem.addr(fmts)));
    v[0].format = fmts[0];
    v[0].colorSpace = fmts[1];
    var j = 0;
    while j < int(nf) {
        if fmts[2 * j] == 44 {          // VK_FORMAT_B8G8R8A8_UNORM
            v[0].format = 44;
            v[0].colorSpace = fmts[2 * j + 1];
        }
        j += 1;
    }
    // present mode: FIFO (always there) with vsync; else MAILBOX, IMMEDIATE
    v[0].presentMode = 2;
    if !s[0].vsync {
        var u32 nm = 0;
        v[0].getSurfacePresentModes(v[0].physical, v[0].surface, mem.addr(nm), mem.null<i32>());
        if nm > 16 { nm = 16; }
        var [16]i32 modes;
        v[0].getSurfacePresentModes(v[0].physical, v[0].surface, mem.addr(nm), mem.cast<i32>(mem.addr(modes)));
        var k = 0;
        while k < int(nm) {
            if modes[k] == 1 { v[0].presentMode = 1; }
            if modes[k] == 0 && v[0].presentMode == 2 { v[0].presentMode = 0; }
            k += 1;
        }
    }

    // per-frame command buffers, fences and semaphores
    var pci = VkCommandPoolCreateInfo { sType: 39, next: none, flags: 2, family: bestFamily };
    vkCheck(v[0].createCommandPool(dev, mem.addr(pci), none, mem.addr(v[0].pool)), "vkCreateCommandPool")?;
    var ai = VkCommandBufferAllocateInfo { sType: 40, next: none, pool: v[0].pool, level: 0, count: 2 };
    vkCheck(v[0].allocateCommandBuffers(dev, mem.addr(ai), mem.cast<*u8>(mem.addr(v[0].cmd))), "vkAllocateCommandBuffers")?;
    var fi = 0;
    while fi < VK_FRAMES {
        var sci = VkFlagsCreateInfo { sType: 9, next: none, flags: 0 };
        vkCheck(v[0].createSemaphore(dev, mem.addr(sci), none, mem.addr(v[0].acquired[fi])), "vkCreateSemaphore")?;
        var fci = VkFlagsCreateInfo { sType: 8, next: none, flags: 1 };     // signaled
        vkCheck(v[0].createFence(dev, mem.addr(fci), none, mem.addr(v[0].fences[fi])), "vkCreateFence")?;
        fi += 1;
    }
    vkSwapchain(s, v)?;
}

// vkFindFamily returns a queue family of pd with graphics that presents to
// the surface, or -1.
fn vkFindFamily(*Vk v, *u8 pd) : int unsafe {
    var u32 n = 0;
    v[0].getQueueFamilyProperties(pd, mem.addr(n), mem.null<u8>());
    if n > 32 { n = 32; }
    let fp = calloc(32, 24);
    defer free(fp);
    v[0].getQueueFamilyProperties(pd, mem.addr(n), fp);
    var i = 0;
    while i < int(n) {
        let flags = mem.cast<u32>(fp)[i * 6];
        var u32 ok = 0;
        v[0].getSurfaceSupport(pd, u32.wrap(i), v[0].surface, mem.addr(ok));
        if (flags & 1) != 0 && ok != 0 { return i; }
        i += 1;
    }
    -1
}

// vkSwapchain (re)creates the swapchain for the device's current size.
fn vkSwapchain(*DevState s, *Vk v) : void ! GfxError unsafe {
    let dev = v[0].device;
    let none = mem.null<u8>();
    v[0].deviceWaitIdle(dev);
    var caps = VkSurfaceCapabilities {
        minImageCount: 0, maxImageCount: 0,
        currentExtent: VkExtent2D { width: 0, height: 0 }, minImageExtent: VkExtent2D { width: 0, height: 0 },
        maxImageExtent: VkExtent2D { width: 0, height: 0 }, maxImageArrayLayers: 0, supportedTransforms: 0,
        currentTransform: 0, supportedCompositeAlpha: 0, supportedUsageFlags: 0,
    };
    vkCheck(v[0].getSurfaceCapabilities(v[0].physical, v[0].surface, mem.addr(caps)), "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")?;
    var w = u32.wrap(s[0].width);
    var h = u32.wrap(s[0].height);
    if caps.currentExtent.width != 4294967295 {
        w = caps.currentExtent.width;
        h = caps.currentExtent.height;
    }
    w = w < caps.minImageExtent.width ? caps.minImageExtent.width : w > caps.maxImageExtent.width ? caps.maxImageExtent.width : w;
    h = h < caps.minImageExtent.height ? caps.minImageExtent.height : h > caps.maxImageExtent.height ? caps.maxImageExtent.height : h;
    if w == 0 || h == 0 { return; }     // minimized: no swapchain until it has a size
    if (caps.supportedUsageFlags & 2) == 0 {
        return GfxError.Failed("the swapchain cannot be a transfer destination");
    }
    var images = caps.minImageCount + 1;
    if caps.maxImageCount != 0 && images > caps.maxImageCount { images = caps.maxImageCount; }
    if images > 8 { images = 8; }
    var alpha = u32(1);
    if (caps.supportedCompositeAlpha & 1) == 0 {
        alpha = caps.supportedCompositeAlpha & (0 - caps.supportedCompositeAlpha);   // lowest bit
    }
    let old = v[0].swapchain;
    var ci = VkSwapchainCreateInfo {
        sType: 1000001000, next: none, flags: 0, surface: v[0].surface, minImageCount: images,
        imageFormat: v[0].format, imageColorSpace: v[0].colorSpace, imageExtent: VkExtent2D { width: w, height: h },
        imageArrayLayers: 1, imageUsage: 18,     // TRANSFER_DST | COLOR_ATTACHMENT
        imageSharingMode: 0, queueFamilyIndexCount: 0, queueFamilyIndices: mem.null<u32>(),
        preTransform: caps.currentTransform, compositeAlpha: alpha, presentMode: v[0].presentMode,
        clipped: 1, oldSwapchain: old,
    };
    var u64 sc = 0;
    vkCheck(v[0].createSwapchain(dev, mem.addr(ci), none, mem.addr(sc)), "vkCreateSwapchainKHR")?;
    vkDropImages(v);
    if old != 0 { v[0].destroySwapchain(dev, old, none); }
    v[0].swapchain = sc;
    var u32 n = 8;
    vkCheck(v[0].getSwapchainImages(dev, sc, mem.addr(n), mem.cast<u64>(mem.addr(v[0].images))), "vkGetSwapchainImagesKHR")?;
    v[0].imageCount = n;
    var i = 0;
    while i < int(n) {
        var sci = VkFlagsCreateInfo { sType: 9, next: none, flags: 0 };
        vkCheck(v[0].createSemaphore(dev, mem.addr(sci), none, mem.addr(v[0].renderDone[i])), "vkCreateSemaphore")?;
        i += 1;
    }
    s[0].width = int(w);
    s[0].height = int(h);
    s[0].resized = false;
}

fn vkDropImages(*Vk v) unsafe {
    var i = 0;
    while i < int(v[0].imageCount) {
        v[0].destroySemaphore(v[0].device, v[0].renderDone[i], mem.null<u8>());
        v[0].renderDone[i] = 0;
        i += 1;
    }
    v[0].imageCount = 0;
}

fn vkBarrier(*Vk v, *u8 cb, u64 image, i32 from, i32 to, u32 srcAccess, u32 dstAccess, u32 srcStage, u32 dstStage) unsafe {
    var b = VkImageMemoryBarrier {
        sType: 45, next: mem.null<u8>(), srcAccess: srcAccess, dstAccess: dstAccess, oldLayout: from, newLayout: to,
        srcFamily: 4294967295, dstFamily: 4294967295, image: image,
        range: VkImageSubresourceRange { aspectMask: 1, baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0, layerCount: 1 },
    };
    v[0].cmdPipelineBarrier(cb, srcStage, dstStage, 0, 0, mem.null<u8>(), 0, mem.null<u8>(), 1, mem.addr(b));
}

fn vkBegin(*DevState s, Color clear) : bool unsafe {
    let v = mem.cast<Vk>(s[0].be);
    let dev = v[0].device;
    if s[0].resized || v[0].swapchain == 0 {
        match vkSwapchain(s, v) { Ok => {}, Err(e) => { return false; } }
        if v[0].swapchain == 0 { return false; }
    }
    let f = v[0].frame;
    v[0].waitForFences(dev, 1, mem.addr(v[0].fences[f]), 1, 18446744073709551615);
    var u32 idx = 0;
    let r = v[0].acquireNextImage(dev, v[0].swapchain, 18446744073709551615, v[0].acquired[f], 0, mem.addr(idx));
    if r == VK_ERROR_OUT_OF_DATE {
        s[0].resized = true;
        return false;
    }
    if r != VK_SUCCESS && r != VK_SUBOPTIMAL { return false; }
    v[0].imageIndex = idx;
    v[0].resetFences(dev, 1, mem.addr(v[0].fences[f]));
    let cb = v[0].cmd[f];
    v[0].resetCommandBuffer(cb, 0);
    var bi = VkCommandBufferBeginInfo { sType: 42, next: mem.null<u8>(), flags: 1, inheritance: mem.null<u8>() };
    v[0].beginCommandBuffer(cb, mem.addr(bi));
    let img = v[0].images[int(idx)];
    // UNDEFINED -> TRANSFER_DST_OPTIMAL, after the acquire
    vkBarrier(v, cb, img, 0, 7, 0, 4096, 4096, 4096);
    var c = clear;
    var range = VkImageSubresourceRange { aspectMask: 1, baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0, layerCount: 1 };
    v[0].cmdClearColorImage(cb, img, 7, mem.addr(c), 1, mem.addr(range));
    true
}

fn vkEnd(*DevState s) unsafe {
    let v = mem.cast<Vk>(s[0].be);
    let f = v[0].frame;
    // TRANSFER_DST_OPTIMAL -> PRESENT_SRC
    vkBarrier(v, v[0].cmd[f], v[0].images[int(v[0].imageIndex)], 7, 1000001002, 4096, 0, 4096, 8192);
}

fn vkCommit(*DevState s) unsafe {
    let v = mem.cast<Vk>(s[0].be);
    let f = v[0].frame;
    let cb = v[0].cmd[f];
    v[0].endCommandBuffer(cb);
    var u32 stage = 4096;       // the clear (a transfer) waits for the acquire
    var cbs = cb;
    let idx = int(v[0].imageIndex);
    var si = VkSubmitInfo {
        sType: 4, next: mem.null<u8>(), waitCount: 1, waitSemaphores: mem.addr(v[0].acquired[f]), waitStages: mem.addr(stage),
        commandBufferCount: 1, commandBuffers: mem.addr(cbs), signalCount: 1, signalSemaphores: mem.addr(v[0].renderDone[idx]),
    };
    v[0].queueSubmit(v[0].queue, 1, mem.addr(si), v[0].fences[f]);
    var sc = v[0].swapchain;
    var u32 ii = v[0].imageIndex;
    var pi = VkPresentInfo {
        sType: 1000001001, next: mem.null<u8>(), waitCount: 1, waitSemaphores: mem.addr(v[0].renderDone[idx]),
        swapchainCount: 1, swapchains: mem.addr(sc), imageIndices: mem.addr(ii), results: mem.null<i32>(),
    };
    let r = v[0].queuePresent(v[0].queue, mem.addr(pi));
    if r == VK_ERROR_OUT_OF_DATE || r == VK_SUBOPTIMAL { s[0].resized = true; }
    v[0].frame = (f + 1) % VK_FRAMES;
}

fn vkDestroy(*Vk v) unsafe {
    let none = mem.null<u8>();
    let dev = v[0].device;
    if !mem.isNull(dev) && !fnOk(v[0].resetFences) {
        // the device's table is incomplete: only destroy it
        if fnOk(v[0].destroyDevice) { v[0].destroyDevice(dev, none); }
    } else if !mem.isNull(dev) {
        v[0].deviceWaitIdle(dev);
        vkDropImages(v);
        var i = 0;
        while i < VK_FRAMES {
            if v[0].acquired[i] != 0 { v[0].destroySemaphore(dev, v[0].acquired[i], none); }
            if v[0].fences[i] != 0 { v[0].destroyFence(dev, v[0].fences[i], none); }
            i += 1;
        }
        if v[0].pool != 0 { v[0].destroyCommandPool(dev, v[0].pool, none); }
        if v[0].swapchain != 0 { v[0].destroySwapchain(dev, v[0].swapchain, none); }
        v[0].destroyDevice(dev, none);
    }
    if !mem.isNull(v[0].instance) {
        if v[0].surface != 0 && fnOk(v[0].destroySurface) { v[0].destroySurface(v[0].instance, v[0].surface, none); }
        if fnOk(v[0].destroyInstance) { v[0].destroyInstance(v[0].instance, none); }
    }
    // the loader stays loaded: drivers may keep threads running
    free(mem.cast<u8>(v));
}

fn vkClose(*DevState s) unsafe { vkDestroy(mem.cast<Vk>(s[0].be)); }
