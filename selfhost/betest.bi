// betest: a development driver for the ported backend. It lowers a
// program with the Bismuth frontend (or, with -ir, reads IR text such as
// `bic ir` prints), compiles it with mbe and writes the executable:
//
//	betest [-O0|-O1|-O2|-Os] [-g] [-ir] [-mir] [-windows] FILE OUT
//
// The options are those Go's bic gives the backend for the level (see
// cmd/bic/codegen.go): frame pointers at -O0 and -O1. -mir prints each
// function's machine IR after register allocation.
import checker;
import sbuild;
import lower;
import ast;
import mir.ir;
import mir.parse;
import mbe.backend;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    var level = 2;
    var size = false;
    var fromIR = false;
    var dump = false;
    var g = false;
    var target = "";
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
        } else if a == "-ir" { fromIR = true; }
        else if a == "-mir" { dump = true; }
        else if a == "-g" { g = true; }
        else if a == "-windows" { target = "windows"; }
        else { ref files.push(a); }
        i += 1;
    }
    if files.len() != 2 {
        eprint("usage: betest [-O0|-O1|-O2|-Os] [-g] [-ir] [-mir] [-windows] FILE OUT\n");
        os.exit(2);
    }
    let path = files[0];
    var m = ir.newModule();
    if fromIR {
        m = parse.parseModule(fs.readText(path).or(""));
    } else {
        var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
        ref c.loadMain(path, fs.readText(path).or(""));
        if !c.hasErrors() { ref c.checkAll(); }
        if !c.hasErrors() { sbuild.checkShaders(ref c); }
        if c.hasErrors() {
            eprint(c.formatDiags());
            os.exit(1);
        }
        var L = lower.newLower(c);
        L.debug = g;
        ref L.lowerModule();
        m = L.m;
    }
    var opts = backend.defaultOptions();
    opts.optLevel = level;
    opts.size = size;
    opts.framePointer = g || level <= 1;
    opts.debugInfo = g;
    opts.os = target;
    opts.compDir = os.env("PWD") ?? "";
    opts.name = basename(files[1]);
    opts.dumpMIR = dump;
    let img = backend.compile(ref m, opts);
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
