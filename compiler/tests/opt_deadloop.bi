// opt_deadloop: the test of compiler/opt/deadloop_test.go.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mopt.opt;

fn deadLoopSrc(view str pred, view str step, bool store) : str {
    let body = if store { "  v9:void = Store v1 v5\n" } else { "" };
    "func @f(i64, ptr) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Const [0]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v2 v5
  v8:i1 = ICmp [{pred}] v4 v0
  If v8 -> b2 b3
b2: <- b1
  v6:i64 = Const [{step}]
  v5:i64 = Add v4 v6
{body}  Plain -> b1
b3: <- b1
  v7:i64 = Const [42]
  Ret v7
\}"
}

fn TestDeleteDeadLoops(ref t.T t) {
    let preds = ["slt", "ult", "ne", "sle", "slt", "slt"];
    let steps = ["1", "1", "1", "1", "2", "1"];
    let stores = [false, false, false, false, false, true];
    // sle: n = MaxInt64 never ends; step 2: may wrap past n; the store
    // writes memory
    let deleted = [true, true, true, false, false, false];
    var i = 0;
    while i < 6 {
        let src = deadLoopSrc(preds[i], steps[i], stores[i]);
        let m = h.runPasses(ref t, src, ["deadloops"]);
        if t.failed() { return; }
        let got = opt.countOps(h.fnOf(m, "f"), [ir.OP_PHI]) == 0;
        if got != deleted[i] {
            ref t.errorf("{preds[i]} step {steps[i]} store {stores[i]}: deleted={got}, want {deleted[i]}\n{h.modText(m)}");
        }
        if deleted[i] && !h.modText(m).contains("Ret") { ref t.errorf("lost the return:\n{h.modText(m)}"); }
        i += 1;
    }
}

fn register(ref t.Suite s) { ref s.add("TestDeleteDeadLoops"); }

fn run(str name, ref t.T tt) : bool {
    if name == "TestDeleteDeadLoops" { TestDeleteDeadLoops(ref tt); return true; }
    false
}
