// x86: a small x86-64 machine code assembler (a port of compiler/x86:
// x86.go, asm.go, insts.go). This module holds registers, conditions,
// operands and relocations; asm.bi the assembler with labels and jump
// relaxation; insts.bi the instruction encoders.
//
// Operand sizes are given explicitly in bytes (1, 2, 4 or 8). Registers are
// named by their 64-bit names; the size argument selects the view.

// registers (Go's Reg)
const RAX = 0;
const RCX = 1;
const RDX = 2;
const RBX = 3;
const RSP = 4;
const RBP = 5;
const RSI = 6;
const RDI = 7;
const R8 = 8;
const R9 = 9;
const R10 = 10;
const R11 = 11;
const R12 = 12;
const R13 = 13;
const R14 = 14;
const R15 = 15;
const X0 = 16;
const X1 = 17;
const X2 = 18;
const X3 = 19;
const X4 = 20;
const X5 = 21;
const X6 = 22;
const X7 = 23;
const X8 = 24;
const X9 = 25;
const X10 = 26;
const X11 = 27;
const X12 = 28;
const X13 = 29;
const X14 = 30;
const X15 = 31;
const NOREG = 255;

fn isXMM(int r) : bool { r >= X0 && r <= X15 }
fn isGPR(int r) : bool { r >= 0 && r <= R15 }
fn num(int r) : int { r & 15 }
fn low(int r) : int { r & 7 }
fn hi(int r) : int { (r >> 3) & 1 }

fn regString(int r) : str { regName(r, 8) }

fn gprName(int r, int size) : str {
    let n64 = ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi"];
    let n32 = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"];
    let n16 = ["ax", "cx", "dx", "bx", "sp", "bp", "si", "di"];
    let n8 = ["al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil"];
    if r < 8 {
        if size == 1 { return n8[r]; }
        if size == 2 { return n16[r]; }
        if size == 4 { return n32[r]; }
        return n64[r];
    }
    if size == 1 { return "r{r}b"; }
    if size == 2 { return "r{r}w"; }
    if size == 4 { return "r{r}d"; }
    "r{r}"
}

// regName returns the register name for an operand size in bytes.
fn regName(int r, int size) : str {
    if r == NOREG { return "noreg"; }
    if isXMM(r) { return "xmm{r - X0}"; }
    if r >= 0 && r <= R15 { return gprName(r, size); }
    "reg({r})"
}

// condition codes (the low nibble of Jcc/SETcc/CMOVcc)
const COND_O = 0;
const COND_NO = 1;
const COND_B = 2;
const COND_AE = 3;
const COND_E = 4;
const COND_NE = 5;
const COND_BE = 6;
const COND_A = 7;
const COND_S = 8;
const COND_NS = 9;
const COND_P = 10;
const COND_NP = 11;
const COND_L = 12;
const COND_GE = 13;
const COND_LE = 14;
const COND_G = 15;

fn condString(int c) : str {
    let names = ["o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g"];
    names[c & 15]
}

// invert returns the negated condition.
fn invert(int c) : int { c ^ 1 }

// NOLABEL means "no label".
const NOLABEL = -1;

// Mem is a memory operand: [base + index*scale + disp], or a RIP-relative
// reference to a symbol (sym, optionally through its GOT entry) or a label.
struct Mem {
    int base;
    int index;
    int scale;
    int disp;
    str sym;
    bool got;
    int label;
}

fn isRIP(view Mem m) : bool { m.sym != "" || m.label != NOLABEL }

fn memString(view Mem m) : str {
    if m.sym != "" {
        if m.got { return "[rip+{m.sym}@GOT]"; }
        return "[rip+{m.sym}{signed(m.disp)}]";
    }
    if m.label != NOLABEL { return "[rip+L{m.label}{signed(m.disp)}]"; }
    var s = "[";
    if m.base != NOREG { s = "{s}{regString(m.base)}"; }
    if m.index != NOREG {
        if m.base != NOREG { s = "{s}+"; }
        var sc = m.scale;
        if sc == 0 { sc = 1; }
        s = "{s}{regString(m.index)}*{sc}";
    }
    if m.disp != 0 || (m.base == NOREG && m.index == NOREG) { s = "{s}{signed(m.disp)}"; }
    "{s}]"
}

// signed formats x with an explicit sign (Go's %+d).
fn signed(int x) : str { if x >= 0 { "+{x}" } else { "{x}" } }

// baseDisp returns [base + disp].
fn baseDisp(int base, int disp) : Mem {
    Mem { base: base, index: NOREG, scale: 1, disp: disp, sym: "", got: false, label: NOLABEL }
}

// sib returns [base + index*scale + disp]. base may be NOREG.
fn sib(int base, int index, int scale, int disp) : Mem {
    Mem { base: base, index: index, scale: scale, disp: disp, sym: "", got: false, label: NOLABEL }
}

// ripSym returns [rip + sym + addend].
fn ripSym(str sym, int addend) : Mem {
    Mem { base: NOREG, index: NOREG, scale: 0, disp: addend, sym: sym, got: false, label: NOLABEL }
}

// gotSym returns [rip + GOT(sym)], the GOT slot holding sym's address.
fn gotSym(str sym) : Mem {
    Mem { base: NOREG, index: NOREG, scale: 0, disp: 0, sym: sym, got: true, label: NOLABEL }
}

// ripLabel returns [rip + label + disp].
fn ripLabel(int l, int disp) : Mem {
    Mem { base: NOREG, index: NOREG, scale: 0, disp: disp, sym: "", got: false, label: l }
}

fn noMem() : Mem { Mem { base: 0, index: 0, scale: 0, disp: 0, sym: "", got: false, label: 0 } }

// operand kinds
const K_NONE = 0;
const K_REG = 1;
const K_IMM = 2;
const K_MEM = 3;

// Operand is a register, immediate or memory operand.
struct Operand {
    int kind;
    int reg;
    int imm;
    Mem mem;
}

fn R(int r) : Operand { Operand { kind: K_REG, reg: r, imm: 0, mem: noMem() } }
fn Imm(int x) : Operand { Operand { kind: K_IMM, reg: 0, imm: x, mem: noMem() } }
fn M(view Mem m) : Operand { Operand { kind: K_MEM, reg: 0, imm: 0, mem: m } }

fn operandString(view Operand o) : str {
    if o.kind == K_REG { return regString(o.reg); }
    if o.kind == K_IMM { return "{o.imm}"; }
    if o.kind == K_MEM { return memString(o.mem); }
    "none"
}

// relocation kinds
// REL_PC32: write int32(S + Addend - P) at Off (P = address of Off).
const REL_PC32 = 0;
// REL_GOTPC32: write int32(GOT(S) + Addend - P) at Off.
const REL_GOTPC32 = 1;

// Reloc is a relocation against a symbol, to be resolved by the linker.
struct Reloc {
    int off;
    int kind;
    str sym;
    int addend;
}

fn fitsInt8(int x) : bool { x >= -128 && x <= 127 }
fn fitsInt32(int x) : bool { x >= -2147483648 && x <= 2147483647 }

// toI32 is Go's int64(int32(x)).
fn toI32(int x) : int { ((x & 4294967295) ^ 2147483648) - 2147483648 }
fn toI8(int x) : int { ((x & 255) ^ 128) - 128 }
fn toI16(int x) : int { ((x & 65535) ^ 32768) - 32768 }
