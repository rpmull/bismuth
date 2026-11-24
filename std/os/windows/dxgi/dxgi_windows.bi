// dxgi: DXGI, the layer under Direct3D 10, 11 and 12 that owns adapters,
// outputs (displays), swapchains and desktop duplication. dxgi.dll is
// loaded at run time, so a program that imports this module starts on any
// Windows; createFactory1 fails with an HrError where it is missing.
//
//   let f = dxgi.createFactory1()?;
//   for a in f.adapters()? {
//       let d = a.getDesc1()?;
//       print("{d.name()} {d.dedicatedVideoMemory / u64(1.mb)} MB");
//       for o in a.outputs()? {
//           let od = o.getDesc()?;
//           print("  {od.name()}");
//       }
//   }
//
// Every interface is a struct over a com.Ptr (an owned reference: copies
// AddRef, the last copy to go Releases), extending its base interface's
// struct the way the interfaces extend each other, so an Output passes
// wherever a `view Object` is asked for. Methods are named after the COM
// methods (camelCase) and call the vtable slot of the same name below;
// failed HRESULTs come back as com.HrError naming the method. Each slot
// the wrappers use is a constant named INTERFACE_METHOD (IDXGIFACTORY1_ENUMADAPTERS1)
// next to its function type, for code that keeps raw interface pointers
// (com.method(p, dxgi.IDXGISWAPCHAIN_PRESENT)). Slots are from the
// Windows SDK headers, checked against windows-rs 0.62's vtables.
//
// Direct3D 11 itself is std.os.windows.d3d11.

import std.interop.com;
import std.interop.dl;
import std.os.windows;

// ---------------------------------------------------------------- constants

// DXGI_FORMAT (dxgiformat.h): the ones Direct3D 11 programs use
const FORMAT_UNKNOWN = 0;
const FORMAT_R32G32B32A32_TYPELESS = 1;
const FORMAT_R32G32B32A32_FLOAT = 2;
const FORMAT_R32G32B32A32_UINT = 3;
const FORMAT_R32G32B32A32_SINT = 4;
const FORMAT_R32G32B32_FLOAT = 6;
const FORMAT_R32G32B32_UINT = 7;
const FORMAT_R32G32B32_SINT = 8;
const FORMAT_R16G16B16A16_TYPELESS = 9;
const FORMAT_R16G16B16A16_FLOAT = 10;
const FORMAT_R16G16B16A16_UNORM = 11;
const FORMAT_R16G16B16A16_UINT = 12;
const FORMAT_R16G16B16A16_SNORM = 13;
const FORMAT_R16G16B16A16_SINT = 14;
const FORMAT_R32G32_FLOAT = 16;
const FORMAT_R32G32_UINT = 17;
const FORMAT_R32G32_SINT = 18;
const FORMAT_R10G10B10A2_UNORM = 24;
const FORMAT_R10G10B10A2_UINT = 25;
const FORMAT_R11G11B10_FLOAT = 26;
const FORMAT_R8G8B8A8_TYPELESS = 27;
const FORMAT_R8G8B8A8_UNORM = 28;
const FORMAT_R8G8B8A8_UNORM_SRGB = 29;
const FORMAT_R8G8B8A8_UINT = 30;
const FORMAT_R8G8B8A8_SNORM = 31;
const FORMAT_R8G8B8A8_SINT = 32;
const FORMAT_R16G16_FLOAT = 34;
const FORMAT_R16G16_UNORM = 35;
const FORMAT_R16G16_UINT = 36;
const FORMAT_R16G16_SNORM = 37;
const FORMAT_R16G16_SINT = 38;
const FORMAT_R32_TYPELESS = 39;
const FORMAT_D32_FLOAT = 40;
const FORMAT_R32_FLOAT = 41;
const FORMAT_R32_UINT = 42;
const FORMAT_R32_SINT = 43;
const FORMAT_R24G8_TYPELESS = 44;
const FORMAT_D24_UNORM_S8_UINT = 45;
const FORMAT_R24_UNORM_X8_TYPELESS = 46;
const FORMAT_R8G8_UNORM = 49;
const FORMAT_R8G8_UINT = 50;
const FORMAT_R8G8_SNORM = 51;
const FORMAT_R8G8_SINT = 52;
const FORMAT_R16_TYPELESS = 53;
const FORMAT_R16_FLOAT = 54;
const FORMAT_D16_UNORM = 55;
const FORMAT_R16_UNORM = 56;
const FORMAT_R16_UINT = 57;
const FORMAT_R16_SINT = 59;
const FORMAT_R8_UNORM = 61;
const FORMAT_R8_UINT = 62;
const FORMAT_A8_UNORM = 65;
const FORMAT_BC1_UNORM = 71;
const FORMAT_BC1_UNORM_SRGB = 72;
const FORMAT_BC2_UNORM = 74;
const FORMAT_BC3_UNORM = 77;
const FORMAT_BC3_UNORM_SRGB = 78;
const FORMAT_BC4_UNORM = 80;
const FORMAT_BC5_UNORM = 83;
const FORMAT_B5G6R5_UNORM = 85;
const FORMAT_B8G8R8A8_UNORM = 87;
const FORMAT_B8G8R8X8_UNORM = 88;
const FORMAT_R10G10B10_XR_BIAS_A2_UNORM = 89;
const FORMAT_B8G8R8A8_TYPELESS = 90;
const FORMAT_B8G8R8A8_UNORM_SRGB = 91;
const FORMAT_B8G8R8X8_TYPELESS = 92;
const FORMAT_B8G8R8X8_UNORM_SRGB = 93;
const FORMAT_BC6H_UF16 = 95;
const FORMAT_BC6H_SF16 = 96;
const FORMAT_BC7_UNORM = 98;
const FORMAT_BC7_UNORM_SRGB = 99;
const FORMAT_AYUV = 100;
const FORMAT_Y410 = 101;
const FORMAT_NV12 = 103;
const FORMAT_P010 = 104;
const FORMAT_P016 = 105;
const FORMAT_420_OPAQUE = 106;
const FORMAT_YUY2 = 107;
const FORMAT_Y210 = 108;
const FORMAT_NV11 = 110;

// DXGI_COLOR_SPACE_TYPE (dxgicommon.h)
const COLOR_SPACE_RGB_FULL_G22_NONE_P709 = 0;
const COLOR_SPACE_RGB_FULL_G10_NONE_P709 = 1;
const COLOR_SPACE_RGB_STUDIO_G22_NONE_P709 = 2;
const COLOR_SPACE_RGB_STUDIO_G22_NONE_P2020 = 3;
const COLOR_SPACE_YCBCR_FULL_G22_NONE_P709_X601 = 5;
const COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P601 = 6;
const COLOR_SPACE_YCBCR_FULL_G22_LEFT_P601 = 7;
const COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709 = 8;
const COLOR_SPACE_YCBCR_FULL_G22_LEFT_P709 = 9;
const COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P2020 = 10;
const COLOR_SPACE_YCBCR_FULL_G22_LEFT_P2020 = 11;
const COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 = 12;
const COLOR_SPACE_YCBCR_STUDIO_G2084_LEFT_P2020 = 13;
const COLOR_SPACE_RGB_FULL_G22_NONE_P2020 = 17;

// DXGI_ERROR_* (winerror.h): failed HRESULTs from DXGI and Direct3D
const ERROR_INVALID_CALL = -2005270527;  // 0x887A0001
const ERROR_NOT_FOUND = -2005270526;  // 0x887A0002
const ERROR_MORE_DATA = -2005270525;  // 0x887A0003
const ERROR_UNSUPPORTED = -2005270524;  // 0x887A0004
const ERROR_DEVICE_REMOVED = -2005270523;  // 0x887A0005
const ERROR_DEVICE_HUNG = -2005270522;  // 0x887A0006
const ERROR_DEVICE_RESET = -2005270521;  // 0x887A0007
const ERROR_WAS_STILL_DRAWING = -2005270518;  // 0x887A000A
const ERROR_FRAME_STATISTICS_DISJOINT = -2005270517;  // 0x887A000B
const ERROR_GRAPHICS_VIDPN_SOURCE_IN_USE = -2005270516;  // 0x887A000C
const ERROR_DRIVER_INTERNAL_ERROR = -2005270496;  // 0x887A0020
const ERROR_NONEXCLUSIVE = -2005270495;  // 0x887A0021
const ERROR_NOT_CURRENTLY_AVAILABLE = -2005270494;  // 0x887A0022
const ERROR_REMOTE_CLIENT_DISCONNECTED = -2005270493;  // 0x887A0023
const ERROR_REMOTE_OUTOFMEMORY = -2005270492;  // 0x887A0024
const ERROR_MODE_CHANGE_IN_PROGRESS = -2005270491;  // 0x887A0025
const ERROR_ACCESS_LOST = -2005270490;  // 0x887A0026
const ERROR_WAIT_TIMEOUT = -2005270489;  // 0x887A0027
const ERROR_SESSION_DISCONNECTED = -2005270488;  // 0x887A0028
const ERROR_RESTRICT_TO_OUTPUT_STALE = -2005270487;  // 0x887A0029
const ERROR_CANNOT_PROTECT_CONTENT = -2005270486;  // 0x887A002A
const ERROR_ACCESS_DENIED = -2005270485;  // 0x887A002B
const ERROR_NAME_ALREADY_EXISTS = -2005270484;  // 0x887A002C
const ERROR_SDK_COMPONENT_MISSING = -2005270483;  // 0x887A002D
const ERROR_NOT_CURRENT = -2005270482;  // 0x887A002E

// DXGI_STATUS_OCCLUDED (winerror.h): Present's success code when the window
// can't be seen
const STATUS_OCCLUDED = 142213121;  // 0x087A0001

// DXGI_USAGE: what a swapchain's buffers or a surface are for
const USAGE_SHADER_INPUT = 16;
const USAGE_RENDER_TARGET_OUTPUT = 32;
const USAGE_BACK_BUFFER = 64;
const USAGE_SHARED = 128;
const USAGE_READ_ONLY = 256;
const USAGE_DISCARD_ON_PRESENT = 512;
const USAGE_UNORDERED_ACCESS = 1024;

// DXGI_SWAP_EFFECT
const SWAP_EFFECT_DISCARD = 0;
const SWAP_EFFECT_SEQUENTIAL = 1;
const SWAP_EFFECT_FLIP_SEQUENTIAL = 3;
const SWAP_EFFECT_FLIP_DISCARD = 4;

// DXGI_SWAP_CHAIN_FLAG
const SWAP_CHAIN_FLAG_NONPREROTATED = 1;
const SWAP_CHAIN_FLAG_ALLOW_MODE_SWITCH = 2;
const SWAP_CHAIN_FLAG_GDI_COMPATIBLE = 4;
const SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT = 64;
const SWAP_CHAIN_FLAG_ALLOW_TEARING = 2048;

// DXGI_PRESENT flags
const PRESENT_TEST = 1;
const PRESENT_DO_NOT_SEQUENCE = 2;
const PRESENT_RESTART = 4;
const PRESENT_DO_NOT_WAIT = 8;
const PRESENT_ALLOW_TEARING = 512;

// DXGI_MWA flags, for Factory.makeWindowAssociation
const MWA_NO_WINDOW_CHANGES = 1;
const MWA_NO_ALT_ENTER = 2;
const MWA_NO_PRINT_SCREEN = 4;

// DXGI_ADAPTER_FLAG, in AdapterDesc1.flags
const ADAPTER_FLAG_NONE = 0;
const ADAPTER_FLAG_REMOTE = 1;
const ADAPTER_FLAG_SOFTWARE = 2;

// DXGI_MODE_ROTATION
const MODE_ROTATION_UNSPECIFIED = 0;
const MODE_ROTATION_IDENTITY = 1;
const MODE_ROTATION_ROTATE90 = 2;
const MODE_ROTATION_ROTATE180 = 3;
const MODE_ROTATION_ROTATE270 = 4;

// DXGI_MODE_SCANLINE_ORDER and DXGI_MODE_SCALING, in ModeDesc
const MODE_SCANLINE_ORDER_UNSPECIFIED = 0;
const MODE_SCANLINE_ORDER_PROGRESSIVE = 1;
const MODE_SCALING_UNSPECIFIED = 0;
const MODE_SCALING_CENTERED = 1;
const MODE_SCALING_STRETCHED = 2;

// DXGI_ENUM_MODES, for Output.getDisplayModeList
const ENUM_MODES_INTERLACED = 1;
const ENUM_MODES_SCALING = 2;

// DXGI_SCALING and DXGI_ALPHA_MODE, in SwapChainDesc1
const SCALING_STRETCH = 0;
const SCALING_NONE = 1;
const SCALING_ASPECT_RATIO_STRETCH = 2;
const ALPHA_MODE_UNSPECIFIED = 0;
const ALPHA_MODE_PREMULTIPLIED = 1;
const ALPHA_MODE_STRAIGHT = 2;
const ALPHA_MODE_IGNORE = 3;

// DXGI_OUTDUPL_POINTER_SHAPE_TYPE
const OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME = 1;
const OUTDUPL_POINTER_SHAPE_TYPE_COLOR = 2;
const OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR = 4;

// DXGI_MAP flags, for Surface.map
const MAP_READ = 1;
const MAP_WRITE = 2;
const MAP_DISCARD = 4;

// DXGI_CREATE_FACTORY_DEBUG, for CreateDXGIFactory2
const CREATE_FACTORY_DEBUG = 1;

// errorName is the DXGI_ERROR_ symbol for one of the codes above
// ("DXGI_ERROR_ACCESS_LOST"), or com.hrName's for the common COM ones; ""
// for others.
fn errorName(i32 hr) : str {
    match int(hr) {
        ERROR_INVALID_CALL => "DXGI_ERROR_INVALID_CALL",
        ERROR_NOT_FOUND => "DXGI_ERROR_NOT_FOUND",
        ERROR_MORE_DATA => "DXGI_ERROR_MORE_DATA",
        ERROR_UNSUPPORTED => "DXGI_ERROR_UNSUPPORTED",
        ERROR_DEVICE_REMOVED => "DXGI_ERROR_DEVICE_REMOVED",
        ERROR_DEVICE_HUNG => "DXGI_ERROR_DEVICE_HUNG",
        ERROR_DEVICE_RESET => "DXGI_ERROR_DEVICE_RESET",
        ERROR_WAS_STILL_DRAWING => "DXGI_ERROR_WAS_STILL_DRAWING",
        ERROR_FRAME_STATISTICS_DISJOINT => "DXGI_ERROR_FRAME_STATISTICS_DISJOINT",
        ERROR_GRAPHICS_VIDPN_SOURCE_IN_USE => "DXGI_ERROR_GRAPHICS_VIDPN_SOURCE_IN_USE",
        ERROR_DRIVER_INTERNAL_ERROR => "DXGI_ERROR_DRIVER_INTERNAL_ERROR",
        ERROR_NONEXCLUSIVE => "DXGI_ERROR_NONEXCLUSIVE",
        ERROR_NOT_CURRENTLY_AVAILABLE => "DXGI_ERROR_NOT_CURRENTLY_AVAILABLE",
        ERROR_REMOTE_CLIENT_DISCONNECTED => "DXGI_ERROR_REMOTE_CLIENT_DISCONNECTED",
        ERROR_REMOTE_OUTOFMEMORY => "DXGI_ERROR_REMOTE_OUTOFMEMORY",
        ERROR_MODE_CHANGE_IN_PROGRESS => "DXGI_ERROR_MODE_CHANGE_IN_PROGRESS",
        ERROR_ACCESS_LOST => "DXGI_ERROR_ACCESS_LOST",
        ERROR_WAIT_TIMEOUT => "DXGI_ERROR_WAIT_TIMEOUT",
        ERROR_SESSION_DISCONNECTED => "DXGI_ERROR_SESSION_DISCONNECTED",
        ERROR_RESTRICT_TO_OUTPUT_STALE => "DXGI_ERROR_RESTRICT_TO_OUTPUT_STALE",
        ERROR_CANNOT_PROTECT_CONTENT => "DXGI_ERROR_CANNOT_PROTECT_CONTENT",
        ERROR_ACCESS_DENIED => "DXGI_ERROR_ACCESS_DENIED",
        ERROR_NAME_ALREADY_EXISTS => "DXGI_ERROR_NAME_ALREADY_EXISTS",
        ERROR_SDK_COMPONENT_MISSING => "DXGI_ERROR_SDK_COMPONENT_MISSING",
        ERROR_NOT_CURRENT => "DXGI_ERROR_NOT_CURRENT",
        STATUS_OCCLUDED => "DXGI_STATUS_OCCLUDED",
        _ => com.hrName(hr),
    }
}

// ---------------------------------------------------------------- structures

// Luid and Rect are std.os.windows's LUID and RECT.
type Luid = windows.Luid;
type Rect = windows.Rect;

// Point is a POINT.
struct Point {
    i32 x = 0;
    i32 y = 0;
}

comptime assert sizeof(Point) == 8;

// Rational is a DXGI_RATIONAL: a refresh rate as numerator / denominator.
struct Rational {
    u32 numerator = 0;
    u32 denominator = 1;
}

// SampleDesc is a DXGI_SAMPLE_DESC: samples per pixel and their quality
// level (count 1, quality 0 is no multisampling).
struct SampleDesc {
    u32 count = 1;
    u32 quality = 0;
}

// ModeDesc is a DXGI_MODE_DESC: a display mode.
struct ModeDesc {
    u32 width = 0;
    u32 height = 0;
    Rational refreshRate = Rational {};
    u32 format = 0;
    u32 scanlineOrdering = 0;
    u32 scaling = 0;
}

comptime assert sizeof(ModeDesc) == 28;

// AdapterDesc is a DXGI_ADAPTER_DESC: an adapter's name (name()), PCI ids
// and memory sizes in bytes.
struct AdapterDesc {
    [128]u16 description;
    u32 vendorId;
    u32 deviceId;
    u32 subSysId;
    u32 revision;
    u64 dedicatedVideoMemory;
    u64 dedicatedSystemMemory;
    u64 sharedSystemMemory;
    Luid adapterLuid;

    fn name(view self) : str unsafe {
        var d = self.description;
        wideField(mem.cast<u16>(mem.addr(d)), 128)
    }
}

comptime assert sizeof(AdapterDesc) == 304;

// AdapterDesc1 is a DXGI_ADAPTER_DESC1: AdapterDesc and flags
// (ADAPTER_FLAG_SOFTWARE for WARP, the Basic Render Driver).
struct AdapterDesc1 {
    [128]u16 description;
    u32 vendorId;
    u32 deviceId;
    u32 subSysId;
    u32 revision;
    u64 dedicatedVideoMemory;
    u64 dedicatedSystemMemory;
    u64 sharedSystemMemory;
    Luid adapterLuid;
    u32 flags;

    fn name(view self) : str unsafe {
        var d = self.description;
        wideField(mem.cast<u16>(mem.addr(d)), 128)
    }

    fn isSoftware(view self) : bool { (int(self.flags) & ADAPTER_FLAG_SOFTWARE) != 0 }
}

comptime assert sizeof(AdapterDesc1) == 312;
comptime assert offsetof(AdapterDesc1, flags) == 304;

// OutputDesc is a DXGI_OUTPUT_DESC: the display's GDI name (name(),
// \\.\DISPLAY1), where it sits on the desktop, its rotation and HMONITOR.
struct OutputDesc {
    [32]u16 deviceName;
    Rect desktopCoordinates;
    i32 attachedToDesktop;
    u32 rotation;
    *u8 monitor;

    fn name(view self) : str unsafe {
        var d = self.deviceName;
        wideField(mem.cast<u16>(mem.addr(d)), 32)
    }
}

comptime assert sizeof(OutputDesc) == 96;

// SwapChainDesc is a DXGI_SWAP_CHAIN_DESC, for Factory.createSwapChain and
// D3D11CreateDeviceAndSwapChain.
struct SwapChainDesc {
    ModeDesc bufferDesc = ModeDesc {};
    SampleDesc sampleDesc = SampleDesc {};
    u32 bufferUsage = 0;
    u32 bufferCount = 0;
    *u8 outputWindow = mem.null<u8>();
    i32 windowed = 1;
    u32 swapEffect = 0;
    u32 flags = 0;
}

comptime assert sizeof(SwapChainDesc) == 72;
comptime assert offsetof(SwapChainDesc, outputWindow) == 48;

// SwapChainDesc1 is a DXGI_SWAP_CHAIN_DESC1, for
// Factory.createSwapChainForHwnd.
struct SwapChainDesc1 {
    u32 width = 0;
    u32 height = 0;
    u32 format = 0;
    i32 stereo = 0;
    SampleDesc sampleDesc = SampleDesc {};
    u32 bufferUsage = 0;
    u32 bufferCount = 0;
    u32 scaling = 0;
    u32 swapEffect = 0;
    u32 alphaMode = 0;
    u32 flags = 0;
}

comptime assert sizeof(SwapChainDesc1) == 48;

// SurfaceDesc is a DXGI_SURFACE_DESC.
struct SurfaceDesc {
    u32 width = 0;
    u32 height = 0;
    u32 format = 0;
    SampleDesc sampleDesc = SampleDesc {};
}

comptime assert sizeof(SurfaceDesc) == 20;

// MappedRect is a DXGI_MAPPED_RECT: a mapped surface's bytes and row pitch.
struct MappedRect {
    i32 pitch = 0;
    *u8 bits = mem.null<u8>();
}

comptime assert sizeof(MappedRect) == 16;

// OutduplDesc is a DXGI_OUTDUPL_DESC: the duplicated desktop's mode and
// rotation, and whether its image is in system memory (then
// OutputDuplication.mapDesktopSurface reads it).
struct OutduplDesc {
    ModeDesc modeDesc = ModeDesc {};
    u32 rotation = 0;
    i32 desktopImageInSystemMemory = 0;
}

comptime assert sizeof(OutduplDesc) == 36;

// OutduplPointerPosition is a DXGI_OUTDUPL_POINTER_POSITION.
struct OutduplPointerPosition {
    Point position = Point {};
    i32 visible = 0;
}

// OutduplFrameInfo is a DXGI_OUTDUPL_FRAME_INFO: what AcquireNextFrame
// says about a frame. lastPresentTime 0 means only the pointer moved; the
// buffer sizes are what getFrameDirtyRects, getFrameMoveRects and
// getFramePointerShape need.
struct OutduplFrameInfo {
    i64 lastPresentTime = 0;
    i64 lastMouseUpdateTime = 0;
    u32 accumulatedFrames = 0;
    i32 rectsCoalesced = 0;
    i32 protectedContentMaskedOut = 0;
    OutduplPointerPosition pointerPosition = OutduplPointerPosition {};
    u32 totalMetadataBufferSize = 0;
    u32 pointerShapeBufferSize = 0;
}

comptime assert sizeof(OutduplFrameInfo) == 48;
comptime assert offsetof(OutduplFrameInfo, pointerPosition) == 28;

// OutduplMoveRect is a DXGI_OUTDUPL_MOVE_RECT: a rectangle of the desktop
// that moved, from sourcePoint to destinationRect.
struct OutduplMoveRect {
    Point sourcePoint = Point {};
    Rect destinationRect = Rect {};
}

comptime assert sizeof(OutduplMoveRect) == 24;

// OutduplPointerShapeInfo is a DXGI_OUTDUPL_POINTER_SHAPE_INFO
// (shapeType is its Type: OUTDUPL_POINTER_SHAPE_TYPE_*).
struct OutduplPointerShapeInfo {
    u32 shapeType = 0;
    u32 width = 0;
    u32 height = 0;
    u32 pitch = 0;
    Point hotSpot = Point {};
}

comptime assert sizeof(OutduplPointerShapeInfo) == 24;

// wideField reads a WCHAR[n] field up to its first NUL.
fn wideField(*u16 p, int n) : str unsafe {
    var len = 0;
    while len < n && p[len] != 0 { len += 1; }
    windows.fromWide(p, len)
}

// ---------------------------------------------------------------- interface IDs

// IDXGIObject {AEC22FB8-76F3-4639-9BE0-28EB43A67A2E}
const IID_IDXGIOBJECT = com.Guid { a: 0xaec22fb8, b: 0x76f3, c: 0x4639, d: [0x9b, 0xe0, 0x28, 0xeb, 0x43, 0xa6, 0x7a, 0x2e] };
// IDXGIDeviceSubObject {3D3E0379-F9DE-4D58-BB6C-18D62992F1A6}
const IID_IDXGIDEVICESUBOBJECT = com.Guid { a: 0x3d3e0379, b: 0xf9de, c: 0x4d58, d: [0xbb, 0x6c, 0x18, 0xd6, 0x29, 0x92, 0xf1, 0xa6] };
// IDXGIFactory {7B7166EC-21C7-44AE-B21A-C9AE321AE369}
const IID_IDXGIFACTORY = com.Guid { a: 0x7b7166ec, b: 0x21c7, c: 0x44ae, d: [0xb2, 0x1a, 0xc9, 0xae, 0x32, 0x1a, 0xe3, 0x69] };
// IDXGIFactory1 {770AAE78-F26F-4DBA-A829-253C83D1B387}
const IID_IDXGIFACTORY1 = com.Guid { a: 0x770aae78, b: 0xf26f, c: 0x4dba, d: [0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87] };
// IDXGIFactory2 {50C83A1C-E072-4C48-87B0-3630FA36A6D0}
const IID_IDXGIFACTORY2 = com.Guid { a: 0x50c83a1c, b: 0xe072, c: 0x4c48, d: [0x87, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0] };
// IDXGIFactory4 {1BC6EA02-EF36-464F-BF0C-21CA39E5168A}
const IID_IDXGIFACTORY4 = com.Guid { a: 0x1bc6ea02, b: 0xef36, c: 0x464f, d: [0xbf, 0x0c, 0x21, 0xca, 0x39, 0xe5, 0x16, 0x8a] };
// IDXGIAdapter {2411E7E1-12AC-4CCF-BD14-9798E8534DC0}
const IID_IDXGIADAPTER = com.Guid { a: 0x2411e7e1, b: 0x12ac, c: 0x4ccf, d: [0xbd, 0x14, 0x97, 0x98, 0xe8, 0x53, 0x4d, 0xc0] };
// IDXGIAdapter1 {29038F61-3839-4626-91FD-086879011A05}
const IID_IDXGIADAPTER1 = com.Guid { a: 0x29038f61, b: 0x3839, c: 0x4626, d: [0x91, 0xfd, 0x08, 0x68, 0x79, 0x01, 0x1a, 0x05] };
// IDXGIOutput {AE02EEDB-C735-4690-8D52-5A8DC20213AA}
const IID_IDXGIOUTPUT = com.Guid { a: 0xae02eedb, b: 0xc735, c: 0x4690, d: [0x8d, 0x52, 0x5a, 0x8d, 0xc2, 0x02, 0x13, 0xaa] };
// IDXGIOutput1 {00CDDEA8-939B-4B83-A340-A685226666CC}
const IID_IDXGIOUTPUT1 = com.Guid { a: 0x00cddea8, b: 0x939b, c: 0x4b83, d: [0xa3, 0x40, 0xa6, 0x85, 0x22, 0x66, 0x66, 0xcc] };
// IDXGIOutput5 {80A07424-AB52-42EB-833C-0C42FD282D98}
const IID_IDXGIOUTPUT5 = com.Guid { a: 0x80a07424, b: 0xab52, c: 0x42eb, d: [0x83, 0x3c, 0x0c, 0x42, 0xfd, 0x28, 0x2d, 0x98] };
// IDXGIOutputDuplication {191CFAC3-A341-470D-B26E-A864F428319C}
const IID_IDXGIOUTPUTDUPLICATION = com.Guid { a: 0x191cfac3, b: 0xa341, c: 0x470d, d: [0xb2, 0x6e, 0xa8, 0x64, 0xf4, 0x28, 0x31, 0x9c] };
// IDXGIDevice {54EC77FA-1377-44E6-8C32-88FD5F44C84C}
const IID_IDXGIDEVICE = com.Guid { a: 0x54ec77fa, b: 0x1377, c: 0x44e6, d: [0x8c, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c] };
// IDXGIDevice1 {77DB970F-6276-48BA-BA28-070143B4392C}
const IID_IDXGIDEVICE1 = com.Guid { a: 0x77db970f, b: 0x6276, c: 0x48ba, d: [0xba, 0x28, 0x07, 0x01, 0x43, 0xb4, 0x39, 0x2c] };
// IDXGIResource {035F3AB4-482E-4E50-B41F-8A7F8BD8960B}
const IID_IDXGIRESOURCE = com.Guid { a: 0x035f3ab4, b: 0x482e, c: 0x4e50, d: [0xb4, 0x1f, 0x8a, 0x7f, 0x8b, 0xd8, 0x96, 0x0b] };
// IDXGISurface {CAFCB56C-6AC3-4889-BF47-9E23BBD260EC}
const IID_IDXGISURFACE = com.Guid { a: 0xcafcb56c, b: 0x6ac3, c: 0x4889, d: [0xbf, 0x47, 0x9e, 0x23, 0xbb, 0xd2, 0x60, 0xec] };
// IDXGIKeyedMutex {9D8E1289-D7B3-465F-8126-250E349AF85D}
const IID_IDXGIKEYEDMUTEX = com.Guid { a: 0x9d8e1289, b: 0xd7b3, c: 0x465f, d: [0x81, 0x26, 0x25, 0x0e, 0x34, 0x9a, 0xf8, 0x5d] };
// IDXGISwapChain {310D36A0-D2E7-4C0A-AA04-6A9D23B8886A}
const IID_IDXGISWAPCHAIN = com.Guid { a: 0x310d36a0, b: 0xd2e7, c: 0x4c0a, d: [0xaa, 0x04, 0x6a, 0x9d, 0x23, 0xb8, 0x88, 0x6a] };
// IDXGISwapChain1 {790A45F7-0D42-4876-983A-0A55CFE6F4AA}
const IID_IDXGISWAPCHAIN1 = com.Guid { a: 0x790a45f7, b: 0x0d42, c: 0x4876, d: [0x98, 0x3a, 0x0a, 0x55, 0xcf, 0xe6, 0xf4, 0xaa] };
// IDXGISwapChain3 {94D99BDB-F1F8-4AB0-B236-7DA0170EDAB1}
const IID_IDXGISWAPCHAIN3 = com.Guid { a: 0x94d99bdb, b: 0xf1f8, c: 0x4ab0, d: [0xb2, 0x36, 0x7d, 0xa0, 0x17, 0x0e, 0xda, 0xb1] };

// ---------------------------------------------------------------- vtable slots

// CreateDXGIFactory1(riid, ppFactory) and CreateDXGIFactory2(flags, riid,
// ppFactory), from dxgi.dll
type CreateFactory1Fn = extern c fn(*com.Guid, **u8) : i32;
type CreateFactory2Fn = extern c fn(u32, *com.Guid, **u8) : i32;

// IDXGIObject
const IDXGIOBJECT_GETPARENT = 6;
type GetParentFn = extern c fn(*u8, *com.Guid, **u8) : i32;
// IDXGIDeviceSubObject (IDXGIResource, IDXGISurface, IDXGISwapChain derive from it)
const IDXGIDEVICESUBOBJECT_GETDEVICE = 7;

// IDXGIFactory, IDXGIFactory1, IDXGIFactory2, IDXGIFactory4
const IDXGIFACTORY_ENUMADAPTERS = 7;
const IDXGIFACTORY_MAKEWINDOWASSOCIATION = 8;
const IDXGIFACTORY_CREATESWAPCHAIN = 10;
const IDXGIFACTORY1_ENUMADAPTERS1 = 12;
const IDXGIFACTORY1_ISCURRENT = 13;
const IDXGIFACTORY2_CREATESWAPCHAINFORHWND = 15;
const IDXGIFACTORY4_ENUMADAPTERBYLUID = 26;
const IDXGIFACTORY4_ENUMWARPADAPTER = 27;
// EnumAdapters, EnumAdapters1, IDXGIAdapter::EnumOutputs (index, out)
type EnumFn = extern c fn(*u8, u32, **u8) : i32;
type MakeWindowAssociationFn = extern c fn(*u8, *u8, u32) : i32;
type CreateSwapChainFn = extern c fn(*u8, *u8, *SwapChainDesc, **u8) : i32;
// returns a BOOL
type IsCurrentFn = extern c fn(*u8) : i32;
// (device or command queue, HWND, desc, fullscreen desc, restrict-to output, out)
type CreateSwapChainForHwndFn = extern c fn(*u8, *u8, *u8, *SwapChainDesc1, *u8, *u8, **u8) : i32;
type EnumAdapterByLuidFn = extern c fn(*u8, Luid, *com.Guid, **u8) : i32;
type EnumWarpAdapterFn = extern c fn(*u8, *com.Guid, **u8) : i32;

// IDXGIAdapter, IDXGIAdapter1
const IDXGIADAPTER_ENUMOUTPUTS = 7;
const IDXGIADAPTER_GETDESC = 8;
const IDXGIADAPTER1_GETDESC1 = 10;
type AdapterGetDescFn = extern c fn(*u8, *AdapterDesc) : i32;
type AdapterGetDesc1Fn = extern c fn(*u8, *AdapterDesc1) : i32;

// IDXGIOutput, IDXGIOutput1, IDXGIOutput5
const IDXGIOUTPUT_GETDESC = 7;
const IDXGIOUTPUT_GETDISPLAYMODELIST = 8;
const IDXGIOUTPUT_WAITFORVBLANK = 10;
const IDXGIOUTPUT1_DUPLICATEOUTPUT = 22;
const IDXGIOUTPUT5_DUPLICATEOUTPUT1 = 26;
type OutputGetDescFn = extern c fn(*u8, *OutputDesc) : i32;
type GetDisplayModeListFn = extern c fn(*u8, u32, u32, *u32, *ModeDesc) : i32;
// WaitForVBlank, IDXGIOutputDuplication's ReleaseFrame and UnMapDesktopSurface,
// IDXGISurface::Unmap
type HrFn = extern c fn(*u8) : i32;
type DuplicateOutputFn = extern c fn(*u8, *u8, **u8) : i32;
// (device, flags, format count, formats, out)
type DuplicateOutput1Fn = extern c fn(*u8, *u8, u32, u32, *u32, **u8) : i32;

// IDXGIOutputDuplication
const IDXGIOUTPUTDUPLICATION_GETDESC = 7;
const IDXGIOUTPUTDUPLICATION_ACQUIRENEXTFRAME = 8;
const IDXGIOUTPUTDUPLICATION_GETFRAMEDIRTYRECTS = 9;
const IDXGIOUTPUTDUPLICATION_GETFRAMEMOVERECTS = 10;
const IDXGIOUTPUTDUPLICATION_GETFRAMEPOINTERSHAPE = 11;
const IDXGIOUTPUTDUPLICATION_MAPDESKTOPSURFACE = 12;
const IDXGIOUTPUTDUPLICATION_UNMAPDESKTOPSURFACE = 13;
const IDXGIOUTPUTDUPLICATION_RELEASEFRAME = 14;
// returns nothing
type DuplGetDescFn = extern c fn(*u8, *OutduplDesc);
type AcquireNextFrameFn = extern c fn(*u8, u32, *OutduplFrameInfo, **u8) : i32;
// (buffer size in bytes, buffer, bytes needed or written)
type GetFrameDirtyRectsFn = extern c fn(*u8, u32, *Rect, *u32) : i32;
type GetFrameMoveRectsFn = extern c fn(*u8, u32, *OutduplMoveRect, *u32) : i32;
type GetFramePointerShapeFn = extern c fn(*u8, u32, *u8, *u32, *OutduplPointerShapeInfo) : i32;
type MapDesktopSurfaceFn = extern c fn(*u8, *MappedRect) : i32;

// IDXGIDevice
const IDXGIDEVICE_GETADAPTER = 7;
const IDXGIDEVICE_SETGPUTHREADPRIORITY = 10;
const IDXGIDEVICE_GETGPUTHREADPRIORITY = 11;
type GetAdapterFn = extern c fn(*u8, **u8) : i32;
type SetGpuThreadPriorityFn = extern c fn(*u8, i32) : i32;
type GetGpuThreadPriorityFn = extern c fn(*u8, *i32) : i32;

// IDXGIResource
const IDXGIRESOURCE_GETSHAREDHANDLE = 8;
const IDXGIRESOURCE_GETUSAGE = 9;
type GetSharedHandleFn = extern c fn(*u8, **u8) : i32;
type GetUsageFn = extern c fn(*u8, *u32) : i32;

// IDXGISurface
const IDXGISURFACE_GETDESC = 8;
const IDXGISURFACE_MAP = 9;
const IDXGISURFACE_UNMAP = 10;
type SurfaceGetDescFn = extern c fn(*u8, *SurfaceDesc) : i32;
type SurfaceMapFn = extern c fn(*u8, *MappedRect, u32) : i32;

// IDXGISwapChain, IDXGISwapChain3
const IDXGISWAPCHAIN_PRESENT = 8;
const IDXGISWAPCHAIN_GETBUFFER = 9;
const IDXGISWAPCHAIN_GETDESC = 12;
const IDXGISWAPCHAIN_RESIZEBUFFERS = 13;
const IDXGISWAPCHAIN_GETCONTAININGOUTPUT = 15;
const IDXGISWAPCHAIN3_GETCURRENTBACKBUFFERINDEX = 36;
type PresentFn = extern c fn(*u8, u32, u32) : i32;
type GetBufferFn = extern c fn(*u8, u32, *com.Guid, **u8) : i32;
type SwapChainGetDescFn = extern c fn(*u8, *SwapChainDesc) : i32;
// (buffer count, width, height, format, flags)
type ResizeBuffersFn = extern c fn(*u8, u32, u32, u32, u32, u32) : i32;
type GetContainingOutputFn = extern c fn(*u8, **u8) : i32;
type GetCurrentBackBufferIndexFn = extern c fn(*u8) : u32;

// ---------------------------------------------------------------- loading

// createFactory1 makes a DXGI 1.1 factory (CreateDXGIFactory1), the start
// of adapter and output enumeration.
fn createFactory1() : Factory ! com.HrError unsafe {
    let p = dxgiProc("CreateDXGIFactory1")?;
    var iid = IID_IDXGIFACTORY1;
    var out = mem.null<u8>();
    com.check(core.bitcast<CreateFactory1Fn>(p)(mem.addr(iid), mem.addr(out)), "CreateDXGIFactory1")?;
    Factory { ptr: com.Ptr.attach(out) }
}

// createFactory2 is CreateDXGIFactory2 (Windows 8.1 and later): flags
// CREATE_FACTORY_DEBUG asks for the debug layer's checks.
fn createFactory2(int flags = 0) : Factory ! com.HrError unsafe {
    let p = dxgiProc("CreateDXGIFactory2")?;
    var iid = IID_IDXGIFACTORY2;
    var out = mem.null<u8>();
    com.check(core.bitcast<CreateFactory2Fn>(p)(u32.wrap(flags), mem.addr(iid), mem.addr(out)), "CreateDXGIFactory2")?;
    Factory { ptr: com.Ptr.attach(out) }
}

// dxgiProc finds an export of dxgi.dll: ERROR_MOD_NOT_FOUND or
// ERROR_PROC_NOT_FOUND (as HRESULTs) when it is not there.
fn dxgiProc(str name) : *u8 ! com.HrError unsafe {
    let lib = dl.open("dxgi.dll");
    if lib == null { return com.HrError { call: "LoadLibrary dxgi.dll", hr: com.fromWin32(126) }; }
    let p = lib.sym(name);
    if mem.isNull(p) { return com.HrError { call: "GetProcAddress {name}", hr: com.fromWin32(127) }; }
    p
}

// ---------------------------------------------------------------- interfaces

// Object is IDXGIObject, the base of every DXGI interface: an owned
// reference (ptr) and what IUnknown and IDXGIObject give.
struct Object {
    com.Ptr ptr;

    // raw is the interface pointer, still owned by this value.
    fn raw(view self) : *u8 { self.ptr.raw() }

    fn isNull(view self) : bool { self.ptr.isNull() }

    // cast is QueryInterface for iid.
    fn cast(view self, com.Guid iid) : com.Ptr ! com.HrError { self.ptr.cast(iid) }

    // getParent is the object's parent, as its iid interface (an adapter's
    // factory, an output's adapter).
    fn getParent(view self, com.Guid iid) : com.Ptr ! com.HrError unsafe {
        var id = iid;
        var out = mem.null<u8>();
        let GetParentFn f = self.ptr.method(IDXGIOBJECT_GETPARENT);
        com.check(f(self.raw(), mem.addr(id), mem.addr(out)), "IDXGIObject::GetParent")?;
        com.Ptr.attach(out)
    }
}

// Factory is IDXGIFactory1 (createFactory2's is an IDXGIFactory2, which
// extends it).
struct Factory : Object {
    // enumAdapters1 is adapter i (EnumAdapters1), DXGI_ERROR_NOT_FOUND past
    // the last. Adapter 0 is the one the primary display is on.
    fn enumAdapters1(view self, int i) : Adapter ! com.HrError unsafe {
        var out = mem.null<u8>();
        let EnumFn f = self.ptr.method(IDXGIFACTORY1_ENUMADAPTERS1);
        com.check(f(self.raw(), u32.wrap(i), mem.addr(out)), "IDXGIFactory1::EnumAdapters1")?;
        Adapter { ptr: com.Ptr.attach(out) }
    }

    // adapters is every adapter, in EnumAdapters1's order (the software
    // Basic Render Driver last).
    fn adapters(view self) : List<Adapter> ! com.HrError {
        var out = List<Adapter>();
        var i = 0;
        loop {
            match self.enumAdapters1(i) {
                Ok(a) => ref out.push(a),
                Err(e) => {
                    if int(e.hr) == ERROR_NOT_FOUND { break; }
                    return e;
                },
            }
            i += 1;
        }
        out
    }

    // isCurrent is false once the system's adapters changed (IsCurrent):
    // make a new factory to see them.
    fn isCurrent(view self) : bool unsafe {
        let IsCurrentFn f = self.ptr.method(IDXGIFACTORY1_ISCURRENT);
        f(self.raw()) != 0
    }

    // makeWindowAssociation sets what DXGI does to the window by itself
    // (MWA_NO_ALT_ENTER, ...).
    fn makeWindowAssociation(view self, *u8 hwnd, int flags) : void ! com.HrError unsafe {
        let MakeWindowAssociationFn f = self.ptr.method(IDXGIFACTORY_MAKEWINDOWASSOCIATION);
        com.check(f(self.raw(), hwnd, u32.wrap(flags)), "IDXGIFactory::MakeWindowAssociation")?;
    }

    // createSwapChain makes a swapchain for a device (an ID3D11Device's
    // com.Ptr) and the window in desc.
    fn createSwapChain(view self, view com.Ptr device, SwapChainDesc desc) : SwapChain ! com.HrError unsafe {
        var d = desc;
        var out = mem.null<u8>();
        let CreateSwapChainFn f = self.ptr.method(IDXGIFACTORY_CREATESWAPCHAIN);
        com.check(f(self.raw(), device.raw(), mem.addr(d), mem.addr(out)), "IDXGIFactory::CreateSwapChain")?;
        SwapChain { ptr: com.Ptr.attach(out) }
    }

    // createSwapChainForHwnd is IDXGIFactory2::CreateSwapChainForHwnd
    // (Windows 8 and later), windowed: for a Direct3D 11 device, or a
    // Direct3D 12 command queue.
    fn createSwapChainForHwnd(view self, view com.Ptr device, *u8 hwnd, SwapChainDesc1 desc) : SwapChain ! com.HrError unsafe {
        let f2 = self.ptr.cast(IID_IDXGIFACTORY2)?;
        var d = desc;
        var out = mem.null<u8>();
        let none = mem.null<u8>();
        let CreateSwapChainForHwndFn f = f2.method(IDXGIFACTORY2_CREATESWAPCHAINFORHWND);
        com.check(f(f2.raw(), device.raw(), hwnd, mem.addr(d), none, none, mem.addr(out)), "IDXGIFactory2::CreateSwapChainForHwnd")?;
        SwapChain { ptr: com.Ptr.attach(out) }
    }

    // enumWarpAdapter is the WARP software adapter (IDXGIFactory4, Windows
    // 10 and later).
    fn enumWarpAdapter(view self) : Adapter ! com.HrError unsafe {
        let f4 = self.ptr.cast(IID_IDXGIFACTORY4)?;
        var iid = IID_IDXGIADAPTER1;
        var out = mem.null<u8>();
        let EnumWarpAdapterFn f = f4.method(IDXGIFACTORY4_ENUMWARPADAPTER);
        com.check(f(f4.raw(), mem.addr(iid), mem.addr(out)), "IDXGIFactory4::EnumWarpAdapter")?;
        Adapter { ptr: com.Ptr.attach(out) }
    }

    // enumAdapterByLuid is the adapter with a LUID (IDXGIFactory4), as
    // AdapterDesc.adapterLuid or a display configuration path names it.
    fn enumAdapterByLuid(view self, Luid luid) : Adapter ! com.HrError unsafe {
        let f4 = self.ptr.cast(IID_IDXGIFACTORY4)?;
        var iid = IID_IDXGIADAPTER1;
        var out = mem.null<u8>();
        let EnumAdapterByLuidFn f = f4.method(IDXGIFACTORY4_ENUMADAPTERBYLUID);
        com.check(f(f4.raw(), luid, mem.addr(iid), mem.addr(out)), "IDXGIFactory4::EnumAdapterByLuid")?;
        Adapter { ptr: com.Ptr.attach(out) }
    }
}

// Adapter is IDXGIAdapter1: a GPU, or WARP. d3d11.createDevice takes one.
struct Adapter : Object {
    // enumOutputs is output i (a display connected to this adapter),
    // DXGI_ERROR_NOT_FOUND past the last.
    fn enumOutputs(view self, int i) : Output ! com.HrError unsafe {
        var out = mem.null<u8>();
        let EnumFn f = self.ptr.method(IDXGIADAPTER_ENUMOUTPUTS);
        com.check(f(self.raw(), u32.wrap(i), mem.addr(out)), "IDXGIAdapter::EnumOutputs")?;
        Output { ptr: com.Ptr.attach(out) }
    }

    // outputs is every output of the adapter (none for WARP, a GPU with no
    // display, or a session with no desktop such as a service's, where
    // EnumOutputs answers DXGI_ERROR_NOT_CURRENTLY_AVAILABLE).
    fn outputs(view self) : List<Output> ! com.HrError {
        var out = List<Output>();
        var i = 0;
        loop {
            match self.enumOutputs(i) {
                Ok(o) => ref out.push(o),
                Err(e) => {
                    if int(e.hr) == ERROR_NOT_FOUND || int(e.hr) == ERROR_NOT_CURRENTLY_AVAILABLE { break; }
                    return e;
                },
            }
            i += 1;
        }
        out
    }

    fn getDesc(view self) : AdapterDesc ! com.HrError unsafe {
        var AdapterDesc d;
        let AdapterGetDescFn f = self.ptr.method(IDXGIADAPTER_GETDESC);
        com.check(f(self.raw(), mem.addr(d)), "IDXGIAdapter::GetDesc")?;
        d
    }

    fn getDesc1(view self) : AdapterDesc1 ! com.HrError unsafe {
        var AdapterDesc1 d;
        let AdapterGetDesc1Fn f = self.ptr.method(IDXGIADAPTER1_GETDESC1);
        com.check(f(self.raw(), mem.addr(d)), "IDXGIAdapter1::GetDesc1")?;
        d
    }
}

// Output is IDXGIOutput: a display.
struct Output : Object {
    fn getDesc(view self) : OutputDesc ! com.HrError unsafe {
        var OutputDesc d;
        let OutputGetDescFn f = self.ptr.method(IDXGIOUTPUT_GETDESC);
        com.check(f(self.raw(), mem.addr(d)), "IDXGIOutput::GetDesc")?;
        d
    }

    // getDisplayModeList is the modes the display offers in a format
    // (FORMAT_B8G8R8A8_UNORM, ...); flags ENUM_MODES_*.
    fn getDisplayModeList(view self, int format, int flags = 0) : List<ModeDesc> ! com.HrError unsafe {
        let GetDisplayModeListFn f = self.ptr.method(IDXGIOUTPUT_GETDISPLAYMODELIST);
        loop {
            var u32 n = 0;
            com.check(f(self.raw(), u32.wrap(format), u32.wrap(flags), mem.addr(n), mem.null<ModeDesc>()), "IDXGIOutput::GetDisplayModeList")?;
            var out = List<ModeDesc>();
            if n == 0 { return out; }
            let buf = mem.alloc<ModeDesc>(int(n));
            defer mem.free(buf);
            var got = n;
            let hr = f(self.raw(), u32.wrap(format), u32.wrap(flags), mem.addr(got), buf);
            // the list changed between the calls: ask again
            if int(hr) == ERROR_MORE_DATA { continue; }
            com.check(hr, "IDXGIOutput::GetDisplayModeList")?;
            for i in 0..int(got) { ref out.push(buf[i]); }
            return out;
        }
    }

    // waitForVBlank blocks until the display's next vertical blank.
    fn waitForVBlank(view self) : void ! com.HrError unsafe {
        let HrFn f = self.ptr.method(IDXGIOUTPUT_WAITFORVBLANK);
        com.check(f(self.raw()), "IDXGIOutput::WaitForVBlank")?;
    }

    // duplicateOutput starts desktop duplication of this display for a
    // Direct3D 11 device on the same adapter (IDXGIOutput1, Windows 8 and
    // later). It fails with E_ACCESSDENIED where there is no interactive
    // desktop (a service's session 0, the secure desktop), and with
    // DXGI_ERROR_UNSUPPORTED or DXGI_ERROR_NOT_CURRENTLY_AVAILABLE where
    // the display or the session can't be duplicated.
    fn duplicateOutput(view self, view com.Ptr device) : OutputDuplication ! com.HrError unsafe {
        let o1 = self.ptr.cast(IID_IDXGIOUTPUT1)?;
        var out = mem.null<u8>();
        let DuplicateOutputFn f = o1.method(IDXGIOUTPUT1_DUPLICATEOUTPUT);
        com.check(f(o1.raw(), device.raw(), mem.addr(out)), "IDXGIOutput1::DuplicateOutput")?;
        OutputDuplication { ptr: com.Ptr.attach(out) }
    }

    // duplicateOutput1 is duplicateOutput with the formats the caller
    // takes, in order of preference (IDXGIOutput5, Windows 10 1703 and
    // later): FORMAT_R16G16B16A16_FLOAT keeps HDR.
    fn duplicateOutput1(view self, view com.Ptr device, view List<int> formats) : OutputDuplication ! com.HrError unsafe {
        let o5 = self.ptr.cast(IID_IDXGIOUTPUT5)?;
        var fs = List<u32>.withCapacity(formats.len());
        for x in formats { ref fs.push(u32.wrap(x)); }
        var out = mem.null<u8>();
        let DuplicateOutput1Fn f = o5.method(IDXGIOUTPUT5_DUPLICATEOUTPUT1);
        com.check(f(o5.raw(), device.raw(), 0, u32.wrap(fs.len()), fs.asSlice().data(), mem.addr(out)), "IDXGIOutput5::DuplicateOutput1")?;
        OutputDuplication { ptr: com.Ptr.attach(out) }
    }
}

// AcquiredFrame is a frame from OutputDuplication.acquireNextFrame: what
// changed, and the desktop image (an ID3D11Texture2D: cast it, or
// cast(d3d11.IID_ID3D11TEXTURE2D)). Call releaseFrame when done with it.
struct AcquiredFrame {
    OutduplFrameInfo info;
    Resource resource;
}

// PointerShape is the pointer's image from getFramePointerShape.
struct PointerShape {
    List<u8> data;
    OutduplPointerShapeInfo info;
}

// OutputDuplication is IDXGIOutputDuplication: the frames of one display.
struct OutputDuplication : Object {
    // getDesc is the duplicated display's mode and rotation.
    fn getDesc(view self) : OutduplDesc unsafe {
        var d = OutduplDesc {};
        let DuplGetDescFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_GETDESC);
        f(self.raw(), mem.addr(d));
        d
    }

    // acquireNextFrame waits up to timeoutMs for the desktop to change:
    // DXGI_ERROR_WAIT_TIMEOUT when it didn't, DXGI_ERROR_ACCESS_LOST when
    // duplication must start again (a mode change, the secure desktop).
    // The frame before must have been released.
    fn acquireNextFrame(view self, int timeoutMs) : AcquiredFrame ! com.HrError unsafe {
        var info = OutduplFrameInfo {};
        var res = mem.null<u8>();
        let AcquireNextFrameFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_ACQUIRENEXTFRAME);
        com.check(f(self.raw(), u32.wrap(timeoutMs), mem.addr(info), mem.addr(res)), "IDXGIOutputDuplication::AcquireNextFrame")?;
        AcquiredFrame { info: info, resource: Resource { ptr: com.Ptr.attach(res) } }
    }

    // getFrameDirtyRects is the acquired frame's changed rectangles;
    // bufferBytes is a hint, its info.totalMetadataBufferSize.
    fn getFrameDirtyRects(view self, int bufferBytes) : List<Rect> ! com.HrError unsafe {
        let GetFrameDirtyRectsFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_GETFRAMEDIRTYRECTS);
        var size = max(bufferBytes, 16);
        loop {
            let n = size / 16;
            let buf = mem.alloc<Rect>(n);
            defer mem.free(buf);
            var u32 got = 0;
            let hr = f(self.raw(), u32.wrap(n * 16), buf, mem.addr(got));
            if int(hr) == ERROR_MORE_DATA && int(got) > n * 16 {
                size = int(got);
                continue;
            }
            com.check(hr, "IDXGIOutputDuplication::GetFrameDirtyRects")?;
            var out = List<Rect>.withCapacity(int(got) / 16);
            for i in 0..int(got) / 16 { ref out.push(buf[i]); }
            return out;
        }
    }

    // getFrameMoveRects is the acquired frame's moved rectangles, to copy
    // before its dirty ones are; bufferBytes as getFrameDirtyRects.
    fn getFrameMoveRects(view self, int bufferBytes) : List<OutduplMoveRect> ! com.HrError unsafe {
        let GetFrameMoveRectsFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_GETFRAMEMOVERECTS);
        var size = max(bufferBytes, 24);
        loop {
            let n = size / 24;
            let buf = mem.alloc<OutduplMoveRect>(n);
            defer mem.free(buf);
            var u32 got = 0;
            let hr = f(self.raw(), u32.wrap(n * 24), buf, mem.addr(got));
            if int(hr) == ERROR_MORE_DATA && int(got) > n * 24 {
                size = int(got);
                continue;
            }
            com.check(hr, "IDXGIOutputDuplication::GetFrameMoveRects")?;
            var out = List<OutduplMoveRect>.withCapacity(int(got) / 24);
            for i in 0..int(got) / 24 { ref out.push(buf[i]); }
            return out;
        }
    }

    // getFramePointerShape is the pointer's new image, when the acquired
    // frame's info.pointerShapeBufferSize (bufferBytes) is not 0.
    fn getFramePointerShape(view self, int bufferBytes) : PointerShape ! com.HrError unsafe {
        let GetFramePointerShapeFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_GETFRAMEPOINTERSHAPE);
        var size = max(bufferBytes, 1);
        loop {
            var data = List<u8>.withCapacity(size);
            for i in 0..size { ref data.push(0); }
            var info = OutduplPointerShapeInfo {};
            var u32 got = 0;
            let hr = f(self.raw(), u32.wrap(size), data.asMutSlice().data(), mem.addr(got), mem.addr(info));
            if int(hr) == ERROR_MORE_DATA && int(got) > size {
                size = int(got);
                continue;
            }
            com.check(hr, "IDXGIOutputDuplication::GetFramePointerShape")?;
            ref data.truncate(int(got));
            return PointerShape { data: data, info: info };
        }
    }

    // mapDesktopSurface maps the acquired frame's image when it is in
    // system memory (OutduplDesc.desktopImageInSystemMemory); else
    // DXGI_ERROR_UNSUPPORTED.
    fn mapDesktopSurface(view self) : MappedRect ! com.HrError unsafe {
        var m = MappedRect {};
        let MapDesktopSurfaceFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_MAPDESKTOPSURFACE);
        com.check(f(self.raw(), mem.addr(m)), "IDXGIOutputDuplication::MapDesktopSurface")?;
        m
    }

    fn unMapDesktopSurface(view self) : void ! com.HrError unsafe {
        let HrFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_UNMAPDESKTOPSURFACE);
        com.check(f(self.raw()), "IDXGIOutputDuplication::UnMapDesktopSurface")?;
    }

    // releaseFrame gives the acquired frame back (drop its resource first).
    fn releaseFrame(view self) : void ! com.HrError unsafe {
        let HrFn f = self.ptr.method(IDXGIOUTPUTDUPLICATION_RELEASEFRAME);
        com.check(f(self.raw()), "IDXGIOutputDuplication::ReleaseFrame")?;
    }
}

// Device is IDXGIDevice, which every Direct3D 11 device is too
// (d3d11.Device.dxgiDevice()).
struct Device : Object {
    // getAdapter is the adapter the device runs on.
    fn getAdapter(view self) : Adapter ! com.HrError unsafe {
        var out = mem.null<u8>();
        let GetAdapterFn f = self.ptr.method(IDXGIDEVICE_GETADAPTER);
        com.check(f(self.raw(), mem.addr(out)), "IDXGIDevice::GetAdapter")?;
        let a = com.Ptr.attach(out);
        Adapter { ptr: a.cast(IID_IDXGIADAPTER1)? }
    }

    // setGPUThreadPriority sets the device's GPU scheduling priority,
    // -7 to 7 (above 0 needs SeIncreaseBasePriorityPrivilege).
    fn setGPUThreadPriority(view self, int priority) : void ! com.HrError unsafe {
        let SetGpuThreadPriorityFn f = self.ptr.method(IDXGIDEVICE_SETGPUTHREADPRIORITY);
        com.check(f(self.raw(), i32.wrap(priority)), "IDXGIDevice::SetGPUThreadPriority")?;
    }

    fn getGPUThreadPriority(view self) : int ! com.HrError unsafe {
        var i32 p = 0;
        let GetGpuThreadPriorityFn f = self.ptr.method(IDXGIDEVICE_GETGPUTHREADPRIORITY);
        com.check(f(self.raw(), mem.addr(p)), "IDXGIDevice::GetGPUThreadPriority")?;
        int(p)
    }
}

// Resource is IDXGIResource: what a Direct3D resource is to DXGI, and a
// duplicated frame's image.
struct Resource : Object {
    // getDevice is the device that made the resource, as its iid interface.
    fn getDevice(view self, com.Guid iid) : com.Ptr ! com.HrError unsafe {
        var id = iid;
        var out = mem.null<u8>();
        let GetParentFn f = self.ptr.method(IDXGIDEVICESUBOBJECT_GETDEVICE);
        com.check(f(self.raw(), mem.addr(id), mem.addr(out)), "IDXGIDeviceSubObject::GetDevice")?;
        com.Ptr.attach(out)
    }

    // getSharedHandle is the handle another device opens a shared
    // resource (RESOURCE_MISC_SHARED) with.
    fn getSharedHandle(view self) : *u8 ! com.HrError unsafe {
        var h = mem.null<u8>();
        let GetSharedHandleFn f = self.ptr.method(IDXGIRESOURCE_GETSHAREDHANDLE);
        com.check(f(self.raw(), mem.addr(h)), "IDXGIResource::GetSharedHandle")?;
        h
    }

    // getUsage is the resource's USAGE_* flags.
    fn getUsage(view self) : int ! com.HrError unsafe {
        var u32 u = 0;
        let GetUsageFn f = self.ptr.method(IDXGIRESOURCE_GETUSAGE);
        com.check(f(self.raw(), mem.addr(u)), "IDXGIResource::GetUsage")?;
        int(u)
    }
}

// Surface is IDXGISurface: a 2D image, as a single-level Texture2D is.
struct Surface : Object {
    fn getDesc(view self) : SurfaceDesc ! com.HrError unsafe {
        var d = SurfaceDesc {};
        let SurfaceGetDescFn f = self.ptr.method(IDXGISURFACE_GETDESC);
        com.check(f(self.raw(), mem.addr(d)), "IDXGISurface::GetDesc")?;
        d
    }

    // map maps a CPU-readable or writable surface (MAP_READ, MAP_WRITE,
    // MAP_DISCARD); unmap when done.
    fn map(view self, int flags) : MappedRect ! com.HrError unsafe {
        var m = MappedRect {};
        let SurfaceMapFn f = self.ptr.method(IDXGISURFACE_MAP);
        com.check(f(self.raw(), mem.addr(m), u32.wrap(flags)), "IDXGISurface::Map")?;
        m
    }

    fn unmap(view self) : void ! com.HrError unsafe {
        let HrFn f = self.ptr.method(IDXGISURFACE_UNMAP);
        com.check(f(self.raw()), "IDXGISurface::Unmap")?;
    }
}

// SwapChain is IDXGISwapChain: a window's buffers.
struct SwapChain : Object {
    // present shows the next buffer after syncInterval vertical blanks (0:
    // at once) and returns the success code: S_OK, or STATUS_OCCLUDED when
    // the window can't be seen.
    fn present(view self, int syncInterval, int flags = 0) : i32 ! com.HrError unsafe {
        let PresentFn f = self.ptr.method(IDXGISWAPCHAIN_PRESENT);
        let hr = f(self.raw(), u32.wrap(syncInterval), u32.wrap(flags));
        com.check(hr, "IDXGISwapChain::Present")?;
        hr
    }

    // getBuffer is buffer i as its iid interface (d3d11.IID_ID3D11TEXTURE2D).
    fn getBuffer(view self, int i, com.Guid iid) : com.Ptr ! com.HrError unsafe {
        var id = iid;
        var out = mem.null<u8>();
        let GetBufferFn f = self.ptr.method(IDXGISWAPCHAIN_GETBUFFER);
        com.check(f(self.raw(), u32.wrap(i), mem.addr(id), mem.addr(out)), "IDXGISwapChain::GetBuffer")?;
        com.Ptr.attach(out)
    }

    fn getDesc(view self) : SwapChainDesc ! com.HrError unsafe {
        var d = SwapChainDesc {};
        let SwapChainGetDescFn f = self.ptr.method(IDXGISWAPCHAIN_GETDESC);
        com.check(f(self.raw(), mem.addr(d)), "IDXGISwapChain::GetDesc")?;
        d
    }

    // resizeBuffers resizes the buffers to the window (0 for count, width,
    // height or format keeps what there is); every reference to a buffer
    // must be gone first.
    fn resizeBuffers(view self, int count, int width, int height, int format, int flags = 0) : void ! com.HrError unsafe {
        let ResizeBuffersFn f = self.ptr.method(IDXGISWAPCHAIN_RESIZEBUFFERS);
        com.check(f(self.raw(), u32.wrap(count), u32.wrap(width), u32.wrap(height), u32.wrap(format), u32.wrap(flags)), "IDXGISwapChain::ResizeBuffers")?;
    }

    // getContainingOutput is the display most of the window is on.
    fn getContainingOutput(view self) : Output ! com.HrError unsafe {
        var out = mem.null<u8>();
        let GetContainingOutputFn f = self.ptr.method(IDXGISWAPCHAIN_GETCONTAININGOUTPUT);
        com.check(f(self.raw(), mem.addr(out)), "IDXGISwapChain::GetContainingOutput")?;
        Output { ptr: com.Ptr.attach(out) }
    }
}
