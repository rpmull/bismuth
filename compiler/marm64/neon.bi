// neon: the A64 Advanced SIMD (NEON) instruction encoders the arm64
// backend's vector code uses (compiler/mbe/arm64_simd.bi). An instruction
// is an op (V_*) on an arrangement (ARR_*: the lane size and whether the
// whole 128-bit register or its low 64 bits take part), with vector
// registers 0..31 and, for the moves between register files, general
// registers (arm64.enc's numbering). enc returns the instruction word.

import marm64.arm64;

// arrangements: lanes of 8, 16, 32 or 64 bits in the low 64 bits of the
// register (8B, 4H, 2S, 1D) or in all 128 (16B, 8H, 4S, 2D)
const ARR_8B = 0;
const ARR_16B = 1;
const ARR_4H = 2;
const ARR_8H = 3;
const ARR_2S = 4;
const ARR_4S = 5;
const ARR_1D = 6;
const ARR_2D = 7;

fn arrName(int arr) : str {
    let names = ["8b", "16b", "4h", "8h", "2s", "4s", "1d", "2d"];
    names[arr & 7]
}

// arrQ is the Q bit (all 128 bits), arrSize the size field (log2 of the
// lane's bytes), arrBits the lane's bits.
fn arrQ(int arr) : int { (arr & 1) << 30 }
fn arrSize(int arr) : int { (arr >> 1) & 3 }
fn arrBits(int arr) : int { 8 << arrSize(arr) }

// The ops. Three registers of one arrangement (d = n op m): integer
// arithmetic, saturating add and sub, compares (all ones where they hold),
// shifts by each lane of m (a negative count shifts right), max and min,
// absolute difference, pairwise add (n's pairs, then m's), the bitwise
// ops, bsl (d = d ? n : m bit by bit, the destination read), the float
// arithmetic and the interleaves.
const V_ADD = 0;
const V_SUB = 1;
const V_MUL = 2;
const V_SQADD = 3;
const V_UQADD = 4;
const V_SQSUB = 5;
const V_UQSUB = 6;
const V_CMGT = 7;
const V_CMHI = 8;
const V_CMEQ = 9;
const V_SSHL = 10;
const V_USHL = 11;
const V_SMAX = 12;
const V_UMAX = 13;
const V_SMIN = 14;
const V_UMIN = 15;
const V_UABD = 16;
const V_ADDP = 17;
const V_AND = 18;
const V_BIC = 19;
const V_ORR = 20;
const V_EOR = 21;
const V_BSL = 22;
const V_FADD = 23;
const V_FSUB = 24;
const V_FMUL = 25;
const V_FDIV = 26;
const V_FMAXNM = 27;
const V_FMINNM = 28;
const V_ZIP1 = 29;
const V_ZIP2 = 30;
const V_UZP2 = 31;
// two registers (d = op n): abs, neg, compares with zero, pairwise adds
// to lanes twice as wide (uadalp adds into d), the narrowing saturating
// moves (sqxtn and sqxtun write d's low half and clear the rest; their
// "2" forms write the high half and keep the low, reading d; arr names
// the narrow lanes), the byte swap of each 32-bit lane by 16-bit halves
// (rev32 of 8h), the float unary ops
const V_ABS = 32;
const V_NEG = 33;
const V_CMLT0 = 34;
const V_CMEQ0 = 35;
const V_UADDLP = 36;
const V_UADALP = 37;
const V_SQXTN = 38;
const V_SQXTN2 = 39;
const V_SQXTUN = 40;
const V_SQXTUN2 = 41;
const V_REV32 = 42;
const V_FABS = 43;
const V_FNEG = 44;
const V_FSQRT = 45;
// widening multiply of the low (smull) or high (smull2) lanes of n and m
// (arr names the narrow source lanes; d has lanes twice as wide)
const V_SMULL = 46;
const V_SMULL2 = 47;
// shifts by the immediate imm: left, right (arithmetic, logical), shift
// right and insert (sri keeps d's top imm bits of each lane, reading d);
// the widening moves (sxtl, uxtl of the low lanes, sxtl2, uxtl2 of the
// high: arr names the narrow source lanes)
const V_SHL = 48;
const V_SSHR = 49;
const V_USHR = 50;
const V_SRI = 51;
const V_SXTL = 52;
const V_SXTL2 = 53;
const V_UXTL = 54;
const V_UXTL2 = 55;
// moves between lanes and registers: dup of a general register n (w, or
// x for 1d/2d lanes) to every lane; dup of lane imm of vector n to every
// lane; ins of general register n into lane imm of d (reading d); ins of
// lane imm >> 4 of n into lane imm & 15 of d (reading d); umov of lane imm
// of n to general register d; dup of lane imm of n to the scalar d (an s
// or d register, the rest cleared)
const V_DUPG = 56;
const V_DUPE = 57;
const V_INSG = 58;
const V_INSE = 59;
const V_UMOV = 60;
const V_DUPS = 61;
// movi: imm (a byte) in every byte (16b), or 0 (2d); tbl: d's byte i is
// n's byte m[i], or 0 where m[i] > 15; ext: bytes imm.. of n then m (the
// 16 bytes of the pair n:m from byte imm on)
const V_MOVI = 62;
const V_TBL = 63;
const V_EXT = 64;
// umull: the unsigned widening multiply of the low lanes of n and m (arr
// names the narrow source lanes, as smull's); xtn: n's lanes narrowed to
// half their width (their low halves) in d's low 64 bits, the rest
// cleared (arr names the narrow lanes)
const V_UMULL = 65;
const V_XTN = 66;
// the SHA2 extension (FEAT_SHA256, .4s only, the program asks first):
// sha256h qd, qn, vm (four rounds' abcd), sha256h2 (their efgh), and the
// message schedule's sha256su0 vd, vn and sha256su1 vd, vn, vm; each
// reads d
const V_SHA256H = 67;
const V_SHA256H2 = 68;
const V_SHA256SU0 = 69;
const V_SHA256SU1 = 70;
// pmull vd.1q, vn.1d, vm.1d and pmull2 vd.1q, vn.2d, vm.2d (FEAT_PMULL):
// the carry-less products of n's and m's low or high 64-bit lanes
const V_PMULL = 71;
const V_PMULL2 = 72;
// the AES extension (FEAT_AES, the program asks first): aese vd.16b,
// vn.16b (d ^ n, then SubBytes and ShiftRows; reads d) and aesmc vd.16b,
// vn.16b (MixColumns)
const V_AESE = 73;
const V_AESMC = 74;
const V_COUNT = 75;

fn name(int op) : str {
    let names = ["add", "sub", "mul", "sqadd", "uqadd", "sqsub", "uqsub", "cmgt", "cmhi", "cmeq", "sshl", "ushl", "smax", "umax", "smin", "umin", "uabd", "addp",
        "and", "bic", "orr", "eor", "bsl", "fadd", "fsub", "fmul", "fdiv", "fmaxnm", "fminnm", "zip1", "zip2", "uzp2",
        "abs", "neg", "cmlt0", "cmeq0", "uaddlp", "uadalp", "sqxtn", "sqxtn2", "sqxtun", "sqxtun2", "rev32", "fabs", "fneg", "fsqrt",
        "smull", "smull2", "shl", "sshr", "ushr", "sri", "sxtl", "sxtl2", "uxtl", "uxtl2",
        "dup", "dup", "ins", "ins", "umov", "dup", "movi", "tbl", "ext", "umull", "xtn", "sha256h", "sha256h2", "sha256su0", "sha256su1", "pmull", "pmull2", "aese", "aesmc"];
    if op < 0 || op >= V_COUNT { return "neon({op})"; }
    names[op]
}

// acc reports whether op reads its destination too.
fn acc(int op) : bool { op == V_BSL || op == V_UADALP || op == V_SQXTN2 || op == V_SQXTUN2 || op == V_SRI || op == V_INSG || op == V_INSE || (op >= V_SHA256H && op <= V_SHA256SU1) || op == V_AESE }

// gprSrc reports whether op's n is a general register, gprDst whether
// its d is; unary whether it has no m.
fn gprSrc(int op) : bool { op == V_DUPG || op == V_INSG }
fn gprDst(int op) : bool { op == V_UMOV }
fn unary(int op) : bool { (op >= V_ABS && op <= V_FSQRT) || (op >= V_SHL && op <= V_DUPS) || op == V_MOVI || op == V_XTN || op == V_SHA256SU0 || op == V_AESE || op == V_AESMC }

fn reg(int v) : int { arm64.venc(v) }

// same3 is the three-same group: 0 Q U 01110 size 1 m opcode 1 n d.
fn same3(int q, int u, int size, int opc, int d, int n, int m) : int {
    0x0e200400 | q | (u << 29) | (size << 22) | (reg(m) << 16) | (opc << 11) | (reg(n) << 5) | reg(d)
}

// misc2 is the two-register miscellaneous group: 0 Q U 01110 size 10000
// opcode 10 n d.
fn misc2(int q, int u, int size, int opc, int d, int n) : int {
    0x0e200800 | q | (u << 29) | (size << 22) | (opc << 12) | (reg(n) << 5) | reg(d)
}

// fsz is a float op's sz bit: 1 for 64-bit lanes.
fn fsz(int arr) : int { if arrSize(arr) == 3 { 1 } else { 0 } }

// laneImm5 is the imm5 field naming lane i of lanes of arr's size.
fn laneImm5(int arr, int i) : int {
    let s = arrSize(arr);
    (i << (s + 1)) | (1 << s)
}

// enc encodes op on arrangement arr: d = n op m, or op n, with imm for
// the ops that take one.
fn enc(int op, int arr, int d, int n, int m, int imm) : int {
    let q = arrQ(arr);
    let size = arrSize(arr);
    // three-same integer ops: U and the opcode
    let i3 = [V_ADD, V_SUB, V_MUL, V_SQADD, V_UQADD, V_SQSUB, V_UQSUB, V_CMGT, V_CMHI, V_CMEQ, V_SSHL, V_USHL, V_SMAX, V_UMAX, V_SMIN, V_UMIN, V_UABD, V_ADDP];
    let u3 = [0, 1, 0, 0, 1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 0, 1, 1, 0];
    let o3 = [16, 16, 19, 1, 1, 5, 5, 6, 6, 17, 8, 8, 12, 12, 13, 13, 14, 23];
    for i, x in i3 {
        if x == op { return same3(q, u3[i], size, o3[i], d, n, m); }
    }
    if op >= V_AND && op <= V_BSL {
        // the logical ops: opcode 00011, U and size pick the op
        let us = [0, 0, 0, 1, 1];
        let ss = [0, 1, 2, 0, 1];
        let k = op - V_AND;
        return same3(q, us[k], ss[k], 3, d, n, m);
    }
    if op >= V_FADD && op <= V_FMINNM {
        // size = a:sz, a set for fsub and fminnm
        let us = [0, 0, 1, 1, 0, 0];
        let as = [0, 1, 0, 0, 0, 1];
        let os = [26, 26, 27, 31, 24, 24];
        let k = op - V_FADD;
        return same3(q, us[k], (as[k] << 1) | fsz(arr), os[k], d, n, m);
    }
    if op == V_ZIP1 || op == V_ZIP2 || op == V_UZP2 {
        let opc = if op == V_ZIP1 { 3 } else if op == V_ZIP2 { 7 } else { 5 };
        return 0x0e000800 | q | (size << 22) | (reg(m) << 16) | (opc << 12) | (reg(n) << 5) | reg(d);
    }
    if op >= V_ABS && op <= V_REV32 {
        let us = [0, 1, 0, 0, 1, 1, 0, 0, 1, 1, 1];
        let os = [11, 11, 10, 9, 2, 6, 20, 20, 18, 18, 0];
        let k = op - V_ABS;
        // the "2" forms of the narrowing moves write the high half
        let q2 = if op == V_SQXTN2 || op == V_SQXTUN2 { 1 << 30 } else if op == V_SQXTN || op == V_SQXTUN { 0 } else { q };
        return misc2(q2, us[k], size, os[k], d, n);
    }
    if op >= V_FABS && op <= V_FSQRT {
        let us = [0, 1, 1];
        let os = [15, 15, 31];
        let k = op - V_FABS;
        return misc2(q, us[k], 2 | fsz(arr), os[k], d, n);
    }
    if op == V_SMULL || op == V_SMULL2 || op == V_UMULL {
        let q2 = if op == V_SMULL2 { 1 << 30 } else { 0 };
        let u = if op == V_UMULL { 1 << 29 } else { 0 };
        return 0x0e200000 | q2 | u | (size << 22) | (reg(m) << 16) | (12 << 12) | (reg(n) << 5) | reg(d);
    }
    if op == V_XTN {
        return misc2(0, 0, size, 18, d, n);
    }
    if op >= V_SHL && op <= V_UXTL2 {
        let e = arrBits(arr);
        var u = 0;
        var opc = 0;
        var hb = 0;
        var q2 = q;
        if op == V_SHL {
            opc = 10;
            hb = e + imm;
        } else if op == V_SSHR || op == V_USHR || op == V_SRI {
            if op != V_SSHR { u = 1; }
            if op == V_SRI { opc = 8; }
            hb = 2 * e - imm;
        } else {
            // sshll/ushll by 0
            if op == V_UXTL || op == V_UXTL2 { u = 1; }
            opc = 20;
            hb = e;
            q2 = if op == V_SXTL2 || op == V_UXTL2 { 1 << 30 } else { 0 };
        }
        if imm < 0 || imm > e || (op == V_SHL && imm >= e) || ((op == V_SSHR || op == V_USHR || op == V_SRI) && imm == 0) { panic("neon: {name(op)} by {imm} of {arrName(arr)}"); }
        return 0x0f000400 | q2 | (u << 29) | (hb << 16) | (opc << 11) | (reg(n) << 5) | reg(d);
    }
    if op == V_DUPG {
        return 0x0e000c00 | q | (laneImm5(arr, 0) << 16) | (arm64.enc(n) << 5) | reg(d);
    }
    if op == V_DUPE {
        return 0x0e000400 | q | (laneImm5(arr, imm) << 16) | (reg(n) << 5) | reg(d);
    }
    if op == V_INSG {
        return 0x4e001c00 | (laneImm5(arr, imm) << 16) | (arm64.enc(n) << 5) | reg(d);
    }
    if op == V_INSE {
        let imm4 = (imm >> 4) << size;
        return 0x6e000400 | (laneImm5(arr, imm & 15) << 16) | (imm4 << 11) | (reg(n) << 5) | reg(d);
    }
    if op == V_UMOV {
        let q2 = if size == 3 { 1 << 30 } else { 0 };
        return 0x0e003c00 | q2 | (laneImm5(arr, imm) << 16) | (reg(n) << 5) | arm64.enc(d);
    }
    if op == V_DUPS {
        return 0x5e000400 | (laneImm5(arr, imm) << 16) | (reg(n) << 5) | reg(d);
    }
    if op == V_MOVI {
        if arr == ARR_2D {
            if imm != 0 { panic("neon: movi 2d #{imm}"); }
            return 0x6f00e400 | reg(d);
        }
        let x = imm & 255;
        return 0x0f00e400 | q | ((x >> 5) << 16) | ((x & 31) << 5) | reg(d);
    }
    if op == V_TBL {
        return 0x0e000000 | q | (reg(m) << 16) | (reg(n) << 5) | reg(d);
    }
    if op == V_SHA256H || op == V_SHA256H2 || op == V_SHA256SU1 {
        // 01011110 000 m 0 opcode 00 n d: opcode 100, 101, 110
        let opc = if op == V_SHA256H { 4 } else if op == V_SHA256H2 { 5 } else { 6 };
        return 0x5e000000 | (reg(m) << 16) | (opc << 12) | (reg(n) << 5) | reg(d);
    }
    if op == V_AESE || op == V_AESMC {
        // 01001110 00 10100 0 opcode 10 n d: opcode 00100, 00110
        return (if op == V_AESE { 0x4e284800 } else { 0x4e286800 }) | (reg(n) << 5) | reg(d);
    }
    if op == V_PMULL || op == V_PMULL2 {
        // 0 Q 0 01110 11 1 m 1110 00 n d
        let q2 = if op == V_PMULL2 { 1 << 30 } else { 0 };
        return 0x0ee0e000 | q2 | (reg(m) << 16) | (reg(n) << 5) | reg(d);
    }
    if op == V_SHA256SU0 {
        return 0x5e282800 | (reg(n) << 5) | reg(d);
    }
    if op == V_EXT {
        if imm < 0 || imm > 15 { panic("neon: ext #{imm}"); }
        return 0x2e000000 | q | (reg(m) << 16) | (imm << 11) | (reg(n) << 5) | reg(d);
    }
    panic("neon: bad op {op}");
    0
}

// mov encodes mov vd.16b, vn.16b (orr vd, vn, vn): a whole-register copy.
fn mov(int d, int n) : int { enc(V_ORR, ARR_16B, d, n, n, 0) }
