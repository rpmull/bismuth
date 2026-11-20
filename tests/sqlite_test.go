package tests

// std.db.sqlite without a SQLite library: sqlite/nolib.bi runs with
// BISMUTH_LIBSQLITE naming a missing file, so opening must fail cleanly.
// The programs in run/ use the system's SQLite on every OS.

import (
	"os"
	"os/exec"
	"testing"
)

func TestSqliteNoLib(t *testing.T) {
	if os.Getenv("BIC_INTERP") != "" {
		t.Skip("needs native code (dlopen)")
	}
	exe := bic(t)
	cmd := exec.Command(exe, "run", "--no-lint", "nolib.bi")
	cmd.Dir = "sqlite"
	cmd.Env = append(os.Environ(), "BISMUTH_LIBSQLITE=/nonexistent/libsqlite3.so")
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("nolib.bi: %v\n%s", err, out)
	}
	want, _ := os.ReadFile("sqlite/nolib.out")
	if string(out) != string(want) {
		t.Errorf("output mismatch\n--- got\n%s--- want\n%s", out, want)
	}
}

// The program builds for every target, as the ones in run/ do.
func TestSqliteCrossBuilds(t *testing.T) {
	for _, target := range []string{"windows", "darwin"} {
		crossBuild(t, "sqlite/nolib.bi", target)
	}
	crossBuildArch(t, "sqlite/nolib.bi", "linux", "arm64")
}
