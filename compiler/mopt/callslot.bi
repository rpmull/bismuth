// callslot: elides the copy after a call that returns an aggregate
// through a temporary (a port of compiler/opt/callslot.go); see the Go
// file for the conditions.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;

fn callSlot(view opt.Ctx c, ref ir.Func f) : bool {
    let fwd = copyForward(c, ref f);
    let u = analysis.users(f);
    var haveDom = false;
    var dom = analysis.emptyDom();
    var lf = analysis.loops(f, dom);
    var changed = fwd;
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
            if f.vOp[t] != ir.OP_ALLOCA || f.vAuxInt[t] != n || u.valueCount(t) != 2 || u.controlCount(t) != 0 { continue; }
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

// COPY_FORWARD_SCAN bounds how many values copyForward looks back over
// for what wrote a copy's source.
const COPY_FORWARD_SCAN = 256;

// COPY_FORWARD_MAX is the largest copy copyForward turns into the stores
// that wrote its source.
const COPY_FORWARD_MAX = 256;

// copyForward makes a copy of bytes another copy or a few stores wrote
// read them where they come from. After memcpy(a, s, n), a later copy
// reading bytes of a that memcpy wrote reads them from s instead, when
// nothing between the two may write a or s; a copy of bytes that stores
// wrote (no more than one per eight bytes) becomes the same stores to its
// destination. It looks back through the copy's block and the
// single-predecessor blocks before it. The copy into a is then often only
// written, and DSE drops it, so a struct returned into a local and
// assigned on, a list element copied through a temporary, or a vector
// stored to a temporary and copied on, is copied or stored once.
fn copyForward(view opt.Ctx c, ref ir.Func f) : bool {
    let ai = alias.newInfo(c, f);
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        var mi = 0;
        while mi < vs.len() {
            let m = vs[mi];
            mi += 1;
            if f.vBlock[m] != b || (f.vOp[m] != ir.OP_MEMCPY && f.vOp[m] != ir.OP_MEMMOVE) { continue; }
            let n = alias.constLen(f, f.vArgs[m][2]);
            if n <= 0 || n > COPY_FORWARD_MAX { continue; }
            let rl = alias.loc(f, f.vArgs[m][1], n);
            if !rl.known { continue; }
            // what last wrote rl before m: one copy covering it, or stores
            // that between them cover it; and the values passed on the way
            var path = List<int>();
            var stores = List<int>();
            var covered = util.bools(n, false);
            var left = n;
            var src = -1;
            var ok = false;
            var cb = b;
            var i = f.index(m) - 1;
            var steps = 0;
            while steps < COPY_FORWARD_SCAN {
                if i < 0 {
                    if f.bPreds[cb].len() != 1 { break; }
                    cb = f.bPreds[cb][0];
                    if cb == b { break; }
                    i = f.bValues[cb].len() - 1;
                    continue;
                }
                let w = f.bValues[cb][i];
                i -= 1;
                steps += 1;
                if f.vBlock[w] != cb { continue; }
                if !alias.writes(ai, c, f, w, rl) {
                    ref path.push(w);
                    continue;
                }
                let wl = alias.writeLoc(f, w);
                if f.vOp[w] == ir.OP_MEMCPY && stores.len() == 0 && alias.mustCover(f, wl, rl) {
                    src = w;
                    ok = true;
                    break;
                }
                if f.vOp[w] != ir.OP_STORE || !alias.mustCover(f, rl, wl) { break; }
                // a store inside rl: bytes a later store wrote are its
                // own; one partly overwritten is not taken apart
                var fresh = 0;
                var j = wl.off - rl.off;
                while j < wl.off - rl.off + wl.size {
                    if !covered[j] { fresh += 1; }
                    j += 1;
                }
                if fresh == 0 { continue; }
                if fresh != wl.size { break; }
                j = wl.off - rl.off;
                while j < wl.off - rl.off + wl.size {
                    covered[j] = true;
                    j += 1;
                }
                ref stores.push(w);
                left -= wl.size;
                if left == 0 {
                    ok = true;
                    break;
                }
            }
            if !ok { continue; }
            if src < 0 {
                if stores.len() > max(n / 8, 1) { continue; }
                for w in stores {
                    let off = alias.writeLoc(f, w).off - rl.off;
                    var d = f.vArgs[m][0];
                    if off != 0 {
                        let k = ref f.constIntValue(ir.I64, off);
                        d = opt.insertBefore2(ref f, m, ir.OP_PTRADD, ir.PTR, d, k);
                    }
                    opt.insertBefore2(ref f, m, ir.OP_STORE, ir.VOID, d, f.vArgs[w][1]);
                }
                opt.killValue(ref f, m);
                // typed stores where an untyped copy was
                f.punned = true;
                changed = true;
                continue;
            }
            let wl = alias.writeLoc(f, src);
            let sl = alias.loc(f, f.vArgs[src][1], wl.size);
            if alias.mayAlias(ai, f, sl, wl) { continue; }
            var clean = true;
            for w in path {
                if alias.writes(ai, c, f, w, sl) {
                    clean = false;
                    break;
                }
            }
            if !clean { continue; }
            var from = f.vArgs[src][1];
            let delta = rl.off - wl.off;
            if delta != 0 {
                let k = ref f.constIntValue(ir.I64, delta);
                from = opt.insertBefore2(ref f, m, ir.OP_PTRADD, ir.PTR, from, k);
            }
            // the destination could not overlap a, but may overlap s
            if f.vOp[m] == ir.OP_MEMCPY && alias.mayAlias(ai, f, alias.loc(f, f.vArgs[m][0], n), alias.loc(f, from, n)) { f.vOp[m] = ir.OP_MEMMOVE; }
            ref f.setArg(m, 1, from);
            changed = true;
        }
    }
    if changed { opt.compact(ref f); }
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
    if u.controlCount(p) > 0 { return false; }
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
