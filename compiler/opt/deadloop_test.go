package opt

import (
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

func deadLoopSrc(pred, step string, store bool) string {
	body := ""
	if store {
		body = "  v9:void = Store v1 v5\n"
	}
	return `func @f(i64, ptr) i64 {
b0:
  v0:i64 = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Const [0]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v2 v5
  v8:i1 = ICmp [` + pred + `] v4 v0
  If v8 -> b2 b3
b2: <- b1
  v6:i64 = Const [` + step + `]
  v5:i64 = Add v4 v6
` + body + `  Plain -> b1
b3: <- b1
  v7:i64 = Const [42]
  Ret v7
}`
}

func TestDeleteDeadLoops(t *testing.T) {
	cases := []struct {
		pred, step string
		store      bool
		deleted    bool
	}{
		{"slt", "1", false, true},
		{"ult", "1", false, true},
		{"ne", "1", false, true},
		{"sle", "1", false, false}, // n = MaxInt64 never ends
		{"slt", "2", false, false}, // may wrap past n
		{"slt", "1", true, false},  // writes memory
	}
	for _, tc := range cases {
		src := deadLoopSrc(tc.pred, tc.step, tc.store)
		m := runPasses(t, src, "deadloops")
		got := countOps(m.Func("f"), ir.OpPhi) == 0
		if got != tc.deleted {
			t.Errorf("%s step %s store %v: deleted=%v, want %v\n%s", tc.pred, tc.step, tc.store, got, tc.deleted, m)
		}
		if tc.deleted && !strings.Contains(m.String(), "Ret") {
			t.Errorf("lost the return:\n%s", m)
		}
	}
}
