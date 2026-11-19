package backend

import (
	"fmt"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/x86"
)

type emitter struct {
	a       *x86.Asm
	mf      *mfunc
	fp      bool
	saved   []x86.Reg // callee-saved registers pushed (in push order, excluding rbp when fp)
	frame   int64     // bytes allocated by sub rsp
	realign int64     // stack realignment (> 16) done with and rsp, -realign
	npush   int64     // number of pushed registers (incl. rbp)
	labels  map[*mblock]x86.Label
	tables  []jumpTable
	win     bool      // Windows: stack probes for large frames
	falign  int       // alignment of the function's first instruction
	xmmSave []xmmSave // XMM registers a Windows C caller needs preserved
	dbg     *fnDebug  // debug information, or nil
}

type xmmSave struct {
	reg  x86.Reg
	slot int
}

type jumpTable struct {
	label   x86.Label
	targets []x86.Label
}

// layoutFrame assigns slot offsets and computes the frame size.
func (e *emitter) layoutFrame(used physRegs) {
	mf := e.mf
	for _, r := range calleeSavedGPR {
		if r == x86.RBP && e.fp {
			continue
		}
		if used[r] {
			e.saved = append(e.saved, r)
		}
	}
	if mf.winCallee {
		for _, r := range []x86.Reg{x86.RDI, x86.RSI} {
			if used[r] {
				e.saved = append(e.saved, r)
			}
		}
		for _, r := range winCalleeSavedXMM {
			if used[r] {
				e.xmmSave = append(e.xmmSave, xmmSave{reg: r, slot: mf.newSlot(16, 16)})
			}
		}
	}
	e.npush = int64(len(e.saved))
	if e.fp {
		e.npush++
	}
	off := (mf.outArg + 15) &^ 15
	idx := make([]int, len(mf.slots))
	for i := range idx {
		idx[i] = i
	}
	sort.SliceStable(idx, func(i, j int) bool { return mf.slots[idx[i]].align > mf.slots[idx[j]].align })
	needAlign := mf.hasCall
	for _, i := range idx {
		s := &mf.slots[i]
		off = (off + s.align - 1) &^ (s.align - 1)
		s.off = off
		off += s.size
		if s.align >= 16 {
			needAlign = true
		}
	}
	frame := (off + 7) &^ 7
	if needAlign || frame > 0 {
		// make rsp 16-byte aligned: (frame + 8*npush + 8) % 16 == 0
		for (frame+8*e.npush+8)%16 != 0 {
			frame += 8
		}
	}
	e.frame = frame
	if a := mf.maxAlign(); a > 16 {
		e.realign = a
	}
}

func (e *emitter) preg(r vreg) x86.Reg {
	if r < 0 || r >= firstVirt {
		panic(fmt.Sprintf("backend: unallocated register %v in %s", r, e.mf.name))
	}
	return x86.Reg(r)
}

func (e *emitter) mem(o opnd) x86.Mem {
	m := x86.Mem{Base: x86.NoReg, Index: x86.NoReg, Scale: o.scale, Label: x86.NoLabel}
	if m.Scale == 0 {
		m.Scale = 1
	}
	disp := o.disp
	switch {
	case o.sym != "":
		m.Sym = o.sym
		m.GOT = o.got
		m.Disp = int32(disp)
		return m
	case o.hasLabel:
		m.Label = o.label
		m.Disp = int32(disp)
		return m
	}
	switch o.frame {
	case fSlot:
		m.Base = x86.RSP
		disp += e.mf.slots[o.slot].off
	case fOutArg:
		m.Base = x86.RSP
	case fInArg:
		if e.fp {
			m.Base = x86.RBP
			disp += 16
		} else {
			m.Base = x86.RSP
			disp += e.frame + 8*e.npush + 8
		}
	}
	if o.base != noReg {
		if m.Base != x86.NoReg {
			panic("backend: frame operand with base register")
		}
		m.Base = e.preg(o.base)
	}
	if o.index != noReg {
		m.Index = e.preg(o.index)
	}
	if !x86.FitsInt32(disp) {
		panic("backend: displacement out of range")
	}
	m.Disp = int32(disp)
	return m
}

func (e *emitter) op(o opnd) x86.Operand {
	switch o.kind {
	case oReg:
		return x86.R(e.preg(o.reg))
	case oImm:
		return x86.Imm(o.imm)
	case oMem:
		return x86.M(e.mem(o))
	}
	panic("backend: missing operand")
}

func isXMM(o opnd) bool { return o.kind == oReg && o.reg >= 16 && o.reg < 32 }

func writesFlags(in *inst) bool {
	switch in.op {
	case mALU, mTest, mImul2, mImul3, mShift, mUnary, mZero, mXadd, mCmpxchg:
		return true
	case mSSE:
		return in.sse == x86.UCOMISS || in.sse == x86.UCOMISD
	case mCall:
		return true
	}
	return false
}

func readsFlags(in *inst) bool { return in.op == mCmov || in.op == mSetcc }

// flagsLiveAfter reports whether flags are read after insts[i] before
// being redefined (including by the block terminator).
func flagsLiveAfter(b *mblock, i int) bool {
	for j := i + 1; j < len(b.insts); j++ {
		if readsFlags(b.insts[j]) {
			return true
		}
		if writesFlags(b.insts[j]) {
			return false
		}
	}
	return b.term.kind == tBr || b.term.kind == tSwitch
}

func (e *emitter) inst(b *mblock, i int, in *inst) {
	e.dbg.line(in.pos)
	e.dbg.inst(in)
	a := e.a
	sz := int(in.sz)
	switch in.op {
	case mCopy:
		if isXMM(in.a) {
			a.Movaps(e.preg(in.a.reg), e.op(in.b))
		} else {
			a.Mov(8, e.op(in.a), e.op(in.b))
		}
	case mMov:
		e.mov(in)
	case mZero:
		if isXMM(in.a) {
			a.SSE(x86.XORPS, e.preg(in.a.reg), e.op(in.a))
		} else {
			a.ALU(x86.XOR, 4, e.op(in.a), e.op(in.a))
		}
	case mMovzx:
		dsz := sz
		if dsz < 4 {
			dsz = 4
		}
		a.Movzx(dsz, e.preg(in.a.reg), int(in.sz2), e.op(in.b))
	case mMovsx:
		a.Movsx(sz, e.preg(in.a.reg), int(in.sz2), e.op(in.b))
	case mLea:
		d := e.preg(in.a.reg)
		m := e.mem(in.b)
		if !m.IsRIP() && !flagsLiveAfter(b, i) {
			if m.Base == d && m.Index == x86.NoReg {
				if m.Disp != 0 {
					a.ALU(x86.ADD, sz, x86.R(d), x86.Imm(int64(m.Disp)))
				}
				return
			}
			if m.Base == d && m.Index != x86.NoReg && m.Scale <= 1 && m.Disp == 0 {
				a.ALU(x86.ADD, sz, x86.R(d), x86.R(m.Index))
				return
			}
			if m.Index == d && m.Scale <= 1 && m.Base != x86.NoReg && m.Disp == 0 {
				a.ALU(x86.ADD, sz, x86.R(d), x86.R(m.Base))
				return
			}
		}
		a.Lea(sz, d, m)
	case mALU:
		a.ALU(x86.ALUOp(in.sub), sz, e.op(in.a), e.op(in.b))
	case mTest:
		a.Test(sz, e.op(in.a), e.op(in.b))
	case mImul2:
		a.Imul2(sz, e.preg(in.a.reg), e.op(in.b))
	case mImul3:
		a.Imul3(sz, e.preg(in.a.reg), e.op(in.b), int32(in.imm))
	case mShift:
		if in.b.kind == oImm {
			a.ShiftImm(x86.ShiftOp(in.sub), sz, e.op(in.a), uint8(in.b.imm))
		} else {
			a.ShiftCL(x86.ShiftOp(in.sub), sz, e.op(in.a))
		}
	case mUnary:
		switch x86.Group3Op(in.sub) {
		case x86.NOT, x86.NEG:
			a.Unary(x86.Group3Op(in.sub), sz, e.op(in.a))
		default:
			a.Unary(x86.Group3Op(in.sub), sz, e.op(in.b))
		}
	case mCqo:
		if sz == 8 {
			a.Cqo()
		} else {
			a.Cdq()
		}
	case mSetcc:
		a.Setcc(in.cc, e.op(in.a))
	case mCmov:
		if sz < 4 {
			sz = 4
		}
		a.Cmov(in.cc, sz, e.preg(in.a.reg), e.op(in.b))
	case mSSE, mSSEDef:
		a.SSE(in.sse, e.preg(in.a.reg), e.op(in.b))
	case mCmps:
		a.Cmps(sz == 8, x86.CmpPred(in.imm), e.preg(in.a.reg), e.op(in.b))
	case mCvtsi2s:
		a.Cvtsi2s(sz == 8, int(in.sz2), e.preg(in.a.reg), e.op(in.b))
	case mCvtts2si:
		a.Cvtts2si(in.sz2 == 8, sz, e.preg(in.a.reg), e.op(in.b))
	case mCall:
		switch {
		case in.callDirect:
			a.CallLabel(in.callLabel)
		case in.callSym != "":
			a.CallInd(x86.M(x86.GOTSym(in.callSym)))
		default:
			a.CallInd(e.op(in.b))
		}
	case mXadd:
		a.Xadd(true, sz, e.op(in.a), e.preg(in.b.reg))
	case mXchg:
		a.Xchg(sz, e.op(in.a), e.preg(in.b.reg))
	case mCmpxchg:
		a.Cmpxchg(true, sz, e.op(in.a), e.preg(in.b.reg))
	case mMfence:
		a.Mfence()
	case mRepMovsb:
		a.RepMovsb()
	case mRepStosb:
		a.RepStosb()
	case mUd2:
		a.Ud2()
	default:
		panic(fmt.Sprintf("backend: cannot emit %v", in))
	}
}

func (e *emitter) mov(in *inst) {
	a := e.a
	sz := int(in.sz)
	da, sb := in.a, in.b
	switch {
	case da.kind == oReg && isXMM(da):
		x := e.preg(da.reg)
		switch {
		case sb.kind == oMem:
			switch sz {
			case 4:
				a.Movss(x86.R(x), e.op(sb))
			case 16:
				a.Movups(x86.R(x), e.op(sb))
			default:
				a.Movsd(x86.R(x), e.op(sb))
			}
		case isXMM(sb):
			a.Movaps(x, e.op(sb))
		default: // GPR -> XMM
			if sz < 4 {
				sz = 4
			}
			if sz > 8 {
				sz = 8
			}
			a.MovdToXMM(sz, x, e.op(sb))
		}
	case da.kind == oMem && isXMM(sb):
		switch sz {
		case 4:
			a.Movss(e.op(da), e.op(sb))
		case 16:
			a.Movups(e.op(da), e.op(sb))
		default:
			a.Movsd(e.op(da), e.op(sb))
		}
	case da.kind == oReg && isXMM(sb): // XMM -> GPR
		if sz < 4 {
			sz = 4
		}
		a.MovdFromXMM(sz, e.op(da), e.preg(sb.reg))
	case da.kind == oReg && sb.kind == oReg:
		if sz < 4 {
			sz = 4
		}
		a.Mov(sz, e.op(da), e.op(sb))
	case da.kind == oReg && sb.kind == oMem && sz < 4:
		a.Movzx(4, e.preg(da.reg), sz, e.op(sb))
	default:
		a.Mov(sz, e.op(da), e.op(sb))
	}
}

// resolve follows chains of empty jump blocks.
func resolve(b *mblock) *mblock {
	seen := 0
	for len(b.insts) == 0 && b.term.kind == tJmp && seen < 100 {
		n := b.term.succs[0]
		if n == b {
			break
		}
		b = n
		seen++
	}
	return b
}

func (e *emitter) emitFunc(funcLabel x86.Label, used physRegs) {
	a := e.a
	mf := e.mf
	e.layoutFrame(used)
	e.labels = map[*mblock]x86.Label{}
	var emitted []*mblock
	for _, b := range mf.blocks {
		if len(b.insts) == 0 && b.term.kind == tJmp && resolve(b) != b {
			continue
		}
		emitted = append(emitted, b)
		e.labels[b] = a.NewLabel()
	}
	lbl := func(b *mblock) x86.Label { return e.labels[resolve(b)] }
	a.Align(e.falign)
	a.Bind(funcLabel)
	if e.fp {
		a.Push(x86.RBP)
		a.Mov(8, x86.R(x86.RBP), x86.R(x86.RSP))
	}
	for _, r := range e.saved {
		a.Push(r)
	}
	if e.win {
		e.probeStack(e.frame + e.realign)
	}
	if e.frame > 0 {
		a.ALU(x86.SUB, 8, x86.R(x86.RSP), x86.Imm(e.frame))
	}
	if e.realign > 0 {
		a.ALU(x86.AND, 8, x86.R(x86.RSP), x86.Imm(-e.realign))
	}
	for _, s := range e.xmmSave {
		a.Movups(x86.M(e.mem(slotOp(s.slot, 0))), x86.R(s.reg))
	}
	start := resolve(mf.blocks[0])
	if e.dbg != nil {
		e.dbg.frameSize = 8 + 8*e.npush + e.frame
		e.dbg.prologueDone()
	}
	if len(emitted) == 0 || emitted[0] != start {
		a.Jmp(lbl(start))
	}
	for bi, b := range emitted {
		a.Bind(e.labels[b])
		e.dbg.block(b)
		for i, in := range b.insts {
			e.inst(b, i, in)
		}
		var next *mblock
		if bi+1 < len(emitted) {
			next = emitted[bi+1]
		}
		e.dbg.endBlock(b)
		e.term(b, next, lbl)
	}
	for _, t := range e.tables {
		a.Align(4)
		a.Bind(t.label)
		for _, tg := range t.targets {
			a.LabelDiff32(tg, t.label)
		}
	}
	e.tables = nil
}

func (e *emitter) dupOK(h *mblock) bool {
	for _, in := range h.insts {
		if in.op == mCall {
			return false
		}
	}
	return true
}

func (e *emitter) epilogue() {
	a := e.a
	for _, s := range e.xmmSave {
		a.Movups(x86.R(s.reg), x86.M(e.mem(slotOp(s.slot, 0))))
	}
	if e.realign > 0 {
		a.Lea(8, x86.RSP, x86.BaseDisp(x86.RBP, int32(-8*len(e.saved))))
	} else if e.frame > 0 {
		a.ALU(x86.ADD, 8, x86.R(x86.RSP), x86.Imm(e.frame))
	}
	for i := len(e.saved) - 1; i >= 0; i-- {
		a.Pop(e.saved[i])
	}
	if e.fp {
		a.Pop(x86.RBP)
	}
	a.Ret()
}

func (e *emitter) term(b *mblock, next *mblock, lbl func(*mblock) x86.Label) {
	e.dbg.line(b.term.pos)
	a := e.a
	t := &b.term
	isNext := func(s *mblock) bool { return next != nil && resolve(s) == next }
	switch t.kind {
	case tJmp:
		if isNext(t.succs[0]) {
			return
		}
		// Tail-duplicate a small conditional block instead of jumping to
		// it (this rotates loops: the latch tests the condition itself).
		if h := resolve(t.succs[0]); h != b && h.term.kind == tBr && len(h.insts) <= 4 && e.dupOK(h) {
			for i, in := range h.insts {
				e.inst(h, i, in)
			}
			e.term(h, next, lbl)
			return
		}
		a.Jmp(lbl(t.succs[0]))
	case tBr:
		T, F := t.succs[0], t.succs[1]
		if resolve(T) == resolve(F) {
			if !isNext(T) {
				a.Jmp(lbl(T))
			}
			return
		}
		c := t.cond
		switch c.mode {
		case cSingle:
			switch {
			case isNext(T):
				a.Jcc(c.c1.Invert(), lbl(F))
			case isNext(F):
				a.Jcc(c.c1, lbl(T))
			default:
				a.Jcc(c.c1, lbl(T))
				a.Jmp(lbl(F))
			}
		case cOr:
			a.Jcc(c.c1, lbl(T))
			if isNext(T) {
				a.Jcc(c.c2.Invert(), lbl(F))
			} else {
				a.Jcc(c.c2, lbl(T))
				if !isNext(F) {
					a.Jmp(lbl(F))
				}
			}
		case cAnd:
			a.Jcc(c.c1.Invert(), lbl(F))
			if isNext(F) {
				a.Jcc(c.c2, lbl(T))
			} else {
				a.Jcc(c.c2.Invert(), lbl(F))
				if !isNext(T) {
					a.Jmp(lbl(T))
				}
			}
		}
	case tRet:
		e.epilogue()
	case tUnreachable:
		a.Ud2()
	case tSwitch:
		e.switchTerm(t, next, lbl)
	}
}

func (e *emitter) switchTerm(t *term, next *mblock, lbl func(*mblock) x86.Label) {
	a := e.a
	n := len(t.vals)
	def := lbl(t.succs[n])
	if n == 0 {
		a.Jmp(def)
		return
	}
	x := e.preg(t.reg)
	sz := int(t.sz)
	t1, t2 := e.preg(t.t1), e.preg(t.t2)
	type cs struct {
		v int64
		l x86.Label
	}
	cases := make([]cs, n)
	for i, v := range t.vals {
		cases[i] = cs{v, lbl(t.succs[i])}
	}
	sort.SliceStable(cases, func(i, j int) bool { return cases[i].v < cases[j].v })
	// dedupe (first wins)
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
	cmpImm := func(v int64) {
		if sz == 8 && !x86.FitsInt32(v) {
			a.Mov(8, x86.R(t1), x86.Imm(v))
			a.ALU(x86.CMP, 8, x86.R(x), x86.R(t1))
			return
		}
		a.ALU(x86.CMP, sz, x86.R(x), x86.Imm(v))
	}
	if n >= 4 && span < uint64(3*n) && span < 1<<16 {
		// jump table on the sign-extended value
		switch sz {
		case 1, 2:
			a.Movsx(8, t1, sz, x86.R(x))
		case 4:
			a.Movsxd(t1, x86.R(x))
		default:
			a.Mov(8, x86.R(t1), x86.R(x))
		}
		if lo != 0 {
			if x86.FitsInt32(lo) {
				a.ALU(x86.SUB, 8, x86.R(t1), x86.Imm(lo))
			} else {
				a.Mov(8, x86.R(t2), x86.Imm(lo))
				a.ALU(x86.SUB, 8, x86.R(t1), x86.R(t2))
			}
		}
		a.ALU(x86.CMP, 8, x86.R(t1), x86.Imm(int64(span)))
		a.Jcc(x86.CondA, def)
		tl := a.NewLabel()
		a.Lea(8, t2, x86.RIPLabel(tl, 0))
		a.Movsxd(t1, x86.M(x86.SIB(t2, t1, 4, 0)))
		a.ALU(x86.ADD, 8, x86.R(t1), x86.R(t2))
		a.JmpInd(x86.R(t1))
		targets := make([]x86.Label, span+1)
		for i := range targets {
			targets[i] = def
		}
		for _, c := range cases {
			targets[uint64(c.v)-uint64(lo)] = c.l
		}
		e.tables = append(e.tables, jumpTable{tl, targets})
		return
	}
	var bs func(cs []cs)
	bs = func(cs []cs) {
		if len(cs) <= 4 {
			for _, c := range cs {
				cmpImm(c.v)
				a.Jcc(x86.CondE, c.l)
			}
			a.Jmp(def)
			return
		}
		mid := len(cs) / 2
		less := a.NewLabel()
		cmpImm(cs[mid].v)
		a.Jcc(x86.CondE, cs[mid].l)
		a.Jcc(x86.CondL, less)
		bs(cs[mid+1:])
		a.Bind(less)
		bs(cs[:mid])
	}
	bs(cases)
}
