// be_fuzz: compiler/backend/fuzz_test.go. Random program differential
// testing: random functions with mixed-width arithmetic, conversions,
// selects, diamonds with phis, bounded loops, memory traffic and calls are
// compiled and executed, and their output is compared with the IR
// interpreter (the reference semantics). Programs the interpreter reports
// as undefined are skipped.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.verify;
import mir.print;
import mir.interp;
import std.os;

// Gen is Go's gen: pools holds the values of each type (by ir type id).
struct Gen {
    h.Rng r;
    h.Mod m;
    int b;
    List<List<int>> pools;
    int mem; // alloca of 64 bytes
    int depth;
    int n;
}

fn genInts() : List<int> { [ir.I8, ir.I16, ir.I32, ir.I64] }

fn emptyPools() : List<List<int>> {
    var p = List<List<int>>();
    var i = 0;
    while i <= ir.PTR {
        ref p.push(List<int>());
        i += 1;
    }
    p
}

fn minInt(int a, int b) : int { if a < b { a } else { b } }

impl Gen {
    fn pick(ref self, int t) : int {
        let n = self.pools[t].len();
        if n == 0 || ref self.r.intn(8) == 0 {
            if t == ir.F32 || t == ir.F64 {
                let List<f64> fs = [f64(0.0), f64(1.0), f64(-2.5), f64(0.125), f64(1e6), f64(-3e-3)];
                return ref self.m.cf(self.b, t, fs[ref self.r.intn(6)]);
            }
            if t == ir.I1 { return ref self.m.ci(self.b, t, ref self.r.intn(2)); }
            let List<int> is = [0, 1, -1, 2, 3, 7, 100, -128, 255, 1 << 20, 305419896, -2147483647];
            return ref self.m.ci(self.b, t, is[ref self.r.intn(12)]);
        }
        // prefer recent values
        var i = n - 1 - ref self.r.intn(minInt(n, 6));
        if ref self.r.intn(3) == 0 { i = ref self.r.intn(n); }
        self.pools[t][i]
    }

    fn add(ref self, int v) : int {
        let t = self.m.vtype(v);
        ref self.pools[t].push(v);
        self.n += 1;
        v
    }

    fn randInt(ref self) : int { genInts()[ref self.r.intn(4)] }

    fn op2(ref self, int o, int t, int x, int y) : int { ref self.m.op2(self.b, o, t, x, y) }
    fn op1(ref self, int o, int t, int x) : int { ref self.m.op1(self.b, o, t, x) }
    fn ci(ref self, int t, int x) : int { ref self.m.ci(self.b, t, x) }
    fn cf(ref self, int t, f64 x) : int { ref self.m.cf(self.b, t, x) }

    fn inst(ref self) {
        let k = ref self.r.intn(20);
        if k < 6 { // int binop
            let t = ref self.randInt();
            let x = ref self.pick(t);
            var y = ref self.pick(t);
            let List<int> ops = [ir.OP_ADD, ir.OP_SUB, ir.OP_MUL, ir.OP_AND, ir.OP_OR, ir.OP_XOR, ir.OP_SHL, ir.OP_LSHR, ir.OP_ASHR,
                ir.OP_UDIV, ir.OP_UREM, ir.OP_SDIV, ir.OP_SREM];
            let o = ops[ref self.r.intn(ops.len())];
            if o == ir.OP_UDIV || o == ir.OP_UREM {
                y = ref self.op2(ir.OP_OR, t, y, ref self.ci(t, 1));
            } else if o == ir.OP_SDIV || o == ir.OP_SREM {
                y = ref self.op2(ir.OP_ADD, t, ref self.op2(ir.OP_AND, t, y, ref self.ci(t, 63)), ref self.ci(t, 1));
            }
            ref self.add(ref self.op2(o, t, x, y));
        } else if k < 7 {
            let t = ref self.randInt();
            let o = if ref self.r.intn(2) == 0 { ir.OP_NEG } else { ir.OP_NOT };
            ref self.add(ref self.op1(o, t, ref self.pick(t)));
        } else if k < 9 { // compare + select
            let t = ref self.randInt();
            let p = h.intPreds()[ref self.r.intn(10)];
            let x = ref self.pick(t);
            let y = ref self.pick(t);
            let c = ref self.m.icmp(self.b, p, x, y);
            if ref self.r.intn(4) == 0 { ref self.add(c); }
            let rt = ref self.randInt();
            let a = ref self.pick(rt);
            let bb = ref self.pick(rt);
            ref self.add(ref self.m.op3(self.b, ir.OP_SELECT, rt, c, a, bb));
        } else if k < 11 { // int conversions
            let from = ref self.randInt();
            let to = ref self.randInt();
            if ir.size(from) < ir.size(to) {
                let o = if ref self.r.intn(2) == 0 { ir.OP_SEXT } else { ir.OP_ZEXT };
                ref self.add(ref self.op1(o, to, ref self.pick(from)));
            } else if ir.size(from) > ir.size(to) {
                ref self.add(ref self.op1(ir.OP_TRUNC, to, ref self.pick(from)));
            } else {
                let c = self.pools[ir.I1].len();
                if c > 0 {
                    let v = self.pools[ir.I1][ref self.r.intn(c)];
                    ref self.add(ref self.op1(ir.OP_ZEXT, to, v));
                }
            }
        } else if k < 13 { // float ops
            let ft = if ref self.r.intn(2) == 0 { ir.F32 } else { ir.F64 };
            if ref self.r.intn(3) == 0 {
                let it = ref self.randInt();
                let cv = if ref self.r.intn(2) == 0 { ir.OP_SITOFP } else { ir.OP_UITOFP };
                ref self.add(ref self.op1(cv, ft, ref self.pick(it)));
                return;
            }
            let x = ref self.pick(ft);
            let y = ref self.pick(ft);
            let w = ref self.r.intn(9);
            if w == 0 || w == 1 {
                ref self.add(ref self.op2(ir.OP_FADD, ft, x, y));
            } else if w == 2 {
                ref self.add(ref self.op2(ir.OP_FSUB, ft, x, y));
            } else if w == 3 {
                ref self.add(ref self.op2(ir.OP_FMUL, ft, x, y));
            } else if w == 4 {
                ref self.add(ref self.op2(ir.OP_FDIV, ft, x, y));
            } else if w == 5 {
                let o = if ref self.r.intn(2) == 0 { ir.OP_FMIN } else { ir.OP_FMAX };
                ref self.add(ref self.op2(o, ft, x, y));
            } else if w == 6 {
                ref self.add(ref self.op1(ir.OP_FSQRT, ft, ref self.op1(ir.OP_FABS, ft, x)));
            } else if w == 7 {
                ref self.add(ref self.op1(ir.OP_FNEG, ft, x));
            } else {
                if ft == ir.F64 {
                    ref self.add(ref self.op1(ir.OP_FPTRUNC, ir.F32, x));
                } else {
                    ref self.add(ref self.op1(ir.OP_FPEXT, ir.F64, x));
                }
            }
        } else if k < 14 { // float -> int via clamping (defined conversion)
            let ft = if ref self.r.intn(2) == 0 { ir.F32 } else { ir.F64 };
            let x = ref self.pick(ft);
            let cl = ref self.op2(ir.OP_FMAX, ft, ref self.op2(ir.OP_FMIN, ft, x, ref self.cf(ft, f64(1e9))), ref self.cf(ft, f64(-1e9)));
            ref self.add(ref self.op1(ir.OP_FPTOSI, ir.I64, cl));
            if ref self.r.intn(2) == 0 {
                let List<int> ps = [ir.PRED_FLT, ir.PRED_FEQ, ir.PRED_FNE, ir.PRED_FGE, ir.PRED_FUNO];
                let p = ps[ref self.r.intn(5)];
                let y = ref self.pick(ft);
                let c = ref self.m.fcmp(self.b, p, x, y);
                let a = ref self.pick(ir.I64);
                let bb = ref self.pick(ir.I64);
                ref self.add(ref self.m.op3(self.b, ir.OP_SELECT, ir.I64, c, a, bb));
            }
        } else if k < 16 { // memory
            let t = ref self.randInt();
            let idx = ref self.op2(ir.OP_SHL, ir.I64, ref self.op2(ir.OP_AND, ir.I64, ref self.pick(ir.I64), ref self.ci(ir.I64, 7)), ref self.ci(ir.I64, 3));
            let p = ref self.m.ptradd(self.b, self.mem, idx);
            if ref self.r.intn(2) == 0 {
                ref self.m.store(self.b, p, ref self.pick(t));
            } else {
                ref self.add(ref self.m.load(self.b, t, p));
            }
            if ref self.r.intn(6) == 0 {
                let d = ref self.m.ptradd(self.b, self.mem, ref self.ci(ir.I64, ref self.r.intn(8)));
                let n = ref self.ci(ir.I64, ref self.r.intn(40));
                ref self.m.op3(self.b, ir.OP_MEMMOVE, ir.VOID, d, self.mem, n);
            }
        } else if k < 17 { // call
            let a = ref self.pick(ir.I64);
            let bb = ref self.pick(ir.F64);
            let c = ref self.pick(ir.I32);
            ref self.add(ref self.m.call(self.b, "helper", h.sig([ir.I64, ir.F64, ir.I32], ir.I64), [a, bb, c]));
        } else { // control flow
            if self.depth < 3 {
                if ref self.r.intn(2) == 0 {
                    ref self.diamond();
                } else {
                    ref self.loop1();
                }
            }
        }
    }

    fn snapshot(view self) : List<List<int>> {
        var s = List<List<int>>();
        for p in self.pools { ref s.push(p.clone()); }
        s
    }

    fn region(ref self, int n) {
        var i = 0;
        while i < n {
            ref self.inst();
            i += 1;
        }
    }

    fn diamond(ref self) {
        self.depth += 1;
        var saved = self.snapshot();
        let p = h.intPreds()[ref self.r.intn(10)];
        let x = ref self.pick(ir.I64);
        let y = ref self.pick(ir.I64);
        let c = ref self.m.icmp(self.b, p, x, y);
        let th = ref self.m.newBlock(ir.BLOCK_PLAIN);
        let el = ref self.m.newBlock(ir.BLOCK_PLAIN);
        let join = ref self.m.newBlock(ir.BLOCK_PLAIN);
        ref self.m.br(self.b, c, th, el);
        let List<int> types = [ir.I64, ir.I32, ir.F64, ir.I8];
        var tv = List<int>();
        var ev = List<int>();
        self.b = th;
        ref self.region(1 + ref self.r.intn(4));
        for t in types { ref tv.push(ref self.pick(t)); }
        let thEnd = self.b;
        self.pools = saved;
        saved = self.snapshot();
        self.b = el;
        if ref self.r.intn(3) > 0 { ref self.region(1 + ref self.r.intn(4)); }
        for t in types { ref ev.push(ref self.pick(t)); }
        let elEnd = self.b;
        self.pools = saved;
        ref self.m.jump(thEnd, join);
        ref self.m.jump(elEnd, join);
        self.b = join;
        var i = 0;
        while i < types.len() {
            ref self.add(ref self.m.phi(join, types[i], [tv[i], ev[i]]));
            i += 1;
        }
        self.depth -= 1;
    }

    fn loop1(ref self) {
        self.depth += 1;
        let pre = self.b;
        let saved = self.snapshot();
        let trip = 1 + ref self.r.intn(5);
        let hd = ref self.m.newBlock(ir.BLOCK_IF);
        let body = ref self.m.newBlock(ir.BLOCK_PLAIN);
        let exit = ref self.m.newBlock(ir.BLOCK_PLAIN);
        let List<int> types = [ir.I64, ir.I32, ir.F64];
        var inits = List<int>();
        for t in types { ref inits.push(ref self.pick(t)); }
        let zero = ref self.m.ci(pre, ir.I64, 0);
        ref self.m.jump(pre, hd);
        let i = ref self.m.phi(hd, ir.I64, [zero]);
        var acc = List<int>();
        var k = 0;
        while k < types.len() {
            ref acc.push(ref self.m.phi(hd, types[k], [inits[k]]));
            k += 1;
        }
        ref self.m.br(hd, ref self.m.icmp(hd, ir.PRED_SLT, i, ref self.m.ci(hd, ir.I64, trip)), body, exit);
        self.b = body;
        ref self.add(i);
        for a in acc { ref self.add(a); }
        ref self.region(1 + ref self.r.intn(5));
        var next = List<int>();
        for t in types { ref next.push(ref self.pick(t)); }
        ref self.m.addArg(i, ref self.m.op2(self.b, ir.OP_ADD, ir.I64, i, ref self.m.ci(self.b, ir.I64, 1)));
        k = 0;
        while k < acc.len() {
            ref self.m.addArg(acc[k], next[k]);
            k += 1;
        }
        ref self.m.jump(self.b, hd);
        self.pools = saved;
        self.b = exit;
        for a in acc { ref self.add(a); }
        self.depth -= 1;
    }
}

fn genProgram(int seed) : ir.Module {
    var r = h.newRng(seed);
    var m = h.newMod();
    // helper(x i64, y f64, z i32) i64 = x*3 + fptosi(clamp(y)) - z
    ref m.newFunc("helper", [ir.I64, ir.F64, ir.I32], ir.I64);
    let hb = m.entry();
    let cl0 = ref m.op2(hb, ir.OP_FMAX, ir.F64, ref m.op2(hb, ir.OP_FMIN, ir.F64, m.param(1), ref m.cf(hb, ir.F64, f64(1e6))), ref m.cf(hb, ir.F64, f64(-1e6)));
    let x0 = ref m.op2(hb, ir.OP_ADD, ir.I64, ref m.op2(hb, ir.OP_MUL, ir.I64, m.param(0), ref m.ci(hb, ir.I64, 3)), ref m.op1(hb, ir.OP_FPTOSI, ir.I64, cl0));
    ref m.ret(hb, ref m.op2(hb, ir.OP_SUB, ir.I64, x0, ref m.op1(hb, ir.OP_SEXT, ir.I64, m.param(2))));
    let List<int> params = [ir.I64, ir.I64, ir.I32, ir.F64, ir.I8];
    ref m.newFunc("f", params, ir.I64);
    let e = m.entry();
    var g = Gen { r: r, m: m, b: e, pools: emptyPools(), mem: 0, depth: 0, n: 0 };
    g.mem = ref g.m.alloca(e, 64, 8);
    ref g.m.op3(g.b, ir.OP_MEMSET, ir.VOID, g.mem, ref g.m.ci(g.b, ir.I8, 0), ref g.m.ci(g.b, ir.I64, 64));
    for p in g.m.params() { ref g.add(p); }
    ref g.region(10 + ref g.r.intn(30));
    // combine a sample of values into the result
    var res = ref g.m.ci(g.b, ir.I64, 0);
    var ts = genInts();
    ref ts.push(ir.I1);
    for t in ts {
        for v in g.pools[t].clone() {
            if ref g.r.intn(2) == 0 { continue; }
            var x = v;
            if t != ir.I64 { x = ref g.m.op1(g.b, ir.OP_ZEXT, ir.I64, v); }
            res = ref g.m.op2(g.b, ir.OP_ADD, ir.I64, ref g.m.op2(g.b, ir.OP_MUL, ir.I64, res, ref g.m.ci(g.b, ir.I64, 31)), x);
        }
    }
    for v in g.pools[ir.F64].clone() {
        let cl = ref g.m.op2(g.b, ir.OP_FMAX, ir.F64, ref g.m.op2(g.b, ir.OP_FMIN, ir.F64, v, ref g.m.cf(g.b, ir.F64, f64(1e12))), ref g.m.cf(g.b, ir.F64, f64(-1e12)));
        res = ref g.m.op2(g.b, ir.OP_XOR, ir.I64, res, ref g.m.op1(g.b, ir.OP_FPTOSI, ir.I64, cl));
    }
    ref g.m.ret(g.b, res);

    let mb = ref g.m.cmain();
    let sig = h.sig(params, ir.I64);
    var k = 0;
    while k < 4 {
        let a0 = ref g.r.int63() - ref g.r.int63();
        let a1 = ref g.r.intn(200) - 100;
        let a2 = ref g.r.int31();
        let a3 = (ref g.r.float64() - f64(0.5)) * f64(1000.0);
        let a4 = ref g.r.intn(256);
        var args = List<int>();
        ref args.push(ref g.m.ci(mb, ir.I64, a0));
        ref args.push(ref g.m.ci(mb, ir.I64, a1));
        ref args.push(ref g.m.ci(mb, ir.I32, a2));
        ref args.push(ref g.m.cf(mb, ir.F64, a3));
        ref args.push(ref g.m.ci(mb, ir.I8, a4));
        let c = ref g.m.call(mb, "f", sig, args);
        ref g.m.callPrintf(mb, "%lx\n", [c]);
        k += 1;
    }
    ref g.m.ret(mb, ref g.m.ci(mb, ir.I32, 0));
    g.m.m
}

fn fuzzN(int def) : int {
    let s = os.env("BIC_FUZZ_N") ?? "";
    if s == "" { return def; }
    match s.parseInt() {
        Ok(n) => n,
        Err(_) => def,
    }
}

fn TestRandomPrograms(ref t.T tt) { randomPrograms(ref tt, h.testArch(), fuzzN(300), -1); }

// TestRandomProgramsSparseLive: the same programs with register liveness
// always kept as lists, the form a function too large for bits gets.
fn TestRandomProgramsSparseLive(ref t.T tt) { randomPrograms(ref tt, h.testArch(), fuzzN(150), 0); }

// randomPrograms runs n generated programs; denseLiveWords >= 0 sets that
// backend option.
fn randomPrograms(ref t.T tt, str arch, int n, int denseLiveWords) {
    var ran = 0;
    var skipped = 0;
    var seed = 1;
    while seed <= n {
        var m = genProgram(seed);
        let verr = verify.verifyModule(m);
        if verr != "" {
            ref tt.errorf("seed {seed}: generator produced invalid IR: {verr}");
            return;
        }
        let want = interp.interp(m, "main", [0, 0]);
        if want.err != "" {
            // a trap or an undefined result
            skipped += 1;
            seed += 1;
            continue;
        }
        var o = h.opts();
        o.arch = arch;
        if denseLiveWords >= 0 { o.denseLiveWords = denseLiveWords; }
        let text = print.moduleString(m);
        let got = h.run(ref tt, ref m, o);
        if !got.ok { return; }
        if got.out != want.out || got.code != 0 {
            ref tt.errorf("seed {seed}: got {h.quote(got.out)} (exit {got.code}), want {h.quote(want.out)}\n{text}");
            return;
        }
        ran += 1;
        seed += 1;
    }
    if ran < n / 2 { ref tt.errorf("too many skipped programs: {skipped}"); }
}
