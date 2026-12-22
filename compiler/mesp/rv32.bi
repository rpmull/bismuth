// mesp.rv32: RV32IMAC instruction encodings, the 16-bit forms and the
// branches' sizes, and an assembler of text for the runtime's stubs.

import mesp.asm32;

const ZERO = 0;
const RA = 1;
const SP = 2;

fn rtype(int op, int f3, int f7, int d, int a, int b) : int { op | (d << 7) | (f3 << 12) | (a << 15) | (b << 20) | (f7 << 25) }
fn itype(int op, int f3, int d, int a, int k) : int { op | (d << 7) | (f3 << 12) | (a << 15) | ((k & 0xFFF) << 20) }
fn stype(int f3, int a, int b, int k) : int { 0x23 | ((k & 31) << 7) | (f3 << 12) | (a << 15) | (b << 20) | (((k >> 5) & 127) << 25) }
fn lui(int d, int hi20) : int { 0x37 | (d << 7) | ((hi20 & 0xFFFFF) << 12) }
fn addi(int d, int a, int k) : int { itype(0x13, 0, d, a, k) }
fn add(int d, int a, int b) : int { rtype(0x33, 0, 0, d, a, b) }
fn lw(int d, int a, int k) : int { itype(3, 2, d, a, k) }
fn sw(int b, int a, int k) : int { stype(2, a, b, k) }
fn jalr(int d, int a, int k) : int { itype(0x67, 0, d, a, k) }
// a branch of the given funct3 without its offset
fn br(int f3, int a, int b) : int { 0x63 | (f3 << 12) | (a << 15) | (b << 20) }

fn hi20(int x) : int { ((x + 0x800) >> 12) & 0xFFFFF }
fn lo12(int x) : int { ((x & 0xFFF) ^ 0x800) - 0x800 }

fn sx(int x, int bits) : int { (x << (64 - bits)) >> (64 - bits) }
fn small(int r) : bool { r >= 8 && r <= 15 }

// compress is instruction w's 16-bit form, or -1.
fn compress(int w) : int {
    let op = w & 127;
    let d = (w >> 7) & 31;
    let f3 = (w >> 12) & 7;
    let a = (w >> 15) & 31;
    let b = (w >> 20) & 31;
    let k = sx(w >> 20, 12);
    let k6 = k >= -32 && k <= 31;
    let i6 = ((k & 32) << 7) | ((k & 31) << 2);
    if op == 0x13 {
        if f3 == 0 {
            if d == 0 { return if w == 0x13 { 1 } else { -1 }; }
            if a == 0 { return if k6 { 0x4001 | i6 | (d << 7) } else { -1 }; }
            if k == 0 { return 0x8002 | (d << 7) | (a << 2); }
            if d == a && k6 { return 1 | i6 | (d << 7); }
            if d == 2 && a == 2 && k % 16 == 0 && k >= -512 && k <= 496 {
                return 0x6101 | ((k & 512) << 3) | ((k & 16) << 2) | ((k & 64) >> 1) | ((k & 384) >> 4) | ((k & 32) >> 3);
            }
            if a == 2 && small(d) && k > 0 && k <= 1020 && k % 4 == 0 {
                return ((k & 48) << 7) | ((k & 960) << 1) | ((k & 4) << 4) | ((k & 8) << 2) | ((d - 8) << 2);
            }
            return -1;
        }
        if f3 == 1 && d == a && d != 0 && b != 0 { return 2 | (d << 7) | (b << 2); }
        if d == a && small(d) {
            if f3 == 5 && b != 0 { return 0x8001 | ((w >> 30) & 1) << 10 | ((d - 8) << 7) | (b << 2); }
            if f3 == 7 && k6 { return 0x8801 | i6 | ((d - 8) << 7); }
        }
        return -1;
    }
    if op == 0x37 {
        let h = sx(w >> 12, 20);
        if d != 0 && d != 2 && h != 0 && h >= -32 && h <= 31 { return 0x6001 | ((h & 32) << 7) | ((h & 31) << 2) | (d << 7); }
        return -1;
    }
    if op == 0x33 {
        let f7 = (w >> 25) & 127;
        if f7 == 0 && f3 == 0 && d != 0 {
            if a == 0 && b != 0 { return 0x8002 | (d << 7) | (b << 2); }
            if d == a && b != 0 { return 0x9002 | (d << 7) | (b << 2); }
            if d == b && a != 0 { return 0x9002 | (d << 7) | (a << 2); }
            return -1;
        }
        var y = b;
        if d != a {
            if d != b || f3 == 0 { return -1; }
            y = a;
        }
        if !small(d) || !small(y) { return -1; }
        let base = 0x8C01 | ((d - 8) << 7) | ((y - 8) << 2);
        if f7 == 32 && f3 == 0 { return base; }
        if f7 != 0 { return -1; }
        if f3 == 4 { return base | 0x20; }
        if f3 == 6 { return base | 0x40; }
        if f3 == 7 { return base | 0x60; }
        return -1;
    }
    if op == 3 && f3 == 2 && k >= 0 && k % 4 == 0 {
        if a == 2 && d != 0 && k <= 252 { return 0x4002 | ((k & 32) << 7) | ((k & 28) << 2) | ((k & 192) >> 4) | (d << 7); }
        if small(a) && small(d) && k <= 124 { return 0x4000 | ((k & 56) << 7) | ((k & 4) << 4) | ((k & 64) >> 1) | ((a - 8) << 7) | ((d - 8) << 2); }
        return -1;
    }
    if op == 0x23 && f3 == 2 {
        let s = sx((((w >> 25) & 127) << 5) | d, 12);
        if s < 0 || s % 4 != 0 { return -1; }
        if a == 2 && s <= 252 { return 0xC002 | ((s & 60) << 7) | ((s & 192) << 1) | (b << 2); }
        if small(a) && small(b) && s <= 124 { return 0xC000 | ((s & 56) << 7) | ((s & 4) << 4) | ((s & 64) >> 1) | ((a - 8) << 7) | ((b - 8) << 2); }
        return -1;
    }
    if w == 0x100073 { return 0x9002; }
    if op == 0x67 && k == 0 && a != 0 {
        if d == 0 { return 0x8002 | (a << 7); }
        if d == 1 { return 0x9002 | (a << 7); }
    }
    -1
}

// ---------------------------------------------------------------- branches

fn zeroTest(int w) : bool {
    // beq or bne of a compressed-form register with x0
    (w & 127) == 0x63 && ((w >> 13) & 3) == 0 && ((w >> 20) & 31) == 0 && small((w >> 15) & 31)
}

fn minSize(int w) : int { if w == 0x6F || zeroTest(w) { 2 } else { 4 } }

// sizeFor is the size branch w, of size n now, needs to jump d bytes.
fn sizeFor(int w, int n, int d) : int {
    if w == 0x6F {
        if n == 2 && d >= -2048 && d < 2048 { return 2; }
        return if d >= -1048576 && d < 1048576 { 4 } else { -1 };
    }
    if n == 2 && d >= -256 && d < 256 { return 2; }
    if n <= 4 && d >= -4096 && d < 4096 { return 4; }
    8
}

fn jImm(int d) : int { ((d & 0x100000) << 11) | (d & 0xFF000) | ((d & 0x800) << 9) | ((d & 0x7FE) << 20) }
fn bImm(int d) : int { ((d & 0x1000) << 19) | ((d & 0x7E0) << 20) | ((d & 0x1E) << 7) | ((d & 0x800) >> 4) }

fn putBranch(ref List<u8> o, int w, int n, int d) {
    if w == 0x6F {
        if n == 4 {
            asm32.put(ref o, w | jImm(d), 4);
            return;
        }
        let c = 0xA001 | ((d & 0x800) << 1) | ((d & 16) << 7) | ((d & 0x300) << 1) | ((d & 0x400) >> 2) | ((d & 64) << 1) | ((d & 128) >> 1) | ((d & 14) << 2) | ((d & 32) >> 3);
        asm32.put(ref o, c, 2);
        return;
    }
    if n == 2 {
        let ne = (w >> 12) & 1;
        let a = ((w >> 15) & 31) - 8;
        let c = 0xC001 | (ne << 13) | (a << 7) | ((d & 256) << 4) | ((d & 24) << 7) | ((d & 192) >> 1) | ((d & 6) << 2) | ((d & 32) >> 3);
        asm32.put(ref o, c, 2);
        return;
    }
    if n == 4 {
        asm32.put(ref o, w | bImm(d), 4);
        return;
    }
    // the inverse branch over a jump
    asm32.put(ref o, (w ^ 0x1000) | bImm(8), 4);
    asm32.put(ref o, 0x6F | jImm(d - 4), 4);
}

// ---------------------------------------------------------------- text

fn reg(view str s) : int {
    let names = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11", "t3", "t4", "t5", "t6"];
    for i in 0..32 {
        if s == names[i] { return i; }
    }
    panic("rv32: bad register {s}");
    0
}

// li writes the constant x to register d.
fn li(ref asm32.Asm a, int d, int x0) {
    let x = sx(x0, 32);
    let lo = lo12(x);
    if x == lo {
        ref a.emit(addi(d, 0, x));
        return;
    }
    ref a.emit(lui(d, hi20(x)));
    if lo != 0 { ref a.emit(addi(d, d, lo)); }
}

fn la(ref asm32.Asm a, int d, str s, int off) {
    ref a.reloc(asm32.R_HI20, s, off);
    ref a.wide(lui(d, 0));
    ref a.reloc(asm32.R_LO12I, s, off);
    ref a.wide(addi(d, d, 0));
}

// line assembles instruction m with operands o, off a memory operand's
// offset; false if m is not known. mem operands are "off(reg)".
fn line(ref asm32.Asm a, view str m, view List<str> o) : bool {
    let f3 = match m {
        "lb" => 0,
        "lh" => 1,
        "lw" => 2,
        "lbu" => 4,
        "lhu" => 5,
        "sw" => 10,
        "sh" => 9,
        "sb" => 8,
        _ => -1,
    };
    if f3 >= 0 {
        let p = o[1].find("(") ?? 0;
        let k = o[1].sub(0, p).parseInt().or(0);
        let b = reg(o[1].sub(p + 1, o[1].len() - 1));
        ref a.emit(if f3 >= 8 { stype(f3 - 8, b, reg(o[0]), k) } else { itype(3, f3, reg(o[0]), b, k) });
        return true;
    }
    let i3 = match m {
        "addi" => 0,
        "xori" => 4,
        "ori" => 6,
        "andi" => 7,
        "slli" => 1,
        "srli" => 5,
        _ => -1,
    };
    if i3 >= 0 {
        ref a.emit(itype(0x13, i3, reg(o[0]), reg(o[1]), num(o[2])));
        return true;
    }
    let r3 = match m {
        "add" => 0,
        "sub" => 0,
        "xor" => 4,
        "or" => 6,
        "and" => 7,
        "sll" => 1,
        "srl" => 5,
        _ => -1,
    };
    if r3 >= 0 {
        ref a.emit(rtype(0x33, r3, if m == "sub" { 32 } else { 0 }, reg(o[0]), reg(o[1]), reg(o[2])));
        return true;
    }
    match m {
        "li" => { li(ref a, reg(o[0]), num(o[1])); },
        "la" => { la(ref a, reg(o[0]), o[1], 0); },
        "mv" => { ref a.emit(addi(reg(o[0]), reg(o[1]), 0)); },
        "ret" => { ref a.emit(jalr(0, RA, 0)); },
        "jr" => { ref a.emit(jalr(0, reg(o[0]), 0)); },
        "jalr" => { ref a.emit(jalr(RA, reg(o[0]), 0)); },
        "call" => {
            ref a.reloc(asm32.R_CALL, o[0], 0);
            ref a.wide(0x97);
            ref a.wide(jalr(RA, RA, 0));
        },
        // a jump of 4 bytes, for a table of them
        "near" => {
            ref a.reloc(4, o[0], 0);
            ref a.wide(0x6F);
        },
        "tail" => {
            la(ref a, 30, o[0], 0);
            ref a.emit(jalr(0, 30, 0));
        },
        "csrr" => { ref a.emit(itype(0x73, 2, reg(o[0]), 0, num(o[1]))); },
        "csrw" => { ref a.emit(itype(0x73, 1, 0, reg(o[1]), num(o[0]))); },
        "csrrw" => { ref a.emit(itype(0x73, 1, reg(o[0]), reg(o[2]), num(o[1]))); },
        "csrs" => { ref a.emit(itype(0x73, 2, 0, reg(o[1]), num(o[0]))); },
        "csrc" => { ref a.emit(itype(0x73, 3, 0, reg(o[1]), num(o[0]))); },
        "csrrci" => { ref a.emit(itype(0x73, 7, reg(o[0]), num(o[2]), num(o[1]))); },
        "csrrsi" => { ref a.emit(itype(0x73, 6, reg(o[0]), num(o[2]), num(o[1]))); },
        "lr.w" => { ref a.emit(rtype(0x2F, 2, 0xB, reg(o[0]), reg(o[1]), 0)); },
        "sc.w" => { ref a.emit(rtype(0x2F, 2, 0xF, reg(o[0]), reg(o[2]), reg(o[1]))); },
        "mret" => { ref a.emit(0x30200073); },
        "wfi" => { ref a.emit(0x10500073); },
        "ebreak" => { ref a.emit(0x100073); },
        "fence" => { ref a.emit(0x0FF0000F); },
        "fence.i" => { ref a.emit(0x100F); },
        _ => { return false; },
    }
    true
}

// num is an integer operand, decimal or 0x hexadecimal.
fn num(view str s) : int {
    if s.startsWith("-") { return -num(s.sub(1, s.len())); }
    if !s.startsWith("0x") { return s.parseInt().expect("esp stub: bad number"); }
    var x = 0;
    for i in 2..s.len() {
        let c = int(s.byteAt(i));
        x = x * 16 + (if c >= 97 { c - 87 } else if c >= 65 { c - 55 } else { c - 48 });
    }
    x
}

// cond is the branch m's instruction, and label operand index in at.
fn cond(view str m, view List<str> o, ref int at) : int {
    at = 1;
    let z = match m {
        "beqz" => 0,
        "bnez" => 1,
        "bltz" => 4,
        "bgez" => 5,
        _ => -1,
    };
    if z >= 0 { return br(z, reg(o[0]), 0); }
    at = 2;
    let f = match m {
        "beq" => 0,
        "bne" => 1,
        "blt" => 4,
        "bge" => 5,
        "bltu" => 6,
        "bgeu" => 7,
        _ => -1,
    };
    if f >= 0 { br(f, reg(o[0]), reg(o[1])) } else { -1 }
}
