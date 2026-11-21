// elf_arm64: the AArch64 parts of the ELF linker (a port of the arm64
// pieces of compiler/elf/elf.go): the machine constants, the _start stub
// and code relocations. elf.link keeps an AArch64 program's code
// relocations as x86.Reloc values holding arm64 relocation kinds.

import mx86.x86;
import marm64.arm64;
import marm64.insts;
import marm64.asm;

const R_AARCH64_ABS64 = 257;
const R_AARCH64_GLOB_DAT = 1025;
const R_AARCH64_RELATIVE = 1027;
const EHDR_MACHINE_A64 = 183;
const ARM64_INTERP = "/lib/ld-linux-aarch64.so.1";
// max-page-size: 4, 16 and 64 KB kernels
const ARM64_PAGE_SIZE = 65536;

// startStubARM64 assembles _start for AArch64: the kernel leaves argc at
// [sp] and the dynamic loader passes rtld_fini in x0. It calls
// __libc_start_main(main, argc, argv, 0, 0, rtld_fini, stack_end).
fn startStubARM64(str entry) : asm.Asm {
    var a = asm.newAsm();
    ref a.emit(insts.movReg(8, arm64.FP, arm64.ZR)); // outermost frame
    ref a.emit(insts.movReg(8, arm64.LR, arm64.ZR));
    ref a.emit(insts.movReg(8, arm64.X5, arm64.X0)); // rtld_fini
    ref a.emit(insts.ldStImm(insts.LDRX, insts.num(arm64.X1), arm64.SP, 0)); // argc
    ref a.emit(insts.addImm(insts.ADD, 8, arm64.X2, arm64.SP, 8)); // argv
    ref a.emit(insts.movSP(arm64.X6, arm64.SP)); // stack_end
    ref a.emit(insts.movReg(8, arm64.X3, arm64.ZR)); // init
    ref a.emit(insts.movReg(8, arm64.X4, arm64.ZR)); // fini
    ref a.addrOf(arm64.X0, entry, 0);
    ref a.loadGOT(arm64.IP0, "__libc_start_main");
    ref a.emit(insts.blr(arm64.IP0));
    ref a.emit(insts.brk(1));
    ref a.align(16);
    ref a.finish();
    a
}

// toX86 carries an arm64 relocation in elf.link's code relocation list.
fn toX86(view arm64.Reloc r) : x86.Reloc { x86.Reloc { off: r.off, kind: r.kind, sym: r.sym, addend: r.addend } }

// isGOT reports whether a code relocation of the program's architecture
// refers to its symbol's GOT slot.
fn isGOT(bool a64, view x86.Reloc r) : bool {
    if a64 { return arm64.isGOT(r.kind); }
    r.kind == x86.REL_GOTPC32
}

// apply patches an AArch64 code relocation (P the instruction's address,
// S the symbol's or its GOT slot's); it returns "" or the error.
fn apply(ref List<u8> text, view x86.Reloc r, int P, int S) : str {
    let e = arm64.apply(ref text, arm64.Reloc { off: r.off, kind: r.kind, sym: r.sym, addend: r.addend }, P, S);
    if e != "" { return "elf: {e}"; }
    ""
}
