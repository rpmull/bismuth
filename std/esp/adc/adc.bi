// std.esp.adc: the voltage on a pin, by the chip's first converter.
//
//     import std.esp.adc;
//
//     let pot = adc.open(4);
//     print("{pot.read()} of 4095, about {pot.millivolts()} mV");
//
// The numbers are the converter's own, without the correction Espressif
// measures for each chip and keeps in its fuses: millivolts may be a tenth
// off, and more near the ends. For better, measure two known voltages and
// correct with those.

import std.esp.regs;
import std.esp.dev;
import std.esp.gpio;

struct Adc {
    int pin;
    int channel;

    // read is 0 to 4095, for 0 V to about 3 V.
    fn read(view self) : int { convert(self.channel) }

    // average is the mean of n readings: one jumps about.
    fn average(view self, int n) : int {
        var sum = 0;
        for i in 0..n { sum += self.read(); }
        sum / max(n, 1)
    }

    fn millivolts(view self) : int { self.average(16) * FULL / 4095 }
}

// the voltage of the highest number, in mV, at the attenuation used
const FULL = regs.ADC_KIND == 1 ? 3300 : regs.ADC_KIND == 2 ? 3100 : 2900;

// the ESP32's channels are on these pins, the others' on pins in a row
const [8]u8 PINS32 = [36, 37, 38, 39, 32, 33, 34, 35];

fn channelOf(int n) : int {
    if regs.ADC_KIND == 1 {
        for i in 0..8 {
            if int(PINS32[i]) == n { return i; }
        }
        return -1;
    }
    let c = n - regs.ADC_PIN0;
    c >= 0 && c < regs.ADC_CHANNELS ? c : -1
}

const S = regs.SENS;
const A = regs.SARADC;

// where the ESP32 and the S3 have a conversion's start, result and channel
const START = S + (regs.ADC_KIND == 1 ? 0x54 : 0x0C);

fn open(int n) : Adc {
    let c = channelOf(n);
    if c < 0 { panic("std.esp.adc: pin {n} of the {core.ESP_CHIP} can't be measured"); }
    // the pad to the converter: neither read, driven nor pulled
    gpio.Pin { n: n }.release();
    if regs.ADC_KIND != 3 {
        let r = gpio.lowPad(n);
        let at = regs.RTC_IO + (r & 0xFF);
        dev.set(at, 1 << ((r >> 24) & 31));
    }
    if regs.ADC_KIND == 1 {
        // no amplifier, no Hall sensor
        dev.clear(regs.RTC_IO + 0x78, 1 << 31);
        dev.field(S + 0x0C, 16, 2, 2);
        dev.clear(S + 0x10, 0xFFF);
        dev.put(S + 0x08, 1 | (1 << 16));
        dev.field(S + 0x0C, 0, 16, 1);
        // the converter powered, its clock, 12 bits, turned the right way
        dev.field(S + 0x0C, 18, 2, 3);
        dev.field(S, 0, 8, 1);
        dev.field(S + 0x2C, 0, 2, 3);
        dev.field(S, 16, 2, 3);
        dev.set(S, 1 << 28);
        dev.clear(S, 1 << 27);
        dev.set(S + 0x58, 3 << 26);
        dev.set(START, (1 << 18) | (1 << 31));
    }
    if regs.ADC_KIND == 2 {
        dev.set(S + 0x104, 1 << 30);
        dev.field(S + 0x3C, 29, 2, 3);
        dev.field(S, 0, 8, 1);
        dev.clear(S, 1 << 28);
        dev.clear(S + 0x10, 1 << 31);
        dev.set(START, (1 << 18) | (1 << 31));
    }
    if regs.ADC_KIND == 3 {
        if regs.SARADC_CLKM != 0 {
            // the converter's clock and its registers' (bit 2 and reset 3)
            dev.set(regs.SARADC_CLK, 4);
            dev.on(regs.SARADC_CLK, regs.SARADC_CLK_BIT, regs.SARADC_RST, regs.SARADC_RST_BIT | 8);
            // from the crystal, by 16 + 0/1
            dev.field(regs.SARADC_CLKM, 20, 2, 0);
            dev.field(regs.SARADC_CLKM, 0, 20, (15 << 12) | (1 << 6));
            dev.set(regs.SARADC_CLKM, 1 << 22);
        } else {
            dev.on(regs.SARADC_CLK, regs.SARADC_CLK_BIT, regs.SARADC_RST, regs.SARADC_RST_BIT);
            // the bus's clock (2), by 16
            dev.put(A + 0x54, 15 | (1 << 8) | (1 << 20) | (2 << 21));
        }
        // powered, clocked, by one
        dev.set(A, 1 << 6);
        dev.field(A, 27, 2, 3);
        dev.field(A, 7, 8, 1);
        if regs.SARADC_DIV != 0 { dev.field(regs.SARADC_DIV, 8, 8, 1); }
    } else {
        // attenuation 3: up to about 3 V
        dev.field(S + (regs.ADC_KIND == 1 ? 0x34 : 0x14), 2 * c, 2, 3);
    }
    Adc { pin: n, channel: c }
}

fn convert(int c) : int {
    if regs.ADC_KIND != 3 {
        dev.field(START, 19, 12, 1 << c);
        if regs.ADC_KIND == 1 { dev.until(S + 0x3C, 7 << 22, 0, 1000000); }
        dev.clear(START, 1 << 17);
        dev.set(START, 1 << 17);
        dev.until(START, 1 << 16, 1 << 16, 1000000);
        return dev.get(START) & 0xFFF;
    }
    // one conversion: the unit's bit, the attenuation, the channel
    dev.put(A + 0x4C, 1 << 31);
    dev.put(A + 0x20, (1 << 31) | (3 << 23) | (c << 25));
    dev.set(A + 0x20, 1 << 29);
    // the converter's slow clock has to see the start and its end
    dev.spin(3000);
    dev.clear(A + 0x20, 1 << 29);
    dev.until(A + 0x44, 1 << 31, 1 << 31, 1000000);
    // the number follows the end by a few clocks
    dev.spin(6000);
    let v = dev.get(A + 0x2C) & 0xFFF;
    dev.put(A + 0x20, (3 << 23) | (15 << 25));
    v
}
