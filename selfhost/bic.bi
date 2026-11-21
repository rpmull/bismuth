// bic: the self-hosted Bismuth compiler.
//
//     bic [-o out] [-O0] [--ir] main.bi
//
// It compiles a program written in the subset of Bismuth this compiler is
// itself written in (see README.md) straight to a static x86-64 Linux
// executable, with no assembler, linker or C library involved.

import std.io.fs;
import std.os;
import util;
import ast;
import parser;
import gen;
import ir;
import opt;
import cg;
import elf;
import rt;

fn dirOf(view str path) : str {
    var i = path.len() - 1;
    while i >= 0 {
        if path.byteAt(i) == 47 { return path.sub(0, i); }
        i -= 1;
    }
    "."
}

fn baseName(view str path) : str {
    var i = path.len() - 1;
    while i >= 0 {
        if path.byteAt(i) == 47 { return path.sub(i + 1, path.len()); }
        i -= 1;
    }
    path
}

fn modulePath(view str dir, view str name) : str {
    var sb = StrBuf.new();
    ref sb.write(dir);
    ref sb.write("/");
    var i = 0;
    while i < name.len() {
        let c = name.byteAt(i);
        if c == 46 { ref sb.writeByte(47); } else { ref sb.writeByte(c); }
        i += 1;
    }
    ref sb.write(".bi");
    sb.str()
}

fn startsWith(view str s, view str p) : bool {
    if s.len() < p.len() { return false; }
    s.sub(0, p.len()) == p
}

// loadModule parses a file and, depth first, the modules it imports.
fn loadModule(ref gen.Gen g, str name, str path, str dir) {
    if !fs.exists(path) { util.die("error: cannot find module {name} ({path})"); }
    let src = fs.readText(path).or("");
    let m = parser.parseFile(ref g.tr, name, path, src, false);
    ref g.addModule(name, m);
    var i = 0;
    while i < g.tr.count(m) {
        let d = g.tr.kid(m, i);
        if g.tr.kind[d] == ast.N_IMPORT {
            let p = g.tr.s[d];
            if startsWith(p, "std.") {
                if p != "std.io.fs" && p != "std.os" { util.die("{g.tr.where(d)}: error: {p} is not available to the self-hosted compiler"); }
            } else if g.moduleIndex(p) < 0 {
                loadModule(ref g, p, modulePath(dir, p), dir);
            }
        }
        i += 1;
    }
}

fn usage() {
    util.die("usage: bic [-o out] [-O0] [--ir] main.bi");
}

fn main() {
    let args = os.args();
    var input = "";
    var output = "";
    var optimize = true;
    var dumpIr = false;
    var parseOnly = false;
    var i = 1;
    while i < args.len() {
        let a = args[i];
        if a == "-o" {
            if i + 1 >= args.len() { usage(); }
            output = args[i + 1];
            i += 1;
        } else if a == "-O0" {
            optimize = false;
        } else if a == "--ir" {
            dumpIr = true;
        } else if a == "--parse" {
            parseOnly = true;
        } else if startsWith(a, "-") {
            usage();
        } else {
            input = a;
        }
        i += 1;
    }
    if input == "" { usage(); }
    if parseOnly {
        // check that a file parses (no imports, no code)
        var tr = ast.newAst();
        if !fs.exists(input) { util.die("error: cannot read {input}"); }
        parser.parseFile(ref tr, "main", input, fs.readText(input).or(""), false);
        return;
    }
    if output == "" {
        output = baseName(input);
        if output.len() > 3 && output.sub(output.len() - 3, output.len()) == ".bi" { output = output.sub(0, output.len() - 3); }
    }

    var g = gen.newGen();
    let rtNode = parser.parseFile(ref g.tr, "<rt>", "<runtime>", rt.SOURCE, true);
    g.rtModule = ref g.addModule("<rt>", rtNode);
    loadModule(ref g, "main", input, dirOf(input));
    ref g.declare();
    ref g.resolveFields();

    let mainMod = g.moduleIndex("main");
    let mainSym = g.syms.get("{mainMod}:main");
    if mainSym < 0 || mainSym / gen.SYM_SHIFT != gen.S_FUNC { util.die("{input}: error: no main function"); }
    let mainFn = mainSym % gen.SYM_SHIFT;
    if g.fnPCount[mainFn] != 0 || g.fnRet[mainFn] != gen.TY_VOID { util.die("{input}: error: main must take no arguments and return nothing"); }
    g.prog.entry = ref g.requestFn(mainFn);
    g.prog.initFn = ref g.rtFn("init");
    g.prog.exitFn = ref g.rtFn("exit");
    ref g.run();

    if optimize { opt.optimize(ref g.prog); }
    if dumpIr {
        print(opt.dump(g.prog));
        return;
    }

    var c = cg.newCg();
    ref c.genProgram(g.prog);
    let dOff = elf.dataOffset(c.asm.code.len());
    ref c.patchData(elf.BASE + dOff);
    var names = List<str>();
    var starts = List<int>();
    var sizes = List<int>();
    var k = 0;
    while k < g.prog.funcs.len() {
        if g.prog.funcs[k].blocks.len() > 0 {
            ref names.push(g.prog.funcs[k].name);
            ref starts.push(c.fnStart[k]);
            ref sizes.push(c.fnEnd[k] - c.fnStart[k]);
        }
        k += 1;
    }
    let image = elf.build(c.asm.code, g.prog.data, names, starts, sizes);
    fs.writeBytes(output, image).expect("cannot write {output}");
    fs.setExecutable(output).expect("cannot make {output} executable");
}
