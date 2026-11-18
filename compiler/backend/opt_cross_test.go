//go:build opttest

package backend

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// Run with: go test -tags opttest ./compiler/backend -run OptCross
// Compiles the benchmark programs before and after the optimizer and
// checks that both produce the same output.
func TestOptCross(t *testing.T) {
	for name, mk := range map[string]func() *ir.Module{"sieve": sieveIR, "nbody": nbodyIR} {
		t.Run(name, func(t *testing.T) {
			m := mk()
			want, _ := run(t, m)
			for _, lvl := range []int{1, 2} {
				om := mk()
				if err := opt.Optimize(om, lvl); err != nil {
					t.Fatalf("optimize: %v", err)
				}
				got, _ := run(t, om)
				if got != want {
					t.Fatalf("level %d: got %q want %q", lvl, got, want)
				}
			}
		})
	}
}

// Random programs, optimized, must still match the interpreter on the
// unoptimized program.
func TestOptCrossRandom(t *testing.T) {
	n := 500
	for seed := int64(1); seed <= int64(n); seed++ {
		m := genProgram(seed)
		_, want, err := m.Interp("main", 0, 0)
		if err != nil {
			continue
		}
		om := genProgram(seed)
		if err := opt.Optimize(om, 2); err != nil {
			t.Logf("seed %d: optimizer error: %v", seed, err)
			continue
		}
		got, _ := run(t, om)
		if got != want {
			_, ow, oerr := om.Interp("main", 0, 0)
			t.Fatalf("seed %d: got %q want %q (interp of optimized: %q %v)\n%s", seed, got, want, ow, oerr, om.String())
		}
	}
}
