// layout: likely hints, constant placement and block layout (a port of
// compiler/opt/layout.go).

import util;
import mir.ir;
import mopt.opt;

// likelyHints marks branches whose one side can only end in a noreturn
// call or Unreachable as unlikely to take that side.
fn likelyHints(view opt.Ctx c, ref ir.Func f) : bool {
    let cold = coldBlocks(c, f);
    var changed = false;
    for b in f.blocks {
        if f.bKind[b] != ir.BLOCK_IF { continue; }
        let c0 = cold[f.bSuccs[b][0]];
        let c1 = cold[f.bSuccs[b][1]];
        var want = 0;
        if c0 && !c1 {
            want = -1;
        } else if c1 && !c0 {
            want = 1;
        } else {
            continue;
        }
        if f.bLikely[b] != want {
            f.bLikely[b] = want;
            changed = true;
        }
    }
    changed
}

// coldBlocks returns, by block id, whether every path from the block ends
// in a noreturn call / Unreachable without returning.
fn coldBlocks(view opt.Ctx c, view ir.Func f) : List<bool> {
    var cold = util.bools(f.numBlocks(), false);
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_UNREACHABLE {
            cold[b] = true;
            continue;
        }
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && c.isNoReturn(f.vSym[v]) { cold[b] = true; }
        }
    }
    // coldness flows from successors to predecessors, so sweeping the
    // blocks last to first settles most functions in one pass
    var changed = true;
    while changed {
        changed = false;
        var i = f.blocks.len() - 1;
        while i >= 0 {
            let b = f.blocks[i];
            i -= 1;
            if cold[b] || f.bSuccs[b].len() == 0 { continue; }
            var all = true;
            for s in f.bSuccs[b] {
                if !cold[s] {
                    all = false;
                    break;
                }
            }
            if all {
                cold[b] = true;
                changed = true;
            }
        }
    }
    cold
}

// sinkCompares gives each block that branches or selects on a float
// compare made in another block (LICM hoists a loop-invariant one) its own
// copy of the compare, so the backend can feed ucomis/cmpss straight into
// the jump or blend instead of keeping the compare as a byte and turning
// it back into flags or a mask (setcc, movzx, neg, movq) at every use. A
// compare with other uses keeps them.
fn sinkCompares(ref ir.Func f) : bool {
    var changed = false;
    let nv = f.numValues();
    var cmps = List<int>();
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_FCMP && f.vUses[v] > 0 { ref cmps.push(v); }
        }
    }
    if cmps.len() == 0 { return false; }
    var isCmp = util.bools(nv, false);
    for v in cmps { isCmp[v] = true; }
    // the copy of compare v in block b, by v * blocks + b
    var copies = util.IntMap.new();
    let nb = f.numBlocks();
    for b in f.blocks {
        var i = 0;
        while i < f.bValues[b].len() {
            let u = f.bValues[b][i];
            i += 1;
            if f.vOp[u] != ir.OP_SELECT || !ir.isFloat(f.vType[u]) { continue; }
            let c = f.vArgs[u][0];
            if c >= nv || !isCmp[c] || f.vBlock[c] == b { continue; }
            let n0 = f.bValues[b].len();
            let w = copyIn(ref f, ref copies, nb, c, b, i - 1);
            // a new copy went in right before u
            if f.bValues[b].len() > n0 { i += 1; }
            ref f.setArg(u, 0, w);
            changed = true;
        }
        if f.bKind[b] == ir.BLOCK_IF {
            let c = f.bControls[b][0];
            if c < nv && isCmp[c] && f.vBlock[c] != b {
                ref f.setControl(b, copyIn(ref f, ref copies, nb, c, b, f.bValues[b].len()));
                changed = true;
            }
        }
    }
    changed
}

// copyIn returns block b's copy of compare c, making it at index at
// (after b's phis) when b has none yet.
fn copyIn(ref ir.Func f, ref util.IntMap copies, int nb, int c, int b, int at) : int {
    let have = copies.get(c * nb + b);
    if have >= 0 { return have; }
    let w = ref f.newValue(ir.OP_FCMP, f.vType[c], f.vArgs[c].clone());
    f.vAuxInt[w] = f.vAuxInt[c];
    f.vPos[w] = f.vPos[c];
    var k = at;
    if k < f.numPhis(b) { k = f.numPhis(b); }
    ref f.insertAt(b, k, w);
    ref copies.put(c * nb + b, w);
    w
}

// placeConsts moves each constant next to its uses: right before the
// first user in each using block (one copy per block), or at the end of
// the predecessor for phi uses. Go visits each constant's blocks in map
// order (so its value numbering varies); this port visits them in block
// order.
fn placeConsts(ref ir.Func f) : bool {
    opt.copyElim(ref f);
    var changed = false;
    var consts = List<int>();
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CONST { ref consts.push(v); }
        }
    }
    if consts.len() == 0 { return false; }
    let nv = f.numValues();
    var pos = util.ints(nv, 0);
    for b in f.blocks {
        var i = 0;
        for v in f.bValues[b] {
            pos[v] = i;
            i += 1;
        }
    }
    // per constant: block -> first using value (-1: end of block), and the
    // blocks in first-seen order
    var isConstIdx = util.ints(nv, -1);
    var k = 0;
    while k < consts.len() {
        isConstIdx[consts[k]] = k;
        k += 1;
    }
    var siteMap = List<util.IntMap>();
    var siteBlocks = List<List<int>>();
    var endMap = List<util.IntMap>();
    var endBlocks = List<List<int>>();
    for x in consts {
        ref siteMap.push(util.IntMap.new());
        ref siteBlocks.push(List<int>());
        ref endMap.push(util.IntMap.new());
        ref endBlocks.push(List<int>());
    }
    for b in f.blocks {
        for v in f.bValues[b] {
            var j = 0;
            for a in f.vArgs[v] {
                let ci = isConstIdx[a];
                if ci >= 0 && f.vOp[a] == ir.OP_CONST {
                    if f.vOp[v] == ir.OP_PHI {
                        let p = f.bPreds[b][j];
                        if endMap[ci].get(p) < 0 {
                            ref endMap[ci].put(p, 1);
                            ref endBlocks[ci].push(p);
                        }
                    } else {
                        // +1 so that 0 means "end of block"
                        let old = siteMap[ci].get(b);
                        if old < 0 {
                            ref siteMap[ci].put(b, v + 1);
                            ref siteBlocks[ci].push(b);
                        } else if old > 0 && pos[v] < pos[old - 1] {
                            ref siteMap[ci].put(b, v + 1);
                        }
                    }
                }
                j += 1;
            }
        }
        for c in f.bControls[b] {
            let ci = isConstIdx[c];
            if ci >= 0 && f.vOp[c] == ir.OP_CONST && endMap[ci].get(b) < 0 {
                ref endMap[ci].put(b, 1);
                ref endBlocks[ci].push(b);
            }
        }
    }
    k = 0;
    while k < consts.len() {
        let kv = consts[k];
        // blocks that have both a value use and an end use share one copy
        for b in endBlocks[k] {
            if siteMap[k].get(b) < 0 {
                ref siteMap[k].put(b, 0);
                ref siteBlocks[k].push(b);
            }
        }
        let nsites = siteBlocks[k].len();
        if nsites == 0 {
            k += 1;
            continue;
        }
        // already well placed: single site in the const's own block, before its use
        if nsites == 1 {
            let u = siteMap[k].get(f.vBlock[kv]);
            if u >= 0 && (u == 0 || pos[kv] < pos[u - 1]) {
                k += 1;
                continue;
            }
        }
        var copies = util.IntMap.new();
        // block order, for a deterministic numbering
        var order = List<int>();
        for b in f.blocks {
            if siteMap[k].get(b) >= 0 { ref order.push(b); }
        }
        for b in siteBlocks[k] {
            var found = false;
            for x in order {
                if x == b { found = true; }
            }
            if !found { ref order.push(b); }
        }
        for b in order {
            let first = siteMap[k].get(b);
            let nk = ref f.newValue0(ir.OP_CONST, f.vType[kv]);
            ref f.copyValueFields(nk, kv);
            f.vBlock[nk] = b;
            if first == 0 {
                ref f.bValues[b].push(nk);
            } else {
                let i = f.index(first - 1);
                ref f.bValues[b].insert(i, nk);
            }
            ref copies.put(b, nk);
        }
        // rewrite uses
        let bs = f.blocks;
        for b in bs {
            let vs = f.bValues[b];
            for v in vs {
                var j = 0;
                while j < f.vArgs[v].len() {
                    if f.vArgs[v][j] == kv {
                        if f.vOp[v] == ir.OP_PHI {
                            ref f.setArg(v, j, copies.get(f.bPreds[b][j]));
                        } else {
                            ref f.setArg(v, j, copies.get(b));
                        }
                    }
                    j += 1;
                }
            }
            var i = 0;
            while i < f.bControls[b].len() {
                if f.bControls[b][i] == kv {
                    f.vUses[kv] -= 1;
                    let cp = copies.get(b);
                    f.bControls[b][i] = cp;
                    f.vUses[cp] += 1;
                }
                i += 1;
            }
        }
        changed = true;
        k += 1;
    }
    if changed { opt.dce(ref f); }
    changed
}

// layoutPass orders f.blocks for straight-line fallthrough with cold
// blocks last (Go's Layout).
fn layoutPass(view opt.Ctx c, ref ir.Func f) : bool {
    let cold = coldBlocks(c, f);
    var seen = util.bools(f.numBlocks(), false);
    var post = List<int>();
    visit(f, cold, ref seen, ref post, f.entry());
    var order = List<int>();
    var coldOnes = List<int>();
    var i = post.len() - 1;
    while i >= 0 {
        let b = post[i];
        if cold[b] && b != f.entry() { ref coldOnes.push(b); } else { ref order.push(b); }
        i -= 1;
    }
    for b in coldOnes { ref order.push(b); }
    for b in f.blocks {
        if !seen[b] { ref order.push(b); }
    }
    var changed = false;
    i = 0;
    while i < order.len() {
        if i >= f.blocks.len() || order[i] != f.blocks[i] { changed = true; }
        i += 1;
    }
    f.blocks = mem.take(order);
    changed
}

fn visit(view ir.Func f, view List<bool> cold, ref List<bool> seen, ref List<int> post, int b) {
    seen[b] = true;
    // visit the preferred successor last so it lands right after b
    var succs = List<int>();
    let ss = f.bSuccs[b];
    if f.bKind[b] == ir.BLOCK_IF && ss.len() == 2 {
        var pref = 0;
        if f.bLikely[b] == -1 {
            pref = 1;
        } else if f.bLikely[b] == 0 && cold[ss[0]] && !cold[ss[1]] {
            pref = 1;
        }
        ref succs.push(ss[1 - pref]);
        ref succs.push(ss[pref]);
    } else {
        var i = ss.len() - 1;
        while i >= 0 {
            ref succs.push(ss[i]);
            i -= 1;
        }
    }
    for s in succs {
        if !seen[s] { visit(f, cold, ref seen, ref post, s); }
    }
    ref post.push(b);
}
