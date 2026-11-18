package opt

import (
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// IR shaped like the Bismuth frontend's output for:
//
//	fn sum(xs: &List<i64>) i64 {
//	    var acc = 0
//	    for i in 0..xs.len() { acc += xs.get(i) }
//	    return acc
//	}
//
// Every local is an alloca; methods are tiny functions; List.slot does the
// bounds check and calls a noreturn panic function.
const listSumSrc = `import func @bi_panic_index(i64, i64) void noreturn
func @List_i64__len(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Const [8]
  v2:ptr = PtrAdd v0 v1
  v3:i64 = Load v2
  Ret v3
}
func @List_i64__slot(ptr, i64) ptr {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [8]
  v3:ptr = PtrAdd v0 v2
  v4:i64 = Load v3
  v5:i1 = ICmp [uge] v1 v4
  If v5 -> b1 b2
b1: <- b0
  v6:void = Call @bi_panic_index (i64, i64) void v1 v4
  Unreachable
b2: <- b0
  v7:ptr = Load v0
  v8:i64 = Mul v1 v2
  v9:ptr = PtrAdd v7 v8
  Ret v9
}
func @List_i64__get(ptr, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Call @List_i64__slot (ptr, i64) ptr v0 v1
  v3:i64 = Load v2
  Ret v3
}
func @sum(ptr) i64 export {
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:ptr = Alloca [8, 8]
  v3:ptr = Alloca [8, 8]
  v4:ptr = Alloca [8, 8]
  v5:void = Store v4 v0
  v6:i64 = Const [0]
  v7:void = Store v1 v6
  v8:ptr = Load v4
  v9:i64 = Call @List_i64__len (ptr) i64 v8
  v10:void = Store v3 v9
  v11:void = Store v2 v6
  Plain -> b1
b1: <- b0 b2
  v12:i64 = Load v2
  v13:i64 = Load v3
  v14:i1 = ICmp [slt] v12 v13
  If v14 -> b2 b3
b2: <- b1
  v15:ptr = Load v4
  v16:i64 = Load v2
  v17:i64 = Call @List_i64__get (ptr, i64) i64 v15 v16
  v18:i64 = Load v1
  v19:i64 = Add v18 v17
  v20:void = Store v1 v19
  v21:i64 = Load v2
  v22:i64 = Const [1]
  v23:i64 = Add v21 v22
  v24:void = Store v2 v23
  Plain -> b1
b3: <- b1
  v25:i64 = Load v1
  Ret v25
}
`

// makeList builds a List<i64> {data, len, cap} on the interpreter heap.
func makeList(it *ir.Interpreter, xs []int64) uint64 {
	data := it.Alloc(int64(8 * len(xs)))
	for i, x := range xs {
		it.WriteInt(data+uint64(8*i), 8, uint64(x))
	}
	l := it.Alloc(24)
	it.WriteInt(l, 8, data)
	it.WriteInt(l+8, 8, uint64(len(xs)))
	it.WriteInt(l+16, 8, uint64(len(xs)))
	return l
}

func callSum(t *testing.T, m *ir.Module, xs []int64) uint64 {
	it := ir.NewInterpreter(m)
	l := makeList(it, xs)
	r, und, err := it.Call("sum", l)
	if err != nil || und {
		t.Fatalf("sum: %v (undef %v)", err, und)
	}
	return r
}

func optimized(t *testing.T, src string, level int) *ir.Module {
	t.Helper()
	m := ir.MustParse(src)
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	c := &Ctx{M: m, Verify: true}
	if err := OptimizeWith(c, level); err != nil {
		t.Fatal(err)
	}
	return m
}

func loopBlocks(f *ir.Func) []*ir.Block {
	lf := f.Loops(f.Dominators())
	var out []*ir.Block
	for _, l := range lf.Loops {
		out = append(out, l.Blocks...)
	}
	return out
}

func TestListSumBoundsCheckElimination(t *testing.T) {
	orig := ir.MustParse(listSumSrc)
	xs := []int64{3, -1, 4, 1, 5, 9, 2, 6}
	want := callSum(t, orig, xs)
	for _, level := range []int{2, 3} {
		m := optimized(t, listSumSrc, level)
		f := m.Func("sum")
		if got := callSum(t, m, xs); got != want {
			t.Fatalf("level %d: sum = %d, want %d", level, got, want)
		}
		if got := callSum(t, m, nil); got != 0 {
			t.Fatalf("level %d: empty sum = %d", level, got)
		}
		if n := countOps(f, ir.OpCall, ir.OpCallInd); n != 0 {
			t.Errorf("level %d: %d calls remain:\n%s", level, n, f)
		}
		if n := countOps(f, ir.OpAlloca, ir.OpStore); n != 0 {
			t.Errorf("level %d: %d allocas/stores remain:\n%s", level, n, f)
		}
		lbs := loopBlocks(f)
		if len(lbs) != 1 {
			t.Fatalf("level %d: want a single-block loop, got %d blocks:\n%s", level, len(lbs), f)
		}
		// the loop body: phi(s), one load, address arithmetic, adds, compare
		body := lbs[0]
		loads, other := 0, 0
		for _, v := range body.Values {
			switch v.Op {
			case ir.OpLoad:
				loads++
			case ir.OpPhi, ir.OpConst:
			default:
				other++
			}
		}
		if loads != 1 || other > 5 {
			t.Errorf("level %d: loop not tight (%d loads, %d other ops):\n%s", level, loads, other, f)
		}
		if body.Kind != ir.BlockIf || (body.Succs[0] != body && body.Succs[1] != body) {
			t.Errorf("level %d: loop is not rotated into a single bottom-tested block:\n%s", level, f)
		}
		t.Logf("level %d: sum = %d instrs (was %d)\n%s", level, CountInstrs(f), CountInstrs(orig.Func("sum")), f)
	}
}

// A bounds check that can fail must stay.
func TestBoundsCheckKeptWhenNeeded(t *testing.T) {
	src := strings.Replace(listSumSrc, "v14:i1 = ICmp [slt] v12 v13", "v14:i1 = ICmp [sle] v12 v13", 1)
	m := optimized(t, src, 3)
	f := m.Func("sum")
	panics := 0
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpCall && v.Sym == "bi_panic_index" {
				panics++
			}
		}
	}
	if panics == 0 {
		t.Fatalf("bounds check removed although i == len is reachable:\n%s", f)
	}
	it := ir.NewInterpreter(m)
	l := makeList(it, []int64{1, 2})
	if _, _, err := it.Call("sum", l); err == nil || !strings.Contains(err.Error(), "bi_panic_index") {
		t.Fatalf("expected panic, got %v", err)
	}
	// the panic edge is marked unlikely
	for _, b := range f.Blocks {
		if b.Kind == ir.BlockIf {
			for k, s := range b.Succs {
				if s.Kind == ir.BlockUnreachable {
					want := int8(1)
					if k == 0 {
						want = -1
					}
					if b.Likely != want {
						t.Errorf("b%d: Likely = %d, want %d", b.ID, b.Likely, want)
					}
				}
			}
		}
	}
}

// vec3 arithmetic with sret-returning operator functions, struct locals in
// allocas and struct copies via Memcpy:
//
//	struct vec3 { x, y, z: f64 }
//	fn opAdd(a: vec3, b: vec3) vec3 { return vec3{a.x+b.x, a.y+b.y, a.z+b.z} }
//	fn dot(a: vec3, b: vec3) f64 { ... }
//	fn f(p: &vec3, q: &vec3) f64 { let s = p + q; let t = s + s; return dot(t, *q) }
const vec3Src = `func @vec3_opAdd(ptr, ptr, ptr) void {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:ptr = Param [2]
  v3:ptr = Alloca [24, 8]
  v4:f64 = Load v1
  v5:f64 = Load v2
  v6:f64 = FAdd v4 v5
  v7:void = Store v3 v6
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v1 v8
  v10:f64 = Load v9
  v11:ptr = PtrAdd v2 v8
  v12:f64 = Load v11
  v13:f64 = FAdd v10 v12
  v14:ptr = PtrAdd v3 v8
  v15:void = Store v14 v13
  v16:i64 = Const [16]
  v17:ptr = PtrAdd v1 v16
  v18:f64 = Load v17
  v19:ptr = PtrAdd v2 v16
  v20:f64 = Load v19
  v21:f64 = FAdd v18 v20
  v22:ptr = PtrAdd v3 v16
  v23:void = Store v22 v21
  v24:i64 = Const [24]
  v25:void = Memcpy v0 v3 v24
  Ret
}
func @vec3_dot(ptr, ptr) f64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:f64 = Load v0
  v3:f64 = Load v1
  v4:f64 = FMul v2 v3
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v0 v5
  v7:f64 = Load v6
  v8:ptr = PtrAdd v1 v5
  v9:f64 = Load v8
  v10:f64 = FMul v7 v9
  v11:f64 = FAdd v4 v10
  v12:i64 = Const [16]
  v13:ptr = PtrAdd v0 v12
  v14:f64 = Load v13
  v15:ptr = PtrAdd v1 v12
  v16:f64 = Load v15
  v17:f64 = FMul v14 v16
  v18:f64 = FAdd v11 v17
  Ret v18
}
func @f(ptr, ptr) f64 export {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:ptr = Alloca [24, 8]
  v3:ptr = Alloca [24, 8]
  v4:ptr = Alloca [24, 8]
  v5:ptr = Alloca [24, 8]
  v6:ptr = Alloca [24, 8]
  v7:i64 = Const [24]
  v8:void = Memcpy v2 v0 v7
  v9:void = Memcpy v3 v1 v7
  v10:void = Call @vec3_opAdd (ptr, ptr, ptr) void v4 v2 v3
  v11:void = Memcpy v5 v4 v7
  v12:void = Call @vec3_opAdd (ptr, ptr, ptr) void v6 v5 v5
  v13:ptr = Alloca [24, 8]
  v14:void = Memcpy v13 v6 v7
  v15:f64 = Call @vec3_dot (ptr, ptr) f64 v13 v3
  Ret v15
}
`

func TestVec3SROA(t *testing.T) {
	run := func(m *ir.Module) uint64 {
		it := ir.NewInterpreter(m)
		p, q := it.Alloc(24), it.Alloc(24)
		for i, x := range []float64{1.5, -2, 3} {
			it.WriteInt(p+uint64(8*i), 8, ir.ConstBits(&ir.Value{Op: ir.OpConst, Type: ir.F64, AuxFloat: x}))
		}
		for i, x := range []float64{0.25, 4, -1} {
			it.WriteInt(q+uint64(8*i), 8, ir.ConstBits(&ir.Value{Op: ir.OpConst, Type: ir.F64, AuxFloat: x}))
		}
		r, _, err := it.Call("f", p, q)
		if err != nil {
			t.Fatal(err)
		}
		return r
	}
	want := run(ir.MustParse(vec3Src))
	for _, level := range []int{1, 2, 3} {
		m := optimized(t, vec3Src, level)
		if got := run(m); got != want {
			t.Fatalf("level %d: got %#x want %#x", level, got, want)
		}
		f := m.Func("f")
		if level >= 2 {
			if n := countOps(f, ir.OpAlloca, ir.OpMemcpy, ir.OpStore, ir.OpCall); n != 0 {
				t.Errorf("level %d: %d allocas/memcpys/stores/calls remain:\n%s", level, n, f)
			}
			// 6 field loads, 3 fadds (p+q), 3 fadds (s+s), 3 fmul + 2 fadd (dot)
			if n := countOps(f, ir.OpLoad); n != 6 {
				t.Errorf("level %d: %d loads, want 6:\n%s", level, n, f)
			}
			t.Logf("level %d: f = %d instrs\n%s", level, CountInstrs(f), f)
		}
	}
}

// Strings are {ptr data, i64 len, ptr buf}; optionals are {value, has}.
// A function building an optional string and reading it back through
// copies must reduce to plain scalar code.
const optStringSrc = `func @mk(ptr, ptr, i64) void {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:ptr = Alloca [32, 8]
  v4:i8 = Const [0]
  v5:i64 = Const [32]
  v6:void = Memset v3 v4 v5
  v7:void = Store v3 v1
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v3 v8
  v10:void = Store v9 v2
  v11:i64 = Const [24]
  v12:ptr = PtrAdd v3 v11
  v13:i1 = Const [1]
  v14:void = Store v12 v13
  v15:void = Memcpy v0 v3 v5
  Ret
}
func @len_or(ptr, i64, i64) i64 export {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:ptr = Alloca [32, 8]
  v4:ptr = Alloca [32, 8]
  v5:void = Call @mk (ptr, ptr, i64) void v3 v0 v1
  v6:i64 = Const [32]
  v7:void = Memcpy v4 v3 v6
  v8:i64 = Const [24]
  v9:ptr = PtrAdd v4 v8
  v10:i1 = Load v9
  If v10 -> b1 b2
b1: <- b0
  v11:i64 = Const [8]
  v12:ptr = PtrAdd v4 v11
  v13:i64 = Load v12
  Ret v13
b2: <- b0
  Ret v2
}
`

func TestOptionalStringSROA(t *testing.T) {
	m := optimized(t, optStringSrc, 2)
	f := m.Func("len_or")
	if n := countOps(f, ir.OpAlloca, ir.OpMemcpy, ir.OpMemset, ir.OpLoad, ir.OpStore, ir.OpCall); n != 0 {
		t.Fatalf("aggregate traffic remains:\n%s", f)
	}
	r, _, err := m.Interp("len_or", 0, 42, 7)
	if err != nil || r != 42 {
		t.Fatalf("got %d %v", r, err)
	}
	if len(f.Blocks) != 1 {
		t.Errorf("expected straight-line code:\n%s", f)
	}
}

// Closures passed to an inlined higher-order function become direct calls
// and are inlined in turn.
const higherOrderSrc = `func @is_even(ptr, i64) i1 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [1]
  v3:i64 = And v1 v2
  v4:i64 = Const [0]
  v5:i1 = ICmp [eq] v3 v4
  Ret v5
}
func @count_if(ptr, i64, ptr, ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Param [2]
  v3:ptr = Param [3]
  v4:i64 = Const [0]
  v5:i64 = Const [1]
  v6:i64 = Const [8]
  Plain -> b1
b1: <- b0 b4
  v7:i64 = Phi v4 v13
  v8:i64 = Phi v4 v14
  v9:i1 = ICmp [slt] v7 v1
  If v9 -> b2 b5
b2: <- b1
  v10:i64 = Mul v7 v6
  v11:ptr = PtrAdd v0 v10
  v12:i64 = Load v11
  v15:i1 = CallInd (ptr, i64) i1 v2 v3 v12
  If v15 -> b3 b4
b3: <- b2
  v16:i64 = Add v8 v5
  Plain -> b4
b4: <- b2 b3
  v14:i64 = Phi v8 v16
  v13:i64 = Add v7 v5
  Plain -> b1
b5: <- b1
  Ret v8
}
func @evens(ptr, i64) i64 export {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = FuncAddr @is_even
  v3:ptr = Const [0]
  v4:i64 = Call @count_if (ptr, i64, ptr, ptr) i64 v0 v1 v2 v3
  Ret v4
}
`

func TestDevirtualizeAndInline(t *testing.T) {
	m := optimized(t, higherOrderSrc, 2)
	f := m.Func("evens")
	if n := countOps(f, ir.OpCall, ir.OpCallInd); n != 0 {
		t.Fatalf("calls remain:\n%s", f)
	}
	it := ir.NewInterpreter(m)
	arr := it.Alloc(40)
	for i, x := range []int64{2, 3, 4, 7, 10} {
		it.WriteInt(arr+uint64(8*i), 8, uint64(x))
	}
	r, _, err := it.Call("evens", arr, 5)
	if err != nil || r != 3 {
		t.Fatalf("evens = %d %v", r, err)
	}
	t.Logf("%s", f)
}
