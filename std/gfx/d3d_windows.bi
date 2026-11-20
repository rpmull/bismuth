// What the Direct3D 11 and 12 backends share: COM calls through vtable
// slots, DXGI formats, and HLSL compiled at load by D3DCompile from
// d3dcompiler_47.dll, which every Windows 10 and 11 has.

import std.interop.dl;

struct Guid {
    u32 a;
    u16 b;
    u16 c;
    [8]u8 d;
}

type ComRelease = extern c fn(*u8) : u32;
type ComQuery = extern c fn(*u8, *Guid, **u8) : i32;
type BlobPointer = extern c fn(*u8) : *u8;
type BlobSize = extern c fn(*u8) : u64;
type D3DCompileFn = extern c fn(*u8, u64, *u8, *u8, *u8, *u8, *u8, u32, u32, **u8, **u8) : i32;

@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 s, i32 n, *u8 out, i32 cap, *u8 def, *u8 used) : i32;
@link("kernel32") extern c fn CreateEventW(*u8 attrs, i32 manual, i32 initial, *u16 name) : *u8;
@link("kernel32") extern c fn WaitForSingleObject(*u8 h, u32 ms) : u32;
@link("kernel32") extern c fn CloseHandle(*u8 h) : i32;

// com returns method i of a COM object's vtable.
fn com<T>(*u8 obj, int i) : T unsafe {
    let vtbl = mem.cast<*u8>(obj)[0];
    core.bitcast<T>(mem.cast<*u8>(vtbl)[i])
}

fn release(*u8 obj) unsafe {
    if mem.isNull(obj) { return; }
    let ComRelease f = com(obj, 2);
    f(obj);
}

fn query(*u8 obj, Guid iid) : *u8 unsafe {
    var id = iid;
    var out = mem.null<u8>();
    let ComQuery qi = com(obj, 0);
    if qi(obj, mem.addr(id), mem.addr(out)) < 0 { return mem.null<u8>(); }
    out
}

fn guid(u32 a, u16 b, u16 c, u8 d0, u8 d1, u8 d2, u8 d3, u8 d4, u8 d5, u8 d6, u8 d7) : Guid {
    Guid { a: a, b: b, c: c, d: [d0, d1, d2, d3, d4, d5, d6, d7] }
}

fn hr(i32 h) : str { "0x{u32.wrap(h):hex}" }

// IID_ID3D11Texture2D {6f15aaf2-d208-4e89-9ab4-489535d34f9c}
fn iidTexture2D() : Guid { guid(0x6f15aaf2, 0xd208, 0x4e89, 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c) }
// IID_IDXGIDevice {54ec77fa-1377-44e6-8c32-88fd5f44c84c}
fn iidDxgiDevice() : Guid { guid(0x54ec77fa, 0x1377, 0x44e6, 0x8c, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c) }

// wideStr converts a NUL-terminated UTF-16 string.
fn wideStr(*u16 w, str fallback) : str unsafe {
    var [512]u8 buf;
    let n = WideCharToMultiByte(65001, 0, w, -1, mem.cast<u8>(mem.addr(buf)), 512, mem.null<u8>(), mem.null<u8>());
    if n <= 1 { return fallback; }
    core.strFromBytes(mem.cast<u8>(mem.addr(buf)), int(n) - 1)
}

fn dxgiFormat(PixelFormat f) : u32 {
    match f {
        Rgba8 => 28,
        Bgra8 => 87,
        R8 => 61,
        Rgba16F => 10,
        Rgba32F => 2,
        Depth32F => 40,
        _ => 0,
    }
}

fn dxgiVertexFormat(ShaderVertexFormat f) : u32 {
    match f {
        Float => 41,
        Float2 => 16,
        Float3 => 6,
        Float4 => 2,
        Int => 43,
        Int2 => 18,
        Int3 => 8,
        Int4 => 4,
        Uint => 42,
        Uint2 => 17,
        Uint3 => 7,
        Uint4 => 3,
        Unorm8x4 => 28,
        None => 0,
    }
}

// D3D11_INPUT_ELEMENT_DESC and D3D12_INPUT_ELEMENT_DESC
struct D3DInputElement {
    *u8 semantic;
    u32 index;
    u32 format;
    u32 slot;
    u32 offset;
    u32 perInstance;
    u32 stepRate;
}

// d3dInputLayout fills the input elements of a vertex stage: semantic
// TEXCOORD<location>, as bic's HLSL names its attributes.
fn d3dInputLayout(view ShaderCode vs, *D3DInputElement out) : int unsafe {
    let n = int(vs.attrCount);
    for i in 0..n {
        let a = vs.attrs[i];
        let inst = vs.buffers[int(a.buffer)].instance;
        out[i] = D3DInputElement {
            semantic: "TEXCOORD".cstr(), index: u32.wrap(a.location), format: dxgiVertexFormat(a.format), slot: u32.wrap(a.buffer),
            offset: u32.wrap(a.offset), perInstance: inst ? 1 : 0, stepRate: inst ? 1 : 0,
        };
    }
    n
}

// D3DCode is a compiled stage: the blob holding its bytecode.
struct D3DCode {
    *u8 blob;
    *u8 code;
    u64 size;
}

// d3dCompile compiles a stage's HLSL for shader model 5.0.
fn d3dCompile(view ShaderCode c) : D3DCode ! GfxError unsafe {
    // loaded once by the OS; later opens only count references
    let lib = dl.open("d3dcompiler_47.dll");
    if lib == null { return GfxError.Unavailable("d3dcompiler_47.dll is not there"); }
    let sym = lib.sym("D3DCompile");
    if mem.isNull(sym) { return GfxError.Unavailable("d3dcompiler_47.dll has no D3DCompile"); }
    let compile = core.bitcast<D3DCompileFn>(sym);
    let target = c.stage == ShaderStage.Vertex ? "vs_5_0" : c.stage == ShaderStage.Fragment ? "ps_5_0" : "cs_5_0";
    let entry = cz(c.entry);
    let name = cz(c.name);
    defer free(entry);
    defer free(name);
    var blob = mem.null<u8>();
    var errs = mem.null<u8>();
    // D3DCOMPILE_OPTIMIZATION_LEVEL3 | ENABLE_STRICTNESS
    let h = compile(c.hlsl.cstr(), u64(c.hlsl.len()), name, mem.null<u8>(), mem.null<u8>(), entry, target.cstr(), 32768 | 2048, 0,
        mem.addr(blob), mem.addr(errs));
    if h < 0 {
        var msg = "";
        if !mem.isNull(errs) {
            let BlobPointer p = com(errs, 3);
            let BlobSize n = com(errs, 4);
            msg = core.strFromBytes(p(errs), int(n(errs)));
            release(errs);
        }
        return GfxError.Failed("D3DCompile of {c.name} ({target}) failed ({hr(h)}): {msg}");
    }
    release(errs);
    let BlobPointer p = com(blob, 3);
    let BlobSize n = com(blob, 4);
    D3DCode { blob: blob, code: p(blob), size: n(blob) }
}

// d3dWait blocks until a D3D12 fence reaches value.
fn d3dWaitEvent(*u8 ev) unsafe { WaitForSingleObject(ev, 4294967295); }
