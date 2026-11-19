package opt

import (
	"math"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// InstCombine applies algebraic simplifications and canonicalizations
// until a fixed point. Canonical forms: constants are the second operand
// of commutative ops and compares; x-c becomes x+(-c); constant offsets
// are pulled outward in PtrAdd chains.
func InstCombine(c *Ctx, f *ir.Func) bool {
	CopyElim(f)
	changed := false
	for sweep := 0; sweep < 16; sweep++ {
		ch := false
		for _, b := range f.Blocks {
			for i := 0; i < len(b.Values); i++ {
				v := b.Values[i]
				if v.Block != b || v.Op == ir.OpCopy {
					continue
				}
				if combine(c, f, v) {
					ch = true
				}
			}
		}
		if ch {
			CopyElim(f)
			changed = true
		} else {
			break
		}
	}
	if changed {
		DCE(f)
	}
	return changed
}

func isConst(v *ir.Value) bool { return v.Op == ir.OpConst }

// cbits returns the canonical constant bits (ok=false if not a const).
func cbits(v *ir.Value) (uint64, bool) {
	if v.Op != ir.OpConst {
		return 0, false
	}
	return ir.ConstBits(v), true
}

func isC(v *ir.Value, x uint64) bool {
	b, ok := cbits(v)
	return ok && b == ir.Mask(v.Type, x)
}

func allOnes(t ir.Type) uint64 { return ir.MaxUnsigned(t) }

func rewrite(v *ir.Value, op ir.Op, aux int64, args ...*ir.Value) {
	for _, a := range args {
		a.Uses++
	}
	v.Reset(op)
	v.AuxInt = aux
	v.SetArgs(args...)
	for _, a := range args {
		a.Uses--
	}
}

func combine(c *Ctx, f *ir.Func, v *ir.Value) bool {
	t := v.Type
	kc := func(x uint64) *ir.Value { return f.ConstOfBits(t, ir.Mask(t, x)) }
	// full constant folding
	if v.Op.IsPure() && len(v.Args) > 0 && v.Op != ir.OpCopy && v.Op != ir.OpPhi {
		var args [3]uint64
		all := true
		for i, a := range v.Args {
			x, ok := cbits(a)
			if !ok {
				all = false
				break
			}
			args[i] = x
		}
		if all {
			if r, ok := ir.Fold(v.Op, t, v.Args[0].Type, v.AuxInt, args[:len(v.Args)]); ok {
				v.BecomeConstBits(r)
				return true
			}
		}
	}
	if v.Op.IsCommutative() && isConst(v.Args[0]) && !isConst(v.Args[1]) {
		a0, a1 := v.Args[0], v.Args[1]
		v.Args[0], v.Args[1] = a1, a0
		return true
	}
	var x, y *ir.Value
	if len(v.Args) > 0 {
		x = v.Args[0]
	}
	if len(v.Args) > 1 {
		y = v.Args[1]
	}
	switch v.Op {
	case ir.OpAdd:
		if isC(y, 0) {
			v.BecomeCopy(x)
			return true
		}
		if cy, ok := cbits(y); ok && x.Op == ir.OpAdd {
			if cx, ok := cbits(x.Args[1]); ok {
				rewrite(v, ir.OpAdd, 0, x.Args[0], kc(cx+cy))
				return true
			}
		}
		if y.Op == ir.OpNeg {
			rewrite(v, ir.OpSub, 0, x, y.Args[0])
			return true
		}
		if x.Op == ir.OpNeg {
			rewrite(v, ir.OpSub, 0, y, x.Args[0])
			return true
		}
		// (a - b) + b -> a
		if x.Op == ir.OpSub && x.Args[1] == y {
			v.BecomeCopy(x.Args[0])
			return true
		}
		if y.Op == ir.OpSub && y.Args[1] == x {
			v.BecomeCopy(y.Args[0])
			return true
		}
	case ir.OpSub:
		if x == y {
			v.BecomeConst(0)
			return true
		}
		if cy, ok := cbits(y); ok {
			if cy == 0 {
				v.BecomeCopy(x)
				return true
			}
			rewrite(v, ir.OpAdd, 0, x, kc(-cy))
			return true
		}
		if isC(x, 0) {
			rewrite(v, ir.OpNeg, 0, y)
			return true
		}
		if y.Op == ir.OpNeg {
			rewrite(v, ir.OpAdd, 0, x, y.Args[0])
			return true
		}
		if x.Op == ir.OpAdd {
			if x.Args[1] == y {
				v.BecomeCopy(x.Args[0])
				return true
			}
			if x.Args[0] == y {
				v.BecomeCopy(x.Args[1])
				return true
			}
		}
		// (a + c) - b -> (a - b) + c keeps constants outermost
		if x.Op == ir.OpAdd && isConst(x.Args[1]) && x.Uses == 1 {
			d := insertBefore(v, ir.OpSub, t, x.Args[0], y)
			rewrite(v, ir.OpAdd, 0, d, x.Args[1])
			return true
		}
	case ir.OpMul:
		if cy, ok := cbits(y); ok {
			switch {
			case cy == 0:
				v.BecomeConst(0)
				return true
			case cy == 1:
				v.BecomeCopy(x)
				return true
			case cy == allOnes(t) && t != ir.I1:
				rewrite(v, ir.OpNeg, 0, x)
				return true
			}
			if k, ok := ir.IsPow2(cy); ok {
				rewrite(v, ir.OpShl, 0, x, kc(uint64(k)))
				return true
			}
			if x.Op == ir.OpMul {
				if cx, ok := cbits(x.Args[1]); ok {
					rewrite(v, ir.OpMul, 0, x.Args[0], kc(cx*cy))
					return true
				}
			}
			// (a + c1) * c2 -> a*c2 + c1*c2 (exposes constant offsets)
			if x.Op == ir.OpAdd && x.Uses == 1 {
				if cx, ok := cbits(x.Args[1]); ok {
					m := insertBefore(v, ir.OpMul, t, x.Args[0], y)
					rewrite(v, ir.OpAdd, 0, m, kc(cx*cy))
					return true
				}
			}
		}
	case ir.OpUDiv:
		if cy, ok := cbits(y); ok && cy != 0 {
			if cy == 1 {
				v.BecomeCopy(x)
				return true
			}
			if k, ok := ir.IsPow2(cy); ok {
				rewrite(v, ir.OpLShr, 0, x, kc(uint64(k)))
				return true
			}
		}
	case ir.OpURem:
		if cy, ok := cbits(y); ok && cy != 0 {
			if cy == 1 {
				v.BecomeConst(0)
				return true
			}
			if _, ok := ir.IsPow2(cy); ok {
				rewrite(v, ir.OpAnd, 0, x, kc(cy-1))
				return true
			}
		}
	case ir.OpSDiv, ir.OpSRem:
		if t == ir.I1 {
			break
		}
		cy, ok := cbits(y)
		if !ok || cy == 0 {
			break
		}
		if cy == 1 || cy == allOnes(t) {
			if v.Op == ir.OpSRem {
				v.BecomeConst(0)
			} else if cy == 1 {
				v.BecomeCopy(x)
			} else {
				rewrite(v, ir.OpNeg, 0, x)
			}
			return true
		}
		k, ok := ir.IsPow2(cy)
		if !ok || k >= t.Bits()-1 {
			break
		}
		bits := uint64(t.Bits())
		sign := insertBefore(v, ir.OpAShr, t, x, kc(bits-1))
		bias := insertBefore(v, ir.OpLShr, t, sign, kc(bits-uint64(k)))
		sum := insertBefore(v, ir.OpAdd, t, x, bias)
		if v.Op == ir.OpSDiv {
			rewrite(v, ir.OpAShr, 0, sum, kc(uint64(k)))
		} else {
			m := insertBefore(v, ir.OpAnd, t, sum, kc(-cy))
			rewrite(v, ir.OpSub, 0, x, m)
		}
		return true
	case ir.OpAnd:
		if x == y {
			v.BecomeCopy(x)
			return true
		}
		if cy, ok := cbits(y); ok {
			if cy == 0 {
				v.BecomeConst(0)
				return true
			}
			if cy == allOnes(t) {
				v.BecomeCopy(x)
				return true
			}
			if x.Op == ir.OpAnd {
				if cx, ok := cbits(x.Args[1]); ok {
					rewrite(v, ir.OpAnd, 0, x.Args[0], kc(cx&cy))
					return true
				}
			}
			if x.Op == ir.OpZExt && x.Args[0].Type != ir.I1 && cy&ir.MaxUnsigned(x.Args[0].Type) == ir.MaxUnsigned(x.Args[0].Type) {
				v.BecomeCopy(x)
				return true
			}
		}
		if t == ir.I1 && (x.Op == ir.OpNot && x.Args[0] == y || y.Op == ir.OpNot && y.Args[0] == x) {
			v.BecomeConst(0)
			return true
		}
	case ir.OpOr:
		if x == y {
			v.BecomeCopy(x)
			return true
		}
		if cy, ok := cbits(y); ok {
			if cy == 0 {
				v.BecomeCopy(x)
				return true
			}
			if cy == allOnes(t) {
				v.BecomeConstBits(cy)
				return true
			}
			if x.Op == ir.OpOr {
				if cx, ok := cbits(x.Args[1]); ok {
					rewrite(v, ir.OpOr, 0, x.Args[0], kc(cx|cy))
					return true
				}
			}
		}
		if t == ir.I1 && (x.Op == ir.OpNot && x.Args[0] == y || y.Op == ir.OpNot && y.Args[0] == x) {
			v.BecomeConst(1)
			return true
		}
	case ir.OpXor:
		if x == y {
			v.BecomeConst(0)
			return true
		}
		if cy, ok := cbits(y); ok {
			if cy == 0 {
				v.BecomeCopy(x)
				return true
			}
			if cy == allOnes(t) {
				rewrite(v, ir.OpNot, 0, x)
				return true
			}
			if x.Op == ir.OpXor {
				if cx, ok := cbits(x.Args[1]); ok {
					rewrite(v, ir.OpXor, 0, x.Args[0], kc(cx^cy))
					return true
				}
			}
		}
	case ir.OpShl, ir.OpLShr, ir.OpAShr:
		bits := uint64(t.Bits())
		if isC(x, 0) {
			v.BecomeConst(0)
			return true
		}
		cy, ok := cbits(y)
		if !ok {
			break
		}
		n := cy % bits
		if n == 0 && t != ir.I1 {
			v.BecomeCopy(x)
			return true
		}
		if cy != n || y.Type != t {
			rewrite(v, v.Op, 0, x, kc(n))
			return true
		}
		if v.Op == ir.OpLShr && x.Op == ir.OpOr && t != ir.I1 {
			for k := 0; k < 2; k++ {
				if lowOnly(x.Args[k], int(n)) {
					rewrite(v, ir.OpLShr, 0, x.Args[1-k], y)
					return true
				}
			}
		}
		if v.Op == ir.OpLShr && lowOnly(x, int(n)) && t != ir.I1 {
			v.BecomeConst(0)
			return true
		}
		if x.Op == v.Op && x.Args[1].Op == ir.OpConst && x.Args[1].Type == t && t != ir.I1 {
			m := ir.ConstBits(x.Args[1]) % bits
			if m+n < bits {
				rewrite(v, v.Op, 0, x.Args[0], kc(m+n))
				return true
			}
			if v.Op == ir.OpAShr {
				rewrite(v, v.Op, 0, x.Args[0], kc(bits-1))
				return true
			}
			v.BecomeConst(0)
			return true
		}
		if t != ir.I1 && x.Args != nil && len(x.Args) == 2 && isC(x.Args[1], n) && x.Args[1].Type == t {
			if v.Op == ir.OpShl && x.Op == ir.OpLShr {
				rewrite(v, ir.OpAnd, 0, x.Args[0], kc(allOnes(t)<<n))
				return true
			}
			if v.Op == ir.OpLShr && x.Op == ir.OpShl {
				rewrite(v, ir.OpAnd, 0, x.Args[0], kc(allOnes(t)>>n))
				return true
			}
		}
	case ir.OpNeg:
		if x.Op == ir.OpNeg {
			v.BecomeCopy(x.Args[0])
			return true
		}
		if x.Op == ir.OpSub {
			rewrite(v, ir.OpSub, 0, x.Args[1], x.Args[0])
			return true
		}
	case ir.OpNot:
		if x.Op == ir.OpNot {
			v.BecomeCopy(x.Args[0])
			return true
		}
		if t == ir.I1 && x.Op == ir.OpICmp {
			rewrite(v, ir.OpICmp, int64(ir.Pred(x.AuxInt).Inverted()), x.Args[0], x.Args[1])
			return true
		}
		if t == ir.I1 && x.Op == ir.OpFCmp {
			p := ir.Pred(x.AuxInt)
			var q ir.Pred = -1
			switch p {
			case ir.PredFUNO:
				q = ir.PredFORD
			case ir.PredFORD:
				q = ir.PredFUNO
			case ir.PredFEQ:
				q = ir.PredFNE
			case ir.PredFNE:
				q = ir.PredFEQ
			}
			if q >= 0 {
				rewrite(v, ir.OpFCmp, int64(q), x.Args[0], x.Args[1])
				return true
			}
		}
	case ir.OpICmp:
		return combineICmp(f, v)
	case ir.OpSelect:
		cond, a, b := v.Args[0], v.Args[1], v.Args[2]
		if cc, ok := cbits(cond); ok {
			if cc&1 != 0 {
				v.BecomeCopy(a)
			} else {
				v.BecomeCopy(b)
			}
			return true
		}
		if a == b {
			v.BecomeCopy(a)
			return true
		}
		if cond.Op == ir.OpNot {
			rewrite(v, ir.OpSelect, 0, cond.Args[0], b, a)
			return true
		}
		if t == ir.I1 {
			switch {
			case isC(a, 1) && isC(b, 0):
				v.BecomeCopy(cond)
				return true
			case isC(a, 0) && isC(b, 1):
				rewrite(v, ir.OpNot, 0, cond)
				return true
			}
		} else if t.IsInt() && cond.Type == ir.I1 {
			// a counter bump i += c ? 1 : 0 is a setcc, not a cmov of two
			// constants
			switch {
			case isC(a, 1) && isC(b, 0):
				rewrite(v, ir.OpZExt, 0, cond)
				return true
			case isC(a, 0) && isC(b, 1) && cond.Op == ir.OpICmp:
				nc := f.NewValue(ir.OpICmp, ir.I1, cond.Args[0], cond.Args[1])
				nc.Pos = cond.Pos
				nc.AuxInt = int64(ir.Pred(cond.AuxInt).Inverted())
				v.Block.InsertAt(v.Index(), nc)
				rewrite(v, ir.OpZExt, 0, nc)
				return true
			}
		}
		// select(c, x, y) where both arms are the same op with one differing
		// operand is left alone (would need speculation analysis)
	case ir.OpZExt, ir.OpSExt:
		if x.Type == t {
			v.BecomeCopy(x)
			return true
		}
		if x.Op == v.Op {
			rewrite(v, v.Op, 0, x.Args[0])
			return true
		}
		// sext of a widening zext is a zext (the value is non-negative)
		if v.Op == ir.OpSExt && x.Op == ir.OpZExt && (x.Type.Size() > x.Args[0].Type.Size() || x.Args[0].Type == ir.I1) {
			rewrite(v, ir.OpZExt, 0, x.Args[0])
			return true
		}
	case ir.OpTrunc:
		if x.Type == t {
			v.BecomeCopy(x)
			return true
		}
		// the high part of an or does not reach the truncated bits
		if x.Op == ir.OpOr {
			for k := 0; k < 2; k++ {
				if highOnly(x.Args[k], t.Bits()) {
					rewrite(v, ir.OpTrunc, 0, x.Args[1-k])
					return true
				}
			}
		}
		if highOnly(x, t.Bits()) && t != ir.I1 {
			v.BecomeConst(0)
			return true
		}
		if x.Op == ir.OpTrunc {
			rewrite(v, ir.OpTrunc, 0, x.Args[0])
			return true
		}
		if (x.Op == ir.OpZExt || x.Op == ir.OpSExt) && x.Args[0].Type != ir.I1 {
			src := x.Args[0]
			switch {
			case src.Type == t:
				v.BecomeCopy(src)
			case src.Type.Size() < t.Size():
				rewrite(v, x.Op, 0, src)
			default:
				rewrite(v, ir.OpTrunc, 0, src)
			}
			return true
		}
	case ir.OpBitcast:
		if x.Type == t {
			v.BecomeCopy(x)
			return true
		}
		if x.Op == ir.OpBitcast && x.Args[0].Type == t {
			v.BecomeCopy(x.Args[0])
			return true
		}
	case ir.OpPtrAdd:
		if isC(y, 0) {
			v.BecomeCopy(x)
			return true
		}
		if cy, ok := cbits(y); ok && x.Op == ir.OpPtrAdd {
			if cx, ok := cbits(x.Args[1]); ok {
				rewrite(v, ir.OpPtrAdd, 0, x.Args[0], f.ConstOfBits(ir.I64, cx+cy))
				return true
			}
		}
		// p + (a + c) -> (p + a) + c
		if y.Op == ir.OpAdd && y.Uses == 1 {
			if cy, ok := cbits(y.Args[1]); ok {
				inner := insertBefore(v, ir.OpPtrAdd, ir.Ptr, x, y.Args[0])
				rewrite(v, ir.OpPtrAdd, 0, inner, f.ConstOfBits(ir.I64, cy))
				return true
			}
		}
		// (p + c) + a -> (p + a) + c
		if x.Op == ir.OpPtrAdd && !isConst(y) && x.Uses == 1 {
			if cx, ok := cbits(x.Args[1]); ok {
				inner := insertBefore(v, ir.OpPtrAdd, ir.Ptr, x.Args[0], y)
				rewrite(v, ir.OpPtrAdd, 0, inner, f.ConstOfBits(ir.I64, cx))
				return true
			}
		}
	case ir.OpFAdd:
		if fy, ok := cbits(y); ok && fy == negZeroBits(t) {
			v.BecomeCopy(x)
			return true
		}
	case ir.OpFSub:
		if fy, ok := cbits(y); ok && fy == 0 {
			v.BecomeCopy(x)
			return true
		}
	case ir.OpFMul:
		if y.Op == ir.OpConst && y.ConstFloat() == 1 {
			v.BecomeCopy(x)
			return true
		}
		// x*2 is exactly x+x (also for infinities, NaNs and -0), and an
		// add needs no constant from memory
		if y.Op == ir.OpConst && y.ConstFloat() == 2 {
			rewrite(v, ir.OpFAdd, 0, x, x)
			return true
		}
	case ir.OpFDiv:
		if y.Op == ir.OpConst {
			d := y.ConstFloat()
			if d == 1 {
				v.BecomeCopy(x)
				return true
			}
			// division by a power of two is exact as multiplication
			if fr, e := math.Frexp(d); (fr == 0.5 || fr == -0.5) && e > -120 && e < 120 {
				rewrite(v, ir.OpFMul, 0, x, f.ConstFloat(t, 1/d))
				return true
			}
		}
	case ir.OpFNeg:
		if x.Op == ir.OpFNeg {
			v.BecomeCopy(x.Args[0])
			return true
		}
	case ir.OpLoad:
		if r := loadConstGlobal(c, f, v); r != nil {
			v.BecomeCopy(r)
			return true
		}
	}
	return false
}

func negZeroBits(t ir.Type) uint64 {
	if t == ir.F32 {
		return 0x80000000
	}
	return 1 << 63
}

func combineICmp(f *ir.Func, v *ir.Value) bool {
	p := ir.Pred(v.AuxInt)
	x, y := v.Args[0], v.Args[1]
	at := x.Type
	if isConst(x) && !isConst(y) {
		rewrite(v, ir.OpICmp, int64(p.Swapped()), y, x)
		return true
	}
	if x == y {
		switch p {
		case ir.PredEQ, ir.PredSLE, ir.PredSGE, ir.PredULE, ir.PredUGE:
			v.BecomeConst(1)
		default:
			v.BecomeConst(0)
		}
		return true
	}
	cy, ok := cbits(y)
	if !ok {
		// zext/sext on both sides from the same type
		if (x.Op == ir.OpZExt || x.Op == ir.OpSExt) && x.Op == y.Op && x.Args[0].Type == y.Args[0].Type && x.Args[0].Type != ir.I1 {
			q := p
			if x.Op == ir.OpZExt {
				switch p {
				case ir.PredSLT:
					q = ir.PredULT
				case ir.PredSLE:
					q = ir.PredULE
				case ir.PredSGT:
					q = ir.PredUGT
				case ir.PredSGE:
					q = ir.PredUGE
				}
			}
			rewrite(v, ir.OpICmp, int64(q), x.Args[0], y.Args[0])
			return true
		}
		if (p == ir.PredEQ || p == ir.PredNE) && x.Op == ir.OpSub {
			// handled via (a-b)==0 below only for constants
		}
		return false
	}
	maxU := ir.MaxUnsigned(at)
	maxS := uint64(ir.MaxSigned(at))
	minS := ir.Mask(at, uint64(ir.MinSigned(at)))
	setB := func(b bool) bool {
		if b {
			v.BecomeConst(1)
		} else {
			v.BecomeConst(0)
		}
		return true
	}
	if at == ir.I1 {
		switch {
		case p == ir.PredEQ && cy == 1 || p == ir.PredNE && cy == 0:
			v.BecomeCopy(x)
			return true
		case p == ir.PredEQ && cy == 0 || p == ir.PredNE && cy == 1:
			rewrite(v, ir.OpNot, 0, x)
			return true
		}
		return false
	}
	switch p {
	case ir.PredULT:
		if cy == 0 {
			return setB(false)
		}
		if cy == 1 {
			rewrite(v, ir.OpICmp, int64(ir.PredEQ), x, f.ConstOfBits(at, 0))
			return true
		}
	case ir.PredUGE:
		if cy == 0 {
			return setB(true)
		}
		if cy == 1 {
			rewrite(v, ir.OpICmp, int64(ir.PredNE), x, f.ConstOfBits(at, 0))
			return true
		}
		rewrite(v, ir.OpICmp, int64(ir.PredUGT), x, f.ConstOfBits(at, cy-1))
		return true
	case ir.PredULE:
		if cy == maxU {
			return setB(true)
		}
		if cy == 0 {
			rewrite(v, ir.OpICmp, int64(ir.PredEQ), x, y)
			return true
		}
		rewrite(v, ir.OpICmp, int64(ir.PredULT), x, f.ConstOfBits(at, cy+1))
		return true
	case ir.PredUGT:
		if cy == maxU {
			return setB(false)
		}
		if cy == 0 {
			rewrite(v, ir.OpICmp, int64(ir.PredNE), x, y)
			return true
		}
	case ir.PredSLT:
		if cy == minS {
			return setB(false)
		}
	case ir.PredSGE:
		if cy == minS {
			return setB(true)
		}
		rewrite(v, ir.OpICmp, int64(ir.PredSGT), x, f.ConstOfBits(at, cy-1))
		return true
	case ir.PredSGT:
		if cy == maxS {
			return setB(false)
		}
	case ir.PredSLE:
		if cy == maxS {
			return setB(true)
		}
		rewrite(v, ir.OpICmp, int64(ir.PredSLT), x, f.ConstOfBits(at, cy+1))
		return true
	case ir.PredEQ, ir.PredNE:
		switch x.Op {
		case ir.OpAdd:
			if c1, ok := cbits(x.Args[1]); ok {
				rewrite(v, ir.OpICmp, int64(p), x.Args[0], f.ConstOfBits(at, ir.Mask(at, cy-c1)))
				return true
			}
		case ir.OpXor:
			if c1, ok := cbits(x.Args[1]); ok {
				rewrite(v, ir.OpICmp, int64(p), x.Args[0], f.ConstOfBits(at, cy^c1))
				return true
			}
		case ir.OpSub:
			if cy == 0 {
				rewrite(v, ir.OpICmp, int64(p), x.Args[0], x.Args[1])
				return true
			}
		case ir.OpZExt, ir.OpSExt:
			src := x.Args[0]
			if src.Type == ir.I1 && x.Op == ir.OpSExt {
				break
			}
			var back uint64
			if x.Op == ir.OpZExt {
				back = ir.Mask(src.Type, cy)
				if back != cy {
					return setB(p == ir.PredNE)
				}
			} else {
				back = ir.Mask(src.Type, cy)
				if ir.Mask(at, uint64(ir.Signed(src.Type, back))) != cy {
					return setB(p == ir.PredNE)
				}
			}
			rewrite(v, ir.OpICmp, int64(p), src, f.ConstOfBits(src.Type, back))
			return true
		}
	}
	return false
}

// loadConstGlobal folds a load from a read-only global at a constant offset.
func loadConstGlobal(c *Ctx, f *ir.Func, v *ir.Value) *ir.Value {
	if c == nil || c.M == nil {
		return nil
	}
	base, off, ok := ptrBaseOff(v.Args[0])
	if !ok || base.Op != ir.OpGlobalAddr {
		return nil
	}
	g := c.M.Global(base.Sym)
	if g == nil || !g.ReadOnly || g.Linkage == ir.LinkImport {
		return nil
	}
	n := v.Type.Size()
	size := g.Size
	if int64(len(g.Data)) > size {
		size = int64(len(g.Data))
	}
	if off < 0 || off+n > size {
		return nil
	}
	for _, r := range g.Relocs {
		if r.Off < off+n && off < r.Off+8 {
			if r.Off == off && n == 8 && v.Type == ir.Ptr {
				var a *ir.Value
				if c.Func(r.Sym) != nil {
					a = f.NewValue(ir.OpFuncAddr, ir.Ptr)
				} else if c.M.Global(r.Sym) != nil {
					a = f.NewValue(ir.OpGlobalAddr, ir.Ptr)
				} else {
					return nil
				}
				a.Sym = r.Sym
				e := f.Entry()
				e.InsertAt(e.NumPhis(), a)
				if r.Addend != 0 {
					k := f.ConstInt(ir.I64, r.Addend)
					return insertBefore(v, ir.OpPtrAdd, ir.Ptr, a, k)
				}
				return a
			}
			return nil
		}
	}
	var x uint64
	for i := int64(0); i < n; i++ {
		var by byte
		if off+i < int64(len(g.Data)) {
			by = g.Data[off+i]
		}
		x |= uint64(by) << (8 * i)
	}
	if v.Type == ir.I1 && x > 1 {
		return nil
	}
	return f.ConstOfBits(v.Type, x)
}

// highOnly reports whether all set bits of v lie at or above bit k
// (v = Shl(_, c) with c >= k).
func highOnly(v *ir.Value, k int) bool {
	if v.Op == ir.OpShl && isConst(v.Args[1]) && v.Type != ir.I1 {
		c := int(ir.ConstBits(v.Args[1]) % uint64(v.Type.Bits()))
		return c >= k
	}
	return false
}

// lowOnly reports whether all set bits of v lie below bit k
// (v = ZExt(x) with x at most k bits wide).
func lowOnly(v *ir.Value, k int) bool {
	if v.Op == ir.OpZExt {
		return v.Args[0].Type.IntBits() <= k
	}
	if v.Op == ir.OpAnd && isConst(v.Args[1]) {
		m := ir.ConstBits(v.Args[1])
		return k >= 64 || m>>uint(k) == 0
	}
	return false
}
