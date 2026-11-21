// driver: the bic command (a port of cmd/bic/main.go, profile.go and
// codegen.go) on top of the ported checker, lowering, optimizer and
// backend. Until it replaces bic.bi (the subset compiler that keeps the
// bootstrap fixed point) it is built as its own program.

import util;
import ast;
import checker;
import sbuild;
import lower;
import bindgen;
import stdpack;
import version;
import mir.ir;
import mir.verify;
import mir.print as irp;
import mopt.opt;
import mbe.backend;
import std.io.fs;
import std.os;
import std.os.process;


const USAGE = "bic — the Bismuth compiler

usage:
  bic build [flags] file.bi     compile to a native executable
  bic run   [flags] file.bi [args...]   compile and run
  bic check [flags] file.bi     type-check only
  bic ir    [flags] file.bi     print the (optimized) IR
  bic shader [-o dir] [--entry fn] file.bi   write each shader stage as a
                                shader package (.bishader, for gfx.loadShader) and
                                as SPIR-V (.spv), MSL (.metal) and HLSL (.hlsl), with
                                DXBC (.dxbc) on Windows and a .metallib on macOS
  bic fmt   [-w|-l|--check] [paths...]   format source (stdin without paths)
  bic bindgen [flags] header.h   write Bismuth declarations for a C header
  bic lsp                       run the language server (bils) on stdio
  bic install | uninstall | upgrade   put the toolchain on PATH, update it, remove it
                                (bic install --help)
  bic version                   this bic's version and the installed one's

flags:
  -o path      output file (default: file name without .bi, plus .exe for Windows)
  --debug      debug profile: -Og -g (no inlining, frame pointers, all checks)
  --release    release profile, the same as the default: -O2 with all checks
  -O0 .. -O3   optimization level (also -O 2); -O0 compiles fastest
  -Os          optimize for size; -Og: for debugging (the same as -O1)
  -g           debug information (DWARF; a .pdb beside Windows executables)
               and frame pointers
  --target os  linux, windows or macos (default: this machine's)
  --arch cpu   amd64 (x86-64) or arm64 (AArch64, Linux only so far); the
               default is arm64 on arm64 Linux and amd64 elsewhere
  --unchecked  drop bounds/overflow/division checks (best-case C speed)
  --interp     run with the IR interpreter instead of native code
  --no-lint    silence naming-convention warnings
  --gui        Windows: a GUI program, started without a console window

packaging (Windows and macOS; docs/tooling.md):
  --app             macOS: write Name.app (Info.plist, icon, signature);
                    Windows: the same as --gui
  --icon file       the program's icon, a PNG (1024x1024 is best) or .ico
  --app-name name   the name in Info.plist and Windows version information
  --app-id id       macOS bundle identifier, such as com.example.app
  --app-version v   the version, such as 1.2.3 (default 1.0)
  --company name    Windows: CompanyName in the version information
  --copyright text  the copyright notice
  --manifest file   Windows: embed this manifest instead of the default
  --sign-identity id  macOS, on a Mac: sign with codesign and the hardened
                    runtime (\"Developer ID Application: ...\") for notarization

Executables are ELF on Linux, PE on Windows and Mach-O on macOS. Windows
and macOS executables are x86-64 (Apple Silicon Macs run them through
Rosetta 2). Linux ones are x86-64 or arm64; the arm64 backend is new and
compiles most but not all programs: run uses the interpreter for the rest,
and wherever this machine can't run the target's code.
";

// ---------------------------------------------------------------- profiles

struct Profile {
    str name;
    int level;
    bool size;
    bool g;
    bool unchecked;
}

fn profileNamed(view str n) : Profile {
    if n == "debug" { return Profile { name: "debug", level: 1, size: false, g: true, unchecked: false }; }
    if n == "release" { return Profile { name: "release", level: 2, size: false, g: false, unchecked: false }; }
    Profile { name: "default", level: 2, size: false, g: false, unchecked: false }
}

fn framePointers(view Profile p) : bool { p.g || p.level <= 1 }

fn profileStr(view Profile p) : str {
    var s = "-O{p.level}";
    if p.size { s = "-Os"; }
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
    List<str> args;
}

fn newFlags() : Flags {
    Flags {
        out: "", oSet: false, oLevel: 0, oSize: false, debug: false, release: false, g: false, target: "", arch: "",
        unchecked: false, interp: false, noLint: false, gui: false, app: false, entry: "", args: List<str>(),
    }
}

fn boolFlag(view str n) : bool {
    n == "debug" || n == "release" || n == "g" || n == "unchecked" || n == "interp" || n == "no-lint" || n == "gui" || n == "app"
}

fn valueFlag(view str n) : bool {
    n == "o" || n == "O" || n == "target" || n == "arch" || n == "entry" || n == "icon" || n == "app-name" || n == "app-id" ||
        n == "app-version" || n == "company" || n == "copyright" || n == "manifest" || n == "sign-identity"
}

fn flagError(view str cmd, view str msg) : never {
    eprint("{msg}\nUsage of {cmd}:\n");
    os.exit(2);
}

// parseFlags reads flags the way Go's flag package does (after gccArgs):
// -x and --x, values as -x v or -x=v, stopping at the first non-flag or
// "--"; -O2 is -O=2.
fn parseFlags(view str cmd, view List<str> argv) : Flags {
    var fl = newFlags();
    var i = 0;
    while i < argv.len() {
        let a = argv[i];
        if a == "--" {
            i += 1;
            break;
        }
        if !a.startsWith("-") || a == "-" { break; }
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
                    flagError(cmd, "invalid boolean value \"{val}\" for -{name}: parse error");
                }
            }
            if name == "debug" { fl.debug = b; }
            else if name == "release" { fl.release = b; }
            else if name == "g" { fl.g = b; }
            else if name == "unchecked" { fl.unchecked = b; }
            else if name == "interp" { fl.interp = b; }
            else if name == "no-lint" { fl.noLint = b; }
            else if name == "gui" { fl.gui = b; }
            else if name == "app" { fl.app = b; }
            i += 1;
            continue;
        }
        if valueFlag(name) {
            if !hasVal {
                if i + 1 >= argv.len() { flagError(cmd, "flag needs an argument: -{name}"); }
                i += 1;
                val = argv[i];
            }
            if name == "o" { fl.out = val; }
            else if name == "O" {
                fl.oSet = true;
                fl.oSize = false;
                if val == "0" || val == "1" || val == "2" || val == "3" { fl.oLevel = int(val.byteAt(0)) - 48; }
                else if val == "g" { fl.oLevel = 1; }
                else if val == "s" || val == "z" {
                    fl.oLevel = 2;
                    fl.oSize = true;
                } else {
                    flagError(cmd, "invalid value \"{val}\" for flag -O: unknown optimization level \"{val}\" (0, 1, 2, 3, s or g)");
                }
            }
            else if name == "target" { fl.target = val; }
            else if name == "arch" { fl.arch = val; }
            else if name == "entry" { fl.entry = val; }
            i += 1;
            continue;
        }
        if name == "h" || name == "help" {
            eprint("Usage of {cmd}:\n");
            os.exit(0);
        }
        flagError(cmd, "flag provided but not defined: -{name}");
    }
    while i < argv.len() {
        ref fl.args.push(argv[i]);
        i += 1;
    }
    fl
}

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
    }
    p.g = p.g || fl.g;
    p.unchecked = fl.unchecked;
    p
}

// hostOS is runtime.GOOS: this program is built per OS.
fn hostOS() : str {
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

fn parseTarget(view str s, ref str err) : str {
    let t = s.toLower();
    if t == "" {
        let h = hostOS();
        if h == "windows" || h == "darwin" { return h; }
        return "linux";
    }
    if t == "linux" { return "linux"; }
    if t == "windows" || t == "win" { return "windows"; }
    if t == "macos" || t == "darwin" || t == "mac" { return "darwin"; }
    err = "unknown target \"{s}\" (linux, windows or macos)";
    ""
}

fn targetName(view str t) : str {
    if t == "darwin" { return "macOS"; }
    if t == "windows" { return "Windows"; }
    "Linux"
}

fn parseArch(view str s, view str target, ref str err) : str {
    let a = s.toLower();
    if a == "" { return "amd64"; }
    if a == "amd64" || a == "x86-64" || a == "x86_64" || a == "x64" { return "amd64"; }
    if a == "arm64" || a == "aarch64" {
        if target != "linux" {
            err = "--arch arm64 builds Linux executables only so far (not {targetName(target)})";
            return "";
        }
        return "arm64";
    }
    err = "unknown architecture \"{s}\" (amd64 or arm64)";
    ""
}

fn archName(view str a) : str { if a == "arm64" { "arm64" } else { "x86-64" } }

fn canRun(view str target, view str arch) : bool { hostOS() == target && arch == "amd64" }

fn baseName(view str p) : str {
    let i = util.lastByte(p, 47);
    if i >= 0 { return p.sub(i + 1, p.len()); }
    "{p}"
}

fn dirName(view str p) : str {
    let i = util.lastByte(p, 47);
    if i > 0 { return p.sub(0, i); }
    if i == 0 { return "/"; }
    "."
}

fn exeName(view str file, view str target) : str {
    var n = baseName(file);
    if n.endsWith(".bi") { n = n.sub(0, n.len() - 3); }
    if target == "windows" { n = "{n}.exe"; }
    n
}

fn isTTY() : bool { unsafe { core.isatty(2) != 0 } }

// stdDir is $BIC_STD, a std directory to read instead of the embedded
// sources (for working on std); "" for the embedded ones.
fn stdDir() : str { os.env("BIC_STD") ?? "" }

// ---------------------------------------------------------------- main

fn main() {
    let argv = os.args();
    if argv.len() < 2 {
        eprint(USAGE);
        os.exit(2);
    }
    let cmd = argv[1];
    var rest = List<str>();
    var i = 2;
    while i < argv.len() {
        ref rest.push(argv[i]);
        i += 1;
    }
    if cmd == "bindgen" { os.exit(bindgen.bindgenMain(rest)); }
    if cmd == "fmt" || cmd == "lsp" || cmd == "install" || cmd == "uninstall" || cmd == "upgrade" {
        eprint("bic {cmd}: not ported yet\n");
        os.exit(2);
    }
    if cmd == "version" || cmd == "--version" || cmd == "-v" {
        print("bic {version.VERSION}");
        print("profiles: default {profileStr(profileNamed("default"))}, --debug {profileStr(profileNamed("debug"))}, --release {profileStr(profileNamed("release"))}");
        return;
    }
    if cmd == "help" || cmd == "-h" || cmd == "--help" {
        print(USAGE.sub(0, USAGE.len() - 1));
        return;
    }
    let fl = parseFlags(cmd, rest);
    if fl.args.len() < 1 {
        eprint(USAGE);
        os.exit(2);
    }
    var err = "";
    let prof = pickProfile(fl, ref err);
    if err != "" { die(err); }
    let target = parseTarget(fl.target, ref err);
    if err != "" { die(err); }
    let arch = parseArch(fl.arch, target, ref err);
    if err != "" { die(err); }
    var gui = fl.gui;
    if fl.app && target == "windows" { gui = true; }
    let file = fl.args[0];
    let tty = isTTY();
    let interpret = cmd == "run" && (fl.interp || !canRun(target, arch));
    if interpret && !fl.interp && tty {
        eprint("bic: {hostOS()}/amd64 can't run {targetName(target)} {archName(arch)} code; interpreting {file}\n");
    }
    var stdOS = target;
    if interpret { stdOS = "linux"; }

    // compile (Go's compiler.CompileFile)
    var c = checker.newChecker(ast.newAst(), stdDir(), stdOS);
    if c.stdDir == "" {
        var paths = List<str>();
        var srcs = List<str>();
        var k = 0;
        while k < stdpack.count() {
            ref paths.push(stdpack.path(k));
            ref srcs.push(stdpack.source(k));
            k += 1;
        }
        ref c.useEmbeddedStd(paths, srcs);
    }
    c.noLint = fl.noLint;
    c.noChecks = prof.unchecked;
    c.debug = prof.g;
    let src = fs.readText(file);
    if src.isErr() {
        eprint("{file}:0:0: error: open {file}: no such file or directory\n1 error(s)\n");
        os.exit(1);
    }
    let timing = (os.env("BIC_TIME") ?? "") != "";
    var t0 = core.nowNanos();
    ref c.loadMain(file, src.or(""));
    if timing { t0 = phase("parse", t0); }
    if !c.hasErrors() { ref c.checkAll(); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    if timing { t0 = phase("check", t0); }
    var m = ir.newModule();
    if !c.hasErrors() {
        var L = lower.newLower(c);
        if prof.unchecked { L.checks = false; }
        if prof.g { L.debug = true; }
        ref L.lowerModule();
        if timing { t0 = phase("lower", t0); }
        c = mem.take(L.c);
        m = mem.take(L.m);
        if !c.hasErrors() {
            let verr = verify.verifyModule(m);
            if verr != "" {
                ref c.errf(-1, "internal compiler error: {verr}");
            }
        }
    }
    let msg = c.formatDiagsColor(tty);
    if msg != "" { eprint(msg); }
    if c.hasErrors() {
        eprint("{c.errors} error(s)\n");
        os.exit(1);
    }
    if cmd == "check" { return; }
    if cmd == "shader" {
        eprint("bic shader: not ported yet\n");
        os.exit(2);
    }
    if prof.level > 0 {
        var oc = opt.newCtx(mem.take(m), prof.level, prof.size);
        let e = opt.optimizeWith(ref oc, prof.level);
        if e != "" {
            eprint("optimizer: {e}\n");
            os.exit(1);
        }
        m = mem.take(oc.m);
        if timing { t0 = phase("optimize", t0); }
    }
    if cmd == "ir" {
        print(irp.moduleString(m).trimEnd());
        return;
    }
    if cmd == "run" {
        if interpret {
            eprint("bic: the IR interpreter is not ported yet\n");
            os.exit(2);
        }
        var exe = fl.out;
        var tmpDir = "";
        if exe == "" {
            tmpDir = "{os.env("TMPDIR") ?? "/tmp"}/bic-run{unsafe { getpid() }}";
            match fs.makeDir(tmpDir) { Ok(_) => {}, Err(_) => {} }
            exe = "{tmpDir}/{exeName(file, target)}";
        }
        writeExe(ref m, exe, prof, target, arch, gui);
        var argvRun = List<str>();
        ref argvRun.push(exe);
        var k = 1;
        while k < fl.args.len() {
            ref argvRun.push(fl.args[k]);
            k += 1;
        }
        var po = process.Options {};
        let dir = absDir(dirName(file));
        let old = os.env("LD_LIBRARY_PATH") ?? "";
        ref po.setEnv("LD_LIBRARY_PATH", if old == "" { dir } else { "{dir}:{old}" });
        var code = 1;
        match process.start(argvRun, po) {
            Ok(ch) => {
                match ch.wait() {
                    Ok(es) => { code = es.code ?? 1; },
                    Err(_) => {},
                }
            },
            Err(_) => { eprint("fork/exec {exe}: no such file or directory\n"); },
        }
        if tmpDir != "" {
            match fs.remove(exe) { Ok(_) => {}, Err(_) => {} }
            match fs.remove(tmpDir) { Ok(_) => {}, Err(_) => {} }
        }
        os.exit(code);
    }
    if cmd == "build" {
        var exe = fl.out;
        if exe == "" { exe = exeName(file, target); }
        writeExe(ref m, exe, prof, target, arch, gui);
        if timing { phase("backend", t0); }
        return;
    }
    eprint("unknown command \"{cmd}\"\n{USAGE}");
    os.exit(2);
}

fn die(view str msg) : never {
    eprint("bic: {msg}\n");
    os.exit(2);
}

fn absDir(view str d) : str {
    if d.startsWith("/") { return "{d}"; }
    let wd = os.env("PWD") ?? ".";
    if d == "." { return wd; }
    "{wd}/{d}"
}

// writeExe compiles the IR module to a native executable (Go's writeExe).
fn writeExe(ref ir.Module m, view str path, view Profile p, view str target, view str arch, bool gui) {
    var opts = backend.defaultOptions();
    opts.optLevel = p.level;
    opts.size = p.size;
    opts.framePointer = framePointers(p);
    opts.debugInfo = p.g;
    opts.os = target;
    opts.arch = arch;
    opts.name = baseName(path);
    opts.gui = gui;
    opts.compDir = os.env("PWD") ?? "";
    let img = backend.compile(ref m, opts);
    if fs.writeBytes(path, img).isErr() {
        eprint("codegen: open {path}: cannot write\n");
        os.exit(1);
    }
    match fs.setExecutable(path) { Ok(_) => {}, Err(_) => {} }
}

extern c fn getpid() : i32;

fn phase(view str name, int t0) : int {
    let t = core.nowNanos();
    eprint("{name}: {(t - t0) / 1000000} ms\n");
    t
}
