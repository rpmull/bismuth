// The ESP32-S3's registers and numbers std.esp uses, from the ESP-IDF's
// headers (components/soc).

// GPIO: the pins, the matrix that joins them to the devices, and their pads
const PINS = 49;
const GPIO = 0x60004000;
const GPIO_PIN0 = 0x60004074;
const GPIO_OUT_SEL = 0x60004554;
const GPIO_IN_SEL = 0x60004154;
const GPIO_IN_ON = 128;
const GPIO_OUT_PLAIN = 0x100;
const GPIO_OEN_SEL = 0x400;
const GPIO_OUT_INV = 0x200;
const GPIO_IN_INV = 64;
const IO_MUX = 0x60009004;
const IO_MUX_GPIO = 1;
const USB_CONF = 0x60038018;
const USB_PAD_ON = 0x4000;
const USB_PIN = 19;
const PIN_NO_OUT = 49;
const PIN_GAP = 22;
const PIN_GAP_END = 26;
const GPIO_IRQ_ON = 1;
const XTENSA = true;
// where the pads' registers are, from PAD_BASE; 0: no such pin
const PAD_BASE = 0;
const [1]u8 PADS = [0];
// the pins that work in the chip's sleep: their register from RTC_IO, and its
// bits for a resistor up (from bit 8), down (16), and for the pad's use there (24)
const LOW_PADS = true;
const [49]u32 LOW_PAD = [0x131c1b84, 0x131c1b88, 0x131c1b8c, 0x131c1b90, 0x131c1b94, 0x131c1b98, 0x131c1b9c, 0x131c1ba0, 0x131c1ba4, 0x131c1ba8, 0x131c1bac, 0x131c1bb0, 0x131c1bb4, 0x131c1bb8, 0x131c1bbc, 0x131c1bc0, 0x131c1bc4, 0x131c1bc8, 0x131c1bcc, 0x131c1bd0, 0x131c1bd4, 0x131c1bd8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

// serial ports
const UART0 = 0x60000000;
const UART1 = 0x60010000;
const UART2 = 0x6002E000;
const UART_MHZ = 40;
const UART_DIV_MAX = 0xFFF;
const UART_CNT = 0x3FF;
const UART0_TX = 12;
const UART0_RX = 12;
const UART1_TX = 15;
const UART1_RX = 15;
const UART2_TX = 18;
const UART2_RX = 18;
const UART0_CLK = 0x600C0018;
const UART0_CLK_BIT = 4;
const UART0_RST = 0x600C0020;
const UART0_RST_BIT = 4;
const UART1_CLK = 0x600C0018;
const UART1_CLK_BIT = 32;
const UART1_RST = 0x600C0020;
const UART1_RST_BIT = 32;
const UART2_CLK = 0x600C001C;
const UART2_CLK_BIT = 0x200;
const UART2_RST = 0x600C0024;
const UART2_RST_BIT = 0x200;
const UART0_IRQ = 27;
const UART1_IRQ = 28;
const UART2_IRQ = 29;

// SPI
const SPI2 = 0x60024000;
const SPI_MHZ = 80;
const SPI_SCK = 101;
const SPI_MISO = 102;
const SPI_MOSI = 103;
const SPI_CLKM = 0;
const SPI2_CLK = 0x600C0018;
const SPI2_CLK_BIT = 64;
const SPI2_RST = 0x600C0020;
const SPI2_RST_BIT = 64;

// LEDC, the PWM device
const LEDC = 0x60019000;
const LEDC_TIMER = 0x600190A0;
const LEDC_CONF = 0x600190D0;
const LEDC_GAMMA = 0;
const LEDC_CHANNELS = 8;
const LEDC_BITS = 14;
const LEDC_MHZ = 40;
const LEDC_DIV_SHIFT = 4;
const LEDC_UPDATE = 0x2000000;
const LEDC_RESET = 0x800000;
const LEDC_TICK = 0;
const LEDC_SIG = 73;
const LEDC_SCLK_SEL = 3;
const LEDC_SCLK = 0;
const LEDC_CLK = 0x600C0018;
const LEDC_CLK_BIT = 0x800;
const LEDC_RST = 0x600C0020;
const LEDC_RST_BIT = 0x800;

// RMT, the pulse device
const RMT_CONF0 = 0x60016020;
const RMT_CONF1 = 0;
const RMT_RAW = 0x60016070;
const RMT_CLEAR = 0x6001607C;
const RMT_THR_BIT = 0x100;
const RMT_ERR_BIT = 16;
const RMT_LIMIT = 0x600160A0;
const RMT_SYS = 0x600160C0;
const RMT_MEM = 0x60016800;
const RMT_WORDS = 48;
const RMT_MHZ = 80;
const RMT_SCLK_SEL = 1;
const RMT_SIG = 81;
const RMT_SCLK = 0;
const RMT_SCLK_ON = 0;
const RMT_CLK = 0x600C0018;
const RMT_CLK_BIT = 0x200;
const RMT_RST = 0x600C0020;
const RMT_RST_BIT = 0x200;

// ADC 1
const ADC_KIND = 2;
const ADC_PIN0 = 1;
const ADC_CHANNELS = 10;
const SENS = 0x60008800;
const SARADC = 0x60040000;
const SARADC_DIV = 0;
const SARADC_CLKM = 0;
const RTC_IO = 0x60008400;
const SARADC_CLK = 0x600C0018;
const SARADC_CLK_BIT = 0x10000000;
const SARADC_RST = 0x600C0020;
const SARADC_RST_BIT = 0x10000000;

// interrupts: which of the processor's the devices' go to, and the processor's own
const IRQ_MAP = 0x600C2000;
const IRQ_GPIO = 16;
const IRQ_LINE = 2;
const IRQ_CPU = 0;
const IRQ_PRIO = 0;
const IRQ_LEVEL = 0;

// the chip: why it started, its address, the general timer group
const RESET_WHY = 0x60008038;
const RESET_BITS = 63;
const MAC = 0x60007044;
const TIMG1 = 0x60020000;
const TIMG_UPDATE = 0;
const TIMG1_CLK = 0x600C0018;
const TIMG1_CLK_BIT = 0x8000;
const TIMG1_WCLK = 0;
const TIMG_WDT_MHZ = 80;
