// std.esp.irq: interrupts of the chip's devices. (std.esp.gpio's watch is
// the easy way to a pin's edges.)
//
// A handler is a C function that runs between any two instructions of the
// program: it looks whether its device asked, takes the request back there,
// notes what happened in memory of its own (Atomic, or raw memory) and
// calls irq.wake. It must not wait, print, or use strings and lists.

import std.esp.regs;
import std.esp.dev;

type Handler = extern c fn(*u8);

// One of the processor's interrupts takes every device's: number 2, which
// on every chip is one of the lowest priority, on while a device asks.
// (QEMU's machines have no such devices: there it is the clock's.)
const LINE = regs.IRQ_LINE;
const MOST = 16;

struct Table {
    int n;
    [16]int handler;
    [16]int arg;
}

fn table() : *Table unsafe { core.static<Table>("esp.irq") }

@cname("__bi_irq_mask") extern c fn cpuMask(u32 bits);
@cname("__bi_irq_enable") extern c fn cpuEnable();
@cname("__bi_timer_set") extern c fn cpuTimer(u32 ticks);

// what a trap calls: 1 when it was the devices' interrupt
@cname("__bi_esp_irq") export c fn onTrap(u32 cause, *u32 frame) : i32 unsafe {
    if cause != (regs.XTENSA ? 4 : 0x80000000 | u32(LINE)) { return 0; }
    let t = table();
    for i in 0..t[0].n { core.bitcast<Handler>(core.bitcast<*u8>(t[0].handler[i]))(core.bitcast<*u8>(t[0].arg[i])); }
    1
}

// handle has h, the address of an `export c fn f(*u8 arg)` (core.fnAddr(f)),
// called with arg at each interrupt from the device source (a number of the
// chip's interrupt matrix: ETS_..._INTR_SOURCE of the ESP-IDF).
unsafe fn handle(int source, *u8 h, *u8 arg) unsafe {
    let t = table();
    if t[0].n >= MOST { panic("std.esp.irq: {MOST} handlers at most"); }
    let s = dev.lock();
    t[0].handler[t[0].n] = core.bitcast<int>(h);
    t[0].arg[t[0].n] = core.bitcast<int>(arg);
    t[0].n += 1;
    if t[0].n == 1 {
        // QEMU's clock starts by asking
        if LINE != 2 { cpuTimer(0x7FFFFFFF); }
        core.espCells()[6] = core.bitcast<int>(core.fnAddr(onTrap));
        if regs.IRQ_CPU != 0 {
            dev.put(regs.IRQ_PRIO + 4 * LINE, 1);
            dev.put(regs.IRQ_LEVEL, 1);
            dev.set(regs.IRQ_CPU, 1 << LINE);
            cpuMask(0xFFFFFFFF);
        } else {
            cpuMask(1 << LINE);
        }
    }
    dev.put(regs.IRQ_MAP + 4 * source, LINE);
    dev.unlock(s);
    cpuEnable();
}

// wake ends the wait the program is in, for a handler to call.
fn wake() { core.espWakeIsr(); }
