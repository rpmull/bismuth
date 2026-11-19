package tests

// C function pointers with struct arguments and results, called through
// addresses dlsym gives for a C library built here (Linux, with a C
// compiler): the same classification as direct extern calls. It runs for
// x86-64 (SysV) on an x86-64 host, and for arm64 (AAPCS64: HFAs in V
// registers, other structs in X registers or by reference, large results
// through X8) on an arm64 host or under qemu-aarch64 with
// aarch64-linux-gnu-gcc.

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"

	bielf "git.philab.io/ryan/bismuth/compiler/elf"
)

const cfnLibC = `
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
`

const cfnProg = `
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
    let lib = dl.open(os.args()[1]) ?? panic("cannot open the library");
    unsafe {
        let sumPair = core.bitcast<extern c fn(Pair, f64) : f64>(lib.sym("sumPair"));
        let makeBig = core.bitcast<extern c fn(f64) : Big>(lib.sym("makeBig"));
        let scaleV3 = core.bitcast<extern c fn(V3, f32) : V3>(lib.sym("scaleV3"));
        let bigSum = core.bitcast<extern c fn(Big) : int>(lib.sym("bigSum"));
        let mixedMake = core.bitcast<extern c fn(i32, f64) : Mixed>(lib.sym("mixedMake"));
        let mixedSum = core.bitcast<extern c fn(Mixed, Mixed) : f64>(lib.sym("mixedSum"));
        let intsMake = core.bitcast<extern c fn(i32) : Ints>(lib.sym("intsMake"));
        let intsSum = core.bitcast<extern c fn(Ints) : int>(lib.sym("intsSum"));
        let longsMake = core.bitcast<extern c fn(int) : Longs>(lib.sym("longsMake"));
        let longsSum = core.bitcast<extern c fn(Longs, int) : int>(lib.sym("longsSum"));
        let quadRev = core.bitcast<extern c fn(Quad) : Quad>(lib.sym("quadRev"));
        print("{sumPair(Pair { a: 1.5, b: 2.5 }, 10.0)}");
        let b = makeBig(1.0);
        print("{b.a} {b.b} {b.c} {b.d}");
        let v = scaleV3(V3 { x: 1.0, y: 2.0, z: 3.0 }, 2.0);
        print("{v.x} {v.y} {v.z}");
        print("{bigSum(b)}");
        let m = mixedMake(3, 0.5);
        print("{m.a} {m.b} {mixedSum(m, Mixed { a: 1, b: 0.25 })}");
        let i = intsMake(7);
        print("{i.a} {i.b} {i.c} {intsSum(i)}");
        let l = longsMake(4);
        print("{l.a} {l.b} {l.c} {longsSum(l, 3)} {l.a}");
        let q = quadRev(Quad { lo: V2 { x: 1.0, y: 2.0 }, hi: [3.0, 4.0] });
        print("{q.lo.x} {q.lo.y} {q.hi[0]} {q.hi[1]}");
    }
}
`

const cfnWant = "40.0\n1.0 2.0 3.0 4.0\n2.0 4.0 6.0\n4321\n" +
	"3 0.5 16.0\n7 14 21 211407\n4 5 6 662 4\n4.0 3.0 2.0 1.0\n"

func TestCFnPtrStructs(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("needs Linux")
	}
	for _, arch := range []string{"amd64", "arm64"} {
		t.Run(arch, func(t *testing.T) {
			ccName := "cc"
			if arch != runtime.GOARCH {
				if arch != "arm64" {
					t.Skip("needs native x86-64 Linux")
				}
				ccName = "aarch64-linux-gnu-gcc"
			}
			cc, err := exec.LookPath(ccName)
			if err != nil {
				t.Skip("no C compiler (" + ccName + ")")
			}
			dir := t.TempDir()
			so := filepath.Join(dir, "libcfn.so")
			if err := os.WriteFile(filepath.Join(dir, "cfn.c"), []byte(cfnLibC), 0o644); err != nil {
				t.Fatal(err)
			}
			if out, err := exec.Command(cc, "-O2", "-shared", "-fPIC", "-o", so, filepath.Join(dir, "cfn.c")).CombinedOutput(); err != nil {
				t.Fatalf("cc: %v\n%s", err, out)
			}
			src := filepath.Join(dir, "main.bi")
			if err := os.WriteFile(src, []byte(cfnProg), 0o644); err != nil {
				t.Fatal(err)
			}
			var cmd *exec.Cmd
			if arch == runtime.GOARCH {
				cmd = exec.Command(bic(t), "run", "--no-lint", src, so)
			} else {
				// compiled natively (an UnsupportedError fails the build)
				// and run under qemu-aarch64
				exe := filepath.Join(dir, "prog")
				if err := os.WriteFile(exe, crossBuildArch(t, src, "linux", "arm64"), 0o755); err != nil {
					t.Fatal(err)
				}
				var ok bool
				if cmd, ok = bielf.ARM64Command(exe, so); !ok {
					t.Skip("no qemu-aarch64 to run arm64 code")
				}
			}
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("%v\n%s", err, out)
			}
			if string(out) != cfnWant {
				t.Errorf("got\n%s\nwant\n%s", out, cfnWant)
			}
		})
	}
}
