// espDump tells what an exception was, and where.
fn espDump(u32 cause, *u32 regs) unsafe {
    espSay("fatal: ");
    espSay(match cause {
        0 => "illegal instruction",
        2 => "no code to run at this address",
        3 => "read or write of an address without memory",
        4 => "an interrupt has no handler",
        6 => "division by zero",
        9 => "read or write of an address that is not aligned",
        20 => "no code to run at this address",
        28 => "read from an address without memory",
        29 => "write to an address without memory",
        _ => "exception",
    });
    espSay(", cause ");
    espHex(cause);
    espSay(", pc ");
    espHex(regs[16]);
    espSay(", address ");
    espHex(regs[20]);
    espStackEnd(regs[1]);
    espSay("\nregisters a0 to a15:");
    espDumpRegs(regs, 16);
}

// espEmulate does the loads and stores at addresses that are not aligned,
// which these chips do themselves only in their own data memory, and the
// high half of a multiplication, which QEMU's Xtensa core lacks (MULUH and
// MULSH: op2 10 or 11, op1 2, then the registers r, s and t).
fn espEmulate(u32 cause, *u32 regs) : bool unsafe {
    if cause == 9 { return espUnaligned(regs); }
    if SOC_QEMU != 2 || cause != 0 { return false; }
    let pc = regs[16];
    let w = espCode(pc);
    let op = w >> 16;
    if op != 0xA2 && op != 0xB2 || w & 15 != 0 { return false; }
    let x = regs[(w >> 8) & 15];
    let y = regs[(w >> 4) & 15];
    // from products of 16 bits, not to need the instruction here
    let xl = x & 0xFFFF;
    let xh = x >> 16;
    let yl = y & 0xFFFF;
    let yh = y >> 16;
    let m = xh * yl + ((xl * yl) >> 16);
    let k = xl * yh + (m & 0xFFFF);
    var h = xh * yh + (m >> 16) + (k >> 16);
    if op == 0xB2 {
        if x >> 31 != 0 { h -= y; }
        if y >> 31 != 0 { h -= x; }
    }
    regs[(w >> 12) & 15] = h;
    regs[16] = pc + 3;
    true
}

// espCode is the instruction at pc: 3 bytes, by whole words, which is all
// that instruction memory can be read by.
fn espCode(u32 pc) : u32 unsafe {
    let a = int(pc) & ~3;
    let lo = u64(espGet(a));
    let k = int(pc) & 3;
    // the next word only when the instruction goes on there
    let hi = if k >= 2 { u64(espGet(a + 4)) } else { 0 };
    u32.wrap((lo | (hi << 32)) >> (8 * k)) & 0xFFFFFF
}

// l32i, l16ui, l16si, s32i, s16i, lsi and ssi, and the short l32i.n and s32i.n
fn espUnaligned(*u32 regs) : bool unsafe {
    let pc = regs[16];
    let w = espCode(pc);
    let b0 = w & 255;
    let b1 = (w >> 8) & 255;
    let op = b0 & 15;
    let t = b0 >> 4;
    let base = regs[b1 & 15];
    if op == 8 || op == 9 {
        let p = core.bitcast<*u8>(int(base + (b1 >> 4) * 4));
        if op == 8 { regs[t] = espLoadBytes(p, 4); } else { espStoreBytes(p, regs[t], 4); }
        regs[16] = pc + 2;
        return true;
    }
    let k = b1 >> 4;
    let imm = w >> 16;
    if op == 3 && (k == 0 || k == 4) {
        // lsi and ssi
        let p = core.bitcast<*u8>(int(base + imm * 4));
        if k == 4 { espStoreBytes(p, regs[32 + t], 4); } else { regs[32 + t] = espLoadBytes(p, 4); }
        regs[16] = pc + 3;
        return true;
    }
    if op != 2 { return false; }
    let n = k == 2 || k == 6 ? 4 : 2;
    let p = core.bitcast<*u8>(int(base + imm * u32(n)));
    if k == 1 || k == 2 { regs[t] = espLoadBytes(p, n); }
    else if k == 9 { regs[t] = u32.wrap(i32(i16.wrap(espLoadBytes(p, 2)))); }
    else if k == 5 || k == 6 { espStoreBytes(p, regs[t], n); }
    else { return false; }
    regs[16] = pc + 3;
    true
}

fn espLoadBytes(*u8 p, int n) : u32 unsafe {
    var u32 x = 0;
    for i in 0..n { x = x | (u32(p[i]) << (8 * i)); }
    x
}

fn espStoreBytes(*u8 p, u32 x, int n) unsafe {
    for i in 0..n { p[i] = u8.wrap(x >> (8 * i)); }
}
