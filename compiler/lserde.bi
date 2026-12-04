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
    let hk = L.c.serdeHooks.get(cserde.hookKey(false, rw, t));
    if hk >= 0 {
        // the type's own serialize<W>
        lcall.callFiVals(ref L, hk, lcall.two(v, w));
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
        let mode = cserde.enumMode(L.c, t);
        let tag = ref L.load(ir.I32, v);
        for vr in L.c.ty.enumVariants(t) {
            let j = lcall.variantIf(ref L, tag, vr);
            serVariant(ref L, rw, t, vr, mode, v, w);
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
            let cnt = loadField(ref L, t, v, "count", ir.I64);
            rw1(ref L, rw, "beginObject", w, cnt);
            serMapEntries(ref L, rw, t, v, w);
            rw0(ref L, rw, "endObject", w);
            return;
        }
        rw1(ref L, rw, "beginObject", w, ref L.i64(fieldCount(L, t)));
        serFields(ref L, rw, t, v, w);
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
        if L.c.tr.count(fd) == 0 && L.c.tr.e.get(fd) < 0 { fi = ref L.c.instFn(fd, cs.env[i], st, fd); }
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
    let hk = L.c.serdeHooks.get(cserde.hookKey(true, rw, t));
    if hk >= 0 {
        // the type's own deserialize<R>
        deOk(ref L, lcall.callFiVals(ref L, hk, lcall.two(r, out)).v);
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
        let mode = cserde.enumMode(L.c, t);
        if mode == cserde.E_EXTERNAL {
            deExternal(ref L, rw, t, out, r);
        } else if mode == cserde.E_UNTAGGED {
            deUntagged(ref L, rw, t, out, r);
        } else if mode == cserde.E_PLAIN {
            deOk(ref L, rw0(ref L, rw, "readTag", r));
            deByTag(ref L, rw, t, out, r, mode, true);
        } else {
            // tagged: find the tag first, wherever it is in the object
            let ea = cserde.enumAttrs(L.c, t);
            deOk(ref L, rw1(ref L, rw, "findTag", r, ref L.strLit(ea.tag)));
            deByTag(ref L, rw, t, out, r, mode, false);
        }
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
        var o = DeObj {};
        collectStruct(ref L, t, 0, ref o, false);
        o.deny = cserde.structAttrs(L.c, t).deny;
        deObject(ref L, rw, ref o, out, r, "");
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

// ---------------------------------------------------------------- attributes and enums with data
//
// What @serde(...) asks for (see cserde): renamed and skipped fields,
// flattened structs and maps, defaults, and enums with data written
// externally tagged ({"Name": data}), internally tagged ({"type": "Name",
// ...}), adjacently tagged ({"t": "Name", "c": data}) or untagged.

// serMapEntries writes a Map<str, V>'s entries as keys and values.
fn serMapEntries(ref lower.Lower L, int rw, int t, int v, int w) {
    ref L.sizeOf(t);
    let kt = L.c.ty.listAt(t, 0);
    let vt = L.c.ty.listAt(t, 1);
    let ks = ref L.sizeOf(kt);
    let vs = ref L.sizeOf(vt);
    let kp = loadField(ref L, t, v, "ks", ir.PTR);
    let vp = loadField(ref L, t, v, "vs", ir.PTR);
    let used = loadField(ref L, t, v, "used", ir.PTR);
    let capV = loadField(ref L, t, v, "cap", ir.I64);
    let iv = countStart(ref L, capV);
    let head = L.out1;
    let i = ref L.load(ir.I64, iv);
    let up = ref L.emit2(ir.OP_PTRADD, ir.PTR, used, i);
    let ub = ref L.load(ir.I8, up);
    // a full slot's control byte has its top bit set (Map in std/core/list.bi)
    let top8 = ref L.iconst(ir.I8, -128);
    let full = lstmt.icmp(ref L, ir.PRED_UGE, ub, top8);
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
}

// fieldCount is how many members struct t writes at most (a hint).
fn fieldCount(view lower.Lower L, int t) : int {
    var n = 0;
    for f in L.c.ty.sFields[L.c.ty.info[t]] {
        if L.c.ty.fPriv[f] { continue; }
        let fa = cserde.fieldAttrs(L.c, f);
        if fa.skip { continue; }
        let ft = L.c.ty.fType[f];
        if fa.flatten && cserde.isPlainStruct(L.c, ft) {
            n += fieldCount(L, ft);
            continue;
        }
        n += 1;
    }
    n
}

// serFields writes struct t's members at v as keys and values, the
// members of flattened fields inline.
fn serFields(ref lower.Lower L, int rw, int t, int v, int w) {
    let fs = L.c.ty.sFields[L.c.ty.info[t]];
    for f in fs {
        if L.c.ty.fPriv[f] { continue; }
        let fa = cserde.fieldAttrs(L.c, f);
        if fa.skip { continue; }
        let ft = L.c.ty.fType[f];
        let off = ref L.fieldOffset(t, f);
        let fp = ref L.ptrAdd(v, off);
        if fa.flatten {
            if cserde.isStrMap(L.c, ft) { serMapEntries(ref L, rw, ft, fp, w); } else { serFields(ref L, rw, ft, fp, w); }
            continue;
        }
        var j = -1;
        if fa.skipIfNull || fa.skipIfEmpty { j = lcall.ifBegin(ref L, nonEmpty(ref L, ft, fp)); }
        rw1(ref L, rw, "key", w, ref L.strLit(cserde.fieldKey(L.c, t, f)));
        callSerde(ref L, false, rw, ft, fp, w);
        if j >= 0 { lcall.ifEnd(ref L, j); }
    }
}

// nonEmpty tests that the value at p is not null, nor an empty str, List or Map.
fn nonEmpty(ref lower.Lower L, int t, int p) : int {
    if L.c.ty.kind[t] == types.T_NULLABLE { return lstmt.nullHas(ref L, p, t); }
    var n = -1;
    if cserde.isStrMap(L.c, t) {
        ref L.sizeOf(t);
        n = loadField(ref L, t, p, "count", ir.I64);
    } else {
        // a str's length and a List's count are both at offset 8
        let p8 = ref L.ptrAdd(p, 8);
        n = ref L.load(ir.I64, p8);
    }
    let z = ref L.i64(0);
    lstmt.icmp(ref L, ir.PRED_NE, n, z)
}

// serVariant writes variant vr of enum t, whose value is at v.
fn serVariant(ref lower.Lower L, int rw, int t, int vr, int mode, int v, int w) {
    let name = cserde.variantKey(L.c, t, vr);
    let shape = cserde.variantShape(L.c, vr);
    if mode == cserde.E_PLAIN || (mode == cserde.E_EXTERNAL && shape == cserde.V_UNIT) {
        rw1(ref L, rw, "writeStr", w, ref L.strLit(name));
        return;
    }
    if mode == cserde.E_EXTERNAL {
        rw1(ref L, rw, "beginObject", w, ref L.i64(1));
        rw1(ref L, rw, "key", w, ref L.strLit(name));
        serContent(ref L, rw, vr, v, w);
        rw0(ref L, rw, "endObject", w);
        return;
    }
    if mode == cserde.E_UNTAGGED {
        if shape == cserde.V_UNIT { rw0(ref L, rw, "writeNull", w); } else { serContent(ref L, rw, vr, v, w); }
        return;
    }
    let ea = cserde.enumAttrs(L.c, t);
    if mode == cserde.E_ADJACENT {
        rw1(ref L, rw, "beginObject", w, ref L.i64(if shape == cserde.V_UNIT { 1 } else { 2 }));
        rw1(ref L, rw, "key", w, ref L.strLit(ea.tag));
        rw1(ref L, rw, "writeStr", w, ref L.strLit(name));
        if shape != cserde.V_UNIT {
            rw1(ref L, rw, "key", w, ref L.strLit(ea.content));
            serContent(ref L, rw, vr, v, w);
        }
        rw0(ref L, rw, "endObject", w);
        return;
    }
    // internally tagged: the tag, then the data's members
    let fs = L.c.ty.vFields[vr];
    var n = 1 + fs.len();
    if shape == cserde.V_NEWTYPE && cserde.isPlainStruct(L.c, L.c.ty.fType[fs[0]]) { n = 1 + fieldCount(L, L.c.ty.fType[fs[0]]); }
    rw1(ref L, rw, "beginObject", w, ref L.i64(n));
    rw1(ref L, rw, "key", w, ref L.strLit(ea.tag));
    rw1(ref L, rw, "writeStr", w, ref L.strLit(name));
    if shape == cserde.V_NAMED {
        serVariantFields(ref L, rw, vr, v, w);
    } else if shape == cserde.V_NEWTYPE {
        let ft = L.c.ty.fType[fs[0]];
        let fp = ref L.ptrAdd(v, ref L.variantFieldOffset(vr, 0));
        if cserde.isStrMap(L.c, ft) { serMapEntries(ref L, rw, ft, fp, w); } else { serFields(ref L, rw, ft, fp, w); }
    }
    rw0(ref L, rw, "endObject", w);
}

// serContent writes a variant's data: one unnamed value as itself, named
// values as an object, several unnamed values as an array.
fn serContent(ref lower.Lower L, int rw, int vr, int v, int w) {
    let shape = cserde.variantShape(L.c, vr);
    let fs = L.c.ty.vFields[vr];
    if shape == cserde.V_NEWTYPE {
        let fp = ref L.ptrAdd(v, ref L.variantFieldOffset(vr, 0));
        callSerde(ref L, false, rw, L.c.ty.fType[fs[0]], fp, w);
        return;
    }
    if shape == cserde.V_NAMED {
        rw1(ref L, rw, "beginObject", w, ref L.i64(fs.len()));
        serVariantFields(ref L, rw, vr, v, w);
        rw0(ref L, rw, "endObject", w);
        return;
    }
    rw1(ref L, rw, "beginArray", w, ref L.i64(fs.len()));
    var i = 0;
    for f in fs {
        let fp = ref L.ptrAdd(v, ref L.variantFieldOffset(vr, i));
        callSerde(ref L, false, rw, L.c.ty.fType[f], fp, w);
        i += 1;
    }
    rw0(ref L, rw, "endArray", w);
}

// serVariantFields writes variant vr's named values at v as keys and
// values, as their @serde attributes say (see serFields).
fn serVariantFields(ref lower.Lower L, int rw, int vr, int v, int w) {
    var i = 0;
    for f in L.c.ty.vFields[vr].clone() {
        let off = ref L.variantFieldOffset(vr, i);
        i += 1;
        let fa = cserde.fieldAttrs(L.c, f);
        if fa.skip { continue; }
        let ft = L.c.ty.fType[f];
        let fp = ref L.ptrAdd(v, off);
        var j = -1;
        if fa.skipIfNull || fa.skipIfEmpty { j = lcall.ifBegin(ref L, nonEmpty(ref L, ft, fp)); }
        rw1(ref L, rw, "key", w, ref L.strLit(cserde.variantFieldKey(L.c, f)));
        callSerde(ref L, false, rw, ft, fp, w);
        if j >= 0 { lcall.ifEnd(ref L, j); }
    }
}

// DeEntry is one member an object being read may have: field f, read
// into the base pointer plus off.
struct DeEntry {
    int f;
    int off;
    str name;
    List<str> aliases;
    bool dflt;          // missing: its default, or an empty value
}

// DeObj is what reading one object fills: its members (flattened structs'
// members included), the structs filled (type and offset pairs, for
// vtables and priv fields), the @serde(skip) fields (field and offset
// pairs) and a flattened map that takes the members nothing else does.
struct DeObj {
    List<DeEntry> entries = List<DeEntry>();
    List<int> structs = List<int>();
    List<int> skipped = List<int>();
    int mapT = -1;
    int mapOff = 0;
    bool deny = false;
}

// collectStruct adds struct t's members, at base, to o.
fn collectStruct(ref lower.Lower L, int t, int base, ref DeObj o, bool dflt0) {
    ref o.structs.push(t);
    ref o.structs.push(base);
    let sa = cserde.structAttrs(L.c, t);
    let dflt = dflt0 || sa.dflt;
    let fs = L.c.ty.sFields[L.c.ty.info[t]];
    for f in fs {
        if L.c.ty.fPriv[f] { continue; }
        let fa = cserde.fieldAttrs(L.c, f);
        let off = base + ref L.fieldOffset(t, f);
        if fa.skip {
            ref o.skipped.push(f);
            ref o.skipped.push(off);
            continue;
        }
        let ft = L.c.ty.fType[f];
        if fa.flatten {
            if cserde.isStrMap(L.c, ft) {
                o.mapT = ft;
                o.mapOff = off;
            } else {
                collectStruct(ref L, ft, off, ref o, false);
            }
            continue;
        }
        ref o.entries.push(DeEntry { f: f, off: off, name: cserde.fieldKey(L.c, t, f), aliases: fa.aliases, dflt: fa.dflt || dflt });
    }
}

// variantObj describes variant vr's named values as an object's members,
// as their @serde attributes say.
fn variantObj(ref lower.Lower L, int vr) : DeObj {
    var o = DeObj {};
    var i = 0;
    for f in L.c.ty.vFields[vr].clone() {
        let off = ref L.variantFieldOffset(vr, i);
        i += 1;
        let fa = cserde.fieldAttrs(L.c, f);
        if fa.skip {
            ref o.skipped.push(f);
            ref o.skipped.push(off);
            continue;
        }
        ref o.entries.push(DeEntry { f: f, off: off, name: cserde.variantFieldKey(L.c, f), aliases: fa.aliases, dflt: fa.dflt });
    }
    o
}

// zeroDefault fills the zeroed memory at p with t's empty value for
// @serde(default): "" for str, a struct's field defaults, zero otherwise.
fn zeroDefault(ref lower.Lower L, int p, int t) {
    if t == types.K_STR {
        let e = ref L.strLit("");
        ref L.memcpy(p, e, 24);
        return;
    }
    if !cserde.isPlainStruct(L.c, t) { return; }
    lvirt.setVtable(ref L, p, t);
    lvirt.markLive(ref L, p, t);
    for f in L.c.ty.sFields[L.c.ty.info[t]].clone() {
        let fp = ref L.ptrAdd(p, ref L.fieldOffset(t, f));
        let d = L.c.serdeDefaults.get(f);
        if d >= 0 { lexpr.storeMove(ref L, fp, d); } else { zeroDefault(ref L, fp, L.c.ty.fType[f]); }
    }
}

// keyMatch branches to yes when the key read is name or one of aliases,
// and leaves the current block where it isn't.
fn keyMatch(ref lower.Lower L, int rw, int r, view str name, view List<str> aliases, int yes) {
    let is = rw1(ref L, rw, "keyIs", r, ref L.strLit(name));
    var no = ref L.newBlock();
    ref L.branch(is, yes, no);
    ref L.setBlock(no);
    for a in aliases {
        let is2 = rw1(ref L, rw, "keyIs", r, ref L.strLit(a));
        no = ref L.newBlock();
        ref L.branch(is2, yes, no);
        ref L.setBlock(no);
    }
}

// deMapEntry reads the current member's value into the map at mp, under its key.
fn deMapEntry(ref lower.Lower L, int rw, int mt, int mp, int r) {
    let vt = L.c.ty.listAt(mt, 1);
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
    let set = ref L.method(mt, "set");
    var args = List<int>();
    ref args.push(mp);
    ref args.push(kk);
    ref args.push(ownedArg(ref L, vt, val));
    lcall.callFiVals(ref L, set, args);
}

// deObject reads an object into the members o describes, at out. A member
// named skipKey (an internal tag) is passed over.
fn deObject(ref lower.Lower L, int rw, ref DeObj o, int out, int r, view str skipKey) {
    var k = 0;
    while k < o.structs.len() {
        let sp = ref L.ptrAdd(out, o.structs[k + 1]);
        lvirt.setVtable(ref L, sp, o.structs[k]);
        lvirt.markLive(ref L, sp, o.structs[k]);
        k += 2;
    }
    var mp = -1;
    if o.mapT >= 0 {
        mp = ref L.ptrAdd(out, o.mapOff);
        let m = newOf(ref L, o.mapT);
        let ms = ref L.sizeOf(o.mapT);
        ref L.memcpy(mp, m, ms);
    }
    let n = o.entries.len();
    deOk(ref L, rw0(ref L, rw, "beginObject", r));
    let seen = ref L.alloca(n + 1, 1);
    ref L.memzero(seen, n + 1);
    let head = loopStart(ref L);
    let c = rw0(ref L, rw, "nextKey", r);
    loopCond(ref L, head, c);
    let next = ref L.newBlock();
    if !skipKey.isEmpty() {
        let yes = ref L.newBlock();
        keyMatch(ref L, rw, r, skipKey, List<str>(), yes);
        let cont = L.fs.b;
        ref L.setBlock(yes);
        deOk(ref L, rw0(ref L, rw, "skipValue", r));
        ref L.jump(next);
        ref L.setBlock(cont);
    }
    var i = 0;
    while i < n {
        let e = o.entries[i];
        let yes = ref L.newBlock();
        keyMatch(ref L, rw, r, e.name, e.aliases, yes);
        let cont = L.fs.b;
        ref L.setBlock(yes);
        let flag = ref L.ptrAdd(seen, i);
        let fb = ref L.load(ir.I8, flag);
        let z = ref L.iconst(ir.I8, 0);
        let dup = lstmt.icmp(ref L, ir.PRED_NE, fb, z);
        let j = lcall.ifBegin(ref L, dup);
        rw1(ref L, rw, "duplicate", r, ref L.strLit(e.name));
        retFalse(ref L);
        lcall.ifEnd(ref L, j);
        let one = ref L.iconst(ir.I8, 1);
        ref L.store(flag, one);
        let fp = ref L.ptrAdd(out, e.off);
        deSub(ref L, rw, L.c.ty.fType[e.f], fp, r);
        ref L.jump(next);
        ref L.setBlock(cont);
        i += 1;
    }
    // a member no field takes
    if mp >= 0 {
        deMapEntry(ref L, rw, o.mapT, mp, r);
    } else if o.deny {
        rw0(ref L, rw, "unknownField", r);
        retFalse(ref L);
        ref L.setBlock(ref L.newBlock());
    } else {
        deOk(ref L, rw0(ref L, rw, "skipValue", r));
    }
    ref L.jump(next);
    ref L.setBlock(next);
    loopDone(ref L, head);
    deOk(ref L, rw0(ref L, rw, "ok", r));
    // priv fields take their defaults
    k = 0;
    while k < o.structs.len() {
        let st = o.structs[k];
        for f in L.c.ty.sFields[L.c.ty.info[st]].clone() {
            let d2 = L.c.serdeDefaults.get(f);
            if L.c.ty.fPriv[f] && d2 >= 0 {
                let fp = ref L.ptrAdd(out, o.structs[k + 1] + ref L.fieldOffset(st, f));
                lexpr.storeMove(ref L, fp, d2);
            }
        }
        k += 2;
    }
    // so do skipped ones, or an empty value
    k = 0;
    while k < o.skipped.len() {
        let f = o.skipped[k];
        let fp = ref L.ptrAdd(out, o.skipped[k + 1]);
        let d2 = L.c.serdeDefaults.get(f);
        if d2 >= 0 { lexpr.storeMove(ref L, fp, d2); } else { zeroDefault(ref L, fp, L.c.ty.fType[f]); }
        k += 2;
    }
    // missing members
    i = 0;
    while i < n {
        let e = o.entries[i];
        let ft = L.c.ty.fType[e.f];
        let isN = L.c.ty.kind[ft] == types.T_NULLABLE;
        let d2 = L.c.serdeDefaults.get(e.f);
        if d2 < 0 && (isN || (e.dflt && !needsFill(L, ft))) {
            i += 1;
            continue;
        }
        let flag = ref L.ptrAdd(seen, i);
        let fb = ref L.load(ir.I8, flag);
        let z = ref L.iconst(ir.I8, 0);
        let missing = lstmt.icmp(ref L, ir.PRED_EQ, fb, z);
        let j = lcall.ifBegin(ref L, missing);
        let fp = ref L.ptrAdd(out, e.off);
        if d2 >= 0 {
            lexpr.storeMove(ref L, fp, d2);
        } else if e.dflt {
            zeroDefault(ref L, fp, ft);
        } else {
            rw1(ref L, rw, "missing", r, ref L.strLit(e.name));
            retFalse(ref L);
        }
        lcall.ifEnd(ref L, j);
        i += 1;
    }
}

// needsFill: zeroDefault writes something for t (zero memory isn't its empty value).
fn needsFill(view lower.Lower L, int t) : bool { t == types.K_STR || cserde.isPlainStruct(L.c, t) }

// variantFunc returns the function that reads variant vr's data (as mode
// has it) into an enum at out and sets its tag: de(out *T, r *R) bool.
fn variantFunc(ref lower.Lower L, int rw, int vr, int mode) : int {
    let key = "dv{mode}:{rw}:{vr}";
    let have = L.glue.get(key);
    if have >= 0 { return have; }
    let t = L.c.ty.vEnum[vr];
    let name = ref L.unique("de.{L.c.typeStr(t)}.{L.c.ty.vName[vr]}");
    let f = ref L.newFunc(name, lcall.two(ir.PTR, ir.PTR), ir.I1);
    ref L.glue.put(key, f);
    // queued as serde glue whose kind names the mode
    ref L.gqSerde.push(true);
    ref L.gqKind.push("v{mode}");
    ref L.gqT.push(vr);
    ref L.gqRw.push(rw);
    ref L.gqDec.push(true);
    ref L.gqFn.push(f);
    f
}

fn callVariant(ref lower.Lower L, int rw, int vr, int mode, int out, int r) : int {
    let f = variantFunc(ref L, rw, vr, mode);
    let v = ref L.emit2(ir.OP_CALL, ir.I1, out, r);
    ref L.setSym(v, L.m.funcs[f].name);
    ref L.setSig(v, ir.newSig(L.m.funcs[f].sig.params, ir.I1));
    v
}

// genVariant writes the body of a variantFunc.
fn genVariant(ref lower.Lower L, view str kind, int rw, int vr, int f) {
    let mode = int(kind.byteAt(1)) - 48;
    ref L.enterFn(lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len()));
    lstmt.pushFrame(ref L, lower.FR_FN);
    let out = L.paramValue(0);
    let r = L.paramValue(1);
    let t = L.c.ty.vEnum[vr];
    let tv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
    ref L.store(out, tv);
    let shape = cserde.variantShape(L.c, vr);
    let ea = cserde.enumAttrs(L.c, t);
    if mode == cserde.E_INTERNAL {
        var o = DeObj {};
        if shape == cserde.V_NAMED {
            o = variantObj(ref L, vr);
        } else if shape == cserde.V_NEWTYPE {
            let ft = L.c.ty.fType[L.c.ty.vFields[vr][0]];
            let off = ref L.variantFieldOffset(vr, 0);
            if cserde.isStrMap(L.c, ft) {
                o.mapT = ft;
                o.mapOff = off;
            } else {
                collectStruct(ref L, ft, off, ref o, false);
                o.deny = cserde.structAttrs(L.c, ft).deny;
            }
        }
        deObject(ref L, rw, ref o, out, r, ea.tag);
    } else if mode == cserde.E_ADJACENT {
        // {"tag": "Name", "content": data}, in either order
        deOk(ref L, rw0(ref L, rw, "beginObject", r));
        let seen = ref L.alloca(1, 1);
        ref L.memzero(seen, 1);
        let head = loopStart(ref L);
        let c = rw0(ref L, rw, "nextKey", r);
        loopCond(ref L, head, c);
        let next = ref L.newBlock();
        let isContent = ref L.newBlock();
        keyMatch(ref L, rw, r, ea.content, List<str>(), isContent);
        deOk(ref L, rw0(ref L, rw, "skipValue", r));
        ref L.jump(next);
        ref L.setBlock(isContent);
        let one = ref L.iconst(ir.I8, 1);
        ref L.store(seen, one);
        if shape == cserde.V_UNIT { deOk(ref L, rw0(ref L, rw, "skipValue", r)); } else { deContent(ref L, rw, vr, out, r, false); }
        ref L.jump(next);
        ref L.setBlock(next);
        loopDone(ref L, head);
        deOk(ref L, rw0(ref L, rw, "ok", r));
        if shape != cserde.V_UNIT {
            let fb = ref L.load(ir.I8, seen);
            let z = ref L.iconst(ir.I8, 0);
            let missing = lstmt.icmp(ref L, ir.PRED_EQ, fb, z);
            let j = lcall.ifBegin(ref L, missing);
            rw1(ref L, rw, "missing", r, ref L.strLit(ea.content));
            retFalse(ref L);
            lcall.ifEnd(ref L, j);
        }
    } else {
        deContent(ref L, rw, vr, out, r, mode == cserde.E_UNTAGGED);
    }
    lstmt.ret(ref L, ref L.iconst(ir.I1, 1));
    lstmt.popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();
}

// deContent reads a variant's data, as serContent writes it. Untagged, a
// variant without data is null.
fn deContent(ref lower.Lower L, int rw, int vr, int out, int r, bool untagged) {
    let shape = cserde.variantShape(L.c, vr);
    let fs = L.c.ty.vFields[vr];
    if shape == cserde.V_UNIT {
        if !untagged {
            deOk(ref L, rw0(ref L, rw, "skipValue", r));
            return;
        }
        let isNull = rw0(ref L, rw, "readNull", r);
        let bad = ref L.newBlock();
        let good = ref L.newBlock();
        ref L.branch(isNull, good, bad);
        ref L.setBlock(bad);
        rw1(ref L, rw, "mismatched", r, ref L.strLit("expected null"));
        retFalse(ref L);
        ref L.setBlock(good);
        return;
    }
    if shape == cserde.V_NEWTYPE {
        let fp = ref L.ptrAdd(out, ref L.variantFieldOffset(vr, 0));
        deSub(ref L, rw, L.c.ty.fType[fs[0]], fp, r);
        return;
    }
    if shape == cserde.V_NAMED {
        var o = variantObj(ref L, vr);
        deObject(ref L, rw, ref o, out, r, "");
        return;
    }
    deOk(ref L, rw0(ref L, rw, "beginArray", r));
    var i = 0;
    for f in fs {
        let fp = ref L.ptrAdd(out, ref L.variantFieldOffset(vr, i));
        deFixedElem(ref L, rw, L.c.ty.fType[f], fp, r, fs.len());
        i += 1;
    }
    deFixedEnd(ref L, rw, r, fs.len());
}

// deByTag picks the variant the tag just read names (unitsOnly: only
// variants without data, which then need nothing more) and reads it.
fn deByTag(ref lower.Lower L, int rw, int t, int out, int r, int mode, bool unitsOnly) {
    let done = ref L.newBlock();
    var other = -1;
    for vr in L.c.ty.enumVariants(t) {
        let shape = cserde.variantShape(L.c, vr);
        if cserde.variantAttrs(L.c, vr).other { other = vr; }
        if unitsOnly && shape != cserde.V_UNIT { continue; }
        let yes = ref L.newBlock();
        keyMatch(ref L, rw, r, cserde.variantKey(L.c, t, vr), cserde.variantAttrs(L.c, vr).aliases, yes);
        let cont = L.fs.b;
        ref L.setBlock(yes);
        if unitsOnly {
            let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[vr]);
            ref L.store(out, iv);
        } else {
            deOk(ref L, callVariant(ref L, rw, vr, mode, out, r));
        }
        ref L.jump(done);
        ref L.setBlock(cont);
    }
    if other >= 0 {
        if unitsOnly {
            let iv = ref L.iconst(ir.I32, L.c.ty.vIndex[other]);
            ref L.store(out, iv);
        } else {
            deOk(ref L, callVariant(ref L, rw, other, mode, out, r));
        }
        ref L.jump(done);
    } else {
        rw1(ref L, rw, "badTag", r, ref L.strLit(L.c.typeStr(t)));
        retFalse(ref L);
    }
    ref L.setBlock(done);
}

// deExternal reads "Name" (a variant without data) or {"Name": data}.
fn deExternal(ref lower.Lower L, int rw, int t, int out, int r) {
    var units = 0;
    var datas = 0;
    for vr in L.c.ty.enumVariants(t) {
        if cserde.variantShape(L.c, vr) == cserde.V_UNIT { units += 1; } else { datas += 1; }
    }
    let objB = ref L.newBlock();
    if units > 0 {
        let strB = ref L.newBlock();
        let kind = rw0(ref L, rw, "peekKind", r);
        let isStr = lstmt.icmp(ref L, ir.PRED_EQ, kind, ref L.i64(4));
        ref L.branch(isStr, strB, objB);
        ref L.setBlock(strB);
        deOk(ref L, rw0(ref L, rw, "readTag", r));
        let done1 = ref L.newBlock();
        deByTag(ref L, rw, t, out, r, cserde.E_EXTERNAL, true);
        ref L.jump(done1);
        ref L.setBlock(objB);
        deExternalObj(ref L, rw, t, out, r);
        ref L.jump(done1);
        ref L.setBlock(done1);
        return;
    }
    ref L.jump(objB);
    ref L.setBlock(objB);
    deExternalObj(ref L, rw, t, out, r);
}

fn deExternalObj(ref lower.Lower L, int rw, int t, int out, int r) {
    deOk(ref L, rw0(ref L, rw, "beginObject", r));
    let has = rw0(ref L, rw, "nextKey", r);
    let bad = ref L.newBlock();
    let good = ref L.newBlock();
    ref L.branch(has, good, bad);
    ref L.setBlock(bad);
    rw1(ref L, rw, "mismatched", r, ref L.strLit("expected an object with one member, the variant of {L.c.typeStr(t)}"));
    retFalse(ref L);
    ref L.setBlock(good);
    deByTag(ref L, rw, t, out, r, cserde.E_EXTERNAL, false);
    let more = rw0(ref L, rw, "nextKey", r);
    let bad2 = ref L.newBlock();
    let good2 = ref L.newBlock();
    ref L.branch(more, bad2, good2);
    ref L.setBlock(bad2);
    rw1(ref L, rw, "mismatched", r, ref L.strLit("expected one member, the variant of {L.c.typeStr(t)}"));
    retFalse(ref L);
    ref L.setBlock(good2);
    deOk(ref L, rw0(ref L, rw, "ok", r));
}

// deUntagged tries each variant in order, going back to where the value
// started after each that doesn't fit.
fn deUntagged(ref lower.Lower L, int rw, int t, int out, int r) {
    let m = rw0(ref L, rw, "mark", r);
    let done = ref L.newBlock();
    let s = ref L.sizeOf(t);
    for vr in L.c.ty.enumVariants(t) {
        let ok = callVariant(ref L, rw, vr, cserde.E_UNTAGGED, out, r);
        let no = ref L.newBlock();
        ref L.branch(ok, done, no);
        ref L.setBlock(no);
        lexpr.dropAt(ref L, out, t);
        ref L.memzero(out, s);
        rw1(ref L, rw, "reset", r, m);
    }
    rw1(ref L, rw, "mismatched", r, ref L.strLit("no variant of {L.c.typeStr(t)} fits"));
    retFalse(ref L);
    ref L.setBlock(done);
}
