// gfx: a thin renderer over the native GPU APIs, shaped like sokol_gfx
// and WebGPU (docs/graphics.md): a Device per window, passes that begin
// with a clear and end, and commit() to submit and present the frame.
//
//     let w = window.open({ title: "game" })?;
//     var dev = gfx.open(w, { vsync: true })?;
//     print("drawing with {dev.backend()} on {dev.adapter()}");
//     while running {
//         for e in w { match e { Resize(width, height) => dev.resize(width, height), ... } }
//         if dev.beginPass({ clear: gfx.rgb(0.1, 0.2, 0.3) }) {
//             // draw calls go here (pipelines, buffers: the next slices)
//             dev.endPass();
//         }
//         dev.commit();
//     }
//     dev.close();
//
// Backends: Vulkan on Linux and Windows (vulkan.bi), Direct3D 11 on
// Windows (d3d11_windows.bi), Metal on macOS (metal_darwin.bi). Every API
// is loaded at run time, so a program starts on any machine and open()
// says what is missing. Backend.Auto picks the first that works: Vulkan,
// then D3D11 on Windows; Metal on macOS. BISMUTH_GFX=vulkan|d3d11|metal
// overrides Auto.

import window;
import os;

enum Backend { Auto, Vulkan, D3D11, Metal }

enum GfxError {
    Unavailable(str why),    // the backend's library or driver is not there
    Failed(str why),         // it is there but refused (call, result code)
}

struct Options {
    Backend backend = Backend.Auto;
    bool    vsync = true;
}

struct Color {
    f32 r;
    f32 g;
    f32 b;
    f32 a;
}

fn rgb(f32 r, f32 g, f32 b) : Color -> Color { r: r, g: g, b: b, a: 1.0 };
fn rgba(f32 r, f32 g, f32 b, f32 a) : Color -> Color { r: r, g: g, b: b, a: a };

// PassDesc describes a pass into the window's swapchain.
struct PassDesc {
    Color clear = Color { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };
}

// DevState is the heap half of a Device; be (backend) points to the
// backend's own state.
struct DevState {
    Backend backend;
    str     adapter;
    int     width;
    int     height;
    bool    vsync;
    bool    resized;
    bool    inFrame;
    *u8     be;
}

// A Device is a handle; copies name the same device. close() it once,
// before closing its window.
struct Device {
    priv *DevState p;
}

fn backendFromEnv(Backend b) : Backend -> {
    if b != Backend.Auto { return b; }
    let e = os.env("BISMUTH_GFX") ?? "";
    match e {
        "vulkan" => Backend.Vulkan,
        "d3d11" => Backend.D3D11,
        "metal" => Backend.Metal,
        _ => Backend.Auto,
    }
}

fn open(window.Window w, Options o = Options {}) : Device ! GfxError -> unsafe {
    let p = mem.alloc<DevState>(1);
    mem.write(p, 0, DevState {
        backend: backendFromEnv(o.backend),
        adapter: "",
        width: w.width(),
        height: w.height(),
        vsync: o.vsync,
        resized: false,
        inFrame: false,
        be: mem.null<u8>(),
    });
    match sysOpen(p, w.native()) {
        Ok => Device { p: p },
        Err(e) => {
            mem.drop(p, 0);
            mem.free(p);
            return e;
        },
    }
}

impl Device {
    fn backend(view self) : Backend -> unsafe { self.p[0].backend };

    // adapter names the GPU (or software rasterizer) drawing.
    fn adapter(view self) : str -> unsafe { self.p[0].adapter };

    fn width(view self) : int -> unsafe { self.p[0].width };
    fn height(view self) : int -> unsafe { self.p[0].height };

    // resize follows the window's framebuffer size (its Resize events).
    fn resize(view self, int width, int height) -> unsafe {
        let s = self.p;
        if width == s[0].width && height == s[0].height { return; }
        s[0].width = width;
        s[0].height = height;
        s[0].resized = true;
    }

    // beginPass starts the frame's pass into the window, cleared to
    // d.clear. It returns false when there is nothing to draw into this
    // frame (a minimized window): skip to commit().
    fn beginPass(view self, PassDesc d = PassDesc {}) : bool -> unsafe {
        let s = self.p;
        if s[0].inFrame { panic("gfx: beginPass while a pass is open"); }
        if s[0].width <= 0 || s[0].height <= 0 { return false; }
        if !sysBegin(s, d.clear) { return false; }
        s[0].inFrame = true;
        true
    }

    fn endPass(view self) -> unsafe {
        let s = self.p;
        if !s[0].inFrame { panic("gfx: endPass without beginPass"); }
        sysEnd(s);
    }

    // commit submits the frame and presents it (waiting for the display's
    // refresh with vsync).
    fn commit(view self) -> unsafe {
        let s = self.p;
        if !s[0].inFrame { return; }
        s[0].inFrame = false;
        sysCommit(s);
    }

    fn close(view self) -> unsafe {
        let s = self.p;
        sysClose(s);
        mem.drop(s, 0);
        mem.free(s);
    }
}
