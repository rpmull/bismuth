// lowertest: checks and lowers a program and prints its IR (a development
// driver until the new pipeline replaces gen).
import checker;
import lower;
import ast;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    let path = args[1];
    var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
    ref c.loadMain(path, fs.readText(path).or(""));
    ref c.checkAll();
    if c.hasErrors() {
        eprint(c.formatDiags());
        os.exit(1);
    }
    var L = lower.newLower(c);
    ref L.lowerModule();
    print("funcs {L.m.funcs.len()} globals {L.m.globals.len()}");
}
