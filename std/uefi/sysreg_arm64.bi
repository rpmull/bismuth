// AArch64 system registers, barriers and device access, for bare-metal
// code built with --target uefi --arch arm64: the helpers
// compiler/mpe/efi_arm64.bi puts in every AArch64 image. Only in AArch64
// builds (an x86-64 build has none of these names).
//
// The EL1 registers are for code running at EL1, as an operating system
// kernel does once it owns the machine (UEFI firmware on AArch64 starts an
// image at EL1, or at EL2 under some firmware: currentEl says which).
// Those that change the machine's state are unsafe extern c fns, called
// inside unsafe; the counters and identification registers are safe.

// the exception level the code runs at: 1 or 2 (CurrentEL bits 3:2)
@cname("__bi_a64_current_el") extern c fn currentElRaw() : u64;
fn currentEl() : int { int((currentElRaw() >> 2) & 3) }

@cname("__bi_a64_read_sctlr") unsafe extern c fn readSctlr() : u64;
@cname("__bi_a64_write_sctlr") unsafe extern c fn writeSctlr(u64 value);
@cname("__bi_a64_read_ttbr0") unsafe extern c fn readTtbr0() : u64;
@cname("__bi_a64_write_ttbr0") unsafe extern c fn writeTtbr0(u64 value);
@cname("__bi_a64_read_ttbr1") unsafe extern c fn readTtbr1() : u64;
@cname("__bi_a64_write_ttbr1") unsafe extern c fn writeTtbr1(u64 value);
@cname("__bi_a64_read_tcr") unsafe extern c fn readTcr() : u64;
@cname("__bi_a64_write_tcr") unsafe extern c fn writeTcr(u64 value);
@cname("__bi_a64_read_mair") unsafe extern c fn readMair() : u64;
@cname("__bi_a64_write_mair") unsafe extern c fn writeMair(u64 value);
// the exception vector table's base (2 KB aligned)
@cname("__bi_a64_read_vbar") unsafe extern c fn readVbar() : u64;
@cname("__bi_a64_write_vbar") unsafe extern c fn writeVbar(u64 value);
// an exception's syndrome, faulting address, return address and saved state
@cname("__bi_a64_read_esr") unsafe extern c fn readEsr() : u64;
@cname("__bi_a64_read_far") unsafe extern c fn readFar() : u64;
@cname("__bi_a64_read_elr") unsafe extern c fn readElr() : u64;
@cname("__bi_a64_write_elr") unsafe extern c fn writeElr(u64 value);
@cname("__bi_a64_read_spsr") unsafe extern c fn readSpsr() : u64;
@cname("__bi_a64_write_spsr") unsafe extern c fn writeSpsr(u64 value);
// TPIDR_EL1: a per-processor pointer for the kernel
@cname("__bi_a64_read_tpidr") unsafe extern c fn readTpidr() : u64;
@cname("__bi_a64_write_tpidr") unsafe extern c fn writeTpidr(u64 value);

// the generic timer: its frequency, the physical count, and the EL1
// physical and virtual timers' countdown (tval) and control (ctl: bit 0
// enables, bit 1 masks the interrupt)
@cname("__bi_a64_read_cntfrq") extern c fn counterFrequency() : u64;
@cname("__bi_a64_read_cntpct") extern c fn physicalCount() : u64;
@cname("__bi_a64_write_cntp_tval") unsafe extern c fn writeCntpTval(u64 value);
@cname("__bi_a64_write_cntp_ctl") unsafe extern c fn writeCntpCtl(u64 value);
@cname("__bi_a64_write_cntv_tval") unsafe extern c fn writeCntvTval(u64 value);
@cname("__bi_a64_write_cntv_ctl") unsafe extern c fn writeCntvCtl(u64 value);

// the processor's affinity (MPIDR_EL1) and part number (MIDR_EL1)
@cname("__bi_a64_read_mpidr") extern c fn mpidr() : u64;
@cname("__bi_a64_read_midr") extern c fn midr() : u64;

// the instruction set's optional features (ID_AA64ISAR0_EL1: AES in bits
// 7:4, SHA1 11:8, SHA2 15:12, CRC32 19:16, atomics 23:20...;
// ID_AA64ISAR1_EL1) and the processor's (ID_AA64PFR0_EL1: the exception
// levels, FP and Advanced SIMD, the GIC's system registers...). At EL1 and EL2 they read directly; at EL0 the read
// traps, and an operating system that runs programs there answers it (as
// Linux and OSMX do) or the program faults.
@cname("__bi_a64_read_isar0") extern c fn isar0() : u64;
@cname("__bi_a64_read_isar1") extern c fn isar1() : u64;
@cname("__bi_a64_read_pfr0") extern c fn pfr0() : u64;

// TLB, caches and barriers
@cname("__bi_a64_tlbi_all") unsafe extern c fn tlbiAll();
@cname("__bi_a64_ic_iallu") unsafe extern c fn icInvalidateAll();
@cname("__bi_a64_dc_civac") unsafe extern c fn dcCleanInvalidate(*u8 addr);
@cname("__bi_a64_dc_cvac") unsafe extern c fn dcClean(*u8 addr);
@cname("__bi_a64_dc_ivac") unsafe extern c fn dcInvalidate(*u8 addr);
@cname("__bi_a64_dsb") extern c fn dsb();
@cname("__bi_a64_isb") extern c fn isb();

// eretTo enters lower-level code: SP_EL0 = sp, ELR_EL1 = pc, SPSR_EL1 =
// spsr, then eret (0 for EL0t with interrupts unmasked)
@cname("__bi_a64_eret_to") unsafe extern c fn eretTo(u64 pc, u64 sp, u64 spsr) : never;

// secure-monitor and hypervisor calls (SMCCC): x0 the function id, x1..x3
// its arguments, x0 the result; PSCI uses one or the other, as the
// firmware's device tree or ACPI FADT says
@cname("__bi_a64_smc") unsafe extern c fn smc(u64 id, u64 a1, u64 a2, u64 a3) : u64;
@cname("__bi_a64_hvc") unsafe extern c fn hvc(u64 id, u64 a1, u64 a2, u64 a3) : u64;

// device registers: one load or store of the width, never dropped, merged
// or reordered by the compiler (a store through a plain pointer may be)
@cname("__bi_a64_mmio_read8") unsafe extern c fn mmioRead8(*u8 addr) : u8;
@cname("__bi_a64_mmio_read16") unsafe extern c fn mmioRead16(*u8 addr) : u16;
@cname("__bi_a64_mmio_read32") unsafe extern c fn mmioRead32(*u8 addr) : u32;
@cname("__bi_a64_mmio_read64") unsafe extern c fn mmioRead64(*u8 addr) : u64;
@cname("__bi_a64_mmio_write8") unsafe extern c fn mmioWrite8(*u8 addr, u8 value);
@cname("__bi_a64_mmio_write16") unsafe extern c fn mmioWrite16(*u8 addr, u16 value);
@cname("__bi_a64_mmio_write32") unsafe extern c fn mmioWrite32(*u8 addr, u32 value);
@cname("__bi_a64_mmio_write64") unsafe extern c fn mmioWrite64(*u8 addr, u64 value);
