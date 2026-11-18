package x86

import (
	"fmt"
	"sort"
)

// Asm accumulates machine code. Instructions are appended by the methods in
// insts.go. Jumps to labels are emitted in their long form first and shrunk
// to rel8 form by Finish where the displacement allows.
type Asm struct {
	buf    []byte
	labels []int // label -> offset, -1 while unbound

	items  []item     // jumps and alignment directives, in offset order
	fixups []ripFixup // rel32 references to labels (RIP-relative operands, calls)
	diffs  []labelDiff
	relocs []Reloc

	finished bool
	err      error
}

type itemKind uint8

const (
	itemJmp itemKind = iota
	itemJcc
	itemAlign
)

type item struct {
	kind  itemKind
	pos   int // offset of the instruction / padding in buf
	cond  Cond
	label Label
	short bool
	align int // for itemAlign
	// assigned during layout
	newPos int
}

func (it *item) oldSize() int {
	switch it.kind {
	case itemJmp:
		return 5
	case itemJcc:
		return 6
	}
	return 0 // alignment padding is not present in buf
}

func (it *item) maxSize() int {
	switch it.kind {
	case itemJmp:
		if it.short {
			return 2
		}
		return 5
	case itemJcc:
		if it.short {
			return 2
		}
		return 6
	}
	return it.align - 1
}

type ripFixup struct {
	pos    int // offset of the 4-byte displacement
	end    int // offset of the end of the instruction
	label  Label
	addend int64
}

type labelDiff struct {
	pos          int // offset of the 4-byte value
	target, base Label
}

// New returns an empty assembler.
func New() *Asm { return &Asm{} }

// Len is the current code size (before jump relaxation).
func (a *Asm) Len() int { return len(a.buf) }

// NewLabel creates an unbound label.
func (a *Asm) NewLabel() Label {
	a.labels = append(a.labels, -1)
	return Label(len(a.labels) - 1)
}

// Bind binds l to the current position.
func (a *Asm) Bind(l Label) {
	if a.labels[l] >= 0 {
		a.setErr(fmt.Errorf("x86: label %d bound twice", l))
	}
	a.labels[l] = len(a.buf)
}

// Bound reports whether l has been bound.
func (a *Asm) Bound(l Label) bool { return a.labels[l] >= 0 }

func (a *Asm) setErr(err error) {
	if a.err == nil {
		a.err = err
	}
}

// Err returns the first encoding error, if any.
func (a *Asm) Err() error { return a.err }

func (a *Asm) byte1(b ...byte) { a.buf = append(a.buf, b...) }

func (a *Asm) imm(size int, x int64) {
	switch size {
	case 1:
		a.buf = append(a.buf, byte(x))
	case 2:
		a.buf = append(a.buf, byte(x), byte(x>>8))
	case 4:
		a.buf = append(a.buf, byte(x), byte(x>>8), byte(x>>16), byte(x>>24))
	case 8:
		for i := 0; i < 8; i++ {
			a.buf = append(a.buf, byte(x>>(8*i)))
		}
	}
}

// Align pads with NOPs to a multiple of n (a power of two) bytes.
func (a *Asm) Align(n int) {
	if n <= 1 {
		return
	}
	a.items = append(a.items, item{kind: itemAlign, pos: len(a.buf), align: n})
}

// Jmp emits an unconditional jump to l.
func (a *Asm) Jmp(l Label) {
	a.items = append(a.items, item{kind: itemJmp, pos: len(a.buf), label: l})
	a.byte1(0xE9, 0, 0, 0, 0)
}

// Jcc emits a conditional jump to l.
func (a *Asm) Jcc(c Cond, l Label) {
	a.items = append(a.items, item{kind: itemJcc, pos: len(a.buf), label: l, cond: c})
	a.byte1(0x0F, 0x80|byte(c), 0, 0, 0, 0)
}

// CallLabel emits a direct call to a label (rel32).
func (a *Asm) CallLabel(l Label) {
	a.byte1(0xE8)
	a.fixups = append(a.fixups, ripFixup{pos: len(a.buf), end: len(a.buf) + 4, label: l})
	a.imm(4, 0)
}

// CallSym emits a direct call rel32 to a symbol (resolved by the linker).
func (a *Asm) CallSym(sym string) {
	a.byte1(0xE8)
	a.relocs = append(a.relocs, Reloc{Off: len(a.buf), Kind: RelPC32, Sym: sym, Addend: -4})
	a.imm(4, 0)
}

// LabelDiff32 emits a 4-byte little-endian value target-base (both labels),
// used for position-independent jump tables.
func (a *Asm) LabelDiff32(target, base Label) {
	a.diffs = append(a.diffs, labelDiff{pos: len(a.buf), target: target, base: base})
	a.imm(4, 0)
}

// Bytes appends raw bytes.
func (a *Asm) Bytes(b ...byte) { a.byte1(b...) }

// Finish performs jump relaxation and resolves label references. It returns
// the code and the symbol relocations. After Finish, LabelOffset reports
// final label positions.
func (a *Asm) Finish() ([]byte, []Reloc, error) {
	if a.err != nil {
		return nil, nil, a.err
	}
	if a.finished {
		return a.buf, a.relocs, nil
	}
	for i, p := range a.labels {
		if p < 0 {
			// Unused labels are fine; referenced ones are checked below.
			_ = i
		}
	}
	checkLabel := func(l Label) error {
		if l < 0 || int(l) >= len(a.labels) || a.labels[l] < 0 {
			return fmt.Errorf("x86: reference to unbound label %d", l)
		}
		return nil
	}
	for _, it := range a.items {
		if it.kind != itemAlign {
			if err := checkLabel(it.label); err != nil {
				return nil, nil, err
			}
		}
	}
	for _, f := range a.fixups {
		if err := checkLabel(f.label); err != nil {
			return nil, nil, err
		}
	}
	for _, d := range a.diffs {
		if err := checkLabel(d.target); err != nil {
			return nil, nil, err
		}
		if err := checkLabel(d.base); err != nil {
			return nil, nil, err
		}
	}

	items := a.items
	// newPos maps an old offset to its offset assuming every item has the
	// size given by sizeOf. delta[i] is the cumulative growth (new-old)
	// contributed by items[0..i-1].
	n := len(items)
	delta := make([]int, n+1)
	recompute := func(sizeOf func(it *item) int) {
		for i := range items {
			delta[i+1] = delta[i] + sizeOf(&items[i]) - items[i].oldSize()
		}
	}
	// mapPos maps an old offset: items at pos < old contribute; for items
	// at exactly old, an alignment item counts (padding precedes the code
	// at that offset) while jumps do not (the label precedes the jump).
	mapPos := func(old int) int {
		// first index with pos > old, or pos == old and not align
		i := sort.Search(n, func(i int) bool {
			it := &items[i]
			if it.pos != old {
				return it.pos > old
			}
			return it.kind != itemAlign
		})
		return old + delta[i]
	}
	recompute((*item).maxSize)
	for changed := true; changed; {
		changed = false
		for i := range items {
			it := &items[i]
			if it.kind == itemAlign || it.short {
				continue
			}
			start := it.pos + delta[i] // new position of this jump
			// align items at the same pos come before the jump
			target := mapPos(a.labels[it.label])
			d := target - (start + 2)
			if fitsInt8(int64(d)) {
				it.short = true
				changed = true
			}
		}
		recompute((*item).maxSize)
	}
	// Final layout: compute exact alignment padding sequentially.
	cur := 0 // cumulative growth
	for i := range items {
		it := &items[i]
		it.newPos = it.pos + cur
		sz := 0
		switch it.kind {
		case itemAlign:
			sz = (it.align - it.newPos%it.align) % it.align
		default:
			sz = it.maxSize()
		}
		delta[i] = cur
		cur += sz - it.oldSize()
	}
	delta[n] = cur
	// delta[i] is now growth before item i; rebuild mapPos with that.
	mapFinal := func(old int) int {
		i := sort.Search(n, func(i int) bool {
			it := &items[i]
			if it.pos != old {
				return it.pos > old
			}
			return it.kind != itemAlign
		})
		return old + delta[i]
	}
	out := make([]byte, 0, len(a.buf)+cur)
	prev := 0
	for i := range items {
		it := &items[i]
		out = append(out, a.buf[prev:it.pos]...)
		prev = it.pos + it.oldSize()
		target := 0
		if it.kind != itemAlign {
			target = mapFinal(a.labels[it.label])
		}
		switch it.kind {
		case itemAlign:
			sz := (it.align - len(out)%it.align) % it.align
			out = appendNops(out, sz)
		case itemJmp:
			if it.short {
				out = append(out, 0xEB, byte(int8(target-(len(out)+2))))
			} else {
				d := target - (len(out) + 5)
				out = append(out, 0xE9, byte(d), byte(d>>8), byte(d>>16), byte(d>>24))
			}
		case itemJcc:
			if it.short {
				d := target - (len(out) + 2)
				if !fitsInt8(int64(d)) {
					return nil, nil, fmt.Errorf("x86: internal error: short jump out of range")
				}
				out = append(out, 0x70|byte(it.cond), byte(int8(d)))
			} else {
				d := target - (len(out) + 6)
				out = append(out, 0x0F, 0x80|byte(it.cond), byte(d), byte(d>>8), byte(d>>16), byte(d>>24))
			}
		}
	}
	out = append(out, a.buf[prev:]...)
	put32 := func(pos int, v int64) {
		out[pos] = byte(v)
		out[pos+1] = byte(v >> 8)
		out[pos+2] = byte(v >> 16)
		out[pos+3] = byte(v >> 24)
	}
	for _, f := range a.fixups {
		pos, end := mapFinal(f.pos), mapFinal(f.end)
		// f.end may coincide with a following jump/align; the instruction
		// end is pos + (old end - old pos) because instructions are not resized.
		end = pos + (f.end - f.pos)
		put32(pos, int64(mapFinal(a.labels[f.label])-end)+f.addend)
	}
	for _, d := range a.diffs {
		put32(mapFinal(d.pos), int64(mapFinal(a.labels[d.target])-mapFinal(a.labels[d.base])))
	}
	for i := range a.relocs {
		a.relocs[i].Off = mapFinal(a.relocs[i].Off)
	}
	for i, p := range a.labels {
		if p >= 0 {
			a.labels[i] = mapFinal(p)
		}
	}
	a.buf = out
	a.items = nil
	a.fixups = nil
	a.diffs = nil
	a.finished = true
	return a.buf, a.relocs, nil
}

// LabelOffset returns the offset of a bound label (final after Finish).
func (a *Asm) LabelOffset(l Label) int { return a.labels[l] }

// Recommended multi-byte NOP sequences.
var nops = [][]byte{
	{},
	{0x90},
	{0x66, 0x90},
	{0x0F, 0x1F, 0x00},
	{0x0F, 0x1F, 0x40, 0x00},
	{0x0F, 0x1F, 0x44, 0x00, 0x00},
	{0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00},
	{0x0F, 0x1F, 0x80, 0x00, 0x00, 0x00, 0x00},
	{0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00},
	{0x66, 0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00},
}

func appendNops(b []byte, n int) []byte {
	for n > 0 {
		k := n
		if k > 9 {
			k = 9
		}
		b = append(b, nops[k]...)
		n -= k
	}
	return b
}

// Nop emits n bytes of NOP instructions.
func (a *Asm) Nop(n int) { a.buf = appendNops(a.buf, n) }
