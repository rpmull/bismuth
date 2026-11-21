// be_bench: compiler/backend/bench_test.go. The same algorithm is written
// as IR (in the shape a frontend plus a basic optimizer would produce) and
// in C; the outputs of bic's and gcc -O1's executables must be identical.
// (Go logs the timings; T has no log, so they are not measured here.)
// Skipped when BIC_TEST_SHORT is set (Go's -short).

import tests.t;
import tests.be_help as h;
import mir.ir;
import std.os;

fn sieveC() : str {
    "#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) \{
	long N = 20000000; int R = 10;
	char *m = calloc(N + 1, 1);
	long total = 0;
	for (int r = 0; r < R; r++) \{
		memset(m, 0, N + 1);
		for (long i = 2; i * i <= N; i++)
			if (!m[i])
				for (long j = i * i; j <= N; j += i) m[j] = 1;
		long c = 0;
		for (long k = 2; k <= N; k++) c += m[k] == 0;
		total += c;
	\}
	printf(\"%ld\\n\", total);
	return 0;
\}
"
}

fn sieveIR() : ir.Module {
    var m = h.newMod();
    let calloc = ref m.importFn("calloc", h.csig([ir.I64, ir.I64], ir.PTR), "");
    let entry = ref m.cmain();
    let N = 20000000;
    let R = 10;
    let outer = ref m.newBlock(ir.BLOCK_PLAIN);
    let ihead = ref m.newBlock(ir.BLOCK_IF);
    let ibody = ref m.newBlock(ir.BLOCK_IF);
    let jhead = ref m.newBlock(ir.BLOCK_IF);
    let jbody = ref m.newBlock(ir.BLOCK_PLAIN);
    let inext = ref m.newBlock(ir.BLOCK_PLAIN);
    let chead = ref m.newBlock(ir.BLOCK_IF);
    let cbody = ref m.newBlock(ir.BLOCK_PLAIN);
    let rnext = ref m.newBlock(ir.BLOCK_IF);
    let exit = ref m.newBlock(ir.BLOCK_RET);

    let n = ref m.ci(entry, ir.I64, N);
    let mem = ref m.call(entry, "calloc", m.m.funcs[calloc].sig, [ref m.ci(entry, ir.I64, N + 1), ref m.ci(entry, ir.I64, 1)]);
    ref m.jump(entry, outer);

    let rep = ref m.phi(outer, ir.I64, [ref m.ci(entry, ir.I64, 0)]);
    let total = ref m.phi(outer, ir.I64, [ref m.ci(entry, ir.I64, 0)]);
    ref m.op3(outer, ir.OP_MEMSET, ir.VOID, mem, ref m.ci(outer, ir.I8, 0), ref m.ci(outer, ir.I64, N + 1));
    ref m.jump(outer, ihead);

    let i = ref m.phi(ihead, ir.I64, [ref m.ci(outer, ir.I64, 2)]);
    let ii = ref m.op2(ihead, ir.OP_MUL, ir.I64, i, i);
    ref m.br(ihead, ref m.icmp(ihead, ir.PRED_SLE, ii, n), ibody, chead);

    let fl = ref m.load(ibody, ir.I8, ref m.ptradd(ibody, mem, i));
    ref m.br(ibody, ref m.icmp(ibody, ir.PRED_EQ, fl, ref m.ci(ibody, ir.I8, 0)), jhead, inext);

    let j = ref m.phi(jhead, ir.I64, [ii]);
    ref m.br(jhead, ref m.icmp(jhead, ir.PRED_SLE, j, n), jbody, inext);

    ref m.store(jbody, ref m.ptradd(jbody, mem, j), ref m.ci(jbody, ir.I8, 1));
    let j2 = ref m.op2(jbody, ir.OP_ADD, ir.I64, j, i);
    ref m.jump(jbody, jhead);
    ref m.addArg(j, j2);

    let i1 = ref m.op2(inext, ir.OP_ADD, ir.I64, i, ref m.ci(inext, ir.I64, 1));
    ref m.jump(inext, ihead);
    ref m.addArg(i, i1);

    let k = ref m.phi(chead, ir.I64, [ref m.ci(ihead, ir.I64, 2)]);
    let cnt = ref m.phi(chead, ir.I64, [ref m.ci(ihead, ir.I64, 0)]);
    ref m.br(chead, ref m.icmp(chead, ir.PRED_SLE, k, n), cbody, rnext);

    let f2 = ref m.load(cbody, ir.I8, ref m.ptradd(cbody, mem, k));
    let z = ref m.op1(cbody, ir.OP_ZEXT, ir.I64, ref m.icmp(cbody, ir.PRED_EQ, f2, ref m.ci(cbody, ir.I8, 0)));
    let cnt2 = ref m.op2(cbody, ir.OP_ADD, ir.I64, cnt, z);
    let k2 = ref m.op2(cbody, ir.OP_ADD, ir.I64, k, ref m.ci(cbody, ir.I64, 1));
    ref m.jump(cbody, chead);
    ref m.addArg(k, k2);
    ref m.addArg(cnt, cnt2);

    let total2 = ref m.op2(rnext, ir.OP_ADD, ir.I64, total, cnt);
    let rep1 = ref m.op2(rnext, ir.OP_ADD, ir.I64, rep, ref m.ci(rnext, ir.I64, 1));
    ref m.br(rnext, ref m.icmp(rnext, ir.PRED_SLT, rep1, ref m.ci(rnext, ir.I64, R)), outer, exit);
    ref m.addArg(rep, rep1);
    ref m.addArg(total, total2);

    ref m.callPrintf(exit, "%ld\n", [total2]);
    ref m.ret(exit, ref m.ci(exit, ir.I32, 0));
    m.m
}

fn nbodyC() : str {
    "#include <stdio.h>
#include <math.h>
#define P 1000
double px[P], py[P], vx[P], vy[P];
int main(void) \{
	for (int k = 0; k < P; k++) \{ px[k] = (k % 37) * 0.1 - 1.8; py[k] = (k % 53) * 0.07 - 1.8; \}
	double dt = 0.001;
	for (int s = 0; s < 200000; s++)
		for (long k = 0; k < P; k++) \{
			double dx = px[k], dy = py[k];
			double r2 = dx * dx + dy * dy + 0.01;
			double inv = 1.0 / (r2 * sqrt(r2));
			vx[k] -= dx * inv * dt;
			vy[k] -= dy * inv * dt;
			px[k] += vx[k] * dt;
			py[k] += vy[k] * dt;
		\}
	double e = 0;
	for (int k = 0; k < P; k++) e += vx[k] * vx[k] + vy[k] * vy[k];
	printf(\"%.6f\\n\", e);
	return 0;
\}
"
}

fn nbodyIR() : ir.Module {
    var m = h.newMod();
    let P = 1000;
    let S = 200000;
    for g in ["px", "py", "vx", "vy"] { ref m.global(g, 8 * P, 16, false, List<u8>()); }
    let entry = ref m.cmain();
    let px = ref m.gaddr(entry, "px");
    let py = ref m.gaddr(entry, "py");
    let vx = ref m.gaddr(entry, "vx");
    let vy = ref m.gaddr(entry, "vy");
    let dt = ref m.cf(entry, ir.F64, f64(0.001));
    let initH = ref m.newBlock(ir.BLOCK_IF);
    let initB = ref m.newBlock(ir.BLOCK_PLAIN);
    let outerH = ref m.newBlock(ir.BLOCK_IF);
    let innerH = ref m.newBlock(ir.BLOCK_IF);
    let innerB = ref m.newBlock(ir.BLOCK_PLAIN);
    let outerL = ref m.newBlock(ir.BLOCK_PLAIN);
    let eH = ref m.newBlock(ir.BLOCK_IF);
    let eB = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(entry, initH);

    let k = ref m.phi(initH, ir.I32, [ref m.ci(entry, ir.I32, 0)]);
    ref m.br(initH, ref m.icmp(initH, ir.PRED_SLT, k, ref m.ci(initH, ir.I32, P)), initB, outerH);
    let off = ref m.op2(initB, ir.OP_SHL, ir.I64, ref m.op1(initB, ir.OP_SEXT, ir.I64, k), ref m.ci(initB, ir.I64, 3));
    let k37 = ref m.op1(initB, ir.OP_SITOFP, ir.F64, ref m.op2(initB, ir.OP_SREM, ir.I32, k, ref m.ci(initB, ir.I32, 37)));
    let x = ref m.op2(initB, ir.OP_FSUB, ir.F64, ref m.op2(initB, ir.OP_FMUL, ir.F64, k37, ref m.cf(initB, ir.F64, f64(0.1))), ref m.cf(initB, ir.F64, f64(1.8)));
    let k53 = ref m.op1(initB, ir.OP_SITOFP, ir.F64, ref m.op2(initB, ir.OP_SREM, ir.I32, k, ref m.ci(initB, ir.I32, 53)));
    let y = ref m.op2(initB, ir.OP_FSUB, ir.F64, ref m.op2(initB, ir.OP_FMUL, ir.F64, k53, ref m.cf(initB, ir.F64, f64(0.07))), ref m.cf(initB, ir.F64, f64(1.8)));
    ref m.store(initB, ref m.ptradd(initB, px, off), x);
    ref m.store(initB, ref m.ptradd(initB, py, off), y);
    ref m.addArg(k, ref m.op2(initB, ir.OP_ADD, ir.I32, k, ref m.ci(initB, ir.I32, 1)));
    ref m.jump(initB, initH);

    let s = ref m.phi(outerH, ir.I32, [ref m.ci(initH, ir.I32, 0)]);
    ref m.br(outerH, ref m.icmp(outerH, ir.PRED_SLT, s, ref m.ci(outerH, ir.I32, S)), innerH, eH);

    let kk = ref m.phi(innerH, ir.I64, [ref m.ci(outerH, ir.I64, 0)]);
    ref m.br(innerH, ref m.icmp(innerH, ir.PRED_SLT, kk, ref m.ci(innerH, ir.I64, P)), innerB, outerL);
    let b = innerB;
    let o = ref m.op2(b, ir.OP_SHL, ir.I64, kk, ref m.ci(b, ir.I64, 3));
    let ppx = ref m.ptradd(b, px, o);
    let ppy = ref m.ptradd(b, py, o);
    let pvx = ref m.ptradd(b, vx, o);
    let pvy = ref m.ptradd(b, vy, o);
    let dx = ref m.load(b, ir.F64, ppx);
    let dy = ref m.load(b, ir.F64, ppy);
    let r2 = ref m.op2(b, ir.OP_FADD, ir.F64, ref m.op2(b, ir.OP_FADD, ir.F64, ref m.op2(b, ir.OP_FMUL, ir.F64, dx, dx), ref m.op2(b, ir.OP_FMUL, ir.F64, dy, dy)), ref m.cf(b, ir.F64, f64(0.01)));
    let inv = ref m.op2(b, ir.OP_FDIV, ir.F64, ref m.cf(b, ir.F64, f64(1.0)), ref m.op2(b, ir.OP_FMUL, ir.F64, r2, ref m.op1(b, ir.OP_FSQRT, ir.F64, r2)));
    let nvx = ref m.op2(b, ir.OP_FSUB, ir.F64, ref m.load(b, ir.F64, pvx), ref m.op2(b, ir.OP_FMUL, ir.F64, ref m.op2(b, ir.OP_FMUL, ir.F64, dx, inv), dt));
    ref m.store(b, pvx, nvx);
    let nvy = ref m.op2(b, ir.OP_FSUB, ir.F64, ref m.load(b, ir.F64, pvy), ref m.op2(b, ir.OP_FMUL, ir.F64, ref m.op2(b, ir.OP_FMUL, ir.F64, dy, inv), dt));
    ref m.store(b, pvy, nvy);
    let lx = ref m.load(b, ir.F64, ppx);
    ref m.store(b, ppx, ref m.op2(b, ir.OP_FADD, ir.F64, lx, ref m.op2(b, ir.OP_FMUL, ir.F64, ref m.load(b, ir.F64, pvx), dt)));
    let ly = ref m.load(b, ir.F64, ppy);
    ref m.store(b, ppy, ref m.op2(b, ir.OP_FADD, ir.F64, ly, ref m.op2(b, ir.OP_FMUL, ir.F64, ref m.load(b, ir.F64, pvy), dt)));
    ref m.addArg(kk, ref m.op2(b, ir.OP_ADD, ir.I64, kk, ref m.ci(b, ir.I64, 1)));
    ref m.jump(b, innerH);
    ref m.addArg(s, ref m.op2(outerL, ir.OP_ADD, ir.I32, s, ref m.ci(outerL, ir.I32, 1)));
    ref m.jump(outerL, outerH);

    let ek = ref m.phi(eH, ir.I64, [ref m.ci(outerH, ir.I64, 0)]);
    let e = ref m.phi(eH, ir.F64, [ref m.cf(outerH, ir.F64, f64(0.0))]);
    ref m.br(eH, ref m.icmp(eH, ir.PRED_SLT, ek, ref m.ci(eH, ir.I64, P)), eB, exit);
    let eo = ref m.op2(eB, ir.OP_SHL, ir.I64, ek, ref m.ci(eB, ir.I64, 3));
    let a = ref m.load(eB, ir.F64, ref m.ptradd(eB, vx, eo));
    let c = ref m.load(eB, ir.F64, ref m.ptradd(eB, vy, eo));
    ref m.addArg(e, ref m.op2(eB, ir.OP_FADD, ir.F64, e, ref m.op2(eB, ir.OP_FADD, ir.F64, ref m.op2(eB, ir.OP_FMUL, ir.F64, a, a), ref m.op2(eB, ir.OP_FMUL, ir.F64, c, c))));
    ref m.addArg(ek, ref m.op2(eB, ir.OP_ADD, ir.I64, ek, ref m.ci(eB, ir.I64, 1)));
    ref m.jump(eB, eH);
    ref m.callPrintf(exit, "%.6f\n", [e]);
    ref m.ret(exit, ref m.ci(exit, ir.I32, 0));
    m.m
}

// short is Go's testing.Short() (BIC_TEST_SHORT set).
fn short() : bool { (os.env("BIC_TEST_SHORT") ?? "") != "" }

fn benchVsGCC(ref t.T tt, str name, ref ir.Module m, view str csrc) {
    if short() {
        ref tt.skip("benchmark");
        return;
    }
    let gcc = h.lookPath("gcc");
    if gcc == "" {
        ref tt.skip("gcc not available");
        return;
    }
    let dir = h.tempDir(tt);
    let cfile = "{dir}/{name}.c";
    h.writeFile(cfile, csrc);
    let cexe = "{dir}/{name}_gcc";
    let cr = h.runArgv([gcc, "-O1", "-fno-math-errno", "-o", cexe, cfile, "-lm"]);
    if !cr.ok || cr.code != 0 {
        ref tt.errorf("gcc: exit {cr.code}\n{cr.out}{cr.err}");
        h.cleanup(dir);
        return;
    }
    if !h.nativeHost(h.testArch()) {
        ref tt.skip("timing needs code native to this machine");
        h.cleanup(dir);
        return;
    }
    var o = h.opts();
    o.optLevel = 2;
    o.arch = h.testArch();
    var ok = true;
    let img = h.compileFor(ref tt, ref m, o, ref ok);
    if !ok {
        h.cleanup(dir);
        return;
    }
    let bexe = h.writeExe(tt, img, "{name}_bic");
    let gout = h.runArgv([cexe]);
    let bout = h.runArgv([bexe]);
    h.cleanup(dir);
    h.cleanup(h.dirOf(bexe));
    if !gout.ok || !bout.ok || gout.code != 0 || bout.code != 0 {
        ref tt.errorf("runs failed: gcc exit {gout.code}, bic exit {bout.code}");
        return;
    }
    if gout.out != bout.out { ref tt.errorf("output mismatch: gcc {h.quote(gout.out)}, bic {h.quote(bout.out)}"); }
}

fn TestBenchSieve(ref t.T tt) {
    var m = sieveIR();
    benchVsGCC(ref tt, "sieve", ref m, sieveC());
}

fn TestBenchNbody(ref t.T tt) {
    var m = nbodyIR();
    benchVsGCC(ref tt, "nbody", ref m, nbodyC());
}
