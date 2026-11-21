// ir_analysis: the tests of compiler/ir/analysis_test.go (dominators,
// loops, orders, critical edges, def-use lists).

import tests.t;
import tests.rng;
import util;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mir.analysis;

// diamond with a loop:
//
//	b0 -> b1, b2; b1 -> b3; b2 -> b3; b3 -> b4; b4 -> b4 (self), b5; b5 ret
const CFG_SRC = "func @f(i1) void \{
b0:
  v0:i1 = Param [0]
  If v0 -> b1 b2
b1: <- b0
  Plain -> b3
b2: <- b0
  Plain -> b3
b3: <- b1 b2
  Plain -> b4
b4: <- b3 b6
  If v0 -> b6 b5
b6: <- b4
  Plain -> b4
b5: <- b4
  Ret
\}";

// ids lists a set of blocks as text (for messages and comparisons).
fn ids(view List<int> bs) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < bs.len() {
        if i > 0 { ref sb.write(" "); }
        ref sb.write("b{bs[i]}");
        i += 1;
    }
    sb.str()
}

// Block ids are those of the text (Go's blk(f, id)).
fn TestDominators(ref t.T t) {
    let m = parse.parseModule(CFG_SRC);
    let f = m.funcs[0];
    let d = analysis.dominators(f);
    let wb = [1, 2, 3, 4, 6, 5];
    let wi = [0, 0, 0, 3, 4, 4];
    var k = 0;
    while k < 6 {
        let got = d.idomOf(wb[k]);
        if got != wi[k] { ref t.errorf("idom(b{wb[k]}) = b{got}, want b{wi[k]}"); }
        k += 1;
    }
    if d.idomOf(f.entry()) != -1 { ref t.errorf("entry has an idom"); }
    if !d.dominates(3, 5) || d.dominates(1, 3) || !d.dominates(4, 4) { ref t.errorf("Dominates wrong"); }
    let df = analysis.frontiers(d, f);
    if df[1].len() != 1 || df[1][0] != 3 { ref t.errorf("DF(b1) = {ids(df[1])}"); }
    if df[6].len() != 1 || df[6][0] != 4 { ref t.errorf("DF(b6) = {ids(df[6])}"); }
    if df[4].len() != 1 || df[4][0] != 4 { ref t.errorf("DF(b4) = {ids(df[4])}"); }
    let pd = analysis.postDominators(f);
    if pd.idomOf(0) != 3 { ref t.errorf("ipdom(b0) = b{pd.idomOf(0)}"); }
    if pd.idomOf(6) != 4 { ref t.errorf("ipdom(b6) = b{pd.idomOf(6)}"); }
}

fn TestLoopsAndOrders(ref t.T t) {
    let m = parse.parseModule(CFG_SRC);
    let f = m.funcs[0];
    let d = analysis.dominators(f);
    let lf = analysis.loops(f, d);
    if lf.count() != 1 {
        ref t.errorf("loops: {lf.count()}");
        return;
    }
    if lf.header[0] != 4 || lf.blocks[0].len() != 2 || !lf.contains(0, 6) || lf.contains(0, 5) {
        ref t.errorf("bad loop {ids(lf.blocks[0])}");
        return;
    }
    let ph = lf.preheader(f, 0);
    if ph != 3 { ref t.errorf("preheader = b{ph}"); }
    let ex = lf.exitBlocks(f, 0);
    if ex.len() != 1 || ex[0] != 5 { ref t.errorf("exits = {ids(ex)}"); }
    if lf.depthOf(6) != 1 || lf.depthOf(2) != 0 { ref t.errorf("depth wrong"); }
    let order = analysis.rpo(f);
    var pos = util.ints(f.numBlocks(), -1);
    var i = 0;
    while i < order.len() {
        pos[order[i]] = i;
        i += 1;
    }
    for b in order {
        for s in f.bSuccs[b] {
            // every forward (non-back) edge goes forward in RPO
            if !d.dominates(s, b) && pos[s] <= pos[b] { ref t.errorf("RPO: b{s} before b{b}"); }
        }
    }
}

fn TestNestedLoops(ref t.T t) {
    let src = "func @f(i1) void \{
b0:
  v0:i1 = Param [0]
  Plain -> b1
b1: <- b0 b3
  Plain -> b2
b2: <- b1 b2
  If v0 -> b2 b3
b3: <- b2
  If v0 -> b1 b4
b4: <- b3
  Ret
\}";
    let m = parse.parseModule(src);
    let f = m.funcs[0];
    let lf = analysis.loops(f, analysis.dominators(f));
    if lf.count() != 2 {
        ref t.errorf("loops: {lf.count()}");
        return;
    }
    // inner = loop 0, outer = loop 1
    if lf.header[0] != 2 || lf.header[1] != 1 || lf.parent[0] != 1 || lf.depth[0] != 2 || lf.depth[1] != 1 {
        ref t.errorf("nesting wrong: inner b{lf.header[0]} depth {lf.depth[0]}, outer b{lf.header[1]}");
    }
}

fn TestSplitCriticalEdgesAndUsers(ref t.T t) {
    let src = "func @f(i1, i64) i64 \{
b0:
  v0:i1 = Param [0]
  v1:i64 = Param [1]
  If v0 -> b1 b2
b1: <- b0
  If v0 -> b2 b3
b2: <- b0 b1
  v2:i64 = Phi v1 v1
  Ret v2
b3: <- b1
  Ret v1
\}";
    var m = parse.parseModule(src);
    let before = interp.interp(m, "f", [1, 5]);
    let n = analysis.splitCriticalEdges(ref m.funcs[0]);
    if n != 2 {
        ref t.errorf("split {n} edges, want 2 (b0->b2, b1->b2)");
        return;
    }
    let e = verify.verifyFunc(m.funcs[0]);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let after = interp.interp(m, "f", [1, 5]);
    if before.r != after.r || before.err != after.err {
        ref t.errorf("semantics changed");
        return;
    }
    let f = m.funcs[0];
    let u = analysis.users(f);
    let p0 = f.paramValues[0];
    let p1 = f.paramValues[1];
    if u.valueUsers(p1).len() != 2 || u.controlUsers(p1).len() != 1 || u.controlUsers(p0).len() != 2 {
        ref t.errorf("users wrong: {u.valueUsers(p1).len()} {u.controlUsers(p0).len()}");
    }
}

// reach marks the blocks reachable from the entry without passing through
// skip (-1: none; skip == entry: nothing is reachable).
fn reach(view ir.Func f, int skip) : List<bool> {
    var seen = util.bools(f.numBlocks(), false);
    if skip == f.entry() { return seen; }
    var st = List<int>();
    ref st.push(f.entry());
    seen[f.entry()] = true;
    while st.len() > 0 {
        let x = st[st.len() - 1];
        ref st.pop();
        for s in f.bSuccs[x] {
            if s != skip && !seen[s] {
                seen[s] = true;
                ref st.push(s);
            }
        }
    }
    seen
}

// Random CFGs: check dominators against the definition (b dominates c iff
// c is unreachable when b is removed). Go draws the CFGs from math/rand
// seed 1; the check holds for any CFG, so this uses tests/rng.bi's
// deterministic generator instead.
fn TestDominatorsRandom(ref t.T t) {
    var r = rng.newRand(1);
    var iter = 0;
    while iter < 300 {
        var m = ir.newModule();
        let fi = ref m.newFunc("f", [ir.I1], ir.VOID);
        var f = mem.take(m.funcs[fi]);
        let n = ref r.intn(12) + 2;
        var bs = List<int>();
        ref bs.push(f.entry());
        var i = 1;
        while i < n {
            ref bs.push(ref f.newBlock(ir.BLOCK_PLAIN));
            i += 1;
        }
        for b in bs {
            let k = ref r.intn(3);
            if k == 0 {
                f.bKind[b] = ir.BLOCK_RET;
            } else if k == 1 {
                f.bKind[b] = ir.BLOCK_PLAIN;
                ref f.addEdge(b, bs[ref r.intn(n)]);
            } else {
                f.bKind[b] = ir.BLOCK_IF;
                ref f.setControl(b, f.paramValues[0]);
                ref f.addEdge(b, bs[ref r.intn(n)]);
                ref f.addEdge(b, bs[ref r.intn(n)]);
            }
        }
        let d = analysis.dominators(f);
        let all = reach(f, -1);
        for a in bs {
            let without = reach(f, a);
            for c in bs {
                if !all[a] || !all[c] { continue; }
                let want = a == c || !without[c];
                if d.dominates(a, c) != want {
                    m.funcs[fi] = f;
                    ref t.errorf("iter {iter}: Dominates(b{a}, b{c}) = {!want}, want {want}\n{irp.moduleString(m)}");
                    return;
                }
            }
        }
        iter += 1;
    }
}

fn register(ref t.Suite s) {
    ref s.add("TestDominators");
    ref s.add("TestLoopsAndOrders");
    ref s.add("TestNestedLoops");
    ref s.add("TestSplitCriticalEdgesAndUsers");
    ref s.add("TestDominatorsRandom");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestDominators" { TestDominators(ref tt); return true; }
    if name == "TestLoopsAndOrders" { TestLoopsAndOrders(ref tt); return true; }
    if name == "TestNestedLoops" { TestNestedLoops(ref tt); return true; }
    if name == "TestSplitCriticalEdgesAndUsers" { TestSplitCriticalEdgesAndUsers(ref tt); return true; }
    if name == "TestDominatorsRandom" { TestDominatorsRandom(ref tt); return true; }
    false
}
