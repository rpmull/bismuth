package backend

import (
	"fmt"
	"math/bits"

	"git.philab.io/ryan/bismuth/compiler/arm64"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

// Instruction selection for AArch64. It shares the x86 selector's
// skeleton (block order, use counts, compare deferral into branches and
// selects, phi elimination) and replaces the parts that produce
// instructions. The sub-word convention is the same: an I8/I16/I32 value
// in a register occupies the low bits and the bits above are unspecified;
// operations that depend on them extend first. I1 holds 0 or 1.
//
// Constant offsets fold into loads and stores ([base, #imm], symbol
// low-12 offsets, stack slots) and a scaled index folds into register-
// offset addressing. Calls, parameters and returns, C structs by value
// included, are in arm64_call.go. What isn't supported yet (Mach-O and
// Windows output) returns an UnsupportedError, so that callers can fall
// back to the interpreter.

// UnsupportedError reports IR the AArch64 backend does not compile yet.
type UnsupportedError struct{ What string }

func (e *UnsupportedError) Error() string {
	return "arm64 backend: " + e.What + " is not supported yet"
}

func a64Unsupported(format string, args ...any) error {
	return &UnsupportedError{What: fmt.Sprintf(format, args...)}
}

// a64sz is the register width used for arithmetic on t.
func a64sz(t ir.Type) uint8 {
	if t.Size() == 8 {
		return 8
	}
	return 4
}

func (fb *fnBuilder) a64Analyze() {
	// A PtrAdd with a constant offset whose every use is the address of a
	// load or store is folded into those accesses.
	for _, b := range fb.order {
		for _, v := range b.Values {
			if v.Op != ir.OpPtrAdd || fb.nuses[v.ID] == 0 {
				continue
			}
			if _, ok := a64ConstOff(v.Args[1]); !ok && !fb.a64IndexOK(v) {
				continue
			}
			ok := true
			for _, u := range fb.users[v.ID] {
				if u.v == nil || u.idx != 0 || u.v.Block != v.Block {
					ok = false
					break
				}
				switch u.v.Op {
				case ir.OpLoad:
				case ir.OpStore:
					if u.v.Args[1] == v {
						ok = false
					}
				default:
					ok = false
				}
			}
			fb.absorb[v.ID] = ok
		}
	}
	// A shift by a constant whose only use is an operand of an add, sub,
	// and, or, xor or pointer add in the same block becomes that
	// instruction's shifted register operand (add x0, x1, x2, lsl #3).
	// Likewise a multiply whose only use is an add or the subtrahend of a
	// sub becomes a madd or msub.
	for _, b := range fb.order {
		for _, v := range b.Values {
			if fb.a64ShiftFoldable(v) || fb.a64MulFoldable(v) {
				fb.absorb[v.ID] = true
			}
		}
	}
}

func (fb *fnBuilder) a64MulFoldable(v *ir.Value) bool {
	if v.Op != ir.OpMul || v.Type == ir.I1 || fb.nuses[v.ID] != 1 || len(fb.users[v.ID]) != 1 {
		return false
	}
	for _, a := range v.Args {
		if c, ok := a64ConstOff(a); ok && c > 0 && c&(c-1) == 0 {
			return false // a shift
		}
	}
	u := fb.users[v.ID][0]
	if u.v == nil || u.v.Block != v.Block {
		return false
	}
	return u.v.Op == ir.OpAdd || (u.v.Op == ir.OpSub && u.idx == 1)
}

// a64IsMulOperand reports whether v is a multiply folded into its user.
func (fb *fnBuilder) a64IsMulOperand(v *ir.Value) bool {
	return v.Op == ir.OpMul && fb.absorb[v.ID]
}

func (fb *fnBuilder) a64ShiftFoldable(v *ir.Value) bool {
	switch v.Op {
	case ir.OpShl:
	case ir.OpLShr, ir.OpAShr:
		if v.Type.Size() < 4 {
			return false // the bits above an 8- or 16-bit value are unspecified
		}
	default:
		return false
	}
	if _, ok := a64ConstOff(v.Args[1]); !ok || fb.nuses[v.ID] != 1 || len(fb.users[v.ID]) != 1 {
		return false
	}
	u := fb.users[v.ID][0]
	if u.v == nil || u.v.Block != v.Block {
		return false
	}
	switch u.v.Op {
	case ir.OpAdd, ir.OpAnd, ir.OpOr, ir.OpXor:
		return true
	case ir.OpSub:
		return u.idx == 1
	case ir.OpPtrAdd:
		return u.idx == 1 && v.Type.Size() == 8
	}
	return false
}

// a64IsShiftOperand reports whether v is a shift folded into its user.
func (fb *fnBuilder) a64IsShiftOperand(v *ir.Value) bool {
	return fb.absorb[v.ID] && (v.Op == ir.OpShl || v.Op == ir.OpLShr || v.Op == ir.OpAShr)
}

// a64ShiftedALU emits d = a op (shift of s's operand), s a folded shift.
func (fb *fnBuilder) a64ShiftedALU(op, sz uint8, d, a vreg, s *ir.Value) {
	c, _ := a64ConstOff(s.Args[1])
	n := int64(uint64(c) % uint64(s.Type.Bits()))
	kind := map[ir.Op]arm64.Shift{ir.OpShl: arm64.LSL, ir.OpLShr: arm64.LSR, ir.OpAShr: arm64.ASR}[s.Op]
	a64ShiftedOp(fb.a64ALUReg(op, sz, d, a, fb.reg(s.Args[0])), kind, n)
}

// a64ConstOff returns the value of an integer constant offset.
func a64ConstOff(v *ir.Value) (int64, bool) {
	if v.Op == ir.OpConst && !v.Type.IsFloat() {
		return v.ConstInt(), true
	}
	return 0, false
}

// a64IndexOK reports whether PtrAdd p's offset is a register, possibly
// shifted (Shl by a constant), that register-offset addressing can take
// for every load/store using p.
func (fb *fnBuilder) a64IndexOK(p *ir.Value) bool {
	off := p.Args[1]
	shift := int64(0)
	if off.Op == ir.OpShl {
		if c, ok := a64ConstOff(off.Args[1]); ok {
			shift = c
		}
	}
	for _, u := range fb.users[p.ID] {
		if u.v == nil {
			return false
		}
		var t ir.Type
		switch u.v.Op {
		case ir.OpLoad:
			t = u.v.Type
		case ir.OpStore:
			t = u.v.Args[1].Type
		default:
			return false
		}
		if shift != 0 && 1<<shift != t.Size() {
			return false
		}
	}
	return off.Type.Size() == 8
}

func (fb *fnBuilder) a64Reg(v *ir.Value) vreg {
	switch v.Op {
	case ir.OpConst, ir.OpUndef:
		r := fb.newReg(v.Type)
		fb.a64ConstInto(r, v)
		return r
	case ir.OpGlobalAddr, ir.OpFuncAddr:
		if !fb.absorb[v.ID] {
			return fb.def(v)
		}
		r := fb.newReg(ir.Ptr)
		fb.a64AddrOfSym(r, v)
		return r
	case ir.OpAlloca:
		r := fb.newReg(ir.Ptr)
		fb.emit(&inst{op: maAddr, sz: 8, a: regOp(r), b: slotOp(fb.allocas[v.ID], 0)})
		return r
	}
	if fb.absorb[v.ID] {
		switch v.Op {
		case ir.OpPtrAdd:
			r := fb.newReg(ir.Ptr)
			fb.a64Lea(r, fb.a64Addr(v))
			return r
		case ir.OpICmp, ir.OpFCmp:
			r := fb.newReg(ir.I1)
			fb.emit(&inst{op: maCset, sz: 4, a: regOp(r), cc: x86.Cond(fb.a64CondOf(v).c1)})
			return r
		case ir.OpParam:
			if r := fb.vregOf[v.ID]; r != noReg {
				return r
			}
			panic(fmt.Sprintf("backend: param v%d has no register", v.ID))
		case ir.OpShl, ir.OpLShr, ir.OpAShr, ir.OpMul:
			// a folded shift or multiply its user needs in a register after all
			r := fb.newReg(v.Type)
			fb.a64Arith(v, r)
			return r
		}
	}
	return fb.def(v)
}

// a64Lea computes the address of a memory operand into r.
func (fb *fnBuilder) a64Lea(r vreg, m opnd) {
	if m.index != noReg {
		base := m
		base.index, base.scale = noReg, 1
		b := base.base
		if b == noReg || base.disp != 0 || base.frame != fNone || base.sym != "" {
			b = fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(b), b: base})
		}
		in := fb.a64ALUReg(a64Add, 8, r, b, m.index)
		if m.scale > 1 {
			a64ShiftedOp(in, arm64.LSL, int64(bits.TrailingZeros8(m.scale)))
		}
		return
	}
	fb.emit(&inst{op: maAddr, sz: 8, a: regOp(r), b: m})
}

func (fb *fnBuilder) a64MovImm(r vreg, t ir.Type, x int64) {
	sz := a64sz(t)
	if sz == 4 {
		x = int64(uint32(x))
	}
	fb.emit(&inst{op: maMovImm, sz: sz, a: regOp(r), imm: x})
}

func (fb *fnBuilder) a64ConstInto(r vreg, v *ir.Value) {
	if v.Op == ir.OpUndef {
		if v.Type.IsFloat() {
			fb.emit(&inst{op: maFMov, sz: 8, a: regOp(r), b: regOp(a64ZR)})
		} else {
			fb.a64MovImm(r, v.Type, 0)
		}
		return
	}
	if v.Type.IsFloat() {
		bitsv := ir.ConstBits(v)
		sz := uint8(v.Type.Size())
		if bitsv == 0 {
			fb.emit(&inst{op: maFMov, sz: sz, a: regOp(r), b: regOp(a64ZR)})
			return
		}
		if imm, ok := arm64.FPImm8(v.ConstFloat()); ok {
			fb.emit(&inst{op: maFConst, sz: sz, a: regOp(r), imm: int64(imm)})
			return
		}
		fb.emit(&inst{op: maLoad, sz: sz, a: regOp(r), b: fb.floatConstMem(v)})
		return
	}
	fb.a64MovImm(r, v.Type, v.ConstInt())
}

func (fb *fnBuilder) a64AddrOfSym(r vreg, v *ir.Value) {
	_, isFunc := fb.ms.funcLabel[v.Sym]
	if isFunc || fb.isInternalGlobal(v) {
		fb.emit(&inst{op: maAddr, sz: 8, a: regOp(r), b: symOp(v.Sym, 0)})
		return
	}
	fb.emit(&inst{op: maGOT, sz: 8, a: regOp(r), b: gotOp(v.Sym)})
}

// a64Addr returns the memory operand for the address p.
func (fb *fnBuilder) a64Addr(p *ir.Value) opnd {
	var disp int64
	for p.Op == ir.OpPtrAdd && fb.absorb[p.ID] {
		c, ok := a64ConstOff(p.Args[1])
		if !ok {
			// register offset, possibly shifted
			off := p.Args[1]
			scale := uint8(1)
			if off.Op == ir.OpShl {
				if s, ok := a64ConstOff(off.Args[1]); ok && s > 0 && s <= 3 {
					scale = 1 << s
					off = off.Args[0]
				}
			}
			base := fb.reg(p.Args[0])
			m := memBase(base, disp)
			if disp != 0 {
				t := fb.mf.newVreg(clsGPR)
				fb.emit(&inst{op: maAddr, sz: 8, a: regOp(t), b: m})
				m = memBase(t, 0)
			}
			m.index, m.scale = fb.reg(off), scale
			return m
		}
		disp += c
		p = p.Args[0]
	}
	switch {
	case p.Op == ir.OpAlloca:
		return slotOp(fb.allocas[p.ID], disp)
	case fb.isInternalGlobal(p):
		return symOp(p.Sym, disp)
	}
	return memBase(fb.reg(p), disp)
}

// ---------------------------------------------------------------------------
// Compares

func a64IntCond(p ir.Pred) arm64.Cond {
	switch p {
	case ir.PredEQ:
		return arm64.EQ
	case ir.PredNE:
		return arm64.NE
	case ir.PredSLT:
		return arm64.LT
	case ir.PredSLE:
		return arm64.LE
	case ir.PredSGT:
		return arm64.GT
	case ir.PredSGE:
		return arm64.GE
	case ir.PredULT:
		return arm64.LO
	case ir.PredULE:
		return arm64.LS
	case ir.PredUGT:
		return arm64.HI
	case ir.PredUGE:
		return arm64.HS
	}
	panic(fmt.Sprintf("backend: bad integer predicate %v", p))
}

// a64FloatCond maps a float predicate to the condition after FCMP, which
// sets N for less, Z for equal, C for greater or equal or unordered and V
// for unordered.
func a64FloatCond(p ir.Pred) arm64.Cond {
	switch p {
	case ir.PredFEQ:
		return arm64.EQ
	case ir.PredFNE:
		return arm64.NE
	case ir.PredFLT:
		return arm64.MI
	case ir.PredFLE:
		return arm64.LS
	case ir.PredFGT:
		return arm64.GT
	case ir.PredFGE:
		return arm64.GE
	case ir.PredFUNO:
		return arm64.VS
	case ir.PredFORD:
		return arm64.VC
	}
	panic(fmt.Sprintf("backend: bad float predicate %v", p))
}

func a64CE(c arm64.Cond) condExpr { return condExpr{mode: cSingle, c1: x86.Cond(c)} }

func (fb *fnBuilder) a64CondOf(c *ir.Value) condExpr {
	if (c.Op == ir.OpICmp || c.Op == ir.OpFCmp) && fb.absorb[c.ID] {
		return fb.a64EmitCmp(c)
	}
	r := fb.reg(c)
	fb.emit(&inst{op: maCmp, sub: a64Tst, sz: 4, b: regOp(r), c: immOp(1)})
	return a64CE(arm64.NE)
}

// a64Extend returns a register holding v extended to 32 bits (or v itself
// when it is 32 or 64 bits wide).
func (fb *fnBuilder) a64Extend(v *ir.Value, signed bool) vreg {
	r := fb.reg(v)
	n := v.Type.Bits()
	if v.Type == ir.I1 {
		n = 1
		signed = false
	}
	if n >= 32 {
		return r
	}
	t := fb.mf.newVreg(clsGPR)
	fb.a64ExtTo(t, r, 4, n, signed)
	return t
}

// a64ExtTo emits d (size sz) = extension of the low n bits of r.
func (fb *fnBuilder) a64ExtTo(d, r vreg, sz uint8, n int, signed bool) {
	var s uint8
	if signed {
		s = 1
	}
	fb.emit(&inst{op: maExt, sz: sz, sub: s, a: regOp(d), b: regOp(r), imm: int64(n)})
}

func (fb *fnBuilder) a64EmitCmp(v *ir.Value) condExpr {
	x, y := v.Args[0], v.Args[1]
	p := ir.Pred(v.AuxInt)
	if v.Op == ir.OpFCmp {
		sz := uint8(x.Type.Size())
		a := fb.reg(x)
		if y.Op == ir.OpConst && ir.ConstBits(y) == 0 {
			fb.emit(&inst{op: maFCmp, sz: sz, b: regOp(a)})
		} else {
			fb.emit(&inst{op: maFCmp, sz: sz, b: regOp(a), c: regOp(fb.reg(y))})
		}
		return a64CE(a64FloatCond(p))
	}
	if x.Op == ir.OpConst && y.Op != ir.OpConst {
		x, y = y, x
		p = p.Swapped()
	}
	t := x.Type
	sz := a64sz(t)
	signed := p == ir.PredSLT || p == ir.PredSLE || p == ir.PredSGT || p == ir.PredSGE
	a := fb.a64Extend(x, signed)
	if c, ok := a64ConstOff(y); ok {
		// the constant as the extended register sees it
		if t.Size() < 8 {
			if signed || t == ir.I32 {
				c = ir.NormInt(t, c)
			} else {
				c = int64(ir.Mask(t, uint64(c)))
			}
		}
		if t == ir.I32 && !signed {
			c = int64(int32(c)) // compared at 32 bits
		}
		switch {
		case arm64.CanAddImm(c):
			fb.emit(&inst{op: maCmp, sub: a64Cmp, sz: sz, b: regOp(a), c: immOp(c)})
			return a64CE(a64IntCond(p))
		case c != -1<<63 && arm64.CanAddImm(-c):
			fb.emit(&inst{op: maCmp, sub: a64Cmn, sz: sz, b: regOp(a), c: immOp(-c)})
			return a64CE(a64IntCond(p))
		}
	}
	b := fb.a64Extend(y, signed)
	fb.emit(&inst{op: maCmp, sub: a64Cmp, sz: sz, b: regOp(a), c: regOp(b)})
	return a64CE(a64IntCond(p))
}

// ---------------------------------------------------------------------------
// Values

func (fb *fnBuilder) a64Value(v *ir.Value) error {
	switch v.Op {
	case ir.OpCopy:
		fb.copy(fb.def(v), fb.reg(v.Args[0]))
	case ir.OpAdd, ir.OpSub, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpShl, ir.OpLShr, ir.OpAShr, ir.OpNeg, ir.OpNot:
		fb.a64Arith(v, fb.def(v))
	case ir.OpSDiv, ir.OpUDiv, ir.OpSRem, ir.OpURem:
		fb.a64Div(v)
	case ir.OpFAdd, ir.OpFSub, ir.OpFMul, ir.OpFDiv, ir.OpFMin, ir.OpFMax:
		op := map[ir.Op]arm64.FP2Op{ir.OpFAdd: arm64.FADD, ir.OpFSub: arm64.FSUB, ir.OpFMul: arm64.FMUL,
			ir.OpFDiv: arm64.FDIV, ir.OpFMin: arm64.FMINNM, ir.OpFMax: arm64.FMAXNM}[v.Op]
		fb.emit(&inst{op: maFOp, sub: uint8(op), sz: uint8(v.Type.Size()), a: regOp(fb.def(v)), b: regOp(fb.reg(v.Args[0])), c: regOp(fb.reg(v.Args[1]))})
	case ir.OpFNeg, ir.OpFSqrt, ir.OpFAbs:
		op := map[ir.Op]arm64.FP1Op{ir.OpFNeg: arm64.FNEG, ir.OpFSqrt: arm64.FSQRT, ir.OpFAbs: arm64.FABS}[v.Op]
		fb.emit(&inst{op: maFUn, sub: uint8(op), sz: uint8(v.Type.Size()), a: regOp(fb.def(v)), b: regOp(fb.reg(v.Args[0]))})
	case ir.OpICmp, ir.OpFCmp:
		ce := fb.a64EmitCmp(v)
		fb.emit(&inst{op: maCset, sz: 4, a: regOp(fb.def(v)), cc: ce.c1})
	case ir.OpSExt, ir.OpZExt, ir.OpTrunc, ir.OpSIToFP, ir.OpUIToFP, ir.OpFPToSI, ir.OpFPToUI, ir.OpFPExt, ir.OpFPTrunc, ir.OpBitcast:
		fb.a64Conv(v)
	case ir.OpSelect:
		a := fb.reg(v.Args[1])
		b := fb.reg(v.Args[2])
		ce := fb.a64CondOf(v.Args[0])
		sz := a64sz(v.Type)
		if v.Type.IsFloat() {
			sz = uint8(v.Type.Size())
		}
		fb.emit(&inst{op: maCsel, sz: sz, cc: ce.c1, a: regOp(fb.def(v)), b: regOp(a), c: regOp(b)})
	case ir.OpLoad:
		fb.a64Load(fb.def(v), v.Type, fb.a64Addr(v.Args[0]))
	case ir.OpStore:
		fb.a64Store(fb.a64Addr(v.Args[0]), v.Args[1])
	case ir.OpPtrAdd:
		x, y := v.Args[0], v.Args[1]
		if x.Op == ir.OpAlloca || fb.isInternalGlobal(x) {
			if c, ok := a64ConstOff(y); ok {
				fb.emit(&inst{op: maAddr, sz: 8, a: regOp(fb.def(v)), b: fb.a64Addr(x).withDisp(c)})
				return nil
			}
		}
		if fb.a64IsShiftOperand(y) {
			fb.a64ShiftedALU(a64Add, 8, fb.def(v), fb.reg(x), y)
			return nil
		}
		fb.a64AddSub(a64Add, 8, fb.def(v), fb.reg(x), y)
	case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
		return fb.a64Mem(v)
	case ir.OpCall, ir.OpCallInd:
		return fb.a64LowerCall(v)
	case ir.OpAtomicLoad:
		p := fb.reg(v.Args[0])
		sz := uint8(v.Type.Size())
		if v.Type.IsFloat() {
			g := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maLdar, sz: sz, a: regOp(g), b: memBase(p, 0)})
			fb.emit(&inst{op: maFMov, sz: sz, a: regOp(fb.def(v)), b: regOp(g)})
			return nil
		}
		fb.emit(&inst{op: maLdar, sz: sz, a: regOp(fb.def(v)), b: memBase(p, 0)})
	case ir.OpAtomicStore:
		p := fb.reg(v.Args[0])
		val := v.Args[1]
		sz := uint8(val.Type.Size())
		r := fb.a64StoreReg(val)
		if val.Type.IsFloat() {
			g := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maFMov, sz: sz, a: regOp(g), b: regOp(r)})
			r = g
		}
		fb.emit(&inst{op: maStlr, sz: sz, a: memBase(p, 0), b: regOp(r)})
	case ir.OpAtomicAdd, ir.OpAtomicXchg:
		if v.Type.IsFloat() {
			return a64Unsupported("float atomic %s", v.Op)
		}
		p := fb.reg(v.Args[0])
		x := fb.a64StoreReg(v.Args[1])
		sub := a64AtomicAdd
		if v.Op == ir.OpAtomicXchg {
			sub = a64AtomicXchg
		}
		fb.emit(&inst{op: maAtomic, sub: sub, sz: uint8(v.Type.Size()), a: regOp(fb.def(v)), b: memBase(p, 0), c: regOp(x), early: true})
	case ir.OpAtomicCAS:
		t := v.Args[1].Type
		if t.IsFloat() {
			return a64Unsupported("float compare-and-swap")
		}
		p := fb.reg(v.Args[0])
		exp := fb.a64Extend(v.Args[1], false)
		nw := fb.a64StoreReg(v.Args[2])
		fb.emit(&inst{op: maAtomic, sub: a64AtomicCAS, sz: uint8(t.Size()), a: regOp(fb.def(v)), b: memBase(p, 0), c: regOp(exp), d: regOp(nw), early: true})
	case ir.OpFence:
		fb.emit(&inst{op: maDmb})
	case ir.OpGlobalAddr, ir.OpFuncAddr:
		fb.a64AddrOfSym(fb.def(v), v)
	case ir.OpPhi, ir.OpParam, ir.OpConst, ir.OpUndef, ir.OpAlloca:
		// handled elsewhere
	default:
		return fmt.Errorf("unsupported op %s", v.Op)
	}
	return nil
}

// a64StoreReg returns a register holding v for storing, using the zero
// register for integer zero.
func (fb *fnBuilder) a64StoreReg(v *ir.Value) vreg {
	if !v.Type.IsFloat() && (v.Op == ir.OpUndef || v.Op == ir.OpConst && v.ConstInt() == 0) {
		return a64ZR
	}
	return fb.reg(v)
}

func (fb *fnBuilder) a64Load(d vreg, t ir.Type, m opnd) {
	fb.emit(&inst{op: maLoad, sz: uint8(t.Size()), a: regOp(d), b: m})
}

func (fb *fnBuilder) a64Store(m opnd, v *ir.Value) {
	fb.emit(&inst{op: maStore, sz: uint8(v.Type.Size()), a: m, b: regOp(fb.a64StoreReg(v))})
}

// a64AddSub emits d = a ± y with y folded as an immediate where it fits.
func (fb *fnBuilder) a64AddSub(op uint8, sz uint8, d, a vreg, y *ir.Value) {
	if c, ok := a64ConstOff(y); ok {
		if sz == 4 {
			c = int64(int32(c))
		}
		if op == a64Sub {
			c = -c
		}
		switch {
		case arm64.CanAddImm(c):
			fb.emit(&inst{op: maALU, sub: a64Add, sz: sz, a: regOp(d), b: regOp(a), c: immOp(c)})
			return
		case c != -1<<63 && arm64.CanAddImm(-c):
			fb.emit(&inst{op: maALU, sub: a64Sub, sz: sz, a: regOp(d), b: regOp(a), c: immOp(-c)})
			return
		}
	}
	fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: regOp(fb.reg(y))})
}

func (fb *fnBuilder) a64Arith(v *ir.Value, d vreg) {
	t := v.Type
	sz := a64sz(t)
	switch v.Op {
	case ir.OpNeg:
		fb.emit(&inst{op: maUnary, sub: a64Neg, sz: sz, a: regOp(d), b: regOp(fb.reg(v.Args[0]))})
		return
	case ir.OpNot:
		if t == ir.I1 {
			fb.emit(&inst{op: maALU, sub: a64Eor, sz: 4, a: regOp(d), b: regOp(fb.reg(v.Args[0])), c: immOp(1)})
			return
		}
		fb.emit(&inst{op: maUnary, sub: a64Mvn, sz: sz, a: regOp(d), b: regOp(fb.reg(v.Args[0]))})
		return
	}
	x, y := v.Args[0], v.Args[1]
	if v.Op.IsCommutative() && x.Op == ir.OpConst && y.Op != ir.OpConst {
		x, y = y, x
	}
	if v.Op.IsCommutative() && fb.a64IsShiftOperand(x) && !fb.a64IsShiftOperand(y) && y.Op != ir.OpConst {
		x, y = y, x
	}
	if fb.a64IsShiftOperand(y) {
		op := map[ir.Op]uint8{ir.OpAdd: a64Add, ir.OpSub: a64Sub, ir.OpAnd: a64And, ir.OpOr: a64Orr, ir.OpXor: a64Eor}[v.Op]
		fb.a64ShiftedALU(op, sz, d, fb.reg(x), y)
		return
	}
	if v.Op == ir.OpAdd && fb.a64IsMulOperand(x) && !fb.a64IsMulOperand(y) {
		x, y = y, x
	}
	if fb.a64IsMulOperand(y) {
		// madd d, m0, m1, x / msub d, m0, m1, x
		var sub uint8
		if v.Op == ir.OpSub {
			sub = 1
		}
		a := fb.reg(x)
		fb.emit(&inst{op: maMadd, sub: sub, sz: sz, a: regOp(d), b: regOp(fb.reg(y.Args[0])), c: regOp(fb.reg(y.Args[1])), d: regOp(a)})
		return
	}
	switch v.Op {
	case ir.OpAdd:
		fb.a64AddSub(a64Add, sz, d, fb.reg(x), y)
	case ir.OpSub:
		if c, ok := a64ConstOff(x); ok && c == 0 {
			fb.emit(&inst{op: maUnary, sub: a64Neg, sz: sz, a: regOp(d), b: regOp(fb.reg(y))})
			return
		}
		fb.a64AddSub(a64Sub, sz, d, fb.reg(x), y)
	case ir.OpAnd, ir.OpOr, ir.OpXor:
		op := map[ir.Op]uint8{ir.OpAnd: a64And, ir.OpOr: a64Orr, ir.OpXor: a64Eor}[v.Op]
		a := fb.reg(x)
		if c, ok := a64ConstOff(y); ok {
			u := uint64(c)
			if sz == 4 {
				u &= 0xffffffff
			}
			if arm64.CanLogicImm(u, int(sz)) {
				fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: immOp(int64(u))})
				return
			}
		}
		fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: regOp(fb.reg(y))})
	case ir.OpMul:
		a := fb.reg(x)
		if c, ok := a64ConstOff(y); ok && c > 0 && c&(c-1) == 0 {
			fb.emit(&inst{op: maALU, sub: a64Lsl, sz: sz, a: regOp(d), b: regOp(a), c: immOp(int64(bits.TrailingZeros64(uint64(c))))})
			return
		}
		fb.emit(&inst{op: maALU, sub: a64Mul, sz: sz, a: regOp(d), b: regOp(a), c: regOp(fb.reg(y))})
	case ir.OpShl, ir.OpLShr, ir.OpAShr:
		op := map[ir.Op]uint8{ir.OpShl: a64Lsl, ir.OpLShr: a64Lsr, ir.OpAShr: a64Asr}[v.Op]
		nb := t.Bits()
		var a vreg
		switch v.Op {
		case ir.OpShl:
			a = fb.reg(x)
		case ir.OpLShr:
			a = fb.a64Extend(x, false)
		default:
			a = fb.a64Extend(x, true)
		}
		if c, ok := a64ConstOff(y); ok {
			n := int64(uint64(c) % uint64(nb))
			if n == 0 {
				fb.copy(d, a)
				return
			}
			fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: immOp(n)})
			return
		}
		cnt := fb.reg(y)
		if nb < 32 {
			m := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maALU, sub: a64And, sz: 4, a: regOp(m), b: regOp(cnt), c: immOp(int64(nb - 1))})
			cnt = m
		}
		fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: regOp(cnt)})
	}
}

func (fb *fnBuilder) a64Div(v *ir.Value) {
	if c, ok := a64ConstOff(v.Args[1]); ok && fb.a64DivConst(v, fb.def(v), c) {
		return
	}
	signed := v.Op == ir.OpSDiv || v.Op == ir.OpSRem
	sz := a64sz(v.Type)
	a := fb.a64Extend(v.Args[0], signed)
	b := fb.a64Extend(v.Args[1], signed)
	op := a64Udiv
	if signed {
		op = a64Sdiv
	}
	d := fb.def(v)
	if v.Op == ir.OpSDiv || v.Op == ir.OpUDiv {
		fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(d), b: regOp(a), c: regOp(b)})
		return
	}
	q := fb.mf.newVreg(clsGPR)
	fb.emit(&inst{op: maALU, sub: op, sz: sz, a: regOp(q), b: regOp(a), c: regOp(b)})
	// d = a - q*b
	fb.emit(&inst{op: maMadd, sub: 1, sz: sz, a: regOp(d), b: regOp(q), c: regOp(b), d: regOp(a)})
}

func (fb *fnBuilder) a64Conv(v *ir.Value) {
	x := v.Args[0]
	from, to := x.Type, v.Type
	d := fb.def(v)
	switch v.Op {
	case ir.OpTrunc:
		fb.copy(d, fb.reg(x))
	case ir.OpZExt, ir.OpSExt:
		n := from.Bits()
		signed := v.Op == ir.OpSExt
		if from == ir.I1 {
			n, signed = 1, false // true extends to 1, as on x86
		}
		fb.a64ExtTo(d, fb.reg(x), a64sz(to), n, signed)
	case ir.OpSIToFP, ir.OpUIToFP:
		signed := v.Op == ir.OpSIToFP
		r := fb.a64Extend(x, signed)
		var s uint8
		if signed {
			s = 1
		}
		fb.emit(&inst{op: maIToF, sub: s, sz: uint8(to.Size()), sz2: a64sz(from), a: regOp(d), b: regOp(r)})
	case ir.OpFPToSI, ir.OpFPToUI:
		var s uint8
		if v.Op == ir.OpFPToSI {
			s = 1
		}
		fb.emit(&inst{op: maFToI, sub: s, sz: a64sz(to), sz2: uint8(from.Size()), a: regOp(d), b: regOp(fb.reg(x))})
	case ir.OpFPExt, ir.OpFPTrunc:
		fb.emit(&inst{op: maFCvt, sz: uint8(to.Size()), sz2: uint8(from.Size()), a: regOp(d), b: regOp(fb.reg(x))})
	case ir.OpBitcast:
		if from.IsFloat() == to.IsFloat() {
			fb.copy(d, fb.reg(x))
			return
		}
		fb.emit(&inst{op: maFMov, sz: uint8(to.Size()), a: regOp(d), b: regOp(fb.reg(x))})
	}
}

// a64Mem lowers Memcpy, Memmove and Memset: short constant lengths inline
// (all loads before all stores, so overlap is fine), others call libc.
func (fb *fnBuilder) a64Mem(v *ir.Value) error {
	dst, src, n := v.Args[0], v.Args[1], v.Args[2]
	if c, ok := a64ConstOff(n); ok && c >= 0 && c <= 64 {
		if c == 0 {
			return nil
		}
		dm := fb.a64Addr(dst)
		chunks := func(f func(off int64, size int64)) {
			for off := int64(0); off < c; {
				size := int64(8)
				for size > c-off {
					size /= 2
				}
				f(off, size)
				off += size
			}
		}
		st := func(off, size int64, r vreg) {
			fb.emit(&inst{op: maStore, sz: uint8(size), a: dm.withDisp(off), b: regOp(r)})
		}
		if v.Op == ir.OpMemset {
			var pat vreg = a64ZR
			if b, ok := a64ConstOff(src); ok {
				if x := uint64(uint8(b)) * 0x0101010101010101; x != 0 {
					pat = fb.mf.newVreg(clsGPR)
					fb.emit(&inst{op: maMovImm, sz: 8, a: regOp(pat), imm: int64(x)})
				}
			} else {
				b := fb.mf.newVreg(clsGPR)
				fb.a64ExtTo(b, fb.reg(src), 8, 8, false)
				k := fb.mf.newVreg(clsGPR)
				fb.emit(&inst{op: maMovImm, sz: 8, a: regOp(k), imm: 0x0101010101010101})
				pat = fb.mf.newVreg(clsGPR)
				fb.emit(&inst{op: maALU, sub: a64Mul, sz: 8, a: regOp(pat), b: regOp(b), c: regOp(k)})
			}
			chunks(func(off, size int64) { st(off, size, pat) })
			return nil
		}
		sm := fb.a64Addr(src)
		type piece struct {
			off, size int64
			r         vreg
		}
		var ps []piece
		chunks(func(off, size int64) {
			r := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maLoad, sz: uint8(size), a: regOp(r), b: sm.withDisp(off)})
			ps = append(ps, piece{off, size, r})
		})
		for _, p := range ps {
			st(p.off, p.size, p.r)
		}
		return nil
	}
	name := map[ir.Op]string{ir.OpMemcpy: "memcpy", ir.OpMemmove: "memmove", ir.OpMemset: "memset"}[v.Op]
	args := []vreg{fb.reg(dst), fb.reg(src), fb.reg(n)}
	if v.Op == ir.OpMemset {
		b := fb.mf.newVreg(clsGPR)
		fb.a64ExtTo(b, args[1], 4, 8, false)
		args[1] = b
	}
	for i, r := range args {
		fb.copy(a64X(i), r)
	}
	fb.emit(&inst{op: mCall, callSym: name, callGOT: true, uses: []vreg{a64X(0), a64X(1), a64X(2)}, defs: append([]vreg{}, a64CallClobbers...)})
	fb.mf.hasCall = true
	return nil
}
