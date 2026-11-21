// nocapture: parameter capture inference (a port of
// compiler/opt/nocapture.go). A pointer parameter is nocapture when the
// callee never lets the address (or a pointer derived from it) outlive the
// call or become reachable from anywhere else.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;

// computeNoCapture fills c.nocap for the defined functions fs (indexes
// into c.m.funcs).
fn computeNoCapture(ref opt.Ctx c, view List<int> fs) {
    c.nocapIdx = util.StrMap.new();
    c.nocap = List<List<bool>>();
    for fi in fs {
        ref c.nocapIdx.put(c.m.funcs[fi].name, c.nocap.len());
        ref c.nocap.push(util.bools(c.m.funcs[fi].paramValues.len(), false));
    }
    let uses = usersOf(c, fs);
    c.hasNocap = true;
    var changed = true;
    while changed {
        changed = false;
        var i = 0;
        while i < fs.len() {
            let fi = fs[i];
            let ni = c.nocapIdx.get(c.m.funcs[fi].name);
            var k = 0;
            while k < c.m.funcs[fi].paramValues.len() {
                let p = c.m.funcs[fi].paramValues[k];
                if c.nocap[ni][k] || p < 0 || c.m.funcs[fi].vType[p] != ir.PTR {
                    k += 1;
                    continue;
                }
                if !capturesFree(c, c.m.funcs[fi], p, uses[i]) {
                    k += 1;
                    continue;
                }
                c.nocap[ni][k] = true;
                changed = true;
                k += 1;
            }
            i += 1;
        }
    }
}

// UseJob is one function's def-use lists, made by usersOf.
struct UseJob {
    int fi;
    List<analysis.UseInfo> out;
}

// usersOf lists the uses in functions fs (indexes into c.m.funcs), on
// every core unless the passes are traced or verified, in the order of fs.
fn usersOf(view opt.Ctx c, view List<int> fs) : List<analysis.UseInfo> {
    var jobs = List<UseJob>.withCapacity(fs.len());
    for fi in fs { ref jobs.push(UseJob { fi: fi, out: List<analysis.UseInfo>() }); }
    if c.trace || c.verify || jobs.len() < 2 {
        var k = 0;
        while k < jobs.len() {
            ref jobs[k].out.push(analysis.users(c.m.funcs[jobs[k].fi]));
            k += 1;
        }
    } else {
        parallel for j in ref jobs {
            ref j.out.push(analysis.users(c.m.funcs[j.fi]));
        }
    }
    var us = List<analysis.UseInfo>.withCapacity(fs.len());
    var k = 0;
    while k < jobs.len() {
        ref us.push(mem.take(jobs[k].out[0]));
        k += 1;
    }
    us
}

// capturesFree reports whether the pointer p (a parameter or an alloca)
// is used only in ways that do not capture it.
fn capturesFree(view opt.Ctx c, view ir.Func f, int p, view analysis.UseInfo u) : bool {
    var seen = util.IntMap.new();
    capWalk(c, f, p, u, ref seen)
}

fn capWalk(view opt.Ctx c, view ir.Func f, int p, view analysis.UseInfo u, ref util.IntMap seen) : bool {
    if seen.get(p) >= 0 { return true; }
    ref seen.put(p, 1);
    if u.controlUsers(p).len() > 0 { return false; }
    for w in u.valueUsers(p) {
        if f.vBlock[w] < 0 { continue; }
        let op = f.vOp[w];
        if op == ir.OP_PTRADD || op == ir.OP_COPY {
            if f.vArgs[w][0] != p || !capWalk(c, f, w, u, ref seen) { return false; }
        } else if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
            if f.vArgs[w][1] == p { return false; }
        } else if op == ir.OP_ATOMICCAS {
            if f.vArgs[w][1] == p || f.vArgs[w][2] == p { return false; }
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        } else if op == ir.OP_CALL {
            let g = c.funcIdx(f.vSym[w]);
            if g < 0 || !opt.defined(c.m.funcs[g]) { return false; }
            var j = 0;
            for a in f.vArgs[w] {
                if a == p && !c.paramNoCapture(f.vSym[w], j) { return false; }
                j += 1;
            }
        } else {
            return false;
        }
    }
    true
}

// callArgBasedOn reports whether one of call's arguments is a pointer
// derived from base.
fn callArgBasedOn(view ir.Func f, int call, int base) : bool {
    var i = if f.vOp[call] == ir.OP_CALLIND && f.vArgs[call].len() > 0 { 1 } else { 0 };
    while i < f.vArgs[call].len() {
        let a = f.vArgs[call][i];
        i += 1;
        if f.vType[a] != ir.PTR { continue; }
        var off = 0;
        var known = true;
        if alias.memBase(f, a, ref off, ref known) == base { return true; }
    }
    false
}
