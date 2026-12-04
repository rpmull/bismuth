// opt_hoistaddr: loop address reassociation (loops.hoistAddresses). An
// address p + ((a + j) << k) or p + (a + j) * k in a loop over j, with p and
// a invariant, gets its base p + (a << k) computed in the preheader; one
// with a constant a keeps its shape; behaviour is unchanged.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;

// rowsum(p, n, r): for j in 0..n, sums the i64 at p + ((r*n + j) << 3)
// (shift scale), the i32 at p + (j + r) * 12 (multiply scale, the
// varying operand first) and the i64 at p + ((j + 5) << 3) (constant: left
// alone). main fills 512 bytes and sums rowsum for a few rows and lengths.
const HA_SRC = "entry @main
func @rowsum(ptr, i64, i64) i64 noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i64 = Mul v2 v1
  v5:i1 = ICmp [slt] v3 v1
  If v5 -> b1 b3
b1: <- b0
  Plain -> b2
b2: <- b1 b2
  v6:i64 = Phi v3 v20
  v7:i64 = Phi v3 v19
  v8:i64 = Add v4 v6
  v9:i64 = Const [3]
  v10:i64 = Shl v8 v9
  v11:ptr = PtrAdd v0 v10
  v12:i64 = Load v11
  v13:i64 = Add v6 v2
  v14:i64 = Const [12]
  v15:i64 = Mul v13 v14
  v16:ptr = PtrAdd v0 v15
  v17:i32 = Load v16
  v18:i64 = SExt v17
  v21:i64 = Const [5]
  v22:i64 = Add v6 v21
  v23:i64 = Shl v22 v9
  v24:ptr = PtrAdd v0 v23
  v25:i64 = Load v24
  v26:i64 = Add v7 v12
  v27:i64 = Add v26 v18
  v19:i64 = Add v27 v25
  v28:i64 = Const [1]
  v20:i64 = Add v6 v28
  v29:i1 = ICmp [slt] v20 v1
  If v29 -> b2 b3
b3: <- b0 b2
  v30:i64 = Phi v3 v19
  Ret v30
\}
func @main(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [512, 16]
  v2:i64 = Const [0]
  v3:i64 = Const [64]
  Plain -> b1
b1: <- b0 b1
  v4:i64 = Phi v2 v10
  v5:i64 = Mul v4 v0
  v6:i64 = Const [7]
  v7:i64 = Add v5 v6
  v8:i64 = Const [3]
  v9:i64 = Shl v4 v8
  v11:ptr = PtrAdd v1 v9
  v12:void = Store v11 v7
  v13:i64 = Const [1]
  v10:i64 = Add v4 v13
  v14:i1 = ICmp [slt] v10 v3
  If v14 -> b1 b2
b2: <- b1
  v20:i64 = Const [4]
  v21:i64 = Const [3]
  v22:i64 = Const [1]
  v23:i64 = Call @rowsum (ptr, i64, i64) i64 v1 v20 v21
  v24:i64 = Call @rowsum (ptr, i64, i64) i64 v1 v21 v22
  v25:i64 = Call @rowsum (ptr, i64, i64) i64 v1 v2 v20
  v26:i64 = Call @rowsum (ptr, i64, i64) i64 v1 v22 v2
  v27:i64 = Add v23 v24
  v28:i64 = Add v27 v25
  v29:i64 = Add v28 v26
  Ret v29
\}
";

// preheaderAdds counts the PtrAdds in the block that jumps into the loop
// header of rowsum (the loop block is the one that branches to itself).
fn preheaderAdds(view ir.Func f) : int {
    var lb = -1;
    for b in f.blocks {
        for s in f.bSuccs[b] {
            if s == b { lb = b; }
        }
    }
    if lb < 0 { return -1; }
    var n = 0;
    for p in f.bPreds[lb] {
        if p == lb { continue; }
        for v in f.bValues[p] {
            if f.vOp[v] == ir.OP_PTRADD { n += 1; }
        }
    }
    n
}

// loopAdds counts the Adds left in rowsum's loop block.
fn loopAdds(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        var selfLoop = false;
        for s in f.bSuccs[b] {
            if s == b { selfLoop = true; }
        }
        if !selfLoop { continue; }
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ADD { n += 1; }
        }
    }
    n
}

fn TestHoistAddrPass(ref t.T t) {
    let before = parse.parseModule(HA_SRC);
    let m = h.runPasses(ref t, HA_SRC, ["hoistaddr", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "rowsum");
    // the two sums with an invariant operand get a hoisted base each
    if preheaderAdds(f) != 2 { ref t.errorf("want 2 hoisted bases:\n{h.funcText(m, f)}"); }
    // their adds are gone from the loop; j + 5, the sums and j + 1 stay
    if loopAdds(f) != 5 { ref t.errorf("want 5 adds left in the loop:\n{h.funcText(m, f)}"); }
    for x in [0, 1, 3, -7] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
    // a second run finds nothing more to do
    var m2 = parse.parseModule(h.modText(m));
    let e = h.runPass(ref m2, "hoistaddr");
    if e != "" {
        ref t.errorf(e);
        return;
    }
    if preheaderAdds(h.fnOf(m2, "rowsum")) != 2 { ref t.errorf("second run changed rowsum:\n{h.funcText(m2, h.fnOf(m2, "rowsum"))}"); }
}

// TestHoistAddrPipeline: the -O2 pipeline keeps rowsum's behaviour.
fn TestHoistAddrPipeline(ref t.T t) {
    let before = parse.parseModule(HA_SRC);
    let m = h.optimized(ref t, HA_SRC, 2);
    if t.failed() { return; }
    for x in [0, 2, -5] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
}

fn register(ref t.Suite s) {
    ref s.add("TestHoistAddrPass");
    ref s.add("TestHoistAddrPipeline");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestHoistAddrPass" { TestHoistAddrPass(ref tt); return true; }
    if name == "TestHoistAddrPipeline" { TestHoistAddrPipeline(ref tt); return true; }
    false
}
