// cnarrow: null narrowing support (a port of narrow.go): which variables
// a region of code can change. The checks are syntactic and by name, so a
// shadowing binding of the same name only makes them more conservative.

import checker;
import types;
import ast;
import util;
import lexer;
import cexpr;
import cstmt;

// inspectAST lists every AST node under root, parents first (Go calls a
// function for each; the port returns them in that order). A node's
// children are its slots a..e that hold nodes (see checker.valueSlots)
// and its two child lists.
fn inspectAST(view checker.Checker c, int root) : List<int> {
    inspectASTOpt(c, root, false)
}

// inspectASTOpt is inspectAST; with ownOnly it does not go into lambdas
// below root (their nodes are left out, the lambda node itself is kept).
fn inspectASTOpt(view checker.Checker c, int root, bool ownOnly) : List<int> {
    var out = List<int>();
    if root < 0 { return out; }
    var stack = List<int>();
    ref stack.push(root);
    while stack.len() > 0 {
        let n = stack[stack.len() - 1];
        ref stack.pop();
        ref out.push(n);
        if ownOnly && n != root && c.tr.kind[n] == ast.N_LAMBDA { continue; }
        // push in reverse so that children come out in slot order
        var kids = List<int>();
        let vs = checker.valueSlots(c.tr.kind[n]);
        if vs & 1 == 0 && c.tr.a[n] >= 0 { ref kids.push(c.tr.a[n]); }
        if vs & 2 == 0 && c.tr.b[n] >= 0 { ref kids.push(c.tr.b[n]); }
        if vs & 4 == 0 && c.tr.c[n] >= 0 { ref kids.push(c.tr.c[n]); }
        if vs & 8 == 0 && c.tr.d.get(n) >= 0 { ref kids.push(c.tr.d.get(n)); }
        if vs & 16 == 0 && c.tr.e.get(n) >= 0 { ref kids.push(c.tr.e.get(n)); }
        var i = 0;
        while i < c.tr.count(n) {
            ref kids.push(c.tr.kid(n, i));
            i += 1;
        }
        i = 0;
        while i < c.tr.count2(n) {
            ref kids.push(c.tr.kid2(n, i));
            i += 1;
        }
        var j = kids.len() - 1;
        while j >= 0 {
            ref stack.push(kids[j]);
            j -= 1;
        }
    }
    out
}

// placeRootName is the variable at the root of a place (x in x.a[i].b),
// or "" when e is not rooted at a name.
fn placeRootName(view checker.Checker c, int e) : str {
    if e < 0 { return ""; }
    let k = c.tr.kind[e];
    if k == ast.N_NAME { return c.tr.s[e]; }
    if k == ast.N_SELF { return "self"; }
    if k == ast.N_FIELD || k == ast.N_INDEX || k == ast.N_PAREN || k == ast.N_REF { return placeRootName(c, c.tr.a[e]); }
    ""
}

// callArgX is a call argument's expression as Go's Arg.X: without its
// name, and without the `ref` of a ref argument (`ref x.f()` stays a
// ref-marked call).
fn callArgX(view checker.Checker c, int a) : int {
    var x = a;
    if c.tr.kind[x] == ast.N_NAMEDARG { x = c.tr.a[x]; }
    if c.tr.kind[x] == ast.N_REF && c.tr.kind[c.tr.a[x]] != ast.N_CALL { return c.tr.a[x]; }
    x
}

// callArgRef reports whether a call argument is passed by ref (Arg.Ref).
fn callArgRef(view checker.Checker c, int a) : bool {
    var x = a;
    if c.tr.kind[x] == ast.N_NAMEDARG { x = c.tr.a[x]; }
    c.tr.kind[x] == ast.N_REF && c.tr.kind[c.tr.a[x]] != ast.N_CALL
}

fn addMutated(view checker.Checker c, int e, ref util.StrMap set) {
    let name = placeRootName(c, e);
    if name != "" { ref set.put(name, 1); }
}

// mutatedNames adds to set the root name of every place the code under n
// can change: assignment targets, ref arguments, receivers of ref-marked
// method calls, `for x in ref xs` and mem.take.
fn mutatedNames(view checker.Checker c, int n, ref util.StrMap set) {
    mutatedNamesOpt(c, n, false, ref set);
}

fn mutatedNamesOpt(view checker.Checker c, int n, bool ownOnly, ref util.StrMap set) {
    for v in inspectASTOpt(c, n, ownOnly) {
        let k = c.tr.kind[v];
        if k == ast.N_ASSIGN {
            addMutated(c, c.tr.b[v], ref set);
        } else if k == ast.N_CALL {
            var i = 0;
            while i < c.tr.count(v) {
                let a = c.tr.kid(v, i);
                if callArgRef(c, a) { addMutated(c, callArgX(c, a), ref set); }
                i += 1;
            }
            let m = c.tr.a[v];
            if m >= 0 && c.tr.kind[m] == ast.N_FIELD {
                if c.tr.f[v] & 1 != 0 { addMutated(c, c.tr.a[m], ref set); }
                let id = c.tr.a[m];
                if id >= 0 && c.tr.kind[id] == ast.N_NAME && c.tr.s[id] == "mem" && c.tr.s[m] == "take" && c.tr.count(v) > 0 {
                    addMutated(c, callArgX(c, c.tr.kid(v, 0)), ref set);
                }
            }
        } else if k == ast.N_UNARY {
            if c.tr.a[v] == lexer.P_AMP { addMutated(c, c.tr.b[v], ref set); }
        } else if k == ast.N_FORRANGE || k == ast.N_FORIN {
            if c.tr.f[v] & ast.FOR_REF != 0 {
                // the first iterator of a range loop is the range itself
                if k == ast.N_FORIN { addMutated(c, c.tr.a[v], ref set); }
                var i = 0;
                while i < c.tr.count(v) {
                    addMutated(c, c.tr.a[c.tr.kid(v, i)], ref set);
                    i += 1;
                }
            }
        }
    }
}

// lambdaMutations adds to set the names the lambdas under root may change
// outside themselves. A lambda assigning one of its own parameters, or
// one of an enclosing lambda's, changes only that lambda's copy, so those
// names are left out (#259: m.lock(s => { s = 1; }) must not stop the
// narrowing of a later local s).
fn lambdaMutations(view checker.Checker c, int root, ref util.StrMap set) {
    var none = util.StrMap.new();
    for n in inspectASTOpt(c, root, true) {
        if c.tr.kind[n] == ast.N_LAMBDA { lambdaMutatedNames(c, n, none, ref set); }
    }
}

fn lambdaMutatedNames(view checker.Checker c, int lam, view util.StrMap outer, ref util.StrMap set) {
    var params = util.StrMap.new();
    var j = 0;
    while j <= outer.mask {
        if outer.used[j] { ref params.put(outer.keys[j], 1); }
        j += 1;
    }
    var i = 0;
    while i < c.tr.count(lam) {
        let pn = c.tr.kid(lam, i);
        if pn >= 0 && c.tr.s[pn] != "" { ref params.put(c.tr.s[pn], 1); }
        i += 1;
    }
    let body = c.tr.a[lam];
    if body < 0 { return; }
    var own = util.StrMap.new();
    mutatedNamesOpt(c, body, true, ref own);
    j = 0;
    while j <= own.mask {
        if own.used[j] && !params.has(own.keys[j]) { ref set.put(own.keys[j], 1); }
        j += 1;
    }
    for n in inspectASTOpt(c, body, true) {
        if n != body && c.tr.kind[n] == ast.N_LAMBDA { lambdaMutatedNames(c, n, params, ref set); }
    }
    if c.tr.kind[body] == ast.N_LAMBDA { lambdaMutatedNames(c, body, params, ref set); }
}

// lambdaMutated reports whether a lambda anywhere in the current function
// may change the variable called name. Lambdas capture by reference, so
// calling one can null a variable between its check and its use.
fn lambdaMutated(ref checker.Checker c, str name) : bool {
    var top = c.cur;
    while top >= 0 && c.cxParent[top] >= 0 { top = c.cxParent[top]; }
    if top < 0 || c.cxInst[top] < 0 { return false; }
    if !c.cxLamMutDone[top] {
        var set = util.StrMap.new();
        let fi = c.cxInst[top];
        var body = c.fiBody[fi];
        if body < 0 && c.fiDecl[fi] >= 0 { body = c.tr.b[c.fiDecl[fi]]; }
        lambdaMutations(c, body, ref set);
        c.cxLamMut[top] = set;
        c.cxLamMutDone[top] = true;
    }
    c.cxLamMut[top].has(name)
}

// lambdaMutatedSym is lambdaMutated for the variable root itself: a
// lambda assigning another variable of the same name (a local of another
// match arm or block) cannot change root, so only lambdas inside the
// block that declares root count (#259). Parameters, and locals whose
// block is not found, keep the function-wide answer.
fn lambdaMutatedSym(ref checker.Checker c, int root) : bool {
    let name = c.syName[root];
    if !lambdaMutated(ref c, name) { return false; }
    let d = c.syPos[root];
    if c.syIsParam[root] || d < 0 || d >= c.tr.kind.len() || c.tr.kind[d] != ast.N_LET { return true; }
    let key = "cnarrow:lammut{d}";
    let u = c.universe;
    let got = c.scPaths[u].get(key);
    if got >= 0 { return got == 1; }
    var top = c.cur;
    while top >= 0 && c.cxParent[top] >= 0 { top = c.cxParent[top]; }
    let fi = c.cxInst[top];
    var body = c.fiBody[fi];
    if body < 0 && c.fiDecl[fi] >= 0 { body = c.tr.b[c.fiDecl[fi]]; }
    var blk = -1;
    for n in inspectAST(c, body) {
        if c.tr.kind[n] != ast.N_BLOCK { continue; }
        var i = 0;
        while i < c.tr.count(n) {
            if c.tr.kid(n, i) == d { blk = n; }
            i += 1;
        }
        if blk >= 0 { break; }
    }
    var res = true;
    if blk >= 0 {
        var set = util.StrMap.new();
        lambdaMutations(c, blk, ref set);
        res = set.has(name);
    }
    ref c.scPaths[u].put(key, if res { 1 } else { 0 });
    res
}

// assignNarrowed handles `x = value` where x is narrowed to non-null: the
// store goes to the nullable variable itself. A value that may be null ends
// the narrowing for the rest of every enclosing region that narrowed x;
// that is only sound when no loop or lambda boundary lies between the
// null check and the assignment (an earlier use in the loop body would
// see the null on the next iteration). v is the N_ASSIGN, id its N_NAME.
fn assignNarrowed(ref checker.Checker c, int v, int id) {
    let s = c.nSym[id];
    let root = c.syNarrowOf[s];
    c.nSym[id] = root;
    ref c.setTy(id, c.syType[root]);
    cstmt.requireMutable(ref c, c.tr.b[v], v);
    let rt = cexpr.check(ref c, c.tr.c[v], c.syType[root]);
    cexpr.coerce(ref c, c.tr.c[v], c.syType[root], false);
    var maybeNull = rt >= 0 && c.ty.kind[rt] == types.T_NULLABLE;
    if rt == types.K_NULL { maybeNull = true; }
    if !maybeNull { return; }
    let name = c.syName[s];
    var scopes = List<int>();
    var sc = c.scope;
    while sc >= 0 {
        let ns = c.scopeGet(sc, name);
        if ns >= 0 {
            if c.syNarrowOf[ns] != root { break; }
            if c.syNarrowCtx[ns] != c.cur || c.cur < 0 || c.syNarrowLoops[ns] != c.cxLoops[c.cur] {
                ref c.errf(v, "cannot assign a nullable value to {name} here: it was checked against null outside this loop or lambda (assign before the null check, or check again after the assignment)");
                return;
            }
            if cstmt.stateGet(c, "cnarrow:late{ns}") > 0 {
                ref c.errf(v, "cannot assign a nullable value to {name} here: a lambda or defer above reads {name} as non-null and could run after this assignment (assign before the null check, or copy {name} into a local for the lambda or defer)");
                return;
            }
            ref scopes.push(sc);
        }
        sc = c.scParent[sc];
    }
    for x in scopes { ref c.scopePut(x, name, root); }
}

fn unparen(view checker.Checker c, int e0) : int {
    var e = e0;
    while e >= 0 && c.tr.kind[e] == ast.N_PAREN { e = c.tr.a[e]; }
    e
}

// narrowedWhole rejects passing a whole narrowed variable where the callee
// could store null into it (a ref T? parameter) or move it out. Writes
// through it (fields, elements, ref methods of T) keep it non-null.
fn narrowedWhole(ref checker.Checker c, int e, int p, str what) : bool {
    let id = unparen(c, e);
    if id < 0 || c.tr.kind[id] != ast.N_NAME || c.nSym[id] < 0 || c.syNarrowOf[c.nSym[id]] < 0 { return false; }
    ref c.errf(p, "cannot {what} {c.tr.s[id]} while it is narrowed to non-null; do it before the null check");
    true
}

// memberSafe reports whether a member access is x?.f (Member.Safe: from
// the parser, or set by the checker).
fn memberSafe(view checker.Checker c, int m) : bool { c.tr.f[m] & 1 != 0 || c.hasFlag(m, checker.NF_SAFE) }

// pathKey names a field path that a null check can narrow: x.a.b through
// plain struct fields, where x is a local variable or a copy parameter of
// the current function. Nothing else can reach such storage except
// through code that names x (assignments, ref arguments, ref method
// calls) or a lambda capturing it; fields reached through an Rc, a ref or
// view parameter, a binding or a pointer may be changed by any call, so
// they are not narrowed. It returns the key ("" for none) and leaves the
// root symbol in c.out1 (-1 for none).
fn pathKey(ref checker.Checker c, int e0) : str {
    var e = e0;
    var names = List<str>();
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_PAREN {
            e = c.tr.a[e];
            continue;
        }
        if k == ast.N_FIELD {
            if c.nKind[e] != checker.MK_FIELD || memberSafe(c, e) || c.nRef[e] < 0 || c.nInst2.get(e) >= 0 || c.nStr.get(e) != "" {
                c.out1 = -1;
                return "";
            }
            ref names.push(c.tr.s[e]);
            e = c.tr.a[e];
            continue;
        }
        break;
    }
    if names.len() == 0 {
        c.out1 = -1;
        return "";
    }
    var s = -1;
    if e >= 0 && (c.tr.kind[e] == ast.N_NAME || c.tr.kind[e] == ast.N_SELF) { s = c.nSym[e]; }
    if s < 0 || c.syKind[s] != checker.S_VAR {
        c.out1 = -1;
        return "";
    }
    while c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    if c.syBinding[s] || c.syParElem[s] || c.syReduce[s] || (c.syIsParam[s] && c.syMode[s] != ast.M_VALUE) || c.syCtx[s] < 0 || c.syCtx[s] != c.cur {
        c.out1 = -1;
        return "";
    }
    var sb = StrBuf.new();
    ref sb.write("{s}");
    var i = names.len() - 1;
    while i >= 0 {
        ref sb.write(".");
        ref sb.write(names[i]);
        i -= 1;
    }
    c.out1 = s;
    sb.str()
}

// nullCheckedPaths is nullChecks for field paths: the members proven
// non-null when cond evaluates to truth.
fn nullCheckedPaths(view checker.Checker c, int cond, bool truth) : List<int> {
    var out = List<int>();
    if cond < 0 { return out; }
    let k = c.tr.kind[cond];
    if k == ast.N_PAREN { return nullCheckedPaths(c, c.tr.a[cond], truth); }
    if k == ast.N_BINARY {
        let op = c.tr.a[cond];
        let l = c.tr.b[cond];
        let r = c.tr.c[cond];
        if (op == lexer.P_ANDAND && truth) || (op == lexer.P_OROR && !truth) {
            // a check on the left holds only while the right side, which
            // runs after it, leaves the path's root alone (#216)
            var mut = util.StrMap.new();
            mutatedNames(c, r, ref mut);
            for x in nullCheckedPaths(c, l, truth) {
                if !mut.has(placeRootName(c, x)) { ref out.push(x); }
            }
            for x in nullCheckedPaths(c, r, truth) { ref out.push(x); }
            return out;
        }
        if (op == lexer.P_NE || op == lexer.P_EQ) && (op == lexer.P_NE) == truth {
            var x = l;
            if c.tr.kind[l] == ast.N_NULL {
                x = r;
            } else if c.tr.kind[r] != ast.N_NULL {
                return out;
            }
            let m = unparen(c, x);
            if m >= 0 && c.tr.kind[m] == ast.N_FIELD { ref out.push(m); }
            return out;
        }
        return out;
    }
    if k == ast.N_UNARY && c.tr.a[cond] == lexer.P_BANG { return nullCheckedPaths(c, c.tr.b[cond], !truth); }
    out
}

// narrowPaths narrows the field paths that cond proves non-null for the
// code in region (the AST the narrowing covers: nodes, -1 entries are
// skipped), unless that code can change the path's root variable: then
// the narrowing would need flow analysis, and the field stays nullable.
fn narrowPaths(ref checker.Checker c, int cond, bool truth, view List<int> region) {
    let ms = nullCheckedPaths(c, cond, truth);
    if ms.len() == 0 { return; }
    var mut = util.StrMap.new();
    var mutDone = false;
    for m in ms {
        let key = pathKey(ref c, m);
        let root = c.out1;
        if key == "" { continue; }
        let t = c.tyOf(m);
        if t < 0 || c.ty.kind[t] != types.T_NULLABLE { continue; }
        if !mutDone {
            mutDone = true;
            for r in region {
                if r >= 0 { mutatedNames(c, r, ref mut); }
            }
        }
        if mut.has(c.syName[root]) || lambdaMutatedSym(ref c, root) { continue; }
        let sc = c.scope;
        c.scHasPaths[sc] = true;
        ref c.scPaths[sc].put(key, c.ty.elem[t]);
    }
}

// narrowedPath gives a member read its narrowed type inside a region where
// a null check covers its path.
fn narrowedPath(ref checker.Checker c, int m, int t) : int {
    if t < 0 || c.ty.kind[t] != types.T_NULLABLE || c.scope < 0 { return t; }
    let key = pathKey(ref c, m);
    if key == "" { return t; }
    var sc = c.scope;
    while sc >= 0 {
        let nt = c.scPaths[sc].get(key);
        if nt >= 0 { return nt; }
        sc = c.scParent[sc];
    }
    t
}
