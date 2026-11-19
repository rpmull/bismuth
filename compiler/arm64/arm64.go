// Package arm64 encodes AArch64 (A64) machine code. The functions in
// insts.go each return one 32-bit instruction word; Asm (asm.go) collects
// them with labels for branches and relocations against symbols for the
// linker (ADRP-based PC-relative addressing and GOT loads).
//
// It covers the base integer, load/store, branch, exclusive/acquire-release
// and scalar floating point instructions the backend selects. Every encoder
// is checked against llvm-mc in arm64_test.go.
package arm64

import "fmt"

// Reg is a general-purpose register. X0..X30 are 0..30. Register number 31
// means the zero register or the stack pointer depending on the
// instruction; the two are distinct values here so that encoders can check
// which one an operand position accepts.
type Reg uint8

const (
	X0 Reg = iota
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
	X16
	X17
	X18
	X19
	X20
	X21
	X22
	X23
	X24
	X25
	X26
	X27
	X28
	X29
	X30
	ZR // XZR / WZR
	SP // SP / WSP
)

// Aliases from the procedure call standard.
const (
	IP0 = X16 // intra-procedure-call scratch (linker veneers, our scratch)
	IP1 = X17
	FP  = X29 // frame pointer
	LR  = X30 // link register
)

// enc returns the 5-bit field value of r.
func (r Reg) enc() uint32 {
	if r > SP {
		panic(fmt.Sprintf("arm64: bad register %d", r))
	}
	if r >= ZR {
		return 31
	}
	return uint32(r)
}

// Name returns the register's name at the given size (4: w, 8: x).
func (r Reg) Name(sz int) string {
	switch r {
	case ZR:
		if sz == 8 {
			return "xzr"
		}
		return "wzr"
	case SP:
		if sz == 8 {
			return "sp"
		}
		return "wsp"
	}
	if sz == 8 {
		return fmt.Sprintf("x%d", r)
	}
	return fmt.Sprintf("w%d", r)
}

func (r Reg) String() string { return r.Name(8) }

// VReg is a SIMD / floating point register V0..V31.
type VReg uint8

func (v VReg) enc() uint32 {
	if v > 31 {
		panic(fmt.Sprintf("arm64: bad vector register %d", v))
	}
	return uint32(v)
}

// Name returns the scalar name at the given size (2: h, 4: s, 8: d, 16: q).
func (v VReg) Name(sz int) string {
	p := map[int]string{1: "b", 2: "h", 4: "s", 8: "d", 16: "q"}[sz]
	return fmt.Sprintf("%s%d", p, v)
}

func (v VReg) String() string { return v.Name(8) }

// Cond is a condition code. Inverting a condition flips its low bit.
type Cond uint8

const (
	EQ Cond = iota // equal
	NE             // not equal
	HS             // unsigned >= (carry set)
	LO             // unsigned <
	MI             // negative (float: less than, ordered)
	PL             // positive or zero
	VS             // overflow (float: unordered)
	VC             // no overflow (float: ordered)
	HI             // unsigned >
	LS             // unsigned <= (float: less or equal, ordered)
	GE             // signed >=
	LT             // signed <
	GT             // signed >
	LE             // signed <=
	AL             // always
	NV
)

var condNames = [...]string{"eq", "ne", "hs", "lo", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"}

func (c Cond) String() string { return condNames[c&15] }

// Invert returns the negated condition.
func (c Cond) Invert() Cond { return c ^ 1 }

// Shift is the shift applied to the second register of an arithmetic or
// logical instruction.
type Shift uint8

const (
	LSL Shift = iota
	LSR
	ASR
	ROR
)

var shiftNames = [...]string{"lsl", "lsr", "asr", "ror"}

func (s Shift) String() string { return shiftNames[s&3] }

// Extend selects the extension of a register offset (loads and stores) or
// of the second operand of an extended-register add/sub.
type Extend uint8

const (
	UXTB Extend = iota
	UXTH
	UXTW
	UXTX
	SXTB
	SXTH
	SXTW
	SXTX
)

var extendNames = [...]string{"uxtb", "uxth", "uxtw", "uxtx", "sxtb", "sxth", "sxtw", "sxtx"}

func (e Extend) String() string { return extendNames[e&7] }

// Label identifies a position in the code.
type Label int32

// NoLabel is the zero value meaning "no label".
const NoLabel Label = -1

// RelocKind is the kind of a code relocation against a symbol.
type RelocKind uint8

const (
	// RelAdrPage: ADRP's 21-bit immediate = Page(S+A) - Page(P).
	RelAdrPage RelocKind = iota
	// RelAddLo12: ADD's 12-bit immediate = (S+A) & 0xfff.
	RelAddLo12
	// RelLdstLo12: a load/store's scaled 12-bit offset = ((S+A) & 0xfff) >>
	// size, where size comes from the instruction.
	RelLdstLo12
	// RelGotPage: ADRP to the page of S's GOT slot.
	RelGotPage
	// RelGotLo12: LDR Xt's offset to S's GOT slot (scaled by 8).
	RelGotLo12
	// RelCall26: BL/B's 26-bit word offset to S+A.
	RelCall26
)

var relocNames = [...]string{"adr_page", "add_lo12", "ldst_lo12", "got_page", "got_lo12", "call26"}

func (k RelocKind) String() string { return relocNames[k] }

// IsGOT reports whether the relocation refers to S's GOT slot rather than S.
func (k RelocKind) IsGOT() bool { return k == RelGotPage || k == RelGotLo12 }

// Reloc is a relocation at byte offset Off of the code, to be resolved by
// the linker with Apply.
type Reloc struct {
	Off    int
	Kind   RelocKind
	Sym    string
	Addend int64
}

// Apply patches the instruction at code[r.Off:] for the relocation, where
// P is the instruction's address and S the address of the symbol (or of its
// GOT slot for the GOT kinds).
func Apply(code []byte, r Reloc, P, S int64) error {
	w := uint32(code[r.Off]) | uint32(code[r.Off+1])<<8 | uint32(code[r.Off+2])<<16 | uint32(code[r.Off+3])<<24
	x := S + r.Addend
	switch r.Kind {
	case RelAdrPage, RelGotPage:
		d := (x &^ 0xfff) - (P &^ 0xfff)
		d >>= 12
		if d < -1<<20 || d >= 1<<20 {
			return fmt.Errorf("arm64: ADRP to %s out of range", r.Sym)
		}
		w = w&^(3<<29|0x7ffff<<5) | uint32(d&3)<<29 | uint32((d>>2)&0x7ffff)<<5
	case RelAddLo12:
		w = w&^(0xfff<<10) | uint32(x&0xfff)<<10
	case RelLdstLo12, RelGotLo12:
		size := w >> 30
		if w&(1<<26) != 0 && w&(1<<23) != 0 && size == 0 { // 128-bit SIMD&FP load/store
			size = 4
		}
		lo := x & 0xfff
		if lo&(1<<size-1) != 0 {
			return fmt.Errorf("arm64: misaligned low-12 offset to %s", r.Sym)
		}
		w = w&^(0xfff<<10) | uint32(lo>>size)<<10
	case RelCall26:
		d := x - P
		if d&3 != 0 || d < -1<<27 || d >= 1<<27 {
			return fmt.Errorf("arm64: branch to %s out of range", r.Sym)
		}
		w = w&^0x3ffffff | uint32(d>>2)&0x3ffffff
	default:
		return fmt.Errorf("arm64: unknown relocation kind %d", r.Kind)
	}
	code[r.Off] = byte(w)
	code[r.Off+1] = byte(w >> 8)
	code[r.Off+2] = byte(w >> 16)
	code[r.Off+3] = byte(w >> 24)
	return nil
}
