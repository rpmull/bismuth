package arm64

import (
	"fmt"
	"math"
	"math/bits"
)

// Every function here returns one A64 instruction word. Size arguments
// (sz) are in bytes: 4 selects the 32-bit (W) form, 8 the 64-bit (X) form.
// Operands that do not fit an encoding panic; callers check with the Can*
// helpers first.

func sf(sz int) uint32 {
	switch sz {
	case 4:
		return 0
	case 8:
		return 1 << 31
	}
	panic(fmt.Sprintf("arm64: bad operand size %d", sz))
}

// noSP panics if r is SP (a position that encodes the zero register).
func noSP(r Reg) uint32 {
	if r == SP {
		panic("arm64: sp is not valid here")
	}
	return r.enc()
}

// noZR panics if r is the zero register (a position that encodes SP).
func noZR(r Reg) uint32 {
	if r == ZR {
		panic("arm64: zero register is not valid here")
	}
	return r.enc()
}

// Num returns the 5-bit register number of r (31 for ZR and SP), for the
// load/store encoders that take integer or vector transfer registers.
func (r Reg) Num() uint32 { return r.enc() }

// Num returns the 5-bit register number of v.
func (v VReg) Num() uint32 { return v.enc() }

// ---------------------------------------------------------------------------
// Arithmetic

// AddSubOp selects ADD, ADDS, SUB or SUBS.
type AddSubOp uint8

const (
	ADD AddSubOp = iota
	ADDS
	SUB
	SUBS
)

func (op AddSubOp) bits() uint32    { return uint32(op) << 29 }
func (op AddSubOp) setsFlags() bool { return op == ADDS || op == SUBS }

// CanAddImm reports whether x is an ADD/SUB immediate (12 bits, optionally
// shifted left by 12).
func CanAddImm(x int64) bool {
	return x >= 0 && (x < 1<<12 || x&0xfff == 0 && x < 1<<24)
}

// AddImm encodes ADD/ADDS/SUB/SUBS rd, rn, #imm. rn may be SP; rd may be SP
// for ADD and SUB.
func AddImm(op AddSubOp, sz int, rd, rn Reg, imm int64) uint32 {
	if !CanAddImm(imm) {
		panic(fmt.Sprintf("arm64: add/sub immediate %d out of range", imm))
	}
	var sh uint32
	if imm >= 1<<12 {
		sh, imm = 1<<22, imm>>12
	}
	var d uint32
	if op.setsFlags() {
		d = noSP(rd)
	} else {
		d = noZR(rd)
	}
	return sf(sz) | op.bits() | 0x11000000 | sh | uint32(imm)<<10 | noZR(rn)<<5 | d
}

// AddReg encodes ADD/ADDS/SUB/SUBS rd, rn, rm{, shift #amt}.
func AddReg(op AddSubOp, sz int, rd, rn, rm Reg, s Shift, amt uint) uint32 {
	if s == ROR || int(amt) >= sz*8 {
		panic("arm64: bad add/sub shift")
	}
	return sf(sz) | op.bits() | 0x0b000000 | uint32(s)<<22 | noSP(rm)<<16 | uint32(amt)<<10 | noSP(rn)<<5 | noSP(rd)
}

// AddExt encodes ADD/ADDS/SUB/SUBS rd, rn, rm, ext #amt (extended
// register; rn and, without flags, rd may be SP).
func AddExt(op AddSubOp, sz int, rd, rn, rm Reg, e Extend, amt uint) uint32 {
	if amt > 4 {
		panic("arm64: bad extend amount")
	}
	var d uint32
	if op.setsFlags() {
		d = noSP(rd)
	} else {
		d = noZR(rd)
	}
	return sf(sz) | op.bits() | 0x0b200000 | noSP(rm)<<16 | uint32(e)<<13 | uint32(amt)<<10 | noZR(rn)<<5 | d
}

// LogicOp selects a logical instruction; the N forms negate the second
// operand (BIC, ORN, EON, BICS).
type LogicOp uint8

const (
	AND LogicOp = iota
	BIC
	ORR
	ORN
	EOR
	EON
	ANDS
	BICS
)

// LogicReg encodes AND/BIC/ORR/ORN/EOR/EON/ANDS/BICS rd, rn, rm{, shift #amt}.
func LogicReg(op LogicOp, sz int, rd, rn, rm Reg, s Shift, amt uint) uint32 {
	if int(amt) >= sz*8 {
		panic("arm64: bad logical shift")
	}
	opc := uint32(op>>1) << 29
	n := uint32(op&1) << 21
	return sf(sz) | opc | 0x0a000000 | uint32(s)<<22 | n | noSP(rm)<<16 | uint32(amt)<<10 | noSP(rn)<<5 | noSP(rd)
}

// EncodeBitmask returns the N:immr:imms fields of a logical immediate, or
// ok == false if x (taken at the given size) is not encodable.
func EncodeBitmask(x uint64, sz int) (n, immr, imms uint32, ok bool) {
	size := uint(sz * 8)
	if size == 32 {
		x &= 0xffffffff
		x |= x << 32
	}
	if x == 0 || x == ^uint64(0) {
		return 0, 0, 0, false
	}
	// smallest repeating element
	esize := uint(64)
	for esize > 2 {
		half := esize / 2
		mask := uint64(1)<<half - 1
		if x&mask != (x>>half)&mask {
			break
		}
		esize = half
	}
	mask := ^uint64(0)
	if esize < 64 {
		mask = uint64(1)<<esize - 1
	}
	e := x & mask
	isShiftedMask := func(v uint64) bool {
		if v == 0 {
			return false
		}
		v >>= uint(bits.TrailingZeros64(v))
		return v&(v+1) == 0
	}
	var rot, ones uint
	if isShiftedMask(e) {
		rot = uint(bits.TrailingZeros64(e))
		ones = uint(bits.TrailingZeros64(^(e >> rot)))
	} else {
		// the ones wrap around the element boundary
		e |= ^mask
		if !isShiftedMask(^e) {
			return 0, 0, 0, false
		}
		clo := uint(bits.LeadingZeros64(^e))
		rot = 64 - clo
		ones = clo + uint(bits.TrailingZeros64(^e)) - (64 - esize)
	}
	immr = uint32((esize - rot) & (esize - 1))
	nimms := ^uint32(esize-1) << 1
	nimms |= uint32(ones - 1)
	n = ((nimms >> 6) & 1) ^ 1
	imms = nimms & 0x3f
	if size == 32 && n == 1 {
		return 0, 0, 0, false
	}
	return n, immr, imms, true
}

// CanLogicImm reports whether x is a logical immediate at size sz.
func CanLogicImm(x uint64, sz int) bool {
	_, _, _, ok := EncodeBitmask(x, sz)
	return ok
}

// LogicImm encodes AND/ORR/EOR/ANDS rd, rn, #imm (no negated forms). rd
// may be SP except for ANDS.
func LogicImm(op LogicOp, sz int, rd, rn Reg, imm uint64) uint32 {
	n, immr, imms, ok := EncodeBitmask(imm, sz)
	if !ok || op&1 != 0 {
		panic(fmt.Sprintf("arm64: %#x is not a logical immediate", imm))
	}
	var d uint32
	if op == ANDS {
		d = noSP(rd)
	} else {
		d = noZR(rd)
	}
	opc := uint32(op>>1) << 29
	return sf(sz) | opc | 0x12000000 | n<<22 | immr<<16 | imms<<10 | noSP(rn)<<5 | d
}

// MoveWideOp selects MOVN, MOVZ or MOVK.
type MoveWideOp uint8

const (
	MOVN MoveWideOp = 0
	MOVZ MoveWideOp = 2
	MOVK MoveWideOp = 3
)

// MoveWide encodes MOVN/MOVZ/MOVK rd, #imm16, lsl #(16*hw).
func MoveWide(op MoveWideOp, sz int, rd Reg, imm16 uint16, hw uint) uint32 {
	if hw > 3 || sz == 4 && hw > 1 {
		panic("arm64: bad move-wide shift")
	}
	return sf(sz) | uint32(op)<<29 | 0x12800000 | uint32(hw)<<21 | uint32(imm16)<<5 | noSP(rd)
}

// MovReg encodes MOV rd, rm (ORR rd, zr, rm).
func MovReg(sz int, rd, rm Reg) uint32 { return LogicReg(ORR, sz, rd, ZR, rm, LSL, 0) }

// MovSP encodes MOV between a register and SP (ADD rd, rn, #0).
func MovSP(rd, rn Reg) uint32 { return AddImm(ADD, 8, rd, rn, 0) }

// Data processing with two sources.
type DP2Op uint8

const (
	UDIV DP2Op = 2
	SDIV DP2Op = 3
	LSLV DP2Op = 8
	LSRV DP2Op = 9
	ASRV DP2Op = 10
	RORV DP2Op = 11
)

// DP2 encodes UDIV/SDIV/LSLV/LSRV/ASRV/RORV rd, rn, rm.
func DP2(op DP2Op, sz int, rd, rn, rm Reg) uint32 {
	return sf(sz) | 0x1ac00000 | noSP(rm)<<16 | uint32(op)<<10 | noSP(rn)<<5 | noSP(rd)
}

// Madd encodes MADD rd, rn, rm, ra (rd = ra + rn*rm).
func Madd(sz int, rd, rn, rm, ra Reg) uint32 {
	return sf(sz) | 0x1b000000 | noSP(rm)<<16 | noSP(ra)<<10 | noSP(rn)<<5 | noSP(rd)
}

// Msub encodes MSUB rd, rn, rm, ra (rd = ra - rn*rm).
func Msub(sz int, rd, rn, rm, ra Reg) uint32 {
	return sf(sz) | 0x1b008000 | noSP(rm)<<16 | noSP(ra)<<10 | noSP(rn)<<5 | noSP(rd)
}

// Mul encodes MUL rd, rn, rm.
func Mul(sz int, rd, rn, rm Reg) uint32 { return Madd(sz, rd, rn, rm, ZR) }

// Smulh / Umulh encode the high 64 bits of a 64x64 multiply.
func Smulh(rd, rn, rm Reg) uint32 {
	return 0x9b407c00 | noSP(rm)<<16 | noSP(rn)<<5 | noSP(rd)
}

func Umulh(rd, rn, rm Reg) uint32 {
	return 0x9bc07c00 | noSP(rm)<<16 | noSP(rn)<<5 | noSP(rd)
}

// BitfieldOp selects SBFM, BFM or UBFM.
type BitfieldOp uint8

const (
	SBFM BitfieldOp = 0
	BFM  BitfieldOp = 1
	UBFM BitfieldOp = 2
)

// Bitfield encodes SBFM/BFM/UBFM rd, rn, #immr, #imms.
func Bitfield(op BitfieldOp, sz int, rd, rn Reg, immr, imms uint) uint32 {
	if int(immr) >= sz*8 || int(imms) >= sz*8 {
		panic("arm64: bad bitfield")
	}
	n := uint32(0)
	if sz == 8 {
		n = 1 << 22
	}
	return sf(sz) | uint32(op)<<29 | 0x13000000 | n | uint32(immr)<<16 | uint32(imms)<<10 | noSP(rn)<<5 | noSP(rd)
}

// LslImm / LsrImm / AsrImm are the shift-by-immediate aliases.
func LslImm(sz int, rd, rn Reg, s uint) uint32 {
	w := uint(sz * 8)
	return Bitfield(UBFM, sz, rd, rn, (w-s)%w, w-1-s)
}

func LsrImm(sz int, rd, rn Reg, s uint) uint32 { return Bitfield(UBFM, sz, rd, rn, s, uint(sz*8)-1) }
func AsrImm(sz int, rd, rn Reg, s uint) uint32 { return Bitfield(SBFM, sz, rd, rn, s, uint(sz*8)-1) }

// Sxt encodes SXTB/SXTH/SXTW rd, rn: sign-extends the low from bytes of rn
// into a register of size sz.
func Sxt(sz int, rd, rn Reg, from int) uint32 {
	return Bitfield(SBFM, sz, rd, rn, 0, uint(from*8-1))
}

// Uxt zero-extends the low from bytes of rn (UXTB/UXTH, or UBFX for words).
func Uxt(sz int, rd, rn Reg, from int) uint32 {
	return Bitfield(UBFM, sz, rd, rn, 0, uint(from*8-1))
}

// Sbfx / Ubfx extract width bits at lsb, sign- or zero-extended.
func Sbfx(sz int, rd, rn Reg, lsb, width uint) uint32 {
	return Bitfield(SBFM, sz, rd, rn, lsb, lsb+width-1)
}

func Ubfx(sz int, rd, rn Reg, lsb, width uint) uint32 {
	return Bitfield(UBFM, sz, rd, rn, lsb, lsb+width-1)
}

// CondSelOp selects CSEL, CSINC, CSINV or CSNEG.
type CondSelOp uint8

const (
	CSEL CondSelOp = iota
	CSINC
	CSINV
	CSNEG
)

// CondSel encodes CSEL/CSINC/CSINV/CSNEG rd, rn, rm, cond.
func CondSel(op CondSelOp, sz int, rd, rn, rm Reg, c Cond) uint32 {
	o := uint32(op>>1)<<30 | uint32(op&1)<<10
	return sf(sz) | o | 0x1a800000 | noSP(rm)<<16 | uint32(c&15)<<12 | noSP(rn)<<5 | noSP(rd)
}

// Cset encodes CSET rd, cond (rd = cond ? 1 : 0).
func Cset(sz int, rd Reg, c Cond) uint32 { return CondSel(CSINC, sz, rd, ZR, ZR, c.Invert()) }

// Csetm encodes CSETM rd, cond (rd = cond ? -1 : 0).
func Csetm(sz int, rd Reg, c Cond) uint32 { return CondSel(CSINV, sz, rd, ZR, ZR, c.Invert()) }

// CmpImm / CmpReg / CmnImm / TstImm / TstReg are the flag-setting aliases.
func CmpImm(sz int, rn Reg, imm int64) uint32 { return AddImm(SUBS, sz, ZR, rn, imm) }
func CmnImm(sz int, rn Reg, imm int64) uint32 { return AddImm(ADDS, sz, ZR, rn, imm) }
func CmpReg(sz int, rn, rm Reg) uint32        { return AddReg(SUBS, sz, ZR, rn, rm, LSL, 0) }
func TstReg(sz int, rn, rm Reg) uint32        { return LogicReg(ANDS, sz, ZR, rn, rm, LSL, 0) }
func TstImm(sz int, rn Reg, imm uint64) uint32 {
	return LogicImm(ANDS, sz, ZR, rn, imm)
}

// ---------------------------------------------------------------------------
// Loads and stores

// MemOp is a load or store of one register: its size (log2 bytes), whether
// it transfers a vector register (V) and its opc field.
type MemOp struct {
	size, v, opc uint32
	name         string
}

var (
	STRB   = MemOp{0, 0, 0, "strb"}
	LDRB   = MemOp{0, 0, 1, "ldrb"}
	LDRSBX = MemOp{0, 0, 2, "ldrsb"} // into an X register
	LDRSBW = MemOp{0, 0, 3, "ldrsb"} // into a W register
	STRH   = MemOp{1, 0, 0, "strh"}
	LDRH   = MemOp{1, 0, 1, "ldrh"}
	LDRSHX = MemOp{1, 0, 2, "ldrsh"}
	LDRSHW = MemOp{1, 0, 3, "ldrsh"}
	STRW   = MemOp{2, 0, 0, "str"}
	LDRW   = MemOp{2, 0, 1, "ldr"}
	LDRSW  = MemOp{2, 0, 2, "ldrsw"}
	STRX   = MemOp{3, 0, 0, "str"}
	LDRX   = MemOp{3, 0, 1, "ldr"}
	STRS   = MemOp{2, 1, 0, "str"} // 32-bit float
	LDRS   = MemOp{2, 1, 1, "ldr"}
	STRD   = MemOp{3, 1, 0, "str"} // 64-bit float
	LDRD   = MemOp{3, 1, 1, "ldr"}
	STRQ   = MemOp{0, 1, 2, "str"} // 128-bit vector
	LDRQ   = MemOp{0, 1, 3, "ldr"}
)

// Name is the mnemonic.
func (op MemOp) Name() string { return op.name }

// Scale is log2 of the number of bytes transferred.
func (op MemOp) Scale() uint {
	if op.v == 1 && op.opc >= 2 {
		return 4
	}
	return uint(op.size)
}

func (op MemOp) bits() uint32 { return op.size<<30 | op.v<<26 | op.opc<<22 }

// CanLdStImm reports whether off is a scaled unsigned 12-bit offset for op.
func CanLdStImm(op MemOp, off int64) bool {
	s := op.Scale()
	return off >= 0 && off&(1<<s-1) == 0 && off>>s < 1<<12
}

// CanLdStUnscaled reports whether off fits the signed 9-bit unscaled form.
func CanLdStUnscaled(off int64) bool { return off >= -256 && off < 256 }

// LdStImm encodes op t, [rn, #off] with a scaled unsigned offset. t is a
// register number (Reg.Num or VReg.Num); rn may be SP.
func LdStImm(op MemOp, t uint32, rn Reg, off int64) uint32 {
	if !CanLdStImm(op, off) {
		panic(fmt.Sprintf("arm64: %s offset %d out of range", op.name, off))
	}
	return 0x39000000 | op.bits() | uint32(off>>op.Scale())<<10 | noZR(rn)<<5 | t&31
}

// LdStUnscaled encodes the LDUR/STUR forms: op t, [rn, #off] with a signed
// 9-bit byte offset.
func LdStUnscaled(op MemOp, t uint32, rn Reg, off int64) uint32 {
	if !CanLdStUnscaled(off) {
		panic(fmt.Sprintf("arm64: unscaled offset %d out of range", off))
	}
	return 0x38000000 | op.bits() | uint32(off&0x1ff)<<12 | noZR(rn)<<5 | t&31
}

// LdStReg encodes op t, [rn, rm{, ext #shift}] with a register offset. ext
// is UXTW, UXTX (LSL), SXTW or SXTX; scaled shifts rm by the access size.
func LdStReg(op MemOp, t uint32, rn, rm Reg, ext Extend, scaled bool) uint32 {
	switch ext {
	case UXTW, UXTX, SXTW, SXTX:
	default:
		panic("arm64: bad register offset extend")
	}
	var s uint32
	if scaled {
		s = 1 << 12
	}
	return 0x38200800 | op.bits() | noSP(rm)<<16 | uint32(ext)<<13 | s | noZR(rn)<<5 | t&31
}

// PairMode selects the addressing of LDP/STP.
type PairMode uint8

const (
	PairPost   PairMode = 1 // [rn], #off
	PairOffset PairMode = 2 // [rn, #off]
	PairPre    PairMode = 3 // [rn, #off]!
)

// LdStPair encodes LDP/STP of two X registers (fp false) or two D registers
// (fp true). t1, t2 are register numbers.
func LdStPair(load, fp bool, mode PairMode, t1, t2 uint32, rn Reg, off int64) uint32 {
	if off&7 != 0 || off < -512 || off > 504 {
		panic(fmt.Sprintf("arm64: pair offset %d out of range", off))
	}
	opc, v := uint32(2), uint32(0)
	if fp {
		opc, v = 1, 1
	}
	var l uint32
	if load {
		l = 1 << 22
	}
	return opc<<30 | 0x28000000 | v<<26 | uint32(mode)<<23 | l | uint32((off/8)&0x7f)<<15 | (t2&31)<<10 | noZR(rn)<<5 | t1&31
}

// Exclusive and acquire/release accesses of 1, 2, 4 or 8 bytes.

func exSize(n int) uint32 {
	switch n {
	case 1:
		return 0
	case 2:
		return 1 << 30
	case 4:
		return 2 << 30
	case 8:
		return 3 << 30
	}
	panic("arm64: bad access size")
}

// Ldaxr encodes LDAXR{B,H} rt, [rn].
func Ldaxr(n int, rt, rn Reg) uint32 { return exSize(n) | 0x085ffc00 | noZR(rn)<<5 | noSP(rt) }

// Stlxr encodes STLXR{B,H} ws, rt, [rn] (ws = 0 on success).
func Stlxr(n int, rs, rt, rn Reg) uint32 {
	return exSize(n) | 0x0800fc00 | noSP(rs)<<16 | noZR(rn)<<5 | noSP(rt)
}

// Ldar encodes LDAR{B,H} rt, [rn].
func Ldar(n int, rt, rn Reg) uint32 { return exSize(n) | 0x08dffc00 | noZR(rn)<<5 | noSP(rt) }

// Stlr encodes STLR{B,H} rt, [rn].
func Stlr(n int, rt, rn Reg) uint32 { return exSize(n) | 0x089ffc00 | noZR(rn)<<5 | noSP(rt) }

// LSE atomics (ARMv8.1), sequentially consistent (acquire + release).

// Ldaddal encodes LDADDAL{B,H} rs, rt, [rn] (rt = old, mem += rs).
func Ldaddal(n int, rs, rt, rn Reg) uint32 {
	return exSize(n) | 0x38e00000 | noSP(rs)<<16 | noZR(rn)<<5 | noSP(rt)
}

// Swpal encodes SWPAL{B,H} rs, rt, [rn].
func Swpal(n int, rs, rt, rn Reg) uint32 {
	return exSize(n) | 0x38e08000 | noSP(rs)<<16 | noZR(rn)<<5 | noSP(rt)
}

// Casal encodes CASAL{B,H} rs, rt, [rn] (compare with rs, store rt; rs = old).
func Casal(n int, rs, rt, rn Reg) uint32 {
	return exSize(n) | 0x08e0fc00 | noSP(rs)<<16 | noZR(rn)<<5 | noSP(rt)
}

// DmbIsh is a full barrier over the inner shareable domain.
const DmbIsh uint32 = 0xd5033bbf

// Clrex clears the exclusive monitor.
const Clrex uint32 = 0xd5033f5f

// ---------------------------------------------------------------------------
// Branches and PC-relative addresses

// Nop is the no-operation instruction.
const Nop uint32 = 0xd503201f

// Brk encodes BRK #imm (a trap).
func Brk(imm uint16) uint32 { return 0xd4200000 | uint32(imm)<<5 }

// Ret encodes RET rn (normally X30).
func Ret(rn Reg) uint32 { return 0xd65f0000 | noSP(rn)<<5 }

// Br encodes BR rn.
func Br(rn Reg) uint32 { return 0xd61f0000 | noSP(rn)<<5 }

// Blr encodes BLR rn.
func Blr(rn Reg) uint32 { return 0xd63f0000 | noSP(rn)<<5 }

// B encodes B to a byte offset from the instruction.
func B(off int64) uint32 { return 0x14000000 | branch26(off) }

// BL encodes BL to a byte offset from the instruction.
func BL(off int64) uint32 { return 0x94000000 | branch26(off) }

func branch26(off int64) uint32 {
	if off&3 != 0 || off < -1<<27 || off >= 1<<27 {
		panic(fmt.Sprintf("arm64: branch offset %d out of range", off))
	}
	return uint32(off>>2) & 0x3ffffff
}

func branch19(off int64) uint32 {
	if off&3 != 0 || off < -1<<20 || off >= 1<<20 {
		panic(fmt.Sprintf("arm64: conditional branch offset %d out of range", off))
	}
	return (uint32(off>>2) & 0x7ffff) << 5
}

// BCond encodes B.cond to a byte offset.
func BCond(c Cond, off int64) uint32 { return 0x54000000 | branch19(off) | uint32(c&15) }

// Cbz / Cbnz encode compare-and-branch on (non)zero to a byte offset.
func Cbz(sz int, rt Reg, off int64) uint32  { return sf(sz) | 0x34000000 | branch19(off) | noSP(rt) }
func Cbnz(sz int, rt Reg, off int64) uint32 { return sf(sz) | 0x35000000 | branch19(off) | noSP(rt) }

// Adr encodes ADR rd, PC+off (±1 MB).
func Adr(rd Reg, off int64) uint32 {
	if off < -1<<20 || off >= 1<<20 {
		panic("arm64: adr offset out of range")
	}
	return 0x10000000 | uint32(off&3)<<29 | uint32((off>>2)&0x7ffff)<<5 | noSP(rd)
}

// Adrp encodes ADRP rd, with a page delta (in 4 KB pages) from PC's page.
func Adrp(rd Reg, pages int64) uint32 {
	if pages < -1<<20 || pages >= 1<<20 {
		panic("arm64: adrp offset out of range")
	}
	return 0x90000000 | uint32(pages&3)<<29 | uint32((pages>>2)&0x7ffff)<<5 | noSP(rd)
}

// ---------------------------------------------------------------------------
// Scalar floating point. fsz is 4 (single, S registers) or 8 (double, D).

func ftype(fsz int) uint32 {
	switch fsz {
	case 4:
		return 0
	case 8:
		return 1 << 22
	}
	panic(fmt.Sprintf("arm64: bad float size %d", fsz))
}

// FP1Op is a one-source floating point operation.
type FP1Op uint8

const (
	FMOV  FP1Op = 0
	FABS  FP1Op = 1
	FNEG  FP1Op = 2
	FSQRT FP1Op = 3
)

// FP1 encodes FMOV/FABS/FNEG/FSQRT vd, vn.
func FP1(op FP1Op, fsz int, vd, vn VReg) uint32 {
	return 0x1e204000 | ftype(fsz) | uint32(op)<<15 | vn.enc()<<5 | vd.enc()
}

// Fcvt encodes FCVT between single and double: from fsz to the other size.
func Fcvt(toSz, fromSz int, vd, vn VReg) uint32 {
	opc := uint32(4) // to single
	if toSz == 8 {
		opc = 5
	}
	if toSz == fromSz {
		panic("arm64: fcvt to the same size")
	}
	return 0x1e204000 | ftype(fromSz) | opc<<15 | vn.enc()<<5 | vd.enc()
}

// FP2Op is a two-source floating point operation.
type FP2Op uint8

const (
	FMUL   FP2Op = 0
	FDIV   FP2Op = 1
	FADD   FP2Op = 2
	FSUB   FP2Op = 3
	FMAX   FP2Op = 4
	FMIN   FP2Op = 5
	FMAXNM FP2Op = 6 // IEEE maxNum: like C fmax
	FMINNM FP2Op = 7 // IEEE minNum: like C fmin
)

// FP2 encodes FMUL/FDIV/FADD/FSUB/FMAX/FMIN/FMAXNM/FMINNM vd, vn, vm.
func FP2(op FP2Op, fsz int, vd, vn, vm VReg) uint32 {
	return 0x1e200800 | ftype(fsz) | vm.enc()<<16 | uint32(op)<<12 | vn.enc()<<5 | vd.enc()
}

// Fcmp encodes FCMP vn, vm.
func Fcmp(fsz int, vn, vm VReg) uint32 {
	return 0x1e202000 | ftype(fsz) | vm.enc()<<16 | vn.enc()<<5
}

// FcmpZero encodes FCMP vn, #0.0.
func FcmpZero(fsz int, vn VReg) uint32 { return 0x1e202008 | ftype(fsz) | vn.enc()<<5 }

// Fcsel encodes FCSEL vd, vn, vm, cond.
func Fcsel(fsz int, vd, vn, vm VReg, c Cond) uint32 {
	return 0x1e200c00 | ftype(fsz) | vm.enc()<<16 | uint32(c&15)<<12 | vn.enc()<<5 | vd.enc()
}

func fpInt(sz, fsz int, rmode, opc uint32) uint32 {
	return sf(sz) | 0x1e200000 | ftype(fsz) | rmode<<19 | opc<<16
}

// Scvtf / Ucvtf convert the integer rn (size sz) to the float vd.
func Scvtf(fsz, sz int, vd VReg, rn Reg) uint32 {
	return fpInt(sz, fsz, 0, 2) | noSP(rn)<<5 | vd.enc()
}

func Ucvtf(fsz, sz int, vd VReg, rn Reg) uint32 {
	return fpInt(sz, fsz, 0, 3) | noSP(rn)<<5 | vd.enc()
}

// Fcvtzs / Fcvtzu convert the float vn to an integer rd, rounding toward zero.
func Fcvtzs(sz, fsz int, rd Reg, vn VReg) uint32 {
	return fpInt(sz, fsz, 3, 0) | vn.enc()<<5 | noSP(rd)
}

func Fcvtzu(sz, fsz int, rd Reg, vn VReg) uint32 {
	return fpInt(sz, fsz, 3, 1) | vn.enc()<<5 | noSP(rd)
}

// FmovToGPR moves the bits of vn (size sz: s->w, d->x) to rd.
func FmovToGPR(sz int, rd Reg, vn VReg) uint32 {
	return fpInt(sz, sz, 0, 6) | vn.enc()<<5 | noSP(rd)
}

// FmovFromGPR moves the bits of rn (w->s, x->d) to vd.
func FmovFromGPR(sz int, vd VReg, rn Reg) uint32 {
	return fpInt(sz, sz, 0, 7) | noSP(rn)<<5 | vd.enc()
}

// MoviZero encodes MOVI vd.2d, #0 (clears the whole vector register).
func MoviZero(vd VReg) uint32 { return 0x6f00e400 | vd.enc() }

// FPImm8 returns the 8-bit FMOV immediate for f, if it is one: ±n/16 × 2^e
// for n in 16..31 and e in -3..4.
func FPImm8(f float64) (uint8, bool) {
	if f == 0 || math.IsNaN(f) || math.IsInf(f, 0) {
		return 0, false
	}
	b := math.Float64bits(f)
	if b&(1<<48-1) != 0 { // only 4 fraction bits
		return 0, false
	}
	exp := int((b>>52)&0x7ff) - 1023
	if exp < -3 || exp > 4 {
		return 0, false
	}
	sign := uint8(b >> 63)
	frac := uint8((b >> 48) & 0xf)
	// imm8 = a:b:c:d:e:f:g:h; exponent = NOT(b):c:d (biased by 3 at 3 bits)
	e3 := uint8(exp+3) ^ 4 // b = NOT(e<2>)... see VFPExpandImm
	return sign<<7 | (e3&7)<<4 | frac, true
}

// FmovImm encodes FMOV vd, #imm8 (see FPImm8).
func FmovImm(fsz int, vd VReg, imm8 uint8) uint32 {
	return 0x1e201000 | ftype(fsz) | uint32(imm8)<<13 | vd.enc()
}
