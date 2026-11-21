// be_simd: SIMD vector values (F32X2, F32X4, F64X2) in the backends.
// Every vector op is compiled and run, with values in registers, spilled
// across calls and carried by phis; the printed lane bits must match the
// interpreter. x86-64 lowers vectors to packed SSE; arm64 scalarizes
// them (mir/scalarize.bi).

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.interp;
import mir.print;
import mir.verify;
import mir.scalarize;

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
