package opt

import (
	"errors"
	"flag"
	"fmt"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

var fuzzN = flag.Int("fuzzn", 0, "number of differential fuzz cases (0 = default)")
var fuzzSeed = flag.Int64("fuzzseed", -1, "run a single fuzz seed (verbose)")

type outcome struct {
	res   uint64
	out   string
	err   error
	steps int64
}

func runMain(m *ir.Module, maxSteps int64) outcome {
	it := ir.NewInterpreter(m)
	it.MaxSteps = maxSteps
	r, und, err := it.Call("main")
	if err == nil && und {
		err = ir.ErrUndefResult
	}
	return outcome{r, it.Stdout.String(), err, it.Steps}
}

func errKind(err error) string {
	if err == nil {
		return ""
	}
	var tr *ir.Trap
	if errors.As(err, &tr) {
		if tr.Kind == "panic" || tr.Kind == "abort" {
			return tr.Kind + ":" + tr.Msg
		}
		return tr.Kind
	}
	var ex *ir.ExitError
	if errors.As(err, &ex) {
		return ex.Error()
	}
	if err == ir.ErrUndefResult {
		return "undef"
	}
	return "other:" + err.Error()
}

// checkDiff optimizes a clone of m at the given level and compares the
// interpreter outcome with want. It returns a description of a mismatch.
func checkDiff(m *ir.Module, level int, want outcome) (string, *ir.Module) {
	m2 := m.Clone()
	c := &Ctx{M: m2, Verify: true}
	var firstBad string
	if *fuzzSeed >= 0 {
		// bisect: interpret after every changing pass
		prev := m2.Clone().String()
		c.Trace = func(pass string, f *ir.Func) {
			if firstBad != "" {
				return
			}
			got := runMain(m2.Clone(), want.steps*2+1000)
			if errKind(got.err) != errKind(want.err) || want.err == nil && got.res != want.res || got.out != want.out {
				firstBad = fmt.Sprintf("first bad pass: %s on %s (err %v res %#x)\n--- before\n%s\n--- after\n%s", pass, f.Name, got.err, got.res, prev, m2.String())
			}
			prev = m2.String()
		}
	}
	defer func() {
		if firstBad != "" {
			fmt.Println(firstBad)
		}
	}()
	if err := OptimizeWith(c, level); err != nil {
		return fmt.Sprintf("level %d: optimize failed: %v", level, err), m2
	}
	got := runMain(m2, want.steps*2+1000)
	if errKind(got.err) != errKind(want.err) {
		return fmt.Sprintf("level %d: error %v, want %v", level, got.err, want.err), m2
	}
	if want.err == nil && got.res != want.res {
		return fmt.Sprintf("level %d: result %#x, want %#x", level, got.res, want.res), m2
	}
	if got.out != want.out {
		return fmt.Sprintf("level %d: stdout %q, want %q", level, got.out, want.out), m2
	}
	return "", m2
}

func TestFuzzDifferential(t *testing.T) {
	n := 2500
	if testing.Short() {
		n = 300
	}
	if *fuzzN > 0 {
		n = *fuzzN
	}
	seeds := make([]int64, 0, n)
	if *fuzzSeed >= 0 {
		seeds = append(seeds, *fuzzSeed)
	} else {
		for i := 0; i < n; i++ {
			seeds = append(seeds, int64(i))
		}
	}
	ran, skipped := 0, 0
	before, after := [4]int{}, [4]int{}
	for _, seed := range seeds {
		m := genModule(seed)
		if err := m.Verify(); err != nil {
			t.Fatalf("seed %d: generator produced invalid IR: %v\n%s", seed, err, m)
		}
		want := runMain(m.Clone(), 3_000_000)
		switch errKind(want.err) {
		case "steps", "undef":
			skipped++
			continue
		case "ub":
			t.Fatalf("seed %d: generated program has UB: %v\n%s", seed, want.err, m)
		}
		ran++
		for _, f := range m.Funcs {
			if defined(f) {
				before[0] += CountInstrs(f)
			}
		}
		for level := 1; level <= 3; level++ {
			msg, m2 := checkDiff(m, level, want)
			if msg != "" {
				t.Fatalf("seed %d: %s\n--- original\n%s\n--- optimized\n%s", seed, msg, m, m2)
			}
			for _, f := range m2.Funcs {
				if defined(f) {
					after[level] += CountInstrs(f)
				}
			}
			if *fuzzSeed >= 0 {
				t.Logf("level %d:\n%s", level, m2)
			}
		}
	}
	t.Logf("differential fuzz: %d programs checked at levels 1-3 (%d skipped); static instrs %d -> L1 %d, L2 %d, L3 %d",
		ran, skipped, before[0], after[1], after[2], after[3])
}
