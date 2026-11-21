// checktest: runs the ported checker on a program and prints its
// diagnostics (a development driver until the new pipeline replaces gen).
import checker;
import sbuild;
import ast;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    let path = args[1];
    var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
    ref c.loadMain(path, fs.readText(path).or(""));
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    print("modules {c.mName.len()} types {c.ty.kind.len()} insts {c.fiDecl.len()} errors {c.errors}");
    eprint(c.formatDiags());
}
