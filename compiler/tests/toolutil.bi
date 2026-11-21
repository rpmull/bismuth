// toolutil: helpers of the tools' unit tests (tests/tool_*.bi): temporary
// directories (Go's t.TempDir, removed by the test with removeAll), files,
// and compiling a program to IR as Go's compiler.CompileFile does.

import ast;
import checker;
import sbuild;
import lower;
import stdpack;
import mir.ir;
import mir.verify;
import minstall.osys;
import minstall.fpath;
import std.io.fs;

// tempDir makes a new temporary directory ("" if it can't).
fn tempDir() : str {
    var d = "";
    let e = osys.mkdirTemp("", "bitooltest-", ref d);
    if e != "" { return ""; }
    d
}

// subDir makes a new directory in root, as a test's second t.TempDir.
fn subDir(view str root, view str name) : str {
    let d = fpath.join(root, name);
    osys.mkdirAll(d, 493);
    d
}

fn removeAll(view str p) { osys.removeAll(p); }

// write writes a file with mode 0644; "" or the error.
fn write(view str p, view str data) : str { osys.writeFileTrunc(p, data, 420) }

// writeExec writes a file with mode 0755.
fn writeExec(view str p, view str data) : str { osys.writeFileTrunc(p, data, 493) }

// read is a file's text; "" when it can't be read (err says why).
fn read(view str p, ref str err) : str {
    err = "";
    osys.readFile(p, ref err)
}

fn exists(view str p) : bool { osys.exists(p) }

fn isDir(view str p) : bool {
    var fi = osys.newInfo();
    osys.stat(p, ref fi) == "" && osys.isDir(fi)
}

fn isFile(view str p) : bool {
    var fi = osys.newInfo();
    osys.stat(p, ref fi) == "" && osys.isRegular(fi)
}

// perm is a file's permission bits (-1 when it can't be stat'ed).
fn perm(view str p) : int {
    var fi = osys.newInfo();
    if osys.stat(p, ref fi) != "" { return -1; }
    osys.perm(fi)
}

// count is strings.Count.
fn count(view str s, view str sub) : int {
    var n = 0;
    var i = 0;
    loop {
        let j = s.find(sub, i);
        if j == null { break; }
        n += 1;
        i = j + sub.len();
    }
    n
}

// indexBytes is bytes.Index (-1 for none).
fn indexBytes(view List<u8> b, view List<u8> sub) : int {
    var i = 0;
    while i + sub.len() <= b.len() {
        var j = 0;
        while j < sub.len() && b[i + j] == sub[j] { j += 1; }
        if j == sub.len() { return i; }
        i += 1;
    }
    -1
}

fn containsBytes(view List<u8> b, view List<u8> sub) : bool { indexBytes(b, sub) >= 0 }

// embeddedStd makes c read the std embedded in bic (stdpack).
fn embeddedStd(ref checker.Checker c) {
    var paths = List<str>();
    var srcs = List<str>();
    var k = 0;
    while k < stdpack.count() {
        ref paths.push(stdpack.path(k));
        ref srcs.push(stdpack.source(k));
        k += 1;
    }
    ref c.useEmbeddedStd(paths, srcs);
}

// compileFile compiles a program for the target OS to verified IR (Go's
// compiler.CompileFile with NoLint); diags gets the diagnostics when there
// are errors.
fn compileFile(view str file, view str target, ref str diags) : ir.Module {
    diags = "";
    var c = checker.newChecker(ast.newAst(), "", "{target}");
    embeddedStd(ref c);
    c.noLint = true;
    c.soft = true;
    let src = fs.readText(file);
    if src.isErr() {
        diags = "open {file}: no such file or directory";
        return ir.newModule();
    }
    ref c.loadMain("{file}", src.or(""));
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    var m = ir.newModule();
    if !c.hasErrors() {
        var L = lower.newLower(ref c);
        ref L.lowerModule();
        c = mem.take(L.c);
        m = mem.take(L.m);
        if !c.hasErrors() {
            let verr = verify.verifyModule(m);
            if verr != "" { ref c.errf(-1, "internal compiler error: {verr}"); }
        }
    }
    if c.hasErrors() { diags = c.formatDiags(); }
    m
}

// hostOS is the OS the tests run on (Go's runtime.GOOS, folded to linux,
// windows or darwin).
fn hostOS() : str { osys.hostOS() }
