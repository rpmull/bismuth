// The AArch64 entry stub of an EFI application (bic build --target uefi
// --arch arm64) and AArch64 bodies for the helpers std.uefi declares, plus
// the system-register helpers std.uefi.arm64 declares.
//
// UEFI calls the image's entry with the AAPCS64 convention as
// EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *st) in x0 and x1.
// The stub passes the pair to the program's entry as argv (argc 0), as the
// x86-64 stub does, and returns EFI_SUCCESS when main returns 0, else
// EFI_ABORTED.
//
// Every helper is an AAPCS64 leaf (arguments in x0..x7, result in x0). The
// x86 ones with no AArch64 meaning keep their names so that the same std
// compiles: port I/O reads 0 and writes go nowhere, the x86 control and
// model-specific registers read 0, descriptor-table loads do nothing.
// The rest map onto their AArch64 counterparts: cli and sti mask and
// unmask IRQ and FIQ in DAIF, hlt is wfi, pause is yield, rflags reads
// DAIF, rdtsc reads the generic timer's virtual count, mfence is dmb sy,
// invlpg invalidates one page's TLB entries, fxsave and fxrstor keep
// q0..q31 (512 bytes), cpuid gives zeros, and syscall is svc #0 with the
// number in x8.
//
// The instruction words were assembled with llvm-mc -triple=aarch64; each
// carries its instruction.

import mx86.asm;
import mx86.x86;
import marm64.arm64;
import mpe.efi;

// w is a helper from AArch64 instruction words.
fn w(str name, view List<int> words) : efi.Helper {
    var c = List<u8>();
    for x in words {
        for k in 0..4 { ref c.push(u8((x >> (8 * k)) & 255)); }
    }
    efi.Helper { name: name, code: c }
}

// stubARM64 assembles the AArch64 EFI entry, which calls entry (the
// program's main, taking argc and argv), then the helpers.
fn stubARM64(str entry) : efi.Stub {
    var a = asm.newAsm();
    let List<int> head = [
        0xa9be7bfd, // stp x29, x30, [sp, #-32]!
        0x910003fd, // mov x29, sp
        0xa90107e0, // stp x0, x1, [sp, #16]
        0xd2800000, // mov x0, #0
        0x910043e1, // add x1, sp, #16
        0x94000000, // bl #0
        0xd28002a1, // mov x1, #0x15
        0xf2f00001, // movk x1, #0x8000, lsl #48
        0x7100001f, // cmp w0, #0
        0x9a8103e0, // csel x0, xzr, x1, eq
        0xa8c27bfd, // ldp x29, x30, [sp], #32
        0xd65f03c0, // ret
    ];
    var callAt = 0;
    var i = 0;
    for x in head {
        if i == 5 { callAt = a.buf.len(); }
        for k in 0..4 { ref a.byte1((x >> (8 * k)) & 255); }
        i += 1;
    }
    var names = List<str>();
    var labels = List<int>();
    for hp in helpers() {
        ref a.align(16);
        let l = ref a.newLabel();
        ref a.bind(l);
        ref names.push(hp.name);
        ref labels.push(l);
        for b in hp.code { ref a.byte1(int(b)); }
    }
    ref a.align(16);
    ref a.finish();
    // bl entry, resolved by the linker
    ref a.relocs.push(x86.Reloc { off: callAt, kind: arm64.REL_CALL26, sym: entry, addend: 0 });
    var offs = List<int>();
    for l in labels { ref offs.push(a.labelOffset(l)); }
    efi.Stub { a: a, names: names, offs: offs }
}

// helpers are the AArch64 bodies of the routines std/uefi/cpu.bi and
// std/uefi/arm64.bi declare, by symbol.
fn helpers() : List<efi.Helper> {
    var hs = List<efi.Helper>();
    // setjmp(buf x0): x19..x28, fp, lr, sp, d8..d15; returns 0
    // under the runtime's names and the ones std.crt calls (libc's, elsewhere)
    for name in ["__bi_setjmp", "_setjmp"] {
        ref hs.push(w(name, [
            0xa9005013, // stp x19, x20, [x0, #0]
            0xa9015815, // stp x21, x22, [x0, #16]
            0xa9026017, // stp x23, x24, [x0, #32]
            0xa9036819, // stp x25, x26, [x0, #48]
            0xa904701b, // stp x27, x28, [x0, #64]
            0xa905781d, // stp x29, x30, [x0, #80]
            0x910003e9, // mov x9, sp
            0xf9003009, // str x9, [x0, #96]
            0x6d072408, // stp d8, d9, [x0, #112]
            0x6d082c0a, // stp d10, d11, [x0, #128]
            0x6d09340c, // stp d12, d13, [x0, #144]
            0x6d0a3c0e, // stp d14, d15, [x0, #160]
            0xd2800000, // mov x0, #0
            0xd65f03c0, // ret
        ]));
    }
    // longjmp(buf x0, val x1): back to setjmp, which returns val (1 for 0)
    for name in ["__bi_longjmp", "_longjmp"] {
        ref hs.push(w(name, [
            0xa9405013, // ldp x19, x20, [x0, #0]
            0xa9415815, // ldp x21, x22, [x0, #16]
            0xa9426017, // ldp x23, x24, [x0, #32]
            0xa9436819, // ldp x25, x26, [x0, #48]
            0xa944701b, // ldp x27, x28, [x0, #64]
            0xa945781d, // ldp x29, x30, [x0, #80]
            0xf9403009, // ldr x9, [x0, #96]
            0x9100013f, // mov sp, x9
            0x6d472408, // ldp d8, d9, [x0, #112]
            0x6d482c0a, // ldp d10, d11, [x0, #128]
            0x6d49340c, // ldp d12, d13, [x0, #144]
            0x6d4a3c0e, // ldp d14, d15, [x0, #160]
            0xf100003f, // cmp x1, #0
            0x9a9f1420, // csinc x0, x1, xzr, ne
            0xd65f03c0, // ret
        ]));
    }
    // no port I/O on AArch64: reads give 0
    ref hs.push(w("__bi_cpu_inb", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_inw", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_inl", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    // and writes go nowhere
    ref hs.push(w("__bi_cpu_outb", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_outw", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_outl", [0xd65f03c0]));    // ret
    // x86 registers: 0, and writes ignored
    ref hs.push(w("__bi_cpu_rdmsr", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_wrmsr", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_rdcr0", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_rdcr2", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_rdcr3", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_rdcr4", [0xd2800000, 0xd65f03c0]));    // mov x0, #0; ret
    ref hs.push(w("__bi_cpu_wrcr0", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_wrcr3", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_wrcr4", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_lgdt", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_lidt", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_ltr", [0xd65f03c0]));    // ret
    ref hs.push(w("__bi_cpu_reload_segments", [0xd65f03c0]));    // ret
    // memcpy and memset for the runtime: 64 bytes a step through eight
    // general registers (no SIMD registers, so a kernel built with bic
    // can use them without saving a program's), then 16, then bytes. On
    // a Cortex-A72 a cached 4 KiB copy takes 296 ns (444 at
    // 16 bytes a step), as fast as glibc's; a fill 292 (440).
    // Each 64-byte step loads before it stores, so memmove may use the
    // copy whenever dst <= src. copyBytes(dst, src, n) -> dst
    ref hs.push(w("__bi_mem_copy", [
        0xaa0003e3, // mov x3, x0
        0xf101005f, // cmp x2, #64
        0x540001c3, // b.lo 16f
        0xa9401424, // 1: ldp x4, x5, [x1]
        0xa9411c26, // ldp x6, x7, [x1, #16]
        0xa9422428, // ldp x8, x9, [x1, #32]
        0xa9432c2a, // ldp x10, x11, [x1, #48]
        0x91010021, // add x1, x1, #64
        0xd1010042, // sub x2, x2, #64
        0xa9001464, // stp x4, x5, [x3]
        0xa9011c66, // stp x6, x7, [x3, #16]
        0xa9022468, // stp x8, x9, [x3, #32]
        0xa9032c6a, // stp x10, x11, [x3, #48]
        0x91010063, // add x3, x3, #64
        0xf101005f, // cmp x2, #64
        0x54fffe82, // b.hs 1b
        0xf100405f, // 16: cmp x2, #16
        0x540000c3, // b.lo 2f
        0xa8c11424, // 3: ldp x4, x5, [x1], #16
        0xa8811464, // stp x4, x5, [x3], #16
        0xd1004042, // sub x2, x2, #16
        0xf100405f, // cmp x2, #16
        0x54ffff82, // b.hs 3b
        0xb40000a2, // 2: cbz x2, 9f
        0x38401424, // 4: ldrb w4, [x1], #1
        0x38001464, // strb w4, [x3], #1
        0xf1000442, // subs x2, x2, #1
        0x54ffffa1, // b.ne 4b
        0xd65f03c0, // 9: ret
    ]));
    // fillBytes(dst, byte, n) -> dst
    ref hs.push(w("__bi_mem_fill", [
        0xaa0003e3, // mov x3, x0
        0x92401c21, // and x1, x1, #0xff
        0xb200c3e4, // mov x4, #0x0101010101010101
        0x9b017c84, // mul x4, x4, x1
        0xf101005f, // cmp x2, #64
        0x54000123, // b.lo 16f
        0xa9001064, // 1: stp x4, x4, [x3]
        0xa9011064, // stp x4, x4, [x3, #16]
        0xa9021064, // stp x4, x4, [x3, #32]
        0xa9031064, // stp x4, x4, [x3, #48]
        0x91010063, // add x3, x3, #64
        0xd1010042, // sub x2, x2, #64
        0xf101005f, // cmp x2, #64
        0x54ffff22, // b.hs 1b
        0xf100405f, // 16: cmp x2, #16
        0x540000a3, // b.lo 2f
        0xa8811064, // 3: stp x4, x4, [x3], #16
        0xd1004042, // sub x2, x2, #16
        0xf100405f, // cmp x2, #16
        0x54ffffa2, // b.hs 3b
        0xb4000082, // 2: cbz x2, 9f
        0x38001464, // 4: strb w4, [x3], #1
        0xf1000442, // subs x2, x2, #1
        0x54ffffc1, // b.ne 4b
        0xd65f03c0, // 9: ret
    ]));
    // mask IRQ and FIQ
    ref hs.push(w("__bi_cpu_cli", [0xd50343df, 0xd65f03c0]));    // msr daifset, #3; ret
    // unmask them
    ref hs.push(w("__bi_cpu_sti", [0xd50343ff, 0xd65f03c0]));    // msr daifclr, #3; ret
    // wait for an interrupt
    ref hs.push(w("__bi_cpu_hlt", [0xd503207f, 0xd65f03c0]));    // wfi; ret
    ref hs.push(w("__bi_cpu_sti_hlt", [0xd50343ff, 0xd503207f, 0xd65f03c0]));    // msr daifclr, #3; wfi; ret
    ref hs.push(w("__bi_cpu_pause", [0xd503203f, 0xd65f03c0]));    // yield; ret
    // DAIF
    ref hs.push(w("__bi_cpu_rflags", [0xd53b4220, 0xd65f03c0]));    // mrs x0, daif; ret
    // invalidate the TLB entry for the address in x0
    ref hs.push(w("__bi_cpu_invlpg", [
        0xd34cfc00, // lsr x0, x0, #12
        0xd5033a9f, // dsb ishst
        0xd5088360, // tlbi vaae1is, x0
        0xd5033b9f, // dsb ish
        0xd5033fdf, // isb
        0xd65f03c0, // ret
    ]));
    ref hs.push(w("__bi_cpu_mfence", [0xd5033fbf, 0xd65f03c0]));    // dmb sy; ret
    // no cpuid: zeros into out (x2)
    ref hs.push(w("__bi_cpu_cpuid", [
        0xb900005f, // str wzr, [x2]
        0xb900045f, // str wzr, [x2, #4]
        0xb900085f, // str wzr, [x2, #8]
        0xb9000c5f, // str wzr, [x2, #12]
        0xd65f03c0, // ret
    ]));
    // the generic timer's virtual count
    ref hs.push(w("__bi_cpu_rdtsc", [0xd5033fdf, 0xd53be040, 0xd65f03c0]));    // isb; mrs x0, cntvct_el0; ret
    // tpLoad(off): the word at the thread pointer (TPIDR_EL0) plus off
    ref hs.push(w("__bi_cpu_tp_load", [0xd53bd041, 0xf8606820, 0xd65f03c0]));    // mrs x1, tpidr_el0; ldr x0, [x1, x0]; ret
    // q0..q31 (512 bytes) at x0
    ref hs.push(w("__bi_cpu_fxsave", [
        0xad000400, // stp q0, q1, [x0, #0]
        0xad010c02, // stp q2, q3, [x0, #32]
        0xad021404, // stp q4, q5, [x0, #64]
        0xad031c06, // stp q6, q7, [x0, #96]
        0xad042408, // stp q8, q9, [x0, #128]
        0xad052c0a, // stp q10, q11, [x0, #160]
        0xad06340c, // stp q12, q13, [x0, #192]
        0xad073c0e, // stp q14, q15, [x0, #224]
        0xad084410, // stp q16, q17, [x0, #256]
        0xad094c12, // stp q18, q19, [x0, #288]
        0xad0a5414, // stp q20, q21, [x0, #320]
        0xad0b5c16, // stp q22, q23, [x0, #352]
        0xad0c6418, // stp q24, q25, [x0, #384]
        0xad0d6c1a, // stp q26, q27, [x0, #416]
        0xad0e741c, // stp q28, q29, [x0, #448]
        0xad0f7c1e, // stp q30, q31, [x0, #480]
        0xd65f03c0, // ret
    ]));
    ref hs.push(w("__bi_cpu_fxrstor", [
        0xad400400, // ldp q0, q1, [x0, #0]
        0xad410c02, // ldp q2, q3, [x0, #32]
        0xad421404, // ldp q4, q5, [x0, #64]
        0xad431c06, // ldp q6, q7, [x0, #96]
        0xad442408, // ldp q8, q9, [x0, #128]
        0xad452c0a, // ldp q10, q11, [x0, #160]
        0xad46340c, // ldp q12, q13, [x0, #192]
        0xad473c0e, // ldp q14, q15, [x0, #224]
        0xad484410, // ldp q16, q17, [x0, #256]
        0xad494c12, // ldp q18, q19, [x0, #288]
        0xad4a5414, // ldp q20, q21, [x0, #320]
        0xad4b5c16, // ldp q22, q23, [x0, #352]
        0xad4c6418, // ldp q24, q25, [x0, #384]
        0xad4d6c1a, // ldp q26, q27, [x0, #416]
        0xad4e741c, // ldp q28, q29, [x0, #448]
        0xad4f7c1e, // ldp q30, q31, [x0, #480]
        0xd65f03c0, // ret
    ]));
    // regs (x0): [0] to x8, [1..8] to x0..x7, [9] and [10] to x9 and x10; svc #0; all stored back
    ref hs.push(w("__bi_cpu_syscall", [
        0xa9bf7bf3, // stp x19, x30, [sp, #-16]!
        0xaa0003f3, // mov x19, x0
        0xf9400268, // ldr x8, [x19, #0]
        0xa9408660, // ldp x0, x1, [x19, #8]
        0xa9418e62, // ldp x2, x3, [x19, #24]
        0xa9429664, // ldp x4, x5, [x19, #40]
        0xa9439e66, // ldp x6, x7, [x19, #56]
        0xa944aa69, // ldp x9, x10, [x19, #72]
        0xd4000001, // svc #0
        0xf9000268, // str x8, [x19, #0]
        0xa9008660, // stp x0, x1, [x19, #8]
        0xa9018e62, // stp x2, x3, [x19, #24]
        0xa9029664, // stp x4, x5, [x19, #40]
        0xa9039e66, // stp x6, x7, [x19, #56]
        0xa904aa69, // stp x9, x10, [x19, #72]
        0xa8c17bf3, // ldp x19, x30, [sp], #16
        0xd65f03c0, // ret
    ]));
    // fn(arg) on a new stack; fn must not return
    ref hs.push(w("__bi_cpu_call_on_stack", [
        0x927cec42, // and x2, x2, #0xfffffffffffffff0
        0x9100005f, // mov sp, x2
        0xd280001d, // mov x29, #0
        0xd280001e, // mov x30, #0
        0xaa0003e3, // mov x3, x0
        0xaa0103e0, // mov x0, x1
        0xd63f0060, // blr x3
        0xd4200020, // brk #1
    ]));
    // CurrentEL (the level in bits 3:2)
    ref hs.push(w("__bi_a64_current_el", [0xd5384240, 0xd65f03c0]));    // mrs x0, currentel; ret
    ref hs.push(w("__bi_a64_read_sctlr", [0xd5381000, 0xd65f03c0]));    // mrs x0, sctlr_el1; ret
    ref hs.push(w("__bi_a64_write_sctlr", [0xd5181000, 0xd5033fdf, 0xd65f03c0]));    // msr sctlr_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_ttbr0", [0xd5382000, 0xd65f03c0]));    // mrs x0, ttbr0_el1; ret
    ref hs.push(w("__bi_a64_write_ttbr0", [0xd5182000, 0xd5033fdf, 0xd65f03c0]));    // msr ttbr0_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_ttbr1", [0xd5382020, 0xd65f03c0]));    // mrs x0, ttbr1_el1; ret
    ref hs.push(w("__bi_a64_write_ttbr1", [0xd5182020, 0xd5033fdf, 0xd65f03c0]));    // msr ttbr1_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_tcr", [0xd5382040, 0xd65f03c0]));    // mrs x0, tcr_el1; ret
    ref hs.push(w("__bi_a64_write_tcr", [0xd5182040, 0xd5033fdf, 0xd65f03c0]));    // msr tcr_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_mair", [0xd538a200, 0xd65f03c0]));    // mrs x0, mair_el1; ret
    ref hs.push(w("__bi_a64_write_mair", [0xd518a200, 0xd5033fdf, 0xd65f03c0]));    // msr mair_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_vbar", [0xd538c000, 0xd65f03c0]));    // mrs x0, vbar_el1; ret
    ref hs.push(w("__bi_a64_write_vbar", [0xd518c000, 0xd5033fdf, 0xd65f03c0]));    // msr vbar_el1, x0; isb; ret
    ref hs.push(w("__bi_a64_read_esr", [0xd5385200, 0xd65f03c0]));    // mrs x0, esr_el1; ret
    ref hs.push(w("__bi_a64_read_far", [0xd5386000, 0xd65f03c0]));    // mrs x0, far_el1; ret
    ref hs.push(w("__bi_a64_read_elr", [0xd5384020, 0xd65f03c0]));    // mrs x0, elr_el1; ret
    ref hs.push(w("__bi_a64_write_elr", [0xd5184020, 0xd65f03c0]));    // msr elr_el1, x0; ret
    ref hs.push(w("__bi_a64_read_spsr", [0xd5384000, 0xd65f03c0]));    // mrs x0, spsr_el1; ret
    ref hs.push(w("__bi_a64_write_spsr", [0xd5184000, 0xd65f03c0]));    // msr spsr_el1, x0; ret
    ref hs.push(w("__bi_a64_read_cntfrq", [0xd53be000, 0xd65f03c0]));    // mrs x0, cntfrq_el0; ret
    ref hs.push(w("__bi_a64_read_cntpct", [0xd5033fdf, 0xd53be020, 0xd65f03c0]));    // isb; mrs x0, cntpct_el0; ret
    ref hs.push(w("__bi_a64_write_cntp_tval", [0xd51be200, 0xd65f03c0]));    // msr cntp_tval_el0, x0; ret
    ref hs.push(w("__bi_a64_write_cntp_ctl", [0xd51be220, 0xd5033fdf, 0xd65f03c0]));    // msr cntp_ctl_el0, x0; isb; ret
    ref hs.push(w("__bi_a64_write_cntv_tval", [0xd51be300, 0xd65f03c0]));    // msr cntv_tval_el0, x0; ret
    ref hs.push(w("__bi_a64_write_cntv_ctl", [0xd51be320, 0xd5033fdf, 0xd65f03c0]));    // msr cntv_ctl_el0, x0; isb; ret
    ref hs.push(w("__bi_a64_read_mpidr", [0xd53800a0, 0xd65f03c0]));    // mrs x0, mpidr_el1; ret
    ref hs.push(w("__bi_a64_read_tpidr", [0xd538d080, 0xd65f03c0]));    // mrs x0, tpidr_el1; ret
    ref hs.push(w("__bi_a64_write_tpidr", [0xd518d080, 0xd65f03c0]));    // msr tpidr_el1, x0; ret
    ref hs.push(w("__bi_a64_read_midr", [0xd5380000, 0xd65f03c0]));    // mrs x0, midr_el1; ret
    ref hs.push(w("__bi_a64_read_isar0", [0xd5380600, 0xd65f03c0]));    // mrs x0, id_aa64isar0_el1; ret
    ref hs.push(w("__bi_a64_read_isar1", [0xd5380620, 0xd65f03c0]));    // mrs x0, id_aa64isar1_el1; ret
    ref hs.push(w("__bi_a64_read_pfr0", [0xd5380400, 0xd65f03c0]));    // mrs x0, id_aa64pfr0_el1; ret
    // every EL1 TLB entry, inner shareable
    ref hs.push(w("__bi_a64_tlbi_all", [
        0xd5033a9f, // dsb ishst
        0xd508831f, // tlbi vmalle1is
        0xd5033b9f, // dsb ish
        0xd5033fdf, // isb
        0xd65f03c0, // ret
    ]));
    // the instruction cache
    ref hs.push(w("__bi_a64_ic_iallu", [
        0xd508751f, // ic iallu
        0xd503379f, // dsb nsh
        0xd5033fdf, // isb
        0xd65f03c0, // ret
    ]));
    // clean and invalidate the data cache line at x0
    ref hs.push(w("__bi_a64_dc_civac", [0xd50b7e20, 0xd65f03c0]));    // dc civac, x0; ret
    // clean it
    ref hs.push(w("__bi_a64_dc_cvac", [0xd50b7a20, 0xd65f03c0]));    // dc cvac, x0; ret
    // invalidate it
    ref hs.push(w("__bi_a64_dc_ivac", [0xd5087620, 0xd65f03c0]));    // dc ivac, x0; ret
    ref hs.push(w("__bi_a64_dsb", [0xd5033f9f, 0xd65f03c0]));    // dsb sy; ret
    ref hs.push(w("__bi_a64_isb", [0xd5033fdf, 0xd65f03c0]));    // isb; ret
    // enter (pc x0, sp x1, spsr x2) by eret: SP_EL0, ELR and SPSR set first
    ref hs.push(w("__bi_a64_eret_to", [
        0xd5184101, // msr sp_el0, x1
        0xd5184020, // msr elr_el1, x0
        0xd5184002, // msr spsr_el1, x2
        0xd5033fdf, // isb
        0xd69f03e0, // eret
    ]));
    // (x0..x3) smc #0: PSCI and other secure firmware calls
    ref hs.push(w("__bi_a64_smc", [0xd4000003, 0xd65f03c0]));    // smc #0; ret
    // (x0..x3) hvc #0: PSCI under a hypervisor
    ref hs.push(w("__bi_a64_hvc", [0xd4000002, 0xd65f03c0]));    // hvc #0; ret
    // device memory: one access of the width, which the compiler can't
    // drop, merge or move (std.uefi's mmioRead and mmioWrite)
    ref hs.push(w("__bi_a64_mmio_read8", [0x39400000, 0xd65f03c0]));     // ldrb w0, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_read16", [0x79400000, 0xd65f03c0]));    // ldrh w0, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_read32", [0xb9400000, 0xd65f03c0]));    // ldr w0, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_read64", [0xf9400000, 0xd65f03c0]));    // ldr x0, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_write8", [0x39000001, 0xd65f03c0]));    // strb w1, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_write16", [0x79000001, 0xd65f03c0]));   // strh w1, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_write32", [0xb9000001, 0xd65f03c0]));   // str w1, [x0]; ret
    ref hs.push(w("__bi_a64_mmio_write64", [0xf9000001, 0xd65f03c0]));   // str x1, [x0]; ret
    hs
}
