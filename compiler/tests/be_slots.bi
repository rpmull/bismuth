// be_slots: stack slot sharing (mbe/slots.bi, issues #472 and #492):
// which allocas share a frame slot, at which offsets, and which keep their
// own; and spill slots shared by the register allocator.

import tests.t;
import mir.ir;
import mir.parse;
import mbe.slots;
import mbe.mir;
import mbe.regalloc;

const SRC = "import func @ext(ptr) void
import func @_setjmp(ptr) i32
global @g size=8 align=8
global @g16 size=16 align=8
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
  v20:void = Store v2 v5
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
func @padded(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:ptr = GlobalAddr @g16
  v4:i64 = Const [16]
  v5:i64 = Const [0]
  v13:i64 = Const [8]
  v14:i8 = Const [1]
  Plain -> b1
b1: <- b0 b1
  v6:i64 = Phi v5 v12
  v7:void = Store v2 v6
  v8:i64 = Load v2
  v9:void = Store v1 v8
  v10:ptr = PtrAdd v1 v13
  v11:void = Store v10 v14
  v15:void = Memcpy v3 v1 v4
  v12:i64 = Add v6 v8
  v16:i1 = ICmp [slt] v12 v0
  If v16 -> b1 b2
b2: <- b1
  Ret v12
\}
func @paddedKept(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:ptr = GlobalAddr @g16
  v4:i64 = Const [16]
  v5:i64 = Const [0]
  v13:i64 = Const [8]
  v14:i8 = Const [1]
  v20:i64 = Const [12]
  v21:ptr = PtrAdd v1 v20
  v22:i32 = Const [7]
  v23:void = Store v21 v22
  Plain -> b1
b1: <- b0 b1
  v6:i64 = Phi v5 v12
  v7:void = Store v2 v6
  v8:i64 = Load v2
  v9:void = Store v1 v8
  v10:ptr = PtrAdd v1 v13
  v11:void = Store v10 v14
  v15:void = Memcpy v3 v1 v4
  v12:i64 = Add v6 v8
  v16:i1 = ICmp [slt] v12 v0
  If v16 -> b1 b2
b2: <- b1
  Ret v12
\}
func @copies(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:ptr = Alloca [16, 8]
  v4:ptr = Alloca [16, 8]
  v5:i64 = Const [16]
  v6:i64 = Const [8]
  v7:void = Store v1 v0
  v8:ptr = PtrAdd v1 v6
  v9:void = Store v8 v0
  v10:void = Memcpy v2 v1 v5
  v11:i64 = Load v2
  v12:void = Store v3 v11
  v13:ptr = PtrAdd v3 v6
  v14:void = Store v13 v11
  v15:void = Memcpy v4 v3 v5
  v16:i64 = Load v3
  v17:i64 = Load v4
  v18:i64 = Add v16 v17
  Ret v18
\}
func @unwrap(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [24, 8]
  v2:ptr = Alloca [16, 8]
  v3:i64 = Const [8]
  v4:i64 = Const [16]
  v5:void = Store v1 v0
  v6:ptr = PtrAdd v1 v3
  v7:void = Store v6 v0
  v8:ptr = PtrAdd v1 v4
  v9:void = Store v8 v0
  v10:i64 = Load v1
  v11:void = Memcpy v2 v6 v4
  v12:ptr = PtrAdd v2 v3
  v13:i64 = Load v12
  v14:i64 = Add v10 v13
  Ret v14
\}
func @tuple(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [8, 8]
  v3:ptr = Alloca [8, 8]
  v4:i64 = Const [8]
  v5:void = Store v2 v0
  v6:void = Store v3 v0
  v7:void = Memcpy v1 v2 v4
  v8:ptr = PtrAdd v1 v4
  v9:void = Memcpy v8 v3 v4
  v10:ptr = GlobalAddr @g16
  v11:i64 = Const [16]
  v12:void = Memcpy v10 v1 v11
  v13:i64 = Const [0]
  Ret v13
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
    ref s.add("TestSlotsPadding");
    ref s.add("TestSlotsCopies");
    ref s.add("TestSpillSlotsShare");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestSlotsShareDisjoint" { TestSlotsShareDisjoint(ref tt); return true; }
    if name == "TestSlotsLoops" { TestSlotsLoops(ref tt); return true; }
    if name == "TestSlotsKeepOwn" { TestSlotsKeepOwn(ref tt); return true; }
    if name == "TestSlotsPadding" { TestSlotsPadding(ref tt); return true; }
    if name == "TestSlotsCopies" { TestSlotsCopies(ref tt); return true; }
    if name == "TestSpillSlotsShare" { TestSpillSlotsShare(ref tt); return true; }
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
// back edge, but a slot only partly written in the loop (and read where
// the loop doesn't write it) is.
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

// TestSlotsPadding: a struct filled field by field in a loop and copied
// whole is dead around the back edge when the bytes its stores leave out
// (padding) are written nowhere in the function, so it shares with a slot
// used earlier in each iteration; when something writes them (here
// before the loop), they hold a value and it stays live.
fn TestSlotsPadding(ref t.T tt) {
    let m = parse.parseModule(SRC);
    let nc = slots.noCapture(m);
    let p = slots.share(m.funcs[funcIdx(m, "padded")], nc, false);
    if groupOf(p, 1) < 0 || groupOf(p, 1) != groupOf(p, 2) { ref tt.errorf("v1's padding is never written: want v1 and v2 in one group, got {groupOf(p, 1)} and {groupOf(p, 2)}"); }
    let q = slots.share(m.funcs[funcIdx(m, "paddedKept")], nc, false);
    if groupOf(q, 1) >= 0 && groupOf(q, 1) == groupOf(q, 2) { ref tt.errorf("v1's bytes 12..16 are written before the loop: want v1 and v2 apart, both got {groupOf(q, 1)}"); }
}

// TestSlotsCopies: a temporary copied into a variable and not read again
// shares the variable's slot at the offset that makes the copy move
// nothing: whole (copies), a result's payload (unwrap), a tuple's fields
// (tuple); a temporary read after the copy keeps its own space.
fn TestSlotsCopies(ref t.T tt) {
    let m = parse.parseModule(SRC);
    let nc = slots.noCapture(m);
    let p = slots.share(m.funcs[funcIdx(m, "copies")], nc, false);
    if groupOf(p, 1) < 0 || groupOf(p, 1) != groupOf(p, 2) || p.offset(1) != p.offset(2) {
        ref tt.errorf("v1 is moved into v2: want one group at one offset, got {groupOf(p, 1)}+{p.offset(1)} and {groupOf(p, 2)}+{p.offset(2)}");
    }
    if groupOf(p, 3) >= 0 && groupOf(p, 3) == groupOf(p, 4) { ref tt.errorf("v3 is read after its copy into v4: want them apart, both got {groupOf(p, 3)}"); }
    let u = slots.share(m.funcs[funcIdx(m, "unwrap")], nc, false);
    if groupOf(u, 1) < 0 || groupOf(u, 1) != groupOf(u, 2) || u.offset(2) != u.offset(1) + 8 {
        ref tt.errorf("v2 is v1's payload from byte 8: want one group with v2 8 bytes into v1, got {groupOf(u, 1)}+{u.offset(1)} and {groupOf(u, 2)}+{u.offset(2)}");
    }
    let q = slots.share(m.funcs[funcIdx(m, "tuple")], nc, false);
    let g = groupOf(q, 1);
    if g < 0 || groupOf(q, 2) != g || groupOf(q, 3) != g || q.offset(2) != q.offset(1) || q.offset(3) != q.offset(1) + 8 {
        ref tt.errorf("v2 and v3 are moved into tuple v1's two fields: want one group, v2 at v1's offset and v3 8 bytes in, got v1 {groupOf(q, 1)}+{q.offset(1)}, v2 {groupOf(q, 2)}+{q.offset(2)}, v3 {groupOf(q, 3)}+{q.offset(3)}");
    }
    if g >= 0 && q.gSize[g] != 16 { ref tt.errorf("the tuple's group: want 16 bytes, got {q.gSize[g]}"); }
}

// TestSpillSlotsShare: spill slots whose registers are never live together
// share one (the largest member's size), slots live together don't.
fn TestSpillSlotsShare(ref t.T tt) {
    var mf = mir.newMfunc("spills", false);
    let s0 = ref mf.newSlot(8, 8);
    let s1 = ref mf.newSlot(8, 8);
    let s2 = ref mf.newSlot(16, 16);
    ref mf.spillSlots.push(s0);
    ref mf.spillSlots.push(s1);
    ref mf.spillSlots.push(s2);
    let h = ref mf.newBlockH(0, "b0");
    ref mf.blocks.push(h);
    let r0 = mir.regOp(0);
    let r1 = mir.regOp(16);
    // s0 is written and read back before s1 is written; s2 is written
    // while s1 holds a value
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s0, 0), r0));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r0, mir.slotOp(s0, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s1, 0), r0));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 16, mir.slotOp(s2, 0), r1));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r0, mir.slotOp(s1, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 16, r1, mir.slotOp(s2, 0)));
    regalloc.shareSpillSlots(ref mf);
    let ins = mf.bl[h].insts;
    let a0 = ins[0].a.slot;
    let a1 = ins[2].a.slot;
    let a2 = ins[3].a.slot;
    if ins[1].b.slot != a0 || ins[4].b.slot != a1 || ins[5].b.slot != a2 { ref tt.errorf("a spill slot's store and load were given different slots"); }
    if a0 != a2 { ref tt.errorf("s0 and s2 are never live together: want one slot, got {a0} and {a2}"); }
    if a1 == a2 { ref tt.errorf("s2 is written while s1 holds a value: want them apart, both got {a1}"); }
    if mf.slotSize[a2] != 16 || mf.slotAlign[a2] != 16 { ref tt.errorf("the shared slot: want 16 bytes aligned to 16, got {mf.slotSize[a2]} aligned to {mf.slotAlign[a2]}"); }
    var used = 0;
    for z in mf.slotSize { used += z; }
    if used != 24 { ref tt.errorf("spill slots: want 24 bytes in all, got {used}"); }
}
