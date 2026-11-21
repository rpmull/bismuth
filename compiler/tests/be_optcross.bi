// be_optcross: compiler/backend/opt_cross_test.go (an opttest-tagged Go
// file; here it runs with the others). Compiles the benchmark programs
// before and after the optimizer and checks that both produce the same
// output; random programs, optimized, must still match the interpreter on
// the unoptimized program.

import tests.t;
import tests.be_help as h;
import tests.be_bench;
import tests.be_fuzz;
import mir.ir;
import mir.interp;
import mir.print;
import mopt.opt;

fn mk(view str name) : ir.Module {
    if name == "sieve" { return be_bench.sieveIR(); }
    be_bench.nbodyIR()
}

// optimize runs the optimizer at level over m (Go's opt.Optimize); it
// returns "" or the error.
fn optimize(ref ir.Module m, int level) : str {
    var oc = opt.newCtx(mem.take(m), level, false);
    let e = opt.optimizeWith(ref oc, level);
    m = mem.take(oc.m);
    e
}

fn TestOptCross(ref t.T tt) {
    for name in ["sieve", "nbody"] {
        var st = t.newT("{tt.name}/{name}");
        var m = mk(name);
        let want = h.run(ref st, ref m, h.opts());
        if want.ok {
            for lvl in [1, 2] {
                var om = mk(name);
                let e = optimize(ref om, lvl);
                if e != "" {
                    ref st.errorf("optimize: {e}");
                    break;
                }
                let got = h.run(ref st, ref om, h.opts());
                if !got.ok { break; }
                if got.out != want.out {
                    ref st.errorf("level {lvl}: got {h.quote(got.out)} want {h.quote(want.out)}");
                    break;
                }
            }
        }
        for e in st.errors { ref tt.errorf("{st.name}: {e}"); }
    }
}

fn TestOptCrossRandom(ref t.T tt) {
    let n = be_fuzz.fuzzN(500);
    var seed = 1;
    while seed <= n {
        let m = be_fuzz.genProgram(seed);
        let want = interp.interp(m, "main", [0, 0]);
        if want.err != "" {
            seed += 1;
            continue;
        }
        var om = be_fuzz.genProgram(seed);
        let e = optimize(ref om, 2);
        if e != "" {
            // Go logs the optimizer's error and goes on
            seed += 1;
            continue;
        }
        let text = print.moduleString(om);
        let got = h.run(ref tt, ref om, h.opts());
        if !got.ok { return; }
        if got.out != want.out {
            let ow = interp.interp(om, "main", [0, 0]);
            ref tt.errorf("seed {seed}: got {h.quote(got.out)} want {h.quote(want.out)} (interp of optimized: {h.quote(ow.out)} {ow.err})\n{text}");
            return;
        }
        seed += 1;
    }
}
