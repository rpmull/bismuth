// insts: the instruction encoders (a port of compiler/x86/insts.go), as
// methods of asm.Asm.

import mx86.x86;
import mx86.asm;

// ALU operations of the classic 8-op group
const ADD = 0;
const OR = 1;
const ADC = 2;
const SBB = 3;
const AND = 4;
const SUB = 5;
const XOR = 6;
const CMP = 7;

fn aluName(int o) : str {
    let names = ["add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"];
    names[o & 7]
}

// group 3 (F6/F7) unary operations
const NOT = 2;
const NEG = 3;
const MUL = 4;
const IMUL = 5;
const DIV = 6;
const IDIV = 7;

// shifts and rotates
const ROL = 0;
const ROR = 1;
const SHL = 4;
const SHR = 5;
const SAR = 7;

// SSE operations: (mandatory prefix << 8) | opcode byte following 0F
const MOVSS_LOAD = 62224;
const MOVSD_LOAD = 61968;
const MOVAPS = 40;
const MOVAPD = 26152;
const MOVUPS = 16;
const ADDSS = 62296;
const ADDSD = 62040;
const MULSS = 62297;
const MULSD = 62041;
const SUBSS = 62300;
const SUBSD = 62044;
const MINSS = 62301;
const MINSD = 62045;
const DIVSS = 62302;
const DIVSD = 62046;
const MAXSS = 62303;
const MAXSD = 62047;
const SQRTSS = 62289;
const SQRTSD = 62033;
const ANDPS = 84;
const ANDPD = 26196;
const ANDNPS = 85;
const ANDNPD = 26197;
const ORPS = 86;
const ORPD = 26198;
const XORPS = 87;
const XORPD = 26199;
const UCOMISS = 46;
const UCOMISD = 26158;
const CVTSS2SD = 62298;
const CVTSD2SS = 62042;
const PXOR = 26351;
// packed (SIMD) operations; SHUFPS, SHUFPD, PSHUFD, CMPPS and CMPPD take
// an imm8 (sseImm)
const ADDPS = 88;
const ADDPD = 26200;
const SUBPS = 92;
const SUBPD = 26204;
const MULPS = 89;
const MULPD = 26201;
const DIVPS = 94;
const DIVPD = 26206;
const MINPS = 93;
const MINPD = 26205;
const MAXPS = 95;
const MAXPD = 26207;
const SQRTPS = 81;
const SQRTPD = 26193;
const UNPCKLPS = 20;
const UNPCKLPD = 26132;
const MOVLHPS = 22;
const MOVHLPS = 18;
const SHUFPS = 198;
const SHUFPD = 26310;
const PSHUFD = 26224;
const CMPPS = 194;
const CMPPD = 26306;
// packed 32-bit integer operations (SSE2, integer vectors)
const PADDD = 26366;
const PSUBD = 26362;
const PAND = 26331;
const POR = 26347;
const PUNPCKLDQ = 26210;
const PUNPCKHDQ = 26218;
const PUNPCKLQDQ = 26220;
const PUNPCKHQDQ = 26221;
// packed 8-, 16- and 32-bit integer operations of SSE2 (66 0F op): the
// integer VOps of I32X4s; pmuludq multiplies the even 32-bit lanes into
// 64-bit products, pandn is dst = ~dst & src
const PADDB = 26364;
const PADDW = 26365;
const PSUBB = 26360;
const PSUBW = 26361;
const PADDUSB = 26332;
const PSUBUSB = 26328;
const PADDSW = 26349;
const PSUBSW = 26345;
const PMULLW = 26325;
const PMULHW = 26341;
const PMULUDQ = 26356;
const PMADDWD = 26357;
const PSADBW = 26358;
const PMINUB = 26330;
const PMAXUB = 26334;
const PMINSW = 26346;
const PMAXSW = 26350;
const PCMPEQB = 26228;
const PCMPEQW = 26229;
const PCMPEQD = 26230;
const PCMPGTB = 26212;
const PCMPGTW = 26213;
const PCMPGTD = 26214;
const PACKSSDW = 26219;
const PACKUSWB = 26215;
const PUNPCKLBW = 26208;
const PUNPCKHBW = 26216;
const PUNPCKLWD = 26209;
const PUNPCKHWD = 26217;
const PANDN = 26335;
const PSLLW = 26353;
const PSRLW = 26321;
const PSRAW = 26337;
const PSLLW_I = 419441;
const PSRLW_I = 157297;
const PSRAW_I = 288369;
// the 64-bit lane ops: paddq, psubq, shifts by an XMM register's count
// and by an imm8 (66 0F 73 /6, /2); pmuludq is above
const PADDQ = 26324;
const PSUBQ = 26363;
const PSLLQ = 26355;
const PSRLQ = 26323;
const PSLLQ_I = 419443;
const PSRLQ_I = 157299;
// shuffles of the low and the high four 16-bit words (imm8, sseImm)
const PSHUFLW = 62064;
const PSHUFHW = 62320;
// shifts of every lane by the count in the low 64 bits of an XMM register
const PSLLD = 26354;
const PSRLD = 26322;
const PSRAD = 26338;
// shifts by an imm8 (sseShift): 66 0F 72 with the ModRM.reg extension
// (6, 2, 4) above the 16 bits of the opcode
const PSLLD_I = 419442;
const PSRLD_I = 157298;
const PSRAD_I = 288370;
// shifts of the whole register by imm8 bytes (psrldq, pslldq: 66 0F 73
// /3, /7)
const PSRLDQ_I = 222835;
const PSLLDQ_I = 484979;

// sseUnary reports whether the legacy SSE op reads only its source (its
// VEX form leaves vvvv unused): the moves, the packed square roots, the
// word and dword shuffles and the compares that set flags.
fn sseUnary(int op) : bool {
    op == MOVAPS || op == MOVAPD || op == MOVUPS || op == SQRTPS || op == SQRTPD || op == PSHUFD || op == PSHUFLW || op == PSHUFHW || op == UCOMISS || op == UCOMISD
}

// SSSE3's pshufb (66 0F38 00), the one legacy SSE op of the 0F38 map
// (SSE_0F38 marks the map; sse encodes it): the program runs it only
// after asking CPUID (std.core's u8x16.shuffle)
const SSE_0F38 = 16777216;
const PSHUFB = 16803328;

// SSE_NP38 marks the ops of map 0F38 without a prefix, the SHA
// extensions (sse encodes them, without a VEX form, which they have not):
// sha256rnds2 (0F38 CB, with xmm0 an implicit third operand), sha256msg1
// (0F38 CC) and sha256msg2 (0F38 CD). SSE_0F3A marks map 0F3A's 66-
// prefixed ops with an imm8 (sseImm): palignr (66 0F3A 0F, SSSE3).
const SSE_NP38 = 33554432;
const SHA256RNDS2 = 33554635;
const SHA256MSG1 = 33554636;
const SHA256MSG2 = 33554637;
const SSE_0F3A = 67108864;
const PALIGNR = 67108879;
// pclmulqdq (66 0F3A 44 ib, PCLMULQDQ): imm bit 0 picks dst's 64-bit
// half, bit 4 src's
const PCLMULQDQ = 67108932;
// AES-NI's aesenc and aesenclast (66 0F38 DC, DD, sse; VEX vaesenc and
// vaesenclast in a function that uses AVX): the program asks CPUID first
const AESENC = 16803548;
const AESENCLAST = 16803549;

// isSseShift reports whether op is a shift by an imm8 (sseShift).
fn isSseShift(int op) : bool { op & (SSE_0F38 | SSE_NP38 | SSE_0F3A) == 0 && op >> 16 != 0 }

// VEX-encoded (AVX and AVX2) instructions, for vex: the opcode byte, the
// opcode map (VEX_0F, VEX_0F38, VEX_0F3A) at bit 8, the implied prefix
// (VEX_66, VEX_F3, VEX_F2) at bit 10, and the form: VEX_NDS ops take two
// sources (vvvv and r/m), VEX_UNARY ones one (r/m), and VEX_EXT ones (the
// shifts by an imm8) shift r/m into vvvv with an opcode extension (bits
// 12..14) in ModRM.reg; VEX_IMM8 marks a trailing imm8; VEX_STORE ones
// (with VEX_UNARY) write their r/m operand from the register in ModRM.reg
// (insts.vex's dst).
const VEX_0F = 256;
const VEX_0F38 = 512;
const VEX_0F3A = 768;
const VEX_66 = 1024;
const VEX_F3 = 2048;
const VEX_F2 = 3072;
const VEX_NDS = 0;
const VEX_UNARY = 65536;
const VEX_EXT = 131072;
const VEX_IMM8 = 262144;
const VEX_STORE = 524288;
const VPADDD = 1534;
const VPSUBD = 1530;
const VPAND = 1499;
const VPOR = 1515;
const VPXOR = 1519;
const VPANDN = 1503;
const VPUNPCKLDQ = 1378;
const VPUNPCKHDQ = 1386;
const VPUNPCKLQDQ = 1388;
const VPUNPCKHQDQ = 1389;
// shifts of every lane by the count in the low 64 bits of an XMM register
const VPSLLD = 1522;
const VPSRLD = 1490;
const VPSRAD = 1506;
// shifts by an imm8: 66 0F 72 /6, /2, /4
const VPSLLD_I = 419186;
const VPSRLD_I = 402802;
const VPSRAD_I = 410994;
// the byte shifts of each 128-bit half by an imm8: 66 0F 73 /3, /7
const VPSRLDQ_I = 406899;
const VPSLLDQ_I = 423283;
// AVX2's forms of the SSE2 integer operations above (66 0F op, two
// sources), and of SSE4.1's and SSSE3's (66 0F38 op): vpmulld, vpminsd,
// vpmaxsd, vpminud, vpmaxud, and the one-source vpabsw and vpabsd; the
// 16-bit shifts by an imm8 are 66 0F 71 /6, /2, /4
const VPADDB = 1532;
const VPADDW = 1533;
const VPSUBB = 1528;
const VPSUBW = 1529;
const VPADDUSB = 1500;
const VPSUBUSB = 1496;
const VPADDSW = 1517;
const VPSUBSW = 1513;
const VPMULLW = 1493;
const VPMULHW = 1509;
const VPMADDWD = 1525;
const VPSADBW = 1526;
const VPMINUB = 1498;
const VPMAXUB = 1502;
const VPMINSW = 1514;
const VPMAXSW = 1518;
const VPCMPEQB = 1396;
const VPCMPEQW = 1397;
const VPCMPEQD = 1398;
const VPCMPGTB = 1380;
const VPCMPGTW = 1381;
const VPCMPGTD = 1382;
const VPACKSSDW = 1387;
const VPACKUSWB = 1383;
const VPUNPCKLBW = 1376;
const VPUNPCKHBW = 1384;
const VPUNPCKLWD = 1377;
const VPUNPCKHWD = 1385;
const VPSLLW = 1521;
const VPSRLW = 1489;
const VPSRAW = 1505;
const VPMULLD = 1600;
const VPSIGNW = 1545;
const VPSIGND = 1546;
const VPHADDW = 1537;
const VPHADDD = 1538;
const VPMINSD = 1593;
const VPMAXSD = 1597;
const VPMINUD = 1595;
const VPMAXUD = 1599;
const VPABSW = 67101;
const VPABSD = 67102;
const VPSLLW_I = 419185;
const VPSRLW_I = 402801;
const VPSRAW_I = 410993;
// the 64-bit lane ops: vpaddq, vpsubq, vpmuludq (the even 32-bit lanes'
// 64-bit products), shifts by an XMM register's count and by an imm8 (66
// 0F 73 /6, /2)
const VPADDQ = 1492;
const VPSUBQ = 1531;
const VPMULUDQ = 1524;
const VPSLLQ = 1523;
const VPSRLQ = 1491;
const VPSLLQ_I = 419187;
const VPSRLQ_I = 402803;
// vpshufb (66 0F38 00), vperm2i128 (66 0F3A 46 ib), vpbroadcastd (66
// 0F38 58, from an XMM register or 4 bytes), vpshufd (66 0F 70 ib), movd
// xmm, r32 (66 0F 6E), movdqu load and store (F3 0F 6F, 7F; the store's
// r/m is its destination), movaps (0F 28) and pxor of a register with
// itself to zero it
const VPSHUFB = 1536;
const VPERM2I128 = 264006;
const VPBROADCASTD = 67160;
const VPSHUFD = 329072;
const VMOVD = 66926;
const VMOVDQU = 67951;
const VMOVDQU_ST = 67967;
const VMOVAPS = 65832;
// vmovups xmm, m128 and m128, xmm (0F 10, 11; the store's r/m is its
// destination)
const VMOVUPS = 65808;
const VMOVUPS_ST = 65809;
// vpextrd r/m32, xmm, imm8 and vextracti128 xmm/m128, ymm, imm8 (66 0F3A
// 16 and 39: VEX_STORE), vpinsrd xmm, xmm, r/m32, imm8 and vinserti128
// ymm, ymm, xmm/m128, imm8 (66 0F3A 22 and 38)
const VPEXTRD = 853782;
const VEXTRACTI128 = 853817;
const VPINSRD = 263970;
const VINSERTI128 = 263992;

fn vexName(int op) : str {
    match op {
        1534 => "vpaddd",
        1530 => "vpsubd",
        1499 => "vpand",
        1515 => "vpor",
        1519 => "vpxor",
        1503 => "vpandn",
        1378 => "vpunpckldq",
        1386 => "vpunpckhdq",
        1388 => "vpunpcklqdq",
        1389 => "vpunpckhqdq",
        1522 => "vpslld",
        1490 => "vpsrld",
        1506 => "vpsrad",
        419186 => "vpslld",
        402802 => "vpsrld",
        410994 => "vpsrad",
        406899 => "vpsrldq",
        423283 => "vpslldq",
        1536 => "vpshufb",
        264006 => "vperm2i128",
        67160 => "vpbroadcastd",
        329072 => "vpshufd",
        66926 => "vmovd",
        67951 => "vmovdqu",
        67967 => "vmovdqu",
        65832 => "vmovaps",
        65808 => "vmovups",
        65809 => "vmovups",
        853782 => "vpextrd",
        853817 => "vextracti128",
        263970 => "vpinsrd",
        263992 => "vinserti128",
        1532 => "vpaddb",
        1533 => "vpaddw",
        1528 => "vpsubb",
        1529 => "vpsubw",
        1500 => "vpaddusb",
        1496 => "vpsubusb",
        1517 => "vpaddsw",
        1513 => "vpsubsw",
        1493 => "vpmullw",
        1509 => "vpmulhw",
        1525 => "vpmaddwd",
        1526 => "vpsadbw",
        1498 => "vpminub",
        1502 => "vpmaxub",
        1514 => "vpminsw",
        1518 => "vpmaxsw",
        1396 => "vpcmpeqb",
        1397 => "vpcmpeqw",
        1398 => "vpcmpeqd",
        1380 => "vpcmpgtb",
        1381 => "vpcmpgtw",
        1382 => "vpcmpgtd",
        1387 => "vpackssdw",
        1383 => "vpackuswb",
        1376 => "vpunpcklbw",
        1384 => "vpunpckhbw",
        1377 => "vpunpcklwd",
        1385 => "vpunpckhwd",
        1521 => "vpsllw",
        1489 => "vpsrlw",
        1505 => "vpsraw",
        1600 => "vpmulld",
        1545 => "vpsignw",
        1546 => "vpsignd",
        1537 => "vphaddw",
        1538 => "vphaddd",
        1593 => "vpminsd",
        1597 => "vpmaxsd",
        1595 => "vpminud",
        1599 => "vpmaxud",
        67101 => "vpabsw",
        67102 => "vpabsd",
        419185 => "vpsllw",
        402801 => "vpsrlw",
        410993 => "vpsraw",
        1492 => "vpaddq",
        1531 => "vpsubq",
        1524 => "vpmuludq",
        1523 => "vpsllq",
        1491 => "vpsrlq",
        419187 => "vpsllq",
        402803 => "vpsrlq",
        _ => "vex({op})",
    }
}

fn sseName(int op) : str {
    match op {
        62224 => "movss",
        61968 => "movsd",
        40 => "movaps",
        26152 => "movapd",
        16 => "movups",
        62296 => "addss",
        62040 => "addsd",
        62297 => "mulss",
        62041 => "mulsd",
        62300 => "subss",
        62044 => "subsd",
        62301 => "minss",
        62045 => "minsd",
        62302 => "divss",
        62046 => "divsd",
        62303 => "maxss",
        62047 => "maxsd",
        62289 => "sqrtss",
        62033 => "sqrtsd",
        84 => "andps",
        26196 => "andpd",
        85 => "andnps",
        26197 => "andnpd",
        86 => "orps",
        26198 => "orpd",
        87 => "xorps",
        26199 => "xorpd",
        46 => "ucomiss",
        26158 => "ucomisd",
        62298 => "cvtss2sd",
        62042 => "cvtsd2ss",
        88 => "addps",
        26200 => "addpd",
        92 => "subps",
        26204 => "subpd",
        89 => "mulps",
        26201 => "mulpd",
        94 => "divps",
        26206 => "divpd",
        93 => "minps",
        26205 => "minpd",
        95 => "maxps",
        26207 => "maxpd",
        81 => "sqrtps",
        26193 => "sqrtpd",
        20 => "unpcklps",
        26132 => "unpcklpd",
        22 => "movlhps",
        18 => "movhlps",
        198 => "shufps",
        26310 => "shufpd",
        26224 => "pshufd",
        194 => "cmpps",
        26306 => "cmppd",
        26366 => "paddd",
        26362 => "psubd",
        26331 => "pand",
        26347 => "por",
        26210 => "punpckldq",
        26218 => "punpckhdq",
        26220 => "punpcklqdq",
        26221 => "punpckhqdq",
        62064 => "pshuflw",
        62320 => "pshufhw",
        26354 => "pslld",
        26322 => "psrld",
        26338 => "psrad",
        419442 => "pslld",
        157298 => "psrld",
        222835 => "psrldq",
        484979 => "pslldq",
        288370 => "psrad",
        16803328 => "pshufb",
        16803548 => "aesenc",
        16803549 => "aesenclast",
        33554635 => "sha256rnds2",
        33554636 => "sha256msg1",
        33554637 => "sha256msg2",
        67108879 => "palignr",
        67108932 => "pclmulqdq",
        26364 => "paddb",
        26365 => "paddw",
        26360 => "psubb",
        26361 => "psubw",
        26332 => "paddusb",
        26328 => "psubusb",
        26349 => "paddsw",
        26345 => "psubsw",
        26325 => "pmullw",
        26341 => "pmulhw",
        26356 => "pmuludq",
        26357 => "pmaddwd",
        26358 => "psadbw",
        26330 => "pminub",
        26334 => "pmaxub",
        26346 => "pminsw",
        26350 => "pmaxsw",
        26228 => "pcmpeqb",
        26229 => "pcmpeqw",
        26230 => "pcmpeqd",
        26212 => "pcmpgtb",
        26213 => "pcmpgtw",
        26214 => "pcmpgtd",
        26219 => "packssdw",
        26215 => "packuswb",
        26208 => "punpcklbw",
        26216 => "punpckhbw",
        26209 => "punpcklwd",
        26217 => "punpckhwd",
        26335 => "pandn",
        26353 => "psllw",
        26321 => "psrlw",
        26337 => "psraw",
        419441 => "psllw",
        157297 => "psrlw",
        288369 => "psraw",
        26324 => "paddq",
        26363 => "psubq",
        26355 => "psllq",
        26323 => "psrlq",
        419443 => "psllq",
        157299 => "psrlq",
        _ => "pxor",
    }
}

// cmpss/cmpsd predicates
const CMP_EQ = 0;
const CMP_LT = 1;
const CMP_LE = 2;
const CMP_UNORD = 3;
const CMP_NEQ = 4;
const CMP_NLT = 5;
const CMP_NLE = 6;
const CMP_ORD = 7;

// sizePfx is the operand-size prefix for a size (0x66 for 2 bytes, else
// none); prefixes are passed as (bytes, count) with the first byte lowest.
fn sizePfx(int size) : int { if size == 2 { 102 } else { 0 } }
fn sizePfxN(int size) : int { if size == 2 { 1 } else { 0 } }

impl asm.Asm {
    // encode emits one instruction of the general form
    //
    //	[prefixes] [REX] opcode ModRM [SIB] [disp] [imm]
    //
    // reg is the ModRM.reg field (a register number or an opcode
    // extension), regIsReg says whether it names a register (for the
    // byte-register REX rule), rm is the register or memory operand.
    // byteOp marks 8-bit operand size. opc holds nopc opcode bytes, the
    // first lowest.
    fn encode(ref self, int pfx, int npfx, bool w, int opc, int nopc, int reg0, bool regIsReg, view x86.Operand rm, bool byteOp, int immSize, int imm) {
        var k = 0;
        while k < npfx {
            ref self.byte1(pfx >> (8 * k));
            k += 1;
        }
        var reg = reg0;
        var rex = 0;
        if w { rex |= 8; }
        if reg & 8 != 0 { rex |= 4; }
        var needRex = false;
        if byteOp && regIsReg && reg >= 4 && reg <= 7 { needRex = true; }
        if rm.kind == x86.K_REG {
            let r = x86.num(rm.reg);
            if r & 8 != 0 { rex |= 1; }
            if byteOp && r >= 4 && r <= 7 && x86.isGPR(rm.reg) { needRex = true; }
        } else if rm.kind == x86.K_MEM {
            let m = rm.mem;
            if !x86.isRIP(m) {
                if m.base != x86.NOREG && x86.hi(m.base) != 0 { rex |= 1; }
                if m.index != x86.NOREG && x86.hi(m.index) != 0 { rex |= 2; }
            }
        } else {
            ref self.setErr("x86: bad r/m operand {x86.operandString(rm)}");
            return;
        }
        if rex != 0 || needRex { ref self.byte1(64 | rex); }
        k = 0;
        while k < nopc {
            ref self.byte1(opc >> (8 * k));
            k += 1;
        }
        ref self.modrm(reg & 7, rm, immSize, imm);
    }

    // modrm emits the ModRM byte with field reg (its low 3 bits), the SIB
    // byte and displacement rm needs, and the immediate.
    fn modrm(ref self, int reg, view x86.Operand rm, int immSize, int imm) {
        if rm.kind == x86.K_REG {
            ref self.byte1(192 | (reg << 3) | x86.low(rm.reg));
            ref self.imm(immSize, imm);
            return;
        }
        let m = rm.mem;
        if x86.isRIP(m) {
            ref self.byte1((reg << 3) | 5);
            let pos = self.buf.len();
            ref self.imm(4, 0);
            ref self.imm(immSize, imm);
            let end = self.buf.len();
            if m.sym != "" {
                var kind = x86.REL_PC32;
                if m.got { kind = x86.REL_GOTPC32; }
                ref self.relocs.push(x86.Reloc { off: pos, kind: kind, sym: m.sym, addend: m.disp - (end - pos) });
            } else {
                ref self.addFixup(pos, end, m.label, m.disp);
            }
            return;
        }
        var scale = m.scale;
        if scale == 0 { scale = 1; }
        var ss = 0;
        if scale == 1 { ss = 0; } else if scale == 2 { ss = 1; } else if scale == 4 { ss = 2; } else if scale == 8 { ss = 3; } else { ref self.setErr("x86: bad scale {scale}"); }
        if m.index == x86.RSP { ref self.setErr("x86: rsp cannot be an index register"); }
        let disp = m.disp;
        if m.base == x86.NOREG {
            // [index*scale + disp32] or [disp32]
            var idx = 4;
            if m.index != x86.NOREG { idx = x86.low(m.index); }
            ref self.byte1((reg << 3) | 4);
            ref self.byte1((ss << 6) | (idx << 3) | 5);
            ref self.imm(4, disp);
            ref self.imm(immSize, imm);
            return;
        }
        var mod = 0;
        if disp == 0 && x86.low(m.base) != 5 { mod = 0; } else if x86.fitsInt8(disp) { mod = 1; } else { mod = 2; }
        if m.index == x86.NOREG && x86.low(m.base) != 4 {
            ref self.byte1((mod << 6) | (reg << 3) | x86.low(m.base));
        } else {
            var idx = 4;
            if m.index != x86.NOREG { idx = x86.low(m.index); }
            ref self.byte1((mod << 6) | (reg << 3) | 4);
            ref self.byte1((ss << 6) | (idx << 3) | x86.low(m.base));
        }
        if mod == 1 { ref self.imm(1, disp); } else if mod == 2 { ref self.imm(4, disp); }
        ref self.imm(immSize, imm);
    }

    // enc is encode with the operand-size prefix of size.
    fn enc(ref self, int size, bool w, int opc, int nopc, int reg, bool regIsReg, view x86.Operand rm, bool byteOp, int immSize, int imm) {
        ref self.encode(sizePfx(size), sizePfxN(size), w, opc, nopc, reg, regIsReg, rm, byteOp, immSize, imm);
    }

    fn checkSize(ref self, int size) {
        if size != 1 && size != 2 && size != 4 && size != 8 { ref self.setErr("x86: bad operand size {size}"); }
    }

    // alu emits op dst, src. dst is a register or memory; src is a
    // register, immediate or (if dst is a register) memory.
    fn alu(ref self, int op, int size, view x86.Operand dst, view x86.Operand src) {
        ref self.checkSize(size);
        let w = size == 8;
        let b = size == 1;
        let base = op << 3;
        if src.kind == x86.K_REG {
            if dst.kind != x86.K_REG && dst.kind != x86.K_MEM {
                ref self.setErr("x86: {aluName(op)}: bad dst");
                return;
            }
            var opc = base | 1;
            if b { opc = base; }
            ref self.enc(size, w, opc, 1, x86.num(src.reg), true, dst, b, 0, 0);
        } else if src.kind == x86.K_MEM {
            if dst.kind != x86.K_REG {
                ref self.setErr("x86: {aluName(op)}: mem,mem");
                return;
            }
            var opc = base | 3;
            if b { opc = base | 2; }
            ref self.enc(size, w, opc, 1, x86.num(dst.reg), true, src, b, 0, 0);
        } else if src.kind == x86.K_IMM {
            let x = src.imm;
            if b {
                if dst.kind == x86.K_REG && dst.reg == x86.RAX {
                    ref self.byte1(base | 4);
                    ref self.byte1(x);
                    return;
                }
                ref self.encode(0, 0, false, 128, 1, op, false, dst, true, 1, x);
            } else if x86.fitsInt8(x) {
                ref self.enc(size, w, 131, 1, op, false, dst, false, 1, x);
            } else {
                var isz = 4;
                if size == 2 {
                    isz = 2;
                } else if !x86.fitsInt32(x) {
                    ref self.setErr("x86: {aluName(op)}: immediate {x} out of range");
                }
                if dst.kind == x86.K_REG && dst.reg == x86.RAX {
                    if size == 2 { ref self.byte1(102); }
                    if w { ref self.byte1(72); }
                    ref self.byte1(base | 5);
                    ref self.imm(isz, x);
                    return;
                }
                ref self.enc(size, w, 129, 1, op, false, dst, false, isz, x);
            }
        } else {
            ref self.setErr("x86: {aluName(op)}: bad src");
        }
    }

    // mov emits mov dst, src for any combination except mem,mem. A 64-bit
    // immediate move to a register picks the shortest encoding.
    fn mov(ref self, int size, view x86.Operand dst, view x86.Operand src) {
        ref self.checkSize(size);
        let w = size == 8;
        let b = size == 1;
        if src.kind == x86.K_REG {
            var opc = 137;
            if b { opc = 136; }
            ref self.enc(size, w, opc, 1, x86.num(src.reg), true, dst, b, 0, 0);
        } else if src.kind == x86.K_MEM {
            if dst.kind != x86.K_REG {
                ref self.setErr("x86: mov mem,mem");
                return;
            }
            var opc = 139;
            if b { opc = 138; }
            ref self.enc(size, w, opc, 1, x86.num(dst.reg), true, src, b, 0, 0);
        } else if src.kind == x86.K_IMM {
            let x = src.imm;
            if dst.kind == x86.K_REG {
                let r = dst.reg;
                if size == 8 {
                    if x >= 0 && x <= 4294967295 {
                        ref self.movRegImm(4, r, x);
                    } else if x86.fitsInt32(x) {
                        ref self.encode(0, 0, true, 199, 1, 0, false, dst, false, 4, x);
                    } else {
                        ref self.movRegImm(8, r, x);
                    }
                } else {
                    ref self.movRegImm(size, r, x);
                }
                return;
            }
            if size == 1 {
                ref self.encode(0, 0, false, 198, 1, 0, false, dst, true, 1, x);
            } else if size == 2 {
                ref self.encode(102, 1, false, 199, 1, 0, false, dst, false, 2, x);
            } else {
                if size == 8 && !x86.fitsInt32(x) { ref self.setErr("x86: mov mem64, imm {x} out of range"); }
                ref self.encode(0, 0, w, 199, 1, 0, false, dst, false, 4, x);
            }
        } else {
            ref self.setErr("x86: mov: bad src");
        }
    }

    // movRegImm emits the B0+r / B8+r forms.
    fn movRegImm(ref self, int size, int r, int x) {
        if size == 2 { ref self.byte1(102); }
        var rex = 0;
        if size == 8 { rex |= 8; }
        if x86.hi(r) != 0 { rex |= 1; }
        if rex != 0 || (size == 1 && r >= 4 && r <= 7) { ref self.byte1(64 | rex); }
        if size == 1 { ref self.byte1(176 | x86.low(r)); } else { ref self.byte1(184 | x86.low(r)); }
        ref self.imm(size, x);
    }

    // movAbs emits movabs r64, imm64 (always the 10-byte form).
    fn movAbs(ref self, int r, int x) { ref self.movRegImm(8, r, x); }

    // movzx emits a zero-extending move from srcSize (1 or 2) to dstSize;
    // with srcSize 4 it emits mov r32, r/m32.
    fn movzx(ref self, int dstSize, int dst, int srcSize, view x86.Operand src) {
        if srcSize == 1 {
            ref self.enc(dstSize, dstSize == 8, 46607, 2, x86.num(dst), true, src, true, 0, 0);
        } else if srcSize == 2 {
            ref self.enc(dstSize, dstSize == 8, 46863, 2, x86.num(dst), true, src, false, 0, 0);
        } else if srcSize == 4 {
            ref self.mov(4, x86.R(dst), src);
        } else {
            ref self.setErr("x86: movzx from size {srcSize}");
        }
    }

    // movsx emits a sign-extending move from srcSize (1, 2 or 4) to dstSize.
    fn movsx(ref self, int dstSize, int dst, int srcSize, view x86.Operand src) {
        if srcSize == 1 {
            ref self.enc(dstSize, dstSize == 8, 48655, 2, x86.num(dst), true, src, true, 0, 0);
        } else if srcSize == 2 {
            ref self.enc(dstSize, dstSize == 8, 48911, 2, x86.num(dst), true, src, false, 0, 0);
        } else if srcSize == 4 {
            if dstSize != 8 {
                ref self.mov(4, x86.R(dst), src);
                return;
            }
            ref self.encode(0, 0, true, 99, 1, x86.num(dst), true, src, false, 0, 0);
        } else {
            ref self.setErr("x86: movsx from size {srcSize}");
        }
    }

    // movsxd emits movsxd r64, r/m32.
    fn movsxd(ref self, int dst, view x86.Operand src) { ref self.movsx(8, dst, 4, src); }

    // lea emits lea dst, [m] (size 4 or 8).
    fn lea(ref self, int size, int dst, view x86.Mem m) {
        ref self.enc(size, size == 8, 141, 1, x86.num(dst), true, x86.M(m), false, 0, 0);
    }

    // test emits test dst, src (src register or immediate).
    fn test(ref self, int size, view x86.Operand dst, view x86.Operand src) {
        ref self.checkSize(size);
        let b = size == 1;
        let w = size == 8;
        if src.kind == x86.K_REG {
            var opc = 133;
            if b { opc = 132; }
            ref self.enc(size, w, opc, 1, x86.num(src.reg), true, dst, b, 0, 0);
        } else if src.kind == x86.K_IMM {
            var isz = size;
            if size == 8 { isz = 4; }
            if dst.kind == x86.K_REG && dst.reg == x86.RAX {
                if size == 2 { ref self.byte1(102); }
                if w { ref self.byte1(72); }
                if b { ref self.byte1(168); } else { ref self.byte1(169); }
                ref self.imm(isz, src.imm);
                return;
            }
            var opc = 247;
            if b { opc = 246; }
            ref self.enc(size, w, opc, 1, 0, false, dst, b, isz, src.imm);
        } else {
            ref self.setErr("x86: test: bad src");
        }
    }

    // imul2 emits imul dst, src (dst = dst*src), size 2, 4 or 8.
    fn imul2(ref self, int size, int dst, view x86.Operand src) {
        ref self.enc(size, size == 8, 44815, 2, x86.num(dst), true, src, false, 0, 0);
    }

    // bitScan emits bsr dst, src (reverse: the index of the highest one
    // bit) or bsf dst, src (the lowest); ZF is set, and dst left as it
    // was, when src is 0.
    fn bitScan(ref self, bool reverse, int size, int dst, view x86.Operand src) {
        ref self.enc(size, size == 8, if reverse { 48399 } else { 48143 }, 2, x86.num(dst), true, src, false, 0, 0);
    }

    // bswap reverses the bytes of register r (0F C8+r).
    fn bswap(ref self, int size, int r) {
        let n = x86.num(r);
        var rex = 0;
        if size == 8 { rex = rex | 8; }
        if n & 8 != 0 { rex = rex | 1; }
        if rex != 0 { ref self.byte1(64 | rex); }
        ref self.byte1(15);
        ref self.byte1(200 + (n & 7));
    }

    // imul3 emits imul dst, src, imm (dst = src*imm).
    fn imul3(ref self, int size, int dst, view x86.Operand src, int x) {
        if x86.fitsInt8(x) {
            ref self.enc(size, size == 8, 107, 1, x86.num(dst), true, src, false, 1, x);
            return;
        }
        var isz = 4;
        if size == 2 { isz = 2; }
        ref self.enc(size, size == 8, 105, 1, x86.num(dst), true, src, false, isz, x);
    }

    // unary emits not/neg/mul/imul/div/idiv on a register or memory operand.
    fn unary(ref self, int op, int size, view x86.Operand dst) {
        ref self.checkSize(size);
        var opc = 247;
        if size == 1 { opc = 246; }
        ref self.enc(size, size == 8, opc, 1, op, false, dst, size == 1, 0, 0);
    }

    // cqo sign-extends rax into rdx:rax; cdq eax into edx:eax.
    fn cqo(ref self) {
        ref self.byte1(72);
        ref self.byte1(153);
    }

    fn cdq(ref self) { ref self.byte1(153); }

    // shiftImm emits op dst, imm.
    fn shiftImm(ref self, int op, int size, view x86.Operand dst, int n) {
        let b = size == 1;
        if n == 1 {
            var opc = 209;
            if b { opc = 208; }
            ref self.enc(size, size == 8, opc, 1, op, false, dst, b, 0, 0);
            return;
        }
        var opc = 193;
        if b { opc = 192; }
        ref self.enc(size, size == 8, opc, 1, op, false, dst, b, 1, n & 255);
    }

    // shiftCL emits op dst, cl.
    fn shiftCL(ref self, int op, int size, view x86.Operand dst) {
        let b = size == 1;
        var opc = 211;
        if b { opc = 210; }
        ref self.enc(size, size == 8, opc, 1, op, false, dst, b, 0, 0);
    }

    // setcc emits setcc r/m8.
    fn setcc(ref self, int c, view x86.Operand dst) {
        ref self.encode(0, 0, false, 15 | ((144 | c) << 8), 2, 0, false, dst, true, 0, 0);
    }

    // cmov emits cmovcc dst, src (size 2, 4 or 8).
    fn cmov(ref self, int c, int size, int dst, view x86.Operand src) {
        ref self.enc(size, size == 8, 15 | ((64 | c) << 8), 2, x86.num(dst), true, src, false, 0, 0);
    }

    // jmpInd emits jmp r/m64.
    fn jmpInd(ref self, view x86.Operand target) {
        ref self.encode(0, 0, false, 255, 1, 4, false, target, false, 0, 0);
    }

    // callInd emits call r/m64.
    fn callInd(ref self, view x86.Operand target) {
        ref self.encode(0, 0, false, 255, 1, 2, false, target, false, 0, 0);
    }

    fn ret(ref self) { ref self.byte1(195); }

    fn push(ref self, int r) {
        if x86.hi(r) != 0 { ref self.byte1(65); }
        ref self.byte1(80 | x86.low(r));
    }

    fn pop(ref self, int r) {
        if x86.hi(r) != 0 { ref self.byte1(65); }
        ref self.byte1(88 | x86.low(r));
    }

    fn ud2(ref self) {
        ref self.byte1(15);
        ref self.byte1(11);
    }

    fn hlt(ref self) { ref self.byte1(244); }

    fn int3(ref self) { ref self.byte1(204); }

    fn mfence(ref self) {
        ref self.byte1(15);
        ref self.byte1(174);
        ref self.byte1(240);
    }

    fn pause(ref self) {
        ref self.byte1(243);
        ref self.byte1(144);
    }

    // repMovsb copies rcx bytes from [rsi] to [rdi]; repStosb stores al.
    fn repMovsb(ref self) {
        ref self.byte1(243);
        ref self.byte1(164);
    }

    fn repStosb(ref self) {
        ref self.byte1(243);
        ref self.byte1(170);
    }

    // xadd emits [lock] xadd dst, src.
    fn xadd(ref self, bool lock, int size, view x86.Operand dst, int src) {
        var opc = 193;
        if size == 1 { opc = 192; }
        ref self.encode(lockPfx(lock, size), lockPfxN(lock, size), size == 8, 15 | (opc << 8), 2, x86.num(src), true, dst, size == 1, 0, 0);
    }

    // xchg emits xchg dst, src (implicitly locked when dst is memory).
    fn xchg(ref self, int size, view x86.Operand dst, int src) {
        var opc = 135;
        if size == 1 { opc = 134; }
        ref self.enc(size, size == 8, opc, 1, x86.num(src), true, dst, size == 1, 0, 0);
    }

    // cmpxchg emits [lock] cmpxchg dst, src (compares with rax).
    fn cmpxchg(ref self, bool lock, int size, view x86.Operand dst, int src) {
        var opc = 177;
        if size == 1 { opc = 176; }
        ref self.encode(lockPfx(lock, size), lockPfxN(lock, size), size == 8, 15 | (opc << 8), 2, x86.num(src), true, dst, size == 1, 0, 0);
    }

    // sse emits op dst, src where dst is an XMM register and src is an XMM
    // register or memory.
    fn sse(ref self, int op, int dst, view x86.Operand src) {
        if op & SSE_NP38 != 0 {
            // NP 0F 38 op: legacy SSE even in a VEX function
            ref self.encode(0, 0, false, 15 | (56 << 8) | ((op & 255) << 16), 3, x86.num(dst), true, src, false, 0, 0);
            return;
        }
        if op & SSE_0F38 != 0 {
            // 66 0F 38 op; as VEX, the same op of map 0F38
            if self.vexSse {
                ref self.vex(VEX_0F38 | VEX_66 | (op & 255), 16, dst, dst, src, 0);
                return;
            }
            ref self.encode(102, 1, false, 15 | (56 << 8) | ((op & 255) << 16), 3, x86.num(dst), true, src, false, 0, 0);
            return;
        }
        if self.vexSse {
            ref self.vexLegacy(op >> 8, false, op & 255, dst, if sseUnary(op) { 0 } else { dst }, src, false, 0);
            return;
        }
        let p = op >> 8;
        var np = 0;
        if p != 0 { np = 1; }
        ref self.encode(p, np, false, 15 | ((op & 255) << 8), 2, x86.num(dst), true, src, false, 0, 0);
    }

    // sseImm emits op dst, src, imm8 (shufps, shufpd, pshufd, cmpps,
    // cmppd).
    fn sseImm(ref self, int op, int dst, view x86.Operand src, int imm) {
        if op & SSE_0F3A != 0 {
            // 66 0F 3A op ib; as VEX, the same op of map 0F3A
            if self.vexSse {
                ref self.vex(VEX_0F3A | VEX_66 | VEX_IMM8 | (op & 255), 16, dst, dst, src, imm);
                return;
            }
            ref self.encode(102, 1, false, 15 | (58 << 8) | ((op & 255) << 16), 3, x86.num(dst), true, src, false, 1, imm & 255);
            return;
        }
        if self.vexSse {
            ref self.vexLegacy(op >> 8, false, op & 255, dst, if sseUnary(op) { 0 } else { dst }, src, true, imm);
            return;
        }
        let p = op >> 8;
        var np = 0;
        if p != 0 { np = 1; }
        ref self.encode(p, np, false, 15 | ((op & 255) << 8), 2, x86.num(dst), true, src, false, 1, imm & 255);
    }

    // sseShift emits a shift of every lane of dst by imm8 (PSLLD_I,
    // PSRLD_I, PSRAD_I).
    fn sseShift(ref self, int op, int dst, int imm) {
        let p = (op >> 8) & 255;
        if self.vexSse {
            // VEX: vvvv is the destination, r/m the source
            ref self.vexLegacy(p, false, op & 255, op >> 16, dst, x86.R(dst), true, imm);
            return;
        }
        ref self.encode(p, 1, false, 15 | ((op & 255) << 8), 2, op >> 16, false, x86.R(dst), false, 1, imm & 255);
    }

    // vex emits VEX-encoded op (VPADDD...) of length l (16: xmm, 32: ymm)
    // with destination dst: for a VEX_NDS op, dst = src1 op src2 (src2 a
    // register or memory); for a VEX_UNARY op, dst = op src2 (src1 is
    // unused); for a VEX_EXT op, dst = src2 shifted (by imm). The store
    // VMOVDQU_ST writes register dst to src2.
    fn vex(ref self, int op, int l, int dst, int src1, view x86.Operand src2, int imm) {
        let unary = op & VEX_UNARY != 0;
        let ext = op & VEX_EXT != 0;
        let reg = if ext { (op >> 12) & 7 } else { x86.num(dst) };
        var vvvv = 0;
        if ext { vvvv = x86.num(dst); } else if !unary { vvvv = x86.num(src1); }
        // inverted R, X, B: the high bits of ModRM.reg, SIB.index and the
        // r/m register or base
        var r = 1;
        var xb = 1;
        var bb = 1;
        if !ext && x86.num(dst) & 8 != 0 { r = 0; }
        if src2.kind == x86.K_REG {
            if x86.num(src2.reg) & 8 != 0 { bb = 0; }
        } else if src2.kind == x86.K_MEM {
            let m = src2.mem;
            if !x86.isRIP(m) {
                if m.base != x86.NOREG && x86.hi(m.base) != 0 { bb = 0; }
                if m.index != x86.NOREG && x86.hi(m.index) != 0 { xb = 0; }
            }
        } else {
            ref self.setErr("x86: bad r/m operand {x86.operandString(src2)}");
            return;
        }
        let mapv = (op >> 8) & 3;
        let pp = (op >> 10) & 3;
        let lb = if l == 32 { 4 } else { 0 };
        let tail = ((~vvvv & 15) << 3) | lb | pp;
        if xb == 1 && bb == 1 && mapv == 1 {
            ref self.byte1(197);
            ref self.byte1((r << 7) | tail);
        } else {
            ref self.byte1(196);
            ref self.byte1((r << 7) | (xb << 6) | (bb << 5) | mapv);
            ref self.byte1(tail);
        }
        ref self.byte1(op & 255);
        ref self.modrm(reg & 7, src2, if op & VEX_IMM8 != 0 { 1 } else { 0 }, imm & 255);
    }

    // vexLegacy emits the VEX.128 form of the legacy SSE instruction with
    // mandatory prefix pfx (0, 0x66, 0xF3, 0xF2), opcode opb after 0F and
    // REX.W w: ModRM.reg is reg, r/m is rm and vvvv the extra source (0,
    // encoded as 1111, for the one-source forms). The two-operand SSE
    // forms, dst op= src, are dst = vvvv op src with vvvv = dst.
    fn vexLegacy(ref self, int pfx, bool w, int opb, int reg, int vvvv, view x86.Operand rm, bool hasImm, int imm) {
        let pp = if pfx == 102 { 1 } else if pfx == 243 { 2 } else if pfx == 242 { 3 } else { 0 };
        let r = if reg & 8 != 0 { 0 } else { 1 };
        var xb = 1;
        var bb = 1;
        if rm.kind == x86.K_REG {
            if x86.num(rm.reg) & 8 != 0 { bb = 0; }
        } else if rm.kind == x86.K_MEM {
            let m = rm.mem;
            if !x86.isRIP(m) {
                if m.base != x86.NOREG && x86.hi(m.base) != 0 { bb = 0; }
                if m.index != x86.NOREG && x86.hi(m.index) != 0 { xb = 0; }
            }
        } else {
            ref self.setErr("x86: bad r/m operand {x86.operandString(rm)}");
            return;
        }
        let tail = ((~vvvv & 15) << 3) | pp;
        if !w && xb == 1 && bb == 1 {
            ref self.byte1(197);
            ref self.byte1((r << 7) | tail);
        } else {
            ref self.byte1(196);
            ref self.byte1((r << 7) | (xb << 6) | (bb << 5) | 1);
            ref self.byte1((if w { 128 } else { 0 }) | tail);
        }
        ref self.byte1(opb);
        ref self.modrm(reg & 7, rm, if hasImm { 1 } else { 0 }, imm & 255);
    }

    // vzeroupper clears the upper halves of the ymm registers, so SSE code
    // after AVX code pays no transition.
    fn vzeroupper(ref self) {
        ref self.byte1(197);
        ref self.byte1(248);
        ref self.byte1(119);
    }

    // cpuid: eax, ebx, ecx, edx from leaf eax, subleaf ecx.
    fn cpuid(ref self) {
        ref self.byte1(15);
        ref self.byte1(162);
    }

    // xgetbv: edx:eax from extended control register ecx.
    fn xgetbv(ref self) {
        ref self.byte1(15);
        ref self.byte1(1);
        ref self.byte1(208);
    }

    // movss and movsd move between an XMM register and memory/XMM.
    fn movss(ref self, view x86.Operand dst, view x86.Operand src) { ref self.movScalar(243, dst, src); }

    fn movsd(ref self, view x86.Operand dst, view x86.Operand src) { ref self.movScalar(242, dst, src); }

    fn movScalar(ref self, int p, view x86.Operand dst, view x86.Operand src) {
        if self.vexSse {
            if dst.kind == x86.K_REG {
                // between registers movss/movsd merge into dst's other lanes
                let v = if src.kind == x86.K_REG { x86.num(dst.reg) } else { 0 };
                ref self.vexLegacy(p, false, 16, x86.num(dst.reg), v, src, false, 0);
            } else {
                ref self.vexLegacy(p, false, 17, x86.num(src.reg), 0, dst, false, 0);
            }
            return;
        }
        if dst.kind == x86.K_REG {
            ref self.encode(p, 1, false, 4111, 2, x86.num(dst.reg), true, src, false, 0, 0);
            return;
        }
        ref self.encode(p, 1, false, 4367, 2, x86.num(src.reg), true, dst, false, 0, 0);
    }

    // movups emits movups (unaligned 16-byte move) in either direction.
    fn movups(ref self, view x86.Operand dst, view x86.Operand src) {
        if self.vexSse {
            if dst.kind == x86.K_REG {
                ref self.vexLegacy(0, false, 16, x86.num(dst.reg), 0, src, false, 0);
            } else {
                ref self.vexLegacy(0, false, 17, x86.num(src.reg), 0, dst, false, 0);
            }
            return;
        }
        if dst.kind == x86.K_REG {
            ref self.encode(0, 0, false, 4111, 2, x86.num(dst.reg), true, src, false, 0, 0);
            return;
        }
        ref self.encode(0, 0, false, 4367, 2, x86.num(src.reg), true, dst, false, 0, 0);
    }

    // movaps emits movaps xmm, xmm/m128 (register copy).
    fn movaps(ref self, int dst, view x86.Operand src) { ref self.sse(MOVAPS, dst, src); }

    // movq emits movq xmm, xmm/m64 (F3 0F 7E: the upper 8 bytes cleared)
    // or movq m64, xmm (66 0F D6): the low 8 bytes of a vector.
    fn movq(ref self, view x86.Operand dst, view x86.Operand src) {
        if dst.kind == x86.K_REG {
            if self.vexSse {
                ref self.vexLegacy(243, false, 126, x86.num(dst.reg), 0, src, false, 0);
                return;
            }
            ref self.encode(243, 1, false, 32271, 2, x86.num(dst.reg), true, src, false, 0, 0);
            return;
        }
        if self.vexSse {
            ref self.vexLegacy(102, false, 214, x86.num(src.reg), 0, dst, false, 0);
            return;
        }
        ref self.encode(102, 1, false, 54799, 2, x86.num(src.reg), true, dst, false, 0, 0);
    }

    // movdToXMM emits movd (size 4) / movq (size 8) xmm, r/m.
    fn movdToXMM(ref self, int size, int dst, view x86.Operand src) {
        if self.vexSse {
            ref self.vexLegacy(102, size == 8, 110, dst, 0, src, false, 0);
            return;
        }
        ref self.encode(102, 1, size == 8, 28175, 2, x86.num(dst), true, src, false, 0, 0);
    }

    // movdFromXMM emits movd (size 4) / movq (size 8) r/m, xmm.
    fn movdFromXMM(ref self, int size, view x86.Operand dst, int src) {
        if self.vexSse {
            ref self.vexLegacy(102, size == 8, 126, src, 0, dst, false, 0);
            return;
        }
        ref self.encode(102, 1, size == 8, 32271, 2, x86.num(src), true, dst, false, 0, 0);
    }

    // cvtsi2s emits cvtsi2ss (dbl false) / cvtsi2sd xmm, r/m.
    fn cvtsi2s(ref self, bool dbl, int srcSize, int dst, view x86.Operand src) {
        var p = 243;
        if dbl { p = 242; }
        if self.vexSse {
            ref self.vexLegacy(p, srcSize == 8, 42, dst, dst, src, false, 0);
            return;
        }
        ref self.encode(p, 1, srcSize == 8, 10767, 2, x86.num(dst), true, src, false, 0, 0);
    }

    // cvtts2si emits cvttss2si (dbl false) / cvttsd2si r, xmm/m.
    fn cvtts2si(ref self, bool dbl, int dstSize, int dst, view x86.Operand src) {
        var p = 243;
        if dbl { p = 242; }
        if self.vexSse {
            ref self.vexLegacy(p, dstSize == 8, 44, dst, 0, src, false, 0);
            return;
        }
        ref self.encode(p, 1, dstSize == 8, 11279, 2, x86.num(dst), true, src, false, 0, 0);
    }

    // cmps emits cmpss (dbl false) / cmpsd dst, src, pred.
    fn cmps(ref self, bool dbl, int pred, int dst, view x86.Operand src) {
        var p = 243;
        if dbl { p = 242; }
        if self.vexSse {
            ref self.vexLegacy(p, false, 194, dst, dst, src, true, pred);
            return;
        }
        ref self.encode(p, 1, false, 49679, 2, x86.num(dst), true, src, false, 1, pred);
    }
}

fn lockPfx(bool lock, int size) : int {
    var p = 0;
    var n = 0;
    if size == 2 {
        p = 102;
        n = 1;
    }
    if lock { p |= 240 << (8 * n); }
    p
}

fn lockPfxN(bool lock, int size) : int {
    var n = 0;
    if size == 2 { n += 1; }
    if lock { n += 1; }
    n
}
