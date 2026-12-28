// combine: algebraic simplifications and canonicalizations (a port of
// compiler/opt/combine.go). Canonical forms: constants are the second
// operand of commutative ops and compares; x-c becomes x+(-c); constant
// offsets are pulled outward in PtrAdd chains.

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.alias;

// instCombine applies the rules until a fixed point.
fn instCombine(view opt.Ctx c, ref ir.Func f) : bool {
    opt.copyElim(ref f);
    var changed = false;
    var sweep = 0;
    while sweep < 16 {
        var ch = false;
        let toFloat = floatCastSources(f);
        // the constants the sweep makes go into the entry block at its end
        f.deferConsts = true;
        let bs = f.blocks;
        for b in bs {
            var i = 0;
            while i < f.bValues[b].len() {
                let v = f.bValues[b][i];
                if f.vBlock[v] == b && f.vOp[v] != ir.OP_COPY {
                    if combine(c, ref f, v, toFloat) { ch = true; }
                }
                i += 1;
            }
        }
        ref f.flushConsts();
        if ch {
            opt.copyElim(ref f);
            changed = true;
        } else {
            break;
        }
        sweep += 1;
    }
    if changed { opt.dce(ref f); }
    changed
}

fn isConst(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST }

fn isC(view ir.Func f, int v, int x) : bool { f.vOp[v] == ir.OP_CONST && eval.constBits(f, v) == eval.mask(f.vType[v], x) }

fn allOnes(int t) : int { eval.maxUnsigned(t) }

// rewrite turns v into op with aux and the given arguments.
fn rewrite(ref ir.Func f, int v, int op, int aux, view List<int> args) {
    for a in args { f.vUses[a] += 1; }
    ref f.reset(v, op);
    f.vAuxInt[v] = aux;
    ref f.setArgs(v, args);
    for a in args { f.vUses[a] -= 1; }
}

fn rw1(ref ir.Func f, int v, int op, int aux, int a) { rewrite(ref f, v, op, aux, opt.list1(a)); }
fn rw2(ref ir.Func f, int v, int op, int aux, int a, int b) { rewrite(ref f, v, op, aux, opt.list2(a, b)); }
fn rw3(ref ir.Func f, int v, int op, int aux, int a, int b, int c) { rewrite(ref f, v, op, aux, opt.list3(a, b, c)); }

fn kc(ref ir.Func f, int t, int x) : int { eval.constOfBits(ref f, t, eval.mask(t, x)) }

fn ucmpLess(int a, int b) : bool { eval.ult(a, b) }

fn combine(view opt.Ctx c, ref ir.Func f, int v, view List<bool> toFloat) : bool {
    let t = f.vType[v];
    let op = f.vOp[v];
    let na = f.vArgs[v].len();
    if op == ir.OP_PHI && t == ir.I1 && phiOfKnownConds(ref f, v) { return true; }
    // both need a bitcast to float among v's uses; onlyFloatUses walks the whole function
    let castToFloat = v < toFloat.len() && toFloat[v];
    if castToFloat && op == ir.OP_PHI && (t == ir.I32 || t == ir.I64) && phiOfFloats(ref f, v) { return true; }
    if castToFloat && op == ir.OP_LOAD && (t == ir.I32 || t == ir.I64) && loadOfFloats(ref f, v) { return true; }
    if op == ir.OP_PHI && !ir.isVec(t) && phiOfLanes(ref f, v) { return true; }
    if op == ir.OP_STORE && combineStoreLanes(ref f, v) { return true; }
    // full constant folding
    if eval.isPure(op) && na > 0 && op != ir.OP_COPY && op != ir.OP_PHI {
        var all = true;
        for a in f.vArgs[v] {
            if f.vOp[a] != ir.OP_CONST {
                all = false;
                break;
            }
        }
        if all {
            var args = List<int>.withCapacity(na);
            for a in f.vArgs[v] { ref args.push(eval.constBits(f, a)); }
            var r = 0;
            if eval.fold(op, t, f.vType[f.vArgs[v][0]], f.vAuxInt[v], args, ref r) {
                eval.becomeConstBits(ref f, v, r);
                return true;
            }
        }
    }
    if ir.isCommutative(op) && isConst(f, f.vArgs[v][0]) && !isConst(f, f.vArgs[v][1]) {
        let a0 = f.vArgs[v][0];
        f.vArgs[v][0] = f.vArgs[v][1];
        f.vArgs[v][1] = a0;
        return true;
    }
    let x = if na > 0 { f.vArgs[v][0] } else { -1 };
    let y = if na > 1 { f.vArgs[v][1] } else { -1 };
    // integer vector ops (core.simd*) have no scalar rules
    if ir.isIntVec(t) && op != ir.OP_VBUILD && op != ir.OP_BITCAST { return false; }
    if na > 0 && combineUndef(ref f, v, op, t, x, y) { return true; }
    if op == ir.OP_VBUILD && ir.isVec(t) && (combineBuild(ref f, v) || combineBuildLoads(ref f, v)) { return true; }
    if op == ir.OP_ADD {
        if isC(f, y, 0) {
            ref f.becomeCopy(v, x);
            return true;
        }
        if isConst(f, y) && f.vOp[x] == ir.OP_ADD && isConst(f, f.vArgs[x][1]) {
            let cy = eval.constBits(f, y);
            let cx = eval.constBits(f, f.vArgs[x][1]);
            let k = kc(ref f, t, cx + cy);
            rw2(ref f, v, ir.OP_ADD, 0, f.vArgs[x][0], k);
            return true;
        }
        if f.vOp[y] == ir.OP_NEG {
            rw2(ref f, v, ir.OP_SUB, 0, x, f.vArgs[y][0]);
            return true;
        }
        if f.vOp[x] == ir.OP_NEG {
            rw2(ref f, v, ir.OP_SUB, 0, y, f.vArgs[x][0]);
            return true;
        }
        // (a - b) + b -> a
        if f.vOp[x] == ir.OP_SUB && f.vArgs[x][1] == y {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
        if f.vOp[y] == ir.OP_SUB && f.vArgs[y][1] == x {
            ref f.becomeCopy(v, f.vArgs[y][0]);
            return true;
        }
    } else if op == ir.OP_SUB {
        if x == y {
            ref f.becomeConst(v, 0);
            return true;
        }
        if isConst(f, y) {
            let cy = eval.constBits(f, y);
            if cy == 0 {
                ref f.becomeCopy(v, x);
                return true;
            }
            let k = kc(ref f, t, 0 - cy);
            rw2(ref f, v, ir.OP_ADD, 0, x, k);
            return true;
        }
        if isC(f, x, 0) {
            rw1(ref f, v, ir.OP_NEG, 0, y);
            return true;
        }
        if f.vOp[y] == ir.OP_NEG {
            rw2(ref f, v, ir.OP_ADD, 0, x, f.vArgs[y][0]);
            return true;
        }
        if f.vOp[x] == ir.OP_ADD {
            if f.vArgs[x][1] == y {
                ref f.becomeCopy(v, f.vArgs[x][0]);
                return true;
            }
            if f.vArgs[x][0] == y {
                ref f.becomeCopy(v, f.vArgs[x][1]);
                return true;
            }
        }
        // (a + c) - b -> (a - b) + c keeps constants outermost
        if f.vOp[x] == ir.OP_ADD && isConst(f, f.vArgs[x][1]) && f.vUses[x] == 1 {
            let d = opt.insertBefore2(ref f, v, ir.OP_SUB, t, f.vArgs[x][0], y);
            rw2(ref f, v, ir.OP_ADD, 0, d, f.vArgs[x][1]);
            return true;
        }
    } else if op == ir.OP_UMULH {
        // the high half of x*0 and x*1 is 0
        // (not of -1 * 1, signed: mesp.legal's)
        if isC(f, y, 0) || (isC(f, y, 1) && f.vAuxInt[v] == 0) {
            ref f.becomeConst(v, 0);
            return true;
        }
    } else if op == ir.OP_MUL {
        if isConst(f, y) {
            let cy = eval.constBits(f, y);
            if cy == 0 {
                ref f.becomeConst(v, 0);
                return true;
            }
            if cy == 1 {
                ref f.becomeCopy(v, x);
                return true;
            }
            if cy == allOnes(t) && t != ir.I1 {
                rw1(ref f, v, ir.OP_NEG, 0, x);
                return true;
            }
            let k = eval.isPow2(cy);
            if k >= 0 {
                let kk = kc(ref f, t, k);
                rw2(ref f, v, ir.OP_SHL, 0, x, kk);
                return true;
            }
            if f.vOp[x] == ir.OP_MUL && isConst(f, f.vArgs[x][1]) {
                let cx = eval.constBits(f, f.vArgs[x][1]);
                let kk = kc(ref f, t, cx * cy);
                rw2(ref f, v, ir.OP_MUL, 0, f.vArgs[x][0], kk);
                return true;
            }
            // (a + c1) * c2 -> a*c2 + c1*c2 (exposes constant offsets)
            if f.vOp[x] == ir.OP_ADD && f.vUses[x] == 1 && isConst(f, f.vArgs[x][1]) {
                let cx = eval.constBits(f, f.vArgs[x][1]);
                let m = opt.insertBefore2(ref f, v, ir.OP_MUL, t, f.vArgs[x][0], y);
                let kk = kc(ref f, t, cx * cy);
                rw2(ref f, v, ir.OP_ADD, 0, m, kk);
                return true;
            }
        }
    } else if op == ir.OP_UDIV {
        if isConst(f, y) && eval.constBits(f, y) != 0 {
            let cy = eval.constBits(f, y);
            if cy == 1 {
                ref f.becomeCopy(v, x);
                return true;
            }
            let k = eval.isPow2(cy);
            if k >= 0 {
                let kk = kc(ref f, t, k);
                rw2(ref f, v, ir.OP_LSHR, 0, x, kk);
                return true;
            }
        }
    } else if op == ir.OP_UREM {
        if isConst(f, y) && eval.constBits(f, y) != 0 {
            let cy = eval.constBits(f, y);
            if cy == 1 {
                ref f.becomeConst(v, 0);
                return true;
            }
            if eval.isPow2(cy) >= 0 {
                let kk = kc(ref f, t, cy - 1);
                rw2(ref f, v, ir.OP_AND, 0, x, kk);
                return true;
            }
        }
    } else if op == ir.OP_SDIV || op == ir.OP_SREM {
        if t == ir.I1 { return false; }
        if !isConst(f, y) { return false; }
        let cy = eval.constBits(f, y);
        if cy == 0 { return false; }
        if cy == 1 || cy == allOnes(t) {
            if op == ir.OP_SREM {
                ref f.becomeConst(v, 0);
            } else if cy == 1 {
                ref f.becomeCopy(v, x);
            } else {
                rw1(ref f, v, ir.OP_NEG, 0, x);
            }
            return true;
        }
        let k = eval.isPow2(cy);
        if k < 0 || k >= ir.bits(t) - 1 { return false; }
        let bits = ir.bits(t);
        let k1 = kc(ref f, t, bits - 1);
        let sign = opt.insertBefore2(ref f, v, ir.OP_ASHR, t, x, k1);
        let k2 = kc(ref f, t, bits - k);
        let bias = opt.insertBefore2(ref f, v, ir.OP_LSHR, t, sign, k2);
        let sum = opt.insertBefore2(ref f, v, ir.OP_ADD, t, x, bias);
        if op == ir.OP_SDIV {
            let k3 = kc(ref f, t, k);
            rw2(ref f, v, ir.OP_ASHR, 0, sum, k3);
        } else {
            let k3 = kc(ref f, t, 0 - cy);
            let m = opt.insertBefore2(ref f, v, ir.OP_AND, t, sum, k3);
            rw2(ref f, v, ir.OP_SUB, 0, x, m);
        }
        return true;
    } else if op == ir.OP_AND {
        if x == y {
            ref f.becomeCopy(v, x);
            return true;
        }
        if isConst(f, y) {
            let cy = eval.constBits(f, y);
            if cy == 0 {
                ref f.becomeConst(v, 0);
                return true;
            }
            if cy == allOnes(t) {
                ref f.becomeCopy(v, x);
                return true;
            }
            if f.vOp[x] == ir.OP_AND && isConst(f, f.vArgs[x][1]) {
                let cx = eval.constBits(f, f.vArgs[x][1]);
                let kk = kc(ref f, t, cx & cy);
                rw2(ref f, v, ir.OP_AND, 0, f.vArgs[x][0], kk);
                return true;
            }
            // (a | c1) & c2 -> (a & c2) | (c1 & c2): masks meet, and the bits
            // that SROA sets in a value put together from its bytes (the
            // flag of a T? and the padding after it) fold to a constant
            if f.vOp[x] == ir.OP_OR && isConst(f, f.vArgs[x][1]) {
                let a = f.vArgs[x][0];
                let k = eval.constBits(f, f.vArgs[x][1]) & cy;
                if k == 0 {
                    rw2(ref f, v, ir.OP_AND, 0, a, y);
                    return true;
                }
                if f.vUses[x] == 1 || (f.vOp[a] == ir.OP_AND && isConst(f, f.vArgs[a][1])) {
                    let m = opt.insertBefore2(ref f, v, ir.OP_AND, t, a, y);
                    let kk = kc(ref f, t, k);
                    rw2(ref f, v, ir.OP_OR, 0, m, kk);
                    return true;
                }
            }
            if f.vOp[x] == ir.OP_ZEXT {
                let st = f.vType[f.vArgs[x][0]];
                if st != ir.I1 && (cy & eval.maxUnsigned(st)) == eval.maxUnsigned(st) {
                    ref f.becomeCopy(v, x);
                    return true;
                }
            }
        }
        if t == ir.I1 && ((f.vOp[x] == ir.OP_NOT && f.vArgs[x][0] == y) || (f.vOp[y] == ir.OP_NOT && f.vArgs[y][0] == x)) {
            ref f.becomeConst(v, 0);
            return true;
        }
    } else if op == ir.OP_OR {
        if x == y {
            ref f.becomeCopy(v, x);
            return true;
        }
        if isConst(f, y) {
            let cy = eval.constBits(f, y);
            if cy == 0 {
                ref f.becomeCopy(v, x);
                return true;
            }
            if cy == allOnes(t) {
                eval.becomeConstBits(ref f, v, cy);
                return true;
            }
            if f.vOp[x] == ir.OP_OR && isConst(f, f.vArgs[x][1]) {
                let cx = eval.constBits(f, f.vArgs[x][1]);
                let kk = kc(ref f, t, cx | cy);
                rw2(ref f, v, ir.OP_OR, 0, f.vArgs[x][0], kk);
                return true;
            }
        }
        if t == ir.I1 && ((f.vOp[x] == ir.OP_NOT && f.vArgs[x][0] == y) || (f.vOp[y] == ir.OP_NOT && f.vArgs[y][0] == x)) {
            ref f.becomeConst(v, 1);
            return true;
        }
    } else if op == ir.OP_XOR {
        if x == y {
            ref f.becomeConst(v, 0);
            return true;
        }
        if isConst(f, y) {
            let cy = eval.constBits(f, y);
            if cy == 0 {
                ref f.becomeCopy(v, x);
                return true;
            }
            if cy == allOnes(t) {
                rw1(ref f, v, ir.OP_NOT, 0, x);
                return true;
            }
            if f.vOp[x] == ir.OP_XOR && isConst(f, f.vArgs[x][1]) {
                let cx = eval.constBits(f, f.vArgs[x][1]);
                let kk = kc(ref f, t, cx ^ cy);
                rw2(ref f, v, ir.OP_XOR, 0, f.vArgs[x][0], kk);
                return true;
            }
        }
    } else if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        return combineShift(ref f, v, op, t, x, y);
    } else if op == ir.OP_NEG {
        if f.vOp[x] == ir.OP_NEG {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
        if f.vOp[x] == ir.OP_SUB {
            rw2(ref f, v, ir.OP_SUB, 0, f.vArgs[x][1], f.vArgs[x][0]);
            return true;
        }
    } else if op == ir.OP_NOT {
        if f.vOp[x] == ir.OP_NOT {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
        if t == ir.I1 && f.vOp[x] == ir.OP_ICMP {
            rw2(ref f, v, ir.OP_ICMP, ir.inverted(f.vAuxInt[x]), f.vArgs[x][0], f.vArgs[x][1]);
            return true;
        }
        if t == ir.I1 && f.vOp[x] == ir.OP_FCMP {
            let p = f.vAuxInt[x];
            var q = -1;
            if p == ir.PRED_FUNO { q = ir.PRED_FORD; } else if p == ir.PRED_FORD { q = ir.PRED_FUNO; } else if p == ir.PRED_FEQ { q = ir.PRED_FNE; } else if p == ir.PRED_FNE { q = ir.PRED_FEQ; }
            if q >= 0 {
                rw2(ref f, v, ir.OP_FCMP, q, f.vArgs[x][0], f.vArgs[x][1]);
                return true;
            }
        }
    } else if op == ir.OP_ICMP {
        return compareBytes(c, ref f, v) || combineICmp(ref f, v);
    } else if op == ir.OP_SELECT {
        let cond = f.vArgs[v][0];
        let a = f.vArgs[v][1];
        let b = f.vArgs[v][2];
        if isConst(f, cond) {
            if (eval.constBits(f, cond) & 1) != 0 { ref f.becomeCopy(v, a); } else { ref f.becomeCopy(v, b); }
            return true;
        }
        if a == b {
            ref f.becomeCopy(v, a);
            return true;
        }
        if f.vOp[cond] == ir.OP_NOT {
            rw3(ref f, v, ir.OP_SELECT, 0, f.vArgs[cond][0], b, a);
            return true;
        }
        if t == ir.I1 {
            if isC(f, a, 1) && isC(f, b, 0) {
                ref f.becomeCopy(v, cond);
                return true;
            }
            if isC(f, a, 0) && isC(f, b, 1) {
                rw1(ref f, v, ir.OP_NOT, 0, cond);
                return true;
            }
        } else if ir.isInt(t) && f.vType[cond] == ir.I1 {
            // a counter bump i += c ? 1 : 0 is a setcc, not a cmov
            if isC(f, a, 1) && isC(f, b, 0) {
                rw1(ref f, v, ir.OP_ZEXT, 0, cond);
                return true;
            }
            if isC(f, a, 0) && isC(f, b, 1) && f.vOp[cond] == ir.OP_ICMP {
                let nc = ref f.newValue2(ir.OP_ICMP, ir.I1, f.vArgs[cond][0], f.vArgs[cond][1]);
                f.vPos[nc] = f.vPos[cond];
                f.vAuxInt[nc] = ir.inverted(f.vAuxInt[cond]);
                ref f.insertAt(f.vBlock[v], f.index(v), nc);
                rw1(ref f, v, ir.OP_ZEXT, 0, nc);
                return true;
            }
        }
    } else if op == ir.OP_ZEXT || op == ir.OP_SEXT {
        let xt = f.vType[x];
        if xt == t {
            ref f.becomeCopy(v, x);
            return true;
        }
        if f.vOp[x] == op {
            rw1(ref f, v, op, 0, f.vArgs[x][0]);
            return true;
        }
        // sext of a widening zext is a zext (the value is non-negative)
        if op == ir.OP_SEXT && f.vOp[x] == ir.OP_ZEXT {
            let st = f.vType[f.vArgs[x][0]];
            if ir.size(xt) > ir.size(st) || st == ir.I1 {
                rw1(ref f, v, ir.OP_ZEXT, 0, f.vArgs[x][0]);
                return true;
            }
        }
    } else if op == ir.OP_TRUNC {
        if f.vType[x] == t {
            ref f.becomeCopy(v, x);
            return true;
        }
        // the high part of an or does not reach the truncated bits
        if f.vOp[x] == ir.OP_OR {
            var k = 0;
            while k < 2 {
                if highOnly(f, f.vArgs[x][k], ir.bits(t)) {
                    rw1(ref f, v, ir.OP_TRUNC, 0, f.vArgs[x][1 - k]);
                    return true;
                }
                k += 1;
            }
        }
        if highOnly(f, x, ir.bits(t)) && t != ir.I1 {
            ref f.becomeConst(v, 0);
            return true;
        }
        if f.vOp[x] == ir.OP_TRUNC {
            rw1(ref f, v, ir.OP_TRUNC, 0, f.vArgs[x][0]);
            return true;
        }
        if (f.vOp[x] == ir.OP_ZEXT || f.vOp[x] == ir.OP_SEXT) && f.vType[f.vArgs[x][0]] != ir.I1 {
            let src = f.vArgs[x][0];
            let st = f.vType[src];
            if st == t {
                ref f.becomeCopy(v, src);
            } else if ir.size(st) < ir.size(t) {
                rw1(ref f, v, f.vOp[x], 0, src);
            } else {
                rw1(ref f, v, ir.OP_TRUNC, 0, src);
            }
            return true;
        }
    } else if op == ir.OP_BITCAST {
        if f.vType[x] == t {
            ref f.becomeCopy(v, x);
            return true;
        }
        if f.vOp[x] == ir.OP_BITCAST && f.vType[f.vArgs[x][0]] == t {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
    } else if op == ir.OP_PTRADD {
        if isC(f, y, 0) {
            ref f.becomeCopy(v, x);
            return true;
        }
        if isConst(f, y) && f.vOp[x] == ir.OP_PTRADD && isConst(f, f.vArgs[x][1]) {
            let cy = eval.constBits(f, y);
            let cx = eval.constBits(f, f.vArgs[x][1]);
            let k = eval.constOfBits(ref f, ir.I64, cx + cy);
            rw2(ref f, v, ir.OP_PTRADD, 0, f.vArgs[x][0], k);
            return true;
        }
        // p + (a + c) -> (p + a) + c
        if f.vOp[y] == ir.OP_ADD && f.vUses[y] == 1 && isConst(f, f.vArgs[y][1]) {
            let cy = eval.constBits(f, f.vArgs[y][1]);
            let inner = opt.insertBefore2(ref f, v, ir.OP_PTRADD, ir.PTR, x, f.vArgs[y][0]);
            let k = eval.constOfBits(ref f, ir.I64, cy);
            rw2(ref f, v, ir.OP_PTRADD, 0, inner, k);
            return true;
        }
        // (p + c) + a -> (p + a) + c
        if f.vOp[x] == ir.OP_PTRADD && !isConst(f, y) && f.vUses[x] == 1 && isConst(f, f.vArgs[x][1]) {
            let cx = eval.constBits(f, f.vArgs[x][1]);
            let inner = opt.insertBefore2(ref f, v, ir.OP_PTRADD, ir.PTR, f.vArgs[x][0], y);
            let k = eval.constOfBits(ref f, ir.I64, cx);
            rw2(ref f, v, ir.OP_PTRADD, 0, inner, k);
            return true;
        }
    } else if op == ir.OP_FADD {
        if isConst(f, y) && eval.constBits(f, y) == negZeroBits(t) {
            ref f.becomeCopy(v, x);
            return true;
        }
    } else if op == ir.OP_FSUB {
        if isConst(f, y) && eval.constBits(f, y) == 0 {
            ref f.becomeCopy(v, x);
            return true;
        }
    } else if op == ir.OP_FMUL {
        if isConst(f, y) && f.constFloat(y) == 1.0 {
            ref f.becomeCopy(v, x);
            return true;
        }
        // x*2 is exactly x+x
        if isConst(f, y) && f.constFloat(y) == 2.0 {
            rw2(ref f, v, ir.OP_FADD, 0, x, x);
            return true;
        }
    } else if op == ir.OP_FDIV {
        if isConst(f, y) {
            let d = f.constFloat(y);
            if d == 1.0 {
                ref f.becomeCopy(v, x);
                return true;
            }
            // division by a power of two is exact as multiplication
            if pow2Float(d) {
                let k = ref f.constFloatValue(t, 1.0 / d);
                rw2(ref f, v, ir.OP_FMUL, 0, x, k);
                return true;
            }
        }
    } else if op == ir.OP_FNEG {
        if f.vOp[x] == ir.OP_FNEG {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
    } else if op == ir.OP_VEXTRACT {
        // a lane of a vector built from scalars is that scalar
        if f.vOp[x] == ir.OP_VBUILD {
            ref f.becomeCopy(v, f.vArgs[x][f.vAuxInt[v]]);
            return true;
        }
        if f.vOp[x] == ir.OP_VSPLAT {
            ref f.becomeCopy(v, f.vArgs[x][0]);
            return true;
        }
    } else if op == ir.OP_LOAD && !ir.isVec(t) {
        let r = loadConstGlobal(c, ref f, v);
        if r >= 0 {
            ref f.becomeCopy(v, r);
            return true;
        }
    }
    false
}

// pow2Float is Go's math.Frexp(d) giving a fraction of +-0.5 with
// -120 < exp < 120.
// combineUndef: an integer operation on an undefined value takes it as 0,
// which leaves nothing to compute. SROA makes these where a value that it
// puts together from its bytes has padding.
fn combineUndef(ref ir.Func f, int v, int op, int t, int x, int y) : bool {
    if ir.isVec(t) || t == ir.VOID { return false; }
    let ux = f.vOp[x] == ir.OP_UNDEF;
    if op == ir.OP_ZEXT || op == ir.OP_SEXT || op == ir.OP_SHL || op == ir.OP_LSHR {
        if !ux || ir.isVec(f.vType[x]) { return false; }
        ref f.becomeConst(v, 0);
        return true;
    }
    if op != ir.OP_AND && op != ir.OP_OR && op != ir.OP_XOR { return false; }
    let uy = f.vOp[y] == ir.OP_UNDEF;
    if !ux && !uy { return false; }
    if op == ir.OP_AND || (ux && uy) { ref f.becomeConst(v, 0); } else { ref f.becomeCopy(v, ux ? y : x); }
    true
}

fn pow2Float(f64 d) : bool {
    let b = core.bitcast<int>(d);
    let e = (b >> 52) & 2047;
    let m = b & 4503599627370495;
    if e == 0 || e == 2047 || m != 0 { return false; }
    let ex = e - 1022;
    ex > -120 && ex < 120
}

fn combineShift(ref ir.Func f, int v, int op, int t, int x, int y) : bool {
    let bits = ir.bits(t);
    if isC(f, x, 0) {
        ref f.becomeConst(v, 0);
        return true;
    }
    if !isConst(f, y) { return false; }
    let cy = eval.constBits(f, y);
    let n = eval.urem(cy, bits);
    if n == 0 && t != ir.I1 {
        ref f.becomeCopy(v, x);
        return true;
    }
    if cy != n || f.vType[y] != t {
        let k = kc(ref f, t, n);
        rw2(ref f, v, op, 0, x, k);
        return true;
    }
    if op == ir.OP_LSHR && f.vOp[x] == ir.OP_OR && t != ir.I1 {
        var k = 0;
        while k < 2 {
            if lowOnly(f, f.vArgs[x][k], n) {
                rw2(ref f, v, ir.OP_LSHR, 0, f.vArgs[x][1 - k], y);
                return true;
            }
            k += 1;
        }
    }
    if op == ir.OP_LSHR && lowOnly(f, x, n) && t != ir.I1 {
        ref f.becomeConst(v, 0);
        return true;
    }
    if f.vOp[x] == op && isConst(f, f.vArgs[x][1]) && f.vType[f.vArgs[x][1]] == t && t != ir.I1 {
        let m = eval.urem(eval.constBits(f, f.vArgs[x][1]), bits);
        if m + n < bits {
            let k = kc(ref f, t, m + n);
            rw2(ref f, v, op, 0, f.vArgs[x][0], k);
            return true;
        }
        if op == ir.OP_ASHR {
            let k = kc(ref f, t, bits - 1);
            rw2(ref f, v, op, 0, f.vArgs[x][0], k);
            return true;
        }
        ref f.becomeConst(v, 0);
        return true;
    }
    if t != ir.I1 && f.vArgs[x].len() == 2 && isC(f, f.vArgs[x][1], n) && f.vType[f.vArgs[x][1]] == t {
        if op == ir.OP_SHL && f.vOp[x] == ir.OP_LSHR {
            let k = kc(ref f, t, eval.shl(allOnes(t), n));
            rw2(ref f, v, ir.OP_AND, 0, f.vArgs[x][0], k);
            return true;
        }
        if op == ir.OP_LSHR && f.vOp[x] == ir.OP_SHL {
            let k = kc(ref f, t, eval.lshr(allOnes(t), n));
            rw2(ref f, v, ir.OP_AND, 0, f.vArgs[x][0], k);
            return true;
        }
    }
    false
}

fn negZeroBits(int t) : int {
    if t == ir.F32 { return 2147483648; }
    eval.MIN_INT
}

fn combineICmp(ref ir.Func f, int v) : bool {
    let p = f.vAuxInt[v];
    let x = f.vArgs[v][0];
    let y = f.vArgs[v][1];
    let at = f.vType[x];
    if isConst(f, x) && !isConst(f, y) {
        rw2(ref f, v, ir.OP_ICMP, ir.swapped(p), y, x);
        return true;
    }
    if x == y {
        if p == ir.PRED_EQ || p == ir.PRED_SLE || p == ir.PRED_SGE || p == ir.PRED_ULE || p == ir.PRED_UGE {
            ref f.becomeConst(v, 1);
        } else {
            ref f.becomeConst(v, 0);
        }
        return true;
    }
    if !isConst(f, y) {
        // zext/sext on both sides from the same type
        let xo = f.vOp[x];
        if (xo == ir.OP_ZEXT || xo == ir.OP_SEXT) && xo == f.vOp[y] && f.vType[f.vArgs[x][0]] == f.vType[f.vArgs[y][0]] && f.vType[f.vArgs[x][0]] != ir.I1 {
            var q = p;
            if xo == ir.OP_ZEXT {
                if p == ir.PRED_SLT { q = ir.PRED_ULT; } else if p == ir.PRED_SLE { q = ir.PRED_ULE; } else if p == ir.PRED_SGT { q = ir.PRED_UGT; } else if p == ir.PRED_SGE { q = ir.PRED_UGE; }
            }
            rw2(ref f, v, ir.OP_ICMP, q, f.vArgs[x][0], f.vArgs[y][0]);
            return true;
        }
        return false;
    }
    let cy = eval.constBits(f, y);
    let maxU = eval.maxUnsigned(at);
    let maxS = eval.maxSigned(at);
    let minS = eval.mask(at, eval.minSigned(at));
    if at == ir.I1 {
        if (p == ir.PRED_EQ && cy == 1) || (p == ir.PRED_NE && cy == 0) {
            ref f.becomeCopy(v, x);
            return true;
        }
        if (p == ir.PRED_EQ && cy == 0) || (p == ir.PRED_NE && cy == 1) {
            rw1(ref f, v, ir.OP_NOT, 0, x);
            return true;
        }
        return false;
    }
    if p == ir.PRED_ULT {
        if cy == 0 { return setB(ref f, v, false); }
        if cy == 1 {
            let k = eval.constOfBits(ref f, at, 0);
            rw2(ref f, v, ir.OP_ICMP, ir.PRED_EQ, x, k);
            return true;
        }
    } else if p == ir.PRED_UGE {
        if cy == 0 { return setB(ref f, v, true); }
        if cy == 1 {
            let k = eval.constOfBits(ref f, at, 0);
            rw2(ref f, v, ir.OP_ICMP, ir.PRED_NE, x, k);
            return true;
        }
        let k = eval.constOfBits(ref f, at, cy - 1);
        rw2(ref f, v, ir.OP_ICMP, ir.PRED_UGT, x, k);
        return true;
    } else if p == ir.PRED_ULE {
        if cy == maxU { return setB(ref f, v, true); }
        if cy == 0 {
            rw2(ref f, v, ir.OP_ICMP, ir.PRED_EQ, x, y);
            return true;
        }
        let k = eval.constOfBits(ref f, at, cy + 1);
        rw2(ref f, v, ir.OP_ICMP, ir.PRED_ULT, x, k);
        return true;
    } else if p == ir.PRED_UGT {
        if cy == maxU { return setB(ref f, v, false); }
        if cy == 0 {
            rw2(ref f, v, ir.OP_ICMP, ir.PRED_NE, x, y);
            return true;
        }
    } else if p == ir.PRED_SLT {
        if cy == minS { return setB(ref f, v, false); }
    } else if p == ir.PRED_SGE {
        if cy == minS { return setB(ref f, v, true); }
        let k = eval.constOfBits(ref f, at, cy - 1);
        rw2(ref f, v, ir.OP_ICMP, ir.PRED_SGT, x, k);
        return true;
    } else if p == ir.PRED_SGT {
        if cy == maxS { return setB(ref f, v, false); }
    } else if p == ir.PRED_SLE {
        if cy == maxS { return setB(ref f, v, true); }
        let k = eval.constOfBits(ref f, at, cy + 1);
        rw2(ref f, v, ir.OP_ICMP, ir.PRED_SLT, x, k);
        return true;
    } else if p == ir.PRED_EQ || p == ir.PRED_NE {
        let xo = f.vOp[x];
        if xo == ir.OP_ADD {
            if isConst(f, f.vArgs[x][1]) {
                let c1 = eval.constBits(f, f.vArgs[x][1]);
                let k = eval.constOfBits(ref f, at, eval.mask(at, cy - c1));
                rw2(ref f, v, ir.OP_ICMP, p, f.vArgs[x][0], k);
                return true;
            }
        } else if xo == ir.OP_XOR {
            if isConst(f, f.vArgs[x][1]) {
                let c1 = eval.constBits(f, f.vArgs[x][1]);
                let k = eval.constOfBits(ref f, at, cy ^ c1);
                rw2(ref f, v, ir.OP_ICMP, p, f.vArgs[x][0], k);
                return true;
            }
        } else if xo == ir.OP_SUB {
            if cy == 0 {
                rw2(ref f, v, ir.OP_ICMP, p, f.vArgs[x][0], f.vArgs[x][1]);
                return true;
            }
        } else if xo == ir.OP_ZEXT || xo == ir.OP_SEXT {
            let src = f.vArgs[x][0];
            let st = f.vType[src];
            if !(st == ir.I1 && xo == ir.OP_SEXT) {
                let back = eval.mask(st, cy);
                if xo == ir.OP_ZEXT {
                    if back != cy { return setB(ref f, v, p == ir.PRED_NE); }
                } else {
                    if eval.mask(at, eval.signed(st, back)) != cy { return setB(ref f, v, p == ir.PRED_NE); }
                }
                let k = eval.constOfBits(ref f, st, back);
                rw2(ref f, v, ir.OP_ICMP, p, src, k);
                return true;
            }
        }
    }
    false
}

// the most bytes compareBytes compares inline (one word at -Os)
const COMPARE_INLINE = 16;

// compareBytes: memcmp(p, q, n) == 0 (or != 0), for a constant n of up to
// COMPARE_INLINE bytes, loads both sides as one or two words, which may
// overlap, and compares these: a string against a short literal needs no
// call, and the literal's words are constants.
fn compareBytes(view opt.Ctx c, ref ir.Func f, int v) : bool {
    let p = f.vAuxInt[v];
    if p != ir.PRED_EQ && p != ir.PRED_NE { return false; }
    let call = f.vArgs[v][0];
    if f.vOp[call] != ir.OP_CALL || f.vSym[call] != "memcmp" || f.vArgs[call].len() != 3 || f.vUses[call] != 1 || !isC(f, f.vArgs[v][1], 0) { return false; }
    if !isConst(f, f.vArgs[call][2]) { return false; }
    let n = eval.constBits(f, f.vArgs[call][2]);
    if n < 1 || n > COMPARE_INLINE { return false; }
    let w = if n >= 8 { 8 } else if n >= 4 { 4 } else if n >= 2 { 2 } else { 1 };
    if c.size && n != w { return false; }
    var t = if w == 8 { ir.I64 } else if w == 4 { ir.I32 } else if w == 2 { ir.I16 } else { ir.I8 };
    let a = f.vArgs[call][0];
    let b = f.vArgs[call][1];
    // the loads take the call's place: what is stored after it is not seen
    var x = opt.insertBefore1(ref f, call, ir.OP_LOAD, t, a);
    var y = opt.insertBefore1(ref f, call, ir.OP_LOAD, t, b);
    if n > w {
        let off = kc(ref f, ir.I64, n - w);
        let pa = opt.insertBefore2(ref f, call, ir.OP_PTRADD, ir.PTR, a, off);
        let pb = opt.insertBefore2(ref f, call, ir.OP_PTRADD, ir.PTR, b, off);
        var x1 = opt.insertBefore1(ref f, call, ir.OP_LOAD, t, pa);
        var y1 = opt.insertBefore1(ref f, call, ir.OP_LOAD, t, pb);
        if t == ir.I16 {
            // in 32 bits: x86-64 decodes 16-bit immediates slowly
            t = ir.I32;
            x = opt.insertBefore1(ref f, call, ir.OP_ZEXT, t, x);
            y = opt.insertBefore1(ref f, call, ir.OP_ZEXT, t, y);
            x1 = opt.insertBefore1(ref f, call, ir.OP_ZEXT, t, x1);
            y1 = opt.insertBefore1(ref f, call, ir.OP_ZEXT, t, y1);
        }
        let d0 = opt.insertBefore2(ref f, call, ir.OP_XOR, t, x, y);
        let d1 = opt.insertBefore2(ref f, call, ir.OP_XOR, t, x1, y1);
        x = opt.insertBefore2(ref f, call, ir.OP_OR, t, d0, d1);
        y = kc(ref f, t, 0);
    }
    rw2(ref f, v, ir.OP_ICMP, p, x, y);
    // nothing uses the call now
    ref f.becomeConst(call, 0);
    true
}

fn setB(ref ir.Func f, int v, bool b) : bool {
    ref f.becomeConst(v, if b { 1 } else { 0 });
    true
}

// loadConstGlobal folds a load from a read-only global at a constant
// offset (-1 if it can't).
fn loadConstGlobal(view opt.Ctx c, ref ir.Func f, int v) : int {
    var off = 0;
    var ok = true;
    let base = alias.ptrBaseOff(f, f.vArgs[v][0], ref off, ref ok);
    if !ok || f.vOp[base] != ir.OP_GLOBALADDR { return -1; }
    let gi = c.m.globalIndex(f.vSym[base]);
    if gi < 0 { return -1; }
    let g = c.m.globals[gi];
    if !g.readOnly || g.linkage == ir.LINK_IMPORT { return -1; }
    let n = ir.size(f.vType[v]);
    var size = g.size;
    if g.data.len() > size { size = g.data.len(); }
    if off < 0 || off + n > size { return -1; }
    var ri = 0;
    while ri < g.relOff.len() {
        let roff = g.relOff[ri];
        if roff < off + n && off < roff + 8 {
            if roff == off && n == 8 && f.vType[v] == ir.PTR {
                let sym = g.relSym[ri];
                var a = -1;
                if c.hasFunc(sym) {
                    a = ref f.newValue0(ir.OP_FUNCADDR, ir.PTR);
                } else if c.m.globalIndex(sym) >= 0 {
                    a = ref f.newValue0(ir.OP_GLOBALADDR, ir.PTR);
                } else {
                    return -1;
                }
                f.vSym[a] = sym;
                let e = f.entry();
                ref f.insertAt(e, f.numPhis(e), a);
                let add = g.relAddend[ri];
                if add != 0 {
                    let k = ref f.constIntValue(ir.I64, add);
                    return opt.insertBefore2(ref f, v, ir.OP_PTRADD, ir.PTR, a, k);
                }
                return a;
            }
            return -1;
        }
        ri += 1;
    }
    var x = 0;
    var i = 0;
    while i < n {
        var by = 0;
        if off + i < g.data.len() { by = int(g.data[off + i]); }
        x = x | (by << (8 * i));
        i += 1;
    }
    if f.vType[v] == ir.I1 && x > 1 { return -1; }
    eval.constOfBits(ref f, f.vType[v], x)
}

// highOnly reports whether all set bits of v lie at or above bit k.
fn highOnly(view ir.Func f, int v, int k) : bool {
    if f.vOp[v] == ir.OP_SHL && isConst(f, f.vArgs[v][1]) && f.vType[v] != ir.I1 {
        let c = eval.urem(eval.constBits(f, f.vArgs[v][1]), ir.bits(f.vType[v]));
        return c >= k;
    }
    false
}

// lowOnly reports whether all set bits of v lie below bit k.
fn lowOnly(view ir.Func f, int v, int k) : bool {
    if f.vOp[v] == ir.OP_ZEXT { return eval.intBits(f.vType[f.vArgs[v][0]]) <= k; }
    if f.vOp[v] == ir.OP_AND && isConst(f, f.vArgs[v][1]) {
        let m = eval.constBits(f, f.vArgs[v][1]);
        return k >= 64 || eval.lshr(m, k) == 0;
    }
    false
}

// combineBuild simplifies a VBuild of integer lanes, as the core.simd*
// intrinsics make them: each takes its vectors' lanes from the struct
// fields SROA splits into scalars, and puts its result's lanes back. A
// VBuild of one scalar in every lane is a VSplat, of the lanes of one
// vector, in order, that vector; a VBuild of the phis of one block (a vector carried around a loop lane by lane)
// becomes one vector phi, whose lanes replace the scalar phis.
// addrParts splits an address into a base and a constant byte offset.
fn addrParts(view ir.Func f, int p) : (int, int) {
    if f.vOp[p] == ir.OP_PTRADD && f.vOp[f.vArgs[p][1]] == ir.OP_CONST {
        return (f.vArgs[p][0], eval.constBits(f, f.vArgs[p][1]));
    }
    (p, 0)
}

fn posInBlock(view ir.Func f, int b, int v) : int {
    for i, w in f.bValues[b] {
        if w == v { return i; }
    }
    -1
}

// combineBuildLoads turns a VBuild of a 16-byte vector whose lanes are
// loads of consecutive elements (p, p+4, p+8, p+12 for four f32 lanes)
// into one vector load from p. The loads and the VBuild sit in one block
// with nothing between the first load and the VBuild that writes memory,
// so loading at the VBuild reads the same values.
fn combineBuildLoads(ref ir.Func f, int v) : bool {
    let t = f.vType[v];
    if ir.size(t) != 16 { return false; }
    let n = ir.lanes(t);
    let et = ir.elemType(t);
    let lb = ir.size(et);
    let as = f.vArgs[v].clone();
    if as.len() != n { return false; }
    let b = f.vBlock[v];
    var base = -1;
    var off0 = 0;
    for k, a in as {
        if f.vOp[a] != ir.OP_LOAD || f.vType[a] != et || f.vBlock[a] != b || f.vAuxInt[a] != 0 { return false; }
        let (pb, po) = addrParts(f, f.vArgs[a][0]);
        if k == 0 {
            // stack slots are SROA's to split into registers
            if f.vOp[pb] == ir.OP_ALLOCA { return false; }
            base = pb;
            off0 = po;
        } else if pb != base || po != off0 + k * lb {
            return false;
        }
    }
    let vi = posInBlock(f, b, v);
    var first = vi;
    for a in as {
        let i = posInBlock(f, b, a);
        if i < 0 || i > vi { return false; }
        if i < first { first = i; }
    }
    var i = first + 1;
    while i < vi {
        if ir.hasSideEffects(f.vOp[f.bValues[b][i]]) { return false; }
        i += 1;
    }
    rw1(ref f, v, ir.OP_LOAD, 0, f.vArgs[as[0]][0]);
    true
}

// combineStoreLanes: a run of stores of every lane of one 16-byte vector,
// lane k to p + k * lane size, starting with the lane-0 store v, becomes
// one vector store of the whole vector (the last store of the run is
// rewritten; dse removes the lane stores it covers). Between the first and
// the last store nothing else reads or writes memory.
fn combineStoreLanes(ref ir.Func f, int v) : bool {
    let x = f.vArgs[v][1];
    if f.vOp[x] != ir.OP_VEXTRACT || f.vAuxInt[x] != 0 || f.vAuxInt[v] != 0 { return false; }
    let src = f.vArgs[x][0];
    let t = f.vType[src];
    if ir.size(t) != 16 { return false; }
    let n = ir.lanes(t);
    let lb = ir.size(ir.elemType(t));
    let p0 = f.vArgs[v][0];
    let (base, off0) = addrParts(f, p0);
    if f.vOp[base] == ir.OP_ALLOCA { return false; }
    let b = f.vBlock[v];
    let vi = posInBlock(f, b, v);
    if vi < 0 { return false; }
    var seen = List<bool>();
    for k in 0..n { ref seen.push(k == 0); }
    var found = 1;
    var last = -1;
    var i = vi + 1;
    while i < f.bValues[b].len() && found < n {
        let w = f.bValues[b][i];
        let o = f.vOp[w];
        if o == ir.OP_STORE {
            let y = f.vArgs[w][1];
            if f.vOp[y] != ir.OP_VEXTRACT || f.vArgs[y][0] != src || f.vAuxInt[w] != 0 { return false; }
            let k = f.vAuxInt[y];
            if k < 0 || k >= n || seen[k] { return false; }
            let (pb, po) = addrParts(f, f.vArgs[w][0]);
            if pb != base || po != off0 + k * lb { return false; }
            seen[k] = true;
            found += 1;
            last = w;
        } else if ir.hasSideEffects(o) || ir.readsMemory(o) {
            return false;
        }
        i += 1;
    }
    if found != n { return false; }
    rw2(ref f, last, ir.OP_STORE, 0, p0, src);
    true
}

fn combineBuild(ref ir.Func f, int v) : bool {
    let t = f.vType[v];
    let n = ir.lanes(t);
    let as = f.vArgs[v].clone();
    if as.len() != n { return false; }
    let x0 = as[0];
    var splat = f.vOp[x0] != ir.OP_PHI;
    for a in as {
        if a != x0 { splat = false; }
    }
    if splat {
        rw1(ref f, v, ir.OP_VSPLAT, 0, x0);
        return true;
    }
    if f.vOp[x0] == ir.OP_VEXTRACT && f.vType[f.vArgs[x0][0]] == t {
        let src = f.vArgs[x0][0];
        var same = true;
        var k = 0;
        while k < n {
            let a = as[k];
            if f.vOp[a] != ir.OP_VEXTRACT || f.vArgs[a][0] != src || f.vAuxInt[a] != k { same = false; }
            k += 1;
        }
        if same {
            ref f.becomeCopy(v, src);
            return true;
        }
    }
    if f.vOp[x0] != ir.OP_PHI { return false; }
    let b = f.vBlock[x0];
    for a in as {
        if f.vOp[a] != ir.OP_PHI || f.vBlock[a] != b { return false; }
    }
    // each edge brings this same tuple of phis (a loop that leaves the
    // vector as it is), the lanes of one vector, or scalars that are not
    // phis of b (built into a vector at the end of that predecessor)
    let np = f.bPreds[b].len();
    var ins = List<int>();
    var j = 0;
    while j < np {
        var same = true;
        var lanesOf = -1;
        var phis = false;
        var k = 0;
        while k < n {
            let a = f.vArgs[as[k]][j];
            if a != as[k] { same = false; }
            if f.vOp[a] == ir.OP_PHI && f.vBlock[a] == b { phis = true; }
            if f.vOp[a] == ir.OP_VEXTRACT && f.vAuxInt[a] == k && f.vType[f.vArgs[a][0]] == t && (k == 0 || f.vArgs[a][0] == lanesOf) {
                lanesOf = f.vArgs[a][0];
            } else {
                lanesOf = -2;
            }
            k += 1;
        }
        if same {
            ref ins.push(-1);
        } else if lanesOf >= 0 {
            ref ins.push(lanesOf);
        } else if !phis {
            ref ins.push(-2);
        } else {
            return false;
        }
        j += 1;
    }
    let p = ref f.newValue0(ir.OP_PHI, t);
    f.vPos[p] = f.vPos[x0];
    ref f.insertAt(b, f.numPhis(b), p);
    j = 0;
    while j < np {
        var a = ins[j];
        if a == -1 {
            a = p;
        } else if a == -2 {
            var ls = List<int>();
            var k = 0;
            while k < n {
                ref ls.push(f.vArgs[as[k]][j]);
                k += 1;
            }
            a = ref f.append(f.bPreds[b][j], ir.OP_VBUILD, t, ls);
            f.vPos[a] = f.vPos[v];
        }
        ref f.addArg(p, a);
        j += 1;
    }
    // the scalar phis' uses take the new phi's lanes
    var lanes = List<int>();
    var at = f.numPhis(b);
    var k = 0;
    while k < n {
        let e = ref f.newValue1(ir.OP_VEXTRACT, ir.elemType(t), p);
        f.vAuxInt[e] = k;
        f.vPos[e] = f.vPos[x0];
        ref f.insertAt(b, at, e);
        ref lanes.push(e);
        at += 1;
        k += 1;
    }
    var old = List<int>();
    for a in as { ref old.push(a); }
    var bi = 0;
    while bi < f.blocks.len() {
        let bb = f.blocks[bi];
        var vi = 0;
        while vi < f.bValues[bb].len() {
            let u = f.bValues[bb][vi];
            var i = 0;
            while u != p && i < f.vArgs[u].len() {
                let m = indexIn(old, f.vArgs[u][i]);
                if m >= 0 && u != lanes[m] { ref f.setArg(u, i, lanes[m]); }
                i += 1;
            }
            vi += 1;
        }
        var ci = 0;
        while ci < f.bControls[bb].len() {
            let m = indexIn(old, f.bControls[bb][ci]);
            if m >= 0 {
                f.vUses[old[m]] -= 1;
                f.bControls[bb][ci] = lanes[m];
                f.vUses[lanes[m]] += 1;
            }
            ci += 1;
        }
        bi += 1;
    }
    true
}

// phiOfKnownConds replaces a boolean phi's incoming compare by a constant
// on an edge that decides it: lowered || and && bring the condition their
// predecessor branched on, which is true (or false) on that edge. Left as
// the compare, its value would be kept as a byte and tested again, and the
// predecessor could not branch on the compare's flags.
fn phiOfKnownConds(ref ir.Func f, int v) : bool {
    let b = f.vBlock[v];
    var changed = false;
    var j = 0;
    while j < f.vArgs[v].len() {
        let a = f.vArgs[v][j];
        let p = f.bPreds[b][j];
        j += 1;
        if (f.vOp[a] != ir.OP_ICMP && f.vOp[a] != ir.OP_FCMP) || f.bKind[p] != ir.BLOCK_IF || f.bControls[p][0] != a { continue; }
        if f.bSuccs[p][0] == f.bSuccs[p][1] { continue; }
        let k = eval.constOfBits(ref f, ir.I1, if f.bSuccs[p][0] == b { 1 } else { 0 });
        ref f.setArg(v, j - 1, k);
        changed = true;
    }
    changed
}

// phiOfFloats retypes an integer phi that only carries a float's bits (its
// incoming values are bitcasts of floats, constants or itself, and its
// uses bitcast it back): SROA gives a struct copied whole, before inlining
// shows how it is read, integer lanes (an f32x4 accumulated in a loop), and
// as floats the lanes stay in vector registers and phiOfLanes and
// combineBuild can rebuild the vector phi.
fn phiOfFloats(ref ir.Func f, int v) : bool {
    let ft = if f.vType[v] == ir.I32 { ir.F32 } else { ir.F64 };
    var floats = 0;
    for a in f.vArgs[v] {
        if f.vOp[a] == ir.OP_BITCAST && f.vType[f.vArgs[a][0]] == ft {
            floats += 1;
        } else if f.vOp[a] != ir.OP_CONST && a != v {
            return false;
        }
    }
    if floats == 0 { return false; }
    var users = List<int>();
    var stores = List<int>();
    if !onlyFloatUses(f, v, ft, ref users, ref stores) { return false; }
    let q = ref f.newValue0(ir.OP_PHI, ft);
    f.vPos[q] = f.vPos[v];
    let b = f.vBlock[v];
    ref f.insertAt(b, f.numPhis(b), q);
    for a in f.vArgs[v].clone() {
        if a == v {
            ref f.addArg(q, q);
        } else if f.vOp[a] == ir.OP_CONST {
            ref f.addArg(q, eval.constOfBits(ref f, ft, eval.constBits(f, a)));
        } else {
            ref f.addArg(q, f.vArgs[a][0]);
        }
    }
    // the bitcasts back become the float phi, the stores store it; v is
    // left for DCE
    for u in users { ref f.becomeCopy(u, q); }
    for u in stores { ref f.setArg(u, 1, q); }
    true
}

// loadOfFloats makes an integer load whose every use bitcasts it to a
// float a float load (the same SROA lanes, read where a float is wanted):
// it then goes straight to an SSE register, or into the instruction.
fn loadOfFloats(ref ir.Func f, int v) : bool {
    let ft = if f.vType[v] == ir.I32 { ir.F32 } else { ir.F64 };
    var users = List<int>();
    var stores = List<int>();
    if !onlyFloatUses(f, v, ft, ref users, ref stores) { return false; }
    f.vType[v] = ft;
    for u in users { ref f.becomeCopy(u, v); }
    true
}

// floatCastSources marks, by value id, the values some bitcast to f32 or f64
// reads: the only candidates for phiOfFloats and loadOfFloats. Values made
// later in the sweep are past its end and wait for the next sweep.
fn floatCastSources(view ir.Func f) : List<bool> {
    var marks = util.bools(f.numValues(), false);
    for b in f.blocks {
        for u in f.bValues[b] {
            if f.vOp[u] == ir.OP_BITCAST && (f.vType[u] == ir.F32 || f.vType[u] == ir.F64) { marks[f.vArgs[u][0]] = true; }
        }
    }
    marks
}

// onlyFloatUses reports whether v's every use other than v itself (a phi's
// own input) is a bitcast to ft, at least one, or the value a store
// writes (the same bytes as a float), and leaves the bitcasts in users and
// the stores in stores.
fn onlyFloatUses(view ir.Func f, int v, int ft, ref List<int> users, ref List<int> stores) : bool {
    var uses = 0;
    for b in f.blocks {
        for u in f.bValues[b] {
            var hits = 0;
            for a in f.vArgs[u] {
                if a == v { hits += 1; }
            }
            if hits == 0 { continue; }
            uses += hits;
            if u == v { continue; }
            if f.vOp[u] == ir.OP_STORE && hits == 1 && f.vArgs[u][1] == v {
                ref stores.push(u);
            } else if f.vOp[u] == ir.OP_BITCAST && f.vType[u] == ft {
                ref users.push(u);
            } else {
                return false;
            }
        }
        for c in f.bControls[b] {
            if c == v { return false; }
        }
    }
    users.len() > 0 && uses == f.vUses[v]
}

// phiOfLanes turns a scalar phi whose incoming values are lane k of
// vectors (or constants, splatted in their predecessor) into lane k of a
// vector phi, so the lanes are extracted once after the join instead of
// on every edge: a vector accumulated in a loop and read as scalars after
// it no longer pays its lane extractions on every iteration. It applies
// only when every extract it replaces has no other use, and reuses a
// vector phi of b with the same incoming values.
fn phiOfLanes(ref ir.Func f, int v) : bool {
    let b = f.vBlock[v];
    let np = f.bPreds[b].len();
    if np < 2 || f.vArgs[v].len() != np { return false; }
    var k = -1;
    var vt = -1;
    var extracts = 0;
    for a in f.vArgs[v] {
        if f.vOp[a] == ir.OP_VEXTRACT {
            let src = f.vArgs[a][0];
            if k >= 0 && (f.vAuxInt[a] != k || f.vType[src] != vt) { return false; }
            k = f.vAuxInt[a];
            vt = f.vType[src];
            if f.vUses[a] != 1 { return false; }
            extracts += 1;
        } else if f.vOp[a] != ir.OP_CONST {
            return false;
        }
    }
    if extracts == 0 || ir.elemType(vt) != f.vType[v] { return false; }
    // the vector each edge brings
    var ins = List<int>();
    var j = 0;
    while j < np {
        let a = f.vArgs[v][j];
        if f.vOp[a] == ir.OP_VEXTRACT {
            ref ins.push(f.vArgs[a][0]);
        } else {
            let pb = f.bPreds[b][j];
            var sp = -1;
            for w in f.bValues[pb] {
                // a vector of the predecessor whose lane k is a
                if f.vType[w] == vt && ((f.vOp[w] == ir.OP_VSPLAT && f.vArgs[w][0] == a) || (f.vOp[w] == ir.OP_VBUILD && f.vArgs[w][k] == a)) { sp = w; }
            }
            if sp < 0 {
                sp = ref f.append1(pb, ir.OP_VSPLAT, vt, a);
                f.vPos[sp] = f.vPos[v];
            }
            ref ins.push(sp);
        }
        j += 1;
    }
    var p = -1;
    let nph = f.numPhis(b);
    var i = 0;
    while i < nph && p < 0 {
        let w = f.bValues[b][i];
        if f.vType[w] == vt && f.vArgs[w].len() == np {
            var same = true;
            j = 0;
            while j < np {
                if f.vArgs[w][j] != ins[j] { same = false; }
                j += 1;
            }
            if same { p = w; }
        }
        i += 1;
    }
    if p < 0 {
        p = ref f.newValue0(ir.OP_PHI, vt);
        f.vPos[p] = f.vPos[v];
        ref f.insertAt(b, nph, p);
        for x in ins { ref f.addArg(p, x); }
    }
    let e = ref f.newValue1(ir.OP_VEXTRACT, f.vType[v], p);
    f.vAuxInt[e] = k;
    f.vPos[e] = f.vPos[v];
    ref f.insertAt(b, f.numPhis(b), e);
    // v's uses take the lane; v itself is left for DCE
    var bi = 0;
    while bi < f.blocks.len() {
        let bb = f.blocks[bi];
        bi += 1;
        var vi = 0;
        while vi < f.bValues[bb].len() {
            let u = f.bValues[bb][vi];
            vi += 1;
            if u == e { continue; }
            var ai = 0;
            while ai < f.vArgs[u].len() {
                if f.vArgs[u][ai] == v { ref f.setArg(u, ai, e); }
                ai += 1;
            }
        }
        var ci = 0;
        while ci < f.bControls[bb].len() {
            if f.bControls[bb][ci] == v {
                f.vUses[v] -= 1;
                f.bControls[bb][ci] = e;
                f.vUses[e] += 1;
            }
            ci += 1;
        }
    }
    true
}

fn indexIn(view List<int> xs, int x) : int {
    var i = 0;
    while i < xs.len() {
        if xs[i] == x { return i; }
        i += 1;
    }
    -1
}

// widenCompares undoes one of instCombine's canonical forms where it costs
// a register. instCombine compares the narrow value (x == 35 for
// zext(x) == 35), which is one instruction less when the extension dies,
// but when the extension has other uses, x and zext(x) are then both live
// from there on: an interpreter's `switch (opcode = *pc++)` with a few
// `opcode == K` in its arms kept the byte and the int in two registers (or
// two stack slots) across the whole dispatch. Where every use of x other
// than its one zero-extension z is an equality or unsigned compare with a
// constant that z dominates, those compare z instead, and x lives only
// from its definition to z. It runs after the last instCombine.
fn widenCompares(ref ir.Func f) : bool {
    var cands = List<int>();
    for b in f.blocks {
        for z in f.bValues[b] {
            if f.vOp[z] != ir.OP_ZEXT { continue; }
            let x = f.vArgs[z][0];
            if f.vType[x] == ir.I1 || f.vOp[x] == ir.OP_CONST || f.vBlock[x] != b { continue; }
            ref cands.push(z);
        }
    }
    if cands.len() == 0 { return false; }
    let ui = analysis.users(f);
    var changed = false;
    for z in cands {
        let x = f.vArgs[z][0];
        let us = ui.valueUsers(x);
        if us.len() < 2 || ui.controlCount(x) != 0 { continue; }
        let b = f.vBlock[z];
        let zi = f.bValues[b].indexOf(z) ?? -1;
        var ok = true;
        for u in us {
            if u == z { continue; }
            let wider = f.vOp[u] == ir.OP_ZEXT && ir.size(f.vType[u]) > ir.size(f.vType[z]);
            if !wider {
                if f.vOp[u] != ir.OP_ICMP || f.vArgs[u][0] != x || f.vOp[f.vArgs[u][1]] != ir.OP_CONST {
                    ok = false;
                    break;
                }
                let p = f.vAuxInt[u];
                if p != ir.PRED_EQ && p != ir.PRED_NE && p < ir.PRED_ULT {
                    ok = false;
                    break;
                }
            }
            if f.vBlock[u] == b && (f.bValues[b].indexOf(u) ?? -1) < zi {
                ok = false;
                break;
            }
        }
        if !ok { continue; }
        let st = f.vType[x];
        let cmps = us.toList();
        for u in cmps {
            if u == z { continue; }
            if f.vOp[u] == ir.OP_ZEXT {
                rw1(ref f, u, ir.OP_ZEXT, 0, z);
                changed = true;
                continue;
            }
            let k = eval.constOfBits(ref f, f.vType[z], eval.mask(st, eval.constBits(f, f.vArgs[u][1])));
            rw2(ref f, u, ir.OP_ICMP, f.vAuxInt[u], z, k);
            changed = true;
        }
    }
    changed
}
