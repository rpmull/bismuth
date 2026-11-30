// lvirt: virtual methods and struct inheritance (a port of
// lower_virtual.go). A struct with virtual methods keeps its vtable's
// address at offset 0; a vtable holds its base's vtable at +0, the exact
// drop glue at +8 and one function per slot from +16. Calls are direct
// when every struct that can be behind the receiver uses the same method,
// compare vtables when few structs can be there, and go through the
// vtable otherwise.

import ast;
import types;
import checker;
import mir.ir;
import lower;
import lexpr;
import lcall;
import lstmt;
import lunwind;

const VT_PARENT = 0;
const VT_DROP = 8;
const VT_SLOTS = 16;
const MAX_GUARDED = 6;

// recvVal lowers the receiver of a call of fi.
fn recvVal(ref lower.Lower L, int fi, int recv, view List<int> via) : int {
    if via.len() == 0 { return lcall.byValueArg(ref L, recv, L.c.tr.c[L.c.fiDecl[fi]], L.c.fiSelf[fi]); }
    var cur = lexpr.placePtr(ref L, recv);
    for vf in via {
        let r = lcall.callFiVals(ref L, vf, lcall.one1(lexpr.recvFromPtr(ref L, vf, cur)));
        if L.c.tr.s[L.c.fiDecl[vf]] == "deref" { cur = r.v; } else { cur = lexpr.placeOfLval(ref L, r, L.c.fiRet[vf]); }
    }
    lexpr.recvFromPtr(ref L, fi, cur)
}

// methodCallV calls fi with receiver recv, through the vtable when fi is
// the virtual method in slot of static receiver type st and some struct
// that can be behind the receiver replaces it. call is -1 for none.
fn methodCallV(ref lower.Lower L, int fi, int recv, int call, view List<int> via, int slot, int st) : lower.Lval {
    if slot < 0 || st < 0 { return lcall.methodCall(ref L, fi, recv, call, via); }
    let target = devirt(ref L, st, slot);
    if target >= 0 { return lcall.methodCall(ref L, target, recv, call, via); }
    lstmt.argsBegin(ref L);
    let rv = recvVal(ref L, fi, recv, via);
    var vals = List<int>();
    ref vals.push(rv);
    if call >= 0 {
        for v in lcall.callArgVals(ref L, call, false) { ref vals.push(v); }
    }
    lstmt.argsEnd(ref L);
    let ret = L.c.fiRet[fi];
    let ts = dispatchTargets(ref L, st, slot);
    if ts.len() > 0 && ret != types.K_NEVER { return guardedCall(ref L, fi, vals, ts); }
    let vt = ref L.load(ir.PTR, rv);
    let sp = ref L.ptrAdd(vt, VT_SLOTS + 8 * L.c.ty.slIndex[slot]);
    let fp = ref L.load(ir.PTR, sp);
    let sh = ref L.fiSig(fi);
    var args = List<int>();
    ref args.push(fp);
    var sret = -1;
    if sh.sret {
        sret = ref L.allocaT(ret);
        ref args.push(sret);
    }
    for v in vals { ref args.push(v); }
    let v = ref L.emit(ir.OP_CALLIND, sh.ret, args);
    ref L.setSig(v, lcall.irSigOf(sh));
    lunwind.after(ref L, v, sret, ret);
    if ret == types.K_NEVER {
        ref L.unreachable();
        return lcall.none();
    }
    if sret >= 0 { return lcall.owned(sret); }
    if sh.ret == ir.VOID { return lcall.none(); }
    lcall.scal(v)
}

// devirt returns the one method every struct that can be behind a
// receiver of static type st uses for slot (-1 when they differ).
fn devirt(ref lower.Lower L, int st, int slot) : int {
    var one = -1;
    var same = true;
    var stack = List<int>();
    ref stack.push(st);
    while stack.len() > 0 {
        let s = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        ref L.c.resolveVirtuals(s);
        let si = L.c.ty.info[s];
        let idx = L.c.ty.slIndex[slot];
        if !L.c.ty.sAbstract[si] && idx < L.c.ty.sImpls[si].len() {
            let im = L.c.ty.sImpls[si][idx];
            if one < 0 {
                one = im;
            } else if L.c.ty.viFn[im] != L.c.ty.viFn[one] || L.c.ty.viOwner[im] != L.c.ty.viOwner[one] {
                same = false;
            }
        }
        let subs = L.c.ty.sSubs[si];
        var i = subs.len() - 1;
        while i >= 0 {
            ref stack.push(subs[i]);
            i -= 1;
        }
    }
    if one < 0 || !same || L.c.tr.b[L.c.ty.viFn[one]] < 0 { return -1; }
    implInst(ref L, one)
}

// dispatchTargets lists the structs that can be behind a receiver of
// static type st, deepest first, as struct, method pairs (empty when
// there are too many, or too few, to compare).
fn dispatchTargets(ref lower.Lower L, int st, int slot) : List<int> {
    var all = List<int>();
    var depth = List<int>();
    walkFamily(ref L, st, 0, ref all, ref depth);
    var ts = List<int>();
    if all.len() < 2 || all.len() > MAX_GUARDED { return ts; }
    // stable sort by depth, deepest first
    var i = 1;
    while i < all.len() {
        let s = all[i];
        let d = depth[i];
        var j = i - 1;
        while j >= 0 && depth[j] < d {
            all[j + 1] = all[j];
            depth[j + 1] = depth[j];
            j -= 1;
        }
        all[j + 1] = s;
        depth[j + 1] = d;
        i += 1;
    }
    for s in all {
        let im = L.c.ty.sImpls[L.c.ty.info[s]][L.c.ty.slIndex[slot]];
        if im < 0 || L.c.tr.b[L.c.ty.viFn[im]] < 0 { return List<int>(); }
        ref ts.push(s);
        ref ts.push(implInst(ref L, im));
    }
    ts
}

fn walkFamily(ref lower.Lower L, int s, int d, ref List<int> all, ref List<int> depth) {
    ref L.c.resolveVirtuals(s);
    let si = L.c.ty.info[s];
    if !L.c.ty.sAbstract[si] {
        ref all.push(s);
        ref depth.push(d);
    }
    for sub in L.c.ty.sSubs[si].clone() { walkFamily(ref L, sub, d + 1, ref all, ref depth); }
}

// guardedCall calls the method of the struct behind the receiver directly,
// comparing its vtable with each struct's in turn. No struct is left
// unguarded: the optimizer folds the tests against vtables nothing makes
// (inline.foldUnmadeVtables) and the last test against the Unreachable
// that ends the chain, so a struct the program never makes is not called,
// and its method (with what it calls) is left out.
fn guardedCall(ref lower.Lower L, int fi, view List<int> vals, view List<int> ts) : lower.Lval {
    let sh = ref L.fiSig(fi);
    var sret = -1;
    var res = -1;
    if sh.sret {
        sret = ref L.allocaT(L.c.fiRet[fi]);
    } else if sh.ret != ir.VOID {
        res = ref L.alloca(ir.size(sh.ret), ir.size(sh.ret));
    }
    let vt = ref L.load(ir.PTR, vals[0]);
    let join = ref L.newBlock();
    let n = ts.len() / 2;
    var i = 0;
    while i < n {
        let tst = ts[2 * i];
        let tfi = ts[2 * i + 1];
        let yes = ref L.newBlock();
        let next = ref L.newBlock();
        let va = vtableAddr(ref L, tst);
        let c = lstmt.icmp(ref L, ir.PRED_EQ, vt, va);
        ref L.branch(c, yes, next);
        ref L.setBlock(yes);
        guardedCallOne(ref L, tfi, sh, sret, res, vals);
        ref L.jump(join);
        ref L.setBlock(next);
        i += 1;
    }
    // every struct that can be behind the receiver was tested
    ref L.unreachable();
    ref L.setBlock(join);
    if sret >= 0 { return lcall.owned(sret); }
    if res >= 0 { return lcall.scal(ref L.load(sh.ret, res)); }
    lcall.none()
}

fn guardedCallOne(ref lower.Lower L, int fi, view lower.SigShape sh, int sret, int res, view List<int> vals) {
    var args = List<int>();
    if sret >= 0 { ref args.push(sret); }
    for v in vals { ref args.push(v); }
    let v = ref L.emit(ir.OP_CALL, sh.ret, args);
    let name = ref L.fnName(fi);
    ref L.setSym(v, name);
    ref L.setSig(v, lcall.irSigOf(sh));
    if res >= 0 { ref L.store(res, v); }
    lunwind.after(ref L, v, -1, -1);
}

// implInst is the function instance of a vtable entry.
fn implInst(ref lower.Lower L, int im) : int {
    let fd = L.c.ty.viFn[im];
    let fi = ref L.c.instFn(fd, ref L.c.newEnv(), L.c.ty.viOwner[im], fd);
    ref L.c.drain();
    fi
}

// vtableName returns the symbol of st's vtable, emitting it the first time.
fn vtableName(ref lower.Lower L, int st) : str {
    let have = L.vtables.get(st);
    if have >= 0 { return L.vtNames[have]; }
    ref L.c.resolveVirtuals(st);
    let name = ref L.unique(".vt.{L.c.typeStr(st)}");
    ref L.vtables.put(st, L.vtNames.len());
    ref L.vtNames.push(name);
    let si = L.c.ty.info[st];
    let size = VT_SLOTS + 8 * L.c.ty.sSlots[si].len();
    var g = ir.newGlobal(name, size, 8);
    g.readOnly = true;
    g.hasData = true;
    var i = 0;
    while i < size {
        ref g.data.push(0);
        i += 1;
    }
    let gi = ref L.m.addGlobal(g);
    let base = L.c.ty.sBase[si];
    if base >= 0 {
        let bn = vtableName(ref L, base);
        addReloc(ref L, gi, VT_PARENT, bn);
    }
    if ref L.c.familyNeedsDrop(L.c.ty.root(st)) {
        let gf = lcall.glueFunc(ref L, "dropx", st);
        addReloc(ref L, gi, VT_DROP, L.m.funcs[gf].name);
    }
    i = 0;
    let impls = L.c.ty.sImpls[si];
    while i < impls.len() {
        let im = impls[i];
        if im >= 0 {
            let fi = implInst(ref L, im);
            let fname = ref L.fnName(fi);
            addReloc(ref L, gi, VT_SLOTS + 8 * i, fname);
        }
        i += 1;
    }
    name
}

fn addReloc(ref lower.Lower L, int gi, int off, str sym) {
    ref L.m.globals[gi].relOff.push(off);
    ref L.m.globals[gi].relSym.push(sym);
    ref L.m.globals[gi].relAddend.push(0);
}

// vtableAddr is the address of st's vtable.
fn vtableAddr(ref lower.Lower L, int st) : int {
    let n = vtableName(ref L, st);
    ref L.globalAddr(n)
}

// setVtable makes the struct at p a value of exactly type t, when t has
// virtual methods.
fn setVtable(ref lower.Lower L, int p, int t) {
    if L.c.ty.kind[t] == types.T_STRUCT && L.c.ty.sPoly[L.c.ty.info[t]] {
        let va = vtableAddr(ref L, t);
        ref L.store(p, va);
    }
}

// markLive sets the live byte (see types.sLive) of the struct of type t
// just made at p.
fn markLive(ref lower.Lower L, int p, int t) {
    if L.c.ty.kind[t] != types.T_STRUCT { return; }
    ref L.sizeOf(t);
    let lo = L.c.ty.sLive[L.c.ty.info[t]];
    if lo < 0 { return; }
    let q = ref L.ptrAdd(p, lo);
    let one = ref L.iconst(ir.I8, 1);
    ref L.store(q, one);
}

// isLive tests whether the struct of type t at p holds a value rather than
// having been moved out (moves zero their source): by its live byte, its
// vtable pointer, or else (for a struct marked @zeroIsEmpty or packed) by
// any byte being set.
fn isLive(ref lower.Lower L, int t, int p) : int {
    let s = ref L.sizeOf(t);
    let si = L.c.ty.info[t];
    let lo = L.c.ty.sLive[si];
    if lo >= 0 {
        let q = ref L.ptrAdd(p, lo);
        let b = ref L.load(ir.I8, q);
        let z = ref L.iconst(ir.I8, 0);
        return lstmt.icmp(ref L, ir.PRED_NE, b, z);
    }
    if L.c.ty.sPoly[si] {
        let vt = ref L.load(ir.PTR, p);
        let z = ref L.iconst(ir.PTR, 0);
        return lstmt.icmp(ref L, ir.PRED_NE, vt, z);
    }
    let z = lcall.isZeroMem(ref L, p, s);
    ref L.emit1(ir.OP_NOT, ir.I1, z)
}

// genDropVirtual drops the struct at p, whose exact type is st or a struct
// extending it, through its vtable.
fn genDropVirtual(ref lower.Lower L, int st, int p) {
    let vt = ref L.load(ir.PTR, p);
    let z = ref L.iconst(ir.PTR, 0);
    let c = lstmt.icmp(ref L, ir.PRED_NE, vt, z);
    let j = lcall.ifBegin(ref L, c);
    let dp = ref L.ptrAdd(vt, VT_DROP);
    let fp = ref L.load(ir.PTR, dp);
    let v = ref L.emit2(ir.OP_CALLIND, ir.VOID, fp, p);
    ref L.setSig(v, ir.newSig(lcall.one1(ir.PTR), ir.VOID));
    lcall.ifEnd(ref L, j);
}

// genDropExact drops a struct of exactly type v: each level's drop hook,
// the most derived first, then every field.
fn genDropExact(ref lower.Lower L, int v, int p) {
    var x = v;
    while x >= 0 {
        let xi = L.c.ty.info[x];
        let hook = L.c.ty.sDropHook[xi];
        if hook >= 0 {
            let live = isLive(ref L, v, p);
            let j = lcall.ifBegin(ref L, live);
            lcall.callFiVals(ref L, hook, lcall.one1(p));
            lcall.ifEnd(ref L, j);
        }
        x = L.c.ty.sBase[xi];
    }
    let fList1 = L.c.ty.sFields[L.c.ty.info[v]];
    for f in fList1 {
        let off = ref L.fieldOffset(v, f);
        let q = ref L.ptrAdd(p, off);
        lexpr.dropAt(ref L, q, L.c.ty.fType[f]);
    }
}

// genRequiredStub fills the body of a required virtual method (one written
// without a body): reaching it is a bug.
fn genRequiredStub(ref lower.Lower L, int fi, str name) {
    let sh = ref L.fiSig(fi);
    let f = lstmt.newFn(ref L, name, sh);
    L.m.funcs[f].noReturn = false;
    ref L.fnIR.put(fi, f);
    var fs = lower.newLfn(f, L.m.funcs[f].entry(), L.m.funcs[f].paramValues.len());
    fs.inst = fi;
    ref L.enterFn(fs);
    lstmt.pushFrame(ref L, lower.FR_FN);
    let s = L.c.typeStr(L.c.fiSelf[fi]);
    lexpr.panicMsg(ref L, "{s}.{L.c.tr.s[L.c.fiDecl[fi]]} is required and was called on a {s}, which has no body for it");
    lstmt.popFrame(ref L);
    ref L.finishFunc();
    ref L.leaveFn();
}

// isA tests whether the vtable vt is target's or that of a struct
// extending it.
fn isA(ref lower.Lower L, int vt, int target) : int {
    let want = vtableAddr(ref L, target);
    if L.c.ty.sSubs[L.c.ty.info[target]].len() == 0 { return lstmt.icmp(ref L, ir.PRED_EQ, vt, want); }
    // walk up the bases: vt, its base's, ... until target's or the root's
    let res = ref L.alloca(1, 1);
    let f0 = ref L.iconst(ir.I1, 0);
    ref L.store(res, f0);
    let cur = ref L.alloca(8, 8);
    ref L.store(cur, vt);
    let head = ref L.newBlock();
    let body = ref L.newBlock();
    let hit = ref L.newBlock();
    let done = ref L.newBlock();
    ref L.jump(head);
    ref L.setBlock(head);
    let c = ref L.load(ir.PTR, cur);
    let z = ref L.iconst(ir.PTR, 0);
    let isNull = lstmt.icmp(ref L, ir.PRED_EQ, c, z);
    ref L.branch(isNull, done, body);
    ref L.setBlock(body);
    let next = ref L.newBlock();
    let eq = lstmt.icmp(ref L, ir.PRED_EQ, c, want);
    ref L.branch(eq, hit, next);
    ref L.setBlock(next);
    let pp = ref L.ptrAdd(c, VT_PARENT);
    let parent = ref L.load(ir.PTR, pp);
    ref L.store(cur, parent);
    ref L.jump(head);
    ref L.setBlock(hit);
    let t1 = ref L.iconst(ir.I1, 1);
    ref L.store(res, t1);
    ref L.jump(done);
    ref L.setBlock(done);
    ref L.load(ir.I1, res)
}

// typeTestExpr lowers `x is T` and `x as T`.
fn typeTestExpr(ref lower.Lower L, int v) : lower.Lval {
    let p = lexpr.placePtr(ref L, L.c.tr.a[v]);
    let target = L.c.nRef[v];
    if !L.c.hasFlag(v, checker.NF_HANDLE) {
        // a struct value or place: its vtable is at offset 0
        let vt = ref L.load(ir.PTR, p);
        return lcall.scal(isA(ref L, vt, target));
    }
    // a Shared handle: one word, the box's address; the value follows the
    // box's counts word
    let box = ref L.load(ir.PTR, p);
    let res = ref L.alloca(8, 8);
    let z = ref L.iconst(ir.PTR, 0);
    ref L.store(res, z);
    var j0 = -1;
    if L.c.hasFlag(v, checker.NF_NULL) {
        let z2 = ref L.iconst(ir.PTR, 0);
        let nn = lstmt.icmp(ref L, ir.PRED_NE, box, z2);
        j0 = lcall.ifBegin(ref L, nn);
    }
    var st = L.c.tyOf(L.c.tr.a[v]);
    if L.c.ty.kind[st] == types.T_NULLABLE { st = L.c.ty.elem[st]; }
    let inner = L.c.ty.listAt(st, 0);
    let vp = ref L.ptrAdd(box, types.alignUp(8, ref L.alignOf(inner)));
    let vt = ref L.load(ir.PTR, vp);
    let ok = isA(ref L, vt, target);
    let j = lcall.ifBegin(ref L, ok);
    ref L.store(res, box);
    lcall.ifEnd(ref L, j);
    if j0 >= 0 { lcall.ifEnd(ref L, j0); }
    if L.c.tr.c[v] != 1 {
        let r = ref L.load(ir.PTR, res);
        let z3 = ref L.iconst(ir.PTR, 0);
        return lcall.scal(lstmt.icmp(ref L, ir.PRED_NE, r, z3));
    }
    lower.lv(res, true, false)
}

// sharedValueOff is the offset of the value in a Shared box.
fn sharedValueOff() : int { 8 }
