// The entry stub of an EFI application (bic build --target uefi) and the
// machine-code helpers std.uefi declares, which bare-metal code needs and
// Bismuth has no statements for: port I/O, model-specific and control
// registers, descriptor tables, interrupts on and off, cpuid, the time
// stamp counter, FPU state, a stack switch, and std's panic traps' register
// save and jump (setjmp and longjmp).
//
// UEFI calls the image's entry with the Microsoft x64 convention as
// EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *st). The stub
// passes the pair to the program's entry as argv (argc 0), where sysInit
// (std/core/sys_uefi.bi) takes it, and returns EFI_SUCCESS when main
// returns 0, else EFI_ABORTED.
//
// Each helper is a leaf with the Microsoft x64 convention (arguments in
// RCX, RDX, R8, R9; result in RAX). The image defines every one, so a call
// binds to it through a local GOT slot as an export c fn's would: nothing
// is imported.

import mx86.asm;

// EFI_ABORTED: EFI_ERROR | 21
const EFI_ABORTED = -9223372036854775787;

// Helper is one routine: its symbol and machine code.
struct Helper {
    str name;
    List<u8> code;
}

fn h(str name, view List<int> bytes) : Helper {
    var c = List<u8>();
    for b in bytes { ref c.push(u8(b & 255)); }
    Helper { name: name, code: c }
}

// movdqu [rcx + disp], xmmN (store) or xmmN, [rcx + disp] (load), disp32
fn xmmMem(ref List<u8> c, bool store, int n, int disp) {
    ref c.push(u8(243));
    if n >= 8 { ref c.push(u8(68)); }
    ref c.push(u8(15));
    ref c.push(u8(store ? 127 : 111));
    ref c.push(u8(128 | ((n & 7) << 3) | 1));
    for k in 0..4 { ref c.push(u8((disp >> (8 * k)) & 255)); }
}

// JB_XMM: where xmm6..xmm15 start in a jump buffer, after rbx, rbp, rdi,
// rsi, r12..r15, rsp and rip (8 bytes each). The buffer is JB_SIZE bytes.
const JB_XMM = 80;
const JB_SIZE = 240;

fn setjmpCode() : List<u8> {
    var c = List<u8>();
    for b in [
        72, 137, 25,            // mov [rcx], rbx
        72, 137, 105, 8,        // mov [rcx+8], rbp
        72, 137, 121, 16,       // mov [rcx+16], rdi
        72, 137, 113, 24,       // mov [rcx+24], rsi
        76, 137, 97, 32,        // mov [rcx+32], r12
        76, 137, 105, 40,       // mov [rcx+40], r13
        76, 137, 113, 48,       // mov [rcx+48], r14
        76, 137, 121, 56,       // mov [rcx+56], r15
        72, 141, 84, 36, 8,     // lea rdx, [rsp+8]   (the caller's rsp)
        72, 137, 81, 64,        // mov [rcx+64], rdx
        72, 139, 20, 36,        // mov rdx, [rsp]     (the return address)
        72, 137, 81, 72,        // mov [rcx+72], rdx
    ] { ref c.push(u8(b)); }
    for k in 0..10 { xmmMem(ref c, true, 6 + k, JB_XMM + 16 * k); }
    for b in [49, 192, 195] { ref c.push(u8(b)); }   // xor eax, eax; ret
    c
}

fn longjmpCode() : List<u8> {
    var c = List<u8>();
    for b in [
        137, 208,               // mov eax, edx
        133, 192,               // test eax, eax
        117, 5,                 // jnz +5
        184, 1, 0, 0, 0,        // mov eax, 1
        72, 139, 25,            // mov rbx, [rcx]
        72, 139, 105, 8,        // mov rbp, [rcx+8]
        72, 139, 121, 16,       // mov rdi, [rcx+16]
        72, 139, 113, 24,       // mov rsi, [rcx+24]
        76, 139, 97, 32,        // mov r12, [rcx+32]
        76, 139, 105, 40,       // mov r13, [rcx+40]
        76, 139, 113, 48,       // mov r14, [rcx+48]
        76, 139, 121, 56,       // mov r15, [rcx+56]
    ] { ref c.push(u8(b)); }
    for k in 0..10 { xmmMem(ref c, false, 6 + k, JB_XMM + 16 * k); }
    for b in [
        72, 139, 97, 64,        // mov rsp, [rcx+64]
        255, 97, 72,            // jmp [rcx+72]
    ] { ref c.push(u8(b)); }
    c
}

// helpers are the routines std/uefi/cpu.bi declares, by symbol.
fn helpers() : List<Helper> {
    var hs = List<Helper>();
    ref hs.push(Helper { name: "__bi_setjmp", code: setjmpCode() });
    ref hs.push(Helper { name: "__bi_longjmp", code: longjmpCode() });
    // the names std.crt calls (libc's, elsewhere)
    ref hs.push(Helper { name: "_setjmp", code: setjmpCode() });
    ref hs.push(Helper { name: "_longjmp", code: longjmpCode() });
    // port I/O: (u16 port) : value, (u16 port, value)
    ref hs.push(h("__bi_cpu_inb", [137, 202, 236, 15, 182, 192, 195]));          // mov edx, ecx; in al, dx; movzx eax, al
    ref hs.push(h("__bi_cpu_inw", [137, 202, 102, 237, 15, 183, 192, 195]));     // mov edx, ecx; in ax, dx; movzx eax, ax
    ref hs.push(h("__bi_cpu_inl", [137, 202, 237, 195]));                        // mov edx, ecx; in eax, dx
    ref hs.push(h("__bi_cpu_outb", [137, 208, 137, 202, 238, 195]));             // mov eax, edx; mov edx, ecx; out dx, al
    ref hs.push(h("__bi_cpu_outw", [137, 208, 137, 202, 102, 239, 195]));        // ... out dx, ax
    ref hs.push(h("__bi_cpu_outl", [137, 208, 137, 202, 239, 195]));             // ... out dx, eax
    // model-specific registers: rdmsr(u32) : u64, wrmsr(u32, u64)
    ref hs.push(h("__bi_cpu_rdmsr", [15, 50, 72, 193, 226, 32, 72, 9, 208, 195]));      // rdmsr; shl rdx, 32; or rax, rdx
    ref hs.push(h("__bi_cpu_wrmsr", [72, 137, 208, 72, 193, 234, 32, 15, 48, 195]));    // mov rax, rdx; shr rdx, 32; wrmsr
    // control registers
    ref hs.push(h("__bi_cpu_rdcr0", [15, 32, 192, 195]));    // mov rax, cr0
    ref hs.push(h("__bi_cpu_rdcr2", [15, 32, 208, 195]));    // mov rax, cr2
    ref hs.push(h("__bi_cpu_rdcr3", [15, 32, 216, 195]));    // mov rax, cr3
    ref hs.push(h("__bi_cpu_rdcr4", [15, 32, 224, 195]));    // mov rax, cr4
    ref hs.push(h("__bi_cpu_wrcr0", [15, 34, 193, 195]));    // mov cr0, rcx
    ref hs.push(h("__bi_cpu_wrcr3", [15, 34, 217, 195]));    // mov cr3, rcx
    ref hs.push(h("__bi_cpu_wrcr4", [15, 34, 225, 195]));    // mov cr4, rcx
    // descriptor tables: lgdt/lidt [rcx] (a 10-byte limit and base), ltr cx
    ref hs.push(h("__bi_cpu_lgdt", [15, 1, 17, 195]));
    ref hs.push(h("__bi_cpu_lidt", [15, 1, 25, 195]));
    ref hs.push(h("__bi_cpu_ltr", [15, 0, 217, 195]));
    // reloadSegments(cs, ds): ds, es and ss to ds, then a far return to cs
    ref hs.push(h("__bi_cpu_reload_segments", [137, 208, 142, 216, 142, 192, 142, 208, 65, 91, 81, 65, 83, 72, 203]));
    // interrupts and waiting
    ref hs.push(h("__bi_cpu_cli", [250, 195]));
    ref hs.push(h("__bi_cpu_sti", [251, 195]));
    ref hs.push(h("__bi_cpu_hlt", [244, 195]));
    ref hs.push(h("__bi_cpu_sti_hlt", [251, 244, 195]));     // sti; hlt: no interrupt slips in between
    ref hs.push(h("__bi_cpu_pause", [243, 144, 195]));
    ref hs.push(h("__bi_cpu_rflags", [156, 88, 195]));       // pushfq; pop rax
    ref hs.push(h("__bi_cpu_invlpg", [15, 1, 57, 195]));     // invlpg [rcx]
    ref hs.push(h("__bi_cpu_mfence", [15, 174, 240, 195]));
    // cpuid(leaf, subleaf, *[4]u32 out): eax, ebx, ecx, edx
    ref hs.push(h("__bi_cpu_cpuid", [83, 137, 200, 137, 209, 15, 162, 65, 137, 0, 65, 137, 88, 4, 65, 137, 72, 8, 65, 137, 80, 12, 91, 195]));
    ref hs.push(h("__bi_cpu_rdtsc", [15, 49, 72, 193, 226, 32, 72, 9, 208, 195]));     // rdtsc; shl rdx, 32; or rax, rdx
    // tpLoad(off): the word at the thread pointer (FS's base) plus off, as
    // OSMX keeps it per thread (std's sys_osmx.bi reads its thread block so)
    ref hs.push(h("__bi_cpu_tp_load", [100, 72, 139, 1, 195]));      // mov rax, fs:[rcx]
    // memcpy and memset for the runtime: rep movsb and rep stosb, which
    // the processor runs at its widest
    // copyBytes(dst, src, n) -> dst
    ref hs.push(h("__bi_mem_copy", [72, 137, 200, 87, 86, 72, 137, 207, 72, 137, 214, 76, 137, 193, 243, 164, 94, 95, 195]));
    // fillBytes(dst, byte, n) -> dst
    ref hs.push(h("__bi_mem_fill", [73, 137, 201, 87, 72, 137, 207, 137, 208, 76, 137, 193, 243, 170, 76, 137, 200, 95, 195]));
    // FPU and SSE state, 512 bytes aligned to 16: fxsave64/fxrstor64 [rcx]
    ref hs.push(h("__bi_cpu_fxsave", [72, 15, 174, 1, 195]));
    ref hs.push(h("__bi_cpu_fxrstor", [72, 15, 174, 9, 195]));
    // callOnStack(fn, arg, stackTop): calls fn(arg) on a new stack; fn
    // must not return
    // syscall(*[11]u64 regs): loads rax, rdi, rsi, rdx, r8, r9, r10, r12,
    // r13, r14 and r15 from regs, runs syscall, and stores them back; the
    // kernel must keep rbx, rbp and rsp (rcx and r11 are syscall's)
    ref hs.push(h("__bi_cpu_syscall", [
        83, 87, 86, 65, 84, 65, 85, 65, 86, 65, 87,     // push rbx, rdi, rsi, r12, r13, r14, r15
        72, 137, 203,                                   // mov rbx, rcx
        72, 139, 3, 72, 139, 123, 8, 72, 139, 115, 16, 72, 139, 83, 24,     // mov rax/rdi/rsi/rdx, [rbx+...]
        76, 139, 67, 32, 76, 139, 75, 40, 76, 139, 83, 48,                  // mov r8/r9/r10, [rbx+...]
        76, 139, 99, 56, 76, 139, 107, 64, 76, 139, 115, 72, 76, 139, 123, 80,  // mov r12..r15, [rbx+...]
        15, 5,                                          // syscall
        72, 137, 3, 72, 137, 123, 8, 72, 137, 115, 16, 72, 137, 83, 24,     // mov [rbx+...], rax/rdi/rsi/rdx
        76, 137, 67, 32, 76, 137, 75, 40, 76, 137, 83, 48,
        76, 137, 99, 56, 76, 137, 107, 64, 76, 137, 115, 72, 76, 137, 123, 80,
        65, 95, 65, 94, 65, 93, 65, 92, 94, 95, 91,     // pop r15, r14, r13, r12, rsi, rdi, rbx
        195,
    ]));
    ref hs.push(h("__bi_cpu_call_on_stack", [72, 137, 200, 76, 137, 196, 72, 137, 209, 72, 131, 228, 240, 72, 131, 236, 40, 255, 208, 15, 11]));
    hs
}

// Stub is the assembled entry and helpers, and each helper's offset in it.
struct Stub {
    asm.Asm a;
    List<str> names;
    List<int> offs;
}

// stub assembles the EFI entry, which calls entry (the program's main,
// taking argc and argv), then the helpers.
fn stub(str entry) : Stub {
    var a = asm.newAsm();
    for b in [
        72, 131, 236, 56,       // sub rsp, 56
        72, 137, 76, 36, 32,    // mov [rsp+32], rcx   (the image handle)
        72, 137, 84, 36, 40,    // mov [rsp+40], rdx   (the system table)
        49, 201,                // xor ecx, ecx        (argc 0)
        72, 141, 84, 36, 32,    // lea rdx, [rsp+32]   (argv: the pair)
    ] { ref a.byte1(b); }
    ref a.callSym(entry);
    for b in [
        49, 201,                // xor ecx, ecx
        133, 192,               // test eax, eax
        116, 10,                // jz +10
        72, 185,                // mov rcx, EFI_ABORTED
    ] { ref a.byte1(b); }
    for k in 0..8 { ref a.byte1((EFI_ABORTED >> (8 * k)) & 255); }
    for b in [
        72, 137, 200,           // mov rax, rcx
        72, 131, 196, 56,       // add rsp, 56
        195,                    // ret
    ] { ref a.byte1(b); }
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
    var offs = List<int>();
    for l in labels { ref offs.push(a.labelOffset(l)); }
    Stub { a: a, names: names, offs: offs }
}
