// arm64_isel: instruction selection for AArch64 (a port of
// compiler/backend/arm64_isel.go). It shares the x86 selector's skeleton
// (isel.bi: block order, use counts, compare deferral into branches and
// selects, phi elimination), which calls in here when fb.arm64 is set,
// and replaces the parts that produce instructions. The sub-word
// convention is the same: an I8/I16/I32 value in a register occupies the
// low bits and the bits above are unspecified; operations that depend on
// them extend first. I1 holds 0 or 1.
//
// Constant offsets fold into loads and stores ([base, #imm], symbol
// low-12 offsets, stack slots) and a scaled index folds into
// register-offset addressing. Calls, parameters and returns are in
// arm64_call.bi. What isn't supported yet sets fb.err to an unsupported
// error (see unsupported), so that callers can fall back to the
// interpreter.

import util;
import mir.ir;
import mir.eval;
import mbe.mir;
import mbe.isel;
import mbe.slots;
import mbe.arm64_mir as am;
import mbe.arm64_div;
import mbe.arm64_call;
import mbe.arm64_simd;
import marm64.arm64;
import marm64.insts;

// unsupported records that the AArch64 backend does not compile something
// yet (Go's UnsupportedError); the first such error wins.
fn unsupported(ref isel.FB fb, str what) {
    if fb.err == "" { fb.err = "arm64 backend: {what} is not supported yet"; }
}

// isUnsupported reports whether an error from the AArch64 backend is an
// unsupported error (Go's errors.As(err, *UnsupportedError)).
fn isUnsupported(view str err) : bool { err.startsWith("arm64 backend: ") && err.endsWith(" is not supported yet") }

// a64sz is the register width used for arithmetic on t.
fn a64sz(int t) : int { if ir.size(t) == 8 { 8 } else { 4 } }

fn emit(ref isel.FB fb, view mir.Inst ins) { isel.emit(ref fb, ins); }

fn none() : mir.Opnd { mir.noOp() }
fn r(int x) : mir.Opnd { mir.regOp(x) }
fn imm(int x) : mir.Opnd { mir.immOp(x) }

// ins2 / ins3 emit an AArch64 form with operands a, b (and c).
fn ins2(ref isel.FB fb, int op, int sub, int sz, view mir.Opnd a, view mir.Opnd b) { emit(ref fb, am.mi(op, sub, sz, a, b, none(), none())); }
fn ins3(ref isel.FB fb, int op, int sub, int sz, view mir.Opnd a, view mir.Opnd b, view mir.Opnd c) { emit(ref fb, am.mi(op, sub, sz, a, b, c, none())); }

fn newGPR(ref isel.FB fb) : int { ref fb.mf.newVreg(mir.CLS_GPR) }

fn aluImm(ref isel.FB fb, int sub, int sz, int d, int a, int x) { ins3(ref fb, am.MA_ALU, sub, sz, r(d), r(a), imm(x)); }

fn aluReg(ref isel.FB fb, int sub, int sz, int d, int a, int b) { ins3(ref fb, am.MA_ALU, sub, sz, r(d), r(a), r(b)); }

// aluRegSh emits d = a op (b shifted by amt).
fn aluRegSh(ref isel.FB fb, int sub, int sz, int d, int a, int b, int s, int amt) {
    emit(ref fb, am.shifted(am.mi(am.MA_ALU, sub, sz, r(d), r(a), r(b), none()), s, amt));
}

fn a64Analyze(ref isel.FB fb, view ir.Func f) {
    // A PtrAdd with a constant offset whose every use is the address of a
    // load or store is folded into those accesses, in any block (LICM moves
    // the address of a field in front of the loop that reads it: a register
    // for each field would soon leave none). One with a register offset is
    // folded in its own block only.
    for b in fb.order {
        for v in f.bValues[b] {
            if f.vOp[v] != ir.OP_PTRADD || fb.nuses[v] == 0 { continue; }
            if isel.inFrame(f, v) || isel.forCalls(fb, f, v) {
                fb.absorb[v] = true;
                continue;
            }
            let cons = isConstOff(f, f.vArgs[v][1]);
            if !cons && !a64IndexOK(fb, f, v) { continue; }
            var ok = true;
            var i = 0;
            while i < fb.usersV[v].len() {
                let u = fb.usersV[v][i];
                let idx = fb.usersX[v][i];
                i += 1;
                if u < 0 || idx != 0 || (!cons && f.vBlock[u] != f.vBlock[v]) {
                    ok = false;
                    break;
                }
                let op = f.vOp[u];
                if op == ir.OP_LOAD {
                } else if op == ir.OP_STORE {
                    if f.vArgs[u][1] == v { ok = false; }
                } else {
                    ok = false;
                }
            }
            fb.absorb[v] = ok;
        }
    }
    // A shift by a constant whose only use is an operand of an add, sub,
    // and, or, xor or pointer add in the same block becomes that
    // instruction's shifted register operand; a multiply whose only use is
    // an add or the subtrahend of a sub becomes a madd or msub.
    for b in fb.order {
        for v in f.bValues[b] {
            if a64ShiftFoldable(fb, f, v) || a64MulFoldable(fb, f, v) { fb.absorb[v] = true; }
        }
    }
    // values the NEON selection emits with their user
    arm64_simd.a64VecAnalyze(ref fb, f);
}

fn a64MulFoldable(view isel.FB fb, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_MUL || f.vType[v] == ir.I1 || ir.isVec(f.vType[v]) || fb.nuses[v] != 1 || fb.usersV[v].len() != 1 { return false; }
    for a in f.vArgs[v] {
        if isConstOff(f, a) {
            let c = f.constInt(a);
            if c > 0 && (c & (c - 1)) == 0 { return false; } // a shift
        }
    }
    let u = fb.usersV[v][0];
    if u < 0 || f.vBlock[u] != f.vBlock[v] { return false; }
    f.vOp[u] == ir.OP_ADD || (f.vOp[u] == ir.OP_SUB && fb.usersX[v][0] == 1)
}

// a64IsMulOperand reports whether v is a multiply folded into its user.
fn a64IsMulOperand(view isel.FB fb, view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_MUL && fb.absorb[v] }

fn a64ShiftFoldable(view isel.FB fb, view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    // a vector's shifts are NEON's (arm64_simd.bi)
    if ir.isVec(f.vType[v]) { return false; }
    if op == ir.OP_SHL {
    } else if op == ir.OP_LSHR || op == ir.OP_ASHR {
        if ir.size(f.vType[v]) < 4 { return false; } // the bits above an 8- or 16-bit value are unspecified
    } else {
        return false;
    }
    if !isConstOff(f, f.vArgs[v][1]) || fb.nuses[v] != 1 || fb.usersV[v].len() != 1 { return false; }
    let u = fb.usersV[v][0];
    if u < 0 || f.vBlock[u] != f.vBlock[v] { return false; }
    let uop = f.vOp[u];
    if uop == ir.OP_ADD || uop == ir.OP_AND || uop == ir.OP_OR || uop == ir.OP_XOR { return true; }
    if uop == ir.OP_SUB { return fb.usersX[v][0] == 1; }
    if uop == ir.OP_PTRADD { return fb.usersX[v][0] == 1 && ir.size(f.vType[v]) == 8; }
    false
}

// a64IsShiftOperand reports whether v is a shift folded into its user.
fn a64IsShiftOperand(view isel.FB fb, view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    fb.absorb[v] && (op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR)
}

fn shiftKindOf(int op) : int {
    if op == ir.OP_SHL { return arm64.LSL; }
    if op == ir.OP_LSHR { return arm64.LSR; }
    arm64.ASR
}

// a64ShiftedALU emits d = a op (shift of s's operand), s a folded shift.
fn a64ShiftedALU(ref isel.FB fb, view ir.Func f, int op, int sz, int d, int a, int s) {
    let c = constOff(f, f.vArgs[s][1]);
    let n = eval.urem(c, ir.bits(f.vType[s]));
    let kind = shiftKindOf(f.vOp[s]);
    let x = isel.reg(ref fb, f, f.vArgs[s][0]);
    aluRegSh(ref fb, op, sz, d, a, x, kind, n);
}

// isConstOff reports whether v is an integer constant; constOff is its
// value (Go's a64ConstOff).
fn isConstOff(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && !ir.isFloat(f.vType[v]) }
fn constOff(view ir.Func f, int v) : int { f.constInt(v) }

// a64IndexOK reports whether PtrAdd p's offset is a register, possibly
// shifted, that register-offset addressing can take for every load/store
// using p.
fn a64IndexOK(view isel.FB fb, view ir.Func f, int p) : bool {
    let off = f.vArgs[p][1];
    var shift = 0;
    if f.vOp[off] == ir.OP_SHL && isConstOff(f, f.vArgs[off][1]) { shift = constOff(f, f.vArgs[off][1]); }
    for u in fb.usersV[p] {
        if u < 0 { return false; }
        var t = 0;
        if f.vOp[u] == ir.OP_LOAD {
            t = f.vType[u];
        } else if f.vOp[u] == ir.OP_STORE {
            t = f.vType[f.vArgs[u][1]];
        } else {
            return false;
        }
        if shift != 0 && eval.shl(1, shift) != ir.size(t) { return false; }
    }
    ir.size(f.vType[off]) == 8
}

fn a64Reg(ref isel.FB fb, view ir.Func f, int v) : int {
    let op = f.vOp[v];
    if op == ir.OP_CONST || op == ir.OP_UNDEF {
        let x = isel.newReg(ref fb, f.vType[v]);
        a64ConstInto(ref fb, f, x, v);
        return x;
    }
    if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        if !fb.absorb[v] { return isel.def(ref fb, f, v); }
        let x = isel.newReg(ref fb, ir.PTR);
        a64AddrOfSym(ref fb, f, x, v);
        return x;
    }
    if op == ir.OP_ALLOCA {
        let x = isel.newReg(ref fb, ir.PTR);
        ins2(ref fb, am.MA_ADDR, 0, 8, r(x), mir.slotOp(fb.allocas[v], fb.plan.offset(v)));
        return x;
    }
    if fb.absorb[v] {
        if op == ir.OP_PTRADD {
            let x = isel.newReg(ref fb, ir.PTR);
            let m = a64Addr(ref fb, f, v);
            a64Lea(ref fb, x, m);
            return x;
        }
        if op == ir.OP_ICMP || op == ir.OP_FCMP {
            let x = isel.newReg(ref fb, ir.I1);
            let ce = a64CondOf(ref fb, f, v);
            var ins = am.mi(am.MA_CSET, 0, 4, r(x), none(), none(), none());
            ins.cc = ce.c1;
            emit(ref fb, ins);
            return x;
        }
        if op == ir.OP_PARAM {
            let x = fb.vregOf[v];
            if x != mir.NOREG { return x; }
            panic("backend: param v{v} has no register");
        }
        if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR || op == ir.OP_MUL {
            // a folded shift or multiply its user needs in a register after all
            let x = isel.newReg(ref fb, f.vType[v]);
            a64Arith(ref fb, f, v, x);
            return x;
        }
    }
    isel.def(ref fb, f, v)
}

fn tz8(int x) : int { eval.tz64(x) }

// a64Lea computes the address of a memory operand into d.
fn a64Lea(ref isel.FB fb, int d, view mir.Opnd m) {
    if m.index != mir.NOREG {
        var base = m;
        base.index = mir.NOREG;
        base.scale = 1;
        var b = base.base;
        if b == mir.NOREG || base.disp != 0 || base.frame != mir.F_NONE || base.sym != "" {
            b = newGPR(ref fb);
            ins2(ref fb, am.MA_ADDR, 0, 8, r(b), base);
        }
        if m.scale > 1 {
            aluRegSh(ref fb, am.A64_ADD, 8, d, b, m.index, arm64.LSL, tz8(m.scale));
        } else {
            aluReg(ref fb, am.A64_ADD, 8, d, b, m.index);
        }
        return;
    }
    ins2(ref fb, am.MA_ADDR, 0, 8, r(d), m);
}

fn a64MovImm(ref isel.FB fb, int d, int t, int x0) {
    let sz = a64sz(t);
    var x = x0;
    if sz == 4 { x = x & 0xffffffff; }
    var ins = am.mi(am.MA_MOVIMM, 0, sz, r(d), none(), none(), none());
    ins.imm = x;
    emit(ref fb, ins);
}

fn a64ConstInto(ref isel.FB fb, view ir.Func f, int d, int v) {
    let t = f.vType[v];
    if f.vOp[v] == ir.OP_UNDEF {
        if ir.isVec(t) {
            arm64_simd.zeroInto(ref fb, d);
        } else if ir.isFloat(t) {
            ins2(ref fb, am.MA_FMOV, 0, 8, r(d), r(am.A64_ZR));
        } else {
            a64MovImm(ref fb, d, t, 0);
        }
        return;
    }
    if ir.isFloat(t) {
        let bitsv = eval.constBits(f, v);
        let sz = ir.size(t);
        if bitsv == 0 {
            ins2(ref fb, am.MA_FMOV, 0, sz, r(d), r(am.A64_ZR));
            return;
        }
        let i8 = insts.fpImm8(core.bitcast<int>(f.constFloat(v)));
        if i8 >= 0 {
            var ins = am.mi(am.MA_FCONST, 0, sz, r(d), none(), none(), none());
            ins.imm = i8;
            emit(ref fb, ins);
            return;
        }
        let m = isel.floatConstMem(ref fb, f, v);
        ins2(ref fb, am.MA_LOAD, 0, sz, r(d), m);
        return;
    }
    a64MovImm(ref fb, d, t, f.constInt(v));
}

fn a64AddrOfSym(ref isel.FB fb, view ir.Func f, int d, int v) {
    let sym = f.vSym[v];
    if fb.funcLabel.get(sym) >= 0 || isel.isInternalGlobal(fb, f, v) {
        ins2(ref fb, am.MA_ADDR, 0, 8, r(d), mir.symOp(sym, 0));
        return;
    }
    ins2(ref fb, am.MA_GOT, 0, 8, r(d), mir.gotOp(sym));
}

// a64Addr returns the memory operand for the address p.
fn a64Addr(ref isel.FB fb, view ir.Func f, int p0) : mir.Opnd {
    var disp = 0;
    var p = p0;
    while f.vOp[p] == ir.OP_PTRADD && fb.absorb[p] {
        if !isConstOff(f, f.vArgs[p][1]) {
            // register offset, possibly shifted
            var off = f.vArgs[p][1];
            var scale = 1;
            if f.vOp[off] == ir.OP_SHL && isConstOff(f, f.vArgs[off][1]) {
                let s = constOff(f, f.vArgs[off][1]);
                if s > 0 && s <= 4 {
                    scale = 1 << s;
                    off = f.vArgs[off][0];
                }
            }
            let base = isel.reg(ref fb, f, f.vArgs[p][0]);
            var m = mir.memBase(base, disp);
            if disp != 0 {
                let t = newGPR(ref fb);
                ins2(ref fb, am.MA_ADDR, 0, 8, r(t), m);
                m = mir.memBase(t, 0);
            }
            m.index = isel.reg(ref fb, f, off);
            m.scale = scale;
            return m;
        }
        disp += constOff(f, f.vArgs[p][1]);
        p = f.vArgs[p][0];
    }
    if f.vOp[p] == ir.OP_ALLOCA { return mir.slotOp(fb.allocas[p], disp + fb.plan.offset(p)); }
    if isel.isInternalGlobal(fb, f, p) { return mir.symOp(f.vSym[p], disp); }
    mir.memBase(isel.reg(ref fb, f, p), disp)
}

// ---------------------------------------------------------------------------
// Compares

fn a64IntCond(int p) : int {
    if p == ir.PRED_EQ { return arm64.EQ; }
    if p == ir.PRED_NE { return arm64.NE; }
    if p == ir.PRED_SLT { return arm64.LT; }
    if p == ir.PRED_SLE { return arm64.LE; }
    if p == ir.PRED_SGT { return arm64.GT; }
    if p == ir.PRED_SGE { return arm64.GE; }
    if p == ir.PRED_ULT { return arm64.LO; }
    if p == ir.PRED_ULE { return arm64.LS; }
    if p == ir.PRED_UGT { return arm64.HI; }
    if p == ir.PRED_UGE { return arm64.HS; }
    panic("backend: bad integer predicate {ir.predName(p)}");
    0
}

// a64FloatCond maps a float predicate to the condition after FCMP.
fn a64FloatCond(int p) : int {
    if p == ir.PRED_FEQ { return arm64.EQ; }
    if p == ir.PRED_FNE { return arm64.NE; }
    if p == ir.PRED_FLT { return arm64.MI; }
    if p == ir.PRED_FLE { return arm64.LS; }
    if p == ir.PRED_FGT { return arm64.GT; }
    if p == ir.PRED_FGE { return arm64.GE; }
    if p == ir.PRED_FUNO { return arm64.VS; }
    if p == ir.PRED_FORD { return arm64.VC; }
    panic("backend: bad float predicate {ir.predName(p)}");
    0
}

fn a64CondOf(ref isel.FB fb, view ir.Func f, int c) : mir.Cond {
    if (f.vOp[c] == ir.OP_ICMP || f.vOp[c] == ir.OP_FCMP) && fb.absorb[c] { return a64EmitCmp(ref fb, f, c); }
    let x = isel.reg(ref fb, f, c);
    ins3(ref fb, am.MA_CMP, am.A64_TST, 4, none(), r(x), imm(1));
    mir.cond1(arm64.NE)
}

// zeroFrom: the bits of the register that holds v are 0 from this one on
// (64: not known). A load of less than 8 bytes clears the bits above them,
// and an instruction with a W destination the upper 32; a parameter, a
// phi or a truncation says nothing.
fn zeroFrom(view ir.Func f, int v) : int {
    let op = f.vOp[v];
    let t = f.vType[v];
    if ir.isFloat(t) || ir.isVec(t) || ir.size(t) > 8 { return 64; }
    if op == ir.OP_LOAD && t != ir.I1 { return ir.size(t) * 8; }
    if op == ir.OP_ZEXT {
        let x = f.vArgs[v][0];
        return if f.vType[x] == ir.I1 { 1 } else { ir.bits(f.vType[x]) };
    }
    if t != ir.I32 { return 64; }
    if op == ir.OP_ADD || op == ir.OP_SUB || op == ir.OP_MUL || op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR || op == ir.OP_SHL || op == ir.OP_LSHR ||
        op == ir.OP_ASHR {
        return 32;
    }
    64
}

// a64Extend returns a register holding v extended to 32 bits (or v itself
// when it is 32 or 64 bits wide).
fn a64Extend(ref isel.FB fb, view ir.Func f, int v, bool signed0) : int {
    let x = isel.reg(ref fb, f, v);
    var n = ir.bits(f.vType[v]);
    var signed = signed0;
    if f.vType[v] == ir.I1 {
        n = 1;
        signed = false;
    }
    if n >= 32 || (!signed && zeroFrom(f, v) <= n) { return x; }
    let t = newGPR(ref fb);
    a64ExtTo(ref fb, t, x, 4, n, signed);
    t
}

// a64ExtTo emits d (size sz) = extension of the low n bits of x.
fn a64ExtTo(ref isel.FB fb, int d, int x, int sz, int n, bool signed) {
    var ins = am.mi(am.MA_EXT, if signed { 1 } else { 0 }, sz, r(d), r(x), none(), none());
    ins.imm = n;
    emit(ref fb, ins);
}

fn a64EmitCmp(ref isel.FB fb, view ir.Func f, int v) : mir.Cond {
    var x = f.vArgs[v][0];
    var y = f.vArgs[v][1];
    var p = f.vAuxInt[v];
    if f.vOp[v] == ir.OP_FCMP {
        let sz = ir.size(f.vType[x]);
        let a = isel.reg(ref fb, f, x);
        if f.vOp[y] == ir.OP_CONST && eval.constBits(f, y) == 0 {
            ins2(ref fb, am.MA_FCMP, 0, sz, none(), r(a));
        } else {
            let b = isel.reg(ref fb, f, y);
            ins3(ref fb, am.MA_FCMP, 0, sz, none(), r(a), r(b));
        }
        return mir.cond1(a64FloatCond(p));
    }
    if f.vOp[x] == ir.OP_CONST && f.vOp[y] != ir.OP_CONST {
        let tmp = x;
        x = y;
        y = tmp;
        p = ir.swapped(p);
    }
    let t = f.vType[x];
    let sz = a64sz(t);
    let signed = p == ir.PRED_SLT || p == ir.PRED_SLE || p == ir.PRED_SGT || p == ir.PRED_SGE;
    let a = a64Extend(ref fb, f, x, signed);
    if isConstOff(f, y) {
        var c = constOff(f, y);
        // the constant as the extended register sees it
        if ir.size(t) < 8 {
            if signed || t == ir.I32 { c = ir.normInt(t, c); } else { c = eval.mask(t, c); }
        }
        if t == ir.I32 && !signed { c = ir.normInt(ir.I32, c); } // compared at 32 bits
        if insts.canAddImm(c) {
            ins3(ref fb, am.MA_CMP, am.A64_CMP, sz, none(), r(a), imm(c));
            return mir.cond1(a64IntCond(p));
        }
        if c != eval.MIN_INT && insts.canAddImm(-c) {
            ins3(ref fb, am.MA_CMP, am.A64_CMN, sz, none(), r(a), imm(-c));
            return mir.cond1(a64IntCond(p));
        }
    }
    let b = a64Extend(ref fb, f, y, signed);
    ins3(ref fb, am.MA_CMP, am.A64_CMP, sz, none(), r(a), r(b));
    mir.cond1(a64IntCond(p))
}

// ---------------------------------------------------------------------------
// Values

fn fp2Of(int op) : int {
    if op == ir.OP_FADD { return insts.FADD; }
    if op == ir.OP_FSUB { return insts.FSUB; }
    if op == ir.OP_FMUL { return insts.FMUL; }
    if op == ir.OP_FDIV { return insts.FDIV; }
    if op == ir.OP_FMIN { return insts.FMINNM; }
    insts.FMAXNM
}

fn fp1Of(int op) : int {
    if op == ir.OP_FNEG { return insts.FNEG; }
    if op == ir.OP_FSQRT { return insts.FSQRT; }
    insts.FABS
}

fn a64Value(ref isel.FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let t = f.vType[v];
    if arm64_simd.handles(fb, f, v) {
        arm64_simd.a64Vec(ref fb, f, v);
    } else if op == ir.OP_COPY {
        let d = isel.def(ref fb, f, v);
        let s = isel.reg(ref fb, f, f.vArgs[v][0]);
        isel.copy(ref fb, d, s);
    } else if (op >= ir.OP_ADD && op <= ir.OP_MUL) || (op >= ir.OP_AND && op <= ir.OP_NOT) {
        let d = isel.def(ref fb, f, v);
        a64Arith(ref fb, f, v, d);
    } else if op >= ir.OP_SDIV && op <= ir.OP_UREM {
        a64Div(ref fb, f, v);
    } else if op == ir.OP_FADD || op == ir.OP_FSUB || op == ir.OP_FMUL || op == ir.OP_FDIV || op == ir.OP_FMIN || op == ir.OP_FMAX {
        let d = isel.def(ref fb, f, v);
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        ins3(ref fb, am.MA_FOP, fp2Of(op), ir.size(t), r(d), r(a), r(b));
    } else if op == ir.OP_FNEG || op == ir.OP_FSQRT || op == ir.OP_FABS {
        let d = isel.def(ref fb, f, v);
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        ins2(ref fb, am.MA_FUN, fp1Of(op), ir.size(t), r(d), r(a));
    } else if op == ir.OP_ICMP || op == ir.OP_FCMP {
        let ce = a64EmitCmp(ref fb, f, v);
        let d = isel.def(ref fb, f, v);
        var ins = am.mi(am.MA_CSET, 0, 4, r(d), none(), none(), none());
        ins.cc = ce.c1;
        emit(ref fb, ins);
    } else if op >= ir.OP_SEXT && op <= ir.OP_BITCAST {
        a64Conv(ref fb, f, v);
    } else if op == ir.OP_SELECT {
        let a = isel.reg(ref fb, f, f.vArgs[v][1]);
        let b = isel.reg(ref fb, f, f.vArgs[v][2]);
        let ce = a64CondOf(ref fb, f, f.vArgs[v][0]);
        var sz = a64sz(t);
        if ir.isFloat(t) { sz = ir.size(t); }
        let d = isel.def(ref fb, f, v);
        var ins = am.mi(am.MA_CSEL, 0, sz, r(d), r(a), r(b), none());
        ins.cc = ce.c1;
        emit(ref fb, ins);
    } else if op == ir.OP_LOAD {
        let d = isel.def(ref fb, f, v);
        let m = a64Addr(ref fb, f, f.vArgs[v][0]);
        a64Load(ref fb, d, t, m);
    } else if op == ir.OP_STORE {
        let m = a64Addr(ref fb, f, f.vArgs[v][0]);
        a64Store(ref fb, f, m, f.vArgs[v][1]);
    } else if op == ir.OP_PTRADD {
        let x = f.vArgs[v][0];
        let y = f.vArgs[v][1];
        if f.vOp[x] == ir.OP_ALLOCA || isel.isInternalGlobal(fb, f, x) {
            if isConstOff(f, y) {
                let d = isel.def(ref fb, f, v);
                let m = a64Addr(ref fb, f, x);
                ins2(ref fb, am.MA_ADDR, 0, 8, r(d), mir.withDisp(m, constOff(f, y)));
                return;
            }
        }
        if a64IsShiftOperand(fb, f, y) {
            let d = isel.def(ref fb, f, v);
            let a = isel.reg(ref fb, f, x);
            a64ShiftedALU(ref fb, f, am.A64_ADD, 8, d, a, y);
            return;
        }
        let d = isel.def(ref fb, f, v);
        let a = isel.reg(ref fb, f, x);
        a64AddSub(ref fb, f, am.A64_ADD, 8, d, a, y);
    } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        a64Mem(ref fb, f, v);
    } else if op == ir.OP_CALL || op == ir.OP_CALLIND {
        arm64_call.a64LowerCall(ref fb, f, v);
    } else if op == ir.OP_ATOMICLOAD {
        let p = isel.reg(ref fb, f, f.vArgs[v][0]);
        let sz = ir.size(t);
        if ir.isFloat(t) {
            let g = newGPR(ref fb);
            ins2(ref fb, am.MA_LDAR, 0, sz, r(g), mir.memBase(p, 0));
            let d = isel.def(ref fb, f, v);
            ins2(ref fb, am.MA_FMOV, 0, sz, r(d), r(g));
            return;
        }
        let d = isel.def(ref fb, f, v);
        ins2(ref fb, am.MA_LDAR, 0, sz, r(d), mir.memBase(p, 0));
    } else if op == ir.OP_ATOMICSTORE {
        let p = isel.reg(ref fb, f, f.vArgs[v][0]);
        let val = f.vArgs[v][1];
        let sz = ir.size(f.vType[val]);
        var x = a64StoreReg(ref fb, f, val);
        if ir.isFloat(f.vType[val]) {
            let g = newGPR(ref fb);
            ins2(ref fb, am.MA_FMOV, 0, sz, r(g), r(x));
            x = g;
        }
        ins2(ref fb, am.MA_STLR, 0, sz, mir.memBase(p, 0), r(x));
    } else if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
        if ir.isFloat(t) {
            unsupported(ref fb, "float atomic {ir.opName(op)}");
            return;
        }
        let p = isel.reg(ref fb, f, f.vArgs[v][0]);
        let x = a64StoreReg(ref fb, f, f.vArgs[v][1]);
        var sub = am.A64_ATOMIC_ADD;
        if op == ir.OP_ATOMICXCHG { sub = am.A64_ATOMIC_XCHG; }
        let d = isel.def(ref fb, f, v);
        var ins = am.mi(am.MA_ATOMIC, sub, ir.size(t), r(d), mir.memBase(p, 0), r(x), none());
        ins.early = true;
        emit(ref fb, ins);
    } else if op == ir.OP_ATOMICCAS {
        let at = f.vType[f.vArgs[v][1]];
        if ir.isFloat(at) {
            unsupported(ref fb, "float compare-and-swap");
            return;
        }
        let p = isel.reg(ref fb, f, f.vArgs[v][0]);
        let exp = a64Extend(ref fb, f, f.vArgs[v][1], false);
        let nw = a64StoreReg(ref fb, f, f.vArgs[v][2]);
        let d = isel.def(ref fb, f, v);
        var ins = am.mi(am.MA_ATOMIC, am.A64_ATOMIC_CAS, ir.size(at), r(d), mir.memBase(p, 0), r(exp), r(nw));
        ins.early = true;
        emit(ref fb, ins);
    } else if op == ir.OP_FENCE {
        emit(ref fb, am.mi(am.MA_DMB, 0, 0, none(), none(), none(), none()));
    } else if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        let d = isel.def(ref fb, f, v);
        a64AddrOfSym(ref fb, f, d, v);
    } else if op == ir.OP_UMULH {
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        let b = isel.reg(ref fb, f, f.vArgs[v][1]);
        let d = isel.def(ref fb, f, v);
        ins3(ref fb, am.MA_MULH, 0, 8, r(d), r(a), r(b));
    } else if op == ir.OP_CLZ || op == ir.OP_BSWAP {
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        let d = isel.def(ref fb, f, v);
        ins2(ref fb, am.MA_UNARY, if op == ir.OP_CLZ { am.A64_CLZ } else { am.A64_REV }, ir.size(t), r(d), r(a));
    } else if op == ir.OP_STACKALLOC {
        // the size in x0, and the address back in x0
        let d = isel.def(ref fb, f, v);
        isel.valueInto(ref fb, f, am.a64X(0), f.vArgs[v][0]);
        var ins = mir.mk0(mir.M_STACKALLOC, 8);
        ref ins.uses.push(am.a64X(0));
        ref ins.defs.push(am.a64X(0));
        emit(ref fb, ins);
        isel.copy(ref fb, d, am.a64X(0));
        fb.mf.dynStack = true;
    } else if op == ir.OP_CTZ {
        // the bits reversed, then their leading zeros
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        let rv = newGPR(ref fb);
        ins2(ref fb, am.MA_UNARY, am.A64_RBIT, ir.size(t), r(rv), r(a));
        let d = isel.def(ref fb, f, v);
        ins2(ref fb, am.MA_UNARY, am.A64_CLZ, ir.size(t), r(d), r(rv));
    } else if op == ir.OP_PHI || op == ir.OP_PARAM || op == ir.OP_CONST || op == ir.OP_UNDEF || op == ir.OP_ALLOCA {
        // handled elsewhere
    } else {
        panic("backend: {f.name}: unsupported op {ir.opName(op)}");
    }
}

// a64StoreReg returns a register holding v for storing, using the zero
// register for integer zero.
fn a64StoreReg(ref isel.FB fb, view ir.Func f, int v) : int {
    if !ir.isFP(f.vType[v]) && (f.vOp[v] == ir.OP_UNDEF || (f.vOp[v] == ir.OP_CONST && f.constInt(v) == 0)) { return am.A64_ZR; }
    isel.reg(ref fb, f, v)
}

fn a64Load(ref isel.FB fb, int d, int t, view mir.Opnd m) { ins2(ref fb, am.MA_LOAD, 0, ir.size(t), r(d), m); }

fn a64Store(ref isel.FB fb, view ir.Func f, view mir.Opnd m, int v) {
    let x = a64StoreReg(ref fb, f, v);
    ins2(ref fb, am.MA_STORE, 0, ir.size(f.vType[v]), m, r(x));
}

// a64AddSub emits d = a ± y with y folded as an immediate where it fits.
fn a64AddSub(ref isel.FB fb, view ir.Func f, int op, int sz, int d, int a, int y) {
    if isConstOff(f, y) {
        var c = constOff(f, y);
        if sz == 4 { c = ir.normInt(ir.I32, c); }
        if op == am.A64_SUB { c = -c; }
        if insts.canAddImm(c) {
            aluImm(ref fb, am.A64_ADD, sz, d, a, c);
            return;
        }
        if c != eval.MIN_INT && insts.canAddImm(-c) {
            aluImm(ref fb, am.A64_SUB, sz, d, a, -c);
            return;
        }
    }
    let b = isel.reg(ref fb, f, y);
    aluReg(ref fb, op, sz, d, a, b);
}

fn logicSub(int op) : int {
    if op == ir.OP_AND { return am.A64_AND; }
    if op == ir.OP_OR { return am.A64_ORR; }
    am.A64_EOR
}

fn a64Arith(ref isel.FB fb, view ir.Func f, int v, int d) {
    let t = f.vType[v];
    let sz = a64sz(t);
    let op = f.vOp[v];
    if op == ir.OP_NEG {
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        ins2(ref fb, am.MA_UNARY, am.A64_NEG, sz, r(d), r(a));
        return;
    }
    if op == ir.OP_NOT {
        let a = isel.reg(ref fb, f, f.vArgs[v][0]);
        if t == ir.I1 {
            aluImm(ref fb, am.A64_EOR, 4, d, a, 1);
            return;
        }
        ins2(ref fb, am.MA_UNARY, am.A64_MVN, sz, r(d), r(a));
        return;
    }
    var x = f.vArgs[v][0];
    var y = f.vArgs[v][1];
    if ir.isCommutative(op) && f.vOp[x] == ir.OP_CONST && f.vOp[y] != ir.OP_CONST {
        let tmp = x;
        x = y;
        y = tmp;
    }
    if ir.isCommutative(op) && a64IsShiftOperand(fb, f, x) && !a64IsShiftOperand(fb, f, y) && f.vOp[y] != ir.OP_CONST {
        let tmp = x;
        x = y;
        y = tmp;
    }
    if a64IsShiftOperand(fb, f, y) {
        var sub = am.A64_ADD;
        if op == ir.OP_SUB { sub = am.A64_SUB; } else if op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR { sub = logicSub(op); }
        let a = isel.reg(ref fb, f, x);
        a64ShiftedALU(ref fb, f, sub, sz, d, a, y);
        return;
    }
    if op == ir.OP_ADD && a64IsMulOperand(fb, f, x) && !a64IsMulOperand(fb, f, y) {
        let tmp = x;
        x = y;
        y = tmp;
    }
    if a64IsMulOperand(fb, f, y) {
        // madd d, m0, m1, x / msub d, m0, m1, x
        var sub = 0;
        if op == ir.OP_SUB { sub = 1; }
        let a = isel.reg(ref fb, f, x);
        let m0 = isel.reg(ref fb, f, f.vArgs[y][0]);
        let m1 = isel.reg(ref fb, f, f.vArgs[y][1]);
        emit(ref fb, am.mi(am.MA_MADD, sub, sz, r(d), r(m0), r(m1), r(a)));
        return;
    }
    if op == ir.OP_ADD {
        let a = isel.reg(ref fb, f, x);
        a64AddSub(ref fb, f, am.A64_ADD, sz, d, a, y);
    } else if op == ir.OP_SUB {
        if isConstOff(f, x) && constOff(f, x) == 0 {
            let b = isel.reg(ref fb, f, y);
            ins2(ref fb, am.MA_UNARY, am.A64_NEG, sz, r(d), r(b));
            return;
        }
        let a = isel.reg(ref fb, f, x);
        a64AddSub(ref fb, f, am.A64_SUB, sz, d, a, y);
    } else if op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR {
        let sub = logicSub(op);
        let a = isel.reg(ref fb, f, x);
        if isConstOff(f, y) {
            var u = constOff(f, y);
            if sz == 4 { u = u & 0xffffffff; }
            if insts.canLogicImm(u, sz) {
                aluImm(ref fb, sub, sz, d, a, u);
                return;
            }
        }
        let b = isel.reg(ref fb, f, y);
        aluReg(ref fb, sub, sz, d, a, b);
    } else if op == ir.OP_MUL {
        let a = isel.reg(ref fb, f, x);
        if isConstOff(f, y) {
            let c = constOff(f, y);
            if c > 0 && (c & (c - 1)) == 0 {
                aluImm(ref fb, am.A64_LSL, sz, d, a, eval.tz64(c));
                return;
            }
        }
        let b = isel.reg(ref fb, f, y);
        aluReg(ref fb, am.A64_MUL, sz, d, a, b);
    } else if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        var sub = am.A64_LSL;
        if op == ir.OP_LSHR { sub = am.A64_LSR; } else if op == ir.OP_ASHR { sub = am.A64_ASR; }
        let nb = ir.bits(t);
        var a = 0;
        if op == ir.OP_SHL {
            a = isel.reg(ref fb, f, x);
        } else if op == ir.OP_LSHR {
            a = a64Extend(ref fb, f, x, false);
        } else {
            a = a64Extend(ref fb, f, x, true);
        }
        if isConstOff(f, y) {
            let n = eval.urem(constOff(f, y), nb);
            if n == 0 {
                isel.copy(ref fb, d, a);
                return;
            }
            aluImm(ref fb, sub, sz, d, a, n);
            return;
        }
        var cnt = isel.reg(ref fb, f, y);
        if nb < 32 {
            let m = newGPR(ref fb);
            aluImm(ref fb, am.A64_AND, 4, m, cnt, nb - 1);
            cnt = m;
        }
        aluReg(ref fb, sub, sz, d, a, cnt);
    }
}

fn a64Div(ref isel.FB fb, view ir.Func f, int v) {
    let c1 = f.vArgs[v][1];
    if isConstOff(f, c1) {
        let d0 = isel.def(ref fb, f, v);
        if arm64_div.a64DivConst(ref fb, f, v, d0, constOff(f, c1)) { return; }
    }
    let op = f.vOp[v];
    let signed = op == ir.OP_SDIV || op == ir.OP_SREM;
    let sz = a64sz(f.vType[v]);
    let a = a64Extend(ref fb, f, f.vArgs[v][0], signed);
    let b = a64Extend(ref fb, f, c1, signed);
    var dop = am.A64_UDIV;
    if signed { dop = am.A64_SDIV; }
    let d = isel.def(ref fb, f, v);
    if op == ir.OP_SDIV || op == ir.OP_UDIV {
        aluReg(ref fb, dop, sz, d, a, b);
        return;
    }
    let q = newGPR(ref fb);
    aluReg(ref fb, dop, sz, q, a, b);
    // d = a - q*b
    emit(ref fb, am.mi(am.MA_MADD, 1, sz, r(d), r(q), r(b), r(a)));
}

fn a64Conv(ref isel.FB fb, view ir.Func f, int v) {
    let x = f.vArgs[v][0];
    let from = f.vType[x];
    let to = f.vType[v];
    let op = f.vOp[v];
    let d = isel.def(ref fb, f, v);
    if op == ir.OP_TRUNC {
        let s = isel.reg(ref fb, f, x);
        isel.copy(ref fb, d, s);
    } else if op == ir.OP_ZEXT || op == ir.OP_SEXT {
        var n = ir.bits(from);
        var signed = op == ir.OP_SEXT;
        if from == ir.I1 {
            n = 1;
            signed = false; // true extends to 1, as on x86
        }
        let s = isel.reg(ref fb, f, x);
        if if signed { n == 32 && zeroFrom(f, x) < 32 } else { zeroFrom(f, x) <= n } {
            isel.copy(ref fb, d, s);
            return;
        }
        a64ExtTo(ref fb, d, s, a64sz(to), n, signed);
    } else if op == ir.OP_SITOFP || op == ir.OP_UITOFP {
        let signed = op == ir.OP_SITOFP;
        let s = a64Extend(ref fb, f, x, signed);
        var ins = am.mi(am.MA_ITOF, if signed { 1 } else { 0 }, ir.size(to), r(d), r(s), none(), none());
        ins.sz2 = a64sz(from);
        emit(ref fb, ins);
    } else if op == ir.OP_FPTOSI || op == ir.OP_FPTOUI {
        let s = isel.reg(ref fb, f, x);
        var ins = am.mi(am.MA_FTOI, if op == ir.OP_FPTOSI { 1 } else { 0 }, a64sz(to), r(d), r(s), none(), none());
        ins.sz2 = ir.size(from);
        emit(ref fb, ins);
    } else if op == ir.OP_FPEXT || op == ir.OP_FPTRUNC {
        let s = isel.reg(ref fb, f, x);
        var ins = am.mi(am.MA_FCVT, 0, ir.size(to), r(d), r(s), none(), none());
        ins.sz2 = ir.size(from);
        emit(ref fb, ins);
    } else if op == ir.OP_BITCAST {
        let s = isel.reg(ref fb, f, x);
        if ir.isFloat(from) == ir.isFloat(to) {
            isel.copy(ref fb, d, s);
            return;
        }
        ins2(ref fb, am.MA_FMOV, 0, ir.size(to), r(d), r(s));
    }
}

// a64Mem lowers Memcpy, Memmove and Memset: short constant lengths inline
// (all loads before all stores, so overlap is fine), others call libc.
fn a64Mem(ref isel.FB fb, view ir.Func f, int v) {
    let dst = f.vArgs[v][0];
    let src = f.vArgs[v][1];
    let n = f.vArgs[v][2];
    let op = f.vOp[v];
    // a copy between allocas that share one slot, at one offset
    if op != ir.OP_MEMSET && slots.sameSlot(f, fb.allocas, fb.plan, dst, src) { return; }
    if isConstOff(f, n) && constOff(f, n) >= 0 && constOff(f, n) <= 64 {
        let c = constOff(f, n);
        if c == 0 { return; }
        let dm = a64Addr(ref fb, f, dst);
        if op == ir.OP_MEMSET {
            var pat = am.A64_ZR;
            if isConstOff(f, src) {
                let x = (constOff(f, src) & 255) * 0x0101010101010101;
                if x != 0 {
                    pat = newGPR(ref fb);
                    var ins = am.mi(am.MA_MOVIMM, 0, 8, r(pat), none(), none(), none());
                    ins.imm = x;
                    emit(ref fb, ins);
                }
            } else {
                let b = newGPR(ref fb);
                let s = isel.reg(ref fb, f, src);
                a64ExtTo(ref fb, b, s, 8, 8, false);
                let k = newGPR(ref fb);
                var ins = am.mi(am.MA_MOVIMM, 0, 8, r(k), none(), none(), none());
                ins.imm = 0x0101010101010101;
                emit(ref fb, ins);
                pat = newGPR(ref fb);
                aluReg(ref fb, am.A64_MUL, 8, pat, b, k);
            }
            var off = 0;
            while off < c {
                var size = 8;
                while size > c - off { size = size / 2; }
                ins2(ref fb, am.MA_STORE, 0, size, mir.withDisp(dm, off), r(pat));
                off += size;
            }
            return;
        }
        let sm = a64Addr(ref fb, f, src);
        arm64_call.a64CopyBytes(ref fb, dm, sm, c);
        return;
    }
    var name = "memcpy";
    if op == ir.OP_MEMMOVE { name = "memmove"; } else if op == ir.OP_MEMSET { name = "memset"; }
    var args = List<int>();
    ref args.push(isel.reg(ref fb, f, dst));
    ref args.push(isel.reg(ref fb, f, src));
    ref args.push(isel.reg(ref fb, f, n));
    if op == ir.OP_MEMSET {
        let b = newGPR(ref fb);
        a64ExtTo(ref fb, b, args[1], 4, 8, false);
        args[1] = b;
    }
    var i = 0;
    while i < 3 {
        isel.copy(ref fb, am.a64X(i), args[i]);
        i += 1;
    }
    var call = mir.mk0(mir.M_CALL, 0);
    call.callSym = name;
    call.callGOT = true;
    ref call.uses.push(am.a64X(0));
    ref call.uses.push(am.a64X(1));
    ref call.uses.push(am.a64X(2));
    call.defs = am.a64CallClobbers();
    emit(ref fb, call);
    fb.mf.hasCall = true;
}
