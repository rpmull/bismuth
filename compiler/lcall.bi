// lcall: lowering of calls, closures, literals, try and unwrap, tasks,
// match, conversions, builtins and per-type glue (a port of
// lower_call.go).

import util;
import ast;
import types;
import checker;
import cexpr;
import ccall;
import cconst;
import cstmt;
import mir.ir;
import lower;
import lexpr;
import lstmt;
import lvirt;
import lserde;
import ldebug;
import lunwind;
import mshader.sir;

fn none() : lower.Lval { lower.lv(-1, false, false) }
fn scal(int v) : lower.Lval { lower.lv(v, false, false) }
fn owned(int v) : lower.Lval { lower.lv(v, true, true) }

fn irSigOf(view lower.SigShape sh) : ir.Sig { ir.newSig(sh.params, sh.ret) }

fn isExternC(view lower.Lower L, int fi) : bool { L.c.tr.f[L.c.fiDecl[fi]] & ast.FN_EXTERNC != 0 }
fn isExportC(view lower.Lower L, int fi) : bool { L.c.tr.f[L.c.fiDecl[fi]] & ast.FN_EXPORTC != 0 }
fn selfMode(view lower.Lower L, int fi) : int { L.c.tr.c[L.c.fiDecl[fi]] }

// ptypeAt is the type of parameter i of fi; pmodeAt its mode.
fn ptypeAt(view lower.Lower L, int fi, int i) : int { L.c.fiPTypes[fi][2 * i + 1] }
fn pmodeAt(view lower.Lower L, int fi, int i) : int { L.c.fiPTypes[fi][2 * i] }

// callFiVals calls a Bismuth function with already-lowered self/params.
fn callFiVals(ref lower.Lower L, int fi, view List<int> vals) : lower.Lval { callFiLent(ref L, fi, vals, List<bool>()) }

// callFiLent is callFiVals where lent[i] marks a value the caller lent
// from a local of its own to a parameter fi only borrows (#777).
fn callFiLent(ref lower.Lower L, int fi, view List<int> vals, view List<bool> lent) : lower.Lval {
    if fi < 0 { return scal(ref L.i64(0)); }
    if isExternC(L, fi) { return callExtern(ref L, fi, vals); }
    let ret = L.c.fiRet[fi];
    if isExportC(L, fi) {
        // the function is compiled for C callers: call it the same way
        var ps = List<int>();
        var i = 1;
        while i < L.c.fiPTypes[fi].len() {
            ref ps.push(L.c.fiPTypes[fi][i]);
            i += 2;
        }
        let sig = ref L.cSig(ps, ret, false);
        let name = ref L.fnName(fi);
        return emitCCall(ref L, name, sig, ret, vals, List<int>(), ret == types.K_NEVER);
    }
    let sh = ref L.fiSig(fi);
    var args = List<int>();
    var sret = -1;
    if sh.sret {
        sret = ref L.allocaT(ret);
        ref args.push(sret);
    }
    for v in vals { ref args.push(v); }
    let later = keepBorrowed(ref L, fi, vals, lent);
    let v = ref L.emit(ir.OP_CALL, sh.ret, args);
    let name = ref L.fnName(fi);
    ref L.setSym(v, name);
    ref L.setSig(v, irSigOf(sh));
    // a never-returning function that waits returns when it unwinds
    lunwind.after(ref L, v, sret, ret);
    dropBorrowed(ref L, fi, vals, later);
    if ret == types.K_NEVER {
        ref L.unreachable();
        return none();
    }
    if sret >= 0 { return owned(sret); }
    if sh.ret == ir.VOID { return none(); }
    scal(v)
}

// callFi is used by the entry point: optional explicit sret.
fn callFi(ref lower.Lower L, int fi, int sret0, view List<int> vals) : int {
    let sh = ref L.fiSig(fi);
    var args = List<int>();
    var sret = sret0;
    if sh.sret {
        if sret < 0 { sret = ref L.allocaT(L.c.fiRet[fi]); }
        ref args.push(sret);
    }
    for v in vals { ref args.push(v); }
    let later = keepBorrowed(ref L, fi, vals, List<bool>());
    let v = ref L.emit(ir.OP_CALL, sh.ret, args);
    let name = ref L.fnName(fi);
    ref L.setSym(v, name);
    ref L.setSig(v, irSigOf(sh));
    dropBorrowed(ref L, fi, vals, later);
    v
}

// keepBorrowed takes back the arguments of a call to fi that fi only
// borrows (lstmt.borrowMask) and the caller did not lend (lent): the
// caller drops them when the call returns (dropBorrowed, given the
// indexes returned), where fi would have, and an arguments frame open
// over the call drops them if it unwinds.
fn keepBorrowed(ref lower.Lower L, int fi, view List<int> vals, view List<bool> lent) : List<int> {
    var later = List<int>();
    let m = lstmt.borrowMask(ref L, fi);
    if m == 0 { return later; }
    var j = 0;
    while j < vals.len() {
        if (m >> j) & 1 == 1 && !(j < lent.len() && lent[j]) { ref later.push(j); }
        j += 1;
    }
    if later.len() > 0 {
        lstmt.argsBegin(ref L);
        for k in later { lstmt.pendingArg(ref L, vals[k], borrowedType(L, fi, k)); }
    }
    later
}

fn dropBorrowed(ref lower.Lower L, int fi, view List<int> vals, view List<int> later) {
    if later.len() == 0 { return; }
    lstmt.argsEnd(ref L);
    if L.fs.b < 0 { return; }
    // last first, as the callee drops its parameters
    var k = later.len() - 1;
    while k >= 0 {
        lexpr.dropAt(ref L, vals[later[k]], borrowedType(L, fi, later[k]));
        k -= 1;
    }
}

// borrowedType is the type of the j-th lowered value of a call to fi.
fn borrowedType(view lower.Lower L, int fi, int j) : int {
    let off = if L.c.hasSelf(L.c.fiDecl[fi]) { 1 } else { 0 };
    ptypeAt(L, fi, j - off)
}

// callExtern calls an extern c fn with the C ABI.
fn callExtern(ref lower.Lower L, int fi, view List<int> vals) : lower.Lval {
    if isHeapExtern(ref L, fi) {
        let h = heapFn(ref L, L.c.tr.s[L.c.fiDecl[fi]]);
        let v = heapCall(ref L, h, vals);
        if v < 0 { return none(); }
        return scal(v);
    }
    let ret = L.c.fiRet[fi];
    let fd = L.c.fiDecl[fi];
    let sig = ref L.cSig(externParams(ref L, fi), ret, L.c.tr.f[fd] & ast.FN_VARIADIC != 0);
    let name = ref L.fnName(fi);
    let f = ref L.m.importFunc(name, sig, ldebug.libOf(ref L, fd));
    externLibm(ref L, fd);
    if ret == types.K_NEVER { L.m.funcs[f].noReturn = true; }
    let pv = L.pendingVariadic;
    emitCCall(ref L, name, sig, ret, vals, pv, ret == types.K_NEVER)
}

// externLibm links libm for a program's own extern c fn named without
// @link: it may be one of libm's (cos, pow), as it always could. std's
// math functions say @link("libm.so.6"), so programs that use no math
// don't load libm.
fn externLibm(ref lower.Lower L, int fd) {
    let m = L.c.modOf(fd);
    if m >= 0 && !L.c.mIsStd[m] && ldebug.libOf(ref L, fd) == "" { lexpr.needLib(ref L, "libm.so.6"); }
}

// externParams are the C parameter types of an extern c fn: a str is a
// const char*.
fn externParams(ref lower.Lower L, int fi) : List<int> {
    var ps = List<int>();
    var i = 1;
    while i < L.c.fiPTypes[fi].len() {
        let t = L.c.fiPTypes[fi][i];
        if t == types.K_STR { ref ps.push(ref L.c.ty.mkPtr(types.K_I8)); } else { ref ps.push(t); }
        i += 2;
    }
    ps
}

fn emitCCall(ref lower.Lower L, str name, view ir.Sig sig, int ret, view List<int> vals, view List<int> variadic, bool noret) : lower.Lval {
    var args = List<int>();
    var out = -1;
    if sig.retMem {
        out = ref L.allocaT(ret);
        ref args.push(out);
    }
    for v in vals { ref args.push(v); }
    for v in variadic { ref args.push(v); }
    if sig.retStruct {
        out = ref L.allocaT(ret);
        ref args.push(out);
    }
    let v = ref L.emit(ir.OP_CALL, sig.ret, args);
    ref L.setSym(v, name);
    let sret = sig.ret;
    ref L.setSig(v, sig);
    if noret {
        ref L.unreachable();
        return none();
    }
    if out >= 0 { return owned(out); }
    if sret == ir.VOID { return none(); }
    scal(v)
}

// emitCFnCall calls the C function at address fp.
fn emitCFnCall(ref lower.Lower L, int fp, view ir.Sig sig, int ret, view List<int> vals, view List<int> variadic) : lower.Lval {
    var args = List<int>();
    ref args.push(fp);
    var out = -1;
    if sig.retMem {
        out = ref L.allocaT(ret);
        ref args.push(out);
    }
    for v in vals { ref args.push(v); }
    for v in variadic { ref args.push(v); }
    if sig.retStruct {
        out = ref L.allocaT(ret);
        ref args.push(out);
    }
    let v = ref L.emit(ir.OP_CALLIND, sig.ret, args);
    let sret = sig.ret;
    ref L.setSig(v, sig);
    if ret == types.K_NEVER {
        ref L.unreachable();
        return none();
    }
    if out >= 0 { return owned(out); }
    if sret == ir.VOID { return none(); }
    scal(v)
}

// emitComCall calls the COM method at address fp (see lower_call.go: on
// Windows a struct result comes back through a hidden pointer after this).
fn emitComCall(ref lower.Lower L, int fp, int ft, view List<int> vals) : lower.Lval {
    let ps = L.c.ty.listOf(ft);
    let ret = L.c.ty.elem[ft];
    let st = ref L.scalarOf(ret);
    if st >= 0 || (L.c.targetOS() != "windows" && L.c.targetOS() != "uefi" && L.c.targetOS() != "osmx") || vals.len() == 0 {
        let sig = ref L.cSig(ps, ret, false);
        return emitCFnCall(ref L, fp, sig, ret, vals, List<int>());
    }
    let rp = ref L.c.ty.mkPtr(ret);
    var ps2 = List<int>();
    ref ps2.push(ps[0]);
    ref ps2.push(rp);
    var i = 1;
    while i < ps.len() {
        ref ps2.push(ps[i]);
        i += 1;
    }
    let out = ref L.allocaT(ret);
    var args = List<int>();
    ref args.push(vals[0]);
    ref args.push(out);
    i = 1;
    while i < vals.len() {
        ref args.push(vals[i]);
        i += 1;
    }
    let sig = ref L.cSig(ps2, rp, false);
    emitCFnCall(ref L, fp, sig, rp, args, List<int>());
    owned(out)
}

fn callArgs(ref lower.Lower L, int call, bool extern) : List<int> {
    lstmt.argsBegin(ref L);
    let vals = callArgVals(ref L, call, extern);
    lstmt.argsEnd(ref L);
    vals
}

// byValueArg is lexpr.argVal for an argument of a call whose arguments
// frame is open (lstmt.argsBegin): an owned copy the callee takes over is
// recorded there, so an early exit out of a later argument drops it.
fn byValueArg(ref lower.Lower L, int e, int mode, int t) : int {
    let v = lexpr.argVal(ref L, e, mode, t);
    if mode == ast.M_VALUE && t != types.K_VOID && ref L.isAgg(t) { lstmt.pendingArg(ref L, v, t); }
    v
}

fn callArgVals(ref lower.Lower L, int call, bool extern) : List<int> {
    var lent = List<bool>();
    callArgValsLent(ref L, call, extern, 0, 0, ref lent)
}

// callArgValsLent is callArgVals for a callee with borrowMask mask, whose
// bits count from base (1 after a receiver): an argument that is a local
// the caller may lend (lstmt.lendable) is passed as its own slot, with
// lent set at its index, instead of as a copy.
fn callArgValsLent(ref lower.Lower L, int call, bool extern, int mask, int base, ref List<bool> lent) : List<int> {
    var vals = List<int>();
    let finals = L.c.l1(call);
    let modes = L.c.l2(call);
    let inst = L.c.nInst[call];
    var i = 0;
    while i < finals.len() {
        let a = finals[i];
        let mode = if i < modes.len() { modes[i] } else { ast.M_VALUE };
        i += 1;
        if a < 0 { continue; }
        if L.c.tr.kind[a] == ast.N_CALL && L.c.hasFlag(a, checker.NF_LAZYTASK) {
            ref vals.push(spawnExpr(ref L, a, L.c.tyOf(a)).v);
            continue;
        }
        var t = L.c.finalType(a);
        if inst >= 0 && i - 1 < L.c.fiPTypes[inst].len() / 2 { t = ptypeAt(L, inst, i - 1); }
        if extern && t == types.K_STR {
            // a str is NUL-terminated: C gets its bytes as a const char*
            let pp = lexpr.placePtr(ref L, a);
            ref vals.push(ref L.load(ir.PTR, pp));
            continue;
        }
        if extern && mode == ast.M_VALUE && ref L.isAgg(t) {
            ref vals.push(lexpr.placePtr(ref L, a));
            continue;
        }
        let pos = base + vals.len();
        if mask != 0 && mode == ast.M_VALUE && pos < 62 && (mask >> pos) & 1 == 1 && lstmt.lendable(L, a, t) {
            while lent.len() < pos { ref lent.push(false); }
            ref lent.push(true);
            ref vals.push(lexpr.placePtr(ref L, a));
            continue;
        }
        ref vals.push(byValueArg(ref L, a, mode, t));
    }
    vals
}

fn callExpr(ref lower.Lower L, int call) : lower.Lval {
    if L.c.hasFlag(call, checker.NF_LAZYTASK) { return spawnExpr(ref L, call, L.c.tyOf(call)); }
    let kind = L.c.nKind[call];
    if L.c.hasFlag(call, checker.NF_SAFE) && kind == checker.CK_BUILTIN { return safeBuiltinCall(ref L, call); }
    if kind == checker.CK_FUNC {
        let fi = L.c.nInst[call];
        let ext = isExternC(L, fi) || isExportC(L, fi);
        if fi >= 0 && L.c.tr.f[L.c.fiDecl[fi]] & ast.FN_VARIADIC != 0 {
            let args = callArgs(ref L, call, ext);
            L.pendingVariadic = variadicArgs(ref L, L.c.l4(call));
            let r = callFiVals(ref L, fi, args);
            L.pendingVariadic = List<int>();
            return r;
        }
        let mask = if fi >= 0 && !ext && !L.c.hasSelf(L.c.fiDecl[fi]) { lstmt.borrowMask(ref L, fi) } else { 0 };
        var lent = List<bool>();
        lstmt.argsBegin(ref L);
        let args = callArgValsLent(ref L, call, ext, mask, 0, ref lent);
        lstmt.argsEnd(ref L);
        return callFiLent(ref L, fi, args, lent);
    }
    if kind == checker.CK_METHOD {
        if L.c.hasFlag(call, checker.NF_SAFE) { return safeMethodCall(ref L, call); }
        return lvirt.methodCallV(ref L, L.c.nInst[call], L.c.nRecv.get(call), call, L.c.l3(call), L.c.nRef3.get(call), L.c.nRef2.get(call));
    }
    if kind == checker.CK_CFN {
        let callee = L.c.nRef3.get(call);
        let ft = L.c.tyOf(callee);
        let fp = lexpr.scalar(ref L, callee);
        if L.c.ty.flags[ft] & types.CF_COM != 0 { return emitComCall(ref L, fp, ft, callArgs(ref L, call, true)); }
        let vals = callArgs(ref L, call, true);
        let variadic = L.c.ty.flags[ft] & types.CF_VARIADIC != 0;
        var extra = List<int>();
        if variadic { extra = variadicArgs(ref L, L.c.l4(call)); }
        let sig = ref L.cSig(L.c.ty.listOf(ft), L.c.ty.elem[ft], variadic);
        return emitCFnCall(ref L, fp, sig, L.c.ty.elem[ft], vals, extra);
    }
    if kind == checker.CK_CLOSURE {
        let callee = L.c.nRef3.get(call);
        let ft = L.c.tyOf(callee);
        let clo = lexpr.placePtr(ref L, callee);
        return callClosure(ref L, clo, ft, callArgs(ref L, call, false));
    }
    if kind == checker.CK_CONVERT { return conversionExpr(ref L, call); }
    if kind == checker.CK_VARIANT {
        let vr = L.c.nRef[call];
        let e = L.c.ty.vEnum[vr];
        if !L.c.ty.hasPayload(e) { return scal(ref L.iconst(ir.I32, L.c.ty.vIndex[vr])); }
        let tmp = ref L.allocaT(e);
        let tag = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
        ref L.store(tmp, tag);
        let finals = L.c.l1(call);
        let vfs = L.c.ty.vFields[vr];
        lstmt.argsBegin(ref L);
        var i = 0;
        while i < finals.len() {
            let off = ref L.variantFieldOffset(vr, i);
            let p = ref L.ptrAdd(tmp, off);
            lexpr.storeMove(ref L, p, finals[i]);
            if i < vfs.len() { lstmt.pendingArg(ref L, p, L.c.ty.fType[vfs[i]]); }
            i += 1;
        }
        lstmt.argsEnd(ref L);
        return owned(tmp);
    }
    if kind == checker.CK_C { return cCallExpr(ref L, call); }
    if kind == checker.CK_STRUCTCTOR { return lexpr.expr(ref L, L.c.l1(call)[0]); }
    if kind == checker.CK_BUILTIN { return builtinCall(ref L, call); }
    ref L.c.errf(call, "internal: unresolved call");
    scal(ref L.i64(0))
}

fn callClosure(ref lower.Lower L, int clo, int ft, view List<int> vals) : lower.Lval {
    let ret = L.c.ty.elem[ft];
    let sh = ref L.bisSig(-1, ast.M_VALUE, false, L.c.ty.listOf(ft), ret, true);
    let fp = ref L.load(ir.PTR, clo);
    let ep = ref L.ptrAdd(clo, 8);
    let env = ref L.load(ir.PTR, ep);
    var args = List<int>();
    ref args.push(fp);
    var sret = -1;
    if sh.sret {
        sret = ref L.allocaT(ret);
        ref args.push(sret);
    }
    ref args.push(env);
    for v in vals { ref args.push(v); }
    let v = ref L.emit(ir.OP_CALLIND, sh.ret, args);
    ref L.setSig(v, irSigOf(sh));
    lunwind.after(ref L, v, sret, ret);
    if sret >= 0 { return owned(sret); }
    if sh.ret == ir.VOID { return none(); }
    scal(v)
}

// methodCall calls fi with receiver expression recv (call -1 for none).
fn methodCall(ref lower.Lower L, int fi, int recv, int call, view List<int> via) : lower.Lval {
    lstmt.argsBegin(ref L);
    let rv = lvirt.recvVal(ref L, fi, recv, via);
    var vals = List<int>();
    ref vals.push(rv);
    var lent = List<bool>();
    if call >= 0 {
        let ext = isExternC(L, fi);
        let mask = if ext { 0 } else { lstmt.borrowMask(ref L, fi) };
        for v in callArgValsLent(ref L, call, ext, mask, 1, ref lent) { ref vals.push(v); }
    }
    lstmt.argsEnd(ref L);
    callFiLent(ref L, fi, vals, lent)
}

fn callMethodExprs(ref lower.Lower L, int fi, int recv, view List<int> args) : lower.Lval {
    lstmt.argsBegin(ref L);
    var vals = List<int>();
    ref vals.push(byValueArg(ref L, recv, selfMode(L, fi), L.c.fiSelf[fi]));
    var i = 0;
    while i < args.len() {
        ref vals.push(byValueArg(ref L, args[i], pmodeAt(L, fi, i), ptypeAt(L, fi, i)));
        i += 1;
    }
    lstmt.argsEnd(ref L);
    callFiVals(ref L, fi, vals)
}

// cloneNode copies a node and its annotations (children shared).
fn cloneNode(ref lower.Lower L, int n) : int {
    let c = ref L.c.tr.node(L.c.tr.kind[n], L.c.tr.pos[n]);
    L.c.tr.a[c] = L.c.tr.a[n];
    L.c.tr.b[c] = L.c.tr.b[n];
    L.c.tr.c[c] = L.c.tr.c[n];
    ref L.c.tr.d.set(c, L.c.tr.d.get(n));
    ref L.c.tr.e.set(c, L.c.tr.e.get(n));
    L.c.tr.f[c] = L.c.tr.f[n];
    L.c.tr.s[c] = L.c.tr.s[n];
    ref L.c.tr.s2.set(c, L.c.tr.s2.get(n));
    L.c.tr.lstart[c] = L.c.tr.lstart[n];
    L.c.tr.lcount[c] = L.c.tr.lcount[n];
    ref L.c.tr.lstart2.set(c, L.c.tr.lstart2.get(n));
    ref L.c.tr.lcount2.set(c, L.c.tr.lcount2.get(n));
    ref L.c.grow();
    L.c.nT[c] = L.c.nT[n];
    ref L.c.nTo.set(c, L.c.nTo.get(n));
    L.c.nSym[c] = L.c.nSym[n];
    ref L.c.nSym2.set(c, L.c.nSym2.get(n));
    L.c.nInst[c] = L.c.nInst[n];
    ref L.c.nInst2.set(c, L.c.nInst2.get(n));
    L.c.nKind[c] = L.c.nKind[n];
    L.c.nRef[c] = L.c.nRef[n];
    ref L.c.nRef2.set(c, L.c.nRef2.get(n));
    ref L.c.nRef3.set(c, L.c.nRef3.get(n));
    ref L.c.nRecv.set(c, L.c.nRecv.get(n));
    ref L.c.nMode.set(c, L.c.nMode.get(n));
    ref L.c.nStr.set(c, L.c.nStr.get(n));
    ref L.c.nFlags.set(c, L.c.nFlags.get(n));
    ref L.c.copyLists(c, n);
    c
}

fn safeMethodCall(ref lower.Lower L, int call) : lower.Lval {
    let m = L.c.tr.a[call];
    let xt = L.c.finalType(L.c.tr.a[m]);
    let o = lexpr.placePtr(ref L, L.c.tr.a[m]);
    let fi = L.c.nInst[call];
    let inner = lexpr.newPlace(ref L, o, L.c.ty.elem[xt], m);
    let rt = L.c.tyOf(call);
    let dst = lexpr.valueBegin(ref L, rt);
    let has = lstmt.nullHas(ref L, o, xt);
    let yes = ref L.newBlock();
    let no = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(has, yes, no);
    ref L.setBlock(yes);
    let r = lvirt.methodCallV(ref L, fi, inner, call, L.c.l3(call), L.c.nRef3.get(call), L.c.nRef2.get(call));
    if dst >= 0 {
        let fr = L.c.fiRet[fi];
        if fr == rt { lexpr.moveInto(ref L, dst, r, rt); } else { lexpr.moveInto(ref L, dst, lexpr.convert(ref L, r, fr, rt), rt); }
    }
    ref L.jump(join);
    ref L.setBlock(no);
    if dst >= 0 {
        let s = ref L.sizeOf(rt);
        ref L.memzero(dst, s);
    }
    ref L.jump(join);
    ref L.setBlock(join);
    lexpr.valueEnd(ref L, rt, dst)
}

fn safeBuiltinCall(ref lower.Lower L, int call) : lower.Lval {
    let recv = L.c.nRecv.get(call);
    let xt = L.c.finalType(recv);
    let o = lexpr.placePtr(ref L, recv);
    let rt = L.c.tyOf(call);
    let inner = cloneNode(ref L, call);
    ref L.c.nFlags.set(inner, L.c.nFlags.get(inner) & (checker.NF_SAFE ^ -1));
    ref L.c.nRecv.set(inner, lexpr.newPlace(ref L, o, L.c.ty.elem[xt], recv));
    let dst = lexpr.valueBegin(ref L, rt);
    let has = lstmt.nullHas(ref L, o, xt);
    let yes = ref L.newBlock();
    let no = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(has, yes, no);
    ref L.setBlock(yes);
    let r = builtinCall(ref L, inner);
    if dst >= 0 {
        let el = L.c.ty.elem[rt];
        lexpr.moveInto(ref L, dst, r, el);
        lstmt.nullMarkSome(ref L, dst, rt);
    }
    ref L.jump(join);
    ref L.setBlock(no);
    if dst >= 0 {
        let s = ref L.sizeOf(rt);
        ref L.memzero(dst, s);
    }
    ref L.jump(join);
    ref L.setBlock(join);
    lexpr.valueEnd(ref L, rt, dst)
}

// cCallExpr calls a function of an imported C header.
fn cCallExpr(ref lower.Lower L, int call) : lower.Lval {
    let s = L.c.nRef3.get(call);
    var ps = List<int>();
    let params = L.c.cst.sParams[s];
    var i = 0;
    while i < params.len() {
        if L.c.cst.sCStr[s][i] { ref ps.push(ref L.c.ty.mkPtr(types.K_I8)); } else { ref ps.push(params[i]); }
        i += 1;
    }
    let ret = L.c.cst.sRet[s];
    let name = L.c.cst.sName[s];
    let sig = ref L.cSig(ps, ret, L.c.cst.sVariadic[s]);
    ref L.m.importFunc(name, sig, L.c.cst.sLib[s]);
    // a header's functions may be libm's (math.h)
    if L.c.cst.sLib[s] == "" { lexpr.needLib(ref L, "libm.so.6"); }
    var vals = List<int>();
    let finals = L.c.l1(call);
    i = 0;
    while i < finals.len() {
        let a = finals[i];
        if i < L.c.cst.sCStr[s].len() && L.c.cst.sCStr[s][i] {
            let pp = lexpr.placePtr(ref L, a);
            ref vals.push(ref L.load(ir.PTR, pp));
            i += 1;
            continue;
        }
        let t = L.c.finalType(a);
        if ref L.isAgg(t) {
            ref vals.push(lexpr.placePtr(ref L, a));
        } else {
            ref vals.push(lexpr.scalar(ref L, a));
        }
        i += 1;
    }
    let extra = variadicArgs(ref L, L.c.l4(call));
    emitCCall(ref L, name, sig, ret, vals, extra, false)
}

// variadicArgs lowers C variadic arguments with default promotions.
fn variadicArgs(ref lower.Lower L, view List<int> as) : List<int> {
    var extra = List<int>();
    for a in as {
        let t = L.c.finalType(a);
        if t == types.K_STR {
            let pp = lexpr.placePtr(ref L, a);
            ref extra.push(ref L.load(ir.PTR, pp));
            continue;
        }
        var v = lexpr.scalar(ref L, a);
        let vt = L.vtype(v);
        if vt == ir.F32 {
            v = ref L.emit1(ir.OP_FPEXT, ir.F64, v);
        } else if vt == ir.I1 || vt == ir.I8 || vt == ir.I16 {
            if L.c.ty.isSigned(t) { v = ref L.emit1(ir.OP_SEXT, ir.I32, v); } else { v = ref L.emit1(ir.OP_ZEXT, ir.I32, v); }
        }
        ref extra.push(v);
    }
    extra
}

// ---------------------------------------------------------------- closures

fn closureValue(ref lower.Lower L, str fnSym, int env0) : lower.Lval {
    let tmp = ref L.alloca(16, 8);
    let fa = ref L.emit0(ir.OP_FUNCADDR, ir.PTR);
    ref L.setSym(fa, fnSym);
    ref L.store(tmp, fa);
    var env = env0;
    if env < 0 { env = ref L.iconst(ir.PTR, 0); }
    let p8 = ref L.ptrAdd(tmp, 8);
    ref L.store(p8, env);
    owned(tmp)
}

// cAddrName names the function core.fnAddr gives C for fi. Where C's
// convention is not Bismuth's own (Win64: windows, uefi and osmx on
// amd64), a plain Bismuth function gets a wrapper with the C convention
// that calls it; an export c fn already has it.
fn cAddrName(ref lower.Lower L, int fi) : str {
    let name = ref L.fnName(fi);
    let os = L.c.targetOS();
    if L.c.targetArch() != "amd64" || (os != "windows" && os != "uefi" && os != "osmx") { return name; }
    if L.c.tr.f[L.c.fiDecl[fi]] & (ast.FN_EXPORTC | ast.FN_EXTERNC) != 0 { return name; }
    var w = L.cThunks.get(fi);
    if w >= 0 { return L.m.funcs[w].name; }
    let sh = ref L.fiSig(fi);
    // a struct result goes as Bismuth returns it: no wrapper
    if sh.sret || sh.env { return name; }
    let wname = ref L.unique("cabi.{L.c.tr.s[L.c.fiDecl[fi]]}");
    w = ref L.newFunc(wname, sh.params, sh.ret);
    L.m.funcs[w].abi = ir.ABI_C;
    L.m.funcs[w].sig.cabi = true;
    ref L.cThunks.put(fi, w);
    ref L.enterFn(lower.newLfn(w, L.m.funcs[w].entry(), L.m.funcs[w].paramValues.len()));
    var vals = List<int>();
    for p in L.m.funcs[w].paramValues { ref vals.push(p); }
    let v = callFi(ref L, fi, -1, vals);
    if sh.ret == ir.VOID { lstmt.ret(ref L, -1); } else { lstmt.ret(ref L, v); }
    ref L.finishFunc();
    ref L.leaveFn();
    L.m.funcs[w].name
}

// fnValue turns a plain function into a closure value via a thunk.
fn fnValue(ref lower.Lower L, int fi) : lower.Lval {
    var th = L.thunks.get(fi);
    if th < 0 {
        let ft = cexpr.funcTypeOf(ref L.c, fi);
        let sh = ref L.bisSig(-1, ast.M_VALUE, false, L.c.ty.listOf(ft), L.c.ty.elem[ft], true);
        let tname = ref L.unique("thunk.{L.c.tr.s[L.c.fiDecl[fi]]}");
        th = ref L.newFunc(tname, sh.params, sh.ret);
        ref L.thunks.put(fi, th);
        let inner = ref L.fiSig(fi);
        ref L.enterFn(lower.newLfn(th, L.m.funcs[th].entry(), L.m.funcs[th].paramValues.len()));
        var args = List<int>();
        let pv = L.m.funcs[th].paramValues;
        var k = 0;
        if sh.sret {
            ref args.push(pv[0]);
            k = 1;
        }
        k += 1;
        while k < pv.len() {
            ref args.push(pv[k]);
            k += 1;
        }
        // the thunk owns its arguments: those fi only borrows it drops
        var vals = List<int>();
        var a = if sh.sret { 1 } else { 0 };
        while a < args.len() {
            ref vals.push(args[a]);
            a += 1;
        }
        let later = keepBorrowed(ref L, fi, vals, List<bool>());
        let v = ref L.emit(ir.OP_CALL, inner.ret, args);
        let name = ref L.fnName(fi);
        ref L.setSym(v, name);
        ref L.setSig(v, irSigOf(inner));
        dropBorrowed(ref L, fi, vals, later);
        if inner.ret == ir.VOID { lstmt.ret(ref L, -1); } else { lstmt.ret(ref L, v); }
        ref L.finishFunc();
        ref L.leaveFn();
    }
    closureValue(ref L, L.m.funcs[th].name, -1)
}

fn lambdaExpr(ref lower.Lower L, int l) : lower.Lval {
    let ctx = L.c.nRef3.get(l);
    let ft = L.c.tyOf(l);
    let caps = lstmt.sortedSyms(L.c.cxCaptures[ctx]);
    var f = L.lamFn.get(l);
    if f < 0 {
        let fret = L.c.ty.elem[ft];
        let fps = L.c.ty.listOf(ft);
        let sh = ref L.bisSig(-1, ast.M_VALUE, false, fps, fret, true);
        let lname = ref L.unique("lambda");
        f = ref L.newFunc(lname, sh.params, sh.ret);
        ref L.lamFn.put(l, f);
        var fs = lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len());
        fs.ctx = ctx;
        fs.ret = fret;
        // as safe as the code it is written in
        fs.unwind = L.fs.unwind && L.fs.noUnwind == 0;
        ref L.enterFn(fs);
        L.m.funcs[f].pos = ldebug.irPos(ref L, l);
        L.fs.pos = L.m.funcs[f].pos;
        lstmt.pushFrame(ref L, lower.FR_FN);
        var pi = 0;
        if sh.sret {
            L.fs.sret = L.m.funcs[f].paramValues[0];
            pi += 1;
        }
        L.fs.env = L.m.funcs[f].paramValues[pi];
        pi += 1;
        var i = 0;
        while i < L.c.tr.count(l) {
            let p = L.c.tr.kid(l, i);
            let ps = L.c.nSym[p];
            let pv = L.m.funcs[f].paramValues[pi];
            pi += 1;
            let mode = fps[2 * i];
            let t = fps[2 * i + 1];
            if mode != ast.M_VALUE {
                ref L.fs.locals.put(ps, pv);
                ldebug.addVar(ref L, ps, t, pv, true, i + 1);
            } else {
                let st0 = ref L.scalarOf(t);
                if st0 >= 0 {
                    let st = lower.voidParam(st0);
                    let sz = ir.size(st);
                    let slot = ref L.alloca(sz, if sz > 1 { sz } else { 1 });
                    ref L.store(slot, pv);
                    ref L.fs.locals.put(ps, slot);
                    ldebug.addVar(ref L, ps, t, slot, false, i + 1);
                } else {
                    ref L.fs.locals.put(ps, pv);
                    ldebug.addVar(ref L, ps, t, pv, true, i + 1);
                    lstmt.addDrop(ref L, pv, t);
                }
            }
            i += 1;
        }
        lstmt.genBody(ref L, L.c.tr.a[l], fret);
        lstmt.popFrame(ref L);
        ref L.finishFunc();
        ref L.leaveFn();
    }
    if caps.len() == 0 { return closureValue(ref L, L.m.funcs[f].name, -1); }
    let env = ref L.alloca(8 * caps.len(), 8);
    var i = 0;
    while i < caps.len() {
        let p = ref L.ptrAdd(env, 8 * i);
        let a = lexpr.symAddr(ref L, caps[i]);
        ref L.store(p, a);
        i += 1;
    }
    closureValue(ref L, L.m.funcs[f].name, env)
}

// ---------------------------------------------------------------- literals

fn structLitExpr(ref lower.Lower L, int sl) : lower.Lval {
    let st = L.c.nRef[sl];
    let tmp = ref L.allocaT(st);
    let finals = L.c.l1(sl);
    let k = L.c.ty.kind[st];
    if k == types.T_STRUCT {
        let s = ref L.sizeOf(st);
        let si = L.c.ty.info[st];
        if L.c.ty.sPacked[si] || L.c.ty.sTailPad[si] > 0 || hasPadding(L, st) { ref L.memzero(tmp, s); }
        var i = 0;
        let fList1 = L.c.ty.sFields[si];
        // the fields stored so far are dropped by an exit out of a later
        // field's value (#521)
        lstmt.argsBegin(ref L);
        for f in fList1 {
            if i < finals.len() && finals[i] >= 0 {
                let off = ref L.fieldOffset(st, f);
                let p = ref L.ptrAdd(tmp, off);
                lexpr.storeMove(ref L, p, finals[i]);
                lstmt.pendingArg(ref L, p, L.c.ty.fType[f]);
            }
            i += 1;
        }
        lstmt.argsEnd(ref L);
    } else if k == types.T_CNAMED {
        let s = ref L.sizeOf(st);
        ref L.memzero(tmp, s);
        var i = 0;
        let fList2 = L.c.ty.rFields[L.c.ty.info[st]];
        for f in fList2 {
            if i < finals.len() && finals[i] >= 0 {
                let off = ref L.fieldOffset(st, f);
                let p = ref L.ptrAdd(tmp, off);
                lexpr.storeMove(ref L, p, finals[i]);
            }
            i += 1;
        }
    } else {
        return none();
    }
    lvirt.setVtable(ref L, tmp, st);
    lvirt.markLive(ref L, tmp, st);
    if L.c.tr.f[sl] == 1 && L.c.nInst[sl] >= 0 {
        var args = List<int>();
        ref args.push(tmp);
        return callFiVals(ref L, L.c.nInst[sl], args);
    }
    owned(tmp)
}

fn hasPadding(view lower.Lower L, int s) : bool {
    let fList3 = L.c.ty.sFields[L.c.ty.info[s]];
    for f in fList3 {
        if L.c.ty.fPadPre[f] > 0 { return true; }
    }
    false
}

fn arrayLitExpr(ref lower.Lower L, int a) : lower.Lval {
    let listNew = L.c.nInst[a];
    if listNew >= 0 {
        var newArgs = List<int>();
        if L.c.fiPTypes[listNew].len() > 0 {
            // List.withCapacity(n): room for exactly the literal's elements
            ref newArgs.push(ref L.iconst(ir.I64, L.c.tr.count(a)));
        }
        let lst = callFiVals(ref L, listNew, newArgs).v;
        let push = L.c.nInst2.get(a);
        lstmt.argsBegin(ref L);
        lstmt.pendingArg(ref L, lst, L.c.tyOf(a));
        var i = 0;
        while i < L.c.tr.count(a) {
            let el = L.c.tr.kid(a, i);
            var args = List<int>();
            ref args.push(lst);
            ref args.push(lexpr.argVal(ref L, el, pmodeAt(L, push, 0), ptypeAt(L, push, 0)));
            callFiVals(ref L, push, args);
            i += 1;
        }
        lstmt.argsEnd(ref L);
        return owned(lst);
    }
    let at = L.c.tyOf(a);
    let tmp = ref L.allocaT(at);
    let et = L.c.ty.elem[at];
    let es = ref L.sizeOf(et);
    lstmt.argsBegin(ref L);
    var i = 0;
    while i < L.c.tr.count(a) {
        let p = ref L.ptrAdd(tmp, i * es);
        lexpr.storeMove(ref L, p, L.c.tr.kid(a, i));
        lstmt.pendingArg(ref L, p, et);
        i += 1;
    }
    lstmt.argsEnd(ref L);
    owned(tmp)
}

// repeatLitExpr lowers [value; count]. value is evaluated once and filled
// in as cheaply as its bytes allow: one memset when every byte of it is
// the same (a constant such as 0, -1, 0xAB or false, or any one-byte
// value), plain stores for a few scalars, an indexed store loop for more
// (which the loop vectorizer widens), and for other elements the first
// put in place and then doubled with memcpy (log2(count) copies). An
// element that needs drop is copied into all but the last slot, which the
// value moves into (a borrowed value is copied into every slot).
fn repeatLitExpr(ref lower.Lower L, int a) : lower.Lval {
    let tmp = ref L.allocaT(L.c.tyOf(a));
    repeatLitInto(ref L, tmp, a);
    owned(tmp)
}

// repeatLitInto fills the fresh (uninitialized) memory at tmp with the
// value of [value; count] a, so a let, a field or an element it initializes
// is filled in place, with no temporary to copy from.
fn repeatLitInto(ref lower.Lower L, int tmp, int a) {
    let at = L.c.tyOf(a);
    let et = L.c.ty.elem[at];
    let n = L.c.ty.n[at];
    let es = ref L.sizeOf(et);
    let x = L.c.tr.a[a];
    let r = lexpr.consumed(ref L, x);
    if !r.agg {
        if n == 0 || r.v < 0 || es <= 0 { return; }
        var fb = fillByte(L, r.v, es);
        if fb < 0 { fb = constFillByte(ref L, x, ref L.scalarOf(et), es); }
        if fb >= 0 {
            let b = ref L.iconst(ir.I8, fb);
            let nv = ref L.i64(n * es);
            ref L.emit3(ir.OP_MEMSET, ir.VOID, tmp, b, nv);
            return;
        }
        if es == 1 {
            var b = r.v;
            if L.vtype(b) != ir.I8 { b = ref L.emit1(ir.OP_ZEXT, ir.I8, b); }
            let nv = ref L.i64(n);
            ref L.emit3(ir.OP_MEMSET, ir.VOID, tmp, b, nv);
            return;
        }
        if n <= REPEAT_STORES {
            var i = 0;
            while i < n {
                ref L.store(ref L.ptrAdd(tmp, i * es), r.v);
                i += 1;
            }
            return;
        }
        // the indexed loop a person would write, which the loop
        // vectorizer turns into wide stores
        let iv = lserde.countStart(ref L, ref L.i64(n));
        let head = L.out1;
        let i = ref L.load(ir.I64, iv);
        let esv = ref L.i64(es);
        let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
        ref L.store(ref L.emit2(ir.OP_PTRADD, ir.PTR, tmp, off), r.v);
        lserde.countEnd(ref L, iv, i, head);
        return;
    }
    let xt = L.c.finalType(x);
    if !ref L.c.needsDrop(et) {
        if n == 0 { return; }
        lexpr.copyInto(ref L, tmp, r.v, et);
        repeatDouble(ref L, tmp, es, n);
        return;
    }
    // an owned value moves into the last slot; a borrowed one is copied
    let copies = if r.owned { n - 1 } else { n };
    if copies <= REPEAT_STORES {
        var i = 0;
        while i < copies {
            lexpr.copyInto(ref L, ref L.ptrAdd(tmp, i * es), r.v, et);
            i += 1;
        }
    } else {
        let iv = lserde.countStart(ref L, ref L.i64(copies));
        let head = L.out1;
        let i = ref L.load(ir.I64, iv);
        let esv = ref L.i64(es);
        let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
        let ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, tmp, off);
        lexpr.copyInto(ref L, ep, r.v, et);
        lserde.countEnd(ref L, iv, i, head);
    }
    if r.owned {
        if n == 0 {
            lexpr.dropAt(ref L, r.v, xt);
        } else {
            lexpr.moveInto(ref L, ref L.ptrAdd(tmp, (n - 1) * es), r, et);
        }
    }
}

// REPEAT_STORES is how many elements [value; count] writes one by one
// before it fills them with a loop or doubling copies instead.
const REPEAT_STORES = 8;

// repeatDouble fills elements 1..n of the array at p with copies of
// element 0 (es bytes each), doubling the filled prefix with each memcpy.
fn repeatDouble(ref lower.Lower L, int p, int es, int n) {
    var have = 1;
    while have < n {
        let k = if have < n - have { have } else { n - have };
        ref L.memcpy(ref L.ptrAdd(p, have * es), p, k * es);
        have += k;
    }
}

// constFillByte is fillByte for a value the checker folds to a constant
// but lowering leaves as an expression until the optimizer runs (-1 is
// a negation of 1, NAMED a load of a const): the byte all es bytes of
// the element (IR scalar st) hold, or -1.
fn constFillByte(ref lower.Lower L, int x, int st, int es) : int {
    let cv = cconst.constEval(ref L.c, x);
    if cv < 0 { return -1; }
    let k = L.c.cvKind[cv];
    var bits = 0;
    if k == checker.CV_FLOAT || (k == checker.CV_INT && (st == ir.F32 || st == ir.F64)) {
        let f = if k == checker.CV_FLOAT { L.c.cvF[cv] } else { f64(L.c.cvI[cv]) };
        if st == ir.F32 {
            bits = int(core.bitcast<u32>(f32(f)));
        } else if st == ir.F64 {
            bits = core.bitcast<i64>(f);
        } else {
            return -1;
        }
    } else if k == checker.CV_INT || k == checker.CV_CHAR {
        bits = L.c.cvI[cv];
    } else if k == checker.CV_BOOL {
        bits = if L.c.cvB[cv] { 1 } else { 0 };
    } else {
        return -1;
    }
    uniformByte(bits, es)
}

// uniformByte is the byte every one of the low es bytes of bits holds,
// or -1 when they differ.
fn uniformByte(int bits, int es) : int {
    let b0 = bits & 255;
    var i = 1;
    while i < es && i < 8 {
        if ((bits >> (8 * i)) & 255) != b0 { return -1; }
        i += 1;
    }
    b0
}

// fillByte is the byte that every one of a constant scalar's es bytes
// holds (0..255), or -1 when v is not a constant or its bytes differ.
fn fillByte(view lower.Lower L, int v, int es) : int {
    if L.vop(v) != ir.OP_CONST { return -1; }
    let t = L.vtype(v);
    var bits = 0;
    if t == ir.F32 {
        bits = int(core.bitcast<u32>(f32(L.m.funcs[L.fs.fi].vAuxFloat[v])));
    } else if t == ir.F64 {
        bits = core.bitcast<i64>(L.m.funcs[L.fs.fi].vAuxFloat[v]);
    } else {
        bits = L.m.funcs[L.fs.fi].vAuxInt[v];
    }
    uniformByte(bits, es)
}

// ---------------------------------------------------------------- try / unwrap / await / spawn

fn errOff(ref lower.Lower L, int rt) : int { ref L.variantFieldOffset(L.c.ty.variant(rt, "Err"), 0) }
fn okOff(ref lower.Lower L, int rt) : int { ref L.variantFieldOffset(L.c.ty.variant(rt, "Ok"), 0) }

fn tryExpr(ref lower.Lower L, int t) : lower.Lval {
    let x = L.c.tr.a[t];
    let xt = L.c.finalType(x);
    let xv = lexpr.expr(ref L, x);
    let p = lexpr.ownLval(ref L, xv, xt);
    let okB = ref L.newBlock();
    let errB = ref L.newBlock();
    if L.c.hasFlag(t, checker.NF_NULLABLE) {
        let has = lstmt.nullHas(ref L, p, xt);
        ref L.branch(has, okB, errB);
        ref L.setBlock(errB);
        lstmt.exitTo(ref L, 0);
        lstmt.retDefault(ref L);
        ref L.setBlock(okB);
        return ownedRead(ref L, p, L.c.ty.elem[xt]);
    }
    let tag = ref L.load(ir.I32, p);
    let z = ref L.iconst(ir.I32, 0);
    let c = lstmt.icmp(ref L, ir.PRED_EQ, tag, z);
    ref L.branch(c, okB, errB);
    ref L.setBlock(errB);
    let fr = L.fs.ret;
    let eo = errOff(ref L, xt);
    let src = ref L.ptrAdd(p, eo);
    let sret = L.fs.sret;
    if sret >= 0 && L.c.ty.isResult(fr) {
        let one = ref L.iconst(ir.I32, 1);
        ref L.store(sret, one);
        let fo = errOff(ref L, fr);
        let dst = ref L.ptrAdd(sret, fo);
        let et = L.c.ty.resultErr(xt);
        let wrap = L.c.nRef[t];
        if wrap >= 0 {
            // a scalar error (a payload-less enum) is passed as its value,
            // not its address, which wrapVariant would store as the payload
            var inner = lower.lv(src, true, true);
            if !ref L.isAgg(et) {
                let st = ref L.scalarOf(et);
                inner = lower.lv(ref L.load(st, src), false, false);
            }
            lexpr.wrapVariant(ref L, dst, wrap, inner, et);
        } else {
            let s = ref L.sizeOf(et);
            ref L.memcpy(dst, src, s);
        }
    }
    lstmt.exitTo(ref L, 0);
    lstmt.ret(ref L, -1);
    ref L.setBlock(okB);
    let okT = L.c.ty.resultOk(xt);
    if okT == types.K_VOID { return none(); }
    let oo = okOff(ref L, xt);
    let op = ref L.ptrAdd(p, oo);
    ownedRead(ref L, op, okT)
}

// ownedRead takes the payload at p (inside the value ? or ! unwraps).
fn ownedRead(ref lower.Lower L, int p, int t) : lower.Lval {
    if ref L.isAgg(t) {
        let tmp = ref L.allocaT(t);
        let s = ref L.sizeOf(t);
        ref L.memcpy(tmp, p, s);
        return owned(tmp);
    }
    let st = ref L.scalarOf(t);
    if st == ir.VOID { return none(); }
    scal(ref L.load(st, p))
}

fn unwrapExpr(ref lower.Lower L, int u) : lower.Lval {
    let x = L.c.tr.a[u];
    let xt = L.c.finalType(x);
    let xv = lexpr.expr(ref L, x);
    let isN = L.c.ty.kind[xt] == types.T_NULLABLE;
    if isN && xv.agg && !xv.owned {
        // x! of a place: test it there and lend the value
        let okB = ref L.newBlock();
        let badB = ref L.newBlock();
        let has = lstmt.nullHas(ref L, xv.v, xt);
        ref L.branch(has, okB, badB);
        ref L.setBlock(badB);
        L.curPos = u;
        lexpr.panicMsg(ref L, "unwrapped a null value");
        ref L.setBlock(okB);
        return lexpr.placeRead(ref L, xv.v, L.c.ty.elem[xt]);
    }
    let p = lexpr.ownLval(ref L, xv, xt);
    let okB = ref L.newBlock();
    let badB = ref L.newBlock();
    if isN {
        let has = lstmt.nullHas(ref L, p, xt);
        ref L.branch(has, okB, badB);
        ref L.setBlock(badB);
        L.curPos = u;
        lexpr.panicMsg(ref L, "unwrapped a null value");
        ref L.setBlock(okB);
        return ownedRead(ref L, p, L.c.ty.elem[xt]);
    }
    let tag = ref L.load(ir.I32, p);
    let z = ref L.iconst(ir.I32, 0);
    let c = lstmt.icmp(ref L, ir.PRED_EQ, tag, z);
    ref L.branch(c, okB, badB);
    ref L.setBlock(badB);
    let eo = errOff(ref L, xt);
    let ep = ref L.ptrAdd(p, eo);
    let msg = lexpr.formatToStr(ref L, L.c.ty.resultErr(xt), ep);
    let fi = ref L.std("panicAt");
    if fi >= 0 {
        let at = ref L.strLit(L.c.posStr(u));
        var args = List<int>();
        ref args.push(at);
        ref args.push(msg);
        callFiVals(ref L, fi, args);
    }
    ref L.unreachable();
    ref L.setBlock(okB);
    let okT = L.c.ty.resultOk(xt);
    if okT == types.K_VOID { return none(); }
    let oo = okOff(ref L, xt);
    let op = ref L.ptrAdd(p, oo);
    ownedRead(ref L, op, okT)
}

fn awaitExpr(ref lower.Lower L, int a) : lower.Lval {
    let x = L.c.tr.a[a];
    if !L.c.hasFlag(a, checker.NF_ONTASK) { return lexpr.expr(ref L, x); }
    let tt = L.c.finalType(x);
    let el = cexpr.taskElem(ref L.c, tt);
    let tp = lexpr.placePtr(ref L, x);
    let h = ref L.load(ir.PTR, tp);
    var args = List<int>();
    ref args.push(h);
    callFiVals(ref L, ref L.std("taskJoin"), args);
    if el == types.K_VOID { return none(); }
    let res = callFiVals(ref L, ref L.std("taskResult"), args).v;
    if ref L.isAgg(el) { return owned(lexpr.copyValue(ref L, res, el)); }
    let st = ref L.scalarOf(el);
    scal(ref L.load(st, res))
}

// spawnExpr starts call on a new task and returns the Task value.
fn spawnExpr(ref lower.Lower L, int call, int taskT) : lower.Lval {
    let el = cexpr.taskElem(ref L.c, taskT);
    let fi = L.c.nInst[call];
    var argTypes = List<int>();
    var argExprs = List<int>();
    if L.c.nKind[call] == checker.CK_METHOD {
        ref argTypes.push(L.c.fiSelf[fi]);
        ref argExprs.push(L.c.nRecv.get(call));
    }
    let finals = L.c.l1(call);
    var i = 0;
    while i < finals.len() {
        ref argTypes.push(ptypeAt(L, fi, i));
        ref argExprs.push(finals[i]);
        i += 1;
    }
    var offs = List<int>();
    var off = 0;
    for t in argTypes {
        let s = ref L.sizeOf(t);
        off = types.alignUp(off, L.out1);
        ref offs.push(off);
        off += s;
    }
    let size0 = types.alignUp(off, 8);
    let size = if size0 > 8 { size0 } else { 8 };
    // run thunk: closure ABI (env, res ptr)
    var ps = List<int>();
    ref ps.push(ir.PTR);
    ref ps.push(ir.PTR);
    let rname = ref L.unique("spawn.{L.c.tr.s[L.c.fiDecl[fi]]}");
    let run = ref L.newFunc(rname, ps, ir.VOID);
    ref L.enterFn(lower.newLfn(run, L.m.funcs[run].entry(), L.m.funcs[run].paramValues.len()));
    let env = L.paramValue(0);
    let res = L.paramValue(1);
    var vals = List<int>();
    i = 0;
    while i < argTypes.len() {
        let p = ref L.ptrAdd(env, offs[i]);
        let st = ref L.scalarOf(argTypes[i]);
        if st >= 0 { ref vals.push(ref L.load(st, p)); } else { ref vals.push(p); }
        i += 1;
    }
    var r = none();
    if L.c.fiRet[fi] == types.K_NEVER {
        // it returns after all when its task unwinds: go on to free env
        callFi(ref L, fi, -1, vals);
    } else {
        r = callFiVals(ref L, fi, vals);
    }
    if el != types.K_VOID && L.c.fiRet[fi] != types.K_NEVER && L.fs.b >= 0 { lexpr.moveInto(ref L, res, r, el); }
    let free = heapFn(ref L, "free");
    var fargs = List<int>();
    ref fargs.push(env);
    heapCall(ref L, free, fargs);
    lstmt.ret(ref L, -1);
    ref L.finishFunc();
    // drop thunk for the result
    var dropName = "";
    if el != types.K_VOID { dropName = dropThunk(ref L, el); }
    ref L.leaveFn();
    let malloc = heapFn(ref L, "malloc");
    var margs = List<int>();
    ref margs.push(ref L.i64(size));
    let block = heapCall(ref L, malloc, margs);
    i = 0;
    while i < argExprs.len() {
        let p = ref L.ptrAdd(block, offs[i]);
        lexpr.storeMove(ref L, p, argExprs[i]);
        i += 1;
    }
    let runClo = closureValue(ref L, L.m.funcs[run].name, block);
    var dropClo = none();
    if dropName != "" { dropClo = closureValue(ref L, dropName, -1); } else { dropClo = closureValue(ref L, dropThunk(ref L, types.K_I64), -1); }
    var rs = 0;
    if el != types.K_VOID { rs = ref L.sizeOf(el); }
    var targs = List<int>();
    ref targs.push(runClo.v);
    ref targs.push(ref L.i64(rs));
    ref targs.push(dropClo.v);
    let h = callFiVals(ref L, ref L.std("taskSpawn"), targs).v;
    let tmp = ref L.allocaT(taskT);
    ref L.store(tmp, h);
    owned(tmp)
}

// dropThunk returns a closure-ABI function (env, ptr) that drops a T.
fn dropThunk(ref lower.Lower L, int t) : str {
    let key = "dropthunk:{t}";
    let have = L.glue.get(key);
    if have >= 0 { return L.m.funcs[have].name; }
    var ps = List<int>();
    ref ps.push(ir.PTR);
    ref ps.push(ir.PTR);
    let name = ref L.unique("dropthunk.{L.c.typeStr(t)}");
    let f = ref L.newFunc(name, ps, ir.VOID);
    ref L.glue.put(key, f);
    ref L.enterFn(lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len()));
    lexpr.dropAt(ref L, L.paramValue(1), t);
    lstmt.ret(ref L, -1);
    ref L.finishFunc();
    ref L.leaveFn();
    L.m.funcs[f].name
}

// ---------------------------------------------------------------- match

fn matchInto(ref lower.Lower L, int m, int dst) {
    let isTail = L.fs.tail == m;
    L.fs.tail = -1;
    let x = L.c.tr.a[m];
    let st = L.c.finalType(x);
    let mk = lstmt.stmtBegin(ref L);
    let xr = lexpr.expr(ref L, x);
    // the scrutinee dies with the match: an arm that is only its one
    // binding moves the payload out instead of copying it (#837)
    let dead = scrutDead(ref L, x, xr, isTail);
    let sp = lexpr.placeOfLval(ref L, xr, st);
    let join = ref L.newBlock();
    if switchMatch(ref L, m, st, sp, join, dst, isTail) {
        ref L.setBlock(join);
        if L.m.funcs[L.fs.fi].bPreds[join].len() == 0 { L.fs.b = -1; }
        lstmt.stmtEnd(ref L, mk, false);
        return;
    }
    var ai = 0;
    while ai < L.c.tr.count(m) {
        let arm = L.c.tr.kid(m, ai);
        ai += 1;
        let body = ref L.newBlock();
        let next = ref L.newBlock();
        let guard = L.c.tr.e.get(arm);
        let np = L.c.tr.count(arm);
        // pattern alternatives
        var pi = 0;
        while pi < np {
            let p = L.c.tr.kid(arm, pi);
            var alt = next;
            if pi < np - 1 { alt = ref L.newBlock(); }
            patTest(ref L, p, st, sp, body, alt);
            ref L.setBlock(alt);
            if pi == np - 1 { L.fs.b = -1; }
            pi += 1;
        }
        ref L.setBlock(body);
        pi = 0;
        while pi < np {
            bindPat(ref L, L.c.tr.kid(arm, pi), st, sp);
            pi += 1;
        }
        if guard >= 0 {
            let gm = lstmt.stmtBegin(ref L);
            let g = lexpr.scalar(ref L, guard);
            lstmt.stmtEnd(ref L, gm, false);
            let gb = ref L.newBlock();
            ref L.branch(g, gb, next);
            ref L.setBlock(gb);
        }
        let ab = L.c.tr.a[arm];
        if L.c.tr.kind[ab] == ast.N_BLOCK {
            if isTail { L.fs.tail = ab; }
            lstmt.branchInto(ref L, ab, dst);
            L.fs.tail = -1;
        } else if dst >= 0 && L.c.tyOf(ab) != types.K_NEVER && L.c.finalType(ab) != types.K_VOID {
            let bm = lstmt.stmtBegin(ref L);
            if !(dead && np == 1 && moveBinding(ref L, L.c.tr.kid(arm, 0), ab, dst)) {
                lexpr.storeMove(ref L, dst, ab);
            }
            lstmt.stmtEnd(ref L, bm, false);
        } else {
            lstmt.exprStmt(ref L, ab);
        }
        ref L.jump(join);
        ref L.setBlock(next);
    }
    // exhaustive: falling through is impossible
    ref L.unreachable();
    ref L.setBlock(join);
    if L.m.funcs[L.fs.fi].bPreds[join].len() == 0 { L.fs.b = -1; }
    lstmt.stmtEnd(ref L, mk, false);
}

// switchMatch lowers a match of an integer on integer literals (one
// literal or several per arm, no guards, an optional last `_` arm) to one
// switch block, a jump table where the values are dense, instead of a test
// per arm: state machines transpiled from C match on hundreds of states.
// False, with nothing emitted, for any other match.
fn switchMatch(ref lower.Lower L, int m, int st, int sp, int join, int dst, bool isTail) : bool {
    if L.c.ty.kind[st] == types.T_NULLABLE || !L.c.ty.isInt(st) { return false; }
    let n = L.c.tr.count(m);
    if n < 4 { return false; }
    var vals = List<int>();
    var armOf = List<int>();
    var seen = Map<int, bool>();
    var wild = -1;
    var ai = 0;
    while ai < n {
        let arm = L.c.tr.kid(m, ai);
        if L.c.tr.e.get(arm) >= 0 { return false; }
        let np = L.c.tr.count(arm);
        var pi = 0;
        while pi < np {
            let p = L.c.tr.kid(arm, pi);
            let k = L.c.tr.kind[p];
            if k == ast.N_PWILD && np == 1 && ai == n - 1 {
                wild = ai;
            } else {
                if k != ast.N_PINT { return false; }
                let cv = cconst.constEval(ref L.c, L.c.nRef[p]);
                if cv < 0 || L.c.cvKind[cv] != checker.CV_INT { return false; }
                let v = L.c.cvI[cv];
                // a repeated value: the first arm wins, as the tests would
                if !seen.has(v) {
                    ref seen.set(v, true);
                    ref vals.push(v);
                    ref armOf.push(ai);
                }
            }
            pi += 1;
        }
        ai += 1;
    }
    let x = ref L.load(ref L.scalarOf(st), sp);
    var bodies = List<int>();
    ai = 0;
    while ai < n {
        ref bodies.push(ref L.newBlock());
        ai += 1;
    }
    var def = -1;
    if wild >= 0 { def = bodies[wild]; } else { def = ref L.newBlock(); }
    if L.fs.b >= 0 {
        let b = L.fs.b;
        L.m.funcs[L.fs.fi].bKind[b] = ir.BLOCK_SWITCH;
        L.m.funcs[L.fs.fi].bPos[b] = L.fs.pos;
        ref L.m.funcs[L.fs.fi].setControl(b, x);
        let xt = L.m.funcs[L.fs.fi].vType[x];
        var i = 0;
        while i < vals.len() {
            ref L.m.funcs[L.fs.fi].bSwitchVals[b].push(ir.normInt(xt, vals[i]));
            ref L.m.funcs[L.fs.fi].addEdge(b, bodies[armOf[i]]);
            i += 1;
        }
        ref L.m.funcs[L.fs.fi].addEdge(b, def);
        L.fs.b = -1;
    }
    if wild < 0 {
        // exhaustive over the type's values only in theory: unreachable
        ref L.setBlock(def);
        ref L.unreachable();
    }
    ai = 0;
    while ai < n {
        let arm = L.c.tr.kid(m, ai);
        ref L.setBlock(bodies[ai]);
        let ab = L.c.tr.a[arm];
        if L.c.tr.kind[ab] == ast.N_BLOCK {
            if isTail { L.fs.tail = ab; }
            lstmt.branchInto(ref L, ab, dst);
            L.fs.tail = -1;
        } else if dst >= 0 && L.c.tyOf(ab) != types.K_NEVER && L.c.finalType(ab) != types.K_VOID {
            let bm = lstmt.stmtBegin(ref L);
            lexpr.storeMove(ref L, dst, ab);
            lstmt.stmtEnd(ref L, bm, false);
        } else {
            lstmt.exprStmt(ref L, ab);
        }
        ref L.jump(join);
        ai += 1;
    }
    true
}

// scrutDead reports whether nothing reads match scrutinee x (lowered as
// xr) after the match: a temporary, a local at its last use (movable), or,
// when the match is the function's result, a by-value parameter or local of
// the function itself. Its payload may then move out of it; the slot left
// zeroed drops as nothing.
fn scrutDead(ref lower.Lower L, int x, lower.Lval xr, bool isTail) : bool {
    if !xr.agg { return false; }
    if xr.owned { return true; }
    var e = x;
    while L.c.tr.kind[e] == ast.N_PAREN && L.c.conv(e) < 0 { e = L.c.tr.a[e]; }
    let k = L.c.tr.kind[e];
    if k != ast.N_NAME && k != ast.N_SELF { return false; }
    if L.c.conv(e) >= 0 { return false; }
    if k == ast.N_NAME && lexpr.movable(ref L, e) >= 0 { return true; }
    if !isTail || lexpr.deferPending(L) { return false; }
    let s = L.c.nSym[e];
    if s < 0 || L.c.syKind[s] != checker.S_VAR || L.c.syNarrowOf[s] >= 0 { return false; }
    if L.c.syBinding[s] || L.c.syReduce[s] || L.c.syParElem[s] { return false; }
    if L.c.syIsParam[s] && L.c.syMode[s] != ast.M_VALUE { return false; }
    if L.c.syCtx[s] != L.fs.ctx { return false; }
    if L.fs.bind.get(s) >= 0 || L.fs.borrowSyms.get(s) >= 0 { return false; }
    L.fs.locals.get(s) >= 0
}

// moveBinding stores arm body e into dst by moving the payload out of the
// dead scrutinee when e is only a binding of the arm's pattern p, leaving
// the payload zeroed. False (nothing done) otherwise.
fn moveBinding(ref lower.Lower L, int p, int e, int dst) : bool {
    if L.c.tr.kind[p] != ast.N_PNAME || L.c.tr.kind[e] != ast.N_NAME { return false; }
    let s = L.c.nSym[e];
    // a variant's field, or the whole value (v => v; of a nullable, its
    // value, which starts the nullable)
    if s < 0 || !L.c.syBinding[s] || (L.c.nSym2.get(p) != s && !L.c.l1(p).contains(s)) { return false; }
    let bp = L.fs.bind.get(s);
    if bp < 0 { return false; }
    let t = L.c.tyOf(e);
    var path = List<int>();
    if t != L.c.syType[s] || !ref L.isAgg(t) || !ref L.c.needsDrop(t) || !lexpr.plainCopy(ref L, t, ref path) { return false; }
    let wrap = lexpr.wrapConv(L, e);
    if wrap == -2 { return false; }
    let sz = ref L.sizeOf(t);
    if wrap < 0 {
        ref L.memcpy(dst, bp, sz);
        ref L.memzero(bp, sz);
        return true;
    }
    let tmp = ref L.allocaT(t);
    ref L.memcpy(tmp, bp, sz);
    ref L.memzero(bp, sz);
    let out = lexpr.convert(ref L, lower.lv(tmp, true, true), t, wrap);
    lexpr.moveInto(ref L, dst, out, wrap);
    true
}

// patTest branches to yes if pattern p matches the value at sp, else no.
fn patTest(ref lower.Lower L, int p, int st, int sp, int yes, int no) {
    let k = L.c.tr.kind[p];
    if k == ast.N_PWILD {
        ref L.jump(yes);
        return;
    }
    if k == ast.N_PNULL {
        let has = lstmt.nullHas(ref L, sp, st);
        ref L.branch(has, no, yes);
        return;
    }
    if (k == ast.N_PINT || k == ast.N_PSTR || k == ast.N_PLIT) && L.c.ty.kind[st] == types.T_NULLABLE {
        // a value pattern on a nullable (match n { null => .., 0 => .. }):
        // null doesn't match it; a value is compared as the inner type,
        // with the pattern's constant made in that type
        let cv = cconst.constEval(ref L.c, L.c.nRef[p]);
        if cv < 0 {
            ref L.jump(no);
            return;
        }
        let has = lstmt.nullHas(ref L, sp, st);
        let some = ref L.newBlock();
        ref L.branch(has, some, no);
        ref L.setBlock(some);
        let inner = L.c.ty.elem[st];
        if L.c.ty.underRanged(inner) == types.K_STR {
            let lit = lexpr.placeOfLval(ref L, lexpr.constVal(ref L, cv, inner), inner);
            let r = lexpr.call2(ref L, ref L.std("strEq"), sp, lit).v;
            ref L.branch(r, yes, no);
            return;
        }
        let x = ref L.load(ref L.scalarOf(inner), sp);
        let l = lexpr.constVal(ref L, cv, inner).v;
        let c = lexpr.cmpScalars(ref L, 38, inner, x, l);
        ref L.branch(c, yes, no);
        return;
    }
    if k == ast.N_PINT || k == ast.N_PSTR || k == ast.N_PLIT {
        let lx = L.c.nRef[p];
        if L.c.ty.underRanged(st) == types.K_STR {
            let lit = lexpr.placePtr(ref L, lx);
            let r = lexpr.call2(ref L, ref L.std("strEq"), sp, lit).v;
            ref L.branch(r, yes, no);
            return;
        }
        let s = ref L.scalarOf(st);
        let x = ref L.load(s, sp);
        let l = lexpr.scalar(ref L, lx);
        let c = lexpr.cmpScalars(ref L, 38, st, x, l);
        ref L.branch(c, yes, no);
        return;
    }
    if k == ast.N_PRANGE {
        let s = ref L.scalarOf(st);
        let x = ref L.load(s, sp);
        let lo = lexpr.scalar(ref L, L.c.nRef[p]);
        let hi = lexpr.scalar(ref L, L.c.nRef2.get(p));
        let ut = L.c.ty.underRanged(st);
        let c1 = lexpr.cmpScalars(ref L, 41, ut, x, lo);
        let c2 = lexpr.cmpScalars(ref L, if L.c.tr.c[p] == 1 { 40 } else { 30 }, ut, x, hi);
        let both = ref L.emit2(ir.OP_AND, ir.I1, c1, c2);
        ref L.branch(both, yes, no);
        return;
    }
    if k == ast.N_PNAME {
        if L.c.nSym2.get(p) >= 0 {
            if L.c.ty.kind[st] == types.T_NULLABLE {
                let has = lstmt.nullHas(ref L, sp, st);
                ref L.branch(has, yes, no);
                return;
            }
            ref L.jump(yes);
            return;
        }
        let vr = L.c.nRef[p];
        if vr < 0 {
            ref L.jump(no);
            return;
        }
        let tag = ref L.load(ir.I32, sp);
        let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
        let c = lstmt.icmp(ref L, ir.PRED_EQ, tag, iv);
        ref L.branch(c, yes, no);
        return;
    }
    ref L.jump(no);
}

fn bindPat(ref lower.Lower L, int p, int st, int sp) {
    if L.c.tr.kind[p] != ast.N_PNAME { return; }
    let all = L.c.nSym2.get(p);
    if all >= 0 {
        ref L.fs.bind.put(all, sp);
        return;
    }
    let vr = L.c.nRef[p];
    if vr < 0 { return; }
    let syms = L.c.l1(p);
    let nf = L.c.ty.vFields[vr].len();
    var i = 0;
    while i < syms.len() {
        let s = syms[i];
        if s >= 0 && i >= nf && L.c.syType[s] == types.K_VOID {
            ref L.fs.bind.put(s, ref L.alloca(8, 8));
        } else if s >= 0 && i < nf {
            let off = ref L.variantFieldOffset(vr, i);
            ref L.fs.bind.put(s, ref L.ptrAdd(sp, off));
        }
        i += 1;
    }
}

// ---------------------------------------------------------------- conversions

fn conversionExpr(ref lower.Lower L, int call) : lower.Lval {
    let to = L.c.nRef[call];
    let x = L.c.l1(call)[0];
    let from = L.c.finalType(x);
    if from == types.K_UINT || from == types.K_UFLOAT {
        let cv = cconst.constEval(ref L.c, x);
        if cv >= 0 { return lexpr.constVal(ref L, cv, to); }
    }
    if ref L.isAgg(from) || ref L.isAgg(to) { return lexpr.expr(ref L, x); }
    let v = lexpr.scalar(ref L, x);
    let isRanged = L.c.ty.kind[to] == types.T_RANGED;
    var tb = L.c.ty.numBase(to);
    var fb = L.c.ty.numBase(from);
    if L.checks && L.c.ty.isInt(tb) && (L.c.ty.isNumeric(fb) || fb == types.K_CHAR || fb == types.K_BOOL) && !widens(fb, tb) {
        convCheck(ref L, v, fb, tb, isRanged ? tb : to);
    }
    var res = -1;
    if fb == types.K_BOOL {
        let st = ref L.scalarOf(tb);
        res = ref L.emit1(ir.OP_ZEXT, st, v);
    } else {
        var fb2 = fb;
        var tb2 = tb;
        if fb2 == types.K_CHAR { fb2 = types.K_U32; }
        if tb2 == types.K_CHAR { tb2 = types.K_U32; }
        res = lexpr.numCast(ref L, v, fb2, tb2);
    }
    if isRanged { return scal(lexpr.rangedCheck(ref L, to, res, tb)); }
    scal(res)
}

// widens reports whether every value of integer type from fits in to.
fn widens(int from, int to) : bool {
    var fk = from;
    var tk = to;
    if fk == types.K_BOOL { return true; }
    if fk == types.K_CHAR { fk = types.K_U32; }
    if tk == types.K_CHAR { tk = types.K_U32; }
    if !types.isIntKind(fk) || !types.isIntKind(tk) { return false; }
    let flo = types.intLo(fk);
    let tlo = types.intLo(tk);
    let fhi = types.intHi(fk);
    let thi = types.intHi(tk);
    // the u64 upper bound is -1 (2^64 - 1)
    let hiOk = if thi == -1 { true } else if fhi == -1 { false } else { fhi <= thi };
    flo >= tlo && hiOk
}

// convCheck panics when v (of type from) does not fit in integer type to.
fn convCheck(ref lower.Lower L, int v, int from, int to, int display) {
    let k = L.c.ty.kindOf(to);
    let lo = types.intLo(k);
    let hi = types.intHi(k);
    let bad = ref L.newBlock();
    let ok = ref L.newBlock();
    var cond = -1;
    let vt = L.vtype(v);
    if ir.isFloat(vt) {
        // the value truncates toward zero, so it fits while lo - 1 < v <
        // hi + 1. hi + 1 is a power of two (exact); lo - 1 is exact for
        // the small types, and for i64 (or i32 in f32) no float lies
        // between lo - 1 and lo, so v >= lo is the same test
        let lo1 = f64(lo) - 1.0;
        let exact = lo1 != f64(lo) && (vt != ir.F32 || f64(f32(lo1)) == lo1);
        let lf = ref L.fconst(vt, if exact { lo1 } else { f64(lo) });
        let hf = ref L.fconst(vt, lexpr.uintToF64(hi) + 1.0);
        let c1 = lstmt.fcmp(ref L, if exact { ir.PRED_FGT } else { ir.PRED_FGE }, v, lf);
        let c2 = lstmt.fcmp(ref L, ir.PRED_FLT, v, hf);
        let inr = ref L.emit2(ir.OP_AND, ir.I1, c1, c2);
        cond = ref L.emit1(ir.OP_NOT, ir.I1, inr);
    } else {
        let w = lstmt.toI64(ref L, v, from);
        if L.c.ty.isSigned(from) {
            let lv = ref L.i64(lo);
            var c1 = lstmt.icmp(ref L, ir.PRED_SLT, w, lv);
            var c2 = -1;
            if hi == -1 {
                c2 = ref L.iconst(ir.I1, 0);
            } else {
                let hv = ref L.i64(hi);
                c2 = lstmt.icmp(ref L, ir.PRED_SGT, w, hv);
            }
            if k == types.K_U64 {
                let z = ref L.i64(0);
                c1 = lstmt.icmp(ref L, ir.PRED_SLT, w, z);
            }
            cond = ref L.emit2(ir.OP_OR, ir.I1, c1, c2);
        } else {
            let hv = ref L.i64(hi);
            cond = lstmt.icmp(ref L, ir.PRED_UGT, w, hv);
        }
    }
    ref L.branch(cond, bad, ok);
    ref L.setBlock(bad);
    lexpr.panicMsg(ref L, "value does not fit in {L.c.typeStr(display)}");
    ref L.setBlock(ok);
}

// ---------------------------------------------------------------- builtins

fn arg0(ref lower.Lower L, int call) : int { L.c.l1(call)[0] }

fn builtinCall(ref lower.Lower L, int call) : lower.Lval {
    let b = L.c.nStr.get(call);
    let recv = L.c.nRecv.get(call);
    if b == "str" {
        let t = L.c.finalType(recv);
        let p = lexpr.placePtr(ref L, recv);
        return owned(lexpr.formatToStr(ref L, t, p));
    }
    if b == "hash" {
        let t = L.c.finalType(recv);
        let p = lexpr.placePtr(ref L, recv);
        return scal(hashAt(ref L, t, p));
    }
    if b == "bytes" {
        let st = L.c.finalType(recv);
        let at = ref L.c.ty.mkArray(L.c.ty.sSize[L.c.ty.info[st]], types.K_U8);
        let out = ref L.allocaT(at);
        let p = lexpr.placePtr(ref L, recv);
        callGlue2(ref L, "bytes", st, out, p);
        return owned(out);
    }
    if b == "fromBytes" { return fromBytes(ref L, call); }
    if b == "wrap" || b == "clamp" || b == "check" { return wrapClampCheck(ref L, call); }
    intrinsic(ref L, call)
}

fn fromBytes(ref lower.Lower L, int call) : lower.Lval {
    let st = L.c.nRef[call];
    let rt = L.c.tyOf(call);
    let x = arg0(ref L, call);
    let xt = L.c.finalType(x);
    var ptr = -1;
    var n = -1;
    let pl = lexpr.placePtr(ref L, x);
    if L.c.ty.kind[xt] == types.T_ARRAY {
        ptr = pl;
        n = ref L.i64(L.c.ty.n[xt]);
    } else {
        var sp = pl;
        let as = ccall.findMethodQuiet(ref L.c, xt, "asSlice");
        if as >= 0 {
            var args = List<int>();
            ref args.push(pl);
            sp = lexpr.placeOfLval(ref L, callFiVals(ref L, as, args), L.c.fiRet[as]);
        }
        ptr = ref L.load(ir.PTR, sp);
        let p8 = ref L.ptrAdd(sp, 8);
        n = ref L.load(ir.I64, p8);
    }
    let size = L.c.ty.sSize[L.c.ty.info[st]];
    let out = ref L.allocaT(rt);
    let short = ref L.newBlock();
    let ok = ref L.newBlock();
    let join = ref L.newBlock();
    let sv = ref L.i64(size);
    let c = lstmt.icmp(ref L, ir.PRED_SLT, n, sv);
    ref L.branch(c, short, ok);
    ref L.setBlock(short);
    let one = ref L.iconst(ir.I32, 1);
    ref L.store(out, one);
    let eo = errOff(ref L, rt);
    let ep = ref L.ptrAdd(out, eo);
    let z = ref L.iconst(ir.I32, 0);
    ref L.store(ep, z);
    ref L.jump(join);
    ref L.setBlock(ok);
    let z2 = ref L.iconst(ir.I32, 0);
    ref L.store(out, z2);
    let oo = okOff(ref L, rt);
    let op = ref L.ptrAdd(out, oo);
    callGlue2(ref L, "frombytes", st, op, ptr);
    // a bool, enum or ranged field whose bytes are not a value of its
    // type makes it Err(BadData)
    let f0 = ref L.iconst(ir.I1, 0);
    let bad = bytesInvalid(ref L, st, op, 0, f0);
    if bad != f0 {
        let badB = ref L.newBlock();
        let goodB = ref L.newBlock();
        ref L.branch(bad, badB, goodB);
        ref L.setBlock(badB);
        let one2 = ref L.iconst(ir.I32, 1);
        ref L.store(out, one2);
        let ep2 = ref L.ptrAdd(out, eo);
        let bd = ref L.iconst(ir.I32, 1);    // DecodeError.BadData
        ref L.store(ep2, bd);
        ref L.jump(join);
        ref L.setBlock(goodB);
    }
    ref L.jump(join);
    ref L.setBlock(join);
    owned(out)
}

// bytesInvalid ORs into bad a test that the decoded value of type t at
// p + off is not a value of t: a bool other than 0 or 1, an enum tag no
// variant has, or a ranged value out of its range (NaN for floats). It
// returns bad unchanged when t can hold any bytes.
fn bytesInvalid(ref lower.Lower L, int t, int p, int off, int bad) : int {
    let k = L.c.ty.kind[t];
    if k == types.T_STRUCT {
        var r = bad;
        for f in L.c.ty.sFields[L.c.ty.info[t]].clone() {
            let fo = ref L.fieldOffset(t, f);
            r = bytesInvalid(ref L, L.c.ty.fType[f], p, off + fo, r);
        }
        return r;
    }
    if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var r = bad;
        var i = 0;
        while i < L.c.ty.n[t] {
            r = bytesInvalid(ref L, el, p, off + i * es, r);
            i += 1;
        }
        return r;
    }
    if k == types.T_DISTINCT { return bytesInvalid(ref L, L.c.ty.elem[t], p, off, bad); }
    var c = -1;
    if t == types.K_BOOL {
        let q = ref L.ptrAdd(p, off);
        let x = ref L.load(ir.I8, q);
        let one = ref L.iconst(ir.I8, 1);
        c = lstmt.icmp(ref L, ir.PRED_UGT, x, one);
    } else if k == types.T_ENUM && !L.c.ty.hasPayload(t) {
        let sc = ref L.scalarOf(t);
        if sc < 0 { return bad; }
        let q = ref L.ptrAdd(p, off);
        let x = ref L.load(sc, q);
        var ok = ref L.iconst(ir.I1, 0);
        for vr in L.c.ty.enumVariants(t) {
            let iv = ref L.iconst(sc, L.c.ty.vIndex[vr]);
            let e = lstmt.icmp(ref L, ir.PRED_EQ, x, iv);
            ok = ref L.emit2(ir.OP_OR, ir.I1, ok, e);
        }
        c = ref L.emit1(ir.OP_NOT, ir.I1, ok);
    } else if k == types.T_RANGED {
        let ri = L.c.ty.info[t];
        let base = L.c.ty.elem[t];
        let sc = ref L.scalarOf(base);
        if sc < 0 { return bad; }
        let q = ref L.ptrAdd(p, off);
        let x = ref L.load(sc, q);
        if L.c.ty.rIsF[ri] {
            let lo = ref L.fconst(sc, L.c.ty.rFLo[ri]);
            let hi = ref L.fconst(sc, L.c.ty.rFHi[ri]);
            let ge = lstmt.fcmp(ref L, ir.PRED_FGE, x, lo);
            let le = lstmt.fcmp(ref L, ir.PRED_FLE, x, hi);
            let inr = ref L.emit2(ir.OP_AND, ir.I1, ge, le);
            c = ref L.emit1(ir.OP_NOT, ir.I1, inr);
        } else {
            let w = lstmt.toI64(ref L, x, base);
            let lo = ref L.i64(L.c.ty.rLo[ri]);
            let hi = ref L.i64(L.c.ty.rHi[ri]);
            let signed = L.c.ty.isSigned(base);
            let c1 = lstmt.icmp(ref L, if signed { ir.PRED_SLT } else { ir.PRED_ULT }, w, lo);
            let c2 = lstmt.icmp(ref L, if signed { ir.PRED_SGT } else { ir.PRED_UGT }, w, hi);
            c = ref L.emit2(ir.OP_OR, ir.I1, c1, c2);
        }
    }
    if c < 0 { return bad; }
    ref L.emit2(ir.OP_OR, ir.I1, bad, c)
}

fn wrapClampCheck(ref lower.Lower L, int call) : lower.Lval {
    let to = L.c.nRef[call];
    let x = arg0(ref L, call);
    let from = L.c.finalType(x);
    let v = lexpr.scalar(ref L, x);
    let tst = ref L.scalarOf(to);
    var f64 lo = 0.0;
    var f64 hi = 0.0;
    var ilo = 0;
    var ihi = 0;
    let isF = L.c.ty.isFloat(to);
    let b = L.c.nStr.get(call);
    if L.c.ty.kind[to] == types.T_RANGED {
        let ri = L.c.ty.info[to];
        if L.c.ty.rIsF[ri] {
            lo = L.c.ty.rFLo[ri];
            hi = L.c.ty.rFHi[ri];
        } else {
            ilo = L.c.ty.rLo[ri];
            ihi = L.c.ty.rHi[ri];
        }
    } else if L.c.ty.isInt(to) {
        let k = L.c.ty.kindOf(L.c.ty.numBase(to));
        ilo = types.intLo(k);
        let h = types.intHi(k);
        ihi = if h == -1 { 9223372036854775807 } else { h };
        // from a float, u64's top is 2^64 - 1 (all bits set)
        if h == -1 && ir.isFloat(L.vtype(v)) { ihi = -1; }
    } else {
        lo = core.bitcast<f64>(-4503599627370497);
        hi = core.bitcast<f64>(9218868437227405311);
    }
    let nb = L.c.ty.numBase(to);
    if b == "wrap" { return scal(lexpr.numCast(ref L, v, from, nb)); }
    var below = -1;
    var above = -1;
    var inner = -1;
    let vt = L.vtype(v);
    if b == "clamp" && !isF && ir.isFloat(vt) {
        // A float clamped to an integer type whose bounds a float type holds
        // exactly (f32 up to 2^24, f64 up to 2^53; the value's own type
        // when it does): clamping to integer bounds and truncating toward
        // zero commute, so this is the larger of the value and the low
        // bound (the low bound for NaN: the compare is false), the smaller
        // of that and the high bound, and one conversion that is never out
        // of range. On x86-64 the selects are maxss and minss.
        let wide = vt == ir.F64 || ilo < -16777216 || ihi > 16777216;
        let lim = if wide { 9007199254740992 } else { 16777216 };
        if ilo <= ihi && ilo >= -lim && ihi <= lim {
            let ct = if wide { ir.F64 } else { ir.F32 };
            var cv = v;
            if ct != vt { cv = ref L.emit1(ir.OP_FPEXT, ir.F64, v); }
            let lc = ref L.fconst(ct, f64(ilo));
            let gt = lstmt.fcmp(ref L, ir.PRED_FGT, cv, lc);
            let c1 = ref L.emit3(ir.OP_SELECT, ct, gt, cv, lc);
            let hc = ref L.fconst(ct, f64(ihi));
            let lt = lstmt.fcmp(ref L, ir.PRED_FLT, c1, hc);
            let c2 = ref L.emit3(ir.OP_SELECT, ct, lt, c1, hc);
            return scal(lexpr.numCast(ref L, c2, if wide { types.K_F64 } else { types.K_F32 }, nb));
        }
    }
    if isF || ir.isFloat(vt) {
        var fv = v;
        if !ir.isFloat(vt) { fv = lexpr.numCast(ref L, v, from, types.K_F64); } else if vt == ir.F32 { fv = ref L.emit1(ir.OP_FPEXT, ir.F64, v); }
        // below is !(fv >= lo), so NaN counts as below: check refuses it
        // and clamp gives the low bound. To an integer, values truncate
        // toward zero, so with lo <= 0 fv fits down to just above lo - 1
        // (as convCheck tests; lo - 1 is exact unless lo is int's minimum,
        // where no f64 lies between lo - 1 and lo)
        var lof = if isF { lo } else { f64(ilo) };
        var lpred = ir.PRED_FGE;
        if !isF && ilo <= 0 && f64(ilo) - 1.0 != f64(ilo) {
            lof = f64(ilo) - 1.0;
            lpred = ir.PRED_FGT;
        }
        let lc = ref L.fconst(ir.F64, lof);
        let ge = lstmt.fcmp(ref L, lpred, fv, lc);
        below = ref L.emit1(ir.OP_NOT, ir.I1, ge);
        if isF {
            let hc = ref L.fconst(ir.F64, hi);
            above = lstmt.fcmp(ref L, ir.PRED_FGT, fv, hc);
            if b == "clamp" {
                let lc2 = ref L.fconst(ir.F64, lo);
                let c1 = ref L.emit3(ir.OP_SELECT, ir.F64, below, lc2, fv);
                let hc2 = ref L.fconst(ir.F64, hi);
                let c2 = ref L.emit3(ir.OP_SELECT, ir.F64, above, hc2, c1);
                return scal(lexpr.numCast(ref L, c2, types.K_F64, nb));
            }
            inner = lexpr.numCast(ref L, fv, types.K_F64, nb);
        } else {
            // to an integer: values truncate, so fv fits while it is below
            // hi + 1 (2^63 for int and 2^64 for u64, both exact, where
            // f64(hi) itself rounds up past the top)
            // (a ranged type whose top is below zero fits up to hi itself:
            // values above it truncate up toward zero)
            if L.c.ty.kind[to] == types.T_RANGED && ihi < 0 {
                let hc = ref L.fconst(ir.F64, f64(ihi));
                above = lstmt.fcmp(ref L, ir.PRED_FGT, fv, hc);
            } else {
                let hc = ref L.fconst(ir.F64, lexpr.uintToF64(ihi) + 1.0);
                above = lstmt.fcmp(ref L, ir.PRED_FGE, fv, hc);
            }
            // converted only in range: out-of-range values convert as lo
            let out = ref L.emit2(ir.OP_OR, ir.I1, below, above);
            let lc2 = ref L.fconst(ir.F64, f64(ilo));
            let safe = ref L.emit3(ir.OP_SELECT, ir.F64, out, lc2, fv);
            let conv = lexpr.numCast(ref L, safe, types.K_F64, nb);
            if b == "clamp" {
                let hv = ref L.iconst(tst, ihi);
                return scal(ref L.emit3(ir.OP_SELECT, tst, above, hv, conv));
            }
            inner = conv;
        }
    } else {
        let toIsU64 = L.c.ty.kind[to] != types.T_RANGED && L.c.ty.kindOf(L.c.ty.numBase(to)) == types.K_U64;
        let w = lstmt.toI64(ref L, v, from);
        if L.c.ty.isSigned(from) || !L.c.ty.isInt(from) {
            let lv = ref L.i64(ilo);
            below = lstmt.icmp(ref L, ir.PRED_SLT, w, lv);
            if toIsU64 {
                above = ref L.iconst(ir.I1, 0);
            } else {
                let hv = ref L.i64(ihi);
                above = lstmt.icmp(ref L, ir.PRED_SGT, w, hv);
            }
        } else {
            below = ref L.iconst(ir.I1, 0);
            if ilo > 0 {
                let lv = ref L.i64(ilo);
                below = lstmt.icmp(ref L, ir.PRED_ULT, w, lv);
            }
            if toIsU64 {
                above = ref L.iconst(ir.I1, 0);
                ihi = -1;
            } else if ihi < 0 {
                above = ref L.iconst(ir.I1, 1);
            } else {
                let hv = ref L.i64(ihi);
                above = lstmt.icmp(ref L, ir.PRED_UGT, w, hv);
            }
        }
        if b == "clamp" {
            let lv = ref L.i64(ilo);
            let c1 = ref L.emit3(ir.OP_SELECT, ir.I64, below, lv, w);
            let hv = ref L.i64(ihi);
            let c2 = ref L.emit3(ir.OP_SELECT, ir.I64, above, hv, c1);
            if tst == ir.I64 { return scal(c2); }
            return scal(ref L.emit1(ir.OP_TRUNC, tst, c2));
        }
        inner = w;
        if tst != ir.I64 { inner = ref L.emit1(ir.OP_TRUNC, tst, w); }
    }
    // check: T ! RangeError
    let rt = L.c.tyOf(call);
    let out = ref L.allocaT(rt);
    let bad = ref L.emit2(ir.OP_OR, ir.I1, below, above);
    let badB = ref L.newBlock();
    let okB = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(bad, badB, okB);
    ref L.setBlock(badB);
    let one = ref L.iconst(ir.I32, 1);
    ref L.store(out, one);
    let eo = errOff(ref L, rt);
    let ep = ref L.ptrAdd(out, eo);
    let z = ref L.iconst(ir.I32, 0);
    ref L.store(ep, z);
    ref L.jump(join);
    ref L.setBlock(okB);
    let z2 = ref L.iconst(ir.I32, 0);
    ref L.store(out, z2);
    let oo = okOff(ref L, rt);
    let op = ref L.ptrAdd(out, oo);
    ref L.store(op, inner);
    ref L.jump(join);
    ref L.setBlock(join);
    owned(out)
}

fn hashAt(ref lower.Lower L, int t, int p) : int {
    let st = ref L.scalarOf(t);
    if st >= 0 {
        var v = ref L.load(st, p);
        var args = List<int>();
        if ir.isFloat(st) {
            if st == ir.F32 { v = ref L.emit1(ir.OP_FPEXT, ir.F64, v); }
            ref args.push(v);
            return callFiVals(ref L, ref L.std("hashF64"), args).v;
        }
        ref args.push(lstmt.toI64(ref L, v, types.K_U64));
        return callFiVals(ref L, ref L.std("hashU64"), args).v;
    }
    if t == types.K_STR {
        var args = List<int>();
        ref args.push(p);
        return callFiVals(ref L, ref L.std("strHash"), args).v;
    }
    callGlue(ref L, "hash", t, p)
}

// fa is argument i of an intrinsic call as a scalar (Go's a(i)).
fn fa(ref lower.Lower L, int call, int i) : int { lexpr.scalar(ref L, L.c.l1(call)[i]) }

fn elemSize(ref lower.Lower L, int call, int i) : int {
    let pt = L.c.finalType(L.c.l1(call)[i]);
    let el = L.c.ty.elem[pt];
    let s = ref L.sizeOf(el);
    if el == types.K_VOID { return 1; }
    s
}

fn idxAddr(ref lower.Lower L, int call, int pi, int ii) : int {
    let p = fa(ref L, call, pi);
    let i = fa(ref L, call, ii);
    let es = ref L.i64(elemSize(ref L, call, pi));
    let off = ref L.emit2(ir.OP_MUL, ir.I64, i, es);
    ref L.emit2(ir.OP_PTRADD, ir.PTR, p, off)
}

// HeapFn is what an allocation calls: the C library's malloc, calloc,
// realloc or free (f, an import), or the matching static function of the
// program's allocator (fi; checker.allocT), with calloc's two arguments
// multiplied for allocZeroed.
struct HeapFn {
    int f;
    int fi;
    bool calloc;
}

fn heapFn(ref lower.Lower L, str name) : HeapFn {
    let t = L.c.allocT;
    if t < 0 {
        var ps = List<int>();
        var ret = ir.PTR;
        if name == "malloc" {
            ref ps.push(ir.I64);
        } else if name == "calloc" {
            ref ps.push(ir.I64);
            ref ps.push(ir.I64);
        } else if name == "realloc" {
            ref ps.push(ir.PTR);
            ref ps.push(ir.I64);
        } else {
            ref ps.push(ir.PTR);
            ret = ir.VOID;
        }
        return HeapFn { f: ref L.libc(name, ps, ret), fi: -1, calloc: false };
    }
    let m = match name {
        "malloc" => "alloc",
        "calloc" => "allocZeroed",
        "realloc" => "realloc",
        _ => "free",
    };
    let cs = ccall.staticCands(ref L.c, t, m);
    let fi = ref L.c.instFn(cs.fd[0], cs.env[0], ccall.selfFor(cs, 0, t), cs.fd[0]);
    ref L.c.drain();
    HeapFn { f: -1, fi: fi, calloc: name == "calloc" }
}

fn heapCall(ref lower.Lower L, view HeapFn h, view List<int> args) : int {
    if h.fi < 0 { return ref L.callC(h.f, args); }
    if h.calloc {
        let n = ref L.emit2(ir.OP_MUL, ir.I64, args[0], args[1]);
        return callFiVals(ref L, h.fi, one1(n)).v;
    }
    callFiVals(ref L, h.fi, args).v
}

// isHeapExtern reports whether fi is std.core's malloc, calloc, realloc
// or free, which go to the program's allocator (core.cMalloc and friends
// are the C library's whatever the allocator).
fn isHeapExtern(ref lower.Lower L, int fi) : bool {
    if L.c.allocT < 0 { return false; }
    let fd = L.c.fiDecl[fi];
    let n = L.c.tr.s[fd];
    if n != "malloc" && n != "calloc" && n != "realloc" && n != "free" { return false; }
    let m = L.c.modOf(fd);
    m >= 0 && L.c.mName[m] == "std.core" && ldebug.cNameOf(ref L, fd) == ""
}

fn one1(int a) : List<int> {
    var l = List<int>();
    ref l.push(a);
    l
}

fn two(int a, int b) : List<int> {
    var l = List<int>();
    ref l.push(a);
    ref l.push(b);
    l
}

fn i1const(ref lower.Lower L, bool b) : int { ref L.iconst(ir.I1, if b { 1 } else { 0 }) }

// limbOp lowers core.mulWide to (UMulH, Mul) and core.addCarry and
// core.subBorrow to an add or subtract and unsigned compares, with no
// branches: the carry (borrow) in is 0 or 1, and at most one of the two
// steps can carry. The backends recognize these shapes and keep the
// carries in the flags (mbe/isel_carry.bi).
fn limbOp(ref lower.Lower L, int call, view str b) : lower.Lval {
    let x = fa(ref L, call, 0);
    let y = fa(ref L, call, 1);
    var r0 = -1;
    var r1 = -1;
    if b == "core.mulWide" {
        r1 = ref L.emit2(ir.OP_MUL, ir.I64, x, y);
        r0 = ref L.emit2(ir.OP_UMULH, ir.I64, x, y);
    } else {
        let cin = fa(ref L, call, 2);
        var c1 = -1;
        var c2 = -1;
        if b == "core.addCarry" {
            let s1 = ref L.emit2(ir.OP_ADD, ir.I64, x, y);
            c1 = lstmt.icmp(ref L, ir.PRED_ULT, s1, x);
            r0 = ref L.emit2(ir.OP_ADD, ir.I64, s1, cin);
            c2 = lstmt.icmp(ref L, ir.PRED_ULT, r0, s1);
        } else {
            let d1 = ref L.emit2(ir.OP_SUB, ir.I64, x, y);
            c1 = lstmt.icmp(ref L, ir.PRED_ULT, x, y);
            r0 = ref L.emit2(ir.OP_SUB, ir.I64, d1, cin);
            c2 = lstmt.icmp(ref L, ir.PRED_ULT, d1, cin);
        }
        let z1 = ref L.emit1(ir.OP_ZEXT, ir.I64, c1);
        let z2 = ref L.emit1(ir.OP_ZEXT, ir.I64, c2);
        r1 = ref L.emit2(ir.OP_OR, ir.I64, z1, z2);
    }
    let t = L.c.tyOf(call);
    let tmp = ref L.allocaT(t);
    let p0 = ref L.ptrAdd(tmp, ref L.tupleOffset(t, 0));
    ref L.store(p0, r0);
    let p1 = ref L.ptrAdd(tmp, ref L.tupleOffset(t, 1));
    ref L.store(p1, r1);
    lower.lv(tmp, true, true)
}

// bitOp lowers core.clz, core.ctz (an int) and core.bswap to Clz, Ctz and
// Bswap, which take i32 and i64: an i8 or i16 is zero-extended to an i32
// first, with a one bit just above it for Ctz (so 0 gives its width), the
// surplus leading zeros taken off Clz's count and Bswap's result shifted
// back down.
fn bitOp(ref lower.Lower L, int call, view str b) : lower.Lval {
    var x = fa(ref L, call, 0);
    let t = L.vtype(x);
    let w = ir.bits(t);
    if b == "core.bswap" && t == ir.I8 { return scal(x); }
    var it = t;
    if w < 32 {
        it = ir.I32;
        x = ref L.emit1(ir.OP_ZEXT, ir.I32, x);
        if b == "core.ctz" { x = ref L.emit2(ir.OP_OR, ir.I32, x, ref L.iconst(ir.I32, 1 << w)); }
    }
    let op = if b == "core.clz" { ir.OP_CLZ } else if b == "core.ctz" { ir.OP_CTZ } else { ir.OP_BSWAP };
    var r = ref L.emit1(op, it, x);
    if b == "core.bswap" {
        if w < 32 {
            r = ref L.emit2(ir.OP_LSHR, ir.I32, r, ref L.iconst(ir.I32, 32 - w));
            r = ref L.emit1(ir.OP_TRUNC, t, r);
        }
        return scal(r);
    }
    if w < 32 && b == "core.clz" { r = ref L.emit2(ir.OP_SUB, ir.I32, r, ref L.iconst(ir.I32, 32 - w)); }
    if it == ir.I32 { r = ref L.emit1(ir.OP_ZEXT, ir.I64, r); }
    scal(r)
}

// simdType is the vector type of SIMD struct type t (u32x4: I32X4, u32x8:
// I32X8, f32x4: F32X4, f64x2: F64X2).
fn simdType(ref lower.Lower L, int t) : int {
    let fs = L.c.ty.structFields(t);
    if fs.len() == 8 { return ir.I32X8; }
    if fs.len() == 2 { return ir.F64X2; }
    if L.c.ty.fType[fs[0]] == types.K_F32 { return ir.F32X4; }
    ir.I32X4
}

// simdLaneBytes is the size of one lane of vector type vt.
fn simdLaneBytes(int vt) : int { if ir.elemType(vt) == ir.F64 { 8 } else { 4 } }

// simdVal is the vector value of SIMD struct argument i of call: the
// struct's fields, loaded one by one (so SROA still splits the struct) and
// built into a vector. Combine folds a VBuild of the lanes of one vector
// back into that vector, so chains of core.simd* operations keep their
// values in vector registers.
fn simdVal(ref lower.Lower L, int call, int i) : int {
    let x = L.c.l1(call)[i];
    let vt = simdType(ref L, L.c.finalType(x));
    let r = lexpr.expr(ref L, x);
    var ls = List<int>();
    let et = ir.elemType(vt);
    let lb = simdLaneBytes(vt);
    var k = 0;
    while k < ir.lanes(vt) {
        let p = ref L.ptrAdd(r.v, lb * k);
        ref ls.push(ref L.load(et, p));
        k += 1;
    }
    ref L.emit(ir.OP_VBUILD, vt, ls)
}

// simdOut stores vector x into a new SIMD struct, lane by lane.
fn simdOut(ref lower.Lower L, int call, int x) : lower.Lval {
    let t = L.c.tyOf(call);
    let tmp = ref L.allocaT(t);
    let vt = simdType(ref L, t);
    let et = ir.elemType(vt);
    let lb = simdLaneBytes(vt);
    var k = 0;
    while k < ir.lanes(vt) {
        let e = ref L.emit1(ir.OP_VEXTRACT, et, x);
        ref L.setAux(e, k);
        let p = ref L.ptrAdd(tmp, lb * k);
        ref L.store(p, e);
        k += 1;
    }
    lower.lv(tmp, true, true)
}

// stackAllocOp lowers core.stackAlloc(n): n bytes of the calling
// function's stack frame, released when it returns (C's alloca), where
// the backend moves the stack pointer for it (Linux and OSMX).
// Elsewhere it is heap memory that is never freed. The function is not
// inlined: the memory would outlive the call.
fn stackAllocOp(ref lower.Lower L, int call) : lower.Lval {
    let n = fa(ref L, call, 0);
    if stackAllocTarget(L.c.targetOS(), L.c.targetArch()) {
        L.m.funcs[L.fs.fi].noInline = true;
        return scal(ref L.emit1(ir.OP_STACKALLOC, ir.PTR, n));
    }
    let m = heapFn(ref L, "malloc");
    scal(heapCall(ref L, m, one1(n)))
}

// stackAllocTarget: where the backends' M_STACKALLOC serves it. On
// OSMX (Microsoft x64 calls to C, as on Windows) it needs no stack probes:
// any page of a program's stack area faults in (a fiber stack's guard page
// is as on Linux), and nothing reads unwind tables. Windows needs both,
// and macOS has not been tried (#860).
fn stackAllocTarget(view str os_, view str arch) : bool { (arch == "amd64" || arch == "arm64") && (os_ == "linux" || os_ == "osmx") }

// cpuOp lowers core.cpuid and core.xgetbv to a CPUID value; off x86-64
// (arm64) they are 0.
fn cpuOp(ref lower.Lower L, int call, view str b) : lower.Lval {
    let x = fa(ref L, call, 0);
    if !L.simd || L.c.targetArch() == "arm64" { return scal(ref L.iconst(ir.I32, 0)); }
    if b == "core.xgetbv" {
        let z = ref L.iconst(ir.I32, 0);
        let v = ref L.emit2(ir.OP_CPUID, ir.I32, x, z);
        ref L.setAux(v, 4);
        return scal(v);
    }
    let y = fa(ref L, call, 1);
    let r = fa(ref L, call, 2);
    let v = ref L.emit2(ir.OP_CPUID, ir.I32, x, y);
    ref L.setAux(v, L.m.funcs[L.fs.fi].constInt(r));
    scal(v)
}

// simdOp lowers the core.simd* intrinsics (ccall.simdIntrinsic): the
// lane-wise ops and shuffles of 32-bit lanes to the IR's own ops, the
// rest to a VOp (ccall.simdVop), a cast to nothing.
fn simdOp(ref lower.Lower L, int call, view str b) : lower.Lval {
    if b == "core.simdNative" { return scal(i1const(ref L, L.simd)); }
    if b == "core.simdLoad" {
        let p = fa(ref L, call, 0);
        return simdOut(ref L, call, ref L.load(simdType(ref L, L.c.tyOf(call)), p));
    }
    if b == "core.simdStore" {
        let p = fa(ref L, call, 0);
        let x = simdVal(ref L, call, 1);
        ref L.store(p, x);
        return none();
    }
    if b == "core.simdLoad64" {
        // an i64 load the from64 VOp puts in the low half
        let p = fa(ref L, call, 0);
        let w = ref L.load(ir.I64, p);
        let r = ref L.emit1(ir.OP_VOP, ir.I32X4, w);
        ref L.setAux(r, ir.VOP_FROM64);
        return simdOut(ref L, call, r);
    }
    if b == "core.simdStore64" {
        let p = fa(ref L, call, 0);
        let x = simdVal(ref L, call, 1);
        let w = ref L.emit1(ir.OP_VOP, ir.I64, x);
        ref L.setAux(w, ir.VOP_TO64);
        ref L.store(p, w);
        return none();
    }
    if b == "core.simdFSplat" {
        let s = fa(ref L, call, 0);
        let vt = simdType(ref L, L.c.tyOf(call));
        return simdOut(ref L, call, ref L.emit1(ir.OP_VSPLAT, vt, s));
    }
    let x = simdVal(ref L, call, 0);
    if b.startsWith("core.simdF") {
        // lane-wise IEEE float operations: the IR's own float ops on the
        // F32X4/F64X2 vector, which every backend lowers lane for lane
        let vt = L.m.funcs[L.fs.fi].vType[x];
        if b == "core.simdFSqrt" { return simdOut(ref L, call, ref L.emit1(ir.OP_FSQRT, vt, x)); }
        if b == "core.simdFAbs" { return simdOut(ref L, call, ref L.emit1(ir.OP_FABS, vt, x)); }
        if b == "core.simdFNeg" { return simdOut(ref L, call, ref L.emit1(ir.OP_FNEG, vt, x)); }
        let y = simdVal(ref L, call, 1);
        let op = if b == "core.simdFAdd" { ir.OP_FADD } else if b == "core.simdFSub" { ir.OP_FSUB }
        else if b == "core.simdFMul" { ir.OP_FMUL } else if b == "core.simdFDiv" { ir.OP_FDIV }
        else if b == "core.simdFMin" { ir.OP_FMIN } else { ir.OP_FMAX };
        return simdOut(ref L, call, ref L.emit2(op, vt, x, y));
    }
    // a cast keeps the bits: the vector goes to a struct of the new type
    if b == "core.simdCast" { return simdOut(ref L, call, x); }
    let vt = L.m.funcs[L.fs.fi].vType[x];
    let k = ccall.simdVop(b.sub(5, b.len()));
    if k > 0 {
        var as = List<int>();
        ref as.push(x);
        if ir.vopShift(k) || ir.vopByteShift(k) {
            ref as.push(fa(ref L, call, 1));
        } else if k == ir.VOP_ALIGNR {
            ref as.push(simdVal(ref L, call, 1));
            ref as.push(fa(ref L, call, 2));
        } else if ir.vopArgs(k) >= 2 {
            ref as.push(simdVal(ref L, call, 1));
            if ir.vopArgs(k) == 3 { ref as.push(simdVal(ref L, call, 2)); }
        }
        let rt = if k == ir.VOP_GETLO || k == ir.VOP_GETHI { ir.I32X4 } else if k == ir.VOP_JOIN { ir.I32X8 } else { vt };
        let r = ref L.emit(ir.OP_VOP, rt, as);
        ref L.setAux(r, k);
        return simdOut(ref L, call, r);
    }
    if b == "core.simdShl" || b == "core.simdShr" || b == "core.simdRotl" || b == "core.simdSra" {
        let n = fa(ref L, call, 1);
        if b == "core.simdShl" { return simdOut(ref L, call, ref L.emit2(ir.OP_SHL, vt, x, n)); }
        if b == "core.simdShr" { return simdOut(ref L, call, ref L.emit2(ir.OP_LSHR, vt, x, n)); }
        if b == "core.simdSra" { return simdOut(ref L, call, ref L.emit2(ir.OP_ASHR, vt, x, n)); }
        // rotl: (x << n) | (x >> (32 - n)), the amounts taken mod 32
        let hi = ref L.emit2(ir.OP_SHL, vt, x, n);
        let k32 = ref L.i64(32);
        let m = ref L.emit2(ir.OP_SUB, ir.I64, k32, n);
        let lo = ref L.emit2(ir.OP_LSHR, vt, x, m);
        return simdOut(ref L, call, ref L.emit2(ir.OP_OR, vt, hi, lo));
    }
    let y = simdVal(ref L, call, 1);
    var op = ir.OP_VSHUFFLE;
    var mask = 0;
    if b == "core.simdAdd" {
        op = ir.OP_ADD;
    } else if b == "core.simdSub" {
        op = ir.OP_SUB;
    } else if b == "core.simdAnd" {
        op = ir.OP_AND;
    } else if b == "core.simdOr" {
        op = ir.OP_OR;
    } else if b == "core.simdXor" {
        op = ir.OP_XOR;
    } else if b == "core.simdZipLo" {
        mask = ir.SHUF_ZIPLO;
    } else if b == "core.simdZipHi" {
        mask = ir.SHUF_ZIPHI;
    } else if b == "core.simdLo64" {
        mask = ir.SHUF_LO64;
    } else if b == "core.simdHi64" {
        mask = ir.SHUF_HI64;
    } else if b == "core.simdLo128" {
        mask = ir.SHUF_LO128;
    } else {
        mask = ir.SHUF_HI128;
    }
    let r = ref L.emit2(op, vt, x, y);
    if op == ir.OP_VSHUFFLE { ref L.setAux(r, mask); }
    simdOut(ref L, call, r)
}

fn intrinsic(ref lower.Lower L, int call) : lower.Lval {
    let b = L.c.nStr.get(call);
    let finals = L.c.l1(call);
    let convTo = L.c.nRef[call];
    if b == "mem.alloc" {
        let s = ref L.sizeOf(convTo);
        let m = heapFn(ref L, "malloc");
        let n = fa(ref L, call, 0);
        let sv = ref L.i64(s);
        let bytes = ref L.emit2(ir.OP_MUL, ir.I64, n, sv);
        return scal(heapCall(ref L, m, one1(bytes)));
    }
    if b == "mem.allocZeroed" {
        let s = ref L.sizeOf(convTo);
        let cf = heapFn(ref L, "calloc");
        let n = fa(ref L, call, 0);
        let sv = ref L.i64(s);
        return scal(heapCall(ref L, cf, two(n, sv)));
    }
    if b == "mem.realloc" {
        let s = ref L.sizeOf(convTo);
        let rf = heapFn(ref L, "realloc");
        let p = fa(ref L, call, 0);
        let n = fa(ref L, call, 1);
        let sv = ref L.i64(s);
        let bytes = ref L.emit2(ir.OP_MUL, ir.I64, n, sv);
        return scal(heapCall(ref L, rf, two(p, bytes)));
    }
    if b == "mem.free" {
        let ff = heapFn(ref L, "free");
        let p = fa(ref L, call, 0);
        heapCall(ref L, ff, one1(p));
        return none();
    }
    if b == "mem.write" {
        let dst = idxAddr(ref L, call, 0, 1);
        lexpr.storeMove(ref L, dst, finals[2]);
        return none();
    }
    if b == "mem.read" {
        let pt = L.c.finalType(finals[0]);
        let el = L.c.ty.elem[pt];
        let src = idxAddr(ref L, call, 0, 1);
        if ref L.isAgg(el) {
            let tmp = ref L.allocaT(el);
            let s = ref L.sizeOf(el);
            ref L.memcpy(tmp, src, s);
            return owned(tmp);
        }
        return lexpr.placeRead(ref L, src, el);
    }
    if b == "mem.drop" {
        let pt = L.c.finalType(finals[0]);
        let p = idxAddr(ref L, call, 0, 1);
        lexpr.dropAt(ref L, p, L.c.ty.elem[pt]);
        return none();
    }
    if b == "mem.copy" || b == "mem.move" {
        let op = if b == "mem.move" { ir.OP_MEMMOVE } else { ir.OP_MEMCPY };
        let d = fa(ref L, call, 0);
        let s = fa(ref L, call, 1);
        let n = fa(ref L, call, 2);
        let es = ref L.i64(elemSize(ref L, call, 0));
        let bytes = ref L.emit2(ir.OP_MUL, ir.I64, n, es);
        ref L.emit3(op, ir.VOID, d, s, bytes);
        return none();
    }
    if b == "mem.zero" {
        let d = fa(ref L, call, 0);
        let z = ref L.iconst(ir.I8, 0);
        let n = fa(ref L, call, 1);
        let es = ref L.i64(elemSize(ref L, call, 0));
        let bytes = ref L.emit2(ir.OP_MUL, ir.I64, n, es);
        ref L.emit3(ir.OP_MEMSET, ir.VOID, d, z, bytes);
        return none();
    }
    if b == "mem.offset" { return scal(idxAddr(ref L, call, 0, 1)); }
    if b == "mem.cast" { return scal(fa(ref L, call, 0)); }
    if b == "mem.null" { return scal(ref L.iconst(ir.PTR, 0)); }
    if b == "mem.isNull" {
        let p = fa(ref L, call, 0);
        let z = ref L.iconst(ir.PTR, 0);
        return scal(lstmt.icmp(ref L, ir.PRED_EQ, p, z));
    }
    if b == "mem.addr" { return scal(lexpr.addrOf(ref L, finals[0])); }
    if b == "mem.size" { return scal(ref L.i64(ref L.sizeOf(convTo))); }
    if b == "mem.align" { return scal(ref L.i64(ref L.alignOf(convTo))); }
    if b == "mem.needsDrop" { return scal(i1const(ref L, ref L.c.needsDrop(convTo))); }
    if b == "mem.forget" {
        lexpr.expr(ref L, finals[0]);
        return none();
    }
    if b == "mem.take" {
        let x = finals[0];
        let t = L.c.finalType(x);
        let p = lexpr.addrOf(ref L, x);
        let s = ref L.sizeOf(t);
        if ref L.isAgg(t) {
            let tmp = ref L.allocaT(t);
            ref L.memcpy(tmp, p, s);
            ref L.memzero(p, s);
            return owned(tmp);
        }
        let st = ref L.scalarOf(t);
        let v = ref L.load(st, p);
        ref L.memzero(p, s);
        return scal(v);
    }
    if b == "core.fmt" || b == "core.fmtQuoted" {
        var t = L.c.finalType(finals[1]);
        if t == types.K_UINT && b == "core.fmt" { t = types.K_I64; }
        let sb = lexpr.addrOf(ref L, finals[0]);
        let p = lexpr.placePtr(ref L, finals[1]);
        let spec = lexpr.placePtr(ref L, finals[2]);
        lexpr.fmtInto(ref L, sb, t, p, spec, b == "core.fmtQuoted");
        return none();
    }
    if b == "core.hash" {
        let t = L.c.finalType(finals[0]);
        let p = lexpr.placePtr(ref L, finals[0]);
        return scal(hashAt(ref L, t, p));
    }
    if b == "core.typeName" { return owned(ref L.strLit(L.c.typeStr(convTo))); }
    if b == "core.fields" { return owned(ref L.strLit(fieldsDesc(ref L, convTo))); }
    if b == "core.checks" { return scal(i1const(ref L, L.checks)); }
    if b == "core.checkIndex" {
        let i = fa(ref L, call, 0);
        let n = fa(ref L, call, 1);
        if L.checks { lexpr.boundsCheck(ref L, i, n); }
        return scal(i);
    }
    if b == "core.strData" {
        let p = lexpr.placePtr(ref L, finals[0]);
        return scal(ref L.load(ir.PTR, p));
    }
    if b == "core.strLen" {
        let p = lexpr.placePtr(ref L, finals[0]);
        let p8 = ref L.ptrAdd(p, 8);
        return scal(ref L.load(ir.I64, p8));
    }
    if b == "core.strBuf" {
        let p = lexpr.placePtr(ref L, finals[0]);
        let p16 = ref L.ptrAdd(p, 16);
        return scal(ref L.load(ir.PTR, p16));
    }
    if b == "core.makeStr" {
        let tmp = ref L.alloca(24, 8);
        let a0 = fa(ref L, call, 0);
        ref L.store(tmp, a0);
        let p8 = ref L.ptrAdd(tmp, 8);
        let a1 = fa(ref L, call, 1);
        ref L.store(p8, a1);
        let p16 = ref L.ptrAdd(tmp, 16);
        let a2 = fa(ref L, call, 2);
        ref L.store(p16, a2);
        return owned(tmp);
    }
    if b == "core.fnAddr" {
        let fi = L.c.nInst[finals[0]];
        let fv = ref L.emit0(ir.OP_FUNCADDR, ir.PTR);
        let name = ref cAddrName(ref L, fi);
        ref L.setSym(fv, name);
        return scal(fv);
    }
    if b == "core.atomicAdd" {
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        return scal(ref L.emit2(ir.OP_ATOMICADD, ir.I64, a0, a1));
    }
    if b == "core.atomicLoad" {
        let a0 = fa(ref L, call, 0);
        return scal(ref L.emit1(ir.OP_ATOMICLOAD, ref L.scalarOf(L.c.finalType(call)), a0));
    }
    if b == "core.atomicStore" {
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        ref L.emit2(ir.OP_ATOMICSTORE, ir.VOID, a0, a1);
        return none();
    }
    if b == "core.atomicXchg" {
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        return scal(ref L.emit2(ir.OP_ATOMICXCHG, ir.I64, a0, a1));
    }
    if b == "core.atomicCas" {
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        let a2 = fa(ref L, call, 2);
        return scal(ref L.emit3(ir.OP_ATOMICCAS, ir.I1, a0, a1, a2));
    }
    if b == "core.fsqrt" || b == "core.fabs" {
        let x = fa(ref L, call, 0);
        return scal(ref L.emit1(if b == "core.fsqrt" { ir.OP_FSQRT } else { ir.OP_FABS }, L.vtype(x), x));
    }
    if b == "core.mulHi" {
        let x = fa(ref L, call, 0);
        let y = fa(ref L, call, 1);
        return scal(ref L.emit2(ir.OP_UMULH, ir.I64, x, y));
    }
    if b == "core.mulWide" || b == "core.addCarry" || b == "core.subBorrow" { return limbOp(ref L, call, b); }
    if b == "core.clz" || b == "core.ctz" || b == "core.bswap" { return bitOp(ref L, call, b); }
    if b.startsWith("core.simd") { return simdOp(ref L, call, b); }
    if b == "core.cpuid" || b == "core.xgetbv" { return cpuOp(ref L, call, b); }
    if b == "core.stackAlloc" { return stackAllocOp(ref L, call); }
    if b == "core.bitcast" {
        let x = fa(ref L, call, 0);
        let st = ref L.scalarOf(convTo);
        if st == L.vtype(x) { return scal(x); }
        return scal(ref L.emit1(ir.OP_BITCAST, st, x));
    }
    if b == "core.shader" { return shaderCode(ref L, call, finals); }
    if b == "core.includeStr" {
        let cv = L.c.includeStrs.get(call);
        return lower.lv(ref L.strLit(if cv >= 0 { L.c.cvS[cv] } else { "" }), true, true);
    }
    if b == "core.static" {
        let name = "static.{L.c.tr.s[finals[0]]}";
        if L.m.globalIndex(name) < 0 {
            let sz = ref L.sizeOf(convTo);
            let al = L.out1;
            ref L.m.addGlobal(ir.newGlobal(name, if sz > 8 { sz } else { 8 }, if al > 8 { al } else { 8 }));
        }
        return scal(ref L.globalAddr(name));
    }
    if b == "core.encode" {
        let t = L.c.finalType(finals[0]);
        let p = lexpr.placePtr(ref L, finals[0]);
        let sb = lexpr.addrOf(ref L, finals[1]);
        callGlue2(ref L, "enc", t, p, sb);
        return none();
    }
    if b == "core.decode" {
        let t = convTo;
        let rt = L.c.tyOf(call);
        let out = ref L.allocaT(rt);
        let s = ref L.sizeOf(rt);
        ref L.memzero(out, s);
        let oo = okOff(ref L, rt);
        let op = ref L.ptrAdd(out, oo);
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        let pos = lexpr.addrOf(ref L, finals[2]);
        var args = List<int>();
        ref args.push(op);
        ref args.push(a0);
        ref args.push(a1);
        ref args.push(pos);
        let ok = callGlueN(ref L, "dec", t, args);
        let bad = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(ok, join, bad);
        ref L.setBlock(bad);
        let oo2 = okOff(ref L, rt);
        let op2 = ref L.ptrAdd(out, oo2);
        lexpr.dropAt(ref L, op2, t);
        ref L.memzero(out, s);
        let one = ref L.iconst(ir.I32, 1);
        ref L.store(out, one);
        ref L.jump(join);
        ref L.setBlock(join);
        return owned(out);
    }
    if b == "core.serialize" {
        let wt = L.c.finalType(finals[1]);
        let vt = L.c.finalType(finals[0]);
        let p = lexpr.placePtr(ref L, finals[0]);
        let w = lexpr.addrOf(ref L, finals[1]);
        lserde.callSerde(ref L, false, wt, vt, p, w);
        return none();
    }
    if b == "core.deserialize" {
        let t = convTo;
        let rt = L.c.tyOf(call);
        let out = ref L.allocaT(rt);
        let s = ref L.sizeOf(rt);
        ref L.memzero(out, s);
        let oo = okOff(ref L, rt);
        let okAt = ref L.ptrAdd(out, oo);
        let rdT = L.c.finalType(finals[0]);
        let rd = lexpr.addrOf(ref L, finals[0]);
        let ok = lserde.callSerde(ref L, true, rdT, t, okAt, rd);
        let bad = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(ok, join, bad);
        ref L.setBlock(bad);
        lexpr.dropAt(ref L, okAt, t);
        ref L.memzero(out, s);
        let one = ref L.iconst(ir.I32, 1);
        ref L.store(out, one);
        ref L.jump(join);
        ref L.setBlock(join);
        return owned(out);
    }
    if b == "core.callPtr" {
        let a0 = fa(ref L, call, 0);
        let a1 = fa(ref L, call, 1);
        let v = ref L.emit2(ir.OP_CALLIND, ir.PTR, a0, a1);
        var sig = ir.newSig(one1(ir.PTR), ir.PTR);
        sig.cabi = true;
        ref L.setSig(v, sig);
        return scal(v);
    }
    ref L.c.errf(call, "internal: unknown intrinsic {b}");
    scal(ref L.i64(0))
}

// fieldsDesc is core.fields<T>() (see lower_call.go).
fn fieldsDesc(ref lower.Lower L, int t) : str {
    if L.c.ty.kind[t] != types.T_STRUCT { return ""; }
    let size = ref L.sizeOf(t);
    let si = L.c.ty.info[t];
    var flags = "";
    if L.c.ty.sPoly[si] { flags = "{flags}v"; }
    if L.c.ty.sPacked[si] { flags = "{flags}p"; }
    if L.c.ty.sLive[si] >= 0 { flags = "{flags}l{L.c.ty.sLive[si]}"; }
    if flags == "" { flags = "-"; }
    var b = StrBuf.new();
    ref b.write("{size} {flags}");
    let fList4 = L.c.ty.sFields[si];
    for f in fList4 {
        let off = ref L.fieldOffset(t, f);
        ref b.write("\n{off} {L.c.ty.fName[f]} {fieldsTypeName(L, L.c.ty.fType[f])}");
    }
    b.str()
}

fn fieldsTypeName(view lower.Lower L, int t) : str {
    let k = L.c.ty.kind[t];
    if k == types.T_DISTINCT { return fieldsTypeName(L, L.c.ty.elem[t]); }
    if k == types.T_NULLABLE { return "{fieldsTypeName(L, L.c.ty.elem[t])}?"; }
    L.c.typeStr(t)
}

// ---------------------------------------------------------------- glue

// callGlue calls (generating on demand) a per-type helper: drop(p),
// copy(dst, src), eq(a, b) i1, hash(p) i64, fmt(sb, p, spec), bytes(out,
// p), frombytes(p, in), enc(p, sb), dec(out, data, n, pos) i1.
fn callGlueN(ref lower.Lower L, str kind, int t, view List<int> args) : int {
    let f = glueFunc(ref L, kind, t);
    let ret = L.m.funcs[f].sig.ret;
    let v = ref L.emit(ir.OP_CALL, ret, args);
    ref L.setSym(v, L.m.funcs[f].name);
    ref L.setSig(v, ir.newSig(L.m.funcs[f].sig.params, ret));
    v
}

fn callGlue(ref lower.Lower L, str kind, int t, int p) : int { callGlueN(ref L, kind, t, one1(p)) }
fn callGlue2(ref lower.Lower L, str kind, int t, int p, int q) : int { callGlueN(ref L, kind, t, two(p, q)) }

fn callGlue3(ref lower.Lower L, str kind, int t, int p, int q, int r) : int {
    var l = two(p, q);
    ref l.push(r);
    callGlueN(ref L, kind, t, l)
}

// glueFunc returns the glue function of the kind for t (its index in
// m.funcs), queueing its body the first time.
fn glueFunc(ref lower.Lower L, str kind, int t) : int {
    let key = "{kind}:{t}";
    let have = L.glue.get(key);
    if have >= 0 { return have; }
    var params = List<int>();
    var ret = ir.VOID;
    if kind == "drop" || kind == "dropx" || kind == "hash" {
        ref params.push(ir.PTR);
        if kind == "hash" { ret = ir.I64; }
    } else if kind == "copy" || kind == "eq" || kind == "bytes" || kind == "frombytes" {
        ref params.push(ir.PTR);
        ref params.push(ir.PTR);
        if kind == "eq" { ret = ir.I1; }
    } else if kind == "fmt" {
        ref params.push(ir.PTR);
        ref params.push(ir.PTR);
        ref params.push(ir.PTR);
    } else if kind == "enc" {
        ref params.push(ir.PTR);
        ref params.push(ir.PTR);
    } else if kind == "dec" {
        ref params.push(ir.PTR);
        ref params.push(ir.PTR);
        ref params.push(ir.I64);
        ref params.push(ir.PTR);
        ret = ir.I1;
    }
    let name = ref L.unique("{kind}.{L.c.typeStr(t)}");
    let f = ref L.newFunc(name, params, ret);
    if kind == "drop" || kind == "copy" { L.m.funcs[f].inlineHint = t == types.K_STR; }
    ref L.glue.put(key, f);
    ref L.queueGlue(kind, t, f);
    f
}

fn genGlue(ref lower.Lower L, str kind, int t, int f) {
    ref L.enterFn(lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len()));
    lstmt.pushFrame(ref L, lower.FR_FN);
    let p = L.m.funcs[f].paramValues;
    if kind == "drop" {
        genDrop(ref L, t, p[0]);
        lstmt.ret(ref L, -1);
    } else if kind == "dropx" {
        lvirt.genDropExact(ref L, t, p[0]);
        lstmt.ret(ref L, -1);
    } else if kind == "copy" {
        genCopy(ref L, t, p[0], p[1]);
        lstmt.ret(ref L, -1);
    } else if kind == "eq" {
        lstmt.ret(ref L, genEq(ref L, t, p[0], p[1]));
    } else if kind == "hash" {
        lstmt.ret(ref L, genHash(ref L, t, p[0]));
    } else if kind == "fmt" {
        genFmt(ref L, t, p[0], p[1], p[2]);
        lstmt.ret(ref L, -1);
    } else if kind == "bytes" || kind == "frombytes" {
        genBytes(ref L, t, p[0], p[1], kind == "bytes");
        lstmt.ret(ref L, -1);
    } else if kind == "enc" {
        genEnc(ref L, t, p[0], p[1]);
        lstmt.ret(ref L, -1);
    } else if kind == "dec" {
        genDec(ref L, t, p[0], p[1], p[2], p[3]);
        lstmt.ret(ref L, ref L.iconst(ir.I1, 1));
    }
    lstmt.popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();
}

// ifBegin opens `if cond { ... }` and returns the join block; ifEnd closes it.
fn ifBegin(ref lower.Lower L, int cond) : int {
    let yes = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(cond, yes, join);
    ref L.setBlock(yes);
    join
}

fn ifEnd(ref lower.Lower L, int join) {
    ref L.jump(join);
    ref L.setBlock(join);
}

// variantIf opens the branch for variant vr of the enum whose tag is tag.
fn variantIf(ref lower.Lower L, int tag, int vr) : int {
    let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
    let c = lstmt.icmp(ref L, ir.PRED_EQ, tag, iv);
    ifBegin(ref L, c)
}

// isZeroMem tests whether the n bytes at p are all zero (a moved-out value).
fn isZeroMem(ref lower.Lower L, int p, int n) : int {
    if n <= 0 || n > 64 {
        let nv = ref L.i64(n);
        return callFiVals(ref L, ref L.std("memIsZero"), two(p, nv)).v;
    }
    var acc = -1;
    var off = 0;
    while off + 8 <= n {
        let q = ref L.ptrAdd(p, off);
        let x = ref L.load(ir.I64, q);
        acc = orInto(ref L, acc, x);
        off += 8;
    }
    while off < n {
        let q = ref L.ptrAdd(p, off);
        let x = ref L.load(ir.I8, q);
        acc = orInto(ref L, acc, x);
        off += 1;
    }
    let z = ref L.i64(0);
    lstmt.icmp(ref L, ir.PRED_EQ, acc, z)
}

fn orInto(ref lower.Lower L, int acc, int x0) : int {
    var x = x0;
    if L.vtype(x) != ir.I64 { x = ref L.emit1(ir.OP_ZEXT, ir.I64, x); }
    if acc < 0 { return x; }
    ref L.emit2(ir.OP_OR, ir.I64, acc, x)
}

fn genDrop(ref lower.Lower L, int t, int p) {
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM {
        // str
        let p16 = ref L.ptrAdd(p, 16);
        let buf = ref L.load(ir.PTR, p16);
        let z = ref L.iconst(ir.PTR, 0);
        let c = lstmt.icmp(ref L, ir.PRED_NE, buf, z);
        let j1 = ifBegin(ref L, c);
        let old = ref L.rcAdd(buf, -1);
        let one = ref L.i64(1);
        let c2 = lstmt.icmp(ref L, ir.PRED_EQ, old, one);
        let j2 = ifBegin(ref L, c2);
        let ff = heapFn(ref L, "free");
        heapCall(ref L, ff, one1(buf));
        ifEnd(ref L, j2);
        ifEnd(ref L, j1);
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        if L.c.ty.sPoly[si] && L.c.ty.sSubs[si].len() > 0 {
            lvirt.genDropVirtual(ref L, t, p);
            return;
        }
        lvirt.genDropExact(ref L, t, p);
    } else if k == types.T_ENUM {
        let tag = ref L.load(ir.I32, p);
        let ei = L.c.ty.info[t];
        var vi = 0;
        while vi < L.c.ty.eVariants[ei].len() {
            let vr = L.c.ty.eVariants[ei][vi];
            let j = variantIf(ref L, tag, vr);
            var i = 0;
            while i < L.c.ty.vFields[vr].len() {
                let f = L.c.ty.vFields[vr][i];
                let off = ref L.variantFieldOffset(vr, i);
                let q = ref L.ptrAdd(p, off);
                lexpr.dropAt(ref L, q, L.c.ty.fType[f]);
                i += 1;
            }
            ifEnd(ref L, j);
            vi += 1;
        }
    } else if k == types.T_NULLABLE {
        let has = lstmt.nullHas(ref L, p, t);
        let j = ifBegin(ref L, has);
        lexpr.dropAt(ref L, p, L.c.ty.elem[t]);
        ifEnd(ref L, j);
    } else if k == types.T_TUPLE {
        var i = 0;
        for e in L.c.ty.listOf(t) {
            let off = ref L.tupleOffset(t, i);
            let q = ref L.ptrAdd(p, off);
            lexpr.dropAt(ref L, q, e);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            let q = ref L.ptrAdd(p, i * es);
            lexpr.dropAt(ref L, q, el);
            i += 1;
        }
    } else if k == types.T_RANGED || k == types.T_DISTINCT {
        genDrop(ref L, L.c.ty.elem[t], p);
    }
}

fn copyAt(ref lower.Lower L, int dst, int src, int off, int t) {
    let d = ref L.ptrAdd(dst, off);
    let s = ref L.ptrAdd(src, off);
    lexpr.copyInto(ref L, d, s, t);
}

fn genCopy(ref lower.Lower L, int t, int dst, int src) {
    let s = ref L.sizeOf(t);
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM {
        // str
        ref L.memcpy(dst, src, 24);
        let p16 = ref L.ptrAdd(src, 16);
        let buf = ref L.load(ir.PTR, p16);
        let z = ref L.iconst(ir.PTR, 0);
        let c = lstmt.icmp(ref L, ir.PRED_NE, buf, z);
        let j = ifBegin(ref L, c);
        ref L.rcAdd(buf, 1);
        ifEnd(ref L, j);
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        let hook = L.c.ty.sCloneHook[si];
        if hook >= 0 {
            let live = lvirt.isLive(ref L, t, src);
            let zb = ref L.newBlock();
            let nb = ref L.newBlock();
            let join = ref L.newBlock();
            ref L.branch(live, nb, zb);
            ref L.setBlock(zb);
            ref L.memcpy(dst, src, s);
            ref L.jump(join);
            ref L.setBlock(nb);
            let sh = ref L.fiSig(hook);
            let cv = ref L.emit2(ir.OP_CALL, ir.VOID, dst, src);
            let name = ref L.fnName(hook);
            ref L.setSym(cv, name);
            ref L.setSig(cv, irSigOf(sh));
            ref L.jump(join);
            ref L.setBlock(join);
            return;
        }
        ref L.memcpy(dst, src, s);
        var fi = 0;
        while fi < L.c.ty.sFields[si].len() {
            let f = L.c.ty.sFields[si][fi];
            let ft = L.c.ty.fType[f];
            if ref L.c.needsDrop(ft) {
                let off = ref L.fieldOffset(t, f);
                copyAt(ref L, dst, src, off, ft);
            }
            fi += 1;
        }
    } else if k == types.T_ENUM {
        ref L.memcpy(dst, src, s);
        let tag = ref L.load(ir.I32, src);
        for vr in L.c.ty.enumVariants(t) {
            let j = variantIf(ref L, tag, vr);
            var i = 0;
            let fList7 = L.c.ty.vFields[vr];
            for f in fList7 {
                let ft = L.c.ty.fType[f];
                if ref L.c.needsDrop(ft) {
                    let off = ref L.variantFieldOffset(vr, i);
                    copyAt(ref L, dst, src, off, ft);
                }
                i += 1;
            }
            ifEnd(ref L, j);
        }
    } else if k == types.T_NULLABLE {
        ref L.memcpy(dst, src, s);
        let has = lstmt.nullHas(ref L, src, t);
        let j = ifBegin(ref L, has);
        let e = L.c.ty.elem[t];
        if L.c.ptrNullable(t) && L.c.ty.sCloneHook[L.c.ty.info[e]] >= 0 && L.c.ty.sLive[L.c.ty.info[e]] < 0 && !L.c.ty.sPoly[L.c.ty.info[e]] {
            // a Shared<T>? or Weak<T>? present is its non-null pointer, the
            // word the element's copy would test again for a live handle:
            // its clone straight away
            let hook = L.c.ty.sCloneHook[L.c.ty.info[e]];
            let cv = ref L.emit2(ir.OP_CALL, ir.VOID, dst, src);
            let name = ref L.fnName(hook);
            ref L.setSym(cv, name);
            ref L.setSig(cv, irSigOf(ref L.fiSig(hook)));
        } else {
            lexpr.copyInto(ref L, dst, src, e);
        }
        ifEnd(ref L, j);
    } else if k == types.T_TUPLE {
        ref L.memcpy(dst, src, s);
        var i = 0;
        for e in L.c.ty.listOf(t) {
            if ref L.c.needsDrop(e) {
                let off = ref L.tupleOffset(t, i);
                copyAt(ref L, dst, src, off, e);
            }
            i += 1;
        }
    } else if k == types.T_ARRAY {
        ref L.memcpy(dst, src, s);
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            copyAt(ref L, dst, src, i * es, el);
            i += 1;
        }
    } else {
        ref L.memcpy(dst, src, s);
    }
}

// eqCheck continues in a new block when c holds, else goes to done.
fn eqCheck(ref lower.Lower L, int c, int done) {
    let next = ref L.newBlock();
    ref L.branch(c, next, done);
    ref L.setBlock(next);
}

fn eqField(ref lower.Lower L, int t, int a, int b, int off, int done) {
    let pa = ref L.ptrAdd(a, off);
    let pb = ref L.ptrAdd(b, off);
    let c = lexpr.eqAt(ref L, t, pa, pb);
    eqCheck(ref L, c, done);
}

// eqDense reports whether two values of t are equal exactly when their
// bytes are: t is an integer, bool, char, pointer or payload-free enum, or
// a struct, tuple or fixed array of such with no padding between or after
// them. A float is not (-0.0 == 0.0, a NaN differs from itself), nor is a
// string, a collection, a nullable or an enum with payloads.
fn eqDense(ref lower.Lower L, int t) : bool {
    let st = ref L.scalarOf(t);
    if st >= 0 {
        let w = if st == ir.I1 || st == ir.I8 { 1 } else if st == ir.I16 { 2 } else if st == ir.I32 { 4 } else if st == ir.I64 || st == ir.PTR { 8 } else { 0 };
        return w > 0 && ref L.sizeOf(t) == w;
    }
    if cexpr.isListT(L.c, t) || cexpr.isMapT(L.c, t) { return false; }
    let k = L.c.ty.kind[t];
    if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        return L.c.ty.n[t] > 0 && eqDense(ref L, el) && ref L.sizeOf(t) == L.c.ty.n[t] * ref L.sizeOf(el);
    }
    if k == types.T_STRUCT {
        let size = ref L.sizeOf(t);
        let fs = L.c.ty.sFields[L.c.ty.info[t]];
        var end = 0;
        for f in fs {
            let ft = L.c.ty.fType[f];
            if ref L.fieldOffset(t, f) != end || !eqDense(ref L, ft) { return false; }
            end += ref L.sizeOf(ft);
        }
        return end > 0 && end == size;
    }
    if k == types.T_TUPLE {
        let size = ref L.sizeOf(t);
        let es = L.c.ty.listOf(t);
        var end = 0;
        var i = 0;
        for e in es {
            if ref L.tupleOffset(t, i) != end || !eqDense(ref L, e) { return false; }
            end += ref L.sizeOf(e);
            i += 1;
        }
        return end > 0 && end == size;
    }
    false
}

// the widest bytes a dense run is compared inline as words; a longer one
// goes to memcmp
const EQ_INLINE_BYTES = 64;

// eqBytes compares the n bytes at a + off and b + off, n > 0, and leaves
// for done when they differ: 8 bytes at a time, the last word laid over
// the end of the run (or 4, 2 and 1 bytes for a run shorter than a word).
fn eqBytes(ref lower.Lower L, int a, int b, int off, int n, int done) {
    if n > EQ_INLINE_BYTES {
        let pa = ref L.ptrAdd(a, off);
        let pb = ref L.ptrAdd(b, off);
        let len = ref L.i64(n);
        let c = lexpr.call3(ref L, ref L.std("bytesEq"), pa, pb, len).v;
        eqCheck(ref L, c, done);
        return;
    }
    var at = 0;
    while at < n {
        let left = n - at;
        var w = if left >= 8 { 8 } else if left >= 4 { 4 } else if left >= 2 { 2 } else { 1 };
        var from = at;
        if left < 8 && n >= 8 {
            // the tail of a run of a word or more: one word ending at its end
            w = 8;
            from = n - 8;
        } else if left < 4 && left != 2 && left != 1 && n >= 4 {
            // 3 bytes left of a run of 4 to 7: one 4-byte word ending at its end
            w = 4;
            from = n - 4;
        }
        let it = if w == 8 { ir.I64 } else if w == 4 { ir.I32 } else if w == 2 { ir.I16 } else { ir.I8 };
        let pa = ref L.ptrAdd(a, off + from);
        let pb = ref L.ptrAdd(b, off + from);
        let x = ref L.load(it, pa);
        let y = ref L.load(it, pb);
        let c = lstmt.icmp(ref L, ir.PRED_EQ, x, y);
        eqCheck(ref L, c, done);
        at = from + w;
    }
}

// eqRun compares the fields ts at offs (in layout order): each stretch of
// dense fields that touch goes to eqBytes as one run of bytes, every other
// field to its own comparison.
fn eqRun(ref lower.Lower L, view List<int> ts, view List<int> offs, int a, int b, int done) {
    var i = 0;
    while i < ts.len() {
        if !eqDense(ref L, ts[i]) {
            eqField(ref L, ts[i], a, b, offs[i], done);
            i += 1;
            continue;
        }
        let start = offs[i];
        var end = start + ref L.sizeOf(ts[i]);
        var j = i + 1;
        while j < ts.len() && offs[j] == end && eqDense(ref L, ts[j]) {
            end += ref L.sizeOf(ts[j]);
            j += 1;
        }
        if j == i + 1 && ref L.scalarOf(ts[i]) >= 0 {
            // one scalar on its own: its own typed compare
            eqField(ref L, ts[i], a, b, start, done);
        } else {
            eqBytes(ref L, a, b, start, end - start, done);
        }
        i = j;
    }
}

// genEq returns an i1 comparing values at a and b (short-circuit via a slot).
fn genEq(ref lower.Lower L, int t, int a, int b) : int {
    let res = ref L.alloca(1, 1);
    let z = ref L.iconst(ir.I1, 0);
    ref L.store(res, z);
    let done = ref L.newBlock();
    let k = L.c.ty.kind[t];
    if cexpr.isListT(L.c, t) || cexpr.isMapT(L.c, t) {
        // element by element: List.sameElems, Map.sameEntries
        let fi = ccall.findMethodQuiet(ref L.c, t, if cexpr.isListT(L.c, t) { "sameElems" } else { "sameEntries" });
        let r = callFiVals(ref L, fi, two(a, b)).v;
        eqCheck(ref L, r, done);
    } else if k == types.T_STRUCT {
        let fList8 = L.c.ty.sFields[L.c.ty.info[t]];
        var ts = List<int>();
        var offs = List<int>();
        for f in fList8 {
            ref ts.push(L.c.ty.fType[f]);
            ref offs.push(ref L.fieldOffset(t, f));
        }
        eqRun(ref L, ts, offs, a, b, done);
    } else if k == types.T_ENUM {
        let ta = ref L.load(ir.I32, a);
        let tb = ref L.load(ir.I32, b);
        let c = lstmt.icmp(ref L, ir.PRED_EQ, ta, tb);
        eqCheck(ref L, c, done);
        for vr in L.c.ty.enumVariants(t) {
            if L.c.ty.vFields[vr].len() == 0 { continue; }
            let isV = ref L.newBlock();
            let other = ref L.newBlock();
            let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
            let cv = lstmt.icmp(ref L, ir.PRED_EQ, ta, iv);
            ref L.branch(cv, isV, other);
            ref L.setBlock(isV);
            var i = 0;
            let fList9 = L.c.ty.vFields[vr];
            var ts = List<int>();
            var offs = List<int>();
            for f in fList9 {
                ref ts.push(L.c.ty.fType[f]);
                ref offs.push(ref L.variantFieldOffset(vr, i));
                i += 1;
            }
            eqRun(ref L, ts, offs, a, b, done);
            let one = ref L.iconst(ir.I1, 1);
            ref L.store(res, one);
            ref L.jump(done);
            ref L.setBlock(other);
        }
    } else if k == types.T_NULLABLE {
        let ha = lstmt.nullHas(ref L, a, t);
        let hb = lstmt.nullHas(ref L, b, t);
        let c = lstmt.icmp(ref L, ir.PRED_EQ, ha, hb);
        eqCheck(ref L, c, done);
        let bothNull = ref L.newBlock();
        let some = ref L.newBlock();
        ref L.branch(ha, some, bothNull);
        ref L.setBlock(bothNull);
        let one = ref L.iconst(ir.I1, 1);
        ref L.store(res, one);
        ref L.jump(done);
        ref L.setBlock(some);
        let ce = lexpr.eqAt(ref L, L.c.ty.elem[t], a, b);
        eqCheck(ref L, ce, done);
    } else if k == types.T_TUPLE {
        var i = 0;
        var ts = List<int>();
        var offs = List<int>();
        for e in L.c.ty.listOf(t) {
            ref ts.push(e);
            ref offs.push(ref L.tupleOffset(t, i));
            i += 1;
        }
        eqRun(ref L, ts, offs, a, b, done);
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        if eqDense(ref L, t) && (L.c.ty.n[t] > 1 || ref L.scalarOf(el) < 0) {
            eqBytes(ref L, a, b, 0, L.c.ty.n[t] * es, done);
        } else {
            var i = 0;
            while i < L.c.ty.n[t] {
                eqField(ref L, el, a, b, i * es, done);
                i += 1;
            }
        }
    }
    let one = ref L.iconst(ir.I1, 1);
    ref L.store(res, one);
    ref L.jump(done);
    ref L.setBlock(done);
    ref L.load(ir.I1, res)
}

fn hashMix(ref lower.Lower L, int h, int x) {
    let cur = ref L.load(ir.I64, h);
    let r = callFiVals(ref L, ref L.std("hashMix"), two(cur, x)).v;
    ref L.store(h, r);
}

fn hashField(ref lower.Lower L, int h, int t, int p, int off) {
    let q = ref L.ptrAdd(p, off);
    let x = hashAt(ref L, t, q);
    hashMix(ref L, h, x);
}

fn genHash(ref lower.Lower L, int t, int p) : int {
    let h = ref L.alloca(8, 8);
    let seed = ref L.i64(-3750763034362895579);
    ref L.store(h, seed);
    let k = L.c.ty.kind[t];
    if cexpr.isListT(L.c, t) || cexpr.isMapT(L.c, t) {
        let fi = ccall.findMethodQuiet(ref L.c, t, if cexpr.isListT(L.c, t) { "hashElems" } else { "hashEntries" });
        var args = List<int>();
        ref args.push(p);
        return callFiVals(ref L, fi, args).v;
    } else if k == types.T_STRUCT {
        let fList10 = L.c.ty.sFields[L.c.ty.info[t]];
        for f in fList10 {
            let off = ref L.fieldOffset(t, f);
            hashField(ref L, h, L.c.ty.fType[f], p, off);
        }
    } else if k == types.T_ENUM {
        let tag = ref L.load(ir.I32, p);
        let x = ref L.emit1(ir.OP_ZEXT, ir.I64, tag);
        hashMix(ref L, h, x);
        let tag2 = ref L.load(ir.I32, p);
        for vr in L.c.ty.enumVariants(t) {
            let j = variantIf(ref L, tag2, vr);
            var i = 0;
            let fList11 = L.c.ty.vFields[vr];
            for f in fList11 {
                let off = ref L.variantFieldOffset(vr, i);
                hashField(ref L, h, L.c.ty.fType[f], p, off);
                i += 1;
            }
            ifEnd(ref L, j);
        }
    } else if k == types.T_NULLABLE {
        let has = lstmt.nullHas(ref L, p, t);
        let j = ifBegin(ref L, has);
        let x = hashAt(ref L, L.c.ty.elem[t], p);
        hashMix(ref L, h, x);
        ifEnd(ref L, j);
    } else if k == types.T_TUPLE {
        var i = 0;
        for e in L.c.ty.listOf(t) {
            let off = ref L.tupleOffset(t, i);
            hashField(ref L, h, e, p, off);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            hashField(ref L, h, el, p, i * es);
            i += 1;
        }
    }
    ref L.load(ir.I64, h)
}

fn puts(ref lower.Lower L, int write, int sb, str s) {
    let sl = ref L.strLit(s);
    callFiVals(ref L, write, two(sb, sl));
}

// putsSpec writes s padded and cut as spec says (a whole value's text,
// such as a plain enum's name or null).
fn putsSpec(ref lower.Lower L, int sb, str s, int spec) {
    let sl = ref L.strLit(s);
    lexpr.call3(ref L, ref L.std("fmtName"), sb, sl, spec);
}

fn genFmt(ref lower.Lower L, int t, int sb, int p, int spec) {
    let write = ref L.method(lexpr.strbufType(ref L), "write");
    let k = L.c.ty.kind[t];
    if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        let hook = L.c.ty.sFormatHook[si];
        if hook >= 0 {
            var args = List<int>();
            ref args.push(p);
            ref args.push(sb);
            ref args.push(spec);
            callFiVals(ref L, hook, args);
            return;
        }
        puts(ref L, write, sb, "{L.c.typeStr(t)} \{ ");
        var first = true;
        let fList12 = L.c.ty.sFields[si];
        for f in fList12 {
            if L.c.ty.fPriv[f] { continue; }
            if !first { puts(ref L, write, sb, ", "); }
            first = false;
            puts(ref L, write, sb, "{L.c.ty.fName[f]}: ");
            let off = ref L.fieldOffset(t, f);
            let q = ref L.ptrAdd(p, off);
            lexpr.fmtInto(ref L, sb, L.c.ty.fType[f], q, spec, true);
        }
        puts(ref L, write, sb, " }");
    } else if k == types.T_ENUM {
        // the enum's own format(view self, ref StrBuf b, str spec), as for a struct
        let hook = ccall.findMethodQuiet(ref L.c, t, "format");
        if hook >= 0 && L.c.fiPTypes[hook].len() == 4 {
            var args = List<int>();
            ref args.push(p);
            ref args.push(sb);
            ref args.push(spec);
            callFiVals(ref L, hook, args);
            return;
        }
        if !L.c.ty.hasPayload(t) {
            let tag = ref L.load(ir.I32, p);
            for vr in L.c.ty.enumVariants(t) {
                let j = variantIf(ref L, tag, vr);
                putsSpec(ref L, sb, L.c.ty.vName[vr], spec);
                ifEnd(ref L, j);
            }
            return;
        }
        let ei = L.c.ty.info[t];
        let tag = ref L.load(ir.I32, p);
        for vr in L.c.ty.enumVariants(t) {
            let j = variantIf(ref L, tag, vr);
            if L.c.ty.vFrom[vr] >= 0 {
                let off = ref L.variantFieldOffset(vr, 0);
                let q = ref L.ptrAdd(p, off);
                lexpr.fmtInto(ref L, sb, L.c.ty.fType[L.c.ty.vFields[vr][0]], q, spec, true);
                ifEnd(ref L, j);
                continue;
            }
            var label = L.c.ty.vName[vr];
            if !L.c.ty.eIsResult[ei] { label = "{L.c.tr.s[L.c.ty.eDecl[ei]]}.{label}"; }
            puts(ref L, write, sb, label);
            let fs = L.c.ty.vFields[vr];
            if fs.len() > 0 {
                puts(ref L, write, sb, "(");
                var i = 0;
                for f in fs {
                    if i > 0 { puts(ref L, write, sb, ", "); }
                    let off = ref L.variantFieldOffset(vr, i);
                    let q = ref L.ptrAdd(p, off);
                    lexpr.fmtInto(ref L, sb, L.c.ty.fType[f], q, spec, true);
                    i += 1;
                }
                puts(ref L, write, sb, ")");
            }
            ifEnd(ref L, j);
        }
    } else if k == types.T_NULLABLE {
        let has = lstmt.nullHas(ref L, p, t);
        let yes = ref L.newBlock();
        let no = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(has, yes, no);
        ref L.setBlock(yes);
        lexpr.fmtInto(ref L, sb, L.c.ty.elem[t], p, spec, false);
        ref L.jump(join);
        ref L.setBlock(no);
        putsSpec(ref L, sb, "null", spec);
        ref L.jump(join);
        ref L.setBlock(join);
    } else if k == types.T_TUPLE {
        puts(ref L, write, sb, "(");
        var i = 0;
        for e in L.c.ty.listOf(t) {
            if i > 0 { puts(ref L, write, sb, ", "); }
            let off = ref L.tupleOffset(t, i);
            let q = ref L.ptrAdd(p, off);
            lexpr.fmtInto(ref L, sb, e, q, spec, true);
            i += 1;
        }
        puts(ref L, write, sb, ")");
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        if el == types.K_U8 {
            let n = ref L.i64(L.c.ty.n[t]);
            var args = List<int>();
            ref args.push(sb);
            ref args.push(p);
            ref args.push(n);
            ref args.push(spec);
            callFiVals(ref L, ref L.std("fmtBytes"), args);
            return;
        }
        puts(ref L, write, sb, "[");
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            if i > 0 { puts(ref L, write, sb, ", "); }
            let q = ref L.ptrAdd(p, i * es);
            lexpr.fmtInto(ref L, sb, el, q, spec, true);
            i += 1;
        }
        puts(ref L, write, sb, "]");
    } else {
        lexpr.fmtInto(ref L, sb, t, p, spec, false);
    }
}

// genBytes encodes (or decodes) a packed struct with its byte order.
fn genBytes(ref lower.Lower L, int st, int a, int b, bool enc) {
    bytesWalk(ref L, st, st, a, b, 0);
}

fn bytesWalk(ref lower.Lower L, int st, int t, int a, int b, int off) {
    let k = L.c.ty.kind[t];
    if k == types.T_STRUCT {
        let fList13 = L.c.ty.sFields[L.c.ty.info[t]];
        for f in fList13 {
            let fo = ref L.fieldOffset(t, f);
            bytesWalk(ref L, st, L.c.ty.fType[f], a, b, off + fo);
        }
        return;
    }
    if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            bytesWalk(ref L, st, el, a, b, off + i * es);
            i += 1;
        }
        return;
    }
    var sc = ref L.scalarOf(t);
    if sc < 0 { return; }
    if sc == ir.I1 { sc = ir.I8; }
    let swap = L.c.ty.sEndian[L.c.ty.info[st]] == "be";
    let src = ref L.ptrAdd(b, off);
    var x = ref L.load(sc, src);
    if swap { x = bswap(ref L, x); }
    let dst = ref L.ptrAdd(a, off);
    ref L.store(dst, x);
}

// bswap reverses the bytes of a scalar.
fn bswap(ref lower.Lower L, int v) : int {
    let t = L.vtype(v);
    let n = ir.size(t);
    if n <= 1 { return v; }
    var it = t;
    if t == ir.F32 { it = ir.I32; } else if t == ir.F64 { it = ir.I64; }
    var x = v;
    if it != t { x = ref L.emit1(ir.OP_BITCAST, it, v); }
    var res = -1;
    var i = 0;
    while i < n {
        let sh = ref L.iconst(it, 8 * i);
        let shr = ref L.emit2(ir.OP_LSHR, it, x, sh);
        let ff = ref L.iconst(it, 255);
        var bb = ref L.emit2(ir.OP_AND, it, shr, ff);
        let sh2 = ref L.iconst(it, 8 * (n - 1 - i));
        bb = ref L.emit2(ir.OP_SHL, it, bb, sh2);
        if res < 0 { res = bb; } else { res = ref L.emit2(ir.OP_OR, it, res, bb); }
        i += 1;
    }
    if it != t { res = ref L.emit1(ir.OP_BITCAST, t, res); }
    res
}

// ---------------------------------------------------------------- generated binary encoding

fn encBytes(ref lower.Lower L, int sb, int p, int n) {
    let wb = ref L.method(lexpr.strbufType(ref L), "writeBytes");
    let nv = ref L.i64(n);
    var args = List<int>();
    ref args.push(sb);
    ref args.push(p);
    ref args.push(nv);
    callFiVals(ref L, wb, args);
}

fn encAt(ref lower.Lower L, int t, int v, int off, int sb) {
    let q = ref L.ptrAdd(v, off);
    callGlue2(ref L, "enc", t, q, sb);
}

fn genEnc(ref lower.Lower L, int t, int v, int sb) {
    let st = ref L.scalarOf(t);
    if st >= 0 {
        if st == ir.I1 {
            let tmp = ref L.alloca(1, 1);
            let ld = ref L.load(ir.I1, v);
            let z = ref L.emit1(ir.OP_ZEXT, ir.I8, ld);
            ref L.store(tmp, z);
            encBytes(ref L, sb, tmp, 1);
            return;
        }
        encBytes(ref L, sb, v, ir.size(st));
        return;
    }
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM {
        // str
        let p8 = ref L.ptrAdd(v, 8);
        let n = ref L.load(ir.I64, p8);
        let tmp = ref L.alloca(4, 4);
        let tr = ref L.emit1(ir.OP_TRUNC, ir.I32, n);
        ref L.store(tmp, tr);
        encBytes(ref L, sb, tmp, 4);
        let wb = ref L.method(lexpr.strbufType(ref L), "writeBytes");
        let data = ref L.load(ir.PTR, v);
        var args = List<int>();
        ref args.push(sb);
        ref args.push(data);
        ref args.push(n);
        callFiVals(ref L, wb, args);
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        if L.c.ty.sPacked[si] {
            let size = L.c.ty.sSize[si];
            let tmp = ref L.alloca(size, 1);
            callGlue2(ref L, "bytes", t, tmp, v);
            encBytes(ref L, sb, tmp, size);
            return;
        }
        if L.c.ty.sDecl[si] == L.c.listDecl {
            let el = L.c.ty.listAt(t, 0);
            let es = ref L.sizeOf(el);
            let data = ref L.load(ir.PTR, v);
            let p8 = ref L.ptrAdd(v, 8);
            let n = ref L.load(ir.I64, p8);
            let tmp = ref L.alloca(4, 4);
            let tr = ref L.emit1(ir.OP_TRUNC, ir.I32, n);
            ref L.store(tmp, tr);
            encBytes(ref L, sb, tmp, 4);
            let iv = ref L.alloca(8, 8);
            let z = ref L.i64(0);
            ref L.store(iv, z);
            let head = ref L.newBlock();
            let body = ref L.newBlock();
            let done = ref L.newBlock();
            ref L.jump(head);
            ref L.setBlock(head);
            let ic = ref L.load(ir.I64, iv);
            let c = lstmt.icmp(ref L, ir.PRED_SLT, ic, n);
            ref L.branch(c, body, done);
            ref L.setBlock(body);
            let i = ref L.load(ir.I64, iv);
            let esv = ref L.i64(es);
            let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
            let ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, data, off);
            callGlue2(ref L, "enc", el, ep, sb);
            let one = ref L.i64(1);
            let nx = ref L.emit2(ir.OP_ADD, ir.I64, i, one);
            ref L.store(iv, nx);
            ref L.jump(head);
            ref L.setBlock(done);
            return;
        }
        let fList14 = L.c.ty.sFields[si];
        for f in fList14 {
            let off = ref L.fieldOffset(t, f);
            encAt(ref L, L.c.ty.fType[f], v, off, sb);
        }
    } else if k == types.T_ENUM {
        encBytes(ref L, sb, v, 4);
        let tag = ref L.load(ir.I32, v);
        for vr in L.c.ty.enumVariants(t) {
            let j = variantIf(ref L, tag, vr);
            var i = 0;
            let fList15 = L.c.ty.vFields[vr];
            for f in fList15 {
                let off = ref L.variantFieldOffset(vr, i);
                encAt(ref L, L.c.ty.fType[f], v, off, sb);
                i += 1;
            }
            ifEnd(ref L, j);
        }
    } else if k == types.T_NULLABLE {
        // the wire format keeps its flag byte for niche nullables too
        let has = lstmt.nullHas(ref L, v, t);
        let hp = ref L.alloca(1, 1);
        let z = ref L.emit1(ir.OP_ZEXT, ir.I8, has);
        ref L.store(hp, z);
        encBytes(ref L, sb, hp, 1);
        let j = ifBegin(ref L, has);
        callGlue2(ref L, "enc", L.c.ty.elem[t], v, sb);
        ifEnd(ref L, j);
    } else if k == types.T_TUPLE {
        var i = 0;
        for e in L.c.ty.listOf(t) {
            let off = ref L.tupleOffset(t, i);
            encAt(ref L, e, v, off, sb);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            encAt(ref L, el, v, i * es, sb);
            i += 1;
        }
    }
}

// decTake checks that k bytes remain and returns their address, advancing
// pos; on shortage it returns false from the glue function.
fn decTake(ref lower.Lower L, int data, int n, int pos, int k) : int {
    let cur = ref L.load(ir.I64, pos);
    let kv = ref L.i64(k);
    let end = ref L.emit2(ir.OP_ADD, ir.I64, cur, kv);
    let bad = ref L.newBlock();
    let ok = ref L.newBlock();
    let c = lstmt.icmp(ref L, ir.PRED_SGT, end, n);
    ref L.branch(c, bad, ok);
    ref L.setBlock(bad);
    lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
    ref L.setBlock(ok);
    ref L.store(pos, end);
    ref L.emit2(ir.OP_PTRADD, ir.PTR, data, cur)
}

fn decSub(ref lower.Lower L, int t, int out, int data, int n, int pos) {
    var args = List<int>();
    ref args.push(out);
    ref args.push(data);
    ref args.push(n);
    ref args.push(pos);
    let ok = callGlueN(ref L, "dec", t, args);
    let bad = ref L.newBlock();
    let good = ref L.newBlock();
    ref L.branch(ok, good, bad);
    ref L.setBlock(bad);
    lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
    ref L.setBlock(good);
}

fn decAt(ref lower.Lower L, int t, int out, int off, int data, int n, int pos) {
    let q = ref L.ptrAdd(out, off);
    decSub(ref L, t, q, data, n, pos);
}

fn genDec(ref lower.Lower L, int t, int out, int data, int n, int pos) {
    let st = ref L.scalarOf(t);
    if st >= 0 {
        if st == ir.I1 {
            let p = decTake(ref L, data, n, pos, 1);
            let b = ref L.load(ir.I8, p);
            let z = ref L.iconst(ir.I8, 0);
            let c = lstmt.icmp(ref L, ir.PRED_NE, b, z);
            ref L.store(out, c);
            return;
        }
        let p = decTake(ref L, data, n, pos, ir.size(st));
        ref L.memcpy(out, p, ir.size(st));
        return;
    }
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM {
        // str
        let lp = decTake(ref L, data, n, pos, 4);
        let l32 = ref L.load(ir.I32, lp);
        let ln = ref L.emit1(ir.OP_ZEXT, ir.I64, l32);
        let cur = ref L.load(ir.I64, pos);
        let end = ref L.emit2(ir.OP_ADD, ir.I64, cur, ln);
        let bad = ref L.newBlock();
        let ok = ref L.newBlock();
        let c = lstmt.icmp(ref L, ir.PRED_SGT, end, n);
        ref L.branch(c, bad, ok);
        ref L.setBlock(bad);
        lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
        ref L.setBlock(ok);
        ref L.store(pos, end);
        let src = ref L.emit2(ir.OP_PTRADD, ir.PTR, data, cur);
        let s = callFiVals(ref L, ref L.std("strFromBytes"), two(src, ln));
        ref L.memcpy(out, s.v, 24);
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        if L.c.ty.sPacked[si] {
            let p = decTake(ref L, data, n, pos, L.c.ty.sSize[si]);
            callGlue2(ref L, "frombytes", t, out, p);
            return;
        }
        lvirt.setVtable(ref L, out, t);
        lvirt.markLive(ref L, out, t);
        if L.c.ty.sDecl[si] == L.c.listDecl {
            let el = L.c.ty.listAt(t, 0);
            let es = ref L.sizeOf(el);
            let lp = decTake(ref L, data, n, pos, 4);
            let l32 = ref L.load(ir.I32, lp);
            let cnt = ref L.emit1(ir.OP_ZEXT, ir.I64, l32);
            // List.withCapacity then decode elements in place
            let wc = ccall.staticCands(ref L.c, t, "withCapacity");
            var fi = -1;
            var ci = 0;
            while ci < wc.fd.len() {
                fi = ref L.c.instFn(wc.fd[ci], wc.env[ci], t, wc.fd[ci]);
                ci += 1;
            }
            ref L.c.drain();
            let lst = callFiVals(ref L, fi, one1(cnt));
            ref L.memcpy(out, lst.v, 24);
            let buf = ref L.load(ir.PTR, out);
            let iv = ref L.alloca(8, 8);
            let z = ref L.i64(0);
            ref L.store(iv, z);
            let head = ref L.newBlock();
            let body = ref L.newBlock();
            let done = ref L.newBlock();
            ref L.jump(head);
            ref L.setBlock(head);
            let ic = ref L.load(ir.I64, iv);
            let c = lstmt.icmp(ref L, ir.PRED_SLT, ic, cnt);
            ref L.branch(c, body, done);
            ref L.setBlock(body);
            let i = ref L.load(ir.I64, iv);
            let esv = ref L.i64(es);
            let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
            let ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, buf, off);
            decSub(ref L, el, ep, data, n, pos);
            let one = ref L.i64(1);
            let i2 = ref L.emit2(ir.OP_ADD, ir.I64, i, one);
            ref L.store(iv, i2);
            let p8 = ref L.ptrAdd(out, 8);
            ref L.store(p8, i2);
            ref L.jump(head);
            ref L.setBlock(done);
            return;
        }
        let fList16 = L.c.ty.sFields[si];
        for f in fList16 {
            let off = ref L.fieldOffset(t, f);
            decAt(ref L, L.c.ty.fType[f], out, off, data, n, pos);
        }
    } else if k == types.T_ENUM {
        let p = decTake(ref L, data, n, pos, 4);
        let tag = ref L.load(ir.I32, p);
        ref L.store(out, tag);
        let bad = ref L.newBlock();
        let ok = ref L.newBlock();
        let nv = ref L.iconst(ir.I32, L.c.ty.enumVariants(t).len());
        let c = lstmt.icmp(ref L, ir.PRED_UGE, tag, nv);
        ref L.branch(c, bad, ok);
        ref L.setBlock(bad);
        lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
        ref L.setBlock(ok);
        let tag2 = ref L.load(ir.I32, out);
        for vr in L.c.ty.enumVariants(t) {
            let j = variantIf(ref L, tag2, vr);
            var i = 0;
            let fList17 = L.c.ty.vFields[vr];
            for f in fList17 {
                let off = ref L.variantFieldOffset(vr, i);
                decAt(ref L, L.c.ty.fType[f], out, off, data, n, pos);
                i += 1;
            }
            ifEnd(ref L, j);
        }
    } else if k == types.T_NULLABLE {
        let p = decTake(ref L, data, n, pos, 1);
        let b = ref L.load(ir.I8, p);
        let z = ref L.iconst(ir.I8, 0);
        let has = lstmt.icmp(ref L, ir.PRED_NE, b, z);
        if L.c.nicheNullable(t) {
            let np = ref L.iconst(ir.PTR, 0);
            ref L.store(out, np);
        } else {
            let off = lstmt.nullableHasOff(ref L, t);
            let hp = ref L.ptrAdd(out, off);
            ref L.store(hp, has);
        }
        let j = ifBegin(ref L, has);
        decSub(ref L, L.c.ty.elem[t], out, data, n, pos);
        if L.c.nicheNullable(t) { lstmt.nullMarkSome(ref L, out, t); }
        ifEnd(ref L, j);
    } else if k == types.T_TUPLE {
        var i = 0;
        for e in L.c.ty.listOf(t) {
            let off = ref L.tupleOffset(t, i);
            decAt(ref L, e, out, off, data, n, pos);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            decAt(ref L, el, out, i * es, data, n, pos);
            i += 1;
        }
    }
}

// ---------------------------------------------------------------- shaders
// (a port of shader_lower.go)

fn shFieldPtr(ref lower.Lower L, int base, int st, view str name) : int {
    ref L.c.resolveStruct(st);
    let f = lserde.structField(L, st, name);
    ref L.ptrAdd(base, L.c.ty.fOffset[f])
}

fn shSetInt(ref lower.Lower L, int base, int st, view str name, int v) {
    ref L.c.resolveStruct(st);
    let f = lserde.structField(L, st, name);
    let t = ref L.scalarOf(L.c.ty.fType[f]);
    let p = ref L.ptrAdd(base, L.c.ty.fOffset[f]);
    let x = ref L.iconst(t, v);
    ref L.store(p, x);
}

fn shSetStr(ref lower.Lower L, int tmp, int st, view str name, str text) {
    let f = lserde.structField(L, st, name);
    let p = ref L.ptrAdd(tmp, L.c.ty.fOffset[f]);
    let ga = ref L.emit0(ir.OP_GLOBALADDR, ir.PTR);
    let sym = ref L.strData(text);
    ref L.setSym(ga, sym);
    ref L.store(p, ga);
    let p8 = ref L.ptrAdd(p, 8);
    let n = ref L.i64(text.len());
    ref L.store(p8, n);
    let p16 = ref L.ptrAdd(p, 16);
    let z = ref L.iconst(ir.PTR, 0);
    ref L.store(p16, z);
}

fn bytesStr(view List<u8> bs) : str {
    var sb = StrBuf.new();
    for x in bs { ref sb.writeByte(x); }
    sb.str()
}

// shElem returns the address of element i of the array field name; its
// struct type in L.out2.
fn shElem(ref lower.Lower L, int tmp, int st, view str name, int i) : int {
    let f = lserde.structField(L, st, name);
    let es = L.c.ty.elem[L.c.ty.fType[f]];
    ref L.c.resolveStruct(es);
    let size = L.c.ty.sSize[L.c.ty.info[es]];
    let p = ref L.ptrAdd(tmp, L.c.ty.fOffset[f] + i * size);
    L.out2 = es;
    p
}

fn shLimit(ref lower.Lower L, int call, int st, view str field, view str sname, int n) : int {
    let f = lserde.structField(L, st, field);
    let max = L.c.ty.n[L.c.ty.fType[f]];
    if n > max {
        ref L.c.errf(call, "shader {sname} has {n} {field}; ShaderCode holds {max}");
        return max;
    }
    n
}

// shaderCode lowers core.shader(f) to a ShaderCode value holding f's
// compiled code and interface, all constant data.
fn shaderCode(ref lower.Lower L, int call, view List<int> finals) : lower.Lval {
    let fi = ccall.shaderFnOf(L.c, finals[0]);
    let oi = L.c.shaders.get(fi);
    let st = L.c.nT[call];
    ref L.c.resolveStruct(st);
    let tmp = ref L.allocaT(st);
    let size = ref L.sizeOf(st);
    ref L.memzero(tmp, size);
    if oi <= 0 {
        ref L.c.errf(call, "internal: {L.c.tr.s[L.c.fiDecl[fi]]} was not compiled as a shader");
        return lower.lv(tmp, true, true);
    }
    let o = L.c.shOuts[oi - 1];
    let m = o.m;
    shSetInt(ref L, tmp, st, "stage", m.stage);
    shSetStr(ref L, tmp, st, "name", m.name);
    shSetStr(ref L, tmp, st, "entry", m.entryName());
    // a program carries the code its target's GPU APIs read: WGSL on the
    // web, SPIR-V, MSL and HLSL (and DXBC, a Metal library) elsewhere
    if L.c.targetOS() == "web" {
        shSetStr(ref L, tmp, st, "wgsl", o.wgsl);
    } else {
        shSetStr(ref L, tmp, st, "spirv", bytesStr(o.spirv));
        shSetStr(ref L, tmp, st, "msl", o.msl);
        shSetStr(ref L, tmp, st, "hlsl", o.hlsl);
        shSetStr(ref L, tmp, st, "dxbc", bytesStr(o.dxbc));
        shSetStr(ref L, tmp, st, "metallib", bytesStr(o.metallib));
    }
    shSetInt(ref L, tmp, st, "groupX", m.wg0);
    shSetInt(ref L, tmp, st, "groupY", m.wg1);
    shSetInt(ref L, tmp, st, "groupZ", m.wg2);
    let nb = shLimit(ref L, call, st, "buffers", m.name, o.bufStride.len());
    shSetInt(ref L, tmp, st, "bufferCount", nb);
    var i = 0;
    while i < nb {
        let p = shElem(ref L, tmp, st, "buffers", i);
        let es = L.out2;
        shSetInt(ref L, p, es, "stride", o.bufStride[i]);
        shSetInt(ref L, p, es, "instance", if o.bufInstance[i] { 1 } else { 0 });
        i += 1;
    }
    let na = shLimit(ref L, call, st, "attrs", m.name, o.attrLocation.len());
    shSetInt(ref L, tmp, st, "attrCount", na);
    i = 0;
    while i < na {
        let p = shElem(ref L, tmp, st, "attrs", i);
        let es = L.out2;
        shSetInt(ref L, p, es, "location", o.attrLocation[i]);
        shSetInt(ref L, p, es, "buffer", o.attrBuffer[i]);
        shSetInt(ref L, p, es, "offset", o.attrOffset[i]);
        shSetInt(ref L, p, es, "format", o.attrFormat[i]);
        i += 1;
    }
    let binds = o.bindings();
    let n = shLimit(ref L, call, st, "bindings", m.name, binds.len());
    shSetInt(ref L, tmp, st, "bindingCount", n);
    i = 0;
    while i < n {
        let bi = binds[i];
        let p = shElem(ref L, tmp, st, "bindings", i);
        let es = L.out2;
        shSetInt(ref L, p, es, "kind", m.bKind[bi]);
        shSetInt(ref L, p, es, "slot", m.bSlot[bi]);
        shSetInt(ref L, p, es, "size", m.bSize[bi]);
        shSetInt(ref L, p, es, "set", m.bSet[bi]);
        shSetInt(ref L, p, es, "binding", m.bBinding[bi]);
        shSetInt(ref L, p, es, "metal", m.bMetal[bi]);
        shSetInt(ref L, p, es, "hlsl", m.bHLSL[bi]);
        i += 1;
    }
    if L.c.targetOS() != "web" { shSetStr(ref L, tmp, st, "spirvPlain", bytesStr(o.spirvPlain)); }
    shSetInt(ref L, tmp, st, "features", o.features);
    shSetInt(ref L, tmp, st, "subgroupSize", m.subgroupSize);
    shSetInt(ref L, tmp, st, "workgroupBytes", m.wgBytes);
    let nc = shLimit(ref L, call, st, "coops", m.name, o.coops.len() / 6);
    shSetInt(ref L, tmp, st, "coopCount", nc);
    i = 0;
    while i < nc {
        let p = shElem(ref L, tmp, st, "coops", i);
        let es = L.out2;
        let names = ["m", "n", "k", "a", "b", "c"];
        for k in 0..6 {
            let v = o.coops[i * 6 + k];
            shSetInt(ref L, p, es, names[k], k < 3 ? v : sir.coopScalar(v));
        }
        i += 1;
    }
    lower.lv(tmp, true, true)
}
