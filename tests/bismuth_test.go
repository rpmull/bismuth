// Package tests runs the Bismuth test suites:
//
//	tests/run/*.bi     programs whose output must match the .out file
//	                   (name_windows.bi and the like run on that OS only)
//	tests/errors/*.bi  programs that must fail with the "// error:" text
//
// Run programs natively (default) or with BIC_INTERP=1 through the IR
// interpreter (programs that need threads or the network are skipped then).
package tests

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func bic(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	exe := filepath.Join(dir, "bic")
	cmd := exec.Command("go", "build", "-o", exe, "../cmd/bic")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("building bic: %v\n%s", err, out)
	}
	return exe
}

var interpOnly = map[string]bool{
	"basics.bi": true, "features.bi": true, "voidresults.bi": true,
	"collections_set.bi": true, "collections_seq.bi": true, "collections_sorted.bi": true,
	"collections_drops.bi": true, "linq_ops.bi": true, "linq_sources.bi": true, "temps.bi": true,
	"fmtfill.bi": true, "refcall_try.bi": true, "result_nullable.bi": true, "core_fields.bi": true, "partial_typeargs.bi": true, "structlit_heads.bi": true, "narrowing.bi": true, "narrowpaths.bi": true,
	"nullable_result.bi": true, "safe_method_prop.bi": true,
}

func TestRun(t *testing.T) {
	exe := bic(t)
	interp := os.Getenv("BIC_INTERP") != ""
	files, _ := filepath.Glob("run/*.bi")
	for _, f := range files {
		f := f
		t.Run(filepath.Base(f), func(t *testing.T) {
			want, err := os.ReadFile(strings.TrimSuffix(f, ".bi") + ".out")
			if err != nil {
				t.Skip("no .out file")
			}
			if o := programOS(f); o != "" && o != runtime.GOOS {
				t.Skipf("runs on %s only", o)
			}
			args := []string{"run"}
			if interp {
				if !interpOnly[filepath.Base(f)] {
					t.Skip("needs native code (threads, files or sockets)")
				}
				args = append(args, "--interp")
			}
			args = append(args, "--no-lint", filepath.Base(f))
			cmd := exec.Command(exe, args...)
			cmd.Dir = filepath.Dir(f)
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("%v\n%s", err, out)
			}
			if got := string(out); got != string(want) {
				t.Errorf("output mismatch\n--- got\n%s--- want\n%s", got, want)
			}
		})
	}
}

// programOS returns the OS a test program named name_<os>.bi is for, or "".
func programOS(file string) string {
	base := strings.TrimSuffix(filepath.Base(file), ".bi")
	for _, o := range []string{"windows", "linux", "darwin"} {
		if strings.HasSuffix(base, "_"+o) {
			return o
		}
	}
	return ""
}

func TestErrors(t *testing.T) {
	exe := bic(t)
	files, _ := filepath.Glob("errors/*.bi")
	for _, f := range files {
		f := f
		t.Run(filepath.Base(f), func(t *testing.T) {
			src, _ := os.ReadFile(f)
			var wants []string
			for _, line := range strings.Split(string(src), "\n") {
				if i := strings.Index(line, "// error:"); i >= 0 {
					wants = append(wants, strings.TrimSpace(line[i+len("// error:"):]))
				}
			}
			cmd := exec.Command(exe, "check", "--no-lint", f)
			out, err := cmd.CombinedOutput()
			if err == nil {
				t.Fatalf("expected a compile error, got success")
			}
			for _, w := range wants {
				if !strings.Contains(string(out), w) {
					t.Errorf("missing error %q in:\n%s", w, out)
				}
			}
		})
	}
}
