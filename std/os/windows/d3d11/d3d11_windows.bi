// d3d11: Direct3D 11 (d3d11.h, d3d11_1.h, d3d11_4.h): devices and their
// contexts, resources and views, pipeline state, queries, and the video
// processor. d3d11.dll is loaded at run time, so a program that imports
// this module starts on any Windows; createDevice fails with an HrError
// where Direct3D 11 is missing. DXGI (adapters, outputs, swapchains and
// desktop duplication) is std.os.windows.dxgi.
//
//   let flags = d3d11.CREATE_DEVICE_BGRA_SUPPORT;
//   let made = match d3d11.createDevice(d3d11.DRIVER_TYPE_HARDWARE, flags) {
//       Ok(m) => m,
//       Err(_) => d3d11.createDevice(d3d11.DRIVER_TYPE_WARP, flags)?,
//   };
//   let tex = made.device.createTexture2D(d3d11.Texture2DDesc {
//       width: 64, height: 64, format: u32(dxgi.FORMAT_B8G8R8A8_UNORM),
//       usage: u32(d3d11.USAGE_STAGING), cpuAccessFlags: u32(d3d11.CPU_ACCESS_READ),
//   })?;
//   let m = made.context.map(tex, 0, d3d11.MAP_READ)?;
//   ...
//   made.context.unmap(tex, 0);
//
// Every interface is a struct over a com.Ptr (an owned reference: copies
// AddRef, the last copy to go Releases), extending the struct of the
// interface it derives from, so a Texture2D passes wherever a
// `view Resource` is asked for. Methods are named after the COM methods
// (camelCase: psSetShaderResources for PSSetShaderResources) and each
// calls the vtable slot of the same name below; failed HRESULTs come back
// as com.HrError naming the method. Each slot is a constant named
// INTERFACE_METHOD (ID3D11DEVICECONTEXT_MAP) beside its function type, for
// code that keeps raw interface pointers, as std.gfx's Direct3D 11
// backend does: com.method<d3d11.MapFn>(ctx, d3d11.ID3D11DEVICECONTEXT_MAP).
// Slots are from the Windows SDK headers, checked against windows-rs
// 0.62's vtables. Slots no wrapper covers (the geometry, hull and domain
// stages, the getters, stream output, predication, counters, the decoder
// and crypto sessions) are reached the same way, from com.method.

import std.interop.com;
import std.interop.dl;
import std.os.windows.dxgi;

// ---------------------------------------------------------------- constants

// D3D_DRIVER_TYPE: what createDevice makes the device on (UNKNOWN with an
// adapter)
const DRIVER_TYPE_UNKNOWN = 0;
const DRIVER_TYPE_HARDWARE = 1;
const DRIVER_TYPE_REFERENCE = 2;
const DRIVER_TYPE_NULL = 3;
const DRIVER_TYPE_SOFTWARE = 4;
const DRIVER_TYPE_WARP = 5;

// D3D_FEATURE_LEVEL
const FEATURE_LEVEL_9_1 = 37120;
const FEATURE_LEVEL_9_2 = 37376;
const FEATURE_LEVEL_9_3 = 37632;
const FEATURE_LEVEL_10_0 = 40960;
const FEATURE_LEVEL_10_1 = 41216;
const FEATURE_LEVEL_11_0 = 45056;
const FEATURE_LEVEL_11_1 = 45312;
const FEATURE_LEVEL_12_0 = 49152;
const FEATURE_LEVEL_12_1 = 49408;

// D3D11_SDK_VERSION, what D3D11CreateDevice is passed
const SDK_VERSION = 7;

// D3D11_CREATE_DEVICE_FLAG
const CREATE_DEVICE_SINGLETHREADED = 1;
const CREATE_DEVICE_DEBUG = 2;
const CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS = 8;
const CREATE_DEVICE_BGRA_SUPPORT = 32;
const CREATE_DEVICE_DEBUGGABLE = 64;
const CREATE_DEVICE_DISABLE_GPU_TIMEOUT = 256;
const CREATE_DEVICE_VIDEO_SUPPORT = 2048;

// D3D11_ERROR_* (winerror.h); the rest of Direct3D's errors are
// dxgi.ERROR_* and com.E_*
const ERROR_TOO_MANY_UNIQUE_STATE_OBJECTS = -2005139455;  // 0x887C0001
const ERROR_FILE_NOT_FOUND = -2005139454;  // 0x887C0002
const ERROR_TOO_MANY_UNIQUE_VIEW_OBJECTS = -2005139453;  // 0x887C0003
const ERROR_DEFERRED_CONTEXT_MAP_WITHOUT_INITIAL_DISCARD = -2005139452;  // 0x887C0004

// D3D11_USAGE
const USAGE_DEFAULT = 0;
const USAGE_IMMUTABLE = 1;
const USAGE_DYNAMIC = 2;
const USAGE_STAGING = 3;

// D3D11_BIND_FLAG
const BIND_VERTEX_BUFFER = 1;
const BIND_INDEX_BUFFER = 2;
const BIND_CONSTANT_BUFFER = 4;
const BIND_SHADER_RESOURCE = 8;
const BIND_STREAM_OUTPUT = 16;
const BIND_RENDER_TARGET = 32;
const BIND_DEPTH_STENCIL = 64;
const BIND_UNORDERED_ACCESS = 128;
const BIND_DECODER = 512;
const BIND_VIDEO_ENCODER = 1024;

// D3D11_CPU_ACCESS_FLAG
const CPU_ACCESS_WRITE = 65536;
const CPU_ACCESS_READ = 131072;

// D3D11_RESOURCE_MISC_FLAG
const RESOURCE_MISC_GENERATE_MIPS = 1;
const RESOURCE_MISC_SHARED = 2;
const RESOURCE_MISC_TEXTURECUBE = 4;
const RESOURCE_MISC_DRAWINDIRECT_ARGS = 16;
const RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS = 32;
const RESOURCE_MISC_BUFFER_STRUCTURED = 64;
const RESOURCE_MISC_SHARED_KEYEDMUTEX = 256;
const RESOURCE_MISC_GDI_COMPATIBLE = 512;
const RESOURCE_MISC_SHARED_NTHANDLE = 2048;

// D3D11_MAP, and D3D11_MAP_FLAG_DO_NOT_WAIT
const MAP_READ = 1;
const MAP_WRITE = 2;
const MAP_READ_WRITE = 3;
const MAP_WRITE_DISCARD = 4;
const MAP_WRITE_NO_OVERWRITE = 5;
const MAP_FLAG_DO_NOT_WAIT = 1048576;

// D3D11_CLEAR_FLAG, for clearDepthStencilView
const CLEAR_DEPTH = 1;
const CLEAR_STENCIL = 2;

// D3D11_COPY_FLAGS, for copySubresourceRegion1
const COPY_NO_OVERWRITE = 1;
const COPY_DISCARD = 2;

// D3D11_FILTER: the common ones (MIN_MAG_MIP_*: point or linear for each)
const FILTER_MIN_MAG_MIP_POINT = 0;
const FILTER_MIN_MAG_POINT_MIP_LINEAR = 1;
const FILTER_MIN_POINT_MAG_LINEAR_MIP_POINT = 4;
const FILTER_MIN_POINT_MAG_MIP_LINEAR = 5;
const FILTER_MIN_LINEAR_MAG_MIP_POINT = 16;
const FILTER_MIN_LINEAR_MAG_POINT_MIP_LINEAR = 17;
const FILTER_MIN_MAG_LINEAR_MIP_POINT = 20;
const FILTER_MIN_MAG_MIP_LINEAR = 21;
const FILTER_ANISOTROPIC = 85;
const FILTER_COMPARISON_MIN_MAG_MIP_POINT = 128;
const FILTER_COMPARISON_MIN_MAG_LINEAR_MIP_POINT = 148;
const FILTER_COMPARISON_MIN_MAG_MIP_LINEAR = 149;
const FILTER_COMPARISON_ANISOTROPIC = 213;

// D3D11_TEXTURE_ADDRESS_MODE
const TEXTURE_ADDRESS_WRAP = 1;
const TEXTURE_ADDRESS_MIRROR = 2;
const TEXTURE_ADDRESS_CLAMP = 3;
const TEXTURE_ADDRESS_BORDER = 4;
const TEXTURE_ADDRESS_MIRROR_ONCE = 5;

// D3D11_COMPARISON_FUNC
const COMPARISON_NEVER = 1;
const COMPARISON_LESS = 2;
const COMPARISON_EQUAL = 3;
const COMPARISON_LESS_EQUAL = 4;
const COMPARISON_GREATER = 5;
const COMPARISON_NOT_EQUAL = 6;
const COMPARISON_GREATER_EQUAL = 7;
const COMPARISON_ALWAYS = 8;

// D3D11_BLEND
const BLEND_ZERO = 1;
const BLEND_ONE = 2;
const BLEND_SRC_COLOR = 3;
const BLEND_INV_SRC_COLOR = 4;
const BLEND_SRC_ALPHA = 5;
const BLEND_INV_SRC_ALPHA = 6;
const BLEND_DEST_ALPHA = 7;
const BLEND_INV_DEST_ALPHA = 8;
const BLEND_DEST_COLOR = 9;
const BLEND_INV_DEST_COLOR = 10;
const BLEND_SRC_ALPHA_SAT = 11;
const BLEND_BLEND_FACTOR = 14;
const BLEND_INV_BLEND_FACTOR = 15;
const BLEND_SRC1_COLOR = 16;
const BLEND_INV_SRC1_COLOR = 17;
const BLEND_SRC1_ALPHA = 18;
const BLEND_INV_SRC1_ALPHA = 19;

// D3D11_BLEND_OP
const BLEND_OP_ADD = 1;
const BLEND_OP_SUBTRACT = 2;
const BLEND_OP_REV_SUBTRACT = 3;
const BLEND_OP_MIN = 4;
const BLEND_OP_MAX = 5;

// D3D11_COLOR_WRITE_ENABLE
const COLOR_WRITE_ENABLE_RED = 1;
const COLOR_WRITE_ENABLE_GREEN = 2;
const COLOR_WRITE_ENABLE_BLUE = 4;
const COLOR_WRITE_ENABLE_ALPHA = 8;
const COLOR_WRITE_ENABLE_ALL = 15;

// D3D11_FILL_MODE and D3D11_CULL_MODE
const FILL_WIREFRAME = 2;
const FILL_SOLID = 3;
const CULL_NONE = 1;
const CULL_FRONT = 2;
const CULL_BACK = 3;

// D3D11_DEPTH_WRITE_MASK
const DEPTH_WRITE_MASK_ZERO = 0;
const DEPTH_WRITE_MASK_ALL = 1;

// D3D11_STENCIL_OP
const STENCIL_OP_KEEP = 1;
const STENCIL_OP_ZERO = 2;
const STENCIL_OP_REPLACE = 3;
const STENCIL_OP_INCR_SAT = 4;
const STENCIL_OP_DECR_SAT = 5;
const STENCIL_OP_INVERT = 6;
const STENCIL_OP_INCR = 7;
const STENCIL_OP_DECR = 8;

// D3D11_INPUT_CLASSIFICATION, and D3D11_APPEND_ALIGNED_ELEMENT for
// InputElementDesc.alignedByteOffset
const INPUT_PER_VERTEX_DATA = 0;
const INPUT_PER_INSTANCE_DATA = 1;
const APPEND_ALIGNED_ELEMENT = 4294967295;

// D3D_PRIMITIVE_TOPOLOGY
const PRIMITIVE_TOPOLOGY_UNDEFINED = 0;
const PRIMITIVE_TOPOLOGY_POINTLIST = 1;
const PRIMITIVE_TOPOLOGY_LINELIST = 2;
const PRIMITIVE_TOPOLOGY_LINESTRIP = 3;
const PRIMITIVE_TOPOLOGY_TRIANGLELIST = 4;
const PRIMITIVE_TOPOLOGY_TRIANGLESTRIP = 5;
const PRIMITIVE_TOPOLOGY_LINELIST_ADJ = 10;
const PRIMITIVE_TOPOLOGY_LINESTRIP_ADJ = 11;
const PRIMITIVE_TOPOLOGY_TRIANGLELIST_ADJ = 12;
const PRIMITIVE_TOPOLOGY_TRIANGLESTRIP_ADJ = 13;

// D3D11_QUERY, and D3D11_ASYNC_GETDATA_DONOTFLUSH for getData
const QUERY_EVENT = 0;
const QUERY_OCCLUSION = 1;
const QUERY_TIMESTAMP = 2;
const QUERY_TIMESTAMP_DISJOINT = 3;
const QUERY_PIPELINE_STATISTICS = 4;
const QUERY_OCCLUSION_PREDICATE = 5;
const ASYNC_GETDATA_DONOTFLUSH = 1;

// D3D11_RESOURCE_DIMENSION, from Resource.getType
const RESOURCE_DIMENSION_UNKNOWN = 0;
const RESOURCE_DIMENSION_BUFFER = 1;
const RESOURCE_DIMENSION_TEXTURE1D = 2;
const RESOURCE_DIMENSION_TEXTURE2D = 3;
const RESOURCE_DIMENSION_TEXTURE3D = 4;

// D3D11_SRV_DIMENSION (D3D_SRV_DIMENSION)
const SRV_DIMENSION_UNKNOWN = 0;
const SRV_DIMENSION_BUFFER = 1;
const SRV_DIMENSION_TEXTURE1D = 2;
const SRV_DIMENSION_TEXTURE1DARRAY = 3;
const SRV_DIMENSION_TEXTURE2D = 4;
const SRV_DIMENSION_TEXTURE2DARRAY = 5;
const SRV_DIMENSION_TEXTURE2DMS = 6;
const SRV_DIMENSION_TEXTURE2DMSARRAY = 7;
const SRV_DIMENSION_TEXTURE3D = 8;
const SRV_DIMENSION_TEXTURECUBE = 9;
const SRV_DIMENSION_TEXTURECUBEARRAY = 10;
const SRV_DIMENSION_BUFFEREX = 11;

// D3D11_RTV_DIMENSION
const RTV_DIMENSION_UNKNOWN = 0;
const RTV_DIMENSION_BUFFER = 1;
const RTV_DIMENSION_TEXTURE1D = 2;
const RTV_DIMENSION_TEXTURE1DARRAY = 3;
const RTV_DIMENSION_TEXTURE2D = 4;
const RTV_DIMENSION_TEXTURE2DARRAY = 5;
const RTV_DIMENSION_TEXTURE2DMS = 6;
const RTV_DIMENSION_TEXTURE2DMSARRAY = 7;
const RTV_DIMENSION_TEXTURE3D = 8;

// D3D11_DSV_DIMENSION, and D3D11_DSV_FLAG
const DSV_DIMENSION_UNKNOWN = 0;
const DSV_DIMENSION_TEXTURE1D = 1;
const DSV_DIMENSION_TEXTURE1DARRAY = 2;
const DSV_DIMENSION_TEXTURE2D = 3;
const DSV_DIMENSION_TEXTURE2DARRAY = 4;
const DSV_DIMENSION_TEXTURE2DMS = 5;
const DSV_DIMENSION_TEXTURE2DMSARRAY = 6;
const DSV_READ_ONLY_DEPTH = 1;
const DSV_READ_ONLY_STENCIL = 2;

// D3D11_UAV_DIMENSION, and D3D11_BUFFER_UAV_FLAG
const UAV_DIMENSION_UNKNOWN = 0;
const UAV_DIMENSION_BUFFER = 1;
const UAV_DIMENSION_TEXTURE1D = 2;
const UAV_DIMENSION_TEXTURE1DARRAY = 3;
const UAV_DIMENSION_TEXTURE2D = 4;
const UAV_DIMENSION_TEXTURE2DARRAY = 5;
const UAV_DIMENSION_TEXTURE3D = 8;
const BUFFER_UAV_FLAG_RAW = 1;
const BUFFER_UAV_FLAG_APPEND = 2;
const BUFFER_UAV_FLAG_COUNTER = 4;

// D3D11_DEVICE_CONTEXT_TYPE, from DeviceContext.getType
const DEVICE_CONTEXT_IMMEDIATE = 0;
const DEVICE_CONTEXT_DEFERRED = 1;

// D3D11_FORMAT_SUPPORT bits, from Device.checkFormatSupport
const FORMAT_SUPPORT_BUFFER = 1;
const FORMAT_SUPPORT_IA_VERTEX_BUFFER = 2;
const FORMAT_SUPPORT_IA_INDEX_BUFFER = 4;
const FORMAT_SUPPORT_TEXTURE2D = 32;
const FORMAT_SUPPORT_TEXTURE3D = 64;
const FORMAT_SUPPORT_TEXTURECUBE = 128;
const FORMAT_SUPPORT_SHADER_LOAD = 256;
const FORMAT_SUPPORT_SHADER_SAMPLE = 512;
const FORMAT_SUPPORT_MIP = 4096;
const FORMAT_SUPPORT_MIP_AUTOGEN = 8192;
const FORMAT_SUPPORT_RENDER_TARGET = 16384;
const FORMAT_SUPPORT_BLENDABLE = 32768;
const FORMAT_SUPPORT_DEPTH_STENCIL = 65536;
const FORMAT_SUPPORT_CPU_LOCKABLE = 131072;
const FORMAT_SUPPORT_MULTISAMPLE_RESOLVE = 262144;
const FORMAT_SUPPORT_DISPLAY = 524288;
const FORMAT_SUPPORT_MULTISAMPLE_RENDERTARGET = 2097152;
const FORMAT_SUPPORT_TYPED_UNORDERED_ACCESS_VIEW = 33554432;
const FORMAT_SUPPORT_VIDEO_PROCESSOR_OUTPUT = 268435456;
const FORMAT_SUPPORT_VIDEO_PROCESSOR_INPUT = 536870912;
const FORMAT_SUPPORT_VIDEO_ENCODER = 1073741824;

// D3D11_VIDEO_FRAME_FORMAT, D3D11_VIDEO_USAGE, and the video processor
// views' dimensions
const VIDEO_FRAME_FORMAT_PROGRESSIVE = 0;
const VIDEO_FRAME_FORMAT_INTERLACED_TOP_FIELD_FIRST = 1;
const VIDEO_FRAME_FORMAT_INTERLACED_BOTTOM_FIELD_FIRST = 2;
const VIDEO_USAGE_PLAYBACK_NORMAL = 0;
const VIDEO_USAGE_OPTIMAL_SPEED = 1;
const VIDEO_USAGE_OPTIMAL_QUALITY = 2;
const VPIV_DIMENSION_TEXTURE2D = 1;
const VPOV_DIMENSION_TEXTURE2D = 1;
const VPOV_DIMENSION_TEXTURE2DARRAY = 2;

// D3D11_VIDEO_PROCESSOR_ROTATION
const VIDEO_PROCESSOR_ROTATION_IDENTITY = 0;
const VIDEO_PROCESSOR_ROTATION_90 = 1;
const VIDEO_PROCESSOR_ROTATION_180 = 2;
const VIDEO_PROCESSOR_ROTATION_270 = 3;

// ---------------------------------------------------------------- structures

// Rect is a D3D11_RECT (a RECT), for scissors and video rectangles.
type Rect = dxgi.Rect;

// BufferDesc is a D3D11_BUFFER_DESC. structureByteStride is a structured
// buffer's (RESOURCE_MISC_BUFFER_STRUCTURED) element size.
struct BufferDesc {
    u32 byteWidth = 0;
    u32 usage = 0;
    u32 bindFlags = 0;
    u32 cpuAccessFlags = 0;
    u32 miscFlags = 0;
    u32 structureByteStride = 0;
}

comptime assert sizeof(BufferDesc) == 24;

// Texture2DDesc is a D3D11_TEXTURE2D_DESC: one level, one slice, one
// sample unless set.
struct Texture2DDesc {
    u32 width = 0;
    u32 height = 0;
    u32 mipLevels = 1;
    u32 arraySize = 1;
    u32 format = 0;
    dxgi.SampleDesc sampleDesc = dxgi.SampleDesc {};
    u32 usage = 0;
    u32 bindFlags = 0;
    u32 cpuAccessFlags = 0;
    u32 miscFlags = 0;
}

comptime assert sizeof(Texture2DDesc) == 44;

// SubresourceData is a D3D11_SUBRESOURCE_DATA: a subresource's initial
// bytes, for createBuffer and createTexture2D. The bytes are read during
// the call only.
struct SubresourceData {
    *u8 sysMem = mem.null<u8>();
    u32 sysMemPitch = 0;
    u32 sysMemSlicePitch = 0;
}

comptime assert sizeof(SubresourceData) == 16;

// MappedSubresource is a D3D11_MAPPED_SUBRESOURCE: where a mapped
// subresource's bytes are, valid until unmap, and the bytes from one row
// (one depth slice) to the next.
struct MappedSubresource {
    *u8 data = mem.null<u8>();
    u32 rowPitch = 0;
    u32 depthPitch = 0;
}

comptime assert sizeof(MappedSubresource) == 16;

// Box is a D3D11_BOX: right, bottom and back exclusive.
struct Box {
    u32 left = 0;
    u32 top = 0;
    u32 front = 0;
    u32 right = 0;
    u32 bottom = 0;
    u32 back = 1;
}

comptime assert sizeof(Box) == 24;

// Viewport is a D3D11_VIEWPORT.
struct Viewport {
    f32 topLeftX = 0.0;
    f32 topLeftY = 0.0;
    f32 width = 0.0;
    f32 height = 0.0;
    f32 minDepth = 0.0;
    f32 maxDepth = 1.0;
}

comptime assert sizeof(Viewport) == 24;

// RenderTargetBlendDesc is a D3D11_RENDER_TARGET_BLEND_DESC (the defaults:
// blending off, every channel written).
struct RenderTargetBlendDesc {
    i32 blendEnable = 0;
    u32 srcBlend = 2;
    u32 destBlend = 1;
    u32 blendOp = 1;
    u32 srcBlendAlpha = 2;
    u32 destBlendAlpha = 1;
    u32 blendOpAlpha = 1;
    u8 renderTargetWriteMask = 15;
}

comptime assert sizeof(RenderTargetBlendDesc) == 32;

// BlendDesc is a D3D11_BLEND_DESC: renderTarget[0] serves every target
// unless independentBlendEnable.
struct BlendDesc {
    i32 alphaToCoverageEnable = 0;
    i32 independentBlendEnable = 0;
    [8]RenderTargetBlendDesc renderTarget = [
        RenderTargetBlendDesc {}, RenderTargetBlendDesc {}, RenderTargetBlendDesc {}, RenderTargetBlendDesc {},
        RenderTargetBlendDesc {}, RenderTargetBlendDesc {}, RenderTargetBlendDesc {}, RenderTargetBlendDesc {},
    ];
}

comptime assert sizeof(BlendDesc) == 264;

// RasterizerDesc is a D3D11_RASTERIZER_DESC (D3D11's defaults).
struct RasterizerDesc {
    u32 fillMode = 3;
    u32 cullMode = 3;
    i32 frontCounterClockwise = 0;
    i32 depthBias = 0;
    f32 depthBiasClamp = 0.0;
    f32 slopeScaledDepthBias = 0.0;
    i32 depthClipEnable = 1;
    i32 scissorEnable = 0;
    i32 multisampleEnable = 0;
    i32 antialiasedLineEnable = 0;
}

comptime assert sizeof(RasterizerDesc) == 40;

// DepthStencilOpDesc is a D3D11_DEPTH_STENCILOP_DESC.
struct DepthStencilOpDesc {
    u32 stencilFailOp = 1;
    u32 stencilDepthFailOp = 1;
    u32 stencilPassOp = 1;
    u32 stencilFunc = 8;
}

// DepthStencilDesc is a D3D11_DEPTH_STENCIL_DESC (D3D11's defaults: depth
// test LESS and write, no stencil).
struct DepthStencilDesc {
    i32 depthEnable = 1;
    u32 depthWriteMask = 1;
    u32 depthFunc = 2;
    i32 stencilEnable = 0;
    u8 stencilReadMask = 255;
    u8 stencilWriteMask = 255;
    DepthStencilOpDesc frontFace = DepthStencilOpDesc {};
    DepthStencilOpDesc backFace = DepthStencilOpDesc {};
}

comptime assert sizeof(DepthStencilDesc) == 52;

// SamplerDesc is a D3D11_SAMPLER_DESC (D3D11's defaults: trilinear,
// clamped, every level).
struct SamplerDesc {
    u32 filter = 21;
    u32 addressU = 3;
    u32 addressV = 3;
    u32 addressW = 3;
    f32 mipLodBias = 0.0;
    u32 maxAnisotropy = 1;
    u32 comparisonFunc = 1;
    [4]f32 borderColor = [1.0, 1.0, 1.0, 1.0];
    f32 minLod = -3.402823e38;
    f32 maxLod = 3.402823e38;
}

comptime assert sizeof(SamplerDesc) == 52;

// InputElementDesc is a D3D11_INPUT_ELEMENT_DESC (the same layout as
// D3D12_INPUT_ELEMENT_DESC). semanticName is a C string ("TEXCOORD".cstr())
// that must outlive the createInputLayout call.
struct InputElementDesc {
    *u8 semanticName = mem.null<u8>();
    u32 semanticIndex = 0;
    u32 format = 0;
    u32 inputSlot = 0;
    u32 alignedByteOffset = 0;
    u32 inputSlotClass = 0;
    u32 instanceDataStepRate = 0;
}

comptime assert sizeof(InputElementDesc) == 32;

// QueryDesc is a D3D11_QUERY_DESC.
struct QueryDesc {
    u32 query = 0;
    u32 miscFlags = 0;
}

// QueryDataTimestampDisjoint is a D3D11_QUERY_DATA_TIMESTAMP_DISJOINT: what
// a QUERY_TIMESTAMP_DISJOINT query's getData gives; timestamps between its
// begin and end count frequency ticks a second, unless disjoint.
struct QueryDataTimestampDisjoint {
    u64 frequency = 0;
    i32 disjoint = 0;
}

comptime assert sizeof(QueryDataTimestampDisjoint) == 16;

// ShaderResourceViewDesc is a D3D11_SHADER_RESOURCE_VIEW_DESC: a format, a
// dimension (SRV_DIMENSION_*) and the union's words, which the
// constructors fill.
struct ShaderResourceViewDesc {
    u32 format = 0;
    u32 viewDimension = 0;
    [4]u32 u = [0, 0, 0, 0];

    // buffer views elements first..first + count of a structured buffer.
    fn buffer(int first, int count) : ShaderResourceViewDesc {
        ShaderResourceViewDesc { viewDimension: u32(SRV_DIMENSION_BUFFER), u: [u32.wrap(first), u32.wrap(count), 0, 0] }
    }

    // texture2D views levels mostDetailedMip.. (mipLevels of them; -1 for
    // the rest) of a 2D texture as format.
    fn texture2D(int format, int mostDetailedMip = 0, int mipLevels = -1) : ShaderResourceViewDesc {
        ShaderResourceViewDesc { format: u32.wrap(format), viewDimension: u32(SRV_DIMENSION_TEXTURE2D), u: [u32.wrap(mostDetailedMip), u32.wrap(mipLevels), 0, 0] }
    }

    // texture2DArray views levels mostDetailedMip.. of slices first..first
    // + count of a 2D texture array as format.
    fn texture2DArray(int format, int mostDetailedMip, int mipLevels, int first, int count) : ShaderResourceViewDesc {
        ShaderResourceViewDesc {
            format: u32.wrap(format), viewDimension: u32(SRV_DIMENSION_TEXTURE2DARRAY),
            u: [u32.wrap(mostDetailedMip), u32.wrap(mipLevels), u32.wrap(first), u32.wrap(count)],
        }
    }

    // textureCube views levels mostDetailedMip.. of a cube texture (six
    // array slices made with RESOURCE_MISC_TEXTURECUBE) as format.
    fn textureCube(int format, int mostDetailedMip = 0, int mipLevels = -1) : ShaderResourceViewDesc {
        ShaderResourceViewDesc { format: u32.wrap(format), viewDimension: u32(SRV_DIMENSION_TEXTURECUBE), u: [u32.wrap(mostDetailedMip), u32.wrap(mipLevels), 0, 0] }
    }
}

comptime assert sizeof(ShaderResourceViewDesc) == 24;

// RenderTargetViewDesc is a D3D11_RENDER_TARGET_VIEW_DESC.
struct RenderTargetViewDesc {
    u32 format = 0;
    u32 viewDimension = 0;
    [3]u32 u = [0, 0, 0];

    // texture2D draws into level mipSlice of a 2D texture as format.
    fn texture2D(int format, int mipSlice = 0) : RenderTargetViewDesc {
        RenderTargetViewDesc { format: u32.wrap(format), viewDimension: u32(RTV_DIMENSION_TEXTURE2D), u: [u32.wrap(mipSlice), 0, 0] }
    }

    // texture2DArray draws into level mipSlice of slices first..first +
    // count of a 2D texture array as format.
    fn texture2DArray(int format, int mipSlice, int first, int count) : RenderTargetViewDesc {
        RenderTargetViewDesc { format: u32.wrap(format), viewDimension: u32(RTV_DIMENSION_TEXTURE2DARRAY), u: [u32.wrap(mipSlice), u32.wrap(first), u32.wrap(count)] }
    }
}

comptime assert sizeof(RenderTargetViewDesc) == 20;

// DepthStencilViewDesc is a D3D11_DEPTH_STENCIL_VIEW_DESC (flags
// DSV_READ_ONLY_*).
struct DepthStencilViewDesc {
    u32 format = 0;
    u32 viewDimension = 0;
    u32 flags = 0;
    [3]u32 u = [0, 0, 0];

    // texture2D is level mipSlice of a 2D depth texture as format
    // (multisampled: DSV_DIMENSION_TEXTURE2DMS and no level).
    fn texture2D(int format, int mipSlice = 0, bool multisampled = false) : DepthStencilViewDesc {
        DepthStencilViewDesc {
            format: u32.wrap(format), viewDimension: u32(multisampled ? DSV_DIMENSION_TEXTURE2DMS : DSV_DIMENSION_TEXTURE2D), u: [u32.wrap(mipSlice), 0, 0],
        }
    }

    // texture2DArray is level mipSlice of slices first..first + count of a
    // 2D depth texture array as format.
    fn texture2DArray(int format, int mipSlice, int first, int count) : DepthStencilViewDesc {
        DepthStencilViewDesc { format: u32.wrap(format), viewDimension: u32(DSV_DIMENSION_TEXTURE2DARRAY), u: [u32.wrap(mipSlice), u32.wrap(first), u32.wrap(count)] }
    }
}

comptime assert sizeof(DepthStencilViewDesc) == 24;

// UnorderedAccessViewDesc is a D3D11_UNORDERED_ACCESS_VIEW_DESC.
struct UnorderedAccessViewDesc {
    u32 format = 0;
    u32 viewDimension = 0;
    [3]u32 u = [0, 0, 0];

    // buffer is elements first..first + count of a buffer (flags
    // BUFFER_UAV_FLAG_*).
    fn buffer(int first, int count, int flags = 0) : UnorderedAccessViewDesc {
        UnorderedAccessViewDesc { viewDimension: u32(UAV_DIMENSION_BUFFER), u: [u32.wrap(first), u32.wrap(count), u32.wrap(flags)] }
    }

    // texture2D is level mipSlice of a 2D texture as format.
    fn texture2D(int format, int mipSlice = 0) : UnorderedAccessViewDesc {
        UnorderedAccessViewDesc { format: u32.wrap(format), viewDimension: u32(UAV_DIMENSION_TEXTURE2D), u: [u32.wrap(mipSlice), 0, 0] }
    }
}

comptime assert sizeof(UnorderedAccessViewDesc) == 20;

// VideoProcessorContentDesc is a D3D11_VIDEO_PROCESSOR_CONTENT_DESC: the
// video a processor converts, in and out.
struct VideoProcessorContentDesc {
    u32 inputFrameFormat = 0;
    dxgi.Rational inputFrameRate = dxgi.Rational {};
    u32 inputWidth = 0;
    u32 inputHeight = 0;
    dxgi.Rational outputFrameRate = dxgi.Rational {};
    u32 outputWidth = 0;
    u32 outputHeight = 0;
    u32 usage = 0;
}

comptime assert sizeof(VideoProcessorContentDesc) == 40;

// VideoProcessorInputViewDesc is a D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC: a
// 2D texture's level and slice.
struct VideoProcessorInputViewDesc {
    u32 fourCC = 0;
    u32 viewDimension = 1;
    u32 mipSlice = 0;
    u32 arraySlice = 0;
}

comptime assert sizeof(VideoProcessorInputViewDesc) == 16;

// VideoProcessorOutputViewDesc is a D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC:
// a 2D texture's level (VPOV_DIMENSION_TEXTURE2D), or slices of an array.
struct VideoProcessorOutputViewDesc {
    u32 viewDimension = 1;
    u32 mipSlice = 0;
    u32 firstArraySlice = 0;
    u32 arraySize = 0;
}

comptime assert sizeof(VideoProcessorOutputViewDesc) == 16;

// VideoColor is a D3D11_VIDEO_COLOR: Y, Cb, Cr and alpha, or red, green,
// blue and alpha, as the call it goes to is told (its ycbcr argument).
struct VideoColor {
    [4]f32 c = [0.0, 0.0, 0.0, 1.0];

    fn ycbcr(f32 y, f32 cb, f32 cr, f32 a = 1.0) : VideoColor { VideoColor { c: [y, cb, cr, a] } }

    fn rgba(f32 r, f32 g, f32 b, f32 a = 1.0) : VideoColor { VideoColor { c: [r, g, b, a] } }
}

comptime assert sizeof(VideoColor) == 16;

// VideoProcessorStream is a D3D11_VIDEO_PROCESSOR_STREAM, for
// videoProcessorBlt: inputSurface is a VideoProcessorInputView's raw(),
// borrowed for the call.
struct VideoProcessorStream {
    i32 enable = 1;
    u32 outputIndex = 0;
    u32 inputFrameOrField = 0;
    u32 pastFrames = 0;
    u32 futureFrames = 0;
    **u8 pastSurfaces = mem.null<*u8>();
    *u8 inputSurface = mem.null<u8>();
    **u8 futureSurfaces = mem.null<*u8>();
    **u8 pastSurfacesRight = mem.null<*u8>();
    *u8 inputSurfaceRight = mem.null<u8>();
    **u8 futureSurfacesRight = mem.null<*u8>();
}

comptime assert sizeof(VideoProcessorStream) == 72;
comptime assert offsetof(VideoProcessorStream, inputSurface) == 32;

// ---------------------------------------------------------------- interface IDs

// ID3D11Device {DB6F6DDB-AC77-4E88-8253-819DF9BBF140}
const IID_ID3D11DEVICE = com.Guid { a: 0xdb6f6ddb, b: 0xac77, c: 0x4e88, d: [0x82, 0x53, 0x81, 0x9d, 0xf9, 0xbb, 0xf1, 0x40] };
// ID3D11DeviceChild {1841E5C8-16B0-489B-BCC8-44CFB0D5DEAE}
const IID_ID3D11DEVICECHILD = com.Guid { a: 0x1841e5c8, b: 0x16b0, c: 0x489b, d: [0xbc, 0xc8, 0x44, 0xcf, 0xb0, 0xd5, 0xde, 0xae] };
// ID3D11DeviceContext {C0BFA96C-E089-44FB-8EAF-26F8796190DA}
const IID_ID3D11DEVICECONTEXT = com.Guid { a: 0xc0bfa96c, b: 0xe089, c: 0x44fb, d: [0x8e, 0xaf, 0x26, 0xf8, 0x79, 0x61, 0x90, 0xda] };
// ID3D11DeviceContext1 {BB2C6FAA-B5FB-4082-8E6B-388B8CFA90E1}
const IID_ID3D11DEVICECONTEXT1 = com.Guid { a: 0xbb2c6faa, b: 0xb5fb, c: 0x4082, d: [0x8e, 0x6b, 0x38, 0x8b, 0x8c, 0xfa, 0x90, 0xe1] };
// ID3D11Resource {DC8E63F3-D12B-4952-B47B-5E45026A862D}
const IID_ID3D11RESOURCE = com.Guid { a: 0xdc8e63f3, b: 0xd12b, c: 0x4952, d: [0xb4, 0x7b, 0x5e, 0x45, 0x02, 0x6a, 0x86, 0x2d] };
// ID3D11Buffer {48570B85-D1EE-4FCD-A250-EB350722B037}
const IID_ID3D11BUFFER = com.Guid { a: 0x48570b85, b: 0xd1ee, c: 0x4fcd, d: [0xa2, 0x50, 0xeb, 0x35, 0x07, 0x22, 0xb0, 0x37] };
// ID3D11Texture2D {6F15AAF2-D208-4E89-9AB4-489535D34F9C}
const IID_ID3D11TEXTURE2D = com.Guid { a: 0x6f15aaf2, b: 0xd208, c: 0x4e89, d: [0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c] };
// ID3D11View {839D1216-BB2E-412B-B7F4-A9DBEBE08ED1}
const IID_ID3D11VIEW = com.Guid { a: 0x839d1216, b: 0xbb2e, c: 0x412b, d: [0xb7, 0xf4, 0xa9, 0xdb, 0xeb, 0xe0, 0x8e, 0xd1] };
// ID3D11ShaderResourceView {B0E06FE0-8192-4E1A-B1CA-36D7414710B2}
const IID_ID3D11SHADERRESOURCEVIEW = com.Guid { a: 0xb0e06fe0, b: 0x8192, c: 0x4e1a, d: [0xb1, 0xca, 0x36, 0xd7, 0x41, 0x47, 0x10, 0xb2] };
// ID3D11RenderTargetView {DFDBA067-0B8D-4865-875B-D7B4516CC164}
const IID_ID3D11RENDERTARGETVIEW = com.Guid { a: 0xdfdba067, b: 0x0b8d, c: 0x4865, d: [0x87, 0x5b, 0xd7, 0xb4, 0x51, 0x6c, 0xc1, 0x64] };
// ID3D11DepthStencilView {9FDAC92A-1876-48C3-AFAD-25B94F84A9B6}
const IID_ID3D11DEPTHSTENCILVIEW = com.Guid { a: 0x9fdac92a, b: 0x1876, c: 0x48c3, d: [0xaf, 0xad, 0x25, 0xb9, 0x4f, 0x84, 0xa9, 0xb6] };
// ID3D11UnorderedAccessView {28ACF509-7F5C-48F6-8611-F316010A6380}
const IID_ID3D11UNORDEREDACCESSVIEW = com.Guid { a: 0x28acf509, b: 0x7f5c, c: 0x48f6, d: [0x86, 0x11, 0xf3, 0x16, 0x01, 0x0a, 0x63, 0x80] };
// ID3D11InputLayout {E4819DDC-4CF0-4025-BD26-5DE82A3E07B7}
const IID_ID3D11INPUTLAYOUT = com.Guid { a: 0xe4819ddc, b: 0x4cf0, c: 0x4025, d: [0xbd, 0x26, 0x5d, 0xe8, 0x2a, 0x3e, 0x07, 0xb7] };
// ID3D11VertexShader {3B301D64-D678-4289-8897-22F8928B72F3}
const IID_ID3D11VERTEXSHADER = com.Guid { a: 0x3b301d64, b: 0xd678, c: 0x4289, d: [0x88, 0x97, 0x22, 0xf8, 0x92, 0x8b, 0x72, 0xf3] };
// ID3D11PixelShader {EA82E40D-51DC-4F33-93D4-DB7C9125AE8C}
const IID_ID3D11PIXELSHADER = com.Guid { a: 0xea82e40d, b: 0x51dc, c: 0x4f33, d: [0x93, 0xd4, 0xdb, 0x7c, 0x91, 0x25, 0xae, 0x8c] };
// ID3D11ComputeShader {4F5B196E-C2BD-495E-BD01-1FDED38E4969}
const IID_ID3D11COMPUTESHADER = com.Guid { a: 0x4f5b196e, b: 0xc2bd, c: 0x495e, d: [0xbd, 0x01, 0x1f, 0xde, 0xd3, 0x8e, 0x49, 0x69] };
// ID3D11BlendState {75B68FAA-347D-4159-8F45-A0640F01CD9A}
const IID_ID3D11BLENDSTATE = com.Guid { a: 0x75b68faa, b: 0x347d, c: 0x4159, d: [0x8f, 0x45, 0xa0, 0x64, 0x0f, 0x01, 0xcd, 0x9a] };
// ID3D11DepthStencilState {03823EFB-8D8F-4E1C-9AA2-F64BB2CBFDF1}
const IID_ID3D11DEPTHSTENCILSTATE = com.Guid { a: 0x03823efb, b: 0x8d8f, c: 0x4e1c, d: [0x9a, 0xa2, 0xf6, 0x4b, 0xb2, 0xcb, 0xfd, 0xf1] };
// ID3D11RasterizerState {9BB4AB81-AB1A-4D8F-B506-FC04200B6EE7}
const IID_ID3D11RASTERIZERSTATE = com.Guid { a: 0x9bb4ab81, b: 0xab1a, c: 0x4d8f, d: [0xb5, 0x06, 0xfc, 0x04, 0x20, 0x0b, 0x6e, 0xe7] };
// ID3D11SamplerState {DA6FEA51-564C-4487-9810-F0D0F9B4E3A5}
const IID_ID3D11SAMPLERSTATE = com.Guid { a: 0xda6fea51, b: 0x564c, c: 0x4487, d: [0x98, 0x10, 0xf0, 0xd0, 0xf9, 0xb4, 0xe3, 0xa5] };
// ID3D11Asynchronous {4B35D0CD-1E15-4258-9C98-1B1333F6DD3B}
const IID_ID3D11ASYNCHRONOUS = com.Guid { a: 0x4b35d0cd, b: 0x1e15, c: 0x4258, d: [0x9c, 0x98, 0x1b, 0x13, 0x33, 0xf6, 0xdd, 0x3b] };
// ID3D11Query {D6C00747-87B7-425E-B84D-44D108560AFD}
const IID_ID3D11QUERY = com.Guid { a: 0xd6c00747, b: 0x87b7, c: 0x425e, d: [0xb8, 0x4d, 0x44, 0xd1, 0x08, 0x56, 0x0a, 0xfd] };
// ID3D11CommandList {A24BC4D1-769E-43F7-8013-98FF566C18E2}
const IID_ID3D11COMMANDLIST = com.Guid { a: 0xa24bc4d1, b: 0x769e, c: 0x43f7, d: [0x80, 0x13, 0x98, 0xff, 0x56, 0x6c, 0x18, 0xe2] };
// ID3D11Multithread {9B7E4E00-342C-4106-A19F-4F2704F689F0}
const IID_ID3D11MULTITHREAD = com.Guid { a: 0x9b7e4e00, b: 0x342c, c: 0x4106, d: [0xa1, 0x9f, 0x4f, 0x27, 0x04, 0xf6, 0x89, 0xf0] };
// ID3D11VideoDevice {10EC4D5B-975A-4689-B9E4-D0AAC30FE333}
const IID_ID3D11VIDEODEVICE = com.Guid { a: 0x10ec4d5b, b: 0x975a, c: 0x4689, d: [0xb9, 0xe4, 0xd0, 0xaa, 0xc3, 0x0f, 0xe3, 0x33] };
// ID3D11VideoContext {61F21C45-3C0E-4A74-9CEA-67100D9AD5E4}
const IID_ID3D11VIDEOCONTEXT = com.Guid { a: 0x61f21c45, b: 0x3c0e, c: 0x4a74, d: [0x9c, 0xea, 0x67, 0x10, 0x0d, 0x9a, 0xd5, 0xe4] };
// ID3D11VideoContext1 {A7F026DA-A5F8-4487-A564-15E34357651E}
const IID_ID3D11VIDEOCONTEXT1 = com.Guid { a: 0xa7f026da, b: 0xa5f8, c: 0x4487, d: [0xa5, 0x64, 0x15, 0xe3, 0x43, 0x57, 0x65, 0x1e] };
// ID3D11VideoProcessorEnumerator {31627037-53AB-4200-9061-05FAA9AB45F9}
const IID_ID3D11VIDEOPROCESSORENUMERATOR = com.Guid { a: 0x31627037, b: 0x53ab, c: 0x4200, d: [0x90, 0x61, 0x05, 0xfa, 0xa9, 0xab, 0x45, 0xf9] };
// ID3D11VideoProcessor {1D7B0652-185F-41C6-85CE-0C5BE3D4AE6C}
const IID_ID3D11VIDEOPROCESSOR = com.Guid { a: 0x1d7b0652, b: 0x185f, c: 0x41c6, d: [0x85, 0xce, 0x0c, 0x5b, 0xe3, 0xd4, 0xae, 0x6c] };
// ID3D11VideoProcessorInputView {11EC5A5F-51DC-4945-AB34-6E8C21300EA5}
const IID_ID3D11VIDEOPROCESSORINPUTVIEW = com.Guid { a: 0x11ec5a5f, b: 0x51dc, c: 0x4945, d: [0xab, 0x34, 0x6e, 0x8c, 0x21, 0x30, 0x0e, 0xa5] };
// ID3D11VideoProcessorOutputView {A048285E-25A9-4527-BD93-D68B68C44254}
const IID_ID3D11VIDEOPROCESSOROUTPUTVIEW = com.Guid { a: 0xa048285e, b: 0x25a9, c: 0x4527, d: [0xbd, 0x93, 0xd6, 0x8b, 0x68, 0xc4, 0x42, 0x54] };

// ---------------------------------------------------------------- vtable slots

// D3D11CreateDevice and D3D11CreateDeviceAndSwapChain, from d3d11.dll:
// (adapter, driver type, software module, flags, feature levels, count,
// SDK_VERSION, [swapchain desc, swapchain out,] device out, level out,
// context out)
type CreateDeviceFn = extern c fn(*u8, i32, *u8, u32, *i32, u32, u32, **u8, *i32, **u8) : i32;
type CreateDeviceAndSwapChainFn = extern c fn(*u8, i32, *u8, u32, *i32, u32, u32, *dxgi.SwapChainDesc, **u8, **u8, *i32, **u8) : i32;

// Shapes several slots share
type VoidFn = extern c fn(*u8);
type HrFn = extern c fn(*u8) : i32;
type GetU32Fn = extern c fn(*u8) : u32;
type SetU32Fn = extern c fn(*u8, u32);
// (out): GetImmediateContext, DeviceChild::GetDevice, View::GetResource
type GetObjectFn = extern c fn(*u8, **u8);
// (object): IASetInputLayout, Begin, End, RSSetState, GenerateMips,
// DiscardResource, DiscardView
type SetObjectFn = extern c fn(*u8, *u8);
// (start slot, count, objects): the stages' SetConstantBuffers,
// SetShaderResources and SetSamplers
type SetSlotsFn = extern c fn(*u8, u32, u32, **u8);
// (shader, class instances, count): VSSetShader, PSSetShader, CSSetShader
type SetShaderFn = extern c fn(*u8, *u8, **u8, u32);
// (bytecode, size, class linkage, out): Create*Shader
type CreateShaderFn = extern c fn(*u8, *u8, u64, *u8, **u8) : i32;

// ID3D11Device
const ID3D11DEVICE_CREATEBUFFER = 3;
const ID3D11DEVICE_CREATETEXTURE2D = 5;
const ID3D11DEVICE_CREATESHADERRESOURCEVIEW = 7;
const ID3D11DEVICE_CREATEUNORDEREDACCESSVIEW = 8;
const ID3D11DEVICE_CREATERENDERTARGETVIEW = 9;
const ID3D11DEVICE_CREATEDEPTHSTENCILVIEW = 10;
const ID3D11DEVICE_CREATEINPUTLAYOUT = 11;
const ID3D11DEVICE_CREATEVERTEXSHADER = 12;
const ID3D11DEVICE_CREATEPIXELSHADER = 15;
const ID3D11DEVICE_CREATECOMPUTESHADER = 18;
const ID3D11DEVICE_CREATEBLENDSTATE = 20;
const ID3D11DEVICE_CREATEDEPTHSTENCILSTATE = 21;
const ID3D11DEVICE_CREATERASTERIZERSTATE = 22;
const ID3D11DEVICE_CREATESAMPLERSTATE = 23;
const ID3D11DEVICE_CREATEQUERY = 24;
const ID3D11DEVICE_CREATEDEFERREDCONTEXT = 27;
const ID3D11DEVICE_OPENSHAREDRESOURCE = 28;
const ID3D11DEVICE_CHECKFORMATSUPPORT = 29;
const ID3D11DEVICE_CHECKMULTISAMPLEQUALITYLEVELS = 30;
const ID3D11DEVICE_GETFEATURELEVEL = 37;
const ID3D11DEVICE_GETCREATIONFLAGS = 38;
const ID3D11DEVICE_GETDEVICEREMOVEDREASON = 39;
const ID3D11DEVICE_GETIMMEDIATECONTEXT = 40;
type CreateBufferFn = extern c fn(*u8, *BufferDesc, *SubresourceData, **u8) : i32;
type CreateTexture2DFn = extern c fn(*u8, *Texture2DDesc, *SubresourceData, **u8) : i32;
type CreateShaderResourceViewFn = extern c fn(*u8, *u8, *ShaderResourceViewDesc, **u8) : i32;
type CreateUnorderedAccessViewFn = extern c fn(*u8, *u8, *UnorderedAccessViewDesc, **u8) : i32;
type CreateRenderTargetViewFn = extern c fn(*u8, *u8, *RenderTargetViewDesc, **u8) : i32;
type CreateDepthStencilViewFn = extern c fn(*u8, *u8, *DepthStencilViewDesc, **u8) : i32;
// (elements, count, vertex shader bytecode, size, out)
type CreateInputLayoutFn = extern c fn(*u8, *InputElementDesc, u32, *u8, u64, **u8) : i32;
type CreateBlendStateFn = extern c fn(*u8, *BlendDesc, **u8) : i32;
type CreateDepthStencilStateFn = extern c fn(*u8, *DepthStencilDesc, **u8) : i32;
type CreateRasterizerStateFn = extern c fn(*u8, *RasterizerDesc, **u8) : i32;
type CreateSamplerStateFn = extern c fn(*u8, *SamplerDesc, **u8) : i32;
type CreateQueryFn = extern c fn(*u8, *QueryDesc, **u8) : i32;
type CreateDeferredContextFn = extern c fn(*u8, u32, **u8) : i32;
type OpenSharedResourceFn = extern c fn(*u8, *u8, *com.Guid, **u8) : i32;
type CheckFormatSupportFn = extern c fn(*u8, u32, *u32) : i32;
type CheckMultisampleQualityLevelsFn = extern c fn(*u8, u32, u32, *u32) : i32;

// ID3D11DeviceChild (the base of everything a device makes)
const ID3D11DEVICECHILD_GETDEVICE = 3;

// ID3D11DeviceContext
const ID3D11DEVICECONTEXT_VSSETCONSTANTBUFFERS = 7;
const ID3D11DEVICECONTEXT_PSSETSHADERRESOURCES = 8;
const ID3D11DEVICECONTEXT_PSSETSHADER = 9;
const ID3D11DEVICECONTEXT_PSSETSAMPLERS = 10;
const ID3D11DEVICECONTEXT_VSSETSHADER = 11;
const ID3D11DEVICECONTEXT_DRAWINDEXED = 12;
const ID3D11DEVICECONTEXT_DRAW = 13;
const ID3D11DEVICECONTEXT_MAP = 14;
const ID3D11DEVICECONTEXT_UNMAP = 15;
const ID3D11DEVICECONTEXT_PSSETCONSTANTBUFFERS = 16;
const ID3D11DEVICECONTEXT_IASETINPUTLAYOUT = 17;
const ID3D11DEVICECONTEXT_IASETVERTEXBUFFERS = 18;
const ID3D11DEVICECONTEXT_IASETINDEXBUFFER = 19;
const ID3D11DEVICECONTEXT_DRAWINDEXEDINSTANCED = 20;
const ID3D11DEVICECONTEXT_DRAWINSTANCED = 21;
const ID3D11DEVICECONTEXT_IASETPRIMITIVETOPOLOGY = 24;
const ID3D11DEVICECONTEXT_VSSETSHADERRESOURCES = 25;
const ID3D11DEVICECONTEXT_VSSETSAMPLERS = 26;
const ID3D11DEVICECONTEXT_BEGIN = 27;
const ID3D11DEVICECONTEXT_END = 28;
const ID3D11DEVICECONTEXT_GETDATA = 29;
const ID3D11DEVICECONTEXT_OMSETRENDERTARGETS = 33;
const ID3D11DEVICECONTEXT_OMSETBLENDSTATE = 35;
const ID3D11DEVICECONTEXT_OMSETDEPTHSTENCILSTATE = 36;
const ID3D11DEVICECONTEXT_DRAWINDEXEDINSTANCEDINDIRECT = 39;
const ID3D11DEVICECONTEXT_DRAWINSTANCEDINDIRECT = 40;
const ID3D11DEVICECONTEXT_DISPATCH = 41;
const ID3D11DEVICECONTEXT_DISPATCHINDIRECT = 42;
const ID3D11DEVICECONTEXT_RSSETSTATE = 43;
const ID3D11DEVICECONTEXT_RSSETVIEWPORTS = 44;
const ID3D11DEVICECONTEXT_RSSETSCISSORRECTS = 45;
const ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION = 46;
const ID3D11DEVICECONTEXT_COPYRESOURCE = 47;
const ID3D11DEVICECONTEXT_UPDATESUBRESOURCE = 48;
const ID3D11DEVICECONTEXT_CLEARRENDERTARGETVIEW = 50;
const ID3D11DEVICECONTEXT_CLEARUNORDEREDACCESSVIEWUINT = 51;
const ID3D11DEVICECONTEXT_CLEARUNORDEREDACCESSVIEWFLOAT = 52;
const ID3D11DEVICECONTEXT_CLEARDEPTHSTENCILVIEW = 53;
const ID3D11DEVICECONTEXT_GENERATEMIPS = 54;
const ID3D11DEVICECONTEXT_RESOLVESUBRESOURCE = 57;
const ID3D11DEVICECONTEXT_EXECUTECOMMANDLIST = 58;
const ID3D11DEVICECONTEXT_CSSETSHADERRESOURCES = 67;
const ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS = 68;
const ID3D11DEVICECONTEXT_CSSETSHADER = 69;
const ID3D11DEVICECONTEXT_CSSETSAMPLERS = 70;
const ID3D11DEVICECONTEXT_CSSETCONSTANTBUFFERS = 71;
const ID3D11DEVICECONTEXT_CLEARSTATE = 110;
const ID3D11DEVICECONTEXT_FLUSH = 111;
const ID3D11DEVICECONTEXT_GETTYPE = 112;
const ID3D11DEVICECONTEXT_FINISHCOMMANDLIST = 114;
// (index count, start index, base vertex)
type DrawIndexedFn = extern c fn(*u8, u32, u32, i32);
// (vertex count, start vertex)
type DrawFn = extern c fn(*u8, u32, u32);
// (resource, subresource, MAP_*, MAP_FLAG_*, out)
type MapFn = extern c fn(*u8, *u8, u32, u32, u32, *MappedSubresource) : i32;
type UnmapFn = extern c fn(*u8, *u8, u32);
// (start slot, count, buffers, strides, offsets)
type IaSetVertexBuffersFn = extern c fn(*u8, u32, u32, **u8, *u32, *u32);
// (buffer, FORMAT_R16_UINT or FORMAT_R32_UINT, offset)
type IaSetIndexBufferFn = extern c fn(*u8, *u8, u32, u32);
// (index count per instance, instances, start index, base vertex, start instance)
type DrawIndexedInstancedFn = extern c fn(*u8, u32, u32, u32, i32, u32);
// (vertex count per instance, instances, start vertex, start instance)
type DrawInstancedFn = extern c fn(*u8, u32, u32, u32, u32);
// (async, data, size, ASYNC_GETDATA_*): S_FALSE until the data is ready
type GetDataFn = extern c fn(*u8, *u8, *u8, u32, u32) : i32;
// (count, render target views, depth stencil view)
type OmSetRenderTargetsFn = extern c fn(*u8, u32, **u8, *u8);
// (state, blend factor or null for 1s, sample mask)
type OmSetBlendStateFn = extern c fn(*u8, *u8, *f32, u32);
// (state, stencil reference)
type OmSetDepthStencilStateFn = extern c fn(*u8, *u8, u32);
type DispatchFn = extern c fn(*u8, u32, u32, u32);
// (arguments buffer, made with RESOURCE_MISC_DRAWINDIRECT_ARGS; byte offset)
type IndirectFn = extern c fn(*u8, *u8, u32);
type RsSetViewportsFn = extern c fn(*u8, u32, *Viewport);
type RsSetScissorRectsFn = extern c fn(*u8, u32, *Rect);
// (dst, dst subresource, x, y, z, src, src subresource, box or null for all)
type CopySubresourceRegionFn = extern c fn(*u8, *u8, u32, u32, u32, u32, *u8, u32, *Box);
// (dst, src)
type CopyResourceFn = extern c fn(*u8, *u8, *u8);
// (dst, subresource, box or null, data, row pitch, depth pitch)
type UpdateSubresourceFn = extern c fn(*u8, *u8, u32, *Box, *u8, u32, u32);
// (view, 4 floats)
type ClearRenderTargetViewFn = extern c fn(*u8, *u8, *f32);
type ClearUnorderedAccessViewUintFn = extern c fn(*u8, *u8, *u32);
type ClearUnorderedAccessViewFloatFn = extern c fn(*u8, *u8, *f32);
// (view, CLEAR_*, depth, stencil)
type ClearDepthStencilViewFn = extern c fn(*u8, *u8, u32, f32, u8);
// (dst, dst subresource, src, src subresource, format)
type ResolveSubresourceFn = extern c fn(*u8, *u8, u32, *u8, u32, u32);
// (command list, restore the context's state)
type ExecuteCommandListFn = extern c fn(*u8, *u8, i32);
// (start slot, count, views, initial append counts or null)
type CsSetUnorderedAccessViewsFn = extern c fn(*u8, u32, u32, **u8, *u32);
// (restore the deferred context's state, out)
type FinishCommandListFn = extern c fn(*u8, i32, **u8) : i32;

// ID3D11DeviceContext1 (Direct3D 11.1, Windows 8 and later)
const ID3D11DEVICECONTEXT1_COPYSUBRESOURCEREGION1 = 115;
const ID3D11DEVICECONTEXT1_DISCARDRESOURCE = 117;
const ID3D11DEVICECONTEXT1_DISCARDVIEW = 118;
const ID3D11DEVICECONTEXT1_VSSETCONSTANTBUFFERS1 = 119;
const ID3D11DEVICECONTEXT1_PSSETCONSTANTBUFFERS1 = 123;
const ID3D11DEVICECONTEXT1_CSSETCONSTANTBUFFERS1 = 124;
const ID3D11DEVICECONTEXT1_CLEARVIEW = 132;
// CopySubresourceRegion's, then COPY_* flags
type CopySubresourceRegion1Fn = extern c fn(*u8, *u8, u32, u32, u32, u32, *u8, u32, *Box, u32);
// (start slot, count, buffers, first constants, constant counts), in
// 16-byte constants, each a multiple of 16
type SetConstantBuffers1Fn = extern c fn(*u8, u32, u32, **u8, *u32, *u32);
// (view, 4 floats, rectangles or null, count)
type ClearViewFn = extern c fn(*u8, *u8, *f32, *Rect, u32);

// ID3D11Resource, ID3D11Buffer, ID3D11Texture2D
const ID3D11RESOURCE_GETTYPE = 7;
const ID3D11RESOURCE_SETEVICTIONPRIORITY = 8;
const ID3D11RESOURCE_GETEVICTIONPRIORITY = 9;
const ID3D11BUFFER_GETDESC = 10;
const ID3D11TEXTURE2D_GETDESC = 10;
type GetTypeFn = extern c fn(*u8, *u32);
type BufferGetDescFn = extern c fn(*u8, *BufferDesc);
type Texture2DGetDescFn = extern c fn(*u8, *Texture2DDesc);

// ID3D11View and the views
const ID3D11VIEW_GETRESOURCE = 7;
const ID3D11SHADERRESOURCEVIEW_GETDESC = 8;
const ID3D11RENDERTARGETVIEW_GETDESC = 8;
const ID3D11DEPTHSTENCILVIEW_GETDESC = 8;
const ID3D11UNORDEREDACCESSVIEW_GETDESC = 8;
type ShaderResourceViewGetDescFn = extern c fn(*u8, *ShaderResourceViewDesc);
type RenderTargetViewGetDescFn = extern c fn(*u8, *RenderTargetViewDesc);
type DepthStencilViewGetDescFn = extern c fn(*u8, *DepthStencilViewDesc);
type UnorderedAccessViewGetDescFn = extern c fn(*u8, *UnorderedAccessViewDesc);

// the state objects
const ID3D11BLENDSTATE_GETDESC = 7;
const ID3D11DEPTHSTENCILSTATE_GETDESC = 7;
const ID3D11RASTERIZERSTATE_GETDESC = 7;
const ID3D11SAMPLERSTATE_GETDESC = 7;
type BlendStateGetDescFn = extern c fn(*u8, *BlendDesc);
type DepthStencilStateGetDescFn = extern c fn(*u8, *DepthStencilDesc);
type RasterizerStateGetDescFn = extern c fn(*u8, *RasterizerDesc);
type SamplerStateGetDescFn = extern c fn(*u8, *SamplerDesc);

// ID3D11Asynchronous, ID3D11Query, ID3D11CommandList
const ID3D11ASYNCHRONOUS_GETDATASIZE = 7;
const ID3D11QUERY_GETDESC = 8;
const ID3D11COMMANDLIST_GETCONTEXTFLAGS = 7;
type QueryGetDescFn = extern c fn(*u8, *QueryDesc);

// ID3D11Multithread (d3d11_4.h)
const ID3D11MULTITHREAD_ENTER = 3;
const ID3D11MULTITHREAD_LEAVE = 4;
const ID3D11MULTITHREAD_SETMULTITHREADPROTECTED = 5;
const ID3D11MULTITHREAD_GETMULTITHREADPROTECTED = 6;
// (BOOL) : the BOOL before
type SetMultithreadProtectedFn = extern c fn(*u8, i32) : i32;
type GetMultithreadProtectedFn = extern c fn(*u8) : i32;

// ID3D11VideoDevice
const ID3D11VIDEODEVICE_CREATEVIDEOPROCESSOR = 4;
const ID3D11VIDEODEVICE_CREATEVIDEOPROCESSORINPUTVIEW = 8;
const ID3D11VIDEODEVICE_CREATEVIDEOPROCESSOROUTPUTVIEW = 9;
const ID3D11VIDEODEVICE_CREATEVIDEOPROCESSORENUMERATOR = 10;
// (enumerator, rate conversion index, out)
type CreateVideoProcessorFn = extern c fn(*u8, *u8, u32, **u8) : i32;
// (resource, enumerator, desc, out)
type CreateVideoProcessorInputViewFn = extern c fn(*u8, *u8, *u8, *VideoProcessorInputViewDesc, **u8) : i32;
type CreateVideoProcessorOutputViewFn = extern c fn(*u8, *u8, *u8, *VideoProcessorOutputViewDesc, **u8) : i32;
type CreateVideoProcessorEnumeratorFn = extern c fn(*u8, *VideoProcessorContentDesc, **u8) : i32;

// ID3D11VideoProcessorEnumerator
const ID3D11VIDEOPROCESSORENUMERATOR_GETVIDEOPROCESSORCONTENTDESC = 7;
const ID3D11VIDEOPROCESSORENUMERATOR_CHECKVIDEOPROCESSORFORMAT = 8;
type GetVideoProcessorContentDescFn = extern c fn(*u8, *VideoProcessorContentDesc) : i32;
type CheckVideoProcessorFormatFn = extern c fn(*u8, u32, *u32) : i32;

// ID3D11VideoContext, ID3D11VideoContext1. The first argument after the
// context is the video processor; a stream's index follows it.
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTTARGETRECT = 13;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTBACKGROUNDCOLOR = 14;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTCOLORSPACE = 15;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMFRAMEFORMAT = 27;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMCOLORSPACE = 28;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMSOURCERECT = 30;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMDESTRECT = 31;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMAUTOPROCESSINGMODE = 37;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORBLT = 53;
const ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMROTATION = 63;
const ID3D11VIDEOCONTEXT1_VIDEOPROCESSORSETOUTPUTCOLORSPACE1 = 70;
const ID3D11VIDEOCONTEXT1_VIDEOPROCESSORSETSTREAMCOLORSPACE1 = 74;
// (processor, enable, rect)
type VpSetOutputRectFn = extern c fn(*u8, *u8, i32, *Rect);
// (processor, ycbcr, color)
type VpSetOutputBackgroundColorFn = extern c fn(*u8, *u8, i32, *VideoColor);
// (processor, D3D11_VIDEO_PROCESSOR_COLOR_SPACE bits)
type VpSetOutputColorSpaceFn = extern c fn(*u8, *u8, *u32);
// (processor, stream, value): frame format, auto processing mode (a BOOL)
type VpSetStreamU32Fn = extern c fn(*u8, *u8, u32, u32);
type VpSetStreamColorSpaceFn = extern c fn(*u8, *u8, u32, *u32);
// (processor, stream, enable, rect)
type VpSetStreamRectFn = extern c fn(*u8, *u8, u32, i32, *Rect);
// (processor, stream, enable, rotation)
type VpSetStreamRotationFn = extern c fn(*u8, *u8, u32, i32, u32);
// (processor, output view, output frame, stream count, streams)
type VideoProcessorBltFn = extern c fn(*u8, *u8, *u8, u32, u32, *VideoProcessorStream) : i32;
// (processor, DXGI color space)
type VpSetOutputColorSpace1Fn = extern c fn(*u8, *u8, u32);
// (processor, stream, DXGI color space)
type VpSetStreamColorSpace1Fn = extern c fn(*u8, *u8, u32, u32);

// ---------------------------------------------------------------- making a device

// Created is what createDevice makes: the device, its immediate context
// and the feature level it got (FEATURE_LEVEL_*).
struct Created {
    Device device;
    DeviceContext context;
    int featureLevel;
}

// createDevice makes a device and its immediate context (D3D11CreateDevice)
// with driverType DRIVER_TYPE_HARDWARE or DRIVER_TYPE_WARP (WARP, the
// software rasterizer, is on every Windows), or on an adapter from
// dxgi.Factory.adapters with DRIVER_TYPE_UNKNOWN. flags are
// CREATE_DEVICE_* (BGRA_SUPPORT for Direct2D and desktop formats,
// VIDEO_SUPPORT for the video processor, DEBUG for the SDK layers' checks);
// featureLevels are the levels to try in order, [] for Direct3D's own list
// (11_0 down to 9_1).
fn createDevice(int driverType, int flags = 0, view List<int> featureLevels = [], dxgi.Adapter? adapter = null) : Created ! com.HrError unsafe {
    let p = d3d11Proc("D3D11CreateDevice")?;
    var levels = List<i32>.withCapacity(featureLevels.len());
    for l in featureLevels { ref levels.push(i32.wrap(l)); }
    let lp = levels.len() == 0 ? mem.null<i32>() : levels.asSlice().data();
    let ap = adapter != null ? adapter.raw() : mem.null<u8>();
    var dev = mem.null<u8>();
    var ctx = mem.null<u8>();
    var i32 got = 0;
    let hr = core.bitcast<CreateDeviceFn>(p)(ap, i32.wrap(driverType), mem.null<u8>(), u32.wrap(flags), lp, u32.wrap(levels.len()), u32(SDK_VERSION),
        mem.addr(dev), mem.addr(got), mem.addr(ctx));
    com.check(hr, "D3D11CreateDevice")?;
    Created { device: Device { ptr: com.Ptr.attach(dev) }, context: DeviceContext { ptr: com.Ptr.attach(ctx) }, featureLevel: int(got) }
}

// CreatedWithSwapChain is what createDeviceAndSwapChain makes.
struct CreatedWithSwapChain {
    Device device;
    DeviceContext context;
    dxgi.SwapChain swapChain;
    int featureLevel;
}

// createDeviceAndSwapChain is createDevice with a swapchain for the window
// in desc (D3D11CreateDeviceAndSwapChain). It fails with
// DXGI_ERROR_NOT_CURRENTLY_AVAILABLE where there is no desktop to present
// to (a service, an ssh session).
fn createDeviceAndSwapChain(int driverType, dxgi.SwapChainDesc desc, int flags = 0, view List<int> featureLevels = [], dxgi.Adapter? adapter = null) : CreatedWithSwapChain ! com.HrError unsafe {
    let p = d3d11Proc("D3D11CreateDeviceAndSwapChain")?;
    var levels = List<i32>.withCapacity(featureLevels.len());
    for l in featureLevels { ref levels.push(i32.wrap(l)); }
    let lp = levels.len() == 0 ? mem.null<i32>() : levels.asSlice().data();
    let ap = adapter != null ? adapter.raw() : mem.null<u8>();
    var d = desc;
    var swap = mem.null<u8>();
    var dev = mem.null<u8>();
    var ctx = mem.null<u8>();
    var i32 got = 0;
    let hr = core.bitcast<CreateDeviceAndSwapChainFn>(p)(ap, i32.wrap(driverType), mem.null<u8>(), u32.wrap(flags), lp, u32.wrap(levels.len()), u32(SDK_VERSION),
        mem.addr(d), mem.addr(swap), mem.addr(dev), mem.addr(got), mem.addr(ctx));
    com.check(hr, "D3D11CreateDeviceAndSwapChain")?;
    CreatedWithSwapChain {
        device: Device { ptr: com.Ptr.attach(dev) },
        context: DeviceContext { ptr: com.Ptr.attach(ctx) },
        swapChain: dxgi.SwapChain { ptr: com.Ptr.attach(swap) },
        featureLevel: int(got),
    }
}

// d3d11Proc finds an export of d3d11.dll: ERROR_MOD_NOT_FOUND or
// ERROR_PROC_NOT_FOUND (as HRESULTs) when it is not there.
fn d3d11Proc(str name) : *u8 ! com.HrError unsafe {
    let lib = dl.open("d3d11.dll");
    if lib == null { return com.HrError { call: "LoadLibrary d3d11.dll", hr: com.fromWin32(126) }; }
    let p = lib.sym(name);
    if mem.isNull(p) { return com.HrError { call: "GetProcAddress {name}", hr: com.fromWin32(127) }; }
    p
}

// raws is the interface pointers of a list of wrappers, for the calls that
// take arrays of them. A null wrapper is a null pointer (an unbound slot).
fn raws<T: Unknown>(view List<T> xs) : List<*u8> {
    var out = List<*u8>.withCapacity(xs.len());
    for x in xs { ref out.push(x.raw()); }
    out
}

fn u32s(view List<int> xs) : List<u32> {
    var out = List<u32>.withCapacity(xs.len());
    for x in xs { ref out.push(u32.wrap(x)); }
    out
}

// ---------------------------------------------------------------- interfaces

// Unknown is IUnknown, the base of every interface here: an owned
// reference (ptr). A wrapper built over com.Ptr.none() is a null object,
// which the Set calls take to unbind a slot.
struct Unknown {
    com.Ptr ptr;

    // raw is the interface pointer, still owned by this value.
    fn raw(view self) : *u8 { self.ptr.raw() }

    fn isNull(view self) : bool { self.ptr.isNull() }

    // cast is QueryInterface for iid.
    fn cast(view self, com.Guid iid) : com.Ptr ! com.HrError { self.ptr.cast(iid) }
}

// Device is ID3D11Device: what makes resources, views, shaders and state.
// It may be used from any thread (unless made CREATE_DEVICE_SINGLETHREADED);
// its immediate context may not.
struct Device : Unknown {
    // createBuffer makes a buffer; init is its data (one SubresourceData,
    // needed for USAGE_IMMUTABLE).
    fn createBuffer(view self, BufferDesc desc, view List<SubresourceData> init = []) : Buffer ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateBufferFn f = self.ptr.method(ID3D11DEVICE_CREATEBUFFER);
        com.check(f(self.raw(), mem.addr(d), initData(init), mem.addr(out)), "ID3D11Device::CreateBuffer")?;
        Buffer { ptr: com.Ptr.attach(out) }
    }

    // createTexture2D makes a 2D texture; init is its data, one
    // SubresourceData per level of each slice, or [].
    fn createTexture2D(view self, Texture2DDesc desc, view List<SubresourceData> init = []) : Texture2D ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateTexture2DFn f = self.ptr.method(ID3D11DEVICE_CREATETEXTURE2D);
        com.check(f(self.raw(), mem.addr(d), initData(init), mem.addr(out)), "ID3D11Device::CreateTexture2D")?;
        Texture2D { ptr: com.Ptr.attach(out) }
    }

    // createShaderResourceView views a resource for shaders to read; no
    // desc views all of it as it is.
    fn createShaderResourceView(view self, view Resource r, ShaderResourceViewDesc? desc = null) : ShaderResourceView ! com.HrError unsafe {
        var d = desc ?? ShaderResourceViewDesc {};
        var out = mem.null<u8>();
        let CreateShaderResourceViewFn f = self.ptr.method(ID3D11DEVICE_CREATESHADERRESOURCEVIEW);
        com.check(f(self.raw(), r.raw(), desc != null ? mem.addr(d) : mem.null<ShaderResourceViewDesc>(), mem.addr(out)), "ID3D11Device::CreateShaderResourceView")?;
        ShaderResourceView { ptr: com.Ptr.attach(out) }
    }

    fn createUnorderedAccessView(view self, view Resource r, UnorderedAccessViewDesc? desc = null) : UnorderedAccessView ! com.HrError unsafe {
        var d = desc ?? UnorderedAccessViewDesc {};
        var out = mem.null<u8>();
        let CreateUnorderedAccessViewFn f = self.ptr.method(ID3D11DEVICE_CREATEUNORDEREDACCESSVIEW);
        com.check(f(self.raw(), r.raw(), desc != null ? mem.addr(d) : mem.null<UnorderedAccessViewDesc>(), mem.addr(out)), "ID3D11Device::CreateUnorderedAccessView")?;
        UnorderedAccessView { ptr: com.Ptr.attach(out) }
    }

    fn createRenderTargetView(view self, view Resource r, RenderTargetViewDesc? desc = null) : RenderTargetView ! com.HrError unsafe {
        var d = desc ?? RenderTargetViewDesc {};
        var out = mem.null<u8>();
        let CreateRenderTargetViewFn f = self.ptr.method(ID3D11DEVICE_CREATERENDERTARGETVIEW);
        com.check(f(self.raw(), r.raw(), desc != null ? mem.addr(d) : mem.null<RenderTargetViewDesc>(), mem.addr(out)), "ID3D11Device::CreateRenderTargetView")?;
        RenderTargetView { ptr: com.Ptr.attach(out) }
    }

    fn createDepthStencilView(view self, view Resource r, DepthStencilViewDesc? desc = null) : DepthStencilView ! com.HrError unsafe {
        var d = desc ?? DepthStencilViewDesc {};
        var out = mem.null<u8>();
        let CreateDepthStencilViewFn f = self.ptr.method(ID3D11DEVICE_CREATEDEPTHSTENCILVIEW);
        com.check(f(self.raw(), r.raw(), desc != null ? mem.addr(d) : mem.null<DepthStencilViewDesc>(), mem.addr(out)), "ID3D11Device::CreateDepthStencilView")?;
        DepthStencilView { ptr: com.Ptr.attach(out) }
    }

    // createInputLayout describes the vertex buffers to the vertex shader
    // whose bytecode (DXBC) is given.
    fn createInputLayout(view self, view List<InputElementDesc> elements, view List<u8> vsBytecode) : InputLayout ! com.HrError unsafe {
        var out = mem.null<u8>();
        let CreateInputLayoutFn f = self.ptr.method(ID3D11DEVICE_CREATEINPUTLAYOUT);
        com.check(f(self.raw(), elements.asSlice().data(), u32.wrap(elements.len()), vsBytecode.asSlice().data(), u64(vsBytecode.len()), mem.addr(out)), "ID3D11Device::CreateInputLayout")?;
        InputLayout { ptr: com.Ptr.attach(out) }
    }

    // createVertexShader, createPixelShader and createComputeShader make
    // shaders from DXBC (shader model 5.0 at feature level 11).
    fn createVertexShader(view self, view List<u8> bytecode) : VertexShader ! com.HrError unsafe {
        VertexShader { ptr: self.createShader(ID3D11DEVICE_CREATEVERTEXSHADER, bytecode, "ID3D11Device::CreateVertexShader")? }
    }

    fn createPixelShader(view self, view List<u8> bytecode) : PixelShader ! com.HrError unsafe {
        PixelShader { ptr: self.createShader(ID3D11DEVICE_CREATEPIXELSHADER, bytecode, "ID3D11Device::CreatePixelShader")? }
    }

    fn createComputeShader(view self, view List<u8> bytecode) : ComputeShader ! com.HrError unsafe {
        ComputeShader { ptr: self.createShader(ID3D11DEVICE_CREATECOMPUTESHADER, bytecode, "ID3D11Device::CreateComputeShader")? }
    }

    priv fn createShader(view self, int slot, view List<u8> bytecode, str call) : com.Ptr ! com.HrError unsafe {
        var out = mem.null<u8>();
        let CreateShaderFn f = self.ptr.method(slot);
        com.check(f(self.raw(), bytecode.asSlice().data(), u64(bytecode.len()), mem.null<u8>(), mem.addr(out)), call)?;
        com.Ptr.attach(out)
    }

    fn createBlendState(view self, BlendDesc desc) : BlendState ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateBlendStateFn f = self.ptr.method(ID3D11DEVICE_CREATEBLENDSTATE);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11Device::CreateBlendState")?;
        BlendState { ptr: com.Ptr.attach(out) }
    }

    fn createDepthStencilState(view self, DepthStencilDesc desc) : DepthStencilState ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateDepthStencilStateFn f = self.ptr.method(ID3D11DEVICE_CREATEDEPTHSTENCILSTATE);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11Device::CreateDepthStencilState")?;
        DepthStencilState { ptr: com.Ptr.attach(out) }
    }

    fn createRasterizerState(view self, RasterizerDesc desc) : RasterizerState ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateRasterizerStateFn f = self.ptr.method(ID3D11DEVICE_CREATERASTERIZERSTATE);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11Device::CreateRasterizerState")?;
        RasterizerState { ptr: com.Ptr.attach(out) }
    }

    fn createSamplerState(view self, SamplerDesc desc) : SamplerState ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateSamplerStateFn f = self.ptr.method(ID3D11DEVICE_CREATESAMPLERSTATE);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11Device::CreateSamplerState")?;
        SamplerState { ptr: com.Ptr.attach(out) }
    }

    // createQuery makes a query (QUERY_EVENT, QUERY_TIMESTAMP, ...).
    fn createQuery(view self, QueryDesc desc) : Query ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateQueryFn f = self.ptr.method(ID3D11DEVICE_CREATEQUERY);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11Device::CreateQuery")?;
        Query { ptr: com.Ptr.attach(out) }
    }

    // createDeferredContext makes a context that records commands into a
    // CommandList (finishCommandList) for the immediate context to run.
    fn createDeferredContext(view self) : DeviceContext ! com.HrError unsafe {
        var out = mem.null<u8>();
        let CreateDeferredContextFn f = self.ptr.method(ID3D11DEVICE_CREATEDEFERREDCONTEXT);
        com.check(f(self.raw(), 0, mem.addr(out)), "ID3D11Device::CreateDeferredContext")?;
        DeviceContext { ptr: com.Ptr.attach(out) }
    }

    // openSharedResource opens a resource another device shared (by
    // dxgi.Resource.getSharedHandle) as its iid interface.
    fn openSharedResource(view self, *u8 handle, com.Guid iid) : com.Ptr ! com.HrError unsafe {
        var id = iid;
        var out = mem.null<u8>();
        let OpenSharedResourceFn f = self.ptr.method(ID3D11DEVICE_OPENSHAREDRESOURCE);
        com.check(f(self.raw(), handle, mem.addr(id), mem.addr(out)), "ID3D11Device::OpenSharedResource")?;
        com.Ptr.attach(out)
    }

    // checkFormatSupport is a format's FORMAT_SUPPORT_* bits on this device.
    fn checkFormatSupport(view self, int format) : int ! com.HrError unsafe {
        var u32 bits = 0;
        let CheckFormatSupportFn f = self.ptr.method(ID3D11DEVICE_CHECKFORMATSUPPORT);
        com.check(f(self.raw(), u32.wrap(format), mem.addr(bits)), "ID3D11Device::CheckFormatSupport")?;
        int(bits)
    }

    // checkMultisampleQualityLevels is how many quality levels a format
    // has with sampleCount samples; 0 when it can't be multisampled so.
    fn checkMultisampleQualityLevels(view self, int format, int sampleCount) : int ! com.HrError unsafe {
        var u32 n = 0;
        let CheckMultisampleQualityLevelsFn f = self.ptr.method(ID3D11DEVICE_CHECKMULTISAMPLEQUALITYLEVELS);
        com.check(f(self.raw(), u32.wrap(format), u32.wrap(sampleCount), mem.addr(n)), "ID3D11Device::CheckMultisampleQualityLevels")?;
        int(n)
    }

    // getFeatureLevel is the device's FEATURE_LEVEL_*.
    fn getFeatureLevel(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11DEVICE_GETFEATURELEVEL);
        int(f(self.raw()))
    }

    // getCreationFlags is the CREATE_DEVICE_* flags it was made with.
    fn getCreationFlags(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11DEVICE_GETCREATIONFLAGS);
        int(f(self.raw()))
    }

    // getDeviceRemovedReason is S_OK, or why the device was lost
    // (DXGI_ERROR_DEVICE_REMOVED, _HUNG, _RESET, ...).
    fn getDeviceRemovedReason(view self) : i32 unsafe {
        let HrFn f = self.ptr.method(ID3D11DEVICE_GETDEVICEREMOVEDREASON);
        f(self.raw())
    }

    fn getImmediateContext(view self) : DeviceContext unsafe {
        var out = mem.null<u8>();
        let GetObjectFn f = self.ptr.method(ID3D11DEVICE_GETIMMEDIATECONTEXT);
        f(self.raw(), mem.addr(out));
        DeviceContext { ptr: com.Ptr.attach(out) }
    }

    // dxgiDevice is the device as DXGI sees it, for its adapter and GPU
    // priority.
    fn dxgiDevice(view self) : dxgi.Device ! com.HrError { dxgi.Device { ptr: self.ptr.cast(dxgi.IID_IDXGIDEVICE)? } }

    // multithread is the device's ID3D11Multithread, to share its
    // immediate context between threads (Media Foundation does).
    fn multithread(view self) : Multithread ! com.HrError { Multithread { ptr: self.ptr.cast(IID_ID3D11MULTITHREAD)? } }

    // videoDevice is the device's ID3D11VideoDevice (made with
    // CREATE_DEVICE_VIDEO_SUPPORT).
    fn videoDevice(view self) : VideoDevice ! com.HrError { VideoDevice { ptr: self.ptr.cast(IID_ID3D11VIDEODEVICE)? } }
}

fn initData(view List<SubresourceData> init) : *SubresourceData unsafe { init.len() == 0 ? mem.null<SubresourceData>() : init.asSlice().data() }

// DeviceChild is ID3D11DeviceChild: anything a device made.
struct DeviceChild : Unknown {
    fn getDevice(view self) : Device unsafe {
        var out = mem.null<u8>();
        let GetObjectFn f = self.ptr.method(ID3D11DEVICECHILD_GETDEVICE);
        f(self.raw(), mem.addr(out));
        Device { ptr: com.Ptr.attach(out) }
    }
}

// Resource is ID3D11Resource: a buffer or texture.
struct Resource : DeviceChild {
    // getType is its RESOURCE_DIMENSION_*.
    fn getType(view self) : int unsafe {
        var u32 t = 0;
        let GetTypeFn f = self.ptr.method(ID3D11RESOURCE_GETTYPE);
        f(self.raw(), mem.addr(t));
        int(t)
    }

    fn setEvictionPriority(view self, int priority) unsafe {
        let SetU32Fn f = self.ptr.method(ID3D11RESOURCE_SETEVICTIONPRIORITY);
        f(self.raw(), u32.wrap(priority));
    }

    fn getEvictionPriority(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11RESOURCE_GETEVICTIONPRIORITY);
        int(f(self.raw()))
    }

    // dxgiResource is the resource as DXGI sees it, for its shared handle.
    fn dxgiResource(view self) : dxgi.Resource ! com.HrError { dxgi.Resource { ptr: self.ptr.cast(dxgi.IID_IDXGIRESOURCE)? } }
}

// Buffer is ID3D11Buffer.
struct Buffer : Resource {
    fn getDesc(view self) : BufferDesc unsafe {
        var d = BufferDesc {};
        let BufferGetDescFn f = self.ptr.method(ID3D11BUFFER_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

// Texture2D is ID3D11Texture2D.
struct Texture2D : Resource {
    fn getDesc(view self) : Texture2DDesc unsafe {
        var d = Texture2DDesc {};
        let Texture2DGetDescFn f = self.ptr.method(ID3D11TEXTURE2D_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

// View is ID3D11View, the base of the views.
struct View : DeviceChild {
    // getResource is the resource viewed.
    fn getResource(view self) : Resource unsafe {
        var out = mem.null<u8>();
        let GetObjectFn f = self.ptr.method(ID3D11VIEW_GETRESOURCE);
        f(self.raw(), mem.addr(out));
        Resource { ptr: com.Ptr.attach(out) }
    }
}

struct ShaderResourceView : View {
    fn getDesc(view self) : ShaderResourceViewDesc unsafe {
        var d = ShaderResourceViewDesc {};
        let ShaderResourceViewGetDescFn f = self.ptr.method(ID3D11SHADERRESOURCEVIEW_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct RenderTargetView : View {
    fn getDesc(view self) : RenderTargetViewDesc unsafe {
        var d = RenderTargetViewDesc {};
        let RenderTargetViewGetDescFn f = self.ptr.method(ID3D11RENDERTARGETVIEW_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct DepthStencilView : View {
    fn getDesc(view self) : DepthStencilViewDesc unsafe {
        var d = DepthStencilViewDesc {};
        let DepthStencilViewGetDescFn f = self.ptr.method(ID3D11DEPTHSTENCILVIEW_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct UnorderedAccessView : View {
    fn getDesc(view self) : UnorderedAccessViewDesc unsafe {
        var d = UnorderedAccessViewDesc {};
        let UnorderedAccessViewGetDescFn f = self.ptr.method(ID3D11UNORDEREDACCESSVIEW_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

// The shaders and the input layout have no methods of their own.
struct InputLayout : DeviceChild {}

struct VertexShader : DeviceChild {}

struct PixelShader : DeviceChild {}

struct ComputeShader : DeviceChild {}

struct BlendState : DeviceChild {
    fn getDesc(view self) : BlendDesc unsafe {
        var d = BlendDesc {};
        let BlendStateGetDescFn f = self.ptr.method(ID3D11BLENDSTATE_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct DepthStencilState : DeviceChild {
    fn getDesc(view self) : DepthStencilDesc unsafe {
        var d = DepthStencilDesc {};
        let DepthStencilStateGetDescFn f = self.ptr.method(ID3D11DEPTHSTENCILSTATE_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct RasterizerState : DeviceChild {
    fn getDesc(view self) : RasterizerDesc unsafe {
        var d = RasterizerDesc {};
        let RasterizerStateGetDescFn f = self.ptr.method(ID3D11RASTERIZERSTATE_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

struct SamplerState : DeviceChild {
    fn getDesc(view self) : SamplerDesc unsafe {
        var d = SamplerDesc {};
        let SamplerStateGetDescFn f = self.ptr.method(ID3D11SAMPLERSTATE_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

// Asynchronous is ID3D11Asynchronous: what begin, end and getData take.
struct Asynchronous : DeviceChild {
    // getDataSize is how many bytes getData writes.
    fn getDataSize(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11ASYNCHRONOUS_GETDATASIZE);
        int(f(self.raw()))
    }
}

// Query is ID3D11Query.
struct Query : Asynchronous {
    fn getDesc(view self) : QueryDesc unsafe {
        var d = QueryDesc {};
        let QueryGetDescFn f = self.ptr.method(ID3D11QUERY_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }
}

// CommandList is ID3D11CommandList: commands a deferred context recorded.
struct CommandList : DeviceChild {
    fn getContextFlags(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11COMMANDLIST_GETCONTEXTFLAGS);
        int(f(self.raw()))
    }
}

// DeviceContext is ID3D11DeviceContext: where commands are given. The
// immediate context is for one thread at a time. The Set calls bind the
// objects for later draws; null wrappers in their lists unbind slots.
struct DeviceContext : DeviceChild {
    // map makes a subresource's memory reachable (MAP_READ of a
    // USAGE_STAGING resource, MAP_WRITE_DISCARD of a USAGE_DYNAMIC one);
    // unmap it before the GPU uses it. With MAP_FLAG_DO_NOT_WAIT a busy
    // resource fails with DXGI_ERROR_WAS_STILL_DRAWING.
    fn map(view self, view Resource r, int subresource, int mapType, int flags = 0) : MappedSubresource ! com.HrError unsafe {
        var m = MappedSubresource {};
        let MapFn f = self.ptr.method(ID3D11DEVICECONTEXT_MAP);
        com.check(f(self.raw(), r.raw(), u32.wrap(subresource), u32.wrap(mapType), u32.wrap(flags), mem.addr(m)), "ID3D11DeviceContext::Map")?;
        m
    }

    fn unmap(view self, view Resource r, int subresource) unsafe {
        let UnmapFn f = self.ptr.method(ID3D11DEVICECONTEXT_UNMAP);
        f(self.raw(), r.raw(), u32.wrap(subresource));
    }

    // copyResource copies a whole resource into another of the same size
    // and format.
    fn copyResource(view self, view Resource dst, view Resource src) unsafe {
        let CopyResourceFn f = self.ptr.method(ID3D11DEVICECONTEXT_COPYRESOURCE);
        f(self.raw(), dst.raw(), src.raw());
    }

    // copySubresourceRegion copies box (all of it: null) of a source
    // subresource to x, y, z of a destination one.
    fn copySubresourceRegion(view self, view Resource dst, int dstSubresource, int x, int y, int z, view Resource src, int srcSubresource, Box? box = null) unsafe {
        var b = box ?? Box {};
        let CopySubresourceRegionFn f = self.ptr.method(ID3D11DEVICECONTEXT_COPYSUBRESOURCEREGION);
        f(self.raw(), dst.raw(), u32.wrap(dstSubresource), u32.wrap(x), u32.wrap(y), u32.wrap(z), src.raw(), u32.wrap(srcSubresource),
            box != null ? mem.addr(b) : mem.null<Box>());
    }

    // updateSubresource copies bytes from memory into box (all: null) of a
    // USAGE_DEFAULT subresource.
    fn updateSubresource(view self, view Resource dst, int subresource, Box? box, *u8 data, int rowPitch, int depthPitch = 0) unsafe {
        var b = box ?? Box {};
        let UpdateSubresourceFn f = self.ptr.method(ID3D11DEVICECONTEXT_UPDATESUBRESOURCE);
        f(self.raw(), dst.raw(), u32.wrap(subresource), box != null ? mem.addr(b) : mem.null<Box>(), data, u32.wrap(rowPitch), u32.wrap(depthPitch));
    }

    // resolveSubresource resolves a multisampled subresource into a
    // single-sample one, as format.
    fn resolveSubresource(view self, view Resource dst, int dstSubresource, view Resource src, int srcSubresource, int format) unsafe {
        let ResolveSubresourceFn f = self.ptr.method(ID3D11DEVICECONTEXT_RESOLVESUBRESOURCE);
        f(self.raw(), dst.raw(), u32.wrap(dstSubresource), src.raw(), u32.wrap(srcSubresource), u32.wrap(format));
    }

    // generateMips fills the levels below the top of a texture made with
    // RESOURCE_MISC_GENERATE_MIPS.
    fn generateMips(view self, view ShaderResourceView v) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT_GENERATEMIPS);
        f(self.raw(), v.raw());
    }

    fn clearRenderTargetView(view self, view RenderTargetView v, [4]f32 color) unsafe {
        var c = color;
        let ClearRenderTargetViewFn f = self.ptr.method(ID3D11DEVICECONTEXT_CLEARRENDERTARGETVIEW);
        f(self.raw(), v.raw(), mem.cast<f32>(mem.addr(c)));
    }

    // clearDepthStencilView clears depth and stencil (flags CLEAR_DEPTH,
    // CLEAR_STENCIL).
    fn clearDepthStencilView(view self, view DepthStencilView v, int flags, f32 depth, int stencil = 0) unsafe {
        let ClearDepthStencilViewFn f = self.ptr.method(ID3D11DEVICECONTEXT_CLEARDEPTHSTENCILVIEW);
        f(self.raw(), v.raw(), u32.wrap(flags), depth, u8.wrap(stencil));
    }

    fn clearUnorderedAccessViewUint(view self, view UnorderedAccessView v, [4]u32 values) unsafe {
        var x = values;
        let ClearUnorderedAccessViewUintFn f = self.ptr.method(ID3D11DEVICECONTEXT_CLEARUNORDEREDACCESSVIEWUINT);
        f(self.raw(), v.raw(), mem.cast<u32>(mem.addr(x)));
    }

    fn clearUnorderedAccessViewFloat(view self, view UnorderedAccessView v, [4]f32 values) unsafe {
        var x = values;
        let ClearUnorderedAccessViewFloatFn f = self.ptr.method(ID3D11DEVICECONTEXT_CLEARUNORDEREDACCESSVIEWFLOAT);
        f(self.raw(), v.raw(), mem.cast<f32>(mem.addr(x)));
    }

    fn iaSetInputLayout(view self, view InputLayout l) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT_IASETINPUTLAYOUT);
        f(self.raw(), l.raw());
    }

    // iaSetVertexBuffers binds vertex buffers from slot start, with each
    // one's stride and offset in bytes.
    fn iaSetVertexBuffers(view self, int start, view List<Buffer> buffers, view List<int> strides, view List<int> offsets) unsafe {
        let n = buffers.len();
        if strides.len() != n || offsets.len() != n { panic("d3d11.iaSetVertexBuffers: {n} buffers, {strides.len()} strides, {offsets.len()} offsets"); }
        let r = raws(buffers);
        let s = u32s(strides);
        let o = u32s(offsets);
        let IaSetVertexBuffersFn f = self.ptr.method(ID3D11DEVICECONTEXT_IASETVERTEXBUFFERS);
        f(self.raw(), u32.wrap(start), u32.wrap(n), r.asSlice().data(), s.asSlice().data(), o.asSlice().data());
    }

    // iaSetIndexBuffer binds the index buffer (FORMAT_R16_UINT or
    // FORMAT_R32_UINT), from offset bytes in.
    fn iaSetIndexBuffer(view self, view Buffer b, int format, int offset = 0) unsafe {
        let IaSetIndexBufferFn f = self.ptr.method(ID3D11DEVICECONTEXT_IASETINDEXBUFFER);
        f(self.raw(), b.raw(), u32.wrap(format), u32.wrap(offset));
    }

    // iaSetPrimitiveTopology sets what the vertices draw (PRIMITIVE_TOPOLOGY_*).
    fn iaSetPrimitiveTopology(view self, int topology) unsafe {
        let SetU32Fn f = self.ptr.method(ID3D11DEVICECONTEXT_IASETPRIMITIVETOPOLOGY);
        f(self.raw(), u32.wrap(topology));
    }

    fn vsSetShader(view self, view VertexShader s) unsafe { self.setShader(ID3D11DEVICECONTEXT_VSSETSHADER, s.raw()); }

    fn psSetShader(view self, view PixelShader s) unsafe { self.setShader(ID3D11DEVICECONTEXT_PSSETSHADER, s.raw()); }

    fn csSetShader(view self, view ComputeShader s) unsafe { self.setShader(ID3D11DEVICECONTEXT_CSSETSHADER, s.raw()); }

    priv fn setShader(view self, int slot, *u8 shader) unsafe {
        let SetShaderFn f = self.ptr.method(slot);
        f(self.raw(), shader, mem.null<*u8>(), 0);
    }

    // The stages' constant buffers, shader resource views and samplers,
    // from slot start.
    fn vsSetConstantBuffers(view self, int start, view List<Buffer> buffers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_VSSETCONSTANTBUFFERS, start, raws(buffers)); }

    fn psSetConstantBuffers(view self, int start, view List<Buffer> buffers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_PSSETCONSTANTBUFFERS, start, raws(buffers)); }

    fn csSetConstantBuffers(view self, int start, view List<Buffer> buffers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_CSSETCONSTANTBUFFERS, start, raws(buffers)); }

    fn vsSetShaderResources(view self, int start, view List<ShaderResourceView> views) unsafe { self.setSlots(ID3D11DEVICECONTEXT_VSSETSHADERRESOURCES, start, raws(views)); }

    fn psSetShaderResources(view self, int start, view List<ShaderResourceView> views) unsafe { self.setSlots(ID3D11DEVICECONTEXT_PSSETSHADERRESOURCES, start, raws(views)); }

    fn csSetShaderResources(view self, int start, view List<ShaderResourceView> views) unsafe { self.setSlots(ID3D11DEVICECONTEXT_CSSETSHADERRESOURCES, start, raws(views)); }

    fn vsSetSamplers(view self, int start, view List<SamplerState> samplers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_VSSETSAMPLERS, start, raws(samplers)); }

    fn psSetSamplers(view self, int start, view List<SamplerState> samplers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_PSSETSAMPLERS, start, raws(samplers)); }

    fn csSetSamplers(view self, int start, view List<SamplerState> samplers) unsafe { self.setSlots(ID3D11DEVICECONTEXT_CSSETSAMPLERS, start, raws(samplers)); }

    priv fn setSlots(view self, int slot, int start, view List<*u8> objects) unsafe {
        let SetSlotsFn f = self.ptr.method(slot);
        f(self.raw(), u32.wrap(start), u32.wrap(objects.len()), objects.asSlice().data());
    }

    // csSetUnorderedAccessViews binds a compute shader's writable views
    // from slot start, keeping append buffers' counts.
    fn csSetUnorderedAccessViews(view self, int start, view List<UnorderedAccessView> views) unsafe {
        let r = raws(views);
        let CsSetUnorderedAccessViewsFn f = self.ptr.method(ID3D11DEVICECONTEXT_CSSETUNORDEREDACCESSVIEWS);
        f(self.raw(), u32.wrap(start), u32.wrap(r.len()), r.asSlice().data(), mem.null<u32>());
    }

    // omSetRenderTargets binds the render targets and depth buffer (a
    // null DepthStencilView for none).
    fn omSetRenderTargets(view self, view List<RenderTargetView> targets, view DepthStencilView depth) unsafe {
        let r = raws(targets);
        let OmSetRenderTargetsFn f = self.ptr.method(ID3D11DEVICECONTEXT_OMSETRENDERTARGETS);
        f(self.raw(), u32.wrap(r.len()), r.asSlice().data(), depth.raw());
    }

    // omSetBlendState sets blending; blendFactor is what BLEND_BLEND_FACTOR
    // reads.
    fn omSetBlendState(view self, view BlendState s, [4]f32 blendFactor = [1.0, 1.0, 1.0, 1.0], int sampleMask = 4294967295) unsafe {
        var bf = blendFactor;
        let OmSetBlendStateFn f = self.ptr.method(ID3D11DEVICECONTEXT_OMSETBLENDSTATE);
        f(self.raw(), s.raw(), mem.cast<f32>(mem.addr(bf)), u32.wrap(sampleMask));
    }

    fn omSetDepthStencilState(view self, view DepthStencilState s, int stencilRef = 0) unsafe {
        let OmSetDepthStencilStateFn f = self.ptr.method(ID3D11DEVICECONTEXT_OMSETDEPTHSTENCILSTATE);
        f(self.raw(), s.raw(), u32.wrap(stencilRef));
    }

    fn rsSetState(view self, view RasterizerState s) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT_RSSETSTATE);
        f(self.raw(), s.raw());
    }

    fn rsSetViewports(view self, view List<Viewport> viewports) unsafe {
        let RsSetViewportsFn f = self.ptr.method(ID3D11DEVICECONTEXT_RSSETVIEWPORTS);
        f(self.raw(), u32.wrap(viewports.len()), viewports.asSlice().data());
    }

    // rsSetScissorRects sets the scissors (used with
    // RasterizerDesc.scissorEnable).
    fn rsSetScissorRects(view self, view List<Rect> rects) unsafe {
        let RsSetScissorRectsFn f = self.ptr.method(ID3D11DEVICECONTEXT_RSSETSCISSORRECTS);
        f(self.raw(), u32.wrap(rects.len()), rects.asSlice().data());
    }

    fn draw(view self, int vertexCount, int startVertex = 0) unsafe {
        let DrawFn f = self.ptr.method(ID3D11DEVICECONTEXT_DRAW);
        f(self.raw(), u32.wrap(vertexCount), u32.wrap(startVertex));
    }

    fn drawIndexed(view self, int indexCount, int startIndex = 0, int baseVertex = 0) unsafe {
        let DrawIndexedFn f = self.ptr.method(ID3D11DEVICECONTEXT_DRAWINDEXED);
        f(self.raw(), u32.wrap(indexCount), u32.wrap(startIndex), i32.wrap(baseVertex));
    }

    fn drawInstanced(view self, int vertexCount, int instances, int startVertex = 0, int startInstance = 0) unsafe {
        let DrawInstancedFn f = self.ptr.method(ID3D11DEVICECONTEXT_DRAWINSTANCED);
        f(self.raw(), u32.wrap(vertexCount), u32.wrap(instances), u32.wrap(startVertex), u32.wrap(startInstance));
    }

    fn drawIndexedInstanced(view self, int indexCount, int instances, int startIndex = 0, int baseVertex = 0, int startInstance = 0) unsafe {
        let DrawIndexedInstancedFn f = self.ptr.method(ID3D11DEVICECONTEXT_DRAWINDEXEDINSTANCED);
        f(self.raw(), u32.wrap(indexCount), u32.wrap(instances), u32.wrap(startIndex), i32.wrap(baseVertex), u32.wrap(startInstance));
    }

    fn dispatch(view self, int x, int y = 1, int z = 1) unsafe {
        let DispatchFn f = self.ptr.method(ID3D11DEVICECONTEXT_DISPATCH);
        f(self.raw(), u32.wrap(x), u32.wrap(y), u32.wrap(z));
    }

    // begin and end bracket what a query measures (end alone for
    // QUERY_EVENT and QUERY_TIMESTAMP).
    fn begin(view self, view Asynchronous q) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT_BEGIN);
        f(self.raw(), q.raw());
    }

    fn end(view self, view Asynchronous q) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT_END);
        f(self.raw(), q.raw());
    }

    // getData reads a query's result into size bytes at data: S_OK when
    // it is there, S_FALSE while the GPU isn't done (flags
    // ASYNC_GETDATA_DONOTFLUSH keeps it from flushing).
    fn getData(view self, view Asynchronous q, *u8 data, int size, int flags = 0) : i32 ! com.HrError unsafe {
        let GetDataFn f = self.ptr.method(ID3D11DEVICECONTEXT_GETDATA);
        let hr = f(self.raw(), q.raw(), data, u32.wrap(size), u32.wrap(flags));
        com.check(hr, "ID3D11DeviceContext::GetData")?;
        hr
    }

    // clearState unbinds everything and resets the context's state.
    fn clearState(view self) unsafe {
        let VoidFn f = self.ptr.method(ID3D11DEVICECONTEXT_CLEARSTATE);
        f(self.raw());
    }

    // flush sends the commands given so far to the GPU.
    fn flush(view self) unsafe {
        let VoidFn f = self.ptr.method(ID3D11DEVICECONTEXT_FLUSH);
        f(self.raw());
    }

    // getType is DEVICE_CONTEXT_IMMEDIATE or DEVICE_CONTEXT_DEFERRED.
    fn getType(view self) : int unsafe {
        let GetU32Fn f = self.ptr.method(ID3D11DEVICECONTEXT_GETTYPE);
        int(f(self.raw()))
    }

    // finishCommandList ends a deferred context's recording.
    fn finishCommandList(view self, bool restoreState = false) : CommandList ! com.HrError unsafe {
        var out = mem.null<u8>();
        let FinishCommandListFn f = self.ptr.method(ID3D11DEVICECONTEXT_FINISHCOMMANDLIST);
        com.check(f(self.raw(), restoreState ? 1 : 0, mem.addr(out)), "ID3D11DeviceContext::FinishCommandList")?;
        CommandList { ptr: com.Ptr.attach(out) }
    }

    // executeCommandList runs a deferred context's commands on this
    // (immediate) context.
    fn executeCommandList(view self, view CommandList l, bool restoreState = false) unsafe {
        let ExecuteCommandListFn f = self.ptr.method(ID3D11DEVICECONTEXT_EXECUTECOMMANDLIST);
        f(self.raw(), l.raw(), restoreState ? 1 : 0);
    }

    // context1 is the context as ID3D11DeviceContext1 (Direct3D 11.1).
    fn context1(view self) : DeviceContext1 ! com.HrError { DeviceContext1 { ptr: self.ptr.cast(IID_ID3D11DEVICECONTEXT1)? } }

    // videoContext is the context's ID3D11VideoContext.
    fn videoContext(view self) : VideoContext ! com.HrError { VideoContext { ptr: self.ptr.cast(IID_ID3D11VIDEOCONTEXT)? } }
}

// DeviceContext1 is ID3D11DeviceContext1 (Direct3D 11.1, Windows 8 and
// later).
struct DeviceContext1 : DeviceContext {
    // copySubresourceRegion1 is copySubresourceRegion with COPY_* flags.
    fn copySubresourceRegion1(view self, view Resource dst, int dstSubresource, int x, int y, int z, view Resource src, int srcSubresource, Box? box, int copyFlags) unsafe {
        var b = box ?? Box {};
        let CopySubresourceRegion1Fn f = self.ptr.method(ID3D11DEVICECONTEXT1_COPYSUBRESOURCEREGION1);
        f(self.raw(), dst.raw(), u32.wrap(dstSubresource), u32.wrap(x), u32.wrap(y), u32.wrap(z), src.raw(), u32.wrap(srcSubresource),
            box != null ? mem.addr(b) : mem.null<Box>(), u32.wrap(copyFlags));
    }

    // discardResource and discardView say the contents are not needed
    // any more.
    fn discardResource(view self, view Resource r) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT1_DISCARDRESOURCE);
        f(self.raw(), r.raw());
    }

    fn discardView(view self, view View v) unsafe {
        let SetObjectFn f = self.ptr.method(ID3D11DEVICECONTEXT1_DISCARDVIEW);
        f(self.raw(), v.raw());
    }

    // The stages' constant buffers bound at offsets: firstConstant and
    // numConstants per buffer, in 16-byte constants, multiples of 16 (256
    // bytes).
    fn vsSetConstantBuffers1(view self, int start, view List<Buffer> buffers, view List<int> firstConstant, view List<int> numConstants) unsafe {
        self.setConstantBuffers1(ID3D11DEVICECONTEXT1_VSSETCONSTANTBUFFERS1, start, buffers, firstConstant, numConstants);
    }

    fn psSetConstantBuffers1(view self, int start, view List<Buffer> buffers, view List<int> firstConstant, view List<int> numConstants) unsafe {
        self.setConstantBuffers1(ID3D11DEVICECONTEXT1_PSSETCONSTANTBUFFERS1, start, buffers, firstConstant, numConstants);
    }

    fn csSetConstantBuffers1(view self, int start, view List<Buffer> buffers, view List<int> firstConstant, view List<int> numConstants) unsafe {
        self.setConstantBuffers1(ID3D11DEVICECONTEXT1_CSSETCONSTANTBUFFERS1, start, buffers, firstConstant, numConstants);
    }

    priv fn setConstantBuffers1(view self, int slot, int start, view List<Buffer> buffers, view List<int> firstConstant, view List<int> numConstants) unsafe {
        let n = buffers.len();
        if firstConstant.len() != n || numConstants.len() != n { panic("d3d11.setConstantBuffers1: {n} buffers, {firstConstant.len()} offsets, {numConstants.len()} sizes"); }
        let r = raws(buffers);
        let a = u32s(firstConstant);
        let c = u32s(numConstants);
        let SetConstantBuffers1Fn f = self.ptr.method(slot);
        f(self.raw(), u32.wrap(start), u32.wrap(n), r.asSlice().data(), a.asSlice().data(), c.asSlice().data());
    }

    // clearView clears rectangles of any view (all of it: []) to a color.
    fn clearView(view self, view View v, [4]f32 color, view List<Rect> rects = []) unsafe {
        var c = color;
        let ClearViewFn f = self.ptr.method(ID3D11DEVICECONTEXT1_CLEARVIEW);
        f(self.raw(), v.raw(), mem.cast<f32>(mem.addr(c)), rects.len() == 0 ? mem.null<Rect>() : rects.asSlice().data(), u32.wrap(rects.len()));
    }
}

// Multithread is ID3D11Multithread: a lock around the immediate context.
struct Multithread : Unknown {
    fn enter(view self) unsafe {
        let VoidFn f = self.ptr.method(ID3D11MULTITHREAD_ENTER);
        f(self.raw());
    }

    fn leave(view self) unsafe {
        let VoidFn f = self.ptr.method(ID3D11MULTITHREAD_LEAVE);
        f(self.raw());
    }

    // setMultithreadProtected turns the lock on for every immediate
    // context call; it returns whether it was on.
    fn setMultithreadProtected(view self, bool on) : bool unsafe {
        let SetMultithreadProtectedFn f = self.ptr.method(ID3D11MULTITHREAD_SETMULTITHREADPROTECTED);
        f(self.raw(), on ? 1 : 0) != 0
    }

    fn getMultithreadProtected(view self) : bool unsafe {
        let GetMultithreadProtectedFn f = self.ptr.method(ID3D11MULTITHREAD_GETMULTITHREADPROTECTED);
        f(self.raw()) != 0
    }
}

// VideoDevice is ID3D11VideoDevice: video processors (scaling and color
// conversion, BGRA to NV12 for an encoder) and their views.
struct VideoDevice : Unknown {
    fn createVideoProcessorEnumerator(view self, VideoProcessorContentDesc desc) : VideoProcessorEnumerator ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateVideoProcessorEnumeratorFn f = self.ptr.method(ID3D11VIDEODEVICE_CREATEVIDEOPROCESSORENUMERATOR);
        com.check(f(self.raw(), mem.addr(d), mem.addr(out)), "ID3D11VideoDevice::CreateVideoProcessorEnumerator")?;
        VideoProcessorEnumerator { ptr: com.Ptr.attach(out) }
    }

    fn createVideoProcessor(view self, view VideoProcessorEnumerator e, int rateConversionIndex = 0) : VideoProcessor ! com.HrError unsafe {
        var out = mem.null<u8>();
        let CreateVideoProcessorFn f = self.ptr.method(ID3D11VIDEODEVICE_CREATEVIDEOPROCESSOR);
        com.check(f(self.raw(), e.raw(), u32.wrap(rateConversionIndex), mem.addr(out)), "ID3D11VideoDevice::CreateVideoProcessor")?;
        VideoProcessor { ptr: com.Ptr.attach(out) }
    }

    fn createVideoProcessorInputView(view self, view Resource r, view VideoProcessorEnumerator e, VideoProcessorInputViewDesc desc = VideoProcessorInputViewDesc {}) : VideoProcessorInputView ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateVideoProcessorInputViewFn f = self.ptr.method(ID3D11VIDEODEVICE_CREATEVIDEOPROCESSORINPUTVIEW);
        com.check(f(self.raw(), r.raw(), e.raw(), mem.addr(d), mem.addr(out)), "ID3D11VideoDevice::CreateVideoProcessorInputView")?;
        VideoProcessorInputView { ptr: com.Ptr.attach(out) }
    }

    fn createVideoProcessorOutputView(view self, view Resource r, view VideoProcessorEnumerator e, VideoProcessorOutputViewDesc desc = VideoProcessorOutputViewDesc {}) : VideoProcessorOutputView ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateVideoProcessorOutputViewFn f = self.ptr.method(ID3D11VIDEODEVICE_CREATEVIDEOPROCESSOROUTPUTVIEW);
        com.check(f(self.raw(), r.raw(), e.raw(), mem.addr(d), mem.addr(out)), "ID3D11VideoDevice::CreateVideoProcessorOutputView")?;
        VideoProcessorOutputView { ptr: com.Ptr.attach(out) }
    }
}

// VideoProcessorEnumerator is ID3D11VideoProcessorEnumerator: what a
// video processor for some content can do.
struct VideoProcessorEnumerator : DeviceChild {
    fn getVideoProcessorContentDesc(view self) : VideoProcessorContentDesc ! com.HrError unsafe {
        var d = VideoProcessorContentDesc {};
        let GetVideoProcessorContentDescFn f = self.ptr.method(ID3D11VIDEOPROCESSORENUMERATOR_GETVIDEOPROCESSORCONTENTDESC);
        com.check(f(self.raw(), mem.addr(d)), "ID3D11VideoProcessorEnumerator::GetVideoProcessorContentDesc")?;
        d
    }

    // checkVideoProcessorFormat is a format's
    // D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT bits: 1 input, 2 output.
    fn checkVideoProcessorFormat(view self, int format) : int ! com.HrError unsafe {
        var u32 bits = 0;
        let CheckVideoProcessorFormatFn f = self.ptr.method(ID3D11VIDEOPROCESSORENUMERATOR_CHECKVIDEOPROCESSORFORMAT);
        com.check(f(self.raw(), u32.wrap(format), mem.addr(bits)), "ID3D11VideoProcessorEnumerator::CheckVideoProcessorFormat")?;
        int(bits)
    }
}

struct VideoProcessor : DeviceChild {}

struct VideoProcessorInputView : View {}

struct VideoProcessorOutputView : View {}

// VideoContext is ID3D11VideoContext: a video processor's settings, and
// running it (videoProcessorBlt).
struct VideoContext : DeviceChild {
    fn videoProcessorSetOutputTargetRect(view self, view VideoProcessor vp, bool enable, Rect rect) unsafe {
        var r = rect;
        let VpSetOutputRectFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTTARGETRECT);
        f(self.raw(), vp.raw(), enable ? 1 : 0, mem.addr(r));
    }

    fn videoProcessorSetOutputBackgroundColor(view self, view VideoProcessor vp, bool ycbcr, VideoColor color) unsafe {
        var c = color;
        let VpSetOutputBackgroundColorFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTBACKGROUNDCOLOR);
        f(self.raw(), vp.raw(), ycbcr ? 1 : 0, mem.addr(c));
    }

    // videoProcessorSetOutputColorSpace takes D3D11_VIDEO_PROCESSOR_COLOR_SPACE's
    // bits (bit 0 usage, bit 1 RGB_Range, bit 2 YCbCr_Matrix, bit 3
    // YCbCr_xvYCC, bits 4-5 Nominal_Range).
    fn videoProcessorSetOutputColorSpace(view self, view VideoProcessor vp, int bits) unsafe {
        var b = u32.wrap(bits);
        let VpSetOutputColorSpaceFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETOUTPUTCOLORSPACE);
        f(self.raw(), vp.raw(), mem.addr(b));
    }

    fn videoProcessorSetStreamColorSpace(view self, view VideoProcessor vp, int stream, int bits) unsafe {
        var b = u32.wrap(bits);
        let VpSetStreamColorSpaceFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMCOLORSPACE);
        f(self.raw(), vp.raw(), u32.wrap(stream), mem.addr(b));
    }

    // videoProcessorSetStreamFrameFormat sets VIDEO_FRAME_FORMAT_*.
    fn videoProcessorSetStreamFrameFormat(view self, view VideoProcessor vp, int stream, int format) unsafe {
        let VpSetStreamU32Fn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMFRAMEFORMAT);
        f(self.raw(), vp.raw(), u32.wrap(stream), u32.wrap(format));
    }

    fn videoProcessorSetStreamSourceRect(view self, view VideoProcessor vp, int stream, bool enable, Rect rect) unsafe {
        var r = rect;
        let VpSetStreamRectFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMSOURCERECT);
        f(self.raw(), vp.raw(), u32.wrap(stream), enable ? 1 : 0, mem.addr(r));
    }

    fn videoProcessorSetStreamDestRect(view self, view VideoProcessor vp, int stream, bool enable, Rect rect) unsafe {
        var r = rect;
        let VpSetStreamRectFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMDESTRECT);
        f(self.raw(), vp.raw(), u32.wrap(stream), enable ? 1 : 0, mem.addr(r));
    }

    // videoProcessorSetStreamAutoProcessingMode lets the driver enhance a
    // stream as it likes (on by default).
    fn videoProcessorSetStreamAutoProcessingMode(view self, view VideoProcessor vp, int stream, bool enable) unsafe {
        let VpSetStreamU32Fn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMAUTOPROCESSINGMODE);
        f(self.raw(), vp.raw(), u32.wrap(stream), enable ? 1 : 0);
    }

    // videoProcessorSetStreamRotation sets VIDEO_PROCESSOR_ROTATION_*.
    fn videoProcessorSetStreamRotation(view self, view VideoProcessor vp, int stream, bool enable, int rotation) unsafe {
        let VpSetStreamRotationFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORSETSTREAMROTATION);
        f(self.raw(), vp.raw(), u32.wrap(stream), enable ? 1 : 0, u32.wrap(rotation));
    }

    // videoProcessorBlt runs the processor: the streams into the output view.
    fn videoProcessorBlt(view self, view VideoProcessor vp, view VideoProcessorOutputView output, int outputFrame, view List<VideoProcessorStream> streams) : void ! com.HrError unsafe {
        let VideoProcessorBltFn f = self.ptr.method(ID3D11VIDEOCONTEXT_VIDEOPROCESSORBLT);
        com.check(f(self.raw(), vp.raw(), output.raw(), u32.wrap(outputFrame), u32.wrap(streams.len()), streams.asSlice().data()), "ID3D11VideoContext::VideoProcessorBlt")?;
    }

    // videoContext1 is the context as ID3D11VideoContext1 (Windows 10).
    fn videoContext1(view self) : VideoContext1 ! com.HrError { VideoContext1 { ptr: self.ptr.cast(IID_ID3D11VIDEOCONTEXT1)? } }
}

// VideoContext1 is ID3D11VideoContext1: color spaces as DXGI names them.
struct VideoContext1 : VideoContext {
    // videoProcessorSetOutputColorSpace1 takes a dxgi.COLOR_SPACE_*.
    fn videoProcessorSetOutputColorSpace1(view self, view VideoProcessor vp, int colorSpace) unsafe {
        let VpSetOutputColorSpace1Fn f = self.ptr.method(ID3D11VIDEOCONTEXT1_VIDEOPROCESSORSETOUTPUTCOLORSPACE1);
        f(self.raw(), vp.raw(), u32.wrap(colorSpace));
    }

    fn videoProcessorSetStreamColorSpace1(view self, view VideoProcessor vp, int stream, int colorSpace) unsafe {
        let VpSetStreamColorSpace1Fn f = self.ptr.method(ID3D11VIDEOCONTEXT1_VIDEOPROCESSORSETSTREAMCOLORSPACE1);
        f(self.raw(), vp.raw(), u32.wrap(stream), u32.wrap(colorSpace));
    }
}
