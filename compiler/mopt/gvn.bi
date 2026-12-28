// gvn: dominator-based common subexpression elimination, phi merging,
// pure call elimination and redundant load forwarding (a port of
// compiler/opt/gvn.go).

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.alias;
import mopt.sroa;

fn gvnPass(view opt.Ctx c, ref ir.Func f) : bool {
    cfg.removeUnreachable(ref f);
    opt.copyElim(ref f);
    let dom = analysis.dominators(f);
    var changed = equalConsts(ref f, dom);
    if cse(ref f, dom) { changed = true; }
    if pureCalls(c, ref f, dom) { changed = true; }
    if loadForward(c, ref f, dom) { changed = true; }
    if changed {
        opt.copyElim(ref f);
        opt.dce(ref f);
    }
    changed
}

// EqFact: x is the constant k (a value) in block and all it dominates.
struct EqFact {
    int block;
    int k;
}

// equalConsts replaces a value by the constant it was found equal to, in
// the blocks that only the equal side of the branch leads to: the length of
// a string equal to "GET" is 3 where the bytes are compared, which makes
// that a comparison of words (combine.compareBytes).
fn equalConsts(ref ir.Func f, view analysis.DomTree dom) : bool {
    var facts = Map<int, List<EqFact>>();
    for b in f.blocks {
        if f.bKind[b] != ir.BLOCK_IF || f.bSuccs[b][0] == f.bSuccs[b][1] { continue; }
        let c = f.bControls[b][0];
        if f.vOp[c] != ir.OP_ICMP { continue; }
        let p = f.vAuxInt[c];
        if p != ir.PRED_EQ && p != ir.PRED_NE { continue; }
        let x = f.vArgs[c][0];
        let k = f.vArgs[c][1];
        let t = f.vType[x];
        if f.vOp[k] != ir.OP_CONST || f.vOp[x] == ir.OP_CONST || ir.isVec(t) || ir.isFloat(t) || t == ir.PTR { continue; }
        // a wide constant is an instruction of its own; x is in a register
        let kv = eval.signed(t, eval.constBits(f, k));
        if kv < -2147483648 || kv > 2147483647 { continue; }
        let s = f.bSuccs[b][if p == ir.PRED_EQ { 0 } else { 1 }];
        if f.bPreds[s].len() != 1 || !dom.reachable(s) { continue; }
        var l = facts.get(x) ?? List<EqFact>();
        ref l.push(EqFact { block: s, k: k });
        ref facts.set(x, l);
    }
    if facts.len() == 0 { return false; }
    var changed = false;
    for b in f.blocks {
        if !dom.reachable(b) { continue; }
        for v in f.bValues[b] {
            for ai in 0..f.vArgs[v].len() {
                let fs = facts.get(f.vArgs[v][ai]);
                if fs == null { continue; }
                // a phi uses its argument at the end of that predecessor
                let at = f.vOp[v] == ir.OP_PHI ? f.bPreds[b][ai] : b;
                for e in fs {
                    if dom.dominates(e.block, at) {
                        ref f.setArg(v, ai, e.k);
                        changed = true;
                        break;
                    }
                }
            }
        }
    }
    changed
}

fn cseable(view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    if op == ir.OP_PARAM || op == ir.OP_COPY || op == ir.OP_PHI || op == ir.OP_ALLOCA { return false; }
    eval.isPure(op) && f.vArgs[v].len() <= 3
}

// Key is what makes two pure values the same: op, type, aux fields, the
// argument count and up to three arguments (a commutative op's and a
// compare's sorted).
struct Key {
    int op;
    int t;
    int aux;
    int aux2;
    int n;
    int a0;
    int a1;
    int a2;
    str sym;
}

fn keyOf(view ir.Func f, int v) : Key {
    let op = f.vOp[v];
    let t = f.vType[v];
    var aux = f.vAuxInt[v];
    if op == ir.OP_CONST && ir.isFloat(t) {
        aux = core.bitcast<int>(f.vAuxFloat[v]);
    } else if op == ir.OP_CONST {
        aux = eval.constBits(f, v);
    }
    var a0 = 0;
    var a1 = 0;
    var a2 = 0;
    let n = f.vArgs[v].len();
    if n > 0 { a0 = f.vArgs[v][0]; }
    if n > 1 { a1 = f.vArgs[v][1]; }
    if n > 2 { a2 = f.vArgs[v][2]; }
    if ir.isCommutative(op) && a0 > a1 {
        let x = a0;
        a0 = a1;
        a1 = x;
    }
    if op == ir.OP_ICMP && a0 > a1 {
        let x = a0;
        a0 = a1;
        a1 = x;
        aux = ir.swapped(aux);
    }
    Key { op: op, t: t, aux: aux, aux2: f.vAux2[v], n: n, a0: a0, a1: a1, a2: a2, sym: f.vSym[v] }
}

fn mix(int h, int x) : int { (h ^ x) * 1099511628211 }

fn hashKey(view Key k) : int {
    var h = mix(-3750763034362895579, k.op);
    h = mix(h, k.t);
    h = mix(h, k.aux);
    h = mix(h, k.aux2);
    h = mix(h, k.n);
    h = mix(h, k.a0);
    h = mix(h, k.a1);
    h = mix(h, k.a2);
    h = mix(h, util.hashStr(k.sym));
    h ^ (h >> 29)
}

fn sameKey(view Key a, view Key b) : bool {
    a.op == b.op && a.t == b.t && a.aux == b.aux && a.aux2 == b.aux2 && a.n == b.n && a.a0 == b.a0 && a.a1 == b.a1 && a.a2 == b.a2 && a.sym == b.sym
}

// Cse is the table of available values by key, open addressing. A slot
// holds its key's hash and the first value with that key (whose key is
// computed again to compare: values aren't changed once the walk has
// passed them); a key leaving scope keeps its slot with value -1.
struct Cse {
    List<int> hs;
    List<int> rep;
    List<int> vals;
    int mask;
    bool changed;
}

fn newCse(int n) : Cse {
    // one key per value at most
    var size = 16;
    while size < n * 2 + 3 { size *= 2; }
    Cse { hs: util.ints(size, 0), rep: util.ints(size, -1), vals: util.ints(size, -1), mask: size - 1, changed: false }
}

impl Cse {
    // slot is k's slot, or the free slot where it goes.
    fn slot(view self, view ir.Func f, view Key k, int h) : int {
        var i = h & self.mask;
        while self.rep[i] >= 0 {
            if self.hs[i] == h && sameKey(keyOf(f, self.rep[i]), k) { return i; }
            i = (i + 1) & self.mask;
        }
        i
    }
}

fn cse(ref ir.Func f, view analysis.DomTree dom) : bool {
    var s = newCse(f.numValues());
    cseWalk(ref f, dom, ref s, f.entry());
    if s.changed {
        let bs = f.blocks;
        for b in bs { cfg.fixPhiOrder(ref f, b); }
    }
    s.changed
}

// CseFrame is a block of the walk: the slots it filled and its next child.
struct CseFrame {
    int b;
    List<int> added;
    int next;
}

// cseWalk walks the dominator tree with a stack of its own and no recursion:
// the tree of a long chain of blocks (a long if-else chain in C) is as deep
// as the chain, which overflows the thread's stack.
fn cseWalk(ref ir.Func f, view analysis.DomTree dom, ref Cse s, int root) {
    var st = List<CseFrame>();
    let first = cseBlock(ref f, ref s, root);
    ref st.push(CseFrame { b: root, added: first, next: 0 });
    while st.len() > 0 {
        let top = st.len() - 1;
        let cs = dom.childrenOf(st[top].b);
        let next = st[top].next;
        if next < cs.len() {
            let ch = cs[next];
            st[top].next = next + 1;
            let added = cseBlock(ref f, ref s, ch);
            ref st.push(CseFrame { b: ch, added: added, next: 0 });
        } else {
            for si in st[top].added { s.vals[si] = -1; }
            let _ = ref st.pop();
        }
    }
}

// cseBlock does one block: the values it makes available are in the slots
// it returns, which leave scope when the walk leaves the block's subtree.
fn cseBlock(ref ir.Func f, ref Cse s, int b) : List<int> {
    // the slots this block filled
    var added = List<int>();
    // identical phis in the same block
    let phis = cfg.phisOf(f, b);
    var i = 0;
    while i < phis.len() {
        let p = phis[i];
        if f.vOp[p] == ir.OP_PHI {
            var j = 0;
            while j < i {
                let q = phis[j];
                if f.vOp[q] == ir.OP_PHI && f.vType[q] == f.vType[p] {
                    var same = true;
                    var k = 0;
                    while k < f.vArgs[p].len() {
                        if f.vArgs[p][k] != f.vArgs[q][k] {
                            same = false;
                            break;
                        }
                        k += 1;
                    }
                    if same {
                        ref f.becomeCopy(p, q);
                        s.changed = true;
                        break;
                    }
                }
                j += 1;
            }
        }
        i += 1;
    }
    let vs = f.bValues[b];
    for v in vs {
        // resolve copies created during this walk
        var ai = 0;
        while ai < f.vArgs[v].len() {
            let a = f.vArgs[v][ai];
            if f.vOp[a] == ir.OP_COPY {
                var r = a;
                while f.vOp[r] == ir.OP_COPY { r = f.vArgs[r][0]; }
                ref f.setArg(v, ai, r);
            }
            ai += 1;
        }
        if !cseable(f, v) { continue; }
        let k = keyOf(f, v);
        let h = hashKey(k);
        let si = s.slot(f, k, h);
        if s.vals[si] >= 0 {
            ref f.becomeCopy(v, s.vals[si]);
            s.changed = true;
            continue;
        }
        if s.rep[si] < 0 {
            s.rep[si] = v;
            s.hs[si] = h;
        }
        s.vals[si] = v;
        ref added.push(si);
    }
    added
}

// ---------------------------------------------------------------- load forwarding

struct Fwd {
    alias.Info ai;
    int budget;
}

fn loadForward(view opt.Ctx c, ref ir.Func f, view analysis.DomTree dom) : bool {
    // the alias information costs a walk of every alloca's uses: none for
    // a function without loads
    var any = false;
    for b in dom.order {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD {
                any = true;
                break;
            }
        }
        if any { break; }
    }
    if !any { return false; }
    var lf = Fwd { ai: alias.newInfoDom(c, f, dom), budget: 0 };
    var changed = false;
    for b in dom.order {
        var i = 0;
        while i < f.bValues[b].len() {
            let v = f.bValues[b][i];
            if f.vOp[v] != ir.OP_LOAD || f.vBlock[v] != b {
                i += 1;
                continue;
            }
            lf.budget = 400;
            let r = available(c, ref f, dom, ref lf, v);
            if r >= 0 {
                ref f.becomeCopy(v, r);
                changed = true;
                i = f.index(v);
            }
            i += 1;
        }
    }
    changed
}

// convertForLoad converts a value of the same size as ld's type (-1 if no
// exact conversion exists).
fn convertForLoad(ref ir.Func f, int x, int ld, bool fromLoad) : int {
    let t = f.vType[ld];
    let xt = f.vType[x];
    if xt == t { return x; }
    if ir.size(xt) != ir.size(t) || ir.isVec(xt) || ir.isVec(t) { return -1; }
    if xt == ir.I1 && t == ir.I8 {
        if fromLoad { return -1; }
        return opt.insertBefore1(ref f, ld, ir.OP_ZEXT, t, x);
    }
    if xt == ir.I8 && t == ir.I1 { return opt.insertBefore1(ref f, ld, ir.OP_TRUNC, t, x); }
    sroa.convertTo(ref f, x, t, ld)
}

fn available(view opt.Ctx c, ref ir.Func f, view analysis.DomTree dom, ref Fwd lf, int ld) : int {
    if ir.isVec(f.vType[ld]) { return availableVec(c, ref f, ref lf, ld); }
    let l = alias.typedLoc(f, f.vArgs[ld][0], f.vType[ld]);
    var b = f.vBlock[ld];
    var idx = f.index(ld);
    while true {
        var i = idx - 1;
        while i >= 0 {
            lf.budget -= 1;
            if lf.budget <= 0 { return -1; }
            let w = f.bValues[b][i];
            var stop = false;
            let r = match_(c, ref f, ref lf, w, ld, l, ref stop);
            if r >= 0 || stop { return r; }
            i -= 1;
        }
        let d = dom.idomOf(b);
        if d < 0 { return -1; }
        if !(f.bPreds[b].len() == 1 && f.bPreds[b][0] == d) && regionWrites(c, f, ref lf, d, b, l) { return -1; }
        b = d;
        idx = f.bValues[d].len();
    }
    -1
}

// availableVec is available for a vector load: the vector last stored
// to the same place, or loaded from it, the lanes stored one by one (a
// vector built through a stack temporary, as a SIMD struct passed by
// value to an inlined helper is: built from them instead), or,
// past a copy of the bytes, a load of the copy's source. It looks back
// through the load's block and the single-predecessor blocks before it.
// Vectors are not made from memsets.
fn availableVec(view opt.Ctx c, ref ir.Func f, ref Fwd lf, int ld) : int {
    let t = f.vType[ld];
    let et = ir.elemType(t);
    let esz = ir.size(et);
    let n = ir.lanes(t);
    let l = alias.typedLoc(f, f.vArgs[ld][0], t);
    var lanes = util.ints(n, -1);
    var got = 0;
    var b = f.vBlock[ld];
    var i = f.index(ld) - 1;
    while true {
        if i < 0 {
            if f.bPreds[b].len() != 1 || f.bPreds[b][0] == f.vBlock[ld] { return -1; }
            b = f.bPreds[b][0];
            i = f.bValues[b].len() - 1;
            continue;
        }
        lf.budget -= 1;
        if lf.budget <= 0 { return -1; }
        let w = f.bValues[b][i];
        i -= 1;
        if f.vBlock[w] != b { continue; }
        let op = f.vOp[w];
        if op == ir.OP_LOAD {
            let lt = f.vType[w];
            if got == 0 && alias.mustEqual(f, alias.typedLoc(f, f.vArgs[w][0], lt), l) {
                if lt == t { return w; }
                if (lt == ir.F32X4 && t == ir.I32X4) || (lt == ir.I32X4 && t == ir.F32X4) {
                    return opt.insertBefore1(ref f, ld, ir.OP_BITCAST, t, w);
                }
            }
            continue;
        }
        if op == ir.OP_STORE {
            let x = f.vArgs[w][1];
            let xt = f.vType[x];
            let sl = alias.typedLoc(f, f.vArgs[w][0], xt);
            if got == 0 && alias.mustEqual(f, sl, l) {
                if xt == t { return x; }
                if (xt == ir.F32X4 && t == ir.I32X4) || (xt == ir.I32X4 && t == ir.F32X4) {
                    return opt.insertBefore1(ref f, ld, ir.OP_BITCAST, t, x);
                }
            }
            if l.known && sl.known && alias.mustCover(f, l, sl) && ir.size(xt) == esz && !ir.isVec(xt) && xt != ir.PTR && (sl.off - l.off) % esz == 0 {
                // one lane; a lane stored again later is already set
                let k = (sl.off - l.off) / esz;
                if lanes[k] < 0 {
                    lanes[k] = x;
                    got += 1;
                    if got == n { return buildLanes(ref f, ld, lanes); }
                }
                continue;
            }
            if alias.mayAlias(lf.ai, f, sl, l) { return -1; }
            continue;
        }
        if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            let wl = alias.writeLoc(f, w);
            if got == 0 && alias.mustCover(f, wl, l) {
                // read the same bytes from the source, just before the copy
                let delta = l.off - wl.off;
                var src = f.vArgs[w][1];
                if delta != 0 {
                    let k = ref f.constIntValue(ir.I64, delta);
                    src = opt.insertBefore2(ref f, w, ir.OP_PTRADD, ir.PTR, src, k);
                }
                return opt.insertBefore1(ref f, w, ir.OP_LOAD, t, src);
            }
            if alias.mayAlias(lf.ai, f, wl, l) { return -1; }
            continue;
        }
        if alias.writes(lf.ai, c, f, w, l) { return -1; }
    }
    -1
}

// buildLanes builds a vector of ld's type from scalars of its lane size,
// just before ld.
fn buildLanes(ref ir.Func f, int ld, view List<int> lanes) : int {
    let t = f.vType[ld];
    let et = ir.elemType(t);
    var args = List<int>();
    for x in lanes { ref args.push(sroa.convertTo(ref f, x, et, ld)); }
    let v = ref f.newValue(ir.OP_VBUILD, t, args);
    ref f.insertAt(f.vBlock[ld], f.index(ld), v);
    v
}

// match_ checks one earlier instruction w: a value for ld, or -1 with
// stop set if w may clobber the location.
fn match_(view opt.Ctx c, ref ir.Func f, ref Fwd lf, int w, int ld, view alias.Loc l, ref bool stop) : int {
    let op = f.vOp[w];
    // most of what the walk passes neither touches memory nor holds a
    // value: alias.writes would say no after building a location
    if eval.isPure(op) || op == ir.OP_PHI || op == ir.OP_PARAM || op == ir.OP_ALLOCA { return -1; }
    if op == ir.OP_STORE {
        let sl = alias.typedLoc(f, f.vArgs[w][0], f.vType[f.vArgs[w][1]]);
        if alias.mustEqual(f, sl, l) {
            let r = convertForLoad(ref f, f.vArgs[w][1], ld, false);
            if r >= 0 { return r; }
            stop = true;
            return -1;
        }
        // one lane of a stored 16-byte vector (a SIMD struct copied to a
        // stack temporary and read back field by field): the lane itself,
        // in the load's type
        let x = f.vArgs[w][1];
        let xt = f.vType[x];
        if ir.isVec(xt) && ir.size(xt) == 16 && alias.mustCover(f, sl, l) {
            let et = ir.elemType(xt);
            let lb = ir.size(et);
            let delta = l.off - sl.off;
            if l.size == lb && delta % lb == 0 {
                let e = opt.insertBefore1(ref f, ld, ir.OP_VEXTRACT, et, x);
                f.vAuxInt[e] = delta / lb;
                let r = convertForLoad(ref f, e, ld, false);
                if r >= 0 { return r; }
            }
            stop = true;
            return -1;
        }
        if alias.mayAlias(lf.ai, f, sl, l) { stop = true; }
        return -1;
    }
    if op == ir.OP_LOAD {
        if alias.mustEqual(f, alias.loc(f, f.vArgs[w][0], ir.size(f.vType[w])), l) {
            let r = convertForLoad(ref f, w, ld, true);
            if r >= 0 { return r; }
        }
        return -1;
    }
    if op == ir.OP_MEMSET {
        let wl = alias.writeLoc(f, w);
        if alias.mustCover(f, wl, l) && f.vOp[f.vArgs[w][1]] == ir.OP_CONST {
            let by = eval.constBits(f, f.vArgs[w][1]) & 255;
            var bits = 0;
            var i = 0;
            while i < l.size {
                bits = bits | (by << (8 * i));
                i += 1;
            }
            let lt = f.vType[ld];
            if (lt == ir.I1 && by > 1) || (lt == ir.PTR && bits != 0) {
                stop = true;
                return -1;
            }
            return eval.constOfBits(ref f, lt, bits);
        }
        if alias.mayAlias(lf.ai, f, wl, l) { stop = true; }
        return -1;
    }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
        let wl = alias.writeLoc(f, w);
        if alias.mustCover(f, wl, l) {
            // read the same bytes from the source, just before the copy
            let delta = l.off - wl.off;
            var src = f.vArgs[w][1];
            if delta != 0 {
                let k = ref f.constIntValue(ir.I64, delta);
                src = opt.insertBefore2(ref f, w, ir.OP_PTRADD, ir.PTR, src, k);
            }
            return opt.insertBefore1(ref f, w, ir.OP_LOAD, f.vType[ld], src);
        }
        if alias.mayAlias(lf.ai, f, wl, l) { stop = true; }
        return -1;
    }
    if alias.writes(lf.ai, c, f, w, l) { stop = true; }
    -1
}

// regionWrites reports whether any block on a path from d to b (excluding
// d) may write l.
fn regionWrites(view opt.Ctx c, view ir.Func f, ref Fwd lf, int d, int b, view alias.Loc l) : bool {
    // the blocks seen: d and at most 64 more, so a list is enough (a
    // table by block id costs more to make than the walk)
    var seen = List<int>.withCapacity(8);
    ref seen.push(d);
    var stack = f.bPreds[b];
    var n = 0;
    while stack.len() > 0 {
        let x = stack[stack.len() - 1];
        ref stack.pop();
        if seenIn(seen, x) { continue; }
        ref seen.push(x);
        n += 1;
        if n > 64 { return true; }
        for w in f.bValues[x] {
            lf.budget -= 1;
            if alias.writes(lf.ai, c, f, w, l) { return true; }
        }
        if lf.budget <= 0 { return true; }
        for p in f.bPreds[x] { ref stack.push(p); }
    }
    false
}

fn seenIn(view List<int> seen, int x) : bool {
    for y in seen {
        if y == x { return true; }
    }
    false
}

// pureCalls removes unused calls to functions that neither write memory
// nor fail to return, and merges identical calls to functions that also
// don't read memory when one dominates the other.
fn pureCalls(view opt.Ctx c, ref ir.Func f, view analysis.DomTree dom) : bool {
    var changed = false;
    var seenIdx = util.StrMap.new();
    var seen = List<List<int>>();
    for b in dom.order {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_CALL || f.vBlock[v] != b { continue; }
            if !c.removable(f.vSym[v]) { continue; }
            let a = c.attrs(f.vSym[v]);
            if f.vUses[v] == 0 {
                opt.killValue(ref f, v);
                changed = true;
                continue;
            }
            if !c.aNoRead[a] || f.vType[v] == ir.VOID { continue; }
            var key = StrBuf.new();
            ref key.write(f.vSym[v]);
            ref key.write("|");
            for x in f.vArgs[v] { ref key.write("{x},"); }
            let k = key.str();
            var si = seenIdx.get(k);
            if si >= 0 {
                let ws = seen[si];
                for w in ws {
                    if f.vBlock[w] >= 0 && f.vType[w] == f.vType[v] && analysis.valueDominates(dom, f, w, v) {
                        ref f.becomeCopy(v, w);
                        changed = true;
                        break;
                    }
                }
            }
            if f.vOp[v] == ir.OP_CALL {
                if si < 0 {
                    si = seen.len();
                    ref seenIdx.put(k, si);
                    ref seen.push(List<int>());
                }
                ref seen[si].push(v);
            }
        }
    }
    if changed { opt.compact(ref f); }
    changed
}
