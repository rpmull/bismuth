// promote: scalar promotion of loop-invariant memory locations (a port of
// compiler/opt/promote.go): a location accessed in a loop only by loads
// and stores of one type at an invariant address is carried in SSA values
// through the loop and stored back at the exits.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.alias;
import mopt.loops;
import mopt.ssaupdate;

fn promotePass(view opt.Ctx c, ref ir.Func f) : bool {
    var lc = loops.newLoopCtx(ref f);
    if lc.lf.count() == 0 { return false; }
    var ai = alias.newInfo(c, f);
    var changed = false;
    var round = 0;
    while round < 16 {
        if round > 0 {
            if !changed { break; }
            lc = loops.newLoopCtx(ref f);
            ai = alias.newInfo(c, f);
        }
        if !promoteOne(c, ref f, lc, ai) { break; }
        changed = true;
        round += 1;
    }
    if changed {
        opt.copyElim(ref f);
        cfg.simplifyPhis(ref f);
        opt.dce(ref f);
    }
    changed
}

struct Group {
    alias.Loc loc;
    int t;
    int ptr;
    List<int> accs;
    bool valid;
}

// promoteOne promotes at most one location and reports whether it did.
fn promoteOne(view opt.Ctx c, ref ir.Func f, view loops.LoopCtx lc, view alias.Info ai) : bool {
    var l = 0;
    while l < lc.lf.count() {
        let ph = lc.lf.preheader(f, l);
        if ph < 0 {
            l += 1;
            continue;
        }
        let exits = lc.lf.exitBlocks(f, l);
        var dedicated = true;
        for e in exits {
            for p in f.bPreds[e] {
                if !lc.lf.contains(l, p) { dedicated = false; }
            }
        }
        if !dedicated {
            l += 1;
            continue;
        }
        // candidate locations: stores at invariant addresses
        var groups = List<Group>();
        var memOps = List<int>();
        for b in lc.lf.blocks[l] {
            for v in f.bValues[b] {
                let op = f.vOp[v];
                if ir.hasSideEffects(op) || op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD { ref memOps.push(v); }
                if op != ir.OP_STORE || loops.definedIn(f, lc.lf, l, f.vArgs[v][0]) { continue; }
                let vt = f.vType[f.vArgs[v][1]];
                let lo = alias.typedLoc(f, f.vArgs[v][0], vt);
                if !lo.known { continue; }
                var found = false;
                for g in groups {
                    if g.t == vt && alias.mustEqual(f, g.loc, lo) { found = true; }
                }
                if !found { ref groups.push(Group { loc: lo, t: vt, ptr: f.vArgs[v][0], accs: List<int>(), valid: true }); }
            }
        }
        var gi = 0;
        while gi < groups.len() {
            for w in memOps {
                let op = f.vOp[w];
                if op == ir.OP_LOAD && f.vType[w] == groups[gi].t && alias.mustEqual(f, alias.typedLoc(f, f.vArgs[w][0], f.vType[w]), groups[gi].loc) {
                    ref groups[gi].accs.push(w);
                } else if op == ir.OP_STORE && f.vType[f.vArgs[w][1]] == groups[gi].t && alias.mustEqual(f, alias.typedLoc(f, f.vArgs[w][0], groups[gi].t), groups[gi].loc) {
                    ref groups[gi].accs.push(w);
                } else if alias.reads(ai, c, f, w, groups[gi].loc) || alias.writes(ai, c, f, w, groups[gi].loc) {
                    groups[gi].valid = false;
                }
            }
            if !groups[gi].valid {
                gi += 1;
                continue;
            }
            var sure = false;
            for w in groups[gi].accs {
                if f.vOp[w] == ir.OP_STORE && loops.guaranteedToExecute(f, lc, l, f.vBlock[w]) { sure = true; }
            }
            let pb = f.vBlock[groups[gi].ptr];
            if !sure || pb < 0 || (!lc.dom.dominates(pb, ph) && pb != ph) {
                gi += 1;
                continue;
            }
            promoteGroup(ref f, lc.lf, l, ph, exits, groups[gi].ptr, groups[gi].t, groups[gi].accs);
            return true;
        }
        l += 1;
    }
    false
}

fn promoteGroup(ref ir.Func f, view analysis.LoopForest lf, int l, int ph, view List<int> exits, int ptr, int t, view List<int> accs) {
    var inGroup = util.IntMap.new();
    for w in accs { ref inGroup.put(w, 1); }
    let init = ref f.append1(ph, ir.OP_LOAD, t, ptr);
    var u = ssaupdate.newUpdater(t);
    ssaupdate.setDef(ref u, ph, init);
    // the value at the end of each block with stores is its last store
    for b in lf.blocks[l] {
        for v in f.bValues[b] {
            if inGroup.get(v) >= 0 && f.vOp[v] == ir.OP_STORE { ssaupdate.setDef(ref u, b, f.vArgs[v][1]); }
        }
    }
    // rewrite loads in block order
    for b in lf.blocks[l] {
        var cur = -1;
        let vs = f.bValues[b];
        for v in vs {
            if inGroup.get(v) < 0 { continue; }
            if f.vOp[v] == ir.OP_STORE {
                cur = f.vArgs[v][1];
                continue;
            }
            var val = cur;
            if val < 0 { val = ssaupdate.atStart(ref f, ref u, b); }
            ref f.becomeCopy(v, val);
        }
    }
    // store back at every exit
    for e in exits {
        let val = ssaupdate.atStart(ref f, ref u, e);
        let st = ref f.newValue2(ir.OP_STORE, ir.VOID, ptr, val);
        ref f.insertAt(e, f.numPhis(e), st);
    }
    for w in accs {
        if f.vOp[w] == ir.OP_STORE { opt.killValue(ref f, w); }
    }
    opt.compact(ref f);
}
