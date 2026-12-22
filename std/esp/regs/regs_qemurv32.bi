// The registers std.esp uses for tests in QEMU (qemurv32): the ESP32-C3's, moved to
// memory of the machine, where they do nothing and tests look at them.

// GPIO: the pins, the matrix that joins them to the devices, and their pads
const PINS = 22;
const GPIO = 0x87004000;
const GPIO_PIN0 = 0x87004074;
const GPIO_OUT_SEL = 0x87004554;
const GPIO_IN_SEL = 0x87004154;
const GPIO_IN_ON = 64;
const GPIO_OUT_PLAIN = 128;
const GPIO_OEN_SEL = 0x200;
const GPIO_OUT_INV = 0x100;
const GPIO_IN_INV = 32;
const IO_MUX = 0x87009004;
const IO_MUX_GPIO = 1;
const USB_CONF = 0x87043018;
const USB_PAD_ON = 0x4000;
const USB_PIN = 18;
const PIN_NO_OUT = 22;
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
const UART0 = 0x87000000;
const UART1 = 0x87010000;
const UART2 = 0;
const UART_MHZ = 40;
const UART_DIV_MAX = 0xFFF;
const UART_CNT = 0x3FF;
const UART0_TX = 6;
const UART0_RX = 6;
const UART1_TX = 9;
const UART1_RX = 9;
const UART2_TX = 0;
const UART2_RX = 0;
const UART0_CLK = 0x870C0010;
const UART0_CLK_BIT = 4;
const UART0_RST = 0x870C0018;
const UART0_RST_BIT = 4;
const UART1_CLK = 0x870C0010;
const UART1_CLK_BIT = 32;
const UART1_RST = 0x870C0018;
const UART1_RST_BIT = 32;
const UART2_CLK = 0;
const UART2_CLK_BIT = 0;
const UART2_RST = 0;
const UART2_RST_BIT = 0;
const UART0_IRQ = 21;
const UART1_IRQ = 22;
const UART2_IRQ = 0;

// SPI
const SPI2 = 0x87024000;
const SPI_MHZ = 80;
const SPI_SCK = 63;
const SPI_MISO = 64;
const SPI_MOSI = 65;
const SPI_CLKM = 0;
const SPI2_CLK = 0x870C0010;
const SPI2_CLK_BIT = 64;
const SPI2_RST = 0x870C0018;
const SPI2_RST_BIT = 64;

// LEDC, the PWM device
const LEDC = 0x87019000;
const LEDC_TIMER = 0x870190A0;
const LEDC_CONF = 0x870190D0;
const LEDC_GAMMA = 0;
const LEDC_CHANNELS = 6;
const LEDC_BITS = 14;
const LEDC_MHZ = 40;
const LEDC_DIV_SHIFT = 4;
const LEDC_UPDATE = 0x2000000;
const LEDC_RESET = 0x800000;
const LEDC_TICK = 0;
const LEDC_SIG = 45;
const LEDC_SCLK_SEL = 3;
const LEDC_SCLK = 0;
const LEDC_CLK = 0x870C0010;
const LEDC_CLK_BIT = 0x800;
const LEDC_RST = 0x870C0018;
const LEDC_RST_BIT = 0x800;

// RMT, the pulse device
const RMT_CONF0 = 0x87016010;
const RMT_CONF1 = 0;
const RMT_RAW = 0x87016038;
const RMT_CLEAR = 0x87016044;
const RMT_THR_BIT = 0x100;
const RMT_ERR_BIT = 16;
const RMT_LIMIT = 0x87016058;
const RMT_SYS = 0x87016068;
const RMT_MEM = 0x87016400;
const RMT_WORDS = 48;
const RMT_MHZ = 80;
const RMT_SCLK_SEL = 1;
const RMT_SIG = 51;
const RMT_SCLK = 0;
const RMT_SCLK_ON = 0;
const RMT_CLK = 0x870C0010;
const RMT_CLK_BIT = 0x200;
const RMT_RST = 0x870C0018;
const RMT_RST_BIT = 0x200;

// ADC 1
const ADC_KIND = 3;
const ADC_PIN0 = 0;
const ADC_CHANNELS = 5;
const SENS = 0;
const SARADC = 0x87040000;
const SARADC_DIV = 0;
const SARADC_CLKM = 0;
const RTC_IO = 0;
const SARADC_CLK = 0x870C0010;
const SARADC_CLK_BIT = 0x10000000;
const SARADC_RST = 0x870C0018;
const SARADC_RST_BIT = 0x10000000;

// interrupts: which of the processor's the devices' go to, and the processor's own
const IRQ_MAP = 0x870C2000;
const IRQ_GPIO = 16;
const IRQ_LINE = 7;
const IRQ_CPU = 0;
const IRQ_PRIO = 0x870C2114;
const IRQ_LEVEL = 0x870C2194;

// the chip: why it started, its address, the general timer group
const RESET_WHY = 0x87008038;
const RESET_BITS = 63;
const MAC = 0x87008844;
const TIMG1 = 0x87020000;
const TIMG_UPDATE = 0x400000;
const TIMG1_CLK = 0x870C0010;
const TIMG1_CLK_BIT = 0x8000;
const TIMG1_WCLK = 0;
const TIMG_WDT_MHZ = 80;
