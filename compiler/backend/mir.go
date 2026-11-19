package backend

import (
	"fmt"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

// The machine IR (MIR) is a list of instructions over virtual registers,
// grouped into blocks. Instruction selection produces it, the register
// allocator assigns physical registers (rewriting spills), and the emitter
// turns it into machine code. The blocks, terminators, operands, copies,
// calls and spill moves are shared by both targets; the other opcodes are
// x86-64 forms (mMov..mUd2) or AArch64 forms (the ma* opcodes of
// arm64_mir.go), which only their own instruction selector and emitter use.
//
// Register numbering: 0..71 are physical registers and 72.. are virtual.
// On x86-64, 0..15 are the GPRs (x86.RAX..R15) and 16..31 the XMM
// registers (32..71 are unused); on AArch64, 0..30 are X0..X30, 31 is SP,
// 32..63 are V0..V31 and 64 is the zero register (see arm64_mir.go).

type vreg int32

const (
	noReg     vreg = -1
	firstVirt vreg = 72
	rRAX           = vreg(x86.RAX)
	rRCX           = vreg(x86.RCX)
	rRDX           = vreg(x86.RDX)
	rRSP           = vreg(x86.RSP)
	rRBP           = vreg(x86.RBP)
	rRSI           = vreg(x86.RSI)
	rRDI           = vreg(x86.RDI)
	rR8            = vreg(x86.R8)
	rR9            = vreg(x86.R9)
	rXMM0          = vreg(x86.X0)
)

func (r vreg) isPhys() bool { return r >= 0 && r < firstVirt }

type regClass uint8

const (
	clsGPR regClass = iota
	clsXMM
)

var intArgRegs = []vreg{rRDI, rRSI, rRDX, rRCX, rR8, rR9}

func xmmReg(i int) vreg { return vreg(int(x86.X0) + i) }

// callerSaved lists registers clobbered by a call (SysV).
var callerSaved = func() []vreg {
	r := []vreg{rRAX, rRCX, rRDX, rRSI, rRDI, rR8, rR9, vreg(x86.R10), vreg(x86.R11)}
	for i := 0; i < 16; i++ {
		r = append(r, xmmReg(i))
	}
	return r
}()

var calleeSavedGPR = []x86.Reg{x86.RBX, x86.RBP, x86.R12, x86.R13, x86.R14, x86.R15}

type okind uint8

const (
	oNone okind = iota
	oReg
	oImm
	oMem
)

type frameKind uint8

const (
	fNone   frameKind = iota
	fSlot             // a stack slot (alloca / spill / temp)
	fInArg            // incoming stack argument area (disp from first stack arg)
	fOutArg           // outgoing stack argument area
)

// opnd is a MIR operand.
type opnd struct {
	kind okind
	reg  vreg
	imm  int64
	// memory
	base, index vreg
	scale       uint8
	disp        int64
	frame       frameKind
	slot        int
	sym         string // RIP-relative symbol
	got         bool   // load from sym's GOT slot
	hasLabel    bool   // RIP-relative label (internal function)
	label       x86.Label
}

func regOp(r vreg) opnd { return opnd{kind: oReg, reg: r, base: noReg, index: noReg} }
func immOp(x int64) opnd {
	return opnd{kind: oImm, imm: x, reg: noReg, base: noReg, index: noReg}
}
func memBase(b vreg, disp int64) opnd {
	return opnd{kind: oMem, reg: noReg, base: b, index: noReg, scale: 1, disp: disp}
}
func slotOp(slot int, disp int64) opnd {
	return opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: 1, frame: fSlot, slot: slot, disp: disp}
}
func frameOp(k frameKind, disp int64) opnd {
	return opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: 1, frame: k, disp: disp}
}
func symOp(sym string, disp int64) opnd {
	return opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: 1, sym: sym, disp: disp}
}
func gotOp(sym string) opnd {
	return opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: 1, sym: sym, got: true}
}
func labelOp(l x86.Label) opnd {
	return opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: 1, hasLabel: true, label: l}
}

// withDisp returns a copy of a memory operand displaced by d bytes.
func (o opnd) withDisp(d int64) opnd {
	o.disp += d
	return o
}

func (o opnd) String() string {
	switch o.kind {
	case oReg:
		return o.reg.String()
	case oImm:
		return fmt.Sprint(o.imm)
	case oMem:
		var parts []string
		switch {
		case o.sym != "" && o.got:
			parts = append(parts, o.sym+"@GOT")
		case o.sym != "":
			parts = append(parts, o.sym)
		case o.hasLabel:
			parts = append(parts, fmt.Sprintf("L%d", o.label))
		}
		switch o.frame {
		case fSlot:
			parts = append(parts, fmt.Sprintf("slot%d", o.slot))
		case fInArg:
			parts = append(parts, "inarg")
		case fOutArg:
			parts = append(parts, "outarg")
		}
		if o.base != noReg {
			parts = append(parts, o.base.String())
		}
		if o.index != noReg {
			parts = append(parts, fmt.Sprintf("%s*%d", o.index, o.scale))
		}
		s := "[" + strings.Join(parts, "+")
		if o.disp != 0 {
			s += fmt.Sprintf("%+d", o.disp)
		}
		return s + "]"
	}
	return "_"
}

func (r vreg) String() string {
	if r == noReg {
		return "noreg"
	}
	if r.isPhys() {
		return "%" + x86.Reg(r).String()
	}
	return fmt.Sprintf("v%d", r)
}

type mop uint8

const (
	mCopy     mop = iota // a(def reg) = b(reg), same class; coalescable
	mMov                 // general move: reg<-reg/imm/mem, mem<-reg/imm; class-aware (movss/movsd/movd/movq)
	mZero                // a(def) = 0 (xor r32,r32 / xorps x,x); clobbers flags
	mMovzx               // a(def) = zext(b), sz = dst size, sz2 = src size
	mMovsx               // a(def) = sext(b)
	mLea                 // a(def) = &b
	mALU                 // a(usedef, or use for cmp) op= b; sub = x86.ALUOp
	mTest                // test a, b
	mImul2               // a(usedef) *= b
	mImul3               // a(def) = b * imm
	mShift               // a(usedef) shifted by imm (b imm) or cl; sub = x86.ShiftOp
	mUnary               // not/neg a(usedef); mul/imul/div/idiv b with implicit rax/rdx; sub = x86.Group3Op
	mCqo                 // sign-extend rax into rdx (sz 4: cdq)
	mSetcc               // a(def, 8-bit) = cc
	mCmov                // a(usedef) = cc ? b : a
	mSSE                 // a(usedef) op= b; sse = op (ucomis: a use only)
	mSSEDef              // a(def) = op(b) (sqrt, cvtss2sd, cvtsd2ss); writes low lane only
	mCmps                // a(usedef) = cmp(a, b, imm) mask
	mCvtsi2s             // a(def xmm) = (float sz) int b (sz2 = int size)
	mCvtts2si            // a(def gpr, sz) = trunc float b (sz2 = float size)
	mCall                // call; b = target (reg/mem) unless sym/label; implicit uses/defs
	mXadd                // lock xadd a(mem), b(usedef)
	mXchg                // xchg a(mem), b(usedef)
	mCmpxchg             // lock cmpxchg a(mem), b(use); implicit rax
	mMfence
	mRepMovsb
	mRepStosb
	mUd2
)

var mopNames = [...]string{"copy", "mov", "zero", "movzx", "movsx", "lea", "alu", "test", "imul2", "imul3",
	"shift", "unary", "cqo", "setcc", "cmov", "sse", "ssedef", "cmps", "cvtsi2s", "cvtts2si", "call",
	"xadd", "xchg", "cmpxchg", "mfence", "rep movsb", "rep stosb", "ud2"}

type inst struct {
	op   mop
	sz   uint8 // operand size in bytes
	sz2  uint8 // secondary size (source size for extensions/conversions)
	sub  uint8 // ALU / shift / group3 sub-op
	cc   x86.Cond
	sse  x86.SSEOp
	a, b opnd
	imm  int64
	// c, d: further source operands of AArch64 instructions (always uses)
	c, d opnd
	// calls
	callSym    string // direct call through GOT (imported) when callGOT
	callGOT    bool
	callLabel  x86.Label
	callDirect bool // call callLabel
	// implicit register uses and defs (physical registers or vregs)
	uses, defs []vreg
	// early: defs interfere with uses (the instruction writes a def before
	// reading all uses).
	early bool
	// pos is the source position the instruction was selected from (for
	// line tables; zero if unknown).
	pos ir.Pos
}

func (in *inst) String() string {
	if in.op >= maFirst {
		return in.a64String()
	}
	s := mopNames[in.op]
	switch in.op {
	case mALU:
		s = x86.ALUOp(in.sub).String()
	case mSSE, mSSEDef:
		s = in.sse.Name
	case mSetcc, mCmov:
		s += in.cc.String()
	}
	s += fmt.Sprintf(".%d", in.sz)
	if in.a.kind != oNone {
		s += " " + in.a.String()
	}
	if in.b.kind != oNone {
		s += ", " + in.b.String()
	}
	if in.op == mImul3 || in.op == mCmps {
		s += fmt.Sprintf(", %d", in.imm)
	}
	if in.op == mCall {
		if in.callDirect {
			s += fmt.Sprintf(" L%d", in.callLabel)
		} else if in.callSym != "" {
			s += " " + in.callSym
		}
	}
	if len(in.uses) > 0 {
		s += fmt.Sprintf(" uses%v", in.uses)
	}
	if len(in.defs) > 0 && in.op != mCall {
		s += fmt.Sprintf(" defs%v", in.defs)
	}
	return s
}

// operand roles
const (
	roleUse    = 1
	roleDef    = 2
	roleUseDef = 3
)

// roles returns the roles of operands a and b. Memory operands always only
// use their address registers.
func (in *inst) roles() (ra, rb int) {
	if in.op >= maFirst {
		return in.a64roles()
	}
	switch in.op {
	case mCopy, mMov, mZero, mMovzx, mMovsx, mLea, mImul3, mSetcc, mSSEDef, mCvtsi2s, mCvtts2si:
		return roleDef, roleUse
	case mALU:
		if x86.ALUOp(in.sub) == x86.CMP {
			return roleUse, roleUse
		}
		return roleUseDef, roleUse
	case mTest:
		return roleUse, roleUse
	case mImul2, mCmov, mCmps:
		return roleUseDef, roleUse
	case mShift:
		return roleUseDef, roleUse
	case mUnary:
		switch x86.Group3Op(in.sub) {
		case x86.NOT, x86.NEG:
			return roleUseDef, 0
		}
		return 0, roleUse
	case mSSE:
		if in.sse == x86.UCOMISS || in.sse == x86.UCOMISD {
			return roleUse, roleUse
		}
		return roleUseDef, roleUse
	case mCall:
		return 0, roleUse
	case mXadd, mXchg:
		return roleUse, roleUseDef
	case mCmpxchg:
		return roleUse, roleUse
	}
	return 0, 0
}

// visitRegs calls fn for every register reference of the instruction with
// its role. fn may rewrite the register through the pointer.
func (in *inst) visitRegs(fn func(r *vreg, role int)) {
	ra, rb := in.roles()
	visitOpnd(&in.a, ra, fn)
	visitOpnd(&in.b, rb, fn)
	visitOpnd(&in.c, roleUse, fn)
	visitOpnd(&in.d, roleUse, fn)
	for i := range in.uses {
		fn(&in.uses[i], roleUse)
	}
	for i := range in.defs {
		fn(&in.defs[i], roleDef)
	}
}

func visitOpnd(o *opnd, role int, fn func(r *vreg, role int)) {
	switch o.kind {
	case oReg:
		if role != 0 && o.reg != noReg {
			fn(&o.reg, role)
		}
	case oMem:
		if o.base != noReg {
			fn(&o.base, roleUse)
		}
		if o.index != noReg {
			fn(&o.index, roleUse)
		}
	}
}

// Block terminators.
type termKind uint8

const (
	tJmp termKind = iota
	tBr
	tSwitch
	tRet
	tUnreachable
)

// condExpr is a branch condition made of one or two condition codes.
type condMode uint8

const (
	cSingle condMode = iota
	cAnd             // c1 && c2
	cOr              // c1 || c2
)

type condExpr struct {
	mode   condMode
	c1, c2 x86.Cond
}

func (c condExpr) invert() condExpr {
	switch c.mode {
	case cAnd:
		return condExpr{cOr, c.c1.Invert(), c.c2.Invert()}
	case cOr:
		return condExpr{cAnd, c.c1.Invert(), c.c2.Invert()}
	}
	return condExpr{cSingle, c.c1.Invert(), 0}
}

type term struct {
	pos   ir.Pos // source position (line tables)
	kind  termKind
	cond  condExpr // tBr: succs[0] if cond else succs[1]
	succs []*mblock
	// tSwitch
	reg    vreg
	sz     uint8
	vals   []int64 // normalized case values; succs[i] for vals[i], last succ default
	t1, t2 vreg    // scratch registers (defined early)
	// tRet
	uses []vreg
}

func (t *term) visitRegs(fn func(r *vreg, role int)) {
	switch t.kind {
	case tSwitch:
		fn(&t.reg, roleUse)
		fn(&t.t1, roleDef)
		fn(&t.t2, roleDef)
	case tRet:
		for i := range t.uses {
			fn(&t.uses[i], roleUse)
		}
	}
}

type mblock struct {
	id    int
	insts []*inst
	term  term
	preds []*mblock
	depth int // loop depth
	label x86.Label
	name  string
}

func (b *mblock) succs() []*mblock { return b.term.succs }

type slotInfo struct {
	size, align int64
	off         int64
}

type mfunc struct {
	name   string
	blocks []*mblock // layout order; blocks[0] is the entry
	class  []regClass
	// noSpill marks short-lived temporaries created by spill code.
	noSpill  []bool
	slots    []slotInfo
	outArg   int64 // bytes of outgoing stack arguments
	hasCall  bool
	raRounds int
	// winCallee: a function Windows C code calls, which must also preserve
	// RDI, RSI and XMM6-15 (see win64.go)
	winCallee bool
	// arm64: the function targets AArch64 (register numbering and
	// allocation order of arm64_mir.go)
	arm64 bool
	// sp is the stack pointer register, which is never allocated
	sp vreg
	// dbgVars follows source variables through allocation (debug
	// information only)
	dbgVars *varTracker
}

func (mf *mfunc) newVreg(c regClass) vreg {
	r := vreg(len(mf.class))
	mf.class = append(mf.class, c)
	mf.noSpill = append(mf.noSpill, false)
	return r
}

func (mf *mfunc) classOf(r vreg) regClass { return mf.class[r] }

func (mf *mfunc) maxAlign() int64 {
	m := int64(1)
	for _, s := range mf.slots {
		if s.align > m {
			m = s.align
		}
	}
	return m
}

func (mf *mfunc) newSlot(size, align int64) int {
	if align < 1 {
		align = 1
	}
	mf.slots = append(mf.slots, slotInfo{size: size, align: align})
	return len(mf.slots) - 1
}

func newMfunc(name string, arm64 bool) *mfunc {
	mf := &mfunc{name: name, arm64: arm64, sp: rRSP}
	if arm64 {
		mf.sp = a64SP
	}
	for i := vreg(0); i < firstVirt; i++ {
		c := clsGPR
		if arm64 && i >= a64V0 && i < a64ZR || !arm64 && i >= 16 && i < 32 {
			c = clsXMM
		}
		mf.class = append(mf.class, c)
		mf.noSpill = append(mf.noSpill, true)
	}
	return mf
}

// fixedReg reports whether r is a register the allocator leaves alone:
// the stack pointer, or AArch64's zero register.
func (mf *mfunc) fixedReg(r vreg) bool { return r == mf.sp || mf.arm64 && r == a64ZR }

// physRegs is a set of physical registers.
type physRegs [firstVirt]bool

func (mf *mfunc) String() string {
	var b strings.Builder
	fmt.Fprintf(&b, "mfunc %s:\n", mf.name)
	for _, bl := range mf.blocks {
		fmt.Fprintf(&b, "B%d (%s) depth=%d:\n", bl.id, bl.name, bl.depth)
		for _, in := range bl.insts {
			fmt.Fprintf(&b, "    %s\n", in)
		}
		t := &bl.term
		var succ []string
		for _, s := range t.succs {
			succ = append(succ, fmt.Sprintf("B%d", s.id))
		}
		switch t.kind {
		case tJmp:
			fmt.Fprintf(&b, "    jmp %v\n", succ)
		case tBr:
			fmt.Fprintf(&b, "    br %v %s/%s %v\n", t.cond.mode, t.cond.c1, t.cond.c2, succ)
		case tSwitch:
			fmt.Fprintf(&b, "    switch %s %v %v\n", t.reg, t.vals, succ)
		case tRet:
			fmt.Fprintf(&b, "    ret %v\n", t.uses)
		case tUnreachable:
			fmt.Fprintf(&b, "    unreachable\n")
		}
	}
	return b.String()
}
