// specialize: closure specialization (a port of compiler/opt/specialize.go).
// A function that receives a closure (a pointer to its function address
// at offset 0 and environment at offset 8) and passes it on only to
// closure parameters is cloned for each lambda its callers pass, with the
// function address (and a constant environment) fixed, so the indirect
// calls in the clone become direct ones the inliner can inline.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;
import mopt.inline;

const SPEC_MAX_VALUES = 3000;
const SPEC_MAX_CLONES = 128;

struct CP {
    List<int> fnLoads;
    List<int> envLoads;
    List<int> fwdCall;
    List<int> fwdPos;
}

fn newCP() : CP { CP { fnLoads: List<int>(), envLoads: List<int>(), fwdCall: List<int>(), fwdPos: List<int>() } }

struct Sp {
    util.StrMap shapeIdx;       // function name -> index into shapes
    List<util.IntMap> shapes;   // param k -> index into cps
    List<CP> cps;
    util.StrMap busy;
    util.StrMap clones;         // key -> function name index into cloneNames
    List<str> cloneNames;
    int n;
}

fn specializeClosures(ref opt.Ctx c) : bool {
    ref c.refresh();
    var sp = Sp {
        shapeIdx: util.StrMap.new(), shapes: List<util.IntMap>(), cps: List<CP>(), busy: util.StrMap.new(),
        clones: util.StrMap.new(), cloneNames: List<str>(), n: 0,
    };
    var changed = false;
    let nf = c.m.funcs.len();
    var gi = 0;
    while gi < nf {
        if !opt.defined(c.m.funcs[gi]) {
            gi += 1;
            continue;
        }
        var haveU = false;
        var u = analysis.UseInfo { vStart: List<int>(), vList: List<int>(), cStart: List<int>(), cList: List<int>() };
        let bs = c.m.funcs[gi].blocks;
        for b in bs {
            let vs = c.m.funcs[gi].bValues[b];
            for v in vs {
                if c.m.funcs[gi].vOp[v] != ir.OP_CALL { continue; }
                var k = 0;
                while k < c.m.funcs[gi].vArgs[v].len() {
                    let ci = c.funcIdx(c.m.funcs[gi].vSym[v]);
                    if ci < 0 || !opt.defined(c.m.funcs[ci]) || ci == gi || c.m.funcs[ci].noInline { break; }
                    let a = c.m.funcs[gi].vArgs[v][k];
                    if c.m.funcs[gi].vType[a] != ir.PTR || shape(c, ref sp, ci, k) < 0 {
                        k += 1;
                        continue;
                    }
                    if !haveU {
                        u = analysis.users(c.m.funcs[gi]);
                        haveU = true;
                    }
                    var env = 0;
                    var hasEnv = false;
                    let sym = contents(c, ref sp, gi, a, u, ref env, ref hasEnv);
                    if sym == "" {
                        k += 1;
                        continue;
                    }
                    let cl = clone(ref c, ref sp, ci, k, sym, env, hasEnv);
                    if cl != "" {
                        c.m.funcs[gi].vSym[v] = cl;
                        changed = true;
                    }
                    k += 1;
                }
            }
        }
        gi += 1;
    }
    if changed { ref c.refresh(); }
    changed
}

fn numValues(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks { n += f.bValues[b].len(); }
    n
}

// shape returns the index of parameter k of function fi as a closure
// parameter, or -1.
fn shape(view opt.Ctx c, ref Sp sp, int fi, int k) : int {
    let name = c.m.funcs[fi].name;
    var si = sp.shapeIdx.get(name);
    if si < 0 {
        if sp.busy.get(name) > 0 { return -1; }
        ref sp.busy.put(name, 1);
        var s = util.IntMap.new();
        if opt.defined(c.m.funcs[fi]) && numValues(c.m.funcs[fi]) <= SPEC_MAX_VALUES {
            let u = analysis.users(c.m.funcs[fi]);
            var i = 0;
            while i < c.m.funcs[fi].paramValues.len() {
                let p = c.m.funcs[fi].paramValues[i];
                if p >= 0 && c.m.funcs[fi].vType[p] == ir.PTR {
                    var cp = newCP();
                    if closureShape(c, ref sp, fi, name, i, p, u, ref cp) {
                        ref s.put(i, sp.cps.len());
                        ref sp.cps.push(mem.take(cp));
                    }
                }
                i += 1;
            }
        }
        ref sp.busy.put(name, 0);
        si = sp.shapes.len();
        ref sp.shapes.push(mem.take(s));
        ref sp.shapeIdx.put(name, si);
    }
    sp.shapes[si].get(k)
}

// passOn records the positions call w passes arg at, if all of them are
// closure parameters.
fn passOn(view opt.Ctx c, ref Sp sp, int fi, view str selfName, int k, int w, int arg, ref CP cp) : bool {
    if c.m.funcs[fi].vOp[w] != ir.OP_CALL { return false; }
    let wsym = c.m.funcs[fi].vSym[w];
    let g = c.funcIdx(wsym);
    if g < 0 || !opt.defined(c.m.funcs[g]) || c.m.funcs[g].noInline { return false; }
    var j = 0;
    while j < c.m.funcs[fi].vArgs[w].len() {
        if c.m.funcs[fi].vArgs[w][j] == arg {
            if wsym == selfName {
                if j != k { return false; }
            } else if shape(c, ref sp, g, j) < 0 {
                return false;
            }
            ref cp.fwdCall.push(w);
            ref cp.fwdPos.push(j);
        }
        j += 1;
    }
    true
}

// closureShape reports whether parameter k (value p) of function fi is
// only read as a closure and passed on to closure parameters.
fn closureShape(view opt.Ctx c, ref Sp sp, int fi, view str selfName, int k, int p, view analysis.UseInfo u, ref CP cp) : bool {
    if !shapeWalk(c, ref sp, fi, selfName, k, u, ref cp, p, 0) { return false; }
    cp.fnLoads.len() + cp.fwdCall.len() > 0
}

fn shapeWalk(view opt.Ctx c, ref Sp sp, int fi, view str selfName, int k, view analysis.UseInfo u, ref CP cp, int q, int off) : bool {
    if u.controlCount(q) > 0 { return false; }
    for w in u.valueUsers(q) {
        if c.m.funcs[fi].vBlock[w] < 0 { continue; }
        let op = c.m.funcs[fi].vOp[w];
        if op == ir.OP_PTRADD {
            let a1 = c.m.funcs[fi].vArgs[w][1];
            if c.m.funcs[fi].vArgs[w][0] != q || c.m.funcs[fi].vOp[a1] != ir.OP_CONST { return false; }
            if !shapeWalk(c, ref sp, fi, selfName, k, u, ref cp, w, off + c.m.funcs[fi].constInt(a1)) { return false; }
        } else if op == ir.OP_LOAD {
            let t = c.m.funcs[fi].vType[w];
            if ir.size(t) != 8 { return false; }
            if off == 0 {
                if t != ir.PTR && t != ir.I64 { return false; }
                ref cp.fnLoads.push(w);
            } else if off == 8 {
                ref cp.envLoads.push(w);
            } else {
                return false;
            }
        } else if op == ir.OP_MEMCPY {
            // a by-value copy into a slot that is only passed on
            let n = c.m.funcs[fi].vArgs[w][2];
            if off != 0 || c.m.funcs[fi].vArgs[w][1] != q || c.m.funcs[fi].vArgs[w][0] == q || c.m.funcs[fi].vOp[n] != ir.OP_CONST || c.m.funcs[fi].constInt(n) != 16 { return false; }
            let d = c.m.funcs[fi].vArgs[w][0];
            if c.m.funcs[fi].vOp[d] != ir.OP_ALLOCA || c.m.funcs[fi].vAuxInt[d] != 16 || u.controlCount(d) > 0 { return false; }
            for x in u.valueUsers(d) {
                if c.m.funcs[fi].vBlock[x] < 0 || x == w { continue; }
                if !passOn(c, ref sp, fi, selfName, k, x, d, ref cp) { return false; }
            }
        } else if op == ir.OP_CALL {
            if off != 0 || !passOn(c, ref sp, fi, selfName, k, w, q, ref cp) { return false; }
        } else {
            return false;
        }
    }
    true
}

struct Cont {
    int off;
    str sym;
    int env;
    int envState;   // 0 none seen, 1 one constant, 2 unknown
}

fn overlaps(int at, int size, int lo) : bool { at < lo + 8 && lo < at + size }

// contents finds the function stored in the closure a (in function gi)
// points to ("" if unknown); its constant environment in env/hasEnv.
fn contents(view opt.Ctx c, ref Sp sp, int gi, int a, view analysis.UseInfo u, ref int env, ref bool hasEnv) : str {
    var off = 0;
    var known = true;
    let base = alias.ptrBaseOff(c.m.funcs[gi], a, ref off, ref known);
    if !known || c.m.funcs[gi].vOp[base] != ir.OP_ALLOCA { return ""; }
    var st = Cont { off: off, sym: "", env: 0, envState: 0 };
    if !contWalk(c, ref sp, gi, u, ref st, base, 0) || st.sym == "" { return ""; }
    env = st.env;
    hasEnv = st.envState == 1;
    st.sym
}

fn constLen(view ir.Func f, int n) : int {
    if f.vOp[n] == ir.OP_CONST { return f.constInt(n); }
    -1
}

fn contWalk(view opt.Ctx c, ref Sp sp, int gi, view analysis.UseInfo u, ref Cont st, int q, int qoff) : bool {
    if u.controlCount(q) > 0 { return false; }
    let off = st.off;
    for w in u.valueUsers(q) {
        if c.m.funcs[gi].vBlock[w] < 0 { continue; }
        let op = c.m.funcs[gi].vOp[w];
        if op == ir.OP_PTRADD {
            if c.m.funcs[gi].vArgs[w][0] != q { return false; }
            let a1 = c.m.funcs[gi].vArgs[w][1];
            if c.m.funcs[gi].vOp[a1] != ir.OP_CONST {
                // an unknown offset: only reads are safe
                if !readOnlyUses(c.m.funcs[gi], w, u) { return false; }
                continue;
            }
            if !contWalk(c, ref sp, gi, u, ref st, w, qoff + c.m.funcs[gi].constInt(a1)) { return false; }
        } else if op == ir.OP_LOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_STORE {
            let val = c.m.funcs[gi].vArgs[w][1];
            if val == q { return false; }
            let size = ir.size(c.m.funcs[gi].vType[val]);
            if overlaps(qoff, size, off) {
                if qoff != off || size != 8 { return false; }
                let s = fnAddrOf(c.m.funcs[gi], val);
                if s == "" || (st.sym != "" && s != st.sym) { return false; }
                st.sym = s;
            }
            if overlaps(qoff, size, off + 8) {
                if qoff == off + 8 && size == 8 && c.m.funcs[gi].vOp[val] == ir.OP_CONST {
                    let x = c.m.funcs[gi].constInt(val);
                    if st.envState == 0 {
                        st.env = x;
                        st.envState = 1;
                    } else if st.envState == 1 && st.env != x {
                        st.envState = 2;
                    }
                } else {
                    st.envState = 2;
                }
            }
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            if c.m.funcs[gi].vArgs[w][0] == q {
                let n = constLen(c.m.funcs[gi], c.m.funcs[gi].vArgs[w][2]);
                if n < 0 || overlaps(qoff, n, off) { return false; }
                if overlaps(qoff, n, off + 8) { st.envState = 2; }
            }
            if c.m.funcs[gi].vArgs[w][2] == q { return false; }
        } else if op == ir.OP_MEMSET {
            if c.m.funcs[gi].vArgs[w][0] != q { return false; }
            let n = constLen(c.m.funcs[gi], c.m.funcs[gi].vArgs[w][2]);
            if n < 0 || overlaps(qoff, n, off) { return false; }
            if overlaps(qoff, n, off + 8) { st.envState = 2; }
        } else if op == ir.OP_CALL {
            // only to closure parameters that read it
            let ci = c.funcIdx(c.m.funcs[gi].vSym[w]);
            if ci < 0 || !opt.defined(c.m.funcs[ci]) || qoff != off { return false; }
            var j = 0;
            while j < c.m.funcs[gi].vArgs[w].len() {
                if c.m.funcs[gi].vArgs[w][j] == q && shape(c, ref sp, ci, j) < 0 { return false; }
                j += 1;
            }
        } else {
            return false;
        }
    }
    true
}

fn readOnlyUses(view ir.Func f, int p, view analysis.UseInfo u) : bool {
    if u.controlCount(p) > 0 { return false; }
    for w in u.valueUsers(p) {
        if f.vBlock[w] < 0 { continue; }
        let op = f.vOp[w];
        if op == ir.OP_LOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_PTRADD {
            if f.vArgs[w][0] != p || !readOnlyUses(f, w, u) { return false; }
        } else {
            return false;
        }
    }
    true
}

// fnAddrOf returns the function a stored value is the address of ("").
fn fnAddrOf(view ir.Func f, int v0) : str {
    var v = v0;
    while f.vOp[v] == ir.OP_COPY || f.vOp[v] == ir.OP_BITCAST { v = f.vArgs[v][0]; }
    if f.vOp[v] == ir.OP_FUNCADDR { return f.vSym[v]; }
    ""
}

// clone returns the name of function fi specialized with parameter k's
// closure fixed to sym (and its environment to env when hasEnv), or ""
// past the clone budget.
fn clone(ref opt.Ctx c, ref Sp sp, int fi, int k, view str sym, int env, bool hasEnv) : str {
    let fname = c.m.funcs[fi].name;
    let key = "{fname}|{k}|{sym}|{env}|{hasEnv}";
    let have = sp.clones.get(key);
    if have >= 0 { return sp.cloneNames[have]; }
    if sp.n >= SPEC_MAX_CLONES { return ""; }
    sp.n += 1;
    var g = inline.cloneFunc(c.m.funcs[fi]);
    let gname = "{fname}$c{sp.n}";
    g.name = gname;
    g.linkage = ir.LINK_INTERNAL;
    ref sp.clones.put(key, sp.cloneNames.len());
    ref sp.cloneNames.push(gname);
    let gi = c.m.funcs.len();
    ref c.m.funcs.push(g);
    ref c.refresh();
    let u = analysis.users(c.m.funcs[gi]);
    var cp = newCP();
    if !closureShape(c, ref sp, gi, fname, k, c.m.funcs[gi].paramValues[k], u, ref cp) {
        panic("opt: closure shape lost in clone of {fname}");
    }
    for l in cp.fnLoads {
        if c.m.funcs[gi].vType[l] == ir.PTR {
            ref c.m.funcs[gi].reset(l, ir.OP_FUNCADDR);
            c.m.funcs[gi].vSym[l] = "{sym}";
            continue;
        }
        let fa = ref c.m.funcs[gi].newValue0(ir.OP_FUNCADDR, ir.PTR);
        c.m.funcs[gi].vSym[fa] = "{sym}";
        let lb = c.m.funcs[gi].vBlock[l];
        let li = c.m.funcs[gi].index(l);
        ref c.m.funcs[gi].insertAt(lb, li, fa);
        ref c.m.funcs[gi].reset(l, ir.OP_BITCAST);
        ref c.m.funcs[gi].addArg(l, fa);
    }
    if hasEnv {
        for l in cp.envLoads { ref c.m.funcs[gi].becomeConst(l, env); }
    }
    var i = 0;
    while i < cp.fwdCall.len() {
        let call = cp.fwdCall[i];
        let pos = cp.fwdPos[i];
        i += 1;
        let csym = c.m.funcs[gi].vSym[call];
        if csym == fname && pos == k {
            c.m.funcs[gi].vSym[call] = gname;
            continue;
        }
        let h = c.funcIdx(csym);
        if h < 0 || shape(c, ref sp, h, pos) < 0 { continue; }
        let h2 = clone(ref c, ref sp, h, pos, sym, env, hasEnv);
        if h2 != "" { c.m.funcs[gi].vSym[call] = h2; }
    }
    var gf = opt.takeFunc(ref c, gi);
    inline.devirt(c, ref gf);
    opt.putFunc(ref c, gi, ref gf);
    gname
}
