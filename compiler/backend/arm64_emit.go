package backend

import (
	"fmt"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/arm64"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// The AArch64 frame, from high to low addresses:
//
//	incoming stack arguments          <- CFA (sp at entry)
//	callee-saved X19..X28, D8..D15    (saveArea bytes, at x29+16)
//	x29, x30 (the frame record)       <- x29
//	stack slots (locals, spills)
//	outgoing stack arguments          <- sp
//
// With slots aligned above 16 bytes, the prologue rounds sp down to that
// alignment after reserving the locals (sp-relative slot offsets are then
// aligned too); the epilogue restores sp from x29 as usual.
//
// A leaf function without slots or saved registers keeps no frame.

type a64emitter struct {
	a        *arm64.Asm
	ms       *modState
	mf       *mfunc
	frame    bool
	saved    []vreg
	saveArea int64
	locals   int64
	realign  int64 // > 16: the prologue aligns sp down to this for over-aligned slots
	labels   map[*mblock]arm64.Label
	cbz      *inst // the compare with zero the current block's branch tests, if it is folded into cbz/cbnz
	tables   []a64JumpTable
	dbg      *fnDebug // debug information, or nil
}

type a64JumpTable struct {
	label   arm64.Label
	targets []arm64.Label
}

const (
	a64IP0 = arm64.IP0
	a64IP1 = arm64.IP1
)

func (e *a64emitter) layoutFrame(used physRegs) error {
	mf := e.mf
	for _, r := range a64CalleeSavedGPR {
		if used[r] {
			e.saved = append(e.saved, r)
		}
	}
	for _, r := range a64CalleeSavedFPR {
		if used[r] {
			e.saved = append(e.saved, r)
		}
	}
	e.saveArea = (int64(len(e.saved))*8 + 15) &^ 15
	off := (mf.outArg + 15) &^ 15
	idx := make([]int, len(mf.slots))
	for i := range idx {
		idx[i] = i
	}
	sort.SliceStable(idx, func(i, j int) bool { return mf.slots[idx[i]].align > mf.slots[idx[j]].align })
	for _, i := range idx {
		s := &mf.slots[i]
		off = (off + s.align - 1) &^ (s.align - 1)
		s.off = off
		off += s.size
	}
	e.locals = (off + 15) &^ 15
	if e.locals >= 1<<24 {
		return a64Unsupported("stack frame of %d bytes", e.locals)
	}
	e.frame = mf.hasCall || len(e.saved) > 0 || e.locals > 0
	if a := mf.maxAlign(); a > 16 {
		// Slots are laid out from sp, so aligning sp aligns them; incoming
		// arguments are reached through x29 and the epilogue restores sp
		// from x29.
		e.realign = a
	}
	return nil
}

func (e *a64emitter) gpr(r vreg) arm64.Reg {
	switch {
	case r == a64ZR:
		return arm64.ZR
	case r == a64SP:
		return arm64.SP
	case r >= 0 && r < a64SP:
		return arm64.Reg(r)
	}
	panic(fmt.Sprintf("backend: %v is not an allocated AArch64 GPR in %s", r, e.mf.name))
}

func (e *a64emitter) fpr(r vreg) arm64.VReg {
	if r >= a64V0 && r < a64ZR {
		return arm64.VReg(r - a64V0)
	}
	panic(fmt.Sprintf("backend: %v is not an allocated AArch64 FP register in %s", r, e.mf.name))
}

func isFPR(r vreg) bool { return r >= a64V0 && r < a64ZR }

// num returns the transfer register number for loads and stores.
func (e *a64emitter) num(r vreg) uint32 {
	if isFPR(r) {
		return e.fpr(r).Num()
	}
	return e.gpr(r).Num()
}

// movImm materializes a 64-bit (or 32-bit) constant with the fewest
// instructions among MOVZ/MOVN + MOVK and a logical immediate.
func (e *a64emitter) movImm(sz int, rd arm64.Reg, x uint64) {
	a := e.a
	if sz == 4 {
		x &= 0xffffffff
	}
	n := sz / 2 // 16-bit chunks
	chunk := func(x uint64, i int) uint16 { return uint16(x >> (16 * i)) }
	zeros, ones := 0, 0
	for i := 0; i < n; i++ {
		switch chunk(x, i) {
		case 0:
			zeros++
		case 0xffff:
			ones++
		}
	}
	if zeros < n-1 && ones < n-1 && arm64.CanLogicImm(x, sz) {
		a.Emit(arm64.LogicImm(arm64.ORR, sz, rd, arm64.ZR, x))
		return
	}
	if ones > zeros {
		// MOVN for the first chunk that isn't all ones, MOVK the rest
		first := true
		for i := 0; i < n; i++ {
			c := chunk(x, i)
			if c == 0xffff {
				continue
			}
			if first {
				a.Emit(arm64.MoveWide(arm64.MOVN, sz, rd, ^c, uint(i)))
				first = false
			} else {
				a.Emit(arm64.MoveWide(arm64.MOVK, sz, rd, c, uint(i)))
			}
		}
		if first {
			a.Emit(arm64.MoveWide(arm64.MOVN, sz, rd, 0, 0))
		}
		return
	}
	first := true
	for i := 0; i < n; i++ {
		c := chunk(x, i)
		if c == 0 {
			continue
		}
		if first {
			a.Emit(arm64.MoveWide(arm64.MOVZ, sz, rd, c, uint(i)))
			first = false
		} else {
			a.Emit(arm64.MoveWide(arm64.MOVK, sz, rd, c, uint(i)))
		}
	}
	if first {
		a.Emit(arm64.MoveWide(arm64.MOVZ, sz, rd, 0, 0))
	}
}

// addImm emits rd = rn + x for any x, using IP0 when x doesn't fit.
func (e *a64emitter) addImm(rd, rn arm64.Reg, x int64) {
	a := e.a
	switch {
	case x == 0 && rd == rn:
	case arm64.CanAddImm(x):
		a.Emit(arm64.AddImm(arm64.ADD, 8, rd, rn, x))
	case arm64.CanAddImm(-x):
		a.Emit(arm64.AddImm(arm64.SUB, 8, rd, rn, -x))
	case x > 0 && x < 1<<24:
		a.Emit(arm64.AddImm(arm64.ADD, 8, rd, rn, x&^0xfff))
		a.Emit(arm64.AddImm(arm64.ADD, 8, rd, rd, x&0xfff))
	case x < 0 && -x < 1<<24:
		a.Emit(arm64.AddImm(arm64.SUB, 8, rd, rn, (-x)&^0xfff))
		a.Emit(arm64.AddImm(arm64.SUB, 8, rd, rd, (-x)&0xfff))
	default:
		e.movImm(8, a64IP0, uint64(x))
		if rn == arm64.SP || rd == arm64.SP {
			a.Emit(arm64.AddExt(arm64.ADD, 8, rd, rn, a64IP0, arm64.UXTX, 0))
		} else {
			a.Emit(arm64.AddReg(arm64.ADD, 8, rd, rn, a64IP0, arm64.LSL, 0))
		}
	}
}

// symAligned reports whether sym+disp is aligned to n bytes, so that a
// load or store can use the scaled :lo12: form.
func (e *a64emitter) symAligned(sym string, disp, n int64) bool {
	align := int64(16)
	if sym != poolSym {
		g := e.ms.globals[sym]
		if g == nil {
			return false
		}
		align = g.Align
	}
	return align >= n && disp%n == 0
}

// base resolves a non-symbol memory operand to a base register and offset.
func (e *a64emitter) base(o opnd) (arm64.Reg, int64) {
	switch o.frame {
	case fSlot:
		return arm64.SP, e.mf.slots[o.slot].off + o.disp
	case fOutArg:
		return arm64.SP, o.disp
	case fInArg:
		if !e.frame {
			return arm64.SP, o.disp // a leaf without a frame: sp is the CFA
		}
		return arm64.FP, 16 + e.saveArea + o.disp
	}
	return e.gpr(o.base), o.disp
}

// ldst emits a load or store of transfer register t with memory operand o.
func (e *a64emitter) ldst(op arm64.MemOp, t uint32, o opnd) {
	a := e.a
	n := int64(1) << op.Scale()
	if o.sym != "" {
		if e.symAligned(o.sym, o.disp, n) {
			a.LoadSym(op, t, a64IP0, o.sym, o.disp)
			return
		}
		a.AddrOf(a64IP0, o.sym, o.disp)
		a.Emit(arm64.LdStImm(op, t, a64IP0, 0))
		return
	}
	b, off := e.base(o)
	if o.index != noReg {
		x := e.gpr(o.index)
		if off != 0 {
			e.addImm(a64IP0, b, off)
			b = a64IP0
		}
		switch int64(o.scale) {
		case 1:
			a.Emit(arm64.LdStReg(op, t, b, x, arm64.UXTX, false))
		case n:
			a.Emit(arm64.LdStReg(op, t, b, x, arm64.UXTX, true))
		default:
			panic("backend: bad index scale")
		}
		return
	}
	switch {
	case arm64.CanLdStImm(op, off):
		a.Emit(arm64.LdStImm(op, t, b, off))
	case arm64.CanLdStUnscaled(off):
		a.Emit(arm64.LdStUnscaled(op, t, b, off))
	default:
		e.movImm(8, a64IP0, uint64(off))
		a.Emit(arm64.LdStReg(op, t, b, a64IP0, arm64.UXTX, false))
	}
}

func loadOp(fp bool, n uint8) arm64.MemOp {
	if fp {
		if n == 4 {
			return arm64.LDRS
		}
		return arm64.LDRD
	}
	return map[uint8]arm64.MemOp{1: arm64.LDRB, 2: arm64.LDRH, 4: arm64.LDRW, 8: arm64.LDRX}[n]
}

func storeOp(fp bool, n uint8) arm64.MemOp {
	if fp {
		if n == 4 {
			return arm64.STRS
		}
		return arm64.STRD
	}
	return map[uint8]arm64.MemOp{1: arm64.STRB, 2: arm64.STRH, 4: arm64.STRW, 8: arm64.STRX}[n]
}

func (e *a64emitter) prologue() {
	if !e.frame {
		return
	}
	a := e.a
	a.Emit(arm64.LdStPair(false, false, arm64.PairPre, arm64.FP.Num(), arm64.LR.Num(), arm64.SP, -(16 + e.saveArea)))
	a.Emit(arm64.MovSP(arm64.FP, arm64.SP))
	e.saves(false)
	switch {
	case e.realign > 0:
		e.addImm(a64IP0, arm64.SP, -e.locals)
		a.Emit(arm64.LogicImm(arm64.AND, 8, arm64.SP, a64IP0, uint64(-e.realign)))
	case e.locals > 0:
		e.addImm(arm64.SP, arm64.SP, -e.locals)
	}
}

// saves stores (or reloads) the callee-saved registers above the frame
// record, in pairs where two of the same file are adjacent.
func (e *a64emitter) saves(load bool) {
	a := e.a
	for i := 0; i < len(e.saved); {
		r := e.saved[i]
		off := 16 + int64(8*i)
		if i+1 < len(e.saved) && isFPR(e.saved[i+1]) == isFPR(r) {
			a.Emit(arm64.LdStPair(load, isFPR(r), arm64.PairOffset, e.num(r), e.num(e.saved[i+1]), arm64.SP, off))
			i += 2
			continue
		}
		op := arm64.STRX
		if isFPR(r) {
			op = arm64.STRD
			if load {
				op = arm64.LDRD
			}
		} else if load {
			op = arm64.LDRX
		}
		a.Emit(arm64.LdStImm(op, e.num(r), arm64.SP, off))
		i++
	}
}

func (e *a64emitter) epilogue() {
	a := e.a
	if e.frame {
		if e.locals > 0 {
			a.Emit(arm64.MovSP(arm64.SP, arm64.FP))
		}
		e.saves(true)
		a.Emit(arm64.LdStPair(true, false, arm64.PairPost, arm64.FP.Num(), arm64.LR.Num(), arm64.SP, 16+e.saveArea))
	}
	a.Emit(arm64.Ret(arm64.LR))
}

func (e *a64emitter) emitFunc(funcLabel arm64.Label, used physRegs) error {
	a := e.a
	mf := e.mf
	if err := e.layoutFrame(used); err != nil {
		return err
	}
	e.labels = map[*mblock]arm64.Label{}
	var emitted []*mblock
	for _, b := range mf.blocks {
		if len(b.insts) == 0 && b.term.kind == tJmp && resolve(b) != b {
			continue
		}
		emitted = append(emitted, b)
		e.labels[b] = a.NewLabel()
	}
	lbl := func(b *mblock) arm64.Label { return e.labels[resolve(b)] }
	a.Align(16)
	a.Bind(funcLabel)
	e.prologue()
	if e.dbg != nil {
		e.dbg.frameSize = 16 + e.saveArea + e.locals
		e.dbg.prologueDone()
	}
	start := resolve(mf.blocks[0])
	if len(emitted) == 0 || emitted[0] != start {
		a.BLabel(lbl(start))
	}
	for bi, b := range emitted {
		a.Bind(e.labels[b])
		e.dbg.block(b)
		insts := b.insts
		e.cbz = nil
		if n := len(insts); n > 0 && a64CbzCompare(insts[n-1], &b.term) {
			// cmp xN, #0; b.eq / b.ne -> cbz / cbnz xN
			e.cbz = insts[n-1]
			insts = insts[:n-1]
		}
		for _, in := range insts {
			e.dbg.line(in.pos)
			e.dbg.inst(in)
			e.inst(in)
		}
		var next *mblock
		if bi+1 < len(emitted) {
			next = emitted[bi+1]
		}
		e.dbg.endBlock(b)
		e.term(b, next, lbl)
	}
	for _, t := range e.tables {
		a.Bind(t.label)
		for _, tg := range t.targets {
			a.LabelDiff32(tg, t.label)
		}
	}
	e.tables = nil
	return nil
}

func (e *a64emitter) inst(in *inst) {
	a := e.a
	sz := int(in.sz)
	switch in.op {
	case mCopy:
		d, s := in.a.reg, in.b.reg
		if isFPR(d) {
			a.Emit(arm64.FP1(arm64.FMOV, 8, e.fpr(d), e.fpr(s)))
			return
		}
		if d == a64SP || s == a64SP {
			a.Emit(arm64.MovSP(e.gpr(d), e.gpr(s)))
			return
		}
		a.Emit(arm64.MovReg(8, e.gpr(d), e.gpr(s)))
	case mMov: // spill code: 8-byte moves between registers and stack slots
		if in.a.kind == oReg {
			e.ldst(loadOp(isFPR(in.a.reg), 8), e.num(in.a.reg), in.b)
		} else {
			e.ldst(storeOp(isFPR(in.b.reg), 8), e.num(in.b.reg), in.a)
		}
	case maMovImm:
		e.movImm(sz, e.gpr(in.a.reg), uint64(in.imm))
	case maALU:
		e.alu(in)
	case maMadd:
		d, n, m, ad := e.gpr(in.a.reg), e.gpr(in.b.reg), e.gpr(in.c.reg), e.gpr(in.d.reg)
		if in.sub == 1 {
			a.Emit(arm64.Msub(sz, d, n, m, ad))
		} else {
			a.Emit(arm64.Madd(sz, d, n, m, ad))
		}
	case maMulh:
		if in.sub == 1 {
			a.Emit(arm64.Smulh(e.gpr(in.a.reg), e.gpr(in.b.reg), e.gpr(in.c.reg)))
		} else {
			a.Emit(arm64.Umulh(e.gpr(in.a.reg), e.gpr(in.b.reg), e.gpr(in.c.reg)))
		}
	case maUnary:
		d, n := e.gpr(in.a.reg), e.gpr(in.b.reg)
		if in.sub == a64Neg {
			a.Emit(arm64.AddReg(arm64.SUB, sz, d, arm64.ZR, n, arm64.LSL, 0))
		} else {
			a.Emit(arm64.LogicReg(arm64.ORN, sz, d, arm64.ZR, n, arm64.LSL, 0))
		}
	case maExt:
		d, n := e.gpr(in.a.reg), e.gpr(in.b.reg)
		bitsN := int(in.imm)
		signed := in.sub == 1
		switch {
		case bitsN == 1 && !signed:
			a.Emit(arm64.LogicImm(arm64.AND, sz, d, n, 1))
		case bitsN == 1:
			a.Emit(arm64.Sbfx(sz, d, n, 0, 1))
		case bitsN >= 32 && signed && sz == 8:
			a.Emit(arm64.Sxt(8, d, n, 4))
		case bitsN >= 32:
			a.Emit(arm64.MovReg(4, d, n)) // a W write zero-extends
		case signed:
			a.Emit(arm64.Sxt(sz, d, n, bitsN/8))
		default:
			a.Emit(arm64.Uxt(4, d, n, bitsN/8))
		}
	case maCmp:
		n := e.gpr(in.b.reg)
		if in.c.kind == oImm {
			switch in.sub {
			case a64Tst:
				a.Emit(arm64.TstImm(sz, n, uint64(in.c.imm)))
			case a64Cmn:
				a.Emit(arm64.CmnImm(sz, n, in.c.imm))
			default:
				a.Emit(arm64.CmpImm(sz, n, in.c.imm))
			}
			return
		}
		m := e.gpr(in.c.reg)
		if in.sub == a64Tst {
			a.Emit(arm64.TstReg(sz, n, m))
		} else {
			a.Emit(arm64.CmpReg(sz, n, m))
		}
	case maCset:
		a.Emit(arm64.Cset(4, e.gpr(in.a.reg), a64Cond(in.cc)))
	case maCsel:
		if isFPR(in.a.reg) {
			a.Emit(arm64.Fcsel(sz, e.fpr(in.a.reg), e.fpr(in.b.reg), e.fpr(in.c.reg), a64Cond(in.cc)))
		} else {
			a.Emit(arm64.CondSel(arm64.CSEL, sz, e.gpr(in.a.reg), e.gpr(in.b.reg), e.gpr(in.c.reg), a64Cond(in.cc)))
		}
	case maLoad:
		e.ldst(loadOp(isFPR(in.a.reg), in.sz), e.num(in.a.reg), in.b)
	case maStore:
		e.ldst(storeOp(isFPR(in.b.reg), in.sz), e.num(in.b.reg), in.a)
	case maAddr:
		d := e.gpr(in.a.reg)
		if in.b.sym != "" {
			a.AddrOf(d, in.b.sym, in.b.disp)
			return
		}
		b, off := e.base(in.b)
		if off == 0 {
			if d != b {
				a.Emit(arm64.MovSP(d, b))
			}
			return
		}
		e.addImm(d, b, off)
	case maGOT:
		a.LoadGOT(e.gpr(in.a.reg), in.b.sym)
	case maFOp:
		a.Emit(arm64.FP2(arm64.FP2Op(in.sub), sz, e.fpr(in.a.reg), e.fpr(in.b.reg), e.fpr(in.c.reg)))
	case maFUn:
		a.Emit(arm64.FP1(arm64.FP1Op(in.sub), sz, e.fpr(in.a.reg), e.fpr(in.b.reg)))
	case maFCvt:
		a.Emit(arm64.Fcvt(sz, int(in.sz2), e.fpr(in.a.reg), e.fpr(in.b.reg)))
	case maFCmp:
		if in.c.kind == oNone {
			a.Emit(arm64.FcmpZero(sz, e.fpr(in.b.reg)))
		} else {
			a.Emit(arm64.Fcmp(sz, e.fpr(in.b.reg), e.fpr(in.c.reg)))
		}
	case maIToF:
		if in.sub == 1 {
			a.Emit(arm64.Scvtf(sz, int(in.sz2), e.fpr(in.a.reg), e.gpr(in.b.reg)))
		} else {
			a.Emit(arm64.Ucvtf(sz, int(in.sz2), e.fpr(in.a.reg), e.gpr(in.b.reg)))
		}
	case maFToI:
		if in.sub == 1 {
			a.Emit(arm64.Fcvtzs(sz, int(in.sz2), e.gpr(in.a.reg), e.fpr(in.b.reg)))
		} else {
			a.Emit(arm64.Fcvtzu(sz, int(in.sz2), e.gpr(in.a.reg), e.fpr(in.b.reg)))
		}
	case maFMov:
		if isFPR(in.a.reg) {
			a.Emit(arm64.FmovFromGPR(sz, e.fpr(in.a.reg), e.gpr(in.b.reg)))
		} else {
			a.Emit(arm64.FmovToGPR(sz, e.gpr(in.a.reg), e.fpr(in.b.reg)))
		}
	case maFConst:
		a.Emit(arm64.FmovImm(sz, e.fpr(in.a.reg), uint8(in.imm)))
	case maLdar:
		a.Emit(arm64.Ldar(sz, e.gpr(in.a.reg), e.gpr(in.b.base)))
	case maStlr:
		a.Emit(arm64.Stlr(sz, e.gpr(in.b.reg), e.gpr(in.a.base)))
	case maAtomic:
		e.atomic(in)
	case maDmb:
		a.Emit(arm64.DmbIsh)
	case maTrap:
		a.Emit(arm64.Brk(1))
	case mCall:
		switch {
		case in.callDirect:
			a.BLLabel(arm64.Label(in.callLabel))
		case in.callGOT:
			a.LoadGOT(a64IP0, in.callSym)
			a.Emit(arm64.Blr(a64IP0))
		default:
			a.Emit(arm64.Blr(e.gpr(in.b.reg)))
		}
	default:
		panic(fmt.Sprintf("backend: AArch64 emitter: unexpected %s", in))
	}
}

func (e *a64emitter) alu(in *inst) {
	a := e.a
	sz := int(in.sz)
	d, n := e.gpr(in.a.reg), e.gpr(in.b.reg)
	if in.c.kind == oImm {
		x := in.c.imm
		switch in.sub {
		case a64Add:
			a.Emit(arm64.AddImm(arm64.ADD, sz, d, n, x))
		case a64Sub:
			a.Emit(arm64.AddImm(arm64.SUB, sz, d, n, x))
		case a64And:
			a.Emit(arm64.LogicImm(arm64.AND, sz, d, n, uint64(x)))
		case a64Orr:
			a.Emit(arm64.LogicImm(arm64.ORR, sz, d, n, uint64(x)))
		case a64Eor:
			a.Emit(arm64.LogicImm(arm64.EOR, sz, d, n, uint64(x)))
		case a64Lsl:
			a.Emit(arm64.LslImm(sz, d, n, uint(x)))
		case a64Lsr:
			a.Emit(arm64.LsrImm(sz, d, n, uint(x)))
		case a64Asr:
			a.Emit(arm64.AsrImm(sz, d, n, uint(x)))
		default:
			panic("backend: AArch64 ALU immediate")
		}
		return
	}
	m := e.gpr(in.c.reg)
	sh, amt, _ := in.a64Shift() // LSL #0 when unshifted
	switch in.sub {
	case a64Add:
		a.Emit(arm64.AddReg(arm64.ADD, sz, d, n, m, sh, amt))
	case a64Sub:
		a.Emit(arm64.AddReg(arm64.SUB, sz, d, n, m, sh, amt))
	case a64And:
		a.Emit(arm64.LogicReg(arm64.AND, sz, d, n, m, sh, amt))
	case a64Orr:
		a.Emit(arm64.LogicReg(arm64.ORR, sz, d, n, m, sh, amt))
	case a64Eor:
		a.Emit(arm64.LogicReg(arm64.EOR, sz, d, n, m, sh, amt))
	case a64Lsl:
		a.Emit(arm64.DP2(arm64.LSLV, sz, d, n, m))
	case a64Lsr:
		a.Emit(arm64.DP2(arm64.LSRV, sz, d, n, m))
	case a64Asr:
		a.Emit(arm64.DP2(arm64.ASRV, sz, d, n, m))
	case a64Mul:
		a.Emit(arm64.Mul(sz, d, n, m))
	case a64Sdiv:
		a.Emit(arm64.DP2(arm64.SDIV, sz, d, n, m))
	case a64Udiv:
		a.Emit(arm64.DP2(arm64.UDIV, sz, d, n, m))
	}
}

// atomic emits a load-exclusive / store-exclusive loop (ARMv8.0; LSE is a
// later option, see docs/arm64.md). IP0 holds the store status, IP1 the
// new value or the loaded one.
func (e *a64emitter) atomic(in *inst) {
	a := e.a
	n := int(in.sz)
	osz := 4
	if n == 8 {
		osz = 8
	}
	d, p := e.gpr(in.a.reg), e.gpr(in.b.base)
	loop := a.NewLabel()
	a.Bind(loop)
	switch in.sub {
	case a64AtomicAdd:
		a.Emit(arm64.Ldaxr(n, d, p))
		a.Emit(arm64.AddReg(arm64.ADD, osz, a64IP1, d, e.gpr(in.c.reg), arm64.LSL, 0))
		a.Emit(arm64.Stlxr(n, a64IP0, a64IP1, p))
		a.CbnzLabel(4, a64IP0, loop)
	case a64AtomicXchg:
		a.Emit(arm64.Ldaxr(n, d, p))
		a.Emit(arm64.Stlxr(n, a64IP0, e.gpr(in.c.reg), p))
		a.CbnzLabel(4, a64IP0, loop)
	case a64AtomicCAS:
		fail := a.NewLabel()
		a.Emit(arm64.Ldaxr(n, a64IP1, p))
		a.Emit(arm64.CmpReg(osz, a64IP1, e.gpr(in.c.reg)))
		a.BCondLabel(arm64.NE, fail)
		a.Emit(arm64.Stlxr(n, a64IP0, e.gpr(in.d.reg), p))
		a.CbnzLabel(4, a64IP0, loop)
		a.Bind(fail)
		a.Emit(arm64.Clrex)
		a.Emit(arm64.Cset(4, d, arm64.EQ))
	}
}

func (e *a64emitter) term(b *mblock, next *mblock, lbl func(*mblock) arm64.Label) {
	e.dbg.line(b.term.pos)
	a := e.a
	t := &b.term
	isNext := func(s *mblock) bool { return next != nil && resolve(s) == next }
	switch t.kind {
	case tJmp:
		if !isNext(t.succs[0]) {
			a.BLabel(lbl(t.succs[0]))
		}
	case tBr:
		T, F := t.succs[0], t.succs[1]
		if resolve(T) == resolve(F) {
			if !isNext(T) {
				a.BLabel(lbl(T))
			}
			return
		}
		if t.cond.mode != cSingle {
			panic("backend: AArch64 compound branch condition")
		}
		c := a64Cond(t.cond.c1)
		bcond := func(c arm64.Cond, l arm64.Label) {
			if e.cbz == nil {
				a.BCondLabel(c, l)
				return
			}
			r, sz := e.gpr(e.cbz.b.reg), int(e.cbz.sz)
			if c == arm64.EQ {
				a.CbzLabel(sz, r, l)
			} else {
				a.CbnzLabel(sz, r, l)
			}
		}
		switch {
		case isNext(T):
			bcond(c.Invert(), lbl(F))
		case isNext(F):
			bcond(c, lbl(T))
		default:
			bcond(c, lbl(T))
			a.BLabel(lbl(F))
		}
	case tRet:
		e.epilogue()
	case tUnreachable:
		a.Emit(arm64.Brk(1))
	case tSwitch:
		e.switchTerm(t, lbl)
	}
}

// a64CbzCompare reports whether in, the last instruction of a block, is a
// compare with zero that only the block's two-way branch on eq or ne
// reads, so that the pair becomes a cbz or cbnz (same range as b.cond).
func a64CbzCompare(in *inst, t *term) bool {
	if in.op != maCmp || in.sub != a64Cmp || in.c.kind != oImm || in.c.imm != 0 || in.b.kind != oReg {
		return false
	}
	if t.kind != tBr || t.cond.mode != cSingle || resolve(t.succs[0]) == resolve(t.succs[1]) {
		return false
	}
	c := a64Cond(t.cond.c1)
	return c == arm64.EQ || c == arm64.NE
}

func (e *a64emitter) switchTerm(t *term, lbl func(*mblock) arm64.Label) {
	a := e.a
	n := len(t.vals)
	def := lbl(t.succs[n])
	if n == 0 {
		a.BLabel(def)
		return
	}
	x := e.gpr(t.reg)
	t1, t2 := e.gpr(t.t1), e.gpr(t.t2)
	// the sign-extended value, compared at 64 bits with the normalized cases
	switch t.sz {
	case 1, 2, 4:
		a.Emit(arm64.Sxt(8, t1, x, int(t.sz)))
	default:
		a.Emit(arm64.MovReg(8, t1, x))
	}
	type cs struct {
		v int64
		l arm64.Label
	}
	cases := make([]cs, n)
	for i, v := range t.vals {
		cases[i] = cs{v, lbl(t.succs[i])}
	}
	sort.SliceStable(cases, func(i, j int) bool { return cases[i].v < cases[j].v })
	uniq := cases[:0]
	for i, c := range cases {
		if i > 0 && c.v == uniq[len(uniq)-1].v {
			continue
		}
		uniq = append(uniq, c)
	}
	cases = uniq
	n = len(cases)
	lo, hi := cases[0].v, cases[n-1].v
	span := uint64(hi) - uint64(lo)
	cmpImm := func(r arm64.Reg, v int64) {
		switch {
		case arm64.CanAddImm(v):
			a.Emit(arm64.CmpImm(8, r, v))
		case v != -1<<63 && arm64.CanAddImm(-v):
			a.Emit(arm64.CmnImm(8, r, -v))
		default:
			e.movImm(8, t2, uint64(v))
			a.Emit(arm64.CmpReg(8, r, t2))
		}
	}
	if n >= 4 && span < uint64(3*n) && span < 1<<16 {
		if lo != 0 {
			if arm64.CanAddImm(lo) || arm64.CanAddImm(-lo) {
				e.addImm(t1, t1, -lo)
			} else {
				e.movImm(8, t2, uint64(lo))
				a.Emit(arm64.AddReg(arm64.SUB, 8, t1, t1, t2, arm64.LSL, 0))
			}
		}
		cmpImm(t1, int64(span))
		a.BCondLabel(arm64.HI, def)
		tl := a.NewLabel()
		a.AdrLabel(t2, tl)
		a.Emit(arm64.LdStReg(arm64.LDRSW, t1.Num(), t2, t1, arm64.UXTX, true))
		a.Emit(arm64.AddReg(arm64.ADD, 8, t2, t2, t1, arm64.LSL, 0))
		a.Emit(arm64.Br(t2))
		targets := make([]arm64.Label, span+1)
		for i := range targets {
			targets[i] = def
		}
		for _, c := range cases {
			targets[uint64(c.v)-uint64(lo)] = c.l
		}
		e.tables = append(e.tables, a64JumpTable{tl, targets})
		return
	}
	var bs func(cs []cs)
	bs = func(cs []cs) {
		if len(cs) <= 4 {
			for _, c := range cs {
				cmpImm(t1, c.v)
				a.BCondLabel(arm64.EQ, c.l)
			}
			a.BLabel(def)
			return
		}
		mid := len(cs) / 2
		less := a.NewLabel()
		cmpImm(t1, cs[mid].v)
		a.BCondLabel(arm64.EQ, cs[mid].l)
		a.BCondLabel(arm64.LT, less)
		bs(cs[mid+1:])
		a.Bind(less)
		bs(cs[:mid])
	}
	bs(cases)
}

// compileARM64 generates code for the defined functions and returns the
// text, its relocations and the function symbols' extents.
func (ms *modState) compileARM64(defined []*ir.Func) (code []byte, relocs []arm64.Reloc, extents [][2]int, dfs []*fnDebug, err error) {
	a := ms.a64
	for _, f := range defined {
		mf, err := ms.compileFunc(f)
		if err != nil {
			return nil, nil, nil, nil, err
		}
		used, err := mf.allocate(true)
		if err != nil {
			return nil, nil, nil, nil, err
		}
		if ms.opts.DumpMIR != nil {
			ms.opts.DumpMIR(f.Name, mf.String())
		}
		e := &a64emitter{a: a, ms: ms, mf: mf}
		start := arm64.Label(ms.funcLabel[f.Name])
		if ms.opts.DebugInfo {
			e.dbg = ms.newFnDebug(f, mf, int(start))
			dfs = append(dfs, e.dbg)
		}
		if err := func() (err error) {
			defer func() {
				if r := recover(); r != nil {
					err = fmt.Errorf("backend: %s: internal error: %v", f.Name, r)
				}
			}()
			return e.emitFunc(start, used)
		}(); err != nil {
			return nil, nil, nil, nil, err
		}
		extents = append(extents, [2]int{a.LabelOffset(start), a.Len()})
		if e.dbg != nil {
			end := a.NewLabel()
			a.Bind(end)
			e.dbg.end = int(end)
		}
	}
	code, relocs, err = a.Finish()
	return code, relocs, extents, dfs, err
}
