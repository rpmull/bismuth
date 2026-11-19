// gfx on macOS: Metal, drawing into a CAMetalLayer set on the window's
// content view. Vulkan (MoltenVK) can join later through vulkan.bi.

import objc;

const VK_LIB = "libvulkan.1.dylib";
const VK_SURFACE_EXT = "VK_EXT_metal_surface";

struct CGSize { f64 w; f64 h; }
struct MTLClearColor { f64 r; f64 g; f64 b; f64 a; }

struct Mtl {
    *u8 device;
    *u8 queue;
    *u8 layer;
    *u8 pool;           // the frame's autorelease pool
    *u8 drawable;
    *u8 cmd;
    *u8 enc;
}

fn vkSurface(*Vk v, window.Native n) : u64 ! GfxError -> GfxError.Unavailable("Vulkan on macOS (MoltenVK) is not wired up yet");

fn sysOpen(*DevState s, window.Native n) : void ! GfxError -> unsafe {
    match s[0].backend {
        Auto => { s[0].backend = Backend.Metal; },
        Metal => {},
        _ => { return GfxError.Unavailable("{s[0].backend} is not available on macOS; use Metal"); },
    }
    if n.kind != window.NATIVE_COCOA { return GfxError.Unavailable("Metal needs a Cocoa window"); }
    if !objc.load() { return GfxError.Unavailable("no Objective-C runtime"); }
    let metal = objc.framework("Metal");
    if metal == null { return GfxError.Unavailable("Metal.framework is not there"); }
    if objc.framework("QuartzCore") == null { return GfxError.Unavailable("QuartzCore.framework is not there"); }
    let createp = metal.sym("MTLCreateSystemDefaultDevice");
    if mem.isNull(createp) { return GfxError.Unavailable("Metal has no MTLCreateSystemDefaultDevice"); }
    let device = core.bitcast<extern c fn() : *u8>(createp)();
    if mem.isNull(device) { return GfxError.Unavailable("no Metal device"); }
    let pool = objc.poolPush();
    let m = mem.cast<Mtl>(calloc(1, sizeof(Mtl)));
    m[0].device = device;
    m[0].queue = objc.call(device, "newCommandQueue");
    s[0].adapter = objc.toStr(objc.call(device, "name"));
    let layer = objc.call(objc.cls("CAMetalLayer"), "layer");
    objc.call(layer, "retain");
    objc.msg1(layer, objc.sel("setDevice:"), device);
    objc.msgU(layer, objc.sel("setPixelFormat:"), 80);            // MTLPixelFormatBGRA8Unorm
    objc.msgB(layer, objc.sel("setFramebufferOnly:"), true);
    objc.msgB(layer, objc.sel("setDisplaySyncEnabled:"), s[0].vsync);
    let k = objc.msgRetF(n.display, objc.sel("backingScaleFactor"));
    objc.send<extern c fn(*u8, *u8, f64)>()(layer, objc.sel("setContentsScale:"), k);
    m[0].layer = layer;
    mtlSize(s, m);
    objc.msgB(n.window, objc.sel("setWantsLayer:"), true);
    objc.msg1(n.window, objc.sel("setLayer:"), layer);
    objc.poolPop(pool);
    s[0].be = mem.cast<u8>(m);
}

fn mtlSize(*DevState s, *Mtl m) -> unsafe {
    let size = CGSize { w: f64(s[0].width), h: f64(s[0].height) };
    objc.send<extern c fn(*u8, *u8, CGSize)>()(m[0].layer, objc.sel("setDrawableSize:"), size);
    s[0].resized = false;
}

fn sysBegin(*DevState s, Color c) : bool -> unsafe {
    let m = mem.cast<Mtl>(s[0].be);
    if s[0].resized { mtlSize(s, m); }
    m[0].pool = objc.poolPush();
    let d = objc.call(m[0].layer, "nextDrawable");
    if mem.isNull(d) {
        objc.poolPop(m[0].pool);
        return false;
    }
    m[0].drawable = d;
    let rp = objc.call(objc.cls("MTLRenderPassDescriptor"), "renderPassDescriptor");
    let ca = objc.msgU(objc.call(rp, "colorAttachments"), objc.sel("objectAtIndexedSubscript:"), 0);
    objc.msg1(ca, objc.sel("setTexture:"), objc.call(d, "texture"));
    objc.msgU(ca, objc.sel("setLoadAction:"), 2);       // MTLLoadActionClear
    objc.msgU(ca, objc.sel("setStoreAction:"), 1);      // MTLStoreActionStore
    let cc = MTLClearColor { r: f64(c.r), g: f64(c.g), b: f64(c.b), a: f64(c.a) };
    objc.send<extern c fn(*u8, *u8, MTLClearColor)>()(ca, objc.sel("setClearColor:"), cc);
    m[0].cmd = objc.call(m[0].queue, "commandBuffer");
    m[0].enc = objc.msg1(m[0].cmd, objc.sel("renderCommandEncoderWithDescriptor:"), rp);
    true
}

fn sysEnd(*DevState s) -> unsafe {
    let m = mem.cast<Mtl>(s[0].be);
    objc.call(m[0].enc, "endEncoding");
}

fn sysCommit(*DevState s) -> unsafe {
    let m = mem.cast<Mtl>(s[0].be);
    objc.msg1(m[0].cmd, objc.sel("presentDrawable:"), m[0].drawable);
    objc.call(m[0].cmd, "commit");
    objc.poolPop(m[0].pool);
}

fn sysClose(*DevState s) -> unsafe {
    let m = mem.cast<Mtl>(s[0].be);
    if mem.isNull(mem.cast<u8>(m)) { return; }
    objc.call(m[0].layer, "release");
    objc.call(m[0].queue, "release");
    objc.call(m[0].device, "release");
    free(mem.cast<u8>(m));
}
