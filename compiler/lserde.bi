// lserde: generated serialization for core.serialize and core.deserialize
// (a port of lower_serde.go). The glue for a type T and a writer W calls
// W's methods for each part of a T; the reader glue mirrors it with R's
// read methods, each returning false once R has recorded an error. Which
// types qualify is checked in cserde.

import util;
import types;
import checker;
import ccall;
import cserde;
import mir.ir;
import lower;
import lexpr;
import lcall;
import lstmt;
import lvirt;

// serdeFunc returns the generated function that writes a t to a writer of
// type rw (or, when dec, reads one from a reader of that type), queueing
// its body the first time. ser(value *T, w *W); de(out *T, r *R) bool.
fn serdeFunc(ref lower.Lower L, bool dec, int rw, int t) : int {
    let kind = if dec { "de" } else { "ser" };
    let ret = if dec { ir.I1 } else { ir.VOID };
    let key = "{kind}:{rw}:{t}";
    let have = L.glue.get(key);
    if have >= 0 { return have; }
    let name = ref L.unique("{kind}.{L.c.typeStr(t)}");
    let f = ref L.newFunc(name, lcall.two(ir.PTR, ir.PTR), ret);
    ref L.glue.put(key, f);
    ref L.queueSerde(dec, rw, t, f);
    f
}

fn callSerde(ref lower.Lower L, bool dec, int rw, int t, int p, int w) : int {
    let f = serdeFunc(ref L, dec, rw, t);
    let ret = L.m.funcs[f].sig.ret;
    let v = ref L.emit2(ir.OP_CALL, ret, p, w);
    ref L.setSym(v, L.m.funcs[f].name);
    ref L.setSig(v, ir.newSig(L.m.funcs[f].sig.params, ret));
    v
}

fn genSerde(ref lower.Lower L, bool dec, int rw, int t, int f) {
    ref L.enterFn(lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len()));
    lstmt.pushFrame(ref L, lower.FR_FN);
    let p0 = L.paramValue(0);
    let p1 = L.paramValue(1);
    if dec {
        genDeser(ref L, rw, t, p0, p1);
        lstmt.ret(ref L, ref L.iconst(ir.I1, 1));
    } else {
        genSer(ref L, rw, t, p0, p1);
        lstmt.ret(ref L, -1);
    }
    lstmt.popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();
}

// rwCall calls method name of the writer or reader at w.
fn rwCall(ref lower.Lower L, int rw, str name, int w, view List<int> args) : int {
    var vals = List<int>();
    ref vals.push(w);
    for a in args { ref vals.push(a); }
    let m = ref L.method(rw, name);
    lcall.callFiVals(ref L, m, vals).v
}

fn rw0(ref lower.Lower L, int rw, str name, int w) : int { rwCall(ref L, rw, name, w, List<int>()) }
fn rw1(ref lower.Lower L, int rw, str name, int w, int a) : int { rwCall(ref L, rw, name, w, lcall.one1(a)) }
fn rw2(ref lower.Lower L, int rw, str name, int w, int a, int b) : int { rwCall(ref L, rw, name, w, lcall.two(a, b)) }

// structField finds a field of a std struct by name (Map's storage).
fn structField(view lower.Lower L, int st, view str name) : int {
    for f in L.c.ty.sFields[L.c.ty.info[st]] {
        if L.c.ty.fName[f] == name { return f; }
    }
    -1
}

// loopHead opens `while cond { body }`: the caller emits cond in the
// current (head) block and passes it to loopBody, emits the body, then
// calls loopEnd. Returns the head block; loopBody returns the done block.
fn loopHead(ref lower.Lower L) : int {
    let head = ref L.newBlock();
    ref L.jump(head);
    ref L.setBlock(head);
    head
}

fn loopBody(ref lower.Lower L, int cond) : int {
    let bodyB = ref L.newBlock();
    let done = ref L.newBlock();
    ref L.branch(cond, bodyB, done);
    ref L.setBlock(bodyB);
    done
}

fn loopEnd(ref lower.Lower L, int head, int done) {
    ref L.jump(head);
    ref L.setBlock(done);
}

// Go's loop() makes head, body and done blocks before the condition;
// loopStart does the same and returns head (body = head + 1, done = head + 2).
fn loopStart(ref lower.Lower L) : int {
    let head = ref L.newBlock();
    ref L.newBlock();
    ref L.newBlock();
    ref L.jump(head);
    ref L.setBlock(head);
    head
}

fn loopCond(ref lower.Lower L, int head, int cond) {
    ref L.branch(cond, head + 1, head + 2);
    ref L.setBlock(head + 1);
}

fn loopDone(ref lower.Lower L, int head) {
    ref L.jump(head);
    ref L.setBlock(head + 2);
}

// countStart opens `for i in 0..n` over an i64 n and returns the counter
// slot; the body reads i with countIndex and ends with countEnd.
fn countStart(ref lower.Lower L, int n) : int {
    let iv = ref L.alloca(8, 8);
    let z = ref L.i64(0);
    ref L.store(iv, z);
    let head = loopStart(ref L);
    let cur = ref L.load(ir.I64, iv);
    let c = lstmt.icmp(ref L, ir.PRED_SLT, cur, n);
    loopCond(ref L, head, c);
    L.out1 = head;
    iv
}

fn countEnd(ref lower.Lower L, int iv, int i, int head) {
    let one = ref L.i64(1);
    let nx = ref L.emit2(ir.OP_ADD, ir.I64, i, one);
    ref L.store(iv, nx);
    loopDone(ref L, head);
}

fn writeFloatArgs(ref lower.Lower L, int x, bool f32) : List<int> {
    var args = List<int>();
    ref args.push(x);
    ref args.push(ref L.iconst(ir.I1, if f32 { 1 } else { 0 }));
    args
}

fn genSer(ref lower.Lower L, int rw, int t, int v, int w) {
    let k = L.c.ty.kind[t];
    if k == types.T_DISTINCT {
        genSer(ref L, rw, L.c.ty.elem[t], v, w);
        return;
    }
    if k == types.T_STRUCT && cserde.isMathStruct(L.c, t) {
        // vectors and matrices: an array of their components
        let comps = mathComponents(ref L, t);
        let n = ref L.i64(comps.len() / 2);
        rw1(ref L, rw, "beginArray", w, n);
        var i = 0;
        while i < comps.len() {
            let at = ref L.ptrAdd(v, comps[i]);
            if comps[i + 1] == types.K_F32 {
                let ld = ref L.load(ir.F32, at);
                let x = ref L.emit1(ir.OP_FPEXT, ir.F64, ld);
                rwCall(ref L, rw, "writeFloat", w, writeFloatArgs(ref L, x, true));
            } else {
                let ld = ref L.load(ir.I32, at);
                let x = ref L.emit1(ir.OP_SEXT, ir.I64, ld);
                rw1(ref L, rw, "writeInt", w, x);
            }
            i += 2;
        }
        rw0(ref L, rw, "endArray", w);
        return;
    }
    if k == types.T_ENUM {
        let tag = ref L.load(ir.I32, v);
        for vr in L.c.ty.enumVariants(t) {
            let j = lcall.variantIf(ref L, tag, vr);
            let s = ref L.strLit(L.c.ty.vName[vr]);
            rw1(ref L, rw, "writeStr", w, s);
            lcall.ifEnd(ref L, j);
        }
        return;
    }
    let st = ref L.scalarOf(t);
    if st >= 0 {
        let b = L.c.ty.numBase(t);
        let kb = L.c.ty.kindOf(b);
        if kb == types.K_BOOL {
            rw1(ref L, rw, "writeBool", w, ref L.load(ir.I1, v));
        } else if kb == types.K_CHAR {
            rw1(ref L, rw, "writeChar", w, ref L.load(ir.I32, v));
        } else if kb == types.K_F32 {
            let ld = ref L.load(ir.F32, v);
            let x = ref L.emit1(ir.OP_FPEXT, ir.F64, ld);
            rwCall(ref L, rw, "writeFloat", w, writeFloatArgs(ref L, x, true));
        } else if kb == types.K_F64 {
            let x = ref L.load(ir.F64, v);
            rwCall(ref L, rw, "writeFloat", w, writeFloatArgs(ref L, x, false));
        } else if kb == types.K_U64 {
            rw1(ref L, rw, "writeUint", w, ref L.load(ir.I64, v));
        } else {
            let ld = ref L.load(st, v);
            rw1(ref L, rw, "writeInt", w, lstmt.toI64(ref L, ld, b));
        }
        return;
    }
    if k == types.T_PRIM {
        // str
        rw1(ref L, rw, "writeStr", w, v);
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        let d = L.c.ty.sDecl[si];
        if d == L.c.listDecl {
            let el = L.c.ty.listAt(t, 0);
            let es = ref L.sizeOf(el);
            let data = ref L.load(ir.PTR, v);
            let p8 = ref L.ptrAdd(v, 8);
            let n = ref L.load(ir.I64, p8);
            rw1(ref L, rw, "beginArray", w, n);
            let iv = countStart(ref L, n);
            let head = L.out1;
            let i = ref L.load(ir.I64, iv);
            let esv = ref L.i64(es);
            let off = ref L.emit2(ir.OP_MUL, ir.I64, i, esv);
            let ep = ref L.emit2(ir.OP_PTRADD, ir.PTR, data, off);
            callSerde(ref L, false, rw, el, ep, w);
            countEnd(ref L, iv, i, head);
            rw0(ref L, rw, "endArray", w);
            return;
        }
        if d == L.c.mapDecl {
            ref L.sizeOf(t);
            let kt = L.c.ty.listAt(t, 0);
            let vt = L.c.ty.listAt(t, 1);
            let ks = ref L.sizeOf(kt);
            let vs = ref L.sizeOf(vt);
            let kp = loadField(ref L, t, v, "ks", ir.PTR);
            let vp = loadField(ref L, t, v, "vs", ir.PTR);
            let used = loadField(ref L, t, v, "used", ir.PTR);
            let cnt = loadField(ref L, t, v, "count", ir.I64);
            let capV = loadField(ref L, t, v, "cap", ir.I64);
            rw1(ref L, rw, "beginObject", w, cnt);
            let iv = countStart(ref L, capV);
            let head = L.out1;
            let i = ref L.load(ir.I64, iv);
            let up = ref L.emit2(ir.OP_PTRADD, ir.PTR, used, i);
            let ub = ref L.load(ir.I8, up);
            let one8 = ref L.iconst(ir.I8, 1);
            let full = lstmt.icmp(ref L, ir.PRED_EQ, ub, one8);
            let j = lcall.ifBegin(ref L, full);
            let ksv = ref L.i64(ks);
            let ko = ref L.emit2(ir.OP_MUL, ir.I64, i, ksv);
            let kptr = ref L.emit2(ir.OP_PTRADD, ir.PTR, kp, ko);
            rw1(ref L, rw, "key", w, kptr);
            let vsv = ref L.i64(vs);
            let vo = ref L.emit2(ir.OP_MUL, ir.I64, i, vsv);
            let vptr = ref L.emit2(ir.OP_PTRADD, ir.PTR, vp, vo);
            callSerde(ref L, false, rw, vt, vptr, w);
            lcall.ifEnd(ref L, j);
            countEnd(ref L, iv, i, head);
            rw0(ref L, rw, "endObject", w);
            return;
        }
        var n = 0;
        for f in L.c.ty.sFields[si] { if !L.c.ty.fPriv[f] { n += 1; } }
        rw1(ref L, rw, "beginObject", w, ref L.i64(n));
        let fs = L.c.ty.sFields[si];
        for f in fs {
            if L.c.ty.fPriv[f] { continue; }
            rw1(ref L, rw, "key", w, ref L.strLit(L.c.ty.fName[f]));
            let off = ref L.fieldOffset(t, f);
            let fp = ref L.ptrAdd(v, off);
            callSerde(ref L, false, rw, L.c.ty.fType[f], fp, w);
        }
        rw0(ref L, rw, "endObject", w);
    } else if k == types.T_NULLABLE {
        let has = lstmt.nullHas(ref L, v, t);
        let yes = ref L.newBlock();
        let no = ref L.newBlock();
        let join = ref L.newBlock();
        ref L.branch(has, yes, no);
        ref L.setBlock(yes);
        callSerde(ref L, false, rw, L.c.ty.elem[t], v, w);
        ref L.jump(join);
        ref L.setBlock(no);
        rw0(ref L, rw, "writeNull", w);
        ref L.jump(join);
        ref L.setBlock(join);
    } else if k == types.T_TUPLE {
        let es = L.c.ty.listOf(t);
        rw1(ref L, rw, "beginArray", w, ref L.i64(es.len()));
        var i = 0;
        while i < es.len() {
            let off = ref L.tupleOffset(t, i);
            let ep = ref L.ptrAdd(v, off);
            callSerde(ref L, false, rw, es[i], ep, w);
            i += 1;
        }
        rw0(ref L, rw, "endArray", w);
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        let n = L.c.ty.n[t];
        rw1(ref L, rw, "beginArray", w, ref L.i64(n));
        var i = 0;
        while i < n {
            let ep = ref L.ptrAdd(v, i * es);
            callSerde(ref L, false, rw, el, ep, w);
            i += 1;
        }
        rw0(ref L, rw, "endArray", w);
    }
}

fn loadField(ref lower.Lower L, int st, int v, str name, int irT) : int {
    let off = ref L.fieldOffset(st, structField(L, st, name));
    let p = ref L.ptrAdd(v, off);
    ref L.load(irT, p)
}

// deOk returns false from the glue function unless ok holds.
fn deOk(ref lower.Lower L, int ok) {
    let bad = ref L.newBlock();
    let good = ref L.newBlock();
    ref L.branch(ok, good, bad);
    ref L.setBlock(bad);
    lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
    ref L.setBlock(good);
}

// deSub reads a u into the zeroed memory at out.
fn deSub(ref lower.Lower L, int rw, int u, int out, int r) { deOk(ref L, callSerde(ref L, true, rw, u, out, r)); }

// deTemp reads a u into a zeroed temporary and returns its address.
fn deTemp(ref lower.Lower L, int rw, int u, int r) : int {
    let tmp = ref L.allocaT(u);
    let s = ref L.sizeOf(u);
    ref L.memzero(tmp, s);
    let ok = callSerde(ref L, true, rw, u, tmp, r);
    let bad = ref L.newBlock();
    let good = ref L.newBlock();
    ref L.branch(ok, good, bad);
    ref L.setBlock(bad);
    lexpr.dropAt(ref L, tmp, u);
    lstmt.ret(ref L, ref L.iconst(ir.I1, 0));
    ref L.setBlock(good);
    tmp
}

// ownedArg passes the value at p to a copy parameter of type u.
fn ownedArg(ref lower.Lower L, int u, int p) : int {
    let st = ref L.scalarOf(u);
    if st >= 0 { return ref L.load(st, p); }
    p
}

// newOf calls a std collection's static new().
fn newOf(ref lower.Lower L, int st) : int {
    var fi = -1;
    let cs = ccall.staticCands(ref L.c, st, "new");
    var i = 0;
    while i < cs.fd.len() {
        let fd = cs.fd[i];
        if L.c.tr.count(fd) == 0 && L.c.tr.e[fd] < 0 { fi = ref L.c.instFn(fd, cs.env[i], st, fd); }
        i += 1;
    }
    ref L.c.drain();
    lcall.callFiVals(ref L, fi, List<int>()).v
}

fn retFalse(ref lower.Lower L) { lstmt.ret(ref L, ref L.iconst(ir.I1, 0)); }

// genDeser reads a t into out, which is zeroed.
fn genDeser(ref lower.Lower L, int rw, int t, int out, int r) {
    let k = L.c.ty.kind[t];
    if k == types.T_DISTINCT {
        genDeser(ref L, rw, L.c.ty.elem[t], out, r);
        return;
    }
    if k == types.T_STRUCT && cserde.isMathStruct(L.c, t) {
        let comps = mathComponents(ref L, t);
        let n = comps.len() / 2;
        deOk(ref L, rw0(ref L, rw, "beginArray", r));
        var i = 0;
        while i < comps.len() {
            let ep = ref L.ptrAdd(out, comps[i]);
            deFixedElem(ref L, rw, comps[i + 1], ep, r, n);
            i += 2;
        }
        deFixedEnd(ref L, rw, r, n);
        return;
    }
    if k == types.T_ENUM {
        deOk(ref L, rw0(ref L, rw, "readTag", r));
        let done = ref L.newBlock();
        for vr in L.c.ty.enumVariants(t) {
            let yes = ref L.newBlock();
            let next = ref L.newBlock();
            let s = ref L.strLit(L.c.ty.vName[vr]);
            let c = rw1(ref L, rw, "keyIs", r, s);
            ref L.branch(c, yes, next);
            ref L.setBlock(yes);
            let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
            ref L.store(out, iv);
            ref L.jump(done);
            ref L.setBlock(next);
        }
        let en = ref L.strLit(L.c.typeStr(t));
        rw1(ref L, rw, "badTag", r, en);
        retFalse(ref L);
        ref L.setBlock(done);
        return;
    }
    let st = ref L.scalarOf(t);
    if st >= 0 {
        let b = L.c.ty.numBase(t);
        let kb = L.c.ty.kindOf(b);
        if kb == types.K_BOOL {
            deOk(ref L, rw1(ref L, rw, "readBool", r, out));
        } else if kb == types.K_CHAR {
            deOk(ref L, rw1(ref L, rw, "readChar", r, out));
        } else if kb == types.K_F64 {
            deOk(ref L, rw1(ref L, rw, "readFloat", r, out));
        } else if kb == types.K_F32 {
            let tmp = ref L.alloca(8, 8);
            let z = ref L.fconst(ir.F64, 0.0);
            ref L.store(tmp, z);
            deOk(ref L, rw1(ref L, rw, "readFloat", r, tmp));
            let ld = ref L.load(ir.F64, tmp);
            let x = ref L.emit1(ir.OP_FPTRUNC, ir.F32, ld);
            ref L.store(out, x);
        } else if kb == types.K_U64 && rangedOf(L, t) < 0 {
            deOk(ref L, rw1(ref L, rw, "readUint", r, out));
        } else {
            var lo64 = types.intLo(kb);
            let hi = types.intHi(kb);
            var hi64 = if hi == -1 { 9223372036854775807 } else { hi };
            let rg = rangedOf(L, t);
            if rg >= 0 {
                lo64 = L.c.ty.rLo[L.c.ty.info[rg]];
                hi64 = L.c.ty.rHi[L.c.ty.info[rg]];
            }
            let tmp = ref L.alloca(8, 8);
            let z = ref L.i64(0);
            ref L.store(tmp, z);
            let lv = ref L.i64(lo64);
            let hv = ref L.i64(hi64);
            var args = List<int>();
            ref args.push(tmp);
            ref args.push(lv);
            ref args.push(hv);
            deOk(ref L, rwCall(ref L, rw, "readInt", r, args));
            var x = ref L.load(ir.I64, tmp);
            if st != ir.I64 { x = ref L.emit1(ir.OP_TRUNC, st, x); }
            ref L.store(out, x);
        }
        return;
    }
    if k == types.T_PRIM {
        // str
        deOk(ref L, rw1(ref L, rw, "readStr", r, out));
    } else if k == types.T_STRUCT {
        let si = L.c.ty.info[t];
        let d = L.c.ty.sDecl[si];
        if d == L.c.listDecl {
            let el = L.c.ty.listAt(t, 0);
            deOk(ref L, rw0(ref L, rw, "beginArray", r));
            let lst = newOf(ref L, t);
            let s = ref L.sizeOf(t);
            ref L.memcpy(out, lst, s);
            let push = ref L.method(t, "push");
            let head = loopStart(ref L);
            let c = rw0(ref L, rw, "more", r);
            loopCond(ref L, head, c);
            let tmp = deTemp(ref L, rw, el, r);
            let arg = ownedArg(ref L, el, tmp);
            lcall.callFiVals(ref L, push, lcall.two(out, arg));
            loopDone(ref L, head);
            deOk(ref L, rw0(ref L, rw, "ok", r));
            return;
        }
        if d == L.c.mapDecl {
            let vt = L.c.ty.listAt(t, 1);
            deOk(ref L, rw0(ref L, rw, "beginObject", r));
            let m = newOf(ref L, t);
            let s = ref L.sizeOf(t);
            ref L.memcpy(out, m, s);
            let set = ref L.method(t, "set");
            let head = loopStart(ref L);
            let c = rw0(ref L, rw, "nextKey", r);
            loopCond(ref L, head, c);
            let kk = rw0(ref L, rw, "key", r);
            let val = ref L.allocaT(vt);
            let vs = ref L.sizeOf(vt);
            ref L.memzero(val, vs);
            let ok = callSerde(ref L, true, rw, vt, val, r);
            let bad = ref L.newBlock();
            let good = ref L.newBlock();
            ref L.branch(ok, good, bad);
            ref L.setBlock(bad);
            lexpr.dropAt(ref L, val, vt);
            lexpr.dropAt(ref L, kk, types.K_STR);
            retFalse(ref L);
            ref L.setBlock(good);
            let arg = ownedArg(ref L, vt, val);
            var args = List<int>();
            ref args.push(out);
            ref args.push(kk);
            ref args.push(arg);
            lcall.callFiVals(ref L, set, args);
            loopDone(ref L, head);
            deOk(ref L, rw0(ref L, rw, "ok", r));
            return;
        }
        lvirt.setVtable(ref L, out, t);
        var fields = List<int>();
        let allf = L.c.ty.sFields[si];
        for f in allf { if !L.c.ty.fPriv[f] { ref fields.push(f); } }
        deOk(ref L, rw0(ref L, rw, "beginObject", r));
        let seen = ref L.alloca(fields.len() + 1, 1);
        ref L.memzero(seen, fields.len() + 1);
        let head = loopStart(ref L);
        let c = rw0(ref L, rw, "nextKey", r);
        loopCond(ref L, head, c);
        let next = ref L.newBlock();
        var i = 0;
        while i < fields.len() {
            let f = fields[i];
            let yes = ref L.newBlock();
            let no = ref L.newBlock();
            let fname = ref L.strLit(L.c.ty.fName[f]);
            let is = rw1(ref L, rw, "keyIs", r, fname);
            ref L.branch(is, yes, no);
            ref L.setBlock(yes);
            let flag = ref L.ptrAdd(seen, i);
            let fb = ref L.load(ir.I8, flag);
            let z = ref L.iconst(ir.I8, 0);
            let dup = lstmt.icmp(ref L, ir.PRED_NE, fb, z);
            let j = lcall.ifBegin(ref L, dup);
            let dn = ref L.strLit(L.c.ty.fName[f]);
            rw1(ref L, rw, "duplicate", r, dn);
            retFalse(ref L);
            lcall.ifEnd(ref L, j);
            let one = ref L.iconst(ir.I8, 1);
            ref L.store(flag, one);
            let off = ref L.fieldOffset(t, f);
            let fp = ref L.ptrAdd(out, off);
            deSub(ref L, rw, L.c.ty.fType[f], fp, r);
            ref L.jump(next);
            ref L.setBlock(no);
            i += 1;
        }
        // a member the struct has no field for
        deOk(ref L, rw0(ref L, rw, "skipValue", r));
        ref L.jump(next);
        ref L.setBlock(next);
        loopDone(ref L, head);
        deOk(ref L, rw0(ref L, rw, "ok", r));
        for f in allf {
            let d2 = L.c.serdeDefaults.get(f);
            if L.c.ty.fPriv[f] && d2 >= 0 {
                let off = ref L.fieldOffset(t, f);
                let fp = ref L.ptrAdd(out, off);
                lexpr.storeMove(ref L, fp, d2);
            }
        }
        i = 0;
        while i < fields.len() {
            let f = fields[i];
            let isN = L.c.ty.kind[L.c.ty.fType[f]] == types.T_NULLABLE;
            let d2 = L.c.serdeDefaults.get(f);
            if d2 < 0 && isN {
                i += 1;
                continue;
            }
            let flag = ref L.ptrAdd(seen, i);
            let fb = ref L.load(ir.I8, flag);
            let z = ref L.iconst(ir.I8, 0);
            let missing = lstmt.icmp(ref L, ir.PRED_EQ, fb, z);
            let j = lcall.ifBegin(ref L, missing);
            if d2 >= 0 {
                let off = ref L.fieldOffset(t, f);
                let fp = ref L.ptrAdd(out, off);
                lexpr.storeMove(ref L, fp, d2);
            } else {
                let mn = ref L.strLit(L.c.ty.fName[f]);
                rw1(ref L, rw, "missing", r, mn);
                retFalse(ref L);
            }
            lcall.ifEnd(ref L, j);
            i += 1;
        }
    } else if k == types.T_NULLABLE {
        let isNull = rw0(ref L, rw, "readNull", r);
        let yes = ref L.newBlock();
        let no = ref L.newBlock();
        ref L.branch(isNull, yes, no);
        ref L.setBlock(no);
        deSub(ref L, rw, L.c.ty.elem[t], out, r);
        lstmt.nullMarkSome(ref L, out, t);
        ref L.jump(yes);
        ref L.setBlock(yes);
    } else if k == types.T_TUPLE {
        deOk(ref L, rw0(ref L, rw, "beginArray", r));
        let es = L.c.ty.listOf(t);
        var i = 0;
        while i < es.len() {
            let off = ref L.tupleOffset(t, i);
            let ep = ref L.ptrAdd(out, off);
            deFixedElem(ref L, rw, es[i], ep, r, es.len());
            i += 1;
        }
        deFixedEnd(ref L, rw, r, es.len());
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        let n = L.c.ty.n[t];
        deOk(ref L, rw0(ref L, rw, "beginArray", r));
        var i = 0;
        while i < n {
            let ep = ref L.ptrAdd(out, i * es);
            deFixedElem(ref L, rw, el, ep, r, n);
            i += 1;
        }
        deFixedEnd(ref L, rw, r, n);
    }
}

// deFixedElem reads one element of an array of n (a tuple or [n]T).
fn deFixedElem(ref lower.Lower L, int rw, int u, int out, int r, int n) {
    let more = rw0(ref L, rw, "more", r);
    let short = ref L.newBlock();
    let ok = ref L.newBlock();
    ref L.branch(more, ok, short);
    ref L.setBlock(short);
    rw1(ref L, rw, "wrongLen", r, ref L.i64(n));
    retFalse(ref L);
    ref L.setBlock(ok);
    deSub(ref L, rw, u, out, r);
}

// deFixedEnd checks that an array of n has ended.
fn deFixedEnd(ref lower.Lower L, int rw, int r, int n) {
    let more = rw0(ref L, rw, "more", r);
    let long = ref L.newBlock();
    let ok = ref L.newBlock();
    ref L.branch(more, long, ok);
    ref L.setBlock(long);
    rw1(ref L, rw, "wrongLen", r, ref L.i64(n));
    retFalse(ref L);
    ref L.setBlock(ok);
    deOk(ref L, rw0(ref L, rw, "ok", r));
}

// rangedOf finds the integer ranged type a (possibly distinct) type
// declares (-1 for none).
fn rangedOf(view lower.Lower L, int t0) : int {
    var t = t0;
    while true {
        let k = L.c.ty.kind[t];
        if k == types.T_RANGED {
            if L.c.ty.rIsF[L.c.ty.info[t]] { return -1; }
            return t;
        }
        if k != types.T_DISTINCT { return -1; }
        t = L.c.ty.elem[t];
    }
    -1
}

// mathComponents lists the f32 or i32 components of a math struct in
// order as offset, kind pairs.
fn mathComponents(ref lower.Lower L, int st) : List<int> {
    ref L.sizeOf(st);
    var out = List<int>();
    mathWalk(ref L, st, 0, ref out);
    out
}

fn mathWalk(ref lower.Lower L, int t, int off, ref List<int> out) {
    let k = L.c.ty.kind[t];
    if k == types.T_STRUCT {
        let fs = L.c.ty.sFields[L.c.ty.info[t]];
        for f in fs {
            let fo = ref L.fieldOffset(t, f);
            mathWalk(ref L, L.c.ty.fType[f], off + fo, ref out);
        }
    } else if k == types.T_ARRAY {
        let el = L.c.ty.elem[t];
        let es = ref L.sizeOf(el);
        var i = 0;
        while i < L.c.ty.n[t] {
            mathWalk(ref L, el, off + i * es, ref out);
            i += 1;
        }
    } else if k == types.T_PRIM {
        ref out.push(off);
        ref out.push(t);
    }
}
