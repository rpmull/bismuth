// Random bytes in an ESP-IDF project: its esp_fill_random, the chip's
// generator, which has the radio's noise while Wi-Fi or Bluetooth is on
// (bootloader_random_enable gives it the ADC's otherwise).

extern c fn esp_fill_random(*u8 buf, u32 n);

fn osRandom(*u8 p, int n) : bool unsafe {
    esp_fill_random(p, u32.wrap(n));
    true
}
