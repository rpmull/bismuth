// x86: an x86-64 machine-code encoder for the instructions the code
// generator uses.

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

// ALU operation extensions (the /digit of the 0x81 group)
const ALU_ADD = 0;
const ALU_OR = 1;
const ALU_AND = 4;
const ALU_SUB = 5;
const ALU_XOR = 6;
const ALU_CMP = 7;

struct Asm {
    List<u8> code;
}

fn newAsm() : Asm { Asm { code: List<u8>() } }

fn fitsI8(int v) : bool { v >= -128 && v <= 127 }
fn fitsI32(int v) : bool { v >= -2147483648 && v <= 2147483647 }

impl Asm {
    fn pos(view self) : int { self.code.len() }

    fn b(ref self, int v) { ref self.code.push(u8(v & 255)); }

    fn d32(ref self, int v) {
        ref self.b(v);
        ref self.b(v >> 8);
        ref self.b(v >> 16);
        ref self.b(v >> 24);
    }

    fn d64(ref self, int v) {
        var k = 0;
        while k < 8 {
            ref self.b(v >> (k * 8));
            k += 1;
        }
    }

    // patch32 writes v at offset p.
    fn patch32(ref self, int p, int v) {
        self.code[p] = u8(v & 255);
        self.code[p + 1] = u8((v >> 8) & 255);
        self.code[p + 2] = u8((v >> 16) & 255);
        self.code[p + 3] = u8((v >> 24) & 255);
    }

    fn rex(ref self, bool w, int r, int base, bool force) {
        var v = 64;
        if w { v |= 8; }
        if r >= 8 { v |= 4; }
        if base >= 8 { v |= 1; }
        if v != 64 || force { ref self.b(v); }
    }

    // mem encodes the ModRM (and SIB/displacement) for reg, [base + disp].
    fn mem(ref self, int reg, int base, int disp) {
        let r = reg & 7;
        let bb = base & 7;
        if disp == 0 && bb != 5 {
            ref self.b(r * 8 + bb);
            if bb == 4 { ref self.b(36); }
        } else if fitsI8(disp) {
            ref self.b(64 + r * 8 + bb);
            if bb == 4 { ref self.b(36); }
            ref self.b(disp);
        } else {
            ref self.b(128 + r * 8 + bb);
            if bb == 4 { ref self.b(36); }
            ref self.d32(disp);
        }
    }

    // rex3 emits a REX prefix for reg, [base + index*scale].
    fn rex3(ref self, bool w, int r, int index, int base, bool force) {
        var v = 64;
        if w { v |= 8; }
        if r >= 8 { v |= 4; }
        if index >= 8 { v |= 2; }
        if base >= 8 { v |= 1; }
        if v != 64 || force { ref self.b(v); }
    }

    // memIdx encodes reg, [base + index*scale + disp] (scale 1, 2, 4 or 8;
    // index is not RSP).
    fn memIdx(ref self, int reg, int base, int index, int scale, int disp) {
        let r = reg & 7;
        let ss = match scale { 1 => 0, 2 => 1, 4 => 2, _ => 3 };
        let sib = ss * 64 + (index & 7) * 8 + (base & 7);
        if disp == 0 && (base & 7) != 5 {
            ref self.b(r * 8 + 4);
            ref self.b(sib);
        } else if fitsI8(disp) {
            ref self.b(64 + r * 8 + 4);
            ref self.b(sib);
            ref self.b(disp);
        } else {
            ref self.b(128 + r * 8 + 4);
            ref self.b(sib);
            ref self.d32(disp);
        }
    }

    fn loadIdx(ref self, int dst, int base, int index, int scale, int disp) {
        ref self.rex3(true, dst, index, base, false);
        ref self.b(139);
        ref self.memIdx(dst, base, index, scale, disp);
    }

    fn load8Idx(ref self, int dst, int base, int index, int scale, int disp) {
        ref self.rex3(false, dst, index, base, false);
        ref self.b(15);
        ref self.b(182);
        ref self.memIdx(dst, base, index, scale, disp);
    }

    fn storeIdx(ref self, int base, int index, int scale, int disp, int src) {
        ref self.rex3(true, src, index, base, false);
        ref self.b(137);
        ref self.memIdx(src, base, index, scale, disp);
    }

    fn store8Idx(ref self, int base, int index, int scale, int disp, int src) {
        ref self.rex3(false, src, index, base, src >= 4);
        ref self.b(136);
        ref self.memIdx(src, base, index, scale, disp);
    }

    fn xchg(ref self, int x, int y) {
        ref self.rex(true, x, y, false);
        ref self.b(135);
        ref self.modrr(x, y);
    }

    fn modrr(ref self, int reg, int rm) { ref self.b(192 + (reg & 7) * 8 + (rm & 7)); }

    // ------------------------------------------------------------ moves

    fn movRR(ref self, int dst, int src) {
        if dst == src { return; }
        ref self.rex(true, src, dst, false);
        ref self.b(137);
        ref self.modrr(src, dst);
    }

    // ------------------------------------------------------------ SSE

    // sse emits [prefix] [REX] 0F op with ModRM reg, rm (registers).
    // prefix 0 means none; xmm registers are numbered 0..15 like the others.
    fn sse(ref self, int prefix, bool w, int op, int reg, int rm) {
        if prefix != 0 { ref self.b(prefix); }
        ref self.rex(w, reg, rm, false);
        ref self.b(15);
        ref self.b(op);
        ref self.modrr(reg, rm);
    }

    // sseM is sse with a memory operand [base + disp].
    fn sseM(ref self, int prefix, bool w, int op, int reg, int base, int disp) {
        if prefix != 0 { ref self.b(prefix); }
        ref self.rex(w, reg, base, false);
        ref self.b(15);
        ref self.b(op);
        ref self.mem(reg, base, disp);
    }

    // sseIdx is sse with [base + index*scale + disp].
    fn sseIdx(ref self, int prefix, int op, int reg, int base, int index, int scale, int disp) {
        if prefix != 0 { ref self.b(prefix); }
        ref self.rex3(false, reg, index, base, false);
        ref self.b(15);
        ref self.b(op);
        ref self.memIdx(reg, base, index, scale, disp);
    }

    // mov32 copies the low 32 bits of src into dst, zeroing the rest.
    fn mov32(ref self, int dst, int src) {
        ref self.rex(false, src, dst, false);
        ref self.b(137);
        ref self.modrr(src, dst);
    }

    fn movRI(ref self, int dst, int v) {
        if v == 0 {
            // xor r32, r32 (clears flags: never between a compare and its use)
            ref self.rex(false, dst, dst, false);
            ref self.b(49);
            ref self.modrr(dst, dst);
        } else if v > 0 && v <= 4294967295 {
            ref self.rex(false, 0, dst, false);
            ref self.b(184 + (dst & 7));
            ref self.d32(v);
        } else if fitsI32(v) {
            ref self.rex(true, 0, dst, false);
            ref self.b(199);
            ref self.modrr(0, dst);
            ref self.d32(v);
        } else {
            ref self.rex(true, 0, dst, false);
            ref self.b(184 + (dst & 7));
            ref self.d64(v);
        }
    }

    // movRIKeepFlags loads a constant without touching the flags.
    fn movRIKeepFlags(ref self, int dst, int v) {
        if v == 0 {
            ref self.rex(false, 0, dst, false);
            ref self.b(184 + (dst & 7));
            ref self.d32(0);
        } else {
            ref self.movRI(dst, v);
        }
    }

    fn load(ref self, int dst, int base, int disp) {
        ref self.rex(true, dst, base, false);
        ref self.b(139);
        ref self.mem(dst, base, disp);
    }

    fn load8(ref self, int dst, int base, int disp) {
        ref self.rex(false, dst, base, false);
        ref self.b(15);
        ref self.b(182);
        ref self.mem(dst, base, disp);
    }

    fn store(ref self, int base, int disp, int src) {
        ref self.rex(true, src, base, false);
        ref self.b(137);
        ref self.mem(src, base, disp);
    }

    fn store8(ref self, int base, int disp, int src) {
        ref self.rex(false, src, base, src >= 4);
        ref self.b(136);
        ref self.mem(src, base, disp);
    }

    // storeImm stores a sign-extended 32-bit constant as 8 bytes.
    fn storeImm(ref self, int base, int disp, int v) {
        ref self.rex(true, 0, base, false);
        ref self.b(199);
        ref self.mem(0, base, disp);
        ref self.d32(v);
    }

    fn storeImm8(ref self, int base, int disp, int v) {
        ref self.rex(false, 0, base, false);
        ref self.b(198);
        ref self.mem(0, base, disp);
        ref self.b(v);
    }

    fn lea(ref self, int dst, int base, int disp) {
        ref self.rex(true, dst, base, false);
        ref self.b(141);
        ref self.mem(dst, base, disp);
    }

    // ------------------------------------------------------------ arithmetic

    // aluRR performs dst = dst op src for op in ALU_*.
    fn aluRR(ref self, int op, int dst, int src) {
        ref self.rex(true, src, dst, false);
        ref self.b(op * 8 + 1);
        ref self.modrr(src, dst);
    }

    fn aluRI(ref self, int op, int dst, int v) {
        ref self.rex(true, 0, dst, false);
        if fitsI8(v) {
            ref self.b(131);
            ref self.modrr(op, dst);
            ref self.b(v);
        } else {
            ref self.b(129);
            ref self.modrr(op, dst);
            ref self.d32(v);
        }
    }

    // aluRM performs dst = dst op [base + disp].
    fn aluRM(ref self, int op, int dst, int base, int disp) {
        ref self.rex(true, dst, base, false);
        ref self.b(op * 8 + 3);
        ref self.mem(dst, base, disp);
    }

    fn imulRR(ref self, int dst, int src) {
        ref self.rex(true, dst, src, false);
        ref self.b(15);
        ref self.b(175);
        ref self.modrr(dst, src);
    }

    fn imulRM(ref self, int dst, int base, int disp) {
        ref self.rex(true, dst, base, false);
        ref self.b(15);
        ref self.b(175);
        ref self.mem(dst, base, disp);
    }

    fn imulRRI(ref self, int dst, int src, int v) {
        ref self.rex(true, dst, src, false);
        if fitsI8(v) {
            ref self.b(107);
            ref self.modrr(dst, src);
            ref self.b(v);
        } else {
            ref self.b(105);
            ref self.modrr(dst, src);
            ref self.d32(v);
        }
    }

    // imul1R multiplies RAX by src into RDX:RAX (signed).
    fn imul1R(ref self, int src) {
        ref self.rex(true, 0, src, false);
        ref self.b(247);
        ref self.modrr(5, src);
    }

    fn cqo(ref self) {
        ref self.b(72);
        ref self.b(153);
    }

    fn idivR(ref self, int src) {
        ref self.rex(true, 0, src, false);
        ref self.b(247);
        ref self.modrr(7, src);
    }

    fn idivM(ref self, int base, int disp) {
        ref self.rex(true, 0, base, false);
        ref self.b(247);
        ref self.mem(7, base, disp);
    }

    // shiftCL shifts dst by cl: ext 4 = shl, 7 = sar.
    fn shiftCL(ref self, int ext, int dst) {
        ref self.rex(true, 0, dst, false);
        ref self.b(211);
        ref self.modrr(ext, dst);
    }

    fn shiftI(ref self, int ext, int dst, int n) {
        ref self.rex(true, 0, dst, false);
        ref self.b(193);
        ref self.modrr(ext, dst);
        ref self.b(n);
    }

    // unary: ext 3 = neg, 2 = not.
    fn unary(ref self, int ext, int dst) {
        ref self.rex(true, 0, dst, false);
        ref self.b(247);
        ref self.modrr(ext, dst);
    }

    fn testRR(ref self, int x, int y) {
        ref self.rex(true, y, x, false);
        ref self.b(133);
        ref self.modrr(y, x);
    }

    // setcc writes the condition into the low byte of dst and zero-extends it.
    fn setcc(ref self, int cc, int dst) {
        ref self.rex(false, 0, dst, dst >= 4);
        ref self.b(15);
        ref self.b(144 + cc);
        ref self.modrr(0, dst);
        ref self.rex(false, dst, dst, dst >= 4);
        ref self.b(15);
        ref self.b(182);
        ref self.modrr(dst, dst);
    }

    // ------------------------------------------------------------ control

    // jcc emits a jump with a 32-bit displacement and returns the offset of
    // the displacement, to patch.
    fn jcc(ref self, int cc) : int {
        ref self.b(15);
        ref self.b(128 + cc);
        let p = self.code.len();
        ref self.d32(0);
        p
    }

    fn jmp(ref self) : int {
        ref self.b(233);
        let p = self.code.len();
        ref self.d32(0);
        p
    }

    fn call(ref self) : int {
        ref self.b(232);
        let p = self.code.len();
        ref self.d32(0);
        p
    }

    fn ret(ref self) { ref self.b(195); }

    fn push(ref self, int r) {
        ref self.rex(false, 0, r, false);
        ref self.b(80 + (r & 7));
    }

    fn pop(ref self, int r) {
        ref self.rex(false, 0, r, false);
        ref self.b(88 + (r & 7));
    }

    fn pushImm(ref self, int v) {
        ref self.b(104);
        ref self.d32(v);
    }

    fn pushM(ref self, int base, int disp) {
        ref self.rex(false, 0, base, false);
        ref self.b(255);
        ref self.mem(6, base, disp);
    }

    fn syscall(ref self) {
        ref self.b(15);
        ref self.b(5);
    }
}

// ccCode maps an IR condition code to the x86 condition nibble.
fn ccCode(int cc) : int {
    match cc {
        0 => 4,
        1 => 5,
        2 => 12,
        3 => 14,
        4 => 15,
        5 => 13,
        6 => 2,
        7 => 6,
        8 => 7,
        _ => 3,
    }
}

// SSE prefixes and opcodes
const PF_F2 = 242;
const PF_F3 = 243;
const PF_66 = 102;
const SSE_LOAD = 16;
const SSE_STORE = 17;
const SSE_MOVAPS = 40;
const SSE_ADD = 88;
const SSE_MUL = 89;
const SSE_SUB = 92;
const SSE_DIV = 94;
const SSE_SQRT = 81;
const SSE_MIN = 93;
const SSE_MAX = 95;
const SSE_UCOMI = 46;
const SSE_CVTSI2 = 42;
const SSE_CVTT2SI = 44;
const SSE_CVTF2F = 90;
const SSE_MOVD_TO = 110;
const SSE_MOVD_FROM = 126;
const SSE_XORPS = 87;
const SSE_ANDPS = 84;

// scalarPrefix is the prefix of a scalar operation on floats of size 8 or 4.
fn scalarPrefix(int size) : int { if size == 4 { PF_F3 } else { PF_F2 } }
