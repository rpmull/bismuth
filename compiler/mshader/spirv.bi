// spirv: the SPIR-V emitter (a port of compiler/shader/spirv.go):
// SPIR-V 1.3 (Vulkan 1.1), logical addressing, GLSL450 memory model.
// Ids are handed out in the order Go's emitter does, so the binary is
// byte-identical.

import util;
import mshader.sir;

const OP_EXTENSION = 10;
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
const OP_UCONVERT = 113;
const OP_SCONVERT = 114;
const OP_FCONVERT = 115;
const OP_VECTORTIMESSCALAR = 142;
const OP_MATRIXTIMESSCALAR = 143;
const OP_BITFIELDSEXTRACT = 202;
const OP_BITFIELDUEXTRACT = 203;
const OP_CONTROLBARRIER = 224;
const OP_MEMORYBARRIER = 225;
const OP_GNU_ELECT = 333;
const OP_GNU_ALL = 334;
const OP_GNU_ANY = 335;
const OP_GNU_BROADCAST = 337;
const OP_GNU_BROADCASTFIRST = 338;
const OP_GNU_BALLOT = 339;
const OP_GNU_BALLOTBITCOUNT = 342;
const OP_GNU_SHUFFLE = 345;
const OP_GNU_SHUFFLEXOR = 346;
const OP_GNU_IADD = 349;
const OP_GNU_FADD = 350;
const OP_GNU_SMIN = 353;
const OP_GNU_UMIN = 354;
const OP_GNU_FMIN = 355;
const OP_GNU_SMAX = 356;
const OP_GNU_UMAX = 357;
const OP_GNU_FMAX = 358;
const OP_GNU_AND = 359;
const OP_GNU_OR = 360;
const OP_GNU_XOR = 361;
const OP_SDOT = 4450;
const OP_UDOT = 4451;
const OP_SUDOT = 4452;
const OP_SDOTACCSAT = 4453;
const OP_UDOTACCSAT = 4454;
const OP_SUDOTACCSAT = 4455;
const OP_TYPECOOPMAT = 4456;
const OP_COOPLOAD = 4457;
const OP_COOPSTORE = 4458;
const OP_COOPMULADD = 4459;
const OP_COOPLENGTH = 4460;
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
const DEC_NOCONTRACTION = 42;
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
const BI_SUBGROUPSIZE = 36;
const BI_NUMSUBGROUPS = 38;
const BI_SUBGROUPID = 40;
const BI_SUBGROUPLOCALID = 41;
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
const GLSL_PACKHALF2X16 = 58;
const GLSL_UNPACKHALF2X16 = 62;

// capabilities beyond Shader
const CAP_FLOAT16 = 9;
const CAP_INT16 = 22;
const CAP_INT8 = 39;
const CAP_GNU = 61;
const CAP_GNU_VOTE = 62;
const CAP_GNU_ARITH = 63;
const CAP_GNU_BALLOT = 64;
const CAP_GNU_SHUFFLE = 65;
const CAP_STORAGE16 = 4433;
const CAP_STORAGE8 = 4448;
const CAP_DOT_PACKED = 6018;
const CAP_DOT = 6019;
const CAP_COOPMAT = 6022;

// features: what a stage needs of the device beyond Vulkan 1.1, as
// ShaderCode.features (ShaderFeature's bits)
const FEAT_FLOAT16 = 1;
const FEAT_INT8 = 2;
const FEAT_INT16 = 4;
const FEAT_STORAGE8 = 8;
const FEAT_STORAGE16 = 16;
const FEAT_SUBGROUP = 32;
const FEAT_SUBGROUP_VOTE = 64;
const FEAT_SUBGROUP_ARITH = 128;
const FEAT_SUBGROUP_BALLOT = 256;
const FEAT_SUBGROUP_SHUFFLE = 512;
const FEAT_SUBGROUP_EXTENDED = 1024;
const FEAT_INT_DOT = 2048;
const FEAT_COOPMAT = 4096;
const FEAT_WORKGROUP = 8192;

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
    List<int> exts;
    util.StrMap extSet;
    int features;            // FEAT_* bits
    bool noDot;              // packed dot products as plain integer code (no SPV_KHR_integer_dot_product)
    List<int> coops;         // the distinct cooperative mulAdd shapes: m, n, k and the A, B and C scalars, 6 per shape
    util.IntMap sgVars;      // subgroup built-in -> its Input variable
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
    bool precise;            // @precise: float arithmetic results are NoContraction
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
    var info = SpvInfo { features: 0, coops: List<int>() };
    emitSPIRVWith(ref h, m, false, ref info, ref errOut)
}

// addCoop adds a cooperative mulAdd shape (6 ints) to coops unless it is
// listed already: a stage lists each shape it multiplies once, however
// many calls multiply it.
fn addCoop(ref List<int> coops, [6]int shape) {
    var i = 0;
    while i < coops.len() {
        var same = true;
        for k in 0..6 {
            if coops[i + k] != shape[k] { same = false; }
        }
        if same { return; }
        i += 6;
    }
    for v in shape { ref coops.push(v); }
}

// SpvInfo is what emitting a module found: the features it needs and the
// cooperative matrix shapes it multiplies.
struct SpvInfo {
    int features;
    List<int> coops;
}

// emitSPIRVWith compiles m, with packed dot products as plain integer code
// when noDot is set, and reports what it needs in info.
fn emitSPIRVWith(ref sir.Sh h, view sir.Module m, bool noDot, ref SpvInfo info, ref str errOut) : List<u8> {
    var s = Spv {
        h: h, m: m, next: 1, caps: List<int>(), exts: List<int>(), extSet: util.StrMap.new(), features: 0, noDot: noDot,
        coops: List<int>(), sgVars: util.IntMap.new(), header: List<int>(), entry: List<int>(), modes: List<int>(), debug: List<int>(),
        annot: List<int>(), types: List<int>(), funcs: List<int>(), glsl: 0, typeIDs: util.StrMap.new(), consts: util.StrMap.new(),
        funcIDs: util.IntMap.new(), ifaces: List<int>(), capSet: util.IntMap.new(), blocks: util.IntMap.new(),
        code: List<int>(), vars: List<int>(), cur: 0, dead: false, ret: sir.TVOID, main: false, precise: false, loopMerge: List<int>(),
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
    info.features = s.features;
    info.coops = s.coops;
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
    for w in s.exts { ref all.push(w); }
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

// extension declares a SPIR-V extension once.
fn extension(ref Spv s, view str n) {
    if s.extSet.get(n) >= 0 { return; }
    ref s.extSet.put(n, 1);
    wop(ref s.exts, OP_EXTENSION, strWords(n));
}

fn feature(ref Spv s, int f) { s.features = s.features | f; }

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
        if sc == sir.I8 || sc == sir.U8 {
            capability(ref s, CAP_INT8);
            feature(ref s, FEAT_INT8);
            return simpleType(ref s, "int8/{sc}", OP_TYPEINT, l2(8, sc == sir.I8 ? 1 : 0));
        }
        if sc == sir.I16 || sc == sir.U16 {
            capability(ref s, CAP_INT16);
            feature(ref s, FEAT_INT16);
            return simpleType(ref s, "int16/{sc}", OP_TYPEINT, l2(16, sc == sir.I16 ? 1 : 0));
        }
        if sc == sir.HALF {
            capability(ref s, CAP_FLOAT16);
            feature(ref s, FEAT_FLOAT16);
            return simpleType(ref s, "half", OP_TYPEFLOAT, l1(16));
        }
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
    if k == sir.TK_COOPMAT {
        let e = typ(ref s, s.h.tElem[t]);
        let scope = constInt(ref s, sir.TUINT, 3);   // Subgroup
        let rows = constInt(ref s, sir.TUINT, s.h.tN[t]);
        let cols = constInt(ref s, sir.TUINT, s.h.tStride[t]);
        let use = constInt(ref s, sir.TUINT, s.h.tUse[t]);
        capability(ref s, CAP_COOPMAT);
        extension(ref s, "SPV_KHR_cooperative_matrix");
        feature(ref s, FEAT_COOPMAT);
        return simpleType(ref s, "coop{t}", OP_TYPECOOPMAT, cat(l3(e, scope, rows), l2(cols, use)));
    }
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
    noContraction(ref s, code, i);
    i
}

fn valueT(ref Spv s, int code, int tid, view List<int> args) : int {
    let i = id(ref s);
    emit(ref s, code, cat(l2(tid, i), args));
    noContraction(ref s, code, i);
    i
}

// noContraction decorates a float arithmetic result of a @precise function
// NoContraction, so the driver rounds it on its own: no fused multiply-add,
// no reassociation.
fn noContraction(ref Spv s, int code, int i) {
    if !s.precise { return; }
    let arith = code == OP_FADD || code == OP_FSUB || code == OP_FMUL || code == OP_FDIV || code == OP_FREM ||
        code == OP_VECTORTIMESSCALAR || code == OP_MATRIXTIMESSCALAR || code == OP_MATRIXTIMESVECTOR || code == OP_MATRIXTIMESMATRIX || code == OP_DOT;
    if arith { decorate(ref s, i, DEC_NOCONTRACTION, List<int>()); }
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
    s.precise = sir.isPrecise(s.h, s.m, f);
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
            storageAccess(ref s, s.h.tElem[vt]);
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
            storageAccess(ref s, s.h.tElem[vt]);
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
            feature(ref s, FEAT_WORKGROUP);
            ref s.stageIdx.put(v, s.stagePtr.len());
            ref s.stagePtr.push(sp(g, SC_WORKGROUP, vt, false));
        }
        pi += 1;
    }
}

// smallWidths says which of 8-bit (1) and 16-bit (2) types t holds.
fn smallWidths(view sir.Sh h, int t) : int {
    let k = h.tKind[t];
    if k == sir.TK_SCALAR || k == sir.TK_VECTOR {
        let b = sir.scBits(h.tSc[t]);
        return b == 8 ? 1 : b == 16 ? 2 : 0;
    }
    if k == sir.TK_ARRAY { return smallWidths(h, h.tElem[t]); }
    if k == sir.TK_STRUCT {
        var r = 0;
        for f in h.tFields[t] { r = r | smallWidths(h, h.fdType[f]); }
        return r;
    }
    0
}

// storageAccess declares what a storage buffer of t needs to hold 8- and
// 16-bit values (SPV_KHR_8bit_storage, SPV_KHR_16bit_storage).
fn storageAccess(ref Spv s, int t) {
    let w = smallWidths(s.h, t);
    if (w & 1) != 0 {
        capability(ref s, CAP_STORAGE8);
        extension(ref s, "SPV_KHR_8bit_storage");
        feature(ref s, FEAT_STORAGE8);
    }
    if (w & 2) != 0 {
        capability(ref s, CAP_STORAGE16);
        extension(ref s, "SPV_KHR_16bit_storage");
        feature(ref s, FEAT_STORAGE16);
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
            if sir.scFloat(sc) { return value(ref s, OP_FNEGATE, t, l1(x)); }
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
    let f = sir.scFloat(sc);
    let sg = sir.scSigned(sc);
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
    if s.h.tKind[to] == sir.TK_COOPMAT {
        // a matrix's elements, converted one by one
        let code = if sir.scFloat(fs) && sir.scFloat(ts) { OP_FCONVERT } else if sir.scFloat(fs) { sir.scSigned(ts) ? OP_CONVERTFTOS : OP_CONVERTFTOU }
        else if sir.scFloat(ts) { sir.scSigned(fs) ? OP_CONVERTSTOF : OP_CONVERTUTOF } else if sir.scSigned(fs) { OP_SCONVERT } else { OP_UCONVERT };
        return value(ref s, code, to, l1(x));
    }
    if ts == sir.TBOOL {
        let code = if sir.scFloat(fs) { OP_FUNORDNOTEQUAL } else { OP_INOTEQUAL };
        let z = zeroOf(ref s, from);
        return value(ref s, code, to, l2(x, z));
    }
    if fs == sir.TBOOL {
        let one = oneOf(ref s, to);
        let zero = zeroOf(ref s, to);
        return value(ref s, OP_SELECT, to, l3(x, one, zero));
    }
    let ff = sir.scFloat(fs);
    let tf = sir.scFloat(ts);
    if ff && tf { return value(ref s, OP_FCONVERT, to, l1(x)); }
    if ff { return value(ref s, sir.scSigned(ts) ? OP_CONVERTFTOS : OP_CONVERTFTOU, to, l1(x)); }
    if tf { return value(ref s, sir.scSigned(fs) ? OP_CONVERTSTOF : OP_CONVERTUTOF, to, l1(x)); }
    // integers: change the width keeping the source's sign (sign- or zero-extending), then reinterpret
    let fb = sir.scBits(fs);
    let tb = sir.scBits(ts);
    var v = x;
    if fb != tb {
        let mid = sir.scSigned(fs) ? intOfWidth(tb, true) : intOfWidth(tb, false);
        v = value(ref s, sir.scSigned(fs) ? OP_SCONVERT : OP_UCONVERT, mid, l1(x));
        if mid == ts { return v; }
    }
    value(ref s, OP_BITCAST, to, l1(v))
}

// intOfWidth is the integer scalar type of the width and signedness.
fn intOfWidth(int bits, bool signed) : int {
    if bits == 8 { return signed ? sir.TI8 : sir.TU8; }
    if bits == 16 { return signed ? sir.TI16 : sir.TU16; }
    signed ? sir.TINT : sir.TUINT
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
    if sc == sir.THALF { return splat(ref s, t, constant(ref s, sir.THALF, 15360)); }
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
    if op >= sir.B_SGSIZE && op <= sir.B_SGELECT { return subgroup(ref s, e); }
    if op >= sir.B_DOT4I8 && op <= sir.B_DOT4SU8SAT { return dot4(ref s, e); }
    if op >= sir.B_COOPLOAD && op <= sir.B_COOPCONVERT { return coopOp(ref s, e); }
    if op == sir.B_PACKHALF2 { return ext(ref s, sir.TUINT, GLSL_PACKHALF2X16, exprs(ref s, s.h.eArgs[e])); }
    if op == sir.B_UNPACKHALF2 {
        let v2 = ref s.h.vec(sir.FLOAT, 2);
        return ext(ref s, v2, GLSL_UNPACKHALF2X16, exprs(ref s, s.h.eArgs[e]));
    }
    if op == sir.B_BITCAST { return value(ref s, OP_BITCAST, s.h.eT[e], l1(expr(ref s, s.h.eArgs[e][0]))); }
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
    let fl = sir.scFloat(sc);
    let sg = sir.scSigned(sc);
    if op == sir.B_ABS {
        if sir.scUnsigned(sc) { return args[0]; }
        return ext(ref s, t, if fl { GLSL_FABS } else { GLSL_SABS }, args);
    }
    if op == sir.B_MIN { return ext(ref s, t, if fl { GLSL_FMIN } else if sg { GLSL_SMIN } else { GLSL_UMIN }, args); }
    if op == sir.B_MAX { return ext(ref s, t, if fl { GLSL_FMAX } else if sg { GLSL_SMAX } else { GLSL_UMAX }, args); }
    if op == sir.B_CLAMP { return ext(ref s, t, if fl { GLSL_FCLAMP } else if sg { GLSL_SCLAMP } else { GLSL_UCLAMP }, args); }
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

// ---------------------------------------------------------------- compute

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

// sgVar is the Input variable of a subgroup built-in (a u32).
fn sgVar(ref Spv s, int b, view str n) : int {
    let have = s.sgVars.get(b);
    if have >= 0 { return have; }
    let g = builtinVar(ref s, sir.TUINT, SC_INPUT, b, n);
    ref s.sgVars.put(b, g);
    g
}

fn subgroup(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    let as = s.h.eArgs[e];
    capability(ref s, CAP_GNU);
    feature(ref s, FEAT_SUBGROUP);
    if op >= sir.B_SGSIZE && op <= sir.B_NUMSG {
        let b = match op {
            53 => BI_SUBGROUPSIZE, 54 => BI_SUBGROUPLOCALID, 55 => BI_SUBGROUPID, _ => BI_NUMSUBGROUPS,
        };
        let g = sgVar(ref s, b, sir.builtinName(op));
        let ld = value(ref s, OP_LOAD, sir.TUINT, l1(g));
        return value(ref s, OP_BITCAST, sir.TINT, l1(ld));
    }
    let scope = constInt(ref s, sir.TUINT, 3);    // Subgroup
    if op == sir.B_SGELECT { return value(ref s, OP_GNU_ELECT, sir.TBOOL, l1(scope)); }
    let x = expr(ref s, as[0]);
    if op == sir.B_SGALL || op == sir.B_SGANY {
        capability(ref s, CAP_GNU_VOTE);
        feature(ref s, FEAT_SUBGROUP_VOTE);
        return value(ref s, op == sir.B_SGALL ? OP_GNU_ALL : OP_GNU_ANY, sir.TBOOL, l2(scope, x));
    }
    if op == sir.B_SGBALLOT || op == sir.B_SGBALLOTCOUNT {
        capability(ref s, CAP_GNU_BALLOT);
        feature(ref s, FEAT_SUBGROUP_BALLOT);
        let u4 = ref s.h.vec(sir.UINT, 4);
        let bal = value(ref s, OP_GNU_BALLOT, u4, l2(scope, x));
        if op == sir.B_SGBALLOTCOUNT {
            let n = value(ref s, OP_GNU_BALLOTBITCOUNT, sir.TUINT, l3(scope, 0, bal));
            return value(ref s, OP_BITCAST, sir.TINT, l1(n));
        }
        var ws = List<int>();
        for i in 0..4 { ref ws.push(value(ref s, OP_COMPOSITEEXTRACT, sir.TUINT, l2(bal, i))); }
        return value(ref s, OP_COMPOSITECONSTRUCT, s.h.eT[e], ws);
    }
    let xt = ref s.h.exprType(as[0]);
    let sc = s.h.scalarOf(xt);
    if sir.scBits(sc) < 32 { feature(ref s, FEAT_SUBGROUP_EXTENDED); }
    if op == sir.B_SGBCASTFIRST {
        capability(ref s, CAP_GNU_BALLOT);
        feature(ref s, FEAT_SUBGROUP_BALLOT);
        return value(ref s, OP_GNU_BROADCASTFIRST, xt, l2(scope, x));
    }
    if op == sir.B_SGBCAST && s.h.eKind[as[1]] == sir.E_CONST {
        // a constant lane (SPIR-V 1.3 takes no other in OpGroupNonUniformBroadcast)
        capability(ref s, CAP_GNU_BALLOT);
        feature(ref s, FEAT_SUBGROUP_BALLOT);
        let lane = constInt(ref s, sir.TUINT, s.h.eBits[as[1]]);
        return value(ref s, OP_GNU_BROADCAST, xt, l3(scope, x, lane));
    }
    if op == sir.B_SGBCAST || op == sir.B_SGSHUFFLE || op == sir.B_SGSHUFFLEXOR {
        capability(ref s, CAP_GNU_SHUFFLE);
        feature(ref s, FEAT_SUBGROUP_SHUFFLE);
        let lane = expr(ref s, as[1]);
        let lu = value(ref s, OP_BITCAST, sir.TUINT, l1(lane));
        return value(ref s, op == sir.B_SGSHUFFLEXOR ? OP_GNU_SHUFFLEXOR : OP_GNU_SHUFFLE, xt, l3(scope, x, lu));
    }
    // reductions and scans
    capability(ref s, CAP_GNU_ARITH);
    feature(ref s, FEAT_SUBGROUP_ARITH);
    let f = sir.scFloat(sc);
    let sg = sir.scSigned(sc);
    let code = match op {
        57 => f ? OP_GNU_FADD : OP_GNU_IADD,
        58 => f ? OP_GNU_FMIN : sg ? OP_GNU_SMIN : OP_GNU_UMIN,
        59 => f ? OP_GNU_FMAX : sg ? OP_GNU_SMAX : OP_GNU_UMAX,
        60 => OP_GNU_AND,
        61 => OP_GNU_OR,
        62 => OP_GNU_XOR,
        _ => f ? OP_GNU_FADD : OP_GNU_IADD,
    };
    let gop = op == sir.B_SGINCADD ? 1 : op == sir.B_SGEXCADD ? 2 : 0;    // Reduce, InclusiveScan, ExclusiveScan
    value(ref s, code, xt, l3(scope, gop, x))
}

// dot4 is a dot product of two u32s, each four 8-bit integers: signed,
// unsigned, or signed by unsigned, with a saturating accumulate in the
// Sat forms. Without SPV_KHR_integer_dot_product (noDot) it is plain
// integer code: the bytes extracted, multiplied and added.
fn dot4(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    let as = s.h.eArgs[e];
    let t = s.h.eT[e];
    let args = exprs(ref s, as);
    let sat = op >= sir.B_DOT4I8SAT;
    let kind = (op - sir.B_DOT4I8) % 3;     // 0 signed, 1 unsigned, 2 signed by unsigned
    feature(ref s, FEAT_INT_DOT);
    if !s.noDot {
        capability(ref s, CAP_DOT);
        capability(ref s, CAP_DOT_PACKED);
        extension(ref s, "SPV_KHR_integer_dot_product");
        var code = if kind == 0 { OP_SDOT } else if kind == 1 { OP_UDOT } else { OP_SUDOT };
        if sat {
            code += 3;
            return value(ref s, code, t, l4(args[0], args[1], args[2], 0));
        }
        return value(ref s, code, t, l3(args[0], args[1], 0));
    }
    let signed = t == sir.TINT;
    var a = args[0];
    var b = args[1];
    if signed {
        a = value(ref s, OP_BITCAST, t, l1(a));
        b = value(ref s, OP_BITCAST, t, l1(b));
    }
    let eight = constInt(ref s, sir.TINT, 8);
    var sum = constInt(ref s, t, 0);
    for k in 0..4 {
        let off = constInt(ref s, sir.TINT, 8 * k);
        let ea = value(ref s, kind != 1 ? OP_BITFIELDSEXTRACT : OP_BITFIELDUEXTRACT, t, l3(a, off, eight));
        let eb = value(ref s, kind == 0 ? OP_BITFIELDSEXTRACT : OP_BITFIELDUEXTRACT, t, l3(b, off, eight));
        let pr = value(ref s, OP_IMUL, t, l2(ea, eb));
        sum = value(ref s, OP_IADD, t, l2(sum, pr));
    }
    if !sat { return sum; }
    // acc + sum, clamped to the type's range
    let acc = args[2];
    let r = value(ref s, OP_IADD, t, l2(acc, sum));
    if !signed {
        let ov = value(ref s, OP_ULESSTHAN, sir.TBOOL, l2(r, acc));
        return value(ref s, OP_SELECT, t, l3(ov, constInt(ref s, t, -1), r));
    }
    let z = constInt(ref s, t, 0);
    let pos = value(ref s, OP_SGREATERTHAN, sir.TBOOL, l2(sum, z));
    let lt = value(ref s, OP_SLESSTHAN, sir.TBOOL, l2(r, acc));
    let up = value(ref s, OP_LOGICALAND, sir.TBOOL, l2(pos, lt));
    let neg = value(ref s, OP_SLESSTHAN, sir.TBOOL, l2(sum, z));
    let gt = value(ref s, OP_SGREATERTHAN, sir.TBOOL, l2(r, acc));
    let down = value(ref s, OP_LOGICALAND, sir.TBOOL, l2(neg, gt));
    let r1 = value(ref s, OP_SELECT, t, l3(up, constInt(ref s, t, 2147483647), r));
    value(ref s, OP_SELECT, t, l3(down, constInt(ref s, t, -2147483648), r1))
}

// coopOp is a cooperative matrix operation (SPV_KHR_cooperative_matrix).
fn coopOp(ref Spv s, int e) : int {
    let op = s.h.eI[e];
    let as = s.h.eArgs[e];
    let t = s.h.eT[e];
    if op == sir.B_COOPLOAD {
        let p = place(ref s, as[0]);
        let stride = expr(ref s, as[1]);
        let layout = constInt(ref s, sir.TUINT, s.h.eBits[as[2]]);
        return value(ref s, OP_COOPLOAD, t, l3(p.id, layout, stride));
    }
    if op == sir.B_COOPSTORE {
        let m = expr(ref s, as[0]);
        let p = place(ref s, as[1]);
        let stride = expr(ref s, as[2]);
        let layout = constInt(ref s, sir.TUINT, s.h.eBits[as[3]]);
        emit(ref s, OP_COOPSTORE, l4(p.id, m, layout, stride));
        return 0;
    }
    if op == sir.B_COOPMULADD {
        let at = ref s.h.exprType(as[0]);
        let bt = ref s.h.exprType(as[1]);
        let args = exprs(ref s, as);
        var ops = 0;
        if sir.scSigned(s.h.tElem[at]) { ops = ops | 1; }
        if sir.scSigned(s.h.tElem[bt]) { ops = ops | 2; }
        if sir.scSigned(s.h.tElem[t]) { ops = ops | 12; }
        addCoop(ref s.coops, [s.h.tN[t], s.h.tStride[t], s.h.tStride[at], s.h.tElem[at], s.h.tElem[bt], s.h.tElem[t]]);
        var w = l3(args[0], args[1], args[2]);
        if ops != 0 { ref w.push(ops); }
        return value(ref s, OP_COOPMULADD, t, w);
    }
    if op == sir.B_COOPLEN {
        let mt = ref s.h.exprType(as[0]);
        let n = value(ref s, OP_COOPLENGTH, sir.TUINT, l1(typ(ref s, mt)));
        return value(ref s, OP_BITCAST, sir.TINT, l1(n));
    }
    if op == sir.B_COOPGET || op == sir.B_COOPSET {
        // an element: through a variable holding the matrix
        let mt = ref s.h.exprType(as[0]);
        let m = expr(ref s, as[0]);
        let tmp = localVar(ref s, typ(ref s, mt), "");
        emit(ref s, OP_STORE, l2(tmp, m));
        let i = expr(ref s, as[1]);
        let et = s.h.tElem[mt];
        let pt = ptrType(ref s, SC_FUNCTION, typ(ref s, et));
        let ep = valueT(ref s, OP_ACCESSCHAIN, pt, l2(tmp, i));
        if op == sir.B_COOPGET { return value(ref s, OP_LOAD, et, l1(ep)); }
        let v = expr(ref s, as[2]);
        emit(ref s, OP_STORE, l2(ep, v));
        return value(ref s, OP_LOAD, mt, l1(tmp));
    }
    if op == sir.B_COOPFILL {
        let v = expr(ref s, as[0]);
        return value(ref s, OP_COMPOSITECONSTRUCT, t, l1(v));
    }
    if op == sir.B_COOPSCALE {
        let m = expr(ref s, as[0]);
        let k = expr(ref s, as[1]);
        if sir.scFloat(s.h.tElem[t]) { return value(ref s, OP_MATRIXTIMESSCALAR, t, l2(m, k)); }
        let km = value(ref s, OP_COMPOSITECONSTRUCT, t, l1(k));
        return value(ref s, OP_IMUL, t, l2(m, km));
    }
    // B_COOPCONVERT
    let from = ref s.h.exprType(as[0]);
    let x = expr(ref s, as[0]);
    convert(ref s, x, from, t)
}
