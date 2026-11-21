// gfx: a thin renderer over the native GPU APIs, shaped like sokol_gfx
// and WebGPU, with bgfx's per-thread encoders (docs/graphics.md §2).
//
//     let w = window.open({ title: "game" })?;
//     var dev = gfx.open(w, { vsync: true })?;
//     let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs) })?;
//     let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vertices) })?;
//     let bind = dev.bindings({ vertex: [vb] })?;
//     while running {
//         for e in w { match e { Resize(width, height) => dev.resize(width, height), ... } }
//         if dev.beginPass({ clear: gfx.rgb(0.1, 0.2, 0.3) }) {
//             var enc = dev.encoder();
//             ref enc.setPipeline(pip);
//             ref enc.setBindings(bind);
//             ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
//             ref enc.draw(0, 3);
//             dev.endPass();
//         }
//         dev.commit();
//     }
//     dev.close();
//
// Objects (Buffer, Image, Sampler, Shader, Pipeline, Bindings) are made
// from descriptor struct literals, are immutable apart from a dynamic
// buffer's or image's contents, and are named by generational 32-bit
// handles: an index into a per-kind pool and a generation that a destroy
// advances, so a stale handle is caught instead of reaching a reused slot.
//
// Encoders record draws into a compact command stream; any number can
// record at once, one per thread (dev.encoder() is the only call that
// takes a lock). endPass() translates the pass's encoders, in the order
// they were made, into the backend's command buffers, and commit()
// submits the frame and presents it. Two frames are in flight: a dynamic
// buffer has a copy per frame, and uniforms go through a per-frame ring.
//
// Backends: Vulkan 1.3 (dynamic rendering) on Linux and Windows
// (vulkan.bi), Direct3D 12 and Direct3D 11 on Windows (d3d12_windows.bi,
// d3d11_windows.bi), Metal on macOS (sys_darwin.bi). Every API is loaded
// at run time, so a program starts on any machine and open() says what is
// missing. Backend.Auto picks the first that works: Vulkan, then D3D12,
// then D3D11 on Windows; Metal on macOS. BISMUTH_GFX=vulkan|d3d12|d3d11|metal
// overrides Auto.
//
// Not thread-safe: creating and destroying objects, passes and commit
// belong to one thread at a time. Encoders are safe on other threads
// between beginPass and endPass, as long as each is used by one thread.

import std.window;
import std.os;

enum Backend { Auto, Vulkan, D3D11, Metal, D3D12 }

enum GfxError {
    Unavailable(str why),    // the backend's library or driver is not there
    Failed(str why),         // it is there but refused (call, result code)
    Invalid(str why),        // the descriptor or handle is wrong
}

struct Options {
    Backend backend = Backend.Auto;
    bool    vsync = true;
    bool    depth = false;   // give the window's passes a Depth32F depth buffer
    bool    debug = false;   // the API's validation layer, where it is installed
}

struct Color {
    f32 r;
    f32 g;
    f32 b;
    f32 a;
}

fn rgb(f32 r, f32 g, f32 b) : Color { Color { r: r, g: g, b: b, a: 1.0 } }
fn rgba(f32 r, f32 g, f32 b, f32 a) : Color { Color { r: r, g: g, b: b, a: a } }

// Rect is a rectangle in framebuffer pixels, from the top-left corner.
struct Rect {
    int x;
    int y;
    int w;
    int h;
}

// ---------------------------------------------------------------- handles

struct Buffer { u32 id = 0; }
struct Image { u32 id = 0; }
struct Sampler { u32 id = 0; }
struct Shader { u32 id = 0; }
struct Pipeline { u32 id = 0; }
struct Bindings { u32 id = 0; }

impl Buffer { fn valid(view self) : bool { self.id != 0 } }
impl Image { fn valid(view self) : bool { self.id != 0 } }
impl Sampler { fn valid(view self) : bool { self.id != 0 } }
impl Shader { fn valid(view self) : bool { self.id != 0 } }
impl Pipeline { fn valid(view self) : bool { self.id != 0 } }
impl Bindings { fn valid(view self) : bool { self.id != 0 } }

// ---------------------------------------------------------------- descriptors

enum PixelFormat {
    Default,       // in a PipelineDesc: the window's format (color) or depth buffer (depth)
    None,
    Rgba8,
    Bgra8,
    R8,
    Rgba16F,
    Rgba32F,
    Depth32F,
}

enum BufferUsage { Vertex, Index }

enum IndexType { U16, U32 }

enum Primitive { Triangles, TriangleStrip, Lines, LineStrip, Points }

enum Blend {
    None,             // replace
    Alpha,            // color: src * a + dst * (1 - a); alpha: src + dst * (1 - a)
    Premultiplied,    // src + dst * (1 - src.a)
    Additive,         // src * a + dst
}

enum Cull { None, Back, Front }

// Winding names the front face as seen on screen: counter-clockwise or
// clockwise, with clip space y up as in the built-in shaders.
enum Winding { Ccw, Cw }

enum Compare { Never, Less, Equal, LessEqual, Greater, NotEqual, GreaterEqual, Always }

enum Filter { Nearest, Linear }
enum Wrap { Clamp, Repeat, Mirror }

enum LoadAction { Clear, Load, DontCare }

// noBytes is an empty byte view: the default of a descriptor's data.
fn noBytes() : Slice<u8> unsafe { Slice<u8>.fromRaw(mem.null<u8>(), 0) }

// bytes views a list's elements as bytes, for a buffer's or image's data.
fn bytes<T>(view List<T> xs) : Slice<u8> unsafe {
    Slice<u8>.fromRaw(mem.cast<u8>(xs.asSlice().data()), xs.len() * sizeof(T))
}

// sliceBytes views a slice's elements as bytes.
fn sliceBytes<T>(Slice<T> xs) : Slice<u8> unsafe {
    Slice<u8>.fromRaw(mem.cast<u8>(xs.data()), xs.len() * sizeof(T))
}

struct BufferDesc {
    BufferUsage usage = BufferUsage.Vertex;
    Slice<u8>   data = noBytes();     // the contents (immutable buffers need them)
    int         size = 0;             // bytes; 0: data's length
    bool        dynamic = false;      // written with update() each frame; a copy per frame in flight
}

struct ImageDesc {
    int         width;
    int         height;
    PixelFormat format = PixelFormat.Rgba8;
    Slice<u8>   data = noBytes();     // rows top to bottom, tightly packed
    bool        renderTarget = false; // a pass can draw into it (color or depth)
}

struct SamplerDesc {
    Filter filter = Filter.Linear;
    Wrap   wrap = Wrap.Clamp;
}

struct PipelineDesc {
    ShaderCode  vertex;
    ShaderCode  fragment;
    Primitive   primitive = Primitive.Triangles;
    IndexType   indexType = IndexType.U32;
    Blend       blend = Blend.None;
    Cull        cull = Cull.None;
    Winding     frontFace = Winding.Ccw;
    Compare     depthCompare = Compare.Always;   // Always and no depthWrite: no depth test
    bool        depthWrite = false;
    PixelFormat colorFormat = PixelFormat.Default;
    PixelFormat depthFormat = PixelFormat.Default;
}

// BindingsDesc is what one draw reads: vertex buffers by slot (the vertex
// stage's struct parameters in order), an index buffer for drawIndexed,
// and images and samplers by slot. A stage's texture k and sampler k
// (its k-th Texture2D and Sampler parameters) read images[k] and
// samplers[k], in either stage.
struct BindingsDesc {
    List<Buffer>  vertex = List<Buffer>();
    List<int>     vertexOffsets = List<int>();   // bytes, per vertex buffer; missing ones are 0
    Buffer        index = Buffer {};
    int           indexOffset = 0;
    List<Image>   images = List<Image>();
    List<Sampler> samplers = List<Sampler>();
}

// PassDesc describes a pass: into the window's swapchain when color is
// not set, else into a render target image.
struct PassDesc {
    Color      clear = Color { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };
    LoadAction action = LoadAction.Clear;
    Image      color = Image {};
    Image      depth = Image {};      // a Depth32F render target; the window's own with Options.depth
    f32        clearDepth = 1.0;
}

// Stats counts the last committed frame's work.
struct Stats {
    int passes;
    int encoders;
    int draws;
    int uniformBytes;
}

// ---------------------------------------------------------------- pools

// Pool holds one kind of object. An id is generation << 16 | slot, with
// generations from 1, so 0 is never an id.
struct Pool<T> {
    *T   items;
    *u16 gens;
    *u32 free;
    int  nfree;
    int  used;     // slots handed out so far
    int  cap;
    int  live;
}

impl<T> Pool<T> {
    fn new() : Pool<T> {
        Pool<T> { items: mem.null<T>(), gens: mem.null<u16>(), free: mem.null<u32>(), nfree: 0, used: 0, cap: 0, live: 0 }
    }

    fn add(ref self, T v) : u32 unsafe {
        var slot = 0;
        if self.nfree > 0 {
            self.nfree -= 1;
            slot = int(self.free[self.nfree]);
        } else {
            if self.used == 65535 { panic("gfx: more than 65535 objects of one kind"); }
            if self.used == self.cap {
                var c = self.cap * 2;
                if c < 16 { c = 16; }
                if c > 65535 { c = 65535; }
                self.items = mem.realloc(self.items, c);
                self.gens = mem.realloc(self.gens, c);
                self.free = mem.realloc(self.free, c);
                self.cap = c;
            }
            slot = self.used;
            self.used += 1;
            self.gens[slot] = 1;
        }
        mem.write(self.items, slot, mem.take(v));
        self.live += 1;
        (u32(self.gens[slot]) << 16) | u32.wrap(slot)
    }

    // get returns the object id names, or null when it is stale or 0.
    fn get(view self, u32 id) : *T unsafe {
        let slot = int(id & 65535);
        if id == 0 || slot >= self.used || u32(self.gens[slot]) != (id >> 16) { return mem.null<T>(); }
        mem.offset(self.items, slot)
    }

    // remove drops the object; its id goes stale.
    fn remove(ref self, u32 id) unsafe {
        let slot = int(id & 65535);
        mem.drop(self.items, slot);
        var g = self.gens[slot] + 1;
        if g == 0 { g = 1; }
        self.gens[slot] = g;
        self.free[self.nfree] = u32.wrap(slot);
        self.nfree += 1;
        self.live -= 1;
    }

    // at returns slot i's object when it is live (for close()).
    fn idAt(view self, int i) : u32 unsafe {
        // a slot on the free list carries a generation no handle has
        var k = 0;
        while k < self.nfree {
            if int(self.free[k]) == i { return 0; }
            k += 1;
        }
        (u32(self.gens[i]) << 16) | u32.wrap(i)
    }

    fn release(ref self) unsafe {
        if !mem.isNull(self.items) {
            mem.free(self.items);
            mem.free(self.gens);
            mem.free(self.free);
        }
        self.items = mem.null<T>();
        self.cap = 0;
        self.used = 0;
    }
}

// The objects as the device keeps them; be is the backend's own state.
struct BufferObj {
    BufferUsage usage;
    int  size;
    bool dynamic;
    int  frameUpdated;   // the frame its last update() wrote
    *u8  be;
}

struct ImageObj {
    int         width;
    int         height;
    PixelFormat format;
    bool        renderTarget;
    *u8         be;
}

struct SamplerObj {
    SamplerDesc desc;
    *u8         be;
}

struct ShaderObj {
    ShaderCode code;
    int        refs;      // pipelines using it, plus one while the program holds it
    *u8        be;
}

// UniformUse is one uniform block a pipeline's stage reads.
struct UniformUse {
    int stage;     // 0 vertex, 1 fragment
    int slot;
    int size;
    int set;       // Vulkan descriptor set and binding
    int binding;
    int metal;     // Metal buffer index
    int hlsl;      // D3D register b<hlsl>
}

struct PipelineObj {
    PipelineDesc desc;
    Shader       vs;
    Shader       fs;
    bool         ownShaders;            // made from ShaderCode: destroy them with it
    int          nuniforms;
    [16]UniformUse uniforms;
    int          nimages;               // textures read, over both stages: slots 0..nimages-1
    int          nsamplers;
    int          nbuffers;              // vertex buffers
    *u8          be;
}

struct BindingsObj {
    int        nvertex;
    [8]Buffer  vertex;
    [8]int     vertexOffsets;
    Buffer     index;
    int        indexOffset;
    int        nimages;
    [16]Image  images;
    int        nsamplers;
    [16]Sampler samplers;
    *u8        be;
}

// ---------------------------------------------------------------- encoders

const OP_PIPELINE = 1;
const OP_BINDINGS = 2;
const OP_UNIFORMS = 3;      // header | slot << 8, size in bytes, then the data in words
const OP_SCISSOR = 4;
const OP_VIEWPORT = 5;
const OP_DRAW = 6;          // first, count, instances
const OP_DRAW_INDEXED = 7;  // count, firstIndex, baseVertex, instances

// EncState is an encoder's command stream, kept by the device and reused
// every frame.
struct EncState {
    *u32 words;
    int  len;
    int  cap;
    int  pass;
    int  draws;
    int  uniformBytes;     // the uniform data's size, each block rounded up to 256
}

// An Encoder records draws for the pass it was made in. Make one per
// thread with dev.encoder(); they are translated in the order they were
// made.
struct Encoder {
    priv *EncState p;
}

impl Encoder {
    fn grow(view self, int n) unsafe {
        let e = self.p;
        var c = e[0].cap * 2;
        if c < 1024 { c = 1024; }
        while c < e[0].len + n { c *= 2; }
        e[0].words = mem.realloc(e[0].words, c);
        e[0].cap = c;
    }

    fn setPipeline(ref self, Pipeline p) unsafe {
        let e = self.p;
        if e[0].len + 2 > e[0].cap { self.grow(2); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_PIPELINE;
        w[1] = p.id;
        e[0].len += 2;
    }

    fn setBindings(ref self, Bindings b) unsafe {
        let e = self.p;
        if e[0].len + 2 > e[0].cap { self.grow(2); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_BINDINGS;
        w[1] = b.id;
        e[0].len += 2;
    }

    // setUniforms sets uniform block `slot` (a stage's k-th @uniform
    // parameter) for the following draws, in every stage of the pipeline
    // that has that slot. The value's bytes are copied now.
    fn setUniforms<T>(ref self, int slot, view T data) unsafe {
        let size = sizeof(T);
        let n = (size + 3) / 4;
        let e = self.p;
        if e[0].len + 2 + n > e[0].cap { self.grow(2 + n); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = u32.wrap(OP_UNIFORMS | (slot << 8));
        w[1] = u32.wrap(size);
        w[n + 1] = 0;
        mem.copy(mem.cast<u8>(mem.offset(w, 2)), mem.cast<u8>(mem.addr(data)), size);
        e[0].len += 2 + n;
        e[0].uniformBytes += (size + 255) & -256;
    }

    // setScissor limits the following draws to r (clamped to the target).
    fn setScissor(ref self, Rect r) unsafe {
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_SCISSOR;
        w[1] = u32.wrap(r.x);
        w[2] = u32.wrap(r.y);
        w[3] = u32.wrap(r.w);
        w[4] = u32.wrap(r.h);
        e[0].len += 5;
    }

    // setViewport maps clip space to r for the following draws.
    fn setViewport(ref self, Rect r) unsafe {
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_VIEWPORT;
        w[1] = u32.wrap(r.x);
        w[2] = u32.wrap(r.y);
        w[3] = u32.wrap(r.w);
        w[4] = u32.wrap(r.h);
        e[0].len += 5;
    }

    // draw draws count vertices from first, instances times.
    fn draw(ref self, int first, int count, int instances = 1) unsafe {
        let e = self.p;
        if e[0].len + 4 > e[0].cap { self.grow(4); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DRAW;
        w[1] = u32.wrap(first);
        w[2] = u32.wrap(count);
        w[3] = u32.wrap(instances);
        e[0].len += 4;
        e[0].draws += 1;
    }

    // drawIndexed draws count indices from firstIndex of the bindings'
    // index buffer, adding baseVertex to each, instances times.
    fn drawIndexed(ref self, int count, int firstIndex = 0, int baseVertex = 0, int instances = 1) unsafe {
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DRAW_INDEXED;
        w[1] = u32.wrap(count);
        w[2] = u32.wrap(firstIndex);
        w[3] = u32.wrap(baseVertex);
        w[4] = u32.wrap(instances);
        e[0].len += 5;
        e[0].draws += 1;
    }
}

// ---------------------------------------------------------------- device state

struct PassRec {
    PassDesc desc;
    int      firstEnc;
    int      encCount;
    int      width;       // the target's size
    int      height;
    PixelFormat colorFormat;
    PixelFormat depthFormat;
}

// DevState is the heap half of a Device; be (backend) points to the
// backend's own state.
struct DevState {
    Backend backend;
    str     adapter;
    int     width;
    int     height;
    bool    vsync;
    bool    depth;
    bool    debug;
    bool    headless;
    bool    resized;
    bool    inFrame;      // a swapchain image is acquired for this frame
    bool    inPass;
    int     frame;        // frames committed
    PixelFormat swapFormat;
    *u8     be;

    Pool<BufferObj>   buffers;
    Pool<ImageObj>    images;
    Pool<SamplerObj>  samplers;
    Pool<ShaderObj>   shaders;
    Pool<PipelineObj> pipelines;
    Pool<BindingsObj> bindings;

    List<PassRec> passes;     // this frame's
    **EncState encs;          // every encoder made so far, reused each frame
    int     nencs;
    int     usedEncs;         // this frame's
    int     lock;
    Stats   stats;
    Stats   last;
    int     sourceCompiles;   // shaders compiled from HLSL or MSL text
}

// A Device is a handle; copies name the same device. close() it once,
// before closing its window.
struct Device {
    priv *DevState p;
}

fn backendFromEnv(Backend b) : Backend {
    if b != Backend.Auto { return b; }
    let e = os.env("BISMUTH_GFX") ?? "";
    match e {
        "vulkan" => Backend.Vulkan,
        "d3d11" => Backend.D3D11,
        "d3d12" => Backend.D3D12,
        "metal" => Backend.Metal,
        _ => Backend.Auto,
    }
}

fn newState(Options o, int width, int height, bool headless) : *DevState unsafe {
    let p = mem.alloc<DevState>(1);
    mem.write(p, 0, DevState {
        backend: backendFromEnv(o.backend),
        adapter: "",
        width: width,
        height: height,
        vsync: o.vsync,
        depth: o.depth,
        debug: o.debug || (os.env("BISMUTH_GFX_DEBUG") ?? "") == "1",
        headless: headless,
        resized: false,
        inFrame: false,
        inPass: false,
        frame: 0,
        sourceCompiles: 0,
        swapFormat: PixelFormat.Bgra8,
        be: mem.null<u8>(),
        buffers: Pool<BufferObj>.new(),
        images: Pool<ImageObj>.new(),
        samplers: Pool<SamplerObj>.new(),
        shaders: Pool<ShaderObj>.new(),
        pipelines: Pool<PipelineObj>.new(),
        bindings: Pool<BindingsObj>.new(),
        passes: List<PassRec>(),
        encs: mem.null<*EncState>(),
        nencs: 0,
        usedEncs: 0,
        lock: 0,
        stats: Stats { passes: 0, encoders: 0, draws: 0, uniformBytes: 0 },
        last: Stats { passes: 0, encoders: 0, draws: 0, uniformBytes: 0 },
    });
    p
}

fn freeState(*DevState p) unsafe {
    ref p[0].buffers.release();
    ref p[0].images.release();
    ref p[0].samplers.release();
    ref p[0].shaders.release();
    ref p[0].pipelines.release();
    ref p[0].bindings.release();
    var i = 0;
    while i < p[0].nencs {
        let e = p[0].encs[i];
        if !mem.isNull(e[0].words) { mem.free(e[0].words); }
        mem.free(e);
        i += 1;
    }
    if !mem.isNull(p[0].encs) { mem.free(p[0].encs); }
    mem.drop(p, 0);
    mem.free(p);
}

// open makes a device drawing into the window.
fn open(window.Window w, Options o = Options {}) : Device ! GfxError unsafe {
    let p = newState(o, w.width(), w.height(), false);
    match sysOpen(p, w.native()) {
        Ok => Device { p: p },
        Err(e) => {
            freeState(p);
            return e;
        },
    }
}

// headless makes a device with no window: passes draw into render target
// images, and readImage reads them back. For tests, tools and benchmarks.
fn headless(Options o = Options {}) : Device ! GfxError unsafe {
    let p = newState(o, 0, 0, true);
    match sysOpen(p, window.Native { kind: 0, display: mem.null<u8>(), window: mem.null<u8>() }) {
        Ok => Device { p: p },
        Err(e) => {
            freeState(p);
            return e;
        },
    }
}

// formatSize is a pixel format's bytes per pixel.
fn formatSize(PixelFormat f) : int {
    match f {
        R8 => 1,
        Rgba8 => 4,
        Bgra8 => 4,
        Rgba16F => 8,
        Rgba32F => 16,
        Depth32F => 4,
        _ => 0,
    }
}

fn isDepth(PixelFormat f) : bool { f == PixelFormat.Depth32F }

impl Device {
    fn backend(view self) : Backend unsafe { self.p[0].backend }

    // adapter names the GPU (or software rasterizer) drawing.
    fn adapter(view self) : str unsafe { self.p[0].adapter }

    fn width(view self) : int unsafe { self.p[0].width }
    fn height(view self) : int unsafe { self.p[0].height }

    // swapchainFormat is the window's color format (PixelFormat.Default in
    // a pipeline means this).
    fn swapchainFormat(view self) : PixelFormat unsafe { self.p[0].swapFormat }

    // stats counts the last committed frame's passes, encoders and draws.
    fn stats(view self) : Stats unsafe { self.p[0].last }

    // sourceCompiles counts the shaders this device compiled from HLSL or
    // MSL text: those whose ShaderCode had no DXBC or Metal library for it
    // (bic made none where it ran) and, on D3D, no copy in the shader
    // cache. 0 on Vulkan, which takes SPIR-V. A shipped build compiled on
    // Windows and macOS keeps it at 0.
    fn sourceCompiles(view self) : int unsafe { self.p[0].sourceCompiles }

    // resize follows the window's framebuffer size (its Resize events).
    fn resize(view self, int width, int height) unsafe {
        let s = self.p;
        if width == s[0].width && height == s[0].height { return; }
        s[0].width = width;
        s[0].height = height;
        s[0].resized = true;
    }

    // ------------------------------------------------------------ objects

    fn buffer(view self, BufferDesc d) : Buffer ! GfxError unsafe {
        let s = self.p;
        var size = d.size;
        if size == 0 { size = d.data.len(); }
        if size <= 0 { return GfxError.Invalid("a buffer needs a size or data"); }
        if d.data.len() > size { return GfxError.Invalid("buffer data ({d.data.len()} bytes) is larger than its size ({size})"); }
        if !d.dynamic && d.data.len() == 0 { return GfxError.Invalid("an immutable buffer needs its data"); }
        var o = BufferObj { usage: d.usage, size: size, dynamic: d.dynamic, frameUpdated: -1, be: mem.null<u8>() };
        sysBuffer(s, ref o, d.data)?;
        Buffer { id: ref s[0].buffers.add(o) }
    }

    fn image(view self, ImageDesc d) : Image ! GfxError unsafe {
        let s = self.p;
        if d.width <= 0 || d.height <= 0 { return GfxError.Invalid("an image needs a size, got {d.width}x{d.height}"); }
        let ps = formatSize(d.format);
        if ps == 0 { return GfxError.Invalid("{d.format} is not an image format"); }
        if d.data.len() != 0 && d.data.len() != d.width * d.height * ps {
            return GfxError.Invalid("image data is {d.data.len()} bytes; {d.width}x{d.height} {d.format} needs {d.width * d.height * ps}");
        }
        var o = ImageObj { width: d.width, height: d.height, format: d.format, renderTarget: d.renderTarget, be: mem.null<u8>() };
        sysImage(s, ref o, d.data)?;
        Image { id: ref s[0].images.add(o) }
    }

    fn sampler(view self, SamplerDesc d = SamplerDesc {}) : Sampler ! GfxError unsafe {
        let s = self.p;
        var o = SamplerObj { desc: d, be: mem.null<u8>() };
        sysSampler(s, ref o)?;
        Sampler { id: ref s[0].samplers.add(o) }
    }

    // shader prepares a compiled stage (core.shader(f)) for pipelines:
    // the SPIR-V module, the HLSL compiled by D3DCompile, or the MSL
    // library. A pipeline made from ShaderCode makes its own.
    fn shader(view self, ShaderCode code) : Shader ! GfxError unsafe {
        let s = self.p;
        if code.stage == ShaderStage.Compute { return GfxError.Invalid("{code.name} is a compute stage; pipelines take vertex and fragment stages"); }
        var o = ShaderObj { code: code, refs: 1, be: mem.null<u8>() };
        sysShader(s, ref o)?;
        Shader { id: ref s[0].shaders.add(o) }
    }

    fn pipeline(view self, PipelineDesc d) : Pipeline ! GfxError unsafe {
        let s = self.p;
        if d.vertex.stage != ShaderStage.Vertex { return GfxError.Invalid("{d.vertex.name} is not a @vertex stage"); }
        if d.fragment.stage != ShaderStage.Fragment { return GfxError.Invalid("{d.fragment.name} is not a @fragment stage"); }
        let vs = self.shader(d.vertex)?;
        let fs = match self.shader(d.fragment) {
            Ok(f) => f,
            Err(e) => {
                self.destroyShader(vs);
                return e;
            },
        };
        match self.pipelineFrom(d, vs, fs) {
            Ok(p) => {
                // the pipeline holds the only references
                s[0].shaders.get(vs.id)[0].refs -= 1;
                s[0].shaders.get(fs.id)[0].refs -= 1;
                s[0].pipelines.get(p.id)[0].ownShaders = true;
                p
            },
            Err(e) => {
                self.destroyShader(vs);
                self.destroyShader(fs);
                return e;
            },
        }
    }

    // pipelineWith makes a pipeline from shaders made with shader(), which
    // pipelines can share.
    fn pipelineWith(view self, PipelineDesc d, Shader vs, Shader fs) : Pipeline ! GfxError unsafe {
        self.pipelineFrom(d, vs, fs)
    }

    fn pipelineFrom(view self, PipelineDesc d, Shader vs, Shader fs) : Pipeline ! GfxError unsafe {
        let s = self.p;
        let vo = s[0].shaders.get(vs.id);
        let fo = s[0].shaders.get(fs.id);
        if mem.isNull(vo) || mem.isNull(fo) { return GfxError.Invalid("pipeline: a destroyed shader"); }
        var desc = d;
        desc.vertex = vo[0].code;
        desc.fragment = fo[0].code;
        if desc.colorFormat == PixelFormat.Default { desc.colorFormat = s[0].swapFormat; }
        if desc.depthFormat == PixelFormat.Default { desc.depthFormat = s[0].depth ? PixelFormat.Depth32F : PixelFormat.None; }
        if isDepth(desc.colorFormat) || formatSize(desc.colorFormat) == 0 { return GfxError.Invalid("{desc.colorFormat} is not a color format"); }
        if desc.depthFormat != PixelFormat.None && !isDepth(desc.depthFormat) { return GfxError.Invalid("{desc.depthFormat} is not a depth format"); }
        var [16]UniformUse noUniforms;
        var o = PipelineObj {
            desc: desc, vs: vs, fs: fs, ownShaders: false, nuniforms: 0, uniforms: noUniforms,
            nimages: 0, nsamplers: 0, nbuffers: int(desc.vertex.bufferCount), be: mem.null<u8>(),
        };
        for stage in 0..2 {
            let code = stage == 0 ? desc.vertex : desc.fragment;
            for i in 0..int(code.bindingCount) {
                let b = code.bindings[i];
                match b.kind {
                    Uniform => {
                        if o.nuniforms == 16 { return GfxError.Invalid("pipeline: more than 16 uniform blocks"); }
                        o.uniforms[o.nuniforms] = UniformUse {
                            stage: stage, slot: int(b.slot), size: int(b.size), set: int(b.set), binding: int(b.binding), metal: int(b.metal), hlsl: int(b.hlsl),
                        };
                        o.nuniforms += 1;
                    },
                    Texture => { if int(b.slot) + 1 > o.nimages { o.nimages = int(b.slot) + 1; } },
                    Sampler => { if int(b.slot) + 1 > o.nsamplers { o.nsamplers = int(b.slot) + 1; } },
                    _ => { return GfxError.Invalid("{code.name}: storage buffers need compute passes, which gfx does not have yet"); },
                }
            }
        }
        sysPipeline(s, ref o)?;
        vo[0].refs += 1;
        fo[0].refs += 1;
        Pipeline { id: ref s[0].pipelines.add(o) }
    }

    fn bindings(view self, BindingsDesc d) : Bindings ! GfxError unsafe {
        let s = self.p;
        if d.vertex.len() > 8 { return GfxError.Invalid("bindings: more than 8 vertex buffers"); }
        if d.images.len() > 16 || d.samplers.len() > 16 { return GfxError.Invalid("bindings: more than 16 images or samplers"); }
        var [8]Buffer vbs;
        var [8]int vofs;
        var [16]Image imgs;
        var [16]Sampler smps;
        var o = BindingsObj {
            nvertex: d.vertex.len(), vertex: vbs, vertexOffsets: vofs, index: d.index, indexOffset: d.indexOffset,
            nimages: d.images.len(), images: imgs, nsamplers: d.samplers.len(), samplers: smps, be: mem.null<u8>(),
        };
        for i in 0..d.vertex.len() {
            let b = s[0].buffers.get(d.vertex[i].id);
            if mem.isNull(b) { return GfxError.Invalid("bindings: vertex buffer {i} is destroyed or not set"); }
            if b[0].usage != BufferUsage.Vertex { return GfxError.Invalid("bindings: buffer {i} is not a vertex buffer"); }
            o.vertex[i] = d.vertex[i];
            if i < d.vertexOffsets.len() { o.vertexOffsets[i] = d.vertexOffsets[i]; }
        }
        if d.index.id != 0 {
            let b = s[0].buffers.get(d.index.id);
            if mem.isNull(b) { return GfxError.Invalid("bindings: the index buffer is destroyed"); }
            if b[0].usage != BufferUsage.Index { return GfxError.Invalid("bindings: the index buffer is not an index buffer"); }
        }
        for i in 0..d.images.len() {
            if mem.isNull(s[0].images.get(d.images[i].id)) { return GfxError.Invalid("bindings: image {i} is destroyed or not set"); }
            o.images[i] = d.images[i];
        }
        for i in 0..d.samplers.len() {
            if mem.isNull(s[0].samplers.get(d.samplers[i].id)) { return GfxError.Invalid("bindings: sampler {i} is destroyed or not set"); }
            o.samplers[i] = d.samplers[i];
        }
        sysBindings(s, ref o)?;
        Bindings { id: ref s[0].bindings.add(o) }
    }

    // update replaces a dynamic buffer's contents for this frame. The
    // buffer grows when data is larger than it.
    fn update(view self, Buffer b, Slice<u8> data) unsafe {
        let s = self.p;
        let o = s[0].buffers.get(b.id);
        if mem.isNull(o) { panic("gfx: update of a destroyed buffer"); }
        if !o[0].dynamic { panic("gfx: update needs a dynamic buffer"); }
        if o[0].frameUpdated == s[0].frame { panic("gfx: a buffer is updated once a frame"); }
        if data.len() == 0 { return; }
        o[0].frameUpdated = s[0].frame;
        sysUpdate(s, o, data);
    }

    // updateImage replaces an image's pixels (the same size and format).
    fn updateImage(view self, Image img, Slice<u8> data) unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { panic("gfx: updateImage of a destroyed image"); }
        if data.len() != o[0].width * o[0].height * formatSize(o[0].format) {
            panic("gfx: updateImage needs {o[0].width * o[0].height * formatSize(o[0].format)} bytes, got {data.len()}");
        }
        if s[0].inPass { panic("gfx: updateImage inside a pass"); }
        sysUpdateImage(s, o, data);
    }

    // readImage reads a render target's pixels back, rows top to bottom.
    // It waits for the GPU to finish everything committed so far.
    fn readImage(view self, Image img) : List<u8> ! GfxError unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { return GfxError.Invalid("readImage: a destroyed image"); }
        if s[0].inPass { return GfxError.Invalid("readImage inside a pass"); }
        sysReadImage(s, o)
    }

    // destroy* free an object once the frames in flight are done with it.
    fn destroyBuffer(view self, Buffer b) unsafe {
        let s = self.p;
        let o = s[0].buffers.get(b.id);
        if mem.isNull(o) { return; }
        sysDropBuffer(s, o);
        ref s[0].buffers.remove(b.id);
    }

    fn destroyImage(view self, Image i) unsafe {
        let s = self.p;
        let o = s[0].images.get(i.id);
        if mem.isNull(o) { return; }
        sysDropImage(s, o);
        ref s[0].images.remove(i.id);
    }

    fn destroySampler(view self, Sampler x) unsafe {
        let s = self.p;
        let o = s[0].samplers.get(x.id);
        if mem.isNull(o) { return; }
        sysDropSampler(s, o);
        ref s[0].samplers.remove(x.id);
    }

    // destroyShader lets the shader go once no pipeline uses it.
    fn destroyShader(view self, Shader x) unsafe {
        let s = self.p;
        let o = s[0].shaders.get(x.id);
        if mem.isNull(o) { return; }
        o[0].refs -= 1;
        if o[0].refs > 0 { return; }
        sysDropShader(s, o);
        ref s[0].shaders.remove(x.id);
    }

    fn destroyPipeline(view self, Pipeline x) unsafe {
        let s = self.p;
        let o = s[0].pipelines.get(x.id);
        if mem.isNull(o) { return; }
        let vs = o[0].vs;
        let fs = o[0].fs;
        sysDropPipeline(s, o);
        ref s[0].pipelines.remove(x.id);
        self.destroyShader(vs);
        self.destroyShader(fs);
    }

    fn destroyBindings(view self, Bindings x) unsafe {
        let s = self.p;
        let o = s[0].bindings.get(x.id);
        if mem.isNull(o) { return; }
        sysDropBindings(s, o);
        ref s[0].bindings.remove(x.id);
    }

    // ------------------------------------------------------------ passes

    // beginPass starts a pass: into the window, or into d.color. For the
    // window it returns false when there is nothing to draw into this
    // frame (a minimized window): skip to commit().
    fn beginPass(view self, PassDesc d = PassDesc {}) : bool unsafe {
        let s = self.p;
        if s[0].inPass { panic("gfx: beginPass while a pass is open"); }
        var rec = PassRec {
            desc: d, firstEnc: s[0].usedEncs, encCount: 0, width: s[0].width, height: s[0].height,
            colorFormat: s[0].swapFormat, depthFormat: s[0].depth ? PixelFormat.Depth32F : PixelFormat.None,
        };
        if d.color.id != 0 {
            let c = s[0].images.get(d.color.id);
            if mem.isNull(c) { panic("gfx: beginPass into a destroyed image"); }
            if !c[0].renderTarget || isDepth(c[0].format) { panic("gfx: a pass's color image must be a color render target"); }
            rec.width = c[0].width;
            rec.height = c[0].height;
            rec.colorFormat = c[0].format;
            rec.depthFormat = PixelFormat.None;
        } else {
            if s[0].headless { panic("gfx: a headless device draws into images: set PassDesc.color"); }
            if s[0].width <= 0 || s[0].height <= 0 { return false; }
        }
        if d.depth.id != 0 {
            let z = s[0].images.get(d.depth.id);
            if mem.isNull(z) || !z[0].renderTarget || !isDepth(z[0].format) { panic("gfx: a pass's depth image must be a Depth32F render target"); }
            if z[0].width != rec.width || z[0].height != rec.height { panic("gfx: the depth image's size differs from the color target's"); }
            rec.depthFormat = z[0].format;
        }
        if !sysBegin(s, ref rec) { return false; }
        ref s[0].passes.push(rec);
        s[0].inPass = true;
        s[0].stats.passes += 1;
        true
    }

    // encoder returns an encoder for the open pass. Call it once per
    // thread that records; it may be called from any thread.
    fn encoder(view self) : Encoder unsafe {
        let s = self.p;
        if !s[0].inPass { panic("gfx: encoder() outside a pass"); }
        while !core.atomicCas(mem.addr(s[0].lock), 0, 1) {}
        if s[0].usedEncs == s[0].nencs {
            let n = s[0].nencs * 2 + 4;
            s[0].encs = mem.realloc(s[0].encs, n);
            var i = s[0].nencs;
            while i < n {
                let e = mem.alloc<EncState>(1);
                mem.write(e, 0, EncState { words: mem.null<u32>(), len: 0, cap: 0, pass: 0, draws: 0, uniformBytes: 0 });
                s[0].encs[i] = e;
                i += 1;
            }
            s[0].nencs = n;
        }
        let e = s[0].encs[s[0].usedEncs];
        s[0].usedEncs += 1;
        e[0].len = 0;
        e[0].draws = 0;
        e[0].uniformBytes = 0;
        e[0].pass = s[0].passes.len() - 1;
        core.atomicStore(mem.addr(s[0].lock), 0);
        Encoder { p: e }
    }

    // endPass ends the pass and translates its encoders into the
    // backend's commands. Every encoder of the pass must be done.
    fn endPass(view self) unsafe {
        let s = self.p;
        if !s[0].inPass { panic("gfx: endPass without beginPass"); }
        let pi = s[0].passes.len() - 1;
        let rec = s[0].passes.slot(pi);
        rec[0].encCount = s[0].usedEncs - rec[0].firstEnc;
        for i in rec[0].firstEnc..s[0].usedEncs {
            let e = s[0].encs[i];
            s[0].stats.draws += e[0].draws;
            s[0].stats.uniformBytes += e[0].uniformBytes;
        }
        s[0].stats.encoders += rec[0].encCount;
        sysEnd(s, rec);
        s[0].inPass = false;
    }

    // commit submits the frame and presents it (waiting for the display's
    // refresh with vsync).
    fn commit(view self) unsafe {
        let s = self.p;
        if s[0].inPass { panic("gfx: commit inside a pass"); }
        sysCommit(s);
        ref s[0].passes.clear();
        s[0].usedEncs = 0;
        s[0].inFrame = false;
        s[0].last = s[0].stats;
        s[0].stats = Stats { passes: 0, encoders: 0, draws: 0, uniformBytes: 0 };
        s[0].frame += 1;
    }

    // close waits for the GPU and frees everything the device made.
    fn close(view self) unsafe {
        let s = self.p;
        sysClose(s);
        freeState(s);
    }
}

// passEncoder returns encoder i of the frame (for the backends).
fn passEncoder(*DevState s, int i) : *EncState unsafe { s[0].encs[i] }

// clampRect clamps r to a w x h target.
fn clampRect(Rect r, int w, int h) : Rect {
    var x0 = r.x < 0 ? 0 : r.x;
    var y0 = r.y < 0 ? 0 : r.y;
    var x1 = r.x + r.w;
    var y1 = r.y + r.h;
    if x1 > w { x1 = w; }
    if y1 > h { y1 = h; }
    if x0 > x1 { x0 = x1; }
    if y0 > y1 { y0 = y1; }
    Rect { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
}

// wordRect reads a rectangle recorded after the header at words[i].
fn wordRect(*u32 words, int i) : Rect unsafe {
    Rect {
        x: int(i32.wrap(int(words[i + 1]))), y: int(i32.wrap(int(words[i + 2]))),
        w: int(i32.wrap(int(words[i + 3]))), h: int(i32.wrap(int(words[i + 4]))),
    }
}

// copyUniforms copies an encoder's uniform blocks to dst from offset at,
// each at a multiple of align, as the encoder's replay will find them,
// and returns the offset after them.
fn copyUniforms(*EncState e, *u8 dst, int at, int align) : int unsafe {
    let words = e[0].words;
    let n = e[0].len;
    var off = at;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_UNIFORMS {
            let size = int(words[i + 1]);
            mem.copy(mem.offset(dst, off), mem.cast<u8>(mem.offset(words, i + 2)), size);
            off += (size + align - 1) & -align;
            i += 2 + (size + 3) / 4;
        } else if op == OP_PIPELINE || op == OP_BINDINGS {
            i += 2;
        } else if op == OP_DRAW {
            i += 4;
        } else {
            i += 5;     // scissor, viewport, drawIndexed
        }
    }
    off
}
