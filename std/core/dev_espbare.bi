// The chip's devices the runtime itself uses: the console, the clock, the
// watchdogs and the reset (soc_<chip>.bi has where they are).

const WDT_KEY = 0x50D83AA1;

@cname("__bi_simcall") extern c fn espSimcall(u32 n, u32 a, u32 b, u32 c) : u32;
@cname("__bi_cycles") extern c fn espCycles() : u32;

// socInit stops the watchdogs the bootloader left running and starts the
// clock.
fn socInit() unsafe {
    if SOC_QEMU != 0 { return; }
    // group 0's: its settings at 0x48, its lock at 0x64
    espPut(SOC_TIMG0 + 0x64, u32(WDT_KEY));
    // off, and on the later chips taken into use (bit 22)
    espPut(SOC_TIMG0 + 0x48, core.ESP_CHIP == "esp32" || core.ESP_CHIP == "esp32s3" ? 0 : 1 << 22);
    espPut(SOC_TIMG0 + 0x64, 0);
    espPut(SOC_RWDT_LOCK, u32(WDT_KEY));
    espPut(SOC_RWDT, 0);
    espPut(SOC_RWDT_LOCK, 0);
    if SOC_SWD != 0 {
        espPut(SOC_SWD_LOCK, u32(SOC_SWD_KEY));
        espSet(SOC_SWD, u32(SOC_SWD_OFF));
        espPut(SOC_SWD_LOCK, 0);
    }
    if SOC_SYSTIMER != 0 {
        // the registers' clock and counter 0
        espSet(SOC_SYSTIMER, 0xC0000000);
    } else {
        // from the APB clock's 80 MHz by 2, up, from 0
        espPut(SOC_TIMG0, 0);
        espPut(SOC_TIMG0 + 0x18, 0);
        espPut(SOC_TIMG0 + 0x1C, 0);
        espPut(SOC_TIMG0 + 0x20, 1);
        espPut(SOC_TIMG0, 0xC0004000);
    }
}

// socTicks is the clock's count, and nowNanos the same in nanoseconds
// since the chip started.
fn socTicks() : u64 unsafe {
    if SOC_SYSTIMER != 0 {
        espPut(SOC_SYSTIMER + 4, 0x40000000);
        while espGet(SOC_SYSTIMER + 4) & 0x20000000 == 0 {}
        return (u64(espGet(SOC_SYSTIMER + 0x40)) << 32) | u64(espGet(SOC_SYSTIMER + 0x44));
    }
    espPut(SOC_TIMG0 + 0xC, 1);
    (u64(espGet(SOC_TIMG0 + 8)) << 32) | u64(espGet(SOC_TIMG0 + 4))
}

fn nowNanos() : int unsafe {
    let s = espIrqSave();
    var t = 0;
    if SOC_QEMU == 1 {
        t = core.bitcast<*int>(0x0200BFF8)[0] * 100;
    } else if SOC_QEMU == 2 {
        // the cycle counter has 32 bits
        let c = espCells();
        let n = int(espCycles());
        if n < c[2] & 0xFFFFFFFF { c[2] = (c[2] | 0xFFFFFFFF) + 1; }
        c[2] = (c[2] & ~0xFFFFFFFF) | n;
        t = c[2] * 100;
    } else if SOC_SYSTIMER != 0 {
        t = core.bitcast<int>(socTicks()) * 125 / 2;
    } else {
        t = core.bitcast<int>(socTicks()) * 25;
    }
    espIrqRestore(s);
    t
}

// espDoze waits for an interrupt or a moment, up to ns (-1: any time).
fn espDoze(int ns) {}

// ---------------------------------------------------------------- console

fn socPut(u8 b) unsafe {
    if SOC_QEMU == 1 {
        core.atomicStore(core.bitcast<*u8>(0x10000000), b);
        return;
    }
    if SOC_QEMU == 2 {
        var c = b;
        espSimcall(4, 1, u32.wrap(core.bitcast<int>(mem.addr(c))), 1);
        return;
    }
    // the sending queue's length is in bits 16 up of the port's state
    while (espGet(SOC_UART + 0x1C) >> 16) & 0xFF >= u32(SOC_UART_ROOM) {}
    espPut(SOC_UART_TX, u32(b));
    if SOC_USB != 0 { usbPut(b); }
}

// The USB port takes 64 bytes at a time, which its host collects. With no
// host there the bytes stay: after a wait they are dropped until it is
// back.
fn usbPut(u8 b) unsafe {
    if SOC_USB == 0 { return; }
    let c = espCells();
    if espGet(SOC_USB + 4) & 2 == 0 {
        espPut(SOC_USB + 4, 1);
        if c[8] != 0 { return; }
        let end = nowNanos() + 20000000;
        while espGet(SOC_USB + 4) & 2 == 0 {
            if nowNanos() > end {
                c[8] = 1;
                return;
            }
        }
    }
    c[8] = 0;
    espPut(SOC_USB, u32(b));
}

fn socFlush() unsafe {
    if SOC_USB != 0 { espPut(SOC_USB + 4, 1); }
}

// socTake is a byte the console received, or -1.
fn socTake() : int unsafe {
    if SOC_QEMU == 1 {
        if core.atomicLoad(core.bitcast<*u8>(0x10000005)) & 1 == 0 { return -1; }
        return int(core.atomicLoad(core.bitcast<*u8>(0x10000000)));
    }
    if SOC_QEMU != 0 { return -1; }
    if espGet(SOC_UART + 0x1C) & 0xFF != 0 { return int(espGet(SOC_UART) & 0xFF); }
    if SOC_USB != 0 {
        if espGet(SOC_USB + 4) & 4 != 0 { return int(espGet(SOC_USB) & 0xFF); }
    }
    -1
}

// ---------------------------------------------------------------- the end

// socExit ends the program. A chip has nothing to go back to: after main
// it stops, and after a crash it starts again.
fn socExit(i32 code) : never unsafe {
    if SOC_QEMU == 1 {
        espPut(0x100000, code == 0 ? 0x5555 : (u32.wrap(code) << 16) | 0x3333);
        loop {}
    }
    if SOC_QEMU == 2 {
        espSimcall(1, u32.wrap(code), 0, 0);
        loop {}
    }
    if code != 0 {
        espSay("the program ended with status ");
        espHex(u32.wrap(code));
        espSay("; restarting\n");
        let end = nowNanos() + 1000000000;
        while nowNanos() < end {}
        socReset();
    }
    // the last bytes leave the port
    loop {}
}

fn espRestart() : never { socReset() }

fn socReset() : never unsafe {
    espSet(SOC_RESET, 0x80000000);
    loop {}
}

// espRandom is 32 bits of the chip's random generator (its clocks' noise,
// and the radio's or the ADC's while they are on).
fn espRandom() : u32 unsafe {
    if SOC_RNG != 0 {
        // the generator needs 80 of the CPU's cycles for the next word
        let t = espCycles();
        while espCycles() - t < 160 {}
        // the first ESP32-H2s have it a word earlier
        if core.ESP_CHIP == "esp32h2" && espGet(SOC_RNG_DATE) < 0x2308030 { return espGet(SOC_RNG - 4); }
        return espGet(SOC_RNG);
    }
    let c = espCells();
    var x = u64.wrap(c[9]) ^ u64.wrap(nowNanos()) ^ 0x9E3779B97F4A7C15;
    x = x ^ (x >> 12);
    x = x ^ (x << 25);
    x = x ^ (x >> 27);
    c[9] = core.bitcast<int>(x);
    u32.wrap((x * 2685821657736338717) >> 32)
}
