// mwasm.wsimd: vector values as WebAssembly v128 (#806). F32X4, F64X2 and
// I32X4 fill a v128; an F32X2 sits in its low 8 bytes (lane-wise f32x4
// ops on it leave the high lanes unused). A function whose every vector
// value is one lowerable says is selected here keeps them; any other is
// scalarized first (mir/scalarize.bi), as is a function with I32X8 values
// or VOps (byte-level x86 operations).

import mir.ir;
import mwasm.wbin as wb;

// SIMD (0xFD) opcodes
const V_LOAD = 0;
const V_STORE = 11;
const V_CONST = 12;
const V_SHUFFLE = 13;
const V_I32X4_SPLAT = 17;
const V_F32X4_SPLAT = 19;
const V_F64X2_SPLAT = 20;
const V_I32X4_EXTRACT = 27;
const V_I32X4_REPLACE = 28;
const V_F32X4_EXTRACT = 31;
const V_F32X4_REPLACE = 32;
const V_F64X2_EXTRACT = 33;
const V_F64X2_REPLACE = 34;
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
const V_I32X4_SHL = 171;
const V_I32X4_SHR_S = 172;
const V_I32X4_SHR_U = 173;
const V_I32X4_ADD = 174;
const V_I32X4_SUB = 177;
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
    if op == ir.OP_VOP || t == ir.I32X8 { return false; }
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
