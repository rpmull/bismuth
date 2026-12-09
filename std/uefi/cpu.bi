// x86-64 instructions Bismuth has no statements for, for bare-metal code:
// the helpers every UEFI image carries (compiler/mpe/efi.bi). Only on
// --target uefi.
//
// Those that change the machine's state (ports, registers, descriptor
// tables, interrupts) are unsafe extern c fns, called inside unsafe;
// those that only read it have safe wrappers.

@cname("__bi_cpu_inb") unsafe extern c fn inb(u16 port) : u8;
@cname("__bi_cpu_inw") unsafe extern c fn inw(u16 port) : u16;
@cname("__bi_cpu_inl") unsafe extern c fn inl(u16 port) : u32;
@cname("__bi_cpu_outb") unsafe extern c fn outb(u16 port, u8 value);
@cname("__bi_cpu_outw") unsafe extern c fn outw(u16 port, u16 value);
@cname("__bi_cpu_outl") unsafe extern c fn outl(u16 port, u32 value);

// model-specific registers
@cname("__bi_cpu_rdmsr") unsafe extern c fn rdmsr(u32 msr) : u64;
@cname("__bi_cpu_wrmsr") unsafe extern c fn wrmsr(u32 msr, u64 value);

// control registers (CR2 is the faulting address of a page fault)
@cname("__bi_cpu_rdcr0") unsafe extern c fn readCr0() : u64;
@cname("__bi_cpu_rdcr2") unsafe extern c fn readCr2() : u64;
@cname("__bi_cpu_rdcr3") unsafe extern c fn readCr3() : u64;
@cname("__bi_cpu_rdcr4") unsafe extern c fn readCr4() : u64;
@cname("__bi_cpu_wrcr0") unsafe extern c fn writeCr0(u64 value);
@cname("__bi_cpu_wrcr3") unsafe extern c fn writeCr3(u64 value);
@cname("__bi_cpu_wrcr4") unsafe extern c fn writeCr4(u64 value);

// lgdt and lidt take the address of a 10-byte pseudo-descriptor: a u16
// limit, then the u64 base (DescriptorPointer)
@cname("__bi_cpu_lgdt") unsafe extern c fn lgdt(*u8 pseudo);
@cname("__bi_cpu_lidt") unsafe extern c fn lidt(*u8 pseudo);
@cname("__bi_cpu_ltr") unsafe extern c fn ltr(u16 selector);
// reloadSegments loads ds, es and ss with dataSel, then cs with codeSel
// (a far return): after lgdt of a new table
@cname("__bi_cpu_reload_segments") unsafe extern c fn reloadSegments(u16 codeSel, u16 dataSel);

@cname("__bi_cpu_cli") unsafe extern c fn cli();
@cname("__bi_cpu_sti") unsafe extern c fn sti();
@cname("__bi_cpu_hlt") unsafe extern c fn hlt();
// stiHlt enables interrupts and halts, with no interrupt taken between
@cname("__bi_cpu_sti_hlt") unsafe extern c fn stiHlt();
@cname("__bi_cpu_invlpg") unsafe extern c fn invlpg(*u8 addr);

// fxsave and fxrstor save and restore the x87, MMX and SSE state in 512
// bytes aligned to 16
@cname("__bi_cpu_fxsave") unsafe extern c fn fxsave(*u8 area);
@cname("__bi_cpu_fxrstor") unsafe extern c fn fxrstor(*u8 area);

// callOnStack calls f(arg) on the stack whose top is stackTop (aligned
// down to 16 there); f is an export c fn's address and must never return
@cname("__bi_cpu_call_on_stack") unsafe extern c fn callOnStack(*u8 f, *u8 arg, *u8 stackTop) : never;

// syscall runs the syscall instruction for a program in user mode, with
// regs (11 u64s) in and out of rax, rdi, rsi, rdx, r8, r9, r10, r12, r13,
// r14 and r15, in that order; the kernel keeps rbx, rbp and rsp
@cname("__bi_cpu_syscall") unsafe extern c fn syscall(*u64 regs);

@cname("__bi_cpu_pause") extern c fn cpuPause();
@cname("__bi_cpu_rdtsc") extern c fn cpuRdtsc() : u64;
@cname("__bi_cpu_rflags") extern c fn cpuRflags() : u64;
@cname("__bi_cpu_mfence") extern c fn cpuMfence();
@cname("__bi_cpu_cpuid") unsafe extern c fn cpuidRaw(u32 leaf, u32 subleaf, *u32 out);

// pause is the spin-wait hint
fn pause() { cpuPause(); }

// rdtsc is the time stamp counter
fn rdtsc() : u64 { cpuRdtsc() }

// rflags is the flags register (bit 9: interrupts enabled)
fn rflags() : u64 { cpuRflags() }

fn mfence() { cpuMfence(); }

struct Cpuid {
    u32 eax;
    u32 ebx;
    u32 ecx;
    u32 edx;
}

// cpuid runs CPUID with leaf in EAX and subleaf in ECX.
fn cpuid(u32 leaf, u32 subleaf = 0) : Cpuid {
    var [4]u32 r = [0; 4];
    unsafe { cpuidRaw(leaf, subleaf, mem.addr(r[0])); }
    Cpuid { eax: r[0], ebx: r[1], ecx: r[2], edx: r[3] }
}

// DescriptorPointer is lgdt's and lidt's operand.
struct DescriptorPointer packed {
    u16 limit;
    u64 base;
}
