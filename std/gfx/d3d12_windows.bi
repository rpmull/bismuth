// The Direct3D 12 backend: d3d12.dll and dxgi.dll loaded at run time,
// COM methods through their vtable slots (`extern com fn` for the ones
// returning structs, which MSVC returns through a pointer after `this`).
//
// A direct queue, a command allocator per frame in flight and one command
// list re-recorded every frame, a fence whose value marks each frame, and
// a flip-model swapchain (FLIP_DISCARD, BGRA8). The first hardware adapter
// that makes a feature level 11.0 device is used, else WARP.
//
// Pipelines get a root signature made from their shaders' bindings: a
// root constant buffer view per uniform block (so a draw's uniforms are a
// GPU address in the uniform ring, with no descriptors), then a descriptor
// table of textures and one of samplers per stage. A bindings object owns
// a run of descriptors in the shader-visible view heap and one in the
// sampler heap, copied at creation from the images' and samplers' own
// descriptors. Immutable buffers and images live in default heaps and are
// filled from a per-frame upload buffer; dynamic buffers are two upload-
// heap copies; objects are released once the frames that used them are
// done, as in vulkan.bi.
//
// Storage buffers are root shader resource and unordered access views (a
// GPU address each, so no descriptors), and texture tables have a range
// per texture, at its register, since read-only storage buffers take t
// registers among the textures. A storage buffer's state is tracked: a
// render pass moves the ones its bindings name to a read state before it
// starts, a compute pass each one as a dispatch binds it, with a UAV
// barrier between dispatches. Mip levels are drawn from the level above
// by mipVs/mipFs (D3D12 has no GenerateMips); MSAA targets are committed
// resources resolved with ResolveSubresource; depth images are
// R32_TYPELESS, sampled as R32_FLOAT. A pass with enough draws over
// several streams is recorded on the parallel for pool, a command list per
// stream, and the frame's lists are executed in order.

const D12_FRAMES = 2;
// DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING
const u32 D12_SWAP_ALLOW_TEARING = 2048;
const D12_BACKBUFFERS = 3;
const D12_VIEWS = 65536;         // shader-visible view descriptors
const D12_SAMPLERS = 2048;       // shader-visible sampler descriptors (the API's limit)
const D12_CPU_VIEWS = 16384;     // images' own views
const D12_CPU_SAMPLERS = 2048;
const D12_RTVS = 1024;
const D12_DSVS = 256;
const D12_MIP_PSOS = 32;         // mip generation pipelines (formats, and layered or not)
const D12_UAV_BASE = 16;         // a bindings' run of views: images[k]'s SRV at k, a storage image's UAV at 16 + k

// resource states
const ST_COMMON = 0;
const ST_VERTEX_CB = 1;
const ST_INDEX = 2;
const ST_RENDER_TARGET = 4;
const ST_DEPTH_WRITE = 16;
const ST_SHADER_READ = 192;      // PIXEL_SHADER_RESOURCE | NON_PIXEL_SHADER_RESOURCE
const ST_UNORDERED = 8;
const ST_INDIRECT = 512;        // INDIRECT_ARGUMENT
const ST_STORAGE_READ = 195;     // VERTEX_AND_CONSTANT | INDEX | both SHADER_RESOURCEs: every way a storage buffer is read
const ST_COPY_DEST = 1024;
const ST_COPY_SOURCE = 2048;
const ST_RESOLVE_DEST = 4096;
const ST_RESOLVE_SOURCE = 8192;
const ST_GENERIC_READ = 2755;
const ST_PRESENT = 0;

struct D12Handle {
    u64 ptr;
}

struct D12QueueDesc {
    u32 kind;
    i32 priority;
    u32 flags;
    u32 nodeMask;
}

struct D12HeapDesc {
    u32 kind;
    u32 count;
    u32 flags;
    u32 nodeMask;
}

struct D12HeapProps {
    u32 kind;
    u32 cpuPage;
    u32 pool;
    u32 creationMask;
    u32 visibleMask;
}

struct D12ResourceDesc {
    u32 dimension;
    u64 alignment;
    u64 width;
    u32 height;
    u16 depthOrArray;
    u16 mips;
    u32 format;
    u32 sampleCount;
    u32 sampleQuality;
    u32 layout;
    u32 flags;
}

struct D12ClearValue {
    u32 format;
    [4]f32 color;      // or depth, then stencil
}

struct D12Barrier {
    u32 kind;
    u32 flags;
    *u8 res;
    u32 sub;
    u32 before;
    u32 after;
}

struct D12CopyLoc {
    *u8 res;
    u32 kind;          // 0 subresource index (in offset), 1 placed footprint
    u64 offset;
    u32 format;
    u32 width;
    u32 height;
    u32 depth;
    u32 rowPitch;
}

struct D12VertexView {
    u64 location;
    u32 size;
    u32 stride;
}

struct D12IndexView {
    u64 location;
    u32 size;
    u32 format;
}

// D3D12_SHADER_RESOURCE_VIEW_DESC: for a buffer, a = first element, b =
// count, c = stride; for a texture, a = most detailed mip | mip count << 32,
// and for a texture array b = first slice, c = slice count.
struct D12SrvDesc {
    u32 format;
    u32 dim;
    u32 mapping;
    u64 a;
    u32 b;
    u32 c;
    u32 d;
    u32 e;
}

// D3D12_RENDER_TARGET_VIEW_DESC and D3D12_DEPTH_STENCIL_VIEW_DESC: a
// format, a dimension, then the union's words (for DSVs, flags first).
struct D12TargetDesc {
    u32 format;
    u32 dim;
    [4]u32 u;
}

// D3D12_COMPUTE_PIPELINE_STATE_DESC
struct D12ComputePsoDesc {
    *u8 rootSig;
    D12Bytecode cs;
    u32 nodeMask;
    D12Bytecode cached;
    u32 flags;
}

// D3D12_STATIC_SAMPLER_DESC
struct D12StaticSampler {
    u32 filter;
    u32 u;
    u32 v;
    u32 w;
    f32 lodBias;
    u32 anisotropy;
    u32 compare;
    u32 border;
    f32 minLod;
    f32 maxLod;
    u32 register;
    u32 space;
    u32 visibility;
}

// D12Seg is a command list with an allocator of its own, for the streams
// of a pass recorded in parallel and the part of the frame after it.
struct D12Seg {
    *u8 alloc;
    *u8 list;
}

const D12_PARALLEL_DRAWS = 1024;

struct D12Range {
    u32 kind;
    u32 count;
    u32 baseRegister;
    u32 space;
    u32 offset;
}

// D3D12_ROOT_PARAMETER: a = a table's range count or a descriptor's
// register, b = a table's ranges
struct D12RootParam {
    u32 kind;
    u64 a;
    u64 b;
    u32 visibility;
}

struct D12RootDesc {
    u32 count;
    *D12RootParam params;
    u32 staticCount;
    *u8 statics;
    u32 flags;
}

struct D12Bytecode {
    *u8 code;
    u64 size;
}

struct D12StreamOutput {
    *u8 decls;
    u32 count;
    *u32 strides;
    u32 nstrides;
    u32 rasterized;
}

struct D12RtBlend {
    i32 enable;
    i32 logicEnable;
    u32 src;
    u32 dst;
    u32 op;
    u32 srcAlpha;
    u32 dstAlpha;
    u32 opAlpha;
    u32 logicOp;
    u8 writeMask;
}

struct D12BlendDesc {
    i32 alphaToCoverage;
    i32 independent;
    [8]D12RtBlend rt;
}

struct D12RasterDesc {
    u32 fill;
    u32 cull;
    i32 frontCcw;
    i32 depthBias;
    f32 depthBiasClamp;
    f32 slopeBias;
    i32 depthClip;
    i32 multisample;
    i32 aaLines;
    u32 forcedSamples;
    u32 conservative;
}

struct D12InputLayout {
    *d3d11.InputElementDesc elems;
    u32 count;
}

struct D12PsoDesc {
    *u8 rootSig;
    D12Bytecode vs;
    D12Bytecode ps;
    D12Bytecode ds;
    D12Bytecode hs;
    D12Bytecode gs;
    D12StreamOutput so;
    D12BlendDesc blend;
    u32 sampleMask;
    D12RasterDesc raster;
    d3d11.DepthStencilDesc depth;
    D12InputLayout input;
    u32 stripCut;
    u32 topologyType;
    u32 numTargets;
    [8]u32 rtvFormats;
    u32 dsvFormat;
    u32 sampleCount;
    u32 sampleQuality;
    u32 nodeMask;
    D12Bytecode cached;
    u32 flags;
}

// a CPU-side descriptor heap: one descriptor at a time
struct D12Slots {
    *u8 heap;
    u64 cpu;
    u32 inc;
    int next;
    int cap;
    List<int> free;
}

const DOOM12_RELEASE = 1;      // a: a COM object
const DOOM12_VIEW = 2;         // a: start, b: count in the shader-visible view heap
const DOOM12_SAMPLER = 3;      // ... in the shader-visible sampler heap
const DOOM12_CPU_VIEW = 4;     // a: a slot in the images' view heap
const DOOM12_CPU_SAMPLER = 5;
const DOOM12_RTV = 6;
const DOOM12_DSV = 7;
const DOOM12_FREE = 8;         // a: a malloc'ed block
const DOOM12_PLACE = 9;        // a: the D12Heap, b: offset << 32 | size

const D12_HEAP_SIZE = 64 << 20;
const D12_PLACED_MAX = 16 << 20;     // larger resources are committed
const D12_UPLOAD_HEAP_SIZE = 16 << 20;   // upload heaps for dynamic buffers
const D12_UPLOAD_PLACED_MAX = 2 << 20;   // larger dynamic buffers are committed

struct D12Doomed {
    int kind;
    u64 a;
    u64 b;
}

// D12Heap is a 64 MB default heap that small resources are placed in, one
// kind each (buffers, textures, render target and depth textures), as
// resource heap tier 1 requires; or a 16 MB upload heap for dynamic
// buffers (kind 3).
struct D12Heap {
    *u8 heap;
    int kind;
    List<u64> free;      // offset << 32 | size, by offset
}

// D12Place is where a placed resource sits, or a committed one (heap null).
struct D12Place {
    *D12Heap heap;
    int offset;
    int size;
}

struct D12Mem {
    *u8 res;
    *u8 map;
    u64 va;
    int size;
    D12Place place;
}

struct D12 {
    *u8 factory;
    *u8 adapter;
    *u8 device;
    *u8 queue;
    *u8 swap;              // IDXGISwapChain3
    u32 swapFlags;         // its flags (ResizeBuffers passes them again)
    [2]*u8 allocators;
    *u8 list;
    bool open;
    *u8 fence;
    u64 fenceValue;
    [2]u64 slotValue;
    *u8 event;
    int slot;
    *u8 viewHeap;          // shader visible
    u64 viewCpu;
    u64 viewGpu;
    u32 viewInc;
    int viewNext;
    *u8 samplerHeap;       // shader visible
    u64 samplerCpu;
    u64 samplerGpu;
    u32 samplerInc;
    int samplerNext;
    List<u64> freeViews;       // count << 32 | start
    List<u64> freeSamplers;
    D12Slots cpuViews;
    D12Slots cpuSamplers;
    D12Slots rtvs;
    D12Slots dsvs;
    [3]*u8 backBuffers;
    [3]int backRtv;
    u32 backIndex;
    bool acquired;
    bool swapUsed;
    *u8 depthRes;
    int depthDsv;
    [2]List<D12Doomed> doomed;
    List<*D12Heap> heaps;
    D12Place depthPlace;
    [2]D12Mem upload;
    [2]int uploadUsed;
    D12Mem ring;
    int ringRegion;
    int ringUsed;
    extern c fn(*D12RootDesc, u32, **u8, **u8) : i32 serializeRoot;
    *u8 mainList;          // list's own command list; list is a segment's while a frame is split
    [2]List<D12Seg> segs;  // per frame in flight
    [2]int segUsed;
    List<*u8> pending;     // the frame's closed lists, to execute in order
    *u8 msaaRes;           // the window's multisampled target, with Options.samples > 1
    int msaaRtv;
    *u8 queryHeap;         // with Options.timing: two timestamps per frame in flight
    D12Mem queryBuf;       // where they are resolved, mapped
    u64 tsFreq;
    [2]bool timed;
    f64 gpuMs;
    *u8 mipRoot;           // mip generation: its root signature, and a pipeline per format
    [32]*u8 mipPsos;
    [32]u32 mipKeys;       // the format of each (DXGI | 65536 when it reads a layer)
    [3]*u8 signatures;     // ExecuteIndirect's: a draw, an indexed draw, a dispatch (made on first use)
    *u8 occHeap;           // occlusion queries: MAX_QUERY_BEGINS per frame in flight, made with the first Query
    D12Mem occBuf;         // where each slot's are resolved, mapped
    [2]QueryUses occ;      // each frame slot's begins, numbered from slot * MAX_QUERY_BEGINS
    *DevState ds;          // the device, for harvesting query results
    u64 adapterKey;        // stable adapter id for the PSO disk cache
}

struct D12Buf {
    [2]D12Mem copies;
    int active;
    u32 state;          // an immutable buffer's state
}

struct D12Img {
    D12Place place;
    *u8 res;
    int srv;          // in cpuViews, or -1 (multisampled)
    int rtv;          // in rtvs, or -1
    int dsv;          // in dsvs, or -1
    u32 format;
    int levels;
    int samples;
    u32 rest;         // its state between passes
    int layers;
    *i32 lviews;      // a layered render target's: an rtv (or dsv) of each layer's level 0
    int uav;          // a storage image's unordered access view, in cpuViews, or -1
    bool unordered;   // a storage image in UNORDERED_ACCESS, as a compute pass's dispatches write it (else in rest)
}

struct D12Pipe {
    *u8 pso;
    *u8 root;
    bool compute;
    u32 topology;
    u32 indexFormat;
    [8]u32 strides;
    int nbuffers;
    [16]int cbParam;      // the root parameter of uniforms[k]
    [16]int stParam;      // the root parameter of storage[k]
    [2]int texParam;      // per stage, or -1
    [2]int smpParam;
}

struct D12Bind {
    int views;            // start in the shader-visible heaps
    int nviews;
    int samplers;
    int nsamplers;
}

type D12CreateDevice = extern c fn(*u8, u32, *Guid, **u8) : i32;
type D12GetDebug = extern c fn(*Guid, **u8) : i32;
type ComCall = extern c fn(*u8);
type ComCallHr = extern c fn(*u8) : i32;
type ComGetU32 = extern c fn(*u8) : u32;
type ComGetU64 = extern c fn(*u8) : u64;
type ComHeapStart = extern com fn(*u8) : D12Handle;
type DevCreateQueue = extern c fn(*u8, *D12QueueDesc, *Guid, **u8) : i32;
type DevCreateAllocator = extern c fn(*u8, u32, *Guid, **u8) : i32;
type DevCreatePso = extern c fn(*u8, *D12PsoDesc, *Guid, **u8) : i32;
type DevCreateList = extern c fn(*u8, u32, u32, *u8, *u8, *Guid, **u8) : i32;
type DevCreateHeap = extern c fn(*u8, *D12HeapDesc, *Guid, **u8) : i32;
type DevIncrement = extern c fn(*u8, u32) : u32;
type DevCreateRoot = extern c fn(*u8, u32, *u8, u64, *Guid, **u8) : i32;
type DevCreateView12 = extern c fn(*u8, *u8, *u8, u64);
type DevCreateUav12 = extern c fn(*u8, *u8, *u8, *u8, u64);
type DevCreateSampler12 = extern c fn(*u8, *d3d11.SamplerDesc, u64);
type DevCopySimple = extern c fn(*u8, u32, u64, u64, u32);
type DevCreateCommitted = extern c fn(*u8, *D12HeapProps, u32, *D12ResourceDesc, u32, *D12ClearValue, *Guid, **u8) : i32;
type DevCreateFence = extern c fn(*u8, u64, u32, *Guid, **u8) : i32;
type QueueExecute = extern c fn(*u8, u32, **u8);
type QueueSignal = extern c fn(*u8, *u8, u64) : i32;
type FenceOnCompletion = extern c fn(*u8, u64, *u8) : i32;
type ResMap = extern c fn(*u8, u32, *u8, **u8) : i32;
type ListReset = extern c fn(*u8, *u8, *u8) : i32;
type ListDraw = extern c fn(*u8, u32, u32, u32, u32);
type ListDrawIndexed = extern c fn(*u8, u32, u32, u32, i32, u32);
type ListCopyBuffer = extern c fn(*u8, *u8, u64, *u8, u64, u64);
type ListCopyTexture = extern c fn(*u8, *D12CopyLoc, u32, u32, u32, *D12CopyLoc, *u8);
type ListSetU32 = extern c fn(*u8, u32);
type ListViewports = extern c fn(*u8, u32, *d3d11.Viewport);
type ListScissors = extern c fn(*u8, u32, *d3d11.Rect);
type ListBlendFactor = extern c fn(*u8, *f32);
type ListSetPtr = extern c fn(*u8, *u8);
type ListBarrier = extern c fn(*u8, u32, *D12Barrier);
type ListSetHeaps = extern c fn(*u8, u32, **u8);
type ListSetTable = extern c fn(*u8, u32, u64);
type ListSetCbv = extern c fn(*u8, u32, u64);
type ListSetIb = extern c fn(*u8, *D12IndexView);
type ListSetVbs = extern c fn(*u8, u32, u32, *D12VertexView);
type ListSetTargets = extern c fn(*u8, u32, *u64, i32, *u64);
type ListClearDsv = extern c fn(*u8, u64, u32, f32, u8, u32, *u8);
type ListClearRtv = extern c fn(*u8, u64, *Color, u32, *u8);
type ListDispatch = extern c fn(*u8, u32, u32, u32);
// ExecuteIndirect: (signature, max count, arguments, offset, count buffer, offset)
type ListExecuteIndirect = extern c fn(*u8, *u8, u32, *u8, u64, *u8, u64);
type DevCreateSignature = extern c fn(*u8, *D12SigDesc, *u8, *Guid, **u8) : i32;

// D3D12_INDIRECT_ARGUMENT_DESC (a kind, then its union's words) and
// D3D12_COMMAND_SIGNATURE_DESC.
struct D12IndirectArg {
    u32 kind;
    u32 a;
    u32 b;
    u32 c;
}

struct D12SigDesc {
    u32 stride;
    u32 count;
    *D12IndirectArg args;
    u32 nodeMask;
}
type ListDiscard = extern c fn(*u8, *u8, *D12DiscardRegion);

// D3D12_DISCARD_REGION
struct D12DiscardRegion {
    u32 nrects;
    *d3d11.Rect rects;
    u32 first;
    u32 count;
}
type ListResolve = extern c fn(*u8, *u8, u32, *u8, u32, u32);
type ListQuery = extern c fn(*u8, *u8, u32, u32);
type ListResolveQuery = extern c fn(*u8, *u8, u32, u32, u32, *u8, u64);
type DevCreateComputePso = extern c fn(*u8, *D12ComputePsoDesc, *Guid, **u8) : i32;
type PsoGetCachedBlob = extern c fn(*u8, **u8) : i32;
type DevCreateQueryHeap = extern c fn(*u8, *u32, *Guid, **u8) : i32;
type DevFeature = extern c fn(*u8, u32, *u8, u32) : i32;
type DevCreateViewDesc12 = extern c fn(*u8, *u8, *u8, u64);
type QueueFreq = extern c fn(*u8, *u64) : i32;

// IIDs
fn iidD12Device() : Guid { guid(0x189819f1, 0x1db6, 0x4b57, 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7) }
fn iidD12Queue() : Guid { guid(0x0ec870a6, 0x5d7e, 0x4c22, 0x8c, 0xfc, 0x5b, 0xaa, 0xe0, 0x76, 0x16, 0xed) }
fn iidD12Allocator() : Guid { guid(0x6102dee4, 0xaf59, 0x4b09, 0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24) }
fn iidD12List() : Guid { guid(0x5b160d0f, 0xac1b, 0x4185, 0x8b, 0xa8, 0xb3, 0xae, 0x42, 0xa5, 0xa4, 0x55) }
fn iidD12Fence() : Guid { guid(0x0a753dcf, 0xc4d8, 0x4b91, 0xad, 0xf6, 0xbe, 0x5a, 0x60, 0xd9, 0x5a, 0x76) }
fn iidD12Resource() : Guid { guid(0x696442be, 0xa72e, 0x4059, 0xbc, 0x79, 0x5b, 0x5c, 0x98, 0x04, 0x0f, 0xad) }
fn iidD12Heap() : Guid { guid(0x8efb471d, 0x616c, 0x4f49, 0x90, 0xf7, 0x12, 0x7b, 0xb7, 0x63, 0xfa, 0x51) }
fn iidD12Root() : Guid { guid(0xc54a6b66, 0x72df, 0x4ee8, 0x8b, 0xe5, 0xa9, 0x46, 0xa1, 0x42, 0x92, 0x14) }
fn iidD12Pso() : Guid { guid(0x765a30f3, 0xf624, 0x4c6f, 0xa8, 0x28, 0xac, 0xe9, 0x48, 0x62, 0x24, 0x45) }
fn iidD12Debug() : Guid { guid(0x344488b7, 0x6846, 0x474b, 0xb9, 0x89, 0xf0, 0x27, 0x44, 0x82, 0x45, 0xe0) }
fn iidD12Signature() : Guid { guid(0xc36a797c, 0xec80, 0x4f0a, 0x89, 0x85, 0xa7, 0xb2, 0x47, 0x50, 0x82, 0xd1) }
fn iidD12QueryHeap() : Guid { guid(0x0d9658ae, 0xed45, 0x469e, 0xa6, 0x1d, 0x97, 0x0e, 0xc5, 0x83, 0xca, 0xb4) }

fn d12State(*DevState s) : *D12 unsafe { mem.cast<D12>(s[0].be) }

// ---------------------------------------------------------------- open

fn d12Open(*DevState s, window.Native n) : void ! GfxError unsafe {
    if !s[0].headless && n.kind != window.NATIVE_WIN32 { return GfxError.Unavailable("D3D12 needs a Win32 window"); }
    let d = mem.cast<D12>(calloc(1, sizeof(D12)));
    mem.write(mem.addr(d[0].freeViews), 0, List<u64>());
    mem.write(mem.addr(d[0].freeSamplers), 0, List<u64>());
    mem.write(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), 0, List<D12Doomed>());
    mem.write(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), 1, List<D12Doomed>());
    mem.write(mem.addr(d[0].cpuViews.free), 0, List<int>());
    mem.write(mem.addr(d[0].cpuSamplers.free), 0, List<int>());
    mem.write(mem.addr(d[0].rtvs.free), 0, List<int>());
    mem.write(mem.addr(d[0].dsvs.free), 0, List<int>());
    mem.write(mem.addr(d[0].heaps), 0, List<*D12Heap>());
    mem.write(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), 0, List<D12Seg>());
    mem.write(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), 1, List<D12Seg>());
    mem.write(mem.addr(d[0].pending), 0, List<*u8>());
    d[0].ds = s;
    s[0].be = mem.cast<u8>(d);
    match d12OpenIn(s, d, n) {
        Ok => {},
        Err(e) => {
            d12Destroy(s, d);
            s[0].be = mem.null<u8>();
            return e;
        },
    }
}

fn d12OpenIn(*DevState s, *D12 d, window.Native n) : void ! GfxError unsafe {
    let none = mem.null<u8>();
    let d3d = dl.open("d3d12.dll");
    if d3d == null { return GfxError.Unavailable("d3d12.dll is not there"); }
    let dxgiLib = dl.open("dxgi.dll");
    if dxgiLib == null { return GfxError.Unavailable("dxgi.dll is not there"); }
    let createp = d3d.sym("D3D12CreateDevice");
    let serp = d3d.sym("D3D12SerializeRootSignature");
    let factp = dxgiLib.sym("CreateDXGIFactory2");
    if mem.isNull(createp) || mem.isNull(serp) { return GfxError.Unavailable("d3d12.dll lacks D3D12CreateDevice or D3D12SerializeRootSignature"); }
    if mem.isNull(factp) { return GfxError.Unavailable("dxgi.dll has no CreateDXGIFactory2 (Windows 8.1 and later)"); }
    d[0].serializeRoot = core.bitcast<extern c fn(*D12RootDesc, u32, **u8, **u8) : i32>(serp);
    if s[0].debug {
        let dbgp = d3d.sym("D3D12GetDebugInterface");
        var dbg = none;
        var iid = iidD12Debug();
        if !mem.isNull(dbgp) && core.bitcast<D12GetDebug>(dbgp)(mem.addr(iid), mem.addr(dbg)) >= 0 {
            let ComCall enable = com(dbg, 3);
            enable(dbg);
            release(dbg);
        } else {
            eprint("gfx: no D3D12 debug layer (Graphics Tools); going on without it");
        }
    }
    var fiid = dxgi.IID_IDXGIFACTORY4;
    let h0 = core.bitcast<dxgi.CreateFactory2Fn>(factp)(u32(s[0].debug ? dxgi.CREATE_FACTORY_DEBUG : 0), mem.addr(fiid), mem.addr(d[0].factory));
    if h0 < 0 { return GfxError.Unavailable("CreateDXGIFactory2 failed ({hr(h0)})"); }

    // the first hardware adapter that makes a device, else WARP
    let create = core.bitcast<D12CreateDevice>(createp);
    var diid = iidD12Device();
    // zeroed past the struct, so a Description of all 128 WCHARs still ends
    let desc = mem.cast<dxgi.AdapterDesc1>(calloc(1, 512));
    defer free(mem.cast<u8>(desc));
    var i = 0;
    while i < 16 {
        var ad = none;
        let dxgi.EnumFn enumAd = com(d[0].factory, dxgi.IDXGIFACTORY1_ENUMADAPTERS1);
        if enumAd(d[0].factory, u32.wrap(i), mem.addr(ad)) < 0 { break; }
        let dxgi.AdapterGetDesc1Fn gd = com(ad, dxgi.IDXGIADAPTER1_GETDESC1);
        gd(ad, desc);
        let flags = desc[0].flags;
        if (flags & u32(dxgi.ADAPTER_FLAG_SOFTWARE)) == 0 && create(ad, u32(d3d11.FEATURE_LEVEL_11_0), mem.addr(diid), mem.addr(d[0].device)) >= 0 {
            d[0].adapter = ad;
            d[0].adapterKey = d12AdapterKey(desc[0].vendorId, desc[0].deviceId, desc[0].subSysId, desc[0].revision);
            s[0].adapter = wideStr(mem.cast<u16>(desc), "Direct3D 12 device");
            break;
        }
        release(ad);
        i += 1;
    }
    if mem.isNull(d[0].device) {
        var aiid = dxgi.IID_IDXGIADAPTER;
        var ad = none;
        let dxgi.EnumWarpAdapterFn warp = com(d[0].factory, dxgi.IDXGIFACTORY4_ENUMWARPADAPTER);
        if warp(d[0].factory, mem.addr(aiid), mem.addr(ad)) < 0 { return GfxError.Unavailable("no Direct3D 12 adapter, and no WARP"); }
        let h = create(ad, u32(d3d11.FEATURE_LEVEL_11_0), mem.addr(diid), mem.addr(d[0].device));
        if h < 0 {
            release(ad);
            return GfxError.Unavailable("D3D12CreateDevice failed on every adapter and WARP ({hr(h)})");
        }
        d[0].adapter = ad;
        d[0].adapterKey = d12AdapterKey(0x1414, 0x8c, 0, 0);
        s[0].adapter = "Microsoft Basic Render Driver (WARP)";
    }
    let dev = d[0].device;

    var qd = D12QueueDesc { kind: 0, priority: 0, flags: 0, nodeMask: 0 };
    var qiid = iidD12Queue();
    let DevCreateQueue cq = com(dev, 8);
    let h1 = cq(dev, mem.addr(qd), mem.addr(qiid), mem.addr(d[0].queue));
    if h1 < 0 { return GfxError.Failed("CreateCommandQueue failed ({hr(h1)})"); }
    var aiid = iidD12Allocator();
    for f in 0..D12_FRAMES {
        let DevCreateAllocator ca = com(dev, 9);
        let h = ca(dev, 0, mem.addr(aiid), mem.addr(d[0].allocators[f]));
        if h < 0 { return GfxError.Failed("CreateCommandAllocator failed ({hr(h)})"); }
    }
    var liid = iidD12List();
    let DevCreateList cl = com(dev, 12);
    let h2 = cl(dev, 0, 0, d[0].allocators[0], none, mem.addr(liid), mem.addr(d[0].list));
    if h2 < 0 { return GfxError.Failed("CreateCommandList failed ({hr(h2)})"); }
    let ComCallHr close = com(d[0].list, 9);
    close(d[0].list);
    d[0].mainList = d[0].list;
    var fiid2 = iidD12Fence();
    let DevCreateFence cf = com(dev, 36);
    let h3 = cf(dev, 0, 0, mem.addr(fiid2), mem.addr(d[0].fence));
    if h3 < 0 { return GfxError.Failed("CreateFence failed ({hr(h3)})"); }
    d[0].event = CreateEventW(none, 0, 0, mem.null<u16>());

    // descriptor heaps
    d[0].viewHeap = d12Heap(d, 0, D12_VIEWS, true)?;
    d[0].viewCpu = d12HeapStart(d[0].viewHeap, false);
    d[0].viewGpu = d12HeapStart(d[0].viewHeap, true);
    d[0].viewInc = d12Increment(d, 0);
    d[0].samplerHeap = d12Heap(d, 1, D12_SAMPLERS, true)?;
    d[0].samplerCpu = d12HeapStart(d[0].samplerHeap, false);
    d[0].samplerGpu = d12HeapStart(d[0].samplerHeap, true);
    d[0].samplerInc = d12Increment(d, 1);
    d12InitSlots(d, mem.addr(d[0].cpuViews), 0, D12_CPU_VIEWS)?;
    d12InitSlots(d, mem.addr(d[0].cpuSamplers), 1, D12_CPU_SAMPLERS)?;
    d12InitSlots(d, mem.addr(d[0].rtvs), 2, D12_RTVS)?;
    d12InitSlots(d, mem.addr(d[0].dsvs), 3, D12_DSVS)?;
    d[0].depthDsv = -1;
    for b in 0..D12_BACKBUFFERS { d[0].backRtv[b] = -1; }

    d12GrowRing(d, 1 << 20)?;
    d[0].msaaRtv = -1;
    d[0].gpuMs = -1.0;
    if s[0].timing {
        var [3]u32 qh;
        qh[0] = 1;                       // D3D12_QUERY_HEAP_TYPE_TIMESTAMP
        qh[1] = u32.wrap(2 * D12_FRAMES);
        var qiid2 = iidD12QueryHeap();
        let DevCreateQueryHeap cqh = com(dev, 39);
        let hq = cqh(dev, mem.cast<u32>(mem.addr(qh)), mem.addr(qiid2), mem.addr(d[0].queryHeap));
        if hq < 0 { return GfxError.Failed("CreateQueryHeap failed ({hr(hq)})"); }
        let rb = d12Resource(d, 3, d12BufferDesc(16 * D12_FRAMES), ST_COPY_DEST, mem.null<D12ClearValue>())?;
        var p = mem.null<u8>();
        let ResMap map = com(rb, 8);
        if map(rb, 0, mem.null<u8>(), mem.addr(p)) < 0 {
            release(rb);
            return GfxError.Failed("ID3D12Resource::Map (timestamps) failed");
        }
        d[0].queryBuf = D12Mem { res: rb, map: p, va: 0, size: 16 * D12_FRAMES, place: D12Place { heap: mem.null<D12Heap>(), offset: 0, size: 0 } };
        let QueueFreq qf = com(d[0].queue, 16);
        qf(d[0].queue, mem.addr(d[0].tsFreq));
    }
    if s[0].headless {
        s[0].swapFormat = PixelFormat.Rgba8;
        return;
    }
    s[0].swapFormat = PixelFormat.Bgra8;
    var sd = dxgi.SwapChainDesc1 {
        width: u32.wrap(s[0].width), height: u32.wrap(s[0].height), format: u32(dxgi.FORMAT_B8G8R8A8_UNORM), stereo: 0,
        sampleDesc: dxgi.SampleDesc { count: 1, quality: 0 }, bufferUsage: u32(dxgi.USAGE_RENDER_TARGET_OUTPUT), bufferCount: D12_BACKBUFFERS,
        scaling: u32(dxgi.SCALING_STRETCH), swapEffect: u32(dxgi.SWAP_EFFECT_FLIP_DISCARD), alphaMode: u32(dxgi.ALPHA_MODE_UNSPECIFIED),
        // DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING: without it a windowed flip-model
        // swap chain presents at the display's rate even with sync interval 0
        flags: D12_SWAP_ALLOW_TEARING,
    };
    var sc1 = none;
    let dxgi.CreateSwapChainForHwndFn cs = com(d[0].factory, dxgi.IDXGIFACTORY2_CREATESWAPCHAINFORHWND);
    var h4 = cs(d[0].factory, d[0].queue, n.window, mem.addr(sd), none, none, mem.addr(sc1));
    if h4 < 0 && h4 != dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
        // a system without tearing support refuses the flag: without it
        sd.flags = 0;
        h4 = cs(d[0].factory, d[0].queue, n.window, mem.addr(sd), none, none, mem.addr(sc1));
    }
    d[0].swapFlags = sd.flags;
    if h4 == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
        return GfxError.Unavailable("D3D12 cannot present here (HRESULT 0x887a0022): a service or ssh session has no desktop");
    }
    if h4 < 0 { return GfxError.Failed("CreateSwapChainForHwnd failed ({hr(h4)})"); }
    d[0].swap = query(sc1, dxgi.IID_IDXGISWAPCHAIN3);
    release(sc1);
    if mem.isNull(d[0].swap) { return GfxError.Unavailable("no IDXGISwapChain3"); }
    d12Targets(s, d)?;
}

fn d12Heap(*D12 d, u32 kind, int count, bool visible) : *u8 ! GfxError unsafe {
    var hd = D12HeapDesc { kind: kind, count: u32.wrap(count), flags: visible ? 1 : 0, nodeMask: 0 };
    var iid = iidD12Heap();
    var heap = mem.null<u8>();
    let DevCreateHeap ch = com(d[0].device, 14);
    let h = ch(d[0].device, mem.addr(hd), mem.addr(iid), mem.addr(heap));
    if h < 0 { return GfxError.Failed("CreateDescriptorHeap (type {kind}, {count}) failed ({hr(h)})"); }
    heap
}

fn d12HeapStart(*u8 heap, bool gpu) : u64 unsafe {
    let ComHeapStart f = com(heap, gpu ? 10 : 9);
    f(heap).ptr
}

fn d12Increment(*D12 d, u32 kind) : u32 unsafe {
    let DevIncrement f = com(d[0].device, 15);
    f(d[0].device, kind)
}

fn d12InitSlots(*D12 d, *D12Slots sl, u32 kind, int count) : void ! GfxError unsafe {
    sl[0].heap = d12Heap(d, kind, count, false)?;
    sl[0].cpu = d12HeapStart(sl[0].heap, false);
    sl[0].inc = d12Increment(d, kind);
    sl[0].cap = count;
}

fn d12Slot(*D12Slots sl) : int unsafe {
    let x = ref sl[0].free.pop();
    if x != null { return x; }
    if sl[0].next == sl[0].cap { panic("gfx: D3D12 descriptor heap full ({sl[0].cap})"); }
    sl[0].next += 1;
    sl[0].next - 1
}

fn d12SlotCpu(*D12Slots sl, int i) : u64 unsafe { sl[0].cpu + u64(i) * u64(sl[0].inc) }

// d12Run allocates count contiguous descriptors of a shader-visible heap.
fn d12Run(ref List<u64> free, ref int next, int cap, int count) : int unsafe {
    for i in 0..free.len() {
        let x = free[i];
        if int(x >> 32) == count {
            let last = free.len() - 1;
            free[i] = free[last];
            ref free.pop();
            return int(x & 4294967295);
        }
    }
    if next + count > cap { panic("gfx: D3D12 shader-visible descriptor heap full ({cap})"); }
    next += count;
    next - count
}

// d12Targets gets the swapchain's buffers and their views, and the
// window's depth buffer.
fn d12Targets(*DevState s, *D12 d) : void ! GfxError unsafe {
    var riid = iidD12Resource();
    for b in 0..D12_BACKBUFFERS {
        var res = mem.null<u8>();
        let dxgi.GetBufferFn gb = com(d[0].swap, dxgi.IDXGISWAPCHAIN_GETBUFFER);
        let h = gb(d[0].swap, u32.wrap(b), mem.addr(riid), mem.addr(res));
        if h < 0 { return GfxError.Failed("IDXGISwapChain::GetBuffer failed ({hr(h)})"); }
        d[0].backBuffers[b] = res;
        if d[0].backRtv[b] < 0 { d[0].backRtv[b] = d12Slot(mem.addr(d[0].rtvs)); }
        let DevCreateView12 rv = com(d[0].device, 20);
        rv(d[0].device, res, mem.null<u8>(), d12SlotCpu(mem.addr(d[0].rtvs), d[0].backRtv[b]));
    }
    if s[0].depth {
        let z = d12Texture(s, d, s[0].width, s[0].height, PixelFormat.Depth32F, true, 1, s[0].samples, false)?;
        d[0].depthRes = z.res;
        d[0].depthPlace = z.place;
        d[0].depthDsv = z.dsv;
    }
    if s[0].samples > 1 {
        let m = d12Texture(s, d, s[0].width, s[0].height, PixelFormat.Bgra8, true, 1, s[0].samples, false)?;
        d[0].msaaRes = m.res;
        d[0].msaaRtv = m.rtv;
    }
}

fn d12DropTargets(*D12 d) unsafe {
    for b in 0..D12_BACKBUFFERS {
        release(d[0].backBuffers[b]);
        d[0].backBuffers[b] = mem.null<u8>();
    }
    if !mem.isNull(d[0].depthRes) {
        release(d[0].depthRes);
        d12FreePlace(d[0].depthPlace);
        ref d[0].dsvs.free.push(d[0].depthDsv);
        d[0].depthRes = mem.null<u8>();
    }
    if !mem.isNull(d[0].msaaRes) {
        release(d[0].msaaRes);
        ref d[0].rtvs.free.push(d[0].msaaRtv);
        d[0].msaaRes = mem.null<u8>();
        d[0].msaaRtv = -1;
    }
}

// ---------------------------------------------------------------- frames

fn d12WaitValue(*D12 d, u64 v) unsafe {
    let ComGetU64 done = com(d[0].fence, 8);
    if done(d[0].fence) >= v { return; }
    let FenceOnCompletion on = com(d[0].fence, 9);
    on(d[0].fence, v, d[0].event);
    d3dWaitEvent(d[0].event);
}

fn d12Idle(*D12 d) unsafe {
    d[0].fenceValue += 1;
    let QueueSignal sig = com(d[0].queue, 14);
    sig(d[0].queue, d[0].fence, d[0].fenceValue);
    d12WaitValue(d, d[0].fenceValue);
}

fn d12Doom(*D12 d, int kind, u64 a, u64 b) unsafe {
    // as in vkDoom: the open frame's slot, else the last submitted one
    let f = d[0].open ? d[0].slot : (d[0].slot + D12_FRAMES - 1) % D12_FRAMES;
    let l = mem.offset(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), f);
    ref l[0].push(D12Doomed { kind: kind, a: a, b: b });
}

fn d12DoomObj(*D12 d, *u8 obj) unsafe {
    if !mem.isNull(obj) { d12Doom(d, DOOM12_RELEASE, core.bitcast<u64>(obj), 0); }
}

fn d12KillSlot(*D12 d, int f) unsafe {
    let l = mem.offset(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), f);
    for x in l[0] {
        let k = x.kind;
        if k == DOOM12_RELEASE { release(core.bitcast<*u8>(x.a)); }
        else if k == DOOM12_VIEW { ref d[0].freeViews.push((x.b << 32) | x.a); }
        else if k == DOOM12_SAMPLER { ref d[0].freeSamplers.push((x.b << 32) | x.a); }
        else if k == DOOM12_CPU_VIEW { ref d[0].cpuViews.free.push(int(x.a)); }
        else if k == DOOM12_CPU_SAMPLER { ref d[0].cpuSamplers.free.push(int(x.a)); }
        else if k == DOOM12_RTV { ref d[0].rtvs.free.push(int(x.a)); }
        else if k == DOOM12_DSV { ref d[0].dsvs.free.push(int(x.a)); }
        else if k == DOOM12_FREE { free(core.bitcast<*u8>(x.a)); }
        else if k == DOOM12_PLACE {
            let h = mem.cast<D12Heap>(core.bitcast<*u8>(x.a));
            vkGiveRange(ref h[0].free, int(x.b >> 32), int(x.b & 4294967295));
        }
    }
    ref l[0].clear();
}

// d12Frame makes sure the frame's command list is recording.
fn d12Frame(*D12 d) unsafe {
    if d[0].open { return; }
    let f = d[0].slot;
    d12WaitValue(d, d[0].slotValue[f]);
    d12HarvestQueries(d, f);
    if d[0].timed[f] {
        d[0].timed[f] = false;
        let t = mem.cast<u64>(mem.offset(d[0].queryBuf.map, f * 16));
        if t[1] >= t[0] && d[0].tsFreq > 0 { d[0].gpuMs = f64(t[1] - t[0]) * 1000.0 / f64(d[0].tsFreq); }
    }
    d12KillSlot(d, f);
    d[0].uploadUsed[f] = 0;
    d[0].ringUsed = 0;
    d[0].segUsed[f] = 0;
    let ComCallHr reset = com(d[0].allocators[f], 8);
    reset(d[0].allocators[f]);
    d[0].list = d[0].mainList;
    let ListReset lr = com(d[0].list, 10);
    lr(d[0].list, d[0].allocators[f], mem.null<u8>());
    d12SetHeaps(d, d[0].list);
    if !mem.isNull(d[0].queryHeap) {
        let ListQuery eq = com(d[0].list, 53);
        eq(d[0].list, d[0].queryHeap, 2, u32.wrap(f * 2));          // TIMESTAMP
    }
    d[0].open = true;
}

fn d12Occ(*D12 d, int f) : *QueryUses unsafe { mem.offset(mem.cast<QueryUses>(mem.addr(d[0].occ)), f) }

// d12QueryInit makes the occlusion query heap and the readback buffer
// its results are resolved into, the first time a Query is made.
fn d12QueryInit(*DevState s) : void ! GfxError unsafe {
    let d = d12State(s);
    if !mem.isNull(d[0].occHeap) { return; }
    var [3]u32 qh;
    qh[0] = 0;                       // D3D12_QUERY_HEAP_TYPE_OCCLUSION
    qh[1] = u32(D12_FRAMES * MAX_QUERY_BEGINS);
    var qiid = iidD12QueryHeap();
    let DevCreateQueryHeap cqh = com(d[0].device, 39);
    var heap = mem.null<u8>();
    let h = cqh(d[0].device, mem.cast<u32>(mem.addr(qh)), mem.addr(qiid), mem.addr(heap));
    if h < 0 { return GfxError.Failed("CreateQueryHeap (occlusion) failed ({hr(h)})"); }
    let size = 8 * D12_FRAMES * MAX_QUERY_BEGINS;
    let rb = match d12Resource(d, 3, d12BufferDesc(size), ST_COPY_DEST, mem.null<D12ClearValue>()) {
        Ok(r) => r,
        Err(e) => {
            release(heap);
            return e;
        },
    };
    var p = mem.null<u8>();
    let ResMap map = com(rb, 8);
    if map(rb, 0, mem.null<u8>(), mem.addr(p)) < 0 {
        release(rb);
        release(heap);
        return GfxError.Failed("ID3D12Resource::Map (occlusion queries) failed");
    }
    d[0].occHeap = heap;
    d[0].occBuf = D12Mem { res: rb, map: p, va: 0, size: size, place: D12Place { heap: mem.null<D12Heap>(), offset: 0, size: 0 } };
}

// d12HarvestQueries reads the occlusion queries frame slot f began, once
// the GPU has finished its submissions, into their results.
fn d12HarvestQueries(*D12 d, int f) unsafe {
    let qu = d12Occ(d, f);
    if qu[0].n == 0 { return; }
    queryHarvest(d[0].ds, qu, mem.cast<i64>(mem.offset(d[0].occBuf.map, f * MAX_QUERY_BEGINS * 8)));
}

// d12QueryPoll harvests the slots whose submissions have finished, asking
// the fence without waiting, the older first.
fn d12QueryPoll(*DevState s) unsafe {
    let d = d12State(s);
    if mem.isNull(d[0].occHeap) { return; }
    let ComGetU64 done = com(d[0].fence, 8);
    for k in 0..D12_FRAMES {
        let f = (d[0].slot + k) % D12_FRAMES;
        // a slot recording now has harvested what it submitted before
        if d[0].open && f == d[0].slot { continue; }
        if d12Occ(d, f)[0].n > 0 && done(d[0].fence) >= d[0].slotValue[f] { d12HarvestQueries(d, f); }
    }
}

fn d12SetHeaps(*D12 d, *u8 list) unsafe {
    var [2]*u8 heaps;
    heaps[0] = d[0].viewHeap;
    heaps[1] = d[0].samplerHeap;
    let ListSetHeaps sh = com(list, 28);
    sh(list, 2, mem.cast<*u8>(mem.addr(heaps)));
}

// d12Segment hands out a command list of the frame (and its allocator),
// open and with the descriptor heaps set.
fn d12Segment(*D12 d) : *u8 unsafe {
    let f = d[0].slot;
    let l = mem.offset(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), f);
    if d[0].segUsed[f] == l[0].len() {
        var aiid = iidD12Allocator();
        var alloc = mem.null<u8>();
        let DevCreateAllocator ca = com(d[0].device, 9);
        let h = ca(d[0].device, 0, mem.addr(aiid), mem.addr(alloc));
        if h < 0 { panic("gfx: CreateCommandAllocator failed ({hr(h)})"); }
        var liid = iidD12List();
        var list = mem.null<u8>();
        let DevCreateList cl = com(d[0].device, 12);
        let h2 = cl(d[0].device, 0, 0, alloc, mem.null<u8>(), mem.addr(liid), mem.addr(list));
        if h2 < 0 { panic("gfx: CreateCommandList failed ({hr(h2)})"); }
        ref l[0].push(D12Seg { alloc: alloc, list: list });
        d[0].segUsed[f] += 1;
        d12SetHeaps(d, list);
        return list;
    }
    let sg = l[0][d[0].segUsed[f]];
    d[0].segUsed[f] += 1;
    let ComCallHr reset = com(sg.alloc, 8);
    reset(sg.alloc);
    let ListReset lr = com(sg.list, 10);
    lr(sg.list, sg.alloc, mem.null<u8>());
    d12SetHeaps(d, sg.list);
    sg.list
}

// d12Split closes the list being recorded, to be executed in order, and
// goes on in a new one.
fn d12Split(*D12 d) unsafe {
    let ComCallHr close = com(d[0].list, 9);
    close(d[0].list);
    ref d[0].pending.push(d[0].list);
    d[0].list = d12Segment(d);
}

// d12Submit closes and executes the frame's lists, marking the slot.
fn d12Submit(*D12 d) unsafe {
    // the occlusion queries the frame began, resolved after the last pass
    let qu = d12Occ(d, d[0].slot);
    if qu[0].n > 0 {
        let base = d[0].slot * MAX_QUERY_BEGINS;
        let ListResolveQuery rq = com(d[0].list, 54);
        rq(d[0].list, d[0].occHeap, 0, u32.wrap(base), u32.wrap(qu[0].n), d[0].occBuf.res, u64(base * 8));     // OCCLUSION
    }
    let ComCallHr close = com(d[0].list, 9);
    close(d[0].list);
    ref d[0].pending.push(d[0].list);
    let QueueExecute ex = com(d[0].queue, 10);
    ex(d[0].queue, u32.wrap(d[0].pending.len()), d[0].pending.asSlice().data());
    ref d[0].pending.clear();
    d[0].list = d[0].mainList;
    d[0].fenceValue += 1;
    let QueueSignal sig = com(d[0].queue, 14);
    sig(d[0].queue, d[0].fence, d[0].fenceValue);
    d[0].slotValue[d[0].slot] = d[0].fenceValue;
    d[0].open = false;
}

fn d12Barrier(*D12 d, *u8 res, u32 before, u32 after) unsafe {
    d12SubBarrier(d, res, 4294967295, before, after);
}

// d12SubBarrier moves one subresource (a mip level) between states.
fn d12SubBarrier(*D12 d, *u8 res, u32 sub, u32 before, u32 after) unsafe {
    if before == after { return; }
    var b = D12Barrier { kind: 0, flags: 0, res: res, sub: sub, before: before, after: after };
    let ListBarrier lb = com(d[0].list, 26);
    lb(d[0].list, 1, mem.addr(b));
}

// d12UavBarrier orders unordered access before what follows.
fn d12UavBarrier(*D12 d) unsafe {
    var b = D12Barrier { kind: 2, flags: 0, res: mem.null<u8>(), sub: 0, before: 0, after: 0 };
    let ListBarrier lb = com(d[0].list, 26);
    lb(d[0].list, 1, mem.addr(b));
}

// d12BufState moves an immutable buffer to a state.
fn d12BufState(*D12 d, *D12Buf b, u32 to) unsafe {
    if b[0].state == to { return; }
    d12Barrier(d, b[0].copies[0].res, b[0].state, to);
    b[0].state = to;
}

// d12Resource makes a committed resource.
fn d12Resource(*D12 d, u32 heap, D12ResourceDesc rd, u32 state, *D12ClearValue clear) : *u8 ! GfxError unsafe {
    var props = D12HeapProps { kind: heap, cpuPage: 0, pool: 0, creationMask: 1, visibleMask: 1 };
    var desc = rd;
    var iid = iidD12Resource();
    var res = mem.null<u8>();
    let DevCreateCommitted cc = com(d[0].device, 27);
    let h = cc(d[0].device, mem.addr(props), 0, mem.addr(desc), state, clear, mem.addr(iid), mem.addr(res));
    if h < 0 { return GfxError.Failed("CreateCommittedResource ({rd.width}x{rd.height}, heap {heap}) failed ({hr(h)})"); }
    res
}

struct D12HeapDesc2 {
    u64 size;
    D12HeapProps props;
    u64 alignment;
    u32 flags;
}

struct D12AllocInfo {
    u64 size;
    u64 alignment;
}

type DevCreateHeap12 = extern c fn(*u8, *D12HeapDesc2, *Guid, **u8) : i32;
type DevCreatePlaced = extern c fn(*u8, *u8, u64, *D12ResourceDesc, u32, *D12ClearValue, *Guid, **u8) : i32;
type DevAllocInfo = extern com fn(*u8, u32, u32, *D12ResourceDesc) : D12AllocInfo;

// IID_ID3D12Heap {6b3b2502-6e51-45b3-90ee-9884265e8df3}
fn iidD12Heap2() : Guid { guid(0x6b3b2502, 0x6e51, 0x45b3, 0x90, 0xee, 0x98, 0x84, 0x26, 0x5e, 0x8d, 0xf3) }

// d12DefaultResource makes a resource in a default heap: placed in one of
// the device's 64 MB heaps when it is small (a committed resource is an
// allocation of its own, and costs a hundred times as much to make),
// else committed. kind: 0 buffer, 1 texture, 2 render target or depth;
// 3 a buffer in an upload heap (a dynamic buffer's copy, in GENERIC_READ),
// placed in one of the 16 MB upload heaps when it is at most 2 MB.
fn d12DefaultResource(*D12 d, int kind, D12ResourceDesc rd, u32 state, ref D12Place place) : *u8 ! GfxError unsafe {
    let u32 heapType = kind == 3 ? 2 : 1;      // UPLOAD or DEFAULT
    let heapSize = kind == 3 ? D12_UPLOAD_HEAP_SIZE : D12_HEAP_SIZE;
    let placedMax = kind == 3 ? D12_UPLOAD_PLACED_MAX : D12_PLACED_MAX;
    place = D12Place { heap: mem.null<D12Heap>(), offset: 0, size: 0 };
    var desc = rd;
    let DevAllocInfo info = com(d[0].device, 25);
    var a = D12AllocInfo { size: 0, alignment: 0 };
    if kind == 1 {
        // small textures may sit on 4 KB boundaries
        desc.alignment = 4096;
        a = info(d[0].device, 0, 1, mem.addr(desc));
        if a.alignment != 4096 {
            desc.alignment = 0;
            a = info(d[0].device, 0, 1, mem.addr(desc));
        }
    } else {
        a = info(d[0].device, 0, 1, mem.addr(desc));
    }
    if a.size == 0 || int(a.size) > placedMax || a.size == 18446744073709551615 {
        return d12Resource(d, heapType, rd, state, mem.null<D12ClearValue>());
    }
    let size = int(a.size);
    let align = int(a.alignment) < 1 ? 65536 : int(a.alignment);
    var heap = mem.null<D12Heap>();
    var off = -1;
    for h in d[0].heaps {
        if h[0].kind != kind { continue; }
        off = vkTakeRange(ref h[0].free, size, align);
        if off >= 0 {
            heap = h;
            break;
        }
    }
    if off < 0 {
        // ALLOW_ONLY_BUFFERS, ALLOW_ONLY_NON_RT_DS_TEXTURES, ALLOW_ONLY_RT_DS_TEXTURES
        let u32 flags = kind == 0 || kind == 3 ? 192 : kind == 1 ? 68 : 132;
        var hd = D12HeapDesc2 {
            size: u64(heapSize), props: D12HeapProps { kind: heapType, cpuPage: 0, pool: 0, creationMask: 1, visibleMask: 1 },
            alignment: 0, flags: flags,
        };
        var iid = iidD12Heap2();
        var hp = mem.null<u8>();
        let DevCreateHeap12 ch = com(d[0].device, 28);
        let h = ch(d[0].device, mem.addr(hd), mem.addr(iid), mem.addr(hp));
        if h < 0 { return d12Resource(d, heapType, rd, state, mem.null<D12ClearValue>()); }
        heap = mem.cast<D12Heap>(calloc(1, sizeof(D12Heap)));
        heap[0].heap = hp;
        heap[0].kind = kind;
        mem.write(mem.addr(heap[0].free), 0, List<u64>());
        ref heap[0].free.push(u64(heapSize));
        ref d[0].heaps.push(heap);
        off = vkTakeRange(ref heap[0].free, size, align);
    }
    var riid = iidD12Resource();
    var res = mem.null<u8>();
    let DevCreatePlaced cp = com(d[0].device, 29);
    let h2 = cp(d[0].device, heap[0].heap, u64(off), mem.addr(desc), state, mem.null<D12ClearValue>(), mem.addr(riid), mem.addr(res));
    if h2 < 0 {
        vkGiveRange(ref heap[0].free, off, size);
        return GfxError.Failed("CreatePlacedResource ({rd.width}x{rd.height}) failed ({hr(h2)})");
    }
    place = D12Place { heap: heap, offset: off, size: size };
    res
}

fn d12FreePlace(D12Place p) unsafe {
    if !mem.isNull(mem.cast<u8>(p.heap)) { vkGiveRange(ref p.heap[0].free, p.offset, p.size); }
}

fn d12DoomPlace(*D12 d, D12Place p) unsafe {
    if !mem.isNull(mem.cast<u8>(p.heap)) {
        d12Doom(d, DOOM12_PLACE, core.bitcast<u64>(mem.cast<u8>(p.heap)), (u64(p.offset) << 32) | u64(p.size));
    }
}

fn d12BufferDesc(int size) : D12ResourceDesc {
    D12ResourceDesc {
        dimension: 1, alignment: 0, width: u64(size), height: 1, depthOrArray: 1, mips: 1, format: 0,
        sampleCount: 1, sampleQuality: 0, layout: 1, flags: 0,
    }
}

// d12MakeBuffer makes a buffer: in an upload heap, mapped, when host is
// set (placed in a shared upload heap when pooled is set too: a dynamic
// buffer's copy, made with no allocation of its own); else in a default
// heap, in COPY_DEST, with unordered access when storage is set.
fn d12MakeBuffer(*D12 d, int size, bool host, bool storage = false, bool pooled = false) : D12Mem ! GfxError unsafe {
    var place = D12Place { heap: mem.null<D12Heap>(), offset: 0, size: 0 };
    var res = mem.null<u8>();
    if host && pooled {
        res = d12DefaultResource(d, 3, d12BufferDesc(size), ST_GENERIC_READ, ref place)?;
    } else if host {
        res = d12Resource(d, 2, d12BufferDesc(size), ST_GENERIC_READ, mem.null<D12ClearValue>())?;
    } else {
        var rd = d12BufferDesc(size);
        if storage { rd.flags = 4; }      // ALLOW_UNORDERED_ACCESS
        res = d12DefaultResource(d, 0, rd, ST_COPY_DEST, ref place)?;
    }
    var p = mem.null<u8>();
    if host {
        let ResMap map = com(res, 8);
        let h = map(res, 0, mem.null<u8>(), mem.addr(p));
        if h < 0 {
            release(res);
            d12FreePlace(place);
            return GfxError.Failed("ID3D12Resource::Map failed ({hr(h)})");
        }
    }
    let ComGetU64 va = com(res, 11);
    D12Mem { res: res, map: p, va: va(res), size: size, place: place }
}

fn d12GrowRing(*D12 d, int size) : void ! GfxError unsafe {
    var region = d[0].ringRegion * 2;
    if region < size { region = size; }
    let nb = d12MakeBuffer(d, region * D12_FRAMES, true)?;
    d12DoomObj(d, d[0].ring.res);
    d[0].ring = nb;
    d[0].ringRegion = region;
}

// d12Stage returns room for n bytes in the frame's upload buffer, aligned
// to 512 (a texture copy's need).
fn d12Stage(*D12 d, int n, ref *u8 res) : int unsafe {
    let f = d[0].slot;
    let off = (d[0].uploadUsed[f] + 511) & -512;
    if off + n > d[0].upload[f].size {
        var size = d[0].upload[f].size * 2;
        if size < (4 << 20) { size = 4 << 20; }
        while size < n { size *= 2; }
        let nb = d12MakeBuffer(d, size, true).expect("gfx: D3D12 upload buffer");
        d12DoomObj(d, d[0].upload[f].res);
        d[0].upload[f] = nb;
        d[0].uploadUsed[f] = n;
        res = nb.res;
        return 0;
    }
    d[0].uploadUsed[f] = off + n;
    res = d[0].upload[f].res;
    off
}

// ---------------------------------------------------------------- objects

fn d12Buffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    let d = d12State(s);
    let b = mem.cast<D12Buf>(calloc(1, sizeof(D12Buf)));
    if o.dynamic {
        for i in 0..2 {
            match d12MakeBuffer(d, o.size, true, false, true) {
                Ok(m) => { b[0].copies[i] = m; },
                Err(e) => {
                    if i == 1 {
                        release(b[0].copies[0].res);
                        d12FreePlace(b[0].copies[0].place);
                    }
                    free(mem.cast<u8>(b));
                    return e;
                },
            }
        }
        // placed memory starts undefined and is reused: what draws read
        // before the first update is the data, then zeros
        let first = b[0].copies[0].map;
        if data.len() > 0 { mem.copy(first, data.data(), data.len()); }
        if o.size > data.len() { memset(mem.offset(first, data.len()), 0, o.size - data.len()); }
        if data.len() > 0 { o.frameUpdated = s[0].frame; }
    } else {
        let storage = isStorage(o);
        match d12MakeBuffer(d, o.size, false, storage) {
            Ok(m) => { b[0].copies[0] = m; },
            Err(e) => {
                free(mem.cast<u8>(b));
                return e;
            },
        }
        d12Frame(d);
        // storage buffers get zeros after their data (placed resources start undefined)
        let n = storage ? o.size : data.len();
        var src = mem.null<u8>();
        let off = d12Stage(d, n, ref src);
        let dst = mem.offset(d[0].upload[d[0].slot].map, off);
        mem.copy(dst, data.data(), data.len());
        var k = data.len();
        while k < n {
            dst[k] = 0;
            k += 1;
        }
        let ListCopyBuffer cb = com(d[0].list, 15);
        cb(d[0].list, b[0].copies[0].res, 0, src, u64(off), u64(n));
        b[0].state = ST_COPY_DEST;
        d12BufState(d, b, d12ReadOf(o));
    }
    o.be = mem.cast<u8>(b);
}

fn d12ReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    let d = d12State(s);
    if d[0].acquired { return GfxError.Invalid("readBuffer after a pass into the window: commit() first"); }
    let b = mem.cast<D12Buf>(o[0].be);
    let n = o[0].size;
    if o[0].dynamic {
        let m = b[0].copies[b[0].active];
        var out = List<u8>.withCapacity(n);
        for k in 0..n { ref out.push(m.map[k]); }
        return out;
    }
    let rb = d12Resource(d, 3, d12BufferDesc(n), ST_COPY_DEST, mem.null<D12ClearValue>())?;
    defer release(rb);
    d12Frame(d);
    let was = b[0].state;
    d12BufState(d, b, ST_COPY_SOURCE);
    let ListCopyBuffer cb = com(d[0].list, 15);
    cb(d[0].list, rb, 0, b[0].copies[0].res, 0, u64(n));
    d12BufState(d, b, was);
    d12Submit(d);
    d12WaitValue(d, d[0].fenceValue);
    var p = mem.null<u8>();
    let ResMap map = com(rb, 8);
    let hres = map(rb, 0, mem.null<u8>(), mem.addr(p));
    if hres < 0 { return GfxError.Failed("Map (readback) failed ({hr(hres)})"); }
    var out = List<u8>.withCapacity(n);
    for k in 0..n { ref out.push(p[k]); }
    out
}

fn d12Update(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    let d = d12State(s);
    d12Frame(d);
    let b = mem.cast<D12Buf>(o[0].be);
    let next = 1 - b[0].active;
    if data.len() > b[0].copies[next].size {
        var size = b[0].copies[next].size * 2;
        while size < data.len() { size *= 2; }
        d12DoomObj(d, b[0].copies[next].res);
        d12DoomPlace(d, b[0].copies[next].place);
        b[0].copies[next] = d12MakeBuffer(d, size, true, false, true).expect("gfx: growing a D3D12 buffer");
        if size > o[0].size { o[0].size = size; }
    }
    mem.copy(b[0].copies[next].map, data.data(), data.len());
    b[0].active = next;
}

fn d12DropBuffer(*DevState s, *BufferObj o) unsafe {
    let d = d12State(s);
    let b = mem.cast<D12Buf>(o[0].be);
    d12DoomObj(d, b[0].copies[0].res);
    d12DoomObj(d, b[0].copies[1].res);
    d12DoomPlace(d, b[0].copies[0].place);
    d12DoomPlace(d, b[0].copies[1].place);
    d12Doom(d, DOOM12_FREE, core.bitcast<u64>(o[0].be), 0);
}

// d12Texture makes a texture and its views. It starts in COPY_DEST, but
// for depth images (in their resting state, rest) and multisampled ones
// (in RENDER_TARGET or DEPTH_WRITE, where they stay). A depth image that
// is sampled is R32_TYPELESS; one with mips can be a render target, for
// d12GenerateMipmaps.
fn d12Texture(*DevState s, *D12 d, int w, int h, PixelFormat f, bool target, int mips, int samples, bool sampled, ImageKind kind = ImageKind.D2, int layers = 1, bool storage = false) : D12Img ! GfxError unsafe {
    let depth = isDepth(f);
    let ms = samples > 1;
    var flags = u32(0);
    let genMips = mips > 1 && canGenerateMips(f);
    if target || genMips || depth { flags = depth ? 2 : 1; }      // ALLOW_RENDER_TARGET or ALLOW_DEPTH_STENCIL
    if storage { flags = flags | 4; }                              // ALLOW_UNORDERED_ACCESS
    var format = dxgiFormat(f);
    if depth && sampled { format = dxgiDepthTypeless(f); }
    if ms {
        // D3D12_FEATURE_DATA_MULTISAMPLE_QUALITY_LEVELS
        var [4]u32 q;
        q[0] = dxgiFormat(f);
        q[1] = u32.wrap(samples);
        let DevFeature cf = com(d[0].device, 13);
        if cf(d[0].device, 4, mem.cast<u8>(mem.addr(q)), 16) < 0 || q[3] == 0 {
            return GfxError.Invalid("this D3D12 device has no {samples}-sample {f} textures");
        }
    }
    let rd = D12ResourceDesc {
        dimension: 3, alignment: 0, width: u64(w), height: u32.wrap(h), depthOrArray: u16.wrap(layers), mips: u16.wrap(mips), format: format,
        sampleCount: u32.wrap(samples), sampleQuality: 0, layout: 0, flags: flags,
    };
    let u32 rest = depth ? (sampled ? ST_SHADER_READ : ST_DEPTH_WRITE) : ms ? ST_RENDER_TARGET : ST_COPY_DEST;
    var place = D12Place { heap: mem.null<D12Heap>(), offset: 0, size: 0 };
    // multisampled resources need 4 MB placement: they are committed
    let res = ms ? d12Resource(d, 1, rd, rest, mem.null<D12ClearValue>())?
        : d12DefaultResource(d, (target || genMips || depth) ? 2 : 1, rd, rest, ref place)?;
    var img = D12Img {
        place: place, res: res, srv: -1, rtv: -1, dsv: -1, format: dxgiFormat(f), levels: mips, samples: samples, rest: rest,
        layers: layers, lviews: mem.null<i32>(), uav: -1, unordered: false,
    };
    if storage {
        // the whole texture (one level) in its own format
        img.uav = d12Slot(mem.addr(d[0].cpuViews));
        let DevCreateUav12 uv = com(d[0].device, 19);
        uv(d[0].device, res, mem.null<u8>(), mem.null<u8>(), d12SlotCpu(mem.addr(d[0].cpuViews), img.uav));
    }
    let layered = kind != ImageKind.D2;
    if layered && (target || depth) {
        // a pass draws into one layer: a view of each (TEXTURE2DARRAY: dsv 4, rtv 5)
        img.lviews = mem.cast<i32>(calloc(layers, 4));
        for k in 0..layers {
            if depth {
                let slot = d12Slot(mem.addr(d[0].dsvs));
                var dd = D12TargetDesc { format: dxgiFormat(f), dim: 4, u: [0, 0, u32.wrap(k), 1] };
                let DevCreateViewDesc12 dv = com(d[0].device, 21);
                dv(d[0].device, res, mem.cast<u8>(mem.addr(dd)), d12SlotCpu(mem.addr(d[0].dsvs), slot));
                img.lviews[k] = i32.wrap(slot);
            } else {
                let slot = d12Slot(mem.addr(d[0].rtvs));
                var rd = D12TargetDesc { format: dxgiFormat(f), dim: 5, u: [0, u32.wrap(k), 1, 0] };
                let DevCreateViewDesc12 rv = com(d[0].device, 20);
                rv(d[0].device, res, mem.cast<u8>(mem.addr(rd)), d12SlotCpu(mem.addr(d[0].rtvs), slot));
                img.lviews[k] = i32.wrap(slot);
            }
        }
    }
    if depth {
        if !layered {
            img.dsv = d12Slot(mem.addr(d[0].dsvs));
            var dd = D12TargetDesc { format: dxgiFormat(f), dim: ms ? 5 : 3, u: [0, 0, 0, 0] };         // TEXTURE2D (3) or TEXTURE2DMS (5)
            let DevCreateViewDesc12 dv = com(d[0].device, 21);
            dv(d[0].device, res, mem.cast<u8>(mem.addr(dd)), d12SlotCpu(mem.addr(d[0].dsvs), img.dsv));
        }
        if sampled {
            img.srv = d12Slot(mem.addr(d[0].cpuViews));
            var sd = d12SrvOf(dxgiDepthSrv(f), kind, 1, layers);
            let DevCreateViewDesc12 sv = com(d[0].device, 18);
            sv(d[0].device, res, mem.cast<u8>(mem.addr(sd)), d12SlotCpu(mem.addr(d[0].cpuViews), img.srv));
        }
        return img;
    }
    if !ms {
        img.srv = d12Slot(mem.addr(d[0].cpuViews));
        if layered {
            var sd = d12SrvOf(dxgiFormat(f), kind, mips, layers);
            let DevCreateViewDesc12 sv = com(d[0].device, 18);
            sv(d[0].device, res, mem.cast<u8>(mem.addr(sd)), d12SlotCpu(mem.addr(d[0].cpuViews), img.srv));
        } else {
            let DevCreateView12 sv = com(d[0].device, 18);
            sv(d[0].device, res, mem.null<u8>(), d12SlotCpu(mem.addr(d[0].cpuViews), img.srv));
        }
    }
    if target && !layered {
        img.rtv = d12Slot(mem.addr(d[0].rtvs));
        let DevCreateView12 rv = com(d[0].device, 20);
        rv(d[0].device, res, mem.null<u8>(), d12SlotCpu(mem.addr(d[0].rtvs), img.rtv));
    }
    img
}

// d12SrvOf is a shader resource view of every level and layer of an
// image of a kind: TEXTURE2D (4), TEXTURECUBE (9) or TEXTURE2DARRAY (5).
fn d12SrvOf(u32 format, ImageKind kind, int mips, int layers) : D12SrvDesc {
    let a = u64(mips) << 32;
    match kind {
        D2 => D12SrvDesc { format: format, dim: 4, mapping: 5768, a: a, b: 0, c: 0, d: 0, e: 0 },
        Cube => D12SrvDesc { format: format, dim: 9, mapping: 5768, a: a, b: 0, c: 0, d: 0, e: 0 },
        D2Array => D12SrvDesc { format: format, dim: 5, mapping: 5768, a: a, b: 0, c: u32.wrap(layers), d: 0, e: 0 },
    }
}

// d12TargetView is the view a pass draws into for image o: its rtv (or
// dsv when depth is set), or its layer's for a layered image.
fn d12TargetView(*D12 d, *ImageObj o, view PassDesc desc, bool depth) : u64 unsafe {
    let x = mem.cast<D12Img>(o[0].be);
    var slot = depth ? x[0].dsv : x[0].rtv;
    if !mem.isNull(x[0].lviews) { slot = int(x[0].lviews[targetLayer(o, desc)]); }
    depth ? d12SlotCpu(mem.addr(d[0].dsvs), slot) : d12SlotCpu(mem.addr(d[0].rtvs), slot)
}

fn d12Image(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let d = d12State(s);
    let img = d12Texture(s, d, o.width, o.height, o.format, o.renderTarget, o.mipLevels, o.samples, o.samples == 1, o.kind, o.layers, o.storage)?;
    let x = mem.cast<D12Img>(calloc(1, sizeof(D12Img)));
    x[0] = img;
    o.be = mem.cast<u8>(x);
    if isDepth(o.format) || o.samples > 1 { return; }
    d12Frame(d);
    if data.len() > 0 {
        d12Upload(d, x, o.width, o.height, o.format, data);
    }
    d12Barrier(d, img.res, ST_COPY_DEST, ST_SHADER_READ);
    x[0].rest = ST_SHADER_READ;
}

// d12Upload records a copy of data into level 0 of each layer of the
// image (in COPY_DEST): subresource layer * levels.
fn d12Upload(*D12 d, *D12Img x, int w, int h, PixelFormat f, Slice<u8> data) unsafe {
    let row = rowBytes(f, w);
    let rows = rowCount(f, h);
    let pitch = (row + 255) & -256;
    let ListCopyTexture ct = com(d[0].list, 16);
    for k in 0..x[0].layers {
        var src = mem.null<u8>();
        let off = d12Stage(d, pitch * rows, ref src);
        let base = mem.offset(d[0].upload[d[0].slot].map, off);
        let from0 = mem.offset(data.data(), k * row * rows);
        for y in 0..rows { mem.copy(mem.offset(base, y * pitch), mem.offset(from0, y * row), row); }
        var dst = D12CopyLoc { res: x[0].res, kind: 0, offset: u64(k * x[0].levels), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
        var from = D12CopyLoc {
            res: src, kind: 1, offset: u64(off), format: x[0].format, width: u32.wrap(w), height: u32.wrap(h), depth: 1, rowPitch: u32.wrap(pitch),
        };
        ct(d[0].list, mem.addr(dst), 0, 0, 0, mem.addr(from), mem.null<u8>());
    }
}

fn d12UpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    let d = d12State(s);
    if isDepth(o[0].format) { panic("gfx: updateImage of a depth image"); }
    d12Frame(d);
    let x = mem.cast<D12Img>(o[0].be);
    d12Barrier(d, x[0].res, ST_SHADER_READ, ST_COPY_DEST);
    d12Upload(d, x, o[0].width, o[0].height, o[0].format, data);
    d12Barrier(d, x[0].res, ST_COPY_DEST, ST_SHADER_READ);
}

// d12GenerateMipmaps draws each mip level from the one above with
// mipVs/mipFs: a render target view of the level, and a shader resource
// view of the one above in the shader-visible heap, both doomed with the
// frame. Every level is in SHADER_READ before and after.
fn d12GenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Img>(o[0].be);
    let n = x[0].levels;
    if n < 2 { return; }
    let layered = o[0].kind != ImageKind.D2;
    let pso = d12MipPipeline(s, d, o[0].format, layered).expect("gfx: the D3D12 mip pipeline");
    d12Frame(d);
    let list = d[0].list;
    let nviews = (n - 1) * x[0].layers;
    let views = d12Run(ref d[0].freeViews, ref d[0].viewNext, D12_VIEWS, nviews);
    d12Doom(d, DOOM12_VIEW, u64(views), u64(nviews));
    let ListSetPtr sroot = com(list, 30);
    sroot(list, d[0].mipRoot);
    let ListSetPtr spso = com(list, 25);
    spso(list, pso);
    let ListSetU32 tp = com(list, 20);
    tp(list, 4);           // TRIANGLELIST
    let ListSetTable setTable = com(list, 32);
    let ListSetTargets st = com(list, 46);
    let ListViewports sv = com(list, 21);
    let ListScissors ss = com(list, 22);
    let ListDraw draw = com(list, 12);
    for v in 0..nviews {
        // level l of layer k: subresource k * n + l
        let l = v % (n - 1) + 1;
        let k = v / (n - 1);
        let sub = k * n + l;
        let w = mipSize(o[0].width, l);
        let h = mipSize(o[0].height, l);
        // the level above, read: as a one-layer array for a layered image (mipArrayFs)
        let cpu = d[0].viewCpu + u64(views + v) * u64(d[0].viewInc);
        var sd = D12SrvDesc { format: x[0].format, dim: 4, mapping: 5768, a: u64(l - 1) | (u64(1) << 32), b: 0, c: 0, d: 0, e: 0 };
        if layered { sd = D12SrvDesc { format: x[0].format, dim: 5, mapping: 5768, a: u64(l - 1) | (u64(1) << 32), b: u32.wrap(k), c: 1, d: 0, e: 0 }; }
        let DevCreateViewDesc12 csv = com(d[0].device, 18);
        csv(d[0].device, x[0].res, mem.cast<u8>(mem.addr(sd)), cpu);
        // this level, drawn
        let rtv = d12Slot(mem.addr(d[0].rtvs));
        d12Doom(d, DOOM12_RTV, u64(rtv), 0);
        var rd = D12TargetDesc { format: x[0].format, dim: 4, u: [u32.wrap(l), 0, 0, 0] };
        if layered { rd = D12TargetDesc { format: x[0].format, dim: 5, u: [u32.wrap(l), u32.wrap(k), 1, 0] }; }
        let DevCreateViewDesc12 crv = com(d[0].device, 20);
        crv(d[0].device, x[0].res, mem.cast<u8>(mem.addr(rd)), d12SlotCpu(mem.addr(d[0].rtvs), rtv));
        d12SubBarrier(d, x[0].res, u32.wrap(sub), ST_SHADER_READ, ST_RENDER_TARGET);
        // a placed render target is initialized before it is drawn into
        var region = D12DiscardRegion { nrects: 0, rects: mem.null<d3d11.Rect>(), first: u32.wrap(sub), count: 1 };
        let ListDiscard discard = com(list, 51);
        discard(list, x[0].res, mem.addr(region));
        var target = d12SlotCpu(mem.addr(d[0].rtvs), rtv);
        st(list, 1, mem.addr(target), 0, mem.null<u64>());
        var vp = d3d11.Viewport { topLeftX: 0.0, topLeftY: 0.0, width: f32(w), height: f32(h), minDepth: 0.0, maxDepth: 1.0 };
        sv(list, 1, mem.addr(vp));
        var sc = d3d11.Rect { left: 0, top: 0, right: i32.wrap(w), bottom: i32.wrap(h) };
        ss(list, 1, mem.addr(sc));
        setTable(list, 0, d[0].viewGpu + u64(views + v) * u64(d[0].viewInc));
        draw(list, 3, 1, 0, 0);
        d12SubBarrier(d, x[0].res, u32.wrap(sub), ST_RENDER_TARGET, ST_SHADER_READ);
    }
}

// d12MipPipeline returns the mip pipeline drawing a format, making it
// (and the root signature they share: a table with t0, and a linear
// clamping static sampler s0) the first time.
fn d12MipPipeline(*DevState s, *D12 d, PixelFormat f, bool layered) : *u8 ! GfxError unsafe {
    // one per format, and per reading a Texture2D or a one-layer Texture2DArray
    let key = dxgiFormat(f) | (layered ? u32(65536) : u32(0));
    var k = 0;
    while k < D12_MIP_PSOS && !mem.isNull(d[0].mipPsos[k]) {
        if d[0].mipKeys[k] == key { return d[0].mipPsos[k]; }
        k += 1;
    }
    if k == D12_MIP_PSOS { return GfxError.Invalid("more than {D12_MIP_PSOS} mip pipelines"); }
    let dev = d[0].device;
    if mem.isNull(d[0].mipRoot) {
        var range = D12Range { kind: 0, count: 1, baseRegister: 0, space: 0, offset: 0 };
        var param = D12RootParam { kind: 0, a: 1, b: core.bitcast<u64>(mem.addr(range)), visibility: 5 };
        var smp = D12StaticSampler {
            filter: 21, u: 3, v: 3, w: 3, lodBias: 0.0, anisotropy: 1, compare: 8, border: 0, minLod: 0.0, maxLod: 3.402823e38,
            register: 0, space: 0, visibility: 5,
        };
        var rdesc = D12RootDesc { count: 1, params: mem.addr(param), staticCount: 1, statics: mem.cast<u8>(mem.addr(smp)), flags: 0 };
        var u64 ma = 0;
        var u64 mb = 0;
        d[0].mipRoot = d12MakeRoot(d, mem.addr(rdesc), ref ma, ref mb)?;
    }
    let vs = d3dCode(s, core.shader(mipVs))?;
    defer d3dFreeCode(vs);
    let fs = d3dCode(s, layered ? core.shader(mipArrayFs) : core.shader(mipFs))?;
    defer d3dFreeCode(fs);
    let noCode = D12Bytecode { code: mem.null<u8>(), size: 0 };
    var rts = [D12RtBlend { enable: 0, logicEnable: 0, src: 2, dst: 1, op: 1, srcAlpha: 2, dstAlpha: 1, opAlpha: 1, logicOp: 4, writeMask: 15 }; 8];
    var [8]u32 rtvFormats;
    rtvFormats[0] = dxgiFormat(f);
    let keep = d3dKeepStencil();
    var pd = D12PsoDesc {
        rootSig: d[0].mipRoot,
        vs: D12Bytecode { code: vs[0].code, size: vs[0].size },
        ps: D12Bytecode { code: fs[0].code, size: fs[0].size },
        ds: noCode, hs: noCode, gs: noCode,
        so: D12StreamOutput { decls: mem.null<u8>(), count: 0, strides: mem.null<u32>(), nstrides: 0, rasterized: 0 },
        blend: D12BlendDesc { alphaToCoverage: 0, independent: 0, rt: rts },
        sampleMask: 4294967295,
        raster: D12RasterDesc {
            fill: 3, cull: 1, frontCcw: 0, depthBias: 0, depthBiasClamp: 0.0, slopeBias: 0.0, depthClip: 1, multisample: 0, aaLines: 0,
            forcedSamples: 0, conservative: 0,
        },
        depth: d3d11.DepthStencilDesc {
            depthEnable: 0, depthWriteMask: u32(d3d11.DEPTH_WRITE_MASK_ZERO), depthFunc: u32(d3d11.COMPARISON_ALWAYS), stencilEnable: 0,
            stencilReadMask: 255, stencilWriteMask: 255, frontFace: keep, backFace: keep,
        },
        input: D12InputLayout { elems: mem.null<d3d11.InputElementDesc>(), count: 0 },
        stripCut: 0, topologyType: 3, numTargets: 1, rtvFormats: rtvFormats, dsvFormat: 0,
        sampleCount: 1, sampleQuality: 0, nodeMask: 0, cached: noCode, flags: 0,
    };
    var piid = iidD12Pso();
    var pso = mem.null<u8>();
    let DevCreatePso cp = com(dev, 10);
    let h = cp(dev, mem.addr(pd), mem.addr(piid), mem.addr(pso));
    if h < 0 { return GfxError.Failed("CreateGraphicsPipelineState (mip generation, {f}) failed ({hr(h)})"); }
    d[0].mipPsos[k] = pso;
    d[0].mipKeys[k] = key;
    pso
}

// d12MakeRoot serializes a root signature, mixes its bytes into (hashA, hashB), and makes it.
fn d12MakeRoot(*D12 d, *D12RootDesc rdesc, ref u64 hashA, ref u64 hashB) : *u8 ! GfxError unsafe {
    var blob = mem.null<u8>();
    var errs = mem.null<u8>();
    let h0 = d[0].serializeRoot(rdesc, 1, mem.addr(blob), mem.addr(errs));
    if h0 < 0 {
        var msg = "";
        if !mem.isNull(errs) {
            let BlobPointer bp = com(errs, 3);
            let BlobSize bs = com(errs, 4);
            msg = core.strFromBytes(bp(errs), int(bs(errs)));
            release(errs);
        }
        return GfxError.Failed("D3D12SerializeRootSignature failed ({hr(h0)}): {msg}");
    }
    release(errs);
    let BlobPointer bp = com(blob, 3);
    let BlobSize bs = com(blob, 4);
    let p = bp(blob);
    let n = bs(blob);
    d12HashU64(ref hashA, ref hashB, n);
    d12HashBytes(ref hashA, ref hashB, p, int(n));
    var riid = iidD12Root();
    var root = mem.null<u8>();
    let DevCreateRoot cr = com(d[0].device, 16);
    let h1 = cr(d[0].device, 0, p, n, mem.addr(riid), mem.addr(root));
    release(blob);
    if h1 < 0 { return GfxError.Failed("CreateRootSignature failed ({hr(h1)})"); }
    root
}

fn d12DropImage(*DevState s, *ImageObj o) unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Img>(o[0].be);
    d12DoomObj(d, x[0].res);
    d12DoomPlace(d, x[0].place);
    if x[0].srv >= 0 { d12Doom(d, DOOM12_CPU_VIEW, u64(x[0].srv), 0); }
    if x[0].uav >= 0 { d12Doom(d, DOOM12_CPU_VIEW, u64(x[0].uav), 0); }
    if x[0].rtv >= 0 { d12Doom(d, DOOM12_RTV, u64(x[0].rtv), 0); }
    if x[0].dsv >= 0 { d12Doom(d, DOOM12_DSV, u64(x[0].dsv), 0); }
    if !mem.isNull(x[0].lviews) {
        let kind = isDepth(o[0].format) ? DOOM12_DSV : DOOM12_RTV;
        for k in 0..x[0].layers { d12Doom(d, kind, u64(x[0].lviews[k]), 0); }
        d12Doom(d, DOOM12_FREE, core.bitcast<u64>(x[0].lviews), 0);
    }
    d12Doom(d, DOOM12_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn d12ReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    let d = d12State(s);
    if d[0].acquired { return GfxError.Invalid("readImage after a pass into the window: commit() first"); }
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    let x = mem.cast<D12Img>(o[0].be);
    let w = o[0].width;
    let h = o[0].height;
    let row = rowBytes(o[0].format, w);
    let pitch = (row + 255) & -256;
    // each layer's footprint at a 512-byte placement
    let stride = (pitch * h + 511) & -512;
    let layers = o[0].layers;
    let rb = d12Resource(d, 3, d12BufferDesc(stride * layers), ST_COPY_DEST, mem.null<D12ClearValue>())?;
    defer release(rb);
    d12Frame(d);
    let ListCopyTexture ct = com(d[0].list, 16);
    for k in 0..layers {
        let sub = u32.wrap(k * x[0].levels);
        d12SubBarrier(d, x[0].res, sub, ST_SHADER_READ, ST_COPY_SOURCE);
        var dst = D12CopyLoc {
            res: rb, kind: 1, offset: u64(k * stride), format: x[0].format, width: u32.wrap(w), height: u32.wrap(h), depth: 1, rowPitch: u32.wrap(pitch),
        };
        var src = D12CopyLoc { res: x[0].res, kind: 0, offset: u64(sub), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
        ct(d[0].list, mem.addr(dst), 0, 0, 0, mem.addr(src), mem.null<u8>());
        d12SubBarrier(d, x[0].res, sub, ST_COPY_SOURCE, ST_SHADER_READ);
    }
    d12Submit(d);
    d12WaitValue(d, d[0].fenceValue);
    var p = mem.null<u8>();
    let ResMap map = com(rb, 8);
    let hres = map(rb, 0, mem.null<u8>(), mem.addr(p));
    if hres < 0 { return GfxError.Failed("Map (readback) failed ({hr(hres)})"); }
    var out = List<u8>.withCapacity(row * h * layers);
    for k in 0..layers {
        for y in 0..h {
            let r = mem.offset(p, k * stride + y * pitch);
            for i in 0..row { ref out.push(r[i]); }
        }
    }
    out
}

fn d12Sub(*D12Img x, ImageRegion r) : u32 unsafe { u32.wrap(r.level + r.layer * x[0].levels) }

fn d12UpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    let d = d12State(s);
    d12Frame(d);
    let x = mem.cast<D12Img>(o[0].be);
    let row = rowBytes(o[0].format, r.width);
    let rows = rowCount(o[0].format, r.height);
    let pitch = (row + 255) & -256;
    var src = mem.null<u8>();
    let off = d12Stage(d, pitch * rows, ref src);
    let base = mem.offset(d[0].upload[d[0].slot].map, off);
    for y in 0..rows { mem.copy(mem.offset(base, y * pitch), mem.offset(data.data(), y * row), row); }
    let sub = d12Sub(x, r);
    d12SubBarrier(d, x[0].res, sub, ST_SHADER_READ, ST_COPY_DEST);
    var dst = D12CopyLoc { res: x[0].res, kind: 0, offset: u64(sub), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
    var from = D12CopyLoc {
        res: src, kind: 1, offset: u64(off), format: x[0].format, width: u32.wrap(wholeBlocks(o[0].format, r.width)), height: u32.wrap(wholeBlocks(o[0].format, r.height)),
        depth: 1, rowPitch: u32.wrap(pitch),
    };
    let ListCopyTexture ct = com(d[0].list, 16);
    ct(d[0].list, mem.addr(dst), u32.wrap(r.x), u32.wrap(r.y), 0, mem.addr(from), mem.null<u8>());
    d12SubBarrier(d, x[0].res, sub, ST_COPY_DEST, ST_SHADER_READ);
}

fn d12CopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    let d = d12State(s);
    d12Frame(d);
    let x = mem.cast<D12Img>(a[0].be);
    let y = mem.cast<D12Img>(b[0].be);
    let ss = d12Sub(x, r);
    let ds = d12Sub(y, t);
    // a depth image that nothing samples rests as a depth target
    let depth = isDepth(a[0].format);
    let u32 ra = depth ? x[0].rest : ST_SHADER_READ;
    let u32 rb = depth ? y[0].rest : ST_SHADER_READ;
    d12SubBarrier(d, x[0].res, ss, ra, ST_COPY_SOURCE);
    d12SubBarrier(d, y[0].res, ds, rb, ST_COPY_DEST);
    var dst = D12CopyLoc { res: y[0].res, kind: 0, offset: u64(ds), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
    var src = D12CopyLoc { res: x[0].res, kind: 0, offset: u64(ss), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
    var box = d3dRegionBox(a[0].format, r);
    let ListCopyTexture ct = com(d[0].list, 16);
    if depth {
        // whole, without a box; the stencil is a plane of its own, whose
        // subresources follow the depth's
        ct(d[0].list, mem.addr(dst), 0, 0, 0, mem.addr(src), mem.null<u8>());
        if a[0].format == PixelFormat.Depth24Stencil8 {
            let sp = ss + u32.wrap(x[0].levels * a[0].layers);
            let dp = ds + u32.wrap(y[0].levels * b[0].layers);
            d12SubBarrier(d, x[0].res, sp, ra, ST_COPY_SOURCE);
            d12SubBarrier(d, y[0].res, dp, rb, ST_COPY_DEST);
            src.offset = u64(sp);
            dst.offset = u64(dp);
            ct(d[0].list, mem.addr(dst), 0, 0, 0, mem.addr(src), mem.null<u8>());
            d12SubBarrier(d, x[0].res, sp, ST_COPY_SOURCE, ra);
            d12SubBarrier(d, y[0].res, dp, ST_COPY_DEST, rb);
        }
    } else {
        ct(d[0].list, mem.addr(dst), u32.wrap(t.x), u32.wrap(t.y), 0, mem.addr(src), mem.cast<u8>(mem.addr(box)));
    }
    d12SubBarrier(d, x[0].res, ss, ST_COPY_SOURCE, ra);
    d12SubBarrier(d, y[0].res, ds, ST_COPY_DEST, rb);
}

// D12Readback is a readback: a readback-heap buffer the copy goes into
// (rows of row bytes at pitch), filled once the fence reaches value; or
// the bytes themselves when they were on the CPU already.
struct D12Readback {
    *u8 res;
    u64 value;
    int row;
    int rows;
    int pitch;
    *u8 bytes;
}

fn d12NewReadback(ref ReadbackObj rb, D12Readback x) unsafe {
    let p = mem.cast<D12Readback>(calloc(1, sizeof(D12Readback)));
    p[0] = x;
    rb.be = mem.cast<u8>(p);
}

fn d12ReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Img>(o[0].be);
    let row = rowBytes(o[0].format, r.width);
    let rows = rowCount(o[0].format, r.height);
    let pitch = (row + 255) & -256;
    let res = d12Resource(d, 3, d12BufferDesc(pitch * rows), ST_COPY_DEST, mem.null<D12ClearValue>())?;
    d12Frame(d);
    let sub = d12Sub(x, r);
    d12SubBarrier(d, x[0].res, sub, ST_SHADER_READ, ST_COPY_SOURCE);
    var dst = D12CopyLoc {
        res: res, kind: 1, offset: 0, format: x[0].format, width: u32.wrap(wholeBlocks(o[0].format, r.width)), height: u32.wrap(wholeBlocks(o[0].format, r.height)),
        depth: 1, rowPitch: u32.wrap(pitch),
    };
    var src = D12CopyLoc { res: x[0].res, kind: 0, offset: u64(sub), format: 0, width: 0, height: 0, depth: 0, rowPitch: 0 };
    var box = d3dRegionBox(o[0].format, r);
    let ListCopyTexture ct = com(d[0].list, 16);
    ct(d[0].list, mem.addr(dst), 0, 0, 0, mem.addr(src), mem.cast<u8>(mem.addr(box)));
    d12SubBarrier(d, x[0].res, sub, ST_COPY_SOURCE, ST_SHADER_READ);
    d12NewReadback(ref rb, D12Readback { res: res, value: d[0].fenceValue + 1, row: row, rows: rows, pitch: pitch, bytes: mem.null<u8>() });
}

fn d12ReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    let d = d12State(s);
    let b = mem.cast<D12Buf>(o[0].be);
    if o[0].dynamic {
        // the GPU only reads dynamic buffers: their bytes are the last update's
        let bytes = calloc(n, 1);
        mem.copy(bytes, mem.offset(b[0].copies[b[0].active].map, offset), n);
        d12NewReadback(ref rb, D12Readback { res: mem.null<u8>(), value: 0, row: n, rows: 1, pitch: n, bytes: bytes });
        return;
    }
    let res = d12Resource(d, 3, d12BufferDesc(n), ST_COPY_DEST, mem.null<D12ClearValue>())?;
    d12Frame(d);
    let was = b[0].state;
    d12BufState(d, b, ST_COPY_SOURCE);
    let ListCopyBuffer cb = com(d[0].list, 15);
    cb(d[0].list, res, 0, b[0].copies[0].res, u64(offset), u64(n));
    d12BufState(d, b, was);
    d12NewReadback(ref rb, D12Readback { res: res, value: d[0].fenceValue + 1, row: n, rows: 1, pitch: n, bytes: mem.null<u8>() });
}

fn d12Finish(*DevState s) : void ! GfxError unsafe {
    let d = d12State(s);
    if d[0].open {
        if d[0].acquired { return GfxError.Invalid("reading back after a pass into the window: commit() first"); }
        d12Submit(d);
    }
    d12WaitValue(d, d[0].fenceValue);
}

fn d12ReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Readback>(o[0].be);
    if mem.isNull(x[0].res) { return true; }
    if x[0].value > d[0].fenceValue { return false; }
    let ComGetU64 done = com(d[0].fence, 8);
    done(d[0].fence) >= x[0].value
}

fn d12ReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Readback>(o[0].be);
    var out = List<u8>.withCapacity(o[0].size);
    if mem.isNull(x[0].res) {
        for k in 0..o[0].size { ref out.push(x[0].bytes[k]); }
        return out;
    }
    if x[0].value > d[0].fenceValue { return GfxError.Invalid("takeReadback before the frame that copies it is committed: commit() first"); }
    d12WaitValue(d, x[0].value);
    var p = mem.null<u8>();
    let ResMap map = com(x[0].res, 8);
    let h = map(x[0].res, 0, mem.null<u8>(), mem.addr(p));
    if h < 0 { return GfxError.Failed("Map (readback) failed ({hr(h)})"); }
    for y in 0..x[0].rows {
        let r = mem.offset(p, y * x[0].pitch);
        for i in 0..x[0].row { ref out.push(r[i]); }
    }
    out
}

fn d12DropReadback(*DevState s, *ReadbackObj o) unsafe {
    let d = d12State(s);
    let x = mem.cast<D12Readback>(o[0].be);
    if !mem.isNull(x[0].res) { d12DoomObj(d, x[0].res); }
    if !mem.isNull(x[0].bytes) { free(x[0].bytes); }
    free(o[0].be);
}

fn d12Supports(*DevState s, PixelFormat f, bool target) : bool unsafe {
    let d = d12State(s);
    // D3D12_FEATURE_DATA_FORMAT_SUPPORT: format, Support1, Support2
    var [3]u32 q;
    q[0] = dxgiFormat(f);
    let DevFeature cf = com(d[0].device, 13);
    // D3D12_FEATURE_FORMAT_SUPPORT is 3 (2 is FEATURE_LEVELS, whose data is
    // 24 bytes: the call failed for every format)
    if cf(d[0].device, 3, mem.cast<u8>(mem.addr(q)), 12) < 0 { return false; }
    let want = d3dFormatWant(f, target);
    (q[1] & want) == want
}

fn d12Sampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let d = d12State(s);
    var desc = d3dSamplerDesc(o.desc);
    let slot = d12Slot(mem.addr(d[0].cpuSamplers));
    let DevCreateSampler12 cs = com(d[0].device, 22);
    cs(d[0].device, mem.addr(desc), d12SlotCpu(mem.addr(d[0].cpuSamplers), slot));
    o.be = core.bitcast<*u8>(u64(slot + 1));
}

fn d12SamplerSlot(*SamplerObj o) : int unsafe { int(core.bitcast<u64>(o[0].be)) - 1 }

fn d12DropSampler(*DevState s, *SamplerObj o) unsafe {
    d12Doom(d12State(s), DOOM12_CPU_SAMPLER, u64(d12SamplerSlot(o)), 0);
}

fn d12Shader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe { d3dShader(s, ref o) }
fn d12DropShader(*DevState s, *ShaderObj o) unsafe {
    let d = d12State(s);
    // the blob (if any) and the D3DCode, after the GPU is done with them
    d12DoomObj(d, mem.cast<D3DCode>(o[0].be)[0].blob);
    d12Doom(d, DOOM12_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn d12Pipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let d = d12State(s);
    let dev = d[0].device;
    let desc = o.desc;
    let p = mem.cast<D12Pipe>(calloc(1, sizeof(D12Pipe)));
    defer if mem.isNull(o.be) {
        release(p[0].root);
        release(p[0].pso);
        free(mem.cast<u8>(p));
    }
    p[0].compute = o.compute;

    // the root signature: a CBV per uniform block, an SRV or UAV per
    // storage buffer, then per stage a table of textures (a range per
    // texture, at its register and its slot's place in the bindings'
    // run; a storage image's UAV range at D12_UAV_BASE past it) and one
    // of samplers
    var [40]D12RootParam params;
    var [64]D12Range ranges;
    var np = 0;
    for k in 0..o.nuniforms {
        let u = o.uniforms[k];
        params[np] = D12RootParam { kind: 2, a: u64(u.hlsl), b: 0, visibility: d12Visibility(o, u.stage) };
        p[0].cbParam[k] = np;
        np += 1;
    }
    for k in 0..o.nstorage {
        let st = o.storage[k];
        params[np] = D12RootParam { kind: st.write ? 4 : 3, a: u64(st.hlsl), b: 0, visibility: d12Visibility(o, st.stage) };
        p[0].stParam[k] = np;
        np += 1;
    }
    var nr = 0;
    for stage in 0..2 {
        p[0].texParam[stage] = -1;
        p[0].smpParam[stage] = -1;
        if stage >= o.stageCount() { continue; }
        let code = o.stageCode(stage);
        let first = nr;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            if b.kind == ShaderBindingKind.Texture {
                ranges[nr] = D12Range { kind: 0, count: 1, baseRegister: u32.wrap(b.hlsl), space: 0, offset: u32.wrap(b.slot) };
                nr += 1;
            } else if b.kind == ShaderBindingKind.StorageImage {
                ranges[nr] = D12Range { kind: 1, count: 1, baseRegister: u32.wrap(b.hlsl), space: 0, offset: u32.wrap(D12_UAV_BASE + int(b.slot)) };
                nr += 1;
            }
        }
        if nr > first {
            params[np] = D12RootParam {
                kind: 0, a: u64(nr - first), b: core.bitcast<u64>(mem.offset(mem.cast<D12Range>(mem.addr(ranges)), first)), visibility: d12Visibility(o, stage),
            };
            p[0].texParam[stage] = np;
            np += 1;
        }
        var nsmp = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            if b.kind == ShaderBindingKind.Sampler && int(b.hlsl) + 1 > nsmp { nsmp = int(b.hlsl) + 1; }
        }
        if nsmp > 0 {
            ranges[nr] = D12Range { kind: 3, count: u32.wrap(nsmp), baseRegister: 0, space: 0, offset: 0 };
            params[np] = D12RootParam { kind: 0, a: 1, b: core.bitcast<u64>(mem.offset(mem.cast<D12Range>(mem.addr(ranges)), nr)), visibility: d12Visibility(o, stage) };
            p[0].smpParam[stage] = np;
            np += 1;
            nr += 1;
        }
    }
    var rdesc = D12RootDesc {
        count: u32.wrap(np), params: mem.cast<D12RootParam>(mem.addr(params)), staticCount: 0, statics: mem.null<u8>(), flags: o.compute ? 0 : 1,
    };
    var u64 hashA = 14695981039346656037;
    var u64 hashB = 11400714819323198485;
    d12HashU64(ref hashA, ref hashB, o.compute ? 1 : 2);
    d12HashU64(ref hashA, ref hashB, d[0].adapterKey);
    p[0].root = d12MakeRoot(d, mem.addr(rdesc), ref hashA, ref hashB)?;

    if o.compute {
        let cs = mem.cast<D3DCode>(s[0].shaders.get(o.vs.id)[0].be);
        d12HashU64(ref hashA, ref hashB, cs[0].size);
        d12HashBytes(ref hashA, ref hashB, cs[0].code, int(cs[0].size));
        let noCode = D12Bytecode { code: mem.null<u8>(), size: 0 };
        var cd = D12ComputePsoDesc { rootSig: p[0].root, cs: D12Bytecode { code: cs[0].code, size: cs[0].size }, nodeMask: 0, cached: noCode, flags: 0 };
        var piid = iidD12Pso();
        let DevCreateComputePso ccp = com(dev, 11);
        let cachePath = d12PsoCachePath(hashA, hashB);
        let cachedBytes = cachePath != "" ? d12PsoCacheRead(cachePath) : List<u8>();
        var fromCache = cachedBytes.len() > 0;
        if fromCache {
            cd.cached = D12Bytecode { code: cachedBytes.asSlice().data(), size: u64(cachedBytes.len()) };
        }
        var h = ccp(dev, mem.addr(cd), mem.addr(piid), mem.addr(p[0].pso));
        if h < 0 && fromCache {
            fromCache = false;
            cd.cached = noCode;
            h = ccp(dev, mem.addr(cd), mem.addr(piid), mem.addr(p[0].pso));
        }
        if h < 0 { return GfxError.Failed("CreateComputePipelineState ({desc.vertex.name}) failed ({hr(h)})"); }
        if !fromCache && cachePath != "" { d12PsoCacheWrite(cachePath, p[0].pso); }
        o.be = mem.cast<u8>(p);
        return;
    }

    let vs = mem.cast<D3DCode>(s[0].shaders.get(o.vs.id)[0].be);
    let fs = mem.cast<D3DCode>(s[0].shaders.get(o.fs.id)[0].be);
    var [16]d3d11.InputElementDesc elems;
    let ne = d3dInputLayout(desc.vertex, mem.cast<d3d11.InputElementDesc>(mem.addr(elems)));
    var rts = [D12RtBlend { enable: 0, logicEnable: 0, src: 2, dst: 1, op: 1, srcAlpha: 2, dstAlpha: 1, opAlpha: 1, logicOp: 4, writeMask: 15 }; 8];
    var [8]u32 rtvFormats;
    for t in 0..o.ntargets {
        let rb = d3dBlendDesc(o.targets[t]);
        rts[t] = D12RtBlend {
            enable: rb.blendEnable, logicEnable: 0, src: rb.srcBlend, dst: rb.destBlend, op: rb.blendOp, srcAlpha: rb.srcBlendAlpha,
            dstAlpha: rb.destBlendAlpha, opAlpha: rb.blendOpAlpha, logicOp: 4, writeMask: rb.renderTargetWriteMask,
        };
        rtvFormats[t] = dxgiFormat(o.targets[t].format);
    }
    let noCode = D12Bytecode { code: mem.null<u8>(), size: 0 };
    var pd = D12PsoDesc {
        rootSig: p[0].root,
        vs: D12Bytecode { code: vs[0].code, size: vs[0].size },
        ps: D12Bytecode { code: fs[0].code, size: fs[0].size },
        ds: noCode, hs: noCode, gs: noCode,
        so: D12StreamOutput { decls: mem.null<u8>(), count: 0, strides: mem.null<u32>(), nstrides: 0, rasterized: 0 },
        blend: D12BlendDesc { alphaToCoverage: desc.alphaToCoverage ? 1 : 0, independent: o.ntargets > 1 ? 1 : 0, rt: rts },
        sampleMask: 4294967295,
        raster: D12RasterDesc {
            fill: 3, cull: match desc.cull { None => 1, Front => 2, Back => 3 }, frontCcw: desc.frontFace == Winding.Ccw ? 1 : 0,
            depthBias: d3dDepthBias(desc), depthBiasClamp: desc.depthBiasClamp, slopeBias: desc.depthBiasSlope, depthClip: 1,
            multisample: desc.samples > 1 ? 1 : 0, aaLines: 0,
            forcedSamples: 0, conservative: 0,
        },
        depth: d3dDepthDesc(desc),
        input: D12InputLayout { elems: mem.cast<d3d11.InputElementDesc>(mem.addr(elems)), count: u32.wrap(ne) },
        stripCut: 0,
        topologyType: match desc.primitive { Points => 1, Lines => 2, LineStrip => 2, Triangles => 3, TriangleStrip => 3 },
        numTargets: u32.wrap(o.ntargets), rtvFormats: rtvFormats,
        dsvFormat: desc.depthFormat == PixelFormat.None ? 0 : dxgiFormat(desc.depthFormat),
        sampleCount: u32.wrap(desc.samples), sampleQuality: 0, nodeMask: 0, cached: noCode, flags: 0,
    };
    d12HashGraphicsPso(ref hashA, ref hashB, mem.addr(pd));
    let cachePath = d12PsoCachePath(hashA, hashB);
    let cachedBytes = cachePath != "" ? d12PsoCacheRead(cachePath) : List<u8>();
    var fromCache = cachedBytes.len() > 0;
    if fromCache {
        pd.cached = D12Bytecode { code: cachedBytes.asSlice().data(), size: u64(cachedBytes.len()) };
    }
    var piid = iidD12Pso();
    let DevCreatePso cp = com(dev, 10);
    var h2 = cp(dev, mem.addr(pd), mem.addr(piid), mem.addr(p[0].pso));
    if h2 < 0 && fromCache {
        fromCache = false;
        pd.cached = noCode;
        h2 = cp(dev, mem.addr(pd), mem.addr(piid), mem.addr(p[0].pso));
    }
    if h2 < 0 { return GfxError.Failed("CreateGraphicsPipelineState ({desc.vertex.name}, {desc.fragment.name}) failed ({hr(h2)})"); }
    if !fromCache && cachePath != "" { d12PsoCacheWrite(cachePath, p[0].pso); }
    p[0].topology = d3dTopology(desc.primitive);
    p[0].indexFormat = desc.indexType == IndexType.U16 ? 57 : 42;
    p[0].nbuffers = int(desc.vertex.bufferCount);
    for i in 0..p[0].nbuffers { p[0].strides[i] = u32.wrap(desc.vertex.buffers[i].stride); }
    o.be = mem.cast<u8>(p);
}

// ---------------------------------------------------------------- PSO cache

fn d12AdapterKey(u32 vendor, u32 devId, u32 subSys, u32 rev) : u64 {
    var u64 k = 14695981039346656037;
    k = (k ^ u64(vendor)) * 1099511628211;
    k = (k ^ u64(devId)) * 1099511628211;
    k = (k ^ u64(subSys)) * 1099511628211;
    k = (k ^ u64(rev)) * 1099511628211;
    k
}

fn d12HashBytes(ref u64 a, ref u64 b, *u8 p, int n) unsafe {
    for i in 0..n {
        let x = u64(p[i]);
        a = (a ^ x) * 1099511628211;
        b = (b ^ (x + 1)) * 1099511628211;
        b ^= b >> 33;
    }
}

fn d12HashU64(ref u64 a, ref u64 b, u64 v) unsafe {
    var x = v;
    d12HashBytes(ref a, ref b, mem.cast<u8>(mem.addr(x)), 8);
}

fn d12HashU32(ref u64 a, ref u64 b, u32 v) unsafe {
    var x = v;
    d12HashBytes(ref a, ref b, mem.cast<u8>(mem.addr(x)), 4);
}

fn d12HashGraphicsPso(ref u64 a, ref u64 b, *D12PsoDesc pd) unsafe {
    d12HashU64(ref a, ref b, pd[0].vs.size);
    d12HashBytes(ref a, ref b, pd[0].vs.code, int(pd[0].vs.size));
    d12HashU64(ref a, ref b, pd[0].ps.size);
    d12HashBytes(ref a, ref b, pd[0].ps.code, int(pd[0].ps.size));
    d12HashU32(ref a, ref b, u32.wrap(pd[0].blend.alphaToCoverage));
    d12HashU32(ref a, ref b, u32.wrap(pd[0].blend.independent));
    d12HashU32(ref a, ref b, pd[0].numTargets);
    for t in 0..int(pd[0].numTargets) {
        let rt = pd[0].blend.rt[t];
        d12HashU32(ref a, ref b, u32.wrap(rt.enable));
        d12HashU32(ref a, ref b, rt.src);
        d12HashU32(ref a, ref b, rt.dst);
        d12HashU32(ref a, ref b, rt.op);
        d12HashU32(ref a, ref b, rt.srcAlpha);
        d12HashU32(ref a, ref b, rt.dstAlpha);
        d12HashU32(ref a, ref b, rt.opAlpha);
        d12HashU32(ref a, ref b, u32(rt.writeMask));
        d12HashU32(ref a, ref b, pd[0].rtvFormats[t]);
    }
    d12HashU32(ref a, ref b, pd[0].sampleMask);
    let r = pd[0].raster;
    d12HashU32(ref a, ref b, r.fill);
    d12HashU32(ref a, ref b, r.cull);
    d12HashU32(ref a, ref b, u32.wrap(r.frontCcw));
    d12HashU32(ref a, ref b, u32.wrap(r.depthBias));
    d12HashU32(ref a, ref b, core.bitcast<u32>(r.depthBiasClamp));
    d12HashU32(ref a, ref b, core.bitcast<u32>(r.slopeBias));
    d12HashU32(ref a, ref b, u32.wrap(r.depthClip));
    d12HashU32(ref a, ref b, u32.wrap(r.multisample));
    d12HashU32(ref a, ref b, u32.wrap(r.aaLines));
    d12HashU32(ref a, ref b, r.forcedSamples);
    d12HashU32(ref a, ref b, r.conservative);
    let ds = pd[0].depth;
    d12HashU32(ref a, ref b, u32.wrap(ds.depthEnable));
    d12HashU32(ref a, ref b, ds.depthWriteMask);
    d12HashU32(ref a, ref b, ds.depthFunc);
    d12HashU32(ref a, ref b, u32.wrap(ds.stencilEnable));
    d12HashU32(ref a, ref b, u32(ds.stencilReadMask));
    d12HashU32(ref a, ref b, u32(ds.stencilWriteMask));
    d12HashU32(ref a, ref b, pd[0].input.count);
    for i in 0..int(pd[0].input.count) {
        let e = pd[0].input.elems[i];
        d12HashU32(ref a, ref b, e.semanticIndex);
        d12HashU32(ref a, ref b, e.format);
        d12HashU32(ref a, ref b, e.inputSlot);
        d12HashU32(ref a, ref b, e.alignedByteOffset);
        d12HashU32(ref a, ref b, e.inputSlotClass);
        d12HashU32(ref a, ref b, e.instanceDataStepRate);
    }
    d12HashU32(ref a, ref b, pd[0].stripCut);
    d12HashU32(ref a, ref b, pd[0].topologyType);
    d12HashU32(ref a, ref b, pd[0].dsvFormat);
    d12HashU32(ref a, ref b, pd[0].sampleCount);
    d12HashU32(ref a, ref b, pd[0].sampleQuality);
    d12HashU32(ref a, ref b, pd[0].nodeMask);
    d12HashU32(ref a, ref b, pd[0].flags);
}

fn d12PsoCachePath(u64 a, u64 b) : str {
    let dir = d3dCacheDir();
    if dir == "" { return ""; }
    "{dir}\\d12-{hex64(a)}-{hex64(b)}.pso"
}

fn d12PsoCacheRead(str path) : List<u8> unsafe {
    let raw = match fs.read(path) { Ok(data) => data, Err(_) => { return List<u8>(); } };
    if raw.len() <= 12 { return List<u8>(); }
    let s = raw.asSlice();
    let p = s.data();
    // "BIPS" + u32 length + u32 FNV-1a checksum + driver blob
    if p[0] != 66 || p[1] != 73 || p[2] != 80 || p[3] != 83 { return List<u8>(); }
    let n = int(u32(p[4]) | (u32(p[5]) << 8) | (u32(p[6]) << 16) | (u32(p[7]) << 24));
    if n <= 0 || n + 12 != raw.len() { return List<u8>(); }
    let want = u32(p[8]) | (u32(p[9]) << 8) | (u32(p[10]) << 16) | (u32(p[11]) << 24);
    let body = mem.offset(p, 12);
    if d12Fnv32(body, n) != want { return List<u8>(); }
    let buf = mem.alloc<u8>(n);
    mem.copy(buf, body, n);
    List<u8>.fromRaw(buf, n, n)
}

fn d12Fnv32(*u8 p, int n) : u32 unsafe {
    var u32 h = 2166136261;
    for i in 0..n {
        h = (h ^ u32(p[i])) * 16777619;
    }
    h
}

// d12PsoCacheWrite extracts a PSO's cached driver blob and writes it
// atomically to disk. Failing is only a miss on the next run.
fn d12PsoCacheWrite(str path, *u8 pso) unsafe {
    var blob = mem.null<u8>();
    let PsoGetCachedBlob gcb = com(pso, 8);
    if gcb(pso, mem.addr(blob)) < 0 || mem.isNull(blob) { return; }
    defer release(blob);
    let BlobPointer bp = com(blob, 3);
    let BlobSize bs = com(blob, 4);
    let p = bp(blob);
    let n = int(bs(blob));
    if n <= 0 { return; }
    let sum = d12Fnv32(p, n);
    let un = u32.wrap(n);
    var [12]u8 hdr;
    hdr[0] = 66;
    hdr[1] = 73;
    hdr[2] = 80;
    hdr[3] = 83;
    hdr[4] = u8(un & 255);
    hdr[5] = u8((un >> 8) & 255);
    hdr[6] = u8((un >> 16) & 255);
    hdr[7] = u8((un >> 24) & 255);
    hdr[8] = u8(sum & 255);
    hdr[9] = u8((sum >> 8) & 255);
    hdr[10] = u8((sum >> 16) & 255);
    hdr[11] = u8((sum >> 24) & 255);
    let tmp = "{path}.{GetCurrentProcessId()}.tmp";
    var f = match fs.open(tmp, .write) { Ok(f) => f, Err(_) => { return; } };
    let werr = (ref f.writeRaw(mem.cast<u8>(mem.addr(hdr)), 12)).isErr() || (ref f.writeRaw(p, n)).isErr();
    ref f.close();
    if werr {
        match fs.remove(tmp) { Ok(_) => {}, Err(_) => {} }
        return;
    }
    if fs.rename(tmp, path).isErr() {
        match fs.remove(tmp) { Ok(_) => {}, Err(_) => {} }
    }
}

// d12Visibility is the root parameter visibility of a stage's bindings:
// ALL for compute, else VERTEX or PIXEL.
fn d12Visibility(view PipelineObj o, int stage) : u32 { o.compute ? 0 : stage == 0 ? 1 : 5 }

fn d12DropPipeline(*DevState s, *PipelineObj o) unsafe {
    let d = d12State(s);
    let p = mem.cast<D12Pipe>(o[0].be);
    d12DoomObj(d, p[0].pso);
    d12DoomObj(d, p[0].root);
    d12Doom(d, DOOM12_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn d12Bindings(*DevState s, ref BindingsObj o) : void ! GfxError unsafe {
    let d = d12State(s);
    let b = mem.cast<D12Bind>(calloc(1, sizeof(D12Bind)));
    // the images' SRVs, and storage images' UAVs D12_UAV_BASE after them
    var storage = false;
    for k in 0..o.nimages {
        if s[0].images.get(o.images[k].id)[0].storage { storage = true; }
    }
    b[0].nviews = storage ? D12_UAV_BASE + o.nimages : o.nimages;
    b[0].nsamplers = o.nsamplers;
    let DevCopySimple copy = com(d[0].device, 24);
    if o.nimages > 0 {
        b[0].views = d12Run(ref d[0].freeViews, ref d[0].viewNext, D12_VIEWS, b[0].nviews);
        for k in 0..o.nimages {
            let io = s[0].images.get(o.images[k].id);
            let x = mem.cast<D12Img>(io[0].be);
            copy(d[0].device, 1, d[0].viewCpu + u64(b[0].views + k) * u64(d[0].viewInc), d12SlotCpu(mem.addr(d[0].cpuViews), x[0].srv), 0);
            if x[0].uav >= 0 {
                copy(d[0].device, 1, d[0].viewCpu + u64(b[0].views + D12_UAV_BASE + k) * u64(d[0].viewInc), d12SlotCpu(mem.addr(d[0].cpuViews), x[0].uav), 0);
            }
        }
    }
    if o.nsamplers > 0 {
        b[0].samplers = d12Run(ref d[0].freeSamplers, ref d[0].samplerNext, D12_SAMPLERS, o.nsamplers);
        for k in 0..o.nsamplers {
            let so = s[0].samplers.get(o.samplers[k].id);
            copy(d[0].device, 1, d[0].samplerCpu + u64(b[0].samplers + k) * u64(d[0].samplerInc),
                d12SlotCpu(mem.addr(d[0].cpuSamplers), d12SamplerSlot(so)), 1);
        }
    }
    o.be = mem.cast<u8>(b);
}

fn d12DropBindings(*DevState s, *BindingsObj o) unsafe {
    let d = d12State(s);
    let b = mem.cast<D12Bind>(o[0].be);
    if b[0].nviews > 0 { d12Doom(d, DOOM12_VIEW, u64(b[0].views), u64(b[0].nviews)); }
    if b[0].nsamplers > 0 { d12Doom(d, DOOM12_SAMPLER, u64(b[0].samplers), u64(b[0].nsamplers)); }
    d12Doom(d, DOOM12_FREE, core.bitcast<u64>(o[0].be), 0);
}

// ---------------------------------------------------------------- passes

fn d12Begin(*DevState s, ref PassRec rec) : bool unsafe {
    let d = d12State(s);
    d12Frame(d);
    if rec.compute || rec.colors[0].id != 0 || rec.desc.depth.id != 0 || d[0].acquired { return true; }
    if s[0].resized && s[0].width > 0 && s[0].height > 0 {
        d12Idle(d);
        d12DropTargets(d);
        let dxgi.ResizeBuffersFn rs = com(d[0].swap, dxgi.IDXGISWAPCHAIN_RESIZEBUFFERS);
        // a failed resize (or its targets) is tried again next frame: the
        // back buffers are gone, so nothing may draw to them until then
        if rs(d[0].swap, 0, u32.wrap(s[0].width), u32.wrap(s[0].height), 0, d[0].swapFlags) < 0 { return false; }
        match d12Targets(s, d) {
            Ok => {},
            Err(e) => {
                d12DropTargets(d);
                return false;
            },
        }
        s[0].resized = false;
    }
    if mem.isNull(d[0].backBuffers[0]) {
        s[0].resized = true;
        return false;
    }
    let dxgi.GetCurrentBackBufferIndexFn idx = com(d[0].swap, dxgi.IDXGISWAPCHAIN3_GETCURRENTBACKBUFFERINDEX);
    d[0].backIndex = idx(d[0].swap);
    d[0].acquired = true;
    d[0].swapUsed = false;
    true
}

fn d12End(*DevState s, *PassRec rec) unsafe {
    let d = d12State(s);
    let desc = rec[0].desc;

    let need = passUniformBytes(s, rec);
    if d[0].ringUsed + need > d[0].ringRegion { d12GrowRing(d, d[0].ringUsed + need).expect("gfx: D3D12 uniform ring"); }
    if rec[0].compute {
        var at = d[0].ringUsed;
        // as if a dispatch came before: a UAV barrier orders this pass's
        // first dispatch after an earlier compute pass's writes
        var dispatched = true;
        for k in 0..passStreams(rec) {
            let e = passStream(s, rec, k);
            d12Replay(s, d, d[0].list, rec, e, at, ref dispatched);
            at += e[0].uniformBytes;
        }
        d[0].ringUsed = at;
        d12RestImages(s, d, rec);
        return;
    }
    // storage buffers the pass's bindings name, in a state draws read
    d12ReadStates(s, d, rec);

    var [8]u64 rtvs;      // the color targets' views
    var nrtv = 0;
    var u64 dsv = 0;
    var [8]*u8 targets;
    var target = mem.null<u8>();
    var targetRests = false;
    var resolveFrom = mem.null<u8>();
    var resolveTo = mem.null<u8>();
    var u32 resolveFormat = 0;
    var u32 resolveRest = ST_SHADER_READ;
    if rec[0].colors[0].id != 0 {
        nrtv = rec[0].ncolors;
        for k in 0..nrtv {
            let io = s[0].images.get(rec[0].colors[k].id);
            let x = mem.cast<D12Img>(io[0].be);
            targets[k] = x[0].res;
            rtvs[k] = d12TargetView(d, io, desc, false);
            targetRests = x[0].samples == 1;
            if targetRests { d12Barrier(d, x[0].res, ST_SHADER_READ, ST_RENDER_TARGET); }
        }
        target = targets[0];
        if desc.resolve.id != 0 {
            let x = mem.cast<D12Img>(s[0].images.get(rec[0].colors[0].id)[0].be);
            resolveFrom = target;
            resolveTo = mem.cast<D12Img>(s[0].images.get(desc.resolve.id)[0].be)[0].res;
            resolveFormat = x[0].format;
        }
    } else if depthOnly(desc) {
        // no color target
    } else {
        let b = int(d[0].backIndex);
        let back = d[0].backBuffers[b];
        nrtv = 1;
        if s[0].samples > 1 {
            target = d[0].msaaRes;
            rtvs[0] = d12SlotCpu(mem.addr(d[0].rtvs), d[0].msaaRtv);
            resolveFrom = target;
            resolveTo = back;
            resolveFormat = 87;
            resolveRest = ST_RESOLVE_DEST;
            if !d[0].swapUsed { d12Barrier(d, back, ST_PRESENT, ST_RESOLVE_DEST); }
        } else {
            target = back;
            rtvs[0] = d12SlotCpu(mem.addr(d[0].rtvs), d[0].backRtv[b]);
            if !d[0].swapUsed { d12Barrier(d, target, ST_PRESENT, ST_RENDER_TARGET); }
        }
        d[0].swapUsed = true;
        if s[0].depth { dsv = d12SlotCpu(mem.addr(d[0].dsvs), d[0].depthDsv); }
    }
    var zres = mem.null<u8>();
    if desc.depth.id != 0 {
        let zo = s[0].images.get(desc.depth.id);
        let z = mem.cast<D12Img>(zo[0].be);
        dsv = d12TargetView(d, zo, desc, true);
        if z[0].rest == ST_SHADER_READ {
            zres = z[0].res;
            d12Barrier(d, zres, ST_SHADER_READ, ST_DEPTH_WRITE);
        }
    }
    let rtvp = mem.cast<u64>(mem.addr(rtvs));
    d12SetTargets(d[0].list, rtvp, nrtv, dsv);
    if desc.action == LoadAction.Clear {
        let ListClearRtv cl = com(d[0].list, 48);
        for k in 0..nrtv {
            var c = passClear(desc, k);
            cl(d[0].list, rtvs[k], mem.addr(c), 0, mem.null<u8>());
        }
    }
    if depthLoad(desc) == LoadAction.Clear && dsv != 0 {
        let ListClearDsv cz = com(d[0].list, 47);
        cz(d[0].list, dsv, 1, desc.clearDepth, 0, 0, mem.null<u8>());
    }
    let n = passStreams(rec);
    if s[0].parallel && n >= 2 && passDraws(s, rec) >= D12_PARALLEL_DRAWS {
        d12TranslateParallel(s, d, rec, rtvp, nrtv, dsv);
    } else {
        var at = d[0].ringUsed;
        var dispatched = false;
        for k in 0..n {
            let e = passStream(s, rec, k);
            d12Replay(s, d, d[0].list, rec, e, at, ref dispatched);
            at += e[0].uniformBytes;
        }
        d[0].ringUsed = at;
    }
    if !mem.isNull(resolveFrom) {
        d12Barrier(d, resolveFrom, ST_RENDER_TARGET, ST_RESOLVE_SOURCE);
        d12Barrier(d, resolveTo, resolveRest, ST_RESOLVE_DEST);
        let ListResolve rs = com(d[0].list, 19);
        rs(d[0].list, resolveTo, 0, resolveFrom, 0, resolveFormat);
        d12Barrier(d, resolveTo, ST_RESOLVE_DEST, resolveRest);
        d12Barrier(d, resolveFrom, ST_RESOLVE_SOURCE, ST_RENDER_TARGET);
    }
    if targetRests {
        for k in 0..nrtv { d12Barrier(d, targets[k], ST_RENDER_TARGET, ST_SHADER_READ); }
    }
    if !mem.isNull(zres) { d12Barrier(d, zres, ST_DEPTH_WRITE, ST_SHADER_READ); }
}

// d12RestImages moves the storage images a compute pass's dispatches
// wrote back to the state images rest in, after the pass.
fn d12RestImages(*DevState s, *D12 d, *PassRec rec) unsafe {
    for k in 0..passStreams(rec) {
        let e = passStream(s, rec, k);
        let words = e[0].words;
        var i = 0;
        while i < e[0].len {
            if int(words[i] & 255) == OP_BINDINGS {
                let bo = s[0].bindings.get(words[i + 1]);
                if !mem.isNull(bo) {
                    for j in 0..bo[0].nimages {
                        let io = s[0].images.get(bo[0].images[j].id);
                        if mem.isNull(io) { continue; }
                        let x = mem.cast<D12Img>(io[0].be);
                        if x[0].unordered {
                            d12Barrier(d, x[0].res, ST_UNORDERED, x[0].rest);
                            x[0].unordered = false;
                        }
                    }
                }
            }
            i += opWords(words, i);
        }
    }
}

// d12ReadStates moves the storage buffers (and storage-flagged vertex
// and index buffers) that a render pass's bindings name to the state
// draws read them in, before the pass: its streams may be recorded in
// parallel, and so do not move them themselves.
fn d12ReadStates(*DevState s, *D12 d, *PassRec rec) unsafe {
    for k in 0..passStreams(rec) {
        let e = passStream(s, rec, k);
        let words = e[0].words;
        var u32 last = 0;
        var i = 0;
        while i < e[0].len {
            if int(words[i] & 255) == OP_BINDINGS && words[i + 1] != last {
                last = words[i + 1];
                let bo = s[0].bindings.get(last);
                if !mem.isNull(bo) {
                    for j in 0..bo[0].nstorage { d12ReadState(s, d, bo[0].storage[j]); }
                    for j in 0..bo[0].nvertex { d12ReadState(s, d, bo[0].vertex[j]); }
                    if bo[0].index.id != 0 { d12ReadState(s, d, bo[0].index); }
                }
            } else if int(words[i] & 255) == OP_VERTEX_BUFFER || int(words[i] & 255) == OP_INDEX_BUFFER || int(words[i] & 255) == OP_DRAW_INDIRECT {
                d12ReadState(s, d, Buffer { id: words[i + 1] });
            }
            i += opWords(words, i);
        }
    }
}

fn d12ReadState(*DevState s, *D12 d, Buffer buf) unsafe {
    let o = s[0].buffers.get(buf.id);
    if mem.isNull(o) || o[0].dynamic || !isStorage(o[0]) { return; }
    d12BufState(d, mem.cast<D12Buf>(o[0].be), d12ReadOf(o[0]));
}

// d12ReadOf is the state a buffer is read in: every way a storage buffer
// is read, or its vertex or index state, and INDIRECT_ARGUMENT for an
// indirect one. Dynamic buffers stay in the upload heap's GENERIC_READ.
fn d12ReadOf(view BufferObj o) : u32 {
    let u32 base = isStorage(o) ? ST_STORAGE_READ : o.usage == BufferUsage.Vertex ? ST_VERTEX_CB : ST_INDEX;
    o.indirect ? base | ST_INDIRECT : base
}

// d12Signature is the command signature of ExecuteIndirect for one draw
// (kind 0), indexed draw (1) or dispatch (2), made the first time.
fn d12Signature(*D12 d, int kind) : *u8 unsafe {
    if !mem.isNull(d[0].signatures[kind]) { return d[0].signatures[kind]; }
    var arg = D12IndirectArg { kind: u32.wrap(kind), a: 0, b: 0, c: 0 };
    var desc = D12SigDesc { stride: u32.wrap(match kind { 0 => 16, 1 => 20, _ => 12 }), count: 1, args: mem.addr(arg), nodeMask: 0 };
    var iid = iidD12Signature();
    var sig = mem.null<u8>();
    let DevCreateSignature cs = com(d[0].device, 41);
    let h = cs(d[0].device, mem.addr(desc), mem.null<u8>(), mem.addr(iid), mem.addr(sig));
    if h < 0 { panic("gfx: CreateCommandSignature failed ({hr(h)})"); }
    d[0].signatures[kind] = sig;
    sig
}

// d12Indirect records ExecuteIndirect of the indirect command at w, one
// draw (or dispatch) at a time, with its arguments in the state it reads
// them in.
fn d12Indirect(*DevState s, *D12 d, *u8 list, *u32 w) unsafe {
    let o = argsBuffer(s, w);
    let x = mem.cast<D12Buf>(o[0].be);
    let dispatch = int(w[0] & 255) == OP_DISPATCH_INDIRECT;
    if dispatch && !o[0].dynamic { d12BufState(d, x, d12ReadOf(o[0])); }
    let sig = d12Signature(d, dispatch ? 2 : (w[0] & 256) != 0 ? 1 : 0);
    let res = x[0].copies[x[0].active].res;
    let ListExecuteIndirect ei = com(list, 59);
    if dispatch {
        ei(list, sig, 1, res, u64(w[2]), mem.null<u8>(), 0);
        return;
    }
    for k in 0..int(w[3]) { ei(list, sig, 1, res, u64(int(w[2]) + k * int(w[4])), mem.null<u8>(), 0); }
}

// d12TranslateParallel records each of the pass's streams into a command
// list of its own on the parallel for pool, the frame's list being split
// around them; d12Submit executes them all in order.
fn d12TranslateParallel(*DevState s, *D12 d, *PassRec rec, *u64 rtvs, int nrtv, u64 dsv) unsafe {
    let n = passStreams(rec);
    // what was recorded so far goes ahead of the streams' lists
    d12Split(d);
    // the lists for the streams, and where each one's uniforms go
    let lists = mem.alloc<*u8>(n);
    let bases = mem.alloc<int>(n);
    let first = d[0].list;
    var at = d[0].ringUsed;
    for k in 0..n {
        lists[k] = k == 0 ? first : d12Segment(d);
        bases[k] = at;
        at += passStream(s, rec, k)[0].uniformBytes;
    }
    d[0].ringUsed = at;
    parallel(chunk: 1) for k in 0..n {
        d12RecordList(s, d, rec, k, lists[k], bases[k], rtvs, nrtv, dsv);
    }
    for k in 0..n { ref d[0].pending.push(lists[k]); }
    d[0].list = d12Segment(d);
    mem.free(lists);
    mem.free(bases);
}

// d12SetTargets sets a pass's render target views (nrtv of them, from
// rtvs) and depth view (0: none).
fn d12SetTargets(*u8 list, *u64 rtvs, int nrtv, u64 dsv) unsafe {
    var ds = dsv;
    let ListSetTargets st = com(list, 46);
    st(list, u32.wrap(nrtv), nrtv > 0 ? rtvs : mem.null<u64>(), 0, dsv != 0 ? mem.addr(ds) : mem.null<u64>());
}

fn d12RecordList(*DevState s, *D12 d, *PassRec rec, int k, *u8 list, int ringAt, *u64 rtvs, int nrtv, u64 dsv) unsafe {
    d12SetTargets(list, rtvs, nrtv, dsv);
    var dispatched = false;
    d12Replay(s, d, list, rec, passStream(s, rec, k), ringAt, ref dispatched);
    let ComCallHr close = com(list, 9);
    close(list);
}

// d12Replay records a stream's commands into list, its uniform blocks into
// the ring from ringAt. In a compute pass it moves storage buffers to the
// states the dispatches use them in, with a UAV barrier between
// dispatches; render passes had theirs moved by d12ReadStates.
fn d12Replay(*DevState s, *D12 d, *u8 list, *PassRec rec, *EncState e, int ringAt, ref bool dispatched) unsafe {
    let compute = rec[0].compute;
    let w = rec[0].width;
    let h = rec[0].height;
    let ListViewports sv = com(list, 21);
    let ListScissors ss = com(list, 22);
    if !compute {
        var vp = d3d11.Viewport { topLeftX: 0.0, topLeftY: 0.0, width: f32(w), height: f32(h), minDepth: 0.0, maxDepth: 1.0 };
        sv(list, 1, mem.addr(vp));
        var sc = d3d11.Rect { left: 0, top: 0, right: i32.wrap(w), bottom: i32.wrap(h) };
        ss(list, 1, mem.addr(sc));
        var [4]f32 zero;
        let ListBlendFactor bf = com(list, 23);    // OMSetBlendFactor
        bf(list, mem.cast<f32>(mem.addr(zero)));
    }
    // graphics or compute root setters
    let ListSetCbv setCbv = com(list, compute ? 37 : 38);
    let ListSetTable setTable = com(list, compute ? 31 : 32);
    let ListSetCbv setSrv = com(list, compute ? 39 : 40);
    let ListSetCbv setUav = com(list, compute ? 41 : 42);
    let ListDraw draw = com(list, 12);
    let ListDrawIndexed drawIdx = com(list, 13);
    let ListDispatch dispatch = com(list, 14);

    var po = mem.null<PipelineObj>();
    var p = mem.null<D12Pipe>();
    var u32 pipeId = 0;
    var bo = mem.null<BindingsObj>();
    var u32 bindId = 0;
    var unifDirty = true;
    var tablesDirty = true;
    var ibDirty = true;
    var [16]u64 unif;
    var [16]int usz;          // the bytes set, by slot
    var bx = noBindings();    // the bindings with setVertexBuffer/setIndexBuffer's buffers in place
    var overridden = false;   // bo is bx
    let ring = d[0].ring.map;
    let regionBase = d[0].slot * d[0].ringRegion;
    var off = ringAt;
    var u32 query = 0;        // the query counting
    var u32 queryAt = 0;      // its index in the heap
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_BEGIN_QUERY {
            let k = queryBegin(s, mem.offset(words, i), ref query, compute, d12Occ(d, d[0].slot));
            queryAt = u32.wrap(d[0].slot * MAX_QUERY_BEGINS + k);
            let ListQuery bq = com(list, 52);
            bq(list, d[0].occHeap, 0, queryAt);         // OCCLUSION
            i += 2;
            continue;
        }
        if op == OP_END_QUERY {
            queryEnd(ref query);
            let ListQuery eq = com(list, 53);
            eq(list, d[0].occHeap, 0, queryAt);
            i += 1;
            continue;
        }
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH || op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT {
            let isDispatch = op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT;
            if isDispatch && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if !isDispatch && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            if unifDirty {
                checkUniforms(po, mem.cast<int>(mem.addr(usz)));
                for k in 0..po[0].nuniforms { setCbv(list, u32.wrap(p[0].cbParam[k]), unif[po[0].uniforms[k].slot]); }
                unifDirty = false;
            }
            if tablesDirty {
                d12Tables(s, d, list, po, p, bo, setTable);
                d12StorageViews(s, d, list, po, p, bo, setSrv, setUav);
                tablesDirty = false;
            }
            if op == OP_DRAW {
                // SV_InstanceID starts at 0 whatever firstInstance is
                draw(list, words[i + 2], words[i + 3], words[i + 1], words[i + 4]);
                i += 5;
            } else if op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT {
                if dispatched { d12UavBarrier(d); }
                if op == OP_DISPATCH {
                    dispatch(list, words[i + 1], words[i + 2], words[i + 3]);
                    i += 4;
                } else {
                    d12Indirect(s, d, list, mem.offset(words, i));
                    i += 3;
                }
                dispatched = true;
            } else if op == OP_DRAW_INDIRECT && (words[i] & 256) == 0 {
                d12Indirect(s, d, list, mem.offset(words, i));
                i += 5;
            } else {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                if ibDirty {
                    let ib = s[0].buffers.get(bo[0].index.id);
                    if mem.isNull(ib) { panic("gfx: bindings use a destroyed index buffer"); }
                    let x = mem.cast<D12Buf>(ib[0].be);
                    let m = x[0].copies[x[0].active];
                    var ibv = D12IndexView { location: m.va + u64(bo[0].indexOffset), size: u32.wrap(m.size - bo[0].indexOffset), format: p[0].indexFormat };
                    let ListSetIb sib = com(list, 43);
                    sib(list, mem.addr(ibv));
                    ibDirty = false;
                }
                if op == OP_DRAW_INDIRECT {
                    d12Indirect(s, d, list, mem.offset(words, i));
                    i += 5;
                } else {
                    drawIdx(list, words[i + 1], words[i + 4], words[i + 2], i32.wrap(int(words[i + 3])), words[i + 5]);
                    i += 6;
                }
            }
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            mem.copy(mem.offset(ring, regionBase + off), mem.cast<u8>(mem.offset(words, i + 2)), size);
            if slot < 16 {
                unif[slot] = d[0].ring.va + u64(regionBase + off);
                usz[slot] = size;
            }
            off += (size + 255) & -256;
            unifDirty = true;
            i += 2 + (size + 3) / 4;
        } else if op == OP_PIPELINE {
            let id = words[i + 1];
            if id != pipeId {
                po = s[0].pipelines.get(id);
                if mem.isNull(po) { panic("gfx: setPipeline with a destroyed pipeline"); }
                if po[0].compute != compute {
                    panic(compute ? "gfx: a render pipeline in a compute pass" : "gfx: a compute pipeline in a render pass");
                }
                if !compute && pipelineFits(po, rec) != "" {
                    panic("gfx: {pipelineFits(po, rec)}");
                }
                p = mem.cast<D12Pipe>(po[0].be);
                pipeId = id;
                let ListSetPtr spso = com(list, 25);
                spso(list, p[0].pso);
                let ListSetPtr sroot = com(list, compute ? 29 : 30);
                sroot(list, p[0].root);
                if !compute {
                    let ListSetU32 tp = com(list, 20);
                    tp(list, p[0].topology);
                    if !mem.isNull(bo) { d12BindVertexBuffers(s, list, p, bo); }
                }
                unifDirty = true;
                tablesDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_BINDINGS {
            let id = words[i + 1];
            if id != bindId || overridden {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                overridden = false;
                if !mem.isNull(p) && !compute { d12BindVertexBuffers(s, list, p, bo); }
                tablesDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER {
            if !overridden {
                bx = mem.isNull(bo) ? noBindings() : bo[0];
                overridden = true;
            }
            if op == OP_VERTEX_BUFFER { overrideVertex(s, ref bx, mem.offset(words, i)); } else { overrideIndex(s, ref bx, mem.offset(words, i)); }
            bo = mem.addr(bx);
            if op == OP_VERTEX_BUFFER && !mem.isNull(p) && !compute { d12BindVertexBuffers(s, list, p, bo); }
            ibDirty = true;
            i += 3;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), w, h);
                var x = d3d11.Rect { left: i32.wrap(r.x), top: i32.wrap(r.y), right: i32.wrap(r.x + r.w), bottom: i32.wrap(r.y + r.h) };
                ss(list, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                let r = wordRect(words, i);
                var x = d3d11.Viewport { topLeftX: f32(r.x), topLeftY: f32(r.y), width: f32(r.w), height: f32(r.h), minDepth: 0.0, maxDepth: 1.0 };
                sv(list, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_BLEND_CONSTANT {
            if !compute {
                var c = wordColor(words, i);
                let ListBlendFactor bf = com(list, 23);
                bf(list, mem.cast<f32>(mem.addr(c)));
            }
            i += 5;
        } else if op == OP_SORT_KEY {
            i += 2;
        } else {
            panic("gfx: corrupt command stream (op {op})");
        }
    }
    queryStreamEnd(query);
}

// d12StorageViews sets the root views of the storage buffers a pipeline
// binds: in a compute pass, after moving each to the state its use needs.
fn d12StorageViews(*DevState s, *D12 d, *u8 list, *PipelineObj po, *D12Pipe p, *BindingsObj bo, ListSetCbv setSrv, ListSetCbv setUav) unsafe {
    for k in 0..po[0].nstorage {
        let u = po[0].storage[k];
        let code = po[0].stageCode(u.stage);
        let b = storageBuffer(s, bo, u.index, u.write, code.name);
        let x = mem.cast<D12Buf>(b[0].be);
        if po[0].compute && !b[0].dynamic { d12BufState(d, x, u.write ? ST_UNORDERED : d12ReadOf(b[0])); }
        let va = x[0].copies[x[0].active].va + u64(bo[0].storageOffsets[u.index]);
        if u.write { setUav(list, u32.wrap(p[0].stParam[k]), va); } else { setSrv(list, u32.wrap(p[0].stParam[k]), va); }
    }
}

fn d12Tables(*DevState s, *D12 d, *u8 list, *PipelineObj po, *D12Pipe p, *BindingsObj bo, ListSetTable setTable) unsafe {
    for stage in 0..po[0].stageCount() {
        if p[0].texParam[stage] < 0 && p[0].smpParam[stage] < 0 { continue; }
        let code = po[0].stageCode(stage);
        if mem.isNull(bo) { panic("gfx: {code.name} reads textures, and no bindings are set"); }
        let b = mem.cast<D12Bind>(bo[0].be);
        for i in 0..int(code.bindingCount) {
            let x = code.bindings[i];
            if x.kind == ShaderBindingKind.Texture {
                let io = boundImage(s, bo, code, x);
                // a storage image an earlier dispatch wrote, read now
                let xi = mem.cast<D12Img>(io[0].be);
                if xi[0].unordered {
                    d12Barrier(d, xi[0].res, ST_UNORDERED, xi[0].rest);
                    xi[0].unordered = false;
                }
            }
            if x.kind == ShaderBindingKind.StorageImage {
                // compute passes are recorded on the frame's list, one stream at a time
                let xi = mem.cast<D12Img>(boundStorageImage(s, bo, code, x)[0].be);
                if !xi[0].unordered {
                    d12Barrier(d, xi[0].res, xi[0].rest, ST_UNORDERED);
                    xi[0].unordered = true;
                }
            }
            if x.kind == ShaderBindingKind.Sampler && int(x.slot) >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {x.slot}, and the bindings have no sampler {x.slot}"); }
        }
        if p[0].texParam[stage] >= 0 {
            setTable(list, u32.wrap(p[0].texParam[stage]), d[0].viewGpu + u64(b[0].views) * u64(d[0].viewInc));
        }
        if p[0].smpParam[stage] >= 0 {
            setTable(list, u32.wrap(p[0].smpParam[stage]), d[0].samplerGpu + u64(b[0].samplers) * u64(d[0].samplerInc));
        }
    }
}

fn d12BindVertexBuffers(*DevState s, *u8 list, *D12Pipe p, *BindingsObj bo) unsafe {
    let n = bo[0].nvertex;
    if n == 0 { return; }
    var [8]D12VertexView views;
    for k in 0..n {
        let b = s[0].buffers.get(bo[0].vertex[k].id);
        if mem.isNull(b) { panic("gfx: bindings use a destroyed vertex buffer"); }
        let x = mem.cast<D12Buf>(b[0].be);
        let m = x[0].copies[x[0].active];
        let off = bo[0].vertexOffsets[k];
        views[k] = D12VertexView { location: m.va + u64(off), size: u32.wrap(m.size - off), stride: p[0].strides[k] };
    }
    let ListSetVbs sv = com(list, 44);
    sv(list, 0, u32.wrap(n), mem.cast<D12VertexView>(mem.addr(views)));
}

fn d12Commit(*DevState s) unsafe {
    let d = d12State(s);
    if !d[0].open { return; }
    let acquired = d[0].acquired;
    if acquired {
        let b = int(d[0].backIndex);
        if d[0].swapUsed { d12Barrier(d, d[0].backBuffers[b], s[0].samples > 1 ? ST_RESOLVE_DEST : ST_RENDER_TARGET, ST_PRESENT); }
    }
    if !mem.isNull(d[0].queryHeap) {
        let f = d[0].slot;
        let ListQuery eq = com(d[0].list, 53);
        eq(d[0].list, d[0].queryHeap, 2, u32.wrap(f * 2 + 1));
        let ListResolveQuery rq = com(d[0].list, 54);
        rq(d[0].list, d[0].queryHeap, 2, u32.wrap(f * 2), 2, d[0].queryBuf.res, u64(f * 16));
        d[0].timed[f] = true;
    }
    s[0].gpuMs = d[0].gpuMs;
    d12Submit(d);
    if acquired {
        let dxgi.PresentFn present = com(d[0].swap, dxgi.IDXGISWAPCHAIN_PRESENT);
        let tear = !s[0].vsync && (d[0].swapFlags & D12_SWAP_ALLOW_TEARING) != 0;
        // DXGI_PRESENT_ALLOW_TEARING
        present(d[0].swap, s[0].vsync ? 1 : 0, tear ? 512 : 0);
        d[0].acquired = false;
        d[0].swapUsed = false;
    }
    d[0].slot = (d[0].slot + 1) % D12_FRAMES;
}

// ---------------------------------------------------------------- close

fn d12Close(*DevState s) unsafe {
    let d = d12State(s);
    if mem.isNull(mem.cast<u8>(d)) { return; }
    d12Destroy(s, d);
}

fn d12Destroy(*DevState s, *D12 d) unsafe {
    if !mem.isNull(d[0].queue) && !mem.isNull(d[0].fence) {
        if d[0].open {
            let ComCallHr close = com(d[0].list, 9);
            close(d[0].list);
            d[0].open = false;
        }
        d12Idle(d);
        // what the program did not destroy
        for i in 0..s[0].bindings.used {
            let id = s[0].bindings.idAt(i);
            if id != 0 { d12DropBindings(s, s[0].bindings.get(id)); }
        }
        for i in 0..s[0].pipelines.used {
            let id = s[0].pipelines.idAt(i);
            if id != 0 { d12DropPipeline(s, s[0].pipelines.get(id)); }
        }
        for i in 0..s[0].shaders.used {
            let id = s[0].shaders.idAt(i);
            if id != 0 { d12DropShader(s, s[0].shaders.get(id)); }
        }
        for i in 0..s[0].samplers.used {
            let id = s[0].samplers.idAt(i);
            if id != 0 { d12DropSampler(s, s[0].samplers.get(id)); }
        }
        for i in 0..s[0].images.used {
            let id = s[0].images.idAt(i);
            if id != 0 { d12DropImage(s, s[0].images.get(id)); }
        }
        for i in 0..s[0].buffers.used {
            let id = s[0].buffers.idAt(i);
            if id != 0 { d12DropBuffer(s, s[0].buffers.get(id)); }
        }
    }
    d12KillSlot(d, 0);
    d12KillSlot(d, 1);
    d12DropTargets(d);
    for f in 0..D12_FRAMES {
        let l = mem.offset(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), f);
        for x in l[0] {
            release(x.list);
            release(x.alloc);
        }
    }
    for k in 0..D12_MIP_PSOS { release(d[0].mipPsos[k]); }
    for k in 0..3 { release(d[0].signatures[k]); }
    release(d[0].mipRoot);
    release(d[0].queryBuf.res);
    release(d[0].queryHeap);
    release(d[0].occBuf.res);
    release(d[0].occHeap);
    for f in 0..D12_FRAMES { queryFree(d12Occ(d, f)); }
    for f in 0..D12_FRAMES {
        release(d[0].upload[f].res);
        release(d[0].allocators[f]);
    }
    release(d[0].ring.res);
    for h in d[0].heaps {
        release(h[0].heap);
        mem.drop(h, 0);
        free(mem.cast<u8>(h));
    }
    mem.drop(mem.addr(d[0].heaps), 0);
    release(d[0].viewHeap);
    release(d[0].samplerHeap);
    release(d[0].cpuViews.heap);
    release(d[0].cpuSamplers.heap);
    release(d[0].rtvs.heap);
    release(d[0].dsvs.heap);
    release(d[0].mainList);
    release(d[0].fence);
    release(d[0].swap);
    release(d[0].queue);
    release(d[0].device);
    release(d[0].adapter);
    release(d[0].factory);
    if !mem.isNull(d[0].event) { CloseHandle(d[0].event); }
    mem.drop(mem.addr(d[0].freeViews), 0);
    mem.drop(mem.addr(d[0].freeSamplers), 0);
    mem.drop(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), 0);
    mem.drop(mem.cast<List<D12Doomed>>(mem.addr(d[0].doomed)), 1);
    mem.drop(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), 0);
    mem.drop(mem.cast<List<D12Seg>>(mem.addr(d[0].segs)), 1);
    mem.drop(mem.addr(d[0].pending), 0);
    mem.drop(mem.addr(d[0].cpuViews.free), 0);
    mem.drop(mem.addr(d[0].cpuSamplers.free), 0);
    mem.drop(mem.addr(d[0].rtvs.free), 0);
    mem.drop(mem.addr(d[0].dsvs.free), 0);
    free(mem.cast<u8>(d));
}
