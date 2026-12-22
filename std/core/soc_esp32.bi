// The ESP32's registers where the runtime needs them (std.esp has the rest): the
// addresses are the ESP-IDF's, components/soc/esp32.

const ESP_CHIP = "esp32";
const ESP_CORES = 2;
// the serial port the ROM set up, 115200 baud: where bytes are written and
// where they are read and its state is
const SOC_UART_TX = 0x60000000;
const SOC_UART = 0x3FF40000;
const SOC_UART_ROOM = 120;
// the USB port of the chip's own, 0: none
const SOC_USB = 0;
// the clock: the system timer at 16 MHz, or timer 0 of group 0 at 40 MHz
const SOC_SYSTIMER = 0;
const SOC_TIMG0 = 0x3FF5F000;
const SOC_TIMG1 = 0x3FF60000;
// the watchdog that runs from reset: its settings and its lock, and those
// of the one on the chip's power
const SOC_RWDT = 0x3FF4808C;
const SOC_RWDT_LOCK = 0x3FF480A4;
const SOC_SWD = 0;
const SOC_SWD_LOCK = 0;
const SOC_SWD_KEY = 0;
const SOC_SWD_OFF = 0;
// a write of bit 31 resets the chip
const SOC_RESET = 0x3FF48000;
// the random generator's next word
const SOC_RNG = 0x60035144;
const SOC_RNG_DATE = 0;
// 1 and 2: one of the machines of QEMU the tests run on
const SOC_QEMU = 0;
