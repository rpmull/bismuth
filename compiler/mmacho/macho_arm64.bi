// macho_arm64: the Apple Silicon parts of the Mach-O writer. macho.link
// keeps an arm64 program's code relocations as x86.Reloc values holding
// arm64 relocation kinds, as elf.link does (see melf/elf_arm64.bi).

import mx86.x86;
import marm64.arm64;
import marm64.insts;
import melf.elf;
import melf.elf_arm64;

// CPU_TYPE_ARM64 (CPU_TYPE_ARM | CPU_ARCH_ABI64) and CPU_SUBTYPE_ARM64_ALL
const CPU_ARM64 = 16777228;
const CPU_SUB_ARM64_ALL = 0;
// Apple Silicon kernels use 16 KB pages: every segment starts on one
const ARM64_PAGE_SIZE = 16384;
// LC_BUILD_VERSION's minimum OS: macOS 11.0, the first on Apple Silicon
const ARM64_MIN_OS = 720896;

// FIBER_ENTER is a function the linker provides to std's scheduler on
// Apple Silicon, where getcontext and makecontext are not implemented:
// bic_fiber_enter(fn, sp) switches to the stack whose top is sp and calls
// fn there, which never returns (sched_darwin_arm64.bi).
const FIBER_ENTER = "bic_fiber_enter";

// isBuiltin reports whether sym is a function this linker defines when the
// program imports it.
fn isBuiltin(view str sym) : bool { sym == FIBER_ENTER }

// builtinCode is the machine code of a builtin function.
fn builtinCode(view str sym) : List<int> {
    var w = List<int>();
    if sym == FIBER_ENTER {
        ref w.push(insts.movSP(arm64.SP, arm64.X1));     // mov sp, x1
        ref w.push(insts.movReg(8, arm64.FP, arm64.ZR)); // the outermost frame
        ref w.push(insts.movReg(8, arm64.LR, arm64.ZR));
        ref w.push(insts.blr(arm64.X0));
        ref w.push(insts.brk(1));                        // fn returned
    }
    w
}

// addBuiltins appends the builtin functions the program imports to its
// code, so the GOT slots that reach them are rebased instead of bound.
fn addBuiltins(ref elf.Program p) {
    var want = List<str>();
    for r in p.textRelocs {
        if isBuiltin(r.sym) && arm64.isGOT(r.kind) {
            var have = false;
            for s in want { if s == r.sym { have = true; } }
            for s in p.symName { if s == r.sym { have = true; } }
            if !have { ref want.push(r.sym); }
        }
    }
    for s in want {
        while p.text.len() % 16 != 0 { ref p.text.push(u8(0)); }
        let off = p.text.len();
        for x in builtinCode(s) {
            var i = 0;
            while i < 4 {
                ref p.text.push(u8((x >> (8 * i)) & 255));
                i += 1;
            }
        }
        ref p.addSymbol(s, elf.TEXT, off, p.text.len() - off, true, false);
    }
}

// dyldName is the name libSystem exports an imported function under on
// arm64. The std sources name the 64-bit-inode calls as the SDK headers do
// on x86-64 (stat$INODE64); on arm64, where inodes were always 64 bits,
// the same calls have no suffix.
fn dyldName(bool a64, view str sym) : str {
    let suf = "$INODE64";
    if a64 && sym.endsWith(suf) { return sym.sub(0, sym.len() - suf.len()); }
    "{sym}"
}

// isGOT reports whether a code relocation refers to its symbol's GOT slot.
fn isGOT(bool a64, view x86.Reloc r) : bool { elf_arm64.isGOT(a64, r) }

// patch applies one code relocation: P is the instruction's address and S
// the symbol's (or its GOT slot's). Errors panic.
fn patch(bool a64, ref List<u8> text, view x86.Reloc r, int P, int S) {
    if a64 {
        let e = elf_arm64.apply(ref text, r, P, S);
        if e != "" { panic("macho: {e.sub(5, e.len())}"); }
        return;
    }
    let v = S + r.addend - P;
    if v < -2147483648 || v >= 2147483648 { panic("macho: relocation to {r.sym} out of range"); }
    var i = 0;
    while i < 4 {
        text[r.off + i] = u8((v >> (8 * i)) & 255);
        i += 1;
    }
}
