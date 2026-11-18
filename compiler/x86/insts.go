package x86

import "fmt"

// encode emits one instruction of the general form
//
//	[prefixes] [REX] opcode ModRM [SIB] [disp] [imm]
//
// reg is the ModRM.reg field (a register number or an opcode extension),
// regIsReg says whether it names a register (for the byte-register REX rule),
// rm is the register or memory operand. byteOp marks 8-bit operand size.
func (a *Asm) encode(pfx []byte, w bool, opc []byte, reg byte, regIsReg bool, rm Operand, byteOp bool, immSize int, imm int64) {
	a.buf = append(a.buf, pfx...)
	rex := byte(0)
	if w {
		rex |= 8
	}
	if reg&8 != 0 {
		rex |= 4
	}
	needRex := false
	if byteOp && regIsReg && reg >= 4 && reg <= 7 {
		needRex = true
	}
	switch rm.Kind {
	case KReg:
		r := rm.Reg.num()
		if r&8 != 0 {
			rex |= 1
		}
		if byteOp && r >= 4 && r <= 7 && rm.Reg.IsGPR() {
			needRex = true
		}
	case KMem:
		m := rm.Mem
		if !m.IsRIP() {
			if m.Base != NoReg && m.Base.hi() != 0 {
				rex |= 1
			}
			if m.Index != NoReg && m.Index.hi() != 0 {
				rex |= 2
			}
		}
	default:
		a.setErr(fmt.Errorf("x86: bad r/m operand %v", rm))
		return
	}
	if rex != 0 || needRex {
		a.buf = append(a.buf, 0x40|rex)
	}
	a.buf = append(a.buf, opc...)
	reg &= 7
	if rm.Kind == KReg {
		a.buf = append(a.buf, 0xC0|reg<<3|rm.Reg.low())
		a.imm(immSize, imm)
		return
	}
	m := rm.Mem
	if m.IsRIP() {
		a.buf = append(a.buf, reg<<3|5)
		pos := len(a.buf)
		a.imm(4, 0)
		a.imm(immSize, imm)
		end := len(a.buf)
		if m.Sym != "" {
			k := RelPC32
			if m.GOT {
				k = RelGOTPC32
			}
			a.relocs = append(a.relocs, Reloc{Off: pos, Kind: k, Sym: m.Sym, Addend: int64(m.Disp) - int64(end-pos)})
		} else {
			a.fixups = append(a.fixups, ripFixup{pos: pos, end: end, label: m.Label, addend: int64(m.Disp)})
		}
		return
	}
	scale := m.Scale
	if scale == 0 {
		scale = 1
	}
	var ss byte
	switch scale {
	case 1:
		ss = 0
	case 2:
		ss = 1
	case 4:
		ss = 2
	case 8:
		ss = 3
	default:
		a.setErr(fmt.Errorf("x86: bad scale %d", scale))
	}
	if m.Index == RSP {
		a.setErr(fmt.Errorf("x86: rsp cannot be an index register"))
	}
	disp := int64(m.Disp)
	if m.Base == NoReg {
		// [index*scale + disp32] or [disp32]
		idx := byte(4)
		if m.Index != NoReg {
			idx = m.Index.low()
		}
		a.buf = append(a.buf, reg<<3|4, ss<<6|idx<<3|5)
		a.imm(4, disp)
		a.imm(immSize, imm)
		return
	}
	var mod byte
	switch {
	case disp == 0 && m.Base.low() != 5:
		mod = 0
	case fitsInt8(disp):
		mod = 1
	default:
		mod = 2
	}
	if m.Index == NoReg && m.Base.low() != 4 {
		a.buf = append(a.buf, mod<<6|reg<<3|m.Base.low())
	} else {
		idx := byte(4)
		if m.Index != NoReg {
			idx = m.Index.low()
		}
		a.buf = append(a.buf, mod<<6|reg<<3|4, ss<<6|idx<<3|m.Base.low())
	}
	switch mod {
	case 1:
		a.imm(1, disp)
	case 2:
		a.imm(4, disp)
	}
	a.imm(immSize, imm)
}

func sizePfx(size int) []byte {
	if size == 2 {
		return []byte{0x66}
	}
	return nil
}

func (a *Asm) checkSize(size int) {
	if size != 1 && size != 2 && size != 4 && size != 8 {
		a.setErr(fmt.Errorf("x86: bad operand size %d", size))
	}
}

// ALUOp selects an arithmetic/logic instruction of the classic 8-op group.
type ALUOp uint8

const (
	ADD ALUOp = 0
	OR  ALUOp = 1
	ADC ALUOp = 2
	SBB ALUOp = 3
	AND ALUOp = 4
	SUB ALUOp = 5
	XOR ALUOp = 6
	CMP ALUOp = 7
)

var aluNames = [...]string{"add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"}

func (o ALUOp) String() string { return aluNames[o] }

// ALU emits op dst, src. dst is a register or memory; src is a register,
// immediate or (if dst is a register) memory.
func (a *Asm) ALU(op ALUOp, size int, dst, src Operand) {
	a.checkSize(size)
	w := size == 8
	b := size == 1
	base := byte(op) << 3
	switch src.Kind {
	case KReg:
		if dst.Kind != KReg && dst.Kind != KMem {
			a.setErr(fmt.Errorf("x86: %s: bad dst", op))
			return
		}
		opc := base | 1
		if b {
			opc = base
		}
		a.encode(sizePfx(size), w, []byte{opc}, src.Reg.num(), true, dst, b, 0, 0)
	case KMem:
		if dst.Kind != KReg {
			a.setErr(fmt.Errorf("x86: %s: mem,mem", op))
			return
		}
		opc := base | 3
		if b {
			opc = base | 2
		}
		a.encode(sizePfx(size), w, []byte{opc}, dst.Reg.num(), true, src, b, 0, 0)
	case KImm:
		x := src.Imm
		switch {
		case b:
			if dst.Kind == KReg && dst.Reg == RAX {
				a.buf = append(a.buf, base|4, byte(x))
				return
			}
			a.encode(nil, false, []byte{0x80}, byte(op), false, dst, true, 1, x)
		case fitsInt8(x):
			a.encode(sizePfx(size), w, []byte{0x83}, byte(op), false, dst, false, 1, x)
		default:
			isz := 4
			if size == 2 {
				isz = 2
			} else if !fitsInt32(x) {
				a.setErr(fmt.Errorf("x86: %s: immediate %d out of range", op, x))
			}
			if dst.Kind == KReg && dst.Reg == RAX {
				a.buf = append(a.buf, sizePfx(size)...)
				if w {
					a.buf = append(a.buf, 0x48)
				}
				a.buf = append(a.buf, base|5)
				a.imm(isz, x)
				return
			}
			a.encode(sizePfx(size), w, []byte{0x81}, byte(op), false, dst, false, isz, x)
		}
	default:
		a.setErr(fmt.Errorf("x86: %s: bad src", op))
	}
}

// Mov emits mov dst, src for any combination except mem,mem. A 64-bit
// immediate move to a register picks the shortest encoding (mov r32,imm32
// when the value is a zero-extended 32-bit value, mov r64,simm32, or movabs).
func (a *Asm) Mov(size int, dst, src Operand) {
	a.checkSize(size)
	w := size == 8
	b := size == 1
	switch src.Kind {
	case KReg:
		opc := byte(0x89)
		if b {
			opc = 0x88
		}
		a.encode(sizePfx(size), w, []byte{opc}, src.Reg.num(), true, dst, b, 0, 0)
	case KMem:
		if dst.Kind != KReg {
			a.setErr(fmt.Errorf("x86: mov mem,mem"))
			return
		}
		opc := byte(0x8B)
		if b {
			opc = 0x8A
		}
		a.encode(sizePfx(size), w, []byte{opc}, dst.Reg.num(), true, src, b, 0, 0)
	case KImm:
		x := src.Imm
		if dst.Kind == KReg {
			r := dst.Reg
			switch size {
			case 8:
				if x >= 0 && x <= 0xFFFFFFFF {
					a.movRegImm(4, r, x)
				} else if fitsInt32(x) {
					a.encode(nil, true, []byte{0xC7}, 0, false, dst, false, 4, x)
				} else {
					a.movRegImm(8, r, x)
				}
			default:
				a.movRegImm(size, r, x)
			}
			return
		}
		switch size {
		case 1:
			a.encode(nil, false, []byte{0xC6}, 0, false, dst, true, 1, x)
		case 2:
			a.encode(sizePfx(2), false, []byte{0xC7}, 0, false, dst, false, 2, x)
		default:
			if size == 8 && !fitsInt32(x) {
				a.setErr(fmt.Errorf("x86: mov mem64, imm %d out of range", x))
			}
			a.encode(nil, w, []byte{0xC7}, 0, false, dst, false, 4, x)
		}
	default:
		a.setErr(fmt.Errorf("x86: mov: bad src"))
	}
}

// movRegImm emits the B0+r / B8+r forms.
func (a *Asm) movRegImm(size int, r Reg, x int64) {
	a.buf = append(a.buf, sizePfx(size)...)
	rex := byte(0)
	if size == 8 {
		rex |= 8
	}
	if r.hi() != 0 {
		rex |= 1
	}
	if rex != 0 || (size == 1 && r >= 4 && r <= 7) {
		a.buf = append(a.buf, 0x40|rex)
	}
	if size == 1 {
		a.buf = append(a.buf, 0xB0|r.low())
	} else {
		a.buf = append(a.buf, 0xB8|r.low())
	}
	a.imm(size, x)
}

// MovAbs emits movabs r64, imm64 (always the 10-byte form).
func (a *Asm) MovAbs(r Reg, x int64) { a.movRegImm(8, r, x) }

// Movzx emits a zero-extending move from srcSize (1 or 2) to dstSize (2, 4 or 8).
// With srcSize 4 and dstSize 8 it emits mov r32, r/m32 (implicit zero extension).
func (a *Asm) Movzx(dstSize int, dst Reg, srcSize int, src Operand) {
	switch srcSize {
	case 1:
		a.encode(sizePfx(dstSize), dstSize == 8, []byte{0x0F, 0xB6}, dst.num(), true, src, true, 0, 0)
	case 2:
		a.encode(sizePfx(dstSize), dstSize == 8, []byte{0x0F, 0xB7}, dst.num(), true, src, false, 0, 0)
	case 4:
		a.Mov(4, R(dst), src)
	default:
		a.setErr(fmt.Errorf("x86: movzx from size %d", srcSize))
	}
}

// Movsx emits a sign-extending move from srcSize (1, 2 or 4) to dstSize.
func (a *Asm) Movsx(dstSize int, dst Reg, srcSize int, src Operand) {
	switch srcSize {
	case 1:
		a.encode(sizePfx(dstSize), dstSize == 8, []byte{0x0F, 0xBE}, dst.num(), true, src, true, 0, 0)
	case 2:
		a.encode(sizePfx(dstSize), dstSize == 8, []byte{0x0F, 0xBF}, dst.num(), true, src, false, 0, 0)
	case 4:
		if dstSize != 8 {
			a.Mov(4, R(dst), src)
			return
		}
		a.encode(nil, true, []byte{0x63}, dst.num(), true, src, false, 0, 0)
	default:
		a.setErr(fmt.Errorf("x86: movsx from size %d", srcSize))
	}
}

// Movsxd emits movsxd r64, r/m32.
func (a *Asm) Movsxd(dst Reg, src Operand) { a.Movsx(8, dst, 4, src) }

// Lea emits lea dst, [m] (size 4 or 8).
func (a *Asm) Lea(size int, dst Reg, m Mem) {
	a.encode(sizePfx(size), size == 8, []byte{0x8D}, dst.num(), true, M(m), false, 0, 0)
}

// Test emits test dst, src (src register or immediate).
func (a *Asm) Test(size int, dst, src Operand) {
	a.checkSize(size)
	b := size == 1
	w := size == 8
	switch src.Kind {
	case KReg:
		opc := byte(0x85)
		if b {
			opc = 0x84
		}
		a.encode(sizePfx(size), w, []byte{opc}, src.Reg.num(), true, dst, b, 0, 0)
	case KImm:
		isz := size
		if size == 8 {
			isz = 4
		}
		if dst.Kind == KReg && dst.Reg == RAX {
			a.buf = append(a.buf, sizePfx(size)...)
			if w {
				a.buf = append(a.buf, 0x48)
			}
			if b {
				a.buf = append(a.buf, 0xA8)
			} else {
				a.buf = append(a.buf, 0xA9)
			}
			a.imm(isz, src.Imm)
			return
		}
		opc := byte(0xF7)
		if b {
			opc = 0xF6
		}
		a.encode(sizePfx(size), w, []byte{opc}, 0, false, dst, b, isz, src.Imm)
	default:
		a.setErr(fmt.Errorf("x86: test: bad src"))
	}
}

// Imul2 emits imul dst, src (dst = dst*src), size 2, 4 or 8.
func (a *Asm) Imul2(size int, dst Reg, src Operand) {
	a.encode(sizePfx(size), size == 8, []byte{0x0F, 0xAF}, dst.num(), true, src, false, 0, 0)
}

// Imul3 emits imul dst, src, imm (dst = src*imm).
func (a *Asm) Imul3(size int, dst Reg, src Operand, x int32) {
	if fitsInt8(int64(x)) {
		a.encode(sizePfx(size), size == 8, []byte{0x6B}, dst.num(), true, src, false, 1, int64(x))
		return
	}
	isz := 4
	if size == 2 {
		isz = 2
	}
	a.encode(sizePfx(size), size == 8, []byte{0x69}, dst.num(), true, src, false, isz, int64(x))
}

// Group3Op selects a unary F6/F7 instruction.
type Group3Op uint8

const (
	NOT  Group3Op = 2
	NEG  Group3Op = 3
	MUL  Group3Op = 4 // rdx:rax = rax * src (unsigned)
	IMUL Group3Op = 5 // rdx:rax = rax * src (signed)
	DIV  Group3Op = 6 // rax = rdx:rax / src, rdx = remainder (unsigned)
	IDIV Group3Op = 7 // signed
)

// Unary emits not/neg/mul/imul/div/idiv on a register or memory operand.
func (a *Asm) Unary(op Group3Op, size int, dst Operand) {
	a.checkSize(size)
	opc := byte(0xF7)
	if size == 1 {
		opc = 0xF6
	}
	a.encode(sizePfx(size), size == 8, []byte{opc}, byte(op), false, dst, size == 1, 0, 0)
}

// Cqo sign-extends rax into rdx:rax.
func (a *Asm) Cqo() { a.byte1(0x48, 0x99) }

// Cdq sign-extends eax into edx:eax.
func (a *Asm) Cdq() { a.byte1(0x99) }

// ShiftOp selects a shift/rotate instruction.
type ShiftOp uint8

const (
	ROL ShiftOp = 0
	ROR ShiftOp = 1
	SHL ShiftOp = 4
	SHR ShiftOp = 5
	SAR ShiftOp = 7
)

// ShiftImm emits op dst, imm.
func (a *Asm) ShiftImm(op ShiftOp, size int, dst Operand, n uint8) {
	b := size == 1
	if n == 1 {
		opc := byte(0xD1)
		if b {
			opc = 0xD0
		}
		a.encode(sizePfx(size), size == 8, []byte{opc}, byte(op), false, dst, b, 0, 0)
		return
	}
	opc := byte(0xC1)
	if b {
		opc = 0xC0
	}
	a.encode(sizePfx(size), size == 8, []byte{opc}, byte(op), false, dst, b, 1, int64(n))
}

// ShiftCL emits op dst, cl.
func (a *Asm) ShiftCL(op ShiftOp, size int, dst Operand) {
	b := size == 1
	opc := byte(0xD3)
	if b {
		opc = 0xD2
	}
	a.encode(sizePfx(size), size == 8, []byte{opc}, byte(op), false, dst, b, 0, 0)
}

// Setcc emits setcc r/m8.
func (a *Asm) Setcc(c Cond, dst Operand) {
	a.encode(nil, false, []byte{0x0F, 0x90 | byte(c)}, 0, false, dst, true, 0, 0)
}

// Cmov emits cmovcc dst, src (size 2, 4 or 8).
func (a *Asm) Cmov(c Cond, size int, dst Reg, src Operand) {
	a.encode(sizePfx(size), size == 8, []byte{0x0F, 0x40 | byte(c)}, dst.num(), true, src, false, 0, 0)
}

// JmpInd emits jmp r/m64.
func (a *Asm) JmpInd(target Operand) {
	a.encode(nil, false, []byte{0xFF}, 4, false, target, false, 0, 0)
}

// CallInd emits call r/m64.
func (a *Asm) CallInd(target Operand) {
	a.encode(nil, false, []byte{0xFF}, 2, false, target, false, 0, 0)
}

// Ret emits ret.
func (a *Asm) Ret() { a.byte1(0xC3) }

// Push emits push r64.
func (a *Asm) Push(r Reg) {
	if r.hi() != 0 {
		a.byte1(0x41)
	}
	a.byte1(0x50 | r.low())
}

// Pop emits pop r64.
func (a *Asm) Pop(r Reg) {
	if r.hi() != 0 {
		a.byte1(0x41)
	}
	a.byte1(0x58 | r.low())
}

// Ud2 emits the undefined instruction (trap).
func (a *Asm) Ud2() { a.byte1(0x0F, 0x0B) }

// Hlt emits hlt.
func (a *Asm) Hlt() { a.byte1(0xF4) }

// Int3 emits a breakpoint.
func (a *Asm) Int3() { a.byte1(0xCC) }

// Mfence emits mfence.
func (a *Asm) Mfence() { a.byte1(0x0F, 0xAE, 0xF0) }

// Pause emits pause.
func (a *Asm) Pause() { a.byte1(0xF3, 0x90) }

// RepMovsb emits rep movsb (copy rcx bytes from [rsi] to [rdi]).
func (a *Asm) RepMovsb() { a.byte1(0xF3, 0xA4) }

// RepStosb emits rep stosb (store al to rcx bytes at [rdi]).
func (a *Asm) RepStosb() { a.byte1(0xF3, 0xAA) }

// Xadd emits [lock] xadd dst, src.
func (a *Asm) Xadd(lock bool, size int, dst Operand, src Reg) {
	opc := byte(0xC1)
	if size == 1 {
		opc = 0xC0
	}
	a.encode(lockPfx(lock, size), size == 8, []byte{0x0F, opc}, src.num(), true, dst, size == 1, 0, 0)
}

// Xchg emits xchg dst, src (implicitly locked when dst is memory).
func (a *Asm) Xchg(size int, dst Operand, src Reg) {
	opc := byte(0x87)
	if size == 1 {
		opc = 0x86
	}
	a.encode(sizePfx(size), size == 8, []byte{opc}, src.num(), true, dst, size == 1, 0, 0)
}

// Cmpxchg emits [lock] cmpxchg dst, src (compares with rax).
func (a *Asm) Cmpxchg(lock bool, size int, dst Operand, src Reg) {
	opc := byte(0xB1)
	if size == 1 {
		opc = 0xB0
	}
	a.encode(lockPfx(lock, size), size == 8, []byte{0x0F, opc}, src.num(), true, dst, size == 1, 0, 0)
}

func lockPfx(lock bool, size int) []byte {
	var p []byte
	if size == 2 {
		p = append(p, 0x66)
	}
	if lock {
		p = append(p, 0xF0)
	}
	return p
}

// SSEOp is a scalar/packed SSE instruction: mandatory prefix (0 for none)
// and the opcode byte following 0F.
type SSEOp struct {
	Pfx  byte
	Opc  byte
	Name string
}

var (
	MOVSS_LOAD = SSEOp{0xF3, 0x10, "movss"}
	MOVSD_LOAD = SSEOp{0xF2, 0x10, "movsd"}
	MOVAPS     = SSEOp{0, 0x28, "movaps"}
	MOVAPD     = SSEOp{0x66, 0x28, "movapd"}
	MOVUPS     = SSEOp{0, 0x10, "movups"}
	ADDSS      = SSEOp{0xF3, 0x58, "addss"}
	ADDSD      = SSEOp{0xF2, 0x58, "addsd"}
	MULSS      = SSEOp{0xF3, 0x59, "mulss"}
	MULSD      = SSEOp{0xF2, 0x59, "mulsd"}
	SUBSS      = SSEOp{0xF3, 0x5C, "subss"}
	SUBSD      = SSEOp{0xF2, 0x5C, "subsd"}
	MINSS      = SSEOp{0xF3, 0x5D, "minss"}
	MINSD      = SSEOp{0xF2, 0x5D, "minsd"}
	DIVSS      = SSEOp{0xF3, 0x5E, "divss"}
	DIVSD      = SSEOp{0xF2, 0x5E, "divsd"}
	MAXSS      = SSEOp{0xF3, 0x5F, "maxss"}
	MAXSD      = SSEOp{0xF2, 0x5F, "maxsd"}
	SQRTSS     = SSEOp{0xF3, 0x51, "sqrtss"}
	SQRTSD     = SSEOp{0xF2, 0x51, "sqrtsd"}
	ANDPS      = SSEOp{0, 0x54, "andps"}
	ANDPD      = SSEOp{0x66, 0x54, "andpd"}
	ANDNPS     = SSEOp{0, 0x55, "andnps"}
	ANDNPD     = SSEOp{0x66, 0x55, "andnpd"}
	ORPS       = SSEOp{0, 0x56, "orps"}
	ORPD       = SSEOp{0x66, 0x56, "orpd"}
	XORPS      = SSEOp{0, 0x57, "xorps"}
	XORPD      = SSEOp{0x66, 0x57, "xorpd"}
	UCOMISS    = SSEOp{0, 0x2E, "ucomiss"}
	UCOMISD    = SSEOp{0x66, 0x2E, "ucomisd"}
	CVTSS2SD   = SSEOp{0xF3, 0x5A, "cvtss2sd"}
	CVTSD2SS   = SSEOp{0xF2, 0x5A, "cvtsd2ss"}
	PXOR       = SSEOp{0x66, 0xEF, "pxor"}
)

func ssePfx(p byte) []byte {
	if p == 0 {
		return nil
	}
	return []byte{p}
}

// SSE emits op dst, src where dst is an XMM register and src is an XMM
// register or memory.
func (a *Asm) SSE(op SSEOp, dst Reg, src Operand) {
	a.encode(ssePfx(op.Pfx), false, []byte{0x0F, op.Opc}, dst.num(), true, src, false, 0, 0)
}

// Movss emits movss between an XMM register and memory/XMM (either direction).
func (a *Asm) Movss(dst, src Operand) { a.movScalar(0xF3, dst, src) }

// Movsd emits movsd between an XMM register and memory/XMM (either direction).
func (a *Asm) Movsd(dst, src Operand) { a.movScalar(0xF2, dst, src) }

func (a *Asm) movScalar(p byte, dst, src Operand) {
	if dst.Kind == KReg {
		a.encode([]byte{p}, false, []byte{0x0F, 0x10}, dst.Reg.num(), true, src, false, 0, 0)
		return
	}
	a.encode([]byte{p}, false, []byte{0x0F, 0x11}, src.Reg.num(), true, dst, false, 0, 0)
}

// Movups emits movups (unaligned 16-byte move) in either direction.
func (a *Asm) Movups(dst, src Operand) {
	if dst.Kind == KReg {
		a.encode(nil, false, []byte{0x0F, 0x10}, dst.Reg.num(), true, src, false, 0, 0)
		return
	}
	a.encode(nil, false, []byte{0x0F, 0x11}, src.Reg.num(), true, dst, false, 0, 0)
}

// Movaps emits movaps xmm, xmm/m128 (register copy).
func (a *Asm) Movaps(dst Reg, src Operand) { a.SSE(MOVAPS, dst, src) }

// MovdToXMM emits movd (size 4) / movq (size 8) xmm, r/m.
func (a *Asm) MovdToXMM(size int, dst Reg, src Operand) {
	a.encode([]byte{0x66}, size == 8, []byte{0x0F, 0x6E}, dst.num(), true, src, false, 0, 0)
}

// MovdFromXMM emits movd (size 4) / movq (size 8) r/m, xmm.
func (a *Asm) MovdFromXMM(size int, dst Operand, src Reg) {
	a.encode([]byte{0x66}, size == 8, []byte{0x0F, 0x7E}, src.num(), true, dst, false, 0, 0)
}

// Cvtsi2s emits cvtsi2ss (dbl=false) / cvtsi2sd xmm, r/m (srcSize 4 or 8).
func (a *Asm) Cvtsi2s(dbl bool, srcSize int, dst Reg, src Operand) {
	p := byte(0xF3)
	if dbl {
		p = 0xF2
	}
	a.encode([]byte{p}, srcSize == 8, []byte{0x0F, 0x2A}, dst.num(), true, src, false, 0, 0)
}

// Cvtts2si emits cvttss2si (dbl=false) / cvttsd2si r, xmm/m (dstSize 4 or 8).
func (a *Asm) Cvtts2si(dbl bool, dstSize int, dst Reg, src Operand) {
	p := byte(0xF3)
	if dbl {
		p = 0xF2
	}
	a.encode([]byte{p}, dstSize == 8, []byte{0x0F, 0x2C}, dst.num(), true, src, false, 0, 0)
}

// CmpPred is the predicate immediate of cmpss/cmpsd.
type CmpPred uint8

const (
	CmpEQ    CmpPred = 0
	CmpLT    CmpPred = 1
	CmpLE    CmpPred = 2
	CmpUNORD CmpPred = 3
	CmpNEQ   CmpPred = 4
	CmpNLT   CmpPred = 5
	CmpNLE   CmpPred = 6
	CmpORD   CmpPred = 7
)

// Cmps emits cmpss (dbl=false) / cmpsd dst, src, pred: dst becomes an
// all-ones mask if the predicate holds, else zero.
func (a *Asm) Cmps(dbl bool, pred CmpPred, dst Reg, src Operand) {
	p := byte(0xF3)
	if dbl {
		p = 0xF2
	}
	a.encode([]byte{p}, false, []byte{0x0F, 0xC2}, dst.num(), true, src, false, 1, int64(pred))
}
