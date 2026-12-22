// std.esp.uart: serial ports. Port 0 is the console print writes to; 1
// (and 2 on the ESP32 and S3) are free.
//
//     import std.esp.uart;
//
//     let gps = uart.open(1, uart.Config { tx: 17, rx: 16, baud: 9600 });
//     gps.write("hello\r\n");
//     let line = gps.readLine(1.s);     // str?

import std.esp.regs;
import std.esp.dev;
import std.esp.gpio;
import std.esp.irq;

enum Parity { None, Even, Odd }

struct Config {
    // the pins, -1 for none (or, on port 0, the board's own)
    int tx = -1;
    int rx = -1;
    int baud = 115200;
    int bits = 8;
    int stopBits = 1;
    Parity parity = .None;
    // how many bytes are kept until the program reads them
    int buffer = 1024;
}

// what was received and not read yet: head and tail count bytes, the
// interrupt's handler writes at head
struct Ring {
    int base;
    int head;
    int tail;
    int size;
    int lost;
    *u8 buf;
}

struct Uart {
    int port;
    *Ring ring;

    // write sends text, and returns when the last of it is in the port's
    // queue (128 bytes): flush waits until it is out.
    fn write(view self, view str text) unsafe { self.writeRaw(core.strData(text), core.strLen(text)); }
    fn writeBytes(view self, view List<u8> bytes) unsafe {
        for b in bytes { self.put(b); }
    }

    fn writeRaw(view self, *u8 p, int n) unsafe {
        for i in 0..n { self.put(p[i]); }
    }

    fn put(view self, u8 b) {
        let base = baseOf(self.port);
        while (dev.get(base + 0x1C) >> 16) & regs.UART_CNT >= 126 {}
        // the ESP32 takes bytes at its bus's own address
        dev.put(regs.XTENSA && regs.SENS == 0x3FF48800 ? base - 0x3FF40000 + 0x60000000 : base, int(b));
    }

    fn flush(view self) {
        let base = baseOf(self.port);
        while (dev.get(base + 0x1C) >> 16) & regs.UART_CNT != 0 {}
        // the byte on the wire: ten bits of the slowest use there is
        dev.spin(core.espCells()[12 + self.port]);
    }

    // available is how many bytes wait to be read.
    fn available(view self) : int unsafe {
        take(self.ring);
        self.ring[0].head - self.ring[0].tail
    }

    // lost is how many bytes came while the buffer was full.
    fn lost(view self) : int unsafe { self.ring[0].lost }

    // readByte waits up to limit for a byte (the default: for ever).
    fn readByte(view self, Duration limit = Duration { nanos: -1 }) : u8? unsafe {
        let end = core.nowNanos() + limit.nanos;
        let r = self.ring;
        loop {
            take(r);
            if r[0].tail != r[0].head {
                let b = r[0].buf[r[0].tail % r[0].size];
                r[0].tail += 1;
                return b;
            }
            if limit.nanos >= 0 && core.nowNanos() >= end { return null; }
            dev.rest(1000000);
        }
    }

    // read waits up to limit for the first byte, and returns what came,
    // up to most bytes.
    fn read(view self, int most, Duration limit = Duration { nanos: -1 }) : List<u8> {
        var out = List<u8>();
        let first = self.readByte(limit);
        if first == null { return out; }
        ref out.push(first);
        while out.len() < most {
            let b = self.readByte(0.ms);
            if b == null { break; }
            ref out.push(b);
        }
        out
    }

    // readLine is the text up to the next line's end, without it; null when
    // the end did not come within limit (what came stays to be read).
    fn readLine(view self, Duration limit = Duration { nanos: -1 }) : str? unsafe {
        let end = core.nowNanos() + limit.nanos;
        let r = self.ring;
        var seen = r[0].tail;
        loop {
            take(r);
            while seen < r[0].head {
                if r[0].buf[seen % r[0].size] == 10 {
                    var b = StrBuf.new();
                    while r[0].tail < seen {
                        ref b.writeByte(r[0].buf[r[0].tail % r[0].size]);
                        r[0].tail += 1;
                    }
                    r[0].tail += 1;
                    let s = b.str();
                    return s.endsWith("\r") ? s.sub(0, s.len() - 1) : s;
                }
                seen += 1;
            }
            if r[0].head - r[0].tail >= r[0].size { return null; }
            if limit.nanos >= 0 && core.nowNanos() >= end { return null; }
            dev.rest(1000000);
        }
    }

    // setBaud changes the speed.
    fn setBaud(view self, int baud) { speed(self.port, baud); }
}

fn baseOf(int port) : int {
    match port {
        0 => regs.UART0,
        1 => regs.UART1,
        _ => regs.UART2,
    }
}

// ports is how many serial ports the chip has.
fn ports() : int { regs.UART2 != 0 ? 3 : 2 }

// take moves what the port received to the ring.
fn take(*Ring r) unsafe {
    let s = dev.lock();
    let base = r[0].base;
    while dev.get(base + 0x1C) & regs.UART_CNT != 0 {
        let b = u8.wrap(dev.get(base));
        if r[0].head - r[0].tail >= r[0].size {
            r[0].lost += 1;
        } else {
            r[0].buf[r[0].head % r[0].size] = b;
            r[0].head += 1;
        }
    }
    dev.unlock(s);
}

// the port's interrupt: 96 bytes are in its queue
@cname("__bi_esp_uart") export c fn onBytes(*u8 arg) unsafe {
    let r = mem.cast<Ring>(arg);
    let base = r[0].base;
    if dev.get(base + 0x08) & 1 == 0 { return; }
    take(r);
    dev.put(base + 0x10, 1);
    irq.wake();
}

fn rings() : **Ring unsafe { mem.cast<*Ring>(core.static<[3]int>("esp.uart")) }

// settle has a C6 or H2 take the settings it was given.
fn settle(int base) {
    if regs.IRQ_CPU != 0 && regs.SPI_CLKM != 0 {
        dev.put(base + 0x98, 1);
        dev.until(base + 0x98, 1, 0, 1000000);
    }
}

fn speed(int port, int baud) unsafe {
    if baud < 50 || baud > 5000000 { panic("std.esp.uart: {baud} baud"); }
    let base = baseOf(port);
    let hz = regs.UART_MHZ * 1000000;
    // the clock is divided first by a whole number, then by one with a
    // fraction in sixteenths
    let first = regs.IRQ_CPU == 0 && regs.SARADC == 0 ? 1 : (hz + regs.UART_DIV_MAX * baud - 1) / (regs.UART_DIV_MAX * baud);
    let div = hz * 16 / (baud * first);
    dev.put(base + 0x14, (div >> 4) | ((div & 15) << 20));
    if regs.SPI_CLKM != 0 {
        // the C6 and H2 have the port's clock among all others': the
        // register after its own; 3 is the crystal
        let clk = (port == 0 ? regs.UART0_CLK : regs.UART1_CLK) + 4;
        dev.field(clk, 20, 2, 3);
        dev.field(clk, 12, 8, first - 1);
        dev.set(clk, 1 << 22);
    } else if regs.SARADC != 0 {
        dev.field(base + 0x78, 20, 2, 3);
        dev.field(base + 0x78, 12, 8, first - 1);
        dev.set(base + 0x78, 7 << 22 & ~(1 << 23));
        dev.set(base + 0x78, 1 << 25);
    }
    settle(base);
    core.espCells()[12 + port] = 12 * 1000000000 / baud;
}

// open sets serial port number port up.
fn open(int port, Config c = Config {}) : Uart unsafe {
    if port < 0 || port >= ports() { panic("std.esp.uart: the {core.ESP_CHIP} has ports 0 to {ports() - 1}"); }
    let base = baseOf(port);
    if port == 1 { dev.on(regs.UART1_CLK, regs.UART1_CLK_BIT, regs.UART1_RST, regs.UART1_RST_BIT); }
    if port == 2 { dev.on(regs.UART2_CLK, regs.UART2_CLK_BIT, regs.UART2_RST, regs.UART2_RST_BIT); }
    speed(port, c.baud);
    let esp32 = regs.SARADC == 0;
    let two = esp32 && c.stopBits == 2;
    if esp32 { dev.field(base + 0x44, 2, 1, two ? 1 : 0); }
    let parity = match c.parity { None => 0, Even => 2, Odd => 3 };
    let conf = parity | ((c.bits - 5) << 2) | ((c.stopBits == 2 && !two ? 3 : 1) << 4);
    dev.field(base + 0x20, 0, 6, conf);
    if esp32 { dev.set(base + 0x20, 1 << 27); }
    settle(base);
    // both queues emptied
    let reset = regs.SPI_CLKM != 0 ? 3 << 22 : 3 << 17;
    dev.set(base + 0x20, reset);
    settle(base);
    dev.clear(base + 0x20, reset);
    settle(base);
    if c.tx >= 0 {
        gpio.deviceOut(c.tx, match port { 0 => regs.UART0_TX, 1 => regs.UART1_TX, _ => regs.UART2_TX });
    }
    if c.rx >= 0 {
        gpio.deviceIn(c.rx, match port { 0 => regs.UART0_RX, 1 => regs.UART1_RX, _ => regs.UART2_RX }, .Up);
    }
    let at = rings();
    let first = mem.isNull(at[port]);
    if first { at[port] = mem.alloc<Ring>(1); } else {
        dev.clear(base + 0x0C, 1);
        mem.free(at[port][0].buf);
    }
    let r = at[port];
    r[0].base = base;
    r[0].head = 0;
    r[0].tail = 0;
    r[0].lost = 0;
    r[0].size = max(c.buffer, 16);
    r[0].buf = mem.alloc<u8>(r[0].size);
    if first {
        irq.handle(match port { 0 => regs.UART0_IRQ, 1 => regs.UART1_IRQ, _ => regs.UART2_IRQ }, core.fnAddr(onBytes), mem.cast<u8>(r));
    }
    dev.put(base + 0x10, 1);
    dev.set(base + 0x0C, 1);
    Uart { port: port, ring: r }
}
