// sccp: Wegman-Zadeck sparse conditional constant propagation (a port of
// compiler/opt/sccp.go). Values proven constant on all executable paths
// are replaced by constants and branches on them are folded.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;

const TOP = 0;
const CONST = 1;
const BOTTOM = 2;

struct S {
    List<int> valK;
    List<int> valC;
    List<bool> execB;
    util.IntMap execE;      // edgeKey(block, succ index)
    analysis.UseInfo users;
    List<int> ssaWork;
    List<int> flowWork;     // newly executable edges, as edgeKey(block, succ index)
    List<bool> forced;
    // per block, the successor index of the edge from each predecessor
    // (cfg.predEdges), filled when a phi of the block is first evaluated
    List<List<int>> predEdge = List<List<int>>();
}

fn sccpPass(ref ir.Func f) : bool {
    cfg.removeUnreachable(ref f);
    opt.copyElim(ref f);
    var s = S {
        valK: util.ints(f.numValues(), TOP), valC: util.ints(f.numValues(), 0), execB: util.bools(f.numBlocks(), false),
        execE: util.IntMap.new(), users: analysis.users(f), ssaWork: List<int>(), flowWork: List<int>(),
        forced: util.bools(f.numValues(), false),
    };
    markBlock(f, ref s, f.entry());
    while true {
        solve(f, ref s);
        // branches on still-unknown conditions: treat as overdefined
        var again = false;
        for b in f.blocks {
            let k = f.bKind[b];
            if !s.execB[b] || f.bControls[b].len() == 0 || (k != ir.BLOCK_IF && k != ir.BLOCK_SWITCH) { continue; }
            let c = f.bControls[b][0];
            if s.valK[c] == TOP {
                s.forced[c] = true;
                set(ref s, c, BOTTOM, 0);
                again = true;
            }
        }
        if !again { break; }
    }
    var changed = false;
    var repl = List<int>();
    for b in f.blocks {
        if !s.execB[b] { continue; }
        for v in f.bValues[b] {
            if s.valK[v] != CONST || f.vOp[v] == ir.OP_CONST || ir.hasSideEffects(f.vOp[v]) || f.vType[v] == ir.VOID { continue; }
            ref repl.push(v);
        }
    }
    for v in repl {
        let k = eval.constOfBits(ref f, f.vType[v], s.valC[v]);
        ref f.becomeCopy(v, k);
        changed = true;
    }
    let bs = f.blocks;
    for b in bs {
        if !s.execB[b] { continue; }
        // fold branches whose condition is constant on executable paths
        let k = f.bKind[b];
        if k == ir.BLOCK_IF || k == ir.BLOCK_SWITCH {
            let c = f.bControls[b][0];
            if f.vOp[c] != ir.OP_CONST && c < s.valK.len() && s.valK[c] == CONST {
                let kc = eval.constOfBits(ref f, f.vType[c], s.valC[c]);
                ref f.setControl(b, kc);
                changed = true;
            }
        }
    }
    if changed {
        let bs2 = f.blocks;
        for b in bs2 { cfg.fixPhiOrder(ref f, b); }
        opt.copyElim(ref f);
        foldAll(ref f);
        opt.dce(ref f);
    }
    changed
}

fn foldAll(ref ir.Func f) {
    let bs = f.blocks;
    for b in bs { cfg.foldBranch(ref f, b); }
    cfg.removeUnreachable(ref f);
    cfg.simplifyPhis(ref f);
}

fn markBlock(view ir.Func f, ref S s, int b) {
    if s.execB[b] { return; }
    s.execB[b] = true;
    for v in f.bValues[b] { evalV(f, ref s, v); }
    evalCtl(f, ref s, b);
}

// edgeKey puts the block in the low bits, which util.hashInt mixes: with
// the block in bits 20 and up, every block below 256 hashed to the same
// slot and marking edges probed long runs in functions with thousands of
// blocks.
fn edgeKey(int b, int i) : int { i * 4294967296 + b }

fn markEdge(view ir.Func f, ref S s, int b, int i) {
    let key = edgeKey(b, i);
    if s.execE.get(key) >= 0 { return; }
    ref s.execE.put(key, 1);
    ref s.flowWork.push(key);
}

fn solve(view ir.Func f, ref S s) {
    while s.flowWork.len() > 0 || s.ssaWork.len() > 0 {
        while s.flowWork.len() > 0 {
            let key = s.flowWork[s.flowWork.len() - 1];
            ref s.flowWork.pop();
            let eb = key % 4294967296;
            let ei = key / 4294967296;
            let t = f.bSuccs[eb][ei];
            if s.execB[t] {
                // the block's phis were evaluated over its earlier edges:
                // the lattice only falls, so meeting each with its
                // argument on the new edge is the same as evaluating it
                // again, without walking every predecessor (a state
                // machine's loop head has thousands)
                let j = f.edgePredIndex(eb, ei);
                for v in f.bValues[t] {
                    if f.vOp[v] != ir.OP_PHI { break; }
                    meetArg(f, ref s, v, j);
                }
            } else {
                markBlock(f, ref s, t);
            }
        }
        while s.ssaWork.len() > 0 {
            let v = s.ssaWork[s.ssaWork.len() - 1];
            ref s.ssaWork.pop();
            let us = s.users.valueUsers(v);
            for w in us {
                let wb = f.vBlock[w];
                if wb < 0 || !s.execB[wb] { continue; }
                if f.vOp[w] == ir.OP_PHI {
                    phiUse(f, ref s, w, v);
                } else {
                    evalV(f, ref s, w);
                }
            }
            let cs = s.users.controlUsers(v);
            for b in cs {
                if s.execB[b] { evalCtl(f, ref s, b); }
            }
        }
    }
}

// meetArg lowers phi v by its argument on predecessor slot j, whose edge
// has just become executable.
fn meetArg(view ir.Func f, ref S s, int v, int j) {
    if s.valK[v] == BOTTOM { return; }
    let a = f.vArgs[v][j];
    if f.vOp[a] == ir.OP_UNDEF { return; }
    let k = s.valK[a];
    if k == TOP { return; }
    set(ref s, v, k, s.valC[a]);
}

// phiUse lowers phi w after its argument a fell: by a's new value, if a
// comes in on an executable edge. The lattice only falls, so this is the
// phi's full evaluation without its scan of every edge's executability.
fn phiUse(view ir.Func f, ref S s, int w, int a) {
    if s.valK[w] == BOTTOM { return; }
    let b = f.vBlock[w];
    ensureEdges(f, ref s, b);
    var j = 0;
    let n = f.vArgs[w].len();
    while j < n {
        if f.vArgs[w][j] == a && s.execE.get(edgeKey(f.bPreds[b][j], s.predEdge[b][j])) >= 0 {
            meetArg(f, ref s, w, j);
            return;
        }
        j += 1;
    }
}

fn ensureEdges(view ir.Func f, ref S s, int b) {
    while s.predEdge.len() <= b { ref s.predEdge.push(List<int>()); }
    if s.predEdge[b].len() != f.bPreds[b].len() { s.predEdge[b] = cfg.predEdges(f, b); }
}

fn set(ref S s, int v, int k0, int c0) {
    var k = k0;
    var c = c0;
    let ok = s.valK[v];
    let oc = s.valC[v];
    if s.forced[v] {
        k = BOTTOM;
        c = 0;
    }
    if ok == BOTTOM || (ok == k && oc == c) { return; }
    if ok == CONST && k == CONST && oc != c {
        k = BOTTOM;
        c = 0;
    }
    if k < ok { return; }
    s.valK[v] = k;
    s.valC[v] = c;
    ref s.ssaWork.push(v);
}

fn evalCtl(view ir.Func f, ref S s, int b) {
    let k = f.bKind[b];
    if k == ir.BLOCK_PLAIN {
        markEdge(f, ref s, b, 0);
    } else if k == ir.BLOCK_IF {
        let c = f.bControls[b][0];
        let lk = s.valK[c];
        if lk == CONST {
            if (s.valC[c] & 1) != 0 { markEdge(f, ref s, b, 0); } else { markEdge(f, ref s, b, 1); }
        } else if lk == BOTTOM {
            markEdge(f, ref s, b, 0);
            markEdge(f, ref s, b, 1);
        }
    } else if k == ir.BLOCK_SWITCH {
        let c = f.bControls[b][0];
        let lk = s.valK[c];
        if lk == CONST {
            var kk = f.bSwitchVals[b].len();
            var i = 0;
            while i < f.bSwitchVals[b].len() {
                if eval.mask(f.vType[c], f.bSwitchVals[b][i]) == s.valC[c] {
                    kk = i;
                    break;
                }
                i += 1;
            }
            markEdge(f, ref s, b, kk);
        } else if lk == BOTTOM {
            var i = 0;
            while i < f.bSuccs[b].len() {
                markEdge(f, ref s, b, i);
                i += 1;
            }
        }
    }
}

fn evalV(view ir.Func f, ref S s, int v) {
    if s.valK[v] == BOTTOM { return; }
    let op = f.vOp[v];
    if op == ir.OP_CONST {
        set(ref s, v, CONST, eval.constBits(f, v));
        return;
    }
    if op == ir.OP_PHI {
        var rk = TOP;
        var rc = 0;
        let b = f.vBlock[v];
        ensureEdges(f, ref s, b);
        var j = 0;
        while j < f.vArgs[v].len() {
            let a = f.vArgs[v][j];
            let p = f.bPreds[b][j];
            if s.execE.get(edgeKey(p, s.predEdge[b][j])) < 0 || f.vOp[a] == ir.OP_UNDEF {
                j += 1;
                continue;
            }
            let lk = s.valK[a];
            if lk == BOTTOM {
                set(ref s, v, BOTTOM, 0);
                return;
            }
            if lk != TOP {
                if rk == TOP {
                    rk = lk;
                    rc = s.valC[a];
                } else if rc != s.valC[a] {
                    set(ref s, v, BOTTOM, 0);
                    return;
                }
            }
            j += 1;
        }
        if rk != TOP { set(ref s, v, rk, rc); }
        return;
    }
    if op == ir.OP_COPY {
        let a = f.vArgs[v][0];
        if s.valK[a] != TOP { set(ref s, v, s.valK[a], s.valC[a]); }
        return;
    }
    if !eval.isPure(op) || op == ir.OP_PARAM || op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR || op == ir.OP_UNDEF ||
        op == ir.OP_PTRADD || f.vType[v] == ir.VOID {
        set(ref s, v, BOTTOM, 0);
        return;
    }
    var args = List<int>();
    var top = false;
    var bottom = false;
    for a in f.vArgs[v] {
        let lk = s.valK[a];
        if lk == TOP {
            top = true;
        } else if lk == BOTTOM {
            bottom = true;
        }
        ref args.push(s.valC[a]);
    }
    // partial evaluation with an overdefined operand
    if bottom || top {
        var r = 0;
        if partialFold(f, s, v, ref r) {
            set(ref s, v, CONST, r);
            return;
        }
        if bottom { set(ref s, v, BOTTOM, 0); }
        return;
    }
    let at = if f.vArgs[v].len() > 0 { f.vType[f.vArgs[v][0]] } else { ir.VOID };
    var r = 0;
    if !eval.fold(op, f.vType[v], at, f.vAuxInt[v], args, ref r) {
        set(ref s, v, BOTTOM, 0);
        return;
    }
    set(ref s, v, CONST, r);
}

// partialFold folds ops whose result is fixed by one constant operand.
fn partialFold(view ir.Func f, view S s, int v, ref int r) : bool {
    let op = f.vOp[v];
    if op == ir.OP_AND || op == ir.OP_MUL {
        var i = 0;
        while i < 2 {
            let a = f.vArgs[v][i];
            if s.valK[a] == CONST && s.valC[a] == 0 {
                r = 0;
                return true;
            }
            i += 1;
        }
    } else if op == ir.OP_OR {
        var i = 0;
        while i < 2 {
            let a = f.vArgs[v][i];
            if s.valK[a] == CONST && s.valC[a] == eval.maxUnsigned(f.vType[v]) {
                r = s.valC[a];
                return true;
            }
            i += 1;
        }
    } else if op == ir.OP_SELECT {
        let c = f.vArgs[v][0];
        if s.valK[c] == CONST {
            let pick = if (s.valC[c] & 1) != 0 { f.vArgs[v][1] } else { f.vArgs[v][2] };
            r = s.valC[pick];
            return s.valK[pick] == CONST;
        }
        let a = f.vArgs[v][1];
        let b = f.vArgs[v][2];
        if s.valK[a] == CONST && s.valK[b] == CONST && s.valC[a] == s.valC[b] && s.valK[c] == BOTTOM {
            r = s.valC[a];
            return true;
        }
    }
    false
}
