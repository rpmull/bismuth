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
// Compute passes (beginCompute, enc.dispatch) run compute pipelines over
// storage buffers; images can have mip levels and be multisampled; a
// sorted pass (PassDesc.sort) reorders its draws by key, pipeline and
// bindings (sort.bi); and a pass recorded on several encoders is
// translated on several threads where the backend can (Options.parallel).
//
// Backends: Vulkan 1.3 (dynamic rendering) on Linux and Windows
// (vulkan.bi), Direct3D 12 and Direct3D 11 on Windows (d3d12_windows.bi,
// d3d11_windows.bi), Metal on macOS (sys_darwin.bi), WebGPU on the web
// (sys_web.bi, --target web: stages run as their WGSL), and on OSMX
// (sys_osmx.bi) Vulkan through a driver the program links in and names
// with gfx.provideVulkan (OSMX has no loader); there commit() copies each
// frame into the window's surface and presents it. Every API is loaded
// at run time, so a program starts on any machine and open() says what is
// missing. Backend.Auto picks the first that works: Vulkan, then D3D12,
// then D3D11 on Windows; Metal on macOS; WebGPU on the web. BISMUTH_GFX=vulkan|d3d12|d3d11|metal|webgpu
// overrides Auto.
//
// Not thread-safe: creating and destroying objects, passes and commit
// belong to one thread at a time. Encoders are safe on other threads
// between beginPass and endPass, as long as each is used by one thread.

import std.window;
import std.os;

enum Backend { Auto, Vulkan, D3D11, Metal, D3D12, WebGPU }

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
    int     samples = 1;     // MSAA for the window's passes: 1, 2, 4 or 8, resolved into the window at each pass's end
    bool    parallel = true; // translate a pass's encoders on several threads where the backend can (Vulkan, D3D12, Metal)
    bool    timing = false;  // measure each frame's GPU time with timestamp queries (Stats.gpuMs)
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

// Readback is a copy of an image region or a buffer range on its way back
// from the GPU (dev.readImageAsync, readBufferAsync): it is ready once the
// frame that recorded it has finished on the GPU, and takeReadback gives
// its bytes.
struct Readback { u32 id = 0; }

// Query is an occlusion query (dev.occlusionQuery): how many samples of
// the draws between enc.beginQuery(q) and enc.endQuery() passed the depth
// and stencil tests, known once the GPU has finished the frame
// (dev.queryResult), as bgfx's occlusion queries.
struct Query { u32 id = 0; }

impl Buffer { fn valid(view self) : bool { self.id != 0 } }
impl Image { fn valid(view self) : bool { self.id != 0 } }
impl Sampler { fn valid(view self) : bool { self.id != 0 } }
impl Shader { fn valid(view self) : bool { self.id != 0 } }
impl Pipeline { fn valid(view self) : bool { self.id != 0 } }
impl Bindings { fn valid(view self) : bool { self.id != 0 } }
impl Readback { fn valid(view self) : bool { self.id != 0 } }
impl Query { fn valid(view self) : bool { self.id != 0 } }

// ---------------------------------------------------------------- descriptors

// PixelFormat is an image's texel format. Not every device has every
// one: dev.supports(format) says, and image() refuses one it lacks.
enum PixelFormat {
    Default,       // in a PipelineDesc: the window's format (color) or depth buffer (depth)
    None,
    Rgba8,
    Bgra8,
    R8,
    Rgba16F,
    Rgba32F,
    Depth32F,
    R16F,
    Rg16F,
    R32F,
    Rg32F,
    Rgba16,           // 16-bit unsigned normalized channels
    Rgba8Srgb,        // sRGB-encoded color: sampling decodes it, drawing encodes it
    Bgra8Srgb,
    Depth16,
    Depth24Stencil8,  // the stencil is not used yet
    R32U,             // unsigned integers: not filtered or blended (render targets, copies, compute)
    Bc1,              // block-compressed (4x4 texels a block): BC1 (DXT1, RGBA, 8 bytes a block)
    Bc3,              // BC3 (DXT5, 16 bytes)
    Bc5,              // BC5 (two channels, 16 bytes)
    Bc7,              // BC7 (16 bytes)
}

// A Storage buffer is read and written by compute stages (MutSlice<T>
// parameters) and read by any stage (Slice<T>); a vertex or index
// buffer made with BufferDesc.storage is one as well.
enum BufferUsage { Vertex, Index, Storage }

enum IndexType { U16, U32 }

enum Primitive { Triangles, TriangleStrip, Lines, LineStrip, Points }

// Blend is a blend preset; PipelineDesc.blendState spells out any other.
enum Blend {
    None,             // replace
    Alpha,            // color: src * a + dst * (1 - a); alpha: src + dst * (1 - a) (bgfx's BLEND_ALPHA: BlendState.alpha())
    Premultiplied,    // src + dst * (1 - src.a)
    Additive,         // src * a + dst
}

// BlendFactor scales a blend's source or destination: by the source
// fragment (Src), the target's value (Dst) or the pass's blend constant
// (Constant: enc.setBlendConstant). In an alpha factor the Color ones
// read alpha.
enum BlendFactor {
    Zero, One, SrcColor, OneMinusSrcColor, SrcAlpha, OneMinusSrcAlpha, DstColor, OneMinusDstColor,
    DstAlpha, OneMinusDstAlpha, SrcAlphaSaturated, Constant, OneMinusConstant,
}

// BlendOp combines the scaled source and destination. Min and Max ignore
// the factors.
enum BlendOp { Add, Subtract, ReverseSubtract, Min, Max }

// BlendState is a blend equation for color (rgb) and alpha:
// result = src * srcFactor <op> dst * dstFactor. The default replaces.
struct BlendState {
    BlendFactor srcColor = BlendFactor.One;
    BlendFactor dstColor = BlendFactor.Zero;
    BlendOp     opColor = BlendOp.Add;
    BlendFactor srcAlpha = BlendFactor.One;
    BlendFactor dstAlpha = BlendFactor.Zero;
    BlendOp     opAlpha = BlendOp.Add;
}

impl BlendState {
    // alpha is straight alpha blending on alpha too (bgfx's
    // BGFX_STATE_BLEND_ALPHA): src * a + dst * (1 - a) in every channel.
    fn alpha() : BlendState {
        BlendState { srcColor: .SrcAlpha, dstColor: .OneMinusSrcAlpha, srcAlpha: .SrcAlpha, dstAlpha: .OneMinusSrcAlpha }
    }

    // replaces reports whether the state writes the source unchanged,
    // which needs no blending.
    fn replaces(view self) : bool {
        self.srcColor == BlendFactor.One && self.dstColor == BlendFactor.Zero && self.opColor == BlendOp.Add
            && self.srcAlpha == BlendFactor.One && self.dstAlpha == BlendFactor.Zero && self.opAlpha == BlendOp.Add
    }
}

impl Blend {
    // state is the preset's blend equation.
    fn state(self) : BlendState {
        match self {
            None => BlendState {},
            Alpha => BlendState { srcColor: .SrcAlpha, dstColor: .OneMinusSrcAlpha, srcAlpha: .One, dstAlpha: .OneMinusSrcAlpha },
            Premultiplied => BlendState { srcColor: .One, dstColor: .OneMinusSrcAlpha, srcAlpha: .One, dstAlpha: .OneMinusSrcAlpha },
            Additive => BlendState { srcColor: .SrcAlpha, dstColor: .One, srcAlpha: .One, dstAlpha: .One },
        }
    }
}

// Color write masks (PipelineDesc.writeMask): the channels a pipeline
// writes into its color target.
const u8 WRITE_RED = 1;
const u8 WRITE_GREEN = 2;
const u8 WRITE_BLUE = 4;
const u8 WRITE_ALPHA = 8;
const u8 WRITE_RGB = 7;
const u8 WRITE_ALL = 15;

enum Cull { None, Back, Front }

// Winding names the front face as seen on screen: counter-clockwise or
// clockwise, with clip space y up as in the built-in shaders.
enum Winding { Ccw, Cw }

enum Compare { Never, Less, Equal, LessEqual, Greater, NotEqual, GreaterEqual, Always }

enum Filter { Nearest, Linear }
// MipFilter picks between an image's mip levels: None reads level 0 only.
enum MipFilter { None, Nearest, Linear }
enum Wrap { Clamp, Repeat, Mirror, Border }   // Border: SamplerDesc.border outside the image
// BorderColor is what Wrap.Border reads outside an image: the three
// colors every API has.
enum BorderColor { TransparentBlack, OpaqueBlack, OpaqueWhite }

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
    Slice<u8>   data = noBytes();     // the contents (immutable buffers need them, storage buffers start zeroed without)
    int         size = 0;             // bytes; 0: data's length
    bool        dynamic = false;      // written with update() each frame; a copy per frame in flight (read-only to shaders)
    bool        storage = false;      // a vertex or index buffer that shaders also bind as a storage buffer
    bool        indirect = false;     // holds draw or dispatch arguments (DrawArgs, DrawIndexedArgs, DispatchArgs) for enc.drawIndirect ...
}

// ImportDesc describes a buffer made over host memory the program already
// holds (dev.importBuffer), instead of a copy of it: the GPU reads (and
// with writable, writes) that memory itself. memory's start and length are
// multiples of HostImport.alignment (HostImport.span finds the aligned
// range around some bytes), and it stays mapped and unchanged for the
// buffer's life, until destroyBuffer returns (or close()).
struct ImportDesc {
    Slice<u8>   memory;
    BufferUsage usage = BufferUsage.Storage;
    bool        storage = false;      // a vertex or index buffer that shaders also bind as a storage buffer
    bool        indirect = false;     // holds draw or dispatch arguments
    bool        writable = false;     // shaders may write it (a MutSlice parameter): the memory must be writable; else they only read it
}

// HostImport says whether this device makes buffers over host memory
// (dev.importBuffer) and what that memory must be. Vulkan devices with
// VK_EXT_external_memory_host can; other backends and devices cannot (why
// says what is missing).
struct HostImport {
    bool supported;
    str  why;            // when not supported
    int  alignment;      // an import's start address and length are multiples of this (minImportedHostPointerAlignment)
    int  maxSize;        // the largest import in bytes (maxMemoryAllocationSize)
}

// HostSpan is the aligned range of host memory to import around some
// bytes (HostImport.span): start and size in the same terms as the bytes'
// offset, and offset, where the bytes begin inside it.
struct HostSpan {
    int start;
    int size;
    int offset;
}

impl HostImport {
    // span is the smallest aligned range around size bytes at offset, an
    // offset from an aligned base (a page-aligned mapping of a file, say):
    // import base + start for size bytes, and bind the bytes at offset
    // (BindingsDesc.storageOffsets). The range may reach past the bytes up
    // to the next multiple of alignment; that memory must be mapped too
    // (a file mapping's last page is).
    fn span(view self, int offset, int size) : HostSpan {
        let a = self.alignment < 1 ? 1 : self.alignment;
        let start = offset / a * a;
        let end = (offset + size + a - 1) / a * a;
        HostSpan { start: start, size: end - start, offset: offset - start }
    }
}

// StorageLimits are a device's limits on binding storage buffers
// (BindingsDesc.storageOffsets and storageSizes).
struct StorageLimits {
    int offsetAlignment;   // a storage binding's offset is a multiple of this (minStorageBufferOffsetAlignment)
    int maxRange;          // the most bytes one storage binding covers (maxStorageBufferRange); 0: no limit known
}

// DrawArgs are the arguments of one enc.drawIndirect draw, as a buffer
// holds them (the same layout on every API).
struct DrawArgs {
    u32 vertexCount;
    u32 instanceCount;
    u32 firstVertex;
    u32 firstInstance;
}

// DrawIndexedArgs are one enc.drawIndexedIndirect draw's.
struct DrawIndexedArgs {
    u32 indexCount;
    u32 instanceCount;
    u32 firstIndex;
    i32 baseVertex;
    u32 firstInstance;
}

// DispatchArgs are one enc.dispatchIndirect dispatch's workgroup counts.
struct DispatchArgs {
    u32 x;
    u32 y;
    u32 z;
}

// ImageKind is an image's shape: one 2D image, a cube map (six square
// faces, sampled by direction: TextureCube in shaders), or an array of
// 2D layers (Texture2DArray). A cube's faces are its layers 0 to 5, in
// the order +X, -X, +Y, -Y, +Z, -Z.
enum ImageKind { D2, Cube, D2Array }

// MAX_LAYERS is how many layers a D2Array image has at most.
const MAX_LAYERS = 2048;

struct ImageDesc {
    int         width;
    int         height;
    PixelFormat format = PixelFormat.Rgba8;
    ImageKind   kind = ImageKind.D2;
    int         layers = 1;           // a D2Array's layers (1 to MAX_LAYERS); a cube has 6
    Slice<u8>   data = noBytes();     // level 0's rows top to bottom, tightly packed; each layer's (face's) in turn
    bool        renderTarget = false; // a pass can draw into it (color or depth)
    int         mipLevels = 1;        // 0: a full chain down to 1x1; levels below 0 come from it (generateMipmaps)
    int         samples = 1;          // a multisampled render target: 2, 4 or 8 (resolved by a pass, never sampled)
    bool        storage = false;      // compute stages write it (StorageImage2D<T>): see storageTexel; starts zeroed without data
}

// ImageRegion is a rectangle of one mip level of one layer (cube face)
// of an image, in texels from the level's top-left corner. A width or
// height of 0 reaches the level's right or bottom edge. A compressed
// image's regions are whole 4x4 blocks, but at the level's edges.
struct ImageRegion {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
    int level = 0;
    int layer = 0;
}

struct SamplerDesc {
    Filter    filter = Filter.Linear;       // minification and magnification, unless set apart below
    Wrap      wrap = Wrap.Clamp;            // every axis, unless set apart below
    MipFilter mipFilter = MipFilter.Linear;
    Compare   compare = Compare.Never;   // Never: an ordinary sampler; else a comparison sampler (SamplerCmp in shaders)
    Filter?   minFilter = null;          // null: filter
    Filter?   magFilter = null;
    Wrap?     wrapU = null;              // null: wrap
    Wrap?     wrapV = null;
    Wrap?     wrapW = null;
    BorderColor border = BorderColor.TransparentBlack;
    int       maxAnisotropy = 1;         // 1: off; up to 16 (clamped to what the device has)
    f32       lodBias = 0.0;
    f32       minLod = 0.0;
    f32       maxLod = 1000.0;           // mipFilter None reads level 0 whatever this says
}

impl SamplerDesc {
    fn minF(view self) : Filter { self.minFilter ?? self.filter }
    fn magF(view self) : Filter { self.magFilter ?? self.filter }
    fn u(view self) : Wrap { self.wrapU ?? self.wrap }
    fn v(view self) : Wrap { self.wrapV ?? self.wrap }
    fn w(view self) : Wrap { self.wrapW ?? self.wrap }
    // lodRange is the levels sampled, as min and max level.
    fn lodRange(view self) : [2]f32 { [self.minLod, self.mipFilter == MipFilter.None ? 0.0 : self.maxLod] }
    fn anisotropy(view self) : int { self.maxAnisotropy < 1 ? 1 : self.maxAnisotropy > 16 ? 16 : self.maxAnisotropy }
}

// VertexFormat is how a vertex attribute is stored in its buffer
// (ShaderVertexFormat): 32-bit floats and integers, normalized or integer
// 8- and 16-bit components, half floats and 10-10-10-2.
type VertexFormat = ShaderVertexFormat;

// VertexBufferLayout is how a pipeline steps through vertex buffer slot
// i: stride bytes per vertex (a multiple of 4; 0 reads one element for
// every vertex), or per instance with instance set.
struct VertexBufferLayout {
    int  stride;
    bool instance = false;
}

// VertexAttr says where the vertex stage's attribute at location (its
// k-th field, counted across its vertex struct parameters) comes from:
// buffer slot buffer, at offset bytes into each element, stored as
// format (one of the attribute's kind: see ShaderVertexFormat).
struct VertexAttr {
    int          location;
    int          buffer = 0;
    int          offset = 0;
    VertexFormat format;
}

// VertexLayout replaces the vertex input a vertex stage's struct
// parameters give (one buffer per parameter, its fields tightly packed
// as declared): vertex data laid out by another program (bgfx's
// VertexLayout, a model file) is drawn as it is. Every attribute the
// stage reads must be in attrs; ones it does not read are ignored.
struct VertexLayout {
    List<VertexBufferLayout> buffers = List<VertexBufferLayout>();
    List<VertexAttr>         attrs = List<VertexAttr>();
}

// ColorTarget is how a pipeline writes one of several color targets
// (PipelineDesc.colorTargets): the target's format, and its blending and
// write mask as PipelineDesc's blend, blendState and writeMask say for one.
struct ColorTarget {
    PixelFormat format;
    Blend       blend = Blend.None;
    BlendState? blendState = null;
    u8          writeMask = WRITE_ALL;
}

// MAX_COLOR_TARGETS is how many color targets a pass and a pipeline have
// at most.
const MAX_COLOR_TARGETS = 8;

struct PipelineDesc {
    ShaderCode  vertex;
    ShaderCode  fragment;
    Primitive   primitive = Primitive.Triangles;
    IndexType   indexType = IndexType.U32;
    Blend       blend = Blend.None;
    BlendState? blendState = null;               // any blend equation; overrides blend when set
    u8          writeMask = WRITE_ALL;           // the color channels written (WRITE_RED | ... ); 0 writes none
    bool        alphaToCoverage = false;         // with MSAA: the fragment's alpha decides the samples it covers
    Cull        cull = Cull.None;
    Winding     frontFace = Winding.Ccw;
    Compare     depthCompare = Compare.Always;   // Always and no depthWrite: no depth test
    bool        depthWrite = false;
    PixelFormat colorFormat = PixelFormat.Default;   // None: no color target (a depth-only pass's pipelines)
    List<ColorTarget> colorTargets = List<ColorTarget>();   // several color targets (MRT), in the fragment stage's result order; overrides colorFormat, blend, blendState and writeMask
    PixelFormat depthFormat = PixelFormat.Default;
    VertexLayout? vertexLayout = null;           // the vertex buffers' layout; null: as the vertex stage's struct parameters declare it
    int         samples = 0;                     // 0: the window's (Options.samples); a pass's samples must match
    f32         depthBias = 0.0;                 // added to each fragment's depth, in the depth format's smallest steps
    f32         depthBiasSlope = 0.0;            // times the triangle's depth slope, added too (shadow casters)
    f32         depthBiasClamp = 0.0;            // the bias's largest size (or smallest, below 0); 0: no clamp
    bool        background = false;              // on the web: made while the program goes on (pipelineReady)
}

// ComputeDesc describes a compute pipeline: a @compute stage, run by
// enc.dispatch in compute passes (dev.beginCompute()).
struct ComputeDesc {
    ShaderCode compute;
}

// BindingsDesc is what one draw reads: vertex buffers by slot (the vertex
// stage's struct parameters in order), an index buffer for drawIndexed,
// and images and samplers by slot. A stage's texture k and sampler k
// (its k-th texture parameter, of any kind, and Sampler parameter) read
// images[k] and samplers[k], in either stage: an image of the kind the
// texture reads (a Cube one for a TextureCube, a D2Array one for a
// Texture2DArray, else a D2 one); a compute stage's storage images
// (StorageImage2D<T>) count with its textures, and read and write
// images[k] made with ImageDesc.storage, of a format of their texel
// (storageTexel); its k-th storage buffer (MutSlice<T> or Slice<T>
// parameter, of either kind, in parameter order) reads storage[k].
struct BindingsDesc {
    List<Buffer>  vertex = List<Buffer>();
    List<int>     vertexOffsets = List<int>();   // bytes, per vertex buffer; missing ones are 0
    Buffer        index = Buffer {};
    int           indexOffset = 0;
    List<Image>   images = List<Image>();
    List<Sampler> samplers = List<Sampler>();
    List<Buffer>  storage = List<Buffer>();
    List<int>     storageOffsets = List<int>();  // bytes, per storage buffer: where the binding starts in it (multiples of StorageLimits.offsetAlignment); missing ones are 0
    List<int>     storageSizes = List<int>();    // bytes, per storage buffer: how much it covers; missing ones and 0 are the rest of the buffer
}

// PassDesc describes a pass: into a render target image (color), or
// with only a depth image (depth) a depth-only pass, or else into the
// window's swapchain. A multisampled color target resolves into resolve
// at the pass's end; the window's does into the window.
struct PassDesc {
    Color      clear = Color { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };
    LoadAction action = LoadAction.Clear;
    LoadAction? depthAction = null;   // what the pass does with depth first; null: action
    Image      color = Image {};
    List<Image> colors = List<Image>();   // several color targets (MRT), in place of color: the fragment stage's results in order
    List<Color> clears = List<Color>();   // per color target, for a Clear action; missing ones are clear
    Image      depth = Image {};      // a depth render target; the window's own with Options.depth when color is not set either
    f32        clearDepth = 1.0;
    Image      resolve = Image {};    // a single-sample render target of color's size and format
    bool       sort = false;          // draw in order of sort key (enc.setSortKey), then pipeline, then bindings
    int        layer = 0;             // the layer (cube face) of the Cube and D2Array targets drawn into; D2 targets have one
    str        label = "";            // names the pass in Stats.gpuPasses
}

// Stats counts the last committed frame's work.
struct Stats {
    int passes;
    int encoders;
    int draws;
    int uniformBytes;
    int dispatches;
    f64 gpuMs;           // with Options.timing: the GPU time of the latest frame the GPU finished; -1 when not known
    List<PassTime> gpuPasses = List<PassTime>();   // with Options.timing (Vulkan): that frame's passes in order, each timed from the end of the one before
}

// PassTime is one pass's GPU time in Stats.gpuPasses: from the end of the
// pass before it (the frame's start for the first), so the copies and
// barriers between passes count to the pass after them.
struct PassTime {
    str  label;          // PassDesc.label, or beginCompute's
    bool compute;
    f64  ms;
}

fn noStats() : Stats { Stats { passes: 0, encoders: 0, draws: 0, uniformBytes: 0, dispatches: 0, gpuMs: -1.0 } }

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
    bool storage;        // shaders may bind it as a storage buffer
    bool indirect;       // draws and dispatches read their arguments from it
    int  frameUpdated;   // the frame its last update() wrote
    *u8  be;
    bool imported = false;   // dev.importBuffer: over the program's memory
    bool writable = true;    // shaders may write it (an import without ImportDesc.writable may not)
}

struct ImageObj {
    int         width;
    int         height;
    PixelFormat format;
    bool        renderTarget;
    int         mipLevels;
    int         samples;
    ImageKind   kind = ImageKind.D2;
    int         layers = 1;    // 1, 6 for a cube, or a D2Array's
    bool        storage = false;   // ImageDesc.storage: a StorageImage2D binds it
    *u8         be;
}

// QueryObj is an occlusion query: the samples counted in the latest
// frame the GPU finished that began it (-1 before one has), summed over
// that frame's begins as the backend reads them.
struct QueryObj {
    i64 result = -1;
    int frame = -1;      // the frame result counts
}

// MAX_QUERY_BEGINS is how many times a frame may begin queries
// (enc.beginQuery), the same query several times included: each begin is
// a query of the backend's own.
const MAX_QUERY_BEGINS = 1024;

// QueryUse is a begin of query id in a frame; the backend's query for it
// is numbered by its place among the frame's QueryUses.
struct QueryUse {
    u32 id;
    int frame;
}

// QueryUses are the query begins of one frame in flight, in the order a
// backend numbered them (up to MAX_QUERY_BEGINS); lock guards them from
// streams translated in parallel.
struct QueryUses {
    *QueryUse uses;
    int n;
    int lock;
}

// ReadbackObj is a readback: size bytes, which the backend's be holds
// once the GPU has copied them.
struct ReadbackObj {
    int  size;
    bool image;          // of an image region (else of a buffer range)
    *u8  be;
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
    int stage;     // 0 vertex (or compute), 1 fragment
    int slot;
    int size;
    int set;       // Vulkan descriptor set and binding
    int binding;
    int metal;     // Metal buffer index
    int hlsl;      // D3D register b<hlsl>
}

// StorageUse is one storage buffer a pipeline's stage binds: the stage's
// index-th storage parameter, read from BindingsDesc.storage[index].
struct StorageUse {
    int  stage;
    int  index;
    bool write;    // true: MutSlice<T> (read-write), false: Slice<T>
    int  stride;
    int  set;
    int  binding;
    int  metal;
    int  hlsl;     // u<hlsl> when written, else t<hlsl>
}

// TargetState is how a pipeline writes one of its color targets.
struct TargetState {
    PixelFormat format;
    bool        blend;        // blending on: state is not a plain replace
    BlendState  state;
    u8          writeMask;    // WRITE_* bits
}

// A compute pipeline (compute is set) keeps its stage in desc.vertex and
// in vs; desc.fragment is the same code and fs is not set. stageCount
// says how many of desc's stages a backend looks at.
struct PipelineObj {
    PipelineDesc desc;
    Shader       vs;
    Shader       fs;
    bool         compute;
    bool         ownShaders;            // made from ShaderCode: destroy them with it
    int          ntargets;              // color targets: 0 (a depth-only pipeline) or more
    [8]TargetState targets;
    int          nuniforms;
    [16]UniformUse uniforms;
    int          nimages;               // textures read, over both stages: slots 0..nimages-1
    int          nsamplers;
    int          nbuffers;              // vertex buffers
    int          nstorage;
    [16]StorageUse storage;
    int          nstorageSlots;         // BindingsDesc.storage entries read: 0..nstorageSlots-1
    *u8          be;
}

impl PipelineObj {
    fn stageCount(view self) : int { self.compute ? 1 : 2 }
    fn stageCode(view self, int stage) : ShaderCode { stage == 0 ? self.desc.vertex : self.desc.fragment }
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
    int        nstorage;
    [16]Buffer storage;
    [16]int    storageOffsets;   // bytes into each storage buffer
    [16]int    storageSizes;     // bytes each covers; 0: the rest of it
    *u8        be;
}

// ---------------------------------------------------------------- encoders

const OP_PIPELINE = 1;
const OP_BINDINGS = 2;
const OP_UNIFORMS = 3;      // header | slot << 8, size in bytes, then the data in words
const OP_SCISSOR = 4;
const OP_VIEWPORT = 5;
const OP_DRAW = 6;          // first, count, instances, firstInstance
const OP_DRAW_INDEXED = 7;  // count, firstIndex, baseVertex, instances, firstInstance
const OP_DISPATCH = 8;      // x, y, z workgroups
const OP_SORT_KEY = 9;      // the key for the following draws (sorted passes)
const OP_BLEND_CONSTANT = 10; // r, g, b, a as f32 bits
const OP_VERTEX_BUFFER = 11;  // header | slot << 8, buffer id, offset in bytes
const OP_INDEX_BUFFER = 12;   // buffer id, offset in bytes
const OP_DRAW_INDIRECT = 13;  // header | indexed << 8, buffer id, offset, count, stride
const OP_DISPATCH_INDIRECT = 14;  // buffer id, offset
const OP_BEGIN_QUERY = 15;  // query id
const OP_END_QUERY = 16;

// opWords is the length in words of the command at words[i].
fn opWords(*u32 words, int i) : int unsafe {
    let op = int(words[i] & 255);
    if op == OP_UNIFORMS { return 2 + (int(words[i + 1]) + 3) / 4; }
    if op == OP_PIPELINE || op == OP_BINDINGS || op == OP_SORT_KEY || op == OP_BEGIN_QUERY { return 2; }
    if op == OP_END_QUERY { return 1; }
    if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER || op == OP_DISPATCH_INDIRECT { return 3; }
    if op == OP_DISPATCH { return 4; }
    if op == OP_DRAW_INDIRECT { return 5; }
    if op == OP_DRAW_INDEXED { return 6; }
    5       // scissor, viewport, draw, blend constant
}

// EncState is an encoder's command stream, kept by the device and reused
// every frame.
struct EncState {
    *u32 words;
    int  len;
    int  cap;
    int  pass;
    int  draws;            // draws and dispatches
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

    // setUniforms sets uniform block `slot` (a stage's @uniform parameter
    // of that slot: @uniform(slot: n), else its place among the stage's
    // blocks) for the following draws, in every stage of the pipeline that
    // has that slot. The value's bytes are copied now.
    fn setUniforms<T>(ref self, int slot, view T data) unsafe {
        ref self.uniformBytes(slot, mem.cast<u8>(mem.addr(data)), sizeof(T));
    }

    // setUniformBytes is setUniforms with the block's bytes, of a size
    // known at run time (bgfx's uniform buffers). A draw panics when they
    // are so much shorter than the pipeline's block that the GPU would read
    // past them.
    fn setUniformBytes(ref self, int slot, Slice<u8> data) unsafe {
        if data.len() > 65536 { panic("gfx: setUniformBytes of {data.len()} bytes; a uniform block has at most 65536"); }
        ref self.uniformBytes(slot, data.data(), data.len());
    }

    priv fn uniformBytes(ref self, int slot, *u8 data, int size) unsafe {
        if slot < 0 || slot > 15 { panic("gfx: uniform slot {slot}; slots are 0 to 15"); }
        let n = (size + 3) / 4;
        let e = self.p;
        if e[0].len + 2 + n > e[0].cap { self.grow(2 + n); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = u32.wrap(OP_UNIFORMS | (slot << 8));
        w[1] = u32.wrap(size);
        if n > 0 { w[n + 1] = 0; }
        mem.copy(mem.cast<u8>(mem.offset(w, 2)), data, size);
        e[0].len += 2 + n;
        e[0].uniformBytes += (size + 255) & -256;
    }

    // setVertexBuffer reads vertex buffer slot from b, offset bytes in, for
    // the following draws, in place of the bindings' (bgfx's
    // setVertexBuffer: one buffer of many meshes or a frame's transient
    // vertices, without a Bindings per offset). setBindings puts the
    // bindings' buffers back.
    fn setVertexBuffer(ref self, int slot, Buffer b, int offset = 0) unsafe {
        if slot < 0 || slot >= 8 { panic("gfx: setVertexBuffer slot {slot}; slots are 0 to 7"); }
        if offset < 0 { panic("gfx: setVertexBuffer at offset {offset}"); }
        let e = self.p;
        if e[0].len + 3 > e[0].cap { self.grow(3); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = u32.wrap(OP_VERTEX_BUFFER | (slot << 8));
        w[1] = b.id;
        w[2] = u32.wrap(offset);
        e[0].len += 3;
    }

    // setIndexBuffer reads indices from b, offset bytes in, for the
    // following drawIndexed calls, in place of the bindings' index buffer,
    // until setBindings.
    fn setIndexBuffer(ref self, Buffer b, int offset = 0) unsafe {
        if offset < 0 { panic("gfx: setIndexBuffer at offset {offset}"); }
        let e = self.p;
        if e[0].len + 3 > e[0].cap { self.grow(3); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_INDEX_BUFFER;
        w[1] = b.id;
        w[2] = u32.wrap(offset);
        e[0].len += 3;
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

    // draw draws count vertices from first, instances times, the
    // instances numbered from firstInstance: per-instance vertex buffers
    // are read from that instance on. @instanceIndex counts from
    // firstInstance on Vulkan and Metal, and from 0 on Direct3D, whose
    // SV_InstanceID leaves it out.
    fn draw(ref self, int first, int count, int instances = 1, int firstInstance = 0) unsafe {
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DRAW;
        w[1] = u32.wrap(first);
        w[2] = u32.wrap(count);
        w[3] = u32.wrap(instances);
        w[4] = u32.wrap(firstInstance);
        e[0].len += 5;
        e[0].draws += 1;
    }

    // drawIndexed draws count indices from firstIndex of the index buffer
    // (the bindings', or setIndexBuffer's), adding baseVertex to each,
    // instances times from firstInstance (as draw).
    fn drawIndexed(ref self, int count, int firstIndex = 0, int baseVertex = 0, int instances = 1, int firstInstance = 0) unsafe {
        let e = self.p;
        if e[0].len + 6 > e[0].cap { self.grow(6); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DRAW_INDEXED;
        w[1] = u32.wrap(count);
        w[2] = u32.wrap(firstIndex);
        w[3] = u32.wrap(baseVertex);
        w[4] = u32.wrap(instances);
        w[5] = u32.wrap(firstInstance);
        e[0].len += 6;
        e[0].draws += 1;
    }

    // drawIndirect draws count times with the DrawArgs in buffer args from
    // offset, stride bytes apart (a compute pass may have written them:
    // the GPU reads them when it draws). args is made with
    // BufferDesc.indirect.
    fn drawIndirect(ref self, Buffer args, int offset = 0, int count = 1, int stride = 16) unsafe {
        ref self.indirectDraw(false, args, offset, count, stride, 16);
    }

    // drawIndexedIndirect is drawIndirect with DrawIndexedArgs (20 bytes)
    // and the index buffer drawIndexed reads.
    fn drawIndexedIndirect(ref self, Buffer args, int offset = 0, int count = 1, int stride = 20) unsafe {
        ref self.indirectDraw(true, args, offset, count, stride, 20);
    }

    priv fn indirectDraw(ref self, bool indexed, Buffer args, int offset, int count, int stride, int size) unsafe {
        if offset < 0 || offset % 4 != 0 || count < 0 || stride < size || stride % 4 != 0 {
            panic("gfx: an indirect draw at offset {offset} (a multiple of 4), {count} times, {stride} bytes apart (at least {size}, a multiple of 4)");
        }
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = u32.wrap(OP_DRAW_INDIRECT | (indexed ? 256 : 0));
        w[1] = args.id;
        w[2] = u32.wrap(offset);
        w[3] = u32.wrap(count);
        w[4] = u32.wrap(stride);
        e[0].len += 5;
        e[0].draws += 1;
    }

    // dispatchIndirect runs the compute pipeline on the workgroup counts
    // the DispatchArgs in buffer args at offset give.
    fn dispatchIndirect(ref self, Buffer args, int offset = 0) unsafe {
        if offset < 0 || offset % 4 != 0 { panic("gfx: dispatchIndirect at offset {offset}; a multiple of 4"); }
        let e = self.p;
        if e[0].len + 3 > e[0].cap { self.grow(3); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DISPATCH_INDIRECT;
        w[1] = args.id;
        w[2] = u32.wrap(offset);
        e[0].len += 3;
        e[0].draws += 1;
    }

    // dispatch runs the compute pipeline on x * y * z workgroups (each
    // the stage's @compute size). In a compute pass, each dispatch sees
    // what the ones before it wrote.
    fn dispatch(ref self, int x, int y = 1, int z = 1) unsafe {
        let e = self.p;
        if e[0].len + 4 > e[0].cap { self.grow(4); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_DISPATCH;
        w[1] = u32.wrap(x);
        w[2] = u32.wrap(y);
        w[3] = u32.wrap(z);
        e[0].len += 4;
        e[0].draws += 1;
    }

    // setBlendConstant sets the color the Constant and OneMinusConstant
    // blend factors read, for the following draws. Each pass starts with
    // (0, 0, 0, 0).
    fn setBlendConstant(ref self, Color c) unsafe {
        let e = self.p;
        if e[0].len + 5 > e[0].cap { self.grow(5); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_BLEND_CONSTANT;
        w[1] = core.bitcast<u32>(c.r);
        w[2] = core.bitcast<u32>(c.g);
        w[3] = core.bitcast<u32>(c.b);
        w[4] = core.bitcast<u32>(c.a);
        e[0].len += 5;
    }

    // beginQuery counts the samples of the following draws that pass the
    // depth and stencil tests into occlusion query q, until endQuery (draw
    // an object's bounds with color and depth writes off, and the object
    // itself next frame when any passed). One query counts at a time in an
    // encoder, in a render pass, and ends in the encoder it began in; a
    // query begun several times in a frame (in several passes or
    // encoders) counts their sum. In a sorted pass each draw counts into
    // the query it was recorded in.
    fn beginQuery(ref self, Query q) unsafe {
        let e = self.p;
        if e[0].len + 2 > e[0].cap { self.grow(2); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_BEGIN_QUERY;
        w[1] = q.id;
        e[0].len += 2;
    }

    // endQuery ends the query beginQuery began.
    fn endQuery(ref self) unsafe {
        let e = self.p;
        if e[0].len + 1 > e[0].cap { self.grow(1); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_END_QUERY;
        e[0].len += 1;
    }

    // setSortKey sets the key of the following draws, in a pass made with
    // PassDesc.sort: draws go in key order, and within a key grouped by
    // pipeline and bindings. Keys are 0 until set. Other passes ignore it.
    fn setSortKey(ref self, u32 key) unsafe {
        let e = self.p;
        if e[0].len + 2 > e[0].cap { self.grow(2); }
        let w = mem.offset(e[0].words, e[0].len);
        w[0] = OP_SORT_KEY;
        w[1] = key;
        e[0].len += 2;
    }
}

// ---------------------------------------------------------------- device state

struct PassRec {
    PassDesc desc;
    bool     compute;     // a compute pass: dispatches, no attachments
    int      firstEnc;
    int      encCount;
    int      width;       // the target's size
    int      height;
    PixelFormat colorFormat;   // the first color target's, or None
    PixelFormat depthFormat;
    int      ncolors;          // color targets: 0 to MAX_COLOR_TARGETS (the window is one)
    [8]Image colors;           // the color target images (the window's: none)
    [8]PixelFormat colorFormats;
    int      samples;
    int      sorted;      // with desc.sort: the first of the sorted streams in DevState.sortEncs, which replace the encoders
    int      sortedCount;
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
    int     samples;      // the window's passes' MSAA samples
    bool    parallel;     // Options.parallel
    bool    timing;       // Options.timing
    bool    headless;
    window.Window? win;   // the window open() draws into: a backend that copies frames into its surface asks it for that (OSMX)
    bool    resized;
    // setVsync changed vsync since the swap chain was made
    bool    vsyncChanged;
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
    Pool<ReadbackObj> readbacks;
    Pool<QueryObj>    queries;

    List<PassRec> passes;     // this frame's
    **EncState encs;          // every encoder made so far, reused each frame
    int     nencs;
    int     usedEncs;         // this frame's
    int     lock;
    Stats   stats;
    Stats   last;
    f64     gpuMs;            // the backend's latest GPU frame time, or -1
    List<PassTime> gpuPasses; // that frame's passes, where the backend times them
    int     sourceCompiles;   // shaders compiled from HLSL or MSL text
    Sorter  sorter;           // sorted passes' streams and scratch (sort.bi)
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
        "webgpu" => Backend.WebGPU,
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
        samples: o.samples < 1 ? 1 : o.samples,
        parallel: o.parallel && (os.env("BISMUTH_GFX_THREADS") ?? "") != "1",
        timing: o.timing,
        headless: headless,
        win: null,
        resized: false,
        vsyncChanged: false,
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
        readbacks: Pool<ReadbackObj>.new(),
        queries: Pool<QueryObj>.new(),
        passes: List<PassRec>(),
        encs: mem.null<*EncState>(),
        nencs: 0,
        usedEncs: 0,
        lock: 0,
        stats: noStats(),
        last: noStats(),
        gpuMs: -1.0,
        gpuPasses: List<PassTime>(),
        sorter: newSorter(),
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
    ref p[0].readbacks.release();
    ref p[0].queries.release();
    var i = 0;
    while i < p[0].nencs {
        let e = p[0].encs[i];
        if !mem.isNull(e[0].words) { mem.free(e[0].words); }
        mem.free(e);
        i += 1;
    }
    if !mem.isNull(p[0].encs) { mem.free(p[0].encs); }
    ref p[0].sorter.release();
    mem.drop(p, 0);
    mem.free(p);
}

// open makes a device drawing into the window.
fn open(window.Window w, Options o = Options {}) : Device ! GfxError unsafe {
    if !validSamples(o.samples) { return GfxError.Invalid("Options.samples is {o.samples}; it is 1, 2, 4 or 8"); }
    let p = newState(o, w.width(), w.height(), false);
    p[0].win = w;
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

// openPixels makes a device whose frames land in memory: commit() copies
// each one into pixels, width x height 32-bit pixels with a row stride of
// width * 4, in the byte order dev.swapchainFormat() names (Bgra8: B, G,
// R, A bytes; Rgba8 on an OSMX screen that is not BGR). Passes without a
// target draw the frame, as into a window. For software compositors,
// remote screens and tests; OSMX's windows are drawn this way (open). The
// memory must outlive the device. Vulkan only.
fn openPixels(*u8 pixels, int width, int height, Options o = Options {}) : Device ! GfxError unsafe {
    if mem.isNull(pixels) || width <= 0 || height <= 0 { return GfxError.Invalid("openPixels needs memory and a size, not {width}x{height}"); }
    if !validSamples(o.samples) { return GfxError.Invalid("Options.samples is {o.samples}; it is 1, 2, 4 or 8"); }
    let p = newState(o, width, height, false);
    if p[0].backend != Backend.Auto && p[0].backend != Backend.Vulkan {
        let b = p[0].backend;
        freeState(p);
        return GfxError.Unavailable("openPixels draws with Vulkan, not {b}");
    }
    p[0].backend = Backend.Vulkan;
    match sysOpen(p, window.Native { kind: window.NATIVE_OSMX, display: pixels, window: mem.null<u8>() }) {
        Ok => Device { p: p },
        Err(e) => {
            freeState(p);
            return e;
        },
    }
}

// formatSize is a pixel format's bytes per pixel, or for a compressed
// format bytes per 4x4 block; 0 for Default and None.
fn formatSize(PixelFormat f) : int {
    match f {
        R8 => 1,
        Rgba8 => 4,
        Bgra8 => 4,
        Rgba16F => 8,
        Rgba32F => 16,
        Depth32F => 4,
        R16F => 2,
        Rg16F => 4,
        R32F => 4,
        Rg32F => 8,
        Rgba16 => 8,
        Rgba8Srgb => 4,
        Bgra8Srgb => 4,
        Depth16 => 2,
        Depth24Stencil8 => 4,
        R32U => 4,
        Bc1 => 8,
        Bc3 => 16,
        Bc5 => 16,
        Bc7 => 16,
        _ => 0,
    }
}

fn isDepth(PixelFormat f) : bool { f == PixelFormat.Depth32F || f == PixelFormat.Depth16 || f == PixelFormat.Depth24Stencil8 }

fn hasStencil(PixelFormat f) : bool { f == PixelFormat.Depth24Stencil8 }

// isCompressed reports a block-compressed format: images of it are
// sampled only, and their mip levels below 0 are not generated.
fn isCompressed(PixelFormat f) : bool { f == PixelFormat.Bc1 || f == PixelFormat.Bc3 || f == PixelFormat.Bc5 || f == PixelFormat.Bc7 }

// storageTexel is the StorageImage2D texel type that reads and writes
// images of a format (ImageDesc.storage), or null for a format that
// shaders do not store to on every API: vec4 for Rgba8, Rgba16F and
// Rgba32F, f32 for R32F and u32 for R32U.
fn storageTexel(PixelFormat f) : ShaderTexel? {
    match f {
        Rgba8 => ShaderTexel.Vec4,
        Rgba16F => ShaderTexel.Vec4,
        Rgba32F => ShaderTexel.Vec4,
        R32F => ShaderTexel.F32,
        R32U => ShaderTexel.U32,
        _ => null,
    }
}

// isInteger reports an integer format, which is neither filtered nor blended.
fn isInteger(PixelFormat f) : bool { f == PixelFormat.R32U }

// rowBytes is the bytes in one row of a w-wide image's data: a row of
// pixels, or for a compressed format a row of 4x4 blocks.
fn rowBytes(PixelFormat f, int w) : int { isCompressed(f) ? (w + 3) / 4 * formatSize(f) : w * formatSize(f) }

// rowCount is how many rows rowBytes describes in an h-high image.
fn rowCount(PixelFormat f, int h) : int { isCompressed(f) ? (h + 3) / 4 : h }

// wholeBlocks is n texels grown to whole 4x4 blocks: Direct3D counts a
// compressed region in blocks, and a small mip level ends inside one.
fn wholeBlocks(PixelFormat f, int n) : int { isCompressed(f) ? (n + 3) / 4 * 4 : n }

// imageBytes is a w x h image's size in bytes, tightly packed.
fn imageBytes(PixelFormat f, int w, int h) : int { rowBytes(f, w) * rowCount(f, h) }

fn validSamples(int n) : bool { n == 1 || n == 2 || n == 4 || n == 8 }

// canGenerateMips reports whether mip levels of a format can be made from
// level 0 (generateMipmaps): not for compressed or integer formats, whose
// levels are uploaded instead.
fn canGenerateMips(PixelFormat f) : bool { !isCompressed(f) && !isInteger(f) && !isDepth(f) }

// fullMips is the number of levels in a full mip chain of a w x h image.
fn fullMips(int w, int h) : int {
    var n = 1;
    var m = w > h ? w : h;
    while m > 1 {
        m = m / 2;
        n += 1;
    }
    n
}

// mipSize is a level's size: halved per level, at least 1.
fn mipSize(int size, int level) : int {
    let x = size >> level;
    x < 1 ? 1 : x
}

// isStorage reports whether shaders may bind the buffer as a storage buffer.
fn isStorage(view BufferObj b) : bool { b.usage == BufferUsage.Storage || b.storage }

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

    // resize follows the window's framebuffer size (its Resize events). A
    // size with no pixels (a window dragged down to no client area) is not
    // one a swap chain can have: the swap chain keeps its size until the
    // window has pixels again.
    // setVsync: whether presenting waits for the display's refresh, from the
    // next frame (Options.vsync at open). Vulkan makes its swap chain again
    // with the other present mode; Direct3D and Metal switch in place.
    fn setVsync(view self, bool on) unsafe {
        let s = self.p;
        if s[0].vsync == on { return; }
        s[0].vsync = on;
        s[0].vsyncChanged = true;
    }

    fn vsync(view self) : bool unsafe { self.p[0].vsync }

    fn resize(view self, int width, int height) unsafe {
        let s = self.p;
        if width <= 0 || height <= 0 { return; }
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
        let storage = d.usage == BufferUsage.Storage || d.storage;
        if !d.dynamic && d.data.len() == 0 && !storage { return GfxError.Invalid("an immutable buffer needs its data"); }
        if storage && size % 4 != 0 { return GfxError.Invalid("a storage buffer's size is a multiple of 4 bytes, not {size}"); }
        var o = BufferObj { usage: d.usage, size: size, dynamic: d.dynamic, storage: d.storage, indirect: d.indirect, frameUpdated: -1, be: mem.null<u8>() };
        sysBuffer(s, ref o, d.data)?;
        Buffer { id: ref s[0].buffers.add(o) }
    }

    // importBuffer makes a buffer over host memory the program holds, with
    // no copy: the GPU reads it where it is (an integrated GPU, or over PCIe
    // for a discrete one). The memory's start and length are multiples of
    // hostImport().alignment, and it stays mapped and unchanged until
    // destroyBuffer returns; the program changes it only where the GPU has
    // finished with it. Unavailable where the device cannot import at all
    // (hostImport().supported is false); Failed when the driver refuses this
    // memory: RADV imports only anonymous memory the process may write, not
    // a file mapping or read-only pages, and Intel's driver no read-only
    // pages (docs/graphics.md, Buffers over host memory).
    fn importBuffer(view self, ImportDesc d) : Buffer ! GfxError unsafe {
        let s = self.p;
        let hi = sysHostImport(s);
        if !hi.supported { return GfxError.Unavailable(hi.why); }
        let size = d.memory.len();
        let addr = core.bitcast<int>(d.memory.data());
        if size <= 0 { return GfxError.Invalid("importBuffer: no memory"); }
        if addr % hi.alignment != 0 || size % hi.alignment != 0 {
            return GfxError.Invalid("importBuffer: the memory's start and length ({size} bytes) are multiples of {hi.alignment} bytes (HostImport.alignment; HostImport.span finds that range)");
        }
        if hi.maxSize > 0 && size > hi.maxSize { return GfxError.Invalid("importBuffer: {size} bytes is more than this device imports at once ({hi.maxSize}, HostImport.maxSize)"); }
        var o = BufferObj {
            usage: d.usage, size: size, dynamic: false, storage: d.storage, indirect: d.indirect, frameUpdated: -1, be: mem.null<u8>(),
            imported: true, writable: d.writable,
        };
        sysImportBuffer(s, ref o, d.memory)?;
        Buffer { id: ref s[0].buffers.add(o) }
    }

    // hostImport says whether importBuffer works on this device and what
    // memory it takes.
    fn hostImport(view self) : HostImport unsafe { sysHostImport(self.p) }

    // storageLimits are this device's limits on storage bindings' offsets
    // and sizes (BindingsDesc.storageOffsets, storageSizes).
    fn storageLimits(view self) : StorageLimits unsafe { sysStorageLimits(self.p) }

    fn image(view self, ImageDesc d) : Image ! GfxError unsafe {
        let s = self.p;
        if d.width <= 0 || d.height <= 0 { return GfxError.Invalid("an image needs a size, got {d.width}x{d.height}"); }
        let ps = formatSize(d.format);
        if ps == 0 { return GfxError.Invalid("{d.format} is not an image format"); }
        var layers = 1;
        if d.kind == ImageKind.Cube {
            if d.width != d.height { return GfxError.Invalid("a cube image's faces are square, not {d.width}x{d.height}"); }
            if d.layers != 1 && d.layers != 6 { return GfxError.Invalid("a cube image has 6 faces, not {d.layers} layers"); }
            layers = 6;
        } else if d.kind == ImageKind.D2Array {
            if d.layers < 1 || d.layers > MAX_LAYERS { return GfxError.Invalid("a D2Array image has 1 to {MAX_LAYERS} layers, not {d.layers}"); }
            layers = d.layers;
        } else if d.layers != 1 {
            return GfxError.Invalid("a D2 image has one layer, not {d.layers}: layers are for ImageKind.D2Array");
        }
        let size = imageBytes(d.format, d.width, d.height) * layers;
        if d.data.len() != 0 && d.data.len() != size {
            let each = layers > 1 ? " ({layers} layers)" : "";
            return GfxError.Invalid("image data is {d.data.len()} bytes; {d.width}x{d.height} {d.format}{each} needs {size}");
        }
        if layers > 1 && d.samples > 1 { return GfxError.Invalid("a {d.kind} image is not multisampled"); }
        if isCompressed(d.format) && (d.renderTarget || d.samples > 1) { return GfxError.Invalid("a {d.format} image is sampled only: no render target"); }
        if isCompressed(d.format) && (d.width % 4 != 0 || d.height % 4 != 0) { return GfxError.Invalid("a {d.format} image's size is whole 4x4 blocks, not {d.width}x{d.height}"); }
        if !sysSupports(s, d.format, d.renderTarget) {
            return GfxError.Invalid("this {s[0].backend} device has no {d.format} images{d.renderTarget ? " to draw into" : ""} (dev.supports)");
        }
        let full = fullMips(d.width, d.height);
        let mips = d.mipLevels == 0 ? full : d.mipLevels;
        if mips < 1 || mips > full { return GfxError.Invalid("a {d.width}x{d.height} image has 1 to {full} mip levels, not {d.mipLevels}"); }
        if mips > 1 && isDepth(d.format) { return GfxError.Invalid("depth images have one mip level"); }
        if !validSamples(d.samples) { return GfxError.Invalid("an image has 1, 2, 4 or 8 samples, not {d.samples}"); }
        var data = d.data;
        var zeros = List<u8>();
        if d.storage {
            if storageTexel(d.format) == null { return GfxError.Invalid("a storage image is Rgba8, Rgba16F, Rgba32F, R32F or R32U, not {d.format}"); }
            if d.kind != ImageKind.D2 || mips != 1 || d.samples != 1 { return GfxError.Invalid("a storage image is a D2 image of one mip level and one sample"); }
            if data.len() == 0 {
                // compute stages may read it before anything is stored
                zeros = List<u8>.withCapacity(size);
                for k in 0..size { ref zeros.push(0); }
                data = zeros.asSlice();
            }
        }
        if d.samples > 1 {
            if !d.renderTarget { return GfxError.Invalid("a multisampled image is a render target"); }
            if mips > 1 { return GfxError.Invalid("a multisampled image has one mip level"); }
            if d.data.len() != 0 { return GfxError.Invalid("a multisampled image takes no data"); }
        }
        var o = ImageObj {
            width: d.width, height: d.height, format: d.format, renderTarget: d.renderTarget, mipLevels: mips, samples: d.samples,
            kind: d.kind, layers: layers, storage: d.storage, be: mem.null<u8>(),
        };
        sysImage(s, ref o, data)?;
        if mips > 1 && d.data.len() != 0 && canGenerateMips(d.format) { sysGenerateMipmaps(s, mem.addr(o)); }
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
        if vo[0].code.stage != ShaderStage.Vertex { return GfxError.Invalid("{vo[0].code.name} is not a @vertex stage"); }
        if fo[0].code.stage != ShaderStage.Fragment { return GfxError.Invalid("{fo[0].code.name} is not a @fragment stage"); }
        var desc = d;
        desc.vertex = vo[0].code;
        desc.fragment = fo[0].code;
        if d.vertexLayout != null { applyLayout(ref desc.vertex, d.vertexLayout)?; }
        if desc.colorTargets.len() > MAX_COLOR_TARGETS { return GfxError.Invalid("a pipeline has at most {MAX_COLOR_TARGETS} color targets, not {desc.colorTargets.len()}"); }
        for k in 0..desc.colorTargets.len() {
            let f = desc.colorTargets[k].format;
            if f == PixelFormat.None || f == PixelFormat.Default || isDepth(f) || formatSize(f) == 0 { return GfxError.Invalid("color target {k}: {f} is not a color format"); }
        }
        if desc.colorTargets.len() > 0 { desc.colorFormat = desc.colorTargets[0].format; }
        if desc.colorFormat == PixelFormat.Default { desc.colorFormat = s[0].swapFormat; }
        if desc.depthFormat == PixelFormat.Default { desc.depthFormat = s[0].depth ? PixelFormat.Depth32F : PixelFormat.None; }
        if desc.colorFormat != PixelFormat.None && (isDepth(desc.colorFormat) || formatSize(desc.colorFormat) == 0) {
            return GfxError.Invalid("{desc.colorFormat} is not a color format");
        }
        if desc.depthFormat != PixelFormat.None && !isDepth(desc.depthFormat) { return GfxError.Invalid("{desc.depthFormat} is not a depth format"); }
        if desc.colorFormat == PixelFormat.None && desc.depthFormat == PixelFormat.None { return GfxError.Invalid("a pipeline draws into a color or a depth target"); }
        if desc.samples == 0 { desc.samples = s[0].samples; }
        if !validSamples(desc.samples) { return GfxError.Invalid("a pipeline has 1, 2, 4 or 8 samples, not {desc.samples}"); }
        var o = newPipelineObj(desc, vs, fs, false);
        for t in 0..o.ntargets {
            if o.targets[t].blend && isInteger(o.targets[t].format) { return GfxError.Invalid("color target {t} is {o.targets[t].format}, which is not blended"); }
        }
        bindingUses(ref o)?;
        sysPipeline(s, ref o)?;
        vo[0].refs += 1;
        fo[0].refs += 1;
        Pipeline { id: ref s[0].pipelines.add(o) }
    }

    // pipelineReady reports whether a pipeline made with
    // PipelineDesc.background can be drawn with yet, or why it could not be
    // made. A browser takes tens of milliseconds over one, which a frame
    // has no room for; until it is ready, draws with it draw nothing. The
    // other backends have made it when pipeline() returns: always true.
    fn pipelineReady(view self, Pipeline x) : bool ! GfxError unsafe {
        let o = self.p[0].pipelines.get(x.id);
        if mem.isNull(o) { return GfxError.Invalid("pipelineReady: a destroyed pipeline"); }
        if !o[0].desc.background { return true; }
        sysPipelineReady(o)
    }

    // computePipeline makes a pipeline that runs a @compute stage in
    // compute passes. It is destroyed with destroyPipeline.
    fn computePipeline(view self, ComputeDesc d) : Pipeline ! GfxError unsafe {
        let s = self.p;
        if d.compute.stage != ShaderStage.Compute { return GfxError.Invalid("{d.compute.name} is not a @compute stage"); }
        checkCompute(s, d.compute)?;
        let cs = self.shader(d.compute)?;
        var desc = PipelineDesc { vertex: d.compute, fragment: d.compute, colorFormat: PixelFormat.None, depthFormat: PixelFormat.None, samples: 1 };
        var o = newPipelineObj(desc, cs, Shader {}, true);
        o.ownShaders = true;
        match bindingUses(ref o) {
            Ok => {},
            Err(e) => {
                self.destroyShader(cs);
                return e;
            },
        }
        match sysPipeline(s, ref o) {
            Ok => {},
            Err(e) => {
                self.destroyShader(cs);
                return e;
            },
        }
        Pipeline { id: ref s[0].pipelines.add(o) }
    }

    fn bindings(view self, BindingsDesc d) : Bindings ! GfxError unsafe {
        let s = self.p;
        if d.vertex.len() > 8 { return GfxError.Invalid("bindings: more than 8 vertex buffers"); }
        if d.images.len() > 16 || d.samplers.len() > 16 { return GfxError.Invalid("bindings: more than 16 images or samplers"); }
        if d.storage.len() > 16 { return GfxError.Invalid("bindings: more than 16 storage buffers"); }
        var [8]Buffer vbs;
        var [8]int vofs;
        var [16]Image imgs;
        var [16]Sampler smps;
        var [16]Buffer sbs;
        var [16]int sofs;
        var [16]int ssizes;
        var o = BindingsObj {
            nvertex: d.vertex.len(), vertex: vbs, vertexOffsets: vofs, index: d.index, indexOffset: d.indexOffset,
            nimages: d.images.len(), images: imgs, nsamplers: d.samplers.len(), samplers: smps,
            nstorage: d.storage.len(), storage: sbs, storageOffsets: sofs, storageSizes: ssizes, be: mem.null<u8>(),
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
            let im = s[0].images.get(d.images[i].id);
            if mem.isNull(im) { return GfxError.Invalid("bindings: image {i} is destroyed or not set"); }
            if im[0].samples > 1 { return GfxError.Invalid("bindings: image {i} is multisampled; shaders read the image a pass resolves it into"); }
            o.images[i] = d.images[i];
        }
        for i in 0..d.storage.len() {
            let b = s[0].buffers.get(d.storage[i].id);
            if mem.isNull(b) { return GfxError.Invalid("bindings: storage buffer {i} is destroyed or not set"); }
            if !isStorage(b[0]) { return GfxError.Invalid("bindings: buffer {i} is not a storage buffer (BufferUsage.Storage, or BufferDesc.storage)"); }
            o.storage[i] = d.storage[i];
            let off = i < d.storageOffsets.len() ? d.storageOffsets[i] : 0;
            let size = i < d.storageSizes.len() ? d.storageSizes[i] : 0;
            let lim = sysStorageLimits(s);
            let range = size == 0 ? b[0].size - off : size;
            if lim.maxRange > 0 && range > lim.maxRange && !b[0].dynamic {
                return GfxError.Invalid("bindings: storage buffer {i}'s binding covers {range} bytes, more than this device's {lim.maxRange} (StorageLimits.maxRange); bind part of it with storageOffsets and storageSizes");
            }
            if off == 0 && size == 0 { continue; }
            if off < 0 || size < 0 || off >= b[0].size || off + size > b[0].size {
                return GfxError.Invalid("bindings: storage buffer {i}'s range ({size} bytes at {off}) is not inside its {b[0].size} bytes");
            }
            if off % lim.offsetAlignment != 0 {
                return GfxError.Invalid("bindings: storage buffer {i}'s offset {off} is not a multiple of {lim.offsetAlignment} (StorageLimits.offsetAlignment)");
            }
            if size % 4 != 0 { return GfxError.Invalid("bindings: storage buffer {i}'s size {size} is not a multiple of 4 bytes"); }
            if b[0].dynamic { return GfxError.Invalid("bindings: storage buffer {i} is dynamic, and dynamic buffers bind whole"); }
            if s[0].backend == Backend.D3D11 { return GfxError.Invalid("bindings: D3D11 binds whole storage buffers (no storageOffsets or storageSizes)"); }
            o.storageOffsets[i] = off;
            o.storageSizes[i] = size;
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

    // updateImage replaces an image's pixels (the same size and format,
    // every layer).
    fn updateImage(view self, Image img, Slice<u8> data) unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { panic("gfx: updateImage of a destroyed image"); }
        let size = imageBytes(o[0].format, o[0].width, o[0].height) * o[0].layers;
        if data.len() != size { panic("gfx: updateImage needs {size} bytes, got {data.len()}"); }
        if s[0].inPass { panic("gfx: updateImage inside a pass"); }
        if o[0].samples > 1 { panic("gfx: updateImage of a multisampled image"); }
        sysUpdateImage(s, o, data);
        if o[0].mipLevels > 1 && canGenerateMips(o[0].format) { sysGenerateMipmaps(s, o); }
    }

    // generateMipmaps remakes an image's mip levels below 0 from level 0,
    // each a box-filtered half of the one above. Images made with data,
    // and updateImage, do it themselves; a render target drawn into by a
    // pass needs it before it is sampled with mips.
    fn generateMipmaps(view self, Image img) unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { panic("gfx: generateMipmaps of a destroyed image"); }
        if s[0].inPass { panic("gfx: generateMipmaps inside a pass"); }
        if o[0].mipLevels > 1 && canGenerateMips(o[0].format) { sysGenerateMipmaps(s, o); }
    }

    // supports reports whether this device makes images of a format,
    // and render targets of it when renderTarget is set (bgfx's
    // isTextureValid). Block-compressed formats are never render targets.
    fn supports(view self, PixelFormat f, bool renderTarget = false) : bool unsafe {
        if formatSize(f) == 0 || (renderTarget && isCompressed(f)) { return false; }
        sysSupports(self.p, f, renderTarget)
    }

    // readImage reads an image's pixels back (level 0), rows top to
    // bottom, each layer's in turn. It waits for the GPU to finish
    // everything committed so far.
    fn readImage(view self, Image img) : List<u8> ! GfxError unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { return GfxError.Invalid("readImage: a destroyed image"); }
        if s[0].inPass { return GfxError.Invalid("readImage inside a pass"); }
        if o[0].samples > 1 { return GfxError.Invalid("readImage of a multisampled image: read the image a pass resolves it into"); }
        if isCompressed(o[0].format) { return GfxError.Invalid("readImage of a compressed image"); }
        sysReadImage(s, o)
    }

    // readBuffer reads a buffer's contents back (a storage buffer that
    // compute passes wrote, say). It waits for the GPU to finish
    // everything committed so far; commit() the passes that write it
    // first.
    fn readBuffer(view self, Buffer buf) : List<u8> ! GfxError unsafe {
        let s = self.p;
        let o = s[0].buffers.get(buf.id);
        if mem.isNull(o) { return GfxError.Invalid("readBuffer: a destroyed buffer"); }
        if s[0].inPass { return GfxError.Invalid("readBuffer inside a pass"); }
        sysReadBuffer(s, o)
    }

    // updateImageRegion replaces the texels of a region of an image: data
    // is its rows top to bottom, stride bytes apart (0: tightly packed,
    // rowBytes(format, width)), as bgfx's pitch. It is recorded ahead of the next pass, like
    // updateImage, but leaves the levels below alone: generateMipmaps
    // remakes them from level 0.
    fn updateImageRegion(view self, Image img, ImageRegion region, Slice<u8> data, int stride = 0) unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { panic("gfx: updateImageRegion of a destroyed image"); }
        if s[0].inPass { panic("gfx: updateImageRegion inside a pass"); }
        if o[0].samples > 1 || isDepth(o[0].format) { panic("gfx: updateImageRegion of a {o[0].samples > 1 ? "multisampled" : "depth"} image"); }
        let r = match regionOf(o, region) {
            Ok(r) => r,
            Err(e) => panic("gfx: updateImageRegion: {e}"),
        };
        let row = rowBytes(o[0].format, r.width);
        let rows = rowCount(o[0].format, r.height);
        let pitch = stride == 0 ? row : stride;
        if pitch < row { panic("gfx: updateImageRegion: rows of {pitch} bytes; a {r.width}-wide {o[0].format} row is {row}"); }
        if data.len() < pitch * (rows - 1) + row { panic("gfx: updateImageRegion needs {pitch * (rows - 1) + row} bytes for {r.width}x{r.height}, got {data.len()}"); }
        if pitch == row {
            sysUpdateRegion(s, o, r, data.sub(0, row * rows));
            return;
        }
        // the backends take tightly packed rows
        var packed = List<u8>.withCapacity(row * rows);
        for y in 0..rows {
            for i in 0..row { ref packed.push(data[y * pitch + i]); }
        }
        sysUpdateRegion(s, o, r, packed.asSlice());
    }

    // copiesDepth reports whether copyImage takes depth images as whole
    // levels (onto a level of the same size): on Vulkan, D3D11 and D3D12.
    fn copiesDepth(view self) : bool unsafe {
        let b = self.p[0].backend;
        b == Backend.Vulkan || b == Backend.D3D11 || b == Backend.D3D12
    }

    // copiesDepthRegions reports whether copyImage takes any rectangle of
    // a depth image: on Vulkan. Direct3D copies depth only as whole
    // levels.
    fn copiesDepthRegions(view self) : bool unsafe { self.p[0].backend == Backend.Vulkan }

    // copyImage copies a region of src into dst at to's x, y, level and
    // layer (its width and height are from's), on the GPU, ahead of the
    // next pass. The images have the same format and are single-sample;
    // depth images (their depth, and stencil with it) only where
    // copiesDepth() is true, and only whole levels of one size where
    // copiesDepthRegions() is not. src and dst may be one image, with different
    // levels or layers. A depth image copied into keeps the depth for a
    // later pass that loads it (depthAction .Load) and for sampling.
    fn copyImage(view self, Image src, ImageRegion from, Image dst, ImageRegion to) unsafe {
        let s = self.p;
        let a = s[0].images.get(src.id);
        let b = s[0].images.get(dst.id);
        if mem.isNull(a) || mem.isNull(b) { panic("gfx: copyImage of a destroyed image"); }
        if s[0].inPass { panic("gfx: copyImage inside a pass"); }
        if a[0].format != b[0].format { panic("gfx: copyImage from {a[0].format} to {b[0].format}: the formats differ"); }
        if a[0].samples > 1 || b[0].samples > 1 { panic("gfx: copyImage copies single-sample images"); }
        if isDepth(a[0].format) && !self.copiesDepth() { panic("gfx: copyImage of a depth image on {s[0].backend} (copiesDepth() is false)"); }
        let r = match regionOf(a, from) {
            Ok(r) => r,
            Err(e) => panic("gfx: copyImage from: {e}"),
        };
        let t = match regionOf(b, ImageRegion { x: to.x, y: to.y, width: r.width, height: r.height, level: to.level, layer: to.layer }) {
            Ok(t) => t,
            Err(e) => panic("gfx: copyImage to: {e}"),
        };
        if src.id == dst.id && r.level == t.level && r.layer == t.layer { panic("gfx: copyImage within one level of one layer"); }
        if isDepth(a[0].format) && !self.copiesDepthRegions() && !(coversLevel(a, r) && coversLevel(b, t)) {
            panic("gfx: copyImage of {r.width}x{r.height} at ({r.x}, {r.y}) of a depth image to ({t.x}, {t.y}): {s[0].backend} copies whole levels (copiesDepthRegions() is false)");
        }
        sysCopyImage(s, a, r, b, t);
    }

    // readImageRegion reads a region of an image back, rows top to bottom
    // and tightly packed. It waits for the GPU to finish everything
    // committed so far.
    fn readImageRegion(view self, Image img, ImageRegion region) : List<u8> ! GfxError unsafe {
        let s = self.p;
        let rb = self.readImageAsync(img, region)?;
        let o = s[0].readbacks.get(rb.id);
        match sysFinish(s) {
            Ok => {},
            Err(e) => {
                self.destroyReadback(rb);
                return e;
            },
        }
        let out = sysReadbackTake(s, o);
        self.destroyReadback(rb);
        out
    }

    // readImageAsync records a copy of a region of an image (level 0 of
    // layer 0, whole, by default) into memory the CPU reads, in this frame,
    // and returns at once: the bytes are there once the GPU has finished
    // the frame (readbackReady), a frame or two after commit(), and
    // takeReadback gives them, rows top to bottom and tightly packed.
    fn readImageAsync(view self, Image img, ImageRegion region = ImageRegion {}) : Readback ! GfxError unsafe {
        let s = self.p;
        let o = s[0].images.get(img.id);
        if mem.isNull(o) { return GfxError.Invalid("readImageAsync: a destroyed image"); }
        if s[0].inPass { return GfxError.Invalid("readImageAsync inside a pass"); }
        if o[0].samples > 1 { return GfxError.Invalid("readImageAsync of a multisampled image: read the image a pass resolves it into"); }
        if isDepth(o[0].format) { return GfxError.Invalid("readImageAsync of a depth image"); }
        let r = regionOf(o, region)?;
        var rb = ReadbackObj { size: imageBytes(o[0].format, r.width, r.height), image: true, be: mem.null<u8>() };
        sysReadImageAsync(s, ref rb, o, r)?;
        Readback { id: ref s[0].readbacks.add(rb) }
    }

    // readBufferAsync records a copy of size bytes of a buffer from offset
    // (0: the rest), as readImageAsync does an image's.
    fn readBufferAsync(view self, Buffer buf, int offset = 0, int size = 0) : Readback ! GfxError unsafe {
        let s = self.p;
        let o = s[0].buffers.get(buf.id);
        if mem.isNull(o) { return GfxError.Invalid("readBufferAsync: a destroyed buffer"); }
        if s[0].inPass { return GfxError.Invalid("readBufferAsync inside a pass"); }
        let n = size == 0 ? o[0].size - offset : size;
        if offset < 0 || n <= 0 || offset + n > o[0].size || offset % 4 != 0 || n % 4 != 0 {
            return GfxError.Invalid("readBufferAsync of bytes {offset}..{offset + n} of a {o[0].size}-byte buffer: a range inside it, at a multiple of 4 bytes");
        }
        var rb = ReadbackObj { size: n, image: false, be: mem.null<u8>() };
        sysReadBufferAsync(s, ref rb, o, offset, n)?;
        Readback { id: ref s[0].readbacks.add(rb) }
    }

    // readbackReady reports whether a readback's bytes have arrived (its
    // frame was committed and the GPU has finished it). It never waits.
    fn readbackReady(view self, Readback rb) : bool unsafe {
        let s = self.p;
        let o = s[0].readbacks.get(rb.id);
        if mem.isNull(o) { return false; }
        sysReadbackReady(s, o)
    }

    // takeReadback returns a readback's bytes and lets it go, waiting for
    // the GPU when they have not arrived yet. Its frame must have been
    // committed.
    fn takeReadback(view self, Readback rb) : List<u8> ! GfxError unsafe {
        let s = self.p;
        let o = s[0].readbacks.get(rb.id);
        if mem.isNull(o) { return GfxError.Invalid("takeReadback: a readback already taken or destroyed"); }
        let out = sysReadbackTake(s, o);
        self.destroyReadback(rb);
        out
    }

    // destroyReadback lets a readback go without reading it.
    fn destroyReadback(view self, Readback rb) unsafe {
        let s = self.p;
        let o = s[0].readbacks.get(rb.id);
        if mem.isNull(o) { return; }
        sysDropReadback(s, o);
        ref s[0].readbacks.remove(rb.id);
    }

    // occlusionQuery makes an occlusion query: enc.beginQuery(q) and
    // endQuery() count the samples of the draws between them that pass the
    // depth and stencil tests, and queryResult(q) gives the count once the
    // GPU has finished the frame (bgfx's createOcclusionQuery and
    // getResult). Vulkan's precise occlusion queries where the device has
    // them (else any nonzero count of a visible draw), Direct3D's
    // OCCLUSION queries, Metal's counting visibility results.
    fn occlusionQuery(view self) : Query ! GfxError unsafe {
        let s = self.p;
        sysQueryInit(s)?;
        Query { id: ref s[0].queries.add(QueryObj {}) }
    }

    // queryResult is the samples query q counted in the latest frame the
    // GPU has finished that began it, summed over that frame's begins, or
    // null until there is one (a frame or two after commit). It never
    // waits; poll it each frame, as bgfx's getResult.
    fn queryResult(view self, Query q) : i64? unsafe {
        let s = self.p;
        if mem.isNull(s[0].queries.get(q.id)) { return null; }
        sysQueryPoll(s);
        let o = s[0].queries.get(q.id);
        if o[0].result < 0 { return null; }
        o[0].result
    }

    // destroyQuery lets a query go; its begins still in flight are not
    // counted.
    fn destroyQuery(view self, Query q) unsafe {
        let s = self.p;
        if mem.isNull(s[0].queries.get(q.id)) { return; }
        ref s[0].queries.remove(q.id);
    }

    // destroy* free an object once the frames in flight are done with it.
    // An imported buffer (importBuffer) is freed before destroyBuffer
    // returns, waiting for the GPU, so its memory may be unmapped then;
    // destroyed between a pass into the window and commit(), it is freed
    // once that frame has finished on the GPU instead.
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
        if fs.id != 0 { self.destroyShader(fs); }
    }

    fn destroyBindings(view self, Bindings x) unsafe {
        let s = self.p;
        let o = s[0].bindings.get(x.id);
        if mem.isNull(o) { return; }
        sysDropBindings(s, o);
        ref s[0].bindings.remove(x.id);
    }

    // ------------------------------------------------------------ passes

    // beginPass starts a pass: into the window, or into d.color (or
    // d.colors), or into d.depth alone. For the window it returns false
    // when there is nothing to draw into this frame (a minimized window):
    // skip to commit().
    fn beginPass(view self, PassDesc d = PassDesc {}) : bool unsafe {
        let s = self.p;
        if s[0].inPass { panic("gfx: beginPass while a pass is open"); }
        var [8]Image colors;
        var [8]PixelFormat formats;
        formats[0] = s[0].swapFormat;
        var rec = PassRec {
            desc: d, compute: false, firstEnc: s[0].usedEncs, encCount: 0, width: s[0].width, height: s[0].height,
            colorFormat: s[0].swapFormat, depthFormat: s[0].depth ? PixelFormat.Depth32F : PixelFormat.None,
            ncolors: 1, colors: colors, colorFormats: formats, samples: s[0].samples, sorted: 0, sortedCount: 0,
        };
        if d.colors.len() > 0 && d.color.id != 0 { panic("gfx: a pass sets PassDesc.color or colors, not both"); }
        if d.colors.len() > MAX_COLOR_TARGETS { panic("gfx: a pass has at most {MAX_COLOR_TARGETS} color targets, not {d.colors.len()}"); }
        let ntargets = d.colors.len() > 0 ? d.colors.len() : d.color.id != 0 ? 1 : 0;
        if ntargets > 0 {
            for k in 0..ntargets {
                let img = d.colors.len() > 0 ? d.colors[k] : d.color;
                let c = s[0].images.get(img.id);
                if mem.isNull(c) { panic("gfx: beginPass into a destroyed image"); }
                if !c[0].renderTarget || isDepth(c[0].format) { panic("gfx: a pass's color image must be a color render target"); }
                if k == 0 {
                    rec.width = c[0].width;
                    rec.height = c[0].height;
                    rec.samples = c[0].samples;
                } else {
                    if c[0].width != rec.width || c[0].height != rec.height { panic("gfx: color target {k} is {c[0].width}x{c[0].height}, target 0 {rec.width}x{rec.height}"); }
                    if c[0].samples != rec.samples { panic("gfx: color target {k} has {c[0].samples} samples, target 0 {rec.samples}"); }
                }
                checkLayer(c, d, "color target {k}");
                rec.colors[k] = img;
                rec.colorFormats[k] = c[0].format;
            }
            rec.ncolors = ntargets;
            rec.colorFormat = rec.colorFormats[0];
            rec.depthFormat = PixelFormat.None;
            if ntargets > 1 && d.resolve.id != 0 { panic("gfx: a pass with several color targets resolves none (PassDesc.resolve is for one)"); }
        } else if d.depth.id != 0 {
            // depth-only: the depth image is the whole target
            let z = s[0].images.get(d.depth.id);
            if mem.isNull(z) { panic("gfx: beginPass into a destroyed image"); }
            rec.width = z[0].width;
            rec.height = z[0].height;
            rec.colorFormat = PixelFormat.None;
            rec.depthFormat = PixelFormat.None;
            rec.ncolors = 0;
            rec.samples = z[0].samples;
            if d.resolve.id != 0 { panic("gfx: a depth-only pass resolves nothing; PassDesc.resolve needs a color target"); }
        } else {
            if d.layer != 0 { panic("gfx: a pass into the window has no layers; PassDesc.layer is {d.layer}"); }
            if s[0].headless { panic("gfx: a headless device draws into images: set PassDesc.color or depth"); }
            if s[0].width <= 0 || s[0].height <= 0 { return false; }
            if d.resolve.id != 0 { panic("gfx: a pass into the window resolves into the window; PassDesc.resolve is for image targets"); }
        }
        if d.depth.id != 0 {
            let z = s[0].images.get(d.depth.id);
            if mem.isNull(z) || !z[0].renderTarget || !isDepth(z[0].format) { panic("gfx: a pass's depth image must be a depth render target"); }
            if z[0].width != rec.width || z[0].height != rec.height { panic("gfx: the depth image's size differs from the color target's"); }
            if z[0].samples != rec.samples { panic("gfx: the depth image has {z[0].samples} samples, the color target {rec.samples}"); }
            checkLayer(z, d, "the depth image");
            rec.depthFormat = z[0].format;
        }
        if d.resolve.id != 0 {
            let r = s[0].images.get(d.resolve.id);
            if mem.isNull(r) || !r[0].renderTarget || r[0].samples != 1 { panic("gfx: a pass resolves into a single-sample color render target"); }
            if r[0].kind != ImageKind.D2 { panic("gfx: a pass resolves into a D2 image, not a {r[0].kind} one"); }
            if rec.samples == 1 { panic("gfx: PassDesc.resolve needs a multisampled color target"); }
            if r[0].width != rec.width || r[0].height != rec.height || r[0].format != rec.colorFormat {
                panic("gfx: the resolve image ({r[0].width}x{r[0].height} {r[0].format}) differs from the color target ({rec.width}x{rec.height} {rec.colorFormat})");
            }
        }
        if !sysBegin(s, ref rec) { return false; }
        ref s[0].passes.push(rec);
        s[0].inPass = true;
        s[0].stats.passes += 1;
        true
    }

    // beginCompute starts a compute pass: encoders record dispatches of
    // compute pipelines into it. What a compute pass writes is visible to
    // the passes after it, and to readBuffer once committed.
    fn beginCompute(view self, str label = "") unsafe {
        let s = self.p;
        if s[0].inPass { panic("gfx: beginCompute while a pass is open"); }
        var [8]Image colors;
        var [8]PixelFormat formats;
        var rec = PassRec {
            desc: PassDesc { label: label }, compute: true, firstEnc: s[0].usedEncs, encCount: 0, width: 0, height: 0,
            colorFormat: PixelFormat.None, depthFormat: PixelFormat.None, ncolors: 0, colors: colors, colorFormats: formats,
            samples: 1, sorted: 0, sortedCount: 0,
        };
        if !sysBegin(s, ref rec) { panic("gfx: beginCompute failed"); }
        ref s[0].passes.push(rec);
        s[0].inPass = true;
        s[0].stats.passes += 1;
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
            if rec[0].compute { s[0].stats.dispatches += e[0].draws; } else { s[0].stats.draws += e[0].draws; }
            s[0].stats.uniformBytes += e[0].uniformBytes;
        }
        s[0].stats.encoders += rec[0].encCount;
        if rec[0].desc.sort && !rec[0].compute && rec[0].encCount > 0 { sortPass(s, rec); }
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
        s[0].sorter.used = 0;
        s[0].inFrame = false;
        s[0].last = s[0].stats;
        s[0].last.gpuMs = s[0].gpuMs;
        s[0].last.gpuPasses = s[0].gpuPasses;
        s[0].stats = noStats();
        s[0].frame += 1;
    }

    // close waits for the GPU and frees everything the device made.
    fn close(view self) unsafe {
        let s = self.p;
        for i in 0..s[0].readbacks.used {
            let id = s[0].readbacks.idAt(i);
            if id != 0 { sysDropReadback(s, s[0].readbacks.get(id)); }
        }
        sysClose(s);
        freeState(s);
    }
}

// targetLayer is the layer of image o a pass draws into: PassDesc.layer
// for a Cube or D2Array image, 0 for a D2 one.
fn targetLayer(*ImageObj o, view PassDesc d) : int unsafe { o[0].kind == ImageKind.D2 ? 0 : d.layer }

// checkLayer panics unless the pass's layer is one of o's.
fn checkLayer(*ImageObj o, view PassDesc d, str what) unsafe {
    if o[0].kind != ImageKind.D2 && (d.layer < 0 || d.layer >= o[0].layers) {
        panic("gfx: {what} has layers 0 to {o[0].layers - 1}; PassDesc.layer is {d.layer}");
    }
}

// boundImage returns the image a stage's texture binding x reads from
// the bindings, or panics when there is none or it is not the kind the
// stage reads (a TextureCube reads a Cube image, a Texture2DArray a
// D2Array one, the others a D2 one).
fn boundImage(*DevState s, *BindingsObj bo, view ShaderCode code, ShaderBinding x) : *ImageObj unsafe {
    let k = int(x.slot);
    if mem.isNull(bo) || k >= bo[0].nimages { panic("gfx: {code.name} reads texture {k}, and the bindings have no image {k}"); }
    let io = s[0].images.get(bo[0].images[k].id);
    if mem.isNull(io) { panic("gfx: bindings use a destroyed image"); }
    let want = match x.textureKind() {
        Cube => ImageKind.Cube,
        Array => ImageKind.D2Array,
        _ => ImageKind.D2,
    };
    if io[0].kind != want { panic("gfx: {code.name} reads texture {k} as a {x.textureKind()} texture, and image {k} is a {io[0].kind} image"); }
    io
}

// queryBegin checks the OP_BEGIN_QUERY at w in a stream (of a render
// pass, with no query counting) and numbers it among the frame's begins
// in qu; the backend begins its query of that number. active is the
// stream's counting query.
fn queryBegin(*DevState s, *u32 w, ref u32 active, bool compute, *QueryUses qu) : int unsafe {
    if compute { panic("gfx: beginQuery in a compute pass"); }
    if active != 0 { panic("gfx: beginQuery while another query counts; endQuery first"); }
    if mem.isNull(s[0].queries.get(w[1])) { panic("gfx: beginQuery of a destroyed query"); }
    while !core.atomicCas(mem.addr(qu[0].lock), 0, 1) {}
    if mem.isNull(qu[0].uses) { qu[0].uses = mem.alloc<QueryUse>(MAX_QUERY_BEGINS); }
    let k = qu[0].n;
    if k < MAX_QUERY_BEGINS {
        qu[0].uses[k] = QueryUse { id: w[1], frame: s[0].frame };
        qu[0].n = k + 1;
    }
    core.atomicStore(mem.addr(qu[0].lock), 0);
    if k >= MAX_QUERY_BEGINS { panic("gfx: more than {MAX_QUERY_BEGINS} beginQuery calls in a frame"); }
    active = w[1];
    k
}

// queryEnd checks an OP_END_QUERY: a query counts.
fn queryEnd(ref u32 active) {
    if active == 0 { panic("gfx: endQuery with no query begun"); }
    active = 0;
}

// queryStreamEnd checks that a stream ends with no query counting.
fn queryStreamEnd(u32 active) {
    if active != 0 { panic("gfx: a query begun in an encoder is not ended in it (endQuery)"); }
}

// queryHarvest adds the samples a backend read for each of a frame's
// query begins (samples[k] for begin k) to their queries' results, and
// empties qu for the frame that reuses it.
fn queryHarvest(*DevState s, *QueryUses qu, *i64 samples) unsafe {
    for k in 0..qu[0].n {
        let u = qu[0].uses[k];
        let o = s[0].queries.get(u.id);
        if mem.isNull(o) || u.frame < o[0].frame { continue; }
        if u.frame > o[0].frame {
            o[0].frame = u.frame;
            o[0].result = 0;
        }
        o[0].result += samples[k];
    }
    qu[0].n = 0;
}

// queryFree frees a QueryUses' room.
fn queryFree(*QueryUses qu) unsafe {
    if !mem.isNull(qu[0].uses) { mem.free(qu[0].uses); }
    qu[0].uses = mem.null<QueryUse>();
    qu[0].n = 0;
}

// boundStorageImage returns the image a compute stage's storage image
// binding x reads and writes, or panics when there is none or it was not
// made for it: a storage image (ImageDesc.storage) of a format of the
// binding's texel.
fn boundStorageImage(*DevState s, *BindingsObj bo, view ShaderCode code, ShaderBinding x) : *ImageObj unsafe {
    let k = int(x.slot);
    if mem.isNull(bo) || k >= bo[0].nimages { panic("gfx: {code.name} writes storage image {k}, and the bindings have no image {k}"); }
    let io = s[0].images.get(bo[0].images[k].id);
    if mem.isNull(io) { panic("gfx: bindings use a destroyed image"); }
    if !io[0].storage { panic("gfx: {code.name} writes image {k}, which was not made with ImageDesc.storage"); }
    let want = storageTexel(io[0].format);
    if want == null || want != x.texel() {
        let t = match x.texel() { Vec4 => "vec4", F32 => "f32", U32 => "u32" };
        panic("gfx: {code.name} writes image {k} as a StorageImage2D<{t}>, and it is a {io[0].format} image");
    }
    io
}

// regionOf is region of image o with its width and height filled in, or
// why it is not one of o's.
fn regionOf(*ImageObj o, ImageRegion region) : ImageRegion ! GfxError unsafe {
    var r = region;
    if r.level < 0 || r.level >= o[0].mipLevels { return GfxError.Invalid("level {r.level} of an image with {o[0].mipLevels}"); }
    if r.layer < 0 || r.layer >= o[0].layers { return GfxError.Invalid("layer {r.layer} of an image with {o[0].layers}"); }
    let w = mipSize(o[0].width, r.level);
    let h = mipSize(o[0].height, r.level);
    if r.width == 0 { r.width = w - r.x; }
    if r.height == 0 { r.height = h - r.y; }
    if r.x < 0 || r.y < 0 || r.width <= 0 || r.height <= 0 || r.x + r.width > w || r.y + r.height > h {
        return GfxError.Invalid("{r.width}x{r.height} at ({r.x}, {r.y}) is not inside level {r.level} ({w}x{h})");
    }
    if isCompressed(o[0].format) {
        let edges = (r.x + r.width == w || r.width % 4 == 0) && (r.y + r.height == h || r.height % 4 == 0);
        if r.x % 4 != 0 || r.y % 4 != 0 || !edges { return GfxError.Invalid("a {o[0].format} region is whole 4x4 blocks, not {r.width}x{r.height} at ({r.x}, {r.y})"); }
    }
    r
}

// coversLevel reports whether region r (made by regionOf) is its whole
// level of image o.
fn coversLevel(*ImageObj o, ImageRegion r) : bool unsafe {
    r.x == 0 && r.y == 0 && r.width == mipSize(o[0].width, r.level) && r.height == mipSize(o[0].height, r.level)
}

// applyLayout lays a vertex stage's attributes and buffers out as l
// says, or says why it cannot.
fn applyLayout(ref ShaderCode vs, view VertexLayout l) : void ! GfxError {
    let nb = l.buffers.len();
    if nb > 8 { return GfxError.Invalid("a vertex layout has at most 8 buffers, not {nb}"); }
    for i in 0..nb {
        let st = l.buffers[i].stride;
        if st < 0 || st % 4 != 0 { return GfxError.Invalid("vertex buffer {i}'s stride is {st}; strides are multiples of 4 bytes"); }
    }
    for k in 0..int(vs.attrCount) {
        let want = vs.attrs[k];
        var found = false;
        for a in l.attrs {
            if a.location != int(want.location) { continue; }
            found = true;
            let size = a.format.size();
            if size == 0 { return GfxError.Invalid("vertex attribute {a.location} has no format"); }
            if a.buffer < 0 || a.buffer >= nb { return GfxError.Invalid("vertex attribute {a.location} reads buffer {a.buffer}; the layout has {nb}"); }
            let st = l.buffers[a.buffer].stride;
            let align = size < 4 ? size : 4;
            if a.offset < 0 || a.offset % align != 0 || (st != 0 && a.offset + size > st) {
                return GfxError.Invalid("vertex attribute {a.location} ({a.format}, {size} bytes) at offset {a.offset} does not fit buffer {a.buffer}'s {st}-byte elements at a multiple of {align}");
            }
            if a.format.kind() != want.format.kind() {
                return GfxError.Invalid("vertex attribute {a.location}: {vs.name} reads it as {want.format}, which {a.format} cannot give (floats, signed or unsigned integers)");
            }
            vs.attrs[k].buffer = i32(a.buffer);
            vs.attrs[k].offset = i32(a.offset);
            vs.attrs[k].format = a.format;
        }
        if !found { return GfxError.Invalid("the vertex layout has no attribute {want.location}, which {vs.name} reads"); }
    }
    var [8]ShaderVertexBuffer bufs;
    for i in 0..nb { bufs[i] = ShaderVertexBuffer { stride: i32(l.buffers[i].stride), instance: l.buffers[i].instance }; }
    vs.buffers = bufs;
    vs.bufferCount = i32(nb);
}

// depthLoad is what a pass does with its depth target first.
fn depthLoad(view PassDesc d) : LoadAction { d.depthAction ?? d.action }

// depthOnly reports whether a pass draws into a depth image alone.
fn depthOnly(view PassDesc d) : bool { d.color.id == 0 && d.colors.len() == 0 && d.depth.id != 0 }

// hasDepthBias reports whether a pipeline biases its depth.
fn hasDepthBias(view PipelineDesc d) : bool { d.depthBias != 0.0 || d.depthBiasSlope != 0.0 }

// passClear is the clear color of a pass's color target k.
fn passClear(view PassDesc d, int k) : Color { k < d.clears.len() ? d.clears[k] : d.clear }

// pipelineFits returns why a render pipeline cannot draw in a pass, or "".
fn pipelineFits(*PipelineObj po, *PassRec rec) : str unsafe {
    var same = po[0].ntargets == rec[0].ncolors && po[0].desc.depthFormat == rec[0].depthFormat;
    if same {
        for k in 0..rec[0].ncolors {
            if po[0].targets[k].format != rec[0].colorFormats[k] { same = false; }
        }
    }
    if !same {
        var pf = StrBuf.new();
        for k in 0..po[0].ntargets { ref pf.write("{po[0].targets[k].format} "); }
        var rf = StrBuf.new();
        for k in 0..rec[0].ncolors { ref rf.write("{rec[0].colorFormats[k]} "); }
        return "the pipeline draws {pf.str()}/{po[0].desc.depthFormat}; the pass has {rf.str()}/{rec[0].depthFormat}";
    }
    if po[0].desc.samples != rec[0].samples { return "the pipeline draws with {po[0].desc.samples} samples; the pass has {rec[0].samples}"; }
    ""
}

// passEncoder returns encoder i of the frame (for the backends).
fn passEncoder(*DevState s, int i) : *EncState unsafe { s[0].encs[i] }

// passStreams is the number of command streams a backend translates for
// a pass, and passStream(s, rec, k) the k-th, in order: the pass's
// encoders, or for a sorted pass the streams sortPass made from them.
fn passStreams(*PassRec rec) : int unsafe { rec[0].sortedCount > 0 ? rec[0].sortedCount : rec[0].encCount }

fn passStream(*DevState s, *PassRec rec, int k) : *EncState unsafe {
    if rec[0].sortedCount > 0 { return s[0].sorter.streams[rec[0].sorted + k]; }
    s[0].encs[rec[0].firstEnc + k]
}

// passUniformBytes is the ring room a pass's uniform blocks take.
fn passUniformBytes(*DevState s, *PassRec rec) : int unsafe {
    var need = 0;
    for k in 0..passStreams(rec) { need += passStream(s, rec, k)[0].uniformBytes; }
    need
}

// passDraws counts a pass's draws (or dispatches).
fn passDraws(*DevState s, *PassRec rec) : int unsafe {
    var n = 0;
    for k in 0..passStreams(rec) { n += passStream(s, rec, k)[0].draws; }
    n
}

// newPipelineObj is a pipeline with no bindings worked out yet.
fn newPipelineObj(PipelineDesc desc, Shader vs, Shader fs, bool compute) : PipelineObj {
    var [16]UniformUse noUniforms;
    var [16]StorageUse noStorage;
    var [8]TargetState targets;
    var ntargets = 0;
    if !compute && desc.colorTargets.len() > 0 {
        for t in desc.colorTargets {
            let st = t.blendState ?? t.blend.state();
            targets[ntargets] = TargetState { format: t.format, blend: !st.replaces(), state: st, writeMask: t.writeMask & WRITE_ALL };
            ntargets += 1;
        }
    } else if !compute && desc.colorFormat != PixelFormat.None {
        let st = desc.blendState ?? desc.blend.state();
        targets[0] = TargetState { format: desc.colorFormat, blend: !st.replaces(), state: st, writeMask: desc.writeMask & WRITE_ALL };
        ntargets = 1;
    }
    PipelineObj {
        desc: desc, vs: vs, fs: fs, compute: compute, ownShaders: false, ntargets: ntargets, targets: targets, nuniforms: 0, uniforms: noUniforms,
        nimages: 0, nsamplers: 0, nbuffers: compute ? 0 : int(desc.vertex.bufferCount),
        nstorage: 0, storage: noStorage, nstorageSlots: 0, be: mem.null<u8>(),
    }
}

// bindingUses fills in what a pipeline's stages bind: uniform blocks,
// image and sampler slots, and storage buffers.
fn bindingUses(ref PipelineObj o) : void ! GfxError {
    for stage in 0..o.stageCount() {
        let code = o.stageCode(stage);
        var nstore = 0;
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
                StorageImage => {
                    if !o.compute { return GfxError.Invalid("{code.name}: storage images (StorageImage2D<T>) are written by @compute stages"); }
                    if int(b.slot) + 1 > o.nimages { o.nimages = int(b.slot) + 1; }
                },
                Sampler => { if int(b.slot) + 1 > o.nsamplers { o.nsamplers = int(b.slot) + 1; } },
                Storage => {
                    if !o.compute { return GfxError.Invalid("{code.name}: vertex and fragment stages read storage buffers (Slice<T>); writing them (MutSlice<T>) takes a @compute stage"); }
                    if o.nstorage == 16 { return GfxError.Invalid("pipeline: more than 16 storage buffers"); }
                    o.storage[o.nstorage] = StorageUse {
                        stage: stage, index: nstore, write: true, stride: int(b.size), set: int(b.set), binding: int(b.binding), metal: int(b.metal), hlsl: int(b.hlsl),
                    };
                    o.nstorage += 1;
                    nstore += 1;
                },
                StorageReadOnly => {
                    if o.nstorage == 16 { return GfxError.Invalid("pipeline: more than 16 storage buffers"); }
                    o.storage[o.nstorage] = StorageUse {
                        stage: stage, index: nstore, write: false, stride: int(b.size), set: int(b.set), binding: int(b.binding), metal: int(b.metal), hlsl: int(b.hlsl),
                    };
                    o.nstorage += 1;
                    nstore += 1;
                },
            }
        }
        if nstore > o.nstorageSlots { o.nstorageSlots = nstore; }
    }
}

// storageBuffer returns storage buffer index of the bindings, which the
// stage `who` reads (and writes when write is set), or panics.
fn storageBuffer(*DevState s, *BindingsObj bo, int index, bool write, str who) : *BufferObj unsafe {
    if mem.isNull(bo) || index >= bo[0].nstorage { panic("gfx: {who} reads storage buffer {index}, and the bindings have no storage buffer {index}"); }
    let b = s[0].buffers.get(bo[0].storage[index].id);
    if mem.isNull(b) { panic("gfx: bindings use a destroyed storage buffer"); }
    if write && b[0].dynamic { panic("gfx: {who} writes storage buffer {index}, which is dynamic (read-only to shaders)"); }
    if write && !b[0].writable { panic("gfx: {who} writes storage buffer {index}, imported without ImportDesc.writable (read-only to shaders)"); }
    b
}

// noBindings is the bindings a replay starts from: none, until
// setBindings (or setVertexBuffer) gives some.
fn noBindings() : BindingsObj unsafe {
    var [8]Buffer vbs;
    var [8]int vofs;
    var [16]Image imgs;
    var [16]Sampler smps;
    var [16]Buffer sbs;
    var [16]int sofs;
    var [16]int ssizes;
    BindingsObj {
        nvertex: 0, vertex: vbs, vertexOffsets: vofs, index: Buffer {}, indexOffset: 0, nimages: 0, images: imgs, nsamplers: 0, samplers: smps,
        nstorage: 0, storage: sbs, storageOffsets: sofs, storageSizes: ssizes, be: mem.null<u8>(),
    }
}

// overrideVertex applies the OP_VERTEX_BUFFER at w to bx, a replay's copy
// of its bindings.
fn overrideVertex(*DevState s, ref BindingsObj bx, *u32 w) unsafe {
    let slot = int(w[0] >> 8);
    let b = s[0].buffers.get(w[1]);
    if mem.isNull(b) { panic("gfx: setVertexBuffer of a destroyed buffer"); }
    if b[0].usage != BufferUsage.Vertex { panic("gfx: setVertexBuffer of a {b[0].usage} buffer"); }
    if slot > bx.nvertex { panic("gfx: setVertexBuffer slot {slot} with no buffer in slot {bx.nvertex}"); }
    bx.vertex[slot] = Buffer { id: w[1] };
    bx.vertexOffsets[slot] = int(w[2]);
    if slot == bx.nvertex { bx.nvertex = slot + 1; }
}

// overrideIndex applies the OP_INDEX_BUFFER at w to bx.
fn overrideIndex(*DevState s, ref BindingsObj bx, *u32 w) unsafe {
    let b = s[0].buffers.get(w[1]);
    if mem.isNull(b) { panic("gfx: setIndexBuffer of a destroyed buffer"); }
    if b[0].usage != BufferUsage.Index { panic("gfx: setIndexBuffer of a {b[0].usage} buffer"); }
    bx.index = Buffer { id: w[1] };
    bx.indexOffset = int(w[2]);
}

// argsBuffer is the buffer an OP_DRAW_INDIRECT or OP_DISPATCH_INDIRECT at
// w reads, checked: made with BufferDesc.indirect, and holding the
// arguments.
fn argsBuffer(*DevState s, *u32 w) : *BufferObj unsafe {
    let op = int(w[0] & 255);
    let b = s[0].buffers.get(w[1]);
    if mem.isNull(b) { panic("gfx: an indirect draw or dispatch reads a destroyed buffer"); }
    if !b[0].indirect { panic("gfx: an indirect draw or dispatch reads a buffer not made with BufferDesc.indirect"); }
    let offset = int(w[2]);
    var end = offset + 12;
    if op == OP_DRAW_INDIRECT {
        let count = int(w[3]);
        let size = (w[0] & 256) != 0 ? 20 : 16;
        end = count == 0 ? offset : offset + (count - 1) * int(w[4]) + size;
    }
    if end > b[0].size { panic("gfx: indirect arguments up to byte {end} of a {b[0].size}-byte buffer"); }
    b
}

// checkUniforms panics when a uniform block a pipeline reads was given so
// few bytes (sizes, by slot; 0 when not set) that the GPU would read past
// the room they take in the ring (their size rounded up to 256).
fn checkUniforms(*PipelineObj po, *int sizes) unsafe {
    for k in 0..po[0].nuniforms {
        let u = po[0].uniforms[k];
        let got = sizes[u.slot];
        if got > 0 && ((got + 255) & -256) < u.size {
            panic("gfx: uniform block {u.slot} was set with {got} bytes; {po[0].stageCode(u.stage).name} reads {u.size}");
        }
    }
}

// wordColor reads the color an OP_BLEND_CONSTANT at words[i] records.
fn wordColor(*u32 words, int i) : [4]f32 unsafe {
    [core.bitcast<f32>(words[i + 1]), core.bitcast<f32>(words[i + 2]), core.bitcast<f32>(words[i + 3]), core.bitcast<f32>(words[i + 4])]
}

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
        }
        i += opWords(words, i);
    }
    off
}
