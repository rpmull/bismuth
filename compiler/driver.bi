// driver: the bic command (a port of cmd/bic/main.go, profile.go and
// codegen.go) on top of the ported checker, lowering, optimizer and
// backend. Until it replaces bic.bi (the subset compiler that keeps the
// bootstrap fixed point) it is built as its own program.

import minstall.fpath;
import util;
import ast;
import checker;
import ccall;
import sbuild;
import lower;
import bindgen;
import xlang;
import srcfmt;
import tsgen;
import minstall.bicinstall;
import minstall.osys;
import mbe.arm64_emit;
import mbe.arm64_isel;
import dlls;
import mlsp.server as lspserver;
import mbimake.make as bimake;
import compat;
import memtrim;
import app;
import drvlib;
import stdpack;
import version;
import mir.ir;
import mir.interp;
import mir.scalarize;
import mshader.sir;
import shaderbin;
import mir.verify;
import mir.print as irp;
import mopt.opt;
import mbe.backend;
import mwasm.web;
import mesp.esp;
import mesp.chip;
import std.io.fs;
import std.os;
import std.os.process;
import std.os.signal;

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
  bic ts    [-o file.d.ts] file.bi   write TypeScript declarations for the
                                types marked @ts, as std.encoding.json writes them
  bic fmt   [-w|-l|--check] [paths...]   format source (stdin without paths)
  bic bindgen [flags] header.h   write Bismuth declarations for a C header
  bic transpile [flags] [dir]    transpile C, C++, Go or Rust to optimized Bismuth
                                (--lang; aliases c2bi, cpp2bi, go2bi, rs2bi)
  bic lsp                       run the language server (bils) on stdio
  bic make [args...]            run bimake, the build tool for a project's
                                BiMakeLists.txt (bic make --help; docs/bimake.md)
  bic install | uninstall | upgrade   put the toolchain on PATH, update it, remove it
                                (bic install --help)
  bic version                   this bic's version and the installed one's

flags (before or after the file; for run, what follows the file is the program's):
  -o path      output file (default: file name without .bi, plus .exe for Windows)
  --debug      debug profile: -Og -g (no inlining, frame pointers, all checks)
  --release    release profile, the same as the default: -O2 with all checks
  -O0 .. -O3   optimization level (also -O 2); -O0 compiles fastest
  -Os          optimize for size; -Og: for debugging (cleanups only, no inlining)
  -g           debug information (DWARF; a .pdb beside Windows executables)
               and frame pointers
  --target os  linux, windows, macos, web, uefi, osmx, or an ESP32 chip:
               esp32, esp32s3, esp32c3, esp32c6 or esp32h2 (default: this
               machine's);
               web writes NAME.wasm, NAME.js (the loader and runtime) and
               NAME.html, and run runs it under node (docs/tooling.md);
               uefi writes NAME.efi, an EFI application (docs/uefi.md); a chip
               writes NAME.bin, the image to flash, and NAME.elf, or with
               --library NAME.o for an ESP-IDF project (docs/esp32.md)
  --arch cpu   amd64 (x86-64) or arm64 (AArch64: Linux, macOS, UEFI and
               OSMX); the default is arm64 on arm64 Linux, Apple Silicon
               and arm64 OSMX building for this machine, and amd64
               elsewhere
  --unchecked  drop bounds/division/conversion checks (best-case C speed)
  --interp     run with the IR interpreter instead of native code
  --allocator a  c (the C library's malloc, the default) or bismuth
               (BismuthAllocator, for threaded programs): what every
               allocation calls, unless a struct is marked @allocator
  --stack n    an ESP32 program's main stack, in bytes or as 32k (default 16k)
  --no-lint    silence naming-convention warnings
  --gui        Windows: a GUI program, started without a console window
  --link-static file   link a C object (.o) or archive (.a) into the program,
               for its extern c fns (repeatable; docs/c-interop.md; for
               --target web, clang --target=wasm32 -c objects)
  --link-js file   --target web: JavaScript the runtime takes in, which
               sets env.NAME to a function for an extern c fn (repeatable)
  --library    build: a shared library (libNAME.so on Linux, NAME.dll on
               Windows) whose export c fns are its symbols, for a program
               to load (std.interop.dl); no main needed
  -I dir       also look in dir for the program's own imports, after the
               main file's directory (repeatable); then BIC_PATH's
               directories, and on OSMX the system's own (/usr/include/osmx)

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
executables are x86-64. Linux and macOS ones are x86-64 or arm64 (the
default on an arm64 Linux machine and on Apple Silicon); the arm64 backend
compiles most but not all programs: run uses the interpreter for the rest,
and wherever this machine can't run the target's code.
";

// ---------------------------------------------------------------- flags

// The profiles, the flags and writeExe are in drvlib.bi.

fn flagError(view str cmd, view str msg) : never {
    ew("{msg}\nUsage of {cmd}:\n");
    os.exit(2);
}

// parseFlags is drvlib.parseFlags with the flag package's way out: a bad
// flag prints the error and the usage and exits with 2; -h prints the
// usage and exits.
// Only run stops at the file: what follows it is the program's. The other
// commands read flags after the file too, and take one file.
fn parseFlags(view str cmd, view List<str> argv) : drvlib.Flags {
    var err = "";
    let fl = if cmd == "run" { drvlib.parseFlags(argv, ref err) } else { drvlib.parseFlagsAnywhere(argv, ref err) };
    if err != "" { flagError(cmd, err); }
    if cmd != "run" && fl.args.len() > 1 && !fl.help { flagError(cmd, "bic {cmd} takes one file; unexpected argument {fl.args[1]}"); }
    if fl.help {
        ew("Usage of {cmd}:\n");
        os.exit(0);
    }
    fl
}

// hostOS is runtime.GOOS: this program is built per OS.
fn hostOS() : str {
    if os.OS == "osmx" || os.OS == "osmium" { return "osmx"; }
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

// OSMX_MODULES: where OSMX installs its own modules (lib.os, abi.sys), so a
// program written on it finds them as the system's programs do
const OSMX_MODULES = "/usr/include/osmx";

// importPath: the directories searched for a program's imports after its
// -I ones: BIC_PATH's (separated by ':', ';' on Windows), then on an OSMX
// host its system modules
fn importPath(view str host) : List<str> {
    var List<str> out = [];
    let sep = host == "windows" ? ";" : ":";
    for d in (os.env("BIC_PATH") ?? "").split(sep) {
        if d.trim() != "" { ref out.push(d.trim()); }
    }
    if host == "osmx" && fs.exists(OSMX_MODULES) && !out.contains(OSMX_MODULES) { ref out.push(OSMX_MODULES); }
    out
}

fn parseTarget(view str s, ref str err) : str {
    let t = s.toLower();
    if t == "" {
        let h = hostOS();
        if h == "windows" || h == "darwin" || h == "osmx" { return h; }
        return "linux";
    }
    if t == "linux" { return "linux"; }
    if t == "windows" || t == "win" { return "windows"; }
    if t == "macos" || t == "darwin" || t == "mac" { return "darwin"; }
    if t == "web" || t == "wasm" || t == "wasm32" || t == "browser" { return "web"; }
    if t == "uefi" || t == "efi" { return "uefi"; }
    if t == "osmx" || t == "osmium" { return "osmx"; }
    if chip.find(t) != null { return "esp"; }
    if t == "esp" { err = "--target esp: name the chip: esp32, esp32s3, esp32c3, esp32c6 or esp32h2"; } else {
        err = "unknown target \"{s}\" (linux, windows, macos, web, uefi, osmx, or a chip: esp32, esp32s3, esp32c3, esp32c6 or esp32h2)";
    }
    ""
}

fn targetName(view str t) : str {
    if t == "darwin" { return "macOS"; }
    if t == "windows" { return "Windows"; }
    if t == "web" { return "web"; }
    if t == "uefi" { return "UEFI"; }
    if t == "osmx" { return "OSMX"; }
    if t == "esp" { return "ESP32"; }
    "Linux"
}

// chipArch is the ESP32 chip's own architecture, for target esp.
fn parseArch(view str s, view str target, view str chipArch, ref str err) : str {
    let a = s.toLower();
    if target == "web" {
        if a == "" || a == "wasm32" || a == "wasm" { return "wasm32"; }
        err = "--target web builds wasm32 (not {s})";
        return "";
    }
    if target == "esp" {
        if a != "" && a != chipArch { err = "--arch {s}: the chip --target names has {chipArch} code"; }
        return chipArch;
    }
    if a == "" {
        // arm64 code for this machine; x86-64 for any other
        if osys.hostArch() == "arm64" && hostOS() == target && (target == "linux" || target == "darwin" || target == "osmx") { return "arm64"; }
        return "amd64";
    }
    if a == "amd64" || a == "x86-64" || a == "x86_64" || a == "x64" { return "amd64"; }
    if a == "arm64" || a == "aarch64" {
        if target == "windows" {
            err = "--arch arm64 builds Linux and macOS executables only so far (not Windows)";
            return "";
        }
        return "arm64";
    }
    err = "unknown architecture \"{s}\" (amd64 or arm64)";
    ""
}

fn archName(view str a) : str { if a == "arm64" || a == "wasm32" || a == "xtensa" || a == "riscv32" { a } else { "x86-64" } }

fn canRun(view str target, view str arch) : bool {
    if hostOS() != target { return false; }
    let h = osys.hostArch();
    h == arch || (target == "darwin" && arch == "amd64" && h == "arm64")
}

// lastSep is where p's last path separator is: "/", and on Windows "\"
// too (a path as Windows writes it, "C:\dir\main.bi"); -1 for none.
fn lastSep(view str p) : int {
    var i = util.lastByte(p, 47);
    if hostOS() == "windows" {
        let j = util.lastByte(p, 92);
        if j > i { i = j; }
    }
    i
}

fn baseName(view str p) : str {
    let i = lastSep(p);
    if i >= 0 { return p.sub(i + 1, p.len()); }
    "{p}"
}

fn dirName(view str p) : str {
    let i = lastSep(p);
    // a drive's root keeps its separator: "C:\main.bi" is in "C:\", not "C:"
    if i == 2 && p.byteAt(1) == 58 { return p.sub(0, 3); }
    if i > 0 { return p.sub(0, i); }
    if i == 0 { return p.sub(0, 1); }
    "."
}

// removeRunDir deletes bic run's temporary directory and what the build
// wrote into it (the executable, and on Windows any files beside it).
// fs.remove only unlinks files, so it left the directory behind (#316).
fn removeRunDir(view str dir) {
    if dir == "" { return; }
    match fs.removeAll(dir) { Ok(_) => {}, Err(_) => {} }
}

// sweepRunDirs removes bic-run folders in the temp folder that a bic run
// killed from outside (SIGKILL, a cancelled CI job) left behind (#630):
// those over a day old whose bic, named in bic-run-<pid>-<n>, is gone.
// Folders from older bics (bic-run<n>) carry no pid and go by age alone;
// ones another user owns stay, as removeAll can't touch them.
fn sweepRunDirs() {
    let tmp = osys.tempDir();
    let names = match fs.listDir(tmp) { Ok(ns) => ns, Err(_) => { return; } };
    let cutoff = core.unixNanos() - 86400 * 1000000000;
    for n in names {
        if !n.startsWith("bic-run") { continue; }
        let p = "{tmp}/{n}";
        let fi = match fs.lstat(p) { Ok(f) => f, Err(_) => { continue; } };
        if !fi.isDir() || fi.mtimeNanos > cutoff { continue; }
        if n.startsWith("bic-run-") {
            let rest = n.sub(8, n.len());
            let dash = rest.find("-") ?? 0;
            if dash > 0 {
                let owner = rest.sub(0, dash).parseInt().or(0);
                if owner > 0 && unsafe { osys.pidAlive(owner) } { continue; }
            }
        }
        removeRunDir(p);
    }
}

// forwardStops passes a SIGTERM or SIGHUP that reaches bic run on to the
// program it runs, so bic outlives it and removes its folder (#630). A
// Ctrl-C at a terminal reaches both already; bic only stays alive for it.
fn forwardStops(Chan<int> sigs, process.Child ch) {
    for sig in sigs {
        if sig == signal.INT { continue; }
        match ch.terminate() { Ok(_) => {}, Err(_) => {} }
    }
}

// espBuild compiles and links m for the chip c: NAME.elf, for espflash and
// debuggers, and NAME.bin, the application image esptool writes; with
// --library NAME.o, for an ESP-IDF project to link.
fn espBuild(ref ir.Module m, view chip.Chip c, view drvlib.Profile prof, view drvlib.Flags fl, view str file, bool run) : int {
    let name = exeName(file, "linux");
    var o = esp.Options { chip: c, level: prof.level, name: name, version: fl.af.version, object: fl.library, stack: fl.stack };
    o.dump = (os.env("BIC_MIR") ?? "") != "";
    let r = esp.compile(ref m, o);
    if r.err != "" {
        ew("codegen: {r.err}\n");
        return 1;
    }
    if fl.library {
        let out = if fl.out == "" { "{name}.o" } else { fl.out };
        return putFile(out, r.elf);
    }
    var base = fl.out;
    if base.endsWith(".elf") || base.endsWith(".bin") { base = base.sub(0, base.len() - 4); }
    if base == "" { base = name; }
    if run { return espRun(c, r.elf, name); }
    if putFile("{base}.elf", r.elf) != 0 { return 1; }
    if r.image.len() > 0 && putFile("{base}.bin", r.image) != 0 { return 1; }
    if !c.flat { print("{base}.bin: {r.image.len()} bytes of flash; {r.iram + r.data + r.bss} bytes of memory ({r.iram} code, {r.data + r.bss} variables), {r.ram} left for the heap"); }
    0
}

// espMissing is a note on the std modules with errors: they have a part per
// operating system, and none for a chip.
fn espMissing(view checker.Checker c, view str title) : str {
    var mods = List<str>();
    for i in 0..c.dMsg.len() {
        let f = c.dFile[i];
        if c.dWarn[i] || !f.startsWith("std/") || f.startsWith("std/core/") { continue; }
        let m = f.sub(0, f.rfind("/") ?? 3).replace("/", ".");
        if !mods.contains(m) { ref mods.push(m); }
    }
    if mods.len() == 0 { return ""; }
    "note: {mods.join(", ")} need{if mods.len() == 1 { "s" } else { "" }} an operating system: no part of std for the {title} has what this program uses of {if mods.len() == 1 { "it" } else { "them" }} (docs/esp32.md)\n"
}

fn putFile(view str path, view List<u8> data) : int {
    if fs.writeBytes(path, data).isErr() {
        ew("bic: open {path}: cannot write\n");
        return 1;
    }
    0
}

// espRun runs a program built for one of QEMU's machines (the tests'), or
// has espflash write it to the board on USB and show what it prints.
fn espRun(view chip.Chip c, view List<u8> elf, view str name) : int {
    var dir = "";
    osys.mkdirTemp("", "bic-run-{osys.pid()}-", ref dir);
    let exe = "{dir}/{name}.elf";
    if putFile(exe, elf) != 0 { return 1; }
    let List<str> argv = if !c.flat {
        ["espflash", "flash", "--monitor", "--chip", c.name, exe]
    } else if c.name == "qemurv32" {
        ["qemu-system-riscv32", "-M", "virt", "-m", "128M", "-bios", "none", "-nographic", "-monitor", "none", "-serial", "stdio", "-device", "loader,file={exe},cpu-num=0"]
    } else {
        ["qemu-system-xtensa", "-M", "sim", "-cpu", "de233_fpu", "-m", "128M", "-semihosting", "-nographic", "-monitor", "none", "-serial", "stdio", "-device", "loader,file={exe},cpu-num=0"]
    };
    var code = 1;
    match process.start(argv, process.Options {}) {
        Ok(ch) => { code = waitCode(ch); },
        Err(_) => { ew(if c.flat { "bic: {argv[0]} is not installed\n" } else { "bic: bic run --target {c.name} writes the program to a board with espflash, which is not installed (cargo install espflash); bic build writes the .bin for esptool (docs/esp32.md)\n" }); },
    }
    removeRunDir(dir);
    code
}

// waitCode waits for the program bic run started: its exit code, 255 when
// a signal ended it.
fn waitCode(view process.Child ch) : int {
    match ch.wait() {
        Ok(es) => es.code ?? 255,
        Err(_) => 1,
    }
}

fn exeName(view str file, view str target) : str {
    var n = baseName(file);
    if n.endsWith(".bi") { n = n.sub(0, n.len() - 3); }
    if target == "windows" { n = "{n}.exe"; }
    if target == "uefi" { n = "{n}.efi"; }
    n
}

// libName is a shared library's default file name: libNAME.so, NAME.dll.
fn libName(view str file, view str target) : str {
    var n = baseName(file);
    if n.endsWith(".bi") { n = n.sub(0, n.len() - 3); }
    if target == "windows" { return "{n}.dll"; }
    "lib{n}.so"
}

// runWeb is bic run --target web: the program built to a temporary
// folder and run by node (Node.js 22 or later; $BIC_NODE names another).
fn runWeb(ref ir.Module m, view str file, view str out, view List<str> progArgs, view drvlib.Statics st, view List<str> jsFlags) : int {
    var tmpDir = "";
    var js = out;
    if js == "" {
        sweepRunDirs();
        osys.mkdirTemp("", "bic-run-{osys.pid()}-", ref tmpDir);
        js = "{tmpDir}/{exeName(file, "linux")}.js";
    } else if !js.endsWith(".js") && !js.endsWith(".mjs") {
        js = "{js}.js";
    }
    var objs = List<str>();
    var jsl = List<str>();
    var werr = drvlib.webInputs(m, st, jsFlags, ref objs, ref jsl);
    if werr == "" { werr = web.write(ref m, web.pathsFor(js), exeName(file, "linux"), objs, jsl); }
    if werr != "" {
        ew("codegen: {werr}\n");
        removeRunDir(tmpDir);
        return 1;
    }
    let node = os.env("BIC_NODE") ?? "node";
    // --no-liftoff: V8 runs a function called once (main, with the loops
    // the optimizer inlined into it) in its baseline compiler for good, as
    // it can't replace a running frame; optimized from the start, loop-heavy
    // programs run up to 2.4 times faster (bench/matmul, nbody, mandel)
    var List<str> argv = [node, "--no-liftoff", "--stack-size=4000", "--wasm-stack-switching-stack-size=8000", "--no-warnings", js];
    ref argv.append(progArgs);
    var code = 1;
    match process.start(argv, process.Options {}) {
        Ok(ch) => { code = waitCode(ch); },
        Err(_) => { ew("bic: bic run --target web runs the program with node (Node.js 22 or later), which isn't on PATH; $BIC_NODE may name it, or open {exeName(file, "linux")}.html from bic build --target web in a browser\n"); },
    }
    removeRunDir(tmpDir);
    code
}

fn isTTY() : bool { unsafe { core.isatty(2) != 0 } }

// runArgv is an interpreted program's argv: the source file in place of
// an executable's path, then the program's arguments.
fn runArgv(str file, view List<str> progArgs) : List<str> {
    var List<str> a = [file];
    ref a.append(progArgs);
    a
}

// stdDir is $BIC_STD, a std directory to read instead of the embedded
// sources (for working on std); "" for the embedded ones.
fn stdDir() : str { os.env("BIC_STD") ?? "" }

// ---------------------------------------------------------------- main

fn main() {
    let argv = os.args();
    if argv.len() < 2 {
        ew(USAGE);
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
    if xlang.langOfCommand(cmd) != "" { os.exit(xlang.transpileMain(cmd, rest)); }
    if cmd == "fmt" { os.exit(srcfmt.fmtMain(rest)); }
    if cmd == "install" || cmd == "uninstall" || cmd == "upgrade" { os.exit(bicinstall.installMain(cmd, rest)); }
    if cmd == "lsp" { os.exit(lspserver.lspMain(rest, "")); }
    if cmd == "make" || cmd == "bimake" {
        let rc = bimake.bimakeMain(rest);
        core.flushStdout();
        os.exit(rc);
    }
    if cmd == "version" || cmd == "--version" || cmd == "-v" {
        print("bic {version.VERSION}");
        bicinstall.printInstalled(version.VERSION);
        print("profiles: default {drvlib.profileStr(drvlib.profileNamed("default"))}, --debug {drvlib.profileStr(drvlib.profileNamed("debug"))}, --release {drvlib.profileStr(drvlib.profileNamed("release"))}");
        return;
    }
    if cmd == "help" || cmd == "-h" || cmd == "--help" {
        printRaw(USAGE);
        return;
    }
    let fl = parseFlags(cmd, rest);
    if fl.args.len() < 1 {
        ew(USAGE);
        os.exit(2);
    }
    var err = "";
    let prof = drvlib.pickProfile(fl, ref err);
    if err != "" { die(err); }
    let target = parseTarget(fl.target, ref err);
    if err != "" { die(err); }
    let board = if target == "esp" { chip.find(fl.target) } else { null };
    let arch = parseArch(fl.arch, target, if board != null { chip.archOf(board) } else { "" }, ref err);
    if err != "" { die(err); }
    if board != null && fl.linkStatic.len() > 0 { die("--link-static: a program for a chip takes no C objects; build --library, and link both in an ESP-IDF project (docs/esp32.md)"); }
    if board != null && fl.allocator != "" { die("--allocator={fl.allocator}: a chip has too little memory for it"); }
    let aerr = app.check(fl.af, cmd, target, hostOS());
    if aerr != "" { die(aerr); }
    var gui = fl.gui;
    if fl.app && target == "windows" { gui = true; }
    let file = fl.args[0];
    let tty = isTTY();
    let interpret = cmd == "run" && (fl.interp || (!canRun(target, arch) && target != "web" && board == null));
    if interpret && !fl.interp && tty {
        ew("bic: {hostOS()}/{osys.hostArch()} can't run {targetName(target)} {archName(arch)} code; interpreting {file}\n");
    }
    var stdOS = target;
    var stdArch = arch;
    if interpret {
        stdOS = "linux";
        stdArch = "amd64";
    }

    // compile (Go's compiler.CompileFile)
    var c = checker.newChecker(ast.newAst(), stdDir(), stdOS);
    c.arch = stdArch;
    if board != null {
        c.chip = board.name;
        c.library = fl.library;
    }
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
    for d in fl.includes { ref c.userPath.push(fpath.toSlash(checker.absDir(d))); }
    for d in importPath(hostOS()) { ref c.userPath.push(fpath.toSlash(checker.absDir(d))); }
    if fl.library {
        if cmd == "run" { die("a --library build is loaded by a program, not run: bic build --library {file}"); }
        if target == "darwin" { die("--library writes a .so on Linux and a .dll on Windows; macOS .dylib output is not supported yet"); }
        if target == "uefi" || target == "osmx" { die("--target {target} builds a standalone executable, not a library: drop --library"); }
    }
    if target == "uefi" && cmd == "run" { die("an EFI application runs under UEFI firmware, not here: bic build --target uefi {file}, then boot it (docs/uefi.md)"); }
    c.soft = true;
    c.noChecks = prof.unchecked;
    c.debug = prof.g;
    c.shBinModes = shaderbin.modes(stdOS, cmd == "shader");
    let src = fs.readText(file);
    if src.isErr() {
        ew("{file}:0:0: error: open {file}: no such file or directory\n1 error(s)\n");
        os.exit(1);
    }
    let timing = (os.env("BIC_TIME") ?? "") != "";
    var t0 = core.nowNanos();
    ref c.loadMain(file, src.or(""));
    if timing { t0 = phase("parse", t0); }
    if !c.hasErrors() { ref c.checkAll(); }
    if cmd == "ts" { os.exit(tsMain(ref c, file, fl.out, tty)); }
    if !c.hasErrors() { sbuild.checkShaders(ref c); }
    if cmd == "shader" && !c.hasErrors() { sbuild.checkPackageLimits(ref c, fl.entry); }
    // --interp runs with the C library's heap
    if !interpret { c.allocOpt = fl.allocator; }
    // the web has no C heap: Bismuth's allocator, on pages the runtime maps
    if target == "web" && fl.allocator == "" { c.allocOpt = "web"; }
    if !c.hasErrors() && !interpret { ccall.checkAllocator(ref c); }
    if timing { t0 = phase("check", t0); }
    var m = ir.newModule();
    if !c.hasErrors() {
        var L = lower.newLower(ref c);
        if prof.unchecked { L.checks = false; }
        L.library = fl.library;
        if prof.g { L.debug = true; }
        ref L.lowerModule();
        if timing { t0 = phase("lower", t0); }
        c = mem.take(L.c);
        m = mem.take(L.m);
        // a program to build or run starts at main (the backend needs it)
        if !c.hasErrors() && m.entry == "" && (cmd == "build" || cmd == "run") && !fl.library {
            ref c.errFile(file, "no fn main: there is nothing to run (add fn main() \{ ... \})");
        }
        if !c.hasErrors() {
            let verr = verify.verifyModule(m);
            if verr != "" {
                ref c.errf(-1, "internal compiler error: {verr}");
            }
        }
    }
    let msg = c.formatDiagsColor(tty);
    if msg != "" { ew(msg); }
    if c.hasErrors() && board != null { ew(espMissing(c, board.title)); }
    if c.hasErrors() {
        ew("{c.errorCount()} error(s)\n");
        os.exit(1);
    }
    if cmd == "check" { return; }
    if cmd == "shader" { os.exit(shaderMain(c, fl.out, fl.entry)); }
    // nothing below reads the checker (the AST, types and diagnostics):
    // free it before the optimizer and backend, which use the most memory
    if true { let done = mem.take(c); }
    var oc = opt.newCtx(mem.take(m), prof.level, prof.size);
    oc.og = prof.og;
    // SIMD vectors are lowered for x86-64 (SSE2, AVX2), arm64 (NEON) and
    // wasm32 (simd128: functions it cannot lower run as scalars)
    oc.vectorize = target != "esp";
    // BIC_VERIFY=1 checks the IR after every optimizer pass (slow: for
    // working on the optimizer)
    if (os.env("BIC_VERIFY") ?? "") != "" { oc.verify = true; }
    let e = opt.optimizeWith(ref oc, prof.level);
    if e != "" {
        ew("optimizer: {e}\n");
        os.exit(1);
    }
    m = mem.take(oc.m);
    memtrim.release();
    if timing { t0 = phase("optimize", t0); }
    opt.reportPasses(oc);
    if cmd == "ir" {
        printRaw(irp.moduleString(m));
        return;
    }
    if cmd == "run" {
        // the program's argv after its path: what follows the file
        var progArgs = List<str>();
        for k in 1..fl.args.len() { ref progArgs.push(fl.args[k]); }
        if interpret {
            // the interpreter keeps 16-byte vectors; I32X8 run as scalars
            scalarize.scalarizeWide(ref m);
            os.exit(interp.runInterp(m, runArgv(file, progArgs)));
        }
        if board != null { os.exit(espBuild(ref m, board, prof, fl, file, true)); }
        if target == "web" { os.exit(runWeb(ref m, file, fl.out, progArgs, drvlib.Statics { files: fl.linkStatic, srcDir: dirName(file) }, fl.linkJs)); }
        var exe = fl.out;
        var tmpDir = "";
        if exe == "" {
            sweepRunDirs();
            osys.mkdirTemp("", "bic-run-{osys.pid()}-", ref tmpDir);
            exe = "{tmpDir}/{exeName(file, target)}";
        }
        var once = prof;
        once.consume = true;    // m is not used after this build
        let werr = drvlib.writeExeWith(ref m, exe, once, target, arch, gui, fl.af, drvlib.Statics { files: fl.linkStatic, srcDir: dirName(file) });
        if werr != "" {
            if arm64_isel.isUnsupported(werr) {
                // the arm64 backend doesn't cover this program yet
                if tty { ew("bic: {werr}; interpreting {file}\n"); }
                removeRunDir(tmpDir);
                scalarize.scalarizeWide(ref m);
                os.exit(interp.runInterp(m, runArgv(file, progArgs)));
            }
            ew("codegen: {werr}\n");
            removeRunDir(tmpDir);
            os.exit(1);
        }
        if target == "windows" && hostOS() == "windows" {
            var extra = List<str>();
            ref extra.push(dirName(file));
            let miss = dlls.missingDLLs(exe, extra);
            if miss.len() > 0 {
                ew("bic: {baseName(file)} needs {checker.joinStrs(miss, ", ")}, which isn't beside {baseName(file)} or on PATH\n");
                ew(dlls.dllHelp(miss, file, file));
                removeRunDir(tmpDir);
                os.exit(1);
            }
        }
        var argvRun = List<str>();
        ref argvRun.push(exe);
        ref argvRun.append(progArgs);
        var po = process.Options {};
        let dir = absDir(dirName(file));
        let old = os.env("LD_LIBRARY_PATH") ?? "";
        ref po.setEnv("LD_LIBRARY_PATH", if old == "" { dir } else { "{dir}:{old}" });
        var code = 1;
        match process.start(argvRun, po) {
            Ok(ch) => {
                if tmpDir == "" || hostOS() == "osmx" {
                    code = waitCode(ch);
                } else {
                    // a folder to remove: outlive the program on a stop signal
                    var stops = List<int>();
                    ref stops.push(signal.TERM);
                    ref stops.push(signal.HUP);
                    ref stops.push(signal.INT);
                    let sigs = signal.listen(stops);
                    let fwd = spawn forwardStops(sigs.clone(), ch);
                    code = waitCode(ch);
                    sigs.close();
                    await fwd;
                }
            },
            Err(_) => {
                ew("fork/exec {exe}: no such file or directory\n");
                if target == "darwin" && arch == "amd64" && osys.hostArch() == "arm64" {
                    ew("bic: Apple Silicon runs x86-64 programs through Rosetta 2: softwareupdate --install-rosetta\n");
                }
            },
        }
        if code != 0 && target == "windows" && hostOS() == "windows" {
            // a name the DLL lacks fails the program in the loader, before
            // main, with no message (#318)
            var extra = List<str>();
            ref extra.push(dirName(file));
            let syms = dlls.missingSymbols(exe, extra);
            if syms.len() > 0 {
                ew("bic: {baseName(file)} could not start: Windows found no {checker.joinStrs(syms, ", no ")}\n");
            }
        }
        removeRunDir(tmpDir);
        os.exit(code);
    }
    if board != null && cmd == "build" { os.exit(espBuild(ref m, board, prof, fl, file, false)); }
    if cmd == "build" && target == "web" {
        if fl.library { die("--target web builds a program (the module exports its export fns too): drop --library"); }
        let out = if fl.out == "" { "{exeName(file, "linux")}.html" } else { fl.out };
        var objs = List<str>();
        var jsl = List<str>();
        var werr = drvlib.webInputs(m, drvlib.Statics { files: fl.linkStatic, srcDir: dirName(file) }, fl.linkJs, ref objs, ref jsl);
        if werr == "" { werr = web.write(ref m, web.pathsFor(out), exeName(file, "linux"), objs, jsl); }
        if werr != "" {
            ew("codegen: {werr}\n");
            os.exit(1);
        }
        if timing { phase("backend", t0); }
        return;
    }
    if cmd == "build" {
        var exe = fl.out;
        if fl.app && target == "darwin" {
            exe = app.bundlePath(fl.af, exe, file);
        } else if exe == "" {
            exe = if fl.library { libName(file, target) } else { exeName(file, target) };
        }
        var once = prof;
        once.consume = true;    // m is not used after this build
        once.library = fl.library;
        let werr = drvlib.writeExeWith(ref m, exe, once, target, arch, gui, fl.af, drvlib.Statics { files: fl.linkStatic, srcDir: dirName(file) });
        if werr != "" {
            ew("codegen: {werr}\n");
            if arm64_isel.isUnsupported(werr) { ew("bic: build with --arch amd64 for an x86-64 executable, or use bic run, which interprets it\n"); }
            os.exit(1);
        }
        if timing { phase("backend", t0); }
        // built, but Windows would stop it at start with a dialog: said here instead
        if target == "windows" && hostOS() == "windows" {
            let miss = dlls.missingDLLs(exe, List<str>());
            if miss.len() > 0 {
                ew("bic: note: {baseName(exe)} needs {checker.joinStrs(miss, ", ")} to start, and it isn't beside it or on PATH\n");
                ew(dlls.dllHelp(miss, exe, file));
            }
        }
        return;
    }
    ew("unknown command \"{cmd}\"\n{USAGE}");
    os.exit(2);
}

fn die(view str msg) : never {
    ew("bic: {msg}\n");
    os.exit(2);
}

fn absDir(view str d) : str {
    var err = "";
    let a = fpath.abs(d, ref err);
    if err != "" { return "{d}"; }
    a
}

fn phase(view str name, int t0) : int {
    let t = core.nowNanos();
    ew("{name}: {(t - t0) / 1000000} ms\n");
    t
}

// ---------------------------------------------------------------- bic ts

// tsMain writes the TypeScript declarations of a checked program's @ts
// types to out (stdout for ""); see tsgen.
fn tsMain(ref checker.Checker c, view str file, view str out, bool tty) : int {
    var text = "";
    if !c.hasErrors() { text = tsgen.generate(ref c, file); }
    let msg = c.formatDiagsColor(tty);
    if msg != "" { ew(msg); }
    if c.hasErrors() {
        ew("{c.errors} error(s)\n");
        return 1;
    }
    if text == "" {
        ew("bic: no struct, enum or type in {file} or the modules it imports is marked @ts\n");
        return 1;
    }
    if out == "" {
        printRaw(text);
        return 0;
    }
    if fs.write(out, text).isErr() {
        ew("bic: open {out}: cannot write\n");
        return 1;
    }
    0
}

// ---------------------------------------------------------------- bic shader

// shaderMain writes every shader stage of a checked program (or just
// entry) to dir as a shader package, <fn>.bishader, and as <fn>.spv,
// <fn>.metal, <fn>.hlsl and <fn>.wgsl (a port of cmd/bic/shader.go).
fn shaderMain(view checker.Checker c, view str dir0, view str entry) : int {
    let dir = if dir0 == "" { "." } else { "{dir0}" };
    if !makeDirAll(dir) {
        ew("bic: mkdir {dir}: cannot create directory\n");
        return 1;
    }
    var outs = List<int>();
    for o in c.shOuts {
        if entry == "" || o.m.name == entry { ref outs.push(indexOfOut(c, o.m.name)); }
    }
    // by name
    var i = 1;
    while i < outs.len() {
        let x = outs[i];
        var j = i - 1;
        while j >= 0 && checker.strLess(c.shOuts[x].m.name, c.shOuts[outs[j]].m.name) {
            outs[j + 1] = outs[j];
            j -= 1;
        }
        outs[j + 1] = x;
        i += 1;
    }
    if outs.len() == 0 {
        if entry != "" {
            ew("bic: no shader stage named {entry} (mark it @vertex, @fragment or @compute)\n");
        } else {
            ew("bic: no shader stages (functions marked @vertex, @fragment or @compute)\n");
        }
        return 1;
    }
    for oi in outs {
        let o = c.shOuts[oi];
        let base = if dir == "." { o.m.name } else { "{dir}/{o.m.name}" };
        var exts = List<str>();
        if !writeOut("{base}.bishader", shaderPackage(o)) { return 1; }
        ref exts.push("bishader");
        if !writeOut("{base}.spv", o.spirv) { return 1; }
        ref exts.push("spv");
        if o.spirvPlain.len() > 0 {
            if !writeOut("{base}.plain.spv", o.spirvPlain) { return 1; }
            ref exts.push("plain.spv");
        }
        if !writeOut("{base}.metal", o.msl.bytes()) { return 1; }
        ref exts.push("metal");
        if !writeOut("{base}.hlsl", o.hlsl.bytes()) { return 1; }
        ref exts.push("hlsl");
        if !writeOut("{base}.wgsl", o.wgsl.bytes()) { return 1; }
        ref exts.push("wgsl");
        if o.dxbc.len() > 0 {
            if !writeOut("{base}.dxbc", o.dxbc) { return 1; }
            ref exts.push("dxbc");
        }
        if o.metallib.len() > 0 {
            if !writeOut("{base}.metallib", o.metallib) { return 1; }
            ref exts.push("metallib");
        }
        print("{o.m.name}: {sir.stageName(o.m.stage)} stage, entry {o.m.entryName()} -> {base}.\{{checker.joinStrs(exts, ",")}}");
    }
    0
}

fn indexOfOut(view checker.Checker c, view str name) : int {
    var i = 0;
    while i < c.shOuts.len() {
        if c.shOuts[i].m.name == name { return i; }
        i += 1;
    }
    -1
}

fn writeOut(view str path, view List<u8> data) : bool {
    if fs.writeBytes(path, data).isErr() {
        ew("bic: open {path}: cannot write\n");
        return false;
    }
    true
}

fn makeDirAll(view str dir) : bool {
    if fs.listDir(dir).isOk() { return true; }
    let parent = dirName(dir);
    if parent != dir && parent != "." && parent != "/" && !makeDirAll(parent) { return false; }
    match fs.makeDir(dir) { Ok(_) => {}, Err(_) => {} }
    fs.listDir(dir).isOk()
}

fn putI32(ref List<u8> b, int v) {
    ref b.push(u8(v & 255));
    ref b.push(u8((v >> 8) & 255));
    ref b.push(u8((v >> 16) & 255));
    ref b.push(u8((v >> 24) & 255));
}

fn putBytes(ref List<u8> b, view List<u8> s) {
    putI32(ref b, s.len());
    for x in s { ref b.push(x); }
}

// shaderPackage is a stage as gfx.loadShader reads it (see
// cmd/bic/shader.go and std/gfx/shaderpack.bi).
fn shaderPackage(view sir.Out o) : List<u8> {
    var b = List<u8>();
    for x in "BISHADER".bytes() { ref b.push(x); }
    putI32(ref b, 3);
    putI32(ref b, o.m.stage);
    putBytes(ref b, o.m.name.bytes());
    putBytes(ref b, o.m.entryName().bytes());
    putBytes(ref b, o.spirv);
    putBytes(ref b, o.msl.bytes());
    putBytes(ref b, o.hlsl.bytes());
    putBytes(ref b, o.dxbc);
    putBytes(ref b, o.metallib);
    putI32(ref b, o.m.wg0);
    putI32(ref b, o.m.wg1);
    putI32(ref b, o.m.wg2);
    putI32(ref b, o.bufStride.len());
    var i = 0;
    while i < o.bufStride.len() {
        putI32(ref b, o.bufStride[i]);
        putI32(ref b, if o.bufInstance[i] { 1 } else { 0 });
        i += 1;
    }
    putI32(ref b, o.attrLocation.len());
    i = 0;
    while i < o.attrLocation.len() {
        putI32(ref b, o.attrLocation[i]);
        putI32(ref b, o.attrBuffer[i]);
        putI32(ref b, o.attrOffset[i]);
        putI32(ref b, o.attrFormat[i]);
        i += 1;
    }
    let binds = o.bindings();
    putI32(ref b, binds.len());
    for x in binds {
        putI32(ref b, o.m.bKind[x]);
        putI32(ref b, o.m.bSlot[x]);
        putI32(ref b, o.m.bSize[x]);
        putI32(ref b, o.m.bSet[x]);
        putI32(ref b, o.m.bBinding[x]);
        putI32(ref b, o.m.bMetal[x]);
        putI32(ref b, o.m.bHLSL[x]);
    }
    // version 2: what the stage needs of the device
    putBytes(ref b, o.spirvPlain);
    putI32(ref b, o.features);
    putI32(ref b, o.m.subgroupSize);
    putI32(ref b, o.m.wgBytes);
    putI32(ref b, o.coops.len() / 6);
    var k = 0;
    while k < o.coops.len() {
        for j in 0..6 { putI32(ref b, j < 3 ? o.coops[k + j] : sir.coopScalar(o.coops[k + j])); }
        k += 6;
    }
    // version 3: the WGSL (or its stub)
    putBytes(ref b, o.wgsl.bytes());
    b
}

// ew writes s to stderr as is (core's eprint adds a newline).
fn ew(view str s) {
    unsafe {
        core.flushStdout();
        core.writeAll(2, core.strData(s), core.strLen(s));
    }
}
