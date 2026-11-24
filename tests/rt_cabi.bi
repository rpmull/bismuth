// rt_cabi: structs by value between Bismuth and C or C++ compiled by a C
// compiler, in both directions: Bismuth calling C, C calling `export c
// fn`s, and C++ objects called through `extern com fn` pointers (#20)
// (tests/cabi_test.go); and C function pointers taking and returning
// structs (cfnptr_test.go).
//
// On x86-64 Linux the library is built with the system's c++ (SysV and
// the Itanium C++ ABI). For Windows, clang builds a DLL for
// x86_64-pc-windows-msvc (the Microsoft x64 C and C++ ABIs), lld-link
// links it, and Wine runs the program bic builds with --target windows;
// the test is skipped without them. Wine also runs tests/run/*_windows.bi
// against their .out files.
//
// The sources below are raw strings with ` for each double quote.

import std.os;
import rt;

const CABI_CPP = r"
#ifdef _WIN32
#define API extern `C` __declspec(dllexport)
extern `C` int _fltused = 0;
#else
#define API extern `C`
#endif

struct B1 { unsigned char a; };
struct B2 { unsigned char a, b; };
struct B3 { unsigned char a, b, c; };
struct F1 { float x; };
struct F2 { float x, y; };
struct V3 { float x, y, z; };
struct D2 { double a, b; };
struct Big { long long a, b, c; };
struct P { int a; double b; };

// C calling Bismuth's export c fns
typedef double (*SumAll)(B1, B2, B3, F1, F2, V3, D2, Big, int);
API double callSumAll(SumAll f) {
    B1 a = {7}; B2 b = {10, 11}; B3 c = {20, 21, 22}; F1 d = {1.5f}; F2 e = {2, 4};
    V3 v = {1, 2, 3}; D2 g = {0.5, 1}; Big h = {3, 30, 300};
    return f(a, b, c, d, e, v, g, h, 1000);
}
API long long callMakers(B1 (*m1)(int), B2 (*m2)(int), B3 (*m3)(int), F1 (*mf1)(float), F2 (*mf2)(float)) {
    B1 a = m1(7); B2 b = m2(10); B3 c = m3(20); F1 d = mf1(1.5f); F2 e = mf2(2);
    return a.a + b.a * 10LL + b.b * 100LL + c.a * 1000LL + c.b * 10000LL + c.c * 100000LL +
           (long long)(d.x * 2) * 10000000LL + (long long)e.x * 100000000LL + (long long)e.y * 1000000000LL;
}
API double callBigMakers(V3 (*mv)(float), D2 (*md)(double), Big (*mb)(long long), P (*mp)(int, double)) {
    V3 v = mv(1); D2 d = md(0.5); Big b = mb(3); P p = mp(-4, 2.25);
    return v.x + v.y * 10 + v.z * 100 + d.a * 1000 + d.b * 10000 + b.a * 1e5 + b.b * 1e6 + b.c * 1e7 + p.a * 1e10 + p.b;
}
API double callSwaps(F2 (*sw)(F2), Big (*bp)(Big, long long)) {
    F2 s = sw(F2{1, 9}); Big b = bp(Big{3, 30, 300}, 5);
    return s.x * 10 + s.y + b.a * 100 + b.b * 1000 + b.c * 1e6;
}

// Bismuth calling C
API double takeAll(B1 a, B2 b, B3 c, F1 d, F2 e, V3 f, D2 g, Big h, int k) {
    return a.a + b.a * 2.0 + b.b * 3.0 + (c.a + c.b + c.c) * 5.0 + d.x + e.x * e.y + f.x + f.y + f.z + g.a * g.b + (h.a + h.b + h.c) + k;
}
API B3 giveB3(int k) { B3 r = {(unsigned char)k, (unsigned char)(k + 1), (unsigned char)(k + 2)}; return r; }
API F2 giveF2(float k) { F2 r = {k, k * 2}; return r; }
API V3 giveV3(float k) { V3 r = {k, k * 2, k * 3}; return r; }
API Big giveBig(long long k) { Big r = {k, k * 10, k * 100}; return r; }

// a C++ object: MSVC returns every struct from a method through a pointer
// passed after this; Itanium returns them as C functions do
struct H { unsigned long long p; };
struct IThing {
    virtual H getH(int k);
    virtual F1 getF1(float x);
    virtual Big getBig(int k, double d);
    virtual int add(int a, int b);
    long long base;
};
H IThing::getH(int k) { H h = {(unsigned long long)(base + k)}; return h; }
F1 IThing::getF1(float x) { F1 f = {x * 2}; return f; }
Big IThing::getBig(int k, double d) { Big b = {base, k, (long long)(d * 10)}; return b; }
int IThing::add(int a, int b) { return (int)base + a + b; }
static IThing thing;
API IThing *makeThing(long long base) { thing.base = base; return &thing; }
// C++ calling an object made in Bismuth
API long long useThing(IThing *t) {
    H h = t->getH(5); F1 f = t->getF1(1.25f); Big b = t->getBig(7, 0.5);
    return (long long)h.p + (long long)(f.x * 100) * 1000 + b.a * 100000 + b.b * 10000000 + b.c * 1000000000LL + t->add(1, 2) * 100000000000LL;
}
";

const CABI_PROG = r"
import std.interop.dl;
import std.os;

struct B1 { u8 a; }
struct B2 { u8 a; u8 b; }
struct B3 { u8 a; u8 b; u8 c; }
struct F1 { f32 x; }
struct F2 { f32 x; f32 y; }
struct V3 { f32 x; f32 y; f32 z; }
struct D2 { f64 a; f64 b; }
struct Big { i64 a; i64 b; i64 c; }
struct P { i32 a; f64 b; }
struct H { u64 p; }

export c fn sumAll(B1 a, B2 b, B3 c, F1 d, F2 e, V3 f, D2 g, Big h, i32 k) : f64 {
    f64(a.a) + f64(b.a) * 2.0 + f64(b.b) * 3.0 + f64(c.a + c.b + c.c) * 5.0 + f64(d.x) + f64(e.x * e.y) + f64(f.x + f.y + f.z) + g.a * g.b + f64(h.a + h.b + h.c) + f64(k)
}
export c fn mkB1(i32 k) : B1 { B1 { a: u8(k) } }
export c fn mkB2(i32 k) : B2 { B2 { a: u8(k), b: u8(k + 1) } }
export c fn mkB3(i32 k) : B3 { B3 { a: u8(k), b: u8(k + 1), c: u8(k + 2) } }
export c fn mkF1(f32 k) : F1 { F1 { x: k } }
export c fn mkF2(f32 k) : F2 { F2 { x: k, y: k * 2.0 } }
export c fn mkV3(f32 k) : V3 { V3 { x: k, y: k * 2.0, z: k * 3.0 } }
export c fn mkD2(f64 k) : D2 { D2 { a: k, b: k * 2.0 } }
export c fn mkBig(i64 k) : Big { Big { a: k, b: k * 10, c: k * 100 } }
export c fn mkP(i32 a, f64 b) : P { P { a: a, b: b } }
export c fn swapF2(F2 v) : F2 { F2 { x: v.y, y: v.x } }
export c fn bigPlus(Big v, i64 k) : Big { Big { a: v.a + k, b: v.b + k, c: v.c + k } }

struct Thing { *ThingVtbl vt; i64 base; }
struct ThingVtbl {
    extern com fn(*Thing, i32) : H getH;
    extern com fn(*Thing, f32) : F1 getF1;
    extern com fn(*Thing, i32, f64) : Big getBig;
    extern com fn(*Thing, i32, i32) : i32 add;
}

fn main() {
    let lib = dl.open(os.args()[1]) ?? panic(`cannot open the library`);
    unsafe {
        print(`callSumAll {core.bitcast<extern c fn(*u8) : f64>(lib.sym(`callSumAll`))(core.fnAddr(sumAll))}`);
        print(`callMakers {core.bitcast<extern c fn(*u8, *u8, *u8, *u8, *u8) : i64>(lib.sym(`callMakers`))(core.fnAddr(mkB1), core.fnAddr(mkB2), core.fnAddr(mkB3), core.fnAddr(mkF1), core.fnAddr(mkF2))}`);
        print(`callBigMakers {core.bitcast<extern c fn(*u8, *u8, *u8, *u8) : f64>(lib.sym(`callBigMakers`))(core.fnAddr(mkV3), core.fnAddr(mkD2), core.fnAddr(mkBig), core.fnAddr(mkP))}`);
        print(`callSwaps {core.bitcast<extern c fn(*u8, *u8) : f64>(lib.sym(`callSwaps`))(core.fnAddr(swapF2), core.fnAddr(bigPlus))}`);

        let takeAll = core.bitcast<extern c fn(B1, B2, B3, F1, F2, V3, D2, Big, i32) : f64>(lib.sym(`takeAll`));
        print(`takeAll {takeAll(mkB1(7), mkB2(10), mkB3(20), mkF1(1.5), mkF2(2.0), mkV3(1.0), mkD2(0.5), mkBig(3), 1000)}`);
        let b3 = core.bitcast<extern c fn(i32) : B3>(lib.sym(`giveB3`))(40);
        let f2 = core.bitcast<extern c fn(f32) : F2>(lib.sym(`giveF2`))(3.0);
        let v3 = core.bitcast<extern c fn(f32) : V3>(lib.sym(`giveV3`))(2.0);
        let big = core.bitcast<extern c fn(i64) : Big>(lib.sym(`giveBig`))(4);
        print(`give {b3.a} {b3.b} {b3.c} {f2.x} {f2.y} {v3.x} {v3.y} {v3.z} {big.a} {big.b} {big.c}`);

        let t = core.bitcast<extern c fn(i64) : *Thing>(lib.sym(`makeThing`))(100);
        let vt = t[0].vt;
        let h = vt[0].getH(t, 5);
        let f1 = vt[0].getF1(t, 1.25);
        let bg = vt[0].getBig(t, 7, 0.5);
        print(`C++ object {h.p} {f1.x} {bg.a} {bg.b} {bg.c} {vt[0].add(t, 1, 2)}`);
        print(`useThing C++ {core.bitcast<extern c fn(*Thing) : i64>(lib.sym(`useThing`))(t)}`);
        useMine(lib);
    }
}
";

// An object with MSVC-style methods, written as export c fns taking the
// result pointer after this, used by C++ code.
const CABI_MINE_WINDOWS = r"
export c fn tGetH(*Thing t, *H out, i32 k) : *H unsafe {
    out[0] = H { p: u64(t[0].base + i64(k)) };
    out
}
export c fn tGetF1(*Thing t, *F1 out, f32 x) : *F1 unsafe {
    out[0] = F1 { x: x * 2.0 };
    out
}
export c fn tGetBig(*Thing t, *Big out, i32 k, f64 d) : *Big unsafe {
    out[0] = Big { a: t[0].base, b: i64(k), c: i64(d * 10.0) };
    out
}
export c fn tAdd(*Thing t, i32 a, i32 b) : i32 unsafe { i32(t[0].base) + a + b }

fn useMine(view dl.Lib lib) unsafe {
    let vt = ThingVtbl {
        getH: core.bitcast<extern com fn(*Thing, i32) : H>(core.fnAddr(tGetH)),
        getF1: core.bitcast<extern com fn(*Thing, f32) : F1>(core.fnAddr(tGetF1)),
        getBig: core.bitcast<extern com fn(*Thing, i32, f64) : Big>(core.fnAddr(tGetBig)),
        add: core.bitcast<extern com fn(*Thing, i32, i32) : i32>(core.fnAddr(tAdd)),
    };
    let mine = Thing { vt: mem.addr(vt), base: 100 };
    print(`useThing Bismuth {core.bitcast<extern c fn(*Thing) : i64>(lib.sym(`useThing`))(mem.addr(mine))}`);
}
";

const CABI_MINE_UNIX = r"
fn useMine(view dl.Lib lib) {}
";

const CABI_WANT = "callSumAll 1724.0
callMakers 4232431207
callBigMakers -36969689176.75
callSwaps 305035891.0
takeAll 1724.0
give 40 41 42 3.0 6.0 2.0 4.0 6.0 4 40 400
C++ object 105 2.5 100 7 5 103
useThing C++ 10305080250105
";

fn unq(str s) : str { s.replace("`", "\"") }

fn testCStructCallbacks(ref rt.Ctx c, ref rt.T t) {
    if c.goos != "linux" || c.goarch != "amd64" {
        ref t.skip("needs native x86-64 Linux");
        return;
    }
    let cxx = rt.lookPath("c++");
    if cxx == null {
        ref t.skip("no C++ compiler");
        return;
    }
    let dir = rt.tempDir(ref c);
    let so = "{dir}/libcabi.so";
    if !rt.writeText(ref t, "{dir}/cabi.cpp", unq(CABI_CPP)) { return; }
    let r = rt.combined(rt.cmd([cxx, "-O2", "-fno-rtti", "-fno-exceptions", "-shared", "-fPIC", "-o", so, "{dir}/cabi.cpp"]));
    if !r.ok() {
        ref t.fatal("c++: {r.status()}\n{r.out}");
        return;
    }
    let src = "{dir}/main.bi";
    if !rt.writeText(ref t, src, unq(CABI_PROG).concat(unq(CABI_MINE_UNIX))) { return; }
    for profile in ["--release", "--debug"] {
        let out = rt.bicRun(c, dir, [profile], src, [so], []);
        if !out.ok() {
            ref t.fatal("{profile}: {out.status()}\n{out.out}");
            return;
        }
        if out.out != CABI_WANT { ref t.errorf("{profile}: got\n{out.out}\nwant\n{CABI_WANT}"); }
    }
}

fn testWin64StructABI(ref rt.Ctx c, ref rt.T t) {
    let wine = needWine(c, ref t);
    if wine == null { return; }
    let clang = rt.lookPath("clang");
    let lld = rt.lookPath("lld-link");
    if clang == null || lld == null {
        ref t.skip("needs clang and lld-link to build a Windows DLL");
        return;
    }
    let dir = rt.tempDir(ref c);
    if !rt.writeText(ref t, "{dir}/cabi.cpp", unq(CABI_CPP)) { return; }
    let obj = "{dir}/cabi.obj";
    let r = rt.combined(rt.cmd([clang, "--target=x86_64-pc-windows-msvc", "-O2", "-fno-rtti", "-fno-exceptions", "-c", "-o", obj, "{dir}/cabi.cpp"]));
    if !r.ok() {
        ref t.fatal("clang: {r.status()}\n{r.out}");
        return;
    }
    let r2 = rt.combined(rt.cmd([lld, "/dll", "/noentry", "/nodefaultlib", "/out:{dir}/cabi.dll", obj]));
    if !r2.ok() {
        ref t.fatal("lld-link: {r2.status()}\n{r2.out}");
        return;
    }
    let src = "{dir}/main.bi";
    if !rt.writeText(ref t, src, unq(CABI_PROG).concat(unq(CABI_MINE_WINDOWS))) { return; }
    let want = CABI_WANT.concat("useThing Bismuth 10305080250105\n");
    for profile in ["--release", "--debug"] {
        let prog = "{dir}/main.exe";
        if !rt.build(c, ref t, [profile, "--target", "windows"], src, prog) { return; }
        let got = runWine(ref t, wine, dir, ["main.exe", "cabi.dll"]);
        if got == null { return; }
        if got != want { ref t.errorf("{profile}: got\n{got}\nwant\n{want}"); }
    }
}

// testWindowsRunPrograms runs tests/run/*_windows.bi under Wine.
fn testWindowsRunPrograms(ref rt.Ctx c, ref rt.T t) {
    if c.goos == "windows" {
        ref t.skip("TestRun runs them natively");
        return;
    }
    let wine = needWine(c, ref t);
    if wine == null { return; }
    let dir = rt.tempDir(ref c);
    for f in rt.glob("{c.tests}/run", "_windows.bi") {
        let want = rt.readText("{rt.trimSuffix(f, ".bi")}.out");
        if want == null { continue; }
        // what Wine lacks, which TestRun checks on Windows itself
        let why = wineLacks(rt.readText(f) ?? "");
        if why != "" {
            ref t.log("{rt.base(f)}: left out, {why}");
            continue;
        }
        var List<WineStub> stubbed = [];
        for profile in ["--release", "--debug", "-Os"] {
            let prog = "{dir}/prog.exe";
            if !rt.build(c, ref t, [profile, "--target", "windows"], f, prog) {
                if rt.noCCompiler(ref c, ref t, rt.base(f)) { break; }
                return;
            }
            let got = runWine(ref t, wine, dir, ["prog.exe"]);
            if got == null { return; }
            let checked = wineNotImplemented(got, want, ref stubbed);
            if checked != want { ref t.errorf("{f} {profile}: output mismatch\n--- got\n{got}--- want\n{want}"); }
        }
        // each line Wine stubbed out is a skipped subtest, with the reason
        for st in stubbed {
            let maybe = rt.sub(ref c, t, "{rt.base(f)}/{st.label}");
            if maybe == null { continue; }
            var s = maybe;
            ref s.skip("Wine does not implement {st.api} (E_NOTIMPL)");
            rt.endSub(ref c, ref t, ref s);
        }
    }
}

// NOT_IMPLEMENTED is what a Windows test program prints after a line's
// label in place of its result when a Windows API returned E_NOTIMPL
// (HRESULT 0x80004001): "size: E_NOTIMPL from ResizePseudoConsole".
const NOT_IMPLEMENTED = ": E_NOTIMPL from ";

// WineStub is a line a program printed as E_NOTIMPL under Wine.
struct WineStub {
    str label;   // the line's label: "size"
    str api;     // the Windows function: "ResizePseudoConsole"
}

// wineNotImplemented returns got with each line that reports E_NOTIMPL
// (see NOT_IMPLEMENTED) replaced by want's line at the same place when
// that has the same label, so the rest of the output is still compared,
// and adds each to stubbed. Only Wine runs go through it: on Windows,
// TestRun compares the program's whole output, so the same line fails
// there.
fn wineNotImplemented(view str got, view str want, ref List<WineStub> stubbed) : str {
    let gl = got.split("\n");
    let wl = want.split("\n");
    if gl.len() != wl.len() { return got; }
    var b = StrBuf.new();
    for i, g in gl {
        if i > 0 { ref b.write("\n"); }
        let at = g.find(NOT_IMPLEMENTED);
        if at != null && g != wl[i] && wl[i].startsWith(g.sub(0, at + 2)) {
            let st = WineStub { label: g.sub(0, at), api: g.sub(at + NOT_IMPLEMENTED.len(), g.len()) };
            if !stubbed.contains(st) { ref stubbed.push(st); }
            ref b.write(wl[i]);
        } else {
            ref b.write(g);
        }
    }
    ref b.take()
}

// wineLacks says why a Windows program can't run under Wine, or "": Wine
// has no WinRT runtime classes (activation fails with REGDB_E_CLASSNOTREG),
// without a display no DXGI factory (DXGI_ERROR_UNSUPPORTED), no disk
// device interfaces for SetupAPI to list, and a process commit charge
// (K32GetProcessMemoryInfo's PrivateUsage) that doesn't follow Windows'.
fn wineLacks(view str src) : str {
    if src.contains("winrt.activate") { return "Wine has no WinRT classes"; }
    if src.contains("dxgi.createFactory") { return "Wine here has no DXGI factory"; }
    if src.contains("windows.deviceInterfaces") { return "Wine has no disk device interfaces"; }
    if src.contains("K32GetProcessMemoryInfo") { return "Wine's commit charge is not Windows'"; }
    ""
}

// wineCmd is a command run by Wine: Wine 9 can abort at startup
// ("free(): invalid pointer") with TMPDIR, TMP or TEMP set.
fn wineCmd(str wine, view List<str> args) : rt.Cmd {
    var argv = List<str>();
    ref argv.push(wine);
    ref argv.append(args);
    var cm = rt.cmd(argv);
    for u in ["TMPDIR", "TMP", "TEMP", "WINEDEBUG"] { ref cm.unset.push(u); }
    ref cm.env.push("WINEDEBUG=-all");
    cm
}

// needWine returns Wine's path, or skips the test when Wine is missing or
// cannot run a Windows program on this machine.
fn needWine(view rt.Ctx c, ref rt.T t) : str? {
    if c.goos != "linux" || c.goarch != "amd64" {
        ref t.skip("Wine runs Windows x64 programs on x86-64 Linux");
        return null;
    }
    let wine = rt.lookPath("wine");
    if wine == null {
        ref t.skip("no wine");
        return null;
    }
    let r = rt.combined(wineCmd(wine, ["cmd", "/c", "echo", "bismuth"]));
    if !r.ok() || !r.out.contains("bismuth") {
        ref t.skip("wine cannot run a Windows program here: {r.status()}\n{r.out}");
        return null;
    }
    wine
}

// runWine runs a Windows program in dir and returns its standard output.
fn runWine(ref rt.T t, str wine, str dir, view List<str> args) : str? {
    var cm = wineCmd(wine, args);
    cm.dir = dir;
    let r = rt.output(cm);
    if !r.ok() {
        ref t.fatal("wine {args[0]}: {r.status()}\n{r.out}{r.err}");
        return null;
    }
    r.out.replace("\r\n", "\n")
}

// ---------------------------------------------------------------- C function pointers

// C function pointers with struct arguments and results, called through
// addresses dlsym gives for a C library built here (Linux, with a C
// compiler): the same classification as direct extern calls. It runs for
// x86-64 (SysV) on an x86-64 host, and for arm64 (AAPCS64: HFAs in V
// registers, other structs in X registers or by reference, large results
// through X8) on an arm64 host or under qemu-aarch64 with
// aarch64-linux-gnu-gcc.

const CFN_LIB_C = r"
typedef struct { double a, b; } Pair;
typedef struct { double a, b, c, d; } Big;
typedef struct { float x, y, z; } V3;
typedef struct { int a; double b; } Mixed;
typedef struct { int a, b; short c; } Ints;
typedef struct { long a, b, c; } Longs;
typedef struct { struct { float x, y; } lo; float hi[2]; } Quad;
double sumPair(Pair p, double k) { return (p.a + p.b) * k; }
Big makeBig(double x) { Big r = {x, x + 1, x + 2, x + 3}; return r; }
V3 scaleV3(V3 v, float s) { V3 r = {v.x * s, v.y * s, v.z * s}; return r; }
long bigSum(Big b) { return (long)(b.a + 10 * b.b + 100 * b.c + 1000 * b.d); }
Mixed mixedMake(int a, double b) { Mixed m = {a, b}; return m; }
double mixedSum(Mixed m, Mixed n) { return m.a + m.b + 10 * (n.a + n.b); }
Ints intsMake(int k) { Ints r = {k, k * 2, (short)(k * 3)}; return r; }
long intsSum(Ints s) { return s.a + 100L * s.b + 10000L * s.c; }
Longs longsMake(long k) { Longs r = {k, k + 1, k + 2}; return r; }
long longsSum(Longs s, long k) { s.a *= k; return s.a + 10 * s.b + 100 * s.c; }
Quad quadRev(Quad q) { Quad r = {{q.hi[1], q.hi[0]}, {q.lo.y, q.lo.x}}; return r; }
";

const CFN_PROG = r"
import std.interop.dl;
import std.os;
struct Pair { f64 a; f64 b; }
struct Big { f64 a; f64 b; f64 c; f64 d; }
struct V3 { f32 x; f32 y; f32 z; }
struct Mixed { i32 a; f64 b; }
struct Ints { i32 a; i32 b; i16 c; }
struct Longs { int a; int b; int c; }
struct V2 { f32 x; f32 y; }
struct Quad { V2 lo; [2]f32 hi; }
fn main() {
    let lib = dl.open(os.args()[1]) ?? panic(`cannot open the library`);
    unsafe {
        let sumPair = core.bitcast<extern c fn(Pair, f64) : f64>(lib.sym(`sumPair`));
        let makeBig = core.bitcast<extern c fn(f64) : Big>(lib.sym(`makeBig`));
        let scaleV3 = core.bitcast<extern c fn(V3, f32) : V3>(lib.sym(`scaleV3`));
        let bigSum = core.bitcast<extern c fn(Big) : int>(lib.sym(`bigSum`));
        let mixedMake = core.bitcast<extern c fn(i32, f64) : Mixed>(lib.sym(`mixedMake`));
        let mixedSum = core.bitcast<extern c fn(Mixed, Mixed) : f64>(lib.sym(`mixedSum`));
        let intsMake = core.bitcast<extern c fn(i32) : Ints>(lib.sym(`intsMake`));
        let intsSum = core.bitcast<extern c fn(Ints) : int>(lib.sym(`intsSum`));
        let longsMake = core.bitcast<extern c fn(int) : Longs>(lib.sym(`longsMake`));
        let longsSum = core.bitcast<extern c fn(Longs, int) : int>(lib.sym(`longsSum`));
        let quadRev = core.bitcast<extern c fn(Quad) : Quad>(lib.sym(`quadRev`));
        print(`{sumPair(Pair { a: 1.5, b: 2.5 }, 10.0)}`);
        let b = makeBig(1.0);
        print(`{b.a} {b.b} {b.c} {b.d}`);
        let v = scaleV3(V3 { x: 1.0, y: 2.0, z: 3.0 }, 2.0);
        print(`{v.x} {v.y} {v.z}`);
        print(`{bigSum(b)}`);
        let m = mixedMake(3, 0.5);
        print(`{m.a} {m.b} {mixedSum(m, Mixed { a: 1, b: 0.25 })}`);
        let i = intsMake(7);
        print(`{i.a} {i.b} {i.c} {intsSum(i)}`);
        let l = longsMake(4);
        print(`{l.a} {l.b} {l.c} {longsSum(l, 3)} {l.a}`);
        let q = quadRev(Quad { lo: V2 { x: 1.0, y: 2.0 }, hi: [3.0, 4.0] });
        print(`{q.lo.x} {q.lo.y} {q.hi[0]} {q.hi[1]}`);
    }
}
";

const CFN_WANT = "40.0
1.0 2.0 3.0 4.0
2.0 4.0 6.0
4321
3 0.5 16.0
7 14 21 211407
4 5 6 662 4
4.0 3.0 2.0 1.0
";

fn testCFnPtrStructs(ref rt.Ctx c, ref rt.T t) {
    if c.goos != "linux" {
        ref t.skip("needs Linux");
        return;
    }
    for arch in ["amd64", "arm64"] {
        let maybe = rt.sub(ref c, t, arch);
        if maybe == null { continue; }
        var s = maybe;
        cfnArch(ref c, ref s, arch);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn cfnArch(ref rt.Ctx c, ref rt.T t, str arch) {
    var ccName = "cc";
    if arch != c.goarch {
        if arch != "arm64" {
            ref t.skip("needs native x86-64 Linux");
            return;
        }
        ccName = "aarch64-linux-gnu-gcc";
    }
    let cc = rt.lookPath(ccName);
    if cc == null {
        ref t.skip("no C compiler ({ccName})");
        return;
    }
    let dir = rt.tempDir(ref c);
    let so = "{dir}/libcfn.so";
    if !rt.writeText(ref t, "{dir}/cfn.c", CFN_LIB_C) { return; }
    let r = rt.combined(rt.cmd([cc, "-O2", "-shared", "-fPIC", "-o", so, "{dir}/cfn.c"]));
    if !r.ok() {
        ref t.fatal("cc: {r.status()}\n{r.out}");
        return;
    }
    let src = "{dir}/main.bi";
    if !rt.writeText(ref t, src, unq(CFN_PROG)) { return; }
    var out = rt.Res {};
    if arch == c.goarch {
        out = rt.bicRun(c, dir, [], src, [so], []);
    } else {
        // compiled natively (an unsupported construct fails the build)
        // and run under qemu-aarch64
        let img = rt.crossBuild(ref c, ref t, src, "linux", "arm64");
        if img == null { return; }
        let exe = "{dir}/prog";
        if !rt.writeExe(ref t, exe, img) { return; }
        let cm = rt.arm64Command(c, exe, [so]);
        if cm == null {
            ref t.skip("no qemu-aarch64 to run arm64 code");
            return;
        }
        out = rt.combined(cm);
    }
    if !out.ok() {
        ref t.fatal("{out.status()}\n{out.out}");
        return;
    }
    if out.out != CFN_WANT { ref t.errorf("got\n{out.out}\nwant\n{CFN_WANT}"); }
}
