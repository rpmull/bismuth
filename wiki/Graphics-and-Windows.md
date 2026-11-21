# Windows and graphics

Bismuth's standard library opens native windows and drives the GPU with no
third-party dependencies: no SDL, GLFW or bgfx. Every system API is loaded
at run time, so a program that uses graphics still **starts on any
machine** and gets an error value, not a loader failure, when a driver is
missing.

| Namespace | What it does | Backends |
|---|---|---|
| `std.window` | native windows and input events | Win32, Wayland (xdg-shell) and X11 (xcb), Cocoa |
| `std.gfx` | a GPU device: buffers, images, pipelines, draws from any thread, presentation | Vulkan (Linux, Windows), Direct3D 12 and 11 (Windows), Metal (macOS) |
| `std.gfx.image` | CPU-side images | (see [System modules](System-Modules.md#image)) |
| `std.ui` | an immediate-mode GUI that draws with `gfx`'s GUI shaders | (see [User interfaces](User-Interfaces.md)) |
| `std.interop.objc` | the Objective-C runtime | macOS |

`gfx` draws: buffers, images, samplers and pipelines made from
descriptor literals, [shaders written in Bismuth](#shaders) and compiled
by `bic`, and per-thread encoders that record draws. Compute passes,
mipmaps and MSAA come next ([Roadmap](Roadmap.md)). The full design, including the comparison with
SDL, GLFW, sokol, bgfx and WebGPU, is in
[`docs/graphics.md`](../docs/graphics.md).

## A window with a rendered frame

This is [`examples/window/main.bi`](../examples/window/main.bi), trimmed:

```bismuth
import std.window;
import std.gfx;
import std.os;
import std.time;

fn main() {
    let w = match window.open({ title: "bismuth", width: 960, height: 540 }) {
        Ok(w) => w,
        Err(e) => { eprint("window: {e}"); os.exit(1); },
    };
    let dev = match gfx.open(w, { vsync: true }) {
        Ok(d) => d,
        Err(e) => { eprint("gfx: {e}"); w.close(); os.exit(1); },
    };
    print("backend {dev.backend()} on {dev.adapter()}");

    var running = true;
    var t = 0.0;
    var last = time.now();
    while running {
        for e in w {                                   // drain this frame's events
            match e {
                Close => { running = false; },
                Resize(width, height) => dev.resize(width, height),
                KeyDown(k, repeat) => {
                    if k == window.Key.Escape { running = false; }
                },
                _ => {},
            }
        }
        let now = time.now();
        t += f32((now - last).secs());
        last = now;

        let c = gfx.rgb(0.5 + 0.5 * sin(t.rad), 0.5 + 0.5 * sin((t + 2.1).rad), 0.5);
        if dev.beginPass({ clear: c }) {               // false while minimized
            dev.endPass();
        }
        dev.commit();                                  // submit and present
    }
    dev.close();
    w.close();
}
```

```bash
bic run examples/window/main.bi                    # Esc or close the window to quit
bic run examples/window/main.bi --backend d3d11    # vulkan, d3d11 or metal
bic build --gui --target windows examples/window/main.bi   # no console window on Windows
bic build --app --icon compiler/assets/bismuth-app.png --target macos examples/window/main.bi   # main.app
```

### Shipping it: icons and app bundles

A window program that people install wants an icon and, on macOS, an app
bundle. `bic build --app --icon icon.png` gives both from one command
line: on Windows a GUI-subsystem `.exe` with the icon, version information
and a manifest declaring per-monitor DPI awareness; on macOS a
`Name.app` with `Info.plist` (`NSHighResolutionCapable`, so the window
gets Retina pixels), `AppIcon.icns` and an ad-hoc bundle signature. Name
and version it with `--app-name`, `--app-id` and `--app-version`. See
[Tooling](Tooling.md#gui-programs-icons-and-app-bundles) for the flags and
[`docs/tooling.md`](../docs/tooling.md#developer-id-signing-and-notarization)
for Developer ID signing and notarization.

## window

```bismuth
let w = window.open({ title: "my game", width: 1280, height: 720, resizable: true })?;
```

`window.open(Options { title, width, height, resizable }) : Window ! WindowError`

Iterating a `Window` (`for e in w`) yields this frame's `Event`s without
blocking:

| Event | Fields |
|---|---|
| `Close` | the user asked to close |
| `Resize` | `width`, `height` |
| `KeyDown` | `key`, `repeat` |
| `KeyUp` | `key` |
| `MouseMove` | `x`, `y` (`f32`, pixels) |
| `MouseDown`, `MouseUp` | `button` (`MouseButton`) |
| `Scroll` | `dx`, `dy` (wheel notches or trackpad lines) |
| `Focus` | `focused` |
| `Text` | `text` (`str`, UTF-8): typed text, after `w.textInput(true)` (Wayland so far) |

`Window` also has `width()`, `height()`, `setTitle(str)`, `textInput(bool)`
(turns `Text` events on; off at first, so a game's keys never meet an input
method), `native()` (the OS handle, for your own C interop) and `close()`.

Platforms: **Win32** on Windows; on Linux **Wayland** (`xdg-shell`) when
`WAYLAND_DISPLAY` is set, else **X11 through xcb**; **Cocoa** on macOS,
driven through the `objc` module. Programs built with `--gui` (or `--app`)
on Windows start without a console window and use the icon given with
`--icon` for their windows.

On Wayland, the window's decorations come from the compositor where it
offers them (KDE, wlroots compositors) and from libdecor elsewhere (GNOME,
weston); text comes from libxkbcommon and the compositor's input method
(`zwp_text_input_v3`). Everything is loaded at run time, and the program
falls back to X11 (XWayland) when `libwayland-client` is missing.
`BISMUTH_WINDOW=x11` or `BISMUTH_WINDOW=wayland` picks one,
`BISMUTH_LIBDECOR=0` turns libdecor off. A Wayland window shows nothing
until something draws into it, so a window without `gfx` shows a black
frame; once `native()` has been called (as `gfx.open` does), the renderer's
frames are what shows.

## gfx

This is [`examples/triangle/main.bi`](../examples/triangle/main.bi), trimmed:

```bismuth
let dev = gfx.open(w, { vsync: true })?;
// the pipeline takes its vertex layout and bindings from the shaders' types
let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs) })?;
var vertices = List<gfx.ColorVertex>();
ref vertices.push(gfx.ColorVertex { pos: vec3(0.0, 0.6, 0.0), color: vec4(1.0, 0.3, 0.2, 1.0) });
ref vertices.push(gfx.ColorVertex { pos: vec3(-0.6, -0.45, 0.0), color: vec4(0.2, 0.9, 0.3, 1.0) });
ref vertices.push(gfx.ColorVertex { pos: vec3(0.6, -0.45, 0.0), color: vec4(0.2, 0.4, 1.0, 1.0) });
let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vertices) })?;
let bind = dev.bindings({ vertex: [vb] })?;

while running {
    // ... events, dev.resize on Resize ...
    if dev.beginPass({ clear: gfx.rgb(0.08, 0.08, 0.1) }) {     // false while minimized
        var enc = dev.encoder();                                // one per thread
        ref enc.setPipeline(pip);
        ref enc.setBindings(bind);
        ref enc.setUniforms(0, gfx.Transform { mvp: mat4.rotateZ(angle) });
        ref enc.draw(0, 3);
        dev.endPass();
    }
    dev.commit();                                               // submit and present
}
dev.close();
```

```bash
bic run examples/triangle/main.bi
bic run examples/sprites/main.bi --count 20000 --threads 4   # textured, blended, recorded on 4 threads
bic run examples/sprites/main.bi --backend d3d12            # vulkan, d3d12, d3d11 or metal
```

| | |
|---|---|
| `gfx.open(window, Options { backend, vsync, depth, debug }) : Device ! GfxError` | `depth: true` gives the window a depth buffer; `debug: true` (or `BISMUTH_GFX_DEBUG=1`) turns on the API's validation layer where installed |
| `gfx.headless(Options) : Device ! GfxError` | no window: draw into images and read them back (tests, tools, servers) |
| `dev.buffer({ usage: .Vertex/.Index, data, size, dynamic })` | `gfx.bytes(list)` views a list as bytes; `dev.update(buf, bytes)` rewrites a dynamic buffer once a frame |
| `dev.image({ width, height, format, data, renderTarget })` | `Rgba8`, `Bgra8`, `R8`, `Rgba16F`, `Rgba32F`, `Depth32F`; `dev.updateImage`; `dev.readImage` reads a render target back |
| `dev.sampler({ filter, wrap })` | `.Nearest`/`.Linear`, `.Clamp`/`.Repeat`/`.Mirror` |
| `dev.pipeline({ vertex, fragment, blend, cull, frontFace, depthCompare, depthWrite, primitive, indexType, colorFormat, depthFormat })` | everything but the resources; formats default to the window's |
| `dev.bindings({ vertex: [vb], index: ib, images: [img], samplers: [smp] })` | a stage's k-th texture and sampler read `images[k]` and `samplers[k]` |
| `dev.beginPass({ clear, action, color, depth })`, `dev.endPass()` | into the window, or into a render target image |
| `dev.encoder()` | for the open pass; record on any thread, one encoder per thread |
| `enc.setPipeline`, `setBindings`, `setUniforms(slot, value)`, `setScissor`, `setViewport`, `draw`, `drawIndexed` | |
| `dev.commit()` | submit and present |
| `dev.destroyBuffer(b)` … `destroyBindings`, `dev.close()` | objects go once the GPU is done with them |
| `dev.resize(w, h)`, `dev.backend()`, `dev.adapter()`, `dev.width()`, `dev.height()`, `dev.stats()` | |

Objects are named by generational 32-bit handles, so a destroyed object's
handle is refused instead of reaching whatever reuses its slot. A
uniform block set with `setUniforms` is copied when recorded, so the value
can change right after. `BISMUTH_GFX=vulkan|d3d12|d3d11|metal` overrides
the backend choice. When a driver is missing, `gfx.open` returns
`GfxError.Unavailable` with the reason.

| OS | Backend | Status |
|---|---|---|
| Linux | Vulkan 1.3 or 1.2 with dynamic rendering (Wayland or xcb surface) | tested: pixels against the CPU rasterizer on lavapipe, AMD iGPUs (RADV) run the benchmarks; the examples run under Xvfb and headless weston in CI |
| Windows | Vulkan, Direct3D 12, Direct3D 11 | tested in CI on an AMD RX 6600 XT, headless pixel tests on each; D3D12 and D3D11 fall back to WARP, so they work in VMs |
| macOS | Metal | builds; not yet run (#26) |

How it compares with bgfx on the same scenes is in
[`bench/gfx/RESULTS.md`](../bench/gfx/RESULTS.md).

## Shaders

Shaders are Bismuth functions marked `@vertex`, `@fragment` or
`@compute(x, y, z)`, written in a subset of the language (numbers,
vectors, `mat4`, structs, fixed arrays, `if` and loops; no strings, heap
or closures). `bic` compiles them to SPIR-V for Vulkan, Metal Shading
Language and HLSL for Direct3D, with no external tools, and checks the
subset with ordinary compile errors. The parameter and result types are
the interface, so a vertex buffer's layout is its struct and a uniform
block is a struct too:

```bismuth
struct Vertex { vec2 pos; vec2 uv; Rgba8 color; }            // a vertex buffer: one attribute per field
struct Varyings { @position vec4 pos; vec2 uv; vec4 color; }  // what the vertex stage hands on
struct Globals { mat4 proj; }                                // a uniform block

@vertex
fn spriteVs(Vertex v, @uniform Globals g) : Varyings {
    Varyings { pos: g.proj * vec4(v.pos, 0.0, 1.0), uv: v.uv, color: v.color.toVec4() }
}

@fragment
fn spriteFs(Varyings i, Texture2D tex, Sampler smp) : vec4 {
    tex.sample(smp, i.uv) * i.color
}

fn main() {
    let vs = core.shader(spriteVs);        // compiled at compile time: vs.spirv, vs.msl, vs.hlsl
    print("{vs.entry}: {vs.attrCount} attributes, stride {vs.buffers[0].stride}");
    // the same function on the CPU, for tests
    let o = spriteVs(Vertex { pos: vec2(1.0, 2.0), uv: vec2(0.0), color: Rgba8.new(255, 0, 0, 255) },
                     Globals { proj: mat4.identity() });
    print("{o.pos}");
}
```

- **Stages and parameters.** A struct parameter is a vertex buffer (vertex
  stage) or the varyings (fragment stage), `@uniform` marks a uniform block,
  `Texture2D` and `Sampler` are bindings, `Slice<T>` is a storage buffer
  for compute, and `@vertexIndex`, `@globalId` and friends are system
  values.
- **`core.shader(fn)`** returns a `ShaderCode`: the three compiled forms,
  the vertex buffers and attributes, and where each binding goes on Vulkan,
  Metal and Direct3D. `bic shader file.bi -o out` writes the `.spv`,
  `.metal` and `.hlsl` files for inspection.
- **Built-in shaders** in `std.gfx`: `colorVs`/`colorFs` (colored
  vertices), `spriteVs`/`spriteFs` (textured quads) and `uiVs`/`uiFs` (GUI:
  pixel positions, an atlas, 8-bit colors; what [`std.ui`](User-Interfaces.md)
  draws with).
- **On the CPU** they are ordinary functions: `Texture2D.new(w, h, texels)`
  and `Sampler { filter: SamplerFilter.Nearest }` sample on the CPU, and
  `bic run --interp` steps through them in the IR interpreter.

The design and the full subset are in
[`docs/shaders.md`](../docs/shaders.md).

## Using another graphics library

Nothing stops you from using raylib, SDL or your own engine instead:
generate bindings with `bic bindgen` and call them directly
([C interop](C-Interop.md)). `examples/particles` shows the pattern with a
raylib-style API.

## objc

`import std.interop.objc;` exposes the Objective-C runtime on macOS:

| | |
|---|---|
| `objc.load() : bool`, `objc.framework(name) : dl.Lib?` | open libobjc; load a system framework so its classes register |
| `objc.cls(name)`, `objc.sel(name)` | classes and selectors, as `*u8` |
| `objc.msg0(obj, sel)`, `msg1`, `msgU`, `msgB`, `msgRetU`, `msgRetF`, `objc.call(obj, "selector")` | the common message shapes |
| `objc.send<T>()`, `objc.sendStret<T>()` | `objc_msgSend` as any C function pointer type `T`, for other shapes |
| `objc.nsString(str)`, `objc.toStr(nsstring)` | strings |
| `objc.subclass(name, base, methods)`, `setTag`/`tag` | define classes (delegates, views) at run time, with `export c fn` methods |
| `objc.poolPush()`, `objc.poolPop()` | autorelease pools |

`std/window/window_darwin.bi` and `std/gfx/sys_darwin.bi` are complete examples of
driving Cocoa and Metal this way.
