// mcpp.project: C++ project discovery, .h/.cpp module pairing, AST merging,
// and cross-module SymbolIndex construction.

import std.io.fs;
import minstall.fpath;
import mcpp.tokens;
import mcpp.cppast;
import mcpp.cppparse;
import mcpp.typemap;

struct ParamSig {
    str name = "";
    bool isRef = false;
    str biType = "";
}

struct MethodSig {
    str cppName = "";
    str biName = "";
    bool isRefSelf = false;
    bool isViewSelf = false;
    bool isStatic = false;
    bool isCtor = false;
    str retType = "void";
    List<ParamSig> params = List<ParamSig>();
}

struct FieldSig {
    str cppName = "";
    str biName = "";
    str biType = "";
}

struct TypeEntry {
    str cppName = "";
    str biName = "";
    str modulePath = "";
    bool isEnum = false;
    List<FieldSig> fields = List<FieldSig>();
    List<MethodSig> methods = List<MethodSig>();
}

struct FuncEntry {
    str cppName = "";
    str biName = "";
    str modulePath = "";
    str retType = "void";
    List<ParamSig> params = List<ParamSig>();
}

struct SymbolIndex {
    List<TypeEntry> types = List<TypeEntry>();
    List<FuncEntry> funcs = List<FuncEntry>();
    Map<str, int> typeByCpp = Map<str, int>();
    Map<str, int> funcByCpp = Map<str, int>();
    Map<str, str> headerToMod = Map<str, str>();
}

struct ModuleUnit {
    str modPath = "";         // dotted Bismuth import path, e.g. `core.spline`
    str relOutPath = "";      // relative .bi file path, e.g. `core/spline.bi`
    str headerPath = "";
    str sourcePath = "";
    bool isEntry = false;
    cppast.CppAst tree = cppast.CppAst.new();
    List<int> decls = List<int>();
    List<tokens.IncludeInfo> includes = List<tokens.IncludeInfo>();
    List<tokens.MacroDef> macros = List<tokens.MacroDef>();
    List<str> notes = List<str>();
    List<str> imports = List<str>();
}

struct ProjectModel {
    str rootDir = "";
    List<ModuleUnit> modules = List<ModuleUnit>();
    SymbolIndex sym = SymbolIndex {};
    List<str> notes = List<str>();
}

fn normSlash(view str p) : str { fpath.toSlash(p) }

fn isHeaderExt(view str p) : bool {
    let l = p.toLower();
    l.endsWith(".h") || l.endsWith(".hpp") || l.endsWith(".hxx") || l.endsWith(".hh")
}

fn isSourceExt(view str p) : bool {
    let l = p.toLower();
    l.endsWith(".cpp") || l.endsWith(".cc") || l.endsWith(".cxx") || l.endsWith(".c")
}

fn stripExt(view str p) : str {
    let dot = p.rfind(".");
    let slash = p.rfind("/");
    if dot != null && (slash == null || dot > slash) {
        return p.sub(0, dot);
    }
    "{p}"
}

fn baseName(view str p) : str {
    let s = normSlash(p);
    let slash = s.rfind("/");
    if slash != null { return s.sub(slash + 1, s.len()); }
    s
}

fn dirName(view str p) : str {
    let s = normSlash(p);
    let slash = s.rfind("/");
    if slash != null { return s.sub(0, slash); }
    ""
}

fn shouldIgnoreDir(view str name, view List<str> extraExcludes) : bool {
    let l = name.toLower();
    if l == ".git" || l == ".vs" || l == ".vscode" || l == ".nuget" || l == ".sulfur" { return true; }
    if l == "build" || l == "out" || l == "external" || l == "third_party" || l == "vendor" { return true; }
    if l == "node_modules" || l == "bismuth" || l == "deploy" || l == "assets" || l == "shaders" { return true; }
    if l.startsWith("cmake-build-") { return true; }
    for ex in extraExcludes {
        if l == ex.toLower() { return true; }
    }
    false
}

fn collectCppFiles(view str root, view str rel, view List<str> extraExcludes, ref List<str> outRel) {
    let full = rel == "" ? root : "{root}/{rel}";
    let entries = match fs.listDir(full) {
        Ok(xs) => xs,
        Err(_) => { return; },
    };
    var sorted = entries.clone();
    ref sorted.sort();
    for name in sorted {
        let childRel = rel == "" ? name : "{rel}/{name}";
        let childFull = "{root}/{childRel}";
        let st = fs.lstat(childFull);
        if st.isOk() && st.or(fs.FileInfo {}).isDir() {
            if !shouldIgnoreDir(name, extraExcludes) {
                collectCppFiles(root, childRel, extraExcludes, ref outRel);
            }
        } else if isHeaderExt(name) || isSourceExt(name) {
            ref outRel.push(childRel);
        }
    }
}

fn computeModKey(view str relPath, view List<str> stripPrefixes, view str pkgPrefix) : str {
    var p = normSlash(stripExt(relPath));
    // Strip common C++ layout roots like `src/`, `include/`
    for sp0 in stripPrefixes {
        var sp = normSlash(sp0);
        if !sp.endsWith("/") { sp = "{sp}/"; }
        if p.startsWith(sp) {
            p = p.sub(sp.len(), p.len());
            break;
        }
    }
    var segs = List<str>();
    if pkgPrefix != "" {
        for s in pkgPrefix.split(".") {
            if s != "" { ref segs.push(typemap.toModuleName(s)); }
        }
    }
    for s in p.split("/") {
        if s != "" { ref segs.push(typemap.toModuleName(s)); }
    }
    if segs.len() == 0 { ref segs.push("mod"); }
    segs.join(".")
}

// copyTreeAndFlatten imports parsed declarations from srcTree into dstTree,
// flattening namespaces and propagating private visibility for anonymous namespaces.
fn appendFlattenedDecls(ref cppast.CppAst dst, view cppast.CppAst src, view List<int> declIds, bool forcePriv, ref List<int> outIds) {
    // Remap node IDs as we copy src -> dst
    let typeOff = dst.types.len();
    for t in src.types {
        var nt = t;
        var nta = List<int>();
        for a in t.templateArgs { ref nta.push(a >= 0 ? a + typeOff : -1); }
        nt.templateArgs = nta;
        var nfp = List<int>();
        for fp in t.fnParams { ref nfp.push(fp >= 0 ? fp + typeOff : -1); }
        nt.fnParams = nfp;
        if t.fnRet >= 0 { nt.fnRet = t.fnRet + typeOff; }
        ref dst.types.push(nt);
    }

    let exprOff = dst.exprs.len();
    for e in src.exprs {
        var ne = e;
        if ne.lhs >= 0 { ne.lhs += exprOff; }
        if ne.rhs >= 0 { ne.rhs += exprOff; }
        if ne.cond >= 0 { ne.cond += exprOff; }
        if ne.typeId >= 0 { ne.typeId += typeOff; }
        var nargs = List<int>();
        for a in e.args { ref nargs.push(a >= 0 ? a + exprOff : -1); }
        ne.args = nargs;
        var nta = List<int>();
        for ta in e.templateArgs { ref nta.push(ta >= 0 ? ta + typeOff : -1); }
        ne.templateArgs = nta;
        var nlps = List<cppast.CppParam>();
        for lp in e.lambdaParams {
            var nlp = lp;
            if nlp.typeId >= 0 { nlp.typeId += typeOff; }
            if nlp.defaultExpr >= 0 { nlp.defaultExpr += exprOff; }
            ref nlps.push(nlp);
        }
        ne.lambdaParams = nlps;
        if ne.lambdaRet >= 0 { ne.lambdaRet += typeOff; }
        // lambdaBody remapped after stmtOff is known
        ref dst.exprs.push(ne);
    }

    let stmtOff = dst.stmts.len();
    for s in src.stmts {
        var ns = s;
        var nss = List<int>();
        for ch in s.stmts { ref nss.push(ch >= 0 ? ch + stmtOff : -1); }
        ns.stmts = nss;
        if ns.varType >= 0 { ns.varType += typeOff; }
        if ns.expr >= 0 { ns.expr += exprOff; }
        if ns.cond >= 0 { ns.cond += exprOff; }
        if ns.step >= 0 { ns.step += exprOff; }
        if ns.initStmt >= 0 { ns.initStmt += stmtOff; }
        if ns.thenStmt >= 0 { ns.thenStmt += stmtOff; }
        if ns.elseStmt >= 0 { ns.elseStmt += stmtOff; }
        if ns.bodyStmt >= 0 { ns.bodyStmt += stmtOff; }
        if ns.catchBody >= 0 { ns.catchBody += stmtOff; }
        var ncases = List<cppast.CppSwitchCase>();
        for c in s.cases {
            var nc = c;
            var nvals = List<int>();
            for v in c.values { ref nvals.push(v >= 0 ? v + exprOff : -1); }
            nc.values = nvals;
            var ncs = List<int>();
            for cs in c.stmts { ref ncs.push(cs >= 0 ? cs + stmtOff : -1); }
            nc.stmts = ncs;
            ref ncases.push(nc);
        }
        ns.cases = ncases;
        ref dst.stmts.push(ns);
    }
    // Patch lambdaBody indices in newly added exprs
    var ei = exprOff;
    while ei < dst.exprs.len() {
        if dst.exprs[ei].lambdaBody >= 0 { dst.exprs[ei].lambdaBody += stmtOff; }
        ei += 1;
    }

    let declOff = dst.decls.len();
    for d in src.decls {
        var nd = d;
        if nd.typeId >= 0 { nd.typeId += typeOff; }
        if nd.retTypeId >= 0 { nd.retTypeId += typeOff; }
        if nd.initExpr >= 0 { nd.initExpr += exprOff; }
        if nd.bodyStmt >= 0 { nd.bodyStmt += stmtOff; }
        var nps = List<cppast.CppParam>();
        for pr in d.params {
            var np = pr;
            if np.typeId >= 0 { np.typeId += typeOff; }
            if np.defaultExpr >= 0 { np.defaultExpr += exprOff; }
            ref nps.push(np);
        }
        nd.params = nps;
        var nins = List<cppast.CppInitItem>();
        for it in d.inits {
            var ni = it;
            var nargs = List<int>();
            for a in it.args { ref nargs.push(a >= 0 ? a + exprOff : -1); }
            ni.args = nargs;
            ref nins.push(ni);
        }
        nd.inits = nins;
        var nch = List<int>();
        for ch in d.children { ref nch.push(ch >= 0 ? ch + declOff : -1); }
        nd.children = nch;
        var nevs = List<int>();
        for ev in d.enumVals { ref nevs.push(ev >= 0 ? ev + exprOff : -1); }
        nd.enumVals = nevs;
        ref dst.decls.push(nd);
    }

    for id in declIds {
        collectFlatDecl(ref dst, id + declOff, forcePriv, ref outIds);
    }
}

fn collectFlatDecl(ref cppast.CppAst tree, int did, bool forcePriv, ref List<int> outIds) {
    if did < 0 || did >= tree.decls.len() { return; }
    let d = tree.decls[did];
    if d.kind == cppast.DK_NAMESPACE {
        let priv = forcePriv || d.isAnonNs;
        for ch in d.children {
            collectFlatDecl(ref tree, ch, priv, ref outIds);
        }
        return;
    }
    if forcePriv { tree.decls[did].isPriv = true; }
    ref outIds.push(did);
}

// mergeHeaderAndSource attaches out-of-line Class::Method bodies to their class
// structs, pairs free function declarations with their bodies, and deduplicates.
fn mergeModuleDecls(ref ModuleUnit u) {
    // Index struct/class declarations by name
    var classIdx = Map<str, int>();
    for did in u.decls {
        let d = u.tree.decls[did];
        if (d.kind == cppast.DK_STRUCT || d.kind == cppast.DK_CLASS) && d.name != "" {
            ref classIdx.set(d.name, did);
        }
    }

    // Index free function prototypes (bodyStmt < 0) by name
    var protoIdx = Map<str, int>();
    for did in u.decls {
        let d = u.tree.decls[did];
        if d.kind == cppast.DK_FUNC && d.ownerClass == "" && d.bodyStmt < 0 && d.name != "" {
            ref protoIdx.set(d.name, did);
        }
    }

    var merged = List<int>();
    var consumed = Map<int, int>();

    for did in u.decls {
        let d = u.tree.decls[did];
        // Attach out-of-line Class::Method to its struct/class
        if d.kind == cppast.DK_FUNC && d.ownerClass != "" {
            let ownerBase = typemap.baseTypeName(d.ownerClass);
            let clsOpt = classIdx.get(ownerBase);
            if clsOpt != null {
                let cid = clsOpt;
                // Look for a matching prototype inside class children
                var matched = -1;
                for ch in u.tree.decls[cid].children {
                    let cd = u.tree.decls[ch];
                    if cd.kind == cppast.DK_FUNC && cd.name == d.name && cd.params.len() == d.params.len() {
                        matched = ch;
                        break;
                    }
                }
                if matched >= 0 {
                    // Inherit doc, defaults, virtual, static, const, priv from prototype
                    var md = u.tree.decls[did];
                    let proto = u.tree.decls[matched];
                    if md.doc == "" { md.doc = proto.doc; }
                    md.isPriv = proto.isPriv;
                    md.isStatic = md.isStatic || proto.isStatic;
                    md.isVirtual = md.isVirtual || proto.isVirtual;
                    md.isConst = md.isConst || proto.isConst;
                    md.isCtor = md.isCtor || proto.isCtor;
                    md.ownerClass = "";
                    for pi in 0..md.params.len() {
                        if pi < proto.params.len() && md.params[pi].defaultExpr < 0 {
                            md.params[pi].defaultExpr = proto.params[pi].defaultExpr;
                        }
                    }
                    u.tree.decls[matched] = md;
                } else {
                    u.tree.decls[did].ownerClass = "";
                    ref u.tree.decls[cid].children.push(did);
                }
                ref consumed.set(did, 1);
                continue;
            }
        }

        // Merge free function definition with its header prototype
        if d.kind == cppast.DK_FUNC && d.ownerClass == "" && d.bodyStmt >= 0 && d.name != "" {
            let pOpt = protoIdx.get(d.name);
            if pOpt != null && pOpt != did {
                let pid = pOpt;
                let proto = u.tree.decls[pid];
                if proto.params.len() == d.params.len() {
                    if u.tree.decls[did].doc == "" { u.tree.decls[did].doc = proto.doc; }
                    for pi in 0..u.tree.decls[did].params.len() {
                        if u.tree.decls[did].params[pi].defaultExpr < 0 {
                            u.tree.decls[did].params[pi].defaultExpr = proto.params[pi].defaultExpr;
                        }
                    }
                    ref consumed.set(pid, 1);
                }
            }
        }
    }

    for did in u.decls {
        if consumed.has(did) { continue; }
        let d = u.tree.decls[did];
        // Drop `= default` / `= delete` or bare header prototypes with no body when another decl exists,
        // except pure virtuals (`virtual fn ...;`).
        if d.kind == cppast.DK_FUNC && (d.isDefaulted || d.isDeleted) { continue; }
        if d.kind == cppast.DK_STRUCT || d.kind == cppast.DK_CLASS {
            var keptCh = List<int>();
            for ch in u.tree.decls[did].children {
                let cd = u.tree.decls[ch];
                if cd.kind == cppast.DK_FUNC && (cd.isDefaulted || cd.isDeleted) { continue; }
                ref keptCh.push(ch);
            }
            u.tree.decls[did].children = keptCh;
        }
        if d.kind == cppast.DK_FUNC && d.name == "main" && d.bodyStmt >= 0 { u.isEntry = true; }
        ref merged.push(did);
    }
    u.decls = merged;
}

fn buildSymbolIndex(view List<ModuleUnit> mods) : SymbolIndex {
    var idx = SymbolIndex {};
    var dummyImp = List<str>();
    var dummyVars = List<typemap.VariantEnumDef>();

    for m in mods {
        if m.headerPath != "" {
            ref idx.headerToMod.set(normSlash(m.headerPath), m.modPath);
            ref idx.headerToMod.set(baseName(m.headerPath), m.modPath);
        }
        for did in m.decls {
            let d = m.tree.decls[did];
            if d.kind == cppast.DK_STRUCT || d.kind == cppast.DK_CLASS {
                var te = TypeEntry {
                    cppName: d.name,
                    biName: typemap.toPascalCase(d.name),
                    modulePath: m.modPath,
                };
                for ch in d.children {
                    let cd = m.tree.decls[ch];
                    if cd.kind == cppast.DK_VAR {
                        let bt = typemap.mapType(m.tree, cd.typeId, ref dummyImp, ref dummyVars);
                        ref te.fields.push(FieldSig { cppName: cd.name, biName: typemap.toCamelCase(cd.name), biType: bt });
                    } else if cd.kind == cppast.DK_FUNC {
                        let rt = cd.retTypeId >= 0 ? typemap.mapType(m.tree, cd.retTypeId, ref dummyImp, ref dummyVars) : "void";
                        var ps = List<ParamSig>();
                        for pr in cd.params {
                            let bt = typemap.mapType(m.tree, pr.typeId, ref dummyImp, ref dummyVars);
                            let pm = pr.typeId >= 0 ? typemap.paramMode(m.tree.types[pr.typeId], bt) : "";
                            ref ps.push(ParamSig { name: typemap.toCamelCase(pr.name), isRef: pm == "ref", biType: bt });
                        }
                        let isMut = !cd.isConst && !cd.isStatic && !cd.isCtor && !cd.isDtor;
                        ref te.methods.push(MethodSig {
                            cppName: cd.name,
                            biName: typemap.toCamelCase(cd.name),
                            isRefSelf: isMut,
                            isViewSelf: cd.isConst && !cd.isStatic,
                            isStatic: cd.isStatic || cd.isCtor,
                            isCtor: cd.isCtor,
                            retType: rt,
                            params: ps,
                        });
                    }
                }
                let tid = idx.types.len();
                ref idx.types.push(te);
                ref idx.typeByCpp.set(d.name, tid);
            } else if d.kind == cppast.DK_ENUM {
                let tid = idx.types.len();
                ref idx.types.push(TypeEntry {
                    cppName: d.name,
                    biName: typemap.toPascalCase(d.name),
                    modulePath: m.modPath,
                    isEnum: true,
                });
                ref idx.typeByCpp.set(d.name, tid);
            } else if d.kind == cppast.DK_FUNC {
                let rt = d.retTypeId >= 0 ? typemap.mapType(m.tree, d.retTypeId, ref dummyImp, ref dummyVars) : "void";
                var ps = List<ParamSig>();
                for pr in d.params {
                    let bt = typemap.mapType(m.tree, pr.typeId, ref dummyImp, ref dummyVars);
                    let pm = pr.typeId >= 0 ? typemap.paramMode(m.tree.types[pr.typeId], bt) : "";
                    ref ps.push(ParamSig { name: typemap.toCamelCase(pr.name), isRef: pm == "ref", biType: bt });
                }
                let fid = idx.funcs.len();
                ref idx.funcs.push(FuncEntry {
                    cppName: d.name,
                    biName: typemap.toCamelCase(d.name),
                    modulePath: m.modPath,
                    retType: rt,
                    params: ps,
                });
                ref idx.funcByCpp.set(d.name, fid);
            }
        }
    }
    idx
}

// resolveModuleImports converts #include "..." paths into Bismuth module imports.
fn resolveModuleImports(ref ProjectModel pm) {
    for mi in 0..pm.modules.len() {
        var seen = Map<str, int>();
        ref seen.set(pm.modules[mi].modPath, 1);
        for inc in pm.modules[mi].includes {
            if inc.isSystem { continue; }
            let ip = normSlash(inc.path);
            var target = pm.sym.headerToMod.get(ip);
            if target == null {
                target = pm.sym.headerToMod.get(baseName(ip));
            }
            if target != null && !seen.has(target) {
                ref seen.set(target, 1);
                ref pm.modules[mi].imports.push(target);
            }
        }
    }
}

fn loadProject(view str rootDir, view List<str> stripPrefixes, view str pkgPrefix, view List<str> extraExcludes) : ProjectModel {
    let root = normSlash(rootDir);
    var relFiles = List<str>();
    collectCppFiles(root, "", extraExcludes, ref relFiles);

    var pm = ProjectModel { rootDir: root };
    var modByKey = Map<str, int>();

    for rel in relFiles {
        let key = computeModKey(rel, stripPrefixes, pkgPrefix);
        let idxOpt = modByKey.get(key);
        var mid = -1;
        if idxOpt == null {
            let parts = key.split(".");
            let relOut = "{parts.join("/")}.bi";
            mid = pm.modules.len();
            ref pm.modules.push(ModuleUnit { modPath: key, relOutPath: relOut });
            ref modByKey.set(key, mid);
        } else {
            mid = idxOpt;
        }
        let fullPath = "{root}/{rel}";
        let srcRes = fs.readText(fullPath);
        if srcRes.isErr() {
            ref pm.notes.push("cannot read {fullPath}");
            continue;
        }
        let parsed = cppparse.parseCpp(srcRes.or(""), rel);
        for n in parsed.notes { ref pm.modules[mid].notes.push(n); }
        for inc in parsed.includes { ref pm.modules[mid].includes.push(inc); }
        for mc in parsed.macros { ref pm.modules[mid].macros.push(mc); }
        if isHeaderExt(rel) {
            pm.modules[mid].headerPath = rel;
        } else {
            pm.modules[mid].sourcePath = rel;
        }
        var flat = List<int>();
        appendFlattenedDecls(ref pm.modules[mid].tree, parsed.tree, parsed.rootDecls, false, ref flat);
        for d in flat { ref pm.modules[mid].decls.push(d); }
    }

    for mi in 0..pm.modules.len() {
        mergeModuleDecls(ref pm.modules[mi]);
        // Entry files sit at the output root (`<stem>.bi`) so all imports resolve from root
        if pm.modules[mi].isEntry {
            let stem = typemap.toModuleName(baseName(stripExt(pm.modules[mi].sourcePath != "" ? pm.modules[mi].sourcePath : pm.modules[mi].modPath)));
            pm.modules[mi].relOutPath = "{stem}.bi";
        }
    }

    pm.sym = buildSymbolIndex(pm.modules);
    resolveModuleImports(ref pm);
    pm
}
