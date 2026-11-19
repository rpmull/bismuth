package backend

import (
	"encoding/binary"
	"fmt"
	"math"
	"math/rand"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestDivByConst checks division and remainder by many constants (the
// shift and magic-number sequences that replace the divide instruction)
// at every integer width against ir.Fold, on edge values and random ones.
// Each function's results are folded into one hash per line.
func TestDivByConst(t *testing.T) {
	divisors := []int64{3, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 17, 19, 21, 23, 24, 25, 27, 31, 33, 37, 41, 49, 60, 63, 65,
		100, 125, 127, 129, 255, 257, 641, 1000, 3600, 7919, 10000, 32767, 65535, 65537, 1000000007,
		0x7fffffff, 0x80000001, 0xfffffffe, 0xffffffff, 1e10, 1<<40 + 1, 0x7ffffffffffffffe, math.MaxInt64,
		-3, -5, -7, -10, -100, -641, -1000, -65537, -0x7fffffff, -1e10, math.MinInt64 + 1,
		2, 4, 8, 16, 64, 1 << 20, 1 << 31, 1 << 62, -2, -4, -16, -(1 << 31), -(1 << 62), -128, 128, -32768, 32768, 1 << 32,
		0, 1, -1, math.MinInt64, math.MinInt32}
	inputs := []int64{0, 1, -1, 2, -2, 3, 7, 9, 10, 99, 100, 101, -99, -100, -101, 127, -128, 128, 255, 256, 32767, -32768, 65535,
		0x7fffffff, -0x80000000, 0x80000000, 0xffffffff, 0x100000000, 999999999, 1000000006, 1000000007, 1000000008,
		math.MaxInt64, math.MinInt64, math.MaxInt64 - 1, math.MinInt64 + 1, -0x7fffffffffffffff, 0x123456789abcdef0}
	rng := rand.New(rand.NewSource(9))
	for len(inputs) < 300 {
		x := int64(rng.Uint64())
		switch rng.Intn(4) {
		case 0:
			x >>= rng.Intn(63)
		case 1:
			x = int64(int32(x))
		case 2:
			x = int64(int16(x))
		}
		inputs = append(inputs, x)
	}
	m := newMod()
	data := make([]byte, 8*len(inputs))
	for i, x := range inputs {
		binary.LittleEndian.PutUint64(data[8*i:], uint64(x))
	}
	m.Globals = append(m.Globals, &ir.Global{Name: "inputs", Data: data, Size: int64(len(data)), Align: 8, ReadOnly: true})

	ops := []ir.Op{ir.OpSDiv, ir.OpUDiv, ir.OpSRem, ir.OpURem}
	type fnCase struct {
		name string
		ty   ir.Type
		want uint64
	}
	var cases []fnCase
	drivers := map[ir.Type]string{}
	for _, ty := range intTypes {
		// drive_T(fp): h = h*31 + zext(fp(trunc(input))) over the inputs
		name := "drive_" + ty.String()
		drivers[ty] = name
		f := m.NewFunc(name, []ir.Type{ir.Ptr}, ir.I64)
		f.NoInline = true
		entry, loop, exit := f.Entry(), f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockRet)
		jump(entry, loop)
		i := phi(loop, ir.I64, ci(entry, ir.I64, 0))
		h := phi(loop, ir.I64, ci(entry, ir.I64, 0))
		x := op(loop, ir.OpLoad, ir.I64, op(loop, ir.OpPtrAdd, ir.Ptr, gaddr(loop, "inputs"), op(loop, ir.OpMul, ir.I64, i, ci(loop, ir.I64, 8))))
		if ty != ir.I64 {
			x = op(loop, ir.OpTrunc, ty, x)
		}
		r := callInd(loop, &ir.Sig{Params: []ir.Type{ty}, Ret: ty}, f.ParamValues[0], x)
		if ty != ir.I64 {
			r = op(loop, ir.OpZExt, ir.I64, r)
		}
		h2 := op(loop, ir.OpAdd, ir.I64, op(loop, ir.OpMul, ir.I64, h, ci(loop, ir.I64, 31)), r)
		i2 := op(loop, ir.OpAdd, ir.I64, i, ci(loop, ir.I64, 1))
		i.AddArg(i2)
		h.AddArg(h2)
		br(loop, icmp(loop, ir.PredSLT, i2, ci(loop, ir.I64, int64(len(inputs)))), loop, exit)
		ret(exit, h2)
		for _, opc := range ops {
			for di, c := range divisors {
				cb := ir.Mask(ty, uint64(c))
				want := uint64(0)
				ok := true
				for _, in := range inputs {
					r, fok := ir.Fold(opc, ty, ty, 0, []uint64{ir.Mask(ty, uint64(in)), cb})
					if !fok {
						ok = false
						break
					}
					want = want*31 + ir.Mask(ty, r)
				}
				if !ok {
					continue // division by zero or an overflowing quotient
				}
				fname := fmt.Sprintf("%s_%s_%d", opc, ty, di)
				fn := m.NewFunc(fname, []ir.Type{ty}, ty)
				fn.NoInline = true
				b := fn.Entry()
				ret(b, op(b, opc, ty, fn.ParamValues[0], constBits(b, ty, cb)))
				cases = append(cases, fnCase{fname, ty, want})
			}
		}
	}
	_, b := m.cmain()
	for _, c := range cases {
		h := call(b, drivers[c.ty], &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I64}, faddr(b, c.name))
		m.callPrintf(b, "%lx\n", h)
	}
	ret(b, ci(b, ir.I32, 0))
	out, code := run(t, m.Module)
	if code != 0 {
		t.Fatalf("exit code %d", code)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	if len(lines) != len(cases) {
		t.Fatalf("got %d lines, want %d", len(lines), len(cases))
	}
	bad := 0
	for i, c := range cases {
		if want := fmt.Sprintf("%x", c.want); lines[i] != want {
			bad++
			if bad < 20 {
				t.Errorf("%s: got %s, want %s", c.name, lines[i], want)
			}
		}
	}
	if bad > 0 {
		t.Fatalf("%d of %d functions differ", bad, len(cases))
	}
	t.Logf("%d functions x %d inputs", len(cases), len(inputs))
}
