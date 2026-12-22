// std.esp.rmt: exact pulses on a pin, by the chip's RMT device: remote
// controls, and the lights std.esp.leds drives.
//
//     import std.esp.rmt;
//
//     let out = rmt.open(18);
//     out.send([rmt.Pulse { high: 9.ms, low: 4500.us }, rmt.Pulse { high: 560.us, low: 560.us }]);

import std.esp.regs;
import std.esp.dev;
import std.esp.gpio;

// Pulse is a time high, then a time low; each up to about 800 us per piece
// of the device's memory (longer ones take several).
struct Pulse {
    Duration high;
    Duration low;
}

// ticks of the device's clock: 25 ns, on the ESP32-H2 31.25
const DIV = regs.RMT_MHZ == 80 ? 2 : 1;
const OLD = regs.SARADC == 0;
const HALF = regs.RMT_WORDS / 2;

fn ticks(int ns) : int { ns * regs.RMT_MHZ / (1000 * DIV) }

// word is a high and a low of up to 32767 ticks, one word of the device's
// memory. A 0 would end the sending.
fn word(int high, int low) : int { max(high, 1) | 0x8000 | (max(low, 1) << 16) }

struct Rmt {
    int pin;

    // send puts pulses out, and returns when the last is.
    fn send(view self, view List<Pulse> pulses) {
        var words = List<u32>();
        for p in pulses {
            var hi = ticks(p.high.nanos);
            var lo = ticks(p.low.nanos);
            while hi > 32767 {
                // both halves of a word high
                let a = min(hi - 1, 65534);
                ref words.push(u32((a - a / 2) | 0x8000 | ((a / 2 | 0x8000) << 16)));
                hi -= a;
            }
            var first = min(lo, 32767);
            // a long low goes on in words of its own, which start low
            ref words.push(u32(word(hi, first)));
            lo -= first;
            while lo > 1 {
                let a = min(lo, 65534);
                ref words.push(u32((a - a / 2) | (a / 2 << 16)));
                lo -= a;
            }
        }
        run(self.pin, Source { bytes: List<u8>().asSlice(), words: words.asSlice(), zero: 0, one: 0, at: 0 });
    }

    // sendBits puts bytes out, the highest bit first: each bit is the pulse
    // zero or one.
    fn sendBits(view self, view List<u8> bytes, Pulse zero, Pulse one) {
        run(self.pin, Source {
            bytes: bytes.asSlice(), words: List<u32>().asSlice(), at: 0,
            zero: word(ticks(zero.high.nanos), ticks(zero.low.nanos)),
            one: word(ticks(one.high.nanos), ticks(one.low.nanos)),
        });
    }
}

// what is sent: words as they are, or bytes a bit at a time
struct Source {
    Slice<u8> bytes;
    Slice<u32> words;
    int zero;
    int one;
    int at;

    fn next(ref self) : int {
        let i = self.at;
        self.at += 1;
        if i < self.words.len() { return int(self.words[i]); }
        if i >= self.bytes.len() * 8 { return 0; }
        (self.bytes[i >> 3] >> (7 - (i & 7))) & 1 != 0 ? self.one : self.zero
    }

    // fill writes n words to the device's memory from word from on.
    fn fill(ref self, int from, int n) {
        for i in 0..n { dev.put(regs.RMT_MEM + 4 * (from + i), ref self.next()); }
    }
}

// run sends s on pin n: the device goes round its memory, and each half is written
// again while it sends the other.
fn run(int n, Source s0) {
    var s = s0;
    let total = max(s.words.len(), s.bytes.len() * 8);
    let conf = regs.RMT_CONF0;
    ref s.fill(0, regs.RMT_WORDS);
    dev.put(regs.RMT_CLEAR, 1 | regs.RMT_THR_BIT | regs.RMT_ERR_BIT);
    dev.put(regs.RMT_LIMIT, HALF);
    // the pin has the device's signal only while it sends: several may use it
    gpio.route(n, regs.RMT_SIG, false);
    if OLD {
        // the reading place to the start, then go
        dev.set(regs.RMT_CONF1, 1 << 3);
        dev.clear(regs.RMT_CONF1, 1 << 3);
        dev.set(regs.RMT_CONF1, 1);
    } else {
        dev.set(conf, 3 << 1);
        dev.clear(conf, 3 << 1);
        dev.set(conf, 1 << 24);
        dev.set(conf, 1);
    }
    var from = 0;
    // the longest there may be: every word both halves full
    let end = core.nowNanos() + (total + 2) * 2 * 32768 * 1000 * DIV / regs.RMT_MHZ + 1000000;
    loop {
        let raw = dev.get(regs.RMT_RAW);
        if raw & 1 != 0 { break; }
        if raw & regs.RMT_THR_BIT != 0 {
            dev.put(regs.RMT_CLEAR, regs.RMT_THR_BIT);
            ref s.fill(from, HALF);
            from = HALF - from;
        }
        if core.nowNanos() > end { break; }
    }
    dev.put(regs.RMT_CLEAR, 1);
    gpio.route(n, regs.GPIO_OUT_PLAIN, false);
}

// open sets the device up to send on pin n, which is low between pulses.
// Several pins may be open; each send goes to its own.
fn open(int n) : Rmt {
    dev.on(regs.RMT_CLK, regs.RMT_CLK_BIT, regs.RMT_RST, regs.RMT_RST_BIT);
    if OLD {
        // its memory is written directly, and goes round
        dev.set(regs.RMT_SYS, 3);
        // the divider, one block of memory, no carrier
        dev.put(regs.RMT_CONF0, DIV | (1 << 24));
        dev.put(regs.RMT_CONF1, (1 << 17) | (1 << 19));
    } else {
        if regs.RMT_SCLK != 0 {
            dev.field(regs.RMT_SCLK, 20, 2, regs.RMT_SCLK_SEL);
            // undivided: 1 + 0 + 0/1
            dev.field(regs.RMT_SCLK, 0, 20, 1 << 6);
            dev.set(regs.RMT_SCLK, regs.RMT_SCLK_ON);
            dev.set(regs.RMT_SYS, 1);
        } else {
            // the bus's clock (1), undivided (1 + 0 + 0/1), on
            dev.field(regs.RMT_SYS, 24, 2, regs.RMT_SCLK_SEL);
            dev.field(regs.RMT_SYS, 4, 20, 1 << 14);
            dev.set(regs.RMT_SYS, (1 << 26) | 1);
        }
        dev.put(regs.RMT_CONF0, (1 << 4) | (1 << 6) | (DIV << 8) | (1 << 16) | (1 << 24));
    }
    gpio.output(n);
    Rmt { pin: n }
}
