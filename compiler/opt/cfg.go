package opt

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// RemoveUnreachable deletes blocks not reachable from the entry.
func RemoveUnreachable(f *ir.Func) bool {
	reach := make([]bool, f.NumBlocks())
	stack := []*ir.Block{f.Entry()}
	reach[f.Entry().ID] = true
	for len(stack) > 0 {
		b := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		for _, s := range b.Succs {
			if !reach[s.ID] {
				reach[s.ID] = true
				stack = append(stack, s)
			}
		}
	}
	var dead []*ir.Block
	for _, b := range f.Blocks {
		if !reach[b.ID] {
			dead = append(dead, b)
		}
	}
	if len(dead) == 0 {
		return false
	}
	for _, b := range dead {
		// drop edges into live blocks
		for i := len(b.Succs) - 1; i >= 0; i-- {
			b.RemoveSucc(i)
		}
	}
	for _, b := range dead {
		b.Preds = nil
		b.SetControl(nil)
		for _, v := range b.Values {
			v.ResetArgs()
		}
	}
	// values in live blocks cannot use dead values in valid SSA, except via
	// phis whose args were just dropped.
	out := f.Blocks[:0]
	for _, b := range f.Blocks {
		if reach[b.ID] {
			out = append(out, b)
		} else {
			for _, v := range b.Values {
				v.Block = nil
			}
			b.Values = nil
		}
	}
	f.Blocks = out
	return true
}

// simplifyPhis turns trivial phis into copies. Returns whether it changed.
func simplifyPhis(f *ir.Func) bool {
	changed := false
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op != ir.OpPhi {
				break
			}
			var same *ir.Value
			trivial := true
			for _, a := range v.Args {
				if a == v || a == same {
					continue
				}
				if same != nil {
					trivial = false
					break
				}
				same = a
			}
			if trivial && same != nil {
				v.BecomeCopy(same)
				changed = true
			}
		}
		if changed {
			// copies must not precede phis
			fixPhiOrder(b)
		}
	}
	if changed {
		CopyElim(f)
	}
	return changed
}

// fixPhiOrder moves phis to the front of b (stable).
func fixPhiOrder(b *ir.Block) {
	var phis, rest []*ir.Value
	for _, v := range b.Values {
		if v.Op == ir.OpPhi {
			phis = append(phis, v)
		} else {
			rest = append(rest, v)
		}
	}
	b.Values = append(phis, rest...)
}

// SimplifyCFG folds constant branches, removes unreachable and empty
// blocks, merges straight-line blocks and simplifies phis.
func SimplifyCFG(c *Ctx, f *ir.Func) bool {
	changed := false
	for iter := 0; iter < 20; iter++ {
		ch := false
		if RemoveUnreachable(f) {
			ch = true
		}
		if simplifyPhis(f) {
			ch = true
		}
		for _, b := range f.Blocks {
			if foldBranch(f, b) {
				ch = true
			}
		}
		if RemoveUnreachable(f) {
			ch = true
		}
		if mergeBlocks(f) {
			ch = true
		}
		if threadEmpty(f) {
			ch = true
		}
		if threadPhiBranches(f) {
			ch = true
		}
		if !ch {
			break
		}
		changed = true
	}
	return changed
}

// phiArgsAgree reports whether all phis of s have equal args at pred
// indices i and j.
func phiArgsAgree(s *ir.Block, i, j int) bool {
	for _, v := range s.Phis() {
		if v.Args[i] != v.Args[j] {
			return false
		}
	}
	return true
}

func foldBranch(f *ir.Func, b *ir.Block) bool {
	switch b.Kind {
	case ir.BlockIf:
		ctl := b.Controls[0]
		if ctl.Op == ir.OpConst {
			keep := 0
			if ir.ConstBits(ctl) == 0 {
				keep = 1
			}
			b.RemoveSucc(1 - keep)
			b.Reset(ir.BlockPlain)
			return true
		}
		if b.Succs[0] == b.Succs[1] {
			s := b.Succs[0]
			i0, i1 := b.EdgePredIndex(0), b.EdgePredIndex(1)
			for _, v := range s.Phis() {
				if v.Args[i0] != v.Args[i1] {
					sel := b.NewValue(ir.OpSelect, v.Type, ctl, v.Args[i0], v.Args[i1])
					v.SetArg(i0, sel)
				}
			}
			b.RemoveSucc(1)
			b.Reset(ir.BlockPlain)
			return true
		}
		if ctl.Op == ir.OpNot && ctl.Type == ir.I1 {
			b.SetControl(ctl.Args[0])
			b.Succs[0], b.Succs[1] = b.Succs[1], b.Succs[0]
			b.Likely = -b.Likely
			return true
		}
	case ir.BlockSwitch:
		ctl := b.Controls[0]
		if ctl.Op == ir.OpConst {
			x := ir.ConstBits(ctl)
			k := len(b.SwitchVals)
			for i, sv := range b.SwitchVals {
				if ir.Mask(ctl.Type, uint64(sv)) == x {
					k = i
					break
				}
			}
			// remove all edges but k (from the back so indices stay valid)
			for i := len(b.Succs) - 1; i >= 0; i-- {
				if i != k {
					removeSwitchEdge(b, i)
				}
			}
			b.Reset(ir.BlockPlain)
			return true
		}
		if len(b.SwitchVals) == 0 {
			b.Reset(ir.BlockPlain)
			return true
		}
		// all targets equal (with agreeing phi args)?
		same := true
		for _, s := range b.Succs[1:] {
			if s != b.Succs[0] {
				same = false
			}
		}
		if same {
			s := b.Succs[0]
			i0 := b.EdgePredIndex(0)
			ok := true
			for i := 1; i < len(b.Succs); i++ {
				if !phiArgsAgree(s, i0, b.EdgePredIndex(i)) {
					ok = false
				}
			}
			if ok {
				for i := len(b.Succs) - 1; i >= 1; i-- {
					removeSwitchEdge(b, i)
				}
				b.Reset(ir.BlockPlain)
				return true
			}
		}
		// a single case becomes an If
		if len(b.SwitchVals) == 1 && b.Succs[0] != b.Succs[1] {
			k := f.ConstInt(ctl.Type, b.SwitchVals[0])
			cmp := b.NewValue(ir.OpICmp, ir.I1, ctl, k)
			cmp.AuxInt = int64(ir.PredEQ)
			b.Kind = ir.BlockIf
			b.SwitchVals = nil
			b.SetControl(cmp)
			return true
		}
	}
	return false
}

// removeSwitchEdge removes Succs[i] of a switch block, keeping SwitchVals
// aligned (the default edge is the last successor).
func removeSwitchEdge(b *ir.Block, i int) { b.RemoveSucc(i) }

// mergeBlocks merges a block into its unique predecessor when that
// predecessor has it as unique successor.
func mergeBlocks(f *ir.Func) bool {
	changed := false
	for i := 0; i < len(f.Blocks); i++ {
		b := f.Blocks[i]
		for b.Kind == ir.BlockPlain {
			s := b.Succs[0]
			if s == b || len(s.Preds) != 1 || s == f.Entry() {
				break
			}
			// phis become copies
			for _, v := range s.Values {
				if v.Op != ir.OpPhi {
					break
				}
				v.BecomeCopy(v.Args[0])
			}
			for _, v := range s.Values {
				v.Block = b
			}
			b.Values = append(b.Values, s.Values...)
			s.Values = nil
			b.Kind = s.Kind
			b.Controls = s.Controls
			s.Controls = nil
			b.SwitchVals = s.SwitchVals
			b.Likely = s.Likely
			b.Succs = s.Succs
			s.Succs = nil
			for _, t := range b.Succs {
				for k, p := range t.Preds {
					if p == s {
						t.Preds[k] = b
					}
				}
			}
			s.Preds = nil
			for k, x := range f.Blocks {
				if x == s {
					f.Blocks = append(f.Blocks[:k], f.Blocks[k+1:]...)
					if k < i {
						i--
					}
					break
				}
			}
			changed = true
		}
	}
	if changed {
		CopyElim(f)
	}
	return changed
}

// threadEmpty redirects edges around empty Plain blocks.
func threadEmpty(f *ir.Func) bool {
	changed := false
	for _, b := range f.Blocks {
		if b == f.Entry() || b.Kind != ir.BlockPlain || len(b.Values) != 0 {
			continue
		}
		s := b.Succs[0]
		if s == b {
			continue
		}
		bi := s.PredIndex(b)
		hasPhis := s.NumPhis() > 0
		preds := append([]*ir.Block(nil), b.Preds...)
		for _, p := range preds {
			if p == b {
				continue
			}
			if hasPhis && s.PredIndex(p) >= 0 {
				continue
			}
			// redirect the first edge p->b to s
			k := p.SuccIndex(b)
			args := make([]*ir.Value, 0, s.NumPhis())
			bi = s.PredIndex(b)
			for _, v := range s.Phis() {
				args = append(args, v.Args[bi])
			}
			p.RedirectSucc(k, s)
			for j, v := range s.Phis() {
				v.AddArg(args[j])
			}
			changed = true
		}
	}
	return changed
}

// ---------------------------------------------------------------------------
// If-conversion

const ifConvMaxOps = 4

func speculatable(b *ir.Block, limit int) bool {
	if len(b.Values) > limit {
		return false
	}
	for _, v := range b.Values {
		if !v.Op.IsPure() || v.Op.CanTrap() || v.Op == ir.OpPhi || v.Op == ir.OpParam {
			return false
		}
	}
	return true
}

// IfConvert turns small diamonds and triangles that only compute phi
// inputs into Selects.
func IfConvert(c *Ctx, f *ir.Func) bool {
	changed := false
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockIf || b.Likely != 0 {
			continue
		}
		cond := b.Controls[0]
		t, e := b.Succs[0], b.Succs[1]
		if t == e {
			continue
		}
		var m *ir.Block
		var armT, armF *ir.Block // blocks whose values are hoisted (may be nil)
		switch {
		case t.Kind == ir.BlockPlain && len(t.Preds) == 1 && e.Kind == ir.BlockPlain && len(e.Preds) == 1 &&
			t.Succs[0] == e.Succs[0] && t.Succs[0] != b:
			m, armT, armF = t.Succs[0], t, e
		case t.Kind == ir.BlockPlain && len(t.Preds) == 1 && t.Succs[0] == e:
			m, armT = e, t
		case e.Kind == ir.BlockPlain && len(e.Preds) == 1 && e.Succs[0] == t:
			m, armF = t, e
		default:
			continue
		}
		if m == b || m.NumPhis() == 0 || m.NumPhis() > 4 {
			continue
		}
		if armT != nil && !speculatable(armT, ifConvMaxOps) || armF != nil && !speculatable(armF, ifConvMaxOps) {
			continue
		}
		// incoming edges into m for the true and false paths
		var ti, fi int
		if armT != nil {
			ti = m.PredIndex(armT)
		} else {
			ti = b.EdgePredIndex(0)
		}
		if armF != nil {
			fi = m.PredIndex(armF)
		} else {
			fi = b.EdgePredIndex(1)
		}
		// hoist
		for _, arm := range []*ir.Block{armT, armF} {
			if arm == nil {
				continue
			}
			for _, v := range arm.Values {
				v.Block = b
				b.Values = append(b.Values, v)
			}
			arm.Values = nil
		}
		var sels []*ir.Value
		for _, v := range m.Phis() {
			a, bb := v.Args[ti], v.Args[fi]
			if a == bb {
				sels = append(sels, a)
				continue
			}
			sels = append(sels, b.NewValue(ir.OpSelect, v.Type, cond, a, bb))
		}
		// rewire: drop b's edges, add a single edge b->m
		for i := len(b.Succs) - 1; i >= 0; i-- {
			b.RemoveSucc(i)
		}
		b.Reset(ir.BlockPlain)
		b.AddEdge(m)
		for j, v := range m.Phis() {
			v.AddArg(sels[j])
		}
		changed = true
	}
	if changed {
		RemoveUnreachable(f)
		simplifyPhis(f)
	}
	return changed
}

// ---------------------------------------------------------------------------
// Switch formation

// FormSwitches turns chains of equality tests of one value against
// constants (if x == c1 ... else if x == c2 ...) into a Switch.
func FormSwitches(c *Ctx, f *ir.Func) bool {
	changed := false
	for _, b := range f.Blocks {
		x, _, ok := eqTest(b)
		if !ok {
			continue
		}
		// walk the chain through the false edges
		vals := []int64{}
		targets := []*ir.Block{}
		seenVal := map[uint64]bool{}
		seenTarget := map[*ir.Block]bool{b: true}
		cur := b
		var def *ir.Block
		var chain []*ir.Block
		for {
			cx, ck, ok := eqTest(cur)
			if !ok || cx != x || (cur != b && (len(cur.Preds) != 1 || !onlyCmpAndConsts(cur))) {
				def = cur
				break
			}
			if seenVal[ck] {
				def = cur
				break
			}
			t := cur.Succs[0]
			if seenTarget[t] || t.NumPhis() > 0 {
				def = cur
				break
			}
			seenVal[ck] = true
			seenTarget[t] = true
			vals = append(vals, int64(ck))
			targets = append(targets, t)
			chain = append(chain, cur)
			cur = cur.Succs[1]
			if seenTarget[cur] {
				def = nil
				break
			}
		}
		if def == nil || len(vals) < 3 || def.NumPhis() > 0 || seenTarget[def] {
			continue
		}
		// rewrite b into a switch; the chained blocks become unreachable
		for i := len(b.Succs) - 1; i >= 0; i-- {
			b.RemoveSucc(i)
		}
		for _, cb := range chain[1:] {
			for i := len(cb.Succs) - 1; i >= 0; i-- {
				cb.RemoveSucc(i)
			}
			cb.Reset(ir.BlockUnreachable)
			// the chained blocks die, but their constants may be used in
			// the targets (which b dominates): move them into b
			kept := cb.Values[:0]
			for _, v := range cb.Values {
				if v.Op == ir.OpConst && v.Uses > 0 {
					v.Block = b
					b.Values = append(b.Values, v)
					continue
				}
				kept = append(kept, v)
			}
			cb.Values = kept
		}
		b.Reset(ir.BlockSwitch)
		b.SetControl(x)
		for i, t := range targets {
			b.SwitchVals = append(b.SwitchVals, ir.NormInt(x.Type, vals[i]))
			b.AddEdge(t)
		}
		b.AddEdge(def)
		changed = true
	}
	if changed {
		RemoveUnreachable(f)
		DCE(f)
	}
	return changed
}

// eqTest matches "If (ICmp eq x const)" and returns x and the constant.
func eqTest(b *ir.Block) (*ir.Value, uint64, bool) {
	if b.Kind != ir.BlockIf {
		return nil, 0, false
	}
	c := b.Controls[0]
	if c.Op != ir.OpICmp || ir.Pred(c.AuxInt) != ir.PredEQ || c.Block != b || c.Uses != 1 {
		return nil, 0, false
	}
	if t := c.Args[0].Type; c.Args[1].Op != ir.OpConst || !t.IsInt() || t == ir.Ptr || t == ir.I1 {
		return nil, 0, false
	}
	return c.Args[0], ir.ConstBits(c.Args[1]), true
}

// onlyCmpAndConsts reports whether b holds nothing but constants and its
// controlling compare.
func onlyCmpAndConsts(b *ir.Block) bool {
	for _, v := range b.Values {
		if v.Op != ir.OpConst && v != b.Controls[0] {
			return false
		}
	}
	return true
}

// threadPhiBranches implements jump threading for blocks that only merge
// a condition and branch on it (the shape of lowered && and ||):
//
//	b: c = Phi(..., a_j, ...); If c -> t, e
//
// When the value of a_j is known on the edge from pred j (a constant, or
// the condition pred j itself branched on), that edge is redirected to the
// successor b would take, skipping b.
func threadPhiBranches(f *ir.Func) bool {
	var dom *ir.DomTree
	changed := false
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockIf || b == f.Entry() || len(b.Preds) < 2 {
			continue
		}
		c := b.Controls[0]
		if c.Op != ir.OpPhi || c.Block != b || b.Succs[0] == b.Succs[1] {
			continue
		}
		// b holds only phis; they may be used only by b's control and by
		// phis of b's successors (on the edges from b)
		ok := true
		for _, v := range b.Values {
			if v.Op != ir.OpPhi {
				ok = false
			}
		}
		if !ok || !phisLocal(f, b) {
			continue
		}
		if dom == nil {
			dom = f.Dominators()
		}
		header := false
		for _, p := range b.Preds {
			if dom.Dominates(b, p) {
				header = true
			}
		}
		if header {
			continue
		}
		for j := 0; j < len(b.Preds); j++ {
			p := b.Preds[j]
			a := c.Args[j]
			known, val := false, false
			if x, isC := cbits(a); isC {
				known, val = true, x&1 != 0
			} else if p.Kind == ir.BlockIf && p.Controls[0] == a && p.Succs[0] != p.Succs[1] {
				known, val = true, p.Succs[0] == b
			}
			if !known {
				continue
			}
			k := 1
			if val {
				k = 0
			}
			s := b.Succs[k]
			if s == b || s.NumPhis() > 0 && s.PredIndex(p) >= 0 {
				continue
			}
			// args for s's phis on the new edge p->s
			bi := b.EdgePredIndex(k)
			var args []*ir.Value
			for _, sp := range s.Phis() {
				x := sp.Args[bi]
				if x.Block == b && x.Op == ir.OpPhi {
					x = x.Args[j]
				}
				args = append(args, x)
			}
			// redirect p's edge (the one corresponding to pred slot j)
			pk := edgeOfPred(b, j)
			p.RedirectSucc(pk, s)
			for i, sp := range s.Phis() {
				sp.AddArg(args[i])
			}
			changed = true
			j-- // pred slot j was removed from b
		}
	}
	return changed
}

// phisLocal reports whether b's phis are used only by b's own control and
// by phi args of b's successors on edges from b.
func phisLocal(f *ir.Func, b *ir.Block) bool {
	n := b.NumPhis()
	if n == 0 {
		return true
	}
	isPhi := map[*ir.Value]bool{}
	for _, v := range b.Values[:n] {
		isPhi[v] = true
	}
	for _, x := range f.Blocks {
		for _, v := range x.Values {
			for j, a := range v.Args {
				if !isPhi[a] {
					continue
				}
				if v.Op == ir.OpPhi && x.Preds[j] == b && x != b {
					continue
				}
				return false
			}
		}
		if x != b {
			for _, c := range x.Controls {
				if isPhi[c] {
					return false
				}
			}
		}
	}
	return true
}
