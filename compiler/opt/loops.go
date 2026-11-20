package opt

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// ---------------------------------------------------------------------------
// Loop canonicalization

// LoopSimplify gives every natural loop a preheader, a single latch and
// dedicated exit blocks.
func LoopSimplify(f *ir.Func) bool {
	RemoveUnreachable(f)
	changed := false
	for sweep := 0; sweep < 64; sweep++ {
		dom := f.Dominators()
		lf := f.Loops(dom)
		// loops whose structure changed this sweep; their relatives'
		// block sets are stale until the next sweep
		dirty := map[*ir.Loop]bool{}
		related := func(l *ir.Loop) bool {
			for p := l; p != nil; p = p.Parent {
				if dirty[p] {
					return true
				}
			}
			var down func(x *ir.Loop) bool
			down = func(x *ir.Loop) bool {
				if dirty[x] {
					return true
				}
				for _, c := range x.Children {
					if down(c) {
						return true
					}
				}
				return false
			}
			return down(l)
		}
		did := false
		for _, l := range lf.Loops {
			h := l.Header
			if h == f.Entry() || related(l) {
				continue
			}
			fixed := false
			// preheader
			if l.Preheader() == nil {
				var outside []*ir.Block
				for _, p := range h.Preds {
					if !l.Contains(p) {
						outside = append(outside, p)
					}
				}
				if len(outside) > 0 {
					f.SplitPreds(h, outside)
					fixed = true
				}
			}
			// single latch
			if lat := l.Latches(); !fixed && len(lat) > 1 {
				f.SplitPreds(h, lat)
				fixed = true
			}
			// dedicated exits
			if !fixed {
				for _, e := range l.ExitBlocks() {
					var in []*ir.Block
					out := false
					for _, p := range e.Preds {
						if l.Contains(p) {
							in = append(in, p)
						} else {
							out = true
						}
					}
					if out && len(in) > 0 {
						f.SplitPreds(e, in)
						fixed = true
					}
				}
			}
			if fixed {
				dirty[l] = true
				did = true
			}
		}
		if !did {
			break
		}
		changed = true
	}
	return changed
}

// loopInfo bundles analyses for loop passes.
type loopCtx struct {
	f   *ir.Func
	dom *ir.DomTree
	lf  *ir.LoopForest
}

func newLoopCtx(f *ir.Func) *loopCtx {
	LoopSimplify(f)
	dom := f.Dominators()
	return &loopCtx{f: f, dom: dom, lf: f.Loops(dom)}
}

// definedIn reports whether v is defined inside loop l.
func definedIn(l *ir.Loop, v *ir.Value) bool { return v.Block != nil && l.Contains(v.Block) }

// guaranteedToExecute reports whether block b runs on every iteration of l
// before the loop can be left.
func guaranteedToExecute(lc *loopCtx, l *ir.Loop, b *ir.Block) bool {
	for _, e := range l.ExitingBlocks() {
		if !lc.dom.Dominates(b, e) {
			return false
		}
	}
	for _, lt := range l.Latches() {
		if !lc.dom.Dominates(b, lt) {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// LICM

func safeToSpeculate(v *ir.Value) bool {
	if !v.Op.IsPure() {
		return false
	}
	switch v.Op {
	case ir.OpParam, ir.OpPhi, ir.OpAlloca, ir.OpCopy, ir.OpConst, ir.OpUndef:
		return false
	case ir.OpUDiv, ir.OpURem:
		c, ok := cbits(v.Args[1])
		return ok && c != 0
	case ir.OpSDiv, ir.OpSRem:
		c, ok := cbits(v.Args[1])
		return ok && c != 0 && c != ir.MaxUnsigned(v.Type)
	case ir.OpFPToSI, ir.OpFPToUI:
		return false
	}
	return true
}

// dereferenceable reports whether a load of n bytes from p cannot trap
// (p is a constant offset into an alloca or a defined global).
func dereferenceable(c *Ctx, p *ir.Value, n int64) bool {
	base, off, ok := ptrBaseOff(p)
	if !ok || off < 0 {
		return false
	}
	switch base.Op {
	case ir.OpAlloca:
		return off+n <= base.AuxInt
	case ir.OpGlobalAddr:
		if c == nil || c.M == nil {
			return false
		}
		g := c.M.Global(base.Sym)
		if g == nil || g.Linkage == ir.LinkImport {
			return false
		}
		size := g.Size
		if int64(len(g.Data)) > size {
			size = int64(len(g.Data))
		}
		return off+n <= size
	}
	return false
}

// LICM hoists loop-invariant computations (including loads of locations
// the loop cannot write, and calls to pure functions) to the preheader.
func LICM(c *Ctx, f *ir.Func) bool {
	lc := newLoopCtx(f)
	if len(lc.lf.Loops) == 0 {
		return false
	}
	ai := newAliasInfo(c, f)
	changed := false
	for _, l := range lc.lf.Loops {
		ph := l.Preheader()
		if ph == nil {
			continue
		}
		// memory writers in the loop
		var writers []*ir.Value
		for _, b := range l.Blocks {
			for _, v := range b.Values {
				if v.Op.HasSideEffects() {
					writers = append(writers, v)
				}
			}
		}
		loopWrites := func(lo memLoc) bool {
			for _, w := range writers {
				if ai.writes(w, lo) {
					return true
				}
			}
			return false
		}
		order := blocksInDomOrder(lc, l)
		for again := true; again; {
			again = false
			for _, b := range order {
				for i := 0; i < len(b.Values); i++ {
					v := b.Values[i]
					if v.Block != b {
						continue
					}
					inv := true
					for _, a := range v.Args {
						if definedIn(l, a) {
							inv = false
							break
						}
					}
					if !inv {
						continue
					}
					ok := false
					switch {
					case v.Op == ir.OpLoad:
						lo := ai.typedLoc(v.Args[0], v.Type)
						if !loopWrites(lo) && (dereferenceable(c, v.Args[0], v.Type.Size()) || guaranteedToExecute(lc, l, b)) {
							ok = true
						}
					case v.Op == ir.OpCall:
						a := c.Attrs(v.Sym)
						if c.Removable(v.Sym) {
							if a.NoRead || !callReadsLoopWritten(ai, writers, v) {
								ok = guaranteedToExecute(lc, l, b)
							}
						}
					default:
						ok = safeToSpeculate(v)
					}
					if !ok {
						continue
					}
					// move v to the end of the preheader
					b.Values = append(b.Values[:i], b.Values[i+1:]...)
					i--
					v.Block = ph
					ph.Values = append(ph.Values, v)
					changed = true
					again = true
				}
			}
		}
	}
	return changed
}

func callReadsLoopWritten(ai *aliasInfo, writers []*ir.Value, call *ir.Value) bool {
	// a NoWrite call may read anything; it is invariant only if the loop
	// writes nothing that escapes
	for _, w := range writers {
		if w == call {
			continue
		}
		switch w.Op {
		case ir.OpCall:
			if a := ai.c.Attrs(w.Sym); a != nil && a.NoWrite {
				continue
			}
			return true
		case ir.OpCallInd, ir.OpFence, ir.OpAtomicAdd, ir.OpAtomicCAS, ir.OpAtomicXchg, ir.OpAtomicStore:
			return true
		}
		if wl, ok := ai.writeLoc(w); ok && !ai.nonEscapingAlloca(wl.base) {
			return true
		}
	}
	return false
}

func blocksInDomOrder(lc *loopCtx, l *ir.Loop) []*ir.Block {
	var out []*ir.Block
	for _, b := range lc.dom.Order() {
		if l.Contains(b) {
			out = append(out, b)
		}
	}
	return out
}

// ---------------------------------------------------------------------------
// Loop rotation

const rotateMaxHeader = 16

// LoopRotate turns "while" loops (exit test in the header) into guarded
// "do-while" loops, so each iteration runs a single conditional branch at
// the bottom and the body is guaranteed to run once the loop is entered.
func LoopRotate(c *Ctx, f *ir.Func) bool {
	changed := false
	for sweep := 0; sweep < 32; sweep++ {
		lc := newLoopCtx(f)
		done := map[*ir.Loop]bool{}
		related := func(l *ir.Loop) bool {
			for p := l.Parent; p != nil; p = p.Parent {
				if done[p] {
					return true
				}
			}
			var down func(x *ir.Loop) bool
			down = func(x *ir.Loop) bool {
				for _, ch := range x.Children {
					if done[ch] || down(ch) {
						return true
					}
				}
				return false
			}
			return down(l)
		}
		did := false
		for _, l := range lc.lf.Loops {
			if related(l) {
				continue
			}
			if rotateLoop(f, lc, l) {
				done[l] = true
				did = true
			}
		}
		if !did {
			break
		}
		changed = true
		simplifyPhis(f)
		mergeBlocks(f)
	}
	return changed
}

func rotateLoop(f *ir.Func, lc *loopCtx, l *ir.Loop) bool {
	h := l.Header
	ph := l.Preheader()
	lat := l.Latches()
	if ph == nil || len(lat) != 1 || h.Kind != ir.BlockIf {
		return false
	}
	lt := lat[0]
	if lt == h {
		return false
	}
	// already rotated: latch exits
	for _, s := range lt.Succs {
		if !l.Contains(s) {
			return false
		}
	}
	var body, exit *ir.Block
	var bodyIdx int
	for i, s := range h.Succs {
		if l.Contains(s) {
			body, bodyIdx = s, i
		} else {
			exit = s
		}
	}
	if body == nil || exit == nil || len(body.Preds) != 1 || body.NumPhis() > 0 {
		return false
	}
	n := 0
	for _, v := range h.Values {
		if v.Op == ir.OpPhi {
			continue
		}
		n++
		if v.Op == ir.OpCall || v.Op == ir.OpCallInd || v.Op == ir.OpAlloca {
			return false
		}
	}
	if n > rotateMaxHeader {
		return false
	}
	phIdx := h.PredIndex(ph)
	// 1. clone header computations into the preheader
	vm := map[*ir.Value]*ir.Value{}
	for _, v := range h.Values {
		if v.Op == ir.OpPhi {
			vm[v] = v.Args[phIdx]
			continue
		}
		nv := f.NewValue(v.Op, v.Type)
		ir.CopyValueFields(nv, v)
		vm[v] = nv
		nv.Block = ph
		ph.Values = append(ph.Values, nv)
	}
	mapv := func(a *ir.Value) *ir.Value {
		if r, ok := vm[a]; ok {
			return r
		}
		return a
	}
	for _, v := range h.Values {
		if v.Op == ir.OpPhi {
			continue
		}
		nv := vm[v]
		for _, a := range v.Args {
			nv.AddArg(mapv(a))
		}
	}
	// exit phi args for the new edge ph->exit
	hExitIdx := h.EdgePredIndex(1 - bodyIdx)
	var exitArgs []*ir.Value
	for _, p := range exit.Phis() {
		exitArgs = append(exitArgs, mapv(p.Args[hExitIdx]))
	}
	// 2. rewire the preheader: ph: If cond' -> body, exit
	h.RemovePred(phIdx)
	ph.Succs = nil
	ph.Kind = ir.BlockIf
	ph.SetControl(mapv(h.Controls[0]))
	ph.Likely = h.Likely
	if bodyIdx == 0 {
		ph.Succs = []*ir.Block{body, exit}
	} else {
		ph.Succs = []*ir.Block{exit, body}
	}
	body.Preds = append(body.Preds, ph)
	exit.Preds = append(exit.Preds, ph)
	for j, p := range exit.Phis() {
		p.AddArg(exitArgs[j])
	}
	// 3. SSA repair for values of h used outside h
	for _, v := range append([]*ir.Value(nil), h.Values...) {
		if v.Type == ir.Void {
			continue
		}
		u := newSSAUpdater(f, v.Type)
		u.defs[h] = v
		u.defs[ph] = vm[v]
		u.rewriteUses(v, func(b *ir.Block) bool { return b == h || b == ph }, nil)
	}
	return true
}

// ---------------------------------------------------------------------------
// Loop peeling / full unrolling

// peelLoop peels one iteration of l in front of the loop. l must have a
// preheader.
func peelLoop(f *ir.Func, l *ir.Loop) bool {
	h := l.Header
	ph := l.Preheader()
	if ph == nil || h == f.Entry() {
		return false
	}
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpAlloca {
				return false
			}
		}
	}
	phIdx := h.PredIndex(ph)
	bm := map[*ir.Block]*ir.Block{}
	vm := map[*ir.Value]*ir.Value{}
	for _, b := range l.Blocks {
		bm[b] = f.NewBlock(b.Kind)
	}
	for _, b := range l.Blocks {
		nb := bm[b]
		nb.Likely = b.Likely
		nb.SwitchVals = append([]int64(nil), b.SwitchVals...)
		for _, v := range b.Values {
			if b == h && v.Op == ir.OpPhi {
				vm[v] = v.Args[phIdx]
				continue
			}
			nv := f.NewValue(v.Op, v.Type)
			ir.CopyValueFields(nv, v)
			nv.Block = nb
			nb.Values = append(nb.Values, nv)
			vm[v] = nv
		}
	}
	mapv := func(a *ir.Value) *ir.Value {
		if r, ok := vm[a]; ok {
			return r
		}
		return a
	}
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			if b == h && v.Op == ir.OpPhi {
				continue
			}
			nv := vm[v]
			for _, a := range v.Args {
				nv.AddArg(mapv(a))
			}
		}
		for _, ctl := range b.Controls {
			bm[b].SetControl(mapv(ctl))
		}
	}
	// edges
	for _, b := range l.Blocks {
		nb := bm[b]
		for i, s := range b.Succs {
			switch {
			case s == h:
				nb.Succs = append(nb.Succs, h)
				h.Preds = append(h.Preds, nb)
				j := b.EdgePredIndex(i)
				for _, p := range h.Phis() {
					p.AddArg(mapv(p.Args[j]))
				}
			case l.Contains(s):
				nb.Succs = append(nb.Succs, bm[s])
			default:
				nb.Succs = append(nb.Succs, s)
				j := b.EdgePredIndex(i)
				s.Preds = append(s.Preds, nb)
				for _, p := range s.Phis() {
					p.AddArg(mapv(p.Args[j]))
				}
			}
		}
	}
	for _, b := range l.Blocks {
		if b == h {
			continue
		}
		for _, p := range b.Preds {
			bm[b].Preds = append(bm[b].Preds, bm[p])
		}
	}
	// preheader now enters the peeled copy
	nh := bm[h]
	h.RemovePred(phIdx)
	for i, s := range ph.Succs {
		if s == h {
			ph.Succs[i] = nh
		}
	}
	nh.Preds = []*ir.Block{ph}
	// SSA repair for loop values used outside the loop
	inLoop := func(b *ir.Block) bool { return l.Contains(b) || isClone(bm, b) }
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			if v.Type == ir.Void {
				continue
			}
			if !usedOutside(f, v, inLoop) {
				continue
			}
			u := newSSAUpdater(f, v.Type)
			u.defs[b] = v
			if b == h && v.Op == ir.OpPhi {
				u.defs[nh] = vm[v]
			} else {
				u.defs[bm[b]] = vm[v]
			}
			u.rewriteUses(v, inLoop, inLoop)
		}
	}
	return true
}

func isClone(bm map[*ir.Block]*ir.Block, b *ir.Block) bool {
	for _, x := range bm {
		if x == b {
			return true
		}
	}
	return false
}

func usedOutside(f *ir.Func, v *ir.Value, in func(*ir.Block) bool) bool {
	for _, b := range f.Blocks {
		if in(b) {
			continue
		}
		for _, w := range b.Values {
			for j, a := range w.Args {
				if a == v {
					if w.Op == ir.OpPhi && in(b.Preds[j]) {
						continue
					}
					return true
				}
			}
		}
		for _, c := range b.Controls {
			if c == v {
				return true
			}
		}
	}
	return false
}

// tripCount simulates the loop's exit test on constant induction values
// and returns how many times the exiting block's test runs before the loop
// is left (or -1 when unknown / larger than max).
func tripCount(lc *loopCtx, l *ir.Loop, max int) (int, *ir.Block) {
	h := l.Header
	ph := l.Preheader()
	lat := l.Latches()
	if ph == nil || len(lat) != 1 {
		return -1, nil
	}
	// the exiting block that controls the trip count: header or latch
	var ex *ir.Block
	for _, cand := range []*ir.Block{lat[0], h} {
		if cand.Kind == ir.BlockIf && (!l.Contains(cand.Succs[0]) || !l.Contains(cand.Succs[1])) {
			ex = cand
			break
		}
	}
	if ex == nil {
		return -1, nil
	}
	phIdx := h.PredIndex(ph)
	latIdx := h.PredIndex(lat[0])
	env := map[*ir.Value]uint64{}
	for _, p := range h.Phis() {
		x, ok := cbits(p.Args[phIdx])
		if !ok {
			continue
		}
		env[p] = x
	}
	var eval func(v *ir.Value, memo map[*ir.Value]uint64, depth int) (uint64, bool)
	eval = func(v *ir.Value, memo map[*ir.Value]uint64, depth int) (uint64, bool) {
		if x, ok := cbits(v); ok {
			return x, true
		}
		if x, ok := memo[v]; ok {
			return x, true
		}
		if v.Op == ir.OpPhi {
			if x, ok := env[v]; ok && v.Block == h {
				return x, true
			}
			return 0, false
		}
		// an Undef has no value to simulate (the inliner copies a callee's
		// undefs, such as the unwritten payload of an error result, into
		// the caller's loops); nor do ops without operands Fold could take
		if depth > 20 || !v.Op.IsPure() || len(v.Args) == 0 || v.Op == ir.OpUndef || v.Op == ir.OpPtrAdd || !definedIn(l, v) {
			return 0, false
		}
		var a [3]uint64
		for i, x := range v.Args {
			r, ok := eval(x, memo, depth+1)
			if !ok {
				return 0, false
			}
			a[i] = r
		}
		r, ok := ir.Fold(v.Op, v.Type, v.Args[0].Type, v.AuxInt, a[:len(v.Args)])
		if ok {
			memo[v] = r
		}
		return r, ok
	}
	stayIdx := 0
	if !l.Contains(ex.Succs[0]) {
		stayIdx = 1
	}
	for k := 1; k <= max; k++ {
		memo := map[*ir.Value]uint64{}
		cv, ok := eval(ex.Controls[0], memo, 0)
		if !ok {
			return -1, nil
		}
		taken := 1
		if cv&1 != 0 {
			taken = 0
		}
		if taken != stayIdx {
			return k, ex
		}
		next := map[*ir.Value]uint64{}
		for _, p := range h.Phis() {
			if _, ok := env[p]; !ok {
				continue
			}
			x, ok := eval(p.Args[latIdx], memo, 0)
			if !ok {
				delete(env, p)
				continue
			}
			next[p] = x
		}
		for p := range env {
			if x, ok := next[p]; ok {
				env[p] = x
			} else {
				delete(env, p)
			}
		}
	}
	return -1, nil
}

func loopSize(l *ir.Loop) int {
	n := 0
	for _, b := range l.Blocks {
		n += len(b.Values) + 1
	}
	return n
}

// Unroll fully unrolls innermost loops with a small constant trip count by
// peeling every iteration; SCCP and simplifycfg then delete the residual
// loop.
func Unroll(c *Ctx, f *ir.Func) bool {
	maxTrip, budget := 8, 64
	if c != nil && c.Size {
		maxTrip, budget = 4, 16
	} else if c != nil && c.Level >= 3 {
		maxTrip, budget = 16, 320
	}
	changed := false
	for iter := 0; iter < 8; iter++ {
		lc := newLoopCtx(f)
		did := false
		for _, l := range lc.lf.Loops {
			if len(l.Children) > 0 {
				continue
			}
			n, ex := tripCount(lc, l, maxTrip)
			if n <= 0 || n*loopSize(l) > budget {
				continue
			}
			peels := n
			if ex == l.Header && ex != l.Latches()[0] {
				peels = n // header test runs n times; the body n-1 times
			}
			ok := true
			for k := 0; k < peels && ok; k++ {
				lc2 := newLoopCtx(f)
				l2 := lc2.lf.LoopOf(l.Header)
				if l2 == nil || l2.Header != l.Header {
					ok = false
					break
				}
				ok = peelLoop(f, l2)
			}
			did = true
			changed = true
			SCCP(f)
			SimplifyCFG(c, f)
			break
		}
		if !did {
			break
		}
	}
	return changed
}

// ---------------------------------------------------------------------------
// Strength reduction

// StrengthReduce replaces multiplications of a basic induction variable
// by a non-power-of-two constant with a new induction variable.
func StrengthReduce(c *Ctx, f *ir.Func) bool {
	lc := newLoopCtx(f)
	changed := false
	for _, l := range lc.lf.Loops {
		ph := l.Preheader()
		lat := l.Latches()
		if ph == nil || len(lat) != 1 {
			continue
		}
		h := l.Header
		phIdx, latIdx := h.PredIndex(ph), h.PredIndex(lat[0])
		for _, p := range append([]*ir.Value(nil), h.Phis()...) {
			if len(p.Args) != 2 || !p.Type.IsInt() || p.Type == ir.I1 {
				continue
			}
			next := p.Args[latIdx]
			if next.Op != ir.OpAdd || next.Args[0] != p || !isConst(next.Args[1]) {
				continue
			}
			step := ir.ConstBits(next.Args[1])
			for _, b := range l.Blocks {
				for _, u := range append([]*ir.Value(nil), b.Values...) {
					if u.Op != ir.OpMul || u.Args[0] != p || !isConst(u.Args[1]) {
						continue
					}
					k := ir.ConstBits(u.Args[1])
					if _, pow := ir.IsPow2(k); pow {
						continue
					}
					t := p.Type
					init := appendValue(ph, ir.OpMul, t, p.Args[phIdx], u.Args[1])
					q := f.NewValue(ir.OpPhi, t)
					h.InsertAt(0, q)
					inc := appendValue(lat[0], ir.OpAdd, t, q, f.ConstOfBits(t, ir.Mask(t, step*k)))
					args := make([]*ir.Value, 2)
					args[phIdx], args[latIdx] = init, inc
					q.AddArg(args[0])
					q.AddArg(args[1])
					u.BecomeCopy(q)
					changed = true
				}
			}
		}
	}
	if changed {
		CopyElim(f)
		InstCombine(c, f)
	}
	return changed
}
