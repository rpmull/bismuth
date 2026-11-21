// betest_arm64: a development driver for the ported AArch64 backend. It
// compiles a program as `bic build --arch arm64` does (frontend, the
// optimizer at the level, then mbe's arm64 path) and writes the
// executable:
//
//	betest_arm64 [-O0|-O1|-O2|-O3|-Os] [-mir] FILE OUT
//
// An unsupported error (arm64_isel.isUnsupported) prints "codegen: ..."
// and exits 1, as bic build does.
import checker;
import sbuild;
import lower;
import ast;
import mir.ir;
import mopt.opt;
import mbe.backend;
import mbe.arm64_emit;
import mbe.arm64_isel;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    var level = 2;
    var size = false;
    var dump = false;
    var files = List<str>();
    var i = 1;
    while i < args.len() {
        let a = args[i];
        if a == "-O0" { level = 0; }
        else if a == "-O1" { level = 1; }
        else if a == "-O2" { level = 2; }
        else if a == "-O3" { level = 3; }
        else if a == "-Os" {
            level = 2;
            size = true;
        } else if a == "-mir" { dump = true; }
        else { ref files.push(a); }
        i += 1;
    }
    if files.len() != 2 {
        eprint("usage: betest_arm64 [-O0|-O1|-O2|-O3|-Os] [-mir] FILE OUT\n");
        os.exit(2);
    }
    let path = files[0];
    var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
    ref c.loadMain(path, fs.readText(path).or(""));
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    if c.hasErrors() {
        eprint(c.formatDiags());
        os.exit(1);
    }
    var L = lower.newLower(c);
    ref L.lowerModule();
    var m = mem.take(L.m);
    if level > 0 {
        var oc = opt.newCtx(mem.take(m), level, size);
        let e = opt.optimizeWith(ref oc, level);
        if e != "" {
            eprint("optimizer: {e}\n");
            os.exit(1);
        }
        m = mem.take(oc.m);
    }
    var opts = backend.defaultOptions();
    opts.optLevel = level;
    opts.size = size;
    opts.framePointer = level <= 1;
    opts.arch = "arm64";
    opts.name = basename(files[1]);
    opts.dumpMIR = dump;
    var err = "";
    let img = arm64_emit.compileARM64(ref m, opts, ref err);
    if err != "" {
        eprint("codegen: {err}\n");
        if arm64_isel.isUnsupported(err) { eprint("bic: build with --arch amd64 for an x86-64 executable, or use bic run, which interprets it\n"); }
        os.exit(1);
    }
    fs.writeBytes(files[1], img).expect("cannot write {files[1]}");
    fs.setExecutable(files[1]).expect("cannot make {files[1]} executable");
}

fn basename(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        if p.byteAt(i) == 47 { return p.sub(i + 1, p.len()); }
        i -= 1;
    }
    p
}
