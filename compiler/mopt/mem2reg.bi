// mem2reg: promotes scalar allocas to SSA values (a port of
// compiler/opt/mem2reg.go).

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.cfg;

// promotable reports whether alloca a is only loaded and stored as a
// whole value of one type (a scalar, or a vector filling the slot), and
// returns that type (-1 if not).
fn promotable(view ir.Func f, int a, view analysis.UseInfo u) : int {
    if u.controlCount(a) > 0 { return -1; }
    var t = ir.VOID;
    for w in u.valueUsers(a) {
        var wt = ir.VOID;
        let op = f.vOp[w];
        if op == ir.OP_LOAD {
            wt = f.vType[w];
        } else if op == ir.OP_STORE && f.vArgs[w][0] == a && f.vArgs[w][1] != a {
            wt = f.vType[f.vArgs[w][1]];
        } else {
            return -1;
        }
        if t == ir.VOID {
            t = wt;
        } else if t != wt {
            return -1;
        }
    }
    if t == ir.VOID { t = ir.I64; }
    if ir.size(t) > f.vAuxInt[a] { return -1; }
    // a vector slot is promoted only when every access is the whole slot
    // as one vector type (a struct temporary of a SIMD type after SLP)
    if ir.isVec(t) && ir.size(t) != f.vAuxInt[a] { return -1; }
    t
}

struct M2R {
    List<int> allocs;
    List<int> types;
    util.IntMap idx;        // alloca -> index
    util.IntMap phiOf;      // phi -> alloca index
    util.IntMap undefs;     // type -> undef value
    List<int> dbgVar;
    bool hasDbg;
    List<int> cur;
    // undo: pairs (alloca index, value before) of each change to cur, so
    // the walk can give a block's changes back when it leaves the block
    List<int> undo;
    analysis.DomTree dom;
}

// setCur makes v the current value of alloca ai, and logs the old one.
fn setCur(ref M2R s, int ai, int v) {
    ref s.undo.push(ai);
    ref s.undo.push(s.cur[ai]);
    s.cur[ai] = v;
}

fn undef(ref ir.Func f, ref M2R s, int t) : int {
    let have = s.undefs.get(t);
    if have >= 0 { return have; }
    let v = ref f.newValue0(ir.OP_UNDEF, t);
    let e = f.entry();
    ref f.insertAt(e, f.numPhis(e), v);
    ref s.undefs.put(t, v);
    v
}

fn noteDbg(ref ir.Func f, view M2R s, int ai, int val0) {
    if s.hasDbg && s.dbgVar[ai] >= 0 {
        var val = val0;
        while f.vOp[val] == ir.OP_COPY { val = f.vArgs[val][0]; }
        ref f.dbgVar.push(s.dbgVar[ai]);
        ref f.dbgVal.push(val);
    }
}

// mem2Reg promotes scalar allocas to SSA values (pruned by DCE).
fn mem2Reg(ref ir.Func f) : bool {
    cfg.removeUnreachable(ref f);
    let u = analysis.users(f);
    var s = M2R {
        allocs: List<int>(), types: List<int>(), idx: util.IntMap.new(), phiOf: util.IntMap.new(), undefs: util.IntMap.new(),
        dbgVar: List<int>(), hasDbg: false, cur: List<int>(), undo: List<int>(), dom: analysis.emptyDom(),
    };
    let evs = f.bValues[f.entry()];
    for v in evs {
        if f.vOp[v] != ir.OP_ALLOCA { continue; }
        let t = promotable(f, v, u);
        if t >= 0 {
            ref s.idx.put(v, s.allocs.len());
            ref s.allocs.push(v);
            ref s.types.push(t);
        }
    }
    if s.allocs.len() == 0 { return false; }
    // debug information: the variable each promoted slot held, if any
    if f.dvName.len() > 0 {
        s.hasDbg = true;
        s.dbgVar = util.ints(s.allocs.len(), -1);
        var vi = 0;
        while vi < f.dvName.len() {
            let sl = f.dvSlot[vi];
            if sl >= 0 {
                let ai = s.idx.get(sl);
                if ai >= 0 {
                    s.dbgVar[ai] = vi;
                    f.dvSlot[vi] = -1;
                }
            }
            vi += 1;
        }
    }
    s.dom = analysis.dominators(f);
    let df = analysis.frontiers(s.dom, f);

    // create the placeholders up front
    for t in s.types { undef(ref f, ref s, t); }

    // phi placement: the new phis of each block are put in front of it
    // in one pass at the end, as a shift of a large block for each phi is
    // quadratic
    var pending = List<List<int>>();
    var bi = 0;
    while bi < f.numBlocks() {
        ref pending.push(List<int>());
        bi += 1;
    }
    var ai = 0;
    while ai < s.allocs.len() {
        let a = s.allocs[ai];
        var defs = List<int>();
        var seen = util.bools(f.numBlocks(), false);
        for w in u.valueUsers(a) {
            let wb = f.vBlock[w];
            if f.vOp[w] == ir.OP_STORE && !seen[wb] {
                seen[wb] = true;
                ref defs.push(wb);
            }
        }
        var has = util.bools(f.numBlocks(), false);
        var work = defs;
        while work.len() > 0 {
            let b = work[work.len() - 1];
            ref work.pop();
            for y in df[b] {
                if has[y] { continue; }
                has[y] = true;
                let phi = ref f.newValue0(ir.OP_PHI, s.types[ai]);
                let un = undef(ref f, ref s, s.types[ai]);
                var k = 0;
                while k < f.bPreds[y].len() {
                    ref f.addArg(phi, un);
                    k += 1;
                }
                f.vBlock[phi] = y;
                ref pending[y].push(phi);
                ref s.phiOf.put(phi, ai);
                noteDbg(ref f, s, ai, phi);
                if !seen[y] {
                    seen[y] = true;
                    ref work.push(y);
                }
            }
        }
        ai += 1;
    }
    bi = 0;
    while bi < pending.len() {
        let n = pending[bi].len();
        if n > 0 {
            // the last phi made goes first, as with an insert at 0 for each
            var vals = List<int>();
            var k = n - 1;
            while k >= 0 {
                ref vals.push(pending[bi][k]);
                k -= 1;
            }
            for v in f.bValues[bi] { ref vals.push(v); }
            f.bValues[bi] = vals;
        }
        bi += 1;
    }

    // renaming
    s.cur = util.ints(s.allocs.len(), -1);
    rename(ref f, ref s, f.entry());
    for a in s.allocs { opt.killValue(ref f, a); }
    opt.compact(ref f);
    opt.copyElim(ref f);
    opt.dce(ref f);
    true
}

// RenameFrame is a block of the walk: the length of the undo log before
// it and its next child.
struct RenameFrame {
    int b;
    int mark;
    int next;
}

// rename walks the dominator tree with a stack of its own and no recursion:
// the tree of a long chain of blocks is as deep as the chain, which
// overflows the thread's stack. Leaving a block undoes its changes to cur
// from the log: a copy of cur in each frame was depth times allocas in
// memory (gigabytes for a large C function).
fn rename(ref ir.Func f, ref M2R s, int root) {
    var st = List<RenameFrame>();
    ref st.push(RenameFrame { b: root, mark: s.undo.len(), next: 0 });
    renameBlock(ref f, ref s, root);
    while st.len() > 0 {
        let top = st.len() - 1;
        let b = st[top].b;
        let next = st[top].next;
        if next < s.dom.childrenOf(b).len() {
            let c = s.dom.childrenOf(b)[next];
            st[top].next = next + 1;
            ref st.push(RenameFrame { b: c, mark: s.undo.len(), next: 0 });
            renameBlock(ref f, ref s, c);
        } else {
            let mark = st[top].mark;
            while s.undo.len() > mark {
                let n = s.undo.len();
                s.cur[s.undo[n - 2]] = s.undo[n - 1];
                ref s.undo.truncate(n - 2);
            }
            let _ = ref st.pop();
        }
    }
}

// renameBlock gives the loads of block b their values and the phis of its
// successors their arguments.
fn renameBlock(ref ir.Func f, ref M2R s, int b) {
    let vs = f.bValues[b];
    for v in vs {
        let op = f.vOp[v];
        if op == ir.OP_PHI {
            let ai = s.phiOf.get(v);
            if ai >= 0 { setCur(ref s, ai, v); }
            continue;
        }
        if op == ir.OP_LOAD {
            let ai = s.idx.get(f.vArgs[v][0]);
            if ai >= 0 {
                var val = s.cur[ai];
                if val < 0 { val = undef(ref f, ref s, s.types[ai]); }
                ref f.becomeCopy(v, val);
            }
        } else if op == ir.OP_STORE {
            let ai = s.idx.get(f.vArgs[v][0]);
            if ai >= 0 {
                setCur(ref s, ai, f.vArgs[v][1]);
                noteDbg(ref f, s, ai, f.vArgs[v][1]);
                opt.killValue(ref f, v);
            }
        }
    }
    var i = 0;
    while i < f.bSuccs[b].len() {
        let sb = f.bSuccs[b][i];
        let j = f.edgePredIndex(b, i);
        let svs = f.bValues[sb];
        for phi in svs {
            if f.vOp[phi] != ir.OP_PHI { break; }
            let ai = s.phiOf.get(phi);
            if ai >= 0 {
                var val = s.cur[ai];
                if val < 0 { val = undef(ref f, ref s, s.types[ai]); }
                ref f.setArg(phi, j, val);
            }
        }
        i += 1;
    }
}
