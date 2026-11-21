// be_div: compiler/backend/div_test.go.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.eval;

// TestDivByConst checks division and remainder by many constants (the
// shift and magic-number sequences that replace the divide instruction)
// at every integer width against eval.fold, on edge values and random ones.
// Each function's results are folded into one hash per line.
fn TestDivByConst(ref t.T tt) { divByConst(ref tt, h.testArch()); }

fn divByConst(ref t.T tt, str arch) {
    let minInt = -9223372036854775807 - 1;
    let maxInt = 9223372036854775807;
    let List<int> divisors = [3, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 17, 19, 21, 23, 24, 25, 27, 31, 33, 37, 41, 49, 60, 63, 65,
        100, 125, 127, 129, 255, 257, 641, 1000, 3600, 7919, 10000, 32767, 65535, 65537, 1000000007,
        2147483647, 2147483649, 4294967294, 4294967295, 10000000000, (1 << 40) + 1, 9223372036854775806, maxInt,
        -3, -5, -7, -10, -100, -641, -1000, -65537, -2147483647, -10000000000, minInt + 1,
        2, 4, 8, 16, 64, 1 << 20, 1 << 31, 1 << 62, -2, -4, -16, -(1 << 31), -(1 << 62), -128, 128, -32768, 32768, 1 << 32,
        0, 1, -1, minInt, -2147483648];
    var inputs = List<int>();
    for x in [0, 1, -1, 2, -2, 3, 7, 9, 10, 99, 100, 101, -99, -100, -101, 127, -128, 128, 255, 256, 32767, -32768, 65535,
        2147483647, -2147483648, 2147483648, 4294967295, 4294967296, 999999999, 1000000006, 1000000007, 1000000008,
        maxInt, minInt, maxInt - 1, minInt + 1, -9223372036854775807, 1311768467463790320] { ref inputs.push(x); }
    var rng = h.newRng(9);
    while inputs.len() < 300 {
        var x = ref rng.u64();
        let k = ref rng.intn(4);
        if k == 0 {
            x = x >> (ref rng.intn(63));
        } else if k == 1 {
            x = ir.normInt(ir.I32, x);
        } else if k == 2 {
            x = ir.normInt(ir.I16, x);
        }
        ref inputs.push(x);
    }
    var m = h.newMod();
    var data = List<u8>();
    for x in inputs {
        var i = 0;
        while i < 8 {
            ref data.push(u8((x >> (8 * i)) & 255));
            i += 1;
        }
    }
    ref m.global("inputs", data.len(), 8, true, data);

    let ops = [ir.OP_SDIV, ir.OP_UDIV, ir.OP_SREM, ir.OP_UREM];
    var cname = List<str>();
    var cty = List<int>();
    var cwant = List<int>();
    for ty in h.intTypes() {
        // drive_T(fp): h = h*31 + zext(fp(trunc(input))) over the inputs
        let name = "drive_{h.tn(ty)}";
        let f = ref m.newFunc(name, [ir.PTR], ir.I64);
        m.m.funcs[f].noInline = true;
        let entry = m.entry();
        let loop0 = ref m.newBlock(ir.BLOCK_PLAIN);
        let exit = ref m.newBlock(ir.BLOCK_RET);
        ref m.jump(entry, loop0);
        let i = ref m.phi(loop0, ir.I64, [ref m.ci(entry, ir.I64, 0)]);
        let hh = ref m.phi(loop0, ir.I64, [ref m.ci(entry, ir.I64, 0)]);
        var x = ref m.load(loop0, ir.I64, ref m.ptradd(loop0, ref m.gaddr(loop0, "inputs"), ref m.op2(loop0, ir.OP_MUL, ir.I64, i, ref m.ci(loop0, ir.I64, 8))));
        if ty != ir.I64 { x = ref m.op1(loop0, ir.OP_TRUNC, ty, x); }
        var r = ref m.callInd(loop0, h.sig([ty], ty), m.param(0), [x]);
        if ty != ir.I64 { r = ref m.op1(loop0, ir.OP_ZEXT, ir.I64, r); }
        let h2 = ref m.op2(loop0, ir.OP_ADD, ir.I64, ref m.op2(loop0, ir.OP_MUL, ir.I64, hh, ref m.ci(loop0, ir.I64, 31)), r);
        let i2 = ref m.op2(loop0, ir.OP_ADD, ir.I64, i, ref m.ci(loop0, ir.I64, 1));
        ref m.addArg(i, i2);
        ref m.addArg(hh, h2);
        ref m.br(loop0, ref m.icmp(loop0, ir.PRED_SLT, i2, ref m.ci(loop0, ir.I64, inputs.len())), loop0, exit);
        ref m.ret(exit, h2);
        for opc in ops {
            var di = 0;
            while di < divisors.len() {
                let cb = eval.mask(ty, divisors[di]);
                var want = 0;
                var ok = true;
                for inp in inputs {
                    var fok = false;
                    let rr = h.fold(opc, ty, ty, 0, [eval.mask(ty, inp), cb], ref fok);
                    if !fok {
                        ok = false;
                        break;
                    }
                    want = want * 31 + eval.mask(ty, rr);
                }
                if ok {
                    let fname = "{h.on(opc)}_{h.tn(ty)}_{di}";
                    let fi = ref m.newFunc(fname, [ty], ty);
                    m.m.funcs[fi].noInline = true;
                    let b = m.entry();
                    ref m.ret(b, ref m.op2(b, opc, ty, m.param(0), ref m.constBits(b, ty, cb)));
                    ref cname.push(fname);
                    ref cty.push(ty);
                    ref cwant.push(want);
                }
                di += 1;
            }
        }
    }
    let b = ref m.cmain();
    var k = 0;
    while k < cname.len() {
        let hv = ref m.call(b, "drive_{h.tn(cty[k])}", h.sig([ir.PTR], ir.I64), [ref m.faddr(b, cname[k])]);
        ref m.callPrintf(b, "%lx\n", [hv]);
        k += 1;
    }
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    var o = h.opts();
    o.arch = arch;
    let res = h.run(ref tt, ref m.m, o);
    if !res.ok { return; }
    if res.code != 0 {
        ref tt.errorf("exit code {res.code}");
        return;
    }
    let lines = h.splitLines(res.out);
    if lines.len() != cname.len() {
        ref tt.errorf("got {lines.len()} lines, want {cname.len()}");
        return;
    }
    var bad = 0;
    k = 0;
    while k < cname.len() {
        let want = h.hex(cwant[k]);
        if lines[k] != want {
            bad += 1;
            if bad < 20 { ref tt.errorf("{cname[k]}: got {lines[k]}, want {want}"); }
        }
        k += 1;
    }
    if bad > 0 { ref tt.errorf("{bad} of {cname.len()} functions differ"); }
}
