// drvlib: the driver's profiles, flags and executable writer (a port of
// cmd/bic/profile.go's profiles, of the flag parsing in cmd/bic/main.go
// and of writeExe), as a module so the unit tests (tests/tool_*.bi) can
// reach them; driver.bi is the command line around them.

import minstall.fpath;
import minstall.osys;
import util;
import checker;
import compat;
import app;
import cbuild;
import mir.ir;
import mbe.backend;
import mbe.arm64_emit;
import std.io.fs;
import std.os;

// ---------------------------------------------------------------- profiles

struct Profile {
    str name;
    int level;
    bool size;
    bool g;
    bool unchecked;
    // og: -Og, level 1 for stepping in a debugger: no inlining, frame
    // pointers kept
    bool og = false;
    // consume lets writeExe free the module's function bodies as it emits
    // them (the driver builds a module once; tests build one twice)
    bool consume = false;
    // library: write a shared library (--library) instead of an executable
    bool library = false;
}

fn profileNamed(view str n) : Profile {
    if n == "debug" { return Profile { name: "debug", level: 1, size: false, g: true, unchecked: false, og: true }; }
    if n == "release" { return Profile { name: "release", level: 2, size: false, g: false, unchecked: false }; }
    Profile { name: "default", level: 2, size: false, g: false, unchecked: false }
}

fn framePointers(view Profile p) : bool { p.g || p.level <= 0 || p.og }

fn profileStr(view Profile p) : str {
    var s = "-O{p.level}";
    if p.size { s = "-Os"; }
    if p.og { s = "-Og"; }
    if p.g { s = "{s} -g"; }
    if p.unchecked { s = "{s} --unchecked"; }
    s
}

// ---------------------------------------------------------------- flags

struct Flags {
    str out;
    bool oSet;
    int oLevel;
    bool oSize;
    bool oOg;
    bool debug;
    bool release;
    bool g;
    str target;
    str arch;
    bool unchecked;
    bool interp;
    bool noLint;
    bool gui;
    bool app;
    str entry;
    int stack = 0;  // --stack: bytes of an ESP32 program's main stack, 0 the default
    str allocator;  // --allocator: "" for the C library's heap, "bismuth"
    app.AppFlags af;
    List<str> linkStatic;   // --link-static FILE, repeatable: C objects and archives to link in
    List<str> linkJs;       // --link-js FILE, repeatable: JavaScript a web build's runtime takes in
    bool library;           // --library: a shared library (.so, .dll) instead of an executable
    List<str> includes;     // -I DIR, repeatable: more directories imports look in
    List<str> args;
    bool help;      // -h or --help: print the usage
}

fn newFlags() : Flags {
    Flags {
        out: "", oSet: false, oLevel: 0, oSize: false, oOg: false, debug: false, release: false, g: false, target: "", arch: "",
        unchecked: false, interp: false, noLint: false, gui: false, app: false, entry: "", allocator: "", af: app.noAppFlags(), linkStatic: List<str>(), linkJs: List<str>(),
        library: false, includes: List<str>(),
        args: List<str>(),
        help: false,
    }
}

fn boolFlag(view str n) : bool {
    n == "debug" || n == "release" || n == "g" || n == "unchecked" || n == "interp" || n == "no-lint" || n == "gui" || n == "app" || n == "library"
}

fn valueFlag(view str n) : bool {
    n == "o" || n == "O" || n == "stack" || n == "target" || n == "arch" || n == "entry" || n == "allocator" || n == "icon" || n == "app-name" || n == "app-id" ||
        n == "app-version" || n == "company" || n == "copyright" || n == "manifest" || n == "sign-identity" || n == "link-static" || n == "link-js" || n == "I"
}

// parseFlags reads flags the way Go's flag package does (after gccArgs):
// -x and --x, values as -x v or -x=v, stopping at the first non-flag or
// "--"; -O2 is -O=2. A bad flag stops it with the error in err (Go's
// fs.Parse error); -h and --help set help.
fn parseFlags(view List<str> argv, ref str err) : Flags { parseFlagsIn(argv, false, ref err) }

// parseFlagsAnywhere is parseFlags reading flags before and after the
// arguments (bic check file.bi --target windows), up to "--"; for the
// commands whose arguments after the file are not the program's.
fn parseFlagsAnywhere(view List<str> argv, ref str err) : Flags { parseFlagsIn(argv, true, ref err) }

fn parseFlagsIn(view List<str> argv, bool anywhere, ref str err) : Flags {
    err = "";
    var fl = newFlags();
    var i = 0;
    while i < argv.len() {
        let a = argv[i];
        if a == "--" {
            i += 1;
            break;
        }
        if !a.startsWith("-") || a == "-" {
            if !anywhere { break; }
            ref fl.args.push(a);
            i += 1;
            continue;
        }
        var name = if a.startsWith("--") { a.sub(2, a.len()) } else { a.sub(1, a.len()) };
        var val = "";
        var hasVal = false;
        // gcc's attached -O2, -Os
        if a.len() == 3 && a.sub(0, 2) == "-O" && "0123sgz".contains(a.sub(2, 3)) {
            name = "O";
            val = a.sub(2, 3);
            hasVal = true;
        }
        let eq = name.find("=") ?? -1;
        if !hasVal && eq >= 0 {
            val = name.sub(eq + 1, name.len());
            name = name.sub(0, eq);
            hasVal = true;
        }
        if boolFlag(name) {
            var b = true;
            if hasVal {
                if val == "true" || val == "1" { b = true; } else if val == "false" || val == "0" { b = false; } else {
                    err = "invalid boolean value \"{val}\" for -{name}: parse error";
                    return fl;
                }
            }
            if name == "debug" { fl.debug = b; }
            else if name == "release" { fl.release = b; }
            else if name == "g" { fl.g = b; }
            else if name == "unchecked" { fl.unchecked = b; }
            else if name == "interp" { fl.interp = b; }
            else if name == "no-lint" { fl.noLint = b; }
            else if name == "gui" { fl.gui = b; }
            else if name == "library" { fl.library = b; }
            else if name == "app" {
                fl.app = b;
                fl.af.app = b;
            }
            i += 1;
            continue;
        }
        if valueFlag(name) {
            if !hasVal {
                if i + 1 >= argv.len() {
                    err = "flag needs an argument: -{name}";
                    return fl;
                }
                i += 1;
                val = argv[i];
            }
            if name == "o" { fl.out = val; }
            else if name == "O" {
                fl.oSet = true;
                fl.oSize = false;
                fl.oOg = false;
                if val == "0" || val == "1" || val == "2" || val == "3" { fl.oLevel = int(val.byteAt(0)) - 48; }
                else if val == "g" {
                    fl.oLevel = 1;
                    fl.oOg = true;
                }
                else if val == "s" || val == "z" {
                    fl.oLevel = 2;
                    fl.oSize = true;
                } else {
                    err = "invalid value \"{val}\" for flag -O: unknown optimization level \"{val}\" (0, 1, 2, 3, s or g)";
                    return fl;
                }
            }
            else if name == "target" { fl.target = val; }
            else if name == "arch" { fl.arch = val; }
            else if name == "entry" { fl.entry = val; }
            else if name == "stack" {
                let k = val.toLower().endsWith("k");
                let n = (if k { val.sub(0, val.len() - 1) } else { val }).parseInt().or(0) * (if k { 1024 } else { 1 });
                if n < 1024 || n > 4194304 {
                    err = "invalid value \"{val}\" for flag -stack: bytes, or kilobytes as in 32k";
                    return fl;
                }
                fl.stack = n;
            }
            else if name == "allocator" {
                if val != "c" && val != "bismuth" {
                    err = "invalid value \"{val}\" for flag -allocator: c (the C library's malloc) or bismuth (BismuthAllocator)";
                    return fl;
                }
                fl.allocator = val == "c" ? "" : val;
            }
            else if name == "icon" { fl.af.icon = val; }
            else if name == "app-name" { fl.af.name = val; }
            else if name == "app-id" { fl.af.id = val; }
            else if name == "app-version" { fl.af.version = val; }
            else if name == "company" { fl.af.company = val; }
            else if name == "copyright" { fl.af.copyright = val; }
            else if name == "manifest" { fl.af.manifest = val; }
            else if name == "sign-identity" { fl.af.signIdentity = val; }
            else if name == "link-static" { ref fl.linkStatic.push(val); }
            else if name == "link-js" { ref fl.linkJs.push(val); }
            else if name == "I" { ref fl.includes.push(val); }
            i += 1;
            continue;
        }
        if name == "h" || name == "help" {
            fl.help = true;
            return fl;
        }
        err = "flag provided but not defined: -{name}";
        return fl;
    }
    while i < argv.len() {
        ref fl.args.push(argv[i]);
        i += 1;
    }
    fl
}

// pickProfile combines the named profile with the flags that adjust it.
fn pickProfile(view Flags fl, ref str err) : Profile {
    var p = profileNamed("default");
    if fl.debug && fl.release {
        err = "--debug and --release are different profiles; pick one";
        return p;
    }
    if fl.debug { p = profileNamed("debug"); } else if fl.release { p = profileNamed("release"); }
    if fl.oSet {
        p.level = fl.oLevel;
        p.size = fl.oSize;
        p.og = fl.oOg;
    }
    p.g = p.g || fl.g;
    p.unchecked = fl.unchecked;
    p
}

// ---------------------------------------------------------------- writing executables

fn baseName(view str p) : str {
    let i = util.lastByte(p, 47);
    if i >= 0 { return p.sub(i + 1, p.len()); }
    "{p}"
}

// Statics says which static C code a build links: the --link-static
// files, and the directory of the program's main file (where bundled
// libraries' sources may be vendored, cbuild.thirdPartyDirs).
struct Statics {
    List<str> files;
    str srcDir;
}

fn noStatics() : Statics { Statics { files: List<str>(), srcDir: "." } }

// staticInputs lists the C objects and archives to link: the program's
// @link(static: ...) libraries (bundled ones built by cbuild, lazily
// linked) and the --link-static files; err says what is wrong.
fn staticInputs(view ir.Module m, view Statics st, view str target, view str arch, ref List<str> files, ref List<bool> lazy) : str {
    var seen = util.StrMap.new();
    var specs = List<str>();
    for f in m.funcs {
        if f.linkage == ir.LINK_IMPORT && f.lib.startsWith("static:") && seen.get(f.lib) < 0 {
            ref seen.put(f.lib, 1);
            ref specs.push(f.lib.sub(7, f.lib.len()));
        }
    }
    for g in m.globals {
        if g.linkage == ir.LINK_IMPORT && g.lib.startsWith("static:") && seen.get(g.lib) < 0 {
            ref seen.put(g.lib, 1);
            ref specs.push(g.lib.sub(7, g.lib.len()));
        }
    }
    for f in m.funcs {
        if f.linkage == ir.LINK_IMPORT && f.lib.startsWith("js:") && target != "web" {
            return "{f.name}: @link(js: ...) libraries are for web builds (--target web), not {target} ones";
        }
    }
    for s in specs {
        if cbuild.isRecipe(s) && target == "web" {
            return "the bundled C library {s} (@link(static: \"{s}\")) is not built for the web: build it with clang --target=wasm32 -c and link the archive";
        }
        if cbuild.isRecipe(s) {
            var err = "";
            let objs = cbuild.build(s, target, arch, st.srcDir, ref err);
            if err != "" { return err; }
            for o in objs {
                ref files.push(o);
                ref lazy.push(true);
            }
        } else {
            let f = staticFile(s, target);
            if !fs.exists(f) { return "static library {f} (@link(static: ...)) does not exist"; }
            ref files.push(f);
            ref lazy.push(false);
        }
    }
    for f in st.files {
        if !fs.exists(f) { return "--link-static {f}: no such file"; }
        ref files.push(f);
        ref lazy.push(false);
    }
    if files.len() > 0 && target != "linux" && target != "windows" && target != "darwin" && target != "web" && target != "osmx" {
        return "static C libraries ({files[0]}) are linked into Linux, Windows, macOS, OSMX and web programs only, not {target} ones";
    }
    if files.len() > 0 && target == "windows" && arch != "" && arch != "amd64" {
        return "static C libraries ({files[0]}) are linked into x86-64 Windows executables only, not {arch} ones";
    }
    ""
}

// webInputs lists what a web build links: the C objects and archives (as
// staticInputs) and the JavaScript files (@link(js: ...) and --link-js).
fn webInputs(view ir.Module m, view Statics st, view List<str> jsFlags, ref List<str> objs, ref List<str> js) : str {
    var lazy = List<bool>();
    let se = staticInputs(m, st, "web", "wasm32", ref objs, ref lazy);
    if se != "" { return se; }
    var seen = util.StrMap.new();
    for f in m.funcs {
        if f.linkage == ir.LINK_IMPORT && f.lib.startsWith("js:") && !seen.has(f.lib) {
            ref seen.put(f.lib, 1);
            let p = f.lib.sub(3, f.lib.len());
            if !fs.exists(p) { return "JavaScript library {p} (@link(js: ...)) does not exist"; }
            ref js.push(p);
        }
    }
    for f in jsFlags {
        if !fs.exists(f) { return "--link-js {f}: no such file"; }
        ref js.push(f);
    }
    ""
}

// staticFile is the file a static library path names on the target: as
// written when it has an extension, else lib<name>.a on Linux and macOS
// and <name>.lib on Windows, in its directory.
fn staticFile(view str s, view str target) : str {
    let slash = util.lastByte(s, 47);
    let base = s.sub(slash + 1, s.len());
    if base.contains(".") { return "{s}"; }
    let dir = s.sub(0, slash + 1);
    if target == "windows" { return "{dir}{base}.lib"; }
    "{dir}lib{base}.a"
}

// writeExe compiles the IR module to a native executable for the target
// OS and architecture (Go's writeExe); it returns an error or "".
fn writeExe(ref ir.Module m, view str path, view Profile p, view str target, view str arch, bool gui, view app.AppFlags af) : str {
    writeExeWith(ref m, path, p, target, arch, gui, af, noStatics())
}

// writeExeWith is writeExe linking the static C code st and the program
// name.
fn writeExeWith(ref ir.Module m, view str path, view Profile p, view str target, view str arch, bool gui, view app.AppFlags af, view Statics st) : str {
    var opts = backend.defaultOptions();
    let se = staticInputs(m, st, target, arch, ref opts.staticFiles, ref opts.staticLazy);
    if se != "" { return se; }
    opts.optLevel = p.level;
    opts.size = p.size;
    opts.framePointer = framePointers(p);
    opts.debugInfo = p.g;
    opts.freeBodies = p.consume;
    opts.os = target;
    opts.arch = arch;
    opts.name = baseName(path);
    opts.gui = gui;
    opts.library = p.library;
    var wderr = "";
    opts.compDir = osys.getwd(ref wderr);
    var err = "";
    var hasBundle = false;
    var bnd = app.appBundle(app.noAppFlags(), "", ref err);
    err = "";
    if target == "windows" {
        opts.resources = app.winResources(af, path, gui, ref err);
        if err != "" { return err; }
    } else if target == "darwin" && af.app {
        bnd = app.appBundle(af, path, ref err);
        if err != "" { return err; }
        hasBundle = true;
        opts.name = bnd.executable;
    }
    // with debug information, a Windows executable's PDB goes beside it
    var pdbPath = path;
    let dot = lastDotOf(path);
    if dot >= 0 { pdbPath = path.sub(0, dot); }
    pdbPath = "{pdbPath}.pdb";
    opts.pdbName = absPath(pdbPath);
    var img = List<u8>();
    var pdb = List<u8>();
    if arch == "arm64" {
        img = arm64_emit.compileARM64(ref m, opts, ref err);
        if err != "" { return err; }
    } else {
        let r = backend.compileDebug(ref m, opts);
        if r.err != "" { return r.err; }
        img = r.img;
        pdb = r.pdb;
    }
    if pdb.len() > 0 {
        if fs.writeBytes(pdbPath, pdb).isErr() { return "open {pdbPath}: cannot write"; }
    }
    if hasBundle {
        let e = app.writeBundle(img, path, bnd);
        if e != "" { return e; }
    } else {
        if fs.writeBytes(path, img).isErr() { return "open {path}: cannot write"; }
        if !p.library { compat.setExecutable(path); }
    }
    if af.signIdentity != "" {
        let e = app.codesign(path, af.signIdentity);
        if e != "" { return e; }
    }
    ""
}

// lastDotOf is the index of the extension's dot in a path's last element
// (-1 for none).
fn lastDotOf(view str p) : int {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == u8(46) { return i; }
        if c == u8(47) { return -1; }
        i -= 1;
    }
    -1
}

fn absPath(view str p) : str {
    var err = "";
    let a = fpath.abs(p, ref err);
    if err != "" { return "{p}"; }
    a
}
