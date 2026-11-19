package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// DeleteDeadLoops removes innermost loops that do nothing observable: no
// writes, no calls that are not removable, no values used after the loop,
// a single exit, and an exit test that provably ends the loop (an
// induction variable stepping by one towards a loop-invariant bound, so it
// passes through every value on its way). Such loops are left behind by
// generic code instantiated with trivial types, as when List<bool>.drop
// walks every element to drop nothing.
func DeleteDeadLoops(c *Ctx, f *ir.Func) bool {
	changed := false
	for round := 0; round < 4; round++ {
		lc := newLoopCtx(f)
		done := false
		for _, l := range lc.lf.Loops {
			if len(l.Children) == 0 && deleteDeadLoop(c, f, l) {
				done = true
				break // the loop forest is stale now
			}
		}
		if !done {
			break
		}
		changed = true
		RemoveUnreachable(f)
	}
	return changed
}

func deleteDeadLoop(c *Ctx, f *ir.Func, l *ir.Loop) bool {
	ph := l.Preheader()
	lat := l.Latches()
	exits := l.ExitBlocks()
	if ph == nil || len(lat) != 1 || len(exits) != 1 {
		return false
	}
	x := exits[0]
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			switch {
			case v.Op == ir.OpLoad, v.Op == ir.OpPhi, v.Op == ir.OpCopy:
			case v.Op == ir.OpCall:
				if !c.Removable(v.Sym) {
					return false
				}
			case v.Op.IsPure():
			default:
				return false
			}
			if usedOutside(f, v, l.Contains) {
				return false
			}
		}
	}
	if !loopTerminates(l) {
		return false
	}
	// unused exit phis (loop-closing copies) go first
	var dead []*ir.Value
	for _, p := range x.Phis() {
		if p.Uses == 0 {
			dead = append(dead, p)
		}
	}
	for _, p := range dead {
		x.RemoveValue(p)
	}
	// the exit block's phis must get loop-invariant values from the loop
	// (the same one on every exiting edge)
	inv := make([]*ir.Value, x.NumPhis())
	for i, p := range x.Phis() {
		for j, pr := range x.Preds {
			if !l.Contains(pr) {
				continue
			}
			a := p.Args[j]
			if definedIn(l, a) || (inv[i] != nil && inv[i] != a) {
				return false
			}
			inv[i] = a
		}
	}
	hi := ph.SuccIndex(l.Header)
	if hi < 0 {
		return false
	}
	ph.RedirectSucc(hi, x)
	for i, p := range x.Phis() {
		p.AddArg(inv[i])
	}
	return true
}

// loopTerminates proves that l's only exiting block leaves the loop after
// finitely many iterations.
func loopTerminates(l *ir.Loop) bool {
	ex := l.ExitingBlocks()
	if len(ex) != 1 || ex[0].Kind != ir.BlockIf {
		return false
	}
	e := ex[0]
	cond := e.Controls[0]
	if cond.Op != ir.OpICmp {
		return false
	}
	pred := ir.Pred(cond.AuxInt)
	if !l.Contains(e.Succs[0]) {
		pred = pred.Inverted() // the condition to stay in the loop
	}
	a, b := cond.Args[0], cond.Args[1]
	if definedIn(l, a) && !definedIn(l, b) {
	} else if definedIn(l, b) && !definedIn(l, a) {
		a, b = b, a
		pred = pred.Swapped()
	} else {
		return false
	}
	step, ok := ivStep(l, a)
	if !ok {
		return false
	}
	switch pred {
	case ir.PredSLT, ir.PredULT:
		return step == 1
	case ir.PredSGT, ir.PredUGT:
		return step == -1
	case ir.PredNE:
		return step == 1 || step == -1
	}
	return false
}

// ivStep returns the constant step of v when v is a header phi stepping by
// a constant on the back edge, or such a phi plus a constant.
func ivStep(l *ir.Loop, v *ir.Value) (int64, bool) {
	h := l.Header
	lat := l.Latches()[0]
	phiStep := func(p *ir.Value) (int64, bool) {
		if p.Op != ir.OpPhi || p.Block != h || !p.Type.IsInt() {
			return 0, false
		}
		n := p.Args[h.PredIndex(lat)]
		if n.Op == ir.OpAdd && n.Args[0] == p && n.Args[1].Op == ir.OpConst {
			return n.Args[1].ConstInt(), true
		}
		if n.Op == ir.OpAdd && n.Args[1] == p && n.Args[0].Op == ir.OpConst {
			return n.Args[0].ConstInt(), true
		}
		if n.Op == ir.OpSub && n.Args[0] == p && n.Args[1].Op == ir.OpConst {
			return -n.Args[1].ConstInt(), true
		}
		return 0, false
	}
	if s, ok := phiStep(v); ok {
		return s, true
	}
	// the incremented value itself (a latch test of i+1 < n)
	if (v.Op == ir.OpAdd || v.Op == ir.OpSub) && v.Args[1].Op == ir.OpConst {
		if s, ok := phiStep(v.Args[0]); ok {
			return s, true
		}
	}
	return 0, false
}
