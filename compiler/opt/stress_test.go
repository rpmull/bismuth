package opt

import (
	"math/rand"
	"testing"
	"time"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestCompileTimeStress optimizes very large generated functions and fails
// if any level takes unreasonably long (guards against quadratic passes).
func TestCompileTimeStress(t *testing.T) {
	if testing.Short() {
		t.Skip("slow")
	}
	for _, size := range []int{500, 2000} {
		r := rand.New(rand.NewSource(int64(size)))
		m := &ir.Module{Entry: "main"}
		g := &gen{r: r, m: m}
		m.Globals = append(m.Globals, &ir.Global{Name: "garr", Size: 64, Align: 8, Data: make([]byte, 64)})
		m.Globals = append(m.Globals, &ir.Global{Name: "gro", Size: 32, Align: 8, Data: make([]byte, 32), ReadOnly: true})
		m.Globals = append(m.Globals, &ir.Global{Name: "fmt", Size: 6, Align: 1, Data: []byte("%lld\n\x00"), ReadOnly: true})
		m.Import("printf", &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, Variadic: true}, "")
		pan := m.Import("bi_panic_index", &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.Void}, "")
		pan.NoReturn = true
		full := genModule(int64(size))
		for _, f := range full.Funcs {
			if f.Name == "List_i64__slot" {
				m.Funcs = append(m.Funcs, f)
				g.accessor = f
			}
		}
		g.function("main", []ir.Type{ir.I64, ir.I32}, ir.I64, size)
		n := 0
		for _, b := range m.Func("main").Blocks {
			n += len(b.Values)
		}
		for level := 1; level <= 3; level++ {
			m2 := m.Clone()
			start := time.Now()
			if err := Optimize(m2, level); err != nil {
				t.Fatal(err)
			}
			d := time.Since(start)
			t.Logf("%d values, %d blocks: O%d in %v -> %d instrs", n, len(m.Func("main").Blocks), level, d, CountInstrs(m2.Func("main")))
			if d > 60*time.Second {
				t.Errorf("O%d too slow: %v", level, d)
			}
		}
	}
}

// Many sequential loops in one function (each must still be optimized).
func TestManyLoops(t *testing.T) {
	n := 300
	if testing.Short() {
		n = 40
	}
	m := &ir.Module{}
	f := m.NewFunc("f", []ir.Type{ir.Ptr, ir.I64}, ir.I64)
	f.Linkage = ir.LinkExport
	b := f.Entry()
	p, cnt := f.ParamValues[0], f.ParamValues[1]
	acc := b.NewValue(ir.OpConst, ir.I64)
	for k := 0; k < n; k++ {
		h, body, exit := f.NewBlock(ir.BlockIf), f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockPlain)
		b.Kind = ir.BlockPlain
		b.AddEdge(h)
		i := h.NewValue(ir.OpPhi, ir.I64)
		a := h.NewValue(ir.OpPhi, ir.I64)
		c := h.NewValue(ir.OpICmp, ir.I1, i, cnt)
		c.AuxInt = int64(ir.PredSLT)
		h.SetControl(c)
		h.AddEdge(body)
		h.AddEdge(exit)
		ld := body.NewValue(ir.OpLoad, ir.I64, p)
		one := body.NewValue(ir.OpConst, ir.I64)
		one.AuxInt = int64(k + 1)
		a2 := body.NewValue(ir.OpAdd, ir.I64, a, body.NewValue(ir.OpMul, ir.I64, ld, one))
		i2 := body.NewValue(ir.OpAdd, ir.I64, i, one)
		body.AddEdge(h)
		zero := b.NewValue(ir.OpConst, ir.I64)
		i.AddArg(zero)
		i.AddArg(i2)
		a.AddArg(acc)
		a.AddArg(a2)
		acc = a
		b = exit
	}
	b.Kind = ir.BlockRet
	b.SetControl(acc)
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	it := ir.NewInterpreter(m)
	ptr := it.Alloc(8)
	it.WriteInt(ptr, 8, 3)
	want, _, _ := it.Call("f", ptr, 5)
	start := time.Now()
	if err := OptimizeWith(&Ctx{M: m, Verify: false}, 2); err != nil {
		t.Fatal(err)
	}
	t.Logf("%d loops: O2 in %v", n, time.Since(start))
	it2 := ir.NewInterpreter(m)
	ptr2 := it2.Alloc(8)
	it2.WriteInt(ptr2, 8, 3)
	got, _, err := it2.Call("f", ptr2, 5)
	if err != nil || got != want {
		t.Fatalf("got %d want %d (%v)", got, want, err)
	}
	// every loop rotated, with its load hoisted
	g := m.Func("f")
	lf := g.Loops(g.Dominators())
	for _, l := range lf.Loops {
		for _, bb := range l.Blocks {
			for _, v := range bb.Values {
				if v.Op == ir.OpLoad {
					t.Fatalf("load left in loop b%d", l.Header.ID)
				}
			}
		}
	}
}
