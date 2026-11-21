// callslot: elides the copy after a call that returns an aggregate
// through a temporary (a port of compiler/opt/callslot.go); see the Go
// file for the conditions.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;

fn callSlot(view opt.Ctx c, ref ir.Func f) : bool {
    let u = analysis.users(f);
    var haveDom = false;
    var dom = analysis.emptyDom();
    var lf = analysis.loops(f, dom);
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        var i = 0;
        while i < vs.len() {
            let m = vs[i];
            let mi = i;
            i += 1;
            if f.vOp[m] != ir.OP_MEMCPY || f.vBlock[m] != b || f.vOp[f.vArgs[m][2]] != ir.OP_CONST { continue; }
            let t = f.vArgs[m][1];
            let n = f.constInt(f.vArgs[m][2]);
            if f.vOp[t] != ir.OP_ALLOCA || f.vAuxInt[t] != n || u.valueUsers(t).len() != 2 || u.controlUsers(t).len() != 0 { continue; }
            var call = -1;
            for w in u.valueUsers(t) {
                if w != m { call = w; }
            }
            if call < 0 || f.vOp[call] != ir.OP_CALL || f.vBlock[call] != b || f.index(call) >= mi { continue; }
            var k = -1;
            var j = 0;
            for a in f.vArgs[call] {
                if a == t { k = j; }
                j += 1;
            }
            let ci = c.funcIdx(f.vSym[call]);
            if k < 0 || ci < 0 || !opt.defined(c.m.funcs[ci]) || !c.paramNoCapture(f.vSym[call], k) { continue; }
            let d = f.vArgs[m][0];
            var off = 0;
            var ok = true;
            let a = alias.ptrBaseOff(f, d, ref off, ref ok);
            if !ok || f.vOp[a] != ir.OP_ALLOCA || off < 0 || off + n > f.vAuxInt[a] || a == t { continue; }
            // nothing between the call and the copy may touch a
            var clean = true;
            var q = f.index(call) + 1;
            while q < mi {
                let w = f.bValues[b][q];
                for x in f.vArgs[w] {
                    if baseOf(f, x) == a { clean = false; }
                }
                if f.vOp[w] == ir.OP_CALL || f.vOp[w] == ir.OP_CALLIND { clean = false; }
                q += 1;
            }
            for x in f.vArgs[call] {
                if baseOf(f, x) == a { clean = false; }
            }
            if !clean { continue; }
            if !haveDom {
                dom = analysis.dominators(f);
                lf = analysis.loops(f, dom);
                haveDom = true;
            }
            if lf.loopOf(b) >= 0 || !escapesOnlyAfter(f, a, m, u, dom) { continue; }
            // d must be computed before the call to be passed to it
            let db = f.vBlock[d];
            if (db == b && f.index(d) > f.index(call)) || (db != b && !dom.dominates(db, b)) { continue; }
            ref f.setArg(call, k, d);
            opt.killValue(ref f, m);
            changed = true;
        }
    }
    if changed {
        opt.compact(ref f);
        opt.dce(ref f);
    }
    changed
}

fn baseOf(view ir.Func f, int x) : int {
    var off = 0;
    var known = true;
    alias.memBase(f, x, ref off, ref known)
}

struct EA {
    int m;
    util.IntMap seen;
}

// escapesOnlyAfter reports whether every address-exposing use of alloca a
// (or of pointers derived from it) comes after value m.
fn escapesOnlyAfter(view ir.Func f, int a, int m, view analysis.UseInfo u, view analysis.DomTree dom) : bool {
    var e = EA { m: m, seen: util.IntMap.new() };
    eaWalk(f, u, dom, ref e, a)
}

fn after(view ir.Func f, view analysis.DomTree dom, int m, int w) : bool {
    if f.vBlock[w] == f.vBlock[m] { return f.index(w) > f.index(m); }
    dom.strictlyDominates(f.vBlock[m], f.vBlock[w])
}

fn eaWalk(view ir.Func f, view analysis.UseInfo u, view analysis.DomTree dom, ref EA e, int p) : bool {
    if e.seen.get(p) >= 0 { return true; }
    ref e.seen.put(p, 1);
    if u.controlUsers(p).len() > 0 { return false; }
    for w in u.valueUsers(p) {
        let op = f.vOp[w];
        if op == ir.OP_PTRADD || op == ir.OP_COPY {
            if f.vArgs[w][0] != p || !eaWalk(f, u, dom, ref e, w) { return false; }
        } else if op == ir.OP_LOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_STORE {
            if f.vArgs[w][1] == p && !after(f, dom, e.m, w) { return false; }
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        } else {
            if w != e.m && !after(f, dom, e.m, w) { return false; }
        }
    }
    true
}
