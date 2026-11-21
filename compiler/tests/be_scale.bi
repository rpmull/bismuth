// be_scale: compiler/backend/scale_test.go. Compile-time scaling: a large
// function with many blocks, values live across calls and long live
// ranges. (Go logs the compile time; T has no log.)

import tests.t;
import tests.be_help as h;
import tests.be_bench;
import mir.ir;
import mbe.backend;

fn TestLargeFunctionCompileTime(ref t.T tt) {
    if be_bench.short() {
        ref tt.skip("slow");
        return;
    }
    var m = h.newMod();
    ref m.newFunc("id", [ir.I64], ir.I64);
    ref m.ret(m.entry(), m.param(0));
    let sig = h.sig([ir.I64], ir.I64);
    var b = ref m.cmain();
    var acc = ref m.ci(b, ir.I64, 0);
    var keep = List<int>();
    let N = 3000;
    var i = 0;
    while i < N {
        let x = ref m.call(b, "id", sig, [ref m.ci(b, ir.I64, i)]);
        if i % 10 == 0 { ref keep.push(x); }
        let nb = ref m.newBlock(ir.BLOCK_PLAIN);
        let th = ref m.newBlock(ir.BLOCK_PLAIN);
        ref m.br(b, ref m.icmp(b, ir.PRED_SGT, x, ref m.ci(b, ir.I64, i / 2)), th, nb);
        let y = ref m.op2(th, ir.OP_MUL, ir.I64, x, ref m.ci(th, ir.I64, 3));
        ref m.jump(th, nb);
        let p = ref m.phi(nb, ir.I64, [y, x]);
        acc = ref m.op2(nb, ir.OP_ADD, ir.I64, acc, p);
        b = nb;
        i += 1;
    }
    for k in keep { acc = ref m.op2(b, ir.OP_XOR, ir.I64, acc, k); }
    ref m.callPrintf(b, "%ld\n", [acc]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    let img = backend.compile(ref m.m, h.opts());
    if img.len() == 0 { ref tt.errorf("empty image"); }
}
