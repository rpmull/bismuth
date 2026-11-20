package tests

// The self-hosted compiler (selfhost/) is a Bismuth compiler written in
// Bismuth. These tests build it with bic (stage 1), have stage 1 build it
// (stage 2) and stage 2 build it again (stage 3): stages 2 and 3 must be
// byte-identical. Then every program in selfhost/testdata is compiled by
// stage 1 and stage 2, which must produce identical executables whose
// output matches the program's .out file, and bic must agree with the
// .out file too, so the expected output is the language's own.

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const selfhostDir = "../selfhost"

func needSelfHost(t *testing.T) {
	t.Helper()
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("the self-hosted compiler builds x86-64 Linux executables and runs there")
	}
}

func run(t *testing.T, dir, exe string, args ...string) []byte {
	t.Helper()
	cmd := exec.Command(exe, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s %s: %v\n%s", exe, strings.Join(args, " "), err, out)
	}
	return out
}

func readFile(t *testing.T, path string) []byte {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// selfHostStages builds stages 1, 2 and 3 into dir and returns their paths.
func selfHostStages(t *testing.T, dir string) (string, string, string) {
	t.Helper()
	exe := bic(t)
	src, _ := filepath.Abs(selfhostDir)
	s1 := filepath.Join(dir, "stage1")
	s2 := filepath.Join(dir, "stage2")
	s3 := filepath.Join(dir, "stage3")
	run(t, src, exe, "build", "--no-lint", "-o", s1, "bic.bi")
	run(t, src, s1, "-o", s2, "bic.bi")
	run(t, src, s2, "-o", s3, "bic.bi")
	return s1, s2, s3
}

func TestSelfHost(t *testing.T) {
	needSelfHost(t)
	dir := t.TempDir()
	s1, s2, s3 := selfHostStages(t, dir)

	t.Run("fixed point", func(t *testing.T) {
		if !bytes.Equal(readFile(t, s2), readFile(t, s3)) {
			t.Fatal("stage 2 and stage 3 differ: the self-hosted compiler does not reproduce itself")
		}
	})

	t.Run("unoptimized build reproduces", func(t *testing.T) {
		// -O0 skips the IR optimizer: stage 1 and stage 2 must still agree
		src, _ := filepath.Abs(selfhostDir)
		a := filepath.Join(dir, "o0-by-stage1")
		b := filepath.Join(dir, "o0-by-stage2")
		run(t, src, s1, "-O0", "-o", a, "bic.bi")
		run(t, src, s2, "-O0", "-o", b, "bic.bi")
		if !bytes.Equal(readFile(t, a), readFile(t, b)) {
			t.Fatal("stage 1 and stage 2 build different -O0 compilers")
		}
		// and the unoptimized compiler builds the same optimized stage 3
		c := filepath.Join(dir, "stage3-by-o0")
		run(t, src, a, "-o", c, "bic.bi")
		if !bytes.Equal(readFile(t, c), readFile(t, s3)) {
			t.Fatal("the -O0 compiler builds a different compiler than stage 2 does")
		}
	})

	programs, _ := filepath.Glob(filepath.Join(selfhostDir, "testdata", "*.bi"))
	programs = append(programs, filepath.Join(selfhostDir, "testdata", "modules", "main.bi"))
	for _, p := range programs {
		p := p
		name := strings.TrimPrefix(filepath.ToSlash(p), selfhostDir+"/testdata/")
		for _, opt := range []string{"", "-O0"} {
			opt := opt
			t.Run(name+opt, func(t *testing.T) {
				srcDir, _ := filepath.Abs(filepath.Dir(p))
				base := filepath.Base(p)
				want := readFile(t, strings.TrimSuffix(p, ".bi")+".out")
				var exes []string
				for _, stage := range []string{s1, s2} {
					out := filepath.Join(t.TempDir(), "prog")
					args := []string{"-o", out, base}
					if opt != "" {
						args = append([]string{opt}, args...)
					}
					run(t, srcDir, stage, args...)
					exes = append(exes, out)
				}
				if !bytes.Equal(readFile(t, exes[0]), readFile(t, exes[1])) {
					t.Fatal("stage 1 and stage 2 build different executables")
				}
				cmd := exec.Command(exes[1])
				cmd.Dir = srcDir
				var stdout, stderr bytes.Buffer
				cmd.Stdout = &stdout
				cmd.Stderr = &stderr
				err := cmd.Run()
				if base == "panic.bi" {
					if err == nil || !strings.Contains(stderr.String(), "panic: index 3 out of range for length 3") {
						t.Fatalf("want an index panic, got err %v, stderr %q", err, stderr.String())
					}
				} else if err != nil {
					t.Fatalf("%v\n%s", err, stderr.String())
				}
				if got := stdout.String(); got != string(want) {
					t.Errorf("output mismatch\n--- got\n%s--- want\n%s", got, want)
				}
			})
		}
	}
}

// TestSelfHostExpectations checks the .out files against bic itself.
func TestSelfHostExpectations(t *testing.T) {
	exe := bic(t)
	programs, _ := filepath.Glob(filepath.Join(selfhostDir, "testdata", "*.bi"))
	programs = append(programs, filepath.Join(selfhostDir, "testdata", "modules", "main.bi"))
	for _, p := range programs {
		p := p
		t.Run(filepath.Base(p), func(t *testing.T) {
			want := readFile(t, strings.TrimSuffix(p, ".bi")+".out")
			cmd := exec.Command(exe, "run", "--no-lint", filepath.Base(p))
			cmd.Dir = filepath.Dir(p)
			var stdout bytes.Buffer
			cmd.Stdout = &stdout
			err := cmd.Run()
			if filepath.Base(p) != "panic.bi" && err != nil {
				t.Fatal(err)
			}
			if got := stdout.String(); got != string(want) {
				t.Errorf("bic disagrees with %s\n--- got\n%s--- want\n%s", filepath.Base(p), got, want)
			}
		})
	}
}
