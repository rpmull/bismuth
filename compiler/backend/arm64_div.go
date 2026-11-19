package backend

import (
	"math"
	"math/bits"

	"git.philab.io/ryan/bismuth/compiler/arm64"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Division and remainder by constants on AArch64, without sdiv/udiv
// (which take up to 20 cycles on cores like the Cortex-A72): shifts for
// powers of two, else a multiply by a magic number (Granlund and
// Montgomery; Hacker's Delight 10-1 and 10-10). 8- and 16-bit values are
// divided as 32-bit ones, extended first, as a64Div does.

func (fb *fnBuilder) a64ALUImm(sub, sz uint8, d, a vreg, x int64) {
	fb.emit(&inst{op: maALU, sub: sub, sz: sz, a: regOp(d), b: regOp(a), c: immOp(x)})
}

func (fb *fnBuilder) a64ALUReg(sub, sz uint8, d, a, b vreg) *inst {
	return fb.emit(&inst{op: maALU, sub: sub, sz: sz, a: regOp(d), b: regOp(a), c: regOp(b)})
}

// a64DivConst lowers v (an SDiv, UDiv, SRem or URem by the constant c)
// into d where that pays; it reports false to leave v to a64Div.
func (fb *fnBuilder) a64DivConst(v *ir.Value, d vreg, c int64) bool {
	t := v.Type
	signed := v.Op == ir.OpSDiv || v.Op == ir.OpSRem
	rem := v.Op == ir.OpSRem || v.Op == ir.OpURem
	sz := a64sz(t)
	nb := int(sz) * 8
	if !signed {
		uc := ir.Mask(t, uint64(c))
		if uc <= 1 {
			return false
		}
		x := fb.a64Extend(v.Args[0], false)
		if k, ok := ir.IsPow2(uc); ok {
			if rem {
				fb.a64ALUImm(a64And, sz, d, x, int64(uc-1))
			} else {
				fb.a64ALUImm(a64Lsr, sz, d, x, int64(k))
			}
			return true
		}
		q := fb.a64UDivMagic(x, uc, sz)
		if rem {
			fb.a64MulSub(d, q, int64(uc), x, sz)
		} else {
			fb.copy(d, q)
		}
		return true
	}
	sc := ir.NormInt(t, c)
	if sc == 0 || sc == 1 || sc == -1 || sc == math.MinInt64 || (nb == 32 && sc == math.MinInt32) {
		return false
	}
	x := fb.a64Extend(v.Args[0], true)
	abs := sc
	if abs < 0 {
		abs = -abs
	}
	if k, ok := ir.IsPow2(uint64(abs)); ok {
		// biased = x + ((x >> (nb-1)) >>> (nb-k)); q = biased >> k
		sign := fb.mf.newVreg(clsGPR)
		fb.a64ALUImm(a64Asr, sz, sign, x, int64(nb-1))
		biased := fb.mf.newVreg(clsGPR)
		a64ShiftedOp(fb.a64ALUReg(a64Add, sz, biased, x, sign), arm64.LSR, int64(nb-k))
		if rem {
			// r = x - (biased & -2^k)
			mask := uint64(math.MaxUint64) << k
			if sz == 4 {
				mask &= 0xffffffff
			}
			m := fb.mf.newVreg(clsGPR)
			fb.a64ALUImm(a64And, sz, m, biased, int64(mask))
			fb.a64ALUReg(a64Sub, sz, d, x, m)
			return true
		}
		if sc > 0 {
			fb.a64ALUImm(a64Asr, sz, d, biased, int64(k))
			return true
		}
		q := fb.mf.newVreg(clsGPR)
		fb.a64ALUImm(a64Asr, sz, q, biased, int64(k))
		fb.emit(&inst{op: maUnary, sub: a64Neg, sz: sz, a: regOp(d), b: regOp(q)})
		return true
	}
	m, s := signedMagic(sc, nb)
	mr := fb.mf.newVreg(clsGPR)
	fb.emit(&inst{op: maMovImm, sz: 8, a: regOp(mr), imm: m})
	q := fb.mf.newVreg(clsGPR)
	if nb == 32 {
		// the high half of the 64-bit product of sign-extended x and m
		xs := fb.mf.newVreg(clsGPR)
		fb.a64ExtTo(xs, x, 8, 32, true)
		p := fb.mf.newVreg(clsGPR)
		fb.a64ALUReg(a64Mul, 8, p, xs, mr)
		fb.a64ALUImm(a64Asr, 8, q, p, 32)
	} else {
		fb.emit(&inst{op: maMulh, sub: 1, sz: 8, a: regOp(q), b: regOp(x), c: regOp(mr)})
	}
	if sc > 0 && m < 0 {
		q2 := fb.mf.newVreg(clsGPR)
		fb.a64ALUReg(a64Add, sz, q2, q, x)
		q = q2
	} else if sc < 0 && m > 0 {
		q2 := fb.mf.newVreg(clsGPR)
		fb.a64ALUReg(a64Sub, sz, q2, q, x)
		q = q2
	}
	if s > 0 {
		q2 := fb.mf.newVreg(clsGPR)
		fb.a64ALUImm(a64Asr, sz, q2, q, int64(s))
		q = q2
	}
	// round towards zero: add one when the quotient is negative
	if rem {
		q2 := fb.mf.newVreg(clsGPR)
		a64ShiftedOp(fb.a64ALUReg(a64Add, sz, q2, q, q), arm64.LSR, int64(nb-1))
		fb.a64MulSub(d, q2, sc, x, sz)
		return true
	}
	a64ShiftedOp(fb.a64ALUReg(a64Add, sz, d, q, q), arm64.LSR, int64(nb-1))
	return true
}

// t64 is the IR integer type of an AArch64 operation size.
func t64(sz uint8) ir.Type {
	if sz == 8 {
		return ir.I64
	}
	return ir.I32
}

// a64MulSub emits d = x - q*c.
func (fb *fnBuilder) a64MulSub(d, q vreg, c int64, x vreg, sz uint8) {
	cr := fb.mf.newVreg(clsGPR)
	fb.a64MovImm(cr, t64(sz), c)
	fb.emit(&inst{op: maMadd, sub: 1, sz: sz, a: regOp(d), b: regOp(q), c: regOp(cr), d: regOp(x)})
}

// a64UDivMagic returns floor(x / c) for an unsigned x of sz bytes and c
// > 1 not a power of two. A 32-bit x is zero-extended to 64 bits first
// (registers leave the bits above a value's width unspecified).
func (fb *fnBuilder) a64UDivMagic(x vreg, c uint64, sz uint8) vreg {
	nb := uint(sz) * 8
	l := uint(bits.Len64(c - 1)) // 2^(l-1) < c < 2^l
	xw := x
	if sz == 4 {
		xw = fb.mf.newVreg(clsGPR)
		fb.a64ExtTo(xw, x, 8, 32, false)
	}
	// m = ceil(2^(nb+s) / c) < 2^nb with m*c - 2^(nb+s) <= 2^s gives
	// floor(x/c) = (x*m) >> (nb+s) for every x < 2^nb.
	for s := uint(0); s < l; s++ {
		var q, r uint64
		if nb == 64 {
			q, r = bits.Div64(1<<s, 0, c)
		} else {
			q, r = (uint64(1)<<(32+s))/c, (uint64(1)<<(32+s))%c
		}
		if r == 0 || q == math.MaxUint64 || (nb == 32 && q+1 >= 1<<32) || c-r > 1<<s {
			continue
		}
		mr := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: maMovImm, sz: 8, a: regOp(mr), imm: int64(q + 1)})
		hi := fb.mf.newVreg(clsGPR)
		if nb == 64 {
			fb.emit(&inst{op: maMulh, sz: 8, a: regOp(hi), b: regOp(xw), c: regOp(mr)})
			if s == 0 {
				return hi
			}
			out := fb.mf.newVreg(clsGPR)
			fb.a64ALUImm(a64Lsr, 8, out, hi, int64(s))
			return out
		}
		fb.a64ALUReg(a64Mul, 8, hi, xw, mr)
		out := fb.mf.newVreg(clsGPR)
		fb.a64ALUImm(a64Lsr, 8, out, hi, int64(32+s))
		return out
	}
	// m = 2^nb + mlo needs nb+1 bits: t1 = mulhi(x, mlo),
	// q = (t1 + ((x - t1) >> 1)) >> (l-1).
	h := (uint64(1) << l) - c
	var mlo uint64
	if nb == 64 {
		q, _ := bits.Div64(h, 0, c)
		mlo = q + 1
	} else {
		mlo = ((h<<32)/c + 1) & 0xffffffff
	}
	mr := fb.mf.newVreg(clsGPR)
	fb.emit(&inst{op: maMovImm, sz: 8, a: regOp(mr), imm: int64(mlo)})
	t1 := fb.mf.newVreg(clsGPR)
	if nb == 64 {
		fb.emit(&inst{op: maMulh, sz: 8, a: regOp(t1), b: regOp(xw), c: regOp(mr)})
	} else {
		p := fb.mf.newVreg(clsGPR)
		fb.a64ALUReg(a64Mul, 8, p, xw, mr)
		fb.a64ALUImm(a64Lsr, 8, t1, p, 32)
	}
	diff := fb.mf.newVreg(clsGPR)
	fb.a64ALUReg(a64Sub, uint8(nb/8), diff, xw, t1)
	sum := fb.mf.newVreg(clsGPR)
	a64ShiftedOp(fb.a64ALUReg(a64Add, uint8(nb/8), sum, t1, diff), arm64.LSR, 1)
	out := fb.mf.newVreg(clsGPR)
	fb.a64ALUImm(a64Lsr, uint8(nb/8), out, sum, int64(l-1))
	return out
}
