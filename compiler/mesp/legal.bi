// mesp.legal: makes a function's IR fit a 32-bit register machine (the
// ESP32 chips) before instruction selection.
//
// Every i64 and f64 value becomes two i32 ones, its low and high words, so
// the optimizer's own passes then fold, share and delete the halves (the
// high half of an index nothing reads goes away). What stays 64 bits wide
// is a parameter, a call's result, a call's argument and a returned value:
// PairLo and PairHi take the words of the first two and Pair joins two
// words for the others.
//
// What the machine has no instruction for becomes a call of a C function by
// the name GCC's own runtime gives it (__divdi3, __adddf3): std's
// softfp_esp.bi defines them for a program of its own, and the program an
// object is linked into has them (docs/esp32.md). On the chips without a
// floating-point unit f32 is an i32 too.
//
// Pointers are 32 bits in a register and 8 bytes in memory, as on every
// target: a load reads the low word and a store clears the high one
// (rv32 and xtensa selection do that); mwasm.wptr.widen has run, so a
// pointer that is only copied keeps all 8 bytes.

import util;
import mir.ir;
import mir.analysis;

// Lg is the state of one function's legalization.
struct Lg {
    // the low and high words of each i64 or f64 value (-1: not made yet)
    List<int> lo;
    List<int> hi;
    // whether f32 values are i32 ones (no FPU)
    bool soft;
    // whether the chip has a compare-and-swap (or LR and SC)
    bool cas;
    // where new values go: after this value
    int after;
    int pos;
    List<int> dead;
    List<int> dbl;    // parameters and calls of 64 bits
    // branches on an ordered i64 comparison (splitBranch): the block, the
    // predicate and the words al, ah, bl, bh, six ints each
    List<int> brs;
}

fn wide(int t) : bool { t == ir.I64 || t == ir.F64 }

// put places value x after the last placed one.
fn put(ref ir.Func f, ref Lg g, int x) : int {
    f.vPos[x] = g.pos;
    ref f.insertAt(f.vBlock[g.after], f.index(g.after) + 1, x);
    g.after = x;
    x
}

fn k32(ref ir.Func f, int x) : int { ref f.constIntValue(ir.I32, x) }

fn op1(ref ir.Func f, ref Lg g, int op, int t, int a) : int { put(ref f, ref g, ref f.newValue1(op, t, a)) }
fn op2(ref ir.Func f, ref Lg g, int op, int t, int a, int b) : int { put(ref f, ref g, ref f.newValue2(op, t, a, b)) }
fn bin(ref ir.Func f, ref Lg g, int op, int a, int b) : int { op2(ref f, ref g, op, ir.I32, a, b) }
fn sel(ref ir.Func f, ref Lg g, int c, int a, int b) : int { put(ref f, ref g, ref f.newValue3(ir.OP_SELECT, ir.I32, c, a, b)) }

fn cmp(ref ir.Func f, ref Lg g, int pred, int a, int b) : int {
    let x = ref f.newValue2(ir.OP_ICMP, ir.I1, a, b);
    f.vAuxInt[x] = pred;
    put(ref f, ref g, x)
}

fn zx(ref ir.Func f, ref Lg g, int c) : int { op1(ref f, ref g, ir.OP_ZEXT, ir.I32, c) }

// lo and hi are the words of the i64 or f64 value v.
fn lo(ref ir.Func f, ref Lg g, int v) : int { word(ref f, ref g, v, false) }
fn hi(ref ir.Func f, ref Lg g, int v) : int { word(ref f, ref g, v, true) }

fn word(ref ir.Func f, ref Lg g, int v, bool high) : int {
    if v < g.lo.len() && g.lo[v] >= 0 { return if high { g.hi[v] } else { g.lo[v] }; }
    if f.vOp[v] == ir.OP_CONST {
        let x = if f.vType[v] == ir.F64 { ir.float64Bits(f.vAuxFloat[v]) } else { f.vAuxInt[v] };
        let a = k32(ref f, x);
        let b = k32(ref f, x >> 32);
        if v < g.lo.len() {
            g.lo[v] = a;
            g.hi[v] = b;
        }
        return if high { b } else { a };
    }
    // not reached in dominance order (an unreachable block): undefined
    let u = ref f.newValue0(ir.OP_UNDEF, ir.I32);
    ref f.placeConst(u);
    u
}

// pair is the i64 value v as one value again, for a call or a return.
fn pair(ref ir.Func f, ref Lg g, int v) : int {
    let a = lo(ref f, ref g, v);
    let b = hi(ref f, ref g, v);
    op2(ref f, ref g, ir.OP_PAIR, ir.I64, a, b)
}

// call makes a call of the C function name, whose i64 arguments are pairs.
fn call(ref ir.Func f, ref Lg g, str name, int ret, view List<int> args) : int {
    var ps = List<int>();
    for a in args { ref ps.push(f.vType[a]); }
    var s = ir.newSig(ps, ret);
    s.cabi = true;
    let v = ref f.newValue(ir.OP_CALL, ret, args);
    f.vSym[v] = name;
    f.vSig[v] = ref f.addSig(s);
    put(ref f, ref g, v)
}

// setPair gives v its words from a call c that returns 64 bits.
fn fromCall(ref ir.Func f, ref Lg g, int v, int c) {
    let a = op1(ref f, ref g, ir.OP_PAIRLO, ir.I32, c);
    let b = op1(ref f, ref g, ir.OP_PAIRHI, ir.I32, c);
    g.lo[v] = a;
    g.hi[v] = b;
}

fn drop(ref Lg g, int v) { ref g.dead.push(v); }

// become makes v (not 64 bits wide) a copy of w.
fn become(ref ir.Func f, int v, int w) { ref f.becomeCopy(v, w); }

// orderOf is the order-comparison predicate's strict form, on signed or
// unsigned words as p compares.
fn strictOf(int p) : int {
    match p {
        3 => ir.PRED_SLT,
        5 => ir.PRED_SGT,
        7 => ir.PRED_ULT,
        9 => ir.PRED_UGT,
        _ => p,
    }
}

// unsignedOf is p comparing unsigned words.
fn unsignedOf(int p) : int { if p >= ir.PRED_SLT && p <= ir.PRED_SGE { p + 4 } else { p } }

// isZero reports whether v is the constant 0.
fn isZero(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && f.vType[v] == ir.I32 && ir.normInt(ir.I32, f.vAuxInt[v]) == 0 }

fn zero64(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CONST && f.vAuxInt[v] == 0 }

// icmp64 is the I1 of an i64 comparison.
fn icmp64(ref ir.Func f, ref Lg g, int p, int a, int b) : int {
    let al = lo(ref f, ref g, a);
    let ah = hi(ref f, ref g, a);
    let bl = lo(ref f, ref g, b);
    let bh = hi(ref f, ref g, b);
    if p == ir.PRED_EQ || p == ir.PRED_NE {
        let x = if isZero(f, bl) { al } else { bin(ref f, ref g, ir.OP_XOR, al, bl) };
        let y = if isZero(f, bh) { ah } else { bin(ref f, ref g, ir.OP_XOR, ah, bh) };
        let o = bin(ref f, ref g, ir.OP_OR, x, y);
        return cmp(ref f, ref g, p, o, k32(ref f, 0));
    }
    if (p == ir.PRED_SLT || p == ir.PRED_SGE) && isZero(f, bl) && isZero(f, bh) { return cmp(ref f, ref g, p, ah, bh); }
    let e = cmp(ref f, ref g, ir.PRED_EQ, ah, bh);
    let l = cmp(ref f, ref g, unsignedOf(p), al, bl);
    let h = cmp(ref f, ref g, strictOf(p), ah, bh);
    put(ref f, ref g, ref f.newValue3(ir.OP_SELECT, ir.I1, e, l, h))
}

// fcmpCall is the I1 of a comparison of two f64 (or, without an FPU, f32)
// values by GCC's helpers: each returns an int that compares with 0 as the
// operands do, and one that makes the comparison false for a NaN.
fn fcmpCall(ref ir.Func f, ref Lg g, int p0, int a, int b, bool d) : int {
    var p = p0;
    // the integer predicates' names for the same comparisons (eval.fcmp)
    if p < ir.PRED_FEQ { p = if p <= ir.PRED_NE { p + ir.PRED_FEQ } else if p <= ir.PRED_SGE { p - ir.PRED_SLT + ir.PRED_FLT } else { p - ir.PRED_ULT + ir.PRED_FLT }; }
    let n = match p {
        10 => "eq",
        11 => "ne",
        12 => "lt",
        13 => "le",
        14 => "gt",
        15 => "ge",
        _ => "unord",
    };
    let x = if d { pair(ref f, ref g, a) } else { a };
    let y = if d { pair(ref f, ref g, b) } else { b };
    let r = call(ref f, ref g, "__{n}{if d { "df" } else { "sf" }}2", ir.I32, [x, y]);
    let q = match p {
        10 => ir.PRED_EQ,
        11 => ir.PRED_NE,
        12 => ir.PRED_SLT,
        13 => ir.PRED_SLE,
        14 => ir.PRED_SGT,
        15 => ir.PRED_SGE,
        16 => ir.PRED_NE,
        _ => ir.PRED_EQ,
    };
    cmp(ref f, ref g, q, r, k32(ref f, 0))
}

// mulWide sets v's words to the 64-bit product of two i32 values (signed
// if s).
fn mulWide(ref ir.Func f, ref Lg g, int v, int a, int b, bool s) {
    g.lo[v] = bin(ref f, ref g, ir.OP_MUL, a, b);
    let h = bin(ref f, ref g, ir.OP_UMULH, a, b);
    if s { f.vAuxInt[h] = 1; }
    g.hi[v] = h;
}

// extOf is the i32 (or narrower) value the i64 value v extends with op, as
// an i32, or -1.
fn extOf(ref ir.Func f, ref Lg g, int v, int op) : int {
    if f.vOp[v] == op && ir.size(f.vType[f.vArgs[v][0]]) <= 4 { return lo(ref f, ref g, v); }
    if f.vOp[v] == ir.OP_CONST {
        let x = f.vAuxInt[v];
        if op == ir.OP_SEXT && x == ir.normInt(ir.I32, x) { return lo(ref f, ref g, v); }
        if op == ir.OP_ZEXT && x == ir.mask(ir.I32, x) { return lo(ref f, ref g, v); }
    }
    -1
}

// arith64 gives the i64 value v its words.
fn arith64(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let args = f.vArgs[v].clone();
    if op == ir.OP_MUL || op == ir.OP_UMULH {
        if op == ir.OP_UMULH {
            let c = call(ref f, ref g, "__bi_umulh64", ir.I64, [pair(ref f, ref g, args[0]), pair(ref f, ref g, args[1])]);
            fromCall(ref f, ref g, v, c);
            return;
        }
        for e in [ir.OP_SEXT, ir.OP_ZEXT] {
            let x = extOf(ref f, ref g, args[0], e);
            let y = extOf(ref f, ref g, args[1], e);
            if x >= 0 && y >= 0 {
                mulWide(ref f, ref g, v, x, y, e == ir.OP_SEXT);
                return;
            }
        }
        let al = lo(ref f, ref g, args[0]);
        let ah = hi(ref f, ref g, args[0]);
        let bl = lo(ref f, ref g, args[1]);
        let bh = hi(ref f, ref g, args[1]);
        g.lo[v] = bin(ref f, ref g, ir.OP_MUL, al, bl);
        let h = bin(ref f, ref g, ir.OP_UMULH, al, bl);
        let x = bin(ref f, ref g, ir.OP_MUL, al, bh);
        let y = bin(ref f, ref g, ir.OP_MUL, ah, bl);
        let s = bin(ref f, ref g, ir.OP_ADD, h, x);
        g.hi[v] = bin(ref f, ref g, ir.OP_ADD, s, y);
        return;
    }
    if op >= ir.OP_SDIV && op <= ir.OP_UREM {
        let n = match op {
            9 => "__divdi3",
            10 => "__udivdi3",
            11 => "__moddi3",
            _ => "__umoddi3",
        };
        let c = call(ref f, ref g, n, ir.I64, [pair(ref f, ref g, args[0]), pair(ref f, ref g, args[1])]);
        fromCall(ref f, ref g, v, c);
        return;
    }
    let al = lo(ref f, ref g, args[0]);
    let ah = hi(ref f, ref g, args[0]);
    if op == ir.OP_NOT {
        g.lo[v] = op1(ref f, ref g, ir.OP_NOT, ir.I32, al);
        g.hi[v] = op1(ref f, ref g, ir.OP_NOT, ir.I32, ah);
        return;
    }
    if op == ir.OP_NEG {
        g.lo[v] = op1(ref f, ref g, ir.OP_NEG, ir.I32, al);
        let b = zx(ref f, ref g, cmp(ref f, ref g, ir.PRED_NE, al, k32(ref f, 0)));
        let n = op1(ref f, ref g, ir.OP_NEG, ir.I32, ah);
        g.hi[v] = bin(ref f, ref g, ir.OP_SUB, n, b);
        return;
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        shift64(ref f, ref g, v, op, al, ah, args[1]);
        return;
    }
    let bl = lo(ref f, ref g, args[1]);
    let bh = hi(ref f, ref g, args[1]);
    if op == ir.OP_ADD {
        // a constant whose low word is 0 carries nothing
        let l = bin(ref f, ref g, ir.OP_ADD, al, bl);
        g.lo[v] = l;
        if isZero(f, bl) {
            g.hi[v] = bin(ref f, ref g, ir.OP_ADD, ah, bh);
            return;
        }
        let k = zx(ref f, ref g, cmp(ref f, ref g, ir.PRED_ULT, l, bl));
        // x - 1: the borrow is x's low word being 0
        let h = bin(ref f, ref g, ir.OP_ADD, ah, bh);
        g.hi[v] = bin(ref f, ref g, ir.OP_ADD, h, k);
        return;
    }
    if op == ir.OP_SUB {
        g.lo[v] = bin(ref f, ref g, ir.OP_SUB, al, bl);
        let k = zx(ref f, ref g, cmp(ref f, ref g, ir.PRED_ULT, al, bl));
        let h = bin(ref f, ref g, ir.OP_SUB, ah, bh);
        g.hi[v] = bin(ref f, ref g, ir.OP_SUB, h, k);
        return;
    }
    // And, Or, Xor
    g.lo[v] = bin(ref f, ref g, op, al, bl);
    g.hi[v] = bin(ref f, ref g, op, ah, bh);
}

// amount32 is a shift amount as an i32.
fn amount32(ref ir.Func f, ref Lg g, int s) : int {
    let t = f.vType[s];
    if t == ir.I64 { return lo(ref f, ref g, s); }
    if t == ir.I32 { return s; }
    op1(ref f, ref g, ir.OP_ZEXT, ir.I32, s)
}

fn shift64(ref ir.Func f, ref Lg g, int v, int op, int al, int ah, int s) {
    let sh = op;
    if f.vOp[s] == ir.OP_CONST {
        let n = f.vAuxInt[s] & 63;
        if n == 0 {
            g.lo[v] = al;
            g.hi[v] = ah;
        } else if op == ir.OP_SHL {
            if n >= 32 {
                g.lo[v] = k32(ref f, 0);
                g.hi[v] = if n == 32 { al } else { bin(ref f, ref g, ir.OP_SHL, al, k32(ref f, n - 32)) };
                return;
            }
            g.lo[v] = bin(ref f, ref g, ir.OP_SHL, al, k32(ref f, n));
            let x = bin(ref f, ref g, ir.OP_SHL, ah, k32(ref f, n));
            let y = bin(ref f, ref g, ir.OP_LSHR, al, k32(ref f, 32 - n));
            g.hi[v] = bin(ref f, ref g, ir.OP_OR, x, y);
        } else {
            let top = if op == ir.OP_LSHR { k32(ref f, 0) } else { bin(ref f, ref g, ir.OP_ASHR, ah, k32(ref f, 31)) };
            if n >= 32 {
                g.lo[v] = if n == 32 { ah } else { bin(ref f, ref g, op, ah, k32(ref f, n - 32)) };
                g.hi[v] = top;
                return;
            }
            let x = bin(ref f, ref g, ir.OP_LSHR, al, k32(ref f, n));
            let y = bin(ref f, ref g, ir.OP_SHL, ah, k32(ref f, 32 - n));
            g.lo[v] = bin(ref f, ref g, ir.OP_OR, x, y);
            g.hi[v] = bin(ref f, ref g, op, ah, k32(ref f, n));
        }
        return;
    }
    // n = s mod 64; by n mod 32 first, then a word's move if n has bit 5.
    // The bits that cross words move by 32 - n in two steps, 1 and 31 - n,
    // so n = 0 moves none of them
    let n = amount32(ref f, ref g, s);
    let m = bin(ref f, ref g, ir.OP_AND, n, k32(ref f, 31));
    let r = bin(ref f, ref g, ir.OP_XOR, m, k32(ref f, 31));
    let big = cmp(ref f, ref g, ir.PRED_NE, bin(ref f, ref g, ir.OP_AND, n, k32(ref f, 32)), k32(ref f, 0));
    if op == ir.OP_SHL {
        let l = bin(ref f, ref g, sh, al, m);
        let h = bin(ref f, ref g, sh, ah, m);
        let c = bin(ref f, ref g, ir.OP_LSHR, bin(ref f, ref g, ir.OP_LSHR, al, k32(ref f, 1)), r);
        let h2 = bin(ref f, ref g, ir.OP_OR, h, c);
        g.lo[v] = sel(ref f, ref g, big, k32(ref f, 0), l);
        g.hi[v] = sel(ref f, ref g, big, l, h2);
        return;
    }
    let h = bin(ref f, ref g, sh, ah, m);
    let l = bin(ref f, ref g, ir.OP_LSHR, al, m);
    let c = bin(ref f, ref g, ir.OP_SHL, bin(ref f, ref g, ir.OP_SHL, ah, k32(ref f, 1)), r);
    let l2 = bin(ref f, ref g, ir.OP_OR, l, c);
    let top = if op == ir.OP_LSHR { k32(ref f, 0) } else { bin(ref f, ref g, ir.OP_ASHR, ah, k32(ref f, 31)) };
    g.lo[v] = sel(ref f, ref g, big, h, l2);
    g.hi[v] = sel(ref f, ref g, big, top, h);
}

// bswap32 reverses the bytes of an i32.
fn bswap32(ref ir.Func f, ref Lg g, int x) : int {
    // swap neighbours, then halves
    let m = k32(ref f, 0xFF00FF);
    let a = bin(ref f, ref g, ir.OP_SHL, bin(ref f, ref g, ir.OP_AND, x, m), k32(ref f, 8));
    let b = bin(ref f, ref g, ir.OP_AND, bin(ref f, ref g, ir.OP_LSHR, x, k32(ref f, 8)), m);
    let c = bin(ref f, ref g, ir.OP_OR, a, b);
    let h = bin(ref f, ref g, ir.OP_SHL, c, k32(ref f, 16));
    let l = bin(ref f, ref g, ir.OP_LSHR, c, k32(ref f, 16));
    bin(ref f, ref g, ir.OP_OR, h, l)
}

// ctz32 is 32 less the leading zeros of the ones below x's lowest one.
fn ctz32(ref ir.Func f, ref Lg g, int x) : int {
    let n = op1(ref f, ref g, ir.OP_NOT, ir.I32, x);
    let d = bin(ref f, ref g, ir.OP_ADD, x, k32(ref f, -1));
    let c = clz32(ref f, ref g, bin(ref f, ref g, ir.OP_AND, n, d));
    bin(ref f, ref g, ir.OP_SUB, k32(ref f, 32), c)
}

fn clz32(ref ir.Func f, ref Lg g, int x) : int {
    // RV32IMC counts no zeros
    if g.soft { return call(ref f, ref g, "__bi_clz32", ir.I32, [x]); }
    op1(ref f, ref g, ir.OP_CLZ, ir.I32, x)
}

fn bits64(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let l = lo(ref f, ref g, f.vArgs[v][0]);
    let h = hi(ref f, ref g, f.vArgs[v][0]);
    if op == ir.OP_BSWAP {
        g.lo[v] = bswap32(ref f, ref g, h);
        g.hi[v] = bswap32(ref f, ref g, l);
        return;
    }
    // the word looked at first, and the other's count when that is 0
    let a = if op == ir.OP_CLZ { h } else { l };
    let b = if op == ir.OP_CLZ { l } else { h };
    let ca = if op == ir.OP_CLZ { clz32(ref f, ref g, a) } else { ctz32(ref f, ref g, a) };
    let cb = if op == ir.OP_CLZ { clz32(ref f, ref g, b) } else { ctz32(ref f, ref g, b) };
    let cb2 = bin(ref f, ref g, ir.OP_ADD, cb, k32(ref f, 32));
    let z = cmp(ref f, ref g, ir.PRED_NE, a, k32(ref f, 0));
    g.lo[v] = sel(ref f, ref g, z, ca, cb2);
    g.hi[v] = k32(ref f, 0);
}

// narrowInt is integer value x of a type up to 32 bits as an i32, sign- or
// zero-extended.
fn toI32(ref ir.Func f, ref Lg g, int x, bool s) : int {
    if f.vType[x] == ir.I32 { return x; }
    op1(ref f, ref g, if s { ir.OP_SEXT } else { ir.OP_ZEXT }, ir.I32, x)
}

// ptrOff is p + n bytes.
fn ptrOff(ref ir.Func f, ref Lg g, int p, int n) : int {
    let k = k32(ref f, n);
    op2(ref f, ref g, ir.OP_PTRADD, ir.PTR, p, k)
}

fn loadWords(ref ir.Func f, ref Lg g, int v, int p) {
    let a = op1(ref f, ref g, ir.OP_LOAD, ir.I32, p);
    let q = ptrOff(ref f, ref g, p, 4);
    let b = op1(ref f, ref g, ir.OP_LOAD, ir.I32, q);
    g.lo[v] = a;
    g.hi[v] = b;
}

fn storeWords(ref ir.Func f, ref Lg g, int p, int a, int b) {
    op2(ref f, ref g, ir.OP_STORE, ir.VOID, p, a);
    let q = ptrOff(ref f, ref g, p, 4);
    op2(ref f, ref g, ir.OP_STORE, ir.VOID, q, b);
}

// float ops on f64, and on f32 without an FPU: calls.
fn floatOp(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let d = f.vType[v] == ir.F64;
    let args = f.vArgs[v].clone();
    if op == ir.OP_FNEG || op == ir.OP_FABS {
        // the sign bit
        let x = if d { hi(ref f, ref g, args[0]) } else { args[0] };
        let r = if op == ir.OP_FNEG { bin(ref f, ref g, ir.OP_XOR, x, k32(ref f, 0x80000000)) } else { bin(ref f, ref g, ir.OP_AND, x, k32(ref f, 0x7FFFFFFF)) };
        if d {
            g.lo[v] = lo(ref f, ref g, args[0]);
            g.hi[v] = r;
            drop(ref g, v);
        } else {
            f.vType[v] = ir.I32;
            become(ref f, v, r);
        }
        return;
    }
    if op == ir.OP_FMIN || op == ir.OP_FMAX {
        // a NaN operand gives the other one; else x < y ? x : y
        let c = fcmpCall(ref f, ref g, if op == ir.OP_FMIN { ir.PRED_FLT } else { ir.PRED_FGT }, args[0], args[1], d);
        let u = fcmpCall(ref f, ref g, ir.PRED_FUNO, args[1], args[1], d);
        let k = op2(ref f, ref g, ir.OP_OR, ir.I1, c, u);
        if d {
            g.lo[v] = sel(ref f, ref g, k, lo(ref f, ref g, args[0]), lo(ref f, ref g, args[1]));
            g.hi[v] = sel(ref f, ref g, k, hi(ref f, ref g, args[0]), hi(ref f, ref g, args[1]));
            drop(ref g, v);
        } else {
            let r = sel(ref f, ref g, k, args[0], args[1]);
            f.vType[v] = ir.I32;
            become(ref f, v, r);
        }
        return;
    }
    var as = List<int>();
    for a in args { ref as.push(if d { pair(ref f, ref g, a) } else { a }); }
    let x = if d { "df" } else { "sf" };
    let n = match op {
        21 => "__add{x}3",
        22 => "__sub{x}3",
        23 => "__mul{x}3",
        24 => "__div{x}3",
        _ => if d { "__bi_sqrt64" } else { "__bi_sqrt32" },
    };
    let c = call(ref f, ref g, n, if d { ir.I64 } else { ir.I32 }, as);
    if d {
        fromCall(ref f, ref g, v, c);
        drop(ref g, v);
    } else {
        f.vType[v] = ir.I32;
        become(ref f, v, c);
    }
}

// intToFloat and floatToInt: the conversions with a 64-bit side, and all
// of them without an FPU.
fn intToFloat(ref ir.Func f, ref Lg g, int v) {
    let s = f.vOp[v] == ir.OP_SITOFP;
    let d = f.vType[v] == ir.F64;
    let a = f.vArgs[v][0];
    let w = f.vType[a] == ir.I64;
    let x = if w { pair(ref f, ref g, a) } else { toI32(ref f, ref g, a, s) };
    if !d && !w && !g.soft {
        if x != a {
            // before the conversion, where the operand has to be
            let b = f.vBlock[v];
            ref f.bValues[b].remove(f.index(x));
            ref f.insertAt(b, f.index(v), x);
            ref f.setArg(v, 0, x);
        }
        return;
    }
    let n = "__float{if s { "" } else { "un" }}{if w { "di" } else { "si" }}{if d { "df" } else { "sf" }}";
    let c = call(ref f, ref g, n, if d { ir.I64 } else if g.soft { ir.I32 } else { ir.F32 }, [x]);
    if d {
        fromCall(ref f, ref g, v, c);
        drop(ref g, v);
    } else {
        if g.soft { f.vType[v] = ir.I32; }
        become(ref f, v, c);
    }
}

fn floatToInt(ref ir.Func f, ref Lg g, int v, bool d) {
    let s = f.vOp[v] == ir.OP_FPTOSI;
    let t = f.vType[v];
    let w = t == ir.I64;
    let a = f.vArgs[v][0];
    if !d && !w && !g.soft {
        if t == ir.I32 { return; }
        let x = op1(ref f, ref g, f.vOp[v], ir.I32, a);
        let r = op1(ref f, ref g, ir.OP_TRUNC, t, x);
        become(ref f, v, r);
        return;
    }
    let x = if d { pair(ref f, ref g, a) } else { a };
    let n = "__fix{if s { "" } else { "uns" }}{if d { "df" } else { "sf" }}{if w { "di" } else { "si" }}";
    let c = call(ref f, ref g, n, if w { ir.I64 } else { ir.I32 }, [x]);
    if w {
        fromCall(ref f, ref g, v, c);
        drop(ref g, v);
    } else if t == ir.I32 {
        become(ref f, v, c);
    } else {
        let r = op1(ref f, ref g, ir.OP_TRUNC, t, c);
        become(ref f, v, r);
    }
}

// atomics: 64-bit ones are GCC's __atomic_*_8 calls (order 5: sequentially
// consistent); the narrower read-modify-writes are std's, made of the
// compare-and-swap the selection has (rv32, xtensa).
fn atomicOp(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let args = f.vArgs[v].clone();
    let t = if op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICCAS { f.vType[args[1]] } else { f.vType[v] };
    let five = k32(ref f, 5);
    if t == ir.I64 {
        if op == ir.OP_ATOMICLOAD {
            fromCall(ref f, ref g, v, call(ref f, ref g, "__atomic_load_8", ir.I64, [args[0], five]));
        } else if op == ir.OP_ATOMICSTORE {
            call(ref f, ref g, "__atomic_store_8", ir.VOID, [args[0], pair(ref f, ref g, args[1]), five]);
        } else if op == ir.OP_ATOMICCAS {
            let x = pair(ref f, ref g, args[1]);
            let y = pair(ref f, ref g, args[2]);
            let c = call(ref f, ref g, "__sync_bool_compare_and_swap_8", ir.I32, [args[0], x, y]);
            become(ref f, v, cmp(ref f, ref g, ir.PRED_NE, c, k32(ref f, 0)));
            return;
        } else {
            let n = if op == ir.OP_ATOMICADD { "__atomic_fetch_add_8" } else { "__atomic_exchange_8" };
            fromCall(ref f, ref g, v, call(ref f, ref g, n, ir.I64, [args[0], pair(ref f, ref g, args[1]), five]));
        }
        drop(ref g, v);
        return;
    }
    if op == ir.OP_ATOMICLOAD { return; }
    if op == ir.OP_ATOMICSTORE { return; }
    if op == ir.OP_ATOMICCAS && (t == ir.I32 || t == ir.PTR) {
        if g.cas { return; }
        let x = if t == ir.PTR { op1(ref f, ref g, ir.OP_BITCAST, ir.I32, args[1]) } else { args[1] };
        let y = if t == ir.PTR { op1(ref f, ref g, ir.OP_BITCAST, ir.I32, args[2]) } else { args[2] };
        let c = call(ref f, ref g, "__bi_cas32", ir.I32, [args[0], x, y]);
        become(ref f, v, cmp(ref f, ref g, ir.PRED_NE, c, k32(ref f, 0)));
        return;
    }
    // a pointer's low word; a narrow value as the i32 the helper takes
    let bits = if t == ir.I32 || t == ir.PTR { 32 } else { ir.bits(t) };
    var as = List<int>();
    ref as.push(args[0]);
    var i = 1;
    while i < args.len() {
        let a = args[i];
        ref as.push(if t == ir.PTR { op1(ref f, ref g, ir.OP_BITCAST, ir.I32, a) } else { toI32(ref f, ref g, a, false) });
        i += 1;
    }
    let n = if op == ir.OP_ATOMICADD { "add" } else if op == ir.OP_ATOMICXCHG { "xchg" } else { "cas" };
    let c = call(ref f, ref g, "__bi_atomic_{n}{bits}", ir.I32, as);
    if op == ir.OP_ATOMICCAS {
        become(ref f, v, cmp(ref f, ref g, ir.PRED_NE, c, k32(ref f, 0)));
    } else if t == ir.I32 {
        become(ref f, v, c);
    } else {
        become(ref f, v, op1(ref f, ref g, if t == ir.PTR { ir.OP_BITCAST } else { ir.OP_TRUNC }, t, c));
    }
}

// INLINE_COPY is the most bytes a copy of a known size takes as loads and
// stores rather than a call of memcpy (word by word: every chip reads and
// writes unaligned words of its data memory).
const INLINE_COPY = 32;

fn memOp(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let d = f.vArgs[v][0];
    let s = f.vArgs[v][1];
    let n = f.vArgs[v][2];
    if f.vOp[n] == ir.OP_CONST && f.vAuxInt[n] >= 0 && f.vAuxInt[n] <= INLINE_COPY {
        let k = f.vAuxInt[n];
        var offs = List<int>();
        var types = List<int>();
        var i = 0;
        while i < k {
            let t = if k - i >= 4 { ir.I32 } else if k - i >= 2 { ir.I16 } else { ir.I8 };
            ref offs.push(i);
            ref types.push(t);
            i += ir.size(t);
        }
        if op == ir.OP_MEMSET {
            if f.vOp[s] == ir.OP_CONST {
                let b = f.vAuxInt[s] & 255;
                let pat = b * 0x1010101;
                for j, o in offs {
                    let c = ref f.constIntValue(types[j], pat);
                    let q = if o == 0 { d } else { ptrOff(ref f, ref g, d, o) };
                    op2(ref f, ref g, ir.OP_STORE, ir.VOID, q, c);
                }
                drop(ref g, v);
                return;
            }
        } else {
            // every load before the first store, as memmove needs
            var xs = List<int>();
            for j, o in offs {
                let q = if o == 0 { s } else { ptrOff(ref f, ref g, s, o) };
                ref xs.push(op1(ref f, ref g, ir.OP_LOAD, types[j], q));
            }
            for j, o in offs {
                let q = if o == 0 { d } else { ptrOff(ref f, ref g, d, o) };
                op2(ref f, ref g, ir.OP_STORE, ir.VOID, q, xs[j]);
            }
            drop(ref g, v);
            return;
        }
    }
    let name = if op == ir.OP_MEMSET { "memset" } else if op == ir.OP_MEMCPY { "memcpy" } else { "memmove" };
    let x = if op == ir.OP_MEMSET { toI32(ref f, ref g, s, false) } else { s };
    call(ref f, ref g, name, ir.PTR, [d, x, amount32(ref f, ref g, n)]);
    drop(ref g, v);
}

// callOp gives a call pairs for its i64 and f64 arguments and takes the
// words of such a result.
fn callOp(ref ir.Func f, ref Lg g, int v) {
    // the pairs go before the call
    let k = f.index(v);
    let b = f.vBlock[v];
    if f.vArgs[v].len() > 0 {
        var i = 0;
        var at = k;
        while i < f.vArgs[v].len() {
            let a = f.vArgs[v][i];
            if wide(f.vType[a]) {
                let x = lo(ref f, ref g, a);
                let y = hi(ref f, ref g, a);
                let p = ref f.newValue2(ir.OP_PAIR, ir.I64, x, y);
                f.vPos[p] = g.pos;
                // a constant made in this block moves the call
                at = f.index(v);
                ref f.insertAt(b, at, p);
                ref f.setArg(v, i, p);
            }
            i += 1;
        }
    }
    g.after = v;
    let t = f.vType[v];
    if wide(t) {
        ref g.dbl.push(v);
        fromCall(ref f, ref g, v, v);
    } else if t == ir.F32 && g.soft {
        f.vType[v] = ir.I32;
    }
}

// value legalizes value v (not a phi).
fn value(ref ir.Func f, ref Lg g, int v) {
    let op = f.vOp[v];
    let t = f.vType[v];
    let na = f.vArgs[v].len();
    if op == ir.OP_CONST {
        // f32 bits as an i32; 64-bit constants are made where they are used
        if t == ir.F32 && g.soft {
            let x = ir.float32Bits(f.vAuxFloat[v]);
            f.vType[v] = ir.I32;
            f.vAuxFloat[v] = 0.0;
            f.vAuxInt[v] = ir.normInt(ir.I32, x);
        } else if wide(t) {
            lo(ref f, ref g, v);
            drop(ref g, v);
        }
        return;
    }
    if op == ir.OP_PARAM {
        if wide(t) {
            ref g.dbl.push(v);
            fromCall(ref f, ref g, v, v);
        } else if t == ir.F32 && g.soft {
            f.vType[v] = ir.I32;
        }
        return;
    }
    if op == ir.OP_UNDEF {
        if wide(t) {
            let u = put(ref f, ref g, ref f.newValue0(ir.OP_UNDEF, ir.I32));
            g.lo[v] = u;
            g.hi[v] = u;
            drop(ref g, v);
        } else if t == ir.F32 && g.soft {
            f.vType[v] = ir.I32;
        }
        return;
    }
    if op == ir.OP_CALL || op == ir.OP_CALLIND {
        callOp(ref f, ref g, v);
        return;
    }
    if op >= ir.OP_ATOMICLOAD && op <= ir.OP_ATOMICCAS {
        atomicOp(ref f, ref g, v);
        return;
    }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        memOp(ref f, ref g, v);
        return;
    }
    if op == ir.OP_COPY {
        if wide(t) {
            g.lo[v] = lo(ref f, ref g, f.vArgs[v][0]);
            g.hi[v] = hi(ref f, ref g, f.vArgs[v][0]);
            drop(ref g, v);
        } else if t == ir.F32 && g.soft {
            f.vType[v] = ir.I32;
        }
        return;
    }
    if op == ir.OP_SELECT {
        if wide(t) {
            let c = f.vArgs[v][0];
            let a = f.vArgs[v][1];
            let b = f.vArgs[v][2];
            g.lo[v] = sel(ref f, ref g, c, lo(ref f, ref g, a), lo(ref f, ref g, b));
            g.hi[v] = sel(ref f, ref g, c, hi(ref f, ref g, a), hi(ref f, ref g, b));
            drop(ref g, v);
        } else if t == ir.F32 && g.soft {
            f.vType[v] = ir.I32;
        }
        return;
    }
    if op == ir.OP_LOAD {
        if wide(t) {
            loadWords(ref f, ref g, v, f.vArgs[v][0]);
            drop(ref g, v);
        } else if t == ir.F32 && g.soft {
            f.vType[v] = ir.I32;
        }
        return;
    }
    if op == ir.OP_STORE {
        let x = f.vArgs[v][1];
        if wide(f.vType[x]) {
            let a = lo(ref f, ref g, x);
            let b = hi(ref f, ref g, x);
            storeWords(ref f, ref g, f.vArgs[v][0], a, b);
            drop(ref g, v);
        }
        return;
    }
    if op == ir.OP_PTRADD {
        let i = f.vArgs[v][1];
        if wide(f.vType[i]) { ref f.setArg(v, 1, lo(ref f, ref g, i)); }
        return;
    }
    if op == ir.OP_ICMP {
        let a = f.vArgs[v][0];
        if !wide(f.vType[a]) { return; }
        let y = f.vArgs[v][1];
        let p = f.vAuxInt[v];
        let b = f.vBlock[v];
        if p > ir.PRED_NE && f.vUses[v] == 1 && f.bKind[b] == ir.BLOCK_IF && f.bControls[b][0] == v && !zero64(f, y) {
            for x in [b, p, lo(ref f, ref g, a), hi(ref f, ref g, a), lo(ref f, ref g, y), hi(ref f, ref g, y)] { ref g.brs.push(x); }
            drop(ref g, v);
            return;
        }
        become(ref f, v, icmp64(ref f, ref g, p, a, y));
        return;
    }
    if op == ir.OP_FCMP {
        let a = f.vArgs[v][0];
        let d = f.vType[a] == ir.F64;
        if d || g.soft { become(ref f, v, fcmpCall(ref f, ref g, f.vAuxInt[v], a, f.vArgs[v][1], d)); }
        return;
    }
    if op == ir.OP_CLZ || op == ir.OP_CTZ || op == ir.OP_BSWAP {
        if t == ir.I64 {
            bits64(ref f, ref g, v);
            drop(ref g, v);
        } else if op == ir.OP_CLZ {
            if g.soft { become(ref f, v, clz32(ref f, ref g, f.vArgs[v][0])); }
        } else if op == ir.OP_CTZ {
            become(ref f, v, ctz32(ref f, ref g, f.vArgs[v][0]));
        } else if op == ir.OP_BSWAP {
            become(ref f, v, bswap32(ref f, ref g, f.vArgs[v][0]));
        }
        return;
    }
    if op >= ir.OP_FADD && op <= ir.OP_FMAX {
        if t == ir.F64 || g.soft {
            floatOp(ref f, ref g, v);
        } else if op == ir.OP_FDIV || op == ir.OP_FSQRT {
            var as = List<int>();
            for a in f.vArgs[v] { ref as.push(a); }
            become(ref f, v, call(ref f, ref g, if op == ir.OP_FDIV { "__divsf3" } else { "__bi_sqrt32" }, ir.F32, as));
        } else if op == ir.OP_FMIN || op == ir.OP_FMAX {
            let x = f.vArgs[v][0];
            let y = f.vArgs[v][1];
            let c = op2(ref f, ref g, ir.OP_FCMP, ir.I1, x, y);
            f.vAuxInt[c] = if op == ir.OP_FMIN { ir.PRED_FLT } else { ir.PRED_FGT };
            let u = op2(ref f, ref g, ir.OP_FCMP, ir.I1, y, y);
            f.vAuxInt[u] = ir.PRED_FUNO;
            let k = op2(ref f, ref g, ir.OP_OR, ir.I1, c, u);
            become(ref f, v, put(ref f, ref g, ref f.newValue3(ir.OP_SELECT, ir.F32, k, x, y)));
        }
        return;
    }
    if op == ir.OP_SITOFP || op == ir.OP_UITOFP {
        intToFloat(ref f, ref g, v);
        return;
    }
    if op == ir.OP_FPTOSI || op == ir.OP_FPTOUI {
        floatToInt(ref f, ref g, v, f.vType[f.vArgs[v][0]] == ir.F64);
        return;
    }
    if op == ir.OP_FPEXT {
        let c = call(ref f, ref g, "__extendsfdf2", ir.I64, [f.vArgs[v][0]]);
        fromCall(ref f, ref g, v, c);
        drop(ref g, v);
        return;
    }
    if op == ir.OP_FPTRUNC {
        let c = call(ref f, ref g, "__truncdfsf2", if g.soft { ir.I32 } else { ir.F32 }, [pair(ref f, ref g, f.vArgs[v][0])]);
        if g.soft { f.vType[v] = ir.I32; }
        become(ref f, v, c);
        return;
    }
    if op == ir.OP_SEXT || op == ir.OP_ZEXT {
        if t == ir.I64 {
            let x = toI32(ref f, ref g, f.vArgs[v][0], op == ir.OP_SEXT);
            g.lo[v] = x;
            g.hi[v] = if op == ir.OP_ZEXT { k32(ref f, 0) } else { bin(ref f, ref g, ir.OP_ASHR, x, k32(ref f, 31)) };
            drop(ref g, v);
        }
        return;
    }
    if op == ir.OP_TRUNC {
        let a = f.vArgs[v][0];
        if wide(f.vType[a]) {
            let x = lo(ref f, ref g, a);
            if t == ir.I32 { become(ref f, v, x); } else { ref f.setArg(v, 0, x); }
        }
        return;
    }
    if op == ir.OP_BITCAST {
        let a = f.vArgs[v][0];
        let at = f.vType[a];
        if wide(t) {
            if wide(at) {
                g.lo[v] = lo(ref f, ref g, a);
                g.hi[v] = hi(ref f, ref g, a);
            } else {
                g.lo[v] = if at == ir.PTR { op1(ref f, ref g, ir.OP_BITCAST, ir.I32, a) } else { a };
                g.hi[v] = k32(ref f, 0);
            }
            drop(ref g, v);
        } else if wide(at) {
            let x = lo(ref f, ref g, a);
            if t == ir.PTR { ref f.setArg(v, 0, x); } else { become(ref f, v, x); }
        } else if g.soft && (t == ir.F32 || at == ir.F32) {
            // an i32 either way
            if t == ir.F32 { f.vType[v] = ir.I32; }
            become(ref f, v, a);
        }
        return;
    }
    if op == ir.OP_CPUID {
        ref f.becomeConst(v, 0);
        return;
    }
    if op == ir.OP_ALLOCA || op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR || op == ir.OP_FENCE { return; }
    if t == ir.I64 && op != ir.OP_STACKALLOC {
        arith64(ref f, ref g, v);
        drop(ref g, v);
        return;
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        // the amount as an i32
        let s = f.vArgs[v][1];
        if wide(f.vType[s]) { ref f.setArg(v, 1, lo(ref f, ref g, s)); }
        return;
    }
    if wide(t) || na > 0 && ir.isVec(f.vType[f.vArgs[v][0]]) || op == ir.OP_STACKALLOC {
        panic("esp32: {f.name}: {ir.opName(op)} of {ir.typeName(t)} is not supported");
    }
}

// splitBranch makes block b's branch on an i64 comparison a branch on the
// high words' being different, then one on the high words' order or, when
// they are equal, on the low words'.
fn splitBranch(ref ir.Func f, int b, int p, int al, int ah, int bl, int bh) {
    let st = f.bSuccs[b][0];
    let sf = f.bSuccs[b][1];
    let it = f.edgePredIndex(b, 0);
    let jf = f.edgePredIndex(b, 1);
    let hb = ref f.newBlock(ir.BLOCK_IF);
    let lb = ref f.newBlock(ir.BLOCK_IF);
    f.bLikely[lb] = f.bLikely[b];
    f.bLikely[hb] = f.bLikely[b];
    f.bPos[hb] = f.bPos[b];
    f.bPos[lb] = f.bPos[b];
    f.bSuccs[b] = List<int>();
    ref f.setControl(b, endCmp(ref f, b, ir.PRED_NE, ah, bh));
    f.bLikely[b] = 0;
    ref f.addEdge(b, hb);
    ref f.addEdge(b, lb);
    ref f.setControl(hb, endCmp(ref f, hb, strictOf(p), ah, bh));
    ref f.setControl(lb, endCmp(ref f, lb, unsignedOf(p), al, bl));
    ref f.bSuccs[hb].push(st);
    ref f.bSuccs[hb].push(sf);
    ref f.bSuccs[lb].push(st);
    ref f.bSuccs[lb].push(sf);
    f.bPreds[st][it] = hb;
    f.bPreds[sf][jf] = hb;
    dupPred(ref f, st, it, lb);
    dupPred(ref f, sf, jf, lb);
}

// endCmp is a comparison at the end of block b.
fn endCmp(ref ir.Func f, int b, int p, int x, int y) : int {
    let c = ref f.newValue2(ir.OP_ICMP, ir.I1, x, y);
    f.vAuxInt[c] = p;
    f.vBlock[c] = b;
    ref f.bValues[b].push(c);
    c
}

// legalize rewrites f; soft is set for the chips without an FPU, cas for
// those with a compare-and-swap.
fn legalize(ref ir.Func f, bool soft, bool cas) {
    ref f.computeUses();
    let n0 = f.numValues();
    var g = Lg { lo: util.ints(n0, -1), hi: util.ints(n0, -1), soft: soft, cas: cas, after: -1, pos: 0, dead: List<int>(), dbl: List<int>(), brs: List<int>() };
    var bs = analysis.rpo(f);
    var seen = util.bools(f.numBlocks(), false);
    for b in bs { seen[b] = true; }
    for b in f.blocks {
        if !seen[b] { ref bs.push(b); }
    }
    // the 64-bit phis' words first: their arguments may come later
    var phis = List<int>();
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_PHI { continue; }
            if f.vType[v] == ir.F32 && soft { f.vType[v] = ir.I32; }
            if !wide(f.vType[v]) { continue; }
            ref phis.push(v);
            let at = f.index(v) + 1;
            let l = ref f.newValue0(ir.OP_PHI, ir.I32);
            let h = ref f.newValue0(ir.OP_PHI, ir.I32);
            f.vPos[l] = f.vPos[v];
            f.vPos[h] = f.vPos[v];
            ref f.insertAt(b, at, l);
            ref f.insertAt(b, at + 1, h);
            g.lo[v] = l;
            g.hi[v] = h;
        }
    }
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if v >= n0 || f.vOp[v] == ir.OP_PHI { continue; }
            g.after = v;
            g.pos = f.vPos[v];
            value(ref f, ref g, v);
        }
    }
    for p in phis {
        let args = f.vArgs[p].clone();
        for a in args {
            ref f.addArg(g.lo[p], lo(ref f, ref g, a));
            ref f.addArg(g.hi[p], hi(ref f, ref g, a));
        }
        ref g.dead.push(p);
    }
    var k = 0;
    while k < g.brs.len() {
        let r = g.brs[k];
        splitBranch(ref f, r, g.brs[k + 1], g.brs[k + 2], g.brs[k + 3], g.brs[k + 4], g.brs[k + 5]);
        k += 6;
    }
    let blocks = f.blocks.clone();
    for b in blocks {
        if f.bControls[b].len() == 0 { continue; }
        let c = f.bControls[b][0];
        if !wide(f.vType[c]) { continue; }
        if f.bKind[b] == ir.BLOCK_RET {
            let p = ref f.newValue2(ir.OP_PAIR, ir.I64, lo(ref f, ref g, c), hi(ref f, ref g, c));
            f.vBlock[p] = b;
            ref f.bValues[b].push(p);
            ref f.setControl(b, p);
        } else if f.bKind[b] == ir.BLOCK_SWITCH {
            switch64(ref f, b, lo(ref f, ref g, c), hi(ref f, ref g, c));
        }
    }
    // only now: until here a user's kind is told by its operands' types
    for v in g.dbl { f.vType[v] = ir.I64; }
    for v in g.dead {
        // a parameter or call keeps its place, its words taken from it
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
    if soft {
        for i, p in f.params {
            if p == ir.F32 { f.params[i] = ir.I32; }
        }
        if f.ret == ir.F32 { f.ret = ir.I32; }
    }
    ref f.computeUses();
}

// dupEdge adds block p as one more predecessor of s, whose phis take what
// they take from predecessor index j.
fn dupPred(ref ir.Func f, int s, int j, int p) {
    ref f.bPreds[s].push(p);
    let vs = f.bValues[s];
    for v in vs {
        if f.vOp[v] != ir.OP_PHI { break; }
        ref f.addArg(v, f.vArgs[v][j]);
    }
}

// switch64 makes b's switch on an i64 (words l and h) switches on the low
// word, one for each high word the cases have, tested in turn.
fn switch64(ref ir.Func f, int b, int l, int h) {
    let vals = f.bSwitchVals[b].clone();
    let succs = f.bSuccs[b].clone();
    let dflt = succs[vals.len()];
    var his = List<int>();
    for x in vals {
        if !his.contains(x >> 32) { ref his.push(x >> 32); }
    }
    // the edges as they are: which predecessor index each has in its block
    var idx = List<int>();
    for i in 0..succs.len() { ref idx.push(f.edgePredIndex(b, i)); }
    var made = List<bool>();   // the edge has moved to a new block
    for i in 0..succs.len() { ref made.push(false); }
    var cur = b;
    if his.len() == 0 {
        // only a default
        ref f.setControl(b, l);
        return;
    }
    f.bSuccs[b] = List<int>();
    f.bSwitchVals[b] = List<int>();
    for k, w in his {
        let sw = ref f.newBlock(ir.BLOCK_SWITCH);
        ref f.setControl(sw, l);
        // cur: if h == w then sw else next
        let c = ref f.newValue2(ir.OP_ICMP, ir.I1, h, k32(ref f, w));
        f.vAuxInt[c] = ir.PRED_EQ;
        f.vBlock[c] = cur;
        ref f.bValues[cur].push(c);
        f.bKind[cur] = ir.BLOCK_IF;
        ref f.setControl(cur, c);
        ref f.addEdge(cur, sw);
        for i, x in vals {
            if x >> 32 != w { continue; }
            ref f.bSwitchVals[sw].push(ir.normInt(ir.I32, x));
            ref f.bSuccs[sw].push(succs[i]);
            f.bPreds[succs[i]][idx[i]] = sw;
        }
        ref f.bSuccs[sw].push(dflt);
        let di = vals.len();
        if !made[di] {
            f.bPreds[dflt][idx[di]] = sw;
            made[di] = true;
        } else {
            dupPred(ref f, dflt, idx[di], sw);
        }
        if k + 1 < his.len() {
            let nx = ref f.newBlock(ir.BLOCK_IF);
            ref f.addEdge(cur, nx);
            cur = nx;
        } else {
            ref f.bSuccs[cur].push(dflt);
            dupPred(ref f, dflt, idx[di], cur);
        }
    }
}
