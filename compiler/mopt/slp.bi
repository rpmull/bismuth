// slp: superword-level parallelism. Isomorphic scalar float computations
// in one block become SIMD vector operations (F32X2, F32X4, F64X2).
//
// Seeds are groups of stores of one float type to consecutive offsets
// from one base (four F32s become an F32X4, two F32s an F32X2, two F64s
// an F64X2; the z of a vec3 stays scalar), groups of loop phis that start
// from such loads (struct fields kept in registers across a loop by
// promote: the phis become one vector phi, made before the loop and
// updated by the tree of their back-edge values), and pairs of isomorphic
// operands of one scalar op (the x*x and y*y of a dot product: the two
// lanes are computed as a vector, extracted and combined as before). From
// a seed's lanes the tree grows through ops that are the same in every
// lane; its leaves are consecutive loads (one vector load), one scalar in
// every lane (VSplat), lanes of a vector made earlier (that vector), or
// anything else (VBuild), or the seed's phis (the vector phi).
//
// Every lane computes exactly what the scalar code did, in the same
// order: nothing is reassociated, so results are bit-identical. A vector
// op is placed after the last of its lanes; a vector load or store moves
// later only when no memory operation it passes may conflict (alias), and
// a scalar result used before its vector exists stays scalar. Lanes used
// outside the tree are extracted (lane 0 is free: it is the low part of
// the register). The cost model counts instructions saved minus those
// added (splats, builds, extracts, scalars kept); a tree is vectorized
// only when the balance is positive.
//
// Each block is vectorized seed by seed until no seed pays; the pass
// runs late in the last per-function stage (opt.vectorizeStage), on
// targets with SIMD lowering (Ctx.vectorize).

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;

const K_OP = 0;
const K_LOAD = 1;
const K_SPLAT = 2;
const K_BUILD = 3;
const K_VEC = 4;
const K_PHI = 5;

const MAX_DEPTH = 12;
const MAX_NODES = 64;
const MAX_TRIES = 256;

// Tree is a candidate: its nodes (by index) with their kinds, vector
// types, lanes (scalar values), children (node indexes, per operand) and
// IR op; anchor is the last lane in the block (OP and LOAD nodes), vec the
// vector value once made (for K_VEC the existing vector).
struct Tree {
    List<int> kind;
    List<int> vt;
    List<int> op;
    List<List<int>> lanes;
    List<List<int>> kids;
    List<int> anchor;
    List<int> vec;
    // the block a node's vector goes in
    List<int> blk;
    util.StrMap memo;
    // scalar -> OP/LOAD node computing it, and its lane
    util.IntMap laneNode;
    util.IntMap laneIdx;
    // a phi seed's phis, and the index of the back edge among their block's
    // predecessors
    List<int> phis;
    int back;
    bool ok;
}

fn newTree() : Tree {
    Tree {
        kind: List<int>(), vt: List<int>(), op: List<int>(), lanes: List<List<int>>(), kids: List<List<int>>(),
        anchor: List<int>(), vec: List<int>(), blk: List<int>(), memo: util.StrMap.new(), laneNode: util.IntMap.new(), laneIdx: util.IntMap.new(), phis: List<int>(), back: -1, ok: true,
    }
}

// Blk is what the vectorizer knows of the function: each value's position
// in its block (-1 for none) and the users of every value. It is redone
// after each change.
struct Blk {
    List<int> pos;
    analysis.UseInfo u;
    // each block's index in reverse postorder (dominators come first)
    List<int> rpo;
}

fn newBlk(view ir.Func f) : Blk {
    var bk = Blk { pos: util.ints(f.numValues(), -1), u: analysis.users(f), rpo: util.ints(f.numBlocks(), 0) };
    var r = 0;
    for b in analysis.rpo(f) {
        bk.rpo[b] = r;
        r += 1;
    }
    for b in f.blocks {
        var i = 0;
        for v in f.bValues[b] {
            bk.pos[v] = i;
            i += 1;
        }
    }
    bk
}

fn slpPass(view opt.Ctx c, ref ir.Func f) : bool {
    if !c.vectorize || !hasFloatWork(f) { return false; }
    let ai = alias.newInfo(c, f);
    var bk = newBlk(f);
    var changed = false;
    let bs = f.blocks;
    // a second round when the first changed something: a loop's vectors
    // make seeds of the stores after it (lanes extracted at its exit)
    var round = 0;
    while round < 2 {
        var again = false;
        for b in bs {
            var tries = 0;
            while tries < MAX_TRIES {
                if !slpOnce(c, ref f, ai, bk, b, ref tries) { break; }
                again = true;
                opt.dce(ref f);
                bk = newBlk(f);
            }
        }
        if !again { break; }
        changed = true;
        round += 1;
    }
    changed
}

// hasFloatWork reports whether f stores or combines float scalars at all.
fn hasFloatWork(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_STORE && ir.isFloat(f.vType[f.vArgs[v][1]]) { return true; }
            if op >= ir.OP_FADD && op <= ir.OP_FDIV && ir.isFloat(f.vType[v]) { return true; }
        }
    }
    false
}

fn vectorizable(int op) : bool { op >= ir.OP_FADD && op <= ir.OP_FMAX }

// storedFloat is the float scalar store st writes: its value, or what a
// bitcast to an integer of the same size made it from (a struct copy),
// unless type-based alias analysis would tell the two apart; -1 if none.
fn storedFloat(view opt.Ctx c, view ir.Func f, int st) : int {
    if f.vOp[st] != ir.OP_STORE { return -1; }
    let x = f.vArgs[st][1];
    if ir.isFloat(f.vType[x]) { return x; }
    if c.typeBasedAlias || f.vOp[x] != ir.OP_BITCAST { return -1; }
    let y = f.vArgs[x][0];
    if ir.isFloat(f.vType[y]) && ir.size(f.vType[y]) == ir.size(f.vType[x]) { return y; }
    -1
}

// slpOnce vectorizes one seed of block b; false when none pays.
fn slpOnce(view opt.Ctx c, ref ir.Func f, view alias.Info ai, view Blk bk, int b, ref int tries) : bool {
    // store seeds: runs of float stores at consecutive constant offsets
    var sts = List<int>();
    var sBase = List<int>();
    var sOff = List<int>();
    for v in f.bValues[b] {
        if storedFloat(c, f, v) < 0 { continue; }
        var off = 0;
        let base = baseOff(f, f.vArgs[v][0], ref off);
        ref sts.push(v);
        ref sBase.push(base);
        ref sOff.push(off);
    }
    var k = 0;
    while k < sts.len() {
        let t = f.vType[storedFloat(c, f, sts[k])];
        let es = ir.size(t);
        var widths = List<int>();
        if t == ir.F32 { ref widths.push(4); }
        ref widths.push(2);
        for w in widths {
            var group = List<int>();
            ref group.push(sts[k]);
            var j = 1;
            while j < w {
                let s = findStore(c, f, sts, sBase, sOff, sBase[k], sOff[k] + j * es, t);
                if s < 0 { break; }
                ref group.push(s);
                j += 1;
            }
            if group.len() != w { continue; }
            tries += 1;
            if tries > MAX_TRIES { return false; }
            var lanes = List<int>();
            for s in group { ref lanes.push(storedFloat(c, f, s)); }
            if attempt(c, ref f, ai, bk, b, lanes, group, List<int>()) { return true; }
        }
        k += 1;
    }
    // phi seeds: phis of a loop header b jumps back to, started from float
    // loads at consecutive offsets; the lanes are their values from b
    for h in f.bSuccs[b] {
        if f.bPreds[h].len() != 2 || f.bPreds[h][0] == f.bPreds[h][1] { continue; }
        let bi = f.predIndex(h, b);
        let ei = 1 - bi;
        var ps = List<int>();
        var pBase = List<int>();
        var pOff = List<int>();
        for v in f.bValues[h] {
            if f.vOp[v] != ir.OP_PHI { break; }
            let x = f.vArgs[v][ei];
            if !ir.isFloat(f.vType[v]) || f.vOp[x] != ir.OP_LOAD { continue; }
            var off = 0;
            ref pBase.push(baseOff(f, f.vArgs[x][0], ref off));
            ref pOff.push(off);
            ref ps.push(v);
        }
        var pk = 0;
        while pk < ps.len() {
            let t = f.vType[ps[pk]];
            let es = ir.size(t);
            var widths = List<int>();
            if t == ir.F32 { ref widths.push(4); }
            ref widths.push(2);
            for w in widths {
                var phis = List<int>();
                ref phis.push(ps[pk]);
                var j = 1;
                while j < w {
                    var q = -1;
                    var i = 0;
                    while i < ps.len() {
                        if pBase[i] == pBase[pk] && pOff[i] == pOff[pk] + j * es && f.vType[ps[i]] == t { q = ps[i]; }
                        i += 1;
                    }
                    if q < 0 { break; }
                    ref phis.push(q);
                    j += 1;
                }
                if phis.len() != w { continue; }
                tries += 1;
                if tries > MAX_TRIES { return false; }
                var lanes = List<int>();
                for p in phis { ref lanes.push(f.vArgs[p][bi]); }
                if attempt(c, ref f, ai, bk, b, lanes, List<int>(), phis) { return true; }
            }
            pk += 1;
        }
    }
    // operand-pair seeds: op(a, b) with a and b alike
    for v in f.bValues[b].clone() {
        let op = f.vOp[v];
        if f.vArgs[v].len() != 2 || !ir.isFloat(f.vType[v]) || f.vUses[v] == 0 { continue; }
        if !(op >= ir.OP_FADD && op <= ir.OP_FDIV) && op != ir.OP_FMIN && op != ir.OP_FMAX { continue; }
        let a0 = f.vArgs[v][0];
        let a1 = f.vArgs[v][1];
        if a0 == a1 || f.vOp[a0] != f.vOp[a1] || !vectorizable(f.vOp[a0]) || f.vBlock[a0] != b || f.vBlock[a1] != b || f.vType[a0] != f.vType[a1] { continue; }
        tries += 1;
        if tries > MAX_TRIES { return false; }
        if attempt(c, ref f, ai, bk, b, opt.list2(a0, a1), List<int>(), List<int>()) { return true; }
    }
    false
}

fn findStore(view opt.Ctx c, view ir.Func f, view List<int> sts, view List<int> sBase, view List<int> sOff, int base, int off, int t) : int {
    var i = 0;
    while i < sts.len() {
        if sBase[i] == base && sOff[i] == off && f.vType[storedFloat(c, f, sts[i])] == t { return sts[i]; }
        i += 1;
    }
    -1
}

fn laneKey(view List<int> lanes) : str {
    var sb = StrBuf.new();
    for x in lanes {
        ref sb.write("{x},");
    }
    sb.str()
}

fn addNode(ref Tree tr, int kind, int vt, int op, view List<int> lanes, int blk) : int {
    let n = tr.kind.len();
    ref tr.blk.push(blk);
    ref tr.kind.push(kind);
    ref tr.vt.push(vt);
    ref tr.op.push(op);
    var ls = List<int>();
    for x in lanes { ref ls.push(x); }
    ref tr.lanes.push(ls);
    ref tr.kids.push(List<int>());
    ref tr.anchor.push(-1);
    ref tr.vec.push(-1);
    ref tr.memo.put(laneKey(lanes), n);
    n
}

// matchScore says how alike two operands are: the same value, the same op.
fn matchScore(view ir.Func f, int x, int y) : int {
    if x == y { return 2; }
    if f.vOp[x] == f.vOp[y] { return 1; }
    0
}

// build makes the node computing lanes (all of one float scalar type).
fn build(ref Tree tr, ref ir.Func f, view Blk bk, view List<int> lanes, int depth, int pb) : int {
    let have = tr.memo.get(laneKey(lanes));
    if have >= 0 { return have; }
    let n = lanes.len();
    let t = f.vType[lanes[0]];
    let vt = ir.vecType(t, n);
    if tr.kind.len() >= MAX_NODES { tr.ok = false; }
    // one scalar in every lane
    var same = true;
    for x in lanes {
        if x != lanes[0] { same = false; }
    }
    if same { return addNode(ref tr, K_SPLAT, vt, 0, lanes, pb); }
    // the lanes of a vector made earlier
    var x0 = f.vArgs[lanes[0]].len() > 0 && f.vOp[lanes[0]] == ir.OP_VEXTRACT;
    if x0 {
        let src = f.vArgs[lanes[0]][0];
        var i = 0;
        while i < n && x0 {
            let l = lanes[i];
            if f.vOp[l] != ir.OP_VEXTRACT || f.vArgs[l][0] != src || f.vAuxInt[l] != i { x0 = false; }
            i += 1;
        }
        if x0 && f.vType[src] == vt {
            let k = addNode(ref tr, K_VEC, vt, 0, lanes, pb);
            tr.vec[k] = src;
            return k;
        }
    }
    // the seed's phis: the vector phi
    if tr.phis.len() == n {
        var all = true;
        var i = 0;
        while i < n {
            if lanes[i] != tr.phis[i] { all = false; }
            i += 1;
        }
        if all { return addNode(ref tr, K_PHI, vt, 0, lanes, f.vBlock[lanes[0]]); }
    }
    // distinct values of one block, none already in the tree
    var inBlock = true;
    let lb = f.vBlock[lanes[0]];
    var i = 0;
    while i < n {
        let l = lanes[i];
        if bk.pos[l] < 0 || f.vBlock[l] != lb || tr.laneNode.get(l) >= 0 { inBlock = false; }
        var j = 0;
        while j < i {
            if lanes[j] == l { inBlock = false; }
            j += 1;
        }
        i += 1;
    }
    let op = f.vOp[lanes[0]];
    var alike = inBlock && depth < MAX_DEPTH && tr.ok;
    for l in lanes {
        if f.vOp[l] != op || f.vType[l] != t { alike = false; }
    }
    if alike && op == ir.OP_LOAD && consecutive(f, lanes, ir.size(t)) && !freshArgument(f, lanes) {
        let k = addNode(ref tr, K_LOAD, vt, op, lanes, lb);
        claim(ref tr, bk, k);
        return k;
    }
    if alike && vectorizable(op) {
        let k = addNode(ref tr, K_OP, vt, op, lanes, lb);
        claim(ref tr, bk, k);
        let na = f.vArgs[lanes[0]].len();
        // operands per lane, commutative ones ordered to match lane 0
        var ops = List<List<int>>();
        var a = 0;
        while a < na {
            ref ops.push(List<int>());
            a += 1;
        }
        i = 0;
        while i < n {
            let l = lanes[i];
            var p = f.vArgs[l][0];
            var q = if na > 1 { f.vArgs[l][1] } else { -1 };
            if i > 0 && na > 1 && ir.isCommutative(op) {
                let p0 = ops[0][0];
                let q0 = ops[1][0];
                if matchScore(f, p0, q) + matchScore(f, q0, p) > matchScore(f, p0, p) + matchScore(f, q0, q) {
                    let x = p;
                    p = q;
                    q = x;
                }
            }
            ref ops[0].push(p);
            if na > 1 { ref ops[1].push(q); }
            i += 1;
        }
        var kids = List<int>();
        for o in ops { ref kids.push(build(ref tr, ref f, bk, o, depth + 1, lb)); }
        tr.kids[k] = kids;
        return k;
    }
    addNode(ref tr, K_BUILD, vt, 0, lanes, pb)
}

// claim records node k's lanes as computed by the tree and its anchor.
fn claim(ref Tree tr, view Blk bk, int k) {
    var best = -1;
    var i = 0;
    while i < tr.lanes[k].len() {
        let l = tr.lanes[k][i];
        ref tr.laneNode.put(l, k);
        ref tr.laneIdx.put(l, i);
        if best < 0 || bk.pos[l] > bk.pos[best] { best = l; }
        i += 1;
    }
    tr.anchor[k] = best;
}

// baseOff strips PtrAdds by constants and copies from p: the pointer
// they start from, with the summed offset in off.
fn baseOff(view ir.Func f, int p0, ref int off) : int {
    var p = p0;
    off = 0;
    while true {
        let op = f.vOp[p];
        if op == ir.OP_PTRADD && f.vOp[f.vArgs[p][1]] == ir.OP_CONST {
            off += f.constInt(f.vArgs[p][1]);
            p = f.vArgs[p][0];
        } else if op == ir.OP_COPY {
            p = f.vArgs[p][0];
        } else {
            return p;
        }
    }
    p
}

// freshArgument reports whether loads lanes read, in the entry block, an
// aggregate argument passed by value: memory the caller has just written,
// usually a field at a time. One wide load of it is not forwarded from the
// store buffer and waits for those stores to retire (the ray tracer's
// sphere test ran three times slower for one); the lanes stay scalar
// loads, each forwarded from its own store.
fn freshArgument(view ir.Func f, view List<int> lanes) : bool {
    if f.vBlock[lanes[0]] != f.entry() { return false; }
    var off = 0;
    let base = baseOff(f, f.vArgs[lanes[0]][0], ref off);
    if f.vOp[base] != ir.OP_PARAM { return false; }
    let i = f.paramValues.indexOf(base) ?? -1;
    i >= 0 && i < f.noAlias.len() && f.noAlias[i]
}

// consecutive reports whether loads lanes read one base at offsets
// off, off+es, off+2es, ...
fn consecutive(view ir.Func f, view List<int> lanes, int es) : bool {
    var base0 = -1;
    var off0 = 0;
    var i = 0;
    while i < lanes.len() {
        var off = 0;
        let base = baseOff(f, f.vArgs[lanes[i]][0], ref off);
        if i == 0 {
            base0 = base;
            off0 = off;
        } else if base != base0 || off != off0 + i * es {
            return false;
        }
        i += 1;
    }
    true
}

fn isVecNode(view Tree tr, int k) : bool { tr.kind[k] == K_OP || tr.kind[k] == K_LOAD }

fn posOf(view Tree tr, view Blk bk, int k) : int { bk.pos[tr.anchor[k]] }

// orderOf sorts nodes for making them: a node's operands are in blocks
// that dominate its own, or earlier in it.
fn orderOf(view Tree tr, view Blk bk, int k) : int { bk.rpo[tr.blk[k]] * 1073741824 + posOf(tr, bk, k) }

// internalUse reports whether user u of tree lane x consumes it in vector
// form: u is a lane of an OP node not kept scalar, or a seed store.
fn internalUse(view Tree tr, view ir.Func f, view Blk bk, view List<bool> kept, view List<int> group, int u) : bool {
    let k = tr.laneNode.get(u);
    if k >= 0 && tr.kind[k] == K_OP && !kept[u] { return true; }
    if inList(group, u) || inList(tr.phis, u) { return true; }
    // a bitcast only the seed stores use
    if f.vOp[u] == ir.OP_BITCAST && bk.u.controlUsers(u).len() == 0 {
        for w in bk.u.valueUsers(u) {
            if !inList(group, w) { return false; }
        }
        return true;
    }
    false
}

// attempt vectorizes the tree of lanes (stored by group, when it is a
// store seed) if it is legal and pays.
fn attempt(view opt.Ctx c, ref ir.Func f, view alias.Info ai, view Blk bk, int b, view List<int> lanes, view List<int> group, view List<int> phis) : bool {
    var tr = newTree();
    for p in phis { ref tr.phis.push(p); }
    if phis.len() > 0 { tr.back = f.predIndex(f.vBlock[phis[0]], b); }
    let root = build(ref tr, ref f, bk, lanes, 0, b);
    if !tr.ok { return false; }
    if group.len() == 0 && tr.kind[root] != K_OP { return false; }
    // a phi seed's tree must reach its phis (the vector phi's node): when
    // the back-edge values don't use them, or the "header" is only the
    // join of an if (two predecessors, no loop), there is no loop to
    // carry a vector around
    if phis.len() > 0 && !tr.kind.contains(K_PHI) { return false; }
    // leaves must not hold values the tree computes
    var k = 0;
    while k < tr.kind.len() {
        if tr.kind[k] == K_SPLAT || tr.kind[k] == K_BUILD {
            for l in tr.lanes[k] {
                if tr.laneNode.get(l) >= 0 { return false; }
            }
        }
        k += 1;
    }
    // memory: the stores move to the last of them, each load node to its
    // last lane; nothing they pass may conflict
    var last = -1;
    for s in group {
        if last < 0 || bk.pos[s] > bk.pos[last] { last = s; }
    }
    let vs = f.bValues[b];
    for s in group {
        let l = alias.typedLoc(f, f.vArgs[s][0], f.vType[f.vArgs[s][1]]);
        var p = bk.pos[s] + 1;
        while p < bk.pos[last] {
            let y = vs[p];
            p += 1;
            if inList(group, y) { continue; }
            if alias.reads(ai, c, f, y, l) || alias.writes(ai, c, f, y, l) { return false; }
        }
    }
    k = 0;
    while k < tr.kind.len() {
        if tr.kind[k] == K_LOAD {
            let end = posOf(tr, bk, k);
            let lvs = f.bValues[tr.blk[k]];
            for ld in tr.lanes[k] {
                let l = alias.typedLoc(f, f.vArgs[ld][0], f.vType[ld]);
                var p = bk.pos[ld] + 1;
                while p < end {
                    let y = lvs[p];
                    p += 1;
                    if inList(group, y) { continue; }
                    if alias.writes(ai, c, f, y, l) { return false; }
                }
            }
        }
        k += 1;
    }
    // lanes used before their vector exists stay scalar (kept), which
    // makes their operands used there too (a phi uses its argument at the
    // end of a predecessor, after any vector of the block)
    var kept = util.bools(f.numValues(), false);
    var changed = true;
    while changed {
        changed = false;
        k = 0;
        while k < tr.kind.len() {
            if isVecNode(tr, k) {
                let at = posOf(tr, bk, k);
                for x in tr.lanes[k] {
                    if kept[x] { continue; }
                    for u in bk.u.valueUsers(x) {
                        if internalUse(tr, f, bk, kept, group, u) { continue; }
                        if f.vBlock[u] == tr.blk[k] && bk.pos[u] < at && f.vOp[u] != ir.OP_PHI {
                            kept[x] = true;
                            changed = true;
                            break;
                        }
                    }
                }
            }
            k += 1;
        }
    }
    // the balance
    var gain = 0;
    if group.len() > 0 { gain += group.len() - 1; }
    k = 0;
    while k < tr.kind.len() {
        let n = tr.lanes[k].len();
        let kind = tr.kind[k];
        if kind == K_OP || kind == K_LOAD {
            gain += n - 1;
            var i = 0;
            while i < n {
                let x = tr.lanes[k][i];
                if kept[x] {
                    gain -= 1;
                } else if i > 0 && usedOutside(tr, f, bk, kept, group, x) && exitBlock(tr, f, bk, kept, group, x, tr.blk[k]) < 0 {
                    gain -= 1;
                }
                i += 1;
            }
        } else if kind == K_SPLAT {
            // a splat of a value from another block is likely hoisted
            let s = tr.lanes[k][0];
            if f.vBlock[s] == tr.blk[k] && f.vOp[s] != ir.OP_CONST { gain -= 1; }
        } else if kind == K_BUILD {
            // constants come from one pool load
            gain -= if allConst(f, tr.lanes[k]) { 1 } else { n - 1 };
        } else if kind == K_PHI {
            // the start vector is built before the loop; lanes used outside
            // the tree are extracted in it
            var i = 1;
            while i < n {
                if usedOutside(tr, f, bk, kept, group, tr.lanes[k][i]) { gain -= 1; }
                i += 1;
            }
        } else {
            // the extracts this replaces may die
            var i = 1;
            while i < n {
                let e = tr.lanes[k][i];
                var dies = true;
                for u in bk.u.valueUsers(e) {
                    if !internalUse(tr, f, bk, kept, group, u) { dies = false; }
                }
                if bk.u.controlUsers(e).len() > 0 { dies = false; }
                if dies { gain += 1; }
                i += 1;
            }
        }
        k += 1;
    }
    if gain <= 0 { return false; }
    transform(ref f, ref tr, bk, b, kept, group, last);
    true
}

fn allConst(view ir.Func f, view List<int> xs) : bool {
    for x in xs {
        if f.vOp[x] != ir.OP_CONST { return false; }
    }
    true
}

fn inList(view List<int> xs, int x) : bool {
    for y in xs {
        if y == x { return true; }
    }
    false
}

fn usedOutside(view Tree tr, view ir.Func f, view Blk bk, view List<bool> kept, view List<int> group, int x) : bool {
    if bk.u.controlUsers(x).len() > 0 { return true; }
    for u in bk.u.valueUsers(x) {
        if !internalUse(tr, f, bk, kept, group, u) { return true; }
    }
    false
}

// exitBlock is the block other than b holding every use of x outside the
// tree when b is its only predecessor (a loop's exit: a lane used only
// after the loop is extracted there, once), else -1.
fn exitBlock(view Tree tr, view ir.Func f, view Blk bk, view List<bool> kept, view List<int> group, int x, int b) : int {
    if bk.u.controlUsers(x).len() > 0 { return -1; }
    var ub = -1;
    for u in bk.u.valueUsers(x) {
        if internalUse(tr, f, bk, kept, group, u) { continue; }
        let w = f.vBlock[u];
        if w == b || f.vOp[u] == ir.OP_PHI || (ub >= 0 && w != ub) { return -1; }
        ub = w;
    }
    if ub < 0 || f.bPreds[ub].len() != 1 || f.bPreds[ub][0] != b { return -1; }
    ub
}

// transform makes the tree's vectors, extracts lanes used outside it and
// replaces the seed stores by one vector store.
fn transform(ref ir.Func f, ref Tree tr, view Blk bk, int b, view List<bool> kept, view List<int> group, int last) {
    // OP and LOAD nodes in dominance order: operands come first, and a
    // splat or build shared by several goes before the first
    var order = List<int>();
    var k = 0;
    while k < tr.kind.len() {
        if isVecNode(tr, k) {
            var j = order.len();
            ref order.push(k);
            while j > 0 && orderOf(tr, bk, order[j - 1]) > orderOf(tr, bk, k) {
                order[j] = order[j - 1];
                j -= 1;
            }
            order[j] = k;
        }
        k += 1;
    }
    // a phi seed's vector phi, started from a build of the phis' values
    // from outside the loop (at the end of that predecessor); its back-edge
    // value is the root's vector, set once made
    var vphi = -1;
    if tr.phis.len() > 0 {
        k = 0;
        while k < tr.kind.len() && tr.kind[k] != K_PHI { k += 1; }
        let h = tr.blk[k];
        let ei = 1 - tr.back;
        let e = f.bPreds[h][ei];
        var init = List<int>();
        for p in tr.phis { ref init.push(f.vArgs[p][ei]); }
        let iv = ref f.newValue(ir.OP_VBUILD, tr.vt[k], init);
        f.vPos[iv] = f.vPos[tr.phis[0]];
        ref f.insertAt(e, f.bValues[e].len(), iv);
        var pargs = List<int>();
        for _ in f.bPreds[h] { ref pargs.push(iv); }
        vphi = ref f.newValue(ir.OP_PHI, tr.vt[k], pargs);
        f.vPos[vphi] = f.vPos[tr.phis[0]];
        ref f.insertAt(h, f.numPhis(h), vphi);
        tr.vec[k] = vphi;
        var i = tr.phis.len() - 1;
        while i >= 0 {
            let x = tr.phis[i];
            if usedOutside(tr, f, bk, kept, group, x) {
                let ex = ref f.newValue1(ir.OP_VEXTRACT, ir.elemType(tr.vt[k]), vphi);
                f.vAuxInt[ex] = i;
                f.vPos[ex] = f.vPos[x];
                ref f.insertAt(h, f.numPhis(h), ex);
                replaceOutside(ref f, tr, bk, kept, group, x, ex);
            }
            i -= 1;
        }
    }
    for n in order {
        let anchor = tr.anchor[n];
        var after = anchor;
        var args = List<int>();
        if tr.kind[n] == K_LOAD {
            ref args.push(f.vArgs[tr.lanes[n][0]][0]);
        } else {
            for kid in tr.kids[n] { ref args.push(leafVec(ref f, ref tr, kid, anchor, ref after)); }
        }
        let v = ref f.newValue(tr.op[n], tr.vt[n], args);
        f.vPos[v] = f.vPos[anchor];
        ref f.insertAt(tr.blk[n], f.index(after) + 1, v);
        tr.vec[n] = v;
        // lanes used outside: extract them right after
        var at = v;
        var i = tr.lanes[n].len() - 1;
        while i >= 0 {
            let x = tr.lanes[n][i];
            if !kept[x] && usedOutside(tr, f, bk, kept, group, x) {
                let e = ref f.newValue1(ir.OP_VEXTRACT, ir.elemType(tr.vt[n]), v);
                f.vAuxInt[e] = i;
                f.vPos[e] = f.vPos[x];
                let ub = exitBlock(tr, f, bk, kept, group, x, tr.blk[n]);
                if ub >= 0 {
                    ref f.insertAt(ub, f.numPhis(ub), e);
                } else {
                    ref f.insertAt(tr.blk[n], f.index(v) + 1, e);
                }
                replaceOutside(ref f, tr, bk, kept, group, x, e);
            }
            i -= 1;
        }
    }
    if vphi >= 0 { ref f.setArg(vphi, tr.back, tr.vec[0]); }
    if group.len() > 0 {
        // the root is node 0; a leaf root (a splat, a build, an earlier
        // vector) is made after the last store
        var after = last;
        let rv = if isVecNode(tr, 0) { tr.vec[0] } else { leafVec(ref f, ref tr, 0, last, ref after) };
        let st = ref f.newValue2(ir.OP_STORE, ir.VOID, f.vArgs[group[0]][0], rv);
        f.vPos[st] = f.vPos[last];
        ref f.insertAt(b, f.index(after) + 1, st);
        for s in group { opt.killValue(ref f, s); }
        opt.compact(ref f);
    }
}

// leafVec returns node k's vector, making a splat or build of it right
// after value after (which it then becomes) the first time.
fn leafVec(ref ir.Func f, ref Tree tr, int k, int anchor, ref int after) : int {
    if tr.vec[k] >= 0 { return tr.vec[k]; }
    var v = -1;
    if tr.kind[k] == K_SPLAT {
        v = ref f.newValue1(ir.OP_VSPLAT, tr.vt[k], tr.lanes[k][0]);
    } else {
        v = ref f.newValue(ir.OP_VBUILD, tr.vt[k], tr.lanes[k]);
    }
    f.vPos[v] = f.vPos[anchor];
    ref f.insertAt(f.vBlock[after], f.index(after) + 1, v);
    after = v;
    tr.vec[k] = v;
    v
}

// replaceOutside points the uses of x outside the tree at e.
fn replaceOutside(ref ir.Func f, view Tree tr, view Blk bk, view List<bool> kept, view List<int> group, int x, int e) {
    for u in bk.u.valueUsers(x) {
        if internalUse(tr, f, bk, kept, group, u) { continue; }
        var i = 0;
        while i < f.vArgs[u].len() {
            if f.vArgs[u][i] == x { ref f.setArg(u, i, e); }
            i += 1;
        }
    }
    for cb in bk.u.controlUsers(x) {
        var i = 0;
        while i < f.bControls[cb].len() {
            if f.bControls[cb][i] == x {
                f.bControls[cb][i] = e;
                f.vUses[x] -= 1;
                f.vUses[e] += 1;
            }
            i += 1;
        }
    }
}
