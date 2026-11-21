// be_cfg: compiler/backend/cfg_test.go.

import tests.t;
import tests.be_help as h;
import mir.ir;

// Pure swap cycles of phis (int and float), three-way rotation.
fn TestPhiSwapCycles(ref t.T tt) { phiSwapCycles(ref tt, h.testArch()); }

fn phiSwapCycles(ref t.T tt, str arch) {
    var m = h.newMod();
    let b0 = ref m.cmain();
    let hd = ref m.newBlock(ir.BLOCK_IF);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b0, hd);
    let i = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 0)]);
    let x = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 1)]);
    let y = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 2)]);
    let a = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 10)]);
    let bb = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 20)]);
    let c = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 30)]);
    let fx = ref m.phi(hd, ir.F64, [ref m.cf(b0, ir.F64, f64(0.5))]);
    let fy = ref m.phi(hd, ir.F64, [ref m.cf(b0, ir.F64, f64(1.5))]);
    ref m.br(hd, ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 7)), body, exit);
    ref m.addArg(i, ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1)));
    ref m.addArg(x, y);
    ref m.addArg(y, x);
    ref m.addArg(a, bb);
    ref m.addArg(bb, c);
    ref m.addArg(c, a);
    ref m.addArg(fx, fy);
    ref m.addArg(fy, fx);
    ref m.jump(body, hd);
    ref m.callPrintf(exit, "%ld %ld %ld %ld %ld %.1f %.1f\n", [x, y, a, bb, c, fx, fy]);
    ref m.ret(exit, ref m.ci(exit, ir.I32, 0));
    // 7 iterations: x,y swapped 7 times -> 2,1; rotation by 7 = by 1 -> 20,30,10
    h.expectArch(ref tt, ref m.m, "2 1 20 30 10 1.5 0.5\n", 0, arch);
}

// Switch and If edges going directly to blocks with phis (critical edges,
// duplicate edges with different phi arguments).
fn TestCriticalEdges(ref t.T tt) { criticalEdges(ref tt, h.testArch()); }

fn criticalEdges(ref t.T tt, str arch) {
    var m = h.newMod();
    ref m.newFunc("classify", [ir.I64], ir.I64);
    let b = m.entry();
    let x = m.param(0);
    let join = ref m.newBlock(ir.BLOCK_RET);
    let other = ref m.newBlock(ir.BLOCK_IF);
    ref m.setKind(b, ir.BLOCK_SWITCH);
    ref m.setControl(b, x);
    m.m.funcs[m.cur].bSwitchVals[b] = [1, 2, 3, 4, 5];
    // cases 1,2 -> join directly, 3 -> join, 4,5 -> other, default -> other
    ref m.addEdge(b, join);
    ref m.addEdge(b, join);
    ref m.addEdge(b, join);
    ref m.addEdge(b, other);
    ref m.addEdge(b, other);
    ref m.addEdge(b, other);
    // other: if x > 4 -> join else join (duplicate edges with different args)
    ref m.setControl(other, ref m.icmp(other, ir.PRED_SGT, x, ref m.ci(other, ir.I64, 4)));
    ref m.addEdge(other, join);
    ref m.addEdge(other, join);
    let k100 = ref m.ci(b, ir.I64, 100);
    let k200 = ref m.ci(b, ir.I64, 200);
    let x7 = ref m.op2(b, ir.OP_MUL, ir.I64, x, ref m.ci(b, ir.I64, 7));
    let xk = ref m.op2(other, ir.OP_ADD, ir.I64, x, ref m.ci(other, ir.I64, 1000));
    let nx = ref m.op2(other, ir.OP_SUB, ir.I64, ref m.ci(other, ir.I64, 0), x);
    let r = ref m.phi(join, ir.I64, [k100, k200, x7, xk, nx]);
    ref m.ret(join, r);
    let sig = h.sig([ir.I64], ir.I64);
    let mb = ref m.cmain();
    for v in [0, 1, 2, 3, 4, 5, 6] {
        let c = ref m.call(mb, "classify", sig, [ref m.ci(mb, ir.I64, v)]);
        ref m.callPrintf(mb, "%ld\n", [c]);
    }
    ref m.ret(mb, ref m.ci(mb, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "0\n100\n200\n21\n-4\n1005\n1006\n", 0, arch);
}

// Loads must not be folded across stores to the same memory.
fn TestLoadStoreOrdering(ref t.T tt) { loadStoreOrdering(ref tt, h.testArch()); }

fn loadStoreOrdering(ref t.T tt, str arch) {
    var m = h.newMod();
    let b = ref m.cmain();
    let p = ref m.alloca(m.entry(), 8, 8);
    ref m.store(b, p, ref m.ci(b, ir.I64, 5));
    let x = ref m.load(b, ir.I64, p);
    ref m.store(b, p, ref m.ci(b, ir.I64, 9));
    let y = ref m.op2(b, ir.OP_ADD, ir.I64, ref m.ci(b, ir.I64, 1), x); // must see 5
    let z = ref m.load(b, ir.I64, p);
    let c = ref m.icmp(b, ir.PRED_EQ, z, ref m.ci(b, ir.I64, 9));
    ref m.store(b, p, ref m.ci(b, ir.I64, 0)); // between compare and its use
    let sel = ref m.op3(b, ir.OP_SELECT, ir.I64, c, ref m.ci(b, ir.I64, 77), ref m.ci(b, ir.I64, 88));
    ref m.callPrintf(b, "%ld %ld\n", [y, sel]);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "6 77\n", 0, arch);
}

// A value computed inside a loop and used after it; an address computed in
// the loop header used in the exit block; a compare used in another block.
fn TestCrossBlockValues(ref t.T tt) { crossBlockValues(ref tt, h.testArch()); }

fn crossBlockValues(ref t.T tt, str arch) {
    var m = h.newMod();
    ref m.global("arr", 80, 8, false, List<u8>());
    let b0 = ref m.cmain();
    let hd = ref m.newBlock(ir.BLOCK_IF);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_IF);
    let yes = ref m.newBlock(ir.BLOCK_RET);
    let no = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b0, hd);
    let i = ref m.phi(hd, ir.I64, [ref m.ci(b0, ir.I64, 0)]);
    let pa = ref m.ptradd(hd, ref m.gaddr(hd, "arr"), ref m.op2(hd, ir.OP_SHL, ir.I64, i, ref m.ci(hd, ir.I64, 3)));
    let lt = ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 9));
    ref m.br(hd, lt, body, exit);
    ref m.store(body, pa, ref m.op2(body, ir.OP_MUL, ir.I64, i, i));
    ref m.addArg(i, ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1)));
    ref m.jump(body, hd);
    // exit: i == 9, pa points to arr[9]
    ref m.store(exit, pa, ref m.ci(exit, ir.I64, 1234));
    let v8 = ref m.load(exit, ir.I64, ref m.ptradd(exit, ref m.gaddr(exit, "arr"), ref m.ci(exit, ir.I64, 64)));
    let v9 = ref m.load(exit, ir.I64, ref m.ptradd(exit, ref m.gaddr(exit, "arr"), ref m.ci(exit, ir.I64, 72)));
    ref m.callPrintf(exit, "%ld %ld %ld\n", [i, v8, v9]);
    ref m.br(exit, ref m.op1(exit, ir.OP_NOT, ir.I1, lt), yes, no);
    ref m.ret(yes, ref m.ci(yes, ir.I32, 3));
    ref m.ret(no, ref m.ci(no, ir.I32, 4));
    h.expectArch(ref tt, ref m.m, "9 64 1234\n", 3, arch);
}

// Unreachable blocks, noreturn calls, undef values, OpCopy.
fn TestMiscOps(ref t.T tt) { miscOps(ref tt, h.testArch()); }

fn miscOps(ref t.T tt, str arch) {
    var m = h.newMod();
    let exitSig = h.csig([ir.I32], ir.VOID);
    let ex = ref m.importFn("exit", exitSig, "");
    m.m.funcs[ex].noReturn = true;
    let b = ref m.cmain();
    let dead = ref m.newBlock(ir.BLOCK_RET);
    ref m.ret(dead, ref m.ci(dead, ir.I32, 99)); // unreachable: no preds
    ref m.op0(b, ir.OP_UNDEF, ir.I64);
    let c = ref m.op1(b, ir.OP_COPY, ir.I64, ref m.op2(b, ir.OP_ADD, ir.I64, ref m.ci(b, ir.I64, 40), ref m.ci(b, ir.I64, 2)));
    ref m.callPrintf(b, "%ld\n", [c]);
    let ff = ref m.importFn("fflush", h.csig([ir.PTR], ir.I32), "");
    ref m.call(b, "fflush", m.m.funcs[ff].sig, [ref m.ci(b, ir.PTR, 0)]);
    ref m.call(b, "exit", exitSig, [ref m.op1(b, ir.OP_TRUNC, ir.I32, c)]);
    ref m.setKind(b, ir.BLOCK_UNREACHABLE);
    h.expectArch(ref tt, ref m.m, "42\n", 42, arch);
}
