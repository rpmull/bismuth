// be_misc: compiler/backend/misc_test.go.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.eval;
import mbe.backend;

// switchFn builds f(x T) i64 = switch x { case vals[i]: return i*10+1 ... default: return -1 }
fn switchFn(ref h.Mod m, str name, int ty, view List<int> vals, bool withPhi) {
    ref m.newFunc(name, [ty], ir.I64);
    let b = m.entry();
    ref m.setKind(b, ir.BLOCK_SWITCH);
    ref m.setControl(b, m.param(0));
    var sv = List<int>();
    for v in vals { ref sv.push(v); }
    m.m.funcs[m.cur].bSwitchVals[b] = sv;
    if withPhi {
        let join = ref m.newBlock(ir.BLOCK_RET);
        var ins = List<int>();
        var i = 0;
        while i < vals.len() {
            let c = ref m.newBlock(ir.BLOCK_PLAIN);
            ref m.addEdge(b, c);
            ref m.jump(c, join);
            ref ins.push(ref m.ci(c, ir.I64, i * 10 + 1));
            i += 1;
        }
        let d = ref m.newBlock(ir.BLOCK_PLAIN);
        ref m.addEdge(b, d);
        ref m.jump(d, join);
        ref ins.push(ref m.ci(d, ir.I64, -1));
        let p = ref m.phi(join, ir.I64, ins);
        ref m.ret(join, p);
        return;
    }
    var i = 0;
    while i < vals.len() {
        let c = ref m.newBlock(ir.BLOCK_RET);
        ref m.addEdge(b, c);
        ref m.ret(c, ref m.ci(c, ir.I64, i * 10 + 1));
        i += 1;
    }
    let d = ref m.newBlock(ir.BLOCK_RET);
    ref m.addEdge(b, d);
    ref m.ret(d, ref m.ci(d, ir.I64, -1));
}

fn TestSwitch(ref t.T tt) { switchTest(ref tt, h.testArch()); }

fn switchTest(ref t.T tt, str arch) {
    var o = h.newOpTester();
    let tys = [ir.I64, ir.I64, ir.I32, ir.I32, ir.I8, ir.I8, ir.I64, ir.I16, ir.I64];
    var sws = List<List<int>>();
    ref sws.push([3]);
    ref sws.push([1, 5, 9]);
    ref sws.push([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]); // jump table
    ref sws.push([-5, -3, -1, 0, 2, 4, 6]); // table with negatives
    ref sws.push([-128, -100, -1, 0, 1, 50, 100, 127]); // sparse i8
    ref sws.push([-3, -2, -1, 0, 1, 2]); // dense i8 negatives
    ref sws.push([1, 100, 1000, 10000, 100000, 1 << 40, -(1 << 40), 7]); // binary search, big values
    ref sws.push([10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]); // sparse-ish
    ref sws.push([1 << 50, (1 << 50) + 1, (1 << 50) + 2, (1 << 50) + 3, (1 << 50) + 5]); // table far from zero
    var i = 0;
    while i < sws.len() {
        let ty = tys[i];
        let vals = sws[i];
        for withPhi in [false, true] {
            let name = "sw{i}_{withPhi}";
            switchFn(ref o.m, name, ty, vals, withPhi);
            let sig = h.sig([ty], ir.I64);
            var probe = List<int>();
            for v in vals {
                var d = -2;
                while d <= 2 {
                    let x = ir.normInt(ty, v + d);
                    if !h.hasInt(probe, x) { ref probe.push(x); }
                    d += 1;
                }
            }
            if !h.hasInt(probe, 0) { ref probe.push(0); }
            let big = ir.normInt(ty, 1 << 62);
            if !h.hasInt(probe, big) { ref probe.push(big); }
            for x in probe {
                var want = -1;
                var j = 0;
                while j < vals.len() {
                    if ir.normInt(ty, vals[j]) == x {
                        want = j * 10 + 1;
                        break;
                    }
                    j += 1;
                }
                ref o.add(name, sig, [eval.mask(ty, x)], want, "");
            }
        }
        i += 1;
    }
    ref o.runArch(ref tt, arch);
}

// Struct copies through allocas with memcpy/memmove/memset, small and large.
fn TestMemoryOps(ref t.T tt) { memoryOps(ref tt, h.testArch()); }

fn memoryOps(ref t.T tt, str arch) {
    let sizes = [1, 3, 7, 8, 12, 16, 24, 31, 33, 64, 100, 128, 129, 1000];
    var m = h.newMod();
    let b = ref m.cmain();
    for n in sizes {
        let src = ref m.alloca(m.entry(), n + 16, 8);
        let dst = ref m.alloca(m.entry(), n + 16, 8);
        // fill src with i*7+n, dst with 0xEE via memset
        ref m.op3(b, ir.OP_MEMSET, ir.VOID, dst, ref m.ci(b, ir.I8, 238), ref m.ci(b, ir.I64, n + 16));
        var i = 0;
        while i < n + 16 {
            let p = ref m.ptradd(b, src, ref m.ci(b, ir.I64, i));
            ref m.store(b, p, ref m.ci(b, ir.I8, i * 7 + n));
            i += 1;
        }
        ref m.op3(b, ir.OP_MEMCPY, ir.VOID, ref m.ptradd(b, dst, ref m.ci(b, ir.I64, 1)), src, ref m.ci(b, ir.I64, n));
        // checksum dst: sum of bytes * (index+1)
        var sum = ref m.ci(b, ir.I64, 0);
        i = 0;
        while i < n + 16 {
            let p = ref m.ptradd(b, dst, ref m.ci(b, ir.I64, i));
            let x = ref m.op1(b, ir.OP_ZEXT, ir.I64, ref m.load(b, ir.I8, p));
            sum = ref m.op2(b, ir.OP_ADD, ir.I64, sum, ref m.op2(b, ir.OP_MUL, ir.I64, x, ref m.ci(b, ir.I64, i + 1)));
            i += 1;
        }
        // memmove overlapping within src (shift by 3)
        ref m.op3(b, ir.OP_MEMMOVE, ir.VOID, ref m.ptradd(b, src, ref m.ci(b, ir.I64, 3)), src, ref m.ci(b, ir.I64, n));
        var sum2 = ref m.ci(b, ir.I64, 0);
        i = 0;
        while i < n + 3 {
            let p = ref m.ptradd(b, src, ref m.ci(b, ir.I64, i));
            let x = ref m.op1(b, ir.OP_ZEXT, ir.I64, ref m.load(b, ir.I8, p));
            sum2 = ref m.op2(b, ir.OP_ADD, ir.I64, sum2, ref m.op2(b, ir.OP_MUL, ir.I64, x, ref m.ci(b, ir.I64, i + 1)));
            i += 1;
        }
        // memset with a runtime byte
        let byteV = ref m.op1(b, ir.OP_TRUNC, ir.I8, ref m.op2(b, ir.OP_ADD, ir.I64, sum, ref m.ci(b, ir.I64, 0)));
        ref m.op3(b, ir.OP_MEMSET, ir.VOID, dst, byteV, ref m.ci(b, ir.I64, n));
        let last = ref m.op1(b, ir.OP_ZEXT, ir.I64, ref m.load(b, ir.I8, ref m.ptradd(b, dst, ref m.ci(b, ir.I64, n - 1))));
        let after = ref m.op1(b, ir.OP_ZEXT, ir.I64, ref m.load(b, ir.I8, ref m.ptradd(b, dst, ref m.ci(b, ir.I64, n))));
        ref m.callPrintf(b, "%ld %ld %ld %ld %ld\n", [ref m.ci(b, ir.I64, n), sum, sum2, last, after]);
    }
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    // expected
    var want = StrBuf.new();
    for n in sizes {
        var src = List<int>();
        var dst = List<int>();
        var i = 0;
        while i < n + 16 {
            ref dst.push(238);
            ref src.push((i * 7 + n) & 255);
            i += 1;
        }
        i = 0;
        while i < n {
            dst[1 + i] = src[i];
            i += 1;
        }
        var sum = 0;
        i = 0;
        while i < dst.len() {
            sum += dst[i] * (i + 1);
            i += 1;
        }
        let copy = src.clone();
        i = 0;
        while i < n {
            src[3 + i] = copy[i];
            i += 1;
        }
        var sum2 = 0;
        i = 0;
        while i < n + 3 {
            sum2 += src[i] * (i + 1);
            i += 1;
        }
        let bv = sum & 255;
        i = 0;
        while i < n {
            dst[i] = bv;
            i += 1;
        }
        ref want.write("{n} {sum} {sum2} {dst[n - 1]} {dst[n]}\n");
    }
    h.expectArch(ref tt, ref m.m, want.str(), 0, arch);
}

// Globals: data with relocations (pointer tables), bss counters, read-only
// tables, imported data (stderr), function pointer tables in data.
fn TestGlobalsAndFuncPtrs(ref t.T tt) { globalsAndFuncPtrs(ref tt, h.testArch()); }

fn globalsAndFuncPtrs(ref t.T tt, str arch) {
    var m = h.newMod();
    ref m.printf();
    let unary = h.sig([ir.I64], ir.I64);
    var k = 0;
    for mul in [2, 3, 5] {
        ref m.newFunc("mul{k}", [ir.I64], ir.I64);
        let b = m.entry();
        ref m.ret(b, ref m.op2(b, ir.OP_MUL, ir.I64, m.param(0), ref m.ci(b, ir.I64, mul)));
        k += 1;
    }
    let s1 = ref m.str("alpha");
    let s2 = ref m.str("beta");
    // table of {fnptr, strptr} pairs (relro), plus a writable pointer
    let table = ref m.zeroGlobal("table", 48, 8, true);
    ref m.reloc(table, 0, "mul0", 0);
    ref m.reloc(table, 8, s1, 0);
    ref m.reloc(table, 16, "mul1", 0);
    ref m.reloc(table, 24, s2, 1);
    ref m.reloc(table, 32, "mul2", 0);
    ref m.reloc(table, 40, s1, 2);
    let wptr = ref m.zeroGlobal("wptr", 8, 8, false);
    ref m.reloc(wptr, 0, "counter", 0);
    ref m.global("counter", 8, 8, false, List<u8>());
    ref m.global("arr", 80, 16, false, List<u8>());
    ref m.global("init", 16, 8, false, [u8(1), u8(0), u8(0), u8(0), u8(0), u8(0), u8(0), u8(0), u8(2)]);
    let se = ref m.global("stderr", 8, 0, false, List<u8>());
    m.m.globals[se].linkage = ir.LINK_IMPORT;
    let pp0 = ref m.zeroGlobal("putsptr", 8, 8, true);
    ref m.reloc(pp0, 0, "puts", 0);
    let putsSig = h.csig([ir.PTR], ir.I32);
    ref m.importFn("puts", putsSig, "");
    let fputsSig = h.csig([ir.PTR, ir.PTR], ir.I32);
    ref m.importFn("fputs", fputsSig, "");
    let fflushSig = h.csig([ir.PTR], ir.I32);
    ref m.importFn("fflush", fflushSig, "");

    let b = ref m.cmain();
    // loop over table entries
    let hd = ref m.newBlock(ir.BLOCK_IF);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b, hd);
    let i = ref m.phi(hd, ir.I64, [ref m.ci(b, ir.I64, 0)]);
    ref m.br(hd, ref m.icmp(hd, ir.PRED_SLT, i, ref m.ci(hd, ir.I64, 3)), body, exit);
    let base = ref m.ptradd(body, ref m.gaddr(body, "table"), ref m.op2(body, ir.OP_SHL, ir.I64, i, ref m.ci(body, ir.I64, 4)));
    let fnp = ref m.load(body, ir.PTR, base);
    let sp = ref m.load(body, ir.PTR, ref m.ptradd(body, base, ref m.ci(body, ir.I64, 8)));
    let r = ref m.callInd(body, unary, fnp, [ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 10))]);
    // counter += r through the writable pointer
    let cp = ref m.load(body, ir.PTR, ref m.gaddr(body, "wptr"));
    ref m.store(body, cp, ref m.op2(body, ir.OP_ADD, ir.I64, ref m.load(body, ir.I64, cp), r));
    // arr[i*2+1] = r (indexed store into bss)
    let idx = ref m.op2(body, ir.OP_ADD, ir.I64, ref m.op2(body, ir.OP_SHL, ir.I64, i, ref m.ci(body, ir.I64, 1)), ref m.ci(body, ir.I64, 1));
    ref m.store(body, ref m.ptradd(body, ref m.gaddr(body, "arr"), ref m.op2(body, ir.OP_MUL, ir.I64, idx, ref m.ci(body, ir.I64, 8))), r);
    let f1 = ref m.str("%ld %s\n");
    ref m.call(body, "printf", h.printfSig(), [ref m.gaddr(body, f1), r, sp]);
    let ni = ref m.op2(body, ir.OP_ADD, ir.I64, i, ref m.ci(body, ir.I64, 1));
    ref m.jump(body, hd);
    ref m.addArg(i, ni);
    let cnt = ref m.load(exit, ir.I64, ref m.gaddr(exit, "counter"));
    let a3 = ref m.load(exit, ir.I64, ref m.ptradd(exit, ref m.gaddr(exit, "arr"), ref m.ci(exit, ir.I64, 24)));
    let in1 = ref m.load(exit, ir.I64, ref m.ptradd(exit, ref m.gaddr(exit, "init"), ref m.ci(exit, ir.I64, 8)));
    let f2 = ref m.str("%ld %ld %ld\n");
    ref m.call(exit, "printf", h.printfSig(), [ref m.gaddr(exit, f2), cnt, a3, in1]);
    // function pointer to an imported function, from code and from data
    let pp = ref m.faddr(exit, "puts");
    let s3 = ref m.str("via fnptr");
    ref m.callInd(exit, putsSig, pp, [ref m.gaddr(exit, s3)]);
    let s4 = ref m.str("via data");
    ref m.callInd(exit, putsSig, ref m.load(exit, ir.PTR, ref m.gaddr(exit, "putsptr")), [ref m.gaddr(exit, s4)]);
    ref m.call(exit, "fflush", fflushSig, [ref m.ci(exit, ir.PTR, 0)]);
    let s5 = ref m.str("");
    ref m.call(exit, "fputs", fputsSig, [ref m.gaddr(exit, s5), ref m.load(exit, ir.PTR, ref m.gaddr(exit, "stderr"))]);
    ref m.ret(exit, ref m.op1(exit, ir.OP_TRUNC, ir.I32, cnt));
    h.expectArch(ref tt, ref m.m, "20 alpha\n33 eta\n60 pha\n113 33 2\nvia fnptr\nvia data\n", 113, arch);
}

// A C variadic call through a function pointer (an extern c fn type ending
// in `...`): printf's address loaded from memory, called with more float
// and integer arguments than there are argument registers. SysV needs AL
// set to the vector register count; AAPCS64 on Linux passes them as fixed
// ones. Runs for x86-64 and, where qemu-aarch64 is, arm64.
fn variadicModule() : ir.Module {
    var m = h.newMod();
    ref m.printf();
    let pf = ref m.zeroGlobal("pf", 8, 8, true);
    ref m.reloc(pf, 0, "printf", 0);
    let b = ref m.cmain();
    let fp = ref m.load(b, ir.PTR, ref m.gaddr(b, "pf"));
    let format = "%d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %d %.1f %s\n";
    var args = List<int>();
    let fs = ref m.str(format);
    ref args.push(ref m.gaddr(b, fs));
    var i = 1;
    while i <= 9 {
        ref args.push(ref m.ci(b, ir.I32, i));
        ref args.push(ref m.cf(b, ir.F64, f64(i) + 0.5));
        i += 1;
    }
    let e = ref m.str("end");
    ref args.push(ref m.gaddr(b, e));
    ref m.callInd(b, h.printfSig(), fp, args);
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    m.m
}

fn TestVariadicCallInd(ref t.T tt) {
    let want = "1 1.5 2 2.5 3 3.5 4 4.5 5 5.5 6 6.5 7 7.5 8 8.5 9 9.5 end\n";
    for arch in ["amd64", "arm64"] {
        var st = t.newT("{tt.name}/{arch}");
        var m = variadicModule();
        var o = h.opts();
        o.arch = arch;
        let r = h.run(ref st, ref m, o);
        if r.ok && (r.out != want || r.code != 0) {
            ref st.errorf("got {h.quote(r.out)} (exit {r.code}), want {h.quote(want)}");
        }
        sub(ref tt, st);
    }
}

// sub folds a subtest's result into its parent (t.Run): its failures fail
// the parent; a skipped subtest does not.
fn sub(ref t.T tt, view t.T st) {
    for e in st.errors { ref tt.errorf("{st.name}: {e}"); }
}

// Calls with many arguments (stack arguments, mixed int/float) between
// Bismuth functions and to printf.
fn TestManyArgs(ref t.T tt) { manyArgs(ref tt, h.testArch()); }

fn manyArgs(ref t.T tt, str arch) {
    var m = h.newMod();
    var params = List<int>();
    var i = 0;
    while i < 10 {
        ref params.push(ir.I64);
        ref params.push(ir.F64);
        i += 1;
    }
    ref params.push(ir.I32);
    ref params.push(ir.F32);
    ref params.push(ir.I8);
    ref params.push(ir.I16);
    ref m.newFunc("many", params, ir.F64);
    let b = m.entry();
    var acc = ref m.cf(b, ir.F64, f64(0.0));
    i = 0;
    for p in m.params() {
        var x = p;
        let pt = m.vtype(p);
        if pt == ir.I64 {
            x = ref m.op1(b, ir.OP_SITOFP, ir.F64, p);
        } else if pt == ir.F32 {
            x = ref m.op1(b, ir.OP_FPEXT, ir.F64, p);
        } else if pt != ir.F64 {
            x = ref m.op1(b, ir.OP_SITOFP, ir.F64, p);
        }
        acc = ref m.op2(b, ir.OP_FADD, ir.F64, ref m.op2(b, ir.OP_FMUL, ir.F64, acc, ref m.cf(b, ir.F64, f64(1.5))),
            ref m.op2(b, ir.OP_FMUL, ir.F64, x, ref m.cf(b, ir.F64, f64(i + 1))));
        i += 1;
    }
    ref m.ret(b, acc);
    let sig = h.sig(params, ir.F64);

    let mb = ref m.cmain();
    var args = List<int>();
    var want = f64(0.0);
    i = 0;
    for p in params {
        var x = f64(0.0);
        if p == ir.I64 {
            ref args.push(ref m.ci(mb, ir.I64, i * 3 - 7));
            x = f64(i * 3 - 7);
        } else if p == ir.F64 {
            ref args.push(ref m.cf(mb, ir.F64, f64(i) * 0.25));
            x = f64(i) * 0.25;
        } else if p == ir.F32 {
            ref args.push(ref m.cf(mb, ir.F32, f64(2.5)));
            x = f64(2.5);
        } else if p == ir.I32 {
            ref args.push(ref m.ci(mb, ir.I32, -40000));
            x = f64(-40000);
        } else if p == ir.I8 {
            ref args.push(ref m.ci(mb, ir.I8, -5));
            x = f64(-5);
        } else if p == ir.I16 {
            ref args.push(ref m.ci(mb, ir.I16, -300));
            x = f64(-300);
        }
        want = want * 1.5 + x * f64(i + 1);
        i += 1;
    }
    let r = ref m.call(mb, "many", sig, args);
    // printf with 12 ints and 10 doubles (stack args for both)
    var pargs = List<int>();
    var fmtStr = "%.3f";
    ref pargs.push(r);
    i = 0;
    while i < 12 {
        fmtStr = "{fmtStr} %d";
        ref pargs.push(ref m.ci(mb, ir.I32, i * i));
        i += 1;
    }
    i = 0;
    while i < 10 {
        fmtStr = "{fmtStr} %.1f";
        ref pargs.push(ref m.cf(mb, ir.F64, f64(i) + 0.5));
        i += 1;
    }
    ref m.callPrintf(mb, "{fmtStr}\n", pargs);
    ref m.ret(mb, ref m.ci(mb, ir.I32, 0));
    var exp = h.fmtF(want, 3);
    i = 0;
    while i < 12 {
        exp = "{exp} {i * i}";
        i += 1;
    }
    i = 0;
    while i < 10 {
        exp = "{exp} {h.fmtF(f64(i) + 0.5, 1)}";
        i += 1;
    }
    h.expectArch(ref tt, ref m.m, "{exp}\n", 0, arch);
}

fn TestAtomics(ref t.T tt) { atomics(ref tt, h.testArch()); }

fn atomics(ref t.T tt, str arch) {
    var m = h.newMod();
    let b = ref m.cmain();
    for ty in h.intTypes() {
        let s = ref m.alloca(m.entry(), 8, 8);
        ref m.op2(b, ir.OP_ATOMICSTORE, ir.VOID, s, ref m.ci(b, ty, 10));
        let old = ref m.op2(b, ir.OP_ATOMICADD, ty, s, ref m.ci(b, ty, 5));
        let x = ref m.op2(b, ir.OP_ATOMICXCHG, ty, s, ref m.ci(b, ty, 100));
        let ok1 = ref m.op3(b, ir.OP_ATOMICCAS, ir.I1, s, ref m.ci(b, ty, 100), ref m.ci(b, ty, 7));
        let ok2 = ref m.op3(b, ir.OP_ATOMICCAS, ir.I1, s, ref m.ci(b, ty, 100), ref m.ci(b, ty, 9));
        ref m.op0(b, ir.OP_FENCE, ir.VOID);
        let cur = ref m.op1(b, ir.OP_ATOMICLOAD, ty, s);
        let z1 = ref m.op1(b, ir.OP_ZEXT, ir.I64, old);
        let z2 = ref m.op1(b, ir.OP_ZEXT, ir.I64, x);
        let z3 = ref m.op1(b, ir.OP_ZEXT, ir.I64, ok1);
        let z4 = ref m.op1(b, ir.OP_ZEXT, ir.I64, ok2);
        let z5 = ref m.op1(b, ir.OP_ZEXT, ir.I64, cur);
        ref m.callPrintf(b, "%ld %ld %ld %ld %ld\n", [z1, z2, z3, z4, z5]);
    }
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "10 15 1 0 7\n10 15 1 0 7\n10 15 1 0 7\n10 15 1 0 7\n", 0, arch);
}

// Register pressure: many values live across calls and a loop.
fn TestRegisterPressure(ref t.T tt) { registerPressure(ref tt, h.testArch()); }

fn registerPressure(ref t.T tt, str arch) {
    var m = h.newMod();
    let id = ref m.newFunc("id", [ir.I64], ir.I64);
    m.m.funcs[id].noInline = true;
    ref m.ret(m.entry(), m.param(0));
    let sig = h.sig([ir.I64], ir.I64);
    let b = ref m.cmain();
    let N = 40;
    var vals = List<int>();
    var fvals = List<int>();
    var i = 0;
    while i < N {
        ref vals.push(ref m.call(b, "id", sig, [ref m.ci(b, ir.I64, i + 1)]));
        ref fvals.push(ref m.op1(b, ir.OP_SITOFP, ir.F64, vals[i]));
        i += 1;
    }
    let hd = ref m.newBlock(ir.BLOCK_IF);
    let body = ref m.newBlock(ir.BLOCK_PLAIN);
    let exit = ref m.newBlock(ir.BLOCK_RET);
    ref m.jump(b, hd);
    let iv = ref m.phi(hd, ir.I64, [ref m.ci(b, ir.I64, 0)]);
    let acc = ref m.phi(hd, ir.I64, [ref m.ci(b, ir.I64, 0)]);
    let facc = ref m.phi(hd, ir.F64, [ref m.cf(b, ir.F64, f64(0.0))]);
    ref m.br(hd, ref m.icmp(hd, ir.PRED_SLT, iv, ref m.ci(hd, ir.I64, 10)), body, exit);
    var a = acc;
    var fa = facc;
    var k = 0;
    while k < N {
        a = ref m.op2(body, ir.OP_ADD, ir.I64, a, ref m.op2(body, ir.OP_MUL, ir.I64, vals[k], iv));
        fa = ref m.op2(body, ir.OP_FADD, ir.F64, fa, fvals[k]);
        k += 1;
    }
    a = ref m.op2(body, ir.OP_ADD, ir.I64, a, ref m.call(body, "id", sig, [iv]));
    let ni = ref m.op2(body, ir.OP_ADD, ir.I64, iv, ref m.ci(body, ir.I64, 1));
    ref m.jump(body, hd);
    ref m.addArg(iv, ni);
    ref m.addArg(acc, a);
    ref m.addArg(facc, fa);
    var sum = ref m.ci(exit, ir.I64, 0);
    k = 0;
    while k < N {
        sum = ref m.op2(exit, ir.OP_ADD, ir.I64, sum, vals[k]);
        k += 1;
    }
    ref m.callPrintf(exit, "%ld %ld %.1f\n", [acc, sum, facc]);
    ref m.ret(exit, ref m.ci(exit, ir.I32, 0));
    // acc = sum_i (820*i + i) = 821*45
    h.expectArch(ref tt, ref m.m, "{821 * 45} {820} 8200.0\n", 0, arch);
}

// Over-aligned allocas (stack realignment), stack arguments read through
// the frame pointer, and Debug (frame pointer) mode.
fn TestAlignedAllocaAndDebug(ref t.T tt) { alignedAllocaAndDebug(ref tt, h.testArch()); }

fn alignedAllocaAndDebug(ref t.T tt, str arch) {
    for debug in [false, true] {
        var m = h.newMod();
        var params = List<int>();
        var i = 0;
        while i < 9 {
            ref params.push(ir.I64);
            i += 1;
        }
        ref m.newFunc("aligned", params, ir.I64);
        let b = m.entry();
        let a64 = ref m.alloca(b, 100, 64);
        let a32 = ref m.alloca(b, 8, 32);
        let x = ref m.op2(b, ir.OP_OR, ir.I64,
            ref m.op2(b, ir.OP_AND, ir.I64, ref m.op1(b, ir.OP_BITCAST, ir.I64, a64), ref m.ci(b, ir.I64, 63)),
            ref m.op2(b, ir.OP_AND, ir.I64, ref m.op1(b, ir.OP_BITCAST, ir.I64, a32), ref m.ci(b, ir.I64, 31)));
        ref m.store(b, a64, m.param(8));
        ref m.store(b, a32, m.param(7));
        let s = ref m.op2(b, ir.OP_ADD, ir.I64, ref m.load(b, ir.I64, a64), ref m.load(b, ir.I64, a32));
        ref m.ret(b, ref m.op2(b, ir.OP_ADD, ir.I64, s, ref m.op2(b, ir.OP_MUL, ir.I64, x, ref m.ci(b, ir.I64, 1000))));
        let mb = ref m.cmain();
        var args = List<int>();
        i = 0;
        while i < 9 {
            ref args.push(ref m.ci(mb, ir.I64, i * 11));
            i += 1;
        }
        let r = ref m.call(mb, "aligned", h.sig(params, ir.I64), args);
        ref m.callPrintf(mb, "%ld\n", [r]);
        ref m.ret(mb, ref m.ci(mb, ir.I32, 0));
        var o = h.opts();
        o.debug = debug;
        o.arch = arch;
        let got = h.run(ref tt, ref m.m, o);
        if !got.ok { return; }
        if got.out != "165\n" {
            ref tt.errorf("debug={debug}: got {h.quote(got.out)}");
            return;
        }
    }
}

// Exported functions are found by dlsym through the dynamic symbol table.
fn TestDlsymExport(ref t.T tt) { dlsymExport(ref tt, h.testArch()); }

fn dlsymExport(ref t.T tt, str arch) {
    var m = h.newMod();
    var i = 0;
    for name in ["bic_answer", "bic_other", "zeta"] {
        let f = ref m.newFunc(name, List<int>(), ir.I64);
        m.m.funcs[f].linkage = ir.LINK_EXPORT;
        m.m.funcs[f].abi = ir.ABI_C;
        m.m.funcs[f].sig.cabi = true;
        let b = m.entry();
        ref m.ret(b, ref m.ci(b, ir.I64, 40 + i));
        i += 1;
    }
    let dl = ref m.importFn("dlsym", h.csig([ir.PTR, ir.PTR], ir.PTR), "");
    let b = ref m.cmain();
    for name in ["bic_answer", "zeta", "bic_other"] {
        let s = ref m.str(name);
        let p = ref m.call(b, "dlsym", m.m.funcs[dl].sig, [ref m.ci(b, ir.PTR, 0), ref m.gaddr(b, s)]);
        let r = ref m.callInd(b, h.csig(List<int>(), ir.I64), p, List<int>());
        ref m.callPrintf(b, "%ld\n", [r]);
    }
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    h.expectArch(ref tt, ref m.m, "40\n42\n41\n", 0, arch);
}
