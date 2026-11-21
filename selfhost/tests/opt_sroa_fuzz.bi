// opt_sroa_fuzz: the test of compiler/opt/sroa_fuzz_test.go.

import tests.t;
import tests.rng;
import tests.opt_helpers as h;
import mir.ir;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mopt.opt;
import mopt.sroa;
import std.os;

fn intOfSize(int n) : int {
    if n == 1 { return ir.I8; }
    if n == 2 { return ir.I16; }
    if n == 4 { return ir.I32; }
    ir.I64
}

fn ptrAt(ref ir.Func f, int b, int a, int off) : int {
    if off == 0 { return a; }
    let c = ref f.constIntValue(ir.I64, off);
    ref f.append2(b, ir.OP_PTRADD, ir.PTR, a, c)
}

// genSROA builds one random function f(i64, i64) i64 of mixed-width,
// unaligned and overlapping accesses and copies on small allocas.
fn genSROA(int seed) : ir.Module {
    var r = rng.newRand(seed);
    let types = [ir.I8, ir.I16, ir.I32, ir.I64, ir.F32, ir.F64, ir.I1];
    var m = ir.newModule();
    let fi = ref m.newFunc("f", [ir.I64, ir.I64], ir.I64);
    var f = mem.take(m.funcs[fi]);
    f.linkage = ir.LINK_EXPORT;
    let b = f.entry();
    var allocs = List<int>();
    var k = ref r.intn(2) + 1;
    while k > 0 {
        let a = ref f.append0(b, ir.OP_ALLOCA, ir.PTR);
        f.vAuxInt[a] = 16;
        f.vAux2[a] = [1, 2, 4, 8][ref r.intn(4)];
        ref allocs.push(a);
        let fill = ref f.constIntValue(ir.I8, ref r.intn(3));
        let n16 = ref f.constIntValue(ir.I64, 16);
        ref f.append3(b, ir.OP_MEMSET, ir.VOID, a, fill, n16);
        k -= 1;
    }
    var acc = ref f.constIntValue(ir.I64, 0);
    k = ref r.intn(12) + 2;
    while k > 0 {
        k -= 1;
        let a = allocs[ref r.intn(allocs.len())];
        var t = types[ref r.intn(7)];
        let off = ref r.intn(16 - ir.size(t) + 1);
        let w = ref r.intn(5);
        if w <= 1 {
            // store
            var src = f.paramValues[ref r.intn(2)];
            if ref r.intn(3) == 0 {
                let c = ref f.constIntValue(ir.I64, ref r.int63());
                src = ref f.append2(b, ir.OP_MUL, ir.I64, src, c);
            }
            var x = src;
            if t == ir.F64 {
                x = ref f.append1(b, ir.OP_SITOFP, ir.F64, src);
            } else if t == ir.F32 {
                x = ref f.append1(b, ir.OP_SITOFP, ir.F32, src);
            } else if t != ir.I64 {
                x = ref f.append1(b, ir.OP_TRUNC, t, src);
            }
            let p = ptrAt(ref f, b, a, off);
            ref f.append2(b, ir.OP_STORE, ir.VOID, p, x);
        } else if w <= 3 {
            // load
            if t == ir.I1 {
                t = ir.I8; // an i1 load of an arbitrary byte is undef
            }
            let p = ptrAt(ref f, b, a, off);
            let ld = ref f.append1(b, ir.OP_LOAD, t, p);
            var x = ld;
            if ir.isFloat(t) {
                let bc = ref f.append1(b, ir.OP_BITCAST, intOfSize(ir.size(t)), ld);
                x = ref f.append1(b, ir.OP_ZEXT, ir.I64, bc);
            } else if t != ir.I64 {
                x = ref f.append1(b, ir.OP_ZEXT, ir.I64, ld);
            }
            let c31 = ref f.constIntValue(ir.I64, 31);
            let mu = ref f.append2(b, ir.OP_MUL, ir.I64, acc, c31);
            acc = ref f.append2(b, ir.OP_XOR, ir.I64, mu, x);
        } else {
            // copy
            let d = allocs[ref r.intn(allocs.len())];
            let n = ref r.intn(8) + 1;
            let so = ref r.intn(16 - n + 1);
            let dof = ref r.intn(16 - n + 1);
            if d == a && so < dof + n && dof < so + n { continue; }
            let dp = ptrAt(ref f, b, d, dof);
            let sp = ptrAt(ref f, b, a, so);
            let nc = ref f.constIntValue(ir.I64, n);
            ref f.append3(b, ir.OP_MEMCPY, ir.VOID, dp, sp, nc);
        }
    }
    // final read of every byte so all state is observed
    for a in allocs {
        var off = 0;
        while off < 16 {
            let c7 = ref f.constIntValue(ir.I64, 7);
            let mu = ref f.append2(b, ir.OP_MUL, ir.I64, acc, c7);
            let p = ptrAt(ref f, b, a, off);
            let ld = ref f.append1(b, ir.OP_LOAD, ir.I64, p);
            acc = ref f.append2(b, ir.OP_XOR, ir.I64, mu, ld);
            off += 8;
        }
    }
    f.bKind[b] = ir.BLOCK_RET;
    ref f.setControl(b, acc);
    m.funcs[fi] = f;
    m
}

fn check(ref t.T t, int seed, view str what, view ir.Module m, view ir.Module m2) : bool {
    var k = 0;
    while k < 2 {
        var args = List<int>();
        if k == 0 {
            ref args.push(72623859790382856);
            ref args.push(-283686952306184);
        } else {
            ref args.push(7);
            ref args.push(0);
        }
        let r0 = interp.interp(m, "f", args);
        let r1 = interp.interp(m2, "f", args);
        if r0.err != "" {
            ref t.errorf("seed {seed}: original fails: {r0.err}\n{irp.moduleString(m)}");
            return false;
        }
        if r1.err != "" || r0.r != r1.r {
            ref t.errorf("seed {seed} {what}: {r0.r} vs {r1.r} ({r1.err})\n--- original\n{irp.moduleString(m)}\n--- after\n{irp.moduleString(m2)}");
            return false;
        }
        k += 1;
    }
    true
}

// TestSROAMixedFuzz: random mixed-width, unaligned and overlapping
// accesses and copies on small allocas (the shape of packed / byte-swapped
// structs), checked with the interpreter before and after SROA and the
// full pipeline. Go runs 3000 seeds of math/rand (500 with -short, here
// unless BI_TESTLONG is set; BI_FUZZN overrides both) and this draws from
// tests/rng.bi.
fn TestSROAMixedFuzz(ref t.T t) {
    var n = if h.short() { 500 } else { 3000 };
    let en = os.env("BI_FUZZN") ?? "";
    if en != "" {
        var x = 0;
        var i = 0;
        while i < en.len() {
            x = x * 10 + int(en.byteAt(i)) - 48;
            i += 1;
        }
        if x > 0 { n = x; }
    }
    var seed = 0;
    while seed < n {
        let m = genSROA(seed);
        let e = verify.verifyModule(m);
        if e != "" {
            ref t.errorf("seed {seed}: {e}\n{irp.moduleString(m)}");
            return;
        }
        var m2 = m;
        var pun = false;
        sroa.sroa(ref m2.funcs[0], ref pun, false);
        let e2 = verify.verifyModule(m2);
        if e2 != "" {
            ref t.errorf("seed {seed}: {e2}");
            return;
        }
        if !check(ref t, seed, "sroa", m, m2) { return; }
        var level = 1;
        while level <= 3 {
            var c = opt.newCtx(m, level, false);
            c.verify = true;
            let e3 = opt.optimizeWith(ref c, level);
            if e3 != "" {
                ref t.errorf(e3);
                return;
            }
            if !check(ref t, seed, "O{level}", m, c.m) { return; }
            level += 1;
        }
        seed += 1;
    }
}

fn register(ref t.Suite s) { ref s.add("TestSROAMixedFuzz"); }

fn run(str name, ref t.T tt) : bool {
    if name == "TestSROAMixedFuzz" { TestSROAMixedFuzz(ref tt); return true; }
    false
}
