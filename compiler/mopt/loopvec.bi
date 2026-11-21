// loopvec: the loop vectorizer. An innermost counted loop that loads,
// computes and stores floats element by element (c[j] += a * b[j],
// scaling, saxpy) gets a vector copy that does VF elements per iteration
// (F64X2: two f64, F32X4: four f32), in front of the original loop, which
// stays as the remainder and as the fallback.
//
// The loop must be one block (header and latch, as rotation leaves it)
// with one induction variable iv: Phi(i0 from the preheader, iv + 1), and
// exit when iv + 1 fails "P n" for a loop-invariant n and P one of slt,
// sle, ult, ne (or their mirror images). Every memory access is a load or
// store of one float type t at base + es*iv + (invariant terms), es the
// size of t; the floats are combined by lane-wise ops (FAdd..FMax, FNeg,
// FSqrt, FAbs) from loads and loop-invariant scalars (splatted). Integer
// values compute addresses and stay scalar. Anything else (calls, phis
// other than iv: no reductions, bounds-check branches, other strides,
// values used after the loop) leaves the loop alone.
//
// Each lane computes exactly what the scalar code did; nothing is
// reassociated, so results are bit-identical. What changes is the order of
// memory accesses: a vector iteration does each access for its VF
// iterations before the next access. For an access X before an access Y
// in the body, the addresses differ by one loop-invariant byte distance D
// = &Y - &X (both advance by es), and running all of X before all of Y is
// exact unless D is in (0, es*VF). With one base and a constant D this is
// decided here (a[i] = a[i] * 2 and a[i] = a[i+1] pass, a[i+1] = a[i]
// does not); for addresses alias analysis cannot tell apart it is checked
// at run time.
//
//   ph:   ... -> chk
//   chk:  if n' >= VF && i0 < n' - (VF-1) [&& i0 >= 0] && every D safe
//         -> vph, h
//   vph:  splats -> vb
//   vb:   vector body, viv += VF; if viv + VF < n' + 1 -> vb, mid
//   mid:  if viv < n' -> h (the remainder), exit
//   h:    the original loop (iv from chk, mid or itself) -> h, exit
//
// with n' = n (n + 1 for sle). The loop runs from the last stage of the
// pipeline (opt.vectorizeStage) on targets with SIMD lowering, before SLP.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.alias;
import mopt.loops;

const LV_MAX_LOOPS = 16;
const LV_MAX_VALUES = 160;
const LV_MAX_CHECKS = 8;

// value classes in the loop block
const C_NONE = 0;
const C_INT = 1;    // scalar integer value (address arithmetic, the exit test)
const C_DATA = 2;   // float value computed per element (becomes a vector)
const C_STORE = 3;
const C_INV = 4;    // a constant (loop invariant)

// Cand is a loop to vectorize: blocks, the induction, the bound, the
// element type and the access pairs to check at run time.
struct Cand {
    int h;
    int ph;
    int exit;
    int iv;
    int i0;
    int n;
    int pred;
    int t;
    int vt;
    int vf;
    List<int> cls;
    List<int> chkX;
    List<int> chkY;
}

fn loopVectorize(view opt.Ctx c, ref ir.Func f) : bool {
    if !c.vectorize || c.size || !hasFloatStore(f) || !hasCandidate(f) { return false; }
    var changed = false;
    var done = 0;
    while done < LV_MAX_LOOPS {
        let lc = loops.newLoopCtx(ref f);
        if lc.lf.count() == 0 { break; }
        let ai = alias.newInfoDom(c, f, lc.dom);
        let u = analysis.users(f);
        var did = false;
        var l = 0;
        while l < lc.lf.count() {
            if lc.lf.children[l].len() == 0 {
                var cd = newCand();
                if analyze(c, f, lc, ai, u, l, ref cd) {
                    transform(ref f, cd);
                    did = true;
                    break;
                }
            }
            l += 1;
        }
        if !did { break; }
        changed = true;
        done += 1;
    }
    if changed { opt.dce(ref f); }
    changed
}

// hasCandidate reports whether f has a one-block loop that stores a
// float, before loop canonicalization is paid for.
fn hasCandidate(view ir.Func f) : bool {
    let lf = analysis.loops(f, analysis.dominators(f));
    var l = 0;
    while l < lf.count() {
        let h = lf.header[l];
        if lf.blocks[l].len() == 1 && hasFloatStoreIn(f, h) { return true; }
        l += 1;
    }
    false
}

fn hasFloatStoreIn(view ir.Func f, int b) : bool {
    for v in f.bValues[b] {
        if f.vOp[v] == ir.OP_STORE && ir.isFloat(f.vType[f.vArgs[v][1]]) { return true; }
    }
    false
}

fn newCand() : Cand {
    Cand {
        h: -1, ph: -1, exit: -1, iv: -1, i0: -1, n: -1, pred: 0, t: ir.VOID, vt: ir.VOID, vf: 0,
        cls: List<int>(), chkX: List<int>(), chkY: List<int>(),
    }
}

fn hasFloatStore(view ir.Func f) : bool {
    for b in f.blocks {
        if hasFloatStoreIn(f, b) { return true; }
    }
    false
}

// lanewise reports whether op works lane by lane on vectors.
fn lanewise(int op) : bool { op >= ir.OP_FADD && op <= ir.OP_FMAX }

// hasVector reports whether block b makes or stores a vector.
fn hasVector(view ir.Func f, int b) : bool {
    if b < 0 { return false; }
    for v in f.bValues[b] {
        if ir.isVec(f.vType[v]) { return true; }
        if f.vOp[v] == ir.OP_STORE && ir.isVec(f.vType[f.vArgs[v][1]]) { return true; }
    }
    false
}

// vectorIndex reports whether v is the index a vector loop advances.
fn vectorIndex(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_ADD && hasVector(f, f.vBlock[v]) }

// isOne reports whether v is the integer constant 1.
fn isOne(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && ir.isInt(f.vType[v]) && f.constInt(v) == 1 }

// analyze reports whether loop l can be vectorized, filling cd.
fn analyze(view opt.Ctx c, view ir.Func f, view loops.LoopCtx lc, view alias.Info ai, view analysis.UseInfo u, int l, ref Cand cd) : bool {
    let h = lc.lf.header[l];
    if lc.lf.blocks[l].len() != 1 || h == f.entry() || f.bKind[h] != ir.BLOCK_IF { return false; }
    let ph = lc.lf.preheader(f, l);
    if ph == -1 || f.bSuccs[h].len() != 2 || f.bValues[h].len() > LV_MAX_VALUES { return false; }
    var exit = -1;
    var exitIdx = -1;
    var k = 0;
    while k < 2 {
        if f.bSuccs[h][k] != h {
            exit = f.bSuccs[h][k];
            exitIdx = k;
        }
        k += 1;
    }
    if exit == -1 || f.bSuccs[h][1 - exitIdx] != h || f.bPreds[h].len() != 2 { return false; }
    // the induction variable: the only phi
    if f.numPhis(h) != 1 { return false; }
    let iv = f.bValues[h][0];
    if f.vType[iv] != ir.I64 { return false; }
    let phIdx = f.predIndex(h, ph);
    let i0 = f.vArgs[iv][phIdx];
    let next = f.vArgs[iv][1 - phIdx];
    if f.vBlock[next] != h || f.vOp[next] != ir.OP_ADD { return false; }
    if !((f.vArgs[next][0] == iv && isOne(f, f.vArgs[next][1])) || (f.vArgs[next][1] == iv && isOne(f, f.vArgs[next][0]))) { return false; }
    // a remainder loop left by an earlier run starts where a vector loop
    // stopped (its index, directly or through the preheader's phi)
    if vectorIndex(f, i0) { return false; }
    if f.vOp[i0] == ir.OP_PHI {
        for a in f.vArgs[i0] {
            if vectorIndex(f, a) { return false; }
        }
    }
    // the exit test: continue while next P n
    let cond = f.control(h);
    if cond < 0 || f.vBlock[cond] != h || f.vOp[cond] != ir.OP_ICMP { return false; }
    var p = f.vAuxInt[cond];
    var n = -1;
    if f.vArgs[cond][0] == next {
        n = f.vArgs[cond][1];
    } else if f.vArgs[cond][1] == next {
        n = f.vArgs[cond][0];
        p = ir.swapped(p);
    } else {
        return false;
    }
    if exitIdx == 0 { p = ir.inverted(p); }
    if p != ir.PRED_SLT && p != ir.PRED_SLE && p != ir.PRED_ULT && p != ir.PRED_NE { return false; }
    if f.vType[n] != ir.I64 || (f.vBlock[n] == h && f.vOp[n] != ir.OP_CONST) { return false; }
    // classify the block's values
    var cls = util.ints(f.numValues(), C_NONE);
    var t = ir.VOID;
    var stores = 0;
    let vs = f.bValues[h];
    for v in vs {
        if v == iv { continue; }
        let op = f.vOp[v];
        let vt = f.vType[v];
        if op == ir.OP_CONST {
            cls[v] = C_INV;
        } else if op == ir.OP_STORE {
            let x = f.vArgs[v][1];
            if !ir.isFloat(f.vType[x]) { return false; }
            if t == ir.VOID { t = f.vType[x]; }
            if f.vType[x] != t { return false; }
            cls[v] = C_STORE;
            stores += 1;
        } else if ir.isFloat(vt) {
            if t == ir.VOID { t = vt; }
            if vt != t { return false; }
            if op != ir.OP_LOAD && !lanewise(op) { return false; }
            if op != ir.OP_LOAD {
                for a in f.vArgs[v] {
                    if f.vType[a] != t { return false; }
                }
            }
            cls[v] = C_DATA;
        } else if ir.isInt(vt) {
            if !eval.isPure(op) || eval.canTrap(op) || op == ir.OP_PARAM || op == ir.OP_COPY { return false; }
            for a in f.vArgs[v] {
                if ir.isFP(f.vType[a]) { return false; }
            }
            cls[v] = C_INT;
        } else {
            return false;
        }
        // nothing computed in the loop is used after it
        for w in u.valueUsers(v) {
            if f.vBlock[w] != h { return false; }
        }
        for b in u.controlUsers(v) {
            if b != h { return false; }
        }
    }
    for w in u.valueUsers(iv) {
        if f.vBlock[w] != h { return false; }
    }
    if u.controlUsers(iv).len() > 0 { return false; }
    if stores == 0 || t == ir.VOID { return false; }
    // the exit block's phis take the same value from the new edge
    let ei = f.predIndex(exit, h);
    for pv in f.bValues[exit] {
        if f.vOp[pv] != ir.OP_PHI { break; }
        if f.vBlock[f.vArgs[pv][ei]] == h { return false; }
    }
    let es = ir.size(t);
    let vf = 16 / es;
    // memory accesses: unit stride from a base defined before the loop
    var mem = List<int>();
    for v in vs {
        let op = f.vOp[v];
        if !(op == ir.OP_LOAD && cls[v] == C_DATA) && op != ir.OP_STORE { continue; }
        let ptr = f.vArgs[v][0];
        var off = 0;
        var known = true;
        let base = alias.memBase(f, ptr, ref off, ref known);
        if f.vBlock[base] == h { return false; }
        var lin = alias.newLin();
        alias.ptrLin(f, analysis.emptyDom(), false, ptr, 1, ref lin);
        if !lin.ok { return false; }
        var unit = false;
        var i = 0;
        while i < lin.atoms.len() {
            let a = lin.atoms[i];
            if a == iv {
                if lin.coefs[i] != es { return false; }
                unit = true;
            } else if a < 0 || f.vBlock[a] == h {
                return false;
            }
            i += 1;
        }
        if !unit { return false; }
        ref mem.push(v);
    }
    // dependences: X before Y, one of them a store
    var chkX = List<int>();
    var chkY = List<int>();
    var i = 0;
    while i < mem.len() {
        var j = i + 1;
        while j < mem.len() {
            let x = mem[i];
            let y = mem[j];
            if f.vOp[x] == ir.OP_STORE || f.vOp[y] == ir.OP_STORE {
                let px = f.vArgs[x][0];
                let py = f.vArgs[y][0];
                var ox = 0;
                var oy = 0;
                var kx = true;
                var ky = true;
                let bx = alias.memBase(f, px, ref ox, ref kx);
                let by = alias.memBase(f, py, ref oy, ref ky);
                var runtime = false;
                if alias.sameBase(f, bx, by) {
                    let d = alias.linDiff(f, analysis.emptyDom(), false, py, px);
                    if !d.ok { return false; }
                    if d.atoms.len() > 0 {
                        runtime = true;
                    } else if d.c > 0 && d.c < es * vf {
                        return false;
                    }
                } else if alias.mayAlias(ai, f, alias.typedLoc(f, px, t), alias.typedLoc(f, py, t)) {
                    runtime = true;
                }
                if runtime {
                    if chkX.len() >= LV_MAX_CHECKS { return false; }
                    ref chkX.push(x);
                    ref chkY.push(y);
                }
            }
            j += 1;
        }
        i += 1;
    }
    cd.h = h;
    cd.ph = ph;
    cd.exit = exit;
    cd.iv = iv;
    cd.i0 = i0;
    cd.n = n;
    cd.pred = p;
    cd.t = t;
    cd.vt = ir.vecType(t, vf);
    cd.vf = vf;
    cd.cls = cls;
    cd.chkX = chkX;
    cd.chkY = chkY;
    true
}

// Clone maps loop values to their copies in one block.
struct Clone {
    int blk;
    util.IntMap m;
}

// cloneInt returns the value of integer loop value v in block cl.blk,
// copying the loop's computation of it there (iv is mapped already).
fn cloneInt(ref ir.Func f, view Cand cd, ref Clone cl, int v) : int {
    if f.vBlock[v] != cd.h { return v; }
    let have = cl.m.get(v);
    if have >= 0 { return have; }
    var args = List<int>();
    let as = f.vArgs[v];
    for a in as { ref args.push(cloneInt(ref f, cd, ref cl, a)); }
    let nv = ref f.append(cl.blk, f.vOp[v], f.vType[v], args);
    ref f.copyValueFields(nv, v);
    ref cl.m.put(v, nv);
    nv
}

fn transform(ref ir.Func f, view Cand cd) {
    let h = cd.h;
    let t = cd.t;
    let vt = cd.vt;
    let vf = cd.vf;
    let es = ir.size(t);
    let pos = f.bPos[h];
    let ctlPos = f.vPos[f.control(h)];
    let chk = ref f.newBlock(ir.BLOCK_IF);
    let vph = ref f.newBlock(ir.BLOCK_PLAIN);
    let vb = ref f.newBlock(ir.BLOCK_IF);
    let mid = ref f.newBlock(ir.BLOCK_IF);
    for b in [chk, vph, vb, mid] { f.bPos[b] = pos; }
    // ph -> chk -> (vph | h): chk takes ph's place among h's preds
    f.bSuccs[cd.ph][0] = chk;
    ref f.bPreds[chk].push(cd.ph);
    let phIdx = f.predIndex(h, cd.ph);
    f.bPreds[h][phIdx] = chk;
    ref f.addEdge(chk, vph);
    ref f.bSuccs[chk].push(h);
    f.bLikely[chk] = 1;
    // the guard
    var cl0 = Clone { blk: chk, m: util.IntMap.new() };
    ref cl0.m.put(cd.iv, cd.i0);
    let n0 = cloneInt(ref f, cd, ref cl0, cd.n);
    var n = n0;
    if cd.pred == ir.PRED_SLE {
        let k0 = ref f.constIntValue(ir.I64, 1);
        n = ref f.append2(chk, ir.OP_ADD, ir.I64, n0, k0);
    }
    let k1 = ref f.constIntValue(ir.I64, vf - 1);
    let limit = ref f.append2(chk, ir.OP_SUB, ir.I64, n, k1);
    let k2 = ref f.constIntValue(ir.I64, vf);
    var g = ref f.append2(chk, ir.OP_ICMP, ir.I1, n, k2);
    f.vAuxInt[g] = ir.PRED_SGE;
    let g2 = ref f.append2(chk, ir.OP_ICMP, ir.I1, cd.i0, limit);
    f.vAuxInt[g2] = ir.PRED_SLT;
    g = ref f.append2(chk, ir.OP_AND, ir.I1, g, g2);
    if cd.pred == ir.PRED_ULT {
        let k3 = ref f.constIntValue(ir.I64, 0);
        let g3 = ref f.append2(chk, ir.OP_ICMP, ir.I1, cd.i0, k3);
        f.vAuxInt[g3] = ir.PRED_SGE;
        g = ref f.append2(chk, ir.OP_AND, ir.I1, g, g3);
    }
    // accesses that may overlap: D = &Y - &X must not be in (0, es*VF),
    // i.e. D - 1 >=u es*VF - 1
    var k = 0;
    while k < cd.chkX.len() {
        let ax = cloneInt(ref f, cd, ref cl0, f.vArgs[cd.chkX[k]][0]);
        let ay = cloneInt(ref f, cd, ref cl0, f.vArgs[cd.chkY[k]][0]);
        let ix = ref f.append1(chk, ir.OP_BITCAST, ir.I64, ax);
        let iy = ref f.append1(chk, ir.OP_BITCAST, ir.I64, ay);
        let d = ref f.append2(chk, ir.OP_SUB, ir.I64, iy, ix);
        let k4 = ref f.constIntValue(ir.I64, 1);
        let d1 = ref f.append2(chk, ir.OP_SUB, ir.I64, d, k4);
        let k5 = ref f.constIntValue(ir.I64, es * vf - 1);
        let ok = ref f.append2(chk, ir.OP_ICMP, ir.I1, d1, k5);
        f.vAuxInt[ok] = ir.PRED_UGE;
        g = ref f.append2(chk, ir.OP_AND, ir.I1, g, ok);
        k += 1;
    }
    for v in f.bValues[chk] { f.vPos[v] = ctlPos; }
    ref f.setControl(chk, g);
    // the vector loop
    ref f.addEdge(vph, vb);
    ref f.addEdge(vb, vb);
    ref f.addEdge(vb, mid);
    f.bLikely[vb] = 1;
    let viv = ref f.newValue0(ir.OP_PHI, ir.I64);
    f.vPos[viv] = f.vPos[cd.iv];
    ref f.insertAt(vb, 0, viv);
    var cl = Clone { blk: vb, m: util.IntMap.new() };
    ref cl.m.put(cd.iv, viv);
    var vec = util.IntMap.new();
    var splats = util.IntMap.new();
    let vs = f.bValues[h];
    for v in vs {
        let cls = cd.cls[v];
        if cls == C_DATA {
            var args = List<int>();
            if f.vOp[v] == ir.OP_LOAD {
                ref args.push(cloneInt(ref f, cd, ref cl, f.vArgs[v][0]));
            } else {
                let as = f.vArgs[v];
                for a in as { ref args.push(vecOf(ref f, cd, vec, ref splats, vph, a)); }
            }
            let nv = ref f.append(vb, f.vOp[v], vt, args);
            f.vPos[nv] = f.vPos[v];
            ref vec.put(v, nv);
        } else if cls == C_STORE {
            let p = cloneInt(ref f, cd, ref cl, f.vArgs[v][0]);
            let x = vecOf(ref f, cd, vec, ref splats, vph, f.vArgs[v][1]);
            let nv = ref f.append2(vb, ir.OP_STORE, ir.VOID, p, x);
            f.vPos[nv] = f.vPos[v];
        }
    }
    let k6 = ref f.constIntValue(ir.I64, vf);
    let vnext = ref f.append2(vb, ir.OP_ADD, ir.I64, viv, k6);
    let vc = ref f.append2(vb, ir.OP_ICMP, ir.I1, vnext, limit);
    f.vAuxInt[vc] = ir.PRED_SLT;
    f.vPos[vnext] = ctlPos;
    f.vPos[vc] = ctlPos;
    ref f.setControl(vb, vc);
    ref f.addArg(viv, cd.i0);
    ref f.addArg(viv, vnext);
    // mid: the rest in the scalar loop, or none
    let mc = ref f.append2(mid, ir.OP_ICMP, ir.I1, vnext, n);
    f.vAuxInt[mc] = ir.PRED_SLT;
    f.vPos[mc] = ctlPos;
    ref f.setControl(mid, mc);
    ref f.addEdge(mid, h);
    ref f.addArg(cd.iv, vnext);
    let ei = f.predIndex(cd.exit, h);
    ref f.addEdge(mid, cd.exit);
    let evs = f.bValues[cd.exit];
    for pv in evs {
        if f.vOp[pv] != ir.OP_PHI { break; }
        ref f.addArg(pv, f.vArgs[pv][ei]);
    }
}

// vecOf is the vector of float x in the vector loop: the vector made for
// it, or a splat (made once, in vph) of a value from outside the loop or
// a constant.
fn vecOf(ref ir.Func f, view Cand cd, view util.IntMap vec, ref util.IntMap splats, int vph, int x) : int {
    let have = vec.get(x);
    if have >= 0 { return have; }
    let s = splats.get(x);
    if s >= 0 { return s; }
    var src = x;
    if f.vBlock[x] == cd.h {
        // a constant in the loop block
        src = ref f.newValue0(ir.OP_CONST, f.vType[x]);
        ref f.copyValueFields(src, x);
        f.vBlock[src] = vph;
        ref f.bValues[vph].push(src);
    }
    let sp = ref f.append1(vph, ir.OP_VSPLAT, cd.vt, src);
    f.vPos[sp] = f.vPos[x];
    ref splats.put(x, sp);
    sp
}
