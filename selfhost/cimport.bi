// cimport: C header imports (a port of cimport.go). `import c "h.h" as
// name` runs the C compiler's preprocessor on the header, parses the
// declarations and macros it gets back, and maps them to Bismuth types
// for the target; `bic bindgen` (bindgen.bi) reads headers the same way.
//
// Go's *CModule is an index into CState.mods. A module's ctypes are ids
// into its own t* lists (-1 is nil), its cDecls ids into its d* lists;
// a *CSym is an id into CState's s* lists. Go's maps are util.StrMaps,
// with the values that may be negative kept in side lists.

import checker;
import types;
import ccall;
import util;
import mir.ir;
import std.os;
import std.os.process;
import std.io.fs;

@cname("rmdir") extern c fn c_rmdir(*u8 path) : i32;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("opendir") extern c fn c_opendir(*u8 path) : *u8;
@cname("closedir") extern c fn c_closedir(*u8 d) : i32;

// CModule is a C header imported with `import c "h.h" as name`.
struct CModule {
    str alias;
    str header;
    str dir;
    List<str> links;            // libraries: bare names ("gfx") or files
    str lib;                    // the library its functions are imported from (the first link)
    str target;                 // target OS: linux, windows or darwin
    util.StrMap funcs;          // name -> decl
    util.StrMap vars;           // name -> decl
    util.StrMap typedefs;       // name -> ctype
    List<str> typedefNames;     // typedefs in the order the header declares them
    util.StrMap tags;           // "struct X", "union X", "enum X" -> ctype
    util.StrMap enums;          // name -> index in enumVals
    List<int> enumVals;
    util.StrMap macros;         // name -> index in macroBodies
    List<str> macroBodies;
    util.StrMap safe;
    // origin is the file each declaration came from, keyed "func f",
    // "var v", "typedef T", "struct S", "union U", "enum E" or "const C"
    // (an index in originFiles), and order lists those keys as the header
    // declares them.
    util.StrMap origin;
    List<str> originFiles;
    List<str> order;
    str cc;
    List<str> ccArgs;
    util.StrMap ctypes;         // Go's types: key -> CNamed type
    util.StrMap syms;           // name -> CSym
    util.StrMap probed;         // name -> index in probedT (-1 for nil)
    List<int> probedT;
    util.StrMap probedBytes;    // name -> index in probedData
    List<List<u8>> probedData;
    bool err;

    // ctypes
    List<str> tKind;            // prim, ptr, array, func, struct, union, enum, typedef, opaque-struct, opaque-union
    List<str> tName;
    List<int> tElem;
    List<int> tN;
    List<List<int>> tParams;
    List<List<str>> tPNames;    // parameter names, "" where the prototype has none
    List<bool> tVariadic;
    List<int> tRet;
    List<bool> tConst;
    List<List<str>> tFNames;    // fields
    List<List<int>> tFTypes;
    List<bool> tDefined;

    // declarations (cDecl)
    List<str> dName;
    List<int> dT;
    List<bool> dInline;         // defined in the header (static inline): no symbol to link
}

// CState is every C module of a program and the symbols resolved in them.
struct CState {
    List<CModule> mods;

    // CSym: a resolved member of a C module
    List<str> sName;
    List<str> sKind;            // "func", "const", "var", "macro"
    List<List<int>> sParams;
    List<List<bool>> sCStr;     // parameter accepts str (const char*)
    List<int> sRet;
    List<bool> sVariadic;
    List<bool> sSafe;
    List<int> sType;
    List<int> sConst;           // a constant (checker cv id), -1 for none
    List<bool> sHasConst;
    List<List<u8>> sBytes;      // the value of a probed macro (its in-memory representation)
    List<bool> sHasBytes;
    List<str> sLib;             // the library a function or variable is imported from
}

fn newCState() : CState {
    CState {
        mods: List<CModule>(),
        sName: List<str>(), sKind: List<str>(), sParams: List<List<int>>(), sCStr: List<List<bool>>(), sRet: List<int>(),
        sVariadic: List<bool>(), sSafe: List<bool>(), sType: List<int>(), sConst: List<int>(), sHasConst: List<bool>(),
        sBytes: List<List<u8>>(), sHasBytes: List<bool>(), sLib: List<str>(),
    }
}

fn newCModuleValue(str alias, str header, str dir, str target) : CModule {
    var cm = CModule {
        alias: alias, header: header, dir: dir, links: List<str>(), lib: "", target: target,
        funcs: util.StrMap.new(), vars: util.StrMap.new(), typedefs: util.StrMap.new(), typedefNames: List<str>(),
        tags: util.StrMap.new(), enums: util.StrMap.new(), enumVals: List<int>(), macros: util.StrMap.new(), macroBodies: List<str>(),
        safe: util.StrMap.new(), origin: util.StrMap.new(), originFiles: List<str>(), order: List<str>(), cc: "", ccArgs: List<str>(),
        ctypes: util.StrMap.new(), syms: util.StrMap.new(), probed: util.StrMap.new(), probedT: List<int>(),
        probedBytes: util.StrMap.new(), probedData: List<List<u8>>(), err: false,
        tKind: List<str>(), tName: List<str>(), tElem: List<int>(), tN: List<int>(), tParams: List<List<int>>(), tPNames: List<List<str>>(),
        tVariadic: List<bool>(), tRet: List<int>(), tConst: List<bool>(), tFNames: List<List<str>>(), tFTypes: List<List<int>>(),
        tDefined: List<bool>(),
        dName: List<str>(), dT: List<int>(), dInline: List<bool>(),
    };
    if cm.alias == "" { cm.alias = trimSuffix(pathBase(header), ".h"); }
    if cm.target == "" { cm.target = "linux"; }
    cm
}

// newCModule adds a module to st and returns its id.
fn newCModule(ref CState st, str alias, str header, str dir, str target) : int {
    let id = st.mods.len();
    ref st.mods.push(newCModuleValue(alias, header, dir, target));
    id
}

impl CModule {
    fn newT(ref self, str kind, str name) : int {
        let id = self.tKind.len();
        ref self.tKind.push(kind);
        ref self.tName.push(name);
        ref self.tElem.push(-1);
        ref self.tN.push(0);
        ref self.tParams.push(List<int>());
        ref self.tPNames.push(List<str>());
        ref self.tVariadic.push(false);
        ref self.tRet.push(-1);
        ref self.tConst.push(false);
        ref self.tFNames.push(List<str>());
        ref self.tFTypes.push(List<int>());
        ref self.tDefined.push(false);
        id
    }

    // copyT is Go's `cp := *t`.
    fn copyT(ref self, int t) : int {
        let id = ref self.newT(self.tKind[t], self.tName[t]);
        self.tElem[id] = self.tElem[t];
        self.tN[id] = self.tN[t];
        self.tParams[id] = self.tParams[t];
        self.tPNames[id] = self.tPNames[t];
        self.tVariadic[id] = self.tVariadic[t];
        self.tRet[id] = self.tRet[t];
        self.tConst[id] = self.tConst[t];
        self.tFNames[id] = self.tFNames[t];
        self.tFTypes[id] = self.tFTypes[t];
        self.tDefined[id] = self.tDefined[t];
        id
    }

    fn ptrTo(ref self, int e) : int {
        let id = ref self.newT("ptr", "");
        self.tElem[id] = e;
        id
    }

    fn newDecl(ref self, str name, int t, bool inline) : int {
        let id = self.dName.len();
        ref self.dName.push(name);
        ref self.dT.push(t);
        ref self.dInline.push(inline);
        id
    }

    fn setTypedef(ref self, str name, int t) {
        if !self.typedefs.has(name) { ref self.typedefNames.push(name); }
        ref self.typedefs.put(name, t);
    }

    fn setEnum(ref self, str name, int v) {
        let i = self.enums.get(name);
        if i >= 0 {
            self.enumVals[i] = v;
            return;
        }
        ref self.enums.put(name, self.enumVals.len());
        ref self.enumVals.push(v);
    }

    fn setMacro(ref self, str name, str body) {
        let i = self.macros.get(name);
        if i >= 0 {
            self.macroBodies[i] = body;
            return;
        }
        ref self.macros.put(name, self.macroBodies.len());
        ref self.macroBodies.push(body);
    }

    fn macroBody(view self, view str name) : str {
        let i = self.macros.get(name);
        if i < 0 { return ""; }
        self.macroBodies[i]
    }

    fn originOf(view self, view str key) : str {
        let i = self.origin.get(key);
        if i < 0 { return ""; }
        self.originFiles[i]
    }

    // record notes where a declaration came from and its place in the header.
    fn record(ref self, str key, str file) {
        let i = self.origin.get(key);
        if i >= 0 {
            self.originFiles[i] = file;
            return;
        }
        ref self.order.push(key);
        ref self.origin.put(key, self.originFiles.len());
        ref self.originFiles.push(file);
    }
}

// ---------------------------------------------------------------- the C compiler

fn ccPath(view checker.Checker c) : str {
    if c.cc != "" { return c.cc; }
    defaultCC()
}

// defaultCC is the C compiler `import c` and `bic bindgen` run: $CC, else cc.
fn defaultCC() : str {
    let p = os.env("CC") ?? "";
    if p != "" { return p; }
    "cc"
}

// hostOS is the OS this compiler runs on (Go's runtime.GOOS, folded to
// linux, windows or darwin).
fn hostOS() : str {
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

// cTargetFlags are the preprocessor flags that make a host C compiler read
// a header as the target's compiler would: its OS macros, and on Windows
// the LLP64 data model (long is 4 bytes). Building for the host needs none.
fn cTargetFlags(view str target) : List<str> {
    var fl = List<str>();
    if target == hostOS() { return fl; }
    let unset = ["__linux__", "__linux", "linux", "__gnu_linux__", "__unix__", "__unix", "unix", "__ELF__",
        "_WIN32", "_WIN64", "__MINGW32__", "__MINGW64__", "__APPLE__", "__MACH__", "__LP64__", "_LP64", "__SIZEOF_LONG__"];
    for u in unset { ref fl.push("-U{u}"); }
    if target == "windows" {
        ref fl.push("-D_WIN32=1");
        ref fl.push("-D_WIN64=1");
        ref fl.push("-D__SIZEOF_LONG__=4");
    } else if target == "darwin" {
        ref fl.push("-D__APPLE__=1");
        ref fl.push("-D__MACH__=1");
        ref fl.push("-D__LP64__=1");
        ref fl.push("-D_LP64=1");
        ref fl.push("-D__SIZEOF_LONG__=8");
    } else {
        for d in ["-D__linux__=1", "-D__linux=1", "-D__gnu_linux__=1", "-D__unix__=1", "-D__unix=1", "-D__ELF__=1", "-D__LP64__=1", "-D_LP64=1", "-D__SIZEOF_LONG__=8"] {
            ref fl.push(d);
        }
    }
    fl
}

// noCC is the error for a header import on a machine without a C compiler.
fn noCC(str cc, str header) : str {
    let mn = cModName(header);
    "import c {checker.quote(header)} needs a C compiler to read the header, and {checker.quote(cc)} was not found (set CC to use another).\n  To build without one, generate the bindings once and check them in:\n    bic bindgen {header} -o {mn}.bi\n  then replace this import with `import {mn};`"
}

fn cModName(str header) : str {
    let n = trimSuffix(pathBase(header), pathExt(header));
    var b = StrBuf.new();
    var i = 0;
    while i < n.len() {
        let r = int(n.byteAt(i));
        if r == 95 || (r >= 97 && r <= 122) || (r >= 48 && r <= 57) {
            ref b.writeByte(u8(r));
        } else if r >= 65 && r <= 90 {
            ref b.writeByte(u8(r + 32));
        }
        i += 1;
    }
    if b.len() == 0 { return "cbind"; }
    b.str()
}

fn importC(ref checker.Checker c, int imp, int m) : int {
    var dir = c.mDir[m];
    if dir == "" { dir = "."; }
    let header = c.tr.s[c.tr.a[imp]];
    let cm = newCModule(ref c.cst, c.tr.s2[imp], header, dir, c.targetOS());
    var i = 0;
    while i < c.tr.count(imp) {
        let l = c.tr.s[c.tr.kid(imp, i)];
        i += 1;
        var err = "";
        let lib = linkName(l, dir, c.cst.mods[cm].target, ref err);
        if err != "" {
            ref c.errf(imp, err);
            continue;
        }
        ref c.cst.mods[cm].links.push(lib);
    }
    if c.cst.mods[cm].links.len() > 0 { c.cst.mods[cm].lib = c.cst.mods[cm].links[0]; }
    for l in c.cst.mods[cm].links { ref c.links.push(l); }
    ref c.mCImports[m].push(cm);

    let cc = ccPath(c);
    let incs = c.includes;
    let target = c.cst.mods[cm].target;
    let err = readCHeader(ref c.cst.mods[cm], cc, incs, target);
    if err != "" {
        ref c.errf(imp, err);
        c.cst.mods[cm].err = true;
    }
    cm
}

// linkName checks a library named by `link "..."` or `@link("...")` for
// the target. A bare name ("gfx") is kept as is: the backend turns it into
// the target's file name (libgfx.so, gfx.dll, libgfx.dylib). A file name
// must be the target's kind of shared library; relative paths are taken
// from dir. A problem is left in err.
fn linkName(str l0, str dir, str target, ref str err) : str {
    let l = trimPrefix(l0, "-l");
    var ext = pathExt(l).toLower();
    if l.toLower().find(".so.") != null { ext = ".so"; }
    if ext == ".c" || ext == ".o" || ext == ".obj" || ext == ".a" || ext == ".lib" {
        err = "link {checker.quote(l)}: bic links shared libraries only (no static archives or object files); build it as a shared library and write link {checker.quote(libBase(l))}";
        return "";
    }
    if ext == ".so" || ext == ".dll" || ext == ".dylib" {
        var want = "";
        if target == "linux" { want = ".so"; } else if target == "windows" { want = ".dll"; } else if target == "darwin" { want = ".dylib"; }
        if ext != want {
            err = "link {checker.quote(l)} names a {osOfLibExt(ext)} library, but the target is {targetDisplay(target)}; write link {checker.quote(libBase(l))} to link {libFile(target, libBase(l))}";
            return "";
        }
        if !isAbs(l) && (hasByte(l, 47) || hasByte(l, 92)) { return pathJoin(dir, l); }
        if !isAbs(l) && fs.exists(pathJoin(dir, l)) { return pathJoin(dir, l); }
        return l;
    }
    l
}

// libBase is the platform-neutral name of a library file: libgfx.so,
// gfx.dll and libgfx.dylib are all "gfx".
fn libBase(view str l) : str {
    var b = pathBase(l);
    let so = b.find(".so");
    if so != null { b = b.sub(0, so); }
    b = trimSuffix(trimSuffix(b, pathExt(b)), ".");
    for e in [".dll", ".dylib", ".a", ".lib", ".o", ".c"] { b = trimSuffix(b, e); }
    if b.startsWith("lib") && b.len() > 3 { b = b.sub(3, b.len()); }
    b
}

// libFile is the file a bare library name stands for on the target.
fn libFile(view str target, str lib) : str { ir.libFile(target, lib) }

fn osOfLibExt(view str ext) : str {
    if ext == ".dll" { return "Windows"; }
    if ext == ".dylib" { return "macOS"; }
    "Linux"
}

fn targetDisplay(view str t) : str {
    if t == "windows" { return "Windows"; }
    if t == "darwin" { return "macOS"; }
    "Linux"
}

// readCHeader preprocesses m.header (found in m.dir) with the C compiler
// cc and parses its declarations and macros into m. It returns the error,
// or "".
fn readCHeader(ref CModule m, str cc0, view List<str> includes, str target) : str {
    var cc = cc0;
    if cc == "" { cc = defaultCC(); }
    if !lookPath(cc) { return noCC(cc, m.header); }
    let tmp = makeTempDir("bic-cimport");
    if tmp == "" { return "import c: cannot create a temporary directory"; }
    let src = pathJoin(tmp, "h.c");
    writeFile(src, "#include \"{m.header}\"\n");
    var args = List<str>();
    ref args.push("-E");
    ref args.push("-I{m.dir}");
    for inc in includes { ref args.push("-I{inc}"); }
    for f in cTargetFlags(target) { ref args.push(f); }
    var rest = List<str>();
    var i = 1;
    while i < args.len() {
        ref rest.push(args[i]);
        i += 1;
    }
    m.ccArgs = rest;
    m.cc = cc;
    var argv = List<str>();
    ref argv.push(cc);
    for a in args { ref argv.push(a); }
    ref argv.push(src);
    var out = "";
    if !runCombined(argv, ref out) {
        removeAll(tmp);
        return "import c {checker.quote(m.header)}: the C preprocessor failed:\n{out.trim()}";
    }
    var p = newCParser(out);
    parse(ref p, ref m);
    var margv = List<str>();
    ref margv.push(cc);
    ref margv.push("-E");
    ref margv.push("-dM");
    for a in rest { ref margv.push(a); }
    ref margv.push(src);
    var mout = "";
    if runOutput(margv, ref mout) {
        for line in mout.split("\n") {
            if !line.startsWith("#define ") { continue; }
            let r = line.sub(8, line.len());
            var sp = 0;
            while sp < r.len() && r.byteAt(sp) != 32 && r.byteAt(sp) != 40 { sp += 1; }
            if sp >= r.len() { continue; }
            if r.byteAt(sp) == 40 { continue; } // function-like macro
            let name = r.sub(0, sp);
            let body = r.sub(sp + 1, r.len()).trim();
            if name.startsWith("_") { continue; }
            ref m.setMacro(name, body);
        }
    }
    // @bi.safe markers in the header text
    match fs.readText(pathJoin(m.dir, m.header)) {
        Ok(text) => findSafeMarkers(text, ref m),
        Err(e) => {},
    }
    removeAll(tmp);
    ""
}

// findSafeMarkers is Go's regexp `@bi\.safe[^\n]*\n[^;(]*?\b([A-Za-z_]\w*)\s*\(`:
// the function a header declares after each @bi.safe line is safe.
fn findSafeMarkers(view str src, ref CModule m) {
    let n = src.len();
    var i = 0;
    while i < n {
        let at0 = src.find("@bi.safe", i);
        if at0 == null { return; }
        let at = at0;
        var nl = at + 8;
        while nl < n && src.byteAt(nl) != 10 { nl += 1; }
        if nl >= n { return; }
        let j = nl + 1;
        var matched = false;
        var p = j;
        while p <= n {
            if p < n && isIdentStart(int(src.byteAt(p))) && !isWord(int(src.byteAt(p - 1))) {
                var q = p + 1;
                while q < n && isWord(int(src.byteAt(q))) { q += 1; }
                var r = q;
                while r < n && isReSpace(int(src.byteAt(r))) { r += 1; }
                if r < n && src.byteAt(r) == 40 {
                    ref m.safe.put(src.sub(p, q), 1);
                    i = r + 1;
                    matched = true;
                    break;
                }
            }
            if p >= n || src.byteAt(p) == 59 || src.byteAt(p) == 40 { break; }
            p += 1;
        }
        if !matched { i = at + 1; }
    }
}

// ---------------------------------------------------------------- processes and files

// lookPath reports whether the program file can be found as exec.LookPath
// finds it: a path is checked as is, a bare name searched in PATH.
fn lookPath(view str file) : bool {
    if hasByte(file, 47) { return isExecutable(file); }
    let path = os.env("PATH") ?? "";
    for d0 in path.split(":") {
        var d = d0;
        if d == "" { d = "."; }
        let p = pathJoin(d, file);
        if isExecutable(p) { return isAbs(p); }
    }
    false
}

fn isExecutable(view str path) : bool unsafe {
    if c_access(path.cstr(), 1) != 0 { return false; }
    let d = c_opendir(path.cstr());
    if !mem.isNull(d) {
        c_closedir(d);
        return false;
    }
    true
}

// makeTempDir makes a new directory in the temporary directory and
// returns its path, or "".
fn makeTempDir(view str prefix) : str {
    var base = os.env("TMPDIR") ?? "";
    if base == "" { base = "/tmp"; }
    let pid = os.pid();
    var i = 0;
    while i < 10000 {
        let d = pathJoin(base, "{prefix}{pid}-{i}");
        match fs.makeDir(d) {
            Ok(x) => { return d; },
            Err(e) => {},
        }
        i += 1;
    }
    ""
}

fn removeAll(view str dir) {
    match fs.listDir(dir) {
        Ok(names) => {
            for n in names { removeFile(pathJoin(dir, n)); }
        },
        Err(e) => {},
    }
    rmdir(dir);
}

fn rmdir(view str dir) unsafe { c_rmdir(dir.cstr()); }

fn writeFile(view str path, view str text) {
    match fs.write(path, text) {
        Ok(x) => {},
        Err(e) => {},
    }
}

fn removeFile(view str path) {
    match fs.remove(path) {
        Ok(x) => {},
        Err(e) => {},
    }
}

// runCombined runs argv and leaves its stdout and stderr, interleaved as
// written, in out (Go's CombinedOutput); it reports whether the program
// ran and exited with 0.
fn runCombined(view List<str> argv, ref str out) : bool {
    var shArgv = List<str>();
    ref shArgv.push("sh");
    ref shArgv.push("-c");
    ref shArgv.push("exec \"$0\" \"$@\" 2>&1");
    for a in argv { ref shArgv.push(a); }
    match process.run(shArgv, { stdin: .discard }) {
        Ok(r) => {
            out = r.stdout;
            return r.status.success();
        },
        Err(e) => {
            out = "";
            return false;
        },
    }
}

// runOutput runs argv and leaves its stdout in out (Go's Output).
fn runOutput(view List<str> argv, ref str out) : bool {
    match process.run(argv, { stdin: .discard }) {
        Ok(r) => {
            out = r.stdout;
            return r.status.success();
        },
        Err(e) => {
            out = "";
            return false;
        },
    }
}

// ---------------------------------------------------------------- C tokenizer

struct CParser {
    List<str> s;
    List<bool> ident;
    List<str> file;             // the file a token came from, per the preprocessor's line markers
    int i;
    // results of specifiers and declarator
    bool outTypedef;
    str outName;
}

fn newCParser(view str src) : CParser {
    var p = CParser { s: List<str>(), ident: List<bool>(), file: List<str>(), i: 0, outTypedef: false, outName: "" };
    ctokenize(ref p, src);
    p
}

fn ctokenize(ref CParser p, view str src) {
    var file = "";
    let n = src.len();
    var i = 0;
    while i < n {
        let ch = int(src.byteAt(i));
        let nt = p.s.len();
        if nt > 0 && p.file[nt - 1] == "" { p.file[nt - 1] = file; }
        if ch == 32 || ch == 9 || ch == 10 || ch == 13 {
            i += 1;
        } else if ch == 35 {
            var j = i;
            while j < n && src.byteAt(j) != 10 { j += 1; }
            // line marker: # 12 "dir/gfx.h" 1
            let f = fields(src.sub(i + 1, j));
            if f.len() >= 2 && f[1].byteAt(0) == 34 {
                var ok = false;
                let u = unquote(f[1], ref ok);
                if ok { file = u; }
            }
            i = j;
        } else if ch == 47 && i + 1 < n && src.byteAt(i + 1) == 47 {
            while i < n && src.byteAt(i) != 10 { i += 1; }
        } else if ch == 47 && i + 1 < n && src.byteAt(i + 1) == 42 {
            let j = src.find("*/", i + 2);
            if j == null { i = n; } else { i = j + 2; }
        } else if isIdentStart(ch) {
            var j = i;
            while j < n && isWord(int(src.byteAt(j))) { j += 1; }
            addTok(ref p, src.sub(i, j), true);
            i = j;
        } else if ch >= 48 && ch <= 57 {
            var j = i;
            while j < n {
                let d = int(src.byteAt(j));
                if !(isHex(d) || d == 120 || d == 88 || d == 46 || d == 117 || d == 85 || d == 108 || d == 76) { break; }
                j += 1;
            }
            addTok(ref p, src.sub(i, j), false);
            i = j;
        } else if ch == 34 || ch == 39 {
            var j = i + 1;
            while j < n && int(src.byteAt(j)) != ch {
                if src.byteAt(j) == 92 { j += 1; }
                j += 1;
            }
            var e = j + 1;
            if e > n { e = n; }
            addTok(ref p, src.sub(i, e), false);
            i = j + 1;
        } else if ch == 46 && i + 2 < n && src.byteAt(i + 1) == 46 && src.byteAt(i + 2) == 46 {
            addTok(ref p, "...", false);
            i += 3;
        } else {
            addTok(ref p, src.sub(i, i + 1), false);
            i += 1;
        }
    }
    let nt = p.s.len();
    if nt > 0 && p.file[nt - 1] == "" { p.file[nt - 1] = file; }
}

fn addTok(ref CParser p, str s, bool ident) {
    ref p.s.push(s);
    ref p.ident.push(ident);
    ref p.file.push("");
}

// ---------------------------------------------------------------- C declaration parser

impl CParser {
    fn peek(view self) : str {
        if self.i < self.s.len() { return self.s[self.i]; }
        ""
    }

    fn next(ref self) : str {
        let s = self.peek();
        self.i += 1;
        s
    }

    fn eof(view self) : bool { self.i >= self.s.len() }

    fn isIdentAt(view self, int i) : bool { i < self.s.len() && self.ident[i] }

    // fileAt is the file token i came from.
    fn fileAt(view self, int i) : str {
        if i >= 0 && i < self.s.len() { return self.file[i]; }
        ""
    }

    fn skipBalanced(ref self, view str open, view str close) {
        var depth = 0;
        while !self.eof() {
            let s = ref self.next();
            if s == open {
                depth += 1;
            } else if s == close {
                depth -= 1;
                if depth == 0 { return; }
            }
        }
    }

    fn skipAttrs(ref self) {
        loop {
            let s = self.peek();
            if s == "__attribute__" || s == "__attribute" || s == "__declspec" || s == "__asm__" || s == "__asm" || s == "asm" ||
                s == "_Alignas" || s == "__alignas" || s == "alignas" {
                ref self.next();
                if self.peek() == "(" { ref self.skipBalanced("(", ")"); }
            } else if s == "__extension__" || s == "__restrict" || s == "__restrict__" || s == "restrict" || s == "volatile" ||
                s == "__volatile__" || s == "__inline" || s == "__inline__" || s == "inline" || s == "_Noreturn" || s == "__forceinline" ||
                s == "_Nonnull" || s == "_Nullable" || s == "__nonnull" || s == "_Thread_local" || s == "__thread" || s == "register" ||
                s == "auto" || s == "__cdecl" || s == "__stdcall" {
                ref self.next();
            } else {
                return;
            }
        }
    }

    fn skipToSemi(ref self) {
        var depth = 0;
        while !self.eof() {
            let s = ref self.next();
            if s == "\{" || s == "(" || s == "[" {
                depth += 1;
            } else if s == "}" || s == ")" || s == "]" {
                depth -= 1;
            } else if s == ";" {
                if depth <= 0 { return; }
            }
        }
    }
}

fn parse(ref CParser p, ref CModule m) {
    while !p.eof() {
        let start = p.i;
        externalDecl(ref p, ref m);
        if p.i == start { ref p.next(); }
    }
}

fn externalDecl(ref CParser p, ref CModule m) {
    if p.peek() == ";" {
        ref p.next();
        return;
    }
    if p.peek() == "_Static_assert" || p.peek() == "static_assert" {
        ref p.skipToSemi();
        return;
    }
    let declFile = p.fileAt(p.i);
    let base = specifiers(ref p, ref m);
    let isTypedef = p.outTypedef;
    if base < 0 {
        ref p.skipToSemi();
        return;
    }
    if p.peek() == ";" {
        ref p.next();
        return;
    }
    loop {
        let t = declarator(ref p, ref m, base);
        let name = p.outName;
        ref p.skipAttrs();
        if p.peek() == "\{" {
            // function definition (static inline): record prototype, skip body
            ref p.skipBalanced("\{", "}");
            if name != "" && m.tKind[t] == "func" && !isTypedef {
                ref m.funcs.put(name, ref m.newDecl(name, t, true));
                ref m.record("func {name}", declFile);
            }
            return;
        }
        if p.peek() == "=" {
            // initializer
            while !p.eof() && p.peek() != "," && p.peek() != ";" {
                if p.peek() == "\{" {
                    ref p.skipBalanced("\{", "}");
                    continue;
                }
                if p.peek() == "(" {
                    ref p.skipBalanced("(", ")");
                    continue;
                }
                ref p.next();
            }
        }
        if name != "" {
            if isTypedef {
                ref m.setTypedef(name, t);
                ref m.record("typedef {name}", declFile);
            } else if m.tKind[t] == "func" {
                let old = m.funcs.get(name);
                if old < 0 || !m.dInline[old] {
                    ref m.funcs.put(name, ref m.newDecl(name, t, false));
                }
                ref m.record("func {name}", declFile);
            } else {
                ref m.vars.put(name, ref m.newDecl(name, t, false));
                ref m.record("var {name}", declFile);
            }
        }
        if p.peek() == "," {
            ref p.next();
            continue;
        }
        break;
    }
    if p.peek() == ";" {
        ref p.next();
    } else {
        ref p.skipToSemi();
    }
}

fn isPrimWord(view str s) : bool {
    s == "void" || s == "char" || s == "short" || s == "int" || s == "long" || s == "float" || s == "double" || s == "signed" ||
        s == "unsigned" || s == "_Bool" || s == "bool" || s == "__int128" || s == "_Complex" || s == "__int64" || s == "__int32"
}

// specifiers parses declaration specifiers into a base type: it returns
// the type (-1 when they cannot be parsed) and leaves whether they say
// typedef in p.outTypedef.
fn specifiers(ref CParser p, ref CModule m) : int {
    var isTypedef = false;
    var words = List<str>();
    var base = -1;
    var isConst = false;
    while !p.eof() {
        ref p.skipAttrs();
        let s = p.peek();
        if s == "typedef" {
            isTypedef = true;
            ref p.next();
        } else if s == "extern" || s == "static" {
            ref p.next();
        } else if s == "const" || s == "__const" {
            isConst = true;
            ref p.next();
        } else if isPrimWord(s) {
            ref words.push(s);
            ref p.next();
        } else if s == "struct" || s == "union" || s == "enum" {
            base = tagType(ref p, ref m);
            if base < 0 {
                p.outTypedef = isTypedef;
                return -1;
            }
        } else if p.isIdentAt(p.i) && base < 0 && words.len() == 0 {
            if m.typedefs.has(s) {
                base = ref m.newT("typedef", s);
                ref p.next();
            } else if s == "__builtin_va_list" || s == "va_list" || s == "__gnuc_va_list" {
                base = ref m.newT("prim", "va_list");
                ref p.next();
            } else {
                // unknown type name
                p.outTypedef = isTypedef;
                return -1;
            }
        } else {
            break;
        }
    }
    p.outTypedef = isTypedef;
    if base < 0 {
        if words.len() == 0 { return -1; }
        base = ref m.newT("prim", canonPrim(words));
    }
    if isConst {
        base = ref m.copyT(base);
        m.tConst[base] = true;
    }
    base
}

fn countWord(view List<str> words, view str w) : int {
    var n = 0;
    for x in words {
        if x == w { n += 1; }
    }
    n
}

fn canonPrim(view List<str> words) : str {
    let unsigned = countWord(words, "unsigned") > 0;
    let long = countWord(words, "long");
    if countWord(words, "void") > 0 { return "void"; }
    if countWord(words, "_Bool") > 0 || countWord(words, "bool") > 0 { return "bool"; }
    if countWord(words, "float") > 0 { return "float"; }
    if countWord(words, "double") > 0 {
        if long > 0 { return "long double"; }
        return "double";
    }
    if countWord(words, "char") > 0 {
        if unsigned { return "unsigned char"; }
        if countWord(words, "signed") > 0 { return "signed char"; }
        return "char";
    }
    if countWord(words, "short") > 0 {
        if unsigned { return "unsigned short"; }
        return "short";
    }
    if long >= 2 || countWord(words, "__int64") > 0 {
        if unsigned { return "unsigned long long"; }
        return "long long";
    }
    if long == 1 {
        if unsigned { return "unsigned long"; }
        return "long";
    }
    if countWord(words, "__int128") > 0 { return "__int128"; }
    if unsigned { return "unsigned int"; }
    "int"
}

fn tagType(ref CParser p, ref CModule m) : int {
    let kw = ref p.next();
    ref p.skipAttrs();
    var name = "";
    if p.isIdentAt(p.i) { name = ref p.next(); }
    ref p.skipAttrs();
    let key = "{kw} {name}";
    var t = -1;
    if name != "" { t = m.tags.get(key); }
    if t < 0 {
        t = ref m.newT(kw, name);
        if name != "" { ref m.tags.put(key, t); }
    }
    if p.peek() != "\{" {
        if name != "" && !m.origin.has(key) { ref m.record(key, p.fileAt(p.i - 1)); }
        return t;
    }
    if name != "" { ref m.record(key, p.fileAt(p.i)); }
    ref p.next();
    m.tDefined[t] = true;
    if kw == "enum" {
        var val = 0;
        while !p.eof() && p.peek() != "}" {
            let en = ref p.next();
            ref p.skipAttrs();
            if p.peek() == "=" {
                ref p.next();
                var expr = List<str>();
                var depth = 0;
                while !p.eof() && !(depth == 0 && (p.peek() == "," || p.peek() == "}")) {
                    let s = ref p.next();
                    if s == "(" {
                        depth += 1;
                    } else if s == ")" {
                        depth -= 1;
                    }
                    ref expr.push(s);
                }
                var v = 0;
                if evalCExpr(m, expr, ref v) { val = v; }
            }
            ref m.setEnum(en, val);
            ref m.record("const {en}", p.fileAt(p.i - 1));
            val += 1;
            if p.peek() == "," { ref p.next(); }
        }
        ref p.next();
        return t;
    }
    while !p.eof() && p.peek() != "}" {
        let fb = specifiers(ref p, ref m);
        if fb < 0 {
            ref p.skipToSemi();
            m.tFNames[t] = List<str>();
            m.tFTypes[t] = List<int>();
            m.tKind[t] = "opaque-{kw}";
            continue;
        }
        loop {
            let ft = declarator(ref p, ref m, fb);
            let fname = p.outName;
            if p.peek() == ":" {
                // bit-field: not representable
                ref p.next();
                ref p.next();
                m.tKind[t] = "opaque-{kw}";
            }
            ref p.skipAttrs();
            if fname != "" {
                ref m.tFNames[t].push(fname);
                ref m.tFTypes[t].push(ft);
            } else if m.tKind[ft] == "struct" || m.tKind[ft] == "union" {
                // anonymous member: flatten its fields
                let fns = m.tFNames[ft];
                let fts = m.tFTypes[ft];
                var k = 0;
                while k < fns.len() {
                    ref m.tFNames[t].push(fns[k]);
                    ref m.tFTypes[t].push(fts[k]);
                    k += 1;
                }
            }
            if p.peek() == "," {
                ref p.next();
                continue;
            }
            break;
        }
        if p.peek() == ";" { ref p.next(); }
    }
    ref p.next();
    t
}

// evalCExpr evaluates the simple constant expressions headers use: N,
// -N, (N), A << B, an enum constant.
fn evalCExpr(view CModule m, view List<str> ts, ref int out) : bool {
    var vals = List<int>();
    var ops = List<str>();
    for tok in ts {
        // Go joins the tokens with spaces and splits around parentheses
        for f in splitParens(tok) {
            var v = 0;
            if parseCInt(f, ref v) {
                ref vals.push(v);
            } else if m.enums.has(f) {
                ref vals.push(m.enumVals[m.enums.get(f)]);
            } else if f == "-" && vals.len() == ops.len() {
                ref ops.push("neg");
            } else if f == "<<" || f == "|" || f == "+" || f == "-" || f == "*" || f == "~" {
                ref ops.push(f);
            } else {
                return false;
            }
        }
    }
    if vals.len() == 0 { return false; }
    if ops.len() == 0 {
        out = vals[0];
        return true;
    }
    if ops.len() == 1 && ops[0] == "neg" && vals.len() == 1 {
        out = -vals[0];
        return true;
    }
    if ops.len() == 1 && ops[0] == "~" && vals.len() == 1 {
        out = ~vals[0];
        return true;
    }
    if ops.len() == 1 && vals.len() == 2 {
        let a = vals[0];
        let b = vals[1];
        let op = ops[0];
        if op == "<<" {
            if b < 0 || b >= 64 { out = 0; } else { out = a << b; }
            return true;
        }
        if op == "|" {
            out = a | b;
            return true;
        }
        if op == "+" {
            out = a + b;
            return true;
        }
        if op == "-" {
            out = a - b;
            return true;
        }
        if op == "*" {
            out = a * b;
            return true;
        }
    }
    false
}

// splitParens splits s at whitespace and parentheses, dropping both.
fn splitParens(view str s) : List<str> {
    var out = List<str>();
    var i = 0;
    let n = s.len();
    while i < n {
        let c = int(s.byteAt(i));
        if c == 40 || c == 41 || isGoSpace(c) {
            i += 1;
            continue;
        }
        var j = i;
        while j < n {
            let d = int(s.byteAt(j));
            if d == 40 || d == 41 || isGoSpace(d) { break; }
            j += 1;
        }
        ref out.push(s.sub(i, j));
        i = j;
    }
    out
}

fn parseCInt(view str s0, ref int out) : bool {
    let s = trimRightSet(s0, "uUlL");
    if parseGoInt(s, true, ref out) { return true; }
    parseGoInt(s, false, ref out)
}

// declarator parses pointers, a name and suffixes: it returns the type
// and leaves the name in p.outName.
fn declarator(ref CParser p, ref CModule m, int base) : int {
    ref p.skipAttrs();
    var t = base;
    while p.peek() == "*" {
        ref p.next();
        t = ref m.ptrTo(t);
        while p.peek() == "const" || p.peek() == "__const" || p.peek() == "volatile" || p.peek() == "restrict" || p.peek() == "__restrict" ||
            p.peek() == "_Nonnull" || p.peek() == "_Nullable" {
            if p.peek() == "const" { m.tConst[t] = true; }
            ref p.next();
        }
        ref p.skipAttrs();
    }
    var name = "";
    var ptrs = -1;
    if p.peek() == "(" && p.i + 1 < p.s.len() && (p.s[p.i + 1] == "*" || p.s[p.i + 1] == "^") {
        // function pointer or grouped declarator: ( *name ) suffixes
        ref p.next();
        ptrs = 0;
        while p.peek() == "*" || p.peek() == "^" {
            ref p.next();
            ptrs += 1;
            ref p.skipAttrs();
        }
        ref p.skipAttrs();
        if p.isIdentAt(p.i) { name = ref p.next(); }
        while p.peek() == "[" { ref p.skipBalanced("[", "]"); }
        if p.peek() == ")" { ref p.next(); }
    } else if p.isIdentAt(p.i) && !isPrimWord(p.peek()) {
        name = ref p.next();
    }
    ref p.skipAttrs();
    // suffixes
    t = suffixes(ref p, ref m, t);
    var k = 0;
    while k < ptrs {
        t = ref m.ptrTo(t);
        k += 1;
    }
    p.outName = name;
    t
}

fn suffixes(ref CParser p, ref CModule m, int t) : int {
    if p.peek() == "[" {
        ref p.next();
        var expr = List<str>();
        while !p.eof() && p.peek() != "]" { ref expr.push(ref p.next()); }
        ref p.next();
        var n = 0;
        if !evalCExpr(m, expr, ref n) { n = 0; }
        let inner = suffixes(ref p, ref m, t);
        let a = ref m.newT("array", "");
        m.tElem[a] = inner;
        m.tN[a] = n;
        return a;
    }
    if p.peek() == "(" {
        ref p.next();
        let ft = ref m.newT("func", "");
        m.tRet[ft] = t;
        while !p.eof() && p.peek() != ")" {
            if p.peek() == "..." {
                ref p.next();
                m.tVariadic[ft] = true;
                continue;
            }
            let pb = specifiers(ref p, ref m);
            if pb < 0 {
                // unparseable parameter: skip to , or )
                var depth = 0;
                while !p.eof() {
                    if p.peek() == "(" {
                        depth += 1;
                    } else if p.peek() == ")" {
                        if depth == 0 { break; }
                        depth -= 1;
                    } else if p.peek() == "," && depth == 0 {
                        break;
                    }
                    ref p.next();
                }
                ref m.tParams[ft].push(ref m.newT("prim", "?"));
                ref m.tPNames[ft].push("");
            } else {
                var pt = declarator(ref p, ref m, pb);
                let pn = p.outName;
                if m.tKind[pt] == "array" { pt = ref m.ptrTo(m.tElem[pt]); }
                if !(m.tKind[pt] == "prim" && m.tName[pt] == "void" && m.tParams[ft].len() == 0 && p.peek() == ")") {
                    ref m.tParams[ft].push(pt);
                    ref m.tPNames[ft].push(pn);
                }
            }
            if p.peek() == "," { ref p.next(); }
        }
        ref p.next();
        ref p.skipAttrs();
        return ft;
    }
    t
}

// ---------------------------------------------------------------- mapping C types to Bismuth

fn mapCType(ref checker.Checker c, int cm, int t, int depth) : int {
    if t < 0 || depth > 20 { return types.K_VOID; }
    let kind = c.cst.mods[cm].tKind[t];
    let target = c.cst.mods[cm].target;
    if kind == "prim" {
        let n = c.cst.mods[cm].tName[t];
        if n == "void" { return types.K_VOID; }
        if n == "bool" { return types.K_BOOL; }
        if n == "char" || n == "signed char" { return types.K_I8; }
        if n == "unsigned char" { return types.K_U8; }
        if n == "short" { return types.K_I16; }
        if n == "unsigned short" { return types.K_U16; }
        if n == "int" { return types.K_I32; }
        if n == "unsigned int" { return types.K_U32; }
        if n == "long" {
            if target == "windows" { return types.K_I32; } // LLP64: long is 4 bytes
            return types.K_I64;
        }
        if n == "unsigned long" {
            if target == "windows" { return types.K_U32; }
            return types.K_U64;
        }
        if n == "long long" { return types.K_I64; }
        if n == "unsigned long long" { return types.K_U64; }
        if n == "float" { return types.K_F32; }
        if n == "double" { return types.K_F64; }
        return ref c.ty.mkPtr(types.K_VOID);
    }
    if kind == "ptr" {
        let el = c.cst.mods[cm].tElem[t];
        if c.cst.mods[cm].tKind[el] == "func" { return ref c.ty.mkPtr(types.K_VOID); }
        let e = mapCType(ref c, cm, el, depth + 1);
        return ref c.ty.mkPtr(e);
    }
    if kind == "array" {
        let e = mapCType(ref c, cm, c.cst.mods[cm].tElem[t], depth + 1);
        return ref c.ty.mkArray(c.cst.mods[cm].tN[t], e);
    }
    if kind == "typedef" { return mapTypedef(ref c, cm, c.cst.mods[cm].tName[t], depth); }
    if kind == "struct" || kind == "union" || kind == "opaque-struct" || kind == "opaque-union" {
        let tn = c.cst.mods[cm].tName[t];
        let key = "{kind} {tn}";
        let have = c.cst.mods[cm].ctypes.get(key);
        if have >= 0 { return have; }
        if tn == "" { return ref c.ty.mkPtr(types.K_VOID); }
        var nk = kind;
        if !c.cst.mods[cm].tDefined[t] || kind.startsWith("opaque") { nk = "opaque"; }
        let nt = newCNamed(ref c, cm, tn, nk, -1);
        ref c.cst.mods[cm].ctypes.put(key, nt);
        addCFields(ref c, cm, nt, t, depth);
        return nt;
    }
    if kind == "enum" { return types.K_I32; }
    ref c.ty.mkPtr(types.K_VOID)
}

// mapTypedef maps the C type named name (Go's mapCType of a typedef ctype).
fn mapTypedef(ref checker.Checker c, int cm, str name, int depth) : int {
    if depth > 20 { return types.K_VOID; }
    let target = c.cst.mods[cm].target;
    if name == "size_t" || name == "uintptr_t" || name == "uint64_t" || name == "__uint64_t" { return types.K_U64; }
    if name == "ssize_t" || name == "intptr_t" || name == "ptrdiff_t" || name == "int64_t" || name == "__int64_t" || name == "time_t" { return types.K_I64; }
    if name == "off_t" {
        if target == "windows" { return types.K_I32; }
        return types.K_I64;
    }
    if name == "int8_t" || name == "__int8_t" { return types.K_I8; }
    if name == "uint8_t" || name == "__uint8_t" { return types.K_U8; }
    if name == "int16_t" || name == "__int16_t" { return types.K_I16; }
    if name == "uint16_t" || name == "__uint16_t" { return types.K_U16; }
    if name == "int32_t" || name == "__int32_t" { return types.K_I32; }
    if name == "uint32_t" || name == "__uint32_t" { return types.K_U32; }
    if name == "wchar_t" {
        if target == "windows" { return types.K_U16; }
        return types.K_I32;
    }
    let have = c.cst.mods[cm].ctypes.get(name);
    if have >= 0 { return have; }
    let under = c.cst.mods[cm].typedefs.get(name);
    if under < 0 { return ref c.ty.mkPtr(types.K_VOID); }
    let uk = c.cst.mods[cm].tKind[under];
    if uk == "struct" || uk == "union" || uk == "opaque-struct" || uk == "opaque-union" {
        var nk = trimPrefix(uk, "opaque-");
        if uk.startsWith("opaque") || !c.cst.mods[cm].tDefined[under] { nk = "opaque"; }
        let nt = newCNamed(ref c, cm, name, nk, -1);
        ref c.cst.mods[cm].ctypes.put(name, nt);
        addCFields(ref c, cm, nt, under, depth);
        return nt;
    }
    if uk == "enum" {
        let nt = newCNamed(ref c, cm, name, "enum", types.K_I32);
        ref c.cst.mods[cm].ctypes.put(name, nt);
        return nt;
    }
    if uk == "func" { return ref c.ty.mkPtr(types.K_VOID); }
    mapCType(ref c, cm, under, depth + 1)
}

fn newCNamed(ref checker.Checker c, int cm, str name, str kind, int under) : int {
    let nt = ref c.ty.newRanged(types.T_CNAMED, name, under, cm, -1);
    c.ty.rCKind[c.ty.info[nt]] = kind;
    c.ty.rQual[c.ty.info[nt]] = "{c.cst.mods[cm].alias}.{name}";
    nt
}

fn addCFields(ref checker.Checker c, int cm, int nt, int t, int depth) {
    let n = c.cst.mods[cm].tFNames[t].len();
    var i = 0;
    while i < n {
        let fname = c.cst.mods[cm].tFNames[t][i];
        let ft = mapCType(ref c, cm, c.cst.mods[cm].tFTypes[t][i], depth + 1);
        let f = ref c.ty.newField(fname, ft, nt);
        ref c.ty.rFields[c.ty.info[nt]].push(f);
        i += 1;
    }
}

fn isCStrType(view CModule m, int t) : bool {
    if t < 0 || m.tKind[t] != "ptr" { return false; }
    let e = m.tElem[t];
    m.tKind[e] == "prim" && m.tName[e] == "char" && m.tConst[e]
}

// cType resolves rl.Color as a type (-1 when the header has none).
fn cType(ref checker.Checker c, int cm, str name, int p) : int {
    if c.cst.mods[cm].typedefs.has(name) { return mapTypedef(ref c, cm, name, 0); }
    var t = c.cst.mods[cm].tags.get("struct {name}");
    if t >= 0 { return mapCType(ref c, cm, t, 0); }
    t = c.cst.mods[cm].tags.get("union {name}");
    if t >= 0 { return mapCType(ref c, cm, t, 0); }
    if !c.cst.mods[cm].err { ref c.errf(p, "C header {c.cst.mods[cm].header} has no type {name}"); }
    -1
}

fn newSym(ref CState st, str name, str kind) : int {
    let id = st.sName.len();
    ref st.sName.push(name);
    ref st.sKind.push(kind);
    ref st.sParams.push(List<int>());
    ref st.sCStr.push(List<bool>());
    ref st.sRet.push(-1);
    ref st.sVariadic.push(false);
    ref st.sSafe.push(false);
    ref st.sType.push(-1);
    ref st.sConst.push(-1);
    ref st.sHasConst.push(false);
    ref st.sBytes.push(List<u8>());
    ref st.sHasBytes.push(false);
    ref st.sLib.push("");
    id
}

fn cSym(ref checker.Checker c, int cm, str name, int p) : int {
    let have = c.cst.mods[cm].syms.get(name);
    if have >= 0 { return have; }
    var s = -1;
    let fd = c.cst.mods[cm].funcs.get(name);
    let ei = c.cst.mods[cm].enums.get(name);
    let vd = c.cst.mods[cm].vars.get(name);
    let mi = c.cst.mods[cm].macros.get(name);
    if fd >= 0 {
        let ft = c.cst.mods[cm].dT[fd];
        let ret = mapCType(ref c, cm, c.cst.mods[cm].tRet[ft], 0);
        s = newSym(ref c.cst, name, "func");
        c.cst.sRet[s] = ret;
        c.cst.sVariadic[s] = c.cst.mods[cm].tVariadic[ft];
        c.cst.sSafe[s] = c.cst.mods[cm].safe.has(name);
        c.cst.sLib[s] = c.cst.mods[cm].lib;
        let ps = c.cst.mods[cm].tParams[ft];
        for pt in ps {
            let mt = mapCType(ref c, cm, pt, 0);
            ref c.cst.sParams[s].push(mt);
            ref c.cst.sCStr[s].push(isCStrType(c.cst.mods[cm], pt));
        }
    } else if ei >= 0 {
        s = newSym(ref c.cst, name, "const");
        c.cst.sType[s] = types.K_I32;
        c.cst.sConst[s] = ref c.constInt(c.cst.mods[cm].enumVals[ei], false);
        c.cst.sHasConst[s] = true;
    } else if vd >= 0 {
        let vt = mapCType(ref c, cm, c.cst.mods[cm].dT[vd], 0);
        s = newSym(ref c.cst, name, "var");
        c.cst.sType[s] = vt;
        c.cst.sLib[s] = c.cst.mods[cm].lib;
    } else if mi >= 0 {
        s = macroSym(ref c, cm, name, c.cst.mods[cm].macroBodies[mi], p);
    }
    if s >= 0 { ref c.cst.mods[cm].syms.put(name, s); }
    s
}

fn constSym(ref checker.Checker c, str name, int t, int cv) : int {
    let s = newSym(ref c.cst, name, "const");
    c.cst.sType[s] = t;
    c.cst.sConst[s] = cv;
    c.cst.sHasConst[s] = true;
    s
}

fn macroSym(ref checker.Checker c, int cm, str name, str body, int p) : int {
    var b = body.trim();
    while b.len() >= 2 && b.startsWith("(") && b.endsWith(")") && countByte(b, 40) == 1 { b = b.sub(1, b.len() - 1).trim(); }
    var v = 0;
    let ok = parseCInt(b, ref v);
    if ok && !hasAnyByte(b, ".eE") || (ok && b.startsWith("0x")) {
        var t = types.K_I32;
        if hasAnyByte(b, "lL") || v > 2147483647 || v < -2147483648 { t = types.K_I64; }
        if hasAnyByte(b, "uU") {
            t = types.K_U32;
            if hasAnyByte(b, "lL") { t = types.K_U64; }
        }
        return constSym(ref c, name, t, ref c.constInt(v, false));
    }
    if b.startsWith("-") {
        var nv = 0;
        if parseCInt(b.sub(1, b.len()).trim(), ref nv) { return constSym(ref c, name, types.K_I32, ref c.constInt(-nv, false)); }
    }
    let fb = trimRightSet(b, "fF");
    var f64 fv = 0.0;
    if parseGoFloat(fb, ref fv) {
        var t = types.K_F64;
        if b.endsWith("f") || b.endsWith("F") { t = types.K_F32; }
        return constSym(ref c, name, t, ref c.constFloat(fv));
    }
    if b.startsWith("\"") && b.endsWith("\"") {
        var uok = false;
        let s = unquote(b, ref uok);
        if uok { return constSym(ref c, name, types.K_STR, ref c.constStr(s)); }
    }
    // otherwise ask the C compiler for the expression's type
    let t = probeMacro(ref c, cm, name, p);
    if t < 0 { return -1; }
    let s = newSym(ref c.cst, name, "macro");
    c.cst.sType[s] = t;
    let bi = c.cst.mods[cm].probedBytes.get(name);
    if bi >= 0 {
        c.cst.sBytes[s] = c.cst.mods[cm].probedData[bi];
        c.cst.sHasBytes[s] = true;
    }
    s
}

fn setProbed(ref checker.Checker c, int cm, str name, int t) {
    let i = c.cst.mods[cm].probed.get(name);
    if i >= 0 {
        c.cst.mods[cm].probedT[i] = t;
        return;
    }
    ref c.cst.mods[cm].probed.put(name, c.cst.mods[cm].probedT.len());
    ref c.cst.mods[cm].probedT.push(t);
}

fn probeMacro(ref checker.Checker c, int cm, str name, int p) : int {
    let pi = c.cst.mods[cm].probed.get(name);
    if pi >= 0 { return c.cst.mods[cm].probedT[pi]; }
    var cases = List<str>();
    var tys = List<int>();
    let pv = ref c.ty.mkPtr(types.K_I8);
    let List<str> cnames = ["int", "unsigned int", "long", "unsigned long", "long long", "unsigned long long", "float", "double", "char*", "const char*", "_Bool"];
    let List<int> ctys = [types.K_I32, types.K_U32, types.K_I64, types.K_U64, types.K_I64, types.K_U64, types.K_F32, types.K_F64, pv, pv, types.K_BOOL];
    var k = 0;
    while k < cnames.len() {
        ref cases.push("{cnames[k]}: {tys.len()}");
        ref tys.push(ctys[k]);
        k += 1;
    }
    // Go walks its typedef map in no particular order; this is header order
    let tdn = c.cst.mods[cm].typedefNames;
    for tn in tdn {
        let under = c.cst.mods[cm].typedefs.get(tn);
        let uk = c.cst.mods[cm].tKind[under];
        if uk == "struct" || uk == "union" {
            let t = mapTypedef(ref c, cm, tn, 0);
            if t >= 0 {
                ref cases.push("{tn}: {tys.len()}");
                ref tys.push(t);
            }
        }
    }
    let tmp = makeTempDir("bic-probe");
    if tmp == "" { return -1; }
    var cs = StrBuf.new();
    var k2 = 0;
    while k2 < cases.len() {
        if k2 > 0 { ref cs.write(", "); }
        ref cs.write(cases[k2]);
        k2 += 1;
    }
    let header = c.cst.mods[cm].header;
    let src = "#include \"{header}\"\n#include <stdio.h>\nint main(void)\{ printf(\"%d \", _Generic(({name}), {cs.str()}, default: -1)); __typeof__(({name})) v_ = ({name}); unsigned char* p_ = (unsigned char*)&v_; for (unsigned i = 0; i < sizeof v_; i++) printf(\"%02x\", p_[i]); return 0; }\n";
    let sp = pathJoin(tmp, "p.c");
    writeFile(sp, src);
    let exe = pathJoin(tmp, "p");
    var argv = List<str>();
    ref argv.push(ccPath(c));
    ref argv.push("-w");
    ref argv.push("-I{c.cst.mods[cm].dir}");
    ref argv.push(sp);
    ref argv.push("-o");
    ref argv.push(exe);
    var out = "";
    if !runCombined(argv, ref out) {
        ref c.errf(p, "cannot determine the type of C macro {name}: {firstLine(out)}");
        setProbed(ref c, cm, name, -1);
        removeAll(tmp);
        return -1;
    }
    var rargv = List<str>();
    ref rargv.push(exe);
    var rout = "";
    let ran = runOutput(rargv, ref rout);
    removeAll(tmp);
    if !ran { return -1; }
    let fs2 = fields(rout);
    var idx = -1;
    if fs2.len() > 0 { idx = atoi(fs2[0]); }
    if idx < 0 || idx >= tys.len() {
        ref c.errf(p, "C macro {name} has a type Bismuth cannot represent");
        setProbed(ref c, cm, name, -1);
        return -1;
    }
    if fs2.len() > 1 {
        var bs = List<u8>();
        let hx = fs2[1];
        var i = 0;
        while i + 1 < hx.len() {
            let hi = hexVal(int(hx.byteAt(i)));
            let lo = hexVal(int(hx.byteAt(i + 1)));
            if hi < 0 || lo < 0 { ref bs.push(0); } else { ref bs.push(u8(hi * 16 + lo)); }
            i += 2;
        }
        let bi = c.cst.mods[cm].probedBytes.get(name);
        if bi >= 0 {
            c.cst.mods[cm].probedData[bi] = bs;
        } else {
            ref c.cst.mods[cm].probedBytes.put(name, c.cst.mods[cm].probedData.len());
            ref c.cst.mods[cm].probedData.push(bs);
        }
    }
    setProbed(ref c, cm, name, tys[idx]);
    tys[idx]
}

fn firstLine(view str s0) : str {
    let s = s0.trim();
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 10 { return s.sub(0, i); }
        i += 1;
    }
    s
}

// cMember resolves rl.NAME used as a value.
fn cMember(ref checker.Checker c, int m, int cm, int want) : int {
    let name = c.tr.s[m];
    let s = cSym(ref c, cm, name, m);
    if s < 0 {
        let t = cType(ref c, cm, name, m);
        if t >= 0 { return ref c.ty.mkTypeVal(t); }
        return types.K_VOID;
    }
    c.nKind[m] = checker.MK_CMEMBER;
    c.nRef3[m] = s;
    if c.cst.sKind[s] == "func" {
        ref c.errf(m, "C function {name} must be called");
        return types.K_VOID;
    }
    c.cst.sType[s]
}

// cCall checks a call of a C function.
fn cCall(ref checker.Checker c, int call, int m, int cm) : int {
    let name = c.tr.s[m];
    let s = cSym(ref c, cm, name, m);
    if s < 0 || c.cst.sKind[s] != "func" {
        if s < 0 {
            let t = cType(ref c, cm, name, m);
            if t >= 0 {
                // C struct "constructor" rl.Color(...) is not supported; use literals
                ref c.errf(m, "use a struct literal for C type {name}: {c.cst.mods[cm].alias}.{name} \{ field: value }");
            }
        } else {
            ref c.errf(m, "{c.cst.mods[cm].alias}.{name} is not a function");
        }
        ccall.checkArgsLoose(ref c, call);
        return types.K_VOID;
    }
    c.nKind[m] = checker.MK_CMEMBER;
    c.nRef3[m] = s;
    c.nKind[call] = checker.CK_C;
    c.nRef3[call] = s;
    var si = ccall.newSig();
    si.variadic = c.cst.sVariadic[s];
    si.ret = c.cst.sRet[s];
    var needsUnsafe = false;
    let ps = c.cst.sParams[s];
    var i = 0;
    while i < ps.len() {
        var pt = ps[i];
        if c.cst.sCStr[s][i] {
            pt = types.K_STR; // const char* accepts str
        } else if c.ty.kind[pt] == types.T_PTR {
            needsUnsafe = true;
        }
        ref si.ptypes.push(0);
        ref si.ptypes.push(pt);
        ref si.names.push("");
        ref si.defaults.push(-1);
        i += 1;
    }
    if c.ty.kind[c.cst.sRet[s]] == types.T_PTR { needsUnsafe = true; }
    if needsUnsafe && !c.cst.sSafe[s] && c.unsafeN == 0 {
        ref c.errf(call, "C function {name} takes or returns raw pointers; call it inside unsafe \{ } (or mark it @bi.safe in the header)");
    }
    let inf = ref c.newEnv();
    ccall.bindArgs(ref c, call, si, inf);
    c.cst.sRet[s]
}

fn cModString(view checker.Checker c, int cm) : str { "C module {c.cst.mods[cm].alias}" }

fn cNamedString(view checker.Checker c, int t) : str { "{c.cst.mods[c.ty.rMod[c.ty.info[t]]].alias}.{c.ty.name[t]}" }

// cNamedSize: the checker does not know a C type's layout (Go's
// sizeAlign is not ok for it); the lowering computes it.
fn cNamedSize(ref checker.Checker c, int t) : int { -1 }

fn cSymConst(ref checker.Checker c, int cs) : int {
    if c.cst.sHasConst[cs] { return c.cst.sConst[cs]; }
    -1
}

// ---------------------------------------------------------------- strings and paths

fn trimPrefix(view str s, view str p) : str {
    if s.startsWith(p) { return s.sub(p.len(), s.len()); }
    s
}

fn trimSuffix(view str s, view str x) : str {
    if x.len() > 0 && s.endsWith(x) { return s.sub(0, s.len() - x.len()); }
    s
}

fn hasByte(view str s, int b) : bool {
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == b { return true; }
        i += 1;
    }
    false
}

fn countByte(view str s, int b) : int {
    var n = 0;
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == b { n += 1; }
        i += 1;
    }
    n
}

fn hasAnyByte(view str s, view str set) : bool {
    var i = 0;
    while i < set.len() {
        if hasByte(s, int(set.byteAt(i))) { return true; }
        i += 1;
    }
    false
}

// trimRightSet is strings.TrimRight(s, set).
fn trimRightSet(view str s, view str set) : str {
    var e = s.len();
    while e > 0 && hasByte(set, int(s.byteAt(e - 1))) { e -= 1; }
    s.sub(0, e)
}

fn isIdentStart(int c) : bool { c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) }
fn isWord(int c) : bool { isIdentStart(c) || (c >= 48 && c <= 57) }
fn isHex(int c) : bool { (c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }
// isReSpace is RE2's \s.
fn isReSpace(int c) : bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
// isGoSpace is the ASCII part of unicode.IsSpace (strings.Fields, TrimSpace).
fn isGoSpace(int c) : bool { c == 32 || (c >= 9 && c <= 13) }

fn hexVal(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}

// fields is strings.Fields.
fn fields(view str s) : List<str> {
    var out = List<str>();
    var i = 0;
    let n = s.len();
    while i < n {
        while i < n && isGoSpace(int(s.byteAt(i))) { i += 1; }
        if i >= n { break; }
        var j = i;
        while j < n && !isGoSpace(int(s.byteAt(j))) { j += 1; }
        ref out.push(s.sub(i, j));
        i = j;
    }
    out
}

// atoi is strconv.Atoi, which gives 0 on an error.
fn atoi(view str s) : int {
    var v = 0;
    if parseGoInt(s, true, ref v) { return v; }
    0
}

// ultI compares a and b as unsigned 64-bit integers.
const MIN_INT = -9223372036854775807 - 1;

fn ultI(int a, int b) : bool { (a ^ MIN_INT) < (b ^ MIN_INT) }

// underscoreOK is strconv's check of digit separators.
fn underscoreOK(view str s0) : bool {
    var saw = 94;
    var i = 0;
    var s = s0;
    if s.len() >= 1 && (s.byteAt(0) == 45 || s.byteAt(0) == 43) { s = s.sub(1, s.len()); }
    var hex = false;
    if s.len() >= 2 && s.byteAt(0) == 48 {
        let l = int(s.byteAt(1)) | 32;
        if l == 98 || l == 111 || l == 120 {
            i = 2;
            saw = 48;
            hex = l == 120;
        }
    }
    while i < s.len() {
        let c = int(s.byteAt(i));
        if (c >= 48 && c <= 57) || (hex && isHex(c)) {
            saw = 48;
        } else if c == 95 {
            if saw != 48 { return false; }
            saw = 95;
        } else {
            if saw == 95 { return false; }
            saw = 33;
        }
        i += 1;
    }
    saw != 95
}

// parseGoInt is strconv.ParseInt(s, 0, 64) (signed) or ParseUint(s, 0,
// 64), whose result is kept as its bits.
fn parseGoInt(view str s0, bool signed, ref int out) : bool {
    var s = s0;
    if s.len() == 0 { return false; }
    var neg = false;
    if signed && (s.byteAt(0) == 43 || s.byteAt(0) == 45) {
        neg = s.byteAt(0) == 45;
        s = s.sub(1, s.len());
        if s.len() == 0 { return false; }
    }
    var base = 10;
    var body = s;
    if s.byteAt(0) == 48 {
        let l = if s.len() >= 3 { int(s.byteAt(1)) | 32 } else { 0 };
        if s.len() >= 3 && l == 98 {
            base = 2;
            body = s.sub(2, s.len());
        } else if s.len() >= 3 && l == 111 {
            base = 8;
            body = s.sub(2, s.len());
        } else if s.len() >= 3 && l == 120 {
            base = 16;
            body = s.sub(2, s.len());
        } else {
            base = 8;
            body = s.sub(1, s.len());
        }
    }
    var underscores = false;
    var n = 0;
    // cutoff is the smallest number such that cutoff*base > maxUint64
    let cutoff = int.wrap(u64(18446744073709551615) / u64(base)) + 1;
    var i = 0;
    while i < body.len() {
        let c = int(body.byteAt(i));
        i += 1;
        var d = 0;
        if c == 95 {
            underscores = true;
            continue;
        } else if c >= 48 && c <= 57 {
            d = c - 48;
        } else if (c | 32) >= 97 && (c | 32) <= 122 {
            d = (c | 32) - 87;
        } else {
            return false;
        }
        if d >= base { return false; }
        if !ultI(n, cutoff) { return false; }
        n = n * base;
        let n1 = n + d;
        if ultI(n1, n) { return false; }
        n = n1;
    }
    if underscores && !underscoreOK(s0) { return false; }
    if signed {
        // n must fit in an int64: below 1<<63, or exactly that when negative
        if n < 0 && !(neg && n == MIN_INT) { return false; }
        if neg { n = -n; }
    }
    out = n;
    true
}

// parseGoFloat is strconv.ParseFloat(s, 64) for the forms C headers use:
// decimal and hexadecimal floats, inf and nan.
fn parseGoFloat(view str s0, ref f64 out) : bool {
    var s = s0;
    if s.len() == 0 { return false; }
    var neg = false;
    var i = 0;
    if s.byteAt(0) == 43 || s.byteAt(0) == 45 {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    let rest = s.sub(i, s.len()).toLower();
    if rest == "inf" || rest == "infinity" {
        out = core.bitcast<f64>(9218868437227405312);
        if neg { out = -out; }
        return true;
    }
    if rest == "nan" && i == 0 {
        out = core.bitcast<f64>(9221120237041090561);
        return true;
    }
    if rest.len() >= 2 && rest.byteAt(0) == 48 && rest.byteAt(1) == 120 { return parseHexFloat(rest.sub(2, rest.len()), neg, ref out); }
    // decimal: digits [. digits] [e [sign] digits], with at least one digit
    var j = 0;
    var digits = 0;
    var sawUnderscore = false;
    while j < rest.len() && ((rest.byteAt(j) >= 48 && rest.byteAt(j) <= 57) || rest.byteAt(j) == 95) {
        if rest.byteAt(j) == 95 { sawUnderscore = true; } else { digits += 1; }
        j += 1;
    }
    if j < rest.len() && rest.byteAt(j) == 46 {
        j += 1;
        while j < rest.len() && ((rest.byteAt(j) >= 48 && rest.byteAt(j) <= 57) || rest.byteAt(j) == 95) {
            if rest.byteAt(j) == 95 { sawUnderscore = true; } else { digits += 1; }
            j += 1;
        }
    }
    if digits == 0 { return false; }
    if j < rest.len() && rest.byteAt(j) == 101 {
        j += 1;
        if j < rest.len() && (rest.byteAt(j) == 43 || rest.byteAt(j) == 45) { j += 1; }
        var ed = 0;
        while j < rest.len() && ((rest.byteAt(j) >= 48 && rest.byteAt(j) <= 57) || rest.byteAt(j) == 95) {
            if rest.byteAt(j) == 95 { sawUnderscore = true; } else { ed += 1; }
            j += 1;
        }
        if ed == 0 { return false; }
    }
    if j != rest.len() { return false; }
    if sawUnderscore && !underscoreOK(rest) { return false; }
    let bits = util.parseFloat(s, false);
    // out of range is an error (ErrRange) in Go
    if bits & 9223372036854775807 == 9218868437227405312 { return false; }
    out = core.bitcast<f64>(bits);
    true
}

fn parseHexFloat(view str s, bool neg, ref f64 out) : bool {
    var f64 mant = 0.0;
    var digits = 0;
    var exp = 0;
    var i = 0;
    var sawDot = false;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c == 46 && !sawDot {
            sawDot = true;
        } else if isHex(c) {
            mant = mant * 16.0 + f64(hexVal(c));
            digits += 1;
            if sawDot { exp -= 4; }
        } else if c != 95 {
            break;
        }
        i += 1;
    }
    if digits == 0 || i >= s.len() || s.byteAt(i) != 112 { return false; }
    i += 1;
    var esign = 1;
    if i < s.len() && (s.byteAt(i) == 43 || s.byteAt(i) == 45) {
        if s.byteAt(i) == 45 { esign = -1; }
        i += 1;
    }
    var e = 0;
    var ed = 0;
    while i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        if e < 100000 { e = e * 10 + int(s.byteAt(i)) - 48; }
        ed += 1;
        i += 1;
    }
    if ed == 0 || i != s.len() { return false; }
    exp += esign * e;
    var f64 v = mant;
    while exp > 0 {
        v = v * 2.0;
        exp -= 1;
    }
    while exp < 0 {
        v = v / 2.0;
        exp += 1;
    }
    if neg { v = -v; }
    out = v;
    true
}

// unquote is strconv.Unquote for a double-quoted Go string; ok says
// whether s was one.
fn unquote(view str s, ref bool ok) : str {
    ok = false;
    let n = s.len();
    if n < 2 || s.byteAt(0) != 34 || s.byteAt(n - 1) != 34 { return ""; }
    var b = StrBuf.new();
    var i = 1;
    while i < n - 1 {
        let c = int(s.byteAt(i));
        if c == 34 || c == 10 { return ""; }
        if c != 92 {
            ref b.writeByte(u8(c));
            i += 1;
            continue;
        }
        i += 1;
        if i >= n - 1 { return ""; }
        let e = int(s.byteAt(i));
        i += 1;
        if e == 97 { ref b.writeByte(7); }
        else if e == 98 { ref b.writeByte(8); }
        else if e == 102 { ref b.writeByte(12); }
        else if e == 110 { ref b.writeByte(10); }
        else if e == 114 { ref b.writeByte(13); }
        else if e == 116 { ref b.writeByte(9); }
        else if e == 118 { ref b.writeByte(11); }
        else if e == 92 { ref b.writeByte(92); }
        else if e == 34 { ref b.writeByte(34); }
        else if e == 120 || e == 117 || e == 85 {
            var w = 2;
            if e == 117 { w = 4; }
            if e == 85 { w = 8; }
            if i + w > n - 1 { return ""; }
            var v = 0;
            var k = 0;
            while k < w {
                let h = hexVal(int(s.byteAt(i + k)));
                if h < 0 { return ""; }
                v = v * 16 + h;
                k += 1;
            }
            i += w;
            if e == 120 {
                ref b.writeByte(u8(v));
            } else {
                if v > 1114111 || (v >= 55296 && v <= 57343) { return ""; }
                ref b.writeChar(char(u32(v)));
            }
        } else if e >= 48 && e <= 55 {
            if i + 2 > n - 1 { return ""; }
            var v = e - 48;
            var k = 0;
            while k < 2 {
                let d = int(s.byteAt(i + k)) - 48;
                if d < 0 || d > 7 { return ""; }
                v = v * 8 + d;
                k += 1;
            }
            if v > 255 { return ""; }
            i += 2;
            ref b.writeByte(u8(v));
        } else {
            return "";
        }
    }
    ok = true;
    b.str()
}

fn isAbs(view str p) : bool { p.len() > 0 && p.byteAt(0) == 47 }

// pathBase is filepath.Base.
fn pathBase(view str p0) : str {
    if p0 == "" { return "."; }
    var e = p0.len();
    while e > 0 && p0.byteAt(e - 1) == 47 { e -= 1; }
    if e == 0 { return "/"; }
    let p = p0.sub(0, e);
    var i = p.len() - 1;
    while i >= 0 && p.byteAt(i) != 47 { i -= 1; }
    p.sub(i + 1, p.len())
}

// pathExt is filepath.Ext.
fn pathExt(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 && p.byteAt(i) != 47 {
        if p.byteAt(i) == 46 { return p.sub(i, p.len()); }
        i -= 1;
    }
    ""
}

// pathDir is filepath.Dir.
fn pathDir(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 && p.byteAt(i) != 47 { i -= 1; }
    pathClean(p.sub(0, i + 1))
}

// pathJoin is filepath.Join of two elements.
fn pathJoin(view str a, view str b) : str {
    if a == "" { return pathClean(b); }
    if b == "" { return pathClean(a); }
    pathClean("{a}/{b}")
}

// pathClean is filepath.Clean.
fn pathClean(view str p) : str {
    if p == "" { return "."; }
    let rooted = p.byteAt(0) == 47;
    var parts = List<str>();
    var dotdot = 0;
    for e in p.split("/") {
        if e == "" || e == "." { continue; }
        if e == ".." {
            if parts.len() > dotdot {
                ref parts.pop();
            } else if !rooted {
                ref parts.push("..");
                dotdot += 1;
            }
            continue;
        }
        ref parts.push(e);
    }
    var b = StrBuf.new();
    if rooted { ref b.write("/"); }
    var i = 0;
    while i < parts.len() {
        if i > 0 { ref b.write("/"); }
        ref b.write(parts[i]);
        i += 1;
    }
    if b.len() == 0 { return "."; }
    b.str()
}
