// ssaupdate: rebuilds SSA form for one variable that has several
// definitions (a port of compiler/opt/ssaupdate.go). defs maps a block to
// the value available at the end of that block. Phis are inserted on
// demand (Braun et al.); trivial ones are cleaned up later by
// simplifyPhis.

import util;
import mir.ir;

struct Updater {
    int t;
    util.IntMap defs;   // block -> value
    util.IntMap memo;   // block -> value at its start
    int depth;
    int undef;
}

fn newUpdater(int t) : Updater {
    Updater { t: t, defs: util.IntMap.new(), memo: util.IntMap.new(), depth: 0, undef: -1 }
}

// setDef records that v is available at the end of block b.
fn setDef(ref Updater u, int b, int v) { ref u.defs.put(b, v); }

fn getUndef(ref ir.Func f, ref Updater u) : int {
    if u.undef < 0 {
        u.undef = ref f.newValue0(ir.OP_UNDEF, u.t);
        let e = f.entry();
        ref f.insertAt(e, f.numPhis(e), u.undef);
    }
    u.undef
}

fn atEnd(ref ir.Func f, ref Updater u, int b) : int {
    let d = u.defs.get(b);
    if d >= 0 { return d; }
    atStart(ref f, ref u, b)
}

fn atStart(ref ir.Func f, ref Updater u, int b) : int {
    let m = u.memo.get(b);
    if m >= 0 { return m; }
    let np = f.bPreds[b].len();
    if np == 0 { return getUndef(ref f, ref u); }
    if np == 1 {
        // cycles in reachable code always pass a multi-pred block whose
        // phi is memoized; only an unreachable all-single-pred cycle could
        // recurse forever.
        if u.depth > 2 * f.numBlocks() + 8 { return getUndef(ref f, ref u); }
        u.depth += 1;
        let v = atEnd(ref f, ref u, f.bPreds[b][0]);
        u.depth -= 1;
        ref u.memo.put(b, v);
        return v;
    }
    let phi = ref f.newValue0(ir.OP_PHI, u.t);
    ref f.insertAt(b, 0, phi);
    ref u.memo.put(b, phi);
    let ps = f.bPreds[b];
    for p in ps {
        let a = atEnd(ref f, ref u, p);
        ref f.addArg(phi, a);
    }
    phi
}

fn inSet(view List<bool> s, int b) : bool { b >= 0 && b < s.len() && s[b] }

// rewriteUses rewrites the uses of old that are outside the keep blocks
// to the reaching definition. Phi uses are resolved at the end of the
// corresponding predecessor unless skipKeep is set and that predecessor
// is a keep block.
fn rewriteUses(ref ir.Func f, ref Updater u, int old, view List<bool> keep, bool skipKeep) {
    var useV = List<int>();
    var useI = List<int>();
    var ctls = List<int>();
    for b in f.blocks {
        for v in f.bValues[b] {
            var i = 0;
            while i < f.vArgs[v].len() {
                let a = f.vArgs[v][i];
                if a != old {
                    i += 1;
                    continue;
                }
                if f.vOp[v] == ir.OP_PHI {
                    let p = f.bPreds[b][i];
                    if skipKeep && inSet(keep, p) {
                        i += 1;
                        continue;
                    }
                    if inSet(keep, p) && u.defs.get(p) == old {
                        i += 1;
                        continue;
                    }
                } else if inSet(keep, b) {
                    i += 1;
                    continue;
                }
                ref useV.push(v);
                ref useI.push(i);
                i += 1;
            }
        }
        if !inSet(keep, b) {
            for c in f.bControls[b] {
                if c == old { ref ctls.push(b); }
            }
        }
    }
    var k = 0;
    while k < useV.len() {
        let v = useV[k];
        let i = useI[k];
        var r = -1;
        if f.vOp[v] == ir.OP_PHI {
            r = atEnd(ref f, ref u, f.bPreds[f.vBlock[v]][i]);
        } else {
            r = atStart(ref f, ref u, f.vBlock[v]);
        }
        if r != old { ref f.setArg(v, i, r); }
        k += 1;
    }
    for b in ctls {
        let r = atStart(ref f, ref u, b);
        var i = 0;
        while i < f.bControls[b].len() {
            let c = f.bControls[b][i];
            if c == old && r != old {
                f.vUses[c] -= 1;
                f.bControls[b][i] = r;
                f.vUses[r] += 1;
            }
            i += 1;
        }
    }
}
