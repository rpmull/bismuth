package tests

// Cross builds: every sample and test program must compile for Windows,
// macOS and arm64 Linux, and the images must be well formed as Go's own
// PE, Mach-O and ELF readers see them. (Running them is CI's job, on
// Windows and macOS hosts; arm64 programs also run here under qemu-aarch64
// or on an arm64 host.)

import (
	"bytes"
	"crypto/sha256"
	"debug/elf"
	"debug/macho"
	"debug/pe"
	"encoding/binary"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/compiler/backend"
	bielf "git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/opt"
	"git.philab.io/ryan/bismuth/std"
)

func crossBuild(t *testing.T, file, target string) []byte {
	return crossBuildArch(t, file, target, "")
}

func crossBuildArch(t *testing.T, file, target, arch string) []byte {
	t.Helper()
	res := compiler.CompileFile(file, std.Source{OS: target}, &compiler.Config{NoLint: true})
	if res.Diags.HasErrors() {
		t.Fatalf("%s for %s:\n%s", file, target, compiler.FormatDiags(res.Diags, false))
	}
	if err := opt.Optimize(res.Module, 2); err != nil {
		t.Fatal(err)
	}
	img, err := backend.Compile(res.Module, backend.Options{OptLevel: 2, OS: target, Arch: arch, Name: "prog"})
	if err != nil {
		t.Fatalf("%s for %s: %v", file, target, err)
	}
	return img
}

// programs lists the samples and test programs for target OS goos (a test
// program named name_<os>.bi is for that OS only).
func programs(t *testing.T, goos string) []string {
	a, _ := filepath.Glob("../samples/*.bi")
	b, _ := filepath.Glob("run/*.bi")
	if len(a) == 0 || len(b) == 0 {
		t.Fatal("no programs found")
	}
	var out []string
	for _, f := range append(a, b...) {
		if o := programOS(f); o == "" || o == goos {
			out = append(out, f)
		}
	}
	return out
}

func TestWindowsImages(t *testing.T) {
	for _, f := range programs(t, "windows") {
		img := crossBuild(t, f, "windows")
		pf, err := pe.NewFile(bytes.NewReader(img))
		if err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		oh, ok := pf.OptionalHeader.(*pe.OptionalHeader64)
		if !ok || pf.Machine != pe.IMAGE_FILE_MACHINE_AMD64 || oh.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_CUI {
			t.Fatalf("%s: not an x64 console executable", f)
		}
		if oh.DllCharacteristics&pe.IMAGE_DLLCHARACTERISTICS_DYNAMIC_BASE == 0 {
			t.Errorf("%s: not relocatable", f)
		}
		if m := manifestOf(t, pf); !strings.Contains(m, ">UTF-8</activeCodePage>") || strings.Contains(m, "dpiAwareness") {
			t.Errorf("%s: console manifest:\n%s", f, m)
		}
		syms, err := pf.ImportedSymbols()
		if err != nil {
			t.Fatalf("%s: imports: %v", f, err)
		}
		has := map[string]bool{}
		for _, s := range syms {
			has[s] = true
		}
		for _, want := range []string{"exit:ucrtbase.dll", "_write:ucrtbase.dll", "malloc:ucrtbase.dll"} {
			if !has[want] {
				t.Errorf("%s: missing import %s (have %v)", f, want, syms)
			}
		}
		for _, s := range syms {
			if s == "write:ucrtbase.dll" || s == "pthread_create:ucrtbase.dll" || s == "__errno_location:ucrtbase.dll" {
				t.Errorf("%s: imports the POSIX %s", f, s)
			}
		}
	}
}

func TestMacImages(t *testing.T) {
	for _, f := range programs(t, "darwin") {
		img := crossBuild(t, f, "darwin")
		mf, err := macho.NewFile(bytes.NewReader(img))
		if err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		if mf.Cpu != macho.CpuAmd64 || mf.Type != macho.TypeExec || mf.Flags&macho.FlagPIE == 0 {
			t.Fatalf("%s: not an x86-64 PIE executable", f)
		}
		libs, _ := mf.ImportedLibraries()
		if len(libs) != 1 || libs[0] != "/usr/lib/libSystem.B.dylib" {
			t.Errorf("%s: libraries %v", f, libs)
		}
		syms, _ := mf.ImportedSymbols()
		has := map[string]bool{}
		for _, s := range syms {
			has[s] = true
		}
		for _, want := range []string{"_write", "_malloc", "_isatty"} {
			if !has[want] {
				t.Errorf("%s: missing import %s", f, want)
			}
		}
		if has["___errno_location"] {
			t.Errorf("%s: imports Linux's __errno_location", f)
		}
		checkSignature(t, f, img)
	}
}

// manifestOf finds the application manifest in an image's .rsrc section
// (compiler/pe's tests check the resource tree itself).
func manifestOf(t *testing.T, pf *pe.File) string {
	t.Helper()
	s := pf.Section(".rsrc")
	if s == nil {
		t.Fatal("no .rsrc section")
	}
	data, err := s.Data()
	if err != nil {
		t.Fatal(err)
	}
	i, j := bytes.Index(data, []byte("<?xml")), bytes.Index(data, []byte("</assembly>"))
	if i < 0 || j < i {
		t.Fatal("no manifest in .rsrc")
	}
	return string(data[i : j+len("</assembly>")])
}

// checkSignature recomputes the ad-hoc signature's page hashes.
func checkSignature(t *testing.T, f string, img []byte) {
	le := binary.LittleEndian
	ncmds := le.Uint32(img[16:])
	off := uint32(32)
	var sigOff, sigSize uint32
	for i := uint32(0); i < ncmds; i++ {
		cmd, size := le.Uint32(img[off:]), le.Uint32(img[off+4:])
		if cmd == 0x1d {
			sigOff, sigSize = le.Uint32(img[off+8:]), le.Uint32(img[off+12:])
		}
		off += size
	}
	if sigOff == 0 || int(sigOff+sigSize) != len(img) {
		t.Fatalf("%s: no code signature at the end of the file", f)
	}
	be := binary.BigEndian
	sb := img[sigOff:]
	if be.Uint32(sb) != 0xfade0cc0 {
		t.Fatalf("%s: bad signature magic", f)
	}
	cd := sb[be.Uint32(sb[16:]):]
	hashOff, nCode, limit := be.Uint32(cd[16:]), be.Uint32(cd[28:]), be.Uint32(cd[32:])
	if limit != sigOff {
		t.Fatalf("%s: signature covers %d bytes, not %d", f, limit, sigOff)
	}
	for i := uint32(0); i < nCode; i++ {
		end := (i + 1) * 4096
		if end > limit {
			end = limit
		}
		sum := sha256.Sum256(img[i*4096 : end])
		if !bytes.Equal(cd[hashOff+32*i:hashOff+32*i+32], sum[:]) {
			t.Fatalf("%s: page %d hash mismatch", f, i)
		}
	}
}

// examples/window and the window event tests build for every target; a
// --gui build is a GUI-subsystem image importing user32 for its window.
func TestWindowPrograms(t *testing.T) {
	for _, target := range []string{"linux", "windows", "darwin"} {
		crossBuild(t, "../examples/window/main.bi", target)
	}
	crossBuild(t, "gui/events_windows.bi", "windows")
	crossBuild(t, "gui/events_wayland.bi", "linux")
	res := compiler.CompileFile("../examples/window/main.bi", std.Source{OS: "windows"}, &compiler.Config{NoLint: true})
	if res.Diags.HasErrors() {
		t.Fatal(compiler.FormatDiags(res.Diags, false))
	}
	if err := opt.Optimize(res.Module, 2); err != nil {
		t.Fatal(err)
	}
	img, err := backend.Compile(res.Module, backend.Options{OptLevel: 2, OS: "windows", Name: "window.exe", GUI: true})
	if err != nil {
		t.Fatal(err)
	}
	pf, err := pe.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	if oh := pf.OptionalHeader.(*pe.OptionalHeader64); oh.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_GUI {
		t.Errorf("subsystem %d, want GUI", oh.Subsystem)
	}
	if m := manifestOf(t, pf); !strings.Contains(m, ">PerMonitorV2</dpiAwareness>") || !strings.Contains(m, "Microsoft.Windows.Common-Controls") {
		t.Errorf("GUI manifest:\n%s", m)
	}
	syms, _ := pf.ImportedSymbols()
	found := false
	for _, s := range syms {
		if s == "CreateWindowExW:user32.dll" {
			found = true
		}
	}
	if !found {
		t.Errorf("no CreateWindowExW import from user32.dll in %v", syms)
	}
}

func TestARM64LinuxImages(t *testing.T) {
	for _, f := range programs(t, "linux") {
		img := crossBuildArch(t, f, "linux", "arm64")
		ef, err := elf.NewFile(bytes.NewReader(img))
		if err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		if ef.Machine != elf.EM_AARCH64 || ef.Type != elf.ET_DYN {
			t.Fatalf("%s: not an AArch64 PIE (%v %v)", f, ef.Machine, ef.Type)
		}
		for _, p := range ef.Progs {
			if p.Type == elf.PT_LOAD && p.Align < 0x10000 {
				t.Errorf("%s: segment aligned to %#x, not 64 KB", f, p.Align)
			}
		}
		want, err := os.ReadFile(strings.TrimSuffix(f, ".bi") + ".out")
		if err != nil {
			continue
		}
		exe := filepath.Join(t.TempDir(), "prog")
		if err := os.WriteFile(exe, img, 0o755); err != nil {
			t.Fatal(err)
		}
		cmd, ok := bielf.ARM64Command(exe)
		if !ok {
			continue // no arm64 host or qemu-aarch64 here
		}
		cmd.Dir = filepath.Dir(f)
		got, err := cmd.Output()
		if err != nil || !bytes.Equal(got, want) {
			t.Errorf("%s on arm64: %v\n%s", f, err, got)
		}
	}
}
