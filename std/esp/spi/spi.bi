// std.esp.spi: the bus of displays, memory cards and fast sensors, by the
// chip's SPI2 device.
//
//     import std.esp.spi;
//
//     let bus = spi.open(spi.Config { sck: 6, mosi: 7, miso: 2, hz: 10_000_000 });
//     let card = bus.device(10);                 // its chip select pin
//     let answer = card.transfer([0x9F, 0, 0, 0]);

import std.esp.regs;
import std.esp.dev;
import std.esp.gpio;

struct Config {
    int sck;
    // -1: not used
    int mosi = -1;
    int miso = -1;
    int hz = 1000000;
    // 0 to 3: the clock's level at rest (2) and the edge data is read at (1)
    int mode = 0;
}

struct Spi {
    int hz;
    int mode;

    // transfer sends data and returns as many bytes that came meanwhile.
    fn transfer(view self, view List<u8> data) : List<u8> {
        var out = List<u8>();
        var i = 0;
        while i < data.len() {
            let n = min(data.len() - i, 64);
            swap64(data.sub(i, i + n), n, self.hz);
            for k in 0..n { ref out.push(u8.wrap(dev.get(W0 + (k & ~3)) >> (8 * (k & 3)))); }
            i += n;
        }
        out
    }

    // write sends data; what comes meanwhile is dropped.
    fn write(view self, view List<u8> data) {
        var i = 0;
        while i < data.len() {
            let n = min(data.len() - i, 64);
            swap64(data.sub(i, i + n), n, self.hz);
            i += n;
        }
    }

    // read sends n times fill and returns what comes.
    fn read(view self, int n, u8 fill = 0) : List<u8> {
        var b = List<u8>();
        for i in 0..n { ref b.push(fill); }
        self.transfer(b)
    }

    // device is a device on the bus, by the pin that selects it (low).
    fn device(view self, int cs) : Device { Device { bus: self, cs: gpio.output(cs, true) } }
}

// Device is one device: each call selects it, moves the bytes and lets it
// go. For several moves at once: select, the bus's calls, release.
struct Device {
    Spi bus;
    gpio.Pin cs;

    fn select(view self) { self.cs.low(); }
    fn release(view self) { self.cs.high(); }

    fn transfer(view self, view List<u8> data) : List<u8> {
        self.select();
        let r = self.bus.transfer(data);
        self.release();
        r
    }

    fn write(view self, view List<u8> data) {
        self.select();
        self.bus.write(data);
        self.release();
    }

    // writeRead sends data, then reads n bytes.
    fn writeRead(view self, view List<u8> data, int n) : List<u8> {
        self.select();
        self.bus.write(data);
        let r = self.bus.read(n);
        self.release();
        r
    }
}

// the ESP32's registers are arranged otherwise than the later chips'
const OLD = regs.SARADC == 0;
const CLOCK = regs.SPI2 + (OLD ? 0x18 : 0x0C);
const USER = regs.SPI2 + (OLD ? 0x1C : 0x10);
const USER1 = regs.SPI2 + (OLD ? 0x20 : 0x14);
const LENGTH = regs.SPI2 + (OLD ? 0x28 : 0x1C);
const LENGTH_IN = regs.SPI2 + 0x2C;
const PIN = regs.SPI2 + (OLD ? 0x34 : 0x20);
const DMA = regs.SPI2 + 0x30;
const SLAVE = regs.SPI2 + (OLD ? 0x38 : 0xE0);
const GATE = regs.SPI2 + 0xE8;
const W0 = regs.SPI2 + (OLD ? 0x80 : 0x98);

// swap64 moves up to 64 bytes both ways.
fn swap64(Slice<u8> data, int n, int hz) {
    // twice the time it takes: what lasts longer never ends
    let most = 16 * n * (1000000000 / hz) + 1000000;
    var i = 0;
    while i < n {
        var w = 0;
        for k in 0..4 {
            if i + k < n { w = w | (int(data[i + k]) << (8 * k)); }
        }
        dev.put(W0 + i, w);
        i += 4;
    }
    dev.put(LENGTH, 8 * n - 1);
    if OLD {
        dev.put(LENGTH_IN, 8 * n - 1);
        dev.put(regs.SPI2, 1 << 18);
        dev.until(regs.SPI2, 1 << 18, 0, most);
        return;
    }
    // the queues emptied, the settings taken, then go
    dev.set(DMA, 3 << 29);
    dev.clear(DMA, 3 << 29);
    dev.put(regs.SPI2, 1 << 23);
    dev.until(regs.SPI2, 1 << 23, 0, 1000000);
    dev.put(regs.SPI2, 1 << 24);
    dev.until(regs.SPI2, 1 << 24, 0, most);
}

// clockFor is the clock register for the fastest clock of at most hz: the
// device's own divided by pre times n, of which the clock is high for h.
fn clockFor(int hz) : int {
    let own = regs.SPI_MHZ * 1000000;
    if hz < 1 { panic("std.esp.spi: {hz} Hz"); }
    if hz >= own { return 0x80000000; }
    var best = 0;
    var bestHz = 0;
    let most = OLD ? 8192 : 16;
    for n in 2..=64 {
        let pre = (own + n * hz - 1) / (n * hz);
        if pre > most { continue; }
        let got = own / (pre * n);
        if got >= bestHz {
            bestHz = got;
            best = ((pre - 1) << 18) | ((n - 1) << 12) | ((n / 2 - 1) << 6) | (n - 1);
        }
    }
    if bestHz == 0 { panic("std.esp.spi: {hz} Hz is too slow: {own / (64 * most) + 1} at least"); }
    best
}

fn open(Config c) : Spi {
    dev.on(regs.SPI2_CLK, regs.SPI2_CLK_BIT, regs.SPI2_RST, regs.SPI2_RST_BIT);
    if regs.SPI_CLKM != 0 {
        // the fast clock (1), on
        dev.field(regs.SPI_CLKM, 20, 2, 1);
        dev.set(regs.SPI_CLKM, 1 << 22);
    }
    if !OLD { dev.put(GATE, regs.SPI_CLKM != 0 ? 1 : 7); }
    dev.put(SLAVE, 0);
    if OLD {
        dev.put(regs.SPI2 + 0x14, 0);
        dev.put(regs.SPI2 + 0x08, 0);
    } else {
        dev.put(DMA, 0);
    }
    dev.put(USER1, 0);
    dev.put(CLOCK, clockFor(c.hz));
    // both ways at once: USR_MOSI, USR_MISO, DOUTDIN, and the edge
    let edge = c.mode == 1 || c.mode == 2;
    dev.put(USER, (3 << 27) | 1 | (edge ? 1 << (OLD ? 7 : 9) : 0));
    dev.field(PIN, 29, 1, c.mode >= 2 ? 1 : 0);
    // taken now, for the clock to rest at its level before the first byte
    if !OLD { dev.put(regs.SPI2, 1 << 23); }
    gpio.deviceOut(c.sck, regs.SPI_SCK);
    if c.mosi >= 0 { gpio.deviceOut(c.mosi, regs.SPI_MOSI); }
    if c.miso >= 0 { gpio.deviceIn(c.miso, regs.SPI_MISO); }
    Spi { hz: c.hz, mode: c.mode }
}
