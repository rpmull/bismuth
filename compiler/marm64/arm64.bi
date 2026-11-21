// arm64: encodes AArch64 (A64) machine code (a port of
// compiler/arm64/arm64.go). The functions in insts.bi each return one
// 32-bit instruction word (an int holding the word's bits); Asm (asm.bi)
// collects them with labels for branches and relocations against symbols
// for the linker (ADRP-based PC-relative addressing and GOT loads).
//
// Registers are ints: X0..X30 are 0..30; ZR (the zero register) and SP are
// 31 and 32, distinct so that encoders can check which one an operand
// position accepts (both encode as 31). Vector registers V0..V31 are
// 0..31 in their own (VReg) parameters.

import mir.eval;

const X0 = 0;
const X1 = 1;
const X2 = 2;
const X3 = 3;
const X4 = 4;
const X5 = 5;
const X6 = 6;
const X8 = 8;
const X16 = 16;
const X17 = 17;
const ZR = 31;
const SP = 32;

// Aliases from the procedure call standard.
const IP0 = 16;
const IP1 = 17;
const FP = 29;
const LR = 30;

// enc returns the 5-bit field value of r.
fn enc(int r) : int {
    if r < 0 || r > SP { panic("arm64: bad register {r}"); }
    if r >= ZR { return 31; }
    r
}

// regName returns the register's name at the given size (4: w, 8: x).
fn regName(int r, int sz) : str {
    if r == ZR { return if sz == 8 { "xzr" } else { "wzr" }; }
    if r == SP { return if sz == 8 { "sp" } else { "wsp" }; }
    if sz == 8 { return "x{r}"; }
    "w{r}"
}

fn venc(int v) : int {
    if v < 0 || v > 31 { panic("arm64: bad vector register {v}"); }
    v
}

// vregName returns the scalar name at the given size (2: h, 4: s, 8: d, 16: q).
fn vregName(int v, int sz) : str {
    var p = "";
    if sz == 1 { p = "b"; } else if sz == 2 { p = "h"; } else if sz == 4 { p = "s"; } else if sz == 8 { p = "d"; } else if sz == 16 { p = "q"; }
    "{p}{v}"
}

// condition codes; inverting a condition flips its low bit
const EQ = 0;
const NE = 1;
const HS = 2;
const LO = 3;
const MI = 4;
const PL = 5;
const VS = 6;
const VC = 7;
const HI = 8;
const LS = 9;
const GE = 10;
const LT = 11;
const GT = 12;
const LE = 13;
const AL = 14;
const NV = 15;

fn condName(int c) : str {
    let names = ["eq", "ne", "hs", "lo", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"];
    names[c & 15]
}

fn invert(int c) : int { c ^ 1 }

// shifts of the second register of an arithmetic or logical instruction
const LSL = 0;
const LSR = 1;
const ASR = 2;
const ROR = 3;

fn shiftName(int s) : str {
    let names = ["lsl", "lsr", "asr", "ror"];
    names[s & 3]
}

// extends of a register offset or extended-register add/sub operand
const UXTB = 0;
const UXTH = 1;
const UXTW = 2;
const UXTX = 3;
const SXTB = 4;
const SXTH = 5;
const SXTW = 6;
const SXTX = 7;

const NOLABEL = -1;

// relocation kinds
// REL_ADR_PAGE: ADRP's 21-bit immediate = Page(S+A) - Page(P).
const REL_ADR_PAGE = 0;
// REL_ADD_LO12: ADD's 12-bit immediate = (S+A) & 0xfff.
const REL_ADD_LO12 = 1;
// REL_LDST_LO12: a load/store's scaled 12-bit offset.
const REL_LDST_LO12 = 2;
// REL_GOT_PAGE: ADRP to the page of S's GOT slot.
const REL_GOT_PAGE = 3;
// REL_GOT_LO12: LDR Xt's offset to S's GOT slot (scaled by 8).
const REL_GOT_LO12 = 4;
// REL_CALL26: BL/B's 26-bit word offset to S+A.
const REL_CALL26 = 5;
// REL_CONDBR19: B.cond/CBZ/CBNZ's 19-bit word offset to S+A (from C
// objects).
const REL_CONDBR19 = 6;
// REL_TSTBR14: TBZ/TBNZ's 14-bit word offset to S+A.
const REL_TSTBR14 = 7;
// REL_ADR_LO21: ADR's 21-bit byte offset to S+A.
const REL_ADR_LO21 = 8;

fn relocName(int k) : str {
    let names = ["adr_page", "add_lo12", "ldst_lo12", "got_page", "got_lo12", "call26", "condbr19", "tstbr14", "adr_lo21"];
    names[k]
}

// isGOT reports whether the relocation refers to S's GOT slot rather than S.
fn isGOT(int k) : bool { k == REL_GOT_PAGE || k == REL_GOT_LO12 }

// Reloc is a relocation at byte offset off of the code, to be resolved by
// the linker with apply.
struct Reloc {
    int off;
    int kind;
    str sym;
    int addend;
}

// apply patches the instruction at code[r.off:] for the relocation, where
// P is the instruction's address and S the address of the symbol (or of
// its GOT slot for the GOT kinds). It returns "" or an error.
fn apply(ref List<u8> code, view Reloc r, int P, int S) : str {
    let o = r.off;
    var w = int(code[o]) | (int(code[o + 1]) << 8) | (int(code[o + 2]) << 16) | (int(code[o + 3]) << 24);
    let x = S + r.addend;
    let k = r.kind;
    if k == REL_ADR_PAGE || k == REL_GOT_PAGE {
        var d = (x & -4096) - (P & -4096);
        d = d >> 12;
        if d < -1048576 || d >= 1048576 { return "arm64: ADRP to {r.sym} out of range"; }
        w = (w & ~((3 << 29) | (524287 << 5))) | ((d & 3) << 29) | (((d >> 2) & 524287) << 5);
    } else if k == REL_ADD_LO12 {
        w = (w & ~(4095 << 10)) | ((x & 4095) << 10);
    } else if k == REL_LDST_LO12 || k == REL_GOT_LO12 {
        var size = (w >> 30) & 3;
        if (w & (1 << 26)) != 0 && (w & (1 << 23)) != 0 && size == 0 { size = 4; } // 128-bit SIMD&FP load/store
        let lo = x & 4095;
        if (lo & ((1 << size) - 1)) != 0 { return "arm64: misaligned low-12 offset to {r.sym}"; }
        w = (w & ~(4095 << 10)) | ((lo >> size) << 10);
    } else if k == REL_CALL26 {
        let d = x - P;
        if (d & 3) != 0 || d < -134217728 || d >= 134217728 { return "arm64: branch to {r.sym} out of range"; }
        w = (w & ~67108863) | ((d >> 2) & 67108863);
    } else if k == REL_CONDBR19 {
        let d = x - P;
        if (d & 3) != 0 || d < -1048576 || d >= 1048576 { return "arm64: conditional branch to {r.sym} out of range"; }
        w = (w & ~(524287 << 5)) | (((d >> 2) & 524287) << 5);
    } else if k == REL_TSTBR14 {
        let d = x - P;
        if (d & 3) != 0 || d < -32768 || d >= 32768 { return "arm64: test-and-branch to {r.sym} out of range"; }
        w = (w & ~(16383 << 5)) | (((d >> 2) & 16383) << 5);
    } else if k == REL_ADR_LO21 {
        let d = x - P;
        if d < -1048576 || d >= 1048576 { return "arm64: ADR to {r.sym} out of range"; }
        w = (w & ~((3 << 29) | (524287 << 5))) | ((d & 3) << 29) | (((d >> 2) & 524287) << 5);
    } else {
        return "arm64: unknown relocation kind {k}";
    }
    code[o] = u8(w & 255);
    code[o + 1] = u8((w >> 8) & 255);
    code[o + 2] = u8((w >> 16) & 255);
    code[o + 3] = u8((w >> 24) & 255);
    ""
}

// lz64 counts leading zero bits (64 for 0).
fn lz64(int x) : int {
    if x == 0 { return 64; }
    var n = 0;
    var y = x;
    while y > 0 {
        y = y << 1;
        n += 1;
    }
    n
}

fn tz64(int x) : int { eval.tz64(x) }
