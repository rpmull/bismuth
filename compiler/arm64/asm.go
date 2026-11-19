package arm64

import (
	"encoding/binary"
	"fmt"
)

// Asm accumulates A64 machine code. Instructions are appended with Emit
// (taking a word from the encoders in insts.go) or with the label and
// symbol helpers below, which record fixups resolved by Finish (labels) or
// by the linker (symbol relocations).
type Asm struct {
	buf    []byte
	labels []int // label -> offset, -1 while unbound
	fixups []fixup
	diffs  []labelDiff
	relocs []Reloc
	err    error
}

type fixKind uint8

const (
	fixB26   fixKind = iota // B / BL
	fixB19                  // B.cond, CBZ, CBNZ
	fixAdr21                // ADR
)

type fixup struct {
	pos   int
	kind  fixKind
	label Label
}

type labelDiff struct {
	pos          int
	target, base Label
}

// New returns an empty assembler.
func New() *Asm { return &Asm{} }

// Len is the current code size in bytes.
func (a *Asm) Len() int { return len(a.buf) }

// Emit appends one instruction word.
func (a *Asm) Emit(w uint32) {
	a.buf = binary.LittleEndian.AppendUint32(a.buf, w)
}

// Word32 appends a 32-bit data word.
func (a *Asm) Word32(w uint32) { a.Emit(w) }

// NewLabel creates an unbound label.
func (a *Asm) NewLabel() Label {
	a.labels = append(a.labels, -1)
	return Label(len(a.labels) - 1)
}

// Bind binds l to the current position.
func (a *Asm) Bind(l Label) {
	if a.labels[l] >= 0 {
		a.fail(fmt.Errorf("arm64: label %d bound twice", l))
		return
	}
	a.labels[l] = len(a.buf)
}

// LabelOffset returns the offset a label is bound to (after Finish, or
// once bound).
func (a *Asm) LabelOffset(l Label) int { return a.labels[l] }

// Align pads with NOPs to a multiple of n bytes (n a multiple of 4).
func (a *Asm) Align(n int) {
	for len(a.buf)%n != 0 {
		a.Emit(Nop)
	}
}

func (a *Asm) fail(err error) {
	if a.err == nil {
		a.err = err
	}
}

func (a *Asm) fix(kind fixKind, l Label, w uint32) {
	a.fixups = append(a.fixups, fixup{pos: len(a.buf), kind: kind, label: l})
	a.Emit(w)
}

// BLabel emits B to a label.
func (a *Asm) BLabel(l Label) { a.fix(fixB26, l, B(0)) }

// BLLabel emits BL to a label.
func (a *Asm) BLLabel(l Label) { a.fix(fixB26, l, BL(0)) }

// BCondLabel emits B.cond to a label.
func (a *Asm) BCondLabel(c Cond, l Label) { a.fix(fixB19, l, BCond(c, 0)) }

// CbzLabel / CbnzLabel emit compare-and-branch to a label.
func (a *Asm) CbzLabel(sz int, rt Reg, l Label)  { a.fix(fixB19, l, Cbz(sz, rt, 0)) }
func (a *Asm) CbnzLabel(sz int, rt Reg, l Label) { a.fix(fixB19, l, Cbnz(sz, rt, 0)) }

// AdrLabel emits ADR rd, label (within ±1 MB).
func (a *Asm) AdrLabel(rd Reg, l Label) { a.fix(fixAdr21, l, Adr(rd, 0)) }

// LabelDiff32 emits the 32-bit difference target - base (for jump tables).
func (a *Asm) LabelDiff32(target, base Label) {
	a.diffs = append(a.diffs, labelDiff{pos: len(a.buf), target: target, base: base})
	a.Emit(0)
}

// Reloc emits w with a relocation of the given kind against sym+addend.
func (a *Asm) Reloc(w uint32, kind RelocKind, sym string, addend int64) {
	a.relocs = append(a.relocs, Reloc{Off: len(a.buf), Kind: kind, Sym: sym, Addend: addend})
	a.Emit(w)
}

// AddrOf emits ADRP rd, sym; ADD rd, rd, :lo12:sym (the address of sym+addend).
func (a *Asm) AddrOf(rd Reg, sym string, addend int64) {
	a.Reloc(Adrp(rd, 0), RelAdrPage, sym, addend)
	a.Reloc(AddImm(ADD, 8, rd, rd, 0), RelAddLo12, sym, addend)
}

// LoadGOT emits ADRP rd, :got:sym; LDR rd, [rd, :got_lo12:sym].
func (a *Asm) LoadGOT(rd Reg, sym string) {
	a.Reloc(Adrp(rd, 0), RelGotPage, sym, 0)
	a.Reloc(LdStImm(LDRX, rd.Num(), rd, 0), RelGotLo12, sym, 0)
}

// LoadSym emits ADRP base, sym; op t, [base, :lo12:sym+addend] (a load or
// store of a symbol's contents; base is a scratch GPR).
func (a *Asm) LoadSym(op MemOp, t uint32, base Reg, sym string, addend int64) {
	a.Reloc(Adrp(base, 0), RelAdrPage, sym, addend)
	a.Reloc(LdStImm(op, t, base, 0), RelLdstLo12, sym, addend)
}

// Finish resolves label references and returns the code and the symbol
// relocations for the linker.
func (a *Asm) Finish() ([]byte, []Reloc, error) {
	if a.err != nil {
		return nil, nil, a.err
	}
	le := binary.LittleEndian
	for _, f := range a.fixups {
		t := a.labels[f.label]
		if t < 0 {
			return nil, nil, fmt.Errorf("arm64: unbound label %d", f.label)
		}
		off := int64(t - f.pos)
		w := le.Uint32(a.buf[f.pos:])
		switch f.kind {
		case fixB26:
			if off < -1<<27 || off >= 1<<27 {
				return nil, nil, fmt.Errorf("arm64: branch out of range")
			}
			w |= uint32(off>>2) & 0x3ffffff
		case fixB19:
			if off < -1<<20 || off >= 1<<20 {
				return nil, nil, fmt.Errorf("arm64: conditional branch out of range (%d bytes)", off)
			}
			w |= (uint32(off>>2) & 0x7ffff) << 5
		case fixAdr21:
			if off < -1<<20 || off >= 1<<20 {
				return nil, nil, fmt.Errorf("arm64: adr out of range")
			}
			w |= uint32(off&3)<<29 | uint32((off>>2)&0x7ffff)<<5
		}
		le.PutUint32(a.buf[f.pos:], w)
	}
	for _, d := range a.diffs {
		t, b := a.labels[d.target], a.labels[d.base]
		if t < 0 || b < 0 {
			return nil, nil, fmt.Errorf("arm64: unbound label in jump table")
		}
		le.PutUint32(a.buf[d.pos:], uint32(int32(t-b)))
	}
	return a.buf, a.relocs, nil
}
