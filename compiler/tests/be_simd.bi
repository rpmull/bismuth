// be_simd: SIMD vector values (F32X2, F32X4, F64X2, I32X4, I32X8) in the
// backends. Every vector op is compiled and run, with values in registers,
// spilled across calls and carried by phis; the printed lane bits must
// match the interpreter. x86-64 lowers vectors to packed SSE (I32X8 to
// AVX2, run where the host has it), arm64 to NEON (I32X8 as two I32X4s,
// mir/halve.bi); the interpreter scalarizes I32X8s (mir/scalarize.bi).

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.interp;
import mir.print;
import mir.verify;
import mir.scalarize;
import mir.halve;
import mir.parse;
import mopt.opt;
import mopt.combine;
import std.io.fs;

// show prints the lanes of vector x through a stack slot, as hex bits.
fn show(ref h.Mod m, int b, int slot, int x) {
    let t = m.vtype(x);
    ref m.store(b, slot, x);
    let et = ir.elemType(t);
    let es = ir.size(et);
    let it = if es == 8 { ir.I64 } else { ir.I32 };
    var args = List<int>();
    var k = 0;
    var fmt = StrBuf.new();
    ref fmt.write("{ir.typeName(t)}");
    while k < ir.lanes(t) {
        let p = ref m.ptradd(b, slot, ref m.ci(b, ir.I64, k * es));
        var v = ref m.load(b, it, p);
        if it == ir.I32 { v = ref m.op1(b, ir.OP_ZEXT, ir.I64, v); }
        ref args.push(v);
        ref fmt.write(" %lx");
        k += 1;
    }
    ref fmt.write("\n");
    ref m.callPrintf(b, fmt.str(), args);
}

fn showScalar(ref h.Mod m, int b, int x) {
    let t = m.vtype(x);
    var v = ref m.op1(b, ir.OP_BITCAST, if t == ir.F64 { ir.I64 } else { ir.I32 }, x);
    if t == ir.F32 { v = ref m.op1(b, ir.OP_ZEXT, ir.I64, v); }
    ref m.callPrintf(b, "{ir.typeName(t)} %lx\n", [v]);
}

// simdModule builds main: lane-wise ops on loaded vectors of each type,
// builds, splats, extracts, a select, a loop-carried vector and vectors
// live across calls.
fn simdModule() : ir.Module {
    var m = h.newMod();
    let b = ref m.cmain();
    let buf = ref m.alloca(b, 128, 16);
    let slot = ref m.alloca(b, 16, 16);
    let List<f64> f32s = [1.5, -2.25, 3.0, 0.5, 0.25, 4.0, -1.0, 2.0, 0.0, -0.0, 7.75, 100.0];
    var k = 0;
    while k < f32s.len() {
        let p = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 4 * k));
        ref m.store(b, p, ref m.cf(b, ir.F32, f32s[k]));
        k += 1;
    }
    let List<f64> f64s = [2.5, -0.75, 1.25, 3.5, -8.0, 0.125];
    k = 0;
    while k < f64s.len() {
        let p = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 48 + 8 * k));
        ref m.store(b, p, ref m.cf(b, ir.F64, f64s[k]));
        k += 1;
    }
    // a NaN lane for FMin/FMax: lane 2 of the second F32X4 (index 6)
    let nanp = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 40));
    ref m.store(b, nanp, ref m.constBits(b, ir.F32, 2143289344));
    let off16 = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 16));
    let off32 = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 32));
    let off48 = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 48));
    let off64 = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 64));
    let List<int> types = [ir.F32X2, ir.F32X4, ir.F64X2];
    for t in types {
        let x = ref m.load(b, t, if t == ir.F64X2 { off48 } else { buf });
        let y = ref m.load(b, t, if t == ir.F64X2 { off64 } else { off16 });
        for op in [ir.OP_FADD, ir.OP_FSUB, ir.OP_FMUL, ir.OP_FDIV, ir.OP_FMIN, ir.OP_FMAX] {
            show(ref m, b, slot, ref m.op2(b, op, t, x, y));
            show(ref m, b, slot, ref m.op2(b, op, t, y, x));
        }
        for op in [ir.OP_FNEG, ir.OP_FABS] { show(ref m, b, slot, ref m.op1(b, op, t, x)); }
        show(ref m, b, slot, ref m.op1(b, ir.OP_FSQRT, t, ref m.op1(b, ir.OP_FABS, t, y)));
        let et = ir.elemType(t);
        // splats of a variable and of a constant, a build
        let s = ref m.load(b, et, off32);
        show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, s));
        show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, ref m.cf(b, et, 0.375)));
        show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, ref m.cf(b, et, 0.0)));
        var lanes = List<int>();
        k = 0;
        while k < ir.lanes(t) {
            ref lanes.push(ref m.op1(b, ir.OP_VEXTRACT, et, y));
            m.m.funcs[m.cur].vAuxInt[lanes[k]] = ir.lanes(t) - 1 - k;
            k += 1;
        }
        show(ref m, b, slot, ref m.op(b, ir.OP_VBUILD, t, lanes));
        if ir.lanes(t) == 4 { show(ref m, b, slot, ref m.op(b, ir.OP_VBUILD, t, [s, ref m.cf(b, et, 1.0), s, lanes[0]])); }
        // extracts used as scalars
        k = 0;
        while k < ir.lanes(t) {
            let e = ref m.op1(b, ir.OP_VEXTRACT, et, x);
            m.m.funcs[m.cur].vAuxInt[e] = k;
            showScalar(ref m, b, ref m.op2(b, ir.OP_FADD, et, e, s));
            k += 1;
        }
        // a select on a loaded condition
        let c = ref m.fcmp(b, ir.PRED_FLT, s, ref m.cf(b, et, 1.0));
        show(ref m, b, slot, ref m.op3(b, ir.OP_SELECT, t, c, x, y));
        let c2 = ref m.fcmp(b, ir.PRED_FGT, s, ref m.cf(b, et, 1.0));
        show(ref m, b, slot, ref m.op3(b, ir.OP_SELECT, t, c2, x, y));
    }
    // a loop carrying an F32X4 and an F64X2, with a call (vectors spill)
    let x4 = ref m.load(b, ir.F32X4, buf);
    let y4 = ref m.load(b, ir.F32X4, off16);
    let xd = ref m.load(b, ir.F64X2, off48);
    let hd = ref m.newBlock(ir.BLOCK_PLAIN);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let done = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b, hd);
    let i = ref m.phi(hd, ir.I64, [ref m.ci(b, ir.I64, 0)]);
    let acc = ref m.phi(hd, ir.F32X4, [x4]);
    let accd = ref m.phi(hd, ir.F64X2, [xd]);
    let more = ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 3));
    ref m.br(hd, more, body, done);
    let acc2 = ref m.op2(body, ir.OP_FADD, ir.F32X4, ref m.op2(body, ir.OP_FMUL, ir.F32X4, acc, y4), x4);
    ref m.callPrintf(body, "iteration %ld\n", [i]);
    let accd2 = ref m.op2(body, ir.OP_FMUL, ir.F64X2, accd, xd);
    let i2 = ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1));
    ref m.jump(body, hd);
    ref m.addArg(i, i2);
    ref m.addArg(acc, acc2);
    ref m.addArg(accd, accd2);
    let slot2 = ref m.alloca(b, 16, 16);
    show(ref m, done, slot2, acc);
    show(ref m, done, slot2, accd);
    ref m.ret(done, ref m.ci(done, ir.I32, 0));
    m.m
}

const SIMD_WANT_HEAD = "f32x2 3fe00000 3fe00000
";

fn TestSIMDOps(ref t.T tt) { simdOps(ref tt, h.testArch()); }

fn TestSIMDOpsARM64(ref t.T tt) { simdOps(ref tt, "arm64"); }

fn simdOps(ref t.T tt, str arch) {
    var m = simdModule();
    let e = verify.verifyModule(m);
    if e != "" {
        ref tt.errorf("invalid IR: {e}\n{print.moduleString(m)}");
        return;
    }
    let want = interp.interp(m, "main", [0, 0]);
    if want.err != "" {
        ref tt.errorf("interp: {want.err}");
        return;
    }
    if !want.out.startsWith(SIMD_WANT_HEAD) {
        ref tt.errorf("interp: got {h.quote(want.out)}");
        return;
    }
    var o = h.opts();
    o.arch = arch;
    let got = h.run(ref tt, ref m, o);
    if !got.ok { return; }
    if got.out != want.out {
        let gl = h.splitLines(got.out);
        let wl = h.splitLines(want.out);
        var i = 0;
        while i < gl.len() && i < wl.len() {
            if gl[i] != wl[i] { ref tt.errorf("line {i + 1}: got {h.quote(gl[i])}, want {h.quote(wl[i])}"); }
            i += 1;
        }
        if gl.len() != wl.len() { ref tt.errorf("got {gl.len()} lines, want {wl.len()}"); }
    }
}

// TestScalarize: the scalarized module computes the same as the vector
// one (in the interpreter, so it runs on any host).
fn TestScalarize(ref t.T tt) {
    let m = simdModule();
    let want = interp.interp(m, "main", [0, 0]);
    var s = simdModule();
    scalarize.scalarizeModule(ref s);
    let e = verify.verifyModule(s);
    if e != "" {
        ref tt.errorf("invalid IR after scalarize: {e}\n{print.moduleString(s)}");
        return;
    }
    for f in s.funcs {
        for b in f.blocks {
            for v in f.bValues[b] {
                if ir.isVec(f.vType[v]) || f.vOp[v] == ir.OP_VEXTRACT {
                    ref tt.errorf("{f.name}: v{v} left: {ir.opName(f.vOp[v])} {ir.typeName(f.vType[v])}");
                    return;
                }
            }
        }
    }
    let got = interp.interp(s, "main", [0, 0]);
    if got.err != "" || got.out != want.out { ref tt.errorf("got {h.quote(got.out)} {got.err}, want {h.quote(want.out)}"); }
}

// intModule builds main: the I32X4 ops (core.simd*'s) on loaded vectors:
// the lane-wise integer ops, shifts by constants (0, 7, 16, 31, 33: taken
// mod 32) and by a loaded amount, the rotate by 16 (its own lowering on
// x86-64), the four shuffles, splats and builds of variables and
// constants, extracts used as scalars, a select, and a vector carried by
// a loop with a call (it spills).
fn intModule() : ir.Module { intModuleOf(ir.I32X4) }

// intModuleOf is intModule for I32X4 or I32X8 vectors t; I32X8 adds the
// rotates by 8 and 24 (vpshufb, as the one by 16) and the shuffles that
// join 128-bit halves.
fn intModuleOf(int t) : ir.Module {
    let n = ir.lanes(t);
    var m = h.newMod();
    let b = ref m.cmain();
    let buf = ref m.alloca(b, 96, 16);
    let slot = ref m.alloca(b, 32, 16);
    let List<int> words = [0x01234567, 0x89abcdef, 0xdeadbeef, 0xffffffff, 0x9e3779b9, 0x00000001, 0x80000000, 0x7fffffff, 0x13579bdf, 0x2468ace0, 0xfedcba98, 0x0f0f0f0f, 0x00ff00ff, 0xc3a5965a, 0x11111111, 0x76543210, 0x55555555, 0xaaaaaaaa, 5, 33];
    var k = 0;
    while k < words.len() {
        let p = ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 4 * k));
        ref m.store(b, p, ref m.ci(b, ir.I32, words[k]));
        k += 1;
    }
    // y is unaligned: words 1..n
    let x = ref m.load(b, t, buf);
    let y = ref m.load(b, t, ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 4)));
    for op in [ir.OP_ADD, ir.OP_SUB, ir.OP_AND, ir.OP_OR, ir.OP_XOR] {
        show(ref m, b, slot, ref m.op2(b, op, t, x, y));
        show(ref m, b, slot, ref m.op2(b, op, t, y, x));
    }
    let amt = ref m.load(b, ir.I64, ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 72)));
    for op in [ir.OP_SHL, ir.OP_LSHR, ir.OP_ASHR] {
        for n in [0, 7, 16, 31, 33] { show(ref m, b, slot, ref m.op2(b, op, t, y, ref m.ci(b, ir.I64, n))); }
        show(ref m, b, slot, ref m.op2(b, op, t, y, amt));
    }
    // rotates: by 16 (pshuflw and pshufhw on x86-64) and by 7; of I32X8,
    // by 8 and 24 too (vpshufb)
    let List<int> rots = if n == 8 { [16, 7, 8, 24] } else { [16, 7] };
    for r in rots {
        let hi = ref m.op2(b, ir.OP_SHL, t, x, ref m.ci(b, ir.I64, r));
        let lo = ref m.op2(b, ir.OP_LSHR, t, x, ref m.ci(b, ir.I64, 32 - r));
        show(ref m, b, slot, ref m.op2(b, ir.OP_OR, t, hi, lo));
    }
    var List<int> masks = [ir.SHUF_ZIPLO, ir.SHUF_ZIPHI, ir.SHUF_LO64, ir.SHUF_HI64];
    if n == 8 {
        ref masks.push(ir.SHUF_LO128);
        ref masks.push(ir.SHUF_HI128);
    }
    for mask in masks {
        let s = ref m.op2(b, ir.OP_VSHUFFLE, t, x, y);
        m.m.funcs[m.cur].vAuxInt[s] = mask;
        show(ref m, b, slot, s);
    }
    let w = ref m.load(b, ir.I32, ref m.ptradd(b, buf, ref m.ci(b, ir.I64, 16)));
    show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, w));
    show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, ref m.ci(b, ir.I32, 0x5a5a5a5a)));
    show(ref m, b, slot, ref m.op1(b, ir.OP_VSPLAT, t, ref m.ci(b, ir.I32, 0)));
    var lanes = List<int>();
    k = 0;
    while k < n {
        ref lanes.push(ref m.op1(b, ir.OP_VEXTRACT, ir.I32, y));
        m.m.funcs[m.cur].vAuxInt[lanes[k]] = n - 1 - k;
        k += 1;
    }
    show(ref m, b, slot, ref m.op(b, ir.OP_VBUILD, t, lanes));
    var mixed = List<int>();
    var consts = List<int>();
    k = 0;
    while k < n {
        let List<int> mk = [w, ref m.ci(b, ir.I32, 1), w, lanes[0]];
        ref mixed.push(mk[k % 4]);
        let List<int> ck = [1, -1, 3, 4, 0x7fffffff, 0, -2, 9];
        ref consts.push(ref m.ci(b, ir.I32, ck[k]));
        k += 1;
    }
    show(ref m, b, slot, ref m.op(b, ir.OP_VBUILD, t, mixed));
    show(ref m, b, slot, ref m.op(b, ir.OP_VBUILD, t, consts));
    k = 0;
    while k < n {
        let e = ref m.op1(b, ir.OP_VEXTRACT, ir.I32, x);
        m.m.funcs[m.cur].vAuxInt[e] = k;
        ref m.callPrintf(b, "lane %lx\n", [ref m.op1(b, ir.OP_ZEXT, ir.I64, ref m.op2(b, ir.OP_ADD, ir.I32, e, w))]);
        k += 1;
    }
    let c = ref m.icmp(b, ir.PRED_SLT, w, ref m.ci(b, ir.I32, 0));
    show(ref m, b, slot, ref m.op3(b, ir.OP_SELECT, t, c, x, y));
    // a loop carrying a vector across a call: x = (x + y) ^ (x >> 3)
    let hd = ref m.newBlock(ir.BLOCK_PLAIN);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let done = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b, hd);
    let i = ref m.phi(hd, ir.I64, [ref m.ci(b, ir.I64, 0)]);
    let acc = ref m.phi(hd, t, [x]);
    let more = ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 5));
    ref m.br(hd, more, body, done);
    let sum = ref m.op2(body, ir.OP_ADD, t, acc, y);
    let acc2 = ref m.op2(body, ir.OP_XOR, t, sum, ref m.op2(body, ir.OP_LSHR, t, acc, ref m.ci(body, ir.I64, 3)));
    ref m.callPrintf(body, "iteration %ld\n", [i]);
    let i2 = ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1));
    ref m.jump(body, hd);
    ref m.addArg(i, i2);
    ref m.addArg(acc, acc2);
    let slot2 = ref m.alloca(b, 32, 16);
    show(ref m, done, slot2, acc);
    ref m.ret(done, ref m.ci(done, ir.I32, 0));
    m.m
}

const INT_WANT_HEAD = "i32x4 8acf1356 68598cde deadbeee 9e3779b8
";

fn TestSIMDIntOps(ref t.T tt) { intOps(ref tt, h.testArch()); }

fn TestSIMDIntOpsARM64(ref t.T tt) { intOps(ref tt, "arm64"); }

fn intOps(ref t.T tt, str arch) {
    var m = intModule();
    let e = verify.verifyModule(m);
    if e != "" {
        ref tt.errorf("invalid IR: {e}\n{print.moduleString(m)}");
        return;
    }
    let want = interp.interp(m, "main", [0, 0]);
    if want.err != "" {
        ref tt.errorf("interp: {want.err}");
        return;
    }
    if !want.out.startsWith(INT_WANT_HEAD) {
        ref tt.errorf("interp: got {h.quote(want.out)}");
        return;
    }
    var o = h.opts();
    o.arch = arch;
    let got = h.run(ref tt, ref m, o);
    if !got.ok { return; }
    if got.out != want.out {
        let gl = h.splitLines(got.out);
        let wl = h.splitLines(want.out);
        var i = 0;
        while i < gl.len() && i < wl.len() {
            if gl[i] != wl[i] { ref tt.errorf("line {i + 1}: got {h.quote(gl[i])}, want {h.quote(wl[i])}"); }
            i += 1;
        }
        if gl.len() != wl.len() { ref tt.errorf("got {gl.len()} lines, want {wl.len()}"); }
    }
}

const INT8_WANT_HEAD = "i32x8 8acf1356 68598cde deadbeee 9e3779b8 9e3779ba 80000001 ffffffff 93579bde
";

// hostAvx2 reports whether this (Linux) host's CPU has AVX2, to run I32X8
// code on it.
fn hostAvx2() : bool {
    let info = fs.readText("/proc/cpuinfo").or("");
    for l in info.lines() {
        if l.startsWith("flags") { return l.contains(" avx2"); }
    }
    false
}

// TestSIMDInt8Ops: I32X8 code (AVX2 on x86-64, pairs of NEON registers on
// arm64) prints what the interpreter prints for it scalarized.
fn TestSIMDInt8Ops(ref t.T tt) { int8Ops(ref tt, h.testArch()); }

fn TestSIMDInt8OpsARM64(ref t.T tt) { int8Ops(ref tt, "arm64"); }

fn int8Ops(ref t.T tt, str arch) {
    var m = intModuleOf(ir.I32X8);
    let e = verify.verifyModule(m);
    if e != "" {
        ref tt.errorf("invalid IR: {e}\n{print.moduleString(m)}");
        return;
    }
    var s = intModuleOf(ir.I32X8);
    scalarize.scalarizeWide(ref s);
    let want = interp.interp(s, "main", [0, 0]);
    if want.err != "" {
        ref tt.errorf("interp: {want.err}");
        return;
    }
    if !want.out.startsWith(INT8_WANT_HEAD) {
        ref tt.errorf("interp: got {h.quote(want.out)}");
        return;
    }
    if arch != "arm64" && !hostAvx2() {
        ref tt.skip("the CPU has no AVX2 to run I32X8 code");
        return;
    }
    var o = h.opts();
    o.arch = arch;
    let got = h.run(ref tt, ref m, o);
    if !got.ok { return; }
    if got.out != want.out {
        let gl = h.splitLines(got.out);
        let wl = h.splitLines(want.out);
        var i = 0;
        while i < gl.len() && i < wl.len() {
            if gl[i] != wl[i] { ref tt.errorf("line {i + 1}: got {h.quote(gl[i])}, want {h.quote(wl[i])}"); }
            i += 1;
        }
        if gl.len() != wl.len() { ref tt.errorf("got {gl.len()} lines, want {wl.len()}"); }
    }
}

// TestScalarizeInt: the integer vector module scalarized computes the same
// (in the interpreter).
fn TestScalarizeInt(ref t.T tt) {
    let m = intModule();
    let want = interp.interp(m, "main", [0, 0]);
    var s = intModule();
    scalarize.scalarizeModule(ref s);
    let e = verify.verifyModule(s);
    if e != "" {
        ref tt.errorf("invalid IR after scalarize: {e}\n{print.moduleString(s)}");
        return;
    }
    for f in s.funcs {
        for b in f.blocks {
            for v in f.bValues[b] {
                if ir.isVec(f.vType[v]) || f.vOp[v] == ir.OP_VEXTRACT {
                    ref tt.errorf("{f.name}: v{v} left: {ir.opName(f.vOp[v])} {ir.typeName(f.vType[v])}");
                    return;
                }
            }
        }
    }
    let got = interp.interp(s, "main", [0, 0]);
    if got.err != "" || got.out != want.out { ref tt.errorf("got {h.quote(got.out)} {got.err}, want {h.quote(want.out)}"); }
}

// LANE_LOOP is core.simd* code after SROA: a vector built from four scalar
// phis in a loop, its lanes extracted for the phis' back edges, and
// VBuilds of one vector's lanes and of one scalar.
const LANE_LOOP = "func @f(ptr, i32) void \{
b0:
  v0:ptr = Param [0]
  v27:i32 = Param [1]
  v1:i32x4 = Load v0
  v2:i32 = VExtract [0] v1
  v3:i32 = VExtract [1] v1
  v4:i32 = VExtract [2] v1
  v5:i32 = VExtract [3] v1
  v6:i64 = Const [0]
  v7:i64 = Const [1]
  v8:i64 = Const [10]
  v9:i64 = Const [7]
  Plain -> b1
b1: <- b0 b2
  v10:i32 = Phi v2 v20
  v11:i32 = Phi v3 v21
  v12:i32 = Phi v4 v22
  v13:i32 = Phi v5 v23
  v14:i64 = Phi v6 v25
  v15:i1 = ICmp [slt] v14 v8
  If v15 -> b2 b3
b2: <- b1
  v16:i32x4 = VBuild v10 v11 v12 v13
  v17:i32x4 = VBuild v27 v27 v27 v27
  v18:i32x4 = Shl v17 v9
  v19:i32x4 = Add v16 v18
  v20:i32 = VExtract [0] v19
  v21:i32 = VExtract [1] v19
  v22:i32 = VExtract [2] v19
  v23:i32 = VExtract [3] v19
  v24:i32x4 = VBuild v20 v21 v22 v23
  v28:void = Store v0 v24
  v25:i64 = Add v14 v7
  Plain -> b1
b3: <- b1
  v26:i32x4 = VBuild v10 v11 v12 v13
  v29:void = Store v0 v26
  Ret
\}
";

// TestSIMDCombineLanes: combine folds the VBuilds of lanes into their
// vector, the lane phis into one vector phi and the VBuild of one scalar
// into a VSplat, leaving no scalar lanes.
fn TestSIMDCombineLanes(ref t.T tt) {
    let m = parse.parseModule(LANE_LOOP);
    let e0 = verify.verifyModule(m);
    if e0 != "" {
        ref tt.errorf("invalid IR: {e0}");
        return;
    }
    var c = opt.newCtx(m, 2, false);
    var f = opt.takeFunc(ref c, 0);
    combine.instCombine(c, ref f);
    var vphis = 0;
    var splats = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_VBUILD || op == ir.OP_VEXTRACT || (op == ir.OP_PHI && f.vType[v] == ir.I32) {
                ref tt.errorf("v{v} left: {ir.opName(op)} {ir.typeName(f.vType[v])}\n{print.funcString(c.m, f)}");
                return;
            }
            if op == ir.OP_PHI && f.vType[v] == ir.I32X4 { vphis += 1; }
            if op == ir.OP_VSPLAT { splats += 1; }
        }
    }
    if vphis != 1 || splats != 1 { ref tt.errorf("{vphis} vector phis and {splats} splats, want 1 and 1\n{print.funcString(c.m, f)}"); }
    opt.putFunc(ref c, 0, ref f);
    let e = verify.verifyModule(c.m);
    if e != "" { ref tt.errorf("invalid IR after combine: {e}"); }
}

// TestHalve: the I32X8 module halved (each value two I32X4s, as arm64
// compiles it) is valid IR without I32X8s and computes the same (in the
// interpreter).
fn TestHalve(ref t.T tt) {
    var w = intModuleOf(ir.I32X8);
    scalarize.scalarizeWide(ref w);
    let want = interp.interp(w, "main", [0, 0]);
    var s = intModuleOf(ir.I32X8);
    halve.halveModule(ref s);
    let e = verify.verifyModule(s);
    if e != "" {
        ref tt.errorf("invalid IR after halve: {e}\n{print.moduleString(s)}");
        return;
    }
    for f in s.funcs {
        for b in f.blocks {
            for v in f.bValues[b] {
                if f.vType[v] == ir.I32X8 {
                    ref tt.errorf("{f.name}: v{v} left: {ir.opName(f.vOp[v])} {ir.typeName(f.vType[v])}");
                    return;
                }
            }
        }
    }
    let got = interp.interp(s, "main", [0, 0]);
    if got.err != "" || got.out != want.out { ref tt.errorf("got {h.quote(got.out)} {got.err}, want {h.quote(want.out)}"); }
}

const VEC_BITCAST_IR = "func @trip(ptr, ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:f32x4 = Load v0
  v3:ptr = Alloca [16, 16]
  v4:void = Store v3 v2
  v5:i32x4 = Load v3
  v6:i32 = Const [8388608]
  v7:i32x4 = VSplat v6
  v8:i32x4 = Add v5 v7
  v9:void = Store v3 v8
  v10:f32x4 = Load v3
  v11:void = Store v1 v10
  Ret
\}
func @main(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:f32 = SIToFP v0
  v3:f32 = SIToFP v1
  v4:f32 = Const [1.5]
  v5:f32 = Const [-2.25]
  v6:f32x4 = VBuild v2 v3 v4 v5
  v22:ptr = Alloca [16, 16]
  v23:ptr = Alloca [16, 16]
  v24:void = Store v22 v6
  v7:void = Call @trip (ptr, ptr) void v22 v23
  v25:f32x4 = Load v23
  v8:i32x4 = Bitcast v25
  v9:i32 = VExtract [0] v8
  v10:i32 = VExtract [1] v8
  v11:i32 = VExtract [2] v8
  v12:i32 = VExtract [3] v8
  v13:i64 = ZExt v9
  v14:i64 = ZExt v10
  v15:i64 = ZExt v11
  v16:i64 = ZExt v12
  v17:i64 = Const [16]
  v18:i64 = Shl v14 v17
  v19:i64 = Xor v13 v18
  v20:i64 = Add v15 v16
  v21:i64 = Xor v19 v20
  Ret v21
\}
";

// TestSIMDVecBitcast: F32X4 <-> I32X4 stack round-trips forward to OP_BITCAST
// in GVN, verify/optimize cleanly, scalarize/interp match, and lower in backends.
fn TestSIMDVecBitcast(ref t.T tt) {
    let m0 = parse.parseModule(VEC_BITCAST_IR);
    let e0 = verify.verifyModule(m0);
    if e0 != "" {
        ref tt.errorf("invalid IR: {e0}");
        return;
    }
    let want = interp.interp(m0, "main", [3, -5]);
    if want.err != "" {
        ref tt.errorf("interp before opt: {want.err}");
        return;
    }

    // 1) Run GVN + DSE + DCE and verify @trip eliminates stack round-trip via OP_BITCAST.
    var cg = opt.newCtx(parse.parseModule(VEC_BITCAST_IR), 2, false);
    for pname in ["gvn", "dse", "dce"] {
        let pid = opt.passByName(pname);
        var i = 0;
        while i < cg.m.funcs.len() {
            if opt.defined(cg.m.funcs[i]) {
                var f = opt.takeFunc(ref cg, i);
                opt.dispatch(cg, ref f, pid);
                opt.putFunc(ref cg, i, ref f);
            }
            i += 1;
        }
    }
    let eg = verify.verifyModule(cg.m);
    if eg != "" {
        ref tt.errorf("invalid IR after gvn+dse+dce: {eg}\n{print.moduleString(cg.m)}");
        return;
    }
    let trip = cg.m.funcs[0];
    if opt.countOps(trip, [ir.OP_ALLOCA]) != 0 || opt.countOps(trip, [ir.OP_LOAD]) != 1 || opt.countOps(trip, [ir.OP_STORE]) != 1 || opt.countOps(trip, [ir.OP_BITCAST]) < 2 {
        ref tt.errorf("expected temp alloca eliminated and >=2 bitcasts in @trip:\n{print.funcString(cg.m, trip)}");
        return;
    }
    let gotGvn = interp.interp(cg.m, "main", [3, -5]);
    if gotGvn.err != "" || gotGvn.r != want.r {
        ref tt.errorf("gvn interp r={gotGvn.r} err={gotGvn.err}, want r={want.r}");
        return;
    }

    // 2) Full -O2 optimization and scalarization equivalence.
    var mOpt = parse.parseModule(VEC_BITCAST_IR);
    mOpt.funcs[1].linkage = ir.LINK_EXPORT;
    var co = opt.newCtx(mem.take(mOpt), 2, false);
    co.verify = true;
    let eo = opt.optimizeWith(ref co, 2);
    if eo != "" {
        ref tt.errorf("O2 error: {eo}");
        return;
    }
    let gotOpt = interp.interp(co.m, "main", [3, -5]);
    if gotOpt.err != "" || gotOpt.r != want.r {
        ref tt.errorf("O2 interp r={gotOpt.r} err={gotOpt.err}, want r={want.r}");
        return;
    }
    var sc = mem.take(co.m);
    scalarize.scalarizeModule(ref sc);
    let esc = verify.verifyModule(sc);
    if esc != "" {
        ref tt.errorf("invalid IR after scalarize: {esc}");
        return;
    }
    let gotSc = interp.interp(sc, "main", [3, -5]);
    if gotSc.err != "" || gotSc.r != want.r {
        ref tt.errorf("scalarized interp r={gotSc.r} err={gotSc.err}, want r={want.r}");
        return;
    }

    // 3) Backend compilation / execution check for F32X4 <-> I32X4 OP_BITCAST.
    for arch in [h.testArch(), "arm64"] {
        var bm = h.newMod();
        let bb = ref bm.cmain();
        let slot = ref bm.alloca(bb, 16, 16);
        let fv = ref bm.op(bb, ir.OP_VBUILD, ir.F32X4, [
            ref bm.cf(bb, ir.F32, 1.5),
            ref bm.cf(bb, ir.F32, -2.25),
            ref bm.cf(bb, ir.F32, 3.0),
            ref bm.cf(bb, ir.F32, 0.5)
        ]);
        let iv = ref bm.op1(bb, ir.OP_BITCAST, ir.I32X4, fv);
        let iv2 = ref bm.op2(bb, ir.OP_ADD, ir.I32X4, iv, ref bm.op1(bb, ir.OP_VSPLAT, ir.I32X4, ref bm.ci(bb, ir.I32, 8388608)));
        let fv2 = ref bm.op1(bb, ir.OP_BITCAST, ir.F32X4, iv2);
        show(ref bm, bb, slot, iv);
        show(ref bm, bb, slot, fv2);
        ref bm.ret(bb, ref bm.ci(bb, ir.I32, 0));
        let bwant = interp.interp(bm.m, "main", [0, 0]);
        if bwant.err != "" {
            ref tt.errorf("{arch} interp: {bwant.err}");
            continue;
        }
        if h.nativeHost(arch) {
            var bo = h.opts();
            bo.arch = arch;
            let bgot = h.run(ref tt, ref bm.m, bo);
            if bgot.ok && bgot.out != bwant.out {
                ref tt.errorf("{arch}: got {h.quote(bgot.out)}, want {h.quote(bwant.out)}");
            }
        }
    }
}
