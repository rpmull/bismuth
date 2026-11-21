// be_aapcs: compiler/backend/abi_aapcs_test.go. More C structs by value,
// in both directions, aimed at the AAPCS64 rules (HFAs of up to four
// members in V registers whatever their size, 16-byte aligned structs
// starting at an even X register, structs going to the stack once
// registers run out, by-reference copies, partial last registers) and run
// on x86-64 too, where the same signatures follow the SysV classes.

import tests.t;
import tests.be_help as h;
import tests.be_abi as abi;
import mir.ir;

fn abiAAPCSC() : str {
    "typedef struct \{ double a, b, c, d; \} D4;
typedef struct \{ float a, b, c, d; \} F4;
typedef struct \{ float x; double y; \} FD;
typedef struct \{ _Alignas(16) long a; long b; \} A16;
typedef struct \{ int a, b, c; \} I3;
typedef struct \{ float a; _Alignas(8) float b; \} FP;

D4 d4make(double x) \{ D4 r = \{x, x * 2, x * 3, x * 4\}; return r; \}
double d4dot(D4 p, D4 q) \{ return p.a * q.a + p.b * q.b + p.c * q.c + p.d * q.d; \}
F4 f4add(F4 p, F4 q) \{ F4 r = \{p.a + q.a, p.b + q.b, p.c + q.c, p.d + q.d\}; return r; \}
FD fdmake(float x, double y) \{ FD r = \{x, y\}; return r; \}
double fdsum(FD s, int k) \{ return s.x + s.y * k; \}
long a16sum(long x, A16 s, long y) \{ return x + s.a * 10 + s.b * 100 + y * 1000; \}
I3 i3make(int k) \{ I3 r = \{k, k + 1, k + 2\}; return r; \}
long i3sum(I3 s) \{ return s.a + s.b * 10 + s.c * 100; \}
FP fpmake(float a, float b) \{ FP r = \{a, b\}; return r; \}
float fpsum(FP s) \{ return s.a + s.b * 10; \}
/* d1..d6 take six V registers, so D4 goes to the stack, and so do d7 and f */
double hfaspill(double d1, double d2, double d3, double d4, double d5, double d6, D4 s, double d7, F4 f) \{
	return d1 + 2 * d2 + 3 * d3 + 4 * d4 + 5 * d5 + 6 * d6 + 100 * (s.a + 2 * s.b + 3 * s.c + 4 * s.d) + 10000 * d7 + f.a + f.d;
\}
/* a1..a7 take seven X registers, so I3 (two) goes to the stack, and so does a8 */
long gprspill(long a1, long a2, long a3, long a4, long a5, long a6, long a7, I3 s, long a8) \{
	return a1 + 2 * a2 + 3 * a3 + 4 * a4 + 5 * a5 + 6 * a6 + 7 * a7 + 1000 * i3sum(s) + 1000000 * a8;
\}
/* callbacks into Bismuth-compiled code */
double cbd4(D4 (*f)(D4, double)) \{ D4 p = \{1, 2, 3, 4\}; D4 r = f(p, 0.5); return r.a + 10 * r.b + 100 * r.c + 1000 * r.d; \}
long cbi3(I3 (*f)(long, A16, F4)) \{ A16 a = \{3, 4\}; F4 q = \{1, 2, 3, 4\}; I3 r = f(7, a, q); return r.a + 100L * r.b + 10000L * r.c; \}
double cbspill(double (*f)(double, double, double, double, double, double, D4, double,
                           long, long, long, long, long, long, long, I3, long)) \{
	D4 s = \{1, 2, 3, 4\};
	I3 t = \{5, 6, 7\};
	return f(1, 2, 3, 4, 5, 6, s, 7, 1, 2, 3, 4, 5, 6, 7, t, 8);
\}
F4 cbf4(F4 (*f)(F4, F4)) \{ F4 p = \{1, 2, 3, 4\}, q = \{0.5f, 0.25f, 2, 8\}; return f(p, q); \}
"
}

fn ptrAt(ref h.Mod m, int b, int p, int off) : int {
    if off == 0 { return p; }
    ref m.ptradd(b, p, ref m.ci(b, ir.I64, off))
}

fn ld(ref h.Mod m, int b, int t, int p, int off) : int { ref m.load(b, t, ptrAt(ref m, b, p, off)) }

fn st(ref h.Mod m, int b, int p, int off, int v) { ref m.store(b, ptrAt(ref m, b, p, off), v); }

// wsum returns sum(k_i * x_i) for float values x_i.
fn wsum(ref h.Mod m, int b, int t, view List<int> xs, view List<f64> ks) : int {
    var s = -1;
    var i = 0;
    while i < xs.len() {
        let term = ref m.op2(b, ir.OP_FMUL, t, xs[i], ref m.cf(b, t, ks[i]));
        s = if s < 0 { term } else { ref m.op2(b, ir.OP_FADD, t, s, term) };
        i += 1;
    }
    s
}

// isum returns sum(k_i * x_i) for i64 values x_i.
fn isum(ref h.Mod m, int b, view List<int> xs, view List<int> ks) : int {
    var s = -1;
    var i = 0;
    while i < xs.len() {
        let term = ref m.op2(b, ir.OP_MUL, ir.I64, xs[i], ref m.ci(b, ir.I64, ks[i]));
        s = if s < 0 { term } else { ref m.op2(b, ir.OP_ADD, ir.I64, s, term) };
        i += 1;
    }
    s
}

fn retMemD4(view List<int> params) : ir.Sig {
    var ps = List<int>();
    ref ps.push(ir.PTR);
    for p in params { ref ps.push(p); }
    var s = h.csig(ps, ir.VOID);
    s.retMem = true;
    s.retSize = 32;
    s.retHfaN = 4;
    s.retHfaElem = ir.F64;
    s.retHfaOff = abi.hfaOffs(4, ir.F64);
    s
}

// export defines a C-ABI function with the given signature (not exported).
fn export(ref h.Mod m, str name, view List<int> params, int ret, view ir.Sig sig) : int {
    let f = ref m.newFunc(name, params, ret);
    m.m.funcs[f].abi = ir.ABI_C;
    m.m.funcs[f].sig = sig;
    f
}

fn fl(view List<int> xs) : List<f64> {
    var r = List<f64>();
    for x in xs { ref r.push(f64(x)); }
    r
}

fn TestCStructABIAAPCS(ref t.T tt) { cStructABIAAPCS(ref tt, h.testArch()); }

fn cStructABIAAPCS(ref t.T tt, str arch) {
    let so = abi.buildCLib(ref tt, abiAAPCSC(), arch);
    if so == "" { return; }
    var m = h.newMod();
    ref m.m.libs.push(so);
    let S = ir.CLASS_SSE;
    let I = ir.CLASS_INT;
    let ptr = ir.PTR;
    let f32 = ir.F32;
    let f64t = ir.F64;
    let i32 = ir.I32;
    let i64 = ir.I64;
    let d4 = abi.withHFA(abi.withAlign(abi.structMem(32), 8), 4, f64t);
    let f4 = abi.withHFA(abi.withAlign(abi.structRegs(16, S, S), 4), 4, f32);
    let fd = abi.withAlign(abi.structRegs(16, S, S), 8);
    let a16 = abi.withAlign(abi.structRegs(16, I, I), 16);
    let i3 = abi.withAlign(abi.structRegs(12, I, I), 4);
    var fp = abi.withAlign(abi.structRegs(16, S, S), 8);
    fp.hfaN = 2;
    fp.hfaElem = f32;
    fp.hfaOff = [0, 8, 0, 0];
    let sc = abi.sc();

    let sD4make = retMemD4([f64t]);
    let sD4dot = abi.withArgs(h.csig([ptr, ptr], f64t), [d4, d4]);
    let sF4add = abi.withArgs(abi.retStruct(h.csig([ptr, ptr], ir.VOID), 16, S, S, 4, f32), [f4, f4]);
    let sFdmake = abi.retStruct(h.csig([f32, f64t], ir.VOID), 16, S, S, 0, ir.VOID);
    let sFdsum = abi.withArgs(h.csig([ptr, i32], f64t), [fd, sc]);
    let sA16sum = abi.withArgs(h.csig([i64, ptr, i64], i64), [sc, a16, sc]);
    let sI3make = abi.retStruct(h.csig([i32], ir.VOID), 12, I, I, 0, ir.VOID);
    let sI3sum = abi.withArgs(h.csig([ptr], i64), [i3]);
    var sFpmake = abi.retStruct(h.csig([f32, f32], ir.VOID), 16, S, S, 0, ir.VOID);
    sFpmake.retHfaN = 2;
    sFpmake.retHfaElem = f32;
    sFpmake.retHfaOff = [0, 8, 0, 0];
    let sFpsum = abi.withArgs(h.csig([ptr], f32), [fp]);
    let sHfaspill = abi.withArgs(h.csig([f64t, f64t, f64t, f64t, f64t, f64t, ptr, f64t, ptr], f64t), [sc, sc, sc, sc, sc, sc, d4, sc, f4]);
    let sGprspill = abi.withArgs(h.csig([i64, i64, i64, i64, i64, i64, i64, ptr, i64], i64), [sc, sc, sc, sc, sc, sc, sc, i3, sc]);
    let sCbd4 = h.csig([ptr], f64t);
    let sCbi3 = h.csig([ptr], i64);
    let sCbspill = h.csig([ptr], f64t);
    let sCbf4 = abi.retStruct(h.csig([ptr], ir.VOID), 16, S, S, 4, f32);
    ref m.importFn("d4make", sD4make, so);
    ref m.importFn("d4dot", sD4dot, so);
    ref m.importFn("f4add", sF4add, so);
    ref m.importFn("fdmake", sFdmake, so);
    ref m.importFn("fdsum", sFdsum, so);
    ref m.importFn("a16sum", sA16sum, so);
    ref m.importFn("i3make", sI3make, so);
    ref m.importFn("i3sum", sI3sum, so);
    ref m.importFn("fpmake", sFpmake, so);
    ref m.importFn("fpsum", sFpsum, so);
    ref m.importFn("hfaspill", sHfaspill, so);
    ref m.importFn("gprspill", sGprspill, so);
    ref m.importFn("cbd4", sCbd4, so);
    ref m.importFn("cbi3", sCbi3, so);
    ref m.importFn("cbspill", sCbspill, so);
    ref m.importFn("cbf4", sCbf4, so);

    // D4 d4scale(D4 p, double k): an HFA over 16 bytes in and out (V0..V3
    // both ways on arm64, memory on x86-64).
    var sD4scale = abi.withArgs(h.csig([ptr, ptr, f64t], ir.VOID), [sc, d4, sc]);
    sD4scale.retMem = true;
    sD4scale.retSize = 32;
    sD4scale.retHfaN = 4;
    sD4scale.retHfaElem = f64t;
    sD4scale.retHfaOff = abi.hfaOffs(4, f64t);
    export(ref m, "d4scale", [ptr, ptr, f64t], ir.VOID, sD4scale);
    var b = m.entry();
    var out = m.param(0);
    var p = m.param(1);
    let k = m.param(2);
    var i = 0;
    while i < 4 {
        let x = ld(ref m, b, f64t, p, 8 * i);
        st(ref m, b, out, 8 * i, ref m.op2(b, ir.OP_FMUL, f64t, x, k));
        i += 1;
    }
    ref m.ret(b, -1);
    // I3 i3gen(long x, A16 a, F4 q): a 12-byte result in X0/X1, a 16-byte
    // aligned struct at an even register pair, an HFA argument.
    let sI3gen = abi.withArgs(abi.retStruct(h.csig([i64, ptr, ptr], ir.VOID), 12, I, I, 0, ir.VOID), [sc, a16, f4]);
    export(ref m, "i3gen", [i64, ptr, ptr, ptr], ir.VOID, sI3gen);
    b = m.entry();
    let x = m.param(0);
    let a = m.param(1);
    let q = m.param(2);
    out = m.param(3);
    let a0 = ld(ref m, b, i64, a, 0);
    st(ref m, b, out, 0, ref m.op1(b, ir.OP_TRUNC, i32, ref m.op2(b, ir.OP_ADD, i64, x, a0)));
    let a8 = ld(ref m, b, i64, a, 8);
    st(ref m, b, out, 4, ref m.op1(b, ir.OP_TRUNC, i32, a8));
    var qs = List<int>();
    for off in [0, 4, 8, 12] { ref qs.push(ld(ref m, b, f32, q, off)); }
    let w = wsum(ref m, b, f32, qs, fl([1, 10, 100, 1000]));
    st(ref m, b, out, 8, ref m.op1(b, ir.OP_FPTOSI, i32, w));
    ref m.ret(b, -1);
    // double spillcb(d1..d6, D4, d7, a1..a7, I3, a8): structs that arrive
    // on the stack once registers run out.
    let List<int> spillParams = [f64t, f64t, f64t, f64t, f64t, f64t, ptr, f64t, i64, i64, i64, i64, i64, i64, i64, ptr, i64];
    var spillInfo = List<abi.AI>();
    i = 0;
    while i < spillParams.len() {
        if i == 6 {
            ref spillInfo.push(d4);
        } else if i == 15 {
            ref spillInfo.push(i3);
        } else {
            ref spillInfo.push(sc);
        }
        i += 1;
    }
    export(ref m, "spillcb", spillParams, f64t, abi.withArgs(h.csig(spillParams, f64t), spillInfo));
    b = m.entry();
    let pv = m.params();
    var ds = List<int>();
    i = 0;
    while i < 6 {
        ref ds.push(pv[i]);
        i += 1;
    }
    ref ds.push(pv[7]);
    var fsum = wsum(ref m, b, f64t, ds, fl([1, 2, 3, 4, 5, 6, 10000]));
    let s = pv[6];
    var ss = List<int>();
    for off in [0, 8, 16, 24] { ref ss.push(ld(ref m, b, f64t, s, off)); }
    fsum = ref m.op2(b, ir.OP_FADD, f64t, fsum, wsum(ref m, b, f64t, ss, fl([100, 200, 300, 400])));
    let r = pv[15];
    var is = List<int>();
    i = 8;
    while i < 15 {
        ref is.push(pv[i]);
        i += 1;
    }
    for off in [0, 4, 8] { ref is.push(ref m.op1(b, ir.OP_SEXT, i64, ld(ref m, b, i32, r, off))); }
    ref is.push(pv[16]);
    let isv = isum(ref m, b, is, [1, 2, 3, 4, 5, 6, 7, 1000, 10000, 100000, 1000000]);
    ref m.ret(b, ref m.op2(b, ir.OP_FADD, f64t, fsum, ref m.op1(b, ir.OP_SITOFP, f64t, isv)));
    // F4 f4mul(F4 p, F4 q): HFAs in V0..V3 and V4..V7, the result in V0..V3.
    let sF4mul = abi.withArgs(abi.retStruct(h.csig([ptr, ptr], ir.VOID), 16, S, S, 4, f32), [f4, f4]);
    export(ref m, "f4mul", [ptr, ptr, ptr], ir.VOID, sF4mul);
    b = m.entry();
    p = m.param(0);
    let q2 = m.param(1);
    out = m.param(2);
    i = 0;
    while i < 4 {
        let lp = ld(ref m, b, f32, p, 4 * i);
        let lq = ld(ref m, b, f32, q2, 4 * i);
        st(ref m, b, out, 4 * i, ref m.op2(b, ir.OP_FMUL, f32, lp, lq));
        i += 1;
    }
    ref m.ret(b, -1);

    b = ref m.cmain();
    let e = m.entry();
    let xb = ref m.alloca(e, 32, 8);
    let yb = ref m.alloca(e, 32, 8);
    let zb = ref m.alloca(e, 32, 16);
    // D4
    ref m.call(b, "d4make", sD4make, [xb, ref m.cf(b, f64t, f64(1.5))]);
    ref m.call(b, "d4make", sD4make, [yb, ref m.cf(b, f64t, f64(1.0))]);
    let dd = ref m.call(b, "d4dot", sD4dot, [xb, yb]);
    ref m.callPrintf(b, "d4 %.1f\n", [dd]);
    // F4
    i = 0;
    while i < 4 {
        st(ref m, b, xb, 4 * i, ref m.cf(b, f32, f64(i + 1)));
        st(ref m, b, yb, 4 * i, ref m.cf(b, f32, f64(10 * (i + 1))));
        i += 1;
    }
    ref m.call(b, "f4add", sF4add, [xb, yb, zb]);
    let z0 = ref m.op1(b, ir.OP_FPEXT, f64t, ld(ref m, b, f32, zb, 0));
    let z12 = ref m.op1(b, ir.OP_FPEXT, f64t, ld(ref m, b, f32, zb, 12));
    ref m.callPrintf(b, "f4 %.1f %.1f\n", [z0, z12]);
    // FD (mixed float sizes, not an HFA)
    ref m.call(b, "fdmake", sFdmake, [ref m.cf(b, f32, f64(2.5)), ref m.cf(b, f64t, f64(4.25)), xb]);
    let fdr = ref m.call(b, "fdsum", sFdsum, [xb, ref m.ci(b, i32, 2)]);
    ref m.callPrintf(b, "fd %.2f\n", [fdr]);
    // A16
    st(ref m, b, zb, 0, ref m.ci(b, i64, 2));
    st(ref m, b, zb, 8, ref m.ci(b, i64, 3));
    let ar = ref m.call(b, "a16sum", sA16sum, [ref m.ci(b, i64, 1), zb, ref m.ci(b, i64, 4)]);
    ref m.callPrintf(b, "a16 %ld\n", [ar]);
    // I3
    ref m.call(b, "i3make", sI3make, [ref m.ci(b, i32, 5), yb]);
    let ir3 = ref m.call(b, "i3sum", sI3sum, [yb]);
    ref m.callPrintf(b, "i3 %ld\n", [ir3]);
    // FP (an HFA with padding between its members)
    ref m.call(b, "fpmake", sFpmake, [ref m.cf(b, f32, f64(1.5)), ref m.cf(b, f32, f64(2.5)), xb]);
    let fpr = ref m.op1(b, ir.OP_FPEXT, f64t, ref m.call(b, "fpsum", sFpsum, [xb]));
    ref m.callPrintf(b, "fp %.1f\n", [fpr]);
    // spills: x = D4{1,2,3,4}, z = F4{11,22,33,44}, y = I3{5,6,7}
    ref m.call(b, "d4make", sD4make, [xb, ref m.cf(b, f64t, f64(1.0))]);
    i = 0;
    while i < 4 {
        st(ref m, b, zb, 4 * i, ref m.cf(b, f32, f64(11 * (i + 1))));
        i += 1;
    }
    var hargs = List<int>();
    i = 1;
    while i <= 6 {
        ref hargs.push(ref m.cf(b, f64t, f64(i)));
        i += 1;
    }
    ref hargs.push(xb);
    ref hargs.push(ref m.cf(b, f64t, f64(7.0)));
    ref hargs.push(zb);
    let hs = ref m.call(b, "hfaspill", sHfaspill, hargs);
    ref m.callPrintf(b, "hfaspill %.1f\n", [hs]);
    var gargs = List<int>();
    i = 1;
    while i <= 7 {
        ref gargs.push(ref m.ci(b, i64, i));
        i += 1;
    }
    ref gargs.push(yb);
    ref gargs.push(ref m.ci(b, i64, 8));
    let gs = ref m.call(b, "gprspill", sGprspill, gargs);
    ref m.callPrintf(b, "gprspill %ld\n", [gs]);
    // callbacks
    let c1 = ref m.call(b, "cbd4", sCbd4, [ref m.faddr(b, "d4scale")]);
    ref m.callPrintf(b, "cbd4 %.1f\n", [c1]);
    let c2 = ref m.call(b, "cbi3", sCbi3, [ref m.faddr(b, "i3gen")]);
    ref m.callPrintf(b, "cbi3 %ld\n", [c2]);
    let c3 = ref m.call(b, "cbspill", sCbspill, [ref m.faddr(b, "spillcb")]);
    ref m.callPrintf(b, "cbspill %.1f\n", [c3]);
    ref m.call(b, "cbf4", sCbf4, [ref m.faddr(b, "f4mul"), zb]);
    var zs = List<int>();
    for off in [0, 4, 8, 12] { ref zs.push(ref m.op1(b, ir.OP_FPEXT, f64t, ld(ref m, b, f32, zb, off))); }
    ref m.callPrintf(b, "cbf4 %.2f %.2f %.2f %.2f\n", zs);
    ref m.ret(b, ref m.ci(b, i32, 0));

    let want = "d4 45.0\nf4 11.0 44.0\nfd 11.00\na16 4321\ni3 765\nfp 26.5\nhfaspill 73146.0\ngprspill 8765140\ncbd4 2160.5\ncbi3 43210410\ncbspill 8838231.0\ncbf4 0.50 0.50 6.00 32.00\n";
    h.expectArch(ref tt, ref m.m, want, 0, arch);
    h.cleanup(h.dirOf(so));
}
