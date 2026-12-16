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

// TestDeepJoinChain: one value carried through 20000 joins, as
// "if (x == k) y += k + 1;" repeated in C gives. Register allocation
// coalesces the value's copies along the whole chain and keeps liveness
// for 40000 blocks: this took 6 GB of memory before the coalesced nodes
// gave up their move lists and liveness of a large function became lists.
fn TestDeepJoinChain(ref t.T tt) {
    if be_bench.short() {
        ref tt.skip("slow");
        return;
    }
    let n = 20000;
    var m = h.newMod();
    ref m.newFunc("f", [ir.I64], ir.I64);
    var b = m.entry();
    let x = m.param(0);
    var y = ref m.ci(b, ir.I64, 0);
    var k = 0;
    while k < n {
        let th = ref m.newBlock(ir.BLOCK_PLAIN);
        let nb = ref m.newBlock(ir.BLOCK_PLAIN);
        let c = ref m.icmp(b, ir.PRED_EQ, x, ref m.ci(b, ir.I64, k));
        ref m.br(b, c, th, nb);
        let y2 = ref m.op2(th, ir.OP_ADD, ir.I64, y, ref m.ci(th, ir.I64, k + 1));
        ref m.jump(th, nb);
        // nb's predecessors are b, then th
        y = ref m.phi(nb, ir.I64, [y, y2]);
        b = nb;
        k += 1;
    }
    ref m.ret(b, y);
    let sig = h.sig([ir.I64], ir.I64);
    let mb = ref m.cmain();
    let a = ref m.call(mb, "f", sig, [ref m.ci(mb, ir.I64, 77)]);
    let z = ref m.call(mb, "f", sig, [ref m.ci(mb, ir.I64, n - 1)]);
    let o = ref m.call(mb, "f", sig, [ref m.ci(mb, ir.I64, -1)]);
    ref m.callPrintf(mb, "%ld %ld %ld\n", [a, z, o]);
    ref m.ret(mb, ref m.ci(mb, ir.I32, 0));
    h.expect(ref tt, ref m.m, "78 20000 0\n", 0);
}
