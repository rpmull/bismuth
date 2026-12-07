// be_ops: compiler/backend/ops_test.go. Differential tests: every scalar
// op is compiled in several operand forms (registers, immediates, folded
// loads, fused branches) and evaluated on many inputs; the results must
// match eval.fold, the reference semantics (be_help.OpTester).

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.eval;

fn binOps() : List<int> {
    [ir.OP_ADD, ir.OP_SUB, ir.OP_MUL, ir.OP_AND, ir.OP_OR, ir.OP_XOR, ir.OP_SHL, ir.OP_LSHR, ir.OP_ASHR,
        ir.OP_SDIV, ir.OP_UDIV, ir.OP_SREM, ir.OP_UREM]
}

fn constOperands() : List<int> {
    [0, 1, 2, 3, 5, 7, 8, 9, 10, 12, 13, 16, 31, 32, 33, 63, 64, 100, 1000, -1, -2, -3, -7, -8, -16, -1000,
        2147483647, -2147483648, 305419896, 4886718345, 255, 65535, 4294967295, 641, 1 << 40, -(1 << 40), -9223372036854775807 - 1]
}

// retTrue1 builds `br cond, ret 1, ret 0` (a fused compare and branch).
fn retCond(ref h.OpTester o, int b, int c) {
    let tb = ref o.m.newBlock(ir.BLOCK_RET);
    let fb = ref o.m.newBlock(ir.BLOCK_RET);
    ref o.m.br(b, c, tb, fb);
    ref o.m.ret(tb, ref o.m.ci(tb, ir.I32, 1));
    ref o.m.ret(fb, ref o.m.ci(fb, ir.I32, 0));
}

fn TestIntBinOps(ref t.T tt) { intBinOps(ref tt, h.testArch()); }

fn intBinOps(ref t.T tt, str arch) {
    var o = h.newOpTester();
    for ty in h.intTypes() {
        let vec = h.intVectors(ty);
        for opc in binOps() {
            // register operands
            let name = "{h.on(opc)}_{h.tn(ty)}";
            let sig = h.sig([ty, ty], ty);
            if ref o.begin(name, [ty, ty], ty) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op2(b, opc, ty, o.m.param(0), o.m.param(1)));
            }
            // operands loaded from memory (load folding)
            let mname = "{h.on(opc)}_{h.tn(ty)}_mem";
            if ref o.begin(mname, [ty, ty], ty) {
                let b = o.m.entry();
                let s = ref o.m.alloca(b, 16, 8);
                ref o.m.store(b, s, o.m.param(0));
                let s8 = ref o.m.ptradd(b, s, ref o.m.ci(b, ir.I64, 8));
                ref o.m.store(b, s8, o.m.param(1));
                let x = ref o.m.load(b, ty, s);
                let y = ref o.m.load(b, ty, s8);
                ref o.m.ret(b, ref o.m.op2(b, opc, ty, x, y));
            }
            for x in vec {
                for y in vec {
                    var ok = false;
                    let want = h.fold(opc, ty, ty, 0, [x, y], ref ok);
                    if !ok { continue; }
                    ref o.add(name, sig, [x, y], want, "");
                    if eval.urem(x + y, 3) == 0 { ref o.add(mname, sig, [x, y], want, ""); }
                }
            }
            // constant right / left operands
            let cs = constOperands();
            var ci = 0;
            while ci < cs.len() {
                let c = cs[ci];
                let cb = eval.mask(ty, c);
                let cname = "{h.on(opc)}_{h.tn(ty)}_c{ci}";
                let csig = h.sig([ty], ty);
                if ref o.begin(cname, [ty], ty) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.op2(b, opc, ty, o.m.param(0), ref o.m.constBits(b, ty, cb)));
                }
                let lname = "{h.on(opc)}_{h.tn(ty)}_lc{ci}";
                if ref o.begin(lname, [ty], ty) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.op2(b, opc, ty, ref o.m.constBits(b, ty, cb), o.m.param(0)));
                }
                for x in vec {
                    var ok = false;
                    let want = h.fold(opc, ty, ty, 0, [x, cb], ref ok);
                    if ok { ref o.add(cname, csig, [x], want, "c={c} "); }
                    let lwant = h.fold(opc, ty, ty, 0, [cb, x], ref ok);
                    if ok && ci % 3 == 0 { ref o.add(lname, csig, [x], lwant, "lc={c} "); }
                }
                ci += 1;
            }
        }
        for opc in [ir.OP_NEG, ir.OP_NOT] {
            let name = "{h.on(opc)}_{h.tn(ty)}";
            let sig = h.sig([ty], ty);
            if ref o.begin(name, [ty], ty) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op1(b, opc, ty, o.m.param(0)));
            }
            for x in vec { ref o.add(name, sig, [x], h.fold1(opc, ty, ty, 0, [x]), ""); }
        }
    }
    // I1 logic
    for opc in [ir.OP_AND, ir.OP_OR, ir.OP_XOR, ir.OP_ADD, ir.OP_MUL] {
        let name = "{h.on(opc)}_i1";
        let sig = h.sig([ir.I1, ir.I1], ir.I1);
        if ref o.begin(name, [ir.I1, ir.I1], ir.I1) {
            let b = o.m.entry();
            ref o.m.ret(b, ref o.m.op2(b, opc, ir.I1, o.m.param(0), o.m.param(1)));
        }
        for x in [0, 1] {
            for y in [0, 1] { ref o.add(name, sig, [x, y], h.fold1(opc, ir.I1, ir.I1, 0, [x, y]), ""); }
        }
    }
    let notSig = h.sig([ir.I1], ir.I1);
    if ref o.begin("not_i1", [ir.I1], ir.I1) {
        let b = o.m.entry();
        ref o.m.ret(b, ref o.m.op1(b, ir.OP_NOT, ir.I1, o.m.param(0)));
    }
    ref o.add("not_i1", notSig, [0], 1, "");
    ref o.add("not_i1", notSig, [1], 0, "");
    ref o.runArch(ref tt, arch);
}

fn TestIntCompares(ref t.T tt) { intCompares(ref tt, h.testArch()); }

fn intCompares(ref t.T tt, str arch) {
    var o = h.newOpTester();
    var tys = List<int>();
    ref tys.push(ir.I1);
    for ty in h.intTypes() { ref tys.push(ty); }
    for ty in tys {
        var vec = h.intVectors(ty);
        if ty == ir.I1 { vec = [0, 1]; }
        for p in h.intPreds() {
            let name = "icmp_{h.pn(p)}_{h.tn(ty)}";
            let sig = h.sig([ty, ty], ir.I1);
            if ref o.begin(name, [ty, ty], ir.I1) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.icmp(b, p, o.m.param(0), o.m.param(1)));
            }
            // fused branch
            let bname = "icmpbr_{h.pn(p)}_{h.tn(ty)}";
            let bsig = h.sig([ty, ty], ir.I32);
            if ref o.begin(bname, [ty, ty], ir.I32) {
                let b = o.m.entry();
                retCond(ref o, b, ref o.m.icmp(b, p, o.m.param(0), o.m.param(1)));
            }
            // select on compare (cmov)
            let sname = "icmpsel_{h.pn(p)}_{h.tn(ty)}";
            let ssig = h.sig([ty, ty], ir.I64);
            if ref o.begin(sname, [ty, ty], ir.I64) {
                let b = o.m.entry();
                let c = ref o.m.icmp(b, p, o.m.param(0), o.m.param(1));
                ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ir.I64, c, ref o.m.ci(b, ir.I64, 4369), ref o.m.ci(b, ir.I64, 8738)));
            }
            // compare with memory operand
            let mname = "icmpmem_{h.pn(p)}_{h.tn(ty)}";
            if ref o.begin(mname, [ty, ty], ir.I32) {
                let b = o.m.entry();
                let s = ref o.m.alloca(b, 8, 8);
                ref o.m.store(b, s, o.m.param(1));
                let x = ref o.m.load(b, ty, s);
                retCond(ref o, b, ref o.m.icmp(b, p, o.m.param(0), x));
            }
            for x in vec {
                for y in vec {
                    let want = h.fold1(ir.OP_ICMP, ir.I1, ty, p, [x, y]);
                    ref o.add(name, sig, [x, y], want, "");
                    ref o.add(bname, bsig, [x, y], want, "");
                    ref o.add(sname, ssig, [x, y], if want == 1 { 4369 } else { 8738 }, "");
                    ref o.add(mname, bsig, [x, y], want, "");
                }
            }
            if ty == ir.I1 { continue; }
            let List<int> consts = [0, 1, -1, 100, -100, 2147483647, 305419896, 1 << 40, -9223372036854775807 - 1];
            var ci = 0;
            while ci < consts.len() {
                let c = eval.mask(ty, consts[ci]);
                let cname = "icmpc_{h.pn(p)}_{h.tn(ty)}_{ci}";
                let csig = h.sig([ty], ir.I32);
                if ref o.begin(cname, [ty], ir.I32) {
                    let b = o.m.entry();
                    retCond(ref o, b, ref o.m.icmp(b, p, o.m.param(0), ref o.m.constBits(b, ty, c)));
                }
                let lname = "icmplc_{h.pn(p)}_{h.tn(ty)}_{ci}";
                let lsig = h.sig([ty], ir.I1);
                if ref o.begin(lname, [ty], ir.I1) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.icmp(b, p, ref o.m.constBits(b, ty, c), o.m.param(0)));
                }
                for x in vec {
                    ref o.add(cname, csig, [x], h.fold1(ir.OP_ICMP, ir.I1, ty, p, [x, c]), "");
                    ref o.add(lname, lsig, [x], h.fold1(ir.OP_ICMP, ir.I1, ty, p, [c, x]), "");
                }
                ci += 1;
            }
        }
    }
    ref o.runArch(ref tt, arch);
}

// fvec is the float test inputs as canonical bits of type ft.
fn fvec(int ft) : List<int> {
    let vals = [f64(0.0), f64(0.0), f64(1.0), f64(-1.0), f64(0.5), f64(-0.5), f64(1.5), f64(-1.5), f64(2.5), f64(100.75), f64(-100.75),
        f64(3e9), f64(-3e9), f64(1e18), f64(9.3e18), f64(1.8e19), f64(123456789.123),
        inf(1), inf(-1), nan(), f64(1e-300), f64(3.4e38), f64(1e-45), f64(16777217.0)];
    var r = List<int>();
    for v in vals { ref r.push(eval.fbits(ft, v)); }
    r
}

fn inf(int sign) : f64 { if sign >= 0 { eval.f64From(9218868437227405312) } else { eval.f64From(-4503599627370496) } }

// nan is math.NaN().
fn nan() : f64 { eval.f64From(9221120237041090561) }

fn TestConversions(ref t.T tt) { conversions(ref tt, h.testArch()); }

fn conversions(ref t.T tt, str arch) {
    var o = h.newOpTester();
    let all = [ir.I1, ir.I8, ir.I16, ir.I32, ir.I64];
    for from in all {
        for to in all {
            var ops = List<int>();
            if ir.size(from) < ir.size(to) || (from == ir.I1 && to != ir.I1) {
                ops = [ir.OP_SEXT, ir.OP_ZEXT];
            } else if ir.size(from) > ir.size(to) || (to == ir.I1 && from != ir.I1) {
                ops = [ir.OP_TRUNC];
            }
            for opc in ops {
                let name = "{h.on(opc)}_{h.tn(from)}_{h.tn(to)}";
                let sig = h.sig([from], to);
                if ref o.begin(name, [from], to) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.op1(b, opc, to, o.m.param(0)));
                }
                let mname = "{name}_mem";
                if ref o.begin(mname, [from], to) {
                    let b = o.m.entry();
                    let s = ref o.m.alloca(b, 8, 8);
                    ref o.m.store(b, s, o.m.param(0));
                    ref o.m.ret(b, ref o.m.op1(b, opc, to, ref o.m.load(b, from, s)));
                }
                var vec = h.intVectors(from);
                if from == ir.I1 { vec = [0, 1]; }
                for x in vec {
                    let want = h.fold1(opc, to, from, 0, [x]);
                    ref o.add(name, sig, [x], want, "");
                    ref o.add(mname, sig, [x], want, "");
                }
            }
        }
    }
    // int <-> float
    for it in all {
        for ft in [ir.F32, ir.F64] {
            for opc in [ir.OP_SITOFP, ir.OP_UITOFP] {
                let name = "{h.on(opc)}_{h.tn(it)}_{h.tn(ft)}";
                let sig = h.sig([it], ft);
                if ref o.begin(name, [it], ft) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.op1(b, opc, ft, o.m.param(0)));
                }
                var vec = h.intVectors(it);
                if it == ir.I1 { vec = [0, 1]; }
                for x in [-9223372036854775807, -2047, -1, -9223372036854774784] { ref vec.push(eval.mask(it, x)); }
                for x in vec { ref o.add(name, sig, [x], h.fold1(opc, ft, it, 0, [x]), ""); }
            }
            for opc in [ir.OP_FPTOSI, ir.OP_FPTOUI] {
                let name = "{h.on(opc)}_{h.tn(ft)}_{h.tn(it)}";
                let sig = h.sig([ft], it);
                if ref o.begin(name, [ft], it) {
                    let b = o.m.entry();
                    ref o.m.ret(b, ref o.m.op1(b, opc, it, o.m.param(0)));
                }
                for x in fvec(ft) {
                    var ok = false;
                    let want = h.fold(opc, it, ft, 0, [x], ref ok);
                    if ok { ref o.add(name, sig, [x], want, ""); }
                }
            }
        }
    }
    for k in [0, 1] {
        let from = if k == 0 { ir.F32 } else { ir.F64 };
        let to = if k == 0 { ir.F64 } else { ir.F32 };
        let opc = if from == ir.F64 { ir.OP_FPTRUNC } else { ir.OP_FPEXT };
        let name = "{h.on(opc)}_{h.tn(from)}";
        let sig = h.sig([from], to);
        if ref o.begin(name, [from], to) {
            let b = o.m.entry();
            ref o.m.ret(b, ref o.m.op1(b, opc, to, o.m.param(0)));
        }
        for x in fvec(from) { ref o.add(name, sig, [x], h.fold1(opc, to, from, 0, [x]), ""); }
    }
    let List<int> froms = [ir.F32, ir.I32, ir.F64, ir.I64, ir.PTR, ir.I64];
    let List<int> tos = [ir.I32, ir.F32, ir.I64, ir.F64, ir.I64, ir.PTR];
    var k = 0;
    while k < froms.len() {
        let from = froms[k];
        let to = tos[k];
        let name = "bitcast_{h.tn(from)}_{h.tn(to)}";
        let sig = h.sig([from], to);
        if ref o.begin(name, [from], to) {
            let b = o.m.entry();
            ref o.m.ret(b, ref o.m.op1(b, ir.OP_BITCAST, to, o.m.param(0)));
        }
        for x0 in [0, 1, 1065353216, 2143289344, -4616189618054758400, 4886718345] {
            let x = eval.mask(from, x0);
            ref o.add(name, sig, [x], eval.mask(to, x), "");
        }
        k += 1;
    }
    ref o.runArch(ref tt, arch);
}

fn isZero(int t, int x) : bool {
    if t == ir.F32 { return (x & 2147483647) == 0; }
    (x & 9223372036854775807) == 0
}

fn TestFloatOps(ref t.T tt) { floatOps(ref tt, h.testArch()); }

fn floatOps(ref t.T tt, str arch) {
    var o = h.newOpTester();
    let vals = [f64(0.0), eval.f64From(-9223372036854775807 - 1), f64(1.0), f64(-1.0), f64(0.5), f64(2.0), f64(3.0), f64(-3.25),
        f64(1e10), f64(-1e-10), f64(123.456), inf(1), inf(-1), nan(), f64(1e300), f64(1e-300)];
    for ft in [ir.F32, ir.F64] {
        var vec = List<int>();
        for v in vals { ref vec.push(eval.fbits(ft, v)); }
        for opc in [ir.OP_FADD, ir.OP_FSUB, ir.OP_FMUL, ir.OP_FDIV, ir.OP_FMIN, ir.OP_FMAX] {
            let name = "{h.on(opc)}_{h.tn(ft)}";
            let sig = h.sig([ft, ft], ft);
            if ref o.begin(name, [ft, ft], ft) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op2(b, opc, ft, o.m.param(0), o.m.param(1)));
            }
            let mname = "{name}_mem";
            if ref o.begin(mname, [ft, ft], ft) {
                let b = o.m.entry();
                let s = ref o.m.alloca(b, 8, 8);
                ref o.m.store(b, s, o.m.param(1));
                ref o.m.ret(b, ref o.m.op2(b, opc, ft, o.m.param(0), ref o.m.load(b, ft, s)));
            }
            let cname = "{name}_c";
            let csig = h.sig([ft], ft);
            if ref o.begin(cname, [ft], ft) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op2(b, opc, ft, o.m.param(0), ref o.m.cf(b, ft, f64(2.5))));
            }
            let lname = "{name}_lc";
            if ref o.begin(lname, [ft], ft) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op2(b, opc, ft, ref o.m.cf(b, ft, f64(-0.75)), o.m.param(0)));
            }
            let c25 = eval.fbits(ft, f64(2.5));
            let cm75 = eval.fbits(ft, f64(-0.75));
            for x in vec {
                for y in vec {
                    let want = h.fold1(opc, ft, ft, 0, [x, y]);
                    if (opc == ir.OP_FMIN || opc == ir.OP_FMAX) && isZero(ft, x) && isZero(ft, y) {
                        continue; // sign of zero unspecified
                    }
                    ref o.add(name, sig, [x, y], want, "");
                    ref o.add(mname, sig, [x, y], want, "");
                }
                ref o.add(cname, csig, [x], h.fold1(opc, ft, ft, 0, [x, c25]), "");
                ref o.add(lname, csig, [x], h.fold1(opc, ft, ft, 0, [cm75, x]), "");
            }
        }
        for opc in [ir.OP_FNEG, ir.OP_FABS, ir.OP_FSQRT] {
            let name = "{h.on(opc)}_{h.tn(ft)}";
            let sig = h.sig([ft], ft);
            if ref o.begin(name, [ft], ft) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.op1(b, opc, ft, o.m.param(0)));
            }
            for x in vec { ref o.add(name, sig, [x], h.fold1(opc, ft, ft, 0, [x]), ""); }
        }
        let fpreds = [ir.PRED_FEQ, ir.PRED_FNE, ir.PRED_FLT, ir.PRED_FLE, ir.PRED_FGT, ir.PRED_FGE, ir.PRED_FUNO, ir.PRED_FORD];
        for p in fpreds {
            let name = "fcmp_{h.pn(p)}_{h.tn(ft)}";
            let sig = h.sig([ft, ft], ir.I1);
            if ref o.begin(name, [ft, ft], ir.I1) {
                let b = o.m.entry();
                ref o.m.ret(b, ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1)));
            }
            let bname = "fcmpbr_{h.pn(p)}_{h.tn(ft)}";
            let bsig = h.sig([ft, ft], ir.I32);
            if ref o.begin(bname, [ft, ft], ir.I32) {
                let b = o.m.entry();
                retCond(ref o, b, ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1)));
            }
            // inverted layout: false successor placed first
            let b2name = "fcmpbr2_{h.pn(p)}_{h.tn(ft)}";
            if ref o.begin(b2name, [ft, ft], ir.I32) {
                let b = o.m.entry();
                retCond(ref o, b, ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1)));
                ref o.m.setLikely(b, -1);
            }
            let sname = "fcmpsel_{h.pn(p)}_{h.tn(ft)}";
            let ssig = h.sig([ft, ft], ir.I64);
            if ref o.begin(sname, [ft, ft], ir.I64) {
                let b = o.m.entry();
                let c = ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1));
                ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ir.I64, c, ref o.m.ci(b, ir.I64, 4369), ref o.m.ci(b, ir.I64, 8738)));
            }
            let fsname = "fcmpfsel_{h.pn(p)}_{h.tn(ft)}";
            let fssig = h.sig([ft, ft], ft);
            if ref o.begin(fsname, [ft, ft], ft) {
                let b = o.m.entry();
                let c = ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1));
                ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ft, c, o.m.param(0), o.m.param(1)));
            }
            // the arms exchanged (x < y ? y : x is a max, x > y ? y : x a min:
            // one minss/maxss on x86-64 for the strict compares), and a
            // clamp against a constant with the compare used twice
            let fxname = "fcmpfselx_{h.pn(p)}_{h.tn(ft)}";
            if ref o.begin(fxname, [ft, ft], ft) {
                let b = o.m.entry();
                let c = ref o.m.fcmp(b, p, o.m.param(0), o.m.param(1));
                ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ft, c, o.m.param(1), o.m.param(0)));
            }
            let fcname = "fcmpfselc_{h.pn(p)}_{h.tn(ft)}";
            let fcsig = h.sig([ft], ft);
            if ref o.begin(fcname, [ft], ft) {
                let b = o.m.entry();
                let k = ref o.m.cf(b, ft, f64(2.5));
                let c = ref o.m.fcmp(b, p, o.m.param(0), k);
                let s1 = ref o.m.op3(b, ir.OP_SELECT, ft, c, o.m.param(0), k);
                let s2 = ref o.m.op3(b, ir.OP_SELECT, ft, c, k, o.m.param(0));
                ref o.m.ret(b, ref o.m.op2(b, ir.OP_FSUB, ft, s1, s2));
            }
            let k25 = eval.fbits(ft, f64(2.5));
            for x in vec {
                for y in vec {
                    let want = h.fold1(ir.OP_FCMP, ir.I1, ft, p, [x, y]);
                    ref o.add(name, sig, [x, y], want, "");
                    ref o.add(bname, bsig, [x, y], want, "");
                    ref o.add(b2name, bsig, [x, y], want, "");
                    ref o.add(sname, ssig, [x, y], if want == 1 { 4369 } else { 8738 }, "");
                    ref o.add(fsname, fssig, [x, y], if want == 1 { x } else { y }, "");
                    ref o.add(fxname, fssig, [x, y], if want == 1 { y } else { x }, "");
                }
                let wc = h.fold1(ir.OP_FCMP, ir.I1, ft, p, [x, k25]);
                let d1 = if wc == 1 { x } else { k25 };
                let d2 = if wc == 1 { k25 } else { x };
                ref o.add(fcname, fcsig, [x], h.fold1(ir.OP_FSUB, ft, ft, 0, [d1, d2]), "");
            }
        }
        // clamps between constants, both nestings and each way the compares
        // may be written, with the bounds in order (one maxss and one minss
        // on x86-64), equal, and out of order (where they are not a clamp
        // and must stay the selects they are)
        let bounds = [[f64(0.0), f64(1.0)], [f64(-3.25), f64(2.0)], [f64(1.0), f64(1.0)], [f64(2.0), f64(-1.0)],
            [eval.f64From(-9223372036854775807 - 1), f64(0.0)], [f64(0.0), eval.f64From(-9223372036854775807 - 1)]];
        for bi, bd in bounds {
            for form in 0..8 {
                let name = "fclamp{bi}_{form}_{h.tn(ft)}";
                let sig = h.sig([ft], ft);
                let kb = eval.fbits(ft, bd[0]);
                let hb = eval.fbits(ft, bd[1]);
                // forms 0..3: x < K ? K : m, m the smaller of x and H;
                // forms 4..7: x > H ? H : m, m the larger of x and K;
                // bit 0 writes the outer compare the other way round, bit 1 the inner
                let outerLow = form < 4;
                if ref o.begin(name, [ft], ft) {
                    let b = o.m.entry();
                    let x = o.m.param(0);
                    let kc = ref o.m.cf(b, ft, bd[0]);
                    let hc = ref o.m.cf(b, ft, bd[1]);
                    let oc = if outerLow { kc } else { hc };
                    let ic = if outerLow { hc } else { kc };
                    // inner: x > ic ? ic : x (smaller) or x < ic ? ic : x (larger)
                    var inner = 0;
                    if (form & 2) == 0 {
                        let c2 = ref o.m.fcmp(b, if outerLow { ir.PRED_FGT } else { ir.PRED_FLT }, x, ic);
                        inner = ref o.m.op3(b, ir.OP_SELECT, ft, c2, ic, x);
                    } else {
                        let c2 = ref o.m.fcmp(b, if outerLow { ir.PRED_FLT } else { ir.PRED_FGT }, x, ic);
                        inner = ref o.m.op3(b, ir.OP_SELECT, ft, c2, x, ic);
                    }
                    var c1 = 0;
                    if (form & 1) == 0 {
                        c1 = ref o.m.fcmp(b, if outerLow { ir.PRED_FLT } else { ir.PRED_FGT }, x, oc);
                    } else {
                        c1 = ref o.m.fcmp(b, if outerLow { ir.PRED_FGT } else { ir.PRED_FLT }, oc, x);
                    }
                    ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ft, c1, oc, inner));
                }
                for x in vec {
                    let ob = if outerLow { kb } else { hb };
                    let ib = if outerLow { hb } else { kb };
                    var inner = 0;
                    if (form & 2) == 0 {
                        let t2 = h.fold1(ir.OP_FCMP, ir.I1, ft, if outerLow { ir.PRED_FGT } else { ir.PRED_FLT }, [x, ib]);
                        inner = if t2 == 1 { ib } else { x };
                    } else {
                        let t2 = h.fold1(ir.OP_FCMP, ir.I1, ft, if outerLow { ir.PRED_FLT } else { ir.PRED_FGT }, [x, ib]);
                        inner = if t2 == 1 { x } else { ib };
                    }
                    let t1 = h.fold1(ir.OP_FCMP, ir.I1, ft, if outerLow { ir.PRED_FLT } else { ir.PRED_FGT }, [x, ob]);
                    ref o.add(name, sig, [x], if t1 == 1 { ob } else { inner }, "");
                }
            }
        }
    }
    ref o.runArch(ref tt, arch);
}

fn TestSelectForms(ref t.T tt) { selectForms(ref tt, h.testArch()); }

fn selectForms(ref t.T tt, str arch) {
    var o = h.newOpTester();
    for ty in [ir.I8, ir.I16, ir.I32, ir.I64, ir.F32, ir.F64] {
        // select on an i1 parameter
        let name = "selp_{h.tn(ty)}";
        let sig = h.sig([ir.I1, ty, ty], ty);
        if ref o.begin(name, [ir.I1, ty, ty], ty) {
            let b = o.m.entry();
            ref o.m.ret(b, ref o.m.op3(b, ir.OP_SELECT, ty, o.m.param(0), o.m.param(1), o.m.param(2)));
        }
        var a = 65;
        var c = 90;
        if ty == ir.F32 || ty == ir.F64 {
            a = eval.fbits(ty, f64(1.5));
            c = eval.fbits(ty, f64(-7.0));
        }
        ref o.add(name, sig, [1, a, c], a, "");
        ref o.add(name, sig, [0, a, c], c, "");
        // select on an int compare whose result is used twice
        let name2 = "sel2_{h.tn(ty)}";
        let sig2 = h.sig([ir.I64, ty, ty], ty);
        let fl = ir.isFloat(ty);
        if ref o.begin(name2, [ir.I64, ty, ty], ty) {
            let b = o.m.entry();
            let cnd = ref o.m.icmp(b, ir.PRED_SGT, o.m.param(0), ref o.m.ci(b, ir.I64, 10));
            let s1 = ref o.m.op3(b, ir.OP_SELECT, ty, cnd, o.m.param(1), o.m.param(2));
            let s2 = ref o.m.op3(b, ir.OP_SELECT, ty, cnd, o.m.param(2), o.m.param(1));
            ref o.m.ret(b, ref o.m.op2(b, if fl { ir.OP_FSUB } else { ir.OP_SUB }, ty, s1, s2));
        }
        let sub = if fl { ir.OP_FSUB } else { ir.OP_SUB };
        let want1 = h.fold1(sub, ty, ty, 0, [a, c]);
        let want0 = h.fold1(sub, ty, ty, 0, [c, a]);
        ref o.add(name2, sig2, [11, a, c], want1, "");
        ref o.add(name2, sig2, [10, a, c], want0, "");
    }
    ref o.runArch(ref tt, arch);
}

// TestUMulHFold checks eval's UMulH, the reference the backends are
// tested against, on products worked out by hand.
fn TestUMulHFold(ref t.T tt) {
    let minInt = -9223372036854775807 - 1;
    let List<List<int>> cases = [[-1, -1, -2], [1311768467463790320, -81985529216486896, 1305938385386173474],
        [4294967296, 4294967296, 1], [minInt, 2, 1], [minInt, minInt, 4611686018427387904],
        [-2401053089206453570, 81985529216486895, 71314182153347101], [3, 5, 0], [0, -1, 0]];
    for c in cases {
        let got = h.fold1(ir.OP_UMULH, ir.I64, ir.I64, 0, [c[0], c[1]]);
        if got != c[2] { ref tt.errorf("UMulH {c[0]} {c[1]} = {got}, want {c[2]}"); }
        let swapped = h.fold1(ir.OP_UMULH, ir.I64, ir.I64, 0, [c[1], c[0]]);
        if swapped != c[2] { ref tt.errorf("UMulH {c[1]} {c[0]} = {swapped}, want {c[2]}"); }
    }
}

// TestMulHi compiles UMulH with register, loaded and constant operands,
// next to values that stay live across it (x86-64's MUL writes RAX and
// RDX, and RDX holds the third argument under SysV), and checks the
// results against eval.fold on edge values and random ones.
fn TestMulHi(ref t.T tt) { mulHi(ref tt, h.testArch()); }

fn mulHi(ref t.T tt, str arch) {
    var o = h.newOpTester();
    let ty = ir.I64;
    let op = ir.OP_UMULH;
    var vec = h.intVectors(ty);
    var rng = h.newRng(94);
    for i in 0..24 { ref vec.push(ref rng.u64()); }
    let sig = h.sig([ty, ty], ty);
    if ref o.begin("umulh", [ty, ty], ty) {
        let b = o.m.entry();
        ref o.m.ret(b, ref o.m.op2(b, op, ty, o.m.param(0), o.m.param(1)));
    }
    if ref o.begin("umulh_sq", [ty], ty) {
        let b = o.m.entry();
        ref o.m.ret(b, ref o.m.op2(b, op, ty, o.m.param(0), o.m.param(0)));
    }
    if ref o.begin("umulh_mem", [ty, ty], ty) {
        let b = o.m.entry();
        let s = ref o.m.alloca(b, 16, 8);
        ref o.m.store(b, s, o.m.param(0));
        let s8 = ref o.m.ptradd(b, s, ref o.m.ci(b, ir.I64, 8));
        ref o.m.store(b, s8, o.m.param(1));
        let x = ref o.m.load(b, ty, s);
        let y = ref o.m.load(b, ty, s8);
        ref o.m.ret(b, ref o.m.op2(b, op, ty, x, y));
    }
    // umulh(a, b) + (c ^ a) + c*lo(a, b): c, a and the low product stay live
    let sig3 = h.sig([ty, ty, ty], ty);
    if ref o.begin("umulh_live", [ty, ty, ty], ty) {
        let b = o.m.entry();
        let a0 = o.m.param(0);
        let a1 = o.m.param(1);
        let a2 = o.m.param(2);
        let lo = ref o.m.op2(b, ir.OP_MUL, ty, a0, a1);
        let hi = ref o.m.op2(b, op, ty, a0, a1);
        let x = ref o.m.op2(b, ir.OP_XOR, ty, a2, a0);
        let y = ref o.m.op2(b, ir.OP_MUL, ty, a2, lo);
        ref o.m.ret(b, ref o.m.op2(b, ir.OP_ADD, ty, ref o.m.op2(b, ir.OP_ADD, ty, hi, x), y));
    }
    // core.mulWide's pair, the Mul's operands swapped: one MUL makes both
    // halves on x86-64; a third Mul of the same operands stays separate
    if ref o.begin("umulh_pair", [ty, ty], ty) {
        let b = o.m.entry();
        let a0 = o.m.param(0);
        let a1 = o.m.param(1);
        let lo = ref o.m.op2(b, ir.OP_MUL, ty, a1, a0);
        let hi = ref o.m.op2(b, op, ty, a0, a1);
        let lo2 = ref o.m.op2(b, ir.OP_MUL, ty, a0, a1);
        ref o.m.ret(b, ref o.m.op2(b, ir.OP_XOR, ty, ref o.m.op2(b, ir.OP_ADD, ty, hi, lo2), ref o.m.op2(b, ir.OP_SHL, ty, lo, ref o.m.ci(b, ty, 1))));
    }
    let sig1 = h.sig([ty], ty);
    let List<int> cs = [3, -1, 4294967295, 1 << 40, -6148914691236517206];
    var ci = 0;
    while ci < cs.len() {
        let name = "umulh_c{ci}";
        if ref o.begin(name, [ty], ty) {
            let b = o.m.entry();
            ref o.m.ret(b, ref o.m.op2(b, op, ty, o.m.param(0), ref o.m.ci(b, ty, cs[ci])));
        }
        ci += 1;
    }
    for x in vec {
        for y in vec {
            let want = h.fold1(op, ty, ty, 0, [x, y]);
            ref o.add("umulh", sig, [x, y], want, "");
            if eval.urem(x + 2 * y, 3) == 0 { ref o.add("umulh_pair", sig, [x, y], (want + x * y) ^ (x * y * 2), ""); }
            if eval.urem(x ^ y, 3) == 0 { ref o.add("umulh_mem", sig, [x, y], want, ""); }
            if eval.urem(x + y, 5) == 0 {
                let c = x ^ 85;
                let lo = x * y;
                ref o.add("umulh_live", sig3, [x, y, c], want + (c ^ x) + c * lo, "");
            }
        }
        ref o.add("umulh_sq", sig1, [x], h.fold1(op, ty, ty, 0, [x, x]), "");
        ci = 0;
        while ci < cs.len() {
            ref o.add("umulh_c{ci}", sig1, [x], h.fold1(op, ty, ty, 0, [x, cs[ci]]), "");
            ci += 1;
        }
    }
    ref o.runArch(ref tt, arch);
}
