// mgo.project: finds a Go module's packages (go.mod, one package per
// folder, _test.go files left out), parses them into one model.Program,
// and lays out the Bismuth modules: the root package becomes main.bi (or
// <name>.bi), a package in geom/ becomes geom.bi, one in internal/store
// becomes internal/store.bi (module internal.store).

import std.io.fs;
import mgo.goast;
import mgo.gotypes;
import mgo.model;
import mgo.parser;

struct Source {
    str path = "";
    str rel = "";
    str dir = "";
    str text = "";
}

struct Loaded {
    model.Program p = model.Program {};
    List<str> notes = List<str>();
    List<str> errors = List<str>();
    int files = 0;
}

fn normSlash(view str s) : str { s.replace("\\", "/") }

fn dirOf(view str rel) : str {
    let i = rel.rfind("/");
    if i == null { return ""; }
    rel.sub(0, i)
}

fn isExcluded(view str name, view List<str> excludes) : bool {
    if name.startsWith(".") || name.startsWith("_") || name == "testdata" || name == "vendor" { return true; }
    for e in excludes {
        if e == name { return true; }
    }
    false
}

// walk collects the .go files under root (tests and excluded folders left out).
fn walk(view str root, view str rel, view List<str> excludes, ref List<Source> out) {
    let here = rel == "" ? root : "{root}/{rel}";
    let names = fs.listDir(here).or(List<str>());
    for n in names {
        let full = "{here}/{n}";
        let r = rel == "" ? n : "{rel}/{n}";
        if fs.isDirPath(full) {
            if !isExcluded(n, excludes) { walk(root, r, excludes, ref out); }
            continue;
        }
        if !n.endsWith(".go") || n.endsWith("_test.go") { continue; }
        let text = fs.readText(full).or("");
        ref out.push(Source { path: full, rel: r, dir: rel, text: text });
    }
}

// moduleOf reads the module path from go.mod ("" when there is none).
fn moduleOf(view str root) : str {
    let text = fs.readText("{root}/go.mod").or("");
    for l in text.lines() {
        let t = l.trim();
        if t.startsWith("module ") { return t.sub(7, t.len()).trim().replace("\"", ""); }
    }
    ""
}

// modSegment makes a folder name usable as a module path segment.
fn modSegment(view str s) : str {
    var b = StrBuf.new();
    for i in 0..s.len() {
        let c = s.byteAt(i);
        let ok = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95;
        ref b.writeByte(ok ? c : 95);
    }
    var r = b.str();
    if r == "" { r = "pkg"; }
    if r.byteAt(0) >= 48 && r.byteAt(0) <= 57 { r = "p{r}"; }
    gotypes.safeName(r)
}

fn stdName(view str path) : str { model.lastSeg(path) }

// build parses the sources and fills a program: packages, file contexts
// (import aliases) and the declaration tables.
fn build(view List<Source> srcs, view str module) : Loaded {
    var ld = Loaded {};
    ld.p.module = module;
    // packages by folder
    var dirKey = Map<str, str>();
    for s in srcs {
        let f = parser.parseFile(s.text, s.rel, ref ld.p.tree);
        for e in f.errors { ref ld.errors.push("{s.rel}: {e}"); }
        ref ld.p.files.push(f);
        ld.files += 1;
        if dirKey.has(s.dir) { continue; }
        // a unique key per package: its name, or the folder's when taken
        var key = f.pkg;
        if ld.p.pkgByName.has(key) {
            key = modSegment(s.dir.replace("/", "_"));
            if key == "" || ld.p.pkgByName.has(key) { key = "{f.pkg}{ld.p.pkgs.len()}"; }
        }
        ref dirKey.set(s.dir, key);
        var mp = "";
        if s.dir == "" {
            mp = f.pkg == "main" ? "main" : modSegment(f.pkg);
        } else {
            var segs = List<str>();
            for seg in s.dir.split("/") { ref segs.push(modSegment(seg)); }
            mp = segs.join(".");
        }
        let pk = model.Pkg { name: key, path: s.dir == "" ? module : "{module}/{s.dir}", dir: s.dir, modPath: mp, outRel: "{mp.replace(".", "/")}.bi", isMain: f.pkg == "main" };
        ref ld.p.pkgs.push(pk);
        ref ld.p.pkgByName.set(key, ld.p.pkgs.len() - 1);
        ref ld.p.pkgByPath.set(pk.path, ld.p.pkgs.len() - 1);
    }
    for fi, s in srcs {
        let pi = ld.p.pkgByName.get(dirKey.get(s.dir) ?? "main") ?? 0;
        ref ld.p.pkgs[pi].files.push(fi);
    }
    for fi, s in srcs {
        let key = dirKey.get(s.dir) ?? "main";
        var fc = model.FileCtx { file: fi, pkg: key };
        for imp in ld.p.files[fi].imports {
            let path = ld.p.tree.nodes[imp].text;
            let alias = ld.p.tree.nodes[imp].aux;
            let local = ld.p.pkgByPath.get(path);
            if local != null {
                let target = ld.p.pkgs[local].name;
                let goName = ld.p.files[ld.p.pkgs[local].files.len() > 0 ? ld.p.pkgs[local].files[0] : fi].pkg;
                let a = alias != "" ? alias : (goName != "" ? goName : model.lastSeg(path));
                ref fc.aliases.set(a, target);
                continue;
            }
            if alias == "_" || alias == "." {
                ref ld.notes.push("{s.rel}: import {alias} \"{path}\" is not supported");
                continue;
            }
            let a = alias != "" ? alias : stdName(path);
            ref fc.aliases.set(a, stdName(path));
            if !knownStd(path) { ref ld.notes.push("{s.rel}: package \"{path}\" has no Bismuth mapping: calls into it are kept as written"); }
        }
        ref ld.p.fctx.push(fc);
    }
    hoistLocalTypes(ref ld.p);
    model.collect(ref ld.p);
    model.linkInterfaces(ref ld.p);
    ld
}

// findLocalTypes collects the type declarations inside a function body.
fn findLocalTypes(view model.Program p, int n, ref List<int> out) {
    if n < 0 { return; }
    if p.tree.nodes[n].kind == goast.S_TYPE {
        ref out.push(n);
        return;
    }
    for c in p.tree.nodes[n].kids { findLocalTypes(p, c, ref out); }
}

// hoistLocalTypes moves a type declared inside a function to the package,
// since Bismuth declares types only at the top level.
fn hoistLocalTypes(ref model.Program p) {
    for fi in 0..p.files.len() {
        var found = List<int>();
        for d in p.files[fi].decls {
            if p.tree.nodes[d].kind == goast.D_FUNC { findLocalTypes(p, d, ref found); }
        }
        for n in found {
            let copy = p.tree.nodes[n];
            ref p.tree.nodes.push(copy);
            ref p.files[fi].decls.push(p.tree.nodes.len() - 1);
            p.tree.nodes[n].kind = goast.S_EMPTY;
            p.tree.nodes[n].kids = List<int>();
        }
    }
}

fn knownStd(view str path) : bool {
    match path {
        "fmt" | "errors" | "strings" | "strconv" | "math" | "sort" | "slices" | "os" | "time" | "sync" | "unicode" | "unicode/utf8" | "cmp" | "golang.org/x/exp/constraints" | "maps" => true,
        _ => false,
    }
}

// loadDir reads a Go module (or a folder of .go files) under root.
fn loadDir(view str root, view List<str> excludes) : Loaded {
    var srcs = List<Source>();
    walk(root, "", excludes, ref srcs);
    var module = moduleOf(root);
    if module == "" { module = "main"; }
    build(srcs, module)
}

// loadSource reads a single Go file.
fn loadSource(view str text, view str name) : Loaded {
    var srcs = List<Source>();
    ref srcs.push(Source { path: name, rel: name, dir: "", text: text });
    build(srcs, "main")
}
