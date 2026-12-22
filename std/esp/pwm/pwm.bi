// std.esp.pwm: pins that are on for a part of the time, for the brightness
// of an LED, the speed of a motor or the place of a servo, by the chip's
// LEDC device.
//
//     import std.esp.pwm;
//
//     let led = pwm.open(5, 1000);        // pin 5, a thousand times a second
//     led.set(0.25);                      // on for a quarter of the time
//     let servo = pwm.open(6, 50);
//     servo.setTime(1500.us);

import std.esp.regs;
import std.esp.dev;
import std.esp.gpio;

struct Pwm {
    int pin;
    int channel;
    int hz;
    // how fine set is: 2 to the power of bits steps
    int bits;

    // set has the pin on for the part share of the time, 0.0 to 1.0.
    fn set(view self, f32 share) { self.setSteps(int(clamp(share, 0.0, 1.0) * f32(1 << self.bits) + 0.5)); }

    // setTime has the pin on for t of each round.
    fn setTime(view self, Duration t) {
        self.setSteps((clamp(t.nanos, 0, 1000000000) * (self.hz << self.bits) + 500000000) / 1000000000);
    }

    fn setSteps(view self, int steps) {
        let at = channelAt(self.channel);
        dev.put(at + 8, clamp(steps, 0, 1 << self.bits) << 4);
        if regs.LEDC_GAMMA != 0 {
            // one step of no change
            let g = regs.LEDC_GAMMA + 16 * self.channel;
            dev.put(g + 4, 0);
            dev.spin(5000);
            dev.put(g, 3 | (1 << 21));
            dev.put(g + 4, 0);
            dev.spin(5000);
            dev.field(regs.LEDC_GAMMA + 0x80 + 4 * self.channel, 0, 5, 1);
            dev.set(at, 1 << 4);
            dev.set(at + 12, 1 << 31);
        } else {
            dev.set(at, 1 << 4);
            dev.put(at + 12, (1 << 31) | (1 << 30) | (1 << 20) | (1 << 10));
            dev.set(at, 1 << 4);
        }
    }

    // stop leaves the pin low, and its channel for another.
    fn stop(view self) unsafe {
        dev.clear(channelAt(self.channel), 1 << 2);
        gpio.output(self.pin);
        let u = used();
        u[0].channel[self.channel] = 0;
    }
}

// which channels are in use, by their timer + 1, and the timers' speeds
struct Used {
    [8]int channel;
    [4]int hz;
    [4]int bits;
}

fn used() : *Used unsafe { core.static<Used>("esp.pwm") }
fn channelAt(int n) : int { regs.LEDC + 20 * n }

// open gives pin n a pulse hz times a second, off at first. There are 8
// channels (6 on the ESP32-C3, C6 and H2) and four speeds at a time.
fn open(int n, int hz) : Pwm unsafe {
    let u = used();
    if dev.get(regs.LEDC_CLK) & regs.LEDC_CLK_BIT == 0 || u[0].hz[0] == 0 { start(); }
    var ch = 0;
    while ch < regs.LEDC_CHANNELS && u[0].channel[ch] != 0 { ch += 1; }
    if ch == regs.LEDC_CHANNELS { panic("std.esp.pwm: all {regs.LEDC_CHANNELS} channels are in use"); }
    let t = timerFor(u, hz);
    u[0].channel[ch] = t + 1;
    let at = channelAt(ch);
    dev.put(at + 4, 0);
    dev.put(at, t | (1 << 2));
    let p = Pwm { pin: n, channel: ch, hz: hz, bits: u[0].bits[t] };
    p.setSteps(0);
    gpio.deviceOut(n, regs.LEDC_SIG + ch);
    p
}

fn start() {
    dev.on(regs.LEDC_CLK, regs.LEDC_CLK_BIT, regs.LEDC_RST, regs.LEDC_RST_BIT);
    if regs.LEDC_SCLK != 0 {
        dev.field(regs.LEDC_SCLK, 20, 2, regs.LEDC_SCLK_SEL);
        dev.set(regs.LEDC_SCLK, 1 << 22);
    } else {
        // the crystal (3), or on the ESP32 its bus's clock (1)
        dev.field(regs.LEDC_CONF, 0, 2, regs.LEDC_TICK != 0 ? 1 : 3);
    }
}

// timerFor is a timer that goes round hz times a second: one that does
// already, or a free one.
fn timerFor(*Used u, int hz) : int unsafe {
    var free = -1;
    for t in 0..4 {
        var busy = false;
        for c in 0..8 { busy = busy || u[0].channel[c] == t + 1; }
        if busy && u[0].hz[t] == hz { return t; }
        if !busy && free < 0 { free = t; }
    }
    if free < 0 { panic("std.esp.pwm: four speeds at most at a time"); }
    // as many steps as the clock has room for: the divider has 8 bits of a
    // fraction and 10 before it
    let clock = regs.LEDC_MHZ * 1000000;
    // (and one step less than it could count: always on is one more than the
    // last step)
    var bits = regs.LEDC_BITS - 1;
    while bits > 1 && clock * 256 / (max(hz, 1) << bits) < 256 { bits -= 1; }
    let div = clock * 256 / (max(hz, 1) << bits);
    if hz < 1 || div > 0x3FFFF || div < 256 { panic("std.esp.pwm: {hz} Hz is out of the {core.ESP_CHIP}'s range"); }
    let at = regs.LEDC_TIMER + 8 * free;
    let v = bits | (div << regs.LEDC_DIV_SHIFT) | regs.LEDC_TICK;
    dev.put(at, v | regs.LEDC_RESET);
    dev.put(at, v);
    dev.put(at, v | regs.LEDC_UPDATE);
    u[0].hz[free] = hz;
    u[0].bits[free] = bits;
    free
}
