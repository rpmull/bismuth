// std.esp.watchdog: a clock that restarts the chip when the program stops
// winding it, so that a program that hangs doesn't hang for ever.
//
//     watchdog.start(5.s);
//     loop { work(); watchdog.feed(); }

import std.esp.regs;
import std.esp.dev;

const KEY = 0x50D83AA1;

// start has the chip restart unless feed is called at least every limit
// (up to an hour).
fn start(Duration limit) {
    dev.set(regs.TIMG1_CLK, regs.TIMG1_CLK_BIT);
    if regs.TIMG1_WCLK != 0 {
        dev.field(regs.TIMG1_WCLK, 20, 2, 0);
        dev.set(regs.TIMG1_WCLK, 1 << 22);
    }
    dev.put(regs.TIMG1 + 0x64, KEY);
    // it counts half milliseconds
    dev.put(regs.TIMG1 + 0x4C, (regs.TIMG_WDT_MHZ * 500) << 16);
    dev.put(regs.TIMG1 + 0x50, clamp(limit.nanos / 500000, 2, 7200000));
    // on, and at the end of the first stage a reset of the whole chip
    dev.put(regs.TIMG1 + 0x48, (1 << 31) | (3 << 29) | (7 << 18) | (7 << 15) | regs.TIMG_UPDATE);
    dev.put(regs.TIMG1 + 0x60, 1);
    dev.put(regs.TIMG1 + 0x64, 0);
}

// feed winds it up again.
fn feed() {
    dev.put(regs.TIMG1 + 0x64, KEY);
    dev.put(regs.TIMG1 + 0x60, 1);
    dev.put(regs.TIMG1 + 0x64, 0);
}

fn stop() {
    dev.put(regs.TIMG1 + 0x64, KEY);
    dev.put(regs.TIMG1 + 0x48, regs.TIMG_UPDATE);
    dev.put(regs.TIMG1 + 0x64, 0);
}
