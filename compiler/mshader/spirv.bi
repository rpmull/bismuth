// spirv: the SPIR-V emitter (a port of compiler/shader/spirv.go):
// SPIR-V 1.3 (Vulkan 1.1), logical addressing, GLSL450 memory model.
// Ids are handed out in the order Go's emitter does, so the binary is
// byte-identical.

import util;
import mshader.sir;

const OP_NAME = 5;
const OP_MEMBERNAME = 6;
const OP_EXTINSTIMPORT = 11;
const OP_EXTINST = 12;
const OP_MEMORYMODEL = 14;
const OP_ENTRYPOINT = 15;
const OP_EXECUTIONMODE = 16;
const OP_CAPABILITY = 17;
const OP_TYPEVOID = 19;
const OP_TYPEBOOL = 20;
const OP_TYPEINT = 21;
const OP_TYPEFLOAT = 22;
const OP_TYPEVECTOR = 23;
const OP_TYPEMATRIX = 24;
const OP_TYPEIMAGE = 25;
const OP_TYPESAMPLER = 26;
const OP_TYPESAMPLEDIMAGE = 27;
const OP_TYPEARRAY = 28;
const OP_TYPERUNTIMEARRAY = 29;
const OP_TYPESTRUCT = 30;
const OP_TYPEPOINTER = 32;
const OP_TYPEFUNCTION = 33;
const OP_CONSTANTTRUE = 41;
const OP_CONSTANTFALSE = 42;
const OP_CONSTANT = 43;
const OP_CONSTANTNULL = 46;
const OP_FUNCTION = 54;
const OP_FUNCTIONPARAMETER = 55;
const OP_FUNCTIONEND = 56;
const OP_FUNCTIONCALL = 57;
const OP_VARIABLE = 59;
const OP_LOAD = 61;
const OP_STORE = 62;
const OP_ACCESSCHAIN = 65;
const OP_DECORATE = 71;
const OP_MEMBERDECORATE = 72;
const OP_VECTOREXTRACTDYN = 77;
const OP_VECTORSHUFFLE = 79;
const OP_COMPOSITECONSTRUCT = 80;
const OP_COMPOSITEEXTRACT = 81;
const OP_COMPOSITEINSERT = 82;
const OP_TRANSPOSE = 84;
const OP_SAMPLEDIMAGE = 86;
const OP_IMAGESAMPLEIMPLICIT = 87;
const OP_IMAGESAMPLEEXPLICIT = 88;
const OP_IMAGESAMPLEDREFIMPLICIT = 89;
const OP_IMAGESAMPLEDREFEXPLICIT = 90;
const OP_IMAGETEXELPOINTER = 60;
const OP_IMAGEFETCH = 95;
const OP_IMAGEREAD = 98;
const OP_IMAGEWRITE = 99;
const OP_IMAGEQUERYSIZE = 104;
const OP_IMAGEQUERYSIZELOD = 103;
const OP_CONVERTFTOU = 109;
const OP_CONVERTFTOS = 110;
const OP_CONVERTSTOF = 111;
const OP_CONVERTUTOF = 112;
const OP_BITCAST = 124;
const OP_SNEGATE = 126;
const OP_FNEGATE = 127;
const OP_IADD = 128;
const OP_FADD = 129;
const OP_ISUB = 130;
const OP_FSUB = 131;
const OP_IMUL = 132;
const OP_FMUL = 133;
const OP_UDIV = 134;
const OP_SDIV = 135;
const OP_FDIV = 136;
const OP_UMOD = 137;
const OP_SREM = 138;
const OP_FREM = 140;
const OP_MATRIXTIMESVECTOR = 145;
const OP_MATRIXTIMESMATRIX = 146;
const OP_DOT = 148;
const OP_ANY = 154;
const OP_ALL = 155;
const OP_LOGICALEQUAL = 164;
const OP_LOGICALNOTEQUAL = 165;
const OP_LOGICALOR = 166;
const OP_LOGICALAND = 167;
const OP_LOGICALNOT = 168;
const OP_SELECT = 169;
const OP_IEQUAL = 170;
const OP_INOTEQUAL = 171;
const OP_UGREATERTHAN = 172;
const OP_SGREATERTHAN = 173;
const OP_UGREATERTHANEQUAL = 174;
const OP_SGREATERTHANEQUAL = 175;
const OP_ULESSTHAN = 176;
const OP_SLESSTHAN = 177;
const OP_ULESSTHANEQUAL = 178;
const OP_SLESSTHANEQUAL = 179;
const OP_FORDEQUAL = 180;
const OP_FUNORDNOTEQUAL = 183;
const OP_FORDLESSTHAN = 184;
const OP_FORDGREATERTHAN = 186;
const OP_FORDLESSTHANEQUAL = 188;
const OP_FORDGREATERTHANEQ = 190;
const OP_SHIFTRIGHTLOGICAL = 194;
const OP_SHIFTRIGHTARITH = 195;
const OP_SHIFTLEFTLOGICAL = 196;
const OP_BITWISEOR = 197;
const OP_BITWISEXOR = 198;
const OP_BITWISEAND = 199;
const OP_NOT = 200;
const OP_DPDX = 207;
const OP_DPDY = 208;
const OP_FWIDTH = 209;
const OP_CONTROLBARRIER = 224;
const OP_MEMORYBARRIER = 225;
const OP_ATOMICIADD = 234;
const OP_PHI = 245;
const OP_LOOPMERGE = 246;
const OP_SELECTIONMERGE = 247;
const OP_LABEL = 248;
const OP_BRANCH = 249;
const OP_BRANCHCONDITIONAL = 250;
const OP_KILL = 252;
const OP_RETURN = 253;
const OP_RETURNVALUE = 254;
const OP_UNREACHABLE = 255;

const SC_UNIFORMCONSTANT = 0;
const SC_INPUT = 1;
const SC_UNIFORM = 2;
const SC_OUTPUT = 3;
const SC_WORKGROUP = 4;
const SC_FUNCTION = 7;
const SC_IMAGE = 11;
const SC_STORAGEBUFFER = 12;

const DEC_BLOCK = 2;
const DEC_COLMAJOR = 5;
const DEC_ARRAYSTRIDE = 6;
const DEC_MATRIXSTRIDE = 7;
const DEC_BUILTIN = 11;
const DEC_FLAT = 14;
const DEC_NONWRITABLE = 24;
const DEC_LOCATION = 30;
const DEC_BINDING = 33;
const DEC_DESCRIPTORSET = 34;
const DEC_OFFSET = 35;

const BI_POSITION = 0;
const BI_FRAGCOORD = 15;
const BI_FRONTFACING = 17;
const BI_FRAGDEPTH = 22;
const BI_WORKGROUPID = 26;
const BI_LOCALINVOCATIONID = 27;
const BI_GLOBALINVOCATIONID = 28;
const BI_LOCALINVOCATIONIDX = 29;
const BI_VERTEXINDEX = 42;
const BI_INSTANCEINDEX = 43;

const GLSL_ROUND = 1;
const GLSL_TRUNC = 3;
const GLSL_FABS = 4;
const GLSL_SABS = 5;
const GLSL_FLOOR = 8;
const GLSL_CEIL = 9;
const GLSL_FRACT = 10;
const GLSL_SIN = 13;
const GLSL_COS = 14;
const GLSL_TAN = 15;
const GLSL_ASIN = 16;
const GLSL_ACOS = 17;
const GLSL_ATAN = 18;
const GLSL_ATAN2 = 25;
const GLSL_POW = 26;
const GLSL_EXP = 27;
const GLSL_LOG = 28;
const GLSL_EXP2 = 29;
const GLSL_LOG2 = 30;
const GLSL_SQRT = 31;
const GLSL_INVERSESQRT = 32;
const GLSL_FMIN = 37;
const GLSL_UMIN = 38;
const GLSL_SMIN = 39;
const GLSL_FMAX = 40;
const GLSL_UMAX = 41;
const GLSL_SMAX = 42;
const GLSL_FCLAMP = 43;
const GLSL_UCLAMP = 44;
const GLSL_SCLAMP = 45;
const GLSL_FMIX = 46;
const GLSL_STEP = 48;
const GLSL_SMOOTHSTEP = 49;
const GLSL_LENGTH = 66;
const GLSL_DISTANCE = 67;
const GLSL_CROSS = 68;
const GLSL_NORMALIZE = 69;
const GLSL_REFLECT = 71;

// words appends one instruction: its word count and opcode, then args.
fn wop(ref List<int> w, int code, view List<int> args) {
    ref w.push(((args.len() + 1) << 16) | code);
    for a in args { ref w.push(a & 4294967295); }
}

fn l1(int a) : List<int> {
    var r = List<int>();
    ref r.push(a);
    r
}

fn l2(int a, int b) : List<int> {
    var r = l1(a);
    ref r.push(b);
    r
}

fn l3(int a, int b, int c) : List<int> {
    var r = l2(a, b);
    ref r.push(c);
    r
}

fn l4(int a, int b, int c, int d) : List<int> {
    var r = l3(a, b, c);
    ref r.push(d);
    r
}

fn cat(List<int> a, view List<int> b) : List<int> {
    var r = a;
    for x in b { ref r.push(x); }
    r
}

// strWords packs a NUL-terminated string into little-endian words.
fn strWords(view str s) : List<int> {
    var b = s.bytes();
    ref b.push(u8(0));
    while b.len() % 4 != 0 { ref b.push(u8(0)); }
    var r = List<int>();
    var i = 0;
    while i < b.len() {
        ref r.push(int(b[i]) | (int(b[i + 1]) << 8) | (int(b[i + 2]) << 16) | (int(b[i + 3]) << 24));
        i += 4;
    }
    r
}

struct SpvPtr {
    int id;
    int sc;
    int t;
    bool layout;
}

fn sp(int id, int sc, int t, bool layout) : SpvPtr { SpvPtr { id: id, sc: sc, t: t, layout: layout } }

struct Spv {
    sir.Sh h;
    sir.Module m;
    int next;
    List<int> caps;
    List<int> header;
    List<int> entry;
    List<int> modes;
    List<int> debug;
    List<int> annot;
    List<int> types;
    List<int> funcs;
    int glsl;
    util.StrMap typeIDs;
    util.StrMap consts;
    util.IntMap funcIDs;
    List<int> ifaces;
    util.IntMap capSet;
    util.IntMap blocks;
    // the function being emitted
    List<int> code;
    List<int> vars;
    int cur;
    bool dead;
    int ret;
    bool main;
    List<int> loopMerge;
    List<int> loopCont;
    util.IntMap varPtr;     // var -> index into ptrs
    List<SpvPtr> ptrs;
    // the stage's uniform blocks (read in place) and storage buffers: module globals every
    // function names directly (stageGlobals), never a copy
    util.IntMap stageIdx;   // var -> index into stagePtr
    List<SpvPtr> stagePtr;
    // entry interface
    List<int> outVars;
    int posOut;
    bool depthReplacing;
    str err;
}

// emitSPIRV compiles m to a SPIR-V 1.3 module for Vulkan; the error, if
// any, is in errOut (and the result is empty).
fn emitSPIRV(ref sir.Sh h, view sir.Module m, ref str errOut) : List<u8> {
    var s = Spv {
        h: h, m: m, next: 1, caps: List<int>(), header: List<int>(), entry: List<int>(), modes: List<int>(), debug: List<int>(),
        annot: List<int>(), types: List<int>(), funcs: List<int>(), glsl: 0, typeIDs: util.StrMap.new(), consts: util.StrMap.new(),
        funcIDs: util.IntMap.new(), ifaces: List<int>(), capSet: util.IntMap.new(), blocks: util.IntMap.new(),
        code: List<int>(), vars: List<int>(), cur: 0, dead: false, ret: sir.TVOID, main: false, loopMerge: List<int>(),
        loopCont: List<int>(), varPtr: util.IntMap.new(), ptrs: List<SpvPtr>(), stageIdx: util.IntMap.new(), stagePtr: List<SpvPtr>(),
        outVars: List<int>(), posOut: 0,
        depthReplacing: false, err: "",
    };
    capability(ref s, 1);
    s.glsl = id(ref s);
    wop(ref s.header, OP_EXTINSTIMPORT, cat(l1(s.glsl), strWords("GLSL.std.450")));
    wop(ref s.header, OP_MEMORYMODEL, l2(0, 1));
    for f in m.funcs { ref s.funcIDs.put(f, id(ref s)); }
    ref s.funcIDs.put(m.main, id(ref s));
    stageGlobals(ref s);
    for f in m.funcs { function(ref s, f, false); }
    function(ref s, m.main, true);
    let model = if m.stage == sir.VERTEX { 0 } else if m.stage == sir.FRAGMENT { 4 } else { 5 };
    let mainID = s.funcIDs.get(m.main);
    var ep = l2(model, mainID);
    ep = cat(ep, strWords(m.entryName()));
    ep = cat(ep, s.ifaces);
    wop(ref s.entry, OP_ENTRYPOINT, ep);
    if m.stage == sir.FRAGMENT {
        wop(ref s.modes, OP_EXECUTIONMODE, l2(mainID, 7));
        if s.depthReplacing { wop(ref s.modes, OP_EXECUTIONMODE, l2(mainID, 12)); }
    } else if m.stage == sir.COMPUTE {
        wop(ref s.modes, OP_EXECUTIONMODE, cat(l3(mainID, 17, m.wg0), l2(m.wg1, m.wg2)));
    }
    h = s.h;
    if s.err != "" {
        errOut = s.err;
        return List<u8>();
    }
    var all = List<int>();
    ref all.push(119734787);
    ref all.push(66304);
    ref all.push(0);
    ref all.push(s.next);
    ref all.push(0);
    for w in s.caps { ref all.push(w); }
    for w in s.header { ref all.push(w); }
    for w in s.entry { ref all.push(w); }
    for w in s.modes { ref all.push(w); }
    for w in s.debug { ref all.push(w); }
    for w in s.annot { ref all.push(w); }
    for w in s.types { ref all.push(w); }
    for w in s.funcs { ref all.push(w); }
    var out = List<u8>.withCapacity(all.len() * 4);
    for w in all {
        ref out.push(u8(w & 255));
        ref out.push(u8((w >> 8) & 255));
        ref out.push(u8((w >> 16) & 255));
        ref out.push(u8((w >> 24) & 255));
    }
    out
}

fn fail(ref Spv s, str msg) {
    if s.err == "" { s.err = msg; }
}

fn id(ref Spv s) : int {
    s.next += 1;
    s.next - 1
}

fn capability(ref Spv s, int c) {
    if s.capSet.get(c) < 0 {
        ref s.capSet.put(c, 1);
        wop(ref s.caps, OP_CAPABILITY, l1(c));
    }
}

fn name(ref Spv s, int i, view str n) { wop(ref s.debug, OP_NAME, cat(l1(i), strWords(n))); }

fn memberName(ref Spv s, int i, int m, view str n) { wop(ref s.debug, OP_MEMBERNAME, cat(l2(i, m), strWords(n))); }

fn decorate(ref Spv s, int i, int d, view List<int> args) { wop(ref s.annot, OP_DECORATE, cat(l2(i, d), args)); }

fn memberDecorate(ref Spv s, int i, int m, int d, view List<int> args) { wop(ref s.annot, OP_MEMBERDECORATE, cat(l3(i, m, d), args)); }

// ---------------------------------------------------------------- types

fn typ(ref Spv s, int t) : int {
    let k = s.h.tKind[t];
    if k == sir.TK_VOID { return simpleType(ref s, "void", OP_TYPEVOID, List<int>()); }
    if k == sir.TK_SCALAR {
        let sc = s.h.tSc[t];
        if sc == sir.BOOL { return simpleType(ref s, "bool", OP_TYPEBOOL, List<int>()); }
        if sc == sir.INT { return simpleType(ref s, "int", OP_TYPEINT, l2(32, 1)); }
        if sc == sir.UINT { return simpleType(ref s, "uint", OP_TYPEINT, l2(32, 0)); }
        return simpleType(ref s, "float", OP_TYPEFLOAT, l1(32));
    }
    if k == sir.TK_VECTOR {
        let e = typ(ref s, s.h.tSc[t]);
        return simpleType(ref s, "v{s.h.tSc[t]}{s.h.tN[t]}", OP_TYPEVECTOR, l2(e, s.h.tN[t]));
    }
    if k == sir.TK_MATRIX {
        let col = ref s.h.column(t);
        let c = typ(ref s, col);
        let key = "m{s.h.tN[t]}";
        let have = s.typeIDs.get(key);
        if have >= 0 { return have; }
        let i = id(ref s);
        ref s.typeIDs.put(key, i);
        capability(ref s, 0);
        wop(ref s.types, OP_TYPEMATRIX, l3(i, c, s.h.tN[t]));
        return i;
    }
    if k == sir.TK_ARRAY {
        let e = typ(ref s, s.h.tElem[t]);
        let n = constInt(ref s, sir.TINT, s.h.tN[t]);
        return simpleType(ref s, "a{t}", OP_TYPEARRAY, l2(e, n));
    }
    if k == sir.TK_STRUCT {
        var ms = List<int>();
        let fs = s.h.tFields[t];
        for f in fs { ref ms.push(typ(ref s, s.h.fdType[f])); }
        let key = "s{t}";
        let have = s.typeIDs.get(key);
        if have >= 0 { return have; }
        let i = id(ref s);
        ref s.typeIDs.put(key, i);
        wop(ref s.types, OP_TYPESTRUCT, cat(l1(i), ms));
        name(ref s, i, sir.sanitize(s.h.tName[t]));
        var j = 0;
        for f in fs {
            memberName(ref s, i, j, s.h.fdName[f]);
            j += 1;
        }
        return i;
    }
    if k == sir.TK_TEXTURE {
        let f = typ(ref s, sir.TFLOAT);
        // sampled type, Dim 2D, Depth, Arrayed, MS, Sampled 1, format Unknown
        let v = s.h.tN[t];
        if v == sir.TEX_DEPTH { return simpleType(ref s, "image2ddepth", OP_TYPEIMAGE, cat(l4(f, 1, 1, 0), l3(0, 1, 0))); }
        if v == sir.TEX_CUBE { return simpleType(ref s, "imagecube", OP_TYPEIMAGE, cat(l4(f, 3, 0, 0), l3(0, 1, 0))); }
        if v == sir.TEX_ARRAY { return simpleType(ref s, "image2darray", OP_TYPEIMAGE, cat(l4(f, 1, 0, 1), l3(0, 1, 0))); }
        return simpleType(ref s, "image2d", OP_TYPEIMAGE, cat(l4(f, 1, 0, 0), l3(0, 1, 0)));
    }
    if k == sir.TK_SAMPLER { return simpleType(ref s, "sampler", OP_TYPESAMPLER, List<int>()); }
    if k == sir.TK_IMAGE {
        // a storage image: Sampled 2, format R32ui or R32f for one
        // component (what atomics need), Unknown for vec4 (written only:
        // the device's shaderStorageImageWriteWithoutFormat)
        let st = typ(ref s, s.h.tSc[t]);
        var fmt = 0;
        if s.h.tN[t] == 1 { fmt = s.h.tSc[t] == sir.UINT ? 33 : 3; } else { capability(ref s, 56); }
        return simpleType(ref s, "simage{s.h.tSc[t]}/{s.h.tN[t]}", OP_TYPEIMAGE, cat(l4(st, 1, 0, 0), l3(0, 2, fmt)));
    }
    fail(ref s, "shader: no SPIR-V type for {s.h.typeStr(t)}");
    0
}

// simpleType is cached(key, op(code, id, args...)).
fn simpleType(ref Spv s, view str key, int code, view List<int> args) : int {
    let have = s.typeIDs.get(key);
    if have >= 0 { return have; }
    let i = id(ref s);
    ref s.typeIDs.put(key, i);
    wop(ref s.types, code, cat(l1(i), args));
    i
}

// layoutTyp returns t with its CPU layout made explicit, for uniform and
// storage blocks.
fn layoutTyp(ref Spv s, int t) : int {
    let k = s.h.tKind[t];
    if k == sir.TK_ARRAY {
        let e = layoutTyp(ref s, s.h.tElem[t]);
        let n = constInt(ref s, sir.TINT, s.h.tN[t]);
        let key = "la{t}";
        let have = s.typeIDs.get(key);
        if have >= 0 { return have; }
        let i = id(ref s);
        ref s.typeIDs.put(key, i);
        wop(ref s.types, OP_TYPEARRAY, l3(i, e, n));
        decorate(ref s, i, DEC_ARRAYSTRIDE, l1(s.h.tStride[t]));
        return i;
    }
    if k == sir.TK_STRUCT {
        var ms = List<int>();
        let fs = s.h.tFields[t];
        for f in fs { ref ms.push(layoutTyp(ref s, s.h.fdType[f])); }
        let key = "ls{t}";
        let have = s.typeIDs.get(key);
        if have >= 0 { return have; }
        let i = id(ref s);
        ref s.typeIDs.put(key, i);
        wop(ref s.types, OP_TYPESTRUCT, cat(l1(i), ms));
        name(ref s, i, "{sir.sanitize(s.h.tName[t])}_layout");
        var j = 0;
        for f in fs {
            memberName(ref s, i, j, s.h.fdName[f]);
            memberDecorate(ref s, i, j, DEC_OFFSET, l1(s.h.fdOffset[f]));
            let ft = s.h.fdType[f];
            let fk = s.h.tKind[ft];
            if fk == sir.TK_MATRIX || (fk == sir.TK_ARRAY && s.h.tKind[s.h.tElem[ft]] == sir.TK_MATRIX) {
                memberDecorate(ref s, i, j, DEC_COLMAJOR, List<int>());
                memberDecorate(ref s, i, j, DEC_MATRIXSTRIDE, l1(16));
            }
            j += 1;
        }
        return i;
    }
    typ(ref s, t)
}

fn needsLayout(view Spv s, int t) : bool {
    let k = s.h.tKind[t];
    k == sir.TK_ARRAY || k == sir.TK_STRUCT
}

fn ptrType(ref Spv s, int sc, int pointee) : int { simpleType(ref s, "p{sc}/{pointee}", OP_TYPEPOINTER, l2(sc, pointee)) }

fn fnType(ref Spv s, int ret, view List<int> params) : int {
    var key = StrBuf.new();
    ref key.write("f{ret}");
    for p in params { ref key.write(",{p}"); }
    simpleType(ref s, key.str(), OP_TYPEFUNCTION, cat(l1(ret), params))
}

// ---------------------------------------------------------------- constants

fn constInt(ref Spv s, int sc, int v) : int { constant(ref s, sc, v & 4294967295) }

fn constFloat(ref Spv s, f64 f) : int { constant(ref s, sir.TFLOAT, util.f64ToF32Bits(f)) }

fn constant(ref Spv s, int sc, int bits) : int {
    let tid = typ(ref s, sc);
    let key = "{sc}:{bits}";
    let have = s.consts.get(key);
    if have >= 0 { return have; }
    let i = id(ref s);
    ref s.consts.put(key, i);
    if sc == sir.TBOOL {
        if bits != 0 { wop(ref s.types, OP_CONSTANTTRUE, l2(tid, i)); } else { wop(ref s.types, OP_CONSTANTFALSE, l2(tid, i)); }
    } else {
        wop(ref s.types, OP_CONSTANT, l3(tid, i, bits));
    }
    i
}

fn nullConst(ref Spv s, int t) : int {
    let tid = typ(ref s, t);
    let key = "null{tid}";
    let have = s.consts.get(key);
    if have >= 0 { return have; }
    let i = id(ref s);
    ref s.consts.put(key, i);
    wop(ref s.types, OP_CONSTANTNULL, l2(tid, i));
    i
}

// ---------------------------------------------------------------- globals

fn global(ref Spv s, int t, int sc, view str n) : int {
    let i = id(ref s);
    let pt = ptrType(ref s, sc, t);
    wop(ref s.types, OP_VARIABLE, l3(pt, i, sc));
    name(ref s, i, n);
    if sc == SC_INPUT || sc == SC_OUTPUT { ref s.ifaces.push(i); }
    i
}

fn builtinVar(ref Spv s, int t, int sc, int bi, view str n) : int {
    let tt = typ(ref s, t);
    let i = global(ref s, tt, sc, n);
    decorate(ref s, i, DEC_BUILTIN, l1(bi));
    i
}

fn locVar(ref Spv s, int t, int sc, int loc, bool flat, view str n) : int {
    let tt = typ(ref s, t);
    let i = global(ref s, tt, sc, n);
    decorate(ref s, i, DEC_LOCATION, l1(loc));
    if flat { decorate(ref s, i, DEC_FLAT, List<int>()); }
    i
}

fn isIntTyped(view Spv s, int t) : bool {
    let sc = s.h.scalarOf(t);
    sc >= 0 && (sc == sir.TINT || sc == sir.TUINT)
}

// ---------------------------------------------------------------- functions

fn emit(ref Spv s, int code, view List<int> args) { wop(ref s.code, code, args); }

// value emits an instruction producing a value of type t.
fn value(ref Spv s, int code, int t, view List<int> args) : int {
    let i = id(ref s);
    let tt = typ(ref s, t);
    emit(ref s, code, cat(l2(tt, i), args));
    i
}

fn valueT(ref Spv s, int code, int tid, view List<int> args) : int {
    let i = id(ref s);
    emit(ref s, code, cat(l2(tid, i), args));
    i
}

fn label(ref Spv s, int i) {
    emit(ref s, OP_LABEL, l1(i));
    s.cur = i;
    s.dead = false;
}

fn terminate(ref Spv s, int code, view List<int> args) {
    if s.dead { return; }
    emit(ref s, code, args);
    s.dead = true;
}

fn localVar(ref Spv s, int t, view str n) : int {
    let i = id(ref s);
    let pt = ptrType(ref s, SC_FUNCTION, t);
    wop(ref s.vars, OP_VARIABLE, l3(pt, i, SC_FUNCTION));
    if n != "" { name(ref s, i, n); }
    i
}

fn setPtr(ref Spv s, int v, SpvPtr p) {
    ref s.varPtr.put(v, s.ptrs.len());
    ref s.ptrs.push(p);
}

fn function(ref Spv s, int f, bool main) {
    let fid = s.funcIDs.get(f);
    s.code = List<int>();
    s.vars = List<int>();
    s.cur = 0;
    s.dead = false;
    s.ret = s.h.fnRet[f];
    s.main = main;
    s.loopMerge = List<int>();
    s.loopCont = List<int>();
    s.varPtr = util.IntMap.new();
    var ret = typ(ref s, s.h.fnRet[f]);
    if main { ret = typ(ref s, sir.TVOID); }
    let params = s.h.fnParams[f];
    var ptypes = List<int>();
    if !main {
        for p in params {
            let pt = s.h.vT[p];
            if s.h.isResource(pt) {
                let tt = typ(ref s, pt);
                ref ptypes.push(ptrType(ref s, SC_UNIFORMCONSTANT, tt));
            } else {
                ref ptypes.push(typ(ref s, pt));
            }
        }
    }
    let ft = fnType(ref s, ret, ptypes);
    var head = List<int>();
    wop(ref head, OP_FUNCTION, l4(ret, fid, 0, ft));
    name(ref s, fid, sir.sanitize(s.h.fnName[f]));
    var paramIDs = List<int>();
    if !main {
        var i = 0;
        while i < params.len() {
            let pid = id(ref s);
            wop(ref head, OP_FUNCTIONPARAMETER, l2(ptypes[i], pid));
            ref paramIDs.push(pid);
            i += 1;
        }
    }
    let entryLabel = id(ref s);
    label(ref s, entryLabel);
    if main {
        entryInputs(ref s);
    } else {
        for k in 0..s.stagePtr.len() { setPtr(ref s, stageVarOf(s, k), s.stagePtr[k]); }
        var i = 0;
        while i < params.len() {
            let p = params[i];
            let pt = s.h.vT[p];
            if s.h.isResource(pt) {
                setPtr(ref s, p, sp(paramIDs[i], SC_UNIFORMCONSTANT, pt, false));
                i += 1;
                continue;
            }
            let tt = typ(ref s, pt);
            let v = localVar(ref s, tt, sir.sanitize(s.h.vName[p]));
            emit(ref s, OP_STORE, l2(v, paramIDs[i]));
            setPtr(ref s, p, sp(v, SC_FUNCTION, pt, false));
            i += 1;
        }
    }
    stmts(ref s, s.h.fnBody[f]);
    if !s.dead {
        if s.h.tKind[s.h.fnRet[f]] == sir.TK_VOID || main {
            ret_(ref s, -1);
        } else {
            terminate(ref s, OP_UNREACHABLE, List<int>());
        }
    }
    // the variables go at the start of the first block, after its label
    for w in head { ref s.funcs.push(w); }
    var k = 0;
    while k < 2 && k < s.code.len() {
        ref s.funcs.push(s.code[k]);
        k += 1;
    }
    for w in s.vars { ref s.funcs.push(w); }
    while k < s.code.len() {
        ref s.funcs.push(s.code[k]);
        k += 1;
    }
    wop(ref s.funcs, OP_FUNCTIONEND, List<int>());
}

// entryInputs creates the entry's interface variables and initializes
// main's parameters from them.
fn entryInputs(ref Spv s) {
    var loc = 0;
    var pi = 0;
    while pi < s.m.pKind.len() {
        let v = s.m.pVar[pi];
        let vt = s.h.vT[v];
        let k = s.m.pKind[pi];
        if k == sir.P_VERTEX {
            var parts = List<int>();
            let fs = s.h.tFields[vt];
            for f in fs {
                let g = locVar(ref s, s.h.fdType[f], SC_INPUT, loc, false, "in_{sir.sanitize(s.h.vName[v])}_{sir.sanitize(s.h.fdName[f])}");
                loc += 1;
                ref parts.push(value(ref s, OP_LOAD, s.h.fdType[f], l1(g)));
            }
            initParam(ref s, v, value(ref s, OP_COMPOSITECONSTRUCT, vt, parts));
        } else if k == sir.P_VARYINGS {
            var parts = List<int>();
            var n = 0;
            let fs = s.h.tFields[vt];
            for f in fs {
                var g = 0;
                if s.h.fdPosition[f] {
                    let v4 = ref s.h.vec(sir.FLOAT, 4);
                    g = builtinVar(ref s, v4, SC_INPUT, BI_FRAGCOORD, "frag_coord");
                } else {
                    let flat = s.h.fdFlat[f] || isIntTyped(s, s.h.fdType[f]);
                    g = locVar(ref s, s.h.fdType[f], SC_INPUT, n, flat, "in_{sir.sanitize(s.h.fdName[f])}");
                    n += 1;
                }
                ref parts.push(value(ref s, OP_LOAD, s.h.fdType[f], l1(g)));
            }
            initParam(ref s, v, value(ref s, OP_COMPOSITECONSTRUCT, vt, parts));
        } else if (k == sir.P_UNIFORM || k == sir.P_STORAGE || k == sir.P_WORKGROUP) && s.stageIdx.get(v) >= 0 {
            setPtr(ref s, v, s.stagePtr[s.stageIdx.get(v)]);
        } else if k == sir.P_UNIFORM {
            let lt = layoutTyp(ref s, vt);
            if s.blocks.get(lt) < 0 {
                ref s.blocks.put(lt, 1);
                decorate(ref s, lt, DEC_BLOCK, List<int>());
            }
            let g = global(ref s, lt, SC_UNIFORM, "u_{sir.sanitize(s.h.vName[v])}");
            bind(ref s, g, pi);
            let raw = valueT(ref s, OP_LOAD, lt, l1(g));
            initParam(ref s, v, convertLayout(ref s, raw, vt, true));
        } else if k == sir.P_TEXTURE || k == sir.P_SAMPLER || k == sir.P_IMAGE {
            let tt = typ(ref s, vt);
            let g = global(ref s, tt, SC_UNIFORMCONSTANT, sir.sanitize(s.h.vName[v]));
            bind(ref s, g, pi);
            setPtr(ref s, v, sp(g, SC_UNIFORMCONSTANT, vt, false));
        } else if k == sir.P_STORAGE {
            let el = layoutTyp(ref s, s.h.tElem[vt]);
            let key = "rt{el}/{s.h.tStride[vt]}";
            var arr = s.typeIDs.get(key);
            if arr < 0 {
                arr = id(ref s);
                ref s.typeIDs.put(key, arr);
                wop(ref s.types, OP_TYPERUNTIMEARRAY, l2(arr, el));
                decorate(ref s, arr, DEC_ARRAYSTRIDE, l1(s.h.tStride[vt]));
            }
            let blk = id(ref s);
            wop(ref s.types, OP_TYPESTRUCT, l2(blk, arr));
            name(ref s, blk, "{sir.sanitize(s.h.vName[v])}_block");
            decorate(ref s, blk, DEC_BLOCK, List<int>());
            memberDecorate(ref s, blk, 0, DEC_OFFSET, l1(0));
            if s.h.tRO[vt] { memberDecorate(ref s, blk, 0, DEC_NONWRITABLE, List<int>()); }
            let g = global(ref s, blk, SC_STORAGEBUFFER, sir.sanitize(s.h.vName[v]));
            bind(ref s, g, pi);
            setPtr(ref s, v, sp(g, SC_STORAGEBUFFER, vt, false));
        } else if k == sir.P_BUILTIN {
            let b = s.m.pBuiltin[pi];
            var raw = 0;
            if b == sir.BV_VERTEXINDEX {
                let g = builtinVar(ref s, sir.TINT, SC_INPUT, BI_VERTEXINDEX, "vertex_index");
                raw = value(ref s, OP_LOAD, sir.TINT, l1(g));
            } else if b == sir.BV_INSTANCEINDEX {
                let g = builtinVar(ref s, sir.TINT, SC_INPUT, BI_INSTANCEINDEX, "instance_index");
                raw = value(ref s, OP_LOAD, sir.TINT, l1(g));
            } else if b == sir.BV_FRONTFACING {
                let g = builtinVar(ref s, sir.TBOOL, SC_INPUT, BI_FRONTFACING, "front_facing");
                raw = value(ref s, OP_LOAD, sir.TBOOL, l1(g));
            } else if b == sir.BV_LOCALINDEX {
                let g = builtinVar(ref s, sir.TUINT, SC_INPUT, BI_LOCALINVOCATIONIDX, "local_index");
                let ld = value(ref s, OP_LOAD, sir.TUINT, l1(g));
                raw = value(ref s, OP_BITCAST, sir.TINT, l1(ld));
            } else {
                let bi = if b == sir.BV_GLOBALID { BI_GLOBALINVOCATIONID } else if b == sir.BV_LOCALID { BI_LOCALINVOCATIONID } else { BI_WORKGROUPID };
                let u3 = ref s.h.vec(sir.UINT, 3);
                let g = builtinVar(ref s, u3, SC_INPUT, bi, sir.sanitize(sir.builtinVarName(b)));
                let i3 = ref s.h.vec(sir.INT, 3);
                let ld = value(ref s, OP_LOAD, u3, l1(g));
                raw = value(ref s, OP_BITCAST, i3, l1(ld));
            }
            initParam(ref s, v, raw);
        }
        pi += 1;
    }
    // outputs
    let out = s.m.out;
    let ok = s.h.tKind[out];
    if ok == sir.TK_STRUCT {
        var n = 0;
        let fs = s.h.tFields[out];
        for f in fs {
            if s.h.fdPosition[f] {
                let v4 = ref s.h.vec(sir.FLOAT, 4);
                s.posOut = builtinVar(ref s, v4, SC_OUTPUT, BI_POSITION, "position");
                ref s.outVars.push(s.posOut);
            } else if s.h.fdDepth[f] {
                ref s.outVars.push(builtinVar(ref s, sir.TFLOAT, SC_OUTPUT, BI_FRAGDEPTH, "frag_depth"));
                s.depthReplacing = true;
            } else {
                let flat = s.m.stage == sir.VERTEX && (s.h.fdFlat[f] || isIntTyped(s, s.h.fdType[f]));
                ref s.outVars.push(locVar(ref s, s.h.fdType[f], SC_OUTPUT, n, flat, "out_{sir.sanitize(s.h.fdName[f])}"));
                n += 1;
            }
        }
    } else if ok == sir.TK_VECTOR {
        ref s.outVars.push(locVar(ref s, out, SC_OUTPUT, 0, false, "out_color"));
    }
}

// stageGlobals makes the module variables of the stage's aliased uniform blocks and of its
// storage buffers, before any function is emitted, so the entry and every helper share them.
fn stageGlobals(ref Spv s) {
    var pi = 0;
    while pi < s.m.pKind.len() {
        let v = s.m.pVar[pi];
        let vt = s.h.vT[v];
        let k = s.m.pKind[pi];
        if k == sir.P_UNIFORM && s.m.pAlias[pi] {
            let lt = layoutTyp(ref s, vt);
            if s.blocks.get(lt) < 0 {
                ref s.blocks.put(lt, 1);
                decorate(ref s, lt, DEC_BLOCK, List<int>());
            }
            let g = global(ref s, lt, SC_UNIFORM, "u_{sir.sanitize(s.h.vName[v])}");
            bind(ref s, g, pi);
            ref s.stageIdx.put(v, s.stagePtr.len());
            ref s.stagePtr.push(sp(g, SC_UNIFORM, vt, true));
        } else if k == sir.P_STORAGE {
            let el = layoutTyp(ref s, s.h.tElem[vt]);
            let key = "rt{el}/{s.h.tStride[vt]}";
            var arr = s.typeIDs.get(key);
            if arr < 0 {
                arr = id(ref s);
                ref s.typeIDs.put(key, arr);
                wop(ref s.types, OP_TYPERUNTIMEARRAY, l2(arr, el));
                decorate(ref s, arr, DEC_ARRAYSTRIDE, l1(s.h.tStride[vt]));
            }
            let blk = id(ref s);
            wop(ref s.types, OP_TYPESTRUCT, l2(blk, arr));
            name(ref s, blk, "{sir.sanitize(s.h.vName[v])}_block");
            decorate(ref s, blk, DEC_BLOCK, List<int>());
            memberDecorate(ref s, blk, 0, DEC_OFFSET, l1(0));
            if s.h.tRO[vt] { memberDecorate(ref s, blk, 0, DEC_NONWRITABLE, List<int>()); }
            let g = global(ref s, blk, SC_STORAGEBUFFER, sir.sanitize(s.h.vName[v]));
            bind(ref s, g, pi);
            ref s.stageIdx.put(v, s.stagePtr.len());
            ref s.stagePtr.push(sp(g, SC_STORAGEBUFFER, vt, false));
        } else if k == sir.P_WORKGROUP {
            // an array of the logical type in Workgroup storage (no explicit layout there)
            let at = ref s.h.arr(s.h.tElem[vt], s.h.tN[vt], s.h.tStride[vt]);
            let tt = typ(ref s, at);
            let g = global(ref s, tt, SC_WORKGROUP, sir.sanitize(s.h.vName[v]));
            ref s.stageIdx.put(v, s.stagePtr.len());
            ref s.stagePtr.push(sp(g, SC_WORKGROUP, vt, false));
        }
        pi += 1;
    }
}

// the stage variable of s.stagePtr[k]
fn stageVarOf(view Spv s, int k) : int {
    var pi = 0;
    while pi < s.m.pKind.len() {
        let v = s.m.pVar[pi];
        if s.stageIdx.get(v) == k { return v; }
        pi += 1;
    }
    -1
}

fn bind(ref Spv s, int g, int p) {
    decorate(ref s, g, DEC_DESCRIPTORSET, l1(s.m.bSet[p]));
    decorate(ref s, g, DEC_BINDING, l1(s.m.bBinding[p]));
}

fn initParam(ref Spv s, int v, int val) {
    let t = s.h.vT[v];
    let tt = typ(ref s, t);
    let pv = localVar(ref s, tt, sir.sanitize(s.h.vName[v]));
    emit(ref s, OP_STORE, l2(pv, val));
    setPtr(ref s, v, sp(pv, SC_FUNCTION, t, false));
}

fn convertLayout(ref Spv s, int i, int t, bool toLogical) : int {
    if !needsLayout(s, t) { return i; }
    var parts = List<int>();
    if s.h.tKind[t] == sir.TK_STRUCT {
        let fs = s.h.tFields[t];
        var j = 0;
        for f in fs {
            let ft = s.h.fdType[f];
            let src = if toLogical { layoutTyp(ref s, ft) } else { typ(ref s, ft) };
            let e = valueT(ref s, OP_COMPOSITEEXTRACT, src, l2(i, j));
            ref parts.push(convertLayout(ref s, e, ft, toLogical));
            j += 1;
        }
    } else {
        let el = s.h.tElem[t];
        var j = 0;
        while j < s.h.tN[t] {
            let src = if toLogical { layoutTyp(ref s, el) } else { typ(ref s, el) };
            let e = valueT(ref s, OP_COMPOSITEEXTRACT, src, l2(i, j));
            ref parts.push(convertLayout(ref s, e, el, toLogical));
            j += 1;
        }
    }
    let dst = if toLogical { typ(ref s, t) } else { layoutTyp(ref s, t) };
    valueT(ref s, OP_COMPOSITECONSTRUCT, dst, parts)
}

// ---------------------------------------------------------------- statements

fn stmts(ref Spv s, view List<int> list) {
    for st in list {
        if s.dead || s.err != "" { return; }
        stmt(ref s, st);
    }
}

fn stmt(ref Spv s, int st) {
    let k = s.h.sKind[st];
    if k == sir.S_LOCAL {
        let v = s.h.sVar[st];
        let t = s.h.vT[v];
        let tt = typ(ref s, t);
        let p = localVar(ref s, tt, sir.sanitize(s.h.vName[v]));
        setPtr(ref s, v, sp(p, SC_FUNCTION, t, false));
        var val = 0;
        if s.h.sX[st] >= 0 { val = expr(ref s, s.h.sX[st]); } else { val = nullConst(ref s, t); }
        emit(ref s, OP_STORE, l2(p, val));
    } else if k == sir.S_ASSIGN {
        let val = expr(ref s, s.h.sY[st]);
        let p = place(ref s, s.h.sX[st]);
        store(ref s, p, val);
    } else if k == sir.S_EVAL {
        expr(ref s, s.h.sX[st]);
    } else if k == sir.S_IF {
        let c = expr(ref s, s.h.sX[st]);
        let then = id(ref s);
        var els = id(ref s);
        let merge = id(ref s);
        let hasElse = s.h.sL2[st].len() > 0;
        if !hasElse { els = merge; }
        emit(ref s, OP_SELECTIONMERGE, l2(merge, 0));
        terminate(ref s, OP_BRANCHCONDITIONAL, l3(c, then, els));
        label(ref s, then);
        stmts(ref s, s.h.sL1[st]);
        terminate(ref s, OP_BRANCH, l1(merge));
        if hasElse {
            label(ref s, els);
            stmts(ref s, s.h.sL2[st]);
            terminate(ref s, OP_BRANCH, l1(merge));
        }
        label(ref s, merge);
    } else if k == sir.S_LOOP {
        let header = id(ref s);
        let body = id(ref s);
        let cont = id(ref s);
        let merge = id(ref s);
        terminate(ref s, OP_BRANCH, l1(header));
        label(ref s, header);
        emit(ref s, OP_LOOPMERGE, l3(merge, cont, 0));
        if s.h.sX[st] < 0 {
            terminate(ref s, OP_BRANCH, l1(body));
        } else {
            let cb = id(ref s);
            terminate(ref s, OP_BRANCH, l1(cb));
            label(ref s, cb);
            ref s.loopMerge.push(merge);
            ref s.loopCont.push(cont);
            let c = expr(ref s, s.h.sX[st]);
            ref s.loopMerge.pop();
            ref s.loopCont.pop();
            terminate(ref s, OP_BRANCHCONDITIONAL, l3(c, body, merge));
        }
        label(ref s, body);
        ref s.loopMerge.push(merge);
        ref s.loopCont.push(cont);
        stmts(ref s, s.h.sL1[st]);
        terminate(ref s, OP_BRANCH, l1(cont));
        label(ref s, cont);
        stmts(ref s, s.h.sL2[st]);
        ref s.loopMerge.pop();
        ref s.loopCont.pop();
        terminate(ref s, OP_BRANCH, l1(header));
        label(ref s, merge);
    } else if k == sir.S_BREAK {
        terminate(ref s, OP_BRANCH, l1(s.loopMerge[s.loopMerge.len() - 1]));
    } else if k == sir.S_CONTINUE {
        terminate(ref s, OP_BRANCH, l1(s.loopCont[s.loopCont.len() - 1]));
    } else if k == sir.S_RETURN {
        ret_(ref s, s.h.sX[st]);
    } else if k == sir.S_DISCARD {
        terminate(ref s, OP_KILL, List<int>());
    }
}

fn ret_(ref Spv s, int x) {
    if !s.main {
        if x < 0 {
            terminate(ref s, OP_RETURN, List<int>());
            return;
        }
        let v = expr(ref s, x);
        terminate(ref s, OP_RETURNVALUE, l1(v));
        return;
    }
    if x >= 0 {
        let val = expr(ref s, x);
        let out = s.m.out;
        if s.h.tKind[out] == sir.TK_STRUCT {
            let fs = s.h.tFields[out];
            var i = 0;
            for f in fs {
                let ft = s.h.fdType[f];
                var e = value(ref s, OP_COMPOSITEEXTRACT, ft, l2(val, i));
                if s.h.fdPosition[f] {
                    // Bismuth clip space has y up (D3D, Metal); Vulkan's has y down.
                    let y = value(ref s, OP_COMPOSITEEXTRACT, sir.TFLOAT, l2(e, 1));
                    let ny = value(ref s, OP_FNEGATE, sir.TFLOAT, l1(y));
                    e = value(ref s, OP_COMPOSITEINSERT, ft, l3(ny, e, 1));
                }
                emit(ref s, OP_STORE, l2(s.outVars[i], e));
                i += 1;
            }
        } else if s.h.tKind[out] == sir.TK_VECTOR {
            emit(ref s, OP_STORE, l2(s.outVars[0], val));
        }
    }
    terminate(ref s, OP_RETURN, List<int>());
}

// ---------------------------------------------------------------- places

fn place(ref Spv s, int e) : SpvPtr {
    let k = s.h.eKind[e];
    if k == sir.E_REF {
        let v = s.h.eVar[e];
        let i = s.varPtr.get(v);
        if i < 0 {
            fail(ref s, "shader: SPIR-V: variable {s.h.vName[v]} used before its declaration");
            return sp(0, SC_FUNCTION, s.h.vT[v], false);
        }
        return s.ptrs[i];
    }
    if k == sir.E_MEMBER {
        let b = place(ref s, s.h.eX[e]);
        let mt = ref s.h.exprType(e);
        let ix = constInt(ref s, sir.TINT, s.h.eI[e]);
        return chain(ref s, b, mt, ix);
    }
    if k == sir.E_INDEX {
        let b = place(ref s, s.h.eX[e]);
        let t = ref s.h.exprType(e);
        let ix = expr(ref s, s.h.eY[e]);
        return chain(ref s, b, t, ix);
    }
    if k == sir.E_BUFELEM {
        let buf = s.h.eVar[e];
        let bi = s.varPtr.get(buf);
        if bi < 0 {
            fail(ref s, "shader: SPIR-V: variable {s.h.vName[buf]} used before its declaration");
            return sp(0, SC_FUNCTION, 0, false);
        }
        let b = s.ptrs[bi];
        let el = ref s.h.exprType(e);
        if b.sc == SC_WORKGROUP {
            let pt = ptrType(ref s, SC_WORKGROUP, typ(ref s, el));
            let ix = expr(ref s, s.h.eY[e]);
            let i = valueT(ref s, OP_ACCESSCHAIN, pt, l2(b.id, ix));
            return sp(i, SC_WORKGROUP, el, false);
        }
        let lt = layoutTyp(ref s, el);
        let pt = ptrType(ref s, SC_STORAGEBUFFER, lt);
        let z = constInt(ref s, sir.TINT, 0);
        let ix = expr(ref s, s.h.eY[e]);
        let i = valueT(ref s, OP_ACCESSCHAIN, pt, l3(b.id, z, ix));
        return sp(i, SC_STORAGEBUFFER, el, true);
    }
    fail(ref s, "shader: SPIR-V: expression is not a place");
    sp(0, SC_FUNCTION, 0, false)
}

fn chain(ref Spv s, SpvPtr b, int t, int idx) : SpvPtr {
    var pointee = typ(ref s, t);
    if b.layout { pointee = layoutTyp(ref s, t); }
    let pt = ptrType(ref s, b.sc, pointee);
    let i = valueT(ref s, OP_ACCESSCHAIN, pt, l2(b.id, idx));
    sp(i, b.sc, t, b.layout)
}

fn load(ref Spv s, SpvPtr p) : int {
    if p.layout {
        let lt = layoutTyp(ref s, p.t);
        let raw = valueT(ref s, OP_LOAD, lt, l1(p.id));
        return convertLayout(ref s, raw, p.t, true);
    }
    value(ref s, OP_LOAD, p.t, l1(p.id))
}

fn store(ref Spv s, SpvPtr p, int val0) {
    var val = val0;
    if p.layout { val = convertLayout(ref s, val, p.t, false); }
    emit(ref s, OP_STORE, l2(p.id, val));
}

// isPlace reports whether e is a place expression whose root is a
// variable this function can address.
fn isPlace(view Spv s, int e) : bool {
    let k = s.h.eKind[e];
    if k == sir.E_REF {
        let v = s.h.eVar[e];
        return s.varPtr.get(v) >= 0 && !s.h.isResource(s.h.vT[v]);
    }
    if k == sir.E_MEMBER || k == sir.E_INDEX { return isPlace(s, s.h.eX[e]); }
    k == sir.E_BUFELEM
}

// ---------------------------------------------------------------- expressions

fn exprs(ref Spv s, view List<int> es) : List<int> {
    var r = List<int>();
    for e in es { ref r.push(expr(ref s, e)); }
    r
}

fn expr(ref Spv s, int e) : int {
    if s.err != "" { return 0; }
    let k = s.h.eKind[e];
    if k == sir.E_CONST { return constant(ref s, s.h.eT[e], s.h.eBits[e]); }
    if k == sir.E_REF {
        let v = s.h.eVar[e];
        if s.h.isResource(s.h.vT[v]) {
            fail(ref s, "shader: SPIR-V: {s.h.vName[v]} can't be used as a value");
            return 0;
        }
        return load(ref s, place(ref s, e));
    }
    if k == sir.E_BUFELEM { return load(ref s, place(ref s, e)); }
    if k == sir.E_MEMBER {
        if isPlace(s, e) { return load(ref s, place(ref s, e)); }
        let x = expr(ref s, s.h.eX[e]);
        let t = ref s.h.exprType(e);
        return value(ref s, OP_COMPOSITEEXTRACT, t, l2(x, s.h.eI[e]));
    }
    if k == sir.E_INDEX {
        if isPlace(s, e) { return load(ref s, place(ref s, e)); }
        let x = expr(ref s, s.h.eX[e]);
        let xt = ref s.h.exprType(s.h.eX[e]);
        if s.h.tKind[xt] == sir.TK_VECTOR {
            let t = ref s.h.exprType(e);
            let ix = expr(ref s, s.h.eY[e]);
            return value(ref s, OP_VECTOREXTRACTDYN, t, l2(x, ix));
        }
        // an array or matrix value indexed at run time: through a temporary
        let tt = typ(ref s, xt);
        let tmp = localVar(ref s, tt, "");
        emit(ref s, OP_STORE, l2(tmp, x));
        let t = ref s.h.exprType(e);
        let ix = expr(ref s, s.h.eY[e]);
        let p = chain(ref s, sp(tmp, SC_FUNCTION, xt, false), t, ix);
        return load(ref s, p);
    }
    if k == sir.E_SWIZZLE {
        let x = expr(ref s, s.h.eX[e]);
        var args = l2(x, x);
        for c in s.h.eArgs[e] { ref args.push(c); }
        let t = ref s.h.exprType(e);
        return value(ref s, OP_VECTORSHUFFLE, t, args);
    }
    if k == sir.E_UNARY {
        let x = expr(ref s, s.h.eX[e]);
        let xt = ref s.h.exprType(s.h.eX[e]);
        let sc = s.h.scalarOf(xt);
        let t = ref s.h.exprType(e);
        let op = s.h.eOp[e];
        if op == "-" {
            if sc == sir.TFLOAT { return value(ref s, OP_FNEGATE, t, l1(x)); }
            return value(ref s, OP_SNEGATE, t, l1(x));
        }
        if op == "!" { return value(ref s, OP_LOGICALNOT, t, l1(x)); }
        if op == "~" { return value(ref s, OP_NOT, t, l1(x)); }
        fail(ref s, "shader: SPIR-V: expression *shader.Unary");
        return 0;
    }
    if k == sir.E_BINARY { return binary(ref s, e); }
    if k == sir.E_CALL {
        let f = s.h.eFn[e];
        var args = List<int>();
        let as = s.h.eArgs[e];
        var i = 0;
        while i < as.len() {
            if s.h.isResource(s.h.vT[s.h.fnParams[f][i]]) {
                ref args.push(place(ref s, as[i]).id);
            } else {
                ref args.push(expr(ref s, as[i]));
            }
            i += 1;
        }
        return value(ref s, OP_FUNCTIONCALL, s.h.fnRet[f], cat(l1(s.funcIDs.get(f)), args));
    }
    if k == sir.E_BUILTIN { return builtin(ref s, e); }
    if k == sir.E_CONSTRUCT {
        let as = s.h.eArgs[e];
        var args = exprs(ref s, as);
        let t = s.h.eT[e];
        if s.h.tKind[t] == sir.TK_VECTOR && args.len() == 1 {
            let at = ref s.h.exprType(as[0]);
            if s.h.tKind[at] == sir.TK_SCALAR {
                while args.len() < s.h.tN[t] { ref args.push(args[0]); }
            }
        }
        if s.h.tKind[t] == sir.TK_MATRIX && args.len() == 1 {
            let at = ref s.h.exprType(as[0]);
            if s.h.tKind[at] == sir.TK_SCALAR {
                // a diagonal matrix
                let z = constFloat(ref s, 0.0);
                let col = ref s.h.column(t);
                var cols = List<int>();
                var c = 0;
                while c < s.h.tN[t] {
                    var comps = List<int>();
                    var r = 0;
                    while r < s.h.tN[t] {
                        if r == c { ref comps.push(args[0]); } else { ref comps.push(z); }
                        r += 1;
                    }
                    ref cols.push(value(ref s, OP_COMPOSITECONSTRUCT, col, comps));
                    c += 1;
                }
                args = cols;
            }
        }
        return value(ref s, OP_COMPOSITECONSTRUCT, t, args);
    }
    if k == sir.E_CONVERT {
        let x = expr(ref s, s.h.eX[e]);
        let xt = ref s.h.exprType(s.h.eX[e]);
        return convert(ref s, x, xt, s.h.eT[e]);
    }
    if k == sir.E_SELECT {
        let c = expr(ref s, s.h.eX[e]);
        let t = ref s.h.exprType(e);
        let ta = lazyBegin(ref s, c);
        let va = expr(ref s, s.h.eY[e]);
        let fromA = lazyMid(ref s, ta);
        let vb = expr(ref s, s.h.eZ[e]);
        return lazyEnd(ref s, ta, t, va, fromA, vb);
    }
    fail(ref s, "shader: SPIR-V: expression");
    0
}

// lazy evaluates a or b depending on c, through a selection construct
// joined by a phi: lazyBegin(c) returns ta (tb = ta + 1, merge = ta + 2),
// then the a side, lazyMid, the b side and lazyEnd.
fn lazyBegin(ref Spv s, int c) : int {
    let ta = id(ref s);
    let tb = id(ref s);
    let merge = id(ref s);
    emit(ref s, OP_SELECTIONMERGE, l2(merge, 0));
    terminate(ref s, OP_BRANCHCONDITIONAL, l3(c, ta, tb));
    label(ref s, ta);
    ta
}

fn lazyMid(ref Spv s, int ta) : int {
    let fromA = s.cur;
    terminate(ref s, OP_BRANCH, l1(ta + 2));
    label(ref s, ta + 1);
    fromA
}

fn lazyEnd(ref Spv s, int ta, int t, int va, int fromA, int vb) : int {
    let fromB = s.cur;
    terminate(ref s, OP_BRANCH, l1(ta + 2));
    label(ref s, ta + 2);
    value(ref s, OP_PHI, t, l4(va, fromA, vb, fromB))
}

fn binary(ref Spv s, int e) : int {
    let op = s.h.eOp[e];
    if op == "&&" || op == "||" {
        let l = expr(ref s, s.h.eX[e]);
        let ta = lazyBegin(ref s, l);
        var va = l;
        if op == "&&" { va = expr(ref s, s.h.eY[e]); }
        let fromA = lazyMid(ref s, ta);
        var vb = l;
        if op == "||" { vb = expr(ref s, s.h.eY[e]); }
        return lazyEnd(ref s, ta, sir.TBOOL, va, fromA, vb);
    }
    let l = expr(ref s, s.h.eX[e]);
    let r = expr(ref s, s.h.eY[e]);
    let t = ref s.h.exprType(e);
    let lt = ref s.h.exprType(s.h.eX[e]);
    let sc = s.h.scalarOf(lt);
    if s.h.tKind[lt] == sir.TK_MATRIX && op == "*" {
        let rt = ref s.h.exprType(s.h.eY[e]);
        if s.h.tKind[rt] == sir.TK_VECTOR { return value(ref s, OP_MATRIXTIMESVECTOR, t, l2(l, r)); }
        return value(ref s, OP_MATRIXTIMESMATRIX, t, l2(l, r));
    }
    let f = sc == sir.TFLOAT;
    let sg = sc == sir.TINT;
    let bl = sc == sir.TBOOL;
    var code = 0;
    if op == "+" { code = if f { OP_FADD } else { OP_IADD }; }
    else if op == "-" { code = if f { OP_FSUB } else { OP_ISUB }; }
    else if op == "*" { code = if f { OP_FMUL } else { OP_IMUL }; }
    else if op == "/" { code = if f { OP_FDIV } else if sg { OP_SDIV } else { OP_UDIV }; }
    else if op == "%" { code = if f { OP_FREM } else if sg { OP_SREM } else { OP_UMOD }; }
    else if op == "&" { code = if bl { OP_LOGICALAND } else { OP_BITWISEAND }; }
    else if op == "|" { code = if bl { OP_LOGICALOR } else { OP_BITWISEOR }; }
    else if op == "^" { code = if bl { OP_LOGICALNOTEQUAL } else { OP_BITWISEXOR }; }
    else if op == "<<" { code = OP_SHIFTLEFTLOGICAL; }
    else if op == ">>" { code = if sg { OP_SHIFTRIGHTARITH } else { OP_SHIFTRIGHTLOGICAL }; }
    else if op == "==" { code = if bl { OP_LOGICALEQUAL } else if f { OP_FORDEQUAL } else { OP_IEQUAL }; }
    else if op == "!=" { code = if bl { OP_LOGICALNOTEQUAL } else if f { OP_FUNORDNOTEQUAL } else { OP_INOTEQUAL }; }
    else if op == "<" { code = if f { OP_FORDLESSTHAN } else if sg { OP_SLESSTHAN } else { OP_ULESSTHAN }; }
    else if op == "<=" { code = if f { OP_FORDLESSTHANEQUAL } else if sg { OP_SLESSTHANEQUAL } else { OP_ULESSTHANEQUAL }; }
    else if op == ">" { code = if f { OP_FORDGREATERTHAN } else if sg { OP_SGREATERTHAN } else { OP_UGREATERTHAN }; }
    else if op == ">=" { code = if f { OP_FORDGREATERTHANEQ } else if sg { OP_SGREATERTHANEQUAL } else { OP_UGREATERTHANEQUAL }; }
    else {
        fail(ref s, "shader: SPIR-V: operator {op}");
        return 0;
    }
    value(ref s, code, t, l2(l, r))
}

fn convert(ref Spv s, int x, int from, int to) : int {
    let fs = s.h.scalarOf(from);
    let ts = s.h.scalarOf(to);
    if fs == ts { return x; }
    if ts == sir.TBOOL {
        let code = if fs == sir.TFLOAT { OP_FUNORDNOTEQUAL } else { OP_INOTEQUAL };
        let z = zeroOf(ref s, from);
        return value(ref s, code, to, l2(x, z));
    }
    if fs == sir.TBOOL {
        let one = oneOf(ref s, to);
        let zero = zeroOf(ref s, to);
        return value(ref s, OP_SELECT, to, l3(x, one, zero));
    }
    if fs == sir.TFLOAT && ts == sir.TINT { return value(ref s, OP_CONVERTFTOS, to, l1(x)); }
    if fs == sir.TFLOAT && ts == sir.TUINT { return value(ref s, OP_CONVERTFTOU, to, l1(x)); }
    if fs == sir.TINT && ts == sir.TFLOAT { return value(ref s, OP_CONVERTSTOF, to, l1(x)); }
    if fs == sir.TUINT && ts == sir.TFLOAT { return value(ref s, OP_CONVERTUTOF, to, l1(x)); }
    value(ref s, OP_BITCAST, to, l1(x))
}

fn splat(ref Spv s, int t, int c) : int {
    if s.h.tKind[t] == sir.TK_VECTOR {
        var a = List<int>();
        var i = 0;
        while i < s.h.tN[t] {
            ref a.push(c);
            i += 1;
        }
        return value(ref s, OP_COMPOSITECONSTRUCT, t, a);
    }
    c
}

fn zeroOf(ref Spv s, int t) : int {
    let sc = s.h.scalarOf(t);
    let c = constInt(ref s, sc, 0);
    splat(ref s, t, c)
}

fn oneOf(ref Spv s, int t) : int {
    let sc = s.h.scalarOf(t);
    if sc == sir.TFLOAT {
        let c = constFloat(ref s, 1.0);
        return splat(ref s, t, c);
    }
    let c = constInt(ref s, sc, 1);
    splat(ref s, t, c)
}

fn ext(ref Spv s, int t, int inst, view List<int> args) : int { value(ref s, OP_EXTINST, t, cat(l2(s.glsl, inst), args)) }

fn glslOf(int b) : int {
    match b {
        4 => GLSL_FMIX, 5 => GLSL_STEP, 6 => GLSL_SMOOTHSTEP, 7 => GLSL_FLOOR, 8 => GLSL_CEIL, 9 => GLSL_ROUND,
        10 => GLSL_TRUNC, 11 => GLSL_FRACT, 12 => GLSL_SQRT, 13 => GLSL_INVERSESQRT, 14 => GLSL_POW, 15 => GLSL_EXP,
        16 => GLSL_EXP2, 17 => GLSL_LOG, 18 => GLSL_LOG2, 19 => GLSL_SIN, 20 => GLSL_COS, 21 => GLSL_TAN,
        22 => GLSL_ASIN, 23 => GLSL_ACOS, 24 => GLSL_ATAN, 25 => GLSL_ATAN2, 27 => GLSL_CROSS, 28 => GLSL_LENGTH,
        29 => GLSL_DISTANCE, 30 => GLSL_NORMALIZE, 31 => GLSL_REFLECT, _ => -1,
    }
}

fn builtin(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    if op >= sir.B_WGBARRIER && op <= sir.B_STORAGEMEMBARRIER { return barrier(ref s, op); }
    if op == sir.B_SAMPLE || op == sir.B_SAMPLELEVEL || op == sir.B_LOAD || op == sir.B_TEXSIZE || op == sir.B_SAMPLECMP || op == sir.B_SAMPLECMPLZ {
        return texture(ref s, e);
    }
    if op == sir.B_IMGLOAD || op == sir.B_IMGSTORE || op == sir.B_IMGSIZE || op == sir.B_IMGATOMICADD { return storageImage(ref s, e); }
    if op == sir.B_BUFATOMICADD {
        // a pointer to the storage buffer's element
        let p = place(ref s, s.h.eArgs[e][0]);
        let v = expr(ref s, s.h.eArgs[e][1]);
        if p.sc == SC_WORKGROUP {
            // workgroup memory: atomic within the workgroup
            let scope = constInt(ref s, sir.TUINT, 2);
            let sem = constInt(ref s, sir.TUINT, 0);
            return value(ref s, OP_ATOMICIADD, s.h.eT[e], l4(p.id, scope, sem, v));
        }
        return atomicAdd(ref s, s.h.eT[e], p.id, v);
    }
    let as = s.h.eArgs[e];
    let args = exprs(ref s, as);
    var sc = -1;
    if as.len() > 0 {
        let at = ref s.h.exprType(as[0]);
        sc = s.h.scalarOf(at);
    }
    let t = s.h.eT[e];
    if op == sir.B_ABS {
        if sc == sir.TUINT { return args[0]; }
        return ext(ref s, t, if sc == sir.TFLOAT { GLSL_FABS } else { GLSL_SABS }, args);
    }
    if op == sir.B_MIN { return ext(ref s, t, if sc == sir.TFLOAT { GLSL_FMIN } else if sc == sir.TINT { GLSL_SMIN } else { GLSL_UMIN }, args); }
    if op == sir.B_MAX { return ext(ref s, t, if sc == sir.TFLOAT { GLSL_FMAX } else if sc == sir.TINT { GLSL_SMAX } else { GLSL_UMAX }, args); }
    if op == sir.B_CLAMP { return ext(ref s, t, if sc == sir.TFLOAT { GLSL_FCLAMP } else if sc == sir.TINT { GLSL_SCLAMP } else { GLSL_UCLAMP }, args); }
    if op == sir.B_DOT { return value(ref s, OP_DOT, t, args); }
    if op == sir.B_TRANSPOSE { return value(ref s, OP_TRANSPOSE, t, args); }
    if op == sir.B_DDX { return value(ref s, OP_DPDX, t, args); }
    if op == sir.B_DDY { return value(ref s, OP_DPDY, t, args); }
    if op == sir.B_FWIDTH { return value(ref s, OP_FWIDTH, t, args); }
    if op == sir.B_ALL { return value(ref s, OP_ALL, t, args); }
    if op == sir.B_ANY { return value(ref s, OP_ANY, t, args); }
    let inst = glslOf(op);
    if inst < 0 {
        fail(ref s, "shader: SPIR-V: builtin {sir.builtinName(op)}");
        return 0;
    }
    ext(ref s, t, inst, args)
}

// atomicAdd adds v to what ptr points at (a u32 or i32), at device scope
// with relaxed ordering, and returns the value before.
fn atomicAdd(ref Spv s, int t, int ptr, int v) : int {
    let scope = constInt(ref s, sir.TUINT, 1);     // Device
    let sem = constInt(ref s, sir.TUINT, 0);       // Relaxed
    value(ref s, OP_ATOMICIADD, t, l4(ptr, scope, sem, v))
}

// storageImage is a StorageImage2D's size, load, store or atomicAdd.
// Reads and writes go four components at a time, as Vulkan has them; a
// one-component image's texel is the first.
fn storageImage(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    let as = s.h.eArgs[e];
    let t = s.h.eT[e];
    let imT = ref s.h.exprType(as[0]);
    let tp = place(ref s, as[0]);
    if op == sir.B_IMGATOMICADD {
        let c = expr(ref s, as[1]);
        let v = expr(ref s, as[2]);
        let z = constInt(ref s, sir.TINT, 0);
        let pt = ptrType(ref s, SC_IMAGE, typ(ref s, sir.TUINT));
        let ptr = valueT(ref s, OP_IMAGETEXELPOINTER, pt, l3(tp.id, c, z));
        return atomicAdd(ref s, sir.TUINT, ptr, v);
    }
    let img = value(ref s, OP_LOAD, imT, l1(tp.id));
    if op == sir.B_IMGSIZE {
        capability(ref s, 50);
        return value(ref s, OP_IMAGEQUERYSIZE, t, l1(img));
    }
    let v4 = ref s.h.vec(s.h.tSc[imT], 4);
    let c = expr(ref s, as[1]);
    if op == sir.B_IMGLOAD {
        let texel = value(ref s, OP_IMAGEREAD, v4, l2(img, c));
        if s.h.tN[imT] == 4 { return texel; }
        return value(ref s, OP_COMPOSITEEXTRACT, t, l2(texel, 0));
    }
    var x = expr(ref s, as[2]);
    if s.h.tN[imT] == 1 { x = value(ref s, OP_COMPOSITECONSTRUCT, v4, l4(x, x, x, x)); }
    emit(ref s, OP_IMAGEWRITE, l3(img, c, x));
    0
}

fn texture(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    let as = s.h.eArgs[e];
    let t = s.h.eT[e];
    let texT = ref s.h.exprType(as[0]);
    let variant = s.h.tN[texT];
    let depth = variant == sir.TEX_DEPTH;
    let arrayed = variant == sir.TEX_ARRAY;
    let tp = place(ref s, as[0]);
    let img = value(ref s, OP_LOAD, texT, l1(tp.id));
    if op == sir.B_LOAD {
        var c = expr(ref s, as[1]);
        if arrayed {
            // (x, y, layer)
            let layer = expr(ref s, as[2]);
            let i3 = ref s.h.vec(sir.INT, 3);
            c = value(ref s, OP_COMPOSITECONSTRUCT, i3, l2(c, layer));
        }
        let z = constInt(ref s, sir.TINT, 0);
        if depth {
            // a fetch gives four components; depth is the first
            let v4 = ref s.h.vec(sir.FLOAT, 4);
            let texel = value(ref s, OP_IMAGEFETCH, v4, l4(img, c, 2, z));
            return value(ref s, OP_COMPOSITEEXTRACT, t, l2(texel, 0));
        }
        return value(ref s, OP_IMAGEFETCH, t, l4(img, c, 2, z));
    }
    if op == sir.B_TEXSIZE {
        capability(ref s, 50);
        let z = constInt(ref s, sir.TINT, 0);
        return value(ref s, OP_IMAGEQUERYSIZELOD, t, l2(img, z));
    }
    let smpT = ref s.h.exprType(as[1]);
    let spp = place(ref s, as[1]);
    let smp = value(ref s, OP_LOAD, smpT, l1(spp.id));
    let skey = "sampledimage{variant}";
    var sit = s.typeIDs.get(skey);
    if sit < 0 {
        sit = id(ref s);
        ref s.typeIDs.put(skey, sit);
        let tt = typ(ref s, texT);
        wop(ref s.types, OP_TYPESAMPLEDIMAGE, l2(sit, tt));
    }
    let si = valueT(ref s, OP_SAMPLEDIMAGE, sit, l2(img, smp));
    var uv = expr(ref s, as[2]);
    var next = 3;    // the argument after the coordinate
    if arrayed {
        // (u, v, layer), the layer a float
        let layer = value(ref s, OP_CONVERTSTOF, sir.TFLOAT, l1(expr(ref s, as[3])));
        let v3 = ref s.h.vec(sir.FLOAT, 3);
        uv = value(ref s, OP_COMPOSITECONSTRUCT, v3, l2(uv, layer));
        next = 4;
    }
    if op == sir.B_SAMPLECMP || op == sir.B_SAMPLECMPLZ {
        let dref = expr(ref s, as[3]);
        if op == sir.B_SAMPLECMP && s.m.stage == sir.FRAGMENT { return value(ref s, OP_IMAGESAMPLEDREFIMPLICIT, t, l3(si, uv, dref)); }
        let lz = constFloat(ref s, 0.0);
        return value(ref s, OP_IMAGESAMPLEDREFEXPLICIT, t, cat(l3(si, uv, dref), l2(2, lz)));
    }
    if op == sir.B_SAMPLE && s.m.stage == sir.FRAGMENT { return value(ref s, OP_IMAGESAMPLEIMPLICIT, t, l2(si, uv)); }
    var lod = constFloat(ref s, 0.0);
    if op == sir.B_SAMPLELEVEL { lod = expr(ref s, as[next]); }
    value(ref s, OP_IMAGESAMPLEEXPLICIT, t, l4(si, uv, 2, lod))
}

// barrier emits a control barrier (all invocations of the workgroup wait)
// or a memory barrier, over workgroup memory, or storage buffers and
// workgroup memory.
fn barrier(ref Spv s, int op) : int {
    let wg = constInt(ref s, sir.TUINT, 2);       // Workgroup
    let dev = constInt(ref s, sir.TUINT, 1);      // Device
    if op == sir.B_WGBARRIER {
        emit(ref s, OP_CONTROLBARRIER, l3(wg, wg, constInt(ref s, sir.TUINT, 264)));          // AcquireRelease | WorkgroupMemory
    } else if op == sir.B_STORAGEBARRIER {
        emit(ref s, OP_CONTROLBARRIER, l3(wg, dev, constInt(ref s, sir.TUINT, 328)));         // and UniformMemory
    } else if op == sir.B_WGMEMBARRIER {
        emit(ref s, OP_MEMORYBARRIER, l2(wg, constInt(ref s, sir.TUINT, 264)));
    } else {
        emit(ref s, OP_MEMORYBARRIER, l2(dev, constInt(ref s, sir.TUINT, 328)));
    }
    0
}
