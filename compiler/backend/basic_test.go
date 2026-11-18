package backend

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

func TestReturnCode(t *testing.T) {
	m := newMod()
	_, b := m.cmain()
	ret(b, ci(b, ir.I32, 42))
	expect(t, m.Module, "", 42)
}

func TestHello(t *testing.T) {
	m := newMod()
	_, b := m.cmain()
	m.callPrintf(b, "hello %d %s\n", ci(b, ir.I32, 7), gaddr(b, m.str("world")))
	ret(b, ci(b, ir.I32, 0))
	expect(t, m.Module, "hello 7 world\n", 0)
}

// fib(n) = n < 2 ? n : fib(n-1) + fib(n-2)
func addFib(m *mod) {
	f := m.NewFunc("fib", []ir.Type{ir.I64}, ir.I64)
	b0 := f.Entry()
	n := f.ParamValues[0]
	rec := f.NewBlock(ir.BlockRet)
	base := f.NewBlock(ir.BlockRet)
	br(b0, icmp(b0, ir.PredSLT, n, ci(b0, ir.I64, 2)), base, rec)
	ret(base, n)
	sig := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
	a := call(rec, "fib", sig, op(rec, ir.OpSub, ir.I64, n, ci(rec, ir.I64, 1)))
	c := call(rec, "fib", sig, op(rec, ir.OpSub, ir.I64, n, ci(rec, ir.I64, 2)))
	ret(rec, op(rec, ir.OpAdd, ir.I64, a, c))
}

func TestFib(t *testing.T) {
	m := newMod()
	addFib(m)
	_, b := m.cmain()
	r := call(b, "fib", &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}, ci(b, ir.I64, 30))
	m.callPrintf(b, "%ld\n", r)
	ret(b, ci(b, ir.I32, 0))
	expect(t, m.Module, "832040\n", 0)
}

// Loop with phis: iterative fibonacci with a swap and a sum.
func TestLoopPhis(t *testing.T) {
	m := newMod()
	f, b0 := m.cmain()
	h := f.NewBlock(ir.BlockIf)
	body := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockRet)
	jump(b0, h)
	zero, one := ci(b0, ir.I64, 0), ci(b0, ir.I64, 1)
	i := phi(h, ir.I64, zero)
	a := phi(h, ir.I64, zero)
	bb := phi(h, ir.I64, one)
	sum := phi(h, ir.I64, zero)
	br(h, icmp(h, ir.PredSLT, i, ci(h, ir.I64, 50)), body, exit)
	nb := op(body, ir.OpAdd, ir.I64, a, bb)
	ns := op(body, ir.OpAdd, ir.I64, sum, a)
	ni := op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 1))
	jump(body, h)
	i.AddArg(ni)
	a.AddArg(bb) // swap: a <- b, b <- a+b
	bb.AddArg(nb)
	sum.AddArg(ns)
	m.callPrintf(exit, "%ld %ld %ld\n", a, bb, sum)
	ret(exit, ci(exit, ir.I32, 0))
	// fib(50)=12586269025, fib(51)=20365011074, sum fib(0..49)=fib(51)-1
	expect(t, m.Module, "12586269025 20365011074 20365011073\n", 0)
}
