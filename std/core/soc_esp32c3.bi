// The ESP32-C3's registers where the runtime needs them (std.esp has the rest): the
// addresses are the ESP-IDF's, components/soc/esp32c3.

const ESP_CHIP = "esp32c3";
const ESP_CORES = 1;
// the serial port the ROM set up, 115200 baud: where bytes are written and
// where they are read and its state is
const SOC_UART_TX = 0x60000000;
const SOC_UART = 0x60000000;
const SOC_UART_ROOM = 120;
// the USB port of the chip's own, 0: none
const SOC_USB = 0x60043000;
// the clock: the system timer at 16 MHz, or timer 0 of group 0 at 40 MHz
const SOC_SYSTIMER = 0x60023000;
const SOC_TIMG0 = 0x6001F000;
const SOC_TIMG1 = 0x60020000;
// the watchdog that runs from reset: its settings and its lock, and those
// of the one on the chip's power
const SOC_RWDT = 0x60008090;
const SOC_RWDT_LOCK = 0x600080A8;
const SOC_SWD = 0x600080AC;
const SOC_SWD_LOCK = 0x600080B0;
const SOC_SWD_KEY = 0x8F1D312A;
const SOC_SWD_OFF = 0x40000000;
// a write of bit 31 resets the chip
const SOC_RESET = 0x60008000;
// the random generator's next word
const SOC_RNG = 0x600260B0;
const SOC_RNG_DATE = 0;
// 1 and 2: one of the machines of QEMU the tests run on
const SOC_QEMU = 0;
