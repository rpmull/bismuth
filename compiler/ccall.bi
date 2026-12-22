// ccall: call checking and method lookup (a port of check_call.go).
//
// Go's mcand list becomes Cands (parallel lists), sigInfo becomes SigInfo,
// the precheck map[Expr]Type a util.IntMap (node -> type), and the global
// maps awaitDirect and argPos the node flags NF_AWAITDIRECT and NF_ARGPOS.
// implTargetCache lives in the type intern table under "@implTarget:<id>".

import checker;
import types;
import ast;
import util;
import cexpr;
import cstmt;
import cconst;
import cvirt;
import cserde;
import cnarrow;
import cimport;
import lexer;
import parser;
import minstall.fpath;
import std.io.fs;

// awaitDirect (calls directly under await or spawn) and argPos (calls that
// are direct call arguments), Go's global maps, as node flags in c.nFlags
const NF_AWAITDIRECT = 4096;
const NF_ARGPOS = 8192;
// NF_REFCHAIN: the call is the receiver of a ref-marked method call
// (`ref f.readAll().expect(..)`), so ref marked the outer call, not this one
const NF_REFCHAIN = 16384;

// ---------------- method lookup ----------------

// Cands is a list of method candidates (Go's []mcand): the function, the
// impl environment and the base struct an inherited method is declared on
// (-1: the type the method was looked up on).
struct Cands {
    List<int> fd;
    List<int> env;
    List<int> owner;
}

// candsFlat lists candidates as fd, env, owner triples.
fn candsFlat(view Cands cs) : List<int> {
    var out = List<int>();
    var i = 0;
    while i < cs.fd.len() {
        ref out.push(cs.fd[i]);
        ref out.push(cs.env[i]);
        ref out.push(cs.owner[i]);
        i += 1;
    }
    out
}

fn newCands() : Cands { Cands { fd: List<int>(), env: List<int>(), owner: List<int>() } }

fn addCand(ref Cands r, int fd, int env, int owner) {
    ref r.fd.push(fd);
    ref r.env.push(env);
    ref r.owner.push(owner);
}

// selfFor is the receiver type candidate i is instantiated with: the base
// that declares an inherited method, else the receiver's own type.
fn selfFor(view Cands cs, int i, int t) : int {
    if cs.owner[i] >= 0 { return cs.owner[i]; }
    t
}

// boundsOf lists the bound names of an N_TYPEPARAM node.
fn boundsOf(view checker.Checker c, int tp) : List<str> {
    var out = List<str>();
    var i = 0;
    while i < c.tr.count(tp) {
        ref out.push(c.tr.s[c.tr.kid(tp, i)]);
        i += 1;
    }
    out
}

// matchImpl returns the environment binding impl id's type parameters so
// that it applies to t; c.outOk says whether it does.
fn matchImpl(ref checker.Checker c, int id, int t) : int {
    if c.tr.kind[id] == ast.N_IMPL {
        let tn = c.tr.a[id];
        if c.tr.kind[tn] == ast.N_TNAME && c.tnMod(tn) == "" && c.tr.count2(tn) == 0 {
            let tname = c.tnName(tn);
            let names = c.typeParamNames(id);
            let nodes = c.typeParamNodes(id);
            var k = 0;
            while k < names.len() {
                if names[k] == tname {
                    var bounds = List<str>();
                    if k < nodes.len() { bounds = boundsOf(c, nodes[k]); }
                    for b in bounds {
                        if !ref c.satisfies(t, b) {
                            c.outOk = false;
                            return -1;
                        }
                    }
                    // blanket impls apply to primitives only (no accidental matches)
                    let tk = c.ty.kind[t];
                    if tk != types.T_PRIM && tk != types.T_RANGED && tk != types.T_DISTINCT {
                        if bounds.len() == 0 || bounds[0] != "Any" {
                            c.outOk = false;
                            return -1;
                        }
                    }
                    let e = ref c.newEnv();
                    ref c.envSet(e, tname, t);
                    c.outOk = true;
                    return e;
                }
                k += 1;
            }
        }
    }
    let saveMod = c.mod;
    let saveEnv = c.env;
    let saveScope = c.scope;
    let saveSelf = c.selfType;
    c.mod = c.modOf(id);
    c.scope = -1;
    c.selfType = -1;
    if c.typeParamCount(id) == 0 {
        let key = "@implTarget:{id}";
        var tgt = c.ty.intern.get(key);
        if tgt < 0 {
            c.env = -1;
            tgt = ref c.implSelfType(id);
            ref c.ty.intern.put(key, tgt);
        }
        c.mod = saveMod;
        c.env = saveEnv;
        c.scope = saveScope;
        c.selfType = saveSelf;
        let e = ref c.newEnv();
        c.outOk = tgt == t;
        return e;
    }
    let names = c.typeParamNames(id);
    c.env = cexpr.placeholderEnv(ref c, names, -1);
    let tmpl = ref c.implSelfType(id);
    let env = ref c.newEnv();
    var ok = ref c.unify(tmpl, t, env);
    if ok {
        for n in names {
            if c.envGet(env, n) < 0 { ok = false; }
        }
    }
    if ok {
        // impl<T: Int> Atomic<T> applies only where T meets its bounds
        let nodes = c.typeParamNodes(id);
        var k = 0;
        while ok && k < names.len() && k < nodes.len() {
            let at = c.envGet(env, names[k]);
            for b in boundsOf(c, nodes[k]) {
                if !ref c.satisfies(at, b) {
                    ok = false;
                    c.implBoundMiss = "{c.typeStr(at)} does not satisfy {b} (required by type parameter {names[k]} of its impl)";
                    break;
                }
            }
            k += 1;
        }
    }
    c.mod = saveMod;
    c.env = saveEnv;
    c.scope = saveScope;
    c.selfType = saveSelf;
    c.outOk = ok;
    if !ok { return -1; }
    env
}

fn methodCandidates(ref checker.Checker c, int t, str name) : Cands {
    var r = newCands();
    c.implBoundMiss = "";
    let h = if t >= 0 { c.headOf(t) } else { "" };
    if h != "" {
        let mi = c.methodEntries(h, name);
        if mi >= 0 {
            var i = 0;
            while i < c.methodImpls[mi].len() {
                let env = matchImpl(ref c, c.methodImpls[mi][i], t);
                if c.outOk { addCand(ref r, c.methodFns[mi][i], env, -1); }
                i += 1;
            }
        }
    }
    if r.fd.len() == 0 {
        // methods (with self) inherited from the structs t extends
        if t >= 0 && c.ty.kind[t] == types.T_STRUCT {
            ref c.resolveStruct(t);
            var b = c.ty.sBase[c.ty.info[t]];
            while b >= 0 && r.fd.len() == 0 {
                let mi = c.ownMethods(b, name);
                if mi >= 0 {
                    var i = 0;
                    while i < c.methodFns[mi].len() {
                        let fd = c.methodFns[mi][i];
                        if c.hasSelf(fd) { addCand(ref r, fd, ref c.newEnv(), b); }
                        i += 1;
                    }
                }
                b = c.ty.sBase[c.ty.info[b]];
            }
        }
    }
    if r.fd.len() == 0 {
        let mi = c.methodEntries("*blanket", name);
        if mi >= 0 {
            var i = 0;
            while i < c.methodImpls[mi].len() {
                let env = matchImpl(ref c, c.methodImpls[mi][i], t);
                if c.outOk { addCand(ref r, c.methodFns[mi][i], env, -1); }
                i += 1;
            }
        }
    }
    r
}

fn hasMethodNamed(ref checker.Checker c, int t, str name) : bool {
    methodCandidates(ref c, t, name).fd.len() > 0
}

// findMethodQuiet finds a non-generic method with self on t.
fn findMethodQuiet(ref checker.Checker c, int t, str name) : int {
    let cs = methodCandidates(ref c, t, name);
    var i = 0;
    while i < cs.fd.len() {
        let fd = cs.fd[i];
        if c.typeParamCount(fd) == 0 && c.hasSelf(fd) {
            return ref c.instFn(fd, cs.env[i], selfFor(cs, i, t), fd);
        }
        i += 1;
    }
    -1
}

// findIndexSlot finds the slot method a for loop's index protocol calls:
// the one taking a single integer index. A type may also declare a slot
// for other keys (v["key"] on a JSON value), in any order.
fn findIndexSlot(ref checker.Checker c, int t) : int {
    let cs = methodCandidates(ref c, t, "slot");
    var first = -1;
    var i = 0;
    while i < cs.fd.len() {
        let fd = cs.fd[i];
        if c.typeParamCount(fd) == 0 && c.hasSelf(fd) {
            let fi = ref c.instFn(fd, cs.env[i], selfFor(cs, i, t), fd);
            if first < 0 { first = fi; }
            if c.fiPTypes[fi].len() == 2 && c.ty.isInt(c.fiPTypes[fi][1]) { return fi; }
        }
        i += 1;
    }
    first
}

fn findMethod(ref checker.Checker c, int t, str name, int node) : int {
    findMethodQuiet(ref c, t, name)
}

// checkPrivMethod rejects a call to a `priv fn` method or static function
// from outside the module that declares it, as for private fields.
fn checkPrivMethod(ref checker.Checker c, int fd, int t, int p) {
    let fm = c.modOf(fd);
    if c.tr.f[fd] & ast.FN_PRIV != 0 && fm >= 0 && c.mod >= 0 && fm != c.mod {
        ref c.errf(p, "{c.typeStr(t)}.{c.tr.s[fd]} is private to module {c.mName[fm]}");
    }
}

// ---------------- calls ----------------

// call arguments: an N_NAMEDARG carries a name; `ref x` (not a ref-marked
// call) passes a reference, as Go's parser sets Arg.Ref and unwraps X.

fn argName(view checker.Checker c, int a) : str {
    if c.tr.kind[a] == ast.N_NAMEDARG { return c.tr.s[a]; }
    ""
}

fn argRaw(view checker.Checker c, int a) : int {
    if c.tr.kind[a] == ast.N_NAMEDARG { return c.tr.a[a]; }
    a
}

fn argRef(view checker.Checker c, int a) : bool {
    let x = argRaw(c, a);
    c.tr.kind[x] == ast.N_REF && c.tr.a[x] >= 0 && c.tr.kind[c.tr.a[x]] != ast.N_CALL
}

fn argX(view checker.Checker c, int a) : int {
    let x = argRaw(c, a);
    if argRef(c, a) { return c.tr.a[x]; }
    x
}

// callArg is the expression of call's i-th argument (Go's call.Args[i].X).
fn callArg(view checker.Checker c, int call, int i) : int { argX(c, c.tr.kid(call, i)) }

fn refMarked(view checker.Checker c, int call) : bool { c.tr.f[call] & 1 != 0 }

fn checkCall(ref checker.Checker c, int call, int want) : int {
    let t = checkCall1(ref c, call, want);
    divergingArgs(ref c, call);
    let fi = c.nInst[call];
    if fi >= 0 && c.tr.f[c.fiDecl[fi]] & ast.FN_ASYNC != 0 && !c.hasFlag(call, checker.NF_LAZYTASK) {
        if !c.hasFlag(call, NF_AWAITDIRECT) && !c.hasFlag(call, NF_ARGPOS) {
            ref c.errf(call, "call to async fn {c.tr.s[c.fiDecl[fi]]} must be awaited or spawned (await f(...) / spawn f(...))");
        }
    }
    detachCheck(ref c, call);
    cexpr.escRecord(ref c, call);
    t
}

// divergingArgs rejects an argument that always leaves the function (a
// block that returns, a break, a panic): arguments are evaluated before
// the call, so the call never happens. r.or({ return e; }) reads as a
// fallback taken only on an error but would return every time.
fn divergingArgs(ref checker.Checker c, int call) {
    var i = 0;
    while i < c.tr.count(call) {
        let ax = callArg(c, call, i);
        if c.tyOf(ax) == types.K_NEVER {
            let fnx = c.tr.a[call];
            if c.tr.kind[fnx] == ast.N_FIELD && c.tr.s[fnx] == "or" {
                ref c.errf(ax, "this argument always leaves the function, and arguments are evaluated before the call, so .or would never be reached; to leave only on an error, match the result (Err(e) => \{ return ...; \}) or use ?");
            } else {
                ref c.errf(ax, "this argument always leaves the function, and arguments are evaluated before the call, so the call would never be made");
            }
        }
        i += 1;
    }
}

fn checkCall1(ref checker.Checker c, int call, int want) : int {
    var i = 0;
    while i < c.tr.count(call) {
        let ax = callArg(c, call, i);
        if c.tr.kind[ax] == ast.N_CALL { ref c.setFlag(ax, NF_ARGPOS); }
        i += 1;
    }
    let fnx = c.tr.a[call];
    let fk = c.tr.kind[fnx];
    if refMarked(c, call) && fk == ast.N_FIELD && c.tr.kind[c.tr.a[fnx]] == ast.N_CALL {
        ref c.setFlag(c.tr.a[fnx], NF_REFCHAIN);
    }
    if fk == ast.N_NAME {
        let name = c.tr.s[fnx];
        let tp = c.envGet(c.env, name);
        if tp >= 0 {
            ref c.setTy(fnx, ref c.ty.mkTypeVal(tp));
            return typeCall(ref c, call, tp, want);
        }
        var s = c.lookupIn(c.curScope(), name);
        if s < 0 { s = c.importedType(c.mod, name); }
        if s == checker.AMBIGUOUS_TYPE {
            ref c.errAmbiguousType(fnx, c.mod, name);
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
        if s < 0 {
            ref c.errf(fnx, "undefined function {name}{c.stdHint(name)}");
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
        c.nSym[fnx] = s;
        let sk = c.syKind[s];
        if sk == checker.S_VAR { cexpr.countUse(ref c, s, -1); }
        if sk == checker.S_FUNC {
            return callDecl(ref c, call, c.syFn[s], -1, -1, want);
        }
        if sk == checker.S_TYPE {
            var targs = List<int>();
            var j = 0;
            while j < c.tr.count2(call) {
                ref targs.push(ref c.resolveType(c.tr.kid2(call, j)));
                j += 1;
            }
            var t = ref c.typeFromSym(s, targs, fnx);
            ref c.tr.lcount2.set(call, 0); // they belonged to the type
            if targs.len() == 0 {
                let d = c.syTypeDecl[s];
                if d >= 0 && c.tr.kind[d] == ast.N_STRUCT && c.typeParamCount(d) > 0 {
                    // List() with expected List<T>
                    let w = cexpr.unwrapWant(c, want);
                    if w >= 0 && c.ty.kind[w] == types.T_STRUCT && c.ty.n[w] == d {
                        t = w;
                    } else {
                        ref c.errf(fnx, "{c.tr.s[d]} needs type arguments: {c.tr.s[d]}<...>()");
                        return types.K_VOID;
                    }
                }
            }
            ref c.setTy(fnx, ref c.ty.mkTypeVal(t));
            return typeCall(ref c, call, t, want);
        }
        if sk == checker.S_VAR {
            cexpr.check(ref c, fnx, -1);
            return closureCall(ref c, call, fnx);
        }
        if sk == checker.S_BUILTIN {
            ref c.errf(fnx, "{name} is a module");
            return types.K_VOID;
        }
        ref c.errf(fnx, "{name} is not callable");
        return types.K_VOID;
    }
    if fk == ast.N_FIELD { return memberCall(ref c, call, fnx, want); }
    if fk == ast.N_ENUMSHORT {
        var w = cexpr.unwrapWant(c, want);
        // .Ok(v) and .Err(e) build the expected result itself (#289)
        let vname = c.tr.s[fnx];
        if (vname == "Ok" || vname == "Err") && want >= 0 {
            var rw = want;
            if c.ty.kind[rw] == types.T_NULLABLE { rw = c.ty.elem[rw]; }
            if c.ty.isResult(rw) { w = rw; }
        }
        if w < 0 || c.ty.kind[w] != types.T_ENUM {
            ref c.errf(fnx, "cannot infer the enum for .{c.tr.s[fnx]}(...)");
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
        ref c.resolveEnum(w);
        let vr = c.ty.variant(w, c.tr.s[fnx]);
        if vr < 0 {
            ref c.errf(fnx, "{c.typeStr(w)} has no variant {c.tr.s[fnx]}");
            return w;
        }
        c.nRef[fnx] = vr;
        return variantCall(ref c, call, vr);
    }
    if fk == ast.N_TYPEEXPR {
        let t = ref c.resolveType(c.tr.a[fnx]);
        ref c.setTy(fnx, ref c.ty.mkTypeVal(t));
        return typeCall(ref c, call, t, want);
    }
    let ft = cexpr.check(ref c, fnx, -1);
    if ft >= 0 && (c.ty.kind[ft] == types.T_FUNC || c.ty.kind[ft] == types.T_CFN) {
        return closureCall(ref c, call, fnx);
    }
    ref c.errf(call, "{c.typeStr(ft)} is not callable");
    checkArgsLoose(ref c, call);
    types.K_VOID
}

fn checkArgsLoose(ref checker.Checker c, int call) {
    c.looseArgs += 1;
    var i = 0;
    while i < c.tr.count(call) {
        cexpr.check(ref c, callArg(c, call, i), -1);
        i += 1;
    }
    c.looseArgs -= 1;
}

// detachCheck: after task.detach() the task, and any lambda it keeps,
// outlives this frame.
fn detachCheck(ref checker.Checker c, int call) {
    let fnx = c.tr.a[call];
    if c.cur < 0 || c.tr.kind[fnx] != ast.N_FIELD || c.tr.s[fnx] != "detach" || c.tr.count(call) != 0 { return; }
    let r = c.tr.a[fnx];
    if r >= 0 && c.tyOf(r) >= 0 && cexpr.taskElem(ref c, c.tyOf(r)) >= 0 { cexpr.detachEscapeCheck(ref c, r, call); }
}

// cfnCall calls through a C function pointer, which needs unsafe: nothing
// checks that the address really is such a function.
fn cfnCall(ref checker.Checker c, int call, int callee, int ft) : int {
    if c.unsafeN == 0 {
        ref c.errf(call, "calling a C function pointer requires unsafe");
    }
    c.nKind[call] = checker.CK_CFN;
    ref c.nRef3.set(call, callee);
    var si = newSig();
    si.ret = c.ty.elem[ft];
    si.variadic = c.ty.flags[ft] & types.CF_VARIADIC != 0;
    var i = 0;
    while i < c.ty.listLen(ft) {
        ref si.ptypes.push(ast.M_VALUE);
        ref si.ptypes.push(c.ty.listAt(ft, i));
        ref si.names.push("");
        ref si.defaults.push(-1);
        i += 1;
    }
    let inf = ref c.newEnv();
    bindArgs(ref c, call, si, inf);
    c.ty.elem[ft]
}

fn closureCall(ref checker.Checker c, int call, int callee) : int {
    let ct = c.tyOf(callee);
    if ct >= 0 && c.ty.kind[ct] == types.T_CFN {
        return cfnCall(ref c, call, callee, ct);
    }
    if ct < 0 || c.ty.kind[ct] != types.T_FUNC {
        ref c.errf(call, "{c.typeStr(ct)} is not callable");
        checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    c.nKind[call] = checker.CK_CLOSURE;
    ref c.nRef3.set(call, callee);
    var si = newSig();
    si.ptypes = c.ty.listOf(ct);
    si.ret = c.ty.elem[ct];
    var i = 0;
    while i < c.ty.listLen(ct) / 2 {
        ref si.names.push("");
        ref si.defaults.push(-1);
        i += 1;
    }
    let inf = ref c.newEnv();
    bindArgs(ref c, call, si, inf);
    c.ty.elem[ct]
}

fn memberCall(ref checker.Checker c, int call, int m, int want) : int {
    let x0 = c.tr.a[m];
    let name = c.tr.s[m];
    if c.tr.kind[x0] == ast.N_NAME && c.tr.s[x0] == "super" && c.lookupIn(c.curScope(), "super") < 0 {
        return superCall(ref c, call, m, want);
    }
    let errsBefore = c.errors;
    let xt = cexpr.check(ref c, x0, -1);
    // a receiver that failed to check is void: its error is the one to see
    if xt == types.K_VOID && (c.errors > errsBefore || c.pz) {
        checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    let xk = c.ty.kind[xt];
    if xk == types.T_MODULE {
        let md = c.ty.n[xt];
        let s = c.scopeGet(c.mScope[md], name);
        if s < 0 || (c.syPriv[s] && md != c.mod) {
            ref c.errf(m, "module {c.mName[md]} has no public function {name}");
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
        c.nKind[m] = checker.MK_MODULE;
        c.nSym[m] = s;
        if c.syKind[s] == checker.S_FUNC {
            return callDecl(ref c, call, c.syFn[s], -1, -1, want);
        }
        if c.syKind[s] == checker.S_TYPE {
            var targs = List<int>();
            var j = 0;
            while j < c.tr.count2(call) {
                ref targs.push(ref c.resolveType(c.tr.kid2(call, j)));
                j += 1;
            }
            let t = ref c.typeFromSym(s, targs, m);
            ref c.setTy(m, ref c.ty.mkTypeVal(t));
            ref c.tr.lcount2.set(call, 0);
            return typeCall(ref c, call, t, want);
        }
        ref c.errf(m, "{c.mName[md]}.{name} is not callable");
        return types.K_VOID;
    }
    if xk == types.T_CMOD {
        return cimport.cCall(ref c, call, m, c.ty.n[xt]);
    }
    if xk == types.T_INTRMOD {
        let iname = c.ty.name[xt];
        if iname == "core" && !isCoreIntrinsic(name) {
            let cm = ref c.loadStd("{checker.STD_ROOT}.core");
            if cm >= 0 && c.scopeGet(c.mScope[cm], name) >= 0 {
                ref c.setTy(x0, ref c.ty.mkModule(cm));
                return memberCall(ref c, call, m, want);
            }
        }
        return intrinsicCall(ref c, call, iname, name, want);
    }
    if xk == types.T_TYPEVAL {
        return staticCall(ref c, call, m, c.ty.elem[xt], want);
    }
    var recv = xt;
    if c.tr.f[m] & 1 != 0 {
        if !c.ty.isNullable(xt) {
            ref c.errf(m, "?. needs a nullable value; {c.typeStr(xt)} is never null");
        } else {
            recv = c.ty.elem[xt];
            ref c.setFlag(call, checker.NF_SAFE);
        }
    } else if c.ty.isNullable(xt) {
        let el = c.ty.elem[xt];
        if hasMethodNamed(ref c, el, name) || name == "str" {
            ref c.errf(m, "{cexpr.exprName(c, x0)} may be null: use ?.{name}(...) or check it against null first");
            recv = el;
        }
    }
    if recv == types.K_UINT || recv == types.K_UFLOAT {
        recv = cstmt.defaultType(ref c, x0, recv);
    }
    let t = methodCall(ref c, call, m, recv, want);
    if c.hasFlag(call, checker.NF_SAFE) && t != types.K_VOID {
        return ref c.ty.mkNullable(t);
    }
    t
}

// superCall resolves super.name(args) in a method of a struct that
// extends another: the base's method, called on self without dispatch.
fn superCall(ref checker.Checker c, int call, int m, int want) : int {
    let sx = ref c.tr.node(ast.N_SELF, c.tr.pos[c.tr.a[m]]);
    ref c.grow();
    var st = -1;
    if c.lookupIn(c.curScope(), "self") >= 0 {
        c.tr.a[m] = sx;
        let t = cexpr.check(ref c, sx, -1);
        if t >= 0 && c.ty.kind[t] == types.T_STRUCT { st = t; }
    }
    if st < 0 || c.ty.sBase[c.ty.info[st]] < 0 {
        ref c.errf(sx, "super is only valid in methods of a struct that extends another");
        checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    ref c.setFlag(call, checker.NF_SUPER);
    let base = c.ty.sBase[c.ty.info[st]];
    let name = c.tr.s[m];
    let sc = selfCands(ref c, base, name);
    var cands = newCands();
    var i = 0;
    while i < sc.fd.len() {
        var owner = sc.owner[i];
        if owner < 0 { owner = base; }
        addCand(ref cands, sc.fd[i], sc.env[i], owner);
        i += 1;
    }
    if cands.fd.len() == 0 {
        ref c.errf(m, "{c.typeStr(base)} has no method {name}");
        checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    i = 0;
    while i < cands.fd.len() {
        let fd = cands.fd[i];
        if c.tr.b[fd] < 0 && c.tr.f[fd] & ast.FN_VIRTUAL != 0 {
            ref c.errf(m, "{c.typeStr(cands.owner[i])}.{name} is required and has no body to call");
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
        i += 1;
    }
    callCands(ref c, call, cands, st, m, want)
}

// methodCall resolves recv.name(args).
fn methodCall(ref checker.Checker c, int call, int m, int recv, int want) : int {
    let name = c.tr.s[m];
    let cands = selfCands(ref c, recv, name);
    if cands.fd.len() == 0 {
        // field holding a function
        if recv >= 0 && c.ty.kind[recv] == types.T_STRUCT {
            ref c.resolveStruct(recv);
            let f = c.ty.field(recv, name);
            if f >= 0 {
                var ft = c.ty.fType[f];
                // a nullable function field a null check narrowed
                if c.ty.kind[ft] == types.T_NULLABLE && c.tr.kind[m] == ast.N_FIELD {
                    c.nKind[m] = checker.MK_FIELD;
                    c.nRef[m] = f;
                    ref c.setTy(m, ft);
                    ft = cnarrow.narrowedPath(ref c, m, ft);
                    let ek = if c.ty.kind[ft] == types.T_NULLABLE { c.ty.kind[c.ty.elem[ft]] } else { -1 };
                    if ek == types.T_FUNC || ek == types.T_CFN {
                        ref c.errf(m, "{name} is {c.typeStr(ft)}, which may be null: check {name} != null before calling it");
                        checkArgsLoose(ref c, call);
                        return types.K_VOID;
                    }
                }
                if c.ty.kind[ft] == types.T_CFN {
                    c.nKind[m] = checker.MK_FIELD;
                    c.nRef[m] = f;
                    ref c.setTy(m, ft);
                    return closureCall(ref c, call, m);
                }
                if c.ty.kind[ft] == types.T_FUNC {
                    c.nKind[m] = checker.MK_FIELD;
                    c.nRef[m] = f;
                    ref c.setTy(m, ft);
                    return closureCall(ref c, call, m);
                }
            }
        }
        // a field holding a function, through a Shared<T> handle: h.cb(x)
        // calls it as (h.cb)(x) does
        if cvirt.stdHandle(ref c, recv) == "Shared" {
            let inner = c.out1;
            if inner >= 0 && c.ty.kind[inner] == types.T_STRUCT {
                ref c.resolveStruct(inner);
                let f = c.ty.field(inner, name);
                if f >= 0 && selfCands(ref c, inner, name).fd.len() == 0 {
                    let fk = c.ty.kind[c.ty.fType[f]];
                    if fk == types.T_FUNC || fk == types.T_CFN || fk == types.T_NULLABLE {
                        let ft = cexpr.check(ref c, m, -1);
                        if ft >= 0 && (c.ty.kind[ft] == types.T_FUNC || c.ty.kind[ft] == types.T_CFN) {
                            return closureCall(ref c, call, m);
                        }
                        if ft >= 0 && c.ty.kind[ft] == types.T_NULLABLE {
                            ref c.errf(m, "{name} is {c.typeStr(ft)}, which may be null: check {name} != null before calling it");
                            checkArgsLoose(ref c, call);
                            return types.K_VOID;
                        }
                    }
                }
            }
        }
        // universal builtins
        let bt = builtinMethod(ref c, call, m, recv, want);
        if c.outOk { return bt; }
        // smart pointer / slice fallbacks
        for via in ["deref", "asSlice"] {
            let vf = findMethodQuiet(ref c, recv, via);
            if vf < 0 { continue; }
            var inner = c.fiRet[vf];
            if c.ty.kind[inner] == types.T_PTR && via == "deref" {
                inner = c.ty.elem[inner];
            } else if via == "deref" {
                continue;
            }
            if selfCands(ref c, inner, name).fd.len() > 0 || isBuiltinMethodName(c, inner, name) {
                var rv = c.l3(call);
                ref rv.push(vf);
                ref c.setL3(call, rv);
                return methodCall(ref c, call, m, inner, want);
            }
        }
        var hint = "";
        if name == "sortInPlace" || name == "reverseInPlace" {
            // they change the elements: a MutSlice method
            if stdSliceKind(c, recv) == "Slice" || findMethodQuiet(ref c, recv, "asMutSlice") >= 0 {
                hint = " (it changes the elements: call it on a MutSlice<T>, from asMutSlice())";
            }
        }
        if hint == "" && c.implBoundMiss != "" { hint = ": {c.implBoundMiss}"; }
        ref c.errf(m, "{c.typeStr(recv)} has no method {name}{hint}");
        checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    callCands(ref c, call, cands, recv, m, want)
}

fn selfCands(ref checker.Checker c, int t, str name) : Cands {
    let all = methodCandidates(ref c, t, name);
    var r = newCands();
    var i = 0;
    while i < all.fd.len() {
        if c.hasSelf(all.fd[i]) { addCand(ref r, all.fd[i], all.env[i], all.owner[i]); }
        i += 1;
    }
    r
}

fn staticCands(ref checker.Checker c, int t, str name) : Cands {
    let all = methodCandidates(ref c, t, name);
    var r = newCands();
    var i = 0;
    while i < all.fd.len() {
        if !c.hasSelf(all.fd[i]) { addCand(ref r, all.fd[i], all.env[i], all.owner[i]); }
        i += 1;
    }
    r
}

fn staticCall(ref checker.Checker c, int call, int m, int t, int want) : int {
    let name = c.tr.s[m];
    if c.ty.kind[t] == types.T_ENUM {
        ref c.resolveEnum(t);
        var vr = c.ty.variant(t, name);
        if vr >= 0 {
            c.nKind[m] = checker.MK_VARIANT;
            c.nRef[m] = vr;
            // generic enum with inferred args from want
            if c.ty.ll[t] > 0 && c.ty.hasTypeParams(t) {
                let w = cexpr.unwrapWant(c, want);
                if w >= 0 && c.ty.kind[w] == types.T_ENUM && c.ty.n[w] == c.ty.n[t] {
                    vr = c.ty.variant(w, name);
                }
            }
            return variantCall(ref c, call, vr);
        }
    }
    let cands = staticCands(ref c, t, name);
    if cands.fd.len() > 0 {
        c.nKind[m] = checker.MK_STATIC;
        return callCands(ref c, call, cands, t, -1, want);
    }
    let rt = builtinStatic(ref c, call, m, t, want);
    if c.outOk { return rt; }
    let miss = c.implBoundMiss;
    let why = miss != "" ? ": {miss}" : "";
    ref c.errf(m, "{c.typeStr(t)} has no static function {name}{why}");
    checkArgsLoose(ref c, call);
    types.K_VOID
}

// typeCall handles T(args): conversions for numeric types, T.new(args) otherwise.
fn typeCall(ref checker.Checker c, int call, int t, int want) : int {
    if c.ty.isNumeric(t) || t == types.K_CHAR || t == types.K_BOOL {
        if c.ty.kind[t] == types.T_PRIM || isRangedOrDistinct(c, t) {
            return conversion(ref c, call, t);
        }
    }
    if c.ty.kind[t] == types.T_DISTINCT {
        return conversion(ref c, call, t);
    }
    let cands = staticCands(ref c, t, "new");
    if cands.fd.len() > 0 {
        return callCands(ref c, call, cands, t, -1, want);
    }
    if c.ty.kind[t] == types.T_STRUCT && c.tr.count(call) == 0 {
        // T() = all fields defaulted
        let sl = ref c.tr.node(ast.N_STRUCTLIT, c.tr.pos[call]);
        ref c.grow();
        let rt = cexpr.checkStructLit(ref c, sl, t);
        c.nKind[call] = checker.CK_STRUCTCTOR;
        var fin = List<int>();
        ref fin.push(sl);
        ref c.setL1(call, fin);
        return rt;
    }
    ref c.errf(call, "{c.typeStr(t)} cannot be called (define a static fn new on it)");
    checkArgsLoose(ref c, call);
    types.K_VOID
}

fn isRangedOrDistinct(view checker.Checker c, int t) : bool {
    let k = c.ty.kind[t];
    k == types.T_RANGED || k == types.T_DISTINCT
}

// intOnlyOps reports whether untyped constant e uses an operator only
// integers have: << >> & | ^ ~.
fn intOnlyOps(view checker.Checker c, int e) : bool {
    if e < 0 { return false; }
    let k = c.tr.kind[e];
    if k == ast.N_PAREN { return intOnlyOps(c, c.tr.a[e]); }
    if k == ast.N_UNARY { return c.tr.a[e] == lexer.P_TILDE || intOnlyOps(c, c.tr.b[e]); }
    if k == ast.N_BINARY {
        let op = c.tr.a[e];
        if op == lexer.P_SHL || op == parser.OP_SHR || op == lexer.P_AMP || op == lexer.P_PIPE || op == lexer.P_CARET { return true; }
        return intOnlyOps(c, c.tr.b[e]) || intOnlyOps(c, c.tr.c[e]);
    }
    if k == ast.N_TERNARY { return intOnlyOps(c, c.tr.b[e]) || intOnlyOps(c, c.tr.c[e]); }
    false
}

fn conversion(ref checker.Checker c, int call, int to) : int {
    c.nKind[call] = checker.CK_CONVERT;
    c.nRef[call] = to;
    if c.tr.count(call) != 1 || argName(c, c.tr.kid(call, 0)) != "" {
        ref c.errf(call, "conversion {c.typeStr(to)}(x) takes one value");
        checkArgsLoose(ref c, call);
        return to;
    }
    let x = callArg(c, call, 0);
    let ft = cexpr.check(ref c, x, -1);
    if ft == types.K_UINT || ft == types.K_UFLOAT {
        // literal: check it fits and adopt the target type
        let cv = cconst.constEval(ref c, x);
        if cv >= 0 && c.ty.isInt(to) && c.cvKind[cv] == checker.CV_INT && !cconst.fitsInt(c, cv, to) {
            ref c.errf(call, "{c.cvI[cv]} does not fit in {cexpr.rangeDesc(c, to)}; use {baseName(c, to)}.wrap(x) for wrapping or {baseName(c, to)}.clamp(x)");
        }
        floatFits(ref c, call, cv, to);
        if ft == types.K_UFLOAT && c.ty.isInt(to) {
            cexpr.setLitType(ref c, x, types.K_F64);
        } else if ft == types.K_UINT && c.ty.isFloat(to) && intOnlyOps(c, x) {
            // f64(1 << 3): shifts and bit operations are integer
            // arithmetic, so fold as int and convert the result (#370)
            cexpr.setLitType(ref c, x, types.K_I64);
        } else if c.ty.isNumeric(to) {
            cexpr.setLitType(ref c, x, c.ty.numBase(to));
        } else {
            cexpr.setLitType(ref c, x, types.K_I64);
        }
        var fin = List<int>();
        ref fin.push(x);
        ref c.setL1(call, fin);
        return to;
    }
    var ok = false;
    if c.ty.isNumeric(to) && c.ty.isNumeric(ft) {
        ok = true;
    } else if to == types.K_CHAR && c.ty.isInt(ft) {
        ok = true;
    } else if c.ty.isInt(to) && (ft == types.K_CHAR || ft == types.K_BOOL) {
        ok = true;
    } else if ft == to {
        ok = true;
    }
    if c.ty.kind[to] == types.T_DISTINCT && !c.ty.isNumeric(c.ty.elem[to]) && ft == c.ty.elem[to] {
        ok = true;
    }
    if ft >= 0 && c.ty.kind[ft] == types.T_DISTINCT && c.ty.elem[ft] == to {
        ok = true;
    }
    if !ok {
        ref c.errf(call, "cannot convert {c.typeStr(ft)} to {c.typeStr(to)}");
    }
    let cv = cconst.constEval(ref c, x);
    if cv >= 0 && c.ty.isInt(to) && c.cvKind[cv] == checker.CV_INT && !cconst.fitsInt(c, cv, to) {
        ref c.errf(call, "{c.cvI[cv]} does not fit in {cexpr.rangeDesc(c, to)}; use {baseName(c, to)}.wrap(x)");
    }
    floatFits(ref c, call, cv, to);
    var fin = List<int>();
    ref fin.push(x);
    ref c.setL1(call, fin);
    to
}

fn baseName(view checker.Checker c, int t) : str { c.typeStr(t) }

// floatFits reports a constant float conversion T(x) to an integer type
// that would panic at run time: NaN, or a value that does not fit.
fn floatFits(ref checker.Checker c, int call, int cv, int to) {
    if cv < 0 || !c.ty.isInt(to) || c.cvKind[cv] != checker.CV_FLOAT { return; }
    if cconst.floatToInt(ref c, c.cvF[cv], to) < 0 {
        ref c.errf(call, "{cexpr.goFloatV(c.cvF[cv])} does not fit in {cexpr.rangeDesc(c, to)}; use {baseName(c, to)}.clamp(x)");
    }
}

fn variantCall(ref checker.Checker c, int call, int vr) : int {
    c.nKind[call] = checker.CK_VARIANT;
    c.nRef[call] = vr;
    var si = newSig();
    let fList1 = c.ty.vFields[vr];
    for f in fList1 {
        ref si.names.push(c.ty.fName[f]);
        ref si.ptypes.push(ast.M_VALUE);
        ref si.ptypes.push(c.ty.fType[f]);
        ref si.defaults.push(-1);
    }
    let inf = ref c.newEnv();
    bindArgs(ref c, call, si, inf);
    c.ty.vEnum[vr]
}

// ---------------- binding ----------------

// SigInfo is what binding needs of a signature (Go's sigInfo); ptypes holds
// mode, type pairs and tparams the type parameter names.
struct SigInfo {
    List<str> names;
    List<int> defaults;
    List<int> ptypes;
    int ret;
    List<str> tparams;
    bool variadic;
    int defMod;
    int defEnv;
    int defSelf;
    // for a nullable expected type and a non-nullable result: the type
    // parameters the expected type's non-null form suggests (the expected
    // types of non-contextual arguments), and those the expected type
    // gives (of contextual ones, and for any left unbound); -1 for none
    int softEnv;
    int wantEnv;
}

fn newSig() : SigInfo {
    SigInfo {
        names: List<str>(), defaults: List<int>(), ptypes: List<int>(), ret: -1, tparams: List<str>(),
        variadic: false, defMod: -1, defEnv: -1, defSelf: -1, softEnv: -1, wantEnv: -1,
    }
}

fn declSig(ref checker.Checker c, int fd, int env, int selfT) : SigInfo {
    let tps = c.typeParamNames(fd);
    let full = cexpr.placeholderEnv(ref c, tps, env);
    let ps = ref c.fnSigParams(fd, full, selfT);
    let ret = c.lastRet;
    var si = newSig();
    si.ptypes = ps;
    si.ret = ret;
    si.tparams = tps;
    si.defMod = c.modOf(fd);
    si.defEnv = env;
    si.defSelf = selfT;
    var i = 0;
    while i < c.tr.count(fd) {
        let p = c.tr.kid(fd, i);
        ref si.names.push(c.tr.s[p]);
        ref si.defaults.push(c.tr.c[p]);
        i += 1;
    }
    si
}

// callDecl calls a free function declaration.
fn callDecl(ref checker.Checker c, int call, int fd, int implEnv0, int selfT, int want) : int {
    var implEnv = implEnv0;
    if implEnv < 0 { implEnv = ref c.newEnv(); }
    if c.hasSelf(fd) && selfT < 0 {
        ref c.errf(call, "{c.tr.s[fd]} is a method");
    }
    var si = declSig(ref c, fd, implEnv, selfT);
    si.variadic = c.tr.f[fd] & ast.FN_VARIADIC != 0;
    let inf = ref c.copyEnv(implEnv);
    let ntp = si.tparams.len();
    if c.tr.count2(call) > 0 {
        // the leading type arguments may be given and the rest inferred
        // from the arguments: db.query<Score>(sql, 1000)
        if c.tr.count2(call) > ntp {
            ref c.errf(call, "{c.tr.s[fd]} expects {ntp} type argument(s), got {c.tr.count2(call)}");
        }
        var i = 0;
        while i < c.tr.count2(call) {
            if i < ntp {
                let ta = ref c.resolveType(c.tr.kid2(call, i));
                ref c.envSet(inf, si.tparams[i], ta);
            }
            i += 1;
        }
    }
    // the expected type can fix the return type's params: let List<int> xs = make()
    if want >= 0 && c.ty.hasTypeParams(si.ret) && c.ty.kind[want] == types.T_NULLABLE && c.ty.kind[si.ret] != types.T_NULLABLE {
        // a result widens to a nullable expected type, so that only
        // suggests the params: the arguments decide them (let int? b =
        // id(v) is id<int> when v is an int)
        let tmp = ref c.newEnv();
        if ref c.unify(si.ret, want, tmp) { si.wantEnv = tmp; }
        let soft = ref c.newEnv();
        if ref c.unify(si.ret, c.ty.elem[want], soft) { si.softEnv = soft; }
    } else if want >= 0 && c.ty.hasTypeParams(si.ret) {
        let tmp = ref c.newEnv();
        if ref c.unify(si.ret, want, tmp) {
            var i = 0;
            while i < c.envNames[tmp].len() {
                let k = c.envNames[tmp][i];
                if c.envGet(inf, k) < 0 { ref c.envSet(inf, k, c.envTypes[tmp][i]); }
                i += 1;
            }
        }
    }
    if !bindArgs(ref c, call, si, inf) {
        return types.K_VOID;
    }
    if c.hasErrors() && voidArg(c, call) && voidTypeArg(ref c, si, inf) {
        // an argument that failed to check (an undefined name is void)
        // bound a type parameter: checking that instance would only
        // report errors inside the callee, often in std (#322)
        ref c.fnSigParams(fd, inf, selfT);
        return c.lastRet;
    }
    if c.tr.f[fd] & ast.FN_UNSAFE != 0 && c.unsafeN == 0 {
        ref c.errf(call, "{c.tr.s[fd]} is unsafe; call it inside unsafe \{ }");
    }
    let fi = ref c.instFn(fd, inf, selfT, call);
    c.nInst[call] = fi;
    if c.nKind[call] == checker.CK_UNRESOLVED {
        c.nKind[call] = checker.CK_FUNC;
    }
    cstmt.checkHandleArgs(ref c, call);
    if c.tr.s[fd] == "startThread" || c.tr.s[fd] == "startThreadStack" {
        let m = c.modOf(fd);
        if m >= 0 && c.mName[m] == "std.core" && c.tr.count(call) > 0 {
            cexpr.threadEscapeCheck(ref c, callArg(c, call, 0), call);
        }
    }
    c.fiRet[fi]
}

// voidArg says whether an argument of call checked as void, as one that
// failed to check (an undefined name) does.
fn voidArg(view checker.Checker c, int call) : bool {
    var i = 0;
    while i < c.tr.count(call) {
        let x = callArg(c, call, i);
        i += 1;
        if x < c.nT.len() && c.nT[x] == types.K_VOID { return true; }
    }
    false
}

// voidTypeArg says whether a type parameter of si was bound to void.
fn voidTypeArg(ref checker.Checker c, view SigInfo si, int inf) : bool {
    for tp in si.tparams {
        if c.envGet(inf, tp) == types.K_VOID { return true; }
    }
    false
}

// callCands picks among overloads and calls the method (m is -1 for a
// static call).
fn callCands(ref checker.Checker c, int call, view Cands cands, int recv, int m, int want) : int {
    let pre = precheck(ref c, call);
    var ok = List<int>();
    var i = 0;
    while i < cands.fd.len() {
        if candFits(ref c, call, cands, i, recv, pre) { ref ok.push(i); }
        i += 1;
    }
    var pick = -1;
    if ok.len() == 1 {
        pick = ok[0];
    } else if ok.len() == 0 {
        if cands.fd.len() == 1 {
            pick = 0; // report precise errors via binding
        } else {
            var sigs = List<str>();
            i = 0;
            while i < cands.fd.len() {
                ref sigs.push(sigString(ref c, cands, i, recv));
                i += 1;
            }
            let name = c.tr.s[cands.fd[0]];
            ref c.errf(call, "no overload of {name} matches these arguments; candidates:\n    {checker.joinStrs(sigs, "\n    ")}");
            checkArgsLoose(ref c, call);
            return types.K_VOID;
        }
    } else {
        // prefer exact parameter types
        var best = ok[0];
        var bestScore = -1;
        var tie = false;
        for k in ok {
            let s = exactScore(ref c, call, cands, k, recv, pre);
            if s > bestScore {
                best = k;
                bestScore = s;
                tie = false;
            } else if s == bestScore {
                tie = true;
            }
        }
        if tie {
            ref c.errf(call, "ambiguous call to {c.tr.s[cands.fd[ok[0]]]}");
        }
        pick = best;
    }
    let fd = cands.fd[pick];
    checkPrivMethod(ref c, fd, recv, call);
    if m >= 0 {
        let mx = c.tr.a[m];
        c.nKind[call] = checker.CK_METHOD;
        ref c.nRecv.set(call, mx);
        ref c.nMode.set(call, c.tr.c[fd]);
        // a method taking self by value gets its own copy of the receiver
        if c.tr.c[fd] == ast.M_VALUE { cstmt.noteOwnedUse(ref c, mx); }
        let via = c.l3(call);
        if c.tr.c[fd] == ast.M_REF {
            if !refMarked(c, call) {
                let xn = if c.hasFlag(call, checker.NF_SUPER) { "super" } else { cexpr.exprName(c, mx) };
                if c.hasFlag(call, NF_REFCHAIN) {
                    // `ref x.m().n()` marks n, the last call of the chain
                    ref c.errf(call, "{c.tr.s[fd]} mutates {xn}, but the ref before this chain marks the call after it: put it in parentheses: `(ref {xn}.{c.tr.s[fd]}(...))` and the rest of the chain after");
                } else {
                    ref c.errf(call, "{c.tr.s[fd]} mutates {xn}: mark the call with ref (`ref {xn}.{c.tr.s[fd]}(...)`)");
                }
            }
            if via.len() == 0 || c.tr.s[c.fiDecl[via[via.len() - 1]]] == "deref" {
                if via.len() == 0 {
                    if !cstmt.isPlaceExpr(c, mx) {
                        ref c.errf(call, "cannot call mutating method {c.tr.s[fd]} on a temporary value");
                    } else {
                        cstmt.checkMutablePlace(ref c, mx, call, "mutate");
                        cstmt.noteChange(ref c, mx, call, -1);
                        cstmt.checkIterChangeByRef(ref c, mx, call, -1, call);
                    }
                } else if cstmt.isPlaceExpr(c, mx) && cstmt.isSharedType(c, c.tyOf(mx)) {
                    // a ref method called through a handle (ref h.reset())
                    // changes the object it points to (#443)
                    cstmt.noteChange(ref c, mx, call, -1);
                    cstmt.checkIterChangeByHandle(ref c, mx, call, -1);
                }
            } else {
                ref c.errf(call, "cannot call mutating method {c.tr.s[fd]} through {c.tr.s[c.fiDecl[via[via.len() - 1]]]}");
            }
            if c.hasFlag(call, checker.NF_SAFE) {
                ref c.errf(call, "cannot call a mutating method through ?.");
            }

        } else if refMarked(c, call) && !(c.tr.kind[mx] == ast.N_CALL && c.hasFlag(mx, NF_REFCHAIN) && c.nMode.get(mx) == ast.M_REF) {
            // (a ref meant for a mutating receiver call was reported there)
            ref c.warnf(call, "{c.tr.s[fd]} does not mutate its receiver; drop the ref");
        }
        // std's asMutSlice hands out write access to the elements: it
        // needs a receiver that may itself be changed
        if c.tr.s[fd] == "asMutSlice" && via.len() == 0 {
            let md = c.modOf(fd);
            if md >= 0 && c.mIsStd[md] { cstmt.checkMutSliceSource(ref c, mx, call); }
        }
    }
    let selfT = selfFor(cands, pick, recv);
    if cands.owner[pick] >= 0 && m >= 0 && c.l3(call).len() == 0 && c.tyOf(c.tr.a[m]) == recv {
        // an inherited method gets the receiver as the base it is declared on
        ref c.setConv(c.tr.a[m], cands.owner[pick]);
    }
    let t = callDecl(ref c, call, fd, cands.env[pick], selfT, want);
    if m >= 0 && c.tr.c[fd] == ast.M_REF && c.l3(call).len() == 0 && cstmt.isPlaceExpr(c, c.tr.a[m]) {
        // the receiver of a ref method is passed by ref too
        let rx = c.tr.a[m];
        for a in refPlaces(c, call) {
            if cstmt.pathCovers(c, rx, a) || cstmt.pathCovers(c, a, rx) {
                ref c.errf(call, "{cstmt.pathName(c, rx)} and {cstmt.pathName(c, a)} overlap: one call cannot take both by ref (one could free or move the other)");
                break;
            }
        }
        var rxs = List<int>();
        ref rxs.push(rx);
        cstmt.checkViewRefAliases(ref c, call, viewPlaces(c, call), rxs, true);
    }
    if m >= 0 && c.tr.c[fd] == ast.M_REF {
        // a lambda handed to a mutating method may be kept in the receiver
        // (push, set, a field): checked once the arguments are
        let root = cstmt.rootSym(c, c.tr.a[m]);
        let rt = c.tyOf(c.tr.a[m]);
        var ai = 0;
        while root >= 0 && rt >= 0 && ai < c.tr.count(call) {
            let arg = callArg(c, call, ai);
            cexpr.storeCheck(ref c, arg, root, call, rt);
            // only an argument the receiver's type can hold may be kept in
            // it: a sort's comparison lambda is only called (#355)
            if arg >= 0 && c.tyOf(arg) >= 0 && cexpr.holdsType(ref c, rt, c.tyOf(arg), 0) {
                cstmt.addLamLink(ref c, cstmt.pathRoot(c, c.tr.a[m]), arg);
            }
            ai += 1;
        }
    }
    if m >= 0 {
        c.nKind[call] = checker.CK_METHOD;
        if recv >= 0 && c.ty.kind[recv] == types.T_STRUCT && !c.hasFlag(call, checker.NF_SUPER) {
            let sl = virtualSlot(ref c, recv, fd);
            if sl >= 0 {
                ref c.nRef3.set(call, sl);
                ref c.nRef2.set(call, recv);
            }
        }
    }
    t
}

// virtualSlot is the virtual slot fd fills when called on a receiver of
// static type st, or -1 when fd is not a virtual method.
fn virtualSlot(ref checker.Checker c, int st, int fd) : int {
    if !c.ty.sPoly[c.ty.info[st]] || !c.hasSelf(fd) {
        return -1;
    }
    ref c.resolveVirtuals(st);
    let sl = c.ty.slot(st, c.tr.s[fd]);
    if sl < 0 || c.ty.viFn[c.ty.sImpls[c.ty.info[st]][c.ty.slIndex[sl]]] != fd {
        return -1;
    }
    sl
}

fn sigString(ref checker.Checker c, view Cands cands, int i, int recv) : str {
    let fd = cands.fd[i];
    let si = declSig(ref c, fd, cands.env[i], recv);
    var ps = List<str>();
    var k = 0;
    while k * 2 < si.ptypes.len() {
        ref ps.push("{types.modePrefix(si.ptypes[2 * k])}{c.typeStr(si.ptypes[2 * k + 1])} {si.names[k]}");
        k += 1;
    }
    "{c.tr.s[fd]}({checker.joinStrs(ps, ", ")})"
}

// precheck checks non-contextual arguments without an expected type.
fn precheck(ref checker.Checker c, int call) : util.IntMap {
    var pre = util.IntMap.new();
    var i = 0;
    while i < c.tr.count(call) {
        let x = callArg(c, call, i);
        i += 1;
        if cexpr.isContextual(c, x) { continue; }
        let t = cexpr.check(ref c, x, -1);
        ref pre.put(x, t);
    }
    pre
}

// slotArgs returns for each call argument the parameter index; c.outOk
// says whether the arguments fit the parameters.
fn slotArgs(ref checker.Checker c, int call, view List<str> names, view List<int> defaults, bool quiet) : List<int> {
    let na = c.tr.count(call);
    var idx = util.ints(na, 0);
    var used = util.bools(names.len(), false);
    var pos = 0;
    var i = 0;
    while i < na {
        let a = c.tr.kid(call, i);
        let an = argName(c, a);
        if an == "" {
            if pos >= names.len() {
                c.outOk = false;
                return List<int>();
            }
            idx[i] = pos;
            used[pos] = true;
            pos += 1;
            i += 1;
            continue;
        }
        var found = -1;
        var j = 0;
        while j < names.len() {
            if names[j] == an { found = j; }
            j += 1;
        }
        if found < 0 || used[found] {
            c.outOk = false;
            return List<int>();
        }
        idx[i] = found;
        used[found] = true;
        i += 1;
    }
    var j = 0;
    while j < names.len() {
        if !used[j] && defaults[j] < 0 {
            c.outOk = false;
            return List<int>();
        }
        j += 1;
    }
    c.outOk = true;
    idx
}

fn candFits(ref checker.Checker c, int call, view Cands cands, int ci, int recv, view util.IntMap pre) : bool {
    let fd = cands.fd[ci];
    if c.tr.count2(call) > c.typeParamCount(fd) {
        return false;
    }
    let si = declSig(ref c, fd, cands.env[ci], recv);
    let idx = slotArgs(ref c, call, si.names, si.defaults, true);
    if !c.outOk {
        return false;
    }
    let inf = ref c.newEnv();
    var i = 0;
    while i < c.tr.count(call) {
        let x = callArg(c, call, i);
        let pt = si.ptypes[2 * idx[i] + 1];
        i += 1;
        let t = pre.get(x);
        if t >= 0 {
            if c.ty.hasTypeParams(pt) {
                if !ref c.unifyArg(pt, t, inf) && !taskArgFits(ref c, pt, x, t, inf) {
                    return false;
                }
                continue;
            }
            if !cexpr.assignable(ref c, t, pt) && !taskArgFits(ref c, pt, x, t, inf) && !(t == types.K_UINT && c.ty.isNumeric(pt)) {
                return false;
            }
            continue;
        }
        if !contextualFits(ref c, x, pt) {
            return false;
        }
    }
    true
}

fn exactScore(ref checker.Checker c, int call, view Cands cands, int ci, int recv, view util.IntMap pre) : int {
    let si = declSig(ref c, cands.fd[ci], cands.env[ci], recv);
    let idx = slotArgs(ref c, call, si.names, si.defaults, true);
    var s = 0;
    var i = 0;
    while i < c.tr.count(call) {
        let x = callArg(c, call, i);
        let pt = si.ptypes[2 * idx[i] + 1];
        i += 1;
        let t = pre.get(x);
        if t >= 0 && t == pt {
            s += 2;
        }
        if c.tr.kind[x] == ast.N_FLOAT && c.ty.isFloat(pt) {
            s += 1;
        }
        if c.tr.kind[x] == ast.N_INT && c.ty.isInt(pt) {
            s += 1;
        }
    }
    s
}

fn contextualFits(ref checker.Checker c, int e, int pt) : bool {
    let w = cexpr.unwrapWant(c, pt);
    let k = c.tr.kind[e];
    if k == ast.N_INT {
        return (w >= 0 && c.ty.isNumeric(w)) || c.ty.hasTypeParams(pt);
    }
    if k == ast.N_FLOAT {
        return (w >= 0 && c.ty.isFloat(w)) || c.ty.hasTypeParams(pt);
    }
    if k == ast.N_UNARY {
        return contextualFits(ref c, c.tr.b[e], pt);
    }
    if k == ast.N_PAREN {
        return contextualFits(ref c, c.tr.a[e], pt);
    }
    if k == ast.N_NULL {
        if pt >= 0 && (c.ty.kind[pt] == types.T_NULLABLE || c.ty.kind[pt] == types.T_PTR) {
            return true;
        }
        return c.ty.hasTypeParams(pt);
    }
    if k == ast.N_LAMBDA {
        return pt >= 0 && c.ty.kind[pt] == types.T_FUNC && c.ty.listLen(pt) / 2 == c.tr.count(e);
    }
    if k == ast.N_STRUCTLIT {
        return w >= 0 && (c.ty.kind[w] == types.T_STRUCT || c.ty.kind[w] == types.T_CNAMED);
    }
    if k == ast.N_CALL && c.tr.a[e] >= 0 && c.tr.kind[c.tr.a[e]] == ast.N_ENUMSHORT {
        if c.ty.hasTypeParams(pt) { return true; }
        return contextualFits(ref c, c.tr.a[e], pt);
    }
    if k == ast.N_ENUMSHORT {
        if w >= 0 && c.ty.kind[w] == types.T_ENUM {
            ref c.resolveEnum(w);
            return c.ty.variant(w, c.tr.s[e]) >= 0;
        }
        return false;
    }
    true
}

fn taskArgFits(ref checker.Checker c, int pt, int arg, int at, int inf) : bool {
    if c.tr.kind[arg] != ast.N_CALL || c.nInst[arg] < 0 || c.tr.f[c.fiDecl[c.nInst[arg]]] & ast.FN_ASYNC == 0 {
        return false;
    }
    let el = taskElemTmpl(c, pt);
    if el < 0 {
        return false;
    }
    ref c.unify(el, at, inf)
}

// taskElemTmpl returns the element of a (possibly templated) Task<X>.
fn taskElemTmpl(view checker.Checker c, int t) : int {
    if t >= 0 && c.ty.kind[t] == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        let md = c.ty.sMod[si];
        if d >= 0 && c.tr.s[d] == "Task" && md >= 0 && c.mIsStd[md] && c.ty.ll[t] == 1 {
            return c.ty.listAt(t, 0);
        }
    }
    -1
}

// bindArgs matches arguments to parameters, infers type parameters (into
// inf) and checks every argument.
fn bindArgs(ref checker.Checker c, int call, view SigInfo si, int inf) : bool {
    let n = si.ptypes.len() / 2;
    var slots = util.ints(n, -1);
    var refs = util.bools(n, false);
    var pos = 0;
    var okAll = true;
    var variadic = c.l4(call);
    var anyVariadic = false;
    var ai = 0;
    while ai < c.tr.count(call) {
        let a = c.tr.kid(call, ai);
        ai += 1;
        let x = argX(c, a);
        let an = argName(c, a);
        var i = -1;
        if an == "" {
            if pos < n {
                i = pos;
                pos += 1;
            } else if si.variadic {
                var t = cexpr.check(ref c, x, -1);
                t = cstmt.defaultType(ref c, x, t);
                if t == types.K_F32 {
                    ref c.setConv(x, types.K_F64); // C default promotion
                }
                ref variadic.push(x);
                anyVariadic = true;
                continue;
            } else {
                ref c.errf(x, "too many arguments (expected {n})");
                cexpr.check(ref c, x, -1);
                okAll = false;
                continue;
            }
        } else {
            var j = 0;
            while j < si.names.len() {
                if si.names[j] == an { i = j; }
                j += 1;
            }
            if i < 0 {
                ref c.errf(x, "no parameter named {an}");
                cexpr.check(ref c, x, -1);
                okAll = false;
                continue;
            }
        }
        if slots[i] >= 0 {
            ref c.errf(x, "parameter {si.names[i]} given twice");
            okAll = false;
            continue;
        }
        slots[i] = x;
        refs[i] = argRef(c, a);
    }
    if anyVariadic { ref c.setL4(call, variadic); }
    // defaults
    var isDefault = util.bools(n, false);
    var i = 0;
    while i < n {
        if slots[i] < 0 {
            if si.defaults[i] >= 0 {
                slots[i] = ref c.cloneExpr(si.defaults[i]);
                isDefault[i] = true;
            } else {
                var nm = si.names[i];
                if nm == "" { nm = "#{i + 1}"; }
                ref c.errf(call, "missing argument {nm}");
                okAll = false;
            }
        }
        i += 1;
    }
    // pass 1: non-contextual
    i = 0;
    while i < n {
        let a = slots[i];
        let pt0 = si.ptypes[2 * i + 1];
        i += 1;
        if a < 0 || isDefault[i - 1] || cexpr.isContextual(c, a) { continue; }
        var w = ref c.subst(pt0, inf);
        if si.softEnv >= 0 && c.ty.hasTypeParams(w) { w = ref c.subst(w, si.softEnv); }
        if c.ty.hasTypeParams(w) || taskElemTmpl(c, w) >= 0 {
            w = -1;
        }
        let t = cexpr.check(ref c, a, w);
        if c.tr.kind[a] == ast.N_CALL && c.nInst[a] >= 0 && c.tr.f[c.fiDecl[c.nInst[a]]] & ast.FN_ASYNC != 0 && !c.hasFlag(a, NF_AWAITDIRECT) {
            let el = taskElemTmpl(c, pt0);
            if el >= 0 {
                ref c.unify(el, t, inf);
                ref c.setFlag(a, checker.NF_LAZYTASK);
                // a lazy task is spawned too: no view advice for its
                // parameters, which it must take by value (#289)
                cstmt.stateSet(ref c, "cexpr:fnval{c.fiDecl[c.nInst[a]]}", 1);
                let tt = cexpr.taskType(ref c, t, a);
                ref c.setTy(a, tt);
                let sp = ref c.tr.node(ast.N_SPAWN, c.tr.pos[a]);
                c.tr.a[sp] = a;
                ref c.grow();
                ref c.setTy(sp, c.tyOf(a));
                ref c.nRef2.set(sp, -c.spawns.len() - 1);
                ref c.spawns.push(sp);
                continue;
            }
        }
        if c.ty.hasTypeParams(pt0) {
            let dt = cstmt.defaultType(ref c, a, t);
            if !ref c.unifyArg(pt0, dt, inf) {
                let sp = ref c.subst(pt0, inf);
                ref c.errf(a, "argument of type {c.typeStr(t)} does not match parameter type {c.typeStr(sp)}");
                okAll = false;
            }
        }
    }
    // pass 2: contextual non-lambdas
    i = 0;
    while i < n {
        let a = slots[i];
        let pt0 = si.ptypes[2 * i + 1];
        i += 1;
        if a < 0 || isDefault[i - 1] || !cexpr.isContextual(c, a) { continue; }
        if c.tr.kind[a] == ast.N_LAMBDA { continue; }
        var w = ref c.subst(pt0, inf);
        if si.wantEnv >= 0 && c.ty.hasTypeParams(w) { w = ref c.subst(w, si.wantEnv); }
        if c.ty.hasTypeParams(w) {
            w = -1;
        }
        var t = cexpr.check(ref c, a, w);
        // a list literal for a List<T> parameter: T from its elements, then
        // the literal checked again as that List (first([1, 2]))
        if w < 0 && c.tr.kind[a] == ast.N_LISTLIT && t >= 0 && c.ty.kind[t] == types.T_ARRAY && c.ty.kind[c.ty.elem[t]] != types.T_ARRAY && isListTmpl(c, pt0) {
            ref c.unify(c.ty.listAt(pt0, 0), c.ty.elem[t], inf);
            let lw = ref c.subst(pt0, inf);
            if !c.ty.hasTypeParams(lw) {
                c.nT[a] = -1;
                t = cexpr.check(ref c, a, lw);
            }
        }
        if c.ty.hasTypeParams(pt0) {
            let dt = cstmt.defaultType(ref c, a, t);
            ref c.unifyArg(pt0, dt, inf);
        }
    }
    // pass 3: lambdas
    i = 0;
    while i < n {
        let a = slots[i];
        let pt0 = si.ptypes[2 * i + 1];
        i += 1;
        if a < 0 || c.tr.kind[a] != ast.N_LAMBDA || isDefault[i - 1] { continue; }
        var w = ref c.subst(pt0, inf);
        if si.wantEnv >= 0 && c.ty.hasTypeParams(w) { w = ref c.subst(w, si.wantEnv); }
        var wf = -1;
        if w >= 0 && c.ty.kind[w] == types.T_FUNC { wf = w; }
        if wf < 0 {
            if !c.ty.hasTypeParams(w) {
                ref c.errf(a, "a lambda cannot be passed as {c.typeStr(w)}");
            }
        }
        let t = cexpr.checkLambda(ref c, a, wf);
        if c.ty.hasTypeParams(pt0) {
            ref c.unify(pt0, t, inf);
        }
    }
    if si.wantEnv >= 0 {
        // what the arguments left open comes from the expected type
        var k = 0;
        while k < c.envNames[si.wantEnv].len() {
            let nm = c.envNames[si.wantEnv][k];
            if c.envGet(inf, nm) < 0 { ref c.envSet(inf, nm, c.envTypes[si.wantEnv][k]); }
            k += 1;
        }
    }
    for tp in si.tparams {
        if c.envGet(inf, tp) < 0 {
            ref c.errf(call, "cannot infer type parameter {tp}; give it explicitly: <...>");
            ref c.envSet(inf, tp, types.K_VOID);
            okAll = false;
        }
    }
    // final coercions and modes
    ref c.setL1(call, slots);
    var modes = util.ints(n, 0);
    i = 0;
    while i < n {
        let a = slots[i];
        let ii = i;
        i += 1;
        if a < 0 { continue; }
        let pt = ref c.subst(si.ptypes[2 * ii + 1], inf);
        let mode = si.ptypes[2 * ii];
        modes[ii] = mode;
        if isDefault[ii] {
            let src = si.defaults[ii];
            if c.defaulting.contains(src) {
                // checking this default led back to a call that needs it
                // again (fn f(int a = f())): it would expand forever
                ref c.errf(a, "default value of parameter {si.names[ii]} depends on itself (it calls a function that needs this default again)");
                continue;
            }
            ref c.defaulting.push(src);
            let saveMod = c.mod;
            let saveScope = c.scope;
            let saveEnv = c.env;
            let saveSelf = c.selfType;
            if si.defMod >= 0 { c.mod = si.defMod; }
            c.scope = -1;
            c.env = inf;
            c.selfType = si.defSelf;
            cexpr.check(ref c, a, pt);
            cexpr.coerce(ref c, a, pt, false);
            ref c.defaulting.pop();
            c.mod = saveMod;
            c.scope = saveScope;
            c.env = saveEnv;
            c.selfType = saveSelf;
            continue;
        }
        if c.tr.kind[a] == ast.N_CALL && c.hasFlag(a, checker.NF_LAZYTASK) { continue; }
        if c.tyOf(a) < 0 {
            cexpr.check(ref c, a, pt);
        }
        if mode != ast.M_VALUE && cvirt.structUpcast(c, c.tyOf(a), pt) {
            // a struct passed by address as a struct it extends
            ref c.setConv(a, pt);
        } else if mode == ast.M_VIEW && viewOfShared(ref c, a, pt) {
            // a Shared<T> handle passed as a view T: the value it holds
        } else if mode == ast.M_VIEW && viewOfSharedOpt(ref c, a, pt) {
            // a Shared<T>? passed as a view T?: null, or the value it holds
        } else if mode == ast.M_REF && refs[ii] && cstmt.isPlaceExpr(c, a) && refOfShared(ref c, a, pt) {
            // a Shared<T> place passed by ref as a T: the object it points
            // to, which a let or view handle does not fix (#775, #776)
            cstmt.noteChange(ref c, a, call, ii);
            cstmt.checkIterChangeByHandle(ref c, a, call, ii);
            continue;
        } else {
            // a view argument is read in place, not handed on
            let saveView = c.cwViewArg;
            c.cwViewArg = mode == ast.M_VIEW;
            cexpr.coerce(ref c, a, pt, false);
            c.cwViewArg = saveView;
        }
        if mode == ast.M_REF {
            if !refs[ii] {
                ref c.errf(a, "parameter {si.names[ii]} takes a reference: pass `ref {cexpr.exprName(c, a)}`");
            }
            // the callee may store any value of the parameter's type, so a
            // ranged place must not widen to its base type through ref
            let at = c.tyOf(a);
            if at >= 0 && pt >= 0 && at != pt && c.ty.kind[at] == types.T_RANGED {
                ref c.errf(a, "type mismatch: expected {c.typeStr(pt)}, got {c.typeStr(at)} (a ref {c.typeStr(pt)} parameter can store values outside {cexpr.rangeDesc(c, at)})");
            }
            if !cstmt.isPlaceExpr(c, a) {
                ref c.errf(a, "only variables, fields and elements can be passed by ref");
            } else {
                // a ref T parameter can't store null; a ref T? one could
                if !c.ty.isNullable(pt) || !cnarrow.narrowedWhole(ref c, a, a, "pass by ref") {
                    cstmt.checkMutablePlace(ref c, a, a, "pass by ref");
                }
                cstmt.noteChange(ref c, a, call, ii);
                cstmt.checkIterChangeByRef(ref c, a, call, ii, a);
            }
        } else {
            if refs[ii] {
                ref c.errf(a, "parameter {si.names[ii]} is not a ref parameter; remove `ref`");
            }
        }
    }
    ref c.setL2(call, modes);
    let places = refPlaces(c, call);
    if c.iterating.len() > 0 || c.slices.len() > 0 {
        if c.nKind[call] == checker.CK_CLOSURE { cstmt.checkLambdaCallChanges(ref c, c.nRef3.get(call), call); }
        for a in c.l1(call) {
            if a >= 0 && c.tyOf(a) >= 0 && c.ty.kind[c.tyOf(a)] == types.T_FUNC { cstmt.checkLambdaCallChanges(ref c, a, a); }
        }
    }
    cstmt.checkRefAliases(ref c, places, call);
    // a lambda handed to a call next to a ref argument may be kept in it
    // (slot = f, ref l.push(f) in the callee), as for a mutating method's
    // receiver: checked as a store into that argument (#442)
    for p in places {
        let root = cstmt.rootSym(c, p);
        let pt = c.tyOf(p);
        if root < 0 || pt < 0 { continue; }
        for a in c.l1(call) {
            if a < 0 || a == p || c.tyOf(a) < 0 || !cexpr.holdsType(ref c, pt, c.tyOf(a), 0) { continue; }
            cexpr.storeCheck(ref c, a, root, call, pt);
            cstmt.addLamLink(ref c, cstmt.pathRoot(c, p), a);
        }
    }
    let views = viewPlaces(c, call);
    cstmt.checkViewRefAliases(ref c, call, views, places, false);
    for v in views { cstmt.noteSharedView(ref c, call, v); }
    cstmt.checkLambdaArgAliases(ref c, c.l1(call), places, call, "ref");
    cstmt.checkLambdaArgAliases(ref c, c.l1(call), views, call, "view");
    cstmt.checkClosureArgAliases(ref c, call, places, "ref");
    cstmt.checkClosureArgAliases(ref c, call, views, "view");
    okAll
}

// viewOfShared reports whether argument a, a Shared<T> handle, is passed
// to a view parameter of type pt (T, or a struct T extends) and notes the
// handle's deref for argVal, which passes the address of the value. A view
// only reads, so the handle's object is passed as it is, without a copy;
// a ref parameter still needs the place itself (`ref h.field` or a method).
fn viewOfShared(ref checker.Checker c, int a, int pt) : bool {
    let at = c.tyOf(a);
    if at < 0 || pt < 0 || at == pt || cvirt.stdHandle(ref c, at) != "Shared" { return false; }
    let et = c.out1;
    if et != pt && !cvirt.structUpcast(c, et, pt) { return false; }
    let d = findMethodQuiet(ref c, at, "deref");
    if d < 0 { return false; }
    ref c.viewDeref.put(a, d);
    true
}

// viewOfSharedOpt reports whether argument a, a Shared<T>? (or Shared<T>), is passed to
// a view T? parameter pt, and notes the handle's deref for argVal, which
// passes null, or the object's bytes as a T? the callee reads (#775).
fn viewOfSharedOpt(ref checker.Checker c, int a, int pt) : bool {
    let at = c.tyOf(a);
    if at < 0 || pt < 0 || at == pt || c.ty.kind[pt] != types.T_NULLABLE { return false; }
    // a Shared<T> is a present one
    let ht = c.ty.kind[at] == types.T_NULLABLE ? c.ty.elem[at] : at;
    if cvirt.stdHandle(ref c, ht) != "Shared" || c.out1 != c.ty.elem[pt] { return false; }
    let d = findMethodQuiet(ref c, ht, "deref");
    if d < 0 { return false; }
    ref c.viewOptDeref.put(a, d);
    true
}

// refOfShared reports whether argument a, a Shared<T> place, is passed to
// a ref T parameter pt, and notes the handle's deref for argVal, which
// passes the object's address (#775).
fn refOfShared(ref checker.Checker c, int a, int pt) : bool {
    let at = c.tyOf(a);
    if at < 0 || pt < 0 || at == pt || cvirt.stdHandle(ref c, at) != "Shared" || c.out1 != pt { return false; }
    let d = findMethodQuiet(ref c, at, "deref");
    if d < 0 { return false; }
    ref c.viewDeref.put(a, d);
    true
}

// isListTmpl reports whether t is List<...> of a type still holding type
// parameters (a generic function's List<T> parameter).
fn isListTmpl(view checker.Checker c, int t) : bool {
    t >= 0 && c.ty.kind[t] == types.T_STRUCT && c.ty.sDecl[c.ty.info[t]] == c.listDecl && c.ty.ll[t] == 1 && c.ty.hasTypeParams(t)
}

// viewPlaces lists the places a call passes to view parameters: the
// callee reads them through their address, so a ref argument of the same
// call that holds one can free or move what it reads (#218).
fn viewPlaces(view checker.Checker c, int call) : List<int> {
    var r = List<int>();
    let slots = c.l1(call);
    let modes = c.l2(call);
    var i = 0;
    while i < slots.len() && i < modes.len() {
        let a = slots[i];
        if a >= 0 && modes[i] == ast.M_VIEW && cstmt.isPlaceExpr(c, a) { ref r.push(a); }
        i += 1;
    }
    r
}

// refPlaces lists the places a call passes by ref, its receiver first
// when it calls a ref method on one (set once its arguments are checked).
fn refPlaces(view checker.Checker c, int call) : List<int> {
    var r = List<int>();
    let slots = c.l1(call);
    let modes = c.l2(call);
    var i = 0;
    while i < slots.len() && i < modes.len() {
        let a = slots[i];
        if a >= 0 && modes[i] == ast.M_REF && cstmt.isPlaceExpr(c, a) { ref r.push(a); }
        i += 1;
    }
    r
}

// ---------------- builtin methods & statics ----------------

fn isBuiltinMethodName(view checker.Checker c, int t, view str name) : bool {
    if name == "str" || name == "hash" { return true; }
    if name == "bytes" {
        return t >= 0 && c.ty.kind[t] == types.T_STRUCT && c.ty.sPacked[c.ty.info[t]];
    }
    false
}

// builtinMethod handles methods every type has: x.str(), x.hash(),
// packed.bytes(); c.outOk says whether it applies.
fn builtinMethod(ref checker.Checker c, int call, int m, int recv, int want) : int {
    let name = c.tr.s[m];
    if name == "str" {
        if c.tr.count(call) != 0 {
            c.outOk = false;
            return -1;
        }
        c.nKind[call] = checker.CK_BUILTIN;
        ref c.nStr.set(call, "str");
        ref c.nRecv.set(call, c.tr.a[m]);
        ref c.nMode.set(call, ast.M_VIEW);
        c.outOk = true;
        return types.K_STR;
    }
    if name == "hash" {
        if c.tr.count(call) != 0 || !cexpr.hasEq(ref c, recv) {
            c.outOk = false;
            return -1;
        }
        c.nKind[call] = checker.CK_BUILTIN;
        ref c.nStr.set(call, "hash");
        ref c.nRecv.set(call, c.tr.a[m]);
        ref c.nMode.set(call, ast.M_VIEW);
        c.outOk = true;
        return types.K_U64;
    }
    if name == "bytes" {
        if recv < 0 || c.ty.kind[recv] != types.T_STRUCT || !c.ty.sPacked[c.ty.info[recv]] || c.tr.count(call) != 0 {
            c.outOk = false;
            return -1;
        }
        checkPlainData(ref c, recv, call);
        c.nKind[call] = checker.CK_BUILTIN;
        ref c.nStr.set(call, "bytes");
        ref c.nRecv.set(call, c.tr.a[m]);
        ref c.nMode.set(call, ast.M_VIEW);
        c.outOk = true;
        return ref c.ty.mkArray(c.ty.sSize[c.ty.info[recv]], types.K_U8);
    }
    c.outOk = false;
    -1
}

fn checkPlainData(ref checker.Checker c, int t, int p) : bool {
    let k = c.ty.kind[t];
    if k == types.T_PRIM {
        if t == types.K_STR || t == types.K_VOID {
            ref c.errf(p, "{c.typeStr(t)} is not plain data (packed byte encoding needs fixed-size fields)");
            return false;
        }
        return true;
    }
    if k == types.T_RANGED || k == types.T_DISTINCT {
        return checkPlainData(ref c, c.ty.numBase(t), p);
    }
    if k == types.T_STRUCT {
        ref c.resolveStruct(t);
        let fields = c.ty.sFields[c.ty.info[t]];
        for f in fields {
            if !checkPlainData(ref c, c.ty.fType[f], p) {
                return false;
            }
        }
        return true;
    }
    if k == types.T_ARRAY {
        return checkPlainData(ref c, c.ty.elem[t], p);
    }
    if k == types.T_ENUM {
        ref c.resolveEnum(t);
        if c.ty.hasPayload(t) {
            ref c.errf(p, "{c.typeStr(t)} carries data and is not plain data");
            return false;
        }
        return true;
    }
    ref c.errf(p, "{c.typeStr(t)} is not plain data");
    false
}

// checkEncodable reports types the generated binary encoding cannot handle.
fn checkEncodable(ref checker.Checker c, int t, int p) {
    let k = c.ty.kind[t];
    if k == types.T_PRIM {
        if t == types.K_VOID {
            ref c.errf(p, "void cannot be encoded");
        }
        return;
    }
    if k == types.T_RANGED || k == types.T_DISTINCT { return; }
    if k == types.T_STRUCT {
        if c.ty.n[t] == c.listDecl {
            checkEncodable(ref c, c.ty.listAt(t, 0), p);
            return;
        }
        ref c.resolveStruct(t);
        let fields = c.ty.sFields[c.ty.info[t]];
        for f in fields {
            let ft = c.ty.fType[f];
            if c.ty.kind[ft] == types.T_PTR {
                ref c.errf(p, "{c.typeStr(t)} cannot be sent: field {c.ty.fName[f]} is a raw pointer");
                return;
            }
            checkEncodable(ref c, ft, p);
        }
        return;
    }
    if k == types.T_ENUM {
        ref c.resolveEnum(t);
        let vs = c.ty.enumVariants(t);
        for v in vs {
            let fs = c.ty.vFields[v];
            for f in fs { checkEncodable(ref c, c.ty.fType[f], p); }
        }
        return;
    }
    if k == types.T_NULLABLE {
        checkEncodable(ref c, c.ty.elem[t], p);
        return;
    }
    if k == types.T_TUPLE {
        let es = c.ty.listOf(t);
        for e in es { checkEncodable(ref c, e, p); }
        return;
    }
    if k == types.T_ARRAY {
        checkEncodable(ref c, c.ty.elem[t], p);
        return;
    }
    ref c.errf(p, "{c.typeStr(t)} cannot be encoded (pointers and functions have no wire form)");
}

fn preludeType(ref checker.Checker c, str name, int p) : int {
    let s = c.lookupIn(c.prelude, name);
    if s < 0 || c.syKind[s] != checker.S_TYPE {
        ref c.errf(p, "std type {name} is not available");
        return types.K_VOID;
    }
    ref c.typeFromSym(s, List<int>(), p)
}

// builtinStatic: T.wrap/clamp/check for numeric & ranged types, T.fromBytes;
// c.outOk says whether it applies.
fn builtinStatic(ref checker.Checker c, int call, int m, int t, int want) : int {
    let name = c.tr.s[m];
    if name == "wrap" || name == "clamp" || name == "check" {
        if !c.ty.isNumeric(t) {
            c.outOk = false;
            return -1;
        }
        if c.ty.kind[t] == types.T_DISTINCT {
            c.outOk = false;
            return -1;
        }
        if name == "wrap" && !c.ty.isInt(t) {
            ref c.errf(m, "wrap is only defined for integer types");
        }
        if name == "wrap" {
            if c.ty.kind[t] == types.T_RANGED {
                ref c.errf(m, "ranged types cannot wrap; use clamp or check");
            }
        }
        c.nKind[call] = checker.CK_BUILTIN;
        ref c.nStr.set(call, name);
        c.nRef[call] = t;
        if c.tr.count(call) != 1 {
            ref c.errf(call, "{c.typeStr(t)}.{name} takes one value");
            checkArgsLoose(ref c, call);
            c.outOk = true;
            return t;
        }
        let x = callArg(c, call, 0);
        var xt = cexpr.check(ref c, x, -1);
        if xt == types.K_UINT || xt == types.K_UFLOAT {
            if c.ty.isFloat(t) || xt == types.K_UFLOAT {
                cexpr.setLitType(ref c, x, types.K_F64);
            } else if cstmt.bigDecimalLit(c, x, 0) >= 0 {
                // above int's maximum: the value it says, as u64
                cexpr.setLitType(ref c, x, types.K_U64);
            } else {
                cexpr.setLitType(ref c, x, types.K_I64);
            }
            xt = c.tyOf(x);
        }
        if !c.ty.isNumeric(xt) {
            ref c.errf(x, "{c.typeStr(t)}.{name} needs a number, got {c.typeStr(xt)}");
        }
        var fin = List<int>();
        ref fin.push(x);
        ref c.setL1(call, fin);
        if name == "check" {
            let re = preludeType(ref c, "RangeError", m);
            let r = ref c.mkResult(t, re, m);
            c.outOk = true;
            return r;
        }
        c.outOk = true;
        return t;
    }
    if name == "fromBytes" {
        if c.ty.kind[t] != types.T_STRUCT || !c.ty.sPacked[c.ty.info[t]] {
            c.outOk = false;
            return -1;
        }
        checkPlainData(ref c, t, call);
        c.nKind[call] = checker.CK_BUILTIN;
        ref c.nStr.set(call, "fromBytes");
        c.nRef[call] = t;
        if c.tr.count(call) != 1 {
            ref c.errf(call, "fromBytes takes one byte buffer");
            checkArgsLoose(ref c, call);
            c.outOk = true;
            return t;
        }
        let x = callArg(c, call, 0);
        let xt = cexpr.check(ref c, x, -1);
        var ok2 = false;
        if xt >= 0 && c.ty.kind[xt] == types.T_ARRAY && c.ty.elem[xt] == types.K_U8 {
            ok2 = true;
        } else {
            let as = findMethodQuiet(ref c, xt, "asSlice");
            if as >= 0 && sliceElem(c, c.fiRet[as]) == types.K_U8 {
                ok2 = true;
            } else if sliceElem(c, xt) == types.K_U8 {
                ok2 = true;
            }
        }
        if !ok2 {
            ref c.errf(x, "fromBytes needs bytes ([N]u8, Slice<u8> or List<u8>), got {c.typeStr(xt)}");
        }
        var fin = List<int>();
        ref fin.push(x);
        ref c.setL1(call, fin);
        let de = preludeType(ref c, "DecodeError", m);
        let r = ref c.mkResult(t, de, m);
        c.outOk = true;
        return r;
    }
    c.outOk = false;
    -1
}

// sliceElem is the element type of std's Slice<T> or MutSlice<T>, or -1.
fn sliceElem(view checker.Checker c, int t) : int {
    if stdSliceKind(c, t) == "" { return -1; }
    c.ty.listAt(t, 0)
}

// readSliceElem is sliceElem for the read-only Slice<T> only.
fn readSliceElem(view checker.Checker c, int t) : int {
    if stdSliceKind(c, t) != "Slice" { return -1; }
    c.ty.listAt(t, 0)
}

// stdSliceKind is "Slice" or "MutSlice" for std's slice types, else "".
fn stdSliceKind(view checker.Checker c, int t) : str {
    if t >= 0 && c.ty.kind[t] == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        let md = c.ty.sMod[si];
        if d >= 0 && md >= 0 && c.mIsStd[md] && c.ty.ll[t] == 1 {
            let n = c.tr.s[d];
            if n == "Slice" || n == "MutSlice" { return n; }
        }
    }
    ""
}

// sliceWidens reports whether a value of type from may be used as a to: a
// MutSlice<T> as a Slice<T> (the same pointer and count, read-only).
fn sliceWidens(view checker.Checker c, int from, int to) : bool {
    stdSliceKind(c, from) == "MutSlice" && stdSliceKind(c, to) == "Slice" && c.ty.listAt(from, 0) == c.ty.listAt(to, 0)
}

// ---------------- intrinsics: mem.* and core.* ----------------

// isCoreIntrinsic reports whether name is a compiler-provided core.*
// function (Go's coreIntrinsics); other core.x names refer to the std core
// module.
fn isCoreIntrinsic(view str name) : bool {
    match name {
        "fmt" => true,
        "fmtQuoted" => true,
        "hash" => true,
        "typeName" => true,
        "fields" => true,
        "checkIndex" => true,
        "checks" => true,
        "strData" => true,
        "strBuf" => true,
        "strLen" => true,
        "makeStr" => true,
        "fnAddr" => true,
        "atomicAdd" => true,
        "atomicXchg" => true,
        "atomicStore" => true,
        "atomicLoad" => true,
        "atomicCas" => true,
        "fsqrt" => true,
        "fabs" => true,
        "mulHi" => true,
        "clz" => true,
        "ctz" => true,
        "bswap" => true,
        "mulWide" => true,
        "addCarry" => true,
        "subBorrow" => true,
        "simdNative" => true,
        "simdLoad" => true,
        "simdStore" => true,
        "simdLoad64" => true,
        "simdStore64" => true,
        "simdAdd" => true,
        "simdSub" => true,
        "simdAnd" => true,
        "simdOr" => true,
        "simdXor" => true,
        "simdShl" => true,
        "simdShr" => true,
        "simdRotl" => true,
        "simdZipLo" => true,
        "simdZipHi" => true,
        "simdLo64" => true,
        "simdHi64" => true,
        "simdLo128" => true,
        "simdHi128" => true,
        "simdCast" => true,
        "simdSra" => true,
        "simdFAdd" => true,
        "simdFSub" => true,
        "simdFMul" => true,
        "simdFDiv" => true,
        "simdFMin" => true,
        "simdFMax" => true,
        "simdFSqrt" => true,
        "simdFAbs" => true,
        "simdFNeg" => true,
        "simdFSplat" => true,
        "cpuid" => true,
        "xgetbv" => true,
        "stackAlloc" => true,
        "bitcast" => true,
        "callPtr" => true,
        "static" => true,
        "encode" => true,
        "decode" => true,
        "shader" => true,
        "includeStr" => true,
        "serialize" => true,
        "deserialize" => true,
        _ => simdVop(name) > 0,
    }
}

// simdVopNames are the core.simd* intrinsics that lower to an IR VOp, at
// the index of its kind (ir.VOP_*: lcall.simdOp).
fn simdVopNames() : List<str> {
    ["", "simdAdd8", "simdAdd16", "simdSub8", "simdSub16", "simdAddSatU8", "simdSubSatU8", "simdAddSatS16", "simdSubSatS16", "simdMul16", "simdMulHiS16", "simdMul32", "simdMadd16", "simdSadU8", "simdMinU8", "simdMaxU8", "simdMinS16", "simdMaxS16", "simdMinS32", "simdMaxS32", "simdMinU32", "simdMaxU32", "simdEq8", "simdEq16", "simdEq32", "simdGtU8", "simdGtS16", "simdGtS32", "simdGtU32", "simdPackS32", "simdPackU16", "simdZipLo8", "simdZipHi8", "simdZipLo16", "simdZipHi16", "simdAbs16", "simdAbs32", "simdShl16", "simdShr16", "simdSra16", "simdGetLo", "simdGetHi", "simdSetLo", "simdSetHi", "simdJoin", "simdShuffle8", "simdSignS16", "simdSignS32", "simdHadd16", "simdHadd32", "simdShrBytes", "simdShlBytes", "", "", "simdAdd64", "simdSub64", "simdMulU32", "simdShl64", "simdShr64", "simdAlignr", "simdSha256Rnds2", "simdSha256Msg1", "simdSha256Msg2", "simdSha256H", "simdSha256H2", "simdSha256Su0", "simdSha256Su1", "simdClmulLo", "simdClmulHi", "simdAesEnc", "simdAesEncLast", "simdAese", "simdAesmc"]
}

// simdVop is the VOp kind of intrinsic core.name (simdVopNames), or 0.
fn simdVop(view str name) : int {
    if !name.startsWith("simd") { return 0; }
    for i, n in simdVopNames() {
        if i > 0 && n == name { return i; }
    }
    0
}

fn typeArg(ref checker.Checker c, int call, int i) : int {
    if i < c.tr.count2(call) {
        return ref c.resolveType(c.tr.kid2(call, i));
    }
    -1
}

// intrinsicCall's closures (args, needUnsafe, ptrArg, intArg) as helpers.

fn intrArgs(ref checker.Checker c, int call, view str mod, view str name, int n) : bool {
    if c.tr.count(call) != n {
        ref c.errf(call, "{mod}.{name} takes {n} argument(s)");
        checkArgsLoose(ref c, call);
        return false;
    }
    true
}

fn intrNeedUnsafe(ref checker.Checker c, int call, view str mod, view str name) {
    if c.unsafeN == 0 {
        ref c.errf(call, "{mod}.{name} requires unsafe");
    }
}

fn intrPtrArg(ref checker.Checker c, int call, int i, int elem) : int {
    let x = callArg(c, call, i);
    var w = -1;
    if elem >= 0 {
        w = ref c.ty.mkPtr(elem);
    }
    let t = cexpr.check(ref c, x, w);
    if w >= 0 {
        cexpr.coerce(ref c, x, w, false);
    }
    if t < 0 || c.ty.kind[t] != types.T_PTR {
        ref c.errf(x, "expected a pointer, got {c.typeStr(t)}");
        return types.K_VOID;
    }
    c.ty.elem[t]
}

// simdLanes is the number of lanes of t if it is a struct the core.simd*
// intrinsics take, else 0: four or eight u32 (or i32) fields and nothing
// else, 16 or 32 bytes that live in one SIMD register (std.core's u32x4
// and u32x8).
fn simdLanes(ref checker.Checker c, int t) : int {
    if t < 0 || c.ty.kind[t] != types.T_STRUCT { return 0; }
    ref c.resolveStruct(t);
    let si = c.ty.info[t];
    if c.ty.sPoly[si] || c.ty.sLive[si] >= 0 || c.ty.sPacked[si] { return 0; }
    let fs = c.ty.structFields(t);
    if fs.len() != 4 && fs.len() != 8 { return 0; }
    for f in fs {
        let ft = c.ty.fType[f];
        if ft != types.K_U32 && ft != types.K_I32 { return 0; }
    }
    fs.len()
}

// simdFloatLanes is the lane count of a float SIMD struct: 4 for four f32
// fields (f32x4: the IR's F32X4), 2 for two f64 fields (f64x2: F64X2); 0
// for any other type.
fn simdFloatLanes(ref checker.Checker c, int t) : int {
    if t < 0 || c.ty.kind[t] != types.T_STRUCT { return 0; }
    ref c.resolveStruct(t);
    let si = c.ty.info[t];
    if c.ty.sPoly[si] || c.ty.sLive[si] >= 0 || c.ty.sPacked[si] { return 0; }
    let fs = c.ty.structFields(t);
    let want = if fs.len() == 4 { types.K_F32 } else if fs.len() == 2 { types.K_F64 } else { -1 };
    if want < 0 { return 0; }
    for f in fs {
        if c.ty.fType[f] != want { return 0; }
    }
    fs.len()
}

// simdFloatIntrinsic checks the lane-wise float operations on a float SIMD
// struct T (simdFloatLanes). Each lane is computed exactly as the scalar
// operation (IEEE, no fused multiply-add), so packed code gives the scalar
// code's results.
//
//   core.simdFAdd/FSub/FMul/FDiv/FMin/FMax(T a, T b) : T
//   core.simdFSqrt/FAbs/FNeg(T a) : T
//   core.simdFSplat<T>(f32 or f64 x) : T     x in every lane
//
// FMin and FMax are the scalar min and max lane by lane (a NaN b gives a).
fn simdFloatIntrinsic(ref checker.Checker c, int call, view str mod, view str name) : int {
    if name == "simdFSplat" {
        var t = typeArg(ref c, call, 0);
        let n = simdFloatLanes(ref c, t);
        if n == 0 {
            ref c.errf(call, "core.simdFSplat<T>(x) needs a struct of four f32 or two f64 fields for T");
            t = types.K_VOID;
        }
        c.nRef[call] = t;
        if intrArgs(ref c, call, mod, name, 1) {
            let x = callArg(c, call, 0);
            let et = if n == 2 { types.K_F64 } else { types.K_F32 };
            cexpr.check(ref c, x, et);
            cexpr.coerce(ref c, x, et, false);
        }
        return t;
    }
    let unary = name == "simdFSqrt" || name == "simdFAbs" || name == "simdFNeg";
    if !intrArgs(ref c, call, mod, name, if unary { 1 } else { 2 }) { return types.K_VOID; }
    let x = callArg(c, call, 0);
    let t = cexpr.check(ref c, x, -1);
    if simdFloatLanes(ref c, t) == 0 {
        ref c.errf(x, "core.{name} needs a struct of four f32 or two f64 fields, got {c.typeStr(t)}");
        if !unary { cexpr.check(ref c, callArg(c, call, 1), -1); }
        return t;
    }
    if !unary {
        let y = callArg(c, call, 1);
        cexpr.check(ref c, y, t);
        cexpr.coerce(ref c, y, t, false);
    }
    t
}

// simdIntrinsic checks core.simd*: lane-wise operations on 4 or 8 x
// 32-bit SIMD structs (simdLanes), which the backend keeps in vector
// registers (x86-64: SSE2 for four lanes, AVX2 for eight; arm64: one or
// two NEON registers), and core.cpuid and core.xgetbv, which tell whether
// the CPU running the program has AVX2 (eight-lane code must only run
// after they said so).
//
//   core.simdNative() : bool                  the target has the SIMD unit
//   core.simdLoad<T>(*u8 p) : T               16 or 32 bytes at p (any alignment)
//   core.simdStore(*u8 p, T v)
//   core.simdAdd/Sub/And/Or/Xor(T a, T b) : T
//   core.simdShl/Shr/Rotl(T a, int n) : T     every lane by n (mod 32)
//   core.simdZipLo/ZipHi/Lo64/Hi64(T a, T b) : T   (a0 b0 a1 b1),
//                                             (a2 b2 a3 b3), (a0 a1 b0 b1),
//                                             (a2 a3 b2 b3); of eight lanes,
//                                             in each 128-bit half
//   core.simdLo128/Hi128(T a, T b) : T        eight lanes: (a0..a3 b0..b3),
//                                             (a4..a7 b4..b7)
//   core.simdCast<U>(T a) : U                 the same bits as another SIMD
//                                             struct of as many lanes
//   core.simdSra(T a, int n) : T              arithmetic shift right (mod 32)
//
// and the VOps (simdVopNames; ir.VOP_* has their semantics), which read
// the 16 or 32 bytes as lanes of 8, 16, 32 or 64 bits whatever T's fields:
//   core.simdAdd8/Add16/Sub8/Sub16/AddSatU8/SubSatU8/AddSatS16/SubSatS16/
//     Mul16/MulHiS16/Mul32/Madd16/SadU8/MinU8/MaxU8/MinS16/MaxS16/MinS32/
//     MaxS32/MinU32/MaxU32/Eq8/Eq16/Eq32/GtU8/GtS16/GtS32/GtU32/PackS32/
//     PackU16/ZipLo8/ZipHi8/ZipLo16/ZipHi16/Shuffle8/SignS16/SignS32/
//     Hadd16/Hadd32(T a, T b) : T
//   core.simdAbs16/Abs32(T a) : T
//   core.simdShl16/Shr16/Sra16(T a, int n) : T   every 16-bit lane (mod 16)
//   core.simdAdd64/Sub64/MulU32(T a, T b) : T     64-bit lanes: paddq, psubq,
//                                             and pmuludq (each lane's
//                                             product of a's and b's low
//                                             32 bits)
//   core.simdShl64/Shr64(T a, int n) : T      every 64-bit lane (mod 64)
//   core.simdShrBytes/ShlBytes(T a, int n) : T    each 128-bit half's bytes
//                                             moved down or up by n, a
//                                             constant 0..16 (psrldq,
//                                             pslldq)
//   core.simdLoad64<T>(*u8 p) : T             8 bytes at p in a struct of
//                                             four lanes' low half, the high
//                                             half 0 (movq)
//   core.simdStore64(*u8 p, T v)              v's low 8 bytes (movq)
//   core.simdGetLo/GetHi<U>(T a) : U          a 128-bit half of eight lanes
//                                             as a struct U of four
//   core.simdSetLo/SetHi(T a, U h) : T        a with that half replaced
//   core.simdJoin<T>(U lo, U hi) : T          eight lanes of two halves
//   core.simdAlignr(T a, T b, int n) : T      four lanes: the 16 bytes of b
//                                             (low) then a from byte n on, n
//                                             a constant 0..16 (palignr; ext)
//   core.simdSha256Rnds2(T a, T b, T wk) : T  x86-64's SHA extensions
//   core.simdSha256Msg1/Msg2(T a, T b) : T    (sha256rnds2 with wk as xmm0,
//                                             sha256msg1, sha256msg2)
//   core.simdSha256H/H2/Su1(T a, T b, T c) : T   arm64's SHA2 instructions
//   core.simdSha256Su0(T a, T b) : T          (sha256h, sha256h2, sha256su1,
//                                             sha256su0), a the register
//                                             they write. Each needs a CPU
//                                             that has them (the program
//                                             asks first) and four u32
//                                             lanes; the arm64 ones are
//                                             refused for x86-64 targets
//   core.simdClmulLo/Hi(T a, T b) : T         four lanes: the 128-bit
//                                             carry-less product of a's
//                                             and b's low (high) 64 bits
//                                             (pclmulqdq 0x00, 0x11; pmull,
//                                             pmull2); the CPU must have it
//   core.simdAesEnc/AesEncLast(T a, T k) : T  four lanes: x86-64's aesenc
//                                             and aesenclast, an AES round
//                                             of the state a with key k
//   core.simdAese(T a, T k) : T               arm64's aese (a ^ k, then
//   core.simdAesmc(T a) : T                   SubBytes, ShiftRows) and aesmc
//                                             (MixColumns); refused for
//                                             x86-64. The CPU must have them
//   core.cpuid(u32 leaf, u32 sub, int r) : u32   register r (0..3: eax, ebx,
//                                             ecx, edx) of cpuid; 0 off x86-64
//   core.xgetbv(u32 n) : u32                  the low half of XCR n; 0 off x86-64
fn simdIntrinsic(ref checker.Checker c, int call, view str mod, view str name) : int {
    if name.startsWith("simdF") { return simdFloatIntrinsic(ref c, call, mod, name); }
    if name == "simdNative" {
        intrArgs(ref c, call, mod, name, 0);
        return types.K_BOOL;
    }
    if name == "simdCast" || name == "simdGetLo" || name == "simdGetHi" {
        // a struct of four lanes for a half, of as many as a's for a cast
        var t = typeArg(ref c, call, 0);
        let nt = simdLanes(ref c, t);
        if nt == 0 {
            ref c.errf(call, "core.{name}<T>(x) needs a struct of four or eight u32 fields for T");
            t = types.K_VOID;
        }
        c.nRef[call] = t;
        if intrArgs(ref c, call, mod, name, 1) {
            let x = callArg(c, call, 0);
            let xt = cexpr.check(ref c, x, -1);
            let n = simdLanes(ref c, xt);
            if n == 0 {
                ref c.errf(x, "core.{name} needs a struct of four or eight u32 fields, got {c.typeStr(xt)}");
            } else if name == "simdCast" && nt != 0 && n != nt {
                ref c.errf(x, "core.simdCast<{c.typeStr(t)}> needs a struct of {nt} u32 fields, got {c.typeStr(xt)}");
            } else if name != "simdCast" && (n != 8 || (nt != 0 && nt != 4)) {
                ref c.errf(x, "core.{name}<T>(x) takes x of eight u32 fields to T of four, got {c.typeStr(xt)} to {c.typeStr(t)}");
            }
        }
        return t;
    }
    if name == "simdJoin" {
        var t = typeArg(ref c, call, 0);
        if simdLanes(ref c, t) != 8 {
            ref c.errf(call, "core.simdJoin<T>(lo, hi) needs a struct of eight u32 fields for T");
            t = types.K_VOID;
        }
        c.nRef[call] = t;
        if intrArgs(ref c, call, mod, name, 2) {
            for i in 0..2 {
                let x = callArg(c, call, i);
                let xt = cexpr.check(ref c, x, -1);
                if simdLanes(ref c, xt) != 4 { ref c.errf(x, "core.simdJoin needs halves of four u32 fields, got {c.typeStr(xt)}"); }
            }
        }
        return t;
    }
    if name == "simdSetLo" || name == "simdSetHi" {
        if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
        let x = callArg(c, call, 0);
        let t = cexpr.check(ref c, x, -1);
        let h = callArg(c, call, 1);
        let ht = cexpr.check(ref c, h, -1);
        if simdLanes(ref c, t) != 8 {
            ref c.errf(x, "core.{name} needs a struct of eight u32 fields, got {c.typeStr(t)}");
            return types.K_VOID;
        }
        if simdLanes(ref c, ht) != 4 { ref c.errf(h, "core.{name} needs a half of four u32 fields, got {c.typeStr(ht)}"); }
        return t;
    }
    if name == "simdAbs16" || name == "simdAbs32" {
        if !intrArgs(ref c, call, mod, name, 1) { return types.K_VOID; }
        let x = callArg(c, call, 0);
        let t = cexpr.check(ref c, x, -1);
        if simdLanes(ref c, t) == 0 {
            ref c.errf(x, "core.{name} needs a struct of four or eight u32 fields, got {c.typeStr(t)}");
            return types.K_VOID;
        }
        return t;
    }
    if name == "simdLoad" {
        intrNeedUnsafe(ref c, call, mod, name);
        var t = typeArg(ref c, call, 0);
        if simdLanes(ref c, t) == 0 && simdFloatLanes(ref c, t) == 0 {
            ref c.errf(call, "core.simdLoad<T>(p) needs a struct of four or eight u32 fields, four f32 or two f64 for T");
            t = types.K_VOID;
        }
        c.nRef[call] = t;
        if intrArgs(ref c, call, mod, name, 1) { intrPtrArg(ref c, call, 0, -1); }
        return t;
    }
    if name == "simdLoad64" {
        intrNeedUnsafe(ref c, call, mod, name);
        var t = typeArg(ref c, call, 0);
        if simdLanes(ref c, t) != 4 {
            ref c.errf(call, "core.simdLoad64<T>(p) needs a struct of four u32 fields for T");
            t = types.K_VOID;
        }
        c.nRef[call] = t;
        if intrArgs(ref c, call, mod, name, 1) { intrPtrArg(ref c, call, 0, -1); }
        return t;
    }
    if name == "simdStore64" {
        intrNeedUnsafe(ref c, call, mod, name);
        if intrArgs(ref c, call, mod, name, 2) {
            intrPtrArg(ref c, call, 0, -1);
            let x = callArg(c, call, 1);
            let t = cexpr.check(ref c, x, -1);
            if simdLanes(ref c, t) != 4 { ref c.errf(x, "core.simdStore64 needs a struct of four u32 fields, got {c.typeStr(t)}"); }
        }
        return types.K_VOID;
    }
    if name == "simdStore" {
        intrNeedUnsafe(ref c, call, mod, name);
        if intrArgs(ref c, call, mod, name, 2) {
            intrPtrArg(ref c, call, 0, -1);
            let x = callArg(c, call, 1);
            let t = cexpr.check(ref c, x, -1);
            if simdLanes(ref c, t) == 0 && simdFloatLanes(ref c, t) == 0 { ref c.errf(x, "core.simdStore needs a struct of four or eight u32 fields, four f32 or two f64, got {c.typeStr(t)}"); }
        }
        return types.K_VOID;
    }
    if name == "simdAlignr" || name.startsWith("simdSha256") || name.startsWith("simdClmul") || name.startsWith("simdAes") { return simdShaIntrinsic(ref c, call, mod, name); }
    if intrArgs(ref c, call, mod, name, 2) {
        let x = callArg(c, call, 0);
        let t = cexpr.check(ref c, x, -1);
        let n = simdLanes(ref c, t);
        if n == 0 {
            ref c.errf(x, "core.{name} needs a struct of four or eight u32 fields, got {c.typeStr(t)}");
            cexpr.check(ref c, callArg(c, call, 1), -1);
            return types.K_VOID;
        }
        if n != 8 && (name == "simdLo128" || name == "simdHi128") {
            ref c.errf(x, "core.{name} needs a struct of eight u32 fields, got {c.typeStr(t)}");
        }
        if name == "simdShrBytes" || name == "simdShlBytes" {
            // one psrldq/pslldq (or ext): the count is the instruction's
            // immediate
            intrIntArg(ref c, call, 1);
            let y = callArg(c, call, 1);
            let cv = cconst.constEval(ref c, y);
            if cv < 0 || c.cvKind[cv] != checker.CV_INT || c.cvI[cv] < 0 || c.cvI[cv] > 16 { ref c.errf(y, "core.{name}'s byte count must be a constant 0..16"); }
        } else if name == "simdShl" || name == "simdShr" || name == "simdRotl" || name == "simdSra" || name == "simdShl16" || name == "simdShr16" || name == "simdSra16" || name == "simdShl64" || name == "simdShr64" {
            intrIntArg(ref c, call, 1);
        } else {
            let y = callArg(c, call, 1);
            cexpr.check(ref c, y, t);
            cexpr.coerce(ref c, y, t, false);
        }
        return t;
    }
    types.K_VOID
}

// simdShaIntrinsic checks core.simdAlignr, the carry-less multiplies and
// the SHA-256 and AES instructions
// (simdIntrinsic): one (aesmc), two or three operands of one struct of
// four u32 lanes, alignr's byte count a constant 0..16, and the arm64
// ones only for arm64 (x86-64 has no fallback for them; arm64 scalarizes
// x86-64's).
fn simdShaIntrinsic(ref checker.Checker c, int call, view str mod, view str name) : int {
    let three = name == "simdAlignr" || name == "simdSha256Rnds2" || name == "simdSha256H" || name == "simdSha256H2" || name == "simdSha256Su1";
    let n = if three { 3 } else if name == "simdAesmc" { 1 } else { 2 };
    if !intrArgs(ref c, call, mod, name, n) { return types.K_VOID; }
    let x = callArg(c, call, 0);
    let t = cexpr.check(ref c, x, -1);
    if simdLanes(ref c, t) != 4 {
        ref c.errf(x, "core.{name} needs a struct of four u32 fields, got {c.typeStr(t)}");
        for i in 1..n { cexpr.check(ref c, callArg(c, call, i), -1); }
        return types.K_VOID;
    }
    let alignr = name == "simdAlignr";
    let vecs = if alignr { 2 } else { n };
    for i in 1..vecs {
        let y = callArg(c, call, i);
        cexpr.check(ref c, y, t);
        cexpr.coerce(ref c, y, t, false);
    }
    if alignr {
        intrIntArg(ref c, call, 2);
        let y = callArg(c, call, 2);
        let cv = cconst.constEval(ref c, y);
        if cv < 0 || c.cvKind[cv] != checker.CV_INT || c.cvI[cv] < 0 || c.cvI[cv] > 16 { ref c.errf(y, "core.{name}'s byte count must be a constant 0..16"); }
    }
    let arm = name == "simdSha256H" || name == "simdSha256H2" || name == "simdSha256Su0" || name == "simdSha256Su1" || name == "simdAese" || name == "simdAesmc";
    if arm && c.targetArch() != "arm64" { ref c.errf(call, "core.{name} is an arm64 instruction; this target is {c.targetArch()}"); }
    t
}

// cpuIntrinsic checks core.cpuid(leaf, sub, r) and core.xgetbv(n)
// (simdIntrinsic); r must be a constant 0..3.
fn cpuIntrinsic(ref checker.Checker c, int call, view str mod, view str name) : int {
    let n = if name == "cpuid" { 3 } else { 1 };
    if !intrArgs(ref c, call, mod, name, n) { return types.K_U32; }
    var k = 0;
    while k < n {
        let x = callArg(c, call, k);
        if k == 2 {
            intrIntArg(ref c, call, 2);
            if c.tr.kind[x] != ast.N_INT || c.tr.a[x] < 0 || c.tr.a[x] > 3 { ref c.errf(x, "core.cpuid's register must be a literal 0..3 (eax, ebx, ecx, edx)"); }
        } else {
            cexpr.check(ref c, x, types.K_U32);
            cexpr.coerce(ref c, x, types.K_U32, false);
        }
        k += 1;
    }
    types.K_U32
}

fn intrIntArg(ref checker.Checker c, int call, int i) {
    let x = callArg(c, call, i);
    cexpr.check(ref c, x, types.K_I64);
    cexpr.coerce(ref c, x, types.K_I64, false);
}

fn intrinsicCall(ref checker.Checker c, int call, str mod, str name, int want) : int {
    c.nKind[call] = checker.CK_BUILTIN;
    ref c.nStr.set(call, "{mod}.{name}");
    let t = intrinsicBody(ref c, call, mod, name, want);
    // Go's deferred setFinal: the arguments are appended to call.Final
    var fin = c.l1(call);
    var i = 0;
    while i < c.tr.count(call) {
        ref fin.push(callArg(c, call, i));
        i += 1;
    }
    ref c.setL1(call, fin);
    t
}

// intrinsicBody is intrinsicCall's body before its deferred setFinal.
fn intrinsicBody(ref checker.Checker c, int call, str mod, str name, int want) : int {
    if mod == "mem" {
        if name == "alloc" || name == "allocZeroed" {
            intrNeedUnsafe(ref c, call, mod, name);
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "mem.{name} needs a type: mem.{name}<T>(n)");
                t = types.K_U8;
            }
            c.nRef[call] = t;
            if intrArgs(ref c, call, mod, name, 1) {
                intrIntArg(ref c, call, 0);
            }
            return ref c.ty.mkPtr(t);
        }
        if name == "realloc" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
            let t = typeArg(ref c, call, 0);
            let el = intrPtrArg(ref c, call, 0, t);
            intrIntArg(ref c, call, 1);
            c.nRef[call] = el;
            return ref c.ty.mkPtr(el);
        }
        if name == "free" {
            intrNeedUnsafe(ref c, call, mod, name);
            if intrArgs(ref c, call, mod, name, 1) {
                intrPtrArg(ref c, call, 0, -1);
            }
            return types.K_VOID;
        }
        if name == "write" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 3) { return types.K_VOID; }
            let el = intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrIntArg(ref c, call, 1);
            let x2 = callArg(c, call, 2);
            cexpr.check(ref c, x2, el);
            cexpr.coerce(ref c, x2, el, false);
            return types.K_VOID;
        }
        if name == "read" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
            let el = intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrIntArg(ref c, call, 1);
            return el;
        }
        if name == "drop" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
            intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrIntArg(ref c, call, 1);
            return types.K_VOID;
        }
        if name == "copy" || name == "move" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 3) { return types.K_VOID; }
            let el = intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrPtrArg(ref c, call, 1, el);
            intrIntArg(ref c, call, 2);
            return types.K_VOID;
        }
        if name == "zero" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
            intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrIntArg(ref c, call, 1);
            return types.K_VOID;
        }
        if name == "offset" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 2) { return types.K_VOID; }
            let el = intrPtrArg(ref c, call, 0, typeArg(ref c, call, 0));
            intrIntArg(ref c, call, 1);
            return ref c.ty.mkPtr(el);
        }
        if name == "cast" {
            intrNeedUnsafe(ref c, call, mod, name);
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "mem.cast<T>(p) needs a target type");
                t = types.K_U8;
            }
            c.nRef[call] = t;
            if intrArgs(ref c, call, mod, name, 1) {
                intrPtrArg(ref c, call, 0, -1);
            }
            return ref c.ty.mkPtr(t);
        }
        if name == "null" {
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                t = types.K_U8;
            }
            c.nRef[call] = t;
            intrArgs(ref c, call, mod, name, 0);
            return ref c.ty.mkPtr(t);
        }
        if name == "isNull" {
            if intrArgs(ref c, call, mod, name, 1) {
                intrPtrArg(ref c, call, 0, -1);
            }
            return types.K_BOOL;
        }
        if name == "addr" {
            intrNeedUnsafe(ref c, call, mod, name);
            if !intrArgs(ref c, call, mod, name, 1) { return types.K_VOID; }
            let x0 = callArg(c, call, 0);
            let t = cexpr.check(ref c, x0, -1);
            if !cstmt.isPlaceExpr(c, x0) {
                ref c.errf(call, "mem.addr needs a variable, field or element");
            }
            return ref c.ty.mkPtr(t);
        }
        if name == "size" || name == "align" {
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "mem.{name}<T>() needs a type");
                t = types.K_U8;
            }
            c.nRef[call] = t;
            intrArgs(ref c, call, mod, name, 0);
            return types.K_I64;
        }
        if name == "needsDrop" {
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                t = types.K_U8;
            }
            c.nRef[call] = t;
            intrArgs(ref c, call, mod, name, 0);
            return types.K_BOOL;
        }
        if name == "take" {
            if !intrArgs(ref c, call, mod, name, 1) { return types.K_VOID; }
            let x0 = callArg(c, call, 0);
            let t = cexpr.check(ref c, x0, -1);
            if !cstmt.isPlaceExpr(c, x0) {
                ref c.errf(call, "mem.take needs a variable, field or element");
            } else {
                if !cnarrow.narrowedWhole(ref c, x0, call, "move out of") {
                    cstmt.checkMutablePlace(ref c, x0, call, "move out of");
                    cstmt.noteChange(ref c, x0, -1, -1);
                }
            }
            return t;
        }
        if name == "forget" {
            intrNeedUnsafe(ref c, call, mod, name);
            if intrArgs(ref c, call, mod, name, 1) {
                cexpr.check(ref c, callArg(c, call, 0), -1);
            }
            return types.K_VOID;
        }
    }
    if mod == "core" {
        if name == "fmt" {
            // core.fmt(ref StrBuf b, view T v, str spec)
            if !intrArgs(ref c, call, mod, name, 3) { return types.K_VOID; }
            cexpr.check(ref c, callArg(c, call, 0), -1);
            let x1 = callArg(c, call, 1);
            let t1 = cexpr.check(ref c, x1, -1);
            cstmt.defaultType(ref c, x1, t1);
            let x2 = callArg(c, call, 2);
            cexpr.check(ref c, x2, types.K_STR);
            cexpr.coerce(ref c, x2, types.K_STR, false);
            return types.K_VOID;
        }
        if name == "hash" {
            if !intrArgs(ref c, call, mod, name, 1) { return types.K_U64; }
            let x0 = callArg(c, call, 0);
            let t0 = cexpr.check(ref c, x0, -1);
            cstmt.defaultType(ref c, x0, t0);
            return types.K_U64;
        }
        if name == "typeName" {
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                t = types.K_VOID;
            }
            c.nRef[call] = t;
            intrArgs(ref c, call, mod, name, 0);
            return types.K_STR;
        }
        if name == "fields" {
            // core.fields<T>() : str, T's field layout for library code
            // that fills structs from outside data (std.db.sqlite)
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "core.fields<T>() needs a type");
                t = types.K_VOID;
            }
            c.nRef[call] = t;
            intrArgs(ref c, call, mod, name, 0);
            return types.K_STR;
        }
        if name == "fmtQuoted" {
            if !intrArgs(ref c, call, mod, name, 3) { return types.K_VOID; }
            cexpr.check(ref c, callArg(c, call, 0), -1);
            let x1 = callArg(c, call, 1);
            let t1 = cexpr.check(ref c, x1, -1);
            cstmt.defaultType(ref c, x1, t1);
            let x2 = callArg(c, call, 2);
            cexpr.check(ref c, x2, types.K_STR);
            cexpr.coerce(ref c, x2, types.K_STR, false);
            return types.K_VOID;
        }
        if name == "checkIndex" {
            if intrArgs(ref c, call, mod, name, 2) {
                intrIntArg(ref c, call, 0);
                intrIntArg(ref c, call, 1);
            }
            return types.K_I64;
        }
        if name == "checks" {
            // true unless built with --unchecked: guards run-time checks
            // written in Bismuth (the arena slice generation check)
            intrArgs(ref c, call, mod, name, 0);
            return types.K_BOOL;
        }
        if name == "strData" || name == "strBuf" || name == "strLen" {
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                cexpr.check(ref c, x0, types.K_STR);
                cexpr.coerce(ref c, x0, types.K_STR, false);
            }
            if name == "strLen" {
                return types.K_I64;
            }
            return ref c.ty.mkPtr(types.K_U8);
        }
        if name == "makeStr" {
            intrNeedUnsafe(ref c, call, mod, name);
            if intrArgs(ref c, call, mod, name, 3) {
                intrPtrArg(ref c, call, 0, types.K_U8);
                intrIntArg(ref c, call, 1);
                intrPtrArg(ref c, call, 2, types.K_U8);
            }
            return types.K_STR;
        }
        if name == "fnAddr" {
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                let isId = c.tr.kind[x0] == ast.N_NAME;
                let t = cexpr.check(ref c, x0, -1);
                let sym = if isId { c.nSym[x0] } else { -1 };
                if !isId || sym < 0 || c.syKind[sym] != checker.S_FUNC {
                    ref c.errf(call, "core.fnAddr needs a function name");
                } else if t >= 0 && c.ty.kind[t] == types.T_FUNC && (c.syFn[sym] < 0 || c.tr.f[c.syFn[sym]] & ast.FN_EXPORTC == 0) {
                    // an export c fn takes structs by value with the C ABI
                    let ps = c.ty.listOf(t);
                    var k = 0;
                    while k < ps.len() {
                        if !ref c.scalarType(ps[k + 1]) || ps[k] != ast.M_VALUE {
                            ref c.errf(call, "core.fnAddr needs a function with scalar parameters (C callable)");
                        }
                        k += 2;
                    }
                }
            }
            return ref c.ty.mkPtr(types.K_U8);
        }
        if name == "atomicAdd" || name == "atomicXchg" || name == "atomicStore" || name == "atomicLoad" || name == "atomicCas" {
            intrNeedUnsafe(ref c, call, mod, name);
            let n = match name {
                "atomicLoad" => 1,
                "atomicCas" => 3,
                _ => 2,
            };
            if !intrArgs(ref c, call, mod, name, n) { return types.K_VOID; }
            // a load or store may be of any integer (a device's registers are
            // u32); the rest take 64 bits
            let x0 = callArg(c, call, 0);
            let pt = cexpr.check(ref c, x0, ref c.ty.mkPtr(types.K_I64));
            var et = types.K_I64;
            if pt >= 0 && c.ty.kind[pt] == types.T_PTR && c.ty.isInt(c.ty.elem[pt]) && (name == "atomicLoad" || name == "atomicStore") {
                et = c.ty.elem[pt];
            } else {
                cexpr.coerce(ref c, x0, ref c.ty.mkPtr(types.K_I64), false);
            }
            var k = 1;
            while k < n {
                let x = callArg(c, call, k);
                cexpr.check(ref c, x, et);
                cexpr.coerce(ref c, x, et, false);
                k += 1;
            }
            if name == "atomicLoad" { return et; }
            if name == "atomicStore" { return types.K_VOID; }
            if name == "atomicCas" { return types.K_BOOL; }
            return types.K_I64;
        }
        if name == "fsqrt" || name == "fabs" {
            if !intrArgs(ref c, call, mod, name, 1) { return types.K_F64; }
            let x0 = callArg(c, call, 0);
            var t = cexpr.check(ref c, x0, -1);
            if t == types.K_UFLOAT {
                t = cstmt.defaultType(ref c, x0, t);
            }
            if !c.ty.isFloat(t) {
                ref c.errf(call, "core.{name} needs a float");
            }
            return t;
        }
        if name == "clz" || name == "ctz" || name == "bswap" {
            // the zero bits above the highest one bit or below the lowest
            // (the width for 0), and the bytes reversed, of an integer
            if !intrArgs(ref c, call, mod, name, 1) { return types.K_I64; }
            let x0 = callArg(c, call, 0);
            var t = cexpr.check(ref c, x0, -1);
            if t == types.K_UINT { t = cstmt.defaultType(ref c, x0, t); }
            if !c.ty.isInt(t) { ref c.errf(call, "core.{name} needs an integer, got {c.typeStr(t)}"); }
            return if name == "bswap" { t } else { types.K_I64 };
        }
        if name == "mulHi" || name == "mulWide" || name == "addCarry" || name == "subBorrow" {
            // 64-bit limb arithmetic: mulHi(a, b) is the high half of the
            // 128-bit product, mulWide(a, b) is (hi, lo), addCarry(a, b, c)
            // is (sum, carry) and subBorrow(a, b, c) is (diff, borrow)
            let n = if name == "addCarry" || name == "subBorrow" { 3 } else { 2 };
            if intrArgs(ref c, call, mod, name, n) {
                var k = 0;
                while k < n {
                    let x = callArg(c, call, k);
                    cexpr.check(ref c, x, types.K_U64);
                    cexpr.coerce(ref c, x, types.K_U64, false);
                    k += 1;
                }
            }
            if name == "mulHi" { return types.K_U64; }
            var ts = List<int>();
            ref ts.push(types.K_U64);
            ref ts.push(types.K_U64);
            return ref c.ty.mkTuple(ts);
        }
        if name.startsWith("simd") { return simdIntrinsic(ref c, call, mod, name); }
        if name == "cpuid" || name == "xgetbv" { return cpuIntrinsic(ref c, call, mod, name); }
        if name == "bitcast" {
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "core.bitcast<T>(x) needs a target type");
                t = types.K_I64;
            }
            c.nRef[call] = t;
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                let a = cexpr.check(ref c, x0, -1);
                // between numbers, the bits of one width only: a wider or
                // narrower value says which bits it means first (u64(x),
                // u32.wrap(x)); a bare literal takes the width it is cast to
                let lit = c.tr.kind[x0] == ast.N_INT || c.tr.kind[x0] == ast.N_FLOAT;
                if !lit && a >= 0 && c.ty.isNumeric(t) && c.ty.isNumeric(a) {
                    let want = types.primSize(c.ty.kindOf(c.ty.numBase(t)));
                    let got = types.primSize(c.ty.kindOf(c.ty.numBase(a)));
                    if want != got {
                        ref c.errf(call, "core.bitcast<{c.ty.show(t)}> takes a value of {want * 8} bits, not a {c.ty.show(a)}: widen or narrow it first (u{want * 8}(x), u{want * 8}.wrap(x))");
                    }
                }
            }
            return t;
        }
        if name == "stackAlloc" {
            intrNeedUnsafe(ref c, call, mod, name);
            if intrArgs(ref c, call, mod, name, 1) {
                let x = callArg(c, call, 0);
                cexpr.check(ref c, x, types.K_I64);
                cexpr.coerce(ref c, x, types.K_I64, false);
            }
            return ref c.ty.mkPtr(types.K_U8);
        }
        if name == "static" {
            intrNeedUnsafe(ref c, call, mod, name);
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "core.static<T>(\"name\") needs a type");
                t = types.K_U8;
            }
            c.nRef[call] = t;
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                if c.tr.kind[x0] != ast.N_STR {
                    ref c.errf(call, "core.static needs a string literal name");
                }
                cexpr.check(ref c, x0, types.K_STR);
            }
            return ref c.ty.mkPtr(t);
        }
        if name == "encode" {
            // core.encode(view T v, ref StrBuf out)
            if intrArgs(ref c, call, mod, name, 2) {
                let x0 = callArg(c, call, 0);
                let t0 = cexpr.check(ref c, x0, -1);
                let t = cstmt.defaultType(ref c, x0, t0);
                checkEncodable(ref c, t, call);
                cexpr.check(ref c, callArg(c, call, 1), -1);
            }
            return types.K_VOID;
        }
        if name == "decode" {
            // core.decode<T>(*u8 p, int n, ref int pos) : T ! DecodeError
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "core.decode<T>(p, n, ref pos) needs a type");
                t = types.K_I64;
            }
            c.nRef[call] = t;
            checkEncodable(ref c, t, call);
            if intrArgs(ref c, call, mod, name, 3) {
                intrPtrArg(ref c, call, 0, types.K_U8);
                intrIntArg(ref c, call, 1);
                cexpr.check(ref c, callArg(c, call, 2), types.K_I64);
            }
            let de = preludeType(ref c, "DecodeError", call);
            return ref c.mkResult(t, de, call);
        }
        if name == "serialize" {
            // core.serialize(view T v, ref W w): w's write methods for v (check_serde.go)
            if intrArgs(ref c, call, mod, name, 2) {
                let x0 = callArg(c, call, 0);
                let t0 = cexpr.check(ref c, x0, -1);
                let t = cstmt.defaultType(ref c, x0, t0);
                let wt = cexpr.check(ref c, callArg(c, call, 1), -1);
                cserde.checkSerde(ref c, t, wt, false, call);
            }
            return types.K_VOID;
        }
        if name == "deserialize" {
            // core.deserialize<T>(ref R r) : T ! DecodeError, from r's read methods
            var t = typeArg(ref c, call, 0);
            if t < 0 {
                ref c.errf(call, "core.deserialize<T>(ref r) needs a type");
                t = types.K_I64;
            }
            c.nRef[call] = t;
            if intrArgs(ref c, call, mod, name, 1) {
                let rt = cexpr.check(ref c, callArg(c, call, 0), -1);
                cserde.checkSerde(ref c, t, rt, true, call);
            }
            let de = preludeType(ref c, "DecodeError", call);
            return ref c.mkResult(t, de, call);
        }
        if name == "callPtr" {
            intrNeedUnsafe(ref c, call, mod, name);
            if intrArgs(ref c, call, mod, name, 2) {
                intrPtrArg(ref c, call, 0, -1);
                intrPtrArg(ref c, call, 1, -1);
            }
            return ref c.ty.mkPtr(types.K_U8);
        }
        if name == "includeStr" {
            // core.includeStr("path"): the file's text, read at compile
            // time from a path relative to the file holding the call
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                cexpr.check(ref c, x0, types.K_STR);
                if c.tr.kind[x0] != ast.N_STR {
                    ref c.errf(call, "core.includeStr needs a string literal path");
                } else {
                    let rel = c.tr.s[x0];
                    let path = if fpath.isAbs(rel) { rel } else { fpath.join(fpath.dir(c.fileOf(call)), rel) };
                    match fs.readText(path) {
                        Ok(text) => {
                            if !validUtf8(text) {
                                ref c.errf(call, "core.includeStr: {rel} is not UTF-8 text");
                            }
                            let cv = ref c.constStr(text);
                            ref c.includeStrs.put(call, cv);
                        },
                        Err(e) => ref c.errf(call, "core.includeStr: cannot read {path}: {e}"),
                    }
                }
            }
            return types.K_STR;
        }
        if name == "shader" {
            // core.shader(f): the shader stage f, compiled at compile time
            let t = preludeType(ref c, "ShaderCode", call);
            if intrArgs(ref c, call, mod, name, 1) {
                let x0 = callArg(c, call, 0);
                cexpr.check(ref c, x0, -1);
                let fi = shaderFnOf(c, x0);
                if fi < 0 {
                    ref c.errf(call, "core.shader needs the name of a function marked @vertex, @fragment or @compute");
                } else if !isShaderStage(c, c.fiDecl[fi]) {
                    ref c.errf(call, "core.shader: {c.tr.s[c.fiDecl[fi]]} is not a shader stage; mark it @vertex, @fragment or @compute(x, y, z)");
                }
            }
            return t;
        }
    }
    ref c.errf(call, "unknown intrinsic {mod}.{name}");
    checkArgsLoose(ref c, call);
    ref c.setL1(call, List<int>());
    types.K_VOID
}

// validUtf8 reports whether s is well-formed UTF-8 (no overlong forms,
// surrogates or code points past U+10FFFF).
fn validUtf8(view str s) : bool {
    let n = s.len();
    var i = 0;
    while i < n {
        let b = int(s.byteAt(i));
        if b < 128 {
            i += 1;
            continue;
        }
        var k = 0;
        var lo = 128;
        var hi = 191;
        if b >= 194 && b <= 223 {
            k = 1;
        } else if b >= 224 && b <= 239 {
            k = 2;
            if b == 224 { lo = 160; }
            if b == 237 { hi = 159; }
        } else if b >= 240 && b <= 244 {
            k = 3;
            if b == 240 { lo = 144; }
            if b == 244 { hi = 143; }
        } else {
            return false;
        }
        var j = 1;
        while j <= k {
            if i + j >= n { return false; }
            let cb = int(s.byteAt(i + j));
            let l = if j == 1 { lo } else { 128 };
            let h = if j == 1 { hi } else { 191 };
            if cb < l || cb > h { return false; }
            j += 1;
        }
        i += k + 1;
    }
    true
}

// shaderFnOf returns the function an expression names (core.shader's
// argument), or -1 (a port of shader_lower.go's shaderFnOf).
fn shaderFnOf(view checker.Checker c, int x) : int {
    let k = c.tr.kind[x];
    if k == ast.N_NAME {
        let s = c.nSym[x];
        if s >= 0 && c.syKind[s] == checker.S_FUNC { return c.nInst[x]; }
        return -1;
    }
    if k == ast.N_FIELD {
        let s = c.nSym[x];
        if c.nKind[x] == checker.MK_MODULE && s >= 0 && c.syKind[s] == checker.S_FUNC { return c.nInst[x]; }
        return -1;
    }
    if k == ast.N_PAREN { return shaderFnOf(c, c.tr.a[x]); }
    -1
}

// isShaderStage reports whether fd has a stage attribute (the ok result of
// shader_build.go's stageOf).
fn isShaderStage(view checker.Checker c, int fd) : bool {
    var i = 0;
    while i < c.tr.count2(fd) {
        let a = c.tr.kid2(fd, i);
        let n = c.tr.s[a];
        if n == "vertex" || n == "fragment" || n == "compute" { return true; }
        i += 1;
    }
    false
}

// ---------------------------------------------------------------- @allocator

// checkAllocator picks the struct every allocation goes through: the
// program's @allocator struct, or std's BismuthAllocator for
// --allocator=bismuth. Its static functions alloc, allocZeroed, realloc
// and free must have the C library's shapes. c.allocT is the struct, or
// -1 for the C library's heap.
fn checkAllocator(ref checker.Checker c) {
    c.allocT = -1;
    var found = -1;
    for m in c.userMods() {
        for f in c.mFiles[m] {
            var di = 0;
            while di < c.tr.count(f) {
                let d = c.tr.kid(f, di);
                di += 1;
                if c.tr.kind[d] != ast.N_STRUCT || !hasAttrNamed(c, d, "allocator") { continue; }
                if found >= 0 {
                    ref c.errf(d, "a program has one @allocator: {c.tr.s[found]} is one already");
                    continue;
                }
                found = d;
            }
        }
    }
    var t = -1;
    // the web's default: Bismuth's allocator unless the program has one
    if c.allocOpt == "web" { c.allocOpt = if found >= 0 { "" } else { "bismuth" }; }
    if c.allocOpt == "bismuth" {
        if found >= 0 {
            ref c.errf(found, "@allocator {c.tr.s[found]} and --allocator=bismuth both pick the allocator; drop one");
            return;
        }
        t = preludeType(ref c, "BismuthAllocator", -1);
    } else if found >= 0 {
        if c.typeParamCount(found) > 0 {
            ref c.errf(found, "an @allocator struct cannot be generic");
            return;
        }
        t = ref c.instStruct(found, List<int>());
    } else {
        return;
    }
    let u8p = ref c.ty.mkPtr(types.K_U8);
    let List<int> size = [types.K_I64];
    let List<int> ptr = [u8p];
    let List<int> both = [u8p, types.K_I64];
    var ok = allocatorFn(ref c, t, found, "alloc", size, u8p, "fn alloc(int size) : *u8");
    ok = allocatorFn(ref c, t, found, "allocZeroed", size, u8p, "fn allocZeroed(int size) : *u8") && ok;
    ok = allocatorFn(ref c, t, found, "realloc", both, u8p, "fn realloc(*u8 p, int size) : *u8") && ok;
    ok = allocatorFn(ref c, t, found, "free", ptr, types.K_VOID, "fn free(*u8 p)") && ok;
    ref c.drain();
    if ok { c.allocT = t; }
}

fn hasAttrNamed(view checker.Checker c, int d, view str name) : bool {
    var i = 0;
    while i < c.tr.count2(d) {
        if c.tr.s[c.tr.kid2(d, i)] == name { return true; }
        i += 1;
    }
    false
}

// allocatorFn checks that t has the static function name with these
// parameter types and result.
fn allocatorFn(ref checker.Checker c, int t, int at, str name, view List<int> params, int ret, str want) : bool {
    let cs = staticCands(ref c, t, name);
    if cs.fd.len() == 1 && c.typeParamCount(cs.fd[0]) == 0 {
        let fi = ref c.instFn(cs.fd[0], cs.env[0], selfFor(cs, 0, t), cs.fd[0]);
        let ps = c.fiPTypes[fi];
        var same = ps.len() == 2 * params.len() && c.fiRet[fi] == ret;
        var i = 0;
        while same && i < params.len() {
            same = ps[2 * i] == ast.M_VALUE && ps[2 * i + 1] == params[i];
            i += 1;
        }
        if same { return true; }
    }
    ref c.errf(at, "@allocator {c.typeStr(t)} needs the static function `{want}`");
    false
}
