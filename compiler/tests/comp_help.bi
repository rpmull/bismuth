// comp_help: helpers of the compiler package's tests (comp_*): Go's
// CompileFile (check, shaders and lowering against the embedded std) and
// writeFiles.

import tests.t;
import tests.be_help as h;
import ast;
import checker;
import sbuild;
import lower;
import stdpack;
import mir.ir;
import mir.print;
import std.io.fs;

// Config is the part of Go's compiler.Config the tests set.
struct Config {
    bool noLint;
    str cc;
    // extra std modules (Go's std.Source wrappers): paths relative to
    // std/ and their sources
    List<str> stdPaths;
    List<str> stdSrcs;
}

fn config() : Config { Config { noLint: false, cc: "", stdPaths: List<str>(), stdSrcs: List<str>() } }

fn noLint() : Config {
    var c = config();
    c.noLint = true;
    c
}

// Result is Go's compiler.Result: the checker (its diagnostics and shader
// outputs) and the lowered module (when there were no errors).
struct Result {
    checker.Checker c;
    ir.Module m;
}

impl Result {
    fn hasErrors(view self) : bool { self.c.hasErrors() }
    fn diags(view self) : str { self.c.formatDiags() }
    fn irText(view self) : str { print.moduleString(self.m) }
}

// compileFile is Go's CompileFile(path, std.Source{OS: target}, cfg).
fn compileFile(view str path, view str target, view Config cfg) : Result {
    var c = checker.newChecker(ast.newAst(), "", target);
    var paths = List<str>();
    var srcs = List<str>();
    var k = 0;
    while k < stdpack.count() {
        ref paths.push(stdpack.path(k));
        ref srcs.push(stdpack.source(k));
        k += 1;
    }
    k = 0;
    while k < cfg.stdPaths.len() {
        ref paths.push(cfg.stdPaths[k]);
        ref srcs.push(cfg.stdSrcs[k]);
        k += 1;
    }
    ref c.useEmbeddedStd(paths, srcs);
    c.noLint = cfg.noLint;
    c.cc = cfg.cc;
    let src = fs.readText(path).or("");
    ref c.loadMain(path, src);
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    var m = ir.newModule();
    if !c.hasErrors() {
        var L = lower.newLower(ref c);
        ref L.lowerModule();
        m = mem.take(L.m);
        c = mem.take(L.c);
    }
    Result { c: c, m: m }
}

// writeFiles writes files (names and sources) into a new temporary
// directory and returns it.
fn writeFiles(view t.T tt, view List<str> names, view List<str> srcs) : str {
    let dir = h.tempDir(tt);
    var i = 0;
    while i < names.len() {
        h.writeFile("{dir}/{names[i]}", srcs[i]);
        i += 1;
    }
    dir
}
