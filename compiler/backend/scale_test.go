package backend

import (
	"testing"
	"time"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Compile-time scaling: a large function with many blocks, values live
// across calls and long live ranges.
func TestLargeFunctionCompileTime(t *testing.T) {
	if testing.Short() {
		t.Skip("slow")
	}
	m := newMod()
	id := m.NewFunc("id", []ir.Type{ir.I64}, ir.I64)
	ret(id.Entry(), id.ParamValues[0])
	sig := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
	f, b := m.cmain()
	acc := ci(b, ir.I64, 0)
	var keep []*ir.Value
	const N = 3000
	for i := 0; i < N; i++ {
		x := call(b, "id", sig, ci(b, ir.I64, int64(i)))
		if i%10 == 0 {
			keep = append(keep, x)
		}
		nb := f.NewBlock(ir.BlockPlain)
		th := f.NewBlock(ir.BlockPlain)
		br(b, icmp(b, ir.PredSGT, x, ci(b, ir.I64, int64(i/2))), th, nb)
		y := op(th, ir.OpMul, ir.I64, x, ci(th, ir.I64, 3))
		jump(th, nb)
		p := phi(nb, ir.I64, y, x)
		acc = op(nb, ir.OpAdd, ir.I64, acc, p)
		b = nb
	}
	for _, k := range keep {
		acc = op(b, ir.OpXor, ir.I64, acc, k)
	}
	m.callPrintf(b, "%ld\n", acc)
	ret(b, ci(b, ir.I32, 0))
	start := time.Now()
	if _, err := Compile(m.Module, Options{}); err != nil {
		t.Fatal(err)
	}
	t.Logf("%d blocks, %d values: compiled in %v", len(f.Blocks), f.NumValues(), time.Since(start))
}
