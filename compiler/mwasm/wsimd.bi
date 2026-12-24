// mwasm.wsimd: vector values as WebAssembly v128 (#806). F32X4, F64X2 and
// I32X4 fill a v128; an F32X2 sits in its low 8 bytes (lane-wise f32x4
// ops on it leave the high lanes unused); an I32X8 is two I32X4s by now
// (mir/halve.bi). The VOps, on 8-, 16-, 32- and 64-bit lanes, are one to
// a few instructions each (vop1, wfunc.emitVop), all but the CPU's
// SHA-256, AES and carry-less products, which wasm lacks: a function with
// one of those has a value lowerable refuses, and is scalarized whole
// (mir/scalarize.bi).

import mir.ir;
import mwasm.wbin as wb;

// SIMD (0xFD) opcodes
const V_LOAD = 0;
const V_STORE = 11;
const V_CONST = 12;
const V_SHUFFLE = 13;
const V_I8X16_SWIZZLE = 14;
const V_I32X4_SPLAT = 17;
const V_F32X4_SPLAT = 19;
const V_F64X2_SPLAT = 20;
const V_I32X4_EXTRACT = 27;
const V_I32X4_REPLACE = 28;
const V_I64X2_EXTRACT = 29;
const V_I64X2_REPLACE = 30;
const V_F32X4_EXTRACT = 31;
const V_F32X4_REPLACE = 32;
const V_F64X2_EXTRACT = 33;
const V_F64X2_REPLACE = 34;
const V_I8X16_EQ = 35;
const V_I8X16_GT_U = 40;
const V_I16X8_EQ = 45;
const V_I16X8_NE = 46;
const V_I16X8_GT_S = 49;
const V_I32X4_EQ = 55;
const V_I32X4_NE = 56;
const V_I32X4_GT_S = 59;
const V_I32X4_GT_U = 60;
const V_F32X4_NE = 66;
const V_F32X4_LT = 67;
const V_F32X4_GT = 68;
const V_F64X2_NE = 72;
const V_F64X2_LT = 73;
const V_F64X2_GT = 74;
const V_AND = 78;
const V_OR = 80;
const V_XOR = 81;
const V_BITSELECT = 82;
const V_STORE64_LANE = 91;
const V_LOAD64_ZERO = 93;
const V_I8X16_NARROW_I16X8_U = 102;
const V_I8X16_ADD = 110;
const V_I8X16_ADD_SAT_U = 112;
const V_I8X16_SUB = 113;
const V_I8X16_SUB_SAT_U = 115;
const V_I8X16_MIN_U = 119;
const V_I8X16_MAX_U = 121;
const V_I16X8_EXTADD_I8X16_U = 125;
const V_I32X4_EXTADD_I16X8_U = 127;
const V_I16X8_ABS = 128;
const V_I16X8_NARROW_I32X4_S = 133;
const V_I16X8_SHL = 139;
const V_I16X8_SHR_S = 140;
const V_I16X8_SHR_U = 141;
const V_I16X8_ADD = 142;
const V_I16X8_ADD_SAT_S = 143;
const V_I16X8_SUB = 145;
const V_I16X8_SUB_SAT_S = 146;
const V_I16X8_MUL = 149;
const V_I16X8_MIN_S = 150;
const V_I16X8_MAX_S = 152;
const V_I32X4_ABS = 160;
const V_I32X4_SHL = 171;
const V_I32X4_SHR_S = 172;
const V_I32X4_SHR_U = 173;
const V_I32X4_ADD = 174;
const V_I32X4_SUB = 177;
const V_I32X4_MUL = 181;
const V_I32X4_MIN_S = 182;
const V_I32X4_MIN_U = 183;
const V_I32X4_MAX_S = 184;
const V_I32X4_MAX_U = 185;
const V_I32X4_DOT_I16X8_S = 186;
const V_I32X4_EXTMUL_LOW_I16X8_S = 188;
const V_I32X4_EXTMUL_HIGH_I16X8_S = 189;
const V_I64X2_SHL = 203;
const V_I64X2_SHR_U = 205;
const V_I64X2_ADD = 206;
const V_I64X2_SUB = 209;
const V_I64X2_EXTMUL_LOW_I32X4_U = 222;
const V_F32X4_ABS = 224;
const V_F32X4_NEG = 225;
const V_F32X4_SQRT = 227;
const V_F32X4_ADD = 228;
const V_F64X2_ABS = 236;
const V_F64X2_NEG = 237;
const V_F64X2_SQRT = 239;
const V_F64X2_ADD = 240;

// lowerable reports whether every vector value of f is one selected here.
fn lowerable(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if !valueOK(f, v) { return false; }
        }
    }
    true
}

fn isV(int t) : bool { t == ir.F32X2 || t == ir.F32X4 || t == ir.F64X2 || t == ir.I32X4 }

fn valueOK(view ir.Func f, int v) : bool {
    let t = f.vType[v];
    let op = f.vOp[v];
    if t == ir.I32X8 { return false; }
    if op == ir.OP_VOP { return vopOK(f, v); }
    for a in f.vArgs[v] {
        if f.vType[a] == ir.I32X8 { return false; }
    }
    if op == ir.OP_VEXTRACT { return isV(f.vType[f.vArgs[v][0]]); }
    if op == ir.OP_STORE && ir.isVec(f.vType[f.vArgs[v][1]]) { return isV(f.vType[f.vArgs[v][1]]); }
    if !ir.isVec(t) {
        // no other scalar takes a vector
        for a in f.vArgs[v] {
            if ir.isVec(f.vType[a]) { return false; }
        }
        return true;
    }
    if op == ir.OP_BITCAST {
        let s = f.vType[f.vArgs[v][0]];
        return isV(s) && (s == ir.F32X2) == (t == ir.F32X2);
    }
    if op == ir.OP_ADD || op == ir.OP_SUB || op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR {
        return t == ir.I32X4 || op >= ir.OP_AND;
    }
    if op >= ir.OP_SHL && op <= ir.OP_ASHR { return t == ir.I32X4; }
    if op >= ir.OP_FADD && op <= ir.OP_FMAX { return t != ir.I32X4; }
    op == ir.OP_LOAD || op == ir.OP_PHI || op == ir.OP_COPY || op == ir.OP_UNDEF || op == ir.OP_SELECT || op == ir.OP_VBUILD ||
        op == ir.OP_VSPLAT || op == ir.OP_VSHUFFLE
}

// vopOK reports whether VOp v is one wfunc.emitVop writes: any on 16-byte
// vectors but the SHA-256, AES and carry-less ones, a byte count constant.
fn vopOK(view ir.Func f, int v) : bool {
    let k = f.vAuxInt[v];
    if k <= 0 || k >= ir.VOP_COUNT || ir.vopSha(k) || ir.vopAes(k) || k == ir.VOP_CLMULLO || k == ir.VOP_CLMULHI { return false; }
    for a in f.vArgs[v] {
        if f.vType[a] == ir.I32X8 { return false; }
    }
    if ir.vopByteShift(k) || k == ir.VOP_ALIGNR { return ir.vopByteCount(f, v) >= 0; }
    true
}

// vop1 is the instruction that is VOp kind k, its operands in order, or
// -1 if k takes several (wfunc.emitVop).
fn vop1(int k) : int {
    match k {
        ir.VOP_ADD8 => V_I8X16_ADD,
        ir.VOP_ADD16 => V_I16X8_ADD,
        ir.VOP_SUB8 => V_I8X16_SUB,
        ir.VOP_SUB16 => V_I16X8_SUB,
        ir.VOP_ADDSATU8 => V_I8X16_ADD_SAT_U,
        ir.VOP_SUBSATU8 => V_I8X16_SUB_SAT_U,
        ir.VOP_ADDSATS16 => V_I16X8_ADD_SAT_S,
        ir.VOP_SUBSATS16 => V_I16X8_SUB_SAT_S,
        ir.VOP_MUL16 => V_I16X8_MUL,
        ir.VOP_MUL32 => V_I32X4_MUL,
        ir.VOP_MADD16 => V_I32X4_DOT_I16X8_S,
        ir.VOP_MINU8 => V_I8X16_MIN_U,
        ir.VOP_MAXU8 => V_I8X16_MAX_U,
        ir.VOP_MINS16 => V_I16X8_MIN_S,
        ir.VOP_MAXS16 => V_I16X8_MAX_S,
        ir.VOP_MINS32 => V_I32X4_MIN_S,
        ir.VOP_MAXS32 => V_I32X4_MAX_S,
        ir.VOP_MINU32 => V_I32X4_MIN_U,
        ir.VOP_MAXU32 => V_I32X4_MAX_U,
        ir.VOP_EQ8 => V_I8X16_EQ,
        ir.VOP_EQ16 => V_I16X8_EQ,
        ir.VOP_EQ32 => V_I32X4_EQ,
        ir.VOP_GTU8 => V_I8X16_GT_U,
        ir.VOP_GTS16 => V_I16X8_GT_S,
        ir.VOP_GTS32 => V_I32X4_GT_S,
        ir.VOP_GTU32 => V_I32X4_GT_U,
        ir.VOP_PACKS32 => V_I16X8_NARROW_I32X4_S,
        ir.VOP_PACKU16 => V_I8X16_NARROW_I16X8_U,
        ir.VOP_ABS16 => V_I16X8_ABS,
        ir.VOP_ABS32 => V_I32X4_ABS,
        ir.VOP_SHL16 => V_I16X8_SHL,
        ir.VOP_SHR16 => V_I16X8_SHR_U,
        ir.VOP_SRA16 => V_I16X8_SHR_S,
        ir.VOP_ADD64 => V_I64X2_ADD,
        ir.VOP_SUB64 => V_I64X2_SUB,
        ir.VOP_SHL64 => V_I64X2_SHL,
        ir.VOP_SHR64 => V_I64X2_SHR_U,
        _ => -1,
    }
}

// vopShuffle is the i8x16.shuffle that is VOp kind k, or an empty list:
// indexes 0..15 are operand a's bytes, 16..31 operand b's (zeros for a
// byte shift, whose count is n). ALIGNR's low half is its second operand:
// its indexes are of (b, a).
fn vopShuffle(int k, int n) : List<int> {
    var bs = List<int>();
    for i in 0..16 {
        if k == ir.VOP_SHRBYTES {
            ref bs.push(if i + n < 16 { i + n } else { 16 });
        } else if k == ir.VOP_SHLBYTES {
            ref bs.push(if i >= n { i - n } else { 16 });
        } else if k == ir.VOP_ALIGNR {
            ref bs.push(i + n);
        } else if k >= ir.VOP_ZIPLO8 && k <= ir.VOP_ZIPHI16 {
            // element e of the result is a's or b's in turn
            let w = if k <= ir.VOP_ZIPHI8 { 1 } else { 2 };
            let e = i / w;
            let from = if k == ir.VOP_ZIPHI8 || k == ir.VOP_ZIPHI16 { 8 } else { 0 };
            ref bs.push(from + e / 2 * w + i % w + 16 * (e % 2));
        }
    }
    bs
}

// everyOther is the i8x16.shuffle of the elements of w bytes at even
// places of the pair (a, b), or those at odd ones.
fn everyOther(int w, bool odd) : List<int> {
    var bs = List<int>();
    for i in 0..16 { ref bs.push(i / w * 2 * w + i % w + if odd { w } else { 0 }); }
    bs
}

// constBytes are the 16 bytes of vector v if it is a VBuild or VSplat of
// constants, else an empty list.
fn constBytes(view ir.Func f, int v) : List<int> {
    var bs = List<int>();
    let t = f.vType[v];
    if (f.vOp[v] != ir.OP_VBUILD && f.vOp[v] != ir.OP_VSPLAT) || t == ir.F32X2 { return bs; }
    for i in 0..ir.lanes(t) {
        var a = f.vArgs[v][if f.vOp[v] == ir.OP_VSPLAT { 0 } else { i }];
        while f.vOp[a] == ir.OP_COPY { a = f.vArgs[a][0]; }
        if f.vOp[a] != ir.OP_CONST { return List<int>(); }
        let x = if t == ir.I32X4 { f.vAuxInt[a] } else if t == ir.F32X4 { ir.float32Bits(f.vAuxFloat[a]) } else { ir.float64Bits(f.vAuxFloat[a]) };
        for k in 0..ir.size(ir.elemType(t)) { ref bs.push((x >> (8 * k)) & 255); }
    }
    bs
}

// the lane-wise opcodes of type t
fn splatOp(int t) : int { if t == ir.F64X2 { V_F64X2_SPLAT } else if t == ir.I32X4 { V_I32X4_SPLAT } else { V_F32X4_SPLAT } }
fn extractOp(int t) : int { if t == ir.F64X2 { V_F64X2_EXTRACT } else if t == ir.I32X4 { V_I32X4_EXTRACT } else { V_F32X4_EXTRACT } }
fn replaceOp(int t) : int { if t == ir.F64X2 { V_F64X2_REPLACE } else if t == ir.I32X4 { V_I32X4_REPLACE } else { V_F32X4_REPLACE } }

// floatOp is the f32x4 or f64x2 opcode of a float op (FADD..FABS).
fn floatOp(int t, int op) : int {
    let d = t == ir.F64X2;
    if op == ir.OP_FNEG { return if d { V_F64X2_NEG } else { V_F32X4_NEG }; }
    if op == ir.OP_FSQRT { return if d { V_F64X2_SQRT } else { V_F32X4_SQRT }; }
    if op == ir.OP_FABS { return if d { V_F64X2_ABS } else { V_F32X4_ABS }; }
    // add, sub, mul, div are consecutive in both
    (if d { V_F64X2_ADD } else { V_F32X4_ADD }) + (op - ir.OP_FADD)
}

// shuffleBytes are the i8x16.shuffle indexes of a VShuffle of type t.
fn shuffleBytes(int t, int mask) : List<int> {
    let n = ir.lanes(t);
    let es = ir.size(ir.elemType(t));
    var bs = List<int>();
    for i in 0..n {
        let s = ir.shuffleSrc(t, mask, i);
        let base = if s < n { s * es } else { 16 + (s - n) * es };
        for k in 0..es { ref bs.push(base + k); }
    }
    while bs.len() < 16 { ref bs.push(0); }
    bs
}

// simd writes a SIMD instruction's prefix and opcode.
fn simd(ref wb.Buf b, int sub) {
    ref b.byte(0xFD);
    ref b.u32(sub);
}

// shuffle writes an i8x16.shuffle of the two vectors pushed.
fn shuffle(ref wb.Buf b, view List<int> idx) {
    ref b.byte(0xFD);
    ref b.u32(V_SHUFFLE);
    for i in idx { ref b.byte(i); }
}

// vconst pushes a constant of 16 bytes.
fn vconst(ref wb.Buf b, view List<int> bytes) {
    ref b.byte(0xFD);
    ref b.u32(V_CONST);
    for x in bytes { ref b.byte(x); }
}
