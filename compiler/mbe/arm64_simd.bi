// arm64_simd: NEON instruction selection for the vector values (#426).
// A vector lives in a V register: an F32X4, F64X2 or I32X4 in all 128
// bits (q), an F32X2 in the low 64 (d, the bits above unspecified); an
// I32X8 is two I32X4s by then (mir/halve.bi, which arm64_emit runs
// first). Loads and stores are ldr/str q (d), spills of vector registers
// 16-byte slots, and their copies mov v.16b (isel.copy). Most operations
// are one instruction (neon.bi): the float arithmetic (fminnm and fmaxnm
// for FMin and FMax, as the scalar code), the integer lane-wise ops and
// VShuffle's interleaves (zip1, zip2 of 4s or 2d), and the VOps:
//
//	add8/16, sub8/16      add, sub .16b/.8h
//	addsatu8, subsatu8    uqadd, uqsub .16b
//	addsats16, subsats16  sqadd, sqsub .8h
//	mul16, mul32          mul .8h/.4s
//	mulhis16              smull, smull2, uzp2 (the products' high halves)
//	madd16                smull, smull2, addp .4s (pmaddwd's pairs)
//	sadu8                 uabd, then uaddlp to 16, 32 and 64 bits
//	                      (psadbw's two 64-bit sums)
//	min/max u8, s16, s32, u32   umin/umax, smin/smax
//	eq8/16/32             cmeq
//	gtu8, gts16/32, gtu32 cmhi, cmgt
//	packs32, packu16      sqxtn+sqxtn2, sqxtun+sqxtun2
//	ziplo/hi8, 16         zip1, zip2 (uxtl, uxtl2 with zeros: widenLo/Hi)
//	abs16, abs32          abs (of the minimum, itself, as pabsw)
//	shl16, shr16, sra16   shl, ushr, sshr #n; by a register ushl/sshl by
//	                      the count (mod 16) dup'ed, negated for right
//	shuf8                 tbl of idx & 0x8f: pshufb's idx & 15, and 0
//	                      where bit 7 is set (tbl's 0 for an index > 15)
//	signs16, signs32      cmlt #0, cmeq #0, eor, sub, bic
//	hadd16, hadd32        addp (phaddw's order: a's pairs, then b's)
//	shrbytes, shlbytes    ext with a zero register (psrldq, pslldq)
//	from64, to64          ldr d (a load's), fmov d, x; str d, fmov x, d
//	add64, sub64          add, sub .2d
//	shl64, shr64          shl, ushr .2d #n; by a register ushl as above
//	mulu32                xtn .2s of each, umull .2d (pmuludq's low
//	                      halves' products)
//	alignr                ext of the pair (b, a)
//	clmullo, clmulhi      pmull, pmull2 (1q of 1d/2d)
//	aese, aesmc           aese, aesmc (x86-64's aesenc and aesenclast are
//	                      scalarized)
//	sha256h, h2, su0, su1 the SHA2 instructions (x86-64's SHA VOps are
//	                      scalarized)
//
// The 32-bit lanes' shifts by a constant are shl, ushr, sshr, by a
// register ushl/sshl as the 16-bit ones; an arithmetic shift right by 16
// of zipLo16(a, a) (i16x8.widenLo) is sxtl, of zipHi16 sxtl2; a rotate
// (u32x4.rotl) is shl and sri, rev32 .8h by 16. A select is the condition
// as a mask (csetm, dup) and bsl; VBuild is dup and ins, of constants a
// movi or a constant pool load; VSplat dup; VExtract umov or dup to a
// scalar. arm64_emit.bi falls back to scalarizing a function that has a
// vector value lowerable says isn't selected here.

import mir.ir;
import mir.eval;
import mbe.mir;
import mbe.isel;
import mbe.backend;
import mbe.arm64_mir as am;
import mbe.arm64_isel as ai;
import marm64.neon;

fn none() : mir.Opnd { mir.noOp() }
fn r(int x) : mir.Opnd { mir.regOp(x) }

// lowerable reports whether every vector value of f (of 16 bytes or
// fewer: I32X8s are halved first) is selected here.
fn lowerable(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if !valueOK(f, v) { return false; }
        }
    }
    true
}

fn valueOK(view ir.Func f, int v) : bool {
    if f.vType[v] == ir.I32X8 { return false; }
    for a in f.vArgs[v] {
        if f.vType[a] == ir.I32X8 { return false; }
    }
    let op = f.vOp[v];
    if op == ir.OP_VOP {
        let k = f.vAuxInt[v];
        if k <= 0 || k >= ir.VOP_COUNT || (k >= ir.VOP_GETLO && k <= ir.VOP_JOIN) || ir.vopShaX86(k) || ir.vopAesX86(k) { return false; }
        return !(ir.vopByteShift(k) || k == ir.VOP_ALIGNR) || ir.vopByteCount(f, v) >= 0;
    }
    if op == ir.OP_VSHUFFLE { return ir.shuffleMask(f.vAuxInt[v]); }
    true
}

// handles reports whether v is a vector value (or uses one) that a64Vec
// selects.
fn handles(view isel.FB fb, view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    if op == ir.OP_VOP || op == ir.OP_VEXTRACT || op == ir.OP_VBUILD || op == ir.OP_VSPLAT || op == ir.OP_VSHUFFLE { return true; }
    if op == ir.OP_STORE {
        let x = f.vArgs[v][1];
        return ir.isVec(f.vType[x]) || to64Absorbed(fb, f, x);
    }
    ir.isVec(f.vType[v]) && op != ir.OP_PHI && op != ir.OP_UNDEF && op != ir.OP_CONST && op != ir.OP_PARAM && op != ir.OP_BITCAST
}

// to64Absorbed reports whether x is a to64 VOp its store writes itself
// (isel.to64Store, a64VecAnalyze); any other value a store stores, a
// VOp's result included, is stored whole.
fn to64Absorbed(view isel.FB fb, view ir.Func f, int x) : bool { f.vOp[x] == ir.OP_VOP && f.vAuxInt[x] == ir.VOP_TO64 && fb.absorb[x] }

// arrOf is the arrangement of the lane-wise ops of vector type t.
fn arrOf(int t) : int {
    if t == ir.F32X2 { return neon.ARR_2S; }
    if t == ir.F64X2 { return neon.ARR_2D; }
    neon.ARR_4S
}

// vi emits NEON op on arrangement arr: d = n op m (n or m -1 for none).
fn vi(ref isel.FB fb, int op, int arr, int d, int n, int m, int imm) {
    var ins = am.mi(am.MA_VOP, op, 16, r(d), if n >= 0 { r(n) } else { none() }, if m >= 0 { r(m) } else { none() }, none());
    ins.sz2 = arr;
    ins.imm = imm;
    isel.emit(ref fb, ins);
}

fn v3(ref isel.FB fb, int op, int arr, int d, int n, int m) { vi(ref fb, op, arr, d, n, m, 0); }

fn wide(ref isel.FB fb) : int { ref fb.mf.newWide() }

fn zeroInto(ref isel.FB fb, int d) { vi(ref fb, neon.V_MOVI, neon.ARR_2D, d, -1, -1, 0); }

// ---------------------------------------------------------------------------
// Analysis

// a64VecAnalyze marks the values emitted as part of their one user: a
// from64's i64 load (ldr d), a to64 a store stores (str d), a rotate's two
// shifts, the zip of a sign-extending widen (sxtl) and the zeros of a
// zero-extending one (uxtl).
fn a64VecAnalyze(ref isel.FB fb, view ir.Func f) {
    for b in fb.order {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_VOP && f.vAuxInt[v] == ir.VOP_FROM64 {
                let ld = f.vArgs[v][0];
                if f.vOp[ld] == ir.OP_LOAD && f.vType[ld] == ir.I64 && fb.nuses[ld] == 1 && fb.usersV[ld].len() == 1 && f.vBlock[ld] == f.vBlock[v] && fb.epoch[ld] == fb.epoch[v] {
                    fb.absorb[ld] = true;
                    fb.foldLd[ld] = true;
                }
            } else if isel.to64Store(fb, f, v) {
                fb.absorb[f.vArgs[v][1]] = true;
            } else if rotateOf(fb, f, v) >= 0 {
                fb.absorb[f.vArgs[v][0]] = true;
                fb.absorb[f.vArgs[v][1]] = true;
            } else if sxtlOf(fb, f, v) >= 0 {
                let z = f.vArgs[v][0];
                fb.absorb[z] = true;
                // a second build of the same lanes only the zip read
                let y = f.vArgs[z][1];
                if y != f.vArgs[z][0] && fb.nuses[y] == 1 { fb.absorb[y] = true; }
            } else if op == ir.OP_VOP && f.vAuxInt[v] >= ir.VOP_ZIPLO8 && f.vAuxInt[v] <= ir.VOP_ZIPHI16 {
                // a zero vector only a widen reads (uxtl) is not made
                let y = f.vArgs[v][1];
                if isZero(f, y) && f.vArgs[v][0] != y && fb.nuses[y] == 1 { fb.absorb[y] = true; }
            }
        }
    }
}

// rotateOf matches an I32X4 rotate x<<k | x>>(32-k), k a constant 1..31,
// the Or the only user of both shifts: it returns k (-1 for none);
// rotated is x.
fn rotateOf(view isel.FB fb, view ir.Func f, int v) : int {
    if f.vOp[v] != ir.OP_OR || f.vType[v] != ir.I32X4 { return -1; }
    var l = f.vArgs[v][0];
    var h = f.vArgs[v][1];
    if f.vOp[l] == ir.OP_SHL {
        let x = l;
        l = h;
        h = x;
    }
    // h the left shift, l the right
    if f.vOp[h] != ir.OP_SHL || f.vOp[l] != ir.OP_LSHR || f.vArgs[h][0] != f.vArgs[l][0] || h == l { return -1; }
    if fb.nuses[h] != 1 || fb.nuses[l] != 1 || fb.absorb[h] || fb.absorb[l] { return -1; }
    let kh = f.vArgs[h][1];
    let kl = f.vArgs[l][1];
    if f.vOp[kh] != ir.OP_CONST || f.vOp[kl] != ir.OP_CONST { return -1; }
    let a = f.constInt(kh) & 31;
    let b = f.constInt(kl) & 31;
    if a == 0 || a + b != 32 { return -1; }
    a
}

fn rotated(view ir.Func f, int v) : int {
    let a = f.vArgs[v][0];
    f.vArgs[a][0]
}

fn rotLeftCount(view ir.Func f, int v) : int {
    var h = f.vArgs[v][0];
    if f.vOp[h] != ir.OP_SHL { h = f.vArgs[v][1]; }
    f.constInt(f.vArgs[h][1]) & 31
}

// sxtlOf matches an I32X4 arithmetic shift right by 16 of zipLo16(a, a)
// or zipHi16(a, a) (each 16-bit lane twice), the shift its only user:
// the 16-bit lanes sign-extended, sxtl or sxtl2 of a. It returns a (-1
// for none).
fn sxtlOf(view isel.FB fb, view ir.Func f, int v) : int {
    if f.vOp[v] != ir.OP_ASHR || f.vType[v] != ir.I32X4 { return -1; }
    let z = f.vArgs[v][0];
    let n = f.vArgs[v][1];
    if f.vOp[n] != ir.OP_CONST || f.constInt(n) & 31 != 16 { return -1; }
    if f.vOp[z] != ir.OP_VOP || (f.vAuxInt[z] != ir.VOP_ZIPLO16 && f.vAuxInt[z] != ir.VOP_ZIPHI16) { return -1; }
    if !sameVec(f, f.vArgs[z][0], f.vArgs[z][1]) || fb.nuses[z] != 1 || f.vBlock[z] != f.vBlock[v] || fb.absorb[z] { return -1; }
    f.vArgs[z][0]
}

// sameVec reports whether vectors a and b are the same: one value, or
// VBuilds of the same lanes.
fn sameVec(view ir.Func f, int a, int b) : bool {
    if a == b { return true; }
    if f.vOp[a] != ir.OP_VBUILD || f.vOp[b] != ir.OP_VBUILD || f.vType[a] != f.vType[b] { return false; }
    for i, x in f.vArgs[a] {
        if f.vArgs[b][i] != x { return false; }
    }
    true
}

// isZero reports whether vector v is all zeros (a VBuild or VSplat of
// zero constants).
fn isZero(view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    if op != ir.OP_VBUILD && op != ir.OP_VSPLAT { return false; }
    for a in f.vArgs[v] {
        if f.vOp[a] != ir.OP_CONST || eval.constBits(f, a) != 0 { return false; }
    }
    true
}

// ---------------------------------------------------------------------------
// Values

// a64Vec selects vector value v (handles).
fn a64Vec(ref isel.FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let t = f.vType[v];
    if op == ir.OP_LOAD {
        let d = isel.def(ref fb, f, v);
        let m = ai.a64Addr(ref fb, f, f.vArgs[v][0]);
        emit2(ref fb, am.MA_LOAD, ir.size(t), r(d), m);
    } else if op == ir.OP_STORE {
        let m = ai.a64Addr(ref fb, f, f.vArgs[v][0]);
        let x = f.vArgs[v][1];
        if to64Absorbed(fb, f, x) {
            // a to64's store (isel.to64Store): the vector's low 8 bytes
            let s = isel.reg(ref fb, f, f.vArgs[x][0]);
            emit2(ref fb, am.MA_STORE, 8, m, r(s));
            return;
        }
        let s = isel.reg(ref fb, f, x);
        emit2(ref fb, am.MA_STORE, ir.size(f.vType[x]), m, r(s));
    } else if op == ir.OP_COPY {
        let d = isel.def(ref fb, f, v);
        let s = isel.reg(ref fb, f, f.vArgs[v][0]);
        isel.copy(ref fb, d, s);
    } else if op == ir.OP_SELECT {
        let a = isel.reg(ref fb, f, f.vArgs[v][1]);
        let b = isel.reg(ref fb, f, f.vArgs[v][2]);
        let ce = ai.a64CondOf(ref fb, f, f.vArgs[v][0]);
        // all ones where the condition holds, in every lane: d ? a : b
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        var ins = am.mi(am.MA_CSET, 1, 8, r(g), none(), none(), none());
        ins.cc = ce.c1;
        isel.emit(ref fb, ins);
        let d = isel.def(ref fb, f, v);
        vi(ref fb, neon.V_DUPG, neon.ARR_2D, d, g, -1, 0);
        v3(ref fb, neon.V_BSL, neon.ARR_16B, d, a, b);
    } else if op >= ir.OP_FADD && op <= ir.OP_FMAX {
        floatOp(ref fb, f, v);
    } else if op == ir.OP_VBUILD || op == ir.OP_VSPLAT {
        build(ref fb, f, v);
    } else if op == ir.OP_VEXTRACT {
        let x = f.vArgs[v][0];
        let k = f.vAuxInt[v];
        let et = ir.elemType(f.vType[x]);
        let s = isel.reg(ref fb, f, x);
        let d = isel.def(ref fb, f, v);
        if et == ir.I32 {
            vi(ref fb, neon.V_UMOV, neon.ARR_4S, d, s, -1, k);
        } else if k == 0 {
            isel.copy(ref fb, d, s);
        } else {
            vi(ref fb, neon.V_DUPS, if et == ir.F64 { neon.ARR_2D } else { neon.ARR_4S }, d, s, -1, k);
        }
    } else if op == ir.OP_VSHUFFLE {
        let m = f.vAuxInt[v];
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        let d = isel.def(ref fb, f, v);
        let o = if m == ir.SHUF_ZIPLO || m == ir.SHUF_LO64 { neon.V_ZIP1 } else { neon.V_ZIP2 };
        v3(ref fb, o, if m == ir.SHUF_ZIPLO || m == ir.SHUF_ZIPHI { neon.ARR_4S } else { neon.ARR_2D }, d, a, b);
    } else if op == ir.OP_VOP {
        vop(ref fb, f, v);
    } else if op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_ASHR) {
        intOp(ref fb, f, v);
    } else {
        panic("backend: {f.name}: v{v}: NEON {ir.opName(op)} of {ir.typeName(t)}");
    }
}

fn emit2(ref isel.FB fb, int op, int sz, view mir.Opnd a, view mir.Opnd b) { isel.emit(ref fb, am.mi(op, 0, sz, a, b, none(), none())); }

fn floatOp(ref isel.FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let arr = arrOf(f.vType[v]);
    let a = isel.reg(ref fb, f, f.vArgs[v][0]);
    if op == ir.OP_FNEG || op == ir.OP_FABS || op == ir.OP_FSQRT {
        let d = isel.def(ref fb, f, v);
        let o = if op == ir.OP_FNEG { neon.V_FNEG } else if op == ir.OP_FABS { neon.V_FABS } else { neon.V_FSQRT };
        vi(ref fb, o, arr, d, a, -1, 0);
        return;
    }
    let b = isel.reg(ref fb, f, f.vArgs[v][1]);
    let d = isel.def(ref fb, f, v);
    var o = neon.V_FADD;
    if op == ir.OP_FSUB {
        o = neon.V_FSUB;
    } else if op == ir.OP_FMUL {
        o = neon.V_FMUL;
    } else if op == ir.OP_FDIV {
        o = neon.V_FDIV;
    } else if op == ir.OP_FMIN {
        o = neon.V_FMINNM;
    } else if op == ir.OP_FMAX {
        o = neon.V_FMAXNM;
    }
    v3(ref fb, o, arr, d, a, b);
}

// lanesOf is the 128 bits of the constant lanes of VBuild or VSplat v
// in lo and hi; it returns false if a lane isn't a constant.
fn lanesOf(view ir.Func f, int v, ref int lo, ref int hi) : bool {
    let t = f.vType[v];
    lo = 0;
    hi = 0;
    var k = 0;
    while k < ir.lanes(t) {
        let a = f.vArgs[v][if f.vOp[v] == ir.OP_VSPLAT { 0 } else { k }];
        if f.vOp[a] != ir.OP_CONST { return false; }
        eval.setLane(t, ref lo, ref hi, k, eval.constBits(f, a));
        k += 1;
    }
    true
}

// byteSplat is the byte every byte of lo:hi is, or -1.
fn byteSplat(int lo, int hi) : int {
    let x = lo & 255;
    if lo != x * 72340172838076673 || hi != lo { return -1; }
    x
}

// build emits VBuild and VSplat: movi or a pool load for constants, else
// dup of the first lane and ins of the others.
fn build(ref isel.FB fb, view ir.Func f, int v) {
    let t = f.vType[v];
    let et = ir.elemType(t);
    let op = f.vOp[v];
    var lo = 0;
    var hi = 0;
    if lanesOf(f, v, ref lo, ref hi) {
        let d = isel.def(ref fb, f, v);
        if lo == 0 && hi == 0 {
            zeroInto(ref fb, d);
            return;
        }
        // an F32X2's high half is unspecified: any splat of its low one
        let bs = byteSplat(lo, if t == ir.F32X2 { lo } else { hi });
        if bs >= 0 {
            vi(ref fb, neon.V_MOVI, neon.ARR_16B, d, -1, -1, bs);
            return;
        }
        emit2(ref fb, am.MA_LOAD, 16, r(d), mir.symOp(backend.POOL_SYM, ref fb.pool.add128(lo, hi)));
        return;
    }
    let n = if op == ir.OP_VSPLAT { 1 } else { ir.lanes(t) };
    let a0 = f.vArgs[v][0];
    let arr = arrOf(t);
    if et == ir.I32 {
        let g = gprOf(ref fb, f, a0);
        let d = isel.def(ref fb, f, v);
        vi(ref fb, neon.V_DUPG, arr, d, g, -1, 0);
        var k = 1;
        while k < n {
            let a = f.vArgs[v][k];
            if a != a0 { vi(ref fb, neon.V_INSG, neon.ARR_4S, d, gprOf(ref fb, f, a), -1, k); }
            k += 1;
        }
        return;
    }
    let s = isel.reg(ref fb, f, a0);
    let d = isel.def(ref fb, f, v);
    vi(ref fb, neon.V_DUPE, arr, d, s, -1, 0);
    let ia = if et == ir.F64 { neon.ARR_2D } else { neon.ARR_4S };
    var k = 1;
    while k < n {
        let a = f.vArgs[v][k];
        if a != a0 { vi(ref fb, neon.V_INSE, ia, d, isel.reg(ref fb, f, a), -1, k); }
        k += 1;
    }
}

// gprOf is a general register holding i32 x: the zero register for 0.
fn gprOf(ref isel.FB fb, view ir.Func f, int x) : int {
    if f.vOp[x] == ir.OP_CONST && f.constInt(x) == 0 { return am.A64_ZR; }
    isel.reg(ref fb, f, x)
}

// shiftBy emits d = a shifted by scalar amount amt (mod the lane's bits
// w): shl, ushr or sshr by a constant, else ushl or sshl by the count
// dup'ed to every lane (negated for a right shift).
fn shiftBy(ref isel.FB fb, view ir.Func f, int d, int a, int amt, int kind, int arr) {
    let w = neon.arrBits(arr);
    if f.vOp[amt] == ir.OP_CONST {
        let n = f.constInt(amt) & (w - 1);
        if n == 0 {
            isel.copy(ref fb, d, a);
            return;
        }
        let o = if kind == ir.OP_SHL { neon.V_SHL } else if kind == ir.OP_LSHR { neon.V_USHR } else { neon.V_SSHR };
        vi(ref fb, o, arr, d, a, -1, n);
        return;
    }
    let g = isel.reg(ref fb, f, amt);
    let m = ref fb.mf.newVreg(mir.CLS_GPR);
    ai.aluImm(ref fb, am.A64_AND, 4, m, g, w - 1);
    var c = m;
    if kind != ir.OP_SHL {
        c = ref fb.mf.newVreg(mir.CLS_GPR);
        ai.ins2(ref fb, am.MA_UNARY, am.A64_NEG, 4, r(c), r(m));
    }
    let cv = wide(ref fb);
    vi(ref fb, neon.V_DUPG, arr, cv, c, -1, 0);
    v3(ref fb, if kind == ir.OP_ASHR { neon.V_SSHL } else { neon.V_USHL }, arr, d, a, cv);
}

// intOp emits the lane-wise ops of I32X4s.
fn intOp(ref isel.FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    if op == ir.OP_OR && rotateOfAbsorbed(fb, f, v) {
        // a rotate left by k: rev32 of the 16-bit halves for 16, else shl
        // by k and sri (insert of the right shift) by 32-k
        let k = rotLeftCount(f, v);
        let x = isel.reg(ref fb, f, rotated(f, v));
        let d = isel.def(ref fb, f, v);
        if k == 16 {
            vi(ref fb, neon.V_REV32, neon.ARR_8H, d, x, -1, 0);
            return;
        }
        vi(ref fb, neon.V_SHL, neon.ARR_4S, d, x, -1, k);
        vi(ref fb, neon.V_SRI, neon.ARR_4S, d, x, -1, 32 - k);
        return;
    }
    let z = f.vArgs[v][0];
    if op == ir.OP_ASHR && f.vOp[z] == ir.OP_VOP && (f.vAuxInt[z] == ir.VOP_ZIPLO16 || f.vAuxInt[z] == ir.VOP_ZIPHI16) && fb.absorb[z] {
        // sxtlOf: the zip's 16-bit lanes sign-extended
        let a = isel.reg(ref fb, f, f.vArgs[z][0]);
        let d = isel.def(ref fb, f, v);
        if f.vAuxInt[z] == ir.VOP_ZIPLO16 { vi(ref fb, neon.V_SXTL, neon.ARR_4H, d, a, -1, 0); } else { vi(ref fb, neon.V_SXTL2, neon.ARR_8H, d, a, -1, 0); }
        return;
    }
    let a = isel.reg(ref fb, f, f.vArgs[v][0]);
    if op >= ir.OP_SHL && op <= ir.OP_ASHR {
        let d = isel.def(ref fb, f, v);
        shiftBy(ref fb, f, d, a, f.vArgs[v][1], op, neon.ARR_4S);
        return;
    }
    let b = isel.reg(ref fb, f, f.vArgs[v][1]);
    let d = isel.def(ref fb, f, v);
    if op == ir.OP_ADD {
        v3(ref fb, neon.V_ADD, neon.ARR_4S, d, a, b);
    } else if op == ir.OP_SUB {
        v3(ref fb, neon.V_SUB, neon.ARR_4S, d, a, b);
    } else if op == ir.OP_AND {
        v3(ref fb, neon.V_AND, neon.ARR_16B, d, a, b);
    } else if op == ir.OP_OR {
        v3(ref fb, neon.V_ORR, neon.ARR_16B, d, a, b);
    } else {
        v3(ref fb, neon.V_EOR, neon.ARR_16B, d, a, b);
    }
}

// rotateOfAbsorbed reports whether Or v is a rotate whose shifts
// a64VecAnalyze absorbed.
fn rotateOfAbsorbed(view isel.FB fb, view ir.Func f, int v) : bool {
    let a = f.vArgs[v][0];
    let b = f.vArgs[v][1];
    let sa = f.vOp[a] == ir.OP_SHL || f.vOp[a] == ir.OP_LSHR;
    let sb = f.vOp[b] == ir.OP_SHL || f.vOp[b] == ir.OP_LSHR;
    sa && sb && fb.absorb[a] && fb.absorb[b] && f.vArgs[a][0] == f.vArgs[b][0]
}

// vopOne is the one NEON instruction (op * 8 + arrangement) that is VOp
// kind k, or -1.
fn vopOne(int k) : int {
    let ks = [ir.VOP_ADD8, ir.VOP_ADD16, ir.VOP_SUB8, ir.VOP_SUB16, ir.VOP_ADDSATU8, ir.VOP_SUBSATU8, ir.VOP_ADDSATS16, ir.VOP_SUBSATS16, ir.VOP_MUL16, ir.VOP_MUL32,
        ir.VOP_MINU8, ir.VOP_MAXU8, ir.VOP_MINS16, ir.VOP_MAXS16, ir.VOP_MINS32, ir.VOP_MAXS32, ir.VOP_MINU32, ir.VOP_MAXU32, ir.VOP_EQ8, ir.VOP_EQ16, ir.VOP_EQ32,
        ir.VOP_GTU8, ir.VOP_GTS16, ir.VOP_GTS32, ir.VOP_GTU32, ir.VOP_ZIPLO8, ir.VOP_ZIPHI8, ir.VOP_ZIPLO16, ir.VOP_ZIPHI16, ir.VOP_HADD16, ir.VOP_HADD32, ir.VOP_ADD64, ir.VOP_SUB64];
    let ops = [neon.V_ADD, neon.V_ADD, neon.V_SUB, neon.V_SUB, neon.V_UQADD, neon.V_UQSUB, neon.V_SQADD, neon.V_SQSUB, neon.V_MUL, neon.V_MUL,
        neon.V_UMIN, neon.V_UMAX, neon.V_SMIN, neon.V_SMAX, neon.V_SMIN, neon.V_SMAX, neon.V_UMIN, neon.V_UMAX, neon.V_CMEQ, neon.V_CMEQ, neon.V_CMEQ,
        neon.V_CMHI, neon.V_CMGT, neon.V_CMGT, neon.V_CMHI, neon.V_ZIP1, neon.V_ZIP2, neon.V_ZIP1, neon.V_ZIP2, neon.V_ADDP, neon.V_ADDP, neon.V_ADD, neon.V_SUB];
    let b = neon.ARR_16B;
    let h = neon.ARR_8H;
    let s = neon.ARR_4S;
    let arrs = [b, h, b, h, b, b, h, h, h, s,
        b, b, h, h, s, s, s, s, b, h, s,
        b, h, s, s, b, b, h, h, h, s, neon.ARR_2D, neon.ARR_2D];
    for i, x in ks {
        if x == k { return ops[i] * 8 + arrs[i]; }
    }
    -1
}

// vop emits a VOp of I32X4s (and from64, to64).
fn vop(ref isel.FB fb, view ir.Func f, int v) {
    let k = f.vAuxInt[v];
    let x = f.vArgs[v][0];
    if k == ir.VOP_FROM64 {
        // ldr d of the i64's load, or fmov d, x: the high 8 bytes cleared
        let d = isel.def(ref fb, f, v);
        if isel.isFoldedLoad(fb, f, x) {
            let m = ai.a64Addr(ref fb, f, f.vArgs[x][0]);
            emit2(ref fb, am.MA_LOAD, 8, r(d), m);
            return;
        }
        let g = isel.reg(ref fb, f, x);
        emit2(ref fb, am.MA_FMOV, 8, r(d), r(g));
        return;
    }
    let a = isel.reg(ref fb, f, x);
    if k == ir.VOP_TO64 {
        let d = isel.def(ref fb, f, v);
        emit2(ref fb, am.MA_FMOV, 8, r(d), r(a));
        return;
    }
    if ir.vopShift(k) {
        let d = isel.def(ref fb, f, v);
        let kind = if k == ir.VOP_SHL16 || k == ir.VOP_SHL64 { ir.OP_SHL } else if k == ir.VOP_SHR16 || k == ir.VOP_SHR64 { ir.OP_LSHR } else { ir.OP_ASHR };
        shiftBy(ref fb, f, d, a, f.vArgs[v][1], kind, if k == ir.VOP_SHL64 || k == ir.VOP_SHR64 { neon.ARR_2D } else { neon.ARR_8H });
        return;
    }
    if ir.vopByteShift(k) {
        // ext of the pair (a, 0) from byte n, or (0, a) from 16 - n
        let n = ir.vopByteCount(f, v);
        let d = isel.def(ref fb, f, v);
        if n == 0 {
            isel.copy(ref fb, d, a);
            return;
        }
        if n >= 16 {
            zeroInto(ref fb, d);
            return;
        }
        let z = wide(ref fb);
        zeroInto(ref fb, z);
        if k == ir.VOP_SHRBYTES { vi(ref fb, neon.V_EXT, neon.ARR_16B, d, a, z, n); } else { vi(ref fb, neon.V_EXT, neon.ARR_16B, d, z, a, 16 - n); }
        return;
    }
    if k == ir.VOP_ALIGNR {
        // ext of the pair (b, a) from byte n
        let n = ir.vopByteCount(f, v);
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        let d = isel.def(ref fb, f, v);
        if n == 0 {
            isel.copy(ref fb, d, b);
        } else if n >= 16 {
            isel.copy(ref fb, d, a);
        } else {
            vi(ref fb, neon.V_EXT, neon.ARR_16B, d, b, a, n);
        }
        return;
    }
    if k == ir.VOP_CLMULLO || k == ir.VOP_CLMULHI {
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        let d = isel.def(ref fb, f, v);
        vi(ref fb, if k == ir.VOP_CLMULHI { neon.V_PMULL2 } else { neon.V_PMULL }, neon.ARR_2D, d, a, b, 0);
        return;
    }
    if k == ir.VOP_AESE || k == ir.VOP_AESMC {
        // aese: d = a, then d ^= b and SubBytes, ShiftRows; aesmc d, a
        let d = isel.def(ref fb, f, v);
        if k == ir.VOP_AESMC {
            vi(ref fb, neon.V_AESMC, neon.ARR_16B, d, a, -1, 0);
            return;
        }
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        isel.copy(ref fb, d, a);
        vi(ref fb, neon.V_AESE, neon.ARR_16B, d, b, -1, 0);
        return;
    }
    if ir.vopSha(k) {
        // sha256h, sha256h2, sha256su0, sha256su1: d = a, then d op= b (, c)
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        let c = if ir.vopArgs(k) == 3 { isel.reg(ref fb, f, f.vArgs[v][2]) } else { -1 };
        let d = isel.def(ref fb, f, v);
        isel.copy(ref fb, d, a);
        let op = if k == ir.VOP_SHA256H { neon.V_SHA256H } else if k == ir.VOP_SHA256H2 { neon.V_SHA256H2 } else if k == ir.VOP_SHA256SU0 { neon.V_SHA256SU0 } else { neon.V_SHA256SU1 };
        vi(ref fb, op, neon.ARR_4S, d, b, c, 0);
        return;
    }
    if k == ir.VOP_ABS16 || k == ir.VOP_ABS32 {
        let d = isel.def(ref fb, f, v);
        vi(ref fb, neon.V_ABS, if k == ir.VOP_ABS16 { neon.ARR_8H } else { neon.ARR_4S }, d, a, -1, 0);
        return;
    }
    let y = f.vArgs[v][1];
    if (k >= ir.VOP_ZIPLO8 && k <= ir.VOP_ZIPHI16) && isZero(f, y) {
        // interleaved with zeros: the low or high lanes zero-extended
        let d = isel.def(ref fb, f, v);
        let w8 = k == ir.VOP_ZIPLO8 || k == ir.VOP_ZIPHI8;
        let lo = k == ir.VOP_ZIPLO8 || k == ir.VOP_ZIPLO16;
        let arr = if w8 { if lo { neon.ARR_8B } else { neon.ARR_16B } } else if lo { neon.ARR_4H } else { neon.ARR_8H };
        vi(ref fb, if lo { neon.V_UXTL } else { neon.V_UXTL2 }, arr, d, a, -1, 0);
        return;
    }
    let b = isel.reg(ref fb, f, y);
    let one = vopOne(k);
    if one >= 0 {
        let d = isel.def(ref fb, f, v);
        v3(ref fb, one / 8, one % 8, d, a, b);
        return;
    }
    if k == ir.VOP_MULU32 {
        // each 64-bit lane's low 32 bits narrowed (xtn), then multiplied
        // out to 64 bits (umull)
        let na = wide(ref fb);
        vi(ref fb, neon.V_XTN, neon.ARR_2S, na, a, -1, 0);
        let nb = wide(ref fb);
        vi(ref fb, neon.V_XTN, neon.ARR_2S, nb, b, -1, 0);
        let d = isel.def(ref fb, f, v);
        v3(ref fb, neon.V_UMULL, neon.ARR_2S, d, na, nb);
        return;
    }
    if k == ir.VOP_MULHIS16 || k == ir.VOP_MADD16 {
        // the 32-bit products of the low and the high four lanes; their
        // high halves (uzp2), or the sums of adjacent pairs (addp)
        let p0 = wide(ref fb);
        let p1 = wide(ref fb);
        v3(ref fb, neon.V_SMULL, neon.ARR_4H, p0, a, b);
        v3(ref fb, neon.V_SMULL2, neon.ARR_8H, p1, a, b);
        let d = isel.def(ref fb, f, v);
        if k == ir.VOP_MULHIS16 { v3(ref fb, neon.V_UZP2, neon.ARR_8H, d, p0, p1); } else { v3(ref fb, neon.V_ADDP, neon.ARR_4S, d, p0, p1); }
        return;
    }
    if k == ir.VOP_SADU8 {
        // |a - b| per byte, summed pairwise to 16, 32 and 64 bits
        let t0 = wide(ref fb);
        v3(ref fb, neon.V_UABD, neon.ARR_16B, t0, a, b);
        let t1 = wide(ref fb);
        vi(ref fb, neon.V_UADDLP, neon.ARR_16B, t1, t0, -1, 0);
        let t2 = wide(ref fb);
        vi(ref fb, neon.V_UADDLP, neon.ARR_8H, t2, t1, -1, 0);
        let d = isel.def(ref fb, f, v);
        vi(ref fb, neon.V_UADDLP, neon.ARR_4S, d, t2, -1, 0);
        return;
    }
    if k == ir.VOP_PACKS32 || k == ir.VOP_PACKU16 {
        // a's lanes narrowed into the low half, b's into the high
        let d = isel.def(ref fb, f, v);
        if k == ir.VOP_PACKS32 {
            vi(ref fb, neon.V_SQXTN, neon.ARR_4H, d, a, -1, 0);
            vi(ref fb, neon.V_SQXTN2, neon.ARR_8H, d, b, -1, 0);
        } else {
            vi(ref fb, neon.V_SQXTUN, neon.ARR_8B, d, a, -1, 0);
            vi(ref fb, neon.V_SQXTUN2, neon.ARR_16B, d, b, -1, 0);
        }
        return;
    }
    if k == ir.VOP_SHUF8 {
        // tbl gives 0 for an index past 15; pshufb takes idx & 15 unless
        // bit 7 is set: idx & 0x8f keeps both
        let m = wide(ref fb);
        vi(ref fb, neon.V_MOVI, neon.ARR_16B, m, -1, -1, 0x8f);
        let ix = wide(ref fb);
        v3(ref fb, neon.V_AND, neon.ARR_16B, ix, b, m);
        let d = isel.def(ref fb, f, v);
        v3(ref fb, neon.V_TBL, neon.ARR_16B, d, a, ix);
        return;
    }
    if k == ir.VOP_SIGNS16 || k == ir.VOP_SIGNS32 {
        // (a ^ m) - m negates where m (b < 0) is all ones; bic clears
        // where b is 0
        let arr = if k == ir.VOP_SIGNS16 { neon.ARR_8H } else { neon.ARR_4S };
        let neg = wide(ref fb);
        vi(ref fb, neon.V_CMLT0, arr, neg, b, -1, 0);
        let zero = wide(ref fb);
        vi(ref fb, neon.V_CMEQ0, arr, zero, b, -1, 0);
        let t0 = wide(ref fb);
        v3(ref fb, neon.V_EOR, neon.ARR_16B, t0, a, neg);
        let t1 = wide(ref fb);
        v3(ref fb, neon.V_SUB, arr, t1, t0, neg);
        let d = isel.def(ref fb, f, v);
        v3(ref fb, neon.V_BIC, neon.ARR_16B, d, t1, zero);
        return;
    }
    panic("backend: {f.name}: v{v}: NEON VOp {ir.vopName(k)}");
}
