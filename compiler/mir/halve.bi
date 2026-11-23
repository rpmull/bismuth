// halve: splits every I32X8 value into two I32X4s, its 128-bit halves:
// the legalization of a backend whose vector registers hold 16 bytes
// (arm64's NEON, where a 32-byte vector is a pair of q registers). Every
// I32X8 operation works on each half alone (the VOps, as AVX2's
// instructions do, the lane-wise ops and the VShuffle masks of four
// lanes), so it becomes the same operation on the two halves; a load or
// store becomes two at offsets 0 and 16, a phi or select two, VBuild two
// of four lanes, VSplat one used for both halves, VExtract one of a
// half's lanes, and the half and join VOps (getlo .. join) and the
// VShuffles that join halves (SHUF_LO128, SHUF_HI128) only pick halves.
// The result computes exactly what the I32X8 code did.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;

// halveModule halves every function that has I32X8 values.
fn halveModule(ref ir.Module m) {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].linkage != ir.LINK_IMPORT && hasWide(m.funcs[i]) { halve(ref m.funcs[i]); }
        i += 1;
    }
}

// hasWide reports whether f has I32X8 values (an operation that reads one
// needs one).
fn hasWide(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vType[v] == ir.I32X8 { return true; }
        }
    }
    false
}

// Halves holds the I32X4 halves of each I32X8 value (-1 until known).
struct Halves {
    List<int> lo;
    List<int> hi;
}

// half is half h (0 low, 1 high) of the I32X8 value v.
fn half(ref ir.Func f, ref Halves hs, int v, int h) : int {
    if hs.lo[v] < 0 {
        // not reached in dominance order (an unreachable block): undefined
        let u = ref f.newValue0(ir.OP_UNDEF, ir.I32X4);
        let e = f.entry();
        ref f.insertAt(e, f.numPhis(e), u);
        hs.lo[v] = u;
        hs.hi[v] = u;
    }
    if h == 0 { hs.lo[v] } else { hs.hi[v] }
}

// At places the values made for one I32X8 value, in order, after it.
struct At {
    int after;
    int pos;
}

fn put(ref ir.Func f, ref At at, int x) : int {
    f.vPos[x] = at.pos;
    ref f.insertAt(f.vBlock[at.after], f.index(at.after) + 1, x);
    at.after = x;
    x
}

// ptr16 is p advanced by 16 bytes, placed.
fn ptr16(ref ir.Func f, ref At at, int p) : int {
    let k = ref f.constIntValue(ir.I64, 16);
    put(ref f, ref at, ref f.newValue2(ir.OP_PTRADD, ir.PTR, p, k))
}

fn halve(ref ir.Func f) {
    let n0 = f.numValues();
    var hs = Halves { lo: util.ints(n0, -1), hi: util.ints(n0, -1) };
    var bs = analysis.rpo(f);
    var seen = util.bools(f.numBlocks(), false);
    for b in bs { seen[b] = true; }
    for b in f.blocks {
        if !seen[b] { ref bs.push(b); }
    }
    // the halves' phis first: phi arguments may come from later blocks
    var phis = List<int>();
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_PHI || f.vType[v] != ir.I32X8 { continue; }
            ref phis.push(v);
            let at = f.index(v) + 1;
            let lo = ref f.newValue0(ir.OP_PHI, ir.I32X4);
            let hi = ref f.newValue0(ir.OP_PHI, ir.I32X4);
            f.vPos[lo] = f.vPos[v];
            f.vPos[hi] = f.vPos[v];
            ref f.insertAt(b, at, lo);
            ref f.insertAt(b, at + 1, hi);
            hs.lo[v] = lo;
            hs.hi[v] = hi;
        }
    }
    var dead = List<int>();
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if v >= n0 { continue; }
            let op = f.vOp[v];
            let t = f.vType[v];
            var at = At { after: v, pos: f.vPos[v] };
            if op == ir.OP_VEXTRACT && f.vType[f.vArgs[v][0]] == ir.I32X8 {
                let k = f.vAuxInt[v];
                ref f.setArg(v, 0, half(ref f, ref hs, f.vArgs[v][0], k >> 2));
                f.vAuxInt[v] = k & 3;
                continue;
            }
            if op == ir.OP_VOP && (f.vAuxInt[v] == ir.VOP_GETLO || f.vAuxInt[v] == ir.VOP_GETHI) {
                let h = half(ref f, ref hs, f.vArgs[v][0], if f.vAuxInt[v] == ir.VOP_GETHI { 1 } else { 0 });
                ref f.becomeCopy(v, h);
                continue;
            }
            if op == ir.OP_STORE && f.vType[f.vArgs[v][1]] == ir.I32X8 {
                let p = f.vArgs[v][0];
                let x = f.vArgs[v][1];
                let lo = half(ref f, ref hs, x, 0);
                let hi = half(ref f, ref hs, x, 1);
                put(ref f, ref at, ref f.newValue2(ir.OP_STORE, ir.VOID, p, lo));
                let q = ptr16(ref f, ref at, p);
                put(ref f, ref at, ref f.newValue2(ir.OP_STORE, ir.VOID, q, hi));
                ref dead.push(v);
                continue;
            }
            if t != ir.I32X8 || op == ir.OP_PHI { continue; }
            ref dead.push(v);
            var lo = -1;
            var hi = -1;
            let args = f.vArgs[v].clone();
            if op == ir.OP_VBUILD {
                lo = put(ref f, ref at, ref f.newValue(ir.OP_VBUILD, ir.I32X4, [args[0], args[1], args[2], args[3]]));
                hi = put(ref f, ref at, ref f.newValue(ir.OP_VBUILD, ir.I32X4, [args[4], args[5], args[6], args[7]]));
            } else if op == ir.OP_VSPLAT {
                lo = put(ref f, ref at, ref f.newValue1(ir.OP_VSPLAT, ir.I32X4, args[0]));
                hi = lo;
            } else if op == ir.OP_UNDEF {
                lo = put(ref f, ref at, ref f.newValue0(ir.OP_UNDEF, ir.I32X4));
                hi = lo;
            } else if op == ir.OP_COPY {
                lo = half(ref f, ref hs, args[0], 0);
                hi = half(ref f, ref hs, args[0], 1);
            } else if op == ir.OP_LOAD {
                lo = put(ref f, ref at, ref f.newValue1(ir.OP_LOAD, ir.I32X4, args[0]));
                let q = ptr16(ref f, ref at, args[0]);
                hi = put(ref f, ref at, ref f.newValue1(ir.OP_LOAD, ir.I32X4, q));
            } else if op == ir.OP_SELECT {
                lo = put(ref f, ref at, ref f.newValue3(ir.OP_SELECT, ir.I32X4, args[0], half(ref f, ref hs, args[1], 0), half(ref f, ref hs, args[2], 0)));
                hi = put(ref f, ref at, ref f.newValue3(ir.OP_SELECT, ir.I32X4, args[0], half(ref f, ref hs, args[1], 1), half(ref f, ref hs, args[2], 1)));
            } else if op == ir.OP_VSHUFFLE && (f.vAuxInt[v] == ir.SHUF_LO128 || f.vAuxInt[v] == ir.SHUF_HI128) {
                // a's half and b's
                let h = if f.vAuxInt[v] == ir.SHUF_HI128 { 1 } else { 0 };
                lo = half(ref f, ref hs, args[0], h);
                hi = half(ref f, ref hs, args[1], h);
            } else if op == ir.OP_VOP && (f.vAuxInt[v] == ir.VOP_SETLO || f.vAuxInt[v] == ir.VOP_SETHI || f.vAuxInt[v] == ir.VOP_JOIN) {
                let k = f.vAuxInt[v];
                if k == ir.VOP_JOIN {
                    lo = args[0];
                    hi = args[1];
                } else if k == ir.VOP_SETLO {
                    lo = args[1];
                    hi = half(ref f, ref hs, args[0], 1);
                } else {
                    lo = half(ref f, ref hs, args[0], 0);
                    hi = args[1];
                }
            } else if op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_ASHR) || op == ir.OP_VSHUFFLE || op == ir.OP_VOP {
                // the same operation on each half; a scalar operand (a
                // shift's amount) goes to both
                var hv = List<int>();
                for h in 0..2 {
                    var as = List<int>();
                    for a in args { ref as.push(if f.vType[a] == ir.I32X8 { half(ref f, ref hs, a, h) } else { a }); }
                    let x = put(ref f, ref at, ref f.newValue(op, ir.I32X4, as));
                    f.vAuxInt[x] = f.vAuxInt[v];
                    ref hv.push(x);
                }
                lo = hv[0];
                hi = hv[1];
            } else {
                panic("halve: {f.name}: v{v} {ir.opName(op)} of i32x8");
            }
            hs.lo[v] = lo;
            hs.hi[v] = hi;
        }
    }
    for p in phis {
        let args = f.vArgs[p].clone();
        for a in args {
            ref f.addArg(hs.lo[p], half(ref f, ref hs, a, 0));
            ref f.addArg(hs.hi[p], half(ref f, ref hs, a, 1));
        }
        ref dead.push(p);
    }
    for v in dead {
        ref f.resetArgs(v);
        f.vBlock[v] = -1;
    }
    for b in f.blocks {
        let vs = f.bValues[b];
        var out = List<int>.withCapacity(vs.len());
        for v in vs {
            if f.vBlock[v] == b { ref out.push(v); }
        }
        f.bValues[b] = out;
    }
    dropDead(ref f);
}

// dropDead removes the vector values nothing uses any more, such as the
// half of a value only its other half was taken of (a gethi's lo), and
// what only they used.
fn dropDead(ref ir.Func f) {
    ref f.computeUses();
    var changed = true;
    while changed {
        changed = false;
        for b in f.blocks {
            let vs = f.bValues[b];
            for v in vs {
                let op = f.vOp[v];
                if f.vUses[v] != 0 || !ir.isVec(f.vType[v]) || op == ir.OP_PARAM || (!eval.isPure(op) && op != ir.OP_PHI) { continue; }
                ref f.removeValue(b, v);
                changed = true;
            }
        }
    }
}
