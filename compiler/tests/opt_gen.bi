// opt_gen: the random program generator of compiler/opt/gen_test.go, for
// differential testing. Programs are shaped like frontend output: every
// local lives in an alloca and is accessed by Load/Store; structs are
// allocas with constant-offset fields copied with Memcpy; arrays are
// indexed with masked indices; loops have bounded trip counts; calls only
// go to earlier functions (plus a bounded recursive one), so every program
// terminates and has no undefined behaviour.
//
// The port follows Go's generator draw for draw, but draws from
// tests/rng.bi instead of math/rand (the tests check properties that hold
// for every generated program), so a seed makes a different program than
// in Go. Values are ids in the function being generated, which is taken
// out of the module while it is built (begin/end).

import tests.rng;
import mir.ir;

struct GVar {
    int p;
    int t;
}

struct GStruct {
    int p;
    List<int> foff;
    List<int> ft;
    int size;
}

struct Gen {
    rng.Rand r;
    ir.Module m;
    // the function being generated (taken out of m.funcs[fi]) and the
    // current block
    ir.Func f;
    int fi;
    int b;
    List<GVar> vars;
    List<GStruct> structs;
    int arr;            // local i64[8]
    int lst;            // the list header {data ptr -> arr, len i64} (Go finds it by a Pos tag)
    List<int> callees;  // function indexes
    List<int> mutators; // void(ptr) on a 16-byte struct {i64, i32, i8}
    int accessor;       // ptr(ptr list, i64 i): bounds-checked slot (-1: none)
    int recur;
    int budget;
    int loopDepth;
    int ifDepth;
    // typeSafe: memory outside allocas is only read with the type class it
    // was written with (programs valid for Ctx.typeBasedAlias)
    bool typeSafe;
    int fscale;         // void(ptr hdr {ptr data, i64 len}, f64 k) over f64 data (-1: none)
    int mk;             // void(ptr out, i64 x): writes a 16-byte struct (sret) (-1: none)
    int fhdr;
    int farr;
}

fn newGen(int seed, bool typeSafe) : Gen {
    Gen {
        r: rng.newRand(seed), m: ir.newModule(), f: ir.emptyFunc("", [], ir.VOID), fi: -1, b: 0,
        vars: List<GVar>(), structs: List<GStruct>(), arr: -1, lst: -1, callees: List<int>(), mutators: List<int>(),
        accessor: -1, recur: -1, budget: 0, loopDepth: 0, ifDepth: 0, typeSafe: typeSafe, fscale: -1, mk: -1, fhdr: -1, farr: -1,
    }
}

fn maxSigned(int t) : int {
    if t == ir.I1 { return 1; }
    rng.lshr(-1, 65 - ir.bits(t))
}

fn minSigned(int t) : int { -maxSigned(t) - 1 }

fn sig(view List<int> params, int ret) : ir.Sig { ir.newSig(params, ret) }

fn printfSig() : ir.Sig {
    var s = ir.newSig([ir.PTR], ir.I32);
    s.cabi = true;
    s.variadic = true;
    s
}

impl Gen {
    // begin takes function fi out of the module to generate it.
    fn begin(ref self, int fi) {
        self.fi = fi;
        self.f = mem.take(self.m.funcs[fi]);
        self.b = self.f.entry();
    }

    // end puts the function back.
    fn end(ref self) {
        self.m.funcs[self.fi] = mem.take(self.f);
        self.fi = -1;
    }

    fn intn(ref self, int n) : int { ref self.r.intn(n) }

    fn intType(ref self) : int {
        if ref self.intn(3) == 0 { return ir.I64; }
        [ir.I8, ir.I16, ir.I32, ir.I64][ref self.intn(4)]
    }

    fn v0(ref self, int op, int t) : int { ref self.f.append0(self.b, op, t) }
    fn v1(ref self, int op, int t, int a) : int { ref self.f.append1(self.b, op, t, a) }
    fn v2(ref self, int op, int t, int a, int c) : int { ref self.f.append2(self.b, op, t, a, c) }
    fn v3(ref self, int op, int t, int a, int c, int d) : int { ref self.f.append3(self.b, op, t, a, c, d) }

    fn fconst(ref self, int t, f64 x) : int {
        let v = ref self.v0(ir.OP_CONST, t);
        self.f.vAuxFloat[v] = x;
        v
    }

    fn cnst(ref self, int t) : int {
        let v = ref self.v0(ir.OP_CONST, t);
        if ir.isFloat(t) {
            var f64 x = 0.0;
            let k = ref self.intn(8);
            if k == 1 { x = 1.0; }
            if k == 2 { x = -1.0; }
            if k == 3 { x = 0.5; }
            if k == 4 { x = 3.25; }
            if k == 5 { x = -7.5; }
            if k == 6 { x = 1.0e10; }
            if k == 7 { x = 100.0; }
            if t == ir.F32 { x = ir.roundF32(x); }
            self.f.vAuxFloat[v] = x;
            return v;
        }
        var x = 0;
        let k = ref self.intn(6);
        if k == 0 {
            x = 0;
        } else if k == 1 {
            x = 1;
        } else if k == 2 {
            x = -1;
        } else if k == 3 {
            x = ref self.intn(16);
        } else if k == 4 {
            x = maxSigned(t);
            if ref self.intn(2) == 0 { x = minSigned(t); }
        } else {
            let a = ref self.r.int63();
            let c = ref self.r.int63();
            x = a - c;
        }
        self.f.vAuxInt[v] = ir.normInt(t, x);
        v
    }

    fn cint(ref self, int t, int x) : int {
        let v = ref self.v0(ir.OP_CONST, t);
        self.f.vAuxInt[v] = ir.normInt(t, x);
        v
    }

    fn conv(ref self, int v, int t) : int {
        let vt = self.f.vType[v];
        if vt == t { return v; }
        if ir.size(vt) < ir.size(t) {
            var op = ir.OP_ZEXT;
            if ref self.intn(2) == 0 { op = ir.OP_SEXT; }
            return ref self.v1(op, t, v);
        }
        ref self.v1(ir.OP_TRUNC, t, v)
    }

    fn leaf(ref self, int t) : int {
        if self.vars.len() == 0 { return ref self.cnst(t); }
        let k = ref self.intn(5);
        if k == 0 || k == 1 { return ref self.cnst(t); }
        if k == 2 {
            if self.f.paramValues.len() > 0 {
                let p = self.f.paramValues[ref self.intn(self.f.paramValues.len())];
                let pt = self.f.vType[p];
                if ir.isInt(pt) && pt != ir.PTR { return ref self.conv(p, t); }
            }
            return ref self.cnst(t);
        }
        let vr = self.vars[ref self.intn(self.vars.len())];
        let ld = ref self.v1(ir.OP_LOAD, vr.t, vr.p);
        ref self.conv(ld, t)
    }

    fn expr(ref self, int t, int depth) : int {
        if depth <= 0 || ref self.intn(4) == 0 { return ref self.leaf(t); }
        let k = ref self.intn(20);
        if k < 8 {
            let op = [ir.OP_ADD, ir.OP_SUB, ir.OP_MUL, ir.OP_AND, ir.OP_OR, ir.OP_XOR, ir.OP_ADD, ir.OP_MUL][ref self.intn(8)];
            let a = ref self.expr(t, depth - 1);
            let c = ref self.expr(t, depth - 1);
            return ref self.v2(op, t, a, c);
        }
        if k < 10 {
            let op = [ir.OP_SHL, ir.OP_LSHR, ir.OP_ASHR][ref self.intn(3)];
            var cnt = 0;
            if ref self.intn(2) == 0 {
                cnt = ref self.cint(t, ref self.intn(ir.bits(t) + 3));
            } else {
                let st = ref self.intType();
                cnt = ref self.expr(st, depth - 1);
            }
            let a = ref self.expr(t, depth - 1);
            return ref self.v2(op, t, a, cnt);
        }
        if k < 12 {
            // safe division
            let x = ref self.expr(t, depth - 1);
            var y = ref self.expr(t, depth - 1);
            if ref self.intn(3) == 0 {
                var d = ref self.intn(9) + 1;
                if ref self.intn(2) == 0 && d > 1 {
                    d = -d; // never -1: MIN / -1 overflows
                }
                y = ref self.cint(t, d);
                if ref self.intn(2) == 0 { y = ref self.cint(t, 1 << ref self.intn(ir.bits(t) - 1)); }
                let op = [ir.OP_SDIV, ir.OP_SREM, ir.OP_UDIV, ir.OP_UREM][ref self.intn(4)];
                return ref self.v2(op, t, x, y);
            }
            if ref self.intn(2) == 0 {
                let one = ref self.cint(t, 1);
                y = ref self.v2(ir.OP_OR, t, y, one);
                var op = ir.OP_UDIV;
                if ref self.intn(2) == 0 { op = ir.OP_UREM; }
                return ref self.v2(op, t, x, y);
            }
            let m3f = ref self.cint(t, 63);
            y = ref self.v2(ir.OP_AND, t, y, m3f);
            let one = ref self.cint(t, 1);
            y = ref self.v2(ir.OP_OR, t, y, one);
            var op = ir.OP_SDIV;
            if ref self.intn(2) == 0 { op = ir.OP_SREM; }
            return ref self.v2(op, t, x, y);
        }
        if k < 13 {
            var op = ir.OP_NEG;
            if ref self.intn(2) == 0 { op = ir.OP_NOT; }
            let a = ref self.expr(t, depth - 1);
            return ref self.v1(op, t, a);
        }
        if k < 16 {
            let c = ref self.cond(depth - 1);
            let a = ref self.expr(t, depth - 1);
            let d = ref self.expr(t, depth - 1);
            return ref self.v3(ir.OP_SELECT, t, c, a, d);
        }
        if k < 18 {
            let st = ref self.intType();
            let e = ref self.expr(st, depth - 1);
            return ref self.conv(e, t);
        }
        // float round trip
        let fe = ref self.fexpr(ir.F64, depth - 1);
        let i = ref self.clampToInt(fe);
        ref self.conv(i, t)
    }

    fn fexpr(ref self, int t, int depth) : int {
        if depth <= 0 || ref self.intn(3) == 0 {
            if ref self.intn(2) == 0 { return ref self.cnst(t); }
            var op = ir.OP_SITOFP;
            if ref self.intn(3) == 0 { op = ir.OP_UITOFP; }
            let st = ref self.intType();
            let e = ref self.expr(st, 1);
            return ref self.v1(op, t, e);
        }
        let k = ref self.intn(7);
        if k == 0 || k == 1 {
            let op = [ir.OP_FADD, ir.OP_FSUB, ir.OP_FMUL, ir.OP_FMIN, ir.OP_FMAX][ref self.intn(5)];
            let a = ref self.fexpr(t, depth - 1);
            let c = ref self.fexpr(t, depth - 1);
            return ref self.v2(op, t, a, c);
        }
        if k == 2 {
            let a = ref self.fexpr(t, depth - 1);
            let c = ref self.cnst(t);
            return ref self.v2(ir.OP_FDIV, t, a, c);
        }
        if k == 3 {
            let op = [ir.OP_FNEG, ir.OP_FABS, ir.OP_FSQRT][ref self.intn(3)];
            let a = ref self.fexpr(t, depth - 1);
            return ref self.v1(op, t, a);
        }
        if k == 4 {
            if t == ir.F64 {
                let a = ref self.fexpr(ir.F32, depth - 1);
                return ref self.v1(ir.OP_FPEXT, t, a);
            }
            let a = ref self.fexpr(ir.F64, depth - 1);
            return ref self.v1(ir.OP_FPTRUNC, t, a);
        }
        let c = ref self.cond(depth - 1);
        let a = ref self.fexpr(t, depth - 1);
        let d = ref self.fexpr(t, depth - 1);
        ref self.v3(ir.OP_SELECT, t, c, a, d)
    }

    fn cond(ref self, int depth) : int {
        if ref self.intn(6) == 0 {
            let a = ref self.fexpr(ir.F64, depth);
            let c = ref self.fexpr(ir.F64, depth);
            let v = ref self.v2(ir.OP_FCMP, ir.I1, a, c);
            self.f.vAuxInt[v] = ir.PRED_FEQ + ref self.intn(8);
            return v;
        }
        let t = ref self.intType();
        let a = ref self.expr(t, depth);
        let c = ref self.expr(t, depth);
        var v = ref self.v2(ir.OP_ICMP, ir.I1, a, c);
        self.f.vAuxInt[v] = ref self.intn(10);
        if ref self.intn(5) == 0 { v = ref self.v1(ir.OP_NOT, ir.I1, v); }
        v
    }

    fn newBlock(ref self) : int { ref self.f.newBlock(ir.BLOCK_PLAIN) }

    fn jump(ref self, int to) {
        self.f.bKind[self.b] = ir.BLOCK_PLAIN;
        ref self.f.addEdge(self.b, to);
        self.b = to;
    }

    fn store(ref self, int p, int x) { ref self.v2(ir.OP_STORE, ir.VOID, p, x); }

    fn ptrAdd(ref self, int p, int off) : int {
        let c = ref self.cint(ir.I64, off);
        ref self.v2(ir.OP_PTRADD, ir.PTR, p, c)
    }

    // call appends a direct call with its signature.
    fn call(ref self, int ret, view str name, view List<int> args, view ir.Sig s) : int {
        let cv = ref self.f.append(self.b, ir.OP_CALL, ret, args);
        self.f.vSym[cv] = name;
        self.f.vSig[cv] = ref self.f.addSig(s);
        cv
    }

    fn randVar(ref self) : GVar { self.vars[ref self.intn(self.vars.len())] }

    // entryAlloca makes an alloca at the start of the entry block (after
    // the params).
    fn entryAlloca(ref self, int size, int align) : int {
        let v = ref self.f.newValue0(ir.OP_ALLOCA, ir.PTR);
        self.f.vAuxInt[v] = size;
        self.f.vAux2[v] = align;
        ref self.f.insertAt(self.f.entry(), self.f.paramValues.len(), v);
        v
    }

    fn alloca(ref self, int size, int align) : int {
        let v = ref self.v0(ir.OP_ALLOCA, ir.PTR);
        self.f.vAuxInt[v] = size;
        self.f.vAux2[v] = align;
        v
    }

    fn struct16(view self) : int {
        var s = -1;
        var i = 0;
        while i < self.structs.len() {
            if self.structs[i].size == 16 { s = i; }
            i += 1;
        }
        s
    }

    fn stmt(ref self) {
        self.budget -= 1;
        if ref self.intn(6) == 0 {
            ref self.stmt2();
            return;
        }
        let k = ref self.intn(22);
        if k < 6 {
            let vr = ref self.randVar();
            let x = ref self.expr(vr.t, 3);
            ref self.store(vr.p, x);
        } else if k < 8 && self.structs.len() > 0 {
            let s = self.structs[ref self.intn(self.structs.len())];
            let fl = ref self.intn(s.foff.len());
            let ft = s.ft[fl];
            let p = ref self.ptrAdd(s.p, s.foff[fl]);
            if ref self.intn(2) == 0 {
                var x = 0;
                if ir.isFloat(ft) { x = ref self.fexpr(ft, 2); } else { x = ref self.expr(ft, 2); }
                ref self.store(p, x);
            } else {
                let ld = ref self.v1(ir.OP_LOAD, ft, p);
                let vr = ref self.randVar();
                var x = 0;
                if ir.isFloat(ft) {
                    let lo = ref self.fconst(ft, -1000000.0);
                    let hi = ref self.fconst(ft, 1000000.0);
                    let mx = ref self.v2(ir.OP_FMAX, ft, ld, lo);
                    let cl = ref self.v2(ir.OP_FMIN, ft, mx, hi);
                    let i = ref self.v1(ir.OP_FPTOSI, ir.I32, cl);
                    x = ref self.conv(i, vr.t);
                } else {
                    x = ref self.conv(ld, vr.t);
                }
                ref self.store(vr.p, x);
            }
        } else if k < 9 && self.structs.len() > 1 {
            let a = self.structs[ref self.intn(self.structs.len())];
            let c = self.structs[ref self.intn(self.structs.len())];
            if a.p != c.p && a.size == c.size {
                let n = ref self.cint(ir.I64, a.size);
                ref self.v3(ir.OP_MEMCPY, ir.VOID, a.p, c.p, n);
            }
        } else if k < 11 {
            // array access with masked index
            let e = ref self.expr(ir.I64, 2);
            let m7 = ref self.cint(ir.I64, 7);
            let idx = ref self.v2(ir.OP_AND, ir.I64, e, m7);
            let c8 = ref self.cint(ir.I64, 8);
            let off = ref self.v2(ir.OP_MUL, ir.I64, idx, c8);
            let p = ref self.v2(ir.OP_PTRADD, ir.PTR, self.arr, off);
            ref self.arrayAccess(p);
        } else if k < 12 {
            // global array access
            let ga = ref self.globalAddr("garr");
            let e = ref self.expr(ir.I64, 2);
            let m7 = ref self.cint(ir.I64, 7);
            let idx = ref self.v2(ir.OP_AND, ir.I64, e, m7);
            let c3 = ref self.cint(ir.I64, 3);
            let sh = ref self.v2(ir.OP_SHL, ir.I64, idx, c3);
            let p = ref self.v2(ir.OP_PTRADD, ir.PTR, ga, sh);
            ref self.arrayAccess(p);
        } else if k < 13 {
            // read-only global
            let ga = ref self.globalAddr("gro");
            let off = (ref self.intn(4)) * 8;
            let p = ref self.ptrAdd(ga, off);
            let vr = ref self.randVar();
            let ld = ref self.v1(ir.OP_LOAD, ir.I64, p);
            let x = ref self.conv(ld, vr.t);
            ref self.store(vr.p, x);
        } else if k < 15 && self.ifDepth < 3 {
            let c = ref self.cond(2);
            let then = ref self.newBlock();
            let els = ref self.newBlock();
            let merge = ref self.newBlock();
            self.f.bKind[self.b] = ir.BLOCK_IF;
            ref self.f.setControl(self.b, c);
            ref self.f.addEdge(self.b, then);
            ref self.f.addEdge(self.b, els);
            self.ifDepth += 1;
            self.b = then;
            var n = ref self.intn(3) + 1;
            while n > 0 && self.budget > 0 {
                ref self.stmt();
                n -= 1;
            }
            ref self.jump(merge);
            self.b = els;
            if ref self.intn(3) > 0 {
                var n2 = ref self.intn(3);
                while n2 > 0 && self.budget > 0 {
                    ref self.stmt();
                    n2 -= 1;
                }
            }
            ref self.jump(merge);
            self.ifDepth -= 1;
        } else if k < 17 && self.loopDepth < 2 {
            ref self.loopStmt();
        } else if k < 19 && self.callees.len() > 0 {
            let ci = self.callees[ref self.intn(self.callees.len())];
            let ps = self.m.funcs[ci].params;
            let ret = self.m.funcs[ci].ret;
            let name = self.m.funcs[ci].name;
            var args = List<int>();
            for pt in ps { ref args.push(ref self.expr(pt, 2)); }
            var cv = 0;
            if ref self.intn(4) == 0 {
                let fa = ref self.v0(ir.OP_FUNCADDR, ir.PTR);
                self.f.vSym[fa] = name;
                var all = List<int>();
                ref all.push(fa);
                for a in args { ref all.push(a); }
                cv = ref self.f.append(self.b, ir.OP_CALLIND, ret, all);
                self.f.vSig[cv] = ref self.f.addSig(sig(ps, ret));
            } else {
                cv = ref self.call(ret, name, args, sig(ps, ret));
            }
            let vr = ref self.randVar();
            let x = ref self.conv(cv, vr.t);
            ref self.store(vr.p, x);
        } else if k < 20 && self.mutators.len() > 0 && self.structs.len() > 0 {
            let s = self.struct16();
            if s >= 0 {
                let mu = self.mutators[ref self.intn(self.mutators.len())];
                let name = self.m.funcs[mu].name;
                ref self.call(ir.VOID, name, [self.structs[s].p], sig([ir.PTR], ir.VOID));
            }
        } else if k < 21 && self.accessor >= 0 {
            // list-like access through the bounds-checked accessor
            let lp = self.lst;
            var mask = 7;
            if ref self.intn(8) == 0 {
                mask = 15; // may fail the bounds check: both versions must panic
            }
            let e = ref self.expr(ir.I64, 2);
            let mc = ref self.cint(ir.I64, mask);
            let idx = ref self.v2(ir.OP_AND, ir.I64, e, mc);
            let name = self.m.funcs[self.accessor].name;
            let cv = ref self.call(ir.PTR, name, [lp, idx], sig([ir.PTR, ir.I64], ir.PTR));
            let vr = ref self.randVar();
            let ld = ref self.v1(ir.OP_LOAD, ir.I64, cv);
            let x = ref self.conv(ld, vr.t);
            ref self.store(vr.p, x);
        } else {
            // print a variable
            let vr = ref self.randVar();
            let fmtp = ref self.globalAddr("fmt");
            let ld = ref self.v1(ir.OP_LOAD, vr.t, vr.p);
            let x = ref self.conv(ld, ir.I64);
            ref self.call(ir.I32, "printf", [fmtp, x], printfSig());
        }
    }

    // arrayAccess stores an expression at p or loads p into a variable.
    fn arrayAccess(ref self, int p) {
        if ref self.intn(2) == 0 {
            let x = ref self.expr(ir.I64, 2);
            ref self.store(p, x);
        } else {
            let vr = ref self.randVar();
            let ld = ref self.v1(ir.OP_LOAD, ir.I64, p);
            let x = ref self.conv(ld, vr.t);
            ref self.store(vr.p, x);
        }
    }

    fn globalAddr(ref self, view str name) : int {
        let ga = ref self.v0(ir.OP_GLOBALADDR, ir.PTR);
        self.f.vSym[ga] = name;
        ga
    }

    fn loopStmt(ref self) {
        self.loopDepth += 1;
        // counter
        let ctr = ref self.entryAlloca(8, 8);
        let z = ref self.cint(ir.I64, 0);
        ref self.store(ctr, z);
        var bound = 0;
        if ref self.intn(2) == 0 {
            bound = ref self.cint(ir.I64, ref self.intn(6));
        } else {
            let e = ref self.expr(ir.I64, 2);
            let m7 = ref self.cint(ir.I64, 7);
            bound = ref self.v2(ir.OP_AND, ir.I64, e, m7);
        }
        // keep the bound in a variable so it is loop invariant
        let bv = ref self.entryAlloca(8, 8);
        ref self.store(bv, bound);
        let hdr = ref self.newBlock();
        let body = ref self.newBlock();
        let exit = ref self.newBlock();
        ref self.jump(hdr);
        let i = ref self.v1(ir.OP_LOAD, ir.I64, ctr);
        let n = ref self.v1(ir.OP_LOAD, ir.I64, bv);
        let c = ref self.v2(ir.OP_ICMP, ir.I1, i, n);
        self.f.vAuxInt[c] = ir.PRED_SLT;
        self.f.bKind[hdr] = ir.BLOCK_IF;
        ref self.f.setControl(hdr, c);
        ref self.f.addEdge(hdr, body);
        ref self.f.addEdge(hdr, exit);
        self.b = body;
        // expose the counter as a variable sometimes
        ref self.vars.push(GVar { p: ctr, t: ir.I64 });
        var k = ref self.intn(3) + 1;
        while k > 0 && self.budget > 0 {
            ref self.stmt();
            k -= 1;
        }
        ref self.vars.pop();
        // i++ (reload: the body may have written the counter variable; clamp so
        // the loop still terminates)
        let i2 = ref self.v1(ir.OP_LOAD, ir.I64, ctr);
        let m7 = ref self.cint(ir.I64, 7);
        let i3 = ref self.v2(ir.OP_AND, ir.I64, i2, m7);
        let gt = ref self.v2(ir.OP_ICMP, ir.I1, i3, i);
        self.f.vAuxInt[gt] = ir.PRED_SGT;
        let sel = ref self.v3(ir.OP_SELECT, ir.I64, gt, i3, i);
        let one = ref self.cint(ir.I64, 1);
        let i4 = ref self.v2(ir.OP_ADD, ir.I64, sel, one);
        ref self.store(ctr, i4);
        ref self.jump(hdr);
        self.b = exit;
        self.loopDepth -= 1;
    }

    // function generates a function (Go's gen.function) and returns its
    // index.
    fn function(ref self, str name, view List<int> params, int ret, int nstmts) : int {
        let fi = ref self.m.newFunc(name, params, ret);
        ref self.begin(fi);
        self.vars = List<GVar>();
        self.structs = List<GStruct>();
        self.budget = nstmts;
        self.loopDepth = 0;
        self.ifDepth = 0;
        let nv = ref self.intn(4) + 2;
        var i = 0;
        while i < nv {
            let t = ref self.intType();
            let a = ref self.alloca(ir.size(t), ir.size(t));
            ref self.vars.push(GVar { p: a, t: t });
            i += 1;
        }
        // structs {i64 @0, i32 @8, i8 @12} (16 bytes) and {f64 @0, i16 @8, i64 @16} (24)
        var ns = ref self.intn(3);
        while ns > 0 {
            let a = ref self.alloca(0, 8);
            var s = GStruct { p: a, foff: List<int>(), ft: List<int>(), size: 16 };
            if ref self.intn(2) == 0 {
                for x in [0, 8, 12] { ref s.foff.push(x); }
                for x in [ir.I64, ir.I32, ir.I8] { ref s.ft.push(x); }
            } else {
                for x in [0, 8, 16] { ref s.foff.push(x); }
                for x in [ir.F64, ir.I16, ir.I64] { ref s.ft.push(x); }
                s.size = 24;
            }
            self.f.vAuxInt[a] = s.size;
            ref self.structs.push(s);
            ns -= 1;
        }
        self.arr = ref self.alloca(64, 8);
        // list header {data ptr -> arr, len 8}
        self.lst = ref self.alloca(16, 8);
        if self.typeSafe {
            self.farr = ref self.alloca(64, 8);
            self.fhdr = ref self.alloca(16, 8);
            let z = ref self.cint(ir.I8, 0);
            let n64 = ref self.cint(ir.I64, 64);
            ref self.v3(ir.OP_MEMSET, ir.VOID, self.farr, z, n64);
            ref self.store(self.fhdr, self.farr);
            let p8 = ref self.ptrAdd(self.fhdr, 8);
            let len = ref self.cint(ir.I64, ref self.intn(9));
            ref self.store(p8, len);
        }
        // initialisation
        let all = self.vars;
        i = 0;
        while i < all.len() {
            self.vars = List<GVar>();
            var j = 0;
            while j < i {
                ref self.vars.push(all[j]);
                j += 1;
            }
            let x = ref self.expr(all[i].t, 2);
            ref self.store(all[i].p, x);
            i += 1;
        }
        self.vars = all;
        let structs = self.structs;
        for s in structs {
            let z = ref self.cint(ir.I8, 0);
            let n = ref self.cint(ir.I64, s.size);
            ref self.v3(ir.OP_MEMSET, ir.VOID, s.p, z, n);
        }
        let fill = ref self.cint(ir.I8, ref self.intn(3));
        let n64 = ref self.cint(ir.I64, 64);
        ref self.v3(ir.OP_MEMSET, ir.VOID, self.arr, fill, n64);
        ref self.store(self.lst, self.arr);
        let lp8 = ref self.ptrAdd(self.lst, 8);
        let c8 = ref self.cint(ir.I64, 8);
        ref self.store(lp8, c8);
        while self.budget > 0 { ref self.stmt(); }
        // result: combine variables and struct fields
        var acc = ref self.cint(ret, 0);
        let vars = self.vars;
        for vr in vars {
            let ld = ref self.v1(ir.OP_LOAD, vr.t, vr.p);
            let x = ref self.conv(ld, ret);
            let c31 = ref self.cint(ret, 31);
            let mu = ref self.v2(ir.OP_MUL, ret, acc, c31);
            acc = ref self.v2(ir.OP_XOR, ret, mu, x);
        }
        for s in structs {
            var k = 0;
            while k < s.foff.len() {
                if !ir.isFloat(s.ft[k]) {
                    let p = ref self.ptrAdd(s.p, s.foff[k]);
                    let ld = ref self.v1(ir.OP_LOAD, s.ft[k], p);
                    let x = ref self.conv(ld, ret);
                    acc = ref self.v2(ir.OP_ADD, ret, acc, x);
                }
                k += 1;
            }
        }
        if self.typeSafe {
            var off = 0;
            while off < 64 {
                let p = ref self.ptrAdd(self.farr, off);
                let ld = ref self.v1(ir.OP_LOAD, ir.F64, p);
                let x = ref self.clampToInt(ld);
                let c3 = ref self.cint(ret, 3);
                let mu = ref self.v2(ir.OP_MUL, ret, acc, c3);
                let cx = ref self.conv(x, ret);
                acc = ref self.v2(ir.OP_XOR, ret, mu, cx);
                off += 8;
            }
        }
        let idx = ref self.cint(ir.I64, (ref self.intn(8)) * 8);
        let p = ref self.v2(ir.OP_PTRADD, ir.PTR, self.arr, idx);
        let ld = ref self.v1(ir.OP_LOAD, ir.I64, p);
        let cx = ref self.conv(ld, ret);
        acc = ref self.v2(ir.OP_ADD, ret, acc, cx);
        self.f.bKind[self.b] = ir.BLOCK_RET;
        ref self.f.setControl(self.b, acc);
        ref self.end();
        fi
    }

    // clampToInt converts an f64 to i32 without undefined behaviour.
    fn clampToInt(ref self, int x) : int {
        let lo = ref self.fconst(ir.F64, -1000000.0);
        let hi = ref self.fconst(ir.F64, 1000000.0);
        let mx = ref self.v2(ir.OP_FMAX, ir.F64, x, lo);
        let cl = ref self.v2(ir.OP_FMIN, ir.F64, mx, hi);
        ref self.v1(ir.OP_FPTOSI, ir.I32, cl)
    }

    // stmt2 generates the rarer statement kinds.
    fn stmt2(ref self) {
        let k = ref self.intn(6);
        if k == 0 {
            // switch on a small value
            let e = ref self.expr(ir.I32, 2);
            let m7 = ref self.cint(ir.I32, 7);
            let x = ref self.v2(ir.OP_AND, ir.I32, e, m7);
            let n = ref self.intn(3) + 1;
            let merge = ref self.newBlock();
            let sw = self.b;
            self.f.bKind[sw] = ir.BLOCK_SWITCH;
            ref self.f.setControl(sw, x);
            var used = [false, false, false, false, false, false, false, false];
            var targets = List<int>();
            var i = 0;
            while i < n {
                let v = ref self.intn(8);
                if !used[v] {
                    used[v] = true;
                    ref self.f.bSwitchVals[sw].push(v);
                    ref targets.push(ref self.newBlock());
                }
                i += 1;
            }
            let def = ref self.newBlock();
            for tb in targets { ref self.f.addEdge(sw, tb); }
            ref self.f.addEdge(sw, def);
            ref targets.push(def);
            for tb in targets {
                self.b = tb;
                if self.budget > 0 && ref self.intn(3) > 0 { ref self.stmt(); }
                ref self.jump(merge);
            }
        } else if k == 1 {
            if self.loopDepth >= 2 { return; }
            // loop with an early exit: for i < n { if c break; ... }
            self.loopDepth += 1;
            let ctr = ref self.entryAlloca(8, 8);
            let z = ref self.cint(ir.I64, 0);
            ref self.store(ctr, z);
            let hdr = ref self.newBlock();
            let body = ref self.newBlock();
            let cont = ref self.newBlock();
            let exit = ref self.newBlock();
            ref self.jump(hdr);
            let i = ref self.v1(ir.OP_LOAD, ir.I64, ctr);
            let lim = ref self.f.constIntValue(ir.I64, ref self.intn(9));
            let c = ref self.v2(ir.OP_ICMP, ir.I1, i, lim);
            self.f.vAuxInt[c] = ir.PRED_SLT;
            self.f.bKind[hdr] = ir.BLOCK_IF;
            ref self.f.setControl(hdr, c);
            ref self.f.addEdge(hdr, body);
            ref self.f.addEdge(hdr, exit);
            self.b = body;
            let bc = ref self.cond(2);
            self.f.bKind[body] = ir.BLOCK_IF;
            ref self.f.setControl(body, bc);
            ref self.f.addEdge(body, exit);
            ref self.f.addEdge(body, cont);
            self.b = cont;
            if self.budget > 0 { ref self.stmt(); }
            let one = ref self.cint(ir.I64, 1);
            let i2 = ref self.v2(ir.OP_ADD, ir.I64, i, one);
            ref self.store(ctr, i2);
            ref self.jump(hdr);
            self.b = exit;
            self.loopDepth -= 1;
        } else if k == 2 {
            if self.loopDepth > 0 && ref self.intn(2) == 0 {
                // global += expr inside a loop (scalar promotion candidate;
                // garr also has masked-index accesses that may alias it)
                let ga = ref self.globalAddr("garr");
                let p = ref self.ptrAdd(ga, 48);
                let x = ref self.v1(ir.OP_LOAD, ir.I64, p);
                let e = ref self.expr(ir.I64, 2);
                let s = ref self.v2(ir.OP_ADD, ir.I64, x, e);
                ref self.store(p, s);
                return;
            }
            // atomics on a variable-sized global slot
            let ga = ref self.globalAddr("garr");
            let p = ref self.ptrAdd(ga, 56);
            let vr = ref self.randVar();
            var r = 0;
            let w = ref self.intn(3);
            if w == 0 {
                let e = ref self.expr(ir.I64, 1);
                r = ref self.v2(ir.OP_ATOMICADD, ir.I64, p, e);
            } else if w == 1 {
                let e = ref self.expr(ir.I64, 1);
                r = ref self.v2(ir.OP_ATOMICXCHG, ir.I64, p, e);
            } else {
                let old = ref self.v1(ir.OP_ATOMICLOAD, ir.I64, p);
                let e = ref self.expr(ir.I64, 1);
                let ok = ref self.v3(ir.OP_ATOMICCAS, ir.I1, p, old, e);
                r = ref self.v1(ir.OP_ZEXT, ir.I64, ok);
            }
            let x = ref self.conv(r, vr.t);
            ref self.store(vr.p, x);
        } else if k == 3 {
            if self.loopDepth >= 2 { return; }
            // canonical bounds-checked loop: for i in 0..len { acc += list.slot(i) }
            self.loopDepth += 1;
            let lp = self.lst;
            let lenp = ref self.ptrAdd(lp, 8);
            let n = ref self.v1(ir.OP_LOAD, ir.I64, lenp);
            let ctr = ref self.entryAlloca(8, 8);
            let z = ref self.cint(ir.I64, 0);
            ref self.store(ctr, z);
            let hdr = ref self.newBlock();
            let body = ref self.newBlock();
            let exit = ref self.newBlock();
            ref self.jump(hdr);
            let i = ref self.v1(ir.OP_LOAD, ir.I64, ctr);
            let c = ref self.v2(ir.OP_ICMP, ir.I1, i, n);
            self.f.vAuxInt[c] = ir.PRED_SLT;
            self.f.bKind[hdr] = ir.BLOCK_IF;
            ref self.f.setControl(hdr, c);
            ref self.f.addEdge(hdr, body);
            ref self.f.addEdge(hdr, exit);
            self.b = body;
            let aname = self.m.funcs[self.accessor].name;
            let cv = ref self.call(ir.PTR, aname, [lp, i], sig([ir.PTR, ir.I64], ir.PTR));
            let x = ref self.v1(ir.OP_LOAD, ir.I64, cv);
            let vr = ref self.randVar();
            let ld = ref self.v1(ir.OP_LOAD, vr.t, vr.p);
            let old = ref self.conv(ld, ir.I64);
            let sum = ref self.v2(ir.OP_ADD, ir.I64, old, x);
            let cs = ref self.conv(sum, vr.t);
            ref self.store(vr.p, cs);
            if ref self.intn(2) == 0 {
                // write back through the slot too
                let cv2 = ref self.call(ir.PTR, aname, [lp, i], sig([ir.PTR, ir.I64], ir.PTR));
                let s2 = ref self.v2(ir.OP_ADD, ir.I64, x, i);
                ref self.store(cv2, s2);
            }
            let one = ref self.cint(ir.I64, 1);
            let i2 = ref self.v2(ir.OP_ADD, ir.I64, i, one);
            ref self.store(ctr, i2);
            ref self.jump(hdr);
            self.b = exit;
            self.loopDepth -= 1;
        } else if k == 4 {
            if self.mk >= 0 && ref self.intn(2) == 0 {
                // s = mk16(x) through a temporary (frontend sret shape)
                let s = self.struct16();
                if s < 0 { return; }
                let tmp = ref self.entryAlloca(16, 8);
                let e = ref self.expr(ir.I64, 2);
                let name = self.m.funcs[self.mk].name;
                ref self.call(ir.VOID, name, [tmp, e], sig([ir.PTR, ir.I64], ir.VOID));
                let n16 = ref self.cint(ir.I64, 16);
                ref self.v3(ir.OP_MEMCPY, ir.VOID, self.structs[s].p, tmp, n16);
                return;
            }
            // change the list length (0..8): later loops see a runtime bound
            let lp = self.lst;
            let lenp = ref self.ptrAdd(lp, 8);
            let e = ref self.expr(ir.I64, 2);
            let c9 = ref self.cint(ir.I64, 9);
            let x = ref self.v2(ir.OP_UREM, ir.I64, e, c9);
            ref self.store(lenp, x);
        } else {
            if self.typeSafe {
                // f64 list kernel through the header pointer, or a typed read
                if ref self.intn(2) == 0 {
                    let w = ref self.intn(4);
                    var f64 kv = 0.5;
                    if w == 1 { kv = -1.0; }
                    if w == 2 { kv = 2.0; }
                    if w == 3 { kv = 1.25; }
                    let kc = ref self.fconst(ir.F64, kv);
                    let name = self.m.funcs[self.fscale].name;
                    ref self.call(ir.VOID, name, [self.fhdr, kc], sig([ir.PTR, ir.F64], ir.VOID));
                } else {
                    let e = ref self.expr(ir.I64, 2);
                    let m7 = ref self.cint(ir.I64, 7);
                    let idx = ref self.v2(ir.OP_AND, ir.I64, e, m7);
                    let c3 = ref self.cint(ir.I64, 3);
                    let sh = ref self.v2(ir.OP_SHL, ir.I64, idx, c3);
                    let p = ref self.v2(ir.OP_PTRADD, ir.PTR, self.farr, sh);
                    let ld = ref self.v1(ir.OP_LOAD, ir.F64, p);
                    let x = ref self.clampToInt(ld);
                    let vr = ref self.randVar();
                    let cx = ref self.conv(x, vr.t);
                    ref self.store(vr.p, cx);
                }
                return;
            }
            // struct copy to/from the global array (memory that may alias)
            if self.structs.len() == 0 { return; }
            let s = self.structs[ref self.intn(self.structs.len())];
            let ga = ref self.globalAddr("garr");
            if ref self.intn(2) == 0 {
                let n = ref self.cint(ir.I64, s.size);
                ref self.v3(ir.OP_MEMCPY, ir.VOID, ga, s.p, n);
            } else {
                let n = ref self.cint(ir.I64, s.size);
                ref self.v3(ir.OP_MEMCPY, ir.VOID, s.p, ga, n);
            }
        }
    }
}

// randomBytes fills n bytes from the generator (Go's r.Read).
fn randomBytes(ref rng.Rand r, int n) : List<u8> {
    var out = List<u8>();
    var i = 0;
    while i < n {
        ref out.push(u8(ref r.next() & 255));
        i += 1;
    }
    out
}

fn dataGlobal(str name, int size, view List<u8> data, bool ro) : ir.Global {
    var g = ir.newGlobal(name, size, 8);
    for x in data { ref g.data.push(x); }
    g.hasData = true;
    g.readOnly = ro;
    g
}

// addRuntime adds the globals and imports every generated program uses.
fn addRuntime(ref Gen g) {
    let data = randomBytes(ref g.r, 64);
    ref g.m.addGlobal(dataGlobal("garr", 64, data, false));
    let ro = randomBytes(ref g.r, 32);
    ref g.m.addGlobal(dataGlobal("gro", 32, ro, true));
    var fmtData = List<u8>();
    for c in [37, 108, 108, 100, 10, 0] { ref fmtData.push(u8(c)); }
    var fg = dataGlobal("fmt", 6, fmtData, true);
    fg.align = 1;
    ref g.m.addGlobal(fg);
    ref g.m.importFunc("printf", printfSig(), "");
    let pan = ref g.m.importFunc("bi_panic_index", sig([ir.I64, ir.I64], ir.VOID), "");
    g.m.funcs[pan].noReturn = true;
}

// addAccessor adds slot(ptr list, i64 i) ptr, bounds checked.
fn addAccessor(ref Gen g) {
    let fi = ref g.m.newFunc("List_i64__slot", [ir.PTR, ir.I64], ir.PTR);
    ref g.begin(fi);
    g.f.inlineHint = true;
    let e = g.f.entry();
    let self0 = g.f.paramValues[0];
    let i = g.f.paramValues[1];
    let c8 = ref g.f.constIntValue(ir.I64, 8);
    let lenp = ref g.f.append2(e, ir.OP_PTRADD, ir.PTR, self0, c8);
    let n = ref g.f.append1(e, ir.OP_LOAD, ir.I64, lenp);
    let c = ref g.f.append2(e, ir.OP_ICMP, ir.I1, i, n);
    g.f.vAuxInt[c] = ir.PRED_UGE;
    let bad = ref g.f.newBlock(ir.BLOCK_UNREACHABLE);
    let ok = ref g.f.newBlock(ir.BLOCK_RET);
    g.f.bKind[e] = ir.BLOCK_IF;
    ref g.f.setControl(e, c);
    ref g.f.addEdge(e, bad);
    ref g.f.addEdge(e, ok);
    g.b = bad;
    ref g.call(ir.VOID, "bi_panic_index", [i, n], sig([ir.I64, ir.I64], ir.VOID));
    let data = ref g.f.append1(ok, ir.OP_LOAD, ir.PTR, self0);
    let c8b = ref g.f.constIntValue(ir.I64, 8);
    let off = ref g.f.append2(ok, ir.OP_MUL, ir.I64, i, c8b);
    let p = ref g.f.append2(ok, ir.OP_PTRADD, ir.PTR, data, off);
    ref g.f.setControl(ok, p);
    ref g.end();
    g.accessor = fi;
}

// genModule builds a random module whose entry point is @main(i64, i32) i64.
fn genModule(int seed) : ir.Module { genModuleOpts(seed, false) }

// genModuleOpts optionally generates type-safe programs (see Gen.typeSafe).
fn genModuleOpts(int seed, bool typeSafe) : ir.Module {
    var g = newGen(seed, typeSafe);
    g.m.entry = "main";
    if typeSafe {
        // fscale(hdr, k): for i < hdr.len { hdr.data[i] = hdr.data[i]*k + i }
        let fi = ref g.m.newFunc("fscale", [ir.PTR, ir.F64], ir.VOID);
        ref g.begin(fi);
        let e = g.f.entry();
        let hdr = g.f.paramValues[0];
        let k = g.f.paramValues[1];
        let h = ref g.f.newBlock(ir.BLOCK_IF);
        let body = ref g.f.newBlock(ir.BLOCK_PLAIN);
        let exit = ref g.f.newBlock(ir.BLOCK_RET);
        ref g.f.addEdge(e, h);
        let i = ref g.f.append0(h, ir.OP_PHI, ir.I64);
        let c8 = ref g.f.constIntValue(ir.I64, 8);
        let lp = ref g.f.append2(h, ir.OP_PTRADD, ir.PTR, hdr, c8);
        let n = ref g.f.append1(h, ir.OP_LOAD, ir.I64, lp);
        let c = ref g.f.append2(h, ir.OP_ICMP, ir.I1, i, n);
        g.f.vAuxInt[c] = ir.PRED_SLT;
        ref g.f.setControl(h, c);
        ref g.f.addEdge(h, body);
        ref g.f.addEdge(h, exit);
        let data = ref g.f.append1(body, ir.OP_LOAD, ir.PTR, hdr);
        let c3 = ref g.f.constIntValue(ir.I64, 3);
        let sh = ref g.f.append2(body, ir.OP_SHL, ir.I64, i, c3);
        let p = ref g.f.append2(body, ir.OP_PTRADD, ir.PTR, data, sh);
        let x = ref g.f.append1(body, ir.OP_LOAD, ir.F64, p);
        let mu = ref g.f.append2(body, ir.OP_FMUL, ir.F64, x, k);
        let fi2 = ref g.f.append1(body, ir.OP_SITOFP, ir.F64, i);
        let y = ref g.f.append2(body, ir.OP_FADD, ir.F64, mu, fi2);
        ref g.f.append2(body, ir.OP_STORE, ir.VOID, p, y);
        let c1 = ref g.f.constIntValue(ir.I64, 1);
        let i2 = ref g.f.append2(body, ir.OP_ADD, ir.I64, i, c1);
        ref g.f.addEdge(body, h);
        let c0 = ref g.f.constIntValue(ir.I64, 0);
        ref g.f.addArg(i, c0);
        ref g.f.addArg(i, i2);
        ref g.end();
        g.fscale = fi;
    }
    addRuntime(ref g);
    addAccessor(ref g);
    // sret constructor of the 16-byte struct {i64 @0, i32 @8, i8 @12}
    {
        let fi = ref g.m.newFunc("mk16", [ir.PTR, ir.I64], ir.VOID);
        ref g.begin(fi);
        let e = g.f.entry();
        let out = g.f.paramValues[0];
        let x = g.f.paramValues[1];
        let c3 = ref g.f.constIntValue(ir.I64, 3);
        let mu = ref g.f.append2(e, ir.OP_MUL, ir.I64, x, c3);
        ref g.f.append2(e, ir.OP_STORE, ir.VOID, out, mu);
        let c8 = ref g.f.constIntValue(ir.I64, 8);
        let p8 = ref g.f.append2(e, ir.OP_PTRADD, ir.PTR, out, c8);
        let tr = ref g.f.append1(e, ir.OP_TRUNC, ir.I32, x);
        ref g.f.append2(e, ir.OP_STORE, ir.VOID, p8, tr);
        let c12 = ref g.f.constIntValue(ir.I64, 12);
        let p12 = ref g.f.append2(e, ir.OP_PTRADD, ir.PTR, out, c12);
        let c5 = ref g.f.constIntValue(ir.I8, 5);
        ref g.f.append2(e, ir.OP_STORE, ir.VOID, p12, c5);
        g.f.bKind[e] = ir.BLOCK_RET;
        g.f.noInline = true; // keep the call so the sret copy pattern survives
        ref g.end();
        g.mk = fi;
    }
    // doubly recursive: fibr(n) = n < 2 ? n : fibr(n-1) + fibr(n-2), n <= 7
    {
        let fi = ref g.m.newFunc("fibr", [ir.I64], ir.I64);
        ref g.begin(fi);
        let e = g.f.entry();
        let n = g.f.paramValues[0];
        let c2 = ref g.f.constIntValue(ir.I64, 2);
        let c = ref g.f.append2(e, ir.OP_ICMP, ir.I1, n, c2);
        g.f.vAuxInt[c] = ir.PRED_SLT;
        let base = ref g.f.newBlock(ir.BLOCK_RET);
        let rec = ref g.f.newBlock(ir.BLOCK_RET);
        g.f.bKind[e] = ir.BLOCK_IF;
        ref g.f.setControl(e, c);
        ref g.f.addEdge(e, base);
        ref g.f.addEdge(e, rec);
        ref g.f.setControl(base, n);
        g.b = rec;
        let m1 = ref g.f.constIntValue(ir.I64, -1);
        let a1 = ref g.f.append2(rec, ir.OP_ADD, ir.I64, n, m1);
        let r1 = ref g.call(ir.I64, "fibr", [a1], sig([ir.I64], ir.I64));
        let m2 = ref g.f.constIntValue(ir.I64, -2);
        let a2 = ref g.f.append2(rec, ir.OP_ADD, ir.I64, n, m2);
        let r2 = ref g.call(ir.I64, "fibr", [a2], sig([ir.I64], ir.I64));
        let s = ref g.f.append2(rec, ir.OP_ADD, ir.I64, r1, r2);
        ref g.f.setControl(rec, s);
        ref g.end();
        let wi = ref g.m.newFunc("fibw", [ir.I64], ir.I64);
        ref g.begin(wi);
        let we = g.f.entry();
        let c7 = ref g.f.constIntValue(ir.I64, 7);
        let an = ref g.f.append2(we, ir.OP_AND, ir.I64, g.f.paramValues[0], c7);
        let wc = ref g.call(ir.I64, "fibr", [an], sig([ir.I64], ir.I64));
        g.f.bKind[we] = ir.BLOCK_RET;
        ref g.f.setControl(we, wc);
        ref g.end();
        ref g.callees.push(wi);
    }
    // mutators on the 16-byte struct
    var mi = 0;
    while mi < 2 {
        let fi = ref g.m.newFunc("mut{mi}", [ir.PTR], ir.VOID);
        ref g.begin(fi);
        let e = g.f.entry();
        let self0 = g.f.paramValues[0];
        let c8 = ref g.f.constIntValue(ir.I64, 8);
        let p8 = ref g.f.append2(e, ir.OP_PTRADD, ir.PTR, self0, c8);
        let x = ref g.f.append1(e, ir.OP_LOAD, ir.I64, self0);
        let y = ref g.f.append1(e, ir.OP_LOAD, ir.I32, p8);
        let cy = ref g.conv(y, ir.I64);
        let x2 = ref g.f.append2(e, ir.OP_ADD, ir.I64, x, cy);
        ref g.f.append2(e, ir.OP_STORE, ir.VOID, self0, x2);
        let ci = ref g.f.constIntValue(ir.I32, mi + 1);
        let y2 = ref g.f.append2(e, ir.OP_ADD, ir.I32, y, ci);
        ref g.f.append2(e, ir.OP_STORE, ir.VOID, p8, y2);
        g.f.bKind[e] = ir.BLOCK_RET;
        ref g.end();
        ref g.mutators.push(fi);
        mi += 1;
    }
    // bounded recursion: rec(n, acc) = n <= 0 ? acc : rec(n-1, acc*3+n)
    {
        let fi = ref g.m.newFunc("rec", [ir.I64, ir.I64], ir.I64);
        ref g.begin(fi);
        let e = g.f.entry();
        let n = g.f.paramValues[0];
        let acc = g.f.paramValues[1];
        let c0 = ref g.f.constIntValue(ir.I64, 0);
        let c = ref g.f.append2(e, ir.OP_ICMP, ir.I1, n, c0);
        g.f.vAuxInt[c] = ir.PRED_SLE;
        let done = ref g.f.newBlock(ir.BLOCK_RET);
        let more = ref g.f.newBlock(ir.BLOCK_RET);
        g.f.bKind[e] = ir.BLOCK_IF;
        ref g.f.setControl(e, c);
        ref g.f.addEdge(e, done);
        ref g.f.addEdge(e, more);
        ref g.f.setControl(done, acc);
        g.b = more;
        let m1 = ref g.f.constIntValue(ir.I64, -1);
        let n1 = ref g.f.append2(more, ir.OP_ADD, ir.I64, n, m1);
        let c3 = ref g.f.constIntValue(ir.I64, 3);
        let mu = ref g.f.append2(more, ir.OP_MUL, ir.I64, acc, c3);
        let a1 = ref g.f.append2(more, ir.OP_ADD, ir.I64, mu, n);
        let cv = ref g.call(ir.I64, "rec", [n1, a1], sig([ir.I64, ir.I64], ir.I64));
        ref g.f.setControl(more, cv);
        ref g.end();
        g.recur = fi;
    }
    // accumulator recursion: racc(n, k) = n <= 0 ? k : (n ^ k) OP racc(n-1, k*3)
    {
        let op = [ir.OP_ADD, ir.OP_MUL, ir.OP_XOR, ir.OP_OR, ir.OP_AND][ref g.intn(5)];
        let fi = ref g.m.newFunc("racc", [ir.I64, ir.I64], ir.I64);
        ref g.begin(fi);
        let e = g.f.entry();
        let n = g.f.paramValues[0];
        let k = g.f.paramValues[1];
        let c0 = ref g.f.constIntValue(ir.I64, 0);
        let c = ref g.f.append2(e, ir.OP_ICMP, ir.I1, n, c0);
        g.f.vAuxInt[c] = ir.PRED_SLE;
        let done = ref g.f.newBlock(ir.BLOCK_RET);
        let more = ref g.f.newBlock(ir.BLOCK_PLAIN);
        let join = ref g.f.newBlock(ir.BLOCK_RET);
        g.f.bKind[e] = ir.BLOCK_IF;
        ref g.f.setControl(e, c);
        ref g.f.addEdge(e, done);
        ref g.f.addEdge(e, more);
        ref g.f.setControl(done, k);
        g.b = more;
        let x = ref g.f.append2(more, ir.OP_XOR, ir.I64, n, k);
        let m1 = ref g.f.constIntValue(ir.I64, -1);
        let n1 = ref g.f.append2(more, ir.OP_ADD, ir.I64, n, m1);
        let c3 = ref g.f.constIntValue(ir.I64, 3);
        let k1 = ref g.f.append2(more, ir.OP_MUL, ir.I64, k, c3);
        let cv = ref g.call(ir.I64, "racc", [n1, k1], sig([ir.I64, ir.I64], ir.I64));
        var res = 0;
        if ref g.intn(2) == 0 {
            res = ref g.f.append2(more, op, ir.I64, x, cv);
        } else {
            res = ref g.f.append2(more, op, ir.I64, cv, x);
        }
        ref g.f.addEdge(more, join);
        let ph = ref g.f.append1(join, ir.OP_PHI, ir.I64, res);
        ref g.f.setControl(join, ph);
        ref g.end();
        let wi = ref g.m.newFunc("raccw", [ir.I64], ir.I64);
        ref g.begin(wi);
        let we = g.f.entry();
        let c15 = ref g.f.constIntValue(ir.I64, 15);
        let wn = ref g.f.append2(we, ir.OP_AND, ir.I64, g.f.paramValues[0], c15);
        let wc = ref g.call(ir.I64, "racc", [wn, g.f.paramValues[0]], sig([ir.I64, ir.I64], ir.I64));
        g.f.bKind[we] = ir.BLOCK_RET;
        ref g.f.setControl(we, wc);
        ref g.end();
        ref g.callees.push(wi);
    }
    {
        let wi = ref g.m.newFunc("recw", [ir.I64], ir.I64);
        ref g.begin(wi);
        let e = g.f.entry();
        let c15 = ref g.f.constIntValue(ir.I64, 15);
        let n = ref g.f.append2(e, ir.OP_AND, ir.I64, g.f.paramValues[0], c15);
        let cv = ref g.call(ir.I64, "rec", [n, g.f.paramValues[0]], sig([ir.I64, ir.I64], ir.I64));
        g.f.bKind[e] = ir.BLOCK_RET;
        ref g.f.setControl(e, cv);
        ref g.end();
        ref g.callees.push(wi);
    }
    // a pure helper (removable, CSE-able, hoistable) and an I/O-only one
    {
        let fi = ref g.m.newFunc("pure_mix", [ir.I64, ir.I64], ir.I64);
        ref g.begin(fi);
        let e = g.f.entry();
        let a = g.f.paramValues[0];
        let b = g.f.paramValues[1];
        let ck = ref g.f.constIntValue(ir.I64, -7046029254386353131);
        let mu = ref g.f.append2(e, ir.OP_MUL, ir.I64, a, ck);
        let x = ref g.f.append2(e, ir.OP_XOR, ir.I64, mu, b);
        let ga = ref g.f.append0(e, ir.OP_GLOBALADDR, ir.PTR);
        g.f.vSym[ga] = "gro";
        let ro = ref g.f.append1(e, ir.OP_LOAD, ir.I64, ga);
        g.f.bKind[e] = ir.BLOCK_RET;
        let s = ref g.f.append2(e, ir.OP_ADD, ir.I64, x, ro);
        ref g.f.setControl(e, s);
        ref g.end();
        ref g.callees.push(fi);
        let hi = ref g.m.newFunc("say", [ir.I64], ir.I64);
        ref g.begin(hi);
        let he = g.f.entry();
        let fp = ref g.f.append0(he, ir.OP_GLOBALADDR, ir.PTR);
        g.f.vSym[fp] = "fmt";
        ref g.call(ir.I32, "printf", [fp, g.f.paramValues[0]], printfSig());
        g.f.bKind[he] = ir.BLOCK_RET;
        ref g.f.setControl(he, g.f.paramValues[0]);
        ref g.end();
        ref g.callees.push(hi);
    }
    let nf = ref g.intn(3) + 1;
    var i = 0;
    while i < nf {
        var params = List<int>();
        var k = ref g.intn(3);
        while k >= 0 {
            ref params.push(ref g.intType());
            k -= 1;
        }
        let ret = ref g.intType();
        let ns = ref g.intn(6) + 2;
        let fi = ref g.function("f{i}", params, ret, ns);
        if ref g.intn(3) == 0 { g.m.funcs[fi].inlineHint = true; }
        ref g.callees.push(fi);
        i += 1;
    }
    let ns = ref g.intn(10) + 4;
    ref g.function("main", [ir.I64, ir.I32], ir.I64, ns);
    mem.take(g.m)
}
