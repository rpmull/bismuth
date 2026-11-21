// obj_elf: compiler/elf/elf_test.go.

import tests.t;
import tests.be_help as h;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import marm64.arm64;
import marm64.insts as a64;
import marm64.asm as a64asm;
import melf.elf;
import melf.elf_arm64;

// runImage runs an x86-64 image and returns its stdout and stderr
// (together) and its exit status; ok false when it did not run.
fn runImage(ref t.T tt, view List<u8> img, ref bool ok) : h.Ran {
    ok = false;
    if !h.nativeHost("amd64") {
        ref tt.skip("x86-64 Linux code doesn't run on this machine");
        return h.notRun();
    }
    let exe = h.writeExe(tt, img, "prog");
    var r = h.runArgv([exe]);
    h.cleanup(h.dirOf(exe));
    if !r.ok {
        ref tt.errorf("cannot run {exe}");
        return r;
    }
    r.out = "{r.out}{r.err}";
    if r.crashed || r.code < 0 || r.code > 255 {
        ref tt.errorf("crashed\n{r.out}");
        return r;
    }
    ok = true;
    r
}

fn bytesOf(view str s) : List<u8> { s.bytes() }

fn zeros(int n) : List<u8> {
    var b = List<u8>();
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

fn TestHelloPutsExit(ref t.T tt) {
    var a = asm.newAsm();
    // main: rsp is 8 mod 16 on entry.
    ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.Imm(8));
    ref a.lea(8, x86.RDI, x86.ripSym("msg", 0));
    ref a.callInd(x86.M(x86.gotSym("puts")));
    // load a pointer stored in data (internal relocation) and puts it
    ref a.mov(8, x86.R(x86.RDI), x86.M(x86.ripSym("ptr", 0)));
    ref a.callInd(x86.M(x86.gotSym("puts")));
    // fputs(msg2, stderr) through the imported data object
    ref a.mov(8, x86.R(x86.RSI), x86.M(x86.gotSym("stderr")));
    ref a.mov(8, x86.R(x86.RSI), x86.M(x86.baseDisp(x86.RSI, 0)));
    ref a.lea(8, x86.RDI, x86.ripSym("msg", 6));
    ref a.callInd(x86.M(x86.gotSym("fputs")));
    // counter in bss
    ref a.alu(insts.ADD, 8, x86.M(x86.ripSym("counter", 0)), x86.Imm(42));
    ref a.mov(4, x86.R(x86.RDI), x86.M(x86.ripSym("counter", 0)));
    ref a.callInd(x86.M(x86.gotSym("exit")));
    ref a.ud2();
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    var p = elf.newProgram();
    p.text = a.buf;
    p.textRelocs = a.relocs;
    var ro = bytesOf("hello\nworld\n");
    ref ro.push(u8(0));
    for c in bytesOf("second") { ref ro.push(c); }
    ref ro.push(u8(0));
    p.rodata = ro;
    p.relro = zeros(8);
    p.relroAlign = 8;
    p.bssSize = 8;
    p.bssAlign = 8;
    ref p.addDataReloc(elf.RELRO, 0, "msg", 13);
    ref p.addSymbol("main", elf.TEXT, 0, a.buf.len(), true, true);
    ref p.addSymbol("msg", elf.RODATA, 0, 20, false, false);
    ref p.addSymbol("ptr", elf.RELRO, 0, 8, false, false);
    ref p.addSymbol("counter", elf.BSS, 0, 8, false, false);
    ref p.importData.put("stderr", 1);
    p.entry = "main";
    let img = elf.link(ref p);
    var ok = false;
    let r = runImage(ref tt, img, ref ok);
    if !ok { return; }
    if r.out != "hello\nworld\n\nsecond\nworld\n" || r.code != 42 {
        ref tt.errorf("got {h.quote(r.out)} status {r.code}");
        return;
    }
    // readelf sanity: dynamic symbol main exported, BIND_NOW, PIE.
    if h.lookPath("readelf") != "" {
        let exe = h.writeExe(tt, img, "prog");
        let o = h.runArgv(["readelf", "-W", "-d", "--dyn-syms", "-l", exe]);
        h.cleanup(h.dirOf(exe));
        if !o.ok || o.code != 0 {
            ref tt.errorf("readelf: exit {o.code}\n{o.out}{o.err}");
            return;
        }
        let s = "{o.out}{o.err}";
        for want in ["NOW PIE", "BIND_NOW", "libc.so.6", " main", "GNU_RELRO", "GNU_STACK"] {
            if !s.contains(want) { ref tt.errorf("readelf output lacks {h.quote(want)}:\n{s}"); }
        }
        if s.contains("Warning") { ref tt.errorf("readelf warnings:\n{s}"); }
    }
}

fn TestLibmAndRunpath(ref t.T tt) {
    var a = asm.newAsm();
    ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.Imm(8));
    // printf("%.3f\n", cos(0.0)) -> 1.000; exit code from (int)cos(0)
    ref a.sse(insts.XORPD, x86.X0, x86.R(x86.X0));
    ref a.callInd(x86.M(x86.gotSym("cos")));
    ref a.lea(8, x86.RDI, x86.ripSym("fmt", 0));
    ref a.mov(4, x86.R(x86.RAX), x86.Imm(1));
    ref a.callInd(x86.M(x86.gotSym("printf")));
    ref a.mov(4, x86.R(x86.RAX), x86.Imm(7));
    ref a.alu(insts.ADD, 8, x86.R(x86.RSP), x86.Imm(8));
    ref a.ret();
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    var p = elf.newProgram();
    p.text = a.buf;
    p.textRelocs = a.relocs;
    var ro = bytesOf("%.3f\n");
    ref ro.push(u8(0));
    p.rodata = ro;
    ref p.addSymbol("main", elf.TEXT, 0, 0, true, false);
    ref p.addSymbol("fmt", elf.RODATA, 0, 0, false, false);
    ref p.needed.push("libm.so.6");
    ref p.runPath.push("/nonexistent");
    p.entry = "main";
    let img = elf.link(ref p);
    var ok = false;
    let r = runImage(ref tt, img, ref ok);
    if !ok { return; }
    if r.out != "1.000\n" || r.code != 7 { ref tt.errorf("got {h.quote(r.out)} status {r.code}"); }
}

fn TestARM64HelloPutsExit(ref t.T tt) {
    var a = a64asm.newAsm();
    ref a.emit(a64.ldStPair(false, false, a64.PAIR_PRE, a64.num(arm64.FP), a64.num(arm64.LR), arm64.SP, -16));
    ref a.addrOf(arm64.X0, "msg", 0);
    ref a.loadGOT(arm64.IP0, "puts");
    ref a.emit(a64.blr(arm64.IP0));
    // load a pointer stored in data (internal relocation) and puts it
    ref a.reloc(a64.adrp(arm64.X1, 0), arm64.REL_ADR_PAGE, "ptr", 0);
    ref a.reloc(a64.ldStImm(a64.LDRX, a64.num(arm64.X0), arm64.X1, 0), arm64.REL_LDST_LO12, "ptr", 0);
    ref a.loadGOT(arm64.IP0, "puts");
    ref a.emit(a64.blr(arm64.IP0));
    // fputs(msg+6, stderr) through the imported data object
    ref a.loadGOT(arm64.X1, "stderr");
    ref a.emit(a64.ldStImm(a64.LDRX, a64.num(arm64.X1), arm64.X1, 0));
    ref a.addrOf(arm64.X0, "msg", 6);
    ref a.loadGOT(arm64.IP0, "fputs");
    ref a.emit(a64.blr(arm64.IP0));
    // counter in bss += 42; exit(counter)
    ref a.addrOf(arm64.X2, "counter", 0);
    ref a.emit(a64.ldStImm(a64.LDRW, a64.num(arm64.X0), arm64.X2, 0));
    ref a.emit(a64.addImm(a64.ADD, 4, arm64.X0, arm64.X0, 42));
    ref a.emit(a64.ldStImm(a64.STRW, a64.num(arm64.X0), arm64.X2, 0));
    ref a.loadGOT(arm64.IP0, "exit");
    ref a.emit(a64.blr(arm64.IP0));
    ref a.emit(a64.brk(1));
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    var p = elf.newProgram();
    p.arch = elf.ARM64;
    p.text = a.buf;
    for rl in a.relocs { ref p.textRelocs.push(elf_arm64.toX86(rl)); }
    p.entry = "main";
    var ro = bytesOf("hello\nworld");
    ref ro.push(u8(0));
    p.rodata = ro;
    p.rodataAlign = 1;
    p.data = zeros(8);
    p.dataAlign = 8;
    p.bssSize = 8;
    p.bssAlign = 8;
    ref p.addDataReloc(elf.DATA, 0, "msg", 6);
    ref p.addSymbol("main", elf.TEXT, 0, a.buf.len(), true, false);
    ref p.addSymbol("msg", elf.RODATA, 0, 12, false, false);
    ref p.addSymbol("ptr", elf.DATA, 0, 8, false, false);
    ref p.addSymbol("counter", elf.BSS, 0, 8, false, false);
    ref p.importData.put("stderr", 1);
    let img = elf.link(ref p);
    if img[18] != u8(183) {
        ref tt.errorf("e_machine {img[18]}");
        return;
    }
    let exe = h.writeExe(tt, img, "prog");
    var ok = false;
    let argv = h.arm64Command(exe, ref ok);
    if !ok {
        h.cleanup(h.dirOf(exe));
        ref tt.skip("no arm64 host or qemu-aarch64");
        return;
    }
    let r = h.runArgv(argv);
    h.cleanup(h.dirOf(exe));
    let out = "{r.out}{r.err}";
    if !r.ok || r.code != 42 || !out.contains("hello\nworld\n") || countOf(out, "world") != 3 {
        ref tt.errorf("exit {r.code}, output {h.quote(out)}");
    }
}

// countOf is strings.Count.
fn countOf(view str s, view str sub) : int {
    var n = 0;
    var i = 0;
    while i + sub.len() <= s.len() {
        if s.sub(i, i + sub.len()) == sub {
            n += 1;
            i += sub.len();
        } else {
            i += 1;
        }
    }
    n
}
