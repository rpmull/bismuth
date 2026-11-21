// opttest: lowers a program and runs optimizer passes on it, printing the
// IR (a development driver). opttest FILE pass... runs the named passes
// over every function (Go's opt.RunPass); opttest FILE -O2 runs a level.
import checker;
import sbuild;
import lower;
import mir.ir;
import mir.verify;
import mir.print as irp;
import mopt.opt;
import mopt.inline;
import ast;
import std.io.fs;
import std.os;

fn main() {
    let args = os.args();
    let path = args[1];
    var c = checker.newChecker(ast.newAst(), "/home/user/bismuth/std", "linux");
    ref c.loadMain(path, fs.readText(path).or(""));
    ref c.checkAll();
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    if c.hasErrors() {
        eprint(c.formatDiags());
        os.exit(1);
    }
    var L = lower.newLower(c);
    ref L.lowerModule();
    var oc = opt.newCtx(L.m, 2, false);
    var k = 2;
    while k < args.len() {
        let a = args[k];
        if a.startsWith("-O") {
            let lvl = if a == "-O1" { 1 } else if a == "-O3" { 3 } else { 2 };
            if a == "-Os" { oc.size = true; }
            let e = opt.optimizeWith(ref oc, lvl);
            if e != "" {
                eprint("optimizer: {e}\n");
                os.exit(1);
            }
        } else if a == "inline" {
            oc = opt.newCtx(mem.take(oc.m), 2, false);
            inline.inlineModule(ref oc);
        } else if a == "globaldce" {
            oc = opt.newCtx(mem.take(oc.m), 2, false);
            inline.globalDCE(ref oc);
        } else {
            let p = opt.passByName(a);
            if p < 0 {
                eprint("unknown pass {a}\n");
                os.exit(1);
            }
            ref oc.refresh();
            inline.computeAttrs(ref oc);
            var i = 0;
            while i < oc.m.funcs.len() {
                if opt.defined(oc.m.funcs[i]) {
                    var f = opt.takeFunc(ref oc, i);
                    opt.dispatch(ref oc, ref f, p);
                    let e = verify.verifyFunc(f);
                    opt.putFunc(ref oc, i, ref f);
                    if e != "" {
                        eprint("after {a}: {e}\n");
                        os.exit(1);
                    }
                }
                i += 1;
            }
        }
        k += 1;
    }
    print(irp.moduleString(oc.m));
}
