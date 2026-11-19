package backend

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Benchmarks against gcc -O1: the same algorithm is written as IR (in the
// shape a frontend plus a basic optimizer would produce) and in C. Outputs
// must be identical; timings are logged. Skipped with -short.

const sieveC = `
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) {
	long N = 20000000; int R = 10;
	char *m = calloc(N + 1, 1);
	long total = 0;
	for (int r = 0; r < R; r++) {
		memset(m, 0, N + 1);
		for (long i = 2; i * i <= N; i++)
			if (!m[i])
				for (long j = i * i; j <= N; j += i) m[j] = 1;
		long c = 0;
		for (long k = 2; k <= N; k++) c += m[k] == 0;
		total += c;
	}
	printf("%ld\n", total);
	return 0;
}
`

func sieveIR() *ir.Module {
	m := newMod()
	m.Import("calloc", &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.Ptr, CABI: true}, "")
	f, entry := m.cmain()
	const N, R = 20000000, 10
	outer := f.NewBlock(ir.BlockPlain)
	ihead := f.NewBlock(ir.BlockIf)
	ibody := f.NewBlock(ir.BlockIf)
	jhead := f.NewBlock(ir.BlockIf)
	jbody := f.NewBlock(ir.BlockPlain)
	inext := f.NewBlock(ir.BlockPlain)
	chead := f.NewBlock(ir.BlockIf)
	cbody := f.NewBlock(ir.BlockPlain)
	rnext := f.NewBlock(ir.BlockIf)
	exit := f.NewBlock(ir.BlockRet)

	n := ci(entry, ir.I64, N)
	mem := call(entry, "calloc", m.Func("calloc").Sig, ci(entry, ir.I64, N+1), ci(entry, ir.I64, 1))
	jump(entry, outer)

	rep := phi(outer, ir.I64, ci(entry, ir.I64, 0))
	total := phi(outer, ir.I64, ci(entry, ir.I64, 0))
	op(outer, ir.OpMemset, ir.Void, mem, ci(outer, ir.I8, 0), ci(outer, ir.I64, N+1))
	jump(outer, ihead)

	i := phi(ihead, ir.I64, ci(outer, ir.I64, 2))
	ii := op(ihead, ir.OpMul, ir.I64, i, i)
	br(ihead, icmp(ihead, ir.PredSLE, ii, n), ibody, chead)

	fl := op(ibody, ir.OpLoad, ir.I8, op(ibody, ir.OpPtrAdd, ir.Ptr, mem, i))
	br(ibody, icmp(ibody, ir.PredEQ, fl, ci(ibody, ir.I8, 0)), jhead, inext)

	j := phi(jhead, ir.I64, ii)
	br(jhead, icmp(jhead, ir.PredSLE, j, n), jbody, inext)

	op(jbody, ir.OpStore, ir.Void, op(jbody, ir.OpPtrAdd, ir.Ptr, mem, j), ci(jbody, ir.I8, 1))
	j2 := op(jbody, ir.OpAdd, ir.I64, j, i)
	jump(jbody, jhead)
	j.AddArg(j2)

	i1 := op(inext, ir.OpAdd, ir.I64, i, ci(inext, ir.I64, 1))
	jump(inext, ihead)
	i.AddArg(i1)

	k := phi(chead, ir.I64, ci(ihead, ir.I64, 2))
	cnt := phi(chead, ir.I64, ci(ihead, ir.I64, 0))
	br(chead, icmp(chead, ir.PredSLE, k, n), cbody, rnext)

	f2 := op(cbody, ir.OpLoad, ir.I8, op(cbody, ir.OpPtrAdd, ir.Ptr, mem, k))
	z := op(cbody, ir.OpZExt, ir.I64, icmp(cbody, ir.PredEQ, f2, ci(cbody, ir.I8, 0)))
	cnt2 := op(cbody, ir.OpAdd, ir.I64, cnt, z)
	k2 := op(cbody, ir.OpAdd, ir.I64, k, ci(cbody, ir.I64, 1))
	jump(cbody, chead)
	k.AddArg(k2)
	cnt.AddArg(cnt2)

	total2 := op(rnext, ir.OpAdd, ir.I64, total, cnt)
	rep1 := op(rnext, ir.OpAdd, ir.I64, rep, ci(rnext, ir.I64, 1))
	br(rnext, icmp(rnext, ir.PredSLT, rep1, ci(rnext, ir.I64, R)), outer, exit)
	rep.AddArg(rep1)
	total.AddArg(total2)

	m.callPrintf(exit, "%ld\n", total2)
	ret(exit, ci(exit, ir.I32, 0))
	return m.Module
}

const nbodyC = `
#include <stdio.h>
#include <math.h>
#define P 1000
double px[P], py[P], vx[P], vy[P];
int main(void) {
	for (int k = 0; k < P; k++) { px[k] = (k % 37) * 0.1 - 1.8; py[k] = (k % 53) * 0.07 - 1.8; }
	double dt = 0.001;
	for (int s = 0; s < 200000; s++)
		for (long k = 0; k < P; k++) {
			double dx = px[k], dy = py[k];
			double r2 = dx * dx + dy * dy + 0.01;
			double inv = 1.0 / (r2 * sqrt(r2));
			vx[k] -= dx * inv * dt;
			vy[k] -= dy * inv * dt;
			px[k] += vx[k] * dt;
			py[k] += vy[k] * dt;
		}
	double e = 0;
	for (int k = 0; k < P; k++) e += vx[k] * vx[k] + vy[k] * vy[k];
	printf("%.6f\n", e);
	return 0;
}
`

func nbodyIR() *ir.Module {
	m := newMod()
	const P, S = 1000, 200000
	for _, g := range []string{"px", "py", "vx", "vy"} {
		m.Globals = append(m.Globals, &ir.Global{Name: g, Size: 8 * P, Align: 16})
	}
	f, entry := m.cmain()
	px, py, vx, vy := gaddr(entry, "px"), gaddr(entry, "py"), gaddr(entry, "vx"), gaddr(entry, "vy")
	dt := cf(entry, ir.F64, 0.001)
	initH := f.NewBlock(ir.BlockIf)
	initB := f.NewBlock(ir.BlockPlain)
	outerH := f.NewBlock(ir.BlockIf)
	innerH := f.NewBlock(ir.BlockIf)
	innerB := f.NewBlock(ir.BlockPlain)
	outerL := f.NewBlock(ir.BlockPlain)
	eH := f.NewBlock(ir.BlockIf)
	eB := f.NewBlock(ir.BlockPlain)
	exit := f.NewBlock(ir.BlockRet)
	jump(entry, initH)

	k := phi(initH, ir.I32, ci(entry, ir.I32, 0))
	br(initH, icmp(initH, ir.PredSLT, k, ci(initH, ir.I32, P)), initB, outerH)
	off := op(initB, ir.OpShl, ir.I64, op(initB, ir.OpSExt, ir.I64, k), ci(initB, ir.I64, 3))
	x := op(initB, ir.OpFSub, ir.F64, op(initB, ir.OpFMul, ir.F64, op(initB, ir.OpSIToFP, ir.F64, op(initB, ir.OpSRem, ir.I32, k, ci(initB, ir.I32, 37))), cf(initB, ir.F64, 0.1)), cf(initB, ir.F64, 1.8))
	y := op(initB, ir.OpFSub, ir.F64, op(initB, ir.OpFMul, ir.F64, op(initB, ir.OpSIToFP, ir.F64, op(initB, ir.OpSRem, ir.I32, k, ci(initB, ir.I32, 53))), cf(initB, ir.F64, 0.07)), cf(initB, ir.F64, 1.8))
	op(initB, ir.OpStore, ir.Void, op(initB, ir.OpPtrAdd, ir.Ptr, px, off), x)
	op(initB, ir.OpStore, ir.Void, op(initB, ir.OpPtrAdd, ir.Ptr, py, off), y)
	k.AddArg(op(initB, ir.OpAdd, ir.I32, k, ci(initB, ir.I32, 1)))
	jump(initB, initH)

	s := phi(outerH, ir.I32, ci(initH, ir.I32, 0))
	br(outerH, icmp(outerH, ir.PredSLT, s, ci(outerH, ir.I32, S)), innerH, eH)

	kk := phi(innerH, ir.I64, ci(outerH, ir.I64, 0))
	br(innerH, icmp(innerH, ir.PredSLT, kk, ci(innerH, ir.I64, P)), innerB, outerL)
	b := innerB
	o := op(b, ir.OpShl, ir.I64, kk, ci(b, ir.I64, 3))
	ppx, ppy := op(b, ir.OpPtrAdd, ir.Ptr, px, o), op(b, ir.OpPtrAdd, ir.Ptr, py, o)
	pvx, pvy := op(b, ir.OpPtrAdd, ir.Ptr, vx, o), op(b, ir.OpPtrAdd, ir.Ptr, vy, o)
	dx, dy := op(b, ir.OpLoad, ir.F64, ppx), op(b, ir.OpLoad, ir.F64, ppy)
	r2 := op(b, ir.OpFAdd, ir.F64, op(b, ir.OpFAdd, ir.F64, op(b, ir.OpFMul, ir.F64, dx, dx), op(b, ir.OpFMul, ir.F64, dy, dy)), cf(b, ir.F64, 0.01))
	inv := op(b, ir.OpFDiv, ir.F64, cf(b, ir.F64, 1.0), op(b, ir.OpFMul, ir.F64, r2, op(b, ir.OpFSqrt, ir.F64, r2)))
	nvx := op(b, ir.OpFSub, ir.F64, op(b, ir.OpLoad, ir.F64, pvx), op(b, ir.OpFMul, ir.F64, op(b, ir.OpFMul, ir.F64, dx, inv), dt))
	op(b, ir.OpStore, ir.Void, pvx, nvx)
	nvy := op(b, ir.OpFSub, ir.F64, op(b, ir.OpLoad, ir.F64, pvy), op(b, ir.OpFMul, ir.F64, op(b, ir.OpFMul, ir.F64, dy, inv), dt))
	op(b, ir.OpStore, ir.Void, pvy, nvy)
	op(b, ir.OpStore, ir.Void, ppx, op(b, ir.OpFAdd, ir.F64, op(b, ir.OpLoad, ir.F64, ppx), op(b, ir.OpFMul, ir.F64, op(b, ir.OpLoad, ir.F64, pvx), dt)))
	op(b, ir.OpStore, ir.Void, ppy, op(b, ir.OpFAdd, ir.F64, op(b, ir.OpLoad, ir.F64, ppy), op(b, ir.OpFMul, ir.F64, op(b, ir.OpLoad, ir.F64, pvy), dt)))
	kk.AddArg(op(b, ir.OpAdd, ir.I64, kk, ci(b, ir.I64, 1)))
	jump(b, innerH)
	s.AddArg(op(outerL, ir.OpAdd, ir.I32, s, ci(outerL, ir.I32, 1)))
	jump(outerL, outerH)

	ek := phi(eH, ir.I64, ci(outerH, ir.I64, 0))
	e := phi(eH, ir.F64, cf(outerH, ir.F64, 0))
	br(eH, icmp(eH, ir.PredSLT, ek, ci(eH, ir.I64, P)), eB, exit)
	eo := op(eB, ir.OpShl, ir.I64, ek, ci(eB, ir.I64, 3))
	a := op(eB, ir.OpLoad, ir.F64, op(eB, ir.OpPtrAdd, ir.Ptr, vx, eo))
	c := op(eB, ir.OpLoad, ir.F64, op(eB, ir.OpPtrAdd, ir.Ptr, vy, eo))
	e.AddArg(op(eB, ir.OpFAdd, ir.F64, e, op(eB, ir.OpFAdd, ir.F64, op(eB, ir.OpFMul, ir.F64, a, a), op(eB, ir.OpFMul, ir.F64, c, c))))
	ek.AddArg(op(eB, ir.OpAdd, ir.I64, ek, ci(eB, ir.I64, 1)))
	jump(eB, eH)
	m.callPrintf(exit, "%.6f\n", e)
	ret(exit, ci(exit, ir.I32, 0))
	return m.Module
}

func timeRun(t *testing.T, exe string) (string, time.Duration) {
	t.Helper()
	best := time.Duration(1 << 62)
	var out []byte
	for i := 0; i < 3; i++ {
		start := time.Now()
		o, err := exec.Command(exe).Output()
		d := time.Since(start)
		if err != nil {
			t.Fatalf("%s: %v", exe, err)
		}
		out = o
		if d < best {
			best = d
		}
	}
	return string(out), best
}

func benchVsGCC(t *testing.T, name string, m *ir.Module, csrc string) {
	if testing.Short() {
		t.Skip("benchmark")
	}
	gcc, err := exec.LookPath("gcc")
	if err != nil {
		t.Skip("gcc not available")
	}
	dir := t.TempDir()
	cfile := filepath.Join(dir, name+".c")
	os.WriteFile(cfile, []byte(csrc), 0o644)
	cexe := filepath.Join(dir, name+"_gcc")
	if out, err := exec.Command(gcc, "-O1", "-fno-math-errno", "-o", cexe, cfile, "-lm").CombinedOutput(); err != nil {
		t.Fatalf("gcc: %v\n%s", err, out)
	}
	if !nativeHost(testArch) {
		t.Skip("timing needs code native to this machine")
	}
	img, err := Compile(m, Options{OptLevel: 2, Arch: testArch})
	if err != nil {
		t.Fatal(err)
	}
	bexe := filepath.Join(dir, name+"_bic")
	os.WriteFile(bexe, img, 0o755)
	if d := os.Getenv("BIC_KEEP"); d != "" {
		os.WriteFile(filepath.Join(d, name+"_bic"), img, 0o755)
		os.WriteFile(filepath.Join(d, name+"_gcc"), mustRead(cexe), 0o755)
	}
	gout, gt := timeRun(t, cexe)
	bout, bt := timeRun(t, bexe)
	if gout != bout {
		t.Fatalf("output mismatch: gcc %q, bic %q", gout, bout)
	}
	t.Logf("%s: gcc -O1 %v, bic %v (ratio %.2f)", name, gt, bt, float64(bt)/float64(gt))
}

func mustRead(p string) []byte {
	b, _ := os.ReadFile(p)
	return b
}

func TestBenchSieve(t *testing.T) { benchVsGCC(t, "sieve", sieveIR(), sieveC) }
func TestBenchNbody(t *testing.T) { benchVsGCC(t, "nbody", nbodyIR(), nbodyC) }
