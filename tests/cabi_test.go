package tests

// Structs by value between Bismuth and C or C++ compiled by a C compiler,
// in both directions: Bismuth calling C, C calling `export c fn`s, and
// C++ objects called through `extern com fn` pointers (#20).
//
// On x86-64 Linux the library is built with the system's c++ (SysV and
// the Itanium C++ ABI). For Windows, clang builds a DLL for
// x86_64-pc-windows-msvc (the Microsoft x64 C and C++ ABIs), lld-link
// links it, and Wine runs the program bic builds with --target windows;
// the test is skipped without them. Wine also runs tests/run/*_windows.bi
// against their .out files.

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const cabiCpp = `
#ifdef _WIN32
#define API extern "C" __declspec(dllexport)
extern "C" int _fltused = 0;
#else
#define API extern "C"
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
`

const cabiProg = `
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
    let lib = dl.open(os.args()[1]) ?? panic("cannot open the library");
    unsafe {
        print("callSumAll {core.bitcast<extern c fn(*u8) : f64>(lib.sym("callSumAll"))(core.fnAddr(sumAll))}");
        print("callMakers {core.bitcast<extern c fn(*u8, *u8, *u8, *u8, *u8) : i64>(lib.sym("callMakers"))(core.fnAddr(mkB1), core.fnAddr(mkB2), core.fnAddr(mkB3), core.fnAddr(mkF1), core.fnAddr(mkF2))}");
        print("callBigMakers {core.bitcast<extern c fn(*u8, *u8, *u8, *u8) : f64>(lib.sym("callBigMakers"))(core.fnAddr(mkV3), core.fnAddr(mkD2), core.fnAddr(mkBig), core.fnAddr(mkP))}");
        print("callSwaps {core.bitcast<extern c fn(*u8, *u8) : f64>(lib.sym("callSwaps"))(core.fnAddr(swapF2), core.fnAddr(bigPlus))}");

        let takeAll = core.bitcast<extern c fn(B1, B2, B3, F1, F2, V3, D2, Big, i32) : f64>(lib.sym("takeAll"));
        print("takeAll {takeAll(mkB1(7), mkB2(10), mkB3(20), mkF1(1.5), mkF2(2.0), mkV3(1.0), mkD2(0.5), mkBig(3), 1000)}");
        let b3 = core.bitcast<extern c fn(i32) : B3>(lib.sym("giveB3"))(40);
        let f2 = core.bitcast<extern c fn(f32) : F2>(lib.sym("giveF2"))(3.0);
        let v3 = core.bitcast<extern c fn(f32) : V3>(lib.sym("giveV3"))(2.0);
        let big = core.bitcast<extern c fn(i64) : Big>(lib.sym("giveBig"))(4);
        print("give {b3.a} {b3.b} {b3.c} {f2.x} {f2.y} {v3.x} {v3.y} {v3.z} {big.a} {big.b} {big.c}");

        let t = core.bitcast<extern c fn(i64) : *Thing>(lib.sym("makeThing"))(100);
        let vt = t[0].vt;
        let h = vt[0].getH(t, 5);
        let f1 = vt[0].getF1(t, 1.25);
        let bg = vt[0].getBig(t, 7, 0.5);
        print("C++ object {h.p} {f1.x} {bg.a} {bg.b} {bg.c} {vt[0].add(t, 1, 2)}");
        print("useThing C++ {core.bitcast<extern c fn(*Thing) : i64>(lib.sym("useThing"))(t)}");
        useMine(lib);
    }
}
`

// An object with MSVC-style methods, written as export c fns taking the
// result pointer after this, used by C++ code.
const cabiMineWindows = `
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
    print("useThing Bismuth {core.bitcast<extern c fn(*Thing) : i64>(lib.sym("useThing"))(mem.addr(mine))}");
}
`

const cabiMineUnix = `
fn useMine(view dl.Lib lib) {}
`

const cabiWant = "callSumAll 1724.0\n" +
	"callMakers 4232431207\n" +
	"callBigMakers -36969689176.75\n" +
	"callSwaps 305035891.0\n" +
	"takeAll 1724.0\n" +
	"give 40 41 42 3.0 6.0 2.0 4.0 6.0 4 40 400\n" +
	"C++ object 105 2.5 100 7 5 103\n" +
	"useThing C++ 10305080250105\n"

func TestCStructCallbacks(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("needs native x86-64 Linux")
	}
	cxx, err := exec.LookPath("c++")
	if err != nil {
		t.Skip("no C++ compiler")
	}
	dir := t.TempDir()
	so := filepath.Join(dir, "libcabi.so")
	writeFile(t, filepath.Join(dir, "cabi.cpp"), cabiCpp)
	if out, err := exec.Command(cxx, "-O2", "-fno-rtti", "-fno-exceptions", "-shared", "-fPIC", "-o", so, filepath.Join(dir, "cabi.cpp")).CombinedOutput(); err != nil {
		t.Fatalf("c++: %v\n%s", err, out)
	}
	src := filepath.Join(dir, "main.bi")
	writeFile(t, src, cabiProg+cabiMineUnix)
	exe := bic(t)
	for _, profile := range []string{"--release", "--debug"} {
		out, err := exec.Command(exe, "run", "--no-lint", profile, src, so).CombinedOutput()
		if err != nil {
			t.Fatalf("%s: %v\n%s", profile, err, out)
		}
		if string(out) != cabiWant {
			t.Errorf("%s: got\n%s\nwant\n%s", profile, out, cabiWant)
		}
	}
}

func TestWin64StructABI(t *testing.T) {
	wine := needWine(t)
	clang, err1 := exec.LookPath("clang")
	lld, err2 := exec.LookPath("lld-link")
	if err1 != nil || err2 != nil {
		t.Skip("needs clang and lld-link to build a Windows DLL")
	}
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "cabi.cpp"), cabiCpp)
	obj := filepath.Join(dir, "cabi.obj")
	if out, err := exec.Command(clang, "--target=x86_64-pc-windows-msvc", "-O2", "-fno-rtti", "-fno-exceptions", "-c", "-o", obj, filepath.Join(dir, "cabi.cpp")).CombinedOutput(); err != nil {
		t.Fatalf("clang: %v\n%s", err, out)
	}
	if out, err := exec.Command(lld, "/dll", "/noentry", "/nodefaultlib", "/out:"+filepath.Join(dir, "cabi.dll"), obj).CombinedOutput(); err != nil {
		t.Fatalf("lld-link: %v\n%s", err, out)
	}
	src := filepath.Join(dir, "main.bi")
	writeFile(t, src, cabiProg+cabiMineWindows)
	exe := bic(t)
	want := cabiWant + "useThing Bismuth 10305080250105\n"
	for _, profile := range []string{"--release", "--debug"} {
		prog := filepath.Join(dir, "main.exe")
		if out, err := exec.Command(exe, "build", "--no-lint", profile, "--target", "windows", "-o", prog, src).CombinedOutput(); err != nil {
			t.Fatalf("%s: %v\n%s", profile, err, out)
		}
		if got := runWine(t, wine, dir, "main.exe", "cabi.dll"); got != want {
			t.Errorf("%s: got\n%s\nwant\n%s", profile, got, want)
		}
	}
}

// TestWindowsRunPrograms runs tests/run/*_windows.bi under Wine.
func TestWindowsRunPrograms(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("TestRun runs them natively")
	}
	wine := needWine(t)
	files, _ := filepath.Glob("run/*_windows.bi")
	exe := bic(t)
	dir := t.TempDir()
	for _, f := range files {
		want, err := os.ReadFile(strings.TrimSuffix(f, ".bi") + ".out")
		if err != nil {
			continue
		}
		for _, profile := range []string{"--release", "--debug", "-Os"} {
			prog := filepath.Join(dir, "prog.exe")
			if out, err := exec.Command(exe, "build", "--no-lint", profile, "--target", "windows", "-o", prog, f).CombinedOutput(); err != nil {
				t.Fatalf("%s %s: %v\n%s", f, profile, err, out)
			}
			if got := runWine(t, wine, dir, "prog.exe"); got != string(want) {
				t.Errorf("%s %s: output mismatch\n--- got\n%s--- want\n%s", f, profile, got, want)
			}
		}
	}
}

func writeFile(t *testing.T, path, s string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(s), 0o644); err != nil {
		t.Fatal(err)
	}
}

// wineEnv is the environment Wine runs in: Wine 9 can abort at startup
// ("free(): invalid pointer") with TMPDIR, TMP or TEMP set.
func wineEnv() []string {
	var env []string
	for _, e := range os.Environ() {
		if k, _, _ := strings.Cut(e, "="); k != "TMPDIR" && k != "TMP" && k != "TEMP" && k != "WINEDEBUG" {
			env = append(env, e)
		}
	}
	return append(env, "WINEDEBUG=-all")
}

// needWine returns Wine's path, or skips the test when Wine is missing or
// cannot run a Windows program on this machine.
func needWine(t *testing.T) string {
	t.Helper()
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("Wine runs Windows x64 programs on x86-64 Linux")
	}
	wine, err := exec.LookPath("wine")
	if err != nil {
		t.Skip("no wine")
	}
	cmd := exec.Command(wine, "cmd", "/c", "echo", "bismuth")
	cmd.Env = wineEnv()
	if out, err := cmd.CombinedOutput(); err != nil || !strings.Contains(string(out), "bismuth") {
		t.Skipf("wine cannot run a Windows program here: %v\n%s", err, out)
	}
	return wine
}

// runWine runs a Windows program in dir and returns its standard output.
func runWine(t *testing.T, wine, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command(wine, args...)
	cmd.Dir = dir
	cmd.Env = wineEnv()
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("wine %s: %v\n%s%s", args[0], err, out, stderr.String())
	}
	return strings.ReplaceAll(string(out), "\r\n", "\n")
}
