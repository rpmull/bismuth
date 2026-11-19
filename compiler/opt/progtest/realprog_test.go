package progtest

import (
	"errors"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
	"git.philab.io/ryan/bismuth/std"
)

// Real programs: compile tests/run/*.bi and examples with the frontend,
// then compare the interpreter's stdout before and after optimization at
// every level. Files the frontend cannot compile yet are skipped.

func realExterns(it *ir.Interpreter) {
	zero := func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) { return 0, nil }
	it.Externs = map[string]ir.Extern{
		"isatty": zero, "pthread_mutex_lock": zero, "pthread_mutex_unlock": zero,
		"pthread_mutex_init": zero, "pthread_mutex_destroy": zero, "getenv": zero,
		"__errno_location": func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) { return it.Alloc(8), nil },
	}
	// thread-local keys: single-threaded emulation
	tls := map[uint64]uint64{}
	nextKey := uint64(1)
	it.Externs["pthread_key_create"] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
		k := nextKey
		nextKey++
		return 0, it.WriteInt(a[0], 4, k)
	}
	it.Externs["pthread_getspecific"] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
		return tls[a[0]&0xffffffff], nil
	}
	it.Externs["pthread_setspecific"] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
		tls[a[0]&0xffffffff] = a[1]
		return 0, nil
	}
	// threads run to completion at creation (fork/join programs only)
	nextThread := uint64(1)
	it.Externs["pthread_create"] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
		if err := it.WriteInt(a[0], 8, nextThread); err != nil {
			return 0, err
		}
		nextThread++
		_, err := it.CallPtr(a[2], a[3])
		return 0, err
	}
	it.Externs["pthread_join"] = zero
	it.Externs["pthread_detach"] = zero
	for _, n := range []string{"pthread_cond_wait", "pthread_cond_init", "pthread_cond_destroy", "pthread_cond_signal", "pthread_cond_broadcast"} {
		it.Externs[n] = zero
	}
	f32 := func(fn func(float64) float64) ir.Extern {
		return func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
			return uint64(math.Float32bits(float32(fn(float64(math.Float32frombits(uint32(a[0]))))))), nil
		}
	}
	for n, fn := range map[string]func(float64) float64{"sinf": math.Sin, "cosf": math.Cos, "sqrtf": math.Sqrt, "floorf": math.Floor} {
		it.Externs[n] = f32(fn)
	}
}

type runResult struct {
	out   string
	err   string
	steps int64
	ops   int64
}

func runReal(m *ir.Module, steps int64) runResult {
	it := ir.NewInterpreter(m)
	it.MaxSteps = steps
	realExterns(it)
	_, _, err := it.Call(m.Entry)
	es := ""
	if err != nil {
		var ex *ir.ExitError
		if errors.As(err, &ex) {
			es = ex.Error()
		} else {
			es = "error: " + err.Error()
		}
	}
	return runResult{it.Stdout.String(), es, it.Steps, it.Ops}
}

func TestRealPrograms(t *testing.T) {
	files, _ := filepath.Glob("../../../tests/run/*.bi")
	ex, _ := filepath.Glob("../../../examples/*/*.bi")
	files = append(files, ex...)
	if len(files) == 0 {
		t.Skip("no programs")
	}
	for _, file := range files {
		file := file
		t.Run(filepath.Base(file), func(t *testing.T) {
			res := compiler.CompileFile(file, std.Source{}, &compiler.Config{NoLint: true})
			if res.Module == nil {
				t.Skipf("frontend: %s", strings.SplitN(compiler.FormatDiags(res.Diags, false), "\n", 2)[0])
			}
			m := res.Module
			want := runReal(m.Clone(), 200_000_000)
			if strings.HasPrefix(want.err, "error") {
				t.Skipf("interpreter cannot run the unoptimized program: %s", want.err)
			}
			if exp, err := os.ReadFile(strings.TrimSuffix(file, ".bi") + ".out"); err == nil && string(exp) != want.out {
				t.Logf("note: O0 output differs from %s.out", file)
			}
			before := 0
			for _, f := range m.Funcs {
				if f.Linkage != ir.LinkImport {
					before += opt.CountInstrs(f)
				}
			}
			for l := 1; l <= 4; l++ { // 4: -Os, level 2 with Size
				level := l
				if l == 4 {
					level = 2
				}
				m2 := m.Clone()
				c := opt.NewCtx(m2, level)
				c.Verify = true
				c.Size = l == 4
				if os.Getenv("BISECT") != "" {
					bad := false
					prev := m2.String()
					c.Trace = func(pass string, f *ir.Func) {
						if bad {
							return
						}
						got := runReal(m2.Clone(), want.steps*2+1000)
						if got.out != want.out || got.err != want.err {
							bad = true
							name := "<module>"
							if f != nil {
								name = f.Name
							}
							os.WriteFile(os.Getenv("BISECT")+".before", []byte(prev), 0o644)
							os.WriteFile(os.Getenv("BISECT")+".after", []byte(m2.String()), 0o644)
							t.Logf("first bad pass: %s on %s: %s", pass, name, got.err)
						}
						prev = m2.String()
					}
				}
				if err := opt.OptimizeWith(c, level); err != nil {
					t.Fatalf("O%d: %v", level, err)
				}
				got := runReal(m2, want.steps*2+1000)
				if got.out != want.out || got.err != want.err {
					t.Fatalf("O%d: output differs\n--- got (%s)\n%s\n--- want (%s)\n%s", level, got.err, got.out, want.err, want.out)
				}
				after := 0
				for _, f := range m2.Funcs {
					if f.Linkage != ir.LinkImport {
						after += opt.CountInstrs(f)
					}
				}
				t.Logf("O%d: static instrs %d -> %d, dynamic ops %d -> %d", level, before, after, want.ops, got.ops)
			}
		})
	}
}
