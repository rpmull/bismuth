// mrust.symbols: the crate's modules and what they declare (types, their
// fields and variants, functions and methods with their parameter modes and
// result types, traits and which of them are used as `dyn`), plus naming
// (snake_case to camelCase, keywords).

import mrust.rsast as ast;
import mrust.rstypes as types;

struct ModUnit {
    str key = "";            // Rust path from the crate root: "crate", "crate::geometry", or the lib name
    str bpath = "";          // Bismuth module path: "geometry.shapes"
    str relOut = "";         // output file relative to the out dir
    str file = "";           // source file
    ast.Ast tree = ast.Ast {};
    List<int> items = List<int>();
    List<str> notes = List<str>();
    bool isEntry = false;
    str parentKey = "";
    str crateRoot = "";      // key of this module's crate root ("crate" or the lib name)
}

struct VariantDef {
    str name = "";
    int kind = 0;
    List<str> fieldNames = List<str>();
    List<str> fieldTypes = List<str>();
}

const TK_STRUCT = 1;
const TK_ENUM = 2;
const TK_TRAIT = 3;
const TK_ALIAS = 4;

struct TypeDef {
    str name = "";
    int kind = 0;
    str mod = "";
    List<str> fieldNames = List<str>();
    List<str> fieldTypes = List<str>();
    int structKind = 0;
    List<VariantDef> variants = List<VariantDef>();
    List<str> derives = List<str>();
    List<str> generics = List<str>();
    bool dynUsed = false;
    str base = "";               // the dyn trait this struct extends
    bool hasDisplay = false;
    bool hasDebugImpl = false;
    str aliasOf = "";
    List<str> superTraits = List<str>();
}

struct FnDef {
    str name = "";
    str mod = "";
    str owner = "";
    int selfKind = 0;
    List<str> paramNames = List<str>();
    List<str> paramTypes = List<str>();
    List<int> paramModes = List<int>();  // 0 by value, 1 &T (view), 2 &mut T (ref)
    str ret = "()";
    List<str> generics = List<str>();
    bool isAsync = false;
    bool hasBody = true;
    str traitName = "";
}

struct Syms {
    Map<str, TypeDef> types = Map<str, TypeDef>();
    Map<str, FnDef> fns = Map<str, FnDef>();
    Map<str, FnDef> methods = Map<str, FnDef>();
    Map<str, List<str>> traitImpls = Map<str, List<str>>();
    Map<str, str> consts = Map<str, str>();
    List<str> dynTraits = List<str>();
}

const BI_KEYWORDS = ["fn", "let", "var", "const", "struct", "enum", "impl", "import", "as", "in", "is", "if", "else", "match", "for", "while", "loop", "break", "continue", "return", "ref", "view", "self", "true", "false", "null", "spawn", "await", "async", "defer", "unsafe", "parallel", "reduce", "type", "distinct", "priv", "virtual", "super", "extern", "export", "comptime", "packed", "int", "float", "byte", "str", "char", "bool", "void", "core", "mem", "sizeof", "offsetof"];

// camel turns snake_case into camelCase ("is_prime" -> "isPrime"), drops
// leading underscores, and steers clear of Bismuth keywords.
fn camel(view str s) : str {
    if s == "_" || s == "" { return s; }
    if s == "self" { return s; }
    var b = StrBuf.new();
    var up = false;
    var started = false;
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 95 {
            if started { up = true; }
            i += 1;
            continue;
        }
        if up && c >= 97 && c <= 122 {
            ref b.writeByte(c - 32);
        } else if !started && c >= 65 && c <= 90 && isAllCaps(s) {
            ref b.writeByte(c + 32);
        } else if started && c >= 65 && c <= 90 && isAllCaps(s) {
            if up { ref b.writeByte(c); } else { ref b.writeByte(c + 32); }
        } else {
            ref b.writeByte(c);
        }
        up = false;
        started = true;
        i += 1;
    }
    var out = b.str();
    if out == "" { out = "v"; }
    if isKeyword(out) { return "{out}V"; }
    out
}

fn isAllCaps(view str s) : bool {
    var any = false;
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c >= 97 && c <= 122 { return false; }
        if c >= 65 && c <= 90 { any = true; }
    }
    any
}

fn isKeyword(view str s) : bool {
    for k in BI_KEYWORDS {
        if k == s { return true; }
    }
    false
}

// typeName keeps a type's name unless it clashes with a Bismuth built-in.
fn typeName(view str s) : str {
    if s == "List" || s == "Map" || s == "Shared" || s == "Weak" || s == "Arena" || s == "Task" || s == "Chan" || s == "Mutex" || s == "Atomic" || s == "Slice" || s == "StrBuf" || s == "Duration" || s == "Angle" || s == "Result" || s == "Sender" {
        return "{s}T";
    }
    s
}

fn constName(view str s) : str {
    // SCREAMING_CASE already; make sure
    s.toAsciiUpper()
}

fn modeOf(view ast.Ast tree, int ty) : int {
    if types.isMutRef(tree, ty) { return 2; }
    if types.isRef(tree, ty) { return 1; }
    0
}

fn patName(view ast.Ast tree, int p) : str {
    if p < 0 { return "_"; }
    let pt = tree.pats[p];
    if pt.kind == ast.PK_IDENT { return pt.name; }
    if pt.kind == ast.PK_REF && pt.subs.len() > 0 { return patName(tree, pt.subs[0]); }
    "_"
}

fn genericNames(view List<ast.Generic> gs) : List<str> {
    var out = List<str>();
    for g in gs {
        if !g.isLifetime { ref out.push(g.name); }
    }
    out
}

fn fnDef(view ast.Ast tree, view ast.Item it, view str mod, view str owner, view str selfName) : FnDef {
    var f = FnDef { name: it.name, mod: mod, owner: owner, selfKind: it.selfKind, isAsync: it.isAsync, hasBody: it.body >= 0 };
    for g in it.generics {
        if g.isLifetime || g.isConst { continue; }
        var isFn = false;
        for b in g.bounds {
            if b.startsWith("Fn#") { isFn = true; }
        }
        if !isFn { ref f.generics.push(g.name); }
    }
    for p in it.params {
        ref f.paramNames.push(patName(tree, p.pat));
        var pt = types.canon(tree, p.ty, selfName);
        let fb = types.fnBound(tree, it.generics, pt, selfName);
        if fb != "" { pt = fb; }
        ref f.paramTypes.push(pt);
        ref f.paramModes.push(modeOf(tree, p.ty));
    }
    f.ret = it.ret >= 0 ? types.canon(tree, it.ret, selfName) : "()";
    f
}

fn selfTypeName(view ast.Ast tree, int ty) : str {
    if ty < 0 { return ""; }
    let t = tree.types[ty];
    if t.kind == ast.TY_PATH && t.segs.len() > 0 { return t.segs[t.segs.len() - 1]; }
    if t.kind == ast.TY_REF && t.args.len() > 0 { return selfTypeName(tree, t.args[0]); }
    ""
}

// collect fills the symbol tables from every module.
fn collect(view List<ModUnit> mods) : Syms {
    var s = Syms {};
    // pass 1: types and free functions
    for m in mods {
        collectItems(m.tree, m.items, m.key, ref s);
    }
    // pass 2: impls (methods, trait implementations)
    for m in mods {
        collectImpls(m.tree, m.items, m.key, ref s);
    }
    // dyn usage
    for m in mods {
        for t in m.tree.types {
            if t.kind == ast.TY_DYN && t.segs.len() > 0 {
                let nm = t.segs[t.segs.len() - 1];
                if nm != "Fn" && nm != "FnMut" && nm != "FnOnce" && nm != "Error" && nm != "Any" && !s.dynTraits.contains(nm) {
                    ref s.dynTraits.push(nm);
                }
            }
        }
    }
    for tn in s.dynTraits {
        var td = s.types.get(tn);
        if td != null {
            td.dynUsed = true;
            ref s.types.set(tn, td);
        }
        let impls = s.traitImpls.get(tn) ?? List<str>();
        for ty in impls {
            var d = s.types.get(ty);
            if d != null && d.kind == TK_STRUCT && d.base == "" {
                d.base = tn;
                ref s.types.set(ty, d);
            }
        }
    }
    s
}

fn collectItems(view ast.Ast tree, view List<int> items, view str mod, ref Syms s) {
    for ix in items {
        let it = tree.items[ix];
        if it.isTest { continue; }
        if it.kind == ast.IK_STRUCT {
            var td = TypeDef { name: it.name, kind: TK_STRUCT, mod: mod, structKind: it.structKind, derives: it.derives };
            td.generics = genericNames(it.generics);
            for i in 0..it.fieldNames.len() {
                ref td.fieldNames.push(it.fieldNames[i]);
                ref td.fieldTypes.push(types.canon(tree, it.fieldTypes[i], it.name));
            }
            ref s.types.set(it.name, td);
        } else if it.kind == ast.IK_ENUM {
            var td = TypeDef { name: it.name, kind: TK_ENUM, mod: mod, derives: it.derives };
            td.generics = genericNames(it.generics);
            for v in it.variants {
                var vd = VariantDef { name: v.name, kind: v.kind };
                for i in 0..v.fieldNames.len() {
                    ref vd.fieldNames.push(v.fieldNames[i]);
                    ref vd.fieldTypes.push(types.canon(tree, v.fieldTypes[i], it.name));
                }
                ref td.variants.push(vd);
            }
            ref s.types.set(it.name, td);
        } else if it.kind == ast.IK_TRAIT {
            var td = TypeDef { name: it.name, kind: TK_TRAIT, mod: mod, superTraits: it.traitSegs };
            ref s.types.set(it.name, td);
            for sub in it.items {
                let f = tree.items[sub];
                if f.kind == ast.IK_FN {
                    var fd = fnDef(tree, f, mod, it.name, it.name);
                    fd.traitName = it.name;
                    ref s.methods.set("{it.name}::{f.name}", fd);
                }
            }
        } else if it.kind == ast.IK_TYPE {
            ref s.types.set(it.name, TypeDef { name: it.name, kind: TK_ALIAS, mod: mod, aliasOf: types.canon(tree, it.ty, "") });
        } else if it.kind == ast.IK_FN {
            ref s.fns.set("{mod}::{it.name}", fnDef(tree, it, mod, "", ""));
        } else if it.kind == ast.IK_CONST || it.kind == ast.IK_STATIC {
            ref s.consts.set("{mod}::{it.name}", types.canon(tree, it.ty, ""));
        } else if it.kind == ast.IK_MOD && !it.external {
            collectItems(tree, it.items, "{mod}::{it.name}", ref s);
        }
    }
}

fn collectImpls(view ast.Ast tree, view List<int> items, view str mod, ref Syms s) {
    for ix in items {
        let it = tree.items[ix];
        if it.isTest { continue; }
        if it.kind == ast.IK_MOD && !it.external {
            collectImpls(tree, it.items, "{mod}::{it.name}", ref s);
            continue;
        }
        if it.kind != ast.IK_IMPL { continue; }
        let tn = selfTypeName(tree, it.selfTy);
        if tn == "" { continue; }
        let trait = it.traitSegs.len() > 0 ? it.traitSegs[it.traitSegs.len() - 1] : "";
        if trait != "" {
            var lst = s.traitImpls.get(trait) ?? List<str>();
            if !lst.contains(tn) { ref lst.push(tn); }
            ref s.traitImpls.set(trait, lst);
            var td = s.types.get(tn);
            if td != null {
                if trait == "Display" { td.hasDisplay = true; }
                if trait == "Debug" { td.hasDebugImpl = true; }
                ref s.types.set(tn, td);
            }
        }
        for sub in it.items {
            let f = tree.items[sub];
            if f.kind == ast.IK_FN {
                var fd = fnDef(tree, f, mod, tn, tn);
                fd.traitName = trait;
                ref s.methods.set("{tn}::{f.name}", fd);
            }
        }
        // trait default methods the impl doesn't override
        if trait != "" {
            for k in s.methods.keys() {
                if k.startsWith("{trait}::") {
                    let mname = k.sub(trait.len() + 2, k.len());
                    if !s.methods.has("{tn}::{mname}") {
                        var fd = s.methods.get(k)!;
                        if fd.hasBody {
                            fd.owner = tn;
                            ref s.methods.set("{tn}::{mname}", fd);
                        }
                    }
                }
            }
        }
    }
}
