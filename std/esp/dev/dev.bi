// What std.esp's modules share: registers' fields, the devices' clocks and
// waits with an end.

import std.esp.regs;

// NOWHERE is a signal or pin that is not used.
const NOWHERE = -1;

// field writes v to the width bits at shift of the register at addr.
fn field(int addr, int shift, int width, int v) unsafe {
    let mask = ((1 << width) - 1) << shift;
    core.espPut(addr, u32.wrap((int(core.espGet(addr)) & ~mask) | ((v << shift) & mask)));
}

fn get(int addr) : int unsafe { int(core.espGet(addr)) }
fn put(int addr, int v) unsafe { core.espPut(addr, u32.wrap(v)); }
fn set(int addr, int bits) unsafe { core.espSet(addr, u32.wrap(bits)); }
fn clear(int addr, int bits) unsafe { core.espClear(addr, u32.wrap(bits)); }

// on gives a device its clock and puts it in its first state.
fn on(int clk, int clkBit, int rst, int rstBit) {
    let s = lock();
    set(clk, clkBit);
    set(rst, rstBit);
    clear(rst, rstBit);
    unlock(s);
}

// off takes the clock away again.
fn off(int clk, int clkBit) {
    let s = lock();
    clear(clk, clkBit);
    unlock(s);
}

// lock keeps interrupts off (and, in an ESP-IDF project, the other
// processor out) until unlock: only for a few instructions.
fn lock() : u32 unsafe { core.espEnter() }
fn unlock(u32 s) unsafe { core.espLeave(s); }

// until waits for the bits under mask of the register at addr to be want,
// up to ns; false when they never were.
fn until(int addr, int mask, int want, int ns) : bool {
    if get(addr) & mask == want { return true; }
    let end = core.nowNanos() + ns;
    loop {
        if get(addr) & mask == want { return true; }
        if core.nowNanos() > end { return get(addr) & mask == want; }
    }
}

// spin waits ns without letting tasks run.
fn spin(int ns) {
    let end = core.nowNanos() + ns;
    while core.nowNanos() < end {}
}

// rest waits ns, and tasks run meanwhile.
fn rest(int ns) { sleep(Duration { nanos: ns }); }
