// be_apple: the Apple Silicon output of the arm64 backend: the Mach-O
// image (CPU type, 16 KB segments, imports under arm64 libSystem's names,
// the fiber stub the linker adds) and Apple's C argument layout (variadic
// arguments on the stack, packed stack arguments). Nothing here runs the
// program: that needs a Mac (ci's and release's macOS jobs).

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.verify;
import mbe.arm64_emit;
import mbe.arm64_call as ac;
import mbe.arm64_mir as am;
import marm64.arm64;
import marm64.insts;
import mmacho.macho;
import mmacho.macho_arm64 as ma;

fn le32(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24) }
fn le64(view List<u8> b, int o) : int { le32(b, o) | (le32(b, o + 4) << 32) }

// indexOf finds the bytes of s in b (-1 for none).
fn indexOf(view List<u8> b, view List<u8> s) : int {
    var i = 0;
    while i + s.len() <= b.len() {
        var k = 0;
        while k < s.len() && b[i + k] == s[k] { k += 1; }
        if k == s.len() { return i; }
        i += 1;
    }
    -1
}

fn cstrBytes(view str s) : List<u8> {
    var out = s.bytes();
    ref out.push(u8(0));
    out
}

// appleProgram is main calling printf (variadic), stat$INODE64 and
// bic_fiber_enter. It is only compiled.
fn appleProgram() : ir.Module {
    var m = h.newMod();
    ref m.importFn("stat$INODE64", h.csig([ir.PTR, ir.PTR], ir.I32), "");
    ref m.importFn(ma.FIBER_ENTER, h.csig([ir.PTR, ir.PTR], ir.VOID), "");
    let b = ref m.cmain();
    let one = ref m.ci(b, ir.I32, 1);
    let f64 x = 2.5;
    let two = ref m.cf(b, ir.F64, x);
    ref m.callPrintf(b, "%d %g\n", [one, two]);
    let s = ref m.str("/");
    let p = ref m.gaddr(b, s);
    ref m.call(b, "stat$INODE64", h.csig([ir.PTR, ir.PTR], ir.I32), [p, p]);
    ref m.call(b, ma.FIBER_ENTER, h.csig([ir.PTR, ir.PTR], ir.VOID), [p, p]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    m.m
}

fn TestARM64MachO(ref t.T tt) {
    var m = appleProgram();
    let verr = verify.verifyModule(m);
    if verr != "" {
        ref tt.errorf("invalid IR: {verr}");
        return;
    }
    var o = h.opts();
    o.arch = "arm64";
    o.os = "darwin";
    o.name = "apple";
    var err = "";
    let img = arm64_emit.compileARM64(ref m, o, ref err);
    if err != "" {
        ref tt.errorf("compile: {err}");
        return;
    }
    if img.len() < 32 || le32(img, 0) != macho.MH_MAGIC64 {
        ref tt.errorf("not a 64-bit Mach-O image");
        return;
    }
    if le32(img, 4) != ma.CPU_ARM64 || le32(img, 8) != ma.CPU_SUB_ARM64_ALL { ref tt.errorf("cpu {le32(img, 4)}/{le32(img, 8)}, want arm64"); }
    // every segment on a 16 KB page, and macOS 11 as the minimum
    let ncmds = le32(img, 16);
    var off = 32;
    var i = 0;
    var minOS = -1;
    var segs = 0;
    while i < ncmds {
        let cmd = le32(img, off);
        if cmd == macho.LC_SEGMENT64 {
            segs += 1;
            let vmaddr = le64(img, off + 24);
            let fileoff = le64(img, off + 40);
            if vmaddr % ma.ARM64_PAGE_SIZE != 0 || fileoff % ma.ARM64_PAGE_SIZE != 0 { ref tt.errorf("segment {segs} at {h.hex(vmaddr)}, file {h.hex(fileoff)}: not on a 16 KB page"); }
        } else if cmd == macho.LC_BUILD_VER {
            minOS = le32(img, off + 12);
        }
        off += le32(img, off + 4);
        i += 1;
    }
    if minOS != ma.ARM64_MIN_OS { ref tt.errorf("minimum OS {h.hex(minOS)}, want {h.hex(ma.ARM64_MIN_OS)}"); }
    // imports under their arm64 names
    if indexOf(img, cstrBytes("_printf")) < 0 { ref tt.errorf("no _printf in the image"); }
    if indexOf(img, cstrBytes("_stat")) < 0 { ref tt.errorf("no _stat in the image"); }
    if indexOf(img, "$INODE64".bytes()) >= 0 { ref tt.errorf("$INODE64 in an arm64 image"); }
    // the fiber stub, defined in the image
    var stub = List<u8>();
    for w in ma.builtinCode(ma.FIBER_ENTER) {
        var k = 0;
        while k < 4 {
            ref stub.push(u8((w >> (8 * k)) & 255));
            k += 1;
        }
    }
    if indexOf(img, stub) < 0 { ref tt.errorf("no bic_fiber_enter code in the image"); }
    if stub.len() != 20 || le32(stub, 0) != insts.movSP(arm64.SP, arm64.X1) { ref tt.errorf("bic_fiber_enter is {stub.len()} bytes"); }

    // llvm-objdump, where installed, reads it independently
    let od = h.lookPath("llvm-objdump");
    if od == "" { return; }
    let exe = h.writeExe(tt, img, "apple");
    let r = h.runArgv([od, "--macho", "--bind", "-d", exe]);
    h.cleanup(h.dirOf(exe));
    let out = "{r.out}{r.err}";
    if !r.ok || r.code != 0 {
        ref tt.errorf("llvm-objdump: exit {r.code}\n{out}");
        return;
    }
    for want in ["_printf", "_stat", "_bic_fiber_enter:", "mov\tsp, x1"] {
        if !out.contains(want) { ref tt.errorf("llvm-objdump shows no {want}:\n{out}"); }
    }
    for line in h.splitLines(out) {
        if line.contains("bic_fiber_enter") && line.contains("pointer") { ref tt.errorf("bic_fiber_enter is bound by dyld: {line}"); }
    }
}

// locs gives each argument's place: "x3", "v0" or "s8/1" (the stack at
// offset 8, one byte).
fn locs(view List<int> types, bool cabi, bool apple, int nfixed) : str {
    let cl = ac.a64Classify(types, List<ac.AInfo>(), cabi, apple, nfixed);
    var sb = StrBuf.new();
    for l in cl.locs {
        if l.kind == ac.ON_STACK {
            ref sb.write("s{l.off}/{l.stSize}");
        } else if l.reg >= am.A64_V0 {
            ref sb.write("v{l.reg - am.A64_V0}");
        } else {
            ref sb.write("x{l.reg}");
        }
        ref sb.write(" ");
    }
    ref sb.write("({cl.stackSize})");
    sb.str()
}

fn TestAppleArgLayout(ref t.T tt) {
    let List<int> many = [ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.I8, ir.I16, ir.I1, ir.I64, ir.I32, ir.F32];
    let List<int> printf = [ir.PTR, ir.I32, ir.F64, ir.I8];
    let List<str> cases = [
        locs(many, true, false, -1),
        locs(many, true, true, -1),
        locs(many, false, true, -1),
        locs(printf, true, false, 1),
        locs(printf, true, true, 1),
        locs(printf, false, true, 1),
    ];
    let List<str> want = [
        // Linux: one 8-byte slot each
        "x0 x1 x2 x3 x4 x5 x6 x7 s0/8 s8/8 s16/8 s24/8 s32/8 v0 (48)",
        // Apple C call: natural size and alignment
        "x0 x1 x2 x3 x4 x5 x6 x7 s0/1 s2/2 s4/1 s8/8 s16/4 v0 (32)",
        // between Bismuth functions: as on Linux
        "x0 x1 x2 x3 x4 x5 x6 x7 s0/8 s8/8 s16/8 s24/8 s32/8 v0 (48)",
        // variadic on Linux: registers as usual
        "x0 x1 v0 x2 (0)",
        // variadic on Apple: everything after the fixed ones on the stack
        "x0 s0/8 s8/8 s16/8 (32)",
        "x0 x1 v0 x2 (0)",
    ];
    var i = 0;
    while i < cases.len() {
        if cases[i] != want[i] { ref tt.errorf("case {i}: {cases[i]}, want {want[i]}"); }
        i += 1;
    }
}
