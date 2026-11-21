// shaderc on Windows: HLSL to DXBC with D3DCompile from d3dcompiler_47.dll
// (cmd/bic/shaderbin_windows.go).

import std.interop.dl;

const NOCOMP = "no compiler on this host";

// D3DCOMPILE_OPTIMIZATION_LEVEL3 | D3DCOMPILE_ENABLE_STRICTNESS, as the
// D3D backends use when they compile at load
const D3D_FLAGS = 34816;

type D3DCompileFn = extern c fn(*u8, u64, *u8, *u8, *u8, *u8, *u8, u32, u32, **u8, **u8) : i32;
type BlobPointer = extern c fn(*u8) : *u8;
type BlobSize = extern c fn(*u8) : u64;
type ComRelease = extern c fn(*u8) : u32;

fn compilerID(view str kind) : str {
    if kind == "dxbc" { return "d3dcompiler_47 flags {D3D_FLAGS}"; }
    "{kind}"
}

// slot is method i of a COM object's vtable.
fn slot(*u8 obj, int i) : *u8 unsafe {
    let vtbl = mem.cast<*u8>(obj)[0];
    mem.cast<*u8>(vtbl)[i]
}

// blobBytes copies an ID3DBlob's contents and releases it.
fn blobBytes(*u8 blob) : str unsafe {
    if mem.isNull(blob) { return ""; }
    let p = core.bitcast<BlobPointer>(slot(blob, 3));
    let n = core.bitcast<BlobSize>(slot(blob, 4));
    let data = p(blob);
    let size = int(n(blob));
    var r = "";
    if size > 0 { r = core.strFromBytes(data, size); }
    let rel = core.bitcast<ComRelease>(slot(blob, 2));
    rel(blob);
    r
}

fn hex32(i32 h) : str {
    let digits = "0123456789abcdef";
    let v = u32.wrap(h);
    var b = StrBuf.new();
    var sh = 28;
    while sh >= 0 {
        let d = int((v >> u32(sh)) & u32(15));
        ref b.write(digits.sub(d, d + 1));
        sh -= 4;
    }
    b.str()
}

fn compileDXBC(view str hlsl, view str name, view str entry, view str prof, ref str err) : str unsafe {
    let lib = dl.open("d3dcompiler_47.dll");
    if lib == null {
        err = NOCOMP;
        return "";
    }
    let sym = lib.sym("D3DCompile");
    if mem.isNull(sym) {
        err = NOCOMP;
        return "";
    }
    if hlsl.len() == 0 {
        err = "no HLSL";
        return "";
    }
    let compile = core.bitcast<D3DCompileFn>(sym);
    let src = "{hlsl}";
    let cname = "{name}";
    let centry = "{entry}";
    let cprof = "{prof}";
    var code = mem.null<u8>();
    var errs = mem.null<u8>();
    let h = compile(src.cstr(), u64(src.len()), cname.cstr(), mem.null<u8>(), mem.null<u8>(), centry.cstr(), cprof.cstr(),
        u32(D3D_FLAGS), u32(0), mem.addr(code), mem.addr(errs));
    let msg = blobBytes(errs);
    if h < 0 {
        blobBytes(code);
        err = "D3DCompile {name} ({prof}) failed (HRESULT 0x{hex32(h)}): {msg}";
        return "";
    }
    blobBytes(code)
}

fn compileMetalLib(view str msl, view str name, ref str err) : str {
    err = NOCOMP;
    ""
}
