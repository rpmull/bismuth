package backend

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Pure swap cycles of phis (int and float), three-way rotation.
func TestPhiSwapCycles(t *testing.T) {
	m := newMod()
	f, b0 := m.cmain()
	h := f.NewBlock(ir.BlockIf)
	body := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockRet)
	jump(b0, h)
	i := phi(h, ir.I64, ci(b0, ir.I64, 0))
	x := phi(h, ir.I64, ci(b0, ir.I64, 1))
	y := phi(h, ir.I64, ci(b0, ir.I64, 2))
	a := phi(h, ir.I64, ci(b0, ir.I64, 10))
	bb := phi(h, ir.I64, ci(b0, ir.I64, 20))
	c := phi(h, ir.I64, ci(b0, ir.I64, 30))
	fx := phi(h, ir.F64, cf(b0, ir.F64, 0.5))
	fy := phi(h, ir.F64, cf(b0, ir.F64, 1.5))
	br(h, icmp(h, ir.PredSLT, i, ci(h, ir.I64, 7)), body, exit)
	i.AddArg(op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 1)))
	x.AddArg(y)
	y.AddArg(x)
	a.AddArg(bb)
	bb.AddArg(c)
	c.AddArg(a)
	fx.AddArg(fy)
	fy.AddArg(fx)
	jump(body, h)
	m.callPrintf(exit, "%ld %ld %ld %ld %ld %.1f %.1f\n", x, y, a, bb, c, fx, fy)
	ret(exit, ci(exit, ir.I32, 0))
	// 7 iterations: x,y swapped 7 times -> 2,1; rotation by 7 = by 1 -> 20,30,10
	expect(t, m.Module, "2 1 20 30 10 1.5 0.5\n", 0)
}

// Switch and If edges going directly to blocks with phis (critical edges,
// duplicate edges with different phi arguments).
func TestCriticalEdges(t *testing.T) {
	m := newMod()
	f := m.NewFunc("classify", []ir.Type{ir.I64}, ir.I64)
	b := f.Entry()
	x := f.ParamValues[0]
	join := f.NewBlock(ir.BlockRet)
	other := f.NewBlock(ir.BlockIf)
	b.Kind = ir.BlockSwitch
	b.SetControl(x)
	b.SwitchVals = []int64{1, 2, 3, 4, 5}
	// cases 1,2 -> join directly, 3 -> join, 4,5 -> other, default -> other
	b.AddEdge(join)
	b.AddEdge(join)
	b.AddEdge(join)
	b.AddEdge(other)
	b.AddEdge(other)
	b.AddEdge(other)
	// other: if x > 4 -> join else join (duplicate edges with different args)
	other.SetControl(icmp(other, ir.PredSGT, x, ci(other, ir.I64, 4)))
	other.AddEdge(join)
	other.AddEdge(join)
	k100 := ci(b, ir.I64, 100)
	r := phi(join, ir.I64, k100, ci(b, ir.I64, 200), op(b, ir.OpMul, ir.I64, x, ci(b, ir.I64, 7)),
		op(other, ir.OpAdd, ir.I64, x, ci(other, ir.I64, 1000)), op(other, ir.OpSub, ir.I64, ci(other, ir.I64, 0), x))
	ret(join, r)
	sig := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
	_, mb := m.cmain()
	for _, v := range []int64{0, 1, 2, 3, 4, 5, 6} {
		m.callPrintf(mb, "%ld\n", call(mb, "classify", sig, ci(mb, ir.I64, v)))
	}
	ret(mb, ci(mb, ir.I32, 0))
	expect(t, m.Module, "0\n100\n200\n21\n-4\n1005\n1006\n", 0)
}

// Loads must not be folded across stores to the same memory.
func TestLoadStoreOrdering(t *testing.T) {
	m := newMod()
	f, b := m.cmain()
	p := alloca(f.Entry(), 8, 8)
	op(b, ir.OpStore, ir.Void, p, ci(b, ir.I64, 5))
	x := op(b, ir.OpLoad, ir.I64, p)
	op(b, ir.OpStore, ir.Void, p, ci(b, ir.I64, 9))
	y := op(b, ir.OpAdd, ir.I64, ci(b, ir.I64, 1), x) // must see 5
	z := op(b, ir.OpLoad, ir.I64, p)
	c := icmp(b, ir.PredEQ, z, ci(b, ir.I64, 9))
	op(b, ir.OpStore, ir.Void, p, ci(b, ir.I64, 0)) // between compare and its use
	sel := op(b, ir.OpSelect, ir.I64, c, ci(b, ir.I64, 77), ci(b, ir.I64, 88))
	m.callPrintf(b, "%ld %ld\n", y, sel)
	ret(b, ci(b, ir.I32, 0))
	expect(t, m.Module, "6 77\n", 0)
}

// A value computed inside a loop and used after it; an address computed in
// the loop header used in the exit block; a compare used in another block.
func TestCrossBlockValues(t *testing.T) {
	m := newMod()
	m.Globals = append(m.Globals, &ir.Global{Name: "arr", Size: 80, Align: 8})
	f, b0 := m.cmain()
	h := f.NewBlock(ir.BlockIf)
	body := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockIf)
	yes := f.NewBlock(ir.BlockRet)
	no := f.NewBlock(ir.BlockRet)
	jump(b0, h)
	i := phi(h, ir.I64, ci(b0, ir.I64, 0))
	pa := op(h, ir.OpPtrAdd, ir.Ptr, gaddr(h, "arr"), op(h, ir.OpShl, ir.I64, i, ci(h, ir.I64, 3)))
	lt := icmp(h, ir.PredSLT, i, ci(h, ir.I64, 9))
	br(h, lt, body, exit)
	op(body, ir.OpStore, ir.Void, pa, op(body, ir.OpMul, ir.I64, i, i))
	i.AddArg(op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 1)))
	jump(body, h)
	// exit: i == 9, pa points to arr[9]
	op(exit, ir.OpStore, ir.Void, pa, ci(exit, ir.I64, 1234))
	v8 := op(exit, ir.OpLoad, ir.I64, op(exit, ir.OpPtrAdd, ir.Ptr, gaddr(exit, "arr"), ci(exit, ir.I64, 64)))
	v9 := op(exit, ir.OpLoad, ir.I64, op(exit, ir.OpPtrAdd, ir.Ptr, gaddr(exit, "arr"), ci(exit, ir.I64, 72)))
	m.callPrintf(exit, "%ld %ld %ld\n", i, v8, v9)
	br(exit, op(exit, ir.OpNot, ir.I1, lt), yes, no)
	ret(yes, ci(yes, ir.I32, 3))
	ret(no, ci(no, ir.I32, 4))
	expect(t, m.Module, "9 64 1234\n", 3)
}

// Unreachable blocks, noreturn calls, undef values, OpCopy.
func TestMiscOps(t *testing.T) {
	m := newMod()
	exitSig := &ir.Sig{Params: []ir.Type{ir.I32}, Ret: ir.Void, CABI: true}
	ex := m.Import("exit", exitSig, "")
	ex.NoReturn = true
	f, b := m.cmain()
	dead := f.NewBlock(ir.BlockRet)
	ret(dead, ci(dead, ir.I32, 99)) // unreachable: no preds
	u := op(b, ir.OpUndef, ir.I64)
	c := op(b, ir.OpCopy, ir.I64, op(b, ir.OpAdd, ir.I64, ci(b, ir.I64, 40), ci(b, ir.I64, 2)))
	_ = u
	m.callPrintf(b, "%ld\n", c)
	m.Import("fflush", &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true}, "")
	call(b, "fflush", m.Func("fflush").Sig, ci(b, ir.Ptr, 0))
	call(b, "exit", exitSig, op(b, ir.OpTrunc, ir.I32, c))
	b.Kind = ir.BlockUnreachable
	expect(t, m.Module, "42\n", 42)
}
