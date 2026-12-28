// mir: the machine IR (a port of compiler/backend/mir.go): a list of
// instructions over virtual registers, grouped into blocks. Instruction
// selection produces it, the register allocator assigns physical
// registers (rewriting spills), and the emitter turns it into machine
// code. The AArch64 forms of the Go backend are not ported.
//
// Register numbering: 0..71 are physical registers and 72.. are virtual.
// On x86-64, 0..15 are the GPRs (x86.RAX..R15) and 16..31 the XMM
// registers.
//
// Representation: an MFunc owns its blocks (bl, named by handle; Go's
// *mblock) and lists them in layout order in blocks; a block's id is its
// layout index. Instructions are values in their block's list; each has
// an id unique in the function (Go's *inst identity, used by debug
// information).

import util;
import mir.ir;
import mx86.x86;
import mx86.insts;
import mbe.arm64_mir;
import mesp.ops as me;

const NOREG = -1;
const FIRST_VIRT = 72;
const R_RAX = 0;
const R_RCX = 1;
const R_RDX = 2;
const R_RSP = 4;
const R_RBP = 5;
const R_RSI = 6;
const R_RDI = 7;
const R_R8 = 8;
const R_R9 = 9;
const R_XMM0 = 16;

fn isPhys(int r) : bool { r >= 0 && r < FIRST_VIRT }

// register classes
const CLS_GPR = 0;
const CLS_XMM = 1;

fn intArgReg(int i) : int {
    let rs = [R_RDI, R_RSI, R_RDX, R_RCX, R_R8, R_R9];
    rs[i]
}

fn xmmReg(int i) : int { x86.X0 + i }

// callerSaved lists registers clobbered by a call (SysV).
fn callerSaved() : List<int> {
    var r = List<int>();
    for x in [R_RAX, R_RCX, R_RDX, R_RSI, R_RDI, R_R8, R_R9, x86.R10, x86.R11] { ref r.push(x); }
    var i = 0;
    while i < 16 {
        ref r.push(xmmReg(i));
        i += 1;
    }
    r
}

fn calleeSavedGPR() : List<int> {
    var r = List<int>();
    for x in [x86.RBX, x86.RBP, x86.R12, x86.R13, x86.R14, x86.R15] { ref r.push(x); }
    r
}

// operand kinds
const O_NONE = 0;
const O_REG = 1;
const O_IMM = 2;
const O_MEM = 3;

// frame kinds
const F_NONE = 0;
const F_SLOT = 1;
const F_INARG = 2;
const F_OUTARG = 3;

// Opnd is a MIR operand.
struct Opnd {
    int kind;
    int reg;
    int imm;
    int base;
    int index;
    int scale;
    int disp;
    int frame;
    int slot;
    str sym;
    bool got;
    bool hasLabel;
    int label;
}

fn noOp() : Opnd {
    Opnd { kind: O_NONE, reg: 0, imm: 0, base: 0, index: 0, scale: 0, disp: 0, frame: F_NONE, slot: 0, sym: "", got: false, hasLabel: false, label: 0 }
}

fn regOp(int r) : Opnd {
    Opnd { kind: O_REG, reg: r, imm: 0, base: NOREG, index: NOREG, scale: 0, disp: 0, frame: F_NONE, slot: 0, sym: "", got: false, hasLabel: false, label: 0 }
}

fn immOp(int x) : Opnd {
    Opnd { kind: O_IMM, reg: NOREG, imm: x, base: NOREG, index: NOREG, scale: 0, disp: 0, frame: F_NONE, slot: 0, sym: "", got: false, hasLabel: false, label: 0 }
}

fn memOp() : Opnd {
    Opnd { kind: O_MEM, reg: NOREG, imm: 0, base: NOREG, index: NOREG, scale: 1, disp: 0, frame: F_NONE, slot: 0, sym: "", got: false, hasLabel: false, label: 0 }
}

fn memBase(int b, int disp) : Opnd {
    var o = memOp();
    o.base = b;
    o.disp = disp;
    o
}

fn slotOp(int slot, int disp) : Opnd {
    var o = memOp();
    o.frame = F_SLOT;
    o.slot = slot;
    o.disp = disp;
    o
}

fn frameOp(int k, int disp) : Opnd {
    var o = memOp();
    o.frame = k;
    o.disp = disp;
    o
}

fn symOp(str sym, int disp) : Opnd {
    var o = memOp();
    o.sym = sym;
    o.disp = disp;
    o
}

fn gotOp(str sym) : Opnd {
    var o = memOp();
    o.sym = sym;
    o.got = true;
    o
}

fn labelOp(int l) : Opnd {
    var o = memOp();
    o.hasLabel = true;
    o.label = l;
    o
}

// withDisp returns a copy of a memory operand displaced by d bytes.
fn withDisp(view Opnd o, int d) : Opnd {
    var r = o;
    r.disp += d;
    r
}

fn opndString(view Opnd o) : str {
    if o.kind == O_REG { return vregString(o.reg); }
    if o.kind == O_IMM { return "{o.imm}"; }
    if o.kind == O_MEM {
        var parts = List<str>();
        if o.sym != "" && o.got { ref parts.push("{o.sym}@GOT"); } else if o.sym != "" { ref parts.push(o.sym); } else if o.hasLabel { ref parts.push("L{o.label}"); }
        if o.frame == F_SLOT { ref parts.push("slot{o.slot}"); } else if o.frame == F_INARG { ref parts.push("inarg"); } else if o.frame == F_OUTARG { ref parts.push("outarg"); }
        if o.base != NOREG { ref parts.push(vregString(o.base)); }
        if o.index != NOREG { ref parts.push("{vregString(o.index)}*{o.scale}"); }
        var sb = StrBuf.new();
        ref sb.write("[");
        var i = 0;
        while i < parts.len() {
            if i > 0 { ref sb.write("+"); }
            ref sb.write(parts[i]);
            i += 1;
        }
        if o.disp != 0 { ref sb.write(x86.signed(o.disp)); }
        ref sb.write("]");
        return sb.str();
    }
    "_"
}

fn vregString(int r) : str {
    if r == NOREG { return "noreg"; }
    if isPhys(r) { return "%{x86.regString(r)}"; }
    "v{r}"
}

fn vregsString(view List<int> rs) : str {
    var sb = StrBuf.new();
    ref sb.write("[");
    var i = 0;
    while i < rs.len() {
        if i > 0 { ref sb.write(" "); }
        ref sb.write(vregString(rs[i]));
        i += 1;
    }
    ref sb.write("]");
    sb.str()
}

// machine ops
const M_COPY = 0;
const M_MOV = 1;
const M_ZERO = 2;
const M_MOVZX = 3;
const M_MOVSX = 4;
const M_LEA = 5;
const M_ALU = 6;
const M_TEST = 7;
const M_IMUL2 = 8;
const M_IMUL3 = 9;
const M_SHIFT = 10;
const M_UNARY = 11;
const M_CQO = 12;
const M_SETCC = 13;
const M_CMOV = 14;
const M_SSE = 15;
const M_SSEDEF = 16;
const M_CMPS = 17;
const M_CVTSI2S = 18;
const M_CVTTS2SI = 19;
const M_CALL = 20;
const M_XADD = 21;
const M_XCHG = 22;
const M_CMPXCHG = 23;
const M_MFENCE = 24;
const M_REPMOVSB = 25;
const M_REPSTOSB = 26;
const M_UD2 = 27;
// SSE operations with an imm8 (in imm): M_SSEI's destination is also a
// source (shufps, cmpps), M_SSEIDEF's is only written (pshufd)
const M_SSEI = 28;
const M_SSEIDEF = 29;
// a VEX-encoded (AVX, AVX2) operation, insts.vex's op in sse, of length sz
// (16 or 32 bytes): a = b op c, or a = op c (VEX_UNARY, b unused), with
// imm for the ops that take an imm8; a is only written, c may be memory
// (but for the VEX_EXT shifts)
const M_VEX = 30;
// cpuid (uses rax, rcx; defines rax, rbx, rcx, rdx) and xgetbv (uses rcx;
// defines rax, rdx)
const M_CPUID = 31;
const M_XGETBV = 32;
// bsr (sub 1) or bsf (sub 0): a = the index of b's highest or lowest one
// bit, ZF = (b == 0); bswap: a's bytes reversed
const M_BITSCAN = 33;
const M_BSWAP = 34;
// rax = rax bytes (rounded up to 16) taken off the stack: the stack
// pointer moves down, so the function addresses its slots from the frame
// pointer (MFunc.dynStack)
const M_STACKALLOC = 35;

fn mopName(int op) : str {
    let names = ["copy", "mov", "zero", "movzx", "movsx", "lea", "alu", "test", "imul2", "imul3",
        "shift", "unary", "cqo", "setcc", "cmov", "sse", "ssedef", "cmps", "cvtsi2s", "cvtts2si", "call",
        "xadd", "xchg", "cmpxchg", "mfence", "rep movsb", "rep stosb", "ud2", "ssei", "sseidef", "vex", "cpuid", "xgetbv", "bitscan", "bswap", "stackalloc"];
    names[op]
}

// Inst is a machine instruction (Go's inst; the AArch64 operands c and d
// are not ported).
struct Inst {
    int id;
    int op;
    int sz;
    int sz2;
    int sub;
    int cc;
    int sse;
    Opnd a;
    Opnd b;
    int imm;
    // c, d: further source operands of AArch64 instructions (always uses)
    Opnd c;
    Opnd d;
    str callSym;
    bool callGOT;
    int callLabel;
    bool callDirect;
    List<int> uses;
    List<int> defs;
    bool early;
    int pos;
}

// mk makes an instruction with the given op, size and operands (the
// other fields zero; the id is set when it is placed).
fn mk(int op, int sz, view Opnd a, view Opnd b) : Inst {
    Inst {
        id: -1, op: op, sz: sz, sz2: 0, sub: 0, cc: 0, sse: 0, a: a, b: b, imm: 0, c: noOp(), d: noOp(), callSym: "", callGOT: false, callLabel: 0,
        callDirect: false, uses: List<int>(), defs: List<int>(), early: false, pos: 0,
    }
}

fn mk0(int op, int sz) : Inst { mk(op, sz, noOp(), noOp()) }
fn mk1(int op, int sz, view Opnd a) : Inst { mk(op, sz, a, noOp()) }

fn instString(view Inst ins) : str {
    if ins.op >= me.ME_FIRST { return me.opString(ins); }
    if ins.op >= arm64_mir.MA_FIRST { return arm64_mir.a64String(ins); }
    var s = mopName(ins.op);
    if ins.op == M_ALU { s = insts.aluName(ins.sub); } else if ins.op == M_VEX { s = insts.vexName(ins.sse); } else if ins.op == M_SSE || ins.op == M_SSEDEF || ins.op == M_SSEI || ins.op == M_SSEIDEF { s = insts.sseName(ins.sse); } else if ins.op == M_SETCC || ins.op == M_CMOV { s = "{s}{x86.condString(ins.cc)}"; }
    s = "{s}.{ins.sz}";
    if ins.a.kind != O_NONE { s = "{s} {opndString(ins.a)}"; }
    if ins.b.kind != O_NONE { s = "{s}, {opndString(ins.b)}"; }
    if ins.op == M_VEX && ins.c.kind != O_NONE { s = "{s}, {opndString(ins.c)}"; }
    if ins.op == M_IMUL3 || ins.op == M_CMPS || ins.op == M_SSEI || ins.op == M_SSEIDEF || (ins.op == M_VEX && ins.sse & insts.VEX_IMM8 != 0) { s = "{s}, {ins.imm}"; }
    if ins.op == M_CALL {
        if ins.callDirect { s = "{s} L{ins.callLabel}"; } else if ins.callSym != "" { s = "{s} {ins.callSym}"; }
    }
    if ins.uses.len() > 0 { s = "{s} uses{vregsString(ins.uses)}"; }
    if ins.defs.len() > 0 && ins.op != M_CALL { s = "{s} defs{vregsString(ins.defs)}"; }
    s
}

// operand roles
const ROLE_USE = 1;
const ROLE_DEF = 2;
const ROLE_USEDEF = 3;

// roles returns the roles of operands a and b as ra*4 + rb. Memory
// operands always only use their address registers.
fn roles(view Inst ins) : int {
    let op = ins.op;
    if op >= me.ME_FIRST { return me.roles(ins); }
    if op >= arm64_mir.MA_FIRST { return arm64_mir.a64Roles(ins); }
    if op == M_COPY || op == M_MOV || op == M_ZERO || op == M_MOVZX || op == M_MOVSX || op == M_LEA || op == M_IMUL3 || op == M_SETCC || op == M_SSEDEF || op == M_SSEIDEF || op == M_CVTSI2S || op == M_CVTTS2SI || op == M_VEX || op == M_BITSCAN {
        return ROLE_DEF * 4 + ROLE_USE;
    }
    if op == M_BSWAP { return ROLE_USEDEF * 4; }
    if op == M_ALU {
        if ins.sub == insts.CMP { return ROLE_USE * 4 + ROLE_USE; }
        return ROLE_USEDEF * 4 + ROLE_USE;
    }
    if op == M_TEST { return ROLE_USE * 4 + ROLE_USE; }
    if op == M_IMUL2 || op == M_CMOV || op == M_CMPS || op == M_SHIFT || op == M_SSEI { return ROLE_USEDEF * 4 + ROLE_USE; }
    if op == M_UNARY {
        if ins.sub == insts.NOT || ins.sub == insts.NEG { return ROLE_USEDEF * 4; }
        return ROLE_USE;
    }
    if op == M_SSE {
        if ins.sse == insts.UCOMISS || ins.sse == insts.UCOMISD { return ROLE_USE * 4 + ROLE_USE; }
        return ROLE_USEDEF * 4 + ROLE_USE;
    }
    if op == M_CALL { return ROLE_USE; }
    if op == M_XADD || op == M_XCHG { return ROLE_USE * 4 + ROLE_USEDEF; }
    if op == M_CMPXCHG { return ROLE_USE * 4 + ROLE_USE; }
    0
}

// Register references of an instruction, in Go's visitRegs order, are
// named by slot codes: 0..2 are a's reg, base and index, 3..5 b's, and
// 8 + 2i / 9 + 2i uses[i] / defs[i]; -10..-12 and -13..-15 are c's and
// d's (AArch64 operands, always uses). regRefs returns the (slot, role)
// pairs flattened.
fn opndRefs(view Opnd o, int role, int base, ref List<int> out) {
    if o.kind == O_REG {
        if role != 0 && o.reg != NOREG {
            ref out.push(base);
            ref out.push(role);
        }
    } else if o.kind == O_MEM {
        if o.base != NOREG {
            ref out.push(base + 1);
            ref out.push(ROLE_USE);
        }
        if o.index != NOREG {
            ref out.push(base + 2);
            ref out.push(ROLE_USE);
        }
    }
}

fn regRefs(view Inst ins) : List<int> {
    var out = List<int>();
    let r = roles(ins);
    opndRefs(ins.a, r / 4, 0, ref out);
    opndRefs(ins.b, r % 4, 3, ref out);
    opndRefs(ins.c, ROLE_USE, -10, ref out);
    opndRefs(ins.d, ROLE_USE, -13, ref out);
    var i = 0;
    while i < ins.uses.len() {
        ref out.push(8 + 2 * i);
        ref out.push(ROLE_USE);
        i += 1;
    }
    i = 0;
    while i < ins.defs.len() {
        ref out.push(9 + 2 * i);
        ref out.push(ROLE_DEF);
        i += 1;
    }
    out
}

fn getReg(view Inst ins, int slot) : int {
    if slot == 0 { return ins.a.reg; }
    if slot == 1 { return ins.a.base; }
    if slot == 2 { return ins.a.index; }
    if slot == 3 { return ins.b.reg; }
    if slot == 4 { return ins.b.base; }
    if slot == 5 { return ins.b.index; }
    if slot == -10 { return ins.c.reg; }
    if slot == -9 { return ins.c.base; }
    if slot == -8 { return ins.c.index; }
    if slot == -13 { return ins.d.reg; }
    if slot == -12 { return ins.d.base; }
    if slot == -11 { return ins.d.index; }
    if slot % 2 == 0 { return ins.uses[(slot - 8) / 2]; }
    ins.defs[(slot - 9) / 2]
}

fn setReg(ref Inst ins, int slot, int r) {
    if slot == 0 { ins.a.reg = r; }
    else if slot == 1 { ins.a.base = r; }
    else if slot == 2 { ins.a.index = r; }
    else if slot == 3 { ins.b.reg = r; }
    else if slot == 4 { ins.b.base = r; }
    else if slot == 5 { ins.b.index = r; }
    else if slot == -10 { ins.c.reg = r; }
    else if slot == -9 { ins.c.base = r; }
    else if slot == -8 { ins.c.index = r; }
    else if slot == -13 { ins.d.reg = r; }
    else if slot == -12 { ins.d.base = r; }
    else if slot == -11 { ins.d.index = r; }
    else if slot % 2 == 0 { ins.uses[(slot - 8) / 2] = r; }
    else { ins.defs[(slot - 9) / 2] = r; }
}

// terminator kinds
const T_JMP = 0;
const T_BR = 1;
const T_SWITCH = 2;
const T_RET = 3;
const T_UNREACHABLE = 4;

// condition modes
const C_SINGLE = 0;
const C_AND = 1;
const C_OR = 2;

// Cond is a branch condition made of one or two condition codes (Go's
// condExpr).
struct Cond {
    int mode;
    int c1;
    int c2;
}

fn cond1(int c) : Cond { Cond { mode: C_SINGLE, c1: c, c2: 0 } }

fn invertCond(view Cond c) : Cond {
    if c.mode == C_AND { return Cond { mode: C_OR, c1: x86.invert(c.c1), c2: x86.invert(c.c2) }; }
    if c.mode == C_OR { return Cond { mode: C_AND, c1: x86.invert(c.c1), c2: x86.invert(c.c2) }; }
    Cond { mode: C_SINGLE, c1: x86.invert(c.c1), c2: 0 }
}

// Term is a block terminator. succs are block handles.
struct Term {
    int pos;
    int kind;
    Cond cond;
    List<int> succs;
    int reg;
    int sz;
    List<int> vals;
    int t1;
    int t2;
    List<int> uses;
    // T_SWITCH: reg is 0 from this bit on (64: not known)
    int zero;
    // T_SWITCH: the block whose jump table this one uses too (-1: its own;
    // see dispatch.bi)
    int table;
}

fn newTerm(int kind) : Term {
    Term { pos: 0, kind: kind, cond: cond1(0), succs: List<int>(), reg: NOREG, sz: 0, vals: List<int>(), t1: NOREG, t2: NOREG, uses: List<int>(), zero: 64, table: -1 }
}

fn jmpTerm(int s) : Term {
    var t = newTerm(T_JMP);
    ref t.succs.push(s);
    t
}

// term register references: slot 0 reg, 1 t1, 2 t2, 3 + i uses[i]
fn termRefs(view Term t) : List<int> {
    var out = List<int>();
    if t.kind == T_SWITCH {
        for x in [0, ROLE_USE, 1, ROLE_DEF, 2, ROLE_DEF] { ref out.push(x); }
    } else if t.kind == T_RET {
        var i = 0;
        while i < t.uses.len() {
            ref out.push(3 + i);
            ref out.push(ROLE_USE);
            i += 1;
        }
    } else if t.kind == T_BR && t.reg != NOREG {
        // the 32-bit targets' compare and branch (mesp.isel)
        for x in [0, ROLE_USE] { ref out.push(x); }
        if t.t1 != NOREG { for x in [1, ROLE_USE] { ref out.push(x); } }
    }
    out
}

fn getTermReg(view Term t, int slot) : int {
    if slot == 0 { return t.reg; }
    if slot == 1 { return t.t1; }
    if slot == 2 { return t.t2; }
    t.uses[slot - 3]
}

fn setTermReg(ref Term t, int slot, int r) {
    if slot == 0 { t.reg = r; } else if slot == 1 { t.t1 = r; } else if slot == 2 { t.t2 = r; } else { t.uses[slot - 3] = r; }
}

struct MBlock {
    int id;
    List<Inst> insts;
    Term term;
    List<int> preds;
    int depth;
    int label;
    str name;
}

fn newMBlock(int id, str name) : MBlock {
    MBlock { id: id, insts: List<Inst>(), term: newTerm(T_UNREACHABLE), preds: List<int>(), depth: 0, label: 0, name: name }
}

struct MFunc {
    str name;
    List<int> blocks;
    List<MBlock> bl;
    List<int> cls;
    List<bool> noSpill;
    // wide: the register holds a vector (spilled to a 16-byte slot; ymm: a
    // 32-byte one, an AVX2 I32X8)
    List<bool> wide;
    List<bool> ymm;
    // avx: the function has ymm values, so its vector copies and zeroings
    // are VEX-encoded (they keep or clear the whole ymm register) and it
    // runs vzeroupper before calls and returns
    bool avx;
    List<int> slotSize;
    List<int> slotAlign;
    List<int> slotOff;
    int outArg;
    bool hasCall;
    // dynStack: the function moves its stack pointer after the prologue
    // (M_STACKALLOC): it keeps a frame pointer, addresses its slots from
    // it and restores the stack pointer from it
    bool dynStack = false;
    // where the slots are then, set by layoutFrame: slot offset o is at
    // dynBase + dynOff + o
    int dynBase = -1;
    int dynOff = 0;
    int raRounds;
    bool winCallee;
    bool arm64;
    // r32: a 32-bit target (mesp.ops: R32_RV or R32_XT; 0 for none), whose
    // registers spill to 4-byte slots
    int r32 = 0;
    int sp;
    int nextInst;
    // debug information: spill slots of registers the variable tracker
    // follows (-1 for none), filled by rewriteSpills when tracking
    bool trackSpills;
    util.IntMap spill;
    // shareSpills: spill slots of registers never live together share
    // space (regalloc.shareSpillSlots); spillSlots are the slots
    // rewriteSpills made
    bool shareSpills;
    List<int> spillSlots;
    // denseLiveWords: the largest liveness kept as bits (backend.Options)
    int denseLiveWords = 4194304;
}

fn newMfunc(str name, bool arm64) : MFunc {
    var mf = MFunc {
        name: name, blocks: List<int>(), bl: List<MBlock>(), cls: List<int>(), noSpill: List<bool>(), wide: List<bool>(), ymm: List<bool>(), avx: false,
        slotSize: List<int>(), slotAlign: List<int>(), slotOff: List<int>(), outArg: 0, hasCall: false, raRounds: 0,
        winCallee: false, arm64: arm64, sp: R_RSP, nextInst: 0, trackSpills: false, spill: util.IntMap.new(), shareSpills: false, spillSlots: List<int>(),
    };
    if arm64 { mf.sp = arm64_mir.A64_SP; }
    var i = 0;
    while i < FIRST_VIRT {
        var c = CLS_GPR;
        if (arm64 && i >= arm64_mir.A64_V0 && i < arm64_mir.A64_ZR) || (!arm64 && i >= 16 && i < 32) { c = CLS_XMM; }
        ref mf.cls.push(c);
        ref mf.noSpill.push(true);
        ref mf.wide.push(false);
        ref mf.ymm.push(false);
        i += 1;
    }
    mf
}

// newMfunc32 is newMfunc for a 32-bit target.
fn newMfunc32(str name, int r32) : MFunc {
    var mf = newMfunc(name, false);
    mf.r32 = r32;
    mf.sp = me.spReg(r32);
    for r in 0..32 { mf.cls[r] = if r32 == me.R32_XT && r >= me.XT_F0 { CLS_XMM } else { CLS_GPR }; }
    mf
}

impl MFunc {
    fn newVreg(ref self, int c) : int {
        let r = self.cls.len();
        ref self.cls.push(c);
        ref self.noSpill.push(false);
        ref self.wide.push(false);
        ref self.ymm.push(false);
        r
    }

    // newWide makes an XMM register that holds a vector.
    fn newWide(ref self) : int {
        let r = ref self.newVreg(CLS_XMM);
        self.wide[r] = true;
        r
    }

    // newYmm makes an XMM register that holds a 32-byte vector (a ymm
    // register).
    fn newYmm(ref self) : int {
        let r = ref self.newWide();
        self.ymm[r] = true;
        r
    }

    // newLike makes a register of r's class and width.
    fn newLike(ref self, int r) : int {
        let n = ref self.newVreg(self.cls[r]);
        self.wide[n] = self.wide[r];
        self.ymm[n] = self.ymm[r];
        n
    }

    fn classOf(view self, int r) : int { self.cls[r] }

    fn maxAlign(view self) : int {
        var m = 1;
        for a in self.slotAlign {
            if a > m { m = a; }
        }
        m
    }

    fn newSlot(ref self, int size, int align0) : int {
        var align = align0;
        if align < 1 { align = 1; }
        ref self.slotSize.push(size);
        ref self.slotAlign.push(align);
        ref self.slotOff.push(0);
        self.slotSize.len() - 1
    }

    // newBlockH adds a block (not in the layout) and returns its handle.
    fn newBlockH(ref self, int id, str name) : int {
        ref self.bl.push(newMBlock(id, name));
        self.bl.len() - 1
    }

    fn newInstId(ref self) : int {
        self.nextInst += 1;
        self.nextInst - 1
    }

    // fixedReg reports whether r is a register the allocator leaves alone.
    fn fixedReg(view self, int r) : bool { r == self.sp || (self.arm64 && r == arm64_mir.A64_ZR) || (self.r32 != 0 && me.fixedReg(self.r32, r)) }

    fn succs(view self, int h) : List<int> { self.bl[h].term.succs }

    fn toString(view self) : str {
        var sb = StrBuf.new();
        ref sb.write("mfunc {self.name}:\n");
        for h in self.blocks {
            let b = self.bl[h];
            ref sb.write("B{b.id} ({b.name}) depth={b.depth}:\n");
            for ins in b.insts {
                ref sb.write("    {instString(ins)}\n");
            }
            let t = b.term;
            var succ = StrBuf.new();
            ref succ.write("[");
            var i = 0;
            while i < t.succs.len() {
                if i > 0 { ref succ.write(" "); }
                ref succ.write("B{self.bl[t.succs[i]].id}");
                i += 1;
            }
            ref succ.write("]");
            let ss = succ.str();
            if t.kind == T_JMP {
                ref sb.write("    jmp {ss}\n");
            } else if t.kind == T_BR {
                ref sb.write("    br {t.cond.mode} {x86.condString(t.cond.c1)}/{x86.condString(t.cond.c2)} {ss}\n");
            } else if t.kind == T_SWITCH {
                var vs = StrBuf.new();
                ref vs.write("[");
                i = 0;
                while i < t.vals.len() {
                    if i > 0 { ref vs.write(" "); }
                    ref vs.write("{t.vals[i]}");
                    i += 1;
                }
                ref vs.write("]");
                ref sb.write("    switch {vregString(t.reg)} {vs.str()} {ss}\n");
            } else if t.kind == T_RET {
                ref sb.write("    ret {vregsString(t.uses)}\n");
            } else {
                ref sb.write("    unreachable\n");
            }
        }
        sb.str()
    }
}
