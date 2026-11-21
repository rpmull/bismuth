// opt_frontend: the tests of compiler/opt/frontend_test.go: IR shaped like
// the Bismuth frontend's output, optimized and interpreted.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mir.interp;
import mopt.opt;

// makeList builds a List<i64> {data, len, cap} on the interpreter heap.
fn makeList(ref interp.Interpreter it, view List<int> xs) : int {
    let data = ref it.alloc(8 * xs.len());
    var i = 0;
    while i < xs.len() {
        ref it.writeInt(data + 8 * i, 8, xs[i]);
        i += 1;
    }
    let l = ref it.alloc(24);
    ref it.writeInt(l, 8, data);
    ref it.writeInt(l + 8, 8, xs.len());
    ref it.writeInt(l + 16, 8, xs.len());
    l
}

fn callSum(ref t.T t, view ir.Module m, view List<int> xs) : int {
    var it = interp.newInterpreter(m);
    let l = makeList(ref it, xs);
    let r = h.icall(ref it, m, "sum", [l]);
    if r.err != "" { ref t.errorf("sum: {r.err}"); }
    r.r
}

fn TestListSumBoundsCheckElimination(ref t.T t) {
    let orig = parse.parseModule(LIST_SUM_SRC);
    var xs = List<int>();
    for x in [3, -1, 4, 1, 5, 9, 2, 6] { ref xs.push(x); }
    let want = callSum(ref t, orig, xs);
    if t.failed() { return; }
    for level in [2, 3] {
        let m = h.optimized(ref t, LIST_SUM_SRC, level);
        if t.failed() { return; }
        let f = h.fnOf(m, "sum");
        let got = callSum(ref t, m, xs);
        if t.failed() { return; }
        if got != want {
            ref t.errorf("level {level}: sum = {got}, want {want}");
            return;
        }
        let empty = callSum(ref t, m, List<int>());
        if t.failed() { return; }
        if empty != 0 {
            ref t.errorf("level {level}: empty sum = {empty}");
            return;
        }
        let nc = opt.countOps(f, [ir.OP_CALL, ir.OP_CALLIND]);
        if nc != 0 { ref t.errorf("level {level}: {nc} calls remain:\n{h.funcText(m, f)}"); }
        let na = opt.countOps(f, [ir.OP_ALLOCA, ir.OP_STORE]);
        if na != 0 { ref t.errorf("level {level}: {na} allocas/stores remain:\n{h.funcText(m, f)}"); }
        let lbs = h.loopBlocks(f);
        if lbs.len() != 1 {
            ref t.errorf("level {level}: want a single-block loop, got {lbs.len()} blocks:\n{h.funcText(m, f)}");
            return;
        }
        // the loop body: phi(s), one load, address arithmetic, adds, compare
        let body = lbs[0];
        var loads = 0;
        var other = 0;
        for v in f.bValues[body] {
            let o = f.vOp[v];
            if o == ir.OP_LOAD {
                loads += 1;
            } else if o != ir.OP_PHI && o != ir.OP_CONST {
                other += 1;
            }
        }
        if loads != 1 || other > 5 {
            ref t.errorf("level {level}: loop not tight ({loads} loads, {other} other ops):\n{h.funcText(m, f)}");
        }
        if f.bKind[body] != ir.BLOCK_IF || (f.bSuccs[body][0] != body && f.bSuccs[body][1] != body) {
            ref t.errorf("level {level}: loop is not rotated into a single bottom-tested block:\n{h.funcText(m, f)}");
        }
    }
}

// A bounds check that can fail must stay.
fn TestBoundsCheckKeptWhenNeeded(ref t.T t) {
    let src = LIST_SUM_SRC.replace("v14:i1 = ICmp [slt] v12 v13", "v14:i1 = ICmp [sle] v12 v13");
    let m = h.optimized(ref t, src, 3);
    if t.failed() { return; }
    let f = h.fnOf(m, "sum");
    var panics = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == "bi_panic_index" { panics += 1; }
        }
    }
    if panics == 0 {
        ref t.errorf("bounds check removed although i == len is reachable:\n{h.funcText(m, f)}");
        return;
    }
    var it = interp.newInterpreter(m);
    let l = makeList(ref it, [1, 2]);
    let r = h.icall(ref it, m, "sum", [l]);
    if r.err == "" || !r.err.contains("bi_panic_index") {
        ref t.errorf("expected panic, got {r.err}");
        return;
    }
    // the panic edge is marked unlikely
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_IF {
            var k = 0;
            while k < f.bSuccs[b].len() {
                if f.bKind[f.bSuccs[b][k]] == ir.BLOCK_UNREACHABLE {
                    let want = if k == 0 { -1 } else { 1 };
                    if f.bLikely[b] != want { ref t.errorf("b{b}: Likely = {f.bLikely[b]}, want {want}"); }
                }
                k += 1;
            }
        }
    }
}

fn runVec3(ref t.T t, view ir.Module m) : int {
    var it = interp.newInterpreter(m);
    let p = ref it.alloc(24);
    let q = ref it.alloc(24);
    var f64 a = 1.5;
    var f64 b = -2.0;
    var f64 c = 3.0;
    ref it.writeInt(p, 8, core.bitcast<int>(a));
    ref it.writeInt(p + 8, 8, core.bitcast<int>(b));
    ref it.writeInt(p + 16, 8, core.bitcast<int>(c));
    a = 0.25;
    b = 4.0;
    c = -1.0;
    ref it.writeInt(q, 8, core.bitcast<int>(a));
    ref it.writeInt(q + 8, 8, core.bitcast<int>(b));
    ref it.writeInt(q + 16, 8, core.bitcast<int>(c));
    let r = h.icall(ref it, m, "f", [p, q]);
    if r.err != "" { ref t.errorf(r.err); }
    r.r
}

fn TestVec3SROA(ref t.T t) {
    let want = runVec3(ref t, parse.parseModule(VEC3_SRC));
    if t.failed() { return; }
    for level in [1, 2, 3] {
        let m = h.optimized(ref t, VEC3_SRC, level);
        if t.failed() { return; }
        let got = runVec3(ref t, m);
        if t.failed() { return; }
        if got != want {
            ref t.errorf("level {level}: got {got} want {want}");
            return;
        }
        let f = h.fnOf(m, "f");
        if level >= 2 {
            let n = opt.countOps(f, [ir.OP_ALLOCA, ir.OP_MEMCPY, ir.OP_STORE, ir.OP_CALL]);
            if n != 0 { ref t.errorf("level {level}: {n} allocas/memcpys/stores/calls remain:\n{h.funcText(m, f)}"); }
            // 6 field loads, 3 fadds (p+q), 3 fadds (s+s), 3 fmul + 2 fadd
            // (dot); the vectorizer loads x and y together (a vector load
            // counts its lanes)
            var nl = 0;
            for b in f.blocks {
                for v in f.bValues[b] {
                    if f.vOp[v] == ir.OP_LOAD { nl += ir.lanes(f.vType[v]); }
                }
            }
            if nl != 6 { ref t.errorf("level {level}: {nl} loaded fields, want 6:\n{h.funcText(m, f)}"); }
        }
    }
}

fn TestOptionalStringSROA(ref t.T t) {
    let m = h.optimized(ref t, OPT_STRING_SRC, 2);
    if t.failed() { return; }
    let f = h.fnOf(m, "len_or");
    if opt.countOps(f, [ir.OP_ALLOCA, ir.OP_MEMCPY, ir.OP_MEMSET, ir.OP_LOAD, ir.OP_STORE, ir.OP_CALL]) != 0 {
        ref t.errorf("aggregate traffic remains:\n{h.funcText(m, f)}");
        return;
    }
    let r = interp.interp(m, "len_or", [0, 42, 7]);
    if r.err != "" || r.r != 42 {
        ref t.errorf("got {r.r} {r.err}");
        return;
    }
    if f.blocks.len() != 1 { ref t.errorf("expected straight-line code:\n{h.funcText(m, f)}"); }
}

// Closures passed to an inlined higher-order function become direct calls
// and are inlined in turn.
fn TestDevirtualizeAndInline(ref t.T t) {
    let m = h.optimized(ref t, HIGHER_ORDER_SRC, 2);
    if t.failed() { return; }
    let f = h.fnOf(m, "evens");
    if opt.countOps(f, [ir.OP_CALL, ir.OP_CALLIND]) != 0 {
        ref t.errorf("calls remain:\n{h.funcText(m, f)}");
        return;
    }
    var it = interp.newInterpreter(m);
    let arr = ref it.alloc(40);
    var i = 0;
    for x in [2, 3, 4, 7, 10] {
        ref it.writeInt(arr + 8 * i, 8, x);
        i += 1;
    }
    let r = h.icall(ref it, m, "evens", [arr, 5]);
    if r.err != "" || r.r != 3 { ref t.errorf("evens = {r.r} {r.err}"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestListSumBoundsCheckElimination");
    ref s.add("TestBoundsCheckKeptWhenNeeded");
    ref s.add("TestVec3SROA");
    ref s.add("TestOptionalStringSROA");
    ref s.add("TestDevirtualizeAndInline");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestListSumBoundsCheckElimination" { TestListSumBoundsCheckElimination(ref tt); return true; }
    if name == "TestBoundsCheckKeptWhenNeeded" { TestBoundsCheckKeptWhenNeeded(ref tt); return true; }
    if name == "TestVec3SROA" { TestVec3SROA(ref tt); return true; }
    if name == "TestOptionalStringSROA" { TestOptionalStringSROA(ref tt); return true; }
    if name == "TestDevirtualizeAndInline" { TestDevirtualizeAndInline(ref tt); return true; }
    false
}

// ---------------------------------------------------------------- sources

const LIST_SUM_SRC = "import func @bi_panic_index(i64, i64) void noreturn
func @List_i64__len(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Const [8]
  v2:ptr = PtrAdd v0 v1
  v3:i64 = Load v2
  Ret v3
\}
func @List_i64__slot(ptr, i64) ptr \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [8]
  v3:ptr = PtrAdd v0 v2
  v4:i64 = Load v3
  v5:i1 = ICmp [uge] v1 v4
  If v5 -> b1 b2
b1: <- b0
  v6:void = Call @bi_panic_index (i64, i64) void v1 v4
  Unreachable
b2: <- b0
  v7:ptr = Load v0
  v8:i64 = Mul v1 v2
  v9:ptr = PtrAdd v7 v8
  Ret v9
\}
func @List_i64__get(ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Call @List_i64__slot (ptr, i64) ptr v0 v1
  v3:i64 = Load v2
  Ret v3
\}
func @sum(ptr) i64 export \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:ptr = Alloca [8, 8]
  v3:ptr = Alloca [8, 8]
  v4:ptr = Alloca [8, 8]
  v5:void = Store v4 v0
  v6:i64 = Const [0]
  v7:void = Store v1 v6
  v8:ptr = Load v4
  v9:i64 = Call @List_i64__len (ptr) i64 v8
  v10:void = Store v3 v9
  v11:void = Store v2 v6
  Plain -> b1
b1: <- b0 b2
  v12:i64 = Load v2
  v13:i64 = Load v3
  v14:i1 = ICmp [slt] v12 v13
  If v14 -> b2 b3
b2: <- b1
  v15:ptr = Load v4
  v16:i64 = Load v2
  v17:i64 = Call @List_i64__get (ptr, i64) i64 v15 v16
  v18:i64 = Load v1
  v19:i64 = Add v18 v17
  v20:void = Store v1 v19
  v21:i64 = Load v2
  v22:i64 = Const [1]
  v23:i64 = Add v21 v22
  v24:void = Store v2 v23
  Plain -> b1
b3: <- b1
  v25:i64 = Load v1
  Ret v25
\}
";

const VEC3_SRC = "func @vec3_opAdd(ptr, ptr, ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:ptr = Param [2]
  v3:ptr = Alloca [24, 8]
  v4:f64 = Load v1
  v5:f64 = Load v2
  v6:f64 = FAdd v4 v5
  v7:void = Store v3 v6
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v1 v8
  v10:f64 = Load v9
  v11:ptr = PtrAdd v2 v8
  v12:f64 = Load v11
  v13:f64 = FAdd v10 v12
  v14:ptr = PtrAdd v3 v8
  v15:void = Store v14 v13
  v16:i64 = Const [16]
  v17:ptr = PtrAdd v1 v16
  v18:f64 = Load v17
  v19:ptr = PtrAdd v2 v16
  v20:f64 = Load v19
  v21:f64 = FAdd v18 v20
  v22:ptr = PtrAdd v3 v16
  v23:void = Store v22 v21
  v24:i64 = Const [24]
  v25:void = Memcpy v0 v3 v24
  Ret
\}
func @vec3_dot(ptr, ptr) f64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:f64 = Load v0
  v3:f64 = Load v1
  v4:f64 = FMul v2 v3
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v0 v5
  v7:f64 = Load v6
  v8:ptr = PtrAdd v1 v5
  v9:f64 = Load v8
  v10:f64 = FMul v7 v9
  v11:f64 = FAdd v4 v10
  v12:i64 = Const [16]
  v13:ptr = PtrAdd v0 v12
  v14:f64 = Load v13
  v15:ptr = PtrAdd v1 v12
  v16:f64 = Load v15
  v17:f64 = FMul v14 v16
  v18:f64 = FAdd v11 v17
  Ret v18
\}
func @f(ptr, ptr) f64 export \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:ptr = Alloca [24, 8]
  v3:ptr = Alloca [24, 8]
  v4:ptr = Alloca [24, 8]
  v5:ptr = Alloca [24, 8]
  v6:ptr = Alloca [24, 8]
  v7:i64 = Const [24]
  v8:void = Memcpy v2 v0 v7
  v9:void = Memcpy v3 v1 v7
  v10:void = Call @vec3_opAdd (ptr, ptr, ptr) void v4 v2 v3
  v11:void = Memcpy v5 v4 v7
  v12:void = Call @vec3_opAdd (ptr, ptr, ptr) void v6 v5 v5
  v13:ptr = Alloca [24, 8]
  v14:void = Memcpy v13 v6 v7
  v15:f64 = Call @vec3_dot (ptr, ptr) f64 v13 v3
  Ret v15
\}
";

const OPT_STRING_SRC = "func @mk(ptr, ptr, i64) void \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:ptr = Alloca [32, 8]
  v4:i8 = Const [0]
  v5:i64 = Const [32]
  v6:void = Memset v3 v4 v5
  v7:void = Store v3 v1
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v3 v8
  v10:void = Store v9 v2
  v11:i64 = Const [24]
  v12:ptr = PtrAdd v3 v11
  v13:i1 = Const [1]
  v14:void = Store v12 v13
  v15:void = Memcpy v0 v3 v5
  Ret
\}
func @len_or(ptr, i64, i64) i64 export \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:ptr = Alloca [32, 8]
  v4:ptr = Alloca [32, 8]
  v5:void = Call @mk (ptr, ptr, i64) void v3 v0 v1
  v6:i64 = Const [32]
  v7:void = Memcpy v4 v3 v6
  v8:i64 = Const [24]
  v9:ptr = PtrAdd v4 v8
  v10:i1 = Load v9
  If v10 -> b1 b2
b1: <- b0
  v11:i64 = Const [8]
  v12:ptr = PtrAdd v4 v11
  v13:i64 = Load v12
  Ret v13
b2: <- b0
  Ret v2
\}
";

const HIGHER_ORDER_SRC = "func @is_even(ptr, i64) i1 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [1]
  v3:i64 = And v1 v2
  v4:i64 = Const [0]
  v5:i1 = ICmp [eq] v3 v4
  Ret v5
\}
func @count_if(ptr, i64, ptr, ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Param [2]
  v3:ptr = Param [3]
  v4:i64 = Const [0]
  v5:i64 = Const [1]
  v6:i64 = Const [8]
  Plain -> b1
b1: <- b0 b4
  v7:i64 = Phi v4 v13
  v8:i64 = Phi v4 v14
  v9:i1 = ICmp [slt] v7 v1
  If v9 -> b2 b5
b2: <- b1
  v10:i64 = Mul v7 v6
  v11:ptr = PtrAdd v0 v10
  v12:i64 = Load v11
  v15:i1 = CallInd (ptr, i64) i1 v2 v3 v12
  If v15 -> b3 b4
b3: <- b2
  v16:i64 = Add v8 v5
  Plain -> b4
b4: <- b2 b3
  v14:i64 = Phi v8 v16
  v13:i64 = Add v7 v5
  Plain -> b1
b5: <- b1
  Ret v8
\}
func @evens(ptr, i64) i64 export \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = FuncAddr @is_even
  v3:ptr = Const [0]
  v4:i64 = Call @count_if (ptr, i64, ptr, ptr) i64 v0 v1 v2 v3
  Ret v4
\}
";

