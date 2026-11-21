// be_abi: compiler/backend/abi_test.go. C structs by value against a C
// library built with the host's cc, in both directions.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mbe.backend;

fn abiC() : str {
    "#include <stdio.h>
#include <string.h>
typedef struct \{ float x, y, z; \} V3;
typedef struct \{ int a; double b; \} P;
typedef struct \{ long a, b, c, d; \} Big;
typedef struct \{ double x, y; \} D2;
typedef struct \{ signed char c; short s; \} Small; /* char is unsigned on arm64 */
typedef struct \{ char b[7]; \} Seven;

V3 v3make(float x, float y, float z) \{ V3 v = \{x, y, z\}; return v; \}
float v3sum(V3 v) \{ return v.x * 1 + v.y * 10 + v.z * 100; \}
double psum(P p) \{ return p.a + p.b; \}
P pmake(int a, double b) \{ P p = \{a, b\}; return p; \}
Big bigmake(long a) \{ Big r = \{a, a + 1, a + 2, a + 3\}; return r; \}
long bigsum(Big b) \{ return b.a + 10 * b.b + 100 * b.c + 1000 * b.d; \}
D2 d2swap(D2 d) \{ D2 r = \{d.y, d.x\}; return r; \}
int smallsum(Small s) \{ return s.c + s.s; \}
Small smallmake(int c, int s) \{ Small r = \{(signed char)c, (short)s\}; return r; \}
int sevensum(Seven s) \{ int t = 0; for (int i = 0; i < 7; i++) t += s.b[i] * (i + 1); return t; \}
Seven sevenmake(int k) \{ Seven s; for (int i = 0; i < 7; i++) s.b[i] = k + i; return s; \}
/* INT registers exhausted: P goes to memory */
double plate(long a, long b, long c, long d, long e, P p) \{ return a + b + c + d + e + p.a * 1000 + p.b; \}
long many(long a1, long a2, long a3, long a4, long a5, long a6, long a7, long a8,
          double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, double d9, double d10) \{
	return a1 + 2*a2 + 3*a3 + 4*a4 + 5*a5 + 6*a6 + 7*a7 + 8*a8 +
		(long)(d1 + 2*d2 + 3*d3 + 4*d4 + 5*d5 + 6*d6 + 7*d7 + 8*d8 + 9*d9 + 10*d10);
\}
/* callbacks into Bismuth-compiled code */
int cb2(int (*f)(int, int), int a, int b) \{ return f(a, b) * 2; \}
float cbv3(float (*f)(V3), float x) \{ V3 v = \{x, x + 1, x + 2\}; return f(v); \}
double cbv3ret(V3 (*f)(float)) \{ V3 v = f(2.0f); return v.x + v.y * 10 + v.z * 100; \}
long cbbig(Big (*f)(long)) \{ Big b = f(5); return b.a + b.b * 10 + b.c * 100 + b.d * 1000; \}
double cbp(double (*f)(P, Big), int a) \{ P p = \{a, 0.5\}; Big b = \{1, 2, 3, 4\}; return f(p, b); \}
int cbsort(int *xs, int n, int (*cmp)(const void *, const void *)) \{
	qsort(xs, n, sizeof(int), cmp);
	int h = 0; for (int i = 0; i < n; i++) h = h * 31 + xs[i]; return h;
\}
"
}

// buildCLib compiles src into a shared library for the architecture the
// tests compile for: with the host's cc, or aarch64-linux-gnu-gcc when
// arm64 code runs under qemu-aarch64. "" when the test was skipped or
// failed.
fn buildCLib(ref t.T tt, view str src, str arch) : str {
    var ccName = "cc";
    if arch == "arm64" && !h.nativeHost("arm64") {
        ccName = "aarch64-linux-gnu-gcc";
    } else if arch == "" && !h.nativeHost("amd64") {
        ref tt.skip("x86-64 Linux code doesn't run on this machine");
        return "";
    }
    let cc = h.lookPath(ccName);
    if cc == "" {
        ref tt.skip("no C compiler ({ccName})");
        return "";
    }
    let dir = h.tempDir(tt);
    let c = "{dir}/abi.c";
    let so = "{dir}/libabi.so";
    h.writeFile(c, "#include <stdlib.h>\n{src}");
    let r = h.runArgv([cc, "-O2", "-shared", "-fPIC", "-o", so, c]);
    if !r.ok || r.code != 0 {
        ref tt.errorf("cc: exit {r.code}\n{r.out}{r.err}");
        return "";
    }
    so
}

// AI is Go's ir.ArgInfo.
struct AI {
    int class;
    int size;
    int c0;
    int c1;
    int align;
    int hfaN;
    int hfaElem;
    List<int> hfaOff;
}

fn sc() : AI { AI { class: ir.ARG_SCALAR, size: 0, c0: 0, c1: 0, align: 0, hfaN: 0, hfaElem: ir.VOID, hfaOff: List<int>() } }

fn structRegs(int size, int c0, int c1) : AI {
    var a = sc();
    a.class = ir.ARG_STRUCTREGS;
    a.size = size;
    a.c0 = c0;
    a.c1 = c1;
    a
}

fn structMem(int size) : AI {
    var a = sc();
    a.class = ir.ARG_STRUCTMEM;
    a.size = size;
    a
}

// hfaOffs is the member offsets of the ir.HFA of n contiguous members of
// type t.
fn hfaOffs(int n, int t) : List<int> {
    var o = List<int>();
    var i = 0;
    while i < 4 {
        ref o.push(if i < n { i * ir.size(t) } else { 0 });
        i += 1;
    }
    o
}

// withHFA adds HFA information (used by AArch64) to a struct argument.
fn withHFA(view AI a0, int n, int t) : AI {
    var a = a0;
    a.hfaN = n;
    a.hfaElem = t;
    a.hfaOff = hfaOffs(n, t);
    a
}

fn withAlign(view AI a0, int align) : AI {
    var a = a0;
    a.align = align;
    a
}

// setArgInfo gives s one ArgInfo per parameter.
fn setArgInfo(ref ir.Sig s, view List<AI> ais) {
    ref s.aiClass.clear();
    ref s.aiSize.clear();
    ref s.aiC0.clear();
    ref s.aiC1.clear();
    ref s.aiAlign.clear();
    ref s.aiHfaN.clear();
    ref s.aiHfaElem.clear();
    ref s.aiHfaOff.clear();
    for a in ais { ref s.addArgInfo(a.class, a.size, a.c0, a.c1, a.align, a.hfaN, a.hfaElem, a.hfaOff); }
}

fn withArgs(view ir.Sig s0, view List<AI> ais) : ir.Sig {
    var s = s0;
    setArgInfo(ref s, ais);
    s
}

// retStruct makes s return a struct of size bytes in registers.
fn retStruct(view ir.Sig s0, int size, int c0, int c1, int hfaN, int hfaElem) : ir.Sig {
    var s = s0;
    s.retStruct = true;
    s.retSize = size;
    s.retC0 = c0;
    s.retC1 = c1;
    s.retHfaN = hfaN;
    s.retHfaElem = hfaElem;
    if hfaN > 0 { s.retHfaOff = hfaOffs(hfaN, hfaElem); }
    s
}

fn retMem(view ir.Sig s0) : ir.Sig {
    var s = s0;
    s.retMem = true;
    s
}

fn exportC(ref h.Mod m, str name, view List<int> params, int ret) : int {
    let f = ref m.newFunc(name, params, ret);
    m.m.funcs[f].abi = ir.ABI_C;
    m.m.funcs[f].linkage = ir.LINK_EXPORT;
    m.m.funcs[f].sig.cabi = true;
    f
}

fn cfn(ref h.Mod m, str name, view List<int> params, int ret) : int {
    let f = ref m.newFunc(name, params, ret);
    m.m.funcs[f].abi = ir.ABI_C;
    m.m.funcs[f].sig.cabi = true;
    f
}

fn TestCStructABI(ref t.T tt) { cStructABI(ref tt, h.testArch()); }

fn cStructABI(ref t.T tt, str arch) {
    let so = buildCLib(ref tt, abiC(), arch);
    if so == "" { return; }
    var m = h.newMod();
    ref m.m.libs.push(so);
    let S = ir.CLASS_SSE;
    let I = ir.CLASS_INT;
    let sigV3make = retStruct(h.csig([ir.F32, ir.F32, ir.F32], ir.VOID), 12, S, S, 3, ir.F32);
    let sigV3sum = withArgs(h.csig([ir.PTR], ir.F32), [withHFA(structRegs(12, S, S), 3, ir.F32)]);
    let sigPsum = withArgs(h.csig([ir.PTR], ir.F64), [structRegs(16, I, S)]);
    let sigPmake = retStruct(h.csig([ir.I32, ir.F64], ir.VOID), 16, I, S, 0, ir.VOID);
    let sigBigmake = retMem(h.csig([ir.PTR, ir.I64], ir.VOID));
    let sigBigsum = withArgs(h.csig([ir.PTR], ir.I64), [structMem(32)]);
    let sigD2swap = retStruct(withArgs(h.csig([ir.PTR], ir.VOID), [withHFA(structRegs(16, S, S), 2, ir.F64)]), 16, S, S, 2, ir.F64);
    let sigSmallsum = withArgs(h.csig([ir.PTR], ir.I32), [structRegs(4, I, I)]);
    let sigSmallmake = retStruct(h.csig([ir.I32, ir.I32], ir.VOID), 4, I, I, 0, ir.VOID);
    let sigSevensum = withArgs(h.csig([ir.PTR], ir.I32), [structRegs(7, I, I)]);
    let sigSevenmake = retStruct(h.csig([ir.I32], ir.VOID), 7, I, I, 0, ir.VOID);
    let sigPlate = withArgs(h.csig([ir.I64, ir.I64, ir.I64, ir.I64, ir.I64, ir.PTR], ir.F64), [sc(), sc(), sc(), sc(), sc(), structRegs(16, I, S)]);
    var manyP = List<int>();
    var i = 0;
    while i < 8 {
        ref manyP.push(ir.I64);
        i += 1;
    }
    i = 0;
    while i < 10 {
        ref manyP.push(ir.F64);
        i += 1;
    }
    let sigMany = h.csig(manyP, ir.I64);
    ref m.importFn("v3make", sigV3make, so);
    ref m.importFn("v3sum", sigV3sum, so);
    ref m.importFn("psum", sigPsum, so);
    ref m.importFn("pmake", sigPmake, so);
    ref m.importFn("bigmake", sigBigmake, so);
    ref m.importFn("bigsum", sigBigsum, so);
    ref m.importFn("d2swap", sigD2swap, so);
    ref m.importFn("smallsum", sigSmallsum, so);
    ref m.importFn("smallmake", sigSmallmake, so);
    ref m.importFn("sevensum", sigSevensum, so);
    ref m.importFn("sevenmake", sigSevenmake, so);
    ref m.importFn("plate", sigPlate, so);
    ref m.importFn("many", sigMany, so);

    // Exported Bismuth functions called back from C.
    // int add2(int a, int b) { return a*100 + b; }
    exportC(ref m, "add2", [ir.I32, ir.I32], ir.I32);
    var b = m.entry();
    ref m.ret(b, ref m.op2(b, ir.OP_ADD, ir.I32, ref m.op2(b, ir.OP_MUL, ir.I32, m.param(0), ref m.ci(b, ir.I32, 100)), m.param(1)));
    // float v3dot(V3 v) — struct in registers, received as pointer
    let v3dot = cfn(ref m, "v3dot", [ir.PTR], ir.F32);
    setArgInfo(ref m.m.funcs[v3dot].sig, [withHFA(structRegs(12, S, S), 3, ir.F32)]);
    b = m.entry();
    var p = m.param(0);
    let x = ref m.load(b, ir.F32, p);
    let y = ref m.load(b, ir.F32, ref m.ptradd(b, p, ref m.ci(b, ir.I64, 4)));
    let z = ref m.load(b, ir.F32, ref m.ptradd(b, p, ref m.ci(b, ir.I64, 8)));
    let xy = ref m.op2(b, ir.OP_FADD, ir.F32, x, ref m.op2(b, ir.OP_FMUL, ir.F32, y, ref m.cf(b, ir.F32, f64(2.0))));
    ref m.ret(b, ref m.op2(b, ir.OP_FADD, ir.F32, xy, ref m.op2(b, ir.OP_FMUL, ir.F32, z, ref m.cf(b, ir.F32, f64(3.0)))));
    // V3 v3gen(float s) — returns a small struct in xmm0/xmm1; last param is the buffer
    let v3gen = ref m.newFunc("v3gen", [ir.F32, ir.PTR], ir.VOID);
    m.m.funcs[v3gen].abi = ir.ABI_C;
    m.m.funcs[v3gen].sig = retStruct(h.csig([ir.F32], ir.VOID), 12, S, S, 3, ir.F32);
    b = m.entry();
    let s = m.param(0);
    let buf0 = m.param(1);
    ref m.store(b, buf0, s);
    ref m.store(b, ref m.ptradd(b, buf0, ref m.ci(b, ir.I64, 4)), ref m.op2(b, ir.OP_FMUL, ir.F32, s, ref m.cf(b, ir.F32, f64(2.0))));
    ref m.store(b, ref m.ptradd(b, buf0, ref m.ci(b, ir.I64, 8)), ref m.op2(b, ir.OP_FMUL, ir.F32, s, ref m.cf(b, ir.F32, f64(3.0))));
    ref m.ret(b, -1);
    // Big biggen(long k) — sret in rdi (x8 on arm64), returned in rax
    let biggen = ref m.newFunc("biggen", [ir.PTR, ir.I64], ir.VOID);
    m.m.funcs[biggen].abi = ir.ABI_C;
    m.m.funcs[biggen].sig = retMem(h.csig([ir.PTR, ir.I64], ir.VOID));
    b = m.entry();
    let sret = m.param(0);
    let k = m.param(1);
    i = 0;
    while i < 4 {
        ref m.store(b, ref m.ptradd(b, sret, ref m.ci(b, ir.I64, 8 * i)), ref m.op2(b, ir.OP_ADD, ir.I64, k, ref m.ci(b, ir.I64, i)));
        i += 1;
    }
    ref m.ret(b, -1);
    // double pbig(P p, Big b) — P in regs, Big in memory
    let pbig = cfn(ref m, "pbig", [ir.PTR, ir.PTR], ir.F64);
    setArgInfo(ref m.m.funcs[pbig].sig, [structRegs(16, I, S), structMem(32)]);
    b = m.entry();
    p = m.param(0);
    let bg = m.param(1);
    let a = ref m.op1(b, ir.OP_SITOFP, ir.F64, ref m.load(b, ir.I32, p));
    let pb = ref m.load(b, ir.F64, ref m.ptradd(b, p, ref m.ci(b, ir.I64, 8)));
    var sum = ref m.op2(b, ir.OP_FADD, ir.F64, a, pb);
    i = 0;
    while i < 4 {
        let xi = ref m.op1(b, ir.OP_SITOFP, ir.F64, ref m.load(b, ir.I64, ref m.ptradd(b, bg, ref m.ci(b, ir.I64, 8 * i))));
        sum = ref m.op2(b, ir.OP_FADD, ir.F64, ref m.op2(b, ir.OP_FMUL, ir.F64, sum, ref m.cf(b, ir.F64, f64(10.0))), xi);
        i += 1;
    }
    ref m.ret(b, sum);
    // int cmpint(const void*, const void*) for qsort (descending)
    cfn(ref m, "cmpint", [ir.PTR, ir.PTR], ir.I32);
    b = m.entry();
    let cx = ref m.load(b, ir.I32, m.param(0));
    let cy = ref m.load(b, ir.I32, m.param(1));
    let gt = ref m.op1(b, ir.OP_ZEXT, ir.I32, ref m.icmp(b, ir.PRED_SGT, cx, cy));
    let lt = ref m.op1(b, ir.OP_ZEXT, ir.I32, ref m.icmp(b, ir.PRED_SLT, cx, cy));
    ref m.ret(b, ref m.op2(b, ir.OP_SUB, ir.I32, lt, gt));
    let sigCb2 = h.csig([ir.PTR, ir.I32, ir.I32], ir.I32);
    let sigCbv3 = h.csig([ir.PTR, ir.F32], ir.F32);
    let sigCbv3ret = h.csig([ir.PTR], ir.F64);
    let sigCbbig = h.csig([ir.PTR], ir.I64);
    let sigCbp = h.csig([ir.PTR, ir.I32], ir.F64);
    let sigCbsort = h.csig([ir.PTR, ir.I32, ir.PTR], ir.I32);
    ref m.importFn("cb2", sigCb2, so);
    ref m.importFn("cbv3", sigCbv3, so);
    ref m.importFn("cbv3ret", sigCbv3ret, so);
    ref m.importFn("cbbig", sigCbbig, so);
    ref m.importFn("cbp", sigCbp, so);
    ref m.importFn("cbsort", sigCbsort, so);

    b = ref m.cmain();
    let e = m.entry();
    let buf = ref m.alloca(e, 16, 8);
    let buf2 = ref m.alloca(e, 32, 8);
    let buf3 = ref m.alloca(e, 16, 8);
    // V3 v = v3make(1,2,3); v3sum(v)
    ref m.call(b, "v3make", sigV3make, [ref m.cf(b, ir.F32, f64(1.0)), ref m.cf(b, ir.F32, f64(2.0)), ref m.cf(b, ir.F32, f64(3.0)), buf]);
    let vx = ref m.op1(b, ir.OP_FPEXT, ir.F64, ref m.load(b, ir.F32, ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 8))));
    let vs = ref m.op1(b, ir.OP_FPEXT, ir.F64, ref m.call(b, "v3sum", sigV3sum, [buf]));
    ref m.callPrintf(b, "v3 %.1f %.1f\n", [vx, vs]);
    // P
    ref m.call(b, "pmake", sigPmake, [ref m.ci(b, ir.I32, 7), ref m.cf(b, ir.F64, f64(0.25)), buf]);
    let pa = ref m.load(b, ir.I32, buf);
    let ps = ref m.call(b, "psum", sigPsum, [buf]);
    ref m.callPrintf(b, "p %d %.2f\n", [pa, ps]);
    // Big
    ref m.call(b, "bigmake", sigBigmake, [buf2, ref m.ci(b, ir.I64, 10)]);
    let bs = ref m.call(b, "bigsum", sigBigsum, [buf2]);
    ref m.callPrintf(b, "big %ld\n", [bs]);
    // D2 swap
    ref m.store(b, buf, ref m.cf(b, ir.F64, f64(1.5)));
    ref m.store(b, ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 8)), ref m.cf(b, ir.F64, f64(2.5)));
    ref m.call(b, "d2swap", sigD2swap, [buf, buf3]);
    let d0 = ref m.load(b, ir.F64, buf3);
    let d1 = ref m.load(b, ir.F64, ref m.ptradd(b, buf3, ref m.ci(b, ir.I64, 8)));
    ref m.callPrintf(b, "d2 %.1f %.1f\n", [d0, d1]);
    // Small / Seven
    ref m.call(b, "smallmake", sigSmallmake, [ref m.ci(b, ir.I32, -3), ref m.ci(b, ir.I32, 1000), buf]);
    let ss = ref m.call(b, "smallsum", sigSmallsum, [buf]);
    ref m.callPrintf(b, "small %d\n", [ss]);
    ref m.call(b, "sevenmake", sigSevenmake, [ref m.ci(b, ir.I32, 3), buf3]);
    let s7 = ref m.call(b, "sevensum", sigSevensum, [buf3]);
    ref m.callPrintf(b, "seven %d\n", [s7]);
    // struct to memory when int registers run out
    ref m.call(b, "pmake", sigPmake, [ref m.ci(b, ir.I32, 4), ref m.cf(b, ir.F64, f64(0.5)), buf]);
    let pl = ref m.call(b, "plate", sigPlate, [ref m.ci(b, ir.I64, 1), ref m.ci(b, ir.I64, 2), ref m.ci(b, ir.I64, 3), ref m.ci(b, ir.I64, 4), ref m.ci(b, ir.I64, 5), buf]);
    ref m.callPrintf(b, "plate %.1f\n", [pl]);
    var margs = List<int>();
    i = 0;
    while i < 8 {
        ref margs.push(ref m.ci(b, ir.I64, i + 1));
        i += 1;
    }
    i = 0;
    while i < 10 {
        ref margs.push(ref m.cf(b, ir.F64, f64(i) + 0.5));
        i += 1;
    }
    let mn = ref m.call(b, "many", sigMany, margs);
    ref m.callPrintf(b, "many %ld\n", [mn]);
    // callbacks
    let r1 = ref m.call(b, "cb2", sigCb2, [ref m.faddr(b, "add2"), ref m.ci(b, ir.I32, 3), ref m.ci(b, ir.I32, 4)]);
    ref m.callPrintf(b, "cb2 %d\n", [r1]);
    let r2 = ref m.op1(b, ir.OP_FPEXT, ir.F64, ref m.call(b, "cbv3", sigCbv3, [ref m.faddr(b, "v3dot"), ref m.cf(b, ir.F32, f64(1.0))]));
    ref m.callPrintf(b, "cbv3 %.1f\n", [r2]);
    let r3 = ref m.call(b, "cbv3ret", sigCbv3ret, [ref m.faddr(b, "v3gen")]);
    ref m.callPrintf(b, "cbv3ret %.1f\n", [r3]);
    let r4 = ref m.call(b, "cbbig", sigCbbig, [ref m.faddr(b, "biggen")]);
    ref m.callPrintf(b, "cbbig %ld\n", [r4]);
    let r5 = ref m.call(b, "cbp", sigCbp, [ref m.faddr(b, "pbig"), ref m.ci(b, ir.I32, 9)]);
    ref m.callPrintf(b, "cbp %.1f\n", [r5]);
    let arr = ref m.alloca(e, 40, 4);
    i = 0;
    for xv in [5, -3, 9, 0, 12, 7, -8, 1, 4, 2] {
        ref m.store(b, ref m.ptradd(b, arr, ref m.ci(b, ir.I64, 4 * i)), ref m.ci(b, ir.I32, xv));
        i += 1;
    }
    let r6 = ref m.call(b, "cbsort", sigCbsort, [arr, ref m.ci(b, ir.I32, 10), ref m.faddr(b, "cmpint")]);
    ref m.callPrintf(b, "sort %d\n", [r6]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));

    // expected values computed by the same C semantics
    var hv = 0;
    for xv in [12, 9, 7, 5, 4, 2, 1, 0, -3, -8] { hv = ir.normInt(ir.I32, hv * 31 + xv); }
    let want = "v3 3.0 321.0\np 7 7.25\nbig 14320\nd2 2.5 1.5\nsmall 997\nseven {3 * 1 + 4 * 2 + 5 * 3 + 6 * 4 + 7 * 5 + 8 * 6 + 9 * 7}\nplate 4015.5\nmany {1 + 4 + 9 + 16 + 25 + 36 + 49 + 64 + 357}\ncb2 608\ncbv3 14.0\ncbv3ret 642.0\ncbbig 8765\ncbp 96234.0\nsort {hv}\n";
    var mcopy = m.m;
    h.expectArch(ref tt, ref m.m, want, 0, arch);
    h.cleanup(h.dirOf(so));

    // The exported function must be visible to dlsym / the dynamic symbol table.
    var o = h.opts();
    o.arch = arch;
    var ok = true;
    let img = h.compileFor(ref tt, ref mcopy, o, ref ok);
    if !ok { return; }
    if h.lookPath("readelf") != "" {
        let exe = h.writeExe(tt, img, "prog");
        let r = h.runArgv(["readelf", "-W", "--dyn-syms", exe]);
        h.cleanup(h.dirOf(exe));
        if !r.out.contains(" add2") { ref tt.errorf("add2 not exported:\n{r.out}{r.err}"); }
    }
}
