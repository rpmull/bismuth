// eval: the exact scalar semantics of pure ops on canonical bits (a port
// of compiler/ir/eval.go), shared by the optimizer's constant folders.
//
// Canonical bits: integers (I1..I64) zero-extended from their width, Ptr
// the full address, F64 its IEEE pattern, F32 its 32-bit pattern in the
// low bits. Go's uint64 is an int holding the same 64 bits; unsigned
// comparisons, division and shifts use the helpers below.

import mir.ir;

// mask truncates x to the width of t (Go's Mask; F32 keeps 32 bits).
fn mask(int t, int x) : int {
    if t == ir.I1 { return x & 1; }
    if t == ir.I8 { return x & 255; }
    if t == ir.I16 { return x & 65535; }
    if t == ir.I32 || t == ir.F32 { return x & 4294967295; }
    x
}

// signed is the signed interpretation of canonical bits of type t.
fn signed(int t, int x) : int { ir.normInt(t, x) }

// intBits is the number of value bits of an integer type (1 for I1).
fn intBits(int t) : int {
    if t == ir.I1 { return 1; }
    ir.bits(t)
}

// ---------------------------------------------------------------- unsigned helpers

const MIN_INT = -9223372036854775807 - 1;

fn ult(int x, int y) : bool { (x ^ MIN_INT) < (y ^ MIN_INT) }
fn ule(int x, int y) : bool { (x ^ MIN_INT) <= (y ^ MIN_INT) }
fn ugt(int x, int y) : bool { (x ^ MIN_INT) > (y ^ MIN_INT) }
fn uge(int x, int y) : bool { (x ^ MIN_INT) >= (y ^ MIN_INT) }

fn udiv(int x, int y) : int { core.bitcast<int>(core.bitcast<u64>(x) / core.bitcast<u64>(y)) }
fn urem(int x, int y) : int { core.bitcast<int>(core.bitcast<u64>(x) % core.bitcast<u64>(y)) }

// shl and lshr shift as Go does with an unsigned count (counts of 64 or
// more give 0); ashr gives the sign for such counts.
fn shl(int x, int n) : int {
    if n < 0 || n >= 64 { return 0; }
    x << n
}

fn lshr(int x, int n) : int {
    if n < 0 || n >= 64 { return 0; }
    if n == 0 { return x; }
    (x >> n) & ((1 << (64 - n)) - 1)
}

fn ashr(int x, int n) : int {
    if n < 0 || n >= 64 { return if x < 0 { -1 } else { 0 }; }
    x >> n
}

// uToF64 is float64(uint64(x)).
fn uToF64(int x) : f64 { f64(core.bitcast<u64>(x)) }

// tz64 counts trailing zero bits (64 for 0).
fn tz64(int x) : int {
    if x == 0 { return 64; }
    var n = 0;
    var y = x;
    while (y & 1) == 0 {
        y = y >> 1;
        n += 1;
    }
    n
}

// isPow2 is Go's IsPow2: the log2 of x if x is a power of two, else -1.
fn isPow2(int x) : int {
    if x == 0 || (x & (x - 1)) != 0 { return -1; }
    tz64(x)
}

// ---------------------------------------------------------------- floats

fn f64From(int bits) : f64 { core.bitcast<f64>(bits) }
fn f64Bits(f64 x) : int { core.bitcast<int>(x) }

// f32From is float64(math.Float32frombits(uint32(x))).
fn f32From(int x) : f64 { core.bitcast<f64>(ir.f32BitsToF64Bits(x & 4294967295)) }

// f32Bits is uint64(math.Float32bits(float32(x))).
fn f32Bits(f64 x) : int { ir.f64BitsToF32Bits(core.bitcast<int>(x)) }

fn fbits(int t, f64 x) : int {
    if t == ir.F32 { return f32Bits(x); }
    f64Bits(x)
}

fn ffrom(int t, int x) : f64 {
    if t == ir.F32 { return f32From(x); }
    f64From(x)
}

fn isNaN(f64 x) : bool { x != x }

// ftrunc is math.Trunc.
fn ftrunc(f64 x) : f64 {
    if isNaN(x) { return x; }
    let a = if x < 0.0 { -x } else { x };
    if a >= 4503599627370496.0 { return x; }
    let r = f64(int(x));
    if r == 0.0 && x < 0.0 { return -0.0; }
    r
}

// u64ToF32Bits is math.Float32bits(float32(uint64(x))), rounded once.
fn u64ToF32Bits(int x) : int {
    if x == 0 { return 0; }
    // position of the highest set bit
    var hb = 63;
    while ((x >> hb) & 1) == 0 { hb -= 1; }
    if hb < 24 {
        // exact
        let m = x << (23 - hb);
        return ((hb + 127) << 23) | (m & 8388607);
    }
    let sh = hb - 23;
    var keep = lshr(x, sh);
    let rest = x & (shl(1, sh) - 1);
    let half = shl(1, sh - 1);
    var e = hb;
    if ugt(rest, half) || (rest == half && (keep & 1) == 1) {
        keep += 1;
        if keep >= 16777216 {
            keep = keep >> 1;
            e += 1;
        }
    }
    ((e + 127) << 23) | (keep & 8388607)
}

fn fmin(f64 x, f64 y) : f64 {
    if isNaN(x) { return y; }
    if isNaN(y) { return x; }
    if x < y { return x; }
    y
}

fn fmax(f64 x, f64 y) : f64 {
    if isNaN(x) { return y; }
    if isNaN(y) { return x; }
    if x > y { return x; }
    y
}

// ---------------------------------------------------------------- constants

// constBits is the canonical bits of constant v.
fn constBits(view ir.Func f, int v) : int {
    let t = f.vType[v];
    if t == ir.F64 { return f64Bits(f.vAuxFloat[v]); }
    if t == ir.F32 { return f32Bits(f.vAuxFloat[v]); }
    mask(t, f.vAuxInt[v])
}

// setConstBits makes v (a Const) hold the canonical bits x.
fn setConstBits(ref ir.Func f, int v, int x) {
    f.vAuxInt[v] = 0;
    f.vAuxFloat[v] = 0.0;
    let t = f.vType[v];
    if t == ir.F64 {
        f.vAuxFloat[v] = f64From(x);
    } else if t == ir.F32 {
        f.vAuxFloat[v] = f32From(x);
    } else {
        f.vAuxInt[v] = ir.normInt(t, x);
    }
}

// becomeConstBits turns v into a constant with canonical bits x.
fn becomeConstBits(ref ir.Func f, int v, int x) {
    ref f.reset(v, ir.OP_CONST);
    setConstBits(ref f, v, x);
}

// constOfBits creates a constant with canonical bits x in the entry block.
fn constOfBits(ref ir.Func f, int t, int x) : int {
    let v = ref f.newValue0(ir.OP_CONST, t);
    setConstBits(ref f, v, x);
    ref f.placeConst(v);
    v
}

// ---------------------------------------------------------------- ops

// isPure reports whether op computes its result only from its operands.
fn isPure(int o) : bool {
    (o >= ir.OP_CONST && o <= ir.OP_SELECT) || o == ir.OP_PTRADD || o == ir.OP_COPY || o == ir.OP_UMULH || (o >= ir.OP_VBUILD && o <= ir.OP_VSHUFFLE) || (o >= ir.OP_VOP && o <= ir.OP_BSWAP)
}

// canTrap reports whether a pure op can be undefined for some operands.
fn canTrap(int o) : bool {
    o == ir.OP_SDIV || o == ir.OP_UDIV || o == ir.OP_SREM || o == ir.OP_UREM || o == ir.OP_FPTOSI || o == ir.OP_FPTOUI
}

fn b2u(bool b) : int { if b { 1 } else { 0 } }

// bitOp is Clz, Ctz or Bswap of the canonical bits x of a w-bit integer
// (w 32 or 64).
fn bitOp(int op, int w, int x) : int {
    if op == ir.OP_BSWAP {
        var r = 0;
        var k = 0;
        while k < w / 8 {
            r = r | (((x >> (8 * k)) & 255) << (w - 8 - 8 * k));
            k += 1;
        }
        return r;
    }
    var n = 0;
    while n < w {
        let bit = if op == ir.OP_CLZ { w - 1 - n } else { n };
        if (x >> bit) & 1 != 0 { break; }
        n += 1;
    }
    n
}

// umulh is the high 64 bits of the unsigned 128-bit product x*y, from
// 32-bit halves (the compiler is built by bics without core.mulHi).
fn umulh(int x, int y) : int {
    let x0 = x & 4294967295;
    let x1 = lshr(x, 32);
    let y0 = y & 4294967295;
    let y1 = lshr(y, 32);
    let p00 = x0 * y0;
    let p01 = x0 * y1;
    let p10 = x1 * y0;
    let mid = lshr(p00, 32) + (p01 & 4294967295) + (p10 & 4294967295);
    x1 * y1 + lshr(p01, 32) + lshr(p10, 32) + lshr(mid, 32)
}

fn minSigned(int t) : int {
    if t == ir.I1 { return 0; }
    shl(-1, ir.bits(t) - 1)
}

fn maxSigned(int t) : int {
    if t == ir.I1 { return 1; }
    lshr(-1, 65 - ir.bits(t))
}

fn maxUnsigned(int t) : int { mask(t, -1) }

// icmpBits evaluates an integer predicate on canonical bits of type t.
fn icmpBits(int p, int t, int x, int y) : bool {
    let sx = signed(t, x);
    let sy = signed(t, y);
    match p {
        0 => x == y,
        1 => x != y,
        2 => sx < sy,
        3 => sx <= sy,
        4 => sx > sy,
        5 => sx >= sy,
        6 => ult(x, y),
        7 => ule(x, y),
        8 => ugt(x, y),
        9 => uge(x, y),
        _ => false,
    }
}

fn fcmp(int p, f64 x, f64 y) : bool {
    let nan = isNaN(x) || isNaN(y);
    if p == ir.PRED_FEQ || p == ir.PRED_EQ { return !nan && x == y; }
    if p == ir.PRED_FNE || p == ir.PRED_NE { return nan || x != y; }
    if p == ir.PRED_FLT || p == ir.PRED_SLT || p == ir.PRED_ULT { return !nan && x < y; }
    if p == ir.PRED_FLE || p == ir.PRED_SLE || p == ir.PRED_ULE { return !nan && x <= y; }
    if p == ir.PRED_FGT || p == ir.PRED_SGT || p == ir.PRED_UGT { return !nan && x > y; }
    if p == ir.PRED_FGE || p == ir.PRED_SGE || p == ir.PRED_UGE { return !nan && x >= y; }
    if p == ir.PRED_FUNO { return nan; }
    if p == ir.PRED_FORD { return !nan; }
    false
}

// fold evaluates a pure computational op on canonical operand bits (Go's
// Fold): t is the result type, at the type of the first operand, aux the
// AuxInt. It stores the result in r and reports whether it is defined.
fn fold(int op, int t, int at, int aux, view List<int> a, ref int r) : bool {
    r = 0;
    if op == ir.OP_CLZ || op == ir.OP_CTZ || op == ir.OP_BSWAP {
        if t != ir.I32 && t != ir.I64 { return false; }
        r = bitOp(op, ir.bits(t), a[0]);
        return true;
    }
    // vector values have no canonical bits in one int (see foldVec)
    if ir.isVec(t) || ir.isVec(at) || op >= ir.OP_VBUILD { return false; }
    if op == ir.OP_ADD { r = mask(t, a[0] + a[1]); return true; }
    if op == ir.OP_SUB { r = mask(t, a[0] - a[1]); return true; }
    if op == ir.OP_MUL { r = mask(t, a[0] * a[1]); return true; }
    if op == ir.OP_UMULH {
        if t != ir.I32 {
            r = umulh(a[0], a[1]);
        } else if aux == 1 {
            r = mask(t, (signed(t, a[0]) * signed(t, a[1])) >> 32);
        } else {
            r = lshr(a[0] * a[1], 32);
        }
        return true;
    }
    if op == ir.OP_AND { r = a[0] & a[1]; return true; }
    if op == ir.OP_OR { r = a[0] | a[1]; return true; }
    if op == ir.OP_XOR { r = a[0] ^ a[1]; return true; }
    if op == ir.OP_UDIV || op == ir.OP_UREM {
        if a[1] == 0 { return false; }
        if op == ir.OP_UDIV { r = udiv(a[0], a[1]); } else { r = urem(a[0], a[1]); }
        return true;
    }
    if op == ir.OP_SDIV || op == ir.OP_SREM {
        let x = signed(t, a[0]);
        let y = signed(t, a[1]);
        if y == 0 { return false; }
        if t != ir.I1 && y == -1 && x == minSigned(t) { return false; }
        if op == ir.OP_SDIV { r = mask(t, x / y); } else { r = mask(t, x % y); }
        return true;
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        let n = urem(a[1], ir.bits(t));
        if op == ir.OP_SHL {
            r = mask(t, shl(a[0], n));
        } else if op == ir.OP_LSHR {
            r = lshr(a[0], n);
        } else {
            r = mask(t, ashr(signed(t, a[0]), n));
        }
        return true;
    }
    if op == ir.OP_NEG { r = mask(t, 0 - a[0]); return true; }
    if op == ir.OP_NOT { r = mask(t, ~a[0]); return true; }
    if op == ir.OP_FADD || op == ir.OP_FSUB || op == ir.OP_FMUL || op == ir.OP_FDIV || op == ir.OP_FMIN || op == ir.OP_FMAX {
        // f32 arithmetic is done in f64 and rounded once more: f64 holds
        // more than 2*24+2 bits, so the result is the correctly rounded f32
        let x = ffrom(t, a[0]);
        let y = ffrom(t, a[1]);
        var f64 z = 0.0;
        if op == ir.OP_FADD {
            z = x + y;
        } else if op == ir.OP_FSUB {
            z = x - y;
        } else if op == ir.OP_FMUL {
            z = x * y;
        } else if op == ir.OP_FDIV {
            z = x / y;
        } else if op == ir.OP_FMIN {
            z = fmin(x, y);
        } else {
            z = fmax(x, y);
        }
        r = fbits(t, z);
        return true;
    }
    if op == ir.OP_FNEG {
        if t == ir.F32 { r = a[0] ^ 2147483648; } else { r = a[0] ^ MIN_INT; }
        return true;
    }
    if op == ir.OP_FABS {
        if t == ir.F32 { r = a[0] & ~2147483648; } else { r = a[0] & ~MIN_INT; }
        return true;
    }
    if op == ir.OP_FSQRT {
        r = fbits(t, core.fsqrt(ffrom(t, a[0])));
        return true;
    }
    if op == ir.OP_ICMP { r = b2u(icmpBits(aux, at, a[0], a[1])); return true; }
    if op == ir.OP_FCMP { r = b2u(fcmp(aux, ffrom(at, a[0]), ffrom(at, a[1]))); return true; }
    if op == ir.OP_SEXT { r = mask(t, signed(at, a[0])); return true; }
    if op == ir.OP_ZEXT || op == ir.OP_TRUNC || op == ir.OP_BITCAST { r = mask(t, a[0]); return true; }
    if op == ir.OP_SITOFP { r = fbits(t, f64(signed(at, a[0]))); return true; }
    if op == ir.OP_UITOFP {
        if t == ir.F32 { r = u64ToF32Bits(a[0]); } else { r = f64Bits(uToF64(a[0])); }
        return true;
    }
    if op == ir.OP_FPTOSI {
        let f = ftrunc(ffrom(at, a[0]));
        var lo = f64(minSigned(t));
        var hi = 0.0 - f64(minSigned(t));
        if t == ir.I1 {
            lo = 0.0;
            hi = 2.0;
        }
        if isNaN(f) || f < lo || f >= hi { return false; }
        r = mask(t, int(f));
        return true;
    }
    if op == ir.OP_FPTOUI {
        let f = ftrunc(ffrom(at, a[0]));
        let hi = f64From((intBits(t) + 1023) << 52);
        if isNaN(f) || f < 0.0 || f >= hi { return false; }
        if f >= 9223372036854775808.0 {
            r = int(f - 9223372036854775808.0) + MIN_INT;
            return true;
        }
        r = int(f);
        return true;
    }
    if op == ir.OP_FPEXT { r = ir.f32BitsToF64Bits(a[0] & 4294967295); return true; }
    if op == ir.OP_FPTRUNC { r = ir.f64BitsToF32Bits(a[0]); return true; }
    if op == ir.OP_SELECT {
        if (a[0] & 1) != 0 { r = a[1]; } else { r = a[2]; }
        return true;
    }
    if op == ir.OP_PTRADD { r = a[0] + a[1]; return true; }
    if op == ir.OP_COPY { r = a[0]; return true; }
    false
}

// ---------------------------------------------------------------- vectors

// A vector value is held as two ints: lo, its first 8 bytes, and hi, the
// next 8 (0 for an 8-byte F32X2). Lane i of an F32 vector is the 32 bits
// at byte 4i, of an F64X2 the 64 bits at byte 8i; lanes hold canonical
// scalar bits.

// laneBits returns lane i of the vector (lo, hi) of type t.
fn laneBits(int t, int lo, int hi, int i) : int {
    if ir.elemType(t) == ir.F64 { return if i == 0 { lo } else { hi }; }
    let w = if i < 2 { lo } else { hi };
    lshr(w, 32 * (i & 1)) & 4294967295
}

// setLane stores canonical scalar bits x into lane i of (lo, hi).
fn setLane(int t, ref int lo, ref int hi, int i, int x) {
    if ir.elemType(t) == ir.F64 {
        if i == 0 { lo = x; } else { hi = x; }
        return;
    }
    let sh = 32 * (i & 1);
    let m = 4294967295 << sh;
    let y = (x & 4294967295) << sh;
    if i < 2 { lo = (lo & ~m) | y; } else { hi = (hi & ~m) | y; }
}

// laneBytes is the byte mask (bit k: byte k) of lane i of type t.
fn laneBytes(int t, int i) : int {
    let n = ir.size(ir.elemType(t));
    ((1 << n) - 1) << (n * i)
}

// foldLanes evaluates a lane-wise op (FAdd..FMax, FNeg, FSqrt, FAbs; Add,
// Sub, And, Or and Xor on integer lanes) on vectors a = (alo, ahi) and b =
// (blo, bhi) of type t, lane by lane with the scalar semantics; the result
// is in (lo, hi). A shift (Shl, LShr, AShr) shifts every lane by the scalar
// blo.
fn foldLanes(int op, int t, int alo, int ahi, int blo, int bhi, ref int lo, ref int hi) {
    lo = 0;
    hi = 0;
    let et = ir.elemType(t);
    let shift = op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR;
    var args = List<int>();
    var i = 0;
    while i < ir.lanes(t) {
        ref args.clear();
        ref args.push(laneBits(t, alo, ahi, i));
        ref args.push(if shift { blo } else { laneBits(t, blo, bhi, i) });
        var r = 0;
        fold(op, et, et, 0, args, ref r);
        setLane(t, ref lo, ref hi, i, r);
        i += 1;
    }
}

// shuffleLanes evaluates VShuffle with mask m on vectors a and b of type t.
fn shuffleLanes(int t, int m, int alo, int ahi, int blo, int bhi, ref int lo, ref int hi) {
    lo = 0;
    hi = 0;
    var i = 0;
    while i < ir.lanes(t) {
        let k = ir.shuffleLane(m, i);
        let x = if k < 4 { laneBits(t, alo, ahi, k) } else { laneBits(t, blo, bhi, k - 4) };
        setLane(t, ref lo, ref hi, i, x);
        i += 1;
    }
}
