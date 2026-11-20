package backend

import (
	"fmt"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// TestShiftOperands checks x op (y shift k) and (y shift k) op x, which
// AArch64 folds into shifted register operands, pointer adds of a shifted
// index computed as values, and multiply-adds, against ir.Fold.
func TestShiftOperands(t *testing.T) {
	o := newOpTester()
	shifts := []ir.Op{ir.OpShl, ir.OpLShr, ir.OpAShr}
	ops := []ir.Op{ir.OpAdd, ir.OpSub, ir.OpAnd, ir.OpOr, ir.OpXor}
	for _, ty := range intTypes {
		vec := intVectors(ty)
		nb := int64(ty.Bits())
		for _, sh := range shifts {
			for _, k := range []int64{0, 1, 3, nb - 1, nb + 2} {
				kb := ir.Mask(ty, uint64(k))
				for _, opc := range ops {
					for _, swap := range []bool{false, true} {
						if swap && opc == ir.OpSub {
							continue
						}
						ty, sh, opc, swap := ty, sh, opc, swap
						name := fmt.Sprintf("%s_%s_%s_%d_%v", opc, sh, ty, k, swap)
						sig := o.fn(name, []ir.Type{ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
							s := op(b, sh, ty, p[1], constBits(b, ty, kb))
							if swap {
								return b, op(b, opc, ty, s, p[0])
							}
							return b, op(b, opc, ty, p[0], s)
						})
						for i, x := range vec {
							for j, y := range vec {
								if (i+j)%5 != 0 {
									continue
								}
								s, _ := ir.Fold(sh, ty, ty, 0, []uint64{y, kb})
								want, _ := ir.Fold(opc, ty, ty, 0, []uint64{x, s})
								o.add(name, sig, []uint64{x, y}, want, "")
							}
						}
					}
				}
			}
		}
	}
	// x + y*z, y*z + x and x - y*z (madd / msub on AArch64)
	for _, ty := range intTypes {
		vec := intVectors(ty)
		for _, form := range []string{"add", "addswap", "sub"} {
			ty, form := ty, form
			name := fmt.Sprintf("madd_%s_%s", form, ty)
			sig := o.fn(name, []ir.Type{ty, ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
				m := op(b, ir.OpMul, ty, p[1], p[2])
				switch form {
				case "add":
					return b, op(b, ir.OpAdd, ty, p[0], m)
				case "addswap":
					return b, op(b, ir.OpAdd, ty, m, p[0])
				}
				return b, op(b, ir.OpSub, ty, p[0], m)
			})
			for i, x := range vec {
				for j, y := range vec {
					z := vec[(i*7+j*3)%len(vec)]
					m, _ := ir.Fold(ir.OpMul, ty, ty, 0, []uint64{y, z})
					opc := ir.OpAdd
					if form == "sub" {
						opc = ir.OpSub
					}
					want, _ := ir.Fold(opc, ty, ty, 0, []uint64{x, m})
					o.add(name, sig, []uint64{x, y, z}, want, "")
				}
			}
		}
	}
	// p + (i << k) as a value (not folded into a load's address)
	for _, k := range []int64{1, 3, 4, 12} {
		k := k
		name := fmt.Sprintf("ptradd_shl_%d", k)
		sig := o.fn(name, []ir.Type{ir.I64, ir.I64}, ir.I64, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
			base := op(b, ir.OpBitcast, ir.Ptr, p[0])
			q := op(b, ir.OpPtrAdd, ir.Ptr, base, op(b, ir.OpShl, ir.I64, p[1], ci(b, ir.I64, k)))
			return b, op(b, ir.OpBitcast, ir.I64, q)
		})
		for _, x := range []uint64{0, 0x1000, 0x7fff0000} {
			for _, i := range []uint64{0, 1, 7, 1 << 20, uint64(1<<64 - 3)} {
				o.add(name, sig, []uint64{x, i}, x+i<<k, "")
			}
		}
	}
	o.run(t)
}

// TestRotates checks x<<k | x>>(n-k), which x86-64 selects as one ror, in
// both operand orders, and the near misses that must stay two shifts: a
// count that doesn't add up to the width, two different sources, and a
// shift that has another user.
func TestRotates(t *testing.T) {
	o := newOpTester()
	for _, ty := range intTypes {
		vec := intVectors(ty)
		nb := int64(ty.Bits())
		for _, k := range []int64{1, 7, nb / 2, nb - 1} {
			for _, form := range []string{"rot", "rotswap", "miss", "twox", "shared"} {
				ty, k, form := ty, k, form
				rk := nb - k
				if form == "miss" {
					rk--
				}
				shl := func(b *ir.Block, x *ir.Value) *ir.Value { return op(b, ir.OpShl, ty, x, ci(b, ty, k)) }
				shr := func(b *ir.Block, x *ir.Value) *ir.Value { return op(b, ir.OpLShr, ty, x, ci(b, ty, rk)) }
				name := fmt.Sprintf("%s_%s_%d", form, ty, k)
				sig := o.fn(name, []ir.Type{ty, ty}, ty, func(f *ir.Func, b *ir.Block, p []*ir.Value) (*ir.Block, *ir.Value) {
					switch form {
					case "rotswap":
						return b, op(b, ir.OpOr, ty, shr(b, p[0]), shl(b, p[0]))
					case "twox":
						return b, op(b, ir.OpOr, ty, shl(b, p[0]), shr(b, p[1]))
					case "shared":
						s := shl(b, p[0])
						return b, op(b, ir.OpAdd, ty, op(b, ir.OpOr, ty, s, shr(b, p[0])), s)
					}
					return b, op(b, ir.OpOr, ty, shl(b, p[0]), shr(b, p[0]))
				})
				for i, x := range vec {
					for j, y := range vec {
						if (i+j)%7 != 0 {
							continue
						}
						src := x
						if form == "twox" {
							src = y
						}
						l, _ := ir.Fold(ir.OpShl, ty, ty, 0, []uint64{x, ir.Mask(ty, uint64(k))})
						r, _ := ir.Fold(ir.OpLShr, ty, ty, 0, []uint64{src, ir.Mask(ty, uint64(rk))})
						want, _ := ir.Fold(ir.OpOr, ty, ty, 0, []uint64{l, r})
						if form == "shared" {
							want, _ = ir.Fold(ir.OpAdd, ty, ty, 0, []uint64{want, l})
						}
						o.add(name, sig, []uint64{x, y}, want, "")
					}
				}
			}
		}
	}
	o.run(t)
}
