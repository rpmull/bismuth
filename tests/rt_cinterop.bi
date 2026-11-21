// rt_cinterop: C interop (tests/cinterop_test.go): examples/particles
// uses checked-in bindings (gfx.bi, from bic bindgen) with @link("gfx"),
// so it builds for every target without a C compiler, and each image
// imports the target's file for the library.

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
