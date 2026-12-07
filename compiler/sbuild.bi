// sbuild: shader stages (a port of shader_build.go). Functions marked
// @vertex, @fragment or @compute are checked against the shader subset of
// the language and compiled to SPIR-V, MSL and HLSL after the whole
// program has been type-checked. They stay ordinary functions too.

import util;
import ast;
import types;
import lexer;
import checker;
import ccall;
import cexpr;
import cstmt;
import mshader.sir;
import mshader.slayout;
import mshader.spirv;
import mshader.stext;
import mshader.swgsl;
import shaderbin;

struct B {
    sir.Module m;
    int entry;              // the stage's function instance
    util.IntMap funcs;      // instance -> shader function
    util.IntMap building;   // instance -> 1 while its body is built
    util.IntMap structs;    // Bismuth struct type -> shader struct type
    util.IntMap vars;       // symbol -> shader variable
    int nvar;
    int curFn;              // the shader function being built (-1)
    int fi;                 // its instance (-1)
    List<int> out;          // the statement list being built
    int quiet;              // inside a std function: report at the call site
    str why;                // the first problem found while quiet
    bool bad;
    util.StrMap lines;      // lines with an error already
    // The stage's @uniform blocks and storage buffers are read where they are bound, never
    // copied: a helper called with one gets a copy of its own (spec) that names the stage's
    // block instead of taking it by value. A block the shader assigns to keeps the copy.
    util.IntMap stageVar;   // shader variable of a uniform block or storage buffer -> its symbol
    util.IntMap mutated;    // symbols of uniform blocks assigned to (found while building)
    util.IntMap noAlias;    // symbols that keep the copy (the second build)
    util.StrMap specs;      // "fi:binds" -> its specialized shader function
}

// hasAttr reports whether fd carries @name.
fn hasAttr(view checker.Checker c, int fd, view str name) : bool {
    var i = 0;
    while i < c.tr.count2(fd) {
        if c.tr.s[c.tr.kid2(fd, i)] == name { return true; }
        i += 1;
    }
    false
}

// stageOf reads a function's stage attribute: the stage (-1 for none);
// workgroup sizes in wg, the attribute node in attr.
fn stageOf(view checker.Checker c, int fd, ref List<int> wg, ref int attr) : int {
    var i = 0;
    while i < c.tr.count2(fd) {
        let a = c.tr.kid2(fd, i);
        let n = c.tr.s[a];
        if n == "vertex" || n == "fragment" || n == "compute" {
            attr = a;
            wg = List<int>();
            if n == "vertex" {
                ref wg.push(0);
                ref wg.push(0);
                ref wg.push(0);
                return sir.VERTEX;
            }
            if n == "fragment" {
                ref wg.push(0);
                ref wg.push(0);
                ref wg.push(0);
                return sir.FRAGMENT;
            }
            ref wg.push(1);
            ref wg.push(1);
            ref wg.push(1);
            ref wg.push(0);     // a required subgroup size (subgroupSize: n), 0 for any
            var j = 0;
            var pos = 0;
            while j < c.tr.count(a) {
                let x = c.tr.kid(a, j);
                if c.tr.kind[x] == ast.N_FIELDINIT {
                    let v = c.tr.a[x];
                    let n = if v >= 0 && c.tr.kind[v] == ast.N_INT { c.tr.a[v] } else { -1 };
                    wg[3] = if c.tr.s[x] == "subgroupSize" { n } else { -2 };
                } else if pos < 3 {
                    wg[pos] = if c.tr.kind[x] == ast.N_INT { c.tr.a[x] } else { 0 };
                    pos += 1;
                }
                j += 1;
            }
            return sir.COMPUTE;
        }
        i += 1;
    }
    -1
}

// checkShaders checks and compiles every shader stage of the program.
fn checkShaders(ref checker.Checker c) {
    let n = c.fiDecl.len();
    // stable sort by line: line and index in one key (Go's sort.SliceStable)
    var keys = List<int>.withCapacity(n);
    var i = 0;
    while i < n {
        ref keys.push(c.lineOf(c.fiPos[i]) * 4294967296 + i);
        i += 1;
    }
    ref keys.sort();
    var insts = List<int>.withCapacity(n);
    for k in keys { ref insts.push(k % 4294967296); }
    for fi in insts {
        var wg = List<int>();
        var a = -1;
        let st = stageOf(c, c.fiDecl[fi], ref wg, ref a);
        if st < 0 { continue; }
        if c.shaders.get(fi) >= 0 { continue; }
        let o = compileShader(ref c, fi, st, wg, a);
        ref c.shaders.put(fi, o + 1);
        if o >= 0 && c.shBinModes != 0 {
            let err = shaderbin.precompile(ref c.shOuts[o], c.shBinModes, ref c.shBinIDs);
            if err != "" {
                ref c.warnf(c.fiDecl[fi], "shader {c.shOuts[o].m.name}: no precompiled binary ({err}); it is compiled from source when loaded");
            }
        }
    }
}

// SHADER_COOPS is how many cooperative matrix shapes a stage may
// multiply: ShaderCode.coops (std/core/shader.bi) holds four, and
// std/gfx/shaderpack.bi refuses a package that lists more.
const SHADER_COOPS = 4;

// checkPackageLimits refuses, for bic shader, a stage (entry's alone
// when entry is set) that a shader package can't hold, with the error
// core.shader gives for it (compiler/lcall.bi shLimit). The coops are
// already the distinct shapes (mshader/spirv.bi addCoop).
fn checkPackageLimits(ref checker.Checker c, view str entry) {
    var fi = 0;
    while fi < c.fiDecl.len() {
        let oi = c.shaders.get(fi);
        if oi > 0 {
            let o = c.shOuts[oi - 1];
            let n = o.coops.len() / 6;
            if (entry == "" || o.m.name == entry) && n > SHADER_COOPS {
                ref c.errf(c.fiDecl[fi], "shader {o.m.name} has {n} coops; ShaderCode holds {SHADER_COOPS}");
            }
        }
        fi += 1;
    }
}

// compileShader returns the index of the stage's output in c.shOuts, or
// -1 when it has errors.
fn compileShader(ref checker.Checker c, int fi, int st, view List<int> wg, int a) : int {
    let fd = c.fiDecl[fi];
    let name = c.tr.s[fd];
    var b = newB(st, name, wg, fi, util.IntMap.new());
    let errs = c.errors;
    let f = c.tr.f[fd];
    let sn = sir.stageName(st);
    if c.fnImpl.get(fd) >= 0 || c.hasSelf(fd) {
        ref c.errf(fd, "@{sn}: a shader stage must be a free function, not a method");
    } else if c.fiGeneric[fi] {
        ref c.errf(fd, "@{sn}: a shader stage can't be generic");
    } else if (f & ast.FN_ASYNC) != 0 || (f & ast.FN_EXTERNC) != 0 || (f & ast.FN_EXPORTC) != 0 {
        ref c.errf(fd, "@{sn}: a shader stage can't be async, extern or export");
    } else if (f & ast.FN_UNSAFE) != 0 {
        ref c.errf(fd, "@{sn}: a shader stage can't be unsafe");
    }
    if st == sir.COMPUTE {
        for k in 0..3 {
            let n = wg[k];
            if n < 1 || n > 1024 {
                ref c.errf(a, "@compute: workgroup sizes are 1 to 1024, got {wg[0]}, {wg[1]}, {wg[2]}");
                break;
            }
        }
        if wg[0] * wg[1] * wg[2] > 1024 {
            ref c.errf(a, "@compute: a workgroup has at most 1024 invocations, got {wg[0] * wg[1] * wg[2]}");
        }
        let sg = wg[3];
        if sg == -2 {
            ref c.errf(a, "@compute takes the workgroup size and subgroupSize: n (@compute(64, subgroupSize: 32))");
        } else if sg != 0 && (sg < 4 || sg > 128 || (sg & (sg - 1)) != 0) {
            ref c.errf(a, "@compute: subgroupSize is a power of two from 4 to 128 (32 and 64 on AMD, 32 on NVIDIA), got {sg}");
        }
    }
    if c.errors > errs { return -1; }
    entryFunc(ref c, ref b, fi);
    if c.errors > errs { return -1; }
    if b.mutated.count > 0 {
        // a uniform block it assigns to: build again with those copied, as Bismuth's by-value parameters say
        b = newB(st, name, wg, fi, b.mutated);
        entryFunc(ref c, ref b, fi);
        if c.errors > errs { return -1; }
    }
    slayout.assignBindings(c.sh, ref b.m);
    var err = "";
    var info = spirv.SpvInfo { features: 0, coops: List<int>() };
    let spv = spirv.emitSPIRVWith(ref c.sh, b.m, false, ref info, ref err);
    var plain = List<u8>();
    if err == "" && (info.features & spirv.FEAT_INT_DOT) != 0 {
        var info2 = spirv.SpvInfo { features: 0, coops: List<int>() };
        plain = spirv.emitSPIRVWith(ref c.sh, b.m, true, ref info2, ref err);
    }
    var msl = "";
    var hlsl = "";
    if err == "" {
        // a backend that lacks what the stage needs gets a stub saying so
        let mslWhy = stext.unsupported(info.features, b.m.wgBytes, false);
        msl = mslWhy != "" ? stext.stub(b.m, false, mslWhy) : stext.emitMSL(ref c.sh, b.m, ref err);
        let hlslWhy = stext.unsupported(info.features, b.m.wgBytes, true);
        if err == "" { hlsl = hlslWhy != "" ? stext.stub(b.m, true, hlslWhy) : stext.emitHLSL(ref c.sh, b.m, ref err); }
    }
    // WGSL lacks some of what Vulkan, Metal and Direct3D have: a stage
    // using it gets a stub, which fails only when a WebGPU program loads it
    var wgsl = "";
    if err == "" {
        let wgslWhy = swgsl.unsupported(info.features);
        if wgslWhy != "" {
            wgsl = swgsl.stub(b.m, wgslWhy);
        } else {
            var werr = "";
            wgsl = swgsl.emitWGSL(ref c.sh, b.m, ref werr);
            if werr != "" { wgsl = swgsl.stub(b.m, werr); }
        }
    }
    if err != "" {
        ref c.errf(fd, "shader {name}: {err}");
        return -1;
    }
    var o = sir.Out {
        m: b.m, spirv: spv, spirvPlain: plain, features: info.features, coops: info.coops, msl: msl, hlsl: hlsl, wgsl: wgsl, dxbc: List<u8>(), metallib: List<u8>(), bufStride: List<int>(),
        bufInstance: List<bool>(), attrLocation: List<int>(), attrBuffer: List<int>(), attrOffset: List<int>(), attrFormat: List<int>(),
    };
    if st == sir.VERTEX {
        let vl = slayout.vertexLayout(c.sh, b.m);
        o.bufStride = vl.bufStride;
        o.bufInstance = vl.bufInstance;
        o.attrLocation = vl.attrLocation;
        o.attrBuffer = vl.attrBuffer;
        o.attrOffset = vl.attrOffset;
        o.attrFormat = vl.attrFormat;
    }
    let idx = c.shOuts.len();
    ref c.shOuts.push(o);
    idx
}

fn newB(int st, str name, view List<int> wg, int fi, util.IntMap noAlias) : B {
    var m = sir.newModule(st, name, wg[0], wg[1], wg[2]);
    if wg.len() > 3 && wg[3] > 0 { m.subgroupSize = wg[3]; }
    B {
        m: m, entry: fi, funcs: util.IntMap.new(), building: util.IntMap.new(),
        structs: util.IntMap.new(), vars: util.IntMap.new(), nvar: 0, curFn: -1, fi: -1, out: List<int>(), quiet: 0, why: "",
        bad: false, lines: util.StrMap.new(), stageVar: util.IntMap.new(), mutated: util.IntMap.new(), noAlias: noAlias,
        specs: util.StrMap.new(),
    }
}

fn errf(ref checker.Checker c, ref B b, int p, str msg) {
    b.bad = true;
    if b.quiet > 0 {
        if b.why == "" { b.why = msg; }
        return;
    }
    // one error per line: a bad type shows up in a declaration and its value
    let key = "{c.fileOf(p)}:{c.lineOf(p)}";
    if b.lines.get(key) >= 0 { return; }
    ref b.lines.put(key, 1);
    ref c.errf(p, "shader {c.tr.s[c.fiDecl[b.entry]]}: {msg}");
}

fn emit(ref B b, int s) { ref b.out.push(s); }

fn newVar(ref checker.Checker c, ref B b, str name, int t) : int {
    b.nvar += 1;
    ref c.sh.newVar(name, t, b.nvar)
}

fn symVar(ref checker.Checker c, ref B b, int s, int p) : int {
    let have = b.vars.get(s);
    if have >= 0 { return have; }
    let t = typ(ref c, ref b, c.syType[s], p);
    let v = newVar(ref c, ref b, c.syName[s], t);
    ref b.vars.put(s, v);
    v
}

// displayName is FuncInst.DisplayName.
fn displayName(view checker.Checker c, int fi) : str {
    var n = c.tr.s[c.fiDecl[fi]];
    if c.fiSelf[fi] >= 0 { n = "{c.typeStr(c.fiSelf[fi])}.{n}"; }
    let ta = c.fiTypeArgs[fi];
    if ta.len() > 0 {
        var sb = StrBuf.new();
        var i = 0;
        for t in ta {
            if i > 0 { ref sb.write(", "); }
            ref sb.write(c.typeStr(t));
            i += 1;
        }
        n = "{n}<{sb.str()}>";
    }
    n
}

// ---------------------------------------------------------------- types

// uniformSlot is the slot a @uniform attribute a gives its block:
// @uniform(slot: n), 0 to 15, or else auto (its place among the stage's
// uniform blocks).
fn uniformSlot(ref checker.Checker c, ref B b, int a, int auto) : int {
    var slot = auto;
    var j = 0;
    while j < c.tr.count(a) {
        let o = c.tr.kid(a, j);
        j += 1;
        let v = c.tr.a[o];
        if c.tr.kind[o] == ast.N_FIELDINIT && c.tr.s[o] == "slot" && v >= 0 && c.tr.kind[v] == ast.N_INT {
            slot = c.tr.a[v];
            if slot < 0 || slot > 15 { errf(ref c, ref b, o, "@uniform(slot: {slot}): slots are 0 to 15"); }
            continue;
        }
        errf(ref c, ref b, o, "@uniform takes slot: n, a uniform block's slot (setUniforms(n, ...))");
    }
    slot
}

// coreStruct returns the name of t's declaration when t is a struct of
// the prelude, "" otherwise ("?" for a prelude struct with no name).
fn coreStruct(view checker.Checker c, int t) : str {
    if t < 0 || c.ty.kind[t] != types.T_STRUCT { return ""; }
    let si = c.ty.info[t];
    let d = c.ty.sDecl[si];
    let m = c.ty.sMod[si];
    if d < 0 || m < 0 || !c.mPrelude[m] { return ""; }
    c.tr.s[d]
}

fn isCore(view checker.Checker c, int t, view str names) : bool {
    let n = coreStruct(c, t);
    n != "" && " {names} ".contains(" {n} ")
}

const MATH = "vec2 vec3 vec4 ivec2 ivec3 mat4 Texture2D DepthTexture2D TextureCube Texture2DArray StorageImage2D Sampler SamplerCmp Rgba8 f16 CoopMatA CoopMatB CoopMatAcc";
const RESOURCES = "Texture2D DepthTexture2D TextureCube Texture2DArray StorageImage2D Sampler SamplerCmp";

fn typ(ref checker.Checker c, ref B b, int t, int p) : int {
    let k = c.ty.kind[t];
    if k == types.T_PRIM {
        if t == types.K_VOID || t == types.K_NEVER { return sir.TVOID; }
        if t == types.K_BOOL { return sir.TBOOL; }
        if t == types.K_I32 || t == types.K_I64 || t == types.K_UINT { return sir.TINT; }
        if t == types.K_U32 || t == types.K_U64 { return sir.TUINT; }
        if t == types.K_F32 || t == types.K_UFLOAT { return sir.TFLOAT; }
        if t == types.K_I8 { return sir.TI8; }
        if t == types.K_U8 { return sir.TU8; }
        if t == types.K_I16 { return sir.TI16; }
        if t == types.K_U16 { return sir.TU16; }
        if t == types.K_F64 {
            errf(ref c, ref b, p, "f64 is not available on the GPU (Metal has no doubles); use f32");
        } else if t == types.K_CHAR {
            errf(ref c, ref b, p, "char is not available in shader code");
        } else if t == types.K_STR {
            errf(ref c, ref b, p, "strings are not available in shader code");
        } else {
            errf(ref c, ref b, p, "{c.typeStr(t)} is not available in shader code");
        }
        return sir.TINT;
    }
    if k == types.T_STRUCT {
        let cn = coreStruct(c, t);
        if cn == "vec2" || cn == "vec3" || cn == "vec4" { return ref c.sh.vec(sir.FLOAT, int(cn.byteAt(3)) - 48); }
        if cn == "ivec2" || cn == "ivec3" { return ref c.sh.vec(sir.INT, int(cn.byteAt(4)) - 48); }
        if cn == "mat4" { return sir.TMAT4; }
        if cn == "Texture2D" { return sir.TTEXTURE; }
        if cn == "DepthTexture2D" { return sir.TDEPTHTEX; }
        if cn == "TextureCube" { return sir.TTEXCUBE; }
        if cn == "Texture2DArray" { return sir.TTEXARRAY; }
        if cn == "Sampler" { return sir.TSAMPLER; }
        if cn == "SamplerCmp" { return sir.TSAMPLERCMP; }
        if cn == "Rgba8" { return ref c.sh.vec(sir.FLOAT, 4); }
        if cn == "f16" { return sir.THALF; }
        if cn == "CoopMatA" || cn == "CoopMatB" || cn == "CoopMatAcc" { return coopType(ref c, ref b, t, p); }
        if cn == "StorageImage2D" { return storageImageType(ref c, ref b, t, p); }
        if ccall.sliceElem(c, t) >= 0 {
            errf(ref c, ref b, p, "a Slice<T> is a storage buffer: a helper takes the stage's own Slice parameter (pass it as it is), nothing else");
            return sir.TINT;
        }
        return structType(ref c, ref b, t, p);
    }
    if k == types.T_ARRAY {
        let et = c.ty.elem[t];
        let el = typ(ref c, ref b, et, p);
        let sz = ref c.sizeOf(et);
        if c.sh.isResource(el) { errf(ref c, ref b, p, "arrays of {c.typeStr(et)} are not supported in shader code"); }
        return ref c.sh.arr(el, c.ty.n[t], sz);
    }
    if k == types.T_ENUM {
        ref c.resolveEnum(t);
        if c.ty.eIsResult[c.ty.info[t]] {
            errf(ref c, ref b, p, "results (T ! E) are not available in shader code");
        } else if c.ty.hasPayload(t) {
            errf(ref c, ref b, p, "enums with data ({c.typeStr(t)}) are not available in shader code; plain enums are");
        }
        return sir.TINT;
    }
    if k == types.T_DISTINCT { return typ(ref c, ref b, c.ty.elem[t], p); }
    if k == types.T_RANGED {
        errf(ref c, ref b, p, "ranged types ({c.typeStr(t)}) are not checked on the GPU; use {c.typeStr(c.ty.elem[t])}");
        return typ(ref c, ref b, c.ty.elem[t], p);
    }
    if k == types.T_NULLABLE {
        errf(ref c, ref b, p, "nullable types ({c.typeStr(t)}) are not available in shader code");
    } else if k == types.T_PTR {
        errf(ref c, ref b, p, "pointers are not available in shader code");
    } else if k == types.T_FUNC || k == types.T_CFN {
        errf(ref c, ref b, p, "function values and closures are not available in shader code");
    } else if k == types.T_TUPLE {
        errf(ref c, ref b, p, "tuples are not available in shader code; use a struct");
    } else if k == types.T_BUILTIN {
        errf(ref c, ref b, p, "{c.typeStr(t)} lives on the heap, which shader code can't use");
    } else {
        errf(ref c, ref b, p, "{c.typeStr(t)} is not available in shader code");
    }
    sir.TINT
}

// coopType is the shader type of a CoopMatA<E, S>, CoopMatB<E, S> or
// CoopMatAcc<E, S>: S is [rows][columns]E, E a number type of 8, 16 or 32 bits.
fn coopType(ref checker.Checker c, ref B b, int t, int p) : int {
    let cn = coreStruct(c, t);
    let use = if cn == "CoopMatA" { sir.USE_A } else if cn == "CoopMatB" { sir.USE_B } else { sir.USE_ACC };
    if c.ty.ll[t] != 2 {
        errf(ref c, ref b, p, "{cn}<E, S> takes the element type and the shape as [rows][columns]E");
        return sir.TINT;
    }
    let et = c.ty.listAt(t, 0);
    let st = c.ty.listAt(t, 1);
    var rows = 0;
    var cols = 0;
    if c.ty.kind[st] == types.T_ARRAY && c.ty.kind[c.ty.elem[st]] == types.T_ARRAY && c.ty.elem[c.ty.elem[st]] == et {
        rows = c.ty.n[st];
        cols = c.ty.n[c.ty.elem[st]];
    } else {
        errf(ref c, ref b, p, "{c.typeStr(t)}: the shape is [rows][columns] of the element type, as in {cn}<f16, [16][16]f16>");
        return sir.TINT;
    }
    let e = typ(ref c, ref b, et, p);
    if c.sh.tKind[e] != sir.TK_SCALAR || e == sir.TBOOL {
        errf(ref c, ref b, p, "{c.typeStr(t)}: a cooperative matrix holds numbers (f16, f32, i8, u8, i16, u16, i32, u32)");
        return sir.TINT;
    }
    ref c.sh.coop(e, rows, cols, use)
}

// storageImageType is the shader type of a StorageImage2D<T>: texels of
// vec4 (Rgba8, Rgba16F and Rgba32F images), f32 (R32F) or u32 (R32U),
// the formats every API stores to.
fn storageImageType(ref checker.Checker c, ref B b, int t, int p) : int {
    let et = c.ty.ll[t] == 1 ? c.ty.listAt(t, 0) : -1;
    if et == types.K_U32 { return ref c.sh.image(sir.UINT, 1); }
    if et == types.K_F32 { return ref c.sh.image(sir.FLOAT, 1); }
    if et >= 0 && coreStruct(c, et) == "vec4" { return ref c.sh.image(sir.FLOAT, 4); }
    errf(ref c, ref b, p, "{c.typeStr(t)}: a storage image's texels are vec4 (Rgba8, Rgba16F or Rgba32F images), f32 (R32F) or u32 (R32U)");
    ref c.sh.image(sir.FLOAT, 4)
}

fn structType(ref checker.Checker c, ref B b, int st, int p) : int {
    let have = b.structs.get(st);
    if have >= 0 { return have; }
    ref c.resolveStruct(st);
    let si = c.ty.info[st];
    let d = c.ty.sDecl[si];
    let m = c.ty.sMod[si];
    if d >= 0 && m >= 0 && c.mIsStd[m] {
        let n = c.tr.s[d];
        if n == "List" || n == "Map" || n == "Set" || n == "StrBuf" || n == "Arena" || n == "Shared" || n == "Weak" {
            errf(ref c, ref b, p, "{c.typeStr(st)} lives on the heap, which shader code can't use");
            return sir.TINT;
        }
    }
    let s = ref c.sh.newStruct(c.typeStr(st), c.ty.sSize[si], c.ty.sAlign[si]);
    ref b.structs.put(st, s);
    let fs = c.ty.sFields[si];
    for f in fs {
        let fty = c.ty.fType[f];
        let ft = typ(ref c, ref b, fty, c.ty.fPos[f]);
        if c.sh.isResource(ft) {
            errf(ref c, ref b, p, "{c.typeStr(st)} can't hold a {c.typeStr(fty)}: textures, samplers and buffers are only parameters");
        }
        var format = slayout.formatOf(c.sh, ft);
        if coreStruct(c, fty) == "Rgba8" { format = sir.F_UNORM8X4; }
        let sf = ref c.sh.addField(s, c.ty.fName[f], ft, c.ty.fOffset[f], format);
        let fd = c.ty.fAttrs[f];
        if fd >= 0 {
            var i = 0;
            while i < c.tr.count2(fd) {
                let a = c.tr.kid2(fd, i);
                let an = c.tr.s[a];
                if an == "position" {
                    c.sh.fdPosition[sf] = true;
                } else if an == "depth" {
                    c.sh.fdDepth[sf] = true;
                } else if an == "flat" {
                    c.sh.fdFlat[sf] = true;
                } else if an != "align" && an != "pad" {
                    ref c.errf(a, "unknown field attribute @{an} (shader fields take @position, @depth and @flat)");
                }
                i += 1;
            }
        }
    }
    s
}

// ---------------------------------------------------------------- entry

fn attrNamed(view checker.Checker c, int n, view str names) : int {
    var i = 0;
    while i < c.tr.count2(n) {
        let a = c.tr.kid2(n, i);
        if " {names} ".contains(" {c.tr.s[a]} ") { return a; }
        i += 1;
    }
    -1
}

const BUILTIN_ATTRS = "vertexIndex instanceIndex frontFacing globalId localId groupId localIndex";

fn builtinAttr(view str n) : int {
    match n {
        "vertexIndex" => sir.BV_VERTEXINDEX,
        "instanceIndex" => sir.BV_INSTANCEINDEX,
        "frontFacing" => sir.BV_FRONTFACING,
        "globalId" => sir.BV_GLOBALID,
        "localId" => sir.BV_LOCALID,
        "groupId" => sir.BV_GROUPID,
        "localIndex" => sir.BV_LOCALINDEX,
        _ => -1,
    }
}

fn builtinStage(int bv) : int {
    if bv == sir.BV_VERTEXINDEX || bv == sir.BV_INSTANCEINDEX { return sir.VERTEX; }
    if bv == sir.BV_FRONTFACING { return sir.FRAGMENT; }
    sir.COMPUTE
}

fn entryFunc(ref checker.Checker c, ref B b, int fi) {
    let fd = c.fiDecl[fi];
    let st = b.m.stage;
    let main = ref c.sh.newFunc(c.tr.s[fd]);
    c.sh.fnPrecise[main] = hasAttr(c, fd, "precise");
    b.m.main = main;
    var varyings = false;
    var nUniforms = 0;
    var uniformSlots = List<int>();     // the slots taken so far, and by which parameter
    var uniformPrms = List<int>();
    var i = 0;
    while i < c.tr.count(fd) {
        let prm = c.tr.kid(fd, i);
        let sym = c.fiParams[fi][i];
        let t = c.syType[sym];
        let pname = c.tr.s[prm];
        var kind = -1;
        var inst = false;
        var bv = 0;
        var slot = 0;
        var j = 0;
        while j < c.tr.count2(prm) {
            let a = c.tr.kid2(prm, j);
            let an = c.tr.s[a];
            if an != "uniform" && an != "instance" && an != "workgroup" && builtinAttr(an) < 0 {
                ref c.errf(a, "unknown parameter attribute @{an} (shader parameters take @uniform, @instance, @workgroup(n), @vertexIndex, @instanceIndex, @frontFacing, @globalId, @localId, @groupId, @localIndex)");
            }
            j += 1;
        }
        if c.tr.b[prm] == ast.M_REF { errf(ref c, ref b, prm, "parameter {pname}: shader stage parameters can't be ref"); }
        let ba = attrNamed(c, prm, BUILTIN_ATTRS);
        if ba >= 0 {
            let an = c.tr.s[ba];
            bv = builtinAttr(an);
            kind = sir.P_BUILTIN;
            if builtinStage(bv) != st {
                errf(ref c, ref b, prm, "@{an} is a {sir.stageName(builtinStage(bv))} stage input, not a {sir.stageName(st)} one");
            }
            let want = sir.builtinVarType(ref c.sh, bv);
            let got = typ(ref c, ref b, t, prm);
            if got != want {
                let i3 = ref c.sh.vec(sir.INT, 3);
                let wn = if want == sir.TINT { "i32" } else if want == sir.TBOOL { "bool" } else if want == i3 { "ivec3" } else { "" };
                errf(ref c, ref b, prm, "@{an} needs type {wn}, not {c.typeStr(t)}");
            }
        } else if attrNamed(c, prm, "workgroup") >= 0 {
            kind = sir.P_WORKGROUP;
            workgroupParam(ref c, ref b, prm, sym, t);
        } else if attrNamed(c, prm, "uniform") >= 0 {
            kind = sir.P_UNIFORM;
            // its slot: @uniform(slot: n), else its place among the stage's uniform blocks
            slot = uniformSlot(ref c, ref b, attrNamed(c, prm, "uniform"), nUniforms);
            nUniforms += 1;
            for k in 0..uniformSlots.len() {
                if uniformSlots[k] == slot {
                    errf(ref c, ref b, prm, "@uniform {pname}: slot {slot} is {c.tr.s[uniformPrms[k]]}'s too; give each uniform block its own slot (@uniform(slot: n))");
                }
            }
            ref uniformSlots.push(slot);
            ref uniformPrms.push(prm);
            if c.ty.kind[t] != types.T_STRUCT || ccall.sliceElem(c, t) >= 0 {
                errf(ref c, ref b, prm, "@uniform {pname}: a uniform block is a struct, not {c.typeStr(t)}");
            } else if isCore(c, t, MATH) {
                errf(ref c, ref b, prm, "@uniform {pname}: a uniform block is a struct of your own, not {c.typeStr(t)}");
            } else {
                let ss = typ(ref c, ref b, t, prm);
                if c.sh.tKind[ss] == sir.TK_STRUCT { checkBlock(ref c, ref b, ss, true, prm); }
            }
        } else if ccall.sliceElem(c, t) >= 0 {
            kind = sir.P_STORAGE;
            let et = ccall.sliceElem(c, t);
            let el = typ(ref c, ref b, et, prm);
            let sz = ref c.sizeOf(et);
            // a Slice<T> (or any view) is read-only; a MutSlice<T> read-write
            let bt = ref c.sh.newBuffer(el, sz, c.tr.b[prm] == ast.M_VIEW || ccall.readSliceElem(c, t) >= 0);
            let ek = c.sh.tKind[el];
            if ek == sir.TK_STRUCT {
                checkBlock(ref c, ref b, el, false, prm);
            } else if ek == sir.TK_SCALAR {
                if c.sh.tSc[el] == sir.BOOL { errf(ref c, ref b, prm, "storage buffer {pname}: bool has no fixed size on the GPU; use u32"); }
            } else if ek == sir.TK_VECTOR {
                if c.sh.tN[el] == 3 || c.sh.tSc[el] == sir.BOOL {
                    errf(ref c, ref b, prm, "storage buffer {pname}: the GPU strides {c.typeStr(et)} elements to 16 bytes, the CPU to {sz}; use vec4 or a struct padded to 16 bytes");
                }
            } else {
                errf(ref c, ref b, prm, "storage buffer {pname}: elements are scalars, vectors or structs of them, not {c.typeStr(et)}");
            }
            let v = newVar(ref c, ref b, pname, bt);
            ref b.vars.put(sym, v);
        } else {
            let pt = typ(ref c, ref b, t, prm);
            let pk = c.sh.tKind[pt];
            if pk == sir.TK_TEXTURE {
                kind = sir.P_TEXTURE;
            } else if pk == sir.TK_IMAGE {
                kind = sir.P_IMAGE;
                if st != sir.COMPUTE {
                    errf(ref c, ref b, prm, "parameter {pname}: a StorageImage2D is written by compute stages; a {sir.stageName(st)} stage reads images as textures (Texture2D)");
                }
            } else if pk == sir.TK_SAMPLER {
                kind = sir.P_SAMPLER;
            } else if pk == sir.TK_STRUCT {
                if st == sir.VERTEX {
                    kind = sir.P_VERTEX;
                    inst = attrNamed(c, prm, "instance") >= 0;
                    slot = b.m.paramsOf(sir.P_VERTEX).len();
                    checkVertexStruct(ref c, ref b, t, prm);
                } else if st == sir.FRAGMENT {
                    if varyings {
                        errf(ref c, ref b, prm, "a fragment stage takes one varyings struct (the vertex stage's result); {pname} is a second one: mark uniforms @uniform");
                    }
                    varyings = true;
                    kind = sir.P_VARYINGS;
                    checkVaryings(ref c, ref b, t, prm, false);
                } else {
                    errf(ref c, ref b, prm, "parameter {pname}: compute stages take builtins (@globalId, ...), @uniform blocks, textures, storage images (StorageImage2D<T>), samplers and storage buffers (Slice<T>, MutSlice<T>)");
                }
            } else {
                errf(ref c, ref b, prm, "parameter {pname} needs an attribute: @uniform for uniform blocks, or a builtin (@vertexIndex, @globalId, ...)");
            }
        }
        if kind < 0 { kind = sir.P_VERTEX; }
        if kind != sir.P_UNIFORM && kind != sir.P_VERTEX && kind != sir.P_VARYINGS && attrNamed(c, prm, "instance") >= 0 {
            errf(ref c, ref b, prm, "@instance marks a vertex struct parameter");
        }
        let v = symVar(ref c, ref b, sym, prm);
        ref c.sh.fnParams[main].push(v);
        let pi = ref b.m.addParam(kind, v);
        if (kind == sir.P_UNIFORM || kind == sir.P_STORAGE || kind == sir.P_WORKGROUP) && b.noAlias.get(sym) < 0 {
            ref b.stageVar.put(v, sym);
            b.m.pAlias[pi] = kind == sir.P_UNIFORM;
        }
        b.m.pInstance[pi] = inst;
        b.m.pBuiltin[pi] = bv;
        b.m.pSlot[pi] = slot;
        i += 1;
    }
    // result
    let ret = c.fiRet[fi];
    let rt = typ(ref c, ref b, ret, fd);
    if st == sir.VERTEX {
        if c.ty.kind[ret] != types.T_STRUCT {
            errf(ref c, ref b, fd, "a @vertex function returns a struct with a @position vec4 field (and the varyings for the fragment stage)");
        } else {
            checkVaryings(ref c, ref b, ret, fd, true);
        }
    } else if st == sir.FRAGMENT {
        let rk = c.sh.tKind[rt];
        let v4 = ref c.sh.vec(sir.FLOAT, 4);
        if rk == sir.TK_VECTOR {
            if rt != v4 { errf(ref c, ref b, fd, "a @fragment function returns a vec4 color, or a struct of vec4 colors"); }
        } else if rk == sir.TK_STRUCT {
            let fs = c.sh.tFields[rt];
            for f in fs {
                if c.sh.fdDepth[f] {
                    if c.sh.fdType[f] != sir.TFLOAT { errf(ref c, ref b, fd, "@depth field {c.sh.fdName[f]} must be f32"); }
                    continue;
                }
                if c.sh.fdType[f] != v4 || c.sh.fdPosition[f] {
                    errf(ref c, ref b, fd, "fragment output field {c.sh.fdName[f]} must be a vec4 color (or a @depth f32)");
                }
            }
        } else {
            errf(ref c, ref b, fd, "a @fragment function returns a vec4 color, or a struct of vec4 colors");
        }
    } else {
        if rt != sir.TVOID { errf(ref c, ref b, fd, "a @compute function returns nothing; write results to a storage buffer (MutSlice<T>)"); }
    }
    b.m.out = rt;
    c.sh.fnRet[main] = rt;
    funcBody(ref c, ref b, fi, main);
}

// workgroupParam declares a @workgroup(n) MutSlice<T> parameter: n
// elements of T that the invocations of a workgroup share (GLSL's shared,
// HLSL's groupshared, MSL's threadgroup). It has no binding: the GPU
// makes one for each workgroup, and on the CPU the caller passes a slice
// of at least n elements to every invocation.
fn workgroupParam(ref checker.Checker c, ref B b, int prm, int sym, int t) {
    let pname = c.tr.s[prm];
    let a = attrNamed(c, prm, "workgroup");
    var n = -1;
    if c.tr.count(a) == 1 {
        let x = c.tr.kid(a, 0);
        if c.tr.kind[x] == ast.N_INT { n = c.tr.a[x]; }
    }
    if b.m.stage != sir.COMPUTE {
        errf(ref c, ref b, prm, "@workgroup {pname}: workgroup memory belongs to compute stages");
        return;
    }
    if n < 1 {
        errf(ref c, ref b, prm, "@workgroup {pname}: give the element count, @workgroup(256) MutSlice<f32> {pname}");
        return;
    }
    let et = ccall.sliceElem(c, t);
    if et < 0 || ccall.readSliceElem(c, t) >= 0 || c.tr.b[prm] == ast.M_VIEW {
        errf(ref c, ref b, prm, "@workgroup {pname}: workgroup memory is a MutSlice<T> (@workgroup({n}) MutSlice<f32> {pname}), not {c.typeStr(t)}");
        return;
    }
    let el = typ(ref c, ref b, et, prm);
    let ek = c.sh.tKind[el];
    if (ek == sir.TK_SCALAR || ek == sir.TK_VECTOR) && c.sh.tSc[el] == sir.BOOL {
        errf(ref c, ref b, prm, "@workgroup {pname}: bool has no fixed size on the GPU; use u32");
    } else if ek != sir.TK_SCALAR && ek != sir.TK_VECTOR && ek != sir.TK_STRUCT && ek != sir.TK_MATRIX {
        errf(ref c, ref b, prm, "@workgroup {pname}: elements are numbers, vectors, mat4 or structs of them, not {c.typeStr(et)}");
    }
    let sz = ref c.sizeOf(et);
    b.m.wgBytes += n * sz;
    if b.m.wgBytes > 65536 {
        errf(ref c, ref b, prm, "@workgroup {pname}: the stage's workgroup memory is {b.m.wgBytes} bytes; GPUs give a workgroup at most 64 KB (32 KB on Direct3D and Metal, and each device says its own: gfx's computeFeatures().maxWorkgroupBytes)");
    }
    let bt = ref c.sh.wgBuffer(el, sz, n);
    let v = newVar(ref c, ref b, pname, bt);
    ref b.vars.put(sym, v);
}

fn checkBlock(ref checker.Checker c, ref B b, int s, bool uniform, int p) {
    let fs = c.sh.tFields[s];
    for f in fs {
        if c.sh.fdFormat[f] == sir.F_UNORM8X4 {
            errf(ref c, ref b, p, "{c.sh.tName[s]}.{c.sh.fdName[f]}: Rgba8 is a vertex attribute format; use vec4 or u32 here");
            return;
        }
    }
    let err = slayout.checkBlockLayout(c.sh, s, uniform);
    if err != "" {
        let what = if uniform { "uniform block" } else { "storage buffer element" };
        errf(ref c, ref b, p, "{what} {c.sh.tName[s]}: {err}");
    }
}

fn checkVertexStruct(ref checker.Checker c, ref B b, int st, int p) {
    let s = typ(ref c, ref b, st, p);
    if c.sh.tKind[s] != sir.TK_STRUCT { return; }
    let fs = c.sh.tFields[s];
    for f in fs {
        if c.sh.fdFormat[f] == sir.F_NONE || c.sh.fdPosition[f] || c.sh.fdDepth[f] {
            errf(ref c, ref b, p, "vertex struct {c.sh.tName[s]}: field {c.sh.fdName[f]} ({c.sh.typeStr(c.sh.fdType[f])}) is not a vertex attribute; use f32, vec2-4, i32, u32, ivec2-3 or Rgba8");
        }
    }
}

fn checkVaryings(ref checker.Checker c, ref B b, int st, int p, bool out) {
    let s = typ(ref c, ref b, st, p);
    if c.sh.tKind[s] != sir.TK_STRUCT { return; }
    var pos = 0;
    let fs = c.sh.tFields[s];
    let v4 = ref c.sh.vec(sir.FLOAT, 4);
    for f in fs {
        let fn_ = "{c.sh.tName[s]}.{c.sh.fdName[f]}";
        if c.sh.fdPosition[f] {
            pos += 1;
            if c.sh.fdType[f] != v4 { errf(ref c, ref b, p, "{fn_}: @position must be a vec4"); }
        } else if c.sh.fdDepth[f] {
            errf(ref c, ref b, p, "{fn_}: @depth belongs to a fragment stage's output");
        } else if c.sh.fdFormat[f] == sir.F_UNORM8X4 {
            errf(ref c, ref b, p, "{fn_}: Rgba8 is a vertex attribute format; pass the color on as a vec4");
        } else if c.sh.fdFormat[f] == sir.F_NONE {
            errf(ref c, ref b, p, "{fn_}: {c.sh.typeStr(c.sh.fdType[f])} can't be passed between stages; use f32, vec2-4, i32, u32 or ivec2-3");
        }
    }
    if out && pos != 1 {
        errf(ref c, ref b, p, "the vertex stage's result {c.sh.tName[s]} needs exactly one @position vec4 field (the clip-space position)");
    }
}

// ---------------------------------------------------------------- functions

fn isVoidT(int t) : bool { t == types.K_VOID }
fn isNeverT(int t) : bool { t == types.K_NEVER }

fn funcBody(ref checker.Checker c, ref B b, int fi, int f) {
    let saveFn = b.curFn;
    let saveFi = b.fi;
    let saveOut = b.out;
    b.curFn = f;
    b.fi = fi;
    b.out = List<int>();
    ref b.building.put(fi, 1);
    var body = c.fiBody[fi];
    if body >= 0 && c.tr.kind[body] == ast.N_UNSAFE {
        errf(ref c, ref b, body, "unsafe code is not available in shader code");
        body = c.tr.a[body];
    }
    if body >= 0 && c.tr.kind[body] == ast.N_BLOCK {
        blockStmts(ref c, ref b, body);
        let tail = c.tr.a[body];
        if tail >= 0 {
            let tt = c.finalType(tail);
            if !isVoidT(tt) && !isNeverT(tt) {
                let x = expr(ref c, ref b, tail);
                emit(ref b, ref c.sh.ret(x));
            } else {
                exprStmt(ref c, ref b, tail);
            }
        }
    } else if body >= 0 {
        let x = expr(ref c, ref b, body);
        emit(ref b, ref c.sh.ret(x));
    }
    ref b.building.put(fi, 0);
    c.sh.fnBody[f] = b.out;
    b.curFn = saveFn;
    b.fi = saveFi;
    b.out = saveOut;
}

// helper returns the shader function for a call of fi, building it on
// first use (-1 when it can't be).
fn helper(ref checker.Checker c, ref B b, int fi, int p) : int {
    var none = List<int>();
    ref helperBound(ref c, ref b, fi, p, none)
}

// helperBound builds fi with the parameters binds names (binds[i] >= 0: the stage variable
// parameter i stands for, read in place; those parameters are left out of the function).
fn helperBound(ref checker.Checker c, ref B b, int fi, int p, view List<int> binds) : int {
    var key = "";
    for i in 0..binds.len() { if binds[i] >= 0 { key = "{key},{i}={binds[i]}"; } }
    let spec = key != "";
    if spec {
        key = "{fi}{key}";
        let had = b.specs.get(key);
        if had >= 0 { return had; }
    }
    let have = if spec { -1 } else { b.funcs.get(fi) };
    if have >= 0 { return have; }
    if b.building.get(fi) == 1 || fi == b.entry {
        errf(ref c, ref b, p, "{displayName(c, fi)} calls itself: recursion is not available in shader code");
        return -1;
    }
    let fd = c.fiDecl[fi];
    let fl = c.tr.f[fd];
    if (fl & ast.FN_EXTERNC) != 0 || c.fiBody[fi] < 0 {
        errf(ref c, ref b, p, "C function {c.tr.s[fd]} can't be called from shader code");
        return -1;
    }
    if (fl & ast.FN_ASYNC) != 0 {
        errf(ref c, ref b, p, "async functions are not available in shader code");
        return -1;
    }
    var wg = List<int>();
    var a = -1;
    if stageOf(c, fd, ref wg, ref a) >= 0 {
        errf(ref c, ref b, p, "{c.tr.s[fd]} is a shader stage; stages can't call each other (move the shared code into a plain function)");
        return -1;
    }
    let md = c.modOf(fd);
    let std = md >= 0 && c.mIsStd[md];
    if std { b.quiet += 1; }
    let saveBad = b.bad;
    let saveWhy = b.why;
    b.bad = false;
    b.why = "";
    let f = ref c.sh.newFunc(displayName(c, fi));
    c.sh.fnPrecise[f] = hasAttr(c, fd, "precise");
    // bound parameters name the stage's variable while this body is built
    var List<int> boundSyms = List<int>();
    var List<int> boundPrev = List<int>();
    var pos = 0;
    if c.hasSelf(fd) {
        if c.tr.c[fd] == ast.M_REF {
            errf(ref c, ref b, fd, "{displayName(c, fi)} takes ref self: mutating methods are not available in shader code yet");
        }
        let ss = c.fiSelfSym[fi];
        if pos < binds.len() && binds[pos] >= 0 {
            ref boundSyms.push(ss);
            ref boundPrev.push(b.vars.get(ss));
            ref b.vars.put(ss, binds[pos]);
        } else {
            let sv = symVar(ref c, ref b, ss, fd);
            ref c.sh.fnParams[f].push(sv);
        }
        pos += 1;
    }
    var i = 0;
    while i < c.tr.count(fd) {
        let prm = c.tr.kid(fd, i);
        if c.tr.b[prm] == ast.M_REF {
            errf(ref c, ref b, prm, "{displayName(c, fi)}: ref parameters are not available in shader code yet; return the new value");
        }
        let ps = c.fiParams[fi][i];
        if pos < binds.len() && binds[pos] >= 0 {
            ref boundSyms.push(ps);
            ref boundPrev.push(b.vars.get(ps));
            ref b.vars.put(ps, binds[pos]);
        } else {
            let pv = symVar(ref c, ref b, ps, prm);
            ref c.sh.fnParams[f].push(pv);
        }
        pos += 1;
        i += 1;
    }
    let rt = typ(ref c, ref b, c.fiRet[fi], fd);
    c.sh.fnRet[f] = rt;
    if c.sh.isResource(rt) {
        errf(ref c, ref b, fd, "{displayName(c, fi)} returns a {c.typeStr(c.fiRet[fi])}: textures and samplers can only be passed as parameters");
    }
    funcBody(ref c, ref b, fi, f);
    for k in 0..boundSyms.len() { ref b.vars.put(boundSyms[k], boundPrev[k]); }
    let bad = b.bad;
    var why = b.why;
    if std { b.quiet -= 1; }
    b.bad = saveBad || bad;
    b.why = saveWhy;
    if bad {
        if std {
            if why == "" { why = "it is not shader code"; }
            errf(ref c, ref b, p, "{displayName(c, fi)} can't be used in shader code: {why}");
        }
        return -1;
    }
    if spec { ref b.specs.put(key, f); } else { ref b.funcs.put(fi, f); }
    ref b.m.funcs.push(f);
    f
}

// ---------------------------------------------------------------- statements

// blockStmts builds a block's statements (not its tail).
fn blockStmts(ref checker.Checker c, ref B b, int blk) {
    var i = 0;
    while i < c.tr.count(blk) {
        stmt(ref c, ref b, c.tr.kid(blk, i));
        i += 1;
    }
}

// stmts builds a block, its tail as a statement, into a new list.
fn stmts(ref checker.Checker c, ref B b, int blk) : List<int> {
    let save = b.out;
    b.out = List<int>();
    blockStmts(ref c, ref b, blk);
    let t = c.tr.a[blk];
    if t >= 0 { exprStmt(ref c, ref b, t); }
    let list = b.out;
    b.out = save;
    list
}

fn stmt(ref checker.Checker c, ref B b, int s) {
    let k = c.tr.kind[s];
    if !cstmt.isStmtKind(k) {
        exprStmt(ref c, ref b, s);
        return;
    }
    if k == ast.N_LET {
        let sym = c.nSym[s];
        if sym < 0 || c.tr.f[s] == 1 {
            errf(ref c, ref b, s, "tuple destructuring is not available in shader code");
            return;
        }
        // `var T x;` has no initializer: the local starts zeroed, as on the CPU
        let x = c.tr.b[s] >= 0 ? expr(ref c, ref b, c.tr.b[s]) : -1;
        let v = symVar(ref c, ref b, sym, s);
        emit(ref b, ref c.sh.local(v, x));
    } else if k == ast.N_ASSIGN {
        assign(ref c, ref b, s);
    } else if k == ast.N_EXPRSTMT {
        exprStmt(ref c, ref b, c.tr.a[s]);
    } else if k == ast.N_RETURN {
        if c.hasFlag(s, checker.NF_ASERR) {
            errf(ref c, ref b, s, "results are not available in shader code");
            return;
        }
        let x = c.tr.a[s];
        if x < 0 || isVoidT(c.finalType(x)) {
            if x >= 0 { exprStmt(ref c, ref b, x); }
            emit(ref b, ref c.sh.ret(-1));
            return;
        }
        let v = expr(ref c, ref b, x);
        emit(ref b, ref c.sh.ret(v));
    } else if k == ast.N_BREAK {
        emit(ref b, ref c.sh.addStmt(sir.S_BREAK));
    } else if k == ast.N_CONTINUE {
        emit(ref b, ref c.sh.addStmt(sir.S_CONTINUE));
    } else if k == ast.N_WHILE {
        let save = b.out;
        b.out = List<int>();
        var cnd = expr(ref c, ref b, c.tr.a[s]);
        let pre = b.out;
        b.out = save;
        var body = stmts(ref c, ref b, c.tr.b[s]);
        if pre.len() > 0 {
            var nb = pre;
            let nc = ref c.sh.unary("!", cnd);
            var brk = List<int>();
            ref brk.push(ref c.sh.addStmt(sir.S_BREAK));
            ref nb.push(ref c.sh.ifS(nc, brk, List<int>()));
            for x in body { ref nb.push(x); }
            body = nb;
            cnd = -1;
        }
        emit(ref b, ref c.sh.loopS(cnd, body, List<int>()));
    } else if k == ast.N_FORRANGE || k == ast.N_FORIN {
        forStmt(ref c, ref b, s);
    } else if k == ast.N_DEFER {
        errf(ref c, ref b, s, "defer is not available in shader code");
    } else if k == ast.N_ASSERT {
        if c.tr.f[s] != 1 { errf(ref c, ref b, s, "assert is not available in shader code"); }
    } else {
        errf(ref c, ref b, s, "this statement is not available in shader code");
    }
}

fn forStmt(ref checker.Checker c, ref B b, int v) {
    let fl = c.tr.f[v];
    if (fl & ast.FOR_PARALLEL) != 0 || (fl & ast.FOR_AWAIT) != 0 || c.tr.count2(v) > 0 && hasReduce(c, v) {
        errf(ref c, ref b, v, "parallel for and for await are not available in shader code");
        return;
    }
    if c.tr.count(v) > 0 {
        errf(ref c, ref b, v, "for loops over several sequences are not available in shader code");
        return;
    }
    let how = c.nKind[v];
    let isRange = c.tr.kind[v] == ast.N_FORRANGE;
    let bodyN = if isRange { c.tr.c[v] } else { c.tr.b[v] };
    if how == cstmt.HOW_RANGE {
        if !isRange {
            errf(ref c, ref b, v, "for loops in shader code go over a range (a..b) or a fixed array");
            return;
        }
        if c.nSym2.get(v) >= 0 { errf(ref c, ref b, v, "for i, x in a range is not available in shader code"); }
        let i = symVar(ref c, ref b, c.nSym[v], v);
        let lo = expr(ref c, ref b, c.tr.a[v]);
        emit(ref b, ref c.sh.local(i, lo));
        let hi = newVar(ref c, ref b, "hi", c.sh.vT[i]);
        let hx = expr(ref c, ref b, c.tr.b[v]);
        emit(ref b, ref c.sh.local(hi, hx));
        let op = if c.tr.d.get(v) != 0 { "<=" } else { "<" };
        let one = oneOf(ref c, c.sh.vT[i]);
        let body = stmts(ref c, ref b, bodyN);
        let ri = ref c.sh.ref_(i);
        let rh = ref c.sh.ref_(hi);
        let cnd = ref c.sh.binary(op, ri, rh);
        let ri2 = ref c.sh.ref_(i);
        let ri3 = ref c.sh.ref_(i);
        let add = ref c.sh.binary("+", ri3, one);
        var cont = List<int>();
        ref cont.push(ref c.sh.assign(ri2, add));
        emit(ref b, ref c.sh.loopS(cnd, body, cont));
    } else if how == cstmt.HOW_ARRAY {
        if (fl & ast.FOR_REF) != 0 {
            errf(ref c, ref b, v, "for x in ref is not available in shader code yet; index the array");
            return;
        }
        let it = c.tr.a[v];
        let at = typ(ref c, ref b, c.finalType(it), v);
        if c.sh.tKind[at] != sir.TK_ARRAY { return; }
        let arr = newVar(ref c, ref b, "arr", at);
        let ax = expr(ref c, ref b, it);
        emit(ref b, ref c.sh.local(arr, ax));
        var idx = newVar(ref c, ref b, "i", sir.TINT);
        if c.nSym2.get(v) >= 0 { idx = symVar(ref c, ref b, c.nSym2.get(v), v); }
        let z = ref c.sh.cnst(sir.TINT, 0);
        emit(ref b, ref c.sh.local(idx, z));
        let x = symVar(ref c, ref b, c.nSym[v], v);
        let ra = ref c.sh.ref_(arr);
        let ri = ref c.sh.ref_(idx);
        let el = ref c.sh.index(ra, ri);
        var body = List<int>();
        ref body.push(ref c.sh.local(x, el));
        let rest = stmts(ref c, ref b, bodyN);
        for s in rest { ref body.push(s); }
        let ri2 = ref c.sh.ref_(idx);
        let n = ref c.sh.cnst(sir.TINT, c.sh.tN[at]);
        let cnd = ref c.sh.binary("<", ri2, n);
        let ri3 = ref c.sh.ref_(idx);
        let ri4 = ref c.sh.ref_(idx);
        let one = ref c.sh.cnst(sir.TINT, 1);
        let add = ref c.sh.binary("+", ri4, one);
        var cont = List<int>();
        ref cont.push(ref c.sh.assign(ri3, add));
        emit(ref b, ref c.sh.loopS(cnd, body, cont));
    } else {
        errf(ref c, ref b, v, "for loops in shader code go over a range (a..b) or a fixed array");
    }
}

fn hasReduce(view checker.Checker c, int v) : bool {
    var i = 0;
    while i < c.tr.count2(v) {
        if c.tr.kind[c.tr.kid2(v, i)] == ast.N_REDUCE { return true; }
        i += 1;
    }
    false
}

fn oneOf(ref checker.Checker c, int t) : int {
    let sc = c.sh.scalarOf(t);
    if sc == sir.TFLOAT { return ref c.sh.cnst(sc, 1065353216); }
    ref c.sh.cnst(sc, 1)
}

fn assign(ref checker.Checker c, ref B b, int v) {
    let opTok = c.tr.a[v];
    if opTok == lexer.P_ASSIGN {
        let r = expr(ref c, ref b, c.tr.c[v]);
        let l = place(ref c, ref b, c.tr.b[v]);
        if l >= 0 { emit(ref b, ref c.sh.assign(l, r)); }
        return;
    }
    let op = checker.opStr(cstmt.assignBaseOp(opTok));
    let l = place(ref c, ref b, c.tr.b[v]);
    if l < 0 { return; }
    var r = -1;
    let m = c.nInst[v];
    if m >= 0 {
        var args = List<int>();
        ref args.push(c.tr.c[v]);
        r = callInst(ref c, ref b, m, l, args, v);
    } else {
        let rx = expr(ref c, ref b, c.tr.c[v]);
        r = arith(ref c, ref b, op, l, rx, v);
    }
    emit(ref b, ref c.sh.assign(l, r));
}

// exprStmt builds e for its effects.
fn exprStmt(ref checker.Checker c, ref B b, int e) {
    let k = c.tr.kind[e];
    if k == ast.N_IF {
        ifStmt(ref c, ref b, e, -1);
        return;
    }
    if k == ast.N_BLOCK {
        let list = stmts(ref c, ref b, e);
        for s in list { emit(ref b, s); }
        return;
    }
    if k == ast.N_PAREN {
        exprStmt(ref c, ref b, c.tr.a[e]);
        return;
    }
    if k == ast.N_UNSAFE {
        errf(ref c, ref b, e, "unsafe code is not available in shader code");
        return;
    }
    if k == ast.N_CALL {
        let x = expr(ref c, ref b, e);
        let xk = c.sh.eKind[x];
        // a call, or a store or atomic whose value is unused
        if xk == sir.E_CALL || (xk == sir.E_BUILTIN && sir.hasEffect(c.sh.eI[x])) { emit(ref b, ref c.sh.eval(x)); }
        return;
    }
    expr(ref c, ref b, e);
}

// ifStmt builds an if; with dst set, each branch's value goes to dst.
fn ifStmt(ref checker.Checker c, ref B b, int v, int dst) {
    let cnd = expr(ref c, ref b, c.tr.a[v]);
    let then = branch(ref c, ref b, c.tr.b[v], dst);
    var els = List<int>();
    if c.tr.c[v] >= 0 { els = branch(ref c, ref b, c.tr.c[v], dst); }
    emit(ref b, ref c.sh.ifS(cnd, then, els));
}

fn branch(ref checker.Checker c, ref B b, int e, int dst) : List<int> {
    let save = b.out;
    b.out = List<int>();
    let k = c.tr.kind[e];
    if k == ast.N_BLOCK {
        blockStmts(ref c, ref b, e);
        let t = c.tr.a[e];
        if t >= 0 {
            if dst >= 0 && !isNeverT(c.finalType(t)) {
                let x = expr(ref c, ref b, t);
                let rd = ref c.sh.ref_(dst);
                emit(ref b, ref c.sh.assign(rd, x));
            } else {
                exprStmt(ref c, ref b, t);
            }
        }
    } else if k == ast.N_IF {
        ifStmt(ref c, ref b, e, dst);
    } else if dst >= 0 {
        let x = expr(ref c, ref b, e);
        let rd = ref c.sh.ref_(dst);
        emit(ref b, ref c.sh.assign(rd, x));
    } else {
        exprStmt(ref c, ref b, e);
    }
    let list = b.out;
    b.out = save;
    list
}

// ---------------------------------------------------------------- places

fn place(ref checker.Checker c, ref B b, int e) : int {
    let x = place0(ref c, ref b, e);
    if x >= 0 {
        var r = x;
        while c.sh.eKind[r] == sir.E_MEMBER || c.sh.eKind[r] == sir.E_INDEX { r = c.sh.eX[r]; }
        if c.sh.eKind[r] == sir.E_REF {
            let sym = b.stageVar.get(c.sh.eVar[r]);
            if sym >= 0 && c.sh.tKind[c.sh.vT[c.sh.eVar[r]]] == sir.TK_STRUCT { ref b.mutated.put(sym, 1); }
        }
    }
    x
}

fn place0(ref checker.Checker c, ref B b, int e) : int {
    let k = c.tr.kind[e];
    if k == ast.N_NAME {
        let s = c.nSym[e];
        if s < 0 || c.syKind[s] != checker.S_VAR {
            errf(ref c, ref b, e, "{c.tr.s[e]} can't be assigned");
            return -1;
        }
        let v = symVar(ref c, ref b, s, e);
        return ref c.sh.ref_(v);
    }
    if k == ast.N_SELF {
        let v = symVar(ref c, ref b, c.nSym[e], e);
        return ref c.sh.ref_(v);
    }
    if k == ast.N_PAREN { return place0(ref c, ref b, c.tr.a[e]); }
    if k == ast.N_FIELD || k == ast.N_INDEX {
        let x = expr(ref c, ref b, e);
        let xk = c.sh.eKind[x];
        if xk == sir.E_MEMBER || xk == sir.E_INDEX || xk == sir.E_BUFELEM { return x; }
    }
    errf(ref c, ref b, e, "this can't be assigned in shader code");
    -1
}

// ---------------------------------------------------------------- expressions

fn bad0(ref checker.Checker c) : int { ref c.sh.cnst(sir.TINT, 0) }

// expr builds e with its contextual conversion.
fn expr(ref checker.Checker c, ref B b, int e) : int {
    let x = raw(ref c, ref b, e);
    let to = c.nTo.get(e);
    let from = c.nT[e];
    if to < 0 || to == from || from == types.K_UINT || from == types.K_UFLOAT { return x; }
    if c.ty.kind[to] == types.T_DISTINCT { return x; }
    if from >= 0 && c.ty.kind[from] == types.T_DISTINCT { return x; }
    if from >= 0 && c.ty.kind[from] == types.T_RANGED && c.ty.elem[from] == to { return x; }
    if isNeverT(from) { return x; }
    if ccall.sliceWidens(c, from, to) { return x; } // the same storage buffer
    errf(ref c, ref b, e, "converting {c.typeStr(from)} to {c.typeStr(to)} is not available in shader code");
    x
}

fn floatConst(ref checker.Checker c, f64 f) : int { ref c.sh.cnst(sir.TFLOAT, util.f64ToF32Bits(f)) }

// constOf builds a numeric constant of type t (a literal's own type).
fn constOf(ref checker.Checker c, ref B b, f64 f0, int i0, bool isF, int t, int p) : int {
    let st = typ(ref c, ref b, t, p);
    if c.sh.tKind[st] != sir.TK_SCALAR {
        errf(ref c, ref b, p, "a number is not a {c.typeStr(t)}");
        return bad0(ref c);
    }
    var f = f0;
    var i = i0;
    if st == sir.TFLOAT {
        if !isF { f = f64(i); }
        return floatConst(ref c, f);
    }
    if st == sir.TBOOL {
        if i != 0 { return ref c.sh.cnst(st, 1); }
        return ref c.sh.cnst(st, 0);
    }
    if isF { i = goInt(f); }
    if i > 4294967295 || i < -2147483648 {
        errf(ref c, ref b, p, "{i} does not fit in 32 bits, the size of integers on the GPU");
    }
    ref c.sh.cnst(st, i)
}

// goInt is Go's int64(f) on x86-64.
fn goInt(f64 f) : int {
    let f64 lim = 9223372036854775807.0;
    if f != f || f >= lim || f < -lim { return -9223372036854775807 - 1; }
    int(f)
}

fn uintToF64(int v) : f64 {
    if v >= 0 { return f64(v); }
    let half = (v >> 1) & 9223372036854775807;
    f64(half) * 2.0 + f64(v & 1)
}

fn constVal(ref checker.Checker c, ref B b, int cv, int t, int p) : int {
    let k = c.cvKind[cv];
    if k == checker.CV_INT || k == checker.CV_CHAR {
        if t >= 0 && c.ty.isFloat(t) {
            let f = if c.cvU[cv] { uintToF64(c.cvI[cv]) } else { f64(c.cvI[cv]) };
            return constOf(ref c, ref b, f, 0, true, t, p);
        }
        return constOf(ref c, ref b, 0.0, c.cvI[cv], false, t, p);
    }
    if k == checker.CV_FLOAT { return constOf(ref c, ref b, c.cvF[cv], 0, true, t, p); }
    if k == checker.CV_BOOL {
        if c.cvB[cv] { return ref c.sh.cnst(sir.TBOOL, 1); }
        return ref c.sh.cnst(sir.TBOOL, 0);
    }
    if k == checker.CV_AGG { return expr(ref c, ref b, c.cvX[cv]); }
    if k == checker.CV_STR { errf(ref c, ref b, p, "strings are not available in shader code"); }
    bad0(ref c)
}

fn raw(ref checker.Checker c, ref B b, int e) : int {
    let t = c.nT[e];
    let k = c.tr.kind[e];
    if k == ast.N_INT {
        let v = c.tr.a[e];
        return constOf(ref c, ref b, uintToF64(v), v, false, t, e);
    }
    if k == ast.N_FLOAT {
        let f = core.bitcast<f64>(util.parseFloat(c.tr.s[e], false));
        return constOf(ref c, ref b, f, goInt(f), true, t, e);
    }
    if k == ast.N_BOOL { return ref c.sh.cnst(sir.TBOOL, if c.tr.a[e] != 0 { 1 } else { 0 }); }
    if k == ast.N_CHAR {
        errf(ref c, ref b, e, "char is not available in shader code");
    } else if k == ast.N_STR || k == ast.N_INTERP {
        errf(ref c, ref b, e, "strings are not available in shader code");
    } else if k == ast.N_NULL {
        errf(ref c, ref b, e, "null is not available in shader code");
    } else if k == ast.N_PAREN {
        return expr(ref c, ref b, c.tr.a[e]);
    } else if k == ast.N_NAME {
        let s = c.nSym[e];
        let sk = c.syKind[s];
        if sk == checker.S_VAR {
            let cx = c.syCtx[s];
            if cx >= 0 && b.fi >= 0 && c.cxInst[cx] != b.fi {
                errf(ref c, ref b, e, "{c.tr.s[e]} is captured from outside: shader code only sees its own variables");
            }
            let v = symVar(ref c, ref b, s, e);
            return ref c.sh.ref_(v);
        }
        if sk == checker.S_CONST { return constVal(ref c, ref b, c.syConst[s], t, e); }
        if sk == checker.S_FUNC {
            errf(ref c, ref b, e, "function values are not available in shader code");
        } else {
            errf(ref c, ref b, e, "{c.tr.s[e]} is not a value in shader code");
        }
    } else if k == ast.N_SELF {
        let v = symVar(ref c, ref b, c.nSym[e], e);
        return ref c.sh.ref_(v);
    } else if k == ast.N_FIELD {
        return member(ref c, ref b, e);
    } else if k == ast.N_INDEX {
        return index(ref c, ref b, e);
    } else if k == ast.N_CALL {
        return call(ref c, ref b, e);
    } else if k == ast.N_UNARY {
        let m = c.nInst[e];
        if m >= 0 {
            let x = expr(ref c, ref b, c.tr.b[e]);
            return callInst(ref c, ref b, m, x, List<int>(), e);
        }
        let x = expr(ref c, ref b, c.tr.b[e]);
        let op = checker.opStr(c.tr.a[e]);
        if op == "-" || op == "!" || op == "~" { return ref c.sh.unary(op, x); }
        errf(ref c, ref b, e, "operator {op} is not available in shader code");
    } else if k == ast.N_BINARY {
        return binary(ref c, ref b, e);
    } else if k == ast.N_TERNARY {
        let cnd = expr(ref c, ref b, c.tr.a[e]);
        let save = b.out;
        b.out = List<int>();
        let xa = expr(ref c, ref b, c.tr.b[e]);
        let pa = b.out;
        b.out = List<int>();
        let xb = expr(ref c, ref b, c.tr.c[e]);
        let pb = b.out;
        b.out = save;
        return lazySelect(ref c, ref b, cnd, xa, pa, xb, pb, t, e);
    } else if k == ast.N_STRUCTLIT {
        return structLit(ref c, ref b, e);
    } else if k == ast.N_LISTLIT {
        let at = typ(ref c, ref b, t, e);
        if c.sh.tKind[at] != sir.TK_ARRAY || c.nInst[e] >= 0 {
            errf(ref c, ref b, e, "a List lives on the heap, which shader code can't use; use a fixed array");
            return bad0(ref c);
        }
        var els = List<int>();
        var i = 0;
        while i < c.tr.count(e) {
            ref els.push(expr(ref c, ref b, c.tr.kid(e, i)));
            i += 1;
        }
        return ref c.sh.construct(at, els);
    } else if k == ast.N_REPEATLIT {
        // [value; count]: value once, then count copies of it
        let at = typ(ref c, ref b, t, e);
        let v = expr(ref c, ref b, c.tr.a[e]);
        var els = List<int>();
        var i = 0;
        while i < c.ty.n[t] {
            ref els.push(v);
            i += 1;
        }
        return ref c.sh.construct(at, els);
    } else if k == ast.N_ENUMSHORT {
        let vr = c.nRef[e];
        if vr >= 0 && !c.ty.hasPayload(c.ty.vEnum[vr]) { return ref c.sh.cnst(sir.TINT, c.ty.vIndex[vr]); }
        errf(ref c, ref b, e, "enums with data are not available in shader code");
    } else if k == ast.N_BLOCK {
        blockStmts(ref c, ref b, e);
        let tl = c.tr.a[e];
        if tl < 0 { return bad0(ref c); }
        return expr(ref c, ref b, tl);
    } else if k == ast.N_IF {
        let st = typ(ref c, ref b, t, e);
        let dst = newVar(ref c, ref b, "if", st);
        emit(ref b, ref c.sh.local(dst, -1));
        ifStmt(ref c, ref b, e, dst);
        return ref c.sh.ref_(dst);
    } else if k == ast.N_MATCH {
        errf(ref c, ref b, e, "match is not available in shader code yet; use if");
    } else if k == ast.N_UNSAFE {
        errf(ref c, ref b, e, "unsafe code is not available in shader code");
    } else if k == ast.N_LAMBDA {
        errf(ref c, ref b, e, "closures are not available in shader code");
    } else if k == ast.N_AWAIT || k == ast.N_SPAWN {
        errf(ref c, ref b, e, "async code is not available in shader code");
    } else if k == ast.N_TRY || k == ast.N_UNWRAP {
        errf(ref c, ref b, e, "results and nullable values are not available in shader code");
    } else if k == ast.N_SIZEOF || k == ast.N_ALIGNOF || k == ast.N_OFFSETOF {
        return constOf(ref c, ref b, 0.0, c.nRef[e], false, t, e);
    } else if k == ast.N_TUPLE {
        errf(ref c, ref b, e, "tuples are not available in shader code; use a struct");
    } else if k == ast.N_REF {
        errf(ref c, ref b, e, "ref arguments are not available in shader code yet");
    } else {
        errf(ref c, ref b, e, "this expression is not available in shader code");
    }
    bad0(ref c)
}

// lazySelect is c ? a : b, keeping a and b lazy when they need statements.
fn lazySelect(ref checker.Checker c, ref B b, int cnd, int xa, List<int> pa, int xb, List<int> pb, int t, int p) : int {
    if pa.len() == 0 && pb.len() == 0 { return ref c.sh.select(cnd, xa, xb); }
    let st = typ(ref c, ref b, t, p);
    let dst = newVar(ref c, ref b, "sel", st);
    emit(ref b, ref c.sh.local(dst, -1));
    var then = pa;
    let r1 = ref c.sh.ref_(dst);
    ref then.push(ref c.sh.assign(r1, xa));
    var els = pb;
    let r2 = ref c.sh.ref_(dst);
    ref els.push(ref c.sh.assign(r2, xb));
    emit(ref b, ref c.sh.ifS(cnd, then, els));
    ref c.sh.ref_(dst)
}

fn vecComp(view str name) : int {
    let ch = name.byteAt(0);
    if ch == u8(120) { return 0; }
    if ch == u8(121) { return 1; }
    if ch == u8(122) { return 2; }
    if ch == u8(119) { return 3; }
    -1
}

fn member(ref checker.Checker c, ref B b, int m) : int {
    let t = c.nT[m];
    let mk = c.nKind[m];
    let x0 = c.tr.a[m];
    let name = c.tr.s[m];
    if mk == checker.MK_FIELD {
        let xt = c.finalType(x0);
        if isCore(c, xt, "vec2 vec3 vec4 ivec2 ivec3") {
            let x = expr(ref c, ref b, x0);
            return ref c.sh.member(x, vecComp(name));
        }
        if isCore(c, xt, "mat4") {
            errf(ref c, ref b, m, "mat4.m is the CPU layout of a matrix; index it (m.m[i]) or use mat4's methods");
            return bad0(ref c);
        }
        if isCore(c, xt, "Rgba8") {
            errf(ref c, ref b, m, "read an Rgba8 with toVec4() in shader code");
            return bad0(ref c);
        }
        if isCore(c, xt, RESOURCES) {
            errf(ref c, ref b, m, "{c.typeStr(xt)} fields are CPU-side state; use its methods");
            return bad0(ref c);
        }
        let x = expr(ref c, ref b, x0);
        let xst = ref c.sh.exprType(x);
        if c.sh.tKind[xst] != sir.TK_STRUCT {
            errf(ref c, ref b, m, "field {name} of {c.typeStr(xt)} is not available in shader code");
            return bad0(ref c);
        }
        return ref c.sh.member(x, c.ty.fIndex[c.nRef[m]]);
    }
    if mk == checker.MK_PROP {
        let x = expr(ref c, ref b, x0);
        return callInst(ref c, ref b, c.nInst[m], x, List<int>(), m);
    }
    if mk == checker.MK_MODULE {
        let s = c.nSym[m];
        if c.syKind[s] == checker.S_CONST { return constVal(ref c, ref b, c.syConst[s], t, m); }
        errf(ref c, ref b, m, "{name} is not a value in shader code");
    } else if mk == checker.MK_VARIANT {
        let vr = c.nRef[m];
        if !c.ty.hasPayload(c.ty.vEnum[vr]) { return ref c.sh.cnst(sir.TINT, c.ty.vIndex[vr]); }
        errf(ref c, ref b, m, "enums with data are not available in shader code");
    } else if mk == checker.MK_STATIC {
        let cv = cexpr.builtinTypeConst(ref c, m);
        if c.outOk { return constVal(ref c, ref b, cv, t, m); }
        let bn = c.nStr.get(m);
        if bn == "inf" { return ref c.sh.cnst(sir.TFLOAT, 2139095040); }
        if bn == "nan" { return ref c.sh.cnst(sir.TFLOAT, 2143289344); }
        if bn == "epsilon" { return ref c.sh.cnst(sir.TFLOAT, 872415232); }
        errf(ref c, ref b, m, "{name} is not available in shader code");
    } else if mk == checker.MK_BUILTIN {
        if c.nStr.get(m) == "len" {
            let at = c.finalType(x0);
            if c.ty.kind[at] == types.T_ARRAY { return ref c.sh.cnst(sir.TINT, c.ty.n[at]); }
        }
        errf(ref c, ref b, m, "{name} is not available in shader code");
    } else {
        errf(ref c, ref b, m, "this member access is not available in shader code");
    }
    bad0(ref c)
}

fn index(ref checker.Checker c, ref B b, int ix) : int {
    if c.tr.count(ix) != 1 {
        errf(ref c, ref b, ix, "this indexing is not available in shader code");
        return bad0(ref c);
    }
    let i = expr(ref c, ref b, c.tr.kid(ix, 0));
    let it = ref c.sh.exprType(i);
    let sc = c.sh.scalarOf(it);
    if sc < 0 || (sc != sir.TINT && sc != sir.TUINT) {
        errf(ref c, ref b, ix, "an index is an integer");
        return bad0(ref c);
    }
    let x0 = c.tr.a[ix];
    let xt = c.finalType(x0);
    // mat4.m[i]: element i of the column-major matrix
    if c.tr.kind[x0] == ast.N_FIELD && c.nKind[x0] == checker.MK_FIELD && c.tr.s[x0] == "m" && isCore(c, c.finalType(c.tr.a[x0]), "mat4") {
        let mat = expr(ref c, ref b, c.tr.a[x0]);
        if c.sh.eKind[i] == sir.E_CONST {
            var k = c.sh.eBits[i] & 4294967295;
            if k >= 2147483648 { k -= 4294967296; }
            if k < 0 || k > 15 {
                errf(ref c, ref b, ix, "mat4 element {k} is out of range 0..15");
                return bad0(ref c);
            }
            let col = ref c.sh.member(mat, k / 4);
            return ref c.sh.member(col, k % 4);
        }
        let four = ref c.sh.cnst(sc, 4);
        let q = ref c.sh.binary("/", i, four);
        let col = ref c.sh.index(mat, q);
        let r = ref c.sh.binary("%", i, four);
        return ref c.sh.index(col, r);
    }
    if ccall.sliceElem(c, xt) >= 0 {
        if c.tr.kind[x0] == ast.N_NAME && c.nSym[x0] >= 0 {
            let v = b.vars.get(c.nSym[x0]);
            if v >= 0 && c.sh.tKind[c.sh.vT[v]] == sir.TK_BUFFER { return ref c.sh.bufElem(v, i); }
        }
        errf(ref c, ref b, ix, "only a stage's storage buffer parameters can be indexed like this in shader code");
        return bad0(ref c);
    }
    if c.ty.kind[xt] == types.T_ARRAY {
        let x = expr(ref c, ref b, x0);
        return ref c.sh.index(x, i);
    }
    errf(ref c, ref b, ix, "indexing {c.typeStr(xt)} is not available in shader code");
    bad0(ref c)
}

fn structLit(ref checker.Checker c, ref B b, int v) : int {
    if c.tr.f[v] == 1 {
        errf(ref c, ref b, v, "new allocates on the heap, which shader code can't use");
        return bad0(ref c);
    }
    let st = c.nRef[v];
    if st < 0 || c.ty.kind[st] != types.T_STRUCT {
        errf(ref c, ref b, v, "this literal is not available in shader code");
        return bad0(ref c);
    }
    let fin = c.l1(v);
    if isCore(c, st, "mat4") {
        // mat4 { m: [16 floats, column by column] }
        if fin.len() == 1 {
            let al = fin[0];
            if c.tr.kind[al] == ast.N_LISTLIT && c.tr.count(al) == 16 {
                let v4 = ref c.sh.vec(sir.FLOAT, 4);
                var cols = List<int>();
                var col = 0;
                while col < 4 {
                    var comps = List<int>();
                    var r = 0;
                    while r < 4 {
                        ref comps.push(expr(ref c, ref b, c.tr.kid(al, col * 4 + r)));
                        r += 1;
                    }
                    ref cols.push(ref c.sh.construct(v4, comps));
                    col += 1;
                }
                return ref c.sh.construct(sir.TMAT4, cols);
            }
        }
        errf(ref c, ref b, v, "build a mat4 with mat4.identity(), mat4.new(d) or an array literal of 16 floats");
        return bad0(ref c);
    }
    if isCore(c, st, "f16") {
        errf(ref c, ref b, v, "build an f16 with f16(x) or f16.fromBits(bits) in shader code");
        return bad0(ref c);
    }
    if isCore(c, st, "{RESOURCES} Rgba8 CoopMatA CoopMatB CoopMatAcc") {
        errf(ref c, ref b, v, "{c.typeStr(st)} values come from the stage's parameters in shader code");
        return bad0(ref c);
    }
    let t = typ(ref c, ref b, st, v);
    var args = List<int>();
    for x in fin { ref args.push(expr(ref c, ref b, x)); }
    ref c.sh.construct(t, args)
}

fn splatTo(ref checker.Checker c, int t, int x) : int {
    if c.sh.tKind[t] == sir.TK_VECTOR {
        let xt = ref c.sh.exprType(x);
        if c.sh.tKind[xt] == sir.TK_SCALAR {
            var a = List<int>();
            ref a.push(x);
            return ref c.sh.construct(t, a);
        }
    }
    x
}

// arith builds l op r for numbers and vectors (a scalar side is splatted).
fn arith(ref checker.Checker c, ref B b, view str op, int l0, int r0, int p) : int {
    var l = l0;
    var r = r0;
    let lt = ref c.sh.exprType(l);
    let rt = ref c.sh.exprType(r);
    if c.sh.tKind[lt] == sir.TK_MATRIX && op == "*" { return ref c.sh.binary(op, l, r); }
    if op == "<<" || op == ">>" { return ref c.sh.binary(op, l, r); }
    if c.sh.tKind[lt] == sir.TK_VECTOR {
        r = splatTo(ref c, lt, r);
    } else if c.sh.tKind[rt] == sir.TK_VECTOR {
        l = splatTo(ref c, rt, l);
    }
    let lt2 = ref c.sh.exprType(l);
    let rt2 = ref c.sh.exprType(r);
    if lt2 != rt2 {
        errf(ref c, ref b, p, "operator {op} on {c.sh.typeStr(lt)} and {c.sh.typeStr(rt)} is not available in shader code");
    }
    ref c.sh.binary(op, l, r)
}

fn binary(ref checker.Checker c, ref B b, int v) : int {
    let sp = c.nKind[v];
    let op = checker.opStr(c.tr.a[v]);
    let l0 = c.tr.b[v];
    let r0 = c.tr.c[v];
    if sp == 1 {
        var args = List<int>();
        if c.hasFlag(v, checker.NF_SWAP) {
            ref args.push(l0);
            let x = expr(ref c, ref b, r0);
            return callInst(ref c, ref b, c.nInst[v], x, args, v);
        }
        ref args.push(r0);
        let x = expr(ref c, ref b, l0);
        return callInst(ref c, ref b, c.nInst[v], x, args, v);
    }
    if sp == 3 {
        var args = List<int>();
        ref args.push(r0);
        let x = expr(ref c, ref b, l0);
        let r = callInst(ref c, ref b, c.nInst[v], x, args, v);
        let rt = ref c.sh.exprType(r);
        let z = ref c.sh.cnst(c.sh.scalarOf(rt), 0);
        return ref c.sh.binary(op, r, z);
    }
    if sp == 2 {
        let l = expr(ref c, ref b, l0);
        let r = expr(ref c, ref b, r0);
        let eq = equal(ref c, ref b, l, r, v);
        if op == "!=" { return ref c.sh.unary("!", eq); }
        return eq;
    }
    if sp != 0 {
        errf(ref c, ref b, v, "operator {op} on {c.typeStr(c.finalType(l0))} is not available in shader code");
        return bad0(ref c);
    }
    if op == "&&" || op == "||" {
        let l = expr(ref c, ref b, l0);
        let save = b.out;
        b.out = List<int>();
        let r = expr(ref c, ref b, r0);
        let pre = b.out;
        b.out = save;
        if pre.len() == 0 { return ref c.sh.binary(op, l, r); }
        let dst = newVar(ref c, ref b, "cond", sir.TBOOL);
        emit(ref b, ref c.sh.local(dst, l));
        var cnd = ref c.sh.ref_(dst);
        if op == "||" { cnd = ref c.sh.unary("!", cnd); }
        var then = pre;
        let rd = ref c.sh.ref_(dst);
        ref then.push(ref c.sh.assign(rd, r));
        emit(ref b, ref c.sh.ifS(cnd, then, List<int>()));
        return ref c.sh.ref_(dst);
    }
    if op == "??" {
        errf(ref c, ref b, v, "?? is not available in shader code");
        return bad0(ref c);
    }
    if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" {
        let l = expr(ref c, ref b, l0);
        let r = expr(ref c, ref b, r0);
        let lt = ref c.sh.exprType(l);
        if c.sh.tKind[lt] != sir.TK_SCALAR {
            errf(ref c, ref b, v, "comparing {c.typeStr(c.finalType(l0))} with {op} is not available in shader code");
        }
        return ref c.sh.binary(op, l, r);
    }
    let l = expr(ref c, ref b, l0);
    let r = expr(ref c, ref b, r0);
    arith(ref c, ref b, op, l, r, v)
}

// equal compares two values of one type component by component.
fn equal(ref checker.Checker c, ref B b, int l, int r, int p) : int {
    let t = ref c.sh.exprType(l);
    let k = c.sh.tKind[t];
    if k == sir.TK_SCALAR { return ref c.sh.binary("==", l, r); }
    if k == sir.TK_VECTOR {
        let eq = ref c.sh.binary("==", l, r);
        var a = List<int>();
        ref a.push(eq);
        return ref c.sh.builtin(sir.B_ALL, a, sir.TBOOL);
    }
    if k == sir.TK_STRUCT {
        var acc = -1;
        var i = 0;
        while i < c.sh.tFields[t].len() {
            let ml = ref c.sh.member(l, i);
            let mr = ref c.sh.member(r, i);
            let e = equal(ref c, ref b, ml, mr, p);
            if acc < 0 { acc = e; } else { acc = ref c.sh.binary("&&", acc, e); }
            i += 1;
        }
        if acc < 0 { return ref c.sh.cnst(sir.TBOOL, 1); }
        return acc;
    }
    errf(ref c, ref b, p, "comparing {c.sh.typeStr(t)} values is not available in shader code");
    ref c.sh.cnst(sir.TBOOL, 0)
}

// ---------------------------------------------------------------- calls

fn call(ref checker.Checker c, ref B b, int cl) : int {
    if c.hasFlag(cl, checker.NF_SAFE) || c.hasFlag(cl, checker.NF_LAZYTASK) {
        errf(ref c, ref b, cl, "this call is not available in shader code");
        return bad0(ref c);
    }
    let ck = c.nKind[cl];
    let fin = c.l1(cl);
    if ck == checker.CK_FUNC { return callInstModes(ref c, ref b, c.nInst[cl], -1, fin, c.l2(cl), cl); }
    if ck == checker.CK_METHOD {
        if c.nMode.get(cl) == ast.M_REF {
            errf(ref c, ref b, cl, "{displayName(c, c.nInst[cl])} mutates its receiver: mutating methods are not available in shader code yet");
            return bad0(ref c);
        }
        if c.l3(cl).len() > 0 {
            errf(ref c, ref b, cl, "this method call is not available in shader code");
            return bad0(ref c);
        }
        let recv = expr(ref c, ref b, c.nRecv.get(cl));
        return callInstModes(ref c, ref b, c.nInst[cl], recv, fin, c.l2(cl), cl);
    }
    if ck == checker.CK_CONVERT {
        let x = expr(ref c, ref b, fin[0]);
        let convTo = c.nRef[cl];
        let to = typ(ref c, ref b, convTo, cl);
        if c.sh.eKind[x] == sir.E_CONST {
            let lk = c.sh.eT[x];
            if c.sh.tKind[to] == sir.TK_SCALAR && lk != sir.TBOOL && to != sir.TBOOL {
                // fold conversions of literals
                let bits = c.sh.eBits[x];
                var f64 f = 0.0;
                if lk == sir.TFLOAT {
                    f = util.f32BitsToF64(bits);
                } else if lk == sir.TINT {
                    var i = bits & 4294967295;
                    if i >= 2147483648 { i -= 4294967296; }
                    f = f64(i);
                } else {
                    f = f64(bits & 4294967295);
                }
                return constOf(ref c, ref b, f, goInt(f), true, convTo, cl);
            }
        }
        if c.sh.tKind[to] != sir.TK_SCALAR {
            errf(ref c, ref b, cl, "converting to {c.typeStr(convTo)} is not available in shader code");
            return x;
        }
        let xt = ref c.sh.exprType(x);
        if c.sh.tKind[xt] != sir.TK_SCALAR {
            errf(ref c, ref b, cl, "converting {c.typeStr(c.finalType(fin[0]))} is not available in shader code");
            return x;
        }
        if xt == to { return x; }
        return ref c.sh.convert(to, x);
    }
    if ck == checker.CK_BUILTIN {
        let bn = c.nStr.get(cl);
        if bn == "core.fsqrt" || bn == "core.fabs" {
            let x = expr(ref c, ref b, fin[0]);
            let op = if bn == "core.fabs" { sir.B_ABS } else { sir.B_SQRT };
            var a = List<int>();
            ref a.push(x);
            let xt = ref c.sh.exprType(x);
            return ref c.sh.builtin(op, a, xt);
        }
        if bn == "core.bitcast" { return bitcast(ref c, ref b, cl, fin[0]); }
        errf(ref c, ref b, cl, "{bn} is not available in shader code");
    } else if ck == checker.CK_STRUCTCTOR {
        return expr(ref c, ref b, fin[0]);
    } else if ck == checker.CK_VARIANT {
        let vr = c.nRef[cl];
        if !c.ty.hasPayload(c.ty.vEnum[vr]) { return ref c.sh.cnst(sir.TINT, c.ty.vIndex[vr]); }
        errf(ref c, ref b, cl, "enums with data are not available in shader code");
    } else if ck == checker.CK_CLOSURE {
        errf(ref c, ref b, cl, "calling a closure or function value is not available in shader code");
    } else if ck == checker.CK_C || ck == checker.CK_CFN {
        errf(ref c, ref b, cl, "C functions can't be called from shader code");
    } else {
        errf(ref c, ref b, cl, "this call is not available in shader code");
    }
    bad0(ref c)
}

// bitcast is core.bitcast<T>(x) in shader code: x's bits as T, both
// scalars of one width other than bool (f32, i32 and u32; f16, i16 and
// u16; i8 and u8), as OpBitcast, asfloat/asint/asuint and as_type.
fn bitcast(ref checker.Checker c, ref B b, int cl, int arg) : int {
    let x = expr(ref c, ref b, arg);
    let to = typ(ref c, ref b, c.nRef[cl], cl);
    let xt = ref c.sh.exprType(x);
    if to < 0 || xt < 0 { return x; }
    let scalars = c.sh.tKind[to] == sir.TK_SCALAR && c.sh.tKind[xt] == sir.TK_SCALAR && to != sir.TBOOL && xt != sir.TBOOL;
    if !scalars || sir.scBits(c.sh.scalarOf(to)) != sir.scBits(c.sh.scalarOf(xt)) {
        errf(ref c, ref b, cl, "core.bitcast<{c.typeStr(c.nRef[cl])}>({c.sh.typeStr(xt)}): shader code reinterprets a number as another of the same width (f32, i32 and u32; f16, i16 and u16; i8 and u8)");
        return x;
    }
    if xt == to { return x; }
    var a = List<int>();
    ref a.push(x);
    bi(ref c, sir.B_BITCAST, to, a)
}

fn callInstModes(ref checker.Checker c, ref B b, int fi, int recv, view List<int> args, view List<int> modes, int p) : int {
    var i = 0;
    while i < modes.len() {
        if modes[i] == ast.M_REF && i < args.len() {
            errf(ref c, ref b, p, "{displayName(c, fi)} takes a ref argument: ref parameters are not available in shader code yet");
            return bad0(ref c);
        }
        i += 1;
    }
    callInst(ref c, ref b, fi, recv, args, p)
}

// callInst calls fi (recv is the receiver of a method, or -1).
fn callInst(ref checker.Checker c, ref B b, int fi, int recv, view List<int> args, int p) : int {
    let fd = c.fiDecl[fi];
    let selfT = c.fiSelf[fi];
    if selfT >= 0 && ccall.sliceElem(c, selfT) >= 0 {
        let n = c.tr.s[fd];
        if n == "atomicAdd" && args.len() == 2 { return bufferAtomic(ref c, ref b, recv, args, p); }
        if n == "len" || n == "count" {
            errf(ref c, ref b, p, "a storage buffer's length is not available on every GPU (Metal has none); pass the count in a @uniform block");
        } else {
            errf(ref c, ref b, p, "Slice.{n} is not available in shader code; index the storage buffer");
        }
        return bad0(ref c);
    }
    var xs = List<int>();
    if recv >= 0 { ref xs.push(recv); }
    for a in args { ref xs.push(expr(ref c, ref b, a)); }
    let x = intrinsic(ref c, ref b, fi, xs, p);
    if x >= 0 { return x; }
    if x == -2 { return bad0(ref c); }
    let md = c.modOf(fd);
    let prelude = md >= 0 && c.mPrelude[md];
    if c.tr.s[fd] == "discard" && prelude && selfT < 0 {
        if b.m.stage != sir.FRAGMENT {
            errf(ref c, ref b, p, "discard() ends a fragment invocation; it is not available in a {sir.stageName(b.m.stage)} stage");
        }
        emit(ref b, ref c.sh.addStmt(sir.S_DISCARD));
        if b.curFn >= 0 { c.sh.fnDiscards[b.curFn] = true; }
        return bad0(ref c);
    }
    if (c.tr.f[fd] & ast.FN_EXTERNC) != 0 {
        let op = cMath(cNameOf(c, fd));
        if op >= 0 && xs.len() > 0 {
            let x0t = ref c.sh.exprType(xs[0]);
            if x0t != sir.TFLOAT { errf(ref c, ref b, p, "{c.tr.s[fd]} takes f32 in shader code"); }
            return ref c.sh.builtin(op, xs, sir.TFLOAT);
        }
    }
    // a stage's uniform block or storage buffer passed as it is: the helper reads it in place
    var List<int> binds = List<int>();
    var anyBind = false;
    for xi in xs {
        var bv = -1;
        if c.sh.eKind[xi] == sir.E_REF && b.stageVar.get(c.sh.eVar[xi]) >= 0 { bv = c.sh.eVar[xi]; }
        if bv >= 0 { anyBind = true; }
        ref binds.push(bv);
    }
    let f = anyBind ? helperBound(ref c, ref b, fi, p, binds) : helper(ref c, ref b, fi, p);
    if f < 0 { return bad0(ref c); }
    if anyBind {
        var List<int> kept = List<int>();
        for k in 0..xs.len() { if binds[k] < 0 { ref kept.push(xs[k]); } }
        xs = kept;
    }
    let ps = c.sh.fnParams[f];
    if ps.len() != xs.len() {
        errf(ref c, ref b, p, "internal: {displayName(c, fi)} takes {ps.len()} arguments, got {xs.len()}");
        return bad0(ref c);
    }
    var i = 0;
    while i < xs.len() {
        if c.sh.isResource(c.sh.vT[ps[i]]) && c.sh.eKind[xs[i]] != sir.E_REF {
            errf(ref c, ref b, p, "pass textures and samplers by name");
        }
        i += 1;
    }
    if c.sh.fnDiscards[f] && b.curFn >= 0 { c.sh.fnDiscards[b.curFn] = true; }
    ref c.sh.call(f, xs)
}

// bufferAtomic is buf.atomicAdd(i, v) on a stage's storage buffer of u32
// or i32 that it writes (MutSlice<T>): the element before, as
// OpAtomicIAdd, InterlockedAdd and atomic_fetch_add_explicit give it.
fn bufferAtomic(ref checker.Checker c, ref B b, int recv, view List<int> args, int p) : int {
    if recv < 0 || c.sh.eKind[recv] != sir.E_REF || c.sh.tKind[c.sh.vT[c.sh.eVar[recv]]] != sir.TK_BUFFER {
        errf(ref c, ref b, p, "atomicAdd is available on a stage's own storage buffer parameters");
        return bad0(ref c);
    }
    let v = c.sh.eVar[recv];
    let bt = c.sh.vT[v];
    let el = c.sh.tElem[bt];
    if el != sir.TUINT && el != sir.TINT {
        errf(ref c, ref b, p, "atomicAdd adds to u32 or i32 elements, not {c.sh.typeStr(el)}");
        return bad0(ref c);
    }
    if c.sh.tRO[bt] {
        errf(ref c, ref b, p, "atomicAdd writes the storage buffer {c.sh.vName[v]}, which is read-only here: take it as a MutSlice<T>, not a view or a Slice<T>");
        return bad0(ref c);
    }
    let i = expr(ref c, ref b, args[0]);
    let x = expr(ref c, ref b, args[1]);
    let place = ref c.sh.bufElem(v, i);
    bi(ref c, sir.B_BUFATOMICADD, el, two(place, x))
}

// cNameOf is an extern function's C name: its @cname, or its own.
fn cNameOf(view checker.Checker c, int fd) : str {
    var i = 0;
    while i < c.tr.count2(fd) {
        let a = c.tr.kid2(fd, i);
        if c.tr.s[a] == "cname" && c.tr.count(a) > 0 {
            let x = c.tr.kid(a, c.tr.count(a) - 1);
            if c.tr.kind[x] == ast.N_STR { return c.tr.s[x]; }
        }
        i += 1;
    }
    c.tr.s[fd]
}

// cMath maps the C math functions std calls to GPU built-ins (-1 none).
fn cMath(view str n) : int {
    match n {
        "sinf" => sir.B_SIN, "cosf" => sir.B_COS, "tanf" => sir.B_TAN, "asinf" => sir.B_ASIN, "acosf" => sir.B_ACOS,
        "atanf" => sir.B_ATAN, "atan2f" => sir.B_ATAN2, "expf" => sir.B_EXP, "exp2f" => sir.B_EXP2, "logf" => sir.B_LOG,
        "log2f" => sir.B_LOG2, "powf" => sir.B_POW, "floorf" => sir.B_FLOOR, "ceilf" => sir.B_CEIL, "roundf" => sir.B_ROUND,
        "truncf" => sir.B_TRUNC, "sqrtf" => sir.B_SQRT, "fabsf" => sir.B_ABS, "fminf" => sir.B_MIN, "fmaxf" => sir.B_MAX,
        _ => -1,
    }
}

fn isSwizzle(view str n) : bool {
    if n.len() < 2 || n.len() > 4 { return false; }
    var i = 0;
    while i < n.len() {
        let ch = n.byteAt(i);
        if ch != u8(120) && ch != u8(121) && ch != u8(122) && ch != u8(119) { return false; }
        i += 1;
    }
    true
}

fn bi(ref checker.Checker c, int op, int t, List<int> args) : int { ref c.sh.builtin(op, args, t) }

fn two(int a, int b) : List<int> {
    var r = List<int>();
    ref r.push(a);
    ref r.push(b);
    r
}

// intrinsic maps calls of std functions with GPU built-in equivalents
// (-1: compile the function's own body).
fn intrinsic(ref checker.Checker c, ref B b, int fi, view List<int> xs, int p) : int {
    let fd = c.fiDecl[fi];
    let md = c.modOf(fd);
    if md < 0 || !c.mPrelude[md] { return -1; }
    let name = c.tr.s[fd];
    let selfT = c.fiSelf[fi];
    var selfName = "";
    if selfT >= 0 && c.ty.kind[selfT] == types.T_STRUCT {
        let d = c.ty.sDecl[c.ty.info[selfT]];
        if d >= 0 { selfName = c.tr.s[d]; }
    }
    // f32's rounding methods are computed in std without libm (bit
    // operations shaders lack): the GPU's own built-ins instead
    if selfT == types.K_F32 && xs.len() == 1 {
        if name == "floor" { return bi(ref c, sir.B_FLOOR, sir.TFLOAT, xs); }
        if name == "ceil" { return bi(ref c, sir.B_CEIL, sir.TFLOAT, xs); }
        if name == "round" || name == "roundEven" { return bi(ref c, sir.B_ROUND, sir.TFLOAT, xs); }
        if name == "trunc" { return bi(ref c, sir.B_TRUNC, sir.TFLOAT, xs); }
    }
    if selfName == "vec2" || selfName == "vec3" || selfName == "vec4" || selfName == "ivec2" || selfName == "ivec3" {
        let vt = typ(ref c, ref b, selfT, p);
        let isF = c.sh.scalarOf(vt) == sir.TFLOAT;
        if name == "new" { return ref c.sh.construct(vt, xs); }
        if name == "opAdd" { return arith(ref c, ref b, "+", xs[0], xs[1], p); }
        if name == "opSub" { return arith(ref c, ref b, "-", xs[0], xs[1], p); }
        if name == "opMul" { return arith(ref c, ref b, "*", xs[0], xs[1], p); }
        if name == "opDiv" { return arith(ref c, ref b, "/", xs[0], xs[1], p); }
        if name == "opRMul" { return arith(ref c, ref b, "*", xs[1], xs[0], p); }
        if name == "opRDiv" { return arith(ref c, ref b, "/", xs[1], xs[0], p); }
        if name == "opRAdd" { return arith(ref c, ref b, "+", xs[1], xs[0], p); }
        if name == "opRSub" { return arith(ref c, ref b, "-", xs[1], xs[0], p); }
        if name == "opNeg" { return ref c.sh.unary("-", xs[0]); }
        if isSwizzle(name) && xs.len() == 1 {
            var comps = List<int>();
            var i = 0;
            while i < name.len() {
                ref comps.push(vecComp(name.sub(i, name.len())));
                i += 1;
            }
            return ref c.sh.swizzle(xs[0], comps);
        }
        if name == "abs" { return bi(ref c, sir.B_ABS, vt, xs); }
        if name == "min" { return bi(ref c, sir.B_MIN, vt, xs); }
        if name == "max" { return bi(ref c, sir.B_MAX, vt, xs); }
        if !isF { return -1; }
        if name == "dot" { return bi(ref c, sir.B_DOT, sir.TFLOAT, xs); }
        if name == "length" { return bi(ref c, sir.B_LENGTH, sir.TFLOAT, xs); }
        if name == "lengthSq" { return bi(ref c, sir.B_DOT, sir.TFLOAT, two(xs[0], xs[0])); }
        if name == "distance" { return bi(ref c, sir.B_DISTANCE, sir.TFLOAT, xs); }
        if name == "cross" { return bi(ref c, sir.B_CROSS, vt, xs); }
        if name == "lerp" {
            var a = two(xs[0], xs[1]);
            ref a.push(splatTo(ref c, vt, xs[2]));
            return bi(ref c, sir.B_MIX, vt, a);
        }
        if name == "floor" { return bi(ref c, sir.B_FLOOR, vt, xs); }
        if name == "ceil" { return bi(ref c, sir.B_CEIL, vt, xs); }
        if name == "round" { return bi(ref c, sir.B_ROUND, vt, xs); }
        if name == "fract" { return bi(ref c, sir.B_FRACT, vt, xs); }
        if name == "sqrt" { return bi(ref c, sir.B_SQRT, vt, xs); }
        if name == "clamp" { return bi(ref c, sir.B_CLAMP, vt, xs); }
        if name == "step" && xs.len() == 2 { return bi(ref c, sir.B_STEP, vt, xs); }
        if name == "reflect" { return bi(ref c, sir.B_REFLECT, vt, xs); }
        return -1;
    }
    if selfName == "mat4" {
        if name == "identity" {
            let v4 = ref c.sh.vec(sir.FLOAT, 4);
            var cols = List<int>();
            var col = 0;
            while col < 4 {
                var comps = List<int>();
                var r = 0;
                while r < 4 {
                    ref comps.push(floatConst(ref c, if r == col { 1.0 } else { 0.0 }));
                    r += 1;
                }
                ref cols.push(ref c.sh.construct(v4, comps));
                col += 1;
            }
            return ref c.sh.construct(sir.TMAT4, cols);
        }
        if name == "opMul" { return ref c.sh.binary("*", xs[0], xs[1]); }
        if name == "transposed" { return bi(ref c, sir.B_TRANSPOSE, sir.TMAT4, xs); }
        if name == "at" {
            let col = ref c.sh.index(xs[0], xs[1]);
            return ref c.sh.index(col, xs[2]);
        }
        return -1;
    }
    if selfName == "Rgba8" {
        if name == "toVec4" { return xs[0]; }
        return -1;
    }
    if selfName == "f16" { return halfIntrinsic(ref c, ref b, name, xs, p); }
    if selfName == "CoopMatA" || selfName == "CoopMatB" || selfName == "CoopMatAcc" {
        return coopIntrinsic(ref c, ref b, fi, name, xs, p);
    }
    if selfName == "Texture2D" {
        let v4 = ref c.sh.vec(sir.FLOAT, 4);
        if name == "sample" {
            if b.m.stage != sir.FRAGMENT {
                // implicit derivatives exist only in fragment stages
                var a = two(xs[0], xs[1]);
                ref a.push(xs[2]);
                ref a.push(floatConst(ref c, 0.0));
                return bi(ref c, sir.B_SAMPLELEVEL, v4, a);
            }
            return bi(ref c, sir.B_SAMPLE, v4, xs);
        }
        if name == "sampleLevel" { return bi(ref c, sir.B_SAMPLELEVEL, v4, xs); }
        if name == "load" { return bi(ref c, sir.B_LOAD, v4, xs); }
        if name == "size" {
            let i2 = ref c.sh.vec(sir.INT, 2);
            return bi(ref c, sir.B_TEXSIZE, i2, xs);
        }
        errf(ref c, ref b, p, "Texture2D.{name} is not available in shader code");
        return bad0(ref c);
    }
    if selfName == "TextureCube" || selfName == "Texture2DArray" {
        let v4 = ref c.sh.vec(sir.FLOAT, 4);
        let cube = selfName == "TextureCube";
        if name == "sample" {
            if b.m.stage != sir.FRAGMENT {
                // implicit derivatives exist only in fragment stages
                var a = List<int>();
                for x in xs { ref a.push(x); }
                ref a.push(floatConst(ref c, 0.0));
                return bi(ref c, sir.B_SAMPLELEVEL, v4, a);
            }
            return bi(ref c, sir.B_SAMPLE, v4, xs);
        }
        if name == "sampleLevel" { return bi(ref c, sir.B_SAMPLELEVEL, v4, xs); }
        if name == "load" && !cube { return bi(ref c, sir.B_LOAD, v4, xs); }
        if name == "size" {
            let iv = ref c.sh.vec(sir.INT, cube ? 2 : 3);
            return bi(ref c, sir.B_TEXSIZE, iv, xs);
        }
        errf(ref c, ref b, p, "{selfName}.{name} is not available in shader code");
        return bad0(ref c);
    }
    if selfName == "StorageImage2D" {
        if xs.len() == 0 { return -1; }
        let it = ref c.sh.exprType(xs[0]);
        if c.sh.tKind[it] != sir.TK_IMAGE { return -1; }
        let tt = ref c.sh.texelType(it);
        if name == "size" {
            let i2 = ref c.sh.vec(sir.INT, 2);
            return bi(ref c, sir.B_IMGSIZE, i2, xs);
        }
        if name == "load" {
            if c.sh.tN[it] != 1 {
                errf(ref c, ref b, p, "{c.sh.typeStr(it)}.load is not available: Direct3D's shader model 5.0 loads storage images of single 32-bit texels only (u32, f32); store vec4 texels here, and read them back as a Texture2D in a later pass");
                return bad0(ref c);
            }
            return bi(ref c, sir.B_IMGLOAD, tt, xs);
        }
        if name == "store" { return bi(ref c, sir.B_IMGSTORE, sir.TVOID, xs); }
        if name == "atomicAdd" {
            if tt != sir.TUINT {
                errf(ref c, ref b, p, "atomicAdd adds to u32 images (R32U), not {c.sh.typeStr(it)}");
                return bad0(ref c);
            }
            return bi(ref c, sir.B_IMGATOMICADD, sir.TUINT, xs);
        }
        errf(ref c, ref b, p, "StorageImage2D.{name} is not available in shader code");
        return bad0(ref c);
    }
    if selfName == "DepthTexture2D" {
        if name == "sampleCompare" {
            // implicit derivatives exist only in fragment stages
            return bi(ref c, if b.m.stage == sir.FRAGMENT { sir.B_SAMPLECMP } else { sir.B_SAMPLECMPLZ }, sir.TFLOAT, xs);
        }
        if name == "sampleCompareLevelZero" { return bi(ref c, sir.B_SAMPLECMPLZ, sir.TFLOAT, xs); }
        if name == "load" { return bi(ref c, sir.B_LOAD, sir.TFLOAT, xs); }
        if name == "size" {
            let i2 = ref c.sh.vec(sir.INT, 2);
            return bi(ref c, sir.B_TEXSIZE, i2, xs);
        }
        errf(ref c, ref b, p, "DepthTexture2D.{name} is not available in shader code");
        return bad0(ref c);
    }
    if selfName == "" {
        if selfT >= 0 { return -1; }
        let x = computeIntrinsic(ref c, ref b, fi, name, xs, p);
        if x != -1 { return x; }
        if name == "fract" { return bi(ref c, sir.B_FRACT, sir.TFLOAT, xs); }
        if name == "mix" { return bi(ref c, sir.B_MIX, sir.TFLOAT, xs); }
        if name == "step" { return bi(ref c, sir.B_STEP, sir.TFLOAT, xs); }
        if name == "smoothstep" { return bi(ref c, sir.B_SMOOTHSTEP, sir.TFLOAT, xs); }
        if name == "inverseSqrt" { return bi(ref c, sir.B_INVERSESQRT, sir.TFLOAT, xs); }
        if (name == "ddx" || name == "ddy" || name == "fwidth") && xs.len() == 1 {
            let xt = ref c.sh.exprType(xs[0]);
            if c.sh.scalarOf(xt) != sir.TFLOAT {
                errf(ref c, ref b, p, "{name} takes f32 or vec2 to vec4");
                return bad0(ref c);
            }
            if b.m.stage != sir.FRAGMENT {
                errf(ref c, ref b, p, "{name}() is a screen-space derivative; it is only available in a fragment stage, not a {sir.stageName(b.m.stage)} stage");
                return bad0(ref c);
            }
            let op = if name == "ddx" { sir.B_DDX } else if name == "ddy" { sir.B_DDY } else { sir.B_FWIDTH };
            return bi(ref c, op, xt, xs);
        }
        if name == "asin" || name == "acos" || name == "atan2" {
            let op = if name == "asin" { sir.B_ASIN } else if name == "acos" { sir.B_ACOS } else { sir.B_ATAN2 };
            let at = typ(ref c, ref b, c.fiRet[fi], p);
            let inner = ref c.sh.builtin(op, xs, sir.TFLOAT);
            var a = List<int>();
            ref a.push(inner);
            return ref c.sh.construct(at, a);
        }
    }
    -1
}

// ---------------------------------------------------------------- compute built-ins

fn none() : List<int> { List<int>() }

fn one(int a) : List<int> {
    var r = List<int>();
    ref r.push(a);
    r
}

// needCompute reports name() outside a compute stage; false after the error.
fn needCompute(ref checker.Checker c, ref B b, view str name, int p) : bool {
    if b.m.stage == sir.COMPUTE { return true; }
    errf(ref c, ref b, p, "{name}() works with the other invocations of a workgroup; it is only available in a compute stage, not a {sir.stageName(b.m.stage)} stage");
    false
}

// computeIntrinsic maps the prelude's compute built-ins (barriers,
// subgroup operations, packed dot products, half packing): the shader
// expression, -1 for none of them (-2 after an error).
fn computeIntrinsic(ref checker.Checker c, ref B b, int fi, view str name, view List<int> xs, int p) : int {
    var op = match name {
        "workgroupBarrier" => sir.B_WGBARRIER, "storageBarrier" => sir.B_STORAGEBARRIER,
        "workgroupMemoryBarrier" => sir.B_WGMEMBARRIER, "storageMemoryBarrier" => sir.B_STORAGEMEMBARRIER,
        "subgroupSize" => sir.B_SGSIZE, "subgroupInvocationId" => sir.B_SGINVID, "subgroupId" => sir.B_SGID,
        "numSubgroups" => sir.B_NUMSG, "subgroupAdd" => sir.B_SGADD, "subgroupMin" => sir.B_SGMIN, "subgroupMax" => sir.B_SGMAX,
        "subgroupAnd" => sir.B_SGAND, "subgroupOr" => sir.B_SGOR, "subgroupXor" => sir.B_SGXOR,
        "subgroupInclusiveAdd" => sir.B_SGINCADD, "subgroupExclusiveAdd" => sir.B_SGEXCADD,
        "subgroupBroadcast" => sir.B_SGBCAST, "subgroupBroadcastFirst" => sir.B_SGBCASTFIRST,
        "subgroupShuffle" => sir.B_SGSHUFFLE, "subgroupShuffleXor" => sir.B_SGSHUFFLEXOR, "subgroupBallot" => sir.B_SGBALLOT,
        "subgroupBallotCount" => sir.B_SGBALLOTCOUNT, "subgroupAll" => sir.B_SGALL, "subgroupAny" => sir.B_SGANY,
        "subgroupElect" => sir.B_SGELECT, "dot4I8Packed" => sir.B_DOT4I8, "dot4U8Packed" => sir.B_DOT4U8,
        "dot4I8U8Packed" => sir.B_DOT4SU8, "dot4I8PackedSat" => sir.B_DOT4I8SAT, "dot4U8PackedSat" => sir.B_DOT4U8SAT,
        "dot4I8U8PackedSat" => sir.B_DOT4SU8SAT, "packHalf2x16" => sir.B_PACKHALF2, "unpackHalf2x16" => sir.B_UNPACKHALF2,
        _ => -1,
    };
    if op < 0 { return -1; }
    let rt = typ(ref c, ref b, c.fiRet[fi], p);
    if op >= sir.B_DOT4I8 && op <= sir.B_UNPACKHALF2 { return bi(ref c, op, rt, xs); }
    if !needCompute(ref c, ref b, name, p) { return -2; }
    if op <= sir.B_STORAGEMEMBARRIER || (op >= sir.B_SGSIZE && op <= sir.B_NUMSG) || op == sir.B_SGELECT {
        return bi(ref c, op, rt, none());
    }
    if op == sir.B_SGBALLOT || op == sir.B_SGBALLOTCOUNT || op == sir.B_SGALL || op == sir.B_SGANY { return bi(ref c, op, rt, xs); }
    // the operations on a value of the stage's own: a number or a vector of numbers
    let xt = ref c.sh.exprType(xs[0]);
    let xk = c.sh.tKind[xt];
    let sc = c.sh.scalarOf(xt);
    let arith = op >= sir.B_SGADD && op <= sir.B_SGEXCADD;
    if (xk != sir.TK_SCALAR && xk != sir.TK_VECTOR) || (arith && sc == sir.TBOOL) {
        errf(ref c, ref b, p, "{name} takes a number or a vector of numbers, not {c.sh.typeStr(xt)}");
        return -2;
    }
    if (op == sir.B_SGAND || op == sir.B_SGOR || op == sir.B_SGXOR) && !sir.scInt(sc) {
        errf(ref c, ref b, p, "{name} takes integers or vectors of integers, not {c.sh.typeStr(xt)}");
        return -2;
    }
    bi(ref c, op, xt, xs)
}

// halfIntrinsic maps f16's methods to the GPU's 16-bit float.
fn halfIntrinsic(ref checker.Checker c, ref B b, view str name, view List<int> xs, int p) : int {
    if name == "new" {
        let xt = ref c.sh.exprType(xs[0]);
        if c.sh.tKind[xt] != sir.TK_SCALAR { return -1; }
        return ref c.sh.convert(sir.THALF, xs[0]);
    }
    if name == "toF32" { return ref c.sh.convert(sir.TFLOAT, xs[0]); }
    if name == "fromBits" { return bi(ref c, sir.B_BITCAST, sir.THALF, xs); }
    if name == "toBits" { return bi(ref c, sir.B_BITCAST, sir.TU16, xs); }
    if name == "opAdd" { return ref c.sh.binary("+", xs[0], xs[1]); }
    if name == "opSub" { return ref c.sh.binary("-", xs[0], xs[1]); }
    if name == "opMul" { return ref c.sh.binary("*", xs[0], xs[1]); }
    if name == "opDiv" { return ref c.sh.binary("/", xs[0], xs[1]); }
    if name == "opNeg" { return ref c.sh.unary("-", xs[0]); }
    if name == "opCmp" {
        // -1, 0 or 1, as the CPU's
        let lt = ref c.sh.binary("<", xs[0], xs[1]);
        let gt = ref c.sh.binary(">", xs[0], xs[1]);
        let m1 = ref c.sh.cnst(sir.TINT, -1);
        let z = ref c.sh.cnst(sir.TINT, 0);
        let p1 = ref c.sh.cnst(sir.TINT, 1);
        let g = ref c.sh.select(gt, p1, z);
        return ref c.sh.select(lt, m1, g);
    }
    if name == "min" || name == "max" || name == "abs" {
        let op = if name == "min" { sir.B_MIN } else if name == "max" { sir.B_MAX } else { sir.B_ABS };
        return bi(ref c, op, sir.THALF, xs);
    }
    errf(ref c, ref b, p, "f16.{name} is not available in shader code");
    -2
}

// coopPlace is the element place a cooperative matrix load or store
// starts at: element offset of a stage's storage buffer or workgroup
// buffer (-1 after an error).
fn coopPlace(ref checker.Checker c, ref B b, int buf, int off, int et, view str what, int p) : int {
    if c.sh.eKind[buf] != sir.E_REF || c.sh.tKind[c.sh.vT[c.sh.eVar[buf]]] != sir.TK_BUFFER {
        errf(ref c, ref b, p, "{what} takes one of the stage's storage buffers or @workgroup buffers, passed as it is");
        return -1;
    }
    let v = c.sh.eVar[buf];
    if c.sh.tElem[c.sh.vT[v]] != et {
        errf(ref c, ref b, p, "{what}: {c.sh.vName[v]} holds {c.sh.typeStr(c.sh.tElem[c.sh.vT[v]])}, the matrix {c.sh.typeStr(et)}");
        return -1;
    }
    ref c.sh.bufElem(v, off)
}

// coopIntrinsic maps CoopMatA, CoopMatB and CoopMatAcc's methods to the
// cooperative matrix instructions.
fn coopIntrinsic(ref checker.Checker c, ref B b, int fi, view str name, view List<int> xs, int p) : int {
    if !needCompute(ref c, ref b, "cooperative matrices: {name}", p) { return -2; }
    let mt = typ(ref c, ref b, c.fiSelf[fi], p);
    if c.sh.tKind[mt] != sir.TK_COOPMAT { return -2; }
    let et = c.sh.tElem[mt];
    if name == "load" {
        let pl = coopPlace(ref c, ref b, xs[0], xs[1], et, "{c.sh.typeStr(mt)}.load", p);
        if pl < 0 { return -2; }
        if c.sh.eKind[xs[3]] != sir.E_CONST {
            errf(ref c, ref b, p, "load: the layout is a constant (CoopLayout.RowMajor or ColMajor)");
            return -2;
        }
        var a = one(pl);
        ref a.push(xs[2]);
        ref a.push(xs[3]);
        return bi(ref c, sir.B_COOPLOAD, mt, a);
    }
    if name == "store" {
        let pl = coopPlace(ref c, ref b, xs[1], xs[2], et, "{c.sh.typeStr(mt)}.store", p);
        if pl < 0 { return -2; }
        let bv = c.sh.eVar[xs[1]];
        if c.sh.tRO[c.sh.vT[bv]] {
            errf(ref c, ref b, p, "store writes {c.sh.vName[bv]}, which is read-only here: take it as a MutSlice<T>");
            return -2;
        }
        if c.sh.eKind[xs[4]] != sir.E_CONST {
            errf(ref c, ref b, p, "store: the layout is a constant (CoopLayout.RowMajor or ColMajor)");
            return -2;
        }
        var a = two(xs[0], pl);
        ref a.push(xs[3]);
        ref a.push(xs[4]);
        return bi(ref c, sir.B_COOPSTORE, sir.TVOID, a);
    }
    if name == "zero" {
        let z = ref c.sh.cnst(et, 0);
        return bi(ref c, sir.B_COOPFILL, mt, one(z));
    }
    if name == "fill" { return bi(ref c, sir.B_COOPFILL, mt, xs); }
    if name == "len" { return bi(ref c, sir.B_COOPLEN, sir.TINT, xs); }
    if name == "get" { return bi(ref c, sir.B_COOPGET, et, xs); }
    if name == "with" { return bi(ref c, sir.B_COOPSET, mt, xs); }
    if name == "scale" { return bi(ref c, sir.B_COOPSCALE, mt, xs); }
    if name == "opAdd" { return ref c.sh.binary("+", xs[0], xs[1]); }
    if name == "opSub" { return ref c.sh.binary("-", xs[0], xs[1]); }
    if name == "opMul" { return ref c.sh.binary("*", xs[0], xs[1]); }
    if name == "opDiv" { return ref c.sh.binary("/", xs[0], xs[1]); }
    if name == "opNeg" { return ref c.sh.unary("-", xs[0]); }
    if name == "convert" {
        let from = ref c.sh.exprType(xs[0]);
        if c.sh.tKind[from] != sir.TK_COOPMAT || c.sh.tN[from] != c.sh.tN[mt] || c.sh.tStride[from] != c.sh.tStride[mt] || c.sh.tUse[from] != c.sh.tUse[mt] {
            errf(ref c, ref b, p, "convert changes the element type of a matrix of the same shape and use; {c.sh.typeStr(from)} is not one");
            return -2;
        }
        return bi(ref c, sir.B_COOPCONVERT, mt, xs);
    }
    if name == "mulAdd" && c.sh.tUse[mt] == sir.USE_ACC {
        // acc.mulAdd(a, b): a * b + acc
        let at = ref c.sh.exprType(xs[1]);
        let bt = ref c.sh.exprType(xs[2]);
        if c.sh.tN[at] != c.sh.tN[mt] || c.sh.tStride[bt] != c.sh.tStride[mt] || c.sh.tStride[at] != c.sh.tN[bt] {
            errf(ref c, ref b, p, "mulAdd: A is {c.sh.tN[at]}x{c.sh.tStride[at]}, B {c.sh.tN[bt]}x{c.sh.tStride[bt]} and the accumulator {c.sh.tN[mt]}x{c.sh.tStride[mt]}; they must be MxK, KxN and MxN");
            return -2;
        }
        let ai = sir.scFloat(c.sh.tElem[at]);
        if ai != sir.scFloat(c.sh.tElem[bt]) || ai != sir.scFloat(et) {
            errf(ref c, ref b, p, "mulAdd: A, B and the accumulator are all floats or all integers");
            return -2;
        }
        var a = two(xs[1], xs[2]);
        ref a.push(xs[0]);
        return bi(ref c, sir.B_COOPMULADD, mt, a);
    }
    errf(ref c, ref b, p, "{c.sh.typeStr(mt)}.{name} is not available in shader code");
    -2
}
