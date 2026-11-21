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

struct Fact {
    int p;
    int a;
    int b;
}

struct Prover {
    analysis.DomTree dom;
    List<bool> factsDone;
    List<List<Fact>> facts;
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
        dom: analysis.dominators(f), factsDone: util.bools(nb, false), facts: List<List<Fact>>.withCapacity(nb),
        inprog: util.IntMap.new(), budget: 0, cmpUsers: List<List<int>>.withCapacity(nv), fakeType: List<int>(), fakeAux: List<int>(),
    };
    var i = 0;
    while i < nb {
        ref pr.facts.push(List<Fact>());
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

fn ensureFacts(ref Prover pr, view ir.Func f, int b) {
    if pr.factsDone[b] { return; }
    var fs = List<Fact>();
    var x = b;
    while x != -1 {
        let p = pr.dom.idomOf(x);
        if p == -1 { break; }
        var k = 0;
        while k < f.bSuccs[p].len() {
            let s = f.bSuccs[p][k];
            if dominates(pr, s, b) && edgeDominates(pr, f, p, s) {
                let ef = edgeFacts(ref pr, f, p, k);
                for fc in ef { ref fs.push(fc); }
            }
            k += 1;
        }
        x = pr.dom.idomOf(x);
    }
    pr.facts[b] = fs;
    pr.factsDone[b] = true;
}

fn factsAt(ref Prover pr, view ir.Func f, int b) : List<Fact> {
    ensureFacts(ref pr, f, b);
    pr.facts[b]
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
    ensureFacts(ref pr, f, b);
    applyFacts(pr, f, ref r, v, t, pr.facts[b]);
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
    ensureFacts(ref pr, f, b);
    if checkFacts(pr, f, pr.facts[b], p, x, y) { return true; }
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
    var ex = List<Fact>();
    for fc in extra { ref ex.push(fc); }
    let fb = factsAt(ref pr, f, b);
    var pass = 0;
    while pass < 2 {
        let fs = if pass == 0 { ex } else { fb };
        for fc in fs {
            if sameVal(pr, f, fc.a, x) {
                if (fc.p == ir.PRED_SGE || fc.p == ir.PRED_SGT) && rangeOf(ref pr, f, b, fc.b, extra, 0).slo >= 0 { return true; }
            }
            if sameVal(pr, f, fc.b, x) {
                if (fc.p == ir.PRED_SLE || fc.p == ir.PRED_SLT) && rangeOf(ref pr, f, b, fc.a, extra, 0).slo >= 0 { return true; }
            }
        }
        pass += 1;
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
    for b in bs {
        if f.bKind[b] != ir.BLOCK_IF { continue; }
        let ctl = f.bControls[b][0];
        if f.vOp[ctl] == ir.OP_CONST { continue; }
        var val = false;
        if condKnown(pr, f, b, ctl, ref val) {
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
    changed
}

// condKnown reports whether the i1 value c is decided at block b by a
// dominating edge that branched on c (or on Not c); val is its value.
fn condKnown(view Prover pr, view ir.Func f, int b, int c, ref bool val) : bool {
    val = false;
    var x = b;
    while x != -1 {
        let p = pr.dom.idomOf(x);
        if p == -1 { break; }
        if f.bKind[p] == ir.BLOCK_IF && f.bSuccs[p][0] != f.bSuccs[p][1] {
            var pc = f.bControls[p][0];
            var neg = false;
            while f.vOp[pc] == ir.OP_NOT {
                pc = f.vArgs[pc][0];
                neg = !neg;
            }
            var cc = c;
            var cneg = false;
            while f.vOp[cc] == ir.OP_NOT {
                cc = f.vArgs[cc][0];
                cneg = !cneg;
            }
            if pc == cc {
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
        }
        x = pr.dom.idomOf(x);
    }
    false
}
