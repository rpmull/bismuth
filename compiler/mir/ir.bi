// ir: Bismuth's mid-level intermediate representation (a port of
// compiler/ir/ir.go and util.go): a typed SSA form over machine scalars
// with explicit memory, as in Go. Aggregates live in memory and are
// accessed with Load, Store, PtrAdd, Memcpy and Memset. The SIMD vector
// types F32X2, F32X4 and F64X2 are made by the vectorizers (mopt/slp.bi,
// mopt/loopvec.bi), I32X4 and I32X8 by the core.simd* intrinsics: the
// float ops (the integer ops Add, Sub, And, Or, Xor and the shifts, for
// I32X4 and I32X8) work on them
// lane by lane, Load and Store move them, VBuild, VSplat and VExtract pack
// and unpack them and VShuffle picks lanes of two; VOp is the rest of the
// integer SIMD, on lanes of 8, 16, 32 or 64 bits. Phi values come
// first in a block; Phi argument i flows in from predecessor i. Every
// block ends with one control kind.
//
// Representation: a Func owns its values and blocks, named by ids that
// index the Func's parallel lists (v* for values, b* for blocks). A value
// removed from its block keeps its id (vBlock becomes -1); f.blocks lists
// the live blocks in order, entry first. Call signatures are Sig structs
// in f.sigs, named by index (vSig); the function's own is f.sig.

import util;

// machine types: scalars, then the SIMD vector types (lanes of F32, F64
// or I32 packed in one value: F32X2 is 8 bytes, F32X4, F64X2 and I32X4 16,
// I32X8 32: x86-64's AVX2 ymm registers, which code must only reach after
// a run-time check, core.cpuid's; on arm64 two NEON q registers, halve.bi)
const VOID = 0;
const I1 = 1;
const I8 = 2;
const I16 = 3;
const I32 = 4;
const I64 = 5;
const F32 = 6;
const F64 = 7;
const PTR = 8;
const F32X2 = 9;
const F32X4 = 10;
const F64X2 = 11;
const I32X4 = 12;
const I32X8 = 13;
const TYPE_COUNT = 14;

fn typeName(int t) : str {
    match t {
        0 => "void",
        1 => "i1",
        2 => "i8",
        3 => "i16",
        4 => "i32",
        5 => "i64",
        6 => "f32",
        7 => "f64",
        8 => "ptr",
        9 => "f32x2",
        10 => "f32x4",
        11 => "f64x2",
        12 => "i32x4",
        13 => "i32x8",
        _ => "type({t})",
    }
}

// size is the size in bytes of a type in memory.
fn size(int t) : int {
    if t == I1 || t == I8 { return 1; }
    if t == I16 { return 2; }
    if t == I32 || t == F32 { return 4; }
    if t == I64 || t == F64 || t == PTR || t == F32X2 { return 8; }
    if t == F32X4 || t == F64X2 || t == I32X4 { return 16; }
    if t == I32X8 { return 32; }
    0
}

fn isInt(int t) : bool { (t >= I1 && t <= I64) || t == PTR }
// isFloat is true of the scalar float types only; isVec of the vector
// types, and isFP of both (values that live in floating-point registers);
// isIntVec of the vectors of integer lanes.
fn isFloat(int t) : bool { t == F32 || t == F64 }
fn isVec(int t) : bool { t >= F32X2 && t <= I32X8 }
fn isIntVec(int t) : bool { t == I32X4 || t == I32X8 }
fn isFP(int t) : bool { isFloat(t) || isVec(t) }
fn bits(int t) : int { size(t) * 8 }

// lanes is the number of lanes of a vector type (1 for a scalar).
fn lanes(int t) : int {
    if t == F32X2 || t == F64X2 { return 2; }
    if t == F32X4 || t == I32X4 { return 4; }
    if t == I32X8 { return 8; }
    1
}

// elemType is the lane type of a vector type (t itself for a scalar).
fn elemType(int t) : int {
    if t == F32X2 || t == F32X4 { return F32; }
    if t == F64X2 { return F64; }
    if t == I32X4 || t == I32X8 { return I32; }
    t
}

// vecType is the vector type of n lanes of elem (VOID if there is none).
fn vecType(int elem, int n) : int {
    if elem == F32 && n == 2 { return F32X2; }
    if elem == F32 && n == 4 { return F32X4; }
    if elem == F64 && n == 2 { return F64X2; }
    if elem == I32 && n == 4 { return I32X4; }
    if elem == I32 && n == 8 { return I32X8; }
    VOID
}

// ops
const OP_INVALID = 0;
const OP_CONST = 1;
const OP_PARAM = 2;
const OP_GLOBALADDR = 3;
const OP_FUNCADDR = 4;
const OP_UNDEF = 5;
const OP_ADD = 6;
const OP_SUB = 7;
const OP_MUL = 8;
const OP_SDIV = 9;
const OP_UDIV = 10;
const OP_SREM = 11;
const OP_UREM = 12;
const OP_AND = 13;
const OP_OR = 14;
const OP_XOR = 15;
const OP_SHL = 16;
const OP_LSHR = 17;
const OP_ASHR = 18;
const OP_NEG = 19;
const OP_NOT = 20;
const OP_FADD = 21;
const OP_FSUB = 22;
const OP_FMUL = 23;
const OP_FDIV = 24;
const OP_FNEG = 25;
const OP_FSQRT = 26;
const OP_FABS = 27;
const OP_FMIN = 28;
const OP_FMAX = 29;
const OP_ICMP = 30;
const OP_FCMP = 31;
const OP_SEXT = 32;
const OP_ZEXT = 33;
const OP_TRUNC = 34;
const OP_SITOFP = 35;
const OP_UITOFP = 36;
const OP_FPTOSI = 37;
const OP_FPTOUI = 38;
const OP_FPEXT = 39;
const OP_FPTRUNC = 40;
const OP_BITCAST = 41;
const OP_SELECT = 42;
const OP_ALLOCA = 43;
const OP_LOAD = 44;
const OP_STORE = 45;
const OP_PTRADD = 46;
const OP_MEMCPY = 47;
const OP_MEMMOVE = 48;
const OP_MEMSET = 49;
const OP_CALL = 50;
const OP_CALLIND = 51;
const OP_ATOMICLOAD = 52;
const OP_ATOMICSTORE = 53;
const OP_ATOMICADD = 54;
const OP_ATOMICXCHG = 55;
const OP_ATOMICCAS = 56;
const OP_FENCE = 57;
const OP_PHI = 58;
const OP_COPY = 59;
// UMulH is the high 64 bits of the unsigned 128-bit product of two i64s
// (core.mulHi): MUL on x86-64, UMULH on arm64. mesp.legal also makes it of
// two i32s, the high 32 bits of their product (signed if AuxInt is 1)
const OP_UMULH = 60;
// vector construction and lane access: VBuild packs its scalar arguments
// (one per lane, in lane order), VSplat copies its scalar to every lane,
// VExtract reads lane AuxInt of its vector argument
const OP_VBUILD = 61;
const OP_VSPLAT = 62;
const OP_VEXTRACT = 63;
// VShuffle picks each lane of its result from its two vector arguments:
// of an I32X4, lane i is lane (AuxInt >> 4i) & 7 of the eight lanes a0..a3
// b0..b3; an I32X8 applies those masks to each 128-bit half (as AVX2's
// unpacks do), or joins two halves (SHUF_LO128, SHUF_HI128). Integer
// vectors only; the backends support the masks shuffleMask names.
const OP_VSHUFFLE = 64;
// CPUID is a register of the x86-64 cpuid instruction for leaf a0 and
// subleaf a1 (AuxInt 0..3: eax, ebx, ecx, edx), or with AuxInt 4 the low
// half of xgetbv's extended control register a0: an I32 (core.cpuid,
// core.xgetbv; arm64 never makes it, they are 0 there, and the
// interpreter answers as a CPU with AVX2 and SSSE3, interp.cpuid)
const OP_CPUID = 65;
// VOp is the integer vector operation AuxInt (VOP_*) of the core.simd*
// intrinsics past add, sub, the bitwise ops, the 32-bit shifts and the
// shuffles: an I32X4 or I32X8 holds 16 or 32 bytes whose lanes the op
// reads as 8-, 16-, 32- or 64-bit integers (little-endian, lane 0 lowest), as
// x86-64's SSE2 and AVX2 instructions do; ops that move lanes (packs and
// zips) work within each 128-bit half of an I32X8. vopArgs gives its
// operands and vopTypes their types.
const OP_VOP = 66;
// Clz and Ctz count the zero bits of their i32 or i64 argument above its
// highest one bit or below its lowest (its width for 0), and Bswap
// reverses its bytes (core.clz, core.ctz, core.bswap: the lowering widens
// i8 and i16 to i32)
const OP_CLZ = 67;
const OP_CTZ = 68;
const OP_BSWAP = 69;
// StackAlloc is a0 bytes (an I64) of the function's own stack frame,
// 16-byte aligned, that last until the function returns: C's alloca
// (core.stackAlloc). A function that holds one is never inlined and its
// self-calls stay calls, so the memory is released where the source says.
// The lowering makes it only for the targets whose backend moves the
// stack pointer for it (lcall.stackAllocOp).
const OP_STACKALLOC = 70;
// PairLo and PairHi are the low and high 32 bits of an I64 parameter or
// call result, and Pair an I64 made of two I32s, low word first, for a
// call's argument or a returned value. Only mesp.legal makes them: on the
// 32-bit ESP32 chips every other I64 is two I32 values.
const OP_PAIRLO = 71;
const OP_PAIRHI = 72;
const OP_PAIR = 73;
const OP_COUNT = 74;

// the VShuffle masks: lanes (a0 b0 a1 b1), (a2 b2 a3 b3), (a0 a1 b0 b1)
// and (a2 a3 b2 b3), the 4x4 transpose's interleaves; of an I32X8, the low
// halves of a and b (a0..a3 b0..b3) and their high halves (a4..a7 b4..b7)
const SHUF_ZIPLO = 0x5140;
const SHUF_ZIPHI = 0x7362;
const SHUF_LO64 = 0x5410;
const SHUF_HI64 = 0x7632;
const SHUF_LO128 = 0x10020;
const SHUF_HI128 = 0x10031;

// shuffleLane is the lane of an I32X4 VShuffle's eight sources that its
// lane i takes.
fn shuffleLane(int mask, int i) : int { (mask >> (4 * i)) & 7 }

// shuffleSrc is the lane of a VShuffle's sources (a's lanes, then b's)
// that lane i of its result of type t takes.
fn shuffleSrc(int t, int mask, int i) : int {
    if lanes(t) == 4 { return shuffleLane(mask, i); }
    if mask == SHUF_LO128 { return if i < 4 { i } else { i + 4 }; }
    if mask == SHUF_HI128 { return if i < 4 { i + 4 } else { i + 8 }; }
    // per 128-bit half h: a's lanes 4h..4h+3 and b's 8+4h..8+4h+3
    let h = i >> 2;
    let s = shuffleLane(mask, i & 3);
    if s < 4 { 4 * h + s } else { 8 + 4 * h + s - 4 }
}

// shuffleMask reports whether a VShuffle mask is one the backends lower.
fn shuffleMask(int m) : bool { m == SHUF_ZIPLO || m == SHUF_ZIPHI || m == SHUF_LO64 || m == SHUF_HI64 }

// shuffleMaskOf reports whether m is a VShuffle mask of type t the
// backends lower.
fn shuffleMaskOf(int t, int m) : bool { shuffleMask(m) || (t == I32X8 && (m == SHUF_LO128 || m == SHUF_HI128)) }

// the VOp kinds (AuxInt), named by lane width and signedness (u: lanes
// unsigned, s: signed). Lane-wise, of two vectors of the result's type:
// wrapping add and sub of 8- and 16-bit lanes; saturating add and sub;
// the low 16 bits of 16-bit products, the high 16 of signed ones, the low
// 32 of 32-bit ones; min and max; compares, all ones in a lane where they
// hold and else zero. MADD16 is a 32-bit lane of the sum of the signed
// products of the two 16-bit lanes it covers (wrapping only for four
// -32768s), SADU8 a 64-bit lane (two 32-bit ones, the high one zero) of
// the sum of the absolute differences of the eight bytes it covers.
// PACKS32 narrows a's then b's 32-bit lanes to 16 bits with signed
// saturation, PACKU16 a's then b's signed 16-bit lanes to unsigned bytes
// (0..255), ZIPLO8 and ZIPHI8 interleave the low or high eight bytes of a
// and b (a0 b0 a1 b1 ...), ZIPLO16 and ZIPHI16 the 16-bit lanes; all four
// within each 128-bit half. ABS16 and ABS32 take one vector (abs of the
// lane's minimum is itself). SHL16, SHR16 and SRA16 shift every 16-bit
// lane of a (left, logical right, arithmetic right) by the scalar b mod
// 16. GETLO and GETHI are the low or high half (an I32X4) of an I32X8,
// SETLO and SETHI an I32X8 a with that half replaced by the I32X4 b, and
// JOIN the I32X8 of the halves a (low) and b (high). SHUF8 is pshufb: byte
// i is a's byte b[i] & 15 (of the same 128-bit half), or 0 where b[i] has
// bit 7 set. SIGNS16 and SIGNS32 are psignw and psignd: a's lane negated
// (wrapping) where b's is negative, zero where b's is zero, else a's.
// HADD16 and HADD32 are phaddw and phaddd: the wrapping sums of adjacent
// pairs of a's lanes, then of b's, within each 128-bit half. SHRBYTES and
// SHLBYTES are psrldq and pslldq: each 128-bit half's 16 bytes moved down
// (toward byte 0) or up by b bytes, zeros shifted in, b an I64 constant
// (vopByteCount; 16 or more clears the half). FROM64 is an I32X4 of the
// I64 a in its low 8 bytes and zeros above, TO64 the I64 of an I32X4's
// low 8 bytes (movq: with a load or a store, the 8-byte access of a
// vector's low half). ADD64 and SUB64 add and subtract 64-bit lanes
// (paddq, psubq), MULU32 is each 64-bit lane's full product of the low 32
// bits of a's and b's (pmuludq: the even 32-bit lanes, zero-extended), and
// SHL64 and SHR64 shift every 64-bit lane of a (left, logical right) by
// the scalar b mod 64 (psllq, psrlq).
//
// ALIGNR (a, b, n) is palignr (arm64's ext): the 16 bytes of the pair b
// (low) and a (high) from byte n on, n an I64 constant 0..16
// (vopByteCount). The SHA-256 ops (I32X4 only, lane 0 the low word) are
// the CPU's: SHA256RNDS2 (a, b, wk) is x86-64's sha256rnds2 (a = (h, g,
// d, c), b = (f, e, b, a); two rounds with wk's lanes 0 and 1, the
// implicit xmm0; the result is the new (f, e, b, a)), SHA256MSG1 and
// SHA256MSG2 (a, b) its sha256msg1 and sha256msg2; SHA256H (a, b, wk),
// SHA256H2 (a, b, wk), SHA256SU0 (a, b) and SHA256SU1 (a, b, c) are
// arm64's sha256h, sha256h2, sha256su0 and sha256su1, a the register
// they write. Each is computed exactly as its instruction defines it
// (scalarize's shaBlock), so a backend without them can scalarize; the
// x86-64 ones are never selected on arm64 and the arm64 ones are refused
// for x86-64 (ccall.simdIntrinsic). CLMULLO and CLMULHI (a, b) are the
// 128-bit carry-less products of a's and b's low 64-bit lanes, or of their
// high ones (pclmulqdq with imm 0x00 or 0x11; pmull and pmull2 of 1d
// lanes), I32X4 only.
//
// The AES ops (I32X4 only, the 16 bytes AES's state in memory order) are
// the CPU's: AESENC (a, b) is x86-64's aesenc, MixColumns(SubBytes(
// ShiftRows(a))) ^ b, and AESENCLAST (a, b) its aesenclast,
// SubBytes(ShiftRows(a)) ^ b; AESE (a, b) is arm64's aese,
// SubBytes(ShiftRows(a ^ b)), and AESMC (a) its aesmc, MixColumns(a). As
// the SHA-256 ops, each is computed exactly (scalarize's aesBlock), the
// x86-64 ones are scalarized on arm64 and the arm64 ones refused for
// x86-64.
const VOP_ADD8 = 1;
const VOP_ADD16 = 2;
const VOP_SUB8 = 3;
const VOP_SUB16 = 4;
const VOP_ADDSATU8 = 5;
const VOP_SUBSATU8 = 6;
const VOP_ADDSATS16 = 7;
const VOP_SUBSATS16 = 8;
const VOP_MUL16 = 9;
const VOP_MULHIS16 = 10;
const VOP_MUL32 = 11;
const VOP_MADD16 = 12;
const VOP_SADU8 = 13;
const VOP_MINU8 = 14;
const VOP_MAXU8 = 15;
const VOP_MINS16 = 16;
const VOP_MAXS16 = 17;
const VOP_MINS32 = 18;
const VOP_MAXS32 = 19;
const VOP_MINU32 = 20;
const VOP_MAXU32 = 21;
const VOP_EQ8 = 22;
const VOP_EQ16 = 23;
const VOP_EQ32 = 24;
const VOP_GTU8 = 25;
const VOP_GTS16 = 26;
const VOP_GTS32 = 27;
const VOP_GTU32 = 28;
const VOP_PACKS32 = 29;
const VOP_PACKU16 = 30;
const VOP_ZIPLO8 = 31;
const VOP_ZIPHI8 = 32;
const VOP_ZIPLO16 = 33;
const VOP_ZIPHI16 = 34;
const VOP_ABS16 = 35;
const VOP_ABS32 = 36;
const VOP_SHL16 = 37;
const VOP_SHR16 = 38;
const VOP_SRA16 = 39;
const VOP_GETLO = 40;
const VOP_GETHI = 41;
const VOP_SETLO = 42;
const VOP_SETHI = 43;
const VOP_JOIN = 44;
const VOP_SHUF8 = 45;
const VOP_SIGNS16 = 46;
const VOP_SIGNS32 = 47;
const VOP_HADD16 = 48;
const VOP_HADD32 = 49;
const VOP_SHRBYTES = 50;
const VOP_SHLBYTES = 51;
const VOP_FROM64 = 52;
const VOP_TO64 = 53;
const VOP_ADD64 = 54;
const VOP_SUB64 = 55;
const VOP_MULU32 = 56;
const VOP_SHL64 = 57;
const VOP_SHR64 = 58;
const VOP_ALIGNR = 59;
const VOP_SHA256RNDS2 = 60;
const VOP_SHA256MSG1 = 61;
const VOP_SHA256MSG2 = 62;
const VOP_SHA256H = 63;
const VOP_SHA256H2 = 64;
const VOP_SHA256SU0 = 65;
const VOP_SHA256SU1 = 66;
const VOP_CLMULLO = 67;
const VOP_CLMULHI = 68;
const VOP_AESENC = 69;
const VOP_AESENCLAST = 70;
const VOP_AESE = 71;
const VOP_AESMC = 72;
const VOP_COUNT = 73;

fn vopName(int k) : str {
    let names = ["?", "add8", "add16", "sub8", "sub16", "addsatu8", "subsatu8", "addsats16", "subsats16", "mul16", "mulhis16", "mul32", "madd16", "sadu8", "minu8", "maxu8", "mins16", "maxs16", "mins32", "maxs32", "minu32", "maxu32", "eq8", "eq16", "eq32", "gtu8", "gts16", "gts32", "gtu32", "packs32", "packu16", "ziplo8", "ziphi8", "ziplo16", "ziphi16", "abs16", "abs32", "shl16", "shr16", "sra16", "getlo", "gethi", "setlo", "sethi", "join", "shuf8", "signs16", "signs32", "hadd16", "hadd32", "shrbytes", "shlbytes", "from64", "to64", "add64", "sub64", "mulu32", "shl64", "shr64", "alignr", "sha256rnds2", "sha256msg1", "sha256msg2", "sha256h", "sha256h2", "sha256su0", "sha256su1", "clmullo", "clmulhi", "aesenc", "aesenclast", "aese", "aesmc"];
    if k <= 0 || k >= VOP_COUNT { return "vop({k})"; }
    names[k]
}

// vopArgs is the number of operands of VOp kind k: one for the abs, half
// and 64-bit ops and aesmc, else two (a shift's second is its scalar
// amount).
fn vopArgs(int k) : int {
    if k == VOP_ABS16 || k == VOP_ABS32 || k == VOP_GETLO || k == VOP_GETHI || k == VOP_FROM64 || k == VOP_TO64 || k == VOP_AESMC { return 1; }
    if k == VOP_ALIGNR || k == VOP_SHA256RNDS2 || k == VOP_SHA256H || k == VOP_SHA256H2 || k == VOP_SHA256SU1 { return 3; }
    2
}

// vopSha reports whether VOp kind k is one of the SHA-256 instructions,
// vopShaX86 whether it is one of x86-64's (the others are arm64's).
fn vopSha(int k) : bool { k >= VOP_SHA256RNDS2 && k <= VOP_SHA256SU1 }
fn vopShaX86(int k) : bool { k >= VOP_SHA256RNDS2 && k <= VOP_SHA256MSG2 }

// vopAes reports whether VOp kind k is one of the AES instructions,
// vopAesX86 whether it is one of x86-64's (aesenc, aesenclast; the others,
// aese and aesmc, are arm64's).
fn vopAes(int k) : bool { k >= VOP_AESENC && k <= VOP_AESMC }
fn vopAesX86(int k) : bool { k == VOP_AESENC || k == VOP_AESENCLAST }

// vopShift reports whether VOp kind k shifts by a scalar amount.
fn vopShift(int k) : bool { k == VOP_SHL16 || k == VOP_SHR16 || k == VOP_SRA16 || k == VOP_SHL64 || k == VOP_SHR64 }

// vopShiftMask is the mask of a VOp shift's amount: its lanes' bits less
// one (15 or 63).
fn vopShiftMask(int k) : int { if k == VOP_SHL64 || k == VOP_SHR64 { 63 } else { 15 } }

// vopByteShift reports whether VOp kind k shifts bytes by a constant.
fn vopByteShift(int k) : bool { k == VOP_SHRBYTES || k == VOP_SHLBYTES }

// vopByteCount is the byte count of a SHRBYTES, SHLBYTES or ALIGNR VOp v: its
// constant operand, at most 16 (a larger one clears as 16 does), or -1
// if the operand isn't a constant.
fn vopByteCount(view Func f, int v) : int {
    let a = f.vArgs[v][if f.vAuxInt[v] == VOP_ALIGNR { 2 } else { 1 }];
    if f.vOp[a] != OP_CONST { return -1; }
    let n = f.constInt(a);
    if n < 0 || n > 16 { 16 } else { n }
}

// vopTypes is the type a VOp of kind k and result type t wants for
// operand i (an integer for a shift amount: I64), or VOID if there is no
// such VOp. Every VOp's result is a vector but TO64's, an I64.
fn vopTypes(int k, int t, int i) : int {
    if k == VOP_TO64 { return if t == I64 && i == 0 { I32X4 } else { VOID }; }
    if k <= 0 || k >= VOP_COUNT || !isIntVec(t) || i >= vopArgs(k) { return VOID; }
    if k == VOP_FROM64 { return if t == I32X4 { I64 } else { VOID }; }
    if k == VOP_GETLO || k == VOP_GETHI { return if t == I32X4 { I32X8 } else { VOID }; }
    if k == VOP_SETLO || k == VOP_SETHI {
        if t != I32X8 { return VOID; }
        return if i == 0 { I32X8 } else { I32X4 };
    }
    if k == VOP_JOIN { return if t == I32X8 { I32X4 } else { VOID }; }
    if (vopShift(k) || vopByteShift(k)) && i == 1 { return I64; }
    if k == VOP_ALIGNR {
        if t != I32X4 { return VOID; }
        return if i == 2 { I64 } else { t };
    }
    if (vopSha(k) || vopAes(k) || k == VOP_CLMULLO || k == VOP_CLMULHI) && t != I32X4 { return VOID; }
    t
}

fn opName(int o) : str {
    match o {
        0 => "Invalid",
        1 => "Const",
        2 => "Param",
        3 => "GlobalAddr",
        4 => "FuncAddr",
        5 => "Undef",
        6 => "Add",
        7 => "Sub",
        8 => "Mul",
        9 => "SDiv",
        10 => "UDiv",
        11 => "SRem",
        12 => "URem",
        13 => "And",
        14 => "Or",
        15 => "Xor",
        16 => "Shl",
        17 => "LShr",
        18 => "AShr",
        19 => "Neg",
        20 => "Not",
        21 => "FAdd",
        22 => "FSub",
        23 => "FMul",
        24 => "FDiv",
        25 => "FNeg",
        26 => "FSqrt",
        27 => "FAbs",
        28 => "FMin",
        29 => "FMax",
        30 => "ICmp",
        31 => "FCmp",
        32 => "SExt",
        33 => "ZExt",
        34 => "Trunc",
        35 => "SIToFP",
        36 => "UIToFP",
        37 => "FPToSI",
        38 => "FPToUI",
        39 => "FPExt",
        40 => "FPTrunc",
        41 => "Bitcast",
        42 => "Select",
        43 => "Alloca",
        44 => "Load",
        45 => "Store",
        46 => "PtrAdd",
        47 => "Memcpy",
        48 => "Memmove",
        49 => "Memset",
        50 => "Call",
        51 => "CallInd",
        52 => "AtomicLoad",
        53 => "AtomicStore",
        54 => "AtomicAdd",
        55 => "AtomicXchg",
        56 => "AtomicCAS",
        57 => "Fence",
        58 => "Phi",
        59 => "Copy",
        60 => "UMulH",
        61 => "VBuild",
        62 => "VSplat",
        63 => "VExtract",
        64 => "VShuffle",
        65 => "CPUID",
        66 => "VOp",
        67 => "Clz",
        68 => "Ctz",
        69 => "Bswap",
        70 => "StackAlloc",
        71 => "PairLo",
        72 => "PairHi",
        73 => "Pair",
        _ => "Op({o})",
    }
}

// opByName maps a printed op name back to the op (OP_INVALID if none).
fn opByName(view str s) : int {
    var o = 1;
    while o < OP_COUNT {
        if opName(o) == s { return o; }
        o += 1;
    }
    OP_INVALID
}

// hasSideEffects reports whether a value must not be removed or reordered
// across other side-effecting values even if unused.
fn hasSideEffects(int o) : bool {
    o == OP_STORE || o == OP_MEMCPY || o == OP_MEMMOVE || o == OP_MEMSET || o == OP_CALL || o == OP_CALLIND ||
        (o >= OP_ATOMICLOAD && o <= OP_FENCE) || o == OP_CPUID || o == OP_STACKALLOC
}

// readsMemory reports whether the op's result depends on memory contents.
fn readsMemory(int o) : bool {
    o == OP_LOAD || o == OP_CALL || o == OP_CALLIND || o == OP_ATOMICLOAD || o == OP_ATOMICADD || o == OP_ATOMICXCHG ||
        o == OP_ATOMICCAS || o == OP_MEMCPY || o == OP_MEMMOVE
}

// isCommutative reports whether arguments 0 and 1 may be swapped.
fn isCommutative(int o) : bool {
    o == OP_ADD || o == OP_MUL || o == OP_AND || o == OP_OR || o == OP_XOR || o == OP_FADD || o == OP_FMUL || o == OP_FMIN || o == OP_FMAX ||
        o == OP_UMULH
}

// comparison predicates (AuxInt of ICmp and FCmp)
const PRED_EQ = 0;
const PRED_NE = 1;
const PRED_SLT = 2;
const PRED_SLE = 3;
const PRED_SGT = 4;
const PRED_SGE = 5;
const PRED_ULT = 6;
const PRED_ULE = 7;
const PRED_UGT = 8;
const PRED_UGE = 9;
const PRED_FEQ = 10;
const PRED_FNE = 11;
const PRED_FLT = 12;
const PRED_FLE = 13;
const PRED_FGT = 14;
const PRED_FGE = 15;
const PRED_FUNO = 16;
const PRED_FORD = 17;

fn predName(int p) : str {
    match p {
        0 => "eq",
        1 => "ne",
        2 => "slt",
        3 => "sle",
        4 => "sgt",
        5 => "sge",
        6 => "ult",
        7 => "ule",
        8 => "ugt",
        9 => "uge",
        10 => "feq",
        11 => "fne",
        12 => "flt",
        13 => "fle",
        14 => "fgt",
        15 => "fge",
        16 => "funo",
        17 => "ford",
        _ => "pred({p})",
    }
}

fn predByName(view str s) : int {
    var p = 0;
    while p <= PRED_FORD {
        if predName(p) == s { return p; }
        p += 1;
    }
    -1
}

// swapped is the predicate with operands exchanged (a<b == b>a).
fn swapped(int p) : int {
    match p {
        2 => PRED_SGT,
        3 => PRED_SGE,
        4 => PRED_SLT,
        5 => PRED_SLE,
        6 => PRED_UGT,
        7 => PRED_UGE,
        8 => PRED_ULT,
        9 => PRED_ULE,
        12 => PRED_FGT,
        13 => PRED_FGE,
        14 => PRED_FLT,
        15 => PRED_FLE,
        _ => p,
    }
}

// inverted is the logical negation for integer predicates.
fn inverted(int p) : int {
    match p {
        0 => PRED_NE,
        1 => PRED_EQ,
        2 => PRED_SGE,
        3 => PRED_SGT,
        4 => PRED_SLE,
        5 => PRED_SLT,
        6 => PRED_UGE,
        7 => PRED_UGT,
        8 => PRED_ULE,
        9 => PRED_ULT,
        16 => PRED_FORD,
        17 => PRED_FUNO,
        _ => p,
    }
}

// C ABI argument classes
const ARG_SCALAR = 0;
const ARG_STRUCTREGS = 1;
const ARG_STRUCTMEM = 2;

// SysV eightbyte classes
const CLASS_INT = 0;
const CLASS_SSE = 1;

// Sig is a call signature. Per-parameter C ABI information (Go's ArgInfo,
// with its HFA) is in the parallel ai* lists, empty when every parameter
// is scalar; aiHfaOff holds 4 offsets per parameter. The result's struct
// classification is in the ret* fields.
struct Sig {
    List<int> params;
    int ret;
    bool cabi;
    bool variadic;
    List<int> aiClass;
    List<int> aiSize;
    List<int> aiC0;
    List<int> aiC1;
    List<int> aiAlign;
    List<int> aiHfaN;
    List<int> aiHfaElem;
    List<int> aiHfaOff;
    bool retStruct;
    int retSize;
    int retC0;
    int retC1;
    int retHfaN;
    int retHfaElem;
    List<int> retHfaOff;
    bool retMem;
    // the i8 and i16 values that are signed: bit 0 the result, bit i + 1
    // params[i]. The 32-bit ABIs want these extended by their sign.
    int signed = 0;
}

fn newSig(view List<int> params, int ret) : Sig {
    var ps = List<int>.withCapacity(params.len());
    for p in params { ref ps.push(p); }
    Sig {
        params: mem.take(ps), ret: ret, cabi: false, variadic: false,
        aiClass: List<int>(), aiSize: List<int>(), aiC0: List<int>(), aiC1: List<int>(), aiAlign: List<int>(),
        aiHfaN: List<int>(), aiHfaElem: List<int>(), aiHfaOff: List<int>(),
        retStruct: false, retSize: 0, retC0: 0, retC1: 0, retHfaN: 0, retHfaElem: VOID, retHfaOff: List<int>(), retMem: false,
    }
}

impl Sig {
    fn hasArgInfo(view self) : bool { self.aiClass.len() > 0 }

    // addArgInfo appends one parameter's C ABI information.
    fn addArgInfo(ref self, int class, int sz, int c0, int c1, int align, int hfaN, int hfaElem, view List<int> hfaOff) {
        ref self.aiClass.push(class);
        ref self.aiSize.push(sz);
        ref self.aiC0.push(c0);
        ref self.aiC1.push(c1);
        ref self.aiAlign.push(align);
        ref self.aiHfaN.push(hfaN);
        ref self.aiHfaElem.push(hfaElem);
        var i = 0;
        while i < 4 {
            ref self.aiHfaOff.push(if i < hfaOff.len() { hfaOff[i] } else { 0 });
            i += 1;
        }
    }

    fn show(view self) : str {
        var sb = StrBuf.new();
        ref sb.write("(");
        var i = 0;
        while i < self.params.len() {
            if i > 0 { ref sb.write(", "); }
            ref sb.write(typeName(self.params[i]));
            i += 1;
        }
        if self.variadic { ref sb.write(", ..."); }
        ref sb.write(") ");
        ref sb.write(typeName(self.ret));
        if self.cabi { ref sb.write(" cabi"); }
        sb.str()
    }
}

// hfaContiguous reports whether an HFA's members follow each other without
// padding.
fn hfaContiguous(int n, int elem, view List<int> offs, int base) : bool {
    var i = 0;
    while i < n {
        if offs[base + i] != i * size(elem) { return false; }
        i += 1;
    }
    true
}

// block kinds
const BLOCK_PLAIN = 0;
const BLOCK_IF = 1;
const BLOCK_RET = 2;
const BLOCK_UNREACHABLE = 3;
const BLOCK_SWITCH = 4;

fn blockKindName(int k) : str {
    match k {
        0 => "Plain",
        1 => "If",
        2 => "Ret",
        3 => "Unreachable",
        _ => "Switch",
    }
}

// linkage
const LINK_INTERNAL = 0;
const LINK_EXPORT = 1;
const LINK_IMPORT = 2;

const ABI_BISMUTH = 0;
const ABI_C = 1;

// Positions pack Go's ir.Pos {File, Line, Col, Inl} into one int: file
// (15 bits) << 48 | line (24 bits) << 24 | col (12 bits) << 12 | inl (12
// bits). 0 is unknown.
fn mkPos(int file, int line, int col, int inl) : int {
    ((file & 32767) << 48) | ((line & 16777215) << 24) | ((col & 4095) << 12) | (inl & 4095)
}

fn posFile(int p) : int { (p >> 48) & 32767 }
fn posLine(int p) : int { (p >> 24) & 16777215 }
fn posCol(int p) : int { (p >> 12) & 4095 }
fn posInl(int p) : int { p & 4095 }
fn posKnown(int p) : bool { posLine(p) > 0 }
fn withInl(int p, int inl) : int { (p & -4096) | (inl & 4095) }
fn sameLine(int p, int q) : bool { posFile(p) == posFile(q) && posLine(p) == posLine(q) && posInl(p) == posInl(q) }

// Func is a function: its signature and, unless imported, its blocks.
struct Func {
    str name;
    List<int> params;
    int ret;
    Sig sig;
    List<int> blocks;
    int linkage;
    int abi;
    bool noReturn;
    bool inlineHint;
    bool noInline;
    str lib;
    List<bool> noAlias;
    int pos;
    List<str> inlCallee;
    List<int> inlCall;
    List<int> paramValues;
    List<Sig> sigs;

    // values
    List<int> vOp;
    List<int> vType;
    List<List<int>> vArgs;
    List<int> vBlock;
    List<int> vAuxInt;
    List<f64> vAuxFloat;
    List<int> vAux2;
    List<str> vSym;
    List<int> vSig;
    List<int> vPos;
    List<int> vUses;

    // blocks
    List<int> bKind;
    List<List<int>> bValues;
    List<List<int>> bControls;
    List<List<int>> bSuccs;
    List<List<int>> bPreds;
    List<List<int>> bSwitchVals;
    List<int> bLikely;
    List<int> bPos;

    // debug information (filled only when it is requested)
    List<str> dvName;
    List<int> dvType;
    List<int> dvPos;
    List<int> dvParam;
    List<int> dvSlot;
    List<bool> dvRef;
    List<int> dbgVar;
    List<int> dbgVal;

    // optimizer state while the function is out of the module (mopt):
    // SROA made it reinterpret memory across type classes; devirtualization
    // left direct calls worth inlining
    bool punned;
    bool devirted;
    // the optimizer's (opt.run): how often a pass changed this function,
    // and for each pass the edits at which it last found nothing to do
    // stub: this only stands in for a function taken out of the module
    // (opt.takeFunc)
    bool stub = false;
    int edits = 0;
    List<int> cleanAt = List<int>();
    // while deferConsts is set, a new constant is not put in the entry
    // block's list at once (each put moves the whole block, which is
    // quadratic when a pass makes many in a large entry block): it waits
    // in pendConsts for flushConsts
    bool deferConsts;
    List<int> pendConsts;
}

fn emptyFunc(str name, view List<int> params, int ret) : Func {
    var ps = List<int>.withCapacity(params.len());
    for p in params { ref ps.push(p); }
    Func {
        name: name, params: mem.take(ps), ret: ret, sig: newSig(params, ret), blocks: List<int>(), linkage: LINK_INTERNAL, abi: ABI_BISMUTH,
        noReturn: false, inlineHint: false, noInline: false, lib: "", noAlias: List<bool>(), pos: 0, inlCallee: List<str>(), inlCall: List<int>(),
        paramValues: List<int>(), sigs: List<Sig>(),
        vOp: List<int>(), vType: List<int>(), vArgs: List<List<int>>(), vBlock: List<int>(), vAuxInt: List<int>(), vAuxFloat: List<f64>(),
        vAux2: List<int>(), vSym: List<str>(), vSig: List<int>(), vPos: List<int>(), vUses: List<int>(),
        bKind: List<int>(), bValues: List<List<int>>(), bControls: List<List<int>>(), bSuccs: List<List<int>>(), bPreds: List<List<int>>(),
        bSwitchVals: List<List<int>>(), bLikely: List<int>(), bPos: List<int>(),
        dvName: List<str>(), dvType: List<int>(), dvPos: List<int>(), dvParam: List<int>(), dvSlot: List<int>(), dvRef: List<bool>(),
        dbgVar: List<int>(), dbgVal: List<int>(), punned: false, devirted: false, deferConsts: false,
        pendConsts: List<int>(),
    }
}

impl Func {
    fn entry(view self) : int { self.blocks[0] }

    // numValues and numBlocks bound the ids (for dense side tables).
    fn numValues(view self) : int { self.vOp.len() }
    fn numBlocks(view self) : int { self.bKind.len() }

    // compact gives back the room the value and block tables grew beyond
    // their lengths (a list doubles as it grows, so up to half of each is
    // spare). Lowering calls it on each function it finishes, so the next
    // one reuses that room while the whole module is held at once (#513).
    fn compact(ref self) {
        ref self.blocks.shrinkToFit();
        ref self.sigs.shrinkToFit();
        ref self.vOp.shrinkToFit();
        ref self.vType.shrinkToFit();
        ref self.vArgs.shrinkToFit();
        ref self.vBlock.shrinkToFit();
        ref self.vAuxInt.shrinkToFit();
        ref self.vAuxFloat.shrinkToFit();
        ref self.vAux2.shrinkToFit();
        ref self.vSym.shrinkToFit();
        ref self.vSig.shrinkToFit();
        ref self.vPos.shrinkToFit();
        ref self.vUses.shrinkToFit();
        ref self.bKind.shrinkToFit();
        ref self.bValues.shrinkToFit();
        for vs in ref self.bValues { ref vs.shrinkToFit(); }
        ref self.bControls.shrinkToFit();
        ref self.bSuccs.shrinkToFit();
        ref self.bPreds.shrinkToFit();
        ref self.bSwitchVals.shrinkToFit();
        ref self.bLikely.shrinkToFit();
        ref self.bPos.shrinkToFit();
    }

    fn newBlock(ref self, int kind) : int {
        let b = self.bKind.len();
        ref self.bKind.push(kind);
        ref self.bValues.push(List<int>());
        ref self.bControls.push(List<int>());
        ref self.bSuccs.push(List<int>());
        ref self.bPreds.push(List<int>());
        ref self.bSwitchVals.push(List<int>());
        ref self.bLikely.push(0);
        ref self.bPos.push(0);
        ref self.blocks.push(b);
        b
    }

    // newValue creates a value with the given arguments, not yet placed in
    // a block.
    fn newValue(ref self, int op, int t, view List<int> args) : int {
        let v = self.vOp.len();
        ref self.vOp.push(op);
        ref self.vType.push(t);
        var as = List<int>.withCapacity(args.len());
        for a in args {
            ref as.push(a);
            self.vUses[a] += 1;
        }
        ref self.vArgs.push(mem.take(as));
        ref self.vBlock.push(-1);
        ref self.vAuxInt.push(0);
        ref self.vAuxFloat.push(0.0);
        ref self.vAux2.push(0);
        ref self.vSym.push("");
        ref self.vSig.push(-1);
        ref self.vPos.push(0);
        ref self.vUses.push(0);
        v
    }

    fn newValue0(ref self, int op, int t) : int { ref self.newValue(op, t, List<int>()) }

    fn newValue1(ref self, int op, int t, int a) : int {
        var as = List<int>();
        ref as.push(a);
        ref self.newValue(op, t, as)
    }

    fn newValue2(ref self, int op, int t, int a, int b) : int {
        var as = List<int>();
        ref as.push(a);
        ref as.push(b);
        ref self.newValue(op, t, as)
    }

    fn newValue3(ref self, int op, int t, int a, int b, int c) : int {
        var as = List<int>();
        ref as.push(a);
        ref as.push(b);
        ref as.push(c);
        ref self.newValue(op, t, as)
    }

    // append places a new value at the end of block b (Go's b.NewValue).
    fn append(ref self, int b, int op, int t, view List<int> args) : int {
        let v = ref self.newValue(op, t, args);
        self.vBlock[v] = b;
        ref self.bValues[b].push(v);
        v
    }

    fn append0(ref self, int b, int op, int t) : int { ref self.append(b, op, t, List<int>()) }

    fn append1(ref self, int b, int op, int t, int a) : int {
        let v = ref self.newValue1(op, t, a);
        self.vBlock[v] = b;
        ref self.bValues[b].push(v);
        v
    }

    fn append2(ref self, int b, int op, int t, int a, int c) : int {
        let v = ref self.newValue2(op, t, a, c);
        self.vBlock[v] = b;
        ref self.bValues[b].push(v);
        v
    }

    fn append3(ref self, int b, int op, int t, int a, int c, int d) : int {
        let v = ref self.newValue3(op, t, a, c, d);
        self.vBlock[v] = b;
        ref self.bValues[b].push(v);
        v
    }

    // insertAt inserts value v before index i in block b.
    fn insertAt(ref self, int b, int i, int v) {
        self.vBlock[v] = b;
        ref self.bValues[b].push(v);
        var j = self.bValues[b].len() - 1;
        while j > i {
            self.bValues[b][j] = self.bValues[b][j - 1];
            j -= 1;
        }
        self.bValues[b][i] = v;
    }

    // insertNew creates a value and inserts it before index i in block b.
    fn insertNew(ref self, int b, int i, int op, int t, view List<int> args) : int {
        let v = ref self.newValue(op, t, args);
        ref self.insertAt(b, i, v);
        v
    }

    fn setControl(ref self, int b, int v) {
        for c in self.bControls[b] { self.vUses[c] -= 1; }
        ref self.bControls[b].clear();
        if v >= 0 {
            ref self.bControls[b].push(v);
            self.vUses[v] += 1;
        }
    }

    // control is a block's first control value (-1 for none).
    fn control(view self, int b) : int { if self.bControls[b].len() > 0 { self.bControls[b][0] } else { -1 } }

    // addEdge links b -> c.
    fn addEdge(ref self, int b, int c) {
        ref self.bSuccs[b].push(c);
        ref self.bPreds[c].push(b);
    }

    fn computeUses(ref self) {
        for b in self.blocks {
            for v in self.bValues[b] { self.vUses[v] = 0; }
        }
        for b in self.blocks {
            for v in self.bValues[b] {
                for a in self.vArgs[v] { self.vUses[a] += 1; }
            }
            for c in self.bControls[b] { self.vUses[c] += 1; }
        }
    }

    // ---------------------------------------------------------------- values

    fn arg(view self, int v, int i) : int { self.vArgs[v][i] }
    fn numArgs(view self, int v) : int { self.vArgs[v].len() }

    fn setArg(ref self, int v, int i, int a) {
        self.vUses[self.vArgs[v][i]] -= 1;
        self.vArgs[v][i] = a;
        self.vUses[a] += 1;
    }

    fn addArg(ref self, int v, int a) {
        ref self.vArgs[v].push(a);
        self.vUses[a] += 1;
    }

    // resetArgs drops all arguments (adjusting use counts).
    fn resetArgs(ref self, int v) {
        for a in self.vArgs[v] { self.vUses[a] -= 1; }
        ref self.vArgs[v].clear();
    }

    fn setArgs(ref self, int v, view List<int> args) {
        for a in args { self.vUses[a] += 1; }
        ref self.resetArgs(v);
        for a in args { ref self.vArgs[v].push(a); }
    }

    // reset turns v into an op without arguments or aux fields.
    fn reset(ref self, int v, int op) {
        ref self.resetArgs(v);
        self.vOp[v] = op;
        self.vAuxInt[v] = 0;
        self.vAuxFloat[v] = 0.0;
        self.vAux2[v] = 0;
        self.vSym[v] = "";
        self.vSig[v] = -1;
    }

    // becomeCopy turns v into a copy of w.
    fn becomeCopy(ref self, int v, int w) {
        if v == w { panic("ir: BecomeCopy of itself"); }
        self.vUses[w] += 1;
        ref self.reset(v, OP_COPY);
        ref self.addArg(v, w);
        self.vUses[w] -= 1;
    }

    fn becomeConst(ref self, int v, int x) {
        ref self.reset(v, OP_CONST);
        self.vAuxInt[v] = normInt(self.vType[v], x);
    }

    fn isConst(view self, int v) : bool { self.vOp[v] == OP_CONST }

    // constInt is the constant normalized to the type's width (sign-extended).
    fn constInt(view self, int v) : int { normInt(self.vType[v], self.vAuxInt[v]) }

    fn constFloat(view self, int v) : f64 {
        if self.vType[v] == F32 { return roundF32(self.vAuxFloat[v]); }
        self.vAuxFloat[v]
    }

    fn isConstInt(view self, int v, int x) : bool {
        self.vOp[v] == OP_CONST && isInt(self.vType[v]) && mask(self.vType[v], self.vAuxInt[v]) == mask(self.vType[v], x)
    }

    // index is v's position in its block (-1 if not placed).
    fn index(view self, int v) : int {
        let b = self.vBlock[v];
        if b < 0 { return -1; }
        var i = 0;
        while i < self.bValues[b].len() {
            if self.bValues[b][i] == v { return i; }
            i += 1;
        }
        -1
    }

    // copyValueFields copies op, type and aux fields of src into dst.
    fn copyValueFields(ref self, int dst, int src) {
        self.vOp[dst] = self.vOp[src];
        self.vType[dst] = self.vType[src];
        self.vAuxInt[dst] = self.vAuxInt[src];
        self.vAuxFloat[dst] = self.vAuxFloat[src];
        self.vAux2[dst] = self.vAux2[src];
        self.vSym[dst] = self.vSym[src];
        self.vSig[dst] = self.vSig[src];
        self.vPos[dst] = self.vPos[src];
    }

    // addSig stores a call signature and returns its index.
    fn addSig(ref self, view Sig s) : int {
        ref self.sigs.push(s);
        self.sigs.len() - 1
    }

    // ---------------------------------------------------------------- blocks

    fn numPhis(view self, int b) : int {
        var n = 0;
        for v in self.bValues[b] {
            if self.vOp[v] != OP_PHI { break; }
            n += 1;
        }
        n
    }

    fn predIndex(view self, int b, int p) : int {
        var i = 0;
        while i < self.bPreds[b].len() {
            if self.bPreds[b][i] == p { return i; }
            i += 1;
        }
        -1
    }

    fn succIndex(view self, int b, int s) : int {
        var i = 0;
        while i < self.bSuccs[b].len() {
            if self.bSuccs[b][i] == s { return i; }
            i += 1;
        }
        -1
    }

    // removePred removes predecessor i of b and the matching phi arguments.
    fn removePred(ref self, int b, int i) {
        let n = self.bValues[b].len();
        var k = 0;
        while k < n {
            let v = self.bValues[b][k];
            if self.vOp[v] != OP_PHI { break; }
            self.vUses[self.vArgs[v][i]] -= 1;
            removeAt(ref self.vArgs[v], i);
            k += 1;
        }
        removeAt(ref self.bPreds[b], i);
    }

    // removeSucc removes successor edge i of b (and b from its preds).
    fn removeSucc(ref self, int b, int i) {
        let s = self.bSuccs[b][i];
        var occ = 0;
        var j = 0;
        while j < i {
            if self.bSuccs[b][j] == s { occ += 1; }
            j += 1;
        }
        j = 0;
        while j < self.bPreds[s].len() {
            if self.bPreds[s][j] == b {
                if occ == 0 {
                    ref self.removePred(s, j);
                    break;
                }
                occ -= 1;
            }
            j += 1;
        }
        removeAt(ref self.bSuccs[b], i);
        if self.bKind[b] == BLOCK_SWITCH && i < self.bSwitchVals[b].len() { removeAt(ref self.bSwitchVals[b], i); }
    }

    // edgePredIndex is the index in the successor's preds of b's edge i.
    fn edgePredIndex(view self, int b, int i) : int {
        let s = self.bSuccs[b][i];
        var occ = 0;
        var j = 0;
        while j < i {
            if self.bSuccs[b][j] == s { occ += 1; }
            j += 1;
        }
        j = 0;
        while j < self.bPreds[s].len() {
            if self.bPreds[s][j] == b {
                if occ == 0 { return j; }
                occ -= 1;
            }
            j += 1;
        }
        -1
    }

    // redirectSucc points b's edge i at n (dropping the old target's phi
    // arguments for it; n's phis must be extended by the caller).
    fn redirectSucc(ref self, int b, int i, int n) {
        let old = self.bSuccs[b][i];
        let j = self.edgePredIndex(b, i);
        ref self.removePred(old, j);
        self.bSuccs[b][i] = n;
        ref self.bPreds[n].push(b);
    }

    fn removeValue(ref self, int b, int v) {
        var i = 0;
        while i < self.bValues[b].len() {
            if self.bValues[b][i] == v {
                removeAt(ref self.bValues[b], i);
                ref self.resetArgs(v);
                self.vBlock[v] = -1;
                return;
            }
            i += 1;
        }
    }

    fn resetBlock(ref self, int b, int kind) {
        ref self.setControl(b, -1);
        self.bKind[b] = kind;
        ref self.bSwitchVals[b].clear();
        self.bLikely[b] = 0;
    }

    fn removeBlock(ref self, int b) {
        while self.bSuccs[b].len() > 0 { ref self.removeSucc(b, self.bSuccs[b].len() - 1); }
        ref self.setControl(b, -1);
        for v in self.bValues[b] {
            ref self.resetArgs(v);
            self.vBlock[v] = -1;
        }
        ref self.bValues[b].clear();
        var i = 0;
        while i < self.blocks.len() {
            if self.blocks[i] == b {
                removeAt(ref self.blocks, i);
                break;
            }
            i += 1;
        }
    }

    // ---------------------------------------------------------------- constants

    // constIntValue makes an integer constant in the entry block (Go's
    // Func.ConstInt).
    // placeConst puts the new value v, which has no arguments, at the start
    // of the entry block after its phis, or in pendConsts while
    // deferConsts is set.
    fn placeConst(ref self, int v) {
        let e = self.entry();
        if self.deferConsts {
            self.vBlock[v] = e;
            ref self.pendConsts.push(v);
            return;
        }
        ref self.insertAt(e, self.numPhis(e), v);
    }

    // flushConsts ends deferConsts: the waiting values go after the entry
    // phis in one pass, the last made first, as placeConst would have put
    // them one at a time.
    fn flushConsts(ref self) {
        self.deferConsts = false;
        let n = self.pendConsts.len();
        if n == 0 { return; }
        let e = self.entry();
        let np = self.numPhis(e);
        let old = mem.take(self.bValues[e]);
        var vals = List<int>.withCapacity(old.len() + n);
        var i = 0;
        while i < np {
            ref vals.push(old[i]);
            i += 1;
        }
        var k = n - 1;
        while k >= 0 {
            ref vals.push(self.pendConsts[k]);
            k -= 1;
        }
        while i < old.len() {
            ref vals.push(old[i]);
            i += 1;
        }
        self.bValues[e] = mem.take(vals);
        ref self.pendConsts.clear();
    }

    fn constIntValue(ref self, int t, int x) : int {
        let v = ref self.newValue0(OP_CONST, t);
        self.vAuxInt[v] = normInt(t, x);
        ref self.placeConst(v);
        v
    }

    fn constFloatValue(ref self, int t, f64 x) : int {
        let v = ref self.newValue0(OP_CONST, t);
        self.vAuxFloat[v] = if t == F32 { roundF32(x) } else { x };
        ref self.placeConst(v);
        v
    }

    // addInlines records that callee's values are inlined at call and
    // returns the base to add to inlined positions' inline indexes: an
    // inlined value's Inl becomes remap(Inl) = base + Inl (Go's closure).
    fn addInlines(ref self, view Func callee, int call) : int {
        ref self.inlCallee.push(callee.name);
        ref self.inlCall.push(call);
        let site = self.inlCallee.len();
        var j = 0;
        while j < callee.inlCallee.len() {
            var c = callee.inlCall[j];
            let ci = posInl(c);
            c = withInl(c, if ci >= 0 && ci <= j { site + ci } else { site });
            ref self.inlCallee.push(callee.inlCallee[j]);
            ref self.inlCall.push(c);
            j += 1;
        }
        site
    }
}

// remapInl maps a callee position's inline index into the caller after
// addInlines returned site (Go's remap: 0 -> site, j+1 -> site + j + 1).
fn remapInl(int p, int site, int calleeInlines) : int {
    let i = posInl(p);
    if i >= 0 && i <= calleeInlines { return withInl(p, site + i); }
    withInl(p, site)
}

fn removeAt(ref List<int> xs, int i) {
    var j = i;
    while j + 1 < xs.len() {
        xs[j] = xs[j + 1];
        j += 1;
    }
    ref xs.truncate(xs.len() - 1);
}

// normInt sign-extends x from the width of t.
fn normInt(int t, int x) : int {
    if t == I1 { return x & 1; }
    if t == I8 { return ((x & 255) ^ 128) - 128; }
    if t == I16 { return ((x & 65535) ^ 32768) - 32768; }
    if t == I32 { return ((x & 4294967295) ^ 2147483648) - 2147483648; }
    x
}

// mask keeps the low bits of x that type t holds (as Go's Mask on uint64).
fn mask(int t, int x) : int {
    if t == I1 { return x & 1; }
    if t == I8 { return x & 255; }
    if t == I16 { return x & 65535; }
    if t == I32 { return x & 4294967295; }
    x
}

// roundF32 rounds an f64 to the nearest f32 (float64(float32(x))).
fn roundF32(f64 x) : f64 {
    let b = core.bitcast<int>(x);
    let b32 = f64BitsToF32Bits(b);
    core.bitcast<f64>(f32BitsToF64Bits(b32))
}

fn float64Bits(f64 x) : int { core.bitcast<int>(x) }
fn float32Bits(f64 x) : int { f64BitsToF32Bits(core.bitcast<int>(x)) }
fn floatEq(f64 a, f64 b) : bool { core.bitcast<int>(a) == core.bitcast<int>(b) }

// f64BitsToF32Bits rounds f64 bits to the nearest f32's bits (round to
// nearest even, like float32(x)).
fn f64BitsToF32Bits(int b) : int {
    let sign = (b >> 63) & 1;
    let e = (b >> 52) & 2047;
    let m = b & 4503599627370495;
    if e == 2047 {
        return (sign << 31) | 2139095040 | (if m != 0 { 4194304 | (m >> 29) } else { 0 });
    }
    if e == 0 && m == 0 { return sign << 31; }
    var exp = e - 1023 + 127;
    let mant = if e == 0 { m << 1 } else { m | 4503599627370496 };
    var shift = 29;
    if exp <= 0 {
        shift = 29 + 1 - exp;
        exp = 0;
    }
    if shift > 60 { return sign << 31; }
    let keep = mant >> shift;
    let rest = mant & ((1 << shift) - 1);
    let half = 1 << (shift - 1);
    var r = keep;
    if rest > half || (rest == half && (keep & 1) == 1) { r += 1; }
    if exp == 0 { return (sign << 31) | r; }
    if r >= 16777216 {
        r = r >> 1;
        exp += 1;
    }
    if exp >= 255 { return (sign << 31) | 2139095040; }
    (sign << 31) | (exp << 23) | (r & 8388607)
}

// f32BitsToF64Bits widens f32 bits to the f64 with the same value.
fn f32BitsToF64Bits(int b) : int {
    let sign = (b >> 31) & 1;
    let e = (b >> 23) & 255;
    var m = b & 8388607;
    if e == 255 { return (sign << 63) | (2047 << 52) | (m << 29); }
    if e == 0 {
        if m == 0 { return sign << 63; }
        // subnormal: normalize
        var exp = -126;
        while m & 8388608 == 0 {
            m = m << 1;
            exp -= 1;
        }
        m = m & 8388607;
        return (sign << 63) | ((exp + 1023) << 52) | (m << 29);
    }
    (sign << 63) | ((e - 127 + 1023) << 52) | (m << 29)
}

// Global is a data object. hasData false with size > 0 is zero-filled
// (bss); relocations write the address of a symbol (plus an addend) at an
// offset.
struct Global {
    str name;
    List<u8> data;
    bool hasData;
    int size;
    int align;
    bool readOnly;
    List<int> relOff;
    List<str> relSym;
    List<int> relAddend;
    int linkage;
    str lib;
}

fn newGlobal(str name, int sz, int align) : Global {
    Global {
        name: name, data: List<u8>(), hasData: false, size: sz, align: align, readOnly: false,
        relOff: List<int>(), relSym: List<str>(), relAddend: List<int>(), linkage: LINK_INTERNAL, lib: "",
    }
}

// debugger type kinds (Go's DbgKind)
const DBG_SIGNED = 0;
const DBG_UNSIGNED = 1;
const DBG_BOOL = 2;
const DBG_FLOAT = 3;
const DBG_CHAR = 4;
const DBG_POINTER = 5;
const DBG_STRUCT = 6;
const DBG_ARRAY = 7;

// DbgTypes are the debugger types a module's variables have (Go's
// *DbgType, which is compared by identity): kind, name, size, element (-1
// for nil), array length and struct fields, by id. A Func's dvType holds
// an id, -1 for nil.
struct DbgTypes {
    List<int> kind;
    List<str> name;
    List<int> size;
    List<int> elem;
    List<int> len;
    List<List<str>> fName;
    List<List<int>> fOff;
    List<List<int>> fType;
}

fn newDbgTypes() : DbgTypes {
    DbgTypes {
        kind: List<int>(), name: List<str>(), size: List<int>(), elem: List<int>(), len: List<int>(),
        fName: List<List<str>>(), fOff: List<List<int>>(), fType: List<List<int>>(),
    }
}

impl DbgTypes {
    fn add(ref self, int kind, str name, int size, int elem, int len) : int {
        ref self.kind.push(kind);
        ref self.name.push(name);
        ref self.size.push(size);
        ref self.elem.push(elem);
        ref self.len.push(len);
        ref self.fName.push(List<str>());
        ref self.fOff.push(List<int>());
        ref self.fType.push(List<int>());
        self.kind.len() - 1
    }

    fn addField(ref self, int t, str name, int off, int ft) {
        ref self.fName[t].push(name);
        ref self.fOff[t].push(off);
        ref self.fType[t].push(ft);
    }

    // assign makes t a copy of type u (Go's *d = *u).
    fn assign(ref self, int t, int u) {
        self.kind[t] = self.kind[u];
        self.name[t] = self.name[u];
        self.size[t] = self.size[u];
        self.elem[t] = self.elem[u];
        self.len[t] = self.len[u];
        self.fName[t] = self.fName[u];
        self.fOff[t] = self.fOff[u];
        self.fType[t] = self.fType[u];
    }
}

// Module is a compiled program: functions, globals, the shared libraries
// it needs and the symbol of the Bismuth main function.
struct Module {
    List<Func> funcs;
    List<Global> globals;
    List<str> libs;
    str entry;
    // fini: a shared library's exit function (DT_FINI_ARRAY), or ""
    str fini = "";
    util.StrMap funcIdx;
    util.StrMap globalIdx;
    // source file names of positions (Go's process-wide FileIndex table):
    // index 0 is the unknown file
    List<str> files;
    util.StrMap fileIdx;
    // debugger types of the functions' variables
    DbgTypes dbgTypes;
}

fn newModule() : Module {
    var files = List<str>();
    ref files.push("");
    Module { funcs: List<Func>(), globals: List<Global>(), libs: List<str>(), entry: "", funcIdx: util.StrMap.new(), globalIdx: util.StrMap.new(), files: files, fileIdx: util.StrMap.new(), dbgTypes: newDbgTypes() }
}

impl Module {
    // fileIndex is the index of a source file name in the file table.
    fn fileIndex(ref self, str name) : int {
        let have = self.fileIdx.get(name);
        if have >= 0 { return have; }
        let i = self.files.len();
        ref self.files.push(name);
        ref self.fileIdx.put(name, i);
        i
    }

    fn fileName(view self, int i) : str { if i <= 0 || i >= self.files.len() { "" } else { self.files[i] } }

    // posString renders a position as Go's Pos.String does.
    fn posString(view self, int p) : str {
        if p == 0 { return ""; }
        var s = "{self.fileName(posFile(p))}:{posLine(p)}:{posCol(p)}";
        if posInl(p) != 0 { s = "{s} inl={posInl(p)}"; }
        s
    }

    // funcIndex is the index of the function named name (-1 for none).
    fn funcIndex(view self, view str name) : int { self.funcIdx.get(name) }

    fn globalIndex(view self, view str name) : int { self.globalIdx.get(name) }

    // newFunc adds a function definition with the given signature; its
    // entry block holds one OpParam per parameter.
    fn newFunc(ref self, str name, view List<int> params, int ret) : int {
        var f = emptyFunc(name, params, ret);
        let entry = ref f.newBlock(BLOCK_PLAIN);
        var i = 0;
        while i < params.len() {
            let p = ref f.append0(entry, OP_PARAM, params[i]);
            f.vAuxInt[p] = i;
            ref f.paramValues.push(p);
            i += 1;
        }
        // a definition of a function imported earlier under its name (an
        // export c fn standing in for an extern c fn, as std's C library
        // functions do on UEFI) takes the import's place, so the calls
        // already made to it reach the definition
        let have = self.funcIdx.get(name);
        if have >= 0 && self.funcs[have].linkage == LINK_IMPORT {
            self.funcs[have] = mem.take(f);
            return have;
        }
        let id = self.funcs.len();
        ref self.funcs.push(mem.take(f));
        ref self.funcIdx.put(name, id);
        id
    }

    // importFunc declares an external function from a shared library.
    fn importFunc(ref self, str name, view Sig sig, str lib) : int {
        let have = self.funcIdx.get(name);
        if have >= 0 { return have; }
        var f = emptyFunc(name, sig.params, sig.ret);
        f.sig = sig;
        f.linkage = LINK_IMPORT;
        f.abi = ABI_C;
        f.lib = lib;
        let id = self.funcs.len();
        ref self.funcs.push(mem.take(f));
        ref self.funcIdx.put(name, id);
        id
    }

    fn addGlobal(ref self, view Global g) : int {
        let id = self.globals.len();
        ref self.globalIdx.put(g.name, id);
        ref self.globals.push(g);
        id
    }

    // reindex rebuilds the name indexes after functions or globals were
    // removed or reordered.
    fn reindex(ref self) {
        self.funcIdx = util.StrMap.new();
        var i = 0;
        while i < self.funcs.len() {
            ref self.funcIdx.put(self.funcs[i].name, i);
            i += 1;
        }
        self.globalIdx = util.StrMap.new();
        i = 0;
        while i < self.globals.len() {
            ref self.globalIdx.put(self.globals[i].name, i);
            i += 1;
        }
    }
}

// libFile is the file a library named without an extension stands for on
// the target OS (Go's LibFile).
fn libFile(view str os, str lib) : str {
    if lib == "" || hasAny(lib, "./\\") { return lib; }
    if os == "windows" {
        if lib == "c" || lib == "m" { return "ucrtbase.dll"; }
        return "{lowerAscii(lib)}.dll";
    }
    if os == "darwin" {
        if lib == "c" || lib == "m" || lib == "System" { return "/usr/lib/libSystem.B.dylib"; }
        return "lib{lib}.dylib";
    }
    if lib == "c" { return "libc.so.6"; }
    if lib == "m" { return "libm.so.6"; }
    "lib{lib}.so"
}

fn hasAny(view str s, view str chars) : bool {
    var i = 0;
    while i < s.len() {
        var j = 0;
        while j < chars.len() {
            if s.byteAt(i) == chars.byteAt(j) { return true; }
            j += 1;
        }
        i += 1;
    }
    false
}

fn lowerAscii(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let b = s.byteAt(i);
        if b >= 65 && b <= 90 { ref sb.writeByte(b + 32); } else { ref sb.writeByte(b); }
        i += 1;
    }
    sb.str()
}
