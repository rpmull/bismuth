// What the Direct3D 11 and 12 backends share: COM calls through vtable
// slots (std.interop.com), DXGI formats, and shader bytecode: the DXBC bic
// compiled ahead of time, else a copy cached on disk, else HLSL compiled
// at load by D3DCompile from d3dcompiler_47.dll, which every Windows 10
// and 11 has. The Direct3D 11 and DXGI layouts, constants, IIDs and slots
// are std.os.windows.d3d11's and std.os.windows.dxgi's; D3D12 shares the
// ones its headers share with D3D11 (viewports, rectangles, samplers,
// depth-stencil state, input elements).

import std.interop.com as icom;
import std.interop.dl;
import std.io.fs;
import std.os;
import std.os.windows.d3d11;
import std.os.windows.dxgi;

type Guid = icom.Guid;

type BlobPointer = extern c fn(*u8) : *u8;
type BlobSize = extern c fn(*u8) : u64;
type D3DCompileFn = extern c fn(*u8, u64, *u8, *u8, *u8, *u8, *u8, u32, u32, **u8, **u8) : i32;

@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 s, i32 n, *u8 out, i32 cap, *u8 def, *u8 used) : i32;
@link("kernel32") extern c fn CreateEventW(*u8 attrs, i32 manual, i32 initial, *u16 name) : *u8;
@link("kernel32") extern c fn WaitForSingleObject(*u8 h, u32 ms) : u32;
@link("kernel32") extern c fn CloseHandle(*u8 h) : i32;
@link("kernel32") extern c fn MoveFileExW(*u16 from, *u16 to, u32 flags) : i32;
@link("kernel32") extern c fn GetCurrentProcessId() : u32;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 s, i32 n, *u16 out, i32 cap) : i32;

// com returns method i of a COM object's vtable.
fn com<T>(*u8 obj, int i) : T unsafe { icom.method<T>(obj, i) }

// release calls IUnknown::Release, if obj is not null.
fn release(*u8 obj) unsafe { icom.release(obj); }

// query is QueryInterface for iid, or a null pointer.
fn query(*u8 obj, Guid iid) : *u8 unsafe { icom.query(obj, iid) }

fn guid(u32 a, u16 b, u16 c, u8 d0, u8 d1, u8 d2, u8 d3, u8 d4, u8 d5, u8 d6, u8 d7) : Guid { icom.guid(a, b, c, d0, d1, d2, d3, d4, d5, d6, d7) }

fn hr(i32 h) : str { "0x{u32.wrap(h):hex}" }

// wideStr converts a NUL-terminated UTF-16 string.
fn wideStr(*u16 w, str fallback) : str unsafe {
    var [512]u8 buf;
    let n = WideCharToMultiByte(65001, 0, w, -1, mem.cast<u8>(mem.addr(buf)), 512, mem.null<u8>(), mem.null<u8>());
    if n <= 1 { return fallback; }
    core.strFromBytes(mem.cast<u8>(mem.addr(buf)), int(n) - 1)
}

fn dxgiFormat(PixelFormat f) : u32 {
    u32(match f {
        Rgba8 => dxgi.FORMAT_R8G8B8A8_UNORM,
        Bgra8 => dxgi.FORMAT_B8G8R8A8_UNORM,
        R8 => dxgi.FORMAT_R8_UNORM,
        Rgba16F => dxgi.FORMAT_R16G16B16A16_FLOAT,
        Rgba32F => dxgi.FORMAT_R32G32B32A32_FLOAT,
        Depth32F => dxgi.FORMAT_D32_FLOAT,
        R16F => dxgi.FORMAT_R16_FLOAT,
        Rg16F => dxgi.FORMAT_R16G16_FLOAT,
        R32F => dxgi.FORMAT_R32_FLOAT,
        Rg32F => dxgi.FORMAT_R32G32_FLOAT,
        Rgba16 => dxgi.FORMAT_R16G16B16A16_UNORM,
        Rgba8Srgb => dxgi.FORMAT_R8G8B8A8_UNORM_SRGB,
        Bgra8Srgb => dxgi.FORMAT_B8G8R8A8_UNORM_SRGB,
        Depth16 => dxgi.FORMAT_D16_UNORM,
        Depth24Stencil8 => dxgi.FORMAT_D24_UNORM_S8_UINT,
        R32U => dxgi.FORMAT_R32_UINT,
        Bc1 => dxgi.FORMAT_BC1_UNORM,
        Bc3 => dxgi.FORMAT_BC3_UNORM,
        Bc5 => dxgi.FORMAT_BC5_UNORM,
        Bc7 => dxgi.FORMAT_BC7_UNORM,
        _ => dxgi.FORMAT_UNKNOWN,
    })
}

// A sampled depth texture is made typeless, with a depth view (dxgiFormat)
// and a shader resource view of its depth as a color format.
fn dxgiDepthTypeless(PixelFormat f) : u32 {
    u32(match f { Depth16 => dxgi.FORMAT_R16_TYPELESS, Depth24Stencil8 => dxgi.FORMAT_R24G8_TYPELESS, _ => dxgi.FORMAT_R32_TYPELESS })
}

fn dxgiDepthSrv(PixelFormat f) : u32 {
    u32(match f { Depth16 => dxgi.FORMAT_R16_UNORM, Depth24Stencil8 => dxgi.FORMAT_R24_UNORM_X8_TYPELESS, _ => dxgi.FORMAT_R32_FLOAT })
}

// d3dFormatSupport is what D3D11_FORMAT_SUPPORT (and D3D12_FORMAT_SUPPORT1,
// the same bits) must say for images of a format: TEXTURE2D and
// SHADER_SAMPLE, then RENDER_TARGET or DEPTH_STENCIL for render targets.
fn d3dFormatWant(PixelFormat f, bool target) : u32 {
    if isDepth(f) { return 32 | 65536; }                         // TEXTURE2D, DEPTH_STENCIL (sampled through dxgiDepthSrv)
    var u32 want = 32;                                           // TEXTURE2D
    if !isInteger(f) { want = want | 256; }                      // SHADER_SAMPLE
    if target { want = want | 16384; }                           // RENDER_TARGET
    want
}

fn dxgiVertexFormat(ShaderVertexFormat f) : u32 {
    u32(match f {
        Float => dxgi.FORMAT_R32_FLOAT,
        Float2 => dxgi.FORMAT_R32G32_FLOAT,
        Float3 => dxgi.FORMAT_R32G32B32_FLOAT,
        Float4 => dxgi.FORMAT_R32G32B32A32_FLOAT,
        Int => dxgi.FORMAT_R32_SINT,
        Int2 => dxgi.FORMAT_R32G32_SINT,
        Int3 => dxgi.FORMAT_R32G32B32_SINT,
        Int4 => dxgi.FORMAT_R32G32B32A32_SINT,
        Uint => dxgi.FORMAT_R32_UINT,
        Uint2 => dxgi.FORMAT_R32G32_UINT,
        Uint3 => dxgi.FORMAT_R32G32B32_UINT,
        Uint4 => dxgi.FORMAT_R32G32B32A32_UINT,
        Unorm8x4 => dxgi.FORMAT_R8G8B8A8_UNORM,
        Unorm8x2 => dxgi.FORMAT_R8G8_UNORM,
        Snorm8x2 => dxgi.FORMAT_R8G8_SNORM,
        Snorm8x4 => dxgi.FORMAT_R8G8B8A8_SNORM,
        Uint8x2 => dxgi.FORMAT_R8G8_UINT,
        Uint8x4 => dxgi.FORMAT_R8G8B8A8_UINT,
        Sint8x2 => dxgi.FORMAT_R8G8_SINT,
        Sint8x4 => dxgi.FORMAT_R8G8B8A8_SINT,
        Unorm16x2 => dxgi.FORMAT_R16G16_UNORM,
        Unorm16x4 => dxgi.FORMAT_R16G16B16A16_UNORM,
        Snorm16x2 => dxgi.FORMAT_R16G16_SNORM,
        Snorm16x4 => dxgi.FORMAT_R16G16B16A16_SNORM,
        Uint16x2 => dxgi.FORMAT_R16G16_UINT,
        Uint16x4 => dxgi.FORMAT_R16G16B16A16_UINT,
        Sint16x2 => dxgi.FORMAT_R16G16_SINT,
        Sint16x4 => dxgi.FORMAT_R16G16B16A16_SINT,
        Half2 => dxgi.FORMAT_R16G16_FLOAT,
        Half4 => dxgi.FORMAT_R16G16B16A16_FLOAT,
        Unorm1010102 => dxgi.FORMAT_R10G10B10A2_UNORM,
        None => dxgi.FORMAT_UNKNOWN,
    })
}

// d3dInputLayout fills the input elements of a vertex stage (a
// D3D11_INPUT_ELEMENT_DESC is a D3D12_INPUT_ELEMENT_DESC): semantic
// TEXCOORD<location>, as bic's HLSL names its attributes.
fn d3dInputLayout(view ShaderCode vs, *d3d11.InputElementDesc out) : int unsafe {
    let n = int(vs.attrCount);
    for i in 0..n {
        let a = vs.attrs[i];
        let inst = vs.buffers[int(a.buffer)].instance;
        out[i] = d3d11.InputElementDesc {
            semanticName: "TEXCOORD".cstr(), semanticIndex: u32.wrap(a.location), format: dxgiVertexFormat(a.format), inputSlot: u32.wrap(a.buffer),
            alignedByteOffset: u32.wrap(a.offset), inputSlotClass: u32(inst ? d3d11.INPUT_PER_INSTANCE_DATA : d3d11.INPUT_PER_VERTEX_DATA),
            instanceDataStepRate: inst ? 1 : 0,
        };
    }
    n
}

// D3DCode is a stage's bytecode: in a blob from D3DCompile, or (blob
// null) in the bytes after the struct, in the same allocation. Free it
// with d3dFreeCode.
struct D3DCode {
    *u8 blob;
    *u8 code;
    u64 size;
}

fn d3dFreeCode(*D3DCode x) unsafe {
    if mem.isNull(x) { return; }
    release(x[0].blob);
    free(mem.cast<u8>(x));
}

// d3dCodeBytes copies bytecode into a D3DCode.
fn d3dCodeBytes(*u8 p, int n) : *D3DCode unsafe {
    let raw = calloc(1, sizeof(D3DCode) + n);
    let x = mem.cast<D3DCode>(raw);
    let code = mem.offset(raw, sizeof(D3DCode));
    mem.copy(code, p, n);
    x[0] = D3DCode { blob: mem.null<u8>(), code: code, size: u64(n) };
    x
}

// isDXBC says whether bytes look like a whole DXBC container: the magic,
// and the total size its header gives. D3D checks the rest (its checksum)
// when it makes the shader.
fn isDXBC(view str b) : bool {
    if b.len() < 32 || b.sub(0, 4) != "DXBC" { return false; }
    var u32 n = 0;
    for i in 0..4 { n |= u32(b.byteAt(24 + i)) << u32(8 * i); }
    int(n) == b.len()
}

// d3dCode returns a stage's bytecode: its precompiled DXBC; else the copy
// in the shader cache from an earlier run; else its HLSL compiled now,
// which counts in Device.sourceCompiles and is saved to the cache.
// BISMUTH_SHADER_BINARIES=0 ignores precompiled DXBC.
fn d3dCode(*DevState s, view ShaderCode c) : *D3DCode ! GfxError unsafe {
    if (os.env("BISMUTH_SHADER_BINARIES") ?? "") != "0" && isDXBC(c.dxbc) {
        return d3dCodeBytes(core.strData(c.dxbc), c.dxbc.len());
    }
    let target = c.stage == ShaderStage.Vertex ? "vs_5_0" : c.stage == ShaderStage.Fragment ? "ps_5_0" : "cs_5_0";
    // the key: what D3DCompile is given; the file holds it, so a hash
    // collision is a miss, never the wrong shader
    let key = "{target}\n{c.entry}\n{c.hlsl}";
    let path = d3dCachePath(key);
    if path != "" {
        let got = d3dCacheRead(path, key);
        if got != "" { return d3dCodeBytes(core.strData(got), got.len()); }
    }
    let x = d3dCompile(c, target)?;
    s[0].sourceCompiles += 1;
    if path != "" { d3dCacheWrite(path, key, x); }
    x
}

// d3dCompile compiles a stage's HLSL for shader model 5.0.
fn d3dCompile(view ShaderCode c, str target) : *D3DCode ! GfxError unsafe {
    // loaded once by the OS; later opens only count references
    let lib = dl.open("d3dcompiler_47.dll");
    if lib == null { return GfxError.Unavailable("d3dcompiler_47.dll is not there"); }
    let sym = lib.sym("D3DCompile");
    if mem.isNull(sym) { return GfxError.Unavailable("d3dcompiler_47.dll has no D3DCompile"); }
    let compile = core.bitcast<D3DCompileFn>(sym);
    let entry = cz(c.entry);
    let name = cz(c.name);
    defer free(entry);
    defer free(name);
    var blob = mem.null<u8>();
    var errs = mem.null<u8>();
    // D3DCOMPILE_OPTIMIZATION_LEVEL3 | ENABLE_STRICTNESS, as bic compiles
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
    let x = mem.cast<D3DCode>(calloc(1, sizeof(D3DCode)));
    x[0] = D3DCode { blob: blob, code: p(blob), size: n(blob) };
    x
}

// ---------------------------------------------------------------- shader cache

// d3dCacheDir is where compiled HLSL is kept between runs:
// BISMUTH_SHADER_CACHE, else %LOCALAPPDATA%\bismuth\shader-cache; "" if
// there is nowhere, or BISMUTH_SHADER_CACHE=off.
fn d3dCacheDir() : str {
    let env = os.env("BISMUTH_SHADER_CACHE") ?? "";
    if env == "off" { return ""; }
    if env != "" {
        if !fs.exists(env) { tryMakeDir(env); }
        return fs.exists(env) ? env : "";
    }
    let base = os.env("LOCALAPPDATA") ?? "";
    if base == "" { return ""; }
    let top = "{base}\\bismuth";
    let dir = "{top}\\shader-cache";
    if !fs.exists(dir) {
        if !fs.exists(top) { tryMakeDir(top); }
        tryMakeDir(dir);
    }
    fs.exists(dir) ? dir : ""
}

// d3dCachePath names key's file: 64-bit FNV-1a of the key, and its length.
fn d3dCachePath(view str key) : str {
    let dir = d3dCacheDir();
    if dir == "" { return ""; }
    var u64 h = 14695981039346656037;
    for i in 0..key.len() {
        h ^= u64(key.byteAt(i));
        h *= 1099511628211;
    }
    "{dir}\\{hex64(h)}-{key.len()}.dxbc"
}

fn tryMakeDir(str d) { match fs.makeDir(d) { Ok(_) => {}, Err(_) => {} } }

// wz converts to a NUL-terminated UTF-16 string the caller frees.
fn wz(str s) : *u16 unsafe {
    let n = i32.wrap(s.len());
    let out = mem.cast<u16>(calloc(int(n) + 1, 2));
    if n > 0 { MultiByteToWideChar(65001, 0, s.cstr(), n, out, n + 1); }
    out
}

fn hex64(u64 v) : str {
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    for i in 0..16 {
        let d = int((v >> u64(60 - 4 * i)) & 15);
        ref b.writeByte(digits.byteAt(d));
    }
    ref b.take()
}

// A cache file is the key, then the DXBC: "BISC", the key's length (u32),
// the key, the bytecode.
fn d3dCacheRead(str path, view str key) : str {
    let data = match fs.readText(path) { Ok(d) => d, Err(_) => { return ""; } };
    let head = 8 + key.len();
    if data.len() <= head || data.sub(0, 4) != "BISC" { return ""; }
    var u32 n = 0;
    for i in 0..4 { n |= u32(data.byteAt(4 + i)) << u32(8 * i); }
    if int(n) != key.len() || data.sub(8, head) != key { return ""; }
    let code = data.sub(head, data.len());
    isDXBC(code) ? code : ""
}

// d3dCacheWrite saves bytecode for key, to a temporary file renamed over
// path, so a reader never sees half a file. Failing is only a miss later.
fn d3dCacheWrite(str path, view str key, *D3DCode x) unsafe {
    var b = StrBuf.new();
    ref b.writeBytes("BISC".cstr(), 4);
    let n = key.len();
    for i in 0..4 { ref b.writeByte(u8((n >> (8 * i)) & 255)); }
    ref b.writeBytes(core.strData(key), n);
    ref b.writeBytes(x[0].code, int(x[0].size));
    let tmp = "{path}.{GetCurrentProcessId()}.tmp";
    if fs.write(tmp, ref b.take()).isErr() { return; }
    let wtmp = wz(tmp);
    let wpath = wz(path);
    defer free(mem.cast<u8>(wtmp));
    defer free(mem.cast<u8>(wpath));
    // MOVEFILE_REPLACE_EXISTING
    if MoveFileExW(wtmp, wpath, 1) == 0 { match fs.remove(tmp) { Ok(_) => {}, Err(_) => {} } }
}

// d3dWait blocks until a D3D12 fence reaches value.
fn d3dWaitEvent(*u8 ev) unsafe { WaitForSingleObject(ev, 4294967295); }
