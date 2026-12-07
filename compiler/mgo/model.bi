// mgo.model: what the emitter knows about a Go program: its packages, types,
// functions, methods, constants and package variables, keyed by canonical
// names ("main.Account", "main.Account.Deposit", "geom.Dist"), plus the
// analyses the translation needs (which methods mutate their receiver,
// which types implement each interface, which functions may return nil).

import mgo.goast;
import mgo.gotypes;

struct Field {
    str name = "";
    str ty = "";
    bool embedded = false;
    str doc = "";
}

struct FuncSig {
    str pkg = "";
    str name = "";
    str recv = "";
    str recvName = "";
    bool ptrRecv = false;
    bool mutates = false;
    List<str> pnames = List<str>();
    List<str> ptypes = List<str>();
    bool variadic = false;
    List<str> rnames = List<str>();
    List<str> rtypes = List<str>();
    List<str> tparams = List<str>();
    List<str> tbounds = List<str>();
    int node = -1;
    int file = -1;
    bool returnsNil = false;
    bool usesGlobals = false;
    str biName = "";
}

struct TypeInfo {
    str pkg = "";
    str name = "";
    str kind = "";
    str under = "";
    bool isAlias = false;
    List<Field> fields = List<Field>();
    List<str> methods = List<str>();
    List<str> tparams = List<str>();
    List<str> tbounds = List<str>();
    List<str> imethods = List<str>();
    List<str> isigs = List<str>();
    List<str> iembeds = List<str>();
    List<str> implementors = List<str>();
    bool payloadShared = false;
    bool isConstraint = false;
    bool hasError = false;
    bool hasString = false;
    bool addressed = false;
    int node = -1;
    int file = -1;
    str doc = "";
}

struct ConstInfo {
    str pkg = "";
    str name = "";
    str ty = "";
    int value = -1;
    int iota = 0;
    int file = -1;
    str doc = "";
}

struct VarInfo {
    str pkg = "";
    str name = "";
    str ty = "";
    int value = -1;
    bool mutated = false;
    int file = -1;
    str doc = "";
    str kind = "";
}

struct Pkg {
    str name = "";
    str path = "";
    str dir = "";
    str modPath = "";
    str outRel = "";
    List<int> files = List<int>();
    bool isMain = false;
}

struct FileCtx {
    int file = -1;
    str pkg = "";
    Map<str, str> aliases = Map<str, str>();
    List<str> tparams = List<str>();
}

struct Program {
    goast.Tree tree = goast.Tree {};
    List<goast.File> files = List<goast.File>();
    List<FileCtx> fctx = List<FileCtx>();
    List<Pkg> pkgs = List<Pkg>();
    Map<str, int> pkgByName = Map<str, int>();
    Map<str, int> pkgByPath = Map<str, int>();
    List<TypeInfo> types = List<TypeInfo>();
    Map<str, int> typeIdx = Map<str, int>();
    List<FuncSig> funcs = List<FuncSig>();
    Map<str, int> funcIdx = Map<str, int>();
    List<ConstInfo> consts = List<ConstInfo>();
    Map<str, int> constIdx = Map<str, int>();
    List<VarInfo> vars = List<VarInfo>();
    Map<str, int> varIdx = Map<str, int>();
    List<str> notes = List<str>();
    str module = "";

    fn typeInfo(view self, view str key) : int { self.typeIdx.get(key) ?? -1 }

    fn funcInfo(view self, view str key) : int { self.funcIdx.get(key) ?? -1 }

    fn note(ref self, view str s) {
        for n in self.notes {
            if n == s { return; }
        }
        ref self.notes.push(s);
    }
}

// stdPkgName maps an import path to the name Go code uses for it.
fn lastSeg(view str path) : str {
    let i = path.rfind("/");
    if i == null { return path; }
    path.sub(i + 1, path.len())
}

// typeStr renders a type node as a canonical Go type string.
fn typeStr(view Program p, view FileCtx fc, int n) : str {
    let t = p.tree;
    if n < 0 { return ""; }
    let node = t.nodes[n];
    match node.kind {
        goast.T_NAME => {
            var base = node.text;
            if gotypes.isBasic(base) || base == "comparable" {
                if base == "byte" { return "uint8"; }
                return base;
            }
            var isTP = false;
            for tp in fc.tparams {
                if tp == base { isTP = true; }
            }
            if !isTP {
                let dot = base.find(".");
                if dot != null {
                    let alias = base.sub(0, dot);
                    let rest = base.sub(dot + 1, base.len());
                    base = "{fc.aliases.get(alias) ?? alias}.{rest}";
                } else {
                    base = "{fc.pkg}.{base}";
                }
            }
            if node.kids.len() > 0 {
                var args = List<str>();
                for k in node.kids { ref args.push(typeStr(p, fc, k)); }
                return "{base}[{args.join(", ")}]";
            }
            base
        },
        goast.E_IDENT => identTypeStr(p, fc, node.text),
        goast.T_PTR => "*{typeStr(p, fc, node.kids[0])}",
        goast.T_SLICE => "[]{typeStr(p, fc, node.kids[0])}",
        goast.T_ELLIPSIS => "[]{typeStr(p, fc, node.kids[0])}",
        goast.T_ARRAY => {
            let lenN = node.kids[0];
            var l = "N";
            if t.kindOf(lenN) == goast.E_INT { l = t.textOf(lenN); }
            if t.kindOf(lenN) == goast.E_IDENT { l = t.textOf(lenN); }
            "[{l}]{typeStr(p, fc, node.kids[1])}"
        },
        goast.T_MAP => "map[{typeStr(p, fc, node.kids[0])}]{typeStr(p, fc, node.kids[1])}",
        goast.T_CHAN => {
            let e = typeStr(p, fc, node.kids[0]);
            if node.text == "recv" { return "<-chan {e}"; }
            if node.text == "send" { return "chan<- {e}"; }
            "chan {e}"
        },
        goast.T_FUNC => {
            var ps = List<str>();
            for q in t.nodes[node.kids[0]].kids {
                let qt = t.nodes[q].kids[0];
                if t.kindOf(qt) == goast.T_ELLIPSIS {
                    ref ps.push("...{typeStr(p, fc, t.kid(qt, 0))}");
                } else {
                    ref ps.push(typeStr(p, fc, qt));
                }
            }
            var rs = List<str>();
            for q in t.nodes[node.kids[1]].kids { ref rs.push(typeStr(p, fc, t.nodes[q].kids[0])); }
            gotypes.makeFunc(ps, rs)
        },
        goast.T_STRUCT => "struct\{\}",
        goast.T_INTERFACE => {
            if node.kids.len() == 0 { return "any"; }
            "interface\{\}"
        },
        goast.T_UNION => "union",
        goast.E_SEL => {
            let x = t.kid(n, 0);
            let alias = t.textOf(x);
            "{fc.aliases.get(alias) ?? alias}.{node.text}"
        },
        goast.E_INDEX => {
            var base = typeStr(p, fc, t.kid(n, 0));
            var args = List<str>();
            var k = 1;
            while k < node.kids.len() {
                ref args.push(typeStr(p, fc, node.kids[k]));
                k += 1;
            }
            "{base}[{args.join(", ")}]"
        },
        goast.E_PAREN => typeStr(p, fc, node.kids[0]),
        goast.E_STAR => "*{typeStr(p, fc, node.kids[0])}",
        _ => "",
    }
}

fn identTypeStr(view Program p, view FileCtx fc, view str name) : str {
    if gotypes.isBasic(name) {
        if name == "byte" { return "uint8"; }
        return name;
    }
    for tp in fc.tparams {
        if tp == name { return name; }
    }
    "{fc.pkg}.{name}"
}

fn tparamsOf(view Program p, view FileCtx fc, int tpn, ref List<str> names, ref List<str> bounds) {
    if tpn < 0 { return; }
    for q in p.tree.nodes[tpn].kids {
        ref names.push(p.tree.nodes[q].text);
    }
    var fc2 = fc;
    for nm in names { ref fc2.tparams.push(nm); }
    for q in p.tree.nodes[tpn].kids {
        let c = p.tree.nodes[q].kids[0];
        var b = "";
        if p.tree.kindOf(c) == goast.T_UNION {
            b = "union";
            var allNum = true;
            for u in p.tree.nodes[c].kids {
                let us = typeStr(p, fc2, u);
                if !(gotypes.isIntegerName(us) || gotypes.isFloatName(us)) { allNum = false; }
            }
            if allNum { b = "Num"; }
        } else {
            b = typeStr(p, fc2, c);
        }
        ref bounds.push(b);
    }
}

// collect fills the program's tables from every parsed file.
fn collect(ref Program p) {
    for fi in 0..p.files.len() {
        let fc = p.fctx[fi];
        let f = p.files[fi];
        for d in f.decls {
            let node = p.tree.nodes[d];
            if node.kind == goast.D_FUNC {
                collectFunc(ref p, fc, fi, d);
            } else if node.kind == goast.S_TYPE {
                for sp in node.kids {
                    collectType(ref p, fc, fi, sp, node.text == "group" ? p.tree.nodes[sp].doc : node.doc);
                }
            } else if node.kind == goast.S_CONST {
                for sp in node.kids {
                    let s = p.tree.nodes[sp];
                    let names = s.text.split(",");
                    let ty = typeStr(p, fc, s.kids[0]);
                    for i, nm in names {
                        var c = ConstInfo { pkg: fc.pkg, name: nm, ty: ty, iota: s.aux.parseInt().or(0), file: fi };
                        c.doc = node.text == "group" ? s.doc : node.doc;
                        if i + 1 < s.kids.len() { c.value = s.kids[i + 1]; }
                        ref p.consts.push(c);
                        ref p.constIdx.set("{fc.pkg}.{nm}", p.consts.len() - 1);
                    }
                }
            } else if node.kind == goast.S_VAR {
                for sp in node.kids {
                    let s = p.tree.nodes[sp];
                    let names = s.text.split(",");
                    let ty = typeStr(p, fc, s.kids[0]);
                    for i, nm in names {
                        var v = VarInfo { pkg: fc.pkg, name: nm, ty: ty, file: fi };
                        v.doc = node.text == "group" ? s.doc : node.doc;
                        if i + 1 < s.kids.len() { v.value = s.kids[i + 1]; }
                        ref p.vars.push(v);
                        ref p.varIdx.set("{fc.pkg}.{nm}", p.vars.len() - 1);
                    }
                }
            }
        }
    }
    // attach methods to their types
    for i in 0..p.funcs.len() {
        let f = p.funcs[i];
        if f.recv != "" {
            let ti = p.typeInfo(f.recv);
            if ti >= 0 { ref p.types[ti].methods.push(f.name); }
            if f.name == "Error" && f.ptypes.len() == 0 && ti >= 0 { p.types[ti].hasError = true; }
            if f.name == "String" && f.ptypes.len() == 0 && ti >= 0 { p.types[ti].hasString = true; }
        }
    }
}

fn collectFunc(ref Program p, view FileCtx fc0, int fi, int d) {
    let t = p.tree;
    let node = t.nodes[d];
    var fc = fc0;
    var f = FuncSig { pkg: fc.pkg, name: node.text, node: d, file: fi };
    let recv = node.kids[0];
    if recv >= 0 && t.nodes[recv].kids.len() > 0 {
        let rp = t.nodes[recv].kids[0];
        f.recvName = t.nodes[rp].text;
        var rt = t.nodes[rp].kids[0];
        if t.kindOf(rt) == goast.T_PTR {
            f.ptrRecv = true;
            rt = t.kid(rt, 0);
        }
        // generic receiver T[K, V]: its type parameters
        if t.kindOf(rt) == goast.T_NAME {
            for k in t.nodes[rt].kids { ref fc.tparams.push(t.textOf(k)); }
            f.recv = "{fc.pkg}.{t.textOf(rt)}";
        } else if t.kindOf(rt) == goast.E_INDEX {
            let base = t.kid(rt, 0);
            var k = 1;
            while k < t.nodes[rt].kids.len() {
                ref fc.tparams.push(t.textOf(t.nodes[rt].kids[k]));
                k += 1;
            }
            f.recv = "{fc.pkg}.{t.textOf(base)}";
        }
    }
    var tpn = List<str>();
    var tpb = List<str>();
    tparamsOf(p, fc, node.kids[1], ref tpn, ref tpb);
    f.tparams = tpn;
    f.tbounds = tpb;
    for nm in tpn { ref fc.tparams.push(nm); }
    let sig = node.kids[2];
    let params = t.kid(sig, 0);
    let results = t.kid(sig, 1);
    for q in t.nodes[params].kids {
        let pt = t.nodes[q].kids[0];
        if t.kindOf(pt) == goast.T_ELLIPSIS { f.variadic = true; }
        ref f.pnames.push(t.nodes[q].text);
        ref f.ptypes.push(typeStr(p, fc, pt));
    }
    for q in t.nodes[results].kids {
        ref f.rnames.push(t.nodes[q].text);
        ref f.rtypes.push(typeStr(p, fc, t.nodes[q].kids[0]));
    }
    ref p.funcs.push(f);
    let key = f.recv != "" ? "{f.recv}.{f.name}" : "{fc.pkg}.{f.name}";
    ref p.funcIdx.set(key, p.funcs.len() - 1);
}

fn collectType(ref Program p, view FileCtx fc0, int fi, int sp, str doc) {
    let t = p.tree;
    let s = t.nodes[sp];
    var fc = fc0;
    var ti = TypeInfo { pkg: fc.pkg, name: s.text, node: sp, file: fi, doc: doc, isAlias: s.aux == "alias" };
    var tpn = List<str>();
    var tpb = List<str>();
    tparamsOf(p, fc, s.kids[1], ref tpn, ref tpb);
    ti.tparams = tpn;
    ti.tbounds = tpb;
    for nm in tpn { ref fc.tparams.push(nm); }
    let ty = s.kids[0];
    let k = t.kindOf(ty);
    if k == goast.T_STRUCT {
        ti.kind = "struct";
        for fl in t.nodes[ty].kids {
            let fnode = t.nodes[fl];
            var ft = typeStr(p, fc, fnode.kids[0]);
            if fnode.text == "" {
                ref ti.fields.push(Field { name: gotypes.baseName(gotypes.isPtr(ft) ? gotypes.elem(ft) : ft), ty: ft, embedded: true, doc: fnode.doc });
            } else {
                ref ti.fields.push(Field { name: fnode.text, ty: ft, doc: fnode.doc });
            }
        }
    } else if k == goast.T_INTERFACE {
        ti.kind = "interface";
        for m in t.nodes[ty].kids {
            let mn = t.nodes[m];
            if mn.kind == goast.P_METHOD {
                ref ti.imethods.push(mn.text);
                ref ti.isigs.push(typeStr(p, fc, mn.kids[0]));
            } else if mn.kind == goast.T_UNION {
                ti.isConstraint = true;
            } else {
                let et = typeStr(p, fc, m);
                if gotypes.isBasic(et) || et == "comparable" {
                    ti.isConstraint = true;
                } else {
                    ref ti.iembeds.push(et);
                }
            }
        }
    } else {
        ti.kind = "named";
        ti.under = typeStr(p, fc, ty);
    }
    ref p.types.push(ti);
    ref p.typeIdx.set("{fc.pkg}.{s.text}", p.types.len() - 1);
}

// methodSet lists the methods an interface requires, embedded ones included.
fn methodSet(view Program p, int ti, ref List<str> names, ref List<str> sigs) {
    let info = p.types[ti];
    for i, m in info.imethods {
        ref names.push(m);
        ref sigs.push(info.isigs[i]);
    }
    for e in info.iembeds {
        let ei = p.typeInfo(e);
        if ei >= 0 { methodSet(p, ei, ref names, ref sigs); }
        if e == "error" || e == "main.error" {
            ref names.push("Error");
            ref sigs.push("func() string");
        }
    }
}

// findMethod looks a method up on a named type and the structs it embeds.
fn findMethod(view Program p, view str ty, view str name) : int {
    let base = gotypes.stripTypeArgs(ty);
    let direct = p.funcInfo("{base}.{name}");
    if direct >= 0 { return direct; }
    let ti = p.typeInfo(base);
    if ti < 0 { return -1; }
    for f in p.types[ti].fields {
        if f.embedded {
            let et = gotypes.isPtr(f.ty) ? gotypes.elem(f.ty) : f.ty;
            let r = findMethod(p, et, name);
            if r >= 0 { return r; }
        }
    }
    -1
}

// linkInterfaces finds each interface's implementors among the program's
// named types (a closed world: every package is known).
fn linkInterfaces(ref Program p) {
    for ii in 0..p.types.len() {
        if p.types[ii].kind != "interface" || p.types[ii].isConstraint { continue; }
        var names = List<str>();
        var sigs = List<str>();
        methodSet(p, ii, ref names, ref sigs);
        if names.len() == 0 { continue; }
        var impls = List<str>();
        var shared = false;
        for ti in 0..p.types.len() {
            let cand = p.types[ti];
            if cand.kind == "interface" { continue; }
            let key = "{cand.pkg}.{cand.name}";
            var all = true;
            var anyPtr = false;
            for m in names {
                let fi = findMethod(p, key, m);
                if fi < 0 {
                    all = false;
                    break;
                }
                if p.funcs[fi].ptrRecv { anyPtr = true; }
            }
            if all {
                ref impls.push(key);
                if anyPtr { shared = true; }
            }
        }
        p.types[ii].implementors = impls;
        p.types[ii].payloadShared = shared;
    }
}
