// scalarize: splits vector values (F32X2, F32X4, F64X2, I32X4, I32X8) into
// one scalar per lane: the legalization of a backend without SIMD lowering
// (arm64), and of I32X8 for the interpreter.
// A vector load or store becomes one per lane at consecutive offsets, a
// lane-wise op one op per lane, a phi or select one per lane; VBuild and
// VSplat are their scalars and VExtract a copy of its lane. The result
// computes exactly what the vector code did.

import util;
import mir.ir;
import mir.analysis;

// scalarizeModule scalarizes every function that has vector values.
fn scalarizeModule(ref ir.Module m) {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].linkage != ir.LINK_IMPORT && hasVectors(m.funcs[i]) { scalarize(ref m.funcs[i]); }
        i += 1;
    }
}

fn hasVectors(view ir.Func f) : bool { hasVecOf(f, false) }

// scalarizeWide scalarizes every function that has I32X8 values (the
// interpreter keeps the 16-byte vectors).
fn scalarizeWide(ref ir.Module m) {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].linkage != ir.LINK_IMPORT && hasVecOf(m.funcs[i], true) { scalarize(ref m.funcs[i]); }
        i += 1;
    }
}

// hasVecOf reports whether f has vector values (only I32X8 ones if wide).
fn hasVecOf(view ir.Func f, bool wide) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            let t = f.vType[v];
            if ir.isVec(t) && (!wide || t == ir.I32X8) { return true; }
        }
    }
    false
}

// Lanes holds the scalars of each vector value: lanes(v) are
// vals[start[v] ..< start[v] + n].
struct Lanes {
    List<int> start;
    List<int> vals;
}

fn laneOf(ref ir.Func f, ref Lanes ls, int v, int i) : int {
    if ls.start[v] < 0 {
        // not reached in dominance order (an unreachable block): undefined
        ls.start[v] = ls.vals.len();
        var k = 0;
        while k < ir.lanes(f.vType[v]) {
            let u = ref f.newValue0(ir.OP_UNDEF, ir.elemType(f.vType[v]));
            let e = f.entry();
            ref f.insertAt(e, f.numPhis(e), u);
            ref ls.vals.push(u);
            k += 1;
        }
    }
    ls.vals[ls.start[v] + i]
}

fn scalarize(ref ir.Func f) {
    let n0 = f.numValues();
    var ls = Lanes { start: util.ints(n0, -1), vals: List<int>() };
    // lane phis first: phi arguments may come from later blocks
    var phis = List<int>();
    var bs = analysis.rpo(f);
    var seen = util.bools(f.numBlocks(), false);
    for b in bs { seen[b] = true; }
    for b in f.blocks {
        if !seen[b] { ref bs.push(b); }
    }
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_PHI || !ir.isVec(f.vType[v]) { continue; }
            ref phis.push(v);
            ls.start[v] = ls.vals.len();
            var k = 0;
            var at = f.index(v) + 1;
            while k < ir.lanes(f.vType[v]) {
                let p = ref f.newValue0(ir.OP_PHI, ir.elemType(f.vType[v]));
                f.vPos[p] = f.vPos[v];
                ref f.insertAt(b, at, p);
                ref ls.vals.push(p);
                at += 1;
                k += 1;
            }
        }
    }
    var dead = List<int>();
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if v >= n0 { continue; }
            let op = f.vOp[v];
            let t = f.vType[v];
            if op == ir.OP_VEXTRACT {
                let l = laneOf(ref f, ref ls, f.vArgs[v][0], f.vAuxInt[v]);
                ref f.becomeCopy(v, l);
                continue;
            }
            if op == ir.OP_STORE && ir.isVec(f.vType[f.vArgs[v][1]]) {
                let x = f.vArgs[v][1];
                let xt = f.vType[x];
                var after = v;
                var k = 0;
                while k < ir.lanes(xt) {
                    let p = lanePtr(ref f, ref after, f.vArgs[v][0], k * ir.size(ir.elemType(xt)), f.vPos[v]);
                    let s = ref f.newValue2(ir.OP_STORE, ir.VOID, p, laneOf(ref f, ref ls, x, k));
                    f.vPos[s] = f.vPos[v];
                    place(ref f, ref after, s);
                    k += 1;
                }
                ref dead.push(v);
                continue;
            }
            if !ir.isVec(t) || op == ir.OP_PHI { continue; }
            ref dead.push(v);
            let et = ir.elemType(t);
            let n = ir.lanes(t);
            var lv = List<int>();
            var after = v;
            var k = 0;
            while k < n {
                var l = -1;
                if op == ir.OP_VBUILD {
                    l = f.vArgs[v][k];
                } else if op == ir.OP_VSPLAT {
                    l = f.vArgs[v][0];
                } else if op == ir.OP_COPY {
                    l = laneOf(ref f, ref ls, f.vArgs[v][0], k);
                } else if op == ir.OP_UNDEF {
                    l = ref f.newValue0(ir.OP_UNDEF, et);
                } else if op == ir.OP_LOAD {
                    let p = lanePtr(ref f, ref after, f.vArgs[v][0], k * ir.size(et), f.vPos[v]);
                    l = ref f.newValue1(ir.OP_LOAD, et, p);
                } else if op == ir.OP_SELECT {
                    l = ref f.newValue3(ir.OP_SELECT, et, f.vArgs[v][0], laneOf(ref f, ref ls, f.vArgs[v][1], k), laneOf(ref f, ref ls, f.vArgs[v][2], k));
                } else if (op >= ir.OP_FADD && op <= ir.OP_FMAX) || op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_XOR) {
                    var args = List<int>();
                    for a in f.vArgs[v].clone() { ref args.push(laneOf(ref f, ref ls, a, k)); }
                    l = ref f.newValue(op, et, args);
                } else if op >= ir.OP_SHL && op <= ir.OP_ASHR {
                    // every lane shifts by the scalar amount
                    l = ref f.newValue2(op, et, laneOf(ref f, ref ls, f.vArgs[v][0], k), f.vArgs[v][1]);
                } else if op == ir.OP_VSHUFFLE {
                    let s = ir.shuffleSrc(t, f.vAuxInt[v], k);
                    l = laneOf(ref f, ref ls, f.vArgs[v][if s < n { 0 } else { 1 }], s % n);
                } else {
                    panic("scalarize: {f.name}: v{v} {ir.opName(op)} of {ir.typeName(t)}");
                }
                if f.vBlock[l] < 0 && l >= n0 {
                    f.vPos[l] = f.vPos[v];
                    place(ref f, ref after, l);
                }
                ref lv.push(l);
                k += 1;
            }
            ls.start[v] = ls.vals.len();
            for l in lv { ref ls.vals.push(l); }
        }
    }
    for p in phis {
        var k = 0;
        while k < ir.lanes(f.vType[p]) {
            let lp = ls.vals[ls.start[p] + k];
            for a in f.vArgs[p].clone() { ref f.addArg(lp, laneOf(ref f, ref ls, a, k)); }
            k += 1;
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
}

// lanePtr is p advanced by off bytes: a PtrAdd placed after value after
// (which it then becomes), unless off is 0.
fn lanePtr(ref ir.Func f, ref int after, int p, int off, int pos) : int {
    if off == 0 { return p; }
    let k = ref f.constIntValue(ir.I64, off);
    let q = ref f.newValue2(ir.OP_PTRADD, ir.PTR, p, k);
    f.vPos[q] = pos;
    place(ref f, ref after, q);
    q
}

// place inserts x right after value after, which x then becomes.
fn place(ref ir.Func f, ref int after, int x) {
    ref f.insertAt(f.vBlock[after], f.index(after) + 1, x);
    after = x;
}
