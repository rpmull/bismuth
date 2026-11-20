# Windows and graphics

Bismuth's standard library opens native windows and drives the GPU with no
third-party dependencies: no SDL, GLFW or bgfx. Every system API is loaded
at run time, so a program that uses graphics still **starts on any
machine** and gets an error value, not a loader failure, when a driver is
missing.

| Namespace | What it does | Backends |
|---|---|---|
| `std.window` | native windows and input events | Win32, Wayland (xdg-shell) and X11 (xcb), Cocoa |
| `std.gfx` | a GPU device, passes, presentation | Vulkan (Linux, Windows), Direct3D 11 (Windows), Metal (macOS) |
| `std.gfx.image` | CPU-side images | (see [System modules](System-Modules.md#image)) |
| `std.ui` | an immediate-mode GUI that draws with `gfx`'s GUI shaders | (see [User interfaces](User-Interfaces.md)) |
| `std.interop.objc` | the Objective-C runtime | macOS |

The renderer is being built in slices. **Today `gfx` clears and presents
frames**, and [shaders are written in Bismuth](#shaders) and compiled by
`bic`; buffers, pipelines and draws come in the next slice
([Roadmap](Roadmap.md)). The full design, including the comparison with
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
bic build --app --icon install/assets/bismuth-app.png --target macos examples/window/main.bi   # main.app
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

```bismuth
let dev = gfx.open(w, { backend: gfx.Backend.Auto, vsync: true })?;
```

| | |
|---|---|
| `gfx.open(window, Options { backend, vsync }) : Device ! GfxError` | `Backend.Auto` picks Vulkan, then D3D11 on Windows, and Metal on macOS |
| `dev.beginPass(PassDesc { clear }) : bool` | start drawing into the swapchain; `false` when there's nothing to draw into (minimized) |
| `dev.endPass()`, `dev.commit()` | end the pass; submit and present |
| `dev.resize(w, h)` | after a `Resize` event |
| `dev.backend()`, `dev.adapter()`, `dev.width()`, `dev.height()` | what you got |
| `gfx.rgb(r, g, b)`, `gfx.rgba(r, g, b, a)` | colors from floats |
| `dev.close()` | |

`BISMUTH_GFX=vulkan|d3d11|metal` overrides the backend choice. When a
driver is missing, `gfx.open` returns `GfxError.Unavailable` with the
reason.

| OS | Backend | Status |
|---|---|---|
| Linux | Vulkan 1.1 (Wayland or xcb surface) | clear and present, swapchain recreation, two frames in flight; tested in CI on lavapipe and an NVIDIA RTX 3060 (X11), and on lavapipe under headless weston (Wayland; `check-gui.sh` runs it where weston is installed) |
| Windows | Vulkan, Direct3D 11 | tested in CI on an AMD RX 6600 XT; D3D11 falls back to WARP, so it works in VMs |
| Windows | Direct3D 12 | planned (the fast path) |
| macOS | Metal | builds; not yet run in CI |

### Where `gfx` is going

The API is shaped like sokol and WebGPU, with bgfx-style per-thread
encoders. The next slice adds the drawing half, with the same call shapes,
so today's programs carry over:

```bismuth
let pip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs),
                         blend: .alpha, depth: .none, colorFormat: dev.swapchainFormat() })?;
let vb = dev.buffer({ data: quad.bytes(), usage: .vertex })?;
if dev.beginPass({ clear: gfx.rgb(0, 0, 0) }) {
    var enc = dev.encoder();                 // one per thread
    ref enc.setPipeline(pip);
    ref enc.setBindings({ vertex: [vb], images: [atlas], samplers: [linear] });
    for s in sprites {
        ref enc.setUniforms(0, s.transform);
        ref enc.draw(0, 6);
    }
    dev.endPass();
}
dev.commit();
```

*(Planned API, not available yet.)* Handles are generational 32-bit
indices, so there's no reference counting or hashing per draw, and the
use-after-destroy check compiles away with `--unchecked`. Pipelines take
their shaders, vertex layouts and bindings from `core.shader` (below). The
goal is to match bgfx's draw throughput, measured with published
benchmarks.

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
