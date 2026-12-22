// mesp.xtensa: the Xtensa instruction encodings of the ESP32 and ESP32-S3
// (LX6 and LX7: windowed registers, density, MUL32 and DIV32, the
// single-precision FPU), the narrow forms and the branches' sizes, and an
// assembler of text for the runtime's stubs.

import mesp.asm32;
import mesp.ops as me;
import mesp.rv32;

// rrr is the 24-bit format most operations have.
fn rrr(int op2, int op1, int r, int s, int t) : int { (op2 << 20) | (op1 << 16) | (r << 12) | (s << 8) | (t << 4) }
// rri8 has an 8-bit immediate.
fn rri8(int op0, int r, int s, int t, int k) : int { ((k & 255) << 16) | (r << 12) | (s << 8) | (t << 4) | op0 }

fn add(int d, int a, int b) : int { rrr(8, 0, d, a, b) }
fn or(int d, int a, int b) : int { rrr(2, 0, d, a, b) }
fn mov(int d, int s) : int { or(d, s, s) }
fn rsil(int d, int level) : int { 0x6000 | (level << 8) | (d << 4) }
fn wsrPs(int s) : int { 0x130000 | (230 << 8) | (s << 4) }
fn addi(int d, int a, int k) : int { rri8(2, 12, a, d, k) }
fn addmi(int d, int a, int k) : int { rri8(2, 13, a, d, k >> 8) }
fn movi(int d, int k) : int { rri8(2, 10, (k >> 8) & 15, d, k) }
fn l32i(int d, int a, int k) : int { rri8(2, 2, a, d, k >> 2) }
fn s32i(int s, int a, int k) : int { rri8(2, 6, a, s, k >> 2) }
fn extui(int d, int s, int sh, int n) : int { rrr(n - 1, 4 | (sh >> 4), d, sh & 15, s) }
fn slli(int d, int s, int k) : int { rrr((32 - k) >> 4, 1, d, s, (32 - k) & 15) }
fn srai(int d, int s, int k) : int { rrr(2 | (k >> 4), 1, d, k & 15, s) }
fn srli(int d, int s, int k) : int { if k < 16 { rrr(4, 1, d, k, s) } else { extui(d, s, k, 32 - k) } }
fn entry(int a, int n) : int { 0x36 | (a << 8) | ((n >> 3) << 12) }
fn callx(int n, int a) : int { 0xC0 | (n << 4) | (a << 8) }
// l32r with the literal off bytes from the aligned pc
fn l32r(int d, int off) : int { 1 | (d << 4) | (((off >> 2) & 0xFFFF) << 8) }

const RETW = 0x90;
const RSYNC = 0x2010;
const MEMW = 0x20C0;

// branches without their offsets
fn brr(int r, int s, int t) : int { 7 | (r << 12) | (s << 8) | (t << 4) }
fn brz(int m, int s) : int { 0x16 | (m << 6) | (s << 8) }
fn bri(int m, int s, int k) : int { 0x26 | (m << 6) | (s << 8) | (k << 12) }
fn briu(int m, int s, int k) : int { 0x36 | (m << 6) | (s << 8) | (k << 12) }
// bt (or bf) of b0
fn bbool(bool t) : int { 0x76 | (if t { 0x1000 } else { 0 }) }

// narrow is instruction w's 16-bit form, or -1.
fn narrow(int w) : int {
    let op0 = w & 15;
    let t = (w >> 4) & 15;
    let s = (w >> 8) & 15;
    let r = (w >> 12) & 15;
    if op0 == 0 {
        if w >> 16 == 0x80 { return 0xA | (t << 4) | (s << 8) | (r << 12); }
        if w >> 16 == 0x20 && s == t && r != 0 { return 0xD | (r << 4) | (s << 8); }
        if w >> 16 == 0x20 && s == t { return 0xD | (s << 8); }
        if w == RETW { return 0xF01D; }
        if w == 0x80 { return 0xF00D; }
        return -1;
    }
    if op0 != 2 { return -1; }
    let k = (w >> 16) & 255;
    if (r == 2 || r == 6) && k <= 15 { return (if r == 2 { 8 } else { 9 }) | (t << 4) | (s << 8) | (k << 12); }
    if r == 12 {
        if k >= 1 && k <= 15 { return 0xB | (k << 4) | (s << 8) | (t << 12); }
        if k == 255 { return 0xB | (s << 8) | (t << 12); }
        return -1;
    }
    if r == 10 {
        let x = rv32.sx((s << 8) | k, 12);
        if x >= -32 && x <= 95 { return 0xC | (t << 8) | ((x & 15) << 12) | ((x & 0x70)); }
    }
    -1
}

// ---------------------------------------------------------------- branches

fn isZ(int w) : bool { (w & 0x3F) == 0x16 }

fn minSize(int w) : int { if isZ(w) && (w >> 6) & 3 < 2 { 2 } else { 3 } }

// sizeFor is the size branch w, of size n now, needs to jump d bytes from
// its start. A jump of 6 bytes, and a branch of 9, go through a literal
// (farJump).
fn sizeFor(int w, int n, int d) : int {
    let o = d - 4;
    if w == 6 { return if o >= -131000 && o < 131000 { 3 } else { 6 }; }
    if n == 2 && o >= 0 && o < 64 { return 2; }
    let lim = if isZ(w) { 2048 } else { 128 };
    if n <= 3 && o >= -lim && o < lim { return 3; }
    if o < -131000 || o > 131000 { return 9; }
    6
}

// isFar tells a branch whose size sizeFor took for a literal's jump.
fn isFar(int w, int n) : bool { n == 9 || w == 6 && n == 6 }

// putFar writes branch w as a jump to the address in XT_SCRATCH, which the
// l32r before it (for the caller to write, at the offset returned) loads.
fn putFar(ref List<u8> out, int w) : int {
    if w != 6 { putBranch(ref out, invert(w), 3, 9); }
    let at = out.len();
    asm32.put(ref out, 0, 3);
    asm32.put(ref out, 0xA0 | (me.XT_SCRATCH << 8), 3);
    at
}

fn invert(int w) : int {
    if (w & 15) == 7 { return w ^ 0x8000; }
    if (w & 0xFF) == 0x76 { return w ^ 0x1000; }
    w ^ 0x40
}

fn putBranch(ref List<u8> out, int w, int n, int d) {
    let o = d - 4;
    if w == 6 {
        asm32.put(ref out, w | ((o & 0x3FFFF) << 6), 3);
        return;
    }
    if n == 2 {
        let c = 0xC | (((w >> 6) & 1) << 6) | 0x80 | (w & 0xF00) | ((o & 15) << 12) | (o & 0x30);
        asm32.put(ref out, c, 2);
        return;
    }
    if n == 3 {
        asm32.put(ref out, if isZ(w) { w | ((o & 0xFFF) << 12) } else { w | ((o & 255) << 16) }, 3);
        return;
    }
    putBranch(ref out, invert(w), 3, 6);
    putBranch(ref out, 6, 3, d - 3);
}

// ---------------------------------------------------------------- text

// li writes the constant x to register d.
fn li(ref asm32.Asm a, int d, int x0) {
    let x = rv32.sx(x0, 32);
    if x >= -2048 && x <= 2047 { ref a.emit(movi(d, x)); } else { ref a.l32r(d, "", x); }
}

fn reg(view str s) : int {
    if s == "sp" { return 1; }
    let n = s.sub(1, s.len()).parseInt().or(99);
    if n > 15 || !(s.startsWith("a") || s.startsWith("f") || s.startsWith("b")) { panic("xtensa: bad register {s}"); }
    n
}

// sreg is a special register's number.
fn sreg(view str s) : int {
    match s {
        "lbeg" => 0,
        "lend" => 1,
        "lcount" => 2,
        "sar" => 3,
        "br" => 4,
        "scompare1" => 12,
        "atomctl" => 99,
        "windowbase" => 72,
        "windowstart" => 73,
        "epc1" => 177,
        "epc2" => 178,
        "epc3" => 179,
        "epc4" => 180,
        "depc" => 192,
        "eps2" => 194,
        "eps3" => 195,
        "excsave1" => 209,
        "excsave2" => 210,
        "excsave3" => 211,
        "cpenable" => 224,
        "interrupt" => 226,
        "intset" => 226,
        "intclear" => 227,
        "intenable" => 228,
        "ps" => 230,
        "vecbase" => 231,
        "exccause" => 232,
        "ccount" => 234,
        "prid" => 235,
        "excvaddr" => 238,
        "ccompare0" => 240,
        "ccompare1" => 241,
        "ccompare2" => 242,
        _ => {
            panic("xtensa: bad special register {s}");
            0
        },
    }
}

// line assembles instruction m with operands o; false if m is not known.
fn line(ref asm32.Asm a, view str m, view List<str> o) : bool {
    let three = match m {
        "add" => 0x80,
        "sub" => 0xC0,
        "and" => 0x10,
        "or" => 0x20,
        "xor" => 0x30,
        "addx4" => 0xA0,
        "src" => 0x81,
        "movnez" => 0x93,
        "moveqz" => 0x83,
        _ => -1,
    };
    if three >= 0 {
        ref a.emit((three << 16) | (reg(o[0]) << 12) | (reg(o[1]) << 8) | (reg(o[2]) << 4));
        return true;
    }
    let mem = match m {
        "l32i" => 2,
        "s32i" => 6,
        "s32c1i" => 14,
        "lsi" => 16,
        "ssi" => 20,
        _ => -1,
    };
    if mem >= 0 {
        ref a.emit(rri8(if mem >= 16 { 3 } else { 2 }, mem & 15, reg(o[1]), reg(o[0]), rv32.num(o[2]) >> 2));
        return true;
    }
    if m == "l8ui" || m == "s8i" {
        ref a.emit(rri8(2, if m == "s8i" { 4 } else { 0 }, reg(o[1]), reg(o[0]), rv32.num(o[2])));
        return true;
    }
    if m == "l32e" || m == "s32e" {
        ref a.emit(rrr(if m == "s32e" { 4 } else { 0 }, 9, (rv32.num(o[2]) >> 2) + 16, reg(o[1]), reg(o[0])));
        return true;
    }
    if m.startsWith("rsr.") || m.startsWith("wsr.") || m.startsWith("xsr.") {
        let op = if m.startsWith("r") { 0x030000 } else if m.startsWith("w") { 0x130000 } else { 0x610000 };
        ref a.emit(op | (sreg(m.sub(4, m.len())) << 8) | (reg(o[0]) << 4));
        return true;
    }
    match m {
        "li" => { li(ref a, reg(o[0]), rv32.num(o[1])); },
        "la" => { ref a.l32r(reg(o[0]), o[1], 0); },
        "mov" => { ref a.emit(mov(reg(o[0]), reg(o[1]))); },
        "addi" => { ref a.emit(addi(reg(o[0]), reg(o[1]), rv32.num(o[2]))); },
        "addmi" => { ref a.emit(addmi(reg(o[0]), reg(o[1]), rv32.num(o[2]))); },
        "slli" => { ref a.emit(slli(reg(o[0]), reg(o[1]), rv32.num(o[2]))); },
        "srli" => { ref a.emit(srli(reg(o[0]), reg(o[1]), rv32.num(o[2]))); },
        "extui" => { ref a.emit(extui(reg(o[0]), reg(o[1]), rv32.num(o[2]), rv32.num(o[3]))); },
        "ssl" => { ref a.emit(0x401000 | (reg(o[0]) << 8)); },
        "ssr" => { ref a.emit(0x400000 | (reg(o[0]) << 8)); },
        "sll" => { ref a.emit(0xA10000 | (reg(o[0]) << 12) | (reg(o[1]) << 8)); },
        "srl" => { ref a.emit(0x910000 | (reg(o[0]) << 12) | (reg(o[1]) << 4)); },
        "neg" => { ref a.emit(0x600000 | (reg(o[0]) << 12) | (reg(o[1]) << 4)); },
        "entry" => { ref a.emit(entry(reg(o[0]), rv32.num(o[1]))); },
        "retw" => { ref a.emit(RETW); },
        "ret" => { ref a.emit(0x80); },
        "jx" => { ref a.emit(0xA0 | (reg(o[0]) << 8)); },
        "callx0" => { ref a.emit(callx(0, reg(o[0]))); },
        "callx4" => { ref a.emit(callx(1, reg(o[0]))); },
        "callx8" => { ref a.emit(callx(2, reg(o[0]))); },
        "rotw" => { ref a.emit(0x408000 | ((rv32.num(o[0]) & 15) << 4)); },
        "rsil" => { ref a.emit(rsil(reg(o[0]), rv32.num(o[1]))); },
        "waiti" => { ref a.emit(0x7000 | (rv32.num(o[0]) << 8)); },
        "rur" => { ref a.emit(0xE30000 | (reg(o[0]) << 12) | (rv32.num(o[1]) << 4)); },
        "wur" => { ref a.emit(0xF30000 | (rv32.num(o[1]) << 8) | (reg(o[0]) << 4)); },
        "rfi" => { ref a.emit(0x3010 | (rv32.num(o[0]) << 8)); },
        "rfe" => { ref a.emit(0x3000); },
        "rfwo" => { ref a.emit(0x3400); },
        "rfwu" => { ref a.emit(0x3500); },
        "rsync" => { ref a.emit(RSYNC); },
        "isync" => { ref a.emit(0x2000); },
        "esync" => { ref a.emit(0x2020); },
        "dsync" => { ref a.emit(0x2030); },
        "memw" => { ref a.emit(MEMW); },
        "simcall" => { ref a.emit(0x5100); },
        "break" => { ref a.emit(0x4000 | (1 << 8) | (15 << 4)); },
        "nop" => { ref a.emit(0x20F0); },
        _ => { return false; },
    }
    true
}

// cond is the branch m's instruction, and the label's operand index in at.
fn cond(view str m, view List<str> o, ref int at) : int {
    at = 1;
    let z = match m {
        "beqz" => 0,
        "bnez" => 1,
        "bltz" => 2,
        "bgez" => 3,
        _ => -1,
    };
    if z >= 0 { return brz(z, reg(o[0])); }
    at = 2;
    let r = match m {
        "bnone" => 0,
        "beq" => 1,
        "blt" => 2,
        "bltu" => 3,
        "bany" => 8,
        "bne" => 9,
        "bge" => 10,
        "bgeu" => 11,
        _ => -1,
    };
    if r >= 0 { return brr(r, reg(o[0]), reg(o[1])); }
    if m == "bbci" || m == "bbsi" {
        let k = rv32.num(o[1]);
        return brr((if m == "bbci" { 6 } else { 14 }) | (k >> 4), reg(o[0]), k & 15);
    }
    -1
}
