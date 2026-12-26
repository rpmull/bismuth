// lunwind: the checks that unwind a cancelled task at its next wait
// (std/core/task.bi, "unwinding"; #382).
//
// A wait in a cancelled task (sleep, await, a channel, std.sync) calls
// std's taskUnwind, which marks the task unwinding, and returns. After a
// call that may leave the task unwinding, lowering puts a check: when the
// task is unwinding, the function runs the defers and drops of every scope
// it is in, as `?` does, and returns a zeroed result, and its caller checks
// in turn. The check is a load of rt.unwinding (how many tasks are
// unwinding now) and, only when that is not zero, a call of
// taskUnwindEnter:
//
//     v = call f(...)
//     n = load rt.unwinding; br n != 0, slow, cont
//   slow: br taskUnwindEnter(), exit, cont
//   exit: drop v's result and zero it; cleanups of every scope; taskUnwindLeave(); ret 0
//   cont: ...
//
// Lowering puts one after every call of a Bismuth function or function
// value in a function whose body is not unsafe, outside unsafe blocks and
// cleanup code (prune then removes those after calls that cannot unwind).
// An unsafe body runs to its end whatever its waits return, so std's
// runtime code keeps its invariants by hand, and its caller checks.

import util;
import types;
import mir.ir;
import lower;
import lexpr;
import lcall;
import lstmt;

// UNWIND_GLOBAL is std's core.static<int>("rt.unwinding").
const UNWIND_GLOBAL = "static.rt.unwinding";

// enabled reports whether a call lowered now gets a check.
fn enabled(view lower.Lower L) : bool { L.fs.unwind && L.fs.noUnwind == 0 && L.fs.b >= 0 }

// stdFn instantiates the prelude's function name once (cached in slot).
fn stdFn(ref lower.Lower L, view str name, int which) : int {
    if which == 0 {
        if L.unwindEnterFi < 0 { L.unwindEnterFi = ref L.std(name); }
        return L.unwindEnterFi;
    }
    if L.unwindLeaveFi < 0 { L.unwindLeaveFi = ref L.std(name); }
    L.unwindLeaveFi
}

// after puts the check after call value call, which ended the current
// block's code. res is the call's owned result in memory (dropped on the
// way out: a callee with no checks of its own may return a real value), or
// -1; resT its type.
fn after(ref lower.Lower L, int call, int res, int resT) {
    if !enabled(L) || call < 0 { return; }
    let fx = L.fs.fi;
    let b = L.fs.b;
    ref L.ensureGlobal(UNWIND_GLOBAL, 8, 8);
    let ga = ref L.globalAddr(UNWIND_GLOBAL);
    let n = ref L.load(ir.I64, ga);
    let z = ref L.i64(0);
    let c = lstmt.icmp(ref L, ir.PRED_NE, n, z);
    let slow = ref L.newBlock();
    let cont = ref L.newBlock();
    ref L.branch(c, slow, cont);
    ref L.setBlock(slow);
    L.fs.noUnwind += 1;
    let enter = lcall.callFiVals(ref L, stdFn(ref L, "taskUnwindEnter", 0), List<int>()).v;
    let exit = ref L.newBlock();
    ref L.branch(enter, exit, cont);
    ref L.setBlock(exit);
    if res >= 0 {
        lexpr.dropAt(ref L, res, resT);
        // the statement's temporaries are dropped next, and res is one of
        // them when the call is part of a larger expression: zeroed, its
        // second drop does nothing
        if ref L.c.needsDrop(resT) { ref L.memzero(res, ref L.sizeOf(resT)); }
    }
    lstmt.exitTo(ref L, 0);
    lcall.callFiVals(ref L, stdFn(ref L, "taskUnwindLeave", 1), List<int>());
    lstmt.retDefault(ref L);
    L.fs.noUnwind -= 1;
    ref L.setBlock(cont);
    ref L.ucF.push(fx);
    ref L.ucB.push(b);
    ref L.ucCall.push(call);
    ref L.ucSlow.push(slow);
    ref L.ucVals.push(ga);
    ref L.ucVals.push(n);
    ref L.ucVals.push(z);
    ref L.ucVals.push(c);
}

// prune removes the checks after calls that cannot leave the task
// unwinding. A function may when it calls std's taskUnwind (marked
// @unwinds), calls a function value or virtual method (whose code is
// unknown) or calls a function that may, unless it is marked @nounwind
// (std's taskPanicExit, which never returns into code that could unwind).
// A call through a C function pointer (extern c fn: the firmware's and the
// OS's entry points in std's sys_uefi.bi and sys_osmx.bi) runs C code,
// which cannot leave a task unwinding, as a direct call of an extern c fn
// cannot: counting those as unknown code made the allocator and write()
// "may unwind" on uefi and osmx, so nearly every call kept its check and
// -O2's inlining multiplied the cleanup paths (bic itself for osmx grew
// to tens of GB in the backend).
// A never-returning function that may unwind returns after all, out of
// its checks: it loses noReturn.
fn prune(ref lower.Lower L) {
    let nf = L.m.funcs.len();
    var may = util.bools(nf, false);
    var opaque = util.bools(nf, false);
    var callees = List<List<int>>.withCapacity(nf);
    // seen[j] == i: j is in callees[i] already
    var seen = List<int>.withCapacity(nf);
    for x in 0..nf { ref seen.push(-1); }
    var i = 0;
    while i < nf {
        var cs = List<int>();
        let name = L.m.funcs[i].name;
        if L.unwindOpaque.has(name) { opaque[i] = true; }
        if L.unwindRoots.has(name) { may[i] = true; }
        if defined(L.m.funcs[i]) && !opaque[i] {
            for b in L.m.funcs[i].blocks {
                for v in L.m.funcs[i].bValues[b] {
                    let op = L.m.funcs[i].vOp[v];
                    if op == ir.OP_CALLIND {
                        if !cabiCall(L.m.funcs[i], v) { may[i] = true; }
                    } else if op == ir.OP_CALL {
                        let j = L.m.funcIndex(L.m.funcs[i].vSym[v]);
                        if j >= 0 && j != i && seen[j] != i {
                            seen[j] = i;
                            ref cs.push(j);
                        }
                    }
                }
            }
        }
        ref callees.push(mem.take(cs));
        i += 1;
    }
    // from the roots back along the call edges
    var callers = List<List<int>>.withCapacity(nf);
    for x in 0..nf { ref callers.push(List<int>()); }
    var work = List<int>();
    i = 0;
    while i < nf {
        for j in callees[i] { ref callers[j].push(i); }
        if may[i] { ref work.push(i); }
        i += 1;
    }
    while work.len() > 0 {
        let j = work[work.len() - 1];
        ref work.truncate(work.len() - 1);
        for c in callers[j] {
            if !may[c] && !opaque[c] {
                may[c] = true;
                ref work.push(c);
            }
        }
    }
    var touched = util.bools(nf, false);
    var k = 0;
    while k < L.ucF.len() {
        let fx = L.ucF[k];
        let call = L.ucCall[k];
        var keep = true;
        if L.m.funcs[fx].vOp[call] == ir.OP_CALL {
            let j = L.m.funcIndex(L.m.funcs[fx].vSym[call]);
            keep = j >= 0 && may[j];
        } else if cabiCall(L.m.funcs[fx], call) {
            keep = false;
        }
        let b = L.ucB[k];
        if !keep && L.m.funcs[fx].bKind[b] == ir.BLOCK_IF && L.m.funcs[fx].bSuccs[b].len() == 2 && L.m.funcs[fx].bSuccs[b][0] == L.ucSlow[k] {
            ref L.m.funcs[fx].setControl(b, -1);
            ref L.m.funcs[fx].removeSucc(b, 0);
            L.m.funcs[fx].bKind[b] = ir.BLOCK_PLAIN;
            var q = 3;
            while q >= 0 {
                ref L.m.funcs[fx].removeValue(b, L.ucVals[4 * k + q]);
                q -= 1;
            }
            touched[fx] = true;
        }
        k += 1;
    }
    i = 0;
    while i < nf {
        if touched[i] {
            removeUnreachable(ref L.m.funcs[i]);
            ref L.m.funcs[i].computeUses();
        }
        if may[i] && L.m.funcs[i].noReturn && defined(L.m.funcs[i]) {
            for b in L.m.funcs[i].blocks {
                if L.m.funcs[i].bKind[b] == ir.BLOCK_RET { L.m.funcs[i].noReturn = false; }
            }
        }
        i += 1;
    }
}

// cabiCall reports whether call v of f goes through a C function pointer.
fn cabiCall(view ir.Func f, int v) : bool {
    let s = f.vSig[v];
    s >= 0 && s < f.sigs.len() && f.sigs[s].cabi
}

fn defined(view ir.Func f) : bool { f.linkage != ir.LINK_IMPORT && f.blocks.len() > 0 }

// removeUnreachable drops the blocks the entry no longer reaches (as
// Lower.finishFunc does).
fn removeUnreachable(ref ir.Func f) {
    var reach = util.bools(f.numBlocks(), false);
    var stack = List<int>();
    ref stack.push(f.entry());
    while stack.len() > 0 {
        let b = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        if reach[b] { continue; }
        reach[b] = true;
        for s in f.bSuccs[b] { ref stack.push(s); }
    }
    var dead = List<int>();
    for b in f.blocks {
        if !reach[b] { ref dead.push(b); }
    }
    for b in dead { ref f.removeBlock(b); }
}
