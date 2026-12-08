// ctask: shared writes from tasks (a port of tasksafety.go).
//
// A spawned task and the iterations of a parallel for run at the same time
// as other code. An Shared handle given to them shares one object, so two
// tasks writing it race. checkTaskSharing rejects a task when a Shared<T>
// (or Weak<T>) is reachable from what the task is given and the task's code
// (transitively) writes into a T held by a smart-pointer handle, or calls
// a function value it was given. See tasksafety.go for the full rules.

import ast;
import util;
import types;
import checker;
import cvirt;

const FN_VALUE_KEY = "\x00fn";

// Writes collects shared writes (type, position, function name), the first
// call of a function value and the functions called.
struct Writes {
    List<int> wt;
    // the path written inside the object (fields and [] joined by '.',
    // "": all of it), for the checks of views into Shared objects (#785)
    List<str> wf;
    // for a whole object passed on by ref (a ref method called through a
    // handle, a Shared<T> passed as a ref T): the call and the parameter
    // (-1: self), whose changes say which of it may change; -1 else
    List<int> wcall;
    List<int> wslot;
    List<int> wpos;
    List<str> wfn;
    int unknown;
    str unknownFn;
    List<int> callees;
    // calls of the scanned function's own function-typed parameters (the
    // parameter's index), which run what its callers pass
    List<int> paramCalls;
    List<int> paramCallPos;
    // every read of a function-typed parameter (the parameter's index)
    List<int> paramUses;
    // function values passed to functions: the callee, the parameter's
    // index and the argument
    List<int> fwdFi;
    List<int> fwdIdx;
    List<int> fwdArg;
}

fn newWrites() : Writes {
    Writes { wt: List<int>(), wf: List<str>(), wcall: List<int>(), wslot: List<int>(), wpos: List<int>(), wfn: List<str>(), unknown: -1, unknownFn: "", callees: List<int>(),
        paramCalls: List<int>(), paramCallPos: List<int>(), paramUses: List<int>(), fwdFi: List<int>(), fwdIdx: List<int>(), fwdArg: List<int>() }
}

// directWrites scans one body for writes through smart pointers, calls of
// function values and the functions it calls.
fn directWrites(ref checker.Checker c, int body, str fname, int fi) : Writes {
    var w = newWrites();
    var seenFi = util.IntMap.new();
    var stack = List<int>();
    ref stack.push(body);
    while stack.len() > 0 {
        let n = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        if n < 0 { continue; }
        scanNode(ref c, n, fname, fi, ref w, ref seenFi);
        // a function core.fnAddr hands to C runs on threads of its own (the
        // runtime's workers), not as code the task calls
        if isFnAddr(c, n) { continue; }
        let vs = checker.valueSlots(c.tr.kind[n]);
        if vs & 16 == 0 { ref stack.push(c.tr.e.get(n)); }
        if vs & 8 == 0 { ref stack.push(c.tr.d.get(n)); }
        if vs & 4 == 0 { ref stack.push(c.tr.c[n]); }
        if vs & 2 == 0 { ref stack.push(c.tr.b[n]); }
        if vs & 1 == 0 { ref stack.push(c.tr.a[n]); }
        var i = c.tr.count2(n) - 1;
        while i >= 0 {
            ref stack.push(c.tr.kid2(n, i));
            i -= 1;
        }
        i = c.tr.count(n) - 1;
        while i >= 0 {
            ref stack.push(c.tr.kid(n, i));
            i -= 1;
        }
    }
    w
}

fn addWrite(ref Writes w, int t, str field, int pos, str fname) { addWriteBy(ref w, t, field, -1, -1, pos, fname); }

fn addWriteBy(ref Writes w, int t, str field, int call, int slot, int pos, str fname) {
    ref w.wt.push(t);
    ref w.wf.push(field);
    ref w.wcall.push(call);
    ref w.wslot.push(slot);
    ref w.wpos.push(pos);
    ref w.wfn.push(fname);
}

fn place(ref checker.Checker c, ref Writes w, int e, int pos, str fname) {
    let f = sharedPlaceNode(c, e);
    if f >= 0 { addWrite(ref w, derefElem(c, c.nInst2.get(f)), subPath(c, e, f), pos, fname); }
}

// refPlace notes a place passed by ref: a Shared<T> place passed as a
// ref T writes the object it points to (#775).
fn refPlace(ref checker.Checker c, ref Writes w, int e, int call, int slot, str fname) {
    let hd = c.viewDeref.get(e);
    let ht = hd >= 0 ? derefElem(c, hd) : -1;
    if ht >= 0 {
        addWriteBy(ref w, ht, "", call, slot, e, fname);
    } else {
        place(ref c, ref w, e, e, fname);
    }
}

fn addCallee(ref Writes w, ref util.IntMap seen, int fi) {
    if fi >= 0 && seen.get(fi) < 0 {
        ref seen.put(fi, 1);
        ref w.callees.push(fi);
    }
}

// paramIndex is the index of the parameter of fi that name node x reads,
// or -1.
fn paramIndex(view checker.Checker c, int fi, int x) : int {
    if fi < 0 || x < 0 || c.tr.kind[x] != ast.N_NAME || x >= c.nSym.len() { return -1; }
    let s = c.nSym[x];
    if s < 0 { return -1; }
    var i = 0;
    while i < c.fiParams[fi].len() {
        if c.fiParams[fi][i] == s { return i; }
        i += 1;
    }
    -1
}

fn isFnAddr(view checker.Checker c, int n) : bool {
    if c.tr.kind[n] != ast.N_CALL { return false; }
    let f = c.tr.a[n];
    if f < 0 || c.tr.kind[f] != ast.N_FIELD || c.tr.s[f] != "fnAddr" { return false; }
    let x = c.tr.a[f];
    x >= 0 && c.tr.kind[x] == ast.N_NAME && c.tr.s[x] == "core"
}

fn scanNode(ref checker.Checker c, int n, str fname, int fi, ref Writes w, ref util.IntMap seenFi) {
    if n >= c.nT.len() { return; }
    let k = c.tr.kind[n];
    if k == ast.N_NAME {
        let pi = paramIndex(c, fi, n);
        if pi >= 0 { ref w.paramUses.push(pi); }
    }
    if k == ast.N_ASSIGN {
        place(ref c, ref w, c.tr.b[n], n, fname);
    } else if k == ast.N_CALL {
        let modes = c.l2(n);
        let finals = c.l1(n);
        var i = 0;
        while i < c.tr.count(n) {
            let a = c.tr.kid(n, i);
            var ax = a;
            if c.tr.kind[ax] == ast.N_NAMEDARG { ax = c.tr.a[ax]; }
            if c.tr.kind[ax] == ast.N_REF {
                refPlace(ref c, ref w, c.tr.a[ax], n, i, fname);
            } else if i < modes.len() && modes[i] == ast.M_REF && i < finals.len() && finals[i] >= 0 {
                refPlace(ref c, ref w, finals[i], n, i, fname);
            }
            i += 1;
        }
        if c.tr.f[n] == 1 && c.nKind[n] == checker.CK_METHOD {
            var done = false;
            let via = c.l3(n);
            var j = via.len() - 1;
            while j >= 0 && !done {
                let t = derefElem(c, via[j]);
                if t >= 0 {
                    addWriteBy(ref w, t, "", n, -1, n, fname);
                    done = true;
                }
                j -= 1;
            }
            if !done && c.nRecv.get(n) >= 0 { place(ref c, ref w, c.nRecv.get(n), n, fname); }
        }
        if c.nKind[n] == checker.CK_CLOSURE {
            // a parameter's function runs what the callers pass: lambdas
            // they wrote are scanned with them (#338)
            let pi = paramIndex(c, fi, c.nRef3.get(n));
            if pi >= 0 {
                ref w.paramCalls.push(pi);
                ref w.paramCallPos.push(n);
            } else if w.unknown < 0 {
                w.unknown = n;
            }
        }
        let callee = c.nInst[n];
        if callee >= 0 && c.nKind[n] != checker.CK_CLOSURE {
            let finals = c.l1(n);
            var ai = 0;
            while ai < finals.len() && ai < c.fiParams[callee].len() {
                let a = finals[ai];
                if a >= 0 && c.finalType(a) >= 0 && c.ty.kind[c.finalType(a)] == types.T_FUNC {
                    ref w.fwdFi.push(callee);
                    ref w.fwdIdx.push(ai);
                    ref w.fwdArg.push(a);
                }
                ai += 1;
            }
        }
        let f = c.tr.a[n];
        if f >= 0 && c.tr.kind[f] == ast.N_FIELD {
            let x = c.tr.a[f];
            if c.tr.kind[x] == ast.N_NAME && c.tr.s[x] == "mem" && c.tr.s[f] == "take" && c.tr.count(n) > 0 {
                var a0 = c.tr.kid(n, 0);
                if c.tr.kind[a0] == ast.N_NAMEDARG || c.tr.kind[a0] == ast.N_REF { a0 = c.tr.a[a0]; }
                place(ref c, ref w, a0, n, fname);
            }
        }
        for fi in c.l3(n) { addCallee(ref w, ref seenFi, fi); }
    } else if (k == ast.N_FORIN || k == ast.N_FORRANGE) && c.tr.f[n] & ast.FOR_REF != 0 {
        if k == ast.N_FORIN { place(ref c, ref w, c.tr.a[n], c.tr.a[n], fname); }
        var i = 0;
        while i < c.tr.count(n) {
            let it = c.tr.kid(n, i);
            if c.tr.a[it] >= 0 { place(ref c, ref w, c.tr.a[it], c.tr.a[it], fname); }
            i += 1;
        }
    }
    if k == ast.N_FORIN || k == ast.N_FORRANGE {
        for fi in c.l3(n) { addCallee(ref w, ref seenFi, fi); }
    }
    // every function the node refers to may run
    addCallee(ref w, ref seenFi, c.nInst[n]);
    addCallee(ref w, ref seenFi, c.nInst2.get(n));
}

// derefElem is T for a smart-pointer deref method returning *T (-1 else).
fn derefElem(view checker.Checker c, int fi) : int {
    if fi < 0 || c.fiDecl[fi] < 0 || c.tr.s[c.fiDecl[fi]] != "deref" { return -1; }
    let r = c.fiRet[fi];
    if c.ty.kind[r] == types.T_PTR { return c.ty.elem[r]; }
    -1
}

// sharedPlaceType is the type of the object a write to place e lands in
// when that object is held by a smart pointer (the innermost deref on the
// path), or -1.
fn sharedPlaceType(view checker.Checker c, int e0) : int {
    let f = sharedPlaceNode(c, e0);
    if f >= 0 { derefElem(c, c.nInst2.get(f)) } else { -1 }
}

// subPath spells the path from field access f (a step of place e's path)
// down to e: field names and [] for an index, joined by '.'.
fn subPath(view checker.Checker c, int e0, int f) : str {
    var parts = List<str>();
    var e = e0;
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_FIELD { ref parts.push(c.tr.s[e]); } else if k == ast.N_INDEX { ref parts.push("[]"); }
        if e == f { break; }
        e = c.tr.a[e];
    }
    var sb = StrBuf.new();
    var i = parts.len() - 1;
    while i >= 0 {
        ref sb.write(parts[i]);
        if i > 0 { ref sb.write("."); }
        i -= 1;
    }
    sb.str()
}

// sharedPlaceNode is the field access through the innermost deref on
// place e's path (h.items in h.items[0]), or -1.
fn sharedPlaceNode(view checker.Checker c, int e0) : int {
    var e = e0;
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_PAREN || k == ast.N_REF || k == ast.N_INDEX || k == ast.N_UNWRAP {
            e = c.tr.a[e];
        } else if k == ast.N_FIELD {
            if derefElem(c, c.nInst2.get(e)) >= 0 { return e; }
            e = c.tr.a[e];
        } else {
            return -1;
        }
    }
    -1
}

// taskWrites is the union of the direct writes of every function reachable
// from the roots (and of the given bodies).
fn taskWrites(ref checker.Checker c, view List<int> bodies, view List<str> names, view List<int> roots) : Writes {
    var out = newWrites();
    var seen = util.IntMap.new();
    var queue = List<int>();
    for r in roots { ref queue.push(r); }
    var i = 0;
    var all = List<Writes>();
    var allFi = List<int>();
    var allName = List<str>();
    while i < bodies.len() {
        let w = directWrites(ref c, bodies[i], names[i], -1);
        take(ref out, w, names[i], ref queue);
        ref all.push(w);
        ref allFi.push(-1);
        ref allName.push(names[i]);
        i += 1;
    }
    var qi = 0;
    while qi < queue.len() {
        let fi = queue[qi];
        qi += 1;
        if seen.get(fi) >= 0 || c.fiBody[fi] < 0 { continue; }
        ref seen.put(fi, 1);
        let name = c.tr.s[c.fiDecl[fi]];
        let w = directWrites(ref c, c.fiBody[fi], name, fi);
        take(ref out, w, name, ref queue);
        ref all.push(w);
        ref allFi.push(fi);
        ref allName.push(name);
    }
    // a roots' own parameter that it calls was given to the task
    var memo = util.StrMap.new();
    var k = 0;
    while k < all.len() && out.unknown < 0 {
        let w = all[k];
        var j = 0;
        while j < w.paramCalls.len() && out.unknown < 0 {
            if isRoot(roots, allFi[k]) {
                out.unknown = w.paramCallPos[j];
                out.unknownFn = allName[k];
            }
            j += 1;
        }
        // a function value other than a lambda written here, or this
        // function's own parameter, passed where the callee calls it
        j = 0;
        while j < w.fwdFi.len() && out.unknown < 0 {
            let a = w.fwdArg[j];
            let known = c.tr.kind[a] == ast.N_LAMBDA || paramIndex(c, allFi[k], a) >= 0;
            if !known && callsParam(ref c, w.fwdFi[j], w.fwdIdx[j], ref memo, 0) {
                out.unknown = a;
                out.unknownFn = allName[k];
            }
            j += 1;
        }
        k += 1;
    }
    out
}

fn isRoot(view List<int> roots, int fi) : bool {
    for r in roots {
        if r == fi { return true; }
    }
    false
}

// callsParam reports whether fi calls its parameter pi, itself or by
// passing it on to a function that does.
fn callsParam(ref checker.Checker c, int fi, int pi, ref util.StrMap memo, int depth) : bool {
    if fi < 0 || c.fiBody[fi] < 0 { return true; }
    let key = "{fi}:{pi}";
    let got = memo.get(key);
    if got >= 0 { return got == 1; }
    // assume no while the answer is being worked out (recursion)
    ref memo.put(key, 0);
    if depth > 64 {
        ref memo.put(key, 1);
        return true;
    }
    let w = directWrites(ref c, c.fiBody[fi], c.tr.s[c.fiDecl[fi]], fi);
    var r = false;
    for p in w.paramCalls {
        if p == pi { r = true; }
    }
    // a parameter read other than to call it or pass it on (stored, say,
    // as startThread stores its function) may be called by anything
    var uses = 0;
    for p in w.paramUses {
        if p == pi { uses += 1; }
    }
    var accounted = 0;
    for p in w.paramCalls {
        if p == pi { accounted += 1; }
    }
    var j = 0;
    while j < w.fwdFi.len() {
        if paramIndex(c, fi, w.fwdArg[j]) == pi { accounted += 1; }
        j += 1;
    }
    if uses > accounted { r = true; }
    j = 0;
    while !r && j < w.fwdFi.len() {
        if paramIndex(c, fi, w.fwdArg[j]) == pi && callsParam(ref c, w.fwdFi[j], w.fwdIdx[j], ref memo, depth + 1) { r = true; }
        j += 1;
    }
    ref memo.put(key, r ? 1 : 0);
    r
}

fn take(ref Writes out, view Writes w, str name, ref List<int> queue) {
    var i = 0;
    while i < w.wt.len() {
        addWriteBy(ref out, w.wt[i], w.wf[i], w.wcall[i], w.wslot[i], w.wpos[i], w.wfn[i]);
        i += 1;
    }
    if w.unknown >= 0 && out.unknown < 0 {
        out.unknown = w.unknown;
        out.unknownFn = name;
    }
    for fi in w.callees { ref queue.push(fi); }
}

// rcTargets adds to set every T for which a Shared<T> or Weak<T> is
// reachable from a value of type t (and FN_VALUE_KEY for a function value).
fn rcTargets(ref checker.Checker c, int t, ref util.StrMap set, ref List<int> setTypes, ref util.IntMap seen) {
    if t < 0 || seen.get(t) >= 0 { return; }
    ref seen.put(t, 1);
    let k = c.ty.kind[t];
    if k == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        let m = c.ty.sMod[si];
        if d >= 0 && m >= 0 && c.mIsStd[m] && (c.tr.s[d] == "Shared" || c.tr.s[d] == "Weak") && c.ty.ll[t] == 1 {
            addTarget(c, ref set, ref setTypes, c.ty.listAt(t, 0));
        }
        for a in c.ty.listOf(t) { rcTargets(ref c, a, ref set, ref setTypes, ref seen); }
        let fList1 = c.ty.sFields[si];
        for f in fList1 {
            if c.ty.kind[c.ty.fType[f]] != types.T_PTR { rcTargets(ref c, c.ty.fType[f], ref set, ref setTypes, ref seen); }
        }
    } else if k == types.T_ENUM {
        for a in c.ty.listOf(t) { rcTargets(ref c, a, ref set, ref setTypes, ref seen); }
        let vList2 = c.ty.eVariants[c.ty.info[t]];
        for v in vList2 {
            for f in c.ty.vFields[v] { rcTargets(ref c, c.ty.fType[f], ref set, ref setTypes, ref seen); }
        }
    } else if k == types.T_NULLABLE || k == types.T_ARRAY || k == types.T_DISTINCT {
        rcTargets(ref c, c.ty.elem[t], ref set, ref setTypes, ref seen);
    } else if k == types.T_TUPLE {
        for e in c.ty.listOf(t) { rcTargets(ref c, e, ref set, ref setTypes, ref seen); }
    } else if k == types.T_FUNC {
        if set.get(FN_VALUE_KEY) < 0 {
            ref set.put(FN_VALUE_KEY, setTypes.len());
            ref setTypes.push(-1);
        }
    } else if k == types.T_BUILTIN {
        if (c.ty.name[t] == "Shared" || c.ty.name[t] == "Weak") && c.ty.elem[t] >= 0 { addTarget(c, ref set, ref setTypes, c.ty.elem[t]); }
        rcTargets(ref c, c.ty.elem[t], ref set, ref setTypes, ref seen);
    }
}

fn addTarget(view checker.Checker c, ref util.StrMap set, ref List<int> setTypes, int t) {
    let key = c.typeStr(t);
    if set.get(key) >= 0 { return; }
    ref set.put(key, setTypes.len());
    ref setTypes.push(t);
}

// targetNames lists the keys of a target set other than FN_VALUE_KEY.
fn targetNames(view util.StrMap set) : List<str> {
    var out = List<str>();
    var i = 0;
    while i <= set.mask {
        if set.used[i] && set.keys[i] != FN_VALUE_KEY { ref out.push(set.keys[i]); }
        i += 1;
    }
    out
}

// checkTaskSharing runs after all bodies are checked.
fn checkTaskSharing(ref checker.Checker c) {
    for sp in c.spawns {
        let call = c.tr.a[sp];
        if call < 0 || c.tr.kind[call] != ast.N_CALL || c.nInst[call] < 0 { continue; }
        var targets = util.StrMap.new();
        var tt = List<int>();
        var seen = util.IntMap.new();
        for a in c.l1(call) {
            if a >= 0 { rcTargets(ref c, c.finalType(a), ref targets, ref tt, ref seen); }
        }
        if c.nRecv.get(call) >= 0 { rcTargets(ref c, c.finalType(c.nRecv.get(call)), ref targets, ref tt, ref seen); }
        let fnGiven = targets.get(FN_VALUE_KEY) >= 0;
        let names = targetNames(targets);
        if names.len() == 0 { continue; }
        var roots = List<int>();
        ref roots.push(c.nInst[call]);
        var w = taskWrites(ref c, List<int>(), List<str>(), roots);
        if !fnGiven { w.unknown = -1; }
        let fname = c.tr.s[c.fiDecl[c.nInst[call]]];
        reportTaskSharing(ref c, sp, "spawn {fname}: the task", "share writable state through Mutex<T>, Atomic<T> or Chan<T>, or give the task its own copy", targets, names, w);
    }
    for pf in c.parFors {
        let ctx = c.nRef3.get(pf);
        if ctx < 0 { continue; }
        var targets = util.StrMap.new();
        var tt = List<int>();
        var seen = util.IntMap.new();
        let sList3 = c.cxCaptures[ctx];
        for s in sList3 {
            if c.syKind[s] == checker.S_VAR && !c.syReduce[s] { rcTargets(ref c, c.syType[s], ref targets, ref tt, ref seen); }
        }
        let fnGiven = targets.get(FN_VALUE_KEY) >= 0;
        let names = targetNames(targets);
        if names.len() == 0 { continue; }
        let body = if c.tr.kind[pf] == ast.N_FORRANGE { c.tr.c[pf] } else { c.tr.b[pf] };
        var bodies = List<int>();
        ref bodies.push(body);
        var bnames = List<str>();
        ref bnames.push("the loop body");
        var w = taskWrites(ref c, bodies, bnames, List<int>());
        if !fnGiven { w.unknown = -1; }
        reportTaskSharing(ref c, pf, "parallel for: the body", "share writable state through Mutex<T>, Atomic<T> or Chan<T>, or use reduce", targets, names, w);
    }
}

// reportTaskSharing reports the first write (or function-value call) of
// the task that can reach one of the shared targets.
fn reportTaskSharing(ref checker.Checker c, int at, str subject, str fix, view util.StrMap targets, view List<str> names, view Writes w) {
    var i = 0;
    while i < w.wt.len() {
        let tn = c.typeStr(w.wt[i]);
        if targets.get(tn) >= 0 {
            let p = w.wpos[i];
            ref c.errf(at, "{subject} writes to the {tn} behind a Shared handle that other threads also hold (in {w.wfn[i]}, {shortFile(c.fileOf(p))}:{c.lineOf(p)}); {fix}");
            return;
        }
        i += 1;
    }
    if w.unknown >= 0 {
        let p = w.unknown;
        ref c.errf(at, "{subject} calls a function value (in {w.unknownFn}, {shortFile(c.fileOf(p))}:{c.lineOf(p)}), which could write to the {checker.joinStrs(checker.sortStrs(names), ", ")} behind a Shared handle that other threads also hold; {fix}");
    }
}

fn shortFile(view str f) : str {
    var i = f.len() - 1;
    while i >= 0 {
        if f.byteAt(i) == 47 || f.byteAt(i) == 92 { return f.sub(i + 1, f.len()); }
        i -= 1;
    }
    f
}

// WCache keeps each function's direct writes for reachWrites.
struct WCache {
    util.IntMap at;
    List<Writes> ws;
}

fn newWCache() : WCache { WCache { at: util.IntMap.new(), ws: List<Writes>() } }

// reachWrites is the union of the writes through smart pointers of body
// (-1: none) and of every function it, or callee (-1: none), may call.
fn reachWrites(ref checker.Checker c, ref WCache cache, int body, str name, int callee) : Writes {
    var out = newWrites();
    var queue = List<int>();
    var seen = util.IntMap.new();
    if body >= 0 {
        let w = directWrites(ref c, body, name, -1);
        take(ref out, w, name, ref queue);
    }
    if callee >= 0 { ref queue.push(callee); }
    var qi = 0;
    while qi < queue.len() {
        let fi = queue[qi];
        qi += 1;
        if seen.get(fi) >= 0 || c.fiBody[fi] < 0 { continue; }
        ref seen.put(fi, 1);
        var at = cache.at.get(fi);
        if at < 0 {
            at = cache.ws.len();
            ref cache.ws.push(directWrites(ref c, c.fiBody[fi], c.tr.s[c.fiDecl[fi]], fi));
            ref cache.at.put(fi, at);
        }
        take(ref out, cache.ws[at], c.tr.s[c.fiDecl[fi]], ref queue);
    }
    out
}
