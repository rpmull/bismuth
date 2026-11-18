package opt

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestMeasure logs static and dynamic instruction counts of sample
// functions before and after optimization (informational).
func TestMeasure(t *testing.T) {
	xs := make([]int64, 1000)
	for i := range xs {
		xs[i] = int64(i * 7)
	}
	sumSteps := func(m *ir.Module) int64 {
		it := ir.NewInterpreter(m)
		l := makeList(it, xs)
		if _, _, err := it.Call("sum", l); err != nil {
			t.Fatal(err)
		}
		return it.Steps
	}
	for level := 0; level <= 3; level++ {
		m := ir.MustParse(listSumSrc)
		if level > 0 {
			m = optimized(t, listSumSrc, level)
		}
		t.Logf("list sum (1000 elems) O%d: static %d instrs, dynamic %d steps", level, CountInstrs(m.Func("sum")), sumSteps(m))
	}
	vec := func(m *ir.Module) int64 {
		it := ir.NewInterpreter(m)
		p, q := it.Alloc(24), it.Alloc(24)
		it.Call("f", p, q)
		return it.Steps
	}
	for level := 0; level <= 3; level++ {
		m := ir.MustParse(vec3Src)
		if level > 0 {
			m = optimized(t, vec3Src, level)
		}
		t.Logf("vec3 f O%d: static %d instrs, dynamic %d steps, %d memory ops", level, CountInstrs(m.Func("f")), vec(m),
			countOps(m.Func("f"), ir.OpLoad, ir.OpStore, ir.OpMemcpy, ir.OpAlloca))
	}
	ho := func(m *ir.Module) int64 {
		it := ir.NewInterpreter(m)
		arr := it.Alloc(8 * 1000)
		it.Call("evens", arr, 1000)
		return it.Steps
	}
	for level := 0; level <= 3; level++ {
		m := ir.MustParse(higherOrderSrc)
		if level > 0 {
			m = optimized(t, higherOrderSrc, level)
		}
		t.Logf("count_if(closure) 1000 elems O%d: static %d instrs, dynamic %d steps", level, CountInstrs(m.Func("evens")), ho(m))
	}
}
