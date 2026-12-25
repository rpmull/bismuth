// analysis: CFG orders, dominator trees, natural loops, def-use lists and
// CFG edits (a port of compiler/ir/analysis.go). Side tables are indexed
// by block or value id.

import util;
import mir.ir;

// postorder returns the blocks reachable from the entry in postorder.
fn postorder(view ir.Func f) : List<int> {
    var seen = util.bools(f.numBlocks(), false);
    var order = List<int>();
    var sb = List<int>();
    var si = List<int>();
    let e = f.entry();
    ref sb.push(e);
    ref si.push(0);
    seen[e] = true;
    while sb.len() > 0 {
        let top = sb.len() - 1;
        let b = sb[top];
        let i = si[top];
        if i < f.bSuccs[b].len() {
            let s = f.bSuccs[b][i];
            si[top] = i + 1;
            if !seen[s] {
                seen[s] = true;
                ref sb.push(s);
                ref si.push(0);
            }
            continue;
        }
        ref order.push(b);
        ref sb.pop();
        ref si.pop();
    }
    order
}

fn reverse(ref List<int> xs) {
    var i = 0;
    var j = xs.len() - 1;
    while i < j {
        let t = xs[i];
        xs[i] = xs[j];
        xs[j] = t;
        i += 1;
        j -= 1;
    }
}

// rpo returns the reachable blocks in reverse postorder.
fn rpo(view ir.Func f) : List<int> {
    var po = postorder(f);
    reverse(ref po);
    po
}

// DomTree is a dominator (or post-dominator) tree, valid for the blocks
// that existed when it was built.
struct DomTree {
    bool post;
    List<int> idom;
    // the children of block b are cList[cStart[b] .. cStart[b + 1]]
    List<int> cStart;
    List<int> cList;
    List<int> pre;
    List<int> end;
    List<int> order;
    List<bool> reach;

    // idomOf returns the immediate dominator of b (-1 for the entry, roots
    // and unreachable blocks).
    fn idomOf(view self, int b) : int {
        if b >= self.idom.len() { return -1; }
        self.idom[b]
    }

    fn childrenOf(view self, int b) : Slice<int> {
        if b + 1 >= self.cStart.len() { return self.cList.asSlice().sub(0, 0); }
        self.cList.asSlice().sub(self.cStart[b], self.cStart[b + 1])
    }

    fn reachable(view self, int b) : bool { b < self.reach.len() && self.reach[b] }

    // dominates reports whether a dominates b (reflexive).
    fn dominates(view self, int a, int b) : bool {
        if !self.reachable(a) || !self.reachable(b) { return false; }
        self.pre[a] <= self.pre[b] && self.end[b] <= self.end[a]
    }

    fn strictlyDominates(view self, int a, int b) : bool { a != b && self.dominates(a, b) }

    // preorder returns the tree's blocks in dominator-tree preorder.
    fn preorder(view self) : List<int> {
        var out = List<int>();
        for b in self.order {
            if self.idom[b] == -1 { self.walkPre(b, ref out); }
        }
        out
    }

    // walkPre uses a stack of its own and no recursion: the tree of a long
    // chain of blocks is as deep as the chain.
    fn walkPre(view self, int root, ref List<int> out) {
        ref out.push(root);
        var bs = List<int>();
        var next = List<int>();
        ref bs.push(root);
        ref next.push(0);
        while bs.len() > 0 {
            let top = bs.len() - 1;
            let cs = self.childrenOf(bs[top]);
            if next[top] < cs.len() {
                let c = cs[next[top]];
                next[top] += 1;
                ref out.push(c);
                ref bs.push(c);
                ref next.push(0);
            } else {
                let _ = ref bs.pop();
                let _ = ref next.pop();
            }
        }
    }
}

// dominators computes the dominator tree (Cooper-Harvey-Kennedy).
fn dominators(view ir.Func f) : DomTree {
    var roots = List<int>();
    ref roots.push(f.entry());
    buildDom(f, rpo(f), false, roots)
}

// postDominators computes the post-dominator tree; exits are roots.
fn postDominators(view ir.Func f) : DomTree {
    let n = f.numBlocks();
    var seen = util.bools(n, false);
    var po = List<int>();
    var exits = List<int>();
    for b in f.blocks {
        if f.bSuccs[b].len() == 0 { ref exits.push(b); }
    }
    for e in exits {
        if !seen[e] { visitPreds(f, e, ref seen, ref po); }
    }
    reverse(ref po);
    buildDom(f, mem.take(po), true, exits)
}

// visitPreds pushes b0 and what reaches it in post order, with a stack of
// its own: functions can have many thousand blocks in a row.
fn visitPreds(view ir.Func f, int b0, ref List<bool> seen, ref List<int> po) {
    var List<int> stack = [b0];
    var List<int> at = [0];
    seen[b0] = true;
    while stack.len() > 0 {
        let t = stack.len() - 1;
        let b = stack[t];
        if at[t] == f.bPreds[b].len() {
            ref po.push(b);
            ref stack.pop();
            ref at.pop();
            continue;
        }
        let p = f.bPreds[b][at[t]];
        at[t] += 1;
        if !seen[p] {
            seen[p] = true;
            ref stack.push(p);
            ref at.push(0);
        }
    }
}

fn intersect(view List<int> idx, int a0, int b0) : int {
    var a = a0;
    var b = b0;
    while a != b {
        if a == -1 || b == -1 { return -1; }
        while a > b {
            a = idx[a];
            if a == -1 { return -1; }
        }
        while b > a {
            b = idx[b];
            if b == -1 { return -1; }
        }
    }
    a
}

fn buildDom(view ir.Func f, List<int> order, bool post, view List<int> roots) : DomTree {
    let n = f.numBlocks();
    var d = DomTree {
        post: post, idom: util.ints(n, -1), cStart: util.ints(n + 1, 0), cList: List<int>(),
        pre: util.ints(n, 0), end: util.ints(n, 0), order: mem.take(order), reach: util.bools(n, false),
    };
    var num = util.ints(n, -1);
    var i = 0;
    while i < d.order.len() {
        let b = d.order[i];
        num[b] = i;
        d.reach[b] = true;
        i += 1;
    }
    var isRoot = util.bools(n, false);
    for r in roots { isRoot[r] = true; }
    var idx = util.ints(n, -2);
    for r in roots {
        if num[r] >= 0 { idx[num[r]] = -1; }
    }
    var changed = true;
    while changed {
        changed = false;
        i = 0;
        while i < d.order.len() {
            let b = d.order[i];
            if isRoot[b] {
                i += 1;
                continue;
            }
            let nd = if post { meet(f.bSuccs[b], num, idx) } else { meet(f.bPreds[b], num, idx) };
            if nd != -2 && idx[i] != nd {
                idx[i] = nd;
                changed = true;
            }
            i += 1;
        }
    }
    // children by parent, each parent's in order
    i = 0;
    while i < d.order.len() {
        if idx[i] >= 0 {
            let p = d.order[idx[i]];
            d.idom[d.order[i]] = p;
            d.cStart[p + 1] += 1;
        }
        i += 1;
    }
    var k = 0;
    while k < n {
        d.cStart[k + 1] += d.cStart[k];
        k += 1;
    }
    d.cList = util.ints(d.cStart[n], 0);
    var pos = util.ints(n, 0);
    k = 0;
    while k < n {
        pos[k] = d.cStart[k];
        k += 1;
    }
    i = 0;
    while i < d.order.len() {
        if idx[i] >= 0 {
            let p = d.order[idx[i]];
            d.cList[pos[p]] = d.order[i];
            pos[p] += 1;
        }
        i += 1;
    }
    var cnt = 0;
    i = 0;
    while i < d.order.len() {
        if idx[i] == -1 { cnt = dfsNum(ref d, d.order[i], cnt); }
        i += 1;
    }
    d
}

// meet is the nearest common dominator (by order index) of the processed
// blocks among ps (-2 for none yet).
fn meet(view List<int> ps, view List<int> num, view List<int> idx) : int {
    var nd = -2;
    for p in ps {
        let pi = num[p];
        if pi < 0 || idx[pi] == -2 { continue; }
        if nd == -2 { nd = pi; } else { nd = intersect(idx, pi, nd); }
    }
    nd
}

// dfsNum numbers the tree under b0 from cnt0 on: pre when a block is
// reached, end when all under it are numbered.
fn dfsNum(ref DomTree d, int b0, int cnt0) : int {
    var cnt = cnt0 + 1;
    d.pre[b0] = cnt0;
    var List<int> stack = [b0];
    var List<int> at = [d.cStart[b0]];
    while stack.len() > 0 {
        let t = stack.len() - 1;
        let b = stack[t];
        if at[t] >= d.cStart[b + 1] {
            d.end[b] = cnt;
            ref stack.pop();
            ref at.pop();
            continue;
        }
        let c = d.cList[at[t]];
        at[t] += 1;
        d.pre[c] = cnt;
        cnt += 1;
        ref stack.push(c);
        ref at.push(d.cStart[c]);
    }
    cnt
}

// valueDominates reports whether the definition of a dominates the point
// just before value u (u must be placed in a block).
fn valueDominates(view DomTree d, view ir.Func f, int a, int u) : bool {
    let ab = f.vBlock[a];
    if ab == f.vBlock[u] {
        for v in f.bValues[ab] {
            if v == a { return true; }
            if v == u { return false; }
        }
        return false;
    }
    d.dominates(ab, f.vBlock[u])
}

fn containsInt(view List<int> s, int b) : bool {
    for x in s {
        if x == b { return true; }
    }
    false
}

// frontiers returns the dominance frontier of each block, by id.
fn frontiers(view DomTree d, view ir.Func f) : List<List<int>> {
    let n = f.numBlocks();
    var df = List<List<int>>.withCapacity(n);
    var k = 0;
    while k < n {
        ref df.push(List<int>());
        k += 1;
    }
    for b in d.order {
        if d.post { frontierOf(d, f.bSuccs[b], b, ref df); } else { frontierOf(d, f.bPreds[b], b, ref df); }
    }
    df
}

// frontierOf adds b to the frontier of each block between one of its CFG
// predecessors ps (successors, post-dominance) and its immediate dominator.
fn frontierOf(view DomTree d, view List<int> ps, int b, ref List<List<int>> df) {
    if ps.len() < 2 { return; }
    for p in ps {
        if !d.reachable(p) { continue; }
        var r = p;
        while r != -1 && r != d.idom[b] {
            if !containsInt(df[r], b) { ref df[r].push(b); }
            if r == d.idom[r] { break; }
            r = d.idom[r];
        }
    }
}

// LoopForest holds the natural loops of a function, as parallel lists by
// loop index; innermost loops come before their parents.
struct LoopForest {
    List<int> header;
    List<List<int>> blocks;     // all blocks, header first
    List<int> parent;           // -1 for outermost loops
    List<List<int>> children;
    List<int> depth;            // 1 for outermost loops
    List<List<bool>> inLoop;    // by block id
    List<int> innermost;        // by block id, -1 outside loops

    fn count(view self) : int { self.header.len() }

    fn contains(view self, int l, int b) : bool { b < self.inLoop[l].len() && self.inLoop[l][b] }

    // loopOf returns the innermost loop containing b, or -1.
    fn loopOf(view self, int b) : int {
        if b >= self.innermost.len() { return -1; }
        self.innermost[b]
    }

    fn depthOf(view self, int b) : int {
        let l = self.loopOf(b);
        if l >= 0 { return self.depth[l]; }
        0
    }

    // latches returns the in-loop predecessors of the header.
    fn latches(view self, view ir.Func f, int l) : List<int> {
        var out = List<int>();
        for p in f.bPreds[self.header[l]] {
            if self.contains(l, p) { ref out.push(p); }
        }
        out
    }

    // preheader returns the unique out-of-loop predecessor of the header
    // if its only successor is the header, else -1.
    fn preheader(view self, view ir.Func f, int l) : int {
        var ph = -1;
        for p in f.bPreds[self.header[l]] {
            if self.contains(l, p) { continue; }
            if ph != -1 && ph != p { return -1; }
            ph = p;
        }
        if ph == -1 || f.bSuccs[ph].len() != 1 { return -1; }
        ph
    }

    // exitBlocks returns the distinct out-of-loop successors of loop blocks.
    fn exitBlocks(view self, view ir.Func f, int l) : List<int> {
        var out = List<int>();
        // a loop has few exits: they are deduplicated by searching out
        // until there are many, then with a table by block id
        var seen = List<bool>();
        for b in self.blocks[l] {
            for s in f.bSuccs[b] {
                if self.contains(l, s) { continue; }
                if seen.len() > 0 {
                    if seen[s] { continue; }
                    seen[s] = true;
                } else {
                    if containsInt(out, s) { continue; }
                    if out.len() == 16 {
                        seen = util.bools(f.numBlocks(), false);
                        for x in out { seen[x] = true; }
                        seen[s] = true;
                    }
                }
                ref out.push(s);
            }
        }
        out
    }

    // exitingBlocks returns the loop blocks with a successor outside it.
    fn exitingBlocks(view self, view ir.Func f, int l) : List<int> {
        var out = List<int>();
        for b in self.blocks[l] {
            for s in f.bSuccs[b] {
                if !self.contains(l, s) {
                    ref out.push(b);
                    break;
                }
            }
        }
        out
    }
}

// loops finds the natural loops (back edges whose target dominates the
// source); back edges to one header make one loop.
fn loops(view ir.Func f, view DomTree d) : LoopForest {
    let nb = f.numBlocks();
    var byHeader = util.ints(nb, -1);
    var hdr = List<int>();
    var blks = List<List<int>>();
    var ins = List<List<bool>>();
    for h in d.order {
        for p in f.bPreds[h] {
            if d.dominates(h, p) {
                var l = byHeader[h];
                if l == -1 {
                    l = hdr.len();
                    byHeader[h] = l;
                    ref hdr.push(h);
                    var one = List<int>();
                    ref one.push(h);
                    ref blks.push(mem.take(one));
                    var inl = util.bools(nb, false);
                    inl[h] = true;
                    ref ins.push(mem.take(inl));
                }
                var stack = List<int>();
                ref stack.push(p);
                while stack.len() > 0 {
                    let b = stack[stack.len() - 1];
                    ref stack.pop();
                    if ins[l][b] || !d.reachable(b) { continue; }
                    ins[l][b] = true;
                    ref blks[l].push(b);
                    for q in f.bPreds[b] { ref stack.push(q); }
                }
            }
        }
    }
    // stable sort by size so inner (smaller) loops come first
    var perm = List<int>();
    var i = 0;
    while i < hdr.len() {
        ref perm.push(i);
        i += 1;
    }
    i = 1;
    while i < perm.len() {
        let x = perm[i];
        var j = i - 1;
        while j >= 0 && blks[perm[j]].len() > blks[x].len() {
            perm[j + 1] = perm[j];
            j -= 1;
        }
        perm[j + 1] = x;
        i += 1;
    }
    var lf = LoopForest {
        header: List<int>(), blocks: List<List<int>>(), parent: List<int>(), children: List<List<int>>(),
        depth: List<int>(), inLoop: List<List<bool>>(), innermost: util.ints(nb, -1),
    };
    for o in perm {
        ref lf.header.push(hdr[o]);
        ref lf.blocks.push(mem.take(blks[o]));
        ref lf.inLoop.push(mem.take(ins[o]));
        ref lf.parent.push(-1);
        ref lf.children.push(List<int>());
        ref lf.depth.push(0);
    }
    let nl = lf.header.len();
    // a loop's parent is the first (smallest) later loop holding its
    // header: found walking each loop's blocks once, not every pair of loops
    var loopOfHeader = util.ints(nb, -1);
    i = 0;
    while i < nl {
        loopOfHeader[lf.header[i]] = i;
        i += 1;
    }
    var j = 0;
    while j < nl {
        for b in lf.blocks[j] {
            let x = loopOfHeader[b];
            if x >= 0 && x < j && lf.parent[x] == -1 { lf.parent[x] = j; }
        }
        j += 1;
    }
    i = 0;
    while i < nl {
        if lf.parent[i] >= 0 { ref lf.children[lf.parent[i]].push(i); }
        for b in lf.blocks[i] {
            if lf.innermost[b] == -1 { lf.innermost[b] = i; }
        }
        i += 1;
    }
    i = 0;
    while i < nl {
        if lf.parent[i] == -1 { setDepth(ref lf, i, 1); }
        i += 1;
    }
    lf
}

fn setDepth(ref LoopForest lf, int l, int dep) {
    lf.depth[l] = dep;
    let cs = lf.children[l];
    for c in cs { setDepth(ref lf, c, dep + 1); }
}

// UseInfo lists, for every value, the values using it as an argument
// (once per use) and the blocks using it as a control. The lists are kept
// back to back (vList, cList), value v's at [vStart[v], vStart[v + 1]), so
// building one costs a few allocations however many values there are, and the
// accessors return views into them.
struct UseInfo {
    List<int> vStart;
    List<int> vList;
    List<int> cStart;
    List<int> cList;

    fn valueUsers(view self, int v) : Slice<int> {
        if v + 1 >= self.vStart.len() { return self.vList.asSlice().sub(0, 0); }
        self.vList.asSlice().sub(self.vStart[v], self.vStart[v + 1])
    }

    // valueCount and controlCount are valueUsers(v).len() and
    // controlUsers(v).len()
    fn valueCount(view self, int v) : int { if v + 1 >= self.vStart.len() { 0 } else { self.vStart[v + 1] - self.vStart[v] } }
    fn controlCount(view self, int v) : int { if v + 1 >= self.cStart.len() { 0 } else { self.cStart[v + 1] - self.cStart[v] } }

    fn controlUsers(view self, int v) : Slice<int> {
        if v + 1 >= self.cStart.len() { return self.cList.asSlice().sub(0, 0); }
        self.cList.asSlice().sub(self.cStart[v], self.cStart[v + 1])
    }
}

fn users(view ir.Func f) : UseInfo {
    let n = f.numValues();
    // counted two places on, so that after the sums [a + 1] is where a's
    // list starts, and once filled where it ends: a + 1's start
    var vStart = util.ints(n + 2, 0);
    var cStart = util.ints(n + 2, 0);
    for b in f.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] { vStart[a + 2] += 1; }
        }
        for c in f.bControls[b] { cStart[c + 2] += 1; }
    }
    var k = 2;
    while k < n + 2 {
        vStart[k] += vStart[k - 1];
        cStart[k] += cStart[k - 1];
        k += 1;
    }
    var vList = util.ints(vStart[n + 1], 0);
    var cList = util.ints(cStart[n + 1], 0);
    for b in f.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] {
                let at = vStart[a + 1];
                vList[at] = v;
                vStart[a + 1] = at + 1;
            }
        }
        for c in f.bControls[b] {
            let at = cStart[c + 1];
            cList[at] = b;
            cStart[c + 1] = at + 1;
        }
    }
    // the last two are the end of the last list now
    ref vStart.truncate(n + 1);
    ref cStart.truncate(n + 1);
    UseInfo { vStart: mem.take(vStart), vList: mem.take(vList), cStart: mem.take(cStart), cList: mem.take(cList) }
}

// replaceUses rewrites every use of old (args and controls) to nw and
// returns how many uses were rewritten.
fn replaceUses(ref ir.Func f, int old, int nw) : int {
    var n = 0;
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            var i = 0;
            while i < f.vArgs[v].len() {
                if f.vArgs[v][i] == old {
                    ref f.setArg(v, i, nw);
                    n += 1;
                }
                i += 1;
            }
        }
        var i = 0;
        while i < f.bControls[b].len() {
            if f.bControls[b][i] == old {
                f.vUses[old] -= 1;
                f.bControls[b][i] = nw;
                f.vUses[nw] += 1;
                n += 1;
            }
            i += 1;
        }
    }
    n
}

// splitEdge inserts a new empty plain block on the edge b -> succ i.
fn splitEdge(ref ir.Func f, int b, int i) : int {
    let s = f.bSuccs[b][i];
    let j = f.edgePredIndex(b, i);
    let n = ref f.newBlock(ir.BLOCK_PLAIN);
    f.bSuccs[b][i] = n;
    ref f.bPreds[n].push(b);
    ref f.bSuccs[n].push(s);
    f.bPreds[s][j] = n;
    n
}

// splitCriticalEdges splits every edge from a block with several
// successors to a block with several predecessors.
fn splitCriticalEdges(ref ir.Func f) : int {
    var n = 0;
    let blocks = f.blocks;
    for b in blocks {
        if f.bSuccs[b].len() < 2 { continue; }
        var i = 0;
        while i < f.bSuccs[b].len() {
            let s = f.bSuccs[b][i];
            if f.bPreds[s].len() > 1 {
                splitEdge(ref f, b, i);
                n += 1;
            }
            i += 1;
        }
    }
    n
}

// splitPreds moves the edges from the given predecessors of b to a new
// block N that jumps to b; b's phis get one argument for N (a new phi in N
// where the moved arguments differ). Returns N.
fn splitPreds(ref ir.Func f, int b, view List<int> preds) : int {
    let n = ref f.newBlock(ir.BLOCK_PLAIN);
    var move = util.ints(f.numBlocks(), 0);
    for p in preds { move[p] += 1; }
    var idxs = List<int>();
    var j = 0;
    while j < f.bPreds[b].len() {
        let p = f.bPreds[b][j];
        if move[p] > 0 {
            move[p] -= 1;
            ref idxs.push(j);
        }
        j += 1;
    }
    let np = f.numPhis(b);
    var k = 0;
    while k < np {
        let phi = f.bValues[b][k];
        var args = List<int>();
        var same = true;
        for jj in idxs {
            ref args.push(f.vArgs[phi][jj]);
            if f.vArgs[phi][jj] != f.vArgs[phi][idxs[0]] { same = false; }
        }
        var nv = -1;
        if same {
            nv = args[0];
        } else {
            nv = ref f.newValue(ir.OP_PHI, f.vType[phi], args);
            ref f.insertAt(n, f.numPhis(n), nv);
        }
        ref f.setArg(phi, idxs[0], nv);
        k += 1;
    }
    var redP = List<int>();
    var redK = List<int>();
    for jj in idxs {
        let p = f.bPreds[b][jj];
        var occ = 0;
        var q = 0;
        while q < jj {
            if f.bPreds[b][q] == p { occ += 1; }
            q += 1;
        }
        q = 0;
        while q < f.bSuccs[p].len() {
            if f.bSuccs[p][q] == b {
                if occ == 0 {
                    ref redP.push(p);
                    ref redK.push(q);
                    break;
                }
                occ -= 1;
            }
            q += 1;
        }
        ref f.bPreds[n].push(p);
    }
    var r = 0;
    while r < redP.len() {
        f.bSuccs[redP[r]][redK[r]] = n;
        r += 1;
    }
    f.bPreds[b][idxs[0]] = n;
    k = idxs.len() - 1;
    while k >= 1 {
        ref f.removePred(b, idxs[k]);
        k -= 1;
    }
    ref f.bSuccs[n].push(b);
    n
}

// emptyDom is a placeholder tree with no blocks (dominates nothing).
fn emptyDom() : DomTree {
    DomTree {
        post: false, idom: List<int>(), cStart: List<int>(), cList: List<int>(), pre: List<int>(), end: List<int>(),
        order: List<int>(), reach: List<bool>(),
    }
}

fn emptyLoops() : LoopForest {
    LoopForest {
        header: List<int>(), blocks: List<List<int>>(), parent: List<int>(), children: List<List<int>>(),
        depth: List<int>(), inLoop: List<List<bool>>(), innermost: List<int>(),
    }
}
