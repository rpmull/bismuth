// arm64_mir: the AArch64 machine IR forms (a port of
// compiler/backend/arm64_mir.go). Physical registers: X0..X30 are vregs
// 0..30, SP is 31, V0..V31 are 32..63 and the zero register is 64. X16
// and X17 (IP0, IP1) are the emitter's scratch registers, X18 is the
// platform register (left alone), X29 is always the frame pointer and X30
// the link register; none of these is allocated.
//
// The MA_* opcodes are three-address AArch64 forms: a is the destination
// (or a memory operand for stores), b, c and d are sources. Sizes are in
// bytes: sz 4 selects W / S registers, 8 X / D registers.

import mbe.mir;
import marm64.arm64;
import marm64.neon;

const A64_SP = 31;
const A64_V0 = 32;
const A64_ZR = 64;
const A64_FP = 29;
const A64_LR = 30;

fn a64X(int i) : int { i }
fn a64V(int i) : int { A64_V0 + i }

// a64CallClobbers are the registers a call may change (AAPCS64): X0..X17
// and V0..V7, V16..V31.
fn a64CallClobbers() : List<int> {
    var r = List<int>();
    var i = 0;
    while i <= 17 {
        ref r.push(i);
        i += 1;
    }
    i = 0;
    while i < 32 {
        if i < 8 || i > 15 { ref r.push(a64V(i)); }
        i += 1;
    }
    r
}

// a64CalleeSavedGPR / FPR are preserved across calls: X19..X28, D8..D15.
fn a64CalleeSavedGPR() : List<int> {
    var r = List<int>();
    var i = 19;
    while i <= 28 {
        ref r.push(i);
        i += 1;
    }
    r
}

fn a64CalleeSavedFPR() : List<int> {
    var r = List<int>();
    var i = 8;
    while i <= 15 {
        ref r.push(a64V(i));
        i += 1;
    }
    r
}

// a64Colors is the allocation order by class: caller-saved registers
// first, so that values not live across calls don't cost a save.
fn a64Colors() : List<List<int>> {
    var c0 = List<int>();
    var i = 0;
    while i <= 15 {
        ref c0.push(i);
        i += 1;
    }
    for r in a64CalleeSavedGPR() { ref c0.push(r); }
    var c1 = List<int>();
    i = 0;
    while i < 32 {
        if i < 8 || i > 15 { ref c1.push(a64V(i)); }
        i += 1;
    }
    for r in a64CalleeSavedFPR() { ref c1.push(r); }
    var c = List<List<int>>();
    ref c.push(c0);
    ref c.push(c1);
    c
}

// a64Fallback receives definitions that are never live, by class.
const A64_FALLBACK_GPR = 17;
const A64_FALLBACK_FPR = 63;

const MA_FIRST = 64;
const MA_MOVIMM = 65;  // a(def) = imm (any 64-bit pattern; sz 4 or 8)
const MA_ALU = 66;     // a(def) = b op c; sub = A64_ADD..; c may be a shifted register (sz2 = shift kind + 1, imm = amount)
const MA_MADD = 67;    // a(def) = d ± b*c; sub 0 madd, 1 msub
const MA_MULH = 68;    // a(def) = high 64 bits of b*c; sub 1 signed
const MA_UNARY = 69;   // a(def) = op b; sub = A64_NEG / A64_MVN / A64_CLZ / A64_RBIT / A64_REV
const MA_EXT = 70;     // a(def, sz) = extend low imm bits of b; sub 1 signed
const MA_CMP = 71;     // flags = b ? c; sub = A64_CMP / A64_CMN / A64_TST
const MA_CSET = 72;    // a(def) = cc
const MA_CSEL = 73;    // a(def) = cc ? b : c
const MA_LOAD = 74;    // a(def) = [b]; sz = access size
const MA_STORE = 75;   // [a] = b; sz = access size
const MA_ADDR = 76;    // a(def) = &b
const MA_GOT = 77;     // a(def) = address of b.sym, loaded from the GOT
const MA_FOP = 78;     // a(def) = b op c; sub = insts.FP2 op
const MA_FUN = 79;     // a(def) = op b; sub = insts.FP1 op
const MA_FCVT = 80;    // a(def, sz) = float b of size sz2
const MA_FCMP = 81;    // flags = b ? c (c none: compare with 0)
const MA_ITOF = 82;    // a(def float sz) = int b (sz2); sub 1 signed
const MA_FTOI = 83;    // a(def int sz) = trunc float b (sz2); sub 1 signed
const MA_FMOV = 84;    // a(def) = bits of b in the other register file
const MA_FCONST = 85;  // a(def float) = imm (an FMOV immediate)
const MA_LDAR = 86;    // a(def) = load-acquire [b.base]
const MA_STLR = 87;    // store-release [a.base] = b
const MA_ATOMIC = 88;  // a(def) = old [b.base]; sub = A64_ATOMIC_*
const MA_DMB = 89;     // full barrier
const MA_TRAP = 90;    // brk
// a NEON instruction (neon.bi): sub = neon.V_* op, sz2 = its arrangement
// (neon.ARR_*), imm its immediate; a(def) = b op c, or op b. a is also a
// use for the ops that read their destination (neon.acc), and a or b is
// a general register for the moves between register files.
const MA_VOP = 91;
const MA_LAST = 92;

fn maName(int op) : str {
    let names = ["", "movimm", "alu", "madd", "mulh", "unary", "ext", "cmp", "cset", "csel", "load", "store",
        "addr", "got", "fop", "fun", "fcvt", "fcmp", "itof", "ftoi", "fmov", "fconst", "ldar", "stlr", "atomic", "dmb", "trap", "vop"];
    let i = op - MA_FIRST;
    if i >= 0 && i < 28 { return names[i]; }
    "?"
}

// MA_ALU sub-operations
const A64_ADD = 0;
const A64_SUB = 1;
const A64_AND = 2;
const A64_ORR = 3;
const A64_EOR = 4;
const A64_LSL = 5;
const A64_LSR = 6;
const A64_ASR = 7;
const A64_MUL = 8;
const A64_SDIV = 9;
const A64_UDIV = 10;
// the flag-setting adds and subtracts of carry chains (isel_carry.bi);
// ADDS and SUBS take an immediate c, ADCS and SBCS only registers
const A64_ADDS = 11;
const A64_ADCS = 12;
const A64_SUBS = 13;
const A64_SBCS = 14;

fn aluName(int s) : str {
    let names = ["add", "sub", "and", "orr", "eor", "lsl", "lsr", "asr", "mul", "sdiv", "udiv", "adds", "adcs", "subs", "sbcs"];
    names[s]
}

const A64_NEG = 0;
const A64_MVN = 1;
const A64_CLZ = 2;
const A64_RBIT = 3;
const A64_REV = 4;

const A64_CMP = 0;
const A64_CMN = 1;
const A64_TST = 2;

const A64_ATOMIC_ADD = 0;
const A64_ATOMIC_XCHG = 1;
const A64_ATOMIC_CAS = 2;

// mi makes an AArch64 instruction.
fn mi(int op, int sub, int sz, view mir.Opnd a, view mir.Opnd b, view mir.Opnd c, view mir.Opnd d) : mir.Inst {
    var ins = mir.mk(op, sz, a, b);
    ins.sub = sub;
    ins.c = c;
    ins.d = d;
    ins
}

// shifted makes c of an add, sub, and, orr or eor MA_ALU a shifted
// register operand.
fn shifted(view mir.Inst in0, int s, int amt) : mir.Inst {
    var ins = in0;
    ins.sz2 = s + 1;
    ins.imm = amt;
    ins
}

// hasShift reports whether MA_ALU's register operand c is shifted;
// shiftKind and shiftAmt give the shift.
fn hasShift(view mir.Inst ins) : bool { ins.op == MA_ALU && ins.sz2 != 0 && ins.c.kind == mir.O_REG }
fn shiftKind(view mir.Inst ins) : int { if hasShift(ins) { ins.sz2 - 1 } else { 0 } }
fn shiftAmt(view mir.Inst ins) : int { if hasShift(ins) { ins.imm } else { 0 } }

// a64Roles returns the roles of operands a and b of an AArch64 form as
// ra*4 + rb (c and d are always uses).
fn a64Roles(view mir.Inst ins) : int {
    let op = ins.op;
    if op == MA_CMP || op == MA_FCMP || op == MA_DMB || op == MA_TRAP || op == MA_STORE || op == MA_STLR { return mir.ROLE_USE; }
    if op == MA_VOP && neon.acc(ins.sub) { return mir.ROLE_USEDEF * 4 + mir.ROLE_USE; }
    mir.ROLE_DEF * 4 + mir.ROLE_USE
}

fn a64String(view mir.Inst ins) : str {
    var s = maName(ins.op);
    if ins.op == MA_ALU { s = aluName(ins.sub); } else if ins.op == MA_VOP { s = "{neon.name(ins.sub)}.{neon.arrName(ins.sz2)}"; } else if ins.op == MA_CSET || ins.op == MA_CSEL { s = "{s}.{arm64.condName(ins.cc)}"; }
    s = "{s}.{ins.sz}";
    var k = 0;
    while k < 4 {
        let o = if k == 0 { ins.a } else if k == 1 { ins.b } else if k == 2 { ins.c } else { ins.d };
        if o.kind != mir.O_NONE {
            if k > 0 { s = "{s},"; }
            s = "{s} {opndString(o)}";
        }
        k += 1;
    }
    if ins.op == MA_MOVIMM || ins.op == MA_FCONST || ins.op == MA_EXT || ins.op == MA_VOP { s = "{s} #{ins.imm}"; }
    if hasShift(ins) { s = "{s} {arm64.shiftName(shiftKind(ins))} #{shiftAmt(ins)}"; }
    if ins.op == mir.M_CALL { s = "{s} call"; }
    s
}

fn opndString(view mir.Opnd o) : str {
    if o.kind == mir.O_REG { return regName(o.reg); }
    mir.opndString(o)
}

fn regName(int r) : str {
    if r == A64_ZR { return "%zr"; }
    if r == A64_SP { return "%sp"; }
    if r >= A64_V0 && r < A64_ZR { return "%v{r - A64_V0}"; }
    if r >= 0 && r < A64_SP { return "%x{r}"; }
    mir.vregString(r)
}
