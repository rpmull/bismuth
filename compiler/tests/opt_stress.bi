// opt_stress: the tests of compiler/opt/stress_test.go. Go skips
// TestCompileTimeStress with -short and logs timings with t.Logf; the port
// always runs it and prints the timings when BI_TESTLOG is set.

import tests.t;
import tests.opt_helpers as h;
import tests.opt_gen as gen;
import mir.ir;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mir.analysis;
import mopt.opt;
import std.os;
import std.time;

fn logf(view str s) {
    if (os.env("BI_TESTLOG") ?? "") != "" { print(s); }
}

fn zeros(int n) : List<u8> {
    var l = List<u8>();
    var i = 0;
    while i < n {
        ref l.push(u8(0));
        i += 1;
    }
    l
}

// TestCompileTimeStress optimizes very large generated functions and fails
// if any level takes unreasonably long (guards against quadratic passes).
// Go copies the accessor out of genModule(size); the port builds the same
// function (gen.addAccessor).
fn TestCompileTimeStress(ref t.T t) {
    for size in [500, 2000] {
        var g = gen.newGen(size, false);
        g.m.entry = "main";
        ref g.m.addGlobal(gen.dataGlobal("garr", 64, zeros(64), false));
        ref g.m.addGlobal(gen.dataGlobal("gro", 32, zeros(32), true));
        var fmtData = List<u8>();
        for c in [37, 108, 108, 100, 10, 0] { ref fmtData.push(u8(c)); }
        var fg = gen.dataGlobal("fmt", 6, fmtData, true);
        fg.align = 1;
        ref g.m.addGlobal(fg);
        ref g.m.importFunc("printf", gen.printfSig(), "");
        let pan = ref g.m.importFunc("bi_panic_index", gen.sig([ir.I64, ir.I64], ir.VOID), "");
        g.m.funcs[pan].noReturn = true;
        gen.addAccessor(ref g);
        let mi = ref g.function("main", [ir.I64, ir.I32], ir.I64, size);
        let m = mem.take(g.m);
        var n = 0;
        for b in m.funcs[mi].blocks { n += m.funcs[mi].bValues[b].len(); }
        var level = 1;
        while level <= 3 {
            let start = time.now();
            var c = opt.newCtx(m, level, false);
            let e = opt.optimizeWith(ref c, level);
            if e != "" {
                ref t.errorf(e);
                return;
            }
            let d = start.elapsed();
            logf("{n} values, {m.funcs[mi].blocks.len()} blocks: O{level} in {d.millis()}ms -> {opt.countInstrs(h.fnOf(c.m, "main"))} instrs");
            if d.secs() > 60.0 { ref t.errorf("O{level} too slow: {d.millis()}ms"); }
            level += 1;
        }
    }
}

// Many sequential loops in one function (each must still be optimized).
// Go runs 300 loops (40 with -short); the port runs 300.
fn TestManyLoops(ref t.T t) {
    let n = 300;
    var m = ir.newModule();
    let fi = ref m.newFunc("f", [ir.PTR, ir.I64], ir.I64);
    var f = mem.take(m.funcs[fi]);
    f.linkage = ir.LINK_EXPORT;
    var b = f.entry();
    let p = f.paramValues[0];
    let cnt = f.paramValues[1];
    var acc = ref f.append0(b, ir.OP_CONST, ir.I64);
    var k = 0;
    while k < n {
        let hb = ref f.newBlock(ir.BLOCK_IF);
        let body = ref f.newBlock(ir.BLOCK_PLAIN);
        let exit = ref f.newBlock(ir.BLOCK_PLAIN);
        f.bKind[b] = ir.BLOCK_PLAIN;
        ref f.addEdge(b, hb);
        let i = ref f.append0(hb, ir.OP_PHI, ir.I64);
        let a = ref f.append0(hb, ir.OP_PHI, ir.I64);
        let c = ref f.append2(hb, ir.OP_ICMP, ir.I1, i, cnt);
        f.vAuxInt[c] = ir.PRED_SLT;
        ref f.setControl(hb, c);
        ref f.addEdge(hb, body);
        ref f.addEdge(hb, exit);
        let ld = ref f.append1(body, ir.OP_LOAD, ir.I64, p);
        let one = ref f.append0(body, ir.OP_CONST, ir.I64);
        f.vAuxInt[one] = k + 1;
        let mu = ref f.append2(body, ir.OP_MUL, ir.I64, ld, one);
        let a2 = ref f.append2(body, ir.OP_ADD, ir.I64, a, mu);
        let i2 = ref f.append2(body, ir.OP_ADD, ir.I64, i, one);
        ref f.addEdge(body, hb);
        let zero = ref f.append0(b, ir.OP_CONST, ir.I64);
        ref f.addArg(i, zero);
        ref f.addArg(i, i2);
        ref f.addArg(a, acc);
        ref f.addArg(a, a2);
        acc = a;
        b = exit;
        k += 1;
    }
    f.bKind[b] = ir.BLOCK_RET;
    ref f.setControl(b, acc);
    m.funcs[fi] = f;
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    var it = interp.newInterpreter(m);
    let ptr = ref it.alloc(8);
    ref it.writeInt(ptr, 8, 3);
    let want = h.icall(ref it, m, "f", [ptr, 5]);
    let start = time.now();
    var c = opt.newCtx(m, 2, false);
    let e2 = opt.optimizeWith(ref c, 2);
    if e2 != "" {
        ref t.errorf(e2);
        return;
    }
    logf("{n} loops: O2 in {start.elapsed().millis()}ms");
    let m2 = mem.take(c.m);
    var it2 = interp.newInterpreter(m2);
    let ptr2 = ref it2.alloc(8);
    ref it2.writeInt(ptr2, 8, 3);
    let got = h.icall(ref it2, m2, "f", [ptr2, 5]);
    if got.err != "" || got.r != want.r {
        ref t.errorf("got {got.r} want {want.r} ({got.err})");
        return;
    }
    // every loop rotated, with its load hoisted
    let g = h.fnOf(m2, "f");
    let lf = analysis.loops(g, analysis.dominators(g));
    var l = 0;
    while l < lf.count() {
        for bb in lf.blocks[l] {
            for v in g.bValues[bb] {
                if g.vOp[v] == ir.OP_LOAD {
                    ref t.errorf("load left in loop b{lf.header[l]}");
                    return;
                }
            }
        }
        l += 1;
    }
}

fn register(ref t.Suite s) {
    ref s.add("TestCompileTimeStress");
    ref s.add("TestManyLoops");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestCompileTimeStress" { TestCompileTimeStress(ref tt); return true; }
    if name == "TestManyLoops" { TestManyLoops(ref tt); return true; }
    false
}
