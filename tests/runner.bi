// runner: the Bismuth integration tests, driving a bic executable (a port
// of the Go harness that was tests/*_test.go). Run it with any bic:
//
//   bic run tests/runner.bi -- --bic path/to/bic [-v] [-run REGEXP]
//   cd tests && BIC=path/to/bic bic run runner.bi -- -run TestRun/basics
//
// from the repository root or from tests/; BIC=path/to/bic works in place
// of --bic (the bic that runs the runner need not be the one under test).
// -v prints every test and subtest as `go test -v` does (=== RUN, then
// --- PASS / SKIP / FAIL lines with their reasons); without it only
// failures and the summary are printed. -run selects tests as go test's
// -run does, a regular expression per "/"-separated level
// (-run 'TestRun/basics|TestErrors'). BIC_INTERP=1 runs tests/run's
// programs in the IR interpreter (the ones that need no threads, files or
// sockets). BIC_WEB=1 runs them as WebAssembly (bic run --target web,
// under node; $BIC_NODE names it), against name.web.out where there is
// one, skipping what the web has no way to do (sockets, processes,
// threads, C libraries). BIC_ESP=riscv32 or BIC_ESP=xtensa runs them as
// programs for an ESP32 with that CPU, on the machine QEMU has for it
// (qemu-system-riscv32, qemu-system-xtensa), against name.esp.out where
// there is one, skipping what needs an operating system, files, a network
// or megabytes of memory. BIC_TEST_PROGRESS=1 prints each top-level test
// as it starts and its time when it ends, so a step killed for time shows
// which test was running. The exit status is 1 when a test failed, 2 for bad arguments.
// Temporary files go to $TMPDIR/bitests-PID-N, removed at the end.
//
// The tests, by area:
//
//   rt_run.bi       TestRun (tests/run/*.bi against .out), TestErrors
//                   (tests/errors/*.bi and their "// error:" lines)
//   rt_misc.bi      arenas, allocators, SQLite (system and bundled) and TLS (certificates by openssl), D-Bus
//                   (a private dbus-daemon), X11 capture and input (Xvfb)
//   rt_cabi.bi      C structs by value both ways, C++ vtables, Win64 under
//                   Wine; C function pointers (x86-64, arm64 under qemu)
//   rt_cinterop.bi  examples/particles: libraries per target, bindings,
//                   running against a C library; static C archives and
//                   objects, and OpenH264 built and linked in
//   rt_debug.bi     DWARF (ELF x86-64 and arm64, Mach-O), PDB, gdb, lldb
//   rt_gpu.bi       shaders on the CPU, in the interpreter and on Vulkan
//                   (VK_ICD_FILENAMES can name a lavapipe ICD)
//   rt_targets.bi   Windows, macOS, arm64 Linux, web and ESP32 images of every program
//   rt_selfhost.bi  the self-hosted compiler reproducing itself
//   rt_ts.bi        bic ts: tests/ts/*.bi against .d.ts, and through tsc
//
// with the framework in rt.bi, the executable-format readers in rt_bin.bi
// and rt_dwarf.bi, and per-OS bits in rt_sys_*.bi and rt_host_*.bi. What
// a machine lacks (gdb, lldb, wine, qemu-aarch64, a C compiler, the SQLite
// library, the openssl command, a Vulkan device) is skipped with a message.

import std.os;
import std.io.fs;
import std.text.regex;
import rt;
import rt_sys;
import rt_host;
import rt_run;
import rt_misc;
import rt_cabi;
import rt_cinterop;
import rt_debug;
import rt_gpu;
import rt_targets;
import rt_selfhost;
import rt_ts;

const USAGE = "usage: bic run tests/runner.bi -- --bic path/to/bic [-v] [-run REGEXP]";

fn main() {
    var c = rt.Ctx {};
    let args = os.args();
    var bic = os.env("BIC") ?? "";
    var filter = "";
    var i = 1;
    while i < args.len() {
        let a = args[i];
        if a == "--" {
        } else if a == "-v" || a == "--v" || a == "-test.v" {
            c.verbose = true;
        } else if (a == "-run" || a == "--run") && i + 1 < args.len() {
            i += 1;
            filter = args[i];
        } else if a.startsWith("-run=") {
            filter = a.sub(5, a.len());
        } else if (a == "--bic" || a == "-bic") && i + 1 < args.len() {
            i += 1;
            bic = args[i];
        } else if a.startsWith("--bic=") {
            bic = a.sub(6, a.len());
        } else if a == "-h" || a == "--help" {
            print(USAGE);
            return;
        } else {
            eprint("runner: unknown argument {a}\n{USAGE}");
            os.exit(2);
        }
        i += 1;
    }
    if bic == "" {
        eprint("runner: no bic: pass --bic path/to/bic or set BIC\n{USAGE}");
        os.exit(2);
    }
    let wd = rt_sys.cwd();
    if !rt_sys.isAbs(bic) && (bic.contains("/") || bic.contains("\\")) { bic = "{wd}/{bic}"; }
    if !bic.contains("/") && !bic.contains("\\") {
        // a bare name: a file here, else a program in PATH
        if fs.exists(bic) { bic = "{wd}/{bic}"; } else { bic = rt.lookPath(bic) ?? bic; }
    }
    if !fs.exists(bic) {
        eprint("runner: no bic at {bic}");
        os.exit(2);
    }
    c.bic = bic;
    if fs.exists("{wd}/tests/run") && fs.exists("{wd}/compiler") {
        c.root = wd;
    } else if fs.exists("{wd}/run") && fs.exists("{wd}/../compiler") {
        c.root = rt.dirOf(wd);
    } else {
        eprint("runner: run me from the repository root or from tests/");
        os.exit(2);
    }
    c.tests = "{c.root}/tests";
    c.interp = (os.env("BIC_INTERP") ?? "") != "";
    c.web = (os.env("BIC_WEB") ?? "") != "";
    c.esp = os.env("BIC_ESP") ?? "";
    if c.esp != "" && c.esp != "riscv32" && c.esp != "xtensa" {
        eprint("runner: BIC_ESP is riscv32 or xtensa, not {c.esp}");
        os.exit(2);
    }
    let progress = !c.verbose && (os.env("BIC_TEST_PROGRESS") ?? "") != "";
    if filter != "" {
        for part in filter.split("/") {
            match regex.compile(part) {
                Ok(re) => { ref c.filter.push(re); },
                Err(e) => {
                    eprint("runner: bad -run pattern {part}: {e.message()}");
                    os.exit(2);
                },
            }
        }
    }
    c.goos = rt_host.hostOS();
    c.goarch = hostArch(c.goos);
    rt.makeTmpRoot(ref c);
    let started = core.nowNanos();
    for name in tests() {
        let maybe = rt.begin(ref c, name);
        if maybe == null { continue; }
        var t = maybe;
        if progress {
            print("running {name}");
            core.flushStdout();
        }
        // one runner's GPU tests at a time on a host (#690)
        let lock = name.endsWith("GPU") ? unsafe { rt_sys.gpuLock() } : i32(-1);
        dispatch(name, ref c, ref t);
        unsafe { rt_sys.gpuUnlock(lock); }
        if progress { print("{name} done in {rt.secs(t.started)}"); }
        rt.end(ref c, ref t);
    }
    rt.removeAll(c.tmpRoot);
    let dur = rt.secs(started);
    print("{c.pass} passed, {c.fail} failed, {c.skipped} skipped (tests and subtests) in {dur}");
    if c.fail > 0 {
        print("FAIL");
        for f in c.failures { print("    {f}"); }
        os.exit(1);
    }
    print("ok");
}

// hostArch is amd64 or arm64, as Go's GOARCH.
fn hostArch(str goos) : str {
    if goos == "windows" {
        let a = (os.env("PROCESSOR_ARCHITECTURE") ?? "").toLower();
        return a == "arm64" ? "arm64" : "amd64";
    }
    let r = rt.output(rt.cmd(["uname", "-m"]));
    let m = r.out.trim();
    if m == "aarch64" || m == "arm64" { return "arm64"; }
    "amd64"
}

// tests lists every test in the order go test ran them (file by file).
fn tests() : List<str> {
    var l = List<str>();
    for n in ["TestArenaSliceStale", "TestAllocatorOption", "TestNoMain", "TestLibrary", "TestPanicForward", "TestRunArgs", "TestSourcesFormatted",
        "TestRun", "TestErrors", "TestTs", "TestTsTypeCheck",
        "TestCStructCallbacks", "TestWin64StructABI", "TestWindowsRunPrograms",
        "TestCFnPtrStructs",
        "TestParticlesLibraryPerTarget", "TestParticlesBindingsUpToDate", "TestParticlesRuns",
        "TestStaticArchive", "TestStaticLinkFlag", "TestStaticNotPIC", "TestStaticWindowsUndefinedCxx", "TestStaticOsmx", "TestStaticWeb", "TestOpenH264",
        "TestDebugInfoELF", "TestNoDebugInfoByDefault", "TestDebugInfoARM64", "TestDebugInfoMachO",
        "TestDebugInfoPDB", "TestDebugLLDB", "TestDebugGDB",
        "TestComputeShaderGPU", "TestWorkgroupGPU", "TestSubgroupGPU", "TestCoopMatrixGPU", "TestGfxComputeGPU", "TestDrawShadersGPU", "TestGfxDrawGPU", "TestGfxMoreGPU", "TestGfxEngineGPU", "TestHostMemGPU", "TestUIFrameGPU", "TestUIDrawGPU",
        "TestSelfHost", "TestSelfHostExpectations",
        "TestSqliteNoLib", "TestSqliteCrossBuilds", "TestSqliteBundled",
        "TestWindowsImages", "TestMacImages", "TestWindowPrograms", "TestARM64LinuxImages", "TestWebImages", "TestEspImages", "TestUefiImages", "TestUefiBoot", "TestUefiArm64Images", "TestUefiArm64Boot",
        "TestTLS", "TestTLSCrossBuilds", "TestQUICInterop",
        "TestDbus", "TestX11", "TestDbusX11CrossBuilds"] {
        ref l.push(n);
    }
    l
}

fn dispatch(str name, ref rt.Ctx c, ref rt.T t) {
    if name == "TestRun" { rt_run.testRun(ref c, ref t); }
    else if name == "TestErrors" { rt_run.testErrors(ref c, ref t); }
    else if name == "TestTs" { rt_ts.testTs(ref c, ref t); }
    else if name == "TestTsTypeCheck" { rt_ts.testTsTypeCheck(ref c, ref t); }
    else if name == "TestArenaSliceStale" { rt_misc.testArenaSliceStale(ref c, ref t); }
    else if name == "TestAllocatorOption" { rt_misc.testAllocatorOption(ref c, ref t); }
    else if name == "TestNoMain" { rt_misc.testNoMain(ref c, ref t); }
    else if name == "TestLibrary" { rt_misc.testLibrary(ref c, ref t); }
    else if name == "TestPanicForward" { rt_misc.testPanicForward(ref c, ref t); }
    else if name == "TestRunArgs" { rt_misc.testRunArgs(ref c, ref t); }
    else if name == "TestSourcesFormatted" { rt_misc.testSourcesFormatted(ref c, ref t); }
    else if name == "TestSqliteNoLib" { rt_misc.testSqliteNoLib(ref c, ref t); }
    else if name == "TestSqliteCrossBuilds" { rt_misc.testSqliteCrossBuilds(ref c, ref t); }
    else if name == "TestSqliteBundled" { rt_misc.testSqliteBundled(ref c, ref t); }
    else if name == "TestTLS" { rt_misc.testTLS(ref c, ref t); }
    else if name == "TestTLSCrossBuilds" { rt_misc.testTLSCrossBuilds(ref c, ref t); }
    else if name == "TestQUICInterop" { rt_misc.testQUICInterop(ref c, ref t); }
    else if name == "TestDbus" { rt_misc.testDbus(ref c, ref t); }
    else if name == "TestX11" { rt_misc.testX11(ref c, ref t); }
    else if name == "TestDbusX11CrossBuilds" { rt_misc.testDbusX11CrossBuilds(ref c, ref t); }
    else if name == "TestCStructCallbacks" { rt_cabi.testCStructCallbacks(ref c, ref t); }
    else if name == "TestWin64StructABI" { rt_cabi.testWin64StructABI(ref c, ref t); }
    else if name == "TestWindowsRunPrograms" { rt_cabi.testWindowsRunPrograms(ref c, ref t); }
    else if name == "TestCFnPtrStructs" { rt_cabi.testCFnPtrStructs(ref c, ref t); }
    else if name == "TestParticlesLibraryPerTarget" { rt_cinterop.testParticlesLibraryPerTarget(ref c, ref t); }
    else if name == "TestParticlesBindingsUpToDate" { rt_cinterop.testParticlesBindingsUpToDate(ref c, ref t); }
    else if name == "TestParticlesRuns" { rt_cinterop.testParticlesRuns(ref c, ref t); }
    else if name == "TestStaticArchive" { rt_cinterop.testStaticArchive(ref c, ref t); }
    else if name == "TestStaticLinkFlag" { rt_cinterop.testStaticLinkFlag(ref c, ref t); }
    else if name == "TestStaticNotPIC" { rt_cinterop.testStaticNotPIC(ref c, ref t); }
    else if name == "TestStaticWindowsUndefinedCxx" { rt_cinterop.testStaticWindowsUndefinedCxx(ref c, ref t); }
    else if name == "TestStaticOsmx" { rt_cinterop.testStaticOsmx(ref c, ref t); }
    else if name == "TestStaticWeb" { rt_cinterop.testStaticWeb(ref c, ref t); }
    else if name == "TestOpenH264" { rt_cinterop.testOpenH264(ref c, ref t); }
    else if name == "TestDebugInfoELF" { rt_debug.testDebugInfoELF(ref c, ref t); }
    else if name == "TestNoDebugInfoByDefault" { rt_debug.testNoDebugInfoByDefault(ref c, ref t); }
    else if name == "TestDebugInfoARM64" { rt_debug.testDebugInfoARM64(ref c, ref t); }
    else if name == "TestDebugInfoMachO" { rt_debug.testDebugInfoMachO(ref c, ref t); }
    else if name == "TestDebugInfoPDB" { rt_debug.testDebugInfoPDB(ref c, ref t); }
    else if name == "TestDebugLLDB" { rt_debug.testDebugLLDB(ref c, ref t); }
    else if name == "TestDebugGDB" { rt_debug.testDebugGDB(ref c, ref t); }
    else if name == "TestComputeShaderGPU" { rt_gpu.testComputeShaderGPU(ref c, ref t); }
    else if name == "TestWorkgroupGPU" { rt_gpu.testWorkgroupGPU(ref c, ref t); }
    else if name == "TestSubgroupGPU" { rt_gpu.testSubgroupGPU(ref c, ref t); }
    else if name == "TestCoopMatrixGPU" { rt_gpu.testCoopMatrixGPU(ref c, ref t); }
    else if name == "TestGfxComputeGPU" { rt_gpu.testGfxComputeGPU(ref c, ref t); }
    else if name == "TestDrawShadersGPU" { rt_gpu.testDrawShadersGPU(ref c, ref t); }
    else if name == "TestGfxDrawGPU" { rt_gpu.testGfxDrawGPU(ref c, ref t); }
    else if name == "TestGfxMoreGPU" { rt_gpu.testGfxMoreGPU(ref c, ref t); }
    else if name == "TestGfxEngineGPU" { rt_gpu.testGfxEngineGPU(ref c, ref t); }
    else if name == "TestHostMemGPU" { rt_gpu.testHostMemGPU(ref c, ref t); }
    else if name == "TestUIFrameGPU" { rt_gpu.testUIFrameGPU(ref c, ref t); }
    else if name == "TestUIDrawGPU" { rt_gpu.testUIDrawGPU(ref c, ref t); }
    else if name == "TestWindowsImages" { rt_targets.testWindowsImages(ref c, ref t); }
    else if name == "TestMacImages" { rt_targets.testMacImages(ref c, ref t); }
    else if name == "TestWindowPrograms" { rt_targets.testWindowPrograms(ref c, ref t); }
    else if name == "TestARM64LinuxImages" { rt_targets.testARM64LinuxImages(ref c, ref t); }
    else if name == "TestWebImages" { rt_targets.testWebImages(ref c, ref t); }
    else if name == "TestEspImages" { rt_targets.testEspImages(ref c, ref t); }
    else if name == "TestUefiImages" { rt_targets.testUefiImages(ref c, ref t); }
    else if name == "TestUefiBoot" { rt_targets.testUefiBoot(ref c, ref t); }
    else if name == "TestUefiArm64Images" { rt_targets.testUefiArm64Images(ref c, ref t); }
    else if name == "TestUefiArm64Boot" { rt_targets.testUefiArm64Boot(ref c, ref t); }
    else if name == "TestSelfHost" { rt_selfhost.testSelfHost(ref c, ref t); }
    else if name == "TestSelfHostExpectations" { rt_selfhost.testSelfHostExpectations(ref c, ref t); }
    else { ref t.fatal("no such test"); }
}
