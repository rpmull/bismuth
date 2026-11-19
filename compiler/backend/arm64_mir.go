package backend

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/arm64"
)

// AArch64 machine IR. Physical registers: X0..X30 are vregs 0..30, SP is
// 31, V0..V31 are 32..63 and the zero register is 64. X16 and X17 (IP0,
// IP1) are the emitter's scratch registers, X18 is the platform register
// (reserved on Apple and Windows, left alone everywhere), X29 is always
// the frame pointer and X30 the link register; none of these is allocated.
//
// The ma* opcodes are three-address AArch64 forms: a is the destination
// (or a memory operand for stores), b, c and d are sources. Sizes are in
// bytes: sz 4 selects W / S registers, 8 X / D registers.

const (
	a64SP vreg = 31
	a64V0 vreg = 32
	a64ZR vreg = 64
	a64FP      = vreg(arm64.FP)
	a64LR      = vreg(arm64.LR)
)

func a64X(i int) vreg { return vreg(i) }
func a64V(i int) vreg { return a64V0 + vreg(i) }

// a64CallClobbers are the registers a call may change (AAPCS64): X0..X17
// and V0..V7, V16..V31 (V8..V15 keep their low 64 bits, all a scalar uses).
var a64CallClobbers = func() []vreg {
	var r []vreg
	for i := 0; i <= 17; i++ {
		r = append(r, a64X(i))
	}
	for i := 0; i < 32; i++ {
		if i < 8 || i > 15 {
			r = append(r, a64V(i))
		}
	}
	return r
}()

// a64CalleeSavedGPR / FPR are preserved across calls: X19..X28 and D8..D15.
var a64CalleeSavedGPR = []vreg{19, 20, 21, 22, 23, 24, 25, 26, 27, 28}
var a64CalleeSavedFPR = []vreg{a64V(8), a64V(9), a64V(10), a64V(11), a64V(12), a64V(13), a64V(14), a64V(15)}

// a64Colors is the allocation order: caller-saved registers first, so that
// values not live across calls don't cost a save in the prologue.
func a64Colors(framePointer bool) (c [2][]int32) {
	for i := 0; i <= 15; i++ {
		c[0] = append(c[0], int32(i))
	}
	for _, r := range a64CalleeSavedGPR {
		c[0] = append(c[0], int32(r))
	}
	for i := 0; i < 32; i++ {
		if i < 8 || i > 15 {
			c[1] = append(c[1], int32(a64V(i)))
		}
	}
	for _, r := range a64CalleeSavedFPR {
		c[1] = append(c[1], int32(r))
	}
	return c
}

// a64Fallback receives definitions that are never live.
var a64Fallback = [2]int32{int32(arm64.IP1), int32(a64V(31))}

const (
	maFirst  mop = iota + 64
	maMovImm     // a(def) = imm (any 64-bit pattern; sz 4 or 8)
	maALU        // a(def) = b op c (c reg or imm); sub = a64ALU; add/sub/and/orr/eor may shift a register c, see a64ShiftedOp
	maMadd       // a(def) = d ± b*c; sub 0 madd, 1 msub
	maMulh       // a(def) = high 64 bits of b*c; sub 1 signed
	maUnary      // a(def) = op b; sub = a64Neg / a64Mvn
	maExt        // a(def, sz) = extend low imm bits of b; sub 1 signed
	maCmp        // flags = b ? c (c reg or imm); sub = a64Cmp / a64Cmn / a64Tst
	maCset       // a(def) = cc
	maCsel       // a(def) = cc ? b : c (GPR or FP by class)
	maLoad       // a(def) = [b]; sz = access size; sub 1 sign-extends to sz2
	maStore      // [a] = b; sz = access size (b may be the zero register)
	maAddr       // a(def) = &b (slot, frame area, symbol or base+disp)
	maGOT        // a(def) = address of b.sym, loaded from the GOT
	maFOp        // a(def) = b op c; sub = arm64.FP2Op; sz = float size
	maFUn        // a(def) = op b; sub = arm64.FP1Op
	maFCvt       // a(def, sz) = float b of size sz2
	maFCmp       // flags = b ? c (c none: compare with 0)
	maIToF       // a(def float sz) = int b (sz2); sub 1 signed
	maFToI       // a(def int sz) = trunc float b (sz2); sub 1 signed
	maFMov       // a(def) = bits of b in the other register file; sz 4 or 8
	maFConst     // a(def float) = imm (an FMOV immediate, see arm64.FPImm8)
	maLdar       // a(def) = load-acquire [b.base]
	maStlr       // store-release [a.base] = b
	maAtomic     // a(def) = old [b.base]; sub = a64AtomicAdd/Xchg; c = operand; CAS: a = success, c = expected, d = new
	maDmb        // full barrier
	maTrap       // brk
	maLast
)

var maNames = [...]string{"", "movimm", "alu", "madd", "mulh", "unary", "ext", "cmp", "cset", "csel", "load", "store",
	"addr", "got", "fop", "fun", "fcvt", "fcmp", "itof", "ftoi", "fmov", "fconst", "ldar", "stlr", "atomic", "dmb", "trap"}

// a64ALU sub-operations of maALU.
const (
	a64Add uint8 = iota
	a64Sub
	a64And
	a64Orr
	a64Eor
	a64Lsl
	a64Lsr
	a64Asr
	a64Mul
	a64Sdiv
	a64Udiv
)

var a64ALUNames = [...]string{"add", "sub", "and", "orr", "eor", "lsl", "lsr", "asr", "mul", "sdiv", "udiv"}

// a64ShiftedOp makes c of an add, sub, and, orr or eor maALU a shifted
// register operand: c shifted by amt (sz2 holds the shift kind plus one,
// imm the amount).
func a64ShiftedOp(in *inst, s arm64.Shift, amt int64) *inst {
	in.sz2, in.imm = uint8(s)+1, amt
	return in
}

// a64Shift returns the shift of maALU's register operand c, if any.
func (in *inst) a64Shift() (s arm64.Shift, amt uint, ok bool) {
	if in.op != maALU || in.sz2 == 0 || in.c.kind != oReg {
		return 0, 0, false
	}
	return arm64.Shift(in.sz2 - 1), uint(in.imm), true
}

const (
	a64Neg uint8 = iota
	a64Mvn
)

const (
	a64Cmp uint8 = iota
	a64Cmn
	a64Tst
)

const (
	a64AtomicAdd uint8 = iota
	a64AtomicXchg
	a64AtomicCAS
)

func (in *inst) a64roles() (ra, rb int) {
	switch in.op {
	case maCmp, maFCmp, maDmb, maTrap:
		return 0, roleUse
	case maStore, maStlr:
		return 0, roleUse
	}
	return roleDef, roleUse
}

// a64Cond reads an AArch64 condition stored in a condExpr / inst.cc field
// (which have x86's type but hold arm64.Cond values on this target; both
// invert by flipping the low bit).
func a64Cond[T ~uint8](c T) arm64.Cond { return arm64.Cond(c) }

func (in *inst) a64String() string {
	s := "?"
	if int(in.op-maFirst) < len(maNames) {
		s = maNames[in.op-maFirst]
	}
	switch in.op {
	case maALU:
		s = a64ALUNames[in.sub]
	case maCset, maCsel:
		s += "." + a64Cond(in.cc).String()
	}
	s += fmt.Sprintf(".%d", in.sz)
	for i, o := range []opnd{in.a, in.b, in.c, in.d} {
		if o.kind == oNone {
			continue
		}
		if i > 0 {
			s += ","
		}
		s += " " + o.a64String()
	}
	if in.op == maMovImm || in.op == maFConst || in.op == maExt {
		s += fmt.Sprintf(" #%d", in.imm)
	}
	if sh, amt, ok := in.a64Shift(); ok {
		s += fmt.Sprintf(" %s #%d", sh, amt)
	}
	if in.op == mCall {
		s += " call"
	}
	return s
}

func (o opnd) a64String() string {
	if o.kind == oReg {
		return a64RegName(o.reg)
	}
	return o.String()
}

func a64RegName(r vreg) string {
	switch {
	case r == a64ZR:
		return "%zr"
	case r == a64SP:
		return "%sp"
	case r >= a64V0 && r < a64ZR:
		return fmt.Sprintf("%%v%d", r-a64V0)
	case r >= 0 && r < a64SP:
		return fmt.Sprintf("%%x%d", r)
	}
	return r.String()
}
