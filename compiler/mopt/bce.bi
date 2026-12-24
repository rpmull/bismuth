// bce: folds integer comparisons whose outcome is implied by dominating
// branch conditions, value ranges and induction over loop phis (a port of
// compiler/opt/bce.go). Its main target is the frontend's bounds checks
// ("ICmp uge i n -> panic"), which disappear when i is a loop induction
// variable bounded by n, but it also removes any other redundant
// comparison.
//
// The prover establishes that a relation "x pred y" holds at a block:
//   - facts: conditions of dominating If/Switch edges (And/Or/Not are
//     decomposed);
//   - constant ranges (constants, And masks, URem, LShr, ZExt, SExt, facts
//     against constants);
//   - unsigned from signed: x <u y if x <s y and x >=s 0;
//   - induction: a relation on a phi holds if it holds for every incoming
//     value on its edge (cyclic queries are assumed to hold, which is the
//     inductive hypothesis);
//   - x+1 >=s 0 if x >=s 0 and x <s z for some z (no overflow).
//
// Operands of facts are value ids, or (for a switch case's value, a
// constant that is not in the function, as in Go) a handle <= -2 naming
// an entry of the prover's fake constants.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.sccp;
import mopt.loops;
import mopt.ssaupdate;

struct Fact {
    int p;
    int a;
    int b;
}

struct Prover {
    analysis.DomTree dom;
    List<bool> factsDone;
    List<List<Fact>> own;   // per block: the facts of the edge from its idom, if that edge dominates it
    List<int> up;           // per block: the nearest strict dominator with facts of its own, or -1
    util.IntMap inprog;
    int budget;
    List<List<int>> cmpUsers;   // value -> other operands it is compared with
    List<int> fakeType;
    List<int> fakeAux;
}

struct Range {
    int ulo;
    int uhi;
    int slo;
    int shi;
}

fn newProver(view ir.Func f) : Prover {
    let nb = f.numBlocks();
    let nv = f.numValues();
    var pr = Prover {
        dom: analysis.dominators(f), factsDone: util.bools(nb, false), own: List<List<Fact>>.withCapacity(nb), up: util.ints(nb, -1),
        inprog: util.IntMap.new(), budget: 0, cmpUsers: List<List<int>>.withCapacity(nv), fakeType: List<int>(), fakeAux: List<int>(),
    };
    var i = 0;
    while i < nb {
        ref pr.own.push(List<Fact>());
        i += 1;
    }
    i = 0;
    while i < nv {
        ref pr.cmpUsers.push(List<int>());
        i += 1;
    }
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ICMP {
                let a0 = f.vArgs[v][0];
                let a1 = f.vArgs[v][1];
                ref pr.cmpUsers[a0].push(a1);
                ref pr.cmpUsers[a1].push(a0);
            }
        }
    }
    pr
}

// ---------------------------------------------------------------- operand handles

fn hOp(view Prover pr, view ir.Func f, int v) : int {
    if v >= 0 { return f.vOp[v]; }
    ir.OP_CONST
}

fn hType(view Prover pr, view ir.Func f, int v) : int {
    if v >= 0 { return f.vType[v]; }
    pr.fakeType[-2 - v]
}

// hBits is the canonical bits of a constant operand.
fn hBits(view Prover pr, view ir.Func f, int v) : int {
    if v >= 0 { return eval.constBits(f, v); }
    eval.mask(pr.fakeType[-2 - v], pr.fakeAux[-2 - v])
}

fn cmpUsersOf(view Prover pr, int v) : List<int> {
    if v < 0 || v >= pr.cmpUsers.len() { return List<int>(); }
    pr.cmpUsers[v]
}

fn dominates(view Prover pr, int a, int b) : bool {
    if a < 0 || b < 0 { return false; }
    pr.dom.dominates(a, b)
}

fn relKey(int p, int x, int y) : int { (p * 536870912 + x) * 536870912 + (y + 1) }

fn inProg(view Prover pr, int key) : bool { pr.inprog.get(key) == 1 }

// ---------------------------------------------------------------- facts

// addCond appends the facts implied by cond == truth.
fn addCond(view ir.Func f, ref List<Fact> out, int cond, bool truth, int depth) {
    if depth > 4 { return; }
    let op = f.vOp[cond];
    if op == ir.OP_ICMP {
        var p = f.vAuxInt[cond];
        if !truth { p = ir.inverted(p); }
        ref out.push(Fact { p: p, a: f.vArgs[cond][0], b: f.vArgs[cond][1] });
    } else if op == ir.OP_NOT {
        addCond(f, ref out, f.vArgs[cond][0], !truth, depth + 1);
    } else if op == ir.OP_AND {
        if truth && f.vType[cond] == ir.I1 {
            addCond(f, ref out, f.vArgs[cond][0], true, depth + 1);
            addCond(f, ref out, f.vArgs[cond][1], true, depth + 1);
        }
    } else if op == ir.OP_OR {
        if !truth && f.vType[cond] == ir.I1 {
            addCond(f, ref out, f.vArgs[cond][0], false, depth + 1);
            addCond(f, ref out, f.vArgs[cond][1], false, depth + 1);
        }
    }
}

// edgeFacts returns the facts known on edge p -> p.Succs[k].
fn edgeFacts(ref Prover pr, view ir.Func f, int p, int k) : List<Fact> {
    var out = List<Fact>();
    let kind = f.bKind[p];
    if kind == ir.BLOCK_IF {
        if f.bSuccs[p][0] == f.bSuccs[p][1] { return out; }
        addCond(f, ref out, f.bControls[p][0], k == 0, 0);
        return out;
    }
    if kind == ir.BLOCK_SWITCH {
        let s = f.bSuccs[p][k];
        var i = 0;
        while i < f.bSuccs[p].len() {
            if f.bSuccs[p][i] == s && i != k { return out; }
            i += 1;
        }
        if k < f.bSwitchVals[p].len() {
            let c = f.bControls[p][0];
            ref pr.fakeType.push(f.vType[c]);
            ref pr.fakeAux.push(f.bSwitchVals[p][k]);
            let kc = -1 - pr.fakeType.len();
            ref out.push(Fact { p: ir.PRED_EQ, a: c, b: kc });
        }
    }
    out
}

// edgeDominates reports whether every path into s comes through p -> s
// (other preds of s are back edges dominated by s).
fn edgeDominates(view Prover pr, view ir.Func f, int p, int s) : bool {
    var n = 0;
    for q in f.bPreds[s] {
        if q == p {
            n += 1;
        } else if !dominates(pr, s, q) {
            return false;
        }
    }
    n == 1
}

// ensureFacts sets own and up for b and its dominators. The facts known
// at b are those of the edges into b's dominators (b included) that every
// path to them takes: own[b], then own[up[b]], own[up[up[b]]] and so on.
fn ensureFacts(ref Prover pr, view ir.Func f, int b) {
    if pr.factsDone[b] { return; }
    var todo = List<int>();
    var x = b;
    while x != -1 && !pr.factsDone[x] {
        ref todo.push(x);
        x = pr.dom.idomOf(x);
    }
    var i = todo.len() - 1;
    while i >= 0 {
        let y = todo[i];
        let p = pr.dom.idomOf(y);
        if p != -1 {
            var fs = List<Fact>();
            if edgeDominates(pr, f, p, y) {
                var k = 0;
                while k < f.bSuccs[p].len() {
                    if f.bSuccs[p][k] == y {
                        let ef = edgeFacts(ref pr, f, p, k);
                        for fc in ef { ref fs.push(fc); }
                    }
                    k += 1;
                }
            }
            pr.own[y] = mem.take(fs);
            pr.up[y] = pr.own[p].len() > 0 ? p : pr.up[p];
        }
        pr.factsDone[y] = true;
        i -= 1;
    }
}

// factsFrom is the first block of b's chain of facts (b, or up[b]), or -1.
fn factsFrom(ref Prover pr, view ir.Func f, int b) : int {
    ensureFacts(ref pr, f, b);
    pr.own[b].len() > 0 ? b : pr.up[b]
}

fn predImplies(int q, int p) : bool {
    if q == p { return true; }
    if q == ir.PRED_EQ { return p == ir.PRED_SLE || p == ir.PRED_SGE || p == ir.PRED_ULE || p == ir.PRED_UGE; }
    if q == ir.PRED_SLT { return p == ir.PRED_SLE || p == ir.PRED_NE; }
    if q == ir.PRED_SGT { return p == ir.PRED_SGE || p == ir.PRED_NE; }
    if q == ir.PRED_ULT { return p == ir.PRED_ULE || p == ir.PRED_NE; }
    if q == ir.PRED_UGT { return p == ir.PRED_UGE || p == ir.PRED_NE; }
    false
}

fn sameVal(view Prover pr, view ir.Func f, int a, int b) : bool {
    if a == b { return true; }
    let ta = hType(pr, f, a);
    if hOp(pr, f, a) == ir.OP_CONST && hOp(pr, f, b) == ir.OP_CONST && ta == hType(pr, f, b) && ir.isInt(ta) {
        return hBits(pr, f, a) == hBits(pr, f, b);
    }
    false
}

// ---------------------------------------------------------------- ranges

fn fullRange(int t) : Range { Range { ulo: 0, uhi: eval.maxUnsigned(t), slo: eval.minSigned(t), shi: eval.maxSigned(t) } }

fn exactRange(int t, int x) : Range {
    let s = eval.signed(t, x);
    Range { ulo: x, uhi: x, slo: s, shi: s }
}

fn narrowU(ref Range r, int lo, int hi) {
    if eval.ugt(lo, r.ulo) { r.ulo = lo; }
    if eval.ult(hi, r.uhi) { r.uhi = hi; }
}

fn narrowS(ref Range r, int lo, int hi) {
    if lo > r.slo { r.slo = lo; }
    if hi < r.shi { r.shi = hi; }
}

fn minU(int a, int b) : int { if eval.ult(a, b) { a } else { b } }
fn maxU(int a, int b) : int { if eval.ugt(a, b) { a } else { b } }
fn minS(int a, int b) : int { if a < b { a } else { b } }
fn maxS(int a, int b) : int { if a > b { a } else { b } }

// applyFacts narrows r with facts comparing v against constants.
fn applyFacts(view Prover pr, view ir.Func f, ref Range r, int v, int t, view List<Fact> fs) {
    for fc in fs {
        var p = fc.p;
        var a = fc.a;
        var c = fc.b;
        if !sameVal(pr, f, a, v) {
            if sameVal(pr, f, c, v) {
                p = ir.swapped(p);
                let tmp = a;
                a = c;
                c = tmp;
            } else {
                continue;
            }
        }
        if hOp(pr, f, c) != ir.OP_CONST || hType(pr, f, c) != t { continue; }
        let k = hBits(pr, f, c);
        let sk = eval.signed(t, k);
        if p == ir.PRED_EQ {
            narrowU(ref r, k, k);
            narrowS(ref r, sk, sk);
        } else if p == ir.PRED_ULT {
            if k != 0 { narrowU(ref r, 0, k - 1); }
        } else if p == ir.PRED_ULE {
            narrowU(ref r, 0, k);
        } else if p == ir.PRED_UGT {
            if eval.ult(k, eval.maxUnsigned(t)) { narrowU(ref r, k + 1, eval.maxUnsigned(t)); }
        } else if p == ir.PRED_UGE {
            narrowU(ref r, k, eval.maxUnsigned(t));
        } else if p == ir.PRED_SLT {
            if sk > eval.minSigned(t) { narrowS(ref r, eval.minSigned(t), sk - 1); }
        } else if p == ir.PRED_SLE {
            narrowS(ref r, eval.minSigned(t), sk);
        } else if p == ir.PRED_SGT {
            if sk < eval.maxSigned(t) { narrowS(ref r, sk + 1, eval.maxSigned(t)); }
        } else if p == ir.PRED_SGE {
            narrowS(ref r, sk, eval.maxSigned(t));
        }
    }
}

// rangeOf computes a conservative range of v at b.
fn rangeOf(ref Prover pr, view ir.Func f, int b, int v, view List<Fact> extra, int depth) : Range {
    let t = hType(pr, f, v);
    if hOp(pr, f, v) == ir.OP_CONST { return exactRange(t, hBits(pr, f, v)); }
    var r = fullRange(t);
    if depth > 6 { return r; }
    let op = f.vOp[v];
    if op == ir.OP_AND {
        let y = f.vArgs[v][1];
        if f.vOp[y] == ir.OP_CONST {
            let c = eval.constBits(f, y);
            narrowU(ref r, 0, c);
            if eval.signed(t, c) >= 0 { narrowS(ref r, 0, eval.signed(t, c)); }
        } else {
            // x & y <=u min(x, y); non-negative if either operand is
            let a = rangeOf(ref pr, f, b, f.vArgs[v][0], extra, depth + 1);
            let c = rangeOf(ref pr, f, b, y, extra, depth + 1);
            narrowU(ref r, 0, minU(a.uhi, c.uhi));
            if a.slo >= 0 { narrowS(ref r, 0, a.shi); }
            if c.slo >= 0 { narrowS(ref r, 0, c.shi); }
        }
    } else if op == ir.OP_UREM {
        let yr = rangeOf(ref pr, f, b, f.vArgs[v][1], extra, depth + 1);
        if yr.uhi != 0 {
            narrowU(ref r, 0, yr.uhi - 1);
            if yr.uhi - 1 >= 0 && eval.ule(yr.uhi - 1, eval.maxSigned(t)) { narrowS(ref r, 0, yr.uhi - 1); }
        }
    } else if op == ir.OP_LSHR {
        let y = f.vArgs[v][1];
        if f.vOp[y] == ir.OP_CONST {
            let c = eval.constBits(f, y);
            let sh = eval.urem(c, ir.bits(t));
            if sh != 0 {
                let m = eval.lshr(eval.maxUnsigned(t), sh);
                narrowU(ref r, 0, m);
                narrowS(ref r, 0, m);
            }
        }
    } else if op == ir.OP_ZEXT {
        let st = f.vType[f.vArgs[v][0]];
        if ir.size(st) < ir.size(t) || st == ir.I1 {
            let sr = rangeOf(ref pr, f, b, f.vArgs[v][0], extra, depth + 1);
            narrowU(ref r, sr.ulo, sr.uhi);
            narrowS(ref r, sr.ulo, sr.uhi);
        }
    } else if op == ir.OP_SEXT {
        let st = f.vType[f.vArgs[v][0]];
        if st != ir.I1 {
            let sr = rangeOf(ref pr, f, b, f.vArgs[v][0], extra, depth + 1);
            narrowS(ref r, sr.slo, sr.shi);
            if sr.slo >= 0 { narrowU(ref r, sr.slo, sr.shi); }
        }
    } else if op == ir.OP_SELECT {
        let a = rangeOf(ref pr, f, b, f.vArgs[v][1], extra, depth + 1);
        let c = rangeOf(ref pr, f, b, f.vArgs[v][2], extra, depth + 1);
        narrowU(ref r, minU(a.ulo, c.ulo), maxU(a.uhi, c.uhi));
        narrowS(ref r, minS(a.slo, c.slo), maxS(a.shi, c.shi));
    }
    // facts against constants
    var fx = factsFrom(ref pr, f, b);
    while fx != -1 {
        applyFacts(pr, f, ref r, v, t, pr.own[fx]);
        fx = pr.up[fx];
    }
    applyFacts(pr, f, ref r, v, t, extra);
    // signed non-negative ranges are also unsigned ranges and vice versa
    if r.slo >= 0 { narrowU(ref r, r.slo, r.shi); }
    if eval.ule(r.uhi, eval.maxSigned(t)) { narrowS(ref r, r.ulo, r.uhi); }
    r
}

// ---------------------------------------------------------------- relations

fn checkFacts(view Prover pr, view ir.Func f, view List<Fact> fs, int p, int x, int y) : bool {
    for fc in fs {
        if sameVal(pr, f, fc.a, x) && sameVal(pr, f, fc.b, y) && predImplies(fc.p, p) { return true; }
        if sameVal(pr, f, fc.a, y) && sameVal(pr, f, fc.b, x) && predImplies(ir.swapped(fc.p), p) { return true; }
    }
    false
}

// holds tries to prove "x p y" at block b (with extra edge facts).
fn holds(ref Prover pr, view ir.Func f, int b, int p0, int x0, int y0, view List<Fact> extra, int depth) : bool {
    pr.budget -= 1;
    if pr.budget <= 0 || depth > 12 || !ir.isInt(f.vType[x0]) || f.vType[x0] != f.vType[y0] { return false; }
    var p = p0;
    var x = x0;
    var y = y0;
    // normalize > and >= to < and <=
    if p == ir.PRED_SGT || p == ir.PRED_SGE || p == ir.PRED_UGT || p == ir.PRED_UGE {
        p = ir.swapped(p);
        x = y0;
        y = x0;
    }
    let t = f.vType[x];
    if f.vOp[x] == ir.OP_CONST && f.vOp[y] == ir.OP_CONST { return eval.icmpBits(p, t, eval.constBits(f, x), eval.constBits(f, y)); }
    if sameVal(pr, f, x, y) { return p == ir.PRED_EQ || p == ir.PRED_SLE || p == ir.PRED_ULE; }
    if checkFacts(pr, f, extra, p, x, y) { return true; }
    var fx = factsFrom(ref pr, f, b);
    while fx != -1 {
        if checkFacts(pr, f, pr.own[fx], p, x, y) { return true; }
        fx = pr.up[fx];
    }
    // relational facts from the definition of x
    if (p == ir.PRED_ULT || p == ir.PRED_ULE) && f.vOp[x] == ir.OP_UREM && sameVal(pr, f, f.vArgs[x][1], y) {
        return true; // x % y < y (y == 0 is undefined)
    }
    if p == ir.PRED_ULE && f.vOp[x] == ir.OP_AND && (sameVal(pr, f, f.vArgs[x][0], y) || sameVal(pr, f, f.vArgs[x][1], y)) { return true; }
    let rx = rangeOf(ref pr, f, b, x, extra, 0);
    let ry = rangeOf(ref pr, f, b, y, extra, 0);
    if p == ir.PRED_ULT {
        if eval.ult(rx.uhi, ry.ulo) { return true; }
    } else if p == ir.PRED_ULE {
        if eval.ule(rx.uhi, ry.ulo) { return true; }
    } else if p == ir.PRED_SLT {
        if rx.shi < ry.slo { return true; }
    } else if p == ir.PRED_SLE {
        if rx.shi <= ry.slo { return true; }
    } else if p == ir.PRED_NE {
        if eval.ult(rx.uhi, ry.ulo) || eval.ult(ry.uhi, rx.ulo) { return true; }
    }
    // unsigned from signed with non-negative x
    if p == ir.PRED_ULT || p == ir.PRED_ULE {
        var sp = ir.PRED_SLT;
        if p == ir.PRED_ULE { sp = ir.PRED_SLE; }
        if holds(ref pr, f, b, sp, x, y, extra, depth + 1) && nonNeg(ref pr, f, b, x, extra, depth + 1) { return true; }
    }
    // induction over phis
    if phiInduction(ref pr, f, b, p, x, y, extra, depth) { return true; }
    false
}

// available reports whether y can be referenced at the start of block X.
fn available(view Prover pr, view ir.Func f, int y, int bx) : bool {
    if f.vOp[y] == ir.OP_CONST || f.vBlock[y] < 0 { return true; }
    f.vBlock[y] != bx && dominates(pr, f.vBlock[y], bx)
}

fn tryInduction(ref Prover pr, view ir.Func f, int b, int p, int x, int y, int depth) : bool {
    if f.vOp[x] != ir.OP_PHI || !available(pr, f, y, f.vBlock[x]) || !dominates(pr, f.vBlock[x], b) { return false; }
    let key = relKey(p, x, y);
    if inProg(pr, key) { return true; } // inductive hypothesis
    ref pr.inprog.put(key, 1);
    let bx = f.vBlock[x];
    var j = 0;
    while j < f.vArgs[x].len() {
        let a = f.vArgs[x][j];
        let pp = f.bPreds[bx][j];
        let k = cfg.edgeOfPred(f, bx, j);
        let ef = edgeFacts(ref pr, f, pp, k);
        if !holds(ref pr, f, pp, p, a, y, ef, depth + 1) {
            ref pr.inprog.put(key, 0);
            return false;
        }
        j += 1;
    }
    ref pr.inprog.put(key, 0);
    true
}

fn phiInduction(ref Prover pr, view ir.Func f, int b, int p, int x, int y, view List<Fact> extra, int depth) : bool {
    if tryInduction(ref pr, f, b, p, x, y, depth) { return true; }
    f.vOp[y] == ir.OP_PHI && tryInduction(ref pr, f, b, ir.swapped(p), y, x, depth)
}

// nonNegByFacts tells if a fact in fs puts x at or above a value whose
// range is non-negative (x >= y, x > y, y <= x or y < x).
fn nonNegByFacts(ref Prover pr, view ir.Func f, int b, int x, view List<Fact> fs, view List<Fact> extra) : bool {
    for fc in fs {
        if sameVal(pr, f, fc.a, x) {
            if (fc.p == ir.PRED_SGE || fc.p == ir.PRED_SGT) && rangeOf(ref pr, f, b, fc.b, extra, 0).slo >= 0 { return true; }
        }
        if sameVal(pr, f, fc.b, x) {
            if (fc.p == ir.PRED_SLE || fc.p == ir.PRED_SLT) && rangeOf(ref pr, f, b, fc.a, extra, 0).slo >= 0 { return true; }
        }
    }
    false
}

// nonNeg proves x >=s 0 at b.
fn nonNeg(ref Prover pr, view ir.Func f, int b, int x, view List<Fact> extra, int depth) : bool {
    if depth > 12 || pr.budget <= 0 { return false; }
    pr.budget -= 1;
    if rangeOf(ref pr, f, b, x, extra, 0).slo >= 0 { return true; }
    let key = relKey(ir.PRED_SGE, x, -1);
    if f.vOp[x] == ir.OP_PHI && dominates(pr, f.vBlock[x], b) {
        if inProg(pr, key) { return true; }
        ref pr.inprog.put(key, 1);
        let bx = f.vBlock[x];
        var j = 0;
        while j < f.vArgs[x].len() {
            let a = f.vArgs[x][j];
            let pp = f.bPreds[bx][j];
            let ef = edgeFacts(ref pr, f, pp, cfg.edgeOfPred(f, bx, j));
            if !nonNeg(ref pr, f, pp, a, ef, depth + 1) {
                ref pr.inprog.put(key, 0);
                return false;
            }
            j += 1;
        }
        ref pr.inprog.put(key, 0);
        return true;
    }
    // facts x >= 0 / x > -1 / 0 <= x
    if nonNegByFacts(ref pr, f, b, x, extra, extra) { return true; }
    var fx = factsFrom(ref pr, f, b);
    while fx != -1 {
        let fs = pr.own[fx];
        if nonNegByFacts(ref pr, f, b, x, fs, extra) { return true; }
        fx = pr.up[fx];
    }
    let op = f.vOp[x];
    // x = a + c or a * c with a, c >= 0 and small enough not to overflow
    if (op == ir.OP_ADD || op == ir.OP_MUL) && !(op == ir.OP_ADD && isC1(f, f.vArgs[x][1])) {
        let a = f.vArgs[x][0];
        let c = f.vArgs[x][1];
        if nonNeg(ref pr, f, b, a, extra, depth + 1) && nonNeg(ref pr, f, b, c, extra, depth + 1) {
            var ha = 0;
            var hc = 0;
            let ok1 = upperS(ref pr, f, b, a, extra, depth + 1, ref ha);
            let ok2 = upperS(ref pr, f, b, c, extra, depth + 1, ref hc);
            let max = eval.maxSigned(f.vType[x]);
            if ok1 && ok2 {
                if op == ir.OP_ADD && ha <= max - hc { return true; }
                if op == ir.OP_MUL && (hc == 0 || ha <= max / hc) { return true; }
            }
        }
    }
    // x = a + 1 with a >= 0 and a <s z for some z (cannot overflow)
    if op == ir.OP_ADD && isC1(f, f.vArgs[x][1]) {
        let a = f.vArgs[x][0];
        if !nonNeg(ref pr, f, b, a, extra, depth + 1) { return false; }
        var cands = cmpUsersOf(pr, a);
        for z in cmpUsersOf(pr, x) { ref cands.push(z); }
        for z in cands {
            if f.vType[z] == f.vType[a] && z != a && z != x && holds(ref pr, f, b, ir.PRED_SLT, a, z, extra, depth + 1) { return true; }
        }
    }
    false
}

fn isC1(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && eval.constBits(f, v) == eval.mask(f.vType[v], 1) }

// upperS finds a bound h with x <=s h at b: from x's range, or from a
// value x is compared with somewhere whose range is bounded.
fn upperS(ref Prover pr, view ir.Func f, int b, int x, view List<Fact> extra, int depth, ref int best) : bool {
    let t = f.vType[x];
    let max = eval.maxSigned(t);
    best = rangeOf(ref pr, f, b, x, extra, 0).shi;
    if best < max || depth > 12 { return best < max; }
    for z in cmpUsersOf(pr, x) {
        if f.vType[z] != t || z == x || pr.budget <= 0 { continue; }
        let zr = rangeOf(ref pr, f, b, z, extra, 0);
        if zr.shi == max || zr.shi - 1 >= best { continue; }
        if holds(ref pr, f, b, ir.PRED_SLT, x, z, extra, depth + 1) { best = zr.shi - 1; }
    }
    best < max
}

// ---------------------------------------------------------------- the pass

fn b2i(bool b) : int { if b { 1 } else { 0 } }

// bcePass folds provably constant integer comparisons (see above).
fn bcePass(view opt.Ctx c, ref ir.Func f) : bool {
    cfg.removeUnreachable(ref f);
    opt.copyElim(ref f);
    var pr = newProver(f);
    var changed = false;
    let none = List<Fact>();
    let bs0 = f.blocks;
    for b in bs0 {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_ICMP || f.vUses[v] == 0 { continue; }
            let p = f.vAuxInt[v];
            let x = f.vArgs[v][0];
            let y = f.vArgs[v][1];
            if f.vOp[x] == ir.OP_CONST && f.vOp[y] == ir.OP_CONST { continue; }
            var ti = 0;
            while ti < 2 {
                let truth = ti == 0;
                var q = p;
                if !truth { q = ir.inverted(p); }
                pr.budget = 3000;
                pr.inprog = util.IntMap.new();
                if holds(ref pr, f, b, q, x, y, none, 0) {
                    ref f.becomeConst(v, b2i(truth));
                    changed = true;
                    break;
                }
                ti += 1;
            }
        }
    }
    // branch conditions decided at the branching block (the compare may be
    // defined earlier, where less is known)
    let bs = f.blocks;
    let byCond = branchesByCond(f);
    for b in bs {
        if f.bKind[b] != ir.BLOCK_IF { continue; }
        let ctl = f.bControls[b][0];
        if f.vOp[ctl] == ir.OP_CONST { continue; }
        var val = false;
        if condKnown(pr, f, b, ctl, byCond, ref val) {
            let k = ref f.constIntValue(ir.I1, b2i(val));
            ref f.setControl(b, k);
            changed = true;
            continue;
        }
        if f.vOp[ctl] != ir.OP_ICMP || f.vBlock[ctl] == b { continue; }
        let p = f.vAuxInt[ctl];
        var ti = 0;
        while ti < 2 {
            let truth = ti == 0;
            var q = p;
            if !truth { q = ir.inverted(p); }
            pr.budget = 3000;
            pr.inprog = util.IntMap.new();
            if holds(ref pr, f, b, q, f.vArgs[ctl][0], f.vArgs[ctl][1], none, 0) {
                let k = ref f.constIntValue(ir.I1, b2i(truth));
                ref f.setControl(b, k);
                changed = true;
                break;
            }
            ti += 1;
        }
    }
    if changed {
        sccp.foldAll(ref f);
        opt.dce(ref f);
    }
    if versionLoops(c, ref f) { changed = true; }
    changed
}

// stripNot is c without its Not ops; neg tells if there was an odd number.
fn stripNot(view ir.Func f, int c, ref bool neg) : int {
    var x = c;
    neg = false;
    while f.vOp[x] == ir.OP_NOT {
        x = f.vArgs[x][0];
        neg = !neg;
    }
    x
}

// branchesByCond lists, for each value, the If blocks whose control is
// that value (under Not ops).
fn branchesByCond(view ir.Func f) : List<List<int>> {
    var out = List<List<int>>.withCapacity(f.numValues());
    var i = 0;
    while i < f.numValues() {
        ref out.push(List<int>());
        i += 1;
    }
    for p in f.blocks {
        if f.bKind[p] != ir.BLOCK_IF { continue; }
        var neg = false;
        let pc = stripNot(f, f.bControls[p][0], ref neg);
        ref out[pc].push(p);
    }
    out
}

// condKnown reports whether the i1 value c is decided at block b by a
// dominating edge that branched on c (or on Not c); val is its value.
// byCond is branchesByCond of f (an If block whose control changed since
// is checked again). Two such edges cannot disagree: both are on every
// path to b.
fn condKnown(view Prover pr, view ir.Func f, int b, int c, view List<List<int>> byCond, ref bool val) : bool {
    val = false;
    var cneg = false;
    let cc = stripNot(f, c, ref cneg);
    if cc >= byCond.len() { return false; }
    for p in byCond[cc] {
        if p == b || f.bKind[p] != ir.BLOCK_IF || f.bSuccs[p][0] == f.bSuccs[p][1] || !dominates(pr, p, b) { continue; }
        var neg = false;
        if stripNot(f, f.bControls[p][0], ref neg) != cc { continue; }
        var k = 0;
        while k < f.bSuccs[p].len() {
            let s = f.bSuccs[p][k];
            if dominates(pr, s, b) && edgeDominates(pr, f, p, s) {
                val = ((k == 0) != neg) != cneg;
                return true;
            }
            k += 1;
        }
    }
    false
}

// ---------------------------------------------------------------- loop versioning
//
// versionLoops removes the bounds checks the prover cannot decide from
// small innermost counted loops by versioning them. In a loop whose
// induction variable iv starts at `start` and steps by a constant s while
// it stays below (above) a loop-invariant bound, a check "x <u n" (x >=u
// n -> panic) whose index changes by a constant on every iteration (x is
// built from basic induction variables, constants and loop-invariant
// values with +, -, and * and << by constants) and whose n is
// loop-invariant holds on every iteration if it holds for the first and
// the last index. The preheader tests that, and enters a copy of the loop
// with those checks folded away when it passes, or the unchanged loop
// (which panics at the same iteration, after the same side effects) when
// it does not:
//
//	ph:   ... ; If (every check holds) -> fast, slow
//	fast: Plain -> copy of the loop without the checks
//	slow: Plain -> the original loop
//
// The iterations. With s > 0 and the loop staying while X <= hi (X is iv
// or iv+s, hi = bound-1 for <, bound for <=), iv starts at `start` and
// every later iteration's iv is at most hi (X = iv+s) or hi+s (X = iv: the
// test passed on the previous iteration's iv); a check that the test on
// iv dominates in its own iteration sees at most hi. So a check runs with
// iv in [start, max(start, hi')], on iterations t = 0..span/s, also for
// loops that run once or not at all. Decreasing loops are the mirror
// image. Guards keep the span below 2^40 and iv within [-2^62, 2^62], so
// iv+s does not wrap (an unsigned exit test also needs 0 <= bound).
//
// The index. A basic induction variable p (a header phi adding a constant
// sp on the back edge) is p0 + sp*t on iteration t, modulo 2^64, so x is
// x0 + m*t for a constant slope m (|m| <= 2^20): x0 and x(last) come from
// x's expression with every such p replaced by p0 and by p0 + sp*last.
// For m >= 0, 0 <= m*t <= m*last < 2^60, so if x0 <=u x(last) (the
// unsigned sum does not wrap) every index lies in [x0, x(last)] unsigned
// and x(last) <u n proves the check on every iteration.
//
// Checks of versioned loops are marked (VERSIONED in the compare's Aux2)
// so the slow loop is not versioned again; loops whose checks the prover
// removes are never versioned. Versioning runs in the last per-function
// stage (Ctx.versionLoops), and never at -Os.

const VERSIONED = 1;
const VER_MAX_LOOP = 64;
const VER_MAX_LOOP_O3 = 128;
const VER_BUDGET = 256;
const VER_BUDGET_O3 = 768;
const VER_MAX_CHECKS = 8;
const VER_MAX_SLOPE = 1048576;
const VER_LIM = 4611686018427387904;
const VER_MAX_SPAN = 1099511627776;

// VIv is a loop's counted induction variable: iv starts at start and
// steps by step; the loop stays while X pred bound (X is iv, or iv+step
// when onNext), tested in block exitB, whose in-loop successor is stay.
struct VIv {
    int iv;
    int step;
    int start;
    int bound;
    int pred;
    bool onNext;
    int exitB;
    int stay;
}

// VCheck is a bounds check of a loop to version: the compare cmp is
// okTruth when x <u n (x <=u n when le) holds; x changes by slope on
// every iteration.
struct VCheck {
    int cmp;
    int x;
    int n;
    bool le;
    bool okTruth;
    int slope;
    bool inIter;
}

// VRange holds the number of the last iteration a check can run on and
// its guard, as preheader values: [0] for checks that may run before
// their iteration's exit test on iv, [1] for checks after it.
struct VRange {
    List<bool> done;
    List<int> trips;
    List<int> guard;
}

fn versionLoops(view opt.Ctx c, ref ir.Func f) : bool {
    if !c.versionLoops || c.size { return false; }
    var maxLoop = VER_MAX_LOOP;
    var budget = VER_BUDGET;
    if c.level >= 3 {
        maxLoop = VER_MAX_LOOP_O3;
        budget = VER_BUDGET_O3;
    }
    if !hasUnmarkedChecks(f) { return false; }
    var changed = false;
    var iter = 0;
    while iter < 16 {
        let lc = loops.newLoopCtx(ref f);
        var did = false;
        var l = 0;
        while l < lc.lf.count() {
            if lc.lf.children[l].len() == 0 && versionLoop(ref f, lc, l, maxLoop, ref budget) {
                did = true;
                break;
            }
            l += 1;
        }
        if !did { break; }
        changed = true;
        iter += 1;
    }
    if changed {
        cfg.simplifyPhis(ref f);
        sccp.foldAll(ref f);
        opt.dce(ref f);
    }
    changed
}

// hasUnmarkedChecks reports whether f has a bounds check (an If on a
// compare with a successor that panics) of no versioned loop.
fn hasUnmarkedChecks(view ir.Func f) : bool {
    for b in f.blocks {
        if f.bKind[b] != ir.BLOCK_IF { continue; }
        let c = f.bControls[b][0];
        if f.vOp[c] != ir.OP_ICMP || f.vAux2[c] == VERSIONED { continue; }
        for s in f.bSuccs[b] {
            if panics(f, s) { return true; }
        }
    }
    false
}

// isInv reports whether v is invariant in loop l (a constant, or defined
// outside it).
fn isInv(view ir.Func f, view analysis.LoopForest lf, int l, int v) : bool {
    f.vOp[v] == ir.OP_CONST || !loops.definedIn(f, lf, l, v)
}

// checkBad returns the successor index of b's panic edge if b ends a
// bounds check of loop l (an If on a compare with a successor outside l
// that panics), or -1.
fn checkBad(view ir.Func f, view analysis.LoopForest lf, int l, int b) : int {
    if f.bKind[b] != ir.BLOCK_IF || f.bSuccs[b][0] == f.bSuccs[b][1] { return -1; }
    if f.vOp[f.bControls[b][0]] != ir.OP_ICMP { return -1; }
    var k = 0;
    while k < 2 {
        let s = f.bSuccs[b][k];
        if !lf.contains(l, s) && panics(f, s) { return k; }
        k += 1;
    }
    -1
}

// panics reports whether block b ends in Unreachable, or leads there
// through a few Plain blocks (such as a loop's dedicated exit block).
fn panics(view ir.Func f, int b) : bool {
    var x = b;
    var n = 0;
    while n < 4 {
        if f.bKind[x] == ir.BLOCK_UNREACHABLE { return true; }
        if f.bKind[x] != ir.BLOCK_PLAIN { return false; }
        x = f.bSuccs[x][0];
        n += 1;
    }
    false
}

// VLoop names loop l, its header and the header's predecessor indexes.
struct VLoop {
    int l;
    int h;
    int phIdx;
    int latIdx;
}

// ivStep reports whether p is a basic induction variable of the loop (a
// header phi that adds a constant on the back edge) and stores the
// constant in sp.
fn ivStep(view ir.Func f, view VLoop lp, int p, ref int sp) : bool {
    sp = 0;
    if f.vOp[p] != ir.OP_PHI || f.vBlock[p] != lp.h || f.vArgs[p].len() != 2 { return false; }
    let next = f.vArgs[p][lp.latIdx];
    if f.vOp[next] != ir.OP_ADD { return false; }
    var k = -1;
    if f.vArgs[next][0] == p {
        k = f.vArgs[next][1];
    } else if f.vArgs[next][1] == p {
        k = f.vArgs[next][0];
    }
    if k < 0 || f.vOp[k] != ir.OP_CONST { return false; }
    sp = f.constInt(k);
    sp <= VER_MAX_SLOPE && sp >= -VER_MAX_SLOPE
}

// affSlope reports whether x changes by a constant on every iteration of
// the loop (it is built with Add, Sub, Neg, and Mul and Shl by constants
// from basic induction variables, constants and values defined outside
// the loop) and stores that slope in sc.
fn affSlope(view ir.Func f, view analysis.LoopForest lf, view VLoop lp, int x, int depth, ref int sc) : bool {
    sc = 0;
    if isInv(f, lf, lp.l, x) { return f.vType[x] == ir.I64; }
    if f.vType[x] != ir.I64 || depth > 8 { return false; }
    let op = f.vOp[x];
    if op == ir.OP_PHI { return ivStep(f, lp, x, ref sc); }
    var a = 0;
    var b = 0;
    if op == ir.OP_NEG {
        if !affSlope(f, lf, lp, f.vArgs[x][0], depth + 1, ref a) { return false; }
        sc = 0 - a;
        return true;
    }
    if op != ir.OP_ADD && op != ir.OP_SUB && op != ir.OP_MUL && op != ir.OP_SHL { return false; }
    let x0 = f.vArgs[x][0];
    let x1 = f.vArgs[x][1];
    if op == ir.OP_SHL {
        if f.vOp[x1] != ir.OP_CONST { return false; }
        let k = eval.constBits(f, x1);
        if k < 0 || k > 16 || !affSlope(f, lf, lp, x0, depth + 1, ref a) { return false; }
        sc = a * (1 << k);
    } else if op == ir.OP_MUL {
        if !affSlope(f, lf, lp, x0, depth + 1, ref a) || !affSlope(f, lf, lp, x1, depth + 1, ref b) { return false; }
        if a == 0 && b == 0 { return true; }
        var k = 0;
        if a == 0 && f.vOp[x0] == ir.OP_CONST {
            k = f.constInt(x0);
            a = b;
        } else if b == 0 && f.vOp[x1] == ir.OP_CONST {
            k = f.constInt(x1);
        } else {
            return false;
        }
        if k > VER_MAX_SLOPE || k < -VER_MAX_SLOPE { return false; }
        sc = a * k;
    } else {
        if !affSlope(f, lf, lp, x0, depth + 1, ref a) || !affSlope(f, lf, lp, x1, depth + 1, ref b) { return false; }
        if op == ir.OP_ADD { sc = a + b; } else { sc = a - b; }
    }
    sc <= VER_MAX_SLOPE && sc >= -VER_MAX_SLOPE
}

// findIV finds the loop's counted induction variable from the exit test
// of its latch or header.
fn findIV(view ir.Func f, view analysis.LoopForest lf, view VLoop lp, int lat, ref VIv out) : bool {
    var ci = 0;
    while ci < 2 {
        let e = if ci == 0 { lat } else { lp.h };
        ci += 1;
        if ci == 2 && e == lat { break; }
        if f.bKind[e] != ir.BLOCK_IF || f.bSuccs[e][0] == f.bSuccs[e][1] { continue; }
        var stayIdx = -1;
        let in0 = lf.contains(lp.l, f.bSuccs[e][0]);
        let in1 = lf.contains(lp.l, f.bSuccs[e][1]);
        if in0 && !in1 { stayIdx = 0; }
        if in1 && !in0 { stayIdx = 1; }
        if stayIdx < 0 || panics(f, f.bSuccs[e][1 - stayIdx]) { continue; }
        let c = f.bControls[e][0];
        if f.vOp[c] != ir.OP_ICMP { continue; }
        var p = f.vAuxInt[c];
        if stayIdx == 1 { p = ir.inverted(p); }
        var side = 0;
        while side < 2 {
            let x = f.vArgs[c][side];
            let b = f.vArgs[c][1 - side];
            let q = if side == 0 { p } else { ir.swapped(p) };
            if ivFrom(f, lf, lp, x, b, q, ref out) {
                out.exitB = e;
                out.stay = f.bSuccs[e][stayIdx];
                return true;
            }
            side += 1;
        }
    }
    false
}

// ivFrom recognizes "x q b" as the stay condition of a counted loop: x
// is a basic induction variable or its next value, b is invariant.
fn ivFrom(view ir.Func f, view analysis.LoopForest lf, view VLoop lp, int x, int b, int q, ref VIv out) : bool {
    if f.vType[x] != ir.I64 || !isInv(f, lf, lp.l, b) { return false; }
    var iv = -1;
    var onNext = false;
    if f.vOp[x] == ir.OP_PHI {
        iv = x;
    } else if f.vOp[x] == ir.OP_ADD {
        for a in f.vArgs[x] {
            if f.vOp[a] == ir.OP_PHI && f.vBlock[a] == lp.h && f.vArgs[a].len() == 2 && f.vArgs[a][lp.latIdx] == x { iv = a; }
        }
        onNext = true;
    }
    var s = 0;
    if iv < 0 || !ivStep(f, lp, iv, ref s) || s == 0 { return false; }
    if s > 0 {
        if q != ir.PRED_SLT && q != ir.PRED_SLE && q != ir.PRED_ULT && q != ir.PRED_ULE { return false; }
    } else if q != ir.PRED_SGT && q != ir.PRED_SGE {
        return false;
    }
    out = VIv { iv: iv, step: s, start: f.vArgs[iv][lp.phIdx], bound: b, pred: q, onNext: onNext, exitB: -1, stay: -1 };
    true
}

// ---------------------------------------------------------------- preheader code

fn kOf(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST }

// emit2 appends "op x y" to block b, folding constants and identities.
fn emit2(ref ir.Func f, int b, int op, int t, int aux, int x, int y) : int {
    let kx = kOf(f, x);
    let ky = kOf(f, y);
    if kx && ky {
        var as = List<int>();
        ref as.push(eval.constBits(f, x));
        ref as.push(eval.constBits(f, y));
        var r = 0;
        if eval.fold(op, t, f.vType[x], aux, as, ref r) { return ref eval.constOfBits(ref f, t, r); }
    }
    if op == ir.OP_ADD || op == ir.OP_SUB {
        if ky && eval.constBits(f, y) == 0 { return x; }
        if op == ir.OP_ADD && kx && eval.constBits(f, x) == 0 { return y; }
    } else if op == ir.OP_MUL {
        if ky && eval.constBits(f, y) == 1 { return x; }
        if kx && eval.constBits(f, x) == 1 { return y; }
    } else if op == ir.OP_AND && t == ir.I1 {
        if ky { return if eval.constBits(f, y) == 1 { x } else { y }; }
        if kx { return if eval.constBits(f, x) == 1 { y } else { x }; }
    } else if op == ir.OP_ICMP {
        let p = aux;
        if x == y {
            let k = p == ir.PRED_EQ || p == ir.PRED_SLE || p == ir.PRED_SGE || p == ir.PRED_ULE || p == ir.PRED_UGE;
            return ref eval.constOfBits(ref f, ir.I1, eval.b2u(k));
        }
        // 0 <=u y, x >=u 0
        if (p == ir.PRED_ULE && kx && eval.constBits(f, x) == 0) || (p == ir.PRED_UGE && ky && eval.constBits(f, y) == 0) {
            return ref eval.constOfBits(ref f, ir.I1, 1);
        }
    }
    let v = ref f.append2(b, op, t, x, y);
    f.vAuxInt[v] = aux;
    v
}

fn kInt(ref ir.Func f, int x) : int { ref eval.constOfBits(ref f, ir.I64, x) }

// mat makes an invariant operand usable in the preheader (constants
// defined in the loop are copied to the entry block).
fn mat(ref ir.Func f, int v) : int {
    if kOf(f, v) { return ref eval.constOfBits(ref f, f.vType[v], eval.constBits(f, v)); }
    v
}

// smaxMin emits max(x, y) (min when isMin) of signed values.
fn smaxMin(ref ir.Func f, int b, int x, int y, bool isMin) : int {
    if x == y { return x; }
    let p = if isMin { ir.PRED_SLT } else { ir.PRED_SGT };
    let c = emit2(ref f, b, ir.OP_ICMP, ir.I1, p, x, y);
    if kOf(f, c) { return if eval.constBits(f, c) == 1 { x } else { y }; }
    ref f.append3(b, ir.OP_SELECT, ir.I64, c, x, y)
}

// inRange emits (v + 2^62) <u 2^63, that is -2^62 <= v < 2^62.
fn and2(ref ir.Func f, int b, int x, int y) : int { emit2(ref f, b, ir.OP_AND, ir.I1, 0, x, y) }

fn cmp2(ref ir.Func f, int b, int p, int x, int y) : int { emit2(ref f, b, ir.OP_ICMP, ir.I1, p, x, y) }

// safeK reports whether v is a constant within [-2^62+2^40, 2^62-2^40].
fn safeK(view ir.Func f, int v) : bool {
    if !kOf(f, v) { return false; }
    let x = f.constInt(v);
    x <= VER_LIM - VER_MAX_SPAN && x >= VER_MAX_SPAN - VER_LIM
}

// ivRange emits iv's bounds for checks of variant k (see VRange) into b.
// The bound adjusted by c (bound-1 for <, plus step for a test on iv
// that a check can run before) is checked not to wrap unless c is 0 or
// -1 (+1 going down), whose only wrap gives a span the guard rejects.
// The guard also keeps iv's bounds within [-2^62, 2^62] (implied by the
// span when the other end is a safe constant), so iv+step never wraps.
fn ivRange(ref ir.Func f, int b, view VIv v, int k, ref VRange r) {
    if r.done[k] { return; }
    r.done[k] = true;
    let start = mat(ref f, v.start);
    let bound = mat(ref f, v.bound);
    var g = kOf1(ref f);
    if v.pred == ir.PRED_ULT || v.pred == ir.PRED_ULE { g = cmp2(ref f, b, ir.PRED_SGE, bound, kInt(ref f, 0)); }
    var lo = start;
    var hi = start;
    var c = 0;
    if v.pred == ir.PRED_SLT || v.pred == ir.PRED_ULT { c = -1; }
    if v.pred == ir.PRED_SGT { c = 1; }
    if !v.onNext && k == 0 { c += v.step; }
    let adj = emit2(ref f, b, ir.OP_ADD, ir.I64, 0, bound, kInt(ref f, c));
    if v.step > 0 {
        if c > 0 { g = and2(ref f, b, g, cmp2(ref f, b, ir.PRED_SGE, adj, bound)); }
        hi = smaxMin(ref f, b, start, adj, false);
        if !safeK(f, lo) { g = and2(ref f, b, g, cmp2(ref f, b, ir.PRED_SLT, hi, kInt(ref f, VER_LIM))); }
    } else {
        if c < 0 { g = and2(ref f, b, g, cmp2(ref f, b, ir.PRED_SLE, adj, bound)); }
        lo = smaxMin(ref f, b, start, adj, true);
        if !safeK(f, hi) { g = and2(ref f, b, g, cmp2(ref f, b, ir.PRED_SGE, lo, kInt(ref f, 0 - VER_LIM))); }
    }
    let span = emit2(ref f, b, ir.OP_SUB, ir.I64, 0, hi, lo);
    g = and2(ref f, b, g, cmp2(ref f, b, ir.PRED_ULT, span, kInt(ref f, VER_MAX_SPAN)));
    // the last iteration's number: iv = start + step*t stays in [lo, hi]
    var as = v.step;
    if as < 0 { as = 0 - as; }
    var trips = span;
    if as > 1 {
        let sh = eval.isPow2(as);
        if sh >= 0 {
            trips = emit2(ref f, b, ir.OP_LSHR, ir.I64, 0, span, kInt(ref f, sh));
        } else {
            trips = emit2(ref f, b, ir.OP_UDIV, ir.I64, 0, span, kInt(ref f, as));
        }
    }
    r.trips[k] = trips;
    r.guard[k] = g;
}

fn kOf1(ref ir.Func f) : int { ref eval.constOfBits(ref f, ir.I1, 1) }

// subst emits x's value on iteration t into block b: on the first one
// when t is -1 (every basic induction variable p is its start value p0),
// else p is p0 + step*t (x is affine, see affSlope).
fn subst(ref ir.Func f, view analysis.LoopForest lf, view VLoop lp, int b, int t, int x) : int {
    if isInv(f, lf, lp.l, x) { return mat(ref f, x); }
    let op = f.vOp[x];
    if op == ir.OP_PHI {
        let p0 = mat(ref f, f.vArgs[x][lp.phIdx]);
        if t < 0 { return p0; }
        var sp = 0;
        ivStep(f, lp, x, ref sp);
        return emit2(ref f, b, ir.OP_ADD, ir.I64, 0, p0, emit2(ref f, b, ir.OP_MUL, ir.I64, 0, t, kInt(ref f, sp)));
    }
    let a = subst(ref f, lf, lp, b, t, f.vArgs[x][0]);
    if op == ir.OP_NEG { return emit2(ref f, b, ir.OP_SUB, ir.I64, 0, kInt(ref f, 0), a); }
    let c = subst(ref f, lf, lp, b, t, f.vArgs[x][1]);
    emit2(ref f, b, op, ir.I64, 0, a, c)
}

// ---------------------------------------------------------------- versioning one loop

fn versionLoop(ref ir.Func f, view loops.LoopCtx lc, int l, int maxLoop, ref int budget) : bool {
    let h = lc.lf.header[l];
    let ph = lc.lf.preheader(f, l);
    let lats = lc.lf.latches(f, l);
    if ph == -1 || lats.len() != 1 || h == f.entry() || f.bKind[ph] != ir.BLOCK_PLAIN { return false; }
    let size = loops.loopSize(f, lc.lf, l);
    if size > maxLoop || size > budget { return false; }
    let lblocks = lc.lf.blocks[l];
    // the loop's checks; loops with checks of an earlier versioning are done
    var nchecks = 0;
    for b in lblocks {
        if b != h {
            for p in f.bPreds[b] {
                if !lc.lf.contains(l, p) { return false; }
            }
        }
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ALLOCA { return false; }
        }
        if checkBad(f, lc.lf, l, b) >= 0 {
            if f.vAux2[f.bControls[b][0]] == VERSIONED { return false; }
            nchecks += 1;
        }
    }
    if nchecks == 0 { return false; }
    let lp = VLoop { l: l, h: h, phIdx: f.predIndex(h, ph), latIdx: f.predIndex(h, lats[0]) };
    var v = VIv { iv: -1, step: 0, start: -1, bound: -1, pred: 0, onNext: false, exitB: -1, stay: -1 };
    if !findIV(f, lc.lf, lp, lats[0], ref v) { return false; }
    // the checks a preheader test can prove
    var cks = List<VCheck>();
    for b in lblocks {
        let bad = checkBad(f, lc.lf, l, b);
        if bad < 0 { continue; }
        let c = f.bControls[b][0];
        let d = f.vBlock[c];
        if d < 0 || !lc.lf.contains(l, d) { continue; }
        let okTruth = bad == 1;
        var q = f.vAuxInt[c];
        if !okTruth { q = ir.inverted(q); }
        var x = f.vArgs[c][0];
        var n = f.vArgs[c][1];
        if q == ir.PRED_UGT || q == ir.PRED_UGE {
            x = f.vArgs[c][1];
            n = f.vArgs[c][0];
            q = ir.swapped(q);
        }
        if q != ir.PRED_ULT && q != ir.PRED_ULE { continue; }
        if f.vType[x] != ir.I64 || !isInv(f, lc.lf, l, n) { continue; }
        var sc = 0;
        if !affSlope(f, lc.lf, lp, x, 0, ref sc) { continue; }
        let inIter = v.exitB == h && v.stay != h && lc.dom.dominates(v.stay, d);
        var dup = false;
        for ck in cks {
            if ck.cmp == c { dup = true; }
        }
        if !dup { ref cks.push(VCheck { cmp: c, x: x, n: n, le: q == ir.PRED_ULE, okTruth: okTruth, slope: sc, inIter: inIter }); }
    }
    if cks.len() == 0 || cks.len() > VER_MAX_CHECKS { return false; }
    // mark every check of the loop (the copy inherits the marks)
    for b in lblocks {
        if checkBad(f, lc.lf, l, b) >= 0 { f.vAux2[f.bControls[b][0]] = VERSIONED; }
    }
    // the preheader test
    var r = VRange { done: util.bools(2, false), trips: util.ints(2, -1), guard: util.ints(2, -1) };
    var test = ref eval.constOfBits(ref f, ir.I1, 1);
    for ck in cks {
        let k = if ck.inIter { 1 } else { 0 };
        ivRange(ref f, ph, v, k, ref r);
        test = emit2(ref f, ph, ir.OP_AND, ir.I1, 0, test, r.guard[k]);
        // the first and the last index (in this order when it grows)
        var xlo = subst(ref f, lc.lf, lp, ph, -1, ck.x);
        var xhi = xlo;
        if ck.slope != 0 {
            xhi = subst(ref f, lc.lf, lp, ph, r.trips[k], ck.x);
            if ck.slope < 0 {
                let tmp = xlo;
                xlo = xhi;
                xhi = tmp;
            }
        }
        let noWrap = emit2(ref f, ph, ir.OP_ICMP, ir.I1, ir.PRED_ULE, xlo, xhi);
        let p = if ck.le { ir.PRED_ULE } else { ir.PRED_ULT };
        let inb = emit2(ref f, ph, ir.OP_ICMP, ir.I1, p, xhi, mat(ref f, ck.n));
        test = emit2(ref f, ph, ir.OP_AND, ir.I1, 0, test, emit2(ref f, ph, ir.OP_AND, ir.I1, 0, noWrap, inb));
    }
    if kOf(f, test) {
        // decided at compile time: the checks always hold (fold them) or
        // one can fail (the loop stays as it is, marked)
        if eval.constBits(f, test) == 1 {
            for ck in cks { ref f.becomeConst(ck.cmp, b2i(ck.okTruth)); }
        }
        return true;
    }
    budget -= size;
    // ph: If test -> fast, slow
    let fast = ref f.newBlock(ir.BLOCK_PLAIN);
    let slow = ref f.newBlock(ir.BLOCK_PLAIN);
    let hIdx = f.predIndex(h, ph);
    f.bPreds[h][hIdx] = slow;
    ref f.bSuccs[slow].push(h);
    ref f.bPreds[slow].push(ph);
    ref f.bPreds[fast].push(ph);
    ref f.bSuccs[ph].clear();
    f.bKind[ph] = ir.BLOCK_IF;
    ref f.setControl(ph, test);
    ref f.bSuccs[ph].push(fast);
    ref f.bSuccs[ph].push(slow);
    f.bLikely[ph] = 1;
    f.bPos[fast] = f.bPos[ph];
    f.bPos[slow] = f.bPos[ph];
    let vm = cloneLoop(ref f, lc.lf, l, fast, slow);
    for ck in cks { ref f.becomeConst(vm[ck.cmp], b2i(ck.okTruth)); }
    true
}

// cloneLoop copies loop l, entered from fast where the original is
// entered from slow, with exits to the same blocks; it repairs SSA form
// for loop values used after the loop and returns the value map.
fn cloneLoop(ref ir.Func f, view analysis.LoopForest lf, int l, int fast, int slow) : List<int> {
    let h = lf.header[l];
    let lblocks = lf.blocks[l];
    var bm = util.ints(f.numBlocks(), -1);
    var vm = util.ints(f.numValues(), -1);
    for b in lblocks { bm[b] = ref f.newBlock(f.bKind[b]); }
    for b in lblocks {
        let nb = bm[b];
        f.bLikely[nb] = f.bLikely[b];
        f.bPos[nb] = f.bPos[b];
        var sv = List<int>();
        for x in f.bSwitchVals[b] { ref sv.push(x); }
        f.bSwitchVals[nb] = sv;
        let vs = f.bValues[b];
        for v in vs {
            let nv = ref f.newValue0(f.vOp[v], f.vType[v]);
            ref f.copyValueFields(nv, v);
            f.vBlock[nv] = nb;
            ref f.bValues[nb].push(nv);
            vm[v] = nv;
        }
    }
    for b in lblocks {
        let vs = f.bValues[b];
        for v in vs {
            let nv = vm[v];
            let as = f.vArgs[v];
            for a in as { ref f.addArg(nv, loops.mapv(vm, a)); }
        }
        let cs = f.bControls[b];
        for ctl in cs { ref f.setControl(bm[b], loops.mapv(vm, ctl)); }
    }
    // edges: successors in order; exits gain the copy as a predecessor
    for b in lblocks {
        let nb = bm[b];
        var i = 0;
        while i < f.bSuccs[b].len() {
            let s = f.bSuccs[b][i];
            if lf.contains(l, s) {
                ref f.bSuccs[nb].push(bm[s]);
            } else {
                let j = f.edgePredIndex(b, i);
                ref f.bSuccs[nb].push(s);
                ref f.bPreds[s].push(nb);
                for p in loops.phisOf(f, s) { ref f.addArg(p, loops.mapv(vm, f.vArgs[p][j])); }
            }
            i += 1;
        }
    }
    // predecessors in the same order (header phi arguments follow them)
    for b in lblocks {
        let ps = f.bPreds[b];
        for p in ps {
            if b == h && p == slow {
                ref f.bPreds[bm[b]].push(fast);
            } else {
                ref f.bPreds[bm[b]].push(bm[p]);
            }
        }
    }
    ref f.bSuccs[fast].push(bm[h]);
    // SSA repair for loop values used outside both copies
    var inLoop = util.bools(f.numBlocks(), false);
    for b in lblocks {
        inLoop[b] = true;
        inLoop[bm[b]] = true;
    }
    // rewriting one value's uses adds phis of that value only, so which
    // values are used outside is the same before each rewrite
    let outside = loops.usedOutsideAll(f, inLoop);
    for b in lblocks {
        let vs = f.bValues[b];
        for v in vs {
            if f.vType[v] == ir.VOID || (v < outside.len() ? !outside[v] : !loops.usedOutside(f, v, inLoop)) { continue; }
            var u = ssaupdate.newUpdater(f.vType[v]);
            ssaupdate.setDef(ref u, b, v);
            ssaupdate.setDef(ref u, bm[b], vm[v]);
            ssaupdate.rewriteUses(ref f, ref u, v, inLoop, true);
        }
    }
    vm
}
