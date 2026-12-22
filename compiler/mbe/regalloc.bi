// regalloc: register allocation by iterated register coalescing (George &
// Appel) over the MIR (a port of compiler/backend/regalloc.go): liveness
// analysis, an interference graph with precolored physical registers,
// conservative coalescing (Briggs for virtual pairs, George for
// precolored), spill cost = sum of 10^loopdepth over occurrences divided by
// degree, and spill code rewriting with a restart. Values live across
// calls interfere with all caller-saved registers and therefore end up in
// callee-saved registers (or memory).

import util;
import mir.eval;
import mx86.x86;
import mx86.insts;
import mbe.mir;
import mbe.arm64_mir;
import mesp.ops as me;

// ---------------------------------------------------------------------------
// CFG helpers

fn computePreds(ref mir.MFunc mf) {
    for h in mf.blocks { ref mf.bl[h].preds.clear(); }
    for h in mf.blocks {
        let ss = mf.bl[h].term.succs;
        for s in ss { ref mf.bl[s].preds.push(h); }
    }
}

struct LoopState {
    List<int> idx;
    List<bool> visited;
    List<int> post;
}

// ldfs is Go's recursive dfs closure, the postorder of the blocks
// reachable from i, with an explicit stack: native stacks don't grow as
// Go's do, and a function of thousands of blocks went that deep.
fn ldfs(view mir.MFunc mf, ref LoopState st, int i) {
    var stack = List<int>();
    var next = List<int>();
    st.visited[i] = true;
    ref stack.push(i);
    ref next.push(0);
    while stack.len() > 0 {
        let top = stack.len() - 1;
        let b = stack[top];
        let h = mf.blocks[b];
        let k = next[top];
        if k < mf.bl[h].term.succs.len() {
            next[top] = k + 1;
            let si = st.idx[mf.bl[h].term.succs[k]];
            if !st.visited[si] {
                st.visited[si] = true;
                ref stack.push(si);
                ref next.push(0);
            }
        } else {
            ref st.post.push(b);
            ref stack.truncate(top);
            ref next.truncate(top);
        }
    }
}

fn intersect(view List<int> rpoNum, view List<int> idom, int a0, int b0) : int {
    var a = a0;
    var b = b0;
    while a != b {
        while rpoNum[a] > rpoNum[b] { a = idom[a]; }
        while rpoNum[b] > rpoNum[a] { b = idom[b]; }
    }
    a
}

fn dominates(view List<int> idom, int a, int b0) : bool {
    var b = b0;
    while true {
        if a == b { return true; }
        if b == 0 || idom[b] < 0 { return false; }
        b = idom[b];
    }
    false
}

// computeLoopDepth sets the blocks' depth from natural loops.
fn computeLoopDepth(ref mir.MFunc mf) {
    computePreds(ref mf);
    let n = mf.blocks.len();
    var st = LoopState { idx: util.ints(mf.bl.len(), -1), visited: util.bools(n, false), post: List<int>() };
    var i = 0;
    while i < n {
        st.idx[mf.blocks[i]] = i;
        mf.bl[mf.blocks[i]].depth = 0;
        i += 1;
    }
    // RPO from entry
    ldfs(mf, ref st, 0);
    var rpoNum = util.ints(n, -1);
    var rpo = List<int>();
    i = st.post.len() - 1;
    while i >= 0 {
        rpoNum[st.post[i]] = rpo.len();
        ref rpo.push(st.post[i]);
        i -= 1;
    }
    var idom = util.ints(n, -1);
    idom[0] = 0;
    var changed = true;
    while changed {
        changed = false;
        var k = 1;
        while k < rpo.len() {
            let bi = rpo[k];
            var nd = -1;
            for p in mf.bl[mf.blocks[bi]].preds {
                let pi = st.idx[p];
                if idom[pi] < 0 { continue; }
                if nd < 0 { nd = pi; } else { nd = intersect(rpoNum, idom, pi, nd); }
            }
            if nd >= 0 && idom[bi] != nd {
                idom[bi] = nd;
                changed = true;
            }
            k += 1;
        }
    }
    // loop bodies by header
    var hdr = util.IntMap.new();
    var bodies = List<List<bool>>();
    for bi in rpo {
        for s in mf.bl[mf.blocks[bi]].term.succs {
            let h = st.idx[s];
            if rpoNum[h] >= 0 && dominates(idom, h, bi) {
                var k = hdr.get(h);
                if k < 0 {
                    k = bodies.len();
                    ref hdr.put(h, k);
                    var body = util.bools(n, false);
                    body[h] = true;
                    ref bodies.push(mem.take(body));
                }
                var stack = List<int>();
                ref stack.push(bi);
                while stack.len() > 0 {
                    let x = stack[stack.len() - 1];
                    ref stack.pop();
                    if bodies[k][x] { continue; }
                    bodies[k][x] = true;
                    for p in mf.bl[mf.blocks[x]].preds {
                        if rpoNum[st.idx[p]] >= 0 { ref stack.push(st.idx[p]); }
                    }
                }
            }
        }
    }
    for body in bodies {
        var x = 0;
        while x < n {
            if body[x] { mf.bl[mf.blocks[x]].depth += 1; }
            x += 1;
        }
    }
}

// ---------------------------------------------------------------------------
// Sets

fn newBitset(int n) : List<int> { util.ints((n + 63) / 64, 0) }
fn bsHas(view List<int> s, int i) : bool { (s[i >> 6] & (1 << (i & 63))) != 0 }
fn bsAdd(ref List<int> s, int i) { s[i >> 6] = s[i >> 6] | (1 << (i & 63)); }

// bsMembers lists the members in increasing order (Go's forEach).
fn bsMembers(view List<int> s) : List<int> {
    var out = List<int>();
    var w = 0;
    while w < s.len() {
        var x = s[w];
        while x != 0 {
            let t = x & -x;
            ref out.push(w * 64 + eval.tz64(x));
            x = x ^ t;
        }
        w += 1;
    }
    out
}

// SparseSet supports O(1) add/remove/has and iteration over members.
struct SparseSet {
    List<int> dense;
    List<int> sparse;
}

fn newSparseSet(int n) : SparseSet { SparseSet { dense: List<int>(), sparse: util.ints(n, 0) } }

impl SparseSet {
    fn has(view self, int i) : bool {
        let p = self.sparse[i];
        p < self.dense.len() && self.dense[p] == i
    }

    fn add(ref self, int i) {
        if !self.has(i) {
            self.sparse[i] = self.dense.len();
            ref self.dense.push(i);
        }
    }

    fn remove(ref self, int i) {
        if self.has(i) {
            let p = self.sparse[i];
            let last = self.dense[self.dense.len() - 1];
            self.dense[p] = last;
            self.sparse[last] = p;
            ref self.dense.truncate(self.dense.len() - 1);
        }
    }

    fn clear(ref self) { ref self.dense.clear(); }
}

// ---------------------------------------------------------------------------
// Liveness

// LiveInfo is the registers live out of each block: as bits (liveOut), or
// for a large function as sorted lists (outList, with sparse set).
struct LiveInfo {
    List<List<int>> liveIn;
    List<List<int>> liveOut;
    bool sparse = false;
    List<List<int>> outList = List<List<int>>();
}

impl LiveInfo {
    // outOf lists the registers live out of block bi, in increasing order.
    fn outOf(view self, int bi) : List<int> {
        if self.sparse { return self.outList[bi]; }
        bsMembers(self.liveOut[bi])
    }
}

// instRegs lists an instruction's used and defined registers (Go's
// instRegs; the stack pointer is left out).
fn instRegs(view mir.MFunc mf, view mir.Inst ins, ref List<int> uses, ref List<int> defs) {
    let refs = mir.regRefs(ins);
    var k = 0;
    while k < refs.len() {
        let r = mir.getReg(ins, refs[k]);
        let role = refs[k + 1];
        k += 2;
        if mf.fixedReg(r) { continue; }
        if role & mir.ROLE_USE != 0 { ref uses.push(r); }
        if role & mir.ROLE_DEF != 0 { ref defs.push(r); }
    }
}

fn termRegs(view mir.Term t, ref List<int> uses, ref List<int> defs) {
    let refs = mir.termRefs(t);
    var k = 0;
    while k < refs.len() {
        let r = mir.getTermReg(t, refs[k]);
        let role = refs[k + 1];
        k += 2;
        if role & mir.ROLE_USE != 0 { ref uses.push(r); }
        if role & mir.ROLE_DEF != 0 { ref defs.push(r); }
    }
}

fn see(ref List<int> g, ref List<int> k, view List<int> uses, view List<int> defs) {
    for u in uses {
        if !bsHas(k, u) { bsAdd(ref g, u); }
    }
    for d in defs { bsAdd(ref k, d); }
}

fn liveness(ref mir.MFunc mf) : LiveInfo {
    let n = mf.cls.len();
    let nb = mf.blocks.len();
    if nb * ((n + 63) / 64) > mf.denseLiveWords { return sparseLiveness(ref mf); }
    var li = LiveInfo { liveIn: List<List<int>>(), liveOut: List<List<int>>() };
    var gen = List<List<int>>();
    var kill = List<List<int>>();
    var i = 0;
    while i < nb {
        let h = mf.blocks[i];
        mf.bl[h].id = i;
        var g = newBitset(n);
        var k = newBitset(n);
        for ins in mf.bl[h].insts {
            var us = List<int>();
            var ds = List<int>();
            instRegs(mf, ins, ref us, ref ds);
            see(ref g, ref k, us, ds);
        }
        var us = List<int>();
        var ds = List<int>();
        termRegs(mf.bl[h].term, ref us, ref ds);
        see(ref g, ref k, us, ds);
        ref gen.push(mem.take(g));
        ref kill.push(mem.take(k));
        ref li.liveIn.push(newBitset(n));
        ref li.liveOut.push(newBitset(n));
        i += 1;
    }
    let words = (n + 63) / 64;
    var changed = true;
    while changed {
        changed = false;
        i = nb - 1;
        while i >= 0 {
            let h = mf.blocks[i];
            for s in mf.bl[h].term.succs {
                let si = mf.bl[s].id;
                var w = 0;
                while w < words {
                    li.liveOut[i][w] = li.liveOut[i][w] | li.liveIn[si][w];
                    w += 1;
                }
            }
            var w = 0;
            while w < words {
                let nw = gen[i][w] | (li.liveOut[i][w] & ~kill[i][w]);
                if nw != li.liveIn[i][w] {
                    li.liveIn[i][w] = nw;
                    changed = true;
                }
                w += 1;
            }
            i -= 1;
        }
    }
    li
}

// sparseLiveness is liveness as sorted lists of registers. Its size is
// the number of (block, live register) pairs, not blocks times registers:
// a long chain of blocks has few registers live across each.
fn sparseLiveness(ref mir.MFunc mf) : LiveInfo {
    let n = mf.cls.len();
    let nb = mf.blocks.len();
    var gen = List<List<int>>.withCapacity(nb);
    var kill = List<List<int>>.withCapacity(nb);
    var inl = List<List<int>>.withCapacity(nb);
    var outl = List<List<int>>.withCapacity(nb);
    // the block a register was last used before a def in, or defined in
    var gmark = util.ints(n, -1);
    var kmark = util.ints(n, -1);
    var i = 0;
    while i < nb {
        let h = mf.blocks[i];
        mf.bl[h].id = i;
        var g = List<int>();
        var k = List<int>();
        var us = List<int>();
        var ds = List<int>();
        var j = 0;
        let ni = mf.bl[h].insts.len();
        while j <= ni {
            ref us.clear();
            ref ds.clear();
            if j < ni { instRegs(mf, mf.bl[h].insts[j], ref us, ref ds); } else { termRegs(mf.bl[h].term, ref us, ref ds); }
            for u in us {
                if kmark[u] != i && gmark[u] != i {
                    gmark[u] = i;
                    ref g.push(u);
                }
            }
            for d in ds {
                if kmark[d] != i {
                    kmark[d] = i;
                    ref k.push(d);
                }
            }
            j += 1;
        }
        ref g.sort();
        ref k.sort();
        ref gen.push(mem.take(g));
        ref kill.push(mem.take(k));
        ref inl.push(List<int>());
        ref outl.push(List<int>());
        i += 1;
    }
    var changed = true;
    while changed {
        changed = false;
        i = nb - 1;
        while i >= 0 {
            let h = mf.blocks[i];
            var o = List<int>();
            for s in mf.bl[h].term.succs { o = sortedUnion(o, inl[mf.bl[s].id]); }
            let ni = sortedUnion(gen[i], sortedMinus(o, kill[i]));
            // the sets only grow, so a change is a change of size
            if ni.len() != inl[i].len() {
                inl[i] = ni;
                changed = true;
            }
            outl[i] = o;
            i -= 1;
        }
    }
    LiveInfo { liveIn: List<List<int>>(), liveOut: List<List<int>>(), sparse: true, outList: outl }
}

// sortedUnion merges two increasing lists without repeats.
fn sortedUnion(view List<int> a, view List<int> b) : List<int> {
    if a.len() == 0 { return b; }
    if b.len() == 0 { return a; }
    var out = List<int>.withCapacity(a.len() + b.len());
    var i = 0;
    var j = 0;
    while i < a.len() && j < b.len() {
        if a[i] < b[j] {
            ref out.push(a[i]);
            i += 1;
        } else if b[j] < a[i] {
            ref out.push(b[j]);
            j += 1;
        } else {
            ref out.push(a[i]);
            i += 1;
            j += 1;
        }
    }
    while i < a.len() {
        ref out.push(a[i]);
        i += 1;
    }
    while j < b.len() {
        ref out.push(b[j]);
        j += 1;
    }
    out
}

// sortedMinus is a without the members of b; both are increasing.
fn sortedMinus(view List<int> a, view List<int> b) : List<int> {
    if a.len() == 0 || b.len() == 0 { return a; }
    var out = List<int>.withCapacity(a.len());
    var j = 0;
    for x in a {
        while j < b.len() && b[j] < x { j += 1; }
        if j < b.len() && b[j] == x { continue; }
        ref out.push(x);
    }
    out
}

// ---------------------------------------------------------------------------
// Iterated register coalescing

const ST_PRECOLORED = 0;
const ST_INITIAL = 1;
const ST_SIMPLIFY = 2;
const ST_FREEZE = 3;
const ST_SPILL = 4;
const ST_SPILLED = 5;
const ST_COALESCED = 6;
const ST_COLORED = 7;
const ST_SELECT = 8;
const ST_UNUSED = 9;

const MV_WORKLIST = 0;
const MV_ACTIVE = 1;
const MV_COALESCED = 2;
const MV_CONSTRAINED = 3;
const MV_FROZEN = 4;

const INF_DEGREE = 1073741824;

struct Irc {
    int n;
    List<int> k;
    List<List<int>> colors;
    List<int> cls;
    List<bool> noSpill;
    List<List<int>> adjList;
    List<int> degree;
    List<int> alias;
    List<int> color;
    List<int> state;
    List<int> wlPos;
    List<List<int>> moveList;
    List<int> mvDst;
    List<int> mvSrc;
    List<int> mstate;
    List<f64> cost;
    bool useBits;
    List<int> adjBits;
    util.IntMap adjMap;

    List<int> simplifyWL;
    List<int> freezeWL;
    List<int> spillWL;
    List<int> worklistMoves;
    List<int> selectStack;
    List<int> spilled;
    List<int> mark;
    int stamp;
    // wide: the vreg holds a vector; wideClobbers are the registers a call
    // changes in part, so a vector live across it may not stay there
    // either (arm64: V8..V15 keep only their low 64 bits)
    List<bool> wide;
    List<int> wideClobbers;
}

fn newIrc() : Irc {
    Irc {
        n: 0, k: List<int>(), colors: List<List<int>>(), cls: List<int>(), noSpill: List<bool>(), adjList: List<List<int>>(),
        degree: List<int>(), alias: List<int>(), color: List<int>(), state: List<int>(), wlPos: List<int>(), moveList: List<List<int>>(),
        mvDst: List<int>(), mvSrc: List<int>(), mstate: List<int>(), cost: List<f64>(), useBits: true, adjBits: List<int>(), adjMap: util.IntMap.new(),
        simplifyWL: List<int>(), freezeWL: List<int>(), spillWL: List<int>(), worklistMoves: List<int>(), selectStack: List<int>(),
        spilled: List<int>(), mark: List<int>(), stamp: 0, wide: List<bool>(), wideClobbers: List<int>(),
    }
}

impl Irc {
    fn adjHas(view self, int u0, int v0) : bool {
        var u = u0;
        var v = v0;
        if self.useBits {
            if u > v {
                u = v0;
                v = u0;
            }
            let i = v * (v + 1) / 2 + u;
            return (self.adjBits[i >> 6] & (1 << (i & 63))) != 0;
        }
        self.adjMap.get((u << 32) | v) >= 0
    }

    fn adjAdd(ref self, int u0, int v0) {
        var u = u0;
        var v = v0;
        if self.useBits {
            if u > v {
                u = v0;
                v = u0;
            }
            let i = v * (v + 1) / 2 + u;
            self.adjBits[i >> 6] = self.adjBits[i >> 6] | (1 << (i & 63));
            return;
        }
        ref self.adjMap.put((u << 32) | v, 1);
        ref self.adjMap.put((v << 32) | u, 1);
    }

    fn addEdge(ref self, int u, int v) {
        if u == v || self.cls[u] != self.cls[v] || self.adjHas(u, v) { return; }
        ref self.adjAdd(u, v);
        if self.state[u] != ST_PRECOLORED {
            ref self.adjList[u].push(v);
            self.degree[u] += 1;
        }
        if self.state[v] != ST_PRECOLORED {
            ref self.adjList[v].push(u);
            self.degree[v] += 1;
        }
    }

    fn K(view self, int i) : int { self.k[self.cls[i]] }

    fn wlAdd(ref self, int st, int i) {
        self.state[i] = st;
        if st == ST_SIMPLIFY {
            self.wlPos[i] = self.simplifyWL.len();
            ref self.simplifyWL.push(i);
        } else if st == ST_FREEZE {
            self.wlPos[i] = self.freezeWL.len();
            ref self.freezeWL.push(i);
        } else {
            self.wlPos[i] = self.spillWL.len();
            ref self.spillWL.push(i);
        }
    }

    fn wlRemove(ref self, int st, int i) {
        let p = self.wlPos[i];
        if st == ST_SIMPLIFY {
            let last = self.simplifyWL[self.simplifyWL.len() - 1];
            self.simplifyWL[p] = last;
            self.wlPos[last] = p;
            ref self.simplifyWL.truncate(self.simplifyWL.len() - 1);
        } else if st == ST_FREEZE {
            let last = self.freezeWL[self.freezeWL.len() - 1];
            self.freezeWL[p] = last;
            self.wlPos[last] = p;
            ref self.freezeWL.truncate(self.freezeWL.len() - 1);
        } else {
            let last = self.spillWL[self.spillWL.len() - 1];
            self.spillWL[p] = last;
            self.wlPos[last] = p;
            ref self.spillWL.truncate(self.spillWL.len() - 1);
        }
    }

    fn moveTo(ref self, int i, int st) {
        let cur = self.state[i];
        if cur == ST_SIMPLIFY || cur == ST_FREEZE || cur == ST_SPILL { ref self.wlRemove(cur, i); }
        if st == ST_SIMPLIFY || st == ST_FREEZE || st == ST_SPILL { ref self.wlAdd(st, i); } else { self.state[i] = st; }
    }

    fn moveRelated(view self, int n) : bool {
        for m in self.moveList[n] {
            let s = self.mstate[m];
            if s == MV_ACTIVE || s == MV_WORKLIST { return true; }
        }
        false
    }

    fn enableMoves(ref self, int n) {
        let cnt = self.moveList[n].len();
        var i = 0;
        while i < cnt {
            let m = self.moveList[n][i];
            if self.mstate[m] == MV_ACTIVE {
                self.mstate[m] = MV_WORKLIST;
                ref self.worklistMoves.push(m);
            }
            i += 1;
        }
    }

    fn adjActive(view self, int m) : bool {
        let s = self.state[m];
        s != ST_SELECT && s != ST_COALESCED
    }

    fn decrementDegree(ref self, int m) {
        if self.state[m] == ST_PRECOLORED { return; }
        let d = self.degree[m];
        self.degree[m] -= 1;
        if d == self.K(m) {
            ref self.enableMoves(m);
            let cnt = self.adjList[m].len();
            var i = 0;
            while i < cnt {
                let x = self.adjList[m][i];
                if self.adjActive(x) { ref self.enableMoves(x); }
                i += 1;
            }
            if self.state[m] == ST_SPILL {
                if self.moveRelated(m) { ref self.moveTo(m, ST_FREEZE); } else { ref self.moveTo(m, ST_SIMPLIFY); }
            }
        }
    }

    fn getAlias(view self, int n0) : int {
        var n = n0;
        while self.state[n] == ST_COALESCED { n = self.alias[n]; }
        n
    }

    fn addWorkList(ref self, int u) {
        if self.state[u] != ST_PRECOLORED && !self.moveRelated(u) && self.degree[u] < self.K(u) && self.state[u] == ST_FREEZE { ref self.moveTo(u, ST_SIMPLIFY); }
    }

    fn ok(view self, int t, int r) : bool { self.degree[t] < self.K(t) || self.state[t] == ST_PRECOLORED || self.adjHas(t, r) }

    // conservative is the Briggs test: the merged node has fewer than K
    // neighbors of significant degree.
    fn conservative(ref self, int u, int v) : bool {
        var k = 0;
        let kk = self.K(u);
        self.stamp += 1;
        let st = self.stamp;
        var pass = 0;
        while pass < 2 {
            let x = if pass == 0 { u } else { v };
            for nn in self.adjList[x] {
                let s = self.state[nn];
                if s == ST_SELECT || s == ST_COALESCED || self.mark[nn] == st { continue; }
                self.mark[nn] = st;
                if self.state[nn] == ST_PRECOLORED || self.degree[nn] >= kk {
                    k += 1;
                    if k >= kk { return false; }
                }
            }
            pass += 1;
        }
        true
    }

    fn combine(ref self, int u, int v) {
        ref self.moveTo(v, ST_COALESCED);
        self.alias[v] = u;
        ref self.enableMoves(v);
        // v's moves go to u and v keeps none, as nothing reads the moves of
        // a coalesced node. A copy left in each node took memory quadratic
        // in the length of a chain of coalesces (a variable carried through
        // thousands of joins: 6 GB for 20000).
        let mv = mem.take(self.moveList[v]);
        for m in mv { ref self.moveList[u].push(m); }
        let cnt = self.adjList[v].len();
        var i = 0;
        while i < cnt {
            let t = self.adjList[v][i];
            if self.adjActive(t) {
                ref self.addEdge(t, u);
                ref self.decrementDegree(t);
            }
            i += 1;
        }
        if self.degree[u] >= self.K(u) && self.state[u] == ST_FREEZE { ref self.moveTo(u, ST_SPILL); }
    }

    fn coalesce(ref self) {
        let m = self.worklistMoves[self.worklistMoves.len() - 1];
        ref self.worklistMoves.truncate(self.worklistMoves.len() - 1);
        if self.mstate[m] != MV_WORKLIST { return; }
        let x = self.getAlias(self.mvDst[m]);
        let y = self.getAlias(self.mvSrc[m]);
        var u = x;
        var v = y;
        if self.state[y] == ST_PRECOLORED {
            u = y;
            v = x;
        }
        if u == v {
            self.mstate[m] = MV_COALESCED;
            ref self.addWorkList(u);
        } else if self.state[v] == ST_PRECOLORED || self.adjHas(u, v) {
            self.mstate[m] = MV_CONSTRAINED;
            ref self.addWorkList(u);
            ref self.addWorkList(v);
        } else {
            var okAll = false;
            if self.state[u] == ST_PRECOLORED {
                okAll = true;
                for t in self.adjList[v] {
                    if self.adjActive(t) && okAll && !self.ok(t, u) { okAll = false; }
                }
            } else {
                okAll = ref self.conservative(u, v);
            }
            if okAll {
                self.mstate[m] = MV_COALESCED;
                ref self.combine(u, v);
                ref self.addWorkList(u);
            } else {
                self.mstate[m] = MV_ACTIVE;
            }
        }
    }

    fn freezeMoves(ref self, int u) {
        let ml = self.moveList[u];
        for m in ml {
            let s = self.mstate[m];
            if s != MV_ACTIVE && s != MV_WORKLIST { continue; }
            let x = self.mvDst[m];
            let y = self.mvSrc[m];
            var v = 0;
            if self.getAlias(y) == self.getAlias(u) { v = self.getAlias(x); } else { v = self.getAlias(y); }
            self.mstate[m] = MV_FROZEN;
            if self.state[v] == ST_FREEZE && !self.moveRelated(v) && self.degree[v] < self.K(v) { ref self.moveTo(v, ST_SIMPLIFY); }
        }
    }

    fn freeze(ref self) {
        let u = self.freezeWL[self.freezeWL.len() - 1];
        ref self.moveTo(u, ST_SIMPLIFY);
        ref self.freezeMoves(u);
    }

    fn simplify(ref self) {
        let n = self.simplifyWL[self.simplifyWL.len() - 1];
        ref self.wlRemove(ST_SIMPLIFY, n);
        self.state[n] = ST_SELECT;
        ref self.selectStack.push(n);
        let cnt = self.adjList[n].len();
        var i = 0;
        while i < cnt {
            let m = self.adjList[n][i];
            if self.adjActive(m) { ref self.decrementDegree(m); }
            i += 1;
        }
    }

    fn selectSpill(ref self) {
        var best = -1;
        var f64 bestCost = core.bitcast<f64>(9218868437227405312);
        for n in self.spillWL {
            var f64 c = self.cost[n] / f64(self.degree[n] + 1);
            if self.noSpill[n] { c = core.bitcast<f64>(9218868437227405312); }
            if best < 0 || c < bestCost {
                best = n;
                bestCost = c;
            }
        }
        ref self.moveTo(best, ST_SIMPLIFY);
        ref self.freezeMoves(best);
    }

    fn assignColors(ref self) {
        while self.selectStack.len() > 0 {
            let n = self.selectStack[self.selectStack.len() - 1];
            ref self.selectStack.truncate(self.selectStack.len() - 1);
            let c = self.cls[n];
            var forbidden = util.bools(mir.FIRST_VIRT, false);
            for w0 in self.adjList[n] {
                let w = self.getAlias(w0);
                let s = self.state[w];
                if s == ST_COLORED || s == ST_PRECOLORED { forbidden[self.color[w]] = true; }
            }
            var chosen = -1;
            // biased coloring: prefer a move partner's color
            for m in self.moveList[n] {
                var p = self.getAlias(self.mvDst[m]);
                if p == n { p = self.getAlias(self.mvSrc[m]); }
                let s = self.state[p];
                if (s == ST_COLORED || s == ST_PRECOLORED) && !forbidden[self.color[p]] && self.cls[p] == c {
                    chosen = self.color[p];
                    break;
                }
            }
            if chosen < 0 {
                for col in self.colors[c] {
                    if !forbidden[col] {
                        chosen = col;
                        break;
                    }
                }
            }
            if chosen < 0 {
                self.state[n] = ST_SPILLED;
                ref self.spilled.push(n);
            } else {
                self.state[n] = ST_COLORED;
                self.color[n] = chosen;
            }
        }
        var i = mir.FIRST_VIRT;
        while i < self.n {
            if self.state[i] == ST_COALESCED { self.color[i] = self.color[self.getAlias(i)]; }
            i += 1;
        }
    }

    fn touch(ref self, int r, f64 w) {
        self.cost[r] = self.cost[r] + w;
        if self.state[r] == ST_UNUSED { self.state[r] = ST_INITIAL; }
    }
}

// step is one instruction of the interference graph's build, walking
// backwards (Go's closure in run).
fn step(ref Irc a, ref SparseSet live, ref List<bool> crossed, view List<int> uses, view List<int> defs0, bool isMove, bool early, bool isCall, f64 w) {
    for r in uses { ref a.touch(r, w); }
    for r in defs0 { ref a.touch(r, w); }
    if isMove {
        ref live.remove(uses[0]);
        let m = a.mvDst.len();
        ref a.mvDst.push(defs0[0]);
        ref a.mvSrc.push(uses[0]);
        ref a.mstate.push(MV_WORKLIST);
        ref a.moveList[defs0[0]].push(m);
        ref a.moveList[uses[0]].push(m);
        ref a.worklistMoves.push(m);
    }
    var defs = defs0;
    if isCall {
        // The clobbered registers interfere with every value live across
        // the call; add those edges once per value.
        for l in live.dense {
            if l >= mir.FIRST_VIRT && !crossed[l] {
                crossed[l] = true;
                for d in defs { ref a.addEdge(l, d); }
                if l < a.wide.len() && a.wide[l] {
                    for d in a.wideClobbers { ref a.addEdge(l, d); }
                }
            }
        }
        for d in defs { ref live.remove(d); }
        defs = List<int>();
    }
    for d in defs { ref live.add(d); }
    for d in defs {
        for l in live.dense { ref a.addEdge(l, d); }
    }
    if early {
        for d in defs {
            for u in uses { ref a.addEdge(d, u); }
        }
    }
    for d in defs { ref live.remove(d); }
    for u in uses { ref live.add(u); }
}

// run performs one round of allocation. It returns the spilled nodes
// (empty on success, with a.color filled in).
fn run(ref Irc a, ref mir.MFunc mf, view LiveInfo li) : List<int> {
    let n = mf.cls.len();
    a.n = n;
    a.k = List<int>();
    ref a.k.push(a.colors[0].len());
    ref a.k.push(a.colors[1].len());
    a.cls = mf.cls;
    a.noSpill = mf.noSpill;
    a.wide = mf.wide;
    a.adjList = List<List<int>>.withCapacity(n);
    a.moveList = List<List<int>>.withCapacity(n);
    var i = 0;
    while i < n {
        ref a.adjList.push(List<int>());
        ref a.moveList.push(List<int>());
        i += 1;
    }
    a.degree = util.ints(n, 0);
    a.alias = util.ints(n, 0);
    a.color = util.ints(n, -1);
    a.state = util.ints(n, ST_UNUSED);
    a.wlPos = util.ints(n, 0);
    a.cost = List<f64>.withCapacity(n);
    i = 0;
    while i < n {
        ref a.cost.push(f64(0));
        i += 1;
    }
    a.mark = util.ints(n, 0);
    a.stamp = 0;
    a.mvDst = List<int>();
    a.mvSrc = List<int>();
    a.mstate = List<int>();
    a.simplifyWL = List<int>();
    a.freezeWL = List<int>();
    a.spillWL = List<int>();
    a.worklistMoves = List<int>();
    a.selectStack = List<int>();
    a.spilled = List<int>();
    if n <= 16384 {
        a.useBits = true;
        a.adjBits = util.ints((n * (n + 1) / 2 + 63) / 64, 0);
        a.adjMap = util.IntMap.new();
    } else {
        a.useBits = false;
        a.adjBits = List<int>();
        a.adjMap = util.IntMap.new();
    }
    i = 0;
    while i < mir.FIRST_VIRT && i < n {
        a.state[i] = ST_PRECOLORED;
        a.color[i] = i;
        a.degree[i] = INF_DEGREE;
        i += 1;
    }
    // Build.
    var live = newSparseSet(n);
    var crossed = util.bools(n, false);
    var bi = 0;
    while bi < mf.blocks.len() {
        let h = mf.blocks[bi];
        var f64 w = f64(1);
        var d = 0;
        while d < mf.bl[h].depth && d < 6 {
            w = w * f64(10);
            d += 1;
        }
        ref live.clear();
        for x in li.outOf(bi) { ref live.add(x); }
        var tu = List<int>();
        var td = List<int>();
        termRegs(mf.bl[h].term, ref tu, ref td);
        step(ref a, ref live, ref crossed, tu, td, false, mf.bl[h].term.kind == mir.T_SWITCH, false, w);
        var k = mf.bl[h].insts.len() - 1;
        while k >= 0 {
            var u = List<int>();
            var df = List<int>();
            instRegs(mf, mf.bl[h].insts[k], ref u, ref df);
            // a copy of a fixed register (RISC-V's zero) has nothing to coalesce
            step(ref a, ref live, ref crossed, u, df, u.len() > 0 && df.len() > 0 && isRegMove(mf.bl[h].insts[k]), mf.bl[h].insts[k].early, mf.bl[h].insts[k].op == mir.M_CALL, w);
            k -= 1;
        }
        bi += 1;
    }
    // Make worklists.
    i = mir.FIRST_VIRT;
    while i < n {
        if a.state[i] == ST_INITIAL {
            if a.degree[i] >= a.K(i) {
                ref a.wlAdd(ST_SPILL, i);
            } else if a.moveRelated(i) {
                ref a.wlAdd(ST_FREEZE, i);
            } else {
                ref a.wlAdd(ST_SIMPLIFY, i);
            }
        }
        i += 1;
    }
    while true {
        if a.simplifyWL.len() > 0 {
            ref a.simplify();
        } else if a.worklistMoves.len() > 0 {
            ref a.coalesce();
        } else if a.freezeWL.len() > 0 {
            ref a.freeze();
        } else if a.spillWL.len() > 0 {
            ref a.selectSpill();
        } else {
            ref a.assignColors();
            return a.spilled;
        }
    }
    a.spilled
}

// spillSize is the size of r's spill slot and of the moves to and from
// it: 32 for a ymm vector (vmovdqu), 16 for another vector (movups), else
// 8 (4 on a 32-bit target).
fn spillSize(view mir.MFunc mf, int r) : int {
    if mf.r32 != 0 { return 4; }
    if r < mf.ymm.len() && mf.ymm[r] { return 32; }
    if r < mf.wide.len() && mf.wide[r] { 16 } else { 8 }
}

fn spillMov(int sz, view mir.Opnd a, view mir.Opnd b, int pos, ref mir.MFunc mf) : mir.Inst {
    var ins = mir.mk(mir.M_MOV, sz, a, b);
    ins.pos = pos;
    ins.id = ref mf.newInstId();
    ins
}

// canFoldSpill reports whether operand b of in may be an 8-byte stack slot.
fn canFoldSpill(view mir.Inst ins) : bool {
    let op = ins.op;
    if op == mir.M_ALU || op == mir.M_IMUL2 || op == mir.M_CMOV { return ins.a.kind == mir.O_REG; }
    if op == mir.M_MOV { return ins.a.kind == mir.O_REG && ins.sz <= 8; }
    if op == mir.M_MOVZX || op == mir.M_MOVSX || op == mir.M_CVTSI2S || op == mir.M_CVTTS2SI { return true; }
    if op == mir.M_SSEDEF {
        // scalar forms only: packed ones read 16 aligned bytes
        let s = ins.sse;
        return s == insts.SQRTSS || s == insts.SQRTSD || s == insts.CVTSS2SD || s == insts.CVTSD2SS;
    }
    if op == mir.M_SSE {
        let s = ins.sse;
        return s == insts.ADDSS || s == insts.ADDSD || s == insts.SUBSS || s == insts.SUBSD || s == insts.MULSS || s == insts.MULSD ||
            s == insts.DIVSS || s == insts.DIVSD || s == insts.MINSS || s == insts.MINSD || s == insts.MAXSS || s == insts.MAXSD ||
            s == insts.UCOMISS || s == insts.UCOMISD;
    }
    false
}

fn regIn(view mir.Opnd o, int r) : bool {
    (o.kind == mir.O_REG && o.reg == r) || (o.kind == mir.O_MEM && (o.base == r || o.index == r))
}

fn inList(view List<int> l, int r) : bool {
    for x in l {
        if x == r { return true; }
    }
    false
}

fn hasLoad(view List<mir.Inst> l, int t) : bool {
    for ins in l {
        if ins.a.kind == mir.O_REG && ins.a.reg == t { return true; }
    }
    false
}

fn hasStore(view List<mir.Inst> l, int t) : bool {
    for ins in l {
        if ins.b.kind == mir.O_REG && ins.b.reg == t { return true; }
    }
    false
}

// SpillRanges is what rewriteSpills keeps from one round to the next about
// the temporaries that hold a spilled register for more than one
// instruction.
struct SpillRanges {
    // the slot of the spilled register a temporary holds
    util.IntMap home;
    // 1: the temporary is used in blocks after the one that made it;
    // 2: in that one only
    util.IntMap lvl;
    // the block that made it
    util.IntMap born;
}

fn newSpillRanges() : SpillRanges { SpillRanges { home: util.IntMap.new(), lvl: util.IntMap.new(), born: util.IntMap.new() } }

// rewriteSpills inserts loads/stores for spilled vregs: a store after each
// definition, a load before a use. With ranges (the optimizing levels) a
// spilled register is loaded once for the uses of a stretch of code with
// no call and no join in it: the temporary of its first use or of its
// definition there stays its register to the end of the block and through
// the blocks that have that one as their only predecessor, until a call (a
// float live across a call is spilled for all of its life, x86-64 having
// no callee-saved xmm register, and was loaded before every use; every
// bounds check ends a block). A temporary used by more than one
// instruction may be spilled itself: its register's slot is then where it
// lives, its own loads and stores go, and its uses are rewritten in turn,
// with temporaries that stay within a block when it crossed blocks and
// with one for each use otherwise, as without ranges.
fn rewriteSpills(ref mir.MFunc mf, view List<int> spilled, ref SpillRanges sr, bool ranges) {
    var slotOf = util.IntMap.new();
    for s in spilled {
        let hm = sr.home.get(s);
        if hm >= 0 {
            ref slotOf.put(s, hm);
            continue;
        }
        let w = spillSize(mf, s);
        // a ymm slot is only 16-byte aligned: the frame is (vmovdqu)
        let sl = ref mf.newSlot(w, if w > 16 { 16 } else { w });
        ref mf.spillSlots.push(sl);
        ref slotOf.put(s, sl);
        if mf.trackSpills { ref mf.spill.put(s, sl); }
    }
    // a block after its only predecessor, whose temporaries it takes over
    let nb = mf.bl.len();
    var order = List<int>();
    var npred = util.ints(nb, 0);
    var pred = util.ints(nb, -1);
    if ranges {
        var seen = util.bools(nb, false);
        var stack = List<int>();
        if mf.blocks.len() > 0 { ref stack.push(mf.blocks[0]); }
        while stack.len() > 0 {
            let h = stack[stack.len() - 1];
            ref stack.truncate(stack.len() - 1);
            if seen[h] { continue; }
            seen[h] = true;
            ref order.push(h);
            for t in mf.bl[h].term.succs {
                npred[t] += 1;
                pred[t] = h;
                if !seen[t] { ref stack.push(t); }
            }
        }
        for h in mf.blocks {
            if !seen[h] {
                ref order.push(h);
                for t in mf.bl[h].term.succs {
                    npred[t] += 1;
                    pred[t] = h;
                }
            }
        }
    } else {
        for h in mf.blocks { ref order.push(h); }
    }
    var done = util.bools(nb, false);
    // by block: the spilled registers a temporary holds when it ends
    var endKeys = List<List<int>>();
    var endVals = List<List<int>>();
    if ranges {
        var i = 0;
        while i < nb {
            ref endKeys.push(List<int>());
            ref endVals.push(List<int>());
            i += 1;
        }
    }
    for h in order {
        var out = List<mir.Inst>();
        var ins0 = mem.take(mf.bl[h].insts);
        // cur: the temporary that holds a spilled register here (curKeys:
        // the registers it has had an entry for)
        var cur = util.IntMap.new();
        var curKeys = List<int>();
        if ranges && npred[h] == 1 && pred[h] != h && done[pred[h]] && h != mf.blocks[0] {
            let p = pred[h];
            var i = 0;
            while i < endKeys[p].len() {
                ref cur.put(endKeys[p][i], endVals[p][i]);
                ref curKeys.push(endKeys[p][i]);
                i += 1;
            }
        }
        // again[i]: the spilled register instruction i copies, or could
        // read from its slot, is read again before the block's next call
        // or its end: worth a temporary
        var again = util.bools(ins0.len(), false);
        if ranges { readAgain(mf, ins0, mf.bl[h].term, slotOf, ref again); }
        var ii = 0;
        while ii < ins0.len() {
            var ins = mem.take(ins0[ii]);
            let more = again[ii];
            ii += 1;
            if ownSlotMove(mf, ins, slotOf, sr.home) { continue; }
            // direct memory forms for copies, but through a temporary when
            // the register is read again
            if ins.op == mir.M_COPY {
                let sd = slotOf.get(ins.a.reg) >= 0;
                let ss = slotOf.get(ins.b.reg) >= 0;
                if sd && !ss {
                    let r = ins.a.reg;
                    if more && ranges && (sr.home.get(r) < 0 || sr.lvl.get(r) == 1) {
                        let t = ref mf.newLike(r);
                        mf.noSpill[t] = true;
                        ref sr.born.put(t, h);
                        ref cur.put(r, t);
                        ref curKeys.push(r);
                        let st = spillMov(spillSize(mf, r), mir.slotOp(slotOf.get(r), 0), mir.regOp(t), ins.pos, ref mf);
                        ins.a.reg = t;
                        ref out.push(mem.take(ins));
                        ref out.push(st);
                        continue;
                    }
                    ref out.push(spillMovKeep(ins, mir.slotOp(slotOf.get(r), 0), ins.b, spillSize(mf, r), ref mf));
                    // the temporary that held the register is out of date
                    if curKeys.len() > 0 { ref cur.put(r, -1); }
                    continue;
                }
                if ss && !sd {
                    let r = ins.b.reg;
                    var t = if curKeys.len() > 0 { cur.get(r) } else { -1 };
                    if t >= 0 {
                        keepTemp(ref mf, ref sr, t, slotOf.get(r), h);
                    } else if more && ranges && (sr.home.get(r) < 0 || sr.lvl.get(r) == 1) {
                        t = ref mf.newLike(r);
                        mf.noSpill[t] = true;
                        ref sr.born.put(t, h);
                        ref cur.put(r, t);
                        ref curKeys.push(r);
                        ref out.push(spillMov(spillSize(mf, r), mir.regOp(t), mir.slotOp(slotOf.get(r), 0), ins.pos, ref mf));
                    }
                    if t >= 0 {
                        ins.b.reg = t;
                        ref out.push(mem.take(ins));
                    } else {
                        ref out.push(spillMovKeep(ins, ins.a, mir.slotOp(slotOf.get(r), 0), spillSize(mf, r), ref mf));
                    }
                    continue;
                }
            }
            // use a spilled source directly as a memory operand where possible
            // (not of the shifts by an imm8, VEX has only their register
            // form, nor of the extracts, whose c is ModRM.reg), unless a
            // temporary holds it or is worth making
            if ins.op == mir.M_VEX && ins.sse & (insts.VEX_EXT | insts.VEX_STORE) == 0 && ins.c.kind == mir.O_REG {
                let slot = slotOf.get(ins.c.reg);
                if slot >= 0 && !regIn(ins.a, ins.c.reg) && !regIn(ins.b, ins.c.reg) && (curKeys.len() == 0 || cur.get(ins.c.reg) < 0) &&
                    !(more && ranges && (sr.home.get(ins.c.reg) < 0 || sr.lvl.get(ins.c.reg) == 1)) {
                    ins.c = mir.slotOp(slot, 0);
                }
            }
            if ins.b.kind == mir.O_REG {
                let slot = slotOf.get(ins.b.reg);
                if slot >= 0 && canFoldSpill(ins) && !regIn(ins.a, ins.b.reg) && !inList(ins.uses, ins.b.reg) &&
                    (curKeys.len() == 0 || cur.get(ins.b.reg) < 0) && !(more && ranges && (sr.home.get(ins.b.reg) < 0 || sr.lvl.get(ins.b.reg) == 1)) {
                    ins.b = mir.slotOp(slot, 0);
                }
            }
            var pre = List<mir.Inst>();
            var post = List<mir.Inst>();
            var temps = util.IntMap.new();
            let refs = mir.regRefs(ins);
            var k = 0;
            while k < refs.len() {
                let sl = refs[k];
                let role = refs[k + 1];
                k += 2;
                let r = mir.getReg(ins, sl);
                let slot = slotOf.get(r);
                if slot < 0 { continue; }
                var t = temps.get(r);
                if t < 0 {
                    // the temporary that holds the register, when the
                    // instruction reads it (in any operand); a new one
                    // otherwise. A spilled temporary's own stay in their block
                    // (lvl 1) or are one for each instruction (lvl 2).
                    let ranged = ranges && (sr.home.get(r) < 0 || sr.lvl.get(r) == 1);
                    let reads = readsReg(ins, refs, r);
                    t = if ranged && reads && curKeys.len() > 0 { cur.get(r) } else { -1 };
                    if t >= 0 {
                        keepTemp(ref mf, ref sr, t, slot, h);
                    } else {
                        t = ref mf.newLike(r);
                        mf.noSpill[t] = true;
                        if reads { ref pre.push(spillMov(spillSize(mf, r), mir.regOp(t), mir.slotOp(slot, 0), ins.pos, ref mf)); }
                        if ranged {
                            ref sr.born.put(t, h);
                            ref cur.put(r, t);
                            ref curKeys.push(r);
                        }
                    }
                    ref temps.put(r, t);
                }
                mir.setReg(ref ins, sl, t);
                if role & mir.ROLE_DEF != 0 && !hasStore(post, t) { ref post.push(spillMov(spillSize(mf, r), mir.slotOp(slot, 0), mir.regOp(t), ins.pos, ref mf)); }
            }
            // no temporary lives across a call
            if ins.op == mir.M_CALL && curKeys.len() > 0 {
                cur = util.IntMap.new();
                ref curKeys.clear();
            }
            for x in pre { ref out.push(x); }
            ref out.push(mem.take(ins));
            for x in post { ref out.push(x); }
        }
        var pre = List<mir.Inst>();
        var temps = util.IntMap.new();
        var term = mem.take(mf.bl[h].term);
        let refs = mir.termRefs(term);
        var k = 0;
        while k < refs.len() {
            let sl = refs[k];
            let role = refs[k + 1];
            k += 2;
            let r = mir.getTermReg(term, sl);
            let slot = slotOf.get(r);
            if slot < 0 { continue; }
            if role & mir.ROLE_DEF != 0 { panic("backend: spilled terminator def {mir.vregString(r)}"); }
            var t = temps.get(r);
            if t < 0 {
                t = if curKeys.len() > 0 { cur.get(r) } else { -1 };
                if t >= 0 {
                    keepTemp(ref mf, ref sr, t, slot, h);
                } else {
                    t = ref mf.newLike(r);
                    mf.noSpill[t] = true;
                    ref pre.push(spillMov(spillSize(mf, r), mir.regOp(t), mir.slotOp(slot, 0), 0, ref mf));
                }
                ref temps.put(r, t);
            }
            mir.setTermReg(ref term, sl, t);
        }
        mf.bl[h].term = mem.take(term);
        for x in pre { ref out.push(x); }
        mf.bl[h].insts = mem.take(out);
        done[h] = true;
        // what the blocks after this one alone start with: the temporaries
        // of the registers spilled for the first time
        for r in curKeys {
            let t = cur.get(r);
            if t >= 0 && sr.home.get(r) < 0 {
                ref endKeys[h].push(r);
                ref endVals[h].push(t);
                ref cur.put(r, -1);
            }
        }
    }
}

// readAgain sets again[i] when the spilled register that instruction i of
// a block copies from or to, or reads in an operand that may be its slot
// instead (b, or a VEX instruction's c), is read after i and before the
// block's next call, next write of all of it, or end.
fn readAgain(view mir.MFunc mf, view List<mir.Inst> insts, view mir.Term term, view util.IntMap slotOf, ref List<bool> again) {
    var later = util.IntMap.new();
    var any = false;
    let tr = mir.termRefs(term);
    var k = 0;
    while k < tr.len() {
        let r = mir.getTermReg(term, tr[k]);
        if tr[k + 1] & mir.ROLE_USE != 0 && slotOf.get(r) >= 0 {
            ref later.put(r, 1);
            any = true;
        }
        k += 2;
    }
    var i = insts.len() - 1;
    while i >= 0 {
        let ins = insts[i];
        if ins.op == mir.M_CALL && any {
            later = util.IntMap.new();
            any = false;
        }
        if any {
            var q = -1;
            if ins.op == mir.M_COPY && slotOf.get(ins.a.reg) >= 0 && slotOf.get(ins.b.reg) < 0 {
                q = ins.a.reg;
            } else if ins.b.kind == mir.O_REG && slotOf.get(ins.b.reg) >= 0 {
                q = ins.b.reg;
            } else if ins.op == mir.M_VEX && ins.c.kind == mir.O_REG && slotOf.get(ins.c.reg) >= 0 {
                q = ins.c.reg;
            }
            again[i] = q >= 0 && later.get(q) >= 0;
        }
        let refs = mir.regRefs(ins);
        k = 0;
        while k < refs.len() {
            let r = mir.getReg(ins, refs[k]);
            if slotOf.get(r) >= 0 && !readsReg(ins, refs, r) { ref later.put(r, -1); }
            k += 2;
        }
        k = 0;
        while k < refs.len() {
            let r = mir.getReg(ins, refs[k]);
            if refs[k + 1] & mir.ROLE_USE != 0 && slotOf.get(r) >= 0 {
                ref later.put(r, 1);
                any = true;
            }
            k += 2;
        }
        i -= 1;
    }
}

// keepTemp notes that temporary t, of the spilled register in slot, is
// used again, in block h: it may be spilled now, back into slot.
fn keepTemp(ref mir.MFunc mf, ref SpillRanges sr, int t, int slot, int h) {
    mf.noSpill[t] = false;
    ref sr.home.put(t, slot);
    if sr.born.get(t) != h {
        ref sr.lvl.put(t, 1);
    } else if sr.lvl.get(t) < 0 {
        ref sr.lvl.put(t, 2);
    }
}

// readsReg reports whether ins reads register r in any of its operands
// (refs: its register references).
fn readsReg(view mir.Inst ins, view List<int> refs, int r) : bool {
    var k = 0;
    while k < refs.len() {
        if refs[k + 1] & mir.ROLE_USE != 0 && mir.getReg(ins, refs[k]) == r { return true; }
        k += 2;
    }
    false
}

// ownSlotMove reports whether ins loads or stores a spilled temporary
// from or to the slot that is now its home: nothing to do.
fn ownSlotMove(view mir.MFunc mf, view mir.Inst ins, view util.IntMap slotOf, view util.IntMap home) : bool {
    if ins.op != mir.M_MOV { return false; }
    var r = -1;
    var slot = -1;
    if ins.a.kind == mir.O_REG && wholeSlot(mf, ins.b, ins.sz) {
        r = ins.a.reg;
        slot = ins.b.slot;
    } else if ins.b.kind == mir.O_REG && wholeSlot(mf, ins.a, ins.sz) {
        r = ins.b.reg;
        slot = ins.a.slot;
    }
    r >= 0 && home.get(r) == slot && slotOf.get(r) == slot
}

// wholeSlot reports whether o is all sz bytes of a frame slot.
fn wholeSlot(view mir.MFunc mf, view mir.Opnd o, int sz) : bool {
    o.kind == mir.O_MEM && o.frame == mir.F_SLOT && o.slot >= 0 && o.slot < mf.slotSize.len() && o.disp == 0 && o.base == mir.NOREG &&
        o.index == mir.NOREG && sz == mf.slotSize[o.slot]
}

// isRegMove reports whether ins copies one register to another.
fn isRegMove(view mir.Inst ins) : bool {
    ins.op == mir.M_COPY && ins.a.kind == mir.O_REG && ins.b.kind == mir.O_REG && ins.a.reg != ins.b.reg
}

// spillMovKeep is the (new) mov a spilled copy becomes, with the copy's
// position.
fn spillMovKeep(view mir.Inst ins, view mir.Opnd a, view mir.Opnd b, int sz, ref mir.MFunc mf) : mir.Inst {
    var m = mir.mk(mir.M_MOV, sz, a, b);
    m.pos = ins.pos;
    m.id = ref mf.newInstId();
    m
}

// allocate runs register allocation to completion and rewrites all
// registers to physical ones. It returns the set of used physical
// registers (by number) and the final colors in colorsOut.
fn allocate(ref mir.MFunc mf, bool framePointer, ref List<int> colorsOut) : List<bool> {
    computeLoopDepth(ref mf);
    var a = newIrc();
    var fallback0 = x86.R11;
    var fallback1 = x86.X15;
    if mf.arm64 {
        a.colors = arm64_mir.a64Colors();
        a.wideClobbers = arm64_mir.a64CalleeSavedFPR();
        fallback0 = arm64_mir.A64_FALLBACK_GPR;
        fallback1 = arm64_mir.A64_FALLBACK_FPR;
    } else if mf.r32 != 0 {
        a.colors = me.colors(mf.r32);
        fallback0 = me.scratchReg(mf.r32);
        fallback1 = me.XT_F0 + 15;
    } else {
        var c0 = List<int>();
        for r in [x86.RAX, x86.RCX, x86.RDX, x86.RSI, x86.RDI, x86.R8, x86.R9, x86.R10, x86.R11, x86.RBX, x86.R12, x86.R13, x86.R14, x86.R15] { ref c0.push(r); }
        if !framePointer { ref c0.push(x86.RBP); }
        var c1 = List<int>();
        var i = 0;
        while i < 16 {
            ref c1.push(x86.X0 + i);
            i += 1;
        }
        ref a.colors.push(c0);
        ref a.colors.push(c1);
    }
    var used = util.bools(mir.FIRST_VIRT, false);
    var round = 0;
    var sr = newSpillRanges();
    while true {
        if round > 60 { panic("backend: register allocation did not converge in {mf.name}"); }
        let li = liveness(ref mf);
        let spilled = run(ref a, ref mf, li);
        mf.raRounds += 1;
        if spilled.len() == 0 { break; }
        rewriteSpills(ref mf, spilled, ref sr, mf.shareSpills);
        round += 1;
    }
    // Rewrite to physical registers.
    let hs = mf.blocks;
    for h in hs {
        var out = List<mir.Inst>();
        var ins0 = mem.take(mf.bl[h].insts);
        var ii = 0;
        while ii < ins0.len() {
            var ins = mem.take(ins0[ii]);
            ii += 1;
            let refs = mir.regRefs(ins);
            var k = 0;
            while k < refs.len() {
                let sl = refs[k];
                k += 2;
                let r = mir.getReg(ins, sl);
                if mf.fixedReg(r) || r < 0 { continue; }
                var c = a.color[r];
                if c < 0 {
                    // never live (e.g. dead definition without interference info)
                    c = if mf.classOf(r) == mir.CLS_XMM { fallback1 } else { fallback0 };
                }
                mir.setReg(ref ins, sl, c);
                used[c] = true;
            }
            if ins.op == mir.M_COPY && ins.a.reg == ins.b.reg { continue; }
            // cpuid writes rbx, which the function must then save
            if ins.op == mir.M_CPUID { used[x86.RBX] = true; }
            ref out.push(mem.take(ins));
        }
        mf.bl[h].insts = mem.take(out);
        var term = mem.take(mf.bl[h].term);
        let refs = mir.termRefs(term);
        var k = 0;
        while k < refs.len() {
            let sl = refs[k];
            k += 2;
            let r = mir.getTermReg(term, sl);
            if mf.fixedReg(r) || r < 0 { continue; }
            var c = a.color[r];
            if c < 0 { c = if mf.classOf(r) == mir.CLS_XMM { fallback1 } else { fallback0 }; }
            mir.setTermReg(ref term, sl, c);
            used[c] = true;
        }
        mf.bl[h].term = mem.take(term);
    }
    if mf.shareSpills && !mf.trackSpills && mf.spillSlots.len() > 0 {
        forwardSpills(ref mf);
        var lv = spillLiveness(mf);
        dropDeadSpillStores(ref mf, lv);
        if mf.spillSlots.len() > 1 { shareSpillSlots(ref mf, lv); }
    }
    colorsOut = mem.take(a.color);
    used
}

// forwardSpills removes reloads of spilled values a register still holds.
// rewriteSpills stores a spilled register after every definition and loads
// it into a new temporary before every use, so once registers are assigned
// a load often follows a store or a load of the same slot whose register
// has not changed since (a float live across a call is spilled for all of
// its life: x86-64 has no callee-saved xmm registers). A register holds a
// slot when it has all of the slot's value: after a mov between the two
// (all of the slot), or a copy of a register that holds it, until the slot
// or the register is written; a call ends every holding (it changes the
// caller-saved registers, and a setjmp returning again brings back the
// callee-saved ones as they were). A block starts with what every
// predecessor ends with, found by iterating over block summaries. A load
// of a slot into a register that holds it is dropped; into another
// register of the same class it becomes a copy of one that does. The bits
// of a register beyond the slot's size (the upper lanes of an xmm register
// that holds a scalar) may differ from what the load would have left:
// nothing reads them. No holding names the emitter's own scratch
// registers, which it changes without saying (arm64's IP0 and IP1; a
// definition nothing reads may be given one).
fn forwardSpills(ref mir.MFunc mf) {
    var isSpill = util.bools(mf.slotSize.len(), false);
    for x in mf.spillSlots { isSpill[x] = true; }
    let nb = mf.bl.len();
    let nr = mir.FIRST_VIRT;
    let words = (mf.slotSize.len() + 63) / 64;
    var held = util.ints(nr, HELD_NONE);
    var scratch = util.ints(words, 0);
    let hs = mf.blocks;
    if nb > FORWARD_MAX_BLOCKS {
        // too many blocks for the tables below: each block on its own
        for h in hs {
            var r = 0;
            while r < nr {
                held[r] = HELD_NONE;
                r += 1;
            }
            forwardBlock(ref mf, h, isSpill, ref held, ref scratch, 0, true);
        }
        return;
    }
    // summaries: sum[h * nr + r] is what r holds after block h (HELD_IN:
    // what it held before, unless the block wrote that slot), wrote the
    // slots the block writes
    var sum = util.ints(nb * nr, HELD_NONE);
    var wrote = util.ints(nb * words, 0);
    var preds = List<List<int>>();
    var i = 0;
    while i < nb {
        ref preds.push(List<int>());
        i += 1;
    }
    for h in hs {
        var r = 0;
        while r < nr {
            held[r] = HELD_IN;
            r += 1;
        }
        forwardBlock(ref mf, h, isSpill, ref held, ref wrote, h * words, false);
        r = 0;
        while r < nr {
            sum[h * nr + r] = held[r];
            r += 1;
        }
        for t in mf.bl[h].term.succs { ref preds[t].push(h); }
    }
    // out[h * nr + r]: what r holds after block h, once seen[h]; the
    // holdings only shrink from one round to the next
    var out = util.ints(nb * nr, HELD_NONE);
    var inn = util.ints(nb * nr, HELD_NONE);
    var seen = util.bools(nb, false);
    var changed = true;
    while changed {
        changed = false;
        var bi = 0;
        while bi < hs.len() {
            let h = hs[bi];
            bi += 1;
            let o = h * nr;
            var any = false;
            if bi > 1 {
                for p in preds[h] {
                    if !seen[p] { continue; }
                    var r = 0;
                    while r < nr {
                        if !any { held[r] = out[p * nr + r]; } else if held[r] != out[p * nr + r] { held[r] = HELD_NONE; }
                        r += 1;
                    }
                    any = true;
                }
                // reached from no block seen yet: later, or never
                if !any { continue; }
            } else {
                var r = 0;
                while r < nr {
                    held[r] = HELD_NONE;
                    r += 1;
                }
            }
            var r = 0;
            while r < nr {
                inn[o + r] = held[r];
                var v = sum[o + r];
                if v == HELD_IN {
                    v = held[r];
                    if v >= 0 && wrote[h * words + v / 64] & (1 << (v % 64)) != 0 { v = HELD_NONE; }
                }
                if !seen[h] || out[o + r] != v {
                    out[o + r] = v;
                    changed = true;
                }
                r += 1;
            }
            seen[h] = true;
        }
    }
    for h in hs {
        var r = 0;
        while r < nr {
            held[r] = if seen[h] { inn[h * nr + r] } else { HELD_NONE };
            r += 1;
        }
        forwardBlock(ref mf, h, isSpill, ref held, ref scratch, 0, true);
    }
}

// most blocks of a function whose holdings are followed from block to
// block (three tables of a word for each block and register)
const FORWARD_MAX_BLOCKS = 16384;

// held[r] is the spill slot register r holds, or one of:
const HELD_NONE = -1;
// what it held when the block began (in a block's summary)
const HELD_IN = -2;

// forwardBlock walks block h from held, leaving in it what each register
// holds when the block ends and setting in wrote (from word wo) the slots
// the block writes. With rewrite, it drops or replaces the loads held
// makes redundant.
fn forwardBlock(ref mir.MFunc mf, int h, view List<bool> isSpill, ref List<int> held, ref List<int> wrote, int wo, bool rewrite) {
    let nr = held.len();
    var out = List<mir.Inst>();
    var ins0 = mem.take(mf.bl[h].insts);
    var ii = 0;
    while ii < ins0.len() {
        var ins = mem.take(ins0[ii]);
        if ins.op == mir.M_CALL {
            var r = 0;
            while r < nr {
                held[r] = HELD_NONE;
                r += 1;
            }
        } else if ins.op == mir.M_MOV && ins.a.kind == mir.O_REG && wholeSpillSlot(mf, ins.b, ins.sz, isSpill) {
            let slot = ins.b.slot;
            let r = ins.a.reg;
            if held[r] == slot {
                if rewrite {
                    ii += 1;
                    continue;
                }
            } else {
                var holder = -1;
                var k = 0;
                while k < nr {
                    if held[k] == slot && mf.cls[k] == mf.cls[r] {
                        holder = k;
                        break;
                    }
                    k += 1;
                }
                held[r] = if emitterScratch(mf, r) { HELD_NONE } else { slot };
                if holder >= 0 && rewrite {
                    var c = mir.mk(mir.M_COPY, if mf.arm64 && ins.sz == 16 { 16 } else { 8 }, ins.a, mir.regOp(holder));
                    c.pos = ins.pos;
                    c.id = ins.id;
                    ins = c;
                }
            }
        } else {
            // a copy's destination holds what its source does, when the
            // copy is as wide as the slot
            var copied = HELD_NONE;
            if ins.op == mir.M_COPY && ins.a.kind == mir.O_REG && ins.b.kind == mir.O_REG && ins.b.reg >= 0 && ins.b.reg < nr {
                let v = held[ins.b.reg];
                if v >= 0 && mf.slotSize[v] <= copyBytes(mf, ins) { copied = v; }
            }
            // a register the instruction writes no longer holds a slot
            let refs = mir.regRefs(ins);
            var k = 0;
            while k < refs.len() {
                if refs[k + 1] & mir.ROLE_DEF != 0 {
                    let r = mir.getReg(ins, refs[k]);
                    if r >= 0 && r < nr { held[r] = HELD_NONE; }
                }
                k += 2;
            }
            if copied >= 0 && !emitterScratch(mf, ins.a.reg) && ins.a.reg >= 0 && ins.a.reg < nr { held[ins.a.reg] = copied; }
            // nor does any register hold a slot written since, but the one
            // stored
            if ins.a.kind == mir.O_MEM && ins.a.frame == mir.F_SLOT && ins.a.slot >= 0 && ins.a.slot < isSpill.len() && isSpill[ins.a.slot] {
                let slot = ins.a.slot;
                wrote[wo + slot / 64] = wrote[wo + slot / 64] | (1 << (slot % 64));
                var r = 0;
                while r < nr {
                    if held[r] == slot { held[r] = HELD_NONE; }
                    r += 1;
                }
                if ins.op == mir.M_MOV && ins.b.kind == mir.O_REG && wholeSpillSlot(mf, ins.a, ins.sz, isSpill) && ins.b.reg >= 0 && ins.b.reg < nr &&
                    !emitterScratch(mf, ins.b.reg) {
                    held[ins.b.reg] = slot;
                }
            }
        }
        ref out.push(mem.take(ins));
        ii += 1;
    }
    mf.bl[h].insts = mem.take(out);
    // a switch writes its two temporaries
    let term = mf.bl[h].term;
    let refs = mir.termRefs(term);
    var k = 0;
    while k < refs.len() {
        if refs[k + 1] & mir.ROLE_DEF != 0 {
            let r = mir.getTermReg(term, refs[k]);
            if r >= 0 && r < nr { held[r] = HELD_NONE; }
        }
        k += 2;
    }
}

// wholeSpillSlot reports whether o is all sz bytes of a spill slot.
fn wholeSpillSlot(view mir.MFunc mf, view mir.Opnd o, int sz, view List<bool> isSpill) : bool {
    o.kind == mir.O_MEM && o.frame == mir.F_SLOT && o.slot >= 0 && o.slot < isSpill.len() && isSpill[o.slot] && o.disp == 0 &&
        o.base == mir.NOREG && o.index == mir.NOREG && sz == mf.slotSize[o.slot]
}

// copyBytes is how much of its source a register copy moves.
fn copyBytes(view mir.MFunc mf, view mir.Inst ins) : int {
    if mf.r32 != 0 { return 4; }
    if mf.cls[ins.a.reg] != mir.CLS_XMM { return 8; }
    if mf.arm64 { return if ins.sz == 16 { 16 } else { 8 }; }
    if mf.avx { 32 } else { 16 }
}

fn emitterScratch(view mir.MFunc mf, int r) : bool {
    if mf.r32 != 0 { return r == me.scratchReg(mf.r32); }
    mf.arm64 && (r == 16 || r == 17)
}

// most spill slots tracked in one function (shareSpillSlots' interference
// matrix is MAX_SPILL_SLOTS^2 bits); the rest keep their own
const MAX_SPILL_SLOTS = 2048;

// SpillLive is the liveness of a function's spill slots. A spill slot is
// only reached by the operands rewriteSpills made: a mov into it (all of
// it: the register's spill size) and reads of it. Liveness is that of a
// register: a full store kills, a read makes live.
struct SpillLive {
    // tr[slot]: the slot's index among the tracked spill slots, or -1
    List<int> tr;
    // the tracked slots
    List<int> sl;
    // the words of one set of tracked slots
    int words;
    // by block handle, words each: the slots live after the block
    List<int> liveOut;
}

fn spillLiveness(view mir.MFunc mf) : SpillLive {
    var tr = util.ints(mf.slotSize.len(), -1);
    var sl = List<int>();
    for x in mf.spillSlots {
        if sl.len() < MAX_SPILL_SLOTS && tr[x] < 0 {
            tr[x] = sl.len();
            ref sl.push(x);
        }
    }
    let nt = sl.len();
    let words = (nt + 63) / 64;
    let nb = mf.bl.len();
    // block summaries: ue (read before killed), kill
    var ue = util.ints(nb * words, 0);
    var kill = util.ints(nb * words, 0);
    var acc = SpillAcc { use: List<int>(), def: List<int>(), kill: List<int>() };
    for h in mf.blocks {
        let o = h * words;
        for ins in mf.bl[h].insts {
            spillAccesses(mf, ins, tr, ref acc);
            for t in acc.use {
                if kill[o + t / 64] & (1 << (t % 64)) == 0 { ue[o + t / 64] = ue[o + t / 64] | (1 << (t % 64)); }
            }
            for t in acc.kill { kill[o + t / 64] = kill[o + t / 64] | (1 << (t % 64)); }
        }
    }
    var liveIn = util.ints(nb * words, 0);
    var liveOut = util.ints(nb * words, 0);
    var changed = true;
    while changed {
        changed = false;
        var bi = mf.blocks.len() - 1;
        while bi >= 0 {
            let h = mf.blocks[bi];
            bi -= 1;
            let o = h * words;
            var k = 0;
            while k < words {
                var x = 0;
                for s in mf.bl[h].term.succs { x = x | liveIn[s * words + k]; }
                liveOut[o + k] = x;
                let inn = ue[o + k] | (x & ~kill[o + k]);
                if inn != liveIn[o + k] {
                    liveIn[o + k] = inn;
                    changed = true;
                }
                k += 1;
            }
        }
    }
    SpillLive { tr: tr, sl: sl, words: words, liveOut: liveOut }
}

// dropDeadSpillStores removes the stores of registers into spill slots
// that nothing reads before the slot is stored again: what forwardSpills
// leaves of a value whose every use in reach found it in a register.
// Dropping one changes no slot's liveness (its source is a register, and
// the slot was dead after it and so before it), so lv stays right.
fn dropDeadSpillStores(ref mir.MFunc mf, view SpillLive lv) {
    let words = lv.words;
    if lv.sl.len() == 0 { return; }
    var acc = SpillAcc { use: List<int>(), def: List<int>(), kill: List<int>() };
    var live = util.ints(words, 0);
    let hs = mf.blocks;
    for h in hs {
        let o = h * words;
        var k = 0;
        while k < words {
            live[k] = lv.liveOut[o + k];
            k += 1;
        }
        var dead = List<int>();
        var ii = mf.bl[h].insts.len() - 1;
        while ii >= 0 {
            spillAccesses(mf, mf.bl[h].insts[ii], lv.tr, ref acc);
            if mf.bl[h].insts[ii].op == mir.M_MOV && mf.bl[h].insts[ii].b.kind == mir.O_REG && acc.kill.len() == 1 && acc.use.len() == 0 &&
                live[acc.kill[0] / 64] & (1 << (acc.kill[0] % 64)) == 0 {
                ref dead.push(ii);
                ii -= 1;
                continue;
            }
            ii -= 1;
            for t in acc.kill { live[t / 64] = live[t / 64] & ~(1 << (t % 64)); }
            for t in acc.use { live[t / 64] = live[t / 64] | (1 << (t % 64)); }
        }
        if dead.len() == 0 { continue; }
        // dead lists indices from the last down
        var out = List<mir.Inst>();
        var ins0 = mem.take(mf.bl[h].insts);
        var d = dead.len() - 1;
        ii = 0;
        while ii < ins0.len() {
            if d >= 0 && dead[d] == ii {
                d -= 1;
            } else {
                ref out.push(mem.take(ins0[ii]));
            }
            ii += 1;
        }
        mf.bl[h].insts = mem.take(out);
    }
}

// shareSpillSlots gives spill slots whose registers are never live
// together one frame slot (as LLVM's StackSlotColoring does): rewriteSpills
// makes a slot for each spilled register, and a function with many short
// spilled ranges held them all. A store interferes with every slot live
// after it (and with the slots its instruction reads). Non-
// interfering slots are coloured greedily, largest first; a group keeps
// its first slot, as large and aligned as its largest member, and the
// others become empty.
fn shareSpillSlots(ref mir.MFunc mf, view SpillLive lv) {
    let tr = lv.tr;
    let sl = lv.sl;
    let nt = sl.len();
    if nt < 2 { return; }
    let words = lv.words;
    let liveOut = lv.liveOut;
    var acc = SpillAcc { use: List<int>(), def: List<int>(), kill: List<int>() };
    // interference, walking each block backwards
    var adj = util.ints(nt * words, 0);
    var live = util.ints(words, 0);
    for h in mf.blocks {
        let o = h * words;
        var k = 0;
        while k < words {
            live[k] = liveOut[o + k];
            k += 1;
        }
        var ii = mf.bl[h].insts.len() - 1;
        while ii >= 0 {
            spillAccesses(mf, mf.bl[h].insts[ii], tr, ref acc);
            ii -= 1;
            for d in acc.def {
                let ro = d * words;
                k = 0;
                while k < words {
                    adj[ro + k] = adj[ro + k] | live[k];
                    k += 1;
                }
                for u in acc.use { adj[ro + u / 64] = adj[ro + u / 64] | (1 << (u % 64)); }
                for d2 in acc.def { adj[ro + d2 / 64] = adj[ro + d2 / 64] | (1 << (d2 % 64)); }
            }
            for t in acc.kill { live[t / 64] = live[t / 64] & ~(1 << (t % 64)); }
            for t in acc.use { live[t / 64] = live[t / 64] | (1 << (t % 64)); }
        }
    }
    // symmetric
    var i = 0;
    while i < nt {
        var j = 0;
        while j < nt {
            if adj[i * words + j / 64] & (1 << (j % 64)) != 0 { adj[j * words + i / 64] = adj[j * words + i / 64] | (1 << (i % 64)); }
            j += 1;
        }
        i += 1;
    }
    // copies: a slot loaded into a register and stored from it into
    // another slot unchanged (what rewriteSpills leaves of a copy between
    // spilled registers, a phi's above all). Joined classes of slots that
    // never interfere share one slot, so such a copy stores a slot back
    // into itself, and dropSelfCopies removes it.
    var cls = util.ints(nt, 0);
    var memb = util.ints(nt * words, 0);
    i = 0;
    while i < nt {
        cls[i] = i;
        memb[i * words + i / 64] = 1 << (i % 64);
        i += 1;
    }
    var ld = util.ints(mir.FIRST_VIRT, -1);
    for h in mf.blocks {
        var r = 0;
        while r < ld.len() {
            ld[r] = -1;
            r += 1;
        }
        for ins in mf.bl[h].insts {
            if ins.op == mir.M_CALL {
                r = 0;
                while r < ld.len() {
                    ld[r] = -1;
                    r += 1;
                }
                continue;
            }
            if ins.op == mir.M_MOV && ins.b.kind == mir.O_REG && ins.b.reg >= 0 && ins.b.reg < ld.len() && ld[ins.b.reg] >= 0 {
                let d = wholeTracked(mf, ins.a, ins.sz, tr);
                let s0 = ld[ins.b.reg];
                if d >= 0 && d != s0 {
                    let ra = spillClass(ref cls, s0);
                    let rb = spillClass(ref cls, d);
                    if ra != rb && mf.slotSize[sl[ra]] == mf.slotSize[sl[rb]] && mf.slotAlign[sl[ra]] == mf.slotAlign[sl[rb]] {
                        var free = true;
                        var k = 0;
                        while k < words && free {
                            if adj[ra * words + k] & memb[rb * words + k] != 0 { free = false; }
                            k += 1;
                        }
                        if free {
                            k = 0;
                            while k < words {
                                adj[ra * words + k] = adj[ra * words + k] | adj[rb * words + k];
                                memb[ra * words + k] = memb[ra * words + k] | memb[rb * words + k];
                                k += 1;
                            }
                            cls[rb] = ra;
                        }
                    }
                }
            }
            let refs = mir.regRefs(ins);
            var k = 0;
            while k < refs.len() {
                if refs[k + 1] & mir.ROLE_DEF != 0 {
                    let x = mir.getReg(ins, refs[k]);
                    if x >= 0 && x < ld.len() { ld[x] = -1; }
                }
                k += 2;
            }
            if ins.op == mir.M_MOV && ins.a.kind == mir.O_REG && ins.a.reg >= 0 && ins.a.reg < ld.len() {
                ld[ins.a.reg] = wholeTracked(mf, ins.b, ins.sz, tr);
            }
        }
    }
    // greedy colouring of the classes, largest first
    var order = List<int>();
    i = 0;
    while i < nt {
        if spillClass(ref cls, i) == i { ref order.push(i); }
        i += 1;
    }
    ref order.sortByInPlace((x, y) => {
        let sx = mf.slotSize[sl[x]];
        let sy = mf.slotSize[sl[y]];
        sx > sy || (sx == sy && x < y)
    });
    var gBits = List<int>();
    var gRep = List<int>();
    var grp = util.ints(nt, -1);
    for t in order {
        let ro = t * words;
        var found = -1;
        var g = 0;
        while g < gRep.len() && found < 0 {
            var free = true;
            var k = 0;
            while k < words && free {
                if adj[ro + k] & gBits[g * words + k] != 0 { free = false; }
                k += 1;
            }
            if free { found = g; }
            g += 1;
        }
        if found < 0 {
            found = gRep.len();
            ref gRep.push(sl[t]);
            var k = 0;
            while k < words {
                ref gBits.push(0);
                k += 1;
            }
        }
        grp[t] = found;
        var k = 0;
        while k < words {
            gBits[found * words + k] = gBits[found * words + k] | memb[ro + k];
            k += 1;
        }
    }
    if gRep.len() == nt { return; }
    var to = util.ints(mf.slotSize.len(), -1);
    i = 0;
    while i < nt {
        let x = sl[i];
        let rep = gRep[grp[spillClass(ref cls, i)]];
        if x != rep {
            if mf.slotSize[x] > mf.slotSize[rep] { mf.slotSize[rep] = mf.slotSize[x]; }
            if mf.slotAlign[x] > mf.slotAlign[rep] { mf.slotAlign[rep] = mf.slotAlign[x]; }
            mf.slotSize[x] = 0;
            mf.slotAlign[x] = 1;
            to[x] = rep;
        }
        i += 1;
    }
    for h in mf.blocks {
        var ii = 0;
        while ii < mf.bl[h].insts.len() {
            moveSlot(ref mf.bl[h].insts[ii].a, to);
            moveSlot(ref mf.bl[h].insts[ii].b, to);
            moveSlot(ref mf.bl[h].insts[ii].c, to);
            moveSlot(ref mf.bl[h].insts[ii].d, to);
            ii += 1;
        }
        dropSelfCopies(ref mf, h);
    }
}

// spillClass is the class of tracked slot t (its representative).
fn spillClass(ref List<int> cls, int t) : int {
    var x = t;
    while cls[x] != x { x = cls[x]; }
    var y = t;
    while cls[y] != x {
        let n = cls[y];
        cls[y] = x;
        y = n;
    }
    x
}

// wholeTracked is the tracked index of the spill slot o is all sz bytes
// of, or -1.
fn wholeTracked(view mir.MFunc mf, view mir.Opnd o, int sz, view List<int> tr) : int {
    if o.kind != mir.O_MEM || o.frame != mir.F_SLOT || o.slot < 0 || o.slot >= tr.len() || o.disp != 0 || o.base != mir.NOREG || o.index != mir.NOREG {
        return -1;
    }
    if sz != mf.slotSize[o.slot] { return -1; }
    tr[o.slot]
}

// dropSelfCopies removes, in block h, the stores of a register into the
// spill slot it was loaded from, neither having been written since (what
// a copy between two registers given one slot leaves), and then the loads
// into a general register whose next reference in the block writes all of
// it before anything reads it.
fn dropSelfCopies(ref mir.MFunc mf, int h) {
    let n = mf.bl[h].insts.len();
    var drop = util.bools(n, false);
    var any = false;
    // held[r]: the spill slot register r was loaded from, or -1
    var held = util.ints(mir.FIRST_VIRT, -1);
    var ii = 0;
    while ii < n {
        let x = mf.bl[h].insts[ii];
        if x.op == mir.M_CALL {
            var r = 0;
            while r < held.len() {
                held[r] = -1;
                r += 1;
            }
            ii += 1;
            continue;
        }
        if x.op == mir.M_MOV && x.b.kind == mir.O_REG && x.b.reg >= 0 && x.b.reg < held.len() && plainSlot(x.a) && held[x.b.reg] == x.a.slot &&
            x.sz == mf.slotSize[x.a.slot] {
            drop[ii] = true;
            any = true;
            ii += 1;
            continue;
        }
        let refs = mir.regRefs(x);
        var k = 0;
        while k < refs.len() {
            if refs[k + 1] & mir.ROLE_DEF != 0 {
                let r = mir.getReg(x, refs[k]);
                if r >= 0 && r < held.len() { held[r] = -1; }
            }
            k += 2;
        }
        if x.a.kind == mir.O_MEM && x.a.frame == mir.F_SLOT {
            var r = 0;
            while r < held.len() {
                if held[r] == x.a.slot { held[r] = -1; }
                r += 1;
            }
        }
        if x.op == mir.M_MOV && x.a.kind == mir.O_REG && x.a.reg >= 0 && x.a.reg < held.len() && plainSlot(x.b) && x.sz == mf.slotSize[x.b.slot] &&
            !emitterScratch(mf, x.a.reg) {
            held[x.a.reg] = x.b.slot;
        }
        ii += 1;
    }
    if !any { return; }
    // loads nothing reads
    ii = 0;
    while ii < n {
        let lo = mf.bl[h].insts[ii];
        let r = lo.a.reg;
        if drop[ii] || lo.op != mir.M_MOV || lo.a.kind != mir.O_REG || !plainSlot(lo.b) || r < 0 || r >= mir.FIRST_VIRT || mf.cls[r] == mir.CLS_XMM ||
            emitterScratch(mf, r) {
            ii += 1;
            continue;
        }
        var j = ii + 1;
        var dead = false;
        while j < n {
            if drop[j] {
                j += 1;
                continue;
            }
            let x = mf.bl[h].insts[j];
            if x.op == mir.M_CALL { break; }
            var reads = false;
            var writes = false;
            let refs = mir.regRefs(x);
            var k = 0;
            while k < refs.len() {
                if mir.getReg(x, refs[k]) == r {
                    if refs[k + 1] & mir.ROLE_USE != 0 { reads = true; }
                    if refs[k + 1] & mir.ROLE_DEF != 0 { writes = true; }
                }
                k += 2;
            }
            if reads { break; }
            if writes {
                dead = x.op == mir.M_MOV && x.a.kind == mir.O_REG && x.a.reg == r && x.sz >= 4 && x.b.kind == mir.O_MEM;
                break;
            }
            j += 1;
        }
        if dead { drop[ii] = true; }
        ii += 1;
    }
    var out = List<mir.Inst>();
    var ins0 = mem.take(mf.bl[h].insts);
    ii = 0;
    while ii < ins0.len() {
        if !drop[ii] { ref out.push(mem.take(ins0[ii])); }
        ii += 1;
    }
    mf.bl[h].insts = mem.take(out);
}

// plainSlot reports whether o is a frame slot with no offset or registers.
fn plainSlot(view mir.Opnd o) : bool {
    o.kind == mir.O_MEM && o.frame == mir.F_SLOT && o.slot >= 0 && o.disp == 0 && o.base == mir.NOREG && o.index == mir.NOREG
}

// SpillAcc is one instruction's accesses to tracked spill slots (their
// indices): reads, writes, and the writes that store all of a slot.
struct SpillAcc {
    List<int> use;
    List<int> def;
    List<int> kill;
}

fn spillAccesses(view mir.MFunc mf, view mir.Inst ins, view List<int> tr, ref SpillAcc acc) {
    ref acc.use.clear();
    ref acc.def.clear();
    ref acc.kill.clear();
    let a = spillSlotOf(ins.a, tr);
    if a >= 0 {
        // a mov stores its source; any other instruction with a slot as its
        // first operand may read it too
        ref acc.def.push(a);
        if ins.op == mir.M_MOV && ins.a.disp == 0 && ins.sz >= mf.slotSize[ins.a.slot] {
            ref acc.kill.push(a);
        } else {
            ref acc.use.push(a);
        }
    }
    for o in [spillSlotOf(ins.b, tr), spillSlotOf(ins.c, tr), spillSlotOf(ins.d, tr)] {
        if o >= 0 { ref acc.use.push(o); }
    }
}

fn spillSlotOf(view mir.Opnd o, view List<int> tr) : int {
    if o.kind != mir.O_MEM || o.frame != mir.F_SLOT || o.slot < 0 || o.slot >= tr.len() { return -1; }
    tr[o.slot]
}

fn moveSlot(ref mir.Opnd o, view List<int> to) {
    if o.kind == mir.O_MEM && o.frame == mir.F_SLOT && o.slot >= 0 && o.slot < to.len() && to[o.slot] >= 0 { o.slot = to[o.slot]; }
}
