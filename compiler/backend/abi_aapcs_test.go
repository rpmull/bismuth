package backend

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// More C structs by value, in both directions, aimed at the AAPCS64 rules
// (HFAs of up to four members in V registers whatever their size, 16-byte
// aligned structs starting at an even X register, structs going to the
// stack once registers run out, by-reference copies, partial last
// registers) and run on x86-64 too, where the same signatures follow the
// SysV classes.
const abiAAPCSC = `
typedef struct { double a, b, c, d; } D4;
typedef struct { float a, b, c, d; } F4;
typedef struct { float x; double y; } FD;
typedef struct { _Alignas(16) long a; long b; } A16;
typedef struct { int a, b, c; } I3;
typedef struct { float a; _Alignas(8) float b; } FP;

D4 d4make(double x) { D4 r = {x, x * 2, x * 3, x * 4}; return r; }
double d4dot(D4 p, D4 q) { return p.a * q.a + p.b * q.b + p.c * q.c + p.d * q.d; }
F4 f4add(F4 p, F4 q) { F4 r = {p.a + q.a, p.b + q.b, p.c + q.c, p.d + q.d}; return r; }
FD fdmake(float x, double y) { FD r = {x, y}; return r; }
double fdsum(FD s, int k) { return s.x + s.y * k; }
long a16sum(long x, A16 s, long y) { return x + s.a * 10 + s.b * 100 + y * 1000; }
I3 i3make(int k) { I3 r = {k, k + 1, k + 2}; return r; }
long i3sum(I3 s) { return s.a + s.b * 10 + s.c * 100; }
FP fpmake(float a, float b) { FP r = {a, b}; return r; }
float fpsum(FP s) { return s.a + s.b * 10; }
/* d1..d6 take six V registers, so D4 goes to the stack, and so do d7 and f */
double hfaspill(double d1, double d2, double d3, double d4, double d5, double d6, D4 s, double d7, F4 f) {
	return d1 + 2 * d2 + 3 * d3 + 4 * d4 + 5 * d5 + 6 * d6 + 100 * (s.a + 2 * s.b + 3 * s.c + 4 * s.d) + 10000 * d7 + f.a + f.d;
}
/* a1..a7 take seven X registers, so I3 (two) goes to the stack, and so does a8 */
long gprspill(long a1, long a2, long a3, long a4, long a5, long a6, long a7, I3 s, long a8) {
	return a1 + 2 * a2 + 3 * a3 + 4 * a4 + 5 * a5 + 6 * a6 + 7 * a7 + 1000 * i3sum(s) + 1000000 * a8;
}
/* callbacks into Bismuth-compiled code */
double cbd4(D4 (*f)(D4, double)) { D4 p = {1, 2, 3, 4}; D4 r = f(p, 0.5); return r.a + 10 * r.b + 100 * r.c + 1000 * r.d; }
long cbi3(I3 (*f)(long, A16, F4)) { A16 a = {3, 4}; F4 q = {1, 2, 3, 4}; I3 r = f(7, a, q); return r.a + 100L * r.b + 10000L * r.c; }
double cbspill(double (*f)(double, double, double, double, double, double, D4, double,
                           long, long, long, long, long, long, long, I3, long)) {
	D4 s = {1, 2, 3, 4};
	I3 t = {5, 6, 7};
	return f(1, 2, 3, 4, 5, 6, s, 7, 1, 2, 3, 4, 5, 6, 7, t, 8);
}
F4 cbf4(F4 (*f)(F4, F4)) { F4 p = {1, 2, 3, 4}, q = {0.5f, 0.25f, 2, 8}; return f(p, q); }
`

func ptrAt(b *ir.Block, p *ir.Value, off int64) *ir.Value {
	if off == 0 {
		return p
	}
	return op(b, ir.OpPtrAdd, ir.Ptr, p, ci(b, ir.I64, off))
}

func ld(b *ir.Block, t ir.Type, p *ir.Value, off int64) *ir.Value {
	return op(b, ir.OpLoad, t, ptrAt(b, p, off))
}

func st(b *ir.Block, p *ir.Value, off int64, v *ir.Value) {
	op(b, ir.OpStore, ir.Void, ptrAt(b, p, off), v)
}

// wsum returns sum(k_i * x_i) for float values x_i.
func wsum(b *ir.Block, t ir.Type, xs []*ir.Value, ks []float64) *ir.Value {
	var s *ir.Value
	for i, x := range xs {
		term := op(b, ir.OpFMul, t, x, cf(b, t, ks[i]))
		if s == nil {
			s = term
		} else {
			s = op(b, ir.OpFAdd, t, s, term)
		}
	}
	return s
}

// isum returns sum(k_i * x_i) for i64 values x_i.
func isum(b *ir.Block, xs []*ir.Value, ks []int64) *ir.Value {
	var s *ir.Value
	for i, x := range xs {
		term := op(b, ir.OpMul, ir.I64, x, ci(b, ir.I64, ks[i]))
		if s == nil {
			s = term
		} else {
			s = op(b, ir.OpAdd, ir.I64, s, term)
		}
	}
	return s
}

func TestCStructABIAAPCS(t *testing.T) {
	so := buildCLib(t, abiAAPCSC)
	m := newMod()
	m.Libs = []string{so}
	S, I := ir.ClassSSE, ir.ClassInt
	ptr, f32, f64, i32, i64 := ir.Ptr, ir.F32, ir.F64, ir.I32, ir.I64
	d4 := ir.ArgInfo{Class: ir.ArgStructMem, Size: 32, Align: 8, HFA: hfa(4, f64)}
	f4 := ir.ArgInfo{Class: ir.ArgStructRegs, Size: 16, Classes: [2]ir.EightClass{S, S}, Align: 4, HFA: hfa(4, f32)}
	fd := ir.ArgInfo{Class: ir.ArgStructRegs, Size: 16, Classes: [2]ir.EightClass{S, S}, Align: 8}
	a16 := ir.ArgInfo{Class: ir.ArgStructRegs, Size: 16, Classes: [2]ir.EightClass{I, I}, Align: 16}
	i3 := ir.ArgInfo{Class: ir.ArgStructRegs, Size: 12, Classes: [2]ir.EightClass{I, I}, Align: 4}
	fpHFA := ir.HFA{N: 2, Elem: f32, Off: [4]uint16{0, 8}}
	fp := ir.ArgInfo{Class: ir.ArgStructRegs, Size: 16, Classes: [2]ir.EightClass{S, S}, Align: 8, HFA: fpHFA}
	sc := ir.ArgInfo{}
	retMemD4 := func(params ...ir.Type) *ir.Sig {
		return &ir.Sig{Params: append([]ir.Type{ptr}, params...), Ret: ir.Void, CABI: true, RetMem: true, RetSize: 32, RetHFA: hfa(4, f64)}
	}
	retStruct := func(ret ir.Type, size int64, cls [2]ir.EightClass, h ir.HFA, params ...ir.Type) *ir.Sig {
		return &ir.Sig{Params: params, Ret: ret, CABI: true, RetStruct: true, RetSize: size, RetClasses: cls, RetHFA: h}
	}
	sigs := map[string]*ir.Sig{
		"d4make":   retMemD4(f64),
		"d4dot":    {Params: []ir.Type{ptr, ptr}, Ret: f64, CABI: true, ArgInfo: []ir.ArgInfo{d4, d4}},
		"f4add":    retStruct(ir.Void, 16, [2]ir.EightClass{S, S}, hfa(4, f32), ptr, ptr),
		"fdmake":   retStruct(ir.Void, 16, [2]ir.EightClass{S, S}, ir.HFA{}, f32, f64),
		"fdsum":    {Params: []ir.Type{ptr, i32}, Ret: f64, CABI: true, ArgInfo: []ir.ArgInfo{fd, sc}},
		"a16sum":   {Params: []ir.Type{i64, ptr, i64}, Ret: i64, CABI: true, ArgInfo: []ir.ArgInfo{sc, a16, sc}},
		"i3make":   retStruct(ir.Void, 12, [2]ir.EightClass{I, I}, ir.HFA{}, i32),
		"i3sum":    {Params: []ir.Type{ptr}, Ret: i64, CABI: true, ArgInfo: []ir.ArgInfo{i3}},
		"fpmake":   retStruct(ir.Void, 16, [2]ir.EightClass{S, S}, fpHFA, f32, f32),
		"fpsum":    {Params: []ir.Type{ptr}, Ret: f32, CABI: true, ArgInfo: []ir.ArgInfo{fp}},
		"hfaspill": {Params: []ir.Type{f64, f64, f64, f64, f64, f64, ptr, f64, ptr}, Ret: f64, CABI: true, ArgInfo: []ir.ArgInfo{sc, sc, sc, sc, sc, sc, d4, sc, f4}},
		"gprspill": {Params: []ir.Type{i64, i64, i64, i64, i64, i64, i64, ptr, i64}, Ret: i64, CABI: true, ArgInfo: []ir.ArgInfo{sc, sc, sc, sc, sc, sc, sc, i3, sc}},
		"cbd4":     {Params: []ir.Type{ptr}, Ret: f64, CABI: true},
		"cbi3":     {Params: []ir.Type{ptr}, Ret: i64, CABI: true},
		"cbspill":  {Params: []ir.Type{ptr}, Ret: f64, CABI: true},
		"cbf4":     retStruct(ir.Void, 16, [2]ir.EightClass{S, S}, hfa(4, f32), ptr),
	}
	sigs["f4add"].ArgInfo = []ir.ArgInfo{f4, f4}
	for name, sig := range sigs {
		m.Import(name, sig, so)
	}
	export := func(name string, params []ir.Type, ret ir.Type, sig *ir.Sig) *ir.Func {
		f := m.NewFunc(name, params, ret)
		f.ABI = ir.ABIC
		f.Sig = sig
		return f
	}

	// D4 d4scale(D4 p, double k): an HFA over 16 bytes in and out (V0..V3
	// both ways on arm64, memory on x86-64).
	d4scale := export("d4scale", []ir.Type{ptr, ptr, f64}, ir.Void,
		&ir.Sig{Params: []ir.Type{ptr, ptr, f64}, Ret: ir.Void, CABI: true, RetMem: true, RetSize: 32, RetHFA: hfa(4, f64), ArgInfo: []ir.ArgInfo{sc, d4, sc}})
	{
		b := d4scale.Entry()
		out, p, k := d4scale.ParamValues[0], d4scale.ParamValues[1], d4scale.ParamValues[2]
		for i := int64(0); i < 4; i++ {
			st(b, out, 8*i, op(b, ir.OpFMul, f64, ld(b, f64, p, 8*i), k))
		}
		ret(b, nil)
	}
	// I3 i3gen(long x, A16 a, F4 q): a 12-byte result in X0/X1, a 16-byte
	// aligned struct at an even register pair, an HFA argument.
	i3gen := export("i3gen", []ir.Type{i64, ptr, ptr, ptr}, ir.Void, retStruct(ir.Void, 12, [2]ir.EightClass{I, I}, ir.HFA{}, i64, ptr, ptr))
	i3gen.Sig.ArgInfo = []ir.ArgInfo{sc, a16, f4}
	{
		b := i3gen.Entry()
		x, a, q, out := i3gen.ParamValues[0], i3gen.ParamValues[1], i3gen.ParamValues[2], i3gen.ParamValues[3]
		st(b, out, 0, op(b, ir.OpTrunc, i32, op(b, ir.OpAdd, i64, x, ld(b, i64, a, 0))))
		st(b, out, 4, op(b, ir.OpTrunc, i32, ld(b, i64, a, 8)))
		qs := []*ir.Value{ld(b, f32, q, 0), ld(b, f32, q, 4), ld(b, f32, q, 8), ld(b, f32, q, 12)}
		st(b, out, 8, op(b, ir.OpFPToSI, i32, wsum(b, f32, qs, []float64{1, 10, 100, 1000})))
		ret(b, nil)
	}
	// double spillcb(d1..d6, D4, d7, a1..a7, I3, a8): structs that arrive
	// on the stack once registers run out.
	spillParams := []ir.Type{f64, f64, f64, f64, f64, f64, ptr, f64, i64, i64, i64, i64, i64, i64, i64, ptr, i64}
	spillInfo := make([]ir.ArgInfo, len(spillParams))
	spillInfo[6], spillInfo[15] = d4, i3
	spillcb := export("spillcb", spillParams, f64, &ir.Sig{Params: spillParams, Ret: f64, CABI: true, ArgInfo: spillInfo})
	{
		b := spillcb.Entry()
		pv := spillcb.ParamValues
		ds := append(append([]*ir.Value{}, pv[0:6]...), pv[7])
		fsum := wsum(b, f64, ds, []float64{1, 2, 3, 4, 5, 6, 10000})
		s := pv[6]
		fsum = op(b, ir.OpFAdd, f64, fsum, wsum(b, f64, []*ir.Value{ld(b, f64, s, 0), ld(b, f64, s, 8), ld(b, f64, s, 16), ld(b, f64, s, 24)}, []float64{100, 200, 300, 400}))
		r := pv[15]
		is := append(append([]*ir.Value{}, pv[8:15]...),
			op(b, ir.OpSExt, i64, ld(b, i32, r, 0)), op(b, ir.OpSExt, i64, ld(b, i32, r, 4)), op(b, ir.OpSExt, i64, ld(b, i32, r, 8)), pv[16])
		isum := isum(b, is, []int64{1, 2, 3, 4, 5, 6, 7, 1000, 10000, 100000, 1000000})
		ret(b, op(b, ir.OpFAdd, f64, fsum, op(b, ir.OpSIToFP, f64, isum)))
	}
	// F4 f4mul(F4 p, F4 q): HFAs in V0..V3 and V4..V7, the result in V0..V3.
	f4mul := export("f4mul", []ir.Type{ptr, ptr, ptr}, ir.Void, retStruct(ir.Void, 16, [2]ir.EightClass{S, S}, hfa(4, f32), ptr, ptr))
	f4mul.Sig.ArgInfo = []ir.ArgInfo{f4, f4}
	{
		b := f4mul.Entry()
		p, q, out := f4mul.ParamValues[0], f4mul.ParamValues[1], f4mul.ParamValues[2]
		for i := int64(0); i < 4; i++ {
			st(b, out, 4*i, op(b, ir.OpFMul, f32, ld(b, f32, p, 4*i), ld(b, f32, q, 4*i)))
		}
		ret(b, nil)
	}

	f, b := m.cmain()
	e := f.Entry()
	x := alloca(e, 32, 8)
	y := alloca(e, 32, 8)
	z := alloca(e, 32, 16)
	// D4
	call(b, "d4make", sigs["d4make"], x, cf(b, f64, 1.5))
	call(b, "d4make", sigs["d4make"], y, cf(b, f64, 1))
	m.callPrintf(b, "d4 %.1f\n", call(b, "d4dot", sigs["d4dot"], x, y))
	// F4
	for i := int64(0); i < 4; i++ {
		st(b, x, 4*i, cf(b, f32, float64(i+1)))
		st(b, y, 4*i, cf(b, f32, float64(10*(i+1))))
	}
	call(b, "f4add", sigs["f4add"], x, y, z)
	m.callPrintf(b, "f4 %.1f %.1f\n", op(b, ir.OpFPExt, f64, ld(b, f32, z, 0)), op(b, ir.OpFPExt, f64, ld(b, f32, z, 12)))
	// FD (mixed float sizes, not an HFA)
	call(b, "fdmake", sigs["fdmake"], cf(b, f32, 2.5), cf(b, f64, 4.25), x)
	m.callPrintf(b, "fd %.2f\n", call(b, "fdsum", sigs["fdsum"], x, ci(b, i32, 2)))
	// A16
	st(b, z, 0, ci(b, i64, 2))
	st(b, z, 8, ci(b, i64, 3))
	m.callPrintf(b, "a16 %ld\n", call(b, "a16sum", sigs["a16sum"], ci(b, i64, 1), z, ci(b, i64, 4)))
	// I3
	call(b, "i3make", sigs["i3make"], ci(b, i32, 5), y)
	m.callPrintf(b, "i3 %ld\n", call(b, "i3sum", sigs["i3sum"], y))
	// FP (an HFA with padding between its members)
	call(b, "fpmake", sigs["fpmake"], cf(b, f32, 1.5), cf(b, f32, 2.5), x)
	m.callPrintf(b, "fp %.1f\n", op(b, ir.OpFPExt, f64, call(b, "fpsum", sigs["fpsum"], x)))
	// spills: x = D4{1,2,3,4}, z = F4{11,22,33,44}, y = I3{5,6,7}
	call(b, "d4make", sigs["d4make"], x, cf(b, f64, 1))
	for i := int64(0); i < 4; i++ {
		st(b, z, 4*i, cf(b, f32, float64(11*(i+1))))
	}
	var hargs []*ir.Value
	for i := 1; i <= 6; i++ {
		hargs = append(hargs, cf(b, f64, float64(i)))
	}
	hargs = append(hargs, x, cf(b, f64, 7), z)
	m.callPrintf(b, "hfaspill %.1f\n", call(b, "hfaspill", sigs["hfaspill"], hargs...))
	var gargs []*ir.Value
	for i := 1; i <= 7; i++ {
		gargs = append(gargs, ci(b, i64, int64(i)))
	}
	gargs = append(gargs, y, ci(b, i64, 8))
	m.callPrintf(b, "gprspill %ld\n", call(b, "gprspill", sigs["gprspill"], gargs...))
	// callbacks
	m.callPrintf(b, "cbd4 %.1f\n", call(b, "cbd4", sigs["cbd4"], faddr(b, "d4scale")))
	m.callPrintf(b, "cbi3 %ld\n", call(b, "cbi3", sigs["cbi3"], faddr(b, "i3gen")))
	m.callPrintf(b, "cbspill %.1f\n", call(b, "cbspill", sigs["cbspill"], faddr(b, "spillcb")))
	call(b, "cbf4", sigs["cbf4"], faddr(b, "f4mul"), z)
	m.callPrintf(b, "cbf4 %.2f %.2f %.2f %.2f\n", op(b, ir.OpFPExt, f64, ld(b, f32, z, 0)), op(b, ir.OpFPExt, f64, ld(b, f32, z, 4)),
		op(b, ir.OpFPExt, f64, ld(b, f32, z, 8)), op(b, ir.OpFPExt, f64, ld(b, f32, z, 12)))
	ret(b, ci(b, i32, 0))

	want := "d4 45.0\n" +
		"f4 11.0 44.0\n" +
		"fd 11.00\n" +
		"a16 4321\n" +
		"i3 765\n" +
		"fp 26.5\n" +
		"hfaspill 73146.0\n" +
		"gprspill 8765140\n" +
		"cbd4 2160.5\n" +
		"cbi3 43210410\n" +
		"cbspill 8838231.0\n" +
		"cbf4 0.50 0.50 6.00 32.00\n"
	expect(t, m.Module, want, 0)
}
