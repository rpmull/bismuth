package backend

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

const abiC = `
#include <stdio.h>
#include <string.h>
typedef struct { float x, y, z; } V3;
typedef struct { int a; double b; } P;
typedef struct { long a, b, c, d; } Big;
typedef struct { double x, y; } D2;
typedef struct { signed char c; short s; } Small; /* char is unsigned on arm64 */
typedef struct { char b[7]; } Seven;

V3 v3make(float x, float y, float z) { V3 v = {x, y, z}; return v; }
float v3sum(V3 v) { return v.x * 1 + v.y * 10 + v.z * 100; }
double psum(P p) { return p.a + p.b; }
P pmake(int a, double b) { P p = {a, b}; return p; }
Big bigmake(long a) { Big r = {a, a + 1, a + 2, a + 3}; return r; }
long bigsum(Big b) { return b.a + 10 * b.b + 100 * b.c + 1000 * b.d; }
D2 d2swap(D2 d) { D2 r = {d.y, d.x}; return r; }
int smallsum(Small s) { return s.c + s.s; }
Small smallmake(int c, int s) { Small r = {(signed char)c, (short)s}; return r; }
int sevensum(Seven s) { int t = 0; for (int i = 0; i < 7; i++) t += s.b[i] * (i + 1); return t; }
Seven sevenmake(int k) { Seven s; for (int i = 0; i < 7; i++) s.b[i] = k + i; return s; }
/* INT registers exhausted: P goes to memory */
double plate(long a, long b, long c, long d, long e, P p) { return a + b + c + d + e + p.a * 1000 + p.b; }
long many(long a1, long a2, long a3, long a4, long a5, long a6, long a7, long a8,
          double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, double d9, double d10) {
	return a1 + 2*a2 + 3*a3 + 4*a4 + 5*a5 + 6*a6 + 7*a7 + 8*a8 +
		(long)(d1 + 2*d2 + 3*d3 + 4*d4 + 5*d5 + 6*d6 + 7*d7 + 8*d8 + 9*d9 + 10*d10);
}
/* callbacks into Bismuth-compiled code */
int cb2(int (*f)(int, int), int a, int b) { return f(a, b) * 2; }
float cbv3(float (*f)(V3), float x) { V3 v = {x, x + 1, x + 2}; return f(v); }
double cbv3ret(V3 (*f)(float)) { V3 v = f(2.0f); return v.x + v.y * 10 + v.z * 100; }
long cbbig(Big (*f)(long)) { Big b = f(5); return b.a + b.b * 10 + b.c * 100 + b.d * 1000; }
double cbp(double (*f)(P, Big), int a) { P p = {a, 0.5}; Big b = {1, 2, 3, 4}; return f(p, b); }
int cbsort(int *xs, int n, int (*cmp)(const void *, const void *)) {
	qsort(xs, n, sizeof(int), cmp);
	int h = 0; for (int i = 0; i < n; i++) h = h * 31 + xs[i]; return h;
}
`

// buildCLib compiles src into a shared library for the architecture the
// tests compile for: with the host's cc, or aarch64-linux-gnu-gcc when
// arm64 code runs under qemu-aarch64.
func buildCLib(t *testing.T, src string) string {
	t.Helper()
	ccName := "cc"
	if testArch == "arm64" && !nativeHost("arm64") {
		ccName = "aarch64-linux-gnu-gcc"
	} else if testArch == "" && !nativeHost("amd64") {
		t.Skip("x86-64 Linux code doesn't run on this machine")
	}
	cc, err := exec.LookPath(ccName)
	if err != nil {
		t.Skip("no C compiler (" + ccName + ")")
	}
	dir := t.TempDir()
	c := filepath.Join(dir, "abi.c")
	so := filepath.Join(dir, "libabi.so")
	if err := os.WriteFile(c, []byte("#include <stdlib.h>\n"+src), 0o644); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command(cc, "-O2", "-shared", "-fPIC", "-o", so, c).CombinedOutput(); err != nil {
		t.Fatalf("cc: %v\n%s", err, out)
	}
	return so
}

func structRegs(size int64, c0, c1 ir.EightClass) ir.ArgInfo {
	return ir.ArgInfo{Class: ir.ArgStructRegs, Size: size, Classes: [2]ir.EightClass{c0, c1}}
}

// hfa is the ir.HFA of n contiguous members of type t.
func hfa(n int, t ir.Type) ir.HFA {
	h := ir.HFA{N: uint8(n), Elem: t}
	for i := 0; i < n; i++ {
		h.Off[i] = uint16(int64(i) * t.Size())
	}
	return h
}

// withHFA adds HFA information (used by AArch64) to a struct argument.
func withHFA(a ir.ArgInfo, n int, t ir.Type) ir.ArgInfo {
	a.HFA = hfa(n, t)
	return a
}

func TestCStructABI(t *testing.T) {
	so := buildCLib(t, abiC)
	m := newMod()
	m.Libs = []string{so}
	S, I := ir.ClassSSE, ir.ClassInt
	sigV3make := &ir.Sig{Params: []ir.Type{ir.F32, ir.F32, ir.F32}, Ret: ir.Void, CABI: true, RetStruct: true, RetSize: 12, RetClasses: [2]ir.EightClass{S, S}, RetHFA: hfa(3, ir.F32)}
	sigV3sum := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.F32, CABI: true, ArgInfo: []ir.ArgInfo{withHFA(structRegs(12, S, S), 3, ir.F32)}}
	sigPsum := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.F64, CABI: true, ArgInfo: []ir.ArgInfo{structRegs(16, I, S)}}
	sigPmake := &ir.Sig{Params: []ir.Type{ir.I32, ir.F64}, Ret: ir.Void, CABI: true, RetStruct: true, RetSize: 16, RetClasses: [2]ir.EightClass{I, S}}
	sigBigmake := &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I64}, Ret: ir.Void, CABI: true, RetMem: true}
	sigBigsum := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I64, CABI: true, ArgInfo: []ir.ArgInfo{{Class: ir.ArgStructMem, Size: 32}}}
	sigD2swap := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.Void, CABI: true, ArgInfo: []ir.ArgInfo{withHFA(structRegs(16, S, S), 2, ir.F64)}, RetStruct: true, RetSize: 16, RetClasses: [2]ir.EightClass{S, S}, RetHFA: hfa(2, ir.F64)}
	sigSmallsum := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, ArgInfo: []ir.ArgInfo{structRegs(4, I, I)}}
	sigSmallmake := &ir.Sig{Params: []ir.Type{ir.I32, ir.I32}, Ret: ir.Void, CABI: true, RetStruct: true, RetSize: 4, RetClasses: [2]ir.EightClass{I, I}}
	sigSevensum := &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, ArgInfo: []ir.ArgInfo{structRegs(7, I, I)}}
	sigSevenmake := &ir.Sig{Params: []ir.Type{ir.I32}, Ret: ir.Void, CABI: true, RetStruct: true, RetSize: 7, RetClasses: [2]ir.EightClass{I, I}}
	sigPlate := &ir.Sig{Params: []ir.Type{ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.Ptr}, Ret: ir.F64, CABI: true,
		ArgInfo: []ir.ArgInfo{{}, {}, {}, {}, {}, structRegs(16, I, S)}}
	var manyP []ir.Type
	for i := 0; i < 8; i++ {
		manyP = append(manyP, ir.I64)
	}
	for i := 0; i < 10; i++ {
		manyP = append(manyP, ir.F64)
	}
	sigMany := &ir.Sig{Params: manyP, Ret: ir.I64, CABI: true}
	for name, sig := range map[string]*ir.Sig{"v3make": sigV3make, "v3sum": sigV3sum, "psum": sigPsum, "pmake": sigPmake,
		"bigmake": sigBigmake, "bigsum": sigBigsum, "d2swap": sigD2swap, "smallsum": sigSmallsum, "smallmake": sigSmallmake,
		"sevensum": sigSevensum, "sevenmake": sigSevenmake, "plate": sigPlate, "many": sigMany} {
		m.Import(name, sig, so)
	}

	// Exported Bismuth functions called back from C.
	// int add2(int a, int b) { return a*100 + b; }
	add2 := m.NewFunc("add2", []ir.Type{ir.I32, ir.I32}, ir.I32)
	add2.ABI = ir.ABIC
	add2.Linkage = ir.LinkExport
	add2.Sig.CABI = true
	{
		b := add2.Entry()
		ret(b, op(b, ir.OpAdd, ir.I32, op(b, ir.OpMul, ir.I32, add2.ParamValues[0], ci(b, ir.I32, 100)), add2.ParamValues[1]))
	}
	// float v3dot(V3 v) — struct in registers, received as pointer
	v3dot := m.NewFunc("v3dot", []ir.Type{ir.Ptr}, ir.F32)
	v3dot.ABI = ir.ABIC
	v3dot.Sig.CABI = true
	v3dot.Sig.ArgInfo = []ir.ArgInfo{withHFA(structRegs(12, S, S), 3, ir.F32)}
	{
		b := v3dot.Entry()
		p := v3dot.ParamValues[0]
		x := op(b, ir.OpLoad, ir.F32, p)
		y := op(b, ir.OpLoad, ir.F32, op(b, ir.OpPtrAdd, ir.Ptr, p, ci(b, ir.I64, 4)))
		z := op(b, ir.OpLoad, ir.F32, op(b, ir.OpPtrAdd, ir.Ptr, p, ci(b, ir.I64, 8)))
		ret(b, op(b, ir.OpFAdd, ir.F32, op(b, ir.OpFAdd, ir.F32, x, op(b, ir.OpFMul, ir.F32, y, cf(b, ir.F32, 2))), op(b, ir.OpFMul, ir.F32, z, cf(b, ir.F32, 3))))
	}
	// V3 v3gen(float s) — returns a small struct in xmm0/xmm1; last param is the buffer
	v3gen := m.NewFunc("v3gen", []ir.Type{ir.F32, ir.Ptr}, ir.Void)
	v3gen.ABI = ir.ABIC
	v3gen.Sig = &ir.Sig{Params: []ir.Type{ir.F32}, Ret: ir.Void, CABI: true, RetStruct: true, RetSize: 12, RetClasses: [2]ir.EightClass{S, S}, RetHFA: hfa(3, ir.F32)}
	{
		b := v3gen.Entry()
		s, buf := v3gen.ParamValues[0], v3gen.ParamValues[1]
		op(b, ir.OpStore, ir.Void, buf, s)
		op(b, ir.OpStore, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, buf, ci(b, ir.I64, 4)), op(b, ir.OpFMul, ir.F32, s, cf(b, ir.F32, 2)))
		op(b, ir.OpStore, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, buf, ci(b, ir.I64, 8)), op(b, ir.OpFMul, ir.F32, s, cf(b, ir.F32, 3)))
		ret(b, nil)
	}
	// Big biggen(long k) — sret in rdi (x8 on arm64), returned in rax
	biggen := m.NewFunc("biggen", []ir.Type{ir.Ptr, ir.I64}, ir.Void)
	biggen.ABI = ir.ABIC
	biggen.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I64}, Ret: ir.Void, CABI: true, RetMem: true}
	{
		b := biggen.Entry()
		sret, k := biggen.ParamValues[0], biggen.ParamValues[1]
		for i := int64(0); i < 4; i++ {
			op(b, ir.OpStore, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, sret, ci(b, ir.I64, 8*i)), op(b, ir.OpAdd, ir.I64, k, ci(b, ir.I64, i)))
		}
		ret(b, nil)
	}
	// double pbig(P p, Big b) — P in regs, Big in memory
	pbig := m.NewFunc("pbig", []ir.Type{ir.Ptr, ir.Ptr}, ir.F64)
	pbig.ABI = ir.ABIC
	pbig.Sig.CABI = true
	pbig.Sig.ArgInfo = []ir.ArgInfo{structRegs(16, I, S), {Class: ir.ArgStructMem, Size: 32}}
	{
		b := pbig.Entry()
		p, bg := pbig.ParamValues[0], pbig.ParamValues[1]
		a := op(b, ir.OpSIToFP, ir.F64, op(b, ir.OpLoad, ir.I32, p))
		pb := op(b, ir.OpLoad, ir.F64, op(b, ir.OpPtrAdd, ir.Ptr, p, ci(b, ir.I64, 8)))
		s := op(b, ir.OpFAdd, ir.F64, a, pb)
		for i := int64(0); i < 4; i++ {
			x := op(b, ir.OpSIToFP, ir.F64, op(b, ir.OpLoad, ir.I64, op(b, ir.OpPtrAdd, ir.Ptr, bg, ci(b, ir.I64, 8*i))))
			s = op(b, ir.OpFAdd, ir.F64, op(b, ir.OpFMul, ir.F64, s, cf(b, ir.F64, 10)), x)
		}
		ret(b, s)
	}
	// int cmpint(const void*, const void*) for qsort (descending)
	cmpint := m.NewFunc("cmpint", []ir.Type{ir.Ptr, ir.Ptr}, ir.I32)
	cmpint.ABI = ir.ABIC
	cmpint.Sig.CABI = true
	{
		b := cmpint.Entry()
		x := op(b, ir.OpLoad, ir.I32, cmpint.ParamValues[0])
		y := op(b, ir.OpLoad, ir.I32, cmpint.ParamValues[1])
		gt := op(b, ir.OpZExt, ir.I32, icmp(b, ir.PredSGT, x, y))
		lt := op(b, ir.OpZExt, ir.I32, icmp(b, ir.PredSLT, x, y))
		ret(b, op(b, ir.OpSub, ir.I32, lt, gt))
	}
	m.Import("cb2", &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I32, ir.I32}, Ret: ir.I32, CABI: true}, so)
	m.Import("cbv3", &ir.Sig{Params: []ir.Type{ir.Ptr, ir.F32}, Ret: ir.F32, CABI: true}, so)
	m.Import("cbv3ret", &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.F64, CABI: true}, so)
	m.Import("cbbig", &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I64, CABI: true}, so)
	m.Import("cbp", &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I32}, Ret: ir.F64, CABI: true}, so)
	m.Import("cbsort", &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I32, ir.Ptr}, Ret: ir.I32, CABI: true}, so)

	f, b := m.cmain()
	e := f.Entry()
	buf := alloca(e, 16, 8)
	buf2 := alloca(e, 32, 8)
	buf3 := alloca(e, 16, 8)
	// V3 v = v3make(1,2,3); v3sum(v)
	call(b, "v3make", sigV3make, cf(b, ir.F32, 1), cf(b, ir.F32, 2), cf(b, ir.F32, 3), buf)
	vx := op(b, ir.OpFPExt, ir.F64, op(b, ir.OpLoad, ir.F32, op(b, ir.OpPtrAdd, ir.Ptr, buf, ci(b, ir.I64, 8))))
	s := op(b, ir.OpFPExt, ir.F64, call(b, "v3sum", sigV3sum, buf))
	m.callPrintf(b, "v3 %.1f %.1f\n", vx, s)
	// P
	call(b, "pmake", sigPmake, ci(b, ir.I32, 7), cf(b, ir.F64, 0.25), buf)
	pa := op(b, ir.OpLoad, ir.I32, buf)
	ps := call(b, "psum", sigPsum, buf)
	m.callPrintf(b, "p %d %.2f\n", pa, ps)
	// Big
	call(b, "bigmake", sigBigmake, buf2, ci(b, ir.I64, 10))
	bs := call(b, "bigsum", sigBigsum, buf2)
	m.callPrintf(b, "big %ld\n", bs)
	// D2 swap
	op(b, ir.OpStore, ir.Void, buf, cf(b, ir.F64, 1.5))
	op(b, ir.OpStore, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, buf, ci(b, ir.I64, 8)), cf(b, ir.F64, 2.5))
	call(b, "d2swap", sigD2swap, buf, buf3)
	m.callPrintf(b, "d2 %.1f %.1f\n", op(b, ir.OpLoad, ir.F64, buf3), op(b, ir.OpLoad, ir.F64, op(b, ir.OpPtrAdd, ir.Ptr, buf3, ci(b, ir.I64, 8))))
	// Small / Seven
	call(b, "smallmake", sigSmallmake, ci(b, ir.I32, -3), ci(b, ir.I32, 1000), buf)
	m.callPrintf(b, "small %d\n", call(b, "smallsum", sigSmallsum, buf))
	call(b, "sevenmake", sigSevenmake, ci(b, ir.I32, 3), buf3)
	m.callPrintf(b, "seven %d\n", call(b, "sevensum", sigSevensum, buf3))
	// struct to memory when int registers run out
	call(b, "pmake", sigPmake, ci(b, ir.I32, 4), cf(b, ir.F64, 0.5), buf)
	m.callPrintf(b, "plate %.1f\n", call(b, "plate", sigPlate, ci(b, ir.I64, 1), ci(b, ir.I64, 2), ci(b, ir.I64, 3), ci(b, ir.I64, 4), ci(b, ir.I64, 5), buf))
	var margs []*ir.Value
	for i := 0; i < 8; i++ {
		margs = append(margs, ci(b, ir.I64, int64(i+1)))
	}
	for i := 0; i < 10; i++ {
		margs = append(margs, cf(b, ir.F64, float64(i)+0.5))
	}
	m.callPrintf(b, "many %ld\n", call(b, "many", sigMany, margs...))
	// callbacks
	m.callPrintf(b, "cb2 %d\n", call(b, "cb2", m.Func("cb2").Sig, faddr(b, "add2"), ci(b, ir.I32, 3), ci(b, ir.I32, 4)))
	m.callPrintf(b, "cbv3 %.1f\n", op(b, ir.OpFPExt, ir.F64, call(b, "cbv3", m.Func("cbv3").Sig, faddr(b, "v3dot"), cf(b, ir.F32, 1))))
	m.callPrintf(b, "cbv3ret %.1f\n", call(b, "cbv3ret", m.Func("cbv3ret").Sig, faddr(b, "v3gen")))
	m.callPrintf(b, "cbbig %ld\n", call(b, "cbbig", m.Func("cbbig").Sig, faddr(b, "biggen")))
	m.callPrintf(b, "cbp %.1f\n", call(b, "cbp", m.Func("cbp").Sig, faddr(b, "pbig"), ci(b, ir.I32, 9)))
	arr := alloca(e, 40, 4)
	for i, x := range []int64{5, -3, 9, 0, 12, 7, -8, 1, 4, 2} {
		op(b, ir.OpStore, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, arr, ci(b, ir.I64, int64(4*i))), ci(b, ir.I32, x))
	}
	m.callPrintf(b, "sort %d\n", call(b, "cbsort", m.Func("cbsort").Sig, arr, ci(b, ir.I32, 10), faddr(b, "cmpint")))
	ret(b, ci(b, ir.I32, 0))

	// expected values computed by the same C semantics
	h := int32(0)
	for _, x := range []int32{12, 9, 7, 5, 4, 2, 1, 0, -3, -8} {
		h = h*31 + x
	}
	want := "v3 3.0 321.0\n" +
		"p 7 7.25\n" +
		"big 14320\n" +
		"d2 2.5 1.5\n" +
		"small 997\n" +
		"seven " + itoa((3*1 + 4*2 + 5*3 + 6*4 + 7*5 + 8*6 + 9*7)) + "\n" +
		"plate 4015.5\n" +
		"many " + itoa(1+4+9+16+25+36+49+64+357) + "\n" +
		"cb2 608\n" +
		"cbv3 14.0\n" +
		"cbv3ret 642.0\n" +
		"cbbig 8765\n" +
		"cbp 96234.0\n" +
		"sort " + itoa(int(h)) + "\n"
	expect(t, m.Module, want, 0)

	// The exported function must be visible to dlsym / the dynamic symbol table.
	img, err := Compile(m.Module, Options{})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := exec.LookPath("readelf"); err == nil {
		exe := filepath.Join(t.TempDir(), "prog")
		os.WriteFile(exe, img, 0o755)
		out, _ := exec.Command("readelf", "-W", "--dyn-syms", exe).CombinedOutput()
		if !contains(string(out), " add2") {
			t.Errorf("add2 not exported:\n%s", out)
		}
	}
}

func contains(s, sub string) bool {
	return len(sub) == 0 || len(s) >= len(sub) && (s[:len(sub)] == sub || contains(s[1:], sub))
}
