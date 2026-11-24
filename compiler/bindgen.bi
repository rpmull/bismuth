// bindgen: bic bindgen, C headers to ordinary Bismuth declarations (a
// port of bindgen.go and of cmd/bic/bindgen.go's command line).
//
// The generator reads a header with the same preprocessor run and parser as
// `import c` (cimport.bi), keeps the declarations that come from the
// header's own directory (not the system headers it includes), and writes
// them as `extern c fn`, `struct`, `type` and `const` declarations for one
// target. The output is meant to be checked in: building with it needs no
// C compiler, and it is the same on every build machine.

import minstall.osys;
import cimport;
import checker;
import util;
import std.os;
import std.io.fs;

// BindgenOptions says what to generate.
struct BindgenOptions {
    str cc;                     // the C compiler whose preprocessor reads the header ("": $CC, else cc)
    List<str> includes;         // extra include directories
    str target;                 // the OS whose type sizes and macros apply
    str header;                 // the header's path
    // lib is the library the functions come from, as `@link` names it
    // ("gfx" for libgfx.so, gfx.dll and libgfx.dylib). Empty: the
    // header's name.
    str lib;
    str command;                // the command line recorded in the output's header comment
}

fn newBindgenOptions() : BindgenOptions {
    BindgenOptions { cc: "", includes: List<str>(), target: "", header: "", lib: "", command: "" }
}

struct Bindgen {
    cimport.CModule cm;
    str lib;
    str target;
    str absDir;
    util.StrMap names;          // C type key ("struct Color", "typedef Color") -> index in nameVals
    List<str> nameVals;
    util.StrMap emitted;        // Bismuth type names written
    util.StrMap consts;         // constants written
    List<str> notes;
    StrBuf b;
    str section;
    int outAlign;
}

// bindgen returns Bismuth declarations for the header's functions, types,
// enum constants and object-like macros on o.target, and leaves notes on
// what it left out in notes. An error is left in err.
fn bindgen(view BindgenOptions o, ref List<str> notes, ref str err) : str {
    var dir = "";
    var base = o.header;
    let slash = util.lastByte(o.header, 47);
    if slash >= 0 {
        dir = o.header.sub(0, slash + 1);
        base = o.header.sub(slash + 1, o.header.len());
    }
    if dir == "" { dir = "."; }
    dir = cimport.pathClean(dir);
    var cm = cimport.newCModuleValue("", base, dir, o.target);
    let e = cimport.readCHeader(ref cm, o.cc, o.includes, o.target);
    if e != "" {
        err = e;
        return "";
    }
    var lib = o.lib;
    if lib == "" { lib = cimport.libBase(base); }
    let target = cm.target;
    var g = Bindgen {
        cm: cm, lib: lib, target: target, absDir: absPath(dir), names: util.StrMap.new(), nameVals: List<str>(),
        emitted: util.StrMap.new(), consts: util.StrMap.new(), notes: List<str>(), b: StrBuf.new(), section: "", outAlign: 1,
    };
    let src = run(ref g, o);
    notes = g.notes;
    src
}

// absPath is filepath.Abs.
fn absPath(view str p) : str {
    if cimport.isAbs(p) { return cimport.pathClean(p); }
    var err = "";
    let wd = osys.getwd(ref err);
    cimport.pathJoin(wd, p)
}

impl Bindgen {
    fn local(view self, view str file0) : bool {
        if file0 == "" { return false; }
        var file = "{file0}";
        if !cimport.isAbs(file) { file = cimport.pathJoin(".", file); }
        absPath(file).startsWith("{self.absDir}/")
    }

    fn note(ref self, str s) { ref self.notes.push(s); }

    fn name(view self, view str key) : str {
        let i = self.names.get(key);
        if i < 0 { return ""; }
        self.nameVals[i]
    }

    fn setName(ref self, str key, str v) {
        let i = self.names.get(key);
        if i >= 0 {
            self.nameVals[i] = v;
            return;
        }
        ref self.names.put(key, self.nameVals.len());
        ref self.nameVals.push(v);
    }

    fn sec(ref self, view str s) {
        if self.section != s {
            self.section = "{s}";
            ref self.b.write("\n// {s}\n\n");
        }
    }
}

// cut is strings.Cut(k, " ").
fn cutKind(view str k) : str {
    let i = k.find(" ");
    if i == null { return "{k}"; }
    k.sub(0, i)
}

fn cutName(view str k) : str {
    let i = k.find(" ");
    if i == null { return ""; }
    k.sub(i + 1, k.len())
}

fn run(ref Bindgen g, view BindgenOptions o) : str {
    var keys = List<str>();
    for k in g.cm.order {
        if g.local(g.cm.originOf(k)) { ref keys.push(k); }
    }
    // Name the types first, so declarations can refer to types declared
    // after them (pointers to later structs).
    for k in keys {
        let kind = cutKind(k);
        let name = cutName(k);
        if kind == "typedef" {
            let t = g.cm.typedefs.get(name);
            if t >= 0 {
                let tk0 = g.cm.tKind[t];
                if (tk0 == "struct" || tk0 == "union" || tk0.startsWith("opaque-")) && g.cm.tName[t] != "" {
                    // typedef struct Color { ... } Color: one type, the typedef's name
                    let tk = "{cimport.trimPrefix(tk0, "opaque-")} {g.cm.tName[t]}";
                    if !g.names.has(tk) { ref g.setName(tk, bindName(name)); }
                }
            }
            ref g.setName(k, bindName(name));
        } else if kind == "struct" || kind == "union" {
            if !g.names.has(k) { ref g.setName(k, bindName(name)); }
        }
    }

    var targets = List<str>();
    ref targets.push(g.target);
    ref g.b.write(bindgenHeader(o, g.lib, targets));
    for k in keys {
        let kind = cutKind(k);
        let name = cutName(k);
        if kind == "typedef" {
            emitTypedef(ref g, name);
        } else if kind == "struct" || kind == "union" {
            let bn = g.name(k);
            if g.emitted.has(bn) { continue; }
            let t = g.cm.tags.get(k);
            ref g.sec("types");
            emitStruct(ref g, bn, t);
        }
    }
    for k in keys {
        let kind = cutKind(k);
        let name = cutName(k);
        if kind == "const" {
            let ei = g.cm.enums.get(name);
            if ei >= 0 {
                ref g.sec("constants");
                ref g.b.write("const i32 {bindName(name)} = {g.cm.enumVals[ei]};\n");
                ref g.consts.put(name, 1);
            }
        }
    }
    emitMacros(ref g, keys);
    for k in keys {
        let kind = cutKind(k);
        let name = cutName(k);
        if kind == "func" {
            ref g.sec("functions");
            emitFunc(ref g, name);
        } else if kind == "var" {
            ref g.note("{name}: a C variable; extern variables are not declarable in Bismuth yet, so it was left out");
        }
    }
    g.b.str()
}

// toSlash is filepath.ToSlash (paths already use slashes here).
fn toSlash(view str p) : str { "{p}" }

// bindgenHeader is the comment generated bindings start with, for the
// targets they hold for. Its first line marks the file as generated, so
// the compiler does not lint the C names in it.
fn bindgenHeader(view BindgenOptions o, str lib0, view List<str> targets) : str {
    var cmd = o.command;
    if cmd == "" { cmd = "bic bindgen {toSlash(o.header)}"; }
    var lib = lib0;
    if lib == "" { lib = cimport.libBase(cimport.pathBase(o.header)); }
    var b = StrBuf.new();
    ref b.write("// Code generated by bic bindgen from {cimport.pathBase(o.header)}; DO NOT EDIT.\n");
    ref b.write("//\n//   {cmd}\n//\n");
    if targets.len() == 1 {
        let t = targets[0];
        ref b.write("// For {cimport.targetDisplay(t)} ({dataModel(t)}). The functions come from the library\n");
        ref b.write("// {checker.quote(lib)}, {cimport.libFile(t, lib)} on {cimport.targetDisplay(t)}.\n");
    } else {
        ref b.write("// The same for Linux, Windows and macOS. The functions come from the\n");
        ref b.write("// library {checker.quote(lib)}: {cimport.libFile("linux", lib)}, {cimport.libFile("windows", lib)} or {cimport.libFile("darwin", lib)}.\n");
    }
    b.str()
}

fn dataModel(view str target) : str {
    if target == "windows" { return "LLP64, long is 4 bytes"; }
    "LP64, long is 8 bytes"
}

fn isKeyword(view str n) : bool {
    n == "let" || n == "var" || n == "const" || n == "fn" || n == "struct" || n == "enum" ||
        n == "impl" || n == "type" || n == "match" || n == "if" || n == "else" || n == "for" ||
        n == "while" || n == "in" || n == "return" || n == "break" || n == "continue" ||
        n == "defer" || n == "unsafe" || n == "async" || n == "await" || n == "spawn" ||
        n == "import" || n == "new" || n == "null" || n == "true" || n == "false" ||
        n == "self" || n == "comptime" || n == "loop" || n == "ref" || n == "view"
}

// bindName makes a C name usable as a Bismuth name.
fn bindName(view str n) : str {
    if isKeyword(n) { return "{n}_"; }
    "{n}"
}

fn emitTypedef(ref Bindgen g, str name) {
    let t = g.cm.typedefs.get(name);
    if t < 0 || stdIntTypedef(name) { return; }
    let bn = g.name("typedef {name}");
    let kind = g.cm.tKind[t];
    if kind == "struct" || kind == "union" || kind == "opaque-struct" || kind == "opaque-union" {
        if g.cm.tName[t] != "" {
            let tk = "{cimport.trimPrefix(kind, "opaque-")} {g.cm.tName[t]}";
            if g.name(tk) == bn {
                if !g.emitted.has(bn) {
                    ref g.sec("types");
                    emitStruct(ref g, bn, g.cm.tags.get(tk));
                }
                return;
            }
            // typedef struct tag other: an alias of the tag's type
            ref g.sec("types");
            var ok = false;
            let ty = btype(ref g, t, false, 0, ref ok);
            if !ok {
                ref g.note("{name}: {ty}");
                return;
            }
            ref g.b.write("type {bn} = {ty};\n");
            ref g.emitted.put(bn, 1);
            return;
        }
        ref g.sec("types");
        emitStruct(ref g, bn, t);
        return;
    }
    if kind == "enum" {
        ref g.sec("types");
        ref g.b.write("type {bn} = i32; // C enum\n");
        ref g.emitted.put(bn, 1);
        return;
    }
    if kind == "func" {
        ref g.sec("types");
        ref g.b.write("type {bn} = *void; // C function pointer: {cTypeText(g.cm, t)}\n");
        ref g.emitted.put(bn, 1);
        return;
    }
    var ok = false;
    let ty = btype(ref g, t, false, 0, ref ok);
    if !ok {
        ref g.note("typedef {name}: {ty}");
        return;
    }
    ref g.sec("types");
    ref g.b.write("type {bn} = {ty};\n");
    ref g.emitted.put(bn, 1);
}

fn stdIntTypedef(view str n) : bool {
    n == "size_t" || n == "ssize_t" || n == "uintptr_t" || n == "intptr_t" || n == "ptrdiff_t" || n == "wchar_t" || n == "off_t" ||
        n == "time_t" || n == "int8_t" || n == "int16_t" || n == "int32_t" || n == "int64_t" || n == "uint8_t" || n == "uint16_t" ||
        n == "uint32_t" || n == "uint64_t"
}

fn emitStruct(ref Bindgen g, str bn, int t) {
    ref g.emitted.put(bn, 1);
    if t < 0 || !g.cm.tDefined[t] {
        ref g.b.write("struct {bn} \{ } // opaque in C: use it through a pointer\n");
        return;
    }
    if g.cm.tKind[t].startsWith("opaque-") {
        ref g.b.write("struct {bn} \{ } // has bit-fields, which Bismuth cannot lay out: use it through a pointer\n");
        ref g.note("{bn}: has bit-fields; declared opaque");
        return;
    }
    if g.cm.tKind[t] == "union" {
        let size = csize(ref g, t);
        let align = g.outAlign;
        ref g.b.write("// C union of {joinStrs(g.cm.tFNames[t], ", ")}\n");
        if align > 1 {
            ref g.b.write("struct {bn} \{ @align({align}) [{size}]u8 bytes; }\n");
        } else {
            ref g.b.write("struct {bn} \{ [{size}]u8 bytes; }\n");
        }
        return;
    }
    var lines = List<str>();
    let fnames = g.cm.tFNames[t];
    let ftypes = g.cm.tFTypes[t];
    var i = 0;
    while i < fnames.len() {
        var ok = false;
        let ty = btype(ref g, ftypes[i], false, 0, ref ok);
        if !ok {
            ref g.b.write("struct {bn} \{ } // field {fnames[i]}: {ty}; use it through a pointer\n");
            ref g.note("{bn}.{fnames[i]}: {ty}; {bn} declared opaque");
            return;
        }
        ref lines.push("    {ty} {bindName(fnames[i])};");
        i += 1;
    }
    if lines.len() == 0 {
        ref g.b.write("struct {bn} \{ }\n");
        return;
    }
    ref g.b.write("struct {bn} \{\n{joinStrs(lines, "\n")}\n}\n");
}

fn joinStrs(view List<str> xs, view str sep) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < xs.len() {
        if i > 0 { ref b.write(sep); }
        ref b.write(xs[i]);
        i += 1;
    }
    b.str()
}

fn emitFunc(ref Bindgen g, str name) {
    let f = g.cm.funcs.get(name);
    if f < 0 { return; }
    if g.cm.dInline[f] {
        ref g.note("{name}: defined in the header (static inline), so no library exports it; left out");
        return;
    }
    let ft = g.cm.dT[f];
    var raw = false;
    var ps = List<str>();
    var used = util.StrMap.new();
    let params = g.cm.tParams[ft];
    let pnames = g.cm.tPNames[ft];
    var i = 0;
    while i < params.len() {
        var ok = false;
        let ty = btype(ref g, params[i], true, 0, ref ok);
        if !ok {
            ref g.b.write("// {name}: parameter {i + 1} is {ty}\n");
            ref g.note("{name}: parameter {i + 1} is {ty}; left out");
            return;
        }
        if ty.startsWith("*") { raw = true; }
        var pn = "";
        if i < pnames.len() { pn = bindName(pnames[i]); }
        if pn == "" || used.has(pn) { pn = "a{i}"; }
        ref used.put(pn, 1);
        ref ps.push("{ty} {pn}");
        i += 1;
    }
    if g.cm.tVariadic[ft] { ref ps.push("..."); }
    var ret = "";
    let rt = g.cm.tRet[ft];
    if !(g.cm.tKind[rt] == "prim" && g.cm.tName[rt] == "void") {
        var ok = false;
        let ty = btype(ref g, rt, false, 0, ref ok);
        if !ok {
            ref g.b.write("// {name}: returns {ty}\n");
            ref g.note("{name}: returns {ty}; left out");
            return;
        }
        if ty.startsWith("*") { raw = true; }
        ret = " : {ty}";
    }
    var pre = "";
    if raw && !g.cm.safe.has(name) { pre = "unsafe "; }
    ref g.b.write("@link({checker.quote(g.lib)}) {pre}extern c fn {bindName(name)}({joinStrs(ps, ", ")}){ret};\n");
}

// defineMatch is Go's `(?m)^[ \t]*#[ \t]*define[ \t]+([A-Za-z_]\w*)([ \t(]|$)`
// on one line: it returns the macro's name, or "", and leaves the
// character after it ("" at the end of the line) in after.
fn defineMatch(view str line, ref str after) : str {
    let n = line.len();
    var i = 0;
    while i < n && (line.byteAt(i) == 32 || line.byteAt(i) == 9) { i += 1; }
    if i >= n || line.byteAt(i) != 35 { return ""; }
    i += 1;
    while i < n && (line.byteAt(i) == 32 || line.byteAt(i) == 9) { i += 1; }
    if i + 6 > n || line.sub(i, i + 6) != "define" { return ""; }
    i += 6;
    if i >= n || !(line.byteAt(i) == 32 || line.byteAt(i) == 9) { return ""; }
    while i < n && (line.byteAt(i) == 32 || line.byteAt(i) == 9) { i += 1; }
    if i >= n || !cimport.isIdentStart(int(line.byteAt(i))) { return ""; }
    var j = i + 1;
    while j < n && cimport.isWord(int(line.byteAt(j))) { j += 1; }
    if j >= n {
        after = "";
        return line.sub(i, j);
    }
    let c = line.byteAt(j);
    if c == 32 || c == 9 || c == 40 {
        after = line.sub(j, j + 1);
        return line.sub(i, j);
    }
    ""
}

// emitMacros writes the object-like macros the header's own files define.
fn emitMacros(ref Bindgen g, view List<str> keys) {
    var files = util.StrMap.new();
    var paths = List<str>();
    for k in g.cm.order {
        let f = g.cm.originOf(k);
        if g.local(f) && !files.has(f) {
            ref files.put(f, 1);
            ref paths.push(f);
        }
    }
    let main = cimport.pathJoin(g.cm.dir, g.cm.header);
    if !files.has(main) {
        ref files.put(main, 1);
        ref paths.push(main);
    }
    ref paths.sort();
    // the header first, in the order it defines them
    var ordered = List<str>();
    for p in paths {
        if p == main { ref ordered.push(p); }
    }
    for p in paths {
        if p != main { ref ordered.push(p); }
    }
    var seen = util.StrMap.new();
    var names = List<str>();
    for f in ordered {
        match fs.readText(f) {
            Ok(text) => {
                for line in text.split("\n") {
                    var after = "";
                    let m = defineMatch(line, ref after);
                    if m == "" { continue; }
                    if after == "(" || seen.has(m) || m.startsWith("_") { continue; }
                    ref seen.put(m, 1);
                    if g.cm.macros.has(m) { ref names.push(m); }
                }
            },
            Err(e) => {},
        }
    }
    // Translate each macro from its body, then the rest from what the
    // preprocessor expands them to (function-like macros: #define E D(3)).
    var decls = List<str>();
    var left = List<str>();
    for n in names {
        let body = g.cm.macroBody(n).trim();
        var decl = "";
        if body != "" && !g.consts.has(n) && !g.emitted.has(n) { // "": include guards and flags
            var ok = false;
            decl = macroConst(ref g, n, body, ref ok);
            if ok {
                ref g.consts.put(n, 1);
            } else {
                decl = "";
                ref left.push(n);
            }
        }
        ref decls.push(decl);
    }
    var expanded = util.StrMap.new();
    var expansions = List<str>();
    if left.len() > 0 { expandMacros(g, left, ref expanded, ref expansions); }
    var i = 0;
    while i < names.len() {
        let n = names[i];
        var decl = decls[i];
        i += 1;
        if decl == "" {
            let body = g.cm.macroBody(n).trim();
            if body == "" || g.consts.has(n) || g.emitted.has(n) { continue; }
            let x = expanded.get(n);
            var ok = false;
            if x >= 0 && expansions[x] != body { decl = macroConst(ref g, n, expansions[x], ref ok); }
            if !ok {
                ref g.note("macro {n} = {body}: not a constant bindgen can translate; left out");
                continue;
            }
            ref g.consts.put(n, 1);
        }
        ref g.sec("constants");
        ref g.b.write("{decl}\n");
    }
}

// expandMacros runs the header's preprocessor once more to expand each of
// names, leaving each expansion in expansions at the index expanded gives.
fn expandMacros(view Bindgen g, view List<str> names, ref util.StrMap expanded, ref List<str> expansions) {
    if g.cm.cc == "" { return; }
    let tmp = cimport.makeTempDir("bic-bindgen");
    if tmp == "" { return; }
    var src = StrBuf.new();
    ref src.write("#include \"{g.cm.header}\"\n");
    var i = 0;
    while i < names.len() {
        ref src.write("{MACRO_MARK}{i} {names[i]}\n");
        i += 1;
    }
    let path = cimport.pathJoin(tmp, "m.c");
    cimport.writeFile(path, src.str());
    var argv = List<str>();
    ref argv.push(g.cm.cc);
    ref argv.push("-E");
    for a in g.cm.ccArgs { ref argv.push(a); }
    ref argv.push(path);
    var out = "";
    let ran = cimport.runOutput(argv, ref out);
    cimport.removeAll(tmp);
    if !ran { return; }
    for line in out.split("\n") {
        if !line.startsWith(MACRO_MARK) { continue; }
        let rest = line.sub(MACRO_MARK.len(), line.len());
        let sp = rest.find(" ");
        if sp == null { continue; }
        let k = rest.sub(0, sp).parseInt().or(-1);
        if k < 0 || k >= names.len() || expanded.has(names[k]) { continue; }
        ref expanded.put(names[k], expansions.len());
        ref expansions.push(rest.sub(sp + 1, rest.len()).trim());
    }
}

const MACRO_MARK = "__bic_bindgen_macro_";

fn stripParens(view str b0) : str {
    var b = b0.trim();
    while b.len() >= 2 && b.startsWith("(") && b.endsWith(")") && balanced(b.sub(1, b.len() - 1)) { b = b.sub(1, b.len() - 1).trim(); }
    b
}

fn balanced(view str s) : bool {
    var d = 0;
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 40 {
            d += 1;
        } else if c == 41 {
            d -= 1;
            if d < 0 { return false; }
        }
        i += 1;
    }
    d == 0
}

// compoundMatch is Go's `^\(\s*(?:struct\s+)?([A-Za-z_]\w*)\s*\)\s*\{(.*)\}$`:
// it returns the type name, or "", and leaves the initializers in inner.
fn compoundMatch(view str b, ref str inner) : str {
    let n = b.len();
    if n == 0 || b.byteAt(0) != 40 { return ""; }
    var i = 1;
    while i < n && cimport.isReSpace(int(b.byteAt(i))) { i += 1; }
    // (?:struct\s+)? first, then without it
    if i + 6 < n && b.sub(i, i + 6) == "struct" && cimport.isReSpace(int(b.byteAt(i + 6))) {
        var j = i + 6;
        while j < n && cimport.isReSpace(int(b.byteAt(j))) { j += 1; }
        let tn = compoundRest(b, j, ref inner);
        if tn != "" { return tn; }
    }
    compoundRest(b, i, ref inner)
}

fn compoundRest(view str b, int i0, ref str inner) : str {
    let n = b.len();
    var i = i0;
    if i >= n || !cimport.isIdentStart(int(b.byteAt(i))) { return ""; }
    var j = i + 1;
    while j < n && cimport.isWord(int(b.byteAt(j))) { j += 1; }
    let tn = b.sub(i, j);
    while j < n && cimport.isReSpace(int(b.byteAt(j))) { j += 1; }
    if j >= n || b.byteAt(j) != 41 { return ""; }
    j += 1;
    while j < n && cimport.isReSpace(int(b.byteAt(j))) { j += 1; }
    if j >= n || b.byteAt(j) != 123 { return ""; }
    j += 1;
    if n - 1 < j || b.byteAt(n - 1) != 125 { return ""; }
    let body = b.sub(j, n - 1);
    if cimport.hasByte(body, 10) { return ""; }
    inner = body;
    tn
}

// macroConst translates an object-like macro: numbers, strings, other
// constants and struct compound literals ((Color){ 230, 41, 55, 255 }).
fn macroConst(ref Bindgen g, str name, str body, ref bool ok) : str {
    ok = false;
    let bn = bindName(name);
    let b = stripParens(body);
    var ty = "";
    var sok = false;
    let v = scalarLit(g, b, ref ty, ref sok);
    if sok {
        ok = true;
        if ty != "" { return "const {ty} {bn} = {v};"; }
        return "const {bn} = {v};";
    }
    if b.startsWith("\"") && b.endsWith("\"") {
        var uok = false;
        let s = cimport.unquote(b, ref uok);
        if uok {
            ok = true;
            return "const {bn} = {biQuote(s)};";
        }
    }
    if g.consts.has(b) {
        ok = true;
        return "const {bn} = {bindName(b)};";
    }
    // integer expressions of numbers, enum constants and other macros:
    // (1 << 3), (A | B), UINT64_C(0x8000000000000000), ((uint32_t)1 << 31)
    if !cimport.hasAnyByte(b, "\"'") {
        var eok = false;
        let cv = evalMacroExpr(g, b, 0, ref eok);
        if eok {
            ok = true;
            let ety = cvalType(cv);
            if ety != "" { return "const {ety} {bn} = {cvalText(cv)};"; }
            return "const {bn} = {cvalText(cv)};";
        }
    }
    var inner = "";
    let tn = compoundMatch(b, ref inner);
    if tn != "" {
        let t = structOf(g, tn);
        var bt = g.name("typedef {tn}");
        if bt == "" { bt = g.name("struct {tn}"); }
        if t < 0 || bt == "" || g.cm.tKind[t] != "struct" { return ""; }
        let vals = splitTop(inner);
        let fnames = g.cm.tFNames[t];
        let ftypes = g.cm.tFTypes[t];
        if vals.len() > fnames.len() { return ""; }
        var inits = List<str>();
        var i = 0;
        while i < vals.len() {
            var vv = vals[i].trim();
            var fname = fnames[i];
            if vv.startsWith(".") {
                // designated: .r = 230
                let eq = vv.find("=");
                if eq == null { return ""; }
                fname = vv.sub(1, eq).trim();
                vv = vv.sub(eq + 1, vv.len()).trim();
            }
            var lty = "";
            var lok = false;
            var lit = scalarLit(g, stripParens(vv), ref lty, ref lok);
            if !lok {
                if g.consts.has(vv) {
                    lit = bindName(vv);
                } else {
                    return "";
                }
            }
            ref inits.push("{bindName(fname)}: {lit}");
            i += 1;
        }
        // fields the literal leaves out are zero in C
        var set = util.StrMap.new();
        for x in inits {
            let c = x.find(":");
            if c == null { ref set.put(x, 1); } else { ref set.put(x.sub(0, c), 1); }
        }
        var k = 0;
        while k < fnames.len() {
            if !set.has(bindName(fnames[k])) {
                var zok = false;
                let zero = zeroOf(g.cm, ftypes[k], ref zok);
                if !zok { return ""; }
                ref inits.push("{bindName(fnames[k])}: {zero}");
            }
            k += 1;
        }
        ok = true;
        return "const {bn} = {bt} \{ {joinStrs(inits, ", ")} };";
    }
    ""
}

// ---------------------------------------------------------------- macro expressions

// CVal is the value of a C integer constant expression: v holds its bits
// (sign- or zero-extended from its width), bits and uns its C type after
// promotion (int, unsigned int, a 64-bit long or long long, or unsigned).
struct CVal {
    int v;
    int bits;
    bool uns;
}

// fitVal wraps x.v to x's type.
fn fitVal(CVal x) : CVal {
    if x.bits == 32 {
        let lo = x.v & 0xFFFFFFFF;
        if x.uns { return CVal { v: lo, bits: 32, uns: true }; }
        return CVal { v: (lo ^ 0x80000000) - 0x80000000, bits: 32, uns: false };
    }
    x
}

fn cvalOf(int v, int bits, bool uns) : CVal { fitVal(CVal { v: v, bits: bits, uns: uns }) }

fn cvalBool(bool b) : CVal { CVal { v: b ? 1 : 0, bits: 32, uns: false } }

// cvalType is the Bismuth type a constant of x's C type is declared with:
// none for int, which an untyped constant holds.
fn cvalType(view CVal x) : str {
    if x.bits == 64 { return x.uns ? "u64" : "i64"; }
    if x.uns { return "u32"; }
    ""
}

fn cvalText(view CVal x) : str {
    if x.bits == 64 && x.uns { return "{u64.wrap(x.v)}"; }
    "{x.v}"
}

// MacroExpr evaluates a macro body as a C integer constant expression:
// literals with their suffixes, enum constants, other object-like macros,
// U?INTn_C(...), casts to integer types, parentheses, unary - + ~ !, the
// binary operators and ?:, with C's types (usual arithmetic conversions,
// unsigned wrap-around).
struct MacroExpr {
    List<str> toks;
    int i;
    bool ok;
    int depth;
}

// evalMacroExpr evaluates the expression text, reporting in ok whether
// all of it is one integer constant expression.
fn evalMacroExpr(view Bindgen g, view str text, int depth, ref bool ok) : CVal {
    ok = false;
    var tok = false;
    let toks = cTokens(text, ref tok);
    if !tok || toks.len() == 0 || depth > 16 { return CVal { v: 0, bits: 32, uns: false }; }
    var e = MacroExpr { toks: toks, i: 0, ok: true, depth: depth };
    let v = mxCond(ref e, g);
    ok = e.ok && e.i == e.toks.len();
    v
}

// cTokens splits C expression text into numbers, identifiers and
// operators; ok is false on anything else (strings, characters).
fn cTokens(view str s, ref bool ok) : List<str> {
    ok = true;
    var out = List<str>();
    let n = s.len();
    var i = 0;
    while i < n {
        let c = int(s.byteAt(i));
        if cimport.isGoSpace(c) {
            i += 1;
            continue;
        }
        if cimport.isWord(c) || c == 46 {
            var j = i + 1;
            while j < n && (cimport.isWord(int(s.byteAt(j))) || s.byteAt(j) == 46) { j += 1; }
            ref out.push(s.sub(i, j));
            i = j;
            continue;
        }
        if i + 1 < n {
            let two = s.sub(i, i + 2);
            if two == "<<" || two == ">>" || two == "<=" || two == ">=" || two == "==" || two == "!=" || two == "&&" || two == "||" {
                ref out.push(two);
                i += 2;
                continue;
            }
        }
        if cimport.hasByte("()|&^~+-*/%!<>?:", c) {
            ref out.push(s.sub(i, i + 1));
            i += 1;
            continue;
        }
        ok = false;
        return out;
    }
    out
}

impl MacroExpr {
    fn peek(view self) : str {
        if self.i < self.toks.len() { return self.toks[self.i]; }
        ""
    }

    fn next(ref self) : str {
        let t = self.peek();
        if self.i < self.toks.len() { self.i += 1; }
        t
    }

    fn expect(ref self, view str t) {
        if self.peek() != t {
            self.ok = false;
            return;
        }
        self.i += 1;
    }

    fn fail(ref self) : CVal {
        self.ok = false;
        CVal { v: 0, bits: 32, uns: false }
    }
}

fn mxCond(ref MacroExpr e, view Bindgen g) : CVal {
    let c = mxBin(ref e, g, 1);
    if !e.ok || e.peek() != "?" { return c; }
    ref e.next();
    let a = mxCond(ref e, g);
    ref e.expect(":");
    let b = mxCond(ref e, g);
    if !e.ok { return c; }
    let (bits, uns) = convType(a, b);
    if c.v != 0 { return cvalOf(a.v, bits, uns); }
    cvalOf(b.v, bits, uns)
}

fn binPrec(view str op) : int {
    if op == "||" { return 1; }
    if op == "&&" { return 2; }
    if op == "|" { return 3; }
    if op == "^" { return 4; }
    if op == "&" { return 5; }
    if op == "==" || op == "!=" { return 6; }
    if op == "<" || op == ">" || op == "<=" || op == ">=" { return 7; }
    if op == "<<" || op == ">>" { return 8; }
    if op == "+" || op == "-" { return 9; }
    if op == "*" || op == "/" || op == "%" { return 10; }
    0
}

fn mxBin(ref MacroExpr e, view Bindgen g, int minPrec) : CVal {
    var lhs = mxUnary(ref e, g);
    while e.ok {
        let op = e.peek();
        let p = binPrec(op);
        if p == 0 || p < minPrec { break; }
        ref e.next();
        let rhs = mxBin(ref e, g, p + 1);
        if !e.ok { break; }
        var bok = true;
        lhs = binOp(op, lhs, rhs, ref bok);
        if !bok { return ref e.fail(); }
    }
    lhs
}

// convType is the type of a binary operation on a and b (C's usual
// arithmetic conversions for operands of at least int's rank).
fn convType(view CVal a, view CVal b) : (int, bool) {
    if a.bits == b.bits { return (a.bits, a.uns || b.uns); }
    if a.bits > b.bits { return (a.bits, a.uns); }
    (b.bits, b.uns)
}

fn binOp(view str op, CVal a0, CVal b0, ref bool ok) : CVal {
    ok = true;
    if op == "&&" { return cvalBool(a0.v != 0 && b0.v != 0); }
    if op == "||" { return cvalBool(a0.v != 0 || b0.v != 0); }
    if op == "<<" || op == ">>" {
        // the left operand's type; a count outside it is undefined in C
        if b0.v < 0 || b0.v >= a0.bits {
            ok = false;
            return a0;
        }
        if op == "<<" { return cvalOf(a0.v << b0.v, a0.bits, a0.uns); }
        if a0.uns && a0.bits == 64 { return cvalOf(int.wrap(u64.wrap(a0.v) >> u64(b0.v)), 64, true); }
        return cvalOf(a0.v >> b0.v, a0.bits, a0.uns);
    }
    let (bits, uns) = convType(a0, b0);
    let a = cvalOf(a0.v, bits, uns);
    let b = cvalOf(b0.v, bits, uns);
    // 32-bit values are extended to 64 bits as their type says, so only
    // unsigned 64-bit ones need unsigned operations
    let u64op = bits == 64 && uns;
    if op == "==" { return cvalBool(a.v == b.v); }
    if op == "!=" { return cvalBool(a.v != b.v); }
    if op == "<" || op == ">" || op == "<=" || op == ">=" {
        var lt = a.v < b.v;
        var gt = a.v > b.v;
        if u64op {
            lt = cimport.ultI(a.v, b.v);
            gt = cimport.ultI(b.v, a.v);
        }
        if op == "<" { return cvalBool(lt); }
        if op == ">" { return cvalBool(gt); }
        if op == "<=" { return cvalBool(!gt); }
        return cvalBool(!lt);
    }
    if op == "+" { return cvalOf(a.v + b.v, bits, uns); }
    if op == "-" { return cvalOf(a.v - b.v, bits, uns); }
    if op == "*" { return cvalOf(a.v * b.v, bits, uns); }
    if op == "&" { return cvalOf(a.v & b.v, bits, uns); }
    if op == "|" { return cvalOf(a.v | b.v, bits, uns); }
    if op == "^" { return cvalOf(a.v ^ b.v, bits, uns); }
    if op == "/" || op == "%" {
        if b.v == 0 {
            ok = false;
            return a;
        }
        if u64op {
            let ua = u64.wrap(a.v);
            let ub = u64.wrap(b.v);
            if op == "/" { return cvalOf(int.wrap(ua / ub), bits, uns); }
            return cvalOf(int.wrap(ua % ub), bits, uns);
        }
        if b.v == -1 {
            // int.min / -1 wraps in C's two's complement targets
            if op == "/" { return cvalOf(0 - a.v, bits, uns); }
            return cvalOf(0, bits, uns);
        }
        if op == "/" { return cvalOf(a.v / b.v, bits, uns); }
        return cvalOf(a.v % b.v, bits, uns);
    }
    ok = false;
    a
}

fn mxUnary(ref MacroExpr e, view Bindgen g) : CVal {
    let t = ref e.next();
    if t == "" { return ref e.fail(); }
    if t == "-" {
        let x = mxUnary(ref e, g);
        return cvalOf(0 - x.v, x.bits, x.uns);
    }
    if t == "+" { return mxUnary(ref e, g); }
    if t == "~" {
        let x = mxUnary(ref e, g);
        return cvalOf(~x.v, x.bits, x.uns);
    }
    if t == "!" {
        let x = mxUnary(ref e, g);
        return cvalBool(x.v == 0);
    }
    if t == "(" {
        var bits = 0;
        var uns = false;
        let end = castAhead(e, g, ref bits, ref uns);
        if end >= 0 {
            e.i = end + 1;
            let x = mxUnary(ref e, g);
            return castTo(x, bits, uns);
        }
        let x = mxCond(ref e, g);
        ref e.expect(")");
        return x;
    }
    let c0 = int(t.byteAt(0));
    if c0 >= 48 && c0 <= 57 {
        var lok = false;
        let x = intLit(g, t, ref lok);
        if !lok { return ref e.fail(); }
        return x;
    }
    if !cimport.isIdentStart(c0) { return ref e.fail(); }
    // UINT64_C(x) and the like: x with the type the suffix gives it
    var cbits = 0;
    var cuns = false;
    if e.peek() == "(" && constMacroType(g, t, ref cbits, ref cuns) {
        ref e.next();
        let x = mxCond(ref e, g);
        ref e.expect(")");
        if cbits == 0 { return x; }
        return castTo(x, cbits, cuns);
    }
    let ei = g.cm.enums.get(t);
    if ei >= 0 {
        let v = g.cm.enumVals[ei];
        if v >= -2147483648 && v <= 2147483647 { return cvalOf(v, 32, false); }
        return cvalOf(v, 64, false);
    }
    if g.cm.macros.has(t) {
        var mok = false;
        let x = evalMacroExpr(g, g.cm.macroBody(t), e.depth + 1, ref mok);
        if !mok { return ref e.fail(); }
        return x;
    }
    ref e.fail()
}

// castAhead reports, when the tokens after a ( are an integer type name
// and a ), the index of the ) (else -1) and the type in bits and uns.
fn castAhead(view MacroExpr e, view Bindgen g, ref int bits, ref bool uns) : int {
    var words = List<str>();
    var named = "";
    var j = e.i;
    while j < e.toks.len() && e.toks[j] != ")" {
        let w = e.toks[j];
        if w == "unsigned" || w == "signed" || w == "int" || w == "long" || w == "short" || w == "char" {
            ref words.push(w);
        } else if w == "const" || w == "volatile" {
        } else if named == "" && words.len() == 0 && !g.cm.macros.has(w) && cimport.isIdentStart(int(w.byteAt(0))) {
            named = w;
        } else {
            return -1;
        }
        j += 1;
    }
    if j >= e.toks.len() || j + 1 >= e.toks.len() { return -1; }
    if named != "" {
        if words.len() > 0 { return -1; }
        if !namedIntType(g, named, 0, ref bits, ref uns) { return -1; }
        return j;
    }
    if words.len() == 0 { return -1; }
    if !primIntType(g, cimport.canonPrim(words), ref bits, ref uns) { return -1; }
    j
}

// castTo converts x to an integer type of the given width; types narrower
// than int are promoted back to int, as C does with the result.
fn castTo(view CVal x, int bits, bool uns) : CVal {
    if bits >= 32 { return cvalOf(x.v, bits, uns); }
    let mask = (1 << bits) - 1;
    var v = x.v & mask;
    if !uns && v >= (1 << (bits - 1)) { v -= 1 << bits; }
    CVal { v: v, bits: 32, uns: false }
}

// primIntType gives the width and signedness of a C integer type named as
// cimport.canonPrim spells it.
fn primIntType(view Bindgen g, view str n, ref int bits, ref bool uns) : bool {
    let long = g.target == "windows" ? 32 : 64;
    uns = n.startsWith("unsigned");
    if n == "char" || n == "signed char" || n == "unsigned char" {
        bits = 8;
    } else if n == "short" || n == "unsigned short" {
        bits = 16;
    } else if n == "int" || n == "unsigned int" {
        bits = 32;
    } else if n == "long" || n == "unsigned long" {
        bits = long;
    } else if n == "long long" || n == "unsigned long long" {
        bits = 64;
    } else {
        return false;
    }
    true
}

// namedIntType resolves a typedef name to an integer type: the header's
// typedefs, else the <stdint.h> names when the header did not include it.
fn namedIntType(view Bindgen g, view str name, int depth, ref int bits, ref bool uns) : bool {
    let t = g.cm.typedefs.get(name);
    if t >= 0 && depth < 16 {
        if g.cm.tKind[t] == "prim" { return primIntType(g, g.cm.tName[t], ref bits, ref uns); }
        if g.cm.tKind[t] == "typedef" { return namedIntType(g, g.cm.tName[t], depth + 1, ref bits, ref uns); }
        return false;
    }
    uns = name.startsWith("u");
    if name == "int8_t" || name == "uint8_t" {
        bits = 8;
    } else if name == "int16_t" || name == "uint16_t" {
        bits = 16;
    } else if name == "int32_t" || name == "uint32_t" {
        bits = 32;
    } else if name == "int64_t" || name == "uint64_t" || name == "intmax_t" || name == "uintmax_t" || name == "intptr_t" || name == "uintptr_t" {
        bits = 64;
    } else if name == "size_t" {
        bits = 64;
        uns = true;
    } else if name == "ssize_t" || name == "ptrdiff_t" {
        bits = 64;
        uns = false;
    } else {
        return false;
    }
    true
}

// constMacroType recognizes <stdint.h>'s integer constant macros
// (UINT64_C and the rest, and glibc's __UINT64_C forms) and gives the
// type their suffix gives a literal: bits 0 for the ones that add none.
fn constMacroType(view Bindgen g, view str name0, ref int bits, ref bool uns) : bool {
    var name = name0;
    while name.startsWith("_") { name = name.sub(1, name.len()); }
    if !name.endsWith("_C") { return false; }
    let base = name.sub(0, name.len() - 2);
    uns = base.startsWith("U");
    let s = uns ? base.sub(1, base.len()) : base;
    if s == "INT64" || s == "INTMAX" {
        bits = 64;
    } else if s == "INT32" {
        bits = uns ? 32 : 0;
    } else if s == "INT16" || s == "INT8" {
        bits = 0;
    } else {
        return false;
    }
    true
}

// intLit types an integer literal as C does: int, then (for hex and octal)
// unsigned int, then long or long long, as the value and suffix need.
fn intLit(view Bindgen g, view str t, ref bool ok) : CVal {
    ok = false;
    let digits = cimport.trimRightSet(t, "uUlL");
    let suf = t.sub(digits.len(), t.len()).toLower();
    var v = 0;
    if !cUint(digits, ref v) { return CVal { v: 0, bits: 32, uns: false }; }
    let sufU = suf.contains("u");
    let nl = suf.len() - (sufU ? 1 : 0);
    // u, l, ul, lu, ll, ull, llu
    if nl > 2 || (sufU && !suf.startsWith("u") && !suf.endsWith("u")) { return CVal { v: 0, bits: 32, uns: false }; }
    let hexOct = digits.len() > 1 && digits.byteAt(0) == 48;
    var bits = 32;
    if nl == 2 {
        bits = 64;
    } else if nl == 1 && g.target != "windows" {
        bits = 64;
    }
    var uns = sufU;
    while !litFits(v, bits, uns) {
        if !uns && (hexOct || bits == 64) {
            uns = true;
        } else if bits == 32 {
            bits = 64;
            uns = sufU;
        } else {
            return CVal { v: 0, bits: 32, uns: false };
        }
    }
    ok = true;
    CVal { v: v, bits: bits, uns: uns }
}

// litFits reports whether v, a literal's value as the bits of a u64,
// fits the type.
fn litFits(int v, int bits, bool uns) : bool {
    if bits == 64 { return uns || v >= 0; }
    if uns { return v >= 0 && v <= 0xFFFFFFFF; }
    v >= 0 && v <= 0x7FFFFFFF
}

fn zeroOf(view cimport.CModule m, int t, ref bool ok) : str {
    if m.tKind[t] == "prim" {
        ok = true;
        let n = m.tName[t];
        if n == "float" || n == "double" { return "0.0"; }
        if n == "bool" { return "false"; }
        return "0";
    }
    ok = false;
    ""
}

fn structOf(view Bindgen g, view str tn) : int {
    let t = g.cm.typedefs.get(tn);
    if t >= 0 {
        if g.cm.tKind[t] == "typedef" { return structOf(g, g.cm.tName[t]); }
        if g.cm.tName[t] != "" {
            let tt = g.cm.tags.get("{g.cm.tKind[t]} {g.cm.tName[t]}");
            if tt >= 0 { return tt; }
        }
        return t;
    }
    g.cm.tags.get("struct {tn}")
}

// splitTop splits on commas outside parentheses and braces.
fn splitTop(view str s) : List<str> {
    var out = List<str>();
    var d = 0;
    var start = 0;
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 40 || c == 123 {
            d += 1;
        } else if c == 41 || c == 125 {
            d -= 1;
        } else if c == 44 {
            if d == 0 {
                ref out.push(s.sub(start, i));
                start = i + 1;
            }
        }
        i += 1;
    }
    if s.sub(start, s.len()).trim() != "" { ref out.push(s.sub(start, s.len())); }
    out
}

// scalarLit translates a C number; ty is the Bismuth type its suffix
// gives, or "" for an untyped constant.
fn scalarLit(view Bindgen g, view str b0, ref str ty, ref bool ok) : str {
    ok = false;
    ty = "";
    var neg = "";
    var b = "{b0}";
    if b.startsWith("-") {
        neg = "-";
        b = b.sub(1, b.len()).trim();
    }
    if b == "" { return ""; }
    let c0 = b.byteAt(0);
    if !((c0 >= 48 && c0 <= 57) || c0 == 46) { return ""; }
    let digits = cimport.trimRightSet(b, "uUlL");
    let suf = b.sub(digits.len(), b.len()).toLower();
    var v = 0;
    if cUint(digits, ref v) {
        let long = suf.contains("ll") || (suf.contains("l") && g.target != "windows");
        if suf.contains("u") && long {
            ty = "u64";
        } else if suf.contains("u") {
            ty = "u32";
        } else if long {
            ty = "i64";
        }
        if neg != "" && ty.startsWith("u") {
            ty = "";
            return "";
        }
        ok = true;
        return "{neg}{u64.wrap(v)}";
    }
    var fb = cimport.trimRightSet(b, "fFlL");
    if fb.toLower().startsWith("0x") { return ""; } // hex floats
    var f = 0.0;
    var f64 fv = 0.0;
    if !cimport.parseGoFloat(fb, ref fv) { return ""; }
    if fb.startsWith(".") { fb = "0{fb}"; }
    if fb.endsWith(".") { fb = "{fb}0"; }
    if !fb.contains(".") {
        // 1e5 -> 1.0e5
        var i = 0;
        while i < fb.len() && fb.byteAt(i) != 101 && fb.byteAt(i) != 69 { i += 1; }
        if i < fb.len() {
            fb = "{fb.sub(0, i)}.0{fb.sub(i, fb.len())}";
        } else {
            fb = "{fb}.0";
        }
    }
    ty = "f64";
    if b.endsWith("f") || b.endsWith("F") { ty = "f32"; }
    ok = true;
    "{neg}{fb}"
}

// cUint parses a C integer literal without its suffix: decimal, 0x hex or
// 0 octal.
fn cUint(view str s0, ref int out) : bool {
    var base = 10;
    var s = "{s0}";
    if s.startsWith("0x") || s.startsWith("0X") {
        s = s.sub(2, s.len());
        base = 16;
    } else if s.len() > 1 && s.byteAt(0) == 48 {
        s = s.sub(1, s.len());
        base = 8;
    }
    if s.len() == 0 { return false; }
    let cutoff = int.wrap(u64(18446744073709551615) / u64(base)) + 1;
    var n = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        i += 1;
        var d = 0;
        if c >= 48 && c <= 57 {
            d = c - 48;
        } else if (c | 32) >= 97 && (c | 32) <= 122 {
            d = (c | 32) - 87;
        } else {
            return false;
        }
        if d >= base { return false; }
        if !cimport.ultI(n, cutoff) { return false; }
        n = n * base;
        let n1 = n + d;
        if cimport.ultI(n1, n) { return false; }
        n = n1;
    }
    out = n;
    true
}

// biQuote writes s as a Bismuth string literal.
fn biQuote(view str s) : str {
    var b = StrBuf.new();
    ref b.writeByte(34);
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 34 || c == 92 || c == 123 || c == 125 {
            ref b.writeByte(92);
            ref b.writeByte(c);
        } else if c == 10 {
            ref b.write("\\n");
        } else if c == 9 {
            ref b.write("\\t");
        } else if c == 13 {
            ref b.write("\\r");
        } else if c < 32 || c == 127 {
            ref b.write("\\x{util.hex2(int(c))}");
        } else {
            ref b.writeByte(c);
        }
        i += 1;
    }
    ref b.writeByte(34);
    b.str()
}

// btype is the Bismuth spelling of a C type on the target. In parameters
// a const char* is a str (a NUL-terminated string). If the type has no
// Bismuth spelling, ok is false and the text says why.
fn btype(ref Bindgen g, int t, bool param, int depth, ref bool ok) : str {
    ok = false;
    if t < 0 || depth > 20 { return "an unknown type"; }
    let kind = g.cm.tKind[t];
    let n = g.cm.tName[t];
    if kind == "prim" {
        ok = true;
        if n == "void" { return "void"; }
        if n == "bool" { return "bool"; }
        if n == "char" || n == "signed char" { return "i8"; }
        if n == "unsigned char" { return "u8"; }
        if n == "short" { return "i16"; }
        if n == "unsigned short" { return "u16"; }
        if n == "int" { return "i32"; }
        if n == "unsigned int" { return "u32"; }
        if n == "long" {
            if g.target == "windows" { return "i32"; }
            return "i64";
        }
        if n == "unsigned long" {
            if g.target == "windows" { return "u32"; }
            return "u64";
        }
        if n == "long long" { return "i64"; }
        if n == "unsigned long long" { return "u64"; }
        if n == "float" { return "f32"; }
        if n == "double" { return "f64"; }
        ok = false;
        return "C type {n}, which Bismuth has no equivalent of";
    }
    if kind == "ptr" {
        let e = g.cm.tElem[t];
        ok = true;
        if param && cimport.isCStrType(g.cm, t) { return "str"; }
        if g.cm.tKind[e] == "func" || (g.cm.tKind[e] == "prim" && g.cm.tName[e] == "void") { return "*void"; }
        var iok = false;
        let inner = btype(ref g, e, false, depth + 1, ref iok);
        ok = true;
        // a pointer to something unrepresentable is still a pointer
        if !iok { return "*void"; }
        return "*{inner}";
    }
    if kind == "array" {
        var iok = false;
        let inner = btype(ref g, g.cm.tElem[t], false, depth + 1, ref iok);
        if !iok {
            ok = false;
            return inner;
        }
        if g.cm.tN[t] <= 0 {
            ok = false;
            return "an array without a size";
        }
        ok = true;
        return "[{g.cm.tN[t]}]{inner}";
    }
    if kind == "typedef" {
        var sok = false;
        let sty = stdTypedefBi(n, g.target, ref sok);
        if sok {
            ok = true;
            return sty;
        }
        if g.names.has("typedef {n}") && g.local(g.cm.originOf("typedef {n}")) {
            ok = true;
            return g.name("typedef {n}");
        }
        let under = g.cm.typedefs.get(n);
        if under < 0 { return "C type {n}, which the header does not define"; }
        let uk = g.cm.tKind[under];
        if uk == "struct" || uk == "union" || uk.startsWith("opaque-") {
            let k = "{cimport.trimPrefix(uk, "opaque-")} {g.cm.tName[under]}";
            if g.names.has(k) && g.cm.tName[under] != "" {
                ok = true;
                return g.name(k);
            }
            return "C type {n} from a system header";
        }
        if uk == "func" {
            ok = true;
            return "*void";
        }
        return btype(ref g, under, param, depth + 1, ref ok);
    }
    if kind == "struct" || kind == "union" || kind == "opaque-struct" || kind == "opaque-union" {
        let k = "{cimport.trimPrefix(kind, "opaque-")} {n}";
        if g.names.has(k) && n != "" {
            ok = true;
            return g.name(k);
        }
        if n == "" { return "an anonymous {cimport.trimPrefix(kind, "opaque-")}"; }
        return "C type {k} from a system header";
    }
    if kind == "enum" {
        ok = true;
        return "i32";
    }
    if kind == "func" {
        ok = true;
        return "*void";
    }
    "an unknown type"
}

fn stdTypedefBi(view str n, view str target, ref bool ok) : str {
    ok = true;
    if n == "size_t" || n == "uintptr_t" || n == "uint64_t" || n == "__uint64_t" { return "u64"; }
    if n == "ssize_t" || n == "intptr_t" || n == "ptrdiff_t" || n == "int64_t" || n == "__int64_t" || n == "time_t" { return "i64"; }
    if n == "off_t" {
        if target == "windows" { return "i32"; }
        return "i64";
    }
    if n == "int8_t" || n == "__int8_t" { return "i8"; }
    if n == "uint8_t" || n == "__uint8_t" { return "u8"; }
    if n == "int16_t" || n == "__int16_t" { return "i16"; }
    if n == "uint16_t" || n == "__uint16_t" { return "u16"; }
    if n == "int32_t" || n == "__int32_t" { return "i32"; }
    if n == "uint32_t" || n == "__uint32_t" { return "u32"; }
    if n == "wchar_t" {
        if target == "windows" { return "u16"; }
        return "i32";
    }
    ok = false;
    ""
}

// csize is a C type's size on the target; its alignment is left in
// g.outAlign.
fn csize(ref Bindgen g, int t) : int {
    let kind = g.cm.tKind[t];
    let n = g.cm.tName[t];
    if kind == "prim" {
        if n == "char" || n == "signed char" || n == "unsigned char" || n == "bool" { return sz(ref g, 1, 1); }
        if n == "short" || n == "unsigned short" { return sz(ref g, 2, 2); }
        if n == "int" || n == "unsigned int" || n == "float" { return sz(ref g, 4, 4); }
        if n == "long" || n == "unsigned long" {
            if g.target == "windows" { return sz(ref g, 4, 4); }
            return sz(ref g, 8, 8);
        }
        if n == "long double" {
            if g.target == "windows" { return sz(ref g, 8, 8); }
            return sz(ref g, 16, 16);
        }
        if n == "__int128" { return sz(ref g, 16, 16); }
        return sz(ref g, 8, 8);
    }
    if kind == "ptr" || kind == "func" { return sz(ref g, 8, 8); }
    if kind == "array" {
        let s = csize(ref g, g.cm.tElem[t]);
        return s * g.cm.tN[t];
    }
    if kind == "enum" { return sz(ref g, 4, 4); }
    if kind == "typedef" {
        var sok = false;
        let ty = stdTypedefBi(n, g.target, ref sok);
        if sok {
            let bits = ty.sub(1, ty.len());
            if bits == "8" { return sz(ref g, 1, 1); }
            if bits == "16" { return sz(ref g, 2, 2); }
            if bits == "32" { return sz(ref g, 4, 4); }
            return sz(ref g, 8, 8);
        }
        let u = g.cm.typedefs.get(n);
        if u >= 0 { return csize(ref g, u); }
        return sz(ref g, 8, 8);
    }
    if kind == "struct" || kind == "union" || kind == "opaque-struct" || kind == "opaque-union" {
        if !g.cm.tDefined[t] && n != "" {
            let tt = g.cm.tags.get("{cimport.trimPrefix(kind, "opaque-")} {n}");
            if tt >= 0 && tt != t { return csize(ref g, tt); }
        }
        var off = 0;
        var maxA = 1;
        var maxS = 0;
        let isUnion = kind.endsWith("union");
        let fts = g.cm.tFTypes[t];
        for ft in fts {
            let s = csize(ref g, ft);
            let a = g.outAlign;
            if a > maxA { maxA = a; }
            if isUnion {
                if s > maxS { maxS = s; }
                continue;
            }
            off = (off + a - 1) / a * a + s;
        }
        if isUnion { off = maxS; }
        return sz(ref g, (off + maxA - 1) / maxA * maxA, maxA);
    }
    sz(ref g, 8, 8)
}

fn sz(ref Bindgen g, int s, int a) : int {
    g.outAlign = a;
    s
}

// cTypeText is a short C spelling of a type, for comments.
fn cTypeText(view cimport.CModule m, int t) : str {
    if t < 0 { return "?"; }
    let kind = m.tKind[t];
    if kind == "prim" { return "{m.tName[t]}"; }
    if kind == "ptr" { return "{cTypeText(m, m.tElem[t])}*"; }
    if kind == "array" { return "{cTypeText(m, m.tElem[t])}[{m.tN[t]}]"; }
    if kind == "func" {
        var ps = List<str>();
        for p in m.tParams[t] { ref ps.push(cTypeText(m, p)); }
        if m.tVariadic[t] { ref ps.push("..."); }
        return "{cTypeText(m, m.tRet[t])} (*)({joinStrs(ps, ", ")})";
    }
    if kind == "typedef" { return "{m.tName[t]}"; }
    "{cimport.trimPrefix(kind, "opaque-")} {m.tName[t]}"
}

// ---------------------------------------------------------------- the command line

fn bindgenUsage() : str {
    var b = StrBuf.new();
    ref b.write("usage: bic bindgen [flags] header.h\n");
    ref b.write("\n");
    ref b.write("Writes Bismuth declarations for a C header's functions, structs, enums and\n");
    ref b.write("constants (extern c fn, struct, type, const), to check in and import as\n");
    ref b.write("an ordinary module: building with them needs no C compiler. Generating\n");
    ref b.write("does: it runs the C preprocessor ($CC, else cc).\n");
    ref b.write("\n");
    ref b.write("The bindings are generated for Linux, Windows and macOS. When they are the\n");
    ref b.write("same on all three, they go to one file; when they differ (a header that\n");
    ref b.write("uses long, which is 4 bytes on Windows, or #ifdef _WIN32), each target gets\n");
    ref b.write("its own file beside -o's (gfx_linux.bi, gfx_windows.bi, gfx_darwin.bi),\n");
    ref b.write("which import gfx picks by target.\n");
    ref b.write("\n");
    ref b.write("flags:\n");
    ref b.write("  -o file      output file (default: stdout)\n");
    ref b.write("  --lib name   the library the functions come from, without prefix or\n");
    ref b.write("               extension (default: the header's name: gfx.h → \"gfx\", which\n");
    ref b.write("               links libgfx.so, gfx.dll or libgfx.dylib)\n");
    ref b.write("  --target os  generate for one target only: linux, windows or macos\n");
    ref b.write("  -I dir       add an include directory (repeatable)\n");
    ref b.write("  --cc path    the C compiler to preprocess with\n");
    b.str()
}

// parseTarget is cmd/bic's: it returns the target, or "" after printing
// the error.
fn parseTarget(view str s) : str {
    let l = s.toLower();
    if l == "" { return cimport.hostOS(); }
    if l == "linux" { return "linux"; }
    if l == "windows" || l == "win" { return "windows"; }
    if l == "macos" || l == "darwin" || l == "mac" { return "darwin"; }
    ""
}

fn targetName(view str t) : str {
    if t == "darwin" { return "macOS"; }
    if t == "windows" { return "Windows"; }
    "Linux"
}

// bindgenMain runs `bic bindgen args...` and returns the exit code.
fn bindgenMain(view List<str> args) : int {
    var out = "";
    var lib = "";
    var target = "";
    var cc = "";
    var incs = List<str>();
    var pos = List<str>();
    // flags may come before or after the header (Go's flag package: -x v,
    // -x=v, --x v; -- ends the flags)
    var i = 0;
    var flagsDone = false;
    while i < args.len() {
        let a = args[i];
        i += 1;
        if flagsDone || !a.startsWith("-") || a == "-" {
            ref pos.push(a);
            flagsDone = false;
            continue;
        }
        if a == "--" {
            flagsDone = true;
            continue;
        }
        var name = a.sub(1, a.len());
        if name.startsWith("-") { name = name.sub(1, name.len()); }
        var value = "";
        var hasValue = false;
        let eq = name.find("=");
        if eq != null {
            value = name.sub(eq + 1, name.len());
            name = name.sub(0, eq);
            hasValue = true;
        }
        if name == "h" || name == "help" {
            eprintRaw(bindgenUsage());
            return 2;
        }
        if name != "o" && name != "lib" && name != "target" && name != "cc" && name != "I" {
            eprint("flag provided but not defined: -{name}");
            eprintRaw(bindgenUsage());
            return 2;
        }
        if !hasValue {
            if i >= args.len() {
                eprint("flag needs an argument: -{name}");
                eprintRaw(bindgenUsage());
                return 2;
            }
            value = args[i];
            i += 1;
        }
        if name == "o" { out = value; }
        else if name == "lib" { lib = value; }
        else if name == "target" { target = value; }
        else if name == "cc" { cc = value; }
        else { ref incs.push(value); }
    }
    if pos.len() != 1 {
        eprintRaw(bindgenUsage());
        return 2;
    }
    let header = pos[0];
    var targets = List<str>();
    ref targets.push("linux");
    ref targets.push("windows");
    ref targets.push("darwin");
    if target != "" {
        let t = parseTarget(target);
        if t == "" {
            eprint("bic bindgen: unknown target {checker.quote(target)} (linux, windows or macos)");
            return 2;
        }
        targets = List<str>();
        ref targets.push(t);
    }
    var cmdline = "bic bindgen";
    if lib != "" { cmdline = "{cmdline} --lib {lib}"; }
    if target != "" { cmdline = "{cmdline} --target {target}"; }
    for inc in incs { cmdline = "{cmdline} -I {toSlash(inc)}"; }
    cmdline = "{cmdline} {toSlash(header)}";
    if out != "" { cmdline = "{cmdline} -o {toSlash(out)}"; }

    var texts = List<str>();
    var bodies = List<str>();
    var notes = List<str>();
    for t in targets {
        var o = newBindgenOptions();
        o.cc = cc;
        o.includes = incs;
        o.target = t;
        o.header = header;
        o.lib = lib;
        o.command = cmdline;
        var ns = List<str>();
        var err = "";
        let src = bindgen(o, ref ns, ref err);
        if err != "" {
            eprint("bic bindgen: {header} for {targetName(t)}: {err}");
            if targets.len() > 1 && !err.contains("C compiler") {
                eprint("  (--target picks one target, for headers that only preprocess for some)");
            }
            return 1;
        }
        ref texts.push(src);
        ref bodies.push(bindingBody(src));
        if notes.len() == 0 { notes = ns; }
    }
    var same = true;
    var k = 1;
    while k < targets.len() {
        if bodies[k] != bodies[0] { same = false; }
        k += 1;
    }
    for n in notes { eprint("bic bindgen: note: {n}"); }
    if same {
        var src = texts[0];
        if targets.len() > 1 {
            var o = newBindgenOptions();
            o.header = header;
            o.command = cmdline;
            src = "{bindgenHeader(o, lib, targets)}{bodies[0]}";
        }
        if out == "" {
            printRaw(src);
            return 0;
        }
        return writeOut(out, src);
    }
    if out == "" {
        eprint("bic bindgen: the bindings differ between targets; give -o so each target gets its own file, or pick one with --target");
        return 1;
    }
    let base = cimport.trimSuffix(out, ".bi");
    k = 0;
    while k < targets.len() {
        let rc = writeOut("{base}_{targets[k]}.bi", texts[k]);
        if rc != 0 { return rc; }
        k += 1;
    }
    eprint("bic bindgen: the declarations differ between targets, so each has its own file: {toSlash(base)}_\{linux,windows,darwin}.bi (import {cimport.pathBase(base)} picks the target's)");
    0
}

// bindingBody is the generated text after its header comment, which
// names the target.
fn bindingBody(view str src) : str {
    let i = src.find("\n\n");
    if i != null { return src.sub(i + 1, src.len()); }
    "{src}"
}

fn writeOut(view str path, view str src) : int {
    match fs.write(path, src) {
        Ok(x) => { return 0; },
        Err(e) => {
            eprint("bic bindgen: {e}");
            return 1;
        },
    }
}

// eprintRaw writes s to stderr as it is (fmt.Fprint: no newline added).
fn eprintRaw(view str s) unsafe {
    core.flushStdout();
    core.writeAll(2, s.cstr(), s.len());
}
