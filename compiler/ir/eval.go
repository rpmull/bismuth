package ir

import (
	"math"
	"math/bits"
)

// This file defines the exact scalar semantics of pure ops on a canonical
// bit representation. It is shared by the interpreter and by the optimizer's
// constant folder so the two can never disagree.
//
// Canonical bits:
//   - integers (I1..I64) are zero-extended from their width (I1 is 0 or 1);
//   - Ptr is the full 64-bit address;
//   - F64 is its IEEE bit pattern, F32 its 32-bit IEEE pattern in the low bits.
//
// The signed value of an integer is NormInt applied to its bits, so I1 is
// 0/1 in signed contexts too (SExt from I1 yields 0 or 1).

// Mask truncates x to the width of t (canonical bits).
func Mask(t Type, x uint64) uint64 {
	switch t {
	case I1:
		return x & 1
	case I8:
		return x & 0xff
	case I16:
		return x & 0xffff
	case I32, F32:
		return x & 0xffffffff
	}
	return x
}

// Signed returns the signed interpretation of canonical bits of type t.
func Signed(t Type, x uint64) int64 { return NormInt(t, int64(x)) }

// IntBits is the number of value bits of an integer type (1 for I1).
func (t Type) IntBits() int {
	if t == I1 {
		return 1
	}
	return t.Bits()
}

// ConstBits returns the canonical bits of a constant value.
func ConstBits(v *Value) uint64 {
	switch v.Type {
	case F64:
		return math.Float64bits(v.AuxFloat)
	case F32:
		return uint64(math.Float32bits(float32(v.AuxFloat)))
	}
	return Mask(v.Type, uint64(v.AuxInt))
}

// SetConstBits makes v (an OpConst of type v.Type) hold the canonical bits x.
// Integers are stored sign-extended (NormInt form) in AuxInt.
func SetConstBits(v *Value, x uint64) {
	v.AuxInt, v.AuxFloat = 0, 0
	switch v.Type {
	case F64:
		v.AuxFloat = math.Float64frombits(x)
	case F32:
		v.AuxFloat = float64(math.Float32frombits(uint32(x)))
	default:
		v.AuxInt = NormInt(v.Type, int64(x))
	}
}

func fbits(t Type, f float64) uint64 {
	if t == F32 {
		return uint64(math.Float32bits(float32(f)))
	}
	return math.Float64bits(f)
}

func ffrom(t Type, x uint64) float64 {
	if t == F32 {
		return float64(math.Float32frombits(uint32(x)))
	}
	return math.Float64frombits(x)
}

// IsPure reports whether op computes its result only from its operands
// (no memory access, no side effects). Division is pure but may trap.
func (o Op) IsPure() bool {
	switch o {
	case OpConst, OpParam, OpGlobalAddr, OpFuncAddr, OpUndef,
		OpAdd, OpSub, OpMul, OpSDiv, OpUDiv, OpSRem, OpURem, OpAnd, OpOr, OpXor,
		OpShl, OpLShr, OpAShr, OpNeg, OpNot,
		OpFAdd, OpFSub, OpFMul, OpFDiv, OpFNeg, OpFSqrt, OpFAbs, OpFMin, OpFMax,
		OpICmp, OpFCmp, OpSExt, OpZExt, OpTrunc, OpSIToFP, OpUIToFP, OpFPToSI, OpFPToUI,
		OpFPExt, OpFPTrunc, OpBitcast, OpSelect, OpPtrAdd, OpCopy:
		return true
	}
	return false
}

// CanTrap reports whether a pure op can have undefined behaviour for some
// operands (and therefore must not be speculated unless the operands are
// known to be safe).
func (o Op) CanTrap() bool {
	switch o {
	case OpSDiv, OpUDiv, OpSRem, OpURem, OpFPToSI, OpFPToUI:
		return true
	}
	return false
}

// Fold evaluates a pure computational op on canonical operand bits.
// t is the result type, at the type of Args[0], aux the AuxInt (predicate).
// ok is false when the result is undefined (division by zero, signed
// overflow in division, out-of-range float->int conversion) or the op is
// not a foldable computation.
func Fold(op Op, t, at Type, aux int64, a []uint64) (r uint64, ok bool) {
	switch op {
	case OpAdd:
		return Mask(t, a[0]+a[1]), true
	case OpSub:
		return Mask(t, a[0]-a[1]), true
	case OpMul:
		return Mask(t, a[0]*a[1]), true
	case OpAnd:
		return a[0] & a[1], true
	case OpOr:
		return a[0] | a[1], true
	case OpXor:
		return a[0] ^ a[1], true
	case OpUDiv, OpURem:
		if a[1] == 0 {
			return 0, false
		}
		if op == OpUDiv {
			return a[0] / a[1], true
		}
		return a[0] % a[1], true
	case OpSDiv, OpSRem:
		x, y := Signed(t, a[0]), Signed(t, a[1])
		if y == 0 {
			return 0, false
		}
		if t != I1 && y == -1 && x == minSigned(t) {
			return 0, false
		}
		if op == OpSDiv {
			return Mask(t, uint64(x/y)), true
		}
		return Mask(t, uint64(x%y)), true
	case OpShl, OpLShr, OpAShr:
		n := a[1] % uint64(t.Bits())
		switch op {
		case OpShl:
			return Mask(t, a[0]<<n), true
		case OpLShr:
			return a[0] >> n, true
		default:
			return Mask(t, uint64(Signed(t, a[0])>>n)), true
		}
	case OpNeg:
		return Mask(t, -a[0]), true
	case OpNot:
		return Mask(t, ^a[0]), true

	case OpFAdd, OpFSub, OpFMul, OpFDiv, OpFMin, OpFMax:
		if t == F32 {
			x, y := math.Float32frombits(uint32(a[0])), math.Float32frombits(uint32(a[1]))
			var z float32
			switch op {
			case OpFAdd:
				z = x + y
			case OpFSub:
				z = x - y
			case OpFMul:
				z = x * y
			case OpFDiv:
				z = x / y
			case OpFMin:
				z = float32(fmin(float64(x), float64(y)))
			case OpFMax:
				z = float32(fmax(float64(x), float64(y)))
			}
			return uint64(math.Float32bits(z)), true
		}
		x, y := math.Float64frombits(a[0]), math.Float64frombits(a[1])
		var z float64
		switch op {
		case OpFAdd:
			z = x + y
		case OpFSub:
			z = x - y
		case OpFMul:
			z = x * y
		case OpFDiv:
			z = x / y
		case OpFMin:
			z = fmin(x, y)
		case OpFMax:
			z = fmax(x, y)
		}
		return math.Float64bits(z), true
	case OpFNeg:
		if t == F32 {
			return a[0] ^ 0x80000000, true
		}
		return a[0] ^ (1 << 63), true
	case OpFAbs:
		if t == F32 {
			return a[0] &^ 0x80000000, true
		}
		return a[0] &^ (1 << 63), true
	case OpFSqrt:
		if t == F32 {
			return uint64(math.Float32bits(float32(math.Sqrt(float64(math.Float32frombits(uint32(a[0]))))))), true
		}
		return math.Float64bits(math.Sqrt(math.Float64frombits(a[0]))), true

	case OpICmp:
		return b2u(ICmpBits(Pred(aux), at, a[0], a[1])), true
	case OpFCmp:
		return b2u(fcmp(Pred(aux), ffrom(at, a[0]), ffrom(at, a[1]))), true

	case OpSExt:
		return Mask(t, uint64(Signed(at, a[0]))), true
	case OpZExt:
		return Mask(t, a[0]), true
	case OpTrunc:
		return Mask(t, a[0]), true
	case OpBitcast:
		return Mask(t, a[0]), true
	case OpSIToFP:
		return fbits(t, float64(Signed(at, a[0]))), true
	case OpUIToFP:
		if t == F32 {
			return uint64(math.Float32bits(float32(a[0]))), true
		}
		return math.Float64bits(float64(a[0])), true
	case OpFPToSI:
		f := math.Trunc(ffrom(at, a[0]))
		lo, hi := float64(minSigned(t)), -float64(minSigned(t)) // [lo, hi)
		if t == I1 {
			lo, hi = 0, 2
		}
		if math.IsNaN(f) || f < lo || f >= hi {
			return 0, false
		}
		return Mask(t, uint64(int64(f))), true
	case OpFPToUI:
		f := math.Trunc(ffrom(at, a[0]))
		hi := math.Ldexp(1, t.IntBits())
		if math.IsNaN(f) || f < 0 || f >= hi {
			return 0, false
		}
		if f >= 1<<63 {
			return uint64(f-(1<<63)) + 1<<63, true
		}
		return uint64(f), true
	case OpFPExt:
		return math.Float64bits(float64(math.Float32frombits(uint32(a[0])))), true
	case OpFPTrunc:
		return uint64(math.Float32bits(float32(math.Float64frombits(a[0])))), true
	case OpSelect:
		if a[0]&1 != 0 {
			return a[1], true
		}
		return a[2], true
	case OpPtrAdd:
		return a[0] + a[1], true
	case OpCopy:
		return a[0], true
	}
	return 0, false
}

func b2u(b bool) uint64 {
	if b {
		return 1
	}
	return 0
}

func minSigned(t Type) int64 {
	if t == I1 {
		return 0
	}
	return -1 << (t.Bits() - 1)
}

// MaxSigned / MinSigned return the signed range of an integer type.
func MaxSigned(t Type) int64 {
	if t == I1 {
		return 1
	}
	return int64(^uint64(0) >> (65 - t.Bits()))
}
func MinSigned(t Type) int64 { return minSigned(t) }

// MaxUnsigned returns the largest canonical value of an integer type.
func MaxUnsigned(t Type) uint64 { return Mask(t, ^uint64(0)) }

// ICmpBits evaluates an integer predicate on canonical bits of type t.
func ICmpBits(p Pred, t Type, x, y uint64) bool {
	sx, sy := Signed(t, x), Signed(t, y)
	switch p {
	case PredEQ:
		return x == y
	case PredNE:
		return x != y
	case PredSLT:
		return sx < sy
	case PredSLE:
		return sx <= sy
	case PredSGT:
		return sx > sy
	case PredSGE:
		return sx >= sy
	case PredULT:
		return x < y
	case PredULE:
		return x <= y
	case PredUGT:
		return x > y
	case PredUGE:
		return x >= y
	}
	return false
}

func fcmp(p Pred, x, y float64) bool {
	nan := math.IsNaN(x) || math.IsNaN(y)
	switch p {
	case PredFEQ, PredEQ:
		return !nan && x == y
	case PredFNE, PredNE:
		return nan || x != y
	case PredFLT, PredSLT, PredULT:
		return !nan && x < y
	case PredFLE, PredSLE, PredULE:
		return !nan && x <= y
	case PredFGT, PredSGT, PredUGT:
		return !nan && x > y
	case PredFGE, PredSGE, PredUGE:
		return !nan && x >= y
	case PredFUNO:
		return nan
	case PredFORD:
		return !nan
	}
	return false
}

func fmin(x, y float64) float64 {
	if math.IsNaN(x) {
		return y
	}
	if math.IsNaN(y) {
		return x
	}
	if x < y {
		return x
	}
	return y
}

func fmax(x, y float64) float64 {
	if math.IsNaN(x) {
		return y
	}
	if math.IsNaN(y) {
		return x
	}
	if x > y {
		return x
	}
	return y
}

// IsPow2 reports whether x is a power of two and returns its log2.
func IsPow2(x uint64) (int, bool) {
	if x == 0 || x&(x-1) != 0 {
		return 0, false
	}
	return bits.TrailingZeros64(x), true
}
