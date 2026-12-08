// lstmt: lowering of functions and statements (a port of lower_stmt.go).
//
// Go's closure-taking helpers become pairs: stmtFrame(func() { ... }) is
// `let fr = stmtBegin(ref L); ...; stmtEnd(ref L, fr, false);`, and
// exitTo(stop, finish) is `exitTo(ref L, stop);` followed by the finishing
// code.

import util;
import ast;
import types;
import checker;
import cexpr;
import cstmt;
import mir.ir;
import lower;
import lexpr;
import lcall;
import ldebug;
import lvirt;
import lserde;

// ---------------------------------------------------------------- frames

fn pushFrame(ref lower.Lower L, int kind) { ref L.fs.frames.push(lower.newFrame(kind)); }

// popFrame removes the innermost frame and returns it.
fn popFrame(ref lower.Lower L) : lower.Lframe {
    let n = L.fs.frames.len();
    let f = L.fs.frames[n - 1];
    ref L.fs.frames.truncate(n - 1);
    f
}

// scopeFrame is the index of the innermost scope or function frame.
fn scopeFrame(view lower.Lower L) : int {
    var i = L.fs.frames.len() - 1;
    while i >= 0 {
        let k = L.fs.frames[i].kind;
        if k == lower.FR_SCOPE || k == lower.FR_FN { return i; }
        i -= 1;
    }
    -1
}

// addDrop schedules ptr (of type t) to be dropped when the scope exits.
fn addDrop(ref lower.Lower L, int ptr, int t) {
    if !ref L.c.needsDrop(t) { return; }
    let f = scopeFrame(L);
    ref L.fs.frames[f].aPtr.push(ptr);
    ref L.fs.frames[f].aType.push(t);
    ref L.fs.frames[f].aDefer.push(-1);
}

// argsBegin opens the frame of a call's by-value arguments (argsEnd
// closes it before the call): an exit out of a later argument drops the
// ones already evaluated, which the callee would have dropped (#515).
// Struct literals, variants and interpolated strings record the parts of
// the value they have built in one the same way (#521).
fn argsBegin(ref lower.Lower L) { pushFrame(ref L, lower.FR_ARGS); }

fn argsEnd(ref lower.Lower L) { popFrame(ref L); }

// pendingArg records an owned by-value argument (at ptr, of type t) in
// the innermost arguments frame.
fn pendingArg(ref lower.Lower L, int ptr, int t) {
    if !ref L.c.needsDrop(t) { return; }
    let n = L.fs.frames.len() - 1;
    if n < 0 || L.fs.frames[n].kind != lower.FR_ARGS { return; }
    ref L.fs.frames[n].tPtr.push(ptr);
    ref L.fs.frames[n].tType.push(t);
}

// registerTemp schedules an owned temporary to be dropped at statement end.
fn registerTemp(ref lower.Lower L, int ptr, int t) {
    if !ref L.c.needsDrop(t) { return; }
    var i = L.fs.frames.len() - 1;
    while i >= 0 {
        if L.fs.frames[i].kind == lower.FR_TEMPS {
            ref L.fs.frames[i].tPtr.push(ptr);
            ref L.fs.frames[i].tType.push(t);
            return;
        }
        i -= 1;
    }
    // no statement frame: drop it at function scope
    addDrop(ref L, ptr, t);
}

fn runActions(ref lower.Lower L, view lower.Lframe f) {
    var j = f.aPtr.len() - 1;
    while j >= 0 {
        if f.aDefer[j] >= 0 {
            // cleanup runs to its end: no unwind checks in it
            L.fs.noUnwind += 1;
            stmt(ref L, f.aDefer[j]);
            L.fs.noUnwind -= 1;
        } else if !movedBefore(ref L, f.aPtr[j]) {
            lexpr.dropAt(ref L, f.aPtr[j], f.aType[j]);
        }
        j -= 1;
    }
}

// noteMoved records that local slot p was just moved out (and zeroed) in
// the current block.
fn noteMoved(ref lower.Lower L, int p) {
    if L.fs.b < 0 { return; }
    ref L.fs.movedP.push(p);
    ref L.fs.movedB.push(L.fs.b);
}

// forgetMoved drops the move records of slot p: it holds a value again.
fn forgetMoved(ref lower.Lower L, int p) {
    var i = 0;
    while i < L.fs.movedP.len() {
        if L.fs.movedP[i] == p { L.fs.movedP[i] = -1; }
        i += 1;
    }
}

// movedBefore reports whether every path to the current block passes a
// move out of local slot p, so the slot holds the zeroes the move left
// and its drop can be left out. Leaving it out lets the slot die at the
// move: the drop read it at the end of its scope (#507). The walk goes
// back over predecessors from the current block, stopping at the move's
// block; reaching the entry, or a block not linked in yet (no
// predecessors), means some path may skip the move. Large walks give up.
fn movedBefore(ref lower.Lower L, int p) : bool {
    if L.fs.b < 0 || p < 0 { return false; }
    var i = 0;
    while i < L.fs.movedP.len() {
        if L.fs.movedP[i] == p && dominatesCur(L, L.fs.movedB[i]) { return true; }
        i += 1;
    }
    false
}

fn dominatesCur(view lower.Lower L, int mb) : bool {
    let cur = L.fs.b;
    if cur == mb { return true; }
    let entry = L.m.funcs[L.fs.fi].entry();
    var seen = List<int>();
    var work = List<int>();
    ref work.push(cur);
    ref seen.push(cur);
    while work.len() > 0 {
        let b = work[work.len() - 1];
        ref work.truncate(work.len() - 1);
        if b == entry { return false; }
        let np = L.m.funcs[L.fs.fi].bPreds[b].len();
        if np == 0 { return false; }
        var k = 0;
        while k < np {
            let q = L.m.funcs[L.fs.fi].bPreds[b][k];
            if q != mb && !seen.contains(q) {
                if seen.len() >= 256 { return false; }
                ref seen.push(q);
                ref work.push(q);
            }
            k += 1;
        }
    }
    true
}

// exitTo emits cleanup for frames [stop, top] (innermost first); the
// caller then terminates the block.
fn exitTo(ref lower.Lower L, int stop) {
    var i = L.fs.frames.len() - 1;
    while i >= stop {
        let k = L.fs.frames[i].kind;
        if k == lower.FR_ARGS {
            // the arguments evaluated so far: the call never takes them
            var j = L.fs.frames[i].tPtr.len() - 1;
            while j >= 0 {
                lexpr.dropAt(ref L, L.fs.frames[i].tPtr[j], L.fs.frames[i].tType[j]);
                j -= 1;
            }
        } else if k == lower.FR_TEMPS {
            let stub = ref L.newBlock();
            let next = ref L.newBlock();
            ref L.jump(stub);
            ref L.fs.frames[i].sB.push(stub);
            ref L.fs.frames[i].sNext.push(next);
            ref L.setBlock(next);
        } else if k == lower.FR_SCOPE || k == lower.FR_FN {
            // defers run with the frame stack cut to this level
            let saved = L.fs.frames;
            ref L.fs.frames.truncate(i + 1);
            let f = L.fs.frames[i];
            runActions(ref L, f);
            L.fs.frames = saved;
        }
        i -= 1;
    }
}

// StmtMark is what stmtBegin records for stmtEnd.
struct StmtMark {
    int startB;
    int startIdx;
    int allocaBefore;
}

// stmtBegin opens a statement temps frame (Go's stmtFrame).
fn stmtBegin(ref lower.Lower L) : StmtMark {
    pushFrame(ref L, lower.FR_TEMPS);
    let b = ref L.blk();
    let n = L.fs.frames.len() - 1;
    L.fs.frames[n].startB = b;
    L.fs.frames[n].startIdx = L.m.funcs[L.fs.fi].bValues[b].len();
    StmtMark { startB: b, startIdx: L.fs.frames[n].startIdx, allocaBefore: L.fs.allocaAt }
}

// stmtEnd closes it: keep makes the temporaries live until the enclosing
// scope exits (Go's scopeTempsFrame) instead of dropping them now.
fn stmtEnd(ref lower.Lower L, view StmtMark mk, bool keep) {
    let f = popFrame(ref L);
    if f.tPtr.len() == 0 && f.sB.len() == 0 { return; }
    // zero-initialize temps at statement start so early exits may drop them
    var idx = mk.startIdx;
    let fi = L.fs.fi;
    if mk.startB == L.m.funcs[fi].entry() { idx += L.fs.allocaAt - mk.allocaBefore; }
    var k = 0;
    while k < f.tPtr.len() {
        let s = ref L.sizeOf(f.tType[k]);
        let zero = ref L.m.funcs[fi].newValue0(ir.OP_CONST, ir.I8);
        let n = ref L.m.funcs[fi].newValue0(ir.OP_CONST, ir.I64);
        L.m.funcs[fi].vAuxInt[n] = s;
        let ms = ref L.m.funcs[fi].newValue3(ir.OP_MEMSET, ir.VOID, f.tPtr[k], zero, n);
        L.m.funcs[fi].vPos[zero] = L.fs.pos;
        L.m.funcs[fi].vPos[n] = L.fs.pos;
        L.m.funcs[fi].vPos[ms] = L.fs.pos;
        ref L.m.funcs[fi].insertAt(mk.startB, idx, zero);
        ref L.m.funcs[fi].insertAt(mk.startB, idx + 1, n);
        ref L.m.funcs[fi].insertAt(mk.startB, idx + 2, ms);
        k += 1;
    }
    k = 0;
    while k < f.tPtr.len() {
        if keep { addDrop(ref L, f.tPtr[k], f.tType[k]); } else { lexpr.dropAt(ref L, f.tPtr[k], f.tType[k]); }
        k += 1;
    }
    let saved = L.fs.b;
    var j = 0;
    while j < f.sB.len() {
        ref L.setBlock(f.sB[j]);
        var t = 0;
        while t < f.tPtr.len() {
            lexpr.dropAt(ref L, f.tPtr[t], f.tType[t]);
            t += 1;
        }
        ref L.jump(f.sNext[j]);
        j += 1;
    }
    L.fs.b = saved;
}

// ---------------------------------------------------------------- functions

fn newFn(ref lower.Lower L, str name, view lower.SigShape sh) : int { ref L.newFunc(name, sh.params, sh.ret) }

fn genFunc(ref lower.Lower L, int fi) {
    let fd = L.c.fiDecl[fi];
    let fl = L.c.tr.f[fd];
    let name = ref L.fnName(fi);
    let fret = L.c.fiRet[fi];
    if fl & ast.FN_EXTERNC != 0 {
        let sig = ref L.cSig(lcall.externParams(ref L, fi), fret, false);
        let f = ref L.m.importFunc(name, sig, ldebug.libOf(ref L, fd));
        lcall.externLibm(ref L, fd);
        if fret == types.K_NEVER { L.m.funcs[f].noReturn = true; }
        ref L.fnIR.put(fi, f);
        return;
    }
    if fl & ast.FN_VIRTUAL != 0 && L.c.tr.b[fd] < 0 && L.c.fiChecked[fi] {
        lvirt.genRequiredStub(ref L, fi, name);
        return;
    }
    if L.c.fiBody[fi] < 0 || !L.c.fiChecked[fi] {
        ref L.fnIR.put(fi, NO_IR);
        return;
    }
    var f = -1;
    var sh = lower.SigShape { params: List<int>(), ret: ir.VOID, sret: false, env: false };
    if fl & ast.FN_EXPORTC != 0 {
        var ps = List<int>();
        var i = 1;
        while i < L.c.fiPTypes[fi].len() {
            ref ps.push(L.c.fiPTypes[fi][i]);
            i += 2;
        }
        let sig = ref L.cSig(ps, fret, false);
        var params = List<int>();
        for p in sig.params { ref params.push(p); }
        if sig.retStruct { ref params.push(ir.PTR); }
        f = ref L.newFunc(name, params, sig.ret);
        L.m.funcs[f].sig = sig;
        L.m.funcs[f].linkage = ir.LINK_EXPORT;
        L.m.funcs[f].abi = ir.ABI_C;
        sh = lower.SigShape { params: params, ret: sig.ret, sret: sig.retMem, env: false };
    } else {
        sh = ref L.fiSig(fi);
        f = newFn(ref L, name, sh);
    }
    if fret == types.K_NEVER { L.m.funcs[f].noReturn = true; }
    ref L.fnIR.put(fi, f);
    var fs = lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len());
    fs.ctx = L.c.fiCtx[fi];
    fs.ret = fret;
    fs.inst = fi;
    // an unsafe body keeps its invariants by hand: it gets no unwind checks
    fs.unwind = fl & ast.FN_UNSAFE == 0 && L.c.tr.kind[L.c.fiBody[fi]] != ast.N_UNSAFE;
    ref L.enterFn(fs);
    L.m.funcs[f].pos = ldebug.irPos(ref L, fd);
    L.fs.pos = L.m.funcs[f].pos;
    pushFrame(ref L, lower.FR_FN);
    var pi = 0;
    let noAlias = fl & ast.FN_EXPORTC == 0;
    if noAlias { L.m.funcs[f].noAlias = util.bools(L.m.funcs[f].paramValues.len(), false); }
    if sh.sret {
        L.fs.sret = L.m.funcs[f].paramValues[0];
        if noAlias { L.m.funcs[f].noAlias[0] = true; }
        pi += 1;
    }
    if L.m.funcs[f].sig.retStruct && L.m.funcs[f].params.len() == L.m.funcs[f].sig.params.len() + 1 {
        L.fs.sret = L.m.funcs[f].paramValues[L.m.funcs[f].params.len() - 1];
    }
    var nparam = 0;
    let bm = borrowMask(ref L, fi);
    var off = 0;
    if L.c.hasSelf(fd) {
        nparam += 1;
        off = 1;
        pi = bindParam(ref L, f, pi, L.c.fiSelfSym[fi], L.c.fiSelf[fi], L.c.tr.c[fd], noAlias, nparam, false);
    }
    var i = 0;
    while i < L.c.fiParams[fi].len() {
        nparam += 1;
        pi = bindParam(ref L, f, pi, L.c.fiParams[fi][i], L.c.fiPTypes[fi][2 * i + 1], L.c.fiPTypes[fi][2 * i], noAlias, nparam, (bm >> (i + off)) & 1 == 1);
        i += 1;
    }
    genBody(ref L, L.c.fiBody[fi], fret);
    popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();
    var a = 0;
    while a < L.c.tr.count2(fd) {
        let at = L.c.tr.kid2(fd, a);
        if L.c.tr.s[at] == "inline" { L.m.funcs[f].inlineHint = true; }
        if L.c.tr.s[at] == "noinline" { L.m.funcs[f].noInline = true; }
        if L.c.tr.s[at] == "unwinds" { ref L.unwindRoots.put(name, 1); }
        if L.c.tr.s[at] == "nounwind" { ref L.unwindOpaque.put(name, 1); }
        a += 1;
    }
}

// NO_IR marks a function instance that has no IR function (Go's nil).
const NO_IR = 1000000000;

// bindParam gives parameter symbol s (type t, mode) its storage from IR
// parameter pi and returns the next parameter index.
fn bindParam(ref lower.Lower L, int f, int pi, int s, int t, int mode, bool noAlias, int nparam, bool borrowed) : int {
    let pv = L.m.funcs[f].paramValues[pi];
    if mode != ast.M_VALUE {
        ref L.fs.locals.put(s, pv);
        ldebug.addVar(ref L, s, t, pv, true, nparam);
        return pi + 1;
    }
    let st0 = ref L.scalarOf(t);
    if st0 >= 0 {
        let st = lower.voidParam(st0);
        let slot = ref L.alloca(ir.size(st), ir.size(st));
        ref L.store(slot, pv);
        ref L.fs.locals.put(s, slot);
        ldebug.addVar(ref L, s, t, slot, false, nparam);
        return pi + 1;
    }
    if borrowed {
        // the caller's handle, which it drops (borrowMask): maybe its own
        // local, so possibly the same memory as another such parameter
        ref L.fs.locals.put(s, pv);
        ldebug.addVar(ref L, s, t, pv, true, nparam);
        ref L.fs.borrowSyms.put(s, 1);
        return pi + 1;
    }
    // owned aggregate in caller-provided memory
    if noAlias { L.m.funcs[f].noAlias[pi] = true; }
    ref L.fs.locals.put(s, pv);
    ldebug.addVar(ref L, s, t, pv, true, nparam);
    addDrop(ref L, pv, t);
    pi + 1
}

// markBorrows finds the handle copies of a function body that need not
// count (#777): let c = h or var c = h, where h is a local or a by-value
// or view parameter of the function holding a Shared<T>, and neither h nor c is
// ever assigned as a whole, passed by ref, the receiver of a ref method of
// the handle itself, or read by a lambda. h then holds the object for as
// long as c exists (c's scope lies inside h's), so c is lowered as h's
// own slot: the count is not raised for it nor dropped at its end. A
// copy taken from c (stored, passed by value, returned) counts as one
// taken from h. Only refCount() could tell.
fn markBorrows(ref lower.Lower L, int body) {
    var disq = util.IntMap.new();
    var own = util.IntMap.new();
    var lets = List<int>();
    if L.fs.inst >= 0 {
        for p in L.c.fiParams[L.fs.inst] { ref own.put(p, 1); }
    }
    scanBorrows(L, body, ref disq, ref own, ref lets, false);
    for v in lets {
        let s = L.c.nSym[v];
        let x = L.c.tr.b[v];
        if x < 0 || L.c.tr.kind[x] != ast.N_NAME || L.c.conv(x) >= 0 { continue; }
        let h = L.c.nSym[x];
        if h < 0 || disq.get(s) >= 0 || disq.get(h) >= 0 || own.get(h) < 0 { continue; }
        let t = L.c.syType[s];
        if t != L.c.syType[h] || !cstmt.isSharedType(L.c, t) { continue; }
        if L.c.syKind[h] != checker.S_VAR || L.c.syNarrowOf[h] >= 0 || L.c.syBinding[h] || L.c.syReduce[h] || L.c.syParElem[h] { continue; }
        if L.c.syIsParam[h] && L.c.syMode[h] == ast.M_REF { continue; }
        if L.c.syNarrowOf[s] >= 0 || L.c.syBinding[s] || L.c.syReduce[s] { continue; }
        ref L.fs.borrowLets.put(v, 1);
        ref L.fs.borrowSyms.put(s, 1);
    }
    swap(ref L.fs.borrowDisq, ref disq);
    swap(ref L.fs.borrowOwn, ref own);
}

// scanBorrows walks a function body for markBorrows and borrowMask: it
// rules out (disq) every local assigned as a whole, passed by ref, the
// receiver of a ref method of the handle itself or read by a lambda,
// records the body's lets (own, lets) and, with moves, also every local
// a return or a block's value may move out or a builtin is given (mem.take
// moves it out, mem.addr exposes its slot), and marks an unsafe block
// (disq key -2).
fn scanBorrows(view lower.Lower L, int body, ref util.IntMap disq, ref util.IntMap own, ref List<int> lets, bool moves) {
    var stack = List<int>();
    ref stack.push(body);
    while stack.len() > 0 {
        let n = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        if n < 0 || n >= L.c.nT.len() { continue; }
        let k = L.c.tr.kind[n];
        if k == ast.N_LAMBDA {
            borrowNames(L, n, ref disq);
            continue;
        }
        if k == ast.N_LET {
            if L.c.l1(n).len() == 0 && L.c.nSym[n] >= 0 {
                ref own.put(L.c.nSym[n], 1);
                ref lets.push(n);
            }
        } else if k == ast.N_ASSIGN {
            borrowDisq(L, L.c.tr.b[n], ref disq);
        } else if k == ast.N_REF {
            borrowDisq(L, L.c.tr.a[n], ref disq);
        } else if k == ast.N_CALL && L.c.tr.f[n] == 1 && L.c.l3(n).len() == 0 && L.c.nRecv.get(n) >= 0 {
            borrowDisq(L, L.c.nRecv.get(n), ref disq);
        } else if moves && (k == ast.N_RETURN || k == ast.N_BLOCK) {
            borrowDisq(L, L.c.tr.a[n], ref disq);
        } else if moves && k == ast.N_UNSAFE {
            ref disq.put(-2, 1);
        } else if moves && k == ast.N_CALL && L.c.nKind[n] == checker.CK_BUILTIN {
            // a builtin may take the place itself (mem.take, mem.addr, mem.forget)
            for a in L.c.l1(n) { borrowDisq(L, a, ref disq); }
        }
        let vs = checker.valueSlots(k);
        if vs & 16 == 0 { ref stack.push(L.c.tr.e.get(n)); }
        if vs & 8 == 0 { ref stack.push(L.c.tr.d.get(n)); }
        if vs & 4 == 0 { ref stack.push(L.c.tr.c[n]); }
        if vs & 2 == 0 { ref stack.push(L.c.tr.b[n]); }
        if vs & 1 == 0 { ref stack.push(L.c.tr.a[n]); }
        var i = 0;
        while i < L.c.tr.count2(n) {
            ref stack.push(L.c.tr.kid2(n, i));
            i += 1;
        }
        i = 0;
        while i < L.c.tr.count(n) {
            ref stack.push(L.c.tr.kid(n, i));
            i += 1;
        }
    }
}

// borrowMask is the by-value Shared<T> parameters function instance fi
// only borrows (#777 step two), as bits of the call's lowered values
// (self first): the body never assigns one as a whole, passes it by ref,
// makes it the receiver of a ref method of the handle, lets a lambda
// read it, returns it, makes it a block's value or gives it to a builtin
// (mem.take), and has no unsafe code. The caller keeps such an argument and drops it after the call
// (or lends its own local, lendable); the callee neither drops it nor
// moves it out, so a copy it takes (stored, passed on, returned) counts
// up as one taken from a local would. Functions some caller cannot know
// (virtual, overriding, extern, exported, variadic, async, unsafe) borrow
// nothing. Worked out once per instance, so every caller and the callee
// agree.
fn borrowMask(ref lower.Lower L, int fi) : int {
    if fi < 0 { return 0; }
    let have = L.paramBorrow.get(fi);
    if have >= 0 { return have; }
    let m = computeBorrowMask(L, fi);
    ref L.paramBorrow.put(fi, m);
    m
}

fn computeBorrowMask(view lower.Lower L, int fi) : int {
    if fi >= L.c.fiDecl.len() || !L.c.fiChecked[fi] { return 0; }
    let fd = L.c.fiDecl[fi];
    let fl = L.c.tr.f[fd];
    if fl & (ast.FN_EXTERNC | ast.FN_EXPORTC | ast.FN_VIRTUAL | ast.FN_VARIADIC | ast.FN_UNSAFE | ast.FN_ASYNC) != 0 { return 0; }
    let body = L.c.fiBody[fi];
    if body < 0 || L.c.tr.kind[body] == ast.N_UNSAFE { return 0; }
    var off = 0;
    if L.c.hasSelf(fd) {
        off = 1;
        // a method of a struct that extends another may override a virtual one
        let st = L.c.fiSelf[fi];
        if st < 0 || L.c.ty.kind[st] != types.T_STRUCT || L.c.ty.sBase[L.c.ty.info[st]] >= 0 { return 0; }
    }
    let ps = L.c.fiParams[fi];
    if ps.len() + off > 62 { return 0; }
    var cand = 0;
    var i = 0;
    while i < ps.len() {
        let s = ps[i];
        if L.c.fiPTypes[fi][2 * i] == ast.M_VALUE && cstmt.isSharedType(L.c, L.c.fiPTypes[fi][2 * i + 1]) && L.c.syType[s] == L.c.fiPTypes[fi][2 * i + 1] && L.c.syNarrowOf[s] < 0 && !L.c.syBinding[s] && !L.c.syReduce[s] && !L.c.syParElem[s] {
            cand = cand | (1 << (i + off));
        }
        i += 1;
    }
    if cand == 0 { return 0; }
    var disq = util.IntMap.new();
    var own = util.IntMap.new();
    var lets = List<int>();
    scanBorrows(L, body, ref disq, ref own, ref lets, true);
    if disq.get(-2) >= 0 { return 0; }
    i = 0;
    while i < ps.len() {
        if disq.get(ps[i]) >= 0 { cand = cand & ~(1 << (i + off)); }
        i += 1;
    }
    cand
}

// lendable reports whether argument e is a local of the function being
// lowered that may be lent to a parameter the callee only borrows: the
// conditions markBorrows asks of the handle a copy is lowered as, so
// nothing changes the local's slot while the call runs.
fn lendable(view lower.Lower L, int e, int t) : bool {
    if e < 0 || L.c.tr.kind[e] != ast.N_NAME || L.c.conv(e) >= 0 { return false; }
    let h = L.c.nSym[e];
    if h < 0 || L.fs.borrowOwn.get(h) < 0 || L.fs.borrowDisq.get(h) >= 0 { return false; }
    if L.c.syType[h] != t || L.c.syKind[h] != checker.S_VAR || L.c.syNarrowOf[h] >= 0 || L.c.syBinding[h] || L.c.syReduce[h] || L.c.syParElem[h] { return false; }
    if L.c.syIsParam[h] && L.c.syMode[h] == ast.M_REF { return false; }
    L.fs.locals.get(h) >= 0
}

// borrowDisq rules out the local place e names as a whole (unparenthesized).
fn borrowDisq(view lower.Lower L, int e0, ref util.IntMap disq) {
    var e = e0;
    while e >= 0 && L.c.tr.kind[e] == ast.N_PAREN { e = L.c.tr.a[e]; }
    if e >= 0 && L.c.tr.kind[e] == ast.N_NAME && L.c.nSym[e] >= 0 {
        var s = L.c.nSym[e];
        ref disq.put(s, 1);
        while s >= 0 && L.c.syNarrowOf[s] >= 0 {
            s = L.c.syNarrowOf[s];
            ref disq.put(s, 1);
        }
    }
}

// borrowNames rules out every local a lambda reads.
fn borrowNames(view lower.Lower L, int n0, ref util.IntMap disq) {
    var stack = List<int>();
    ref stack.push(n0);
    while stack.len() > 0 {
        let n = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        if n < 0 || n >= L.c.nT.len() { continue; }
        if L.c.tr.kind[n] == ast.N_NAME { borrowDisq(L, n, ref disq); }
        let vs = checker.valueSlots(L.c.tr.kind[n]);
        if vs & 16 == 0 { ref stack.push(L.c.tr.e.get(n)); }
        if vs & 8 == 0 { ref stack.push(L.c.tr.d.get(n)); }
        if vs & 4 == 0 { ref stack.push(L.c.tr.c[n]); }
        if vs & 2 == 0 { ref stack.push(L.c.tr.b[n]); }
        if vs & 1 == 0 { ref stack.push(L.c.tr.a[n]); }
        var i = 0;
        while i < L.c.tr.count2(n) {
            ref stack.push(L.c.tr.kid2(n, i));
            i += 1;
        }
        i = 0;
        while i < L.c.tr.count(n) {
            ref stack.push(L.c.tr.kid(n, i));
            i += 1;
        }
    }
}

// markGotos registers the goto marks of block b, whose scope is the
// innermost frame: the IR block each starts (#799). It returns what
// unmarkGotos takes to drop them again.
fn markGotos(ref lower.Lower L, int b) : int {
    let gt0 = L.fs.gtNames.len();
    var j = 0;
    while j < L.c.tr.count(b) {
        let s = L.c.tr.kid(b, j);
        if L.c.tr.kind[s] == ast.N_LABELED {
            ref L.fs.gtNames.push(L.c.tr.s[s]);
            ref L.fs.gtNodes.push(s);
            ref L.fs.gtBlocks.push(ref L.newBlock());
            ref L.fs.gtFrames.push(L.fs.frames.len() - 1);
        }
        j += 1;
    }
    gt0
}

fn unmarkGotos(ref lower.Lower L, int gt0) {
    ref L.fs.gtNames.truncate(gt0);
    ref L.fs.gtNodes.truncate(gt0);
    ref L.fs.gtBlocks.truncate(gt0);
    ref L.fs.gtFrames.truncate(gt0);
}

fn genBody(ref lower.Lower L, int body, int ret) {
    markBorrows(ref L, body);
    if L.c.tr.kind[body] == ast.N_BLOCK {
        let gt0 = markGotos(ref L, body);
        var i = 0;
        while i < L.c.tr.count(body) {
            stmt(ref L, L.c.tr.kid(body, i));
            i += 1;
        }
        unmarkGotos(ref L, gt0);
        let tail = L.c.tr.a[body];
        if tail >= 0 {
            returnExpr(ref L, tail);
            return;
        }
        if L.c.hasFlag(body, checker.NF_DIVERGES) {
            ref L.unreachable();
            return;
        }
        exitTo(ref L, 0);
        retDefault(ref L);
        return;
    }
    returnExpr(ref L, body);
}

// retDefault returns from a function that fell off its end (void, or
// void ! E which returns Ok).
fn retDefault(ref lower.Lower L) {
    if L.fs.b < 0 { return; }
    if L.fs.sret >= 0 {
        // zero = Ok for void ! E, null for T?
        let s = ref L.sizeOf(L.fs.ret);
        ref L.memzero(L.fs.sret, s);
    }
    let b = L.fs.b;
    let fi = L.fs.fi;
    L.m.funcs[fi].bKind[b] = ir.BLOCK_RET;
    L.m.funcs[fi].bPos[b] = L.fs.pos;
    if L.m.funcs[fi].ret != ir.VOID {
        let z = zeroScalar(ref L, L.m.funcs[fi].ret);
        ref L.m.funcs[fi].setControl(b, z);
    }
    L.fs.b = -1;
}

fn zeroScalar(ref lower.Lower L, int t) : int {
    if ir.isFloat(t) { return ref L.fconst(t, 0.0); }
    ref L.iconst(t, 0)
}

fn ret(ref lower.Lower L, int v) {
    if L.fs.b < 0 { return; }
    let b = L.fs.b;
    let fi = L.fs.fi;
    L.m.funcs[fi].bKind[b] = ir.BLOCK_RET;
    L.m.funcs[fi].bPos[b] = L.fs.pos;
    if v >= 0 && L.m.funcs[fi].ret != ir.VOID { ref L.m.funcs[fi].setControl(b, v); }
    L.fs.b = -1;
}

// returnExpr evaluates e as the function result and returns.
fn returnExpr(ref lower.Lower L, int e) {
    let t = L.c.finalType(e);
    if L.c.tyOf(e) == types.K_NEVER {
        let mk = stmtBegin(ref L);
        lexpr.discard(ref L, e);
        stmtEnd(ref L, mk, false);
        ref L.unreachable();
        return;
    }
    let rt = L.fs.ret;
    if rt == types.K_VOID || (t == types.K_VOID && L.fs.sret < 0) {
        let mk = stmtBegin(ref L);
        lexpr.discard(ref L, e);
        stmtEnd(ref L, mk, false);
        exitTo(ref L, 0);
        retDefault(ref L);
        return;
    }
    if L.fs.sret >= 0 {
        if t == types.K_VOID {
            // void ! E with a void tail
            let mk = stmtBegin(ref L);
            lexpr.discard(ref L, e);
            stmtEnd(ref L, mk, false);
            exitTo(ref L, 0);
            retDefault(ref L);
            return;
        }
        let mk = stmtBegin(ref L);
        L.fs.tail = unparenTail(L, e);
        lexpr.storeMoveLocal(ref L, L.fs.sret, e);
        L.fs.tail = -1;
        stmtEnd(ref L, mk, false);
        exitTo(ref L, 0);
        ret(ref L, -1);
        return;
    }
    let mk = stmtBegin(ref L);
    let v = lexpr.scalar(ref L, e);
    stmtEnd(ref L, mk, false);
    exitTo(ref L, 0);
    ret(ref L, v);
}

// ---------------------------------------------------------------- statements

fn stmt(ref lower.Lower L, int s) {
    ldebug.setPos(ref L, s);
    let k = L.c.tr.kind[s];
    if k == ast.N_LET {
        letStmt(ref L, s);
    } else if k == ast.N_ASSIGN {
        assignStmt(ref L, s);
    } else if k == ast.N_EXPRSTMT {
        exprStmt(ref L, L.c.tr.a[s]);
    } else if k == ast.N_RETURN {
        if L.c.tr.a[s] < 0 {
            exitTo(ref L, 0);
            retDefault(ref L);
            return;
        }
        returnExpr(ref L, L.c.tr.a[s]);
    } else if k == ast.N_LABELED {
        labeledStmt(ref L, s);
    } else if k == ast.N_GOTO {
        var g = L.fs.gtNames.len() - 1;
        while g >= 0 && L.fs.gtNames[g] != L.c.tr.s[s] { g -= 1; }
        if g >= 0 {
            exitTo(ref L, L.fs.gtFrames[g] + 1);
            ref L.jump(L.fs.gtBlocks[g]);
        }
    } else if (k == ast.N_BREAK || k == ast.N_CONTINUE) && L.c.tr.s[s] != "" {
        // break name / continue name: the frame of the labelled loop or block
        var li = L.fs.frames.len() - 1;
        while li >= 0 && L.fs.frames[li].label != L.c.tr.s[s] { li -= 1; }
        if li >= 0 {
            let target = if k == ast.N_BREAK { L.fs.frames[li].brk } else { L.fs.frames[li].cont };
            exitTo(ref L, li + 1);
            ref L.jump(target);
        }
    } else if k == ast.N_BREAK {
        let li = loopIndex(L);
        let target = L.fs.frames[li].brk;
        exitTo(ref L, li + 1);
        ref L.jump(target);
    } else if k == ast.N_CONTINUE {
        let li = loopIndex(L);
        let target = L.fs.frames[li].cont;
        exitTo(ref L, li + 1);
        ref L.jump(target);
    } else if k == ast.N_DEFER {
        let f = scopeFrame(L);
        ref L.fs.frames[f].aPtr.push(-1);
        ref L.fs.frames[f].aType.push(-1);
        ref L.fs.frames[f].aDefer.push(L.c.tr.a[s]);
    } else if k == ast.N_WHILE {
        whileStmt(ref L, s);
    } else if k == ast.N_FORRANGE || k == ast.N_FORIN {
        if L.c.tr.f[s] & ast.FOR_PARALLEL != 0 { parFor(ref L, s); } else { forStmt(ref L, s); }
    } else if k == ast.N_ASSERT {
    } else if cstmt.isStmtKind(k) {
    } else {
        // a bare expression in statement position
        exprStmt(ref L, s);
    }
}

fn loopIndex(view lower.Lower L) : int {
    var i = L.fs.frames.len() - 1;
    while i >= 0 {
        if L.fs.frames[i].kind == lower.FR_LOOP { return i; }
        i -= 1;
    }
    0
}

// localSlot allocates storage for a local symbol.
fn localSlot(ref lower.Lower L, int s) : int {
    let p = ref L.allocaT(L.c.syType[s]);
    ref L.fs.locals.put(s, p);
    ldebug.addVar(ref L, s, L.c.syType[s], p, false, 0);
    p
}

fn letStmt(ref lower.Lower L, int v) {
    let syms = L.c.l1(v);
    let x = L.c.tr.b[v];
    if syms.len() > 0 {
        let tup = L.c.finalType(x);
        let tmp = ref L.allocaT(tup);
        let mk = stmtBegin(ref L);
        lexpr.storeMove(ref L, tmp, x);
        stmtEnd(ref L, mk, false);
        var i = 0;
        while i < syms.len() {
            let s = syms[i];
            let off = ref L.tupleOffset(tup, i);
            let p = ref L.ptrAdd(tmp, off);
            ref L.fs.locals.put(s, p);
            ldebug.addVar(ref L, s, L.c.syType[s], p, true, 0);
            addDrop(ref L, p, L.c.syType[s]);
            i += 1;
        }
        return;
    }
    let s = L.c.nSym[v];
    if L.fs.borrowLets.get(v) >= 0 {
        // a handle copy that its source outlives: the source's own slot
        // (#777), no count up now and no drop at the end of the scope
        let p = lexpr.placePtr(ref L, x);
        ref L.fs.locals.put(s, p);
        ldebug.addVar(ref L, s, L.c.syType[s], p, true, 0);
        return;
    }
    let slot = localSlot(ref L, s);
    if x < 0 {
        zeroInit(ref L, slot, L.c.syType[s]);
        addDrop(ref L, slot, L.c.syType[s]);
        return;
    }
    let mk = stmtBegin(ref L);
    lexpr.storeMove(ref L, slot, x);
    stmtEnd(ref L, mk, false);
    addDrop(ref L, slot, L.c.syType[s]);
}

fn assignStmt(ref lower.Lower L, int v) {
    let lhs = L.c.tr.b[v];
    let rhs = L.c.tr.c[v];
    let lt = L.c.tyOf(lhs);
    let op = L.c.tr.a[v];
    let mk = stmtBegin(ref L);
    if op == 32 {
        if ref L.isAgg(lt) {
            argsBegin(ref L);
            let src = lexpr.ownedPtr(ref L, rhs);
            pendingArg(ref L, src, lt);
            let dst = lexpr.addrOf(ref L, lhs);
            argsEnd(ref L);
            replaceAt(ref L, dst, src, lt);
        } else {
            let val = lexpr.scalar(ref L, rhs);
            let dst = lexpr.addrOf(ref L, lhs);
            ref L.store(dst, val);
        }
        stmtEnd(ref L, mk, false);
        return;
    }
    let fi = L.c.nInst[v];
    if fi >= 0 {
        // an operator method for op=
        let dst = lexpr.addrOf(ref L, lhs);
        argsBegin(ref L);
        var recv = dst;
        if L.c.tr.c[L.c.fiDecl[fi]] == ast.M_VALUE {
            recv = lexpr.copyValue(ref L, dst, lt);
            pendingArg(ref L, recv, lt);
        }
        var args = List<int>();
        ref args.push(recv);
        ref args.push(lexpr.argVal(ref L, rhs, L.c.fiPTypes[fi][0], L.c.fiPTypes[fi][1]));
        argsEnd(ref L);
        let res = lcall.callFiVals(ref L, fi, args);
        if ref L.isAgg(lt) { replaceAt(ref L, dst, res.v, lt); } else { ref L.store(dst, res.v); }
        stmtEnd(ref L, mk, false);
        return;
    }
    let dst = lexpr.addrOf(ref L, lhs);
    let st = ref L.scalarOf(lt);
    let cur = ref L.load(st, dst);
    let r = lexpr.scalar(ref L, rhs);
    var res = lexpr.arith(ref L, cstmt.assignBaseOp(op), L.c.ty.underRanged(lt), cur, r, v);
    if L.c.ty.kind[lt] == types.T_RANGED { res = lexpr.rangedCheck(ref L, lt, res, L.c.ty.underRanged(lt)); }
    ref L.store(dst, res);
    stmtEnd(ref L, mk, false);
}

// replaceAt drops the value of type t at dst and moves the owned value at
// src there; a struct with virtual methods keeps its vtable.
fn replaceAt(ref lower.Lower L, int dst, int src, int t) {
    let s = ref L.sizeOf(t);
    if L.c.ty.kind[t] == types.T_STRUCT && L.c.ty.sPoly[L.c.ty.info[t]] {
        if ref L.c.needsDrop(t) { lcall.callGlue(ref L, "dropx", t, dst); }
        let curVt = ref L.load(ir.PTR, dst);
        let z = ref L.iconst(ir.PTR, 0);
        let isNull = icmp(ref L, ir.PRED_EQ, curVt, z);
        let srcVt = ref L.load(ir.PTR, src);
        let nextVt = ref L.emit3(ir.OP_SELECT, ir.PTR, isNull, srcVt, curVt);
        ref L.store(dst, nextVt);
        let d8 = ref L.ptrAdd(dst, 8);
        let s8 = ref L.ptrAdd(src, 8);
        ref L.memcpy(d8, s8, s - 8);
        forgetMoved(ref L, dst);
        return;
    }
    lexpr.dropAt(ref L, dst, t);
    ref L.memcpy(dst, src, s);
    forgetMoved(ref L, dst);
}

fn exprStmt(ref lower.Lower L, int e) {
    let k = L.c.tr.kind[e];
    if k == ast.N_IF {
        ifInto(ref L, e, -1);
        return;
    }
    if k == ast.N_MATCH {
        lcall.matchInto(ref L, e, -1);
        return;
    }
    if k == ast.N_BLOCK {
        blockInto(ref L, e, -1);
        return;
    }
    if k == ast.N_UNSAFE {
        L.fs.noUnwind += 1;
        blockInto(ref L, L.c.tr.a[e], -1);
        L.fs.noUnwind -= 1;
        return;
    }
    if k == ast.N_SPAWN {
        // an unbound task belongs to the enclosing scope
        let t = L.c.tyOf(e);
        let slot = ref L.allocaT(t);
        let mk = stmtBegin(ref L);
        lexpr.storeMove(ref L, slot, e);
        stmtEnd(ref L, mk, false);
        addDrop(ref L, slot, t);
        return;
    }
    let mk = stmtBegin(ref L);
    lexpr.discard(ref L, e);
    stmtEnd(ref L, mk, false);
}

// blockInto lowers a block; if dst >= 0 its tail value is moved there.
fn blockInto(ref lower.Lower L, int b, int dst) {
    let isTail = L.fs.tail == b;
    L.fs.tail = -1;
    pushFrame(ref L, lower.FR_SCOPE);
    let gt0 = markGotos(ref L, b);
    var i = 0;
    while i < L.c.tr.count(b) {
        stmt(ref L, L.c.tr.kid(b, i));
        i += 1;
    }
    unmarkGotos(ref L, gt0);
    let tail = L.c.tr.a[b];
    if tail >= 0 {
        if dst >= 0 && L.c.tyOf(tail) != types.K_NEVER && L.c.finalType(tail) != types.K_VOID {
            let mk = stmtBegin(ref L);
            if isTail { L.fs.tail = unparenTail(L, tail); }
            lexpr.storeMoveLocalIf(ref L, dst, tail, isTail);
            L.fs.tail = -1;
            stmtEnd(ref L, mk, false);
        } else {
            exprStmt(ref L, tail);
        }
    }
    let f = popFrame(ref L);
    if L.fs.b >= 0 { runActions(ref L, f); }
}

// branchInto stores the value of a match arm's or if branch's block in dst,
// applying the block's conversion.
fn branchInto(ref lower.Lower L, int b, int dst) {
    let wrap = lexpr.wrapConv(L, b);
    if dst >= 0 && wrap >= 0 && L.c.tr.kind[b] == ast.N_BLOCK && L.c.tyOf(b) != types.K_NEVER && ref L.isAgg(L.c.tyOf(b)) {
        // a block wrapped into a nullable or result: its tail moves into a
        // temporary as an unwrapped block's does into dst, and the
        // temporary moves into the wrapper (#570)
        let t = L.c.tyOf(b);
        let tmp = ref L.allocaT(t);
        blockInto(ref L, b, tmp);
        if L.fs.b >= 0 {
            let out = lexpr.convert(ref L, lower.lv(tmp, true, true), t, wrap);
            lexpr.moveInto(ref L, dst, out, wrap);
        }
        return;
    }
    if dst >= 0 && L.c.conv(b) >= 0 && L.c.conv(b) != L.c.tyOf(b) {
        lexpr.storeMove(ref L, dst, b);
        return;
    }
    blockInto(ref L, b, dst);
}

// unparenTail is e without the parentheses around it.
fn unparenTail(view lower.Lower L, int e) : int {
    var x = e;
    while L.c.tr.kind[x] == ast.N_PAREN && L.c.conv(x) < 0 { x = L.c.tr.a[x]; }
    x
}

fn ifInto(ref lower.Lower L, int v, int dst) {
    let isTail = L.fs.tail == v;
    L.fs.tail = -1;
    let mk = stmtBegin(ref L);
    let c = lexpr.scalar(ref L, L.c.tr.a[v]);
    stmtEnd(ref L, mk, false);
    let thenB = ref L.newBlock();
    let elseB = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(c, thenB, elseB);
    ref L.setBlock(thenB);
    if isTail { L.fs.tail = L.c.tr.b[v]; }
    branchInto(ref L, L.c.tr.b[v], dst);
    L.fs.tail = -1;
    ref L.jump(join);
    ref L.setBlock(elseB);
    let el = L.c.tr.c[v];
    if el >= 0 {
        if isTail { L.fs.tail = el; }
        if L.c.tr.kind[el] == ast.N_BLOCK { branchInto(ref L, el, dst); } else if L.c.tr.kind[el] == ast.N_IF { ifInto(ref L, el, dst); }
        L.fs.tail = -1;
    }
    ref L.jump(join);
    ref L.setBlock(join);
    if L.m.funcs[L.fs.fi].bPreds[join].len() == 0 {
        L.fs.b = -1;
        L.m.funcs[L.fs.fi].bKind[join] = ir.BLOCK_UNREACHABLE;
    }
}

// ---------------------------------------------------------------- loops

fn loopFrame(ref lower.Lower L, int brk, int cont) {
    pushFrame(ref L, lower.FR_LOOP);
    let n = L.fs.frames.len() - 1;
    L.fs.frames[n].brk = brk;
    L.fs.frames[n].cont = cont;
    // the label a labelled loop's statement left for it (#799)
    L.fs.frames[n].label = L.fs.nextLabel;
    L.fs.nextLabel = "";
}

// labeledStmt lowers name: before a statement (#799): a goto mark starts
// the block gotos to it jump to; a labelled loop names its loop frame; a
// labelled block gets a frame whose brk is the block after it.
fn labeledStmt(ref lower.Lower L, int s) {
    var g = L.fs.gtNodes.len() - 1;
    while g >= 0 && L.fs.gtNodes[g] != s { g -= 1; }
    if g >= 0 {
        ref L.jump(L.fs.gtBlocks[g]);
        ref L.setBlock(L.fs.gtBlocks[g]);
    }
    let inner = L.c.tr.a[s];
    if inner < 0 { return; }
    let k = L.c.tr.kind[inner];
    if k == ast.N_WHILE || k == ast.N_FORRANGE || k == ast.N_FORIN {
        L.fs.nextLabel = L.c.tr.s[s];
        stmt(ref L, inner);
        L.fs.nextLabel = "";
        return;
    }
    let exit = ref L.newBlock();
    pushFrame(ref L, lower.FR_LABEL);
    let n = L.fs.frames.len() - 1;
    L.fs.frames[n].brk = exit;
    L.fs.frames[n].label = L.c.tr.s[s];
    blockInto(ref L, inner, -1);
    popFrame(ref L);
    ref L.jump(exit);
    ref L.setBlock(exit);
    if L.m.funcs[L.fs.fi].bPreds[exit].len() == 0 { L.fs.b = -1; }
}

fn whileStmt(ref lower.Lower L, int v) {
    let head = ref L.newBlock();
    let body = ref L.newBlock();
    let cont = ref L.newBlock();
    let exit = ref L.newBlock();
    ref L.jump(head);
    ref L.setBlock(head);
    let cond = L.c.tr.a[v];
    if L.c.tr.kind[cond] == ast.N_BOOL && L.c.tr.a[cond] == 1 {
        ref L.jump(body);
    } else {
        let mk = stmtBegin(ref L);
        let c = lexpr.scalar(ref L, cond);
        stmtEnd(ref L, mk, false);
        ref L.branch(c, body, exit);
    }
    ref L.setBlock(body);
    loopFrame(ref L, exit, cont);
    blockInto(ref L, L.c.tr.b[v], -1);
    ref L.jump(cont);
    popFrame(ref L);
    ref L.setBlock(cont);
    ldebug.setPos(ref L, v);
    ref L.jump(head);
    ref L.setBlock(exit);
    if L.m.funcs[L.fs.fi].bPreds[exit].len() == 0 { L.fs.b = -1; }
}

fn icmp(ref lower.Lower L, int p, int a, int b) : int {
    let v = ref L.emit2(ir.OP_ICMP, ir.I1, a, b);
    ref L.setAux(v, p);
    v
}

fn fcmp(ref lower.Lower L, int p, int a, int b) : int {
    let v = ref L.emit2(ir.OP_FCMP, ir.I1, a, b);
    ref L.setAux(v, p);
    v
}

fn add64(ref lower.Lower L, int a, int n) : int {
    let c = ref L.i64(n);
    ref L.emit2(ir.OP_ADD, ir.I64, a, c)
}

// incr adds 1 to the i64 variable at p.
fn incr(ref lower.Lower L, int p) {
    let cur = ref L.load(ir.I64, p);
    let n = add64(ref L, cur, 1);
    ref L.store(p, n);
}

fn forBody(view lower.Lower L, int v) : int { if L.c.tr.kind[v] == ast.N_FORRANGE { L.c.tr.c[v] } else { L.c.tr.b[v] } }

// forColl evaluates a for loop's collection, keeping a temporary alive for
// the whole loop, and returns a pointer to it.
fn forColl(ref lower.Lower L, int x) : int {
    let mk = stmtBegin(ref L);
    let lv = lexpr.expr(ref L, x);
    var coll = -1;
    if lv.owned {
        coll = lv.v;
        addDrop(ref L, coll, L.c.finalType(x));
    } else if L.c.viewCopy.get(x) >= 0 {
        // the body may free the list through another Shared handle to its
        // object: the loop runs over a copy (#785)
        let t = L.c.finalType(x);
        let bad = lexpr.noCopyType(L, t, 0);
        if bad >= 0 { ref L.c.errf(x, "the loop over {cstmt.pathName(L.c, x)} must run over a copy (its body could free it through another Shared handle to its object), but a {L.c.typeStr(bad)} defines drop but not clone"); }
        coll = lexpr.copyValue(ref L, lv.v, t);
        addDrop(ref L, coll, t);
    } else {
        coll = lexpr.placeOfLval(ref L, lv, L.c.finalType(x));
    }
    // the collection may point into temporaries of its expression (a Slice
    // of a list f() returned), so they live until the loop ends
    stmtEnd(ref L, mk, true);
    coll
}

fn call1(ref lower.Lower L, int fi, int a) : int {
    var args = List<int>();
    ref args.push(a);
    lcall.callFiVals(ref L, fi, args).v
}

fn call2(ref lower.Lower L, int fi, int a, int b) : int {
    var args = List<int>();
    ref args.push(a);
    ref args.push(b);
    lcall.callFiVals(ref L, fi, args).v
}

fn forStmt(ref lower.Lower L, int v) {
    let how = L.c.nKind[v];
    let itSym = L.c.nSym[v];
    let idxSym = L.c.nSym2.get(v);
    let elem = L.c.nRef[v];
    pushFrame(ref L, lower.FR_SCOPE);
    let body = ref L.newBlock();
    let cont = ref L.newBlock();
    let exit = ref L.newBlock();
    if how == cstmt.HOW_RANGE {
        let et = elem;
        let st = ref L.scalarOf(et);
        let mk = stmtBegin(ref L);
        let lo = lexpr.scalar(ref L, L.c.tr.a[v]);
        let hi = lexpr.scalar(ref L, L.c.tr.b[v]);
        stmtEnd(ref L, mk, false);
        let ivar = ref L.alloca(ir.size(st), ir.size(st));
        ref L.fs.locals.put(itSym, ivar);
        ldebug.addVar(ref L, itSym, et, ivar, false, 0);
        ref L.store(ivar, lo);
        let signed = L.c.ty.isSigned(et);
        let lt = if signed { ir.PRED_SLT } else { ir.PRED_ULT };
        let le = if signed { ir.PRED_SLE } else { ir.PRED_ULE };
        var idxVar = -1;
        if idxSym >= 0 {
            idxVar = ref L.alloca(8, 8);
            ref L.fs.locals.put(idxSym, idxVar);
            ldebug.addVar(ref L, idxSym, types.K_I64, idxVar, false, 0);
            let z = ref L.i64(0);
            ref L.store(idxVar, z);
        }
        if L.c.tr.d.get(v) != 1 {
            let head = ref L.newBlock();
            ref L.jump(head);
            ref L.setBlock(head);
            let cur = ref L.load(st, ivar);
            let c = icmp(ref L, lt, cur, hi);
            ref L.branch(c, body, exit);
            // cont increments then goes back to head
            ref L.setBlock(body);
            loopFrame(ref L, exit, cont);
            blockInto(ref L, forBody(L, v), -1);
            ref L.jump(cont);
            popFrame(ref L);
            ref L.setBlock(cont);
            ldebug.setPos(ref L, v);
            let c2 = ref L.load(st, ivar);
            let one = ref L.iconst(st, 1);
            let nx = ref L.emit2(ir.OP_ADD, st, c2, one);
            ref L.store(ivar, nx);
            if idxVar >= 0 { incr(ref L, idxVar); }
            ref L.jump(head);
        } else {
            let c = icmp(ref L, le, lo, hi);
            ref L.branch(c, body, exit);
            ref L.setBlock(body);
            loopFrame(ref L, exit, cont);
            blockInto(ref L, forBody(L, v), -1);
            ref L.jump(cont);
            popFrame(ref L);
            ref L.setBlock(cont);
            ldebug.setPos(ref L, v);
            let c2 = ref L.load(st, ivar);
            let next = ref L.newBlock();
            let eq = icmp(ref L, ir.PRED_EQ, c2, hi);
            ref L.branch(eq, exit, next);
            ref L.setBlock(next);
            let one = ref L.iconst(st, 1);
            let nx = ref L.emit2(ir.OP_ADD, st, c2, one);
            ref L.store(ivar, nx);
            if idxVar >= 0 { incr(ref L, idxVar); }
            ref L.jump(body);
        }
    } else if how == cstmt.HOW_ARRAY || how == cstmt.HOW_INDEX {
        let x = L.c.tr.a[v];
        let coll = forColl(ref L, x);
        var n = -1;
        if how == cstmt.HOW_ARRAY {
            n = ref L.i64(L.c.ty.n[L.c.tyOf(x)]);
        } else {
            let lenFi = L.c.nInst[v];
            n = call1(ref L, lenFi, lexpr.recvFromPtr(ref L, lenFi, coll));
        }
        let ivar = ref L.alloca(8, 8);
        let z = ref L.i64(0);
        ref L.store(ivar, z);
        if idxSym >= 0 {
            ref L.fs.locals.put(idxSym, ivar);
            ldebug.addVar(ref L, idxSym, types.K_I64, ivar, false, 0);
        }
        let head = ref L.newBlock();
        ref L.jump(head);
        ref L.setBlock(head);
        let i = ref L.load(ir.I64, ivar);
        let c = icmp(ref L, ir.PRED_SLT, i, n);
        ref L.branch(c, body, exit);
        ref L.setBlock(body);
        let i2 = ref L.load(ir.I64, ivar);
        var ep = -1;
        if how == cstmt.HOW_ARRAY {
            let es = ref L.sizeOf(elem);
            let esv = ref L.i64(es);
            let off = ref L.emit2(ir.OP_MUL, ir.I64, i2, esv);
            ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, coll, off);
        } else {
            let slotFi = L.c.nInst2.get(v);
            ep = call2(ref L, slotFi, lexpr.recvFromPtr(ref L, slotFi, coll), i2);
        }
        ref L.fs.bind.put(itSym, ep);
        ldebug.addVar(ref L, itSym, elem, ep, true, 0);
        loopFrame(ref L, exit, cont);
        blockInto(ref L, forBody(L, v), -1);
        ref L.jump(cont);
        popFrame(ref L);
        ref L.setBlock(cont);
        ldebug.setPos(ref L, v);
        incr(ref L, ivar);
        ref L.jump(head);
    } else if how == cstmt.HOW_ITER || how == cstmt.HOW_ITER2 {
        let x = L.c.tr.a[v];
        let nl = L.c.l3(v);
        let nextFi = nl[0];
        let iterFn = if nl.len() > 1 { nl[1] } else { -1 };
        var itT = L.c.tyOf(x);
        if iterFn >= 0 { itT = L.c.fiRet[iterFn]; }
        let inPlace = iterFn < 0 && L.c.hasFlag(v, checker.NF_INPLACE);
        let itSlot = if inPlace { lexpr.addrOf(ref L, x) } else { ref L.allocaT(itT) };
        // the iterator may point into temporaries of its expression, so they
        // are dropped when the loop ends, after the iterator
        let mk = stmtBegin(ref L);
        if iterFn >= 0 {
            var args = List<int>();
            ref args.push(lexpr.argVal(ref L, x, L.c.tr.c[L.c.fiDecl[iterFn]], L.c.fiSelf[iterFn]));
            let r = lcall.callFiVals(ref L, iterFn, args);
            lexpr.moveInto(ref L, itSlot, r, itT);
        } else if !inPlace {
            lexpr.storeMove(ref L, itSlot, x);
        }
        stmtEnd(ref L, mk, true);
        if !inPlace { addDrop(ref L, itSlot, itT); }
        let head = ref L.newBlock();
        ref L.jump(head);
        ref L.setBlock(head);
        let nt = L.c.fiRet[nextFi];
        var nargs = List<int>();
        ref nargs.push(itSlot);
        let nx = lcall.callFiVals(ref L, nextFi, nargs);
        let has = nullHas(ref L, nx.v, nt);
        ref L.branch(has, body, exit);
        ref L.setBlock(body);
        loopFrame(ref L, exit, cont);
        pushFrame(ref L, lower.FR_SCOPE);
        let elemP = nx.v;
        if how == cstmt.HOW_ITER2 {
            let tup = elem;
            let o0 = ref L.tupleOffset(tup, 0);
            let p0 = ref L.ptrAdd(elemP, o0);
            let o1 = ref L.tupleOffset(tup, 1);
            let p1 = ref L.ptrAdd(elemP, o1);
            ref L.fs.locals.put(idxSym, p0);
            ref L.fs.locals.put(itSym, p1);
            ldebug.addVar(ref L, idxSym, L.c.ty.listAt(tup, 0), p0, true, 0);
            ldebug.addVar(ref L, itSym, L.c.ty.listAt(tup, 1), p1, true, 0);
            addDrop(ref L, p0, L.c.ty.listAt(tup, 0));
            addDrop(ref L, p1, L.c.ty.listAt(tup, 1));
        } else {
            ref L.fs.locals.put(itSym, elemP);
            ldebug.addVar(ref L, itSym, elem, elemP, true, 0);
            addDrop(ref L, elemP, elem);
        }
        blockInto(ref L, forBody(L, v), -1);
        let inner = popFrame(ref L);
        if L.fs.b >= 0 { runActions(ref L, inner); }
        ref L.jump(cont);
        popFrame(ref L);
        ref L.setBlock(cont);
        ldebug.setPos(ref L, v);
        ref L.jump(head);
    }
    ref L.setBlock(exit);
    if L.m.funcs[L.fs.fi].bPreds[exit].len() == 0 { L.fs.b = -1; }
    let f = popFrame(ref L);
    if L.fs.b >= 0 { runActions(ref L, f); }
}

fn nullableHasOff(ref lower.Lower L, int t) : int { ref L.sizeOf(L.c.ty.elem[t]) }

// nullHas loads whether the nullable at p holds a value.
fn nullHas(ref lower.Lower L, int p, int t) : int {
    if L.c.nicheNullable(t) {
        let ld = ref L.load(ir.PTR, p);
        let z = ref L.iconst(ir.PTR, 0);
        return icmp(ref L, ir.PRED_NE, ld, z);
    }
    let off = nullableHasOff(ref L, t);
    let fp = ref L.ptrAdd(p, off);
    ref L.load(ir.I1, fp)
}

// nullMarkSome records that the nullable at p, whose value was just
// stored, holds it.
fn nullMarkSome(ref lower.Lower L, int p, int t) {
    if L.c.strNullable(t) {
        // a present str? needs a non-null data pointer; a str from zeroed
        // memory that unsafe code made (mem.allocZeroed, mem.take) is ""
        let d = ref L.load(ir.PTR, p);
        let z = ref L.iconst(ir.PTR, 0);
        let isZ = icmp(ref L, ir.PRED_EQ, d, z);
        let e = ref L.globalAddr(ref L.strData(""));
        ref L.store(p, ref L.emit3(ir.OP_SELECT, ir.PTR, isZ, e, d));
        return;
    }
    if L.c.nicheNullable(t) { return; }
    let off = nullableHasOff(ref L, t);
    let fp = ref L.ptrAdd(p, off);
    let one = ref L.iconst(ir.I1, 1);
    ref L.store(fp, one);
}

// zeroInit gives the t at p the value of a declaration without an
// initializer: all zero bytes, but every str in it (in fields, tuples,
// arrays and an enum's first variant, not behind a T?) is "", pointing at
// the empty literal. A live str never has a null data pointer, so str? is
// one str with null as the all-zero value (checker.nicheNullable).
fn zeroInit(ref lower.Lower L, int p, int t) {
    let s = ref L.sizeOf(t);
    ref L.memzero(p, s);
    if hasInlineStr(ref L, t, 0) { emptyStrs(ref L, p, t); }
}

// hasInlineStr reports whether a t holds a str in its own bytes.
fn hasInlineStr(ref lower.Lower L, int t, int depth) : bool {
    if t < 0 || depth > 64 { return false; }
    if t == types.K_STR { return true; }
    let k = L.c.ty.kind[t];
    if k == types.T_RANGED || k == types.T_DISTINCT || k == types.T_ARRAY { return hasInlineStr(ref L, L.c.ty.elem[t], depth + 1); }
    if k == types.T_TUPLE {
        let es = L.c.ty.listOf(t);
        for e in es { if hasInlineStr(ref L, e, depth + 1) { return true; } }
        return false;
    }
    if k == types.T_STRUCT {
        ref L.c.resolveStruct(t);
        let fs = L.c.ty.structFields(t);
        for f in fs { if hasInlineStr(ref L, L.c.ty.fType[f], depth + 1) { return true; } }
        return false;
    }
    if k == types.T_ENUM {
        let vr = firstVariant(ref L, t);
        if vr < 0 { return false; }
        let fs = L.c.ty.vFields[vr];
        for f in fs { if hasInlineStr(ref L, L.c.ty.fType[f], depth + 1) { return true; } }
    }
    false
}

// firstVariant is the variant of a payload enum whose tag is 0, which
// zeroed memory holds, or -1.
fn firstVariant(ref lower.Lower L, int t) : int {
    ref L.c.resolveEnum(t);
    if !L.c.ty.hasPayload(t) { return -1; }
    let vs = L.c.ty.enumVariants(t);
    for vr in vs { if L.c.ty.vIndex[vr] == 0 { return vr; } }
    -1
}

// emptyStrs points every str inline in the zeroed t at p at "".
fn emptyStrs(ref lower.Lower L, int p, int t) {
    if !hasInlineStr(ref L, t, 0) { return; }
    if t == types.K_STR {
        ref L.store(p, ref L.globalAddr(ref L.strData("")));
        return;
    }
    let k = L.c.ty.kind[t];
    if k == types.T_RANGED || k == types.T_DISTINCT {
        emptyStrs(ref L, p, L.c.ty.elem[t]);
    } else if k == types.T_TUPLE {
        var i = 0;
        let es = L.c.ty.listOf(t);
        for e in es {
            let off = ref L.tupleOffset(t, i);
            emptyStrs(ref L, ref L.ptrAdd(p, off), e);
            i += 1;
        }
    } else if k == types.T_STRUCT {
        let fs = L.c.ty.structFields(t);
        for f in fs {
            let off = ref L.fieldOffset(t, f);
            emptyStrs(ref L, ref L.ptrAdd(p, off), L.c.ty.fType[f]);
        }
    } else if k == types.T_ENUM {
        let vr = firstVariant(ref L, t);
        let fs = L.c.ty.vFields[vr];
        var i = 0;
        for f in fs {
            let off = ref L.variantFieldOffset(vr, i);
            emptyStrs(ref L, ref L.ptrAdd(p, off), L.c.ty.fType[f]);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let n = L.c.ty.n[t];
        let es = ref L.sizeOf(el);
        if n <= 8 {
            var i = 0;
            while i < n {
                emptyStrs(ref L, ref L.ptrAdd(p, i * es), el);
                i += 1;
            }
            return;
        }
        let iv = lserde.countStart(ref L, ref L.i64(n));
        let head = L.out1;
        let i = ref L.load(ir.I64, iv);
        let off = ref L.emit2(ir.OP_MUL, ir.I64, i, ref L.i64(es));
        emptyStrs(ref L, ref L.emit2(ir.OP_PTRADD, ir.PTR, p, off), el);
        lserde.countEnd(ref L, iv, i, head);
    }
}

// ---------------------------------------------------------------- parallel for

// forIters lists a for node's iterator nodes: the node itself, then its
// further N_FORITER nodes.
fn forIters(view lower.Lower L, int v) : List<int> {
    var out = List<int>();
    ref out.push(v);
    var i = 0;
    while i < L.c.tr.count(v) {
        ref out.push(L.c.tr.kid(v, i));
        i += 1;
    }
    out
}

fn reduceClauses(view lower.Lower L, int v) : List<int> {
    var out = List<int>();
    var i = 0;
    while i < L.c.tr.count2(v) {
        let r = L.c.tr.kid2(v, i);
        if L.c.tr.kind[r] == ast.N_REDUCE { ref out.push(r); }
        i += 1;
    }
    out
}

fn parOption(view lower.Lower L, int v, view str name) : int {
    var i = 0;
    while i < L.c.tr.count2(v) {
        let r = L.c.tr.kid2(v, i);
        if L.c.tr.kind[r] == ast.N_FIELDINIT && L.c.tr.s[r] == name { return r; }
        i += 1;
    }
    -1
}

fn envAt(ref lower.Lower L, int env, int off) : int { ref L.ptrAdd(env, off) }

fn parFor(ref lower.Lower L, int v) {
    let ctx = L.c.nRef3.get(v);
    let caps = sortedSyms(L.c.cxCaptures[ctx]);
    let iters = forIters(L, v);
    let twoD = iters.len() == 2;
    let how = L.c.nKind[v];
    let reduce = reduceClauses(L, v);
    let tile = parOption(L, v, "tile");
    let tileW = if tile >= 0 { L.c.nRef[tile] } else { 0 };
    let tileH = if tile >= 0 { L.c.nRef2.get(tile) } else { 0 };
    let chunkOpt = parOption(L, v, "chunk");
    L.labelN += 1;
    // env layout: [caps ptrs...][lo0][lo1][coll][red ptr, init]...
    var off = 8 * caps.len();
    let lo0Off = off;
    let lo1Off = off + 8;
    let collOff = off + 16;
    off += 24;
    var redPtr = List<int>();
    var redInit = List<int>();
    for r in reduce {
        let s = ref L.sizeOf(L.c.syType[L.c.nSym[r]]);
        let a = L.out1;
        ref redPtr.push(off);
        off += 8;
        off = types.alignUp(off, a);
        ref redInit.push(off);
        off += s;
    }
    let envSize = types.alignUp(off, 8);

    // ---- job function: (env, lo, hi, job) or (env, x0, x1, y0, y1, job)
    var params = List<int>();
    ref params.push(ir.PTR);
    ref params.push(ir.I64);
    ref params.push(ir.I64);
    ref params.push(ir.I64);
    if twoD {
        ref params.push(ir.I64);
        ref params.push(ir.I64);
    }
    let jname = ref L.unique("par.job");
    let jf = ref L.newFunc(jname, params, ir.VOID);
    var fs = lower.newLfn(jf, L.m.funcs[jf].entry(), L.m.funcs[jf].paramValues.len());
    fs.ctx = ctx;
    fs.ret = types.K_VOID;
    fs.env = L.m.funcs[jf].paramValues[0];
    ref L.enterFn(fs);
    let env = L.paramValue(0);
    pushFrame(ref L, lower.FR_FN);
    var i = 0;
    while i < caps.len() {
        let p = envAt(ref L, env, 8 * i);
        let ld = ref L.load(ir.PTR, p);
        ref L.fs.locals.put(caps[i], ld);
        i += 1;
    }
    // per-job reduce accumulators
    var accs = List<int>();
    i = 0;
    while i < reduce.len() {
        let r = reduce[i];
        let inner = L.c.nSym2.get(r);
        let acc = ref L.allocaT(L.c.syType[L.c.nSym[r]]);
        ref L.fs.locals.put(inner, acc);
        let ip = envAt(ref L, env, redInit[i]);
        reduceIdentity(ref L, r, acc, ip);
        ref accs.push(acc);
        i += 1;
    }
    let body = ref L.newBlock();
    let cont = ref L.newBlock();
    let exit = ref L.newBlock();
    let elem = L.c.nRef[v];
    if twoD {
        let x0 = L.paramValue(1);
        let x1 = L.paramValue(2);
        let y0 = L.paramValue(3);
        let y1 = L.paramValue(4);
        let xv = ref L.alloca(8, 8);
        let yv = ref L.alloca(8, 8);
        ref L.store(yv, y0);
        let yHead = ref L.newBlock();
        let xInit = ref L.newBlock();
        let xHead = ref L.newBlock();
        let yNext = ref L.newBlock();
        ref L.jump(yHead);
        ref L.setBlock(yHead);
        let yc = ref L.load(ir.I64, yv);
        let c1 = icmp(ref L, ir.PRED_SLT, yc, y1);
        ref L.branch(c1, xInit, exit);
        ref L.setBlock(xInit);
        ref L.store(xv, x0);
        ref L.jump(xHead);
        ref L.setBlock(xHead);
        let xc = ref L.load(ir.I64, xv);
        let c2 = icmp(ref L, ir.PRED_SLT, xc, x1);
        ref L.branch(c2, body, yNext);
        ref L.setBlock(body);
        let p0 = envAt(ref L, env, lo0Off);
        let lo0 = ref L.load(ir.I64, p0);
        let p1 = envAt(ref L, env, lo1Off);
        let lo1 = ref L.load(ir.I64, p1);
        let xl = ref L.load(ir.I64, xv);
        let sx = ref L.emit2(ir.OP_ADD, ir.I64, lo0, xl);
        bindRangeVar(ref L, L.c.nSym[iters[0]], elem, sx);
        let yl = ref L.load(ir.I64, yv);
        let sy = ref L.emit2(ir.OP_ADD, ir.I64, lo1, yl);
        bindRangeVar(ref L, L.c.nSym[iters[1]], L.c.nRef2.get(v), sy);
        loopFrame(ref L, exit, cont);
        blockInto(ref L, forBody(L, v), -1);
        ref L.jump(cont);
        popFrame(ref L);
        ref L.setBlock(cont);
        incr(ref L, xv);
        ref L.jump(xHead);
        ref L.setBlock(yNext);
        incr(ref L, yv);
        ref L.jump(yHead);
    } else {
        let lo = L.paramValue(1);
        let hi = L.paramValue(2);
        let iv = ref L.alloca(8, 8);
        ref L.store(iv, lo);
        let head = ref L.newBlock();
        ref L.jump(head);
        ref L.setBlock(head);
        let ic = ref L.load(ir.I64, iv);
        let c = icmp(ref L, ir.PRED_SLT, ic, hi);
        ref L.branch(c, body, exit);
        ref L.setBlock(body);
        let ii = ref L.load(ir.I64, iv);
        if how == cstmt.HOW_RANGE {
            let p0 = envAt(ref L, env, lo0Off);
            let lo0 = ref L.load(ir.I64, p0);
            let s = ref L.emit2(ir.OP_ADD, ir.I64, lo0, ii);
            bindRangeVar(ref L, L.c.nSym[v], elem, s);
        } else if how == cstmt.HOW_ARRAY {
            let cp = envAt(ref L, env, collOff);
            let coll = ref L.load(ir.PTR, cp);
            let es = ref L.sizeOf(elem);
            let esv = ref L.i64(es);
            let o = ref L.emit2(ir.OP_MUL, ir.I64, ii, esv);
            let ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, coll, o);
            ref L.fs.bind.put(L.c.nSym[v], ep);
        } else if how == cstmt.HOW_INDEX {
            let cp = envAt(ref L, env, collOff);
            let coll = ref L.load(ir.PTR, cp);
            let slotFi = L.c.nInst2.get(v);
            let ep = call2(ref L, slotFi, lexpr.recvFromPtr(ref L, slotFi, coll), ii);
            ref L.fs.bind.put(L.c.nSym[v], ep);
        }
        loopFrame(ref L, exit, cont);
        blockInto(ref L, forBody(L, v), -1);
        ref L.jump(cont);
        popFrame(ref L);
        ref L.setBlock(cont);
        incr(ref L, iv);
        ref L.jump(head);
    }
    ref L.setBlock(exit);
    let job = L.paramValue(L.m.funcs[jf].paramValues.len() - 1);
    i = 0;
    while i < reduce.len() {
        let s = ref L.sizeOf(L.c.syType[L.c.nSym[reduce[i]]]);
        let ap = envAt(ref L, env, redPtr[i]);
        let arr = ref L.load(ir.PTR, ap);
        let sv = ref L.i64(s);
        let o = ref L.emit2(ir.OP_MUL, ir.I64, job, sv);
        let dst = ref L.emit2(ir.OP_PTRADD, ir.PTR, arr, o);
        ref L.memcpy(dst, accs[i], s);
        i += 1;
    }
    exitTo(ref L, 0);
    ret(ref L, -1);
    popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();

    // ---- call site
    for r in reduce {
        let rs = L.c.nSym[r];
        let slot = localSlot(ref L, rs);
        addDrop(ref L, slot, L.c.syType[rs]);
    }
    pushFrame(ref L, lower.FR_SCOPE);
    let envP = ref L.alloca(envSize, 8);
    i = 0;
    while i < caps.len() {
        let p = envAt(ref L, envP, 8 * i);
        let a = lexpr.symAddr(ref L, caps[i]);
        ref L.store(p, a);
        i += 1;
    }
    let pl0 = envAt(ref L, envP, lo0Off);
    let z0 = ref L.i64(0);
    ref L.store(pl0, z0);
    let pl1 = envAt(ref L, envP, lo1Off);
    let z1 = ref L.i64(0);
    ref L.store(pl1, z1);
    var n1 = -1;
    var n2 = -1;
    i = 0;
    while i < iters.len() {
        let it = iters[i];
        var n = -1;
        if how == cstmt.HOW_RANGE {
            let mk = stmtBegin(ref L);
            let symT = L.c.syType[L.c.nSym[it]];
            let lox = if i == 0 { L.c.tr.a[v] } else { L.c.tr.a[L.c.tr.a[it]] };
            let hix = if i == 0 { L.c.tr.b[v] } else { L.c.tr.b[L.c.tr.a[it]] };
            let incl = if i == 0 { L.c.tr.d.get(v) == 1 } else { L.c.tr.c[L.c.tr.a[it]] == 1 };
            let a = toI64(ref L, lexpr.scalar(ref L, lox), symT);
            let b = toI64(ref L, lexpr.scalar(ref L, hix), symT);
            let lp = envAt(ref L, envP, if i == 0 { lo0Off } else { lo1Off });
            ref L.store(lp, a);
            var d = ref L.emit2(ir.OP_SUB, ir.I64, b, a);
            if incl { d = add64(ref L, d, 1); }
            let zz = ref L.i64(0);
            let neg = icmp(ref L, ir.PRED_SLT, d, zz);
            let z2 = ref L.i64(0);
            n = ref L.emit3(ir.OP_SELECT, ir.I64, neg, z2, d);
            stmtEnd(ref L, mk, false);
        } else if how == cstmt.HOW_ARRAY {
            let x = if i == 0 { L.c.tr.a[v] } else { L.c.tr.a[it] };
            let coll = forColl(ref L, x);
            let cp = envAt(ref L, envP, collOff);
            ref L.store(cp, coll);
            n = ref L.i64(L.c.ty.n[L.c.tyOf(x)]);
        } else if how == cstmt.HOW_INDEX {
            let x = if i == 0 { L.c.tr.a[v] } else { L.c.tr.a[it] };
            let coll = forColl(ref L, x);
            let cp = envAt(ref L, envP, collOff);
            ref L.store(cp, coll);
            let lenFi = L.c.nInst[v];
            n = call1(ref L, lenFi, lexpr.recvFromPtr(ref L, lenFi, coll));
        }
        if i == 0 { n1 = n; } else { n2 = n; }
        i += 1;
    }
    var chunk = ref L.i64(0);
    if chunkOpt >= 0 {
        let mk = stmtBegin(ref L);
        chunk = lexpr.scalar(ref L, L.c.tr.a[chunkOpt]);
        stmtEnd(ref L, mk, false);
    }
    var nj = -1;
    if twoD {
        var args = List<int>();
        ref args.push(n1);
        ref args.push(n2);
        ref args.push(ref L.i64(tileW));
        ref args.push(ref L.i64(tileH));
        nj = lcall.callFiVals(ref L, ref L.std("parJobs2"), args).v;
    } else {
        nj = call2(ref L, ref L.std("parJobs"), n1, chunk);
    }
    let malloc = lcall.heapFn(ref L, "malloc");
    let free = lcall.heapFn(ref L, "free");
    var arrs = List<int>();
    i = 0;
    while i < reduce.len() {
        let r = reduce[i];
        let s = ref L.sizeOf(L.c.syType[L.c.nSym[r]]);
        let nj1 = add64(ref L, nj, 1);
        let sv = ref L.i64(s);
        let bytes = ref L.emit2(ir.OP_MUL, ir.I64, nj1, sv);
        var margs = List<int>();
        ref margs.push(bytes);
        let arr = lcall.heapCall(ref L, malloc, margs);
        let ap = envAt(ref L, envP, redPtr[i]);
        ref L.store(ap, arr);
        let mk = stmtBegin(ref L);
        let ip = envAt(ref L, envP, redInit[i]);
        lexpr.storeMove(ref L, ip, L.c.tr.b[r]);
        stmtEnd(ref L, mk, false);
        ref arrs.push(arr);
        i += 1;
    }
    // closure {job, env}
    let clo = ref L.alloca(16, 8);
    let fa = ref L.emit0(ir.OP_FUNCADDR, ir.PTR);
    ref L.setSym(fa, L.m.funcs[jf].name);
    ref L.store(clo, fa);
    let c8 = ref L.ptrAdd(clo, 8);
    ref L.store(c8, envP);
    if twoD {
        var args = List<int>();
        ref args.push(n1);
        ref args.push(n2);
        ref args.push(ref L.i64(tileW));
        ref args.push(ref L.i64(tileH));
        ref args.push(clo);
        lcall.callFiVals(ref L, ref L.std("parallelFor2"), args);
    } else {
        var args = List<int>();
        ref args.push(n1);
        ref args.push(chunk);
        ref args.push(clo);
        lcall.callFiVals(ref L, ref L.std("parallelFor"), args);
    }
    // combine partial reductions
    i = 0;
    while i < reduce.len() {
        let r = reduce[i];
        let outer = L.fs.locals.get(L.c.nSym[r]);
        let s = ref L.sizeOf(L.c.syType[L.c.nSym[r]]);
        let ip = envAt(ref L, envP, redInit[i]);
        ref L.memcpy(outer, ip, s);
        let jv = ref L.alloca(8, 8);
        let z = ref L.i64(0);
        ref L.store(jv, z);
        let head = ref L.newBlock();
        let bodyB = ref L.newBlock();
        let done = ref L.newBlock();
        ref L.jump(head);
        ref L.setBlock(head);
        let jc = ref L.load(ir.I64, jv);
        let c = icmp(ref L, ir.PRED_SLT, jc, nj);
        ref L.branch(c, bodyB, done);
        ref L.setBlock(bodyB);
        let jl = ref L.load(ir.I64, jv);
        let sv = ref L.i64(s);
        let o = ref L.emit2(ir.OP_MUL, ir.I64, jl, sv);
        let part = ref L.emit2(ir.OP_PTRADD, ir.PTR, arrs[i], o);
        reduceCombine(ref L, r, outer, part);
        incr(ref L, jv);
        ref L.jump(head);
        ref L.setBlock(done);
        var fargs = List<int>();
        ref fargs.push(arrs[i]);
        lcall.heapCall(ref L, free, fargs);
        i += 1;
    }
    runActions(ref L, popFrame(ref L));
}

fn toI64(ref lower.Lower L, int v, int t) : int {
    if L.vtype(v) == ir.I64 { return v; }
    if L.c.ty.isSigned(t) { return ref L.emit1(ir.OP_SEXT, ir.I64, v); }
    ref L.emit1(ir.OP_ZEXT, ir.I64, v)
}

fn bindRangeVar(ref lower.Lower L, int s, int t, int v64) {
    let st = ref L.scalarOf(t);
    let slot = ref L.alloca(ir.size(st), ir.size(st));
    var val = v64;
    if st != ir.I64 { val = ref L.emit1(ir.OP_TRUNC, st, v64); }
    ref L.store(slot, val);
    ref L.fs.locals.put(s, slot);
}

fn reduceIdentity(ref lower.Lower L, int r, int acc, int init) {
    let t = L.c.syType[L.c.nSym[r]];
    let st = ref L.scalarOf(t);
    let scalar = st >= 0;
    let op = L.c.tr.s2.get(r);
    if op == "+" || op == "|" || op == "^" || op == "||" {
        if scalar {
            let z = zeroScalar(ref L, st);
            ref L.store(acc, z);
            return;
        }
        zeroInit(ref L, acc, t);
        return;
    }
    if op == "*" {
        if scalar {
            let one = if ir.isFloat(st) { ref L.fconst(st, 1.0) } else { ref L.iconst(st, 1) };
            ref L.store(acc, one);
            return;
        }
    } else if op == "&&" {
        let one = ref L.iconst(ir.I1, 1);
        ref L.store(acc, one);
        return;
    } else if op == "&" {
        let all = ref L.iconst(st, -1);
        ref L.store(acc, all);
        return;
    }
    let s = ref L.sizeOf(t);
    ref L.memcpy(acc, init, s);
}

fn reduceCombine(ref lower.Lower L, int r, int acc, int part) {
    let t = L.c.syType[L.c.nSym[r]];
    let st = ref L.scalarOf(t);
    let op = L.c.tr.s2.get(r);
    if st >= 0 {
        let a = ref L.load(st, acc);
        let b = ref L.load(st, part);
        var res = -1;
        if op == "min" || op == "max" {
            var lt = -1;
            if ir.isFloat(st) {
                lt = fcmp(ref L, if op == "max" { ir.PRED_FGT } else { ir.PRED_FLT }, b, a);
            } else {
                var p = if L.c.ty.isSigned(t) { ir.PRED_SLT } else { ir.PRED_ULT };
                if op == "max" { p = ir.swapped(p); }
                lt = icmp(ref L, p, b, a);
            }
            res = ref L.emit3(ir.OP_SELECT, st, lt, b, a);
        } else if op == "&&" {
            res = ref L.emit2(ir.OP_AND, ir.I1, a, b);
        } else if op == "||" {
            res = ref L.emit2(ir.OP_OR, ir.I1, a, b);
        } else {
            res = lexpr.arith(ref L, L.c.tr.a[r], t, a, b, -1);
        }
        ref L.store(acc, res);
        return;
    }
    let name = cexpr.opMethods(L.c.tr.a[r]);
    if name != "" {
        let fi = cexpr.findOpMethod(ref L.c, t, name, t, -1);
        if fi >= 0 {
            ref L.c.drain();
            var recv = acc;
            if L.c.tr.c[L.c.fiDecl[fi]] == ast.M_VALUE { recv = lexpr.copyValue(ref L, acc, t); }
            var arg = part;
            if L.c.fiPTypes[fi][0] == ast.M_VALUE { arg = lexpr.copyValue(ref L, part, t); }
            var args = List<int>();
            ref args.push(recv);
            ref args.push(arg);
            let res = lcall.callFiVals(ref L, fi, args);
            lexpr.dropAt(ref L, acc, t);
            lexpr.moveInto(ref L, acc, res, t);
            return;
        }
    }
    ref L.errorf("reduce ({op}) is not supported for {L.c.typeStr(t)}");
}

// sortedSyms orders symbols by creation (Go sorts by symbol ID).
fn sortedSyms(view List<int> ss) : List<int> {
    var r = List<int>.withCapacity(ss.len());
    for s in ss { ref r.push(s); }
    var i = 1;
    while i < r.len() {
        let x = r[i];
        var j = i - 1;
        while j >= 0 && r[j] > x {
            r[j + 1] = r[j];
            j -= 1;
        }
        r[j + 1] = x;
        i += 1;
    }
    r
}
