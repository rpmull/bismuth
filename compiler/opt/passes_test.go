package opt

import (
	"math"
	"math/rand"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// runPasses parses src, runs the named passes in order on every function
// (verifying after each) and returns the module.
func runPasses(t *testing.T, src string, passes ...string) *ir.Module {
	t.Helper()
	m := ir.MustParse(src)
	if err := m.Verify(); err != nil {
		t.Fatalf("input: %v", err)
	}
	for _, p := range passes {
		if _, err := RunPass(m, p); err != nil {
			t.Fatalf("%s: %v\n%s", p, err, m)
		}
	}
	return m
}

// sameBehaviour checks fn on the given argument vectors before/after.
func sameBehaviour(t *testing.T, before, after *ir.Module, fn string, inputs ...[]uint64) {
	t.Helper()
	for _, in := range inputs {
		r0, o0, e0 := before.Interp(fn, append([]uint64(nil), in...)...)
		r1, o1, e1 := after.Interp(fn, append([]uint64(nil), in...)...)
		if errKind(e0) != errKind(e1) || e0 == nil && r0 != r1 || o0 != o1 {
			t.Fatalf("%s%v: before (%#x %q %v) after (%#x %q %v)\n%s", fn, in, r0, o0, e0, r1, o1, e1, after)
		}
	}
}

func TestMem2RegDiamond(t *testing.T) {
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:i64 = Const [10]
  v3:void = Store v1 v2
  v4:i64 = Const [0]
  v5:i1 = ICmp [slt] v0 v4
  If v5 -> b1 b2
b1: <- b0
  v6:i64 = Neg v0
  v7:void = Store v1 v6
  Plain -> b2
b2: <- b0 b1
  v8:i64 = Load v1
  Ret v8
}`
	m := runPasses(t, src, "mem2reg")
	f := m.Funcs[0]
	if countOps(f, ir.OpAlloca, ir.OpLoad, ir.OpStore) != 0 || countOps(f, ir.OpPhi) != 1 {
		t.Fatalf("not promoted:\n%s", f)
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{5}, []uint64{^uint64(4)})
}

func TestMem2RegLoop(t *testing.T) {
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:ptr = Alloca [4, 4]
  v3:i64 = Const [0]
  v4:void = Store v1 v3
  v5:i32 = Const [1]
  v6:void = Store v2 v5
  Plain -> b1
b1: <- b0 b2
  v7:i64 = Load v1
  v8:i1 = ICmp [slt] v7 v0
  If v8 -> b2 b3
b2: <- b1
  v9:i32 = Load v2
  v10:i32 = Mul v9 v5
  v11:i32 = Add v9 v9
  v12:void = Store v2 v11
  v13:i64 = Const [1]
  v14:i64 = Add v7 v13
  v15:void = Store v1 v14
  Plain -> b1
b3: <- b1
  v16:i32 = Load v2
  v17:i64 = SExt v16
  Ret v17
}`
	m := runPasses(t, src, "mem2reg")
	if countOps(m.Funcs[0], ir.OpAlloca) != 0 {
		t.Fatalf("not promoted:\n%s", m)
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{0}, []uint64{5}, []uint64{40})
}

func TestSROAStructCopies(t *testing.T) {
	// two struct locals {i32 a @0, i8 b @4, f64 c @8}; copies between them,
	// partial initialisation through memset, mixed-type access of one slot
	src := `func @f(i32, f64) i64 {
b0:
  v0:i32 = Param [0]
  v1:f64 = Param [1]
  v2:ptr = Alloca [16, 8]
  v3:ptr = Alloca [16, 8]
  v4:i8 = Const [0]
  v5:i64 = Const [16]
  v6:void = Memset v2 v4 v5
  v7:void = Store v2 v0
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v2 v8
  v10:void = Store v9 v1
  v11:void = Memcpy v3 v2 v5
  v12:i64 = Const [4]
  v13:ptr = PtrAdd v3 v12
  v14:i8 = Const [7]
  v15:void = Store v13 v14
  v16:ptr = PtrAdd v3 v8
  v17:i64 = Load v16
  v18:i32 = Load v3
  v19:i8 = Load v13
  v20:i64 = SExt v18
  v21:i64 = ZExt v19
  v22:i64 = Add v17 v20
  v23:i64 = Add v22 v21
  Ret v23
}`
	m := runPasses(t, src, "sroa")
	f := m.Funcs[0]
	if n := countOps(f, ir.OpAlloca, ir.OpLoad, ir.OpStore, ir.OpMemcpy, ir.OpMemset); n != 0 {
		t.Fatalf("SROA left %d memory ops:\n%s", n, f)
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{5, 0x4000000000000000}, []uint64{0xffffffff, 0})
}

func TestSROAEscapingStructKept(t *testing.T) {
	src := `import func @use(ptr) void
func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:void = Store v1 v0
  v3:void = Call @use (ptr) void v1
  v4:i64 = Load v1
  Ret v4
}`
	m := runPasses(t, src, "sroa", "mem2reg")
	if countOps(m.Func("f"), ir.OpAlloca) != 1 {
		t.Fatalf("escaping alloca must stay:\n%s", m)
	}
}

func TestSCCPFoldsThroughBranches(t *testing.T) {
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [4]
  v2:i64 = Const [3]
  v3:i1 = ICmp [sgt] v1 v2
  If v3 -> b1 b2
b1: <- b0
  v4:i64 = Mul v1 v2
  Plain -> b3
b2: <- b0
  v5:i64 = Add v0 v1
  Plain -> b3
b3: <- b1 b2
  v6:i64 = Phi v4 v5
  v7:i64 = Const [12]
  v8:i1 = ICmp [eq] v6 v7
  If v8 -> b4 b5
b4: <- b3
  Ret v6
b5: <- b3
  Ret v0
}`
	m := runPasses(t, src, "sccp", "simplifycfg")
	f := m.Funcs[0]
	if len(f.Blocks) != 1 || f.Blocks[0].Kind != ir.BlockRet || !f.Blocks[0].Controls[0].IsConstInt(12) {
		t.Fatalf("expected ret 12:\n%s", f)
	}
}

func TestSCCPLoopInvariantPhi(t *testing.T) {
	// x stays 7 around the loop; SCCP must see through the cycle
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [7]
  v2:i64 = Const [0]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i64 = Phi v2 v7
  v5:i1 = ICmp [slt] v4 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Or v3 v1
  v8:i64 = Const [1]
  v7:i64 = Add v4 v8
  Plain -> b1
b3: <- b1
  Ret v3
}`
	m := runPasses(t, src, "sccp", "simplifycfg", "dce")
	f := m.Funcs[0]
	for _, b := range f.Blocks {
		if b.Kind == ir.BlockRet && !b.Controls[0].IsConstInt(7) {
			t.Fatalf("expected ret 7:\n%s", f)
		}
	}
}

func TestInstCombineRules(t *testing.T) {
	src := `func @f(i64, i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  v4:i64 = Const [8]
  v5:i64 = Add v0 v2
  v6:i64 = Mul v5 v3
  v7:i64 = Mul v6 v4
  v8:i64 = Sub v7 v7
  v9:i64 = Or v7 v8
  v10:i64 = Const [5]
  v11:i64 = Sub v9 v10
  v12:i64 = Const [3]
  v13:i64 = Add v11 v12
  v14:i64 = Xor v13 v13
  v15:i64 = Add v13 v14
  v16:i64 = Neg v15
  v17:i64 = Neg v16
  v18:i64 = UDiv v17 v4
  v19:i64 = URem v1 v4
  v20:i64 = Add v18 v19
  Ret v20
}`
	m := runPasses(t, src, "instcombine")
	f := m.Funcs[0]
	if n := countOps(f, ir.OpMul, ir.OpUDiv, ir.OpURem, ir.OpNeg, ir.OpSub, ir.OpXor, ir.OpOr); n != 0 {
		t.Fatalf("expected only shifts/ands/adds:\n%s", f)
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{3, 9}, []uint64{^uint64(0), 1 << 63}, []uint64{12345, 77})
}

func TestInstCombineICmpCanonical(t *testing.T) {
	src := `func @f(i8) i1 {
b0:
  v0:i8 = Param [0]
  v1:i8 = Const [5]
  v2:i1 = ICmp [sge] v1 v0
  v3:i1 = Not v2
  v4:i8 = Const [-3]
  v5:i8 = Add v0 v4
  v6:i8 = Const [2]
  v7:i1 = ICmp [eq] v5 v6
  v8:i1 = Or v3 v7
  Ret v8
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "instcombine")
	for x := uint64(0); x < 256; x++ {
		sameBehaviour(t, before, m, "f", []uint64{x})
	}
	if countOps(m.Funcs[0], ir.OpNot, ir.OpAdd) != 0 {
		t.Fatalf("not canonical:\n%s", m)
	}
}

// Exhaustive exactness check of the arithmetic folds on i8: random
// expression trees of two i8 parameters, all 65536 inputs, all levels.
func TestArithExhaustiveI8(t *testing.T) {
	n := 20
	if testing.Short() {
		n = 4
	}
	for seed := int64(0); seed < int64(n); seed++ {
		r := rand.New(rand.NewSource(seed))
		m := &ir.Module{}
		f := m.NewFunc("f", []ir.Type{ir.I8, ir.I8}, ir.I8)
		f.Linkage = ir.LinkExport
		g := &gen{r: r, m: m, f: f, b: f.Entry()}
		// expressions over params only (no vars)
		res := g.expr(ir.I8, 5)
		f.Entry().Kind = ir.BlockRet
		f.Entry().SetControl(res)
		if err := m.Verify(); err != nil {
			t.Fatal(err)
		}
		before := m.Clone()
		for level := 1; level <= 3; level++ {
			m2 := before.Clone()
			if err := OptimizeWith(&Ctx{M: m2, Verify: true}, level); err != nil {
				t.Fatal(err)
			}
			for x := uint64(0); x < 256; x++ {
				for y := uint64(0); y < 256; y++ {
					r0, _, e0 := before.Interp("f", x, y)
					if e0 != nil {
						continue // undefined (e.g. FPToSI out of range is fine, div by 0 not generated)
					}
					r1, _, e1 := m2.Interp("f", x, y)
					if e1 != nil || r0 != r1 {
						t.Fatalf("seed %d level %d f(%d,%d): %d vs %d (%v)\n%s\n%s", seed, level, x, y, r0, r1, e1, before, m2)
					}
				}
			}
		}
	}
}

func TestSignedDivByPow2(t *testing.T) {
	for _, op := range []string{"SDiv", "SRem"} {
		for _, d := range []string{"4", "-8", "64", "1", "-1"} {
			src := `func @f(i8) i8 {
b0:
  v0:i8 = Param [0]
  v1:i8 = Const [` + d + `]
  v2:i8 = ` + op + ` v0 v1
  Ret v2
}`
			before := ir.MustParse(src)
			m := runPasses(t, src, "instcombine")
			if d != "-8" && countOps(m.Funcs[0], ir.OpSDiv, ir.OpSRem) != 0 {
				t.Errorf("%s by %s not strength-reduced:\n%s", op, d, m)
			}
			for x := uint64(0); x < 256; x++ {
				if d == "-1" && x == 0x80 {
					continue // overflow is UB
				}
				sameBehaviour(t, before, m, "f", []uint64{x})
			}
		}
	}
}

func TestGVNCSEAndLoadForwarding(t *testing.T) {
	src := `import func @ext(ptr) void
func @f(ptr, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Alloca [16, 8]
  v3:i64 = Mul v1 v1
  v4:i64 = Mul v1 v1
  v5:void = Store v2 v3
  v6:i64 = Const [8]
  v7:ptr = PtrAdd v2 v6
  v8:void = Store v7 v4
  v9:void = Call @ext (ptr) void v0
  v10:i64 = Load v2
  v11:ptr = PtrAdd v2 v6
  v12:i64 = Load v11
  v13:i64 = Load v0
  v14:void = Store v2 v13
  v15:i64 = Load v0
  v16:i64 = Add v10 v12
  v17:i64 = Add v16 v15
  v18:i64 = Load v2
  v19:i64 = Add v17 v18
  Ret v19
}`
	m := runPasses(t, src, "gvn")
	f := m.Func("f")
	// v4 CSE'd; loads of the non-escaping alloca forwarded across the call;
	// second load of v0 forwarded from the first (store to v2 cannot alias
	// a parameter pointer: v2 does not escape)
	if n := countOps(f, ir.OpMul); n != 1 {
		t.Errorf("CSE failed:\n%s", f)
	}
	if n := countOps(f, ir.OpLoad); n != 1 {
		t.Errorf("want exactly one load (of the param pointer), got %d:\n%s", n, f)
	}
}

func TestGVNNoForwardAcrossClobber(t *testing.T) {
	src := `import func @ext(ptr) void
func @f(ptr, ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Load v0
  v3:i64 = Const [1]
  v4:void = Store v1 v3
  v5:i64 = Load v0
  v6:void = Call @ext (ptr) void v0
  v7:i64 = Load v0
  v8:i64 = Add v2 v5
  v9:i64 = Add v8 v7
  Ret v9
}`
	m := runPasses(t, src, "gvn")
	if n := countOps(m.Func("f"), ir.OpLoad); n != 3 {
		t.Fatalf("may-alias store / call must block forwarding (got %d loads):\n%s", n, m)
	}
}

func TestGVNMemcpyForwarding(t *testing.T) {
	src := `import func @ext(ptr) void
func @f(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [24, 8]
  v2:i64 = Const [24]
  v3:void = Memcpy v1 v0 v2
  v4:void = Call @ext (ptr) void v1
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v1 v5
  v7:i64 = Load v6
  Ret v7
}`
	// the alloca escapes into @ext, so the load cannot be forwarded past
	// the call; but without the call it reads through to the source
	m := runPasses(t, src, "gvn")
	if countOps(m.Func("f"), ir.OpLoad) != 1 {
		t.Fatalf("unexpected:\n%s", m)
	}
	// a non-escaping copy: the field read goes straight to the source and
	// the copy itself dies
	src2 := `func @f(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [24, 8]
  v2:i64 = Const [24]
  v3:void = Memcpy v1 v0 v2
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v1 v5
  v7:i64 = Load v6
  Ret v7
}`
	m = runPasses(t, src2, "gvn", "dse")
	f := m.Func("f")
	if countOps(f, ir.OpMemcpy, ir.OpAlloca) != 0 || countOps(f, ir.OpLoad) != 1 {
		t.Fatalf("copy not forwarded/removed:\n%s", f)
	}
	it := ir.NewInterpreter(m)
	p := it.Alloc(24)
	it.WriteInt(p+8, 8, 77)
	if r, _, err := it.Call("f", p); err != nil || r != 77 {
		t.Fatalf("got %d %v", r, err)
	}
}

func TestDSE(t *testing.T) {
	src := `import func @ext(ptr) void
func @f(ptr, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:i64 = Const [3]
  v4:void = Store v0 v3
  v5:ptr = Alloca [8, 8]
  v6:void = Store v5 v1
  v7:i64 = Load v0
  v8:void = Store v0 v7
  v9:void = Store v0 v1
  v10:void = Call @ext (ptr) void v0
  v11:void = Store v0 v3
  Ret v1
}`
	m := runPasses(t, src, "dse")
	// remaining: store 3 (read by the load), store v1 before the call
	// (read by @ext), final store; the first store is overwritten and the
	// store of the just-loaded value is a no-op
	if n := countOps(m.Func("f"), ir.OpStore); n != 3 {
		t.Fatalf("want 3 stores, got %d:\n%s", n, m)
	}
	if countOps(m.Func("f"), ir.OpAlloca) != 0 {
		t.Fatalf("dead alloca kept:\n%s", m)
	}
}

const loopSrc = `func @f(ptr, i64, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v5:i64 = Phi v3 v11
  v6:i64 = Phi v3 v10
  v7:i1 = ICmp [slt] v5 v1
  If v7 -> b2 b3
b2: <- b1
  v8:i64 = Mul v2 v2
  v12:i64 = Load v0
  v13:i64 = Add v8 v12
  v10:i64 = Add v6 v13
  v11:i64 = Add v5 v4
  Plain -> b1
b3: <- b1
  Ret v6
}`

func TestLICMAndRotate(t *testing.T) {
	before := ir.MustParse(loopSrc)
	m := runPasses(t, loopSrc, "licm")
	f := m.Funcs[0]
	lb := loopBlocks(f)
	for _, b := range lb {
		for _, v := range b.Values {
			// the load may not run at all (zero-trip loop) and its
			// pointer is unknown, so it must stay until rotation
			if v.Op == ir.OpMul {
				t.Fatalf("%s not hoisted:\n%s", v.LongString(), f)
			}
		}
	}
	m = runPasses(t, loopSrc, "rotate", "licm", "simplifycfg")
	f = m.Funcs[0]
	lb = loopBlocks(f)
	if len(lb) != 1 || lb[0].Kind != ir.BlockIf {
		t.Fatalf("expected a single-block rotated loop:\n%s", f)
	}
	for _, v := range lb[0].Values {
		if v.Op == ir.OpMul || v.Op == ir.OpLoad {
			t.Fatalf("not hoisted after rotation:\n%s", f)
		}
	}
	it := ir.NewInterpreter(before)
	p := it.Alloc(8)
	it.WriteInt(p, 8, 5)
	r0, _, _ := it.Call("f", p, 4, 3)
	it2 := ir.NewInterpreter(m)
	p2 := it2.Alloc(8)
	it2.WriteInt(p2, 8, 5)
	r1, _, err := it2.Call("f", p2, 4, 3)
	if err != nil || r0 != r1 || r0 != 56 {
		t.Fatalf("got %d/%d %v", r0, r1, err)
	}
	// zero-trip loop with an invalid pointer must not trap after hoisting
	it3 := ir.NewInterpreter(m)
	if r, _, err := it3.Call("f", 0, 0, 3); err != nil || r != 0 {
		t.Fatalf("zero-trip: %d %v", r, err)
	}
}

func TestLICMNoHoistAcrossStore(t *testing.T) {
	src := `func @f(ptr, ptr, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v5:i64 = Phi v3 v11
  v6:i64 = Phi v3 v10
  v7:i1 = ICmp [slt] v5 v2
  If v7 -> b2 b3
b2: <- b1
  v12:i64 = Load v0
  v10:i64 = Add v6 v12
  v13:void = Store v1 v10
  v11:i64 = Add v5 v4
  Plain -> b1
b3: <- b1
  Ret v6
}`
	m := runPasses(t, src, "rotate", "licm")
	found := false
	for _, b := range loopBlocks(m.Funcs[0]) {
		for _, v := range b.Values {
			if v.Op == ir.OpLoad {
				found = true
			}
		}
	}
	if !found {
		t.Fatalf("load hoisted across a may-alias store:\n%s", m)
	}
}

func TestUnrollConstantTrip(t *testing.T) {
	src := `func @f(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [1]
  v3:i64 = Const [4]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v1 v8
  v5:i64 = Phi v0 v7
  v6:i1 = ICmp [slt] v4 v3
  If v6 -> b2 b3
b2: <- b1
  v9:i64 = Mul v5 v0
  v7:i64 = Add v9 v4
  v8:i64 = Add v4 v2
  Plain -> b1
b3: <- b1
  Ret v5
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 3)
	f := m.Func("f")
	if len(loopBlocks(f)) != 0 {
		t.Fatalf("loop not unrolled:\n%s", f)
	}
	sameBehaviour(t, before, m, "f", []uint64{0}, []uint64{3}, []uint64{^uint64(1)})
}

// An Undef inside a loop (the inliner copies a callee's undefs into the
// caller's loops, as `?` on a call in a loop of a `void ! E` function
// does) has no value to simulate: the trip count is unknown, and the
// simulation must not fold it as an op with operands.
func TestUnrollUndefInLoop(t *testing.T) {
	src := `func @f(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [3]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i1 = ICmp [slt] v3 v2
  If v4 -> b2 b3
b2: <- b1
  v5:i64 = Undef
  v7:i64 = Add v5 v0
  v6:i64 = Add v3 v7
  Plain -> b1
b3: <- b1
  Ret v3
}`
	m := runPasses(t, src, "unroll")
	if len(loopBlocks(m.Func("f"))) == 0 {
		t.Fatalf("unrolled a loop whose trip count depends on an undef:\n%s", m)
	}
	optimized(t, src, 2)
	optimized(t, src, 3)
}

func TestTailRecursion(t *testing.T) {
	src := `func @gcd(i64, i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i1 = ICmp [eq] v1 v2
  If v3 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v4:i64 = URem v0 v1
  v5:i64 = Call @gcd (i64, i64) i64 v1 v4
  Ret v5
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 2)
	if countOps(m.Funcs[0], ir.OpCall) != 0 {
		t.Fatalf("tail call remains:\n%s", m)
	}
	sameBehaviour(t, before, m, "gcd", []uint64{48, 18}, []uint64{17, 5}, []uint64{0, 9})
}

func TestSwitchFormation(t *testing.T) {
	src := `func @f(i32) i32 {
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v10:i32 = Const [10]
  Ret v10
b2: <- b0
  v3:i32 = Const [5]
  v4:i1 = ICmp [eq] v0 v3
  If v4 -> b3 b4
b3: <- b2
  v11:i32 = Const [50]
  Ret v11
b4: <- b2
  v5:i32 = Const [9]
  v6:i1 = ICmp [eq] v0 v5
  If v6 -> b5 b6
b5: <- b4
  v12:i32 = Const [90]
  Ret v12
b6: <- b4
  v13:i32 = Const [-1]
  Ret v13
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "switchform")
	if m.Funcs[0].Entry().Kind != ir.BlockSwitch || len(m.Funcs[0].Entry().SwitchVals) != 3 {
		t.Fatalf("no switch formed:\n%s", m)
	}
	for _, x := range []uint64{0, 1, 5, 9, 10} {
		sameBehaviour(t, before, m, "f", []uint64{x})
	}
}

// A constant defined in a chained compare block and used by a target
// must survive the chain's removal.
func TestSwitchFormationKeepsChainConsts(t *testing.T) {
	src := `func @f(i32) i32 {
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v10:i32 = Const [10]
  Ret v10
b2: <- b0
  v3:i32 = Const [5]
  v4:i1 = ICmp [eq] v0 v3
  If v4 -> b3 b4
b3: <- b2
  v11:i32 = Add v3 v3
  Ret v11
b4: <- b2
  v5:i32 = Const [9]
  v6:i1 = ICmp [eq] v0 v5
  If v6 -> b5 b6
b5: <- b4
  v12:i32 = Add v5 v3
  Ret v12
b6: <- b4
  v13:i32 = Const [-1]
  Ret v13
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "switchform")
	if m.Funcs[0].Entry().Kind != ir.BlockSwitch {
		t.Fatalf("no switch formed:\n%s", m)
	}
	if err := m.Verify(); err != nil {
		t.Fatalf("%v\n%s", err, m)
	}
	for _, x := range []uint64{0, 1, 5, 9, 10} {
		sameBehaviour(t, before, m, "f", []uint64{x})
	}
}

func TestIfConvert(t *testing.T) {
	src := `func @max(i64, i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i1 = ICmp [sgt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Plain -> b3
b2: <- b0
  v3:i64 = Const [1]
  v4:i64 = Add v1 v3
  Plain -> b3
b3: <- b1 b2
  v5:i64 = Phi v0 v4
  Ret v5
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "ifconvert", "simplifycfg")
	f := m.Funcs[0]
	if len(f.Blocks) != 1 || countOps(f, ir.OpSelect) != 1 {
		t.Fatalf("not converted:\n%s", f)
	}
	sameBehaviour(t, before, m, "max", []uint64{1, 2}, []uint64{5, 2}, []uint64{^uint64(0), 3})
}

func TestSimplifyCFG(t *testing.T) {
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i1 = Const [0]
  If v1 -> b1 b2
b1: <- b0
  Plain -> b4
b2: <- b0
  Plain -> b3
b3: <- b2
  v2:i64 = Const [2]
  v3:i64 = Mul v0 v2
  Plain -> b5
b4: <- b1
  Plain -> b5
b5: <- b3 b4
  v4:i64 = Phi v3 v0
  Ret v4
}`
	m := runPasses(t, src, "simplifycfg")
	if len(m.Funcs[0].Blocks) != 1 {
		t.Fatalf("expected one block:\n%s", m)
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{21})
}

func TestInlineRespectsNoInlineAndRecursion(t *testing.T) {
	src := `func @leaf(i64) i64 noinline {
b0:
  v0:i64 = Param [0]
  Ret v0
}
func @fib(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [2]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v3:i64 = Const [-1]
  v4:i64 = Add v0 v3
  v5:i64 = Call @fib (i64) i64 v4
  v6:i64 = Const [-2]
  v7:i64 = Add v0 v6
  v8:i64 = Call @fib (i64) i64 v7
  v9:i64 = Add v5 v8
  v10:i64 = Call @leaf (i64) i64 v9
  Ret v10
}
func @main(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Call @fib (i64) i64 v0
  Ret v1
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 3)
	if m.Func("leaf") == nil || m.Func("fib") == nil {
		t.Fatalf("functions dropped:\n%s", m)
	}
	calls := 0
	for _, b := range m.Func("fib").Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpCall && v.Sym == "leaf" {
				calls++
			}
		}
	}
	if calls == 0 {
		t.Fatalf("noinline function was inlined:\n%s", m)
	}
	sameBehaviour(t, before, m, "main", []uint64{10}, []uint64{1})
}

func TestPlaceConsts(t *testing.T) {
	src := `func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [7]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v3:i64 = Add v0 v1
  Ret v3
b2: <- b0
  v4:i64 = Mul v0 v1
  Ret v4
}`
	m := runPasses(t, src, "placeconsts")
	for _, b := range m.Funcs[0].Blocks {
		for _, v := range b.Values {
			for _, a := range v.Args {
				if a.Op == ir.OpConst && a.Block != b {
					t.Fatalf("const %s not local to its use in b%d:\n%s", a, b.ID, m)
				}
			}
		}
	}
	sameBehaviour(t, ir.MustParse(src), m, "f", []uint64{3}, []uint64{9})
}

func TestBCEReverseAndMaskedIndex(t *testing.T) {
	// a[(h % n)] and a[x & 7] with n == 8 need no checks; a[i] for
	// i in 0..n with an unsigned loop condition neither.
	src := `import func @bi_panic_index(i64, i64) void noreturn
func @f(ptr, i64, i64) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [8]
  v4:i64 = URem v2 v1
  v5:i1 = ICmp [uge] v4 v1
  If v5 -> b1 b2
b1: <- b0
  v6:void = Call @bi_panic_index (i64, i64) void v4 v1
  Unreachable
b2: <- b0
  v7:i64 = Const [7]
  v8:i64 = And v2 v7
  v9:i1 = ICmp [uge] v8 v3
  If v9 -> b3 b4
b3: <- b2
  v10:void = Call @bi_panic_index (i64, i64) void v8 v3
  Unreachable
b4: <- b2
  v11:i64 = Add v4 v8
  Ret v11
}`
	m := runPasses(t, src, "bce", "simplifycfg")
	if countOps(m.Func("f"), ir.OpCall) != 0 {
		t.Fatalf("checks remain:\n%s", m)
	}
}

func TestLikelyHints(t *testing.T) {
	src := `import func @bi_panic(i64) void noreturn
func @f(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v3:void = Call @bi_panic (i64) void v0
  Unreachable
b2: <- b0
  Ret v0
}`
	m := runPasses(t, src, "likely")
	if m.Funcs[1].Entry().Likely != -1 {
		t.Fatalf("panic edge not marked unlikely:\n%s", m)
	}
}

func TestPureCalls(t *testing.T) {
	src := `func @sq(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Mul v0 v0
  Ret v1
}
func @f(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Call @sq (i64) i64 v0
  v2:i64 = Call @sq (i64) i64 v0
  v3:i64 = Call @sq (i64) i64 v1
  v4:i64 = Add v1 v2
  Ret v4
}`
	m := runPasses(t, src, "gvn")
	if n := countOps(m.Func("f"), ir.OpCall); n != 1 {
		t.Fatalf("want 1 call, got %d:\n%s", n, m)
	}
}

// i < n && a[i] == 0 lowered with a phi of conditions: after threading
// the bounds check inside is provably dead.
func TestJumpThreadingShortCircuit(t *testing.T) {
	src := `import func @bi_panic_index(i64, i64) void noreturn
func @f(ptr, i64, i64) i64 export {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i1 = ICmp [slt] v1 v2
  If v4 -> b1 b2
b1: <- b0
  v5:i1 = ICmp [sge] v1 v3
  Plain -> b2
b2: <- b0 b1
  v6:i1 = Phi v4 v5
  If v6 -> b3 b4
b3: <- b2
  v7:i1 = ICmp [uge] v1 v2
  If v7 -> b5 b6
b5: <- b3
  v8:void = Call @bi_panic_index (i64, i64) void v1 v2
  Unreachable
b6: <- b3
  v9:ptr = PtrAdd v0 v1
  v10:i8 = Load v9
  v11:i64 = ZExt v10
  Ret v11
b4: <- b2
  Ret v3
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 2)
	if countOps(m.Func("f"), ir.OpCall) != 0 {
		t.Fatalf("check not removed:\n%s", m)
	}
	it := ir.NewInterpreter(before)
	p := it.Alloc(4)
	it.Write(p, []byte{9, 8, 7, 6})
	it2 := ir.NewInterpreter(m)
	p2 := it2.Alloc(4)
	it2.Write(p2, []byte{9, 8, 7, 6})
	for _, i := range []uint64{0, 3, 4, ^uint64(0)} {
		r0, _, e0 := it.Call("f", p, i, 4)
		r1, _, e1 := it2.Call("f", p2, i, 4)
		if r0 != r1 || (e0 == nil) != (e1 == nil) {
			t.Fatalf("i=%d: %d/%v vs %d/%v", i, r0, e0, r1, e1)
		}
	}
}

func TestAccumulatorTailRecursion(t *testing.T) {
	src := `func @fib(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [2]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v3:i64 = Const [-1]
  v4:i64 = Add v0 v3
  v5:i64 = Call @fib (i64) i64 v4
  v6:i64 = Const [-2]
  v7:i64 = Add v0 v6
  v8:i64 = Call @fib (i64) i64 v7
  v9:i64 = Add v5 v8
  Ret v9
}
func @fact(i32) i32 export {
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [sle] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v1
b2: <- b0
  v3:i32 = Const [-1]
  v4:i32 = Add v0 v3
  v5:i32 = Call @fact (i32) i32 v4
  v6:i32 = Mul v5 v0
  Ret v6
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "tailrec")
	if n := countOps(m.Func("fib"), ir.OpCall); n != 1 {
		t.Fatalf("fib: want 1 call left, got %d:\n%s", n, m.Func("fib"))
	}
	if n := countOps(m.Func("fact"), ir.OpCall); n != 0 {
		t.Fatalf("fact: call left:\n%s", m.Func("fact"))
	}
	for _, n := range []uint64{0, 1, 2, 10, 20} {
		sameBehaviour(t, before, m, "fib", []uint64{n})
	}
	for _, n := range []uint64{0, 1, 5, 12, 40, ^uint64(0)} {
		sameBehaviour(t, before, m, "fact", []uint64{n})
	}
}

// An i64 load of two adjacent f32 fields (left behind by an earlier copy
// expansion) and the i64+i32 store of it into another vec3 temporary.
func TestSROAMixedWidth(t *testing.T) {
	src := `func @f(f32, f32, f32) f32 export {
b0:
  v0:f32 = Param [0]
  v1:f32 = Param [1]
  v2:f32 = Param [2]
  v3:ptr = Alloca [12, 4]
  v4:ptr = Alloca [12, 4]
  v5:i64 = Const [4]
  v6:i64 = Const [8]
  v7:ptr = PtrAdd v3 v5
  v8:ptr = PtrAdd v3 v6
  v9:void = Store v3 v0
  v10:void = Store v7 v1
  v11:void = Store v8 v2
  v12:i64 = Load v3
  v13:i32 = Bitcast v2
  v14:ptr = PtrAdd v4 v6
  v15:void = Store v4 v12
  v16:void = Store v14 v13
  v17:f32 = Load v4
  v18:ptr = PtrAdd v4 v5
  v19:f32 = Load v18
  v20:f32 = Load v14
  v21:f32 = FMul v17 v19
  v22:f32 = FAdd v21 v20
  Ret v22
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 2)
	f := m.Func("f")
	if n := countOps(f, ir.OpAlloca, ir.OpLoad, ir.OpStore, ir.OpShl, ir.OpLShr, ir.OpOr, ir.OpBitcast); n != 0 {
		t.Fatalf("mixed-width slots not promoted cleanly (%d ops left):\n%s", n, f)
	}
	bits := func(x float32) uint64 { return uint64(math.Float32bits(x)) }
	sameBehaviour(t, before, m, "f", []uint64{bits(1.5), bits(-2), bits(3)}, []uint64{bits(0), bits(7), bits(-1e30)})
}

func TestTypeBasedAlias(t *testing.T) {
	src := `func @fscale(ptr, f64) void export {
b0:
  v0:ptr = Param [0]
  v1:f64 = Param [1]
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  v4:i64 = Const [8]
  v5:i64 = Const [3]
  Plain -> b1
b1: <- b0 b2
  v6:i64 = Phi v2 v15
  v7:ptr = PtrAdd v0 v4
  v8:i64 = Load v7
  v9:i1 = ICmp [slt] v6 v8
  If v9 -> b2 b3
b2: <- b1
  v10:ptr = Load v0
  v11:i64 = Shl v6 v5
  v12:ptr = PtrAdd v10 v11
  v13:f64 = Load v12
  v14:f64 = FMul v13 v1
  v16:void = Store v12 v14
  v15:i64 = Add v6 v3
  Plain -> b1
b3: <- b1
  Ret
}`
	loopLoads := func(m *ir.Module) int {
		f := m.Func("fscale")
		n := 0
		for _, b := range loopBlocks(f) {
			for _, v := range b.Values {
				if v.Op == ir.OpLoad && v.Type != ir.F64 {
					n++
				}
			}
		}
		return n
	}
	run := func(tbaa bool, pun bool) *ir.Module {
		m := ir.MustParse(src)
		c := &Ctx{M: m, Verify: true, TypeBasedAlias: tbaa}
		if pun {
			c.Punning = map[string]bool{"fscale": true}
		}
		if err := OptimizeWith(c, 2); err != nil {
			t.Fatal(err)
		}
		return m
	}
	if n := loopLoads(run(false, false)); n == 0 {
		t.Fatalf("without TBAA the header loads must stay in the loop")
	}
	if n := loopLoads(run(true, true)); n == 0 {
		t.Fatalf("in a punning function the header loads must stay in the loop")
	}
	m := run(true, false)
	if n := loopLoads(m); n != 0 {
		t.Fatalf("with TBAA the header loads should be hoisted:\n%s", m)
	}
	// still correct on type-safe memory
	for _, mm := range []*ir.Module{ir.MustParse(src), m} {
		it := ir.NewInterpreter(mm)
		data := it.Alloc(24)
		for i := 0; i < 3; i++ {
			it.WriteInt(data+uint64(8*i), 8, math.Float64bits(float64(i+1)))
		}
		hdr := it.Alloc(16)
		it.WriteInt(hdr, 8, data)
		it.WriteInt(hdr+8, 8, 3)
		if _, _, err := it.Call("fscale", hdr, math.Float64bits(2)); err != nil {
			t.Fatal(err)
		}
		if x, _ := it.ReadInt(data+16, 8); math.Float64frombits(x) != 6 {
			t.Fatalf("got %v", math.Float64frombits(x))
		}
	}
}

func TestCallSlot(t *testing.T) {
	src := `global @keep size=8 align=8
func @mk(ptr, i64) void {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:i64 = Const [8]
  v4:ptr = PtrAdd v0 v3
  v5:void = Store v4 v1
  Ret
}
func @mkcap(ptr, i64) void {
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:ptr = GlobalAddr @keep
  v4:void = Store v3 v0
  Ret
}
func @use(ptr) i64 noinline {
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
}
func @f(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:void = Call @mk (ptr, i64) void v1 v0
  v4:i64 = Const [16]
  v5:void = Memcpy v2 v1 v4
  v6:i64 = Call @use (ptr) i64 v2
  v7:ptr = Alloca [16, 8]
  v8:ptr = Alloca [16, 8]
  v9:void = Call @mkcap (ptr, i64) void v7 v0
  v10:void = Memcpy v8 v7 v4
  v11:i64 = Call @use (ptr) i64 v8
  v12:i64 = Add v6 v11
  Ret v12
}`
	before := ir.MustParse(src)
	m := runPasses(t, src, "callslot")
	f := m.Func("f")
	if n := countOps(f, ir.OpMemcpy); n != 1 {
		t.Fatalf("want exactly the capturing call's copy to stay, got %d memcpys:\n%s", n, f)
	}
	sameBehaviour(t, before, m, "f", []uint64{5}, []uint64{^uint64(0)})
}

func TestPromote(t *testing.T) {
	src := `global @acc size=8 align=8
func @f(i64) i64 export {
b0:
  v0:i64 = Param [0]
  v1:ptr = GlobalAddr @acc
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v2 v8
  v5:i1 = ICmp [slt] v4 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Load v1
  v7:i64 = Add v6 v4
  v9:void = Store v1 v7
  v8:i64 = Add v4 v3
  Plain -> b1
b3: <- b1
  v10:i64 = Load v1
  Ret v10
}`
	before := ir.MustParse(src)
	m := optimized(t, src, 2)
	for _, b := range loopBlocks(m.Func("f")) {
		for _, v := range b.Values {
			if v.Op == ir.OpLoad || v.Op == ir.OpStore {
				t.Fatalf("memory access left in loop:\n%s", m)
			}
		}
	}
	sameBehaviour(t, before, m, "f", []uint64{0}, []uint64{1}, []uint64{10})
}
