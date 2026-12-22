// std.esp's devices on QEMU's machines, where their registers are plain
// memory: what each module writes there is what a chip's device would be
// told. (The values were compared with those the ESP-IDF's own low-level
// drivers write for the same settings.)
import std.esp;
import std.esp.dev;
import std.esp.gpio;
import std.esp.uart;
import std.esp.spi;
import std.esp.i2c;
import std.esp.pwm;
import std.esp.adc;
import std.esp.rmt;
import std.esp.leds;
import std.esp.watchdog;

const BASE = core.ESP_CHIP == "qemurv32" ? 0x87000000 : 0x07000000;

// written shows the registers that are not 0, by their last 20 bits, and
// clears them.
fn written(str what) {
    var b = StrBuf.new();
    ref b.write(what);
    for i in 0..0x40000 {
        let v = dev.get(BASE + 4 * i);
        if v == 0 { continue; }
        ref b.write(" {4 * i:05x}={v:x}");
        dev.put(BASE + 4 * i, 0);
    }
    print(b.str());
}

fn main() {
    let xtensa = core.ESP_CHIP == "qemuxtensa";
    print("{esp.resetReason()} {esp.mac().len()} {esp.heap().total > 0}");
    let led = gpio.output(4, true);
    written("output");
    led.toggle();
    gpio.input(2, .Up);
    written("input");
    gpio.openDrain(5);
    gpio.strength(5, 1);
    written("open drain");
    let w = gpio.Pin { n: 4 }.watch(.Any);
    print("{w.count()}");
    written("watch");
    w.stop();
    let port = uart.open(1, uart.Config { tx: 6, rx: 7, baud: 9600, parity: .Even, bits: 7, stopBits: 2 });
    print("{port.available()} {port.readByte(1.ms)}");
    written("uart");
    let bus = spi.open(spi.Config { sck: 6, mosi: 7, miso: 2, hz: 10000000, mode: 1 });
    let List<u8> bytes = [1, 2, 3, 4, 5, 6];
    let back = bus.device(10).transfer(bytes);
    print("{back}");
    written("spi");
    let p = pwm.open(5, 1000);
    p.set(0.25);
    written("pwm");
    p.setTime(500.us);
    written("half");
    let a = adc.open(xtensa ? 34 : 4);
    print("{a.read()}");
    written("adc");
    let strip = leds.open(8, 1);
    strip.show();
    written("leds");
    watchdog.start(5.s);
    written("watchdog");
    // nothing answers on wires that are only memory: they read low
    print("{i2c.open(4, 5).readReg(0x76, 0xD0)}");
}
