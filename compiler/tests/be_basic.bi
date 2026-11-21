// be_basic: compiler/backend/basic_test.go.

import tests.t;
import tests.be_help as h;
import mir.ir;

fn TestReturnCode(ref t.T tt) { returnCode(ref tt, h.testArch()); }

fn returnCode(ref t.T tt, str arch) {
    var m = h.newMod();
    let b = ref m.cmain();
    ref m.ret(b, ref m.ci(b, ir.I32, 42));
    h.expectArch(ref tt, ref m.m, "", 42, arch);
}

fn TestHello(ref t.T tt) { hello(ref tt, h.testArch()); }

fn hello(ref t.T tt, str arch) {
    var m = h.newMod();
    let b = ref m.cmain();
    let w = ref m.str("world");
    ref m.callPrintf(b, "hello %d %s\n", [ref m.ci(b, ir.I32, 7), ref m.gaddr(b, w)]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "hello 7 world\n", 0, arch);
}

// fib(n) = n < 2 ? n : fib(n-1) + fib(n-2)
fn addFib(ref h.Mod m) {
    ref m.newFunc("fib", [ir.I64], ir.I64);
    let b0 = m.entry();
    let n = m.param(0);
    let rec = ref m.newBlock(ir.BLOCK_RET);
    let base = ref m.newBlock(ir.BLOCK_RET);
    ref m.br(b0, ref m.icmp(b0, ir.PRED_SLT, n, ref m.ci(b0, ir.I64, 2)), base, rec);
    ref m.ret(base, n);
    let sig = h.sig([ir.I64], ir.I64);
    let a = ref m.call(rec, "fib", sig, [ref m.op2(rec, ir.OP_SUB, ir.I64, n, ref m.ci(rec, ir.I64, 1))]);
    let c = ref m.call(rec, "fib", sig, [ref m.op2(rec, ir.OP_SUB, ir.I64, n, ref m.ci(rec, ir.I64, 2))]);
    ref m.ret(rec, ref m.op2(rec, ir.OP_ADD, ir.I64, a, c));
}

fn TestFib(ref t.T tt) { fib(ref tt, h.testArch()); }

fn fib(ref t.T tt, str arch) {
    var m = h.newMod();
    addFib(ref m);
    let b = ref m.cmain();
    let r = ref m.call(b, "fib", h.sig([ir.I64], ir.I64), [ref m.ci(b, ir.I64, 30)]);
    ref m.callPrintf(b, "%ld\n", [r]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "832040\n", 0, arch);
}

// Loop with phis: iterative fibonacci with a swap and a sum.
fn TestLoopPhis(ref t.T tt) { loopPhis(ref tt, h.testArch()); }

fn loopPhis(ref t.T tt, str arch) {
    var m = h.newMod();
    let b0 = ref m.cmain();
    let hd = ref m.newBlock(ir.BLOCK_IF);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b0, hd);
    let zero = ref m.ci(b0, ir.I64, 0);
    let one = ref m.ci(b0, ir.I64, 1);
    let i = ref m.phi(hd, ir.I64, [zero]);
    let a = ref m.phi(hd, ir.I64, [zero]);
    let bb = ref m.phi(hd, ir.I64, [one]);
    let sum = ref m.phi(hd, ir.I64, [zero]);
    ref m.br(hd, ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 50)), body, exit);
    let nb = ref m.op2(body, ir.OP_ADD, ir.I64, a, bb);
    let ns = ref m.op2(body, ir.OP_ADD, ir.I64, sum, a);
    let ni = ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1));
    ref m.jump(body, hd);
    ref m.addArg(i, ni);
    ref m.addArg(a, bb); // swap: a <- b, b <- a+b
    ref m.addArg(bb, nb);
    ref m.addArg(sum, ns);
    ref m.callPrintf(exit, "%ld %ld %ld\n", [a, bb, sum]);
    ref m.ret(exit, ref m.ci(exit, ir.I32, 0));
    // fib(50)=12586269025, fib(51)=20365011074, sum fib(0..49)=fib(51)-1
    h.expectArch(ref tt, ref m.m, "12586269025 20365011074 20365011073\n", 0, arch);
}
