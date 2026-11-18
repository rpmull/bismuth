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
