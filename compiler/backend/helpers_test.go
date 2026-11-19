package backend

import (
	"bytes"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// testArch is the architecture run compiles for: BIC_ARCH=arm64 runs the
// backend tests against the AArch64 backend (natively on arm64 Linux, or
// under qemu-aarch64), and TestARM64 sets it for its subtests. On arm64
// Linux it is arm64 unless BIC_ARCH says otherwise.
var testArch = func() string {
	if a := os.Getenv("BIC_ARCH"); a != "" {
		return a
	}
	if runtime.GOOS == "linux" && runtime.GOARCH == "arm64" {
		return "arm64"
	}
	return ""
}()

// nativeHost reports whether this machine runs Linux executables of the
// architecture directly.
func nativeHost(arch string) bool {
	if arch == "" {
		arch = "amd64"
	}
	return runtime.GOOS == "linux" && runtime.GOARCH == arch
}

// Test helpers for building IR programmatically.

type mod struct {
	*ir.Module
	nstr int
}

func newMod() *mod {
	m := &mod{Module: &ir.Module{Entry: "main"}}
	return m
}

var printfSig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, Variadic: true}

func (m *mod) printf() { m.Import("printf", printfSig, "") }

// str adds a NUL-terminated read-only string global and returns its name.
func (m *mod) str(s string) string {
	m.nstr++
	name := "str." + itoa(m.nstr)
	m.Globals = append(m.Globals, &ir.Global{Name: name, Data: []byte(s + "\x00"), Size: int64(len(s) + 1), Align: 1, ReadOnly: true})
	return name
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	s := ""
	neg := i < 0
	if neg {
		i = -i
	}
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	if neg {
		s = "-" + s
	}
	return s
}

// cmain creates the C entry function i32 main(i32, ptr).
func (m *mod) cmain() (*ir.Func, *ir.Block) {
	f := m.NewFunc("main", []ir.Type{ir.I32, ir.Ptr}, ir.I32)
	f.ABI = ir.ABIC
	f.Sig.CABI = true
	return f, f.Entry()
}

func ci(b *ir.Block, t ir.Type, x int64) *ir.Value {
	v := b.NewValue(ir.OpConst, t)
	v.AuxInt = ir.NormInt(t, x)
	if t == ir.Ptr || t == ir.I64 {
		v.AuxInt = x
	}
	return v
}

func cf(b *ir.Block, t ir.Type, x float64) *ir.Value {
	v := b.NewValue(ir.OpConst, t)
	if t == ir.F32 {
		x = float64(float32(x))
	}
	v.AuxFloat = x
	return v
}

func gaddr(b *ir.Block, name string) *ir.Value {
	v := b.NewValue(ir.OpGlobalAddr, ir.Ptr)
	v.Sym = name
	return v
}

func faddr(b *ir.Block, name string) *ir.Value {
	v := b.NewValue(ir.OpFuncAddr, ir.Ptr)
	v.Sym = name
	return v
}

func op(b *ir.Block, o ir.Op, t ir.Type, args ...*ir.Value) *ir.Value {
	return b.NewValue(o, t, args...)
}

func icmp(b *ir.Block, p ir.Pred, x, y *ir.Value) *ir.Value {
	v := b.NewValue(ir.OpICmp, ir.I1, x, y)
	v.AuxInt = int64(p)
	return v
}

func fcmp(b *ir.Block, p ir.Pred, x, y *ir.Value) *ir.Value {
	v := b.NewValue(ir.OpFCmp, ir.I1, x, y)
	v.AuxInt = int64(p)
	return v
}

func call(b *ir.Block, callee string, sig *ir.Sig, args ...*ir.Value) *ir.Value {
	v := b.NewValue(ir.OpCall, sig.Ret, args...)
	v.Sym = callee
	v.Sig = sig
	return v
}

func callInd(b *ir.Block, sig *ir.Sig, fn *ir.Value, args ...*ir.Value) *ir.Value {
	v := b.NewValue(ir.OpCallInd, sig.Ret, append([]*ir.Value{fn}, args...)...)
	v.Sig = sig
	return v
}

func (m *mod) callPrintf(b *ir.Block, format string, args ...*ir.Value) {
	m.printf()
	call(b, "printf", printfSig, append([]*ir.Value{gaddr(b, m.str(format))}, args...)...)
}

func alloca(b *ir.Block, size, align int64) *ir.Value {
	v := b.NewValue(ir.OpAlloca, ir.Ptr)
	v.AuxInt = size
	v.Aux2 = align
	return v
}

func ret(b *ir.Block, v *ir.Value) {
	b.Kind = ir.BlockRet
	if v != nil {
		b.SetControl(v)
	}
}

func jump(b, to *ir.Block) {
	b.Kind = ir.BlockPlain
	b.AddEdge(to)
}

func br(b *ir.Block, c *ir.Value, t, f *ir.Block) {
	b.Kind = ir.BlockIf
	b.SetControl(c)
	b.AddEdge(t)
	b.AddEdge(f)
}

func phi(b *ir.Block, t ir.Type, args ...*ir.Value) *ir.Value {
	v := b.Func.NewValue(ir.OpPhi, t, args...)
	b.InsertAt(b.NumPhis(), v)
	return v
}

// run compiles the module, executes it and returns stdout and the exit status.
func run(t *testing.T, m *ir.Module, opts ...Options) (string, int) {
	t.Helper()
	var o Options
	if len(opts) > 0 {
		o = opts[0]
	}
	if os.Getenv("BIC_DUMP") != "" {
		o.DumpMIR = func(fn, s string) { t.Log(s) }
	}
	if o.Arch == "" {
		o.Arch = testArch
	}
	img, err := Compile(m, o)
	if err != nil {
		var u *UnsupportedError
		if errors.As(err, &u) && o.Arch == "arm64" {
			t.Skip(err)
		}
		t.Fatalf("compile: %v\n%s", err, m.String())
	}
	dir := t.TempDir()
	exe := filepath.Join(dir, "prog")
	if err := os.WriteFile(exe, img, 0o755); err != nil {
		t.Fatal(err)
	}
	if d := os.Getenv("BIC_KEEP"); d != "" {
		os.WriteFile(filepath.Join(d, strings.ReplaceAll(t.Name(), "/", "_")), img, 0o755)
	}
	cmd := exec.Command(exe)
	if o.Arch == "arm64" {
		var ok bool
		if cmd, ok = elf.ARM64Command(exe); !ok {
			t.Skip("no arm64 host or qemu-aarch64 to run arm64 code")
		}
	} else if o.OS == "" && !nativeHost("amd64") {
		t.Skip("x86-64 Linux code doesn't run on this machine")
	}
	var out, stderr bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &stderr
	err = cmd.Run()
	code := 0
	if ee, ok := err.(*exec.ExitError); ok {
		code = ee.ExitCode()
		if code < 0 {
			t.Fatalf("program crashed: %v\nstdout:\n%s\nstderr:\n%s", err, out.String(), stderr.String())
		}
	} else if err != nil {
		t.Fatal(err)
	}
	return out.String(), code
}

func expect(t *testing.T, m *ir.Module, want string, wantCode int) {
	t.Helper()
	got, code := run(t, m)
	if got != want || code != wantCode {
		t.Fatalf("got output %q (exit %d), want %q (exit %d)", got, code, want, wantCode)
	}
}
