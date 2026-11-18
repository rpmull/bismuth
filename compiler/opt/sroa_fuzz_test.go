package opt

import (
	"math/rand"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestSROAMixedFuzz: random mixed-width, unaligned and overlapping
// accesses and copies on small allocas (the shape of packed / byte-swapped
// structs), checked with the interpreter before and after SROA+mem2reg and
// the full pipeline.
func TestSROAMixedFuzz(t *testing.T) {
	n := 3000
	if testing.Short() {
		n = 500
	}
	if *fuzzN > 0 {
		n = *fuzzN
	}
	types := []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64, ir.F32, ir.F64, ir.I1}
	for seed := int64(0); seed < int64(n); seed++ {
		r := rand.New(rand.NewSource(seed))
		m := &ir.Module{}
		f := m.NewFunc("f", []ir.Type{ir.I64, ir.I64}, ir.I64)
		f.Linkage = ir.LinkExport
		b := f.Entry()
		var allocs []*ir.Value
		for k := r.Intn(2) + 1; k > 0; k-- {
			a := b.NewValue(ir.OpAlloca, ir.Ptr)
			a.AuxInt = 16
			a.Aux2 = []int64{1, 2, 4, 8}[r.Intn(4)]
			allocs = append(allocs, a)
			b.NewValue(ir.OpMemset, ir.Void, a, f.ConstInt(ir.I8, int64(r.Intn(3))), f.ConstInt(ir.I64, 16))
		}
		ptr := func(a *ir.Value, off int64) *ir.Value {
			if off == 0 {
				return a
			}
			return b.NewValue(ir.OpPtrAdd, ir.Ptr, a, f.ConstInt(ir.I64, off))
		}
		acc := f.ConstInt(ir.I64, 0)
		for k := r.Intn(12) + 2; k > 0; k-- {
			a := allocs[r.Intn(len(allocs))]
			t := types[r.Intn(len(types))]
			off := int64(r.Intn(int(16 - t.Size() + 1)))
			switch r.Intn(5) {
			case 0, 1: // store
				src := f.ParamValues[r.Intn(2)]
				if r.Intn(3) == 0 {
					src = b.NewValue(ir.OpMul, ir.I64, src, f.ConstInt(ir.I64, r.Int63()))
				}
				var x *ir.Value
				switch {
				case t == ir.I64:
					x = src
				case t == ir.F64:
					x = b.NewValue(ir.OpSIToFP, ir.F64, src)
				case t == ir.F32:
					x = b.NewValue(ir.OpSIToFP, ir.F32, src)
				default:
					x = b.NewValue(ir.OpTrunc, t, src)
				}
				b.NewValue(ir.OpStore, ir.Void, ptr(a, off), x)
			case 2, 3: // load
				if t == ir.I1 {
					t = ir.I8 // an i1 load of an arbitrary byte is undef
				}
				ld := b.NewValue(ir.OpLoad, t, ptr(a, off))
				var x *ir.Value
				switch {
				case t == ir.I64:
					x = ld
				case t.IsFloat():
					x = b.NewValue(ir.OpZExt, ir.I64, b.NewValue(ir.OpBitcast, intOfSize(t.Size()), ld))
				default:
					x = b.NewValue(ir.OpZExt, ir.I64, ld)
				}
				acc = b.NewValue(ir.OpXor, ir.I64, b.NewValue(ir.OpMul, ir.I64, acc, f.ConstInt(ir.I64, 31)), x)
			default: // copy
				d := allocs[r.Intn(len(allocs))]
				n := int64(r.Intn(8) + 1)
				so, do := int64(r.Intn(int(16-n+1))), int64(r.Intn(int(16-n+1)))
				if d == a && so < do+n && do < so+n {
					continue
				}
				b.NewValue(ir.OpMemcpy, ir.Void, ptr(d, do), ptr(a, so), f.ConstInt(ir.I64, n))
			}
		}
		// final read of every byte so all state is observed
		for _, a := range allocs {
			for off := int64(0); off < 16; off += 8 {
				acc = b.NewValue(ir.OpXor, ir.I64, b.NewValue(ir.OpMul, ir.I64, acc, f.ConstInt(ir.I64, 7)), b.NewValue(ir.OpLoad, ir.I64, ptr(a, off)))
			}
		}
		b.Kind = ir.BlockRet
		b.SetControl(acc)
		if err := m.Verify(); err != nil {
			t.Fatal(err)
		}
		inputs := [][]uint64{{0x0102030405060708, 0xfffe_fdfc_fbfa_f9f8}, {7, 0}}
		check := func(what string, m2 *ir.Module) {
			for _, in := range inputs {
				r0, _, e0 := m.Interp("f", in...)
				r1, _, e1 := m2.Interp("f", in...)
				if e0 != nil {
					t.Fatalf("seed %d: original fails: %v\n%s", seed, e0, m)
				}
				if e1 != nil || r0 != r1 {
					t.Fatalf("seed %d %s: %#x vs %#x (%v)\n--- original\n%s\n--- after\n%s", seed, what, r0, r1, e1, m, m2)
				}
			}
		}
		m2 := m.Clone()
		SROA(m2.Funcs[0])
		if err := m2.Verify(); err != nil {
			t.Fatalf("seed %d: %v", seed, err)
		}
		check("sroa", m2)
		for level := 1; level <= 3; level++ {
			m3 := m.Clone()
			if err := OptimizeWith(&Ctx{M: m3, Verify: true}, level); err != nil {
				t.Fatal(err)
			}
			check("O"+string(rune('0'+level)), m3)
		}
	}
}
