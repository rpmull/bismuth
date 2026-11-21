// arm64_div: division and remainder by constants on AArch64 (a port of
// compiler/backend/arm64_div.go), without sdiv/udiv: shifts for powers of
// two, else a multiply by a magic number (Granlund and Montgomery;
// Hacker's Delight 10-1 and 10-10). 8- and 16-bit values are divided as
// 32-bit ones, extended first, as a64Div does.

import mir.ir;
import mir.eval;
import mbe.mir;
import mbe.isel;
import mbe.arm64_mir as am;
import mbe.arm64_isel as ai;
import marm64.arm64;

fn newGPR(ref isel.FB fb) : int { ref fb.mf.newVreg(mir.CLS_GPR) }

fn movImm8(ref isel.FB fb, int d, int x) {
    var ins = am.mi(am.MA_MOVIMM, 0, 8, mir.regOp(d), mir.noOp(), mir.noOp(), mir.noOp());
    ins.imm = x;
    isel.emit(ref fb, ins);
}

// a64DivConst lowers v (an SDiv, UDiv, SRem or URem by the constant c)
// into d where that pays; it reports false to leave v to a64Div.
fn a64DivConst(ref isel.FB fb, view ir.Func f, int v, int d, int c) : bool {
    let t = f.vType[v];
    let op = f.vOp[v];
    let signed = op == ir.OP_SDIV || op == ir.OP_SREM;
    let rem = op == ir.OP_SREM || op == ir.OP_UREM;
    let sz = ai.a64sz(t);
    let nb = sz * 8;
    if !signed {
        let uc = eval.mask(t, c);
        if eval.ule(uc, 1) { return false; }
        let x = ai.a64Extend(ref fb, f, f.vArgs[v][0], false);
        let k = eval.isPow2(uc);
        if k >= 0 {
            if rem {
                ai.aluImm(ref fb, am.A64_AND, sz, d, x, uc - 1);
            } else {
                ai.aluImm(ref fb, am.A64_LSR, sz, d, x, k);
            }
            return true;
        }
        let q = a64UDivMagic(ref fb, x, uc, sz);
        if rem {
            a64MulSub(ref fb, d, q, uc, x, sz);
        } else {
            isel.copy(ref fb, d, q);
        }
        return true;
    }
    let sc = ir.normInt(t, c);
    if sc == 0 || sc == 1 || sc == -1 || sc == eval.MIN_INT || (nb == 32 && sc == -2147483648) { return false; }
    let x = ai.a64Extend(ref fb, f, f.vArgs[v][0], true);
    var abs = sc;
    if abs < 0 { abs = -abs; }
    let k = eval.isPow2(abs);
    if k >= 0 {
        // biased = x + ((x >> (nb-1)) >>> (nb-k)); q = biased >> k
        let sign = newGPR(ref fb);
        ai.aluImm(ref fb, am.A64_ASR, sz, sign, x, nb - 1);
        let biased = newGPR(ref fb);
        ai.aluRegSh(ref fb, am.A64_ADD, sz, biased, x, sign, arm64.LSR, nb - k);
        if rem {
            // r = x - (biased & -2^k)
            var mask = eval.shl(-1, k);
            if sz == 4 { mask = mask & 0xffffffff; }
            let m = newGPR(ref fb);
            ai.aluImm(ref fb, am.A64_AND, sz, m, biased, mask);
            ai.aluReg(ref fb, am.A64_SUB, sz, d, x, m);
            return true;
        }
        if sc > 0 {
            ai.aluImm(ref fb, am.A64_ASR, sz, d, biased, k);
            return true;
        }
        let q = newGPR(ref fb);
        ai.aluImm(ref fb, am.A64_ASR, sz, q, biased, k);
        ai.ins2(ref fb, am.MA_UNARY, am.A64_NEG, sz, mir.regOp(d), mir.regOp(q));
        return true;
    }
    let m = isel.signedMagic(sc, nb);
    let s = isel.signedMagicShift(sc, nb);
    let mr = newGPR(ref fb);
    movImm8(ref fb, mr, m);
    var q = newGPR(ref fb);
    if nb == 32 {
        // the high half of the 64-bit product of sign-extended x and m
        let xs = newGPR(ref fb);
        ai.a64ExtTo(ref fb, xs, x, 8, 32, true);
        let p = newGPR(ref fb);
        ai.aluReg(ref fb, am.A64_MUL, 8, p, xs, mr);
        ai.aluImm(ref fb, am.A64_ASR, 8, q, p, 32);
    } else {
        ai.ins3(ref fb, am.MA_MULH, 1, 8, mir.regOp(q), mir.regOp(x), mir.regOp(mr));
    }
    if sc > 0 && m < 0 {
        let q2 = newGPR(ref fb);
        ai.aluReg(ref fb, am.A64_ADD, sz, q2, q, x);
        q = q2;
    } else if sc < 0 && m > 0 {
        let q2 = newGPR(ref fb);
        ai.aluReg(ref fb, am.A64_SUB, sz, q2, q, x);
        q = q2;
    }
    if s > 0 {
        let q2 = newGPR(ref fb);
        ai.aluImm(ref fb, am.A64_ASR, sz, q2, q, s);
        q = q2;
    }
    // round towards zero: add one when the quotient is negative
    if rem {
        let q2 = newGPR(ref fb);
        ai.aluRegSh(ref fb, am.A64_ADD, sz, q2, q, q, arm64.LSR, nb - 1);
        a64MulSub(ref fb, d, q2, sc, x, sz);
        return true;
    }
    ai.aluRegSh(ref fb, am.A64_ADD, sz, d, q, q, arm64.LSR, nb - 1);
    true
}

// t64 is the IR integer type of an AArch64 operation size.
fn t64(int sz) : int { if sz == 8 { ir.I64 } else { ir.I32 } }

// a64MulSub emits d = x - q*c.
fn a64MulSub(ref isel.FB fb, int d, int q, int c, int x, int sz) {
    let cr = newGPR(ref fb);
    ai.a64MovImm(ref fb, cr, t64(sz), c);
    isel.emit(ref fb, am.mi(am.MA_MADD, 1, sz, mir.regOp(d), mir.regOp(q), mir.regOp(cr), mir.regOp(x)));
}

// div128 sets q and r to the quotient and remainder of (hi << 64 | lo) / d
// for hi < d (Go's bits.Div64).
fn div128(int hi0, int lo0, int d, ref int q, ref int rr) {
    var hi = hi0;
    var lo = lo0;
    q = 0;
    var i = 0;
    while i < 64 {
        let top = hi < 0;
        hi = (hi << 1) | eval.lshr(lo, 63);
        lo = lo << 1;
        q = q << 1;
        if top || eval.uge(hi, d) {
            hi = hi - d;
            q = q | 1;
        }
        i += 1;
    }
    rr = hi;
}

// a64UDivMagic returns floor(x / c) for an unsigned x of sz bytes and c
// > 1 not a power of two. A 32-bit x is zero-extended to 64 bits first.
fn a64UDivMagic(ref isel.FB fb, int x, int c, int sz) : int {
    let nb = sz * 8;
    let l = isel.bitLen(c - 1); // 2^(l-1) < c < 2^l
    var xw = x;
    if sz == 4 {
        xw = newGPR(ref fb);
        ai.a64ExtTo(ref fb, xw, x, 8, 32, false);
    }
    // m = ceil(2^(nb+s) / c) < 2^nb with m*c - 2^(nb+s) <= 2^s gives
    // floor(x/c) = (x*m) >> (nb+s) for every x < 2^nb.
    var s = 0;
    while s < l {
        var q = 0;
        var rr = 0;
        if nb == 64 {
            div128(1 << s, 0, c, ref q, ref rr);
        } else {
            q = eval.udiv(eval.shl(1, 32 + s), c);
            rr = eval.urem(eval.shl(1, 32 + s), c);
        }
        if rr == 0 || q == -1 || (nb == 32 && eval.uge(q + 1, 4294967296)) || eval.ugt(c - rr, 1 << s) {
            s += 1;
            continue;
        }
        let mr = newGPR(ref fb);
        movImm8(ref fb, mr, q + 1);
        let hi = newGPR(ref fb);
        if nb == 64 {
            ai.ins3(ref fb, am.MA_MULH, 0, 8, mir.regOp(hi), mir.regOp(xw), mir.regOp(mr));
            if s == 0 { return hi; }
            let out = newGPR(ref fb);
            ai.aluImm(ref fb, am.A64_LSR, 8, out, hi, s);
            return out;
        }
        ai.aluReg(ref fb, am.A64_MUL, 8, hi, xw, mr);
        let out = newGPR(ref fb);
        ai.aluImm(ref fb, am.A64_LSR, 8, out, hi, 32 + s);
        return out;
    }
    // m = 2^nb + mlo needs nb+1 bits: t1 = mulhi(x, mlo),
    // q = (t1 + ((x - t1) >> 1)) >> (l-1).
    let h = eval.shl(1, l) - c;
    var mlo = 0;
    if nb == 64 {
        var q = 0;
        var rr = 0;
        div128(h, 0, c, ref q, ref rr);
        mlo = q + 1;
    } else {
        mlo = (eval.udiv(h << 32, c) + 1) & 0xffffffff;
    }
    let mr = newGPR(ref fb);
    movImm8(ref fb, mr, mlo);
    let t1 = newGPR(ref fb);
    if nb == 64 {
        ai.ins3(ref fb, am.MA_MULH, 0, 8, mir.regOp(t1), mir.regOp(xw), mir.regOp(mr));
    } else {
        let p = newGPR(ref fb);
        ai.aluReg(ref fb, am.A64_MUL, 8, p, xw, mr);
        ai.aluImm(ref fb, am.A64_LSR, 8, t1, p, 32);
    }
    let diff = newGPR(ref fb);
    ai.aluReg(ref fb, am.A64_SUB, nb / 8, diff, xw, t1);
    let sum = newGPR(ref fb);
    ai.aluRegSh(ref fb, am.A64_ADD, nb / 8, sum, t1, diff, arm64.LSR, 1);
    let out = newGPR(ref fb);
    ai.aluImm(ref fb, am.A64_LSR, nb / 8, out, sum, l - 1);
    out
}
