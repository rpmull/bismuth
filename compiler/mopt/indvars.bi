// indvars: replaces the uses after a loop of values that change by a
// constant on each iteration (induction variables, and sums of them and
// constants) with the value they end the loop with, when the number of
// iterations follows from the loop's exit test (a port of
// compiler/opt/indvars.go). After a loop of pushes into a List, its
// length is then a constant, which bounds-check elimination uses to drop
// the checks of the loops that read it.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.loops;

fn indVarExits(view opt.Ctx c, ref ir.Func f) : bool {
    let lc = loops.newLoopCtx(ref f);
    var changed = false;
    var l = 0;
    while l < lc.lf.count() {
        if indVarExit(lc, ref f, l) { changed = true; }
        l += 1;
    }
    if changed {
        ref f.computeUses();
        opt.dce(ref f);
    }
    changed
}

// small bounds the constants the pass computes with, far from overflow.
const IND_VAR_LIMIT = 1099511627776;

fn smallInt(int x) : bool { x > -IND_VAR_LIMIT && x < IND_VAR_LIMIT }

// Aff holds the affine header phis (value base + step*t on iteration t)
// of loop l, by value id.
struct Aff {
    int l;
    List<bool> has;
    List<int> base;
    List<int> step;
}

// affOf computes v as base + step*t (into rb, rs).
fn affOf(view ir.Func f, view analysis.LoopForest lf, view Aff s, int v, int depth, ref int rb, ref int rs) : bool {
    rb = 0;
    rs = 0;
    if v < s.has.len() && s.has[v] {
        rb = s.base[v];
        rs = s.step[v];
        return true;
    }
    if f.vType[v] != ir.I64 || depth > 6 { return false; }
    if f.vOp[v] == ir.OP_CONST {
        let x = eval.constBits(f, v);
        if !smallInt(x) { return false; }
        rb = x;
        return true;
    }
    if !loops.definedIn(f, lf, s.l, v) { return false; }
    let op = f.vOp[v];
    if op == ir.OP_ADD || op == ir.OP_SUB {
        var xb = 0;
        var xs = 0;
        var yb = 0;
        var ys = 0;
        let ok1 = affOf(f, lf, s, f.vArgs[v][0], depth + 1, ref xb, ref xs);
        let ok2 = affOf(f, lf, s, f.vArgs[v][1], depth + 1, ref yb, ref ys);
        if !ok1 || !ok2 { return false; }
        if op == ir.OP_SUB {
            yb = -yb;
            ys = -ys;
        }
        let b = xb + yb;
        let st = xs + ys;
        if !smallInt(b) || !smallInt(st) { return false; }
        rb = b;
        rs = st;
        return true;
    }
    false
}

fn indVarExit(view loops.LoopCtx lc, ref ir.Func f, int l) : bool {
    let ph = lc.lf.preheader(f, l);
    let lat = lc.lf.latches(f, l);
    if ph == -1 || lat.len() != 1 { return false; }
    let exits = lc.lf.exitingBlocks(f, l);
    if exits.len() != 1 { return false; }
    let ex = exits[0];
    if f.bKind[ex] != ir.BLOCK_IF || f.bControls[ex].len() != 1 || !lc.dom.dominates(ex, lat[0]) { return false; }
    let h = lc.lf.header[l];
    let phIdx = f.predIndex(h, ph);
    let latIdx = f.predIndex(h, lat[0]);
    let nv = f.numValues();
    var s = Aff { l: l, has: util.bools(nv, false), base: util.ints(nv, 0), step: util.ints(nv, 0) };
    var any = false;
    for p in loops.phisOf(f, h) {
        if f.vType[p] != ir.I64 { continue; }
        let a = f.vArgs[p][phIdx];
        if f.vOp[a] != ir.OP_CONST { continue; }
        let st = eval.constBits(f, a);
        if !smallInt(st) { continue; }
        let nx = f.vArgs[p][latIdx];
        var d = 0;
        let op = f.vOp[nx];
        if op == ir.OP_ADD && f.vArgs[nx][0] == p && f.vOp[f.vArgs[nx][1]] == ir.OP_CONST {
            d = eval.constBits(f, f.vArgs[nx][1]);
        } else if op == ir.OP_ADD && f.vArgs[nx][1] == p && f.vOp[f.vArgs[nx][0]] == ir.OP_CONST {
            d = eval.constBits(f, f.vArgs[nx][0]);
        } else if op == ir.OP_SUB && f.vArgs[nx][0] == p && f.vOp[f.vArgs[nx][1]] == ir.OP_CONST {
            d = -eval.constBits(f, f.vArgs[nx][1]);
        } else {
            continue;
        }
        if d == 0 || !smallInt(d) { continue; }
        s.has[p] = true;
        s.base[p] = st;
        s.step[p] = d;
        any = true;
    }
    if !any { return false; }
    // the exit test: leave on the first iteration t where q(L(t), k) holds
    let cmp = f.bControls[ex][0];
    if f.vOp[cmp] != ir.OP_ICMP || f.vType[f.vArgs[cmp][0]] != ir.I64 { return false; }
    var q = f.vAuxInt[cmp];
    if lc.lf.contains(l, f.bSuccs[ex][0]) { q = ir.inverted(q); } // the true edge stays in the loop
    var xb = 0;
    var xs = 0;
    var yb = 0;
    var ys = 0;
    let ok1 = affOf(f, lc.lf, s, f.vArgs[cmp][0], 0, ref xb, ref xs);
    let ok2 = affOf(f, lc.lf, s, f.vArgs[cmp][1], 0, ref yb, ref ys);
    if !ok1 || !ok2 { return false; }
    if xs == 0 {
        let tb = xb;
        let ts = xs;
        xb = yb;
        xs = ys;
        yb = tb;
        ys = ts;
        q = ir.swapped(q);
    }
    if xs == 0 || ys != 0 { return false; }
    var t = 0;
    if !firstTrip(q, xb, xs, yb, ref t) { return false; }
    var changed = foldGuards(lc, ref f, l, s, t, phIdx, latIdx);
    if memsetLoop(lc, ref f, l, s, t, ex, ph) { changed = true; }
    // values used after the loop that the exiting iteration computed
    let bs = f.blocks;
    for b in bs {
        if lc.lf.contains(l, b) { continue; }
        let vs = f.bValues[b];
        for v in vs {
            var i = 0;
            while i < f.vArgs[v].len() {
                let r = exitVal(lc, ref f, l, s, t, ex, f.vArgs[v][i]);
                if r >= 0 {
                    f.vArgs[v][i] = r;
                    changed = true;
                }
                i += 1;
            }
        }
        var i = 0;
        while i < f.bControls[b].len() {
            let r = exitVal(lc, ref f, l, s, t, ex, f.bControls[b][i]);
            if r >= 0 {
                f.bControls[b][i] = r;
                changed = true;
            }
            i += 1;
        }
    }
    changed
}

// exitVal returns a constant for the value v has when the loop exits (-1
// when unknown).
fn exitVal(view loops.LoopCtx lc, ref ir.Func f, int l, view Aff s, int t, int ex, int v) : int {
    let vb = f.vBlock[v];
    if vb < 0 || !lc.lf.contains(l, vb) || !lc.dom.dominates(vb, ex) { return -1; }
    var ab = 0;
    var ast = 0;
    if !affOf(f, lc.lf, s, v, 0, ref ab, ref ast) || ast == 0 { return -1; }
    let hi = ast * t;
    let lo = ab;
    if !smallInt(ast) || (t != 0 && (hi / t != ast || !smallInt(hi))) { return -1; }
    ref f.constIntValue(ir.I64, lo + hi)
}

fn b2i(bool b) : int { if b { 1 } else { 0 } }

// foldGuards folds tests "x pred c" in loop l that go the same way on
// every iteration: x is affine over the iterations 0..t the loop runs,
// and c is a header phi that starts at a constant and changes only on the
// paths the test sends away from that way (see the Go original).
fn foldGuards(view loops.LoopCtx lc, ref ir.Func f, int l, view Aff s, int t, int phIdx, int latIdx) : bool {
    var changed = false;
    let h = lc.lf.header[l];
    for b in lc.lf.blocks[l] {
        if f.bKind[b] != ir.BLOCK_IF || f.bControls[b].len() != 1 { continue; }
        let g = f.bControls[b][0];
        if f.vOp[g] != ir.OP_ICMP || f.vType[f.vArgs[g][0]] != ir.I64 { continue; }
        var k = 0;
        while k < 2 {
            let x = f.vArgs[g][k];
            let c = f.vArgs[g][1 - k];
            var p = f.vAuxInt[g];
            if k == 1 { p = ir.swapped(p); } // x on the left
            if f.vOp[c] != ir.OP_PHI || f.vBlock[c] != h {
                k += 1;
                continue;
            }
            let ca = f.vArgs[c][phIdx];
            if f.vOp[ca] != ir.OP_CONST {
                k += 1;
                continue;
            }
            let c0 = eval.constBits(f, ca);
            var axb = 0;
            var axs = 0;
            if !affOf(f, lc.lf, s, x, 0, ref axb, ref axs) || axs == 0 || x == c {
                k += 1;
                continue;
            }
            let end = axs * t;
            if t != 0 && (end / t != axs || !smallInt(end)) {
                k += 1;
                continue;
            }
            var lo = axb;
            var hi = axb + end;
            if lo > hi {
                let tmp = lo;
                lo = hi;
                hi = tmp;
            }
            var always = false;
            if p == ir.PRED_EQ || p == ir.PRED_NE {
                if c0 >= lo && c0 <= hi {
                    k += 1;
                    continue;
                }
                always = p == ir.PRED_NE;
            } else {
                if p == ir.PRED_ULT || p == ir.PRED_ULE || p == ir.PRED_UGT || p == ir.PRED_UGE {
                    if lo < 0 || c0 < 0 {
                        k += 1;
                        continue; // unsigned order is linear only on one side of 0
                    }
                }
                let a = eval.icmpBits(p, ir.I64, lo, c0);
                if a != eval.icmpBits(p, ir.I64, hi, c0) {
                    k += 1;
                    continue;
                }
                always = a;
            }
            var stay = 1; // the successor the test always takes
            if always { stay = 0; }
            let away = f.bSuccs[b][1 - stay];
            if f.bPreds[away].len() != 1 || !keptUnlessFired(lc, f, l, c, f.vArgs[c][latIdx], away, 0) {
                k += 1;
                continue;
            }
            let kv = ref f.constIntValue(ir.I1, b2i(always));
            ref f.setControl(b, kv);
            changed = true;
            break;
        }
    }
    changed
}

// memsetLoop turns the single store of an innermost loop that stores a
// constant byte to consecutive addresses, and does nothing else that
// touches memory, into one Memset before the loop.
fn memsetLoop(view loops.LoopCtx lc, ref ir.Func f, int l, view Aff s, int t, int ex, int ph) : bool {
    if lc.lf.children[l].len() > 0 { return false; }
    var st = -1;
    for b in lc.lf.blocks[l] {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_STORE {
                if st != -1 { return false; }
                st = v;
            } else if op == ir.OP_PHI || op == ir.OP_COPY || eval.isPure(op) {
            } else {
                return false;
            }
        }
    }
    if st == -1 { return false; }
    let sv = f.vArgs[st][1];
    if f.vType[sv] != ir.I8 && f.vType[sv] != ir.I1 { return false; }
    if f.vOp[sv] != ir.OP_CONST { return false; }
    let val = eval.constBits(f, sv);
    let addr = f.vArgs[st][0];
    if f.vOp[addr] != ir.OP_PTRADD || loops.definedIn(f, lc.lf, l, f.vArgs[addr][0]) { return false; }
    var axb = 0;
    var axs = 0;
    if !affOf(f, lc.lf, s, f.vArgs[addr][1], 0, ref axb, ref axs) || axs != 1 { return false; }
    // how many iterations run the store: all t+1 when it comes before the
    // exit test, t when it comes after it on the way to the back edge
    let lats = lc.lf.latches(f, l);
    if lats.len() != 1 { return false; }
    let lat = lats[0];
    let sb = f.vBlock[st];
    var n = 0;
    if lc.dom.dominates(sb, ex) {
        n = t + 1;
    } else if lc.dom.dominates(ex, sb) && lc.dom.dominates(sb, lat) {
        n = t;
    } else {
        return false;
    }
    if n <= 0 { return false; }
    // constants go to the entry block, which may be ph: make them first
    let off = ref f.constIntValue(ir.I64, axb);
    let by = ref f.constIntValue(ir.I8, val & 255);
    let cnt = ref f.constIntValue(ir.I64, n);
    var at = f.bValues[ph].len();
    var dst = f.vArgs[addr][0];
    if axb != 0 {
        dst = ref f.insertNew(ph, at, ir.OP_PTRADD, ir.PTR, opt.list2(dst, off));
        f.vPos[dst] = f.vPos[st];
        at += 1;
    }
    let ms = ref f.insertNew(ph, at, ir.OP_MEMSET, ir.VOID, opt.list3(dst, by, cnt));
    f.vPos[ms] = f.vPos[st];
    opt.killValue(ref f, st);
    opt.compact(ref f);
    true
}

// keptUnlessFired reports whether v, the value phi c gets on the back
// edge, is c itself on every path that doesn't go through fs.
fn keptUnlessFired(view loops.LoopCtx lc, view ir.Func f, int l, int c, int v, int fs, int depth) : bool {
    if v == c { return true; }
    if f.vOp[v] != ir.OP_PHI || depth > 4 || f.vBlock[v] < 0 || !lc.lf.contains(l, f.vBlock[v]) || f.vBlock[v] == lc.lf.header[l] {
        return false;
    }
    let j0 = f.vBlock[v];
    var j = 0;
    while j < f.vArgs[v].len() {
        let a = f.vArgs[v][j];
        if !lc.dom.dominates(fs, f.bPreds[j0][j]) {
            if !keptUnlessFired(lc, f, l, c, a, fs, depth + 1) { return false; }
        }
        j += 1;
    }
    true
}

// firstTrip sets t to the first t >= 0 for which q(base + step*t, k)
// holds.
fn firstTrip(int q0, int a0, int b0, int k0, ref int t) : bool {
    t = 0;
    var q = q0;
    var a = a0;
    var b = b0;
    var k = k0;
    if !smallInt(k) { return false; }
    if q == ir.PRED_SLE {
        q = ir.PRED_SLT;
        k = k + 1;
    } else if q == ir.PRED_SGE {
        q = ir.PRED_SGT;
        k = k - 1;
    }
    if q == ir.PRED_SGT { // a + b t > k  <=>  -a - b t < -k
        q = ir.PRED_SLT;
        a = -a;
        b = -b;
        k = -k;
    }
    if q == ir.PRED_EQ {
        let d = k - a;
        if d % b != 0 || d / b < 0 { return false; }
        t = d / b;
        return true;
    }
    if q == ir.PRED_NE {
        if a != k { return true; }
        t = 1;
        return true;
    }
    if q == ir.PRED_SLT {
        if a < k { return true; }
        if b >= 0 { return false; } // never leaves
        let n = a - k + 1; // > 0: steps of -b needed
        t = (n + (-b) - 1) / (-b);
        return true;
    }
    false
}
