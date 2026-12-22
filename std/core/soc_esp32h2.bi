// The ESP32-H2's registers where the runtime needs them (std.esp has the rest): the
// addresses are the ESP-IDF's, components/soc/esp32h2.

const ESP_CHIP = "esp32h2";
const ESP_CORES = 1;
// the serial port the ROM set up, 115200 baud: where bytes are written and
// where they are read and its state is
const SOC_UART_TX = 0x60000000;
const SOC_UART = 0x60000000;
const SOC_UART_ROOM = 120;
// the USB port of the chip's own, 0: none
const SOC_USB = 0x6000F000;
// the clock: the system timer at 16 MHz, or timer 0 of group 0 at 40 MHz
const SOC_SYSTIMER = 0x6000B000;
const SOC_TIMG0 = 0x60009000;
const SOC_TIMG1 = 0x6000A000;
// the watchdog that runs from reset: its settings and its lock, and those
// of the one on the chip's power
const SOC_RWDT = 0x600B1C00;
const SOC_RWDT_LOCK = 0x600B1C1C;
const SOC_SWD = 0x600B1C20;
const SOC_SWD_LOCK = 0x600B1C24;
const SOC_SWD_KEY = 0x50D83AA1;
const SOC_SWD_OFF = 0x40000000;
// a write of bit 31 resets the chip
const SOC_RESET = 0x600B1034;
// the random generator's next word
const SOC_RNG = 0x600B280C;
const SOC_RNG_DATE = 0x600B2BFC;
// 1 and 2: one of the machines of QEMU the tests run on
const SOC_QEMU = 0;
