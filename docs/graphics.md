# Windows, rendering and GUI

Status: design, plus two working slices. The first (issue #10) has
`std window`, `std gfx` (clear and present), `std dl`, `std objc`, C function
pointer types and `bic build --gui`. Its example is `examples/window`.
Native Wayland (#18) followed: `std window` on `xdg-shell` with
libdecor or server-side decorations, xkbcommon text, and a Vulkan
surface for it in `std gfx`. The second (#16) makes `gfx` draw: buffers,
images, samplers, shaders, pipelines and bindings behind generational
handles, per-thread encoders, Vulkan dynamic rendering, Direct3D 11 and
Metal to match, a new Direct3D 12 backend, headless devices, the
`examples/triangle` and `examples/sprites` programs, and the benchmarks
against bgfx in `bench/gfx` (§4).

Decisions taken with the owner:

| Question | Decision |
|---|---|
| Renderer API shape | sokol_gfx / WebGPU style: explicit immutable objects, passes, per-thread encoders |
| Shaders | Written in Bismuth and compiled by bic to SPIR-V, MSL and HLSL (done, #17: [shaders.md](shaders.md)) |
| Calling Vulkan, COM and Objective-C | A C function pointer type (`extern c fn(...) : R`), with libraries loaded at run time |
| Windows backends | Vulkan, Direct3D 12 and Direct3D 11 (D3D12 and D3D11 fall back to WARP) |

## 1. Platform layer

### What others do

| | SDL3 | GLFW | sokol_app | winit |
|---|---|---|---|---|
| Event model | poll a queue (`SDL_PollEvent`) or callbacks (main callbacks) | callbacks per kind, `glfwPollEvents` pumps | the app is callbacks (`init/frame/event/cleanup`); sokol owns the loop | an `EventLoop` closure (or the newer `ApplicationHandler` trait) owns the loop |
| Who owns `main` | you | you | sokol (`sokol_main`) | winit, on macOS and the web |
| Windows | many | many | one | many |
| Keys | scancodes and keycodes, text separately | keys (US-layout names of physical keys), text via char callback | keycodes and chars | physical `KeyCode` and logical `Key` |
| HiDPI | pixel and point sizes both reported | framebuffer vs window size | `sapp_dpi_scale` | `scale_factor`, physical vs logical sizes |
| Linux | X11 and Wayland, chosen at run time | X11 and Wayland, chosen at build time (run time since 3.4) | X11 only (GLX/EGL) | X11 and Wayland at run time |
| Graphics | GPU API, renderer, GL contexts | GL/Vulkan surfaces only | sokol_gfx glue | none (raw handles via `raw-window-handle`) |

What Bismuth takes from them:

- **SDL3's polling queue.** `for e in w` pumps the OS queue and never blocks.
  The game keeps its loop and `main`, and events are plain enum values that
  `match` handles exhaustively. That is a better fit for Bismuth than a
  callback table.
- **GLFW's split between window and framebuffer sizes**, stated once:
  `Resize` and `width()`/`height()` are framebuffer pixels.
- **winit's raw handles.** `w.native()` gives the OS objects
  (`wl_display*` and `wl_surface*`, `xcb_connection_t*` and window id,
  `HINSTANCE` and `HWND`, `NSWindow` and `NSView`), so `gfx` or any C
  library can draw into the window.
- **Physical keys** (SDL scancodes, winit `KeyCode`). The three OS halves
  convert their key numbers to Linux evdev codes and map those to one `Key`
  enum. Text (UTF-8, from the keymap and the input method) is a separate
  event kind, `Text`, sent only after `w.textInput(true)`: games bind
  physical keys and get no input method in their way, and text is a GUI
  concern. Wayland sends it so far; X11 (`XLookupString` or xkbcommon-x11),
  Win32 (`WM_CHAR`, `WM_IME_*`) and Cocoa (`NSTextInputClient`) are next.

The slice's API (`std/window/window.bi`, `import std.window;`):

```bismuth
let w = window.open({ title: "game", width: 1280, height: 720, resizable: true })?;
for e in w {
    match e {
        Close => ..., Resize(width, height) => ..., KeyDown(key, repeat) => ..., KeyUp(key) => ...,
        MouseMove(x, y) => ..., MouseDown(button) => ..., MouseUp(button) => ...,
        Scroll(dx, dy) => ..., Focus(focused) => ..., Text(text) => ...,
    }
}
w.setTitle("..."); w.textInput(true); w.native(); w.close();
```

`Window` is a handle to heap state that never moves, because the OS
callbacks (`WndProc`, Cocoa delegates) find the window by its address.

### Windows (Win32)

`RegisterClassExW`/`CreateWindowExW`, with a `PeekMessageW` loop in `next()`.
The `WndProc` is an `export c fn` that takes scalars, which the Win64 backend
already supports. The window's state pointer goes in as
`CreateWindowExW`'s parameter and is stored in `GWLP_USERDATA` at
`WM_NCCREATE`.

- **DPI.** `SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)` is looked
  up at run time and used when it exists. Sizes are physical pixels. Later:
  `WM_DPICHANGED` with a suggested rectangle, and a `scale` field on events.
- **Keys** come from the scancode in `lParam` (set 1, with an extended bit).
  The scancode is layout-independent and equals the evdev code for the main
  block.
- **Resizing.** Dragging a window edge enters a modal loop inside
  `DispatchMessageW`, so frames stop while you drag. sokol_app and SDL keep
  drawing from `WM_TIMER`/`WM_PAINT` in that loop; we will do the same once
  frame callbacks exist.
- **`bic build --gui`** marks the PE image as `IMAGE_SUBSYSTEM_WINDOWS_GUI`,
  so it starts with no console. Writes to stdout and stderr then go nowhere
  unless redirected, which std's `writeAll` already tolerates.
- **Resources** (#19). Every executable has a `.rsrc` section with a
  manifest: the UTF-8 code page for all programs, and for `--gui` ones
  per-monitor-v2 DPI awareness and common controls 6. `--icon` embeds an
  icon, which the window class uses (`LoadIconW`), and GUI programs carry
  version information. See "GUI programs" in [tooling.md](tooling.md).
- **Next:** a `WM_CHAR`/`WM_IME_*` text event.

### Linux: Wayland, and X11

Both halves load their libraries with `dl` at run time, so a program that
imports `window` still starts on a machine with neither and gets
`WindowError.NoDisplay`. `window_linux.bi` picks one: **Wayland** when
`WAYLAND_DISPLAY` is set and `libwayland-client.so.0` loads and connects,
else **X11**. `BISMUTH_WINDOW=x11` or `BISMUTH_WINDOW=wayland` forces one,
as `SDL_VIDEODRIVER` does (forcing Wayland turns its failure into the
error instead of falling back).

**X11** (`x11_linux.bi`) goes through libxcb. xcb is small and has no
global state or locking callbacks. X servers on Linux number keys as evdev
code + 8, so physical keys need no keymap library. Auto-repeat shows up as
a release and a press with the same timestamp; a one-event lookahead
(`xcb_poll_for_queued_event`) turns that pair into `KeyDown(key, repeat: true)`.

**Wayland** (`wayland_linux.bi`, #18) speaks `xdg-shell` through
`libwayland-client.so.0`:

- **Protocol tables.** libwayland exports the core interfaces
  (`wl_compositor_interface` and the rest), found with `dlsym`. The
  `xdg-shell`, `xdg-decoration` and `text-input-unstable-v3` tables
  (`wl_interface`/`wl_message`, what `wayland-scanner`'s `private-code`
  generates) are written as Bismuth data in `wlproto_linux.bi` and built
  once per process into memory that is never freed.
- **Requests** go through `wl_proxy_marshal_flags`, which is variadic, so
  through a variadic C function pointer type
  (`extern c fn(*u8, u32, *WlInterface, u32, u32, ...) : *u8`, see the
  spec's C interop section). **Events** come to listeners: static tables of
  `export c fn` addresses, with the window's `State` as their data.
- **The loop.** `next()` pumps without blocking: `wl_display_prepare_read`,
  `wl_display_flush`, a zero-timeout `poll` on the display's fd, then
  `wl_display_read_events` (or `cancel_read`) and `dispatch_pending`.
- **Decorations.** Server-side through `zxdg_decoration_manager_v1` where
  the compositor offers it (KDE, wlroots). Elsewhere (GNOME, weston)
  `libdecor-0.so.0`, loaded at run time, makes the `xdg_surface` and
  toplevel and draws the frame with whatever plugin it finds; its
  configure, close and commit callbacks are `export c fn`s too, and
  `libdecor_dispatch` replaces our loop. `BISMUTH_LIBDECOR=0` turns it off;
  without either the window has no decorations.
- **Presentation.** A surface shows nothing until a buffer is attached.
  The window attaches a black `wl_shm` buffer (a `memfd`, `XRGB8888`) on
  each configure that changes its size, until `native()` hands the surface
  to a renderer: `gfx` makes a Vulkan surface with
  `VK_KHR_wayland_surface`, and its presents show the window from then on.
- **Sizes.** The first `xdg_toplevel.configure` with a size (a tiling or
  kiosk compositor's) becomes the window's size and a `Resize` event;
  `0x0` keeps the size asked for. Each `xdg_surface.configure` is acked at
  once. Focus is the toplevel's `activated` state. Buffer scale is 1 for
  now: on a scaled output the compositor upscales (HiDPI through
  `wp_fractional_scale_v1` and `preferred_buffer_scale` is later work).
- **Keys** are evdev codes straight from `wl_keyboard.key`. Wayland sends
  no repeats; the window repeats a held key itself at the compositor's
  `repeat_info` rate, checked on each pump. **Text**: after
  `w.textInput(true)`, `libxkbcommon.so.0` (loaded at run time) turns keys
  into `Text` events through the keymap the compositor sends, and the
  compositor's input method commits text through `zwp_text_input_v3`,
  enabled while the window has focus. Preedit strings and dead-key
  composition (`xkb_compose`) are not reported yet.
- **The pointer**: a cursor from `libwayland-cursor`'s default theme
  (`XCURSOR_SIZE`); buttons from `BTN_LEFT`...; scrolling in wheel notches
  from `axis_discrete`, or the `axis` value over 10 for touchpads, summed
  per `wl_pointer.frame`.
- **Tests.** Headless compositors have no seat, so
  `tools/ci/check-gui.sh` runs `examples/window` under
  `weston --backend=headless` (with and without libdecor), and the event
  test `tests/gui/events_wayland.bi` in weston's X11 backend nested in
  Xvfb under the kiosk shell, where the test drives the X server with
  XTest and weston turns that into `wl_pointer` and `wl_keyboard` events.
  Hosts without weston skip both.

### macOS (Cocoa through the Objective-C runtime)

`std objc` loads `libobjc.A.dylib`. A message send is `objc_msgSend` cast
to the method's C type with the new function pointer types, for example
`objc.send<extern c fn(*u8, *u8, NSRect, u64, u64, i8) : *u8>()` for
`initWithContentRect:styleMask:backing:defer:`.

- `NSApplication sharedApplication` and `setActivationPolicy:Regular`, an
  `NSWindow`, and a delegate class built at run time
  (`objc_allocateClassPair` + `class_addMethod`) whose methods
  (`windowShouldClose:`, `windowDidResize:`, focus) are `export c fn`s.
  Events come from `nextEventMatchingMask:untilDate:inMode:dequeue:` on the
  main thread, which is where `main` already runs, inside an autorelease
  pool. Key events are not forwarded to `sendEvent:`, so the system does
  not beep at them.
- **Struct returns.** On x86-64, a method returning more than 16 bytes
  (`NSRect`) uses `objc_msgSend_stret` with the result pointer first.
  Bismuth's SysV lowering already passes the hidden result pointer first,
  so `objc.sendStret<extern c fn(*u8, *u8) : NSRect>()` is correct with no
  compiler change. `NSPoint` and `NSSize` (two doubles) return in XMM
  registers through plain `objc_msgSend`. On arm64 (#9) there is no
  `_stret`, so `objc.sendStret` will return `objc_msgSend` there.
- **Sizes.** The requested size is in points; reported sizes are pixels
  (points × `backingScaleFactor`).
- **App bundles** (#19). A bare executable can open a window, but a real
  app is a `.app` bundle. `bic build --app` writes one: `Info.plist` (bundle
  id, version, `NSHighResolutionCapable`), an `.icns` icon from `--icon`,
  and the executable signed ad hoc with the bundle bound in (Info.plist
  and `_CodeSignature/CodeResources` hashes in the CodeDirectory's special
  slots), as `codesign --sign -` does. Distribution needs Developer ID and
  notarization: `--sign-identity` on a Mac, then `notarytool` and
  `stapler`; see "GUI programs" in [tooling.md](tooling.md). Built and
  checked structurally; not yet run on a Mac (#26).

Untested so far: the macOS half and Metal compile and link, but the macOS
runner (macbook) was down while this was written. See §7.

## 2. Renderer

### What others do

| | bgfx | sokol_gfx | SDL3 GPU | wgpu / WebGPU | Diligent | The Forge |
|---|---|---|---|---|---|---|
| Model | handles, view ids and 64-bit sort keys; state bits per draw; `submit(view, program)` | immutable buffer/image/shader/pipeline objects, passes, uniform blocks pushed per draw | explicit render/compute/copy passes, pipelines, transfer buffers, command buffers | device, queue, command encoder, render pass encoder, bind groups, pipelines | D3D12-like, with resource states tracked or explicit | thin D3D12/Vulkan-like layer with renderer-side descriptor sets |
| Threading | an encoder per thread, merged and sorted at frame end; a render thread | single-threaded | command buffers recorded on any thread | encoders on any thread | deferred contexts or command lists | command lists per thread |
| Backends | D3D11/12, Vulkan, Metal, GL/GLES, WebGPU, … | D3D11, Metal, GL, WebGPU (Vulkan in progress) | Vulkan, D3D12, Metal | Vulkan, Metal, D3D12, GL | D3D11/12, Vulkan, Metal (via MoltenVK), GL | D3D12, Vulkan, Metal, consoles |
| Shaders | shaderc: GLSL-like source to every backend's blob | sokol-shdc: GLSL to all, with reflection into a C header | precompiled per backend (SPIR-V/DXIL/MSL), SDL_shadercross | WGSL (naga), SPIR-V | HLSL to everything | an FSL macro language over HLSL |
| Cost per draw | low: sorting amortizes state changes | very low: no tracking, explicit pipelines | low | moderate: validation, tracking | moderate | very low |

What makes bgfx fast is CPU-side: no allocation per draw, state packed
into bits, draws batched and sorted by key so state changes are minimal,
and submission spread across threads through encoders. sokol_gfx gets
equal or better per-draw cost by making the expensive state immutable
(pipelines) and tracking nothing. WebGPU's model of bind groups and passes
maps one-to-one onto Vulkan, Metal and D3D12, but its validation and
resource tracking cost CPU time we don't want in release builds.

### Bismuth's API: sokol/WebGPU-shaped, with bgfx's encoders

The object kinds are `Device`, `Buffer`, `Image`, `Sampler`, `Shader`,
`Pipeline` (shader plus all fixed state: blend, depth, raster, vertex
layout, formats) and `Bindings` (a WebGPU bind group: buffers, images and
samplers for one draw). Each is created from a descriptor struct literal
with defaults and is immutable.

- **Handles** are generational 32-bit indices into per-kind pools, as in
  sokol: no reference counting, no hashing, and a use-after-destroy check
  that `--unchecked` compiles away.
- **Passes**: `beginPass(desc)` with clear/load/store per attachment,
  either into the swapchain or into images. Draws happen inside a pass.
  Compute passes come later.
- **Encoders**: `dev.encoder()` gives one per thread. It records
  `setPipeline`, `setBindings`, `setUniforms` (a per-frame ring buffer,
  like sokol's uniform blocks or bgfx's `setUniform`) and
  `draw`/`drawIndexed` into a compact Bismuth command stream.
- **Submission**: `commit()` translates each encoder's stream into native
  command buffers: Vulkan secondaries (or one primary per thread), D3D12
  command lists, Metal parallel render encoders, or a replay on D3D11's
  immediate context. It can do that on the `parallel for` pool and submit
  in encoder order. bgfx-style sort keys are an option per pass, not a
  requirement.
- **No hidden tracking.** Images declare their usage at creation; barriers
  and layout transitions come from pass boundaries, since every resource's
  state at a pass edge is known from the pass descriptor.
- **Frames in flight**: two, with per-frame staging and uniform rings.
  Dynamic buffers get `update` once per frame or `append` many times, as in
  sokol.

```bismuth
// shaders are Bismuth functions; core.shader embeds their SPIR-V, MSL and HLSL
// and their vertex and binding layouts at compile time (docs/shaders.md)
let pip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), blend: .Alpha })?;
let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(quad) })?;
let bind = dev.bindings({ vertex: [vb], images: [atlas], samplers: [linear] })?;
if dev.beginPass({ clear: gfx.rgb(0.0, 0.0, 0.0) }) {
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    for s in sprites {
        ref enc.setUniforms(0, s.transform);
        ref enc.draw(0, 6);
    }
    dev.endPass();
}
dev.commit();
```

### The API, as built (#16)

| Call | What it does |
|---|---|
| `gfx.open(window, Options { backend, vsync, depth, debug })` | a device drawing into the window; `depth: true` gives the window's passes a `Depth32F` depth buffer, `debug: true` (or `BISMUTH_GFX_DEBUG=1`) the API's validation layer where installed |
| `gfx.headless(Options)` | a device with no window: passes draw into render target images, `readImage` reads them back (tests, tools, benchmarks; it needs no desktop session) |
| `dev.buffer(BufferDesc { usage: .Vertex/.Index, data, size, dynamic })` | immutable buffers take their data at creation; dynamic ones get `dev.update(buf, bytes)` once a frame, and grow when the data is larger |
| `dev.image(ImageDesc { width, height, format, data, renderTarget })` | `Rgba8`, `Bgra8`, `R8`, `Rgba16F`, `Rgba32F` and `Depth32F`; `dev.updateImage(img, bytes)` replaces the pixels |
| `dev.sampler(SamplerDesc { filter: .Nearest/.Linear, wrap: .Clamp/.Repeat/.Mirror })` | |
| `dev.shader(code)`, `dev.pipelineWith(desc, vs, fs)` | compiled stages that pipelines can share; `dev.pipeline(desc)` makes its own from `desc.vertex` and `desc.fragment`. Stages load from the DXBC or Metal library bic precompiled where it could ([shaders.md §3.1](shaders.md#31-precompiled-binaries)); `dev.sourceCompiles()` counts those compiled from source |
| `gfx.loadShader(path)` | a `ShaderCode` from a `.bishader` package written by `bic shader` |
| `dev.pipeline(PipelineDesc { vertex, fragment, primitive, indexType, blend, cull, frontFace, depthCompare, depthWrite, colorFormat, depthFormat })` | everything but the bindings; formats default to the window's |
| `dev.bindings(BindingsDesc { vertex, vertexOffsets, index, indexOffset, images, samplers })` | what draws read; a stage's k-th texture and sampler read `images[k]` and `samplers[k]` |
| `dev.beginPass(PassDesc { clear, action, color, depth, clearDepth })`, `dev.endPass()` | into the window, or into `color` (a render target image) |
| `dev.encoder()` | an encoder for the open pass; one per thread |
| `enc.setPipeline`, `setBindings`, `setUniforms(slot, value)`, `setScissor(rect)`, `setViewport(rect)`, `draw(first, count, instances)`, `drawIndexed(count, firstIndex, baseVertex, instances)` | recorded into the encoder's command stream |
| `dev.commit()` | submits the frame and presents it |
| `dev.readImage(img)` | a render target's pixels; waits for the GPU |
| `dev.destroyBuffer` … `destroyBindings`, `dev.close()` | objects go once the frames in flight are done with them; `close` frees what is left |
| `dev.stats()` | the last frame's passes, encoders, draws and uniform bytes |

Notes on the choices:

- **Handles.** An id is `generation << 16 | slot`, generations from 1, so
  `0` is never an id and a destroyed object's handle is refused
  (`bindings`) or panics (in a recorded command) instead of reaching
  whatever reuses the slot.
- **Uniforms** (`setUniforms(slot, value)`) are copied into the encoder's
  stream when recorded, which keeps recording thread-local, and into the
  backend's per-frame ring when the pass is translated: one host-visible
  buffer with a region per frame in flight, blocks at 256-byte offsets.
  Vulkan binds them as `UNIFORM_BUFFER_DYNAMIC` descriptors with dynamic
  offsets, so a pipeline's descriptor set depends only on its layout and
  the bindings' images and samplers, and is made once and cached; D3D12
  binds root constant buffer views (a GPU address, no descriptor); D3D11
  maps one dynamic constant buffer per pass and binds 256-byte windows of
  it with `VSSetConstantBuffers1` (Direct3D 11.1); Metal sets buffer
  offsets. The slot's block goes to every stage of the pipeline that has
  that slot.
- **Encoders** record into a compact word stream (a draw is four or five
  32-bit words); `endPass` translates the pass's encoders, in the order
  they were made, into the frame's command buffer. Recording needs no
  lock; only `dev.encoder()` takes one.
- **Passes and barriers.** Images live in shader-read layout outside
  passes; a pass moves its render target to attachment layout and back,
  and the window's image to present at `commit`. Uploads (immutable
  buffers and images, `updateImage`) are copies recorded into the frame's
  command buffer ahead of the next pass, from a per-frame staging buffer.
- **Scissor and viewport** are dynamic state everywhere, as std.ui needs
  (§5).
- **Not yet:** compute passes, storage buffers, mipmaps, MSAA, depth
  textures as shader inputs, instanced vertex buffers with a step rate
  other than 1, secondary command buffers for parallel translation, and a
  pipeline cache on disk.

### Backends

| OS | Backend | Status |
|---|---|---|
| Linux | Vulkan 1.3, or 1.2 with `VK_KHR_dynamic_rendering` (`libvulkan.so.1`, xcb surface; Wayland surface with the Wayland window) | slice 2: draws, dynamic rendering, 2 frames in flight |
| Windows | Vulkan (`vulkan-1.dll`, win32 surface) | slice 2 |
| Windows | Direct3D 12 (`d3d12.dll`, `dxgi.dll`; the first hardware adapter, then WARP) | slice 2 (#16): root signatures from the shaders' bindings, root CBVs for uniforms |
| Windows | Direct3D 11 (`d3d11.dll`, flip-model swapchain; hardware, then WARP) | slice 2; the fallback that works on every Windows 10/11 machine, in CI and in VMs |
| macOS | Metal (`CAMetalLayer` on the content view) | slice 2, untested (no macOS runner, #26) |
| macOS | Vulkan through MoltenVK | possible through the same `vulkan.bi`, with `VK_EXT_metal_surface`; low priority |

Every API is loaded at run time (`dl`), and their functions are called
through C function pointer types: Vulkan's dispatch table from
`vkGetInstanceProcAddr`/`vkGetDeviceProcAddr`, COM methods by vtable slot
(`com<T>(obj, slot)`, with an `extern com fn` type for a method that
returns a struct), and Objective-C through `objc_msgSend`. A program
built with `gfx` starts on any machine, and `gfx.open` returns
`GfxError.Unavailable` with the reason when a driver is missing. Vulkan
code lives once in `std/gfx/vulkan.bi` and only the surface is per-OS.
`Backend.Auto` takes Vulkan, then D3D12, then D3D11 on Windows, and Metal
on macOS. `BISMUTH_GFX=vulkan|d3d12|d3d11|metal` overrides it.

Passes on Vulkan are dynamic rendering (`VK_KHR_dynamic_rendering`, core
in 1.3), so there are no `VkRenderPass`/`VkFramebuffer` objects and
pipelines name their attachment formats instead of a render pass.

## 3. Shaders

**Done (#17): shaders are written in Bismuth** and compiled by bic; the
design, the subset and the API the renderer uses are in
[shaders.md](shaders.md). The plan was staged, and stage 2 (precompiled
blobs written elsewhere) was skipped: the built-in shaders the renderer and
the GUI need (`std/gfx/shaders.bi`) are Bismuth from the start.

1. **First: none.** Clears need no shader.
2. **Planned for slice 2: precompiled per-backend blobs**, embedded as data: SPIR-V for
   Vulkan, MSL source for Metal (`newLibraryWithSource:` compiles it at
   load), and HLSL for D3D11, compiled at load by `D3DCompile` from
   `d3dcompiler_47.dll`, which ships with Windows 10+. `core.shader` now
   provides exactly these three, generated from Bismuth.
3. **Bismuth shaders (done).** A function marked as a shader stage, written
   in a subset of Bismuth: scalars, `vec`/`mat`, structs, fixed arrays and
   control flow, with no heap, strings or closures. bic compiles it:
   - to **SPIR-V** directly. It is a simple binary SSA format. (It is
     built from a shader IR made from the checked AST rather than from
     bic's SSA IR, which has already flattened vectors into byte offsets
     and loops into an unstructured CFG: [shaders.md §4](shaders.md#4-how-bic-compiles-them).)
   - to **MSL** and **HLSL** as text, which Metal and `D3DCompile`/`dxc`
     compile at load or build time.

   Its inputs, outputs, uniforms and bindings are ordinary Bismuth
   structs, so the vertex layout and bind layout come from the types: no
   reflection step and no mismatched C header (sokol-shdc's job). The same
   function runs on the CPU for tests, and the IR interpreter makes it
   debuggable. This is a large compiler project (#17).

SPIRV-Cross and other external toolchains are not needed at any stage.
Compiling at load would cost startup time on D3D and Metal, so bic
precompiles DXBC on Windows and Metal libraries on macOS into
`ShaderCode`, and D3D caches what it had to compile on disk
([shaders.md §3.1](shaders.md#31-precompiled-binaries)).

## 4. What "as fast as bgfx" means

Speed here is CPU cost per draw and per frame. Both libraries call the same
driver, so GPU time is the same for the same work. The benchmarks
(`bench/gfx`, #16) run the same scene through Bismuth's `gfx`
and through bgfx (built from source, release, same backend), on the same
machine:

| Benchmark | Scene | Metric | Target |
|---|---|---|---|
| draw-call throughput | bgfx's `17-drawstress`: N cubes, each its own draw with its own transform uniform | most draws per frame at 60 fps; CPU ms per 10k draws | within 10% of bgfx, or better |
| submission cost | 100k draws, no state change between them; then with a pipeline or bindings change every 1, 10 or 100 draws | ns per recorded draw (encoder), ns per draw at commit | within 10% of bgfx |
| multithreaded submission | the same, recorded from 1, 2, 4 and 8 threads | speedup over 1 thread | scales at least as well as bgfx's encoders |
| frame time | clear and present only; then a typical frame (1k sprites, 50 pipelines) | CPU frame time (median, p99) and present-to-present interval | same median, no worse p99 |
| resource churn | create and destroy 1k buffers and images a frame; 64 MB of dynamic uploads a frame | µs per create/destroy; upload GB/s | within 10% of bgfx |

How they run (#16, `bench/gfx`):

- `bench/gfx/gfxbench.bi` is std.gfx's side, built with `bic build -O 3`;
  `bench/gfx/bgfxbench.cpp` is bgfx's, built against a bgfx checkout
  (`build-bgfxbench.bat`) with drawstress's own shaders. Both run
  **headless** (std.gfx's `gfx.headless`, bgfx's headless mode) into a
  1280x720 RGBA8 target with a D32F depth buffer, so presentation is not
  measured and a CI runner's service session will do. bgfx runs
  single-threaded (`renderFrame` before `init`), so `bgfx::frame()`
  translates and submits on the calling thread, as `commit()` does.
- CPU timed with the high-resolution clock around recording and commit.
  std.gfx's record and CPU times start once the pass is open, because
  `beginPass` is where it waits for the GPU to free the frame slot; bgfx
  waits inside `frame()`, which therefore holds any GPU wait. The frame
  interval is comparable across both.
- Each case: `--warmup` seconds, then `--secs` seconds of frames, `--runs`
  times; a run's result is the median over its frames, and the reported
  value the median over runs. The defaults are the 2 s, 10 s and 5 runs
  above; the `bench-gfx` workflow (run by hand) uses 1 s, 5 s and 3 to fit
  a CI job.
- `.github/workflows/bench-gfx.yml` runs both on the Windows runner (torus)
  on each of Vulkan, D3D12 and D3D11, and std.gfx alone on the Linux
  runner; `bench/gfx/results.py` makes the tables. Results, with the bgfx
  commit, drivers and the cases' caveats, are in `bench/gfx/RESULTS.md`.
- Not measured yet: GPU time (timestamp queries), d6, razer and the
  macbook (no bgfx built there, and the macOS runner is down, #26).

## 5. GUI: immediate mode first

| | Immediate mode (Dear ImGui, microui, egui) | Native widgets (Win32/Cocoa/GTK, or a retained toolkit) |
|---|---|---|
| Fit for games and tools | the norm: debug UIs, editors, in-game menus | poor: a second event loop and render path beside the game's |
| Code | the UI is ordinary code each frame: `if ui.button("Save") { ... }` | widget trees, callbacks, state sync |
| Portability | one implementation on `gfx` for every OS | three native toolkits, or a large dependency |
| Look and accessibility | custom look; screen readers need work (AccessKit-style) | native look and accessibility for free |
| Cost | a few thousand draw vertices a frame, batched into a handful of draws | none on our side |

Recommendation: an **immediate-mode GUI written in Bismuth on `gfx`**
(`std ui`, #21). It suits Bismuth's audience and dogfoods the renderer. It needs
text: a TrueType rasterizer (an stb_truetype-style port) into an atlas,
text input events with IME, clipboard access, and DPI scale. Native
widgets stay out of std: an app that wants them can call Cocoa or Win32
through `objc` and C interop. Accessibility is a later layer that exports
the immediate-mode tree, as egui does with AccessKit.

### `std ui`: the first slice

`std.ui` (#21, `std/ui/`) draws on the GPU through `gfx` (`ui.gpu`,
`std/ui/gpu.bi`) and on the CPU (`cpu.bi`). It is renderer-independent on
purpose: a frame ends as plain data, and a small piece of std.ui hands
that data to `gfx`.

- **Context.** `ui.new()` returns a `Ui` handle (shared state, so widget
  calls need no `ref`): `if gui.button("Save") { ... }`. The state kept
  between frames is what Dear ImGui keeps: the hot, active and focused
  ids, window rectangles, z-order and scroll offsets, open tree nodes, and
  the text field being edited. Ids are FNV-1a hashes of labels under an id
  stack (windows, tree nodes, tables, `pushId`).
- **Input** comes from `std.window` events (`gui.feed(e)`) or from calls
  that tests make directly (`mouseMove`, `mouseDown`, `wheel`, `key`,
  `typeText`). Keys and typed text are queued in arrival order, so a text
  field applies "type, Backspace, type" in one frame as typed.
- **Layout**: lines stacking down a region, `sameLine`, equal `columns`,
  tables with headers, indentation for tree nodes, scrolling regions, and
  windows (title bar to drag, an arrow to collapse, a grip to resize,
  raised by a click, a scrollbar and the wheel). Metrics are pixels at
  scale 1; `setScale` multiplies them and bakes the font again.
- **Text**: a TrueType parser and an exact-area rasterizer in Bismuth
  (`font.bi`, `raster.bi`, after stb_truetype and font-rs: simple and
  composite glyphs, cmap formats 4 and 12, no hinting or kerning yet), a
  single-channel glyph atlas packed in shelves with a white texel for
  shapes (`atlas.bi`), UTF-8 throughout. The built-in font is a 15 KB
  Latin subset of Instrument Sans (SIL OFL), stored in `fontdata.bi`.
- **Output**: a `DrawData` per frame, as Dear ImGui's `ImDrawData`:
  `gfx.UiVertex` vertices (20 bytes: pixel position, atlas uv, `Rgba8`),
  32-bit indices, and commands, each a run of indices with one scissor
  rectangle and one texture. Every shape samples the atlas, so commands
  change only with the scissor: a typical window adds two or three, and
  runs that share a scissor are merged across windows.
- **CPU reference renderer** (`cpu.bi`, `gui.render(frame, ref img)`):
  runs `gfx.uiVs` and `gfx.uiFs` on the CPU, snaps vertices to 1/16 pixel,
  fills by the top-left rule within the scissor rectangle, and blends
  straight alpha. It is what the tests check pixels against, and it is
  integer arithmetic where the GPU's rules are exact, so frames are the
  same bytes on every OS.

#### What it needs from slice 2, and the call sequence

The GPU path is one pipeline and one draw per command. Slice 2 (#16)
provides all of it, scissor rectangles included; the table is what it was
asked for:

| Need | For std.ui |
|---|---|
| A pipeline from `core.shader(gfx.uiVs)` and `core.shader(gfx.uiFs)` | vertex layout from `UiVertex` (stride 20: `Float2` at 0, `Float2` at 8, `Unorm8x4` at 16), triangle lists, no depth, **no culling** (both windings are drawn), blend `SrcAlpha, OneMinusSrcAlpha` for color and `One, OneMinusSrcAlpha` for alpha |
| Dynamic vertex and index buffers, written once a frame | `frame.vertices` and `frame.indices` as bytes; 32-bit indices; sizes change every frame, so `update` grows the buffer (per frame in flight) |
| `setUniforms` | `gfx.UiUniforms.forScreen(width, height)`: pixels to clip space |
| An image and its upload | the atlas, uploaded as RGBA8 with each coverage byte `a` as `(255, 255, 255, a)` (D3D11 has no channel swizzle, so not R8), again whenever `frame.atlasVersion` changes; the atlas only grows taller, and a later step can upload the changed rows only |
| A sampler | linear or nearest, clamped: glyphs sit on whole pixels and sample texel centers, so both give the same pixels |
| **Scissor rectangles**, set per draw | not in §2's encoder yet: `setScissor(rect)` as dynamic state (Vulkan `VK_DYNAMIC_STATE_SCISSOR` and `vkCmdSetScissor`, D3D11 `RSSetScissorRects` with a scissor-enabled rasterizer state, D3D12 `RSSetScissorRects`, Metal `setScissorRect:`), in framebuffer pixels, clamped to it |
| `drawIndexed(count, firstIndex)` | one per command, base vertex 0 |

```bismuth
// once
let pip = dev.pipeline({ vertex: core.shader(gfx.uiVs), fragment: core.shader(gfx.uiFs),
                         blend: .Alpha, cull: .None })?;
let vb = dev.buffer({ usage: .Vertex, size: 1 << 16, dynamic: true })?;
let ib = dev.buffer({ usage: .Index, size: 1 << 16, dynamic: true })?;
let smp = dev.sampler({ filter: .Linear, wrap: .Clamp })?;
var atlas = dev.image({ width: 1, height: 1, format: .Rgba8 })?;
var bind = dev.bindings({ vertex: [vb], index: ib, images: [atlas], samplers: [smp] })?;
var uploaded = 0;

// every frame
let frame = gui.endFrame();
if frame.atlasVersion != uploaded {
    let a = gui.atlas();           // or dev.updateImage(atlas, ...) while its size is the same
    dev.destroyBindings(bind);
    dev.destroyImage(atlas);
    atlas = dev.image({ width: a.width, height: a.height, format: .Rgba8, data: a.rgba() })?;
    bind = dev.bindings({ vertex: [vb], index: ib, images: [atlas], samplers: [smp] })?;
    uploaded = frame.atlasVersion;
}
dev.update(vb, gfx.bytes(frame.vertices));
dev.update(ib, gfx.bytes(frame.indices));
if dev.beginPass({ clear: gfx.rgb(0.1, 0.1, 0.1) }) {
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.UiUniforms.forScreen(f32(frame.width), f32(frame.height)));
    for c in frame.cmds {
        ref enc.setScissor(c.clip);       // as a gfx.Rect in pixels
        ref enc.drawIndexed(c.indexCount, firstIndex: c.indexOffset);
    }
    dev.endPass();
}
dev.commit();
```

That body is now std.ui's own: `var g = ui.gpu(dev)?` makes the pipeline
and sampler once, `ref g.upload(gui, frame)?` (before the pass) writes
the buffers, growing them in powers of two from 64 KiB, and uploads the
atlas when its version changes, and `g.draw(ref enc, frame)` records the
draws. `TestUIDrawGPU` (`tests/gpu/uidraw.bi`) draws frames with it on a
headless device, over a scene in the same pass and with the atlas and
buffers growing, and compares every pixel with the CPU renderer's.
Shapes put their vertices on the 1/16-pixel grid, Vulkan's minimum
subpixel precision and the CPU renderer's, so anti-aliased edges land in
the same place on GPUs with finer precision (lavapipe's is 1/256).
The pipeline state above is already checked: `TestUIFrameGPU` in
`tests/rt_gpu.bi` draws a std.ui frame (`tests/gpu/guiframe.bi`)
through Vulkan with it, using `tests/gpu/vkdraw.c` (blending and a
dynamic scissor per draw), and compares the pixels with
`ui.renderFrame`'s. It runs where a C compiler and a Vulkan driver are
installed (lavapipe will do) and skips elsewhere.

## 6. Compiler and toolchain prerequisites

| Need | Status |
|---|---|
| C function pointer types (`extern c fn(...) : R`), callable inside `unsafe`, from `core.bitcast` of an address; struct arguments and results with the target's C ABI | **done** (this slice) |
| Loading libraries and symbols at run time | **done**: `std dl` (`dlopen`, `LoadLibraryA`) |
| `bic build --gui` (PE GUI subsystem) | **done** |
| `objc_msgSend_stret` on x86-64 | no compiler change: SysV passes the hidden result pointer first, which is that entry point's convention (`objc.sendStret`) |
| C-callable functions taking or returning structs by value on Windows (`lowerParamsWin64`) | **done** (#20): for D3D12 debug callbacks, ImGui-style C callbacks and `qsort`-style APIs with struct values |
| Variadic C function pointer types (`extern c fn(*u8, u32, ...)`) | **done** (#18): SysV x86-64 (AL holds the vector register count), Win64 (variadic floats also in integer registers) and AAPCS64 Linux; Apple arm64 (variadics on the stack) waits for a Mach-O arm64 target |
| `.app` bundles with `Info.plist`, icon, signing; Windows `.rsrc` (manifest with DPI awareness, icon, version) | **done** (#19): `bic build --app`, `--icon`, `--app-*`; the bundle signature is checked structurally here and by `codesign --verify` once a Mac runs CI (#26) |
| Shaders in Bismuth: SPIR-V, MSL and HLSL emitters, a shader subset checker | **done** (#17): [shaders.md](shaders.md) |
| MSVC C++ methods returning structs (COM) pass the result pointer after `this` | **done** (#20): COM method pointer types, `extern com fn(*u8) : D3D12_CPU_DESCRIPTOR_HANDLE`, for D3D12's `GetDesc` and `GetCPUDescriptorHandleForHeapStart` |
| A miscompile found on the way: a `match` arm whose block ends in a bound error value, in a function returning a result, returned `Ok` | **done** (#22, fixed in #29): a block arm is converted to the match's type, so the error is returned as `Err`; `tests/run/matcharms.bi` covers it |

## 7. What runs where

| | Linux | Windows | macOS |
|---|---|---|---|
| `window` | Wayland: `check-gui.sh` runs `tests/gui/events_wayland.bi` where weston is installed (weston 13 checked: its X11 backend in Xvfb, kiosk shell, XTest input; with and without libdecor). X11/xcb: tested on Xvfb (keys, mouse, scroll, resize, close via `WM_DELETE_WINDOW`) | Win32: CI runs `tests/gui/events_windows.bi` on torus, posting real messages to the window | Cocoa: builds; not run (no macOS runner) |
| `gfx` drawing (#16) | Vulkan: `tests/gpu/gfxdraw.bi` on a headless device, its pixels against the CPU rasterizer and 12 checks, in `tests/runner.bi` and `check-gui.sh` where a Vulkan driver is installed (checked on lavapipe and the Linux runners' AMD iGPUs in the benchmark job); `examples/window`, `triangle` and `sprites` under Xvfb | Vulkan, Direct3D 12 and Direct3D 11: CI runs `gfxdraw.bi` headless on each on torus's AMD RX 6600 XT (it needs no desktop, so it runs in the runner's service session), then `examples/window`, `triangle` and `sprites` for 60 presented frames on each | Metal: builds; not run (#26) |
| packaging (#19) | n/a | CI runs `examples/window --app` (GUI manifest, icon, version information) for 60 D3D11 frames and reads the version and icon back through Windows | `Window.app`: builds; CI checks it with `codesign --verify --strict` and runs it on a Mac (not yet run) |

`tools/ci/check-gui.sh` builds `examples/window`, `triangle` and `sprites`
for every target, `examples/window` also with
`--gui`, and packaged with `--app` and the Bismuth icon for Windows and
macOS, on every CI host, then runs what the host can show. Windows
CI runners (and ssh) run in session 0, where windows and input work but
nothing can be presented: D3D11 swapchain creation fails with
`DXGI_ERROR_NOT_CURRENTLY_AVAILABLE` and so does the Vulkan swapchain.
In that case the script runs the frames in the logged-in user's desktop
session through `tools/ci/run-desktop.ps1`, which uses a temporary
scheduled task with an interactive logon. It skips them when nobody is
logged on.

## 8. Next slices

1. Renderer slice 2 (#16) is in: buffers, images, samplers, shaders,
   pipelines, bindings and draws; Vulkan dynamic rendering; D3D11 and
   Metal to match; D3D12; multithreaded encoders; pipelines from
   `core.shader`; headless devices; the triangle and sprite examples;
   the benchmarks against bgfx (`bench/gfx/RESULTS.md`).
2. Renderer slice 3: compute passes and storage buffers (the shaders
   exist, #17), mipmaps, MSAA, sampling depth images, translating a pass's
   encoders in parallel (Vulkan secondary command buffers, D3D12 command
   lists per thread, Metal parallel render encoders), GPU timestamps in the
   benchmarks, and running them against bgfx on d6, razer and the macbook.
3. `std ui` (#21): the context, layout, widgets, TrueType text and the
   CPU renderer are in (§5); next is drawing it through slice 2's
   pipeline, buffers and scissor rectangles as §5 lays out, then
   `std window`'s text input on X11, Win32 and Cocoa, IME composition,
   the clipboard, cursor shapes, kerning, and an accessibility tree.

Native Wayland (#18), `.app` bundles with Windows resources (#19),
struct-valued C callbacks on Windows (#20) and Bismuth shaders (#17, see
[shaders.md](shaders.md)) are in. What remains for Wayland is HiDPI
(buffer scale and fractional scale), preedit text and `xkb_compose`,
clipboard and cursor shapes, and a run on GNOME with libdecor's GTK
plugin.
