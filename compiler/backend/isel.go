package backend

import (
	"fmt"
	"math"
	"math/bits"

	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

// Sub-word integer convention: an I8/I16/I32 value in a register occupies
// the low bits; the bits above its width are unspecified. Operations whose
// result depends on those bits (division, right shifts, comparisons at a
// wider size, conversions, extension) extend explicitly. I8/I16 arithmetic
// is done with 32-bit instructions; comparisons use the value's own width.
// I1 values hold 0 or 1 in the low byte (upper bits unspecified).

type use struct {
	v   *ir.Value // nil for a block control use
	idx int
	b   *ir.Block // for control uses
}

type fnBuilder struct {
	ms  *modState
	f   *ir.Func
	mf  *mfunc
	cur *mblock

	order   []*ir.Block // reachable blocks in layout order
	reach   []bool      // by block ID
	mblk    []*mblock   // by block ID
	vregOf  []vreg      // by value ID
	nuses   []int32     // by value ID (reachable uses only)
	users   [][]use     // by value ID
	pos     []int32     // index within block
	epoch   []int32     // memory epoch at the value
	endEp   []int32     // memory epoch at end of block, by block ID
	absorb  []bool      // value is not emitted at its definition
	foldLd  []bool      // load folded into its single user
	allocas []int       // value ID -> slot (or -1)
	params  []vreg      // param index -> vreg (or noReg)
	inArgs  map[int]int64

	// C ABI
	retBufSlot int // RetStruct buffer slot for defined functions, -1 if none
	retMemArg  vreg

	// curPos is the source position given to the instructions emitted next.
	curPos ir.Pos
}

func (ms *modState) newFnBuilder(f *ir.Func) *fnBuilder {
	fb := &fnBuilder{ms: ms, f: f, mf: newMfunc(f.Name, ms.arm64), retBufSlot: -1, retMemArg: noReg}
	n := f.NumValues()
	fb.vregOf = make([]vreg, n)
	for i := range fb.vregOf {
		fb.vregOf[i] = noReg
	}
	fb.nuses = make([]int32, n)
	fb.users = make([][]use, n)
	fb.pos = make([]int32, n)
	fb.epoch = make([]int32, n)
	fb.absorb = make([]bool, n)
	fb.foldLd = make([]bool, n)
	fb.allocas = make([]int, n)
	for i := range fb.allocas {
		fb.allocas[i] = -1
	}
	nb := f.NumBlocks()
	fb.reach = make([]bool, nb)
	fb.mblk = make([]*mblock, nb)
	fb.endEp = make([]int32, nb)
	return fb
}

// ---------------------------------------------------------------------------
// Analysis

// layoutOrder computes a reverse postorder that places the preferred
// successor of a two-way branch immediately after it.
func (fb *fnBuilder) layoutOrder() {
	f := fb.f
	visited := make([]bool, f.NumBlocks())
	var post []*ir.Block
	type frame struct {
		b *ir.Block
		i int
		s []*ir.Block
	}
	succOrder := func(b *ir.Block) []*ir.Block {
		if b.Kind == ir.BlockIf && len(b.Succs) == 2 {
			// visited last = placed first after b
			if b.Likely < 0 {
				return []*ir.Block{b.Succs[0], b.Succs[1]}
			}
			return []*ir.Block{b.Succs[1], b.Succs[0]}
		}
		// for switches and plain blocks: visit in reverse so Succs[0] comes first
		s := make([]*ir.Block, len(b.Succs))
		for i := range b.Succs {
			s[i] = b.Succs[len(b.Succs)-1-i]
		}
		return s
	}
	stack := []frame{{f.Entry(), 0, succOrder(f.Entry())}}
	visited[f.Entry().ID] = true
	for len(stack) > 0 {
		top := &stack[len(stack)-1]
		if top.i < len(top.s) {
			s := top.s[top.i]
			top.i++
			if !visited[s.ID] {
				visited[s.ID] = true
				stack = append(stack, frame{s, 0, succOrder(s)})
			}
			continue
		}
		post = append(post, top.b)
		stack = stack[:len(stack)-1]
	}
	for i := len(post) - 1; i >= 0; i-- {
		fb.order = append(fb.order, post[i])
		fb.reach[post[i].ID] = true
	}
}

func (fb *fnBuilder) analyze() {
	fb.layoutOrder()
	for _, b := range fb.order {
		ep := int32(0)
		for i, v := range b.Values {
			fb.pos[v.ID] = int32(i)
			fb.epoch[v.ID] = ep
			for j, a := range v.Args {
				fb.nuses[a.ID]++
				fb.users[a.ID] = append(fb.users[a.ID], use{v: v, idx: j})
			}
			if v.Op.HasSideEffects() {
				ep++
			}
		}
		fb.endEp[b.ID] = ep
		for _, c := range b.Controls {
			fb.nuses[c.ID]++
			fb.users[c.ID] = append(fb.users[c.ID], use{b: b})
		}
	}
	for _, b := range fb.order {
		for _, v := range b.Values {
			switch v.Op {
			case ir.OpConst, ir.OpUndef, ir.OpGlobalAddr, ir.OpFuncAddr, ir.OpAlloca, ir.OpParam, ir.OpPhi:
				fb.absorb[v.ID] = true
			case ir.OpICmp, ir.OpFCmp:
				fb.absorb[v.ID] = fb.canDeferCmp(v)
			}
		}
	}
	if fb.ms.arm64 {
		fb.a64Analyze()
		return
	}
	fb.analyzeAddrs()
	for _, b := range fb.order {
		for _, v := range b.Values {
			if v.Op == ir.OpLoad && fb.canFoldLoad(v) {
				fb.foldLd[v.ID] = true
				fb.absorb[v.ID] = true
			}
		}
	}
	// a rotate's two shifts are emitted as part of its ror
	for _, b := range fb.order {
		for _, v := range b.Values {
			if _, _, ok := fb.rotateOf(v); ok && !fb.absorb[v.Args[0].ID] && !fb.absorb[v.Args[1].ID] {
				fb.absorb[v.Args[0].ID] = true
				fb.absorb[v.Args[1].ID] = true
			}
		}
	}
}

// rotateOf matches v = x<<k | x>>(n-k), in either order, with k a constant
// in 1..n-1 and n the width of v's 32- or 64-bit type, where the Or is the
// only user of both shifts. It returns x and the right-rotate count n-k.
// Hashes and PRNGs are made of these; without ror each costs a copy, two
// shifts and an or.
func (fb *fnBuilder) rotateOf(v *ir.Value) (*ir.Value, int64, bool) {
	if v.Op != ir.OpOr || (v.Type != ir.I32 && v.Type != ir.I64) {
		return nil, 0, false
	}
	l, r := v.Args[0], v.Args[1]
	if l.Op == ir.OpLShr {
		l, r = r, l
	}
	if l.Op != ir.OpShl || r.Op != ir.OpLShr || l.Args[0] != r.Args[0] {
		return nil, 0, false
	}
	if l.Type != v.Type || r.Type != v.Type || fb.nuses[l.ID] != 1 || fb.nuses[r.ID] != 1 {
		return nil, 0, false
	}
	kl, kr := l.Args[1], r.Args[1]
	if kl.Op != ir.OpConst || kr.Op != ir.OpConst {
		return nil, 0, false
	}
	n := int64(v.Type.Bits())
	if kl.AuxInt <= 0 || kr.AuxInt <= 0 || kl.AuxInt+kr.AuxInt != n {
		return nil, 0, false
	}
	return l.Args[0], kr.AuxInt, true
}

func (fb *fnBuilder) canDeferCmp(v *ir.Value) bool {
	if fb.nuses[v.ID] == 0 {
		return false
	}
	for _, u := range fb.users[v.ID] {
		if u.v == nil {
			if u.b != v.Block || u.b.Kind != ir.BlockIf {
				return false
			}
			continue
		}
		if u.v.Op != ir.OpSelect || u.idx != 0 || u.v.Block != v.Block {
			return false
		}
	}
	return true
}

// isIndexCandidate reports whether v (an offset) can become index*scale.
func scaleOf(v *ir.Value) (*ir.Value, int, bool) {
	if (v.Type != ir.I64 && v.Type != ir.I32) || len(v.Args) != 2 {
		return nil, 0, false
	}
	c := v.Args[1]
	if c.Op != ir.OpConst {
		return nil, 0, false
	}
	switch v.Op {
	case ir.OpShl:
		if s := c.AuxInt; s >= 0 && s <= 3 {
			return v.Args[0], 1 << s, true
		}
	case ir.OpMul:
		switch c.AuxInt {
		case 1, 2, 4, 8:
			return v.Args[0], int(c.AuxInt), true
		}
	}
	return nil, 0, false
}

// addrMatch describes base + index*scale + disp (+ frame slot or symbol).
type addrMatch struct {
	base, index *ir.Value
	scale       int
	disp        int64
	slot        int // alloca slot, -1 if none
	sym         string
	symVal      *ir.Value
	consumed    []consumeEdge
}

// consumeEdge records that user folds val into an addressing mode.
type consumeEdge struct {
	val, user *ir.Value
}

func (fb *fnBuilder) isInternalGlobal(v *ir.Value) bool {
	if v.Op != ir.OpGlobalAddr {
		return false
	}
	g := fb.ms.globals[v.Sym]
	return g != nil && g.Linkage != ir.LinkImport
}

// matchAddr decomposes an address value. fold(x) says whether interior
// value x may be folded (not materialized). With top set, v itself is a
// PtrAdd being materialized (its own structure is always used).
func (fb *fnBuilder) matchAddr(v *ir.Value, site *ir.Value, top bool, fold func(*ir.Value) bool) addrMatch {
	am := addrMatch{slot: -1, scale: 1}
	var offs []*ir.Value // non-constant offsets (at most one)
	var owner *ir.Value  // PtrAdd owning offs[0]
	parent := site
	if top {
		parent = v
	}
	cur := v
	for depth := 0; cur.Op == ir.OpPtrAdd && depth < 6; depth++ {
		isTop := depth == 0 && top
		if !isTop && !fold(cur) {
			break
		}
		o := cur.Args[1]
		if o.Op == ir.OpConst && x86.FitsInt32(am.disp+o.ConstInt()) {
			am.disp += o.ConstInt()
		} else {
			if len(offs) == 1 {
				break
			}
			offs = append(offs, o)
			owner = cur
		}
		if !isTop {
			am.consumed = append(am.consumed, consumeEdge{cur, parent})
		}
		parent = cur
		cur = cur.Args[0]
	}
	switch {
	case cur.Op == ir.OpAlloca && fb.allocas[cur.ID] >= 0:
		am.slot = fb.allocas[cur.ID]
	case fb.isInternalGlobal(cur) && len(offs) == 0:
		am.sym = cur.Sym
		am.symVal = cur
		am.consumed = append(am.consumed, consumeEdge{cur, parent})
	default:
		am.base = cur
	}
	for _, o := range offs {
		if x, s, ok := scaleOf(o); ok && fold(o) {
			am.index, am.scale = x, s
			am.consumed = append(am.consumed, consumeEdge{o, owner})
			continue
		}
		if o.Op == ir.OpAdd && o.Type == ir.I64 && o.Args[1].Op == ir.OpConst && fold(o) {
			c := o.Args[1].ConstInt()
			if x, s, ok := scaleOf(o.Args[0]); ok && fold(o.Args[0]) && x86.FitsInt32(am.disp+c) {
				am.index, am.scale = x, s
				am.disp += c
				am.consumed = append(am.consumed, consumeEdge{o, owner}, consumeEdge{o.Args[0], o})
				continue
			}
		}
		am.index, am.scale = o, 1
	}
	return am
}

func (fb *fnBuilder) analyzeAddrs() {
	n := len(fb.absorb)
	mat := make([]bool, n) // must be materialized
	cand := func(v *ir.Value) bool {
		switch v.Op {
		case ir.OpPtrAdd, ir.OpShl, ir.OpMul, ir.OpAdd:
			return true
		}
		return false
	}
	// distinct users per value (a block control counts as one non-folding user)
	nusers := make([]int32, n)
	for _, b := range fb.order {
		for _, v := range b.Values {
			seen := map[*ir.Value]bool{}
			ctrl := false
			for _, u := range fb.users[v.ID] {
				if u.v == nil {
					ctrl = true
				} else {
					seen[u.v] = true
				}
			}
			nusers[v.ID] = int32(len(seen))
			if ctrl {
				nusers[v.ID]++
			}
		}
	}
	var count []int32
	for iter := 0; iter < 50; iter++ {
		count = make([]int32, n)
		consumers := map[[2]int]bool{}
		fold := func(x *ir.Value) bool { return cand(x) && !mat[x.ID] }
		site := func(addr, user *ir.Value, top bool) {
			am := fb.matchAddr(addr, user, top, fold)
			for _, c := range am.consumed {
				k := [2]int{c.val.ID, c.user.ID}
				if !consumers[k] {
					consumers[k] = true
					count[c.val.ID]++
				}
			}
		}
		for _, b := range fb.order {
			for _, v := range b.Values {
				switch v.Op {
				case ir.OpLoad, ir.OpStore, ir.OpAtomicLoad, ir.OpAtomicStore, ir.OpAtomicAdd, ir.OpAtomicXchg, ir.OpAtomicCAS,
					ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
					site(v.Args[0], v, false)
					if (v.Op == ir.OpMemcpy || v.Op == ir.OpMemmove) && v.Args[1].Op == ir.OpPtrAdd {
						site(v.Args[1], v, false)
					}
				case ir.OpPtrAdd:
					if mat[v.ID] {
						site(v, v, true)
					}
				}
			}
		}
		// Adds that are computed (not folded into addresses) can fold a
		// scaled operand: a + (x << k) as lea [a + x*2^k].
		for _, b := range fb.order {
			for _, v := range b.Values {
				if v.Op == ir.OpAdd && (mat[v.ID] || count[v.ID] < nusers[v.ID]) {
					if x := fb.addScaledArg(v, fold); x != nil {
						k := [2]int{x.ID, v.ID}
						if !consumers[k] {
							consumers[k] = true
							count[x.ID]++
						}
					}
				}
			}
		}
		changed := false
		for _, b := range fb.order {
			for _, v := range b.Values {
				if cand(v) && !mat[v.ID] && count[v.ID] < nusers[v.ID] {
					mat[v.ID] = true
					changed = true
				}
			}
		}
		if !changed {
			break
		}
	}
	for _, b := range fb.order {
		for _, v := range b.Values {
			if cand(v) && !mat[v.ID] && nusers[v.ID] > 0 && count[v.ID] == nusers[v.ID] {
				fb.absorb[v.ID] = true
			}
			// A global address with several uses that cannot all be folded
			// as RIP-relative operands is computed once into a register.
			if v.Op == ir.OpGlobalAddr && fb.nuses[v.ID] > 1 && count[v.ID] < nusers[v.ID] {
				fb.absorb[v.ID] = false
			}
		}
	}
}

// addScaledArg returns the scaled-index operand of an Add that can be
// folded into an LEA (nil if none).
func (fb *fnBuilder) addScaledArg(v *ir.Value, fold func(*ir.Value) bool) *ir.Value {
	if v.Type != ir.I64 && v.Type != ir.I32 {
		return nil
	}
	for i := 1; i >= 0; i-- {
		a, other := v.Args[i], v.Args[1-i]
		if _, _, ok := scaleOf(a); ok && fold(a) && a != other && other.Op != ir.OpConst {
			return a
		}
	}
	return nil
}

// loadFoldable reports whether the user u can take the load at argument i
// as a memory operand.
func (fb *fnBuilder) loadFoldable(u *ir.Value, i int, ld *ir.Value) bool {
	t := ld.Type
	small := t == ir.I1 || t == ir.I8 || t == ir.I16
	switch u.Op {
	case ir.OpAdd, ir.OpSub, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpMul:
		if small {
			return false
		}
		if i == 1 {
			return u.Args[0] != ld
		}
		return u.Op.IsCommutative() && u.Args[1] != ld && !(u.Args[1].Op == ir.OpLoad && fb.foldLd[u.Args[1].ID])
	case ir.OpICmp:
		if !fb.absorb[u.ID] {
			if u.Args[0] == u.Args[1] {
				return false
			}
		} else {
			// deferred compare: every use must be in the same memory epoch
			for _, w := range fb.users[u.ID] {
				ep := fb.endEp[u.Block.ID]
				if w.v != nil {
					ep = fb.epoch[w.v.ID]
				}
				if ep != fb.epoch[ld.ID] {
					return false
				}
			}
		}
		other := u.Args[1-i]
		if other == ld || (other.Op == ir.OpLoad && fb.foldLd[other.ID]) {
			return false
		}
		return true
	case ir.OpFAdd, ir.OpFSub, ir.OpFMul, ir.OpFDiv:
		if i == 1 {
			return u.Args[0] != ld
		}
		return u.Op.IsCommutative() && u.Args[1] != ld && !(u.Args[1].Op == ir.OpLoad && fb.foldLd[u.Args[1].ID])
	case ir.OpFSqrt, ir.OpFPExt, ir.OpFPTrunc, ir.OpFPToSI:
		return true
	case ir.OpSExt, ir.OpZExt:
		return t != ir.I1 || u.Op == ir.OpZExt
	case ir.OpSIToFP:
		return t == ir.I32 || t == ir.I64
	}
	return false
}

func (fb *fnBuilder) canFoldLoad(ld *ir.Value) bool {
	if fb.nuses[ld.ID] != 1 || len(fb.users[ld.ID]) != 1 {
		return false
	}
	u := fb.users[ld.ID][0]
	if u.v == nil || u.v.Block != ld.Block || fb.epoch[u.v.ID] != fb.epoch[ld.ID] {
		return false
	}
	return fb.loadFoldable(u.v, u.idx, ld)
}

// ---------------------------------------------------------------------------
// Emission helpers

func (fb *fnBuilder) emit(in *inst) *inst {
	in.pos = fb.curPos
	fb.cur.insts = append(fb.cur.insts, in)
	return in
}

func classOf(t ir.Type) regClass {
	if t.IsFloat() {
		return clsXMM
	}
	return clsGPR
}

func (fb *fnBuilder) newReg(t ir.Type) vreg { return fb.mf.newVreg(classOf(t)) }

// def returns the vreg holding v's result.
func (fb *fnBuilder) def(v *ir.Value) vreg {
	if r := fb.vregOf[v.ID]; r != noReg {
		return r
	}
	r := fb.newReg(v.Type)
	fb.vregOf[v.ID] = r
	return r
}

func (fb *fnBuilder) copy(dst, src vreg) {
	if dst != src {
		fb.emit(&inst{op: mCopy, sz: 8, a: regOp(dst), b: regOp(src)})
	}
}

// aluSize is the instruction size used for arithmetic on t.
func aluSize(t ir.Type) uint8 {
	if t.Size() == 8 {
		return 8
	}
	return 4
}

func (fb *fnBuilder) movImm(dst vreg, t ir.Type, x int64) {
	if x == 0 {
		fb.emit(&inst{op: mZero, sz: 4, a: regOp(dst)})
		return
	}
	sz := uint8(8)
	if t.Size() < 8 {
		sz = 4
		x = int64(uint32(x))
	}
	fb.emit(&inst{op: mMov, sz: sz, a: regOp(dst), b: immOp(x)})
}

// constReg materializes a constant into a fresh register.
func (fb *fnBuilder) constReg(v *ir.Value) vreg {
	r := fb.newReg(v.Type)
	fb.constInto(r, v)
	return r
}

func (fb *fnBuilder) constInto(r vreg, v *ir.Value) {
	if fb.ms.arm64 {
		fb.a64ConstInto(r, v)
		return
	}
	if v.Op == ir.OpUndef {
		if v.Type.IsFloat() {
			fb.emit(&inst{op: mZero, sz: 8, a: regOp(r)})
		} else {
			fb.movImm(r, v.Type, 0)
		}
		return
	}
	if v.Type.IsFloat() {
		bitsv := ir.ConstBits(v)
		if bitsv == 0 {
			fb.emit(&inst{op: mZero, sz: uint8(v.Type.Size()), a: regOp(r)})
			return
		}
		fb.emit(&inst{op: mMov, sz: uint8(v.Type.Size()), a: regOp(r), b: fb.floatConstMem(v)})
		return
	}
	fb.movImm(r, v.Type, v.ConstInt())
}

func (fb *fnBuilder) floatConstMem(v *ir.Value) opnd {
	bitsv := ir.ConstBits(v)
	if v.Type == ir.F32 {
		return symOp(poolSym, fb.ms.pool.add32(uint32(bitsv)))
	}
	return symOp(poolSym, fb.ms.pool.add64(bitsv))
}

// reg returns a register holding v, materializing absorbed values.
func (fb *fnBuilder) reg(v *ir.Value) vreg {
	if fb.ms.arm64 {
		return fb.a64Reg(v)
	}
	switch v.Op {
	case ir.OpConst, ir.OpUndef:
		return fb.constReg(v)
	case ir.OpGlobalAddr, ir.OpFuncAddr:
		if !fb.absorb[v.ID] {
			return fb.def(v)
		}
		r := fb.newReg(ir.Ptr)
		fb.addrOfSym(r, v)
		return r
	case ir.OpAlloca:
		r := fb.newReg(ir.Ptr)
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: slotOp(fb.allocas[v.ID], 0)})
		return r
	}
	if fb.absorb[v.ID] {
		switch v.Op {
		case ir.OpPtrAdd:
			r := fb.newReg(ir.Ptr)
			fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: fb.addrTop(v)})
			return r
		case ir.OpICmp, ir.OpFCmp:
			r := fb.newReg(ir.I1)
			fb.setcc(r, fb.cond(v))
			return r
		case ir.OpLoad:
			r := fb.newReg(v.Type)
			fb.load(r, v.Type, fb.addr(v.Args[0]))
			return r
		case ir.OpShl, ir.OpLShr, ir.OpMul, ir.OpAdd:
			// absorbed index expression (or rotate half) needed as a value: compute it now
			r := fb.newReg(v.Type)
			fb.genArith(v, r)
			return r
		case ir.OpParam:
			if r := fb.vregOf[v.ID]; r != noReg {
				return r
			}
			panic(fmt.Sprintf("backend: param v%d has no register", v.ID))
		case ir.OpPhi:
			return fb.def(v)
		}
	}
	return fb.def(v)
}

func (fb *fnBuilder) addrOfSym(r vreg, v *ir.Value) {
	if v.Op == ir.OpFuncAddr {
		if l, ok := fb.ms.funcLabel[v.Sym]; ok {
			fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: labelOp(l)})
			return
		}
		fb.emit(&inst{op: mMov, sz: 8, a: regOp(r), b: gotOp(v.Sym)})
		return
	}
	if fb.isInternalGlobal(v) {
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: symOp(v.Sym, 0)})
		return
	}
	if _, ok := fb.ms.funcLabel[v.Sym]; ok {
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: labelOp(fb.ms.funcLabel[v.Sym])})
		return
	}
	fb.emit(&inst{op: mMov, sz: 8, a: regOp(r), b: gotOp(v.Sym)})
}

// immOf reports whether v is an integer constant usable as an imm32 for an
// operation of size sz.
func immOf(v *ir.Value, sz uint8) (int64, bool) {
	if v.Op == ir.OpUndef && !v.Type.IsFloat() {
		return 0, true
	}
	if v.Op != ir.OpConst || v.Type.IsFloat() {
		return 0, false
	}
	x := v.ConstInt()
	if sz < 8 {
		x = int64(int32(x))
	}
	if x86.FitsInt32(x) {
		return x, true
	}
	return 0, false
}

// src returns an operand for v: an immediate (if allowed), a folded load's
// memory operand, a float constant from the pool (if mem allowed), or a register.
func (fb *fnBuilder) src(v *ir.Value, sz uint8, allowImm, allowMem bool) opnd {
	if allowImm {
		if x, ok := immOf(v, sz); ok {
			return immOp(x)
		}
	}
	if allowMem {
		if v.Op == ir.OpLoad && fb.foldLd[v.ID] {
			return fb.addr(v.Args[0])
		}
		if v.Op == ir.OpConst && v.Type.IsFloat() && ir.ConstBits(v) != 0 {
			return fb.floatConstMem(v)
		}
	}
	return regOp(fb.reg(v))
}

func (fb *fnBuilder) addr(p *ir.Value) opnd {
	return fb.addrFrom(fb.matchAddr(p, nil, false, fb.foldable))
}

func (fb *fnBuilder) addrTop(p *ir.Value) opnd {
	return fb.addrFrom(fb.matchAddr(p, p, true, fb.foldable))
}

func (fb *fnBuilder) foldable(x *ir.Value) bool {
	switch x.Op {
	case ir.OpPtrAdd, ir.OpShl, ir.OpMul, ir.OpAdd:
		return fb.absorb[x.ID]
	}
	return false
}

// addrFrom builds a memory operand, inserting LEAs for combinations x86
// cannot encode directly.
func (fb *fnBuilder) addrFrom(am addrMatch) opnd {
	o := opnd{kind: oMem, reg: noReg, base: noReg, index: noReg, scale: uint8(am.scale), disp: am.disp}
	if am.base != nil {
		o.base = fb.reg(am.base)
	}
	if am.index != nil {
		o.index = fb.reg(am.index)
	}
	switch {
	case am.sym != "":
		if o.base == noReg && o.index == noReg {
			o.sym = am.sym
			return o
		}
		t := fb.newReg(ir.Ptr)
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(t), b: symOp(am.sym, 0)})
		return fb.combineBase(o, t)
	case am.slot >= 0:
		if o.base == noReg {
			o.frame = fSlot
			o.slot = am.slot
			return o
		}
		t := fb.newReg(ir.Ptr)
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(t), b: slotOp(am.slot, 0)})
		return fb.combineBase(o, t)
	}
	if o.base == noReg && o.index != noReg && o.scale == 1 {
		o.base, o.index = o.index, noReg
	}
	if o.base == noReg && o.index == noReg {
		// absolute address constant
		t := fb.newReg(ir.Ptr)
		fb.movImm(t, ir.I64, o.disp)
		o.base = t
		o.disp = 0
	}
	return o
}

// combineBase adds register t to memory operand o (which has no symbol/frame).
func (fb *fnBuilder) combineBase(o opnd, t vreg) opnd {
	if o.index == noReg {
		o.index = o.base
		o.scale = 1
		o.base = t
		return o
	}
	// base + index both used: fold base into t
	t2 := fb.newReg(ir.Ptr)
	fb.emit(&inst{op: mLea, sz: 8, a: regOp(t2), b: opnd{kind: oMem, reg: noReg, base: t, index: o.base, scale: 1}})
	o.base = t2
	return o
}

func (fb *fnBuilder) load(dst vreg, t ir.Type, m opnd) {
	switch t {
	case ir.I1, ir.I8:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(dst), b: m})
	case ir.I16:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 2, a: regOp(dst), b: m})
	default:
		fb.emit(&inst{op: mMov, sz: uint8(t.Size()), a: regOp(dst), b: m})
	}
}

// storeVal stores value v (of type t) to memory m.
func (fb *fnBuilder) storeVal(m opnd, v *ir.Value) {
	t := v.Type
	sz := uint8(t.Size())
	if v.Op == ir.OpConst || v.Op == ir.OpUndef {
		var x int64
		if v.Op == ir.OpConst {
			if t.IsFloat() {
				x = int64(ir.ConstBits(v))
				if t == ir.F32 {
					x = int64(int32(x))
				}
			} else {
				x = v.ConstInt()
			}
		}
		if x86.FitsInt32(x) {
			fb.emit(&inst{op: mMov, sz: sz, a: m, b: immOp(x)})
			return
		}
		if t.IsFloat() {
			r := fb.mf.newVreg(clsGPR)
			fb.movImm(r, ir.I64, x)
			fb.emit(&inst{op: mMov, sz: sz, a: m, b: regOp(r)})
			return
		}
	}
	fb.emit(&inst{op: mMov, sz: sz, a: m, b: regOp(fb.reg(v))})
}

// ---------------------------------------------------------------------------
// Conditions

func intCond(p ir.Pred) x86.Cond {
	switch p {
	case ir.PredEQ:
		return x86.CondE
	case ir.PredNE:
		return x86.CondNE
	case ir.PredSLT:
		return x86.CondL
	case ir.PredSLE:
		return x86.CondLE
	case ir.PredSGT:
		return x86.CondG
	case ir.PredSGE:
		return x86.CondGE
	case ir.PredULT:
		return x86.CondB
	case ir.PredULE:
		return x86.CondBE
	case ir.PredUGT:
		return x86.CondA
	case ir.PredUGE:
		return x86.CondAE
	}
	panic(fmt.Sprintf("backend: bad int predicate %v", p))
}

// fcmpPlan returns (swap operands, condition) for ucomis.
func fcmpPlan(p ir.Pred) (bool, condExpr) {
	switch p {
	case ir.PredFEQ, ir.PredEQ:
		return false, condExpr{cAnd, x86.CondE, x86.CondNP}
	case ir.PredFNE, ir.PredNE:
		return false, condExpr{cOr, x86.CondNE, x86.CondP}
	case ir.PredFGT, ir.PredSGT, ir.PredUGT:
		return false, condExpr{cSingle, x86.CondA, 0}
	case ir.PredFGE, ir.PredSGE, ir.PredUGE:
		return false, condExpr{cSingle, x86.CondAE, 0}
	case ir.PredFLT, ir.PredSLT, ir.PredULT:
		return true, condExpr{cSingle, x86.CondA, 0}
	case ir.PredFLE, ir.PredSLE, ir.PredULE:
		return true, condExpr{cSingle, x86.CondAE, 0}
	case ir.PredFUNO:
		return false, condExpr{cSingle, x86.CondP, 0}
	case ir.PredFORD:
		return false, condExpr{cSingle, x86.CondNP, 0}
	}
	panic(fmt.Sprintf("backend: bad float predicate %v", p))
}

func ucomis(t ir.Type) x86.SSEOp {
	if t == ir.F32 {
		return x86.UCOMISS
	}
	return x86.UCOMISD
}

// cond emits the flag-setting instruction(s) for an I1 value and returns
// the condition under which it is true. Nothing that clobbers flags may be
// emitted between this and the consumer.
func (fb *fnBuilder) cond(c *ir.Value) condExpr {
	if fb.ms.arm64 {
		return fb.a64CondOf(c)
	}
	if fb.absorb[c.ID] && (c.Op == ir.OpICmp || c.Op == ir.OpFCmp) {
		return fb.emitCmp(c)
	}
	r := fb.reg(c)
	fb.emit(&inst{op: mTest, sz: 1, a: regOp(r), b: regOp(r)})
	return condExpr{cSingle, x86.CondNE, 0}
}

// emitCmp emits the compare for an ICmp/FCmp and returns its condition.
// All operand materialization happens before the compare itself.
func (fb *fnBuilder) emitCmp(c *ir.Value) condExpr {
	a, b := c.Args[0], c.Args[1]
	if c.Op == ir.OpFCmp {
		swap, ce := fcmpPlan(ir.Pred(c.AuxInt))
		if swap {
			a, b = b, a
		}
		ra := fb.reg(a)
		ob := fb.src(b, 8, false, true)
		fb.emit(&inst{op: mSSE, sse: ucomis(a.Type), a: regOp(ra), b: ob})
		return ce
	}
	p := ir.Pred(c.AuxInt)
	sz := uint8(a.Type.Size())
	// put the constant / memory operand second
	_, aImm := immOf(a, sz)
	if aImm && !isImm(b, sz) {
		a, b = b, a
		p = p.Swapped()
	} else if a.Op == ir.OpLoad && fb.foldLd[a.ID] && !isImm(b, sz) {
		// cmp [mem], reg is fine
		ma := fb.addr(a.Args[0])
		rb := fb.reg(b)
		fb.emit(&inst{op: mALU, sub: uint8(x86.CMP), sz: sz, a: ma, b: regOp(rb)})
		return condExpr{cSingle, intCond(p), 0}
	}
	if x, ok := immOf(b, sz); ok && x == 0 && (p == ir.PredEQ || p == ir.PredNE || p == ir.PredSLT || p == ir.PredSGE) {
		var oa opnd
		if a.Op == ir.OpLoad && fb.foldLd[a.ID] {
			oa = fb.addr(a.Args[0])
			fb.emit(&inst{op: mALU, sub: uint8(x86.CMP), sz: sz, a: oa, b: immOp(0)})
		} else {
			ra := fb.reg(a)
			fb.emit(&inst{op: mTest, sz: sz, a: regOp(ra), b: regOp(ra)})
		}
		switch p {
		case ir.PredSLT:
			return condExpr{cSingle, x86.CondS, 0}
		case ir.PredSGE:
			return condExpr{cSingle, x86.CondNS, 0}
		}
		return condExpr{cSingle, intCond(p), 0}
	}
	var oa opnd
	if a.Op == ir.OpLoad && fb.foldLd[a.ID] {
		oa = fb.addr(a.Args[0])
	} else {
		oa = regOp(fb.reg(a))
	}
	ob := fb.src(b, sz, true, oa.kind == oReg)
	if x, ok := immOf(b, sz); ok && ob.kind == oImm {
		ob = immOp(normImm(x, sz))
	}
	fb.emit(&inst{op: mALU, sub: uint8(x86.CMP), sz: sz, a: oa, b: ob})
	return condExpr{cSingle, intCond(p), 0}
}

func normImm(x int64, sz uint8) int64 {
	switch sz {
	case 1:
		return int64(int8(x))
	case 2:
		return int64(int16(x))
	}
	return x
}

func isImm(v *ir.Value, sz uint8) bool {
	_, ok := immOf(v, sz)
	return ok
}

// setcc materializes a condition into an I1 register.
func (fb *fnBuilder) setcc(r vreg, ce condExpr) {
	switch ce.mode {
	case cSingle:
		fb.emit(&inst{op: mSetcc, sz: 1, cc: ce.c1, a: regOp(r)})
	default:
		t := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mSetcc, sz: 1, cc: ce.c1, a: regOp(r)})
		fb.emit(&inst{op: mSetcc, sz: 1, cc: ce.c2, a: regOp(t)})
		op := x86.AND
		if ce.mode == cOr {
			op = x86.OR
		}
		fb.emit(&inst{op: mALU, sub: uint8(op), sz: 4, a: regOp(r), b: regOp(t)})
	}
}

// ---------------------------------------------------------------------------
// Function body

func (fb *fnBuilder) build() error {
	f := fb.f
	fb.analyze()
	mf := fb.mf
	// Allocas get frame slots.
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpAlloca {
			size, align := v.AuxInt, v.Aux2
			if size <= 0 {
				size = 1
			}
			if align <= 0 {
				align = 1
			}
			if align&(align-1) != 0 {
				return fmt.Errorf("%s: alloca alignment %d is not a power of two", f.Name, align)
			}
			fb.allocas[v.ID] = mf.newSlot(size, align)
		}
	}
	// Prologue block (parameter moves) then one block per IR block.
	pro := &mblock{id: 0, name: "prologue"}
	mf.blocks = append(mf.blocks, pro)
	for _, b := range fb.order {
		mb := &mblock{id: len(mf.blocks), name: b.String()}
		fb.mblk[b.ID] = mb
		mf.blocks = append(mf.blocks, mb)
	}
	pro.term = term{kind: tJmp, succs: []*mblock{fb.mblk[f.Entry().ID]}}
	fb.cur = pro
	fb.curPos = f.Pos
	if err := fb.lowerParams(); err != nil {
		return err
	}
	for _, b := range fb.order {
		fb.cur = fb.mblk[b.ID]
		for _, v := range b.Values {
			if fb.absorb[v.ID] {
				continue
			}
			if fb.nuses[v.ID] == 0 && !v.Op.HasSideEffects() {
				continue // dead pure value
			}
			fb.curPos = v.Pos
			if err := fb.value(v); err != nil {
				return fmt.Errorf("%s: v%d (%s): %w", f.Name, v.ID, v.Op, err)
			}
		}
		if len(b.Controls) > 0 && b.Controls[0].Pos.Known() {
			fb.curPos = b.Controls[0].Pos
		}
		if err := fb.terminator(b); err != nil {
			return fmt.Errorf("%s: b%d: %w", f.Name, b.ID, err)
		}
		if b.Pos.Known() {
			fb.cur.term.pos = b.Pos
		} else {
			fb.cur.term.pos = fb.curPos
		}
	}
	fb.curPos = ir.Pos{}
	fb.phiCopies()
	return nil
}

func (fb *fnBuilder) terminator(b *ir.Block) error {
	mb := fb.cur
	succ := func(i int) *mblock { return fb.mblk[b.Succs[i].ID] }
	switch b.Kind {
	case ir.BlockPlain:
		mb.term = term{kind: tJmp, succs: []*mblock{succ(0)}}
	case ir.BlockIf:
		c := b.Controls[0]
		ce := fb.cond(c)
		mb.term = term{kind: tBr, cond: ce, succs: []*mblock{succ(0), succ(1)}}
	case ir.BlockRet:
		if fb.ms.arm64 {
			fb.a64LowerReturn(b)
			break
		}
		fb.lowerReturn(b)
	case ir.BlockUnreachable:
		mb.term = term{kind: tUnreachable}
	case ir.BlockSwitch:
		c := b.Controls[0]
		sz := uint8(c.Type.Size())
		r := fb.reg(c)
		vals := make([]int64, len(b.SwitchVals))
		for i, x := range b.SwitchVals {
			vals[i] = ir.NormInt(c.Type, x)
		}
		var ss []*mblock
		for i := range b.Succs {
			ss = append(ss, succ(i))
		}
		t1, t2 := fb.mf.newVreg(clsGPR), fb.mf.newVreg(clsGPR)
		fb.mf.noSpill[t1], fb.mf.noSpill[t2] = true, true
		mb.term = term{kind: tSwitch, reg: r, sz: sz, vals: vals, succs: ss, t1: t1, t2: t2}
	default:
		return fmt.Errorf("unknown block kind %v", b.Kind)
	}
	return nil
}

// ---------------------------------------------------------------------------
// Values

func (fb *fnBuilder) value(v *ir.Value) error {
	if fb.ms.arm64 {
		return fb.a64Value(v)
	}
	switch v.Op {
	case ir.OpCopy:
		fb.copy(fb.def(v), fb.reg(v.Args[0]))
	case ir.OpAdd, ir.OpSub, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpShl, ir.OpLShr, ir.OpAShr, ir.OpNeg, ir.OpNot:
		fb.genArith(v, fb.def(v))
	case ir.OpSDiv, ir.OpUDiv, ir.OpSRem, ir.OpURem:
		fb.genDiv(v)
	case ir.OpFAdd, ir.OpFSub, ir.OpFMul, ir.OpFDiv, ir.OpFNeg, ir.OpFSqrt, ir.OpFAbs, ir.OpFMin, ir.OpFMax:
		fb.genFloat(v)
	case ir.OpICmp, ir.OpFCmp:
		fb.setcc(fb.def(v), fb.emitCmp(v))
	case ir.OpSExt, ir.OpZExt, ir.OpTrunc, ir.OpSIToFP, ir.OpUIToFP, ir.OpFPToSI, ir.OpFPToUI, ir.OpFPExt, ir.OpFPTrunc, ir.OpBitcast:
		fb.genConv(v)
	case ir.OpSelect:
		fb.genSelect(v)
	case ir.OpLoad:
		fb.load(fb.def(v), v.Type, fb.addr(v.Args[0]))
	case ir.OpStore:
		fb.storeVal(fb.addr(v.Args[0]), v.Args[1])
	case ir.OpPtrAdd:
		fb.emit(&inst{op: mLea, sz: 8, a: regOp(fb.def(v)), b: fb.addrTop(v)})
	case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
		return fb.genMem(v)
	case ir.OpCall, ir.OpCallInd:
		return fb.lowerCall(v)
	case ir.OpAtomicLoad:
		fb.load(fb.def(v), v.Type, fb.addr(v.Args[0]))
	case ir.OpAtomicStore:
		m := fb.addr(v.Args[0])
		t := fb.newReg(v.Args[1].Type)
		fb.valueInto(t, v.Args[1])
		if v.Args[1].Type.IsFloat() {
			g := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: mMov, sz: uint8(v.Args[1].Type.Size()), a: regOp(g), b: regOp(t)})
			t = g
		}
		fb.emit(&inst{op: mXchg, sz: uint8(v.Args[1].Type.Size()), a: m, b: regOp(t)})
	case ir.OpAtomicAdd, ir.OpAtomicXchg:
		if v.Type.IsFloat() {
			return fmt.Errorf("float atomic")
		}
		m := fb.addr(v.Args[0])
		d := fb.def(v)
		fb.valueInto(d, v.Args[1])
		op := mXadd
		if v.Op == ir.OpAtomicXchg {
			op = mXchg
		}
		fb.emit(&inst{op: op, sz: uint8(v.Type.Size()), a: m, b: regOp(d)})
	case ir.OpAtomicCAS:
		t := v.Args[1].Type
		m := fb.addr(v.Args[0])
		nw := fb.reg(v.Args[2])
		exp := fb.reg(v.Args[1])
		fb.copy(rRAX, exp)
		fb.emit(&inst{op: mCmpxchg, sz: uint8(t.Size()), a: m, b: regOp(nw), uses: []vreg{rRAX}, defs: []vreg{rRAX}})
		fb.emit(&inst{op: mSetcc, sz: 1, cc: x86.CondE, a: regOp(fb.def(v))})
	case ir.OpFence:
		fb.emit(&inst{op: mMfence})
	case ir.OpGlobalAddr, ir.OpFuncAddr:
		fb.addrOfSym(fb.def(v), v)
	case ir.OpPhi, ir.OpParam, ir.OpConst, ir.OpUndef, ir.OpAlloca:
		// handled elsewhere
	default:
		return fmt.Errorf("unsupported op %s", v.Op)
	}
	return nil
}

// valueInto puts v into register d (copying or materializing).
func (fb *fnBuilder) valueInto(d vreg, v *ir.Value) {
	switch v.Op {
	case ir.OpConst, ir.OpUndef:
		fb.constInto(d, v)
		return
	}
	fb.copy(d, fb.reg(v))
}

func (fb *fnBuilder) alu(op x86.ALUOp, sz uint8, d vreg, b opnd) {
	fb.emit(&inst{op: mALU, sub: uint8(op), sz: sz, a: regOp(d), b: b})
}

func (fb *fnBuilder) shiftImm(op x86.ShiftOp, sz uint8, d vreg, n int64) {
	if n == 0 {
		return
	}
	fb.emit(&inst{op: mShift, sub: uint8(op), sz: sz, a: regOp(d), b: immOp(n)})
}

// genArith emits integer arithmetic for v into d.
func (fb *fnBuilder) genArith(v *ir.Value, d vreg) {
	t := v.Type
	sz := aluSize(t)
	if t == ir.I1 {
		// keep I1 values 0/1: arithmetic is modulo 2
		var o ir.Op
		switch v.Op {
		case ir.OpAdd, ir.OpSub:
			o = ir.OpXor
		case ir.OpMul:
			o = ir.OpAnd
		case ir.OpNeg:
			fb.valueInto(d, v.Args[0])
			return
		}
		if o != 0 {
			ob := fb.src(v.Args[1], 4, true, false)
			fb.valueInto(d, v.Args[0])
			fb.alu(map[ir.Op]x86.ALUOp{ir.OpXor: x86.XOR, ir.OpAnd: x86.AND}[o], 4, d, ob)
			return
		}
	}
	switch v.Op {
	case ir.OpNeg:
		fb.valueInto(d, v.Args[0])
		fb.emit(&inst{op: mUnary, sub: uint8(x86.NEG), sz: sz, a: regOp(d)})
		return
	case ir.OpNot:
		fb.valueInto(d, v.Args[0])
		if t == ir.I1 {
			fb.alu(x86.XOR, 4, d, immOp(1))
		} else {
			fb.emit(&inst{op: mUnary, sub: uint8(x86.NOT), sz: sz, a: regOp(d)})
		}
		return
	case ir.OpShl, ir.OpLShr, ir.OpAShr:
		fb.genShift(v, d)
		return
	}
	a, b := v.Args[0], v.Args[1]
	if v.Op.IsCommutative() {
		if isImm(a, sz) && !isImm(b, sz) || (a.Op == ir.OpLoad && fb.foldLd[a.ID]) {
			a, b = b, a
		}
	}
	switch v.Op {
	case ir.OpAdd:
		if sc := fb.addScaledArg(v, fb.foldable); sc != nil {
			x, s, _ := scaleOf(sc)
			other := v.Args[0]
			if other == sc {
				other = v.Args[1]
			}
			m := memBase(fb.reg(other), 0)
			m.index, m.scale = fb.reg(x), uint8(s)
			fb.emit(&inst{op: mLea, sz: sz, a: regOp(d), b: m})
			return
		}
		if x, ok := immOf(b, sz); ok {
			ra := fb.reg(a)
			if x == 0 {
				fb.copy(d, ra)
				return
			}
			fb.emit(&inst{op: mLea, sz: sz, a: regOp(d), b: memBase(ra, x)})
			return
		}
		if b.Op == ir.OpLoad && fb.foldLd[b.ID] {
			fb.valueInto(d, a)
			fb.alu(x86.ADD, sz, d, fb.addr(b.Args[0]))
			return
		}
		ra, rb := fb.reg(a), fb.reg(b)
		m := memBase(ra, 0)
		m.index, m.scale = rb, 1
		fb.emit(&inst{op: mLea, sz: sz, a: regOp(d), b: m})
		return
	case ir.OpSub:
		if x, ok := immOf(b, sz); ok && x86.FitsInt32(-x) {
			ra := fb.reg(a)
			if x == 0 {
				fb.copy(d, ra)
				return
			}
			fb.emit(&inst{op: mLea, sz: sz, a: regOp(d), b: memBase(ra, -x)})
			return
		}
		if x, ok := immOf(a, sz); ok && x == 0 {
			fb.valueInto(d, b)
			fb.emit(&inst{op: mUnary, sub: uint8(x86.NEG), sz: sz, a: regOp(d)})
			return
		}
		ob := fb.src(b, sz, true, true)
		fb.valueInto(d, a)
		fb.alu(x86.SUB, sz, d, ob)
		return
	case ir.OpMul:
		if b.Op == ir.OpConst {
			c := b.ConstInt()
			if sz == 4 {
				c = int64(int32(c))
			}
			if fb.mulConst(d, a, c, sz) {
				return
			}
		}
		ob := fb.src(b, sz, false, true)
		fb.valueInto(d, a)
		fb.emit(&inst{op: mImul2, sz: sz, a: regOp(d), b: ob})
		return
	case ir.OpAnd:
		if b.Op == ir.OpConst {
			c := uint64(b.ConstInt())
			if t.Size() < 8 {
				c &= 0xffffffff
			}
			switch {
			case c == 0xff && t.Size() > 1:
				fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(d), b: regOp(fb.reg(a))})
				return
			case c == 0xffff && t.Size() > 2:
				fb.emit(&inst{op: mMovzx, sz: 4, sz2: 2, a: regOp(d), b: regOp(fb.reg(a))})
				return
			case c == 0xffffffff && t.Size() == 8:
				fb.emit(&inst{op: mMovzx, sz: 4, sz2: 4, a: regOp(d), b: regOp(fb.reg(a))})
				return
			}
		}
		ob := fb.src(b, sz, true, true)
		fb.valueInto(d, a)
		fb.alu(x86.AND, sz, d, ob)
		return
	case ir.OpOr, ir.OpXor:
		if x, k, ok := fb.rotateOf(v); ok && fb.absorb[v.Args[0].ID] && fb.absorb[v.Args[1].ID] {
			fb.valueInto(d, x)
			fb.shiftImm(x86.ROR, sz, d, k)
			return
		}
		if v.Op == ir.OpXor && b.Op == ir.OpConst && b.ConstInt() == -1 && t != ir.I1 {
			fb.valueInto(d, a)
			fb.emit(&inst{op: mUnary, sub: uint8(x86.NOT), sz: sz, a: regOp(d)})
			return
		}
		ob := fb.src(b, sz, true, true)
		fb.valueInto(d, a)
		op := x86.OR
		if v.Op == ir.OpXor {
			op = x86.XOR
		}
		fb.alu(op, sz, d, ob)
		return
	}
	panic("genArith: " + v.Op.String())
}

// mulConst emits d = a*c using shifts/LEA/imul-imm; reports success.
func (fb *fnBuilder) mulConst(d vreg, a *ir.Value, c int64, sz uint8) bool {
	switch {
	case c == 0:
		fb.movImm(d, ir.I32, 0)
		return true
	case c == 1:
		fb.valueInto(d, a)
		return true
	case c == -1:
		fb.valueInto(d, a)
		fb.emit(&inst{op: mUnary, sub: uint8(x86.NEG), sz: sz, a: regOp(d)})
		return true
	case c == 3 || c == 5 || c == 9:
		ra := fb.reg(a)
		m := memBase(ra, 0)
		m.index, m.scale = ra, uint8(c-1)
		fb.emit(&inst{op: mLea, sz: sz, a: regOp(d), b: m})
		return true
	case c > 0 && c&(c-1) == 0:
		fb.valueInto(d, a)
		fb.shiftImm(x86.SHL, sz, d, int64(bits.TrailingZeros64(uint64(c))))
		return true
	case x86.FitsInt32(c):
		fb.emit(&inst{op: mImul3, sz: sz, a: regOp(d), b: regOp(fb.reg(a)), imm: c})
		return true
	}
	return false
}

func (fb *fnBuilder) genShift(v *ir.Value, d vreg) {
	t := v.Type
	a, cnt := v.Args[0], v.Args[1]
	nbits := int64(t.Bits())
	if t == ir.I1 {
		fb.valueInto(d, a)
		return
	}
	sz := aluSize(t)
	small := t == ir.I8 || t == ir.I16
	prep := func() {
		switch {
		case v.Op == ir.OpLShr && small:
			fb.emit(&inst{op: mMovzx, sz: 4, sz2: uint8(t.Size()), a: regOp(d), b: regOp(fb.reg(a))})
		case v.Op == ir.OpAShr && small:
			fb.emit(&inst{op: mMovsx, sz: 4, sz2: uint8(t.Size()), a: regOp(d), b: regOp(fb.reg(a))})
		default:
			fb.valueInto(d, a)
		}
	}
	op := x86.SHL
	switch v.Op {
	case ir.OpLShr:
		op = x86.SHR
	case ir.OpAShr:
		op = x86.SAR
	}
	if cnt.Op == ir.OpConst {
		n := int64(uint64(cnt.AuxInt) % uint64(nbits))
		if cnt.Type != ir.I64 {
			n = int64(ir.Mask(cnt.Type, uint64(cnt.AuxInt)) % uint64(nbits))
		}
		prep()
		fb.shiftImm(op, sz, d, n)
		return
	}
	rc := fb.reg(cnt)
	prep()
	fb.copy(rRCX, rc)
	if small {
		fb.alu(x86.AND, 4, rRCX, immOp(nbits-1))
	}
	fb.emit(&inst{op: mShift, sub: uint8(op), sz: sz, a: regOp(d), uses: []vreg{rRCX}})
}

// extendTo32 returns a register holding v extended to 32 bits.
func (fb *fnBuilder) extend32(v *ir.Value, signed bool) vreg {
	r := fb.reg(v)
	t := v.Type
	if t.Size() >= 4 {
		return r
	}
	d := fb.mf.newVreg(clsGPR)
	switch {
	case t == ir.I1:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(d), b: regOp(r)})
	case signed:
		fb.emit(&inst{op: mMovsx, sz: 4, sz2: uint8(t.Size()), a: regOp(d), b: regOp(r)})
	default:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: uint8(t.Size()), a: regOp(d), b: regOp(r)})
	}
	return d
}

func (fb *fnBuilder) genDiv(v *ir.Value) {
	t := v.Type
	signed := v.Op == ir.OpSDiv || v.Op == ir.OpSRem
	rem := v.Op == ir.OpSRem || v.Op == ir.OpURem
	d := fb.def(v)
	if b := v.Args[1]; b.Op == ir.OpConst && t != ir.I1 {
		if fb.divConst(v, d, b.ConstInt()) {
			return
		}
	}
	sz := aluSize(t)
	ra := fb.extend32(v.Args[0], signed)
	rb := fb.extend32(v.Args[1], signed)
	fb.copy(rRAX, ra)
	if signed {
		fb.emit(&inst{op: mCqo, sz: sz, uses: []vreg{rRAX}, defs: []vreg{rRDX}})
	} else {
		fb.emit(&inst{op: mZero, sz: 4, a: regOp(rRDX)})
	}
	op := x86.DIV
	if signed {
		op = x86.IDIV
	}
	fb.emit(&inst{op: mUnary, sub: uint8(op), sz: sz, b: regOp(rb), uses: []vreg{rRAX, rRDX}, defs: []vreg{rRAX, rRDX}})
	if rem {
		fb.copy(d, rRDX)
	} else {
		fb.copy(d, rRAX)
	}
}

// divConst lowers division by a constant without a div instruction where
// profitable. Reports whether it handled v.
func (fb *fnBuilder) divConst(v *ir.Value, d vreg, c int64) bool {
	t := v.Type
	signed := v.Op == ir.OpSDiv || v.Op == ir.OpSRem
	rem := v.Op == ir.OpSRem || v.Op == ir.OpURem
	nb := t.Bits()
	uc := ir.Mask(t, uint64(c))
	if uc == 0 {
		return false
	}
	sz := aluSize(t)
	if !signed {
		if k, ok := ir.IsPow2(uc); ok {
			if rem {
				ra := fb.reg(v.Args[0])
				mask := int64(uc - 1)
				if x86.FitsInt32(mask) {
					fb.copy(d, ra)
					fb.alu(x86.AND, sz, d, immOp(mask))
				} else {
					m := fb.mf.newVreg(clsGPR)
					fb.movImm(m, ir.I64, mask)
					fb.copy(d, ra)
					fb.alu(x86.AND, sz, d, regOp(m))
				}
				return true
			}
			ra := fb.extend32(v.Args[0], false)
			fb.copy(d, ra)
			fb.shiftImm(x86.SHR, sz, d, int64(k))
			return true
		}
		if nb == 32 || nb == 64 {
			fb.udivMagic(v, d, uc, rem)
			return true
		}
		return false
	}
	sc := ir.NormInt(t, c)
	if sc == 1 || sc == -1 || sc == math.MinInt64 || (nb == 32 && sc == math.MinInt32) {
		return false
	}
	if nb != 32 && nb != 64 {
		return false
	}
	abs := sc
	if abs < 0 {
		abs = -abs
	}
	if k, ok := ir.IsPow2(uint64(abs)); ok && abs > 0 {
		// q = (x + ((x >> (n-1)) >>> (n-k))) >> k
		x := fb.reg(v.Args[0])
		tmp := fb.mf.newVreg(clsGPR)
		fb.copy(tmp, x)
		fb.shiftImm(x86.SAR, sz, tmp, int64(nb-1))
		fb.shiftImm(x86.SHR, sz, tmp, int64(nb-k))
		m := memBase(tmp, 0)
		m.index, m.scale = x, 1
		biased := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mLea, sz: sz, a: regOp(biased), b: m})
		if rem {
			// r = x - (biased & -2^k)
			if x86.FitsInt32(-int64(1) << k) {
				fb.alu(x86.AND, sz, biased, immOp(-int64(1)<<k))
			} else {
				mk := fb.mf.newVreg(clsGPR)
				fb.movImm(mk, ir.I64, -int64(1)<<k)
				fb.alu(x86.AND, sz, biased, regOp(mk))
			}
			fb.copy(d, x)
			fb.alu(x86.SUB, sz, d, regOp(biased))
			return true
		}
		fb.copy(d, biased)
		fb.shiftImm(x86.SAR, sz, d, int64(k))
		if sc < 0 {
			fb.emit(&inst{op: mUnary, sub: uint8(x86.NEG), sz: sz, a: regOp(d)})
		}
		return true
	}
	fb.sdivMagic(v, d, sc, rem)
	return true
}

// udivMagic: unsigned division by a non-power-of-two constant (32/64-bit).
func (fb *fnBuilder) udivMagic(v *ir.Value, d vreg, c uint64, rem bool) {
	t := v.Type
	nb := uint(t.Bits())
	sz := aluSize(t)
	x := fb.reg(v.Args[0])
	// Granlund-Montgomery: l = ceil(log2 c), m = floor(2^nb*(2^l-c)/c) + 1,
	// t1 = mulhi(m, x), q = (t1 + ((x - t1) >> 1)) >> (l-1).
	l := uint(bits.Len64(c - 1)) // ceil(log2 c); 2^(l-1) < c < 2^l
	h := (uint64(1) << l) - c    // wraps correctly for l == 64
	var mlo uint64
	if nb == 64 {
		q, _ := bits.Div64(h, 0, c) // h < c
		mlo = q + 1
	} else {
		mlo = ((h<<32)/c + 1) & 0xffffffff
	}
	// t1 = mulhi(x, m)
	mr := fb.mf.newVreg(clsGPR)
	xr := x
	if nb == 32 {
		// use 64-bit multiply on zero-extended x
		xz := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 4, a: regOp(xz), b: regOp(x)})
		xr = xz
		fb.movImm(mr, ir.I64, int64(mlo))
		t1 := fb.mf.newVreg(clsGPR)
		fb.copy(t1, xr)
		fb.emit(&inst{op: mImul2, sz: 8, a: regOp(t1), b: regOp(mr)})
		fb.shiftImm(x86.SHR, 8, t1, 32)
		// q = (t1 + ((x - t1) >> 1)) >> (l-1)
		q := fb.mf.newVreg(clsGPR)
		fb.copy(q, xr)
		fb.alu(x86.SUB, 4, q, regOp(t1))
		fb.shiftImm(x86.SHR, 4, q, 1)
		fb.alu(x86.ADD, 4, q, regOp(t1))
		fb.shiftImm(x86.SHR, 4, q, int64(l-1))
		fb.finishURem(d, q, x, c, sz, rem)
		return
	}
	fb.movImm(mr, ir.I64, int64(mlo))
	fb.copy(rRAX, x)
	fb.emit(&inst{op: mUnary, sub: uint8(x86.MUL), sz: 8, b: regOp(mr), uses: []vreg{rRAX}, defs: []vreg{rRAX, rRDX}})
	t1 := fb.mf.newVreg(clsGPR)
	fb.copy(t1, rRDX)
	q := fb.mf.newVreg(clsGPR)
	fb.copy(q, x)
	fb.alu(x86.SUB, 8, q, regOp(t1))
	fb.shiftImm(x86.SHR, 8, q, 1)
	fb.alu(x86.ADD, 8, q, regOp(t1))
	fb.shiftImm(x86.SHR, 8, q, int64(l-1))
	fb.finishURem(d, q, x, c, sz, rem)
}

func (fb *fnBuilder) finishURem(d, q, x vreg, c uint64, sz uint8, rem bool) {
	if !rem {
		fb.copy(d, q)
		return
	}
	// r = x - q*c
	if x86.FitsInt32(int64(c)) || (sz == 4) {
		fb.emit(&inst{op: mImul3, sz: sz, a: regOp(q), b: regOp(q), imm: int64(int32(c))})
	} else {
		cr := fb.mf.newVreg(clsGPR)
		fb.movImm(cr, ir.I64, int64(c))
		fb.emit(&inst{op: mImul2, sz: sz, a: regOp(q), b: regOp(cr)})
	}
	fb.copy(d, x)
	fb.alu(x86.SUB, sz, d, regOp(q))
}

// sdivMagic: signed division by a constant (|c| >= 3, not a power of two).
func (fb *fnBuilder) sdivMagic(v *ir.Value, d vreg, c int64, rem bool) {
	t := v.Type
	nb := t.Bits()
	sz := aluSize(t)
	m, s := signedMagic(c, nb)
	x := fb.reg(v.Args[0])
	q := fb.mf.newVreg(clsGPR)
	if nb == 32 {
		// 64-bit multiply of sign-extended x by m, take high 32 bits
		xs := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mMovsx, sz: 8, sz2: 4, a: regOp(xs), b: regOp(x)})
		mr := fb.mf.newVreg(clsGPR)
		fb.movImm(mr, ir.I64, m)
		fb.copy(q, xs)
		fb.emit(&inst{op: mImul2, sz: 8, a: regOp(q), b: regOp(mr)})
		fb.shiftImm(x86.SAR, 8, q, 32)
	} else {
		mr := fb.mf.newVreg(clsGPR)
		fb.movImm(mr, ir.I64, m)
		fb.copy(rRAX, x)
		fb.emit(&inst{op: mUnary, sub: uint8(x86.IMUL), sz: 8, b: regOp(mr), uses: []vreg{rRAX}, defs: []vreg{rRAX, rRDX}})
		fb.copy(q, rRDX)
	}
	if c > 0 && m < 0 {
		fb.alu(x86.ADD, sz, q, regOp(x))
	} else if c < 0 && m > 0 {
		fb.alu(x86.SUB, sz, q, regOp(x))
	}
	fb.shiftImm(x86.SAR, sz, q, int64(s))
	// q += (q < 0) i.e. add sign bit
	sgn := fb.mf.newVreg(clsGPR)
	fb.copy(sgn, q)
	fb.shiftImm(x86.SHR, sz, sgn, int64(nb-1))
	fb.alu(x86.ADD, sz, q, regOp(sgn))
	if !rem {
		fb.copy(d, q)
		return
	}
	if x86.FitsInt32(c) {
		fb.emit(&inst{op: mImul3, sz: sz, a: regOp(q), b: regOp(q), imm: c})
	} else {
		cr := fb.mf.newVreg(clsGPR)
		fb.movImm(cr, ir.I64, c)
		fb.emit(&inst{op: mImul2, sz: sz, a: regOp(q), b: regOp(cr)})
	}
	fb.copy(d, x)
	fb.alu(x86.SUB, sz, d, regOp(q))
}

// signedMagic computes the magic multiplier and shift for signed division
// by d (Hacker's Delight, figure 10-1), for 32 or 64 bit words. For 32-bit
// the multiplier is returned sign-extended.
func signedMagic(d int64, nb int) (int64, int) {
	if nb == 32 {
		two31 := uint32(0x80000000)
		ad := uint32(d)
		if d < 0 {
			ad = uint32(-d)
		}
		tt := two31 + uint32(uint32(d)>>31)
		anc := tt - 1 - tt%ad
		p := 31
		q1 := two31 / anc
		r1 := two31 - q1*anc
		q2 := two31 / ad
		r2 := two31 - q2*ad
		for {
			p++
			q1 = 2 * q1
			r1 = 2 * r1
			if r1 >= anc {
				q1++
				r1 -= anc
			}
			q2 = 2 * q2
			r2 = 2 * r2
			if r2 >= ad {
				q2++
				r2 -= ad
			}
			delta := ad - r2
			if !(q1 < delta || (q1 == delta && r1 == 0)) {
				break
			}
		}
		mag := int32(q2 + 1)
		if d < 0 {
			mag = -mag
		}
		return int64(mag), p - 32
	}
	two63 := uint64(1) << 63
	ad := uint64(d)
	if d < 0 {
		ad = uint64(-d)
	}
	tt := two63 + uint64(d)>>63
	anc := tt - 1 - tt%ad
	p := 63
	q1 := two63 / anc
	r1 := two63 - q1*anc
	q2 := two63 / ad
	r2 := two63 - q2*ad
	for {
		p++
		q1 = 2 * q1
		r1 = 2 * r1
		if r1 >= anc {
			q1++
			r1 -= anc
		}
		q2 = 2 * q2
		r2 = 2 * r2
		if r2 >= ad {
			q2++
			r2 -= ad
		}
		delta := ad - r2
		if !(q1 < delta || (q1 == delta && r1 == 0)) {
			break
		}
	}
	mag := int64(q2 + 1)
	if d < 0 {
		mag = -mag
	}
	return mag, p - 64
}

func sseArith(op ir.Op, t ir.Type) x86.SSEOp {
	d := t == ir.F64
	pick := func(s, dd x86.SSEOp) x86.SSEOp {
		if d {
			return dd
		}
		return s
	}
	switch op {
	case ir.OpFAdd:
		return pick(x86.ADDSS, x86.ADDSD)
	case ir.OpFSub:
		return pick(x86.SUBSS, x86.SUBSD)
	case ir.OpFMul:
		return pick(x86.MULSS, x86.MULSD)
	case ir.OpFDiv:
		return pick(x86.DIVSS, x86.DIVSD)
	case ir.OpFMin:
		return pick(x86.MINSS, x86.MINSD)
	case ir.OpFMax:
		return pick(x86.MAXSS, x86.MAXSD)
	case ir.OpFSqrt:
		return pick(x86.SQRTSS, x86.SQRTSD)
	}
	panic("sseArith")
}

func (fb *fnBuilder) genFloat(v *ir.Value) {
	t := v.Type
	d := fb.def(v)
	switch v.Op {
	case ir.OpFNeg, ir.OpFAbs:
		fb.valueInto(d, v.Args[0])
		var mask uint64
		op := x86.XORPS
		if v.Op == ir.OpFNeg {
			mask = 1 << 63
			if t == ir.F32 {
				mask = 1 << 31
			}
		} else {
			op = x86.ANDPS
			mask = ^uint64(0) >> 1
			if t == ir.F32 {
				mask = 0x7fffffff
			}
		}
		fb.emit(&inst{op: mSSE, sse: op, a: regOp(d), b: symOp(poolSym, fb.ms.pool.add128(mask, 0))})
		return
	case ir.OpFSqrt:
		fb.emit(&inst{op: mSSEDef, sse: sseArith(v.Op, t), a: regOp(d), b: fb.src(v.Args[0], 8, false, true)})
		return
	case ir.OpFMin, ir.OpFMax:
		// C fmin/fmax: if b is NaN return a; otherwise minsd/maxsd(a, b)
		// (which returns b when a is NaN).
		ra := fb.reg(v.Args[0])
		rb := fb.reg(v.Args[1])
		tmp := fb.mf.newVreg(clsXMM)
		fb.copy(tmp, ra)
		fb.emit(&inst{op: mSSE, sse: sseArith(v.Op, t), a: regOp(tmp), b: regOp(rb)})
		m := fb.mf.newVreg(clsXMM)
		fb.copy(m, rb)
		fb.emit(&inst{op: mCmps, sz: uint8(t.Size()), a: regOp(m), b: regOp(rb), imm: int64(x86.CmpUNORD)})
		x := fb.mf.newVreg(clsXMM)
		fb.copy(x, ra)
		fb.emit(&inst{op: mSSE, sse: x86.ANDPS, a: regOp(x), b: regOp(m)})
		fb.emit(&inst{op: mSSE, sse: x86.ANDNPS, a: regOp(m), b: regOp(tmp)})
		fb.emit(&inst{op: mSSE, sse: x86.ORPS, a: regOp(m), b: regOp(x)})
		fb.copy(d, m)
		return
	}
	a, b := v.Args[0], v.Args[1]
	if v.Op.IsCommutative() && (a.Op == ir.OpConst || (a.Op == ir.OpLoad && fb.foldLd[a.ID])) {
		a, b = b, a
	}
	ob := fb.src(b, 8, false, true)
	fb.valueInto(d, a)
	fb.emit(&inst{op: mSSE, sse: sseArith(v.Op, t), a: regOp(d), b: ob})
}

func (fb *fnBuilder) genSelect(v *ir.Value) {
	c, a, b := v.Args[0], v.Args[1], v.Args[2]
	d := fb.def(v)
	if v.Type.IsFloat() {
		// mask = cond ? ~0 : 0; d = (a & mask) | (b & ~mask)
		ra := fb.reg(a)
		rb := fb.reg(b)
		m := fb.mf.newVreg(clsXMM)
		if c.Op == ir.OpFCmp && fb.absorb[c.ID] && c.Args[0].Type == v.Type {
			x, y := c.Args[0], c.Args[1]
			var pred x86.CmpPred
			switch ir.Pred(c.AuxInt) {
			case ir.PredFEQ, ir.PredEQ:
				pred = x86.CmpEQ
			case ir.PredFNE, ir.PredNE:
				pred = x86.CmpNEQ
			case ir.PredFLT, ir.PredSLT, ir.PredULT:
				pred = x86.CmpLT
			case ir.PredFLE, ir.PredSLE, ir.PredULE:
				pred = x86.CmpLE
			case ir.PredFGT, ir.PredSGT, ir.PredUGT:
				pred, x, y = x86.CmpLT, y, x
			case ir.PredFGE, ir.PredSGE, ir.PredUGE:
				pred, x, y = x86.CmpLE, y, x
			case ir.PredFUNO:
				pred = x86.CmpUNORD
			default:
				pred = x86.CmpORD
			}
			rx, ry := fb.reg(x), fb.reg(y)
			fb.copy(m, rx)
			fb.emit(&inst{op: mCmps, sz: uint8(v.Type.Size()), a: regOp(m), b: regOp(ry), imm: int64(pred)})
		} else {
			g := fb.mf.newVreg(clsGPR)
			fb.setcc(g, fb.cond(c))
			fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(g), b: regOp(g)})
			fb.emit(&inst{op: mUnary, sub: uint8(x86.NEG), sz: 8, a: regOp(g)})
			fb.emit(&inst{op: mMov, sz: 8, a: regOp(m), b: regOp(g)})
		}
		x := fb.mf.newVreg(clsXMM)
		fb.copy(x, ra)
		fb.emit(&inst{op: mSSE, sse: x86.ANDPS, a: regOp(x), b: regOp(m)})
		fb.emit(&inst{op: mSSE, sse: x86.ANDNPS, a: regOp(m), b: regOp(rb)})
		fb.emit(&inst{op: mSSE, sse: x86.ORPS, a: regOp(m), b: regOp(x)})
		fb.copy(d, m)
		return
	}
	sz := aluSize(v.Type)
	ra := fb.reg(a)
	isAnd := c.Op == ir.OpFCmp && fb.absorb[c.ID] && (ir.Pred(c.AuxInt) == ir.PredFEQ || ir.Pred(c.AuxInt) == ir.PredEQ)
	if isAnd {
		// d = a; if !c1 d = b; if !c2 d = b
		rb := fb.reg(b)
		fb.copy(d, ra)
		ce := fb.cond(c)
		fb.emit(&inst{op: mCmov, cc: ce.c1.Invert(), sz: sz, a: regOp(d), b: regOp(rb)})
		fb.emit(&inst{op: mCmov, cc: ce.c2.Invert(), sz: sz, a: regOp(d), b: regOp(rb)})
		return
	}
	// d = b; flags; cmovcc d, a
	fb.valueInto(d, b)
	ce := fb.cond(c)
	fb.emit(&inst{op: mCmov, cc: ce.c1, sz: sz, a: regOp(d), b: regOp(ra)})
	if ce.mode == cOr {
		fb.emit(&inst{op: mCmov, cc: ce.c2, sz: sz, a: regOp(d), b: regOp(ra)})
	}
}

func (fb *fnBuilder) genConv(v *ir.Value) {
	t := v.Type
	a := v.Args[0]
	at := a.Type
	d := fb.def(v)
	srcOp := func() opnd { return fb.src(a, 8, false, true) }
	switch v.Op {
	case ir.OpSExt, ir.OpZExt:
		if at == t {
			fb.valueInto(d, a)
			return
		}
		dsz := uint8(4)
		if t.Size() == 8 {
			dsz = 8
		}
		if at == ir.I1 || v.Op == ir.OpZExt {
			if at.Size() == 4 && dsz == 4 {
				fb.valueInto(d, a)
				return
			}
			s := srcOp()
			fb.emit(&inst{op: mMovzx, sz: 4, sz2: uint8(at.Size()), a: regOp(d), b: s})
			return
		}
		if at.Size() == 4 && dsz == 4 {
			fb.valueInto(d, a)
			return
		}
		fb.emit(&inst{op: mMovsx, sz: dsz, sz2: uint8(at.Size()), a: regOp(d), b: srcOp()})
	case ir.OpTrunc:
		fb.valueInto(d, a)
		if t == ir.I1 && at != ir.I1 {
			fb.alu(x86.AND, 4, d, immOp(1))
		}
	case ir.OpBitcast:
		if at.IsFloat() == t.IsFloat() {
			fb.valueInto(d, a)
			return
		}
		fb.emit(&inst{op: mMov, sz: uint8(t.Size()), a: regOp(d), b: regOp(fb.reg(a))})
	case ir.OpFPExt:
		if at == t {
			fb.valueInto(d, a)
			return
		}
		fb.emit(&inst{op: mSSEDef, sse: x86.CVTSS2SD, a: regOp(d), b: srcOp()})
	case ir.OpFPTrunc:
		if at == t {
			fb.valueInto(d, a)
			return
		}
		fb.emit(&inst{op: mSSEDef, sse: x86.CVTSD2SS, a: regOp(d), b: srcOp()})
	case ir.OpSIToFP:
		var s opnd
		isz := uint8(at.Size())
		if at.Size() < 4 {
			s = regOp(fb.extend32(a, at != ir.I1))
			isz = 4
		} else {
			s = srcOp()
		}
		fb.emit(&inst{op: mZero, sz: 8, a: regOp(d)})
		fb.emit(&inst{op: mCvtsi2s, sz: uint8(t.Size()), sz2: isz, a: regOp(d), b: s})
	case ir.OpUIToFP:
		if at.Size() < 8 {
			// zero-extend to 64 bits, then signed 64-bit conversion
			r := fb.reg(a)
			z := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: mMovzx, sz: 4, sz2: uint8(at.Size()), a: regOp(z), b: regOp(r)})
			fb.emit(&inst{op: mZero, sz: 8, a: regOp(d)})
			fb.emit(&inst{op: mCvtsi2s, sz: uint8(t.Size()), sz2: 8, a: regOp(d), b: regOp(z)})
			return
		}
		// u64: halve with sticky bit if negative, convert, double.
		x := fb.reg(a)
		h := fb.mf.newVreg(clsGPR)
		lo := fb.mf.newVreg(clsGPR)
		fb.copy(h, x)
		fb.shiftImm(x86.SHR, 8, h, 1)
		fb.copy(lo, x)
		fb.alu(x86.AND, 4, lo, immOp(1))
		fb.alu(x86.OR, 8, h, regOp(lo))
		fb.emit(&inst{op: mTest, sz: 8, a: regOp(x), b: regOp(x)})
		fb.emit(&inst{op: mCmov, cc: x86.CondNS, sz: 8, a: regOp(h), b: regOp(x)})
		fb.emit(&inst{op: mZero, sz: 8, a: regOp(d)})
		fb.emit(&inst{op: mCvtsi2s, sz: uint8(t.Size()), sz2: 8, a: regOp(d), b: regOp(h)})
		s := fb.mf.newVreg(clsGPR)
		fb.copy(s, x)
		fb.shiftImm(x86.SAR, 8, s, 63)
		m := fb.mf.newVreg(clsXMM)
		fb.emit(&inst{op: mMov, sz: 8, a: regOp(m), b: regOp(s)})
		fb.emit(&inst{op: mSSE, sse: x86.ANDPS, a: regOp(m), b: regOp(d)})
		add := x86.ADDSD
		if t == ir.F32 {
			add = x86.ADDSS
		}
		fb.emit(&inst{op: mSSE, sse: add, a: regOp(d), b: regOp(m)})
	case ir.OpFPToSI:
		dsz := uint8(4)
		if t.Size() == 8 {
			dsz = 8
		}
		fb.emit(&inst{op: mCvtts2si, sz: dsz, sz2: uint8(at.Size()), a: regOp(d), b: srcOp()})
	case ir.OpFPToUI:
		if t.Size() < 8 {
			// convert via 64-bit signed conversion (exact for the u32 range)
			fb.emit(&inst{op: mCvtts2si, sz: 8, sz2: uint8(at.Size()), a: regOp(d), b: srcOp()})
			return
		}
		// r = x < 2^63 ? cvt(x) : cvt(x - 2^63) ^ (1<<63)
		x := fb.reg(a)
		var lim *ir.Value
		if at == ir.F32 {
			lim = &ir.Value{Op: ir.OpConst, Type: ir.F32, AuxFloat: 9223372036854775808.0}
		} else {
			lim = &ir.Value{Op: ir.OpConst, Type: ir.F64, AuxFloat: 9223372036854775808.0}
		}
		limm := fb.floatConstMem(lim)
		y := fb.mf.newVreg(clsXMM)
		fb.copy(y, x)
		sub := x86.SUBSD
		if at == ir.F32 {
			sub = x86.SUBSS
		}
		fb.emit(&inst{op: mSSE, sse: sub, a: regOp(y), b: limm})
		hi := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mCvtts2si, sz: 8, sz2: uint8(at.Size()), a: regOp(hi), b: regOp(y)})
		sign := fb.mf.newVreg(clsGPR)
		fb.movImm(sign, ir.I64, math.MinInt64)
		fb.alu(x86.XOR, 8, hi, regOp(sign))
		fb.emit(&inst{op: mCvtts2si, sz: 8, sz2: uint8(at.Size()), a: regOp(d), b: regOp(x)})
		fb.emit(&inst{op: mSSE, sse: ucomis(at), a: regOp(x), b: limm})
		fb.emit(&inst{op: mCmov, cc: x86.CondAE, sz: 8, a: regOp(d), b: regOp(hi)})
	}
}
