// rt_gpu: shaders on the CPU, in the IR interpreter and on a Vulkan
// device (tests/gpu_test.go). The Vulkan halves skip without a C compiler
// for the harnesses (tests/gpu/vkcompute.c, vkdraw.c) or a Vulkan device
// (lavapipe will do).

import rt;

// ---------------------------------------------------------------- bytes

fn putU32(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v & 255));
    ref b.push(u8.wrap((v >> 8) & 255));
    ref b.push(u8.wrap((v >> 16) & 255));
    ref b.push(u8.wrap((v >> 24) & 255));
}

fn putF32(ref List<u8> b, f32 v) { ref putU32(ref b, int(core.bitcast<u32>(v))); }

fn putF32s(ref List<u8> b, view List<f32> vs) {
    for v in vs { ref putF32(ref b, v); }
}

fn writeFile(ref rt.T t, str dir, str name, view List<u8> data) : str {
    let p = "{dir}/{name}";
    rt.writeBytes(ref t, p, data);
    p
}

fn absf(f64 x) : f64 { x < f64(0) ? -x : x }

// ---------------------------------------------------------------- helpers

// Buffer is one "binding N:" section of numbers.
struct Buffer {
    str key;
    List<f64> vals = [];
}

// parseBuffers reads "binding N:" sections of one number per line; null
// after a fatal error.
fn parseBuffers(ref rt.T t, view str s) : List<Buffer>? {
    var r = List<Buffer>();
    for raw in s.trim().split("\n") {
        let line = raw.trim();
        if line.startsWith("binding ") {
            ref r.push(Buffer { key: line });
            continue;
        }
        let maybe = line.parseFloat();
        var ok = r.len() > 0;
        var v = f64(0);
        match maybe {
            Ok(x) => { v = x; },
            Err(_) => { ok = false; },
        }
        if !ok {
            ref t.fatal("bad output line {rt.quote(line)} in:\n{s}");
            return null;
        }
        ref r[r.len() - 1].vals.push(v);
    }
    r
}

fn findBuffer(view List<Buffer> bs, view str key) : int {
    for i in 0..bs.len() {
        if bs[i].key == key { return i; }
    }
    -1
}

// compareBuffers compares got with want within tol relative error; false
// after a fatal error.
fn compareBuffers(ref rt.T t, str what, view List<Buffer> want, view List<Buffer> got, f64 tol) : bool {
    if want.len() == 0 {
        ref t.fatal("no output buffers");
        return false;
    }
    for w in want {
        let gi = findBuffer(got, w.key);
        let n = gi < 0 ? 0 : got[gi].vals.len();
        if n != w.vals.len() {
            ref t.fatal("{what} {w.key}: {n} values, want {w.vals.len()}");
            return false;
        }
        for i in 0..n {
            let a = w.vals[i];
            let b = got[gi].vals[i];
            if absf(a - b) > tol * (f64(1) + absf(a)) { ref t.errorf("{what} {w.key}[{i}] = {b}, CPU says {a}"); }
        }
    }
    true
}

// bic runs bic with args in tests/gpu, stderr interleaved; null after a
// fatal error.
fn bic(view rt.Ctx c, ref rt.T t, view List<str> args) : str? {
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.append(args);
    var cm = rt.cmd(argv);
    cm.dir = "{c.tests}/gpu";
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("bic {args.join(" ")}: {r.status()}\n{r.out}");
        return null;
    }
    r.out
}

// harness builds tests/gpu/NAME.c; null after a skip.
fn harness(ref rt.Ctx c, ref rt.T t, str dir, str name) : str? {
    let cc = rt.lookPath("cc");
    if cc == null {
        ref t.skip("no C compiler for the Vulkan harness");
        return null;
    }
    let exe = "{dir}/{name}";
    var cm = rt.cmd([cc, "-O1", "-o", exe, "gpu/{name}.c", "-ldl"]);
    cm.dir = c.tests;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.skip("building the Vulkan harness: {r.status()}\n{r.out}");
        return null;
    }
    exe
}

// runHarness runs a harness: its output, or null after a skip (exit 77:
// no Vulkan device) or a fatal error. The harness lists the Vulkan devices
// and the one it used on stderr (VKCOMPUTE_INFO, VKDRAW_INFO), which goes
// to the test's log, once a test, so a failure says what it ran on.
fn runHarness(ref rt.T t, view rt.Cmd cm, str what) : str? {
    var c = cm;
    ref c.env.push("VKCOMPUTE_INFO=1");
    ref c.env.push("VKDRAW_INFO=1");
    let r = rt.output(c);
    let err = r.err.trim();
    if r.started && r.code == 77 {
        // the device list, then why it skips
        let lines = err.split("\n");
        let why = lines.len() > 0 ? lines[lines.len() - 1] : "";
        let devices = err.sub(0, err.len() - why.len()).trim();
        if devices != "" && !t.logs.contains(devices) { ref t.log(devices); }
        ref t.skip("no Vulkan device for this: {why}");
        return null;
    }
    if !r.ok() {
        ref t.fatal("{what}: {r.status()}\n{r.out}{r.err}");
        return null;
    }
    if err != "" && !t.logs.contains(err) { ref t.log(err); }
    r.out
}

// pixelsMatch compares "x y r g b a" rows channel by channel within 1;
// false after an error. covered counts the rows with alpha.
fn pixelsMatch(ref rt.T t, str name, view List<str> want, view List<str> got, ref int covered) : bool {
    if want.len() != 64 || got.len() != 64 {
        ref t.fatal("{name}: {want.len()} CPU and {got.len()} GPU pixels, want 64");
        return false;
    }
    for i in 0..want.len() {
        let w = rt.fields(want[i]);
        let g = rt.fields(got[i]);
        if w.len() < 6 || g.len() < 6 {
            ref t.errorf("{name} pixel row {i}: GPU {rt.quote(got[i])}, CPU {rt.quote(want[i])}");
            continue;
        }
        for k in 2..6 {
            let a = rt.atoi(w[k]);
            let b = rt.atoi(g[k]);
            if a - b > 1 || b - a > 1 {
                ref t.errorf("{name} pixel ({w[0]}, {w[1]}): GPU [{g[2]} {g[3]} {g[4]} {g[5]}], CPU [{w[2]} {w[3]} {w[4]} {w[5]}]");
                break;
            }
        }
        if w[5] != "0" { covered += 1; }
    }
    true
}

// ---------------------------------------------------------------- tests

// testComputeShaderGPU runs tests/gpu/compute.bi's compute stage three
// ways: natively on the CPU (bic run), in the IR interpreter (bic run
// --interp), and on a Vulkan device (bic shader, then vkcompute.c
// dispatching the SPIR-V), and checks that they agree.
fn testComputeShaderGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let cpuOut = bic(c, ref t, ["run", "--no-lint", "compute.bi"]);
    if cpuOut == null { return; }
    let cpu = parseBuffers(ref t, cpuOut);
    if cpu == null { return; }
    let interpOut = bic(c, ref t, ["run", "--interp", "--no-lint", "compute.bi"]);
    if interpOut == null { return; }
    let interp = parseBuffers(ref t, interpOut);
    if interp == null { return; }
    if !compareBuffers(ref t, "interpreter", cpu, interp, f64(0)) { return; }

    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "compute.bi"]) == null { return; }
    let spv = "{dir}/crunch.spv";
    let val = rt.lookPath("spirv-val");
    if val != null {
        let r = rt.combined(rt.cmd([val, "--target-env", "vulkan1.1", spv]));
        if !r.ok() {
            ref t.fatal("spirv-val: {r.status()}\n{r.out}");
            return;
        }
    }
    let h = harness(ref c, ref t, dir, "vkcompute");
    if h == null { return; }
    // Params { f32 scale = 1.5; i32 count = 37; f32 bias = -0.25; u32 mask = 0x5A }
    var params = List<u8>();
    ref putF32(ref params, 1.5);
    ref putU32(ref params, 37);
    ref putF32(ref params, -0.25);
    ref putU32(ref params, 0x5A);
    let pfile = writeFile(ref t, dir, "params.bin", params);
    let n = 37;
    let out = runHarness(ref t, rt.cmd([h, spv, "crunch_main", "{(n + 7) / 8}", "u:{pfile}",
        "s:{n * 32}:ramp:n", "s:{n * 16}:zero:f", "s:{n * 4}:zero:i"]), "vkcompute");
    if out == null { return; }
    let gpu = parseBuffers(ref t, out);
    if gpu == null { return; }
    if !compareBuffers(ref t, "GPU", cpu, gpu, 1e-4) { return; }
    var count = 0;
    for b in cpu {
        if b.key == "binding 2:" || b.key == "binding 3:" { count += b.vals.len(); }
    }
    ref t.log("CPU and GPU agree on {count} values");
}

// testDrawShadersGPU draws std.gfx's color and GUI shaders twice: on the
// CPU, by tests/gpu/draw.bi's software rasterizer calling the stages as
// functions, and through Vulkan from their SPIR-V (vkdraw.c). The pixels
// must agree, which pins the conventions the shaders and the renderer
// share: y-up clip space, column-major uniform matrices, uv (0, 0) at the
// top-left texel, Rgba8 vertex colors, set 0 for vertex and set 1 for
// fragment bindings.
fn testDrawShadersGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let cpu = bic(c, ref t, ["run", "--no-lint", "draw.bi"]);
    if cpu == null { return; }
    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "draw.bi"]) == null { return; }
    let h = harness(ref c, ref t, dir, "vkdraw");
    if h == null { return; }
    // the same data as draw.bi
    var cv = List<u8>();
    ref putF32s(ref cv, [-0.95, 0.9, 0.0, 1.0, 0.0, 0.0, 1.0]);
    ref putF32s(ref cv, [0.85, 0.95, 0.0, 0.0, 1.0, 0.0, 1.0]);
    ref putF32s(ref cv, [-0.9, -0.7, 0.0, 0.0, 0.0, 1.0, 0.5]);
    let colorVtx = writeFile(ref t, dir, "color.vtx", cv);
    var cu = List<u8>();
    ref putF32s(ref cu, [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.05, -0.05, 0.0, 1.0]);
    let colorUni = writeFile(ref t, dir, "color.uni", cu);
    // UiVertex: pos, uv, Rgba8 color
    let px = [1.0, 7.0, 7.0, 1.0];
    let py = [1.0, 1.0, 7.0, 7.0];
    let tu = [0.0, 1.0, 1.0, 0.0];
    let tv = [0.0, 0.0, 1.0, 1.0];
    let alpha = [255, 255, 128, 128];
    var uv = List<u8>();
    for i in [0, 1, 2, 0, 2, 3] {
        ref putF32s(ref uv, [px[i], py[i], tu[i], tv[i]]);
        for k in 0..3 { ref uv.push(u8(255)); }
        ref uv.push(u8.wrap(alpha[i]));
    }
    let uiVtx = writeFile(ref t, dir, "ui.vtx", uv);
    var uu = List<u8>();
    ref putF32s(ref uu, [f32(2.0) / f32(8.0), f32(-2.0) / f32(8.0), -1.0, 1.0]);
    let uiUni = writeFile(ref t, dir, "ui.uni", uu);
    var tex = List<u8>();
    for x in [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128] { ref tex.push(u8.wrap(x)); }
    let uiTex = writeFile(ref t, dir, "ui.tex", tex);
    for pass in ["color", "ui"] {
        var argv = List<str>();
        for a in [h, "8", "8", "{dir}/{pass}Vs.spv", "{pass}Vs_main", "{dir}/{pass}Fs.spv", "{pass}Fs_main"] { ref argv.push(a); }
        if pass == "color" {
            for a in [colorVtx, "28", "3", "0:f3:0,1:f4:12", colorUni] { ref argv.push(a); }
        } else {
            for a in [uiVtx, "20", "6", "0:f2:0,1:f2:8,2:u8n4:16", uiUni, uiTex, "2", "2"] { ref argv.push(a); }
        }
        let out = runHarness(ref t, rt.cmd(argv), "vkdraw {pass}");
        if out == null { return; }
        let want = rt.section(cpu, "{pass}:");
        let got = out.trim().split("\n");
        var covered = 0;
        if !pixelsMatch(ref t, pass, want, got, ref covered) { return; }
        if covered < 16 { ref t.errorf("{pass}: only {covered} pixels drawn"); }
    }
}

// pixels returns the pixel rows (starting with a digit) of a section.
fn pixels(view str s, view str name) : List<str> {
    var r = List<str>();
    for line in rt.section(s, name) {
        if line != "" && line.byteAt(0) >= u8(48) && line.byteAt(0) <= u8(57) { ref r.push(line); }
    }
    r
}

// gfxRun runs a std.gfx program in tests/gpu with stdout and stderr apart;
// null after a fatal error.
fn gfxRun(view rt.Ctx c, ref rt.T t, str prog, view List<str> env) : rt.Res? {
    var cm = rt.cmd([c.bic, "run", "--no-lint", prog]);
    cm.dir = "{c.tests}/gpu";
    cm.env = env.clone();
    let r = rt.output(cm);
    if !r.ok() {
        ref t.fatal("bic run {prog}: {r.status()}\n{r.out}{r.err}");
        return null;
    }
    r
}

// testGfxDrawGPU draws through std.gfx itself on a headless device
// (tests/gpu/gfxdraw.bi): draw.bi's color and GUI triangles, whose pixels
// must match draw.bi's CPU rasterizer, then checks of scissors, depth,
// culling, blending, encoder order across threads, uniforms per draw,
// image updates and stale handles, each printing ok or FAIL. It skips
// where no backend opens (no Vulkan driver; lavapipe will do).
fn testGfxDrawGPU(ref rt.Ctx c, ref rt.T t) {
    let cpu = bic(c, ref t, ["run", "--no-lint", "draw.bi"]);
    if cpu == null { return; }
    // the shader packages gfxdraw.bi loads
    let shaders = rt.tempDir(ref c);
    if bic(c, ref t, ["shader", "--no-lint", "-o", shaders, "draw.bi"]) == null { return; }
    let r = gfxRun(c, ref t, "gfxdraw.bi", ["BISMUTH_TEST_SHADERS={shaders}"]);
    if r == null { return; }
    let gpu = r.out;
    if gpu.startsWith("skip:") {
        ref t.skip(gpu.trim());
        return;
    }
    ref t.log(r.err.trim());
    for name in ["color:", "ui:"] {
        var covered = 0;
        if !pixelsMatch(ref t, name, pixels(cpu, name), pixels(gpu, name), ref covered) { return; }
    }
    var checks = 0;
    for line in gpu.split("\n") {
        if line.startsWith("FAIL ") { ref t.errorf(line); }
        if line.startsWith("ok ") { checks += 1; }
    }
    if checks < 16 { ref t.errorf("{checks} checks passed, want 16:\n{gpu}"); }
}

// testGfxMoreGPU runs tests/gpu/gfxmore.bi on a headless device: compute
// passes and storage buffers (read back and checked against the CPU),
// vertex stages reading storage buffers, mipmaps, MSAA resolves, sampling
// depth images, sorted passes, passes translated in parallel and GPU
// timestamps, each printing ok or FAIL. It skips where no backend opens.
fn testGfxMoreGPU(ref rt.Ctx c, ref rt.T t) {
    let r = gfxRun(c, ref t, "gfxmore.bi", []);
    if r == null { return; }
    let out = r.out;
    if out.startsWith("skip:") {
        ref t.skip(out.trim());
        return;
    }
    ref t.log(r.err.trim());
    var checks = 0;
    for line in out.split("\n") {
        if line.startsWith("FAIL ") { ref t.errorf(line); }
        if line.startsWith("ok ") { checks += 1; }
    }
    if checks < 25 { ref t.errorf("{checks} checks passed, want 25:\n{out}"); }
}

// testGfxEngineGPU runs tests/gpu/gfxengine.bi on a headless device: what
// an engine renderer ported from bgfx needs (blend factors, operations,
// write masks, blend constants, alpha to coverage, depth-only passes,
// depth load actions, depth bias, derivatives, comparison samplers,
// several color targets, pixel formats and sampler state, cube and array
// images, region updates, copies and readbacks, vertex layouts, uniform
// bytes and slots, firstInstance, buffers at offsets, indirect draws and
// dispatches, storage images, shader atomics and occlusion queries), each
// printing ok or FAIL. It skips where no backend opens.
fn testGfxEngineGPU(ref rt.Ctx c, ref rt.T t) {
    let r = gfxRun(c, ref t, "gfxengine.bi", []);
    if r == null { return; }
    let out = r.out;
    if out.startsWith("skip:") {
        ref t.skip(out.trim());
        return;
    }
    ref t.log(r.err.trim());
    var checks = 0;
    for line in out.split("\n") {
        if line.startsWith("FAIL ") { ref t.errorf(line); }
        if line.startsWith("ok ") { checks += 1; }
    }
    if checks < 97 { ref t.errorf("{checks} checks passed, want 97:\n{out}"); }
}

// testHostMemGPU runs tests/gpu/hostmem.bi on a headless device: buffers
// over host memory (dev.importBuffer) read and written by compute stages
// in place, storage bindings at offsets, and a read-only file mapping,
// which the driver imports (lavapipe) or refuses with GfxError.Failed
// (RADV; Intel, whose driver loses the device on read-only pages). A
// device that cannot import must say so with
// GfxError.Unavailable. It skips where no backend opens.
fn testHostMemGPU(ref rt.Ctx c, ref rt.T t) {
    let r = gfxRun(c, ref t, "hostmem.bi", []);
    if r == null { return; }
    let out = r.out;
    if out.startsWith("skip:") {
        ref t.skip(out.trim());
        return;
    }
    ref t.log(r.err.trim());
    var checks = 0;
    for line in out.split("\n") {
        if line.startsWith("FAIL ") { ref t.errorf(line); }
        if line.startsWith("ok ") { checks += 1; }
        if line.startsWith("info: ") { ref t.log(line); }
    }
    // Windows maps no files (tests/gpu/mapfile_windows.bi): one check fewer
    let want = out.contains("info: no host imports") ? 2 : out.contains("info: no file mappings here") ? 14 : 15;
    if checks < want { ref t.errorf("{checks} checks passed, want {want}:\n{out}"); }
}

fn hexVal(u8 ch) : int {
    let x = int(ch);
    if x >= 48 && x <= 57 { return x - 48; }
    if x >= 97 && x <= 102 { return x - 87; }
    if x >= 65 && x <= 70 { return x - 55; }
    -1
}

// testUIFrameGPU draws a std.ui frame (tests/gpu/guiframe.bi) through
// Vulkan as docs/graphics.md §5 says the renderer will: gfx.uiVs and uiFs,
// straight alpha blending, no culling, a scissor rectangle per draw
// command and the atlas as RGBA8; and compares the pixels with std.ui's
// CPU renderer, which the ui_* tests check everywhere else.
fn testUIFrameGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let cpu = bic(c, ref t, ["run", "--no-lint", "guiframe.bi"]);
    if cpu == null { return; }
    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "draw.bi"]) == null { return; }
    let h = harness(ref c, ref t, dir, "vkdraw");
    if h == null { return; }
    let frame = rt.section(cpu, "frame:");
    if frame.len() == 0 {
        ref t.fatal("no frame: section in guiframe.bi's output");
        return;
    }
    let size = rt.fields(frame[0]);
    let w = rt.atoi(size[0]);
    let hgt = rt.atoi(size[1]);
    // the triangles' vertices in draw order: x y u v r g b a, as UiVertex's 20 bytes
    var vb = List<u8>();
    for line in rt.section(cpu, "vertices:") {
        let f = rt.fields(line);
        for k in 0..4 { ref putF32(ref vb, f32(f[k].parseFloat().or(f64(0)))); }
        for k in 4..f.len() { ref vb.push(u8.wrap(rt.atoi(f[k]))); }
    }
    var db = List<u8>();
    let draws = rt.section(cpu, "draws:");
    for line in draws {
        for s in rt.fields(line) { ref putU32(ref db, rt.atoi(s)); }
    }
    // the atlas's coverage bytes as white RGBA8 texels with that alpha (Atlas.rgba)
    let atlas = rt.section(cpu, "atlas:");
    if atlas.len() == 0 {
        ref t.fatal("no atlas: section in guiframe.bi's output");
        return;
    }
    let asize = rt.fields(atlas[0]);
    var tb = List<u8>();
    for ri in 1..atlas.len() {
        let row = atlas[ri];
        if row.len() % 2 != 0 {
            ref t.fatal("atlas row: odd length");
            return;
        }
        var i = 0;
        while i < row.len() {
            let hi = hexVal(row.byteAt(i));
            let lo = hexVal(row.byteAt(i + 1));
            if hi < 0 || lo < 0 {
                ref t.fatal("atlas row: bad hex {rt.quote(row)}");
                return;
            }
            for k in 0..3 { ref tb.push(u8(255)); }
            ref tb.push(u8.wrap(hi * 16 + lo));
            i += 2;
        }
    }
    var ub = List<u8>();
    ref putF32s(ref ub, [f32(2.0) / f32(w), f32(-2.0) / f32(hgt), -1.0, 1.0]);
    var cm = rt.cmd([h, size[0], size[1], "{dir}/uiVs.spv", "uiVs_main", "{dir}/uiFs.spv", "uiFs_main",
        writeFile(ref t, dir, "gui.vtx", vb), "20", "{vb.len() / 20}", "0:f2:0,1:f2:8,2:u8n4:16",
        writeFile(ref t, dir, "gui.uni", ub), writeFile(ref t, dir, "gui.tex", tb), asize[0], asize[1]]);
    ref cm.env.push("VKDRAW_DRAWS={writeFile(ref t, dir, "gui.draws", db)}");
    let out = runHarness(ref t, cm, "vkdraw");
    if out == null { return; }
    let want = rt.section(cpu, "cpu:");
    let got = out.trim().split("\n");
    if want.len() != w * hgt || got.len() != w * hgt {
        ref t.fatal("{want.len()} CPU and {got.len()} GPU pixels, want {w * hgt}");
        return;
    }
    // blending rounds a little differently on GPUs: allow a few steps
    var off = 0;
    var bad = 0;
    for i in 0..want.len() {
        let a = rt.fields(want[i]);
        let b = rt.fields(got[i]);
        var worst = 0;
        for k in 2..6 {
            let x = k < a.len() ? rt.atoi(a[k]) : 0;
            let y = k < b.len() ? rt.atoi(b[k]) : -1000;
            let d = x - y;
            if d > worst { worst = d; } else if -d > worst { worst = -d; }
        }
        if worst > 1 { off += 1; }
        if worst > 3 {
            bad += 1;
            if bad <= 10 { ref t.errorf("pixel: GPU {rt.quote(got[i])}, CPU {rt.quote(want[i])}"); }
        }
    }
    ref t.log("{draws.len()} draws, {vb.len() / 60} triangles; {off} of {w * hgt} pixels differ by more than 1, {bad} by more than 3");
}

// testUIDrawGPU draws std.ui frames through std.gfx with ui.gpu on a
// headless device (tests/gpu/uidraw.bi), which compares each with the CPU
// renderer's pixels and prints ok or FAIL lines. It skips where no
// backend opens (no Vulkan driver; lavapipe will do).
fn testUIDrawGPU(ref rt.Ctx c, ref rt.T t) {
    let r = gfxRun(c, ref t, "uidraw.bi", []);
    if r == null { return; }
    let out = r.out;
    if out.startsWith("skip:") {
        ref t.skip(out.trim());
        return;
    }
    ref t.log(r.err.trim());
    var oks = 0;
    for line in out.split("\n") {
        if line.startsWith("FAIL") { ref t.errorf(line); }
        if line.startsWith("ok ") { oks += 1; }
    }
    if oks != 4 { ref t.errorf("{oks} ok lines, want 4:\n{out}"); }
}

// ---------------------------------------------------------------- compute features

// threeWays runs `bic run prog args` natively and in the IR interpreter
// (without args' second, the folder the native run writes its inputs to:
// the interpreter writes no files), which must agree exactly, then each of the stage's SPIR-V files through
// vkcompute.c (groups, binds, env), which must agree within tol. The CPU's
// output, or null after a skip or a fatal error.
fn threeWays(ref rt.Ctx c, ref rt.T t, str h, str dir, str prog, view List<str> args, view List<str> spvs, str entry,
    str groups, view List<str> binds, view List<str> env, f64 tol) : List<Buffer>? {
    var List<str> run = ["run", "--no-lint", prog];
    ref run.append(args);
    let cpuOut = bic(c, ref t, run);
    if cpuOut == null { return null; }
    let cpu = parseBuffers(ref t, cpuOut);
    if cpu == null { return null; }
    var List<str> irun = ["run", "--interp", "--no-lint", prog];
    if args.len() > 0 { ref irun.push(args[0]); }
    let interpOut = bic(c, ref t, irun);
    if interpOut == null { return null; }
    let interp = parseBuffers(ref t, interpOut);
    if interp == null { return null; }
    if !compareBuffers(ref t, "{prog} {args.join(" ")}: interpreter", cpu, interp, f64(0)) { return null; }
    for spv in spvs {
        let path = "{dir}/{spv}";
        let val = rt.lookPath("spirv-val");
        if val != null {
            let r = rt.combined(rt.cmd([val, "--target-env", "vulkan1.1", path]));
            if !r.ok() {
                ref t.fatal("spirv-val {spv}: {r.status()}\n{r.out}");
                return null;
            }
        }
        var List<str> argv = [h, path, entry, groups];
        ref argv.append(binds);
        var cm = rt.cmd(argv);
        cm.env = env.clone();
        let out = runHarness(ref t, cm, "vkcompute {spv}");
        if out == null { return null; }
        let gpu = parseBuffers(ref t, out);
        if gpu == null { return null; }
        if !compareBuffers(ref t, "{spv} on the GPU", cpu, gpu, tol) { return null; }
    }
    cpu
}

fn dimsFile(ref rt.T t, str dir, str name, int a, int b, int c) : str {
    var d = List<u8>();
    for v in [a, b, c, 0] { ref putU32(ref d, v); }
    writeFile(ref t, dir, name, d)
}

// testWorkgroupGPU runs tests/gpu/workgroup.bi's tiled matrix multiply
// and workgroup reduction (workgroup memory, barriers, a workgroup
// atomic) on the CPU through cpuDispatch, in the IR interpreter and on a
// Vulkan device, and checks that they agree; the HLSL passes glslang.
fn testWorkgroupGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "workgroup.bi"]) == null { return; }
    let gl = rt.lookPath("glslangValidator");
    if gl != null {
        for st in ["tiledGemm", "wgReduce"] {
            let r = rt.combined(rt.cmd([gl, "-D", "-V", "-S", "comp", "-e", "{st}_main", "-o", "{dir}/{st}.hlsl.spv", "{dir}/{st}.hlsl"]));
            if !r.ok() { ref t.errorf("glslangValidator {st}.hlsl: {r.status()}\n{r.out}"); }
        }
    }
    let h = harness(ref c, ref t, dir, "vkcompute");
    if h == null { return; }
    let gd = dimsFile(ref t, dir, "gemm.dims", 20, 12, 28);
    let gemm = threeWays(ref c, ref t, h, dir, "workgroup.bi", ["gemm"], ["tiledGemm.spv"], "tiledGemm_main", "2x3",
        ["u:{gd}", "s:{20 * 28 * 4}:ramp:n", "s:{28 * 12 * 4}:ramp:n", "s:{20 * 12 * 4}:zero:f"], [], 1e-5);
    if gemm == null { return; }
    let rd = dimsFile(ref t, dir, "reduce.dims", 200, 0, 0);
    let red = threeWays(ref c, ref t, h, dir, "workgroup.bi", ["reduce"], ["wgReduce.spv"], "wgReduce_main", "4",
        ["u:{rd}", "s:800:ramp:n", "s:32:zero:f"], [], 1e-5);
    if red == null { return; }
    ref t.log("tiled GEMM and workgroup reduction agree on the CPU, in the interpreter and on the GPU");
}

// testSubgroupGPU runs tests/gpu/subgroup.bi's subgroup operations and its
// 8- and 16-bit, f16 and packed dot product stage three ways, the last
// also from its plain-integer SPIR-V (devices without
// shaderIntegerDotProduct), and checks that they agree.
fn testSubgroupGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "subgroup.bi"]) == null { return; }
    let h = harness(ref c, ref t, dir, "vkcompute");
    if h == null { return; }
    let scan = threeWays(ref c, ref t, h, dir, "subgroup.bi", ["scan"], ["sgScan.spv"], "sgScan_main", "3",
        ["s:768:zero:i", "s:768:zero:i", "s:24:zero:i"], [], f64(0));
    if scan == null { return; }
    for b in scan {
        if b.key != "binding 1:" { continue; }
        for v in b.vals {
            if v != f64(1) {
                ref t.errorf("sgScan: a subgroup operation disagrees with another (chk {v})");
                break;
            }
        }
    }
    let small = threeWays(ref c, ref t, h, dir, "subgroup.bi", ["small", dir], ["smallTypes.spv", "smallTypes.plain.spv"], "smallTypes_main", "3",
        ["b:{dir}/words.bin:n", "b:{dir}/bytes.bin:n", "b:{dir}/bytes.bin:n", "b:{dir}/halves.bin:n", "s:640:zero:i", "s:80:zero:h",
            "s:160:zero:u", "s:160:zero:u", "s:160:zero:f", "s:160:zero:u"], [], 1e-6);
    if small == null { return; }
    ref t.log("subgroup operations, 8- and 16-bit types, f16 and dot products agree on the CPU, in the interpreter and on the GPU");
}

// testCoopMatrixGPU runs tests/gpu/coopmat.bi's f16 and int8 cooperative
// matrix GEMMs three ways; the GPU half skips without
// VK_KHR_cooperative_matrix (lavapipe has none) or without the stage's
// shape. Devices differ in the int8 shapes they multiply (RDNA3 under RADV
// 16x16x16, NVIDIA 16x16x32), so each int8 stage is a subtest of its own
// that runs where the device has its shape.
fn testCoopMatrixGPU(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    if bic(c, ref t, ["shader", "--no-lint", "-o", dir, "coopmat.bi"]) == null { return; }
    let h = harness(ref c, ref t, dir, "vkcompute");
    if h == null { return; }
    let d = dimsFile(ref t, dir, "gemm.dims", 32, 48, 64);
    let List<str> env = ["VKCOMPUTE_NEED=coop:16x16x16:f16:f16:f32", "VKCOMPUTE_SUBGROUP=32"];
    let f = threeWays(ref c, ref t, h, dir, "coopmat.bi", ["f16", dir], ["gemmF16.spv"], "gemmF16_main", "3x2",
        ["u:{d}", "b:{dir}/a16.bin:n", "b:{dir}/b16.bin:n", "s:{32 * 48 * 4}:zero:f"], env, 1e-5);
    if f == null { return; }
    ref t.log("f16 cooperative matrix GEMMs agree on the CPU, in the interpreter and on the GPU");
    for k in [16, 32] {
        let maybe = rt.sub(ref c, t, "i8 16x16x{k}");
        if maybe == null { continue; }
        var s = maybe;
        let which = k == 16 ? "i8" : "i8k32";
        let stage = k == 16 ? "gemmI8" : "gemmI8K32";
        let List<str> ienv = ["VKCOMPUTE_NEED=coop:16x16x{k}:i8:i8:i32", "VKCOMPUTE_SUBGROUP=32"];
        let i = threeWays(ref c, ref s, h, dir, "coopmat.bi", [which, dir], ["{stage}.spv"], "{stage}_main", "3x2",
            ["u:{d}", "b:{dir}/a8.bin:n", "b:{dir}/b8.bin:n", "s:{32 * 48 * 4}:zero:i"], ienv, f64(0));
        if i != null { ref s.log("int8 16x16x{k} cooperative matrix GEMMs agree on the CPU, in the interpreter and on the GPU"); }
        rt.endSub(ref c, ref t, ref s);
    }
}

// testGfxComputeGPU runs tests/gpu/gfxcompute.bi on a headless device:
// computeFeatures, and pipelines with workgroup memory, subgroup
// operations, 8- and 16-bit types, dot products and cooperative matrices
// (where the device has them) through std.gfx, each printing ok or FAIL.
fn testGfxComputeGPU(ref rt.Ctx c, ref rt.T t) {
    let r = gfxRun(c, ref t, "gfxcompute.bi", []);
    if r == null { return; }
    let out = r.out;
    if out.startsWith("skip:") {
        ref t.skip(out.trim());
        return;
    }
    ref t.log(r.err.trim());
    var checks = 0;
    for line in out.split("\n") {
        if line.startsWith("FAIL ") { ref t.errorf(line); }
        if line.startsWith("ok ") { checks += 1; }
    }
    if checks < 6 { ref t.errorf("{checks} checks passed, want 6 or more:\n{out}"); }
}
