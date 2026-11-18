package opt

import (
	"os"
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
