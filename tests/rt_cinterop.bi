// rt_cinterop: C interop (tests/cinterop_test.go): examples/particles
// uses checked-in bindings (gfx.bi, from bic bindgen) with @link("gfx"),
// so it builds for every target without a C compiler, and each image
// imports the target's file for the library. Static C code: an archive
// and objects built here with cc and linked into the program
// (tests/static), and OpenH264 built by bic (tests/h264).

import std.os;
import std.io.fs;
import rt;
import rt_bin;

fn particles(view rt.Ctx c) : str { "{c.root}/examples/particles/main.bi" }

fn testParticlesLibraryPerTarget(ref rt.Ctx c, ref rt.T t) {
    // Linux: libgfx.so, found beside the executable first ($ORIGIN)
    let limg = rt.crossBuild(ref c, ref t, particles(c), "linux");
    if limg == null { return; }
    let ef = rt_bin.parseElf(limg);
    if ef.err != "" {
        ref t.fatal(ef.err);
        return;
    }
    let libs = rt_bin.elfDyn(limg, ef, rt_bin.DT_NEEDED);
    if !rt_bin.hasStr(libs, "libgfx.so") { ref t.errorf("linux: libraries {libs}, want libgfx.so"); }
    let rp = rt_bin.elfDyn(limg, ef, rt_bin.DT_RUNPATH);
    if rp.len() != 1 || rp[0] != "$ORIGIN" { ref t.errorf("linux: RUNPATH {rp}, want $ORIGIN"); }

    // Windows: the gfx functions come from gfx.dll, the C library's from ucrt
    let wimg = rt.crossBuild(ref c, ref t, particles(c), "windows");
    if wimg == null { return; }
    let pf = rt_bin.parsePe(wimg);
    if pf.err != "" {
        ref t.fatal(pf.err);
        return;
    }
    let syms = rt_bin.peImports(wimg, pf);
    for want in ["InitWindow:gfx.dll", "LoadDefaultTexture:gfx.dll", "WindowShouldClose:gfx.dll", "malloc:ucrtbase.dll"] {
        if !rt_bin.hasStr(syms, want) { ref t.errorf("windows: missing import {want}"); }
    }

    // macOS: libgfx.dylib beside libSystem
    let mimg = rt.crossBuild(ref c, ref t, particles(c), "darwin");
    if mimg == null { return; }
    let mf = rt_bin.parseMacho(mimg);
    if mf.err != "" {
        ref t.fatal(mf.err);
        return;
    }
    if !rt_bin.hasStr(mf.libs, "libgfx.dylib") || !rt_bin.hasStr(mf.libs, "/usr/lib/libSystem.B.dylib") {
        ref t.errorf("macos: libraries {mf.libs}");
    }
}

// defaultCC is the C compiler bindgen and import c run: $CC, else cc.
fn defaultCC() : str {
    let cc = os.env("CC") ?? "";
    cc != "" ? cc : "cc"
}

// The checked-in bindings are what bic bindgen makes of gfx.h today
// (run as the file's header says, on a copy of gfx.h).
fn testParticlesBindingsUpToDate(ref rt.Ctx c, ref rt.T t) {
    if rt.lookPath(defaultCC()) == null {
        ref t.skip("no C compiler");
        return;
    }
    let want = rt.readText("{c.root}/examples/particles/gfx.bi");
    let h = rt.readText("{c.root}/examples/particles/gfx.h");
    if want == null || h == null {
        ref t.fatal("cannot read examples/particles/gfx.bi and gfx.h");
        return;
    }
    let dir = rt.tempDir(ref c);
    if !rt.writeText(ref t, "{dir}/gfx.h", h) { return; }
    var cm = rt.cmd([c.bic, "bindgen", "gfx.h", "-o", "gfx.bi"]);
    cm.dir = dir;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("bic bindgen gfx.h -o gfx.bi: {r.status()}\n{r.out}");
        return;
    }
    let gen = rt.readText("{dir}/gfx.bi") ?? "";
    if gen != want {
        ref t.errorf("examples/particles/gfx.bi is stale; regenerate it with `bic bindgen gfx.h -o gfx.bi` there:\n{gen}");
    }
}

// Built natively next to libgfx.so, particles runs and calls into C.
fn testParticlesRuns(ref rt.Ctx c, ref rt.T t) {
    let cc = rt.lookPath(defaultCC());
    if cc == null || c.goos != "linux" || c.goarch != "amd64" {
        ref t.skip("needs a C compiler on x86-64 Linux");
        return;
    }
    let dir = rt.tempDir(ref c);
    let so = "{dir}/libgfx.so";
    let r = rt.combined(rt.cmd([cc, "-shared", "-fPIC", "-o", so, "{c.root}/examples/particles/gfx.c"]));
    if !r.ok() {
        ref t.fatal("building libgfx.so: {r.status()}\n{r.out}");
        return;
    }
    let img = rt.crossBuild(ref c, ref t, particles(c), "linux");
    if img == null { return; }
    let exe = "{dir}/particles";
    if !rt.writeExe(ref t, exe, img) { return; }
    var cm = rt.cmd([exe]);
    cm.dir = dir;
    let out = rt.combined(cm);
    if !out.ok() {
        ref t.fatal("{out.status()}\n{out.out}");
        return;
    }
    for want in ["[gfx] window 1280x720 \"bismuth\"", "texture 16x16, red = 230", "[gfx] closed after 4 frames"] {
        if !out.out.contains(want) { ref t.errorf("output lacks {rt.quote(want)}:\n{out.out}"); }
    }
}

// ---------------------------------------------------------------- static C

// staticCC is the C compiler for the static linking tests, or null after
// skipping t: they build C for this machine and link it into Linux (ELF)
// or macOS (Mach-O) executables of its architecture.
fn staticCC(view rt.Ctx c, ref rt.T t) : str? {
    if c.interp {
        ref t.skip("needs native code");
        return null;
    }
    if c.goos != "linux" && c.goos != "darwin" {
        ref t.skip("static C libraries are linked into Linux and macOS executables only so far");
        return null;
    }
    let cc = rt.lookPath(defaultCC());
    if cc == null {
        ref t.skip("no C compiler");
        return null;
    }
    cc
}

// compileC compiles tests/static/name.c to dir/name.o with flags.
fn compileC(view rt.Ctx c, ref rt.T t, str cc, str dir, str name, view List<str> flags) : bool {
    var argv = List<str>();
    ref argv.push(cc);
    ref argv.push("-c");
    ref argv.append(flags);
    ref argv.push("-o");
    ref argv.push("{dir}/{name}.o");
    ref argv.push("{c.tests}/static/{name}.c");
    let r = rt.combined(rt.cmd(argv));
    if !r.ok() {
        ref t.fatal("{argv.join(" ")}: {r.status()}\n{r.out}");
        return false;
    }
    true
}

// runExpect runs exe in dir and compares its output with want's file.
fn runExpect(ref rt.T t, str exe, str dir, str want) {
    var cm = rt.cmd([exe]);
    cm.dir = dir;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.errorf("{exe}: {r.status()}\n{r.out}");
        return;
    }
    let w = rt.readText(want) ?? "";
    if r.out != w { ref t.errorf("{exe}: output mismatch\n--- got\n{r.out}--- want\n{w}"); }
}

// onlySystemLibs checks that an executable imports only libc and libm
// (libSystem on macOS).
fn onlySystemLibs(ref rt.T t, str exe) {
    let img = rt.readBytes(exe);
    if img == null {
        ref t.errorf("cannot read {exe}");
        return;
    }
    let b = img;
    if rt_bin.le32(b, 0) == 0xfeedfacf {
        let mf = rt_bin.parseMacho(b);
        if mf.err != "" {
            ref t.errorf("{exe}: {mf.err}");
            return;
        }
        for l in mf.libs {
            if l != "/usr/lib/libSystem.B.dylib" { ref t.errorf("{exe} needs {l}"); }
        }
        return;
    }
    let ef = rt_bin.parseElf(b);
    if ef.err != "" {
        ref t.errorf("{exe}: {ef.err}");
        return;
    }
    for l in rt_bin.elfDyn(b, ef, rt_bin.DT_NEEDED) {
        if l != "libc.so.6" && l != "libm.so.6" { ref t.errorf("{exe} needs {l}"); }
    }
}

// An archive built here (cc -fPIC, ar), named by @link(static: "libstat.a")
// beside the program: calls both ways, data and code relocations, a common
// symbol, a weak reference, and the member nothing needs left out (it
// could not be loaded). At -O2 and -O0. On macOS, ar writes a BSD archive
// (#1/ names, __.SYMDEF SORTED) of Mach-O objects.
fn testStaticArchive(ref rt.Ctx c, ref rt.T t) {
    let cc0 = staticCC(c, ref t);
    if cc0 == null { return; }
    let cc = cc0;
    let ar = rt.lookPath("ar");
    if ar == null {
        ref t.skip("no ar");
        return;
    }
    let dir = rt.tempDir(ref c);
    if !compileC(c, ref t, cc, dir, "stat1", ["-O2", "-fPIC"]) { return; }
    if !compileC(c, ref t, cc, dir, "stat2", ["-O2", "-fPIC", "-fcommon"]) { return; }
    if !compileC(c, ref t, cc, dir, "unused", ["-O2", "-fPIC"]) { return; }
    let r = rt.combined(rt.cmd([ar, "rcs", "{dir}/libstat.a", "{dir}/stat1.o", "{dir}/stat2.o", "{dir}/unused.o"]));
    if !r.ok() {
        ref t.fatal("ar: {r.status()}\n{r.out}");
        return;
    }
    let src = rt.readText("{c.tests}/static/prog.bi");
    if src == null || !rt.writeText(ref t, "{dir}/prog.bi", src) { return; }
    for opt in ["-O2", "-O0"] {
        let exe = "{dir}/prog{opt}";
        if !rt.build(c, ref t, [opt], "{dir}/prog.bi", exe) { return; }
        runExpect(ref t, exe, dir, "{c.tests}/static/prog.out");
        onlySystemLibs(ref t, exe);
    }
}

// bic build --link-static with objects: the program declares the functions
// without @link.
fn testStaticLinkFlag(ref rt.Ctx c, ref rt.T t) {
    let cc0 = staticCC(c, ref t);
    if cc0 == null { return; }
    let cc = cc0;
    let dir = rt.tempDir(ref c);
    if !compileC(c, ref t, cc, dir, "stat1", ["-O2", "-fPIC"]) { return; }
    if !compileC(c, ref t, cc, dir, "stat2", ["-O2", "-fPIC"]) { return; }
    let exe = "{dir}/flag";
    if !rt.build(c, ref t, ["--link-static", "{dir}/stat1.o", "--link-static", "{dir}/stat2.o"], "{c.tests}/static/flag.bi", exe) { return; }
    runExpect(ref t, exe, dir, "{c.tests}/static/flag.out");
}

// An object that is not position independent and reads a variable of
// libc's would need a copy relocation: the link fails and says to use
// -fPIC.
fn testStaticNotPIC(ref rt.Ctx c, ref rt.T t) {
    let cc0 = staticCC(c, ref t);
    if cc0 == null { return; }
    if c.goos == "darwin" {
        ref t.skip("clang for macOS reaches stderr through the GOT even with -fno-pic");
        return;
    }
    let cc = cc0;
    let dir = rt.tempDir(ref c);
    if !compileC(c, ref t, cc, dir, "pie", ["-O2", "-fno-pic"]) { return; }
    let r = rt.combined(rt.cmd([c.bic, "build", "--no-lint", "--link-static", "{dir}/pie.o", "-o", "{dir}/flag", "{c.tests}/static/flag.bi"]));
    if r.ok() {
        ref t.errorf("bic build linked a non-PIC object reading stderr");
        return;
    }
    if !r.out.contains("stderr") || !r.out.contains("-fPIC") { ref t.errorf("the error does not name stderr and -fPIC:\n{r.out}"); }
}

// A COFF object calling C++ functions nothing defines (_Z...): the
// Windows link fails and names each with what needs it, rather than
// importing them from ucrtbase.dll, where the program would not find them
// when it starts.
fn testStaticWindowsUndefinedCxx(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code");
        return;
    }
    let clang = rt.lookPath("clang");
    if clang == null {
        ref t.skip("needs clang to build a Windows object");
        return;
    }
    let dir = rt.tempDir(ref c);
    let obj = "{dir}/cxxundef.o";
    let r = rt.combined(rt.cmd([clang, "--target=x86_64-pc-windows-gnu", "-O2", "-c", "-o", obj, "{c.tests}/static/cxxundef.c"]));
    if !r.ok() {
        ref t.fatal("clang: {r.status()}\n{r.out}");
        return;
    }
    let b = rt.combined(rt.cmd([c.bic, "build", "--no-lint", "--target", "windows", "--link-static", obj, "-o", "{dir}/flag.exe", "{c.tests}/static/flag.bi"]));
    if b.ok() {
        ref t.errorf("bic build linked calls to undefined C++ functions into a Windows executable");
        return;
    }
    for want in ["_Z3foov (needed by", "_Znwy (needed by", "cxxundef.o"] {
        if !b.out.contains(want) { ref t.errorf("the error does not say {want}:\n{b.out}"); }
    }
}

// C objects linked into OSMX programs (#905), for x86-64 and arm64: each
// links, and an object that calls what nothing defines fails the build,
// which names it (an OSMX image imports nothing). The image runs on OSMX
// only: ryan/osmx's tools/ci/smoke.sh runs it there.
fn testStaticOsmx(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code");
        return;
    }
    let dir = rt.tempDir(ref c);
    var ran = 0;
    for arch in ["amd64", "arm64"] {
        var cc = rt.lookPath(arch == "arm64" ? "aarch64-linux-gnu-gcc" : "x86_64-linux-gnu-gcc");
        if cc == null { continue; }
        ran += 1;
        for undef in [false, true] {
            let obj = "{dir}/osmx-{arch}-{undef}.o";
            var List<str> argv = [cc, "-c", "-O2", "-ffreestanding", "-fPIE", "-fno-stack-protector", "-o", obj, "{c.tests}/static/osmx.c"];
            if undef { ref argv.push("-DOSMXC_UNDEFINED"); }
            let r = rt.combined(rt.cmd(argv));
            if !r.ok() {
                ref t.fatal("{argv.join(" ")}: {r.status()}\n{r.out}");
                return;
            }
            let b = rt.combined(rt.cmd([c.bic, "build", "--no-lint", "--target", "osmx", "--arch", arch, "--link-static", obj, "-o", "{dir}/osmx-{arch}.efi", "{c.tests}/static/osmx.bi"]));
            if !undef && !b.ok() { ref t.errorf("{arch}: bic build --target osmx --link-static: {b.status()}\n{b.out}"); }
            if undef && b.ok() { ref t.errorf("{arch}: bic build linked a call to a function nothing defines into an OSMX program"); }
            if undef && !b.ok() && !b.out.contains("osmxc_nowhere") { ref t.errorf("{arch}: the error does not name osmxc_nowhere:\n{b.out}"); }
        }
    }
    if ran == 0 { ref t.skip("needs gcc for x86-64 or arm64 Linux"); }
}

// C built with clang --target=wasm32 -c, linked into a web build (#797):
// an archive by @link(static: ...), an object by --link-static and
// JavaScript by @link(js: ...) and --link-js, run under node.
fn testStaticWeb(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code");
        return;
    }
    let clang0 = rt.lookPath("clang");
    let ar0 = rt.lookPath("llvm-ar");
    if clang0 == null || ar0 == null {
        ref t.skip("needs clang and llvm-ar for wasm32 objects");
        return;
    }
    let node = os.env("BIC_NODE") ?? "node";
    if rt.lookPath(node) == null {
        ref t.skip("needs node (or $BIC_NODE)");
        return;
    }
    let clang = clang0;
    let ar = ar0;
    let dir = rt.tempDir(ref c);
    for n in ["web1", "web2"] {
        let r = rt.combined(rt.cmd([clang, "--target=wasm32", "-O2", "-c", "-o", "{dir}/{n}.o", "{c.tests}/static/{n}.c"]));
        if !r.ok() {
            ref t.skip("clang cannot build wasm32 objects: {r.out}");
            return;
        }
    }
    let a = rt.combined(rt.cmd([ar, "rcs", "{dir}/libweb.a", "{dir}/web1.o"]));
    if !a.ok() {
        ref t.fatal("llvm-ar: {a.status()}\n{a.out}");
        return;
    }
    for n in ["web.bi", "web.js"] {
        let src = rt.readText("{c.tests}/static/{n}");
        if src == null || !rt.writeText(ref t, "{dir}/{n}", src) { return; }
    }
    var cm = rt.cmd([c.bic, "run", "--no-lint", "--target", "web", "--link-static", "web2.o", "--link-js", "web.js", "web.bi"]);
    cm.dir = dir;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("{r.status()}\n{r.out}");
        return;
    }
    let w = rt.readText("{c.tests}/static/web.out") ?? "";
    if r.out != w { ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{w}"); }
}

// std.media.h264: bic builds OpenH264 (C++) from third_party/openh264 and
// links it in, with no libstdc++ or libopenh264 at run time.
fn testOpenH264(ref rt.Ctx c, ref rt.T t) {
    if staticCC(c, ref t) == null { return; }
    let cxx = os.env("CXX") ?? "";
    if rt.lookPath(cxx != "" ? cxx : "c++") == null {
        ref t.skip("no C++ compiler");
        return;
    }
    let dir = rt.tempDir(ref c);
    let exe = "{dir}/encode";
    if !rt.build(c, ref t, [], "{c.tests}/h264/encode.bi", exe) { return; }
    runExpect(ref t, exe, dir, "{c.tests}/h264/encode.out");
    onlySystemLibs(ref t, exe);
}
