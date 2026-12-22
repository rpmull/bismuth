// std.esp.leds: chains of lights that take their colours from one wire
// (WS2812, SK6812, "NeoPixel"), such as the one on many boards.
//
//     import std.esp.leds;
//
//     let strip = leds.open(8, 1);                  // pin 8, one light
//     strip.set(0, leds.Color { r: 20, g: 0, b: 40 });
//     strip.show();

import std.esp.rmt;
import std.esp.dev;

struct Color {
    u8 r = 0;
    u8 g = 0;
    u8 b = 0;
}

// Strip has the colours of a chain; show sends them.
struct Strip {
    rmt.Rmt out;
    // green, red, blue: the order of the wire
    List<u8> bytes;

    fn len(view self) : int { self.bytes.len() / 3 }

    fn set(ref self, int i, Color c) {
        self.bytes[3 * i] = c.g;
        self.bytes[3 * i + 1] = c.r;
        self.bytes[3 * i + 2] = c.b;
    }

    fn get(view self, int i) : Color { Color { g: self.bytes[3 * i], r: self.bytes[3 * i + 1], b: self.bytes[3 * i + 2] } }

    fn fill(ref self, Color c) {
        for i in 0..self.len() { ref self.set(i, c); }
    }

    // show has the lights take the colours: 30 microseconds for each.
    fn show(view self) {
        self.out.sendBits(self.bytes,
            rmt.Pulse { high: Duration { nanos: 350 }, low: Duration { nanos: 900 } },
            rmt.Pulse { high: Duration { nanos: 800 }, low: Duration { nanos: 450 } });
        // the wire at rest is what has them take effect
        dev.spin(300000);
    }
}

// open is a chain of count lights on pin n, all off (after a show).
fn open(int n, int count) : Strip {
    var b = List<u8>();
    for i in 0..3 * count { ref b.push(0); }
    Strip { out: rmt.open(n), bytes: b }
}
