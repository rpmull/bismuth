// opt_nocapture: the tests of compiler/opt/nocapture_test.go.

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mopt.opt;
import mopt.inline;

// A stack slot handed only to a nocapture parameter keeps precise alias
// facts: stores through unrelated pointers and calls that do not receive it
// leave its contents known.
fn TestNoCaptureAllocaForwarding(ref t.T t) {
    var m = h.runPasses(ref t, NOCAP_TMPL.replace("@CALLEE", "@reader"), ["gvn"]);
    if t.failed() { return; }
    var n = opt.countOps(h.fnOf(m, "f"), [ir.OP_LOAD]);
    if n != 0 { ref t.errorf("nocapture slot: want its load forwarded, got {n} loads:\n{h.funcText(m, h.fnOf(m, "f"))}"); }
    m = h.runPasses(ref t, NOCAP_TMPL.replace("@CALLEE", "@keeper"), ["gvn"]);
    if t.failed() { return; }
    n = opt.countOps(h.fnOf(m, "f"), [ir.OP_LOAD]);
    if n != 1 { ref t.errorf("captured slot: the load must stay, got {n} loads:\n{h.funcText(m, h.fnOf(m, "f"))}"); }
}

// Mutual recursion through a parameter keeps it capturing (the fixed point
// starts pessimistic).
fn TestNoCaptureRecursionPessimistic(ref t.T t) {
    var c = opt.newCtx(parse.parseModule(NOCAP_REC), 2, false);
    inline.computeAttrs(ref c);
    if c.paramNoCapture("a", 0) || c.paramNoCapture("b", 0) { ref t.errorf("recursive parameters proven nocapture"); }
    if !c.paramNoCapture("c", 0) { ref t.errorf("load-only parameter not nocapture"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestNoCaptureAllocaForwarding");
    ref s.add("TestNoCaptureRecursionPessimistic");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestNoCaptureAllocaForwarding" { TestNoCaptureAllocaForwarding(ref tt); return true; }
    if name == "TestNoCaptureRecursionPessimistic" { TestNoCaptureRecursionPessimistic(ref tt); return true; }
    false
}

// ---------------------------------------------------------------- sources

const NOCAP_TMPL = "import func @ext(ptr) void
global @g size=8 align=8
func @reader(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
\}
func @keeper(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = GlobalAddr @g
  v2:void = Store v1 v0
  v3:i64 = Const [0]
  Ret v3
\}
func @f(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:i64 = Const [7]
  v3:void = Store v1 v2
  v4:i64 = Call @CALLEE (ptr) i64 v1
  v5:i64 = Const [9]
  v6:void = Store v0 v5
  v7:void = Call @ext (ptr) void v0
  v8:i64 = Load v1
  v9:i64 = Add v4 v8
  Ret v9
\}";

const NOCAP_REC = "func @a(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Call @b (ptr) i64 v0
  Ret v1
\}
func @b(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Call @a (ptr) i64 v0
  Ret v1
\}
func @c(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
\}";

