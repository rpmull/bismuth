// mesp.isel: selects RV32 or Xtensa instructions for a function whose IR
// mesp.legal has made 32 bits wide, as machine IR over virtual registers
// (mesp.ops) for mbe.regalloc.

import util;
import mir.ir;
import mir.analysis;
import mbe.mir;
import mesp.ops as me;
import mesp.abi;

struct FB {
    int r32;
    mir.MFunc mf;
    // where a C function's struct result is made, to be returned in registers
    int retSlot = -1;
    // the register of each value (the low word's, for an I64 one), and of
    // the high word
    List<int> r1;
    List<int> r2;
    List<int> slot;
    List<int> uses;
    // values selected as part of their user
    List<bool> absorb;
    List<int> mblk;
    int cur;
    int pos;
    // constants and addresses in registers in the current block
    util.StrMap have;
    List<List<int>> defUses;
}

const X0 = 0;

fn emit(ref FB fb, mir.Inst i) : int {
    var x = i;
    x.pos = fb.pos;
    x.id = ref fb.mf.newInstId();
    ref fb.mf.bl[fb.cur].insts.push(mem.take(x));
    fb.mf.bl[fb.cur].insts.len() - 1
}

fn gpr(ref FB fb) : int { ref fb.mf.newVreg(mir.CLS_GPR) }
fn fpr(ref FB fb) : int { ref fb.mf.newVreg(mir.CLS_XMM) }
fn newFor(ref FB fb, int t) : int { if t == ir.F32 { fpr(ref fb) } else { gpr(ref fb) } }

fn copy(ref FB fb, int d, int s) {
    if d != s { emit(ref fb, mir.mk(mir.M_COPY, 4, mir.regOp(d), mir.regOp(s))); }
}

fn alu(ref FB fb, int op, int d, int b, view mir.Opnd c) {
    var i = mir.mk(me.ME_ALU, 4, mir.regOp(d), mir.regOp(b));
    i.sub = op;
    i.c = c;
    emit(ref fb, i);
}

fn aluR(ref FB fb, int op, int d, int b, int c) { alu(ref fb, op, d, b, mir.regOp(c)); }
fn aluI(ref FB fb, int op, int d, int b, int c) { alu(ref fb, op, d, b, mir.immOp(c)); }

fn li(ref FB fb, int d, int x) {
    var i = mir.mk1(me.ME_LI, 4, mir.regOp(d));
    i.imm = ir.normInt(ir.I32, x);
    emit(ref fb, i);
}

// constReg is a register that holds x in the current block.
fn constReg(ref FB fb, int x0) : int {
    let x = ir.normInt(ir.I32, x0);
    if x == 0 && fb.r32 == me.R32_RV { return X0; }
    let key = "#{x}";
    let h = fb.have.get(key);
    if h >= 0 { return h; }
    let r = gpr(ref fb);
    li(ref fb, r, x);
    ref fb.have.put(key, r);
    r
}

fn symReg(ref FB fb, view str s, int off) : int {
    let key = "{s}+{off}";
    let h = fb.have.get(key);
    if h >= 0 { return h; }
    let r = gpr(ref fb);
    emit(ref fb, mir.mk(me.ME_LA, 4, mir.regOp(r), mir.symOp(s, off)));
    ref fb.have.put(key, r);
    r
}

fn forget(ref FB fb) { fb.have = util.StrMap.new(); }

fn isK(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && f.vType[v] != ir.F32 }

// kOf is constant v held in a 32-bit register: narrow types zero-extended.
fn kOf(view ir.Func f, int v) : int {
    let t = f.vType[v];
    if t == ir.I64 || t == ir.PTR || t == ir.I32 { return ir.normInt(ir.I32, f.vAuxInt[v]); }
    ir.mask(t, f.vAuxInt[v])
}

fn through(view ir.Func f, int v0) : int {
    var v = v0;
    while f.vOp[v] == ir.OP_COPY { v = f.vArgs[v][0]; }
    v
}

// regOf is value v's register, made on first use: a use may be selected
// before the definition (a loop's phi).
fn regOf(ref FB fb, view ir.Func f, int v0) : int {
    let v = through(f, v0);
    let op = f.vOp[v];
    if op == ir.OP_CONST {
        if f.vType[v] == ir.F32 {
            let d = fpr(ref fb);
            let g = constReg(ref fb, ir.float32Bits(f.vAuxFloat[v]));
            emit(ref fb, mir.mk(me.ME_WFR, 4, mir.regOp(d), mir.regOp(g)));
            return d;
        }
        return constReg(ref fb, kOf(f, v));
    }
    if op == ir.OP_UNDEF {
        if f.vType[v] == ir.F32 {
            let d = fpr(ref fb);
            let g = constReg(ref fb, 0);
            emit(ref fb, mir.mk(me.ME_WFR, 4, mir.regOp(d), mir.regOp(g)));
            return d;
        }
        return constReg(ref fb, 0);
    }
    if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR { return symReg(ref fb, f.vSym[v], f.vAuxInt[v]); }
    if op == ir.OP_ALLOCA {
        let r = gpr(ref fb);
        emit(ref fb, mir.mk(me.ME_LEA, 4, mir.regOp(r), mir.slotOp(fb.slot[v], 0)));
        return r;
    }
    if op == ir.OP_PAIRLO { return low(ref fb, f, f.vArgs[v][0]); }
    if op == ir.OP_PAIRHI { return high(ref fb, f, f.vArgs[v][0]); }
    if op == ir.OP_BITCAST && sameReg(f, v) { return regOf(ref fb, f, f.vArgs[v][0]); }
    if f.vType[v] == ir.I64 || f.vType[v] == ir.F64 || ir.isVec(f.vType[v]) {
        panic("esp32: {f.name}: v{v} ({ir.opName(op)}) is still {ir.typeName(f.vType[v])}");
    }
    if fb.r1[v] < 0 { fb.r1[v] = newFor(ref fb, f.vType[v]); }
    fb.r1[v]
}

// sameReg reports whether bitcast v leaves its argument's register as it is.
fn sameReg(view ir.Func f, int v) : bool { (f.vType[v] == ir.F32) == (f.vType[f.vArgs[v][0]] == ir.F32) }

// low and high are the words of the I64 value v: a Pair's arguments, or
// the two registers of a parameter or call result.
fn low(ref FB fb, view ir.Func f, int v0) : int {
    let v = through(f, v0);
    if f.vOp[v] == ir.OP_PAIR { return regOf(ref fb, f, f.vArgs[v][0]); }
    if fb.r1[v] < 0 { fb.r1[v] = gpr(ref fb); }
    fb.r1[v]
}

fn high(ref FB fb, view ir.Func f, int v0) : int {
    let v = through(f, v0);
    if f.vOp[v] == ir.OP_PAIR { return regOf(ref fb, f, f.vArgs[v][1]); }
    if fb.r2[v] < 0 { fb.r2[v] = gpr(ref fb); }
    fb.r2[v]
}

// defOf is the register value v is written to.
fn defOf(ref FB fb, view ir.Func f, int v) : int {
    if fb.r1[v] < 0 { fb.r1[v] = newFor(ref fb, f.vType[v]); }
    fb.r1[v]
}

// addrOf is the memory operand of sz bytes at address p, with a constant
// offset the instructions reach.
fn addrOf(ref FB fb, view ir.Func f, int p0, int sz) : mir.Opnd {
    var p = through(f, p0);
    var off = 0;
    while f.vOp[p] == ir.OP_PTRADD && isK(f, through(f, f.vArgs[p][1])) {
        off += kOf(f, through(f, f.vArgs[p][1]));
        p = through(f, f.vArgs[p][0]);
    }
    if f.vOp[p] == ir.OP_ALLOCA { return mir.slotOp(fb.slot[p], off); }
    if f.vOp[p] == ir.OP_GLOBALADDR {
        // the whole address in the constant, unless it is a run of words
        // from the global's start
        if reach(fb.r32, off, sz) { return mir.memBase(symReg(ref fb, f.vSym[p], f.vAuxInt[p]), off); }
        return mir.memBase(symReg(ref fb, f.vSym[p], f.vAuxInt[p] + off), 0);
    }
    if isK(f, p) {
        // a register's address: its 1 KB block in a register, the rest in
        // the offset
        let a = kOf(f, p) + off;
        let lo = a & 1023;
        if reach(fb.r32, lo, sz) { return mir.memBase(constReg(ref fb, a - lo), lo); }
        return mir.memBase(constReg(ref fb, a), 0);
    }
    let b = regOf(ref fb, f, p);
    if off == 0 || reach(fb.r32, off, sz) { return mir.memBase(b, off); }
    let r = gpr(ref fb);
    addImm(ref fb, r, b, off);
    mir.memBase(r, 0)
}

// reach reports whether a load or store of sz bytes takes offset off (and
// off + 4, for a pointer's high word).
fn reach(int r32, int off, int sz) : bool {
    if r32 == me.R32_RV { return off >= -2048 && off + 4 <= 2047; }
    let n = if sz > 4 { 4 } else { sz };
    off >= 0 && off % n == 0 && off + (if sz == 8 { 4 } else { 0 }) <= 255 * n
}

// addImm sets d to s + k.
fn addImm(ref FB fb, int d, int s, int k0) {
    let k = ir.normInt(ir.I32, k0);
    if k == 0 {
        copy(ref fb, d, s);
        return;
    }
    if immOk(fb.r32, me.A_ADD, k) {
        aluI(ref fb, me.A_ADD, d, s, k);
        return;
    }
    let c = constReg(ref fb, k);
    aluR(ref fb, me.A_ADD, d, s, c);
}

// immOk reports whether ALU operation op takes the immediate k.
fn immOk(int r32, int op, int k) : bool {
    if op >= me.A_SHL && op <= me.A_SRA { return true; }
    if r32 == me.R32_RV {
        return k >= -2048 && k <= 2047 && (op == me.A_ADD || (op >= me.A_AND && op <= me.A_XOR) || op == me.A_SLT || op == me.A_SLTU);
    }
    // addi, addmi or both
    if op == me.A_ADD { return k >= -32768 && k <= 32512 + 127; }
    // extui
    if op == me.A_AND { return k > 0 && k <= 65535 && (k & (k + 1)) == 0; }
    false
}

fn isPow2(int x) : bool { x != 0 && (x & (x - 1)) == 0 }

fn log2(int x) : int {
    var n = 0;
    while (x >> n) & 1 == 0 { n += 1; }
    n
}

// maskTo clears register r's bits above type t's.
fn maskTo(ref FB fb, int d, int s, int t) {
    if t == ir.I1 { andImm(ref fb, d, s, 1); } else if t == ir.I8 { andImm(ref fb, d, s, 255); } else { andImm(ref fb, d, s, 65535); }
}

fn andImm(ref FB fb, int d, int s, int k) {
    if immOk(fb.r32, me.A_AND, k) {
        aluI(ref fb, me.A_AND, d, s, k);
    } else if fb.r32 == me.R32_RV && k == 65535 {
        let t = gpr(ref fb);
        aluI(ref fb, me.A_SHL, t, s, 16);
        aluI(ref fb, me.A_SRL, d, t, 16);
    } else {
        let c = constReg(ref fb, k);
        aluR(ref fb, me.A_AND, d, s, c);
    }
}

fn narrow(int t) : bool { t == ir.I1 || t == ir.I8 || t == ir.I16 }

// signed is value v's register sign-extended to 32 bits.
fn signedReg(ref FB fb, view ir.Func f, int v) : int {
    let t = f.vType[v];
    let r = regOf(ref fb, f, v);
    if !narrow(t) { return r; }
    let d = gpr(ref fb);
    sext(ref fb, d, r, t);
    d
}

fn sext(ref FB fb, int d, int s, int t) {
    if t == ir.I1 {
        aluR(ref fb, me.A_SUB, d, constReg(ref fb, 0), s);
        return;
    }
    if fb.r32 == me.R32_XT {
        emit(ref fb, mir.mk(me.ME_SEXT, ir.size(t), mir.regOp(d), mir.regOp(s)));
        return;
    }
    let n = 32 - ir.bits(t);
    let x = gpr(ref fb);
    aluI(ref fb, me.A_SHL, x, s, n);
    aluI(ref fb, me.A_SRA, d, x, n);
}

// CmpOf is a comparison to branch, select or set on: c (cc) d, or an f32
// one.
struct CmpOf {
    int cc;
    int x;
    mir.Opnd y;
    bool fp;
}

// b4 and b4u list the constants Xtensa's branches compare with.
fn b4const(int k) : int {
    let t = [-1, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 16, 32, 64, 128, 256];
    for i in 0..16 {
        if t[i] == k { return i; }
    }
    -1
}

fn b4constu(int k) : int {
    let t = [32768, 65536, 2, 3, 4, 5, 6, 7, 8, 10, 12, 16, 32, 64, 128, 256];
    for i in 0..16 {
        if t[i] == k { return i; }
    }
    -1
}

// brImm reports whether the machine compares with constant k under cc
// without a register for it.
fn brImm(int r32, int cc, int k) : bool {
    if k == 0 && cc <= ir.PRED_SGE && cc != ir.PRED_SLE && cc != ir.PRED_SGT { return true; }
    if r32 == me.R32_RV { return false; }
    if cc == ir.PRED_EQ || cc == ir.PRED_NE || cc == ir.PRED_SLT || cc == ir.PRED_SGE { return b4const(k) >= 0; }
    if cc == ir.PRED_ULT || cc == ir.PRED_UGE { return b4constu(k) >= 0; }
    false
}

// cmpOf is the comparison value c (an I1) stands for: the absorbed ICmp or
// FCmp, or c's register against 0.
fn cmpOf(ref FB fb, view ir.Func f, int c0) : CmpOf {
    let c = through(f, c0);
    if fb.absorb[c] && f.vOp[c] == ir.OP_NOT {
        var r = cmpOf(ref fb, f, f.vArgs[c][0]);
        if !r.fp {
            r.cc = me.invertCC(r.cc);
            return r;
        }
        let t = fsetcc(ref fb, r);
        return CmpOf { cc: ir.PRED_EQ, x: t, y: mir.immOp(0), fp: false };
    }
    if fb.absorb[c] && f.vOp[c] == ir.OP_ICMP { return icmpOf(ref fb, f, c); }
    if fb.absorb[c] && f.vOp[c] == ir.OP_FCMP {
        let x = regOf(ref fb, f, f.vArgs[c][0]);
        let y = regOf(ref fb, f, f.vArgs[c][1]);
        return CmpOf { cc: f.vAuxInt[c], x: x, y: mir.regOp(y), fp: true };
    }
    CmpOf { cc: ir.PRED_NE, x: regOf(ref fb, f, c), y: mir.immOp(0), fp: false }
}

fn icmpOf(ref FB fb, view ir.Func f, int c) : CmpOf {
    var p = f.vAuxInt[c];
    var a = through(f, f.vArgs[c][0]);
    var b = through(f, f.vArgs[c][1]);
    if isK(f, a) && !isK(f, b) {
        let t = a;
        a = b;
        b = t;
        p = ir.swapped(p);
    }
    let t = f.vType[a];
    let sg = p >= ir.PRED_SLT && p <= ir.PRED_SGE;
    if isK(f, b) {
        var k = kOf(f, b);
        if sg && narrow(t) { k = ir.normInt(t, k); }
        // x <= k is x < k + 1, x > k is x >= k + 1
        if (p == ir.PRED_SLE || p == ir.PRED_SGT) && k != 2147483647 {
            k += 1;
            p = if p == ir.PRED_SLE { ir.PRED_SLT } else { ir.PRED_SGE };
        } else if (p == ir.PRED_ULE || p == ir.PRED_UGT) && k != -1 {
            k = ir.normInt(ir.I32, k + 1);
            p = if p == ir.PRED_ULE { ir.PRED_ULT } else { ir.PRED_UGE };
        }
        // x <u 1 is x == 0
        if (p == ir.PRED_ULT || p == ir.PRED_UGE) && k == 1 {
            k = 0;
            p = if p == ir.PRED_ULT { ir.PRED_EQ } else { ir.PRED_NE };
        }
        // a bit test
        if k == 0 && (p == ir.PRED_EQ || p == ir.PRED_NE) && f.vOp[a] == ir.OP_AND && fb.absorb[a] && fb.r32 == me.R32_XT {
            let x = f.vArgs[a][0];
            let y = through(f, f.vArgs[a][1]);
            let xr = regOf(ref fb, f, x);
            if isK(f, y) && isPow2(kOf(f, y) & 0xFFFFFFFF) {
                return CmpOf { cc: if p == ir.PRED_NE { me.CC_BIT } else { me.CC_NOBIT }, x: xr, y: mir.immOp(log2(kOf(f, y) & 0xFFFFFFFF)), fp: false };
            }
            let yr = regOf(ref fb, f, y);
            return CmpOf { cc: if p == ir.PRED_NE { me.CC_ANY } else { me.CC_NONE }, x: xr, y: mir.regOp(yr), fp: false };
        }
        let x = if sg { signedReg(ref fb, f, a) } else { regOf(ref fb, f, a) };
        if brImm(fb.r32, p, k) { return CmpOf { cc: p, x: x, y: mir.immOp(k), fp: false }; }
        let y = constReg(ref fb, k);
        return orderRegs(p, x, y);
    }
    let x = if sg { signedReg(ref fb, f, a) } else { regOf(ref fb, f, a) };
    let y = if sg { signedReg(ref fb, f, b) } else { regOf(ref fb, f, b) };
    orderRegs(p, x, y)
}

// orderRegs makes a <= or > of two registers a >= or < the other way round:
// the machines have only those.
fn orderRegs(int p, int x, int y) : CmpOf {
    if p == ir.PRED_SLE || p == ir.PRED_SGT || p == ir.PRED_ULE || p == ir.PRED_UGT {
        return CmpOf { cc: ir.swapped(p), x: y, y: mir.regOp(x), fp: false };
    }
    CmpOf { cc: p, x: x, y: mir.regOp(y), fp: false }
}

// fsetcc puts an f32 comparison's result in a new register.
fn fsetcc(ref FB fb, view CmpOf c) : int {
    let d = gpr(ref fb);
    var i = mir.mk(me.ME_FSETCC, 4, mir.regOp(d), mir.regOp(c.x));
    i.c = c.y;
    i.cc = c.cc;
    emit(ref fb, i);
    d
}

// notFp is a comparison without an f32 one, its result compared instead.
fn notFp(ref FB fb, CmpOf c) : CmpOf {
    if !c.fp { return c; }
    let d = fsetcc(ref fb, c);
    CmpOf { cc: ir.PRED_NE, x: d, y: mir.immOp(0), fp: false }
}

// setcc sets d to the comparison c as 0 or 1.
fn setcc(ref FB fb, int d, view CmpOf c) {
    if c.fp {
        copy(ref fb, d, fsetcc(ref fb, c));
        return;
    }
    let zero = c.y.kind == mir.O_IMM && c.y.imm == 0;
    if fb.r32 == me.R32_XT {
        if zero && c.cc == ir.PRED_EQ {
            // 32 leading zeros or fewer
            let t = gpr(ref fb);
            emit(ref fb, mir.mk(me.ME_NSAU, 4, mir.regOp(t), mir.regOp(c.x)));
            aluI(ref fb, me.A_SRL, d, t, 5);
            return;
        }
        if zero && c.cc == ir.PRED_SLT {
            aluI(ref fb, me.A_SRL, d, c.x, 31);
            return;
        }
        if c.cc == me.CC_BIT {
            var i = mir.mk(me.ME_EXTUI, 4, mir.regOp(d), mir.regOp(c.x));
            i.imm = c.y.imm;
            i.sz2 = 1;
            emit(ref fb, i);
            return;
        }
        var i = mir.mk1(me.ME_SETCC, 4, mir.regOp(d));
        i.c = mir.regOp(c.x);
        i.d = c.y;
        i.cc = c.cc;
        i.early = true;
        emit(ref fb, i);
        return;
    }
    let y = if c.y.kind == mir.O_REG { c.y.reg } else { constReg(ref fb, c.y.imm) };
    let cc = c.cc;
    if cc == ir.PRED_EQ || cc == ir.PRED_NE {
        var t = c.x;
        if y != X0 {
            t = gpr(ref fb);
            aluR(ref fb, me.A_XOR, t, c.x, y);
        }
        if cc == ir.PRED_EQ { aluI(ref fb, me.A_SLTU, d, t, 1); } else { aluR(ref fb, me.A_SLTU, d, X0, t); }
        return;
    }
    let op = if cc == ir.PRED_SLT || cc == ir.PRED_SGE { me.A_SLT } else { me.A_SLTU };
    if cc == ir.PRED_SGE || cc == ir.PRED_UGE {
        let t = gpr(ref fb);
        aluR(ref fb, op, t, c.x, y);
        aluI(ref fb, me.A_XOR, d, t, 1);
        return;
    }
    aluR(ref fb, op, d, c.x, y);
}

// ---------------------------------------------------------------- analysis

fn mark(ref FB fb, view ir.Func f, int v0) {
    let v = through(f, v0);
    if v == v0 && fb.uses[v] == 1 { fb.absorb[v] = true; }
}

// markCond absorbs the comparison condition c stands for in its one user.
fn markCond(ref FB fb, view ir.Func f, int c) {
    if fb.uses[c] != 1 { return; }
    let op = f.vOp[c];
    if op == ir.OP_NOT && f.vType[c] == ir.I1 {
        fb.absorb[c] = true;
        markCond(ref fb, f, f.vArgs[c][0]);
        return;
    }
    if op != ir.OP_ICMP && op != ir.OP_FCMP { return; }
    fb.absorb[c] = true;
    if op == ir.OP_ICMP && fb.r32 == me.R32_XT && (f.vAuxInt[c] == ir.PRED_EQ || f.vAuxInt[c] == ir.PRED_NE) {
        let a = f.vArgs[c][0];
        let b = f.vArgs[c][1];
        if f.vOp[a] == ir.OP_AND && fb.uses[a] == 1 && isK(f, b) && kOf(f, b) == 0 { fb.absorb[a] = true; }
    }
}

fn shlSmall(view FB fb, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_SHL || fb.uses[v] != 1 || f.vType[v] != ir.I32 { return false; }
    let k = f.vArgs[v][1];
    isK(f, k) && kOf(f, k) >= 1 && kOf(f, k) <= 3
}

fn analyze(ref FB fb, view ir.Func f, view List<int> order) {
    for b in order {
        for v in f.bValues[b] {
            for a in f.vArgs[v] { fb.uses[a] += 1; }
        }
        for c in f.bControls[b] { fb.uses[c] += 1; }
    }
    for b in order {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_SELECT {
                markCond(ref fb, f, f.vArgs[v][0]);
            } else if (op == ir.OP_ADD || op == ir.OP_SUB) && f.vType[v] == ir.I32 {
                let y = f.vArgs[v][1];
                if f.vOp[y] == ir.OP_ZEXT && f.vType[f.vArgs[y][0]] == ir.I1 && fb.uses[y] == 1 {
                    fb.absorb[y] = true;
                    markCond(ref fb, f, f.vArgs[y][0]);
                } else if op == ir.OP_ADD && fb.r32 == me.R32_XT {
                    for a in f.vArgs[v] {
                        if shlSmall(fb, f, a) && !isK(f, f.vArgs[v][1]) {
                            fb.absorb[a] = true;
                            break;
                        }
                    }
                }
            } else if op == ir.OP_PTRADD && fb.r32 == me.R32_XT {
                if shlSmall(fb, f, f.vArgs[v][1]) { fb.absorb[f.vArgs[v][1]] = true; }
            }
        }
        if f.bKind[b] == ir.BLOCK_IF { markCond(ref fb, f, f.bControls[b][0]); }
    }
}

// ---------------------------------------------------------------- function

fn build(view ir.Func f, int r32) : mir.MFunc {
    let nv = f.numValues();
    var fb = FB {
        r32: r32, mf: mir.newMfunc32(f.name, r32), r1: util.ints(nv, -1), r2: util.ints(nv, -1), slot: util.ints(nv, -1), uses: util.ints(nv, 0),
        absorb: util.bools(nv, false), mblk: util.ints(f.numBlocks(), -1), cur: 0, pos: 0, have: util.StrMap.new(), defUses: List<List<int>>(),
    };
    var reach = util.bools(f.numBlocks(), false);
    for b in analysis.rpo(f) { reach[b] = true; }
    var order = List<int>();
    for b in f.blocks {
        if reach[b] { ref order.push(b); }
    }
    analyze(ref fb, f, order);
    for v in f.bValues[f.entry()] {
        if f.vOp[v] != ir.OP_ALLOCA { continue; }
        let sz = if f.vAuxInt[v] <= 0 { 1 } else { f.vAuxInt[v] };
        // word-aligned whatever the type, so copies of it are
        fb.slot[v] = ref fb.mf.newSlot(sz, max(f.vAux2[v], 4));
    }
    let pro = ref fb.mf.newBlockH(0, "prologue");
    ref fb.mf.blocks.push(pro);
    for b in order {
        let mb = ref fb.mf.newBlockH(fb.mf.blocks.len(), "b{b}");
        fb.mblk[b] = mb;
        ref fb.mf.blocks.push(mb);
    }
    fb.mf.bl[pro].term = mir.jmpTerm(fb.mblk[f.entry()]);
    fb.cur = pro;
    params(ref fb, f);
    var ends = util.ints(f.numBlocks(), -1);
    for b in order {
        fb.cur = fb.mblk[b];
        forget(ref fb);
        for v in f.bValues[b] {
            if fb.absorb[v] || (fb.uses[v] == 0 && !ir.hasSideEffects(f.vOp[v])) { continue; }
            fb.pos = f.vPos[v];
            value(ref fb, f, v);
        }
        // the phis of the one successor (critical edges are split)
        if f.bSuccs[b].len() == 1 { phis(ref fb, f, b); }
        terminator(ref fb, f, b);
        ends[b] = fb.cur;
    }
    mem.take(fb.mf)
}

// phis copies the arguments of the phis of b's one successor, all at once.
fn phis(ref FB fb, view ir.Func f, int b) {
    let s = f.bSuccs[b][0];
    let k = f.edgePredIndex(b, 0);
    var dst = List<int>();
    var src = List<int>();
    for v in f.bValues[s] {
        if f.vOp[v] != ir.OP_PHI { break; }
        if fb.uses[v] == 0 { continue; }
        let d = defOf(ref fb, f, v);
        let a = regOf(ref fb, f, f.vArgs[v][k]);
        if a != d {
            ref dst.push(d);
            ref src.push(a);
        }
    }
    parallelCopy(ref fb, dst, src);
}

fn parallelCopy(ref FB fb, List<int> dst0, List<int> src0) {
    var dst = dst0;
    var src = src0;
    while dst.len() > 0 {
        var i = 0;
        var moved = false;
        while i < dst.len() {
            // a destination nothing else still reads
            var read = false;
            for j in 0..src.len() {
                if j != i && src[j] == dst[i] { read = true; }
            }
            if read {
                i += 1;
                continue;
            }
            copy(ref fb, dst[i], src[i]);
            ref dst.remove(i);
            ref src.remove(i);
            moved = true;
        }
        if !moved {
            // a cycle: free its first destination
            let t = ref fb.mf.newLike(dst[0]);
            copy(ref fb, t, dst[0]);
            for x in ref src {
                if x == dst[0] { x = t; }
            }
        }
    }
}

fn terminator(ref FB fb, view ir.Func f, int b) {
    let k = f.bKind[b];
    if k == ir.BLOCK_PLAIN {
        fb.mf.bl[fb.cur].term = mir.jmpTerm(fb.mblk[f.bSuccs[b][0]]);
    } else if k == ir.BLOCK_IF {
        let c = cmpOf(ref fb, f, f.bControls[b][0]);
        branch(ref fb, c, fb.mblk[f.bSuccs[b][0]], fb.mblk[f.bSuccs[b][1]]);
    } else if k == ir.BLOCK_RET {
        ret(ref fb, f, b);
    } else if k == ir.BLOCK_UNREACHABLE {
        emit(ref fb, mir.mk0(me.ME_TRAP, 4));
        fb.mf.bl[fb.cur].term = mir.newTerm(mir.T_UNREACHABLE);
    } else {
        switchOf(ref fb, f, b);
    }
    fb.mf.bl[fb.cur].term.pos = fb.pos;
}

fn branch(ref FB fb, view CmpOf c, int t, int e) {
    var x = mir.newTerm(mir.T_BR);
    x.cond = mir.cond1(c.cc);
    x.reg = c.x;
    x.sz = if c.fp { 1 } else { 0 };
    if c.y.kind == mir.O_REG { x.t1 = c.y.reg; } else { ref x.vals.push(c.y.imm); }
    ref x.succs.push(t);
    ref x.succs.push(e);
    fb.mf.bl[fb.cur].term = mem.take(x);
}

// newBlk adds a machine block right after the current one's place.
fn newBlk(ref FB fb, str name) : int {
    let h = ref fb.mf.newBlockH(0, name);
    let at = fb.mf.blocks.indexOf(fb.cur) ?? 0;
    ref fb.mf.blocks.insert(at + 1, h);
    h
}

// switchOf is a jump through a table for a run of close values, else a
// binary search of comparisons.
fn switchOf(ref FB fb, view ir.Func f, int b) {
    let c = f.bControls[b][0];
    let t = f.vType[c];
    let n = f.bSwitchVals[b].len();
    let dflt = fb.mblk[f.bSuccs[b][n]];
    var vals = List<int>();
    var to = List<int>();
    var idx = List<int>();
    for i in 0..n { ref idx.push(i); }
    // unsigned order of the zero-extended values
    let all = f.bSwitchVals[b];
    ref idx.sortByInPlace((x, y) => ir.mask(t, all[x]) < ir.mask(t, all[y]));
    for i in idx {
        ref vals.push(ir.mask(t, all[i]));
        ref to.push(fb.mblk[f.bSuccs[b][i]]);
    }
    let x = regOf(ref fb, f, c);
    if n == 0 {
        fb.mf.bl[fb.cur].term = mir.jmpTerm(dflt);
        return;
    }
    let span = vals[n - 1] - vals[0] + 1;
    if n >= 6 && span <= 3 * n + 8 {
        var i = x;
        if vals[0] != 0 {
            i = gpr(ref fb);
            addImm(ref fb, i, x, -vals[0]);
        }
        let lim = constReg(ref fb, span);
        let h = newBlk(ref fb, "table");
        branch(ref fb, CmpOf { cc: ir.PRED_ULT, x: i, y: mir.regOp(lim), fp: false }, h, dflt);
        fb.cur = h;
        var s = mir.newTerm(mir.T_SWITCH);
        s.reg = i;
        s.t1 = gpr(ref fb);
        s.t2 = gpr(ref fb);
        fb.mf.noSpill[s.t1] = true;
        fb.mf.noSpill[s.t2] = true;
        var j = 0;
        for k in 0..span {
            if vals[j] - vals[0] == k {
                ref s.succs.push(to[j]);
                j += 1;
            } else {
                ref s.succs.push(dflt);
            }
        }
        fb.mf.bl[h].term = mem.take(s);
        return;
    }
    search(ref fb, x, vals, to, 0, n, dflt);
}

fn search(ref FB fb, int x, view List<int> vals, view List<int> to, int lo, int hi, int dflt) {
    let cc = if hi - lo <= 3 { ir.PRED_EQ } else { ir.PRED_ULT };
    let m = if cc == ir.PRED_EQ { lo } else { (lo + hi) / 2 };
    let k = ir.normInt(ir.I32, vals[m]);
    let y = if brImm(fb.r32, cc, k) { mir.immOp(k) } else { mir.regOp(constReg(ref fb, k)) };
    if cc == ir.PRED_EQ {
        if hi - lo == 1 {
            branch(ref fb, CmpOf { cc: cc, x: x, y: y, fp: false }, to[m], dflt);
            return;
        }
        let nx = newBlk(ref fb, "case");
        branch(ref fb, CmpOf { cc: cc, x: x, y: y, fp: false }, to[m], nx);
        fb.cur = nx;
        search(ref fb, x, vals, to, lo + 1, hi, dflt);
        return;
    }
    let r = newBlk(ref fb, "right");
    let l = newBlk(ref fb, "left");
    branch(ref fb, CmpOf { cc: cc, x: x, y: y, fp: false }, l, r);
    // what this block made is the left one's too, but not the right's when
    // the left added more
    let have = fb.have;
    fb.cur = l;
    search(ref fb, x, vals, to, lo, m, dflt);
    fb.have = have;
    fb.cur = r;
    search(ref fb, x, vals, to, m, hi, dflt);
}

// ---------------------------------------------------------------- values

fn aluOp(int op) : int {
    match op {
        6 => me.A_ADD,
        7 => me.A_SUB,
        8 => me.A_MUL,
        9 => me.A_DIV,
        10 => me.A_DIVU,
        11 => me.A_REM,
        12 => me.A_REMU,
        13 => me.A_AND,
        14 => me.A_OR,
        15 => me.A_XOR,
        16 => me.A_SHL,
        17 => me.A_SRL,
        _ => me.A_SRA,
    }
}

fn value(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let t = f.vType[v];
    if op == ir.OP_CONST || op == ir.OP_UNDEF || op == ir.OP_PARAM || op == ir.OP_PHI || op == ir.OP_ALLOCA || op == ir.OP_GLOBALADDR ||
        op == ir.OP_FUNCADDR || op == ir.OP_COPY || op == ir.OP_PAIR || op == ir.OP_PAIRLO || op == ir.OP_PAIRHI {
        return;
    }
    if op == ir.OP_CALL || op == ir.OP_CALLIND {
        call(ref fb, f, v);
        return;
    }
    if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE {
        let x = f.vArgs[v][1];
        let xt = f.vType[x];
        let at = op == ir.OP_ATOMICSTORE;
        if at { emit(ref fb, mir.mk0(me.ME_FENCE, 4)); }
        let sz = ir.size(xt);
        var r = if xt == ir.F32 && f.vOp[through(f, x)] == ir.OP_CONST { constReg(ref fb, ir.float32Bits(f.vAuxFloat[through(f, x)])) } else { regOf(ref fb, f, x) };
        let m = addrOf(ref fb, f, f.vArgs[v][0], sz);
        if xt == ir.I64 || xt == ir.F64 || ir.isVec(xt) { panic("esp32: {f.name}: store of {ir.typeName(xt)}"); }
        emit(ref fb, mir.mk(me.ME_STORE, min(sz, 4), m, mir.regOp(r)));
        if xt == ir.PTR {
            // the high half of a pointer in memory is 0
            let z = constReg(ref fb, 0);
            emit(ref fb, mir.mk(me.ME_STORE, 4, mir.withDisp(m, 4), mir.regOp(z)));
        }
        if at { emit(ref fb, mir.mk0(me.ME_FENCE, 4)); }
        return;
    }
    if op == ir.OP_FENCE {
        emit(ref fb, mir.mk0(me.ME_FENCE, 4));
        return;
    }
    if t == ir.I64 || t == ir.F64 || ir.isVec(t) { panic("esp32: {f.name}: v{v}: {ir.opName(op)} of {ir.typeName(t)}"); }
    if op == ir.OP_BITCAST && sameReg(f, v) { return; }
    let d = defOf(ref fb, f, v);
    if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD {
        if op == ir.OP_ATOMICLOAD { emit(ref fb, mir.mk0(me.ME_FENCE, 4)); }
        let sz = min(ir.size(t), 4);
        let m = addrOf(ref fb, f, f.vArgs[v][0], sz);
        emit(ref fb, mir.mk(me.ME_LOAD, sz, mir.regOp(d), m));
        return;
    }
    if op == ir.OP_ATOMICCAS {
        let p = regOf(ref fb, f, f.vArgs[v][0]);
        let x = regOf(ref fb, f, f.vArgs[v][1]);
        let y = regOf(ref fb, f, f.vArgs[v][2]);
        let old = gpr(ref fb);
        var i = mir.mk(me.ME_CAS, 4, mir.regOp(old), mir.regOp(p));
        i.c = mir.regOp(x);
        i.d = mir.regOp(y);
        i.early = true;
        emit(ref fb, i);
        setcc(ref fb, d, CmpOf { cc: ir.PRED_EQ, x: old, y: mir.regOp(x), fp: false });
        return;
    }
    if op == ir.OP_BITCAST {
        let s = regOf(ref fb, f, f.vArgs[v][0]);
        emit(ref fb, mir.mk(if t == ir.F32 { me.ME_WFR } else { me.ME_RFR }, 4, mir.regOp(d), mir.regOp(s)));
        return;
    }
    if op == ir.OP_PTRADD {
        ptrAdd(ref fb, f, d, f.vArgs[v][0], f.vArgs[v][1]);
        return;
    }
    if op == ir.OP_ICMP {
        setcc(ref fb, d, icmpOf(ref fb, f, v));
        return;
    }
    if op == ir.OP_FCMP {
        let x = regOf(ref fb, f, f.vArgs[v][0]);
        let y = regOf(ref fb, f, f.vArgs[v][1]);
        setcc(ref fb, d, CmpOf { cc: f.vAuxInt[v], x: x, y: mir.regOp(y), fp: true });
        return;
    }
    if op == ir.OP_SELECT {
        let c0 = cmpOf(ref fb, f, f.vArgs[v][0]);
        let c = notFp(ref fb, c0);
        var x = regOf(ref fb, f, f.vArgs[v][1]);
        let y = regOf(ref fb, f, f.vArgs[v][2]);
        copy(ref fb, d, y);
        var i = mir.mk(me.ME_SELCC, 4, mir.regOp(d), mir.regOp(x));
        i.c = mir.regOp(c.x);
        i.d = c.y;
        i.cc = c.cc;
        emit(ref fb, i);
        return;
    }
    if op == ir.OP_ZEXT {
        copy(ref fb, d, regOf(ref fb, f, f.vArgs[v][0]));
        return;
    }
    if op == ir.OP_SEXT {
        let a = f.vArgs[v][0];
        let s = regOf(ref fb, f, a);
        if narrow(t) {
            let x = gpr(ref fb);
            sext(ref fb, x, s, f.vType[a]);
            maskTo(ref fb, d, x, t);
        } else if narrow(f.vType[a]) {
            sext(ref fb, d, s, f.vType[a]);
        } else {
            copy(ref fb, d, s);
        }
        return;
    }
    if op == ir.OP_TRUNC {
        maskTo(ref fb, d, regOf(ref fb, f, f.vArgs[v][0]), t);
        return;
    }
    if op == ir.OP_NEG {
        let s = regOf(ref fb, f, f.vArgs[v][0]);
        let x = if narrow(t) { gpr(ref fb) } else { d };
        aluR(ref fb, me.A_SUB, x, constReg(ref fb, 0), s);
        if narrow(t) { maskTo(ref fb, d, x, t); }
        return;
    }
    if op == ir.OP_NOT {
        let s = regOf(ref fb, f, f.vArgs[v][0]);
        let k = if narrow(t) { ir.mask(t, -1) } else { -1 };
        if immOk(fb.r32, me.A_XOR, k) { aluI(ref fb, me.A_XOR, d, s, k); } else { aluR(ref fb, me.A_XOR, d, s, constReg(ref fb, k)); }
        return;
    }
    if op == ir.OP_CLZ {
        let s = regOf(ref fb, f, f.vArgs[v][0]);
        emit(ref fb, mir.mk(me.ME_NSAU, 4, mir.regOp(d), mir.regOp(s)));
        return;
    }
    if op == ir.OP_UMULH {
        let x = regOf(ref fb, f, f.vArgs[v][0]);
        let y = regOf(ref fb, f, f.vArgs[v][1]);
        aluR(ref fb, if f.vAuxInt[v] == 1 { me.A_MULH } else { me.A_MULHU }, d, x, y);
        return;
    }
    if op == ir.OP_FADD || op == ir.OP_FSUB || op == ir.OP_FMUL {
        let x = regOf(ref fb, f, f.vArgs[v][0]);
        let y = regOf(ref fb, f, f.vArgs[v][1]);
        var i = mir.mk(me.ME_FALU, 4, mir.regOp(d), mir.regOp(x));
        i.c = mir.regOp(y);
        i.sub = op - ir.OP_FADD;
        emit(ref fb, i);
        return;
    }
    if op == ir.OP_FNEG || op == ir.OP_FABS {
        let x = regOf(ref fb, f, f.vArgs[v][0]);
        var i = mir.mk(me.ME_FUN, 4, mir.regOp(d), mir.regOp(x));
        i.sub = if op == ir.OP_FNEG { me.F_NEG } else { me.F_ABS };
        emit(ref fb, i);
        return;
    }
    if op == ir.OP_SITOFP || op == ir.OP_UITOFP || op == ir.OP_FPTOSI || op == ir.OP_FPTOUI {
        let to = op == ir.OP_SITOFP || op == ir.OP_UITOFP;
        let x = regOf(ref fb, f, f.vArgs[v][0]);
        var i = mir.mk(if to { me.ME_FLOAT } else { me.ME_FTRUNC }, 4, mir.regOp(d), mir.regOp(x));
        i.sub = if op == ir.OP_UITOFP || op == ir.OP_FPTOUI { 1 } else { 0 };
        emit(ref fb, i);
        return;
    }
    if op >= ir.OP_ADD && op <= ir.OP_ASHR {
        arith(ref fb, f, v, op, t, d);
        return;
    }
    panic("esp32: {f.name}: v{v}: {ir.opName(op)} of {ir.typeName(t)}");
}

fn ptrAdd(ref FB fb, view ir.Func f, int d, int p, int x0) {
    let x = through(f, x0);
    if fb.absorb[x0] {
        addx(ref fb, f, d, x0, regOf(ref fb, f, p));
        return;
    }
    if isK(f, x) {
        let q = through(f, p);
        if f.vOp[q] == ir.OP_ALLOCA {
            emit(ref fb, mir.mk(me.ME_LEA, 4, mir.regOp(d), mir.slotOp(fb.slot[q], kOf(f, x))));
            return;
        }
        if f.vOp[q] == ir.OP_GLOBALADDR {
            copy(ref fb, d, symReg(ref fb, f.vSym[q], f.vAuxInt[q] + kOf(f, x)));
            return;
        }
        addImm(ref fb, d, regOf(ref fb, f, p), kOf(f, x));
        return;
    }
    let a = regOf(ref fb, f, p);
    let b = regOf(ref fb, f, x);
    aluR(ref fb, me.A_ADD, d, a, b);
}

fn addx(ref FB fb, view ir.Func f, int d, int s, int y) {
    var i = mir.mk(me.ME_ADDX, 4, mir.regOp(d), mir.regOp(regOf(ref fb, f, f.vArgs[s][0])));
    i.sub = kOf(f, f.vArgs[s][1]);
    i.c = mir.regOp(y);
    emit(ref fb, i);
}

fn arith(ref FB fb, view ir.Func f, int v, int op, int t, int d0) {
    let a = f.vArgs[v][0];
    let b = f.vArgs[v][1];
    let bk = isK(f, through(f, b));
    var d = d0;
    if (op == ir.OP_ADD || op == ir.OP_SUB) && fb.absorb[b] && f.vOp[b] == ir.OP_ZEXT {
        // x + (c ? 1 : 0)
        let c = notFp(ref fb, cmpOf(ref fb, f, f.vArgs[b][0]));
        let x = regOf(ref fb, f, a);
        copy(ref fb, d, x);
        var i = mir.mk1(me.ME_INCCC, 4, mir.regOp(d));
        i.c = mir.regOp(c.x);
        i.d = c.y;
        i.cc = c.cc;
        i.imm = if op == ir.OP_ADD { 1 } else { -1 };
        emit(ref fb, i);
        return;
    }
    if op == ir.OP_ADD && (fb.absorb[a] || fb.absorb[b]) {
        if fb.absorb[a] { addx(ref fb, f, d, a, regOf(ref fb, f, b)); } else { addx(ref fb, f, d, b, regOf(ref fb, f, a)); }
        return;
    }
    let shift = op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR;
    let sg = op == ir.OP_SDIV || op == ir.OP_SREM || op == ir.OP_ASHR;
    let x = if sg { signedReg(ref fb, f, a) } else { regOf(ref fb, f, a) };
    // the bits above a narrow type's that this may set
    let cut = narrow(t) && !(op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR || op == ir.OP_UDIV || op == ir.OP_UREM || op == ir.OP_LSHR);
    if cut { d = gpr(ref fb); }
    let mo = aluOp(op);
    if bk {
        var k = kOf(f, through(f, b));
        if shift { k = k & (ir.bits(t) - 1); }
        if op == ir.OP_SUB && immOk(fb.r32, me.A_ADD, -k) {
            aluI(ref fb, me.A_ADD, d, x, -k);
        } else if op != ir.OP_SUB && immOk(fb.r32, mo, k) {
            if op == ir.OP_AND && fb.r32 == me.R32_XT && k == 0 { li(ref fb, d, 0); } else { aluI(ref fb, mo, d, x, k); }
        } else {
            if sg { k = ir.normInt(t, k); }
            aluR(ref fb, mo, d, x, constReg(ref fb, k));
        }
    } else {
        var y = if sg && !shift { signedReg(ref fb, f, b) } else { regOf(ref fb, f, b) };
        if shift && narrow(t) {
            let m = gpr(ref fb);
            andImm(ref fb, m, y, ir.bits(t) - 1);
            y = m;
        }
        aluR(ref fb, mo, d, x, y);
    }
    if cut { maskTo(ref fb, d0, d, t); }
}

// ---------------------------------------------------------------- calls

fn paramTypes(view ir.Func f, view List<int> args) : List<int> {
    var ts = List<int>();
    for a in args { ref ts.push(f.vType[a]); }
    ts
}

// params moves the arguments from where the caller put them.
fn params(ref FB fb, view ir.Func f) {
    let s = f.sig;
    var from = 0;
    var ng = 0;
    let first = if fb.r32 == me.R32_RV { 10 } else { 2 };
    // a struct result has its address as the last of f's own parameters
    let made = s.cabi && s.retStruct && f.params.len() == s.params.len() + 1 ? f.params.len() - 1 : -1;
    var types = f.params.clone();
    if made >= 0 {
        ref types.pop();
        fb.retSlot = ref fb.mf.newSlot((s.retSize + 7) & -8, 8);
    }
    let ls = abi.classify(fb.r32, types, s, s.params.len(), false);
    // what C passes in a wider register: the value, its register and type
    var List<(int, int, int)> cut = [];
    var dst = List<int>();
    var src = List<int>();
    var later = List<int>();   // values loaded from the stack
    for v in f.paramValues {
        if v < 0 || v >= f.vOp.len() || f.vOp[v] != ir.OP_PARAM { continue; }
        let i = f.vAuxInt[v];
        if i == made {
            if fb.uses[v] > 0 { emit(ref fb, mir.mk(me.ME_LEA, 4, mir.regOp(defOf(ref fb, f, v)), mir.slotOp(fb.retSlot, 0))); }
            continue;
        }
        let l = ls.args[i];
        let t = f.vType[v];
        if l.words > 0 && l.agg {
            // a struct by value: into a slot, whose address the value is
            let sl = ref fb.mf.newSlot(l.words * 4, 8);
            for w in 0..l.words {
                var r = 0;
                if l.reg + w < ls.nregs && l.reg >= 0 {
                    r = first + l.reg + w;
                } else {
                    r = gpr(ref fb);
                    emit(ref fb, mir.mk(me.ME_LOAD, 4, mir.regOp(r), mir.frameOp(mir.F_INARG, stackOff(ls, l, w))));
                }
                emit(ref fb, mir.mk(me.ME_STORE, 4, mir.slotOp(sl, 4 * w), mir.regOp(r)));
            }
            if fb.uses[v] > 0 { emit(ref fb, mir.mk(me.ME_LEA, 4, mir.regOp(defOf(ref fb, f, v)), mir.slotOp(sl, 0))); }
            continue;
        }
        for w in 0..l.words {
            if t != ir.I64 && fb.uses[v] == 0 { continue; }
            let clip = s.cabi && narrow(t);
            let d = if t == ir.F32 || clip { gpr(ref fb) } else if w == 0 { low(ref fb, f, v) } else { high(ref fb, f, v) };
            if clip { ref cut.push((defOf(ref fb, f, v), d, t)); }
            if l.reg >= 0 && l.reg + w < ls.nregs {
                ref dst.push(d);
                ref src.push(first + l.reg + w);
            } else {
                ref later.push(d);
                ref later.push(stackOff(ls, l, w));
            }
            if t == ir.F32 {
                ref later.push(-1 - defOf(ref fb, f, v));
                ref later.push(d);
            }
        }
    }
    for i in 0..dst.len() { copy(ref fb, dst[i], src[i]); }
    var i = 0;
    while i < later.len() {
        if later[i] < 0 {
            emit(ref fb, mir.mk(me.ME_WFR, 4, mir.regOp(-1 - later[i]), mir.regOp(later[i + 1])));
        } else {
            emit(ref fb, mir.mk(me.ME_LOAD, 4, mir.regOp(later[i]), mir.frameOp(mir.F_INARG, later[i + 1])));
        }
        i += 2;
    }
    for (d, r, t) in cut { maskTo(ref fb, d, r, if t == ir.I1 { ir.I8 } else { t }); }
}

// extended is r, an i8 or i16 value of a C signature (bit i of signed), as
// the ABI has it in a register.
fn extended(ref FB fb, int r, int t, int signed, int i) : int {
    if (signed >> i) & 1 == 0 || (t != ir.I8 && t != ir.I16) { return r; }
    let n = if t == ir.I8 { 24 } else { 16 };
    let a = gpr(ref fb);
    let b = gpr(ref fb);
    aluI(ref fb, me.A_SHL, a, r, n);
    aluI(ref fb, me.A_SRA, b, a, n);
    b
}

// stackOff is the offset of word w of argument l in the stack arguments.
fn stackOff(view abi.Layout ls, view abi.Loc l, int w) : int {
    if l.reg >= 0 { l.off + 4 * (w - (ls.nregs - l.reg)) } else { l.off + 4 * w }
}

fn call(ref FB fb, view ir.Func f, int v) {
    let s = f.sigs[f.vSig[v]];
    var args = f.vArgs[v].clone();
    var callee = -1;
    if f.vOp[v] == ir.OP_CALLIND {
        callee = args[0];
        ref args.remove(0);
    }
    var retBuf = -1;
    if s.retStruct && s.cabi {
        retBuf = args[args.len() - 1];
        ref args.pop();
    }
    let ls = abi.classify(fb.r32, paramTypes(f, args), s, s.params.len(), s.variadic);
    let first = 10;   // a0 on RV32; a10, the callee's a2, on Xtensa
    if ls.stack > fb.mf.outArg { fb.mf.outArg = ls.stack; }
    fb.mf.hasCall = true;
    // the words, then the stores, then the moves into registers
    var regs = List<int>();
    var regTo = List<int>();
    for i, a in args {
        let l = ls.args[i];
        let t = f.vType[a];
        if l.byRef {
            // a struct passed as the address of a copy
            let sl = ref fb.mf.newSlot((l.size + 7) & -8, 8);
            copyBytes(ref fb, mir.slotOp(sl, 0), regOf(ref fb, f, a), l.size);
            let r = gpr(ref fb);
            emit(ref fb, mir.mk(me.ME_LEA, 4, mir.regOp(r), mir.slotOp(sl, 0)));
            place(ref fb, ls, l, 0, r, ref regs, ref regTo);
            continue;
        }
        if l.agg {
            let p = regOf(ref fb, f, a);
            for w in 0..l.words {
                let r = gpr(ref fb);
                loadTail(ref fb, r, p, 4 * w, l.size - 4 * w);
                place(ref fb, ls, l, w, r, ref regs, ref regTo);
            }
            continue;
        }
        if t == ir.I64 {
            place(ref fb, ls, l, 0, low(ref fb, f, a), ref regs, ref regTo);
            place(ref fb, ls, l, 1, high(ref fb, f, a), ref regs, ref regTo);
            continue;
        }
        if t == ir.F32 {
            let r = gpr(ref fb);
            let k = through(f, a);
            if f.vOp[k] == ir.OP_CONST {
                copy(ref fb, r, constReg(ref fb, ir.float32Bits(f.vAuxFloat[k])));
            } else {
                emit(ref fb, mir.mk(me.ME_RFR, 4, mir.regOp(r), mir.regOp(regOf(ref fb, f, a))));
            }
            place(ref fb, ls, l, 0, r, ref regs, ref regTo);
            continue;
        }
        let r = regOf(ref fb, f, a);
        place(ref fb, ls, l, 0, if s.cabi && i < s.params.len() { extended(ref fb, r, t, s.signed, i + 1) } else { r }, ref regs, ref regTo);
    }
    var c = mir.mk0(mir.M_CALL, 4);
    if callee >= 0 {
        let k = through(f, callee);
        if f.vOp[k] == ir.OP_FUNCADDR { c.callSym = f.vSym[k]; } else {
            c.b = mir.regOp(regOf(ref fb, f, callee));
        }
    } else {
        c.callSym = f.vSym[v];
    }
    let bufReg = if retBuf >= 0 { regOf(ref fb, f, retBuf) } else { -1 };
    for i in 0..regs.len() {
        copy(ref fb, first + regTo[i], regs[i]);
        ref c.uses.push(first + regTo[i]);
    }
    for r in me.clobbers(fb.r32) { ref c.defs.push(r); }
    emit(ref fb, c);
    // constants held in registers would now cost a kept one
    forget(ref fb);
    if retBuf >= 0 {
        let n = (s.retSize + 3) / 4;
        var rs = List<int>();
        for w in 0..n {
            let r = gpr(ref fb);
            copy(ref fb, r, first + w);
            ref rs.push(r);
        }
        for w in 0..n { storeTail(ref fb, bufReg, 4 * w, rs[w], s.retSize - 4 * w); }
        return;
    }
    let t = f.vType[v];
    if t == ir.VOID || fb.uses[v] == 0 { return; }
    if t == ir.F32 {
        let r = gpr(ref fb);
        copy(ref fb, r, first);
        emit(ref fb, mir.mk(me.ME_WFR, 4, mir.regOp(defOf(ref fb, f, v)), mir.regOp(r)));
        return;
    }
    if t == ir.I64 {
        copy(ref fb, low(ref fb, f, v), first);
        copy(ref fb, high(ref fb, f, v), first + 1);
        return;
    }
    let d = defOf(ref fb, f, v);
    // C leaves the upper bits of a narrow result as the callee's ABI says
    // (sign-extended for a signed one)
    if narrow(t) && s.cabi { maskCopy(ref fb, d, first, t); } else { copy(ref fb, d, first); }
}

fn maskCopy(ref FB fb, int d, int s, int t) {
    let r = gpr(ref fb);
    copy(ref fb, r, s);
    maskTo(ref fb, d, r, if t == ir.I1 { ir.I8 } else { t });
}

// place puts word w of an argument in r where the callee finds it.
fn place(ref FB fb, view abi.Layout ls, view abi.Loc l, int w, int r, ref List<int> regs, ref List<int> to) {
    if l.reg >= 0 && l.reg + w < ls.nregs {
        ref regs.push(r);
        ref to.push(l.reg + w);
        return;
    }
    emit(ref fb, mir.mk(me.ME_STORE, 4, mir.frameOp(mir.F_OUTARG, stackOff(ls, l, w)), mir.regOp(r)));
}

// loadTail loads the word at p + off, or its first n bytes when fewer are
// left of the struct.
fn loadTail(ref FB fb, int d, int p, int off, int n) {
    if n >= 4 {
        emit(ref fb, mir.mk(me.ME_LOAD, 4, mir.regOp(d), mir.memBase(p, off)));
        return;
    }
    let sz = if n >= 2 { 2 } else { 1 };
    if n == sz {
        emit(ref fb, mir.mk(me.ME_LOAD, sz, mir.regOp(d), mir.memBase(p, off)));
        return;
    }
    let a = gpr(ref fb);
    let b = gpr(ref fb);
    let c = gpr(ref fb);
    emit(ref fb, mir.mk(me.ME_LOAD, 2, mir.regOp(a), mir.memBase(p, off)));
    emit(ref fb, mir.mk(me.ME_LOAD, 1, mir.regOp(b), mir.memBase(p, off + 2)));
    aluI(ref fb, me.A_SHL, c, b, 16);
    aluR(ref fb, me.A_OR, d, a, c);
}

fn storeTail(ref FB fb, int p, int off, int r, int n) {
    if n >= 4 {
        emit(ref fb, mir.mk(me.ME_STORE, 4, mir.memBase(p, off), mir.regOp(r)));
        return;
    }
    if n >= 2 { emit(ref fb, mir.mk(me.ME_STORE, 2, mir.memBase(p, off), mir.regOp(r))); }
    if n == 1 { emit(ref fb, mir.mk(me.ME_STORE, 1, mir.memBase(p, off), mir.regOp(r))); }
    if n == 3 {
        let h = gpr(ref fb);
        aluI(ref fb, me.A_SRL, h, r, 16);
        emit(ref fb, mir.mk(me.ME_STORE, 1, mir.memBase(p, off + 2), mir.regOp(h)));
    }
}

fn copyBytes(ref FB fb, view mir.Opnd to, int p0, int n) {
    // a register for each run of offsets the loads reach
    var p = p0;
    var base = 0;
    var i = 0;
    while i < n {
        let sz = if n - i >= 4 { 4 } else if n - i >= 2 { 2 } else { 1 };
        if !reach(fb.r32, i - base, sz) {
            let q = gpr(ref fb);
            addImm(ref fb, q, p, i - base);
            p = q;
            base = i;
        }
        let r = gpr(ref fb);
        emit(ref fb, mir.mk(me.ME_LOAD, sz, mir.regOp(r), mir.memBase(p, i - base)));
        emit(ref fb, mir.mk(me.ME_STORE, sz, mir.withDisp(to, i), mir.regOp(r)));
        i += sz;
    }
}

fn ret(ref FB fb, view ir.Func f, int b) {
    var t = mir.newTerm(mir.T_RET);
    let first = if fb.r32 == me.R32_RV { 10 } else { 2 };
    if fb.retSlot >= 0 {
        let n = (f.sig.retSize + 3) / 4;
        var rs = List<int>();
        for w in 0..n {
            let r = gpr(ref fb);
            emit(ref fb, mir.mk(me.ME_LOAD, 4, mir.regOp(r), mir.slotOp(fb.retSlot, 4 * w)));
            ref rs.push(r);
        }
        for w in 0..n {
            copy(ref fb, first + w, rs[w]);
            ref t.uses.push(first + w);
        }
    } else if f.bControls[b].len() > 0 {
        let c = f.bControls[b][0];
        let ct = f.vType[c];
        if ct == ir.I64 {
            let l = low(ref fb, f, c);
            let h = high(ref fb, f, c);
            copy(ref fb, first, l);
            copy(ref fb, first + 1, h);
            ref t.uses.push(first);
            ref t.uses.push(first + 1);
        } else if ct == ir.F32 {
            let r = gpr(ref fb);
            emit(ref fb, mir.mk(me.ME_RFR, 4, mir.regOp(r), mir.regOp(regOf(ref fb, f, c))));
            copy(ref fb, first, r);
            ref t.uses.push(first);
        } else {
            let r = regOf(ref fb, f, c);
            copy(ref fb, first, if f.sig.cabi { extended(ref fb, r, ct, f.sig.signed, 0) } else { r });
            ref t.uses.push(first);
        }
    }
    fb.mf.bl[fb.cur].term = mem.take(t);
}
