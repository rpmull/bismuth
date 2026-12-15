// deadloop: deletes innermost loops that do nothing observable (a port of
// compiler/opt/deadloop.go): no writes, no calls that are not removable,
// no values used after the loop, a single exit, and an exit test that
// provably ends the loop (an induction variable stepping by one towards a
// loop-invariant bound). Such loops are left behind by generic code
// instantiated with trivial types, as when List<bool>.drop walks every
// element to drop nothing.

import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.loops;

fn deleteDeadLoops(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    var round = 0;
    while round < 4 {
        let lc = loops.newLoopCtx(ref f);
        var done = false;
        var l = 0;
        while l < lc.lf.count() {
            if lc.lf.children[l].len() == 0 && deleteDeadLoop(c, ref f, lc.lf, l) {
                done = true;
                break; // the loop forest is stale now
            }
            l += 1;
        }
        if !done { break; }
        changed = true;
        cfg.removeUnreachable(ref f);
        round += 1;
    }
    changed
}

fn deleteDeadLoop(view opt.Ctx c, ref ir.Func f, view analysis.LoopForest lf, int l) : bool {
    let ph = lf.preheader(f, l);
    let lat = lf.latches(f, l);
    let exits = lf.exitBlocks(f, l);
    if ph == -1 || lat.len() != 1 || exits.len() != 1 { return false; }
    let x = exits[0];
    var outside = List<bool>();
    for b in lf.blocks[l] {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_LOAD || op == ir.OP_PHI || op == ir.OP_COPY {
            } else if op == ir.OP_CALL {
                if !c.removable(f.vSym[v]) { return false; }
            } else if eval.isPure(op) {
            } else {
                return false;
            }
            if outside.len() == 0 { outside = loops.usedOutsideAll(f, lf.inLoop[l]); }
            if outside[v] { return false; }
        }
    }
    if !loopTerminates(f, lf, l) { return false; }
    // unused exit phis (loop-closing copies) go first
    var dead = List<int>();
    for p in loops.phisOf(f, x) {
        if f.vUses[p] == 0 { ref dead.push(p); }
    }
    for p in dead { ref f.removeValue(x, p); }
    // the exit block's phis must get loop-invariant values from the loop
    // (the same one on every exiting edge)
    let phis = loops.phisOf(f, x);
    var inv = List<int>();
    for p in phis { ref inv.push(-1); }
    var i = 0;
    while i < phis.len() {
        let p = phis[i];
        var j = 0;
        while j < f.bPreds[x].len() {
            let pr = f.bPreds[x][j];
            if lf.contains(l, pr) {
                let a = f.vArgs[p][j];
                if loops.definedIn(f, lf, l, a) || (inv[i] != -1 && inv[i] != a) { return false; }
                inv[i] = a;
            }
            j += 1;
        }
        i += 1;
    }
    let hi = f.succIndex(ph, lf.header[l]);
    if hi < 0 { return false; }
    ref f.redirectSucc(ph, hi, x);
    i = 0;
    while i < phis.len() {
        ref f.addArg(phis[i], inv[i]);
        i += 1;
    }
    true
}

// loopTerminates proves that l's only exiting block leaves the loop after
// finitely many iterations.
fn loopTerminates(view ir.Func f, view analysis.LoopForest lf, int l) : bool {
    let ex = lf.exitingBlocks(f, l);
    if ex.len() != 1 || f.bKind[ex[0]] != ir.BLOCK_IF { return false; }
    let e = ex[0];
    let cond = f.bControls[e][0];
    if f.vOp[cond] != ir.OP_ICMP { return false; }
    var pred = f.vAuxInt[cond];
    if !lf.contains(l, f.bSuccs[e][0]) { pred = ir.inverted(pred); } // the condition to stay in the loop
    var a = f.vArgs[cond][0];
    var b = f.vArgs[cond][1];
    if loops.definedIn(f, lf, l, a) && !loops.definedIn(f, lf, l, b) {
    } else if loops.definedIn(f, lf, l, b) && !loops.definedIn(f, lf, l, a) {
        let t = a;
        a = b;
        b = t;
        pred = ir.swapped(pred);
    } else {
        return false;
    }
    var step = 0;
    if !ivStep(f, lf, l, a, ref step) { return false; }
    if pred == ir.PRED_SLT || pred == ir.PRED_ULT { return step == 1; }
    if pred == ir.PRED_SGT || pred == ir.PRED_UGT { return step == -1; }
    if pred == ir.PRED_NE { return step == 1 || step == -1; }
    false
}

fn phiStep(view ir.Func f, int h, int lat, int p, ref int s) : bool {
    if f.vOp[p] != ir.OP_PHI || f.vBlock[p] != h || !ir.isInt(f.vType[p]) { return false; }
    let n = f.vArgs[p][f.predIndex(h, lat)];
    let op = f.vOp[n];
    if op != ir.OP_ADD && op != ir.OP_SUB { return false; }
    let a0 = f.vArgs[n][0];
    if op == ir.OP_ADD && a0 == p && f.vOp[f.vArgs[n][1]] == ir.OP_CONST {
        s = f.constInt(f.vArgs[n][1]);
        return true;
    }
    if op == ir.OP_ADD && f.vArgs[n][1] == p && f.vOp[a0] == ir.OP_CONST {
        s = f.constInt(a0);
        return true;
    }
    if op == ir.OP_SUB && a0 == p && f.vOp[f.vArgs[n][1]] == ir.OP_CONST {
        s = -f.constInt(f.vArgs[n][1]);
        return true;
    }
    false
}

// ivStep sets the constant step of v when v is a header phi stepping by a
// constant on the back edge, or such a phi plus a constant.
fn ivStep(view ir.Func f, view analysis.LoopForest lf, int l, int v, ref int s) : bool {
    let h = lf.header[l];
    let lats = lf.latches(f, l);
    if lats.len() != 1 { return false; }
    let lat = lats[0];
    if phiStep(f, h, lat, v, ref s) { return true; }
    // the incremented value itself (a latch test of i+1 < n)
    if (f.vOp[v] == ir.OP_ADD || f.vOp[v] == ir.OP_SUB) && f.vOp[f.vArgs[v][1]] == ir.OP_CONST {
        if phiStep(f, h, lat, f.vArgs[v][0], ref s) { return true; }
    }
    false
}
