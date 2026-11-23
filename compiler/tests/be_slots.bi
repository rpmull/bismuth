// be_slots: stack slot sharing (mbe/slots.bi, issue #472): which allocas
// share a frame slot, and which keep their own.

import tests.t;
import mir.ir;
import mir.parse;
import mbe.slots;

const SRC = "import func @ext(ptr) void
import func @_setjmp(ptr) i32
global @g size=8 align=8
func @use(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
\}
func @keep(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = GlobalAddr @g
  v2:void = Store v1 v0
  v3:i64 = Const [0]
  Ret v3
\}
func @rec(ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Load v0
  v3:i64 = Const [0]
  v4:i1 = ICmp [eq] v1 v3
  If v4 -> b1 b2
b1: <- b0
  Ret v2
b2: <- b0
  v5:i64 = Const [1]
  v6:i64 = Sub v1 v5
  v7:i64 = Call @rec (ptr, i64) i64 v0 v6
  Ret v7
\}
func @straight(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [64, 8]
  v2:ptr = Alloca [32, 8]
  v3:ptr = Alloca [16, 8]
  v20:ptr = Alloca [8, 8]
  v21:ptr = Alloca [8, 8]
  v22:ptr = Alloca [8, 8]
  v4:void = Store v1 v0
  v5:i64 = Load v1
  v6:void = Store v20 v5
  v7:void = Store v2 v0
  v8:i64 = Call @use (ptr) i64 v2
  v9:i64 = Load v20
  v10:void = Call @ext (ptr) void v3
  v11:i64 = Add v8 v9
  v12:i64 = Call @keep (ptr) i64 v21
  v13:void = Store v22 v0
  v14:i64 = Call @rec (ptr, i64) i64 v22 v0
  v15:i64 = Add v11 v12
  v16:i64 = Add v15 v14
  Ret v16
\}
func @loop(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v30:ptr = Alloca [16, 8]
  v3:i64 = Const [16]
  v4:i8 = Const [0]
  v5:i64 = Const [0]
  v13:i64 = Const [8]
  v31:void = Store v30 v0
  Plain -> b1
b1: <- b0 b1
  v6:i64 = Phi v5 v12
  v7:void = Memset v1 v4 v3
  v8:i64 = Load v1
  v9:void = Store v2 v8
  v10:ptr = PtrAdd v2 v13
  v11:void = Store v10 v6
  v14:i64 = Load v10
  v12:i64 = Add v6 v14
  v15:i1 = ICmp [slt] v12 v0
  If v15 -> b1 b2
b2: <- b1
  v32:i64 = Load v30
  v33:i64 = Add v12 v32
  Ret v33
\}
func @partial(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v5:i64 = Const [0]
  v13:i64 = Const [8]
  Plain -> b1
b1: <- b0 b1
  v6:i64 = Phi v5 v12
  v9:void = Store v1 v6
  v8:i64 = Load v1
  v10:ptr = PtrAdd v2 v13
  v11:void = Store v10 v8
  v14:i64 = Load v2
  v12:i64 = Add v6 v14
  v15:i1 = ICmp [slt] v12 v0
  If v15 -> b1 b2
b2: <- b1
  Ret v12
\}
func @jumps(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:ptr = Alloca [64, 8]
  v4:i32 = Call @_setjmp (ptr) i32 v3
  v5:void = Store v1 v0
  v6:i64 = Load v1
  v7:void = Store v2 v6
  v8:i64 = Load v2
  Ret v8
\}
";

fn register(ref t.Suite s) {
    ref s.add("TestSlotsShareDisjoint");
    ref s.add("TestSlotsLoops");
    ref s.add("TestSlotsKeepOwn");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestSlotsShareDisjoint" { TestSlotsShareDisjoint(ref tt); return true; }
    if name == "TestSlotsLoops" { TestSlotsLoops(ref tt); return true; }
    if name == "TestSlotsKeepOwn" { TestSlotsKeepOwn(ref tt); return true; }
    false
}

fn funcIdx(view ir.Module m, view str name) : int {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].name == name { return i; }
        i += 1;
    }
    -1
}

fn groupOf(view slots.Plan p, int v) : int { if v < p.group.len() { p.group[v] } else { -1 } }

// TestSlotsShareDisjoint: slots used one after the other share, slots
// live together don't, and an address that escapes (to C, or to a
// parameter that captures it) keeps its slot; a parameter passed only to
// itself in recursion is nocapture.
fn TestSlotsShareDisjoint(ref t.T tt) {
    let m = parse.parseModule(SRC);
    let nc = slots.noCapture(m);
    if !nc.param("use", 0) { ref tt.errorf("use's load-only parameter is not nocapture"); }
    if nc.param("keep", 0) { ref tt.errorf("keep's stored parameter is nocapture"); }
    if !nc.param("rec", 0) { ref tt.errorf("rec's self-recursive parameter is not nocapture"); }
    let p = slots.share(m.funcs[funcIdx(m, "straight")], nc, false);
    let g1 = groupOf(p, 1);
    let g2 = groupOf(p, 2);
    let g20 = groupOf(p, 20);
    if g1 < 0 || g1 != g2 { ref tt.errorf("v1 and v2 are never live together: want one group, got {g1} and {g2}"); }
    if g20 < 0 || g20 == g2 { ref tt.errorf("v20 is live across v2's life: want its own group, got {g20} (v2: {g2})"); }
    if groupOf(p, 3) >= 0 { ref tt.errorf("v3 goes to a C function: want its own slot, got group {groupOf(p, 3)}"); }
    if groupOf(p, 21) >= 0 { ref tt.errorf("v21 goes to a capturing parameter: want its own slot, got group {groupOf(p, 21)}"); }
    if groupOf(p, 22) < 0 { ref tt.errorf("v22 goes to a nocapture parameter: want it shared"); }
    if g1 >= 0 && p.gSize[g1] != 64 { ref tt.errorf("v1's group: want 64 bytes, got {p.gSize[g1]}"); }
}

// TestSlotsLoops: a slot written before a loop and read after it is live
// through the loop; slots overwritten whole at the top of each iteration
// (by a Memset, or by stores that cover them) are not live around the
// back edge, but a slot only partly written in the loop is.
fn TestSlotsLoops(ref t.T tt) {
    let m = parse.parseModule(SRC);
    let nc = slots.noCapture(m);
    let p = slots.share(m.funcs[funcIdx(m, "loop")], nc, false);
    let g1 = groupOf(p, 1);
    let g2 = groupOf(p, 2);
    let g30 = groupOf(p, 30);
    if g1 < 0 || g1 != g2 { ref tt.errorf("v1 and v2 are killed in each iteration: want one group, got {g1} and {g2}"); }
    if g30 < 0 || g30 == g1 { ref tt.errorf("v30 is live through the loop: want its own group, got {g30} (v1: {g1})"); }
    let q = slots.share(m.funcs[funcIdx(m, "partial")], nc, false);
    if groupOf(q, 1) == groupOf(q, 2) { ref tt.errorf("v2 is only partly written in the loop, so it is live around it: want v1 and v2 apart, both got {groupOf(q, 1)}"); }
}

// TestSlotsKeepOwn: with debug information a variable's slot is not
// shared, and a function that calls setjmp shares nothing.
fn TestSlotsKeepOwn(ref t.T tt) {
    var m = parse.parseModule(SRC);
    let nc = slots.noCapture(m);
    let fi = funcIdx(m, "straight");
    ref m.funcs[fi].dvSlot.push(2);
    let p = slots.share(m.funcs[fi], nc, true);
    if groupOf(p, 2) >= 0 { ref tt.errorf("v2 is a variable's slot under -g: want its own slot, got group {groupOf(p, 2)}"); }
    let q = slots.share(m.funcs[fi], nc, false);
    if groupOf(q, 2) < 0 { ref tt.errorf("without -g v2 should be shared"); }
    let j = slots.share(m.funcs[funcIdx(m, "jumps")], nc, false);
    for g in j.group {
        if g >= 0 {
            ref tt.errorf("a function calling setjmp shares slots");
            break;
        }
    }
}
