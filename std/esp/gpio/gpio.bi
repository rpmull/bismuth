// std.esp.gpio: the chip's pins.
//
//     import std.esp.gpio;
//
//     let led = gpio.output(2);
//     led.high();
//     let button = gpio.input(0, .Up);
//     if !button.read() { ... }

import std.esp.regs;
import std.esp.dev;
import std.esp.irq;

enum Pull { None, Up, Down }
enum Edge { Rising, Falling, Any }

// Pin is one pin; it stays as it was set up when the value goes away.
struct Pin {
    int n;

    fn high(view self) { dev.put(regs.GPIO + 0x08 + bank(self.n), 1 << (self.n & 31)); }
    fn low(view self) { dev.put(regs.GPIO + 0x0C + bank(self.n), 1 << (self.n & 31)); }
    fn write(view self, bool on) { if on { self.high(); } else { self.low(); } }
    fn toggle(view self) { self.write(!self.isSet()); }

    // isSet is what the program last wrote to the pin, and read what is on
    // it now.
    fn isSet(view self) : bool { dev.get(regs.GPIO + 0x04 + bank(self.n)) & (1 << (self.n & 31)) != 0 }
    fn read(view self) : bool { dev.get(regs.GPIO + (self.n < 32 ? 0x3C : 0x40)) & (1 << (self.n & 31)) != 0 }

    // release ends the pin's use: it drives nothing and reads nothing.
    fn release(view self) {
        route(self.n, regs.GPIO_OUT_PLAIN, false);
        drive(self.n, false);
        pad(self.n, false, .None);
    }

    // watch counts the pin's edges from here on, by its interrupt.
    fn watch(view self, Edge edge) : Watch unsafe {
        let t = counts();
        if t[0].on == 0 {
            t[0].on = 1;
            irq.handle(regs.IRQ_GPIO, core.fnAddr(onEdge), mem.null<u8>());
        }
        t[0].n[self.n] = 0;
        // bits 7 up: which edge; bit 13: to this processor
        let kind = match edge { Rising => 1, Falling => 2, Any => 3 };
        dev.field(regs.GPIO_PIN0 + 4 * self.n, 7, 3, kind);
        dev.put(regs.GPIO + (self.n < 32 ? 0x4C : 0x58), 1 << (self.n & 31));
        // the ESP32 has the first processor's enable at bit 15
        dev.field(regs.GPIO_PIN0 + 4 * self.n, 13, 5, regs.GPIO_IRQ_ON);
        Watch { pin: self.n }
    }
}

// Watch is a pin whose edges are counted.
struct Watch {
    int pin;
    int seen = 0;

    // count is how many edges there were since the watch began.
    fn count(view self) : int unsafe { int(core.atomicLoad(mem.addr(counts()[0].n[self.pin]))) }

    // wait waits for an edge that no wait saw yet, up to limit (the
    // default: for ever); false when none came. Tasks run meanwhile, and in
    // a task a wait ends within a millisecond of its edge.
    fn wait(ref self, Duration limit = Duration { nanos: -1 }) : bool {
        let end = core.nowNanos() + limit.nanos;
        loop {
            if self.count() != self.seen {
                self.seen += 1;
                return true;
            }
            var left = -1;
            if limit.nanos >= 0 {
                left = end - core.nowNanos();
                if left <= 0 { return false; }
            }
            if core.inTask() { sleep(1.ms); } else { core.espRound(left); }
        }
    }

    fn stop(view self) { dev.field(regs.GPIO_PIN0 + 4 * self.pin, 7, 11, 0); }
}

struct Counts {
    int on;
    [54]u32 n;
}

fn counts() : *Counts unsafe { core.static<Counts>("esp.gpio") }

@cname("__bi_esp_gpio") export c fn onEdge(*u8 arg) unsafe {
    let c = counts();
    for b in 0..2 {
        if b == 1 && regs.PINS <= 32 { break; }
        var bits = core.espGet(regs.GPIO + 0x44 + 0xC * b);
        core.espPut(regs.GPIO + 0x4C + 0xC * b, bits);
        while bits != 0 {
            let i = int(core.ctz(bits));
            bits = bits & (bits - 1);
            c[0].n[32 * b + i] += 1;
        }
    }
    irq.wake();
}

// the registers of pins 32 up come 12 bytes after the first ones'
fn bank(int n) : int { n < 32 ? 0 : 12 }

// output sets pin n up to drive high or low, low at first.
fn output(int n, bool on = false) : Pin {
    checkOut(n);
    let p = Pin { n: n };
    p.write(on);
    openDrainBit(n, false);
    route(n, regs.GPIO_OUT_PLAIN, false);
    pad(n, true, .None);
    drive(n, true);
    p
}

// input sets pin n up to read, with one of the chip's weak resistors (tens
// of kilohms) up to the supply or down to ground.
fn input(int n, Pull pull = .None) : Pin {
    check(n);
    if n >= regs.PIN_NO_OUT && pull != .None { panic("std.esp.gpio: pin {n} has no resistors of its own"); }
    drive(n, false);
    openDrainBit(n, false);
    pad(n, true, pull);
    Pin { n: n }
}

// openDrain sets pin n up as one of a wire several devices share: low
// pulls it down, high lets go.
fn openDrain(int n, Pull pull = .Up) : Pin {
    checkOut(n);
    let p = Pin { n: n };
    p.high();
    openDrainBit(n, true);
    route(n, regs.GPIO_OUT_PLAIN, false);
    pad(n, true, pull);
    drive(n, true);
    p
}

// strength sets how much current pin n drives, 0 (the least, about 5 mA)
// to 3 (about 40 mA); 2 is what a pin starts with.
fn strength(int n, int level) {
    checkOut(n);
    var v = level & 3;
    // some pads have the two bits the other way round
    let swapped = match core.ESP_CHIP {
        "esp32c3" => n >= 2 && n <= 5 || n == 18 || n == 19,
        "esp32s3" => n == 17 || n == 18,
        _ => false,
    };
    if swapped { v = ((v & 1) << 1) | (v >> 1); }
    dev.field(muxOf(n), 10, 2, v);
}

// ------------------------------------------------- pins for the devices

// check ends the program when the chip has no pin n: a mistake of the
// program's.
fn check(int n) {
    if n < 0 || n >= regs.PINS || muxOf(n) == 0 { panic("std.esp.gpio: {core.ESP_CHIP} has no pin {n}"); }
}

fn checkOut(int n) {
    check(n);
    if n >= regs.PIN_NO_OUT { panic("std.esp.gpio: pin {n} of the {core.ESP_CHIP} is for input only"); }
}

// deviceOut joins the output signal of a device to pin n.
fn deviceOut(int n, int signal, bool invert = false) {
    checkOut(n);
    openDrainBit(n, false);
    route(n, signal, invert);
    pad(n, false, .None);
    drive(n, true);
}

// deviceIn joins pin n to the input signal of a device.
fn deviceIn(int n, int signal, Pull pull = .None, bool invert = false) {
    check(n);
    pad(n, true, n >= regs.PIN_NO_OUT ? Pull.None : pull);
    dev.put(regs.GPIO_IN_SEL + 4 * signal, n | regs.GPIO_IN_ON | (invert ? regs.GPIO_IN_INV : 0));
}

// deviceWire joins pin n both ways, as an open drain (I2C's wires).
fn deviceWire(int n, int signal, Pull pull) {
    checkOut(n);
    Pin { n: n }.high();
    openDrainBit(n, true);
    route(n, signal, false);
    deviceIn(n, signal, pull);
    drive(n, true);
}

fn route(int n, int signal, bool invert) {
    if n >= regs.PIN_NO_OUT { return; }
    dev.put(regs.GPIO_OUT_SEL + 4 * n, signal | (invert ? regs.GPIO_OUT_INV : 0));
}

fn drive(int n, bool on) {
    if n >= regs.PIN_NO_OUT { return; }
    dev.put(regs.GPIO + (on ? 0x24 : 0x28) + bank(n), 1 << (n & 31));
}

fn openDrainBit(int n, bool on) { dev.field(regs.GPIO_PIN0 + 4 * n, 2, 1, on ? 1 : 0); }

// pad sets the pin's pad: to the matrix, its input on or off, its resistors.
fn pad(int n, bool read, Pull pull) {
    let a = muxOf(n);
    let up = pull == .Up;
    let down = pull == .Down;
    let v = dev.get(a) & ~(0x7000 | 0x380);
    dev.put(a, v | (regs.IO_MUX_GPIO << 12) | (read ? 0x200 : 0) | (up ? 0x100 : 0) | (down ? 0x80 : 0));
    if n == regs.USB_PIN || n == regs.USB_PIN + 1 { dev.clear(regs.USB_CONF, regs.USB_PAD_ON); }
    // pins of the ESP32 that work in its sleep have their resistors there
    let r = lowPad(n);
    if r != 0 {
        let at = regs.RTC_IO + (r & 0xFF);
        let upBit = 1 << ((r >> 8) & 31);
        let downBit = 1 << ((r >> 16) & 31);
        // and the pad may have been the ADC's
        dev.clear(at, 1 << ((r >> 24) & 31));
        if upBit != 1 {
            if up && regs.PAD_BASE != 0 { dev.set(at, upBit); } else { dev.clear(at, upBit); }
            if down && regs.PAD_BASE != 0 { dev.set(at, downBit); } else { dev.clear(at, downBit); }
        }
    }
}

// muxOf is the address of pin n's pad register, 0 when it has none.
fn muxOf(int n) : int {
    if n >= regs.PIN_GAP && n < regs.PIN_GAP_END { return 0; }
    if regs.IO_MUX != 0 { return regs.IO_MUX + 4 * n; }
    let o = int(regs.PADS[n]);
    o == 0 ? 0 : regs.PAD_BASE + o
}

fn lowPad(int n) : int { regs.LOW_PADS ? int(regs.LOW_PAD[n]) : 0 }
