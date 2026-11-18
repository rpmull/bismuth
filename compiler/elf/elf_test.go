package elf

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	. "git.philab.io/ryan/bismuth/compiler/x86"
)

func runImage(t *testing.T, img []byte) (string, int) {
	t.Helper()
	dir := t.TempDir()
	exe := filepath.Join(dir, "prog")
	if err := os.WriteFile(exe, img, 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(exe)
	var out, errb bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errb
	err := cmd.Run()
	out.Write(errb.Bytes())
	code := 0
	if ee, ok := err.(*exec.ExitError); ok {
		code = ee.ExitCode()
	} else if err != nil {
		t.Fatal(err)
	}
	if code < 0 || code > 255 {
		t.Fatalf("crashed: %v\n%s", err, out.String())
	}
	return out.String(), code
}

func TestHelloPutsExit(t *testing.T) {
	a := New()
	// main: rsp is 8 mod 16 on entry.
	a.ALU(SUB, 8, R(RSP), Imm(8))
	a.Lea(8, RDI, RIPSym("msg", 0))
	a.CallInd(M(GOTSym("puts")))
	// load a pointer stored in data (internal relocation) and puts it
	a.Mov(8, R(RDI), M(RIPSym("ptr", 0)))
	a.CallInd(M(GOTSym("puts")))
	// fputs(msg2, stderr) through the imported data object
	a.Mov(8, R(RSI), M(GOTSym("stderr")))
	a.Mov(8, R(RSI), M(BaseDisp(RSI, 0)))
	a.Lea(8, RDI, RIPSym("msg", 6))
	a.CallInd(M(GOTSym("fputs")))
	// counter in bss
	a.ALU(ADD, 8, M(RIPSym("counter", 0)), Imm(42))
	a.Mov(4, R(RDI), M(RIPSym("counter", 0)))
	a.CallInd(M(GOTSym("exit")))
	a.Ud2()
	code, rel, err := a.Finish()
	if err != nil {
		t.Fatal(err)
	}
	p := &Program{
		Text:       code,
		TextRelocs: rel,
		Rodata:     []byte("hello\nworld\n\x00second\x00"),
		Relro:      make([]byte, 8),
		RelroAlign: 8,
		BssSize:    8,
		BssAlign:   8,
		DataRelocs: []DataReloc{{Section: Relro, Off: 0, Sym: "msg", Addend: 13}},
		Symbols: []Symbol{
			{Name: "main", Section: Text, Off: 0, Size: int64(len(code)), Func: true, Export: true},
			{Name: "msg", Section: Rodata, Off: 0, Size: 20},
			{Name: "ptr", Section: Relro, Off: 0, Size: 8},
			{Name: "counter", Section: Bss, Off: 0, Size: 8},
		},
		ImportData: map[string]bool{"stderr": true},
		Entry:      "main",
	}
	img, err := Link(p)
	if err != nil {
		t.Fatal(err)
	}
	out, status := runImage(t, img)
	if out != "hello\nworld\n\nsecond\nworld\n" || status != 42 {
		t.Fatalf("got %q status %d", out, status)
	}
	// readelf sanity: dynamic symbol main exported, BIND_NOW, PIE.
	if _, err := exec.LookPath("readelf"); err == nil {
		dir := t.TempDir()
		exe := filepath.Join(dir, "prog")
		os.WriteFile(exe, img, 0o755)
		o, err := exec.Command("readelf", "-W", "-d", "--dyn-syms", "-l", exe).CombinedOutput()
		if err != nil {
			t.Fatalf("readelf: %v\n%s", err, o)
		}
		s := string(o)
		for _, want := range []string{"NOW PIE", "BIND_NOW", "libc.so.6", " main", "GNU_RELRO", "GNU_STACK"} {
			if !strings.Contains(s, want) {
				t.Errorf("readelf output lacks %q:\n%s", want, s)
			}
		}
		if strings.Contains(s, "Warning") {
			t.Errorf("readelf warnings:\n%s", s)
		}
	}
}

func TestLibmAndRunpath(t *testing.T) {
	a := New()
	a.ALU(SUB, 8, R(RSP), Imm(8))
	// printf("%.3f\n", cos(0.0)) -> 1.000; exit code from (int)cos(0)
	a.SSE(XORPD, X0, R(X0))
	a.CallInd(M(GOTSym("cos")))
	a.Lea(8, RDI, RIPSym("fmt", 0))
	a.Mov(4, R(RAX), Imm(1))
	a.CallInd(M(GOTSym("printf")))
	a.Mov(4, R(RAX), Imm(7))
	a.ALU(ADD, 8, R(RSP), Imm(8))
	a.Ret()
	code, rel, err := a.Finish()
	if err != nil {
		t.Fatal(err)
	}
	img, err := Link(&Program{
		Text: code, TextRelocs: rel,
		Rodata:  []byte("%.3f\n\x00"),
		Symbols: []Symbol{{Name: "main", Section: Text, Func: true}, {Name: "fmt", Section: Rodata}},
		Needed:  []string{"libm.so.6"},
		RunPath: []string{"/nonexistent"},
		Entry:   "main",
	})
	if err != nil {
		t.Fatal(err)
	}
	out, status := runImage(t, img)
	if out != "1.000\n" || status != 7 {
		t.Fatalf("got %q status %d", out, status)
	}
}
