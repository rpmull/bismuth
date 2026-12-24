// cbuild: the static C libraries bic builds itself. `@link(static:
// "sqlite3")` names a recipe here (a path names a file): bic compiles the
// recipe's sources (vendored under third_party/) with the build machine's
// C compiler, once per source tree, flags, compiler and target, keeps the
// objects in a cache and links them in like an archive's members (objlink
// takes the ones the program needs).
//
// The sources are found in the first of these that has the recipe's
// directory with its first source in it: $BIC_THIRD_PARTY; third_party
// beside the bic executable or one directory up (a package, an install on
// Windows, or bic built in a checkout), or share/bismuth/third_party one
// directory up from bic (where bic install puts it); beside $BIC_STD
// (std/../third_party); the directories from the program's own up to the
// root (a checkout, or a project that vendors them); and last the current
// user's install's, which may be another version's than this bic.
// bic_cxxrt.c, bic's own part of the OpenH264 recipe, is compiled from the
// copy embedded in bic (CXXRT_SOURCE), so
// an older install's (without the Windows pieces, #469, #523) is never
// built in; the directory's copy only marks it. The cache is $BIC_CACHE, else
// $XDG_CACHE_HOME/bic, ~/.cache/bic, ~/Library/Caches/bic on macOS or
// %LOCALAPPDATA%\bic\cache on Windows.
//
// The C compiler is $CC ($CXX for C++), else cc (c++); building for
// another architecture than the machine's takes <triple>-gcc or clang
// --target=<triple>. For Windows (x86-64) it is a compiler for the
// x86_64-windows-gnu (mingw-w64) target, on any machine: windowsCompiler.
// For macOS (Mach-O objects) it is $BIC_MACOS_CC
// ($BIC_MACOS_CXX) when set; else, on a Mac, $CC or cc with -arch; else,
// on another OS, clang --target=<arch>-apple-macos with the macOS SDK that
// $SDKROOT names, or zig cc, which carries macOS's headers (compilerForMacOS).

import minstall.osys;
import minstall.fpath;
import minstall.layout;
import std.os;
import std.os.process;
import std.io.fs;
import std.crypto;

// Recipe is how to build a bundled library.
struct Recipe {
    str name;
    str dir;              // under third_party
    List<str> sources;    // in dir; .c with the C compiler, .cpp with C++
    List<str> includes;   // -I directories, in dir
    List<str> cflags;     // for every source
    List<str> cxxflags;   // for C++ sources
}

const RECIPE_VERSION = "2";

// CXXRT_SOURCE is third_party/openh264/bic_cxxrt.c as this bic was built
// with it: the C++ runtime pieces OpenH264 needs, which change with bic
// (the upstream sources beside it do not).
const CXXRT_SOURCE = core.includeStr("../third_party/openh264/bic_cxxrt.c");
const CXXRT_NAME = "bic_cxxrt.c";

// recipe returns the recipe named name, or one with an empty name.
fn recipe(view str name) : Recipe {
    var r = Recipe { name: "", dir: "", sources: List<str>(), includes: List<str>(), cflags: List<str>(), cxxflags: List<str>() };
    if name == "sqlite3" {
        // the amalgamation (https://sqlite.org/amalgamation.html); see
        // third_party/sqlite/README.md
        r.name = name;
        r.dir = "sqlite";
        ref r.sources.push("sqlite3.c");
        for f in ["-O2", "-DSQLITE_THREADSAFE=1", "-DSQLITE_OMIT_LOAD_EXTENSION", "-DHAVE_USLEEP=1", "-DSQLITE_ENABLE_FTS5",
            "-DSQLITE_ENABLE_RTREE", "-DSQLITE_ENABLE_MATH_FUNCTIONS", "-DSQLITE_ENABLE_COLUMN_METADATA"] {
            ref r.cflags.push(f);
        }
        return r;
    }
    if name == "openh264" {
        // Cisco's H.264 encoder, without its assembly and the decoder; see
        // third_party/openh264/README.md. bic_cxxrt.c stands in for the
        // pieces of the C++ runtime it uses, so no libstdc++ is needed.
        r.name = name;
        r.dir = "openh264";
        // the C++ sources are listed in sources.txt
        ref r.sources.push(CXXRT_NAME);
        for inc in ["codec/api/wels", "codec/common/inc", "codec/processing/interface", "codec/processing/src/common",
            "codec/encoder/core/inc", "codec/encoder/plus/inc"] {
            ref r.includes.push(inc);
        }
        for f in ["-O2", "-fno-strict-aliasing", "-fno-common", "-w"] { ref r.cflags.push(f); }
        for f in ["-fno-exceptions", "-fno-rtti"] { ref r.cxxflags.push(f); }
        return r;
    }
    r
}

// isRecipe reports whether a static library name is a recipe's (a bare
// name, where a file's has a slash, a backslash or a dot).
fn isRecipe(view str s) : bool { !s.contains("/") && !s.contains("\\") && !s.contains(".") }

// thirdPartyDirs are the directories searched for a recipe's sources.
fn thirdPartyDirs(view str srcDir) : List<str> {
    var ds = List<str>();
    let env = os.env("BIC_THIRD_PARTY") ?? "";
    if env != "" { ref ds.push(env); }
    var err = "";
    let exe = osys.executable(ref err);
    if err == "" {
        let d = fpath.dir(exe);
        ref ds.push(fpath.join(d, "third_party"));
        ref ds.push(fpath.join(fpath.dir(d), "third_party"));
        ref ds.push(fpath.join4(fpath.dir(d), "share", "bismuth", "third_party"));
    }
    let std = os.env("BIC_STD") ?? "";
    if std != "" { ref ds.push(fpath.join(fpath.dir(fpath.clean(std)), "third_party")); }
    var e2 = "";
    var d = fpath.abs(srcDir, ref e2);
    if e2 == "" {
        loop {
            ref ds.push(fpath.join(d, "third_party"));
            let up = fpath.dir(d);
            if up == d { break; }
            d = up;
        }
    }
    // an install's (bicinstall), for a bic run from elsewhere: last, since
    // it is the installed version's, which a bic built from a checkout
    // need not be
    var le = "";
    let lay = layout.resolveOptions(layout.newOptions(), ref le);
    if le == "" {
        let p = layout.thirdParty(lay);
        var seen = false;
        for x in ds {
            if x == p { seen = true; }
        }
        if !seen { ref ds.push(p); }
    }
    ds
}

// cacheDir is where built objects are kept.
fn cacheDir() : str {
    let c = os.env("BIC_CACHE") ?? "";
    if c != "" { return c; }
    if osys.isWindows() {
        let l = os.env("LOCALAPPDATA") ?? "";
        if l != "" { return fpath.join3(l, "bic", "cache"); }
        return fpath.join(osys.tempDir(), "bic-cache");
    }
    let x = os.env("XDG_CACHE_HOME") ?? "";
    if x != "" { return fpath.join(x, "bic"); }
    var err = "";
    let h = osys.homeDir(ref err);
    if err != "" || h == "" { return fpath.join(osys.tempDir(), "bic-cache"); }
    if osys.hostOS() == "darwin" { return fpath.join3(h, "Library/Caches", "bic"); }
    fpath.join3(h, ".cache", "bic")
}

fn triple(view str arch) : str { if arch == "arm64" { "aarch64-linux-gnu" } else { "x86_64-linux-gnu" } }

fn splitWords(view str s) : List<str> {
    var r = List<str>();
    for w in s.split(" ") {
        if w != "" { ref r.push(w); }
    }
    r
}

// compilerFor is the command (with its leading flags) that compiles C, or
// C++ with cxx, for target on arch; "" in err or why there is none.
fn compilerFor(view str target, view str arch, bool cxx, ref str err) : List<str> {
    if target == "windows" { return windowsCompiler(cxx, ref err); }
    let env = os.env(if cxx { "CXX" } else { "CC" }) ?? "";
    let native = osys.hostOS() == "linux" && osys.hostArch() == arch;
    if env != "" { return splitWords(env); }
    if native {
        let c = if cxx { "c++" } else { "cc" };
        var e = "";
        osys.lookPath(c, ref e);
        if e == "" { return [c]; }
        err = "no C compiler ({c}) to build it with: install gcc or clang, or set {if cxx { "CXX" } else { "CC" }}";
        return List<str>();
    }
    let t = triple(arch);
    let gcc = if cxx { "{t}-g++" } else { "{t}-gcc" };
    var e = "";
    osys.lookPath(gcc, ref e);
    if e == "" { return [gcc]; }
    let clang = if cxx { "clang++" } else { "clang" };
    e = "";
    osys.lookPath(clang, ref e);
    if e == "" && osys.hostOS() == "linux" { return [clang, "--target={t}"]; }
    err = "no C compiler for Linux {arch} ({gcc}, or clang with a {t} sysroot): set {if cxx { "CXX" } else { "CC" }} to one";
    List<str>()
}

fn found(view str cmd) : bool {
    var e = "";
    osys.lookPath(cmd, ref e);
    e == ""
}

// windowsCompiler is the command that compiles C (C++ with cxx) into COFF
// objects for x86-64 Windows, against mingw-w64's headers (the GNU C++
// ABI, which bic_cxxrt.c implements): $BIC_WINDOWS_CC ($BIC_WINDOWS_CXX);
// on Windows, $CC ($CXX); else the first found of mingw-w64's
// x86_64-w64-mingw32-gcc (-g++), zig cc (c++) -target x86_64-windows-gnu,
// on Windows gcc (g++) as MSYS2's mingw64 and ucrt64 have it, and clang
// (clang++) --target=x86_64-w64-windows-gnu, which needs mingw-w64's
// headers (llvm-mingw has them, as does a Linux with mingw-w64 installed;
// off Windows a clang that doesn't find them is passed over).
fn windowsCompiler(bool cxx, ref str err) : List<str> {
    let ev = if cxx { "BIC_WINDOWS_CXX" } else { "BIC_WINDOWS_CC" };
    let set = os.env(ev) ?? "";
    if set != "" { return splitWords(set); }
    let host = osys.isWindows();
    if host {
        let cc = os.env(if cxx { "CXX" } else { "CC" }) ?? "";
        if cc != "" { return splitWords(cc); }
    }
    let gcc = if cxx { "x86_64-w64-mingw32-g++" } else { "x86_64-w64-mingw32-gcc" };
    if found(gcc) { return [gcc]; }
    if found("zig") { return ["zig", if cxx { "c++" } else { "cc" }, "-target", "x86_64-windows-gnu"]; }
    if host {
        let g = if cxx { "g++" } else { "gcc" };
        if found(g) { return [g]; }
    }
    let clang = if cxx { "clang++" } else { "clang" };
    var note = "";
    if found(clang) {
        let List<str> cmd = [clang, "--target=x86_64-w64-windows-gnu"];
        if host || hasWindowsHeaders(cmd) { return cmd; }
        note = " ({clang} is here, but without mingw-w64's headers)";
    }
    err = "no C compiler for Windows x86-64{note}: install zig (zig cc) or mingw-w64 (x86_64-w64-mingw32-gcc), or set {ev} to one, such as \"zig {if cxx { "c++" } else { "cc" }} -target x86_64-windows-gnu\"";
    List<str>()
}

// hasWindowsHeaders reports whether compiler command cc finds stdio.h for
// its Windows target: a Linux clang has mingw-w64's headers only when
// mingw-w64 is installed, and without them it is no compiler for Windows.
fn hasWindowsHeaders(view List<str> cc) : bool {
    var argv = cc.clone();
    for a in ["-E", "-x", "c", "-include", "stdio.h", "-o", "/dev/null", "/dev/null"] { ref argv.push(a); }
    match process.run(argv, { stdin: .discard, stdout: .discard, stderr: .discard }) {
        Ok(r) => (r.status.code ?? -1) == 0,
        Err(e) => false,
    }
}

// treeFiles lists the files under dir (relative, sorted), for hashing.
fn treeFiles(view str root, view str rel, ref List<str> out) {
    let p = if rel == "" { root } else { fpath.join(root, rel) };
    for n in fs.listDir(p).or(List<str>()).sorted() {
        if n.startsWith(".") { continue; }
        let r = if rel == "" { n } else { "{rel}/{n}" };
        if fs.listDir(fpath.join(root, r)).isOk() {
            treeFiles(root, r, ref out);
        } else {
            ref out.push(r);
        }
    }
}

fn hexOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.write("{x:02x}"); }
    s.str()
}

// commandText is a compiler's identity: its --version output.
fn commandText(view List<str> cc) : str {
    var argv = cc.clone();
    ref argv.push("--version");
    match process.run(argv, { stdin: .discard, stderr: .discard }) {
        Ok(r) => r.stdout,
        Err(e) => "",
    }
}

// macosTriple is the clang target of macOS on arch: arm64 from macOS 11,
// x86-64 from 10.15, the oldest versions macho.link's executables name.
fn macosTriple(view str arch) : str { if arch == "arm64" { "arm64-apple-macos11.0" } else { "x86_64-apple-macos10.15" } }

// compilerForMacOS is the command (with its leading flags) that compiles
// C, or C++ with cxx, to Mach-O objects for macOS on arch; "" in err or
// why there is none.
fn compilerForMacOS(view str arch, bool cxx, ref str err) : List<str> {
    let own = os.env(if cxx { "BIC_MACOS_CXX" } else { "BIC_MACOS_CC" }) ?? "";
    if own != "" { return splitWords(own); }
    if osys.hostOS() == "darwin" {
        // Xcode's (or Homebrew's) clang, for either CPU
        let env = os.env(if cxx { "CXX" } else { "CC" }) ?? "";
        var cmd = List<str>();
        if env != "" { cmd = splitWords(env); } else { ref cmd.push(if cxx { "c++" } else { "cc" }); }
        ref cmd.push("-arch");
        ref cmd.push(if arch == "arm64" { "arm64" } else { "x86_64" });
        ref cmd.push(if arch == "arm64" { "-mmacosx-version-min=11.0" } else { "-mmacosx-version-min=10.15" });
        return cmd;
    }
    // cross: clang needs a macOS SDK's headers (the system's own are
    // Linux's, with glibc's errno and struct layouts); zig cc has them
    let sdk = os.env("SDKROOT") ?? "";
    let clang = if cxx { "clang++" } else { "clang" };
    var e = "";
    if sdk != "" {
        osys.lookPath(clang, ref e);
        if e == "" { return [clang, "--target={macosTriple(arch)}", "-isysroot", sdk]; }
    }
    e = "";
    osys.lookPath("zig", ref e);
    if e == "" { return ["zig", if cxx { "c++" } else { "cc" }, "-target", if arch == "arm64" { "aarch64-macos.11.0" } else { "x86_64-macos.10.15" }]; }
    err = "no C compiler for macOS {arch}: install zig (zig cc has macOS's headers), or set SDKROOT to a macOS SDK for clang, or set {if cxx { "BIC_MACOS_CXX" } else { "BIC_MACOS_CC" }} to a compiler command that writes Mach-O objects";
    List<str>()
}

// build compiles recipe name for target (linux, windows or darwin) on arch
// (unless the cache has it) and returns its object files; on failure err
// says why.
fn build(view str name, view str target, view str arch, view str srcDir, ref str err) : List<str> {
    err = "";
    var out = List<str>();
    let r = recipe(name);
    if r.name == "" {
        err = "@link(static: \"{name}\"): bic has no bundled library named {name} (sqlite3, openh264); name an archive or object file instead, as \"./lib{name}.a\"";
        return out;
    }
    let win = target == "windows";
    if target != "linux" && target != "darwin" && !win {
        err = "static library {name}: bundled C libraries are linked into Linux, macOS and Windows executables only";
        return out;
    }
    if win && arch != "amd64" {
        err = "static library {name}: bundled C libraries are linked into x86-64 Windows executables only, not {arch} ones";
        return out;
    }
    let mac = target == "darwin";
    var root = "";
    let tried = thirdPartyDirs(srcDir);
    for d in tried {
        // the recipe's own first source (bic_cxxrt.c, sqlite3.c), so a
        // project's unrelated third_party/openh264 is passed over
        if fs.exists(fpath.join(fpath.join(d, r.dir), r.sources[0])) {
            root = fpath.join(d, r.dir);
            break;
        }
    }
    if root == "" {
        err = "static library {name}: its sources (third_party/{r.dir}) are not in {tried.join(", ")}; set BIC_THIRD_PARTY to the third_party directory of a Bismuth checkout or package";
        return out;
    }
    var sources = r.sources.clone();
    if name == "openh264" {
        // the list of its C++ sources, one per line
        let lst = fs.readText(fpath.join(root, "sources.txt"));
        if lst.isErr() {
            err = "static library {name}: cannot read {fpath.join(root, "sources.txt")}";
            return out;
        }
        for line in lst.or("").split("\n") {
            let t = line.trim();
            if t != "" && !t.startsWith("#") { ref sources.push(t); }
        }
    }
    var needCxx = false;
    for s in sources {
        if s.endsWith(".cpp") || s.endsWith(".cc") { needCxx = true; }
    }
    let cc = if mac { compilerForMacOS(arch, false, ref err) } else { compilerFor(target, arch, false, ref err) };
    if err != "" {
        err = "static library {name}: {err}";
        return out;
    }
    var cxx = List<str>();
    if needCxx {
        cxx = if mac { compilerForMacOS(arch, true, ref err) } else { compilerFor(target, arch, true, ref err) };
        if err != "" {
            err = "static library {name}: {err}";
            return out;
        }
    }
    // the key: recipe, flags, compilers, and every file of the source tree
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    // (Linux's keys stay as they were before macOS was added)
    let tkey = if mac { " {target}" } else { "" };
    ref h.updateStr("bic static {RECIPE_VERSION} {name} {arch}{tkey}\n{cc.join(" ")}\n{commandText(cc)}\n{cxx.join(" ")}\n");
    if needCxx { ref h.updateStr(commandText(cxx)); }
    ref h.updateStr("{r.cflags.join(" ")}\n{r.cxxflags.join(" ")}\n{r.includes.join(" ")}\n{sources.join(" ")}\n");
    var files = List<str>();
    treeFiles(root, "", ref files);
    for f in files {
        ref h.updateStr("{f}\n");
        if embeddedSource(name, f) {
            // the text that is compiled: the embedded copy
            ref h.updateStr(CXXRT_SOURCE);
            continue;
        }
        match fs.read(fpath.join(root, f)) {
            Ok(b) => { ref h.update(b); },
            Err(e) => {},
        }
    }
    let key = hexOf(h.finish()).sub(0, 16);
    let dir = fpath.join(cacheDir(), "c/{name}-{target}-{arch}-{key}");
    var todo = List<int>();
    var i = 0;
    while i < sources.len() {
        let o = fpath.join(dir, objName(i, sources[i]));
        ref out.push(o);
        if !fs.exists(o) { ref todo.push(i); }
        i += 1;
    }
    if todo.len() == 0 { return out; }
    let me = osys.mkdirAll(dir, 493);
    if me != "" {
        err = "static library {name}: cannot make the cache directory {dir}: {me}";
        return out;
    }
    // the embedded bic_cxxrt.c goes into the cache directory, written
    // whole under a temporary name first, since another bic may compile
    // the same key at the same time
    var srcPaths = List<str>();
    for s in sources {
        if embeddedSource(name, s) {
            let p = fpath.join(dir, s);
            let tmp = "{p}.tmp{osys.pid()}";
            if fs.write(tmp, CXXRT_SOURCE).isErr() {
                err = "static library {name}: cannot write {tmp}";
                return out;
            }
            let re = osys.rename(tmp, p);
            if re != "" {
                err = "static library {name}: {re}";
                return out;
            }
            ref srcPaths.push(p);
        } else {
            ref srcPaths.push(fpath.join(root, s));
        }
    }
    eprint("bic: building {name} from {root} with {cc.join(" ")} (once; kept in {dir})");
    // up to a compiler per CPU at a time
    var jobs = os.cpuCount();
    if jobs < 1 { jobs = 1; }
    var k = 0;
    while k < todo.len() {
        var kids = List<process.Child>();
        var which = List<int>();
        while k < todo.len() && kids.len() < jobs {
            let si = todo[k];
            k += 1;
            let src = sources[si];
            let isCxx = src.endsWith(".cpp") || src.endsWith(".cc");
            var argv = if isCxx { cxx.clone() } else { cc.clone() };
            if win {
                // COFF objects against the UCRT (ucrtbase.dll, as the
                // Bismuth runtime), with its own printf because
                // mingw's is in libmingwex, which bic does not link, keeping
                // the unwind tables (.pdata, .xdata) for the exception
                // directory; no debug information (zig cc's default)
                for f in ["-c", "-fno-lto", "-g0", "-D__MSVCRT_VERSION__=0xE00", "-D__USE_MINGW_ANSI_STDIO=0"] { ref argv.push(f); }
            } else {
                for f in ["-c", "-fPIC", "-fno-lto", "-fno-asynchronous-unwind-tables"] { ref argv.push(f); }
            }
            // gcc's AArch64 atomics call helpers in libgcc.a (outline
            // atomics), which bic does not link: inline them (Apple's
            // targets inline them already)
            if arch == "arm64" && !mac && !win { ref argv.push("-mno-outline-atomics"); }
            // no debug information (zig cc writes it by default)
            if mac { ref argv.push("-g0"); }
            for f in r.cflags { ref argv.push(f); }
            if isCxx {
                for f in r.cxxflags { ref argv.push(f); }
            }
            for inc in r.includes { ref argv.push("-I{fpath.join(root, inc)}"); }
            ref argv.push("-o");
            ref argv.push("{out[si]}.tmp{osys.pid()}");
            ref argv.push(srcPaths[si]);
            match unsafe { process.start(argv, { stdin: .discard }) } {
                Ok(ch) => {
                    ref kids.push(ch);
                    ref which.push(si);
                },
                Err(e) => {
                    err = "static library {name}: cannot run {argv[0]}: {e}";
                    return out;
                },
            }
        }
        var j = 0;
        while j < kids.len() {
            let si = which[j];
            let tmp = "{out[si]}.tmp{osys.pid()}";
            var ok = false;
            match unsafe { kids[j].wait() } {
                Ok(es) => { ok = es.success(); },
                Err(e) => {},
            }
            if !ok {
                if err == "" { err = "static library {name}: compiling {sources[si]} failed"; }
            } else {
                let re = osys.rename(tmp, out[si]);
                if re != "" && err == "" { err = "static library {name}: {re}"; }
            }
            j += 1;
        }
        if err != "" { return out; }
    }
    out
}

// embeddedSource reports whether recipe name's source src is compiled
// from the copy embedded in bic (the others come from the third_party directory).
fn embeddedSource(view str name, view str src) : bool { name == "openh264" && src == CXXRT_NAME }

// objName is the cached object of source i.
fn objName(int i, view str src) : str {
    var b = src;
    let s = lastSlash(b);
    if s >= 0 { b = b.sub(s + 1, b.len()); }
    let dot = b.find(".") ?? -1;
    if dot > 0 { b = b.sub(0, dot); }
    "{i}-{b}.o"
}

fn lastSlash(view str s) : int {
    var i = s.len() - 1;
    while i >= 0 {
        if s.byteAt(i) == u8(47) { return i; }
        i -= 1;
    }
    -1
}
