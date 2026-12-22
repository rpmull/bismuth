// cfg: control-flow cleanups (a port of compiler/opt/cfg.go): unreachable
// block removal, branch folding, block merging, empty-block threading,
// if-conversion, switch formation and jump threading over phi branches.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;

// removeUnreachable deletes blocks not reachable from the entry.
fn removeUnreachable(ref ir.Func f) : bool {
    var reach = util.bools(f.numBlocks(), false);
    var stack = List<int>();
    let e = f.entry();
    ref stack.push(e);
    reach[e] = true;
    while stack.len() > 0 {
        let b = stack[stack.len() - 1];
        ref stack.pop();
        for s in f.bSuccs[b] {
            if !reach[s] {
                reach[s] = true;
                ref stack.push(s);
            }
        }
    }
    var dead = List<int>();
    for b in f.blocks {
        if !reach[b] { ref dead.push(b); }
    }
    if dead.len() == 0 { return false; }
    for b in dead {
        // drop edges into live blocks
        var i = f.bSuccs[b].len() - 1;
        while i >= 0 {
            ref f.removeSucc(b, i);
            i -= 1;
        }
    }
    for b in dead {
        ref f.bPreds[b].clear();
        ref f.setControl(b, -1);
        let vs = f.bValues[b];
        for v in vs { ref f.resetArgs(v); }
    }
    var out = List<int>();
    let bs = f.blocks;
    for b in bs {
        if reach[b] {
            ref out.push(b);
        } else {
            for v in f.bValues[b] { f.vBlock[v] = -1; }
            ref f.bValues[b].clear();
        }
    }
    f.blocks = mem.take(out);
    true
}

// simplifyPhis turns trivial phis into copies.
fn simplifyPhis(ref ir.Func f) : bool {
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        var k = 0;
        while k < f.bValues[b].len() {
            let v = f.bValues[b][k];
            if f.vOp[v] != ir.OP_PHI { break; }
            k += 1;
            var same = -1;
            var trivial = true;
            for a in f.vArgs[v] {
                if a == v || a == same { continue; }
                if same != -1 {
                    trivial = false;
                    break;
                }
                same = a;
            }
            if trivial && same != -1 {
                ref f.becomeCopy(v, same);
                changed = true;
            }
        }
        // copies must not precede phis
        if changed { fixPhiOrder(ref f, b); }
    }
    if changed { opt.copyElim(ref f); }
    changed
}

// fixPhiOrder moves phis to the front of b (stable).
fn fixPhiOrder(ref ir.Func f, int b) {
    // most blocks are in order already
    let n = f.bValues[b].len();
    var i = 0;
    while i < n && f.vOp[f.bValues[b][i]] == ir.OP_PHI { i += 1; }
    while i < n && f.vOp[f.bValues[b][i]] != ir.OP_PHI { i += 1; }
    if i == n { return; }
    var phis = List<int>();
    var rest = List<int>();
    for v in f.bValues[b] {
        if f.vOp[v] == ir.OP_PHI { ref phis.push(v); } else { ref rest.push(v); }
    }
    for v in rest { ref phis.push(v); }
    f.bValues[b] = mem.take(phis);
}

// simplifyCFG folds constant branches, removes unreachable and empty
// blocks, merges straight-line blocks and simplifies phis.
fn simplifyCFG(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    var iter = 0;
    while iter < 20 {
        var ch = false;
        if removeUnreachable(ref f) { ch = true; }
        if simplifyPhis(ref f) { ch = true; }
        let bs = f.blocks;
        for b in bs {
            if foldBranch(ref f, b) { ch = true; }
        }
        if removeUnreachable(ref f) { ch = true; }
        if mergeBlocks(ref f) { ch = true; }
        if threadEmpty(ref f) { ch = true; }
        if threadPhiBranches(ref f) { ch = true; }
        if !ch { break; }
        changed = true;
        iter += 1;
    }
    changed
}

// emptyUnreachable reports whether block b does nothing but end in
// Unreachable (no call that would not return before it).
fn emptyUnreachable(view ir.Func f, int b) : bool { f.bKind[b] == ir.BLOCK_UNREACHABLE && f.bValues[b].len() == 0 }

// phiArgsAgree reports whether all phis of s have equal args at pred
// indices i and j.
fn phiArgsAgree(view ir.Func f, int s, int i, int j) : bool {
    let n = f.numPhis(s);
    var k = 0;
    while k < n {
        let v = f.bValues[s][k];
        if f.vArgs[v][i] != f.vArgs[v][j] { return false; }
        k += 1;
    }
    true
}

fn phisOf(view ir.Func f, int b) : List<int> {
    var r = List<int>();
    let n = f.numPhis(b);
    var k = 0;
    while k < n {
        ref r.push(f.bValues[b][k]);
        k += 1;
    }
    r
}

fn foldBranch(ref ir.Func f, int b) : bool {
    let k = f.bKind[b];
    if k == ir.BLOCK_IF {
        let ctl = f.bControls[b][0];
        if f.vOp[ctl] == ir.OP_CONST {
            let keep = if eval.constBits(f, ctl) == 0 { 1 } else { 0 };
            ref f.removeSucc(b, 1 - keep);
            ref f.resetBlock(b, ir.BLOCK_PLAIN);
            return true;
        }
        if f.bSuccs[b][0] == f.bSuccs[b][1] {
            let s = f.bSuccs[b][0];
            let i0 = f.edgePredIndex(b, 0);
            let i1 = f.edgePredIndex(b, 1);
            for v in phisOf(f, s) {
                let a0 = f.vArgs[v][i0];
                let a1 = f.vArgs[v][i1];
                if a0 != a1 {
                    let sel = ref f.append3(b, ir.OP_SELECT, f.vType[v], ctl, a0, a1);
                    ref f.setArg(v, i0, sel);
                }
            }
            ref f.removeSucc(b, 1);
            ref f.resetBlock(b, ir.BLOCK_PLAIN);
            return true;
        }
        // a side that is only Unreachable is never taken
        var dead = -1;
        if emptyUnreachable(f, f.bSuccs[b][1]) {
            dead = 1;
        } else if emptyUnreachable(f, f.bSuccs[b][0]) {
            dead = 0;
        }
        if dead >= 0 && !emptyUnreachable(f, f.bSuccs[b][1 - dead]) {
            ref f.removeSucc(b, dead);
            ref f.resetBlock(b, ir.BLOCK_PLAIN);
            return true;
        }
        if f.vOp[ctl] == ir.OP_NOT && f.vType[ctl] == ir.I1 {
            ref f.setControl(b, f.vArgs[ctl][0]);
            let t = f.bSuccs[b][0];
            f.bSuccs[b][0] = f.bSuccs[b][1];
            f.bSuccs[b][1] = t;
            f.bLikely[b] = 0 - f.bLikely[b];
            return true;
        }
    } else if k == ir.BLOCK_SWITCH {
        let ctl = f.bControls[b][0];
        if f.vOp[ctl] == ir.OP_CONST {
            let x = eval.constBits(f, ctl);
            var kk = f.bSwitchVals[b].len();
            var i = 0;
            while i < f.bSwitchVals[b].len() {
                if eval.mask(f.vType[ctl], f.bSwitchVals[b][i]) == x {
                    kk = i;
                    break;
                }
                i += 1;
            }
            // remove all edges but kk (from the back so indices stay valid)
            i = f.bSuccs[b].len() - 1;
            while i >= 0 {
                if i != kk { ref f.removeSucc(b, i); }
                i -= 1;
            }
            ref f.resetBlock(b, ir.BLOCK_PLAIN);
            return true;
        }
        if f.bSwitchVals[b].len() == 0 {
            ref f.resetBlock(b, ir.BLOCK_PLAIN);
            return true;
        }
        // all targets equal (with agreeing phi args)?
        var same = true;
        var i = 1;
        while i < f.bSuccs[b].len() {
            if f.bSuccs[b][i] != f.bSuccs[b][0] { same = false; }
            i += 1;
        }
        if same {
            let s = f.bSuccs[b][0];
            let i0 = f.edgePredIndex(b, 0);
            var ok = true;
            i = 1;
            while i < f.bSuccs[b].len() {
                if !phiArgsAgree(f, s, i0, f.edgePredIndex(b, i)) { ok = false; }
                i += 1;
            }
            if ok {
                i = f.bSuccs[b].len() - 1;
                while i >= 1 {
                    ref f.removeSucc(b, i);
                    i -= 1;
                }
                ref f.resetBlock(b, ir.BLOCK_PLAIN);
                return true;
            }
        }
        // a single case becomes an If
        if f.bSwitchVals[b].len() == 1 && f.bSuccs[b][0] != f.bSuccs[b][1] {
            let kc = ref f.constIntValue(f.vType[ctl], f.bSwitchVals[b][0]);
            let cmp = ref f.append2(b, ir.OP_ICMP, ir.I1, ctl, kc);
            f.vAuxInt[cmp] = ir.PRED_EQ;
            f.bKind[b] = ir.BLOCK_IF;
            ref f.bSwitchVals[b].clear();
            ref f.setControl(b, cmp);
            return true;
        }
    }
    false
}

// mergeBlocks merges a block into its unique predecessor when that
// predecessor has it as unique successor.
fn mergeBlocks(ref ir.Func f) : bool {
    var changed = false;
    var i = 0;
    while i < f.blocks.len() {
        let b = f.blocks[i];
        while f.bKind[b] == ir.BLOCK_PLAIN {
            let s = f.bSuccs[b][0];
            if s == b || f.bPreds[s].len() != 1 || s == f.entry() { break; }
            // phis become copies
            let svs = f.bValues[s];
            for v in svs {
                if f.vOp[v] != ir.OP_PHI { break; }
                ref f.becomeCopy(v, f.vArgs[v][0]);
            }
            for v in svs {
                f.vBlock[v] = b;
                ref f.bValues[b].push(v);
            }
            ref f.bValues[s].clear();
            f.bKind[b] = f.bKind[s];
            f.bControls[b] = f.bControls[s];
            ref f.bControls[s].clear();
            f.bSwitchVals[b] = f.bSwitchVals[s];
            f.bLikely[b] = f.bLikely[s];
            f.bSuccs[b] = f.bSuccs[s];
            ref f.bSuccs[s].clear();
            let ts = f.bSuccs[b];
            for t in ts {
                var kk = 0;
                while kk < f.bPreds[t].len() {
                    if f.bPreds[t][kk] == s { f.bPreds[t][kk] = b; }
                    kk += 1;
                }
            }
            ref f.bPreds[s].clear();
            var k = 0;
            while k < f.blocks.len() {
                if f.blocks[k] == s {
                    ir.removeAt(ref f.blocks, k);
                    if k < i { i -= 1; }
                    break;
                }
                k += 1;
            }
            changed = true;
        }
        i += 1;
    }
    if changed { opt.copyElim(ref f); }
    changed
}

// threadEmpty redirects edges around empty plain blocks.
fn threadEmpty(ref ir.Func f) : bool {
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        if b == f.entry() || f.bKind[b] != ir.BLOCK_PLAIN || f.bValues[b].len() != 0 { continue; }
        let s = f.bSuccs[b][0];
        if s == b { continue; }
        let hasPhis = f.numPhis(s) > 0;
        let preds = f.bPreds[b];
        for p in preds {
            if p == b { continue; }
            if hasPhis && f.predIndex(s, p) >= 0 { continue; }
            // redirect the first edge p->b to s
            let k = f.succIndex(p, b);
            var args = List<int>();
            let bi = f.predIndex(s, b);
            let phis = phisOf(f, s);
            for v in phis { ref args.push(f.vArgs[v][bi]); }
            ref f.redirectSucc(p, k, s);
            var j = 0;
            for v in phis {
                ref f.addArg(v, args[j]);
                j += 1;
            }
            changed = true;
        }
    }
    changed
}

// ---------------------------------------------------------------- if-conversion

const IF_CONV_MAX_OPS = 4;

fn speculatable(view ir.Func f, int b, int limit) : bool {
    if f.bValues[b].len() > limit { return false; }
    for v in f.bValues[b] {
        let o = f.vOp[v];
        if !eval.isPure(o) || eval.canTrap(o) || o == ir.OP_PHI || o == ir.OP_PARAM { return false; }
    }
    true
}

// shortCircuitOfFloats reports whether converting b's diamond into m would
// turn a short-circuit condition on float compares (a || b, a && b, which
// m branches on) into a select of booleans: each compare would become a
// byte (two setccs for == and !=) instead of a ucomis feeding a jump.
fn shortCircuitOfFloats(view ir.Func f, int b, int m, int ti, int fi) : bool {
    if f.bKind[m] != ir.BLOCK_IF { return false; }
    let c = f.bControls[m][0];
    if f.vOp[c] != ir.OP_PHI || f.vBlock[c] != m || f.vType[c] != ir.I1 { return false; }
    let cond = f.bControls[b][0];
    f.vOp[cond] == ir.OP_FCMP || f.vOp[f.vArgs[c][ti]] == ir.OP_FCMP || f.vOp[f.vArgs[c][fi]] == ir.OP_FCMP
}

// switchControls returns the phis that switches of f branch on.
fn switchControls(view ir.Func f) : List<int> {
    var out = List<int>();
    for b in f.blocks {
        if f.bKind[b] != ir.BLOCK_SWITCH { continue; }
        let x = f.bControls[b][0];
        if f.vOp[x] == ir.OP_PHI { ref out.push(x); }
    }
    out
}

// picksState reports whether a phi of m chooses between two constants
// (its inputs on edges ti and fi) and is what a switch branches on, itself
// or as an input of the phi the switch branches on: the next state of a
// state machine (`st = c ? 3 : 7` in a `match st` loop). As a branch, the
// choice is predicted and resolved before the dispatch's indirect jump; as
// a select it is only found wrong once that jump is.
fn picksState(view ir.Func f, int m, int ti, int fi, view List<int> ctl) : bool {
    if ctl.len() == 0 { return false; }
    for v in phisOf(f, m) {
        let a = f.vArgs[v][ti];
        let b = f.vArgs[v][fi];
        if a == b || f.vOp[a] != ir.OP_CONST || f.vOp[b] != ir.OP_CONST { continue; }
        for x in ctl {
            if x == v || f.vArgs[x].contains(v) { return true; }
        }
    }
    false
}

// ifConvert turns small diamonds and triangles that only compute phi
// inputs into selects.
fn ifConvert(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    let bs = f.blocks;
    let ctl = switchControls(f);
    for b in bs {
        if f.bKind[b] != ir.BLOCK_IF || f.bLikely[b] != 0 { continue; }
        let cond = f.bControls[b][0];
        let t = f.bSuccs[b][0];
        let e = f.bSuccs[b][1];
        if t == e { continue; }
        var m = -1;
        var armT = -1;
        var armF = -1;
        let tPlain = f.bKind[t] == ir.BLOCK_PLAIN && f.bPreds[t].len() == 1;
        let ePlain = f.bKind[e] == ir.BLOCK_PLAIN && f.bPreds[e].len() == 1;
        if tPlain && ePlain && f.bSuccs[t][0] == f.bSuccs[e][0] && f.bSuccs[t][0] != b {
            m = f.bSuccs[t][0];
            armT = t;
            armF = e;
        } else if tPlain && f.bSuccs[t][0] == e {
            m = e;
            armT = t;
        } else if ePlain && f.bSuccs[e][0] == t {
            m = t;
            armF = e;
        } else {
            continue;
        }
        if m == b || f.numPhis(m) == 0 || f.numPhis(m) > 4 { continue; }
        if (armT >= 0 && !speculatable(f, armT, IF_CONV_MAX_OPS)) || (armF >= 0 && !speculatable(f, armF, IF_CONV_MAX_OPS)) { continue; }
        // incoming edges into m for the true and false paths
        let ti = if armT >= 0 { f.predIndex(m, armT) } else { f.edgePredIndex(b, 0) };
        let fi = if armF >= 0 { f.predIndex(m, armF) } else { f.edgePredIndex(b, 1) };
        if shortCircuitOfFloats(f, b, m, ti, fi) || picksState(f, m, ti, fi, ctl) { continue; }
        // hoist
        var arms = List<int>();
        ref arms.push(armT);
        ref arms.push(armF);
        for arm in arms {
            if arm < 0 { continue; }
            let avs = f.bValues[arm];
            for v in avs {
                f.vBlock[v] = b;
                ref f.bValues[b].push(v);
            }
            ref f.bValues[arm].clear();
        }
        var sels = List<int>();
        for v in phisOf(f, m) {
            let a = f.vArgs[v][ti];
            let bb = f.vArgs[v][fi];
            if a == bb {
                ref sels.push(a);
                continue;
            }
            ref sels.push(ref f.append3(b, ir.OP_SELECT, f.vType[v], cond, a, bb));
        }
        // rewire: drop b's edges, add a single edge b->m
        var i = f.bSuccs[b].len() - 1;
        while i >= 0 {
            ref f.removeSucc(b, i);
            i -= 1;
        }
        ref f.resetBlock(b, ir.BLOCK_PLAIN);
        ref f.addEdge(b, m);
        var j = 0;
        for v in phisOf(f, m) {
            ref f.addArg(v, sels[j]);
            j += 1;
        }
        changed = true;
    }
    if changed {
        removeUnreachable(ref f);
        simplifyPhis(ref f);
    }
    changed
}

// ---------------------------------------------------------------- switch formation

// formSwitches turns chains of equality tests of one value against
// constants (if x == c1 ... else if x == c2 ...) into a switch.
fn formSwitches(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        var bits0 = 0;
        let x = eqTest(f, b, ref bits0);
        if x < 0 { continue; }
        // walk the chain through the false edges
        var vals = List<int>();
        var targets = List<int>();
        var seenVal = util.IntMap.new();
        var seenValNeg = List<int>();
        var seenTarget = util.bools(f.numBlocks(), false);
        seenTarget[b] = true;
        var cur = b;
        var def = -1;
        var chain = List<int>();
        while true {
            var ck = 0;
            let cx = eqTest(f, cur, ref ck);
            if cx < 0 || cx != x || (cur != b && (f.bPreds[cur].len() != 1 || !onlyCmpAndConsts(f, cur))) {
                def = cur;
                break;
            }
            if seenBits(seenVal, seenValNeg, ck) {
                def = cur;
                break;
            }
            let t = f.bSuccs[cur][0];
            if seenTarget[t] || f.numPhis(t) > 0 {
                def = cur;
                break;
            }
            addBits(ref seenVal, ref seenValNeg, ck);
            seenTarget[t] = true;
            ref vals.push(ck);
            ref targets.push(t);
            ref chain.push(cur);
            cur = f.bSuccs[cur][1];
            if seenTarget[cur] {
                def = -1;
                break;
            }
        }
        if def < 0 || vals.len() < 3 || f.numPhis(def) > 0 || seenTarget[def] { continue; }
        // rewrite b into a switch; the chained blocks become unreachable
        var i = f.bSuccs[b].len() - 1;
        while i >= 0 {
            ref f.removeSucc(b, i);
            i -= 1;
        }
        var ci = 1;
        while ci < chain.len() {
            let cb = chain[ci];
            i = f.bSuccs[cb].len() - 1;
            while i >= 0 {
                ref f.removeSucc(cb, i);
                i -= 1;
            }
            ref f.resetBlock(cb, ir.BLOCK_UNREACHABLE);
            // the chained blocks die, but their constants may be used in
            // the targets (which b dominates): move them into b
            var kept = List<int>();
            let cvs = f.bValues[cb];
            for v in cvs {
                if f.vOp[v] == ir.OP_CONST && f.vUses[v] > 0 {
                    f.vBlock[v] = b;
                    ref f.bValues[b].push(v);
                    continue;
                }
                ref kept.push(v);
            }
            f.bValues[cb] = mem.take(kept);
            ci += 1;
        }
        ref f.resetBlock(b, ir.BLOCK_SWITCH);
        ref f.setControl(b, x);
        i = 0;
        while i < targets.len() {
            ref f.bSwitchVals[b].push(ir.normInt(f.vType[x], vals[i]));
            ref f.addEdge(b, targets[i]);
            i += 1;
        }
        ref f.addEdge(b, def);
        changed = true;
    }
    if changed {
        removeUnreachable(ref f);
        opt.dce(ref f);
    }
    changed
}

// sets of uint64 bits: IntMap keys must be >= 0, so negative values go in
// a list
fn seenBits(view util.IntMap m, view List<int> neg, int x) : bool {
    if x >= 0 { return m.get(x) >= 0; }
    for y in neg {
        if y == x { return true; }
    }
    false
}

fn addBits(ref util.IntMap m, ref List<int> neg, int x) {
    if x >= 0 { ref m.put(x, 1); } else { ref neg.push(x); }
}

// eqTest matches "If (ICmp eq x const)" and returns x (-1 if not) and the
// constant's bits in bits.
fn eqTest(view ir.Func f, int b, ref int bits) : int {
    if f.bKind[b] != ir.BLOCK_IF { return -1; }
    let c = f.bControls[b][0];
    if f.vOp[c] != ir.OP_ICMP || f.vAuxInt[c] != ir.PRED_EQ || f.vBlock[c] != b || f.vUses[c] != 1 { return -1; }
    let a0 = f.vArgs[c][0];
    let a1 = f.vArgs[c][1];
    let t = f.vType[a0];
    if f.vOp[a1] != ir.OP_CONST || !ir.isInt(t) || t == ir.PTR || t == ir.I1 { return -1; }
    bits = eval.constBits(f, a1);
    a0
}

// onlyCmpAndConsts reports whether b holds nothing but constants and its
// controlling compare.
fn onlyCmpAndConsts(view ir.Func f, int b) : bool {
    for v in f.bValues[b] {
        if f.vOp[v] != ir.OP_CONST && v != f.bControls[b][0] { return false; }
    }
    true
}

// threadPhiBranches threads jumps over blocks that only merge a condition
// and branch on it (the shape of lowered && and ||).
fn threadPhiBranches(ref ir.Func f) : bool {
    var haveDom = false;
    var dom = analysis.emptyDom();
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        if f.bKind[b] != ir.BLOCK_IF || b == f.entry() || f.bPreds[b].len() < 2 { continue; }
        let c = f.bControls[b][0];
        if f.vOp[c] != ir.OP_PHI || f.vBlock[c] != b || f.bSuccs[b][0] == f.bSuccs[b][1] { continue; }
        var ok = true;
        for v in f.bValues[b] {
            if f.vOp[v] != ir.OP_PHI { ok = false; }
        }
        if !ok || !phisLocal(f, b) { continue; }
        if !haveDom {
            dom = analysis.dominators(f);
            haveDom = true;
        }
        var header = false;
        for p in f.bPreds[b] {
            if dom.dominates(b, p) { header = true; }
        }
        if header { continue; }
        var j = 0;
        while j < f.bPreds[b].len() {
            let p = f.bPreds[b][j];
            let a = f.vArgs[c][j];
            var known = false;
            var val = false;
            if f.vOp[a] == ir.OP_CONST {
                known = true;
                val = (eval.constBits(f, a) & 1) != 0;
            } else if f.bKind[p] == ir.BLOCK_IF && f.bControls[p][0] == a && f.bSuccs[p][0] != f.bSuccs[p][1] {
                known = true;
                val = f.bSuccs[p][0] == b;
            } else if f.bKind[p] == ir.BLOCK_IF && f.bSuccs[p][0] != f.bSuccs[p][1] && negates(f, a, f.bControls[p][0]) {
                // p branches on a's negation (!x || y once the branch
                // was inverted)
                known = true;
                val = f.bSuccs[p][1] == b;
            }
            if !known {
                j += 1;
                continue;
            }
            let k = if val { 0 } else { 1 };
            let s = f.bSuccs[b][k];
            if s == b || (f.numPhis(s) > 0 && f.predIndex(s, p) >= 0) {
                j += 1;
                continue;
            }
            // args for s's phis on the new edge p->s
            let bi = f.edgePredIndex(b, k);
            var args = List<int>();
            let sphis = phisOf(f, s);
            for sp in sphis {
                var x = f.vArgs[sp][bi];
                if f.vBlock[x] == b && f.vOp[x] == ir.OP_PHI { x = f.vArgs[x][j]; }
                ref args.push(x);
            }
            // redirect p's edge (the one corresponding to pred slot j)
            let pk = edgeOfPred(f, b, j);
            ref f.redirectSucc(p, pk, s);
            var i = 0;
            for sp in sphis {
                ref f.addArg(sp, args[i]);
                i += 1;
            }
            changed = true;
            // pred slot j was removed from b: stay at j
        }
    }
    changed
}

// negates reports whether booleans a and b always differ: one is the Not
// of the other, or they compare the same operands with inverse predicates.
fn negates(view ir.Func f, int a, int b) : bool {
    if f.vOp[a] == ir.OP_NOT && f.vArgs[a][0] == b { return true; }
    if f.vOp[b] == ir.OP_NOT && f.vArgs[b][0] == a { return true; }
    let op = f.vOp[a];
    if op != f.vOp[b] || (op != ir.OP_ICMP && op != ir.OP_FCMP) { return false; }
    if f.vArgs[a][0] != f.vArgs[b][0] || f.vArgs[a][1] != f.vArgs[b][1] { return false; }
    let pa = f.vAuxInt[a];
    let pb = f.vAuxInt[b];
    if op == ir.OP_FCMP {
        // fne is true when unordered, so it is feq's exact negation
        return (pa == ir.PRED_FEQ && pb == ir.PRED_FNE) || (pa == ir.PRED_FNE && pb == ir.PRED_FEQ) ||
            (pa == ir.PRED_FUNO && pb == ir.PRED_FORD) || (pa == ir.PRED_FORD && pb == ir.PRED_FUNO);
    }
    pa != pb && ir.inverted(pa) == pb
}

// predEdges gives, for each predecessor j of b, what edgeOfPred(f, b, j)
// does, in one pass over the predecessors and their successor lists:
// edgeOfPred per predecessor is quadratic at a block with thousands of
// them (the loop head of a state machine transpiled from C).
fn predEdges(view ir.Func f, int b) : List<int> {
    let n = f.bPreds[b].len();
    var out = List<int>();
    // for each distinct predecessor, the successor indices that lead to b,
    // and how many of them its earlier occurrences used
    var at = Map<int, int>();
    var idx = List<List<int>>();
    var used = List<int>();
    var j = 0;
    while j < n {
        let p = f.bPreds[b][j];
        var slot = at.get(p) ?? -1;
        if slot < 0 {
            slot = idx.len();
            ref at.set(p, slot);
            var l = List<int>();
            var i = 0;
            for s in f.bSuccs[p] {
                if s == b { ref l.push(i); }
                i += 1;
            }
            ref idx.push(l);
            ref used.push(0);
        }
        let k = used[slot];
        used[slot] = k + 1;
        if k < idx[slot].len() { ref out.push(idx[slot][k]); } else { ref out.push(-1); }
        j += 1;
    }
    out
}

// edgeOfPred returns the index in p's successors of the edge for pred
// slot j of b (p = b's pred j).
fn edgeOfPred(view ir.Func f, int b, int j) : int {
    let p = f.bPreds[b][j];
    var occ = 0;
    var k = 0;
    while k < j {
        if f.bPreds[b][k] == p { occ += 1; }
        k += 1;
    }
    var i = 0;
    for s in f.bSuccs[p] {
        if s == b {
            if occ == 0 { return i; }
            occ -= 1;
        }
        i += 1;
    }
    -1
}

// phisLocal reports whether b's phis are used only by b's own control and
// by phi args of b's successors on edges from b.
fn phisLocal(view ir.Func f, int b) : bool {
    let n = f.numPhis(b);
    if n == 0 { return true; }
    var isPhi = util.bools(f.numValues(), false);
    var k = 0;
    while k < n {
        isPhi[f.bValues[b][k]] = true;
        k += 1;
    }
    for x in f.blocks {
        for v in f.bValues[x] {
            var j = 0;
            for a in f.vArgs[v] {
                if isPhi[a] {
                    if !(f.vOp[v] == ir.OP_PHI && f.bPreds[x][j] == b && x != b) { return false; }
                }
                j += 1;
            }
        }
        if x != b {
            for c in f.bControls[x] {
                if isPhi[c] { return false; }
            }
        }
    }
    true
}
