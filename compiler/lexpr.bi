// lexpr: lowering of expressions (a port of lower_expr.go).
//
// Go's valueOf(t, func(dst) { ... }) is `let dst = valueBegin(ref L, t);
// ...; valueEnd(ref L, t, dst)`; the code in between writes the value to
// dst (-1 for a void value).

import util;
import ast;
import types;
import checker;
import cexpr;
import cconst;
import cnarrow;
import cstmt;
import mir.ir;
import lower;
import lstmt;
import lcall;
import lvirt;
import ldebug;

// expr lowers e including its contextual conversion.
fn expr(ref lower.Lower L, int e) : lower.Lval {
    let old = ldebug.setPos(ref L, e);
    let r = raw(ref L, e);
    let to = L.c.conv(e);
    let from = L.c.tyOf(e);
    if to < 0 || to == from || from == types.K_UINT || from == types.K_UFLOAT {
        L.fs.pos = old;
        return r;
    }
    let out = convert(ref L, r, from, to);
    L.fs.pos = old;
    out
}

fn scalar(ref lower.Lower L, int e) : int {
    let r = expr(ref L, e);
    if r.agg {
        ref L.c.errf(e, "internal: expected a scalar for {L.c.typeStr(L.c.finalType(e))}");
        return ref L.iconst(ir.I64, 0);
    }
    if r.v < 0 { return ref L.iconst(ir.I64, 0); }
    r.v
}

// ownedPtr returns a pointer to an owned copy of aggregate e.
fn ownedPtr(ref lower.Lower L, int e) : int {
    let r = consumed(ref L, e);
    ownLval(ref L, r, L.c.finalType(e))
}

// consumed lowers e where its value is taken over (stored, assigned,
// passed by value): at the last use of a local it moves the local out
// instead of copying it, so x.f = parts or ref out.push(name) don't copy
// a list or string the function never reads again.
fn consumed(ref lower.Lower L, int e) : lower.Lval {
    let p = movable(ref L, e);
    if p < 0 { return expr(ref L, e); }
    let t = L.c.tyOf(e);
    let sz = ref L.sizeOf(t);
    let tmp = ref L.allocaT(t);
    ref L.memcpy(tmp, p, sz);
    ref L.memzero(p, sz);
    lstmt.noteMoved(ref L, p);
    let r = lower.lv(tmp, true, true);
    let to = L.c.conv(e);
    if to < 0 || to == t { return r; }
    convert(ref L, r, t, to)
}

// wrapsByMove reports whether converting an owned from to `to` moves it
// into the result rather than copying it: wrapping it in a nullable
// (T to T?) or a result (T to T ! E, E to T ! E), or a chain of those
// (T to T? ! E). A local's last use there moves into the wrapper (#570).
fn wrapsByMove(view lower.Lower L, int from, int to) : bool {
    if from < 0 || to < 0 || from == to { return false; }
    if L.c.ty.kind[to] == types.T_NULLABLE {
        let el = L.c.ty.elem[to];
        return el == from || wrapsByMove(L, from, el);
    }
    if L.c.ty.isResult(to) {
        let okT = L.c.ty.resultOk(to);
        if okT == types.K_VOID { return false; }
        return okT == from || L.c.ty.resultErr(to) == from || wrapsByMove(L, from, okT);
    }
    false
}

// wrapConv is e's conversion when it wraps e's value by a move
// (wrapsByMove), -1 when e has no conversion and -2 for any other.
fn wrapConv(view lower.Lower L, int e) : int {
    let to = L.c.conv(e);
    let from = L.c.tyOf(e);
    if to < 0 || to == from { return -1; }
    if wrapsByMove(L, from, to) { return to; }
    -2
}

// plainCopy reports whether copying a t only copies memory, so a move
// in its place can't be observed: strings, std's lists, maps, StrBuf and
// collections of such, and structs, enums, tuples, arrays and nullables
// of them. A type with clone or drop hooks of its own (whose calls, or
// whose missing clone, a program sees), a Shared handle (its refCount)
// or a struct with virtual methods is copied as written. A recursive type
// (enum Json { Array(List<Json>), ... }) is plain when every type on its
// cycle is: `path` holds the types being checked, and meeting one of them
// again adds nothing new to check (#505).
fn plainCopy(ref lower.Lower L, int t, ref List<int> path) : bool {
    if t < 0 { return false; }
    if path.contains(t) { return true; }
    if path.len() > 64 { return false; }
    ref path.push(t);
    let r = plainCopyOf(ref L, t, ref path);
    let x = ref path.pop();
    r
}

fn plainCopyOf(ref lower.Lower L, int t, ref List<int> path) : bool {
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM { return true; }
    if k == types.T_NULLABLE || k == types.T_ARRAY || k == types.T_RANGED || k == types.T_DISTINCT { return plainCopy(ref L, L.c.ty.elem[t], ref path); }
    if k == types.T_TUPLE {
        for e in L.c.ty.listOf(t) {
            if !plainCopy(ref L, e, ref path) { return false; }
        }
        return true;
    }
    if k == types.T_ENUM {
        for v in L.c.ty.enumVariants(t) {
            let fs = L.c.ty.vFields[v];
            for f in fs {
                if !plainCopy(ref L, L.c.ty.fType[f], ref path) { return false; }
            }
        }
        return true;
    }
    if k != types.T_STRUCT { return false; }
    ref L.c.resolveStruct(t);
    ref L.c.structHooks(t);
    let si = L.c.ty.info[t];
    if L.c.ty.sPoly[si] || L.c.ty.sBase[si] >= 0 { return false; }
    if L.c.ty.sDropHook[si] >= 0 || L.c.ty.sCloneHook[si] >= 0 {
        let m = L.c.ty.sMod[si];
        if m < 0 || !L.c.mIsStd[m] { return false; }
        var name = L.c.typeStr(t);
        let lt = name.find("<");
        if lt != null { name = name.sub(0, lt); }
        let dot = util.lastByte(name, 46);
        if dot >= 0 { name = name.sub(dot + 1, name.len()); }
        if name != "List" && name != "Map" && name != "StrBuf" && name != "Set" && name != "Deque" && name != "SortedMap" && name != "SortedSet" && name != "BitSet" && name != "Counter" && name != "MultiMap" {
            return false;
        }
        var i = 0;
        while i < L.c.ty.ll[t] {
            if !plainCopy(ref L, L.c.ty.listAt(t, i), ref path) { return false; }
            i += 1;
        }
        return true;
    }
    let fs = L.c.ty.sFields[si];
    for f in fs {
        if !plainCopy(ref L, L.c.ty.fType[f], ref path) { return false; }
    }
    true
}

// movable is the slot of the local that name e reads when e is that
// local's last use (cexpr.countUse) and moving it out is unobservable:
// a local or by-value parameter (which the function owns) of the innermost
// scope (so no loop runs between its declaration and e), with a drop, not narrowed, bound, captured, sliced
// or read by a defer. -1 otherwise.
fn movable(ref lower.Lower L, int e) : int {
    if L.c.tr.kind[e] != ast.N_NAME || wrapConv(L, e) == -2 { return -1; }
    let s = L.c.nSym[e];
    if s < 0 || L.c.syKind[s] != checker.S_VAR || L.c.syNarrowOf[s] >= 0 { return -1; }
    if L.c.syBinding[s] || L.c.syReduce[s] || L.c.syParElem[s] { return -1; }
    if L.c.syIsParam[s] && L.c.syMode[s] != ast.M_VALUE { return -1; }
    if !cexpr.lastUseMoves(L.c, s, e) { return -1; }
    let t = L.c.tyOf(e);
    var plainPath = List<int>();
    if t != L.c.syType[s] || !ref L.isAgg(t) || !ref L.c.needsDrop(t) || !plainCopy(ref L, t, ref plainPath) { return -1; }
    if L.fs.bind.get(s) >= 0 || deferPending(L) { return -1; }
    let p = L.fs.locals.get(s);
    if p < 0 { return -1; }
    let f = lstmt.scopeFrame(L);
    if f < 0 || !L.fs.frames[f].aPtr.contains(p) { return -1; }
    p
}

fn ownLval(ref lower.Lower L, lower.Lval r, int t) : int {
    if !r.agg {
        // scalar: spill into a temp (rare: scalar -> aggregate contexts)
        let st = ref L.scalarOf(t);
        let tmp = ref L.alloca(ir.size(st), ir.size(st));
        ref L.store(tmp, r.v);
        return tmp;
    }
    if r.owned { return r.v; }
    copyValue(ref L, r.v, t)
}

// copyValue makes an owned copy of the aggregate at src.
fn copyValue(ref lower.Lower L, int src, int t) : int {
    let tmp = ref L.allocaT(t);
    copyInto(ref L, tmp, src, t);
    tmp
}

fn copyInto(ref lower.Lower L, int dst, int src, int t) {
    let s = ref L.sizeOf(t);
    if !ref L.c.needsDrop(t) {
        ref L.memcpy(dst, src, s);
    } else {
        // reported where the copy is made: inside a tuple, array or
        // nullable, the struct's copy is in glue lowered later, at no
        // position of the program's (curPos is lower.GLUE_POS there, and
        // the copy that needs the glue has been reported)
        let bad = if L.curPos == lower.GLUE_POS { -1 } else { noCopyType(L, t, 0) };
        if bad >= 0 {
            ref L.c.errf(L.curPos, "cannot copy a value of type {L.c.typeStr(bad)}: it defines drop but not clone (pass it by ref/view instead)");
        }
        lcall.callGlue2(ref L, "copy", t, dst, src);
    }
    // a copy is a value of exactly t, even made from a struct extending t
    lvirt.setVtable(ref L, dst, t);
}

// noCopyType returns the struct that defines drop but not clone that
// copying a t would copy (t itself, or one in a struct, enum, tuple,
// array or nullable t), or -1.
fn noCopyType(view lower.Lower L, int t, int depth) : int {
    if t < 0 || depth > 32 { return -1; }
    let k = L.c.ty.kind[t];
    if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        if L.c.ty.sCloneHook[si] >= 0 { return -1; }
        if hasDropHook(L, t) { return t; }
        var i = 0;
        while i < L.c.ty.sFields[si].len() {
            let b = noCopyType(L, L.c.ty.fType[L.c.ty.sFields[si][i]], depth + 1);
            if b >= 0 { return b; }
            i += 1;
        }
        return -1;
    }
    if k == types.T_ENUM {
        let ei = L.c.ty.info[t];
        var vi = 0;
        while vi < L.c.ty.eVariants[ei].len() {
            let v = L.c.ty.eVariants[ei][vi];
            var fi = 0;
            while fi < L.c.ty.vFields[v].len() {
                let b = noCopyType(L, L.c.ty.fType[L.c.ty.vFields[v][fi]], depth + 1);
                if b >= 0 { return b; }
                fi += 1;
            }
            vi += 1;
        }
        return -1;
    }
    if k == types.T_ARRAY || k == types.T_NULLABLE { return noCopyType(L, L.c.ty.elem[t], depth + 1); }
    if k == types.T_TUPLE {
        var i = 0;
        while i < L.c.ty.ll[t] {
            let b = noCopyType(L, L.c.ty.listAt(t, i), depth + 1);
            if b >= 0 { return b; }
            i += 1;
        }
    }
    -1
}

// hasDropHook reports whether st or a struct it extends defines drop.
fn hasDropHook(view lower.Lower L, int st) : bool {
    var x = st;
    while x >= 0 {
        let xi = L.c.ty.info[x];
        if L.c.ty.sDropHook[xi] >= 0 { return true; }
        x = L.c.ty.sBase[xi];
    }
    false
}

fn dropAt(ref lower.Lower L, int p, int t) {
    if !ref L.c.needsDrop(t) || L.fs.b < 0 { return; }
    lcall.callGlue(ref L, "drop", t, p);
}

// storeMove evaluates e as owned and moves it into dst.
fn storeMove(ref lower.Lower L, int dst, int e) {
    if L.c.tr.kind[e] == ast.N_REPEATLIT && L.c.conv(e) < 0 {
        // filled in place: dst is fresh memory, as everywhere storeMove is used
        let old = ldebug.setPos(ref L, e);
        lcall.repeatLitInto(ref L, dst, e);
        L.fs.pos = old;
        return;
    }
    let t = L.c.finalType(e);
    if t == types.K_VOID || L.c.tyOf(e) == types.K_NEVER {
        discard(ref L, e);
        return;
    }
    let r = consumed(ref L, e);
    moveInto(ref L, dst, r, t);
}

// storeMoveLocal is storeMove, but moves out of a plain local variable
// whose scope is ending, leaving it zeroed so its drop is a no-op.
fn storeMoveLocal(ref lower.Lower L, int dst, int e) { storeMoveLocalIf(ref L, dst, e, true); }

// storeMoveLocalIf moves a local declared outside the innermost scope only
// when outer is true: a block's value that is not the function's result
// copies such a local, which is still live after the block.
fn storeMoveLocalIf(ref lower.Lower L, int dst, int e, bool outer0) {
    // a pending defer may still read an outer local, so it is copied
    let outer = outer0 && !deferPending(L);
    var inner = e;
    while L.c.tr.kind[inner] == ast.N_PAREN && L.c.conv(inner) < 0 { inner = L.c.tr.a[inner]; }
    // the local may be wrapped on the way (return v; from a T? or T ! E
    // function): it moves into the wrapper all the same (#570)
    let wrap = wrapConv(L, inner);
    if L.c.tr.kind[inner] == ast.N_NAME && L.c.nSym[inner] >= 0 && L.c.syKind[L.c.nSym[inner]] == checker.S_VAR && wrap != -2 && (inner == e || L.c.conv(e) < 0) {
        let s = L.c.nSym[inner];
        let t = L.c.tyOf(inner);
        if ref L.isAgg(t) && ref L.c.needsDrop(t) && L.c.syNarrowOf[s] < 0 && !L.c.syBinding[s] && !L.c.syReduce[s] && (!L.c.syIsParam[s] || L.c.syMode[s] == ast.M_VALUE) && L.fs.borrowSyms.get(s) < 0 {
            let p = L.fs.locals.get(s);
            let sf = lstmt.scopeFrame(L);
            if p >= 0 && (outer || (sf >= 0 && L.fs.frames[sf].aPtr.contains(p) && !frameHasDefer(L.fs.frames[sf]))) {
                let sz = ref L.sizeOf(t);
                if wrap < 0 {
                    ref L.memcpy(dst, p, sz);
                    ref L.memzero(p, sz);
                    lstmt.noteMoved(ref L, p);
                    return;
                }
                let tmp = ref L.allocaT(t);
                ref L.memcpy(tmp, p, sz);
                ref L.memzero(p, sz);
                lstmt.noteMoved(ref L, p);
                let out = convert(ref L, lower.lv(tmp, true, true), t, wrap);
                moveInto(ref L, dst, out, wrap);
                return;
            }
        }
    }
    storeMove(ref L, dst, e);
}

fn frameHasDefer(view lower.Lframe f) : bool {
    var j = 0;
    while j < f.aDefer.len() {
        if f.aDefer[j] >= 0 { return true; }
        j += 1;
    }
    false
}

// deferPending reports whether a defer statement is waiting to run in
// the function being built.
fn deferPending(view lower.Lower L) : bool {
    var i = 0;
    while i < L.fs.frames.len() {
        if frameHasDefer(L.fs.frames[i]) { return true; }
        i += 1;
    }
    false
}

fn moveInto(ref lower.Lower L, int dst, lower.Lval r, int t) {
    if !r.agg {
        if r.v >= 0 { ref L.store(dst, r.v); }
        return;
    }
    let s = ref L.sizeOf(t);
    if r.owned {
        ref L.memcpy(dst, r.v, s);
        return;
    }
    copyInto(ref L, dst, r.v, t);
}

// placePtr returns an address holding e's value (borrowed).
fn placePtr(ref lower.Lower L, int e) : int {
    let r = expr(ref L, e);
    placeOfLval(ref L, r, L.c.finalType(e))
}

fn placeOfLval(ref lower.Lower L, lower.Lval r, int t) : int {
    if r.agg {
        var v = r.v;
        if r.owned {
            if L.vop(v) != ir.OP_ALLOCA && ref L.c.needsDrop(t) {
                // an owned value inside another: move it to a slot of its
                // own, which the statement's temps frame can zero
                let tmp = ref L.allocaT(t);
                let sz = ref L.sizeOf(t);
                ref L.memcpy(tmp, v, sz);
                v = tmp;
            }
            lstmt.registerTemp(ref L, v, t);
        }
        return v;
    }
    let st = ref L.scalarOf(t);
    let sz = ir.size(st);
    let tmp = ref L.alloca(sz, if sz > 1 { sz } else { 1 });
    if r.v >= 0 { ref L.store(tmp, r.v); }
    tmp
}

// discard evaluates e and drops an owned result.
fn discard(ref lower.Lower L, int e) {
    let r = expr(ref L, e);
    let t = L.c.finalType(e);
    if r.agg && r.owned && ref L.c.needsDrop(t) { dropAt(ref L, r.v, t); }
}

// argVal lowers an argument for a parameter of the given mode and type.
fn argVal(ref lower.Lower L, int e, int mode, int t) : int {
    if mode == ast.M_REF {
        let d = L.c.viewDeref.get(e);
        if d >= 0 {
            // a Shared<T> place passed as a ref T: its object (#775)
            let h = addrOf(ref L, e);
            var args = List<int>();
            ref args.push(recvFromPtr(ref L, d, h));
            return lcall.callFiVals(ref L, d, args).v;
        }
        return addrOf(ref L, e);
    }
    if mode == ast.M_VIEW {
        let od = L.c.viewOptDeref.get(e);
        if od >= 0 { return viewOfSharedOpt(ref L, e, od, t); }
        let d = L.c.viewDeref.get(e);
        if d >= 0 {
            // a Shared<T> passed as a view T: the address of its value
            // (the handle itself is held to the end of the statement)
            let h = placePtr(ref L, e);
            var args = List<int>();
            ref args.push(recvFromPtr(ref L, d, h));
            return lcall.callFiVals(ref L, d, args).v;
        }
        if L.c.viewCopy.get(e) >= 0 { return viewCopyOf(ref L, e); }
        let to = L.c.conv(e);
        if to >= 0 && L.c.ty.kind[to] == types.T_NULLABLE && L.c.ty.elem[to] == L.c.tyOf(e) && L.c.nicheNullable(to) {
            return nicheViewArg(ref L, e, to);
        }
        return placePtr(ref L, e);
    }
    if t == types.K_VOID {
        // a void parameter carries no value: evaluate the argument and pass
        // a dummy word
        discard(ref L, e);
        return ref L.i64(0);
    }
    if ref L.isAgg(t) { return ownedPtr(ref L, e); }
    scalar(ref L, e)
}

// viewCopyOf is the address of a copy of place e, dropped at the end of
// the statement: e lies in an object behind a Shared handle that the
// call may change through another handle to it, which could free what a
// view of e itself reads (#785).
fn viewCopyOf(ref lower.Lower L, int e) : int {
    let t = L.c.finalType(e);
    let r = expr(ref L, e);
    if r.owned { return placeOfLval(ref L, r, t); }
    let bad = noCopyType(L, t, 0);
    if bad >= 0 {
        ref L.c.errf(e, "{cstmt.pathName(L.c, e)} must be copied to be passed by view here (the call could free it through another Shared handle to its object), but a {L.c.typeStr(bad)} defines drop but not clone");
        return r.v;
    }
    let p = copyValue(ref L, r.v, t);
    lstmt.registerTemp(ref L, p, t);
    p
}

// nicheViewArg is the address passed for e, a T, to a view parameter of
// type `to`, a T? with no flag (checker.nicheNullable): a present T? has
// T's own bytes, so a T that has a place is viewed where it is, as a view
// T parameter views it, and is not copied into a T? of its own (which
// counted a handle up and down again around every such call). A str made
// from zeroed memory by unsafe code has no data pointer, which would read
// as null there: the empty str is passed in its place.
fn nicheViewArg(ref lower.Lower L, int e, int to) : int {
    let old = ldebug.setPos(ref L, e);
    let from = L.c.tyOf(e);
    let r = raw(ref L, e);
    var p = -1;
    if !r.agg || r.owned {
        p = placeOfLval(ref L, convert(ref L, r, from, to), to);
    } else if L.c.strNullable(to) {
        let empty = ref L.strLit("");
        let d = ref L.load(ir.PTR, r.v);
        let z = ref L.iconst(ir.PTR, 0);
        let isZ = lstmt.icmp(ref L, ir.PRED_EQ, d, z);
        p = ref L.emit3(ir.OP_SELECT, ir.PTR, isZ, empty, r.v);
    } else {
        p = r.v;
    }
    L.fs.pos = old;
    p
}

// viewOfSharedOpt passes e, a Shared<T>?, to a view T? parameter of type
// t (#775): a T? on the stack holding the object's bytes and a set flag,
// or a clear one for null. The callee only reads it and it is never
// dropped, so the object's own fields are not copied or counted; the
// handle is held to the end of the statement, as for a view T.
fn viewOfSharedOpt(ref lower.Lower L, int e, int d, int t) : int {
    let h = placePtr(ref L, e);
    // a Shared<T> (not a T?) is never null
    let word = L.c.ty.kind[L.c.tyOf(e)] == types.T_NULLABLE ? ref L.load(ir.PTR, h) : ref L.iconst(ir.PTR, 1);
    let z = ref L.iconst(ir.PTR, 0);
    let isNull = lstmt.icmp(ref L, ir.PRED_EQ, word, z);
    // deref only computes the object's address from the handle's pointer
    var args = List<int>();
    ref args.push(recvFromPtr(ref L, d, h));
    let obj = lcall.callFiVals(ref L, d, args).v;
    let et = L.c.ty.elem[t];
    let es = ref L.sizeOf(et);
    let tmp = ref L.allocaT(t);
    let blank = ref L.allocaT(et);
    ref L.memzero(blank, es);
    let src = ref L.emit3(ir.OP_SELECT, ir.PTR, isNull, blank, obj);
    ref L.memcpy(tmp, src, es);
    // a T? without a flag (a str, a handle) is null as zeroed bytes
    if !L.c.nicheNullable(t) {
        let present = lstmt.icmp(ref L, ir.PRED_NE, word, z);
        let fp = ref L.ptrAdd(tmp, lstmt.nullableHasOff(ref L, t));
        ref L.store(fp, present);
    }
    tmp
}

// ---------------------------------------------------------------- places

// addrOf returns the address of a place expression.
fn addrOf(ref lower.Lower L, int e) : int {
    let k = L.c.tr.kind[e];
    if k == ast.N_PAREN { return addrOf(ref L, L.c.tr.a[e]); }
    if k == ast.N_NAME {
        let s = L.c.nSym[e];
        if s >= 0 && L.c.syKind[s] == checker.S_VAR { return symAddr(ref L, s); }
    } else if k == ast.N_SELF {
        return symAddr(ref L, L.c.nSym[e]);
    } else if k == ast.N_FIELD {
        let mk = L.c.nKind[e];
        if mk == checker.MK_FIELD || mk == checker.MK_CFIELD || mk == checker.MK_RCFIELD || mk == checker.MK_TUPLEFIELD {
            let x = L.c.tr.a[e];
            var bt = L.c.finalType(x);
            var base = -1;
            if L.c.nStr.get(e) == "ptr" {
                base = scalar(ref L, x);
                bt = L.c.ty.elem[bt];
            } else {
                base = placePtr(ref L, x);
            }
            let deref = L.c.nInst2.get(e);
            if deref >= 0 {
                var args = List<int>();
                ref args.push(recvFromPtr(ref L, deref, base));
                base = lcall.callFiVals(ref L, deref, args).v;
                bt = L.c.ty.elem[L.c.fiRet[deref]];
            }
            if mk == checker.MK_TUPLEFIELD {
                let off = ref L.tupleOffset(bt, L.c.nRef2.get(e));
                return ref L.ptrAdd(base, off);
            }
            let off = ref L.fieldOffset(bt, L.c.nRef[e]);
            return ref L.ptrAdd(base, off);
        }
        if mk == checker.MK_CMEMBER {
            let cs = L.c.nRef3.get(e);
            if L.c.cst.sKind[cs] == "var" {
                let ga = ref L.emit0(ir.OP_GLOBALADDR, ir.PTR);
                ref L.setSym(ga, L.c.cst.sName[cs]);
                importData(ref L, L.c.cst.sName[cs], L.c.cst.sLib[cs]);
                return ga;
            }
        }
    } else if k == ast.N_INDEX {
        return indexAddr(ref L, e);
    } else if k == ast.N_UNARY {
        if L.c.tr.a[e] == 22 { return scalar(ref L, L.c.tr.b[e]); }
    } else if k == ast.N_PLACE {
        return L.c.tr.a[e];
    } else if k == ast.N_UNWRAP {
        let x = L.c.tr.a[e];
        let xt = L.c.finalType(x);
        if L.c.ty.kind[xt] == types.T_NULLABLE && cstmt.isPlaceExpr(L.c, x) {
            // x! of a nullable place: its value sits at the start of the
            // T?, so the place is x's own address once x is known to hold one
            let p = addrOf(ref L, x);
            let okB = ref L.newBlock();
            let badB = ref L.newBlock();
            let has = lstmt.nullHas(ref L, p, xt);
            ref L.branch(has, okB, badB);
            ref L.setBlock(badB);
            L.curPos = e;
            panicMsg(ref L, "unwrapped a null value");
            ref L.setBlock(okB);
            return p;
        }
    }
    // not a place: materialize
    placePtr(ref L, e)
}

fn importData(ref lower.Lower L, str name, str lib) {
    if L.m.globalIndex(name) < 0 {
        var g = ir.newGlobal(name, 0, 0);
        g.linkage = ir.LINK_IMPORT;
        g.lib = lib;
        ref L.m.addGlobal(g);
    }
}

fn symAddr(ref lower.Lower L, int s) : int {
    if L.c.syNarrowOf[s] >= 0 { return symAddr(ref L, L.c.syNarrowOf[s]); }
    let b = L.fs.bind.get(s);
    if b >= 0 { return b; }
    let p = L.fs.locals.get(s);
    if p >= 0 { return p; }
    // captured: env holds pointers in capture order
    if L.fs.env >= 0 && L.fs.ctx >= 0 {
        let caps = lstmt.sortedSyms(L.c.cxCaptures[L.fs.ctx]);
        var i = 0;
        while i < caps.len() {
            if caps[i] == s {
                let ep = ref L.ptrAdd(L.fs.env, 8 * i);
                return ref L.load(ir.PTR, ep);
            }
            i += 1;
        }
    }
    ref L.c.errf(L.c.syPos[s], "internal: no storage for {L.c.syName[s]}");
    ref L.alloca(8, 8)
}

fn indexAddr(ref lower.Lower L, int ix) : int {
    let b = L.c.nStr.get(ix);
    let x = L.c.tr.a[ix];
    let i0 = L.c.tr.kid(ix, 0);
    if b == "ptr" {
        let p = scalar(ref L, x);
        let i = scalar(ref L, i0);
        let es = ref L.sizeOf(L.c.tyOf(ix));
        let i64 = lstmt.toI64(ref L, i, L.c.finalType(i0));
        let esv = ref L.i64(es);
        let off = ref L.emit2(ir.OP_MUL, ir.I64, i64, esv);
        return ref L.emit2(ir.OP_PTRADD, ir.PTR, p, off);
    }
    if b == "array" {
        let at = L.c.finalType(x);
        let base = placePtr(ref L, x);
        let i = lstmt.toI64(ref L, scalar(ref L, i0), L.c.finalType(i0));
        if L.checks {
            let n = ref L.i64(L.c.ty.n[at]);
            boundsCheck(ref L, i, n);
        }
        let es = ref L.sizeOf(L.c.ty.elem[at]);
        let esv = ref L.i64(es);
        let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
        return ref L.emit2(ir.OP_PTRADD, ir.PTR, base, off);
    }
    let fi = L.c.nInst[ix];
    var recv = -1;
    lstmt.argsBegin(ref L);
    if L.c.tr.c[L.c.fiDecl[fi]] == ast.M_VALUE {
        if ref L.isAgg(L.c.fiSelf[fi]) {
            recv = ownedPtr(ref L, x);
            lstmt.pendingArg(ref L, recv, L.c.fiSelf[fi]);
        } else {
            recv = scalar(ref L, x);
        }
    } else {
        recv = placePtr(ref L, x);
    }
    var args = List<int>();
    ref args.push(recv);
    var i = 0;
    while i < L.c.tr.count(ix) {
        ref args.push(lcall.byValueArg(ref L, L.c.tr.kid(ix, i), L.c.fiPTypes[fi][2 * i], L.c.fiPTypes[fi][2 * i + 1]));
        i += 1;
    }
    lstmt.argsEnd(ref L);
    lcall.callFiVals(ref L, fi, args).v
}

// boundsCheck emits the canonical check the optimizer recognizes:
// if (u64)i >= (u64)n { panicIndex(i, n) }
fn boundsCheck(ref lower.Lower L, int i, int n) {
    let bad = ref L.newBlock();
    let ok = ref L.newBlock();
    let c = lstmt.icmp(ref L, ir.PRED_UGE, i, n);
    ref L.branch(c, bad, ok);
    L.fs.b = -1;
    L.m.funcs[L.fs.fi].bLikely[bad] = 0;
    ref L.setBlock(bad);
    let fi = ref L.std("panicIndex");
    if fi >= 0 {
        var args = List<int>();
        ref args.push(i);
        ref args.push(n);
        lcall.callFiVals(ref L, fi, args);
    }
    ref L.unreachable();
    ref L.setBlock(ok);
}

// recvFromPtr passes a pointer to a value as receiver of fi.
fn recvFromPtr(ref lower.Lower L, int fi, int p) : int {
    if L.c.tr.c[L.c.fiDecl[fi]] == ast.M_VALUE {
        let st = ref L.scalarOf(L.c.fiSelf[fi]);
        if st >= 0 { return ref L.load(st, p); }
        return copyValue(ref L, p, L.c.fiSelf[fi]);
    }
    p
}

// ---------------------------------------------------------------- raw lowering

fn raw(ref lower.Lower L, int e) : lower.Lval {
    L.curPos = e;
    let t = L.c.tyOf(e);
    let k = L.c.tr.kind[e];
    if k == ast.N_INT {
        let v = L.c.tr.a[e];
        return numConst(ref L, uintToF64(v), v, t, false);
    }
    if k == ast.N_FLOAT {
        let f = floatLitVal(L, e);
        return numConst(ref L, f, goInt(f), t, true);
    }
    if k == ast.N_BOOL { return lower.lv(ref L.iconst(ir.I1, if L.c.tr.a[e] == 1 { 1 } else { 0 }), false, false); }
    if k == ast.N_CHAR { return lower.lv(ref L.iconst(ir.I32, L.c.tr.a[e]), false, false); }
    if k == ast.N_NULL {
        if L.c.ty.kind[t] == types.T_NULLABLE {
            let tmp = ref L.allocaT(t);
            let s = ref L.sizeOf(t);
            ref L.memzero(tmp, s);
            return lower.lv(tmp, true, true);
        }
        return lower.lv(ref L.iconst(ir.PTR, 0), false, false);
    }
    if k == ast.N_STR || k == ast.N_INTERP { return strLitExpr(ref L, e); }
    if k == ast.N_PAREN { return expr(ref L, L.c.tr.a[e]); }
    if k == ast.N_PLACE {
        let p = L.c.tr.a[e];
        if ref L.isAgg(t) { return lower.lv(p, true, false); }
        let st = ref L.scalarOf(t);
        return lower.lv(ref L.load(st, p), false, false);
    }
    if k == ast.N_NAME { return identExpr(ref L, e); }
    if k == ast.N_SELF {
        let p = symAddr(ref L, L.c.nSym[e]);
        return placeRead(ref L, p, t);
    }
    if k == ast.N_FIELD { return memberExpr(ref L, e); }
    if k == ast.N_INDEX {
        let p = indexAddr(ref L, e);
        return placeRead(ref L, p, t);
    }
    if k == ast.N_CALL || k == ast.N_ALIGNOF { return lcall.callExpr(ref L, e); }
    if k == ast.N_UNARY { return unaryExpr(ref L, e); }
    if k == ast.N_BINARY { return binaryExpr(ref L, e); }
    if k == ast.N_TRY { return lcall.tryExpr(ref L, e); }
    if k == ast.N_UNWRAP { return lcall.unwrapExpr(ref L, e); }
    if k == ast.N_TERNARY {
        let dst = valueBegin(ref L, t);
        let c = scalar(ref L, L.c.tr.a[e]);
        let a = ref L.newBlock();
        let b = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(c, a, b);
        ref L.setBlock(a);
        storeMove(ref L, dst, L.c.tr.b[e]);
        ref L.jump(join);
        ref L.setBlock(b);
        storeMove(ref L, dst, L.c.tr.c[e]);
        ref L.jump(join);
        ref L.setBlock(join);
        return valueEnd(ref L, t, dst);
    }
    if k == ast.N_LAMBDA { return lcall.lambdaExpr(ref L, e); }
    if k == ast.N_STRUCTLIT { return lcall.structLitExpr(ref L, e); }
    if k == ast.N_ENUMSHORT { return variantConst(ref L, L.c.nRef[e]); }
    if k == ast.N_TUPLE {
        if L.c.tr.count(e) == 0 { return lower.lv(-1, false, false); }
        let tmp = ref L.allocaT(t);
        lstmt.argsBegin(ref L);
        var i = 0;
        while i < L.c.tr.count(e) {
            let off = ref L.tupleOffset(t, i);
            let p = ref L.ptrAdd(tmp, off);
            let ki = L.c.tr.kid(e, i);
            storeMove(ref L, p, ki);
            lstmt.pendingArg(ref L, p, L.c.finalType(ki));
            i += 1;
        }
        lstmt.argsEnd(ref L);
        return lower.lv(tmp, true, true);
    }
    if k == ast.N_LISTLIT { return lcall.arrayLitExpr(ref L, e); }
    if k == ast.N_REPEATLIT { return lcall.repeatLitExpr(ref L, e); }
    if k == ast.N_BLOCK {
        let dst = valueBegin(ref L, t);
        lstmt.blockInto(ref L, e, dst);
        return valueEnd(ref L, t, dst);
    }
    if k == ast.N_IF {
        let dst = valueBegin(ref L, t);
        lstmt.ifInto(ref L, e, dst);
        return valueEnd(ref L, t, dst);
    }
    if k == ast.N_MATCH {
        let dst = valueBegin(ref L, t);
        lcall.matchInto(ref L, e, dst);
        return valueEnd(ref L, t, dst);
    }
    if k == ast.N_UNSAFE {
        let dst = valueBegin(ref L, t);
        // the function's result: its block may move a local out
        if L.fs.tail == e { L.fs.tail = L.c.tr.a[e]; }
        L.fs.noUnwind += 1;
        lstmt.blockInto(ref L, L.c.tr.a[e], dst);
        L.fs.noUnwind -= 1;
        return valueEnd(ref L, t, dst);
    }
    if k == ast.N_AWAIT { return lcall.awaitExpr(ref L, e); }
    if k == ast.N_SPAWN { return lcall.spawnExpr(ref L, L.c.tr.a[e], t); }
    if k == ast.N_REF { return expr(ref L, L.c.tr.a[e]); }
    if k == ast.N_TYPETEST { return lvirt.typeTestExpr(ref L, e); }
    if k == ast.N_SIZEOF || k == ast.N_OFFSETOF {
        let v = L.c.nRef[e];
        return numConst(ref L, f64(v), v, t, false);
    }
    if k == ast.N_RANGE {
        ref L.c.errf(e, "a range can only be used in for loops, match patterns and slicing");
        return lower.lv(ref L.i64(0), false, false);
    }
    ref L.c.errf(e, "internal: cannot lower node kind {k}");
    lower.lv(ref L.i64(0), false, false)
}

// goInt is Go's int64(f) on x86-64: truncation, and the indefinite
// integer (minimum int64) when f is out of range or NaN.
fn goInt(f64 f) : int {
    let f64 lim = 9223372036854775807.0;
    if f != f || f >= lim || f < -lim { return -9223372036854775807 - 1; }
    int(f)
}

// uintToF64 is float64(uint64(v)).
fn uintToF64(int v) : f64 {
    if v >= 0 { return f64(v); }
    let half = (v >> 1) & 9223372036854775807;
    f64(half) * 2.0 + f64(v & 1)
}

fn floatLitVal(view lower.Lower L, int n) : f64 {
    let s = L.c.tr.s[n];
    var k = 0;
    while k < s.len() && s.byteAt(k) != 102 { k += 1; }
    var clean = StrBuf.new();
    var i = 0;
    while i < k {
        if s.byteAt(i) != 95 { ref clean.writeByte(s.byteAt(i)); }
        i += 1;
    }
    core.bitcast<f64>(util.parseFloat(clean.str(), false))
}

// newPlace makes an N_PLACE node: the value of type t at IR address p.
fn newPlace(ref lower.Lower L, int p, int t, int at) : int {
    let n = ref L.c.tr.node(ast.N_PLACE, L.c.tr.pos[at]);
    L.c.tr.a[n] = p;
    ref L.c.grow();
    L.c.nT[n] = t;
    n
}

fn placeRead(ref lower.Lower L, int p, int t) : lower.Lval {
    if ref L.isAgg(t) { return lower.lv(p, true, false); }
    let st = ref L.scalarOf(t);
    if st == ir.VOID { return lower.lv(-1, false, false); }
    lower.lv(ref L.load(st, p), false, false)
}

fn numConst(ref lower.Lower L, f64 f, int i, int t0, bool isF) : lower.Lval {
    var t = t0;
    if t == types.K_UINT || t < 0 { t = types.K_I64; }
    if t == types.K_UFLOAT { t = types.K_F32; }
    var st = ref L.scalarOf(t);
    if st < 0 { st = ir.I64; }
    if ir.isFloat(st) {
        let fv = if isF { f } else { f64(i) };
        return lower.lv(ref L.fconst(st, fv), false, false);
    }
    let iv = if isF { goInt(f) } else { i };
    lower.lv(ref L.iconst(st, iv), false, false)
}

// constArrayData puts a constant fixed array of numbers (const ZIG =
// [0, 1, 5, ...]) in read-only data once and gives its symbol, so a use
// reads it in place instead of building it on the stack each time; "" for
// any other constant.
fn constArrayData(ref lower.Lower L, int x) : str {
    if x < 0 || L.c.tr.kind[x] != ast.N_LISTLIT || L.c.nInst[x] >= 0 { return ""; }
    let at = L.c.tyOf(x);
    if at < 0 || L.c.ty.kind[at] != types.T_ARRAY { return ""; }
    let name = ".carr.{x}";
    if L.m.globalIndex(name) >= 0 { return name; }
    let n = L.c.tr.count(x);
    if n == 0 { return ""; }
    let et = L.c.ty.elem[at];
    let st = ref L.scalarOf(et);
    if st != ir.I8 && st != ir.I16 && st != ir.I32 && st != ir.I64 && st != ir.F32 && st != ir.F64 { return ""; }
    if L.c.ty.kind[L.c.ty.underRanged(et)] == types.T_ENUM { return ""; }
    let es = ref L.sizeOf(et);
    let al = ref L.alignOf(et);
    var data = List<u8>.withCapacity(n * es);
    var i = 0;
    while i < n {
        let cv = cconst.constEval(ref L.c, L.c.tr.kid(x, i));
        if cv < 0 { return ""; }
        let ck = L.c.cvKind[cv];
        var bits = 0;
        if st == ir.F32 || st == ir.F64 {
            if ck != checker.CV_INT && ck != checker.CV_FLOAT { return ""; }
            let f = L.c.asFloat(cv);
            bits = if st == ir.F32 { int(core.bitcast<u32>(f32(f))) } else { core.bitcast<int>(f) };
        } else {
            if ck != checker.CV_INT && ck != checker.CV_CHAR { return ""; }
            bits = L.c.cvI[cv];
        }
        var b = 0;
        while b < es {
            ref data.push(u8.wrap(bits >> (b * 8)));
            b += 1;
        }
        i += 1;
    }
    var g = ir.newGlobal(name, n * es, max(al, 1));
    g.hasData = true;
    g.data = data;
    g.readOnly = true;
    ref L.m.addGlobal(g);
    name
}

fn constVal(ref lower.Lower L, int cv, int t) : lower.Lval {
    let k = L.c.cvKind[cv];
    if k == checker.CV_AGG {
        let x = L.c.cvX[cv];
        let g = constArrayData(ref L, x);
        if g != "" { return lower.lv(ref L.globalAddr(g), true, false); }
        return expr(ref L, x);
    }
    if k == checker.CV_INT || k == checker.CV_CHAR {
        if L.c.ty.isFloat(t) { return numConst(ref L, L.c.asFloat(cv), 0, t, true); }
        return numConst(ref L, 0.0, L.c.cvI[cv], t, false);
    }
    if k == checker.CV_FLOAT { return numConst(ref L, L.c.cvF[cv], 0, t, true); }
    if k == checker.CV_BOOL { return lower.lv(ref L.iconst(ir.I1, if L.c.cvB[cv] { 1 } else { 0 }), false, false); }
    if k == checker.CV_STR { return lower.lv(ref L.strLit(L.c.cvS[cv]), true, true); }
    lower.lv(ref L.i64(0), false, false)
}

fn identExpr(ref lower.Lower L, int v) : lower.Lval {
    let s = L.c.nSym[v];
    let k = L.c.syKind[s];
    if k == checker.S_VAR {
        let p = symAddr(ref L, s);
        return placeRead(ref L, p, L.c.tyOf(v));
    }
    if k == checker.S_CONST { return constVal(ref L, L.c.syConst[s], L.c.tyOf(v)); }
    if k == checker.S_FUNC { return lcall.fnValue(ref L, L.c.nInst[v]); }
    ref L.c.errf(v, "{L.c.tr.s[v]} is not a value");
    lower.lv(ref L.i64(0), false, false)
}

// valueBegin gives the slot a value of type t is built in (-1 for void);
// valueEnd returns it as an owned value.
fn valueBegin(ref lower.Lower L, int t) : int {
    if t == types.K_VOID || t == types.K_NEVER { return -1; }
    ref L.allocaT(t)
}

fn valueEnd(ref lower.Lower L, int t, int dst) : lower.Lval {
    if dst < 0 { return lower.lv(-1, false, false); }
    if ref L.isAgg(t) { return lower.lv(dst, true, true); }
    let st = ref L.scalarOf(t);
    if L.fs.b < 0 { return lower.lv(-1, false, false); }
    lower.lv(ref L.load(st, dst), false, false)
}

// ---------------------------------------------------------------- conversions

fn convert(ref lower.Lower L, lower.Lval r, int from, int to) : lower.Lval {
    if from == types.K_NEVER {
        if ref L.isAgg(to) { return lower.lv(ref L.allocaT(to), true, true); }
        let st = ref L.scalarOf(to);
        if st == ir.VOID { return lower.lv(-1, false, false); }
        return lower.lv(lstmt.zeroScalar(ref L, st), false, false);
    }
    let fk = L.c.ty.kind[from];
    let tk = L.c.ty.kind[to];
    if fk == types.T_RANGED && L.c.ty.elem[from] == to { return r; }
    if fk == types.T_STRUCT && r.agg && tk == types.T_STRUCT && from != to && L.c.ty.extends(from, to) {
        // a struct as its base, by address: the base is its prefix
        var p = r.v;
        if r.owned { p = placeOfLval(ref L, r, from); }
        return lower.lv(p, true, false);
    }
    if tk == types.T_NULLABLE {
        if from == to { return r; }
        let tmp = ref L.allocaT(to);
        if from == types.K_NULL {
            let s = ref L.sizeOf(to);
            ref L.memzero(tmp, s);
            return lower.lv(tmp, true, true);
        }
        let el = L.c.ty.elem[to];
        let inner = convert(ref L, r, from, el);
        moveInto(ref L, tmp, inner, el);
        lstmt.nullMarkSome(ref L, tmp, to);
        return lower.lv(tmp, true, true);
    }
    if L.c.ty.isResult(to) {
        // already the result (the Ok value of an outer result or a
        // nullable's inner value): taken as it is, not wrapped again
        if from == to { return r; }
        let tmp = ref L.allocaT(to);
        let okV = L.c.ty.variant(to, "Ok");
        let errV = L.c.ty.variant(to, "Err");
        let okT = L.c.ty.resultOk(to);
        let errT = L.c.ty.resultErr(to);
        if cexpr.assignable(ref L.c, from, okT) {
            let z = ref L.iconst(ir.I32, 0);
            ref L.store(tmp, z);
            if okT != types.K_VOID {
                let inner = convert(ref L, r, from, okT);
                let off = ref L.variantFieldOffset(okV, 0);
                let p = ref L.ptrAdd(tmp, off);
                moveInto(ref L, p, inner, okT);
            }
        } else if from == errT {
            let one = ref L.iconst(ir.I32, 1);
            ref L.store(tmp, one);
            let off = ref L.variantFieldOffset(errV, 0);
            let p = ref L.ptrAdd(tmp, off);
            moveInto(ref L, p, r, from);
        } else {
            let vr = cexpr.fromVariant(ref L.c, errT, from);
            let one = ref L.iconst(ir.I32, 1);
            ref L.store(tmp, one);
            let off = ref L.variantFieldOffset(errV, 0);
            let ep = ref L.ptrAdd(tmp, off);
            wrapVariant(ref L, ep, vr, r, from);
        }
        return lower.lv(tmp, true, true);
    }
    if L.c.ty.isNumeric(from) && L.c.ty.isNumeric(to) && !r.agg { return lower.lv(numCast(ref L, r.v, from, to), false, false); }
    r
}

// wrapVariant writes enum value vr(inner) at p.
fn wrapVariant(ref lower.Lower L, int p, int vr, lower.Lval inner, int innerT) {
    if vr < 0 { return; }
    let tag = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
    ref L.store(p, tag);
    if !L.c.ty.hasPayload(L.c.ty.vEnum[vr]) { return; }
    let off = ref L.variantFieldOffset(vr, 0);
    let fp = ref L.ptrAdd(p, off);
    moveInto(ref L, fp, inner, innerT);
}

// numCast converts scalar v between numeric types (no range checks).
fn numCast(ref lower.Lower L, int v, int from, int to) : int {
    let ft = ref L.scalarOf(from);
    let tt = ref L.scalarOf(to);
    if ft == tt { return v; }
    if ir.isFloat(ft) && ir.isFloat(tt) {
        if tt == ir.F64 { return ref L.emit1(ir.OP_FPEXT, tt, v); }
        return ref L.emit1(ir.OP_FPTRUNC, tt, v);
    }
    if ir.isFloat(ft) {
        if L.c.ty.isSigned(to) { return ref L.emit1(ir.OP_FPTOSI, tt, v); }
        return ref L.emit1(ir.OP_FPTOUI, tt, v);
    }
    if ir.isFloat(tt) {
        if L.c.ty.isSigned(from) { return ref L.emit1(ir.OP_SITOFP, tt, v); }
        return ref L.emit1(ir.OP_UITOFP, tt, v);
    }
    if ir.size(tt) < ir.size(ft) || (ft == ir.I1 && tt == ir.I1) { return ref L.emit1(ir.OP_TRUNC, tt, v); }
    if ir.size(tt) == ir.size(ft) && ft != ir.I1 { return v; }
    if L.c.ty.isSigned(from) { return ref L.emit1(ir.OP_SEXT, tt, v); }
    ref L.emit1(ir.OP_ZEXT, tt, v)
}

// ---------------------------------------------------------------- strings

fn strbufType(ref lower.Lower L) : int { ref L.stdType("StrBuf") }

fn call2(ref lower.Lower L, int fi, int a, int b) : lower.Lval {
    var args = List<int>();
    ref args.push(a);
    ref args.push(b);
    lcall.callFiVals(ref L, fi, args)
}

fn call3(ref lower.Lower L, int fi, int a, int b, int c) : lower.Lval {
    var args = List<int>();
    ref args.push(a);
    ref args.push(b);
    ref args.push(c);
    lcall.callFiVals(ref L, fi, args)
}

fn call4(ref lower.Lower L, int fi, int a, int b, int c, int d) : lower.Lval {
    var args = List<int>();
    ref args.push(a);
    ref args.push(b);
    ref args.push(c);
    ref args.push(d);
    lcall.callFiVals(ref L, fi, args)
}

fn strLitExpr(ref lower.Lower L, int v) : lower.Lval {
    if L.c.tr.kind[v] == ast.N_STR { return lower.lv(ref L.strLit(L.c.tr.s[v]), true, true); }
    var allLit = true;
    var lit = StrBuf.new();
    var i = 0;
    while i < L.c.tr.count(v) {
        let p = L.c.tr.kid(v, i);
        if !isLitPart(L, v, p) { allLit = false; } else { ref lit.write(L.c.tr.s[p]); }
        i += 1;
    }
    if allLit { return lower.lv(ref L.strLit(lit.str()), true, true); }
    let sbT = strbufType(ref L);
    let sb = ref L.allocaT(sbT);
    let s = ref L.sizeOf(sbT);
    ref L.memzero(sb, s);
    // one allocation for the common case: the literal text and about 8
    // bytes per value (StrBuf rounds it up to fill its malloc chunk)
    var est = 0;
    i = 0;
    while i < L.c.tr.count(v) {
        let p = L.c.tr.kid(v, i);
        est += if isLitPart(L, v, p) { L.c.tr.s[p].len() } else { 8 };
        i += 1;
    }
    let reserve = ref L.method(sbT, "reserve");
    call2(ref L, reserve, sb, ref L.iconst(ir.I64, est));
    let write = ref L.method(sbT, "write");
    // the buffer is dropped by an exit out of a later value (#521)
    lstmt.argsBegin(ref L);
    lstmt.pendingArg(ref L, sb, sbT);
    i = 0;
    while i < L.c.tr.count(v) {
        let p = L.c.tr.kid(v, i);
        i += 1;
        if isLitPart(L, v, p) {
            if L.c.tr.s[p] != "" {
                let sl = ref L.strLit(L.c.tr.s[p]);
                call2(ref L, write, sb, sl);
            }
            continue;
        }
        var x = p;
        var spec = "";
        if L.c.tr.kind[p] == ast.N_FMT {
            x = L.c.tr.a[p];
            spec = L.c.tr.s[p];
        }
        var t = L.c.finalType(x);
        if t == types.K_UINT { t = types.K_I64; }
        let val = placePtr(ref L, x);
        if spec == "" && fmtPlain(ref L, sb, t, val) { continue; }
        let sp = ref L.strLit(spec);
        fmtInto(ref L, sb, t, val, sp, false);
    }
    lstmt.argsEnd(ref L);
    let take = ref L.method(sbT, "take");
    var args = List<int>();
    ref args.push(sb);
    lcall.callFiVals(ref L, take, args)
}

// isLitPart tells an interpolated string's literal text parts (N_STR
// nodes at the string's own position) from its expressions.
fn isLitPart(view lower.Lower L, int v, int p) : bool {
    L.c.tr.kind[p] == ast.N_STR && L.c.tr.pos[p] == L.c.tr.pos[v]
}

// formatToStr formats the value at p into a new owned str.
fn formatToStr(ref lower.Lower L, int t, int p) : int {
    let sbT = strbufType(ref L);
    let sb = ref L.allocaT(sbT);
    let s = ref L.sizeOf(sbT);
    ref L.memzero(sb, s);
    if !fmtPlain(ref L, sb, t, p) {
        let empty = ref L.strLit("");
        fmtInto(ref L, sb, t, p, empty, false);
    }
    let take = ref L.method(sbT, "take");
    var args = List<int>();
    ref args.push(sb);
    lcall.callFiVals(ref L, take, args).v
}

// fmtPlain formats the str or integer at p (type t) into the StrBuf at sb
// as an empty spec does, without std's spec-taking formatters (fmtStr,
// fmtInt, fmtUint), which link the spec parser and the float formatter
// into the program; false, with nothing emitted, for any other type.
fn fmtPlain(ref lower.Lower L, int sb, int t, int p) : bool {
    let v = L.c.ty.numBase(t);
    if L.c.ty.kind[v] != types.T_PRIM { return false; }
    if v == types.K_STR {
        call2(ref L, ref L.std("fmtStrPlain"), sb, p);
        return true;
    }
    if v >= types.K_I8 && v <= types.K_I64 {
        let st = ref L.scalarOf(v);
        let ld = ref L.load(st, p);
        let x = lstmt.toI64(ref L, ld, v);
        call2(ref L, ref L.std("fmtIntPlain"), sb, x);
        return true;
    }
    if v >= types.K_U8 && v <= types.K_U64 {
        let st = ref L.scalarOf(v);
        let ld = ref L.load(st, p);
        let x = lstmt.toI64(ref L, ld, v);
        call2(ref L, ref L.std("fmtUintPlain"), sb, x);
        return true;
    }
    false
}

// fmtInto formats the value at p (type t) into the StrBuf at sb.
fn fmtInto(ref lower.Lower L, int sb, int t, int p, int spec, bool quoted) {
    // Go makes the false constant first and replaces it when quoted
    var q = ref L.iconst(ir.I1, 0);
    if quoted { q = ref L.iconst(ir.I1, 1); }
    let v = L.c.ty.numBase(t);
    let k = L.c.ty.kind[v];
    if k == types.T_PRIM {
        if v == types.K_STR {
            call4(ref L, ref L.std("fmtStr"), sb, p, spec, q);
            return;
        }
        if v == types.K_BOOL {
            let x = ref L.load(ir.I1, p);
            call3(ref L, ref L.std("fmtBool"), sb, x, spec);
            return;
        }
        if v == types.K_CHAR {
            let x = ref L.load(ir.I32, p);
            call4(ref L, ref L.std("fmtChar"), sb, x, spec, q);
            return;
        }
        if v == types.K_F32 {
            let ld = ref L.load(ir.F32, p);
            let x = ref L.emit1(ir.OP_FPEXT, ir.F64, ld);
            let one = ref L.iconst(ir.I1, 1);
            call4(ref L, ref L.std("fmtFloat"), sb, x, spec, one);
            return;
        }
        if v == types.K_F64 {
            let x = ref L.load(ir.F64, p);
            let zero = ref L.iconst(ir.I1, 0);
            call4(ref L, ref L.std("fmtFloat"), sb, x, spec, zero);
            return;
        }
        if v >= types.K_I8 && v <= types.K_I64 {
            let st = ref L.scalarOf(v);
            let ld = ref L.load(st, p);
            let x = lstmt.toI64(ref L, ld, v);
            call3(ref L, ref L.std("fmtInt"), sb, x, spec);
            return;
        }
        if v >= types.K_U8 && v <= types.K_U64 {
            let st = ref L.scalarOf(v);
            let ld = ref L.load(st, p);
            let x = lstmt.toI64(ref L, ld, v);
            let bits = ref L.i64(types.intBits(v));
            call4(ref L, ref L.std("fmtUint"), sb, x, spec, bits);
            return;
        }
        if v == types.K_VOID { return; }
    } else if k == types.T_PTR || k == types.T_CFN {
        let x = ref L.load(ir.PTR, p);
        call2(ref L, ref L.std("fmtPtr"), sb, x);
        return;
    } else if k == types.T_FUNC {
        let sl = ref L.strLit("<fn>");
        call2(ref L, ref L.method(strbufType(ref L), "write"), sb, sl);
        return;
    } else if k == types.T_CNAMED {
        if L.c.ty.rCKind[L.c.ty.info[v]] == "enum" || L.c.ty.elem[v] >= 0 {
            let f = ref L.std("fmtInt");
            let ld = ref L.load(ir.I32, p);
            let x = ref L.emit1(ir.OP_SEXT, ir.I64, ld);
            call3(ref L, f, sb, x, spec);
            return;
        }
        let w = ref L.method(strbufType(ref L), "write");
        let sl = ref L.strLit("<{L.c.ty.name[v]}>");
        call2(ref L, w, sb, sl);
        return;
    } else if k == types.T_NULLABLE && quoted {
        // a str? or char? in a struct, enum, tuple or collection is quoted
        // as a str or char there is (the fmt glue is the unquoted form)
        let has = lstmt.nullHas(ref L, p, v);
        let yes = ref L.newBlock();
        let no = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(has, yes, no);
        ref L.setBlock(yes);
        fmtInto(ref L, sb, L.c.ty.elem[v], p, spec, true);
        ref L.jump(join);
        ref L.setBlock(no);
        let sl = ref L.strLit("null");
        call2(ref L, ref L.method(strbufType(ref L), "write"), sb, sl);
        ref L.jump(join);
        ref L.setBlock(join);
        return;
    }
    lcall.callGlue3(ref L, "fmt", t, sb, p, spec);
}

// ---------------------------------------------------------------- members

fn memberExpr(ref lower.Lower L, int m) : lower.Lval {
    let t = L.c.tyOf(m);
    let mk = L.c.nKind[m];
    let safe = cnarrow.memberSafe(L.c, m);
    if mk == checker.MK_MODULE {
        let s = L.c.nSym[m];
        if L.c.syKind[s] == checker.S_CONST { return constVal(ref L, L.c.syConst[s], t); }
        if L.c.syKind[s] == checker.S_FUNC { return lcall.fnValue(ref L, L.c.nInst[m]); }
    } else if mk == checker.MK_CMEMBER {
        let cs = L.c.nRef3.get(m);
        let ck = L.c.cst.sKind[cs];
        if L.c.cst.sHasConst[cs] && ck == "const" { return constVal(ref L, L.c.cst.sConst[cs], t); }
        if ck == "var" {
            let p = addrOf(ref L, m);
            return placeRead(ref L, p, t);
        }
        if ck == "macro" && L.c.cst.sHasBytes[cs] {
            // value computed by the C compiler at import time
            let name = ".cmacro.{L.c.tr.s[m]}";
            if L.m.globalIndex(name) < 0 {
                var g = ir.newGlobal(name, L.c.cst.sBytes[cs].len(), 8);
                g.data = L.c.cst.sBytes[cs];
                g.hasData = true;
                g.readOnly = true;
                ref L.m.addGlobal(g);
            }
            let ga = ref L.emit0(ir.OP_GLOBALADDR, ir.PTR);
            ref L.setSym(ga, name);
            return placeRead(ref L, ga, t);
        }
        ref L.c.errf(m, "C macro {L.c.tr.s[m]} could not be evaluated");
        return lower.lv(ref L.i64(0), false, false);
    } else if mk == checker.MK_VARIANT {
        return variantConst(ref L, L.c.nRef[m]);
    } else if mk == checker.MK_STATIC {
        let cv = cexpr.builtinTypeConst(ref L.c, m);
        if cv >= 0 { return constVal(ref L, cv, t); }
        let st = ref L.scalarOf(t);
        let b = L.c.nStr.get(m);
        if b == "inf" { return lower.lv(ref L.fconst(st, core.bitcast<f64>(9218868437227405312)), false, false); }
        if b == "nan" { return lower.lv(ref L.fconst(st, core.bitcast<f64>(9221120237041090561)), false, false); }
        if b == "epsilon" {
            if st == ir.F32 { return lower.lv(ref L.fconst(st, core.bitcast<f64>(util.parseFloat("1.1920929e-07", false))), false, false); }
            return lower.lv(ref L.fconst(st, core.bitcast<f64>(4372995238176751616)), false, false);
        }
    } else if mk == checker.MK_BUILTIN {
        if safe { return safeMember(ref L, m); }
        if L.c.nStr.get(m) == "len" { return lower.lv(ref L.i64(L.c.ty.n[L.c.tyOf(L.c.tr.a[m])]), false, false); }
    } else if mk == checker.MK_PROP {
        // x?.len on a nullable x: the method runs only when x has a value
        if safe { return safeMember(ref L, m); }
        var via = List<int>();
        if L.c.nInst2.get(m) >= 0 { ref via.push(L.c.nInst2.get(m)); }
        return lvirt.methodCallV(ref L, L.c.nInst[m], L.c.tr.a[m], -1, via, L.c.nRef3.get(m), L.c.nRef2.get(m));
    }
    if safe { return safeMember(ref L, m); }
    let p = addrOf(ref L, m);
    placeRead(ref L, p, t)
}

// cloneMember copies member node m with x as its object, not safe and
// without a type.
fn cloneMember(ref lower.Lower L, int m, int x) : int {
    let n = ref L.c.tr.node(ast.N_FIELD, L.c.tr.pos[m]);
    L.c.tr.a[n] = x;
    L.c.tr.s[n] = L.c.tr.s[m];
    ref L.c.grow();
    L.c.nSym[n] = L.c.nSym[m];
    L.c.nInst[n] = L.c.nInst[m];
    ref L.c.nInst2.set(n, L.c.nInst2.get(m));
    L.c.nKind[n] = L.c.nKind[m];
    L.c.nRef[n] = L.c.nRef[m];
    ref L.c.nRef2.set(n, L.c.nRef2.get(m));
    ref L.c.nRef3.set(n, L.c.nRef3.get(m));
    ref L.c.nStr.set(n, L.c.nStr.get(m));
    ref L.c.nFlags.set(n, L.c.nFlags.get(m) & (checker.NF_SAFE ^ -1));
    n
}

fn safeMember(ref lower.Lower L, int m) : lower.Lval {
    let xt = L.c.finalType(L.c.tr.a[m]);
    let elem = L.c.ty.elem[xt];
    let o = placePtr(ref L, L.c.tr.a[m]);
    let rt = L.c.tyOf(m);
    let inner = newPlace(ref L, o, elem, m);
    let clone = cloneMember(ref L, m, inner);
    let dst = valueBegin(ref L, rt);
    let has = lstmt.nullHas(ref L, o, xt);
    let yes = ref L.newBlock();
    let no = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(has, yes, no);
    ref L.setBlock(yes);
    var val = lower.lv(-1, false, false);
    var vt = -1;
    let mk = L.c.nKind[m];
    if mk == checker.MK_PROP {
        var via = List<int>();
        if L.c.nInst2.get(m) >= 0 { ref via.push(L.c.nInst2.get(m)); }
        val = lvirt.methodCallV(ref L, L.c.nInst[m], inner, -1, via, L.c.nRef3.get(m), L.c.nRef2.get(m));
        vt = L.c.fiRet[L.c.nInst[m]];
    } else if mk == checker.MK_BUILTIN {
        val = lower.lv(ref L.i64(L.c.ty.n[elem]), false, false);
        vt = types.K_I64;
    } else {
        let ft = memberFieldType(L, m, elem);
        vt = ft;
        L.c.nT[clone] = ft;
        let p = addrOf(ref L, clone);
        val = placeRead(ref L, p, ft);
    }
    if dst >= 0 {
        if vt == rt {
            moveInto(ref L, dst, val, rt);
        } else {
            let ow = ownedLval(ref L, val, vt);
            let cv = convert(ref L, ow, vt, rt);
            moveInto(ref L, dst, cv, rt);
        }
    }
    ref L.jump(join);
    ref L.setBlock(no);
    if dst >= 0 {
        let s = ref L.sizeOf(rt);
        ref L.memzero(dst, s);
    }
    ref L.jump(join);
    ref L.setBlock(join);
    valueEnd(ref L, rt, dst)
}

fn ownedLval(ref lower.Lower L, lower.Lval r, int t) : lower.Lval {
    if r.agg && !r.owned { return lower.lv(copyValue(ref L, r.v, t), true, true); }
    r
}

fn memberFieldType(view lower.Lower L, int m, int base) : int {
    let mk = L.c.nKind[m];
    if mk == checker.MK_FIELD || mk == checker.MK_CFIELD || mk == checker.MK_RCFIELD { return L.c.ty.fType[L.c.nRef[m]]; }
    if mk == checker.MK_TUPLEFIELD { return L.c.ty.listAt(base, L.c.nRef2.get(m)); }
    L.c.tyOf(m)
}

fn variantConst(ref lower.Lower L, int vr) : lower.Lval {
    let e = L.c.ty.vEnum[vr];
    if !L.c.ty.hasPayload(e) { return lower.lv(ref L.iconst(ir.I32, L.c.ty.vIndex[vr]), false, false); }
    let tmp = ref L.allocaT(e);
    let s = ref L.sizeOf(e);
    ref L.memzero(tmp, s);
    let tag = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
    ref L.store(tmp, tag);
    lower.lv(tmp, true, true)
}

// ---------------------------------------------------------------- operators

fn unaryExpr(ref lower.Lower L, int u) : lower.Lval {
    let op = L.c.tr.a[u];
    let x0 = L.c.tr.b[u];
    if op == 21 {
        if L.c.nInst[u] >= 0 { return lcall.callMethodExprs(ref L, L.c.nInst[u], x0, List<int>()); }
        let x = scalar(ref L, x0);
        let xt = L.vtype(x);
        if ir.isFloat(xt) { return lower.lv(ref L.emit1(ir.OP_FNEG, xt, x), false, false); }
        return lower.lv(ref L.emit1(ir.OP_NEG, xt, x), false, false);
    }
    if op == 28 {
        let x = scalar(ref L, x0);
        return lower.lv(ref L.emit1(ir.OP_NOT, ir.I1, x), false, false);
    }
    if op == 29 {
        let x = scalar(ref L, x0);
        return lower.lv(ref L.emit1(ir.OP_NOT, L.vtype(x), x), false, false);
    }
    if op == 22 {
        let p = scalar(ref L, x0);
        return placeRead(ref L, p, L.c.tyOf(u));
    }
    if op == 25 { return lower.lv(addrOf(ref L, x0), false, false); }
    lower.lv(ref L.i64(0), false, false)
}

// arith applies a binary arithmetic operator (a token kind) to scalars.
fn arith(ref lower.Lower L, int op, int t, int a, int b, int p) : int {
    let st = L.vtype(a);
    if ir.isFloat(st) {
        if op == 20 { return ref L.emit2(ir.OP_FADD, st, a, b); }
        if op == 21 { return ref L.emit2(ir.OP_FSUB, st, a, b); }
        if op == 22 { return ref L.emit2(ir.OP_FMUL, st, a, b); }
        if op == 23 { return ref L.emit2(ir.OP_FDIV, st, a, b); }
        if op == 24 {
            let name = if st == ir.F32 { "fmodf" } else { "fmod" };
            var ps = List<int>();
            ref ps.push(st);
            ref ps.push(st);
            var sig = ir.newSig(ps, st);
            sig.cabi = true;
            let f = ref L.m.importFunc(name, sig, "libm.so.6");
            needLib(ref L, "libm.so.6");
            var args = List<int>();
            ref args.push(a);
            ref args.push(b);
            return ref L.callC(f, args);
        }
    }
    let signed = L.c.ty.isSigned(t);
    if op == 20 { return ref L.emit2(ir.OP_ADD, st, a, b); }
    if op == 21 { return ref L.emit2(ir.OP_SUB, st, a, b); }
    if op == 22 { return ref L.emit2(ir.OP_MUL, st, a, b); }
    if op == 23 || op == 24 {
        if L.checks { divCheck(ref L, b); }
        var op2 = ir.OP_UREM;
        if op == 23 && signed { op2 = ir.OP_SDIV; } else if op == 23 { op2 = ir.OP_UDIV; } else if signed { op2 = ir.OP_SREM; }
        if signed && L.checks { return safeSignedDiv(ref L, op2, a, b); }
        return ref L.emit2(op2, st, a, b);
    }
    if op == 25 { return ref L.emit2(ir.OP_AND, st, a, b); }
    if op == 26 { return ref L.emit2(ir.OP_OR, st, a, b); }
    if op == 27 { return ref L.emit2(ir.OP_XOR, st, a, b); }
    if op == 52 {
        let c = shiftCount(ref L, b, st);
        return ref L.emit2(ir.OP_SHL, st, a, c);
    }
    if op == 200 {
        let c = shiftCount(ref L, b, st);
        if signed { return ref L.emit2(ir.OP_ASHR, st, a, c); }
        return ref L.emit2(ir.OP_LSHR, st, a, c);
    }
    ref L.c.errf(p, "internal: operator {checker.opStr(op)}");
    a
}

fn shiftCount(ref lower.Lower L, int b, int st) : int {
    let bt = L.vtype(b);
    if bt == st { return b; }
    if ir.size(bt) > ir.size(st) { return ref L.emit1(ir.OP_TRUNC, st, b); }
    ref L.emit1(ir.OP_ZEXT, st, b)
}

fn safeSignedDiv(ref lower.Lower L, int op, int a, int b) : int {
    let st = L.vtype(a);
    let m1 = ref L.iconst(st, -1);
    let isNeg1 = lstmt.icmp(ref L, ir.PRED_EQ, b, m1);
    // a / -1 == -a ; a % -1 == 0 (wrapping)
    let one = ref L.iconst(st, 1);
    let safeB = ref L.emit3(ir.OP_SELECT, st, isNeg1, one, b);
    let q = ref L.emit2(op, st, a, safeB);
    var alt = -1;
    if op == ir.OP_SDIV { alt = ref L.emit1(ir.OP_NEG, st, a); } else { alt = ref L.iconst(st, 0); }
    ref L.emit3(ir.OP_SELECT, st, isNeg1, alt, q)
}

fn divCheck(ref lower.Lower L, int b) {
    let bad = ref L.newBlock();
    let ok = ref L.newBlock();
    let z = ref L.iconst(L.vtype(b), 0);
    let c = lstmt.icmp(ref L, ir.PRED_EQ, b, z);
    ref L.branch(c, bad, ok);
    ref L.setBlock(bad);
    panicMsg(ref L, "division by zero");
    ref L.setBlock(ok);
}

fn panicMsg(ref lower.Lower L, str msg) {
    let fi = ref L.std("panicAt");
    if fi >= 0 {
        let at = ref L.strLit(L.c.posStr(L.curPos));
        let m = ref L.strLit(msg);
        call2(ref L, fi, at, m);
    }
    ref L.unreachable();
}

fn needLib(ref lower.Lower L, str lib) {
    for l in L.m.libs { if l == lib { return; } }
    ref L.m.libs.push(lib);
}

fn predFor(view lower.Lower L, int op, int t, bool isF) : int {
    if isF {
        if op == 38 { return ir.PRED_FEQ; }
        if op == 39 { return ir.PRED_FNE; }
        if op == 30 { return ir.PRED_FLT; }
        if op == 40 { return ir.PRED_FLE; }
        if op == 31 { return ir.PRED_FGT; }
        if op == 41 { return ir.PRED_FGE; }
    }
    let signed = L.c.ty.isSigned(t);
    if op == 38 { return ir.PRED_EQ; }
    if op == 39 { return ir.PRED_NE; }
    if op == 30 { return if signed { ir.PRED_SLT } else { ir.PRED_ULT }; }
    if op == 40 { return if signed { ir.PRED_SLE } else { ir.PRED_ULE }; }
    if op == 31 { return if signed { ir.PRED_SGT } else { ir.PRED_UGT }; }
    if op == 41 { return if signed { ir.PRED_SGE } else { ir.PRED_UGE }; }
    ir.PRED_EQ
}

fn cmpScalars(ref lower.Lower L, int op, int t, int a, int b) : int {
    if ir.isFloat(L.vtype(a)) { return lstmt.fcmp(ref L, predFor(L, op, t, true), a, b); }
    lstmt.icmp(ref L, predFor(L, op, t, false), a, b)
}

fn binaryExpr(ref lower.Lower L, int b) : lower.Lval {
    let lhs = L.c.tr.b[b];
    let rhs = L.c.tr.c[b];
    let op = L.c.tr.a[b];
    let lt = L.c.finalType(lhs);
    let sp = L.c.nKind[b];
    if sp == cexpr.BS_NULL {
        var other = lhs;
        if L.c.tr.kind[lhs] == ast.N_NULL { other = rhs; }
        let ot = L.c.finalType(other);
        if L.c.ty.kind[ot] == types.T_PTR {
            let p = scalar(ref L, other);
            let z = ref L.iconst(ir.PTR, 0);
            return lower.lv(lstmt.icmp(ref L, predFor(L, op, types.K_I64, false), p, z), false, false);
        }
        let pp = placePtr(ref L, other);
        let has = lstmt.nullHas(ref L, pp, ot);
        if op == 38 { return lower.lv(ref L.emit1(ir.OP_NOT, ir.I1, has), false, false); }
        return lower.lv(has, false, false);
    }
    if sp == cexpr.BS_EQ {
        let a = placePtr(ref L, lhs);
        let c = placePtr(ref L, rhs);
        var r = eqAt(ref L, L.c.ty.underRanged(lt), a, c);
        if op == 39 { r = ref L.emit1(ir.OP_NOT, ir.I1, r); }
        return lower.lv(r, false, false);
    }
    if sp == cexpr.BS_STRCMP {
        let a = placePtr(ref L, lhs);
        let c = placePtr(ref L, rhs);
        let r = call2(ref L, ref L.std("strCmp"), a, c).v;
        let z = ref L.i64(0);
        return lower.lv(lstmt.icmp(ref L, predFor(L, op, types.K_I64, false), r, z), false, false);
    }
    if sp == cexpr.BS_CMP {
        var rest = List<int>();
        ref rest.push(rhs);
        let r = lcall.callMethodExprs(ref L, L.c.nInst[b], lhs, rest).v;
        let z = ref L.iconst(L.vtype(r), 0);
        return lower.lv(cmpScalars(ref L, op, types.K_I64, r, z), false, false);
    }
    if sp == cexpr.BS_OP {
        var rest = List<int>();
        if L.c.hasFlag(b, checker.NF_SWAP) {
            ref rest.push(lhs);
            return lcall.callMethodExprs(ref L, L.c.nInst[b], rhs, rest);
        }
        ref rest.push(rhs);
        return lcall.callMethodExprs(ref L, L.c.nInst[b], lhs, rest);
    }
    if op == 42 || op == 43 {
        let dst = valueBegin(ref L, types.K_BOOL);
        let l = scalar(ref L, lhs);
        let rb = ref L.newBlock();
        let short = ref L.newBlock();
        let join = ref L.newBlock();
        if op == 42 { ref L.branch(l, rb, short); } else { ref L.branch(l, short, rb); }
        ref L.setBlock(short);
        ref L.store(dst, l);
        ref L.jump(join);
        ref L.setBlock(rb);
        let r = scalar(ref L, rhs);
        ref L.store(dst, r);
        ref L.jump(join);
        ref L.setBlock(join);
        return valueEnd(ref L, types.K_BOOL, dst);
    }
    if op == 56 { return coalesce(ref L, b); }
    if op == 38 || op == 39 || op == 30 || op == 40 || op == 31 || op == 41 {
        let a = scalar(ref L, lhs);
        let c = scalar(ref L, rhs);
        return lower.lv(cmpScalars(ref L, op, L.c.ty.underRanged(lt), a, c), false, false);
    }
    let a = scalar(ref L, lhs);
    let c = scalar(ref L, rhs);
    lower.lv(arith(ref L, op, L.c.tyOf(b), a, c, b), false, false)
}

fn coalesce(ref lower.Lower L, int b) : lower.Lval {
    let lhs = L.c.tr.b[b];
    let lt = L.c.finalType(lhs);
    let el = L.c.ty.elem[lt];
    let lr = expr(ref L, lhs);
    let o = placeOfLval(ref L, lr, lt);
    let rt = L.c.tyOf(b);
    let dst = valueBegin(ref L, rt);
    let has = lstmt.nullHas(ref L, o, lt);
    let yes = ref L.newBlock();
    let no = ref L.newBlock();
    let join = ref L.newBlock();
    ref L.branch(has, yes, no);
    ref L.setBlock(yes);
    // a temporary (m.get(k) ?? d, f() ?? d) or a local at its last use
    // gives its value up: moved out and left zeroed, which its drop skips
    var path = List<int>();
    let moves = lr.agg && (lr.owned || movable(ref L, lhs) >= 0) && ref L.c.needsDrop(lt) && plainCopy(ref L, lt, ref path);
    if moves && rt == lt {
        let sz = ref L.sizeOf(lt);
        ref L.memcpy(dst, o, sz);
        ref L.memzero(o, sz);
    } else if moves && ref L.isAgg(el) {
        let sz = ref L.sizeOf(el);
        let tmp = ref L.allocaT(el);
        ref L.memcpy(tmp, o, sz);
        ref L.memzero(o, sz);
        moveInto(ref L, dst, lower.lv(tmp, true, true), el);
    } else if rt == lt {
        copyInto(ref L, dst, o, lt);
    } else {
        let pr = placeRead(ref L, o, el);
        moveInto(ref L, dst, pr, el);
    }
    ref L.jump(join);
    ref L.setBlock(no);
    storeMove(ref L, dst, L.c.tr.c[b]);
    ref L.jump(join);
    ref L.setBlock(join);
    valueEnd(ref L, rt, dst)
}

// eqAt compares the values at a and b.
fn eqAt(ref lower.Lower L, int t, int a, int b) : int {
    let st = ref L.scalarOf(t);
    if st >= 0 {
        let x = ref L.load(st, a);
        let y = ref L.load(st, b);
        if ir.isFloat(st) { return lstmt.fcmp(ref L, ir.PRED_FEQ, x, y); }
        return lstmt.icmp(ref L, ir.PRED_EQ, x, y);
    }
    if t == types.K_STR { return call2(ref L, ref L.std("strEq"), a, b).v; }
    lcall.callGlue2(ref L, "eq", t, a, b)
}

fn rangedCheck(ref lower.Lower L, int r, int v, int base) : int {
    let bad = ref L.newBlock();
    let ok = ref L.newBlock();
    let ri = L.c.ty.info[r];
    var cond = -1;
    let vt = L.vtype(v);
    if L.c.ty.rIsF[ri] {
        let lo = ref L.fconst(vt, L.c.ty.rFLo[ri]);
        let hi = ref L.fconst(vt, L.c.ty.rFHi[ri]);
        let inLo = lstmt.fcmp(ref L, ir.PRED_FGE, v, lo);
        let inHi = lstmt.fcmp(ref L, ir.PRED_FLE, v, hi);
        let both = ref L.emit2(ir.OP_AND, ir.I1, inLo, inHi);
        cond = ref L.emit1(ir.OP_NOT, ir.I1, both);
    } else {
        let lo = ref L.iconst(vt, L.c.ty.rLo[ri]);
        let hi = ref L.iconst(vt, L.c.ty.rHi[ri]);
        let signed = L.c.ty.isSigned(base);
        let c1 = lstmt.icmp(ref L, if signed { ir.PRED_SLT } else { ir.PRED_ULT }, v, lo);
        let c2 = lstmt.icmp(ref L, if signed { ir.PRED_SGT } else { ir.PRED_UGT }, v, hi);
        cond = ref L.emit2(ir.OP_OR, ir.I1, c1, c2);
    }
    ref L.branch(cond, bad, ok);
    ref L.setBlock(bad);
    panicMsg(ref L, "value out of range for {L.c.ty.name[r]}");
    ref L.setBlock(ok);
    v
}
