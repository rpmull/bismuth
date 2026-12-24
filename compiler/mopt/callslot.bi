// callslot: elides the copy after a call that returns an aggregate
// through a temporary (a port of compiler/opt/callslot.go); see the Go
// file for the conditions.

import util;
import mir.ir;
import mir.eval;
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
    if intoElement(c, ref f) { changed = true; }
    if changed {
        opt.compact(ref f);
        opt.dce(ref f);
    }
    changed
}

// ---------------------------------------------------------------- into a list element

// INTO_ELEMENT_PATH bounds the blocks from a call to the copy of its
// result that intoElement follows.
const INTO_ELEMENT_PATH = 4;

// INTO_ELEMENT_ROUNDS bounds the calls intoElement retargets in one run.
const INTO_ELEMENT_ROUNDS = 64;

// intoElement handles what callSlot leaves: a call returning an aggregate
// into a temporary that is then copied to an address computed after the
// call, such as a list element (`xs[i] = f()`: the element's address is
// loaded and bounds-checked after f returns). The call gets that address
// instead, so it writes the element itself, when
//
//   - the callee touches memory only through its result parameter (any
//     offset), its own private allocas, read-only globals and constant
//     ranges of its other pointer parameters (which it only reads), and
//     calls nothing that reads or writes memory or does IO, so it can
//     neither panic nor see the element other than through the result
//     parameter, nor change what the address is computed from;
//   - between the call and the copy there are only pure values and loads
//     in the call's own block (so the loads can move before the call, as
//     the callee writes only its result buffer), and branches whose other
//     side leaves the path (a bounds check's panic): the address and the
//     branch conditions are computed before the call, and the call writes
//     the temporary as before when the path to the copy is not taken;
//   - the element does not overlap a range of another parameter the
//     callee reads (the result parameter is no-alias in the callee): known
//     from the addresses, or else tested before the call, the copy then
//     staying behind a branch for when the test fails.
//
// So a panic still comes after the call, and the callee's reads see what
// they saw.
fn intoElement(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    var rounds = 0;
    while rounds < INTO_ELEMENT_ROUNDS {
        rounds += 1;
        if !intoElementOnce(c, ref f) { break; }
        changed = true;
    }
    changed
}

fn intoElementOnce(view opt.Ctx c, ref ir.Func f) : bool {
    let u = analysis.users(f);
    var cands = List<int>();
    for b in f.blocks {
        for m in f.bValues[b] {
            if f.vOp[m] != ir.OP_MEMCPY || f.vBlock[m] != b || f.vOp[f.vArgs[m][2]] != ir.OP_CONST { continue; }
            let t = f.vArgs[m][1];
            let n = f.constInt(f.vArgs[m][2]);
            if f.vOp[t] != ir.OP_ALLOCA || f.vAuxInt[t] != n || u.valueCount(t) != 2 || u.controlCount(t) != 0 { continue; }
            var call = -1;
            for w in u.valueUsers(t) {
                if w != m { call = w; }
            }
            if call < 0 || f.vOp[call] != ir.OP_CALL || f.vBlock[call] < 0 { continue; }
            ref cands.push(call);
            ref cands.push(m);
        }
    }
    var i = 0;
    while i < cands.len() {
        if tryIntoElement(c, ref f, cands[i], cands[i + 1]) { return true; }
        i += 2;
    }
    false
}

// tryIntoElement retargets call's result buffer (the temporary m copies
// from) to m's destination, as intoElement describes.
fn tryIntoElement(view opt.Ctx c, ref ir.Func f, int call, int m) : bool {
    let t = f.vArgs[m][1];
    let n = f.constInt(f.vArgs[m][2]);
    let d = f.vArgs[m][0];
    let b = f.vBlock[call];
    let mb = f.vBlock[m];
    if d == t || baseOf(f, d) == t { return false; }
    // the blocks from the call's to the copy's, each after the first
    // entered only from the one before
    var chain = List<int>();
    var x = mb;
    var steps = 0;
    while x != b {
        if steps >= INTO_ELEMENT_PATH || f.bPreds[x].len() != 1 { return false; }
        ref chain.push(x);
        x = f.bPreds[x][0];
        steps += 1;
    }
    ref chain.push(b);
    ref chain.reverse();
    if mb == b && f.index(m) < f.index(call) { return false; }
    // the branch conditions that lead on along the chain (sides: true
    // when the condition holds on the way)
    var conds = List<int>();
    var sides = List<bool>();
    var j = 0;
    while j + 1 < chain.len() {
        let p = chain[j];
        let nx = chain[j + 1];
        if f.bKind[p] == ir.BLOCK_IF {
            if f.bSuccs[p][0] != f.bSuccs[p][1] {
                ref conds.push(f.control(p));
                ref sides.push(f.bSuccs[p][0] == nx);
            }
        } else if f.bKind[p] != ir.BLOCK_PLAIN {
            return false;
        }
        j += 1;
    }
    // the values from the call to the copy, in order
    var path = List<int>();
    var on = util.IntMap.new();
    for cb in chain {
        var started = cb != b;
        for v in f.bValues[cb] {
            if cb == mb && v == m { break; }
            if started && f.vBlock[v] == cb {
                ref path.push(v);
                ref on.put(v, 1);
            }
            if v == call { started = true; }
        }
    }
    // what must move before the call: the address and the conditions
    var need = util.IntMap.new();
    if on.get(d) >= 0 { ref need.put(d, 1); }
    for cv in conds {
        if on.get(cv) >= 0 { ref need.put(cv, 1); }
    }
    var k = path.len() - 1;
    while k >= 0 {
        let v = path[k];
        k -= 1;
        if need.get(v) < 0 { continue; }
        for a in f.vArgs[v] {
            if a == call || a == t { return false; }
            if on.get(a) >= 0 { ref need.put(a, 1); }
        }
    }
    for v in path {
        let op = f.vOp[v];
        if need.get(v) >= 0 {
            if op == ir.OP_LOAD {
                if f.vBlock[v] != b { return false; }
            } else if !eval.isPure(op) || eval.canTrap(op) || op == ir.OP_PARAM {
                return false;
            }
        } else if !eval.isPure(op) && op != ir.OP_PHI {
            return false;
        }
    }
    // the callee
    let sym = f.vSym[call];
    var kk = -1;
    j = 0;
    for a in f.vArgs[call] {
        if a == t {
            if kk >= 0 { return false; }
            kk = j;
        } else if baseOf(f, a) == t {
            return false;
        }
        j += 1;
    }
    if kk < 0 || !c.paramNoCapture(sym, kk) { return false; }
    let ri = c.resIdx.get(sym);
    if ri < 0 || c.resParam[ri] != kk || c.resLo[ri].len() != f.vArgs[call].len() { return false; }
    let lo = c.resLo[ri];
    let hi = c.resHi[ri];
    // the other parameters' ranges the element may overlap
    let ai = alias.newInfo(c, f);
    let dl = alias.loc(f, d, n);
    var checks = List<int>();
    j = 0;
    while j < lo.len() {
        if j != kk && hi[j] > lo[j] {
            var al = alias.loc(f, f.vArgs[call][j], hi[j] - lo[j]);
            al.off += lo[j];
            if alias.mayAlias(ai, f, dl, al) { ref checks.push(j); }
        }
        j += 1;
    }
    if checks.len() > 0 && c.size { return false; }

    // move the needed values before the call, in order
    var moved = List<int>();
    for v in path {
        if need.get(v) >= 0 { ref moved.push(v); }
    }
    for cb in chain {
        var keep = List<int>();
        for v in f.bValues[cb] {
            if need.get(v) < 0 { ref keep.push(v); }
        }
        f.bValues[cb] = keep;
    }
    for v in moved {
        ref f.insertAt(b, f.index(call), v);
    }
    // the test that the element overlaps none of the ranges read
    var ok = -1;
    if checks.len() > 0 {
        let nk = ref f.constIntValue(ir.I64, n);
        let end = opt.insertBefore2(ref f, call, ir.OP_PTRADD, ir.PTR, d, nk);
        for p in checks {
            let a = f.vArgs[call][p];
            var from = a;
            if lo[p] != 0 {
                let lk = ref f.constIntValue(ir.I64, lo[p]);
                from = opt.insertBefore2(ref f, call, ir.OP_PTRADD, ir.PTR, a, lk);
            }
            let hk = ref f.constIntValue(ir.I64, hi[p]);
            let to = opt.insertBefore2(ref f, call, ir.OP_PTRADD, ir.PTR, a, hk);
            let below = opt.insertBefore2(ref f, call, ir.OP_ICMP, ir.I1, end, from);
            f.vAuxInt[below] = ir.PRED_ULE;
            let above = opt.insertBefore2(ref f, call, ir.OP_ICMP, ir.I1, to, d);
            f.vAuxInt[above] = ir.PRED_ULE;
            let apart = opt.insertBefore2(ref f, call, ir.OP_OR, ir.I1, below, above);
            ok = if ok < 0 { apart } else { opt.insertBefore2(ref f, call, ir.OP_AND, ir.I1, ok, apart) };
        }
    }
    // the buffer: the element when the copy will be reached (and the test
    // holds), else the temporary
    var dst = d;
    if ok >= 0 { dst = opt.insertBefore(ref f, call, ir.OP_SELECT, ir.PTR, [ok, d, t]); }
    var q = conds.len() - 1;
    while q >= 0 {
        dst = if sides[q] {
            opt.insertBefore(ref f, call, ir.OP_SELECT, ir.PTR, [conds[q], dst, t])
        } else {
            opt.insertBefore(ref f, call, ir.OP_SELECT, ir.PTR, [conds[q], t, dst])
        };
        q -= 1;
    }
    ref f.setArg(call, kk, dst);
    if ok < 0 {
        opt.killValue(ref f, m);
        return true;
    }
    // mb: ... If ok -> rest, copy; copy: m -> rest; rest: what followed m
    let rest = ref f.newBlock(f.bKind[mb]);
    let cp = ref f.newBlock(ir.BLOCK_PLAIN);
    let mi = f.index(m);
    var before = List<int>();
    var after = List<int>();
    var i = 0;
    for v in f.bValues[mb] {
        // (values already deleted stay deleted)
        if f.vBlock[v] == mb {
            if i < mi {
                ref before.push(v);
            } else if i > mi {
                ref after.push(v);
                f.vBlock[v] = rest;
            }
        }
        i += 1;
    }
    f.bValues[mb] = before;
    f.bValues[rest] = after;
    ref f.bValues[cp].push(m);
    f.vBlock[m] = cp;
    f.bControls[rest] = f.bControls[mb];
    f.bControls[mb] = List<int>();
    f.bSwitchVals[rest] = f.bSwitchVals[mb];
    f.bSwitchVals[mb] = List<int>();
    f.bLikely[rest] = f.bLikely[mb];
    f.bPos[rest] = f.bPos[mb];
    f.bPos[cp] = f.bPos[mb];
    f.bSuccs[rest] = f.bSuccs[mb];
    for s in f.bSuccs[rest] {
        var r = 0;
        while r < f.bPreds[s].len() {
            if f.bPreds[s][r] == mb { f.bPreds[s][r] = rest; }
            r += 1;
        }
    }
    f.bSuccs[mb] = List<int>();
    f.bKind[mb] = ir.BLOCK_IF;
    ref f.setControl(mb, ok);
    f.bLikely[mb] = 1;
    ref f.addEdge(mb, rest);
    ref f.addEdge(mb, cp);
    ref f.addEdge(cp, rest);
    true
}

// computeResultOnly records, for each of the defined functions fs that
// resultOnly holds for, the parameter it writes through and the ranges of
// the others it reads (c.res*), for intoElement: per-function passes see
// only the module's attributes and cannot read other functions' bodies.
fn computeResultOnly(ref opt.Ctx c, view List<int> fs) {
    c.resIdx = util.StrMap.new();
    c.resParam = List<int>();
    c.resLo = List<List<int>>();
    c.resHi = List<List<int>>();
    // each function is looked at alone, against attributes already fixed:
    // on every core, then recorded in fs order
    var outs = List<ResOut>.withCapacity(fs.len());
    for fi in fs { ref outs.push(ResOut { fi: fi }); }
    if c.trace || c.verify || outs.len() < 2 {
        for o in ref outs { o.ok = resultOnly(c, c.m.funcs[o.fi], ref o.k, ref o.lo, ref o.hi); }
    } else {
        parallel for o in ref outs {
            o.ok = resultOnly(c, c.m.funcs[o.fi], ref o.k, ref o.lo, ref o.hi);
        }
    }
    for o in ref outs {
        if !o.ok { continue; }
        ref c.resIdx.put(c.m.funcs[o.fi].name, c.resParam.len());
        ref c.resParam.push(o.k);
        ref c.resLo.push(mem.take(o.lo));
        ref c.resHi.push(mem.take(o.hi));
    }
}

struct ResOut {
    int fi;
    bool ok = false;
    int k = -1;
    List<int> lo = List<int>();
    List<int> hi = List<int>();
}

// resultOnly reports whether g writes memory only through one parameter
// (k: its result buffer, at any offset, which it may also read) and its
// private allocas, reads besides those only read-only globals and constant
// ranges of its other parameters ([lo[j], hi[j]) of parameter j; empty
// when hi[j] <= lo[j]), and calls only functions that touch no memory and
// do no IO.
fn resultOnly(view opt.Ctx c, view ir.Func g, ref int k, ref List<int> lo, ref List<int> hi) : bool {
    k = -1;
    lo = List<int>();
    hi = List<int>();
    // the parameters' values (paramValues may have been dropped)
    var pv = List<int>();
    for p in g.params {
        ref lo.push(int.max);
        ref hi.push(int.min);
        ref pv.push(-1);
    }
    for v in g.bValues[g.entry()] {
        if g.vOp[v] == ir.OP_PARAM && g.vAuxInt[v] >= 0 && g.vAuxInt[v] < pv.len() { pv[g.vAuxInt[v]] = v; }
    }
    let ai = alias.newInfo(c, g);
    // the one parameter written
    for b in g.blocks {
        for v in g.bValues[b] {
            let op = g.vOp[v];
            if op != ir.OP_STORE && op != ir.OP_MEMSET && op != ir.OP_MEMCPY && op != ir.OP_MEMMOVE { continue; }
            let base = alias.writeLoc(g, v).base;
            if base < 0 { return false; }
            if alias.nonEscapingAlloca(ai, g, base) { continue; }
            var w = -1;
            var j = 0;
            while j < pv.len() {
                if pv[j] == base { w = j; }
                j += 1;
            }
            if w < 0 || (k >= 0 && k != w) { return false; }
            k = w;
        }
    }
    if k < 0 { return false; }
    for b in g.blocks {
        for v in g.bValues[b] {
            let op = g.vOp[v];
            if op == ir.OP_CALL {
                let sym = g.vSym[v];
                let a = c.attrs(sym);
                if a >= 0 {
                    if !c.aNoWrite[a] || !c.aNoRead[a] || !c.aNoIO[a] { return false; }
                } else if !alias.isImport(c, sym) || !alias.libcNoWrite(sym) || !alias.libcNoRead(sym) || !alias.libcNoIO(sym) {
                    return false;
                }
            } else if op == ir.OP_STORE || op == ir.OP_MEMSET {
                if !resultOrPrivate(ai, g, pv[k], alias.writeLoc(g, v).base) { return false; }
            } else if op == ir.OP_LOAD {
                if !readable(c, ai, g, pv, k, alias.typedLoc(g, g.vArgs[v][0], g.vType[v]), ref lo, ref hi) { return false; }
            } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
                if !resultOrPrivate(ai, g, pv[k], alias.writeLoc(g, v).base) { return false; }
                if !readable(c, ai, g, pv, k, alias.loc(g, g.vArgs[v][1], alias.constLen(g, g.vArgs[v][2])), ref lo, ref hi) { return false; }
            } else if !eval.isPure(op) && op != ir.OP_PHI && op != ir.OP_ALLOCA {
                // indirect calls, atomics, fences
                return false;
            }
        }
    }
    true
}

fn resultOrPrivate(view alias.Info ai, view ir.Func g, int res, int base) : bool {
    base >= 0 && (base == res || alias.nonEscapingAlloca(ai, g, base))
}

// readable records a read of l in the ranges of the parameters, or
// reports that it may read other memory.
fn readable(view opt.Ctx c, view alias.Info ai, view ir.Func g, view List<int> pv, int k, view alias.Loc l, ref List<int> lo, ref List<int> hi) : bool {
    if l.base < 0 { return false; }
    if resultOrPrivate(ai, g, pv[k], l.base) || alias.roGlobal(c, g, l.base) { return true; }
    var j = 0;
    while j < pv.len() {
        if pv[j] == l.base {
            if !l.known || l.size < 0 { return false; }
            lo[j] = min(lo[j], l.off);
            hi[j] = max(hi[j], l.off + l.size);
            return true;
        }
        j += 1;
    }
    false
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
