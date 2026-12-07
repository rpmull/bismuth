// mrust.crate: a Cargo crate's module tree. Reads Cargo.toml (package name,
// [lib] and [[bin]] paths), follows `mod x;` from src/lib.rs, src/main.rs
// and src/bin/*.rs to x.rs or x/mod.rs (or a #[path]), and lays the modules
// out as Bismuth files: the library's root as <name>.bi with its children
// under <name>/, each binary as <bin>.bi with its own children beside it.

import std.io.fs;
import mrust.rsast as ast;
import mrust.rsparser as parser;
import mrust.symbols as sy;

struct Crate {
    str name = "";               // package name, as Rust spells it (dashes become underscores)
    str libRoot = "";            // source of the library root, "" if none
    List<str> binNames = List<str>();
    List<str> binRoots = List<str>();
    List<sy.ModUnit> mods = List<sy.ModUnit>();
    List<str> notes = List<str>();
    int filesRead = 0;
    str err = "";
}

fn normSlash(view str p) : str { p.replace("\\", "/") }

fn dirOf(view str p) : str {
    let s = normSlash(p);
    let i = s.rfind("/");
    i != null ? s.sub(0, i) : "."
}

fn baseName(view str p) : str {
    let s = normSlash(p);
    let i = s.rfind("/");
    i != null ? s.sub(i + 1, s.len()) : s
}

fn stripRs(view str p) : str { p.endsWith(".rs") ? p.sub(0, p.len() - 3) : p }

// tomlValue reads `key = "value"` in a section of Cargo.toml.
fn tomlValue(view str text, view str section, view str key) : str {
    var cur = "";
    for raw in text.lines() {
        let l = raw.trim();
        if l.startsWith("[") {
            cur = l;
            continue;
        }
        if cur != section { continue; }
        let eq = l.find("=");
        if eq == null { continue; }
        if l.sub(0, eq).trim() != key { continue; }
        let v = l.sub(eq + 1, l.len()).trim();
        if v.startsWith("\"") && v.len() >= 2 {
            let close = v.find("\"", 1) ?? v.len();
            return v.sub(1, close);
        }
        return v;
    }
    ""
}

// tomlBins lists the [[bin]] tables' (name, path).
fn tomlBins(view str text) : List<(str, str)> {
    var out = List<(str, str)>();
    var inBin = false;
    var name = "";
    var path = "";
    for raw in text.lines() {
        let l = raw.trim();
        if l.startsWith("[") {
            if inBin && name != "" { ref out.push((name, path)); }
            inBin = l == "[[bin]]";
            name = "";
            path = "";
            continue;
        }
        if !inBin { continue; }
        let eq = l.find("=");
        if eq == null { continue; }
        let k = l.sub(0, eq).trim();
        var v = l.sub(eq + 1, l.len()).trim();
        if v.startsWith("\"") && v.endsWith("\"") && v.len() >= 2 { v = v.sub(1, v.len() - 1); }
        if k == "name" { name = v; }
        if k == "path" { path = v; }
    }
    if inBin && name != "" { ref out.push((name, path)); }
    out
}

// loadCrate reads the crate at dir.
fn loadCrate(view str dir, view List<str> excludes) : Crate {
    var c = Crate {};
    let root = normSlash(dir);
    let tomlPath = "{root}/Cargo.toml";
    var toml = "";
    if fs.exists(tomlPath) { toml = fs.readText(tomlPath).or(""); }
    c.name = tomlValue(toml, "[package]", "name").replace("-", "_");
    if c.name == "" { c.name = baseName(root).replace("-", "_"); }
    let libName = tomlValue(toml, "[lib]", "name");
    let libPath = tomlValue(toml, "[lib]", "path");
    let libFile = libPath != "" ? "{root}/{libPath}" : "{root}/src/lib.rs";
    let libKey = libName != "" ? libName.replace("-", "_") : c.name;
    if fs.exists(libFile) {
        c.libRoot = libFile;
        ref loadModule(ref c, libFile, libKey, libKey, "", "{libKey}.bi", libKey, false, excludes);
    }
    // binaries: src/main.rs, src/bin/*.rs, [[bin]]
    var bins = tomlBins(toml);
    if fs.exists("{root}/src/main.rs") {
        var have = false;
        for (n, p) in bins {
            if p == "src/main.rs" { have = true; }
        }
        if !have { ref bins.push(("main", "src/main.rs")); }
    }
    let binDir = "{root}/src/bin";
    if fs.exists(binDir) {
        let ents = fs.listDir(binDir).or(List<str>());
        for e in ents.sorted() {
            if e.endsWith(".rs") { ref bins.push((stripRs(e), "src/bin/{e}")); }
        }
    }
    for (n, p) in bins {
        let file = p != "" ? "{root}/{p}" : "{root}/src/bin/{n}.rs";
        if !fs.exists(file) { continue; }
        let bname = sy.camel(n.replace("-", "_"));
        ref c.binNames.push(bname);
        ref c.binRoots.push(file);
        // the binary's root module key is "crate" for the main binary
        let key = n == "main" ? "crate" : "crate@{n}";
        ref loadModule(ref c, file, key, key, "", "{bname}.bi", bname, true, excludes);
    }
    if c.mods.len() == 0 { c.err = "no src/lib.rs or src/main.rs under {root}"; }
    c
}

fn loadModule(ref Crate c, view str file, view str key, view str crateRoot, view str parentKey, view str relOut, view str bpath, bool isEntry, view List<str> excludes) {
    for x in excludes {
        if normSlash(file).contains("/{x}/") { return; }
    }
    let text = fs.readText(file);
    if text.isErr() {
        ref c.notes.push("{file}: cannot read");
        return;
    }
    c.filesRead += 1;
    let pr = parser.parseRust(text.or(""), file);
    var m = sy.ModUnit { key: key, bpath: bpath, relOut: relOut, file: file, tree: pr.tree, items: pr.items, isEntry: isEntry, parentKey: parentKey, crateRoot: crateRoot };
    for n in pr.notes { ref c.notes.push(n); }
    ref c.mods.push(m);
    // children: `mod x;`
    let isModRs = baseName(file) == "mod.rs" || baseName(file) == "lib.rs" || baseName(file) == "main.rs" || parentKey == "";
    let base = isModRs ? dirOf(file) : "{dirOf(file)}/{stripRs(baseName(file))}";
    for ix in pr.items {
        let it = pr.tree.items[ix];
        if it.kind != ast.IK_MOD || !it.external || it.isTest { continue; }
        var childFile = "";
        if it.pathAttr != "" {
            childFile = "{dirOf(file)}/{it.pathAttr}";
        } else if fs.exists("{base}/{it.name}.rs") {
            childFile = "{base}/{it.name}.rs";
        } else if fs.exists("{base}/{it.name}/mod.rs") {
            childFile = "{base}/{it.name}/mod.rs";
        } else {
            ref c.notes.push("{file}:{it.line}: module `{it.name}` not found");
            continue;
        }
        let ckey = "{key}::{it.name}";
        var cb = "";
        var cr = "";
        if isEntry && parentKey == "" {
            // a binary's modules sit beside it
            cb = it.name;
            cr = "{it.name}.bi";
        } else {
            cb = "{bpath}.{it.name}";
            cr = "{bpath.replace(".", "/")}/{it.name}.bi";
        }
        ref loadModule(ref c, childFile, ckey, crateRoot, key, cr, cb, false, excludes);
    }
}

// biMakeLists writes the build for the translated crate.
fn biMakeLists(view Crate c, bool helpers) : str {
    var b = StrBuf.new();
    ref b.write("# Generated by `bic rs2bi` from the {c.name} crate\n");
    ref b.write("bimake_minimum_required(VERSION 1.0)\n");
    ref b.write("project({c.name} VERSION 0.1.0)\n\n");
    let hasLib = c.libRoot != "";
    if hasLib { ref b.write("add_library({c.name} STATIC {c.name}.bi)\n\n"); }
    for n in c.binNames {
        let exe = n == "main" && hasLib ? "{c.name}_main" : (n == "main" ? c.name : n);
        ref b.write("add_executable({exe} {n}.bi)\n");
        if hasLib { ref b.write("target_link_libraries({exe} PRIVATE {c.name})\n"); }
    }
    b.str()
}
