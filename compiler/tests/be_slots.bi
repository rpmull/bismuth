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
    ref s.add("TestSpillSlotsJoinCopies");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestSlotsShareDisjoint" { TestSlotsShareDisjoint(ref tt); return true; }
    if name == "TestSlotsLoops" { TestSlotsLoops(ref tt); return true; }
    if name == "TestSlotsKeepOwn" { TestSlotsKeepOwn(ref tt); return true; }
    if name == "TestSlotsPadding" { TestSlotsPadding(ref tt); return true; }
    if name == "TestSlotsCopies" { TestSlotsCopies(ref tt); return true; }
    if name == "TestSpillSlotsShare" { TestSpillSlotsShare(ref tt); return true; }
    if name == "TestSpillSlotsJoinCopies" { TestSpillSlotsJoinCopies(ref tt); return true; }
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
    let r2 = mir.regOp(1);
    // s0 is written and read back before s1 is written (from another
    // register: no copy); s2 is written while s1 holds a value
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s0, 0), r0));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r0, mir.slotOp(s0, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s1, 0), r2));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 16, mir.slotOp(s2, 0), r1));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r0, mir.slotOp(s1, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 16, r1, mir.slotOp(s2, 0)));
    regalloc.shareSpillSlots(ref mf, regalloc.spillLiveness(mf));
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

// TestSpillSlotsJoinCopies: a slot loaded into a register and stored
// from it into another slot (a copy between spilled registers) shares that
// slot when the two are never live together, the store into itself goes,
// and so does the load once nothing reads it.
fn TestSpillSlotsJoinCopies(ref t.T tt) {
    var mf = mir.newMfunc("spills", false);
    let s0 = ref mf.newSlot(8, 8);
    let s1 = ref mf.newSlot(8, 8);
    let s2 = ref mf.newSlot(8, 8);
    ref mf.spillSlots.push(s0);
    ref mf.spillSlots.push(s1);
    ref mf.spillSlots.push(s2);
    let h = ref mf.newBlockH(0, "b0");
    ref mf.blocks.push(h);
    let r0 = mir.regOp(0);
    let r1 = mir.regOp(1);
    let r2 = mir.regOp(2);
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s0, 0), r0));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s2, 0), r2));
    // the copy s0 -> s1 through r1
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r1, mir.slotOp(s0, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(s1, 0), r1));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r1, mir.slotOp(s2, 0)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, r0, mir.slotOp(s1, 0)));
    regalloc.shareSpillSlots(ref mf, regalloc.spillLiveness(mf));
    let ins = mf.bl[h].insts;
    if ins.len() != 4 {
        ref tt.errorf("the copy's store and load: want both gone (4 instructions), got {ins.len()}");
        return;
    }
    let j = ins[0].a.slot;
    if ins[3].b.slot != j { ref tt.errorf("s0 is copied into s1: want one slot, got {j} and {ins[3].b.slot}"); }
    if ins[1].a.slot == j || ins[2].b.slot != ins[1].a.slot { ref tt.errorf("s2 is live across the copy: want its own slot, got {ins[1].a.slot} and {ins[2].b.slot} beside {j}"); }
}

// spillFunc is a function of one block with n 8-byte spill slots.
fn spillFunc(bool arm64, int n, ref List<int> slotsOut) : mir.MFunc {
    var mf = mir.newMfunc("spills", arm64);
    var i = 0;
    while i < n {
        let s = ref mf.newSlot(8, 8);
        ref mf.spillSlots.push(s);
        ref slotsOut.push(s);
        i += 1;
    }
    let h = ref mf.newBlockH(0, "b0");
    ref mf.blocks.push(h);
    mf
}

fn movString(view mir.Inst ins) : str {
    let op = if ins.op == mir.M_COPY { "copy" } else if ins.op == mir.M_MOV { "mov" } else if ins.op == mir.M_CALL { "call" } else { "op" };
    "{op} {mir.opndString(ins.a)}, {mir.opndString(ins.b)}"
}

fn wantInsts(ref t.T tt, str what, view mir.MFunc mf, view List<mir.Inst> want) {
    let got = mf.bl[mf.blocks[0]].insts;
    var same = got.len() == want.len();
    var i = 0;
    while same && i < got.len() {
        same = movString(got[i]) == movString(want[i]) && got[i].op == want[i].op && got[i].sz == want[i].sz;
        i += 1;
    }
    if same { return; }
    var g = StrBuf.new();
    for x in got { ref g.write("\n    {movString(x)}"); }
    var w = StrBuf.new();
    for x in want { ref w.write("\n    {movString(x)}"); }
    ref tt.errorf("{what}: got{g.str()}\nwant{w.str()}");
}

// TestSpillForward: a load of a spill slot a register still holds is
// dropped (the same register) or becomes a copy (another of its class);
// a write to the register or to the slot, a call, a load of part of the
// slot and a register of the other class all keep the load.
fn TestSpillForward(ref t.T tt) {
    let rax = mir.regOp(0);
    let rcx = mir.regOp(1);
    let rdx = mir.regOp(2);
    let x0 = mir.regOp(16);
    let x1 = mir.regOp(17);
    // a store then loads into the same and another register
    var sl = List<int>();
    var mf = spillFunc(false, 2, ref sl);
    let h = mf.blocks[0];
    let s0 = mir.slotOp(sl[0], 0);
    let s1 = mir.slotOp(sl[1], 0);
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, s0, rax));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, rax, s0));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, rcx, s0));
    // rcx holds s0 now too: after rax changes, rcx is the one to copy
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, rax, mir.immOp(1)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, rdx, s0));
    // a float slot: loads into xmm registers, never copied from a gpr
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, x0, s1));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, x1, s1));
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, x0, s0));
    regalloc.forwardSpills(ref mf);
    var want = List<mir.Inst>();
    ref want.push(mir.mk(mir.M_MOV, 8, s0, rax));
    ref want.push(mir.mk(mir.M_COPY, 8, rcx, rax));
    ref want.push(mir.mk(mir.M_MOV, 8, rax, mir.immOp(1)));
    ref want.push(mir.mk(mir.M_COPY, 8, rdx, rcx));
    ref want.push(mir.mk(mir.M_MOV, 8, x0, s1));
    ref want.push(mir.mk(mir.M_COPY, 8, x1, x0));
    ref want.push(mir.mk(mir.M_MOV, 8, x0, s0));
    wantInsts(ref tt, "forwarded loads", mf, want);

    // what ends a fact: a store to the slot from another register, a
    // write to part of the slot, a call
    sl = List<int>();
    mf = spillFunc(false, 1, ref sl);
    let g = mf.blocks[0];
    let u0 = mir.slotOp(sl[0], 0);
    var call = mir.mk(mir.M_CALL, 8, mir.noOp(), mir.noOp());
    ref call.defs.push(1);
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, u0, rax));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, u0, rcx));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, rdx, u0));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 4, u0, rax));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, rcx, u0));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 4, rdx, u0));
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, rdx, u0));
    ref mf.bl[g].insts.push(call);
    ref mf.bl[g].insts.push(mir.mk(mir.M_MOV, 8, rdx, u0));
    regalloc.forwardSpills(ref mf);
    want = List<mir.Inst>();
    ref want.push(mir.mk(mir.M_MOV, 8, u0, rax));
    ref want.push(mir.mk(mir.M_MOV, 8, u0, rcx));
    ref want.push(mir.mk(mir.M_COPY, 8, rdx, rcx));
    ref want.push(mir.mk(mir.M_MOV, 4, u0, rax));
    ref want.push(mir.mk(mir.M_MOV, 8, rcx, u0));
    // a 4-byte load writes rdx, which then holds no slot
    ref want.push(mir.mk(mir.M_MOV, 4, rdx, u0));
    ref want.push(mir.mk(mir.M_COPY, 8, rdx, rcx));
    ref want.push(call);
    ref want.push(mir.mk(mir.M_MOV, 8, rdx, u0));
    wantInsts(ref tt, "ended facts", mf, want);

    // a block starts with what every predecessor ends with: b3 follows
    // b1, which writes rax, and b2, which does not; rcx holds s0 on both
    // ways
    sl = List<int>();
    mf = spillFunc(false, 1, ref sl);
    let d0 = mf.blocks[0];
    let d1 = ref mf.newBlockH(1, "b1");
    let d2 = ref mf.newBlockH(2, "b2");
    let d3 = ref mf.newBlockH(3, "b3");
    for x in [d1, d2, d3] { ref mf.blocks.push(x); }
    ref mf.bl[d0].term.succs.push(d1);
    ref mf.bl[d0].term.succs.push(d2);
    ref mf.bl[d1].term.succs.push(d3);
    ref mf.bl[d2].term.succs.push(d3);
    let e0 = mir.slotOp(sl[0], 0);
    ref mf.bl[d0].insts.push(mir.mk(mir.M_MOV, 8, e0, rax));
    ref mf.bl[d0].insts.push(mir.mk(mir.M_MOV, 8, rcx, e0));
    ref mf.bl[d1].insts.push(mir.mk(mir.M_MOV, 8, rax, mir.immOp(1)));
    ref mf.bl[d2].insts.push(mir.mk(mir.M_MOV, 8, rax, e0));
    ref mf.bl[d3].insts.push(mir.mk(mir.M_MOV, 8, rcx, e0));
    ref mf.bl[d3].insts.push(mir.mk(mir.M_MOV, 8, rax, e0));
    regalloc.forwardSpills(ref mf);
    if mf.bl[d2].insts.len() != 0 { ref tt.errorf("b2's load of a slot rax holds since b0 stayed"); }
    if mf.bl[d3].insts.len() != 1 || movString(mf.bl[d3].insts[0]) != movString(mir.mk(mir.M_COPY, 8, rax, rcx)) {
        ref tt.errorf("b3: want only a copy of rcx into rax (b1 wrote rax), got {mf.bl[d3].insts.len()} instructions");
    }

    // a loop: what holds on the way in must hold around the back edge too
    sl = List<int>();
    mf = spillFunc(false, 1, ref sl);
    let l0 = mf.blocks[0];
    let l1 = ref mf.newBlockH(1, "b1");
    ref mf.blocks.push(l1);
    ref mf.bl[l0].term.succs.push(l1);
    ref mf.bl[l1].term.succs.push(l1);
    let f0 = mir.slotOp(sl[0], 0);
    ref mf.bl[l0].insts.push(mir.mk(mir.M_MOV, 8, f0, rax));
    ref mf.bl[l1].insts.push(mir.mk(mir.M_MOV, 8, rcx, f0));
    ref mf.bl[l1].insts.push(mir.mk(mir.M_MOV, 8, rax, mir.immOp(1)));
    regalloc.forwardSpills(ref mf);
    if mf.bl[l1].insts.len() != 2 || mf.bl[l1].insts[0].op != mir.M_MOV { ref tt.errorf("a loop's load of a slot whose register the loop writes was forwarded"); }

    // a function of more blocks than are followed from one to the next:
    // each block on its own
    sl = List<int>();
    mf = spillFunc(false, 1, ref sl);
    let g0 = mf.blocks[0];
    var last = g0;
    for n in 1..=regalloc.FORWARD_MAX_BLOCKS {
        let nx = ref mf.newBlockH(n, "b");
        ref mf.blocks.push(nx);
        ref mf.bl[last].term.succs.push(nx);
        last = nx;
    }
    let h0 = mir.slotOp(sl[0], 0);
    ref mf.bl[g0].insts.push(mir.mk(mir.M_MOV, 8, h0, rax));
    ref mf.bl[g0].insts.push(mir.mk(mir.M_MOV, 8, rax, h0));
    ref mf.bl[last].insts.push(mir.mk(mir.M_MOV, 8, rax, h0));
    regalloc.forwardSpills(ref mf);
    if mf.bl[g0].insts.len() != 1 || mf.bl[last].insts.len() != 1 {
        ref tt.errorf("a function too large to follow: want the first block's load dropped and the last's kept, got {mf.bl[g0].insts.len()} and {mf.bl[last].insts.len()} instructions");
    }

    // arm64: a vector's copy is 16 bytes wide, and the emitter's scratch
    // registers hold nothing
    sl = List<int>();
    mf = spillFunc(true, 1, ref sl);
    let w = ref mf.newSlot(16, 16);
    ref mf.spillSlots.push(w);
    let a0 = mf.blocks[0];
    let v0 = mir.regOp(32);
    let v1 = mir.regOp(33);
    let ip0 = mir.regOp(16);
    ref mf.bl[a0].insts.push(mir.mk(mir.M_MOV, 16, mir.slotOp(w, 0), v0));
    ref mf.bl[a0].insts.push(mir.mk(mir.M_MOV, 16, v1, mir.slotOp(w, 0)));
    ref mf.bl[a0].insts.push(mir.mk(mir.M_MOV, 8, mir.slotOp(sl[0], 0), ip0));
    ref mf.bl[a0].insts.push(mir.mk(mir.M_MOV, 8, ip0, mir.slotOp(sl[0], 0)));
    regalloc.forwardSpills(ref mf);
    want = List<mir.Inst>();
    ref want.push(mir.mk(mir.M_MOV, 16, mir.slotOp(w, 0), v0));
    ref want.push(mir.mk(mir.M_COPY, 16, v1, v0));
    ref want.push(mir.mk(mir.M_MOV, 8, mir.slotOp(sl[0], 0), ip0));
    ref want.push(mir.mk(mir.M_MOV, 8, ip0, mir.slotOp(sl[0], 0)));
    wantInsts(ref tt, "arm64", mf, want);
}

// slotLoads, slotStores and slotFolds count, in block h, the whole-slot
// loads of spill slot `slot` into a register, the stores of a register
// into it, and the other instructions that read it as their operand b.
fn slotLoads(view mir.MFunc mf, int h, int slot) : int {
    var n = 0;
    for ins in mf.bl[h].insts {
        if ins.op == mir.M_MOV && ins.a.kind == mir.O_REG && ins.b.kind == mir.O_MEM && ins.b.frame == mir.F_SLOT && ins.b.slot == slot { n += 1; }
    }
    n
}

fn slotStores(view mir.MFunc mf, int h, int slot) : int {
    var n = 0;
    for ins in mf.bl[h].insts {
        if ins.op == mir.M_MOV && ins.b.kind == mir.O_REG && ins.a.kind == mir.O_MEM && ins.a.frame == mir.F_SLOT && ins.a.slot == slot { n += 1; }
    }
    n
}

fn slotFolds(view mir.MFunc mf, int h, int slot) : int {
    var n = 0;
    for ins in mf.bl[h].insts {
        if ins.op != mir.M_MOV && ins.b.kind == mir.O_MEM && ins.b.frame == mir.F_SLOT && ins.b.slot == slot { n += 1; }
    }
    n
}

fn wantSlotUse(ref t.T tt, str what, view mir.MFunc mf, int h, int slot, int loads, int stores, int folds) {
    let l = slotLoads(mf, h, slot);
    let s = slotStores(mf, h, slot);
    let f = slotFolds(mf, h, slot);
    if l == loads && s == stores && f == folds { return; }
    var g = StrBuf.new();
    for x in mf.bl[h].insts { ref g.write("\n    {mir.instString(x)}"); }
    ref tt.errorf("{what}: want {loads} loads, {stores} stores, {folds} folded reads of the slot, got {l}, {s}, {f}:{g.str()}");
}

// rangeBlock fills block h of a function whose register v will be spilled:
// v is set, changed, read, and after a call read and changed again.
fn rangeBlock(ref mir.MFunc mf, int h, int v) {
    let rax = mir.regOp(0);
    let rcx = mir.regOp(1);
    ref mf.bl[h].insts.push(mir.mk(mir.M_MOV, 8, mir.regOp(v), mir.immOp(1)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_ALU, 8, mir.regOp(v), rax));
    ref mf.bl[h].insts.push(mir.mk(mir.M_ALU, 8, rcx, mir.regOp(v)));
    ref mf.bl[h].insts.push(mir.mk0(mir.M_CALL, 8));
    ref mf.bl[h].insts.push(mir.mk(mir.M_ALU, 8, rcx, mir.regOp(v)));
    ref mf.bl[h].insts.push(mir.mk(mir.M_ALU, 8, mir.regOp(v), rax));
}

// TestSpillRanges: with ranges, a spilled register is loaded once for the
// uses of a stretch without a call or a join (its definition's temporary
// serves them, in the block and in the blocks that follow it alone); a
// call ends the stretch and a join starts a new one. The temporary of a
// stretch may be spilled in turn, back into the register's slot, with no
// move of its own; without ranges every use has its own load or reads the
// slot.
fn TestSpillRanges(ref t.T tt) {
    let rax = mir.regOp(0);
    let rcx = mir.regOp(1);
    // one block, without ranges: each change of v loads and stores it,
    // each read is the slot
    var mf = mir.newMfunc("ranges", false);
    var h = ref mf.newBlockH(0, "b0");
    ref mf.blocks.push(h);
    var v = ref mf.newVreg(mir.CLS_GPR);
    rangeBlock(ref mf, h, v);
    var sr = regalloc.newSpillRanges();
    regalloc.rewriteSpills(ref mf, [v], ref sr, false);
    var slot = mf.spillSlots[0];
    wantSlotUse(ref tt, "without ranges", mf, h, slot, 2, 3, 2);

    // with ranges: the temporary that set v serves the change and the read
    // before the call; after it, one load for the read and the change
    mf = mir.newMfunc("ranges", false);
    h = ref mf.newBlockH(0, "b0");
    ref mf.blocks.push(h);
    v = ref mf.newVreg(mir.CLS_GPR);
    rangeBlock(ref mf, h, v);
    sr = regalloc.newSpillRanges();
    regalloc.rewriteSpills(ref mf, [v], ref sr, true);
    slot = mf.spillSlots[0];
    wantSlotUse(ref tt, "with ranges", mf, h, slot, 1, 3, 0);
    let first = mf.bl[h].insts[0].a.reg;
    if first == v || mf.noSpill[first] { ref tt.errorf("the temporary of a stretch with more than one use may be spilled: got noSpill {mf.noSpill[first]} for {mir.vregString(first)}"); }
    if sr.home.get(first) != slot || sr.lvl.get(first) != 2 {
        ref tt.errorf("that temporary's home: want slot {slot}, level 2 (one block), got {sr.home.get(first)}, level {sr.lvl.get(first)}");
    }
    // spilled in turn: its store into the slot goes, its uses load the slot
    // one by one (or read it), and no new slot is made
    let nslots = mf.slotSize.len();
    regalloc.rewriteSpills(ref mf, [first], ref sr, true);
    if mf.slotSize.len() != nslots { ref tt.errorf("a spilled temporary lives in its register's slot: {mf.slotSize.len() - nslots} new slots"); }
    wantSlotUse(ref tt, "the stretch's temporary spilled", mf, h, slot, 2, 3, 1);
    for ins in mf.bl[h].insts {
        let refs = mir.regRefs(ins);
        var k = 0;
        while k < refs.len() {
            if mir.getReg(ins, refs[k]) == first { ref tt.errorf("the spilled temporary is still named: {mir.instString(ins)}"); }
            k += 2;
        }
    }

    // blocks: b0 sets v and branches to b1 and b2, which read it and meet
    // in b3, which reads it. b1 and b2 follow b0 alone and use its
    // temporary; b3 is a join and reads the slot.
    mf = mir.newMfunc("ranges", false);
    let b0 = ref mf.newBlockH(0, "b0");
    let b1 = ref mf.newBlockH(1, "b1");
    let b2 = ref mf.newBlockH(2, "b2");
    let b3 = ref mf.newBlockH(3, "b3");
    for b in [b0, b1, b2, b3] { ref mf.blocks.push(b); }
    v = ref mf.newVreg(mir.CLS_GPR);
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, mir.regOp(v), mir.immOp(1)));
    var br = mir.newTerm(mir.T_BR);
    ref br.succs.push(b1);
    ref br.succs.push(b2);
    mf.bl[b0].term = br;
    ref mf.bl[b1].insts.push(mir.mk(mir.M_ALU, 8, rcx, mir.regOp(v)));
    ref mf.bl[b1].insts.push(mir.mk(mir.M_ALU, 8, rax, mir.regOp(v)));
    mf.bl[b1].term = mir.jmpTerm(b3);
    // b2 calls first: the temporary does not reach its read
    ref mf.bl[b2].insts.push(mir.mk0(mir.M_CALL, 8));
    ref mf.bl[b2].insts.push(mir.mk(mir.M_ALU, 8, rcx, mir.regOp(v)));
    mf.bl[b2].term = mir.jmpTerm(b3);
    ref mf.bl[b3].insts.push(mir.mk(mir.M_ALU, 8, rcx, mir.regOp(v)));
    mf.bl[b3].term = mir.newTerm(mir.T_RET);
    sr = regalloc.newSpillRanges();
    regalloc.rewriteSpills(ref mf, [v], ref sr, true);
    slot = mf.spillSlots[0];
    let t0 = mf.bl[b0].insts[0].a.reg;
    wantSlotUse(ref tt, "the block that sets v", mf, b0, slot, 0, 1, 0);
    wantSlotUse(ref tt, "a block after it alone", mf, b1, slot, 0, 0, 0);
    if mf.bl[b1].insts.len() != 2 || mf.bl[b1].insts[0].b.reg != t0 || mf.bl[b1].insts[1].b.reg != t0 {
        ref tt.errorf("a block after the setting block alone reads the temporary that set v ({mir.vregString(t0)})");
    }
    wantSlotUse(ref tt, "a block after it alone, past a call", mf, b2, slot, 0, 0, 1);
    wantSlotUse(ref tt, "a join", mf, b3, slot, 0, 0, 1);
    if sr.lvl.get(t0) != 1 { ref tt.errorf("a temporary read in a later block: want level 1, got {sr.lvl.get(t0)}"); }
    // spilled in turn: b1's two reads share one load, a temporary that
    // stays in b1
    regalloc.rewriteSpills(ref mf, [t0], ref sr, true);
    wantSlotUse(ref tt, "the crossing temporary spilled, where it was set", mf, b0, slot, 0, 1, 0);
    wantSlotUse(ref tt, "the crossing temporary spilled, where it was read twice", mf, b1, slot, 1, 0, 0);
}

// TestSpillDeadStores: a store of a register into a spill slot nothing
// reads before the slot's next store (or at all) goes; one a later block
// reads, or part of a slot, stays.
fn TestSpillDeadStores(ref t.T tt) {
    let rax = mir.regOp(0);
    let rcx = mir.regOp(1);
    var sl = List<int>();
    var mf = spillFunc(false, 3, ref sl);
    let b0 = mf.blocks[0];
    let b1 = ref mf.newBlockH(1, "b1");
    ref mf.blocks.push(b1);
    ref mf.bl[b0].term.succs.push(b1);
    let s0 = mir.slotOp(sl[0], 0);
    let s1 = mir.slotOp(sl[1], 0);
    let s2 = mir.slotOp(sl[2], 0);
    // s0: stored twice, read after the second; s1: read in b1; s2: never
    // read, and a store of its low half is not a spill store
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, s0, rax));
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, s0, rcx));
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, s1, rax));
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 4, s2, rax));
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, s2, rax));
    ref mf.bl[b0].insts.push(mir.mk(mir.M_MOV, 8, rax, s0));
    ref mf.bl[b1].insts.push(mir.mk(mir.M_MOV, 8, rcx, s1));
    let lv = regalloc.spillLiveness(mf);
    regalloc.dropDeadSpillStores(ref mf, lv);
    var want = List<mir.Inst>();
    ref want.push(mir.mk(mir.M_MOV, 8, s0, rcx));
    ref want.push(mir.mk(mir.M_MOV, 8, s1, rax));
    ref want.push(mir.mk(mir.M_MOV, 4, s2, rax));
    ref want.push(mir.mk(mir.M_MOV, 8, rax, s0));
    wantInsts(ref tt, "dead stores", mf, want);
    if mf.bl[b1].insts.len() != 1 { ref tt.errorf("b1's load was dropped"); }
}
