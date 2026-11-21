// complete: completion candidates for editors (a port of
// compiler/complete.go).

import eanalysis;
import checker;
import types;
import ccall;
import util;
import ast;
import std.io.fs;

// Completion is one candidate name for editor completion.
struct Completion {
    str label;
    int kind;
    str detail;     // signature or type
    str doc;
    // snippet, when set, is an LSP snippet to insert instead of label
    str snippet;
}

// Adder collects completions, skipping repeated labels.
struct Adder {
    List<Completion> out;
    util.StrMap seen;
    bool member;    // member completions also skip names starting with _
}

fn newAdder(bool member) : Adder { Adder { out: List<Completion>(), seen: util.StrMap.new(), member: member } }

impl Adder {
    fn add(ref self, view Completion c) {
        if c.label == "" || self.seen.has(c.label) { return; }
        if self.member && c.label.startsWith("_") { return; }
        if !self.member && c.label == "_" { return; }
        ref self.seen.put(c.label, 1);
        ref self.out.push(c);
    }
}

// memberCompletions lists what can follow the '.' or '?.' token at dot:
// fields and methods of a value, static functions and variants of a type,
// public members of a module. ok is false when the receiver's type is not
// known.
fn memberCompletions(ref eanalysis.Analysis a, view eanalysis.Loc dot, ref bool ok) : List<Completion> {
    ok = false;
    let mi = a.members.get(eanalysis.locKey(dot));
    if mi < 0 { return List<Completion>(); }
    let t = a.memberTypes[mi];
    if t < 0 { return List<Completion>(); }
    var ad = newAdder(true);
    let k = a.c.ty.kind[t];
    if k == types.T_MODULE {
        let md = a.c.ty.n[t];
        for s in scopeSyms(a.c, a.c.mScope[md]) {
            if a.c.syPriv[s] || a.c.syKind[s] == checker.S_MODULE || a.c.syKind[s] == checker.S_CMOD { continue; }
            let e = ref a.symEnt(s);
            if e >= 0 { ref ad.add(entCompletion(a, a.c.syName[s], e)); }
        }
    } else if k == types.T_CMOD {
        for c in cModCompletions(a.c, a.c.ty.n[t]) { ref ad.add(c); }
    } else if k == types.T_TYPEVAL {
        let et = a.c.ty.elem[t];
        if a.c.ty.kind[et] == types.T_ENUM {
            ref a.c.resolveEnum(et);
            for v in a.c.ty.enumVariants(et) {
                let e = ref a.variantEnt(v);
                ref ad.add(entCompletion(a, a.c.ty.vName[v], e));
            }
        }
        methodCompletions(ref a, et, false, ref ad);
    } else if k == types.T_INTRMOD {
        return List<Completion>();
    } else {
        var elem = t;
        if k == types.T_NULLABLE { elem = a.c.ty.elem[t]; }
        valueCompletions(ref a, elem, ref ad, 0);
    }
    // stable: fields first, then variants, then the rest by label
    var out = ad.out;
    var i = 1;
    while i < out.len() {
        var j = i;
        while j > 0 && compLess(out[j], out[j - 1]) {
            let tmp = out[j - 1];
            out[j - 1] = out[j];
            out[j] = tmp;
            j -= 1;
        }
        i += 1;
    }
    ok = true;
    out
}

fn compLess(view Completion x, view Completion y) : bool {
    if x.kind != y.kind { return x.kind == eanalysis.EFIELD || (x.kind == eanalysis.EVARIANT && y.kind != eanalysis.EFIELD); }
    eanalysis.strLess(x.label, y.label)
}

fn valueCompletions(ref eanalysis.Analysis a, int t, ref Adder ad, int depth) {
    let k = a.c.ty.kind[t];
    if k == types.T_STRUCT {
        ref a.c.resolveStruct(t);
        let fs2 = a.c.ty.sFields[a.c.ty.info[t]];
        for f in fs2 {
            if a.c.ty.fPriv[f] && fieldMod(a.c, f, t) != a.main { continue; }
            let e = ref a.fieldEnt(t, f);
            ref ad.add(entCompletion(a, a.c.ty.fName[f], e));
        }
    }
    if k == types.T_TUPLE {
        var i = 0;
        while i < a.c.ty.listLen(t) {
            ref ad.add(Completion { label: "{i}", kind: eanalysis.EFIELD, detail: a.typeText(a.c.ty.listAt(t, i)), doc: "", snippet: "" });
            i += 1;
        }
    }
    methodCompletions(ref a, t, true, ref ad);
    // methods inherited from the structs t extends (add skips names
    // already offered, so overrides are listed once)
    if k == types.T_STRUCT {
        var b = a.c.ty.sBase[a.c.ty.info[t]];
        while b >= 0 {
            methodCompletions(ref a, b, true, ref ad);
            b = a.c.ty.sBase[a.c.ty.info[b]];
        }
    }
    // members reached through deref() (Shared<T>, Weak<T>) and asSlice()
    if depth == 0 {
        for via in ["deref", "asSlice"] {
            let vf = ccall.findMethodQuiet(ref a.c, t, via);
            if vf >= 0 {
                var inner = a.c.fiRet[vf];
                if inner >= 0 && a.c.ty.kind[inner] == types.T_PTR { inner = a.c.ty.elem[inner]; }
                if inner >= 0 { valueCompletions(ref a, inner, ref ad, depth + 1); }
            }
        }
    }
}

// fieldMod is the module that declares field f of struct s.
fn fieldMod(view checker.Checker c, int f, int s) : int {
    let owner = c.ty.fOwner[f];
    if owner >= 0 && c.ty.kind[owner] == types.T_STRUCT { return c.ty.sMod[c.ty.info[owner]]; }
    c.ty.sMod[c.ty.info[s]]
}

fn methodCompletions(ref eanalysis.Analysis a, int t, bool withSelf, ref Adder ad) {
    var names = List<str>();
    var seen = util.StrMap.new();
    var heads = List<str>();
    ref heads.push(a.c.headOf(t));
    ref heads.push("*blanket");
    for h in heads {
        let hi = a.c.headIdx.get(h);
        if hi < 0 { continue; }
        for n in a.c.headNames[hi] {
            if !seen.has(n) {
                ref seen.put(n, 1);
                ref names.push(n);
            }
        }
    }
    let sorted = sortStrs(names);
    for n in sorted {
        var done = false;
        for h in heads {
            if done { break; }
            let mi = a.c.methodEntries(h, n);
            if mi < 0 { continue; }
            let impls = a.c.methodImpls[mi];
            let fns = a.c.methodFns[mi];
            var j = 0;
            while j < fns.len() && !done {
                let fd = fns[j];
                let im = impls[j];
                j += 1;
                if a.c.hasSelf(fd) != withSelf || (a.c.tr.f[fd] & ast.FN_PRIV != 0 && a.c.modOf(fd) != a.main) { continue; }
                if !matchImplQuiet(ref a.c, im, t) { continue; }
                let e = ref a.fnEnt(fd);
                ref ad.add(entCompletion(a, n, e));
                done = true;
            }
        }
    }
}

// matchImplQuiet reports whether impl id applies to t without reporting
// errors.
fn matchImplQuiet(ref checker.Checker c, int id, int t) : bool {
    if id < 0 { return true; }
    let saveN = c.dMsg.len();
    let saveE = c.errors;
    ccall.matchImpl(ref c, id, t);
    let ok = c.outOk;
    while c.dMsg.len() > saveN {
        ref c.dFile.pop();
        ref c.dLine.pop();
        ref c.dCol.pop();
        ref c.dMsg.pop();
        ref c.dWarn.pop();
    }
    c.errors = saveE;
    ok
}

fn mapKeys(view util.StrMap m) : List<str> {
    var out = List<str>();
    var i = 0;
    while i <= m.mask {
        if m.used[i] { ref out.push(m.keys[i]); }
        i += 1;
    }
    out
}

fn cModCompletions(view checker.Checker c, int cm) : List<Completion> {
    var out = List<Completion>();
    for n in mapKeys(c.cst.mods[cm].funcs) { ref out.push(Completion { label: n, kind: eanalysis.ECSYM, detail: "C function", doc: "", snippet: "" }); }
    for n in mapKeys(c.cst.mods[cm].vars) { ref out.push(Completion { label: n, kind: eanalysis.ECSYM, detail: "C variable", doc: "", snippet: "" }); }
    for n in mapKeys(c.cst.mods[cm].typedefs) { ref out.push(Completion { label: n, kind: eanalysis.ETYPE, detail: "C type", doc: "", snippet: "" }); }
    for n in mapKeys(c.cst.mods[cm].macros) { ref out.push(Completion { label: n, kind: eanalysis.ECONST, detail: "C macro", doc: "", snippet: "" }); }
    for n in mapKeys(c.cst.mods[cm].enums) { ref out.push(Completion { label: n, kind: eanalysis.ECONST, detail: "C enum constant", doc: "", snippet: "" }); }
    var i = 1;
    while i < out.len() {
        var j = i;
        while j > 0 && eanalysis.strLess(out[j].label, out[j - 1].label) {
            let tmp = out[j - 1];
            out[j - 1] = out[j];
            out[j] = tmp;
            j -= 1;
        }
        i += 1;
    }
    out
}

// scopeCompletions lists the names visible at l: locals of the enclosing
// function declared before l, the module's declarations and imports, the
// prelude and the primitive types.
fn scopeCompletions(ref eanalysis.Analysis a, view eanalysis.Loc l) : List<Completion> {
    var ad = newAdder(false);
    var inner = -1;
    var i = 0;
    while i < a.scFile.len() {
        if a.scFile[i] == l.file && !eanalysis.locLess(l, a.scStart[i]) && eanalysis.locLess(l, a.scEnd[i]) {
            if inner < 0 || eanalysis.locLess(a.scStart[inner], a.scStart[i]) { inner = i; }
        }
        i += 1;
    }
    if inner >= 0 {
        // later declarations shadow earlier ones
        let locals = a.scLocals[inner];
        var j = locals.len() - 1;
        while j >= 0 {
            let e = locals[j];
            if eanalysis.locLess(a.eDef[e], l) { ref ad.add(entCompletion(a, a.eName[e], e)); }
            j -= 1;
        }
    }
    var mod = -1;
    for m in eanalysis.userMods(a.c) {
        for f in a.c.mFiles[m] {
            if a.astPath(f) == l.file { mod = m; }
        }
    }
    if mod < 0 { mod = a.main; }
    if mod >= 0 && a.c.mScope[mod] >= 0 {
        for s in scopeSyms(a.c, a.c.mScope[mod]) {
            let e = ref a.symEnt(s);
            if e >= 0 { ref ad.add(entCompletion(a, a.c.syName[s], e)); }
        }
    }
    for s in scopeSyms(a.c, a.c.prelude) {
        if a.c.syPriv[s] || a.c.syKind[s] == checker.S_MODULE { continue; }
        let e = ref a.symEnt(s);
        if e >= 0 { ref ad.add(entCompletion(a, a.c.syName[s], e)); }
    }
    for s in scopeSyms(a.c, a.c.universe) {
        let e = ref a.symEnt(s);
        if e >= 0 { ref ad.add(entCompletion(a, a.c.syName[s], e)); }
    }
    ad.out
}

// stdModulesEmb lists the std modules of the embedded std (paths relative
// to std/), in the order std.Source.Modules walks the embedded tree.
fn stdModulesEmb(view List<str> paths) : List<str> {
    var dirs = List<str>();
    var seen = util.StrMap.new();
    var direct = util.StrMap.new();
    for p in paths {
        let slash = util.lastByte(p, 47);
        if slash < 0 { continue; }
        let d = p.sub(0, slash);
        if p.endsWith(".bi") { ref direct.put(d, 1); }
        // every ancestor directory
        var i = 0;
        while i <= d.len() {
            if i == d.len() || d.byteAt(i) == 47 {
                let a = d.sub(0, i);
                if !seen.has(a) {
                    ref seen.put(a, 1);
                    ref dirs.push(a);
                }
            }
            i += 1;
        }
    }
    let sorted = sortWalk(dirs);
    var out = List<str>();
    for d in sorted {
        if direct.has(d) { ref out.push("std.{d.replace("/", ".")}"); }
    }
    out
}

// walkLess orders paths as fs.WalkDir visits them: component by component.
fn walkLess(view str a, view str b) : bool {
    let ap = a.split("/");
    let bp = b.split("/");
    var i = 0;
    while i < ap.len() && i < bp.len() {
        if ap[i] != bp[i] { return eanalysis.strLess(ap[i], bp[i]); }
        i += 1;
    }
    ap.len() < bp.len()
}

fn sortWalk(view List<str> xs) : List<str> {
    var out = xs.clone();
    var a = 1;
    while a < out.len() {
        var b = a;
        while b > 0 && walkLess(out[b], out[b - 1]) {
            let t = out[b - 1];
            out[b - 1] = out[b];
            out[b] = t;
            b -= 1;
        }
        a += 1;
    }
    out
}

// stdModules lists the std modules that can be imported (every directory
// of std with .bi files, as std.Source.Modules walks the embedded tree).
fn stdModules(view str stdDir) : List<str> {
    var out = List<str>();
    walkStd(stdDir, "", ref out);
    out
}

fn walkStd(view str root, view str rel, ref List<str> out) {
    let dir = if rel == "" { "{root}" } else { "{root}/{rel}" };
    match fs.listDir(dir) {
        Ok(names) => {
            if rel != "" {
                for n in names {
                    if n.endsWith(".bi") && !isDir("{dir}/{n}") {
                        ref out.push("std.{rel.replace("/", ".")}");
                        break;
                    }
                }
            }
            for n in names {
                let sub = if rel == "" { "{n}" } else { "{rel}/{n}" };
                if isDir("{root}/{sub}") && embedded(sub) { walkStd(root, sub, ref out); }
            }
        },
        Err(e) => {},
    }
}

// embedded reports whether a std directory is part of the embedded std
// (std/embed.go: every top-level directory but ui/fonts).
fn embedded(view str rel) : bool { rel != "ui/fonts" && !rel.startsWith("ui/fonts/") }

fn isDir(view str p) : bool {
    match fs.listDir(p) {
        Ok(x) => { return true; },
        Err(e) => { return false; },
    }
}

// scopeSyms lists a scope's own symbols by name.
fn scopeSyms(view checker.Checker c, int sc) : List<int> {
    var out = List<int>();
    if sc < 0 { return out; }
    var names = List<str>();
    let m = c.scSyms[sc];
    var i = 0;
    while i <= m.mask {
        if m.used[i] {
            ref names.push(m.keys[i]);
            ref out.push(m.vals[i]);
        }
        i += 1;
    }
    var a = 1;
    while a < out.len() {
        var b = a;
        while b > 0 && eanalysis.strLess(names[b], names[b - 1]) {
            let tn = names[b - 1];
            names[b - 1] = names[b];
            names[b] = tn;
            let ts = out[b - 1];
            out[b - 1] = out[b];
            out[b] = ts;
            b -= 1;
        }
        a += 1;
    }
    out
}

fn sortStrs(view List<str> xs) : List<str> {
    var out = xs.clone();
    var a = 1;
    while a < out.len() {
        var b = a;
        while b > 0 && eanalysis.strLess(out[b], out[b - 1]) {
            let t = out[b - 1];
            out[b - 1] = out[b];
            out[b] = t;
            b -= 1;
        }
        a += 1;
    }
    out
}

fn entCompletion(view eanalysis.Analysis a, view str label, int e) : Completion {
    var c = Completion { label: "{label}", kind: a.eKind[e], detail: a.eSig[e], doc: a.eDoc[e], snippet: "" };
    let k = a.eKind[e];
    if k == eanalysis.EVAR || k == eanalysis.EPARAM || k == eanalysis.EFIELD {
        if a.eType[e] != "" { c.detail = a.eType[e]; }
    } else if k == eanalysis.ETYPE {
        if a.eTypeKind[e] != "" && a.eTypeKind[e] != "prim" { c.detail = "{a.eTypeKind[e]} {a.eName[e]}"; }
    }
    let nl = c.detail.find("\n");
    if nl != null { c.detail = c.detail.sub(0, nl); }
    c
}
