// opt_fuzz: the differential fuzz tests of compiler/opt/fuzz_test.go:
// random programs (tests/opt_gen.bi) are interpreted, optimized at every
// level and interpreted again; results, stdout and the kind of error must
// agree.
//
// Go's -fuzzn, -fuzzseed and -fuzzstart flags become the BI_FUZZN and
// BI_FUZZSTART environment variables; the -fuzzseed bisection (interpret
// after every pass through Ctx.Trace) is not ported: the port's Ctx has no
// trace callback. The tests run Go's -short counts (n/6) unless BI_TESTLONG
// is set.

import tests.t;
import tests.opt_helpers as h;
import tests.opt_gen as gen;
import util;
import mir.ir;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mir.analysis;
import mopt.opt;
import std.os;

struct Outcome {
    int res;
    str out;
    str err;
    int steps;
}

// inputArgs are the argument vectors main(i64, i32) is run with (Go's
// inputSets).
fn inputArgs(int k) : List<int> {
    var l = List<int>();
    if k == 0 {
        ref l.push(1311768467463790321);
        ref l.push(4294967280);
    } else if k == 1 {
        ref l.push(0);
        ref l.push(0);
    } else {
        ref l.push(-7);
        ref l.push(37);
    }
    l
}

const NINPUTS = 3;

fn runMain(view ir.Module m, int maxSteps, view List<int> args) : Outcome {
    var it = interp.newInterpreter(m);
    it.maxSteps = maxSteps;
    let r = h.icall(ref it, m, "main", args);
    Outcome { res: r.r, out: r.out, err: r.err, steps: it.steps }
}

// envInt reads a non-negative integer from the environment (-1 if unset).
fn envInt(str name) : int {
    let s = os.env(name) ?? "";
    if s == "" { return -1; }
    var n = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return -1; }
        n = n * 10 + c - 48;
        i += 1;
    }
    n
}

struct Diff {
    str msg;
    ir.Module m;
}

// checkDiffOpts optimizes a copy of m at the given level and compares the
// interpreter outcomes with wants. Level 4 stands for -Os: level 2 with
// Ctx.size. It returns a description of a mismatch ("" for none) and the
// optimized module.
fn checkDiffOpts(view ir.Module m, int level0, view List<Outcome> wants, bool tbaa) : Diff {
    var level = level0;
    var size = false;
    if level == 4 {
        size = true;
        level = 2;
    }
    var c = opt.newCtx(m, level, size);
    c.verify = true;
    c.typeBasedAlias = tbaa;
    let e = opt.optimizeWith(ref c, level);
    if e != "" { return Diff { msg: "level {level0}: optimize failed: {e}", m: mem.take(c.m) }; }
    let m2 = mem.take(c.m);
    let form = checkOutputForm(m2);
    if form != "" { return Diff { msg: "level {level0}: {form}", m: m2 }; }
    var k = 0;
    while k < wants.len() {
        let want = wants[k];
        let got = runMain(m2, want.steps * 2 + 1000, inputArgs(k));
        if h.errKind(got.err) != h.errKind(want.err) {
            return Diff { msg: "level {level0} input {k}: error {got.err}, want {want.err}", m: m2 };
        }
        if want.err == "" && got.res != want.res {
            return Diff { msg: "level {level0} input {k}: result {got.res}, want {want.res}", m: m2 };
        }
        if got.out != want.out {
            return Diff { msg: "level {level0} input {k}: stdout \"{got.out}\", want \"{want.out}\"", m: m2 };
        }
        k += 1;
    }
    Diff { msg: "", m: m2 }
}

fn sizeOf(view ir.Module m) : int {
    var n = 0;
    for f in m.funcs {
        if opt.defined(f) { n += opt.countInstrs(f); }
    }
    n
}

fn TestFuzzDifferential(ref t.T t) { fuzzDifferential(ref t, false, 1500); }

// TestFuzzTBAA fuzzes type-safe programs with type-based alias analysis.
fn TestFuzzTBAA(ref t.T t) { fuzzDifferential(ref t, true, 800); }

fn fuzzDifferential(ref t.T t, bool tbaa, int n0) {
    var n = n0;
    if h.short() { n /= 6; }
    let en = envInt("BI_FUZZN");
    if en > 0 { n = en; }
    var start = envInt("BI_FUZZSTART");
    if start < 0 { start = 0; }
    var ran = 0;
    var skipped = 0;
    var seed = start;
    while seed < start + n {
        let m = gen.genModuleOpts(seed, tbaa);
        let e = verify.verifyModule(m);
        if e != "" {
            ref t.errorf("seed {seed}: generator produced invalid IR: {e}\n{irp.moduleString(m)}");
            return;
        }
        var wants = List<Outcome>();
        var bad = false;
        var k = 0;
        while k < NINPUTS {
            let want = runMain(m, 3000000, inputArgs(k));
            let kind = h.errKind(want.err);
            if kind == "steps" || kind == "undef" { bad = true; }
            if kind == "ub" {
                ref t.errorf("seed {seed}: generated program has UB: {want.err}\n{irp.moduleString(m)}");
                return;
            }
            ref wants.push(want);
            k += 1;
        }
        if bad {
            skipped += 1;
            seed += 1;
            continue;
        }
        ran += 1;
        let orig = sizeOf(m);
        var level = 1;
        while level <= 4 {
            let d = checkDiffOpts(m, level, wants, tbaa);
            if d.msg != "" {
                ref t.errorf("seed {seed}: {d.msg}\n--- original\n{irp.moduleString(m)}\n--- optimized\n{irp.moduleString(d.m)}");
                return;
            }
            let size = sizeOf(d.m);
            if size > 4 * orig + 500 {
                ref t.errorf("seed {seed} level {level}: code size blowup {orig} -> {size}");
                return;
            }
            level += 1;
        }
        seed += 1;
    }
    if ran == 0 { ref t.errorf("no program ran ({skipped} skipped)"); }
}

// checkOutputForm checks the invariants the backend may rely on after
// optimizeWith: no Copy values, Likely only on If blocks, every block
// reachable, values defined before use in their block.
fn checkOutputForm(view ir.Module m) : str {
    for f in m.funcs {
        if !opt.defined(f) { continue; }
        var reach = util.bools(f.numBlocks(), false);
        for b in analysis.rpo(f) { reach[b] = true; }
        var pos = util.ints(f.numValues(), -1);
        for b in f.blocks {
            if !reach[b] { return "{f.name}: unreachable block b{b}"; }
            if f.bLikely[b] != 0 && f.bKind[b] != ir.BLOCK_IF {
                return "{f.name}: Likely on {ir.blockKindName(f.bKind[b])} block b{b}";
            }
            var i = 0;
            for v in f.bValues[b] {
                pos[v] = i;
                if f.vOp[v] == ir.OP_COPY { return "{f.name}: copy {irp.valueString(m, f, v)} survived"; }
                i += 1;
            }
            i = 0;
            for v in f.bValues[b] {
                if f.vOp[v] != ir.OP_PHI {
                    for a in f.vArgs[v] {
                        if f.vBlock[a] == b && pos[a] >= i { return "{f.name}: {irp.valueString(m, f, v)} uses later value"; }
                    }
                }
                i += 1;
            }
        }
    }
    ""
}

fn register(ref t.Suite s) {
    ref s.add("TestFuzzDifferential");
    ref s.add("TestFuzzTBAA");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestFuzzDifferential" { TestFuzzDifferential(ref tt); return true; }
    if name == "TestFuzzTBAA" { TestFuzzTBAA(ref tt); return true; }
    false
}
