// opt_loopvec: the loop vectorizer (mopt/loopvec.bi) on hand-written
// kernels: which loops get a vector body, which must stay scalar, and that
// the interpreter sees the same memory before and after for short, odd and
// longer trip counts and for overlapping and exactly aliased lists.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mopt.opt;

// saxpy: y[i] += a * x[i] (f64, x and y may alias: a run-time check).
// scale32: a[i] = a[i] * s (f32, ult).
// shift: a[i+1] = a[i] * 2 (a recurrence: must stay scalar).
// back: a[i] = a[i+1] + 1 (reads ahead of the writes: vectorizes).
// neg32: d[i] = -sqrt(|s[i]|) (f32, the exit test is "n == i+1").
// fill: a[i] = v for i in lo..=hi (sle, an invariant store).
// red: a sum (a reduction: must stay scalar).
const LV_KERNELS = "func @saxpy(ptr, ptr, i64, f64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:f64 = Param [3]
  v4:i64 = Const [0]
  v5:i1 = ICmp [slt] v4 v2
  If v5 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v6:i64 = Phi v4 v13
  v7:i64 = Const [3]
  v8:i64 = Shl v6 v7
  v9:ptr = PtrAdd v0 v8
  v10:f64 = Load v9
  v11:ptr = PtrAdd v1 v8
  v12:f64 = Load v11
  v14:f64 = FMul v3 v10
  v15:f64 = FAdd v12 v14
  v16:void = Store v11 v15
  v17:i64 = Const [1]
  v13:i64 = Add v6 v17
  v18:i1 = ICmp [slt] v13 v2
  If v18 -> b2 b3
b3: <- b0 b2
  Ret
\}
func @scale32(ptr, i64, f32) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:f32 = Param [2]
  v3:i64 = Const [0]
  v4:i1 = ICmp [ult] v3 v1
  If v4 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v5:i64 = Phi v3 v11
  v6:i64 = Const [4]
  v7:i64 = Mul v5 v6
  v8:ptr = PtrAdd v0 v7
  v9:f32 = Load v8
  v10:f32 = FMul v9 v2
  v12:void = Store v8 v10
  v13:i64 = Const [1]
  v11:i64 = Add v5 v13
  v14:i1 = ICmp [ult] v11 v1
  If v14 -> b2 b3
b3: <- b0 b2
  Ret
\}
func @shift(ptr, i64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i1 = ICmp [slt] v2 v1
  If v3 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v4:i64 = Phi v2 v11
  v5:i64 = Const [3]
  v6:i64 = Shl v4 v5
  v7:ptr = PtrAdd v0 v6
  v8:f64 = Load v7
  v9:f64 = FAdd v8 v8
  v10:i64 = Const [8]
  v12:ptr = PtrAdd v7 v10
  v13:void = Store v12 v9
  v14:i64 = Const [1]
  v11:i64 = Add v4 v14
  v15:i1 = ICmp [slt] v11 v1
  If v15 -> b2 b3
b3: <- b0 b2
  Ret
\}
func @back(ptr, i64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i1 = ICmp [slt] v2 v1
  If v3 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v4:i64 = Phi v2 v11
  v14:i64 = Const [1]
  v11:i64 = Add v4 v14
  v5:i64 = Const [3]
  v6:i64 = Shl v4 v5
  v7:ptr = PtrAdd v0 v6
  v16:i64 = Shl v11 v5
  v17:ptr = PtrAdd v0 v16
  v8:f64 = Load v17
  v10:f64 = Const [1]
  v9:f64 = FAdd v8 v10
  v13:void = Store v7 v9
  v15:i1 = ICmp [slt] v11 v1
  If v15 -> b2 b3
b3: <- b0 b2
  Ret
\}
func @neg32(ptr, ptr, i64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i1 = ICmp [slt] v3 v2
  If v4 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v5:i64 = Phi v3 v6
  v7:i64 = Const [2]
  v8:i64 = Shl v5 v7
  v9:ptr = PtrAdd v1 v8
  v10:f32 = Load v9
  v11:f32 = FAbs v10
  v12:f32 = FSqrt v11
  v13:f32 = FNeg v12
  v14:ptr = PtrAdd v0 v8
  v15:void = Store v14 v13
  v16:i64 = Const [1]
  v6:i64 = Add v16 v5
  v17:i1 = ICmp [eq] v2 v6
  If v17 -> b3 b2
b3: <- b0 b2
  Ret
\}
func @fill(ptr, i64, i64, f64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:f64 = Param [3]
  v4:i1 = ICmp [sle] v1 v2
  If v4 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v5:i64 = Phi v1 v6
  v7:i64 = Const [8]
  v8:i64 = Mul v7 v5
  v9:ptr = PtrAdd v0 v8
  v10:void = Store v9 v3
  v11:i64 = Const [1]
  v6:i64 = Add v5 v11
  v12:i1 = ICmp [sgt] v6 v2
  If v12 -> b3 b2
b3: <- b0 b2
  Ret
\}
func @red(ptr, i64) f64 noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v20:f64 = Const [0]
  v3:i1 = ICmp [slt] v2 v1
  If v3 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v4:i64 = Phi v2 v11
  v21:f64 = Phi v20 v22
  v5:i64 = Const [3]
  v6:i64 = Shl v4 v5
  v7:ptr = PtrAdd v0 v6
  v8:f64 = Load v7
  v22:f64 = FAdd v21 v8
  v9:void = Store v7 v22
  v14:i64 = Const [1]
  v11:i64 = Add v4 v14
  v15:i1 = ICmp [slt] v11 v1
  If v15 -> b2 b3
b3: <- b0 b2
  v23:f64 = Phi v20 v22
  Ret v23
\}
func @init(ptr, i64, i64) void noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  Plain -> b1
b1: <- b0 b1
  v4:i64 = Phi v3 v5
  v6:i64 = Const [3]
  v7:i64 = Shl v4 v6
  v8:ptr = PtrAdd v0 v7
  v9:i64 = Const [37]
  v10:i64 = Mul v4 v9
  v11:i64 = Add v10 v2
  v12:i64 = Const [101]
  v13:i64 = SRem v11 v12
  v14:f64 = SIToFP v13
  v15:f64 = Const [0.125]
  v16:f64 = FMul v14 v15
  v17:void = Store v8 v16
  v18:i64 = Const [1]
  v5:i64 = Add v4 v18
  v19:i1 = ICmp [slt] v5 v1
  If v19 -> b1 b2
b2: <- b1
  Ret
\}
func @mix(ptr, i64, i64) i64 noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  Plain -> b1
b1: <- b0 b1
  v4:i64 = Phi v3 v5
  v20:i64 = Phi v2 v24
  v6:i64 = Const [3]
  v7:i64 = Shl v4 v6
  v8:ptr = PtrAdd v0 v7
  v21:i64 = Load v8
  v22:i64 = Const [31]
  v23:i64 = Mul v20 v22
  v24:i64 = Xor v23 v21
  v18:i64 = Const [1]
  v5:i64 = Add v4 v18
  v19:i1 = ICmp [slt] v5 v1
  If v19 -> b1 b2
b2: <- b1
  Ret v24
\}
";

// lvMain fills four buffers (A, B: f64, C, D: f32) from its argument, runs
// the kernels with trip counts 0, 1, 2, 3, 5 and 17 on separate,
// identical and overlapping ranges, and returns a hash of the buffers.
fn lvMain() : str {
    var sb = StrBuf.new();
    ref sb.write("func @main(i64) i64 \{\nb0:\n  v0:i64 = Param [0]\n");
    for k in [1, 2, 3, 4] { ref sb.write("  v{k}:ptr = Alloca [512, 16]\n"); }
    ref sb.write("  v5:i64 = Const [64]\n  v6:i64 = Const [128]\n  v7:i64 = Const [4]\n  v8:i64 = Const [8]\n  v9:i64 = Const [2]\n");
    ref sb.write("  v10:i64 = Add v0 v8\n  v11:i64 = Mul v0 v9\n  v12:i64 = Sub v8 v0\n");
    ref sb.write("  v13:void = Call @init (ptr, i64, i64) void v1 v5 v0\n");
    ref sb.write("  v14:void = Call @init (ptr, i64, i64) void v2 v5 v10\n");
    ref sb.write("  v15:void = Call @init (ptr, i64, i64) void v3 v5 v11\n");
    ref sb.write("  v16:void = Call @init (ptr, i64, i64) void v4 v5 v12\n");
    // offset pointers: A+8, B+4, C+4, C+8
    ref sb.write("  v17:ptr = PtrAdd v1 v8\n  v18:ptr = PtrAdd v2 v7\n  v19:ptr = PtrAdd v3 v7\n  v20:ptr = PtrAdd v3 v8\n");
    ref sb.write("  v21:f64 = Const [1.5]\n  v22:f64 = Const [0.25]\n  v23:f64 = Const [-0.75]\n  v24:f32 = Const [1.25]\n  v25:f32 = Const [-0.5]\n");
    ref sb.write("  v26:f64 = Const [0]\n");
    var acc = 26;
    var v = 30;
    for n in [0, 1, 2, 3, 5, 17] {
        let nv = v;
        ref sb.write("  v{nv}:i64 = Const [{n}]\n");
        ref sb.write("  v{nv + 1}:i64 = Const [2]\n  v{nv + 2}:i64 = Const [{n + 1}]\n");
        v += 3;
        var calls = List<str>();
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v1 v2 v{nv} v21");
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v2 v2 v{nv} v22");
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v1 v17 v{nv} v23");
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v17 v1 v{nv} v21");
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v18 v2 v{nv} v22");
        ref calls.push("@saxpy (ptr, ptr, i64, f64) void v2 v18 v{nv} v23");
        ref calls.push("@scale32 (ptr, i64, f32) void v3 v{nv} v24");
        ref calls.push("@scale32 (ptr, i64, f32) void v19 v{nv} v25");
        ref calls.push("@shift (ptr, i64) void v1 v{nv}");
        ref calls.push("@back (ptr, i64) void v2 v{nv}");
        ref calls.push("@neg32 (ptr, ptr, i64) void v4 v3 v{nv}");
        ref calls.push("@neg32 (ptr, ptr, i64) void v19 v3 v{nv}");
        ref calls.push("@neg32 (ptr, ptr, i64) void v3 v20 v{nv}");
        ref calls.push("@fill (ptr, i64, i64, f64) void v1 v{nv + 1} v{nv + 2} v23");
        for c in calls {
            ref sb.write("  v{v}:void = Call {c}\n");
            v += 1;
        }
        ref sb.write("  v{v}:f64 = Call @red (ptr, i64) f64 v2 v{nv}\n  v{v + 1}:f64 = FAdd v{acc} v{v}\n");
        acc = v + 1;
        v += 2;
    }
    ref sb.write("  v{v}:i64 = Bitcast v{acc}\n");
    var hv = v;
    v += 1;
    for k in [1, 2, 3, 4] {
        ref sb.write("  v{v}:i64 = Call @mix (ptr, i64, i64) i64 v{k} v5 v{hv}\n");
        hv = v;
        v += 1;
    }
    ref sb.write("  Ret v{hv}\n\}\n");
    sb.str()
}

fn vecOps(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if ir.isVec(f.vType[v]) || (f.vOp[v] == ir.OP_STORE && ir.isVec(f.vType[f.vArgs[v][1]])) { n += 1; }
        }
    }
    n
}

fn vecStores(view ir.Func f, int t) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_STORE && f.vType[f.vArgs[v][1]] == t { n += 1; }
        }
    }
    n
}

fn lvSrc() : str { "entry @main\n{LV_KERNELS}{lvMain()}" }

fn TestLoopVecKernels(ref t.T t) {
    let src = lvSrc();
    let before = parse.parseModule(src);
    let m = h.runPasses(ref t, src, ["loopvec", "sccp", "simplifycfg", "dce"]);
    if t.failed() { return; }
    for name in ["saxpy", "back", "fill"] {
        let f = h.fnOf(m, name);
        if vecStores(f, ir.F64X2) != 1 { ref t.errorf("{name}: want one f64x2 store:\n{h.funcText(m, f)}"); }
    }
    for name in ["scale32", "neg32"] {
        let f = h.fnOf(m, name);
        if vecStores(f, ir.F32X4) != 1 { ref t.errorf("{name}: want one f32x4 store:\n{h.funcText(m, f)}"); }
    }
    let sx = h.fnOf(m, "saxpy");
    if opt.countOps(sx, [ir.OP_VSPLAT]) != 1 || opt.countOps(sx, [ir.OP_FMUL]) != 2 {
        ref t.errorf("saxpy: want a splat of a and a scalar remainder:\n{h.funcText(m, sx)}");
    }
    for name in ["shift", "red", "init", "mix"] {
        let f = h.fnOf(m, name);
        if vecOps(f) != 0 { ref t.errorf("{name} must stay scalar:\n{h.funcText(m, f)}"); }
    }
    for x in [0, 1, 7, -3, 100] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
    // a second run leaves the remainder loops alone
    var m2 = parse.parseModule(h.modText(m));
    let e = h.runPass(ref m2, "loopvec");
    if e != "" {
        ref t.errorf(e);
        return;
    }
    for name in ["saxpy", "scale32", "back", "neg32", "fill"] {
        if vecOps(h.fnOf(m2, name)) != vecOps(h.fnOf(m, name)) { ref t.errorf("{name} vectorized twice:\n{h.funcText(m2, h.fnOf(m2, name))}"); }
    }
}

// TestLoopVecPipeline: -O2 and -O3 vectorize the kernels and keep their
// behaviour; -Os and a target without SIMD (vectorize off) do not.
fn TestLoopVecPipeline(ref t.T t) {
    let src = lvSrc();
    let before = parse.parseModule(src);
    for level in [2, 3] {
        let m = h.optimized(ref t, src, level);
        if t.failed() { return; }
        if vecStores(h.fnOf(m, "saxpy"), ir.F64X2) == 0 { ref t.errorf("-O{level}: saxpy not vectorized:\n{h.funcText(m, h.fnOf(m, "saxpy"))}"); }
        if vecStores(h.fnOf(m, "scale32"), ir.F32X4) == 0 { ref t.errorf("-O{level}: scale32 not vectorized"); }
        if vecOps(h.fnOf(m, "shift")) != 0 { ref t.errorf("-O{level}: shift vectorized"); }
        for x in [0, 5, -11] {
            if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
        }
    }
    for size in [true, false] {
        var m = parse.parseModule(src);
        var c = opt.newCtx(mem.take(m), 2, size);
        c.verify = true;
        if !size { c.vectorize = false; }
        let e = opt.optimizeWith(ref c, 2);
        if e != "" {
            ref t.errorf(e);
            return;
        }
        for f in c.m.funcs {
            if vecOps(f) != 0 { ref t.errorf("size={size} vectorize={c.vectorize}: {f.name} vectorized"); }
        }
    }
}

fn register(ref t.Suite s) {
    ref s.add("TestLoopVecKernels");
    ref s.add("TestLoopVecPipeline");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestLoopVecKernels" { TestLoopVecKernels(ref tt); return true; }
    if name == "TestLoopVecPipeline" { TestLoopVecPipeline(ref tt); return true; }
    false
}
