// scalarize: splits vector values (F32X2, F32X4, F64X2, I32X4, I32X8) into
// one scalar per lane: the legalization of a function a backend's SIMD
// lowering doesn't cover (arm64_simd.lowerable), and of I32X8 and VOp for
// the interpreter.
// A vector load or store becomes one per lane at consecutive offsets, a
// lane-wise op one op per lane, a phi or select one per lane; VBuild and
// VSplat are their scalars and VExtract a copy of its lane. A VOp, whose
// lanes may be 8 or 16 bits, becomes i32 arithmetic on the 32-bit words
// that hold them (vopWords), or with 64-bit lanes i64 arithmetic on pairs
// of words. The result computes exactly what the vector code did.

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

// scalarizeWide scalarizes every function that has I32X8 values or VOps
// (the interpreter keeps the other 16-byte vectors).
fn scalarizeWide(ref ir.Module m) {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].linkage != ir.LINK_IMPORT && hasVecOf(m.funcs[i], true) { scalarize(ref m.funcs[i]); }
        i += 1;
    }
}

// hasVecOf reports whether f has vector values (only I32X8 ones and VOps
// if wide).
fn hasVecOf(view ir.Func f, bool wide) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            let t = f.vType[v];
            if (ir.isVec(t) && (!wide || t == ir.I32X8)) || f.vOp[v] == ir.OP_VOP { return true; }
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
            if op == ir.OP_VOP && f.vAuxInt[v] == ir.VOP_TO64 {
                // the i64 of the low two words, computed before v (which
                // becomes a copy of it)
                let x = f.vArgs[v][0];
                let w0 = laneOf(ref f, ref ls, x, 0);
                let w1 = laneOf(ref f, ref ls, x, 1);
                let k = ref f.constIntValue(ir.I64, 32);
                let lo = before(ref f, v, ref f.newValue1(ir.OP_ZEXT, ir.I64, w0));
                let hi = before(ref f, v, ref f.newValue1(ir.OP_ZEXT, ir.I64, w1));
                let sh = before(ref f, v, ref f.newValue2(ir.OP_SHL, ir.I64, hi, k));
                let w = before(ref f, v, ref f.newValue2(ir.OP_OR, ir.I64, lo, sh));
                ref f.becomeCopy(v, w);
                continue;
            }
            if !ir.isVec(t) || op == ir.OP_PHI { continue; }
            ref dead.push(v);
            if op == ir.OP_VOP {
                var b = Bld { after: v, pos: f.vPos[v] };
                let ws = vopWords(ref f, ref ls, ref b, v);
                ls.start[v] = ls.vals.len();
                for w in ws { ref ls.vals.push(w); }
                continue;
            }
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
                } else if op == ir.OP_BITCAST {
                    l = ref f.newValue1(ir.OP_BITCAST, et, laneOf(ref f, ref ls, f.vArgs[v][0], k));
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

// before inserts x right before value v (after what was inserted before
// it already).
fn before(ref ir.Func f, int v, int x) : int {
    f.vPos[x] = f.vPos[v];
    ref f.insertAt(f.vBlock[v], f.index(v), x);
    x
}

// place inserts x right after value after, which x then becomes.
fn place(ref ir.Func f, ref int after, int x) {
    ref f.insertAt(f.vBlock[after], f.index(after) + 1, x);
    after = x;
}

// ---------------------------------------------------------------- VOp

// Bld places the scalar values a VOp becomes, in order after the VOp.
struct Bld {
    int after;
    int pos;
}

fn put(ref ir.Func f, ref Bld b, int x) : int {
    f.vPos[x] = b.pos;
    place(ref f, ref b.after, x);
    x
}

fn op2(ref ir.Func f, ref Bld b, int op, int x, int y) : int { put(ref f, ref b, ref f.newValue2(op, ir.I32, x, y)) }

fn k32(ref ir.Func f, int x) : int { ref f.constIntValue(ir.I32, x) }

// cmpSel is x if the i32s cx and cy compare by pred, else y.
fn cmpSel(ref ir.Func f, ref Bld b, int pred, int cx, int cy, int x, int y) : int {
    let c = ref f.newValue2(ir.OP_ICMP, ir.I1, cx, cy);
    f.vAuxInt[c] = pred;
    put(ref f, ref b, c);
    put(ref f, ref b, ref f.newValue3(ir.OP_SELECT, ir.I32, c, x, y))
}

// laneGet is lane j (of w bits) of the 32-bit words ws, zero- or
// sign-extended to an i32.
fn laneGet(ref ir.Func f, ref Bld b, view List<int> ws, int w, int j, bool signed) : int {
    let per = 32 / w;
    let word = ws[j / per];
    if w == 32 { return word; }
    let s = (j % per) * w;
    if signed {
        if s + w == 32 { return op2(ref f, ref b, ir.OP_ASHR, word, k32(ref f, s)); }
        let up = op2(ref f, ref b, ir.OP_SHL, word, k32(ref f, 32 - s - w));
        return op2(ref f, ref b, ir.OP_ASHR, up, k32(ref f, 32 - w));
    }
    let x = if s == 0 { word } else { op2(ref f, ref b, ir.OP_LSHR, word, k32(ref f, s)) };
    if s + w == 32 { return x; }
    op2(ref f, ref b, ir.OP_AND, x, k32(ref f, (1 << w) - 1))
}

// lanesPut packs i32 lanes of w bits (their low w bits) into 32-bit words.
fn lanesPut(ref ir.Func f, ref Bld b, view List<int> ls, int w) : List<int> {
    var out = List<int>();
    let per = 32 / w;
    var i = 0;
    while i < ls.len() {
        if w == 32 {
            ref out.push(ls[i]);
            i += 1;
            continue;
        }
        var word = -1;
        var k = 0;
        while k < per {
            var x = ls[i + k];
            let s = k * w;
            if s + w < 32 { x = op2(ref f, ref b, ir.OP_AND, x, k32(ref f, (1 << w) - 1)); }
            if s > 0 { x = op2(ref f, ref b, ir.OP_SHL, x, k32(ref f, s)); }
            word = if word < 0 { x } else { op2(ref f, ref b, ir.OP_OR, word, x) };
            k += 1;
        }
        ref out.push(word);
        i += per;
    }
    out
}

// clampS is x clamped to lo..hi (signed).
fn clampS(ref ir.Func f, ref Bld b, int x, int lo, int hi) : int {
    let kl = k32(ref f, lo);
    let kh = k32(ref f, hi);
    let y = cmpSel(ref f, ref b, ir.PRED_SLT, x, kl, kl, x);
    cmpSel(ref f, ref b, ir.PRED_SGT, y, kh, kh, y)
}

fn absS(ref ir.Func f, ref Bld b, int x) : int {
    let z = k32(ref f, 0);
    let n = op2(ref f, ref b, ir.OP_SUB, z, x);
    cmpSel(ref f, ref b, ir.PRED_SLT, x, z, n, x)
}

// vopWords computes the 32-bit words of VOp v from its operands' words
// (ls), 128 bits at a time.
fn vopWords(ref ir.Func f, ref Lanes ls, ref Bld b, int v) : List<int> {
    let k = f.vAuxInt[v];
    let t = f.vType[v];
    let x = f.vArgs[v][0];
    if k == ir.VOP_FROM64 {
        // the i64's halves, then zeros
        let lo = put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, x));
        let sh = put(ref f, ref b, ref f.newValue2(ir.OP_LSHR, ir.I64, x, ref f.constIntValue(ir.I64, 32)));
        let hi = put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, sh));
        let z = k32(ref f, 0);
        var out = List<int>();
        for w in [lo, hi, z, z] { ref out.push(w); }
        return out;
    }
    var aw = List<int>();
    var i = 0;
    while i < ir.lanes(f.vType[x]) {
        ref aw.push(laneOf(ref f, ref ls, x, i));
        i += 1;
    }
    if k == ir.VOP_GETLO || k == ir.VOP_GETHI {
        let off = if k == ir.VOP_GETHI { 4 } else { 0 };
        var out = List<int>();
        for j in 0..4 { ref out.push(aw[off + j]); }
        return out;
    }
    if ir.vopByteShift(k) {
        // each 128 bits' bytes moved by the constant count
        let n = ir.vopByteCount(f, v);
        if n < 0 { panic("scalarize: {f.name}: v{v}: {ir.vopName(k)} by a variable"); }
        var out = List<int>();
        var h = 0;
        while 4 * h < ir.lanes(t) {
            var a = List<int>();
            for j in 0..4 { ref a.push(aw[4 * h + j]); }
            var bs = List<int>();
            for j in 0..16 {
                let src = if k == ir.VOP_SHRBYTES { j + n } else { j - n };
                ref bs.push(if src >= 0 && src < 16 { laneGet(ref f, ref b, a, 8, src, false) } else { k32(ref f, 0) });
            }
            for w in lanesPut(ref f, ref b, bs, 8) { ref out.push(w); }
            h += 1;
        }
        return out;
    }
    if ir.vopAes(k) {
        var bw2 = List<int>();
        if k != ir.VOP_AESMC {
            for q in 0..4 { ref bw2.push(laneOf(ref f, ref ls, f.vArgs[v][1], q)); }
        }
        return aesBlock(ref f, ref b, k, aw, bw2);
    }
    if k == ir.VOP_CLMULLO || k == ir.VOP_CLMULHI {
        var bw2 = List<int>();
        for q in 0..4 { ref bw2.push(laneOf(ref f, ref ls, f.vArgs[v][1], q)); }
        let off = if k == ir.VOP_CLMULHI { 2 } else { 0 };
        return clmul64(ref f, ref b, aw[off], aw[off + 1], bw2[off], bw2[off + 1]);
    }
    if k == ir.VOP_ALIGNR || ir.vopSha(k) {
        var ops = List<List<int>>();
        ref ops.push(aw);
        let vecs = if k == ir.VOP_ALIGNR { 2 } else { ir.vopArgs(k) };
        for j in 1..vecs {
            let y = f.vArgs[v][j];
            var yw = List<int>();
            for q in 0..4 { ref yw.push(laneOf(ref f, ref ls, y, q)); }
            ref ops.push(yw);
        }
        if k == ir.VOP_ALIGNR {
            // bytes n.. of b (low) then a (high)
            let n = ir.vopByteCount(f, v);
            if n < 0 { panic("scalarize: {f.name}: v{v}: alignr by a variable"); }
            var bs = List<int>();
            for j in 0..16 {
                let src = j + n;
                ref bs.push(if src < 16 { laneGet(ref f, ref b, ops[1], 8, src, false) } else if src < 32 { laneGet(ref f, ref b, ops[0], 8, src - 16, false) } else { k32(ref f, 0) });
            }
            return lanesPut(ref f, ref b, bs, 8);
        }
        return shaBlock(ref f, ref b, k, ops);
    }
    var bw = List<int>();
    var amt = -1;
    if ir.vopArgs(k) == 2 {
        let y = f.vArgs[v][1];
        if ir.vopShift(k) {
            amt = put(ref f, ref b, ref f.newValue2(ir.OP_AND, f.vType[y], y, ref f.constIntValue(f.vType[y], ir.vopShiftMask(k))));
        } else {
            i = 0;
            while i < ir.lanes(f.vType[y]) {
                ref bw.push(laneOf(ref f, ref ls, y, i));
                i += 1;
            }
        }
    }
    if k == ir.VOP_JOIN {
        var out = aw.clone();
        for w in bw { ref out.push(w); }
        return out;
    }
    if k == ir.VOP_SETLO || k == ir.VOP_SETHI {
        var out = aw.clone();
        let off = if k == ir.VOP_SETHI { 4 } else { 0 };
        for j in 0..4 { out[off + j] = bw[j]; }
        return out;
    }
    var out = List<int>();
    var h = 0;
    while 4 * h < ir.lanes(t) {
        var a = List<int>();
        var c = List<int>();
        for j in 0..4 {
            ref a.push(aw[4 * h + j]);
            if bw.len() > 0 { ref c.push(bw[4 * h + j]); }
        }
        for w in vopBlock(ref f, ref b, k, a, c, amt) { ref out.push(w); }
        h += 1;
    }
    out
}

// clmul64 computes the four words of the carry-less product of the i64s
// (alo, ahi) and (blo, bhi): for each bit i of b set, a << i xored in,
// as 128 bits in two i64s.
fn clmul64(ref ir.Func f, ref Bld b, int alo, int ahi, int blo, int bhi) : List<int> {
    let k32w = ref f.constIntValue(ir.I64, 32);
    let x = word64(ref f, ref b, alo, ahi, k32w);
    let y = word64(ref f, ref b, blo, bhi, k32w);
    let one = ref f.constIntValue(ir.I64, 1);
    let zero = ref f.constIntValue(ir.I64, 0);
    var lo = zero;
    var hi = zero;
    for i in 0..64 {
        // mask: all ones where y's bit i is set
        let bit = put(ref f, ref b, ref f.newValue2(ir.OP_AND, ir.I64, put(ref f, ref b, ref f.newValue2(ir.OP_LSHR, ir.I64, y, ref f.constIntValue(ir.I64, i))), one));
        let mask = put(ref f, ref b, ref f.newValue2(ir.OP_SUB, ir.I64, zero, bit));
        let l = put(ref f, ref b, ref f.newValue2(ir.OP_SHL, ir.I64, x, ref f.constIntValue(ir.I64, i)));
        lo = put(ref f, ref b, ref f.newValue2(ir.OP_XOR, ir.I64, lo, put(ref f, ref b, ref f.newValue2(ir.OP_AND, ir.I64, l, mask))));
        if i > 0 {
            let h = put(ref f, ref b, ref f.newValue2(ir.OP_LSHR, ir.I64, x, ref f.constIntValue(ir.I64, 64 - i)));
            hi = put(ref f, ref b, ref f.newValue2(ir.OP_XOR, ir.I64, hi, put(ref f, ref b, ref f.newValue2(ir.OP_AND, ir.I64, h, mask))));
        }
    }
    var out = List<int>();
    for w in [lo, hi] {
        ref out.push(put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, w)));
        ref out.push(put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, put(ref f, ref b, ref f.newValue2(ir.OP_LSHR, ir.I64, w, k32w)))));
    }
    out
}

// sboxGates is the AES S-box as Boyar and Peralta's circuit (std.crypto's
// aesSbox): gate g computes value 8 + g from values a and b as a ^ b (0),
// a & b (1) or a ^ ~b (2), three numbers per gate; values 0..7 are the
// input byte's bits 7..0, and sboxOut the values of the output's.
fn sboxGates() : List<int> {
    [
        0, 3, 5, 0, 0, 6, 0, 0, 3, 0, 0, 5, 0, 1, 2, 0, 12, 7, 0, 13, 3, 0, 9, 8, 0, 13, 0, 0, 13, 6,
        0, 17, 11, 0, 4, 15, 0, 19, 5, 0, 19, 1, 0, 20, 7, 0, 20, 12, 0, 21, 10, 0, 7, 24, 0, 23, 24, 0, 23, 11,
        0, 12, 24, 0, 9, 28, 0, 0, 28, 1, 15, 20, 1, 18, 22, 0, 32, 31, 1, 14, 7, 0, 34, 31, 1, 9, 28, 1, 17, 13,
        0, 37, 36, 1, 16, 25, 0, 39, 36, 1, 10, 24, 1, 8, 26, 0, 42, 41, 1, 11, 23, 0, 44, 41, 0, 33, 43, 0, 35, 45,
        0, 38, 43, 0, 40, 45, 0, 46, 21, 0, 47, 27, 0, 48, 29, 0, 49, 30, 0, 50, 51, 1, 50, 52, 0, 53, 55, 1, 54, 56,
        0, 57, 51, 0, 52, 53, 0, 51, 55, 1, 60, 59, 0, 61, 53, 0, 52, 62, 0, 56, 62, 1, 53, 64, 0, 65, 63, 0, 56, 65,
        1, 58, 67, 0, 54, 68, 0, 69, 66, 0, 58, 62, 0, 58, 69, 0, 62, 66, 0, 71, 70, 1, 73, 20, 1, 66, 22, 1, 62, 7,
        1, 72, 28, 1, 69, 13, 1, 58, 25, 1, 71, 24, 1, 74, 26, 1, 70, 23, 1, 73, 15, 1, 66, 18, 1, 62, 14, 1, 72, 9,
        1, 69, 17, 1, 58, 16, 1, 71, 10, 1, 74, 8, 1, 70, 11, 0, 90, 91, 0, 85, 86, 0, 80, 88, 0, 84, 85, 0, 77, 87,
        0, 77, 80, 0, 82, 83, 0, 75, 78, 0, 81, 82, 0, 91, 92, 0, 87, 95, 0, 97, 100, 0, 79, 93, 0, 78, 101, 0, 93, 104,
        0, 89, 104, 0, 99, 105, 0, 96, 105, 0, 79, 106, 0, 108, 109, 0, 76, 110, 0, 106, 110, 2, 103, 109, 2, 95, 107, 0, 111, 112,
        0, 100, 113, 0, 98, 113, 0, 94, 112, 2, 111, 118, 2, 102, 117
    ]
}

fn sboxOut() : List<int> { [114, 121, 122, 118, 119, 120, 115, 116] }

// subWord applies the AES S-box to the four bytes of the i32 w: each bit
// of the bytes gathered into its own word (bit 0 of each byte), the
// circuit run on the four bytes at once, and the bits put back.
fn subWord(ref ir.Func f, ref Bld b, int w) : int {
    let ones = k32(ref f, 0x01010101);
    var vals = List<int>();
    for i in 0..8 {
        let sh = 7 - i;
        ref vals.push(op2(ref f, ref b, ir.OP_AND, if sh == 0 { w } else { op2(ref f, ref b, ir.OP_LSHR, w, k32(ref f, sh)) }, ones));
    }
    let gs = sboxGates();
    var g = 0;
    while g < gs.len() {
        let x = vals[gs[g + 1]];
        let y = vals[gs[g + 2]];
        let kind = gs[g];
        let r = if kind == 1 { op2(ref f, ref b, ir.OP_AND, x, y) } else if kind == 0 { op2(ref f, ref b, ir.OP_XOR, x, y) } else { op2(ref f, ref b, ir.OP_XOR, x, op2(ref f, ref b, ir.OP_XOR, y, k32(ref f, -1))) };
        ref vals.push(r);
        g += 3;
    }
    var out = -1;
    for i, o in sboxOut() {
        var bit = op2(ref f, ref b, ir.OP_AND, vals[o], ones);
        let sh = 7 - i;
        if sh > 0 { bit = op2(ref f, ref b, ir.OP_SHL, bit, k32(ref f, sh)); }
        out = if out < 0 { bit } else { op2(ref f, ref b, ir.OP_OR, out, bit) };
    }
    out
}

// mixWord is AES's MixColumns of the column w (byte r of the i32 row r):
// 2a_r ^ 3a_(r+1) ^ a_(r+2) ^ a_(r+3), with t = 2w per byte (xtime).
fn mixWord(ref ir.Func f, ref Bld b, int w) : int {
    let lo = op2(ref f, ref b, ir.OP_SHL, op2(ref f, ref b, ir.OP_AND, w, k32(ref f, 0x7f7f7f7f)), k32(ref f, 1));
    let hi = op2(ref f, ref b, ir.OP_AND, op2(ref f, ref b, ir.OP_LSHR, w, k32(ref f, 7)), k32(ref f, 0x01010101));
    let t = op2(ref f, ref b, ir.OP_XOR, lo, op2(ref f, ref b, ir.OP_MUL, hi, k32(ref f, 0x1b)));
    let wt = op2(ref f, ref b, ir.OP_XOR, w, t);
    xor3(ref f, ref b, op2(ref f, ref b, ir.OP_XOR, t, rotr32(ref f, ref b, wt, 8)), rotr32(ref f, ref b, w, 16), rotr32(ref f, ref b, w, 24))
}

// aesBlock computes the four words of an AES VOp (aesenc, aesenclast,
// aese, aesmc) from its operands' words, as Intel's SDM and Arm's ARM
// define the instructions: byte 4c + r of the state is row r of column c.
fn aesBlock(ref ir.Func f, ref Bld b, int k, view List<int> a, view List<int> c) : List<int> {
    var st = a.clone();
    if k == ir.VOP_AESE {
        for j in 0..4 { st[j] = op2(ref f, ref b, ir.OP_XOR, st[j], c[j]); }
    }
    if k != ir.VOP_AESMC {
        // ShiftRows: row r of column j from column j + r
        var bs = List<int>();
        for j in 0..16 {
            let r = j % 4;
            let col = (j / 4 + r) % 4;
            ref bs.push(laneGet(ref f, ref b, st, 8, col * 4 + r, false));
        }
        st = lanesPut(ref f, ref b, bs, 8);
        for j in 0..4 { st[j] = subWord(ref f, ref b, st[j]); }
    }
    if k == ir.VOP_AESENC || k == ir.VOP_AESMC {
        for j in 0..4 { st[j] = mixWord(ref f, ref b, st[j]); }
    }
    if k == ir.VOP_AESENC || k == ir.VOP_AESENCLAST {
        for j in 0..4 { st[j] = op2(ref f, ref b, ir.OP_XOR, st[j], c[j]); }
    }
    st
}

// rotr32 is x rotated right by n (0 < n < 32).
fn rotr32(ref ir.Func f, ref Bld b, int x, int n) : int {
    op2(ref f, ref b, ir.OP_OR, op2(ref f, ref b, ir.OP_LSHR, x, k32(ref f, n)), op2(ref f, ref b, ir.OP_SHL, x, k32(ref f, 32 - n)))
}

// xor3 is x ^ y ^ z.
fn xor3(ref ir.Func f, ref Bld b, int x, int y, int z) : int { op2(ref f, ref b, ir.OP_XOR, op2(ref f, ref b, ir.OP_XOR, x, y), z) }

fn add32(ref ir.Func f, ref Bld b, int x, int y) : int { op2(ref f, ref b, ir.OP_ADD, x, y) }

// SHA-256's functions (FIPS 180-4 section 4.1.2): the message
// schedule's small sigmas, the rounds' big ones, Ch and Maj.
fn shaS0(ref ir.Func f, ref Bld b, int x) : int { xor3(ref f, ref b, rotr32(ref f, ref b, x, 7), rotr32(ref f, ref b, x, 18), op2(ref f, ref b, ir.OP_LSHR, x, k32(ref f, 3))) }
fn shaS1(ref ir.Func f, ref Bld b, int x) : int { xor3(ref f, ref b, rotr32(ref f, ref b, x, 17), rotr32(ref f, ref b, x, 19), op2(ref f, ref b, ir.OP_LSHR, x, k32(ref f, 10))) }
fn shaB0(ref ir.Func f, ref Bld b, int x) : int { xor3(ref f, ref b, rotr32(ref f, ref b, x, 2), rotr32(ref f, ref b, x, 13), rotr32(ref f, ref b, x, 22)) }
fn shaB1(ref ir.Func f, ref Bld b, int x) : int { xor3(ref f, ref b, rotr32(ref f, ref b, x, 6), rotr32(ref f, ref b, x, 11), rotr32(ref f, ref b, x, 25)) }

fn shaCh(ref ir.Func f, ref Bld b, int x, int y, int z) : int {
    op2(ref f, ref b, ir.OP_XOR, z, op2(ref f, ref b, ir.OP_AND, x, op2(ref f, ref b, ir.OP_XOR, y, z)))
}

fn shaMaj(ref ir.Func f, ref Bld b, int x, int y, int z) : int {
    op2(ref f, ref b, ir.OP_OR, op2(ref f, ref b, ir.OP_AND, x, y), op2(ref f, ref b, ir.OP_AND, z, op2(ref f, ref b, ir.OP_OR, x, y)))
}

// shaBlock computes the four words of a SHA-256 VOp from its operands'
// words, as Intel's SDM (sha256rnds2, sha256msg1, sha256msg2) and Arm's
// ARM (SHA256hash, sha256su0, sha256su1) define the instructions.
fn shaBlock(ref ir.Func f, ref Bld b, int k, view List<List<int>> o) : List<int> {
    var out = List<int>();
    if k == ir.VOP_SHA256RNDS2 {
        // a = (h, g, d, c), b = (f, e, b, a), wk's lanes 0 and 1
        var va = o[1][3];
        var vb = o[1][2];
        var vc = o[0][3];
        var vd = o[0][2];
        var ve = o[1][1];
        var vf = o[1][0];
        var vg = o[0][1];
        var vh = o[0][0];
        for i in 0..2 {
            let t1 = add32(ref f, ref b, add32(ref f, ref b, add32(ref f, ref b, shaCh(ref f, ref b, ve, vf, vg), shaB1(ref f, ref b, ve)), o[2][i]), vh);
            let t2 = add32(ref f, ref b, shaMaj(ref f, ref b, va, vb, vc), shaB0(ref f, ref b, va));
            vh = vg;
            vg = vf;
            vf = ve;
            ve = add32(ref f, ref b, t1, vd);
            vd = vc;
            vc = vb;
            vb = va;
            va = add32(ref f, ref b, t1, t2);
        }
        for w in [vf, ve, vb, va] { ref out.push(w); }
        return out;
    }
    if k == ir.VOP_SHA256MSG1 || k == ir.VOP_SHA256SU0 {
        // w[i] + sigma0(w[i + 1]), the fifth word b's lane 0
        for i in 0..4 {
            let nx = if i < 3 { o[0][i + 1] } else { o[1][0] };
            ref out.push(add32(ref f, ref b, o[0][i], shaS0(ref f, ref b, nx)));
        }
        return out;
    }
    if k == ir.VOP_SHA256MSG2 {
        // w16 = a0 + sigma1(w14), w17 = a1 + sigma1(w15), then on the new ones
        let w16 = add32(ref f, ref b, o[0][0], shaS1(ref f, ref b, o[1][2]));
        let w17 = add32(ref f, ref b, o[0][1], shaS1(ref f, ref b, o[1][3]));
        let w18 = add32(ref f, ref b, o[0][2], shaS1(ref f, ref b, w16));
        let w19 = add32(ref f, ref b, o[0][3], shaS1(ref f, ref b, w17));
        for w in [w16, w17, w18, w19] { ref out.push(w); }
        return out;
    }
    if k == ir.VOP_SHA256SU1 {
        // t0 = (b1, b2, b3, c0); r[e] = a[e] + t0[e] + sigma1 of c2, c3,
        // then of r0, r1
        let r0 = add32(ref f, ref b, add32(ref f, ref b, o[0][0], o[1][1]), shaS1(ref f, ref b, o[2][2]));
        let r1 = add32(ref f, ref b, add32(ref f, ref b, o[0][1], o[1][2]), shaS1(ref f, ref b, o[2][3]));
        let r2 = add32(ref f, ref b, add32(ref f, ref b, o[0][2], o[1][3]), shaS1(ref f, ref b, r0));
        let r3 = add32(ref f, ref b, add32(ref f, ref b, o[0][3], o[2][0]), shaS1(ref f, ref b, r1));
        for w in [r0, r1, r2, r3] { ref out.push(w); }
        return out;
    }
    // sha256h (x = a: abcd, y = b: efgh) and sha256h2 (x = b, y = a): four
    // rounds with wk's lanes, the 256 bits y:x rotated by a word each
    let h2 = k == ir.VOP_SHA256H2;
    var x = (if h2 { o[1] } else { o[0] }).clone();
    var y = (if h2 { o[0] } else { o[1] }).clone();
    for e in 0..4 {
        let chs = shaCh(ref f, ref b, y[0], y[1], y[2]);
        let maj = shaMaj(ref f, ref b, x[0], x[1], x[2]);
        let t = add32(ref f, ref b, add32(ref f, ref b, add32(ref f, ref b, y[3], shaB1(ref f, ref b, y[0])), chs), o[2][e]);
        let x3 = add32(ref f, ref b, t, x[3]);
        let y3 = add32(ref f, ref b, add32(ref f, ref b, t, shaB0(ref f, ref b, x[0])), maj);
        // rotate y:x left by 32 bits: x = (y3, x0, x1, x2), y = (x3, y0, y1, y2)
        let nx = [y3, x[0], x[1], x[2]];
        let ny = [x3, y[0], y[1], y[2]];
        for q in 0..4 {
            x[q] = nx[q];
            y[q] = ny[q];
        }
    }
    if h2 { y } else { x }
}

// vop64 computes 128 bits (four words) of the 64-bit-lane VOp kind k: each
// lane is the i64 of a word pair, low word first, worked on as one.
fn vop64(ref ir.Func f, ref Bld b, int k, view List<int> a, view List<int> c, int amt) : List<int> {
    var out = List<int>();
    let k32w = ref f.constIntValue(ir.I64, 32);
    for j in 0..2 {
        var r = -1;
        if k == ir.VOP_MULU32 {
            let x = put(ref f, ref b, ref f.newValue1(ir.OP_ZEXT, ir.I64, a[2 * j]));
            let y = put(ref f, ref b, ref f.newValue1(ir.OP_ZEXT, ir.I64, c[2 * j]));
            r = put(ref f, ref b, ref f.newValue2(ir.OP_MUL, ir.I64, x, y));
        } else {
            let x = word64(ref f, ref b, a[2 * j], a[2 * j + 1], k32w);
            if k == ir.VOP_SHL64 || k == ir.VOP_SHR64 {
                let n = if f.vType[amt] == ir.I64 { amt } else { put(ref f, ref b, ref f.newValue1(ir.OP_ZEXT, ir.I64, amt)) };
                r = put(ref f, ref b, ref f.newValue2(if k == ir.VOP_SHL64 { ir.OP_SHL } else { ir.OP_LSHR }, ir.I64, x, n));
            } else {
                let y = word64(ref f, ref b, c[2 * j], c[2 * j + 1], k32w);
                r = put(ref f, ref b, ref f.newValue2(if k == ir.VOP_ADD64 { ir.OP_ADD } else { ir.OP_SUB }, ir.I64, x, y));
            }
        }
        ref out.push(put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, r)));
        let hi = put(ref f, ref b, ref f.newValue2(ir.OP_LSHR, ir.I64, r, k32w));
        ref out.push(put(ref f, ref b, ref f.newValue1(ir.OP_TRUNC, ir.I32, hi)));
    }
    out
}

// word64 is the i64 of the words lo and hi (k32w the i64 constant 32).
fn word64(ref ir.Func f, ref Bld b, int lo, int hi, int k32w) : int {
    let l = put(ref f, ref b, ref f.newValue1(ir.OP_ZEXT, ir.I64, lo));
    let h = put(ref f, ref b, ref f.newValue1(ir.OP_ZEXT, ir.I64, hi));
    let s = put(ref f, ref b, ref f.newValue2(ir.OP_SHL, ir.I64, h, k32w));
    put(ref f, ref b, ref f.newValue2(ir.OP_OR, ir.I64, l, s))
}

// vopBlock computes 128 bits (four words) of VOp kind k from four words
// of each operand (a, and c unless the op is unary or a shift by amt).
fn vopBlock(ref ir.Func f, ref Bld b, int k, view List<int> a, view List<int> c, int amt) : List<int> {
    if k == ir.VOP_ADD64 || k == ir.VOP_SUB64 || k == ir.VOP_MULU32 || k == ir.VOP_SHL64 || k == ir.VOP_SHR64 {
        return vop64(ref f, ref b, k, a, c, amt);
    }
    if k == ir.VOP_MADD16 {
        var out = List<int>();
        for j in 0..4 {
            let p0 = op2(ref f, ref b, ir.OP_MUL, laneGet(ref f, ref b, a, 16, 2 * j, true), laneGet(ref f, ref b, c, 16, 2 * j, true));
            let p1 = op2(ref f, ref b, ir.OP_MUL, laneGet(ref f, ref b, a, 16, 2 * j + 1, true), laneGet(ref f, ref b, c, 16, 2 * j + 1, true));
            ref out.push(op2(ref f, ref b, ir.OP_ADD, p0, p1));
        }
        return out;
    }
    if k == ir.VOP_SADU8 {
        var out = List<int>();
        for g in 0..2 {
            var sum = -1;
            for j in 0..8 {
                let d = op2(ref f, ref b, ir.OP_SUB, laneGet(ref f, ref b, a, 8, 8 * g + j, false), laneGet(ref f, ref b, c, 8, 8 * g + j, false));
                let ad = absS(ref f, ref b, d);
                sum = if sum < 0 { ad } else { op2(ref f, ref b, ir.OP_ADD, sum, ad) };
            }
            ref out.push(sum);
            ref out.push(k32(ref f, 0));
        }
        return out;
    }
    if k == ir.VOP_PACKS32 || k == ir.VOP_PACKU16 {
        // a's lanes, then c's, narrowed with saturation
        let w = if k == ir.VOP_PACKS32 { 32 } else { 16 };
        let n = 128 / w;
        var ls = List<int>();
        for src in 0..2 {
            for j in 0..n {
                let x = laneGet(ref f, ref b, if src == 0 { a } else { c }, w, j, true);
                ref ls.push(if w == 32 { clampS(ref f, ref b, x, -32768, 32767) } else { clampS(ref f, ref b, x, 0, 255) });
            }
        }
        return lanesPut(ref f, ref b, ls, w / 2);
    }
    if k == ir.VOP_SHUF8 {
        // byte idx & 15 of a's four words: bits 2 and 3 pick the word,
        // bits 0 and 1 the byte in it; bit 7 zeroes the lane
        var ls = List<int>();
        let z = k32(ref f, 0);
        for j in 0..16 {
            let idx = laneGet(ref f, ref b, c, 8, j, false);
            let b2 = op2(ref f, ref b, ir.OP_AND, idx, k32(ref f, 4));
            let b3 = op2(ref f, ref b, ir.OP_AND, idx, k32(ref f, 8));
            let lo = cmpSel(ref f, ref b, ir.PRED_EQ, b2, z, a[0], a[1]);
            let hi = cmpSel(ref f, ref b, ir.PRED_EQ, b2, z, a[2], a[3]);
            let word = cmpSel(ref f, ref b, ir.PRED_EQ, b3, z, lo, hi);
            let sh = op2(ref f, ref b, ir.OP_SHL, op2(ref f, ref b, ir.OP_AND, idx, k32(ref f, 3)), k32(ref f, 3));
            let byte = op2(ref f, ref b, ir.OP_AND, op2(ref f, ref b, ir.OP_LSHR, word, sh), k32(ref f, 255));
            let b7 = op2(ref f, ref b, ir.OP_AND, idx, k32(ref f, 128));
            ref ls.push(cmpSel(ref f, ref b, ir.PRED_EQ, b7, z, byte, z));
        }
        return lanesPut(ref f, ref b, ls, 8);
    }
    if k == ir.VOP_HADD16 || k == ir.VOP_HADD32 {
        let w = if k == ir.VOP_HADD16 { 16 } else { 32 };
        let n = 128 / w;
        var ls = List<int>();
        for src in 0..2 {
            for j in 0..n / 2 {
                let x = laneGet(ref f, ref b, if src == 0 { a } else { c }, w, 2 * j, false);
                let y = laneGet(ref f, ref b, if src == 0 { a } else { c }, w, 2 * j + 1, false);
                ref ls.push(op2(ref f, ref b, ir.OP_ADD, x, y));
            }
        }
        return lanesPut(ref f, ref b, ls, w);
    }
    if k >= ir.VOP_ZIPLO8 && k <= ir.VOP_ZIPHI16 {
        let w = if k <= ir.VOP_ZIPHI8 { 8 } else { 16 };
        let n = 128 / w;
        let off = if k == ir.VOP_ZIPHI8 || k == ir.VOP_ZIPHI16 { n / 2 } else { 0 };
        var ls = List<int>();
        for j in 0..n {
            ref ls.push(laneGet(ref f, ref b, if j % 2 == 0 { a } else { c }, w, off + j / 2, false));
        }
        return lanesPut(ref f, ref b, ls, w);
    }
    // lane-wise ops: the lane width, signedness and the op on i32 lanes
    var w = 32;
    if k == ir.VOP_ADD8 || k == ir.VOP_SUB8 || k == ir.VOP_ADDSATU8 || k == ir.VOP_SUBSATU8 || k == ir.VOP_MINU8 || k == ir.VOP_MAXU8 || k == ir.VOP_EQ8 || k == ir.VOP_GTU8 {
        w = 8;
    } else if k == ir.VOP_ADD16 || k == ir.VOP_SUB16 || k == ir.VOP_ADDSATS16 || k == ir.VOP_SUBSATS16 || k == ir.VOP_MUL16 || k == ir.VOP_MULHIS16 || k == ir.VOP_MINS16 || k == ir.VOP_MAXS16 || k == ir.VOP_EQ16 || k == ir.VOP_GTS16 || k == ir.VOP_ABS16 || k == ir.VOP_SIGNS16 || ir.vopShift(k) {
        w = 16;
    }
    let signed = k == ir.VOP_ADDSATS16 || k == ir.VOP_SUBSATS16 || k == ir.VOP_MULHIS16 || k == ir.VOP_MINS16 || k == ir.VOP_MAXS16 || k == ir.VOP_GTS16 || k == ir.VOP_ABS16 || k == ir.VOP_SRA16 || k == ir.VOP_SIGNS16;
    let n = 128 / w;
    var ls = List<int>();
    for j in 0..n {
        let x = laneGet(ref f, ref b, a, w, j, signed);
        if k == ir.VOP_ABS16 || k == ir.VOP_ABS32 {
            ref ls.push(absS(ref f, ref b, x));
            continue;
        }
        if k == ir.VOP_SHL16 || k == ir.VOP_SHR16 || k == ir.VOP_SRA16 {
            let sop = if k == ir.VOP_SHL16 { ir.OP_SHL } else if k == ir.VOP_SHR16 { ir.OP_LSHR } else { ir.OP_ASHR };
            ref ls.push(put(ref f, ref b, ref f.newValue2(sop, ir.I32, x, amt)));
            continue;
        }
        let y = laneGet(ref f, ref b, c, w, j, signed);
        var r = -1;
        if k == ir.VOP_ADD8 || k == ir.VOP_ADD16 {
            r = op2(ref f, ref b, ir.OP_ADD, x, y);
        } else if k == ir.VOP_SUB8 || k == ir.VOP_SUB16 {
            r = op2(ref f, ref b, ir.OP_SUB, x, y);
        } else if k == ir.VOP_ADDSATU8 {
            r = clampS(ref f, ref b, op2(ref f, ref b, ir.OP_ADD, x, y), 0, 255);
        } else if k == ir.VOP_SUBSATU8 {
            r = clampS(ref f, ref b, op2(ref f, ref b, ir.OP_SUB, x, y), 0, 255);
        } else if k == ir.VOP_ADDSATS16 {
            r = clampS(ref f, ref b, op2(ref f, ref b, ir.OP_ADD, x, y), -32768, 32767);
        } else if k == ir.VOP_SUBSATS16 {
            r = clampS(ref f, ref b, op2(ref f, ref b, ir.OP_SUB, x, y), -32768, 32767);
        } else if k == ir.VOP_MUL16 || k == ir.VOP_MUL32 {
            r = op2(ref f, ref b, ir.OP_MUL, x, y);
        } else if k == ir.VOP_MULHIS16 {
            r = op2(ref f, ref b, ir.OP_ASHR, op2(ref f, ref b, ir.OP_MUL, x, y), k32(ref f, 16));
        } else if k == ir.VOP_MINU8 || k == ir.VOP_MINS16 || k == ir.VOP_MINS32 {
            r = cmpSel(ref f, ref b, ir.PRED_SLT, x, y, x, y);
        } else if k == ir.VOP_MAXU8 || k == ir.VOP_MAXS16 || k == ir.VOP_MAXS32 {
            r = cmpSel(ref f, ref b, ir.PRED_SGT, x, y, x, y);
        } else if k == ir.VOP_MINU32 {
            r = cmpSel(ref f, ref b, ir.PRED_ULT, x, y, x, y);
        } else if k == ir.VOP_MAXU32 {
            r = cmpSel(ref f, ref b, ir.PRED_UGT, x, y, x, y);
        } else if k == ir.VOP_EQ8 || k == ir.VOP_EQ16 || k == ir.VOP_EQ32 {
            r = cmpSel(ref f, ref b, ir.PRED_EQ, x, y, k32(ref f, -1), k32(ref f, 0));
        } else if k == ir.VOP_GTU8 || k == ir.VOP_GTS16 || k == ir.VOP_GTS32 {
            r = cmpSel(ref f, ref b, ir.PRED_SGT, x, y, k32(ref f, -1), k32(ref f, 0));
        } else if k == ir.VOP_GTU32 {
            r = cmpSel(ref f, ref b, ir.PRED_UGT, x, y, k32(ref f, -1), k32(ref f, 0));
        } else if k == ir.VOP_SIGNS16 || k == ir.VOP_SIGNS32 {
            let z = k32(ref f, 0);
            let s = cmpSel(ref f, ref b, ir.PRED_SLT, y, z, op2(ref f, ref b, ir.OP_SUB, z, x), x);
            r = cmpSel(ref f, ref b, ir.PRED_EQ, y, z, z, s);
        } else {
            panic("scalarize: {f.name}: VOp {ir.vopName(k)}");
        }
        ref ls.push(r);
    }
    lanesPut(ref f, ref b, ls, w)
}
