// insts: the A64 instruction encoders (a port of compiler/arm64/insts.go).
// Every function returns one instruction word. Size arguments (sz) are in
// bytes: 4 selects the 32-bit (W) form, 8 the 64-bit (X) form. Operands
// that do not fit an encoding panic; callers check with the can* helpers
// first.

import mir.eval;
import marm64.arm64;

fn sf(int sz) : int {
    if sz == 4 { return 0; }
    if sz == 8 { return 1 << 31; }
    panic("arm64: bad operand size {sz}");
    0
}

// noSP panics if r is SP (a position that encodes the zero register).
fn noSP(int r) : int {
    if r == arm64.SP { panic("arm64: sp is not valid here"); }
    arm64.enc(r)
}

// noZR panics if r is the zero register (a position that encodes SP).
fn noZR(int r) : int {
    if r == arm64.ZR { panic("arm64: zero register is not valid here"); }
    arm64.enc(r)
}

// num returns the 5-bit register number of r (31 for ZR and SP).
fn num(int r) : int { arm64.enc(r) }

// vnum returns the 5-bit register number of vector register v.
fn vnum(int v) : int { arm64.venc(v) }

// ---------------------------------------------------------------------------
// Arithmetic

const ADD = 0;
const ADDS = 1;
const SUB = 2;
const SUBS = 3;

fn setsFlags(int op) : bool { op == ADDS || op == SUBS }

// canAddImm reports whether x is an ADD/SUB immediate (12 bits, optionally
// shifted left by 12).
fn canAddImm(int x) : bool { x >= 0 && (x < 4096 || ((x & 4095) == 0 && x < 16777216)) }

// addImm encodes ADD/ADDS/SUB/SUBS rd, rn, #imm.
fn addImm(int op, int sz, int rd, int rn, int imm0) : int {
    if !canAddImm(imm0) { panic("arm64: add/sub immediate {imm0} out of range"); }
    var imm = imm0;
    var sh = 0;
    if imm >= 4096 {
        sh = 1 << 22;
        imm = imm >> 12;
    }
    var d = 0;
    if setsFlags(op) { d = noSP(rd); } else { d = noZR(rd); }
    sf(sz) | (op << 29) | 0x11000000 | sh | (imm << 10) | (noZR(rn) << 5) | d
}

// addReg encodes ADD/ADDS/SUB/SUBS rd, rn, rm{, shift #amt}.
fn addReg(int op, int sz, int rd, int rn, int rm, int s, int amt) : int {
    if s == arm64.ROR || amt >= sz * 8 { panic("arm64: bad add/sub shift"); }
    sf(sz) | (op << 29) | 0x0b000000 | (s << 22) | (noSP(rm) << 16) | (amt << 10) | (noSP(rn) << 5) | noSP(rd)
}

// addExt encodes ADD/ADDS/SUB/SUBS rd, rn, rm, ext #amt.
fn addExt(int op, int sz, int rd, int rn, int rm, int e, int amt) : int {
    if amt > 4 { panic("arm64: bad extend amount"); }
    var d = 0;
    if setsFlags(op) { d = noSP(rd); } else { d = noZR(rd); }
    sf(sz) | (op << 29) | 0x0b200000 | (noSP(rm) << 16) | (e << 13) | (amt << 10) | (noZR(rn) << 5) | d
}

// logical ops; the odd ones negate the second operand
const AND = 0;
const BIC = 1;
const ORR = 2;
const ORN = 3;
const EOR = 4;
const EON = 5;
const ANDS = 6;
const BICS = 7;

// logicReg encodes AND/BIC/ORR/ORN/EOR/EON/ANDS/BICS rd, rn, rm{, shift #amt}.
fn logicReg(int op, int sz, int rd, int rn, int rm, int s, int amt) : int {
    if amt >= sz * 8 { panic("arm64: bad logical shift"); }
    let opc = (op >> 1) << 29;
    let n = (op & 1) << 21;
    sf(sz) | opc | 0x0a000000 | (s << 22) | n | (noSP(rm) << 16) | (amt << 10) | (noSP(rn) << 5) | noSP(rd)
}

fn isShiftedMask(int v0) : bool {
    if v0 == 0 { return false; }
    let v = eval.lshr(v0, arm64.tz64(v0));
    (v & (v + 1)) == 0
}

// Bitmask holds the N:immr:imms fields of a logical immediate.
struct Bitmask {
    bool ok;
    int n;
    int immr;
    int imms;
}

fn noBitmask() : Bitmask { Bitmask { ok: false, n: 0, immr: 0, imms: 0 } }

// encodeBitmask returns the fields of a logical immediate for x taken at
// the given size (ok false if x is not encodable).
fn encodeBitmask(int x0, int sz) : Bitmask {
    let size = sz * 8;
    var x = x0;
    if size == 32 {
        x = x & 0xffffffff;
        x = x | (x << 32);
    }
    if x == 0 || x == -1 { return noBitmask(); }
    // smallest repeating element
    var esize = 64;
    while esize > 2 {
        let half = esize / 2;
        let m = (1 << half) - 1;
        if (x & m) != (eval.lshr(x, half) & m) { break; }
        esize = half;
    }
    var mask = -1;
    if esize < 64 { mask = (1 << esize) - 1; }
    var e = x & mask;
    var rot = 0;
    var ones = 0;
    if isShiftedMask(e) {
        rot = arm64.tz64(e);
        ones = arm64.tz64(~eval.lshr(e, rot));
    } else {
        // the ones wrap around the element boundary
        e = e | ~mask;
        if !isShiftedMask(~e) { return noBitmask(); }
        let clo = arm64.lz64(~e);
        rot = 64 - clo;
        ones = clo + arm64.tz64(~e) - (64 - esize);
    }
    let immr = (esize - rot) & (esize - 1);
    var nimms = ((~(esize - 1)) << 1) & 0xffffffff;
    nimms = nimms | ((ones - 1) & 0xffffffff);
    let n = ((nimms >> 6) & 1) ^ 1;
    let imms = nimms & 0x3f;
    if size == 32 && n == 1 { return noBitmask(); }
    Bitmask { ok: true, n: n, immr: immr, imms: imms }
}

// canLogicImm reports whether x is a logical immediate at size sz.
fn canLogicImm(int x, int sz) : bool { encodeBitmask(x, sz).ok }

// logicImm encodes AND/ORR/EOR/ANDS rd, rn, #imm.
fn logicImm(int op, int sz, int rd, int rn, int imm) : int {
    let bm = encodeBitmask(imm, sz);
    if !bm.ok || (op & 1) != 0 { panic("arm64: {imm} is not a logical immediate"); }
    var d = 0;
    if op == ANDS { d = noSP(rd); } else { d = noZR(rd); }
    let opc = (op >> 1) << 29;
    sf(sz) | opc | 0x12000000 | (bm.n << 22) | (bm.immr << 16) | (bm.imms << 10) | (noSP(rn) << 5) | d
}

const MOVN = 0;
const MOVZ = 2;
const MOVK = 3;

// moveWide encodes MOVN/MOVZ/MOVK rd, #imm16, lsl #(16*hw).
fn moveWide(int op, int sz, int rd, int imm16, int hw) : int {
    if hw > 3 || (sz == 4 && hw > 1) { panic("arm64: bad move-wide shift"); }
    sf(sz) | (op << 29) | 0x12800000 | (hw << 21) | ((imm16 & 65535) << 5) | noSP(rd)
}

// movReg encodes MOV rd, rm (ORR rd, zr, rm).
fn movReg(int sz, int rd, int rm) : int { logicReg(ORR, sz, rd, arm64.ZR, rm, arm64.LSL, 0) }

// movSP encodes MOV between a register and SP (ADD rd, rn, #0).
fn movSP(int rd, int rn) : int { addImm(ADD, 8, rd, rn, 0) }

// data processing with two sources
const UDIV = 2;
const SDIV = 3;
const LSLV = 8;
const LSRV = 9;
const ASRV = 10;
const RORV = 11;

fn dp2(int op, int sz, int rd, int rn, int rm) : int {
    sf(sz) | 0x1ac00000 | (noSP(rm) << 16) | (op << 10) | (noSP(rn) << 5) | noSP(rd)
}

// madd encodes MADD rd, rn, rm, ra (rd = ra + rn*rm).
fn madd(int sz, int rd, int rn, int rm, int ra) : int {
    sf(sz) | 0x1b000000 | (noSP(rm) << 16) | (noSP(ra) << 10) | (noSP(rn) << 5) | noSP(rd)
}

// msub encodes MSUB rd, rn, rm, ra (rd = ra - rn*rm).
fn msub(int sz, int rd, int rn, int rm, int ra) : int {
    sf(sz) | 0x1b008000 | (noSP(rm) << 16) | (noSP(ra) << 10) | (noSP(rn) << 5) | noSP(rd)
}

fn mul(int sz, int rd, int rn, int rm) : int { madd(sz, rd, rn, rm, arm64.ZR) }

// data processing on one register: CLZ (leading zeros), RBIT (bits
// reversed) and REV (bytes reversed), of 32 or 64 bits
const CLZ = 4;
const RBIT = 0;
const REV = 2;

// dataProc1 encodes op (CLZ, RBIT, REV) rd, rn.
fn dataProc1(int op, int sz, int rd, int rn) : int {
    // REV's opcode is 2 for 32 bits and 3 for 64
    let opc = if op == REV && sz == 8 { 3 } else { op };
    sf(sz) | 0x5ac00000 | (opc << 10) | (noSP(rn) << 5) | noSP(rd)
}

fn smulh(int rd, int rn, int rm) : int { 0x9b407c00 | (noSP(rm) << 16) | (noSP(rn) << 5) | noSP(rd) }

fn umulh(int rd, int rn, int rm) : int { 0x9bc07c00 | (noSP(rm) << 16) | (noSP(rn) << 5) | noSP(rd) }

// add and subtract with carry: ADC, ADCS (sets the flags), SBC, SBCS
const ADC = 0;
const ADCS = 1;
const SBC = 2;
const SBCS = 3;

// adcReg encodes ADC/ADCS/SBC/SBCS rd, rn, rm: rn + rm + C, or
// rn - rm - (1 - C).
fn adcReg(int op, int sz, int rd, int rn, int rm) : int { sf(sz) | (op << 29) | 0x1a000000 | (noSP(rm) << 16) | (noSP(rn) << 5) | noSP(rd) }

const SBFM = 0;
const BFM = 1;
const UBFM = 2;

// bitfield encodes SBFM/BFM/UBFM rd, rn, #immr, #imms.
fn bitfield(int op, int sz, int rd, int rn, int immr, int imms) : int {
    if immr < 0 || imms < 0 || immr >= sz * 8 || imms >= sz * 8 { panic("arm64: bad bitfield"); }
    var n = 0;
    if sz == 8 { n = 1 << 22; }
    sf(sz) | (op << 29) | 0x13000000 | n | (immr << 16) | (imms << 10) | (noSP(rn) << 5) | noSP(rd)
}

fn lslImm(int sz, int rd, int rn, int s) : int {
    let w = sz * 8;
    bitfield(UBFM, sz, rd, rn, (w - s) % w, w - 1 - s)
}

fn lsrImm(int sz, int rd, int rn, int s) : int { bitfield(UBFM, sz, rd, rn, s, sz * 8 - 1) }
fn asrImm(int sz, int rd, int rn, int s) : int { bitfield(SBFM, sz, rd, rn, s, sz * 8 - 1) }

// sxt sign-extends the low from bytes of rn into a register of size sz.
fn sxt(int sz, int rd, int rn, int from) : int { bitfield(SBFM, sz, rd, rn, 0, from * 8 - 1) }

// uxt zero-extends the low from bytes of rn.
fn uxt(int sz, int rd, int rn, int from) : int { bitfield(UBFM, sz, rd, rn, 0, from * 8 - 1) }

fn sbfx(int sz, int rd, int rn, int lsb, int width) : int { bitfield(SBFM, sz, rd, rn, lsb, lsb + width - 1) }
fn ubfx(int sz, int rd, int rn, int lsb, int width) : int { bitfield(UBFM, sz, rd, rn, lsb, lsb + width - 1) }

const CSEL = 0;
const CSINC = 1;
const CSINV = 2;
const CSNEG = 3;

// condSel encodes CSEL/CSINC/CSINV/CSNEG rd, rn, rm, cond.
fn condSel(int op, int sz, int rd, int rn, int rm, int c) : int {
    let o = ((op >> 1) << 30) | ((op & 1) << 10);
    sf(sz) | o | 0x1a800000 | (noSP(rm) << 16) | ((c & 15) << 12) | (noSP(rn) << 5) | noSP(rd)
}

fn cset(int sz, int rd, int c) : int { condSel(CSINC, sz, rd, arm64.ZR, arm64.ZR, arm64.invert(c)) }
fn csetm(int sz, int rd, int c) : int { condSel(CSINV, sz, rd, arm64.ZR, arm64.ZR, arm64.invert(c)) }

fn cmpImm(int sz, int rn, int imm) : int { addImm(SUBS, sz, arm64.ZR, rn, imm) }
fn cmnImm(int sz, int rn, int imm) : int { addImm(ADDS, sz, arm64.ZR, rn, imm) }
fn cmpReg(int sz, int rn, int rm) : int { addReg(SUBS, sz, arm64.ZR, rn, rm, arm64.LSL, 0) }
fn tstReg(int sz, int rn, int rm) : int { logicReg(ANDS, sz, arm64.ZR, rn, rm, arm64.LSL, 0) }
fn tstImm(int sz, int rn, int imm) : int { logicImm(ANDS, sz, arm64.ZR, rn, imm) }

// ---------------------------------------------------------------------------
// Loads and stores

// A memory op is an int: size (log2 bytes) + 4*v (vector register) +
// 8*opc.
const STRB = 0;
const LDRB = 8;
const LDRSBX = 16;
const LDRSBW = 24;
const STRH = 1;
const LDRH = 9;
const LDRSHX = 17;
const LDRSHW = 25;
const STRW = 2;
const LDRW = 10;
const LDRSW = 18;
const STRX = 3;
const LDRX = 11;
const STRS = 6;
const LDRS = 14;
const STRD = 7;
const LDRD = 15;
const STRQ = 20;
const LDRQ = 28;

fn memSize(int op) : int { op & 3 }
fn memV(int op) : int { (op >> 2) & 1 }
fn memOpc(int op) : int { (op >> 3) & 3 }

fn memName(int op) : str {
    let opc = memOpc(op);
    let size = memSize(op);
    if memV(op) == 1 || size >= 2 {
        if size == 2 && opc == 2 && memV(op) == 0 { return "ldrsw"; }
        if opc == 0 || opc == 2 { return "str"; }
        return "ldr";
    }
    let suf = if size == 0 { "b" } else { "h" };
    if opc == 0 { return "str{suf}"; }
    if opc == 1 { return "ldr{suf}"; }
    "ldrs{suf}"
}

// scale is log2 of the number of bytes transferred.
fn scale(int op) : int {
    if memV(op) == 1 && memOpc(op) >= 2 { return 4; }
    memSize(op)
}

fn memBits(int op) : int { (memSize(op) << 30) | (memV(op) << 26) | (memOpc(op) << 22) }

// canLdStImm reports whether off is a scaled unsigned 12-bit offset for op.
fn canLdStImm(int op, int off) : bool {
    let s = scale(op);
    off >= 0 && (off & ((1 << s) - 1)) == 0 && (off >> s) < 4096
}

// canLdStUnscaled reports whether off fits the signed 9-bit unscaled form.
fn canLdStUnscaled(int off) : bool { off >= -256 && off < 256 }

// ldStImm encodes op t, [rn, #off] with a scaled unsigned offset. t is a
// register number (num or vnum); rn may be SP.
fn ldStImm(int op, int t, int rn, int off) : int {
    if !canLdStImm(op, off) { panic("arm64: {memName(op)} offset {off} out of range"); }
    0x39000000 | memBits(op) | ((off >> scale(op)) << 10) | (noZR(rn) << 5) | (t & 31)
}

// ldStUnscaled encodes the LDUR/STUR forms with a signed 9-bit byte offset.
fn ldStUnscaled(int op, int t, int rn, int off) : int {
    if !canLdStUnscaled(off) { panic("arm64: unscaled offset {off} out of range"); }
    0x38000000 | memBits(op) | ((off & 511) << 12) | (noZR(rn) << 5) | (t & 31)
}

// ldStReg encodes op t, [rn, rm{, ext #shift}] with a register offset.
fn ldStReg(int op, int t, int rn, int rm, int ext, bool scaled) : int {
    if ext != arm64.UXTW && ext != arm64.UXTX && ext != arm64.SXTW && ext != arm64.SXTX { panic("arm64: bad register offset extend"); }
    var s = 0;
    if scaled { s = 1 << 12; }
    0x38200800 | memBits(op) | (noSP(rm) << 16) | (ext << 13) | s | (noZR(rn) << 5) | (t & 31)
}

const PAIR_POST = 1;
const PAIR_OFFSET = 2;
const PAIR_PRE = 3;

// ldStPair encodes LDP/STP of two X registers (fp false) or two D
// registers (fp true).
fn ldStPair(bool load, bool fp, int mode, int t1, int t2, int rn, int off) : int {
    if (off & 7) != 0 || off < -512 || off > 504 { panic("arm64: pair offset {off} out of range"); }
    var opc = 2;
    var v = 0;
    if fp {
        opc = 1;
        v = 1;
    }
    var l = 0;
    if load { l = 1 << 22; }
    (opc << 30) | 0x28000000 | (v << 26) | (mode << 23) | l | (((off / 8) & 127) << 15) | ((t2 & 31) << 10) | (noZR(rn) << 5) | (t1 & 31)
}

fn exSize(int n) : int {
    if n == 1 { return 0; }
    if n == 2 { return 1 << 30; }
    if n == 4 { return 2 << 30; }
    if n == 8 { return 3 << 30; }
    panic("arm64: bad access size");
    0
}

fn ldaxr(int n, int rt, int rn) : int { exSize(n) | 0x085ffc00 | (noZR(rn) << 5) | noSP(rt) }
fn stlxr(int n, int rs, int rt, int rn) : int { exSize(n) | 0x0800fc00 | (noSP(rs) << 16) | (noZR(rn) << 5) | noSP(rt) }
fn ldar(int n, int rt, int rn) : int { exSize(n) | 0x08dffc00 | (noZR(rn) << 5) | noSP(rt) }
fn stlr(int n, int rt, int rn) : int { exSize(n) | 0x089ffc00 | (noZR(rn) << 5) | noSP(rt) }
fn ldaddal(int n, int rs, int rt, int rn) : int { exSize(n) | 0x38e00000 | (noSP(rs) << 16) | (noZR(rn) << 5) | noSP(rt) }
fn swpal(int n, int rs, int rt, int rn) : int { exSize(n) | 0x38e08000 | (noSP(rs) << 16) | (noZR(rn) << 5) | noSP(rt) }
fn casal(int n, int rs, int rt, int rn) : int { exSize(n) | 0x08e0fc00 | (noSP(rs) << 16) | (noZR(rn) << 5) | noSP(rt) }

const DMB_ISH = 0xd5033bbf;
const CLREX = 0xd5033f5f;

// ---------------------------------------------------------------------------
// Branches and PC-relative addresses

const NOP = 0xd503201f;

fn brk(int imm) : int { 0xd4200000 | ((imm & 65535) << 5) }
fn ret(int rn) : int { 0xd65f0000 | (noSP(rn) << 5) }
fn br(int rn) : int { 0xd61f0000 | (noSP(rn) << 5) }
fn blr(int rn) : int { 0xd63f0000 | (noSP(rn) << 5) }
fn b(int off) : int { 0x14000000 | branch26(off) }
fn bl(int off) : int { 0x94000000 | branch26(off) }

fn branch26(int off) : int {
    if (off & 3) != 0 || off < -134217728 || off >= 134217728 { panic("arm64: branch offset {off} out of range"); }
    (off >> 2) & 67108863
}

fn branch19(int off) : int {
    if (off & 3) != 0 || off < -1048576 || off >= 1048576 { panic("arm64: conditional branch offset {off} out of range"); }
    ((off >> 2) & 524287) << 5
}

fn bcond(int c, int off) : int { 0x54000000 | branch19(off) | (c & 15) }
fn cbz(int sz, int rt, int off) : int { sf(sz) | 0x34000000 | branch19(off) | noSP(rt) }
fn cbnz(int sz, int rt, int off) : int { sf(sz) | 0x35000000 | branch19(off) | noSP(rt) }

fn adr(int rd, int off) : int {
    if off < -1048576 || off >= 1048576 { panic("arm64: adr offset out of range"); }
    0x10000000 | ((off & 3) << 29) | (((off >> 2) & 524287) << 5) | noSP(rd)
}

fn adrp(int rd, int pages) : int {
    if pages < -1048576 || pages >= 1048576 { panic("arm64: adrp offset out of range"); }
    0x90000000 | ((pages & 3) << 29) | (((pages >> 2) & 524287) << 5) | noSP(rd)
}

// ---------------------------------------------------------------------------
// Scalar floating point. fsz is 4 (single) or 8 (double).

fn ftype(int fsz) : int {
    if fsz == 4 { return 0; }
    if fsz == 8 { return 1 << 22; }
    panic("arm64: bad float size {fsz}");
    0
}

const FMOV = 0;
const FABS = 1;
const FNEG = 2;
const FSQRT = 3;

fn fp1(int op, int fsz, int vd, int vn) : int { 0x1e204000 | ftype(fsz) | (op << 15) | (vnum(vn) << 5) | vnum(vd) }

// fcvt converts between single and double: from fromSz to toSz.
fn fcvt(int toSz, int fromSz, int vd, int vn) : int {
    var opc = 4;
    if toSz == 8 { opc = 5; }
    if toSz == fromSz { panic("arm64: fcvt to the same size"); }
    0x1e204000 | ftype(fromSz) | (opc << 15) | (vnum(vn) << 5) | vnum(vd)
}

const FMUL = 0;
const FDIV = 1;
const FADD = 2;
const FSUB = 3;
const FMAX = 4;
const FMIN = 5;
const FMAXNM = 6;
const FMINNM = 7;

fn fp2(int op, int fsz, int vd, int vn, int vm) : int {
    0x1e200800 | ftype(fsz) | (vnum(vm) << 16) | (op << 12) | (vnum(vn) << 5) | vnum(vd)
}

fn fcmp(int fsz, int vn, int vm) : int { 0x1e202000 | ftype(fsz) | (vnum(vm) << 16) | (vnum(vn) << 5) }
fn fcmpZero(int fsz, int vn) : int { 0x1e202008 | ftype(fsz) | (vnum(vn) << 5) }

fn fcsel(int fsz, int vd, int vn, int vm, int c) : int {
    0x1e200c00 | ftype(fsz) | (vnum(vm) << 16) | ((c & 15) << 12) | (vnum(vn) << 5) | vnum(vd)
}

fn fpInt(int sz, int fsz, int rmode, int opc) : int { sf(sz) | 0x1e200000 | ftype(fsz) | (rmode << 19) | (opc << 16) }

fn scvtf(int fsz, int sz, int vd, int rn) : int { fpInt(sz, fsz, 0, 2) | (noSP(rn) << 5) | vnum(vd) }
fn ucvtf(int fsz, int sz, int vd, int rn) : int { fpInt(sz, fsz, 0, 3) | (noSP(rn) << 5) | vnum(vd) }
fn fcvtzs(int sz, int fsz, int rd, int vn) : int { fpInt(sz, fsz, 3, 0) | (vnum(vn) << 5) | noSP(rd) }
fn fcvtzu(int sz, int fsz, int rd, int vn) : int { fpInt(sz, fsz, 3, 1) | (vnum(vn) << 5) | noSP(rd) }

// fmovToGPR moves the bits of vn (size sz: s->w, d->x) to rd.
fn fmovToGPR(int sz, int rd, int vn) : int { fpInt(sz, sz, 0, 6) | (vnum(vn) << 5) | noSP(rd) }

// fmovFromGPR moves the bits of rn (w->s, x->d) to vd.
fn fmovFromGPR(int sz, int vd, int rn) : int { fpInt(sz, sz, 0, 7) | (noSP(rn) << 5) | vnum(vd) }

fn moviZero(int vd) : int { 0x6f00e400 | vnum(vd) }

// fpImm8 returns the 8-bit FMOV immediate for the float64 with bits b, or
// -1 if it is not one: ±n/16 × 2^e for n in 16..31 and e in -3..4.
fn fpImm8(int b) : int {
    let e11 = (b >> 52) & 0x7ff;
    if (b & 0x7fffffffffffffff) == 0 || e11 == 0x7ff { return -1; } // zero, NaN, Inf
    if (b & ((1 << 48) - 1)) != 0 { return -1; } // only 4 fraction bits
    let exp = e11 - 1023;
    if exp < -3 || exp > 4 { return -1; }
    let sign = eval.lshr(b, 63) & 1;
    let frac = (b >> 48) & 15;
    let e3 = ((exp + 3) & 255) ^ 4;
    (sign << 7) | ((e3 & 7) << 4) | frac
}

fn fmovImm(int fsz, int vd, int imm8) : int { 0x1e201000 | ftype(fsz) | ((imm8 & 255) << 13) | vnum(vd) }
