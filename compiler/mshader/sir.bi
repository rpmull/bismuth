// sir: the shader IR (a port of compiler/shader/ir.go): a small typed,
// structured IR for one shader entry point, built from the checked AST of
// a function marked @vertex, @fragment or @compute, read by the SPIR-V,
// MSL and HLSL emitters.
//
// Representation: one Sh table holds every shader type, variable,
// expression, statement and function as parallel lists by id. Types are
// interned (scalars, mat4, textures, samplers and void have fixed ids;
// vectors and arrays are made once per shape; one struct per Bismuth
// struct), so two types are equal when their ids are.

import util;

const VERTEX = 0;
const FRAGMENT = 1;
const COMPUTE = 2;

fn stageName(int s) : str {
    match s {
        0 => "vertex",
        1 => "fragment",
        _ => "compute",
    }
}

// scalar kinds (a scalar's kind is also its type id)
const BOOL = 0;
const INT = 1;
const UINT = 2;
const FLOAT = 3;
const I8 = 12;
const U8 = 13;
const I16 = 14;
const U16 = 15;
const HALF = 16;

// scFloat, scSigned and scUnsigned sort scalar kinds; scBits is a kind's width.
fn scFloat(int sc) : bool { sc == FLOAT || sc == HALF }
fn scSigned(int sc) : bool { sc == INT || sc == I8 || sc == I16 }
fn scUnsigned(int sc) : bool { sc == UINT || sc == U8 || sc == U16 }
fn scInt(int sc) : bool { scSigned(sc) || scUnsigned(sc) }
fn scBits(int sc) : int {
    if sc == I8 || sc == U8 { return 8; }
    if sc == I16 || sc == U16 || sc == HALF { return 16; }
    32
}

// type kinds
const TK_SCALAR = 0;
const TK_VECTOR = 1;
const TK_MATRIX = 2;
const TK_ARRAY = 3;
const TK_STRUCT = 4;
const TK_TEXTURE = 5;
const TK_SAMPLER = 6;
const TK_BUFFER = 7;
const TK_VOID = 8;
const TK_IMAGE = 9;      // StorageImage2D<T>: tSc the texel's scalar kind, tN its components (1 or 4)
const TK_COOPMAT = 10;   // CoopMatA/B/Acc<E, [R][C]E>: tElem the element scalar, tN rows, tStride columns, tUse the use

// fixed type ids
const TBOOL = 0;
const TINT = 1;
const TUINT = 2;
const TFLOAT = 3;
const TMAT4 = 4;
const TTEXTURE = 5;
const TSAMPLER = 6;
const TVOID = 7;
const TDEPTHTEX = 8;     // DepthTexture2D: a TK_TEXTURE of variant TEX_DEPTH
const TSAMPLERCMP = 9;   // SamplerCmp: a TK_SAMPLER of variant SMP_COMPARE
const TTEXCUBE = 10;     // TextureCube: a TK_TEXTURE of variant TEX_CUBE
const TTEXARRAY = 11;    // Texture2DArray: a TK_TEXTURE of variant TEX_ARRAY
const TI8 = 12;          // the 8- and 16-bit scalars (their kinds are these ids)
const TU8 = 13;
const TI16 = 14;
const TU16 = 15;
const THALF = 16;

// cooperative matrix uses: tUse of a TK_COOPMAT type (the SPIR-V MatrixUse)
const USE_A = 0;
const USE_B = 1;
const USE_ACC = 2;

// texture variants: tN of a TK_TEXTURE type (and ShaderBinding.size of
// a texture binding: ShaderTextureKind)
const TEX_2D = 0;
const TEX_DEPTH = 1;
const TEX_CUBE = 2;
const TEX_ARRAY = 3;

// sampler variants: tN of a TK_SAMPLER type
const SMP_PLAIN = 0;
const SMP_COMPARE = 1;

// expression kinds
const E_CONST = 0;
const E_REF = 1;
const E_MEMBER = 2;
const E_INDEX = 3;
const E_SWIZZLE = 4;
const E_UNARY = 5;
const E_BINARY = 6;
const E_CALL = 7;
const E_BUILTIN = 8;
const E_CONSTRUCT = 9;
const E_CONVERT = 10;
const E_SELECT = 11;
const E_BUFELEM = 12;

// statement kinds
const S_LOCAL = 0;
const S_ASSIGN = 1;
const S_IF = 2;
const S_LOOP = 3;
const S_BREAK = 4;
const S_CONTINUE = 5;
const S_RETURN = 6;
const S_DISCARD = 7;
const S_EVAL = 8;

// built-in functions
const B_ABS = 0;
const B_MIN = 1;
const B_MAX = 2;
const B_CLAMP = 3;
const B_MIX = 4;
const B_STEP = 5;
const B_SMOOTHSTEP = 6;
const B_FLOOR = 7;
const B_CEIL = 8;
const B_ROUND = 9;
const B_TRUNC = 10;
const B_FRACT = 11;
const B_SQRT = 12;
const B_INVERSESQRT = 13;
const B_POW = 14;
const B_EXP = 15;
const B_EXP2 = 16;
const B_LOG = 17;
const B_LOG2 = 18;
const B_SIN = 19;
const B_COS = 20;
const B_TAN = 21;
const B_ASIN = 22;
const B_ACOS = 23;
const B_ATAN = 24;
const B_ATAN2 = 25;
const B_DOT = 26;
const B_CROSS = 27;
const B_LENGTH = 28;
const B_DISTANCE = 29;
const B_NORMALIZE = 30;
const B_REFLECT = 31;
const B_TRANSPOSE = 32;
const B_SAMPLE = 33;
const B_SAMPLELEVEL = 34;
const B_LOAD = 35;
const B_TEXSIZE = 36;
const B_DDX = 37;
const B_DDY = 38;
const B_FWIDTH = 39;
const B_ALL = 40;
const B_ANY = 41;
const B_SAMPLECMP = 42;     // a comparison sample: implicit level in fragment stages
const B_SAMPLECMPLZ = 43;   // a comparison sample of level 0
const B_IMGLOAD = 44;       // StorageImage2D.load(image, ivec2)
const B_IMGSTORE = 45;      // StorageImage2D.store(image, ivec2, texel): void
const B_IMGSIZE = 46;       // StorageImage2D.size(image)
const B_IMGATOMICADD = 47;  // StorageImage2D.atomicAdd(image, ivec2, v): the texel before
const B_BUFATOMICADD = 48;  // MutSlice.atomicAdd(element, v): args are a BufElem place and v; the element before
// barriers (void): control and workgroup memory, control and storage
// (and workgroup) memory, then the memory-only ones
const B_WGBARRIER = 49;
const B_STORAGEBARRIER = 50;
const B_WGMEMBARRIER = 51;
const B_STORAGEMEMBARRIER = 52;
// subgroups: size, this invocation's lane, this subgroup's index in the
// workgroup and the workgroup's subgroups; reductions, scans, broadcasts,
// shuffles and votes
const B_SGSIZE = 53;
const B_SGINVID = 54;
const B_SGID = 55;
const B_NUMSG = 56;
const B_SGADD = 57;
const B_SGMIN = 58;
const B_SGMAX = 59;
const B_SGAND = 60;
const B_SGOR = 61;
const B_SGXOR = 62;
const B_SGINCADD = 63;
const B_SGEXCADD = 64;
const B_SGBCAST = 65;
const B_SGBCASTFIRST = 66;
const B_SGSHUFFLE = 67;
const B_SGSHUFFLEXOR = 68;
const B_SGBALLOT = 69;      // [4]u32
const B_SGBALLOTCOUNT = 70;
const B_SGALL = 71;
const B_SGANY = 72;
const B_SGELECT = 73;
// packed 4x8-bit dot products of two u32s: signed, unsigned, signed by
// unsigned, then the saturating accumulate forms (a third argument)
const B_DOT4I8 = 74;
const B_DOT4U8 = 75;
const B_DOT4SU8 = 76;
const B_DOT4I8SAT = 77;
const B_DOT4U8SAT = 78;
const B_DOT4SU8SAT = 79;
const B_PACKHALF2 = 80;     // vec2 -> u32 (two f16)
const B_UNPACKHALF2 = 81;   // u32 -> vec2
const B_BITCAST = 82;       // the same bits as eT (core.bitcast, f16.fromBits/toBits): f32 <-> i32/u32, f16 <-> u16/i16
// cooperative matrices: load(element place, stride, layout const),
// store(matrix, element place, stride, layout const) (void), mulAdd(a, b,
// c), length, get(m, i), set(m, i, v) (a new matrix), fill(v), scale(m,
// s), convert(m) (to eT)
const B_COOPLOAD = 83;
const B_COOPSTORE = 84;
const B_COOPMULADD = 85;
const B_COOPLEN = 86;
const B_COOPGET = 87;
const B_COOPSET = 88;
const B_COOPFILL = 89;
const B_COOPSCALE = 90;
const B_COOPCONVERT = 91;

// hasEffect reports whether a built-in writes memory or works with other
// invocations: it is evaluated where it is written, once, even when its
// value is unused.
fn hasEffect(int b) : bool {
    b == B_IMGSTORE || b == B_IMGATOMICADD || b == B_BUFATOMICADD || (b >= B_WGBARRIER && b <= B_STORAGEMEMBARRIER)
        || (b >= B_SGADD && b <= B_SGELECT) || b == B_COOPSTORE || b == B_COOPLOAD || b == B_COOPMULADD
}

// isSubgroupOp reports whether a built-in exchanges values within the subgroup.
fn isSubgroupOp(int b) : bool { b >= B_SGADD && b <= B_SGELECT }

fn builtinName(int b) : str {
    match b {
        0 => "abs", 1 => "min", 2 => "max", 3 => "clamp", 4 => "mix", 5 => "step", 6 => "smoothstep", 7 => "floor",
        8 => "ceil", 9 => "round", 10 => "trunc", 11 => "fract", 12 => "sqrt", 13 => "inverseSqrt", 14 => "pow",
        15 => "exp", 16 => "exp2", 17 => "log", 18 => "log2", 19 => "sin", 20 => "cos", 21 => "tan", 22 => "asin",
        23 => "acos", 24 => "atan", 25 => "atan2", 26 => "dot", 27 => "cross", 28 => "length", 29 => "distance",
        30 => "normalize", 31 => "reflect", 32 => "transpose", 33 => "sample", 34 => "sampleLevel", 35 => "load",
        36 => "textureSize", 37 => "ddx", 38 => "ddy", 39 => "fwidth", 40 => "all", 41 => "any", 42 => "sampleCompare",
        43 => "sampleCompareLevelZero", 44 => "imageLoad", 45 => "imageStore", 46 => "imageSize", 47 => "imageAtomicAdd",
        48 => "atomicAdd", 49 => "workgroupBarrier", 50 => "storageBarrier", 51 => "workgroupMemoryBarrier",
        52 => "storageMemoryBarrier", 53 => "subgroupSize", 54 => "subgroupInvocationId", 55 => "subgroupId",
        56 => "numSubgroups", 57 => "subgroupAdd", 58 => "subgroupMin", 59 => "subgroupMax", 60 => "subgroupAnd",
        61 => "subgroupOr", 62 => "subgroupXor", 63 => "subgroupInclusiveAdd", 64 => "subgroupExclusiveAdd",
        65 => "subgroupBroadcast", 66 => "subgroupBroadcastFirst", 67 => "subgroupShuffle", 68 => "subgroupShuffleXor",
        69 => "subgroupBallot", 70 => "subgroupBallotCount", 71 => "subgroupAll", 72 => "subgroupAny", 73 => "subgroupElect",
        74 => "dot4I8Packed", 75 => "dot4U8Packed", 76 => "dot4I8U8Packed", 77 => "dot4I8PackedSat", 78 => "dot4U8PackedSat",
        79 => "dot4I8U8PackedSat", 80 => "packHalf2x16", 81 => "unpackHalf2x16", 82 => "bitcast", 83 => "CoopMat.load",
        84 => "CoopMat.store", 85 => "coopMulAdd", 86 => "CoopMat.len", 87 => "CoopMat.get", 88 => "CoopMat.with",
        89 => "CoopMat.fill", 90 => "CoopMat.scale", _ => "CoopMat.convert",
    }
}

// entry parameter kinds
const P_VERTEX = 0;
const P_VARYINGS = 1;
const P_UNIFORM = 2;
const P_TEXTURE = 3;
const P_SAMPLER = 4;
const P_STORAGE = 5;
const P_BUILTIN = 6;
const P_IMAGE = 7;       // a StorageImage2D<T>
const P_WORKGROUP = 8;   // @workgroup(n) MutSlice<T>: n elements shared by the workgroup (no binding)

// system values
const BV_VERTEXINDEX = 0;
const BV_INSTANCEINDEX = 1;
const BV_FRONTFACING = 2;
const BV_GLOBALID = 3;
const BV_LOCALID = 4;
const BV_GROUPID = 5;
const BV_LOCALINDEX = 6;

fn builtinVarName(int b) : str {
    match b {
        0 => "vertexIndex", 1 => "instanceIndex", 2 => "frontFacing", 3 => "globalId", 4 => "localId", 5 => "groupId",
        _ => "localIndex",
    }
}

// vertex formats
const F_NONE = 0;
const F_FLOAT = 1;
const F_INT = 5;
const F_UINT = 9;
const F_UNORM8X4 = 13;

// binding kinds
const BIND_UNIFORM = 0;
const BIND_TEXTURE = 1;
const BIND_SAMPLER = 2;
const BIND_STORAGE = 3;
const BIND_STORAGE_RO = 4;
const BIND_STORAGE_IMAGE = 5;

struct Sh {
    // types
    List<int> tKind;
    List<int> tSc;          // scalar kind of a scalar or vector
    List<int> tElem;        // array or buffer element
    List<int> tN;           // vector, matrix or array size
    List<int> tStride;      // array or buffer stride
    List<bool> tRO;         // read-only buffer
    List<bool> tWG;         // a workgroup buffer (tN elements) rather than a storage buffer
    List<int> tUse;         // a cooperative matrix's use (USE_A, USE_B, USE_ACC)
    List<str> tName;        // struct
    List<List<int>> tFields;
    List<int> tSize;
    List<int> tAlign;
    util.IntMap vecs;       // scalar kind * 8 + n -> vector type
    util.StrMap arrays;     // "elem/n/stride" -> array type
    // struct fields
    List<str> fdName;
    List<int> fdType;
    List<int> fdOffset;
    List<bool> fdPosition;
    List<bool> fdDepth;
    List<bool> fdFlat;
    List<int> fdFormat;
    // variables
    List<str> vName;
    List<int> vT;
    List<int> vID;
    // expressions
    List<int> eKind;
    List<int> eT;           // Const, Builtin, Construct, Convert: the type
    List<int> eBits;        // Const
    List<int> eVar;         // Ref, BufElem (the buffer)
    List<int> eX;           // Member/Index/Swizzle/Unary/Convert X, Binary L, Select C
    List<int> eY;           // Index I, Binary R, Select A, BufElem I
    List<int> eZ;           // Select B
    List<int> eI;           // Member index, Builtin op
    List<str> eOp;          // Unary, Binary
    List<List<int>> eArgs;  // Call, Builtin, Construct args; Swizzle components
    List<int> eFn;          // Call
    // statements
    List<int> sKind;
    List<int> sVar;         // Local
    List<int> sX;           // Local init, Assign L, If/Loop condition, Return/Eval X (-1 none)
    List<int> sY;           // Assign R
    List<List<int>> sL1;    // If then, Loop body
    List<List<int>> sL2;    // If else, Loop cont
    // functions
    List<str> fnName;
    List<List<int>> fnParams;
    List<int> fnRet;
    List<List<int>> fnBody;
    List<bool> fnDiscards;
    List<bool> fnPrecise;   // @precise: float arithmetic rounded op by op, never contracted or reassociated

    fn addType(ref self, int k) : int {
        let id = self.tKind.len();
        ref self.tKind.push(k);
        ref self.tSc.push(0);
        ref self.tElem.push(-1);
        ref self.tN.push(0);
        ref self.tStride.push(0);
        ref self.tRO.push(false);
        ref self.tWG.push(false);
        ref self.tUse.push(0);
        ref self.tName.push("");
        ref self.tFields.push(List<int>());
        ref self.tSize.push(0);
        ref self.tAlign.push(0);
        id
    }

    // vec returns the interned vector type.
    fn vec(ref self, int sc, int n) : int {
        let key = sc * 8 + n;
        let have = self.vecs.get(key);
        if have >= 0 { return have; }
        let t = ref self.addType(TK_VECTOR);
        self.tSc[t] = sc;
        self.tN[t] = n;
        ref self.vecs.put(key, t);
        t
    }

    // image returns the interned StorageImage2D type of n-component
    // texels of scalar kind sc.
    fn image(ref self, int sc, int n) : int {
        let key = 1000 + sc * 8 + n;
        let have = self.vecs.get(key);
        if have >= 0 { return have; }
        let t = ref self.addType(TK_IMAGE);
        self.tSc[t] = sc;
        self.tN[t] = n;
        ref self.vecs.put(key, t);
        t
    }

    // texelType is a storage image's texel: a scalar or a vec4.
    fn texelType(ref self, int img) : int {
        if self.tN[img] == 1 { return self.tSc[img]; }
        ref self.vec(self.tSc[img], self.tN[img])
    }

    // arr returns the interned array type.
    fn arr(ref self, int e, int n, int stride) : int {
        let key = "{e}/{n}/{stride}";
        let have = self.arrays.get(key);
        if have >= 0 { return have; }
        let t = ref self.addType(TK_ARRAY);
        self.tElem[t] = e;
        self.tN[t] = n;
        self.tStride[t] = stride;
        ref self.arrays.put(key, t);
        t
    }

    fn newStruct(ref self, str name, int size, int align) : int {
        let t = ref self.addType(TK_STRUCT);
        self.tName[t] = name;
        self.tSize[t] = size;
        self.tAlign[t] = align;
        t
    }

    fn newBuffer(ref self, int elem, int stride, bool ro) : int {
        let t = ref self.addType(TK_BUFFER);
        self.tElem[t] = elem;
        self.tStride[t] = stride;
        self.tRO[t] = ro;
        t
    }

    // wgBuffer is a workgroup buffer of n elements: a @workgroup(n) MutSlice<T>.
    fn wgBuffer(ref self, int elem, int stride, int n) : int {
        let t = ref self.newBuffer(elem, stride, false);
        self.tWG[t] = true;
        self.tN[t] = n;
        t
    }

    // coop returns the interned cooperative matrix type of rows x cols
    // elements of scalar type e and the use.
    fn coop(ref self, int e, int rows, int cols, int use) : int {
        let key = "coop{e}/{rows}/{cols}/{use}";
        let have = self.arrays.get(key);
        if have >= 0 { return have; }
        let t = ref self.addType(TK_COOPMAT);
        self.tElem[t] = e;
        self.tN[t] = rows;
        self.tStride[t] = cols;
        self.tUse[t] = use;
        ref self.arrays.put(key, t);
        t
    }

    fn addField(ref self, int st, str name, int t, int offset, int format) : int {
        let f = self.fdName.len();
        ref self.fdName.push(name);
        ref self.fdType.push(t);
        ref self.fdOffset.push(offset);
        ref self.fdPosition.push(false);
        ref self.fdDepth.push(false);
        ref self.fdFlat.push(false);
        ref self.fdFormat.push(format);
        ref self.tFields[st].push(f);
        f
    }

    // typeStr is Type.String().
    fn typeStr(view self, int t) : str {
        let k = self.tKind[t];
        if k == TK_SCALAR { return scalarStr(self.tSc[t]); }
        if k == TK_VECTOR {
            let p = match self.tSc[t] { 0 => "b", 1 => "i", 2 => "u", _ => "" };
            return "{p}vec{self.tN[t]}";
        }
        if k == TK_MATRIX { return "mat{self.tN[t]}"; }
        if k == TK_ARRAY { return "[{self.tN[t]}]{self.typeStr(self.tElem[t])}"; }
        if k == TK_STRUCT { return self.tName[t]; }
        if k == TK_TEXTURE { return texName(self.tN[t]); }
        if k == TK_SAMPLER { return self.tN[t] == SMP_COMPARE ? "SamplerCmp" : "Sampler"; }
        if k == TK_BUFFER { return "Slice<{self.typeStr(self.tElem[t])}>"; }
        if k == TK_COOPMAT {
            let u = match self.tUse[t] { 0 => "CoopMatA", 1 => "CoopMatB", _ => "CoopMatAcc" };
            let e = self.typeStr(self.tElem[t]);
            return "{u}<{e}, [{self.tN[t]}][{self.tStride[t]}]{e}>";
        }
        if k == TK_IMAGE {
            let e = self.tN[t] == 4 ? "vec4" : scalarStr(self.tSc[t]);
            return "StorageImage2D<{e}>";
        }
        "void"
    }

    fn isResource(view self, int t) : bool {
        let k = self.tKind[t];
        k == TK_TEXTURE || k == TK_SAMPLER || k == TK_BUFFER || k == TK_IMAGE
    }

    // isWG reports whether t is a workgroup buffer.
    fn isWG(view self, int t) : bool { self.tKind[t] == TK_BUFFER && self.tWG[t] }

    // scalarOf returns the scalar type (or element scalar of a vector) of
    // t, or -1.
    fn scalarOf(view self, int t) : int {
        let k = self.tKind[t];
        if k == TK_SCALAR { return t; }
        if k == TK_VECTOR { return self.tSc[t]; }
        if k == TK_MATRIX { return TFLOAT; }
        if k == TK_COOPMAT { return self.tElem[t]; }
        -1
    }

    // column is a matrix's column type (read-only callers use colOf).
    fn column(ref self, int m) : int { ref self.vec(FLOAT, self.tN[m]) }

    fn newVar(ref self, str name, int t, int id) : int {
        let v = self.vName.len();
        ref self.vName.push(name);
        ref self.vT.push(t);
        ref self.vID.push(id);
        v
    }

    fn addExpr(ref self, int k) : int {
        let e = self.eKind.len();
        ref self.eKind.push(k);
        ref self.eT.push(-1);
        ref self.eBits.push(0);
        ref self.eVar.push(-1);
        ref self.eX.push(-1);
        ref self.eY.push(-1);
        ref self.eZ.push(-1);
        ref self.eI.push(0);
        ref self.eOp.push("");
        ref self.eArgs.push(List<int>());
        ref self.eFn.push(-1);
        e
    }

    fn cnst(ref self, int sc, int bits) : int {
        let e = ref self.addExpr(E_CONST);
        self.eT[e] = sc;
        self.eBits[e] = bits & 4294967295;
        e
    }

    fn ref_(ref self, int v) : int {
        let e = ref self.addExpr(E_REF);
        self.eVar[e] = v;
        e
    }

    fn member(ref self, int x, int i) : int {
        let e = ref self.addExpr(E_MEMBER);
        self.eX[e] = x;
        self.eI[e] = i;
        e
    }

    fn index(ref self, int x, int i) : int {
        let e = ref self.addExpr(E_INDEX);
        self.eX[e] = x;
        self.eY[e] = i;
        e
    }

    fn swizzle(ref self, int x, List<int> comps) : int {
        let e = ref self.addExpr(E_SWIZZLE);
        self.eX[e] = x;
        self.eArgs[e] = comps;
        e
    }

    fn unary(ref self, str op, int x) : int {
        let e = ref self.addExpr(E_UNARY);
        self.eOp[e] = op;
        self.eX[e] = x;
        e
    }

    fn binary(ref self, str op, int l, int r) : int {
        let e = ref self.addExpr(E_BINARY);
        self.eOp[e] = op;
        self.eX[e] = l;
        self.eY[e] = r;
        e
    }

    fn call(ref self, int f, List<int> args) : int {
        let e = ref self.addExpr(E_CALL);
        self.eFn[e] = f;
        self.eArgs[e] = args;
        e
    }

    fn builtin(ref self, int op, List<int> args, int t) : int {
        let e = ref self.addExpr(E_BUILTIN);
        self.eI[e] = op;
        self.eArgs[e] = args;
        self.eT[e] = t;
        e
    }

    fn construct(ref self, int t, List<int> args) : int {
        let e = ref self.addExpr(E_CONSTRUCT);
        self.eT[e] = t;
        self.eArgs[e] = args;
        e
    }

    fn convert(ref self, int t, int x) : int {
        let e = ref self.addExpr(E_CONVERT);
        self.eT[e] = t;
        self.eX[e] = x;
        e
    }

    fn select(ref self, int c, int a, int b) : int {
        let e = ref self.addExpr(E_SELECT);
        self.eX[e] = c;
        self.eY[e] = a;
        self.eZ[e] = b;
        e
    }

    fn bufElem(ref self, int buf, int i) : int {
        let e = ref self.addExpr(E_BUFELEM);
        self.eVar[e] = buf;
        self.eY[e] = i;
        e
    }

    // exprType is Expr.Type(). It may intern a vector type.
    fn exprType(ref self, int e) : int {
        let k = self.eKind[e];
        if k == E_CONST || k == E_BUILTIN || k == E_CONSTRUCT || k == E_CONVERT { return self.eT[e]; }
        if k == E_REF { return self.vT[self.eVar[e]]; }
        if k == E_MEMBER || k == E_INDEX {
            let xt = ref self.exprType(self.eX[e]);
            let xk = self.tKind[xt];
            if k == E_MEMBER && xk == TK_STRUCT { return self.fdType[self.tFields[xt][self.eI[e]]]; }
            if k == E_INDEX && xk == TK_ARRAY { return self.tElem[xt]; }
            if xk == TK_VECTOR { return self.tSc[xt]; }
            if xk == TK_MATRIX { return ref self.column(xt); }
            panic("shader: member of {self.typeStr(xt)}");
        }
        if k == E_SWIZZLE {
            let xt = ref self.exprType(self.eX[e]);
            return ref self.vec(self.scalarOf(xt), self.eArgs[e].len());
        }
        if k == E_UNARY { return ref self.exprType(self.eX[e]); }
        if k == E_BINARY {
            let op = self.eOp[e];
            let lt = ref self.exprType(self.eX[e]);
            if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" || op == "&&" || op == "||" {
                if self.tKind[lt] == TK_VECTOR && op != "&&" && op != "||" { return ref self.vec(BOOL, self.tN[lt]); }
                return TBOOL;
            }
            if op == "*" && self.tKind[lt] == TK_MATRIX {
                let rt = ref self.exprType(self.eY[e]);
                if self.tKind[rt] == TK_VECTOR { return ref self.column(lt); }
            }
            return lt;
        }
        if k == E_CALL { return self.fnRet[self.eFn[e]]; }
        if k == E_SELECT { return ref self.exprType(self.eY[e]); }
        // BufElem
        self.tElem[self.vT[self.eVar[e]]]
    }

    fn addStmt(ref self, int k) : int {
        let s = self.sKind.len();
        ref self.sKind.push(k);
        ref self.sVar.push(-1);
        ref self.sX.push(-1);
        ref self.sY.push(-1);
        ref self.sL1.push(List<int>());
        ref self.sL2.push(List<int>());
        s
    }

    fn local(ref self, int v, int init) : int {
        let s = ref self.addStmt(S_LOCAL);
        self.sVar[s] = v;
        self.sX[s] = init;
        s
    }

    fn assign(ref self, int l, int r) : int {
        let s = ref self.addStmt(S_ASSIGN);
        self.sX[s] = l;
        self.sY[s] = r;
        s
    }

    fn ifS(ref self, int c, List<int> then, List<int> els) : int {
        let s = ref self.addStmt(S_IF);
        self.sX[s] = c;
        self.sL1[s] = then;
        self.sL2[s] = els;
        s
    }

    fn loopS(ref self, int c, List<int> body, List<int> cont) : int {
        let s = ref self.addStmt(S_LOOP);
        self.sX[s] = c;
        self.sL1[s] = body;
        self.sL2[s] = cont;
        s
    }

    fn ret(ref self, int x) : int {
        let s = ref self.addStmt(S_RETURN);
        self.sX[s] = x;
        s
    }

    fn eval(ref self, int x) : int {
        let s = ref self.addStmt(S_EVAL);
        self.sX[s] = x;
        s
    }

    fn newFunc(ref self, str name) : int {
        let f = self.fnName.len();
        ref self.fnName.push(name);
        ref self.fnParams.push(List<int>());
        ref self.fnRet.push(TVOID);
        ref self.fnBody.push(List<int>());
        ref self.fnDiscards.push(false);
        ref self.fnPrecise.push(false);
        f
    }
}

fn scalarStr(int k) : str {
    match k {
        0 => "bool",
        1 => "i32",
        2 => "u32",
        12 => "i8",
        13 => "u8",
        14 => "i16",
        15 => "u16",
        16 => "f16",
        _ => "f32",
    }
}

fn newSh() : Sh {
    var s = Sh {
        tKind: List<int>(), tSc: List<int>(), tElem: List<int>(), tN: List<int>(), tStride: List<int>(), tRO: List<bool>(),
        tWG: List<bool>(), tUse: List<int>(),
        tName: List<str>(), tFields: List<List<int>>(), tSize: List<int>(), tAlign: List<int>(),
        vecs: util.IntMap.new(), arrays: util.StrMap.new(),
        fdName: List<str>(), fdType: List<int>(), fdOffset: List<int>(), fdPosition: List<bool>(), fdDepth: List<bool>(),
        fdFlat: List<bool>(), fdFormat: List<int>(),
        vName: List<str>(), vT: List<int>(), vID: List<int>(),
        eKind: List<int>(), eT: List<int>(), eBits: List<int>(), eVar: List<int>(), eX: List<int>(), eY: List<int>(),
        eZ: List<int>(), eI: List<int>(), eOp: List<str>(), eArgs: List<List<int>>(), eFn: List<int>(),
        sKind: List<int>(), sVar: List<int>(), sX: List<int>(), sY: List<int>(), sL1: List<List<int>>(), sL2: List<List<int>>(),
        fnName: List<str>(), fnParams: List<List<int>>(), fnRet: List<int>(), fnBody: List<List<int>>(), fnDiscards: List<bool>(),
        fnPrecise: List<bool>(),
    };
    var k = 0;
    while k < 4 {
        let t = ref s.addType(TK_SCALAR);
        s.tSc[t] = k;
        k += 1;
    }
    let m = ref s.addType(TK_MATRIX);
    s.tN[m] = 4;
    ref s.addType(TK_TEXTURE);
    ref s.addType(TK_SAMPLER);
    ref s.addType(TK_VOID);
    let dt = ref s.addType(TK_TEXTURE);
    s.tN[dt] = TEX_DEPTH;
    let ct = ref s.addType(TK_SAMPLER);
    s.tN[ct] = SMP_COMPARE;
    let cube = ref s.addType(TK_TEXTURE);
    s.tN[cube] = TEX_CUBE;
    let arr = ref s.addType(TK_TEXTURE);
    s.tN[arr] = TEX_ARRAY;
    // the 8- and 16-bit scalars, ids I8..HALF
    var w = I8;
    while w <= HALF {
        let t = ref s.addType(TK_SCALAR);
        s.tSc[t] = w;
        w += 1;
    }
    s
}

// coopScalar is a scalar type's ShaderScalar (a cooperative matrix's elements).
fn coopScalar(int sc) : int {
    match sc {
        16 => 0, 3 => 1, 12 => 2, 13 => 3, 14 => 4, 15 => 5, 1 => 6, _ => 7,
    }
}

// texelKind is a storage image's ShaderTexel (ShaderBinding.size of its
// binding): 0 vec4, 1 f32, 2 u32.
fn texelKind(view Sh s, int img) : int {
    if s.tN[img] == 4 { return 0; }
    s.tSc[img] == FLOAT ? 1 : 2
}

// texName is the Bismuth name of a texture variant's type.
fn texName(int variant) : str {
    match variant {
        1 => "DepthTexture2D",
        2 => "TextureCube",
        3 => "Texture2DArray",
        _ => "Texture2D",
    }
}

// Module is one compiled entry point.
struct Module {
    int stage;
    str name;
    int wg0;
    int wg1;
    int wg2;
    int subgroupSize;       // a required subgroup size (@compute(..., subgroupSize: n)), 0 for any
    int wgBytes;            // the bytes of its @workgroup buffers
    List<int> funcs;
    int main;
    // entry parameters
    List<int> pKind;
    List<int> pVar;
    List<int> pSlot;
    List<bool> pInstance;
    List<int> pBuiltin;
    List<bool> pAlias;      // a @uniform block read where it is bound (never copied into a local)
    // their bindings
    List<int> bKind;
    List<int> bSlot;
    List<int> bSize;
    List<int> bSet;
    List<int> bBinding;
    List<int> bMetal;
    List<int> bHLSL;
    // Main's return type
    int out;

    fn addParam(ref self, int kind, int v) : int {
        let i = self.pKind.len();
        ref self.pKind.push(kind);
        ref self.pVar.push(v);
        ref self.pSlot.push(0);
        ref self.pInstance.push(false);
        ref self.pBuiltin.push(0);
        ref self.pAlias.push(false);
        ref self.bKind.push(0);
        ref self.bSlot.push(0);
        ref self.bSize.push(0);
        ref self.bSet.push(0);
        ref self.bBinding.push(0);
        ref self.bMetal.push(0);
        ref self.bHLSL.push(0);
        i
    }

    // entryName is the name of the entry point in every output language.
    fn entryName(view self) : str { "{sanitize(self.name)}_main" }

    // paramsOf returns the indexes of the params of kind k, in order.
    fn paramsOf(view self, int k) : List<int> {
        var r = List<int>();
        var i = 0;
        while i < self.pKind.len() {
            if self.pKind[i] == k { ref r.push(i); }
            i += 1;
        }
        r
    }
}

fn newModule(int stage, str name, int w0, int w1, int w2) : Module {
    Module {
        stage: stage, name: name, wg0: w0, wg1: w1, wg2: w2, subgroupSize: 0, wgBytes: 0, funcs: List<int>(), main: -1,
        pKind: List<int>(), pVar: List<int>(), pSlot: List<int>(), pInstance: List<bool>(), pBuiltin: List<int>(), pAlias: List<bool>(),
        bKind: List<int>(), bSlot: List<int>(), bSize: List<int>(), bSet: List<int>(), bBinding: List<int>(),
        bMetal: List<int>(), bHLSL: List<int>(), out: TVOID,
    }
}

// isPrecise says whether function f of stage m is precise: f has
// @precise, or the stage's own function does (a @precise stage makes every
// function it calls precise).
fn isPrecise(view Sh h, view Module m, int f) : bool {
    if f >= 0 && f < h.fnPrecise.len() && h.fnPrecise[f] { return true; }
    m.main >= 0 && m.main < h.fnPrecise.len() && h.fnPrecise[m.main]
}

// sanitize turns a Bismuth name into an identifier valid in every output
// language (letters, digits and '_'); each other character (a whole UTF-8
// sequence) becomes one '_'.
fn sanitize(view str s) : str {
    var b = StrBuf.new();
    let bs = s.bytes();
    var i = 0;
    while i < bs.len() {
        let c = int(bs[i]);
        if (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) {
            ref b.writeByte(u8(c));
            i += 1;
            continue;
        }
        ref b.writeByte(u8(95));
        if c < 128 { i += 1; } else {
            i += 1;
            while i < bs.len() && (int(bs[i]) & 192) == 128 { i += 1; }
        }
    }
    b.str()
}

// positionField returns the index of the @position field of a struct, or -1.
fn positionField(view Sh s, int st) : int {
    var i = 0;
    for f in s.tFields[st] {
        if s.fdPosition[f] { return i; }
        i += 1;
    }
    -1
}

// builtinVarType is the Bismuth-side type of a system value.
fn builtinVarType(ref Sh s, int b) : int {
    if b == BV_FRONTFACING { return TBOOL; }
    if b == BV_GLOBALID || b == BV_LOCALID || b == BV_GROUPID { return ref s.vec(INT, 3); }
    TINT
}

// Out is one compiled shader stage (Go's compiler.ShaderOut). DXBC and
// MetalLib stay empty: they are only made on Windows and macOS hosts.
struct Out {
    Module m;
    List<u8> spirv;
    List<u8> spirvPlain;    // the SPIR-V without SPV_KHR_integer_dot_product, when the stage uses dot products
    int features;           // ShaderFeature bits: what the stage needs of the device
    List<int> coops;        // its cooperative matrix mulAdd shapes: m, n, k and the A, B, C scalars, 6 per shape
    str msl;
    str hlsl;
    str wgsl;               // WGSL for WebGPU (a stub saying why where it can't run)
    List<u8> dxbc;
    List<u8> metallib;
    List<int> bufStride;
    List<bool> bufInstance;
    List<int> attrLocation;
    List<int> attrBuffer;
    List<int> attrOffset;
    List<int> attrFormat;

    // bindings are the stage's resource bindings in parameter order: the
    // indexes of its uniform, texture, sampler and storage parameters.
    fn bindings(view self) : List<int> {
        var r = List<int>();
        var i = 0;
        while i < self.m.pKind.len() {
            let k = self.m.pKind[i];
            if k == P_UNIFORM || k == P_TEXTURE || k == P_SAMPLER || k == P_STORAGE || k == P_IMAGE { ref r.push(i); }
            i += 1;
        }
        r
    }
}
