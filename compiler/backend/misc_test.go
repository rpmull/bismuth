package backend

import (
	"fmt"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// switchFn builds f(x T) i64 = switch x { case vals[i]: return i*10+1 ... default: return -1 }
func switchFn(m *mod, name string, ty ir.Type, vals []int64, withPhi bool) {
	f := m.NewFunc(name, []ir.Type{ty}, ir.I64)
	b := f.Entry()
	b.Kind = ir.BlockSwitch
	b.SetControl(f.ParamValues[0])
	b.SwitchVals = vals
	if withPhi {
		join := f.NewBlock(ir.BlockRet)
		var ins []*ir.Value
		for i := range vals {
			c := f.NewBlock(ir.BlockPlain)
			b.AddEdge(c)
			jump(c, join)
			ins = append(ins, ci(c, ir.I64, int64(i*10+1)))
		}
		d := f.NewBlock(ir.BlockPlain)
		b.AddEdge(d)
		jump(d, join)
		ins = append(ins, ci(d, ir.I64, -1))
		p := phi(join, ir.I64, ins...)
		ret(join, p)
		return
	}
	for i := range vals {
		c := f.NewBlock(ir.BlockRet)
		b.AddEdge(c)
		ret(c, ci(c, ir.I64, int64(i*10+1)))
	}
	d := f.NewBlock(ir.BlockRet)
	b.AddEdge(d)
	ret(d, ci(d, ir.I64, -1))
}

func TestSwitch(t *testing.T) {
	o := newOpTester()
	type sw struct {
		ty   ir.Type
		vals []int64
	}
	sws := []sw{
		{ir.I64, []int64{3}},
		{ir.I64, []int64{1, 5, 9}},
		{ir.I32, []int64{0, 1, 2, 3, 4, 5, 6, 7, 8, 9}},                        // jump table
		{ir.I32, []int64{-5, -3, -1, 0, 2, 4, 6}},                              // table with negatives
		{ir.I8, []int64{-128, -100, -1, 0, 1, 50, 100, 127}},                   // sparse i8
		{ir.I8, []int64{-3, -2, -1, 0, 1, 2}},                                  // dense i8 negatives
		{ir.I64, []int64{1, 100, 1000, 10000, 100000, 1 << 40, -(1 << 40), 7}}, // binary search, big values
		{ir.I16, []int64{10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120}},   // sparse-ish
		{ir.I64, []int64{1 << 50, 1<<50 + 1, 1<<50 + 2, 1<<50 + 3, 1<<50 + 5}}, // table far from zero
	}
	for i, s := range sws {
		for _, withPhi := range []bool{false, true} {
			name := fmt.Sprintf("sw%d_%v", i, withPhi)
			switchFn(o.m, name, s.ty, s.vals, withPhi)
			sig := &ir.Sig{Params: []ir.Type{s.ty}, Ret: ir.I64}
			probe := map[int64]bool{}
			for _, v := range s.vals {
				for d := int64(-2); d <= 2; d++ {
					probe[ir.NormInt(s.ty, v+d)] = true
				}
			}
			probe[0] = true
			probe[ir.NormInt(s.ty, 1<<62)] = true
			for x := range probe {
				want := int64(-1)
				for j, v := range s.vals {
					if ir.NormInt(s.ty, v) == x {
						want = int64(j*10 + 1)
						break
					}
				}
				o.add(name, sig, []uint64{ir.Mask(s.ty, uint64(x))}, uint64(want), "")
			}
		}
	}
	o.run(t)
}

// Struct copies through allocas with memcpy/memmove/memset, small and large.
func TestMemoryOps(t *testing.T) {
	m := newMod()
	mf, b := m.cmain()
	for _, n := range []int64{1, 3, 7, 8, 12, 16, 24, 31, 33, 64, 100, 128, 129, 1000} {
		src := alloca(mf.Entry(), n+16, 8)
		dst := alloca(mf.Entry(), n+16, 8)
		// fill src with i*7+n, dst with 0xEE via memset
		op(b, ir.OpMemset, ir.Void, dst, ci(b, ir.I8, 0xEE), ci(b, ir.I64, n+16))
		for i := int64(0); i < n+16; i++ {
			p := op(b, ir.OpPtrAdd, ir.Ptr, src, ci(b, ir.I64, i))
			op(b, ir.OpStore, ir.Void, p, ci(b, ir.I8, i*7+n))
		}
		op(b, ir.OpMemcpy, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, dst, ci(b, ir.I64, 1)), src, ci(b, ir.I64, n))
		// checksum dst: sum of bytes * (index+1)
		sum := ci(b, ir.I64, 0)
		for i := int64(0); i < n+16; i++ {
			p := op(b, ir.OpPtrAdd, ir.Ptr, dst, ci(b, ir.I64, i))
			x := op(b, ir.OpZExt, ir.I64, op(b, ir.OpLoad, ir.I8, p))
			sum = op(b, ir.OpAdd, ir.I64, sum, op(b, ir.OpMul, ir.I64, x, ci(b, ir.I64, i+1)))
		}
		// memmove overlapping within src (shift by 3)
		op(b, ir.OpMemmove, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, src, ci(b, ir.I64, 3)), src, ci(b, ir.I64, n))
		sum2 := ci(b, ir.I64, 0)
		for i := int64(0); i < n+3; i++ {
			p := op(b, ir.OpPtrAdd, ir.Ptr, src, ci(b, ir.I64, i))
			x := op(b, ir.OpZExt, ir.I64, op(b, ir.OpLoad, ir.I8, p))
			sum2 = op(b, ir.OpAdd, ir.I64, sum2, op(b, ir.OpMul, ir.I64, x, ci(b, ir.I64, i+1)))
		}
		// memset with a runtime byte
		byteV := op(b, ir.OpTrunc, ir.I8, op(b, ir.OpAdd, ir.I64, sum, ci(b, ir.I64, 0)))
		op(b, ir.OpMemset, ir.Void, dst, byteV, ci(b, ir.I64, n))
		last := op(b, ir.OpZExt, ir.I64, op(b, ir.OpLoad, ir.I8, op(b, ir.OpPtrAdd, ir.Ptr, dst, ci(b, ir.I64, n-1))))
		after := op(b, ir.OpZExt, ir.I64, op(b, ir.OpLoad, ir.I8, op(b, ir.OpPtrAdd, ir.Ptr, dst, ci(b, ir.I64, n))))
		m.callPrintf(b, "%ld %ld %ld %ld %ld\n", ci(b, ir.I64, n), sum, sum2, last, after)
	}
	ret(b, ci(b, ir.I32, 0))
	// expected
	var want strings.Builder
	for _, n := range []int64{1, 3, 7, 8, 12, 16, 24, 31, 33, 64, 100, 128, 129, 1000} {
		src := make([]byte, n+16)
		dst := make([]byte, n+16)
		for i := range dst {
			dst[i] = 0xEE
		}
		for i := range src {
			src[i] = byte(int64(i)*7 + n)
		}
		copy(dst[1:1+n], src[:n])
		var sum int64
		for i, x := range dst {
			sum += int64(x) * int64(i+1)
		}
		copy(src[3:3+n], append([]byte{}, src[:n]...))
		var sum2 int64
		for i := int64(0); i < n+3; i++ {
			sum2 += int64(src[i]) * (i + 1)
		}
		bv := byte(sum)
		for i := int64(0); i < n; i++ {
			dst[i] = bv
		}
		fmt.Fprintf(&want, "%d %d %d %d %d\n", n, sum, sum2, dst[n-1], dst[n])
	}
	expect(t, m.Module, want.String(), 0)
}

// Globals: data with relocations (pointer tables), bss counters, read-only
// tables, imported data (stderr), function pointer tables in data.
func TestGlobalsAndFuncPtrs(t *testing.T) {
	m := newMod()
	m.printf()
	unary := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
	for i, k := range []int64{2, 3, 5} {
		f := m.NewFunc(fmt.Sprintf("mul%d", i), []ir.Type{ir.I64}, ir.I64)
		b := f.Entry()
		ret(b, op(b, ir.OpMul, ir.I64, f.ParamValues[0], ci(b, ir.I64, k)))
	}
	s1, s2 := m.str("alpha"), m.str("beta")
	// table of {fnptr, strptr} pairs (relro), plus a writable pointer
	m.Globals = append(m.Globals,
		&ir.Global{Name: "table", Size: 48, Align: 8, ReadOnly: true, Data: make([]byte, 48), Relocs: []ir.Reloc{
			{Off: 0, Sym: "mul0"}, {Off: 8, Sym: s1}, {Off: 16, Sym: "mul1"}, {Off: 24, Sym: s2, Addend: 1}, {Off: 32, Sym: "mul2"}, {Off: 40, Sym: s1, Addend: 2},
		}},
		&ir.Global{Name: "wptr", Size: 8, Align: 8, Data: make([]byte, 8), Relocs: []ir.Reloc{{Off: 0, Sym: "counter"}}},
		&ir.Global{Name: "counter", Size: 8, Align: 8},
		&ir.Global{Name: "arr", Size: 80, Align: 16},
		&ir.Global{Name: "init", Size: 16, Align: 8, Data: []byte{1, 0, 0, 0, 0, 0, 0, 0, 2}},
		&ir.Global{Name: "stderr", Linkage: ir.LinkImport, Size: 8},
		&ir.Global{Name: "putsptr", Size: 8, Align: 8, ReadOnly: true, Data: make([]byte, 8), Relocs: []ir.Reloc{{Off: 0, Sym: "puts"}}},
	)
	putsSig := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true}
	m.Import("puts", putsSig, "")
	fputsSig := &ir.Sig{Params: []ir.Type{ir.Ptr, ir.Ptr}, Ret: ir.I32, CABI: true}
	m.Import("fputs", fputsSig, "")
	fflushSig := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true}
	m.Import("fflush", fflushSig, "")

	f, b := m.cmain()
	// loop over table entries
	h := f.NewBlock(ir.BlockIf)
	body := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockRet)
	jump(b, h)
	i := phi(h, ir.I64, ci(b, ir.I64, 0))
	br(h, icmp(h, ir.PredSLT, i, ci(h, ir.I64, 3)), body, exit)
	base := op(body, ir.OpPtrAdd, ir.Ptr, gaddr(body, "table"), op(body, ir.OpShl, ir.I64, i, ci(body, ir.I64, 4)))
	fn := op(body, ir.OpLoad, ir.Ptr, base)
	sp := op(body, ir.OpLoad, ir.Ptr, op(body, ir.OpPtrAdd, ir.Ptr, base, ci(body, ir.I64, 8)))
	r := callInd(body, unary, fn, op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 10)))
	// counter += r through the writable pointer
	cp := op(body, ir.OpLoad, ir.Ptr, gaddr(body, "wptr"))
	op(body, ir.OpStore, ir.Void, cp, op(body, ir.OpAdd, ir.I64, op(body, ir.OpLoad, ir.I64, cp), r))
	// arr[i*2+1] = r (indexed store into bss)
	idx := op(body, ir.OpAdd, ir.I64, op(body, ir.OpShl, ir.I64, i, ci(body, ir.I64, 1)), ci(body, ir.I64, 1))
	op(body, ir.OpStore, ir.Void, op(body, ir.OpPtrAdd, ir.Ptr, gaddr(body, "arr"), op(body, ir.OpMul, ir.I64, idx, ci(body, ir.I64, 8))), r)
	call(body, "printf", printfSig, gaddr(body, m.str("%ld %s\n")), r, sp)
	ni := op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 1))
	jump(body, h)
	i.AddArg(ni)
	cnt := op(exit, ir.OpLoad, ir.I64, gaddr(exit, "counter"))
	a3 := op(exit, ir.OpLoad, ir.I64, op(exit, ir.OpPtrAdd, ir.Ptr, gaddr(exit, "arr"), ci(exit, ir.I64, 24)))
	in1 := op(exit, ir.OpLoad, ir.I64, op(exit, ir.OpPtrAdd, ir.Ptr, gaddr(exit, "init"), ci(exit, ir.I64, 8)))
	call(exit, "printf", printfSig, gaddr(exit, m.str("%ld %ld %ld\n")), cnt, a3, in1)
	// function pointer to an imported function, from code and from data
	pp := faddr(exit, "puts")
	callInd(exit, putsSig, pp, gaddr(exit, m.str("via fnptr")))
	callInd(exit, putsSig, op(exit, ir.OpLoad, ir.Ptr, gaddr(exit, "putsptr")), gaddr(exit, m.str("via data")))
	call(exit, "fflush", fflushSig, ci(exit, ir.Ptr, 0))
	call(exit, "fputs", fputsSig, gaddr(exit, m.str("")), op(exit, ir.OpLoad, ir.Ptr, gaddr(exit, "stderr")))
	ret(exit, op(exit, ir.OpTrunc, ir.I32, cnt))
	expect(t, m.Module, "20 alpha\n33 eta\n60 pha\n113 33 2\nvia fnptr\nvia data\n", 113)
}

// A C variadic call through a function pointer (an extern c fn type ending
// in `...`): printf's address loaded from memory, called with more float
// and integer arguments than there are argument registers. SysV needs AL
// set to the vector register count; AAPCS64 on Linux passes them as fixed
// ones. Runs for x86-64 and, where qemu-aarch64 is, arm64.
func TestVariadicCallInd(t *testing.T) {
	build := func() *ir.Module {
		m := newMod()
		m.printf()
		m.Globals = append(m.Globals, &ir.Global{Name: "pf", Size: 8, Align: 8, ReadOnly: true, Data: make([]byte, 8),
			Relocs: []ir.Reloc{{Off: 0, Sym: "printf"}}})
		_, b := m.cmain()
		fp := op(b, ir.OpLoad, ir.Ptr, gaddr(b, "pf"))
		format := "%d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %s\n"
		args := []*ir.Value{gaddr(b, m.str(format))}
		for i := 1; i <= 9; i++ {
			args = append(args, ci(b, ir.I32, int64(i)), cf(b, ir.F64, float64(i)+0.5))
		}
		args = append(args, gaddr(b, m.str("end")))
		callInd(b, printfSig, fp, args...)
		ret(b, ci(b, ir.I32, 0))
		return m.Module
	}
	want := "1 1.5 2 2.5 3 3.5 4 4.5 5 5.5 6 6.5 7 7.5 8 8.5 9 9.5 end\n"
	for _, arch := range []string{"amd64", "arm64"} {
		t.Run(arch, func(t *testing.T) {
			got, code := run(t, build(), Options{Arch: arch})
			if got != want || code != 0 {
				t.Fatalf("got %q (exit %d), want %q", got, code, want)
			}
		})
	}
}

// Calls with many arguments (stack arguments, mixed int/float) between
// Bismuth functions and to printf.
func TestManyArgs(t *testing.T) {
	m := newMod()
	var params []ir.Type
	for i := 0; i < 10; i++ {
		params = append(params, ir.I64, ir.F64)
	}
	params = append(params, ir.I32, ir.F32, ir.I8, ir.I16)
	f := m.NewFunc("many", params, ir.F64)
	b := f.Entry()
	acc := cf(b, ir.F64, 0)
	for i, p := range f.ParamValues {
		var x *ir.Value
		switch p.Type {
		case ir.I64:
			x = op(b, ir.OpSIToFP, ir.F64, p)
		case ir.F64:
			x = p
		case ir.F32:
			x = op(b, ir.OpFPExt, ir.F64, p)
		default:
			x = op(b, ir.OpSIToFP, ir.F64, p)
		}
		acc = op(b, ir.OpFAdd, ir.F64, op(b, ir.OpFMul, ir.F64, acc, cf(b, ir.F64, 1.5)), op(b, ir.OpFMul, ir.F64, x, cf(b, ir.F64, float64(i+1))))
	}
	ret(b, acc)
	sig := &ir.Sig{Params: params, Ret: ir.F64}

	_, mb := m.cmain()
	var args []*ir.Value
	want := 0.0
	for i, p := range params {
		var x float64
		switch p {
		case ir.I64:
			args = append(args, ci(mb, ir.I64, int64(i*3-7)))
			x = float64(i*3 - 7)
		case ir.F64:
			args = append(args, cf(mb, ir.F64, float64(i)*0.25))
			x = float64(i) * 0.25
		case ir.F32:
			args = append(args, cf(mb, ir.F32, 2.5))
			x = 2.5
		case ir.I32:
			args = append(args, ci(mb, ir.I32, -40000))
			x = -40000
		case ir.I8:
			args = append(args, ci(mb, ir.I8, -5))
			x = -5
		case ir.I16:
			args = append(args, ci(mb, ir.I16, -300))
			x = -300
		}
		want = want*1.5 + x*float64(i+1)
	}
	r := call(mb, "many", sig, args...)
	// printf with 12 ints and 10 doubles (stack args for both)
	var pargs []*ir.Value
	fmtStr := "%.3f"
	pargs = append(pargs, r)
	for i := 0; i < 12; i++ {
		fmtStr += " %d"
		pargs = append(pargs, ci(mb, ir.I32, int64(i*i)))
	}
	for i := 0; i < 10; i++ {
		fmtStr += " %.1f"
		pargs = append(pargs, cf(mb, ir.F64, float64(i)+0.5))
	}
	m.callPrintf(mb, fmtStr+"\n", pargs...)
	ret(mb, ci(mb, ir.I32, 0))
	exp := fmt.Sprintf("%.3f", want)
	for i := 0; i < 12; i++ {
		exp += fmt.Sprintf(" %d", i*i)
	}
	for i := 0; i < 10; i++ {
		exp += fmt.Sprintf(" %.1f", float64(i)+0.5)
	}
	expect(t, m.Module, exp+"\n", 0)
}

func TestAtomics(t *testing.T) {
	m := newMod()
	mf, b := m.cmain()
	for _, ty := range []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64} {
		s := alloca(mf.Entry(), 8, 8)
		op(b, ir.OpAtomicStore, ir.Void, s, ci(b, ty, 10))
		old := op(b, ir.OpAtomicAdd, ty, s, ci(b, ty, 5))
		x := op(b, ir.OpAtomicXchg, ty, s, ci(b, ty, 100))
		ok1 := op(b, ir.OpAtomicCAS, ir.I1, s, ci(b, ty, 100), ci(b, ty, 7))
		ok2 := op(b, ir.OpAtomicCAS, ir.I1, s, ci(b, ty, 100), ci(b, ty, 9))
		op(b, ir.OpFence, ir.Void)
		cur := op(b, ir.OpAtomicLoad, ty, s)
		z := func(v *ir.Value) *ir.Value { return op(b, ir.OpZExt, ir.I64, v) }
		m.callPrintf(b, "%ld %ld %ld %ld %ld\n", z(old), z(x), z(ok1), z(ok2), z(cur))
	}
	ret(b, ci(b, ir.I32, 0))
	expect(t, m.Module, strings.Repeat("10 15 1 0 7\n", 4), 0)
}

// Register pressure: many values live across calls and a loop.
func TestRegisterPressure(t *testing.T) {
	m := newMod()
	id := m.NewFunc("id", []ir.Type{ir.I64}, ir.I64)
	id.NoInline = true
	ret(id.Entry(), id.ParamValues[0])
	sig := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
	f, b := m.cmain()
	const N = 40
	var vals []*ir.Value
	var fvals []*ir.Value
	for i := 0; i < N; i++ {
		vals = append(vals, call(b, "id", sig, ci(b, ir.I64, int64(i+1))))
		fvals = append(fvals, op(b, ir.OpSIToFP, ir.F64, vals[i]))
	}
	h := f.NewBlock(ir.BlockIf)
	body := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockRet)
	jump(b, h)
	i := phi(h, ir.I64, ci(b, ir.I64, 0))
	acc := phi(h, ir.I64, ci(b, ir.I64, 0))
	facc := phi(h, ir.F64, cf(b, ir.F64, 0))
	br(h, icmp(h, ir.PredSLT, i, ci(h, ir.I64, 10)), body, exit)
	a := acc
	fa := facc
	for k := 0; k < N; k++ {
		a = op(body, ir.OpAdd, ir.I64, a, op(body, ir.OpMul, ir.I64, vals[k], i))
		fa = op(body, ir.OpFAdd, ir.F64, fa, fvals[k])
	}
	a = op(body, ir.OpAdd, ir.I64, a, call(body, "id", sig, i))
	ni := op(body, ir.OpAdd, ir.I64, i, ci(body, ir.I64, 1))
	jump(body, h)
	i.AddArg(ni)
	acc.AddArg(a)
	facc.AddArg(fa)
	sum := ci(exit, ir.I64, 0)
	for k := 0; k < N; k++ {
		sum = op(exit, ir.OpAdd, ir.I64, sum, vals[k])
	}
	m.callPrintf(exit, "%ld %ld %.1f\n", acc, sum, facc)
	ret(exit, ci(exit, ir.I32, 0))
	// acc = sum_i (820*i + i) = 821*45
	expect(t, m.Module, fmt.Sprintf("%d %d %.1f\n", 821*45, 820, 8200.0), 0)
}

// Over-aligned allocas (stack realignment), stack arguments read through
// the frame pointer, and Debug (frame pointer) mode.
func TestAlignedAllocaAndDebug(t *testing.T) {
	for _, debug := range []bool{false, true} {
		m := newMod()
		var params []ir.Type
		for i := 0; i < 9; i++ {
			params = append(params, ir.I64)
		}
		f := m.NewFunc("aligned", params, ir.I64)
		b := f.Entry()
		a64 := alloca(b, 100, 64)
		a32 := alloca(b, 8, 32)
		x := op(b, ir.OpOr, ir.I64, op(b, ir.OpAnd, ir.I64, op(b, ir.OpBitcast, ir.I64, a64), ci(b, ir.I64, 63)),
			op(b, ir.OpAnd, ir.I64, op(b, ir.OpBitcast, ir.I64, a32), ci(b, ir.I64, 31)))
		op(b, ir.OpStore, ir.Void, a64, f.ParamValues[8])
		op(b, ir.OpStore, ir.Void, a32, f.ParamValues[7])
		s := op(b, ir.OpAdd, ir.I64, op(b, ir.OpLoad, ir.I64, a64), op(b, ir.OpLoad, ir.I64, a32))
		ret(b, op(b, ir.OpAdd, ir.I64, s, op(b, ir.OpMul, ir.I64, x, ci(b, ir.I64, 1000))))
		_, mb := m.cmain()
		var args []*ir.Value
		for i := 0; i < 9; i++ {
			args = append(args, ci(mb, ir.I64, int64(i*11)))
		}
		r := call(mb, "aligned", &ir.Sig{Params: params, Ret: ir.I64}, args...)
		m.callPrintf(mb, "%ld\n", r)
		ret(mb, ci(mb, ir.I32, 0))
		got, _ := run(t, m.Module, Options{Debug: debug})
		if got != "165\n" {
			t.Fatalf("debug=%v: got %q", debug, got)
		}
	}
}

// Exported functions are found by dlsym through the dynamic symbol table.
func TestDlsymExport(t *testing.T) {
	m := newMod()
	for i, name := range []string{"bic_answer", "bic_other", "zeta"} {
		f := m.NewFunc(name, nil, ir.I64)
		f.Linkage = ir.LinkExport
		f.ABI = ir.ABIC
		f.Sig.CABI = true
		b := f.Entry()
		ret(b, ci(b, ir.I64, int64(40+i)))
	}
	dl := m.Import("dlsym", &ir.Sig{Params: []ir.Type{ir.Ptr, ir.Ptr}, Ret: ir.Ptr, CABI: true}, "")
	_, b := m.cmain()
	for _, name := range []string{"bic_answer", "zeta", "bic_other"} {
		p := call(b, "dlsym", dl.Sig, ci(b, ir.Ptr, 0), gaddr(b, m.str(name)))
		r := callInd(b, &ir.Sig{Ret: ir.I64, CABI: true}, p)
		m.callPrintf(b, "%ld\n", r)
	}
	ret(b, ci(b, ir.I32, 0))
	expect(t, m.Module, "40\n42\n41\n", 0)
}
