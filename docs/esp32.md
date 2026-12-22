# ESP32 microcontrollers

`bic build --target <chip> prog.bi` compiles a Bismuth program for a chip of
the ESP32 family. bic does all of it: code for the processor, the image the
chip boots, and the runtime. No C compiler, assembler or SDK is needed.

| Target | Chip | Processor |
|---|---|---|
| `esp32` | ESP32 (ESP32-WROOM, -WROVER, PICO, ...) | Xtensa LX6, two cores, FPU |
| `esp32s3` | ESP32-S3 | Xtensa LX7, two cores, FPU |
| `esp32c3` | ESP32-C3 | RISC-V rv32imc |
| `esp32c6` | ESP32-C6 | RISC-V rv32imac |
| `esp32h2` | ESP32-H2 | RISC-V rv32imac |

There are two ways to use it:

| | A program of its own | A part of an ESP-IDF project |
|---|---|---|
| Command | `bic build --target esp32c3 blink.bi` | `bic build --library --target esp32c3 -o app.o app.bi` |
| Result | `blink.elf` and `blink.bin`, ready to flash | `app.o`, an object file the project links |
| Under it | nothing: std drives the chip itself | ESP-IDF, FreeRTOS and its C library |
| Wi-Fi, sockets, files | no | yes: `std.net`, `std.net.http`, TLS, `std.io.fs` |

## A first program

```bismuth
import std.esp.gpio;

fn main() {
    let led = gpio.output(4);
    loop {
        led.toggle();
        print("led {led.isSet()}");
        sleep(500.ms);
    }
}
```

```sh
bic run --target esp32c3 blink.bi     # build, flash over USB, show what it prints
```

`bic run` needs [espflash](https://github.com/esp-rs/espflash)
(`cargo install espflash`), which also writes a bootloader and a partition
table. To flash by hand:

```sh
bic build --target esp32c3 -o blink blink.bi     # blink.elf, blink.bin
espflash flash --monitor --chip esp32c3 blink.elf
esptool write-flash 0x10000 blink.bin            # a board that already has a bootloader
```

`blink.bin` is an ordinary app image: ESP-IDF's second stage bootloader
loads it from the partition `factory` at `0x10000` (or an OTA partition),
checks its SHA-256 and starts it. Pin numbers are the chip's GPIO numbers.

## What a program has

| | |
|---|---|
| Output | `print` and `eprint` go to UART0 (115200 8N1), and on chips with a USB Serial/JTAG port to that too. `std.io.stdin` reads them |
| Heap | the chip's internal memory that code and variables leave: `esp.heap()` tells how much |
| Main stack | 16 KB; `--stack 32k` gives another size |
| Tasks | `spawn`, `async`, `Chan`, `Mutex`, `parallel for` all work, on one core. A task runs until it waits (`sleep`, `await`, a channel, a `gpio` watch): nothing interrupts it but interrupt handlers, so a loop that never waits holds up the others (`yieldNow()` lets them run) |
| Task stacks | 6 KB each; `esp.setTaskStack(32.kb)` for those spawned after it. TLS and public-key cryptography need 32 KB. A task that overflows its stack ends the program with a message |
| The end | a panic's message goes to the port, and the chip restarts after a second; so it does when `main` returns an error or `os.exit` has a status but 0. After `main` ends well the chip rests until its next reset |
| Clock | `time.now()` counts from the start. The date starts in 1970 until `esp.setTime` |
| Random numbers | the chip's generator. Without Wi-Fi or Bluetooth on it has only the noise of its own oscillator |
| Floats | `f32` uses the FPU on the ESP32 and S3. `f64`, and `f32` on the C3, C6 and H2, are done in software, many times slower |
| Arithmetic | `int` is 64 bits as everywhere. Two registers hold it, so in a tight loop `i32` and `u32` are faster |

bic keeps a `T?`, a list or a pointer in memory as it does everywhere, so a
pointer takes 8 bytes of a struct though the chip's are 4. A struct shared
with C code has `u32` where C has a pointer.

Not there in a program of its own: Wi-Fi and Bluetooth, sockets, files, deep
sleep, the second core, PSRAM and writing to flash. A module that needs an
operating system fails the build, and a note says which one it is.
`strtod` reads no hexadecimal floats. For all of these, build a part of an
ESP-IDF project.

C objects (`--link-static`) go into a program only by way of an ESP-IDF
project, and `--allocator=bismuth` is for machines with megabytes. `-g` adds
no line numbers yet; the `.elf` file names each function, so
`addr2line -f -e blink.elf 0x42001234` tells where a trap's `pc` was.

`-Os` makes a program about a third smaller than the default `-O2`.

## std.esp

The devices of the chip. Each module works the same in both kinds of
program, and on each chip as far as the chip has the device.

```bismuth
import std.esp;

fn main() {
    print("{esp.chip()}, started by {esp.resetReason()}, {esp.mac():hex}");
    let h = esp.heap();
    print("{h.used} of {h.total} bytes in use, {h.peak} at most, {h.largest} in one piece");
    esp.spin(10.us);                    // a wait without other tasks, for a device
    let from = esp.cycles();            // the processor's clock, a u32
    print("{esp.cycles() - from} cycles");
    if h.used > 200000 { esp.restart(); }
}
```

### Pins

```bismuth
import std.esp.gpio;

fn main() {
    let relay = gpio.output(5);
    let button = gpio.input(9, .Up);         // .Up, .Down or .None
    var presses = button.watch(.Falling);    // counts edges by interrupt
    loop {
        if !ref presses.wait(10.s) { print("nobody"); continue; }
        relay.toggle();
        print("{presses.count()} presses, now {button.read()}");
    }
}
```

`openDrain(n)` is for a wire several devices share, `strength(n, 0..3)` sets
how much current a pin drives, `release()` lets a pin go. `deviceOut` and
`deviceIn` join a pin to a signal of the chip's GPIO matrix, for a device
std has no module for. A pin the chip does not have, or that its flash
uses, is a panic. A switch bounces: wait 20 ms before the next `wait`.

### Serial ports

```bismuth
import std.esp.uart;

fn main() {
    let gps = uart.open(1, uart.Config { tx: 6, rx: 7, baud: 9600 });
    gps.write("$PMTK314,-1*04\r\n");
    loop {
        let line = gps.readLine(2.s);
        if line == null { print("silence, {gps.lost()} bytes lost"); continue; }
        print(line);
    }
}
```

What comes in is kept by an interrupt (`buffer`, 1024 bytes), so a task may
be busy elsewhere. `read(most, limit)` and `readByte(limit)` give bytes,
`parity`, `bits` and `stopBits` are in `Config`.

### I2C

```bismuth
import std.esp.i2c;

fn main() : void ! i2c.I2cError {
    let bus = i2c.open(8, 9, 400000);           // SDA, SCL, clocks a second
    print("found {bus.scan()}");
    bus.writeReg(0x68, 0x6B, 0)?;                // wake an MPU-6050
    loop {
        let raw = bus.writeRead(0x68, [0x3B], 6)?;
        print("x {i16.wrap(int(raw[0]) << 8 | int(raw[1]))}");
        sleep(100.ms);
    }
}
```

The pins are any two; std drives them itself, so a transfer keeps the
processor busy (25 µs a byte at 400 kHz) and there may be several buses. The
pull-ups inside the chip are on, but are weak: use resistors of 4.7 kΩ for
long wires or 400 kHz. A device that does not answer is
`I2cError.NoAnswer(address)`, a line held low `I2cError.Stuck`.

### SPI

```bismuth
import std.esp.spi;

fn main() {
    let bus = spi.open(spi.Config { sck: 4, mosi: 6, miso: 5, hz: 10000000 });
    let flash = bus.device(7);                   // its chip select pin
    let id = flash.writeRead([0x9F], 3);         // select, send, receive, release
    print("{id:hex}");
}
```

One bus (SPI2), full duplex, modes 0 to 3, and as many devices as there are
pins. `select()` and `release()` keep a device selected over several calls.

### PWM, LEDs, pulses, ADC

```bismuth
import std.esp.adc;
import std.esp.leds;
import std.esp.pwm;

fn main() {
    let lamp = pwm.open(3, 5000);
    let servo = pwm.open(10, 50);
    servo.setTime(1500.us);                       // the middle
    var strip = leds.open(8, 16);                 // WS2812, SK6812, "NeoPixel"
    let knob = adc.open(2);
    loop {
        lamp.set(f32(knob.average(8)) / 4095.0);
        ref strip.fill(leds.Color { r: 20, g: 0, b: u8(knob.read() / 64) });
        strip.show();
        print("{knob.millivolts()} mV");
        sleep(20.ms);
    }
}
```

- `pwm`: 8 channels (6 on the C3, C6 and H2) with four frequencies among them.
- `rmt`: `rmt.open(pin).send(pulses)` puts out a list of
  `Pulse { high, low }` with exact times, and `sendBits` bytes as pulses, as
  an infrared remote or a 1-wire LED chip wants them. `leds` is made with it.
- `adc`: ADC1's pins, 12 bits. `millivolts` uses the nominal range and not
  the chip's own calibration: expect it to be off by several percent, and more near the ends of
  the range.

### Watchdog, interrupts

```bismuth
import std.esp.watchdog;

fn main() {
    watchdog.start(5.s);      // the chip restarts if feed is not called for 5 s
    loop {
        watchdog.feed();
        sleep(1.s);
    }
}
```

`std.esp.irq` has a function of yours called at a device's interrupt:
`unsafe { irq.handle(source, core.fnAddr(onIrq), arg); }` with
`export c fn onIrq(*u8 arg) unsafe`. The handler may read and write device
registers and memory with `core.atomicLoad`, `core.atomicStore` and
`core.atomicAdd`, and call `irq.wake()` so that waiting tasks look again. It
must not allocate, print or wait. `std.esp.regs` has the addresses of the
devices std uses.

## In an ESP-IDF project

[`samples/esp-idf`](../samples/esp-idf) is a whole project: Wi-Fi started by
a few lines of C, an HTTP client and a blinking LED in Bismuth. Its
`main/CMakeLists.txt` is the part to copy: it has CMake run
`bic build --library --target ${IDF_TARGET}` and links the object.

```sh
cd samples/esp-idf
idf.py set-target esp32s3
idf.py menuconfig              # Bismuth app: the network's name and password
idf.py flash monitor
```

- The Bismuth side is what `export c fn` exports. `app_main` may be one of
  them, or C calls the functions it wants. Any C function of ESP-IDF is an
  `extern c fn`; `str` arguments go as `const char *`, a C handle is a `u32`
  or a `*u8`.
- Call it from one FreeRTOS task: that task's Bismuth tasks run while it is
  inside a Bismuth function that waits. A blocking C call holds them up.
- That FreeRTOS task's stack is the main stack:
  `CONFIG_ESP_MAIN_TASK_STACK_SIZE=16384` for `app_main`.
- `print` goes to ESP-IDF's console, `std.net` uses lwIP
  (`CONFIG_LWIP_MAX_SOCKETS`), `std.io.fs` what the project mounted, by its
  path (`/spiffs/a.txt`). The heap is ESP-IDF's, PSRAM included.
- Both of ESP-IDF's C libraries work, newlib and picolibc.
- FreeRTOS may run something else in the middle of a `spin`, an I2C transfer
  or a `leds.show`. The first two then only take longer; a long strip of LEDs may
  flicker while Wi-Fi is busy.
- HTTPS needs the date (`esp.setTime` after SNTP has it) and the CA
  certificates to trust, since the chip has no store of them:

```bismuth
import std.net.http;
import std.net.tls;

const CA = core.includeStr("ca.pem");       // compiled into the program

async fn fetch(str url) : str ! http.HttpError {
    var o = tls.Options {};
    match ref o.roots.addPem(CA) { Ok => {}, Err(e) => panic("ca.pem: {e.message()}") }
    let r = await http.send({ url: url, tlsOptions: o })?;
    r.body
}
```

## Tests

`BIC_ESP=riscv32 bic run tests/runner.bi -- --bic ./bic -run TestRun` (and
`BIC_ESP=xtensa`) runs the programs of `tests/run` on QEMU, which has a
machine for each of the two processors: `qemu-system-riscv32` and
`qemu-system-xtensa` of Linux distributions. `bic run --target qemurv32`
and `qemuxtensa` run one program there. Those machines have none of the
chips' devices: `tests/run/devices_esp.bi` compares what the modules of
`std.esp` write to the registers.
