// std.esp.i2c: the two wires sensors, displays and clock chips are on. The
// program moves the wires itself, so any two pins do and there may be any
// number of buses; the chip's I2C device stays free.
//
//     import std.esp.i2c;
//
//     let bus = i2c.open(21, 22);                    // sda, scl
//     print("{bus.scan()}");                         // [0x76]
//     let id = bus.writeRead(0x76, [0xD0], 1)?;      // register 0xD0
//
// The wires need resistors to 3.3 V: boards for sensors have them; the
// chip's own, which open turns on, are weak and do for short wires.

import std.esp.dev;
import std.esp.gpio;

enum I2cError {
    // no device answered at this address, or it refused a byte
    NoAnswer(int address),
    // a device held the clock low for too long, or the wires are short
    Stuck,
}

struct I2c {
    gpio.Pin sda;
    gpio.Pin scl;
    // half a clock, in nanoseconds
    int half;

    fn write(view self, int address, view List<u8> data) : void ! I2cError {
        self.begin()?;
        self.address(address, false)?;
        self.sendAll(address, data)?;
        self.end()
    }

    fn read(view self, int address, int n) : List<u8> ! I2cError {
        self.begin()?;
        self.receive(address, n)
    }

    // writeRead writes data and reads n bytes without giving the bus away
    // between: how most devices' registers are read.
    fn writeRead(view self, int address, view List<u8> data, int n) : List<u8> ! I2cError {
        self.begin()?;
        self.address(address, false)?;
        self.sendAll(address, data)?;
        self.again()?;
        self.receive(address, n)
    }

    // writeReg and readReg are for devices with registers of 8 bits.
    fn writeReg(view self, int address, u8 register, u8 value) : void ! I2cError {
        let List<u8> b = [register, value];
        self.write(address, b)
    }

    fn readReg(view self, int address, u8 register) : u8 ! I2cError {
        let List<u8> b = [register];
        let r = self.writeRead(address, b, 1)?;
        r[0]
    }

    // scan is the addresses that answer.
    fn scan(view self) : List<int> {
        var found = List<int>();
        for a in 0x08..0x78 {
            if self.probe(a) { ref found.push(a); }
        }
        found
    }

    // probe reports whether a device answers at address.
    fn probe(view self, int address) : bool {
        if self.begin().isErr() { return false; }
        if self.address(address, false).isErr() { return false; }
        self.end().isOk()
    }

    // ------------------------------------------------------------ wires

    fn tick(view self) { dev.spin(self.half); }

    // rise lets the clock go up and waits until it is: a device may hold it
    // for a while.
    fn rise(view self) : void ! I2cError {
        self.scl.high();
        if !self.scl.read() {
            let end = core.nowNanos() + 25000000;
            while !self.scl.read() {
                if core.nowNanos() > end {
                    self.sda.high();
                    return I2cError.Stuck;
                }
            }
        }
        self.tick();
    }

    fn begin(view self) : void ! I2cError {
        self.sda.high();
        self.rise()?;
        // a device that was reading when the chip restarted still holds
        // the wire: clocks have it finish
        var n = 0;
        while !self.sda.read() {
            if n == 9 { return I2cError.Stuck; }
            n += 1;
            self.scl.low();
            self.tick();
            self.rise()?;
        }
        self.sda.low();
        self.tick();
        self.scl.low();
    }

    fn again(view self) : void ! I2cError {
        self.sda.high();
        self.tick();
        self.rise()?;
        self.sda.low();
        self.tick();
        self.scl.low();
    }

    fn end(view self) : void ! I2cError {
        self.sda.low();
        self.tick();
        self.rise()?;
        self.sda.high();
        self.tick();
    }

    fn bit(view self, bool on) : bool ! I2cError {
        self.sda.write(on);
        self.tick();
        self.rise()?;
        let v = self.sda.read();
        self.scl.low();
        v
    }

    // send is one byte out; whether the device took it.
    fn send(view self, u8 b) : bool ! I2cError {
        for i in 0..8 { self.bit((b >> (7 - i)) & 1 != 0)?; }
        let refused = self.bit(true)?;
        !refused
    }

    fn address(view self, int a, bool read) : void ! I2cError {
        if a < 0 || a > 0x7F { panic("std.esp.i2c: address {a:#x}: an address has 7 bits, without the one for reading"); }
        if !self.send(u8(a * 2 + (read ? 1 : 0)))? {
            self.end()?;
            return I2cError.NoAnswer(a);
        }
    }

    fn sendAll(view self, int a, view List<u8> data) : void ! I2cError {
        for b in data {
            if !self.send(b)? {
                self.end()?;
                return I2cError.NoAnswer(a);
            }
        }
    }

    fn receive(view self, int a, int n) : List<u8> ! I2cError {
        self.address(a, true)?;
        var out = List<u8>();
        for i in 0..n {
            var v = 0;
            for k in 0..8 { v = v * 2 + (self.bit(true)? ? 1 : 0); }
            // every byte but the last is answered
            self.bit(i == n - 1)?;
            ref out.push(u8(v));
        }
        self.end()?;
        out
    }
}

// open sets up a bus on two pins, at up to hz clocks a second.
fn open(int sda, int scl, int hz = 100000) : I2c {
    I2c { sda: gpio.openDrain(sda), scl: gpio.openDrain(scl), half: 500000000 / max(hz, 1000) }
}
