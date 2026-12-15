// loops: loop canonicalization, LICM, rotation, full unrolling by
// peeling and strength reduction (a port of compiler/opt/loops.go).

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.sccp;
import mopt.combine;
import mopt.alias;
import mopt.ssaupdate;

// ---------------------------------------------------------------- loop canonicalization

// dirtyRelated reports whether l, one of its ancestors or one of its
// descendants is marked.
fn dirtyRelated(view analysis.LoopForest lf, view List<bool> dirty, int l) : bool {
    var p = l;
    while p != -1 {
        if dirty[p] { return true; }
        p = lf.parent[p];
    }
    dirtyDown(lf, dirty, l)
}

fn dirtyDown(view analysis.LoopForest lf, view List<bool> dirty, int x) : bool {
    if dirty[x] { return true; }
    for c in lf.children[x] {
        if dirtyDown(lf, dirty, c) { return true; }
    }
    false
}

// A loop with more back edges than MAX_LATCHES keeps them: a dispatch loop
// (`loop { match st { ... } }`, an interpreter) has one for every arm, and
// a shared latch would need a phi for every variable of the loop, merging
// what each arm left unchanged, in front of the header's own phis. The
// allocator then moves every variable twice an iteration (a state machine
// of 600 states over 200 variables ran 7 times slower than without, #855).
// The passes that need a single latch leave such a loop alone; there is no
// counted loop to rotate or unroll in one.
const MAX_LATCHES = 8;

// loopSimplify gives every natural loop a preheader, a single latch (but
// see MAX_LATCHES) and dedicated exit blocks.
fn loopSimplify(ref ir.Func f) : bool {
    var lc = LoopCtx { dom: analysis.emptyDom(), lf: analysis.emptyLoops() };
    simplifyLoops(ref f, ref lc)
}

// simplifyLoops is loopSimplify that also leaves in lc the dominator tree
// and loops of f as it returns it, when its last sweep changed nothing
// (else lc.dom is empty and lc.lf too).
fn simplifyLoops(ref ir.Func f, ref LoopCtx lc) : bool {
    cfg.removeUnreachable(ref f);
    var changed = false;
    var sweep = 0;
    while sweep < 64 {
        var dom = analysis.dominators(f);
        var lf = analysis.loops(f, dom);
        // loops whose structure changed this sweep; their relatives' block
        // sets are stale until the next sweep
        var dirty = util.bools(lf.count(), false);
        var did = false;
        var l = 0;
        while l < lf.count() {
            let h = lf.header[l];
            if h == f.entry() || dirtyRelated(lf, dirty, l) {
                l += 1;
                continue;
            }
            var fixed = false;
            // preheader
            if lf.preheader(f, l) == -1 {
                var outside = List<int>();
                for p in f.bPreds[h] {
                    if !lf.contains(l, p) { ref outside.push(p); }
                }
                if outside.len() > 0 {
                    analysis.splitPreds(ref f, h, outside);
                    fixed = true;
                }
            }
            // single latch
            if !fixed {
                let lat = lf.latches(f, l);
                if lat.len() > 1 && lat.len() <= MAX_LATCHES {
                    analysis.splitPreds(ref f, h, lat);
                    fixed = true;
                }
            }
            // dedicated exits
            if !fixed {
                let exits = lf.exitBlocks(f, l);
                for e in exits {
                    var inl = List<int>();
                    var out = false;
                    for p in f.bPreds[e] {
                        if lf.contains(l, p) { ref inl.push(p); } else { out = true; }
                    }
                    if out && inl.len() > 0 {
                        analysis.splitPreds(ref f, e, inl);
                        fixed = true;
                    }
                }
            }
            if fixed {
                dirty[l] = true;
                did = true;
            }
            l += 1;
        }
        if !did {
            lc.dom = mem.take(dom);
            lc.lf = mem.take(lf);
            break;
        }
        changed = true;
        sweep += 1;
    }
    changed
}

// LoopCtx bundles the analyses loop passes use.
struct LoopCtx {
    analysis.DomTree dom;
    analysis.LoopForest lf;
}

fn newLoopCtx(ref ir.Func f) : LoopCtx {
    var lc = LoopCtx { dom: analysis.emptyDom(), lf: analysis.emptyLoops() };
    simplifyLoops(ref f, ref lc);
    if lc.dom.order.len() == 0 {
        // 64 sweeps that all changed something: analyze what is left
        lc.dom = analysis.dominators(f);
        lc.lf = analysis.loops(f, lc.dom);
    }
    lc
}

// definedIn reports whether v is defined inside loop l.
fn definedIn(view ir.Func f, view analysis.LoopForest lf, int l, int v) : bool {
    let b = f.vBlock[v];
    b >= 0 && lf.contains(l, b)
}

// guaranteedToExecute reports whether block b runs on every iteration of
// l before the loop can be left.
fn guaranteedToExecute(view ir.Func f, view LoopCtx lc, int l, int b) : bool {
    for e in lc.lf.exitingBlocks(f, l) {
        if !lc.dom.dominates(b, e) { return false; }
    }
    for lt in lc.lf.latches(f, l) {
        if !lc.dom.dominates(b, lt) { return false; }
    }
    true
}

// ---------------------------------------------------------------- LICM

fn cbitsOk(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST }

fn safeToSpeculate(view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    if !eval.isPure(op) { return false; }
    if op == ir.OP_PARAM || op == ir.OP_PHI || op == ir.OP_ALLOCA || op == ir.OP_COPY || op == ir.OP_CONST || op == ir.OP_UNDEF {
        return false;
    }
    if op == ir.OP_UDIV || op == ir.OP_UREM {
        let d = f.vArgs[v][1];
        return cbitsOk(f, d) && eval.constBits(f, d) != 0;
    }
    if op == ir.OP_SDIV || op == ir.OP_SREM {
        let d = f.vArgs[v][1];
        if !cbitsOk(f, d) { return false; }
        let c = eval.constBits(f, d);
        return c != 0 && c != eval.maxUnsigned(f.vType[v]);
    }
    if op == ir.OP_FPTOSI || op == ir.OP_FPTOUI { return false; }
    true
}

// dereferenceable reports whether a load of n bytes from p cannot trap (p
// is a constant offset into an alloca or a defined global).
fn dereferenceable(view opt.Ctx c, view ir.Func f, int p, int n) : bool {
    var off = 0;
    var ok = true;
    let base = alias.ptrBaseOff(f, p, ref off, ref ok);
    if !ok || off < 0 { return false; }
    let op = f.vOp[base];
    if op == ir.OP_ALLOCA { return off + n <= f.vAuxInt[base]; }
    if op == ir.OP_GLOBALADDR {
        let gi = c.m.globalIndex(f.vSym[base]);
        if gi < 0 || c.m.globals[gi].linkage == ir.LINK_IMPORT { return false; }
        var size = c.m.globals[gi].size;
        if c.m.globals[gi].data.len() > size { size = c.m.globals[gi].data.len(); }
        return off + n <= size;
    }
    false
}

fn loopWrites(view alias.Info ai, view opt.Ctx c, view ir.Func f, view List<int> writers, view alias.Loc lo) : bool {
    for w in writers {
        if alias.writes(ai, c, f, w, lo) { return true; }
    }
    false
}

// licm hoists loop-invariant computations (including loads of locations
// the loop cannot write, and calls to pure functions) to the preheader.
fn licm(view opt.Ctx c, ref ir.Func f) : bool {
    let lc = newLoopCtx(ref f);
    if lc.lf.count() == 0 { return false; }
    let ai = alias.newInfoDom(c, f, lc.dom);
    var changed = false;
    var l = 0;
    while l < lc.lf.count() {
        let ph = lc.lf.preheader(f, l);
        if ph == -1 {
            l += 1;
            continue;
        }
        // memory writers in the loop
        var writers = List<int>();
        for b in lc.lf.blocks[l] {
            for v in f.bValues[b] {
                if ir.hasSideEffects(f.vOp[v]) { ref writers.push(v); }
            }
        }
        let order = blocksInDomOrder(lc, l);
        var again = true;
        while again {
            again = false;
            for b in order {
                var i = 0;
                while i < f.bValues[b].len() {
                    let v = f.bValues[b][i];
                    if f.vBlock[v] != b {
                        i += 1;
                        continue;
                    }
                    var inv = true;
                    for a in f.vArgs[v] {
                        if definedIn(f, lc.lf, l, a) {
                            inv = false;
                            break;
                        }
                    }
                    if !inv {
                        i += 1;
                        continue;
                    }
                    var ok = false;
                    let op = f.vOp[v];
                    if op == ir.OP_LOAD {
                        let lo = alias.typedLoc(f, f.vArgs[v][0], f.vType[v]);
                        if !loopWrites(ai, c, f, writers, lo) &&
                            (dereferenceable(c, f, f.vArgs[v][0], ir.size(f.vType[v])) || guaranteedToExecute(f, lc, l, b)) {
                            ok = true;
                        }
                    } else if op == ir.OP_CALL {
                        let a = c.attrs(f.vSym[v]);
                        if c.removable(f.vSym[v]) {
                            if c.aNoRead[a] || !callReadsLoopWritten(ai, c, f, writers, v) { ok = guaranteedToExecute(f, lc, l, b); }
                        }
                    } else {
                        // constants go too: values computed from them
                        // (a field's offset) are then invariant
                        ok = op == ir.OP_CONST || safeToSpeculate(f, v);
                    }
                    if !ok {
                        i += 1;
                        continue;
                    }
                    // move v to the end of the preheader
                    ir.removeAt(ref f.bValues[b], i);
                    f.vBlock[v] = ph;
                    ref f.bValues[ph].push(v);
                    changed = true;
                    again = true;
                }
            }
        }
        l += 1;
    }
    changed
}

fn callReadsLoopWritten(view alias.Info ai, view opt.Ctx c, view ir.Func f, view List<int> writers, int call) : bool {
    // a NoWrite call may read anything; it is invariant only if the loop
    // writes nothing that escapes
    for w in writers {
        if w == call { continue; }
        let op = f.vOp[w];
        if op == ir.OP_CALL {
            let a = c.attrs(f.vSym[w]);
            if a >= 0 && c.aNoWrite[a] { continue; }
            return true;
        }
        if op == ir.OP_CALLIND || op == ir.OP_FENCE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICCAS || op == ir.OP_ATOMICXCHG ||
            op == ir.OP_ATOMICSTORE {
            return true;
        }
        let wl = alias.writeLoc(f, w);
        if wl.base >= 0 && !alias.nonEscapingAlloca(ai, f, wl.base) { return true; }
    }
    false
}

fn blocksInDomOrder(view LoopCtx lc, int l) : List<int> {
    var out = List<int>();
    for b in lc.dom.order {
        if lc.lf.contains(l, b) { ref out.push(b); }
    }
    out
}

// ---------------------------------------------------------------- loop rotation

const ROTATE_MAX_HEADER = 16;

// doneRelated reports whether an ancestor or a descendant of l is marked.
fn doneRelated(view analysis.LoopForest lf, view List<bool> done, int l) : bool {
    var p = lf.parent[l];
    while p != -1 {
        if done[p] { return true; }
        p = lf.parent[p];
    }
    doneDown(lf, done, l)
}

fn doneDown(view analysis.LoopForest lf, view List<bool> done, int x) : bool {
    for ch in lf.children[x] {
        if done[ch] || doneDown(lf, done, ch) { return true; }
    }
    false
}

// loopRotate turns "while" loops (exit test in the header) into guarded
// "do-while" loops.
fn loopRotate(view opt.Ctx c, ref ir.Func f) : bool {
    var changed = false;
    var sweep = 0;
    while sweep < 32 {
        let lc = newLoopCtx(ref f);
        var done = util.bools(lc.lf.count(), false);
        var did = false;
        var l = 0;
        while l < lc.lf.count() {
            if !doneRelated(lc.lf, done, l) {
                if rotateLoop(ref f, lc, l) {
                    done[l] = true;
                    did = true;
                }
            }
            l += 1;
        }
        if !did { break; }
        changed = true;
        cfg.simplifyPhis(ref f);
        cfg.mergeBlocks(ref f);
        sweep += 1;
    }
    changed
}

// mapv maps a value through vm (identity for unmapped values).
fn mapv(view List<int> vm, int a) : int {
    if a < vm.len() && vm[a] >= 0 { return vm[a]; }
    a
}

fn phisOf(view ir.Func f, int b) : List<int> {
    var out = List<int>();
    for v in f.bValues[b] {
        if f.vOp[v] != ir.OP_PHI { break; }
        ref out.push(v);
    }
    out
}

fn rotateLoop(ref ir.Func f, view LoopCtx lc, int l) : bool {
    let h = lc.lf.header[l];
    let ph = lc.lf.preheader(f, l);
    let lat = lc.lf.latches(f, l);
    if ph == -1 || lat.len() != 1 || f.bKind[h] != ir.BLOCK_IF { return false; }
    let lt = lat[0];
    if lt == h { return false; }
    // already rotated: latch exits
    for s in f.bSuccs[lt] {
        if !lc.lf.contains(l, s) { return false; }
    }
    var body = -1;
    var exit = -1;
    var bodyIdx = 0;
    var i = 0;
    while i < f.bSuccs[h].len() {
        let s = f.bSuccs[h][i];
        if lc.lf.contains(l, s) {
            body = s;
            bodyIdx = i;
        } else {
            exit = s;
        }
        i += 1;
    }
    if body == -1 || exit == -1 || f.bPreds[body].len() != 1 || f.numPhis(body) > 0 { return false; }
    var n = 0;
    for v in f.bValues[h] {
        let op = f.vOp[v];
        if op == ir.OP_PHI { continue; }
        n += 1;
        if op == ir.OP_CALL || op == ir.OP_CALLIND || op == ir.OP_ALLOCA { return false; }
    }
    if n > ROTATE_MAX_HEADER { return false; }
    let phIdx = f.predIndex(h, ph);
    // 1. clone header computations into the preheader
    var vm = util.ints(f.numValues(), -1);
    let hvals = f.bValues[h];
    for v in hvals {
        if f.vOp[v] == ir.OP_PHI {
            vm[v] = f.vArgs[v][phIdx];
            continue;
        }
        let nv = ref f.newValue0(f.vOp[v], f.vType[v]);
        ref f.copyValueFields(nv, v);
        vm[v] = nv;
        f.vBlock[nv] = ph;
        ref f.bValues[ph].push(nv);
    }
    for v in hvals {
        if f.vOp[v] == ir.OP_PHI { continue; }
        let nv = vm[v];
        let as = f.vArgs[v];
        for a in as { ref f.addArg(nv, mapv(vm, a)); }
    }
    // exit phi args for the new edge ph->exit
    let hExitIdx = f.edgePredIndex(h, 1 - bodyIdx);
    var exitArgs = List<int>();
    for p in phisOf(f, exit) { ref exitArgs.push(mapv(vm, f.vArgs[p][hExitIdx])); }
    // 2. rewire the preheader: ph: If cond' -> body, exit
    ref f.removePred(h, phIdx);
    ref f.bSuccs[ph].clear();
    f.bKind[ph] = ir.BLOCK_IF;
    ref f.setControl(ph, mapv(vm, f.bControls[h][0]));
    f.bLikely[ph] = f.bLikely[h];
    if bodyIdx == 0 {
        ref f.bSuccs[ph].push(body);
        ref f.bSuccs[ph].push(exit);
    } else {
        ref f.bSuccs[ph].push(exit);
        ref f.bSuccs[ph].push(body);
    }
    ref f.bPreds[body].push(ph);
    ref f.bPreds[exit].push(ph);
    var j = 0;
    for p in phisOf(f, exit) {
        ref f.addArg(p, exitArgs[j]);
        j += 1;
    }
    // 3. SSA repair for values of h used outside h
    var keep = util.bools(f.numBlocks(), false);
    keep[h] = true;
    keep[ph] = true;
    let vs = f.bValues[h];
    for v in vs {
        if f.vType[v] == ir.VOID { continue; }
        var u = ssaupdate.newUpdater(f.vType[v]);
        ssaupdate.setDef(ref u, h, v);
        ssaupdate.setDef(ref u, ph, vm[v]);
        ssaupdate.rewriteUses(ref f, ref u, v, keep, false);
    }
    true
}

// ---------------------------------------------------------------- loop peeling / full unrolling

// peelLoop peels one iteration of l in front of the loop. l must have a
// preheader.
fn peelLoop(ref ir.Func f, view analysis.LoopForest lf, int l) : bool {
    let h = lf.header[l];
    let ph = lf.preheader(f, l);
    if ph == -1 || h == f.entry() { return false; }
    let lblocks = lf.blocks[l];
    for b in lblocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ALLOCA { return false; }
        }
    }
    let phIdx = f.predIndex(h, ph);
    var bm = util.ints(f.numBlocks(), -1);
    var vm = util.ints(f.numValues(), -1);
    for b in lblocks { bm[b] = ref f.newBlock(f.bKind[b]); }
    for b in lblocks {
        let nb = bm[b];
        f.bLikely[nb] = f.bLikely[b];
        var sv = List<int>();
        for x in f.bSwitchVals[b] { ref sv.push(x); }
        f.bSwitchVals[nb] = mem.take(sv);
        let vs = f.bValues[b];
        for v in vs {
            if b == h && f.vOp[v] == ir.OP_PHI {
                vm[v] = f.vArgs[v][phIdx];
                continue;
            }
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
            if b == h && f.vOp[v] == ir.OP_PHI { continue; }
            let nv = vm[v];
            let as = f.vArgs[v];
            for a in as { ref f.addArg(nv, mapv(vm, a)); }
        }
        let cs = f.bControls[b];
        for ctl in cs { ref f.setControl(bm[b], mapv(vm, ctl)); }
    }
    // edges
    for b in lblocks {
        let nb = bm[b];
        var i = 0;
        while i < f.bSuccs[b].len() {
            let s = f.bSuccs[b][i];
            if s == h {
                ref f.bSuccs[nb].push(h);
                ref f.bPreds[h].push(nb);
                let j = f.edgePredIndex(b, i);
                for p in phisOf(f, h) { ref f.addArg(p, mapv(vm, f.vArgs[p][j])); }
            } else if lf.contains(l, s) {
                ref f.bSuccs[nb].push(bm[s]);
            } else {
                ref f.bSuccs[nb].push(s);
                let j = f.edgePredIndex(b, i);
                ref f.bPreds[s].push(nb);
                for p in phisOf(f, s) { ref f.addArg(p, mapv(vm, f.vArgs[p][j])); }
            }
            i += 1;
        }
    }
    for b in lblocks {
        if b == h { continue; }
        let ps = f.bPreds[b];
        for p in ps { ref f.bPreds[bm[b]].push(bm[p]); }
    }
    // preheader now enters the peeled copy
    let nh = bm[h];
    ref f.removePred(h, phIdx);
    var i = 0;
    while i < f.bSuccs[ph].len() {
        if f.bSuccs[ph][i] == h { f.bSuccs[ph][i] = nh; }
        i += 1;
    }
    ref f.bPreds[nh].clear();
    ref f.bPreds[nh].push(ph);
    // SSA repair for loop values used outside the loop
    var inLoop = util.bools(f.numBlocks(), false);
    for b in f.blocks {
        if lf.contains(l, b) { inLoop[b] = true; }
    }
    for b in lblocks { inLoop[bm[b]] = true; }
    // rewriting one value's uses adds phis of that value only, so which
    // values are used outside is the same before each rewrite
    let outside = usedOutsideAll(f, inLoop);
    for b in lblocks {
        let vs = f.bValues[b];
        for v in vs {
            if f.vType[v] == ir.VOID { continue; }
            if v < outside.len() && !outside[v] || v >= outside.len() && !usedOutside(f, v, inLoop) { continue; }
            var u = ssaupdate.newUpdater(f.vType[v]);
            ssaupdate.setDef(ref u, b, v);
            let mv = if v < vm.len() { vm[v] } else { -1 };
            if b == h && f.vOp[v] == ir.OP_PHI {
                ssaupdate.setDef(ref u, nh, mv);
            } else {
                ssaupdate.setDef(ref u, bm[b], mv);
            }
            ssaupdate.rewriteUses(ref f, ref u, v, inLoop, true);
        }
    }
    true
}

// usedOutside reports whether v has a use in a block outside the set in
// (phi uses count at their predecessor).
fn usedOutside(view ir.Func f, int v, view List<bool> inside) : bool {
    for b in f.blocks {
        if ssaupdate.inSet(inside, b) { continue; }
        for w in f.bValues[b] {
            var j = 0;
            for a in f.vArgs[w] {
                if a == v {
                    if !(f.vOp[w] == ir.OP_PHI && ssaupdate.inSet(inside, f.bPreds[b][j])) { return true; }
                }
                j += 1;
            }
        }
        for c in f.bControls[b] {
            if c == v { return true; }
        }
    }
    false
}

// usedOutsideAll is usedOutside for every value at once, by value id: one
// scan of the function instead of one per value asked about.
fn usedOutsideAll(view ir.Func f, view List<bool> inside) : List<bool> {
    var out = util.bools(f.numValues(), false);
    for b in f.blocks {
        if ssaupdate.inSet(inside, b) { continue; }
        for w in f.bValues[b] {
            let phi = f.vOp[w] == ir.OP_PHI;
            var j = 0;
            for a in f.vArgs[w] {
                if !(phi && ssaupdate.inSet(inside, f.bPreds[b][j])) { out[a] = true; }
                j += 1;
            }
        }
        for c in f.bControls[b] { out[c] = true; }
    }
    out
}

// TripEval is tripCount's simulation state: env holds the header phis'
// values on the current iteration, memo the values computed on it.
struct TripEval {
    int h;
    int l;
    List<bool> envHas;
    List<int> env;
    List<bool> memoHas;
    List<int> memo;
    List<int> memoList;
}

fn tripEval(view ir.Func f, view analysis.LoopForest lf, ref TripEval s, int v, int depth, ref int r) : bool {
    r = 0;
    if f.vOp[v] == ir.OP_CONST {
        r = eval.constBits(f, v);
        return true;
    }
    if s.memoHas[v] {
        r = s.memo[v];
        return true;
    }
    let op = f.vOp[v];
    if op == ir.OP_PHI {
        if s.envHas[v] && f.vBlock[v] == s.h {
            r = s.env[v];
            return true;
        }
        return false;
    }
    // an Undef has no value to simulate (the inliner copies a callee's
    // undefs into the caller's loops); nor do ops without operands fold
    // could take
    if depth > 20 || !eval.isPure(op) || f.vArgs[v].len() == 0 || op == ir.OP_UNDEF || op == ir.OP_PTRADD || !definedIn(f, lf, s.l, v) {
        return false;
    }
    var a = List<int>();
    for x in f.vArgs[v] {
        var y = 0;
        if !tripEval(f, lf, ref s, x, depth + 1, ref y) { return false; }
        ref a.push(y);
    }
    let ok = eval.fold(op, f.vType[v], f.vType[f.vArgs[v][0]], f.vAuxInt[v], a, ref r);
    if ok {
        s.memoHas[v] = true;
        s.memo[v] = r;
        ref s.memoList.push(v);
    }
    ok
}

fn clearMemo(ref TripEval s) {
    for v in s.memoList { s.memoHas[v] = false; }
    ref s.memoList.clear();
}

// tripCount simulates the loop's exit test on constant induction values
// and returns how many times the exiting block's test runs before the
// loop is left (or -1 when unknown / larger than max); ex is the exiting
// block.
fn tripCount(view ir.Func f, view LoopCtx lc, int l, int maxK, ref int ex) : int {
    ex = -1;
    let h = lc.lf.header[l];
    let ph = lc.lf.preheader(f, l);
    let lat = lc.lf.latches(f, l);
    if ph == -1 || lat.len() != 1 { return -1; }
    // the exiting block that controls the trip count: header or latch
    var e = -1;
    var ci = 0;
    while ci < 2 {
        let cand = if ci == 0 { lat[0] } else { h };
        if f.bKind[cand] == ir.BLOCK_IF && (!lc.lf.contains(l, f.bSuccs[cand][0]) || !lc.lf.contains(l, f.bSuccs[cand][1])) {
            e = cand;
            break;
        }
        ci += 1;
    }
    if e == -1 { return -1; }
    let phIdx = f.predIndex(h, ph);
    let latIdx = f.predIndex(h, lat[0]);
    let nv = f.numValues();
    var s = TripEval {
        h: h, l: l, envHas: util.bools(nv, false), env: util.ints(nv, 0), memoHas: util.bools(nv, false), memo: util.ints(nv, 0),
        memoList: List<int>(),
    };
    let phis = phisOf(f, h);
    for p in phis {
        let a = f.vArgs[p][phIdx];
        if f.vOp[a] != ir.OP_CONST { continue; }
        s.envHas[p] = true;
        s.env[p] = eval.constBits(f, a);
    }
    var stayIdx = 0;
    if !lc.lf.contains(l, f.bSuccs[e][0]) { stayIdx = 1; }
    var nextHas = util.bools(nv, false);
    var next = util.ints(nv, 0);
    var k = 1;
    while k <= maxK {
        clearMemo(ref s);
        var cv = 0;
        if !tripEval(f, lc.lf, ref s, f.bControls[e][0], 0, ref cv) { return -1; }
        var taken = 1;
        if (cv & 1) != 0 { taken = 0; }
        if taken != stayIdx {
            ex = e;
            return k;
        }
        for p in phis { nextHas[p] = false; }
        for p in phis {
            if !s.envHas[p] { continue; }
            var x = 0;
            if !tripEval(f, lc.lf, ref s, f.vArgs[p][latIdx], 0, ref x) {
                s.envHas[p] = false;
                continue;
            }
            nextHas[p] = true;
            next[p] = x;
        }
        for p in phis {
            if !s.envHas[p] { continue; }
            if nextHas[p] { s.env[p] = next[p]; } else { s.envHas[p] = false; }
        }
        k += 1;
    }
    -1
}

fn loopSize(view ir.Func f, view analysis.LoopForest lf, int l) : int {
    var n = 0;
    for b in lf.blocks[l] { n += f.bValues[b].len() + 1; }
    n
}

// unroll fully unrolls innermost loops with a small constant trip count
// by peeling every iteration; SCCP and simplifycfg then delete the
// residual loop.
fn unroll(view opt.Ctx c, ref ir.Func f) : bool {
    var maxTrip = 8;
    var budget = 64;
    if c.size {
        maxTrip = 4;
        budget = 16;
    } else if c.level >= 3 {
        maxTrip = 16;
        budget = 320;
    }
    var changed = false;
    var iter = 0;
    while iter < 8 {
        let lc = newLoopCtx(ref f);
        var did = false;
        var l = 0;
        while l < lc.lf.count() {
            if lc.lf.children[l].len() > 0 {
                l += 1;
                continue;
            }
            var ex = -1;
            let n = tripCount(f, lc, l, maxTrip, ref ex);
            if n <= 0 || n * loopSize(f, lc.lf, l) > budget {
                l += 1;
                continue;
            }
            let peels = n;
            let hdr = lc.lf.header[l];
            var ok = true;
            var k = 0;
            while k < peels && ok {
                let lc2 = newLoopCtx(ref f);
                let l2 = lc2.lf.loopOf(hdr);
                if l2 == -1 || lc2.lf.header[l2] != hdr {
                    ok = false;
                    break;
                }
                ok = peelLoop(ref f, lc2.lf, l2);
                k += 1;
            }
            did = true;
            changed = true;
            sccp.sccpPass(ref f);
            cfg.simplifyCFG(c, ref f);
            break;
        }
        if !did { break; }
        iter += 1;
    }
    changed
}

// ---------------------------------------------------------------- strength reduction

// strengthReduce replaces multiplications of a basic induction variable
// by a non-power-of-two constant with a new induction variable.
fn strengthReduce(view opt.Ctx c, ref ir.Func f) : bool {
    let lc = newLoopCtx(ref f);
    var changed = false;
    var l = 0;
    while l < lc.lf.count() {
        let ph = lc.lf.preheader(f, l);
        let lat = lc.lf.latches(f, l);
        if ph == -1 || lat.len() != 1 {
            l += 1;
            continue;
        }
        let h = lc.lf.header[l];
        let phIdx = f.predIndex(h, ph);
        let latIdx = f.predIndex(h, lat[0]);
        let phis = phisOf(f, h);
        for p in phis {
            let t = f.vType[p];
            if f.vArgs[p].len() != 2 || !ir.isInt(t) || t == ir.I1 { continue; }
            let next = f.vArgs[p][latIdx];
            if f.vOp[next] != ir.OP_ADD || f.vArgs[next][0] != p || f.vOp[f.vArgs[next][1]] != ir.OP_CONST { continue; }
            let step = eval.constBits(f, f.vArgs[next][1]);
            for b in lc.lf.blocks[l] {
                let vs = f.bValues[b];
                for u in vs {
                    if f.vOp[u] != ir.OP_MUL || f.vArgs[u][0] != p || f.vOp[f.vArgs[u][1]] != ir.OP_CONST { continue; }
                    let k = eval.constBits(f, f.vArgs[u][1]);
                    if eval.isPow2(k) >= 0 { continue; }
                    let init = ref f.append2(ph, ir.OP_MUL, t, f.vArgs[p][phIdx], f.vArgs[u][1]);
                    let q = ref f.newValue0(ir.OP_PHI, t);
                    ref f.insertAt(h, 0, q);
                    let kc = eval.constOfBits(ref f, t, eval.mask(t, step * k));
                    let inc = ref f.append2(lat[0], ir.OP_ADD, t, q, kc);
                    var args = util.ints(2, -1);
                    args[phIdx] = init;
                    args[latIdx] = inc;
                    ref f.addArg(q, args[0]);
                    ref f.addArg(q, args[1]);
                    ref f.becomeCopy(u, q);
                    changed = true;
                }
            }
        }
        l += 1;
    }
    if changed {
        opt.copyElim(ref f);
        combine.instCombine(c, ref f);
    }
    changed
}

// ---------------------------------------------------------------- address reassociation

// hoistAddresses rewrites an address p + ((a + b) << k) inside a loop,
// where p and a are loop-invariant and b is not, as (p + (a << k)) + (b << k)
// with the first sum computed once in the preheader. The access is then
// one register plus a scaled index, which the selector folds into the
// addressing mode, instead of an lea of a + b every iteration: c[i * n + j]
// in a loop over j. The scale may also be a multiply by a constant or
// absent. Integers wrap, so the scale distributes over the add exactly.
// A constant a is left alone: the selector already folds it into the
// displacement, and hoisting it would give every constant offset of one
// base its own register.
fn hoistAddresses(view opt.Ctx c, ref ir.Func f) : bool {
    if !hasLoopAddress(f) { return false; }
    let lc = newLoopCtx(ref f);
    if lc.lf.count() == 0 { return false; }
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        let l = lc.lf.loopOf(b);
        if l < 0 { continue; }
        let ph = lc.lf.preheader(f, l);
        if ph == -1 { continue; }
        var i = 0;
        while i < f.bValues[b].len() {
            let v = f.bValues[b][i];
            i += 1;
            if f.vOp[v] != ir.OP_PTRADD { continue; }
            let p = f.vArgs[v][0];
            if definedIn(f, lc.lf, l, p) { continue; }
            // off = scale(sum): sum = a + b, scale a shift or multiply by a constant
            let off = f.vArgs[v][1];
            if f.vType[off] != ir.I64 { continue; }
            var sum = off;
            var sop = -1;
            var k = -1;
            let oop = f.vOp[off];
            if (oop == ir.OP_SHL || oop == ir.OP_MUL) && f.vOp[f.vArgs[off][1]] == ir.OP_CONST {
                sum = f.vArgs[off][0];
                sop = oop;
                k = f.vArgs[off][1];
            }
            if f.vOp[sum] != ir.OP_ADD || f.vType[sum] != ir.I64 { continue; }
            let x = f.vArgs[sum][0];
            let y = f.vArgs[sum][1];
            let xin = definedIn(f, lc.lf, l, x);
            let yin = definedIn(f, lc.lf, l, y);
            if xin == yin { continue; }
            let inv = if xin { y } else { x };
            let vv = if xin { x } else { y };
            if f.vOp[inv] == ir.OP_CONST { continue; }
            // the invariant part, once, at the end of the preheader
            var hinv = inv;
            if sop >= 0 {
                // the scale may be a constant placed in the loop
                var hk = k;
                if definedIn(f, lc.lf, l, k) { hk = eval.constOfBits(ref f, ir.I64, eval.constBits(f, k)); }
                hinv = ref f.append2(ph, sop, ir.I64, inv, hk);
                f.vPos[hinv] = f.vPos[v];
            }
            let base = ref f.append2(ph, ir.OP_PTRADD, ir.PTR, p, hinv);
            f.vPos[base] = f.vPos[v];
            // the varying part, right before v
            var voff = vv;
            if sop >= 0 {
                voff = opt.insertBefore2(ref f, v, sop, ir.I64, vv, k);
                i += 1;
            }
            ref f.setArg(v, 0, base);
            ref f.setArg(v, 1, voff);
            changed = true;
        }
    }
    changed
}

// hasLoopAddress reports whether f has a PtrAdd whose offset is a sum
// (possibly scaled), before loop analysis is paid for.
fn hasLoopAddress(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] != ir.OP_PTRADD { continue; }
            var o = f.vArgs[v][1];
            let op = f.vOp[o];
            if op == ir.OP_SHL || op == ir.OP_MUL { o = f.vArgs[o][0]; }
            if f.vOp[o] == ir.OP_ADD { return true; }
        }
    }
    false
}
