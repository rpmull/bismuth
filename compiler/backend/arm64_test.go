package backend

import (
	"errors"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestARM64 runs the backend's program tests against the AArch64 backend:
// natively on arm64 Linux, or under qemu-aarch64 with the cross libc
// (Debian/Ubuntu: qemu-user libc6-arm64-cross). It skips where neither is
// available. BIC_ARCH=arm64 go test ./compiler/backend runs every test
// that way instead, including the full random-program fuzzer.
func TestARM64(t *testing.T) {
	if testArch != "" {
		t.Skip("the whole suite already runs for", testArch)
	}
	if _, ok := elf.ARM64Command("/bin/true"); !ok {
		t.Skip("no arm64 host or qemu-aarch64 to run arm64 code")
	}
	testArch = "arm64"
	defer func() { testArch = "" }()
	for _, tc := range []struct {
		name string
		fn   func(*testing.T)
	}{
		{"ReturnCode", TestReturnCode}, {"Hello", TestHello}, {"Fib", TestFib}, {"LoopPhis", TestLoopPhis},
		{"PhiSwapCycles", TestPhiSwapCycles}, {"CriticalEdges", TestCriticalEdges},
		{"LoadStoreOrdering", TestLoadStoreOrdering}, {"CrossBlockValues", TestCrossBlockValues},
		{"MiscOps", TestMiscOps}, {"Switch", TestSwitch}, {"MemoryOps", TestMemoryOps},
		{"GlobalsAndFuncPtrs", TestGlobalsAndFuncPtrs}, {"ManyArgs", TestManyArgs}, {"Atomics", TestAtomics},
		{"RegisterPressure", TestRegisterPressure}, {"DlsymExport", TestDlsymExport},
		{"AlignedAllocaAndDebug", TestAlignedAllocaAndDebug}, {"CStructABI", TestCStructABI},
		{"CStructABIAAPCS", TestCStructABIAAPCS}, {"DivByConst", TestDivByConst}, {"ShiftOperands", TestShiftOperands},
		{"IntBinOps", TestIntBinOps}, {"IntCompares", TestIntCompares}, {"Conversions", TestConversions},
		{"FloatOps", TestFloatOps}, {"SelectForms", TestSelectForms}, {"RandomPrograms", TestRandomPrograms},
	} {
		t.Run(tc.name, tc.fn)
	}
}

// TestARM64Unsupported checks that output outside what the AArch64
// backend does yet is reported with an UnsupportedError (which bic
// answers by interpreting) rather than miscompiled.
func TestARM64Unsupported(t *testing.T) {
	_, err := Compile(newHello(), Options{Arch: "arm64", OS: "darwin"})
	var u *UnsupportedError
	if !errors.As(err, &u) {
		t.Fatalf("arm64 Mach-O output: got %v, want an UnsupportedError", err)
	}
}

func newHello() *ir.Module {
	m := newMod()
	_, b := m.cmain()
	m.callPrintf(b, "hi\n")
	ret(b, ci(b, ir.I32, 0))
	return m.Module
}
