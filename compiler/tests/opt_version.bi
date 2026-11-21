// opt_version: loop versioning in bounds-check elimination (bce.bi): a
// counted loop whose bounds checks guard indexes affine in the induction
// variable gets a copy without the checks, entered when a preheader test
// proves them; the original loop, entered otherwise, panics at the same
// iteration with the same message after the same output.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mir.interp;
import mir.analysis;
import mopt.opt;
import mopt.bce;

const VER_LEN = 12;
const VER_MAX = 9223372036854775807;
const VER_MIN = -9223372036854775807 - 1;

// verSrc is f(data, len, start, bound, k): a loop over i from start by
// step while "i pred bound", reading data[idx(i, k)] behind a bounds check
// against len, printing each element read and summing them; the check
// panics through @bad, which prints the index and length first. shape 0
// tests i at the top, before the check; shape 1 checks first, then tests
// i; shape 2 tests the old i at the bottom (a do-while loop).
fn verSrc(view str pred, int step, view str idx, int shape) : str {
    let head = "import func @putchar(i32) i32 cabi
import func @abort() void cabi noreturn
func @bad(i64, i64) void noreturn \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i32 = Trunc v0
  v3:i32 = Call @putchar (i32) i32 cabi v2
  v4:i32 = Trunc v1
  v5:i32 = Call @putchar (i32) i32 cabi v4
  v6:void = Call @abort () void cabi
  Unreachable
\}
func @f(ptr, i64, i64, i64, i64) i64 export \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Param [4]
  v5:i64 = Const [0]
  Plain -> b1
";
    let use = "  v20:i64 = Const [8]
  v21:i64 = Mul v9 v20
  v22:ptr = PtrAdd v0 v21
  v23:i64 = Load v22
  v24:i32 = Trunc v23
  v25:i32 = Call @putchar (i32) i32 cabi v24
  v12:i64 = Add v7 v23
  v30:i64 = Const [{step}]
  v13:i64 = Add v6 v30
";
    let phis = "  v6:i64 = Phi v2 v13\n  v7:i64 = Phi v5 v12\n";
    let check = "{idx}  v10:i1 = ICmp [uge] v9 v1\n";
    let test = "  v8:i1 = ICmp [{pred}] v6 v3\n";
    let bad = "  v14:void = Call @bad (i64, i64) void v9 v1\n  Unreachable\n\}\n";
    if shape == 1 {
        return "{head}b1: <- b0 b3\n{phis}{check}  If v10 -> b5 b2\nb2: <- b1\n{test}  If v8 -> b3 b4\nb3: <- b2\n{use}  Plain -> b1\nb4: <- b2\n  Ret v7\nb5: <- b1\n{bad}";
    }
    if shape == 2 {
        return "{head}b1: <- b0 b3\n{phis}{check}  If v10 -> b5 b3\nb3: <- b1\n{use}{test}  If v8 -> b1 b4\nb4: <- b3\n  Ret v12\nb5: <- b1\n{bad}";
    }
    "{head}b1: <- b0 b3\n{phis}{test}  If v8 -> b2 b4\nb2: <- b1\n{check}  If v10 -> b5 b3\nb3: <- b2\n{use}  Plain -> b1\nb4: <- b1\n  Ret v7\nb5: <- b2\n{bad}"
}

// the index expressions: i+k, 3i+k, k-i, 2i-k, k (invariant)
fn idxSrc(int which) : str {
    match which {
        0 => "  v9:i64 = Add v6 v4\n",
        1 => "  v40:i64 = Const [3]\n  v41:i64 = Mul v6 v40\n  v9:i64 = Add v41 v4\n",
        2 => "  v9:i64 = Sub v4 v6\n",
        3 => "  v40:i64 = Const [1]\n  v41:i64 = Shl v6 v40\n  v9:i64 = Sub v41 v4\n",
        _ => "  v9:i64 = Add v4 v5\n",
    }
}

// callF runs f on a fresh interpreter with data[i] = 65+i, len VER_LEN.
fn callF(view ir.Module m, int start, int bound, int k) : interp.Result {
    var it = interp.newInterpreter(m);
    let data = ref it.alloc(8 * VER_LEN);
    var i = 0;
    while i < VER_LEN {
        ref it.writeInt(data + 8 * i, 8, 65 + i);
        i += 1;
    }
    h.icall(ref it, m, "f", [data, VER_LEN, start, bound, k])
}

// loopChecks lists, per loop of f, how many bounds checks (Ifs to a block
// outside the loop that panics) it has.
fn loopChecks(view ir.Func f) : List<int> {
    let lf = analysis.loops(f, analysis.dominators(f));
    var out = List<int>();
    var l = 0;
    while l < lf.count() {
        var n = 0;
        for b in lf.blocks[l] {
            if f.bKind[b] == ir.BLOCK_IF {
                for s in f.bSuccs[b] {
                    if !lf.contains(l, s) && bce.panics(f, s) { n += 1; }
                }
            }
        }
        ref out.push(n);
        l += 1;
    }
    out
}

// versioned reports whether f has exactly two loops, one with checks and
// one without.
fn versioned(view ir.Func f) : bool {
    let cs = loopChecks(f);
    cs.len() == 2 && (cs[0] == 0) != (cs[1] == 0)
}

fn sameRun(ref t.T t, view ir.Module before, view ir.Module after, view str what, int start, int bound, int k) : bool {
    let r0 = callF(before, start, bound, k);
    let r1 = callF(after, start, bound, k);
    if h.errKind(r0.err) != h.errKind(r1.err) || r0.err == "" && r0.r != r1.r || r0.out != r1.out {
        ref t.errorf("{what} f(start={start}, bound={bound}, k={k}): before ({r0.r} \"{r0.out}\" {r0.err}) after ({r1.r} \"{r1.out}\" {r1.err})\n{h.modText(after)}");
        return false;
    }
    true
}

// Every exit test, step, loop shape and index keeps its results, output
// and panics (with the panic's index and length) for in-range runs, runs
// that leave the range on the first, a middle or the last iteration,
// empty loops and values near overflow; the loops are versioned.
fn TestVersionLoopsSemantics(ref t.T t) {
    let preds = ["slt", "sle", "ult", "slt", "sgt", "sge", "ne"];
    let steps = [1, 1, 1, 2, -1, -2, 1];
    var starts = List<int>();
    var bounds = List<int>();
    var ks = List<int>();
    if h.short() {
        for x in [0, 3, -2, 12, VER_MAX - 1] { ref starts.push(x); }
        for x in [0, 5, 12, -1, VER_MAX] { ref bounds.push(x); }
        for x in [0, -1, 11, 12, VER_MIN] { ref ks.push(x); }
    } else {
        for x in [0, 3, -2, 12, 5, VER_MAX - 1, VER_MIN + 1] { ref starts.push(x); }
        for x in [0, 5, 12, 13, -1, VER_MAX, VER_MIN] { ref bounds.push(x); }
        for x in [0, 1, -1, 11, 12, VER_MAX, VER_MIN] { ref ks.push(x); }
    }
    var pi = 0;
    while pi < 7 {
        for shape in [0, 1, 2] {
            var ii = 0;
            while ii < 5 {
                if !semantics(ref t, preds[pi], steps[pi], shape, ii, starts, bounds, ks) { return; }
                ii += 1;
            }
        }
        pi += 1;
    }
}

fn semantics(ref t.T t, view str pred, int step, int shape, int ii, view List<int> starts, view List<int> bounds, view List<int> ks) : bool {
    let src = verSrc(pred, step, idxSrc(ii), shape);
    let what = "{pred} step {step} idx {ii} shape {shape}";
    let before = parse.parseModule(src);
    for level in [2, 3] {
        let m = h.optimized(ref t, src, level);
        if t.failed() { return false; }
        let f = h.fnOf(m, "f");
        // ne is no counted loop; an invariant index is checked once
        // before the loop instead
        if pred != "ne" && ii != 4 && !versioned(f) {
            ref t.errorf("{what} level {level}: not versioned:\n{h.funcText(m, f)}");
            return false;
        }
        for s in starts {
            for b in bounds {
                for k in ks {
                    // an index that stays in range would run the long
                    // loops for ever
                    if ii == 4 && k >= 0 && k < VER_LEN { continue; }
                    if !sameRun(ref t, before, m, "{what} level {level}", s, b, k) { return false; }
                }
            }
        }
        // in range: the fast loop runs; out of range from the middle: the
        // slow loop panics where the original did
        if !sameRun(ref t, before, m, what, 0, 12, 0) { return false; }
        if !sameRun(ref t, before, m, what, 2, 12, 3) { return false; }
    }
    true
}

// The fast path is taken when the indexes stay in range: f(0, 8, 4)
// reads data[4..11] and must print them all; f(0, 9, 4) panics at i = 8
// (index 12) after printing the 8 elements before it.
fn TestVersionLoopsPanicMidway(ref t.T t) {
    let src = verSrc("slt", 1, idxSrc(0), 0);
    let before = parse.parseModule(src);
    let m = h.optimized(ref t, src, 2);
    if t.failed() { return; }
    if !versioned(h.fnOf(m, "f")) {
        ref t.errorf("not versioned:\n{h.modText(m)}");
        return;
    }
    let r = callF(m, 0, 8, 4);
    if r.err != "" || r.out != "EFGHIJKL" || r.r != 69 + 70 + 71 + 72 + 73 + 74 + 75 + 76 {
        ref t.errorf("in range: {r.r} \"{r.out}\" {r.err}");
    }
    let p = callF(m, 0, 9, 4);
    if !p.err.contains("abort") || p.out.len() != 10 || !p.out.startsWith("EFGHIJKL") || p.out.byteAt(8) != u8(12) || p.out.byteAt(9) != u8(12) {
        ref t.errorf("out of range: {p.r} \"{p.out}\" {p.err}");
    }
    sameRun(ref t, before, m, "midway", 0, 9, 4);
}

// A loop whose checks bounds-check elimination removes is not versioned.
fn TestVersionLoopsNotWhenProvable(ref t.T t) {
    // i in 0..len indexing data[i]: the check is implied by the loop test
    var src = verSrc("slt", 1, "  v9:i64 = Add v6 v5\n", 0).replace("v8:i1 = ICmp [slt] v6 v3", "v8:i1 = ICmp [slt] v6 v1");
    src = src.replace("v6:i64 = Phi v2 v13", "v6:i64 = Phi v5 v13");
    let m = h.optimized(ref t, src, 3);
    if t.failed() { return; }
    let cs = loopChecks(h.fnOf(m, "f"));
    if cs.len() != 1 || cs[0] != 0 { ref t.errorf("want one loop without checks, got {h.argsString(cs)}:\n{h.modText(m)}"); }
}

// A check against a length that changes in the loop stays, unversioned.
fn TestVersionLoopsVaryingLength(ref t.T t) {
    // the length grows by one each iteration
    var src = verSrc("slt", 1, idxSrc(0), 0);
    src = src.replace("  v7:i64 = Phi v5 v12\n", "  v7:i64 = Phi v5 v12\n  v50:i64 = Phi v1 v51\n");
    src = src.replace("v10:i1 = ICmp [uge] v9 v1", "v10:i1 = ICmp [uge] v9 v50");
    src = src.replace("  v13:i64 = Add v6 v30\n", "  v13:i64 = Add v6 v30\n  v51:i64 = Add v50 v30\n");
    let before = parse.parseModule(src);
    let m = h.optimized(ref t, src, 2);
    if t.failed() { return; }
    let cs = loopChecks(h.fnOf(m, "f"));
    if cs.len() != 1 || cs[0] == 0 { ref t.errorf("want one loop with its check, got {h.argsString(cs)}:\n{h.modText(m)}"); }
    for k in [0, 2, 25] {
        sameRun(ref t, before, m, "varying", 0, 9, k);
    }
}

// -Os does not version; nor do levels below 2 or passes run outside the
// last stage (Ctx.versionLoops unset).
fn TestVersionLoopsOnlyLastStageAndNotOs(ref t.T t) {
    let src = verSrc("slt", 1, idxSrc(0), 0);
    var m = parse.parseModule(src);
    var c = opt.newCtx(mem.take(m), 2, true);
    c.verify = true;
    let e = opt.optimizeWith(ref c, 2);
    if e != "" { ref t.errorf(e); }
    let cs = loopChecks(h.fnOf(c.m, "f"));
    if cs.len() != 1 { ref t.errorf("-Os versioned: {h.argsString(cs)}:\n{h.modText(c.m)}"); }
    let m2 = h.runPasses(ref t, src, ["loopsimplify", "bce"]);
    if t.failed() { return; }
    let cs2 = loopChecks(h.fnOf(m2, "f"));
    if cs2.len() != 1 { ref t.errorf("bce outside the last stage versioned: {h.argsString(cs2)}:\n{h.modText(m2)}"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestVersionLoopsSemantics");
    ref s.add("TestVersionLoopsPanicMidway");
    ref s.add("TestVersionLoopsNotWhenProvable");
    ref s.add("TestVersionLoopsVaryingLength");
    ref s.add("TestVersionLoopsOnlyLastStageAndNotOs");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestVersionLoopsSemantics" { TestVersionLoopsSemantics(ref tt); return true; }
    if name == "TestVersionLoopsPanicMidway" { TestVersionLoopsPanicMidway(ref tt); return true; }
    if name == "TestVersionLoopsNotWhenProvable" { TestVersionLoopsNotWhenProvable(ref tt); return true; }
    if name == "TestVersionLoopsVaryingLength" { TestVersionLoopsVaryingLength(ref tt); return true; }
    if name == "TestVersionLoopsOnlyLastStageAndNotOs" { TestVersionLoopsOnlyLastStageAndNotOs(ref tt); return true; }
    false
}
