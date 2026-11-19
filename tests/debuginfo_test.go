package tests

// Debug information (#12): tests/debug/game.bi built as --debug builds it
// (-Og, debug information) for each target. The DWARF line table is read
// with Go's debug/dwarf and compared with llvm-dwarfdump's and readelf's
// decoding; gdb (when installed) breaks on a source line and shows the
// backtrace and variables; the PDB of a Windows build is checked with
// llvm-pdbutil (when installed).

import (
	"bytes"
	"debug/dwarf"
	"debug/elf"
	"debug/macho"
	"debug/pe"
	"encoding/binary"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/opt"
	"git.philab.io/ryan/bismuth/std"
)

const debugProgram = "debug/game.bi"

// debugBuild compiles the debug program as --debug does, returning the
// image and, for Windows, the PDB.
func debugBuild(t *testing.T, target, arch string, debug bool) (img, pdb []byte) {
	t.Helper()
	res := compiler.CompileFile(debugProgram, std.Source{OS: target}, &compiler.Config{NoLint: true, Debug: debug})
	if res.Diags.HasErrors() {
		t.Fatal(compiler.FormatDiags(res.Diags, false))
	}
	if err := opt.Optimize(res.Module, 1); err != nil {
		t.Fatal(err)
	}
	img, pdb, err := backend.CompileDebug(res.Module, backend.Options{OptLevel: 1, FramePointer: true, DebugInfo: debug,
		OS: target, Arch: arch, Name: "game.exe", PDBName: "game.pdb"})
	if err != nil {
		t.Fatal(err)
	}
	return img, pdb
}

type lineRow struct {
	addr uint64
	line int
}

// sourceRows returns the line table rows for game.bi.
func sourceRows(t *testing.T, d *dwarf.Data) []lineRow {
	t.Helper()
	var rows []lineRow
	r := d.Reader()
	for {
		e, err := r.Next()
		if err != nil {
			t.Fatal(err)
		}
		if e == nil {
			break
		}
		if e.Tag != dwarf.TagCompileUnit {
			r.SkipChildren()
			continue
		}
		lr, err := d.LineReader(e)
		if err != nil || lr == nil {
			t.Fatalf("line table: %v", err)
		}
		var le dwarf.LineEntry
		for lr.Next(&le) == nil {
			if !le.EndSequence && le.File != nil && strings.HasSuffix(le.File.Name, "game.bi") && le.Line > 0 {
				rows = append(rows, lineRow{le.Address, le.Line})
			}
		}
	}
	return rows
}

// checkDWARF checks the line table and the functions and variables.
func checkDWARF(t *testing.T, d *dwarf.Data) []lineRow {
	t.Helper()
	rows := sourceRows(t, d)
	lines := map[int]bool{}
	for _, r := range rows {
		lines[r.line] = true
	}
	for _, want := range []int{11, 12, 13, 18, 19, 21, 25, 26, 27, 29} {
		if !lines[want] {
			t.Errorf("no line table row for game.bi:%d (rows %v)", want, rows)
		}
	}
	funcs := map[string][2]uint64{}
	vars := map[string]bool{}
	var cur string
	r := d.Reader()
	for {
		e, err := r.Next()
		if err != nil {
			t.Fatal(err)
		}
		if e == nil {
			break
		}
		switch e.Tag {
		case dwarf.TagSubprogram:
			cur, _ = e.Val(dwarf.AttrName).(string)
			lo, _ := e.Val(dwarf.AttrLowpc).(uint64)
			n, _ := e.Val(dwarf.AttrHighpc).(int64)
			funcs[cur] = [2]uint64{lo, lo + uint64(n)}
		case dwarf.TagVariable, dwarf.TagFormalParameter:
			name, _ := e.Val(dwarf.AttrName).(string)
			if e.Val(dwarf.AttrLocation) != nil {
				vars[cur+"."+name] = true
			}
		}
	}
	for _, f := range []string{"game.main", "game.sum", "game.damage"} {
		if funcs[f][1] <= funcs[f][0] {
			t.Errorf("no subprogram %s with a code range", f)
		}
	}
	for _, v := range []string{"game.sum.n", "game.sum.total", "game.sum.i", "game.damage.p", "game.damage.amount",
		"game.damage.before", "game.main.p", "game.main.d", "game.main.s", "game.main.ratio"} {
		if !vars[v] {
			t.Errorf("no location for %s", v)
		}
	}
	// the rows of game.sum's loop body lie inside game.sum
	in := false
	for _, r := range rows {
		if r.line == 19 && r.addr >= funcs["game.sum"][0] && r.addr < funcs["game.sum"][1] {
			in = true
		}
	}
	if !in {
		t.Errorf("game.bi:19 is not inside game.sum %x", funcs["game.sum"])
	}
	return rows
}

// toolRows decodes the line table with llvm-dwarfdump, which prints
// "address line column file ..." rows.
var dumpRow = regexp.MustCompile(`(?m)^0x([0-9a-f]+)\s+(\d+)\s+\d+\s+(\d+)\s`)

func checkWithTools(t *testing.T, exe string, rows []lineRow) {
	t.Helper()
	if _, err := exec.LookPath("llvm-dwarfdump"); err == nil {
		out, err := exec.Command("llvm-dwarfdump", "--verify", exe).CombinedOutput()
		if err != nil || !bytes.Contains(out, []byte("No errors.")) {
			t.Errorf("llvm-dwarfdump --verify: %v\n%s", err, out)
		}
		out, err = exec.Command("llvm-dwarfdump", "--debug-line", exe).Output()
		if err != nil {
			t.Fatal(err)
		}
		// file 1 is game.bi (the program's own file comes first)
		var got []lineRow
		for _, m := range dumpRow.FindAllStringSubmatch(string(out), -1) {
			a, _ := strconv.ParseUint(m[1], 16, 64)
			l, _ := strconv.Atoi(m[2])
			if m[3] == "1" && l > 0 {
				got = append(got, lineRow{a, l})
			}
		}
		if !sameRows(got, rows) {
			t.Errorf("llvm-dwarfdump's line table differs from debug/dwarf's:\n%v\n%v", got, rows)
		}
	} else {
		t.Log("llvm-dwarfdump not installed")
	}
	if _, err := exec.LookPath("readelf"); err == nil && !strings.HasSuffix(exe, ".macho") {
		out, err := exec.Command("readelf", "--debug-dump=decodedline", exe).CombinedOutput()
		if err != nil {
			t.Fatalf("readelf: %v\n%s", err, out)
		}
		// "game.bi   19   0x10a2   x" rows
		re := regexp.MustCompile(`(?m)^\S*game\.bi\s+(\d+)\s+0x([0-9a-f]+)`)
		var got []lineRow
		for _, m := range re.FindAllStringSubmatch(string(out), -1) {
			l, _ := strconv.Atoi(m[1])
			a, _ := strconv.ParseUint(m[2], 16, 64)
			if l > 0 {
				got = append(got, lineRow{a, l})
			}
		}
		if !sameRows(got, rows) {
			t.Errorf("readelf's line table differs from debug/dwarf's:\n%v\n%v", got, rows)
		}
	}
}

func sameRows(a, b []lineRow) bool {
	sort.Slice(a, func(i, j int) bool { return a[i].addr < a[j].addr })
	sort.Slice(b, func(i, j int) bool { return b[i].addr < b[j].addr })
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func TestDebugInfoELF(t *testing.T) {
	img, _ := debugBuild(t, "linux", "", true)
	f, err := elf.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	for _, s := range f.Sections {
		if strings.HasPrefix(s.Name, ".debug_") && s.Flags&elf.SHF_ALLOC != 0 {
			t.Errorf("%s is loaded at run time", s.Name)
		}
	}
	d, err := f.DWARF()
	if err != nil {
		t.Fatal(err)
	}
	rows := checkDWARF(t, d)
	exe := filepath.Join(t.TempDir(), "game")
	if err := os.WriteFile(exe, img, 0755); err != nil {
		t.Fatal(err)
	}
	checkWithTools(t, exe, rows)
}

func TestNoDebugInfoByDefault(t *testing.T) {
	img, _ := debugBuild(t, "linux", "", false)
	f, err := elf.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	for _, s := range f.Sections {
		if strings.HasPrefix(s.Name, ".debug") {
			t.Errorf("a build without -g has %s", s.Name)
		}
	}
	// the code is the same with and without debug information
	dimg, _ := debugBuild(t, "linux", "", true)
	df, _ := elf.NewFile(bytes.NewReader(dimg))
	a, _ := f.Section(".text").Data()
	b, _ := df.Section(".text").Data()
	if !bytes.Equal(a, b) {
		t.Error("debug information changed the code")
	}
}

func TestDebugInfoARM64(t *testing.T) {
	img, _ := debugBuild(t, "linux", "arm64", true)
	f, err := elf.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	d, err := f.DWARF()
	if err != nil {
		t.Fatal(err)
	}
	rows := checkDWARF(t, d)
	exe := filepath.Join(t.TempDir(), "game")
	if err := os.WriteFile(exe, img, 0755); err != nil {
		t.Fatal(err)
	}
	checkWithTools(t, exe, rows)
}

func TestDebugInfoMachO(t *testing.T) {
	img, _ := debugBuild(t, "darwin", "", true)
	f, err := macho.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	var segs []string
	for _, l := range f.Loads {
		if s, ok := l.(*macho.Segment); ok {
			segs = append(segs, s.Name)
			if s.Name == "__DWARF" && (s.Prot != 0 || s.Maxprot != 0) {
				t.Errorf("__DWARF is mapped with protection %d/%d", s.Prot, s.Maxprot)
			}
		}
	}
	if got := strings.Join(segs, " "); got != "__PAGEZERO __TEXT __DATA_CONST __DATA __DWARF __LINKEDIT" {
		t.Errorf("segments: %s", got)
	}
	checkSignature(t, debugProgram, img)
	d, err := f.DWARF()
	if err != nil {
		t.Fatal(err)
	}
	rows := checkDWARF(t, d)
	exe := filepath.Join(t.TempDir(), "game.macho")
	if err := os.WriteFile(exe, img, 0755); err != nil {
		t.Fatal(err)
	}
	checkWithTools(t, exe, rows)
}

func TestDebugInfoPDB(t *testing.T) {
	img, pdb := debugBuild(t, "windows", "", true)
	if pdb == nil {
		t.Fatal("no PDB")
	}
	if !bytes.HasPrefix(pdb, []byte("Microsoft C/C++ MSF 7.00\r\n\x1aDS")) {
		t.Fatal("not an MSF 7.0 file")
	}
	f, err := pe.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	oh := f.OptionalHeader.(*pe.OptionalHeader64)
	dd := oh.DataDirectory[6] // debug
	if dd.Size != 28 {
		t.Fatalf("debug directory: %+v", dd)
	}
	var rsds []byte
	for _, s := range f.Sections {
		if dd.VirtualAddress >= s.VirtualAddress && dd.VirtualAddress < s.VirtualAddress+s.VirtualSize {
			data, _ := s.Data()
			e := data[dd.VirtualAddress-s.VirtualAddress:]
			if binary.LittleEndian.Uint32(e[12:]) != 2 {
				t.Fatal("not a CodeView entry")
			}
			raw := binary.LittleEndian.Uint32(e[24:])
			n := binary.LittleEndian.Uint32(e[16:])
			rsds = img[raw : raw+n]
		}
	}
	if !bytes.HasPrefix(rsds, []byte("RSDS")) || !bytes.HasSuffix(rsds, []byte("game.pdb\x00")) {
		t.Fatalf("CodeView record %q", rsds)
	}
	if _, err := exec.LookPath("llvm-pdbutil"); err != nil {
		t.Skip("llvm-pdbutil not installed")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "game.pdb")
	if err := os.WriteFile(path, pdb, 0644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("llvm-pdbutil", "dump", "--all", path).CombinedOutput()
	if err != nil || bytes.Contains(out, []byte("rror")) {
		t.Fatalf("llvm-pdbutil dump --all: %v\n%s", err, out)
	}
	s := string(out)
	guid := rsds[4:20]
	want := []string{
		"S_LPROC32 [size = 48] `game.sum`", "S_LOCAL [size = 16] `total`", "S_DEFRANGE_REGISTER",
		"S_PUB32", "`game.damage`", "LF_STRUCTURE", "`Player`", "Age: 1",
		strings.ToUpper(guidString(guid)),
	}
	for _, w := range want {
		if !strings.Contains(s, w) {
			t.Errorf("llvm-pdbutil dump --all has no %q", w)
		}
	}
	// line tables: game.sum's loop body
	if !regexp.MustCompile(`\b19 [0-9A-F]{8}\b`).MatchString(s) {
		t.Errorf("no row for game.bi:19 in\n%s", s)
	}
}

// guidString formats a GUID as {XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}.
func guidString(g []byte) string {
	le := binary.LittleEndian
	h := func(b []byte) string {
		s := ""
		for _, x := range b {
			s += strconv.FormatUint(uint64(x>>4), 16) + strconv.FormatUint(uint64(x&15), 16)
		}
		return s
	}
	return "{" + strconv.FormatUint(uint64(le.Uint32(g)), 16) + "-" + h([]byte{g[5], g[4]}) + "-" + h([]byte{g[7], g[6]}) +
		"-" + h(g[8:10]) + "-" + h(g[10:16]) + "}"
}

// TestDebugLLDB does the same in lldb, stepping over a line.
func TestDebugLLDB(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("runs x86-64 Linux executables")
	}
	lldb, err := exec.LookPath("lldb")
	if err != nil {
		t.Skip("lldb not installed")
	}
	img, _ := debugBuild(t, "linux", "", true)
	dir := t.TempDir()
	exe := filepath.Join(dir, "game")
	if err := os.WriteFile(exe, img, 0755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(lldb, "--no-lldbinit", "--batch", "-o", "breakpoint set -f game.bi -l 19", "-o", "run",
		"-o", "frame variable", "-o", "thread step-over", "-o", "thread step-over", "-o", "frame variable",
		"-o", "process kill", exe)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	s := string(out)
	if err != nil {
		t.Fatalf("lldb: %v\n%s", err, s)
	}
	for _, want := range []string{
		"game.sum(n=10) at game.bi:19", "total = 0\n(long) i = 0",
		"game.sum(n=10) at game.bi:18", // stepped to the loop's back edge
		"total = 0\n(long) i = 1",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("lldb output has no %q:\n%s", want, s)
		}
	}
}

// TestDebugGDB breaks on a source line in gdb and checks the backtrace and
// the variables.
func TestDebugGDB(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("runs x86-64 Linux executables")
	}
	gdb, err := exec.LookPath("gdb")
	if err != nil {
		t.Skip("gdb not installed")
	}
	img, _ := debugBuild(t, "linux", "", true)
	dir := t.TempDir()
	exe := filepath.Join(dir, "game")
	if err := os.WriteFile(exe, img, 0755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(gdb, "-nx", "-batch",
		"-ex", "break game.bi:19", "-ex", "run", "-ex", "bt", "-ex", "info args", "-ex", "info locals",
		"-ex", "continue", "-ex", "continue", "-ex", "print total", "-ex", "print i",
		"-ex", "break game.bi:12", "-ex", "delete 1", "-ex", "run", "-ex", "print p.hp", "-ex", "print amount",
		"-ex", "next", "-ex", "print p.hp", "-ex", "print before",
		"-ex", "break game.bi:29", "-ex", "continue", "-ex", "info locals", "-ex", "kill", exe)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	s := string(out)
	if err != nil {
		t.Fatalf("gdb: %v\n%s", err, s)
	}
	for _, want := range []string{
		"Breakpoint 1, game.sum (n=10) at ",
		"game.bi:19",
		"#1  0x", "in game.main () at ",
		"n = 10", "total = 0\ni = 0",
		"$1 = 2\n$2 = 2", // third time round: total = 0 + 0 + 2
		"game.damage (p=..., amount=30) at ",
		"$3 = 100\n$4 = 30",
		"13\t    return before - p.hp;",
		"$5 = 70\n$6 = 100",
		"d = 30\ns = 90\nratio = 0.25",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("gdb output has no %q:\n%s", want, s)
		}
	}
}
