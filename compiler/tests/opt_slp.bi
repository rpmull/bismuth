// opt_slp: the SLP vectorizer (mopt/slp.bi) on hand-written kernels: what
// it packs, what it must leave alone, and that the interpreter sees the
// same results before and after (the lanes compute exactly what the
// scalars did).

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.verify;
import mopt.opt;

// k4: p[0..4] += q[0..4] * s, all loads first (an F32X4 tree).
// k3: a vec3 update d = p - q; q += d * (dot(d, d) * s) (x and y as an
// F32X2, z scalar, the dot's x*x and y*y as a vector).
// kd: two F64 lanes with division and FMin.
// k5: interleaved loads and stores through two pointers that may alias
// (must stay scalar).
const SLP_KERNELS = "func @k4(ptr, ptr, f32) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:f32 = Param [2]
  v3:i64 = Const [4]
  v4:i64 = Const [8]
  v5:i64 = Const [12]
  v6:ptr = PtrAdd v0 v3
  v7:ptr = PtrAdd v0 v4
  v8:ptr = PtrAdd v0 v5
  v9:ptr = PtrAdd v1 v3
  v10:ptr = PtrAdd v1 v4
  v11:ptr = PtrAdd v1 v5
  v12:f32 = Load v0
  v13:f32 = Load v6
  v14:f32 = Load v7
  v15:f32 = Load v8
  v16:f32 = Load v1
  v17:f32 = Load v9
  v18:f32 = Load v10
  v19:f32 = Load v11
  v20:f32 = FMul v16 v2
  v21:f32 = FMul v2 v17
  v22:f32 = FMul v18 v2
  v23:f32 = FMul v19 v2
  v24:f32 = FAdd v12 v20
  v25:f32 = FAdd v13 v21
  v26:f32 = FAdd v22 v14
  v27:f32 = FAdd v15 v23
  v28:void = Store v0 v24
  v29:void = Store v6 v25
  v30:void = Store v7 v26
  v31:void = Store v8 v27
  Ret
\}
func @k3(ptr, ptr, f32) f32 noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:f32 = Param [2]
  v3:i64 = Const [4]
  v4:i64 = Const [8]
  v5:ptr = PtrAdd v0 v3
  v6:ptr = PtrAdd v0 v4
  v7:ptr = PtrAdd v1 v3
  v8:ptr = PtrAdd v1 v4
  v9:f32 = Load v0
  v10:f32 = Load v5
  v11:f32 = Load v6
  v12:f32 = Load v1
  v13:f32 = Load v7
  v14:f32 = Load v8
  v15:f32 = FSub v9 v12
  v16:f32 = FSub v10 v13
  v17:f32 = FSub v11 v14
  v18:f32 = FMul v15 v15
  v19:f32 = FMul v16 v16
  v20:f32 = FAdd v18 v19
  v21:f32 = FMul v17 v17
  v22:f32 = FAdd v20 v21
  v23:f32 = FMul v22 v2
  v24:f32 = FMul v15 v23
  v25:f32 = FMul v16 v23
  v26:f32 = FMul v17 v23
  v27:f32 = FAdd v12 v24
  v28:f32 = FAdd v13 v25
  v29:f32 = FAdd v14 v26
  v30:void = Store v1 v27
  v31:void = Store v7 v28
  v32:void = Store v8 v29
  Ret v22
\}
func @kd(ptr, f64) f64 noinline \{
b0:
  v0:ptr = Param [0]
  v1:f64 = Param [1]
  v2:i64 = Const [8]
  v3:i64 = Const [16]
  v4:i64 = Const [24]
  v5:ptr = PtrAdd v0 v2
  v6:ptr = PtrAdd v0 v3
  v7:ptr = PtrAdd v0 v4
  v8:f64 = Load v0
  v9:f64 = Load v5
  v10:f64 = Load v6
  v11:f64 = Load v7
  v12:f64 = FDiv v8 v1
  v13:f64 = FDiv v9 v1
  v14:f64 = FSub v12 v10
  v15:f64 = FSub v13 v11
  v16:f64 = FMin v14 v10
  v17:f64 = FMin v15 v11
  v18:void = Store v0 v16
  v19:void = Store v5 v17
  v20:f64 = FMul v14 v15
  Ret v20
\}
func @k5(ptr, ptr) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Const [4]
  v3:ptr = PtrAdd v0 v2
  v4:ptr = PtrAdd v1 v2
  v5:f32 = Load v0
  v6:f32 = Load v1
  v7:f32 = FAdd v5 v6
  v8:void = Store v0 v7
  v9:f32 = Load v3
  v10:f32 = Load v4
  v11:f32 = FAdd v9 v10
  v12:void = Store v3 v11
  Ret
\}
";

// kl: acc.xy kept in phis across a loop (as promote leaves a struct's
// fields): acc -= q[i].xy * s, stored back after the loop. The phis become
// one F32X2 phi, the exit stores one F32X2 store.
// km: the same, with acc.y also stored in the loop (a lane used outside
// the tree: extracted from the vector phi).
const SLP_LOOPS = "func @kl(ptr, ptr, i64, f32) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:f32 = Param [3]
  v4:i64 = Const [4]
  v5:ptr = PtrAdd v0 v4
  v6:f32 = Load v0
  v7:f32 = Load v5
  v8:i64 = Const [0]
  v9:i1 = ICmp [slt] v8 v2
  If v9 -> b1 b3
b1: <- b0 b1
  v10:i64 = Phi v8 v24
  v11:f32 = Phi v6 v21
  v12:f32 = Phi v7 v22
  v13:i64 = Const [3]
  v14:i64 = Shl v10 v13
  v15:ptr = PtrAdd v1 v14
  v16:ptr = PtrAdd v15 v4
  v17:f32 = Load v15
  v18:f32 = Load v16
  v19:f32 = FMul v17 v3
  v20:f32 = FMul v18 v3
  v21:f32 = FSub v11 v19
  v22:f32 = FSub v12 v20
  v23:i64 = Const [1]
  v24:i64 = Add v10 v23
  v25:i1 = ICmp [slt] v24 v2
  If v25 -> b1 b2
b2: <- b1
  v26:void = Store v0 v21
  v27:void = Store v5 v22
  Plain -> b3
b3: <- b0 b2
  Ret
\}
func @km(ptr, ptr, i64, f32) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:f32 = Param [3]
  v4:i64 = Const [4]
  v5:ptr = PtrAdd v0 v4
  v6:f32 = Load v0
  v7:f32 = Load v5
  v8:i64 = Const [0]
  v9:i1 = ICmp [slt] v8 v2
  If v9 -> b1 b3
b1: <- b0 b1
  v10:i64 = Phi v8 v24
  v11:f32 = Phi v6 v21
  v12:f32 = Phi v7 v22
  v13:i64 = Const [3]
  v14:i64 = Shl v10 v13
  v15:ptr = PtrAdd v1 v14
  v16:ptr = PtrAdd v15 v4
  v17:f32 = Load v15
  v18:f32 = Load v16
  v19:f32 = FMul v17 v3
  v20:f32 = FMul v18 v3
  v21:f32 = FSub v11 v19
  v22:f32 = FSub v12 v20
  v28:void = Store v16 v12
  v23:i64 = Const [1]
  v24:i64 = Add v10 v23
  v25:i1 = ICmp [slt] v24 v2
  If v25 -> b1 b2
b2: <- b1
  v26:void = Store v0 v21
  v27:void = Store v5 v22
  Plain -> b3
b3: <- b0 b2
  Ret
\}
";

// loopMain fills p (2 floats) and q (8 pairs) from its argument, runs kl
// and km for n = its argument (0..8) and returns a checksum of memory.
fn loopMain() : str {
    var sb = StrBuf.new();
    ref sb.write("func @main(i64) i64 \{\nb0:\n  v0:i64 = Param [0]\n  v1:ptr = Alloca [16, 16]\n  v2:ptr = Alloca [64, 16]\n  v3:f32 = SIToFP v0\n");
    var n = 4;
    var k = 0;
    while k < 18 {
        let buf = if k < 2 { 1 } else { 2 };
        let off = if k < 2 { 4 * k } else { 4 * (k - 2) };
        ref sb.write("  v{n}:i64 = Const [{off}]\n  v{n + 1}:f32 = Const [{k * 3 - 11}.375]\n  v{n + 2}:f32 = FMul v3 v{n + 1}\n");
        ref sb.write("  v{n + 3}:ptr = PtrAdd v{buf} v{n}\n  v{n + 4}:void = Store v{n + 3} v{n + 2}\n");
        n += 5;
        k += 1;
    }
    ref sb.write("  v{n}:f32 = Const [0.625]\n");
    ref sb.write("  v{n + 1}:void = Call @kl (ptr, ptr, i64, f32) void v1 v2 v0 v{n}\n");
    ref sb.write("  v{n + 2}:void = Call @km (ptr, ptr, i64, f32) void v1 v2 v0 v{n}\n");
    var acc = 0;
    n += 3;
    for buf in [1, 2] {
        let words = if buf == 1 { 2 } else { 8 };
        k = 0;
        while k < words {
            ref sb.write("  v{n}:i64 = Const [{8 * k}]\n  v{n + 1}:ptr = PtrAdd v{buf} v{n}\n  v{n + 2}:i64 = Load v{n + 1}\n");
            ref sb.write("  v{n + 3}:i64 = Const [3]\n  v{n + 4}:i64 = Mul v{acc} v{n + 3}\n  v{n + 5}:i64 = Xor v{n + 4} v{n + 2}\n");
            acc = n + 5;
            n += 6;
            k += 1;
        }
    }
    ref sb.write("  Ret v{acc}\n\}\n");
    sb.str()
}

fn phisOf(view ir.Func f, int t) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_PHI && f.vType[v] == t { n += 1; }
        }
    }
    n
}

// TestSLPLoopPhis: phis of a promoted struct become one vector phi, the
// stores after the loop one vector store, and a lane used elsewhere in the
// loop is extracted; memory after running matches the scalar code.
fn TestSLPLoopPhis(ref t.T t) {
    let src = "entry @main\n{SLP_LOOPS}{loopMain()}";
    let before = parse.parseModule(src);
    let m = h.runPasses(ref t, src, ["slp", "dce"]);
    if t.failed() { return; }
    for name in ["kl", "km"] {
        let k = h.fnOf(m, name);
        if phisOf(k, ir.F32X2) != 1 || phisOf(k, ir.F32) != 0 || storesOf(k, ir.F32X2) != 1 {
            ref t.errorf("{name}: want one F32X2 phi and one F32X2 store after the loop:\n{h.funcText(m, k)}");
        }
    }
    let kl = h.fnOf(m, "kl");
    if opt.countOps(kl, [ir.OP_VEXTRACT]) != 0 { ref t.errorf("kl: nothing to extract:\n{h.funcText(m, kl)}"); }
    for x in [0, 1, 2, 3, 5, 8] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
}

// slpMain is a driver: it fills buffers from its argument, runs the
// kernels and returns a checksum of the memory and results.
fn slpMain() : str {
    var sb = StrBuf.new();
    ref sb.write("func @main(i64) i64 \{\nb0:\n  v0:i64 = Param [0]\n  v1:ptr = Alloca [32, 16]\n  v2:ptr = Alloca [32, 16]\n  v3:ptr = Alloca [32, 16]\n");
    ref sb.write("  v4:f32 = SIToFP v0\n  v5:f64 = SIToFP v0\n");
    var n = 6;
    var k = 0;
    while k < 8 {
        let off = n;
        ref sb.write("  v{n}:i64 = Const [{4 * k}]\n");
        ref sb.write("  v{n + 1}:f32 = Const [{k * 3 - 7}.25]\n");
        ref sb.write("  v{n + 2}:f32 = FAdd v4 v{n + 1}\n");
        ref sb.write("  v{n + 3}:ptr = PtrAdd v1 v{off}\n  v{n + 4}:void = Store v{n + 3} v{n + 2}\n");
        ref sb.write("  v{n + 5}:f32 = FMul v{n + 2} v{n + 1}\n");
        ref sb.write("  v{n + 6}:ptr = PtrAdd v2 v{off}\n  v{n + 7}:void = Store v{n + 6} v{n + 5}\n");
        n += 8;
        k += 1;
    }
    k = 0;
    while k < 4 {
        ref sb.write("  v{n}:i64 = Const [{8 * k}]\n");
        ref sb.write("  v{n + 1}:f64 = Const [{k * 5 - 9}.5]\n");
        ref sb.write("  v{n + 2}:f64 = FMul v5 v{n + 1}\n");
        ref sb.write("  v{n + 3}:ptr = PtrAdd v3 v{n}\n  v{n + 4}:void = Store v{n + 3} v{n + 2}\n");
        n += 5;
        k += 1;
    }
    ref sb.write("  v{n}:f32 = Const [1.5]\n  v{n + 1}:f64 = Const [0.75]\n");
    let s32 = n;
    let s64 = n + 1;
    n += 2;
    ref sb.write("  v{n}:void = Call @k4 (ptr, ptr, f32) void v1 v2 v{s32}\n");
    ref sb.write("  v{n + 1}:f32 = Call @k3 (ptr, ptr, f32) f32 v2 v1 v{s32}\n");
    ref sb.write("  v{n + 2}:f64 = Call @kd (ptr, f64) f64 v3 v{s64}\n");
    ref sb.write("  v{n + 3}:i64 = Const [4]\n  v{n + 4}:ptr = PtrAdd v1 v{n + 3}\n");
    ref sb.write("  v{n + 5}:void = Call @k5 (ptr, ptr) void v1 v{n + 4}\n");
    ref sb.write("  v{n + 6}:i32 = Bitcast v{n + 1}\n  v{n + 7}:i64 = ZExt v{n + 6}\n  v{n + 8}:i64 = Bitcast v{n + 2}\n");
    ref sb.write("  v{n + 9}:i64 = Xor v{n + 7} v{n + 8}\n");
    var acc = n + 9;
    n += 10;
    for buf in [1, 2, 3] {
        k = 0;
        while k < 4 {
            ref sb.write("  v{n}:i64 = Const [{8 * k}]\n  v{n + 1}:ptr = PtrAdd v{buf} v{n}\n  v{n + 2}:i64 = Load v{n + 1}\n");
            ref sb.write("  v{n + 3}:i64 = Const [3]\n  v{n + 4}:i64 = Mul v{acc} v{n + 3}\n  v{n + 5}:i64 = Xor v{n + 4} v{n + 2}\n");
            acc = n + 5;
            n += 6;
            k += 1;
        }
    }
    ref sb.write("  Ret v{acc}\n\}\n");
    sb.str()
}

fn vecValues(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if ir.isVec(f.vType[v]) { n += 1; }
        }
    }
    n
}

fn storesOf(view ir.Func f, int t) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_STORE && f.vType[f.vArgs[v][1]] == t { n += 1; }
        }
    }
    n
}

fn TestSLPKernels(ref t.T t) {
    let src = "entry @main\n{SLP_KERNELS}{slpMain()}";
    let before = parse.parseModule(src);
    let m = h.runPasses(ref t, src, ["slp", "dce"]);
    if t.failed() { return; }
    let k4 = h.fnOf(m, "k4");
    if storesOf(k4, ir.F32X4) != 1 || storesOf(k4, ir.F32) != 0 || opt.countOps(k4, [ir.OP_VSPLAT]) != 1 || opt.countOps(k4, [ir.OP_FADD, ir.OP_FMUL]) != 2 {
        ref t.errorf("k4 not packed as one F32X4 tree:\n{h.funcText(m, k4)}");
    }
    let k3 = h.fnOf(m, "k3");
    if storesOf(k3, ir.F32X2) != 1 || storesOf(k3, ir.F32) != 1 || opt.countOps(k3, [ir.OP_VEXTRACT]) != 2 {
        ref t.errorf("k3: want xy packed, z scalar and the dot's lanes extracted:\n{h.funcText(m, k3)}");
    }
    let kd = h.fnOf(m, "kd");
    if storesOf(kd, ir.F64X2) != 1 || opt.countOps(kd, [ir.OP_FDIV]) != 1 {
        ref t.errorf("kd not packed as F64X2:\n{h.funcText(m, kd)}");
    }
    let k5 = h.fnOf(m, "k5");
    if vecValues(k5) != 0 { ref t.errorf("k5 must stay scalar (the stores may alias the loads):\n{h.funcText(m, k5)}"); }
    for x in [0, 1, 7, -3, 100, 123456] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
}

// TestSLPPipeline: the whole pipeline at -O2 and -O3 keeps the kernels'
// behaviour, and -Os leaves them scalar.
fn TestSLPPipeline(ref t.T t) {
    let src = "entry @main\n{SLP_KERNELS}{slpMain()}";
    let before = parse.parseModule(src);
    for level in [2, 3] {
        let m = h.optimized(ref t, src, level);
        if t.failed() { return; }
        if vecValues(h.fnOf(m, "k4")) == 0 { ref t.errorf("-O{level}: k4 not vectorized:\n{h.modText(m)}"); }
        for x in [0, 5, -11] {
            if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
        }
    }
    var m = parse.parseModule(src);
    var c = opt.newCtx(mem.take(m), 2, true);
    c.verify = true;
    let e = opt.optimizeWith(ref c, 2);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    for f in c.m.funcs {
        if vecValues(f) != 0 { ref t.errorf("-Os vectorized {f.name}"); }
    }
    var m2 = parse.parseModule(src);
    var c2 = opt.newCtx(mem.take(m2), 2, false);
    c2.vectorize = false;
    let e2 = opt.optimizeWith(ref c2, 2);
    if e2 != "" { ref t.errorf(e2); }
    for f in c2.m.funcs {
        if vecValues(f) != 0 { ref t.errorf("vectorize off vectorized {f.name}"); }
    }
}

// SLP_ARGUMENT: ka adds the two f64 fields at its first parameter into
// the two at its second, the loads in the entry block; kb does the same
// after a branch.
const SLP_ARGUMENT = "func @ka(ptr, ptr) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Const [8]
  v3:ptr = PtrAdd v0 v2
  v4:ptr = PtrAdd v1 v2
  v5:f64 = Load v0
  v6:f64 = Load v3
  v7:f64 = Load v1
  v8:f64 = Load v4
  v9:f64 = FAdd v5 v7
  v10:f64 = FAdd v6 v8
  v11:void = Store v1 v9
  v12:void = Store v4 v10
  Ret
\}
func @kb(ptr, ptr) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Const [8]
  v3:ptr = PtrAdd v0 v2
  v4:ptr = PtrAdd v1 v2
  Plain -> b1
b1: <- b0
  v5:f64 = Load v0
  v6:f64 = Load v3
  v7:f64 = Load v1
  v8:f64 = Load v4
  v9:f64 = FAdd v5 v7
  v10:f64 = FAdd v6 v8
  v11:void = Store v1 v9
  v12:void = Store v4 v10
  Ret
\}
func @main(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:i64 = Const [8]
  v4:ptr = PtrAdd v1 v3
  v5:ptr = PtrAdd v2 v3
  v6:f64 = SIToFP v0
  v7:f64 = Const [2.5]
  v8:f64 = FMul v6 v7
  v9:void = Store v1 v6
  v10:void = Store v4 v8
  v11:void = Store v2 v7
  v12:void = Store v5 v6
  v13:void = Call @ka (ptr, ptr) void v1 v2
  v14:void = Call @kb (ptr, ptr) void v2 v1
  v15:i64 = Load v1
  v16:i64 = Load v4
  v17:i64 = Load v5
  v18:i64 = Xor v15 v16
  v19:i64 = Xor v18 v17
  Ret v19
\}
";

// loadsFrom counts the loads of type t in f whose address is value p.
fn loadsFrom(view ir.Func f, int p, int t) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD && f.vType[v] == t && f.vArgs[v][0] == p { n += 1; }
        }
    }
    n
}

// TestSLPArgumentLoads: an aggregate argument passed by value (a
// parameter marked noAlias) is memory the caller has just stored a field
// at a time, so its entry-block loads stay scalar, each forwarded from its
// own store, while the other operand's loads and the stores still pack;
// the same loads pack when the parameter is a plain pointer, and after a
// branch.
fn TestSLPArgumentLoads(ref t.T t) {
    let src = "entry @main\n{SLP_ARGUMENT}";
    let before = parse.parseModule(src);
    for byValue in [false, true] {
        var m = parse.parseModule(src);
        if byValue {
            for name in ["ka", "kb"] { m.funcs[m.funcIndex(name)].noAlias = [true, false]; }
        }
        for p in ["slp", "dce"] {
            let e = h.runPass(ref m, p);
            if e != "" {
                ref t.errorf("{p}: {e}");
                return;
            }
        }
        let ka = h.fnOf(m, "ka");
        let p0 = ka.paramValues[0];
        let wide = loadsFrom(ka, p0, ir.F64X2);
        if byValue && (wide != 0 || loadsFrom(ka, p0, ir.F64) != 1) {
            ref t.errorf("ka: the by-value argument's loads must stay scalar:\n{h.funcText(m, ka)}");
        }
        if !byValue && wide != 1 { ref t.errorf("ka: a pointer's loads not packed:\n{h.funcText(m, ka)}"); }
        if storesOf(ka, ir.F64X2) != 1 { ref t.errorf("ka: stores not packed (by value: {byValue}):\n{h.funcText(m, ka)}"); }
        let kb = h.fnOf(m, "kb");
        if loadsFrom(kb, kb.paramValues[0], ir.F64X2) != 1 {
            ref t.errorf("kb: loads after a branch not packed (by value: {byValue}):\n{h.funcText(m, kb)}");
        }
        for x in [0, 3, -41] {
            if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
        }
    }
}

// TestVectorIRRoundTrip: vector types and ops print and parse back, and
// the verifier rejects what vectors may not do.
fn TestVectorIRRoundTrip(ref t.T t) {
    let src = "func @f(ptr, f32) f32 \{
b0:
  v0:ptr = Param [0]
  v1:f32 = Param [1]
  v2:f32x4 = Load v0
  v3:f32x4 = VSplat v1
  v4:f32x4 = FMul v2 v3
  v5:f32 = VExtract [2] v4
  v6:f32x2 = VBuild v5 v1
  v7:f32x2 = FNeg v6
  v8:f32x2 = FSqrt v7
  v9:f64 = FPExt v5
  v10:f64x2 = VSplat v9
  v11:f64x2 = FMax v10 v10
  v12:f64 = VExtract [1] v11
  v13:void = Store v0 v4
  v14:f32 = VExtract [1] v8
  Ret v14
\}";
    let m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf("verify: {e}");
        return;
    }
    let s1 = irp.moduleString(m);
    let s2 = irp.moduleString(parse.parseModule(s1));
    if s1 != s2 { ref t.errorf("round trip differs:\n{s1}\n---\n{s2}"); }
    let bad = [
        "v3:f32x4 = VSplat v0",
        "v3:f32 = VExtract [4] v2",
        "v3:f32x2 = VBuild v1",
        "v3:f32x4 = Add v2 v2",
        "v3:i1 = FCmp [flt] v2 v2",
        "v3:f32x4 = Const [1]",
        "v3:i64 = Bitcast v2"];
    for b in bad {
        let ms = parse.parseModule("func @f(ptr, f32) void \{\nb0:\n  v0:ptr = Param [0]\n  v1:f32 = Param [1]\n  v2:f32x4 = Load v0\n  {b}\n  Ret\n\}");
        if verify.verifyModule(ms) == "" { ref t.errorf("verifier accepted {b}"); }
    }
}

fn register(ref t.Suite s) {
    ref s.add("TestSLPKernels");
    ref s.add("TestSLPPipeline");
    ref s.add("TestSLPLoopPhis");
    ref s.add("TestSLPArgumentLoads");
    ref s.add("TestVectorIRRoundTrip");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestSLPKernels" { TestSLPKernels(ref tt); return true; }
    if name == "TestSLPPipeline" { TestSLPPipeline(ref tt); return true; }
    if name == "TestSLPLoopPhis" { TestSLPLoopPhis(ref tt); return true; }
    if name == "TestSLPArgumentLoads" { TestSLPArgumentLoads(ref tt); return true; }
    if name == "TestVectorIRRoundTrip" { TestVectorIRRoundTrip(ref tt); return true; }
    false
}
