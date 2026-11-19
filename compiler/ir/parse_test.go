package ir

import (
	"fmt"
	"strings"
	"testing"
)

const sampleModule = `entry @main
lib "libc.so.6"
lib "libm.so.6"
global @msg size=7 align=1 ro data="hi %d\n\x00"
global @tab size=16 align=8 data="\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00" reloc=0:@msg+2
global @bss size=64 align=16
global @stderr size=8 align=8 import lib="libc.so.6"
import func @printf(ptr) i32 cabi variadic lib="libc.so.6"
import func @bi_panic_index(i64, i64) void noreturn
import func @cstruct(ptr, ptr) void cabi retstruct=16:01 arg1=regs:16:10
import func @bigret(ptr, ptr) void cabi retmem arg1=mem:40
import func @hfas(ptr, ptr, ptr) void cabi retmem=32 rethfa=4xf64 arg1=regs:12:11 hfa1=3xf32 arg2=mem:16 align2=16 hfa2=2xf32@0.8
func @add(i64, i64) i64 inline {
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Add v0 v1 ; add.bi:3:5
  Ret v2
}
func @main() i32 export noinline {
b0:
  v0:i64 = Const [42]
  v1:f64 = Const [1.5]
  v2:f64 = Const [-Inf]
  v3:f32 = Const [NaN]
  v4:ptr = Alloca [16, 8]
  v5:void = Store v4 v0
  v6:i64 = Call @add (i64, i64) i64 v0 v0
  v7:i1 = ICmp [slt] v0 v6
  v8:ptr = GlobalAddr @msg
  v9:i32 = Call @printf (ptr) i32 cabi variadic v8 v6
  v10:ptr = FuncAddr @add
  v11:i64 = CallInd (i64, i64) i64 v10 v0 v0
  v15:i64 = Const [3]
  v16:void = Call @cstruct (ptr, ptr) void cabi retstruct=16:01 arg1=regs:16:10 v4 v4 v4
  If v7 -> b1 b2 likely=-1
b1: <- b0
  Switch v6 [1] [-7] -> b2 b3 b2
b2: <- b0 b1 b1
  v12:i64 = Phi v0 v6 v11
  v13:i32 = Trunc v12
  Ret v13
b3: <- b1
  v14:void = Call @bi_panic_index (i64, i64) void v15 v15
  Unreachable
}
`

func TestParseRoundTrip(t *testing.T) {
	m, err := Parse(sampleModule)
	if err != nil {
		t.Fatal(err)
	}
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	s := m.String()
	if s != sampleModule {
		t.Fatalf("round trip mismatch:\n--- got\n%s\n--- want\n%s", s, sampleModule)
	}
	m2, err := Parse(s)
	if err != nil {
		t.Fatal(err)
	}
	if m2.String() != s {
		t.Fatal("second round trip differs")
	}
	c := m.Clone()
	if c.String() != s {
		t.Fatal("clone differs")
	}
	f := m.Func("main")
	if f.NumValues() != 17 || f.NumBlocks() != 4 {
		t.Fatalf("ids: %d values %d blocks", f.NumValues(), f.NumBlocks())
	}
	if f.Blocks[0].Values[0].Uses != 7 {
		t.Fatalf("uses of v0 = %d", f.Blocks[0].Values[0].Uses)
	}
}

func TestParseErrors(t *testing.T) {
	bad := []string{
		"func @f() void {\nb0:\n  v0:i64 = Bogus\n  Ret\n}\n",
		"func @f() void {\nb0:\n  v0:i64 = Add v1 v2\n  Ret\n}\n",
		"func @f() void {\nb0:\n  Plain -> b7\n}\n",
		"wat\n",
	}
	for _, s := range bad {
		if _, err := Parse(s); err == nil {
			t.Errorf("expected error for %q", s)
		}
	}
}

func TestInterpBasic(t *testing.T) {
	src := `global @fmt size=20 align=1 ro data="v=%d %s %.2f %c %x\n\x00"
global @str size=4 align=1 ro data="abc\x00"
import func @printf(ptr) i32 cabi variadic
func @sq(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Mul v0 v0
  Ret v1
}
func @main(i64) i64 {
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i64 = Phi v1 v7
  v5:i1 = ICmp [slt] v3 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Add v3 v2
  v7:i64 = Call @sq (i64) i64 v6
  Plain -> b1
b3: <- b1
  v8:ptr = GlobalAddr @fmt
  v9:ptr = GlobalAddr @str
  v10:f64 = Const [3.14159]
  v11:i32 = Const [65]
  v12:i32 = Const [255]
  v13:i32 = Call @printf (ptr) i32 cabi variadic v8 v4 v9 v10 v11 v12
  Ret v4
}
`
	m := MustParse(src)
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	r, out, err := m.Interp("main", 5)
	if err != nil {
		t.Fatal(err)
	}
	if r != 25 || out != "v=25 abc 3.14 A ff\n" {
		t.Fatalf("got %d %q", r, out)
	}
}

func TestInterpTraps(t *testing.T) {
	cases := map[string]string{
		"oob": `func @f() i64 {
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Const [8]
  v2:ptr = PtrAdd v0 v1
  v3:i64 = Load v2
  Ret v3
}`,
		"undef-branch": `func @f() i64 {
b0:
  v0:i1 = Undef
  v1:i64 = Const [1]
  If v0 -> b1 b1
b1: <- b0 b0
  Ret v1
}`,
		"div0": `func @f() i64 {
b0:
  v0:i64 = Const [0]
  v1:i64 = SDiv v0 v0
  Ret v1
}`,
		"uninit-addr": `func @f() i64 {
b0:
  v0:ptr = Alloca [8, 8]
  v1:ptr = Load v0
  v2:i64 = Load v1
  Ret v2
}`,
		"panic": `import func @bi_panic_index(i64, i64) void noreturn
func @f() i64 {
b0:
  v0:i64 = Const [3]
  v1:void = Call @bi_panic_index (i64, i64) void v0 v0
  Unreachable
}`,
	}
	for name, src := range cases {
		m := MustParse(src)
		if err := m.Verify(); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		_, _, err := m.Interp("f")
		if err == nil {
			t.Errorf("%s: expected trap", name)
		} else if !strings.Contains(err.Error(), ":") {
			t.Errorf("%s: odd error %v", name, err)
		}
	}
	// undef result
	m := MustParse(`func @f() i64 {
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Load v0
  Ret v1
}`)
	if _, _, err := m.Interp("f"); err != ErrUndefResult {
		t.Errorf("want undef result, got %v", err)
	}
}

// A Trunc to i1 depends on byte 0 only: a flag byte loaded together with
// the uninitialised padding after it (as mixed-width SROA does for a
// nullable's has-byte) is defined, and one whose own byte is not set is not.
func TestInterpTruncToI1(t *testing.T) {
	src := func(storeOff int) string {
		return fmt.Sprintf(`func @f() i64 {
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Const [%d]
  v2:ptr = PtrAdd v0 v1
  v3:i8 = Const [1]
  v4:void = Store v2 v3
  v5:i64 = Load v0
  v6:i1 = Trunc v5
  v7:i64 = Const [7]
  v8:i64 = Const [9]
  If v6 -> b1 b2
b1: <- b0
  Ret v7
b2: <- b0
  Ret v8
}`, storeOff)
	}
	m := MustParse(src(0))
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	if r, _, err := m.Interp("f"); err != nil || r != 7 {
		t.Fatalf("defined low byte: got %d %v", r, err)
	}
	m = MustParse(src(1))
	if _, _, err := m.Interp("f"); err == nil || !strings.Contains(err.Error(), "undef") {
		t.Fatalf("undefined low byte: want a branch-on-undef trap, got %v", err)
	}
}

func TestInterpMemoryAndAtomics(t *testing.T) {
	src := `import func @malloc(i64) ptr cabi
import func @free(ptr) void cabi
func @inc(ptr) void {
b0:
  v0:ptr = Param [0]
  v1:i32 = Const [5]
  v2:i32 = AtomicAdd v0 v1
  Ret
}
func @f() i32 {
b0:
  v0:i64 = Const [16]
  v1:ptr = Call @malloc (i64) ptr cabi v0
  v2:i8 = Const [0]
  v3:void = Memset v1 v2 v0
  v4:ptr = FuncAddr @inc
  v5:void = CallInd (ptr) void v4 v1
  v6:void = CallInd (ptr) void v4 v1
  v7:i32 = Const [10]
  v8:i32 = Const [99]
  v9:i1 = AtomicCAS v1 v7 v8
  v10:i32 = Load v1
  v11:ptr = Alloca [16, 8]
  v12:void = Memcpy v11 v1 v0
  v13:void = Call @free (ptr) void cabi v1
  v14:i32 = Load v11
  v15:i32 = ZExt v9
  v16:i32 = Add v14 v15
  Switch v16 [100] -> b1 b2
b1: <- b0
  Ret v16
b2: <- b0
  v17:i32 = Const [-1]
  Ret v17
}`
	m := MustParse(src)
	if err := m.Verify(); err != nil {
		t.Fatal(err)
	}
	r, _, err := m.Interp("f")
	if err != nil || r != 100 {
		t.Fatalf("got %d %v", r, err)
	}
}
