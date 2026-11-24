// cvirt: struct inheritance and virtual methods (a port of
// check_virtual.go; lowering is in lower_virtual).

import ast;
import types;
import checker;
import cexpr;

// stdHandle reports whether t is std's Shared<T> or Weak<T>: it returns
// "Shared" or "Weak" (or "") and leaves T in c.out1 (-1 for none).
fn stdHandle(ref checker.Checker c, int t) : str {
    c.out1 = -1;
    if t < 0 || c.ty.kind[t] != types.T_STRUCT { return ""; }
    let si = c.ty.info[t];
    let d = c.ty.sDecl[si];
    let m = c.ty.sMod[si];
    if d < 0 || m < 0 || !c.mIsStd[m] || c.ty.ll[t] != 1 { return ""; }
    let n = c.tr.s[d];
    if n == "Shared" || n == "Weak" {
        c.out1 = c.ty.listAt(t, 0);
        return n;
    }
    ""
}

fn handleElem(view checker.Checker c, int t) : int { c.ty.listAt(t, 0) }

// handleUpcast reports whether a Shared<D> (or Weak<D>) may be used as a
// Shared<B> (Weak<B>): D extends B and B has virtual methods.
fn handleUpcast(ref checker.Checker c, int from, int to) : bool {
    let fk = stdHandle(ref c, from);
    let tk = stdHandle(ref c, to);
    if fk == "" || fk != tk { return false; }
    let fe = handleElem(c, from);
    let te = handleElem(c, to);
    structUpcast(c, fe, te) && c.ty.sPoly[c.ty.info[te]]
}

// structUpcast reports whether from is a struct extending the struct to
// (and not to itself).
fn structUpcast(view checker.Checker c, int from, int to) : bool {
    if from < 0 || to < 0 { return false; }
    c.ty.kind[from] == types.T_STRUCT && c.ty.kind[to] == types.T_STRUCT && from != to && c.ty.extends(from, to)
}

// resolveFamilies resolves every non-generic struct of the user's modules,
// and every struct of the loaded std modules that extends another, before
// any function is checked, and checks the virtual methods of each family.
fn resolveFamilies(ref checker.Checker c) {
    var poly = List<int>();
    for m in familyMods(c) {
        c.mod = m;
        let fList1 = c.mFiles[m];
        for f in fList1 {
            var di = 0;
            while di < c.tr.count(f) {
                let sd = c.tr.kid(f, di);
                di += 1;
                if c.tr.kind[sd] != ast.N_STRUCT || c.tr.e.get(sd) >= 0 { continue; }
                if c.mIsStd[m] && c.tr.a[sd] < 0 { continue; }
                let st = ref c.instStruct(sd, List<int>());
                ref c.resolveStruct(st);
                let si = c.ty.info[st];
                if c.ty.sPoly[si] || c.ty.sBase[si] >= 0 { ref poly.push(st); }
            }
        }
        c.mod = -1;
    }
    // generic structs can't have virtual methods (each instance would need
    // its own family)
    var mi = 0;
    while mi < c.methodFns.len() {
        var j = 0;
        while j < c.methodFns[mi].len() {
            let fd = c.methodFns[mi][j];
            let im = c.methodImpls[mi][j];
            let fm = c.modOf(fd);
            if c.tr.f[fd] & ast.FN_VIRTUAL != 0 && im >= 0 && c.typeParamCount(im) > 0 && fm >= 0 && !c.mIsStd[fm] {
                ref c.errf(fd, "a generic struct cannot have virtual methods yet ({c.tr.s[fd]})");
            }
            j += 1;
        }
        mi += 1;
    }
    for st in poly {
        ref c.resolveVirtuals(st);
        ref c.structHooks(st);
        checkInheritedHooks(ref c, st);
        // every method a vtable holds is checked and compiled
        let imList2 = c.ty.sImpls[c.ty.info[st]];
        for im in imList2 {
            if im >= 0 {
                let fd = c.ty.viFn[im];
                ref c.instFn(fd, ref c.newEnv(), c.ty.viOwner[im], fd);
            }
        }
    }
}

// familyMods are the user's modules, then the std modules loaded so far,
// in name order.
fn familyMods(view checker.Checker c) : List<int> {
    var mods = c.userMods();
    var names = List<str>();
    var i = 0;
    while i < c.mName.len() {
        if c.mIsStd[i] { ref names.push(c.mName[i]); }
        i += 1;
    }
    for n in checker.sortStrs(names) {
        let m = c.mods.get("std:{n}");
        if m >= 0 { ref mods.push(m); }
    }
    mods
}

// checkInheritedHooks rejects a struct that would copy a base's state
// without the base's clone.
fn checkInheritedHooks(ref checker.Checker c, int st) {
    let si = c.ty.info[st];
    if c.ty.sBase[si] < 0 || c.ty.sCloneHook[si] >= 0 { return; }
    var b = c.ty.sBase[si];
    while b >= 0 {
        ref c.structHooks(b);
        if c.ty.sCloneHook[c.ty.info[b]] >= 0 {
            let s = c.typeStr(st);
            ref c.errf(c.ty.sDecl[si], "{s} extends {c.typeStr(b)}, which defines clone: {s} needs its own fn clone(view self) : {s}");
            return;
        }
        b = c.ty.sBase[c.ty.info[b]];
    }
}

// abstractReason explains why a struct with required methods can't be
// built ("" when it can).
fn abstractReason(ref checker.Checker c, int st) : str {
    let si = c.ty.info[st];
    if !c.ty.sPoly[si] { return ""; }
    ref c.resolveVirtuals(st);
    if !c.ty.sAbstract[si] { return ""; }
    var i = 0;
    while i < c.ty.sImpls[si].len() {
        let im = c.ty.sImpls[si][i];
        if c.tr.b[c.ty.viFn[im]] < 0 {
            let sl = c.ty.sSlots[si][i];
            return "{c.ty.slName[sl]} is required (declared in {c.typeStr(c.ty.slOwner[sl])} without a body) and {c.typeStr(st)} doesn't define it";
        }
        i += 1;
    }
    ""
}

// checkTypeTest checks `x is T` and `x as T`.
fn checkTypeTest(ref checker.Checker c, int v) : int {
    let x = c.tr.a[v];
    let xt = cexpr.check(ref c, x, -1);
    let target = ref c.resolveType(c.tr.b[v]);
    let isAs = c.tr.c[v] == 1;
    let op = if isAs { "as" } else { "is" };
    if c.ty.kind[target] != types.T_STRUCT {
        ref c.errf(v, "{op} needs a struct type after it");
        return types.K_BOOL;
    }
    ref c.resolveStruct(target);
    c.nRef[v] = target;
    var src = xt;
    var isNull = false;
    if c.ty.kind[xt] == types.T_NULLABLE {
        src = c.ty.elem[xt];
        isNull = true;
        ref c.setFlag(v, checker.NF_NULL);
    }
    if stdHandle(ref c, src) == "Shared" {
        ref c.setFlag(v, checker.NF_HANDLE);
        src = handleElem(c, src);
    } else if isNull {
        ref c.errf(v, "{op} on a nullable value needs a Shared<T>? handle; {cexpr.exprName(c, x)} is {c.typeStr(xt)}");
        return types.K_BOOL;
    } else if isAs {
        ref c.errf(v, "as needs a Shared handle (Shared<T> or Shared<T>?); {cexpr.exprName(c, x)} is {c.typeStr(xt)}. Test a struct with `is`");
        return types.K_BOOL;
    }
    if c.ty.kind[src] != types.T_STRUCT || !c.ty.sPoly[c.ty.info[src]] {
        ref c.errf(v, "{op} needs a struct with virtual methods (or a Shared handle to one); {cexpr.exprName(c, x)} is {c.typeStr(xt)}");
        return types.K_BOOL;
    }
    if !c.ty.extends(target, src) && !c.ty.extends(src, target) {
        let tn = c.typeStr(target);
        ref c.errf(v, "{cexpr.exprName(c, x)} never holds a {tn}: {tn} doesn't extend {c.typeStr(src)}");
    }
    if isAs { return ref c.ty.mkNullable(cexpr.rcOf(ref c, target, v)); }
    types.K_BOOL
}

// satisfiesStruct reports whether bound names a struct (T: Component):
// -1 when it doesn't, else 1 when t is it or extends it and 0 when not.
fn satisfiesStruct(ref checker.Checker c, int t, str bound) : int {
    let s = c.lookupTypeSymQuiet(bound);
    if s < 0 { return -1; }
    let sd = c.syTypeDecl[s];
    if sd < 0 || c.tr.kind[sd] != ast.N_STRUCT || c.tr.e.get(sd) >= 0 { return -1; }
    let b = ref c.instStruct(sd, List<int>());
    ref c.resolveStruct(b);
    if c.ty.kind[t] == types.T_STRUCT && c.ty.extends(t, b) { 1 } else { 0 }
}
