// interptest: checks and lowers a program, optionally optimizes it, and
// runs its main in the IR interpreter as `bic run --interp` does (a
// development driver). interptest FILE [-O0|-O1|-O2|-O3|-Os]
//
// interptest --ir FILE FN ARG... parses IR text and runs FN with integer
// arguments (Go's Module.Interp), printing the result, stdout and error;
// interptest --irrun FILE runs its main as `bic run --interp` does.
import checker;
import sbuild;
import lower;
import mir.interp;
import mir.parse as irparse;
import mopt.opt;
import ast;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    if args[1] == "--ir" {
        let m = irparse.parseModule(fs.readText(args[2]).or(""));
        var xs = List<int>();
        var k = 4;
        while k < args.len() {
            ref xs.push(args[k].parseInt().or(0));
            k += 1;
        }
        let res = interp.interp(m, args[3], xs);
        printRaw("r={res.r}\nout={res.out}\nerr={res.err}\n");
        return;
    }
    if args[1] == "--irrun" {
        let m = irparse.parseModule(fs.readText(args[2]).or(""));
        os.exit(interp.runInterp(m));
    }
    let path = args[1];
    var level = 0;
    var size = false;
    if args.len() > 2 {
        let a = args[2];
        if a == "-O1" { level = 1; }
        if a == "-O2" { level = 2; }
        if a == "-O3" { level = 3; }
        if a == "-Os" {
            level = 2;
            size = true;
        }
    }
    var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
    ref c.loadMain(path, fs.readText(path).or(""));
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    let diags = c.formatDiags();
    if diags != "" { interp.writeStderr(diags); }
    if c.hasErrors() {
        os.exit(1);
    }
    var L = lower.newLower(c);
    ref L.lowerModule();
    if level == 0 {
        os.exit(interp.runInterp(L.m));
    }
    var oc = opt.newCtx(mem.take(L.m), level, false);
    oc.size = size;
    let e = opt.optimizeWith(ref oc, level);
    if e != "" {
        eprint("optimizer: {e}");
        os.exit(1);
    }
    os.exit(interp.runInterp(oc.m));
}
