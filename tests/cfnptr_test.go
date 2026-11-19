package tests

// C function pointers with struct arguments and results, called through
// addresses dlsym gives for a C library built here (Linux, with a C
// compiler): the same SysV classification as direct extern calls.

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

const cfnLibC = `
typedef struct { double a, b; } Pair;
typedef struct { double a, b, c, d; } Big;
typedef struct { float x, y, z; } V3;
double sumPair(Pair p, double k) { return (p.a + p.b) * k; }
Big makeBig(double x) { Big r = {x, x + 1, x + 2, x + 3}; return r; }
V3 scaleV3(V3 v, float s) { V3 r = {v.x * s, v.y * s, v.z * s}; return r; }
long bigSum(Big b) { return (long)(b.a + 10 * b.b + 100 * b.c + 1000 * b.d); }
`

const cfnProg = `
import std.interop.dl;
import std.os;
struct Pair { f64 a; f64 b; }
struct Big { f64 a; f64 b; f64 c; f64 d; }
struct V3 { f32 x; f32 y; f32 z; }
fn main() {
    let lib = dl.open(os.args()[1]) ?? panic("cannot open the library");
    unsafe {
        let sumPair = core.bitcast<extern c fn(Pair, f64) : f64>(lib.sym("sumPair"));
        let makeBig = core.bitcast<extern c fn(f64) : Big>(lib.sym("makeBig"));
        let scaleV3 = core.bitcast<extern c fn(V3, f32) : V3>(lib.sym("scaleV3"));
        let bigSum = core.bitcast<extern c fn(Big) : int>(lib.sym("bigSum"));
        print("{sumPair(Pair { a: 1.5, b: 2.5 }, 10.0)}");
        let b = makeBig(1.0);
        print("{b.a} {b.b} {b.c} {b.d}");
        let v = scaleV3(V3 { x: 1.0, y: 2.0, z: 3.0 }, 2.0);
        print("{v.x} {v.y} {v.z}");
        print("{bigSum(b)}");
    }
}
`

func TestCFnPtrStructs(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("needs native x86-64 Linux")
	}
	cc, err := exec.LookPath("cc")
	if err != nil {
		t.Skip("no C compiler")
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
	out, err := exec.Command(bic(t), "run", "--no-lint", src, so).CombinedOutput()
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	want := "40.0\n1.0 2.0 3.0 4.0\n2.0 4.0 6.0\n4321\n"
	if string(out) != want {
		t.Errorf("got\n%s\nwant\n%s", out, want)
	}
}
