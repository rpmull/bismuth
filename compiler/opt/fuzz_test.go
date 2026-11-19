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
var fuzzStart = flag.Int64("fuzzstart", 0, "first fuzz seed")

type outcome struct {
	res   uint64
	out   string
	err   error
	steps int64
}

// inputSets are the argument vectors main(i64, i32) is run with.
var inputSets = [][]uint64{
	{0x1234_5678_9abc_def1, 0xfffffff0},
	{0, 0},
	{0xffff_ffff_ffff_fff9, 37},
}

func runMain(m *ir.Module, maxSteps int64, args ...uint64) outcome {
	it := ir.NewInterpreter(m)
	it.MaxSteps = maxSteps
	r, und, err := it.Call("main", args...)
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
func checkDiff(m *ir.Module, level int, wants []outcome) (string, *ir.Module) {
	return checkDiffOpts(m, level, wants, false)
}

// Level 4 stands for -Os: level 2 with Ctx.Size.
func checkDiffOpts(m *ir.Module, level int, wants []outcome, tbaa bool) (string, *ir.Module) {
	want := wants[0]
	m2 := m.Clone()
	c := &Ctx{M: m2, Verify: true, TypeBasedAlias: tbaa}
	if level == 4 {
		c.Size, level = true, 2
	}
	var firstBad string
	if *fuzzSeed >= 0 {
		// bisect: interpret after every changing pass
		prev := m2.Clone().String()
		c.Trace = func(pass string, f *ir.Func) {
			if firstBad != "" {
				return
			}
			got := runMain(m2.Clone(), want.steps*2+1000, inputSets[0]...)
			if errKind(got.err) != errKind(want.err) || want.err == nil && got.res != want.res || got.out != want.out {
				name := "<module>"
				if f != nil {
					name = f.Name
				}
				firstBad = fmt.Sprintf("first bad pass: %s on %s (err %v res %#x)\n--- before\n%s\n--- after\n%s", pass, name, got.err, got.res, prev, m2.String())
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
	if msg := checkOutputForm(m2); msg != "" {
		return fmt.Sprintf("level %d: %s", level, msg), m2
	}
	for k, want := range wants {
		got := runMain(m2.Clone(), want.steps*2+1000, inputSets[k]...)
		if errKind(got.err) != errKind(want.err) {
			return fmt.Sprintf("level %d input %d: error %v, want %v", level, k, got.err, want.err), m2
		}
		if want.err == nil && got.res != want.res {
			return fmt.Sprintf("level %d input %d: result %#x, want %#x", level, k, got.res, want.res), m2
		}
		if got.out != want.out {
			return fmt.Sprintf("level %d input %d: stdout %q, want %q", level, k, got.out, want.out), m2
		}
	}
	return "", m2
}

func TestFuzzDifferential(t *testing.T) { fuzzDifferential(t, false, 1500) }

// TestFuzzTBAA fuzzes type-safe programs with type-based alias analysis.
func TestFuzzTBAA(t *testing.T) { fuzzDifferential(t, true, 800) }

func fuzzDifferential(t *testing.T, tbaa bool, n int) {
	if testing.Short() {
		n /= 6
	}
	if *fuzzN > 0 {
		n = *fuzzN
	}
	seeds := make([]int64, 0, n)
	if *fuzzSeed >= 0 {
		seeds = append(seeds, *fuzzSeed)
	} else {
		for i := 0; i < n; i++ {
			seeds = append(seeds, *fuzzStart+int64(i))
		}
	}
	ran, skipped := 0, 0
	before, after := [5]int{}, [5]int{}
	for _, seed := range seeds {
		m := genModuleOpts(seed, tbaa)
		if err := m.Verify(); err != nil {
			t.Fatalf("seed %d: generator produced invalid IR: %v\n%s", seed, err, m)
		}
		var wants []outcome
		bad := false
		for _, in := range inputSets {
			want := runMain(m.Clone(), 3_000_000, in...)
			switch errKind(want.err) {
			case "steps", "undef":
				bad = true
			case "ub":
				t.Fatalf("seed %d: generated program has UB: %v\n%s", seed, want.err, m)
			}
			wants = append(wants, want)
		}
		if bad {
			skipped++
			continue
		}
		ran++
		orig := 0
		for _, f := range m.Funcs {
			if defined(f) {
				orig += CountInstrs(f)
			}
		}
		before[0] += orig
		for level := 1; level <= 4; level++ {
			msg, m2 := checkDiffOpts(m, level, wants, tbaa)
			if msg != "" {
				t.Fatalf("seed %d: %s\n--- original\n%s\n--- optimized\n%s", seed, msg, m, m2)
			}
			size := 0
			for _, f := range m2.Funcs {
				if defined(f) {
					size += CountInstrs(f)
				}
			}
			after[level] += size
			if size > 4*orig+500 {
				t.Fatalf("seed %d level %d: code size blowup %d -> %d", seed, level, orig, size)
			}
			if *fuzzSeed >= 0 {
				t.Logf("level %d:\n%s", level, m2)
			}
		}
	}
	t.Logf("differential fuzz: %d programs checked at levels 1-3 and s (%d skipped); static instrs %d -> L1 %d, L2 %d, L3 %d, Ls %d",
		ran, skipped, before[0], after[1], after[2], after[3], after[4])
}

// checkOutputForm checks the invariants the backend may rely on after
// Optimize: no Copy values, Likely only on If blocks, every block
// reachable, consts defined before use in their block.
func checkOutputForm(m *ir.Module) string {
	for _, f := range m.Funcs {
		if !defined(f) {
			continue
		}
		reach := map[*ir.Block]bool{}
		for _, b := range f.RPO() {
			reach[b] = true
		}
		for _, b := range f.Blocks {
			if !reach[b] {
				return fmt.Sprintf("%s: unreachable block b%d", f.Name, b.ID)
			}
			if b.Likely != 0 && b.Kind != ir.BlockIf {
				return fmt.Sprintf("%s: Likely on %s block b%d", f.Name, b.Kind, b.ID)
			}
			pos := map[*ir.Value]int{}
			for i, v := range b.Values {
				pos[v] = i
				if v.Op == ir.OpCopy {
					return fmt.Sprintf("%s: copy %s survived", f.Name, v.LongString())
				}
			}
			for i, v := range b.Values {
				if v.Op == ir.OpPhi {
					continue
				}
				for _, a := range v.Args {
					if a.Block == b && pos[a] >= i {
						return fmt.Sprintf("%s: %s uses later value", f.Name, v.LongString())
					}
				}
			}
		}
	}
	return ""
}
