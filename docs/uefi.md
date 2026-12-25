# The UEFI target

`bic build --target uefi prog.bi` writes `prog.efi`: an x86-64 EFI
application (PE32+, subsystem 10) that UEFI firmware starts directly, with
no operating system and no C library under it. It is for boot loaders,
firmware tools and operating system kernels written in Bismuth. With
`--arch arm64` it is an AArch64 one (machine 0xaa64), for Arm machines
with UEFI firmware: servers, the Raspberry Pi 4 and 5 with their UEFI
firmware, QEMU's virt machine with AAVMF ([AArch64](#aarch64)).

```sh
bic build --target uefi -o BOOTX64.EFI kernel.bi
tools/uefi/qemu-boot.sh BOOTX64.EFI          # boot it under QEMU with OVMF
```

To boot it on a machine or VM, copy it to `EFI/BOOT/BOOTX64.EFI` on a FAT
partition (the EFI system partition) and boot with UEFI firmware.

## Support

The image imports nothing. Code is generated as for Windows x64 (UEFI's
calling convention is Microsoft's), and std's operating-system layer is
`std/core/sys_uefi.bi` and `sched_uefi.bi`:

| | |
|---|---|
| Output | `print` and `eprint` go to the firmware console (ConOut) while the boot services last, then to COM1 (0x3f8, 115200 8N1) when the machine has one (its scratch register keeps a value), unless the program installs a write hook; otherwise they are dropped |
| Input | none, unless the program installs a read hook (`std.io.stdin` reads it) |
| Heap | `malloc` and friends are std's: size classes, page runs and 2 MiB-aligned spans, over regions the boot services give (`AllocatePages`, 8 MiB at a time). After ExitBootServices the heap uses what it holds, `uefi.heapAdd` and the grow hook |
| C library | `memcpy` `memmove` `memset` `memcmp` `strlen` `strtod` `strtoll` `exit` `abort` are std's own; `%e`/`%f`/`%g` formatting and `strtod` are exact (glibc's results, bit for bit) |
| Math | the C math functions (`sin` `pow` `exp2` `cbrt` `fmod` ..., and `sinf` `powf` ...) are musl's, with the same results bit for bit (`std/core/math_uefi.bi`, written by `tools/libm/genlibm.py`); the image has only the ones the program calls, and a program's own `export c fn` of the same name takes the place of one |
| Ending | `main` returning 0 returns `EFI_SUCCESS` to the firmware (anything else `EFI_ABORTED`); `os.exit`, a panic and `abort` call the boot services' `Exit`, or the exit hook, or halt the processor once there are no boot services |
| Clock | the clock hook; without one, time only moves forward by a step per reading, and `sleep` uses the boot services' `Stall` |
| Threads, tasks | one thread: `spawn`, `async` and `startThread` end the program with a message saying so; `parallel for` runs its iterations on the one thread. Locks are spin locks, so code running on several processors (a kernel's) may share the heap and the output |
| Panic traps | `core.panicTrap` works (setjmp and longjmp in the image's entry stub) |

Modules that need an operating system (`std.os`, `std.io.fs`, `std.net`,
...) are not there. A call to a C function nothing defines fails the build
with a message naming it: define it with `export c fn`, which binds
`extern c fn` declarations of that name to it.

## std.uefi

`import std.uefi;` has the firmware's services and the runtime's hooks:

```bismuth
import std.uefi;

fn main() : void ! uefi.EfiError {
    let fb = uefi.framebuffer()?;            // the GOP's linear framebuffer
    let rsdp = unsafe { uefi.acpiRsdp() };   // ACPI 2.0 RSDP, *u8?
    let low = uefi.allocatePagesBelow(1, 0xfffff)?;
    let map = uefi.exitBootServices()?;      // the firmware is gone now
    for e in map.entries {
        if e.kind == uefi.CONVENTIONAL { print("{e.physicalStart:x} {e.pages}"); }
    }
}
```

- Firmware: `imageHandle` `systemTable` `bootServices` `runtimeServices`
  `hasBootServices`, `memoryMap` (`MemoryMap { entries, key }` of
  `MemoryDescriptor { kind, physicalStart, virtualStart, pages, attribute }`),
  `allocatePages(n, kind)` `allocatePagesBelow(n, max, kind)` `freePages`,
  `exitBootServices` (returns the final map), `stall(us)`,
  `locateProtocol(guid)`, `handleProtocol(handle, guid)`,
  `configTable(guid)`, `acpiRsdp`, `framebuffer`
  (`Framebuffer { base, size, width, height, stride, format }`), the memory
  type constants (`CONVENTIONAL`, `LOADER_DATA`, `ACPI_RECLAIM`, ...).
- Files: `loadedImage()` (`LoadedImage { base, size, device }`, the
  program's own image) and `readFile(path) : List<u8> ! EfiError`, a whole
  file from the volume the program was loaded from (`"osmium/initrd"`; `/`
  or `\` between names), while the boot services last.
  Errors are `EfiError.Status(code)`, `NoBootServices` and `NotFound(what)`.
- Hooks, each an `export c fn`'s address (`core.fnAddr`): `setWriteHook`
  (`(i32 fd, *u8 buf, int n) : int`), `setReadHook` (the same),
  `setExitHook` (`(i32 code)`, must not return), `setClockHook`
  (`() : int`, nanoseconds), `setHeapGrowHook` (`(int n) : *u8`), and
  `heapAdd(p, n)` to give the heap memory directly.
- The CPU (instructions Bismuth has no statements for, as `unsafe extern c
  fn`s): `inb` `inw` `inl` `outb` `outw` `outl`, `rdmsr` `wrmsr`,
  `readCr0` `readCr2` `readCr3` `readCr4` `writeCr0` `writeCr3` `writeCr4`,
  `lgdt` `lidt` (a `DescriptorPointer`'s address) `ltr` `reloadSegments(cs, ds)`,
  `cli` `sti` `hlt` `stiHlt` `invlpg`, `fxsave` `fxrstor`,
  `callOnStack(f, arg, top)`, `syscall(regs)` (a user-mode program's
  `syscall` instruction: 11 `u64`s in and out of rax, rdi, rsi, rdx, r8,
  r9, r10, r12, r13, r14 and r15; the kernel must keep rbx, rbp and rsp); safe: `pause` `rdtsc` `rflags` `mfence`
  `cpuid(leaf, subleaf) : Cpuid`.

An interrupt handler's entry, a system call's and a context switch need
code no function can be (they save every register and end in `iretq` or
`sysretq`): a kernel writes those few instructions itself into executable
memory, and the rest of its handlers are Bismuth.

## AArch64

```sh
bic build --target uefi --arch arm64 -o BOOTAA64.EFI kernel.bi
tools/uefi/qemu-boot-arm64.sh BOOTAA64.EFI     # QEMU virt with AAVMF
```

On a machine it is `EFI/BOOT/BOOTAA64.EFI` on the EFI system partition.
Code is AAPCS64, which is UEFI's convention on AArch64, and the runtime,
`std.uefi` and the firmware services are the same as on x86-64. The entry
stub (`compiler/mpe/efi_arm64.bi`) gives the helpers AArch64 bodies:

| x86-64 helper | on AArch64 |
|---|---|
| `cli` `sti` `hlt` `stiHlt` | mask and unmask IRQ and FIQ in DAIF; `wfi` |
| `pause` `mfence` `invlpg` | `yield`; `dmb sy`; `tlbi vaae1is` for the page |
| `rdtsc` `rflags` | the generic timer's virtual count (`cntvct_el0`); DAIF |
| `fxsave` `fxrstor` | `q0`..`q31`, 512 bytes |
| `syscall(regs)` | `svc #0`: `regs[0]` in and out of x8, `regs[1..8]` of x0..x7, `regs[9]` and `regs[10]` of x9 and x10 |
| `callOnStack` | the same |
| ports, MSRs, CR0..CR4, `lgdt` `lidt` `ltr` `reloadSegments`, `cpuid` | no AArch64 meaning: reads give 0, writes do nothing |

and add the AArch64 system registers, in `std.uefi` only for `--arch
arm64` (`std/uefi/sysreg_arm64.bi`):

- `currentEl()` (1 or 2), `counterFrequency()`, `physicalCount()`,
  `mpidr()`, `midr()`, `dsb()`, `isb()`;
- unsafe: `readSctlr`/`writeSctlr`, `readTtbr0`/`writeTtbr0`,
  `readTtbr1`/`writeTtbr1`, `readTcr`/`writeTcr`, `readMair`/`writeMair`,
  `readVbar`/`writeVbar`, `readEsr`, `readFar`, `readElr`/`writeElr`,
  `readSpsr`/`writeSpsr`, `readTpidr`/`writeTpidr`; the EL1 physical and
  virtual timers (`writeCntpTval` `writeCntpCtl` `writeCntvTval`
  `writeCntvCtl`); `tlbiAll`, `icInvalidateAll`, `dcClean`,
  `dcInvalidate`, `dcCleanInvalidate`; `eretTo(pc, sp, spsr)` (into EL0,
  say); `smc` and `hvc(id, a1, a2, a3)` for PSCI and other firmware calls;
- `mmioRead8/16/32/64(addr)` and `mmioWrite8/16/32/64(addr, value)`: one
  device access of that width, which the compiler never drops, merges or
  moves, as it may a store through a plain pointer.

There is no COM1: after ExitBootServices output is dropped unless the
program sets a write hook, as a kernel does for its UART (a PL011 is at
0x09000000 on QEMU virt and `0x107d001000` on the Raspberry Pi 5; the
firmware's device tree or ACPI SPCR table says where).

## Started by another loader

The entry stub hands the runtime the two values it was called with, the
image handle and the system table. When the second is not an EFI system
table (its signature isn't `IBI SYST`), the image was started by some other
loader, such as an operating system written in Bismuth starting one of its
programs: there are no boot services, and the program installs the hooks
(output, exit, heap) that its loader's interface provides. So the same
target builds a kernel and the programs it runs.

A loader can hand the program a `uefi.HostedTable` instead (its first
field is `HOSTED_SIGNATURE`, "BIHOST01"): a first heap region
(`heapBase`, `heapSize`) and hook addresses (`writeHook`, `readHook`,
`exitHook`, `clockHook`, `growHook`, 0 for none), which the runtime
installs before `main`, and `user`, a value of the loader's own that the
program reads as `uefi.hosted()!.user`. `argc`, `argv` and `envp` pass a
command line and environment as C has them (`argv`: `argc` pointers to
NUL-terminated strings; `envp`: `"NAME=value"` strings ending with a null
pointer; 0 for none): the runtime's argument cells and `getenv` read them.
A `heapSize` with its low bit set
(the region's size is the rest) says the grow hook also takes pages back:
blocks of 2 MiB and more are 2 MiB-aligned runs of whole 2 MiB pages,
their free list kept outside them, and when the program frees one of
4 MiB or more, the runtime calls the grow hook with `-(address | count)`,
the block's 2 MiB-aligned address and how many 2 MiB pages it has. The
loader may unmap them, and must map them again, zeroed, when they are
touched; the result is ignored. Without the bit the hook is only ever
called with a positive size.
Without a write hook such a
program's output is dropped; without an exit hook, ending spins.
The loader relocates the image (it has base relocations) and calls its
entry point with the Microsoft x64 convention (AAPCS64 for an AArch64
image).

## Tests

`tests/uefi` holds programs for this target. The runner's `TestUefiImages`
builds them and checks the images; `TestUefiBoot` boots each under QEMU
with OVMF (`tools/uefi/qemu-boot.sh`, skipped without them): `floats_efi`
must print what `floats.bi` prints on the host, and `machine` exercises the
heap, panic traps, the CPU helpers, the firmware's services and leaving them.
`tests/uefi_arm64` holds the same for AArch64 (built with `-I tests/uefi`):
`TestUefiArm64Images` checks the images and `TestUefiArm64Boot` boots them
on QEMU's virt machine with AAVMF (`tools/uefi/qemu-boot-arm64.sh`), whose
result is the program's last line, `testio: pass` or `testio: fail`, before
it powers off through PSCI.
