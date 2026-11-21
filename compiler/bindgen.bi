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
    for n in names {
        let body = g.cm.macroBody(n).trim();
        if body == "" { continue; } // include guards and flags
        if g.consts.has(n) || g.emitted.has(n) { continue; }
        var ok = false;
        let decl = macroConst(ref g, n, body, ref ok);
        if !ok {
            ref g.note("macro {n} = {body}: not a constant bindgen can translate; left out");
            continue;
        }
        ref g.sec("constants");
        ref g.b.write("{decl}\n");
        ref g.consts.put(n, 1);
    }
}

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

// spaceOps is strings.NewReplacer("<<", " << ", "|", " | ", "+", " + ",
// "*", " * ", "~", " ~ ", "-", " - ").Replace(b).
fn spaceOps(view str b) : str {
    var out = StrBuf.new();
    var i = 0;
    while i < b.len() {
        let c = b.byteAt(i);
        if c == 60 && i + 1 < b.len() && b.byteAt(i + 1) == 60 {
            ref out.write(" << ");
            i += 2;
            continue;
        }
        if c == 124 || c == 43 || c == 42 || c == 126 || c == 45 {
            ref out.writeByte(32);
            ref out.writeByte(c);
            ref out.writeByte(32);
        } else {
            ref out.writeByte(c);
        }
        i += 1;
    }
    out.str()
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
    // integer arithmetic on numbers and enum constants: (1 << 3)
    if !cimport.hasAnyByte(b, ".\"'") {
        let ts = cimport.fields(spaceOps(b));
        var ev = 0;
        if cimport.evalCExpr(g.cm, ts, ref ev) {
            ok = true;
            return "const {bn} = {ev};";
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
