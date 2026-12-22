// The registers std.esp uses for tests in QEMU (qemuxtensa): the ESP32's, moved to
// memory of the machine, where they do nothing and tests look at them.

// GPIO: the pins, the matrix that joins them to the devices, and their pads
const PINS = 40;
const GPIO = 0x07044000;
const GPIO_PIN0 = 0x07044088;
const GPIO_OUT_SEL = 0x07044530;
const GPIO_IN_SEL = 0x07044130;
const GPIO_IN_ON = 128;
const GPIO_OUT_PLAIN = 0x100;
const GPIO_OEN_SEL = 0x400;
const GPIO_OUT_INV = 0x200;
const GPIO_IN_INV = 64;
const IO_MUX = 0;
const IO_MUX_GPIO = 2;
const USB_CONF = 0;
const USB_PAD_ON = 0;
const USB_PIN = 99;
const PIN_NO_OUT = 34;
const PIN_GAP = 28;
const PIN_GAP_END = 32;
const GPIO_IRQ_ON = 4;
const XTENSA = true;
// where the pads' registers are, from PAD_BASE; 0: no such pin
const PAD_BASE = 0x07049000;
const [40]u8 PADS = [68, 136, 64, 132, 72, 108, 96, 100, 104, 84, 88, 92, 52, 56, 48, 60, 76, 80, 112, 116, 120, 124, 128, 140, 0, 36, 40, 44, 0, 0, 0, 0, 28, 32, 20, 24, 4, 8, 12, 16];
// the pins that work in the chip's sleep: their register from RTC_IO, and its
// bits for a resistor up (from bit 8), down (16), and for the pad's use there (24)
const LOW_PADS = true;
const [40]u32 LOW_PAD = [0x131c1b98, 0, 0x131c1b9c, 0, 0x131c1b94, 0, 0, 0, 0, 0, 0, 0, 0x131c1ba8, 0x131c1ba4, 0x131c1bac, 0x131c1ba0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x111c1b84, 0x111c1b88, 0x131c1bb0, 0, 0, 0, 0, 0x1117168c, 0x121c1b8c, 0x1d000080, 0x1c000080, 0x1b00007c, 0x1a00007c, 0x1900007c, 0x1800007c];

// serial ports
const UART0 = 0x07040000;
const UART1 = 0x07050000;
const UART2 = 0x0706E000;
const UART_MHZ = 80;
const UART_DIV_MAX = 0xFFFFF;
const UART_CNT = 255;
const UART0_TX = 14;
const UART0_RX = 14;
const UART1_TX = 17;
const UART1_RX = 17;
const UART2_TX = 198;
const UART2_RX = 198;
const UART0_CLK = 0x070000C0;
const UART0_CLK_BIT = 4;
const UART0_RST = 0x070000C4;
const UART0_RST_BIT = 4;
const UART1_CLK = 0x070000C0;
const UART1_CLK_BIT = 32;
const UART1_RST = 0x070000C4;
const UART1_RST_BIT = 32;
const UART2_CLK = 0x070000C0;
const UART2_CLK_BIT = 0x800000;
const UART2_RST = 0x070000C4;
const UART2_RST_BIT = 0x800000;
const UART0_IRQ = 34;
const UART1_IRQ = 35;
const UART2_IRQ = 36;

// SPI
const SPI2 = 0x07064000;
const SPI_MHZ = 80;
const SPI_SCK = 8;
const SPI_MISO = 9;
const SPI_MOSI = 10;
const SPI_CLKM = 0;
const SPI2_CLK = 0x070000C0;
const SPI2_CLK_BIT = 64;
const SPI2_RST = 0x070000C4;
const SPI2_RST_BIT = 64;

// LEDC, the PWM device
const LEDC = 0x070590A0;
const LEDC_TIMER = 0x07059160;
const LEDC_CONF = 0x07059190;
const LEDC_GAMMA = 0;
const LEDC_CHANNELS = 8;
const LEDC_BITS = 20;
const LEDC_MHZ = 80;
const LEDC_DIV_SHIFT = 5;
const LEDC_UPDATE = 0x4000000;
const LEDC_RESET = 0x1000000;
const LEDC_TICK = 0x2000000;
const LEDC_SIG = 79;
const LEDC_SCLK_SEL = 0;
const LEDC_SCLK = 0;
const LEDC_CLK = 0x070000C0;
const LEDC_CLK_BIT = 0x800;
const LEDC_RST = 0x070000C4;
const LEDC_RST_BIT = 0x800;

// RMT, the pulse device
const RMT_CONF0 = 0x07056020;
const RMT_CONF1 = 0x07056024;
const RMT_RAW = 0x070560A0;
const RMT_CLEAR = 0x070560AC;
const RMT_THR_BIT = 0x1000000;
const RMT_ERR_BIT = 4;
const RMT_LIMIT = 0x070560D0;
const RMT_SYS = 0x070560F0;
const RMT_MEM = 0x07056800;
const RMT_WORDS = 64;
const RMT_MHZ = 80;
const RMT_SCLK_SEL = 0;
const RMT_SIG = 87;
const RMT_SCLK = 0;
const RMT_SCLK_ON = 0;
const RMT_CLK = 0x070000C0;
const RMT_CLK_BIT = 0x200;
const RMT_RST = 0x070000C4;
const RMT_RST_BIT = 0x200;

// ADC 1
const ADC_KIND = 1;
const ADC_PIN0 = 0;
const ADC_CHANNELS = 8;
const SENS = 0x07048800;
const SARADC = 0;
const SARADC_DIV = 0;
const SARADC_CLKM = 0;
const RTC_IO = 0x07048400;
const SARADC_CLK = 0;
const SARADC_CLK_BIT = 0;
const SARADC_RST = 0;
const SARADC_RST_BIT = 0;

// interrupts: which of the processor's the devices' go to, and the processor's own
const IRQ_MAP = 0x07000104;
const IRQ_GPIO = 22;
const IRQ_LINE = 6;
const IRQ_CPU = 0;
const IRQ_PRIO = 0;
const IRQ_LEVEL = 0;

// the chip: why it started, its address, the general timer group
const RESET_WHY = 0x07048034;
const RESET_BITS = 63;
const MAC = 0x0705A004;
const TIMG1 = 0x07060000;
const TIMG_UPDATE = 0;
const TIMG1_CLK = 0x070000C0;
const TIMG1_CLK_BIT = 0x8000;
const TIMG1_WCLK = 0;
const TIMG_WDT_MHZ = 80;
