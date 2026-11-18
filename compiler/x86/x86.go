// Package x86 is a small x86-64 machine code assembler used by Bismuth's
// native backend. It encodes instructions directly into bytes, supports
// labels with automatic short/long jump selection (relaxation), RIP-relative
// references to labels, and produces relocation records for references to
// symbols (data objects and GOT entries) that the ELF writer resolves.
//
// Operand sizes are given explicitly in bytes (1, 2, 4 or 8). Registers are
// named by their 64-bit names; the size argument selects the view (e.g. RAX
// with size 4 is EAX, with size 1 is AL; RSI with size 1 is SIL).
package x86

import "fmt"

// Reg is a general purpose register (RAX..R15) or an SSE register (X0..X15).
type Reg uint8

const (
	RAX Reg = iota
	RCX
	RDX
	RBX
	RSP
	RBP
	RSI
	RDI
	R8
	R9
	R10
	R11
	R12
	R13
	R14
	R15
	X0
	X1
	X2
	X3
	X4
	X5
	X6
	X7
	X8
	X9
	X10
	X11
	X12
	X13
	X14
	X15

	NoReg Reg = 0xff
)

var gpr64 = [...]string{"rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"}
var gpr32 = [...]string{"eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d"}
var gpr16 = [...]string{"ax", "cx", "dx", "bx", "sp", "bp", "si", "di", "r8w", "r9w", "r10w", "r11w", "r12w", "r13w", "r14w", "r15w"}
var gpr8 = [...]string{"al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil", "r8b", "r9b", "r10b", "r11b", "r12b", "r13b", "r14b", "r15b"}

// IsXMM reports whether r is an SSE register.
func (r Reg) IsXMM() bool { return r >= X0 && r <= X15 }

// IsGPR reports whether r is a general purpose register.
func (r Reg) IsGPR() bool { return r <= R15 }

func (r Reg) num() byte { return byte(r) & 15 }
func (r Reg) low() byte { return byte(r) & 7 }
func (r Reg) hi() byte  { return (byte(r) >> 3) & 1 }

func (r Reg) String() string { return r.Name(8) }

// Name returns the register name for an operand size in bytes.
func (r Reg) Name(size int) string {
	switch {
	case r == NoReg:
		return "noreg"
	case r.IsXMM():
		return fmt.Sprintf("xmm%d", r-X0)
	case r <= R15:
		switch size {
		case 1:
			return gpr8[r]
		case 2:
			return gpr16[r]
		case 4:
			return gpr32[r]
		}
		return gpr64[r]
	}
	return fmt.Sprintf("reg(%d)", r)
}

// Cond is an x86 condition code (the low nibble of Jcc/SETcc/CMOVcc).
type Cond uint8

const (
	CondO  Cond = 0
	CondNO Cond = 1
	CondB  Cond = 2 // unsigned <, carry
	CondAE Cond = 3 // unsigned >=, no carry
	CondE  Cond = 4
	CondNE Cond = 5
	CondBE Cond = 6
	CondA  Cond = 7
	CondS  Cond = 8
	CondNS Cond = 9
	CondP  Cond = 10
	CondNP Cond = 11
	CondL  Cond = 12
	CondGE Cond = 13
	CondLE Cond = 14
	CondG  Cond = 15
)

var condNames = [...]string{"o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g"}

func (c Cond) String() string { return condNames[c&15] }

// Invert returns the negated condition.
func (c Cond) Invert() Cond { return c ^ 1 }

// Label identifies a position in the code. Labels are created with
// Asm.NewLabel and bound with Asm.Bind.
type Label int32

// NoLabel is the zero value meaning "no label".
const NoLabel Label = -1

// Mem is a memory operand: [Base + Index*Scale + Disp], or a RIP-relative
// reference to a symbol (Sym, optionally through its GOT entry) or a label.
type Mem struct {
	Base  Reg
	Index Reg
	Scale uint8 // 1, 2, 4 or 8 (0 is treated as 1)
	Disp  int32
	// RIP-relative forms. When Sym != "", the operand is [rip + Sym + Disp]
	// (or [rip + GOT(Sym)] when GOT is set). When Label != NoLabel (and Sym
	// is empty) the operand is [rip + Label + Disp].
	Sym   string
	GOT   bool
	Label Label
}

// IsRIP reports whether m is RIP-relative.
func (m Mem) IsRIP() bool { return m.Sym != "" || m.Label != NoLabel }

func (m Mem) String() string {
	if m.Sym != "" {
		if m.GOT {
			return fmt.Sprintf("[rip+%s@GOT]", m.Sym)
		}
		return fmt.Sprintf("[rip+%s%+d]", m.Sym, m.Disp)
	}
	if m.Label != NoLabel {
		return fmt.Sprintf("[rip+L%d%+d]", m.Label, m.Disp)
	}
	s := "["
	if m.Base != NoReg {
		s += m.Base.String()
	}
	if m.Index != NoReg {
		if m.Base != NoReg {
			s += "+"
		}
		sc := m.Scale
		if sc == 0 {
			sc = 1
		}
		s += fmt.Sprintf("%s*%d", m.Index, sc)
	}
	if m.Disp != 0 || (m.Base == NoReg && m.Index == NoReg) {
		s += fmt.Sprintf("%+d", m.Disp)
	}
	return s + "]"
}

// BaseDisp returns [base + disp].
func BaseDisp(base Reg, disp int32) Mem {
	return Mem{Base: base, Index: NoReg, Scale: 1, Disp: disp, Label: NoLabel}
}

// SIB returns [base + index*scale + disp]. base may be NoReg.
func SIB(base, index Reg, scale uint8, disp int32) Mem {
	return Mem{Base: base, Index: index, Scale: scale, Disp: disp, Label: NoLabel}
}

// RIPSym returns [rip + sym + addend].
func RIPSym(sym string, addend int32) Mem {
	return Mem{Base: NoReg, Index: NoReg, Sym: sym, Disp: addend, Label: NoLabel}
}

// GOTSym returns [rip + GOT(sym)], the GOT slot holding sym's address.
func GOTSym(sym string) Mem {
	return Mem{Base: NoReg, Index: NoReg, Sym: sym, GOT: true, Label: NoLabel}
}

// RIPLabel returns [rip + label + disp].
func RIPLabel(l Label, disp int32) Mem {
	return Mem{Base: NoReg, Index: NoReg, Label: l, Disp: disp}
}

// OpKind is the kind of an Operand.
type OpKind uint8

const (
	KNone OpKind = iota
	KReg
	KImm
	KMem
)

// Operand is a register, immediate or memory operand.
type Operand struct {
	Kind OpKind
	Reg  Reg
	Imm  int64
	Mem  Mem
}

// R makes a register operand.
func R(r Reg) Operand { return Operand{Kind: KReg, Reg: r} }

// Imm makes an immediate operand.
func Imm(x int64) Operand { return Operand{Kind: KImm, Imm: x} }

// M makes a memory operand.
func M(m Mem) Operand { return Operand{Kind: KMem, Mem: m} }

func (o Operand) String() string {
	switch o.Kind {
	case KReg:
		return o.Reg.String()
	case KImm:
		return fmt.Sprint(o.Imm)
	case KMem:
		return o.Mem.String()
	}
	return "none"
}

// RelocKind is the kind of a symbol relocation in the code.
type RelocKind uint8

const (
	// RelPC32: write int32(S + Addend - P) at Off (P = address of Off).
	RelPC32 RelocKind = iota
	// RelGOTPC32: write int32(GOT(S) + Addend - P) at Off, where GOT(S) is
	// the address of the GOT slot holding S's address.
	RelGOTPC32
)

// Reloc is a relocation against a symbol, to be resolved by the linker.
type Reloc struct {
	Off    int
	Kind   RelocKind
	Sym    string
	Addend int64
}

func fitsInt8(x int64) bool  { return x >= -128 && x <= 127 }
func fitsInt32(x int64) bool { return x >= -1<<31 && x <= 1<<31-1 }

// FitsInt32 reports whether x is representable as a sign-extended imm32.
func FitsInt32(x int64) bool { return fitsInt32(x) }
