package backend

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Differential tests: every scalar op is compiled in several operand forms
// (registers, immediates, folded loads, fused branches) and evaluated on
// many inputs; the results must match ir.Fold, the reference semantics.

type callCase struct {
	fn   string
	sig  *ir.Sig
	args []uint64 // canonical bits per parameter
	want uint64
	nan  bool
	desc string
}

type opTester struct {
	m     *mod
	fns   map[string]bool
	cases []callCase
}

func newOpTester() *opTester { return &opTester{m: newMod(), fns: map[string]bool{}} }

func constBits(b *ir.Block, t ir.Type, x uint64) *ir.Value {
	v := b.NewValue(ir.OpConst, t)
	switch t {
	case ir.F32:
		v.AuxFloat = float64(math.Float32frombits(uint32(x)))
	case ir.F64:
		v.AuxFloat = math.Float64frombits(x)
	default:
		v.AuxInt = ir.NormInt(t, int64(x))
	}
	return v
}

func isNaNBits(t ir.Type, x uint64) bool {
	switch t {
	case ir.F32:
		return math.IsNaN(float64(math.Float32frombits(uint32(x))))
	case ir.F64:
		return math.IsNaN(math.Float64frombits(x))
	}
	return false
}

// fn defines a function once; body builds the result in the entry block
// (or in further blocks) and returns the value to return.
func (o *opTester) fn(name string, params []ir.Type, rt ir.Type, body func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value)) *ir.Sig {
	sig := &ir.Sig{Params: params, Ret: rt}
	if o.fns[name] {
		return sig
	}
	o.fns[name] = true
	f := o.m.NewFunc(name, params, rt)
	f.NoInline = true
	b, r := body(f, f.Entry(), f.ParamValues)
	if b != nil {
		ret(b, r)
	}
	return sig
}

func (o *opTester) add(name string, sig *ir.Sig, args []uint64, want uint64, desc string) {
	o.cases = append(o.cases, callCase{fn: name, sig: sig, args: args, want: ir.Mask(sig.Ret, want), nan: isNaNBits(sig.Ret, want), desc: desc})
}

func (o *opTester) run(t *testing.T) {
	t.Helper()
	m := o.m
	// driver functions of 150 calls each
	const chunk = 150
	var drivers []string
	for start := 0; start < len(o.cases); start += chunk {
		end := start + chunk
		if end > len(o.cases) {
			end = len(o.cases)
		}
		name := fmt.Sprintf("driver%d", len(drivers))
		drivers = append(drivers, name)
		f := m.NewFunc(name, nil, ir.Void)
		b := f.Entry()
		for _, c := range o.cases[start:end] {
			var args []*ir.Value
			for i, p := range c.sig.Params {
				args = append(args, constBits(b, p, c.args[i]))
			}
			r := call(b, c.fn, c.sig, args...)
			var bits *ir.Value
			switch c.sig.Ret {
			case ir.F32:
				bits = op(b, ir.OpZExt, ir.I64, op(b, ir.OpBitcast, ir.I32, r))
			case ir.F64:
				bits = op(b, ir.OpBitcast, ir.I64, r)
			case ir.I64, ir.Ptr:
				bits = r
			default:
				bits = op(b, ir.OpZExt, ir.I64, r)
			}
			m.callPrintf(b, "%lx\n", bits)
		}
		ret(b, nil)
	}
	_, b := m.cmain()
	for _, d := range drivers {
		call(b, d, &ir.Sig{Ret: ir.Void})
	}
	ret(b, ci(b, ir.I32, 0))
	out, code := run(t, m.Module)
	if code != 0 {
		t.Fatalf("exit code %d", code)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	if len(lines) != len(o.cases) {
		t.Fatalf("got %d lines, want %d", len(lines), len(o.cases))
	}
	bad := 0
	for i, c := range o.cases {
		got, err := strconv.ParseUint(lines[i], 16, 64)
		if err != nil {
			t.Fatalf("bad output line %q", lines[i])
		}
		ok := got == c.want
		if c.nan {
			ok = isNaNBits(c.sig.Ret, got)
		}
		if !ok {
			bad++
			if bad < 30 {
				t.Errorf("%s %s%v: got %#x want %#x", c.fn, c.desc, c.args, got, c.want)
			}
		}
	}
	if bad > 0 {
		t.Fatalf("%d of %d cases failed", bad, len(o.cases))
	}
	t.Logf("%d cases passed", len(o.cases))
}

var intTypes = []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64}

func intVectors(t ir.Type) []uint64 {
	vs := []int64{0, 1, -1, 2, 3, 5, 7, -7, 8, 10, 13, 100, -100, 127, -128, 255, 1000, -1000, 0x5555, 0x12345678, -0x12345678,
		0x7fffffff, -0x80000000, 0x123456789abcdef, -0x7edcba9876543210, math.MaxInt64, math.MinInt64, 63, 64, 65, 31, 32, 33, 15, 16, 17}
	var r []uint64
	seen := map[uint64]bool{}
	for _, v := range vs {
		x := ir.Mask(t, uint64(v))
		if !seen[x] {
			seen[x] = true
			r = append(r, x)
		}
	}
	return r
}

var binOps = []ir.Op{ir.OpAdd, ir.OpSub, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpShl, ir.OpLShr, ir.OpAShr,
	ir.OpSDiv, ir.OpUDiv, ir.OpSRem, ir.OpURem}

var constOperands = []int64{0, 1, 2, 3, 5, 7, 8, 9, 10, 12, 13, 16, 31, 32, 33, 63, 64, 100, 1000, -1, -2, -3, -7, -8, -16, -1000,
	0x7fffffff, -0x80000000, 0x12345678, 0x123456789, 0xff, 0xffff, 0xffffffff, 641, 1 << 40, -(1 << 40), math.MinInt64}

func TestIntBinOps(t *testing.T) {
	o := newOpTester()
	for _, ty := range intTypes {
		ty := ty
		vec := intVectors(ty)
		for _, opc := range binOps {
			opc := opc
			// register operands
			name := fmt.Sprintf("%s_%s", opc, ty)
			sig := o.fn(name, []ir.Type{ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ty, p[0], p[1])
			})
			// operands loaded from memory (load folding)
			mname := fmt.Sprintf("%s_%s_mem", opc, ty)
			msig := o.fn(mname, []ir.Type{ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				s := alloca(b, 16, 8)
				op(b, ir.OpStore, ir.Void, s, p[0])
				s8 := op(b, ir.OpPtrAdd, ir.Ptr, s, ci(b, ir.I64, 8))
				op(b, ir.OpStore, ir.Void, s8, p[1])
				x := op(b, ir.OpLoad, ty, s)
				y := op(b, ir.OpLoad, ty, s8)
				return b, op(b, opc, ty, x, y)
			})
			for _, x := range vec {
				for _, y := range vec {
					want, ok := ir.Fold(opc, ty, ty, 0, []uint64{x, y})
					if !ok {
						continue
					}
					o.add(name, sig, []uint64{x, y}, want, "")
					if (x+y)%3 == 0 {
						o.add(mname, msig, []uint64{x, y}, want, "")
					}
				}
			}
			// constant right / left operands
			for ci_, c := range constOperands {
				c := c
				cb := ir.Mask(ty, uint64(c))
				cname := fmt.Sprintf("%s_%s_c%d", opc, ty, ci_)
				csig := o.fn(cname, []ir.Type{ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					return b, op(b, opc, ty, p[0], constBits(b, ty, cb))
				})
				lname := fmt.Sprintf("%s_%s_lc%d", opc, ty, ci_)
				lsig := o.fn(lname, []ir.Type{ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					return b, op(b, opc, ty, constBits(b, ty, cb), p[0])
				})
				for _, x := range vec {
					if want, ok := ir.Fold(opc, ty, ty, 0, []uint64{x, cb}); ok {
						o.add(cname, csig, []uint64{x}, want, fmt.Sprintf("c=%d ", c))
					}
					if want, ok := ir.Fold(opc, ty, ty, 0, []uint64{cb, x}); ok && ci_%3 == 0 {
						o.add(lname, lsig, []uint64{x}, want, fmt.Sprintf("lc=%d ", c))
					}
				}
			}
		}
		for _, opc := range []ir.Op{ir.OpNeg, ir.OpNot} {
			opc := opc
			name := fmt.Sprintf("%s_%s", opc, ty)
			sig := o.fn(name, []ir.Type{ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ty, p[0])
			})
			for _, x := range vec {
				want, _ := ir.Fold(opc, ty, ty, 0, []uint64{x})
				o.add(name, sig, []uint64{x}, want, "")
			}
		}
	}
	// I1 logic
	for _, opc := range []ir.Op{ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpAdd, ir.OpMul} {
		opc := opc
		name := fmt.Sprintf("%s_i1", opc)
		sig := o.fn(name, []ir.Type{ir.I1, ir.I1}, ir.I1, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			return b, op(b, opc, ir.I1, p[0], p[1])
		})
		for x := uint64(0); x < 2; x++ {
			for y := uint64(0); y < 2; y++ {
				want, _ := ir.Fold(opc, ir.I1, ir.I1, 0, []uint64{x, y})
				o.add(name, sig, []uint64{x, y}, want, "")
			}
		}
	}
	notSig := o.fn("not_i1", []ir.Type{ir.I1}, ir.I1, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
		return b, op(b, ir.OpNot, ir.I1, p[0])
	})
	o.add("not_i1", notSig, []uint64{0}, 1, "")
	o.add("not_i1", notSig, []uint64{1}, 0, "")
	o.run(t)
}

var intPreds = []ir.Pred{ir.PredEQ, ir.PredNE, ir.PredSLT, ir.PredSLE, ir.PredSGT, ir.PredSGE, ir.PredULT, ir.PredULE, ir.PredUGT, ir.PredUGE}

func TestIntCompares(t *testing.T) {
	o := newOpTester()
	for _, ty := range append([]ir.Type{ir.I1}, intTypes...) {
		ty := ty
		vec := intVectors(ty)
		if ty == ir.I1 {
			vec = []uint64{0, 1}
		}
		for _, p := range intPreds {
			p := p
			name := fmt.Sprintf("icmp_%s_%s", p, ty)
			sig := o.fn(name, []ir.Type{ty, ty}, ir.I1, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				return b, icmp(b, p, a[0], a[1])
			})
			// fused branch
			bname := fmt.Sprintf("icmpbr_%s_%s", p, ty)
			bsig := o.fn(bname, []ir.Type{ty, ty}, ir.I32, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				tb, fb := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
				br(b, icmp(b, p, a[0], a[1]), tb, fb)
				ret(tb, ci(tb, ir.I32, 1))
				ret(fb, ci(fb, ir.I32, 0))
				return nil, nil
			})
			// select on compare (cmov)
			sname := fmt.Sprintf("icmpsel_%s_%s", p, ty)
			ssig := o.fn(sname, []ir.Type{ty, ty}, ir.I64, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, ir.OpSelect, ir.I64, icmp(b, p, a[0], a[1]), ci(b, ir.I64, 0x1111), ci(b, ir.I64, 0x2222))
			})
			// compare with memory operand
			mname := fmt.Sprintf("icmpmem_%s_%s", p, ty)
			msig := o.fn(mname, []ir.Type{ty, ty}, ir.I32, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				s := alloca(b, 8, 8)
				op(b, ir.OpStore, ir.Void, s, a[1])
				x := op(b, ir.OpLoad, ty, s)
				tb, fb := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
				br(b, icmp(b, p, a[0], x), tb, fb)
				ret(tb, ci(tb, ir.I32, 1))
				ret(fb, ci(fb, ir.I32, 0))
				return nil, nil
			})
			for _, x := range vec {
				for _, y := range vec {
					want, _ := ir.Fold(ir.OpICmp, ir.I1, ty, int64(p), []uint64{x, y})
					o.add(name, sig, []uint64{x, y}, want, "")
					o.add(bname, bsig, []uint64{x, y}, want, "")
					o.add(sname, ssig, []uint64{x, y}, map[uint64]uint64{1: 0x1111, 0: 0x2222}[want], "")
					o.add(mname, msig, []uint64{x, y}, want, "")
				}
			}
			if ty == ir.I1 {
				continue
			}
			for ci_, c := range []int64{0, 1, -1, 100, -100, 0x7fffffff, 0x12345678, 1 << 40, math.MinInt64} {
				c := ir.Mask(ty, uint64(c))
				cname := fmt.Sprintf("icmpc_%s_%s_%d", p, ty, ci_)
				csig := o.fn(cname, []ir.Type{ty}, ir.I32, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
					tb, fb := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
					br(b, icmp(b, p, a[0], constBits(b, ty, c)), tb, fb)
					ret(tb, ci(tb, ir.I32, 1))
					ret(fb, ci(fb, ir.I32, 0))
					return nil, nil
				})
				lname := fmt.Sprintf("icmplc_%s_%s_%d", p, ty, ci_)
				lsig := o.fn(lname, []ir.Type{ty}, ir.I1, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
					return b, icmp(b, p, constBits(b, ty, c), a[0])
				})
				for _, x := range vec {
					want, _ := ir.Fold(ir.OpICmp, ir.I1, ty, int64(p), []uint64{x, c})
					o.add(cname, csig, []uint64{x}, want, "")
					want, _ = ir.Fold(ir.OpICmp, ir.I1, ty, int64(p), []uint64{c, x})
					o.add(lname, lsig, []uint64{x}, want, "")
				}
			}
		}
	}
	o.run(t)
}

func TestConversions(t *testing.T) {
	o := newOpTester()
	all := []ir.Type{ir.I1, ir.I8, ir.I16, ir.I32, ir.I64}
	for _, from := range all {
		for _, to := range all {
			from, to := from, to
			var ops []ir.Op
			switch {
			case from.Size() < to.Size() || (from == ir.I1 && to != ir.I1):
				ops = []ir.Op{ir.OpSExt, ir.OpZExt}
			case from.Size() > to.Size() || (to == ir.I1 && from != ir.I1):
				ops = []ir.Op{ir.OpTrunc}
			}
			for _, opc := range ops {
				opc := opc
				name := fmt.Sprintf("%s_%s_%s", opc, from, to)
				sig := o.fn(name, []ir.Type{from}, to, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					return b, op(b, opc, to, p[0])
				})
				mname := name + "_mem"
				msig := o.fn(mname, []ir.Type{from}, to, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					s := alloca(b, 8, 8)
					op(b, ir.OpStore, ir.Void, s, p[0])
					return b, op(b, opc, to, op(b, ir.OpLoad, from, s))
				})
				vec := intVectors(from)
				if from == ir.I1 {
					vec = []uint64{0, 1}
				}
				for _, x := range vec {
					want, _ := ir.Fold(opc, to, from, 0, []uint64{x})
					o.add(name, sig, []uint64{x}, want, "")
					o.add(mname, msig, []uint64{x}, want, "")
				}
			}
		}
	}
	// int <-> float
	fvec := func(ft ir.Type) []uint64 {
		vals := []float64{0, -0.0, 1, -1, 0.5, -0.5, 1.5, -1.5, 2.5, 100.75, -100.75, 3e9, -3e9, 1e18, 9.3e18, 1.8e19, 123456789.123,
			math.Inf(1), math.Inf(-1), math.NaN(), 1e-300, 3.4e38, 1e-45, 16777217}
		var r []uint64
		for _, v := range vals {
			if ft == ir.F32 {
				r = append(r, uint64(math.Float32bits(float32(v))))
			} else {
				r = append(r, math.Float64bits(v))
			}
		}
		return r
	}
	for _, it := range all {
		for _, ft := range []ir.Type{ir.F32, ir.F64} {
			it, ft := it, ft
			for _, opc := range []ir.Op{ir.OpSIToFP, ir.OpUIToFP} {
				opc := opc
				name := fmt.Sprintf("%s_%s_%s", opc, it, ft)
				sig := o.fn(name, []ir.Type{it}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					return b, op(b, opc, ft, p[0])
				})
				vec := intVectors(it)
				if it == ir.I1 {
					vec = []uint64{0, 1}
				}
				vec = append(vec, ir.Mask(it, 0x8000000000000001), ir.Mask(it, 0xfffffffffffff801), ir.Mask(it, 0xffffffffffffffff), ir.Mask(it, 0x8000000000000400))
				for _, x := range vec {
					want, _ := ir.Fold(opc, ft, it, 0, []uint64{x})
					o.add(name, sig, []uint64{x}, want, "")
				}
			}
			for _, opc := range []ir.Op{ir.OpFPToSI, ir.OpFPToUI} {
				opc := opc
				name := fmt.Sprintf("%s_%s_%s", opc, ft, it)
				sig := o.fn(name, []ir.Type{ft}, it, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					return b, op(b, opc, it, p[0])
				})
				for _, x := range fvec(ft) {
					if want, ok := ir.Fold(opc, it, ft, 0, []uint64{x}); ok {
						o.add(name, sig, []uint64{x}, want, "")
					}
				}
			}
		}
	}
	for _, pair := range [][2]ir.Type{{ir.F32, ir.F64}, {ir.F64, ir.F32}} {
		from, to := pair[0], pair[1]
		opc := ir.OpFPExt
		if from == ir.F64 {
			opc = ir.OpFPTrunc
		}
		name := fmt.Sprintf("%s_%s", opc, from)
		sig := o.fn(name, []ir.Type{from}, to, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			return b, op(b, opc, to, p[0])
		})
		for _, x := range fvec(from) {
			want, _ := ir.Fold(opc, to, from, 0, []uint64{x})
			o.add(name, sig, []uint64{x}, want, "")
		}
	}
	for _, pair := range [][2]ir.Type{{ir.F32, ir.I32}, {ir.I32, ir.F32}, {ir.F64, ir.I64}, {ir.I64, ir.F64}, {ir.Ptr, ir.I64}, {ir.I64, ir.Ptr}} {
		from, to := pair[0], pair[1]
		name := fmt.Sprintf("bitcast_%s_%s", from, to)
		sig := o.fn(name, []ir.Type{from}, to, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			return b, op(b, ir.OpBitcast, to, p[0])
		})
		for _, x := range []uint64{0, 1, 0x3f800000, 0x7fc00000, 0xbff0000000000000, 0x123456789} {
			x = ir.Mask(from, x)
			o.add(name, sig, []uint64{x}, ir.Mask(to, x), "")
		}
	}
	o.run(t)
}

func TestFloatOps(t *testing.T) {
	o := newOpTester()
	vals := []float64{0, math.Copysign(0, -1), 1, -1, 0.5, 2, 3, -3.25, 1e10, -1e-10, 123.456, math.Inf(1), math.Inf(-1), math.NaN(), 1e300, 1e-300}
	for _, ft := range []ir.Type{ir.F32, ir.F64} {
		ft := ft
		var vec []uint64
		for _, v := range vals {
			if ft == ir.F32 {
				vec = append(vec, uint64(math.Float32bits(float32(v))))
			} else {
				vec = append(vec, math.Float64bits(v))
			}
		}
		for _, opc := range []ir.Op{ir.OpFAdd, ir.OpFSub, ir.OpFMul, ir.OpFDiv, ir.OpFMin, ir.OpFMax} {
			opc := opc
			name := fmt.Sprintf("%s_%s", opc, ft)
			sig := o.fn(name, []ir.Type{ft, ft}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ft, p[0], p[1])
			})
			mname := name + "_mem"
			msig := o.fn(mname, []ir.Type{ft, ft}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				s := alloca(b, 8, 8)
				op(b, ir.OpStore, ir.Void, s, p[1])
				return b, op(b, opc, ft, p[0], op(b, ir.OpLoad, ft, s))
			})
			cname := name + "_c"
			csig := o.fn(cname, []ir.Type{ft}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ft, p[0], cf(b, ft, 2.5))
			})
			lname := name + "_lc"
			lsig := o.fn(lname, []ir.Type{ft}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ft, cf(b, ft, -0.75), p[0])
			})
			c25 := ir.ConstBits(cf(newMod().NewFunc("x", nil, ir.Void).Entry(), ft, 2.5))
			cm75 := ir.ConstBits(cf(newMod().NewFunc("x", nil, ir.Void).Entry(), ft, -0.75))
			for _, x := range vec {
				for _, y := range vec {
					want, _ := ir.Fold(opc, ft, ft, 0, []uint64{x, y})
					if (opc == ir.OpFMin || opc == ir.OpFMax) && isZero(ft, x) && isZero(ft, y) {
						continue // sign of zero unspecified
					}
					o.add(name, sig, []uint64{x, y}, want, "")
					o.add(mname, msig, []uint64{x, y}, want, "")
				}
				want, _ := ir.Fold(opc, ft, ft, 0, []uint64{x, c25})
				o.add(cname, csig, []uint64{x}, want, "")
				want, _ = ir.Fold(opc, ft, ft, 0, []uint64{cm75, x})
				o.add(lname, lsig, []uint64{x}, want, "")
			}
		}
		for _, opc := range []ir.Op{ir.OpFNeg, ir.OpFAbs, ir.OpFSqrt} {
			opc := opc
			name := fmt.Sprintf("%s_%s", opc, ft)
			sig := o.fn(name, []ir.Type{ft}, ft, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, opc, ft, p[0])
			})
			for _, x := range vec {
				want, _ := ir.Fold(opc, ft, ft, 0, []uint64{x})
				o.add(name, sig, []uint64{x}, want, "")
			}
		}
		fpreds := []ir.Pred{ir.PredFEQ, ir.PredFNE, ir.PredFLT, ir.PredFLE, ir.PredFGT, ir.PredFGE, ir.PredFUNO, ir.PredFORD}
		for _, p := range fpreds {
			p := p
			name := fmt.Sprintf("fcmp_%s_%s", p, ft)
			sig := o.fn(name, []ir.Type{ft, ft}, ir.I1, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				return b, fcmp(b, p, a[0], a[1])
			})
			bname := fmt.Sprintf("fcmpbr_%s_%s", p, ft)
			bsig := o.fn(bname, []ir.Type{ft, ft}, ir.I32, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				tb, fb := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
				br(b, fcmp(b, p, a[0], a[1]), tb, fb)
				ret(tb, ci(tb, ir.I32, 1))
				ret(fb, ci(fb, ir.I32, 0))
				return nil, nil
			})
			// inverted layout: false successor placed first
			b2name := fmt.Sprintf("fcmpbr2_%s_%s", p, ft)
			b2sig := o.fn(b2name, []ir.Type{ft, ft}, ir.I32, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				tb, fb := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
				br(b, fcmp(b, p, a[0], a[1]), tb, fb)
				b.Likely = -1
				ret(tb, ci(tb, ir.I32, 1))
				ret(fb, ci(fb, ir.I32, 0))
				return nil, nil
			})
			sname := fmt.Sprintf("fcmpsel_%s_%s", p, ft)
			ssig := o.fn(sname, []ir.Type{ft, ft}, ir.I64, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, ir.OpSelect, ir.I64, fcmp(b, p, a[0], a[1]), ci(b, ir.I64, 0x1111), ci(b, ir.I64, 0x2222))
			})
			fsname := fmt.Sprintf("fcmpfsel_%s_%s", p, ft)
			fssig := o.fn(fsname, []ir.Type{ft, ft}, ft, func(f *ir.Func, b *ir.Block, a []*ir.Value) (*ir.Block, *ir.Value) {
				return b, op(b, ir.OpSelect, ft, fcmp(b, p, a[0], a[1]), a[0], a[1])
			})
			for _, x := range vec {
				for _, y := range vec {
					want, _ := ir.Fold(ir.OpFCmp, ir.I1, ft, int64(p), []uint64{x, y})
					o.add(name, sig, []uint64{x, y}, want, "")
					o.add(bname, bsig, []uint64{x, y}, want, "")
					o.add(b2name, b2sig, []uint64{x, y}, want, "")
					o.add(sname, ssig, []uint64{x, y}, map[uint64]uint64{1: 0x1111, 0: 0x2222}[want], "")
					sel := y
					if want == 1 {
						sel = x
					}
					o.add(fsname, fssig, []uint64{x, y}, sel, "")
				}
			}
		}
	}
	o.run(t)
}

func isZero(t ir.Type, x uint64) bool {
	if t == ir.F32 {
		return x&0x7fffffff == 0
	}
	return x&^(1<<63) == 0
}

func TestSelectForms(t *testing.T) {
	o := newOpTester()
	for _, ty := range []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64, ir.F32, ir.F64} {
		ty := ty
		// select on an i1 parameter
		name := fmt.Sprintf("selp_%s", ty)
		sig := o.fn(name, []ir.Type{ir.I1, ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			return b, op(b, ir.OpSelect, ty, p[0], p[1], p[2])
		})
		var a, c uint64 = 0x41, 0x5a
		if ty == ir.F32 {
			a, c = uint64(math.Float32bits(1.5)), uint64(math.Float32bits(-7))
		} else if ty == ir.F64 {
			a, c = math.Float64bits(1.5), math.Float64bits(-7)
		}
		o.add(name, sig, []uint64{1, a, c}, a, "")
		o.add(name, sig, []uint64{0, a, c}, c, "")
		// select on an int compare whose result is used twice
		name2 := fmt.Sprintf("sel2_%s", ty)
		sig2 := o.fn(name2, []ir.Type{ir.I64, ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			cnd := icmp(b, ir.PredSGT, p[0], ci(b, ir.I64, 10))
			s1 := op(b, ir.OpSelect, ty, cnd, p[1], p[2])
			s2 := op(b, ir.OpSelect, ty, cnd, p[2], p[1])
			if ty.IsFloat() {
				return b, op(b, ir.OpFSub, ty, s1, s2)
			}
			return b, op(b, ir.OpSub, ty, s1, s2)
		})
		var want1, want0 uint64
		if ty.IsFloat() {
			want1, _ = ir.Fold(ir.OpFSub, ty, ty, 0, []uint64{a, c})
			want0, _ = ir.Fold(ir.OpFSub, ty, ty, 0, []uint64{c, a})
		} else {
			want1, _ = ir.Fold(ir.OpSub, ty, ty, 0, []uint64{a, c})
			want0, _ = ir.Fold(ir.OpSub, ty, ty, 0, []uint64{c, a})
		}
		o.add(name2, sig2, []uint64{11, a, c}, want1, "")
		o.add(name2, sig2, []uint64{10, a, c}, want0, "")
	}
	o.run(t)
}
