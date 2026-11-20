package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// IndVarExits replaces the uses after a loop of values that change by a
// constant on each iteration (induction variables, and sums of them and
// constants) with the value they end the loop with, when the number of
// iterations follows from the loop's exit test. After a loop of pushes
// into a List, its length is then a constant, which bounds-check
// elimination uses to drop the checks of the loops that read it.
func IndVarExits(c *Ctx, f *ir.Func) bool {
	lc := newLoopCtx(f)
	changed := false
	for _, l := range lc.lf.Loops {
		if indVarExit(lc, f, l) {
			changed = true
		}
	}
	if changed {
		f.ComputeUses()
		DCE(f)
	}
	return changed
}

// affine is the value base + step*t on iteration t (t = 0 on the first).
type affine struct{ base, step int64 }

// small bounds the constants the pass computes with, far from overflow.
const indVarLimit = int64(1) << 40

func smallInt(x int64) bool { return x > -indVarLimit && x < indVarLimit }

func indVarExit(lc *loopCtx, f *ir.Func, l *ir.Loop) bool {
	ph := l.Preheader()
	lat := l.Latches()
	if ph == nil || len(lat) != 1 {
		return false
	}
	exits := l.ExitingBlocks()
	if len(exits) != 1 {
		return false
	}
	ex := exits[0]
	if ex.Kind != ir.BlockIf || len(ex.Controls) != 1 || !lc.dom.Dominates(ex, lat[0]) {
		return false
	}
	h := l.Header
	phIdx, latIdx := h.PredIndex(ph), h.PredIndex(lat[0])
	affs := map[*ir.Value]affine{}
	for _, p := range h.Phis() {
		if p.Type != ir.I64 {
			continue
		}
		s, ok := cbits(p.Args[phIdx])
		if !ok || !smallInt(int64(s)) {
			continue
		}
		nx := p.Args[latIdx]
		var d int64
		switch {
		case nx.Op == ir.OpAdd && nx.Args[0] == p && isConst(nx.Args[1]):
			d = int64(ir.ConstBits(nx.Args[1]))
		case nx.Op == ir.OpAdd && nx.Args[1] == p && isConst(nx.Args[0]):
			d = int64(ir.ConstBits(nx.Args[0]))
		case nx.Op == ir.OpSub && nx.Args[0] == p && isConst(nx.Args[1]):
			d = -int64(ir.ConstBits(nx.Args[1]))
		default:
			continue
		}
		if d == 0 || !smallInt(d) {
			continue
		}
		affs[p] = affine{int64(s), d}
	}
	if len(affs) == 0 {
		return false
	}
	var affOf func(v *ir.Value, depth int) (affine, bool)
	affOf = func(v *ir.Value, depth int) (affine, bool) {
		if a, ok := affs[v]; ok {
			return a, true
		}
		if v.Type != ir.I64 || depth > 6 {
			return affine{}, false
		}
		if x, ok := cbits(v); ok && v.Op == ir.OpConst {
			if !smallInt(int64(x)) {
				return affine{}, false
			}
			return affine{int64(x), 0}, true
		}
		if !definedIn(l, v) {
			return affine{}, false
		}
		switch v.Op {
		case ir.OpAdd, ir.OpSub:
			x, ok1 := affOf(v.Args[0], depth+1)
			y, ok2 := affOf(v.Args[1], depth+1)
			if !ok1 || !ok2 {
				return affine{}, false
			}
			if v.Op == ir.OpSub {
				y = affine{-y.base, -y.step}
			}
			r := affine{x.base + y.base, x.step + y.step}
			if !smallInt(r.base) || !smallInt(r.step) {
				return affine{}, false
			}
			return r, true
		}
		return affine{}, false
	}
	// the exit test: leave on the first iteration t where q(L(t), k) holds
	cmp := ex.Controls[0]
	if cmp.Op != ir.OpICmp || cmp.Args[0].Type != ir.I64 {
		return false
	}
	q := ir.Pred(cmp.AuxInt)
	if l.Contains(ex.Succs[0]) {
		q = q.Inverted() // the true edge stays in the loop
	}
	x, ok1 := affOf(cmp.Args[0], 0)
	y, ok2 := affOf(cmp.Args[1], 0)
	if !ok1 || !ok2 {
		return false
	}
	if x.step == 0 {
		x, y, q = y, x, q.Swapped()
	}
	if x.step == 0 || y.step != 0 {
		return false
	}
	t, ok := firstTrip(q, x, y.base)
	if !ok {
		return false
	}
	changed := foldGuards(lc, f, l, affOf, t, phIdx, latIdx)
	if memsetLoop(lc, f, l, affOf, t, ex, ph) {
		changed = true
	}
	// values used after the loop that the exiting iteration computed
	exitVal := func(v *ir.Value) *ir.Value {
		if v.Block == nil || !l.Contains(v.Block) || !lc.dom.Dominates(v.Block, ex) {
			return nil
		}
		a, ok := affOf(v, 0)
		if !ok || a.step == 0 {
			return nil
		}
		hi, lo := a.step*t, a.base
		if !smallInt(a.step) || t != 0 && (hi/t != a.step || !smallInt(hi)) {
			return nil
		}
		return f.ConstInt(ir.I64, lo+hi)
	}
	for _, b := range f.Blocks {
		if l.Contains(b) {
			continue
		}
		for _, v := range b.Values {
			for i, a := range v.Args {
				if r := exitVal(a); r != nil {
					v.Args[i] = r
					changed = true
				}
			}
		}
		for i, ctl := range b.Controls {
			if r := exitVal(ctl); r != nil {
				b.Controls[i] = r
				changed = true
			}
		}
	}
	return changed
}

// foldGuards folds tests "x pred c" in loop l that go the same way on
// every iteration: x is affine over the iterations 0..t the loop runs,
// and c is a header phi that starts at a constant and changes only on
// the paths the test sends away from that way. With c at its start, an
// ordered comparison with a linear x decides the same at both ends of x's
// range, hence everywhere (== and != : c is outside the range), so c
// never changes and the test never sends the other way. A List's
// capacity check in a loop of pushes into a list made with enough
// capacity is such a test.
func foldGuards(lc *loopCtx, f *ir.Func, l *ir.Loop, affOf func(*ir.Value, int) (affine, bool), t int64, phIdx, latIdx int) bool {
	changed := false
	h := l.Header
	for _, b := range l.Blocks {
		if b.Kind != ir.BlockIf || len(b.Controls) != 1 {
			continue
		}
		g := b.Controls[0]
		if g.Op != ir.OpICmp || g.Args[0].Type != ir.I64 {
			continue
		}
		for k := 0; k < 2; k++ {
			x, c := g.Args[k], g.Args[1-k]
			p := ir.Pred(g.AuxInt)
			if k == 1 {
				p = p.Swapped() // x on the left
			}
			if c.Op != ir.OpPhi || c.Block != h {
				continue
			}
			c0, ok := cbits(c.Args[phIdx])
			if !ok {
				continue
			}
			ax, ok := affOf(x, 0)
			if !ok || ax.step == 0 || x == c {
				continue
			}
			end := ax.step * t
			if t != 0 && (end/t != ax.step || !smallInt(end)) {
				continue
			}
			lo, hi := ax.base, ax.base+end
			if lo > hi {
				lo, hi = hi, lo
			}
			var always bool
			switch p {
			case ir.PredEQ, ir.PredNE:
				if v := int64(c0); v >= lo && v <= hi {
					continue
				}
				always = p == ir.PredNE
			case ir.PredULT, ir.PredULE, ir.PredUGT, ir.PredUGE:
				if lo < 0 || int64(c0) < 0 {
					continue // unsigned order is linear only on one side of 0
				}
				fallthrough
			default:
				a := ir.ICmpBits(p, ir.I64, uint64(lo), c0)
				if a != ir.ICmpBits(p, ir.I64, uint64(hi), c0) {
					continue
				}
				always = a
			}
			stay := 1 // the successor the test always takes
			if always {
				stay = 0
			}
			away := b.Succs[1-stay]
			if len(away.Preds) != 1 || !keptUnlessFired(lc, l, c, c.Args[latIdx], away, 0) {
				continue
			}
			b.SetControl(f.ConstInt(ir.I1, b2i(always)))
			changed = true
			break
		}
	}
	return changed
}

// memsetLoop turns the single store of an innermost loop that stores a
// constant byte to consecutive addresses, and does nothing else that
// touches memory, into one Memset before the loop (what filling a List
// with pushes becomes once its capacity check is gone). The loop is left
// with nothing observable for DeleteDeadLoops.
func memsetLoop(lc *loopCtx, f *ir.Func, l *ir.Loop, affOf func(*ir.Value, int) (affine, bool), t int64, ex, ph *ir.Block) bool {
	if len(l.Children) > 0 {
		return false
	}
	var st *ir.Value
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			switch {
			case v.Op == ir.OpStore:
				if st != nil {
					return false
				}
				st = v
			case v.Op == ir.OpPhi, v.Op == ir.OpCopy, v.Op.IsPure():
			default:
				return false
			}
		}
	}
	if st == nil || (st.Args[1].Type != ir.I8 && st.Args[1].Type != ir.I1) {
		return false
	}
	val, ok := cbits(st.Args[1])
	if !ok {
		return false
	}
	addr := st.Args[0]
	if addr.Op != ir.OpPtrAdd || definedIn(l, addr.Args[0]) {
		return false
	}
	ax, ok := affOf(addr.Args[1], 0)
	if !ok || ax.step != 1 {
		return false
	}
	// how many iterations run the store: all t+1 when it comes before the
	// exit test, t when it comes after it on the way to the back edge
	lat := l.Latches()[0]
	var n int64
	switch {
	case lc.dom.Dominates(st.Block, ex):
		n = t + 1
	case lc.dom.Dominates(ex, st.Block) && lc.dom.Dominates(st.Block, lat):
		n = t
	default:
		return false
	}
	if n <= 0 {
		return false
	}
	// constants go to the entry block, which may be ph: make them first
	off, by, cnt := f.ConstInt(ir.I64, ax.base), f.ConstInt(ir.I8, int64(val&0xff)), f.ConstInt(ir.I64, n)
	at := len(ph.Values)
	dst := addr.Args[0]
	if ax.base != 0 {
		dst = ph.InsertNew(at, ir.OpPtrAdd, ir.Ptr, dst, off)
		dst.Pos = st.Pos
		at++
	}
	ms := ph.InsertNew(at, ir.OpMemset, ir.Void, dst, by, cnt)
	ms.Pos = st.Pos
	killValue(st)
	compact(f)
	return true
}

// keptUnlessFired reports whether v, the value phi c gets on the back
// edge, is c itself on every path that doesn't go through fs.
func keptUnlessFired(lc *loopCtx, l *ir.Loop, c, v *ir.Value, fs *ir.Block, depth int) bool {
	if v == c {
		return true
	}
	if v.Op != ir.OpPhi || depth > 4 || !l.Contains(v.Block) || v.Block == l.Header {
		return false
	}
	J := v.Block
	for j, a := range v.Args {
		if lc.dom.Dominates(fs, J.Preds[j]) {
			continue // only reached after the test held
		}
		if !keptUnlessFired(lc, l, c, a, fs, depth+1) {
			return false
		}
	}
	return true
}

// firstTrip returns the first t >= 0 for which q(base + step*t, k) holds.
func firstTrip(q ir.Pred, x affine, k int64) (int64, bool) {
	a, b := x.base, x.step
	if !smallInt(k) {
		return 0, false
	}
	switch q {
	case ir.PredSLE:
		q, k = ir.PredSLT, k+1
	case ir.PredSGE:
		q, k = ir.PredSGT, k-1
	}
	if q == ir.PredSGT { // a + b t > k  <=>  -a - b t < -k
		q, a, b, k = ir.PredSLT, -a, -b, -k
	}
	switch q {
	case ir.PredEQ:
		d := k - a
		if d%b != 0 || d/b < 0 {
			return 0, false
		}
		return d / b, true
	case ir.PredNE:
		if a != k {
			return 0, true
		}
		return 1, true
	case ir.PredSLT:
		if a < k {
			return 0, true
		}
		if b >= 0 {
			return 0, false // never leaves
		}
		n := a - k + 1 // > 0: steps of -b needed
		return (n + (-b) - 1) / (-b), true
	}
	return 0, false
}
