// Random bytes on the ESP32 chips: the chip's generator. It is fed by
// noise of the clocks, and by the radio or the ADC's noise source while
// one is on; the hardware manual counts on it for keys only then
// (docs/esp32.md).

fn osRandom(*u8 p, int n) : bool unsafe {
    var i = 0;
    var u32 w = 0;
    while i < n {
        if i & 3 == 0 { w = core.espRandom(); }
        p[i] = u8.wrap(w >> u32(8 * (i & 3)));
        i += 1;
    }
    true
}
