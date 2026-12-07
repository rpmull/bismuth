// Shader packages: a shader stage as a file, written by `bic shader` as
// <fn>.bishader, so a program can load shaders it was not compiled with
// (mods, tools, hot reload). A package holds what core.shader(fn) gives:
// SPIR-V, MSL and HLSL, the DXBC and Metal library bic made where it ran
// on Windows or macOS, and the stage's interface.

import std.io.fs;

// loadShader reads a .bishader file written by `bic shader`.
fn loadShader(str path) : ShaderCode ! GfxError {
    let data = match fs.readText(path) {
        Ok(d) => d,
        Err(e) => { return GfxError.Invalid("{path}: {e}"); },
    };
    match parseShader(data) {
        Ok(c) => c,
        Err(why) => GfxError.Invalid("{path}: {why}"),
    }
}

// parseShader reads a shader package from memory (an embedded file, an
// archive).
fn parseShader(view str data) : ShaderCode ! str {
    var r = PackReader { data: data, at: 0 };
    if data.len() < 12 || data.sub(0, 8) != "BISHADER" { return "not a shader package"; }
    r.at = 8;
    let version = ref r.int()?;
    if version < 1 || version > 3 { return "shader package version {version}; this std.gfx reads versions 1 to 3"; }
    let stage = match ref r.int()? {
        0 => ShaderStage.Vertex,
        1 => ShaderStage.Fragment,
        2 => ShaderStage.Compute,
        _ => { return "unknown shader stage"; },
    };
    let name = ref r.str()?;
    let entry = ref r.str()?;
    let spirv = ref r.str()?;
    let msl = ref r.str()?;
    let hlsl = ref r.str()?;
    let dxbc = ref r.str()?;
    let metallib = ref r.str()?;
    let gx = i32(ref r.int()?);
    let gy = i32(ref r.int()?);
    let gz = i32(ref r.int()?);
    var [8]ShaderVertexBuffer bufs;
    let nbuf = ref r.count(8)?;
    for i in 0..nbuf {
        let stride = i32(ref r.int()?);
        bufs[i] = ShaderVertexBuffer { stride: stride, instance: ref r.int()? != 0 };
    }
    var [16]ShaderVertexAttr attrs;
    let nattr = ref r.count(16)?;
    for i in 0..nattr {
        let location = i32(ref r.int()?);
        let buffer = i32(ref r.int()?);
        let offset = i32(ref r.int()?);
        attrs[i] = ShaderVertexAttr { location: location, buffer: buffer, offset: offset, format: vertexFormatOf(ref r.int()?)? };
    }
    var [16]ShaderBinding binds;
    let nbind = ref r.count(16)?;
    for i in 0..nbind {
        let kind = match ref r.int()? {
            0 => ShaderBindingKind.Uniform,
            1 => ShaderBindingKind.Texture,
            2 => ShaderBindingKind.Sampler,
            3 => ShaderBindingKind.Storage,
            4 => ShaderBindingKind.StorageReadOnly,
            5 => ShaderBindingKind.StorageImage,
            _ => { return "unknown binding kind"; },
        };
        let slot = i32(ref r.int()?);
        let size = i32(ref r.int()?);
        let set = i32(ref r.int()?);
        let binding = i32(ref r.int()?);
        let metal = i32(ref r.int()?);
        binds[i] = ShaderBinding { kind: kind, slot: slot, size: size, set: set, binding: binding, metal: metal, hlsl: i32(ref r.int()?) };
    }
    // version 2: what the stage needs of the device
    var plain = "";
    var u32 features = 0;
    var i32 sgSize = 0;
    var i32 wgBytes = 0;
    var [4]ShaderCoopShape coops;
    var ncoop = 0;
    if version >= 2 {
        plain = ref r.str()?;
        features = u32.wrap(ref r.int()?);
        sgSize = i32(ref r.int()?);
        wgBytes = i32(ref r.int()?);
        ncoop = ref r.count(4)?;
        for i in 0..ncoop {
            let m = i32(ref r.int()?);
            let n = i32(ref r.int()?);
            let k = i32(ref r.int()?);
            let a = scalarOf(ref r.int()?)?;
            let b = scalarOf(ref r.int()?)?;
            coops[i] = ShaderCoopShape { m: m, n: n, k: k, a: a, b: b, c: scalarOf(ref r.int()?)? };
        }
    }
    // version 3: the WGSL
    let wgsl = version >= 3 ? ref r.str()? : "";
    if r.at != data.len() { return "{data.len() - r.at} bytes after the package"; }
    ShaderCode {
        stage: stage, name: name, entry: entry, spirv: spirv, msl: msl, hlsl: hlsl, dxbc: dxbc, metallib: metallib,
        groupX: gx, groupY: gy, groupZ: gz,
        bufferCount: i32(nbuf), buffers: bufs,
        attrCount: i32(nattr), attrs: attrs,
        bindingCount: i32(nbind), bindings: binds,
        spirvPlain: plain, features: features, subgroupSize: sgSize, workgroupBytes: wgBytes, coopCount: i32(ncoop), coops: coops, wgsl: wgsl,
    }
}

fn scalarOf(int n) : ShaderScalar ! str {
    match n {
        0 => ShaderScalar.F16,
        1 => ShaderScalar.F32,
        2 => ShaderScalar.I8,
        3 => ShaderScalar.U8,
        4 => ShaderScalar.I16,
        5 => ShaderScalar.U16,
        6 => ShaderScalar.I32,
        7 => ShaderScalar.U32,
        _ => "unknown cooperative matrix element type {n}",
    }
}

fn vertexFormatOf(int n) : ShaderVertexFormat ! str {
    match n {
        0 => ShaderVertexFormat.None,
        1 => ShaderVertexFormat.Float,
        2 => ShaderVertexFormat.Float2,
        3 => ShaderVertexFormat.Float3,
        4 => ShaderVertexFormat.Float4,
        5 => ShaderVertexFormat.Int,
        6 => ShaderVertexFormat.Int2,
        7 => ShaderVertexFormat.Int3,
        8 => ShaderVertexFormat.Int4,
        9 => ShaderVertexFormat.Uint,
        10 => ShaderVertexFormat.Uint2,
        11 => ShaderVertexFormat.Uint3,
        12 => ShaderVertexFormat.Uint4,
        13 => ShaderVertexFormat.Unorm8x4,
        14 => ShaderVertexFormat.Unorm8x2,
        15 => ShaderVertexFormat.Snorm8x2,
        16 => ShaderVertexFormat.Snorm8x4,
        17 => ShaderVertexFormat.Uint8x2,
        18 => ShaderVertexFormat.Uint8x4,
        19 => ShaderVertexFormat.Sint8x2,
        20 => ShaderVertexFormat.Sint8x4,
        21 => ShaderVertexFormat.Unorm16x2,
        22 => ShaderVertexFormat.Unorm16x4,
        23 => ShaderVertexFormat.Snorm16x2,
        24 => ShaderVertexFormat.Snorm16x4,
        25 => ShaderVertexFormat.Uint16x2,
        26 => ShaderVertexFormat.Uint16x4,
        27 => ShaderVertexFormat.Sint16x2,
        28 => ShaderVertexFormat.Sint16x4,
        29 => ShaderVertexFormat.Half2,
        30 => ShaderVertexFormat.Half4,
        31 => ShaderVertexFormat.Unorm1010102,
        _ => { return "unknown vertex format {n}"; },
    }
}

struct PackReader {
    str data;
    int at;
}

impl PackReader {
    // int reads a little-endian i32.
    fn int(ref self) : int ! str {
        if self.at + 4 > self.data.len() { return "truncated"; }
        var u32 v = 0;
        for i in 0..4 { v |= u32(self.data.byteAt(self.at + i)) << u32(8 * i); }
        self.at += 4;
        int(i32(v))
    }

    // count reads a list length of at most max.
    fn count(ref self, int max) : int ! str {
        let n = ref self.int()?;
        if n < 0 || n > max { return "a list of {n} (at most {max})"; }
        n
    }

    // str reads a u32 length and that many bytes.
    fn str(ref self) : str ! str {
        let n = ref self.int()?;
        if n < 0 || self.at + n > self.data.len() { return .Err("truncated"); }
        let s = self.data.sub(self.at, self.at + n);
        self.at += n;
        .Ok(s)
    }
}
