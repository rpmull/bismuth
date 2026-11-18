package opt

import (
	"os"
	"sort"
	"strconv"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// DBG_IR=file DBG_LEVEL=n DBG_OUT=file: optimize a module and write it out.
func TestDbgOptimize(t *testing.T) {
	path := os.Getenv("DBG_IR")
	if path == "" {
		t.Skip()
	}
	src, _ := os.ReadFile(path)
	m := ir.MustParse(string(src))
	lvl, _ := strconv.Atoi(os.Getenv("DBG_LEVEL"))
	c := &Ctx{M: m, Verify: true}
	if err := OptimizeWith(c, lvl); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(os.Getenv("DBG_OUT"), []byte(m.String()), 0o644)
}

// DBG_PROF=file DBG_LEVEL=n: per-function dynamic profile of main.
func TestDbgProfile(t *testing.T) {
	path := os.Getenv("DBG_PROF")
	if path == "" {
		t.Skip()
	}
	src, _ := os.ReadFile(path)
	m := ir.MustParse(string(src))
	lvl, _ := strconv.Atoi(os.Getenv("DBG_LEVEL"))
	if lvl > 0 {
		if err := Optimize(m, lvl); err != nil {
			t.Fatal(err)
		}
	}
	it := ir.NewInterpreter(m)
	it.Profile = map[string]int64{}
	zero := func(*ir.Interpreter, []uint64, []ir.Type) (uint64, error) { return 0, nil }
	it.Externs = map[string]ir.Extern{}
	for _, n := range []string{"isatty", "pthread_mutex_lock", "pthread_mutex_unlock", "pthread_mutex_init", "pthread_mutex_destroy", "getenv"} {
		it.Externs[n] = zero
	}
	it.Externs["__errno_location"] = func(it *ir.Interpreter, _ []uint64, _ []ir.Type) (uint64, error) { return it.Alloc(8), nil }
	if _, _, err := it.Call(m.Entry); err != nil {
		t.Logf("error: %v", err)
	}
	t.Logf("total ops %d", it.Ops)
	type kv struct {
		k string
		v int64
	}
	var all []kv
	for k, v := range it.Profile {
		all = append(all, kv{k, v})
	}
	sort.Slice(all, func(i, j int) bool { return all[i].v > all[j].v })
	for i, x := range all {
		if i < 15 {
			t.Logf("%8d %s", x.v, x.k)
		}
	}
}

// DBG_TBAA=file: optimize at O2 with TypeBasedAlias and list punning functions.
func TestDbgTBAA(t *testing.T) {
	path := os.Getenv("DBG_TBAA")
	if path == "" {
		t.Skip()
	}
	src, _ := os.ReadFile(path)
	m := ir.MustParse(string(src))
	c := &Ctx{M: m, TypeBasedAlias: true}
	c.Trace = func(pass string, f *ir.Func) {
		if f != nil && c.Punning[f.Name] && !reported[f.Name] {
			reported[f.Name] = true
			t.Logf("%s became punning after %s", f.Name, pass)
		}
	}
	if err := OptimizeWith(c, 2); err != nil {
		t.Fatal(err)
	}
}

var reported = map[string]bool{}

// DBG_PUNALL=file: optimize at O2 with TBAA and every function punning,
// without panic recovery.
func TestDbgPunAll(t *testing.T) {
	path := os.Getenv("DBG_PUNALL")
	if path == "" {
		t.Skip()
	}
	src, _ := os.ReadFile(path)
	m := ir.MustParse(string(src))
	c := &Ctx{M: m, TypeBasedAlias: true, Punning: map[string]bool{}, Level: 2}
	for _, f := range m.Funcs {
		c.Punning[f.Name] = true
	}
	c.Refresh()
	c.ComputeAttrs()
	for _, f := range m.Funcs {
		if defined(f) {
			c.cleanup(f, false)
		}
	}
	Inline(c)
	for _, f := range m.Funcs {
		if defined(f) {
			c.mainPipeline(f)
		}
	}
}

// DBG_COVER=1: how often each pass changes something on fuzz programs.
func TestDbgCover(t *testing.T) {
	if os.Getenv("DBG_COVER") == "" {
		t.Skip()
	}
	counts := map[string]int{}
	for seed := int64(0); seed < 400; seed++ {
		for _, ts := range []bool{false, true} {
			m := genModuleOpts(seed, ts)
			c := &Ctx{M: m, TypeBasedAlias: ts}
			c.Trace = func(pass string, f *ir.Func) { counts[pass]++ }
			OptimizeWith(c, 3)
		}
	}
	for _, p := range []string{"promote", "callslot", "recinline", "tailrec", "unroll", "rotate", "bce", "sroa", "ifconvert", "switchform"} {
		t.Logf("%-10s %d", p, counts[p])
	}
}
