// mesp.chip: the ESP32 chips bic builds for, and two machines of QEMU the
// tests run on.
//
// Addresses are those the ESP-IDF's linker scripts and bootloader use
// (components/esp_system/ld/<chip>/memory.ld.in): static memory ends where
// the second-stage bootloader's own code is while it loads the program;
// the heap also takes what is after it.

import mesp.ops as me;

struct Chip {
    str name;
    // the name people write: ESP32-S3
    str title;
    int r32;
    // the number in an image's header (esp_chip_id_t)
    int id;
    // flash seen as data and as code, by the cache; equal where the chip
    // has one address space for both
    int drom;
    int irom;
    // fast code in internal memory, and how much there is before it takes
    // memory that data uses (at the address iram - d2i)
    int iram;
    int iramOwn;
    // internal memory as data
    int dram;
    int dramEnd;
    // the code address of a byte of dram is d2i more
    int d2i;
    // more memory for the heap once the program runs
    int heap2;
    int heap2End;
    bool fpu;
    // S32C1I, or the A extension
    bool cas;
    // a machine of QEMU's: all in one memory, started from the ELF file
    bool flat = false;
    // where the ROM and the chip's own bootloader find the bootloader
    int bootOffset = 0;
}

fn chips() : List<Chip> {
    [
        Chip {
            name: "esp32", title: "ESP32", r32: me.R32_XT, id: 0, drom: 0x3F400000, irom: 0x400D0000, iram: 0x40080000, iramOwn: 0x20000,
            dram: 0x3FFB0000, dramEnd: 0x3FFDC200, d2i: 0, heap2: 0x3FFE7E30, heap2End: 0x40000000, fpu: true, cas: true, bootOffset: 0x1000,
        },
        Chip {
            name: "esp32s3", title: "ESP32-S3", r32: me.R32_XT, id: 9, drom: 0x3C000000, irom: 0x42000000, iram: 0x40374000, iramOwn: 0x4000,
            dram: 0x3FC88000, dramEnd: 0x3FCDB700, d2i: 0x6F0000, heap2: 0x3FCDB700, heap2End: 0x3FCED710, fpu: true, cas: true,
        },
        Chip {
            name: "esp32c3", title: "ESP32-C3", r32: me.R32_RV, id: 5, drom: 0x3C000000, irom: 0x42000000, iram: 0x40380000, iramOwn: 0,
            dram: 0x3FC80000, dramEnd: 0x3FCCE400, d2i: 0x700000, heap2: 0x3FCCE400, heap2End: 0x3FCDE710, fpu: false, cas: false,
        },
        Chip {
            name: "esp32c6", title: "ESP32-C6", r32: me.R32_RV, id: 13, drom: 0x42000000, irom: 0x42000000, iram: 0x40800000, iramOwn: 0,
            dram: 0x40800000, dramEnd: 0x4086E610, d2i: 0, heap2: 0x4086E610, heap2End: 0x4087E610, fpu: false, cas: true,
        },
        Chip {
            name: "esp32h2", title: "ESP32-H2", r32: me.R32_RV, id: 16, drom: 0x42000000, irom: 0x42000000, iram: 0x40800000, iramOwn: 0,
            dram: 0x40800000, dramEnd: 0x4083EFD0, d2i: 0, heap2: 0x4083EFD0, heap2End: 0x4084FEE0, fpu: false, cas: true,
        },
        // qemu-system-riscv32 -M virt and qemu-system-xtensa -M sim
        Chip {
            name: "qemurv32", title: "QEMU's RISC-V machine", r32: me.R32_RV, id: 0xFFFF, drom: 0x80200000, irom: 0x80200000, iram: 0x80000000,
            iramOwn: 0, dram: 0x80000000, dramEnd: 0x80200000, d2i: 0, heap2: 0x81000000, heap2End: 0x87000000, fpu: false, cas: false, flat: true,
        },
        Chip {
            name: "qemuxtensa", title: "QEMU's Xtensa machine", r32: me.R32_XT, id: 0xFFFF, drom: 0x00200000, irom: 0x00200000, iram: 0x00010000,
            iramOwn: 0, dram: 0x00010000, dramEnd: 0x00200000, d2i: 0, heap2: 0x01000000, heap2End: 0x07000000, fpu: true, cas: true, flat: true,
        },
    ]
}

// find is the chip a --target names ("esp32-s3" and "esp32s3" alike), or
// null.
fn find(view str s) : Chip? {
    let n = s.toLower();
    let bare = if n.startsWith("esp32-") { "esp32{n.sub(6, n.len())}" } else { n };
    for c in chips() {
        if c.name == bare { return c; }
    }
    null
}

fn archOf(view Chip c) : str { if c.r32 == me.R32_RV { "riscv32" } else { "xtensa" } }
