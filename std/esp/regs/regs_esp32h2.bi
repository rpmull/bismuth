// The ESP32-H2's registers and numbers std.esp uses, from the ESP-IDF's
// headers (components/soc).

// GPIO: the pins, the matrix that joins them to the devices, and their pads
const PINS = 28;
const GPIO = 0x60091000;
const GPIO_PIN0 = 0x60091074;
const GPIO_OUT_SEL = 0x60091554;
const GPIO_IN_SEL = 0x60091154;
const GPIO_IN_ON = 128;
const GPIO_OUT_PLAIN = 128;
const GPIO_OEN_SEL = 0x200;
const GPIO_OUT_INV = 0x100;
const GPIO_IN_INV = 64;
const IO_MUX = 0x60090004;
const IO_MUX_GPIO = 1;
const USB_CONF = 0x6000F018;
const USB_PAD_ON = 0x4000;
const USB_PIN = 26;
const PIN_NO_OUT = 28;
const PIN_GAP = 99;
const PIN_GAP_END = 99;
const GPIO_IRQ_ON = 1;
const XTENSA = false;
// where the pads' registers are, from PAD_BASE; 0: no such pin
const PAD_BASE = 0;
const [1]u8 PADS = [0];
// the pins that work in the chip's sleep: their register from RTC_IO, and its
// bits for a resistor up (from bit 8), down (16), and for the pad's use there (24)
const LOW_PADS = false;
const [1]u32 LOW_PAD = [0];

// serial ports
const UART0 = 0x60000000;
const UART1 = 0x60001000;
const UART2 = 0;
const UART_MHZ = 32;
const UART_DIV_MAX = 0xFFF;
const UART_CNT = 255;
const UART0_TX = 6;
const UART0_RX = 6;
const UART1_TX = 9;
const UART1_RX = 9;
const UART2_TX = 0;
const UART2_RX = 0;
const UART0_CLK = 0x60096000;
const UART0_CLK_BIT = 1;
const UART0_RST = 0x60096000;
const UART0_RST_BIT = 2;
const UART1_CLK = 0x6009600C;
const UART1_CLK_BIT = 1;
const UART1_RST = 0x6009600C;
const UART1_RST_BIT = 2;
const UART2_CLK = 0;
const UART2_CLK_BIT = 0;
const UART2_RST = 0;
const UART2_RST_BIT = 0;
const UART0_IRQ = 33;
const UART1_IRQ = 34;
const UART2_IRQ = 0;

// SPI
const SPI2 = 0x60081000;
const SPI_MHZ = 48;
const SPI_SCK = 63;
const SPI_MISO = 64;
const SPI_MOSI = 65;
const SPI_CLKM = 0x600960C0;
const SPI2_CLK = 0x600960BC;
const SPI2_CLK_BIT = 1;
const SPI2_RST = 0x600960BC;
const SPI2_RST_BIT = 2;

// LEDC, the PWM device
const LEDC = 0x60008000;
const LEDC_TIMER = 0x600080A0;
const LEDC_CONF = 0x600081F0;
const LEDC_GAMMA = 0x60008100;
const LEDC_CHANNELS = 6;
const LEDC_BITS = 20;
const LEDC_MHZ = 32;
const LEDC_DIV_SHIFT = 5;
const LEDC_UPDATE = 0x4000000;
const LEDC_RESET = 0x1000000;
const LEDC_TICK = 0;
const LEDC_SIG = 0;
const LEDC_SCLK_SEL = 0;
const LEDC_SCLK = 0x60096040;
const LEDC_CLK = 0x6009603C;
const LEDC_CLK_BIT = 1;
const LEDC_RST = 0x6009603C;
const LEDC_RST_BIT = 2;

// RMT, the pulse device
const RMT_CONF0 = 0x60007010;
const RMT_CONF1 = 0;
const RMT_RAW = 0x60007038;
const RMT_CLEAR = 0x60007044;
const RMT_THR_BIT = 0x100;
const RMT_ERR_BIT = 16;
const RMT_LIMIT = 0x60007058;
const RMT_SYS = 0x60007068;
const RMT_MEM = 0x60007400;
const RMT_WORDS = 48;
const RMT_MHZ = 32;
const RMT_SCLK_SEL = 0;
const RMT_SIG = 71;
const RMT_SCLK = 0x60096038;
const RMT_SCLK_ON = 0x200000;
const RMT_CLK = 0x60096034;
const RMT_CLK_BIT = 1;
const RMT_RST = 0x60096034;
const RMT_RST_BIT = 2;

// ADC 1
const ADC_KIND = 3;
const ADC_PIN0 = 1;
const ADC_CHANNELS = 5;
const SENS = 0;
const SARADC = 0x6000E000;
const SARADC_DIV = 0x6009614C;
const SARADC_CLKM = 0x60096084;
const RTC_IO = 0;
const SARADC_CLK = 0x60096080;
const SARADC_CLK_BIT = 1;
const SARADC_RST = 0x60096080;
const SARADC_RST_BIT = 2;

// interrupts: which of the processor's the devices' go to, and the processor's own
const IRQ_MAP = 0x60010000;
const IRQ_GPIO = 22;
const IRQ_LINE = 2;
const IRQ_CPU = 0x20001000;
const IRQ_PRIO = 0x20001010;
const IRQ_LEVEL = 0x20001090;

// the chip: why it started, its address, the general timer group
const RESET_WHY = 0x600B0410;
const RESET_BITS = 31;
const MAC = 0x600B0844;
const TIMG1 = 0x6000A000;
const TIMG_UPDATE = 0x400000;
const TIMG1_CLK = 0x60096050;
const TIMG1_CLK_BIT = 1;
const TIMG1_WCLK = 0x60096058;
const TIMG_WDT_MHZ = 32;
