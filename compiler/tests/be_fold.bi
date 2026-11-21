// be_fold: compiler/backend/fold_test.go.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.eval;

// TestShiftOperands checks x op (y shift k) and (y shift k) op x, which
// AArch64 folds into shifted register operands, pointer adds of a shifted
// index computed as values, and multiply-adds, against eval.fold.
fn TestShiftOperands(ref t.T tt) { shiftOperands(ref tt, h.testArch()); }

fn shiftOperands(ref t.T tt, str arch) {
    var o = h.newOpTester();
    let shifts = [ir.OP_SHL, ir.OP_LSHR, ir.OP_ASHR];
    let ops = [ir.OP_ADD, ir.OP_SUB, ir.OP_AND, ir.OP_OR, ir.OP_XOR];
    for ty in h.intTypes() {
        let vec = h.intVectors(ty);
        let nb = ir.bits(ty);
        for sh in shifts {
            for k in [0, 1, 3, nb - 1, nb + 2] {
                let kb = eval.mask(ty, k);
                for opc in ops {
                    for swap in [false, true] {
                        if swap && opc == ir.OP_SUB { continue; }
                        let name = "{h.on(opc)}_{h.on(sh)}_{h.tn(ty)}_{k}_{swap}";
                        let sig = h.sig([ty, ty], ty);
                        if ref o.begin(name, [ty, ty], ty) {
                            let b = o.m.entry();
                            let s = ref o.m.op2(b, sh, ty, o.m.param(1), ref o.m.constBits(b, ty, kb));
                            if swap {
                                ref o.m.ret(b, ref o.m.op2(b, opc, ty, s, o.m.param(0)));
                            } else {
                                ref o.m.ret(b, ref o.m.op2(b, opc, ty, o.m.param(0), s));
                            }
                        }
                        var i = 0;
                        while i < vec.len() {
                            var j = 0;
                            while j < vec.len() {
                                if (i + j) % 5 == 0 {
                                    let x = vec[i];
                                    let y = vec[j];
                                    let s = h.fold1(sh, ty, ty, 0, [y, kb]);
                                    let want = h.fold1(opc, ty, ty, 0, [x, s]);
                                    ref o.add(name, sig, [x, y], want, "");
                                }
                                j += 1;
                            }
                            i += 1;
                        }
                    }
                }
            }
        }
    }
    // x + y*z, y*z + x and x - y*z (madd / msub on AArch64)
    for ty in h.intTypes() {
        let vec = h.intVectors(ty);
        for form in ["add", "addswap", "sub"] {
            let name = "madd_{form}_{h.tn(ty)}";
            let sig = h.sig([ty, ty, ty], ty);
            if ref o.begin(name, [ty, ty, ty], ty) {
                let b = o.m.entry();
                let m = ref o.m.op2(b, ir.OP_MUL, ty, o.m.param(1), o.m.param(2));
                var r = 0;
                if form == "add" {
                    r = ref o.m.op2(b, ir.OP_ADD, ty, o.m.param(0), m);
                } else if form == "addswap" {
                    r = ref o.m.op2(b, ir.OP_ADD, ty, m, o.m.param(0));
                } else {
                    r = ref o.m.op2(b, ir.OP_SUB, ty, o.m.param(0), m);
                }
                ref o.m.ret(b, r);
            }
            var i = 0;
            while i < vec.len() {
                var j = 0;
                while j < vec.len() {
                    let x = vec[i];
                    let y = vec[j];
                    let z = vec[(i * 7 + j * 3) % vec.len()];
                    let m = h.fold1(ir.OP_MUL, ty, ty, 0, [y, z]);
                    let opc = if form == "sub" { ir.OP_SUB } else { ir.OP_ADD };
                    ref o.add(name, sig, [x, y, z], h.fold1(opc, ty, ty, 0, [x, m]), "");
                    j += 1;
                }
                i += 1;
            }
        }
    }
    // p + (i << k) as a value (not folded into a load's address)
    for k in [1, 3, 4, 12] {
        let name = "ptradd_shl_{k}";
        let sig = h.sig([ir.I64, ir.I64], ir.I64);
        if ref o.begin(name, [ir.I64, ir.I64], ir.I64) {
            let b = o.m.entry();
            let base = ref o.m.op1(b, ir.OP_BITCAST, ir.PTR, o.m.param(0));
            let q = ref o.m.ptradd(b, base, ref o.m.op2(b, ir.OP_SHL, ir.I64, o.m.param(1), ref o.m.ci(b, ir.I64, k)));
            ref o.m.ret(b, ref o.m.op1(b, ir.OP_BITCAST, ir.I64, q));
        }
        for x in [0, 4096, 2147418112] {
            for i in [0, 1, 7, 1 << 20, -3] { ref o.add(name, sig, [x, i], x + (i << k), ""); }
        }
    }
    ref o.runArch(ref tt, arch);
}

// TestRotates checks x<<k | x>>(n-k), which x86-64 selects as one ror, in
// both operand orders, and the near misses that must stay two shifts: a
// count that doesn't add up to the width, two different sources, and a
// shift that has another user.
fn TestRotates(ref t.T tt) { rotates(ref tt, h.testArch()); }

fn rotates(ref t.T tt, str arch) {
    var o = h.newOpTester();
    for ty in h.intTypes() {
        let vec = h.intVectors(ty);
        let nb = ir.bits(ty);
        for k in [1, 7, nb / 2, nb - 1] {
            for form in ["rot", "rotswap", "miss", "twox", "shared"] {
                var rk = nb - k;
                if form == "miss" { rk -= 1; }
                let name = "{form}_{h.tn(ty)}_{k}";
                let sig = h.sig([ty, ty], ty);
                if ref o.begin(name, [ty, ty], ty) {
                    let b = o.m.entry();
                    let p0 = o.m.param(0);
                    let p1 = o.m.param(1);
                    var r = 0;
                    if form == "rotswap" {
                        let r1 = ref o.m.op2(b, ir.OP_LSHR, ty, p0, ref o.m.ci(b, ty, rk));
                        let l1 = ref o.m.op2(b, ir.OP_SHL, ty, p0, ref o.m.ci(b, ty, k));
                        r = ref o.m.op2(b, ir.OP_OR, ty, r1, l1);
                    } else if form == "twox" {
                        let l1 = ref o.m.op2(b, ir.OP_SHL, ty, p0, ref o.m.ci(b, ty, k));
                        let r1 = ref o.m.op2(b, ir.OP_LSHR, ty, p1, ref o.m.ci(b, ty, rk));
                        r = ref o.m.op2(b, ir.OP_OR, ty, l1, r1);
                    } else if form == "shared" {
                        let s = ref o.m.op2(b, ir.OP_SHL, ty, p0, ref o.m.ci(b, ty, k));
                        let r1 = ref o.m.op2(b, ir.OP_LSHR, ty, p0, ref o.m.ci(b, ty, rk));
                        r = ref o.m.op2(b, ir.OP_ADD, ty, ref o.m.op2(b, ir.OP_OR, ty, s, r1), s);
                    } else {
                        let l1 = ref o.m.op2(b, ir.OP_SHL, ty, p0, ref o.m.ci(b, ty, k));
                        let r1 = ref o.m.op2(b, ir.OP_LSHR, ty, p0, ref o.m.ci(b, ty, rk));
                        r = ref o.m.op2(b, ir.OP_OR, ty, l1, r1);
                    }
                    ref o.m.ret(b, r);
                }
                var i = 0;
                while i < vec.len() {
                    var j = 0;
                    while j < vec.len() {
                        if (i + j) % 7 == 0 {
                            let x = vec[i];
                            let y = vec[j];
                            let src = if form == "twox" { y } else { x };
                            let l = h.fold1(ir.OP_SHL, ty, ty, 0, [x, eval.mask(ty, k)]);
                            let r = h.fold1(ir.OP_LSHR, ty, ty, 0, [src, eval.mask(ty, rk)]);
                            var want = h.fold1(ir.OP_OR, ty, ty, 0, [l, r]);
                            if form == "shared" { want = h.fold1(ir.OP_ADD, ty, ty, 0, [want, l]); }
                            ref o.add(name, sig, [x, y], want, "");
                        }
                        j += 1;
                    }
                    i += 1;
                }
            }
        }
    }
    ref o.runArch(ref tt, arch);
}
