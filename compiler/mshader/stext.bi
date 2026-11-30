// stext: the MSL and HLSL emitters (a port of compiler/shader/text.go).

import util;
import mshader.sir;

struct TextGen {
    sir.Sh h;
    sir.Module m;
    bool hlsl;
    StrBuf out;
    StrBuf body;
    int ind;
    List<str> pre;
    int ntmp;
    List<List<int>> conts;
    util.IntMap names;      // var -> index into strs
    util.IntMap global;     // HLSL: resource parameters of main are globals
    util.IntMap cbuf;       // HLSL: the prefix of a uniform block's cbuffer members
    util.IntMap snames;     // struct type -> index into strs ("" while in progress)
    List<int> sorder;
    util.StrMap used;
    util.IntMap lay;        // structs that need layout twins: 1 uniform, 2 storage
    util.IntMap fnames;     // func -> index into strs
    List<str> strs;
    bool main;
    bool outOk;
    List<str> outParts;
    str err;
}

fn emitMSL(ref sir.Sh h, view sir.Module m, ref str err) : str { emitText(ref h, m, false, ref err) }

fn emitHLSL(ref sir.Sh h, view sir.Module m, ref str err) : str { emitText(ref h, m, true, ref err) }

fn emitText(ref sir.Sh h, view sir.Module m, bool hlsl, ref str err) : str {
    var g = TextGen {
        h: h, m: m, hlsl: hlsl, out: StrBuf.new(), body: StrBuf.new(), ind: 0, pre: List<str>(), ntmp: 0,
        conts: List<List<int>>(), names: util.IntMap.new(), global: util.IntMap.new(), cbuf: util.IntMap.new(),
        snames: util.IntMap.new(), sorder: List<int>(), used: util.StrMap.new(), lay: util.IntMap.new(),
        fnames: util.IntMap.new(), strs: List<str>(), main: false, outOk: false, outParts: List<str>(), err: "",
    };
    generate(ref g);
    h = g.h;
    if g.err != "" {
        err = g.err;
        return "";
    }
    g.out.str()
}

fn fail(ref TextGen g, str msg) {
    if g.err == "" { g.err = msg; }
}

fn lang(view TextGen g) : str { if g.hlsl { "HLSL" } else { "MSL" } }

// putStr records v for k in mp (one of g's maps), keeping v in strs (g.strs).
fn putStr(ref List<str> strs, ref util.IntMap mp, int k, str v) {
    ref mp.put(k, strs.len());
    ref strs.push(v);
}

fn getStr(view TextGen g, view util.IntMap mp, int k) : str {
    let i = mp.get(k);
    if i < 0 { return ""; }
    g.strs[i]
}

fn isReserved(view str w) : bool {
    let all = " auto bool break case char class const constant constexpr continue default delete device do double else enum explicit extern false float for fragment friend goto half if inline int kernel long main namespace new operator private protected public register return sampler short signed sizeof static struct switch template this thread threadgroup true typedef typename union unsigned using vertex virtual void volatile while texture texture2d array vec matrix vector string uniform in out inout line lineadj point triangle triangleadj sample centroid linear nointerpolation noperspective precise shared groupshared packoffset cbuffer tbuffer technique pass compile discard asm row_major column_major snorm unorm lerp frac saturate mul min max abs clamp dot cross length normalize round floor ceil sin cos tan pow exp log sqrt rsqrt step smoothstep all any SamplerState Texture2D Buffer RWBuffer StructuredBuffer RWStructuredBuffer metal fmod mix select distance reflect transpose atan2 atan asin acos trunc exp2 log2 ddx ddy dfdx dfdy fwidth float2 float3 float4 int2 int3 int4 uint uint2 uint3 uint4 bool2 bool3 bool4 float4x4 uint8_t uchar ushort ulong as_type ";
    all.contains(" {w} ")
}

fn ident(view str s0) : str {
    let s = sir.sanitize(s0);
    if isReserved(s) || s == "" || (s.byteAt(0) >= u8(48) && s.byteAt(0) <= u8(57)) || s.startsWith("bi_") || s.startsWith("_") {
        return "{s}_";
    }
    s
}

fn unique(ref TextGen g, str base) : str {
    var n = base;
    var i = 2;
    while g.used.get(n) >= 0 {
        n = "{base}{i}";
        i += 1;
    }
    ref g.used.put(n, 1);
    n
}

// ---------------------------------------------------------------- types

fn useType(ref TextGen g, int t) {
    let k = g.h.tKind[t];
    if k == sir.TK_ARRAY || k == sir.TK_BUFFER {
        useType(ref g, g.h.tElem[t]);
    } else if k == sir.TK_STRUCT {
        if g.snames.get(t) >= 0 { return; }
        putStr(ref g.strs, ref g.snames, t, "");
        let fs = g.h.tFields[t];
        for f in fs { useType(ref g, g.h.fdType[f]); }
        let n = unique(ref g, "S_{sir.sanitize(g.h.tName[t])}");
        g.strs[g.snames.get(t)] = n;
        ref g.sorder.push(t);
    }
}

fn scalarName(int k) : str {
    match k {
        0 => "bool",
        1 => "int",
        2 => "uint",
        _ => "float",
    }
}

fn typeName(ref TextGen g, int t) : str {
    let k = g.h.tKind[t];
    if k == sir.TK_VOID { return "void"; }
    if k == sir.TK_SCALAR { return scalarName(g.h.tSc[t]); }
    if k == sir.TK_VECTOR { return "{scalarName(g.h.tSc[t])}{g.h.tN[t]}"; }
    if k == sir.TK_MATRIX { return "float{g.h.tN[t]}x{g.h.tN[t]}"; }
    if k == sir.TK_ARRAY {
        if g.hlsl {
            fail(ref g, "HLSL has no array values here");
            return "";
        }
        return "array<{typeName(ref g, g.h.tElem[t])}, {g.h.tN[t]}>";
    }
    if k == sir.TK_STRUCT {
        useType(ref g, t);
        return getStr(g, g.snames, t);
    }
    if k == sir.TK_TEXTURE {
        if g.h.tN[t] == sir.TEX_DEPTH { return if g.hlsl { "Texture2D<float>" } else { "depth2d<float>" }; }
        if g.h.tN[t] == sir.TEX_CUBE { return if g.hlsl { "TextureCube<float4>" } else { "texturecube<float>" }; }
        if g.h.tN[t] == sir.TEX_ARRAY { return if g.hlsl { "Texture2DArray<float4>" } else { "texture2d_array<float>" }; }
        return if g.hlsl { "Texture2D<float4>" } else { "texture2d<float>" };
    }
    if k == sir.TK_IMAGE {
        let sn = scalarName(g.h.tSc[t]);
        if g.hlsl { return g.h.tN[t] == 4 ? "RWTexture2D<{sn}4>" : "RWTexture2D<{sn}>"; }
        // vec4 images are only written: access::write needs no read-write texture tier
        return g.h.tN[t] == 4 ? "texture2d<{sn}, access::write>" : "texture2d<{sn}, access::read_write>";
    }
    if k == sir.TK_SAMPLER {
        if g.hlsl && g.h.tN[t] == sir.SMP_COMPARE { return "SamplerComparisonState"; }
        return if g.hlsl { "SamplerState" } else { "sampler" };
    }
    fail(ref g, "no {lang(g)} type for {g.h.typeStr(t)}");
    ""
}

// decl declares name with type t (HLSL arrays put their size after the name).
fn decl(ref TextGen g, int t, view str name) : str {
    if g.h.tKind[t] == sir.TK_ARRAY && g.hlsl {
        var a = t;
        var dims = StrBuf.new();
        while true {
            ref dims.write("[{g.h.tN[a]}]");
            let inner = g.h.tElem[a];
            if g.h.tKind[inner] != sir.TK_ARRAY { return "{typeName(ref g, inner)} {name}{dims.str()}"; }
            a = inner;
        }
    }
    "{typeName(ref g, t)} {name}"
}

// ---------------------------------------------------------------- output

fn indent(view TextGen g) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < g.ind {
        ref b.write("    ");
        i += 1;
    }
    b.str()
}

fn line(ref TextGen g, view str s) {
    ref g.body.write(indent(g));
    ref g.body.write(s);
    ref g.body.write("\n");
}

fn preLine(ref TextGen g, view str s) { ref g.pre.push("{indent(g)}{s}"); }

fn flush(ref TextGen g) {
    for l in g.pre {
        ref g.body.write(l);
        ref g.body.write("\n");
    }
    g.pre = List<str>();
}

fn tmp(ref TextGen g) : str {
    g.ntmp += 1;
    "bi_t{g.ntmp}"
}

fn varName(ref TextGen g, int v) : str {
    if g.global.get(v) >= 0 { return getStr(g, g.global, v); }
    if g.names.get(v) >= 0 { return getStr(g, g.names, v); }
    let n = "{ident(g.h.vName[v])}_{g.h.vID[v]}";
    putStr(ref g.strs, ref g.names, v, n);
    n
}

// stageParam is the stage parameter index of v (-1: not one)
fn stageParam(view TextGen g, int v) : int {
    var pi = 0;
    while pi < g.m.pVar.len() {
        if g.m.pVar[pi] == v { return pi; }
        pi += 1;
    }
    -1
}

// aliased says v is a @uniform block read where it is bound: HLSL reads its cbuffer
// fields, MSL its constant layout struct (passed to every function as {v}_block)
fn aliased(view TextGen g, int v) : bool {
    let pi = stageParam(g, v);
    pi >= 0 && g.m.pKind[pi] == sir.P_UNIFORM && g.m.pAlias[pi]
}

// MSL: the stage resources every helper receives after its own parameters (and every call passes)
fn mslExtraParams(ref TextGen g) : List<str> {
    var ps = List<str>();
    var pi = 0;
    while pi < g.m.pKind.len() {
        let v = g.m.pVar[pi];
        let vt = g.h.vT[v];
        if g.m.pKind[pi] == sir.P_UNIFORM && g.m.pAlias[pi] {
            ref ps.push("constant {getStr(g, g.snames, vt)}_layout& {varName(ref g, v)}_block");
        } else if g.m.pKind[pi] == sir.P_STORAGE {
            let q = if g.h.tRO[vt] { "const device " } else { "device " };
            ref ps.push("{q}{storageElem(ref g, vt)}* {varName(ref g, v)}");
        }
        pi += 1;
    }
    ps
}

fn mslExtraArgs(ref TextGen g) : List<str> {
    var as = List<str>();
    var pi = 0;
    while pi < g.m.pKind.len() {
        let v = g.m.pVar[pi];
        if g.m.pKind[pi] == sir.P_UNIFORM && g.m.pAlias[pi] {
            ref as.push("{varName(ref g, v)}_block");
        } else if g.m.pKind[pi] == sir.P_STORAGE {
            ref as.push(varName(ref g, v));
        }
        pi += 1;
    }
    as
}

// the value of field f of an aliased block v, read from where it is bound
fn aliasedField(ref TextGen g, int v, int f) : str {
    let vt = g.h.vT[v];
    let fd = g.h.tFields[vt][f];
    let fname = ident(g.h.fdName[fd]);
    if g.hlsl { return "{getStr(g, g.cbuf, v)}_{fname}"; }
    let blk = "{varName(ref g, v)}_block.{fname}";
    let ft = g.h.fdType[fd];
    let k = g.h.tKind[ft];
    if k == sir.TK_VECTOR { return "{typeName(ref g, ft)}({blk})"; }
    if k == sir.TK_MATRIX { return "float4x4({blk}[0], {blk}[1], {blk}[2], {blk}[3])"; }
    if k == sir.TK_ARRAY { return "{getStr(g, g.snames, vt)}_from({varName(ref g, v)}_block).{fname}"; }
    blk
}

// element i of array field f of an aliased block v (MSL: one element converted, not the array)
fn aliasedElem(ref TextGen g, int v, int f, view str i) : str {
    let vt = g.h.vT[v];
    let fd = g.h.tFields[vt][f];
    let fname = ident(g.h.fdName[fd]);
    if g.hlsl { return "{getStr(g, g.cbuf, v)}_{fname}[{i}]"; }
    let blk = "{varName(ref g, v)}_block.{fname}";
    let et = g.h.tElem[g.h.fdType[fd]];
    if g.h.tKind[et] == sir.TK_MATRIX {
        return "float4x4({blk}[4 * ({i})], {blk}[4 * ({i}) + 1], {blk}[4 * ({i}) + 2], {blk}[4 * ({i}) + 3])";
    }
    "{typeName(ref g, et)}({blk}[{i}])"
}

// ---------------------------------------------------------------- module

fn generate(ref TextGen g) {
    // collect the types every function uses
    var pi = 0;
    while pi < g.m.pKind.len() {
        let vt = g.h.vT[g.m.pVar[pi]];
        useType(ref g, vt);
        if g.m.pKind[pi] == sir.P_UNIFORM {
            orLay(ref g, vt, 1);
        } else if g.m.pKind[pi] == sir.P_STORAGE {
            let el = g.h.tElem[vt];
            if g.h.tKind[el] == sir.TK_STRUCT { orLay(ref g, el, 2); }
        }
        pi += 1;
    }
    useType(ref g, g.m.out);
    var all = g.m.funcs;
    ref all.push(g.m.main);
    for f in all {
        let ps = g.h.fnParams[f];
        for p in ps { useType(ref g, g.h.vT[p]); }
        useType(ref g, g.h.fnRet[f]);
        let body = g.h.fnBody[f];
        walkTypes(ref g, body);
    }
    for f in g.m.funcs { putStr(ref g.strs, ref g.fnames, f, unique(ref g, "f_{sir.sanitize(g.h.fnName[f])}")); }
    putStr(ref g.strs, ref g.fnames, g.m.main, unique(ref g, "{sir.sanitize(g.m.name)}_body"));

    let st = sir.stageName(g.m.stage);
    if g.hlsl {
        ref g.out.write("// HLSL generated by bic from {g.m.name} ({st} stage). Entry point: {g.m.entryName()}.\n");
    } else {
        ref g.out.write("// MSL generated by bic from {g.m.name} ({st} stage). Entry point: {g.m.entryName()}.\n");
        ref g.out.write("#include <metal_stdlib>\nusing namespace metal;\n");
    }
    // structs
    let order = g.sorder;
    for s in order {
        let sn = getStr(g, g.snames, s);
        ref g.out.write("\nstruct {sn} \{\n");
        let fs = g.h.tFields[s];
        for f in fs {
            let d = decl(ref g, g.h.fdType[f], ident(g.h.fdName[f]));
            ref g.out.write("    {d};\n");
        }
        ref g.out.write("};\n");
        if g.hlsl { hlslMake(ref g, s); }
    }
    for s in order {
        let l = layOf(g, s);
        if l != 0 && !(g.hlsl && l == 1) { layoutStruct(ref g, s); }
    }
    if g.hlsl { hlslResources(ref g); }
    for f in g.m.funcs { function(ref g, f, false); }
    function(ref g, g.m.main, true);
    entry(ref g);
}

fn layOf(view TextGen g, int s) : int {
    let v = g.lay.get(s);
    if v < 0 { return 0; }
    v
}

fn orLay(ref TextGen g, int s, int bit) { ref g.lay.put(s, layOf(g, s) | bit); }

// walkTypes uses the type of every expression and local in a statement list.
fn walkTypes(ref TextGen g, view List<int> list) {
    for s in list {
        let k = g.h.sKind[s];
        if k == sir.S_LOCAL {
            useType(ref g, g.h.vT[g.h.sVar[s]]);
            walkExprTypes(ref g, g.h.sX[s]);
        } else if k == sir.S_ASSIGN {
            walkExprTypes(ref g, g.h.sX[s]);
            walkExprTypes(ref g, g.h.sY[s]);
        } else if k == sir.S_IF || k == sir.S_LOOP {
            walkExprTypes(ref g, g.h.sX[s]);
            let a = g.h.sL1[s];
            walkTypes(ref g, a);
            let b = g.h.sL2[s];
            walkTypes(ref g, b);
        } else if k == sir.S_RETURN || k == sir.S_EVAL {
            walkExprTypes(ref g, g.h.sX[s]);
        }
    }
}

fn walkExprTypes(ref TextGen g, int e) {
    if e < 0 { return; }
    let t = ref g.h.exprType(e);
    useType(ref g, t);
    let k = g.h.eKind[e];
    if k == sir.E_MEMBER || k == sir.E_SWIZZLE || k == sir.E_UNARY || k == sir.E_CONVERT {
        walkExprTypes(ref g, g.h.eX[e]);
    } else if k == sir.E_INDEX || k == sir.E_BINARY {
        walkExprTypes(ref g, g.h.eX[e]);
        walkExprTypes(ref g, g.h.eY[e]);
    } else if k == sir.E_CALL || k == sir.E_BUILTIN || k == sir.E_CONSTRUCT {
        let as = g.h.eArgs[e];
        for a in as { walkExprTypes(ref g, a); }
    } else if k == sir.E_SELECT {
        walkExprTypes(ref g, g.h.eX[e]);
        walkExprTypes(ref g, g.h.eY[e]);
        walkExprTypes(ref g, g.h.eZ[e]);
    } else if k == sir.E_BUFELEM {
        walkExprTypes(ref g, g.h.eY[e]);
    }
}

// hlslMake writes make_S, HLSL's stand-in for a struct constructor.
fn hlslMake(ref TextGen g, int s) {
    let n = getStr(g, g.snames, s);
    var ps = List<str>();
    let fs = g.h.tFields[s];
    var i = 0;
    for f in fs {
        ref ps.push(decl(ref g, g.h.fdType[f], "a{i}"));
        i += 1;
    }
    ref g.out.write("{n} make_{n}({joinStrs(ps, ", ")}) \{\n    {n} r;\n");
    i = 0;
    for f in fs {
        ref g.out.write("    r.{ident(g.h.fdName[f])} = a{i};\n");
        i += 1;
    }
    ref g.out.write("    return r;\n}\n");
}

fn joinStrs(view List<str> xs, view str sep) : str {
    var b = StrBuf.new();
    var i = 0;
    for x in xs {
        if i > 0 { ref b.write(sep); }
        ref b.write(x);
        i += 1;
    }
    b.str()
}

fn pad(ref TextGen g, int to, ref int cur, ref int npad) {
    if to <= cur { return; }
    if g.hlsl {
        while cur < to {
            ref g.out.write("    uint bi_pad{npad};\n");
            npad += 1;
            cur += 4;
        }
    } else {
        ref g.out.write("    char bi_pad{npad}[{to - cur}];\n");
        npad += 1;
    }
    cur = to;
}

// layoutStruct writes S_layout, the struct with S's exact CPU layout, and
// the conversions between the two.
fn layoutStruct(ref TextGen g, int s) {
    let n = getStr(g, g.snames, s);
    let ln = "{n}_layout";
    ref g.out.write("\nstruct {ln} \{\n");
    var cur = 0;
    var npad = 0;
    let fs = g.h.tFields[s];
    for f in fs {
        pad(ref g, g.h.fdOffset[f], ref cur, ref npad);
        let fname = ident(g.h.fdName[f]);
        let ft = g.h.fdType[f];
        let k = g.h.tKind[ft];
        if k == sir.TK_VECTOR {
            let tn = typeName(ref g, ft);
            if g.hlsl { ref g.out.write("    {tn} {fname};\n"); } else { ref g.out.write("    packed_{tn} {fname};\n"); }
            cur += 4 * g.h.tN[ft];
        } else if k == sir.TK_MATRIX {
            ref g.out.write("    packed_float4 {fname}[4];\n");
            cur += 64;
        } else if k == sir.TK_ARRAY {
            let cols = if g.h.tKind[g.h.tElem[ft]] == sir.TK_MATRIX { 4 } else { 1 };
            ref g.out.write("    packed_float4 {fname}[{g.h.tN[ft] * cols}];\n");
            cur += 16 * g.h.tN[ft] * cols;
        } else {
            ref g.out.write("    {typeName(ref g, ft)} {fname};\n");
            cur += 4;
        }
    }
    pad(ref g, g.h.tSize[s], ref cur, ref npad);
    ref g.out.write("};\n");
    // conversions
    ref g.out.write("{static(g)}{n} {n}_from({ln} x) \{\n    {n} r;\n");
    for f in fs {
        let fname = ident(g.h.fdName[f]);
        let ft = g.h.fdType[f];
        let k = g.h.tKind[ft];
        if k == sir.TK_MATRIX {
            ref g.out.write("    r.{fname} = float4x4(x.{fname}[0], x.{fname}[1], x.{fname}[2], x.{fname}[3]);\n");
        } else if k == sir.TK_ARRAY {
            var i = 0;
            while i < g.h.tN[ft] {
                if g.h.tKind[g.h.tElem[ft]] == sir.TK_MATRIX {
                    ref g.out.write("    r.{fname}[{i}] = float4x4(x.{fname}[{4 * i}], x.{fname}[{4 * i + 1}], x.{fname}[{4 * i + 2}], x.{fname}[{4 * i + 3}]);\n");
                } else {
                    ref g.out.write("    r.{fname}[{i}] = {typeName(ref g, g.h.tElem[ft])}(x.{fname}[{i}]);\n");
                }
                i += 1;
            }
        } else if k == sir.TK_VECTOR {
            ref g.out.write("    r.{fname} = {typeName(ref g, ft)}(x.{fname});\n");
        } else {
            ref g.out.write("    r.{fname} = x.{fname};\n");
        }
    }
    ref g.out.write("    return r;\n}\n");
    if (layOf(g, s) & 2) == 0 { return; }
    ref g.out.write("{static(g)}{ln} {n}_to({n} x) \{\n    {ln} r;\n");
    var i = 0;
    while i < npad && g.hlsl {
        ref g.out.write("    r.bi_pad{i} = 0u;\n");
        i += 1;
    }
    for f in fs {
        let fname = ident(g.h.fdName[f]);
        let k = g.h.tKind[g.h.fdType[f]];
        if k == sir.TK_MATRIX || k == sir.TK_ARRAY {
            fail(ref g, "{g.h.tName[s]}: a {g.h.typeStr(g.h.fdType[f])} in a storage buffer element");
            return;
        }
        ref g.out.write("    r.{fname} = x.{fname};\n");
    }
    ref g.out.write("    return r;\n}\n");
}

fn static(view TextGen g) : str { if g.hlsl { "" } else { "static " } }

fn packoffset(int off) : str {
    let c = off / 16;
    let comp = (off % 16) / 4;
    if comp == 0 { return "c{c}"; }
    let x = match comp { 1 => "y", 2 => "z", _ => "w" };
    "c{c}.{x}"
}

fn hlslResources(ref TextGen g) {
    ref g.out.write("\n");
    var pi = 0;
    while pi < g.m.pKind.len() {
        let v = g.m.pVar[pi];
        let k = g.m.pKind[pi];
        let name = unique(ref g, ident(g.h.vName[v]));
        let vt = g.h.vT[v];
        if k == sir.P_UNIFORM {
            ref g.out.write("cbuffer {name}_block : register(b{g.m.bHLSL[pi]}) \{\n");
            let fs = g.h.tFields[vt];
            for f in fs {
                var t = decl(ref g, g.h.fdType[f], "{name}_{ident(g.h.fdName[f])}");
                if isMatrixish(g, g.h.fdType[f]) { t = "column_major {t}"; }
                ref g.out.write("    {t} : packoffset({packoffset(g.h.fdOffset[f])});\n");
            }
            ref g.out.write("};\n");
            putStr(ref g.strs, ref g.cbuf, v, name);
        } else if k == sir.P_TEXTURE {
            ref g.out.write("{typeName(ref g, vt)} {name} : register(t{g.m.bHLSL[pi]});\n");
            putStr(ref g.strs, ref g.global, v, name);
        } else if k == sir.P_IMAGE {
            ref g.out.write("{typeName(ref g, vt)} {name} : register(u{g.m.bHLSL[pi]});\n");
            putStr(ref g.strs, ref g.global, v, name);
        } else if k == sir.P_SAMPLER {
            ref g.out.write("{typeName(ref g, vt)} {name} : register(s{g.m.bHLSL[pi]});\n");
            putStr(ref g.strs, ref g.global, v, name);
        } else if k == sir.P_STORAGE {
            let el = storageElem(ref g, vt);
            if g.h.tRO[vt] {
                ref g.out.write("StructuredBuffer<{el}> {name} : register(t{g.m.bHLSL[pi]});\n");
            } else {
                ref g.out.write("RWStructuredBuffer<{el}> {name} : register(u{g.m.bHLSL[pi]});\n");
            }
            putStr(ref g.strs, ref g.global, v, name);
        }
        pi += 1;
    }
}

fn isMatrixish(view TextGen g, int t) : bool {
    let k = g.h.tKind[t];
    if k == sir.TK_MATRIX { return true; }
    if k == sir.TK_ARRAY { return isMatrixish(g, g.h.tElem[t]); }
    false
}

fn storageElem(ref TextGen g, int bt) : str {
    let el = g.h.tElem[bt];
    if g.h.tKind[el] == sir.TK_STRUCT { return "{getStr(g, g.snames, el)}_layout"; }
    typeName(ref g, el)
}

// ---------------------------------------------------------------- functions

fn params(ref TextGen g, int f, bool main) : str {
    var ps = List<str>();
    let fps = g.h.fnParams[f];
    for p in fps {
        let pt = g.h.vT[p];
        if main && g.hlsl && g.h.isResource(pt) { continue; }
        if main && aliased(g, p) {
            if !g.hlsl { ref ps.push("constant {getStr(g, g.snames, pt)}_layout& {varName(ref g, p)}_block"); }
            continue;
        }
        if g.h.tKind[pt] == sir.TK_BUFFER {
            let q = if g.h.tRO[pt] { "const device " } else { "device " };
            let el = storageElem(ref g, pt);
            ref ps.push("{q}{el}* {varName(ref g, p)}");
            continue;
        }
        ref ps.push(decl(ref g, pt, varName(ref g, p)));
    }
    if !main && !g.hlsl {
        for x in mslExtraParams(ref g) { ref ps.push(x); }
    }
    joinStrs(ps, ", ")
}

fn function(ref TextGen g, int f, bool main) {
    g.body = StrBuf.new();
    g.main = main;
    g.ind = 1;
    let fps = g.h.fnParams[f];
    for p in fps { varName(ref g, p); }
    let body = g.h.fnBody[f];
    stmts(ref g, body);
    let ret = g.h.fnRet[f];
    if g.h.tKind[ret] == sir.TK_ARRAY && g.hlsl {
        fail(ref g, "HLSL functions can't return arrays ({g.h.fnName[f]} returns {g.h.typeStr(ret)})");
        return;
    }
    let rt = typeName(ref g, ret);
    let fname = getStr(g, g.fnames, f);
    let ps = params(ref g, f, main);
    ref g.out.write("\n{static(g)}{rt} {fname}({ps}) \{\n");
    ref g.out.write(g.body.str());
    ref g.out.write("}\n");
    g.body = StrBuf.new();
}

// ---------------------------------------------------------------- statements

fn stmts(ref TextGen g, view List<int> list) {
    for s in list {
        if g.err != "" { return; }
        stmt(ref g, s);
    }
}

fn block(ref TextGen g, view List<int> list) {
    g.ind += 1;
    stmts(ref g, list);
    g.ind -= 1;
}

fn stmt(ref TextGen g, int st) {
    let k = g.h.sKind[st];
    if k == sir.S_LOCAL {
        let v = g.h.sVar[st];
        let n = varName(ref g, v);
        let init = g.h.sX[st];
        if init < 0 {
            // zeroed, as Bismuth's locals are
            let t = g.h.vT[v];
            let d = decl(ref g, t, n);
            if !g.hlsl {
                line(ref g, "{d} = \{\};");
            } else if g.h.tKind[t] == sir.TK_ARRAY {
                line(ref g, "{d};");
                let et = g.h.tElem[t];
                if g.h.tKind[et] != sir.TK_ARRAY {
                    line(ref g, "[unroll] for (int bi_z = 0; bi_z < {g.h.tN[t]}; bi_z++) \{ {n}[bi_z] = ({typeName(ref g, et)})0; \}");
                }
            } else {
                line(ref g, "{d} = ({typeName(ref g, t)})0;");
            }
            return;
        }
        if g.h.eKind[init] == sir.E_CONSTRUCT && g.hlsl && g.h.tKind[g.h.eT[init]] == sir.TK_ARRAY {
            let ini = arrayInit(ref g, init);
            flush(ref g);
            let d = decl(ref g, g.h.vT[v], n);
            line(ref g, "{d} = {ini};");
            return;
        }
        let x = expr(ref g, init);
        flush(ref g);
        let d = decl(ref g, g.h.vT[v], n);
        line(ref g, "{d} = {x};");
    } else if k == sir.S_ASSIGN {
        let r = expr(ref g, g.h.sY[st]);
        let l = place(ref g, g.h.sX[st], true, r);
        flush(ref g);
        line(ref g, l);
    } else if k == sir.S_EVAL {
        let x = expr(ref g, g.h.sX[st]);
        flush(ref g);
        line(ref g, "{x};");
    } else if k == sir.S_IF {
        let c = expr(ref g, g.h.sX[st]);
        flush(ref g);
        line(ref g, "if ({c}) \{");
        let a = g.h.sL1[st];
        block(ref g, a);
        let b = g.h.sL2[st];
        if b.len() > 0 {
            line(ref g, "} else \{");
            block(ref g, b);
        }
        line(ref g, "}");
    } else if k == sir.S_LOOP {
        line(ref g, "for (;;) \{");
        g.ind += 1;
        if g.h.sX[st] >= 0 {
            let c = expr(ref g, g.h.sX[st]);
            flush(ref g);
            line(ref g, "if (!({c})) \{ break; }");
        }
        let cont = g.h.sL2[st];
        ref g.conts.push(cont);
        let body = g.h.sL1[st];
        stmts(ref g, body);
        ref g.conts.pop();
        stmts(ref g, cont);
        g.ind -= 1;
        line(ref g, "}");
    } else if k == sir.S_BREAK {
        line(ref g, "break;");
    } else if k == sir.S_CONTINUE {
        let cont = g.conts[g.conts.len() - 1];
        stmts(ref g, cont);
        line(ref g, "continue;");
    } else if k == sir.S_RETURN {
        if g.h.sX[st] < 0 {
            line(ref g, "return;");
            return;
        }
        let x = expr(ref g, g.h.sX[st]);
        flush(ref g);
        line(ref g, "return {x};");
    } else if k == sir.S_DISCARD {
        if g.hlsl { line(ref g, "discard;"); } else { line(ref g, "discard_fragment();"); }
    }
}

// rootBuf returns the storage buffer element a place is rooted at, or -1.
fn rootBuf(view TextGen g, int e) : int {
    let k = g.h.eKind[e];
    if k == sir.E_BUFELEM { return e; }
    if k == sir.E_MEMBER || k == sir.E_INDEX { return rootBuf(g, g.h.eX[e]); }
    -1
}

// place renders the assignment of the rendered value r to the place e.
fn place(ref TextGen g, int e, bool assign, view str r) : str {
    let be = rootBuf(g, e);
    if be >= 0 && assign && g.h.eKind[e] == sir.E_BUFELEM {
        let bt = ref g.h.exprType(be);
        if g.h.tKind[bt] == sir.TK_STRUCT {
            let b = bufElem(ref g, be);
            return "{b} = {getStr(g, g.snames, bt)}_to({r});";
        }
    }
    let l = lvalue(ref g, e);
    "{l} = {r};"
}

fn lvalue(ref TextGen g, int e) : str {
    let k = g.h.eKind[e];
    if k == sir.E_REF { return varName(ref g, g.h.eVar[e]); }
    if k == sir.E_BUFELEM { return bufElem(ref g, e); }
    if k == sir.E_MEMBER || k == sir.E_INDEX {
        if g.hlsl {
            let s = matElem(ref g, e, true);
            if g.outOk { return s; }
        }
        return access(ref g, e, true);
    }
    fail(ref g, "expression is not a place");
    ""
}

fn bufElem(ref TextGen g, int e) : str {
    let b = varName(ref g, g.h.eVar[e]);
    let i = expr(ref g, g.h.eY[e]);
    "{b}[{i}]"
}

fn comp(int i) : str {
    match i {
        0 => "x",
        1 => "y",
        2 => "z",
        _ => "w",
    }
}

// access renders a member or element access, as a place or a value.
fn access(ref TextGen g, int e, bool place) : str {
    let x = g.h.eX[e];
    var idx = "";
    let xt = ref g.h.exprType(x);
    if !place {
        // a field of a block read in place, or an element of one of its arrays
        if g.h.eKind[e] == sir.E_MEMBER && g.h.eKind[x] == sir.E_REF && aliased(g, g.h.eVar[x]) && g.h.tKind[xt] == sir.TK_STRUCT {
            return aliasedField(ref g, g.h.eVar[x], g.h.eI[e]);
        }
        if g.h.eKind[e] == sir.E_INDEX && g.h.eKind[x] == sir.E_MEMBER && g.h.tKind[xt] == sir.TK_ARRAY {
            let xx = g.h.eX[x];
            if g.h.eKind[xx] == sir.E_REF && aliased(g, g.h.eVar[xx]) {
                let i = expr(ref g, g.h.eY[e]);
                return aliasedElem(ref g, g.h.eVar[xx], g.h.eI[x], i);
            }
        }
    }
    if g.h.eKind[e] == sir.E_MEMBER {
        idx = "{g.h.eI[e]}";
        if g.h.tKind[xt] == sir.TK_STRUCT {
            let s = sub(ref g, x, place);
            return "{s}.{ident(g.h.fdName[g.h.tFields[xt][g.h.eI[e]]])}";
        }
        if g.h.tKind[xt] == sir.TK_VECTOR {
            let s = sub(ref g, x, place);
            return "{s}.{comp(g.h.eI[e])}";
        }
    } else {
        idx = expr(ref g, g.h.eY[e]);
        if g.h.tKind[xt] != sir.TK_MATRIX {
            let s = sub(ref g, x, place);
            return "{s}[{idx}]";
        }
    }
    // x is a matrix: e is a column
    if !g.hlsl {
        let s = sub(ref g, x, place);
        return "{s}[{idx}]";
    }
    if place {
        fail(ref g, "HLSL: assigning a whole matrix column");
        return "";
    }
    let s = expr(ref g, x);
    "transpose({s})[{idx}]"
}

fn sub(ref TextGen g, int x, bool place) : str {
    if place { return lvalue(ref g, x); }
    expr(ref g, x)
}

// matElem renders element (col, row) of a matrix access chain, which HLSL
// writes as m[row][col]; outOk says whether e is one.
fn matElem(ref TextGen g, int e, bool place) : str {
    g.outOk = false;
    let k = g.h.eKind[e];
    if k != sir.E_MEMBER && k != sir.E_INDEX { return ""; }
    let outer = g.h.eX[e];
    var row = "";
    if k == sir.E_MEMBER { row = "{g.h.eI[e]}"; } else { row = expr(ref g, g.h.eY[e]); }
    let ot = ref g.h.exprType(outer);
    if g.h.tKind[ot] != sir.TK_VECTOR { return ""; }
    let ok = g.h.eKind[outer];
    if ok != sir.E_MEMBER && ok != sir.E_INDEX { return ""; }
    let m = g.h.eX[outer];
    var col = "";
    if ok == sir.E_MEMBER { col = "{g.h.eI[outer]}"; } else { col = expr(ref g, g.h.eY[outer]); }
    let mt = ref g.h.exprType(m);
    if g.h.tKind[mt] != sir.TK_MATRIX { return ""; }
    let s = sub(ref g, m, place);
    g.outOk = true;
    "{s}[{row}][{col}]"
}

// ---------------------------------------------------------------- expressions

// pure reports whether evaluating e can't fail or have effects.
fn pure(view TextGen g, int e) : bool {
    if e < 0 { return true; }
    let k = g.h.eKind[e];
    if k == sir.E_CALL || k == sir.E_INDEX || k == sir.E_BUFELEM { return false; }
    if k == sir.E_BUILTIN && sir.hasEffect(g.h.eI[e]) { return false; }
    if k == sir.E_MEMBER || k == sir.E_SWIZZLE || k == sir.E_UNARY || k == sir.E_CONVERT { return pure(g, g.h.eX[e]); }
    if k == sir.E_BINARY { return pure(g, g.h.eX[e]) && pure(g, g.h.eY[e]); }
    if k == sir.E_BUILTIN || k == sir.E_CONSTRUCT {
        for a in g.h.eArgs[e] {
            if !pure(g, a) { return false; }
        }
        return true;
    }
    if k == sir.E_SELECT { return pure(g, g.h.eX[e]) && pure(g, g.h.eY[e]) && pure(g, g.h.eZ[e]); }
    true
}

fn expr(ref TextGen g, int e) : str {
    if g.err != "" { return ""; }
    let k = g.h.eKind[e];
    if k == sir.E_CONST { return constant(g, g.h.eT[e], g.h.eBits[e]); }
    if k == sir.E_REF {
        let v = g.h.eVar[e];
        if aliased(g, v) {
            // the whole block as a value (a copy only here)
            let vt = g.h.vT[v];
            if !g.hlsl { return "{getStr(g, g.snames, vt)}_from({varName(ref g, v)}_block)"; }
            var parts = List<str>();
            let fs = g.h.tFields[vt];
            for f in fs { ref parts.push("{getStr(g, g.cbuf, v)}_{ident(g.h.fdName[f])}"); }
            return structOf(g, vt, parts);
        }
        return varName(ref g, v);
    }
    if k == sir.E_BUFELEM {
        let s = bufElem(ref g, e);
        let t = ref g.h.exprType(e);
        if g.h.tKind[t] == sir.TK_STRUCT { return "{getStr(g, g.snames, t)}_from({s})"; }
        return s;
    }
    if k == sir.E_MEMBER || k == sir.E_INDEX {
        if g.hlsl {
            let s = matElem(ref g, e, false);
            if g.outOk { return s; }
        }
        let s = access(ref g, e, false);
        if rootBuf(g, e) >= 0 && !g.hlsl {
            let vt = ref g.h.exprType(e);
            if g.h.tKind[vt] == sir.TK_VECTOR { return "{typeName(ref g, vt)}({s})"; }
        }
        return s;
    }
    if k == sir.E_SWIZZLE {
        var c = StrBuf.new();
        for i in g.h.eArgs[e] { ref c.write(comp(i)); }
        let x = expr(ref g, g.h.eX[e]);
        return "({x}).{c.str()}";
    }
    if k == sir.E_UNARY {
        let x = expr(ref g, g.h.eX[e]);
        return "({g.h.eOp[e]}{x})";
    }
    if k == sir.E_BINARY { return binary(ref g, e); }
    if k == sir.E_CALL {
        var args = List<str>();
        let as = g.h.eArgs[e];
        for a in as { ref args.push(expr(ref g, a)); }
        if !g.hlsl {
            for x in mslExtraArgs(ref g) { ref args.push(x); }
        }
        return "{getStr(g, g.fnames, g.h.eFn[e])}({joinStrs(args, ", ")})";
    }
    if k == sir.E_BUILTIN { return builtin(ref g, e); }
    if k == sir.E_CONSTRUCT { return construct(ref g, e); }
    if k == sir.E_CONVERT {
        let tn = typeName(ref g, g.h.eT[e]);
        let x = expr(ref g, g.h.eX[e]);
        if g.hlsl { return "(({tn})({x}))"; }
        return "{tn}({x})";
    }
    if k == sir.E_SELECT {
        let c = expr(ref g, g.h.eX[e]);
        let a = g.h.eY[e];
        let b = g.h.eZ[e];
        if !g.hlsl || (pure(g, a) && pure(g, b)) {
            let xa = expr(ref g, a);
            let xb = expr(ref g, b);
            return "({c} ? {xa} : {xb})";
        }
        let t = ref g.h.exprType(e);
        return hoistIf(ref g, t, c, a, b);
    }
    fail(ref g, "expression");
    ""
}

// hoistIf evaluates c ? a : b as statements (HLSL evaluates both sides of ?:).
fn hoistIf(ref TextGen g, int t, view str c, int a, int b) : str {
    let t0 = tmp(ref g);
    let d = decl(ref g, t, t0);
    preLine(ref g, "{d};");
    preLine(ref g, "if ({c}) \{");
    var side = 0;
    while side < 2 {
        let saved = g.pre;
        g.pre = List<str>();
        g.ind += 1;
        let x = expr(ref g, if side == 0 { a } else { b });
        preLine(ref g, "{t0} = {x};");
        g.ind -= 1;
        let inner = g.pre;
        g.pre = saved;
        for l in inner { ref g.pre.push(l); }
        if side == 0 { preLine(ref g, "} else \{"); }
        side += 1;
    }
    preLine(ref g, "}");
    t0
}

fn constant(view TextGen g, int sc, int bits) : str {
    if sc == sir.TBOOL { return if bits != 0 { "true" } else { "false" }; }
    if sc == sir.TINT {
        var i = bits & 4294967295;
        if i >= 2147483648 { i -= 4294967296; }
        if i == -2147483648 { return "(-2147483647 - 1)"; }
        if i < 0 { return "({i})"; }
        return "{i}";
    }
    if sc == sir.TUINT { return "{bits & 4294967295}u"; }
    let exp = (bits >> 23) & 255;
    if exp == 255 {
        let hx = hex8(bits & 4294967295);
        if g.hlsl { return "asfloat(0x{hx}u)"; }
        return "as_type<float>(0x{hx}u)";
    }
    var s = util.formatFloat32G(bits & 4294967295);
    if !hasAnyByte(s, ".eEn") { s = "{s}.0"; }
    if (bits & 2147483648) != 0 && (bits & 2147483647) != 0 { return "({s})"; }
    s
}

fn hexDigit(int d) : str {
    match d {
        10 => "a", 11 => "b", 12 => "c", 13 => "d", 14 => "e", 15 => "f",
        _ => "{d}",
    }
}

fn hex8(int v) : str {
    var b = StrBuf.new();
    var sh = 28;
    while sh >= 0 {
        ref b.write(hexDigit((v >> sh) & 15));
        sh -= 4;
    }
    b.str()
}

fn hasAnyByte(view str s, view str chars) : bool {
    let bs = s.bytes();
    let cs = chars.bytes();
    for b in bs {
        for c in cs {
            if b == c { return true; }
        }
    }
    false
}

fn binary(ref TextGen g, int e) : str {
    var op = g.h.eOp[e];
    let l = g.h.eX[e];
    let r = g.h.eY[e];
    let lt = ref g.h.exprType(l);
    let sc = g.h.scalarOf(lt);
    if g.h.tKind[lt] == sir.TK_MATRIX && op == "*" && g.hlsl {
        let xl = expr(ref g, l);
        let xr = expr(ref g, r);
        return "mul({xl}, {xr})";
    }
    if (op == "&&" || op == "||") && g.hlsl && !pure(g, r) {
        let xl = expr(ref g, l);
        if op == "&&" {
            let f = ref g.h.cnst(sir.TBOOL, 0);
            return hoistIf(ref g, sir.TBOOL, xl, r, f);
        }
        let t = ref g.h.cnst(sir.TBOOL, 1);
        return hoistIf(ref g, sir.TBOOL, xl, t, r);
    }
    if sc == sir.TBOOL {
        if op == "&" { op = "&&"; } else if op == "|" { op = "||"; } else if op == "^" { op = "!="; }
    }
    if op == "%" && sc == sir.TFLOAT {
        let xl = expr(ref g, l);
        let xr = expr(ref g, r);
        return "fmod({xl}, {xr})";
    }
    let xl = expr(ref g, l);
    let xr = expr(ref g, r);
    "({xl} {op} {xr})"
}

fn construct(ref TextGen g, int e) : str {
    var args = List<str>();
    let as = g.h.eArgs[e];
    for a in as { ref args.push(expr(ref g, a)); }
    let t = g.h.eT[e];
    let k = g.h.tKind[t];
    if k == sir.TK_VECTOR {
        if as.len() == 1 {
            let at = ref g.h.exprType(as[0]);
            if g.h.tKind[at] == sir.TK_SCALAR && g.hlsl { return "(({typeName(ref g, t)})({args[0]}))"; }
        }
        return "{typeName(ref g, t)}({joinStrs(args, ", ")})";
    }
    if k == sir.TK_MATRIX {
        if args.len() != g.h.tN[t] {
            fail(ref g, "a matrix is built from {g.h.tN[t]} columns");
            return "";
        }
        if g.hlsl { return "transpose(float4x4({joinStrs(args, ", ")}))"; }
        return "float4x4({joinStrs(args, ", ")})";
    }
    if k == sir.TK_STRUCT {
        if g.hlsl { return "make_{typeName(ref g, t)}({joinStrs(args, ", ")})"; }
        return "{typeName(ref g, t)}\{{joinStrs(args, ", ")}}";
    }
    if k == sir.TK_ARRAY {
        if g.hlsl {
            let t0 = tmp(ref g);
            let d = decl(ref g, t, t0);
            preLine(ref g, "{d} = {arrayInitArgs(args)};");
            return t0;
        }
        return "{typeName(ref g, t)}\{{joinStrs(args, ", ")}}";
    }
    fail(ref g, "construct {g.h.typeStr(t)}");
    ""
}

fn arrayInit(ref TextGen g, int c) : str {
    var args = List<str>();
    let as = g.h.eArgs[c];
    for a in as { ref args.push(expr(ref g, a)); }
    arrayInitArgs(args)
}

// arrayTexture reads a Texture2DArray: args are the texture, the
// sampler (not for load), the coordinate, the layer and a level.
fn arrayTexture(ref TextGen g, int op, view List<str> args, bool frag) : str {
    if op == sir.B_LOAD {
        if g.hlsl { return "{args[0]}.Load(int4({args[1]}, {args[2]}, 0))"; }
        return "{args[0]}.read(uint2({args[1]}), uint({args[2]}))";
    }
    let level = op == sir.B_SAMPLELEVEL ? args[4] : "0.0";
    if g.hlsl {
        let c = "float3({args[2]}, float({args[3]}))";
        if op == sir.B_SAMPLE && frag { return "{args[0]}.Sample({args[1]}, {c})"; }
        return "{args[0]}.SampleLevel({args[1]}, {c}, {level})";
    }
    if op == sir.B_SAMPLE && frag { return "{args[0]}.sample({args[1]}, {args[2]}, uint({args[3]}))"; }
    "{args[0]}.sample({args[1]}, {args[2]}, uint({args[3]}), level({level}))"
}

fn arrayInitArgs(view List<str> args) : str { "\{{joinStrs(args, ", ")}}" }

// storageImage renders a StorageImage2D's size, load, store or atomicAdd,
// and a storage buffer's atomicAdd: args are the image (or the buffer
// element), the coordinate and the texel (or the value). HLSL's
// InterlockedAdd gives the value before through an out parameter, so it
// is a statement ahead of the one using it. Metal's texture atomics take
// MSL 3.1 (macOS 14).
fn storageImage(ref TextGen g, int e, view List<str> args) : str {
    let op = g.h.eI[e];
    let t = g.h.eT[e];
    if op == sir.B_BUFATOMICADD {
        let tn = typeName(ref g, t);
        if g.hlsl {
            let r = tmp(ref g);
            preLine(ref g, "{tn} {r};");
            preLine(ref g, "InterlockedAdd({args[0]}, {args[1]}, {r});");
            return r;
        }
        return "atomic_fetch_add_explicit((device atomic_{tn}*)&{args[0]}, {args[1]}, memory_order_relaxed)";
    }
    let it = ref g.h.exprType(g.h.eArgs[e][0]);
    if op == sir.B_IMGSIZE {
        if g.hlsl {
            let w = tmp(ref g);
            let h = tmp(ref g);
            preLine(ref g, "uint {w}, {h};");
            preLine(ref g, "{args[0]}.GetDimensions({w}, {h});");
            return "int2(int({w}), int({h}))";
        }
        return "int2(int({args[0]}.get_width()), int({args[0]}.get_height()))";
    }
    let one = g.h.tN[it] == 1;
    if op == sir.B_IMGLOAD {
        if g.hlsl { return "{args[0]}[uint2({args[1]})]"; }
        return one ? "{args[0]}.read(uint2({args[1]})).x" : "{args[0]}.read(uint2({args[1]}))";
    }
    if op == sir.B_IMGSTORE {
        if g.hlsl { return "{args[0]}[uint2({args[1]})] = {args[2]}"; }
        return "{args[0]}.write({scalarName(g.h.tSc[it])}4({args[2]}), uint2({args[1]}))";
    }
    // B_IMGATOMICADD
    if g.hlsl {
        let r = tmp(ref g);
        preLine(ref g, "uint {r};");
        preLine(ref g, "InterlockedAdd({args[0]}[uint2({args[1]})], {args[2]}, {r});");
        return r;
    }
    "{args[0]}.atomic_fetch_add(uint2({args[1]}), {args[2]}).x"
}

fn builtin(ref TextGen g, int e) : str {
    let op = g.h.eI[e];
    let as = g.h.eArgs[e];
    var args = List<str>();
    if op != sir.B_TEXSIZE {
        for a in as { ref args.push(expr(ref g, a)); }
    }
    let frag = g.m.stage == sir.FRAGMENT;
    if op >= sir.B_IMGLOAD && op <= sir.B_BUFATOMICADD { return storageImage(ref g, e, args); }
    var variant = sir.TEX_2D;
    if op == sir.B_SAMPLE || op == sir.B_SAMPLELEVEL || op == sir.B_LOAD || op == sir.B_TEXSIZE {
        let tt = ref g.h.exprType(as[0]);
        variant = g.h.tN[tt];
    }
    if variant == sir.TEX_ARRAY && op != sir.B_TEXSIZE {
        return arrayTexture(ref g, op, args, frag);
    }
    let joined = joinStrs(args, ", ");
    if op == sir.B_ABS {
        let at = ref g.h.exprType(as[0]);
        if g.h.scalarOf(at) == sir.TUINT { return args[0]; }
    } else if op == sir.B_MIX {
        if g.hlsl { return "lerp({joined})"; }
    } else if op == sir.B_FRACT {
        if g.hlsl { return "frac({joined})"; }
    } else if op == sir.B_INVERSESQRT {
        return "rsqrt({joined})";
    } else if op == sir.B_DDX {
        if !g.hlsl { return "dfdx({joined})"; }
    } else if op == sir.B_DDY {
        if !g.hlsl { return "dfdy({joined})"; }
    } else if op == sir.B_SAMPLE {
        if g.hlsl {
            if frag { return "{args[0]}.Sample({args[1]}, {args[2]})"; }
            return "{args[0]}.SampleLevel({args[1]}, {args[2]}, 0.0)";
        }
        if frag { return "{args[0]}.sample({args[1]}, {args[2]})"; }
        return "{args[0]}.sample({args[1]}, {args[2]}, level(0.0))";
    } else if op == sir.B_SAMPLELEVEL {
        if g.hlsl { return "{args[0]}.SampleLevel({args[1]}, {args[2]}, {args[3]})"; }
        return "{args[0]}.sample({args[1]}, {args[2]}, level({args[3]}))";
    } else if op == sir.B_SAMPLECMP && frag {
        if g.hlsl { return "{args[0]}.SampleCmp({args[1]}, {args[2]}, {args[3]})"; }
        return "{args[0]}.sample_compare({args[1]}, {args[2]}, {args[3]})";
    } else if op == sir.B_SAMPLECMP || op == sir.B_SAMPLECMPLZ {
        if g.hlsl { return "{args[0]}.SampleCmpLevelZero({args[1]}, {args[2]}, {args[3]})"; }
        return "{args[0]}.sample_compare({args[1]}, {args[2]}, {args[3]}, level(0))";
    } else if op == sir.B_LOAD {
        if g.hlsl { return "{args[0]}.Load(int3({args[1]}, 0))"; }
        return "{args[0]}.read(uint2({args[1]}))";
    } else if op == sir.B_TEXSIZE && variant == sir.TEX_ARRAY {
        let t = expr(ref g, as[0]);
        if g.hlsl {
            let w = tmp(ref g);
            let h = tmp(ref g);
            let n = tmp(ref g);
            preLine(ref g, "uint {w}, {h}, {n};");
            preLine(ref g, "{t}.GetDimensions({w}, {h}, {n});");
            return "int3(int({w}), int({h}), int({n}))";
        }
        return "int3(int({t}.get_width()), int({t}.get_height()), int({t}.get_array_size()))";
    } else if op == sir.B_TEXSIZE {
        let t = expr(ref g, as[0]);
        if g.hlsl {
            let w = tmp(ref g);
            let h = tmp(ref g);
            preLine(ref g, "uint {w}, {h};");
            preLine(ref g, "{t}.GetDimensions({w}, {h});");
            return "int2(int({w}), int({h}))";
        }
        return "int2(int({t}.get_width()), int({t}.get_height()))";
    }
    "{sir.builtinName(op)}({joined})"
}

// ---------------------------------------------------------------- entry point

fn semantic(view TextGen g, view str hl, view str ms) : str {
    if g.hlsl { return " : {hl}"; }
    " {ms}"
}

fn builtinInfo(int b, int i) : str {
    let hl = match b {
        0 => "SV_VertexID", 1 => "SV_InstanceID", 2 => "SV_IsFrontFace", 3 => "SV_DispatchThreadID", 4 => "SV_GroupThreadID",
        5 => "SV_GroupID", _ => "SV_GroupIndex",
    };
    let ms = match b {
        0 => "[[vertex_id]]", 1 => "[[instance_id]]", 2 => "[[front_facing]]", 3 => "[[thread_position_in_grid]]",
        4 => "[[thread_position_in_threadgroup]]", 5 => "[[threadgroup_position_in_grid]]", _ => "[[thread_index_in_threadgroup]]",
    };
    let t = match b {
        0 => "uint", 1 => "uint", 2 => "bool", 6 => "uint", _ => "uint3",
    };
    if i == 0 { return hl; }
    if i == 1 { return ms; }
    t
}

fn entry(ref TextGen g) {
    g.body = StrBuf.new();
    g.ind = 1;
    let en = g.m.entryName();
    let inName = unique(ref g, "{en}_in");
    let outName = unique(ref g, "{en}_out");
    var inFields = List<str>();
    var params = List<str>();
    var args = List<str>();
    var loc = 0;
    var pi = 0;
    while pi < g.m.pKind.len() {
        let v = g.m.pVar[pi];
        let vt = g.h.vT[v];
        let pn = varName(ref g, v);
        let k = g.m.pKind[pi];
        if k == sir.P_VERTEX {
            var parts = List<str>();
            let fs = g.h.tFields[vt];
            for f in fs {
                let fname = "a{loc}";
                let d = decl(ref g, g.h.fdType[f], fname);
                ref inFields.push("{d}{semantic(g, "TEXCOORD{loc}", "[[attribute({loc})]]")}");
                ref parts.push("bi_in.{fname}");
                loc += 1;
            }
            let d = decl(ref g, vt, pn);
            line(ref g, "{d} = {structOf(g, vt, parts)};");
            ref args.push(pn);
        } else if k == sir.P_VARYINGS {
            let fields = varyings(ref g, vt, "bi_in", false);
            for f in fields { ref inFields.push(f); }
            let parts = g.outParts;
            let d = decl(ref g, vt, pn);
            line(ref g, "{d} = {structOf(g, vt, parts)};");
            ref args.push(pn);
        } else if k == sir.P_UNIFORM && g.m.pAlias[pi] {
            // read in place: HLSL's cbuffer is global; MSL hands the body the bound block
            if !g.hlsl {
                let sn = getStr(g, g.snames, vt);
                ref params.push("constant {sn}_layout& {pn}_block [[buffer({g.m.bMetal[pi]})]]");
                ref args.push("{pn}_block");
            }
        } else if k == sir.P_UNIFORM {
            if g.hlsl {
                var parts = List<str>();
                let fs = g.h.tFields[vt];
                for f in fs { ref parts.push("{getStr(g, g.cbuf, v)}_{ident(g.h.fdName[f])}"); }
                let d = decl(ref g, vt, pn);
                line(ref g, "{d} = {structOf(g, vt, parts)};");
                ref args.push(pn);
            } else {
                let sn = getStr(g, g.snames, vt);
                ref params.push("constant {sn}_layout& {pn}_block [[buffer({g.m.bMetal[pi]})]]");
                ref args.push("{sn}_from({pn}_block)");
            }
        } else if k == sir.P_TEXTURE {
            if !g.hlsl {
                ref params.push("{typeName(ref g, vt)} {pn} [[texture({g.m.bMetal[pi]})]]");
                ref args.push(pn);
            }
        } else if k == sir.P_IMAGE {
            if !g.hlsl {
                ref params.push("{typeName(ref g, vt)} {pn} [[texture({g.m.bMetal[pi]})]]");
                ref args.push(pn);
            }
        } else if k == sir.P_SAMPLER {
            if !g.hlsl {
                ref params.push("sampler {pn} [[sampler({g.m.bMetal[pi]})]]");
                ref args.push(pn);
            }
        } else if k == sir.P_STORAGE {
            if !g.hlsl {
                let q = if g.h.tRO[vt] { "const device" } else { "device" };
                let el = storageElem(ref g, vt);
                ref params.push("{q} {el}* {pn} [[buffer({g.m.bMetal[pi]})]]");
                ref args.push(pn);
            }
        } else if k == sir.P_BUILTIN {
            let b = g.m.pBuiltin[pi];
            let hl = builtinInfo(b, 0);
            let ms = builtinInfo(b, 1);
            let t = builtinInfo(b, 2);
            let raw = "bi_{sir.sanitize(sir.builtinVarName(b))}";
            let bvt = sir.builtinVarType(ref g.h, b);
            let conv = typeName(ref g, bvt);
            var src = raw;
            if g.m.stage == sir.COMPUTE || !g.hlsl {
                ref params.push("{t} {raw}{semantic(g, hl, ms)}");
            } else {
                ref inFields.push("{t} {raw}{semantic(g, hl, ms)}");
                src = "bi_in.{raw}";
            }
            if g.hlsl { ref args.push("(({conv})({src}))"); } else { ref args.push("{conv}({src})"); }
        }
        pi += 1;
    }
    // outputs
    var outFields = List<str>();
    var result = "";
    let out = g.m.out;
    let ok = g.h.tKind[out];
    if ok == sir.TK_STRUCT {
        if g.m.stage == sir.VERTEX {
            outFields = varyings(ref g, out, "", true);
        } else {
            var n = 0;
            let fs = g.h.tFields[out];
            for f in fs {
                if g.h.fdDepth[f] {
                    ref outFields.push("float {ident(g.h.fdName[f])}{semantic(g, "SV_Depth", "[[depth(any)]]")}");
                    continue;
                }
                let d = decl(ref g, g.h.fdType[f], ident(g.h.fdName[f]));
                ref outFields.push("{d}{semantic(g, "SV_Target{n}", "[[color({n})]]")}");
                n += 1;
            }
        }
        result = outName;
    } else if ok == sir.TK_VECTOR {
        result = "float4";
    } else {
        result = "void";
    }
    let call = "{getStr(g, g.fnames, g.m.main)}({joinStrs(args, ", ")})";
    if ok == sir.TK_STRUCT {
        let d = decl(ref g, out, "r");
        line(ref g, "{d} = {call};");
        line(ref g, "{outName} o;");
        let fs = g.h.tFields[out];
        for f in fs {
            let fname = ident(g.h.fdName[f]);
            line(ref g, "o.{fname} = r.{fname};");
        }
        line(ref g, "return o;");
    } else if ok == sir.TK_VECTOR {
        line(ref g, "return {call};");
    } else {
        line(ref g, "{call};");
    }
    // declarations
    if inFields.len() > 0 {
        ref g.out.write("\nstruct {inName} \{\n");
        for f in inFields { ref g.out.write("    {f};\n"); }
        ref g.out.write("};\n");
    }
    if outFields.len() > 0 {
        ref g.out.write("\nstruct {outName} \{\n");
        for f in outFields { ref g.out.write("    {f};\n"); }
        ref g.out.write("};\n");
    }
    var all = List<str>();
    if inFields.len() > 0 {
        if g.hlsl { ref all.push("{inName} bi_in"); } else { ref all.push("{inName} bi_in [[stage_in]]"); }
    }
    for p in params { ref all.push(p); }
    ref g.out.write("\n");
    let joined = joinStrs(all, ", ");
    if g.hlsl {
        if g.m.stage == sir.COMPUTE { ref g.out.write("[numthreads({g.m.wg0}, {g.m.wg1}, {g.m.wg2})]\n"); }
        if ok == sir.TK_VECTOR {
            ref g.out.write("{result} {en}({joined}) : SV_Target0 \{\n");
        } else {
            ref g.out.write("{result} {en}({joined}) \{\n");
        }
    } else {
        let kw = if g.m.stage == sir.VERTEX { "vertex" } else if g.m.stage == sir.FRAGMENT { "fragment" } else { "kernel" };
        ref g.out.write("{kw} {result} {en}({joined}) \{\n");
    }
    ref g.out.write(g.body.str());
    ref g.out.write("}\n");
}

// varyings returns the interface fields of a varyings struct and, in
// g.outParts for inputs, the expressions that read them from prefix.
fn varyings(ref TextGen g, int st, view str prefix, bool out) : List<str> {
    var fields = List<str>();
    var parts = List<str>();
    var n = 0;
    let fs = g.h.tFields[st];
    for f in fs {
        var fname = ident(g.h.fdName[f]);
        var sem = "";
        let ft = g.h.fdType[f];
        if g.h.fdPosition[f] {
            sem = if g.hlsl { " : SV_Position" } else { " [[position]]" };
        } else {
            let sc = g.h.scalarOf(ft);
            let flat = g.h.fdFlat[f] || (sc == sir.TINT || sc == sir.TUINT);
            if g.hlsl {
                sem = " : TEXCOORD{n}";
                if flat { fname = "nointerpolation {typeName(ref g, ft)} {fname}"; }
            } else {
                sem = " [[user(locn{n})";
                if flat { sem = "{sem}, flat"; }
                sem = "{sem}]]";
            }
            n += 1;
        }
        if fname.startsWith("nointerpolation ") {
            ref fields.push("{fname}{sem}");
        } else {
            let d = decl(ref g, ft, fname);
            ref fields.push("{d}{sem}");
        }
        ref parts.push("{prefix}.{ident(g.h.fdName[f])}");
    }
    g.outParts = parts;
    fields
}

fn structOf(view TextGen g, int st, view List<str> parts) : str {
    let sn = getStr(g, g.snames, st);
    if g.hlsl { return "make_{sn}({joinStrs(parts, ", ")})"; }
    "{sn}\{{joinStrs(parts, ", ")}}"
}
