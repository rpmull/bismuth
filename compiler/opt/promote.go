package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// Promote performs scalar promotion of loop-invariant memory locations
// (LLVM's LICM promotion): a location accessed in a loop only by loads and
// stores of one type at a loop-invariant address, and not otherwise read
// or written by anything in the loop, is loaded once in the preheader,
// carried in SSA values through the loop, and stored back at the loop
// exits. A store must execute on every iteration before the loop can be
// left, so the exit stores are never speculative and the location is
// known to be accessible when the loop is entered.
func Promote(c *Ctx, f *ir.Func) bool {
	lc := newLoopCtx(f)
	if len(lc.lf.Loops) == 0 {
		return false
	}
	ai := newAliasInfo(c, f)
	changed := false
	for round := 0; round < 16; round++ {
		if round > 0 {
			if !changed {
				break
			}
			lc = newLoopCtx(f)
			ai = newAliasInfo(c, f)
		}
		did := promoteOne(c, f, lc, ai)
		if !did {
			break
		}
		changed = true
	}
	if changed {
		CopyElim(f)
		simplifyPhis(f)
		DCE(f)
	}
	return changed
}

// promoteOne promotes at most one location and reports whether it did.
func promoteOne(c *Ctx, f *ir.Func, lc *loopCtx, ai *aliasInfo) bool {
	changed := false
	for _, l := range lc.lf.Loops { // inner loops first
		ph := l.Preheader()
		if ph == nil {
			continue
		}
		exits := l.ExitBlocks()
		dedicated := true
		for _, e := range exits {
			for _, p := range e.Preds {
				if !l.Contains(p) {
					dedicated = false
				}
			}
		}
		if !dedicated {
			continue
		}
		// candidate locations: stores at invariant addresses
		type group struct {
			loc   memLoc
			t     ir.Type
			ptr   *ir.Value
			accs  []*ir.Value
			valid bool
		}
		var groups []*group
		var memOps []*ir.Value
		for _, b := range l.Blocks {
			for _, v := range b.Values {
				if v.Op.HasSideEffects() || v.Op == ir.OpLoad || v.Op == ir.OpAtomicLoad {
					memOps = append(memOps, v)
				}
				if v.Op != ir.OpStore || definedIn(l, v.Args[0]) {
					continue
				}
				lo := ai.typedLoc(v.Args[0], v.Args[1].Type)
				if !lo.known {
					continue
				}
				found := false
				for _, g := range groups {
					if g.t == v.Args[1].Type && mustEqual(g.loc, lo) {
						found = true
					}
				}
				if !found {
					groups = append(groups, &group{loc: lo, t: v.Args[1].Type, ptr: v.Args[0], valid: true})
				}
			}
		}
		for _, g := range groups {
			for _, w := range memOps {
				switch {
				case w.Op == ir.OpLoad && w.Type == g.t && mustEqual(ai.typedLoc(w.Args[0], w.Type), g.loc):
					g.accs = append(g.accs, w)
				case w.Op == ir.OpStore && w.Args[1].Type == g.t && mustEqual(ai.typedLoc(w.Args[0], g.t), g.loc):
					g.accs = append(g.accs, w)
				default:
					if ai.reads(w, g.loc) || ai.writes(w, g.loc) {
						g.valid = false
					}
				}
			}
			if !g.valid {
				continue
			}
			sure := false
			for _, w := range g.accs {
				if w.Op == ir.OpStore && guaranteedToExecute(lc, l, w.Block) {
					sure = true
				}
			}
			if !sure || g.ptr.Block == nil || !lc.dom.Dominates(g.ptr.Block, ph) && g.ptr.Block != ph {
				continue
			}
			promoteGroup(f, l, ph, exits, g.ptr, g.t, g.accs)
			changed = true
			break // the op lists are stale now
		}
		if changed {
			return true
		}
	}
	return false
}

func promoteGroup(f *ir.Func, l *ir.Loop, ph *ir.Block, exits []*ir.Block, ptr *ir.Value, t ir.Type, accs []*ir.Value) {
	inGroup := map[*ir.Value]bool{}
	for _, w := range accs {
		inGroup[w] = true
	}
	init := ph.NewValue(ir.OpLoad, t, ptr)
	u := newSSAUpdater(f, t)
	u.defs[ph] = init
	// the value at the end of each block with stores is its last store
	for _, b := range l.Blocks {
		for _, v := range b.Values {
			if inGroup[v] && v.Op == ir.OpStore {
				u.defs[b] = v.Args[1]
			}
		}
	}
	// rewrite loads in block order
	for _, b := range l.Blocks {
		var cur *ir.Value
		for _, v := range b.Values {
			if !inGroup[v] {
				continue
			}
			if v.Op == ir.OpStore {
				cur = v.Args[1]
				continue
			}
			val := cur
			if val == nil {
				val = u.atStart(b)
			}
			v.BecomeCopy(val)
		}
	}
	// store back at every exit
	for _, e := range exits {
		val := u.atStart(e)
		st := f.NewValue(ir.OpStore, ir.Void, ptr, val)
		e.InsertAt(e.NumPhis(), st)
	}
	for _, w := range accs {
		if w.Op == ir.OpStore {
			killValue(w)
		}
	}
	compact(f)
}
