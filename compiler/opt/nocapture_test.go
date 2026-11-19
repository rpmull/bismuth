package opt

import (
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// A stack slot handed only to a nocapture parameter keeps precise alias
// facts: stores through unrelated pointers and calls that do not receive it
// leave its contents known.
func TestNoCaptureAllocaForwarding(t *testing.T) {
	tmpl := `import func @ext(ptr) void
global @g size=8 align=8
func @reader(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
}
func @keeper(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = GlobalAddr @g
  v2:void = Store v1 v0
  v3:i64 = Const [0]
  Ret v3
}
func @f(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:i64 = Const [7]
  v3:void = Store v1 v2
  v4:i64 = Call @CALLEE (ptr) i64 v1
  v5:i64 = Const [9]
  v6:void = Store v0 v5
  v7:void = Call @ext (ptr) void v0
  v8:i64 = Load v1
  v9:i64 = Add v4 v8
  Ret v9
}`
	src := func(callee string) string {
		out := []byte{}
		for i := 0; i < len(tmpl); i++ {
			if i+7 <= len(tmpl) && tmpl[i:i+7] == "@CALLEE" {
				out = append(out, '@')
				out = append(out, callee...)
				i += 6
				continue
			}
			out = append(out, tmpl[i])
		}
		return string(out)
	}
	m := runPasses(t, src("reader"), "gvn")
	if n := countOps(m.Func("f"), ir.OpLoad); n != 0 {
		t.Errorf("nocapture slot: want its load forwarded, got %d loads:\n%s", n, m.Func("f"))
	}
	m = runPasses(t, src("keeper"), "gvn")
	if n := countOps(m.Func("f"), ir.OpLoad); n != 1 {
		t.Errorf("captured slot: the load must stay, got %d loads:\n%s", n, m.Func("f"))
	}
}

// Mutual recursion through a parameter keeps it capturing (the fixed point
// starts pessimistic).
func TestNoCaptureRecursionPessimistic(t *testing.T) {
	src := `func @a(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Call @b (ptr) i64 v0
  Ret v1
}
func @b(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Call @a (ptr) i64 v0
  Ret v1
}
func @c(ptr) i64 {
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
}`
	c := NewCtx(ir.MustParse(src), 2)
	c.ComputeAttrs()
	if c.ParamNoCapture("a", 0) || c.ParamNoCapture("b", 0) {
		t.Errorf("recursive parameters proven nocapture")
	}
	if !c.ParamNoCapture("c", 0) {
		t.Errorf("load-only parameter not nocapture")
	}
}
