// mesp.ops: the machine IR of the 32-bit targets, RV32 (ESP32-C3, C6, H2)
// and Xtensa (ESP32, ESP32-S3), and their registers.
//
// Both are three-address machines with compare-and-branch instructions, so
// they share these operations: a is the destination (a memory operand for a
// store), b, c and d are sources. Values are 32 bits; narrower integers are
// held zero-extended. M_COPY, M_MOV (the allocator's spills and reloads)
// and M_CALL of mbe.mir are used as well.
//
// Registers: 0..31 are x0..x31 on RV32; on Xtensa 0..15 are a0..a15 of the
// function's window and 16..31 f0..f15. The emitters keep a scratch
// register the allocator never gives out: x31 and x30, or a8, which a call8
// overwrites anyway.

import mbe.mir;

const R32_RV = 1;
const R32_XT = 2;

const XT_F0 = 16;
const XT_SCRATCH = 8;
const RV_ZERO = 0;
const RV_RA = 1;
const RV_SP = 2;
const RV_SCRATCH = 31;
const RV_SCRATCH2 = 30;

const ME_FIRST = 128;
// a = b (sub) c; c is a register or an immediate the machine has
const ME_ALU = 128;
// a = imm
const ME_LI = 129;
// a = the address of symbol b (sym, disp)
const ME_LA = 130;
// a = the address of frame operand b
const ME_LEA = 131;
// a = sz bytes at b, zero-extended (sub 1: sign-extended)
const ME_LOAD = 132;
// sz bytes at a = b
const ME_STORE = 133;
// a = c (cc) d ? 1 : 0, d a register or an immediate; a is not c or d
const ME_SETCC = 134;
// a = b if c (cc) d, else a stays
const ME_SELCC = 135;
// a += imm if c (cc) d
const ME_INCCC = 136;
// a = the leading zeros of b (Xtensa)
const ME_NSAU = 137;
// a = the low sz bytes of b sign-extended
const ME_SEXT = 138;
// a = (b >> imm) & (2^sz2 - 1)
const ME_EXTUI = 139;
// the FPU's: a = b (sub) c; a = f(sub) b; moves between register files;
// i32 to f32 and back (sub 1: unsigned)
const ME_FALU = 140;
const ME_FUN = 141;
const ME_RFR = 142;
const ME_WFR = 143;
const ME_FLOAT = 144;
const ME_FTRUNC = 145;
// a = b (cc) c ? 1 : 0 of two f32
const ME_FSETCC = 146;
// a memory barrier
const ME_FENCE = 147;
// stops the program (an unreachable place reached)
const ME_TRAP = 148;
// a = (b << sub) + c
const ME_ADDX = 149;
// a = the word at b, and that word = d if it was c (Xtensa, and RV32 with
// the A extension)
const ME_CAS = 150;

// ALU operations
const A_ADD = 0;
const A_SUB = 1;
const A_AND = 2;
const A_OR = 3;
const A_XOR = 4;
const A_SHL = 5;
const A_SRL = 6;
const A_SRA = 7;
const A_MUL = 8;
const A_MULHU = 9;
const A_MULH = 10;
const A_DIV = 11;
const A_DIVU = 12;
const A_REM = 13;
const A_REMU = 14;
const A_SLT = 15;
const A_SLTU = 16;

// f32 operations
const F_ADD = 0;
const F_SUB = 1;
const F_MUL = 2;
const F_NEG = 6;
const F_ABS = 1;

// comparisons beyond the IR's predicates: b & c is not 0, or is 0; bit c
// of b is set, or clear
const CC_ANY = 20;
const CC_NONE = 21;
const CC_BIT = 22;
const CC_NOBIT = 23;

fn invertCC(int c) : int {
    match c {
        0 => 1,
        1 => 0,
        2 => 5,
        3 => 4,
        4 => 3,
        5 => 2,
        6 => 9,
        7 => 8,
        8 => 7,
        9 => 6,
        20 => 21,
        21 => 20,
        22 => 23,
        23 => 22,
        _ => c,
    }
}

fn opString(view mir.Inst i) : str {
    let names = ["alu", "li", "la", "lea", "load", "store", "setcc", "selcc", "inccc", "nsau", "sext", "extui", "falu", "fun", "rfr", "wfr", "float", "ftrunc", "fsetcc", "fence", "trap", "addx", "cas"];
    "{names[i.op - ME_FIRST]}.{i.sz}/{i.sub}/{i.cc} {mir.opndString(i.a)}, {mir.opndString(i.b)}, {mir.opndString(i.c)}, {mir.opndString(i.d)} #{i.imm}"
}

// roles of operands a and b, as mir.roles gives them.
fn roles(view mir.Inst i) : int {
    if i.op == ME_SELCC || i.op == ME_INCCC { return mir.ROLE_USEDEF * 4 + mir.ROLE_USE; }
    if i.op == ME_STORE { return mir.ROLE_USE * 4 + mir.ROLE_USE; }
    mir.ROLE_DEF * 4 + mir.ROLE_USE
}

fn spReg(int r32) : int { if r32 == R32_RV { RV_SP } else { 1 } }
fn scratchReg(int r32) : int { if r32 == R32_RV { RV_SCRATCH } else { XT_SCRATCH } }

// fixedReg reports whether r is one the allocator leaves alone.
fn fixedReg(int r32, int r) : bool {
    if r32 == R32_RV { return (r >= 0 && r <= 4) || r == RV_SCRATCH || r == RV_SCRATCH2; }
    r == 0 || r == 1 || r == XT_SCRATCH
}

// colors lists the registers of each class in the order the allocator
// tries them: those a call changes first.
fn colors(int r32) : List<List<int>> {
    var g = List<int>();
    var x = List<int>();
    if r32 == R32_RV {
        for r in [15, 14, 13, 12, 11, 10, 16, 17, 5, 6, 7, 28, 29, 8, 9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27] { ref g.push(r); }
    } else {
        for r in [9, 10, 11, 12, 13, 14, 15, 7, 6, 5, 4, 3, 2] { ref g.push(r); }
        for r in 0..16 { ref x.push(XT_F0 + r); }
    }
    [g, x]
}

// clobbers are the registers a call changes: Xtensa's call8 moves the
// window by 8, so a0..a7 stay, and no f register is kept.
fn clobbers(int r32) : List<int> {
    var r = List<int>();
    if r32 == R32_RV {
        for x in [5, 6, 7, 10, 11, 12, 13, 14, 15, 16, 17, 28, 29] { ref r.push(x); }
    } else {
        for x in 9..32 { ref r.push(x); }
    }
    r
}

// rvSaved reports whether x is an RV32 register a function must keep.
fn rvSaved(int x) : bool { x == 8 || x == 9 || (x >= 18 && x <= 27) }
