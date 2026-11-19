package tests

// C interop: examples/particles uses checked-in bindings (gfx.bi, from
// bic bindgen) with @link("gfx"), so it builds for every target without a
// C compiler, and each image imports the target's file for the library.

import (
	"bytes"
	"debug/elf"
	"debug/macho"
	"debug/pe"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
)

const particles = "../examples/particles/main.bi"

func TestParticlesLibraryPerTarget(t *testing.T) {
	// Linux: libgfx.so, found beside the executable first ($ORIGIN)
	ef, err := elf.NewFile(bytes.NewReader(crossBuild(t, particles, "linux")))
	if err != nil {
		t.Fatal(err)
	}
	libs, _ := ef.ImportedLibraries()
	if !contains(libs, "libgfx.so") {
		t.Errorf("linux: libraries %v, want libgfx.so", libs)
	}
	if rp, _ := ef.DynString(elf.DT_RUNPATH); len(rp) != 1 || rp[0] != "$ORIGIN" {
		t.Errorf("linux: RUNPATH %v, want $ORIGIN", rp)
	}

	// Windows: the gfx functions come from gfx.dll, the C library's from ucrt
	pf, err := pe.NewFile(bytes.NewReader(crossBuild(t, particles, "windows")))
	if err != nil {
		t.Fatal(err)
	}
	syms, _ := pf.ImportedSymbols()
	for _, want := range []string{"InitWindow:gfx.dll", "LoadDefaultTexture:gfx.dll", "WindowShouldClose:gfx.dll", "malloc:ucrtbase.dll"} {
		if !contains(syms, want) {
			t.Errorf("windows: missing import %s", want)
		}
	}

	// macOS: libgfx.dylib beside libSystem
	mf, err := macho.NewFile(bytes.NewReader(crossBuild(t, particles, "darwin")))
	if err != nil {
		t.Fatal(err)
	}
	mlibs, _ := mf.ImportedLibraries()
	if !contains(mlibs, "libgfx.dylib") || !contains(mlibs, "/usr/lib/libSystem.B.dylib") {
		t.Errorf("macos: libraries %v", mlibs)
	}
}

// The checked-in bindings are what bic bindgen makes of gfx.h today.
func TestParticlesBindingsUpToDate(t *testing.T) {
	if _, err := exec.LookPath(compiler.DefaultCC()); err != nil {
		t.Skip("no C compiler")
	}
	want, err := os.ReadFile("../examples/particles/gfx.bi")
	if err != nil {
		t.Fatal(err)
	}
	src, _, err := compiler.Bindgen(compiler.BindgenOptions{Header: "../examples/particles/gfx.h", Command: "bic bindgen gfx.h -o gfx.bi"})
	if err != nil {
		t.Fatal(err)
	}
	gen := compiler.BindgenHeader(compiler.BindgenOptions{Header: "gfx.h", Command: "bic bindgen gfx.h -o gfx.bi"}, "", []string{"linux", "windows", "darwin"}) +
		src[strings.Index(src, "\n\n")+1:]
	if gen != string(want) {
		t.Errorf("examples/particles/gfx.bi is stale; regenerate it with `bic bindgen gfx.h -o gfx.bi` there:\n%s", gen)
	}
}

// Built natively next to libgfx.so, particles runs and calls into C.
func TestParticlesRuns(t *testing.T) {
	cc, err := exec.LookPath(compiler.DefaultCC())
	if err != nil || runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("needs a C compiler on x86-64 Linux")
	}
	dir := t.TempDir()
	so := filepath.Join(dir, "libgfx.so")
	if out, err := exec.Command(cc, "-shared", "-fPIC", "-o", so, "../examples/particles/gfx.c").CombinedOutput(); err != nil {
		t.Fatalf("building libgfx.so: %v\n%s", err, out)
	}
	exe := filepath.Join(dir, "particles")
	if err := os.WriteFile(exe, crossBuild(t, particles, "linux"), 0755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(exe)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	for _, want := range []string{`[gfx] window 1280x720 "bismuth"`, "texture 16x16, red = 230", "[gfx] closed after 4 frames"} {
		if !strings.Contains(string(out), want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
}

func contains(xs []string, s string) bool {
	for _, x := range xs {
		if x == s {
			return true
		}
	}
	return false
}
