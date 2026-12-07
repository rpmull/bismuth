// mgo.analyze: facts about the Go program the emitter needs before it
// writes a line: which methods change their receiver, which slice and map
// parameters a callee writes through, which functions may return nil, which
// package variables are ever changed, and which functions run as goroutines.

import mgo.goast;
import mgo.gotypes;
import mgo.model;

struct Facts {
    // "fi:i": parameter i of function fi is written through (elements, keys)
    Map<str, bool> refParams = Map<str, bool>();
    // "fi:i": parameter i of function fi is reassigned or appended to
    Map<str, bool> ownParams = Map<str, bool>();
    // functions started with `go f(...)`
    Map<int, bool> goTargets = Map<int, bool>();
    // package variables ("pkg.name") that some code changes
    Map<str, bool> mutatedVars = Map<str, bool>();
}

// Go methods of std types that change their receiver.
fn isStdMutator(view str name) : bool {
    match name {
        "WriteString" | "WriteByte" | "WriteRune" | "Write" | "Reset" | "Grow" | "Add" | "Done" | "Lock" | "Unlock" | "RLock" | "RUnlock" | "Store" | "Swap" => true,
        _ => false,
    }
}

fn rootName(view goast.Tree t, int n) : str {
    if n < 0 { return ""; }
    let k = t.kindOf(n);
    if k == goast.E_IDENT { return t.textOf(n); }
    if k == goast.E_SEL || k == goast.E_INDEX || k == goast.E_PAREN || k == goast.E_STAR || k == goast.E_SLICE { return rootName(t, t.kid(n, 0)); }
    if k == goast.E_UNARY && t.textOf(n) == "*" { return rootName(t, t.kid(n, 0)); }
    ""
}

// writesThrough: is n an index/field place under root (x[i], x.f[i], x[k].f)?
fn writesThrough(view goast.Tree t, int n) : bool {
    let k = t.kindOf(n);
    k == goast.E_INDEX || k == goast.E_SEL || k == goast.E_STAR
}

// methodMutates reports what a call `x.M(...)` does to x: true when M is a
// user method known (so far) to change its pointer receiver, or a std mutator.
fn callMutatesRecv(view model.Program p, view model.FileCtx fc, int call) : str {
    let t = p.tree;
    let f = t.kid(call, 0);
    if t.kindOf(f) != goast.E_SEL { return ""; }
    let x = t.kid(f, 0);
    let name = t.textOf(f);
    if t.kindOf(x) == goast.E_IDENT && fc.aliases.has(t.textOf(x)) { return ""; }
    let root = rootName(t, x);
    if root == "" { return ""; }
    if isStdMutator(name) { return root; }
    // any user method of that name that mutates: the receiver's type is not
    // known here, so a name match across the program is used
    for fs in p.funcs {
        if fs.recv != "" && fs.name == name && fs.mutates { return root; }
    }
    ""
}

// funcMutatesRecv: does body change the receiver named recv?
fn bodyMutates(view model.Program p, view model.FileCtx fc, int n, view str recv) : bool {
    if n < 0 { return false; }
    let t = p.tree;
    let k = t.kindOf(n);
    if k == goast.E_FUNCLIT { return bodyMutates(p, fc, t.kid(n, 1), recv); }
    if k == goast.S_ASSIGN {
        for l in t.nodes[t.kid(n, 0)].kids {
            if rootName(t, l) == recv && (t.kindOf(l) != goast.E_IDENT || t.textOf(n) != ":=") { return true; }
        }
    }
    if k == goast.S_INCDEC && rootName(t, t.kid(n, 0)) == recv { return true; }
    if k == goast.S_RANGE && t.textOf(n) == "=" {
        if rootName(t, t.kid(n, 0)) == recv || rootName(t, t.kid(n, 1)) == recv { return true; }
    }
    if k == goast.E_CALL {
        if callMutatesRecv(p, fc, n) == recv { return true; }
        let f = t.kid(n, 0);
        if t.kindOf(f) == goast.E_IDENT {
            let fname = t.textOf(f);
            if (fname == "delete" || fname == "copy" || fname == "clear") && t.nodes[n].kids.len() > 1 && rootName(t, t.nodes[n].kids[1]) == recv { return true; }
        }
        if t.kindOf(f) == goast.E_SEL {
            let x = t.kid(f, 0);
            if t.kindOf(x) == goast.E_IDENT && (t.textOf(x) == "sort" || t.textOf(x) == "slices") && t.nodes[n].kids.len() > 1 && rootName(t, t.nodes[n].kids[1]) == recv { return true; }
        }
    }
    if k == goast.E_UNARY && t.textOf(n) == "&" && rootName(t, t.kid(n, 0)) == recv && t.kindOf(t.kid(n, 0)) != goast.E_IDENT { return true; }
    for c in t.nodes[n].kids {
        if bodyMutates(p, fc, c, recv) { return true; }
    }
    false
}

// paramUse classifies how body uses a slice/map parameter: "write" when
// it writes elements or keys, "own" when it reassigns or appends.
fn paramUse(view model.Program p, view model.FileCtx fc, int n, view str name, ref bool write, ref bool own) {
    if n < 0 { return; }
    let t = p.tree;
    let k = t.kindOf(n);
    if k == goast.S_ASSIGN {
        let lhs = t.nodes[t.kid(n, 0)].kids;
        let rhs = t.nodes[t.kid(n, 1)].kids;
        for i, l in lhs {
            if rootName(t, l) != name { continue; }
            if t.kindOf(l) == goast.E_IDENT {
                if t.textOf(n) != ":=" { own = true; }
            } else {
                write = true;
            }
        }
        // x = append(x, ...) keeps the name but owns the storage
    }
    if k == goast.S_INCDEC && rootName(t, t.kid(n, 0)) == name {
        if t.kindOf(t.kid(n, 0)) == goast.E_IDENT { own = true; } else { write = true; }
    }
    if k == goast.E_CALL {
        let f = t.kid(n, 0);
        let args = t.nodes[n].kids;
        if t.kindOf(f) == goast.E_IDENT {
            let fname = t.textOf(f);
            if (fname == "delete" || fname == "copy" || fname == "clear") && args.len() > 1 && rootName(t, args[1]) == name { write = true; }
        }
        if t.kindOf(f) == goast.E_SEL {
            let x = t.kid(f, 0);
            if t.kindOf(x) == goast.E_IDENT && (t.textOf(x) == "sort" || t.textOf(x) == "slices") && args.len() > 1 && rootName(t, args[1]) == name {
                let m = t.textOf(f);
                if m != "Contains" && m != "Index" && m != "Max" && m != "Min" && m != "IsSorted" { write = true; }
            }
        }
        let r = callMutatesRecv(p, fc, n);
        if r == name {
            // x[i].M() or x.M(): through the parameter
            write = true;
        }
    }
    for c in t.nodes[n].kids { paramUse(p, fc, c, name, ref write, ref own); }
}

fn fileCtx(view model.Program p, view model.FuncSig f) : model.FileCtx { p.fctx[f.file] }

fn analyze(ref model.Program p) : Facts {
    var facts = Facts {};
    // receivers: iterate until nothing changes (methods call methods)
    var changed = true;
    var rounds = 0;
    while changed && rounds < 20 {
        changed = false;
        rounds += 1;
        for i in 0..p.funcs.len() {
            let f = p.funcs[i];
            if f.recv == "" || f.mutates || !f.ptrRecv || f.recvName == "" || f.recvName == "_" { continue; }
            let fc = fileCtx(p, f);
            let body = p.tree.kid(f.node, 3);
            if bodyMutates(p, fc, body, f.recvName) {
                p.funcs[i].mutates = true;
                changed = true;
            }
        }
    }
    // parameters
    for i in 0..p.funcs.len() {
        let f = p.funcs[i];
        let fc = fileCtx(p, f);
        let body = p.tree.kid(f.node, 3);
        for j, nm in f.pnames {
            if nm == "" || nm == "_" { continue; }
            var write = false;
            var own = false;
            paramUse(p, fc, body, nm, ref write, ref own);
            let pt = f.ptypes[j];
            let isColl = gotypes.isSlice(pt) || gotypes.isMap(pt);
            if write && isColl && !own { ref facts.refParams.set("{i}:{j}", true); }
            if own || (write && !isColl) { ref facts.ownParams.set("{i}:{j}", true); }
        }
        // nil returns
        if f.rtypes.len() > 0 {
            p.funcs[i].returnsNil = returnsNil(p, body, f.rtypes);
        }
    }
    // goroutine targets and package variable writes
    for i in 0..p.funcs.len() {
        let f = p.funcs[i];
        let fc = fileCtx(p, f);
        scanBody(p, fc, p.tree.kid(f.node, 3), ref facts);
    }
    // a package variable is changed when code outside a local of that name
    // writes it; locals that shadow it are not told apart (conservative)
    for vi in 0..p.vars.len() {
        let v = p.vars[vi];
        let key = "{v.pkg}.{v.name}";
        if facts.mutatedVars.has(key) {
            p.vars[vi].mutated = true;
            p.vars[vi].kind = "global";
            continue;
        }
        let value = v.value;
        if value < 0 {
            p.vars[vi].kind = "global";
            continue;
        }
        p.vars[vi].kind = constValue(p, value) ? "const" : "fn";
    }
    facts
}

fn constValue(view model.Program p, int n) : bool {
    let t = p.tree;
    let k = t.kindOf(n);
    if k == goast.E_INT || k == goast.E_FLOAT || k == goast.E_STR || k == goast.E_CHAR { return true; }
    if k == goast.E_IDENT { return t.textOf(n) == "true" || t.textOf(n) == "false"; }
    if k == goast.E_UNARY && t.textOf(n) == "-" { return constValue(p, t.kid(n, 0)); }
    if k == goast.E_BINARY { return constValue(p, t.kid(n, 0)) && constValue(p, t.kid(n, 1)); }
    if k == goast.E_CALL {
        // errors.New("...") becomes its text
        let f = t.kid(n, 0);
        if t.kindOf(f) == goast.E_SEL && t.textOf(t.kid(f, 0)) == "errors" && t.textOf(f) == "New" { return true; }
    }
    false
}

fn returnsNil(view model.Program p, int n, view List<str> rtypes) : bool {
    if n < 0 { return false; }
    let t = p.tree;
    let k = t.kindOf(n);
    if k == goast.E_FUNCLIT { return false; }
    if k == goast.S_RETURN {
        for i, v in t.nodes[n].kids {
            if i < rtypes.len() && rtypes[i] != "error" && t.kindOf(v) == goast.E_IDENT && t.textOf(v) == "nil" { return true; }
        }
    }
    for c in t.nodes[n].kids {
        if returnsNil(p, c, rtypes) { return true; }
    }
    false
}

fn scanBody(view model.Program p, view model.FileCtx fc, int n, ref Facts facts) {
    if n < 0 { return; }
    let t = p.tree;
    let k = t.kindOf(n);
    if k == goast.S_GO {
        let call = t.kid(n, 0);
        let f = t.kid(call, 0);
        if t.kindOf(f) == goast.E_IDENT {
            let fi = p.funcInfo("{fc.pkg}.{t.textOf(f)}");
            if fi >= 0 { ref facts.goTargets.set(fi, true); }
        }
    }
    var targets = List<int>();
    if k == goast.S_ASSIGN && t.textOf(n) != ":=" {
        for l in t.nodes[t.kid(n, 0)].kids { ref targets.push(l); }
    }
    if k == goast.S_INCDEC { ref targets.push(t.kid(n, 0)); }
    if k == goast.E_CALL {
        let r = callMutatesRecv(p, fc, n);
        if r != "" { ref facts.mutatedVars.set("{fc.pkg}.{r}", true); }
        let f = t.kid(n, 0);
        let args = t.nodes[n].kids;
        if t.kindOf(f) == goast.E_IDENT && (t.textOf(f) == "delete" || t.textOf(f) == "copy") && args.len() > 1 { ref targets.push(args[1]); }
        if t.kindOf(f) == goast.E_SEL && (t.textOf(t.kid(f, 0)) == "sort" || t.textOf(t.kid(f, 0)) == "slices") && args.len() > 1 { ref targets.push(args[1]); }
    }
    if k == goast.E_UNARY && t.textOf(n) == "&" { ref targets.push(t.kid(n, 0)); }
    for x in targets {
        // pkg.Var = ... in another package
        var key = "";
        if t.kindOf(x) == goast.E_SEL && t.kindOf(t.kid(x, 0)) == goast.E_IDENT {
            let pk = fc.aliases.get(t.textOf(t.kid(x, 0)));
            if pk != null { key = "{pk}.{t.textOf(x)}"; }
        }
        if key == "" { key = "{fc.pkg}.{rootName(t, x)}"; }
        ref facts.mutatedVars.set(key, true);
    }
    for c in t.nodes[n].kids { scanBody(p, fc, c, ref facts); }
}
