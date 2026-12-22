// std.esp: the ESP32 chip a program runs on. The modules beside it are its
// devices: std.esp.gpio (pins), uart, i2c, spi, pwm, adc, rmt, leds,
// watchdog and irq. (docs/esp32.md)

import std.esp.regs;
import std.esp.dev;

// chip is the chip's name, as bic's --target has it: "esp32c3".
fn chip() : str { core.ESP_CHIP }

// Reason is why the chip started.
enum Reason { PowerOn, Restart, Watchdog, DeepSleep, BrownOut, Usb, Other(int code) }

fn resetReason() : Reason {
    let c = dev.get(regs.RESET_WHY) & regs.RESET_BITS;
    match c {
        1 => Reason.PowerOn,
        3 | 12 => Reason.Restart,
        5 => Reason.DeepSleep,
        4 | 7 | 8 | 9 | 11 | 13 | 16 | 17 | 18 => Reason.Watchdog,
        15 => Reason.BrownOut,
        21 | 22 => Reason.Usb,
        _ => Reason.Other(c),
    }
}

// mac is the chip's own network address, six bytes, no two chips the same.
fn mac() : List<u8> {
    let lo = dev.get(regs.MAC);
    let hi = dev.get(regs.MAC + 4);
    var out = List<u8>();
    for i in 0..2 { ref out.push(u8.wrap(hi >> (8 - 8 * i))); }
    for i in 0..4 { ref out.push(u8.wrap(lo >> (24 - 8 * i))); }
    out
}

// restart starts the chip again, and with it the program.
fn restart() : never { core.espRestart() }

// Heap is the memory new values come from, in bytes.
struct Heap {
    int total;
    int used;
    // the most that was ever in use
    int peak;
    // the largest piece there is
    int largest;
}

fn heap() : Heap {
    let (total, used, peak, largest) = core.espHeapInfo();
    Heap { total: total, used: used, peak: peak, largest: largest }
}

// setTaskStack gives the tasks spawned from here on stacks of n bytes
// (6144 otherwise). A task that overflows its stack ends the program with
// a message.
fn setTaskStack(int n) unsafe { core.espCells()[3] = n <= 0 ? 0 : max((n + 15) & ~15, 2048); }

// setTime sets the clock std.time reads, which starts in 1970, to a time in
// nanoseconds since then.
fn setTime(int unixNanos) unsafe { core.espCells()[5] = unixNanos - core.nowNanos(); }

// cycles is a count of the processor's clock, of 32 bits.
fn cycles() : u32 { core.espCycles() }

// spin waits without letting tasks run, for the few microseconds a device
// needs: sleep is for more.
fn spin(Duration d) { dev.spin(d.nanos); }
